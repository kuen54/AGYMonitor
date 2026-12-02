import Foundation
import SQLite3

/// On-demand Black Box mission indexer & multi-track timeline loader (0% idle overhead).
final class SessionReplayService {
    static let defaultMissionLimit = 30, maxChildTracks = 16, maxNestingDepth = 3, timelineCacheCapacity = 8
    static let maxTranscriptBytes: UInt64 = 8 * 1024 * 1024, maxBoardBytes: UInt64 = 4 * 1024 * 1024
    private static let maxSQLiteBlobBytes = 16 * 1024 * 1024
    private static let peekBytes = 8 * 1024, workflowPeekBytes = 128 * 1024
    private static let wfToks = [Data("\"run_workflow\"".utf8), Data("default_api:run_workflow".utf8)]
    private static let subToks = [Data("\"invoke_subagent\"".utf8), Data("\"define_subagent\"".utf8)]

    private let homeDir: String, envDataDir: String?
    private let queue = DispatchQueue(label: "com.kuen54.AGYMonitor.replay", qos: .userInitiated)
    private var timelineCache = BoundedLRUState<String, ReplayTimeline>(maxEntries: timelineCacheCapacity)
    private var cachedRecordsStamp = "", cachedRecords: [String: ConversationRecord] = [:]

    init(homeDir: String = NSHomeDirectory(), envDataDir: String? = ProcessInfo.processInfo.environment["ANTIGRAVITY_DATA_DIR"]) {
        self.homeDir = homeDir
        self.envDataDir = envDataDir
    }

    func listRecentMissionsAsync(liveSessionIds: Set<String> = [], limit: Int = defaultMissionLimit, completion: @escaping ([ReplayMissionSummary]) -> Void) {
        let cap = max(1, limit)
        queue.async { [weak self] in
            let list = self?.scanRecentMissions(liveSessionIds: liveSessionIds, limit: cap) ?? []
            DispatchQueue.main.async { completion(list) }
        }
    }

    func loadTimelineAsync(missionId: String, isCurrent: (@Sendable () -> Bool)? = nil, completion: @escaping (ReplayTimeline?) -> Void) {
        guard AGYLocator.isSafeConversationId(missionId), isCurrent?() ?? true else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        queue.async { [weak self] in
            let tl = (isCurrent?() ?? true) ? self?.buildAndCacheTimeline(missionId: missionId, isCurrent: isCurrent) : nil
            DispatchQueue.main.async { completion(tl) }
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

    private func scanRecentMissions(liveSessionIds: Set<String>, limit: Int) -> [ReplayMissionSummary] {
        let records = loadAllConversationRecords()
        guard !records.isEmpty else { return [] }
        let (childrenByParent, battleGroups) = indexRelations(records)

        var skippedBattle = Set<String>()
        for group in battleGroups.values where group.count > 1 {
            let wid = group.first { !$0.winningConversationId.isEmpty }?.winningConversationId
            let primary = wid.flatMap { id in group.first { $0.id == id } } ?? group.max {
                $0.lastModifiedSec != $1.lastModifiedSec ? $0.lastModifiedSec < $1.lastModifiedSec
                    : ($0.stepCount != $1.stepCount ? $0.stepCount < $1.stepCount : $0.id > $1.id)
            }!
            group.filter { $0.id != primary.id }.forEach { skippedBattle.insert($0.id) }
        }

        let roots = records.values.filter { r in
            if skippedBattle.contains(r.id) { return false }
            if liveSessionIds.contains(r.id) { return true }
            if !r.parentConversationId.isEmpty && (records[r.parentConversationId] != nil || locateBrainDir(for: r.parentConversationId, preferredSurface: r.appDataDir) != nil) { return false }
            return r.nestingDepth == 0 && !r.isInternal
        }.sorted {
            $0.lastModifiedSec != $1.lastModifiedSec ? $0.lastModifiedSec > $1.lastModifiedSec
                : ($0.stepCount != $1.stepCount ? $0.stepCount > $1.stepCount : $0.id < $1.id)
        }

        var missions: [ReplayMissionSummary] = [], claimed = Set<String>()
        for r in roots {
            guard missions.count < limit else { break }
            let isLive = liveSessionIds.contains(r.id)
            if claimed.contains(r.id) && !isLive { continue }
            let brain = locateBrainDir(for: r.id, preferredSurface: r.appDataDir)
            let txPath = brain.map { AGYLocator.transcriptPath(brainDir: $0, conversationId: r.id) }
            let txStat = txPath.flatMap(AppFS.stat), hasTx = (txStat?.size ?? 0) > 0
            let dbLoc = hasTx ? nil : locateConversationDB(for: r.id, preferredSurface: r.appDataDir)
            let swarm = brain.flatMap { inspectSwarmDir(brainDir: $0, conversationId: r.id) }
            let (children, wsHint) = discoverChildren(rootId: r.id, rootBrainDir: brain, rootRecord: r, records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, preloadedSwarm: swarm?.members)
            children.forEach { claimed.insert($0.conversationId) }

            let dbPeek: (stepCount: Int, firstTs: Double?, lastTs: Double?)? = (!hasTx && dbLoc != nil) ? Self.peekConversationDB(at: dbLoc!.path) : nil
            let hasPlayableDB = (dbPeek?.stepCount ?? 0) > 0
            if !hasTx && !hasPlayableDB && children.isEmpty && !isLive { continue }

            let needHints = r.battleId.isEmpty && swarm == nil && !children.contains { $0.kind == .battleBranch || $0.kind == .swarmWorker || $0.kind == .workflowStage }
            let peek = (hasTx && txPath != nil) ? Self.peekTranscript(at: txPath!, needHints: needHints) : Peek()
            let lastActive = max(r.lastModifiedSec, peek.lastTs ?? 0, txStat?.mtime ?? 0, dbPeek?.lastTs ?? 0, dbLoc?.stamp.activityMtime ?? 0)
            let startedAt = [peek.firstTs, dbPeek?.firstTs, txStat?.birthtime].compactMap { $0 }.first { $0 > AITitleReader.minValidEpochSec }.map { min($0, lastActive > 0 ? lastActive : $0) } ?? lastActive
            let topology: SessionTopologyKind = (!r.battleId.isEmpty || children.contains { $0.kind == .battleBranch }) ? .battle
                : ((swarm != nil || children.contains { $0.kind == .swarmWorker }) ? .swarm
                    : ((children.contains { $0.kind == .workflowStage } || peek.hasWF) ? .dynamicWorkflow
                        : ((!children.isEmpty || peek.hasSub) ? .subagentTree : .solo)))
            let wsPath = !r.workspacePath.isEmpty ? r.workspacePath : wsHint
            let effectiveSteps = max(r.stepCount, dbPeek?.stepCount ?? 0)
            missions.append(ReplayMissionSummary(
                id: r.id, title: resolveTitle(id: r.id, dbTitle: r.title, dbPreview: r.preview, swarmTitle: swarm?.title, prompt: peek.prompt),
                workspaceLabel: wsPath.isEmpty ? "" : SessionLogic.basename(wsPath), topology: topology, startedAt: startedAt, lastActiveAt: lastActive,
                durationSec: max(0.0, lastActive - startedAt), trackCount: 1 + children.count,
                stepCount: effectiveSteps > 0 ? effectiveSteps : ((hasTx || hasPlayableDB) ? 1 : 0), isLive: isLive
            ))
        }
        return missions
    }

    private func buildAndCacheTimeline(missionId: String, isCurrent: (@Sendable () -> Bool)? = nil) -> ReplayTimeline? {
        let alive = { isCurrent?() ?? true }
        guard alive() else { return nil }
        let records = loadAllConversationRecords(isCurrent: isCurrent)
        let rootRec = records[missionId], prefSurf = rootRec?.appDataDir, rootBrain = locateBrainDir(for: missionId, preferredSurface: prefSurf)
        let rootDBLoc = locateConversationDB(for: missionId, preferredSurface: prefSurf)
        guard alive(), rootRec != nil || rootBrain != nil || rootDBLoc != nil else { return nil }

        let rootTxPath = rootBrain.map { AGYLocator.transcriptPath(brainDir: $0, conversationId: missionId) }
        let rootStat = rootTxPath.flatMap(AppFS.stat), (childrenByParent, battleGroups) = indexRelations(records)
        let swarm = rootBrain.flatMap { inspectSwarmDir(brainDir: $0, conversationId: missionId) }
        let boardPath = rootBrain.map { Self.swarmBoardPath(brainDir: $0, conversationId: missionId) }
        let boardStat = boardPath.flatMap(AppFS.stat), membersStat = rootBrain.flatMap { AppFS.stat(AGYLocator.swarmMembersPath(brainDir: $0, conversationId: missionId)) }
        let (allChildren, wsHint) = discoverChildren(rootId: missionId, rootBrainDir: rootBrain, rootRecord: rootRec, records: records, childrenByParent: childrenByParent, battleGroups: battleGroups, preloadedSwarm: swarm?.members)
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

        let cacheKey = Self.buildCacheKey(
            missionId: missionId, rootStat: rootStat, rootDBStamp: rootDBLoc?.stamp,
            membersStat: membersStat, boardStat: boardStat,
            childStats: selected.map { ($0.child.conversationId, $0.txStat, $0.dbStamp) }
        )
        if let cached = timelineCache.get(cacheKey) { return alive() ? cached : nil }

        let rootJSONLSteps = rootTxPath.flatMap { AppFS.readTailText(at: $0, maxBytes: Self.maxTranscriptBytes) }.map { alive() ? ReplayLogic.parseTranscriptSteps(jsonlText: $0) : [] } ?? []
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
            let jsonlSteps: [ReplayRawStep] = item.txPath.flatMap { AppFS.readTailText(at: $0, maxBytes: Self.maxTranscriptBytes) }.map { alive() ? ReplayLogic.parseTranscriptSteps(jsonlText: $0) : [] } ?? []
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
        guard alive(), !rootSteps.isEmpty || !childInputs.isEmpty || !boardEvents.isEmpty else { return nil }

        let wsPath = !(rootRec?.workspacePath.isEmpty ?? true) ? rootRec!.workspacePath : wsHint
        let prompt = rootTxPath.flatMap { Self.peekTranscript(at: $0, needHints: false).prompt }
        let bid = rootRec?.battleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let meta = ReplayMissionMeta(
            conversationId: missionId,
            title: resolveTitle(id: missionId, dbTitle: rootRec?.title ?? "", dbPreview: rootRec?.preview ?? "", swarmTitle: swarm?.title, prompt: prompt),
            workspaceLabel: wsPath.isEmpty ? "" : SessionLogic.basename(wsPath), battleId: (bid?.isEmpty == false) ? bid : nil, hasSwarmDir: swarm != nil
        )
        let timeline = ReplayLogic.buildTimeline(
            meta: meta, rootSteps: rootSteps, children: childInputs, boardEvents: boardEvents,
            rootSQLiteData: rootSQLiteData, childSQLiteData: childSQLiteData
        )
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
        AITitleReader.resolveTitle(
            annotation: AITitleReader.annotationTitle(sessionId: id, home: homeDir, envDataDir: envDataDir),
            dbTitle: TranscriptParse.cleaned(dbTitle), swarmTitle: TranscriptParse.cleaned(swarmTitle),
            fallbacks: [TranscriptParse.cleaned(prompt), TranscriptParse.cleaned(dbPreview)]
        ) ?? "Session \(id.prefix(8))"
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

    private static func buildCacheKey(
        missionId: String, rootStat: AppFS.Stat?, rootDBStamp: AppFS.DBWalStamp?,
        membersStat: AppFS.Stat?, boardStat: AppFS.Stat?,
        childStats: [(String, AppFS.Stat?, AppFS.DBWalStamp?)]
    ) -> String {
        func ms(_ s: Double) -> Int64 { (s * 1000).isFinite ? Int64(min(max(s * 1000, -Double(Int64.max / 2)), Double(Int64.max / 2))) : 0 }
        var parts = [missionId]
        for (p, st) in [("r", rootStat), ("m", membersStat), ("b", boardStat)] where st != nil { parts.append("\(p):\(ms(st!.mtime)):\(st!.size)") }
        if let db = rootDBStamp { parts.append("rd:\(ms(db.dbMtime)):\(db.dbSize):\(ms(db.walMtime)):\(db.walSize)") }
        for (cid, st, db) in childStats {
            if let st { parts.append("\(cid):\(ms(st.mtime)):\(st.size)") }
            if let db { parts.append("\(cid)d:\(ms(db.dbMtime)):\(db.dbSize):\(ms(db.walMtime)):\(db.walSize)") }
        }
        return parts.joined(separator: "|")
    }
}
