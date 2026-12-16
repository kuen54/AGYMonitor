import CoreServices
import Darwin
import Foundation
import SQLite3

struct SessionTarget: Equatable {
    let tty: String?
    let terminal: TerminalKind
    let appName, bundleId: String?
    let appPid: Int?
    let multiplexed: Bool
    let cwd: String
    let surface: String?
}

struct SessionScan: Equatable {
    var scannedAt: Double = 0
    var sessions: [SessionInfo]
    var resolution: DelegationResolution = .empty
    var labels: [String: String]
    var anyDoneUnseen = false
    var doneUnseenIds: Set<String> = []
    var doneUnseenKeys: Set<SessionKey> = []
    var targets: [String: SessionTarget] = [:]
    var targetsByKey: [SessionKey: SessionTarget] = [:]
    var titles: [String: String] = [:]
    var titlesByKey: [SessionKey: String] = [:]
    var instructions: [String: String] = [:]
    var instructionsByKey: [SessionKey: String] = [:]
    var contextSnapshots: [String: SessionContextSnapshot] = [:]
    var contextSnapshotsByKey: [SessionKey: SessionContextSnapshot] = [:]
    var liveTPS: LiveTPSSnapshot = .idle
    var enabledSources: Set<AgentSource> = [.antigravity]
    var sourceAuthEpoch: UInt64 = 0
    var rawObservedSessions: [SessionInfo] = []
    var delegationManifests: [DelegationManifestRecord] = []
    var alivePids: Set<Int> = []
    static let empty = SessionScan(sessions: [], labels: [:])
}

/// Live Antigravity session monitor across CLI (`agy`), Desktop, and IDE.
final class SessionMonitor {
    private typealias ConvMeta = SessionLogic.SurfaceConversationSummary
    private typealias SubFile = (size: Int64, mtime: Double, record: SubagentRecord?)

    private let onChange: (SessionScan) -> Void
    private let homeDir: String, envDataDir: String?
    private let queue = DispatchQueue(label: "com.kuen54.AGYMonitor.sessions", qos: .utility)

    private struct SourceAuthSnapshot: Equatable {
        var enabledSources: Set<AgentSource>
        var epoch: UInt64
    }

    private let fsWatcher = FSWatcher(), runGenLock = NSLock()
    private var fsCoalesceWork: DispatchWorkItem?, pollTimer: DispatchSourceTimer?
    private var lifecycle = SessionMonitorLifecycleState(), activeRunGeneration = 0, pendingStopCount = 0, isMonitorRunning = false

    private var lastScan: SessionScan?
    private var sourceAuth = SourceAuthSnapshot(enabledSources: [.antigravity], epoch: 0)
    /// Optional diagnostic/test hooks (nil in production; zero overhead when unset).
    var onAfterAGYPhaseBeforeExternal: (() -> Void)?
    var onExternalIOAttempt: ((AgentSource, String, String) -> Void)?
    private var labelCache: [String: String] = [:], transcriptCache: [String: TranscriptCacheEntry] = [:]
    private var codexTitles = SessionLogic.CodexLiveTitleCache()
    private var codexSessionCache: [String: CodexSessionCacheEntry] = [:]
    private var delegationManifestCache: [String: (size: Int64, mtime: Double, record: DelegationManifestRecord?)] = [:]
    private var claudeTranscriptCache: [String: ClaudeTranscriptCacheEntry] = [:]
    private var claudeTranscriptGlobMiss: [String: Double] = [:]
    private static let claudeTranscriptGlobRetry: TimeInterval = 20.0
    private static let pidReuseMarginSeconds: TimeInterval = 120.0
    private var conversationDBCache: [String: (path: String, stamp: AppFS.DBWalStamp, hint: String?, tel: ConversationDBTelemetry?)] = [:]
    private var annotationCache: [String: (path: String, mtime: Double, title: String?)] = [:]
    private var swarmCache: [String: SwarmCacheEntry] = [:], subagentDirCache: [String: SubagentDirCacheEntry] = [:]
    private var cachedSQLiteByPath: [String: (stamp: AppFS.DBWalStamp, rows: [String: ConvMeta])] = [:]
    private var cachedDBRows: [String: ConvMeta] = [:], cachedDBHealthy = false
    private var cachedJSONStamp: (mtime: Double, size: Int64) = (0, -1), cachedJSONRows: [String: ConvMeta] = [:]
    private var cachedMergedMeta: [String: ConvMeta] = [:], mergedMetaDirty = true
    private var targetCache: [SessionKey: (pid: Int, target: SessionTarget)] = [:]
    private var terminalInfoCache: [String: (bundleId: String?, name: String?)] = [:], ttyDevCache: [dev_t: String] = [:]
    private var doneUnseenState = DoneUnseenKeyedState(), tpsTracker = LiveTPSTracker()
    private var hasRelievedInitialMemory = false

    private struct TranscriptCacheEntry {
        let path: String
        let size: Int64
        let mtime: Double
        let fetchedInstruction: Bool
        let title, instruction: String?
        let tailSummary: TranscriptSummary
    }

    private struct CodexSessionCacheEntry {
        let path: String
        let size: Int64
        let mtime: Double
        let summary: SessionLogic.CodexLiveSessionSummary
    }

    private struct ClaudeTranscriptCacheEntry {
        let path: String
        let size: Int64
        let mtime: Double
        let title, instruction: String?
        let summary: TranscriptSummary
    }

    private struct SwarmCacheEntry {
        let size: Int64
        let mtime: Double
        let title: String?
        let workerIds, activeWorkerIds, liveWorkerIds, killedWorkerIds: Set<String>
    }

    private struct SubagentDirCacheEntry {
        let dirPath: String
        let dirMtime: Double
        let dirSize: Int64
        var files: [String: SubFile]
        var records: [SubagentRecord]
        var recheckFilenames: [String]
    }

    private struct RunningSurfaceApps {
        var agyPids: [Int] = []
        var codexPids: [Int] = []
        var claudePids: [Int] = []
        var desktopApp, ideApp: (pid: Int, bundlePath: String)?
        var chatGPTApp, codexApp: (pid: Int, bundlePath: String)?
    }

    init(sessionsDir: String? = nil, projectsDir: URL? = nil, homeDir: String = NSHomeDirectory(), onChange: @escaping (SessionScan) -> Void) {
        self.homeDir = homeDir
        self.onChange = onChange
        envDataDir = projectsDir?.path
        _ = sessionsDir
    }

    deinit {
        fsCoalesceWork.cancelAndClear()
        pollTimer?.cancel()
        fsWatcher.stopAsync(on: queue)
    }

    // MARK: - Lifecycle

    private func syncPublishedLifecycleFlag(completingStop: Bool = false) {
        runGenLock.withLock {
            if completingStop { pendingStopCount = max(0, pendingStopCount - 1) }
            if lifecycle.runGeneration < activeRunGeneration { lifecycle.runGeneration = activeRunGeneration }
            else { activeRunGeneration = lifecycle.runGeneration }
            isMonitorRunning = (pendingStopCount == 0) && lifecycle.isStarted
        }
    }

    private func currentSourceAuth() -> SourceAuthSnapshot {
        runGenLock.withLock { sourceAuth }
    }

    private func currentAuthEpoch() -> UInt64 {
        runGenLock.withLock { sourceAuth.epoch }
    }

    private func isScanCurrent(generation: Int, authEpoch: UInt64, requiring source: AgentSource? = nil) -> Bool {
        runGenLock.withLock {
            guard isMonitorRunning && activeRunGeneration == generation && sourceAuth.epoch == authEpoch else {
                return false
            }
            if let source, !sourceAuth.enabledSources.contains(source) {
                return false
            }
            return true
        }
    }

    private func canPublishOnMain(generation: Int, authEpoch: UInt64) -> Bool {
        isScanCurrent(generation: generation, authEpoch: authEpoch)
    }

    func start() { queue.async { [weak self] in self?.dispatchLifecycle(.start(now: Date())) } }
    func setActive(_ active: Bool) { queue.async { [weak self] in self?.dispatchLifecycle(.setActive(active, now: Date())) } }

    func setEnabledSources(_ sources: Set<AgentSource>, authEpoch: UInt64? = nil) {
        var normalized = sources
        normalized.insert(.antigravity)
        let (nextEpoch, changed): (UInt64, Bool) = runGenLock.withLock {
            let prevSources = sourceAuth.enabledSources
            let e = authEpoch ?? (sourceAuth.epoch &+ 1)
            sourceAuth = SourceAuthSnapshot(enabledSources: normalized, epoch: e)
            return (e, prevSources != normalized)
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            if !normalized.contains(.codex) {
                self.codexSessionCache.removeAll(keepingCapacity: false)
                self.codexTitles = .init()
                self.targetCache = self.targetCache.filter { $0.key.source != .codex }
            }
            if !normalized.contains(.claudeCode) {
                self.claudeTranscriptCache.removeAll(keepingCapacity: false)
                self.claudeTranscriptGlobMiss.removeAll(keepingCapacity: false)
                self.targetCache = self.targetCache.filter { $0.key.source != .claudeCode }
            }
            if changed || authEpoch != nil {
                self.lastScan = nil
                // R3 P1-1: Reset aggregate TPS tracker & cwd label cache on source auth change so
                // disabled external TPS peaks/sparklines & cwd paths never resurface on the next AGY scan.
                self.tpsTracker.reset()
                self.labelCache.removeAll(keepingCapacity: false)
            }
            guard self.lifecycle.isStarted, self.currentAuthEpoch() == nextEpoch else { return }
            self.dispatchLifecycle(.reconcileWatchedDirs(self.existingWatchCandidateDirs()))
            self.performScan()
        }
    }

    func stop() {
        runGenLock.withLock {
            activeRunGeneration += 1
            isMonitorRunning = false
            pendingStopCount += 1
        }
        queue.async { self.dispatchLifecycle(.stop, completingStop: true) }
    }

    func trimIdleCaches() {
        queue.async { [weak self] in
            guard let self = self else { return }
            let liveSessions = self.lastScan?.sessions ?? []
            let liveAgyIds = Set(liveSessions.lazy.filter { $0.source == .antigravity }.map(\.sessionId))
            let liveCodexIds = Set(liveSessions.lazy.filter { $0.source == .codex }.map(\.sessionId))
            let liveClaudeIds = Set(liveSessions.lazy.filter { $0.source == .claudeCode }.map(\.sessionId))
            self.transcriptCache = self.transcriptCache.filter { liveAgyIds.contains($0.key) }
            self.conversationDBCache = self.conversationDBCache.filter { liveAgyIds.contains($0.key) }
            self.annotationCache = self.annotationCache.filter { liveAgyIds.contains($0.key) }
            self.swarmCache = self.swarmCache.filter { liveAgyIds.contains($0.key) }
            self.subagentDirCache = self.subagentDirCache.filter { liveAgyIds.contains($0.key) }
            let enabled = self.currentSourceAuth().enabledSources
            if !enabled.contains(.codex) {
                self.codexSessionCache.removeAll(keepingCapacity: false)
                self.codexTitles = .init()
            } else {
                self.codexSessionCache = self.codexSessionCache.filter { entry in
                    entry.value.summary.sessionId.map(liveCodexIds.contains) ?? false
                }
            }
            if !enabled.contains(.claudeCode) {
                self.claudeTranscriptCache.removeAll(keepingCapacity: false)
                self.claudeTranscriptGlobMiss.removeAll(keepingCapacity: false)
            } else {
                self.claudeTranscriptCache = self.claudeTranscriptCache.filter { liveClaudeIds.contains($0.key) }
                self.claudeTranscriptGlobMiss = self.claudeTranscriptGlobMiss.filter { liveClaudeIds.contains($0.key) }
            }
            _ = sqlite3_release_memory(Int32.max)
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func markSeen(sessionKey: SessionKey) {
        queue.async { [weak self] in
            guard let self = self, self.lifecycle.isStarted, self.doneUnseenState.markSeen(sessionKey), var scan = self.lastScan else { return }
            scan.doneUnseenKeys = self.doneUnseenState.keys
            scan.doneUnseenIds = self.doneUnseenState.legacyIds
            scan.anyDoneUnseen = self.doneUnseenState.anyUnseen
            self.lastScan = scan
            let gen = self.lifecycle.runGeneration
            let epoch = scan.sourceAuthEpoch
            DispatchQueue.main.async { [weak self] in if self?.canPublishOnMain(generation: gen, authEpoch: epoch) == true { self?.onChange(scan) } }
        }
    }

    func markSeen(sessionId: String) {
        queue.async { [weak self] in
            guard let self = self, self.lifecycle.isStarted, self.doneUnseenState.markSeenLegacy(sessionId), var scan = self.lastScan else { return }
            scan.doneUnseenKeys = self.doneUnseenState.keys
            scan.doneUnseenIds = self.doneUnseenState.legacyIds
            scan.anyDoneUnseen = self.doneUnseenState.anyUnseen
            self.lastScan = scan
            let gen = self.lifecycle.runGeneration
            let epoch = scan.sourceAuthEpoch
            DispatchQueue.main.async { [weak self] in if self?.canPublishOnMain(generation: gen, authEpoch: epoch) == true { self?.onChange(scan) } }
        }
    }

    private func dispatchLifecycle(_ event: SessionMonitorLifecycleEvent, completingStop: Bool = false) {
        let wasStarted = lifecycle.isStarted, effects = SessionMonitorLifecycleMachine.reduce(&lifecycle, event: event)
        if wasStarted && !lifecycle.isStarted {
            doneUnseenState.reset()
            tpsTracker = LiveTPSTracker()
            lastScan = nil
        }
        syncPublishedLifecycleFlag(completingStop: completingStop)
        for effect in effects {
            switch effect {
            case .startFSWatcher:            startFSWatcher()
            case .restartFSEvents(let dirs): startFSWatcher(dirs: dirs)
            case .stopFSWatcher:             fsWatcher.stop()
            case .scheduleFSCoalesce:        fsCoalesceWork.schedule(after: 0.15, on: queue) { [weak self] in self?.dispatchLifecycle(.fsCoalesceFired(now: Date())) }
            case .cancelFSCoalesce:          fsCoalesceWork.cancelAndClear()
            case .setPollTimer(let interval):
                pollTimer?.cancel()
                if let interval = interval {
                    let t = DispatchSource.makeTimerSource(queue: queue)
                    t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(500))
                    t.setEventHandler { [weak self] in self?.dispatchLifecycle(.pollTimerFired(now: Date())) }
                    pollTimer = t
                    t.resume()
                } else { pollTimer = nil }
            case .runScan: performScan()
            }
        }
    }

    private func existingWatchCandidateDirs() -> [String] {
        let convs = [AGYSurface.desktop, .ide].map { (AGYLocator.surfaceRoot(home: homeDir, surface: $0) as NSString).appendingPathComponent("conversations") }
        let delegDir = AGYLocator.delegationsDir(
            home: homeDir,
            envDelegationsDir: AGYLocator.resolvedDelegationsEnvDir(environment: ProcessInfo.processInfo.environment)
        )
        let enabled = currentSourceAuth().enabledSources
        var dirs = [AGYLocator.surfaceRoot(home: homeDir, surface: .cli), delegDir] + AGYLocator.brainDirs(home: homeDir, envDataDir: envDataDir) + convs
        if enabled.contains(.codex) {
            dirs.append(AGYLocator.codexSessionsDir(home: homeDir, envCodexHome: ProcessInfo.processInfo.environment["CODEX_HOME"]))
        }
        if enabled.contains(.claudeCode) {
            let envClaude = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            dirs.append(AGYLocator.claudeSessionsDir(home: homeDir, envConfigDir: envClaude))
            dirs.append(AGYLocator.claudeProjectsDir(home: homeDir, envConfigDir: envClaude))
        }
        return Array(Set(dirs)).sorted().filter(AppFS.isDir)
    }

    private func startFSWatcher(dirs explicitDirs: [String]? = nil) {
        let now = Date(), dirs = explicitDirs ?? existingWatchCandidateDirs()
        let ok = fsWatcher.start(paths: dirs, latency: 0.3, flags: FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot), queue: queue) { [weak self] in self?.dispatchLifecycle(.fsEventReceived) }
        if !ok && !dirs.isEmpty { NSLog("AGYMonitor: session FSEventStreamStart failed; poll-only") }
        dispatchLifecycle(.fsWatcherAttempted(healthy: ok, watchedDirs: dirs, at: now))
    }

    // MARK: - Main Scan Pipeline

    private func performScan(now: Double = Date().timeIntervalSince1970) {
        let gen = lifecycle.runGeneration
        let (canStart, authSnap): (Bool, SourceAuthSnapshot) = runGenLock.withLock {
            (isMonitorRunning && activeRunGeneration == gen, sourceAuth)
        }
        guard lifecycle.isStarted, canStart else { return }
        let scanOpt: SessionScan? = autoreleasepool {
            guard var s = computeScan(now: now, generation: gen, authSnapshot: authSnap) else { return nil }
            guard isScanCurrent(generation: gen, authEpoch: authSnap.epoch) else { return nil }
            doneUnseenState.step(sessions: s.sessions, now: now)
            s.doneUnseenKeys = doneUnseenState.keys
            s.doneUnseenIds = doneUnseenState.legacyIds
            s.anyDoneUnseen = doneUnseenState.anyUnseen
            return s
        }
        guard let scan = scanOpt, isScanCurrent(generation: gen, authEpoch: authSnap.epoch) else { return }
        if !hasRelievedInitialMemory {
            hasRelievedInitialMemory = true
            _ = sqlite3_release_memory(Int32.max)
            malloc_zone_pressure_relief(nil, 0)
        }
        if scan != lastScan {
            lastScan = scan
            DispatchQueue.main.async { [weak self] in if self?.canPublishOnMain(generation: gen, authEpoch: authSnap.epoch) == true { self?.onChange(scan) } }
        }
        dispatchLifecycle(.scanCompleted(liveCount: scan.sessions.count, anyBusy: scan.sessions.contains { $0.status == .busy } || scan.liveTPS.isWorking))
        dispatchLifecycle(.reconcileWatchedDirs(existingWatchCandidateDirs()))
    }

    private static func isFresh(_ ts: Double?, now: Double, maxAge: Double) -> Bool {
        guard let t = ts, t.isFinite, t > AITitleReader.minValidEpochSec else { return false }
        return (now - t) >= -5.0 && (now - t) <= maxAge
    }

    private static func isRunningMeta(_ m: ConvMeta) -> Bool { m.notFullyIdle || m.rawStatus == "CASCADE_RUN_STATUS_RUNNING" }

    private static func activeApp(_ m: ConvMeta, running: RunningSurfaceApps, nowMs: Double) -> (isDesktopOrIDE: Bool, isActive: Bool, pid: Int) {
        guard m.appDataDir == "antigravity" || m.appDataDir == "antigravity-ide" else { return (false, false, 0) }
        let app = m.appDataDir == "antigravity-ide" ? running.ideApp : running.desktopApp
        let ageMs = nowMs - (m.updatedAtMs ?? 0)
        return (true, (isRunningMeta(m) && ageMs < 15 * 60 * 1000) || (app != nil && m.stepCount > 0 && ageMs >= 0 && ageMs < 2 * 3600 * 1000), app?.pid ?? 0)
    }

    private func computeScan(now: Double, generation: Int, authSnapshot: SourceAuthSnapshot) -> SessionScan? {
        let nowMs = now * 1000.0, nativeSnap = snapshotProcTableNative()
        let procTable = !nativeSnap.table.isEmpty ? nativeSnap.table : SessionLogic.parseProcTable(ProcessRunner.run("/bin/ps", ["-Ao", "pid=,ppid=,tty=,comm="])?.output ?? "")
        let procStartTimes = nativeSnap.startTimes
        let running = discoverRunningProcesses(procTable: procTable, enabledSources: authSnapshot.enabledSources), cliFacts = inspectCLIProcesses(pids: running.agyPids)
        var cliLockOwners: [String: (pid: Int, cwd: String)] = [:], locklessCLIs: [(pid: Int, cwd: String)] = []
        for pid in running.agyPids.sorted() {
            guard let fact = cliFacts[pid] else { continue }
            if !fact.lockIds.isEmpty { for cid in fact.lockIds { cliLockOwners[cid] = (pid, fact.cwd) } }
            else if let row = procTable[pid], SessionLogic.devTTY(row.tty) != nil, !fact.cwd.isEmpty { locklessCLIs.append((pid, fact.cwd)) }
        }

        let metaById = loadMergedConversationMetadata()
        var allSwarmWorkers = Set<String>(), swarmBusyCoords = Set<String>(), busyWorkersByCoord: [String: Set<String>] = [:]
        var swarmTitles: [String: String] = [:], parentById: [String: String] = [:]
        var swarmActive = Set<String>(), liveSwarm = Set<String>(), swarmKilled = Set<String>(), aliveSubagents = Set<String>()
        var liveOrRecentRoots = Set(cliLockOwners.keys.filter { metaById[$0]?.killed != true })

        for (cid, m) in metaById {
            if !m.parentConversationId.isEmpty && m.parentConversationId != m.id {
                parentById[m.id] = m.parentConversationId
                if !m.killed { allSwarmWorkers.insert(m.id) }
            }
            guard !m.killed && !m.isInternal else { continue }
            let surf = Self.activeApp(m, running: running, nowMs: nowMs)
            if surf.isDesktopOrIDE { if surf.isActive { liveOrRecentRoots.insert(cid) } }
            else if Self.isRunningMeta(m), let ms = m.updatedAtMs, (nowMs - ms) < 15 * 60 * 1000 { liveOrRecentRoots.insert(cid) }
        }

        for coordId in liveOrRecentRoots {
            guard let sw = cachedSwarmInfo(sessionId: coordId) else { continue }
            allSwarmWorkers.formUnion(sw.workerIds)
            for wid in sw.workerIds where wid != coordId && parentById[wid] == nil { parentById[wid] = coordId }
            swarmActive.formUnion(sw.activeWorkerIds)
            liveSwarm.formUnion(sw.liveWorkerIds)
            swarmKilled.formUnion(sw.killedWorkerIds)
            if let t = sw.title, !t.isEmpty { swarmTitles[coordId] = t }
        }
        func isKilled(_ id: String) -> Bool { metaById[id]?.killed == true || swarmKilled.contains(id) }

        // Bounded stat-cached BFS over `.system_generated/subagents/*.json` (depth <= 4)
        var bfs: [(String, Int)] = [], enqueued = Set<String>()
        func enqueue(_ id: String, _ d: Int) { if !id.isEmpty && d <= 4 && enqueued.insert(id).inserted { bfs.append((id, d)) } }
        liveOrRecentRoots.forEach { enqueue($0, 0) }
        liveSwarm.filter { !isKilled($0) }.forEach { enqueue($0, 1) }
        for m in metaById.values where !m.parentConversationId.isEmpty && !isKilled(m.id) && Self.isRunningMeta(m) {
            if liveOrRecentRoots.contains(SessionLogic.resolveRootAncestor(for: m.id, parentById: parentById))
                || SessionLogic.shouldProbeRunningSubagentMeta(updatedAtMs: m.updatedAtMs, nowMs: nowMs) { enqueue(m.id, 1) }
        }
        var bIdx = 0
        while bIdx < bfs.count {
            let (pid, depth) = bfs[bIdx]
            bIdx += 1
            for rec in cachedSubagentRecords(parentId: pid) where !rec.conversationId.isEmpty && rec.conversationId != pid {
                if parentById[rec.conversationId] == nil { parentById[rec.conversationId] = pid }
                allSwarmWorkers.insert(rec.conversationId)
                guard !isKilled(rec.conversationId) else { continue }
                if rec.isAlive {
                    aliveSubagents.insert(rec.conversationId)
                    if depth < 4 { enqueue(rec.conversationId, depth + 1) }
                } else if depth < 4, let cm = metaById[rec.conversationId], Self.isRunningMeta(cm) { enqueue(rec.conversationId, depth + 1) }
            }
        }

        // Unified transitive roll-up for active children
        var candChildren = Set<String>()
        for cid in parentById.keys where !isKilled(cid) {
            if swarmActive.contains(cid) || aliveSubagents.contains(cid) { candChildren.insert(cid) }
            else if let m = metaById[cid], Self.isRunningMeta(m),
                    liveOrRecentRoots.contains(SessionLogic.resolveRootAncestor(for: cid, parentById: parentById))
                        || SessionLogic.shouldProbeRunningSubagentMeta(updatedAtMs: m.updatedAtMs, nowMs: nowMs) { candChildren.insert(cid) }
        }
        for (cid, m) in metaById where m.isInternal && !isKilled(cid) && parentById[cid] == nil
            && Self.isRunningMeta(m) && SessionLogic.shouldProbeRunningSubagentMeta(updatedAtMs: m.updatedAtMs, nowMs: nowMs) { candChildren.insert(cid) }

        var allActiveSubs = Set<String>(), childTx: [String: TranscriptCacheEntry] = [:], childDB: [String: ConversationDBTelemetry] = [:]
        func childState(_ cid: String) -> (TranscriptCacheEntry?, ConversationDBTelemetry?) {
            let tx = childTx[cid] ?? readCachedTranscript(sessionId: cid, needInstruction: false)
            if let tx = tx { childTx[cid] = tx }
            let db = childDB[cid] ?? readCachedConversationDBTelemetry(sessionId: cid, modelHint: tx?.tailSummary.latestModel)
            if let db = db { childDB[cid] = db }
            return (tx, db)
        }
        for cid in candChildren {
            let m = metaById[cid], killed = isKilled(cid)
            let rootId = parentById[cid] != nil ? SessionLogic.resolveRootAncestor(for: cid, parentById: parentById) : nil
            let (tx, db) = childState(cid)
            if (!killed && swarmActive.contains(cid)) || SessionLogic.isSubagentActivelyGenerating(
                rawStatus: m?.rawStatus, notFullyIdle: m?.notFullyIdle ?? false, killed: killed,
                isAliveDescriptor: !killed && aliveSubagents.contains(cid),
                transcriptSummary: tx?.tailSummary, transcriptFileMtime: tx?.mtime, now: now,
                hasLiveRoot: rootId.map(liveOrRecentRoots.contains) ?? false, metaUpdatedAt: m?.updatedAtMs.map { $0 / 1000.0 },
                hasLiveGeneratingDBStep: db?.activeGeneratingStep != nil, dbActivityMtime: db?.lastObservedActivityAt
            ) {
                if let rootId = rootId {
                    swarmBusyCoords.insert(rootId)
                    busyWorkersByCoord[rootId, default: []].insert(cid)
                }
                allActiveSubs.insert(cid)
            }
        }

        // Candidate live user conversations (CLI + Desktop + IDE + lockless CLI)
        struct Candidate { let id: String, pid: Int, cwd, surface: String, meta: ConvMeta? }
        var candidates: [Candidate] = [], seen = Set<String>(), preloadedTx: [String: TranscriptCacheEntry] = [:], preloadedDB: [String: ConversationDBTelemetry] = [:], probedLockless = Set<String>()

        for (cid, owner) in cliLockOwners {
            let m = metaById[cid]
            guard m?.killed != true, m?.isInternal != true, !allSwarmWorkers.contains(cid) else { continue }
            candidates.append(Candidate(id: cid, pid: owner.pid, cwd: !owner.cwd.isEmpty ? owner.cwd : (m?.cwd ?? homeDir), surface: "antigravity-cli", meta: m))
            seen.insert(cid)
        }
        for (cid, m) in metaById where !seen.contains(cid) && !m.killed && !m.isInternal && !allSwarmWorkers.contains(cid) {
            let cwd = m.cwd.isEmpty ? homeDir : m.cwd, surf = Self.activeApp(m, running: running, nowMs: nowMs)
            if surf.isDesktopOrIDE {
                if surf.isActive {
                    candidates.append(Candidate(id: cid, pid: surf.pid, cwd: cwd, surface: m.appDataDir, meta: m))
                    seen.insert(cid)
                }
            } else if m.appDataDir == "antigravity-cli", Self.isRunningMeta(m), SessionLogic.shouldProbeRunningSubagentMeta(updatedAtMs: m.updatedAtMs, nowMs: nowMs) {
                probedLockless.insert(cid)
                let tx = readCachedTranscript(sessionId: cid)
                let db = readCachedConversationDBTelemetry(sessionId: cid, modelHint: tx?.tailSummary.latestModel, maxActivityAgeForOpen: 600.0, now: now)
                if (tx?.tailSummary.lastStepHadError != true && db?.trailingFault == nil && (Self.isFresh(tx?.mtime, now: now, maxAge: 300) || Self.isFresh(db?.lastObservedActivityAt, now: now, maxAge: 300)))
                    || (db?.activeGeneratingStep != nil && Self.isFresh(db?.lastObservedActivityAt, now: now, maxAge: 600)) {
                    if let tx = tx { preloadedTx[cid] = tx }
                    if let db = db { preloadedDB[cid] = db }
                    candidates.append(Candidate(id: cid, pid: 0, cwd: cwd, surface: "antigravity-cli", meta: m))
                    seen.insert(cid)
                }
            }
        }
        for item in locklessCLIs where seen.insert("proc-\(item.pid)").inserted {
            candidates.append(Candidate(id: "proc-\(item.pid)", pid: item.pid, cwd: item.cwd, surface: "antigravity-cli", meta: nil))
        }

        // Resolve status, titles, instructions, context & TPS telemetry (keyed strictly by SessionKey!)
        var built: [SessionInfo] = []
        var titlesByKey: [SessionKey: String] = [:]
        var instructionsByKey: [SessionKey: String] = [:]
        var contextSnapsByKey: [SessionKey: SessionContextSnapshot] = [:]
        var busyForTPS = Set<String>(), samplesBySession: [String: [OutputTokenSample]] = [:], genBySession: [String: LiveGeneratingStep] = [:], hintBySession: [String: String] = [:]
        var activeBusyWorkers = Set<String>(), liveIds = Set<String>()

        func tpsKey(source: AgentSource, rawId: String) -> String {
            source == .antigravity ? rawId : "\(source.rawValue)\u{001F}\(rawId)"
        }

        func recordTelemetry(_ sid: String, _ tx: TranscriptCacheEntry?, _ db: ConversationDBTelemetry?) {
            busyForTPS.insert(sid)
            let merged = LiveTPSTracker.mergeSamples(transcript: tx?.tailSummary.recentOutputSamples ?? [], db: db?.completedSamples ?? [])
            if !merged.isEmpty { samplesBySession[sid] = merged }
            if let g = db?.activeGeneratingStep { genBySession[sid] = g }
            if let h = (tx?.tailSummary.latestModel ?? db?.latestModelId)?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty { hintBySession[sid] = h }
        }

        for c in candidates {
            liveIds.insert(c.id)
            let agyKey = SessionKey(source: .antigravity, rawId: c.id)
            let synth = c.id.hasPrefix("proc-"), tx = synth ? nil : (preloadedTx[c.id] ?? readCachedTranscript(sessionId: c.id))
            let hasWorkers = swarmBusyCoords.contains(c.id)
            let rootDB = synth ? nil : (preloadedDB[c.id] ?? readCachedConversationDBTelemetry(sessionId: c.id, modelHint: tx?.tailSummary.latestModel, maxActivityAgeForOpen: nil, now: now))
            let resolved = SessionLogic.resolveLiveSessionDetail(
                swarmWorkerBusy: hasWorkers,
                rawStatus: c.meta?.rawStatus,
                notFullyIdle: c.meta?.notFullyIdle ?? false,
                transcriptSummary: tx?.tailSummary,
                transcriptFileMtime: tx?.mtime,
                dbTelemetry: rootDB,
                now: now
            )
            let own = SessionLogic.resolveLiveSessionStatus(
                swarmWorkerBusy: false,
                rawStatus: c.meta?.rawStatus,
                notFullyIdle: c.meta?.notFullyIdle ?? false,
                transcriptSummary: tx?.tailSummary,
                transcriptFileMtime: tx?.mtime,
                now: now,
                waitingToolGate: rootDB?.activeWaitingToolGate,
                trailingFault: rootDB?.trailingFault
            )
            let status = resolved.status, waitFor = resolved.waitingFor
            let freshGen = rootDB?.activeGeneratingStep != nil && Self.isFresh(rootDB?.lastObservedActivityAt, now: now, maxAge: 120.0)
            if let used = tx?.tailSummary.latestContextUsedTokens ?? rootDB?.latestContextUsedTokens {
                let modelStr = tx?.tailSummary.latestModel ?? rootDB?.latestModelId ?? ""
                let cacheHit = tx?.tailSummary.latestCacheHitRatio ?? rootDB?.latestCacheHitRatio
                let lastPlannerAt = rootDB?.lastPlannerCompletedAt ?? tx?.tailSummary.lastPlannerTimestamp
                let compactions = max(rootDB?.compactionCount ?? 0, tx?.tailSummary.checkpointCount ?? 0)
                contextSnapsByKey[agyKey] = SessionContextSnapshot.make(
                    model: modelStr, usedTokens: used, cacheHitRatio: cacheHit,
                    runtimeContextLimit: rootDB?.runtimeContextLimit,
                    lastPlannerTurnAt: lastPlannerAt, now: Date(timeIntervalSince1970: now),
                    isLive: true, compactionCount: compactions
                )
            }
            if status == .busy {
                let pending = tx?.tailSummary.pendingToolNames ?? []
                let parked = !pending.isEmpty && pending.allSatisfy { $0 == "swarm_wait" } && rootDB?.activeGeneratingStep == nil
                if !parked && (!hasWorkers || own.status == .busy || freshGen) { recordTelemetry(c.id, tx, rootDB) }
            }
            for wid in busyWorkersByCoord[c.id] ?? [] where !isKilled(wid) {
                activeBusyWorkers.insert(wid)
                let (wtx, wdb) = childState(wid)
                recordTelemetry(wid, wtx, wdb)
            }
            if let t = AITitleReader.resolveTitle(annotation: synth ? nil : cachedAnnotationTitle(sessionId: c.id), dbTitle: c.meta?.title.trimmingCharacters(in: .whitespacesAndNewlines), swarmTitle: swarmTitles[c.id], fallbacks: [tx?.title]) {
                titlesByKey[agyKey] = t
            }
            if let inst = tx?.instruction, !inst.isEmpty { instructionsByKey[agyKey] = inst }
            else if let prev = TranscriptParse.cleaned(c.meta?.preview), !prev.isEmpty { instructionsByKey[agyKey] = prev }

            let txSec = tx?.tailSummary.lastStepAt.map(\.timeIntervalSince1970) ?? tx?.mtime ?? 0
            let bestMs = max(c.meta?.updatedAtMs ?? 0, max(txSec, rootDB?.lastObservedActivityAt ?? 0) * 1000)
            let validMs: Double? = bestMs > AITitleReader.minValidEpochSec * 1000 ? bestMs : nil
            let swarmWorkers = swarmCache[c.id]?.liveWorkerIds.count ?? 0
            built.append(SessionInfo(
                pid: c.pid, sessionId: c.id, cwd: c.cwd, status: status, waitingFor: waitFor,
                startedAt: validMs, updatedAt: validMs, statusUpdatedAt: validMs, version: nil, kind: "interactive",
                entrypoint: c.surface == AGYSurface.cli.rawValue ? "cli" : c.surface, surface: c.surface,
                waitingToolName: resolved.waitingToolName, hasError: resolved.hasError, faultReason: resolved.faultReason,
                swarmWorkerCount: swarmWorkers,
                liveActivity: status == .busy ? tx?.tailSummary.liveActivity : nil
            ))
        }

        for cid in allActiveSubs where !activeBusyWorkers.contains(cid) && !isKilled(cid) {
            let (ctx, cdb) = childState(cid)
            guard SessionLogic.isOrphanSubagentFresh(transcriptSummary: ctx?.tailSummary, transcriptFileMtime: ctx?.mtime, now: now, hasLiveGeneratingDBStep: cdb?.activeGeneratingStep != nil, dbActivityMtime: cdb?.lastObservedActivityAt) else { continue }
            activeBusyWorkers.insert(cid)
            recordTelemetry(cid, ctx, cdb)
        }

        // Read lightweight AGY delegations directory (read-only, stat-cached) so AGY -> Codex
        // badges, radar links, and takeover commands work even before ~/.codex ledger opt-in.
        let delegationManifests = loadCachedDelegationManifests()
        let alivePids = Set(procTable.keys)
        let activeDelegationManifests = SessionLogic.latestDelegations(delegationManifests).filter {
            $0.childSource == .codex && SessionLogic.isManifestLiveActive($0, alivePids: alivePids, now: now)
        }

        onAfterAGYPhaseBeforeExternal?()
        guard isScanCurrent(generation: generation, authEpoch: authSnapshot.epoch) else { return nil }

        var codexSummaries: [String: SessionLogic.CodexLiveSessionSummary] = [:]
        // Optional read-only external harness discovery (ONLY when enabled AND auth epoch is still current!)
        if authSnapshot.enabledSources.contains(.codex) {
            let isCodexCurrent: () -> Bool = { [self] in
                self.isScanCurrent(generation: generation, authEpoch: authSnapshot.epoch, requiring: .codex)
            }
            guard isCodexCurrent() else { return nil }
            collectCodexSessions(
                pids: running.codexPids,
                procTable: procTable,
                procStartTimes: procStartTimes,
                activeManifests: activeDelegationManifests,
                now: now,
                isCurrent: isCodexCurrent,
                built: &built,
                summaries: &codexSummaries
            )
            guard isScanCurrent(generation: generation, authEpoch: authSnapshot.epoch) else { return nil }
        } else if !currentSourceAuth().enabledSources.contains(.codex), !codexSessionCache.isEmpty {
            codexSessionCache.removeAll(keepingCapacity: false)
        }

        var claudeTPSBySession: [String: (samples: [OutputTokenSample], modelHint: String?)] = [:]
        if authSnapshot.enabledSources.contains(.claudeCode) {
            let isClaudeCurrent: () -> Bool = { [self] in
                self.isScanCurrent(generation: generation, authEpoch: authSnapshot.epoch, requiring: .claudeCode)
            }
            guard isClaudeCurrent() else { return nil }
            collectClaudeSessions(
                claudePids: running.claudePids,
                procTable: procTable,
                procStartTimes: procStartTimes,
                now: now,
                isCurrent: isClaudeCurrent,
                built: &built,
                titlesByKey: &titlesByKey,
                instructionsByKey: &instructionsByKey,
                contextSnapsByKey: &contextSnapsByKey,
                claudeTPSBySession: &claudeTPSBySession
            )
            guard isScanCurrent(generation: generation, authEpoch: authSnapshot.epoch) else { return nil }
        } else if !currentSourceAuth().enabledSources.contains(.claudeCode),
                  (!claudeTranscriptCache.isEmpty || !claudeTranscriptGlobMiss.isEmpty) {
            claudeTranscriptCache.removeAll(keepingCapacity: false)
            claudeTranscriptGlobMiss.removeAll(keepingCapacity: false)
        }

        let rawResolution = SessionLogic.reconcileDelegationsDetailed(
            sessions: built,
            manifests: delegationManifests,
            alivePids: alivePids,
            authorizedOrphanSources: authSnapshot.enabledSources.subtracting([.antigravity]),
            now: now
        )
        // Resolve metadata and TPS ONLY after delegation reconciliation (P1-5: draining/waiting/faulted
        // Claude or Codex sessions never pollute live TPS!).
        let activeByJob = Dictionary(uniqueKeysWithValues: activeDelegationManifests.map { ($0.jobId, $0) })
        for s in rawResolution.sessions {
            let sk = s.sessionKey
            let sid = s.sessionId
            if let t = s.title, !t.isEmpty, titlesByKey[sk] == nil { titlesByKey[sk] = t }
            let isDraining = rawResolution.drainingChildKeys.contains(sk)
            if s.source == .claudeCode {
                if !isDraining && s.status == .busy && !s.hasError, let cTps = claudeTPSBySession[sid] {
                    let tk = tpsKey(source: .claudeCode, rawId: sid)
                    busyForTPS.insert(tk)
                    if !cTps.samples.isEmpty { samplesBySession[tk] = cTps.samples }
                    if let m = cTps.modelHint, !m.isEmpty { hintBySession[tk] = m }
                }
                continue
            }
            guard s.source == .codex, let sum = codexSummaries[sid] else { continue }
            if let title = codexTitles.resolve(sessionId: sid, parsedTitle: sum.title) {
                titlesByKey[sk] = title
            }
            if let inst = sum.instruction { instructionsByKey[sk] = inst }
            let model = sum.model ?? s.delegationJobId.flatMap { activeByJob[$0]?.model }
            if let used = sum.contextUsedTokens {
                contextSnapsByKey[sk] = SessionContextSnapshot.make(
                    model: model ?? "gpt-codex", usedTokens: used, cacheHitRatio: sum.cacheHitRatio,
                    runtimeContextLimit: sum.contextWindowTokens,
                    lastPlannerTurnAt: sum.lastModelResponseAt.map(Date.init(timeIntervalSince1970:)),
                    now: Date(timeIntervalSince1970: now), isLive: true
                )
            }
            if !isDraining && s.status == .busy && !s.hasError {
                let tk = tpsKey(source: .codex, rawId: sid)
                busyForTPS.insert(tk)
                if !sum.recentOutputSamples.isEmpty { samplesBySession[tk] = sum.recentOutputSamples }
                if let model { hintBySession[tk] = model }
            }
        }

        let retained = liveIds.union(activeBusyWorkers).union(candChildren).union(probedLockless)
        transcriptCache = transcriptCache.filter { retained.contains($0.key) }
        conversationDBCache = conversationDBCache.filter { retained.contains($0.key) }
        annotationCache = annotationCache.filter { liveIds.contains($0.key) }
        swarmCache = swarmCache.filter { liveOrRecentRoots.contains($0.key) }
        subagentDirCache = subagentDirCache.filter { enqueued.contains($0.key) }

        guard isScanCurrent(generation: generation, authEpoch: authSnapshot.epoch) else { return nil }
        let liveTPS = tpsTracker.update(busySessionIds: busyForTPS, subagentIds: activeBusyWorkers, samplesBySession: samplesBySession, generatingBySession: genBySession, modelHintBySession: hintBySession, now: now)
        let ordered = SessionLogic.dedupBySessionKey(rawResolution.sessions).sorted {
            if $0.cwd != $1.cwd { return $0.cwd < $1.cwd }
            if $0.source != $1.source { return $0.source.rawValue < $1.source.rawValue }
            return $0.sessionId < $1.sessionId
        }
        let orderedResolution = DelegationResolution(
            sessions: ordered,
            originalParentStates: rawResolution.originalParentStates,
            originalParentActivities: rawResolution.originalParentActivities,
            originalParentWaitReasons: rawResolution.originalParentWaitReasons,
            delegationsByParent: rawResolution.delegationsByParent,
            orphanDelegations: rawResolution.orphanDelegations,
            itemByKey: rawResolution.itemByKey,
            itemByChildSessionKey: rawResolution.itemByChildSessionKey,
            orphanBySessionKey: rawResolution.orphanBySessionKey,
            drainingChildKeys: rawResolution.drainingChildKeys,
            observedSessionKeys: rawResolution.observedSessionKeys,
            syntheticSessionKeys: rawResolution.syntheticSessionKeys
        )
        // R3 P0-2: Only gather interactive OS/TTY targets for real observed pre-reconciliation sessions
        // (never inheriting a supervisor PID's terminal target onto a synthetic manifest placeholder!).
        let observedForTargets = ordered.filter {
            rawResolution.observedSessionKeys.contains($0.sessionKey)
                && !rawResolution.syntheticSessionKeys.contains($0.sessionKey)
        }
        let targetsByKey = gatherTargets(for: observedForTargets, procTable: procTable, running: running)
        let rawIdCounts = Dictionary(ordered.map { ($0.sessionId, 1) }, uniquingKeysWith: +)
        func projectUnambiguous<V>(_ map: [SessionKey: V]) -> [String: V] {
            var out: [String: V] = [:]
            for (k, v) in map where (rawIdCounts[k.rawId] ?? 0) <= 1 {
                out[k.rawId] = v
            }
            return out
        }
        func projectBestEffort<V>(_ map: [SessionKey: V]) -> [String: V] {
            var out: [String: V] = [:]
            for (k, v) in map where k.source != .antigravity { out[k.rawId] = v }
            for (k, v) in map where k.source == .antigravity { out[k.rawId] = v }
            return out
        }
        return SessionScan(
            scannedAt: now,
            sessions: ordered,
            resolution: orderedResolution,
            labels: resolveLabels(for: ordered),
            targets: projectUnambiguous(targetsByKey),
            targetsByKey: targetsByKey,
            titles: projectBestEffort(titlesByKey),
            titlesByKey: titlesByKey,
            instructions: projectBestEffort(instructionsByKey),
            instructionsByKey: instructionsByKey,
            contextSnapshots: projectBestEffort(contextSnapsByKey),
            contextSnapshotsByKey: contextSnapsByKey,
            liveTPS: liveTPS,
            enabledSources: authSnapshot.enabledSources,
            sourceAuthEpoch: authSnapshot.epoch,
            rawObservedSessions: built,
            delegationManifests: delegationManifests,
            alivePids: alivePids
        )
    }

    // MARK: - Native Darwin libproc Discovery (+ lsof fallback)

    private func snapshotProcTableNative() -> (table: [Int: SessionLogic.ProcRow], startTimes: [Int: Double]) {
        let est = proc_listallpids(nil, 0)
        guard est > 0 else { return ([:], [:]) }
        var pids = [pid_t](repeating: 0, count: max(256, Int(est) + Int(est) / 2))
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return ([:], [:]) }

        let limit = min(Int(count), pids.count), bsdSz = Int32(MemoryLayout<proc_bsdinfo>.stride), shortSz = Int32(MemoryLayout<proc_bsdshortinfo>.stride)
        var pathBuf = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN)), ttyBuf = [CChar](repeating: 0, count: 64)
        var table: [Int: SessionLogic.ProcRow] = [:]
        var startTimes: [Int: Double] = [:]
        table.reserveCapacity(limit)
        startTimes.reserveCapacity(limit)

        for i in 0..<limit where pids[i] > 0 {
            let pid = pids[i], pathLen = Int(proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)))
            let execPath = pathLen > 0 ? Self.cString(fromPath: pathBuf, count: pathLen) : nil
            var bsd = proc_bsdinfo()
            if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, bsdSz) == bsdSz {
                let name = Self.cString(fromTuple: &bsd.pbi_name)
                table[Int(pid)] = SessionLogic.ProcRow(ppid: Int(bsd.pbi_ppid), tty: resolveTTYName(bsd.e_tdev, &ttyBuf), comm: execPath ?? (!name.isEmpty ? name : Self.cString(fromTuple: &bsd.pbi_comm)))
                if bsd.pbi_start_tvsec > 0 {
                    startTimes[Int(pid)] = Double(bsd.pbi_start_tvsec) + Double(bsd.pbi_start_tvusec) * 1e-6
                }
            } else {
                var short = proc_bsdshortinfo()
                guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, shortSz) == shortSz else { continue }
                table[Int(pid)] = SessionLogic.ProcRow(ppid: Int(short.pbsi_ppid), tty: "??", comm: execPath ?? Self.cString(fromTuple: &short.pbsi_comm))
            }
        }
        return (table, startTimes)
    }

    private func resolveTTYName(_ rawDev: UInt32, _ buf: inout [CChar]) -> String {
        let signed = Int32(bitPattern: rawDev)
        guard rawDev != 0, rawDev != UInt32.max, signed != -1 else { return "??" }
        let dev = dev_t(signed)
        if let hit = ttyDevCache[dev] { return hit }
        guard let ptr = devname_r(dev, mode_t(S_IFCHR), &buf, Int32(buf.count)) else { return "??" }
        let name = String(cString: ptr)
        guard !name.isEmpty, name != "??" else { return "??" }
        if ttyDevCache.count >= 256 { ttyDevCache.removeAll(keepingCapacity: true) }
        ttyDevCache[dev] = name
        return name
    }

    private func discoverRunningProcesses(procTable: [Int: SessionLogic.ProcRow], enabledSources: Set<AgentSource>) -> RunningSurfaceApps {
        var out = RunningSurfaceApps()
        let wantCodex = enabledSources.contains(.codex)
        let wantClaude = enabledSources.contains(.claudeCode)
        for (pid, row) in procTable {
            let comm = row.comm
            if (comm as NSString).lastPathComponent == "agy" || comm.hasSuffix("/agy") {
                if processExists(pid) { out.agyPids.append(pid) }
            } else if wantCodex && SessionLogic.isCodexProcess(comm: comm) {
                if processExists(pid) { out.codexPids.append(pid) }
            } else if wantClaude && SessionLogic.isClaudeProcess(comm: comm) {
                if processExists(pid) { out.claudePids.append(pid) }
            } else if !comm.contains(".app/Contents/Frameworks/"), let bundle = SessionLogic.appBundlePath(fromExecPath: comm) {
                let lower = bundle.lowercased()
                if lower.hasSuffix("/antigravity ide.app") { out.ideApp = (pid, bundle) }
                else if lower.hasSuffix("/antigravity.app") { out.desktopApp = (pid, bundle) }
                else if wantCodex && lower.hasSuffix("/chatgpt.app") { out.chatGPTApp = (pid, bundle) }
                else if wantCodex && lower.hasSuffix("/codex.app") { out.codexApp = (pid, bundle) }
            }
        }
        return out
    }

    // MARK: - Optional Live Codex & Claude Code Discovery (Strictly Read-Only, Zero Subprocesses)

    private func procCwdNative(_ pid: Int) -> String? {
        var vnode = proc_vnodepathinfo()
        let vnodeSz = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid_t(pid), PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSz) == vnodeSz else { return nil }
        let cwd = Self.cString(fromTuple: &vnode.pvi_cdir.vip_path)
        return cwd.isEmpty ? nil : cwd
    }

    private func inspectCodexProcesses(pids: [Int], codexSessionsDir: String, isCurrent: () -> Bool) -> [Int: (cwd: String, jsonlPaths: [String])] {
        guard !pids.isEmpty, isCurrent() else { return [:] }
        let vnodeSz = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        let fdStride = MemoryLayout<proc_fdinfo>.stride
        let vfdSz = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
        var facts: [Int: (cwd: String, jsonlPaths: [String])] = [:]

        for pid in pids {
            guard isCurrent() else { return [:] }
            onExternalIOAttempt?(.codex, "proc", "pid:\(pid)")
            let cPid = pid_t(pid)
            var vnode = proc_vnodepathinfo()
            let cwd: String = (proc_pidinfo(cPid, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSz) == vnodeSz)
                ? Self.cString(fromTuple: &vnode.pvi_cdir.vip_path) : ""
            let fdBytes = proc_pidinfo(cPid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else {
                facts[pid] = (cwd, [])
                continue
            }
            let cap = max(64, Int(fdBytes) / fdStride + max(32, Int(fdBytes) / fdStride / 2))
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: cap)
            let got = proc_pidinfo(cPid, PROC_PIDLISTFDS, 0, &fds, Int32(cap * fdStride))
            guard got > 0 else {
                facts[pid] = (cwd, [])
                continue
            }
            var paths: [String] = []
            var seen = Set<String>()
            for i in 0..<min(Int(got) / fdStride, fds.count) where fds[i].proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var vfd = vnode_fdinfowithpath()
                if proc_pidfdinfo(cPid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &vfd, vfdSz) == vfdSz {
                    let p = Self.cString(fromTuple: &vfd.pvip.vip_path)
                    if SessionLogic.isCodexSessionJSONLPath(p, codexSessionsDir: codexSessionsDir), seen.insert(p).inserted {
                        paths.append(p)
                    }
                }
            }
            facts[pid] = (cwd, paths)
        }
        return facts
    }

    private func readCachedCodexSession(at path: String, isCurrent: () -> Bool) -> CodexSessionCacheEntry? {
        guard isCurrent() else { return nil }
        onExternalIOAttempt?(.codex, "file", path)
        guard let st = AppFS.stat(path), !st.isDir, st.size > 0 else { return nil }
        if let hit = codexSessionCache[path], hit.size == st.size, hit.mtime == st.mtime { return hit }
        guard isCurrent() else { return nil }
        // On first observation the prompt may already be outside both live slices.
        // Do a bounded wider head read once, then keep the normal polling budget.
        let previous = codexSessionCache[path]
        let priorSize = previous?.size ?? 0
        let cold = priorSize > st.size || (priorSize <= 256 * 1024 && previous?.summary.title == nil)
        let headBytes = cold && st.size > 256 * 1024 ? 2 * 1024 * 1024 : 32 * 1024
        guard isCurrent(), let ht = AppFS.readHeadTailData(at: path, headBytes: headBytes, tailBytes: 256 * 1024) else { return nil }
        let summary = SessionLogic.parseCodexLiveSession(headData: ht.head, tailData: ht.tail, fileMtime: st.mtime, homeDir: homeDir)
        let entry = CodexSessionCacheEntry(path: path, size: st.size, mtime: st.mtime, summary: summary)
        if isCurrent() { codexSessionCache[path] = entry }
        return entry
    }

    private func loadCachedDelegationManifests() -> [DelegationManifestRecord] {
        let dir = AGYLocator.delegationsDir(
            home: homeDir,
            envDelegationsDir: AGYLocator.resolvedDelegationsEnvDir(environment: ProcessInfo.processInfo.environment)
        )
        guard AppFS.isDir(dir), let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            if !delegationManifestCache.isEmpty { delegationManifestCache.removeAll(keepingCapacity: false) }
            return []
        }
        var seenPaths = Set<String>()
        var records: [DelegationManifestRecord] = []
        for name in entries.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let fullPath = (dir as NSString).appendingPathComponent(name)
            guard let st = AppFS.stat(fullPath), !st.isDir, st.size > 0, st.size <= 256 * 1024 else { continue }
            seenPaths.insert(fullPath)
            if let hit = delegationManifestCache[fullPath], hit.size == st.size, hit.mtime == st.mtime {
                if let rec = hit.record { records.append(rec) }
                continue
            }
            let parsed = (try? Data(contentsOf: URL(fileURLWithPath: fullPath))).flatMap {
                SessionLogic.parseDelegationManifestJSON($0, expectedFilename: name, manifestDir: dir)
            }
            delegationManifestCache[fullPath] = (st.size, st.mtime, parsed)
            if let rec = parsed { records.append(rec) }
        }
        if delegationManifestCache.count != seenPaths.count {
            delegationManifestCache = delegationManifestCache.filter { seenPaths.contains($0.key) }
        }
        return records
    }

    private func locateCodexRolloutJSONL(threadId: String, sessionsDir: String, startedAt: Date?, isCurrent: () -> Bool) -> String? {
        guard isCurrent(), AGYLocator.isSafeConversationId(threadId), AppFS.isDir(sessionsDir) else { return nil }
        let fm = FileManager.default
        let anchors: [Date] = [Date(), startedAt].compactMap { $0 }
        var dayDirs: [String] = []
        var seenDirs = Set<String>()
        for tz in [TimeZone.autoupdatingCurrent, TimeZone(secondsFromGMT: 0)!] {
            var cal = AppDate.gregorian
            cal.timeZone = tz
            for base in anchors {
                for delta in [0, -1, 1] {
                    guard isCurrent() else { return nil }
                    guard let d = cal.date(byAdding: .day, value: delta, to: base) else { continue }
                    let comps = cal.dateComponents([.year, .month, .day], from: d)
                    guard let y = comps.year, let mo = comps.month, let day = comps.day else { continue }
                    let dir = (((sessionsDir as NSString).appendingPathComponent(String(format: "%04d", y)) as NSString)
                        .appendingPathComponent(String(format: "%02d", mo)) as NSString)
                        .appendingPathComponent(String(format: "%02d", day))
                    if seenDirs.insert(dir).inserted, AppFS.isDir(dir) { dayDirs.append(dir) }
                }
            }
        }
        for dir in dayDirs {
            guard isCurrent() else { return nil }
            onExternalIOAttempt?(.codex, "dir", dir)
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            if let hit = files.sorted(by: >).first(where: { $0.hasSuffix(".jsonl") && $0.contains(threadId) }) {
                return (dir as NSString).appendingPathComponent(hit)
            }
        }
        return nil
    }

    private func collectCodexSessions(
        pids: [Int],
        procTable: [Int: SessionLogic.ProcRow],
        procStartTimes: [Int: Double],
        activeManifests: [DelegationManifestRecord],
        now: Double,
        isCurrent: () -> Bool,
        built: inout [SessionInfo],
        summaries: inout [String: SessionLogic.CodexLiveSessionSummary]
    ) {
        guard isCurrent() else { return }
        let envCodexHome = ProcessInfo.processInfo.environment["CODEX_HOME"]
        let sessionsDir = AGYLocator.codexSessionsDir(home: homeDir, envCodexHome: envCodexHome)
        let facts = inspectCodexProcesses(pids: pids.sorted(), codexSessionsDir: sessionsDir, isCurrent: isCurrent)
        guard isCurrent() else { return }
        var livePaths = Set<String>()

        // Collect actual observations only. Never apply manifest metadata, including
        // the start time or the CLI surface, to every FD of the same process.
        func observe(path: String, pid: Int, cwd: String, desktop: Bool, expectedThread: String? = nil) {
            guard isCurrent() else { return }
            livePaths.insert(path)
            guard let entry = readCachedCodexSession(at: path, isCurrent: isCurrent) else { return }
            let sum = entry.summary
            let stem = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let sid = sum.sessionId ?? (stem.isEmpty ? "codex-\(pid)" : stem)
            guard expectedThread == nil || expectedThread == sid, summaries[sid] == nil else { return }
            summaries[sid] = sum
            let resolved = sum.resolvedStatus(fileMtime: entry.mtime, now: now)
            let activity = sum.lastActivityAt ?? entry.mtime
            let updated = activity > AITitleReader.minValidEpochSec ? activity * 1000 : nil
            let fault = sum.hasError && resolved.status != .busy && resolved.status != .waiting
            built.append(SessionInfo(
                pid: pid, sessionId: sid, cwd: sum.cwd ?? (cwd.isEmpty ? homeDir : cwd),
                status: resolved.status, waitingFor: resolved.waitingFor,
                startedAt: procStartTimes[pid].map { $0 * 1000 },
                updatedAt: updated, statusUpdatedAt: updated, kind: "interactive",
                entrypoint: desktop ? "codex-app" : "cli", surface: desktop ? "codex-app" : "codex",
                waitingToolName: resolved.waitingToolName, hasError: fault,
                faultReason: fault ? sum.faultReason : nil, source: .codex,
                liveActivity: resolved.status == .busy ? sum.liveActivity : nil
            ))
        }

        let orderedPids = pids.sorted()
        for pid in orderedPids {
            guard isCurrent() else { return }
            guard let fact = facts[pid], !fact.jsonlPaths.isEmpty else { continue }
            let desktop = SessionLogic.resolveCodexTarget(table: procTable, pid: pid).isDesktopApp
            for path in fact.jsonlPaths.sorted() {
                guard isCurrent() else { return }
                observe(path: path, pid: pid, cwd: fact.cwd, desktop: desktop)
            }
        }
        // A path located from a manifest must never preempt a real open FD.
        for pid in orderedPids {
            guard isCurrent() else { return }
            guard let fact = facts[pid], fact.jsonlPaths.isEmpty else { continue }
            let desktop = SessionLogic.resolveCodexTarget(table: procTable, pid: pid).isDesktopApp
            let jobs = activeManifests.filter { $0.childPid == pid }
            if !jobs.isEmpty {
                // Headless jobs without a readable rollout are synthesized by reconciliation.
                for job in jobs {
                    guard isCurrent() else { return }
                    guard let tid = job.childThreadId, summaries[tid] == nil,
                          let path = locateCodexRolloutJSONL(threadId: tid, sessionsDir: sessionsDir, startedAt: job.startedAt, isCurrent: isCurrent) else { continue }
                    observe(path: path, pid: pid, cwd: fact.cwd, desktop: false, expectedThread: tid)
                }
            } else if (desktop || SessionLogic.devTTY(procTable[pid]?.tty) != nil), !fact.cwd.isEmpty {
                built.append(SessionInfo(
                    pid: pid, sessionId: "codex-proc-\(pid)", cwd: fact.cwd, status: .idle,
                    kind: "interactive", entrypoint: desktop ? "codex-app" : "cli",
                    surface: desktop ? "codex-app" : "codex", source: .codex
                ))
            }
        }
        if isCurrent() {
            codexSessionCache = codexSessionCache.filter { livePaths.contains($0.key) }
        }
    }

    private func locateClaudeTranscript(sessionId: String, projectsDir: String, isCurrent: () -> Bool) -> String? {
        guard isCurrent(), AGYLocator.isSafeConversationId(sessionId), AppFS.isDir(projectsDir) else { return nil }
        let fm = FileManager.default
        let targetName = "\(sessionId).jsonl"
        let direct = (projectsDir as NSString).appendingPathComponent(targetName)
        if let st = AppFS.stat(direct), !st.isDir { return direct }
        guard isCurrent() else { return nil }
        onExternalIOAttempt?(.claudeCode, "dir", projectsDir)
        guard let subdirs = try? fm.contentsOfDirectory(atPath: projectsDir) else { return nil }
        var best: (path: String, mtime: Double)?
        for dir in subdirs where !dir.hasPrefix(".") {
            guard isCurrent() else { return nil }
            let cand = ((projectsDir as NSString).appendingPathComponent(dir) as NSString).appendingPathComponent(targetName)
            if let st = AppFS.stat(cand), !st.isDir {
                if best == nil || st.mtime > best!.mtime { best = (cand, st.mtime) }
            }
        }
        return best?.path
    }

    private func collectClaudeSessions(
        claudePids: [Int],
        procTable: [Int: SessionLogic.ProcRow],
        procStartTimes: [Int: Double],
        now: Double,
        isCurrent: () -> Bool,
        built: inout [SessionInfo],
        titlesByKey: inout [SessionKey: String],
        instructionsByKey: inout [SessionKey: String],
        contextSnapsByKey: inout [SessionKey: SessionContextSnapshot],
        claudeTPSBySession: inout [String: (samples: [OutputTokenSample], modelHint: String?)]
    ) {
        guard isCurrent() else { return }
        let envCfg = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
        let sessionsDir = AGYLocator.claudeSessionsDir(home: homeDir, envConfigDir: envCfg)
        let projectsDir = AGYLocator.claudeProjectsDir(home: homeDir, envConfigDir: envCfg)
        let fm = FileManager.default

        var parsed: [SessionInfo] = []
        var hadRegistryFiles = false
        onExternalIOAttempt?(.claudeCode, "dir", sessionsDir)
        if let names = try? fm.contentsOfDirectory(atPath: sessionsDir) {
            let jsonNames = names.filter { $0.hasSuffix(".json") }
            hadRegistryFiles = !jsonNames.isEmpty
            for name in jsonNames {
                guard isCurrent() else { return }
                let path = (sessionsDir as NSString).appendingPathComponent(name)
                onExternalIOAttempt?(.claudeCode, "file", path)
                guard let data = fm.contents(atPath: path),
                      let info = SessionLogic.parse(jsonData: data),
                      SessionLogic.listable(info) else { continue }
                parsed.append(info)
            }
        }
        guard isCurrent() else { return }

        var liveClaude: [SessionInfo] = []
        if !parsed.isEmpty {
            for s in parsed {
                guard isCurrent() else { return }
                guard processExists(s.pid) else { continue }
                if let row = procTable[s.pid], !SessionLogic.isClaudeProcess(comm: row.comm) { continue }
                if let startEpoch = procStartTimes[s.pid], let recordedMs = s.startedAt {
                    if startEpoch - (recordedMs / 1000.0) > Self.pidReuseMarginSeconds { continue }
                }
                liveClaude.append(SessionInfo(
                    pid: s.pid, sessionId: s.sessionId, cwd: s.cwd, status: s.status, waitingFor: s.waitingFor,
                    startedAt: s.startedAt, updatedAt: s.updatedAt, statusUpdatedAt: s.statusUpdatedAt,
                    version: s.version, kind: s.kind, entrypoint: s.entrypoint ?? "cli",
                    surface: "claude", title: s.title, isInternal: s.isInternal, parentSessionId: s.parentSessionId,
                    waitingToolName: s.waitingToolName, hasError: s.hasError, faultReason: s.faultReason,
                    swarmWorkerCount: s.swarmWorkerCount, source: .claudeCode
                ))
            }
        } else if !hadRegistryFiles {
            for pid in claudePids.sorted() {
                guard isCurrent() else { return }
                let cwd = procCwdNative(pid) ?? ""
                let startedMs = procStartTimes[pid].map { $0 * 1000.0 }
                liveClaude.append(SessionInfo(
                    pid: pid, sessionId: "cc-proc-\(pid)", cwd: cwd, status: .unknown,
                    startedAt: startedMs, updatedAt: startedMs,
                    kind: "interactive", entrypoint: "cli", surface: "claude", source: .claudeCode
                ))
            }
        }

        let unique = SessionLogic.dedupBySessionKey(liveClaude)
        var liveClaudeIds = Set<String>()

        for s in unique {
            guard isCurrent() else { return }
            let sk = s.sessionKey
            liveClaudeIds.insert(s.sessionId)
            built.append(s)
            if s.sessionId.hasPrefix("cc-proc-") { continue }

            var path = claudeTranscriptCache[s.sessionId]?.path
            if path == nil || AppFS.stat(path!) == nil {
                if let lastMiss = claudeTranscriptGlobMiss[s.sessionId],
                   now - lastMiss < Self.claudeTranscriptGlobRetry {
                    continue
                }
                path = locateClaudeTranscript(sessionId: s.sessionId, projectsDir: projectsDir, isCurrent: isCurrent)
                guard isCurrent() else { return }
                if path == nil {
                    claudeTranscriptGlobMiss[s.sessionId] = now
                    continue
                }
                claudeTranscriptGlobMiss.removeValue(forKey: s.sessionId)
            }
            guard isCurrent(), let p = path, let st = AppFS.stat(p), !st.isDir else { continue }
            let entry: ClaudeTranscriptCacheEntry
            if let hit = claudeTranscriptCache[s.sessionId], hit.path == p, hit.size == st.size, hit.mtime == st.mtime {
                entry = hit
            } else {
                guard isCurrent() else { return }
                onExternalIOAttempt?(.claudeCode, "file", p)
                let sum = AITitleReader.summary(inFileAt: p, needInstruction: true, fileMtime: st.mtime)
                let cleanTitle = sum.title.flatMap { raw -> String? in
                    let t = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
                    return t.isEmpty ? nil : t
                }
                let cleanInst = sum.instruction.flatMap { raw -> String? in
                    let t = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
                    return t.isEmpty ? nil : t
                }
                entry = ClaudeTranscriptCacheEntry(path: p, size: st.size, mtime: st.mtime, title: cleanTitle, instruction: cleanInst, summary: sum)
                if isCurrent() { claudeTranscriptCache[s.sessionId] = entry }
            }
            if let t = entry.title { titlesByKey[sk] = t }
            if let i = entry.instruction { instructionsByKey[sk] = i }
            if let used = entry.summary.latestContextUsedTokens {
                contextSnapsByKey[sk] = SessionContextSnapshot.make(
                    model: entry.summary.latestModel ?? "claude",
                    usedTokens: used,
                    cacheHitRatio: entry.summary.latestCacheHitRatio,
                    lastPlannerTurnAt: entry.summary.lastPlannerTimestamp,
                    now: Date(timeIntervalSince1970: now),
                    isLive: true
                )
            }
            claudeTPSBySession[s.sessionId] = (
                samples: entry.summary.recentOutputSamples,
                modelHint: entry.summary.latestModel
            )
        }

        guard isCurrent() else { return }
        if !claudeTranscriptCache.isEmpty {
            claudeTranscriptCache = claudeTranscriptCache.filter { liveClaudeIds.contains($0.key) }
        }
        if !claudeTranscriptGlobMiss.isEmpty {
            claudeTranscriptGlobMiss = claudeTranscriptGlobMiss.filter { liveClaudeIds.contains($0.key) }
        }
    }

    private func processExists(_ pid: Int) -> Bool {
        guard pid > 0 else { return false }
        let r = kill(pid_t(pid), 0)
        return r == 0 || (r == -1 && errno == EPERM)
    }

    private func inspectCLIProcesses(pids: [Int]) -> [Int: (cwd: String, lockIds: [String])] {
        guard !pids.isEmpty else { return [:] }
        let vnodeSz = Int32(MemoryLayout<proc_vnodepathinfo>.stride), fdStride = MemoryLayout<proc_fdinfo>.stride, vfdSz = Int32(MemoryLayout<vnode_fdinfowithpath>.stride)
        var facts: [Int: (cwd: String, lockIds: [String])] = [:]

        for pid in pids {
            let cPid = pid_t(pid)
            var vnode = proc_vnodepathinfo()
            guard proc_pidinfo(cPid, PROC_PIDVNODEPATHINFO, 0, &vnode, vnodeSz) == vnodeSz else { continue }
            let cwd = Self.cString(fromTuple: &vnode.pvi_cdir.vip_path), fdBytes = proc_pidinfo(cPid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }
            let cap = max(64, Int(fdBytes) / fdStride + max(32, Int(fdBytes) / fdStride / 2))
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: cap)
            let got = proc_pidinfo(cPid, PROC_PIDLISTFDS, 0, &fds, Int32(cap * fdStride))
            guard got > 0 else { continue }
            var lockIds: [String] = [], seen = Set<String>()
            for i in 0..<min(Int(got) / fdStride, fds.count) where fds[i].proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var vfd = vnode_fdinfowithpath()
                if proc_pidfdinfo(cPid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &vfd, vfdSz) == vfdSz,
                   let cid = SessionLogic.extractPresenceLockId(fromPath: Self.cString(fromTuple: &vfd.pvip.vip_path)),
                   seen.insert(cid).inserted { lockIds.append(cid) }
            }
            facts[pid] = (cwd, lockIds)
        }

        let fallback = pids.filter { facts[$0] == nil && processExists($0) }
        if !fallback.isEmpty,
           let out = ProcessRunner.run("/usr/sbin/lsof", ["-n", "-P", "-F", "pcfn", "-p", fallback.map(String.init).joined(separator: ",")])?.output {
            var cwds: [Int: String] = [:], locks: [Int: [String]] = [:]
            for item in SessionLogic.parseLsofPresence(out) {
                if let cwd = item.cwd, !cwd.isEmpty { cwds[item.pid] = cwd }
                locks[item.pid, default: []].append(item.conversationId)
            }
            let lockless = fallback.filter { locks[$0] == nil }
            if !lockless.isEmpty,
               let cwdOut = ProcessRunner.run("/usr/sbin/lsof", ["-a", "-p", lockless.map(String.init).joined(separator: ","), "-d", "cwd", "-Fpn"])?.output {
                for (p, c) in SessionLogic.parseLsofCwds(cwdOut) { cwds[p] = c }
            }
            for pid in fallback { facts[pid] = (cwds[pid] ?? "", locks[pid] ?? []) }
        }
        return facts
    }

    private static func cString<T>(fromTuple tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { raw in String(decoding: raw.prefix(raw.firstIndex(of: 0) ?? raw.count), as: UTF8.self) }
    }

    private static func cString(fromPath buf: [CChar], count: Int) -> String {
        guard count > 0 else { return "" }
        return buf.withUnsafeBytes { raw in
            let s = raw.prefix(min(count, raw.count))
            return String(decoding: s.prefix(s.firstIndex(of: 0) ?? s.count), as: UTF8.self)
        }
    }

    // MARK: - Conversation Metadata (SQLite + JSON Cache)

    private func loadMergedConversationMetadata() -> [String: ConvMeta] {
        let jsonRows = loadJSONMetadataCached(), dbRows = loadSQLiteSummariesCached()
        if !mergedMetaDirty { return cachedMergedMeta }
        mergedMetaDirty = false
        if dbRows.isEmpty { cachedMergedMeta = jsonRows; return jsonRows }
        if jsonRows.isEmpty { cachedMergedMeta = dbRows; return dbRows }
        var merged = jsonRows
        for (id, db) in dbRows { merged[id] = merged[id].map { SessionLogic.mergeConversationSummaryRows($0, db) } ?? db }
        cachedMergedMeta = merged
        return merged
    }

    private func loadJSONMetadataCached() -> [String: ConvMeta] {
        let path = AGYLocator.conversationMetadataJSONPath(home: homeDir)
        guard let st = AppFS.stat(path), !st.isDir else {
            if cachedJSONStamp.size != -1 { mergedMetaDirty = true }
            cachedJSONStamp = (0, -1)
            cachedJSONRows.removeAll(keepingCapacity: false)
            return [:]
        }
        if st.mtime == cachedJSONStamp.mtime && st.size == cachedJSONStamp.size { return cachedJSONRows }
        return autoreleasepool {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped),
                  !data.isEmpty else { return cachedJSONRows }
            let parsed = SessionLogic.parseConversationMetadataJSON(data)
            guard !parsed.isEmpty || data.count <= 64 else { return cachedJSONRows }
            var out: [String: ConvMeta] = [:]
            out.reserveCapacity(parsed.count)
            for (cid, agy) in parsed {
                out[cid] = ConvMeta(
                    id: agy.conversationId, title: agy.title ?? "", preview: TranscriptParse.cleaned(agy.preview) ?? "", stepCount: agy.stepCount,
                    updatedAtMs: agy.effectiveUpdatedAtMs, cwd: agy.primaryWorkspace ?? "", rawStatus: agy.status ?? "",
                    notFullyIdle: agy.notFullyIdle, killed: agy.isKilled, isInternal: SessionLogic.isSubagentOrInternal(agy),
                    parentConversationId: agy.parentConversationId ?? "", appDataDir: agy.appDataDir ?? AGYSurface.cli.rawValue, source: "", dbSurface: AGYSurface.cli.rawValue
                )
            }
            cachedJSONStamp = (st.mtime, st.size)
            cachedJSONRows = out
            mergedMetaDirty = true
            return out
        }
    }

    private func loadSQLiteSummariesCached() -> [String: ConvMeta] {
        let existing = AGYLocator.conversationSummariesDBPaths(home: homeDir, envDataDir: envDataDir).compactMap { i in AppFS.dbWalStamp(at: i.path).map { (i.surface, i.path, $0) } }
        guard !existing.isEmpty else {
            if !cachedDBRows.isEmpty { mergedMetaDirty = true }
            cachedDBHealthy = false
            cachedDBRows.removeAll(keepingCapacity: false)
            cachedSQLiteByPath.removeAll(keepingCapacity: false)
            return [:]
        }
        let pathSet = Set(existing.map(\.1)), pruned = cachedSQLiteByPath.count != pathSet.count
        if pruned { cachedSQLiteByPath = cachedSQLiteByPath.filter { pathSet.contains($0.key) } }
        if cachedDBHealthy && !pruned && existing.allSatisfy({ cachedSQLiteByPath[$0.1]?.stamp == $0.2 }) { return cachedDBRows }

        var allHealthy = true, anyData = false
        for (surface, path, stamp) in existing {
            if let hit = cachedSQLiteByPath[path], hit.stamp == stamp { anyData = true }
            else if let rawRows = AppSQLite.readConversationSummaries(at: path) {
                var rows: [String: ConvMeta] = [:]
                for r in rawRows {
                    let dir = (surface != .cli && r.source.uppercased().contains("CLI")) ? AGYSurface.cli.rawValue : (r.rawAppDataDir.isEmpty ? surface.rawValue : r.rawAppDataDir)
                    rows[r.id] = ConvMeta(
                        id: r.id, title: r.title, preview: TranscriptParse.cleaned(r.preview) ?? "", stepCount: r.stepCount,
                        updatedAtMs: AITitleReader.parseEpochSec(r.lastModifiedRaw).map { $0 * 1000.0 },
                        cwd: r.workspacePath, rawStatus: r.status, notFullyIdle: r.notFullyIdle, killed: r.killed,
                        isInternal: !r.parentId.isEmpty || r.nestingDepth > 0, parentConversationId: r.parentId,
                        appDataDir: dir, source: r.source, dbSurface: surface.rawValue
                    )
                }
                cachedSQLiteByPath[path] = (stamp, rows)
                anyData = true
            } else {
                allHealthy = false
                if cachedSQLiteByPath[path] != nil { anyData = true }
            }
        }
        guard anyData else { return cachedDBRows }
        if existing.count == 1, let single = cachedSQLiteByPath[existing[0].1]?.rows {
            cachedDBRows = single
        } else {
            var out: [String: ConvMeta] = [:]
            for (_, path, _) in existing {
                for (cid, row) in cachedSQLiteByPath[path]?.rows ?? [:] { out[cid] = out[cid].map { SessionLogic.mergeConversationSummaryRows($0, row) } ?? row }
            }
            cachedDBRows = out
        }
        cachedDBHealthy = allHealthy
        mergedMetaDirty = true
        return cachedDBRows
    }

    // MARK: - Stat-Gated Per-Session Caches

    private func readCachedTranscript(sessionId: String, needInstruction: Bool = true) -> TranscriptCacheEntry? {
        let path = transcriptCache[sessionId]?.path ?? AITitleReader.transcriptPath(sessionId: sessionId, home: homeDir, envDataDir: envDataDir)
        guard let p = path, let st = AppFS.stat(p), !st.isDir else { return nil }
        if let hit = transcriptCache[sessionId], hit.path == p, hit.size == st.size, hit.mtime == st.mtime, (!needInstruction || hit.fetchedInstruction || hit.instruction != nil) { return hit }
        let prev = transcriptCache[sessionId]
        let fastTail = !needInstruction || (prev != nil && prev?.path == p && st.size > prev!.size && (st.size - prev!.size) <= 128 * 1024 && prev?.instruction != nil)
        let sum = AITitleReader.summary(inFileAt: p, needInstruction: needInstruction, fileMtime: st.mtime, maxWindowBytes: fastTail ? 256 * 1024 : 4 * 1024 * 1024)
        let entry = TranscriptCacheEntry(path: p, size: st.size, mtime: st.mtime, fetchedInstruction: needInstruction, title: sum.title ?? prev?.title, instruction: sum.instruction ?? prev?.instruction, tailSummary: sum)
        transcriptCache[sessionId] = entry
        return entry
    }

    private func readCachedConversationDBTelemetry(sessionId: String, modelHint: String?, maxActivityAgeForOpen: TimeInterval? = nil, now: Double? = nil) -> ConversationDBTelemetry? {
        guard AGYLocator.isSafeConversationId(sessionId) else { return nil }
        let candidates = AGYLocator.candidateConversationDBPaths(home: homeDir, conversationId: sessionId, envDataDir: envDataDir)
        guard let chosen = candidates.compactMap({ p in AppFS.dbWalStamp(at: p).map { (p, $0) } }).max(by: { $0.1.activityMtime < $1.1.activityMtime }) else {
            conversationDBCache.removeValue(forKey: sessionId)
            return nil
        }
        let cleanHint = modelHint?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if let hit = conversationDBCache[sessionId], hit.path == chosen.0, hit.stamp == chosen.1, hit.hint == cleanHint { return hit.tel }
        if let maxAge = maxActivityAgeForOpen, let nowTs = now, !(chosen.1.activityMtime > AITitleReader.minValidEpochSec && (nowTs - chosen.1.activityMtime) <= maxAge) { return nil }

        let result: (rows: [ConversationDBStepRow]?, genBlob: Data?, incompatible: Bool) = AppSQLite.withReadOnly(at: chosen.0) { db in
            guard let cols = AppSQLite.tableColumns(in: db, table: "steps") else { return (nil, nil, false) }
            guard cols.contains("idx"), cols.contains("step_type"), cols.contains("status"), cols.contains("metadata") else { return (nil, nil, true) }
            let payloadExpr = cols.contains("step_payload")
                ? "CASE WHEN status = \(ConversationDBStepDecoder.generatingStatusCode) OR step_type = \(ConversationDBStepDecoder.errorMessageStepType) THEN step_payload ELSE NULL END"
                : "NULL"
            let errExpr = cols.contains("error_details") ? "error_details" : "NULL"
            var rows: [ConversationDBStepRow] = [], seenIdx = Set<Int>(), plannerCount = 0
            let rc = AppSQLite.stepEach(db, sql: "SELECT idx, step_type, status, metadata, \(payloadExpr), \(errExpr) FROM steps ORDER BY idx DESC LIMIT 12") { s in
                let idx = Int(sqlite3_column_int(s, 0))
                let stype = Int(sqlite3_column_int(s, 1))
                let st = Int(sqlite3_column_int(s, 2))
                if seenIdx.insert(idx).inserted {
                    if stype == ConversationDBStepDecoder.plannerResponseStepType { plannerCount &+= 1 }
                    rows.append(ConversationDBStepRow(
                        stepIndex: idx, stepType: stype, status: st,
                        metadata: AppSQLite.bytes(s, 3) ?? Data(),
                        stepPayload: AppSQLite.bytes(s, 4),
                        errorDetails: AppSQLite.bytes(s, 5)
                    ))
                }
            }
            guard rc == SQLITE_DONE else { return (nil, nil, rc == SQLITE_ERROR) }
            if plannerCount < 4 {
                _ = AppSQLite.stepEach(db, sql: "SELECT idx, step_type, status, metadata, \(payloadExpr) FROM steps WHERE step_type = \(ConversationDBStepDecoder.plannerResponseStepType) ORDER BY idx DESC LIMIT 8") { s in
                    let idx = Int(sqlite3_column_int(s, 0))
                    guard seenIdx.insert(idx).inserted else { return }
                    rows.append(ConversationDBStepRow(
                        stepIndex: idx, stepType: Int(sqlite3_column_int(s, 1)), status: Int(sqlite3_column_int(s, 2)),
                        metadata: AppSQLite.bytes(s, 3) ?? Data(),
                        stepPayload: AppSQLite.bytes(s, 4)
                    ))
                }
            }
            var genBlob: Data? = nil
            if let gmCols = AppSQLite.tableColumns(in: db, table: "gen_metadata"), gmCols.contains("data") {
                var largeRowId: Int64?
                _ = AppSQLite.stepEach(
                    db,
                    sql: "SELECT rowid, LENGTH(data), CASE WHEN LENGTH(data) <= 32768 THEN data ELSE NULL END FROM gen_metadata ORDER BY idx DESC LIMIT 1"
                ) { s in
                    guard genBlob == nil && largeRowId == nil else { return }
                    let rId = sqlite3_column_int64(s, 0)
                    let totalLen = Int(sqlite3_column_int64(s, 1))
                    if totalLen > 32768 && sqlite3_column_type(s, 2) == SQLITE_NULL {
                        largeRowId = rId
                    } else if totalLen > 0 {
                        genBlob = AppSQLite.bytes(s, 2)
                    }
                }
                if let rId = largeRowId {
                    genBlob = Self.readCompactGenMetadataProjection(db: db, rowId: rId)
                }
            }
            return (rows, genBlob, false)
        } ?? (nil, nil, false)

        if let rows = result.rows {
            let tel = ConversationDBStepDecoder.decode(
                rows: rows,
                genMetadataBlob: result.genBlob,
                modelHint: cleanHint,
                lastObservedActivityAt: chosen.1.activityMtime > AITitleReader.minValidEpochSec ? chosen.1.activityMtime : nil
            )
            conversationDBCache[sessionId] = (chosen.0, chosen.1, cleanHint, tel)
            return tel
        }
        if result.incompatible { conversationDBCache[sessionId] = (chosen.0, chosen.1, cleanHint, nil) }
        return nil
    }

    /// Streams only subfields `f1=9` (contextLimit) and `f1=19` (modelId) out of a >32 KB `gen_metadata.data` row
    /// via `sqlite3_blob_open` so 60 MB prompt payloads are never copied into heap `Data`.
    private static func readCompactGenMetadataProjection(db: OpaquePointer, rowId: Int64) -> Data? {
        var bh: OpaquePointer?
        guard sqlite3_blob_open(db, "main", "gen_metadata", "data", rowId, 0, &bh) == SQLITE_OK, let handle = bh else {
            if let bh = bh { sqlite3_blob_close(bh) }
            var fb: Data?
            _ = AppSQLite.stepEach(db, sql: "SELECT data FROM gen_metadata WHERE rowid = \(rowId) LIMIT 1") { s in
                if fb == nil { fb = AppSQLite.bytes(s, 0) }
            }
            _ = sqlite3_db_release_memory(db)
            return fb
        }
        defer { sqlite3_blob_close(handle) }
        let total = Int(sqlite3_blob_bytes(handle))
        guard total > 0 else { return nil }

        var win = [UInt8](repeating: 0, count: 4096)
        var winStart = -1, winLen = 0
        func byteAt(_ pos: Int) -> UInt8? {
            guard pos >= 0 && pos < total else { return nil }
            if pos < winStart || pos >= winStart &+ winLen {
                let req = min(4096, total &- pos)
                let ok = win.withUnsafeMutableBufferPointer { buf in
                    sqlite3_blob_read(handle, buf.baseAddress, Int32(req), Int32(pos)) == SQLITE_OK
                }
                guard ok else { return nil }
                winStart = pos
                winLen = req
            }
            return win[pos &- winStart]
        }
        func readVarint(_ pos: inout Int, _ lim: Int) -> UInt64? {
            guard pos < lim, let b0 = byteAt(pos) else { return nil }
            pos &+= 1
            if b0 < 0x80 { return UInt64(b0) }
            var res = UInt64(b0 & 0x7F), shift: UInt64 = 7
            while shift < 64 {
                guard pos < lim, let b = byteAt(pos) else { return nil }
                pos &+= 1
                if shift == 63 && b > 1 { return nil }
                res |= UInt64(b & 0x7F) << shift
                if b < 0x80 { return res }
                shift &+= 7
            }
            return nil
        }
        func skip(_ pos: Int, _ lim: Int, _ wt: UInt64) -> Int? {
            switch wt {
            case 0: var p = pos; return readVarint(&p, lim) != nil ? p : nil
            case 1: return pos &+ 8 <= lim ? pos &+ 8 : nil
            case 2:
                var p = pos
                guard let ln = readVarint(&p, lim), ln <= UInt64(lim &- p) else { return nil }
                return p &+ Int(ln)
            case 5: return pos &+ 4 <= lim ? pos &+ 4 : nil
            default: return nil
            }
        }
        func appendVarint(_ v: UInt64, to out: inout [UInt8]) {
            var x = v
            while x >= 0x80 { out.append(UInt8((x & 0x7F) | 0x80)); x >>= 7 }
            out.append(UInt8(x))
        }

        var innerBytes: [UInt8] = []
        var pos = 0
        while pos < total {
            guard let tag = readVarint(&pos, total), (tag >> 3) > 0 else { break }
            let fn = tag >> 3, wt = tag & 7
            if fn == 1 && wt == 2 {
                guard let ln = readVarint(&pos, total), ln <= UInt64(total &- pos) else { break }
                var cp = pos
                let ce = pos &+ Int(ln)
                pos = ce
                while cp < ce {
                    let fieldStart = cp
                    guard let t1 = readVarint(&cp, ce), (t1 >> 3) > 0 else { break }
                    let f1 = t1 >> 3, w1 = t1 & 7
                    if w1 == 2 {
                        guard let l1 = readVarint(&cp, ce), l1 <= UInt64(ce &- cp) else { break }
                        let fl = Int(l1)
                        let fieldEnd = cp &+ fl
                        if (f1 == 9 || f1 == 19), fieldEnd &- fieldStart <= 8192 {
                            let sliceLen = fieldEnd &- fieldStart
                            var tmp = [UInt8](repeating: 0, count: sliceLen)
                            let ok = tmp.withUnsafeMutableBufferPointer { buf in
                                sqlite3_blob_read(handle, buf.baseAddress, Int32(sliceLen), Int32(fieldStart)) == SQLITE_OK
                            }
                            if ok { innerBytes.append(contentsOf: tmp) }
                        }
                        cp = fieldEnd
                    } else {
                        guard let nxt = skip(cp, ce, w1) else { break }
                        cp = nxt
                    }
                }
            } else {
                guard let nxt = skip(pos, total, wt) else { break }
                pos = nxt
            }
        }
        guard !innerBytes.isEmpty else { return Data() }
        var envelope: [UInt8] = [0x0A] // field 1, wire type 2
        appendVarint(UInt64(innerBytes.count), to: &envelope)
        envelope.append(contentsOf: innerBytes)
        return Data(envelope)
    }

    private func cachedAnnotationTitle(sessionId: String) -> String? {
        guard AGYLocator.isSafeConversationId(sessionId) else { return nil }
        for path in AGYLocator.candidateAnnotationPaths(home: homeDir, conversationId: sessionId, envDataDir: envDataDir) {
            guard let st = AppFS.stat(path), !st.isDir else { continue }
            if let hit = annotationCache[sessionId], hit.path == path, hit.mtime == st.mtime { return hit.title }
            let title = (try? String(contentsOfFile: path, encoding: .utf8)).flatMap(TranscriptParse.parseAnnotationTitle)?.nilIfEmpty
            annotationCache[sessionId] = (path, st.mtime, title)
            return title
        }
        annotationCache.removeValue(forKey: sessionId)
        return nil
    }

    private func cachedSwarmInfo(sessionId: String) -> SwarmCacheEntry? {
        guard let (path, st) = AGYLocator.brainDirs(home: homeDir, envDataDir: envDataDir)
            .map({ AGYLocator.swarmMembersPath(brainDir: $0, conversationId: sessionId) })
            .lazy.compactMap({ p in AppFS.stat(p).map { (p, $0) } }).first else { return nil }
        if let hit = swarmCache[sessionId], hit.size == st.size, hit.mtime == st.mtime { return hit.workerIds.isEmpty && hit.title == nil ? nil : hit }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let parsed = SessionLogic.parseSwarmMembersJSON(data) else {
            swarmCache[sessionId] = SwarmCacheEntry(size: st.size, mtime: st.mtime, title: nil, workerIds: [], activeWorkerIds: [], liveWorkerIds: [], killedWorkerIds: [])
            return nil
        }
        let workers = parsed.members.filter { $0.role == "worker" && !$0.conversationId.isEmpty }
        let entry = SwarmCacheEntry(
            size: st.size, mtime: st.mtime, title: parsed.title, workerIds: Set(workers.map(\.conversationId)),
            activeWorkerIds: Set(workers.filter { $0.name != "monitor" && $0.isActivelyWorking }.map(\.conversationId)),
            liveWorkerIds: Set(workers.filter { !$0.killed }.map(\.conversationId)), killedWorkerIds: Set(workers.filter(\.killed).map(\.conversationId))
        )
        swarmCache[sessionId] = entry
        return entry
    }

    private func cachedSubagentRecords(parentId: String) -> [SubagentRecord] {
        let dirMatch: (String, AppFS.Stat)? = {
            if let c = subagentDirCache[parentId], let st = AppFS.stat(c.dirPath), st.isDir { return (c.dirPath, st) }
            return AGYLocator.brainDirs(home: homeDir, envDataDir: envDataDir).lazy
                .map { AGYLocator.subagentsDir(brainDir: $0, conversationId: parentId) }
                .compactMap { p in AppFS.stat(p).flatMap { $0.isDir ? (p, $0) : nil } }.first
        }()
        guard let (dirPath, dirSt) = dirMatch else {
            subagentDirCache.removeValue(forKey: parentId)
            return []
        }

        func loadFile(_ name: String, prev: SubFile?) -> (entry: SubFile?, changed: Bool) {
            let fp = (dirPath as NSString).appendingPathComponent(name)
            guard let st = AppFS.stat(fp), !st.isDir else { return (nil, prev != nil) }
            if let prev = prev, prev.size == st.size, prev.mtime == st.mtime { return (prev, false) }
            return ((st.size, st.mtime, (try? Data(contentsOf: URL(fileURLWithPath: fp))).flatMap(SessionLogic.parseSubagentRecordJSON)), true)
        }
        func rebuild(_ files: [String: SubFile]) -> ([SubagentRecord], [String]) {
            var recs: [SubagentRecord] = [], recheck: [String] = []
            for name in files.keys.sorted() {
                if let r = files[name]?.record {
                    recs.append(r)
                    if r.isAlive { recheck.append(name) }
                } else { recheck.append(name) }
            }
            return (recs, recheck)
        }

        if var hit = subagentDirCache[parentId], hit.dirPath == dirPath, hit.dirMtime == dirSt.mtime, hit.dirSize == dirSt.size {
            var changed = false
            for name in hit.recheckFilenames {
                let res = loadFile(name, prev: hit.files[name])
                if res.changed {
                    changed = true
                    hit.files[name] = res.entry
                }
            }
            if changed {
                (hit.records, hit.recheckFilenames) = rebuild(hit.files)
                subagentDirCache[parentId] = hit
            }
            return hit.records
        }

        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { return subagentDirCache[parentId]?.records ?? [] }
        let prevFiles = (subagentDirCache[parentId]?.dirPath == dirPath) ? (subagentDirCache[parentId]?.files ?? [:]) : [:]
        var nextFiles: [String: SubFile] = [:]
        for name in entries where name.hasSuffix(".json") {
            if let item = loadFile(name, prev: prevFiles[name]).entry { nextFiles[name] = item }
        }
        let (recs, recheck) = rebuild(nextFiles)
        subagentDirCache[parentId] = SubagentDirCacheEntry(dirPath: dirPath, dirMtime: dirSt.mtime, dirSize: dirSt.size, files: nextFiles, records: recs, recheckFilenames: recheck)
        return recs
    }

    // MARK: - Jump Targeting & Zero-Subprocess Git Labels

    private func gatherTargets(for sessions: [SessionInfo], procTable: [Int: SessionLogic.ProcRow], running: RunningSurfaceApps) -> [SessionKey: SessionTarget] {
        guard !sessions.isEmpty else {
            targetCache.removeAll()
            return [:]
        }
        let live = Set(sessions.map(\.sessionKey))
        var result: [SessionKey: SessionTarget] = [:]
        for s in sessions {
            let sk = s.sessionKey
            let surface = s.surface ?? s.entrypoint ?? "cli"
            if surface == "antigravity" || surface == "antigravity-ide" {
                let isIDE = surface == "antigravity-ide", app = isIDE ? running.ideApp : running.desktopApp
                let info = terminalAppInfo(bundlePath: app?.bundlePath ?? (isIDE ? "/Applications/Antigravity IDE.app" : "/Applications/Antigravity.app"))
                result[sk] = SessionTarget(tty: nil, terminal: .unknown, appName: info.name ?? (isIDE ? "Antigravity IDE" : "Antigravity"), bundleId: info.bundleId, appPid: app?.pid, multiplexed: false, cwd: s.cwd, surface: surface)
            } else if s.source == .codex {
                let isDelegated = (s.delegationJobId != nil || s.kind == "delegated")
                if let hit = targetCache[sk], hit.pid == s.pid, !(isDelegated && hit.target.surface == "codex-app") {
                    result[sk] = hit.target
                } else {
                    let resolved = SessionLogic.resolveCodexTarget(table: procTable, pid: s.pid)
                    let pt = resolved.procTarget
                    if !isDelegated && (resolved.isDesktopApp || surface == "codex-app") {
                        let fallbackApp = running.codexApp ?? running.chatGPTApp
                        let bundlePath = pt.appBundlePath ?? fallbackApp?.bundlePath ?? "/Applications/ChatGPT.app"
                        let info = terminalAppInfo(bundlePath: bundlePath)
                        let target = SessionTarget(
                            tty: nil, terminal: .unknown,
                            appName: info.name ?? "ChatGPT", bundleId: info.bundleId,
                            appPid: pt.appPid ?? fallbackApp?.pid, multiplexed: false,
                            cwd: s.cwd, surface: "codex-app"
                        )
                        result[sk] = target
                        if pt.pidPresent { targetCache[sk] = (s.pid, target) }
                    } else {
                        let info = pt.appBundlePath.map(terminalAppInfo)
                        let target = SessionTarget(
                            tty: pt.tty, terminal: pt.terminal,
                            appName: info?.name, bundleId: info?.bundleId,
                            appPid: pt.appPid, multiplexed: pt.multiplexed,
                            cwd: s.cwd, surface: "codex"
                        )
                        result[sk] = target
                        if pt.pidPresent { targetCache[sk] = (s.pid, target) }
                    }
                }
            } else if let hit = targetCache[sk], hit.pid == s.pid {
                result[sk] = hit.target
            } else {
                let pt = SessionLogic.resolveTarget(table: procTable, pid: s.pid), info = pt.appBundlePath.map(terminalAppInfo)
                let resolvedSurface = (s.source == .claudeCode) ? "claude" : "antigravity-cli"
                let target = SessionTarget(tty: pt.tty, terminal: pt.terminal, appName: info?.name, bundleId: info?.bundleId, appPid: pt.appPid, multiplexed: pt.multiplexed, cwd: s.cwd, surface: resolvedSurface)
                result[sk] = target
                if pt.pidPresent { targetCache[sk] = (s.pid, target) }
            }
        }
        targetCache = targetCache.filter { live.contains($0.key) }
        return result
    }

    private func terminalAppInfo(bundlePath: String) -> (bundleId: String?, name: String?) {
        if let hit = terminalInfoCache[bundlePath] { return hit }
        let b = Bundle(path: bundlePath), base = (bundlePath as NSString).lastPathComponent
        let name = (b?.infoDictionary?["CFBundleDisplayName"] as? String) ?? (b?.infoDictionary?["CFBundleName"] as? String) ?? (base.hasSuffix(".app") ? String(base.dropLast(4)) : base)
        let info = (b?.bundleIdentifier, Optional(name))
        terminalInfoCache[bundlePath] = info
        return info
    }

    private func resolveLabels(for sessions: [SessionInfo]) -> [String: String] {
        let activeCwds = Set(sessions.map(\.cwd).filter { !$0.isEmpty })
        if labelCache.count > 64 { labelCache = labelCache.filter { activeCwds.contains($0.key) } }
        var labels: [String: String] = [:]
        for cwd in activeCwds {
            let label = labelCache[cwd] ?? SessionLogic.basename((cwd != homeDir ? AppFS.gitTopLevel(for: cwd) : nil) ?? cwd)
            if labelCache[cwd] == nil && labelCache.count < 64 { labelCache[cwd] = label }
            labels[cwd] = label
        }
        return labels
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
