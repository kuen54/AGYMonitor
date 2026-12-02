import Foundation

// Universal Session Black Box Replay: models, parsers, topology classifier,
// timeline builder, 5-topology radar layout, playhead evaluator, store & playback machines.
public enum SessionTopologyKind: String, Codable, CaseIterable, Equatable, Sendable {
    case swarm, dynamicWorkflow, subagentTree, battle, solo
    public var badgeCode: String {
        switch self {
        case .swarm: "SWARM"
        case .dynamicWorkflow: "WORKFLOW"
        case .subagentTree: "SUBAGENT"
        case .battle: "BATTLE"
        case .solo: "SOLO"
        }
    }
}
public enum ReplayTrackKind: String, Codable, Equatable, Sendable { case root, swarmWorker, workflowStage, subagent, battleBranch }
public enum ReplaySegmentKind: String, Codable, Equatable, Sendable { case work, humanWait, retryLoop, verify }
public enum ReplayBeamKind: String, Codable, Equatable, Sendable { case boardPost, spawn, subagentMessage, workflowStage }
public enum ReplayTrackLiveState: String, Equatable, Sendable { case idle, working, waiting, retrying, verify, done }
public enum ReplayKeyEventKind: String, Equatable, Sendable { case retryStart, workerSpawn, workflowWave, beamBurst }

public struct ReplaySegment: Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: ReplaySegmentKind
    public let startSec, endSec: Double
    public let stepCount, errorCount: Int
    public let estimatedCostUSD: Double
    public let label: String?
    public var durationSec: Double { max(0, endSec - startSec) }
    public init(id: String, kind: ReplaySegmentKind, startSec: Double, endSec: Double, stepCount: Int, errorCount: Int = 0, estimatedCostUSD: Double = 0, label: String? = nil) {
        (self.id, self.kind, self.startSec, self.endSec, self.stepCount, self.errorCount, self.estimatedCostUSD, self.label) =
            (id, kind, startSec, endSec, stepCount, errorCount, estimatedCostUSD, label)
    }
}

public struct ReplayBeamEvent: Equatable, Identifiable, Sendable {
    public let id: String
    public let timestampSec: Double
    public let fromTrackId, toTrackId: String
    public let kind: ReplayBeamKind
    public let summary: String
    public init(id: String, timestampSec: Double, fromTrackId: String, toTrackId: String, kind: ReplayBeamKind, summary: String) {
        (self.id, self.timestampSec, self.fromTrackId, self.toTrackId, self.kind, self.summary) = (id, timestampSec, fromTrackId, toTrackId, kind, summary)
    }
}

public struct ReplayTrack: Equatable, Identifiable, Sendable {
    public let id, name, roleLabel: String
    public let kind: ReplayTrackKind
    public let parentTrackId: String?
    public let depth: Int
    public let modelClass: ModelClass
    public let segments: [ReplaySegment]
    public let totalTokens, outputTokens: Int
    public let estimatedCostUSD: Double
    public let retryCount: Int
    public let retryWasteUSD: Double
    public init(
        id: String, name: String, roleLabel: String, kind: ReplayTrackKind, parentTrackId: String?, depth: Int,
        modelClass: ModelClass, segments: [ReplaySegment], totalTokens: Int, outputTokens: Int,
        estimatedCostUSD: Double, retryCount: Int, retryWasteUSD: Double
    ) {
        (self.id, self.name, self.roleLabel, self.kind, self.parentTrackId, self.depth, self.modelClass) = (id, name, roleLabel, kind, parentTrackId, depth, modelClass)
        (self.segments, self.totalTokens, self.outputTokens, self.estimatedCostUSD, self.retryCount, self.retryWasteUSD) = (segments, totalTokens, outputTokens, estimatedCostUSD, retryCount, retryWasteUSD)
    }
}

public struct ReplayMissionSummary: Equatable, Identifiable, Sendable {
    public let id, title, workspaceLabel: String
    public let topology: SessionTopologyKind
    public let startedAt, lastActiveAt, durationSec: Double
    public let trackCount, stepCount: Int
    public let isLive: Bool
    public init(id: String, title: String, workspaceLabel: String, topology: SessionTopologyKind, startedAt: Double, lastActiveAt: Double, durationSec: Double, trackCount: Int, stepCount: Int, isLive: Bool) {
        (self.id, self.title, self.workspaceLabel, self.topology, self.startedAt, self.lastActiveAt, self.durationSec, self.trackCount, self.stepCount, self.isLive) =
            (id, title, workspaceLabel, topology, startedAt, lastActiveAt, durationSec, trackCount, stepCount, isLive)
    }
}

public struct ReplayTimeline: Equatable, Identifiable, Sendable {
    public let id, title, workspaceLabel: String
    public let topology: SessionTopologyKind
    public let dateLabel: String
    public let totalDurationSec: Double
    public let tracks: [ReplayTrack]
    public let beams: [ReplayBeamEvent]
    public let totalCostUSD: Double
    public let totalTokens: Int
    public let retryWasteUSD: Double
    public let retryWastePercent: Int
    public let humanWaitSec: Double
    public let humanWaitPercent, totalRetryLoops: Int
    public init(
        id: String, title: String, workspaceLabel: String, topology: SessionTopologyKind, dateLabel: String,
        totalDurationSec: Double, tracks: [ReplayTrack], beams: [ReplayBeamEvent], totalCostUSD: Double,
        totalTokens: Int, retryWasteUSD: Double, retryWastePercent: Int, humanWaitSec: Double, humanWaitPercent: Int, totalRetryLoops: Int
    ) {
        (self.id, self.title, self.workspaceLabel, self.topology, self.dateLabel, self.totalDurationSec, self.tracks, self.beams) =
            (id, title, workspaceLabel, topology, dateLabel, totalDurationSec, tracks, beams)
        (self.totalCostUSD, self.totalTokens, self.retryWasteUSD, self.retryWastePercent, self.humanWaitSec, self.humanWaitPercent, self.totalRetryLoops) =
            (totalCostUSD, totalTokens, retryWasteUSD, retryWastePercent, humanWaitSec, humanWaitPercent, totalRetryLoops)
    }
}

public struct ReplayRadarNode: Equatable, Identifiable, Sendable {
    public let id, name: String
    public let kind: ReplayTrackKind
    public let depth: Int
    public let normX, normY: Double
    public let parentId: String?
    public let estimatedCostUSD: Double
    public let modelClass: ModelClass
    public init(id: String, name: String, kind: ReplayTrackKind, depth: Int, normX: Double, normY: Double, parentId: String?, estimatedCostUSD: Double, modelClass: ModelClass) {
        (self.id, self.name, self.kind, self.depth, self.normX, self.normY, self.parentId, self.estimatedCostUSD, self.modelClass) =
            (id, name, kind, depth, normX, normY, parentId, estimatedCostUSD, modelClass)
    }
}

public struct ReplayActiveBeam: Equatable, Identifiable, Sendable {
    public let id, fromTrackId, toTrackId: String
    public let kind: ReplayBeamKind
    public let progress: Double
    public let summary: String
    public init(id: String, fromTrackId: String, toTrackId: String, kind: ReplayBeamKind, progress: Double, summary: String) {
        (self.id, self.fromTrackId, self.toTrackId, self.kind, self.progress, self.summary) = (id, fromTrackId, toTrackId, kind, progress, summary)
    }
}

public struct ReplayFaultCallout: Equatable, Sendable {
    public let trackId, trackName: String
    public let retryCount: Int
    public let wasteUSD: Double
    public init(trackId: String, trackName: String, retryCount: Int, wasteUSD: Double) {
        (self.trackId, self.trackName, self.retryCount, self.wasteUSD) = (trackId, trackName, retryCount, wasteUSD)
    }
}

public struct ReplayPlayheadSnapshot: Equatable, Sendable {
    public let progress, currentSec: Double
    public let trackStates: [String: ReplayTrackLiveState]
    public let activeBeams: [ReplayActiveBeam]
    public let activeFault: ReplayFaultCallout?
    public let sweepAngleDeg: Double
    public init(progress: Double, currentSec: Double, trackStates: [String: ReplayTrackLiveState], activeBeams: [ReplayActiveBeam], activeFault: ReplayFaultCallout?, sweepAngleDeg: Double) {
        (self.progress, self.currentSec, self.trackStates, self.activeBeams, self.activeFault, self.sweepAngleDeg) =
            (progress, currentSec, trackStates, activeBeams, activeFault, sweepAngleDeg)
    }
}

public struct ReplayKeyEvent: Equatable, Identifiable, Sendable {
    public let id: String
    public let progress, timestampSec: Double
    public let kind: ReplayKeyEventKind
    public let trackId, label: String
    public init(id: String, progress: Double, timestampSec: Double, kind: ReplayKeyEventKind, trackId: String, label: String) {
        (self.id, self.progress, self.timestampSec, self.kind, self.trackId, self.label) = (id, progress, timestampSec, kind, trackId, label)
    }
}

public struct ReplayRawStep: Equatable, Sendable {
    public let stepIndex: Int
    public let timestamp: Double
    public let type, status: String
    public let model: String?
    public let inputTokens, cacheReadTokens, cacheWriteTokens, outputTokens: Int
    public let toolNames, workflowDescriptions, subagentTargets: [String]
    public init(
        stepIndex: Int, timestamp: Double, type: String, status: String, model: String? = nil,
        inputTokens: Int = 0, cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0, outputTokens: Int = 0,
        toolNames: [String] = [], workflowDescriptions: [String] = [], subagentTargets: [String] = []
    ) {
        (self.stepIndex, self.timestamp, self.type, self.status, self.model) = (stepIndex, timestamp, type, status, model)
        (self.inputTokens, self.cacheReadTokens, self.cacheWriteTokens, self.outputTokens, self.toolNames, self.workflowDescriptions, self.subagentTargets) =
            (inputTokens, cacheReadTokens, cacheWriteTokens, outputTokens, toolNames, workflowDescriptions, subagentTargets)
    }
}

public struct ReplayChildInput: Equatable, Sendable {
    public let conversationId, name, roleLabel: String
    public let kind: ReplayTrackKind
    public let parentId: String
    public let depth: Int
    public let steps: [ReplayRawStep]
    public init(conversationId: String, name: String, roleLabel: String, kind: ReplayTrackKind, parentId: String, depth: Int, steps: [ReplayRawStep]) {
        (self.conversationId, self.name, self.roleLabel, self.kind, self.parentId, self.depth, self.steps) = (conversationId, name, roleLabel, kind, parentId, depth, steps)
    }
}

public struct ReplayBoardInput: Equatable, Sendable {
    public let seq: Int
    public let agent, text: String
    public let timestamp: Double
    public init(seq: Int, agent: String, text: String, timestamp: Double) { (self.seq, self.agent, self.text, self.timestamp) = (seq, agent, text, timestamp) }
}

public struct ReplayMissionMeta: Equatable, Sendable {
    public let conversationId, title, workspaceLabel: String
    public let battleId: String?
    public let hasSwarmDir: Bool
    public init(conversationId: String, title: String, workspaceLabel: String, battleId: String? = nil, hasSwarmDir: Bool = false) {
        (self.conversationId, self.title, self.workspaceLabel, self.battleId, self.hasSwarmDir) = (conversationId, title, workspaceLabel, battleId, hasSwarmDir)
    }
}

public enum ReplayLogic {
    private static let idleCompressionThresholdSec = 1800.0
    private static let compressedIdleBreakSec = 60.0
    private static let humanWaitMinSec = 60.0
    private static let humanWaitMaxSec = 1800.0
    private static let retryClusterGapSec = 180.0
    private static let trackBurstSplitGapSec = 180.0
    private static let minVisualSegmentSec = 2.0
    private static let radarMinCoord = 0.14
    private static let radarMaxCoord = 0.86
    public static let targetBasePlaybackSec = 20.0

    private static func forEachJSONLLine(_ text: String, _ body: ([String: Any]) -> Void) {
        guard !text.isEmpty else { return }
        for raw in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: true) {
            var (s, e) = (raw.startIndex, raw.endIndex)
            while s < e && raw[s] <= 0x20 { s = raw.index(after: s) }
            while e > s && raw[raw.index(before: e)] <= 0x20 { e = raw.index(before: e) }
            if s < e, raw[s] == 0x7B, let obj = CoreKit.jsonDict(Data(raw[s..<e])) { body(obj) }
        }
    }

    public static func parseTranscriptSteps(jsonlText: String) -> [ReplayRawStep] {
        var (steps, fallbackIdx) = ([ReplayRawStep](), 0)
        forEachJSONLLine(jsonlText) { obj in
            guard let ts = AppDate.parseISO8601(CoreKit.str(obj, "created_at", "timestamp"))?.timeIntervalSince1970, ts > 0 else { return }
            let stepIndex = (obj["step_index"] as? Int) ?? fallbackIdx
            fallbackIdx += 1
            var (tools, wfDescs, subTargets) = ([String](), [String](), [String]())
            for call in (obj["tool_calls"] as? [[String: Any]]) ?? [] {
                guard let raw = CoreKit.str(call, "name", "tool_name") else { continue }
                let trimmed = CoreKit.trim(raw)
                let name = trimmed.hasPrefix("default_api:") ? String(trimmed.dropFirst(12)) : trimmed
                guard !name.isEmpty else { continue }
                tools.append(name)
                let args = CoreKit.dict(call, "arguments", "args") ?? CoreKit.str(call, "arguments", "args").flatMap(CoreKit.jsonDict)
                if name == "run_workflow", let d = CoreKit.nonEmptyStr(args, "Description", "description", "ScriptPath", "script_path") { wfDescs.append(d) }
                else if (name == "invoke_subagent" || name == "define_subagent" || name == "send_message"),
                        let t = CoreKit.nonEmptyStr(args, "Role", "role", "TypeName", "type_name", "Name", "name", "AgentName", "agent_name", "Recipient", "recipient", "Target", "target", "ConversationId", "conversation_id") {
                    subTargets.append(t)
                }
            }
            steps.append(ReplayRawStep(
                stepIndex: stepIndex, timestamp: ts,
                type: CoreKit.nonEmpty(obj["type"] as? String)?.uppercased() ?? "UNKNOWN",
                status: CoreKit.nonEmpty(obj["status"] as? String)?.uppercased() ?? "UNKNOWN",
                model: CoreKit.nonEmpty(obj["model"] as? String),
                inputTokens: max(0, obj["input_tokens"] as? Int ?? 0),
                cacheReadTokens: max(0, (obj["cache_read_tokens"] as? Int) ?? (obj["cache_read"] as? Int) ?? 0),
                cacheWriteTokens: max(0, (obj["cache_write_tokens"] as? Int) ?? (obj["cache_write"] as? Int) ?? 0),
                outputTokens: max(0, obj["output_tokens"] as? Int ?? 0),
                toolNames: tools, workflowDescriptions: wfDescs, subagentTargets: subTargets
            ))
        }
        return sortSteps(steps)
    }

    public static func parseSwarmBoard(jsonlText: String) -> [ReplayBoardInput] {
        var events: [ReplayBoardInput] = []
        forEachJSONLLine(jsonlText) { obj in
            guard let agent = CoreKit.nonEmpty(obj["agent"] as? String) else { return }
            let ts: Double? = CoreKit.str(obj, "time", "timestamp").flatMap { (AppDate.parseISO8601($0) ?? parseLocalBoardTimestamp($0))?.timeIntervalSince1970 }
                ?? (obj["timestamp"] as? Double).flatMap { $0 > 0 ? $0 : nil }
            guard let ts, ts > 0 else { return }
            events.append(ReplayBoardInput(seq: (obj["seq"] as? Int) ?? (events.count + 1), agent: agent, text: (obj["text"] as? String) ?? "", timestamp: ts))
        }
        return events.sorted { $0.timestamp != $1.timestamp ? $0.timestamp < $1.timestamp : $0.seq < $1.seq }
    }

    private static func parseLocalBoardTimestamp(_ raw: String) -> Date? {
        let s = CoreKit.trim(raw)
        guard !AppDate.isSentinelTimestamp(s) else { return nil }
        let b = Array(s.utf8)
        guard b.count >= 19, b[4] == 45, b[7] == 45, (b[10] == 32 || b[10] == 84 || b[10] == 116), b[13] == 58, b[16] == 58 else { return nil }
        func num(_ i: Int, _ len: Int) -> Int? {
            var v = 0
            for k in i..<(i + len) {
                guard b[k] >= 48 && b[k] <= 57 else { return nil }
                v = v * 10 + Int(b[k] - 48)
            }
            return v
        }
        guard let yr = num(0, 4), yr >= 2, let mo = num(5, 2), (1...12).contains(mo),
              let dy = num(8, 2), (1...31).contains(dy), let hr = num(11, 2), (0...23).contains(hr),
              let mn = num(14, 2), (0...59).contains(mn), let sc = num(17, 2), (0...59).contains(sc) else { return nil }
        var (frac, i) = (0.0, 19)
        if i < b.count {
            guard b[i] == 46 || b[i] == 44 else { return nil }
            i += 1
            let start = i
            var (nanos, digits): (Int64, Int) = (0, 0)
            while i < b.count, b[i] >= 48 && b[i] <= 57 {
                if digits < 9 {
                    nanos = nanos * 10 + Int64(b[i] - 48)
                    digits += 1
                }
                i += 1
            }
            guard i > start, i == b.count else { return nil }
            while digits < 9 {
                nanos *= 10
                digits += 1
            }
            frac = Double(nanos) / 1_000_000_000.0
        }
        guard let base = AppDate.gregorian.date(from: DateComponents(year: yr, month: mo, day: dy, hour: hr, minute: mn, second: sc)) else { return nil }
        let chk = AppDate.gregorian.dateComponents([.year, .month, .day], from: base)
        return (chk.year == yr && chk.month == mo && chk.day == dy) ? base.addingTimeInterval(frac) : nil
    }

    public static func estimateStepCostUSD(modelClass: ModelClass, inputTokens: Int, cacheReadTokens: Int, cacheWriteTokens: Int, outputTokens: Int) -> Double {
        let r: (Double, Double, Double, Double) = switch modelClass {
        case .carbon, .argon: (4.00, 0.20, 5.00, 20.00)
        case .neon:           (3.00, 0.15, 3.75, 15.00)
        case .hydrogen:       (1.50, 0.075, 1.875, 7.50)
        case .flash:          (1.50, 0.15, 1.875, 7.50)
        case .claude:         (3.00, 0.30, 3.75, 15.00)
        case .other:          (0.15, 0.0375, 0.1875, 0.60)
        }
        return (Double(max(0, inputTokens)) * r.0 + Double(max(0, cacheReadTokens)) * r.1
            + Double(max(0, cacheWriteTokens)) * r.2 + Double(max(0, outputTokens)) * r.3) / 1_000_000.0
    }

    public static func classifyTopology(meta: ReplayMissionMeta, rootSteps: [ReplayRawStep], children: [ReplayChildInput], boardEvents: [ReplayBoardInput]) -> SessionTopologyKind {
        if CoreKit.nonEmpty(meta.battleId) != nil || children.contains(where: { $0.kind == .battleBranch }) { return .battle }
        if meta.hasSwarmDir || !boardEvents.isEmpty || children.contains(where: { $0.kind == .swarmWorker }) { return .swarm }
        if rootSteps.contains(where: { $0.toolNames.contains("run_workflow") }) || children.contains(where: { $0.kind == .workflowStage }) { return .dynamicWorkflow }
        if !children.isEmpty || rootSteps.contains(where: { $0.toolNames.contains("invoke_subagent") || $0.toolNames.contains("define_subagent") }) { return .subagentTree }
        return .solo
    }

    private struct TimeWarp {
        let anchors: [(raw: Double, warped: Double)]
        init(rawTimestamps: [Double]) {
            let unique = Array(Set(rawTimestamps.filter { $0.isFinite && $0 > 0 })).sorted()
            guard let first = unique.first else {
                anchors = []
                return
            }
            var (table, cur) = ([(first, 0.0)], 0.0)
            table.reserveCapacity(unique.count)
            for i in 1..<unique.count {
                let gap = unique[i] - unique[i - 1]
                cur += gap > ReplayLogic.idleCompressionThresholdSec ? ReplayLogic.compressedIdleBreakSec : gap
                table.append((unique[i], cur))
            }
            anchors = table
        }
        func map(_ raw: Double) -> Double {
            guard !anchors.isEmpty else { return 0 }
            if raw <= anchors[0].raw { return anchors[0].warped }
            let last = anchors[anchors.count - 1]
            if raw >= last.raw {
                let extra = raw - last.raw
                return last.warped + (extra > ReplayLogic.idleCompressionThresholdSec ? ReplayLogic.compressedIdleBreakSec : extra)
            }
            var (lo, hi) = (0, anchors.count - 1)
            while lo + 1 < hi {
                let mid = (lo + hi) >> 1
                if anchors[mid].raw <= raw { lo = mid } else { hi = mid }
            }
            let (a, b) = (anchors[lo], anchors[hi])
            if raw == a.raw { return a.warped }
            if raw == b.raw { return b.warped }
            let span = b.raw - a.raw
            return span > 0 ? a.warped + ((raw - a.raw) / span) * (b.warped - a.warped) : a.warped
        }
    }

    public static func buildTimeline(meta: ReplayMissionMeta, rootSteps: [ReplayRawStep], children: [ReplayChildInput], boardEvents: [ReplayBoardInput]) -> ReplayTimeline {
        let topology = classifyTopology(meta: meta, rootSteps: rootSteps, children: children, boardEvents: boardEvents)
        let sortedRoot = sortSteps(rootSteps)
        let sortedBoard = boardEvents.sorted { $0.timestamp != $1.timestamp ? $0.timestamp < $1.timestamp : $0.seq < $1.seq }
        let preparedChildren = children.map { c -> (child: ReplayChildInput, steps: [ReplayRawStep], firstTs: Double) in
            let s = sortSteps(c.steps)
            return (c, s, s.first?.timestamp ?? .greatestFiniteMagnitude)
        }.sorted { a, b in
            if a.firstTs != b.firstTs { return a.firstTs < b.firstTs }
            if a.child.depth != b.child.depth { return a.child.depth < b.child.depth }
            return a.child.name != b.child.name ? a.child.name < b.child.name : a.child.conversationId < b.child.conversationId
        }

        var allTs: [Double] = []
        allTs.reserveCapacity(sortedRoot.count + sortedBoard.count + preparedChildren.reduce(0) { $0 + $1.steps.count })
        for s in sortedRoot { allTs.append(s.timestamp) }
        for c in preparedChildren { for s in c.steps { allTs.append(s.timestamp) } }
        for b in sortedBoard where b.timestamp > 0 { allTs.append(b.timestamp) }
        guard let minTs = allTs.min() else {
            return ReplayTimeline(
                id: meta.conversationId, title: meta.title, workspaceLabel: meta.workspaceLabel, topology: topology, dateLabel: "",
                totalDurationSec: 0, tracks: [], beams: [], totalCostUSD: 0, totalTokens: 0,
                retryWasteUSD: 0, retryWastePercent: 0, humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0
            )
        }

        let warp = TimeWarp(rawTimestamps: allTs)
        let (rootName, rootRole): (String, String) = switch topology {
        case .swarm: ("coordinator", "Coordinator")
        case .dynamicWorkflow: ("orchestrator", "Orchestrator")
        case .subagentTree: ("root", "Root Agent")
        case .battle: ("arena", "Battle Arena")
        case .solo: ("session", "Solo Agent")
        }
        let rootTrack = buildTrack(id: meta.conversationId, name: rootName, roleLabel: rootRole, kind: .root, parentTrackId: nil, depth: 0, steps: sortedRoot, warp: warp)
        var tracks: [ReplayTrack] = [rootTrack] + preparedChildren.map { item in
            let c = item.child
            return buildTrack(id: c.conversationId, name: c.name, roleLabel: c.roleLabel, kind: c.kind, parentTrackId: c.parentId.isEmpty ? meta.conversationId : c.parentId, depth: max(1, c.depth), steps: item.steps, warp: warp)
        }

        var beams: [ReplayBeamEvent] = []
        if !preparedChildren.contains(where: { $0.child.kind == .workflowStage }) {
            var stageIdx = 0
            for (pos, step) in sortedRoot.enumerated() where step.toolNames.contains("run_workflow") {
                for desc in (step.workflowDescriptions.isEmpty ? ["Stage \(stageIdx + 1)"] : step.workflowDescriptions) {
                    let stageId = "\(meta.conversationId)::wf-\(stageIdx)"
                    let startSec = warp.map(step.timestamp)
                    let endSec = max(startSec + 4.0, warp.map(pos + 1 < sortedRoot.count ? sortedRoot[pos + 1].timestamp : step.timestamp + 15.0))
                    let role = "Workflow Stage \(stageIdx + 1)"
                    let seg = ReplaySegment(id: "\(stageId)::seg-0", kind: isVerifyIdentity(name: desc, roleLabel: role) ? .verify : .work, startSec: startSec, endSec: endSec, stepCount: 1, label: desc)
                    tracks.append(ReplayTrack(
                        id: stageId, name: shortLabel(desc, maxLen: 24), roleLabel: role, kind: .workflowStage,
                        parentTrackId: meta.conversationId, depth: 1, modelClass: step.model.map(ModelClass.classify) ?? rootTrack.modelClass,
                        segments: [seg], totalTokens: 0, outputTokens: 0, estimatedCostUSD: 0, retryCount: 0, retryWasteUSD: 0
                    ))
                    beams.append(ReplayBeamEvent(id: "wf-synth-\(stageIdx)", timestampSec: startSec, fromTrackId: meta.conversationId, toTrackId: stageId, kind: .workflowStage, summary: shortLabel(desc, maxLen: 96)))
                    stageIdx += 1
                }
            }
        }

        var trackById: [String: ReplayTrack] = [:]
        var idByLowerName: [String: String] = [:]
        for t in tracks {
            trackById[t.id] = t
            let low = t.name.lowercased()
            if idByLowerName[low] == nil { idByLowerName[low] = t.id }
        }
        for alias in ["coordinator", "root", "orchestrator"] { idByLowerName[alias] = meta.conversationId }
        let sortedNames = idByLowerName.keys.sorted().map { ($0, idByLowerName[$0]!) }

        var spawnTsByTarget: [String: Double] = [:]
        for item in preparedChildren {
            let c = item.child
            let fromId = trackById[c.parentId] != nil ? c.parentId : meta.conversationId
            guard fromId != c.conversationId else { continue }
            let wTs = warp.map(item.steps.first?.timestamp ?? minTs)
            spawnTsByTarget[c.conversationId] = wTs
            let isWf = c.kind == .workflowStage
            beams.append(ReplayBeamEvent(id: "spawn-\(c.conversationId)", timestampSec: wTs, fromTrackId: fromId, toTrackId: c.conversationId, kind: isWf ? .workflowStage : .spawn, summary: shortLabel(isWf ? "\(c.roleLabel): \(c.name)" : "Spawn \(c.name)", maxLen: 96)))
        }

        func uniqueTargets(_ tokens: [String], excluding fromId: String) -> [String] {
            var seen = Set<String>()
            return tokens.compactMap {
                guard let tid = resolveTrackId($0, byId: trackById, byName: idByLowerName, sortedNames: sortedNames), tid != fromId, seen.insert(tid).inserted else { return nil }
                return tid
            }
        }

        for ev in sortedBoard {
            let wTs = warp.map(ev.timestamp)
            let fromId = resolveTrackId(ev.agent, byId: trackById, byName: idByLowerName, sortedNames: sortedNames) ?? meta.conversationId
            let mentions = extractMentions(from: ev.text)
            var targets = mentions.contains("all") ? tracks.filter { $0.id != fromId }.map(\.id) : uniqueTargets(mentions, excluding: fromId)
            if targets.isEmpty {
                if fromId != meta.conversationId { targets = [meta.conversationId] }
                else if let fb = fallbackActiveTrack(excluding: fromId, atSec: wTs, tracks: tracks) { targets = [fb] }
            }
            let summary = shortLabel(ev.text, maxLen: 120)
            for tid in targets {
                beams.append(ReplayBeamEvent(id: "board-\(ev.seq)-\(tid)", timestampSec: wTs, fromTrackId: fromId, toTrackId: tid, kind: .boardPost, summary: summary))
            }
        }

        var stepBeamIdx = 0
        let allSteps: [(trackId: String, parentId: String?, steps: [ReplayRawStep])] = [(meta.conversationId, nil, sortedRoot)]
            + preparedChildren.map { ($0.child.conversationId, $0.child.parentId.isEmpty ? meta.conversationId : $0.child.parentId, $0.steps) }
        for entry in allSteps {
            for step in entry.steps {
                let (hasSend, hasInvoke) = (step.toolNames.contains("send_message"), step.toolNames.contains("invoke_subagent"))
                guard hasSend || hasInvoke else { continue }
                let wTs = warp.map(step.timestamp)
                var targets = uniqueTargets(step.subagentTargets, excluding: entry.trackId)
                if targets.isEmpty && hasSend {
                    if let p = entry.parentId, trackById[p] != nil, p != entry.trackId { targets = [p] }
                    else if let fb = fallbackActiveTrack(excluding: entry.trackId, atSec: wTs, tracks: tracks) { targets = [fb] }
                }
                for tid in targets {
                    let name = trackById[tid]?.name ?? tid
                    if hasSend {
                        beams.append(ReplayBeamEvent(id: "msg-\(entry.trackId)-\(step.stepIndex)-\(stepBeamIdx)", timestampSec: wTs, fromTrackId: entry.trackId, toTrackId: tid, kind: .subagentMessage, summary: "Message -> \(name)"))
                        stepBeamIdx += 1
                    } else if hasInvoke, spawnTsByTarget[tid].map({ abs($0 - wTs) > 5.0 }) ?? true {
                        beams.append(ReplayBeamEvent(id: "invoke-\(entry.trackId)-\(step.stepIndex)-\(stepBeamIdx)", timestampSec: wTs, fromTrackId: entry.trackId, toTrackId: tid, kind: .spawn, summary: "Invoke \(name)"))
                        stepBeamIdx += 1
                    }
                }
            }
        }

        beams.sort { $0.timestampSec != $1.timestampSec ? $0.timestampSec < $1.timestampSec : $0.id < $1.id }
        let totalDur = max(0, max(tracks.lazy.flatMap(\.segments).map(\.endSec).max() ?? 0, beams.last?.timestampSec ?? 0))
        let totalCost = tracks.reduce(0.0) { $0 + $1.estimatedCostUSD }
        let retryWaste = tracks.reduce(0.0) { $0 + $1.retryWasteUSD }
        let waitSec = mergedIntervalDuration(tracks.flatMap(\.segments).compactMap { ($0.kind == .humanWait && $0.endSec > $0.startSec) ? ($0.startSec, $0.endSec) : nil })

        return ReplayTimeline(
            id: meta.conversationId, title: meta.title, workspaceLabel: meta.workspaceLabel, topology: topology,
            dateLabel: AppDate.dayKey(Date(timeIntervalSince1970: minTs)), totalDurationSec: totalDur, tracks: tracks, beams: beams,
            totalCostUSD: totalCost, totalTokens: tracks.reduce(0) { $0 + $1.totalTokens }, retryWasteUSD: retryWaste,
            retryWastePercent: totalCost > 0 ? min(100, max(0, Int((retryWaste / totalCost * 100.0).rounded()))) : 0,
            humanWaitSec: waitSec, humanWaitPercent: totalDur > 0 ? min(100, max(0, Int((waitSec / totalDur * 100.0).rounded()))) : 0,
            totalRetryLoops: tracks.reduce(0) { acc, t in acc + t.segments.reduce(0) { $0 + ($1.kind == .retryLoop ? 1 : 0) } }
        )
    }

    private static func sortSteps(_ steps: [ReplayRawStep]) -> [ReplayRawStep] {
        steps.filter { $0.timestamp.isFinite && $0.timestamp > 0 }
            .sorted { $0.timestamp != $1.timestamp ? $0.timestamp < $1.timestamp : $0.stepIndex < $1.stepIndex }
    }

    private static func dominantModelClass(for steps: [ReplayRawStep]) -> ModelClass {
        var (tokBy, cntBy) = ([ModelClass: Int](), [ModelClass: Int]())
        for s in steps {
            guard let m = s.model, !m.isEmpty else { continue }
            let mc = ModelClass.classify(m)
            tokBy[mc, default: 0] += max(0, s.inputTokens) + max(0, s.cacheReadTokens) + max(0, s.cacheWriteTokens) + max(0, s.outputTokens)
            cntBy[mc, default: 0] += 1
        }
        guard !cntBy.isEmpty else { return .other }
        var (best, bestTok, bestCnt) = (ModelClass.other, -1, -1)
        for mc in ModelClass.allCases {
            let (t, c) = (tokBy[mc] ?? 0, cntBy[mc] ?? 0)
            if t > bestTok || (t == bestTok && c > bestCnt) { (best, bestTok, bestCnt) = (mc, t, c) }
        }
        return best
    }

    private static func isVerifyIdentity(name: String, roleLabel: String) -> Bool {
        let s = "\(name) \(roleLabel)".lowercased()
        return ["qa", "verify", "verifier", "test", "audit", "review"].contains(where: s.contains)
    }
    private static func isErrorStep(_ s: ReplayRawStep) -> Bool {
        let (st, tp) = (s.status.uppercased(), s.type.uppercased())
        return st == "ERROR" || tp == "ERROR_MESSAGE" || tp == "ERROR"
    }

    private static func buildTrack(id: String, name: String, roleLabel: String, kind: ReplayTrackKind, parentTrackId: String?, depth: Int, steps: [ReplayRawStep], warp: TimeWarp) -> ReplayTrack {
        let modelClass = dominantModelClass(for: steps)
        let isVerify = isVerifyIdentity(name: name, roleLabel: roleLabel)
        let baseKind: ReplaySegmentKind = isVerify ? .verify : .work
        var (totalTok, outTok, totalCost, stepCosts, errIdx) = (0, 0, 0.0, [Double](), [Int]())
        stepCosts.reserveCapacity(steps.count)
        for (idx, s) in steps.enumerated() {
            let (inp, cr, cw, out) = (max(0, s.inputTokens), max(0, s.cacheReadTokens), max(0, s.cacheWriteTokens), max(0, s.outputTokens))
            (totalTok, outTok) = (totalTok + inp + cr + cw + out, outTok + out)
            let cost = estimateStepCostUSD(modelClass: s.model.map(ModelClass.classify) ?? modelClass, inputTokens: inp, cacheReadTokens: cr, cacheWriteTokens: cw, outputTokens: out)
            stepCosts.append(cost)
            totalCost += cost
            if isErrorStep(s) { errIdx.append(idx) }
        }

        var retryRanges: [(start: Int, end: Int, errors: Int)] = []
        if !errIdx.isEmpty {
            var (cs, ce, cc) = (errIdx[0], errIdx[0], 1)
            for k in 1..<errIdx.count {
                if steps[errIdx[k]].timestamp - steps[errIdx[k - 1]].timestamp <= retryClusterGapSec { (ce, cc) = (errIdx[k], cc + 1) }
                else {
                    if cc >= 2 { retryRanges.append((cs, ce, cc)) }
                    (cs, ce, cc) = (errIdx[k], errIdx[k], 1)
                }
            }
            if cc >= 2 { retryRanges.append((cs, ce, cc)) }
        }
        var retryAt = Array<Int?>(repeating: nil, count: steps.count)
        for (ci, r) in retryRanges.enumerated() { for idx in r.start...r.end { retryAt[idx] = ci } }

        typealias Draft = (kind: ReplaySegmentKind, startSec: Double, endSec: Double, stepCount: Int, errorCount: Int, cost: Double, label: String?)
        var (drafts, openWork, i) = ([Draft](), Draft?.none, 0)
        func flush() {
            if let w = openWork {
                drafts.append(w)
                openWork = nil
            }
        }
        while i < steps.count {
            if i > 0 {
                let (prev, curr) = (steps[i - 1], steps[i])
                let gap = curr.timestamp - prev.timestamp
                if curr.type.uppercased() == "USER_INPUT" && prev.type.uppercased() != "USER_INPUT" && gap >= humanWaitMinSec && gap <= humanWaitMaxSec {
                    flush()
                    let (ws, we) = (warp.map(prev.timestamp), warp.map(curr.timestamp))
                    if we > ws { drafts.append((.humanWait, ws, we, 0, 0, 0, "Human Wait")) }
                } else if gap > trackBurstSplitGapSec { flush() }
            }
            if let ci = retryAt[i] {
                flush()
                let r = retryRanges[ci]
                drafts.append((.retryLoop, warp.map(steps[r.start].timestamp), warp.map(steps[r.end].timestamp), r.end - r.start + 1, r.errors, (r.start...r.end).reduce(0.0) { $0 + stepCosts[$1] }, "\(r.errors)x retry loop"))
                i = r.end + 1
            } else {
                let (sec, err) = (warp.map(steps[i].timestamp), isErrorStep(steps[i]) ? 1 : 0)
                if var w = openWork {
                    (w.endSec, w.stepCount, w.errorCount, w.cost) = (max(w.endSec, sec), w.stepCount + 1, w.errorCount + err, w.cost + stepCosts[i])
                    openWork = w
                } else {
                    openWork = (baseKind, sec, sec, 1, err, stepCosts[i], isVerify ? "Verify" : nil)
                }
                i += 1
            }
        }
        flush()

        var (retryCount, retryWaste) = (0, 0.0)
        let segments: [ReplaySegment] = drafts.indices.map { idx in
            let d = drafts[idx]
            var end = d.endSec
            if d.kind != .humanWait && end - d.startSec < minVisualSegmentSec {
                let desired = d.startSec + minVisualSegmentSec
                end = idx + 1 < drafts.count ? max(end, min(desired, drafts[idx + 1].startSec)) : desired
            }
            if d.kind == .retryLoop { (retryCount, retryWaste) = (retryCount + d.errorCount, retryWaste + d.cost) }
            return ReplaySegment(id: "\(id)::seg-\(idx)", kind: d.kind, startSec: d.startSec, endSec: end, stepCount: d.stepCount, errorCount: d.errorCount, estimatedCostUSD: d.cost, label: d.label)
        }
        return ReplayTrack(
            id: id, name: name, roleLabel: roleLabel, kind: kind, parentTrackId: parentTrackId, depth: depth,
            modelClass: modelClass, segments: segments, totalTokens: totalTok, outputTokens: outTok,
            estimatedCostUSD: totalCost, retryCount: retryCount, retryWasteUSD: retryWaste
        )
    }

    private static func resolveTrackId(_ token: String, byId: [String: ReplayTrack], byName: [String: String], sortedNames: [(name: String, id: String)]) -> String? {
        guard let trimmed = CoreKit.nonEmpty(token) else { return nil }
        if byId[trimmed] != nil { return trimmed }
        let low = trimmed.lowercased()
        return byName[low] ?? sortedNames.first { $0.name.hasPrefix(low) || low.hasPrefix($0.name) }?.id
    }

    private static func extractMentions(from text: String) -> [String] {
        func isChar(_ b: UInt8) -> Bool { (b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57) || b == 45 || b == 95 }
        let b = Array(text.utf8)
        var (res, i) = ([String](), 0)
        while i < b.count {
            if b[i] == 64 && (i == 0 || !isChar(b[i - 1])) {
                var j = i + 1
                while j < b.count && isChar(b[j]) { j += 1 }
                if j > i + 1, let tok = String(bytes: b[(i + 1)..<j], encoding: .utf8) { res.append(tok.lowercased()) }
                i = j
            } else { i += 1 }
        }
        return res
    }

    private static func fallbackActiveTrack(excluding senderId: String, atSec sec: Double, tracks: [ReplayTrack]) -> String? {
        let cands = tracks.filter { $0.id != senderId }
        return cands.first { $0.segments.contains { sec >= $0.startSec && sec <= $0.endSec } }?.id ?? cands.first?.id
    }
    private static func shortLabel(_ raw: String, maxLen: Int) -> String {
        let s = raw.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return s.count <= maxLen ? s : String(s.prefix(max(1, maxLen - 1))) + "…"
    }
    private static func mergedIntervalDuration(_ intervals: [(Double, Double)]) -> Double {
        let valid = intervals.filter { $0.1 > $0.0 }.sorted { $0.0 < $1.0 }
        guard let first = valid.first else { return 0 }
        var (total, s, e) = (0.0, first.0, first.1)
        for iv in valid.dropFirst() {
            if iv.0 <= e { e = max(e, iv.1) }
            else {
                total += e - s
                (s, e) = iv
            }
        }
        return total + (e - s)
    }

    public static func radarLayout(timeline: ReplayTimeline) -> [ReplayRadarNode] {
        let tracks = timeline.tracks
        guard !tracks.isEmpty else { return [] }
        let coords: [String: (x: Double, y: Double)] = switch timeline.topology {
        case .solo: layoutRadial(tracks: tracks, pickRoot: false)
        case .swarm: layoutRadial(tracks: tracks, pickRoot: true)
        case .dynamicWorkflow: layoutDynamicWorkflow(tracks: tracks)
        case .subagentTree: layoutSubagentTree(tracks: tracks)
        case .battle: layoutBattle(tracks: tracks)
        }
        return tracks.map { t in
            let pt = coords[t.id] ?? (0.5, 0.5)
            return ReplayRadarNode(id: t.id, name: t.name, kind: t.kind, depth: t.depth, normX: clampRadar(pt.x), normY: clampRadar(pt.y), parentId: t.parentTrackId, estimatedCostUSD: t.estimatedCostUSD, modelClass: t.modelClass)
        }
    }

    private static func clampRadar(_ v: Double) -> Double { min(radarMaxCoord, max(radarMinCoord, v)) }
    private static func distribute(_ idx: Int, of count: Int, from lo: Double, span: Double, single: Double = 0.50) -> Double {
        count <= 1 ? single : lo + (Double(idx) / Double(count - 1)) * span
    }

    private static func layoutRadial(tracks: [ReplayTrack], pickRoot: Bool) -> [String: (x: Double, y: Double)] {
        let root = pickRoot ? (tracks.first { $0.kind == .root } ?? tracks[0]) : tracks[0]
        var out: [String: (Double, Double)] = [root.id: (0.50, 0.50)]
        let others = tracks.filter { $0.id != root.id }
        func placeRing(_ slice: ArraySlice<ReplayTrack>, radius: Double, phase: Double) {
            let count = slice.count
            guard count > 0 else { return }
            for (i, t) in slice.enumerated() {
                let a = -Double.pi * 0.5 + (Double(i) + phase) * (2.0 * Double.pi / Double(count))
                out[t.id] = (0.50 + radius * cos(a), 0.50 + radius * sin(a))
            }
        }
        if others.count <= 8 {
            placeRing(others[...], radius: 0.32, phase: 0)
        } else {
            let inner = min(6, others.count / 2)
            placeRing(others[..<inner], radius: 0.21, phase: 0)
            placeRing(others[inner...], radius: 0.35, phase: 0.5)
        }
        return out
    }

    private static func layoutDynamicWorkflow(tracks: [ReplayTrack]) -> [String: (x: Double, y: Double)] {
        let root = tracks.first { $0.kind == .root } ?? tracks[0]
        let pairs: [(ReplayTrack, Double)] = tracks.filter { $0.id != root.id }.map { ($0, $0.segments.map(\.startSec).min() ?? 0) }
        let stages = pairs.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.id < $1.0.id }
        guard !stages.isEmpty else { return [root.id: (0.50, 0.50)] }
        var (out, waves, anchor) = ([root.id: (0.18, 0.50)], [[ReplayTrack]](), -Double.greatestFiniteMagnitude)
        for (stage, start) in stages {
            if waves.isEmpty || (start - anchor) > 10.0 {
                waves.append([stage])
                anchor = start
            } else { waves[waves.count - 1].append(stage) }
        }
        for (wi, wave) in waves.enumerated() {
            let colX = distribute(wi, of: waves.count, from: 0.36, span: 0.48, single: 0.72)
            for (ri, stage) in wave.enumerated() {
                let stagger = wave.count > 6 ? (ri % 2 == 0 ? -0.025 : 0.025) : 0
                out[stage.id] = (clampRadar(colX + stagger), clampRadar(distribute(ri, of: wave.count, from: 0.18, span: 0.64)))
            }
        }
        return out
    }

    private static func layoutSubagentTree(tracks: [ReplayTrack]) -> [String: (x: Double, y: Double)] {
        var byDepth: [Int: [ReplayTrack]] = [:]
        for t in tracks { byDepth[max(0, t.depth), default: []].append(t) }
        let depths = byDepth.keys.sorted()
        var out: [String: (Double, Double)] = [:]
        for (li, depth) in depths.enumerated() {
            let baseY = distribute(li, of: depths.count, from: 0.16, span: 0.68)
            let level = (byDepth[depth] ?? []).sorted { a, b in
                let (pa, pb) = (a.parentTrackId.flatMap { out[$0]?.0 } ?? 0.50, b.parentTrackId.flatMap { out[$0]?.0 } ?? 0.50)
                return pa != pb ? pa < pb : a.id < b.id
            }
            for (i, t) in level.enumerated() {
                let stagger = level.count > 6 ? (i % 2 == 0 ? -0.025 : 0.025) : 0
                out[t.id] = (clampRadar(distribute(i, of: level.count, from: 0.16, span: 0.68)), clampRadar(baseY + stagger))
            }
        }
        return out
    }

    private static func layoutBattle(tracks: [ReplayTrack]) -> [String: (x: Double, y: Double)] {
        let root = tracks.first { $0.kind == .root } ?? tracks[0]
        let branches = tracks.filter { $0.id != root.id }
        guard !branches.isEmpty else { return [root.id: (0.50, 0.50)] }
        var out: [String: (Double, Double)] = [root.id: (0.50, 0.18)]
        let n = branches.count
        if n == 1 { out[branches[0].id] = (0.50, 0.68) }
        else if n == 2 { (out[branches[0].id], out[branches[1].id]) = ((0.24, 0.66), (0.76, 0.66)) }
        else if n <= 6 {
            for (i, b) in branches.enumerated() {
                let t = Double(i) / Double(n - 1)
                out[b.id] = (clampRadar(0.16 + t * 0.68), clampRadar(0.60 + sin(t * .pi) * 0.12))
            }
        } else {
            let (top, bot) = ((n + 1) / 2, n - (n + 1) / 2)
            for i in 0..<top { out[branches[i].id] = (clampRadar(distribute(i, of: top, from: 0.16, span: 0.68)), 0.52) }
            for j in 0..<bot { out[branches[top + j].id] = (clampRadar(distribute(j, of: bot, from: 0.20, span: 0.60)), 0.80) }
        }
        return out
    }

    public static func effectivePlaybackDurationSec(timelineDurationSec: Double) -> Double {
        timelineDurationSec.isFinite ? min(max(timelineDurationSec, 1.0), targetBasePlaybackSec) : 1.0
    }
    public static func effectiveRealTimeMultiplier(timelineDurationSec: Double, speed: ReplaySpeed) -> Double {
        guard timelineDurationSec.isFinite, timelineDurationSec > 0 else { return 0 }
        return (timelineDurationSec / effectivePlaybackDurationSec(timelineDurationSec: timelineDurationSec)) * speed.rawValue
    }
    public static func beamWindowSec(timelineDurationSec: Double) -> Double {
        let total = CoreKit.nonNeg(timelineDurationSec)
        return max(2.0, total * (0.95 / max(1.0, effectivePlaybackDurationSec(timelineDurationSec: total))))
    }

    public static func isIdleDeadAir(timeline: ReplayTimeline, progress: Double) -> Bool {
        guard timeline.totalDurationSec.isFinite, timeline.totalDurationSec > 0 else { return false }
        let sec = CoreKit.clamp01(progress) * timeline.totalDurationSec
        for t in timeline.tracks {
            for seg in t.segments where seg.kind != .humanWait && sec >= seg.startSec && sec <= seg.endSec { return false }
        }
        let win = beamWindowSec(timelineDurationSec: timeline.totalDurationSec)
        return !timeline.beams.contains { sec >= $0.timestampSec && sec <= $0.timestampSec + win }
    }

    internal static func nextNonIdleBoundarySec(after currentSec: Double, in timeline: ReplayTimeline) -> Double? {
        var earliest: Double?
        func consider(_ s: Double) { if s > currentSec { earliest = earliest.map { min($0, s) } ?? s } }
        for t in timeline.tracks { for seg in t.segments where seg.kind != .humanWait { consider(seg.startSec) } }
        for b in timeline.beams { consider(b.timestampSec) }
        return earliest
    }

    private static func hasWithin(_ sorted: [Double], target: Double, eps: Double) -> Bool {
        var (lo, hi) = (0, sorted.count)
        while lo < hi {
            let mid = (lo + hi) >> 1
            if sorted[mid] < target - eps { lo = mid + 1 } else { hi = mid }
        }
        return lo < sorted.count && sorted[lo] <= target + eps
    }

    public static func keyEvents(for timeline: ReplayTimeline) -> [ReplayKeyEvent] {
        guard timeline.totalDurationSec.isFinite, timeline.totalDurationSec > 0 else { return [] }
        let total = timeline.totalDurationSec
        let retries: [ReplayKeyEvent] = timeline.tracks.flatMap { t in
            t.segments.filter { $0.kind == .retryLoop }.map { seg in
                ReplayKeyEvent(id: "retry-\(seg.id)", progress: CoreKit.clamp01(seg.startSec / total), timestampSec: seg.startSec, kind: .retryStart, trackId: t.id, label: "\(t.name) · \(seg.label ?? "\(max(1, seg.errorCount))x retry loop")")
            }
        }
        let retryProg = retries.map(\.progress).sorted()
        let spawns: [ReplayKeyEvent] = timeline.tracks.compactMap { t in
            guard t.kind != .root, let first = t.segments.min(by: { $0.startSec < $1.startSec }) else { return nil }
            let p = CoreKit.clamp01(first.startSec / total)
            guard !hasWithin(retryProg, target: p, eps: 0.02) else { return nil }
            return ReplayKeyEvent(id: "track-\(t.id)", progress: p, timestampSec: first.startSec, kind: t.kind == .workflowStage ? .workflowWave : .workerSpawn, trackId: t.id, label: t.name)
        }
        let hiEvents = retries + spawns
        let hiProg = hiEvents.map(\.progress).sorted()
        var (beamEvents, lastP) = ([ReplayKeyEvent](), Double?.none)
        for b in timeline.beams.sorted(by: { $0.timestampSec != $1.timestampSec ? $0.timestampSec < $1.timestampSec : $0.id < $1.id }) {
            let p = CoreKit.clamp01(b.timestampSec / total)
            if hasWithin(hiProg, target: p, eps: 0.02) || (lastP.map { (p - $0) < 0.03 } == true) { continue }
            lastP = p
            beamEvents.append(ReplayKeyEvent(id: "beam-\(b.id)", progress: p, timestampSec: b.timestampSec, kind: .beamBurst, trackId: b.fromTrackId, label: b.summary.isEmpty ? "\(b.fromTrackId) → \(b.toTrackId)" : b.summary))
        }
        func prio(_ k: ReplayKeyEventKind) -> Int {
            switch k {
            case .retryStart: 4
            case .workerSpawn, .workflowWave: 3
            case .beamBurst: 1
            }
        }
        return (hiEvents + beamEvents).sorted { a, b in
            if a.progress != b.progress { return a.progress < b.progress }
            let (pa, pb) = (prio(a.kind), prio(b.kind))
            if pa != pb { return pa > pb }
            return a.timestampSec != b.timestampSec ? a.timestampSec < b.timestampSec : a.id < b.id
        }
    }

    internal static func normalizeDegrees(_ deg: Double) -> Double {
        guard deg.isFinite else { return 0 }
        let rem = deg.truncatingRemainder(dividingBy: 360.0)
        let pos = rem < 0 ? rem + 360.0 : rem
        return (pos >= 360.0 || pos == 0.0) ? 0.0 : pos
    }

    public static func evaluateFrame(timeline: ReplayTimeline, progress: Double, sweepPhaseDeg: Double? = nil) -> ReplayPlayheadSnapshot {
        let clamped = CoreKit.clamp01(progress)
        let curSec = clamped * max(0, timeline.totalDurationSec)
        var states: [String: ReplayTrackLiveState] = [:]
        states.reserveCapacity(timeline.tracks.count)
        var bestFault: (track: ReplayTrack, seg: ReplaySegment)?

        for t in timeline.tracks {
            guard !t.segments.isEmpty else {
                states[t.id] = .idle
                continue
            }
            var (chosen, chosenPrio, lastEnd) = (ReplaySegment?.none, -1, -Double.greatestFiniteMagnitude)
            for seg in t.segments {
                if seg.endSec > lastEnd { lastEnd = seg.endSec }
                if curSec >= seg.startSec && curSec <= seg.endSec {
                    let p = segmentPriority(seg.kind)
                    if p > chosenPrio { (chosenPrio, chosen) = (p, seg) }
                }
            }
            if let seg = chosen {
                switch seg.kind {
                case .retryLoop:
                    states[t.id] = .retrying
                    if bestFault.map({ seg.estimatedCostUSD > $0.seg.estimatedCostUSD || (seg.estimatedCostUSD == $0.seg.estimatedCostUSD && seg.errorCount > $0.seg.errorCount) }) ?? true {
                        bestFault = (t, seg)
                    }
                case .verify: states[t.id] = .verify
                case .work: states[t.id] = .working
                case .humanWait: states[t.id] = .waiting
                }
            } else {
                states[t.id] = curSec > lastEnd ? .done : .idle
            }
        }
        let win = beamWindowSec(timelineDurationSec: timeline.totalDurationSec)
        let activeBeams: [ReplayActiveBeam] = timeline.beams.compactMap { b in
            guard curSec >= b.timestampSec && curSec <= b.timestampSec + win else { return nil }
            return ReplayActiveBeam(id: b.id, fromTrackId: b.fromTrackId, toTrackId: b.toTrackId, kind: b.kind, progress: CoreKit.clamp01((curSec - b.timestampSec) / win), summary: b.summary)
        }
        let fault = bestFault.map { ReplayFaultCallout(trackId: $0.track.id, trackName: $0.track.name, retryCount: max($0.seg.errorCount, 0), wasteUSD: $0.seg.estimatedCostUSD) }
        return ReplayPlayheadSnapshot(progress: clamped, currentSec: curSec, trackStates: states, activeBeams: activeBeams, activeFault: fault, sweepAngleDeg: normalizeDegrees(sweepPhaseDeg ?? clamped * 720.0))
    }

    private static func segmentPriority(_ kind: ReplaySegmentKind) -> Int {
        switch kind {
        case .retryLoop: 4
        case .verify: 3
        case .work: 2
        case .humanWait: 1
        }
    }

    public static func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let total = Int(min(seconds.rounded(.down), Double(Int.max / 2)))
        let (h, m, s) = (total / 3600, (total % 3600) / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

public enum ReplayIndexPhase: Equatable, Sendable {
    case idle, loading(cached: [ReplayMissionSummary], generation: Int), loaded([ReplayMissionSummary], loadedAt: Date)
    public var missions: [ReplayMissionSummary] {
        switch self {
        case .idle: []
        case .loading(let c, _): c
        case .loaded(let m, _): m
        }
    }
    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
    public func isFresh(now: Date, ttl: TimeInterval = ReplayStoreMachine.indexFreshnessTTL) -> Bool {
        guard case .loaded(let m, let at) = self, !m.isEmpty else { return false }
        let dt = now.timeIntervalSince(at)
        return dt >= 0 && dt < ttl
    }
}

public enum ReplayTimelinePhase: Equatable, Sendable {
    case idle, loading(missionId: String, generation: Int), loaded(ReplayTimeline), unavailable(missionId: String)
    public var timeline: ReplayTimeline? {
        if case .loaded(let tl) = self { return tl }
        return nil
    }
    public var missionId: String? {
        switch self {
        case .idle: nil
        case .loading(let id, _), .unavailable(let id): id
        case .loaded(let tl): tl.id
        }
    }
    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
    public var isUnavailable: Bool {
        if case .unavailable = self { return true }
        return false
    }
}

public struct ReplayStoreState: Equatable, Sendable {
    public var indexPhase: ReplayIndexPhase
    public var timelinePhase: ReplayTimelinePhase
    public var selectedMissionId, pendingPreferredMissionId: String?
    public var indexGeneration, timelineGeneration: Int
    public var missions: [ReplayMissionSummary] { indexPhase.missions }
    public var activeReplay: ReplayTimeline? { timelinePhase.timeline }
    public var isIndexLoading: Bool { indexPhase.isLoading }
    public var isTimelineLoading: Bool { timelinePhase.isLoading }
    public var isTimelineUnavailable: Bool { timelinePhase.isUnavailable }

    public init(
        indexPhase: ReplayIndexPhase = .idle, timelinePhase: ReplayTimelinePhase = .idle, selectedMissionId: String? = nil,
        indexGeneration: Int = 0, timelineGeneration: Int = 0, pendingPreferredMissionId: String? = nil
    ) {
        (self.indexPhase, self.timelinePhase, self.selectedMissionId, self.indexGeneration, self.timelineGeneration, self.pendingPreferredMissionId) =
            (indexPhase, timelinePhase, selectedMissionId, indexGeneration, timelineGeneration, pendingPreferredMissionId)
    }
}

public enum ReplayStoreEvent: Equatable, Sendable {
    case openBlackBox(preferredMissionId: String? = nil, force: Bool = false, now: Date)
    case indexLoaded(generation: Int, missions: [ReplayMissionSummary], now: Date)
    case selectMission(id: String, force: Bool = false)
    case timelineLoaded(generation: Int, missionId: String, timeline: ReplayTimeline?)
    case clearSelection
}
public enum ReplayStoreEffect: Equatable, Sendable { case scanIndex(generation: Int), loadTimeline(missionId: String, generation: Int) }

public enum ReplayStoreMachine {
    public static let indexFreshnessTTL: TimeInterval = 5.0

    @discardableResult
    public static func reduce(_ state: inout ReplayStoreState, event: ReplayStoreEvent, indexTTL: TimeInterval = indexFreshnessTTL) -> [ReplayStoreEffect] {
        switch event {
        case .openBlackBox(let rawPref, let force, let now):
            let pref = (rawPref?.isEmpty == false) ? rawPref : nil
            if !force && state.indexPhase.isFresh(now: now, ttl: indexTTL) {
                state.pendingPreferredMissionId = nil
                return resolveFreshSelection(&state, preferred: pref, missions: state.missions, allowUnlistedPreferred: true)
            }
            var effects: [ReplayStoreEffect] = []
            if force || !state.indexPhase.isLoading {
                state.indexGeneration += 1
                state.indexPhase = .loading(cached: state.missions, generation: state.indexGeneration)
                effects.append(.scanIndex(generation: state.indexGeneration))
            }
            state.pendingPreferredMissionId = pref
            if let sid = pref, let eff = startTimelineLoad(&state, missionId: sid, force: force) { effects.append(eff) }
            else if pref == nil, force, let cur = state.selectedMissionId, let eff = startTimelineLoad(&state, missionId: cur, force: true) { effects.append(eff) }
            return effects
        case .indexLoaded(let gen, let missions, let now):
            guard case .loading(_, let activeGen) = state.indexPhase, activeGen == gen, gen == state.indexGeneration else { return [] }
            state.indexPhase = .loaded(missions, loadedAt: now)
            let pref = state.pendingPreferredMissionId
            state.pendingPreferredMissionId = nil
            return resolveFreshSelection(&state, preferred: pref, missions: missions, allowUnlistedPreferred: false)
        case .selectMission(let id, let force):
            guard !id.isEmpty else { return [] }
            state.pendingPreferredMissionId = nil
            return startTimelineLoad(&state, missionId: id, force: force).map { [$0] } ?? []
        case .timelineLoaded(let gen, let missionId, let timeline):
            guard case .loading(let loadingId, let activeGen) = state.timelinePhase,
                  activeGen == gen, gen == state.timelineGeneration, loadingId == missionId, state.selectedMissionId == missionId else { return [] }
            if let tl = timeline {
                guard tl.id == missionId else { return [] }
                state.timelinePhase = .loaded(tl)
            } else {
                state.timelinePhase = .unavailable(missionId: missionId)
            }
            return []
        case .clearSelection:
            state.pendingPreferredMissionId = nil
            clearTimelineSelection(&state)
            return []
        }
    }

    private static func resolveFreshSelection(_ state: inout ReplayStoreState, preferred: String?, missions: [ReplayMissionSummary], allowUnlistedPreferred: Bool) -> [ReplayStoreEffect] {
        if let pref = preferred, allowUnlistedPreferred || missions.contains(where: { $0.id == pref }) {
            return startTimelineLoad(&state, missionId: pref, force: false).map { [$0] } ?? []
        }
        guard let first = missions.first else {
            clearTimelineSelection(&state)
            return []
        }
        if preferred == nil, let cur = state.selectedMissionId, missions.contains(where: { $0.id == cur }) {
            guard state.timelinePhase == .idle || state.timelinePhase.missionId != cur else { return [] }
            return startTimelineLoad(&state, missionId: cur, force: false).map { [$0] } ?? []
        }
        return startTimelineLoad(&state, missionId: first.id, force: false).map { [$0] } ?? []
    }
    private static func startTimelineLoad(_ state: inout ReplayStoreState, missionId: String, force: Bool) -> ReplayStoreEffect? {
        guard !missionId.isEmpty else { return nil }
        if !force && state.selectedMissionId == missionId {
            switch state.timelinePhase {
            case .loading(let id, _) where id == missionId: return nil
            case .loaded(let tl) where tl.id == missionId: return nil
            default: break
            }
        }
        state.timelineGeneration += 1
        state.selectedMissionId = missionId
        state.timelinePhase = .loading(missionId: missionId, generation: state.timelineGeneration)
        return .loadTimeline(missionId: missionId, generation: state.timelineGeneration)
    }
    private static func clearTimelineSelection(_ state: inout ReplayStoreState) {
        if state.selectedMissionId != nil || state.timelinePhase != .idle { state.timelineGeneration += 1 }
        (state.selectedMissionId, state.timelinePhase) = (nil, .idle)
    }
}

public enum ReplaySpeed: Double, CaseIterable, Equatable, Sendable {
    case x0_5 = 0.5, x1 = 1.0, x2 = 2.0, x4 = 4.0
    public var label: String {
        switch self {
        case .x0_5: "0.5x"
        case .x1: "1x"
        case .x2: "2x"
        case .x4: "4x"
        }
    }
}
public enum ReplayPlayPhase: Equatable, Sendable { case paused, playing, scrubbing(wasPlaying: Bool) }
public enum ReplayHapticCue: Equatable, Sendable { case playToggle, scrubDetent, anomalyEnter, stepEvent, speedChange }
public enum ReplayPlaybackEvent: Equatable, Sendable {
    case syncTimeline(id: String, durationSec: Double, suggestedProgress: Double, pinnedMissionId: String? = nil)
    case togglePlay(durationSec: Double, isActive: Bool, reduceMotion: Bool), beginScrub, scrub(progress: Double, timeline: ReplayTimeline)
    case endScrub(isActive: Bool, reduceMotion: Bool), tick(dt: Double, timeline: ReplayTimeline, isActive: Bool, reduceMotion: Bool)
    case stepPrev(timeline: ReplayTimeline), stepNext(timeline: ReplayTimeline), cycleSpeed, setSpeed(ReplaySpeed), setActive(Bool, reduceMotion: Bool)
}
public enum ReplayPlaybackEffect: Equatable, Sendable { case startTimer, stopTimer, haptic(ReplayHapticCue) }

public struct ReplayPlaybackState: Equatable, Sendable {
    public var progress: Double
    public var speed: ReplaySpeed
    public var isSkippingIdle: Bool
    public var playPhase: ReplayPlayPhase
    public var sweepAngleDeg: Double
    public var loadedTimelineId: String?
    public var loadedDurationSec: Double
    public var lastScrubBucket: Int
    public var wasInsideAnomaly, isTimerRunning: Bool
    public var isPlaying: Bool { playPhase == .playing }

    public init(
        progress: Double = 0, isPlaying: Bool = false, speed: ReplaySpeed = .x1, isSkippingIdle: Bool = false,
        playPhase: ReplayPlayPhase? = nil, sweepAngleDeg: Double? = nil, loadedTimelineId: String? = nil,
        loadedDurationSec: Double = 0, lastScrubBucket: Int = -1, wasInsideAnomaly: Bool = false, isTimerRunning: Bool? = nil
    ) {
        let clamped = CoreKit.clamp01(progress)
        let phase = playPhase ?? (isPlaying ? .playing : .paused)
        (self.progress, self.speed, self.isSkippingIdle, self.playPhase) = (clamped, speed, isSkippingIdle, phase)
        (self.sweepAngleDeg, self.loadedTimelineId, self.loadedDurationSec) = (ReplayLogic.normalizeDegrees(sweepAngleDeg ?? clamped * 720.0), loadedTimelineId, CoreKit.nonNeg(loadedDurationSec))
        (self.lastScrubBucket, self.wasInsideAnomaly, self.isTimerRunning) = (lastScrubBucket, wasInsideAnomaly, isTimerRunning ?? (phase == .playing))
    }

    public mutating func togglePlay() {
        isSkippingIdle = false
        if playPhase == .playing { playPhase = .paused }
        else {
            if progress >= 1.0 { progress = 0 }
            playPhase = .playing
        }
    }
    public mutating func pause() { (playPhase, isSkippingIdle) = (.paused, false) }
    public mutating func step(deltaWallSec: Double, timelineDurationSec: Double) {
        guard playPhase == .playing, deltaWallSec.isFinite, deltaWallSec > 0, timelineDurationSec.isFinite, timelineDurationSec > 0 else { return }
        isSkippingIdle = false
        advanceProgress(progress + (deltaWallSec * speed.rawValue) / ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: timelineDurationSec))
    }
    public mutating func step(deltaWallSec: Double, timeline: ReplayTimeline, smartSkipIdle: Bool = true) {
        let total = timeline.totalDurationSec
        guard playPhase == .playing, deltaWallSec.isFinite, deltaWallSec > 0, total.isFinite, total > 0 else { return }
        let baseDelta = (deltaWallSec * speed.rawValue) / ReplayLogic.effectivePlaybackDurationSec(timelineDurationSec: total)
        let next: Double
        if smartSkipIdle && ReplayLogic.isIdleDeadAir(timeline: timeline, progress: progress) {
            isSkippingIdle = true
            var cand = progress + baseDelta * 3.2
            if let boundary = ReplayLogic.nextNonIdleBoundarySec(after: progress * total, in: timeline) {
                var bp = CoreKit.clamp01(boundary / total)
                if bp < 1.0 && bp * total < boundary { bp = min(1.0, bp.nextUp) }
                if bp > progress && cand > bp { cand = bp }
            }
            next = cand
        } else {
            (isSkippingIdle, next) = (false, progress + baseDelta)
        }
        advanceProgress(next)
    }
    private mutating func advanceProgress(_ next: Double) {
        if next >= 1.0 { (progress, playPhase, isSkippingIdle) = (1.0, .paused, false) } else { progress = max(0, next) }
    }
    public mutating func scrub(to newProgress: Double) {
        guard newProgress.isFinite else { return }
        (isSkippingIdle, progress) = (false, CoreKit.clamp01(newProgress))
        if progress >= 1.0 && playPhase == .playing { playPhase = .paused }
    }
    public mutating func cycleSpeed() {
        let all = ReplaySpeed.allCases
        speed = all[(all.firstIndex(of: speed)! + 1) % all.count]
    }
    public mutating func jumpToStart() { (progress, isSkippingIdle) = (0, false) }
    public mutating func reset(initialProgress: Double = 0) {
        let c = CoreKit.clamp01(initialProgress)
        (progress, playPhase, isSkippingIdle, sweepAngleDeg, lastScrubBucket, wasInsideAnomaly, isTimerRunning) = (c, .paused, false, ReplayLogic.normalizeDegrees(c * 720.0), -1, false, false)
    }
    @discardableResult
    public mutating func stepToNextEvent(in timeline: ReplayTimeline) -> ReplayKeyEvent? {
        isSkippingIdle = false
        let next = ReplayLogic.keyEvents(for: timeline).first { $0.progress > progress + 0.005 }
        progress = next.map { CoreKit.clamp01($0.progress) } ?? 1.0
        if progress >= 1.0 && playPhase == .playing { playPhase = .paused }
        return next
    }
    @discardableResult
    public mutating func stepToPreviousEvent(in timeline: ReplayTimeline) -> ReplayKeyEvent? {
        isSkippingIdle = false
        let prev = ReplayLogic.keyEvents(for: timeline).last { $0.progress < progress - 0.005 }
        progress = prev.map { CoreKit.clamp01($0.progress) } ?? 0
        return prev
    }
    public static func suggestedInitialProgress(for timeline: ReplayTimeline) -> Double {
        guard timeline.totalDurationSec > 0 else { return 0 }
        if let r = timeline.tracks.lazy.flatMap(\.segments).filter({ $0.kind == .retryLoop }).min(by: { $0.startSec < $1.startSec }) {
            return CoreKit.clamp01(((r.startSec + r.endSec) * 0.5) / timeline.totalDurationSec)
        }
        if let first = timeline.beams.first {
            let p = first.timestampSec / timeline.totalDurationSec
            if p >= 0.02 && p <= 0.98 { return p }
        }
        return 0
    }
}

public enum ReplayPlaybackMachine {
    public static let sweepDegreesPerSecond = 90.0

    @discardableResult
    public static func reduce(_ state: inout ReplayPlaybackState, event: ReplayPlaybackEvent) -> [ReplayPlaybackEffect] {
        switch event {
        case .syncTimeline(let id, let durationSec, let suggested, let pinned):
            if let pinned, pinned != id { return [] }
            let (dur, prog) = (CoreKit.nonNeg(durationSec), CoreKit.clamp01(suggested))
            (state.lastScrubBucket, state.wasInsideAnomaly) = (-1, false)
            if id.isEmpty {
                (state.loadedTimelineId, state.loadedDurationSec, state.progress, state.sweepAngleDeg) = (nil, 0, 0, 0)
                return pauseAndStopTimer(&state)
            }
            if state.loadedTimelineId == id {
                state.loadedDurationSec = dur
                return dur <= 0 ? pauseAndStopTimer(&state) : []
            }
            (state.loadedTimelineId, state.loadedDurationSec, state.progress, state.sweepAngleDeg) = (id, dur, prog, ReplayLogic.normalizeDegrees(prog * 720.0))
            return pauseAndStopTimer(&state)
        case .togglePlay(let durationSec, let isActive, _):
            let dur = CoreKit.nonNeg(durationSec)
            state.loadedDurationSec = dur
            if state.playPhase == .playing { return pauseAndStopTimer(&state) + [.haptic(.playToggle)] }
            guard dur > 0, isActive else { return pauseAndStopTimer(&state) }
            if state.progress >= 1.0 { state.progress = 0 }
            (state.playPhase, state.isSkippingIdle) = (.playing, false)
            return startTimerIfStopped(&state) + [.haptic(.playToggle)]
        case .beginScrub:
            if case .scrubbing = state.playPhase { return [] }
            (state.playPhase, state.isSkippingIdle) = (.scrubbing(wasPlaying: state.playPhase == .playing), false)
            return stopTimerIfRunning(&state)
        case .scrub(let raw, let timeline):
            guard raw.isFinite else { return [] }
            let (clamped, dur) = (CoreKit.clamp01(raw), CoreKit.nonNeg(timeline.totalDurationSec))
            (state.loadedDurationSec, state.progress, state.isSkippingIdle) = (dur, clamped, false)
            var effects = (clamped >= 1.0 && state.playPhase == .playing) ? pauseAndStopTimer(&state) : []
            let (bucket, sec) = (Int((clamped * 20.0).rounded(.down)), clamped * dur)
            let inAnomaly = dur > 0 && timeline.tracks.contains { $0.segments.contains { ($0.kind == .retryLoop || $0.kind == .humanWait) && sec >= $0.startSec && sec <= $0.endSec } }
            if inAnomaly && !state.wasInsideAnomaly {
                (state.wasInsideAnomaly, state.lastScrubBucket) = (true, bucket)
                effects.append(.haptic(.anomalyEnter))
            } else {
                state.wasInsideAnomaly = inAnomaly
                if bucket != state.lastScrubBucket {
                    state.lastScrubBucket = bucket
                    effects.append(.haptic(.scrubDetent))
                }
            }
            return effects
        case .endScrub(let isActive, _):
            (state.lastScrubBucket, state.wasInsideAnomaly) = (-1, false)
            guard case .scrubbing(let wasPlaying) = state.playPhase else { return [] }
            if wasPlaying && isActive && state.loadedDurationSec > 0 && state.progress < 1.0 {
                state.playPhase = .playing
                return startTimerIfStopped(&state)
            }
            return pauseAndStopTimer(&state)
        case .tick(let dt, let timeline, let isActive, let reduceMotion):
            let dur = CoreKit.nonNeg(timeline.totalDurationSec)
            state.loadedDurationSec = dur
            guard isActive, dur > 0 else {
                if state.playPhase == .playing { (state.playPhase, state.isSkippingIdle) = (.paused, false) }
                return stopTimerIfRunning(&state)
            }
            guard state.playPhase == .playing else { return stopTimerIfRunning(&state) }
            guard dt.isFinite, dt > 0 else { return [] }
            state.step(deltaWallSec: dt, timeline: timeline, smartSkipIdle: true)
            guard state.playPhase == .playing else { return stopTimerIfRunning(&state) }
            if !reduceMotion { state.sweepAngleDeg = ReplayLogic.normalizeDegrees(state.sweepAngleDeg + dt * sweepDegreesPerSecond) }
            return []
        case .stepPrev(let timeline):
            state.loadedDurationSec = CoreKit.nonNeg(timeline.totalDurationSec)
            _ = state.stepToPreviousEvent(in: timeline)
            return [.haptic(.stepEvent)]
        case .stepNext(let timeline):
            state.loadedDurationSec = CoreKit.nonNeg(timeline.totalDurationSec)
            _ = state.stepToNextEvent(in: timeline)
            return (state.playPhase != .playing ? stopTimerIfRunning(&state) : []) + [.haptic(.stepEvent)]
        case .cycleSpeed:
            state.cycleSpeed()
            return [.haptic(.speedChange)]
        case .setSpeed(let next):
            guard state.speed != next else { return [] }
            state.speed = next
            return [.haptic(.speedChange)]
        case .setActive(let isActive, _):
            guard !isActive else { return [] }
            (state.lastScrubBucket, state.wasInsideAnomaly) = (-1, false)
            return pauseAndStopTimer(&state)
        }
    }

    private static func startTimerIfStopped(_ state: inout ReplayPlaybackState) -> [ReplayPlaybackEffect] {
        guard !state.isTimerRunning else { return [] }
        state.isTimerRunning = true
        return [.startTimer]
    }
    private static func stopTimerIfRunning(_ state: inout ReplayPlaybackState) -> [ReplayPlaybackEffect] {
        guard state.isTimerRunning else { return [] }
        state.isTimerRunning = false
        return [.stopTimer]
    }
    private static func pauseAndStopTimer(_ state: inout ReplayPlaybackState) -> [ReplayPlaybackEffect] {
        (state.playPhase, state.isSkippingIdle) = (.paused, false)
        return stopTimerIfRunning(&state)
    }
}
