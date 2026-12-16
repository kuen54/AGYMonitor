import Foundation
import SQLite3

/// On-demand Black Box mission indexer & multi-track timeline loader (0% idle overhead).
final class SessionReplayService {
    static let defaultMissionLimit = 30, maxChildTracks = 16, maxNestingDepth = 3, timelineCacheCapacity = 8
    static let usageCacheCapacity = 1024
    static let maxTranscriptBytes: UInt64 = 8 * 1024 * 1024, maxBoardBytes: UInt64 = 4 * 1024 * 1024
    private static let maxSQLiteBlobBytes = 16 * 1024 * 1024
    private static let coarseTimeFilterBufferSec = 86_400.0
    private static let peekBytes = 8 * 1024, workflowPeekBytes = 128 * 1024
    private static let wfToks = [Data("\"run_workflow\"".utf8), Data("default_api:run_workflow".utf8)]
    private static let subToks = [Data("\"invoke_subagent\"".utf8), Data("\"define_subagent\"".utf8)]

    private final class SourceAuthBox: @unchecked Sendable {
        private let lock = NSLock()
        private var sources: Set<AgentSource> = [.antigravity]
        private var epoch: UInt64 = 0
        func update(_ normalized: Set<AgentSource>, authEpoch: UInt64?) -> Bool {
            lock.withLock {
                let nextEpoch = authEpoch ?? (epoch &+ 1)
                let didChange = sources != normalized || (authEpoch != nil && epoch != nextEpoch)
                guard didChange else { return false }
                sources = normalized
                epoch = nextEpoch
                return true
            }
        }
        func currentSources() -> Set<AgentSource> { lock.withLock { sources } }
        func currentState() -> (sources: Set<AgentSource>, epoch: UInt64) { lock.withLock { (sources, epoch) } }
        func currentEpoch() -> UInt64 { lock.withLock { epoch } }
        func isCurrent(epoch expectedEpoch: UInt64, requiring source: AgentSource? = nil) -> Bool {
            lock.withLock {
                guard epoch == expectedEpoch else { return false }
                if let source, !sources.contains(source) { return false }
                return true
            }
        }
        func runIfAuthorized<T>(epoch expectedEpoch: UInt64, requiring source: AgentSource? = nil, _ op: () -> T) -> T? {
            lock.withLock {
                guard epoch == expectedEpoch else { return nil }
                if let source, !sources.contains(source) { return nil }
                return op()
            }
        }
        func makeExternalAuthGuard(
            epoch expectedEpoch: UInt64,
            requiring source: AgentSource,
            extraCheck: (@Sendable () -> Bool)? = nil
        ) -> ExternalAuthGuard {
            ExternalAuthGuard(
                isCurrent: { [self] in
                    self.isCurrent(epoch: expectedEpoch, requiring: source) && (extraCheck?() ?? true)
                },
                runCritical: { [self] op in
                    self.runIfAuthorized(epoch: expectedEpoch, requiring: source) {
                        guard extraCheck?() ?? true else { return nil }
                        return op()
                    } ?? nil
                }
            )
        }
    }

    private let homeDir: String, envDataDir: String?
    private let external: ExternalUsageScanner
    private let queue = DispatchQueue(label: "com.kuen54.AGYMonitor.replay", qos: .userInitiated)
    private let authBox = SourceAuthBox()
    /// Optional diagnostic/test hook invoked right after AGY indexing/manifest reads and before external discovery (nil in production).
    var onAfterAGYPhaseBeforeExternal: (() -> Void)?
    private var timelineCache = BoundedLRUState<String, ReplayTimeline>(maxEntries: timelineCacheCapacity)
    private var usageCache = BoundedLRUState<String, CachedConversationUsage>(maxEntries: usageCacheCapacity)
    private var unindexedChildrenCache = BoundedLRUState<String, (mtime: Double, childIds: [String])>(maxEntries: usageCacheCapacity)
    private var drillDownResultCache = BoundedLRUState<String, CachedDrillDownResult>(maxEntries: 32)
    private var cachedRecordsStamp = "", cachedRecords: [String: ConversationRecord] = [:]
    private var delegationManifestCache: [String: (size: Int64, mtime: Double, record: DelegationManifestRecord?)] = [:]

    init(
        homeDir: String = NSHomeDirectory(),
        envDataDir: String? = ProcessInfo.processInfo.environment["ANTIGRAVITY_DATA_DIR"],
        externalScanner: ExternalUsageScanner? = nil
    ) {
        self.homeDir = homeDir
        self.external = externalScanner ?? (homeDir == NSHomeDirectory() ? .shared : ExternalUsageScanner(homeDir: homeDir))
        self.envDataDir = envDataDir
    }

    func setEnabledSources(_ sources: Set<AgentSource>, authEpoch: UInt64? = nil) {
        var normalized = sources
        normalized.insert(.antigravity)
        if authBox.update(normalized, authEpoch: authEpoch) {
            queue.async { [weak self] in
                self?.drillDownResultCache.removeAll()
                self?.timelineCache.removeAll()
            }
        }
    }

    private func currentEnabledSources() -> Set<AgentSource> {
        authBox.currentSources()
    }

    private func currentEnabledSourcesAndEpoch() -> (sources: Set<AgentSource>, epoch: UInt64) {
        authBox.currentState()
    }

    private func currentSourceAuthEpoch() -> UInt64 {
        authBox.currentEpoch()
    }

    private static func isExternalMissionId(_ id: String) -> Bool {
        guard let decoded = ReplayLogic.decodeReplayMissionKey(id) else { return false }
        return decoded.source != .antigravity
    }

    private static func isSafeMissionId(_ id: String) -> Bool {
        guard let decoded = ReplayLogic.decodeReplayMissionKey(id) else { return false }
        return AGYLocator.isSafeConversationId(decoded.rawId)
    }

    /// Background-queue playability probe verifying ACTUAL playable steps (not just file/header presence)
    /// under the current source authorization epoch (R2 P1-4: never runs on the UI render thread!).
    func checkStandaloneReplayPlayableAsync(
        source: AgentSource,
        rawThreadId: String,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping (Bool) -> Void
    ) {
        guard source != .antigravity,
              AGYLocator.isSafeConversationId(rawThreadId),
              !SessionLogic.isSyntheticTemporarySessionId(rawThreadId) else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        let (enabledAtStart, epochAtStart) = currentEnabledSourcesAndEpoch()
        guard enabledAtStart.contains(source) else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        let box = authBox
        let srcGuard = box.makeExternalAuthGuard(epoch: epochAtStart, requiring: source, extraCheck: isCurrent)
        let alive = srcGuard.isCurrent
        queue.async { [weak self] in
            guard let self, alive() else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let playable: Bool
            switch source {
            case .codex:
                let files = self.external.codexReplayFiles(threadIds: [rawThreadId], authGuard: srcGuard)
                if files.isEmpty || !alive() {
                    playable = false
                } else {
                    let steps = self.external.loadCodexSteps(files, authGuard: srcGuard)
                    playable = alive() && steps.values.contains { !$0.isEmpty }
                }
            case .claudeCode:
                let mid = ReplayLogic.replaySessionKey(source: .claudeCode, sessionId: rawThreadId)
                playable = alive() && (self.external.loadTimeline(missionId: mid, authGuard: srcGuard) != nil)
            case .antigravity:
                playable = false
            }
            DispatchQueue.main.async { completion(alive() ? playable : false) }
        }
    }

    func listRecentMissionsAsync(
        liveSessionKeys: Set<SessionKey> = [],
        limit: Int = defaultMissionLimit,
        ensuringMissionId: String? = nil,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping ([ReplayMissionSummary]) -> Void
    ) {
        let cap = max(1, limit)
        let (enabledAtStart, epochAtStart) = currentEnabledSourcesAndEpoch()
        let encodedLiveIds = Set(liveSessionKeys.map(\.replayMissionId).filter { !$0.isEmpty })
        let box = authBox
        let alive: @Sendable () -> Bool = { box.isCurrent(epoch: epochAtStart) && (isCurrent?() ?? true) }
        let guardForSource: @Sendable (AgentSource) -> ExternalAuthGuard = { src in
            box.makeExternalAuthGuard(epoch: epochAtStart, requiring: src, extraCheck: isCurrent)
        }
        queue.async { [weak self] in
            guard let self, alive() else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let list = self.scanRecentMissions(
                liveSessionKeys: liveSessionKeys,
                encodedLiveIds: encodedLiveIds,
                enabledSources: enabledAtStart,
                limit: cap,
                ensuringMissionId: ensuringMissionId,
                isCurrent: alive,
                guardForSource: guardForSource
            )
            DispatchQueue.main.async { completion(alive() ? list : []) }
        }
    }

    func queryTopSessionsAsync(
        filter: SessionDrillDownFilter,
        sources: Set<AgentSource>? = nil,
        liveSessionKeys: Set<SessionKey> = [],
        limit: Int = 5,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping ([SessionSummaryDigest]) -> Void
    ) {
        let cap = max(1, limit)
        guard isCurrent?() ?? true else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        let (enabledAtStart, epochAtStart) = currentEnabledSourcesAndEpoch()
        let targetSources = (sources ?? enabledAtStart).intersection(enabledAtStart)
        let encodedLiveIds = Set(liveSessionKeys.map(\.replayMissionId).filter { !$0.isEmpty })
        let box = authBox
        let alive: @Sendable () -> Bool = { box.isCurrent(epoch: epochAtStart) && (isCurrent?() ?? true) }
        let guardForSource: @Sendable (AgentSource) -> ExternalAuthGuard = { src in
            box.makeExternalAuthGuard(epoch: epochAtStart, requiring: src, extraCheck: isCurrent)
        }
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let result = alive() ? self.queryTopSessions(
                filter: filter,
                sources: targetSources,
                liveSessionKeys: liveSessionKeys,
                encodedLiveIds: encodedLiveIds,
                enabledSources: enabledAtStart,
                limit: cap,
                isCurrent: alive,
                guardForSource: guardForSource
            ) : []
            DispatchQueue.main.async { completion(alive() ? result : []) }
        }
    }

    func loadTimelineAsync(missionId: String, isCurrent: (@Sendable () -> Bool)? = nil, completion: @escaping (ReplayTimeline?) -> Void) {
        guard Self.isSafeMissionId(missionId),
              let decoded = ReplayLogic.decodeReplayMissionKey(missionId),
              isCurrent?() ?? true else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let (enabledAtStart, epochAtStart) = currentEnabledSourcesAndEpoch()
        let box = authBox
        let alive: @Sendable () -> Bool = { box.isCurrent(epoch: epochAtStart) && (isCurrent?() ?? true) }
        let guardForSource: @Sendable (AgentSource) -> ExternalAuthGuard = { src in
            box.makeExternalAuthGuard(epoch: epochAtStart, requiring: src, extraCheck: isCurrent)
        }
        queue.async { [weak self] in
            guard let self, alive() else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let tl: ReplayTimeline?
            if decoded.source != .antigravity {
                let extSource = decoded.source
                let srcGuard = guardForSource(extSource)
                tl = (enabledAtStart.contains(extSource) && srcGuard.isCurrent())
                    ? self.external.loadTimeline(missionId: missionId, authGuard: srcGuard)
                    : nil
            } else {
                tl = self.buildAndCacheTimeline(
                    missionId: missionId,
                    rawConversationId: decoded.rawId,
                    enabledSources: enabledAtStart,
                    isCurrent: alive,
                    guardForSource: guardForSource
                )
            }
            DispatchQueue.main.async { completion(alive() ? tl : nil) }
        }
    }

    private struct ConversationRecord {
        var id: String
        var title = "", preview = "", workspacePath = "", agentName = "", parentConversationId = "", battleId = "", winningConversationId = "", appDataDir = ""
        var stepCount = 0, nestingDepth = 0
        var lastModifiedSec: Double = 0
        var killed = false, isInternal = false
    }

    private struct DiscoveredChild {
        var conversationId, name, roleLabel, parentId: String
        var kind: ReplayTrackKind
        var depth, stepCount: Int
        var hasRosterName: Bool
        var lastModifiedSec: Double
    }

    private struct Peek {
        var firstTs, lastTs: Double?
        var prompt: String?
        var hasWF = false, hasSub = false
    }

    private struct TurnUsageEntry {
        let timestamp: Double
        let modelClass: ModelClass
        let tokens: Int
        let costUSD: Double
    }

    private struct DayUsageBucket {
        var costUSD: Double = 0
        var totalTokens: Int = 0
        var tokensByModel: [ModelClass: Int] = [:]
        var countByModel: [ModelClass: Int] = [:]
        var firstTs: Double = .greatestFiniteMagnitude
        var lastTs: Double = 0
    }

    private struct CachedConversationUsage {
        let stamp: String
        let dayBuckets: [String: DayUsageBucket]
        let turns: [TurnUsageEntry]
        let firstTs: Double?
        let lastTs: Double?
        let isPlayable: Bool
        let hasWorkflowTool: Bool
        let hasSubagentTool: Bool
    }

    private struct CachedDrillDownResult {
        let recordsStamp: String
        let liveSessionKeys: Set<SessionKey>
        let watchedFiles: [(path: String, mtime: Double, size: Int64)]
        let results: [SessionSummaryDigest]
    }

    // MARK: - 1. Stat-Cached Multi-Surface Metadata Indexing

    private func loadAllConversationRecords(isCurrent: (@Sendable () -> Bool)? = nil) -> [String: ConversationRecord] {
        guard isCurrent?() ?? true else { return [:] }
        let sources = AGYLocator.conversationSummariesDBPaths(home: homeDir, envDataDir: envDataDir).map { e -> (root: String, surface: String, dbPath: String, metaPath: String) in
            let root = (e.path as NSString).deletingLastPathComponent
            return (root, (root as NSString).lastPathComponent, e.path, ((root as NSString).appendingPathComponent("cache") as NSString).appendingPathComponent("conversation_metadata.json"))
        }

        var stampParts: [String] = [], anyDB = false
        for s in sources {
            if let st = AppFS.dbWalStamp(at: s.dbPath) {
                anyDB = true
                stampParts.append("d:\(s.dbPath):\(st.dbMtime):\(st.dbSize):\(st.walMtime):\(st.walSize)")
            }
            if let ms = AppFS.stat(s.metaPath) { stampParts.append("j:\(s.metaPath):\(ms.mtime):\(ms.size)") }
            if let cs = AppFS.stat((s.root as NSString).appendingPathComponent("conversations")) { stampParts.append("c:\(s.root):\(cs.mtime)") }
        }
        let stamp = anyDB ? stampParts.joined(separator: "|") : ""
        if !stamp.isEmpty && stamp == cachedRecordsStamp { return cachedRecords }

        var merged: [String: ConversationRecord] = [:]
        for s in sources {
            guard isCurrent?() ?? true else { return [:] }
            let dbRows = AppSQLite.readConversationSummaries(at: s.dbPath) ?? []
            for r in dbRows where AGYLocator.isSafeConversationId(r.id) {
                mergeRecord(ConversationRecord(
                    id: r.id, title: r.title, preview: r.preview, workspacePath: r.workspacePath, agentName: r.agentName,
                    parentConversationId: r.parentId, battleId: r.battleId, winningConversationId: r.winningId,
                    appDataDir: r.rawAppDataDir.isEmpty ? s.surface : r.rawAppDataDir, stepCount: r.stepCount, nestingDepth: r.nestingDepth,
                    lastModifiedSec: AITitleReader.parseEpochSec(r.lastModifiedRaw) ?? 0, killed: r.killed, isInternal: !r.parentId.isEmpty || r.nestingDepth > 0
                ), into: &merged)
            }
            if let data = try? Data(contentsOf: URL(fileURLWithPath: s.metaPath)) {
                for agy in SessionLogic.parseConversationMetadataJSON(data).values where AGYLocator.isSafeConversationId(agy.conversationId) {
                    mergeRecord(ConversationRecord(
                        id: agy.conversationId, title: agy.title ?? "", preview: agy.preview ?? "", workspacePath: agy.primaryWorkspace ?? "",
                        agentName: agy.agentName ?? "", parentConversationId: agy.parentConversationId ?? "", appDataDir: agy.appDataDir ?? s.surface,
                        stepCount: agy.stepCount, nestingDepth: agy.nestingDepth, lastModifiedSec: (agy.effectiveUpdatedAtMs ?? 0) / 1000.0,
                        killed: agy.isKilled, isInternal: SessionLogic.isSubagentOrInternal(agy)
                    ), into: &merged)
                }
            }
            if dbRows.isEmpty { scanBrainFallback(brainDir: (s.root as NSString).appendingPathComponent("brain"), surface: s.surface, into: &merged) }
            scanConversationDBFallback(surfaceRoot: s.root, surface: s.surface, into: &merged)
        }
        if merged.isEmpty {
            for bDir in AGYLocator.brainDirs(home: homeDir, envDataDir: envDataDir) {
                scanBrainFallback(brainDir: bDir, surface: ((bDir as NSString).deletingLastPathComponent as NSString).lastPathComponent, into: &merged)
            }
            for sRoot in AGYLocator.surfaceRoots(home: homeDir, envDataDir: envDataDir) {
                scanConversationDBFallback(surfaceRoot: sRoot, surface: (sRoot as NSString).lastPathComponent, into: &merged)
            }
        }
        if !stamp.isEmpty {
            cachedRecordsStamp = stamp
            cachedRecords = merged
        }
        return merged
    }

    private func mergeRecord(_ inc: ConversationRecord, into table: inout [String: ConversationRecord]) {
        guard !inc.id.isEmpty else { return }
        guard var ex = table[inc.id] else {
            table[inc.id] = inc
            return
        }
        if inc.lastModifiedSec > ex.lastModifiedSec {
            ex.lastModifiedSec = inc.lastModifiedSec
            if !inc.appDataDir.isEmpty { ex.appDataDir = inc.appDataDir }
        }
        func fill(_ a: inout String, _ b: String) { if a.isEmpty { a = b } }
        ex.stepCount = max(ex.stepCount, inc.stepCount)
        ex.nestingDepth = max(ex.nestingDepth, inc.nestingDepth)
        fill(&ex.title, inc.title)
        fill(&ex.preview, inc.preview)
        fill(&ex.workspacePath, inc.workspacePath)
        fill(&ex.agentName, inc.agentName)
        fill(&ex.parentConversationId, inc.parentConversationId)
        fill(&ex.battleId, inc.battleId)
        fill(&ex.winningConversationId, inc.winningConversationId)
        ex.killed = ex.killed || inc.killed
        ex.isInternal = ex.isInternal || inc.isInternal
        table[inc.id] = ex
    }

    private func scanBrainFallback(brainDir: String, surface: String, into table: inout [String: ConversationRecord]) {
        guard AppFS.isDir(brainDir), let entries = try? FileManager.default.contentsOfDirectory(atPath: brainDir) else { return }
        var discovered: [String] = []
        for id in entries where AGYLocator.isSafeConversationId(id) {
            guard let st = AppFS.stat(AGYLocator.transcriptPath(brainDir: brainDir, conversationId: id)), st.size > 0 else { continue }
            discovered.append(id)
            mergeRecord(ConversationRecord(id: id, appDataDir: surface, lastModifiedSec: st.mtime), into: &table)
        }
        var parents: [String: [String]] = [:]
        for pid in discovered {
            for m in inspectSwarmDir(brainDir: brainDir, conversationId: pid)?.members ?? [] where m.role.lowercased() != "coordinator" && !m.conversationId.isEmpty && m.conversationId != pid {
                parents[m.conversationId, default: []].append(pid)
            }
            for f in (try? FileManager.default.contentsOfDirectory(atPath: AGYLocator.subagentsDir(brainDir: brainDir, conversationId: pid))) ?? [] where f.hasSuffix(".json") {
                let cid = String(f.dropLast(5))
                if AGYLocator.isSafeConversationId(cid) && cid != pid { parents[cid, default: []].append(pid) }
            }
        }
        var tsCache: [String: Double] = [:]
        func firstTs(_ id: String) -> Double {
            if let hit = tsCache[id] { return hit }
            let ts = Self.peekTranscript(at: AGYLocator.transcriptPath(brainDir: brainDir, conversationId: id), needHints: false).firstTs ?? .greatestFiniteMagnitude
            tsCache[id] = ts
            return ts
        }
        for (cid, pList) in parents {
            guard var child = table[cid], child.parentConversationId.isEmpty else { continue }
            let cts = firstTs(cid)
            if let pid = pList.first(where: { firstTs($0) <= cts }) {
                child.parentConversationId = pid
                child.nestingDepth = max(child.nestingDepth, 1)
                child.isInternal = true
                table[cid] = child
            }
        }
    }

    private func scanConversationDBFallback(surfaceRoot: String, surface: String, into table: inout [String: ConversationRecord]) {
        let convDir = (surfaceRoot as NSString).appendingPathComponent("conversations")
        guard AppFS.isDir(convDir), let entries = try? FileManager.default.contentsOfDirectory(atPath: convDir) else { return }
        for file in entries where file.hasSuffix(".db") {
            let cid = String(file.dropLast(3))
            guard AGYLocator.isSafeConversationId(cid) else { continue }
            let fullPath = (convDir as NSString).appendingPathComponent(file)
            guard let stamp = AppFS.dbWalStamp(at: fullPath), stamp.dbSize > 0 else { continue }
            if table[cid] == nil {
                mergeRecord(ConversationRecord(id: cid, appDataDir: surface, lastModifiedSec: stamp.activityMtime), into: &table)
            }
        }
    }

    // MARK: - 2. Mission Indexing & Timeline Building

    private func indexRelations(_ records: [String: ConversationRecord]) -> ([String: [ConversationRecord]], [String: [ConversationRecord]]) {
        var children: [String: [ConversationRecord]] = [:], battles: [String: [ConversationRecord]] = [:]
        for r in records.values {
            if !r.parentConversationId.isEmpty { children[r.parentConversationId, default: []].append(r) }
            if !r.battleId.isEmpty { battles[r.battleId, default: []].append(r) }
        }
        return (children, battles)
    }

    private func buildMissionSummary(
        for r: ConversationRecord,
        records: [String: ConversationRecord],
        childrenByParent: [String: [ConversationRecord]],
        battleGroups: [String: [ConversationRecord]],
        delegationManifests: [(record: DelegationManifestRecord, stat: AppFS.Stat)],
        liveSessionKeys: Set<SessionKey>,
        claimed: inout Set<String>?
    ) -> ReplayMissionSummary? {
        let isLive = liveSessionKeys.contains(SessionKey(source: .antigravity, rawId: r.id))
        if let c = claimed, c.contains(r.id) && !isLive { return nil }
        let brain = locateBrainDir(for: r.id, preferredSurface: r.appDataDir)
        let txPath = brain.map { AGYLocator.transcriptPath(brainDir: $0, conversationId: r.id) }
        let txStat = txPath.flatMap(AppFS.stat), hasTx = (txStat?.size ?? 0) > 0
        let dbLoc = hasTx ? nil : locateConversationDB(for: r.id, preferredSurface: r.appDataDir)
        let swarm = brain.flatMap { inspectSwarmDir(brainDir: $0, conversationId: r.id) }
        let (children, wsHint) = discoverChildren(rootId: r.id, rootBrainDir: brain, rootRecord: r, records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, preloadedSwarm: swarm?.members)
        if claimed != nil {
            for ch in children { claimed?.insert(ch.conversationId) }
        }
        let knownTrackIds = Set([r.id] + children.map(\.conversationId))
        let linkedDelegations = matchingDelegations(for: r.id, knownTrackIds: knownTrackIds, all: delegationManifests)

        let dbPeek: (stepCount: Int, firstTs: Double?, lastTs: Double?)? = (!hasTx && dbLoc != nil) ? Self.peekConversationDB(at: dbLoc!.path) : nil
        let hasPlayableDB = (dbPeek?.stepCount ?? 0) > 0
        if !hasTx && !hasPlayableDB && children.isEmpty && linkedDelegations.isEmpty && !isLive { return nil }

        let needHints = r.battleId.isEmpty && swarm == nil && !children.contains { $0.kind == .battleBranch || $0.kind == .swarmWorker || $0.kind == .workflowStage }
        let peek = (hasTx && txPath != nil) ? Self.peekTranscript(at: txPath!, needHints: needHints) : Peek()
        let delegFirstStart = linkedDelegations.compactMap(\.record.startedAtEpoch).min()
        let delegLastActive = linkedDelegations.compactMap { $0.record.endedAtEpoch ?? $0.record.lastEventAtEpoch ?? $0.record.startedAtEpoch }.max() ?? 0
        let lastActive = max(r.lastModifiedSec, peek.lastTs ?? 0, txStat?.mtime ?? 0, dbPeek?.lastTs ?? 0, dbLoc?.stamp.activityMtime ?? 0, delegLastActive)
        let startedAt = [peek.firstTs, dbPeek?.firstTs, txStat?.birthtime, delegFirstStart].compactMap { $0 }.first { $0 > AITitleReader.minValidEpochSec }.map { min($0, lastActive > 0 ? lastActive : $0) } ?? lastActive
        let topology: SessionTopologyKind = (!r.battleId.isEmpty || children.contains { $0.kind == .battleBranch }) ? .battle
            : ((swarm != nil || children.contains { $0.kind == .swarmWorker }) ? .swarm
                : ((children.contains { $0.kind == .workflowStage } || peek.hasWF) ? .dynamicWorkflow
                    : ((!children.isEmpty || !linkedDelegations.isEmpty || peek.hasSub) ? .subagentTree : .solo)))
        let wsPath = !r.workspacePath.isEmpty ? r.workspacePath : wsHint
        let effectiveSteps = max(r.stepCount, dbPeek?.stepCount ?? 0)
        let encodedId = ReplayLogic.replaySessionKey(source: .antigravity, sessionId: r.id)
        return ReplayMissionSummary(
            id: encodedId, title: resolveTitle(id: r.id, dbTitle: r.title, dbPreview: r.preview, swarmTitle: swarm?.title, prompt: peek.prompt),
            workspaceLabel: wsPath.isEmpty ? "" : ReplayLogic.resolveWorkspaceDisplayName(wsPath, homeDir: homeDir), topology: topology, startedAt: startedAt, lastActiveAt: lastActive,
            durationSec: max(0.0, lastActive - startedAt), trackCount: 1 + children.count + Set(linkedDelegations.map {
                ReplayLogic.delegatedTrackKey(source: $0.record.childSource, childThreadId: $0.record.childThreadId, jobId: $0.record.jobId)
            }).count,
            stepCount: effectiveSteps > 0 ? effectiveSteps : ((hasTx || hasPlayableDB) ? 1 : 0), isLive: isLive
        )
    }

    private func scanRecentMissions(
        liveSessionKeys: Set<SessionKey>,
        encodedLiveIds: Set<String>,
        enabledSources: Set<AgentSource>,
        limit: Int,
        ensuringMissionId: String? = nil,
        isCurrent: (@Sendable () -> Bool)? = nil,
        guardForSource: (@Sendable (AgentSource) -> ExternalAuthGuard)? = nil
    ) -> [ReplayMissionSummary] {
        let alive: @Sendable () -> Bool = { isCurrent?() ?? true }
        let resolveGuard: @Sendable (AgentSource) -> ExternalAuthGuard = { src in
            guardForSource?(src) ?? ExternalAuthGuard.checking(isCurrent)
        }
        let sourceAlive: @Sendable (AgentSource) -> Bool = { src in
            resolveGuard(src).isCurrent() && alive()
        }
        guard alive() else { return [] }
        let records = loadAllConversationRecords(isCurrent: isCurrent)
        guard alive() else { return [] }
        let (childrenByParent, battleGroups) = indexRelations(records)
        let delegationManifests = loadDelegationManifests()

        var skippedBattle = Set<String>()
        for group in battleGroups.values where group.count > 1 {
            let primary = Self.primaryBattleRecord(in: group)
            group.filter { $0.id != primary.id }.forEach { skippedBattle.insert($0.id) }
        }

        let roots = records.values.filter { r in
            if skippedBattle.contains(r.id) { return false }
            if liveSessionKeys.contains(SessionKey(source: .antigravity, rawId: r.id)) { return true }
            if !r.parentConversationId.isEmpty && (records[r.parentConversationId] != nil || locateBrainDir(for: r.parentConversationId, preferredSurface: r.appDataDir) != nil) { return false }
            return r.nestingDepth == 0 && !r.isInternal
        }.sorted {
            $0.lastModifiedSec != $1.lastModifiedSec ? $0.lastModifiedSec > $1.lastModifiedSec
                : ($0.stepCount != $1.stepCount ? $0.stepCount > $1.stepCount : $0.id < $1.id)
        }

        var missions: [ReplayMissionSummary] = []
        var claimedOpt: Set<String>? = Set<String>()
        for r in roots {
            guard alive() else { return [] }
            guard missions.count < limit else { break }
            if let summary = buildMissionSummary(for: r, records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, delegationManifests: delegationManifests, liveSessionKeys: liveSessionKeys, claimed: &claimedOpt) {
                missions.append(summary)
            }
        }

        let ensureTrimmed = ensuringMissionId?.trimmingCharacters(in: .whitespacesAndNewlines)
        if alive(), let rawEnsure = ensureTrimmed,
           !rawEnsure.isEmpty,
           let decodedEnsure = ReplayLogic.decodeReplayMissionKey(rawEnsure),
           decodedEnsure.source == .antigravity,
           AGYLocator.isSafeConversationId(decodedEnsure.rawId),
           !missions.contains(where: { $0.id == rawEnsure }) {
            let targetRec = records[decodedEnsure.rawId] ?? ConversationRecord(id: decodedEnsure.rawId)
            var noClaim: Set<String>? = nil
            if let ensured = buildMissionSummary(for: targetRec, records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, delegationManifests: delegationManifests, liveSessionKeys: liveSessionKeys, claimed: &noClaim) {
                missions.append(ensured)
            }
        }

        onAfterAGYPhaseBeforeExternal?()
        guard alive() else { return [] }

        let externalSources = enabledSources.subtracting([.antigravity]).filter { sourceAlive($0) }
        if !externalSources.isEmpty {
            let extAlive: @Sendable () -> Bool = {
                alive() && externalSources.allSatisfy(sourceAlive)
            }
            guard extAlive() else { return [] }
            let externalMissions = external.listRecentMissions(
                sources: externalSources,
                liveSessionIds: encodedLiveIds,
                limit: limit,
                isCurrent: extAlive,
                authGuardForSource: resolveGuard
            )
            guard alive() else { return [] }
            if !externalMissions.isEmpty {
                var byId: [String: ReplayMissionSummary] = [:]
                byId.reserveCapacity(missions.count + externalMissions.count)
                for m in missions { byId[m.id] = m }
                for m in externalMissions where byId[m.id] == nil { byId[m.id] = m }
                var combined = Array(byId.values).sorted { a, b in
                    a.lastActiveAt != b.lastActiveAt ? a.lastActiveAt > b.lastActiveAt : a.id < b.id
                }
                if combined.count > limit {
                    var trimmed = Array(combined.prefix(limit))
                    if let rawEnsure = ensureTrimmed, !rawEnsure.isEmpty,
                       !trimmed.contains(where: { $0.id == rawEnsure }),
                       let found = byId[rawEnsure] {
                        trimmed.append(found)
                    }
                    combined = trimmed
                }
                missions = combined
            }
        }

        if let rawEnsure = ensureTrimmed, !rawEnsure.isEmpty,
           let decodedEnsure = ReplayLogic.decodeReplayMissionKey(rawEnsure),
           decodedEnsure.source != .antigravity,
           enabledSources.contains(decodedEnsure.source),
           Self.isSafeMissionId(rawEnsure),
           !missions.contains(where: { $0.id == rawEnsure }) {
            let extSrc = decodedEnsure.source
            let ensureGuard = resolveGuard(extSrc)
            guard ensureGuard.isCurrent() else { return [] }
            if let tl = external.loadTimeline(missionId: rawEnsure, authGuard: ensureGuard) {
                guard ensureGuard.isCurrent() else { return [] }
                let steps = tl.tracks.reduce(0) { $0 + $1.totalStepCount }
                let nowEpoch = Date().timeIntervalSince1970
                missions.append(ReplayMissionSummary(
                    id: tl.id, title: tl.title, workspaceLabel: tl.workspaceLabel,
                    topology: tl.topology, startedAt: nowEpoch - tl.totalDurationSec,
                    lastActiveAt: nowEpoch, durationSec: tl.totalDurationSec,
                    trackCount: max(1, tl.tracks.count), stepCount: max(1, steps),
                    isLive: liveSessionKeys.contains(decodedEnsure), source: tl.source
                ))
            }
        }
        return alive() ? missions : []
    }

    private static func primaryBattleRecord(in group: [ConversationRecord]) -> ConversationRecord {
        let wid = group.first { !$0.winningConversationId.isEmpty }?.winningConversationId
        return wid.flatMap { id in group.first { $0.id == id } } ?? group.max {
            $0.lastModifiedSec != $1.lastModifiedSec ? $0.lastModifiedSec < $1.lastModifiedSec
                : ($0.stepCount != $1.stepCount ? $0.stepCount < $1.stepCount : $0.id > $1.id)
        }!
    }

    // MARK: - 2b. On-Demand Top 5 Session Drill-Down Query

    private static func parseLocalDayBounds(dayKey: String) -> (start: Double, end: Double)? {
        guard AppDate.isValidDayKey(dayKey) else { return nil }
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              let startDate = AppDate.gregorian.date(from: DateComponents(year: y, month: m, day: d)),
              let endDate = AppDate.gregorian.date(byAdding: .day, value: 1, to: startDate) else {
            return nil
        }
        let s = startDate.timeIntervalSince1970, e = endDate.timeIntervalSince1970
        return (s.isFinite && e.isFinite && e > s) ? (s, e) : nil
    }

    private static func deduplicateStepsByIndex(_ steps: [ReplayRawStep]) -> [ReplayRawStep] {
        guard steps.count > 1 else { return steps }
        var byIdx: [Int: ReplayRawStep] = [:]
        byIdx.reserveCapacity(steps.count)
        for s in steps {
            if let ex = byIdx[s.stepIndex] {
                let sTok = max(0, s.inputTokens) + max(0, s.cacheReadTokens) + max(0, s.cacheWriteTokens) + max(0, s.outputTokens)
                let eTok = max(0, ex.inputTokens) + max(0, ex.cacheReadTokens) + max(0, ex.cacheWriteTokens) + max(0, ex.outputTokens)
                if sTok > eTok || (sTok == eTok && s.timestamp >= ex.timestamp) {
                    byIdx[s.stepIndex] = s
                }
            } else {
                byIdx[s.stepIndex] = s
            }
        }
        return byIdx.values.sorted { $0.timestamp != $1.timestamp ? $0.timestamp < $1.timestamp : $0.stepIndex < $1.stepIndex }
    }

    private static func dominantModel(tokensByModel: [ModelClass: Int], countByModel: [ModelClass: Int]) -> ModelClass {
        guard !countByModel.isEmpty else { return .other }
        var best: ModelClass = .other
        var bestTok = -1
        var bestCnt = -1
        for mc in ModelClass.allCases {
            let t = tokensByModel[mc] ?? 0
            let c = countByModel[mc] ?? 0
            if t > bestTok || (t == bestTok && c > bestCnt) {
                best = mc
                bestTok = t
                bestCnt = c
            }
        }
        return best
    }

    private static func usageCacheStamp(txStat: AppFS.Stat?, dbStamp: AppFS.DBWalStamp?) -> String {
        func ms(_ s: Double) -> Int64 { (s * 1000).isFinite ? Int64(min(max(s * 1000, -Double(Int64.max / 2)), Double(Int64.max / 2))) : 0 }
        var parts: [String] = []
        if let st = txStat { parts.append("t:\(ms(st.mtime)):\(st.size)") }
        if let db = dbStamp { parts.append("d:\(ms(db.dbMtime)):\(db.dbSize):\(ms(db.walMtime)):\(db.walSize)") }
        return parts.joined(separator: "|")
    }

    private func loadConversationUsage(
        cid: String,
        record: ConversationRecord,
        windowStart: Double,
        windowEnd: Double,
        isLive: Bool,
        isCurrent: (@Sendable () -> Bool)?
    ) -> CachedConversationUsage? {
        guard isCurrent?() ?? true else { return nil }
        let buf = Self.coarseTimeFilterBufferSec
        if record.lastModifiedSec > 0 && record.lastModifiedSec < windowStart - buf && !isLive {
            return nil
        }

        let brain = locateBrainDir(for: cid, preferredSurface: record.appDataDir)
        let txPath = brain.map { AGYLocator.transcriptPath(brainDir: $0, conversationId: cid) }
        let txStat = txPath.flatMap(AppFS.stat)
        let hasTx = (txStat?.size ?? 0) > 0
        let dbLoc = locateConversationDB(for: cid, preferredSurface: record.appDataDir)
        guard hasTx || dbLoc != nil else { return nil }

        let latestMtime = max(record.lastModifiedSec, txStat?.mtime ?? 0, dbLoc?.stamp.activityMtime ?? 0)
        if latestMtime > 0 && latestMtime < windowStart - buf && !isLive {
            return nil
        }

        let stamp = Self.usageCacheStamp(txStat: hasTx ? txStat : nil, dbStamp: dbLoc?.stamp)
        if !stamp.isEmpty, let cached = usageCache.get(cid), cached.stamp == stamp {
            return cached
        }

        // Coarse creation-time guard before reading file contents.
        var earliestBirth: Double?
        if hasTx, let bt = txStat?.birthtime, bt > AITitleReader.minValidEpochSec {
            earliestBirth = bt
        }
        if let dbPath = dbLoc?.path, let dst = AppFS.stat(dbPath), dst.birthtime > AITitleReader.minValidEpochSec {
            earliestBirth = earliestBirth.map { min($0, dst.birthtime) } ?? dst.birthtime
        }
        if let birth = earliestBirth, birth > windowEnd + buf {
            return nil
        }

        guard isCurrent?() ?? true else { return nil }
        let rawJSONL: [ReplayRawStep] = (hasTx && txPath != nil)
            ? (AppFS.readTailText(at: txPath!, maxBytes: Self.maxTranscriptBytes).map {
                (isCurrent?() ?? true) ? Self.parseUsageStepsFast(jsonlText: $0) : []
            } ?? [])
            : []
        guard isCurrent?() ?? true else { return nil }
        let dedupJSONL = Self.deduplicateStepsByIndex(rawJSONL)
        let sqData = dbLoc.flatMap { Self.readSQLiteUsageTrackData(at: $0.path, billableStepsOnly: !dedupJSONL.isEmpty, isCurrent: isCurrent) }
        guard isCurrent?() ?? true else { return nil }

        let steps: [ReplayRawStep] = {
            if !dedupJSONL.isEmpty {
                return sqData.map { ReplayLogic.mergeRawSteps(dedupJSONL, sqliteData: $0) } ?? dedupJSONL
            }
            if let sq = sqData { return ReplayLogic.buildRawSteps(fromSQLite: sq) }
            return []
        }()

        // Compute fallback dominant model class across steps that carry a model string.
        var convModelTok: [ModelClass: Int] = [:]
        var convModelCnt: [ModelClass: Int] = [:]
        for s in steps {
            guard let m = s.model, !m.isEmpty else { continue }
            let mc = ModelClass.classify(m)
            convModelTok[mc, default: 0] += max(0, s.inputTokens) + max(0, s.cacheReadTokens) + max(0, s.cacheWriteTokens) + max(0, s.outputTokens)
            convModelCnt[mc, default: 0] += 1
        }
        let fallbackModel = Self.dominantModel(tokensByModel: convModelTok, countByModel: convModelCnt)

        var dayBuckets: [String: DayUsageBucket] = [:]
        var turns: [TurnUsageEntry] = []
        var firstTs: Double?
        var lastTs: Double?
        var hasWF = false
        var hasSub = false

        for s in steps {
            guard s.timestamp.isFinite, s.timestamp > 0 else { continue }
            firstTs = firstTs.map { min($0, s.timestamp) } ?? s.timestamp
            lastTs = lastTs.map { max($0, s.timestamp) } ?? s.timestamp
            if !hasWF && s.toolNames.contains("run_workflow") { hasWF = true }
            if !hasSub && (s.toolNames.contains("invoke_subagent") || s.toolNames.contains("define_subagent")) { hasSub = true }

            let dk = AppDate.dayKey(Date(timeIntervalSince1970: s.timestamp))
            var bucket = dayBuckets[dk] ?? DayUsageBucket()
            if s.timestamp < bucket.firstTs { bucket.firstTs = s.timestamp }
            if s.timestamp > bucket.lastTs { bucket.lastTs = s.timestamp }

            let inp = max(0, s.inputTokens)
            let cr = max(0, s.cacheReadTokens)
            let cw = max(0, s.cacheWriteTokens)
            let out = max(0, s.outputTokens)
            let tok = TranscriptParse.saturatingTotal(inp, out, cr, cw)
            if tok > 0 {
                let mc = s.model.map(ModelClass.classify) ?? fallbackModel
                let cost = ReplayLogic.estimateStepCostUSD(
                    modelClass: mc, inputTokens: inp, cacheReadTokens: cr, cacheWriteTokens: cw, outputTokens: out, model: s.model
                )
                bucket.costUSD += cost
                bucket.totalTokens = bucket.totalTokens.addingReportingOverflow(tok).overflow ? Int.max : (bucket.totalTokens + tok)
                if s.model != nil || mc != .other {
                    bucket.tokensByModel[mc, default: 0] += tok
                    bucket.countByModel[mc, default: 0] += 1
                }
                turns.append(TurnUsageEntry(timestamp: s.timestamp, modelClass: mc, tokens: tok, costUSD: cost))
            }
            dayBuckets[dk] = bucket
        }

        let cached = CachedConversationUsage(
            stamp: stamp,
            dayBuckets: dayBuckets,
            turns: turns,
            firstTs: firstTs,
            lastTs: lastTs,
            isPlayable: !steps.isEmpty,
            hasWorkflowTool: hasWF,
            hasSubagentTool: hasSub
        )
        if !stamp.isEmpty {
            usageCache.set(cached, for: cid)
        }
        return cached
    }

    private func queryTopSessions(
        filter: SessionDrillDownFilter,
        sources: Set<AgentSource>,
        liveSessionKeys: Set<SessionKey>,
        encodedLiveIds: Set<String>,
        enabledSources: Set<AgentSource>,
        limit: Int,
        isCurrent: (@Sendable () -> Bool)?,
        guardForSource: (@Sendable (AgentSource) -> ExternalAuthGuard)? = nil
    ) -> [SessionSummaryDigest] {
        let alive: @Sendable () -> Bool = { isCurrent?() ?? true }
        let resolveGuard: @Sendable (AgentSource) -> ExternalAuthGuard = { src in
            guardForSource?(src) ?? ExternalAuthGuard.checking(isCurrent)
        }
        let sourceAlive: @Sendable (AgentSource) -> Bool = { src in
            resolveGuard(src).isCurrent() && alive()
        }
        guard alive() else { return [] }

        let wantAGY = sources.contains(.antigravity)
        let agyResults: [SessionSummaryDigest] = wantAGY
            ? queryTopSessionsAGY(filter: filter, liveSessionKeys: liveSessionKeys, limit: limit, isCurrent: isCurrent)
            : []
        onAfterAGYPhaseBeforeExternal?()
        guard alive() else { return [] }

        let externalSources = sources.subtracting([.antigravity]).intersection(enabledSources).filter { sourceAlive($0) }
        let extAlive: @Sendable () -> Bool = { alive() && externalSources.allSatisfy(sourceAlive) }
        let extResults: [SessionSummaryDigest] = (!externalSources.isEmpty && extAlive())
            ? external.queryTopSessions(
                sources: externalSources,
                filter: filter,
                liveSessionIds: encodedLiveIds,
                limit: limit,
                isCurrent: extAlive,
                authGuardForSource: resolveGuard
            )
            : []
        guard alive() else { return [] }

        if extResults.isEmpty { return agyResults }
        if agyResults.isEmpty { return Array(extResults.prefix(limit)) }

        var combined = agyResults + extResults
        combined.sort { a, b in
            if a.costUSD != b.costUSD { return a.costUSD > b.costUSD }
            if a.totalTokens != b.totalTokens { return a.totalTokens > b.totalTokens }
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return a.id < b.id
        }
        return Array(combined.prefix(limit))
    }

    private func queryTopSessionsAGY(
        filter: SessionDrillDownFilter,
        liveSessionKeys: Set<SessionKey>,
        limit: Int,
        isCurrent: (@Sendable () -> Bool)?
    ) -> [SessionSummaryDigest] {
        let alive = { isCurrent?() ?? true }
        guard alive() else { return [] }

        let windowStart: Double
        let windowEnd: Double
        let targetDayKey: String?
        let targetWorkspaceName: String?

        switch filter {
        case .day(let dayKey):
            guard let bounds = Self.parseLocalDayBounds(dayKey: dayKey) else { return [] }
            windowStart = bounds.start
            windowEnd = bounds.end
            targetDayKey = dayKey
            targetWorkspaceName = nil
        case .workspace(let name, let startEpoch, let endEpoch):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, startEpoch.isFinite, endEpoch.isFinite, endEpoch > startEpoch else { return [] }
            windowStart = startEpoch
            windowEnd = endEpoch
            targetDayKey = nil
            targetWorkspaceName = trimmed
        }

        let records = loadAllConversationRecords(isCurrent: isCurrent)
        guard alive(), !records.isEmpty else { return [] }

        let queryCacheKey: String = {
            switch filter {
            case .day(let dk): return "d:\(dk):\(limit)"
            case .workspace(let n, let s, let e): return "w:\(n):\(Int64(s)):\(Int64(e)):\(limit)"
            }
        }()
        if !cachedRecordsStamp.isEmpty,
           let hit = drillDownResultCache.get(queryCacheKey),
           hit.recordsStamp == cachedRecordsStamp,
           hit.liveSessionKeys == liveSessionKeys {
            let filesFresh = hit.watchedFiles.allSatisfy { w in
                guard let st = AppFS.stat(w.path) else { return w.size < 0 }
                return st.mtime == w.mtime && st.size == w.size
            }
            if filesFresh { return hit.results }
        }

        let (childrenByParent, battleGroups) = indexRelations(records)

        var battlePrimaryById: [String: String] = [:]
        for (bid, group) in battleGroups where group.count > 1 {
            battlePrimaryById[bid] = Self.primaryBattleRecord(in: group).id
        }

        var parentById: [String: String] = [:]
        parentById.reserveCapacity(records.count)
        for r in records.values where !r.parentConversationId.isEmpty && r.parentConversationId != r.id {
            if records[r.parentConversationId] != nil {
                parentById[r.id] = r.parentConversationId
            }
        }

        // Also link unindexed swarm/subagent children for candidate roots overlapping the coarse window (mtime-cached).
        let buf = Self.coarseTimeFilterBufferSec
        for r in records.values where parentById[r.id] == nil {
            let isLiveRoot = liveSessionKeys.contains(SessionKey(source: .antigravity, rawId: r.id))
            if r.lastModifiedSec > 0 && r.lastModifiedSec < windowStart - buf && !isLiveRoot { continue }
            let childIds: [String]
            if !isLiveRoot, r.lastModifiedSec > 0, let hit = unindexedChildrenCache.get(r.id), hit.mtime == r.lastModifiedSec {
                childIds = hit.childIds
            } else {
                var found: [String] = []
                if let brain = locateBrainDir(for: r.id, preferredSurface: r.appDataDir) {
                    let membersPath = AGYLocator.swarmMembersPath(brainDir: brain, conversationId: r.id)
                    if AppFS.stat(membersPath) != nil,
                       let members = inspectSwarmDir(brainDir: brain, conversationId: r.id)?.members {
                        for m in members where m.role.lowercased() != "coordinator" && !m.conversationId.isEmpty && m.conversationId != r.id {
                            found.append(m.conversationId)
                        }
                    }
                    let subDir = AGYLocator.subagentsDir(brainDir: brain, conversationId: r.id)
                    if AppFS.isDir(subDir), let files = try? FileManager.default.contentsOfDirectory(atPath: subDir) {
                        for f in files where f.hasSuffix(".json") {
                            let cid = String(f.dropLast(5))
                            if AGYLocator.isSafeConversationId(cid) && cid != r.id {
                                found.append(cid)
                            }
                        }
                    }
                }
                childIds = found
                if !isLiveRoot && r.lastModifiedSec > 0 {
                    unindexedChildrenCache.set((mtime: r.lastModifiedSec, childIds: found), for: r.id)
                }
            }
            for cid in childIds where parentById[cid] == nil && records[cid] != nil {
                parentById[cid] = r.id
            }
        }

        var rootCache: [String: String] = [:]
        rootCache.reserveCapacity(records.count)
        func rootMissionId(for cid: String) -> String {
            if let hit = rootCache[cid] { return hit }
            var cur = cid
            var visited = Set([cid])
            var steps = 0
            while steps < 8, let p = parentById[cur], !p.isEmpty, visited.insert(p).inserted {
                cur = p
                steps += 1
            }
            if let bid = records[cur]?.battleId, !bid.isEmpty, let primary = battlePrimaryById[bid] {
                cur = primary
            }
            rootCache[cid] = cur
            return cur
        }

        // Effective workspace per root mission (root's workspacePath, falling back to first non-empty child workspacePath).
        var workspaceByRoot: [String: String] = [:]
        for r in records.values {
            let rootId = rootMissionId(for: r.id)
            if r.id == rootId && !r.workspacePath.isEmpty {
                workspaceByRoot[rootId] = r.workspacePath
            } else if (workspaceByRoot[rootId]?.isEmpty ?? true) && !r.workspacePath.isEmpty {
                workspaceByRoot[rootId] = r.workspacePath
            }
        }

        struct MissionAccum {
            var costUSD: Double = 0
            var totalTokens: Int = 0
            var tokensByModel: [ModelClass: Int] = [:]
            var countByModel: [ModelClass: Int] = [:]
            var matchedFirstTs: Double = .greatestFiniteMagnitude
            var matchedLastTs: Double = 0
            var overallFirstTs: Double = .greatestFiniteMagnitude
            var overallLastTs: Double = 0
            var isPlayable = false
            var isLive = false
            var hasChild = false
            var hasWorkflowTool = false
            var hasSubagentTool = false
        }

        var accumByRoot: [String: MissionAccum] = [:]
        var allowedDayKeysForRange: Set<String>? = nil
        if targetDayKey == nil && (windowEnd - windowStart) <= 400 * 86_400.0 {
            var keys = Set<String>()
            var t = windowStart
            while t < windowEnd {
                keys.insert(AppDate.dayKey(Date(timeIntervalSince1970: t)))
                t += 86_400.0
            }
            keys.insert(AppDate.dayKey(Date(timeIntervalSince1970: max(windowStart, windowEnd - 1.0))))
            allowedDayKeysForRange = keys
        }

        for r in records.values {
            guard alive() else { return [] }
            let rootId = rootMissionId(for: r.id)
            if let targetWs = targetWorkspaceName {
                let wsName = ReplayLogic.resolveWorkspaceDisplayName(workspaceByRoot[rootId] ?? "", homeDir: homeDir)
                if wsName != targetWs { continue }
            }
            let convLive = liveSessionKeys.contains(SessionKey(source: .antigravity, rawId: r.id))
            guard let usage = loadConversationUsage(
                cid: r.id, record: r, windowStart: windowStart, windowEnd: windowEnd, isLive: convLive, isCurrent: isCurrent
            ) else { continue }

            var matchedCost = 0.0
            var matchedTokens = 0
            var mTok: [ModelClass: Int] = [:]
            var mCnt: [ModelClass: Int] = [:]
            var mFirst = Double.greatestFiniteMagnitude
            var mLast = 0.0

            if let dk = targetDayKey {
                guard let bucket = usage.dayBuckets[dk], bucket.costUSD > 0 || bucket.totalTokens > 0 else { continue }
                matchedCost = bucket.costUSD
                matchedTokens = bucket.totalTokens
                mTok = bucket.tokensByModel
                mCnt = bucket.countByModel
                mFirst = bucket.firstTs
                mLast = bucket.lastTs
            } else {
                for turn in usage.turns where turn.timestamp >= windowStart && turn.timestamp < windowEnd {
                    matchedCost += turn.costUSD
                    matchedTokens = matchedTokens.addingReportingOverflow(turn.tokens).overflow ? Int.max : (matchedTokens + turn.tokens)
                    if turn.modelClass != .other {
                        mTok[turn.modelClass, default: 0] += turn.tokens
                        mCnt[turn.modelClass, default: 0] += 1
                    }
                    if turn.timestamp < mFirst { mFirst = turn.timestamp }
                    if turn.timestamp > mLast { mLast = turn.timestamp }
                }
                guard matchedCost > 0 || matchedTokens > 0 else { continue }
                // Refine span using step bounds within the window days.
                if let dks = allowedDayKeysForRange {
                    for dk in dks {
                        guard let b = usage.dayBuckets[dk] else { continue }
                        if b.firstTs >= windowStart && b.firstTs < windowEnd && b.firstTs < mFirst { mFirst = b.firstTs }
                        if b.lastTs >= windowStart && b.lastTs < windowEnd && b.lastTs > mLast { mLast = b.lastTs }
                    }
                }
            }

            var acc = accumByRoot[rootId] ?? MissionAccum()
            acc.costUSD += matchedCost
            acc.totalTokens = acc.totalTokens.addingReportingOverflow(matchedTokens).overflow ? Int.max : (acc.totalTokens + matchedTokens)
            for (k, v) in mTok { acc.tokensByModel[k, default: 0] += v }
            for (k, v) in mCnt { acc.countByModel[k, default: 0] += v }
            if mFirst < acc.matchedFirstTs { acc.matchedFirstTs = mFirst }
            if mLast > acc.matchedLastTs { acc.matchedLastTs = mLast }
            if let f = usage.firstTs, f < acc.overallFirstTs { acc.overallFirstTs = f }
            if let l = usage.lastTs, l > acc.overallLastTs { acc.overallLastTs = l }
            if usage.isPlayable { acc.isPlayable = true }
            if convLive || liveSessionKeys.contains(SessionKey(source: .antigravity, rawId: rootId)) { acc.isLive = true }
            if r.id != rootId { acc.hasChild = true }
            if usage.hasWorkflowTool { acc.hasWorkflowTool = true }
            if usage.hasSubagentTool { acc.hasSubagentTool = true }
            accumByRoot[rootId] = acc
        }

        guard alive(), !accumByRoot.isEmpty else { return [] }

        let rankedRoots = accumByRoot.compactMap { (rootId, acc) -> (id: String, acc: MissionAccum, startedAt: Double)? in
            guard acc.costUSD > 0 || acc.totalTokens > 0 else { return nil }
            let started: Double = {
                if acc.matchedFirstTs.isFinite && acc.matchedFirstTs < .greatestFiniteMagnitude { return acc.matchedFirstTs }
                if acc.overallFirstTs.isFinite && acc.overallFirstTs < .greatestFiniteMagnitude { return acc.overallFirstTs }
                return records[rootId]?.lastModifiedSec ?? 0
            }()
            return (rootId, acc, started)
        }.sorted { a, b in
            if a.acc.costUSD != b.acc.costUSD { return a.acc.costUSD > b.acc.costUSD }
            if a.acc.totalTokens != b.acc.totalTokens { return a.acc.totalTokens > b.acc.totalTokens }
            if a.startedAt != b.startedAt { return a.startedAt > b.startedAt }
            return a.id < b.id
        }.prefix(limit)

        var results: [SessionSummaryDigest] = []
        results.reserveCapacity(rankedRoots.count)
        for item in rankedRoots {
            guard alive() else { return [] }
            let rootId = item.id
            let acc = item.acc
            let rootRec = records[rootId]
            let rootBrain = locateBrainDir(for: rootId, preferredSurface: rootRec?.appDataDir)
            let swarm = rootBrain.flatMap { inspectSwarmDir(brainDir: $0, conversationId: rootId) }
            let (children, wsHint) = discoverChildren(
                rootId: rootId, rootBrainDir: rootBrain, rootRecord: rootRec,
                records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, preloadedSwarm: swarm?.members
            )
            let rootTxPath = rootBrain.map { AGYLocator.transcriptPath(brainDir: $0, conversationId: rootId) }
            let needPrompt = (rootRec?.title.isEmpty ?? true) && (swarm?.title?.isEmpty ?? true)
            let prompt = needPrompt ? rootTxPath.flatMap { Self.peekTranscript(at: $0, needHints: false).prompt } : nil
            let rawTitle = resolveTitle(
                id: rootId,
                dbTitle: rootRec?.title ?? "",
                dbPreview: rootRec?.preview ?? "",
                swarmTitle: swarm?.title,
                prompt: prompt
            )
            let safeTitle = ReplayLogic.sanitizeSessionTitle(rawTitle, homeDir: homeDir)
            let wsPath = !(workspaceByRoot[rootId]?.isEmpty ?? true) ? workspaceByRoot[rootId]! : wsHint
            let wsLabel = wsPath.isEmpty ? "" : ReplayLogic.resolveWorkspaceDisplayName(wsPath, homeDir: homeDir)

            let topology: SessionTopologyKind = (!(rootRec?.battleId.isEmpty ?? true) || children.contains { $0.kind == .battleBranch }) ? .battle
                : ((swarm != nil || children.contains { $0.kind == .swarmWorker }) ? .swarm
                    : ((children.contains { $0.kind == .workflowStage } || acc.hasWorkflowTool) ? .dynamicWorkflow
                        : ((!children.isEmpty || acc.hasChild || acc.hasSubagentTool) ? .subagentTree : .solo)))

            let matchedSpan = (acc.matchedLastTs > acc.matchedFirstTs && acc.matchedFirstTs < .greatestFiniteMagnitude) ? (acc.matchedLastTs - acc.matchedFirstTs) : 0
            let overallSpan = (acc.overallLastTs > acc.overallFirstTs && acc.overallFirstTs < .greatestFiniteMagnitude) ? (acc.overallLastTs - acc.overallFirstTs) : 0
            let durationSec = matchedSpan > 0 ? matchedSpan : overallSpan
            let playable = acc.isPlayable || (swarm != nil && rootBrain.flatMap { AppFS.stat(Self.swarmBoardPath(brainDir: $0, conversationId: rootId)) } != nil)

            results.append(SessionSummaryDigest(
                id: ReplayLogic.replaySessionKey(source: .antigravity, sessionId: rootId),
                title: safeTitle.isEmpty ? "Session \(rootId.prefix(8))" : safeTitle,
                workspaceLabel: wsLabel,
                topology: topology,
                dominantModel: Self.dominantModel(tokensByModel: acc.tokensByModel, countByModel: acc.countByModel),
                durationSec: durationSec,
                costUSD: acc.costUSD,
                totalTokens: acc.totalTokens,
                startedAt: item.startedAt,
                isPlayable: playable,
                isLive: acc.isLive
            ))
        }
        if !cachedRecordsStamp.isEmpty {
            var watched: [(path: String, mtime: Double, size: Int64)] = []
            watched.reserveCapacity(results.count * 2)
            for item in results {
                let rawRootId = ReplayLogic.decodeReplayMissionKey(item.id)?.rawId ?? item.id
                let surf = records[rawRootId]?.appDataDir
                if let b = locateBrainDir(for: rawRootId, preferredSurface: surf) {
                    let tp = AGYLocator.transcriptPath(brainDir: b, conversationId: rawRootId)
                    if let st = AppFS.stat(tp) { watched.append((tp, st.mtime, st.size)) }
                }
                if let db = locateConversationDB(for: rawRootId, preferredSurface: surf) {
                    watched.append((db.path, db.stamp.dbMtime, db.stamp.dbSize))
                    let walPath = db.path + "-wal"
                    if let wst = AppFS.stat(walPath) {
                        watched.append((walPath, wst.mtime, wst.size))
                    } else {
                        watched.append((walPath, 0, -1))
                    }
                }
            }
            drillDownResultCache.set(
                CachedDrillDownResult(recordsStamp: cachedRecordsStamp, liveSessionKeys: liveSessionKeys, watchedFiles: watched, results: results),
                for: queryCacheKey
            )
        }
        return results
    }

    /// Fast SWAR zero-copy line parser reusing `TranscriptParse.parseStep` for usage rollup (skips large tool_call argument strings).
    private static func parseUsageStepsFast(jsonlText: String) -> [ReplayRawStep] {
        var out: [ReplayRawStep] = []
        for rawLine in jsonlText.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tsStep = TranscriptParse.parseStep(String(rawLine)),
                  let ts = tsStep.createdAt?.timeIntervalSince1970, ts.isFinite, ts > 0 else { continue }
            let normTools = tsStep.toolNames.map { raw -> String in
                raw.hasPrefix("default_api:") ? String(raw.dropFirst(12)) : raw
            }
            out.append(ReplayRawStep(
                stepIndex: tsStep.stepIndex,
                timestamp: ts,
                type: tsStep.type.rawValue,
                status: tsStep.status.rawValue,
                model: tsStep.model,
                inputTokens: tsStep.inputTokens,
                cacheReadTokens: tsStep.cacheReadTokens,
                cacheWriteTokens: tsStep.cacheWriteTokens,
                outputTokens: tsStep.outputTokens,
                toolNames: normTools
            ))
        }
        return out
    }

    /// Lightweight read-only SQLite usage reader: when JSONL already provides steps, restricts `steps` scan to billable rows (`step_type IN (15, 23)`).
    private static func readSQLiteUsageTrackData(at dbPath: String, billableStepsOnly: Bool, isCurrent: (@Sendable () -> Bool)?) -> ReplaySQLiteTrackData? {
        guard billableStepsOnly else { return readSQLiteTrackData(at: dbPath, isCurrent: isCurrent) }
        let alive = { isCurrent?() ?? true }
        guard alive() else { return nil }
        return AppSQLite.withReadOnly(at: dbPath) { db in
            guard alive(), let stepCols = AppSQLite.tableColumns(in: db, table: "steps"),
                  stepCols.contains("idx"), stepCols.contains("step_type"), stepCols.contains("status"), stepCols.contains("metadata") else {
                return nil
            }
            var decodedSteps: [ReplaySQLiteDecodedStep] = []
            var cancelled = false, seen = 0
            _ = AppSQLite.stepEach(db, sql: "SELECT idx, step_type, status, metadata FROM steps WHERE step_type IN (15, 23) ORDER BY idx ASC") { s in
                if cancelled { return }
                seen += 1
                if (seen & 63) == 0 && !alive() { cancelled = true; return }
                let metaBytes = Int(sqlite3_column_bytes(s, 3))
                let meta: Data = (metaBytes > 0 && metaBytes <= maxSQLiteBlobBytes) ? (AppSQLite.bytes(s, 3) ?? Data()) : Data()
                decodedSteps.append(ReplayLogic.decodeSQLiteStepRow(ReplaySQLiteStepRow(
                    index: Int(sqlite3_column_int(s, 0)),
                    stepType: Int(sqlite3_column_int(s, 1)),
                    status: Int(sqlite3_column_int(s, 2)),
                    metadata: meta
                )))
            }
            guard !cancelled, alive() else { return nil }

            var decodedGen: [ReplaySQLiteDecodedGenMeta] = []
            if let genCols = AppSQLite.tableColumns(in: db, table: "gen_metadata"),
               genCols.contains("idx"), genCols.contains("data") {
                var genSeen = 0
                _ = AppSQLite.stepEach(db, sql: "SELECT idx, data FROM gen_metadata ORDER BY idx ASC") { s in
                    if cancelled { return }
                    genSeen += 1
                    if (genSeen & 63) == 0 && !alive() { cancelled = true; return }
                    let dataBytes = Int(sqlite3_column_bytes(s, 1))
                    guard dataBytes > 0 && dataBytes <= maxSQLiteBlobBytes, let data = AppSQLite.bytes(s, 1) else { return }
                    decodedGen.append(ReplayLogic.decodeSQLiteGenMetaRow(ReplaySQLiteGenMetaRow(
                        index: Int(sqlite3_column_int(s, 0)),
                        data: data
                    )))
                }
            }
            guard !cancelled, alive(), !decodedSteps.isEmpty || !decodedGen.isEmpty else { return nil }
            return ReplayLogic.assembleSQLiteTrackData(steps: decodedSteps, genMetadata: decodedGen)
        }
    }

    private func buildAndCacheTimeline(
        missionId: String,
        rawConversationId: String,
        enabledSources: Set<AgentSource>,
        isCurrent: (@Sendable () -> Bool)? = nil,
        guardForSource: (@Sendable (AgentSource) -> ExternalAuthGuard)? = nil
    ) -> ReplayTimeline? {
        let alive: @Sendable () -> Bool = { isCurrent?() ?? true }
        let codexGuard: ExternalAuthGuard = guardForSource?(.codex) ?? ExternalAuthGuard.checking(isCurrent)
        let codexAlive: @Sendable () -> Bool = {
            codexGuard.isCurrent() && alive()
        }
        guard alive() else { return nil }
        let records = loadAllConversationRecords(isCurrent: isCurrent)
        let rootRec = records[rawConversationId], prefSurf = rootRec?.appDataDir, rootBrain = locateBrainDir(for: rawConversationId, preferredSurface: prefSurf)
        let rootDBLoc = locateConversationDB(for: rawConversationId, preferredSurface: prefSurf)
        guard alive(), rootRec != nil || rootBrain != nil || rootDBLoc != nil else { return nil }

        let rootTxPath = rootBrain.map { AGYLocator.transcriptPath(brainDir: $0, conversationId: rawConversationId) }
        let rootStat = rootTxPath.flatMap(AppFS.stat), (childrenByParent, battleGroups) = indexRelations(records)
        let swarm = rootBrain.flatMap { inspectSwarmDir(brainDir: $0, conversationId: rawConversationId) }
        let boardPath = rootBrain.map { Self.swarmBoardPath(brainDir: $0, conversationId: rawConversationId) }
        let boardStat = boardPath.flatMap(AppFS.stat), membersStat = rootBrain.flatMap { AppFS.stat(AGYLocator.swarmMembersPath(brainDir: $0, conversationId: rawConversationId)) }
        let (allChildren, wsHint) = discoverChildren(rootId: rawConversationId, rootBrainDir: rootBrain, rootRecord: rootRec, records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, preloadedSwarm: swarm?.members)
        guard alive() else { return nil }

        typealias SelectedChild = (child: DiscoveredChild, txPath: String?, txStat: AppFS.Stat?, dbPath: String?, dbStamp: AppFS.DBWalStamp?)
        let selected = allChildren.compactMap { child -> SelectedChild? in
            let childSurf = records[child.conversationId]?.appDataDir ?? prefSurf
            let paths = AGYLocator.candidateTranscriptPaths(home: homeDir, conversationId: child.conversationId, preferredSurface: childSurf, envDataDir: envDataDir)
            let txHit = AppFS.newestExisting(in: paths, requireNonEmpty: true)
            let dbHit = locateConversationDB(for: child.conversationId, preferredSurface: childSurf)
            guard txHit != nil || dbHit != nil else { return nil }
            return (child, txHit?.path, txHit?.stat, dbHit?.path, dbHit?.stamp)
        }.sorted { a, b in
            if a.child.depth != b.child.depth { return a.child.depth < b.child.depth }
            let at = max(a.child.lastModifiedSec, a.txStat?.mtime ?? 0, a.dbStamp?.activityMtime ?? 0)
            let bt = max(b.child.lastModifiedSec, b.txStat?.mtime ?? 0, b.dbStamp?.activityMtime ?? 0)
            if at != bt { return at > bt }
            if a.child.stepCount != b.child.stepCount { return a.child.stepCount > b.child.stepCount }
            return a.child.name != b.child.name ? a.child.name < b.child.name : a.child.conversationId < b.child.conversationId
        }.prefix(Self.maxChildTracks)

        let knownTrackIds = Set([rawConversationId] + allChildren.map(\.conversationId))
        let linkedDelegations = matchingDelegations(for: rawConversationId, knownTrackIds: knownTrackIds, all: loadDelegationManifests())
        onAfterAGYPhaseBeforeExternal?()
        guard alive() else { return nil }
        let allowCodexRollouts = enabledSources.contains(.codex) && codexAlive()
        let ids = Set(linkedDelegations.compactMap { item -> String? in
            guard allowCodexRollouts, item.record.childSource == .codex else { return nil }
            return item.record.childThreadId
        })
        let rollouts: [ExternalParsedFileEntry] = (!ids.isEmpty && codexAlive())
            ? external.codexReplayFiles(threadIds: ids, authGuard: codexGuard)
            : []
        guard alive() else { return nil }
        let pricing: NativePricingCatalog = rollouts.isEmpty ? .fallback : external.loadPricingCatalog()
        guard alive() else { return nil }
        let cacheKey = Self.buildCacheKey(
            missionId: missionId, rootStat: rootStat, rootDBStamp: rootDBLoc?.stamp,
            membersStat: membersStat, boardStat: boardStat,
            childStats: selected.map { ($0.child.conversationId, $0.txStat, $0.dbStamp) },
            delegationStats: linkedDelegations.map { ("\($0.record.childSource.rawValue):\($0.record.jobId)", $0.stat) },
            rollouts: rollouts, pricingSignature: pricing.replaySignature,
            enabledSources: enabledSources
        )
        if let cached = timelineCache.get(cacheKey) { return alive() ? cached : nil }

        let wsPath = !(rootRec?.workspacePath.isEmpty ?? true) ? rootRec!.workspacePath : wsHint
        let rootWsArg = wsPath.isEmpty ? nil : wsPath
        let rootJSONLSteps = rootTxPath.flatMap { AppFS.readTailText(at: $0, maxBytes: Self.maxTranscriptBytes) }.map {
            alive() ? ReplayLogic.parseTranscriptSteps(jsonlText: $0, workspacePath: rootWsArg, homeDir: homeDir) : []
        } ?? []
        guard alive() else { return nil }
        let rootSQLiteData = rootDBLoc.flatMap { Self.readSQLiteTrackData(at: $0.path, isCurrent: isCurrent) }
        guard alive() else { return nil }
        let rootSteps: [ReplayRawStep] = {
            if !rootJSONLSteps.isEmpty { return rootSQLiteData.map { ReplayLogic.mergeRawSteps(rootJSONLSteps, sqliteData: $0) } ?? rootJSONLSteps }
            if let sq = rootSQLiteData { return ReplayLogic.buildRawSteps(fromSQLite: sq) }
            return []
        }()
        let boardEvents = ((boardStat?.size ?? 0) > 0 ? boardPath : nil).flatMap { AppFS.readTailText(at: $0, maxBytes: Self.maxBoardBytes) }.map { alive() ? ReplayLogic.parseSwarmBoard(jsonlText: $0) : [] } ?? []

        var childInputs: [ReplayChildInput] = []
        var childSQLiteData: [String: ReplaySQLiteTrackData] = [:]
        for item in selected {
            guard alive() else { return nil }
            let childWsRaw = records[item.child.conversationId]?.workspacePath ?? ""
            let childWsArg = !childWsRaw.isEmpty ? childWsRaw : rootWsArg
            let jsonlSteps: [ReplayRawStep] = item.txPath.flatMap { AppFS.readTailText(at: $0, maxBytes: Self.maxTranscriptBytes) }.map {
                alive() ? ReplayLogic.parseTranscriptSteps(jsonlText: $0, workspacePath: childWsArg, homeDir: homeDir) : []
            } ?? []
            guard alive() else { return nil }
            let sqData = item.dbPath.flatMap { Self.readSQLiteTrackData(at: $0, isCurrent: isCurrent) }
            guard alive() else { return nil }
            if let sq = sqData { childSQLiteData[item.child.conversationId] = sq }
            let steps: [ReplayRawStep] = {
                if !jsonlSteps.isEmpty { return sqData.map { ReplayLogic.mergeRawSteps(jsonlSteps, sqliteData: $0) } ?? jsonlSteps }
                if let sq = sqData { return ReplayLogic.buildRawSteps(fromSQLite: sq) }
                return []
            }()
            if !steps.isEmpty {
                childInputs.append(ReplayChildInput(conversationId: item.child.conversationId, name: item.child.name, roleLabel: item.child.roleLabel, kind: item.child.kind, parentId: item.child.parentId, depth: item.child.depth, steps: steps))
            }
        }
        guard alive(), !rootSteps.isEmpty || !childInputs.isEmpty || !boardEvents.isEmpty || !linkedDelegations.isEmpty else { return nil }

        let prompt = rootTxPath.flatMap { Self.peekTranscript(at: $0, needHints: false).prompt }
        let bid = rootRec?.battleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = ReplayLogic.canonicalizeAGYTimelineInputs(
            rawRootId: rawConversationId,
            children: childInputs,
            childSQLiteData: childSQLiteData
        )
        let meta = ReplayMissionMeta(
            conversationId: canonical.rootMissionId,
            title: resolveTitle(id: rawConversationId, dbTitle: rootRec?.title ?? "", dbPreview: rootRec?.preview ?? "", swarmTitle: swarm?.title, prompt: prompt),
            workspaceLabel: wsPath.isEmpty ? "" : ReplayLogic.resolveWorkspaceDisplayName(wsPath, homeDir: homeDir), battleId: (bid?.isEmpty == false) ? bid : nil, hasSwarmDir: swarm != nil
        )
        let baseTimeline = ReplayLogic.buildTimeline(
            meta: meta, rootSteps: rootSteps, children: canonical.children, boardEvents: boardEvents,
            rootSQLiteData: rootSQLiteData, childSQLiteData: canonical.childSQLiteData
        )
        let timeline: ReplayTimeline
        if !linkedDelegations.isEmpty {
            var parentRawTs: [Double] = []
            parentRawTs.reserveCapacity(rootSteps.count + boardEvents.count + childInputs.reduce(0) { $0 + $1.steps.count })
            for s in rootSteps where s.timestamp.isFinite && s.timestamp > 0 { parentRawTs.append(s.timestamp) }
            for c in childInputs {
                for s in c.steps where s.timestamp.isFinite && s.timestamp > 0 { parentRawTs.append(s.timestamp) }
            }
            for b in boardEvents where b.timestamp.isFinite && b.timestamp > 0 { parentRawTs.append(b.timestamp) }
            let parentOriginTs = parentRawTs.min()
            guard alive() else { return nil }
            let tracks: [String: [ReplayRawStep]]
            if !rollouts.isEmpty {
                guard codexAlive() else { return nil }
                tracks = external.loadCodexSteps(rollouts, authGuard: codexGuard)
                guard alive() else { return nil }
            } else {
                tracks = [:]
            }
            let tree = CodexThreadIndex(rollouts)
            let delegatedInputs = linkedDelegations.map { item -> ReplayDelegatedTrackInput in
                let manifest = item.record
                let thread = manifest.childThreadId
                let steps = (enabledSources.contains(.codex) && manifest.childSource == .codex) ? (thread.flatMap { tracks[$0] } ?? []) : []
                let children = (enabledSources.contains(.codex) && manifest.childSource == .codex) ? (thread.map { tree.replayChildren(of: $0, steps: tracks) } ?? []) : []
                let mappedParentTrackId = ReplayLogic.replaySessionKey(source: .antigravity, sessionId: item.parentTrackId)
                return ReplayDelegatedTrackInput(
                    manifest: manifest, childOriginTimestamp: steps.first?.timestamp,
                    parentTrackId: mappedParentTrackId, childRawSteps: steps, descendants: children
                )
            }
            guard alive() else { return nil }
            timeline = ReplayLogic.mergeDelegatedTracks(
                into: baseTimeline,
                parentOriginTimestamp: parentOriginTs,
                parentRawTimestamps: parentRawTs,
                delegatedTracks: delegatedInputs, pricing: pricing
            )
        } else {
            timeline = baseTimeline
        }
        guard alive() else { return nil }
        timelineCache.set(timeline, for: cacheKey)
        return timeline
    }

    // MARK: - 3. Multi-Topology BFS Discovery & Helpers

    private func discoverChildren(
        rootId: String, rootBrainDir: String?, rootRecord: ConversationRecord?, records: [String: ConversationRecord],
        childrenByParent: [String: [ConversationRecord]], battleGroups: [String: [ConversationRecord]], preloadedSwarm: [AGYSwarmMember]?
    ) -> ([DiscoveredChild], String) {
        var visited = Set([rootId]), byId: [String: DiscoveredChild] = [:], order: [String] = []
        var bfs: [(String, String?, Int)] = [(rootId, rootBrainDir, 1)], rootWs = ""

        func upsert(_ id: String, _ name: String, _ role: String, _ kind: ReplayTrackKind, _ parentId: String, _ depth: Int, roster: Bool = false, surface: String? = nil) {
            guard AGYLocator.isSafeConversationId(id), id != rootId else { return }
            let dbRec = records[id]
            if var ex = byId[id] {
                if roster && !name.isEmpty {
                    ex.name = name
                    ex.hasRosterName = true
                } else if ex.name.isEmpty && !name.isEmpty { ex.name = name }
                if ex.kind == .subagent && kind != .subagent { ex.kind = kind }
                if !role.isEmpty && (ex.roleLabel.isEmpty || ex.roleLabel == "Subagent") { ex.roleLabel = role }
                if depth < ex.depth {
                    ex.depth = depth
                    ex.parentId = parentId
                }
                byId[id] = ex
                return
            }
            byId[id] = DiscoveredChild(
                conversationId: id, name: !name.isEmpty ? name : (dbRec?.agentName.isEmpty == false ? dbRec!.agentName : String(id.prefix(8))),
                roleLabel: !role.isEmpty ? role : Self.defaultRole(kind), parentId: parentId, kind: kind, depth: depth,
                stepCount: dbRec?.stepCount ?? 0, hasRosterName: roster, lastModifiedSec: dbRec?.lastModifiedSec ?? 0
            )
            order.append(id)
            if visited.insert(id).inserted && depth < Self.maxNestingDepth {
                bfs.append((id, locateBrainDir(for: id, preferredSurface: surface ?? dbRec?.appDataDir ?? rootRecord?.appDataDir), depth + 1))
            }
        }

        if let bid = rootRecord?.battleId, !bid.isEmpty, let sibs = battleGroups[bid] {
            let sorted = sibs.filter { $0.id != rootId }.sorted { $0.lastModifiedSec != $1.lastModifiedSec ? $0.lastModifiedSec < $1.lastModifiedSec : $0.id < $1.id }
            for (i, s) in sorted.enumerated() {
                upsert(s.id, !s.agentName.isEmpty ? s.agentName : (!s.title.isEmpty ? s.title : "branch-\(i + 1)"), !s.title.isEmpty ? s.title : "Battle Branch \(i + 1)", .battleBranch, rootId, 1, surface: s.appDataDir)
            }
        }

        var cursor = 0
        while cursor < bfs.count {
            let (pid, bDir, depth) = bfs[cursor]
            cursor += 1
            guard depth <= Self.maxNestingDepth else { continue }
            let members = (pid == rootId ? preloadedSwarm : nil) ?? bDir.flatMap { inspectSwarmDir(brainDir: $0, conversationId: pid)?.members } ?? []
            for m in members where !m.conversationId.isEmpty && m.conversationId != pid && m.role.lowercased() != "coordinator" {
                upsert(m.conversationId, m.name, "Swarm Worker", .swarmWorker, pid, depth, roster: true)
            }
            if let bDir = bDir {
                for man in readSubagentManifests(brainDir: bDir, conversationId: pid) {
                    if pid == rootId && rootWs.isEmpty && !man.ws.isEmpty { rootWs = man.ws }
                    let kind = Self.classifySubagent(man.type, man.role), dbName = records[man.id]?.agentName ?? ""
                    let best = !dbName.isEmpty ? dbName : (!man.type.isEmpty && man.type.lowercased() != "worker" ? man.type : (!man.role.isEmpty ? Self.compactName(man.role) : String(man.id.prefix(8))))
                    upsert(man.id, best, !man.role.isEmpty ? man.role : (!man.type.isEmpty ? man.type : Self.defaultRole(kind)), kind, pid, depth)
                }
            }
            for c in childrenByParent[pid] ?? [] {
                let lower = c.agentName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let kind: ReplayTrackKind = (lower.contains("workflow") || lower.contains("stage") || lower.contains("pipeline")) ? .workflowStage : (pid == rootId && !members.isEmpty ? .swarmWorker : .subagent)
                upsert(c.id, !c.agentName.isEmpty ? c.agentName : (!c.title.isEmpty ? c.title : String(c.id.prefix(8))), !c.title.isEmpty ? c.title : Self.defaultRole(kind), kind, pid, depth, surface: c.appDataDir)
            }
        }
        return (order.compactMap { byId[$0] }, rootWs)
    }

    private static func classifySubagent(_ typeName: String, _ role: String) -> ReplayTrackKind {
        let lt = typeName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), lr = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["worker", "swarm-worker", "swarm_worker"].contains(lt) { return .swarmWorker }
        if lt.contains("workflow") || lt.contains("stage") || lt.contains("pipeline") || lr.hasPrefix("workflow stage") { return .workflowStage }
        return .subagent
    }

    private static func defaultRole(_ kind: ReplayTrackKind) -> String {
        switch kind {
        case .root: return "Root Agent"
        case .swarmWorker: return "Swarm Worker"
        case .workflowStage: return "Workflow Stage"
        case .subagent: return "Subagent"
        case .battleBranch: return "Battle Branch"
        }
    }

    private static func compactName(_ raw: String) -> String {
        let j = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.prefix(3).joined(separator: " ")
        return j.count <= 20 ? j : String(j.prefix(19)) + "…"
    }

    private func inspectSwarmDir(brainDir: String, conversationId: String) -> (title: String?, members: [AGYSwarmMember])? {
        guard AGYLocator.isSafeConversationId(conversationId) else { return nil }
        let mPath = AGYLocator.swarmMembersPath(brainDir: brainDir, conversationId: conversationId), hasMembers = AppFS.stat(mPath) != nil
        guard hasMembers || AppFS.stat(Self.swarmBoardPath(brainDir: brainDir, conversationId: conversationId)) != nil else { return nil }
        if hasMembers, let d = try? Data(contentsOf: URL(fileURLWithPath: mPath)), let p = SessionLogic.parseSwarmMembersJSON(d) { return (p.title, p.members) }
        return (nil, [])
    }

    private func readSubagentManifests(brainDir: String, conversationId: String) -> [(id: String, type: String, role: String, ws: String)] {
        guard AGYLocator.isSafeConversationId(conversationId) else { return [] }
        let dir = AGYLocator.subagentsDir(brainDir: brainDir, conversationId: conversationId)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted().filter { $0.hasSuffix(".json") }.compactMap { file in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: (dir as NSString).appendingPathComponent(file))),
                  let rec = SessionLogic.parseSubagentRecordJSON(data), AGYLocator.isSafeConversationId(rec.conversationId) else { return nil }
            let uris = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["workspaceUris"] as? [String] ?? []
            return (rec.conversationId, rec.typeName ?? "", rec.role ?? "", uris.lazy.compactMap(SessionLogic.workspacePath(fromURI:)).first ?? "")
        }
    }

    private func locateBrainDir(for conversationId: String, preferredSurface: String?) -> String? {
        guard AGYLocator.isSafeConversationId(conversationId) else { return nil }
        var dirs: [String] = []
        if let pref = preferredSurface?.trimmingCharacters(in: .whitespacesAndNewlines), let s = AGYSurface(rawValue: pref) {
            dirs.append((AGYLocator.surfaceRoot(home: homeDir, surface: s) as NSString).appendingPathComponent("brain"))
        }
        for d in AGYLocator.brainDirs(home: homeDir, envDataDir: envDataDir) where !dirs.contains(d) { dirs.append(d) }
        var best: String?, bestMtime: Double = -1
        for d in dirs {
            if let st = AppFS.stat(AGYLocator.transcriptPath(brainDir: d, conversationId: conversationId)) {
                if st.mtime > bestMtime {
                    bestMtime = st.mtime
                    best = d
                }
            } else if best == nil && AppFS.isDir((d as NSString).appendingPathComponent(conversationId)) { best = d }
        }
        return best
    }

    private static func swarmBoardPath(brainDir: String, conversationId: String) -> String {
        ((AGYLocator.swarmMembersPath(brainDir: brainDir, conversationId: conversationId) as NSString).deletingLastPathComponent as NSString).appendingPathComponent("board.jsonl")
    }

    private func resolveTitle(id: String, dbTitle: String, dbPreview: String, swarmTitle: String?, prompt: String?) -> String {
        let raw = AITitleReader.resolveTitle(
            annotation: AITitleReader.annotationTitle(sessionId: id, home: homeDir, envDataDir: envDataDir),
            dbTitle: TranscriptParse.cleaned(dbTitle), swarmTitle: TranscriptParse.cleaned(swarmTitle),
            fallbacks: [TranscriptParse.cleaned(prompt), TranscriptParse.cleaned(dbPreview)]
        )
        if let raw {
            let safe = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
            if !safe.isEmpty { return safe }
        }
        return "Session \(id.prefix(8))"
    }

    private static func peekTranscript(at path: String, needHints: Bool) -> Peek {
        let bytes = needHints ? workflowPeekBytes : peekBytes
        guard let ht = AppFS.readHeadTailData(at: path, headBytes: bytes, tailBytes: bytes) else { return Peek() }
        var firstTs: Double?, prompt: String?, lastTs: Double?
        for line in String(decoding: ht.head.prefix(peekBytes), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if firstTs == nil { firstTs = AITitleReader.parseEpochSec((obj["created_at"] as? String) ?? (obj["timestamp"] as? String)) }
            if prompt == nil, (obj["type"] as? String)?.uppercased() == "USER_INPUT",
               let c = obj["content"] as? String, let clean = TranscriptParse.cleaned(c), !clean.isEmpty { prompt = clean }
            if firstTs != nil && prompt != nil { break }
        }
        for line in String(decoding: ht.tail.suffix(peekBytes), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).reversed() {
            guard let data = line.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ts = AITitleReader.parseEpochSec((obj["created_at"] as? String) ?? (obj["timestamp"] as? String)) else { continue }
            lastTs = ts
            break
        }
        let hasWF = needHints && [ht.head, ht.tail].contains { b in wfToks.contains { b.range(of: $0) != nil } }
        let hasSub = needHints && [ht.head, ht.tail].contains { b in subToks.contains { b.range(of: $0) != nil } }
        return Peek(firstTs: firstTs, lastTs: lastTs ?? firstTs, prompt: prompt, hasWF: hasWF, hasSub: hasSub)
    }

    private func locateConversationDB(for conversationId: String, preferredSurface: String?) -> (path: String, stamp: AppFS.DBWalStamp)? {
        guard AGYLocator.isSafeConversationId(conversationId) else { return nil }
        var paths: [String] = []
        if let pref = preferredSurface?.trimmingCharacters(in: .whitespacesAndNewlines), let s = AGYSurface(rawValue: pref) {
            paths.append(AGYLocator.conversationDBPath(surfaceRoot: AGYLocator.surfaceRoot(home: homeDir, surface: s), conversationId: conversationId))
        }
        for p in AGYLocator.candidateConversationDBPaths(home: homeDir, conversationId: conversationId, envDataDir: envDataDir) where !paths.contains(p) {
            paths.append(p)
        }
        var best: (path: String, stamp: AppFS.DBWalStamp)?
        for p in paths {
            guard let st = AppFS.dbWalStamp(at: p), st.dbSize > 0 else { continue }
            if best == nil || st.activityMtime > best!.stamp.activityMtime { best = (p, st) }
        }
        return best
    }

    private static func peekConversationDB(at dbPath: String) -> (stepCount: Int, firstTs: Double?, lastTs: Double?) {
        AppSQLite.withReadOnly(at: dbPath) { db in
            guard let cols = AppSQLite.tableColumns(in: db, table: "steps"),
                  cols.contains("idx"), cols.contains("step_type"), cols.contains("status"), cols.contains("metadata") else {
                return (0, nil, nil)
            }
            var count = 0
            _ = AppSQLite.stepEach(db, sql: "SELECT COUNT(*) FROM steps") { s in
                count = max(0, Int(sqlite3_column_int(s, 0)))
            }
            guard count > 0 else { return (0, nil, nil) }

            func readBoundary(order: String) -> Double? {
                var ts: Double?
                _ = AppSQLite.stepEach(db, sql: "SELECT idx, step_type, status, metadata FROM steps ORDER BY idx \(order) LIMIT 1") { s in
                    guard Int(sqlite3_column_bytes(s, 3)) <= maxSQLiteBlobBytes else { return }
                    let row = ReplaySQLiteStepRow(
                        index: Int(sqlite3_column_int(s, 0)),
                        stepType: Int(sqlite3_column_int(s, 1)),
                        status: Int(sqlite3_column_int(s, 2)),
                        metadata: AppSQLite.bytes(s, 3) ?? Data()
                    )
                    let dec = ReplayLogic.decodeSQLiteStepRow(row)
                    ts = (order == "DESC") ? (dec.updatedAt ?? dec.completedAt ?? dec.effectiveTimestamp) : dec.effectiveTimestamp
                }
                return ts
            }
            let first = readBoundary(order: "ASC")
            let last = readBoundary(order: "DESC") ?? first
            return (count, first, last)
        } ?? (0, nil, nil)
    }

    private static func readSQLiteTrackData(at dbPath: String, isCurrent: (@Sendable () -> Bool)?) -> ReplaySQLiteTrackData? {
        let alive = { isCurrent?() ?? true }
        guard alive() else { return nil }
        return AppSQLite.withReadOnly(at: dbPath) { db in
            guard alive(), let stepCols = AppSQLite.tableColumns(in: db, table: "steps"),
                  stepCols.contains("idx"), stepCols.contains("step_type"), stepCols.contains("status"), stepCols.contains("metadata") else {
                return nil
            }
            let hasErrCol = stepCols.contains("error_details")
            let stepSQL = "SELECT idx, step_type, status, metadata, \(hasErrCol ? "error_details" : "NULL") FROM steps ORDER BY idx ASC"
            var decodedSteps: [ReplaySQLiteDecodedStep] = []
            var cancelled = false, seen = 0
            _ = AppSQLite.stepEach(db, sql: stepSQL) { s in
                if cancelled { return }
                seen += 1
                if (seen & 63) == 0 && !alive() { cancelled = true; return }
                let metaBytes = Int(sqlite3_column_bytes(s, 3))
                let meta: Data = (metaBytes > 0 && metaBytes <= maxSQLiteBlobBytes) ? (AppSQLite.bytes(s, 3) ?? Data()) : Data()
                let hasErr = hasErrCol && sqlite3_column_bytes(s, 4) > 0
                let row = ReplaySQLiteStepRow(
                    index: Int(sqlite3_column_int(s, 0)),
                    stepType: Int(sqlite3_column_int(s, 1)),
                    status: Int(sqlite3_column_int(s, 2)),
                    metadata: meta,
                    errorDetails: hasErr ? Data([1]) : nil
                )
                // Decode immediately per row so large metadata blobs (e.g. ToolCall args_json) are never retained.
                decodedSteps.append(ReplayLogic.decodeSQLiteStepRow(row))
            }
            guard !cancelled, alive() else { return nil }

            var decodedGen: [ReplaySQLiteDecodedGenMeta] = []
            if let genCols = AppSQLite.tableColumns(in: db, table: "gen_metadata"),
               genCols.contains("idx"), genCols.contains("data") {
                var genSeen = 0
                _ = AppSQLite.stepEach(db, sql: "SELECT idx, data FROM gen_metadata ORDER BY idx ASC") { s in
                    if cancelled { return }
                    genSeen += 1
                    if (genSeen & 63) == 0 && !alive() { cancelled = true; return }
                    let dataBytes = Int(sqlite3_column_bytes(s, 1))
                    guard dataBytes > 0 && dataBytes <= maxSQLiteBlobBytes, let data = AppSQLite.bytes(s, 1) else { return }
                    decodedGen.append(ReplayLogic.decodeSQLiteGenMetaRow(ReplaySQLiteGenMetaRow(
                        index: Int(sqlite3_column_int(s, 0)),
                        data: data
                    )))
                }
            }
            guard !cancelled, alive(), !decodedSteps.isEmpty || !decodedGen.isEmpty else { return nil }
            return ReplayLogic.assembleSQLiteTrackData(steps: decodedSteps, genMetadata: decodedGen)
        }
    }

    // MARK: - 4. Cross-Harness Delegation Manifest & Codex Rollout Loader

    private func loadDelegationManifests() -> [(record: DelegationManifestRecord, stat: AppFS.Stat)] {
        let dir = AGYLocator.delegationsDir(
            home: homeDir,
            envDelegationsDir: AGYLocator.resolvedDelegationsEnvDir(environment: ProcessInfo.processInfo.environment)
        )
        guard AppFS.isDir(dir), let entries = try? FileManager.default.contentsOfDirectory(atPath: dir) else {
            if !delegationManifestCache.isEmpty { delegationManifestCache.removeAll(keepingCapacity: false) }
            return []
        }
        var seenPaths = Set<String>()
        var out: [(record: DelegationManifestRecord, stat: AppFS.Stat)] = []
        for name in entries.sorted() where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let fullPath = (dir as NSString).appendingPathComponent(name)
            guard let st = AppFS.stat(fullPath), !st.isDir, st.size > 0, st.size <= 256 * 1024 else { continue }
            seenPaths.insert(fullPath)
            if let hit = delegationManifestCache[fullPath], hit.size == st.size, hit.mtime == st.mtime {
                if let rec = hit.record { out.append((rec, st)) }
                continue
            }
            let parsed = (try? Data(contentsOf: URL(fileURLWithPath: fullPath))).flatMap {
                SessionLogic.parseDelegationManifestJSON($0, expectedFilename: name)
            }
            delegationManifestCache[fullPath] = (st.size, st.mtime, parsed)
            if let rec = parsed { out.append((rec, st)) }
        }
        if delegationManifestCache.count != seenPaths.count {
            delegationManifestCache = delegationManifestCache.filter { seenPaths.contains($0.key) }
        }
        return out
    }

    private func matchingDelegations(
        for rootId: String,
        knownTrackIds: Set<String>,
        all: [(record: DelegationManifestRecord, stat: AppFS.Stat)]
    ) -> [(record: DelegationManifestRecord, stat: AppFS.Stat, parentTrackId: String)] {
        struct DelegJobKey: Hashable {
            let childSource: AgentSource
            let jobId: String
        }
        var byJob: [DelegJobKey: (record: DelegationManifestRecord, stat: AppFS.Stat, parentTrackId: String)] = [:]
        for item in all {
            let m = item.record
            guard m.parentSource == .antigravity else { continue }
            let resolvedParent: String?
            if let pid = m.parentConversationId, knownTrackIds.contains(pid) {
                resolvedParent = pid
            } else if m.rootConversationId == rootId {
                resolvedParent = rootId
            } else {
                resolvedParent = nil
            }
            guard let parentTrackId = resolvedParent else { continue }
            let jk = DelegJobKey(childSource: m.childSource, jobId: m.jobId)
            if let ex = byJob[jk] {
                let mTs = m.lastEventAtEpoch ?? m.startedAtEpoch ?? 0
                let exTs = ex.record.lastEventAtEpoch ?? ex.record.startedAtEpoch ?? 0
                if m.round > ex.record.round || (m.round == ex.record.round && mTs >= exTs) {
                    byJob[jk] = (m, item.stat, parentTrackId)
                }
            } else {
                byJob[jk] = (m, item.stat, parentTrackId)
            }
        }
        return byJob.values.sorted { a, b in
            let at = a.record.startedAtEpoch ?? a.record.lastEventAtEpoch ?? .greatestFiniteMagnitude
            let bt = b.record.startedAtEpoch ?? b.record.lastEventAtEpoch ?? .greatestFiniteMagnitude
            if at != bt { return at < bt }
            if a.record.round != b.record.round { return a.record.round < b.record.round }
            if a.record.jobId != b.record.jobId { return a.record.jobId < b.record.jobId }
            return a.record.childSource.rawValue < b.record.childSource.rawValue
        }.prefix(Self.maxChildTracks).map { $0 }
    }

    private static func buildCacheKey(
        missionId: String, rootStat: AppFS.Stat?, rootDBStamp: AppFS.DBWalStamp?,
        membersStat: AppFS.Stat?, boardStat: AppFS.Stat?,
        childStats: [(String, AppFS.Stat?, AppFS.DBWalStamp?)],
        delegationStats: [(String, AppFS.Stat)] = [],
        rollouts: [ExternalParsedFileEntry], pricingSignature: Int,
        enabledSources: Set<AgentSource> = [.antigravity]
    ) -> String {
        func ms(_ s: Double) -> Int64 { (s * 1000).isFinite ? Int64(min(max(s * 1000, -Double(Int64.max / 2)), Double(Int64.max / 2))) : 0 }
        let srcKey = enabledSources.map(\.rawValue).sorted().joined(separator: ",")
        var parts = [missionId, "s:\(srcKey)"]
        for (p, st) in [("r", rootStat), ("m", membersStat), ("b", boardStat)] where st != nil { parts.append("\(p):\(ms(st!.mtime)):\(st!.size)") }
        if let db = rootDBStamp { parts.append("rd:\(ms(db.dbMtime)):\(db.dbSize):\(ms(db.walMtime)):\(db.walSize)") }
        for (cid, st, db) in childStats {
            if let st { parts.append("\(cid):\(ms(st.mtime)):\(st.size)") }
            if let db { parts.append("\(cid)d:\(ms(db.dbMtime)):\(db.dbSize):\(ms(db.walMtime)):\(db.walSize)") }
        }
        parts.append("prices:\(pricingSignature)")
        for (jobId, mst) in delegationStats {
            parts.append("dj:\(jobId):\(ms(mst.mtime)):\(mst.size)")
        }
        for file in rollouts {
            parts.append("dr:\(file.path):\(file.inode):\(file.mtimeNs):\(file.size)")
        }
        return parts.joined(separator: "|")
    }
}
