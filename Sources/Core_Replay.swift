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

public struct ReplayPhaseAnatomy: Equatable, Sendable {
    public let ttftSec: Double
    public let decodeSec: Double
    public let toolSec: Double
    public let gateWaitSec: Double
    public let thinkingTokens: Int
    public let responseTokens: Int
    public let thinkingShare: Double
    public let dominantToolName: String?
    public let errorStepCount: Int
    public let checkpointCount: Int

    public init(
        ttftSec: Double = 0,
        decodeSec: Double = 0,
        toolSec: Double = 0,
        gateWaitSec: Double = 0,
        thinkingTokens: Int = 0,
        responseTokens: Int = 0,
        thinkingShare: Double? = nil,
        dominantToolName: String? = nil,
        errorStepCount: Int = 0,
        checkpointCount: Int = 0
    ) {
        self.ttftSec = CoreKit.nonNeg(ttftSec)
        self.decodeSec = CoreKit.nonNeg(decodeSec)
        self.toolSec = CoreKit.nonNeg(toolSec)
        self.gateWaitSec = CoreKit.nonNeg(gateWaitSec)
        let clampedThink = max(0, thinkingTokens)
        let clampedResp = max(0, responseTokens)
        let denom = clampedThink + clampedResp
        let computedShare = denom > 0 ? Double(clampedThink) / Double(denom) : 0
        self.thinkingTokens = clampedThink
        self.responseTokens = clampedResp
        self.thinkingShare = CoreKit.clamp01(thinkingShare ?? computedShare)
        self.dominantToolName = CoreKit.nonEmpty(dominantToolName)
        self.errorStepCount = max(0, errorStepCount)
        self.checkpointCount = max(0, checkpointCount)
    }

    public var totalActiveSec: Double { ttftSec + decodeSec + toolSec + gateWaitSec }
    public var hasTelemetry: Bool {
        totalActiveSec > 0 || thinkingTokens > 0 || responseTokens > 0 || dominantToolName != nil || errorStepCount > 0 || checkpointCount > 0
    }
}

public typealias ReplayTurnSpan = ReplaySegment

public struct ReplaySegment: Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: ReplaySegmentKind
    public let startSec, endSec: Double
    public let stepCount, errorCount: Int
    public let estimatedCostUSD: Double
    public let label: String?
    public let thinkingTokens: Int
    public let ttftSec: Double
    public let decodeSec: Double
    public let toolName: String?
    public let isError: Bool
    public let digest: ReplayStepDigest?
    public var durationSec: Double { max(0, endSec - startSec) }
    public init(
        id: String, kind: ReplaySegmentKind, startSec: Double, endSec: Double, stepCount: Int,
        errorCount: Int = 0, estimatedCostUSD: Double = 0, label: String? = nil,
        thinkingTokens: Int = 0, ttftSec: Double = 0, decodeSec: Double = 0,
        toolName: String? = nil, isError: Bool = false, digest: ReplayStepDigest? = nil
    ) {
        (self.id, self.kind, self.startSec, self.endSec, self.stepCount, self.errorCount, self.estimatedCostUSD, self.label) =
            (id, kind, startSec, endSec, stepCount, errorCount, estimatedCostUSD, label)
        self.thinkingTokens = max(0, thinkingTokens)
        self.ttftSec = CoreKit.nonNeg(ttftSec)
        self.decodeSec = CoreKit.nonNeg(decodeSec)
        self.toolName = CoreKit.nonEmpty(toolName)
        self.isError = isError
        self.digest = digest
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
    public let anatomy: ReplayPhaseAnatomy?
    public init(
        id: String, name: String, roleLabel: String, kind: ReplayTrackKind, parentTrackId: String?, depth: Int,
        modelClass: ModelClass, segments: [ReplaySegment], totalTokens: Int, outputTokens: Int,
        estimatedCostUSD: Double, retryCount: Int, retryWasteUSD: Double, anatomy: ReplayPhaseAnatomy? = nil
    ) {
        (self.id, self.name, self.roleLabel, self.kind, self.parentTrackId, self.depth, self.modelClass) = (id, name, roleLabel, kind, parentTrackId, depth, modelClass)
        (self.segments, self.totalTokens, self.outputTokens, self.estimatedCostUSD, self.retryCount, self.retryWasteUSD, self.anatomy) =
            (segments, totalTokens, outputTokens, estimatedCostUSD, retryCount, retryWasteUSD, anatomy)
    }
    public var totalStepCount: Int { segments.reduce(0) { $0 + max(0, $1.stepCount) } }
    public var shouldSuggestEpisodeFolding: Bool { segments.count >= 10 || totalStepCount >= 28 }
}

public enum ReplayEpisodeKind: String, Codable, CaseIterable, Equatable, Sendable {
    case explore
    case implement
    case verifyFix
    case gateWait

    public var badgeLabel: String {
        switch self {
        case .explore:   "EXPLORE"
        case .implement: "IMPLEMENT"
        case .verifyFix: "VERIFY & FIX"
        case .gateWait:  "WAIT"
        }
    }
}

public struct ReplayEpisode: Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: ReplayEpisodeKind
    public let startSec: Double
    public let endSec: Double
    public let segmentCount: Int
    public let stepCount: Int
    public let errorCount: Int
    public let estimatedCostUSD: Double
    public let summaryLabel: String
    public let digest: ReplayStepDigest?
    public var durationSec: Double { max(0, endSec - startSec) }

    public init(
        id: String,
        kind: ReplayEpisodeKind,
        startSec: Double,
        endSec: Double,
        segmentCount: Int,
        stepCount: Int,
        errorCount: Int = 0,
        estimatedCostUSD: Double = 0,
        summaryLabel: String = "",
        digest: ReplayStepDigest? = nil
    ) {
        self.id = id
        self.kind = kind
        self.startSec = startSec
        self.endSec = endSec
        self.segmentCount = max(0, segmentCount)
        self.stepCount = max(0, stepCount)
        self.errorCount = max(0, errorCount)
        self.estimatedCostUSD = CoreKit.nonNeg(estimatedCostUSD)
        self.summaryLabel = summaryLabel
        self.digest = digest
    }
}

public struct ReplayMissionSummary: Equatable, Identifiable, Sendable {
    public let id, title, workspaceLabel: String
    public let topology: SessionTopologyKind
    public let startedAt, lastActiveAt, durationSec: Double
    public let trackCount, stepCount: Int
    public let isLive: Bool
    public let source: AgentSource
    public init(
        id: String, title: String, workspaceLabel: String, topology: SessionTopologyKind,
        startedAt: Double, lastActiveAt: Double, durationSec: Double,
        trackCount: Int, stepCount: Int, isLive: Bool, source: AgentSource = .antigravity
    ) {
        (self.id, self.title, self.workspaceLabel, self.topology, self.startedAt, self.lastActiveAt, self.durationSec, self.trackCount, self.stepCount, self.isLive) =
            (id, title, workspaceLabel, topology, startedAt, lastActiveAt, durationSec, trackCount, stepCount, isLive)
        self.source = source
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
    public let anatomy: ReplayPhaseAnatomy?
    public let source: AgentSource
    public init(
        id: String, title: String, workspaceLabel: String, topology: SessionTopologyKind, dateLabel: String,
        totalDurationSec: Double, tracks: [ReplayTrack], beams: [ReplayBeamEvent], totalCostUSD: Double,
        totalTokens: Int, retryWasteUSD: Double, retryWastePercent: Int, humanWaitSec: Double, humanWaitPercent: Int, totalRetryLoops: Int,
        anatomy: ReplayPhaseAnatomy? = nil, source: AgentSource = .antigravity
    ) {
        (self.id, self.title, self.workspaceLabel, self.topology, self.dateLabel, self.totalDurationSec, self.tracks, self.beams) =
            (id, title, workspaceLabel, topology, dateLabel, totalDurationSec, tracks, beams)
        (self.totalCostUSD, self.totalTokens, self.retryWasteUSD, self.retryWastePercent, self.humanWaitSec, self.humanWaitPercent, self.totalRetryLoops, self.anatomy) =
            (totalCostUSD, totalTokens, retryWasteUSD, retryWastePercent, humanWaitSec, humanWaitPercent, totalRetryLoops, anatomy)
        self.source = source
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
    public let thinkingTokens, responseTokens: Int
    public let ttftSec, decodeSec, toolSec, gateWaitSec: Double
    public let hasErrorDetails: Bool
    public let editedFiles: [String]
    public let readFiles: [String]
    public let commands: [String]
    public let errorCategory: String?
    public let gateToolName: String?
    public init(
        stepIndex: Int, timestamp: Double, type: String, status: String, model: String? = nil,
        inputTokens: Int = 0, cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0, outputTokens: Int = 0,
        toolNames: [String] = [], workflowDescriptions: [String] = [], subagentTargets: [String] = [],
        thinkingTokens: Int = 0, responseTokens: Int = 0,
        ttftSec: Double = 0, decodeSec: Double = 0, toolSec: Double = 0, gateWaitSec: Double = 0,
        hasErrorDetails: Bool = false,
        editedFiles: [String] = [], readFiles: [String] = [], commands: [String] = [],
        errorCategory: String? = nil, gateToolName: String? = nil
    ) {
        (self.stepIndex, self.timestamp, self.type, self.status, self.model) = (stepIndex, timestamp, type, status, model)
        (self.inputTokens, self.cacheReadTokens, self.cacheWriteTokens, self.outputTokens, self.toolNames, self.workflowDescriptions, self.subagentTargets) =
            (inputTokens, cacheReadTokens, cacheWriteTokens, outputTokens, toolNames, workflowDescriptions, subagentTargets)
        self.thinkingTokens = max(0, thinkingTokens)
        self.responseTokens = max(0, responseTokens)
        self.ttftSec = CoreKit.nonNeg(ttftSec)
        self.decodeSec = CoreKit.nonNeg(decodeSec)
        self.toolSec = CoreKit.nonNeg(toolSec)
        self.gateWaitSec = CoreKit.nonNeg(gateWaitSec)
        self.hasErrorDetails = hasErrorDetails
        self.editedFiles = editedFiles
        self.readFiles = readFiles
        self.commands = commands
        self.errorCategory = CoreKit.nonEmpty(errorCategory)
        self.gateToolName = CoreKit.nonEmpty(gateToolName)
    }
}

public struct ReplaySQLiteStepRow: Equatable, Sendable {
    public let index: Int
    public let stepType: Int
    public let status: Int
    public let metadata: Data
    public let errorDetails: Data?
    public init(index: Int, stepType: Int, status: Int, metadata: Data, errorDetails: Data? = nil) {
        (self.index, self.stepType, self.status, self.metadata, self.errorDetails) = (index, stepType, status, metadata, errorDetails)
    }
}

public struct ReplaySQLiteGenMetaRow: Equatable, Sendable {
    public let index: Int
    public let data: Data
    public init(index: Int, data: Data) { (self.index, self.data) = (index, data) }
}

public struct ReplaySQLiteUsage: Equatable, Sendable {
    public let modelEnum: Int?
    public let inputTokens, outputTokens, cacheWriteTokens, cacheReadTokens, thinkingTokens, responseTokens: Int
    public init(
        modelEnum: Int? = nil, inputTokens: Int = 0, outputTokens: Int = 0,
        cacheWriteTokens: Int = 0, cacheReadTokens: Int = 0, thinkingTokens: Int = 0, responseTokens: Int = 0
    ) {
        self.modelEnum = modelEnum
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cacheWriteTokens = max(0, cacheWriteTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.thinkingTokens = max(0, thinkingTokens)
        self.responseTokens = max(0, responseTokens)
    }
    public var hasTokens: Bool {
        inputTokens > 0 || outputTokens > 0 || cacheWriteTokens > 0 || cacheReadTokens > 0 || thinkingTokens > 0 || responseTokens > 0
    }
}

public struct ReplaySQLiteStatusTransition: Equatable, Sendable {
    public let statusCode: Int
    public let timestamp: Double
    public init(statusCode: Int, timestamp: Double) { (self.statusCode, self.timestamp) = (statusCode, timestamp) }
}

public struct ReplaySQLiteDecodedStep: Equatable, Sendable {
    public let index: Int
    public let stepType: Int
    public let status: Int
    public let createdAt: Double?
    public let streamStartedAt: Double?
    public let completedAt: Double?
    public let updatedAt: Double?
    public let toolCallId: String?
    public let toolName: String?
    public let usage: ReplaySQLiteUsage?
    public let transitions: [ReplaySQLiteStatusTransition]
    public let gateWaitSec: Double
    public let toolActiveSec: Double
    public let hasErrorDetails: Bool

    public init(
        index: Int, stepType: Int, status: Int,
        createdAt: Double? = nil, streamStartedAt: Double? = nil, completedAt: Double? = nil, updatedAt: Double? = nil,
        toolCallId: String? = nil, toolName: String? = nil, usage: ReplaySQLiteUsage? = nil,
        transitions: [ReplaySQLiteStatusTransition] = [], gateWaitSec: Double = 0, toolActiveSec: Double = 0,
        hasErrorDetails: Bool = false
    ) {
        (self.index, self.stepType, self.status) = (index, stepType, status)
        (self.createdAt, self.streamStartedAt, self.completedAt, self.updatedAt) = (createdAt, streamStartedAt, completedAt, updatedAt)
        (self.toolCallId, self.toolName, self.usage, self.transitions) = (toolCallId, toolName, usage, transitions)
        self.gateWaitSec = CoreKit.nonNeg(gateWaitSec)
        self.toolActiveSec = CoreKit.nonNeg(toolActiveSec)
        self.hasErrorDetails = hasErrorDetails
    }

    public var effectiveTimestamp: Double? {
        createdAt ?? streamStartedAt ?? completedAt ?? updatedAt ?? transitions.first?.timestamp
    }
}

public struct ReplaySQLiteDecodedGenMeta: Equatable, Sendable {
    public let index: Int
    public let stepIndices: [Int]
    public let usage: ReplaySQLiteUsage?
    public let ttftSec: Double?
    public let decodeSec: Double?
    public let modelId: String?

    public init(
        index: Int, stepIndices: [Int] = [], usage: ReplaySQLiteUsage? = nil,
        ttftSec: Double? = nil, decodeSec: Double? = nil, modelId: String? = nil
    ) {
        (self.index, self.stepIndices, self.usage, self.modelId) = (index, stepIndices, usage, CoreKit.nonEmpty(modelId))
        self.ttftSec = ttftSec.map(CoreKit.nonNeg)
        self.decodeSec = decodeSec.map(CoreKit.nonNeg)
    }
}

public struct ReplaySQLiteTrackData: Equatable, Sendable {
    public let steps: [ReplaySQLiteDecodedStep]
    public let genMetadata: [ReplaySQLiteDecodedGenMeta]
    public let anatomy: ReplayPhaseAnatomy
    public let toolDurationByName: [String: Double]
    public let toolCountByName: [String: Int]

    public init(
        steps: [ReplaySQLiteDecodedStep], genMetadata: [ReplaySQLiteDecodedGenMeta],
        anatomy: ReplayPhaseAnatomy, toolDurationByName: [String: Double] = [:], toolCountByName: [String: Int] = [:]
    ) {
        (self.steps, self.genMetadata, self.anatomy, self.toolDurationByName, self.toolCountByName) =
            (steps, genMetadata, anatomy, toolDurationByName, toolCountByName)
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

    private static let episodeMergeGapSec = 90.0
    private static let verifyCommandTokens: Set<String> = [
        "test", "tests", "check", "build", "pytest", "xctest", "unittest",
        "vitest", "jest", "mocha", "rspec", "lint", "typecheck", "swiftc",
        "tsc", "verify", "xcodebuild", "mypy", "ruff", "eslint", "clippy",
    ]

    private static func isVerifyCommand(_ cmd: String) -> Bool {
        let low = CoreKit.trim(cmd).lowercased()
        guard !low.isEmpty else { return false }
        let tokens = low.split { ch in
            !(ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == ".")
        }.map(String.init)
        for tok in tokens {
            if verifyCommandTokens.contains(tok) { return true }
            if tok.hasSuffix("check.sh") || tok.hasSuffix("build.sh") || tok.hasSuffix("test.sh") { return true }
            if tok.hasSuffix("pytest") || tok.hasSuffix("xctest") || tok.hasSuffix("unittest") { return true }
        }
        return false
    }

    private static func classifyEpisodeKind(_ seg: ReplaySegment) -> ReplayEpisodeKind {
        switch seg.kind {
        case .humanWait:
            return .gateWait
        case .retryLoop, .verify:
            return .verifyFix
        case .work:
            if seg.isError || seg.errorCount > 0 { return .verifyFix }
            if let cmds = seg.digest?.commands, cmds.contains(where: isVerifyCommand) { return .verifyFix }
            if !(seg.digest?.editedFiles.isEmpty ?? true) { return .implement }
            if let tool = seg.toolName?.lowercased(), editToolNames.contains(tool) { return .implement }
            return .explore
        }
    }

    public static func foldEpisodes(segments: [ReplaySegment]) -> [ReplayEpisode] {
        guard !segments.isEmpty else { return [] }

        struct EpisodeAccum {
            var kind: ReplayEpisodeKind
            var startSec: Double
            var endSec: Double
            var segmentCount: Int = 0
            var stepCount: Int = 0
            var errorCount: Int = 0
            var estimatedCostUSD: Double = 0
            var editedFiles: [String] = []
            var seenEdited = Set<String>()
            var readFiles: [String] = []
            var seenRead = Set<String>()
            var commands: [String] = []
            var seenCmds = Set<String>()
            var toolCounts: [String: Int] = [:]
            var errorCategory: String? = nil
            var gateToolName: String? = nil
            var firstLabel: String? = nil
            var firstVerifyCmd: String? = nil

            mutating func absorb(_ seg: ReplaySegment) {
                startSec = min(startSec, seg.startSec)
                endSec = max(endSec, seg.endSec)
                segmentCount += 1
                stepCount += max(0, seg.stepCount)
                errorCount += max(0, seg.errorCount)
                estimatedCostUSD += CoreKit.nonNeg(seg.estimatedCostUSD)
                if firstLabel == nil, let lbl = CoreKit.nonEmpty(seg.label) { firstLabel = lbl }
                if let d = seg.digest {
                    for f in d.editedFiles {
                        if seenEdited.insert(f).inserted && editedFiles.count < ReplayLogic.maxDigestEditedFiles {
                            editedFiles.append(f)
                        }
                    }
                    for f in d.readFiles {
                        if seenRead.insert(f).inserted && readFiles.count < ReplayLogic.maxDigestReadFiles {
                            readFiles.append(f)
                        }
                    }
                    for c in d.commands {
                        if firstVerifyCmd == nil && ReplayLogic.isVerifyCommand(c) { firstVerifyCmd = c }
                        if seenCmds.insert(c).inserted && commands.count < ReplayLogic.maxDigestCommands {
                            commands.append(c)
                        }
                    }
                    for tc in d.toolCounts {
                        toolCounts[tc.name, default: 0] += tc.count
                    }
                    errorCategory = ReplayLogic.preferErrorCategory(errorCategory, d.errorCategory)
                    if gateToolName == nil, let g = d.gateToolName { gateToolName = g }
                }
            }

            func finalize(index: Int) -> ReplayEpisode {
                let sortedCounts = ReplayLogic.sortedToolCallCounts(toolCounts)
                let candidateDigest = ReplayStepDigest(
                    editedFiles: editedFiles,
                    readFiles: readFiles,
                    commands: commands,
                    toolCounts: sortedCounts,
                    errorCategory: errorCategory,
                    gateToolName: gateToolName
                )
                let digest: ReplayStepDigest? = candidateDigest.isEmpty ? nil : candidateDigest

                let summaryLabel: String
                switch kind {
                case .implement:
                    let totalEdited = seenEdited.count
                    if totalEdited >= 2 {
                        summaryLabel = "IMPLEMENT · \(totalEdited) files"
                    } else if totalEdited == 1, let first = editedFiles.first {
                        summaryLabel = "IMPLEMENT · \(ReplayLogic.shortLabel(first, maxLen: 22))"
                    } else {
                        summaryLabel = "IMPLEMENT · \(stepCount) \(stepCount == 1 ? "step" : "steps")"
                    }
                case .verifyFix:
                    if let cmd = firstVerifyCmd ?? commands.first {
                        summaryLabel = "VERIFY & FIX · \(ReplayLogic.shortLabel(cmd, maxLen: 22))"
                    } else if errorCount > 0 {
                        summaryLabel = "VERIFY & FIX · \(errorCount) \(errorCount == 1 ? "error" : "errors")"
                    } else {
                        summaryLabel = "VERIFY & FIX · \(stepCount) \(stepCount == 1 ? "step" : "steps")"
                    }
                case .explore:
                    let readToolCalls = toolCounts.reduce(0) { acc, kv in
                        ReplayLogic.readToolNames.contains(kv.key.lowercased()) ? (acc + kv.value) : acc
                    }
                    let readCount = max(seenRead.count, readToolCalls)
                    if readCount > 0 {
                        summaryLabel = "EXPLORE · \(readCount) \(readCount == 1 ? "read" : "reads")"
                    } else if let cmd = commands.first {
                        summaryLabel = "EXPLORE · \(ReplayLogic.shortLabel(cmd, maxLen: 22))"
                    } else {
                        summaryLabel = "EXPLORE · \(stepCount) \(stepCount == 1 ? "step" : "steps")"
                    }
                case .gateWait:
                    if let gate = gateToolName {
                        summaryLabel = "WAIT · \(ReplayLogic.shortLabel(gate, maxLen: 20))"
                    } else if let lbl = firstLabel {
                        summaryLabel = "WAIT · \(ReplayLogic.shortLabel(lbl, maxLen: 20))"
                    } else {
                        let dur = max(0, endSec - startSec)
                        summaryLabel = dur > 0 ? "WAIT · \(ReplayLogic.formatClock(dur))" : "WAIT"
                    }
                }

                return ReplayEpisode(
                    id: "ep-\(index)-\(kind.rawValue)",
                    kind: kind,
                    startSec: startSec,
                    endSec: max(startSec, endSec),
                    segmentCount: segmentCount,
                    stepCount: stepCount,
                    errorCount: errorCount,
                    estimatedCostUSD: estimatedCostUSD,
                    summaryLabel: summaryLabel,
                    digest: digest
                )
            }
        }

        var episodes: [ReplayEpisode] = []
        episodes.reserveCapacity(max(1, segments.count / 2))
        var current: EpisodeAccum?

        for seg in segments {
            let kind = classifyEpisodeKind(seg)
            if var acc = current, acc.kind == kind, (seg.startSec - acc.endSec) <= episodeMergeGapSec {
                acc.absorb(seg)
                current = acc
            } else {
                if let finished = current {
                    episodes.append(finished.finalize(index: episodes.count))
                }
                var next = EpisodeAccum(kind: kind, startSec: seg.startSec, endSec: max(seg.startSec, seg.endSec))
                next.absorb(seg)
                current = next
            }
        }
        if let finished = current {
            episodes.append(finished.finalize(index: episodes.count))
        }
        return episodes
    }

    private static func forEachJSONLLine(_ text: String, _ body: ([String: Any]) -> Void) {
        guard !text.isEmpty else { return }
        for raw in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: true) {
            var (s, e) = (raw.startIndex, raw.endIndex)
            while s < e && raw[s] <= 0x20 { s = raw.index(after: s) }
            while e > s && raw[raw.index(before: e)] <= 0x20 { e = raw.index(before: e) }
            if s < e, raw[s] == 0x7B, let obj = CoreKit.jsonDict(Data(raw[s..<e])) { body(obj) }
        }
    }

    // MARK: - Pure Privacy Sanitizers (Step Digest & Session Title)

    private static let maxSanitizedPathChars = 64
    private static let maxSanitizedCommandChars = 44
    private static let maxSanitizedTitleChars = 72
    private static let maxDigestEditedFiles = 12
    private static let maxDigestReadFiles = 12
    private static let maxDigestCommands = 8

    private static let editToolNames: Set<String> = [
        "edit_file", "write_file", "write_to_file", "replace_file_content", "multi_replace_file_content",
    ]
    private static let readToolNames: Set<String> = [
        "read_file", "view_file", "view_file_outline", "view_code_item",
        "grep_search", "find_by_name", "list_dir",
    ]
    private static let inlineCodeFlags: Set<String> = [
        "-c", "-e", "-lc", "-cl", "-ec", "-ce", "--eval", "--command",
    ]
    private static let secretLongFlags: Set<String> = [
        "--token", "--password", "--passwd", "--secret", "--api-key", "--apikey",
        "--auth", "--authorization", "--header", "--cookie", "--bearer",
        "--access-token", "--refresh-token", "--client-secret", "--user", "--proxy-user",
    ]
    private static let secretShortFlags: Set<String> = ["-H", "-u", "-p", "-b", "-U"]
    private static let secretTokenPrefixes = [
        "sk-", "ghp_", "gho_", "ghs_", "ghu_", "github_pat_", "AIza", "ya29.",
        "xoxb-", "xoxp-", "AKIA", "glpat-", "npm_",
    ]
    private static let unsafeWorkspaceRoots: Set<String> = [
        "/", "/Users", "/home", "/private", "/private/var", "/private/var/folders", "/var/folders",
    ]

    private static func hasControlScalar(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    private static func decodeFileURI(_ raw: String) -> String? {
        let low = raw.lowercased()
        guard low.hasPrefix("file://") else { return raw }
        if low.contains("%00") { return nil }
        if let url = URL(string: raw), url.isFileURL {
            if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" { return nil }
            return url.path
        }
        var rest = String(raw.dropFirst(7))
        if rest.lowercased().hasPrefix("localhost/") {
            rest = String(rest.dropFirst(9))
        }
        guard rest.hasPrefix("/"), let decoded = rest.removingPercentEncoding else { return nil }
        return decoded
    }

    private static func collapseSlashes(_ s: String) -> String {
        guard s.contains("//") else { return s }
        var out = String()
        out.reserveCapacity(s.count)
        var prevSlash = false
        for ch in s {
            if ch == "/" {
                if !prevSlash { out.append(ch) }
                prevSlash = true
            } else {
                out.append(ch)
                prevSlash = false
            }
        }
        return out
    }

    private static func normalizeDirPrefix(_ raw: String?, homeNormalized: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty, !hasControlScalar(trimmed),
              var decoded = decodeFileURI(trimmed), !hasControlScalar(decoded) else { return nil }
        if let home = homeNormalized, !home.isEmpty {
            if decoded == "~" { decoded = home }
            else if decoded.hasPrefix("~/") { decoded = home + String(decoded.dropFirst(1)) }
        }
        decoded = collapseSlashes(decoded)
        while decoded.count > 1 && decoded.hasSuffix("/") { decoded.removeLast() }
        return decoded.isEmpty ? nil : decoded
    }

    private static func isBareUserRootComponents(_ comps: [String]) -> Bool {
        guard !comps.isEmpty else { return true }
        let c0 = comps[0].lowercased()
        if (c0 == "users" || c0 == "home") && comps.count <= 2 { return true }
        if comps.count == 1 && (c0 == "~" || c0 == "." || c0 == "..") { return true }
        if comps.count == 2 && c0 == "private" && comps[1].lowercased() == "var" { return true }
        if comps.count <= 3 && c0 == "private" && comps[1].lowercased() == "var" && comps[2].lowercased() == "folders" { return true }
        return false
    }

    private static func containsSensitiveComponentSequence(_ comps: [String]) -> Bool {
        for i in comps.indices {
            let low = comps[i].lowercased()
            if (low == "users" || low == "home") && i + 1 < comps.count { return true }
            if low == "folders" && i >= 1 && comps[i - 1].lowercased() == "var" { return true }
            if low == "~" || comps[i].hasPrefix("~/") { return true }
        }
        return false
    }

    private static func safeBasename(fromComponents comps: [String], homeUserLower: String?) -> String? {
        guard !isBareUserRootComponents(comps) else { return nil }
        for idx in comps.indices.reversed() {
            let part = comps[idx].trimmingCharacters(in: CharacterSet(charactersIn: " "))
            if part.isEmpty || part == "." || part == ".." || part == "~" { continue }
            // Never return the username segment immediately following /Users or /home.
            if idx >= 1 {
                let prev = comps[idx - 1].lowercased()
                if prev == "users" || prev == "home" { return nil }
            }
            if let hu = homeUserLower, !hu.isEmpty, part.lowercased() == hu, idx <= 1 { return nil }
            return part
        }
        return nil
    }

    private static func capString(_ s: String, maxLen: Int) -> String {
        guard s.count > maxLen, maxLen >= 1 else { return s }
        return maxLen == 1 ? "…" : String(s.prefix(maxLen - 1)) + "…"
    }

    public static func resolveWorkspaceDisplayName(_ rawPath: String, homeDir: String) -> String {
        var p = CoreKit.trim(rawPath)
        if p.lowercased().hasPrefix("file://"), let decoded = decodeFileURI(p) {
            p = CoreKit.trim(decoded)
        }
        p = collapseSlashes(p)
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        if p.isEmpty { return "unknown" }
        var hs = CoreKit.trim(homeDir)
        hs = collapseSlashes(hs)
        while hs.count > 1 && hs.hasSuffix("/") { hs.removeLast() }
        if p == hs || p == "~" { return "~" }
        if !hs.isEmpty && p.hasPrefix(hs + "/") {
            p = "~" + String(p.dropFirst(hs.count))
        }
        if let slash = p.lastIndex(of: "/") {
            let base = CoreKit.trim(String(p[p.index(after: slash)...]))
            if !base.isEmpty { return base }
        }
        return p
    }

    public static func sanitizeFilePath(_ raw: String, workspacePath: String? = nil, homeDir: String? = nil) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !trimmed.isEmpty, !hasControlScalar(trimmed) else { return nil }
        if trimmed.contains("://") && !trimmed.lowercased().hasPrefix("file://") { return nil }
        guard var path = decodeFileURI(trimmed), !path.isEmpty, !hasControlScalar(path) else { return nil }

        let homeNorm = normalizeDirPrefix(homeDir, homeNormalized: nil)
        let wsNorm = normalizeDirPrefix(workspacePath, homeNormalized: homeNorm)
        let homeUserLower: String? = homeNorm.flatMap { h in
            let hc = h.split(separator: "/").map(String.init)
            guard hc.count >= 2 else { return nil }
            let c0 = hc[0].lowercased()
            return (c0 == "users" || c0 == "home") ? hc[1].lowercased() : nil
        }

        let originallyTilde = (path == "~" || path.hasPrefix("~/"))
        if let home = homeNorm, originallyTilde {
            path = path == "~" ? home : (home + String(path.dropFirst(1)))
        }
        path = collapseSlashes(path)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, path != "/", path != "~", path != ".", path != ".." else { return nil }
        if let home = homeNorm, path == home { return nil }

        let isAbsolute = path.hasPrefix("/")
        let rawComps = path.split(separator: "/").map(String.init)
        guard !rawComps.isEmpty else { return nil }
        let hasTraversal = rawComps.contains("..")

        // Try clean workspace-relative path first (only when no `..` traversal and safe workspace root).
        if !hasTraversal, let ws = wsNorm, !unsafeWorkspaceRoots.contains(ws), path.hasPrefix(ws + "/") {
            let relRaw = String(path.dropFirst(ws.count + 1))
            let relComps = relRaw.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." }
            if !relComps.isEmpty && !relComps.contains("..") && !containsSensitiveComponentSequence(relComps) {
                let rel = relComps.joined(separator: "/")
                if !rel.hasPrefix("/") && !rel.hasPrefix("~") {
                    if rel.count <= maxSanitizedPathChars { return rel }
                    if let base = relComps.last, !base.isEmpty {
                        return capString(base, maxLen: maxSanitizedPathChars)
                    }
                }
            }
        }

        // Clean relative path (no leading `/`, no `~`, no `..`, no sensitive path prefixes).
        if !isAbsolute && !originallyTilde && !hasTraversal && !containsSensitiveComponentSequence(rawComps) {
            let cleanComps = rawComps.filter { !$0.isEmpty && $0 != "." }
            guard !cleanComps.isEmpty else { return nil }
            let clean = cleanComps.joined(separator: "/")
            if clean.count <= maxSanitizedPathChars { return clean }
            if let base = cleanComps.last, !base.isEmpty {
                return capString(base, maxLen: maxSanitizedPathChars)
            }
            return nil
        }

        // Absolute, tilde, traversal, or sensitive path -> emit safe basename only.
        guard let base = safeBasename(fromComponents: rawComps, homeUserLower: homeUserLower),
              !hasControlScalar(base), !base.contains(".."), !base.hasPrefix("~"), !base.hasPrefix("/") else {
            return nil
        }
        return capString(base, maxLen: maxSanitizedPathChars)
    }

    private enum ShellTok: Equatable {
        case word(String, startsQuoted: Bool, hasSub: Bool)
        case sep(String) // "&&", ";", "\n"
        case hardStop    // "|", "||", ">", ">>", "<", "<<", "`", "$("
    }

    private static func lexShellHead(_ raw: String) -> [ShellTok] {
        var tokens: [ShellTok] = []
        let chars = Array(raw)
        let n = chars.count
        var i = 0

        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" }
        func isDigitsOnly(_ s: String) -> Bool { !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber } }

        while i < n && tokens.count < 48 {
            let ch = chars[i]
            if isSpace(ch) { i += 1; continue }
            if ch == "\n" || ch == "\r" {
                tokens.append(.sep("\n"))
                i += 1
                continue
            }
            if ch == "#" {
                while i < n && chars[i] != "\n" && chars[i] != "\r" { i += 1 }
                continue
            }
            if ch == ";" { tokens.append(.sep(";")); i += 1; continue }
            if ch == "&" {
                if i + 1 < n && chars[i + 1] == "&" { tokens.append(.sep("&&")); i += 2 }
                else { tokens.append(.hardStop); i += 1 }
                continue
            }
            if ch == "|" {
                tokens.append(.hardStop)
                i += (i + 1 < n && chars[i + 1] == "|") ? 2 : 1
                continue
            }
            if ch == ">" || ch == "<" {
                tokens.append(.hardStop)
                i += (i + 1 < n && chars[i + 1] == ch) ? 2 : 1
                continue
            }
            if ch == "`" { tokens.append(.hardStop); i += 1; continue }
            if ch == "$" && i + 1 < n && chars[i + 1] == "(" { tokens.append(.hardStop); i += 2; continue }

            var buf = String()
            let startsQuoted = (ch == "'" || ch == "\"")
            var wasQuoted = startsQuoted
            var hasSub = false
            while i < n {
                let c = chars[i]
                if isSpace(c) || c == "\n" || c == "\r" || c == ";" || c == "|" || c == "&" { break }
                if c == ">" || c == "<" {
                    if !wasQuoted && isDigitsOnly(buf) {
                        buf = ""
                        tokens.append(.hardStop)
                        i += (i + 1 < n && chars[i + 1] == c) ? 2 : 1
                    }
                    break
                }
                if c == "`" { hasSub = true; break }
                if c == "$" && i + 1 < n && chars[i + 1] == "(" { hasSub = true; break }
                if c == "'" {
                    wasQuoted = true
                    i += 1
                    while i < n && chars[i] != "'" {
                        buf.append(chars[i])
                        i += 1
                    }
                    if i < n { i += 1 }
                } else if c == "\"" {
                    wasQuoted = true
                    i += 1
                    while i < n && chars[i] != "\"" {
                        let dc = chars[i]
                        if dc == "\\" && i + 1 < n {
                            buf.append(chars[i + 1])
                            i += 2
                        } else if dc == "`" || (dc == "$" && i + 1 < n && chars[i + 1] == "(") {
                            hasSub = true
                            i += (dc == "$") ? 2 : 1
                        } else {
                            buf.append(dc)
                            i += 1
                        }
                    }
                    if i < n { i += 1 }
                } else if c == "\\" && i + 1 < n {
                    buf.append(chars[i + 1])
                    i += 2
                } else {
                    buf.append(c)
                    i += 1
                }
            }
            if !buf.isEmpty || wasQuoted {
                tokens.append(.word(buf, startsQuoted: startsQuoted, hasSub: hasSub))
            }
            if hasSub && i < n && (chars[i] == "`" || chars[i] == "$") {
                tokens.append(.hardStop)
                i += (chars[i] == "$") ? 2 : 1
            }
        }
        return tokens
    }

    private static func isShellAssignment(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq > word.startIndex else { return false }
        let name = word[..<eq]
        guard let first = name.first, first.isASCII && (first.isLetter || first == "_") else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
    }

    private static func containsSecretValue(_ tok: String) -> Bool {
        if tok.contains("=") || tok.contains("://") || tok.contains("`") || tok.contains("$(") || tok.contains("${") { return true }
        let low = tok.lowercased()
        if low.contains("bearer") { return true }
        for pref in secretTokenPrefixes where tok.contains(pref) { return true }
        if tok.contains("@") && tok.contains(":") { return true }
        return false
    }

    private static func sanitizeCommandToken(_ tok: String, isExecutable: Bool) -> String? {
        let t = tok.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard !t.isEmpty, !hasControlScalar(t), !containsSecretValue(t) else { return nil }
        if t.contains("/") || t.hasPrefix("~") || t.contains("..") {
            guard let clean = sanitizeFilePath(t), !clean.contains(" ") else { return nil }
            return clean
        }
        if !isExecutable && t.contains(" ") { return nil }
        if isExecutable && (t.contains(" ") || t.hasPrefix("-")) { return nil }
        // Drop long opaque secret-like tokens (>= 32 chars without path/extension separators).
        if !isExecutable && t.count >= 32 && !t.contains("/") && !t.contains(".") && !t.hasPrefix("--") {
            return nil
        }
        return t
    }

    public static func sanitizeCommandHead(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.unicodeScalars.contains(where: { v in
            let c = v.value
            return (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D) || c == 0x7F
        }) { return nil }

        let tokens = lexShellHead(trimmed)
        guard !tokens.isEmpty else { return nil }

        var idx = 0
        func skipToNextSep() -> Bool {
            while idx < tokens.count {
                if case .sep = tokens[idx] { idx += 1; return true }
                if case .hardStop = tokens[idx] { return false }
                idx += 1
            }
            return false
        }

        // Skip leading `cd <dir> &&`, `export K=V &&`, `unset ... &&`, `KEY=VALUE`, and `env K=V`.
        var guardLoops = 0
        while idx < tokens.count && guardLoops < 32 {
            guardLoops += 1
            switch tokens[idx] {
            case .sep:
                idx += 1
                continue
            case .hardStop:
                return nil
            case .word(let w, let quoted, _):
                let baseCmd = w.contains("/") ? (w.split(separator: "/").last.map(String.init) ?? w) : w
                if !quoted && (baseCmd == "cd" || baseCmd == "pushd" || baseCmd == "export" || baseCmd == "unset") {
                    guard skipToNextSep() else { return nil }
                    continue
                }
                if !quoted && isShellAssignment(w) {
                    idx += 1
                    continue
                }
                if !quoted && baseCmd == "env" {
                    idx += 1
                    while idx < tokens.count {
                        guard case .word(let ew, let eq, _) = tokens[idx] else { break }
                        if !eq && (ew == "-u" || ew == "--unset") {
                            idx += 2
                            continue
                        }
                        if !eq && (ew.hasPrefix("-") || isShellAssignment(ew)) {
                            idx += 1
                            continue
                        }
                        break
                    }
                    continue
                }
            }
            break
        }

        guard idx < tokens.count, case .word(let execRaw, _, let execHasSub) = tokens[idx], !execHasSub else {
            return nil
        }
        guard let execClean = sanitizeCommandToken(execRaw, isExecutable: true) else { return nil }
        idx += 1

        var resultParts = [execClean]
        while idx < tokens.count && resultParts.count < 3 {
            switch tokens[idx] {
            case .sep, .hardStop:
                idx = tokens.count
            case .word(let w, let quoted, let hasSub):
                if hasSub {
                    idx = tokens.count
                    break
                }
                let low = w.lowercased()
                if !quoted && inlineCodeFlags.contains(low) {
                    idx = tokens.count
                    break
                }
                // Secret-bearing flags consuming the next argument token.
                if !quoted && (secretLongFlags.contains(low) || secretShortFlags.contains(w)) {
                    idx += 2
                    continue
                }
                if !quoted && w.hasPrefix("--") && secretLongFlags.contains(where: { low.hasPrefix($0 + "=") }) {
                    idx += 1
                    continue
                }
                if !quoted && !w.hasPrefix("--") && w.count > 2 && secretShortFlags.contains(String(w.prefix(2))) {
                    idx += 1
                    continue
                }
                if containsSecretValue(w) {
                    idx += 1
                    continue
                }
                if let cleanArg = sanitizeCommandToken(w, isExecutable: false) {
                    resultParts.append(cleanArg)
                }
                idx += 1
            }
        }

        let joined = capString(resultParts.joined(separator: " "), maxLen: maxSanitizedCommandChars)
        let jLow = joined.lowercased()
        guard !joined.isEmpty, !hasControlScalar(joined),
              !jLow.contains("/users/"), !jLow.contains("/home/"), !jLow.contains("/private/var/folders/"),
              !joined.contains("~/"), !containsSecretValue(joined) else {
            return nil
        }
        return joined
    }

    private static func containsWordToken(_ haystack: String, _ needle: String) -> Bool {
        let h = Array(haystack.utf8), n = Array(needle.utf8)
        guard !n.isEmpty, h.count >= n.count else { return false }
        func isWordByte(_ b: UInt8) -> Bool {
            (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 45 || b == 95
        }
        var i = 0
        while i <= h.count - n.count {
            var match = true
            for j in 0..<n.count where h[i + j] != n[j] { match = false; break }
            if match {
                let leftOK = (i == 0) || !isWordByte(h[i - 1])
                let rightOK = (i + n.count == h.count) || !isWordByte(h[i + n.count])
                if leftOK && rightOK { return true }
            }
            i += 1
        }
        return false
    }

    public static func sanitizeErrorCategory(_ raw: String?) -> String? {
        guard let trimmed = CoreKit.nonEmpty(raw) else { return nil }
        let low = trimmed.lowercased()

        if low.contains("rate limit") || low.contains("rate_limit") || low.contains("too many requests")
            || low.contains("resource_exhausted") || low.contains("quota exceeded") || containsWordToken(low, "429") {
            return "HTTP 429"
        }
        if low.contains("5xx") || low.contains("internal server error") || low.contains("bad gateway")
            || low.contains("service unavailable") || low.contains("overloaded")
            || ["500", "501", "502", "503", "504", "507", "508", "520", "521", "522", "523", "524", "525", "526"].contains(where: { containsWordToken(low, $0) }) {
            return "HTTP 5XX"
        }
        if low.contains("4xx") || low.contains("bad request") || low.contains("unprocessable")
            || low.contains("unauthorized") || low.contains("forbidden")
            || ["400", "401", "402", "403", "404", "405", "408", "409", "410", "413", "415", "422"].contains(where: { containsWordToken(low, $0) }) {
            return "HTTP 4XX"
        }
        if low.contains("timeout") || low.contains("timed out") || low.contains("timed_out")
            || low.contains("time out") || low.contains("deadline_exceeded") || low.contains("deadline exceeded")
            || low.contains("etimedout") {
            return "TIMEOUT"
        }
        if low.contains("permission") || low.contains("eperm") || low.contains("eacces")
            || low.contains("access denied") || low.contains("not permitted") || low.contains("unauthenticated")
            || low.contains("denied") {
            return "PERMISSION"
        }
        if low.contains("not found") || low.contains("not_found") || low.contains("enoent")
            || low.contains("no such file") || low.contains("does not exist") || low.contains("missing file") {
            return "NOT_FOUND"
        }
        if low.contains("exit_error") || low.contains("exit code") || low.contains("exit status")
            || low.contains("exited with") || low.contains("non-zero") || low.contains("nonzero")
            || low.contains("command failed") || low.contains("return code") || low.contains("returncode")
            || low.contains("sigkill") || low.contains("sigterm") || low.contains("sigsegv") {
            return "EXIT_ERROR"
        }
        return "STEP_ERROR"
    }

    private static func isTitlePathDelimiter(_ ch: Character) -> Bool {
        if ch.isWhitespace || ch.isNewline { return true }
        switch ch {
        case "\"", "'", "`", ")", "]", "}", ",", ";", ">", "<",
             "，", "。", "）", "】", "、", "：", "；", "「", "」", "《", "》", "！", "？":
            return true
        default:
            return false
        }
    }

    public static func sanitizeSessionTitle(_ raw: String, homeDir: String? = nil) -> String {
        guard !raw.isEmpty else { return "" }
        var cleaned = String()
        cleaned.reserveCapacity(min(raw.count, 256))
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v == 0x09 || v == 0x0A || v == 0x0D {
                cleaned.append(" ")
            } else if v < 0x20 || v == 0x7F {
                continue
            } else {
                cleaned.unicodeScalars.append(scalar)
            }
        }

        let homeNorm = normalizeDirPrefix(homeDir, homeNormalized: nil)
        let prefixes: [String] = {
            var list = ["file:///users/", "file:///home/", "file:///private/var/folders/",
                        "/users/", "/home/", "/private/var/folders/", "/var/folders/"]
            if let h = homeNorm, h.count > 1, !unsafeWorkspaceRoots.contains(h) {
                let hl = h.lowercased()
                list.insert("file://" + hl, at: 0)
                list.insert(hl, at: 1)
            }
            return list
        }()

        func hasASCIIPrefixCaseInsensitive(_ slice: Substring, _ lowerPrefix: String) -> String.Index? {
            var si = slice.startIndex
            var pi = lowerPrefix.startIndex
            while pi < lowerPrefix.endIndex {
                guard si < slice.endIndex else { return nil }
                let sc = slice[si], pc = lowerPrefix[pi]
                if sc != pc && sc.lowercased() != String(pc) { return nil }
                si = slice.index(after: si)
                pi = lowerPrefix.index(after: pi)
            }
            return si
        }

        var out = String()
        out.reserveCapacity(min(cleaned.count, 160))
        var i = cleaned.startIndex
        while i < cleaned.endIndex {
            var match: (pref: String, after: String.Index)?
            for pref in prefixes {
                if let after = hasASCIIPrefixCaseInsensitive(cleaned[i...], pref) {
                    match = (pref, after)
                    break
                }
            }
            if let (pref, afterPref) = match {
                // Only match bare home prefix at boundary (`/` or delimiter or end).
                let boundaryOK = pref.hasSuffix("/") || afterPref == cleaned.endIndex
                    || cleaned[afterPref] == "/" || isTitlePathDelimiter(cleaned[afterPref])
                if boundaryOK {
                    var j = afterPref
                    while j < cleaned.endIndex && !isTitlePathDelimiter(cleaned[j]) {
                        j = cleaned.index(after: j)
                    }
                    let token = String(cleaned[i..<j])
                    let decoded = decodeFileURI(token) ?? token
                    var norm = collapseSlashes(decoded)
                    while norm.count > 1 && norm.hasSuffix("/") { norm.removeLast() }
                    let comps = norm.split(separator: "/").map(String.init)
                    if let h = homeNorm, norm.lowercased() == h.lowercased() {
                        out.append("~")
                    } else if isBareUserRootComponents(comps) {
                        out.append("~")
                    } else if let base = sanitizeFilePath(token, workspacePath: nil, homeDir: homeNorm) {
                        out.append(base)
                    } else {
                        out.append("~")
                    }
                    i = j
                    continue
                }
            }
            out.append(cleaned[i])
            i = cleaned.index(after: i)
        }

        let rawTokens = out.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        var safeTokens: [String] = []
        safeTokens.reserveCapacity(rawTokens.count)
        var redactNext = false
        for tok in rawTokens {
            if redactNext {
                redactNext = false
                continue
            }
            let lower = tok.lowercased()
            if lower == "bearer" {
                redactNext = true
                continue
            }
            let stripped = tok.trimmingCharacters(in: CharacterSet(charactersIn: "\"'(),;[]{}<>"))
            if stripped.hasPrefix("sk-") || stripped.hasPrefix("ghp_") || stripped.hasPrefix("gho_")
                || stripped.hasPrefix("AIza") || stripped.hasPrefix("ya29.")
                || lower.hasPrefix("password=") || lower.hasPrefix("token=") || lower.hasPrefix("api_key=") {
                continue
            }
            safeTokens.append(tok)
        }
        let collapsed = safeTokens.joined(separator: " ")
        return capString(collapsed, maxLen: maxSanitizedTitleChars)
    }

    private static func appendUnique(_ value: String?, to array: inout [String], seen: inout Set<String>, limit: Int) {
        guard let v = value, !v.isEmpty, array.count < limit, seen.insert(v).inserted else { return }
        array.append(v)
    }

    private static func preferErrorCategory(_ current: String?, _ incoming: String?) -> String? {
        guard let inc = CoreKit.nonEmpty(incoming) else { return current }
        guard let cur = CoreKit.nonEmpty(current) else { return inc }
        if cur == "STEP_ERROR" && inc != "STEP_ERROR" { return inc }
        return cur
    }

    private static func extractTranscriptErrorHint(from obj: [String: Any]) -> String? {
        if let code = obj["status_code"] as? Int, (400...599).contains(code) { return "HTTP \(code)" }
        if let s = CoreKit.nonEmptyStr(obj, "error_category", "error_code", "error_message", "error") { return s }
        if let errDict = CoreKit.dict(obj, "error") {
            if let code = errDict["code"] as? Int, (400...599).contains(code) { return "HTTP \(code)" }
            if let code = errDict["status_code"] as? Int, (400...599).contains(code) { return "HTTP \(code)" }
            if let s = CoreKit.nonEmptyStr(errDict, "status", "code", "type", "category", "message", "error") { return s }
        }
        return CoreKit.nonEmptyStr(obj, "message", "content")
    }

    public static func parseTranscriptSteps(
        jsonlText: String,
        workspacePath: String? = nil,
        homeDir: String? = nil
    ) -> [ReplayRawStep] {
        var (steps, fallbackIdx) = ([ReplayRawStep](), 0)
        forEachJSONLLine(jsonlText) { obj in
            guard let ts = AppDate.parseISO8601(CoreKit.str(obj, "created_at", "timestamp"))?.timeIntervalSince1970, ts > 0 else { return }
            let stepIndex = (obj["step_index"] as? Int) ?? fallbackIdx
            fallbackIdx += 1
            let stepType = CoreKit.nonEmpty(obj["type"] as? String)?.uppercased() ?? "UNKNOWN"
            let stepStatus = CoreKit.nonEmpty(obj["status"] as? String)?.uppercased() ?? "UNKNOWN"
            var (tools, wfDescs, subTargets) = ([String](), [String](), [String]())
            var (edited, read, cmds) = ([String](), [String](), [String]())
            var (seenEdited, seenRead, seenCmds) = (Set<String>(), Set<String>(), Set<String>())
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
                if editToolNames.contains(name),
                   let p = CoreKit.nonEmptyStr(args, "Path", "path", "TargetFile", "target_file", "AbsolutePath", "absolute_path", "DirectoryPath", "directory_path", "SearchPath", "search_path", "FilePath", "file_path") {
                    appendUnique(sanitizeFilePath(p, workspacePath: workspacePath, homeDir: homeDir), to: &edited, seen: &seenEdited, limit: maxDigestEditedFiles)
                } else if readToolNames.contains(name),
                          let p = CoreKit.nonEmptyStr(args, "Path", "path", "TargetFile", "target_file", "AbsolutePath", "absolute_path", "DirectoryPath", "directory_path", "SearchPath", "search_path", "FilePath", "file_path") {
                    appendUnique(sanitizeFilePath(p, workspacePath: workspacePath, homeDir: homeDir), to: &read, seen: &seenRead, limit: maxDigestReadFiles)
                } else if name == "run_command",
                          let cmd = CoreKit.nonEmptyStr(args, "CommandLine", "command_line", "command", "cmd") {
                    appendUnique(sanitizeCommandHead(cmd), to: &cmds, seen: &seenCmds, limit: maxDigestCommands)
                }
            }
            let errCat: String? = (stepType == "ERROR_MESSAGE" || stepType == "ERROR" || stepStatus == "ERROR")
                ? (sanitizeErrorCategory(extractTranscriptErrorHint(from: obj)) ?? "STEP_ERROR")
                : nil
            let gateTool: String? = (stepStatus == "WAITING")
                ? normalizeToolName(CoreKit.nonEmptyStr(obj, "waiting_tool_name", "waiting_tool", "tool_name") ?? tools.last)
                : nil
            steps.append(ReplayRawStep(
                stepIndex: stepIndex, timestamp: ts,
                type: stepType, status: stepStatus,
                model: CoreKit.nonEmpty(obj["model"] as? String),
                inputTokens: max(0, obj["input_tokens"] as? Int ?? 0),
                cacheReadTokens: max(0, (obj["cache_read_tokens"] as? Int) ?? (obj["cache_read"] as? Int) ?? 0),
                cacheWriteTokens: max(0, (obj["cache_write_tokens"] as? Int) ?? (obj["cache_write"] as? Int) ?? 0),
                outputTokens: max(0, obj["output_tokens"] as? Int ?? 0),
                toolNames: tools, workflowDescriptions: wfDescs, subagentTargets: subTargets,
                editedFiles: edited, readFiles: read, commands: cmds,
                errorCategory: errCat, gateToolName: gateTool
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

    private static func rates(for modelClass: ModelClass) -> (Double, Double, Double, Double) {
        switch modelClass {
        case .carbon, .argon: (4.00, 0.20, 5.00, 20.00)
        case .neon:           (3.00, 0.15, 3.75, 15.00)
        case .hydrogen:       (1.50, 0.075, 1.875, 7.50)
        case .flash:          (1.50, 0.15, 1.875, 7.50)
        case .claude:         (3.00, 0.30, 3.75, 15.00)
        case .other:          (0.15, 0.0375, 0.1875, 0.60)
        }
    }

    public static func estimateStepCostUSD(
        modelClass: ModelClass, inputTokens: Int, cacheReadTokens: Int, cacheWriteTokens: Int, outputTokens: Int,
        model: String? = nil
    ) -> Double {
        let r: (Double, Double, Double, Double)
        if let raw = CoreKit.nonEmpty(model)?.lowercased() {
            if raw.contains("claude-opus-5-5") || raw.contains("opus-5-5") || raw.contains("opus 5.5") {
                r = (4.00, 0.20, 5.00, 20.00)
            } else if raw.contains("claude-opus") || raw.contains("opus") {
                r = (5.00, 0.50, 6.25, 25.00)
            } else if raw.contains("claude-haiku") || raw.contains("haiku") {
                r = (1.00, 0.10, 1.25, 5.00)
            } else {
                r = rates(for: modelClass)
            }
        } else {
            r = rates(for: modelClass)
        }
        return (Double(max(0, inputTokens)) * r.0 + Double(max(0, cacheReadTokens)) * r.1
            + Double(max(0, cacheWriteTokens)) * r.2 + Double(max(0, outputTokens)) * r.3) / 1_000_000.0
    }

    // MARK: - Pure SQLite Step / GenMetadata Wire Decoder & Phase Anatomy

    private static let maxValidEpochSeconds: Int64 = 4_102_444_800 // 2100-01-01T00:00:00Z
    private static let maxPhaseSpanSeconds = 86_400.0
    private static let maxToolStringBytes = 256

    public static func sqliteStepTypeName(_ code: Int) -> String {
        switch code {
        case 14: "USER_INPUT"
        case 15: "PLANNER_RESPONSE"
        case 17: "ERROR_MESSAGE"
        case 23: "CHECKPOINT"
        case 101: "SYSTEM_MESSAGE"
        case 132: "GENERIC"
        default: "STEP_\(code)"
        }
    }

    public static func sqliteStatusName(_ code: Int) -> String {
        switch code {
        case 1: "PENDING"
        case 2: "RUNNING"
        case 3: "DONE"
        case 4: "INVALID"
        case 5: "CLEARED"
        case 6: "CANCELED"
        case 7: "ERROR"
        case 8: "GENERATING"
        case 9: "WAITING"
        default: "UNKNOWN"
        }
    }

    public static func modelName(forEnum enumCode: Int) -> String? {
        switch enumCode {
        case 1320: "gemini-3.8-flash"
        case 1322: "gemini-3.8-flash-tiered"
        case 1401: "claude-opus-5-5-medium"
        case 1402: "claude-opus-5-5-high"
        case 1427, 1437, 1438: "gemini-4-carbon"
        case 1525, 1526: "gemini-4-hydrogen"
        case 1530: "gemini-4-hydrogen-tiered-high"
        case 1531: "gemini-4-hydrogen-tiered-xhigh"
        case 1532, 1533, 1535: "gemini-4-neon"
        case 1537: "gemini-pro-orchestrator-neon"
        case 1667: "gemini-pro-orchestrator"
        case 1669: "gemini-flash-worker-agy"
        default: nil
        }
    }

    private static func normalizeToolName(_ raw: String?) -> String? {
        guard let trimmed = CoreKit.nonEmpty(raw) else { return nil }
        let stripped = trimmed.hasPrefix("default_api:") ? String(trimmed.dropFirst(12)) : trimmed
        return CoreKit.nonEmpty(stripped)
    }

    @inline(__always)
    private static func pbReadVarint(_ buf: UnsafeRawBufferPointer, cursor: inout Int, end: Int) -> UInt64? {
        guard cursor < end else { return nil }
        let b0 = buf[cursor]
        if b0 < 0x80 {
            cursor &+= 1
            return UInt64(b0)
        }
        var res = UInt64(b0 & 0x7F)
        var shift: UInt64 = 7
        cursor &+= 1
        while cursor < end {
            let b = buf[cursor]
            cursor &+= 1
            if shift == 63 && b > 1 { return nil }
            res |= UInt64(b & 0x7F) << shift
            if (b & 0x80) == 0 { return res }
            shift &+= 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    @inline(__always)
    private static func pbReadTag(_ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> (f: UInt64, w: UInt64)? {
        guard let tag = pbReadVarint(buf, cursor: &c, end: end) else { return nil }
        let f = tag >> 3
        return f > 0 ? (f, tag & 0x07) : nil
    }

    @inline(__always)
    private static func pbReadLen(_ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> (Int, Int)? {
        guard let len = pbReadVarint(buf, cursor: &c, end: end), len <= UInt64(end &- c) else { return nil }
        let s = c
        c &+= Int(len)
        return (s, c)
    }

    @inline(__always)
    private static func pbSkipField(_ w: UInt64, _ buf: UnsafeRawBufferPointer, _ c: inout Int, _ end: Int) -> Bool {
        switch w {
        case 0: return pbReadVarint(buf, cursor: &c, end: end) != nil
        case 1: guard end &- c >= 8 else { return false }; c &+= 8; return true
        case 2: return pbReadLen(buf, &c, end) != nil
        case 5: guard end &- c >= 4 else { return false }; c &+= 4; return true
        default: return false
        }
    }

    @inline(__always)
    private static func pbClampNonNeg(_ raw: UInt64) -> Int {
        let s = Int64(bitPattern: raw)
        return s <= 0 ? 0 : (s >= Int64(Int.max) ? Int.max : Int(s))
    }

    private static func pbUTF8String(_ buf: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> String? {
        let count = end &- start
        guard count > 0, count <= maxToolStringBytes, let base = buf.baseAddress else { return nil }
        let slice = UnsafeBufferPointer(start: base.advanced(by: start).assumingMemoryBound(to: UInt8.self), count: count)
        guard let s = String(bytes: slice, encoding: .utf8) else { return nil }
        let ok = s.unicodeScalars.allSatisfy { v in
            let code = v.value
            return !((code < 0x20 && code != 0x09 && code != 0x0A && code != 0x0D) || code == 0x7F)
        }
        return ok ? CoreKit.nonEmpty(s) : nil
    }

    private static func pbParseTimestamp(_ buf: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> Double? {
        var c = start, seconds: Int64 = 0, nanos: Int64 = 0, sawSec = false
        while c < end {
            guard let (f, w) = pbReadTag(buf, &c, end) else { return nil }
            if f == 1 && w == 0 {
                guard let v = pbReadVarint(buf, cursor: &c, end: end) else { return nil }
                seconds = Int64(bitPattern: v)
                sawSec = true
            } else if f == 2 && w == 0 {
                guard let v = pbReadVarint(buf, cursor: &c, end: end) else { return nil }
                nanos = Int64(bitPattern: v)
            } else if !pbSkipField(w, buf, &c, end) { return nil }
        }
        guard sawSec, seconds > 0, seconds < maxValidEpochSeconds, nanos >= 0, nanos < 1_000_000_000 else { return nil }
        let ts = Double(seconds) + Double(nanos) * 1e-9
        return ts.isFinite ? ts : nil
    }

    private static func pbParseDuration(_ buf: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> Double? {
        var c = start, seconds: Int64 = 0, nanos: Int64 = 0
        while c < end {
            guard let (f, w) = pbReadTag(buf, &c, end) else { return nil }
            if f == 1 && w == 0 {
                guard let v = pbReadVarint(buf, cursor: &c, end: end) else { return nil }
                seconds = Int64(bitPattern: v)
            } else if f == 2 && w == 0 {
                guard let v = pbReadVarint(buf, cursor: &c, end: end) else { return nil }
                nanos = Int64(bitPattern: v)
            } else if !pbSkipField(w, buf, &c, end) { return nil }
        }
        guard seconds >= 0, Double(seconds) <= maxPhaseSpanSeconds, nanos >= 0, nanos < 1_000_000_000 else { return nil }
        let dur = Double(seconds) + Double(nanos) * 1e-9
        return dur.isFinite ? dur : nil
    }

    private static func pbParseUsage(_ buf: UnsafeRawBufferPointer, _ start: Int, _ end: Int) -> ReplaySQLiteUsage? {
        var c = start
        var modelEnum: Int?
        var (inp, out, cw, cr, think, resp) = (0, 0, 0, 0, 0, 0)
        var sawAny = false
        while c < end {
            guard let (f, w) = pbReadTag(buf, &c, end) else { break }
            if w == 0 {
                guard let v = pbReadVarint(buf, cursor: &c, end: end) else { break }
                let cl = pbClampNonNeg(v)
                switch f {
                case 1: modelEnum = cl > 0 ? cl : nil; sawAny = true
                case 2: inp = cl; sawAny = true
                case 3: out = cl; sawAny = true
                case 4: cw = cl; sawAny = true
                case 5: cr = cl; sawAny = true
                case 9: think = cl; sawAny = true
                case 10: resp = cl; sawAny = true
                default: break
                }
            } else if !pbSkipField(w, buf, &c, end) { break }
        }
        guard sawAny else { return nil }
        return ReplaySQLiteUsage(
            modelEnum: modelEnum, inputTokens: inp, outputTokens: out,
            cacheWriteTokens: cw, cacheReadTokens: cr, thinkingTokens: think, responseTokens: resp
        )
    }

    public static func decodeSQLiteStepRow(_ row: ReplaySQLiteStepRow) -> ReplaySQLiteDecodedStep {
        var createdAt: Double?, streamStartedAt: Double?, completedAt: Double?, updatedAt: Double?
        var toolCallId: String?, toolName: String?
        var usage: ReplaySQLiteUsage?
        var transitions: [ReplaySQLiteStatusTransition] = []

        if !row.metadata.isEmpty {
            row.metadata.withUnsafeBytes { buf in
                var c = 0
                let end = buf.count
                while c < end {
                    guard let (f, w) = pbReadTag(buf, &c, end) else { break }
                    if w == 2 {
                        switch f {
                        case 1, 6, 7, 8:
                            guard let (s, e) = pbReadLen(buf, &c, end) else { return }
                            if let ts = pbParseTimestamp(buf, s, e) {
                                if f == 1 { createdAt = ts }
                                else if f == 6 { streamStartedAt = ts }
                                else if f == 7 { completedAt = ts }
                                else { updatedAt = ts }
                            }
                        case 4:
                            // ToolCall {1: call_id, 2: tool_name} — NEVER decode field 3 (args_json)!
                            guard let (s, e) = pbReadLen(buf, &c, end) else { return }
                            var tc = s
                            while tc < e {
                                guard let (tf, tw) = pbReadTag(buf, &tc, e) else { break }
                                if tf == 1 && tw == 2 {
                                    guard let (ss, se) = pbReadLen(buf, &tc, e) else { break }
                                    toolCallId = pbUTF8String(buf, ss, se)
                                } else if tf == 2 && tw == 2 {
                                    guard let (ss, se) = pbReadLen(buf, &tc, e) else { break }
                                    toolName = normalizeToolName(pbUTF8String(buf, ss, se))
                                } else if !pbSkipField(tw, buf, &tc, e) { break }
                            }
                        case 9:
                            guard let (s, e) = pbReadLen(buf, &c, end) else { return }
                            if let u = pbParseUsage(buf, s, e) { usage = u }
                        case 26:
                            guard let (s, e) = pbReadLen(buf, &c, end) else { return }
                            var t = s
                            while t < e {
                                guard let (tf, tw) = pbReadTag(buf, &t, e) else { break }
                                if tf == 1 && tw == 2 {
                                    guard let (es, ee) = pbReadLen(buf, &t, e) else { break }
                                    var sub = es, code: Int?, ts: Double?
                                    while sub < ee {
                                        guard let (sf, sw) = pbReadTag(buf, &sub, ee) else { code = nil; break }
                                        if sf == 1 && sw == 0 {
                                            guard let v = pbReadVarint(buf, cursor: &sub, end: ee) else { code = nil; break }
                                            code = pbClampNonNeg(v)
                                        } else if sf == 2 && sw == 2 {
                                            guard let (tsS, tsE) = pbReadLen(buf, &sub, ee) else { code = nil; break }
                                            ts = pbParseTimestamp(buf, tsS, tsE)
                                        } else if !pbSkipField(sw, buf, &sub, ee) { code = nil; break }
                                    }
                                    if let sc = code, let tv = ts { transitions.append(ReplaySQLiteStatusTransition(statusCode: sc, timestamp: tv)) }
                                } else if !pbSkipField(tw, buf, &t, e) { break }
                            }
                        default:
                            if !pbSkipField(2, buf, &c, end) { return }
                        }
                    } else if !pbSkipField(w, buf, &c, end) { return }
                }
            }
        }

        var gateWaitSec = 0.0
        var toolActiveSec = 0.0
        var sawRunningTransition = false
        if transitions.count >= 2 {
            for k in 0..<(transitions.count - 1) {
                let cur = transitions[k], nxt = transitions[k + 1]
                let dt = nxt.timestamp - cur.timestamp
                guard dt.isFinite, dt > 0, dt <= maxPhaseSpanSeconds else { continue }
                if cur.statusCode == 9 { gateWaitSec += dt }
                else if cur.statusCode == 2 && row.stepType == 132 {
                    sawRunningTransition = true
                    toolActiveSec += dt
                }
            }
        }
        if row.stepType == 132 && !sawRunningTransition {
            let start = streamStartedAt ?? createdAt
            let end = updatedAt ?? completedAt
            if let s = start, let e = end, e > s {
                let raw = e - s - gateWaitSec
                if raw.isFinite && raw > 0 && raw <= maxPhaseSpanSeconds { toolActiveSec = raw }
            }
        }

        let hasErr = (row.errorDetails?.isEmpty == false)
        return ReplaySQLiteDecodedStep(
            index: row.index, stepType: row.stepType, status: row.status,
            createdAt: createdAt, streamStartedAt: streamStartedAt, completedAt: completedAt, updatedAt: updatedAt,
            toolCallId: toolCallId, toolName: toolName, usage: usage,
            transitions: transitions, gateWaitSec: gateWaitSec, toolActiveSec: toolActiveSec, hasErrorDetails: hasErr
        )
    }

    public static func decodeSQLiteGenMetaRow(_ row: ReplaySQLiteGenMetaRow) -> ReplaySQLiteDecodedGenMeta {
        var stepIndices: [Int] = []
        var usage: ReplaySQLiteUsage?
        var ttftSec: Double?
        var decodeSec: Double?
        var modelId: String?

        if !row.data.isEmpty {
            row.data.withUnsafeBytes { buf in
                var c = 0
                let end = buf.count
                while c < end {
                    guard let (f, w) = pbReadTag(buf, &c, end) else { break }
                    if f == 2 && w == 2 {
                        guard let (s, e) = pbReadLen(buf, &c, end) else { break }
                        var p = s
                        while p < e {
                            guard let v = pbReadVarint(buf, cursor: &p, end: e) else { break }
                            stepIndices.append(pbClampNonNeg(v))
                        }
                    } else if f == 2 && w == 0 {
                        guard let v = pbReadVarint(buf, cursor: &c, end: end) else { break }
                        stepIndices.append(pbClampNonNeg(v))
                    } else if f == 1 && w == 2 {
                        guard let (s, e) = pbReadLen(buf, &c, end) else { break }
                        var sub = s
                        while sub < e {
                            guard let (cf, cw) = pbReadTag(buf, &sub, e) else { break }
                            if cw == 2 {
                                switch cf {
                                case 4:
                                    guard let (us, ue) = pbReadLen(buf, &sub, e) else { return }
                                    if let u = pbParseUsage(buf, us, ue) { usage = u }
                                case 11:
                                    guard let (ds, de) = pbReadLen(buf, &sub, e) else { return }
                                    if let d = pbParseDuration(buf, ds, de) { ttftSec = d }
                                case 12:
                                    guard let (ds, de) = pbReadLen(buf, &sub, e) else { return }
                                    if let d = pbParseDuration(buf, ds, de) { decodeSec = d }
                                case 19:
                                    guard let (ms, me) = pbReadLen(buf, &sub, e) else { return }
                                    if let m = pbUTF8String(buf, ms, me) { modelId = m }
                                default:
                                    if !pbSkipField(2, buf, &sub, e) { return }
                                }
                            } else if !pbSkipField(cw, buf, &sub, e) { return }
                        }
                    } else if !pbSkipField(w, buf, &c, end) { break }
                }
            }
        }
        return ReplaySQLiteDecodedGenMeta(
            index: row.index, stepIndices: stepIndices, usage: usage,
            ttftSec: ttftSec, decodeSec: decodeSec, modelId: modelId
        )
    }

    private static func pickDominantTool(durationByName: [String: Double], countByName: [String: Int]) -> String? {
        let allNames = Set(durationByName.keys).union(countByName.keys)
        var best: (name: String, dur: Double, cnt: Int)?
        for name in allNames {
            let dur = durationByName[name] ?? 0
            let cnt = countByName[name] ?? 0
            guard dur > 0 || cnt > 0 else { continue }
            if let cur = best {
                if dur > cur.dur + 1e-9 || (abs(dur - cur.dur) <= 1e-9 && (cnt > cur.cnt || (cnt == cur.cnt && name < cur.name))) {
                    best = (name, dur, cnt)
                }
            } else {
                best = (name, dur, cnt)
            }
        }
        return best?.name
    }

    private static func linkGenMetadata(
        steps: [ReplaySQLiteDecodedStep], genMetadata: [ReplaySQLiteDecodedGenMeta]
    ) -> (byStepIndex: [Int: ReplaySQLiteDecodedGenMeta], unlinked: [ReplaySQLiteDecodedGenMeta]) {
        var stepTypeByIdx: [Int: Int] = [:]
        stepTypeByIdx.reserveCapacity(steps.count)
        for s in steps { stepTypeByIdx[s.index] = s.stepType }

        var byStep: [Int: ReplaySQLiteDecodedGenMeta] = [:]
        var unlinked: [ReplaySQLiteDecodedGenMeta] = []
        for gm in genMetadata {
            let primary = gm.stepIndices.first(where: { stepTypeByIdx[$0] == 15 }) ?? gm.stepIndices.first
            if let pidx = primary, stepTypeByIdx[pidx] != nil {
                byStep[pidx] = gm
            } else {
                unlinked.append(gm)
            }
        }
        return (byStep, unlinked)
    }

    private static func effectiveThinkingAndResponse(from u: ReplaySQLiteUsage?) -> (thinking: Int, response: Int) {
        guard let u else { return (0, 0) }
        let think = max(0, u.thinkingTokens)
        let resp = u.responseTokens > 0 ? u.responseTokens : max(0, u.outputTokens - think)
        return (think, resp)
    }

    private static func effectiveStepLatencies(
        step: ReplaySQLiteDecodedStep, genMeta: ReplaySQLiteDecodedGenMeta?
    ) -> (ttft: Double, decode: Double) {
        var ttft = genMeta?.ttftSec ?? 0
        var decode = genMeta?.decodeSec ?? 0
        if step.stepType == 15 {
            if genMeta?.ttftSec == nil, let c = step.createdAt, let s = step.streamStartedAt, s > c {
                let d = s - c
                if d.isFinite && d <= maxPhaseSpanSeconds { ttft = d }
            }
            if genMeta?.decodeSec == nil, let s = step.streamStartedAt, let e = step.completedAt ?? step.updatedAt, e > s {
                let d = e - s
                if d.isFinite && d <= maxPhaseSpanSeconds { decode = d }
            }
        }
        return (CoreKit.nonNeg(ttft), CoreKit.nonNeg(decode))
    }

    public static func assembleSQLiteTrackData(
        steps: [ReplaySQLiteDecodedStep], genMetadata: [ReplaySQLiteDecodedGenMeta]
    ) -> ReplaySQLiteTrackData {
        let sortedSteps = steps.sorted { $0.index < $1.index }
        let sortedGen = genMetadata.sorted { $0.index < $1.index }
        let (genByStep, unlinkedGen) = linkGenMetadata(steps: sortedSteps, genMetadata: sortedGen)

        var ttftTotal = 0.0, decodeTotal = 0.0, toolTotal = 0.0, gateTotal = 0.0
        var thinkingTotal = 0, responseTotal = 0
        var errorStepCount = 0, checkpointCount = 0
        var toolDurByName: [String: Double] = [:]
        var toolCntByName: [String: Int] = [:]

        for step in sortedSteps {
            let gm = genByStep[step.index]
            let (ttft, dec) = effectiveStepLatencies(step: step, genMeta: gm)
            ttftTotal += ttft
            decodeTotal += dec

            let (th, rp) = effectiveThinkingAndResponse(from: gm?.usage ?? step.usage)
            thinkingTotal += th
            responseTotal += rp

            gateTotal += step.gateWaitSec
            if step.stepType == 132 {
                let name = step.toolName
                if name != "swarm_wait" {
                    toolTotal += step.toolActiveSec
                    if let n = name {
                        toolDurByName[n, default: 0] += step.toolActiveSec
                        toolCntByName[n, default: 0] += 1
                    }
                }
            }
            if step.stepType == 17 || step.status == 7 || step.hasErrorDetails { errorStepCount += 1 }
            if step.stepType == 23 { checkpointCount += 1 }
        }

        for gm in unlinkedGen {
            ttftTotal += gm.ttftSec ?? 0
            decodeTotal += gm.decodeSec ?? 0
            let (th, rp) = effectiveThinkingAndResponse(from: gm.usage)
            thinkingTotal += th
            responseTotal += rp
        }

        let anatomy = ReplayPhaseAnatomy(
            ttftSec: ttftTotal,
            decodeSec: decodeTotal,
            toolSec: toolTotal,
            gateWaitSec: gateTotal,
            thinkingTokens: thinkingTotal,
            responseTokens: responseTotal,
            dominantToolName: pickDominantTool(durationByName: toolDurByName, countByName: toolCntByName),
            errorStepCount: errorStepCount,
            checkpointCount: checkpointCount
        )
        return ReplaySQLiteTrackData(
            steps: sortedSteps, genMetadata: sortedGen, anatomy: anatomy,
            toolDurationByName: toolDurByName, toolCountByName: toolCntByName
        )
    }

    public static func decodeSQLiteTrackData(
        stepRows: [ReplaySQLiteStepRow], genMetaRows: [ReplaySQLiteGenMetaRow]
    ) -> ReplaySQLiteTrackData {
        assembleSQLiteTrackData(
            steps: stepRows.map(decodeSQLiteStepRow),
            genMetadata: genMetaRows.map(decodeSQLiteGenMetaRow)
        )
    }

    public static func buildRawSteps(fromSQLite data: ReplaySQLiteTrackData) -> [ReplayRawStep] {
        let (genByStep, _) = linkGenMetadata(steps: data.steps, genMetadata: data.genMetadata)
        var out: [ReplayRawStep] = []
        out.reserveCapacity(data.steps.count)
        for step in data.steps {
            guard let ts = step.effectiveTimestamp, ts.isFinite, ts > 0 else { continue }
            let gm = genByStep[step.index]
            let usage = gm?.usage ?? step.usage
            let model = gm?.modelId ?? usage?.modelEnum.flatMap(modelName(forEnum:))
            let (ttft, dec) = effectiveStepLatencies(step: step, genMeta: gm)
            let (think, resp) = effectiveThinkingAndResponse(from: usage)
            let effectiveOut = max(usage?.outputTokens ?? 0, think + resp)
            let isSwarmWait = step.toolName == "swarm_wait"
            let gateTool: String? = (step.status == 9 || step.gateWaitSec > 0) ? step.toolName : nil
            let errCat: String? = (step.stepType == 17 || step.status == 7 || step.hasErrorDetails) ? "STEP_ERROR" : nil
            out.append(ReplayRawStep(
                stepIndex: step.index,
                timestamp: ts,
                type: sqliteStepTypeName(step.stepType),
                status: sqliteStatusName(step.status),
                model: model,
                inputTokens: usage?.inputTokens ?? 0,
                cacheReadTokens: usage?.cacheReadTokens ?? 0,
                cacheWriteTokens: usage?.cacheWriteTokens ?? 0,
                outputTokens: effectiveOut,
                toolNames: step.toolName.map { [$0] } ?? [],
                thinkingTokens: think,
                responseTokens: resp,
                ttftSec: ttft,
                decodeSec: dec,
                toolSec: isSwarmWait ? 0 : step.toolActiveSec,
                gateWaitSec: step.gateWaitSec,
                hasErrorDetails: step.hasErrorDetails,
                errorCategory: errCat,
                gateToolName: gateTool
            ))
        }
        return sortSteps(out)
    }

    public static func buildRawSteps(stepRows: [ReplaySQLiteStepRow], genMetaRows: [ReplaySQLiteGenMetaRow]) -> [ReplayRawStep] {
        buildRawSteps(fromSQLite: decodeSQLiteTrackData(stepRows: stepRows, genMetaRows: genMetaRows))
    }

    public static func mergeRawSteps(_ jsonlSteps: [ReplayRawStep], sqliteData: ReplaySQLiteTrackData) -> [ReplayRawStep] {
        let sqSteps = buildRawSteps(fromSQLite: sqliteData)
        guard !jsonlSteps.isEmpty else { return sqSteps }
        guard !sqSteps.isEmpty else { return sortSteps(jsonlSteps) }

        var sqByIdx: [Int: ReplayRawStep] = [:]
        sqByIdx.reserveCapacity(sqSteps.count)
        for s in sqSteps { sqByIdx[s.stepIndex] = s }

        var seenIndices = Set<Int>()
        seenIndices.reserveCapacity(jsonlSteps.count)
        var merged: [ReplayRawStep] = []
        merged.reserveCapacity(jsonlSteps.count + 8)

        for j in jsonlSteps {
            seenIndices.insert(j.stepIndex)
            guard let sq = sqByIdx[j.stepIndex] else {
                merged.append(j)
                continue
            }
            let type = sq.type == "ERROR_MESSAGE" ? "ERROR_MESSAGE" : j.type
            let status = (sq.status == "ERROR" || sq.hasErrorDetails) ? "ERROR" : j.status
            let outTok = j.outputTokens > 0 ? j.outputTokens : sq.outputTokens
            let respTok = sq.responseTokens > 0 ? sq.responseTokens : max(0, outTok - sq.thinkingTokens)
            let hasErr = j.hasErrorDetails || sq.hasErrorDetails
            let mergedErrCat = preferErrorCategory(j.errorCategory, sq.errorCategory)
                ?? ((type == "ERROR_MESSAGE" || status == "ERROR" || hasErr) ? "STEP_ERROR" : nil)
            merged.append(ReplayRawStep(
                stepIndex: j.stepIndex,
                timestamp: j.timestamp > 0 ? j.timestamp : sq.timestamp,
                type: type,
                status: status,
                model: j.model ?? sq.model,
                inputTokens: j.inputTokens > 0 ? j.inputTokens : sq.inputTokens,
                cacheReadTokens: j.cacheReadTokens > 0 ? j.cacheReadTokens : sq.cacheReadTokens,
                cacheWriteTokens: j.cacheWriteTokens > 0 ? j.cacheWriteTokens : sq.cacheWriteTokens,
                outputTokens: outTok,
                toolNames: j.toolNames.isEmpty ? sq.toolNames : j.toolNames,
                workflowDescriptions: j.workflowDescriptions,
                subagentTargets: j.subagentTargets,
                thinkingTokens: sq.thinkingTokens > 0 ? sq.thinkingTokens : j.thinkingTokens,
                responseTokens: respTok,
                ttftSec: sq.ttftSec > 0 ? sq.ttftSec : j.ttftSec,
                decodeSec: sq.decodeSec > 0 ? sq.decodeSec : j.decodeSec,
                toolSec: sq.toolSec > 0 ? sq.toolSec : j.toolSec,
                gateWaitSec: sq.gateWaitSec > 0 ? sq.gateWaitSec : j.gateWaitSec,
                hasErrorDetails: hasErr,
                editedFiles: j.editedFiles,
                readFiles: j.readFiles,
                commands: j.commands,
                errorCategory: mergedErrCat,
                gateToolName: j.gateToolName ?? sq.gateToolName
            ))
        }

        // Recover DB-only steps omitted from transcript.jsonl (errors, checkpoints, tool steps)
        for sq in sqSteps where !seenIndices.contains(sq.stepIndex) {
            merged.append(sq)
        }
        return sortSteps(merged)
    }

    public static func buildTrackFromSQLite(
        id: String, name: String, roleLabel: String, kind: ReplayTrackKind,
        parentTrackId: String? = nil, depth: Int = 0,
        stepRows: [ReplaySQLiteStepRow], genMetaRows: [ReplaySQLiteGenMetaRow]
    ) -> ReplayTrack? {
        let sq = decodeSQLiteTrackData(stepRows: stepRows, genMetaRows: genMetaRows)
        let rawSteps = buildRawSteps(fromSQLite: sq)
        guard !rawSteps.isEmpty else { return nil }
        let warp = TimeWarp(rawTimestamps: rawSteps.map(\.timestamp))
        return buildTrack(
            id: id, name: name, roleLabel: roleLabel, kind: kind,
            parentTrackId: parentTrackId, depth: depth, steps: rawSteps, warp: warp, sqliteData: sq
        )
    }

    public static func enrichTrack(
        _ track: ReplayTrack, stepRows: [ReplaySQLiteStepRow], genMetaRows: [ReplaySQLiteGenMetaRow],
        originTimestamp: Double? = nil
    ) -> ReplayTrack {
        let sq = decodeSQLiteTrackData(stepRows: stepRows, genMetaRows: genMetaRows)
        guard !sq.steps.isEmpty || !sq.genMetadata.isEmpty else { return track }
        let rawSteps = buildRawSteps(fromSQLite: sq)
        guard !track.segments.isEmpty else {
            return ReplayTrack(
                id: track.id, name: track.name, roleLabel: track.roleLabel, kind: track.kind,
                parentTrackId: track.parentTrackId, depth: track.depth, modelClass: track.modelClass,
                segments: track.segments, totalTokens: track.totalTokens, outputTokens: track.outputTokens,
                estimatedCostUSD: track.estimatedCostUSD, retryCount: track.retryCount, retryWasteUSD: track.retryWasteUSD,
                anatomy: sq.anatomy
            )
        }

        var rawTs = rawSteps.map(\.timestamp)
        if let origin = originTimestamp, origin.isFinite, origin > 0 { rawTs.append(origin) }
        let warp = TimeWarp(rawTimestamps: rawTs)
        let baseShift: Double = {
            if originTimestamp != nil { return 0 }
            let anchorSeg = track.segments.first(where: { $0.kind != .humanWait }) ?? track.segments[0]
            return anchorSeg.startSec
        }()

        struct SegAccum {
            var thinkingTokens = 0
            var ttftSec = 0.0
            var decodeSec = 0.0
            var toolDur: [String: Double] = [:]
            var toolCnt: [String: Int] = [:]
            var errorCount = 0
            var isError = false
            var errorCategory: String?
            var gateToolName: String?
        }
        var acc = Array(repeating: SegAccum(), count: track.segments.count)

        func targetSegmentIndex(for sec: Double) -> Int? {
            if let idx = track.segments.firstIndex(where: { $0.kind != .humanWait && sec >= $0.startSec && sec <= $0.endSec }) { return idx }
            if let idx = track.segments.firstIndex(where: { sec >= $0.startSec && sec <= $0.endSec }) { return idx }
            var best: (idx: Int, dist: Double)?
            for (i, seg) in track.segments.enumerated() where seg.kind != .humanWait {
                let dist = sec < seg.startSec ? (seg.startSec - sec) : (sec > seg.endSec ? (sec - seg.endSec) : 0)
                if best == nil || dist < best!.dist { best = (i, dist) }
            }
            return best?.idx
        }

        for s in rawSteps {
            let sec = warp.map(s.timestamp) + baseShift
            guard let idx = targetSegmentIndex(for: sec) else { continue }
            acc[idx].thinkingTokens += s.thinkingTokens
            acc[idx].ttftSec += s.ttftSec
            acc[idx].decodeSec += s.decodeSec
            for tn in s.toolNames where tn != "swarm_wait" {
                acc[idx].toolDur[tn, default: 0] += s.toolSec
                acc[idx].toolCnt[tn, default: 0] += 1
            }
            if isErrorStep(s) {
                acc[idx].errorCount += 1
                acc[idx].isError = true
                acc[idx].errorCategory = preferErrorCategory(acc[idx].errorCategory, s.errorCategory ?? "STEP_ERROR")
            }
            if acc[idx].gateToolName == nil, let g = s.gateToolName {
                acc[idx].gateToolName = g
            }
        }

        let enrichedSegments: [ReplaySegment] = track.segments.indices.map { i in
            let seg = track.segments[i], a = acc[i]
            let domTool = pickDominantTool(durationByName: a.toolDur, countByName: a.toolCnt) ?? seg.toolName
            let mergedErr = seg.isError || a.isError || seg.errorCount > 0
            let mergedDigest: ReplayStepDigest? = {
                let ex = seg.digest
                var counts: [String: Int] = [:]
                for tc in ex?.toolCounts ?? [] { counts[tc.name] = tc.count }
                for (k, v) in a.toolCnt { counts[k] = max(counts[k] ?? 0, v) }
                let sortedCounts = sortedToolCallCounts(counts)
                let errCat = preferErrorCategory(ex?.errorCategory, a.errorCategory) ?? (mergedErr ? "STEP_ERROR" : nil)
                let gate = ex?.gateToolName ?? a.gateToolName
                let candidate = ReplayStepDigest(
                    editedFiles: ex?.editedFiles ?? [],
                    readFiles: ex?.readFiles ?? [],
                    commands: ex?.commands ?? [],
                    toolCounts: sortedCounts,
                    errorCategory: errCat,
                    gateToolName: gate
                )
                return candidate.isEmpty ? nil : candidate
            }()
            return ReplaySegment(
                id: seg.id, kind: seg.kind, startSec: seg.startSec, endSec: seg.endSec,
                stepCount: seg.stepCount, errorCount: max(seg.errorCount, a.errorCount),
                estimatedCostUSD: seg.estimatedCostUSD, label: seg.label,
                thinkingTokens: max(seg.thinkingTokens, a.thinkingTokens),
                ttftSec: max(seg.ttftSec, a.ttftSec),
                decodeSec: max(seg.decodeSec, a.decodeSec),
                toolName: domTool,
                isError: mergedErr,
                digest: mergedDigest
            )
        }
        return ReplayTrack(
            id: track.id, name: track.name, roleLabel: track.roleLabel, kind: track.kind,
            parentTrackId: track.parentTrackId, depth: track.depth, modelClass: track.modelClass,
            segments: enrichedSegments, totalTokens: track.totalTokens, outputTokens: track.outputTokens,
            estimatedCostUSD: track.estimatedCostUSD, retryCount: track.retryCount, retryWasteUSD: track.retryWasteUSD,
            anatomy: sq.anatomy
        )
    }

    public static func aggregateAnatomy(
        from tracks: [ReplayTrack],
        sqliteDataByTrackId: [String: ReplaySQLiteTrackData] = [:]
    ) -> ReplayPhaseAnatomy? {
        let anatomies = tracks.compactMap(\.anatomy)
        guard !anatomies.isEmpty else { return nil }
        var ttft = 0.0, dec = 0.0, tool = 0.0, gate = 0.0
        var think = 0, resp = 0, errs = 0, cps = 0
        var toolDur: [String: Double] = [:]
        var toolCnt: [String: Int] = [:]
        for t in tracks {
            guard let a = t.anatomy else { continue }
            ttft += a.ttftSec
            dec += a.decodeSec
            tool += a.toolSec
            gate += a.gateWaitSec
            think += a.thinkingTokens
            resp += a.responseTokens
            errs += a.errorStepCount
            cps += a.checkpointCount
            if let sq = sqliteDataByTrackId[t.id] {
                for (k, v) in sq.toolDurationByName { toolDur[k, default: 0] += v }
                for (k, v) in sq.toolCountByName { toolCnt[k, default: 0] += v }
            } else if let dom = a.dominantToolName {
                toolDur[dom, default: 0] += a.toolSec
                toolCnt[dom, default: 0] += 1
            }
        }
        return ReplayPhaseAnatomy(
            ttftSec: ttft, decodeSec: dec, toolSec: tool, gateWaitSec: gate,
            thinkingTokens: think, responseTokens: resp,
            dominantToolName: pickDominantTool(durationByName: toolDur, countByName: toolCnt),
            errorStepCount: errs, checkpointCount: cps
        )
    }

    public static func enrichTimeline(
        _ timeline: ReplayTimeline,
        sqliteByTrackId: [String: (steps: [ReplaySQLiteStepRow], genMeta: [ReplaySQLiteGenMetaRow])],
        originTimestamp: Double? = nil
    ) -> ReplayTimeline {
        guard !sqliteByTrackId.isEmpty else { return timeline }
        var sqDataById: [String: ReplaySQLiteTrackData] = [:]
        let enrichedTracks: [ReplayTrack] = timeline.tracks.map { t in
            guard let raw = sqliteByTrackId[t.id] else { return t }
            let sq = decodeSQLiteTrackData(stepRows: raw.steps, genMetaRows: raw.genMeta)
            sqDataById[t.id] = sq
            return enrichTrack(t, stepRows: raw.steps, genMetaRows: raw.genMeta, originTimestamp: originTimestamp)
        }
        let missionAnatomy = aggregateAnatomy(from: enrichedTracks, sqliteDataByTrackId: sqDataById) ?? timeline.anatomy
        return ReplayTimeline(
            id: timeline.id, title: timeline.title, workspaceLabel: timeline.workspaceLabel, topology: timeline.topology,
            dateLabel: timeline.dateLabel, totalDurationSec: timeline.totalDurationSec, tracks: enrichedTracks, beams: timeline.beams,
            totalCostUSD: timeline.totalCostUSD, totalTokens: timeline.totalTokens, retryWasteUSD: timeline.retryWasteUSD,
            retryWastePercent: timeline.retryWastePercent, humanWaitSec: timeline.humanWaitSec, humanWaitPercent: timeline.humanWaitPercent,
            totalRetryLoops: timeline.totalRetryLoops, anatomy: missionAnatomy
        )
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

    public static func buildTimeline(
        meta: ReplayMissionMeta, rootSteps: [ReplayRawStep], children: [ReplayChildInput], boardEvents: [ReplayBoardInput],
        rootSQLiteData: ReplaySQLiteTrackData? = nil, childSQLiteData: [String: ReplaySQLiteTrackData] = [:]
    ) -> ReplayTimeline {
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
        let rootTrack = buildTrack(
            id: meta.conversationId, name: rootName, roleLabel: rootRole, kind: .root,
            parentTrackId: nil, depth: 0, steps: sortedRoot, warp: warp, sqliteData: rootSQLiteData
        )
        var tracks: [ReplayTrack] = [rootTrack] + preparedChildren.map { item in
            let c = item.child
            return buildTrack(
                id: c.conversationId, name: c.name, roleLabel: c.roleLabel, kind: c.kind,
                parentTrackId: c.parentId.isEmpty ? meta.conversationId : c.parentId,
                depth: max(1, c.depth), steps: item.steps, warp: warp, sqliteData: childSQLiteData[c.conversationId]
            )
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

        var allSQLiteById = childSQLiteData
        if let rsq = rootSQLiteData { allSQLiteById[meta.conversationId] = rsq }
        let missionAnatomy = aggregateAnatomy(from: tracks, sqliteDataByTrackId: allSQLiteById)

        return ReplayTimeline(
            id: meta.conversationId, title: meta.title, workspaceLabel: meta.workspaceLabel, topology: topology,
            dateLabel: AppDate.dayKey(Date(timeIntervalSince1970: minTs)), totalDurationSec: totalDur, tracks: tracks, beams: beams,
            totalCostUSD: totalCost, totalTokens: tracks.reduce(0) { $0 + $1.totalTokens }, retryWasteUSD: retryWaste,
            retryWastePercent: totalCost > 0 ? min(100, max(0, Int((retryWaste / totalCost * 100.0).rounded()))) : 0,
            humanWaitSec: waitSec, humanWaitPercent: totalDur > 0 ? min(100, max(0, Int((waitSec / totalDur * 100.0).rounded()))) : 0,
            totalRetryLoops: tracks.reduce(0) { acc, t in acc + t.segments.reduce(0) { $0 + ($1.kind == .retryLoop ? 1 : 0) } },
            anatomy: missionAnatomy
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
        return st == "ERROR" || tp == "ERROR_MESSAGE" || tp == "ERROR" || s.hasErrorDetails
    }

    private static func buildTrack(
        id: String, name: String, roleLabel: String, kind: ReplayTrackKind, parentTrackId: String?, depth: Int,
        steps: [ReplayRawStep], warp: TimeWarp, sqliteData: ReplaySQLiteTrackData? = nil
    ) -> ReplayTrack {
        let modelClass = dominantModelClass(for: steps)
        let isVerify = isVerifyIdentity(name: name, roleLabel: roleLabel)
        let baseKind: ReplaySegmentKind = isVerify ? .verify : .work
        var (totalTok, outTok, totalCost, stepCosts, errIdx) = (0, 0, 0.0, [Double](), [Int]())
        stepCosts.reserveCapacity(steps.count)
        var (hasStepAnatomy, sumTTFT, sumDec, sumTool, sumGate) = (false, 0.0, 0.0, 0.0, 0.0)
        var (sumThink, sumResp, sumErrors, sumCheckpoints) = (0, 0, 0, 0)
        var (trackToolDur, trackToolCnt) = ([String: Double](), [String: Int]())

        for (idx, s) in steps.enumerated() {
            let (inp, cr, cw, out) = (max(0, s.inputTokens), max(0, s.cacheReadTokens), max(0, s.cacheWriteTokens), max(0, s.outputTokens))
            (totalTok, outTok) = (totalTok + inp + cr + cw + out, outTok + out)
            let cost = estimateStepCostUSD(
                modelClass: s.model.map(ModelClass.classify) ?? modelClass,
                inputTokens: inp, cacheReadTokens: cr, cacheWriteTokens: cw, outputTokens: out,
                model: s.model
            )
            stepCosts.append(cost)
            totalCost += cost
            let err = isErrorStep(s)
            if err { errIdx.append(idx); sumErrors += 1 }
            if s.type.uppercased() == "CHECKPOINT" { sumCheckpoints += 1 }
            if s.thinkingTokens > 0 || s.responseTokens > 0 || s.ttftSec > 0 || s.decodeSec > 0 || s.toolSec > 0 || s.gateWaitSec > 0 {
                hasStepAnatomy = true
                sumTTFT += s.ttftSec
                sumDec += s.decodeSec
                sumTool += s.toolSec
                sumGate += s.gateWaitSec
                sumThink += s.thinkingTokens
                sumResp += s.responseTokens > 0 ? s.responseTokens : max(0, out - s.thinkingTokens)
            }
            for tn in s.toolNames where tn != "swarm_wait" {
                trackToolDur[tn, default: 0] += s.toolSec
                trackToolCnt[tn, default: 0] += 1
            }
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

        struct Draft {
            var kind: ReplaySegmentKind
            var startSec, endSec: Double
            var stepCount, errorCount: Int
            var cost: Double
            var label: String?
            var thinkingTokens: Int = 0
            var ttftSec: Double = 0
            var decodeSec: Double = 0
            var toolDur: [String: Double] = [:]
            var toolCnt: [String: Int] = [:]
            var editedFiles: [String] = []
            var seenEdited: Set<String> = []
            var readFiles: [String] = []
            var seenRead: Set<String> = []
            var commands: [String] = []
            var seenCommands: Set<String> = []
            var errorCategory: String?
            var gateToolName: String?
        }
        func addStepTelemetry(_ s: ReplayRawStep, to d: inout Draft) {
            d.thinkingTokens += s.thinkingTokens
            d.ttftSec += s.ttftSec
            d.decodeSec += s.decodeSec
            for tn in s.toolNames where tn != "swarm_wait" {
                d.toolDur[tn, default: 0] += s.toolSec
                d.toolCnt[tn, default: 0] += 1
            }
            for f in s.editedFiles {
                appendUnique(f, to: &d.editedFiles, seen: &d.seenEdited, limit: maxDigestEditedFiles)
            }
            for f in s.readFiles {
                appendUnique(f, to: &d.readFiles, seen: &d.seenRead, limit: maxDigestReadFiles)
            }
            for c in s.commands {
                appendUnique(c, to: &d.commands, seen: &d.seenCommands, limit: maxDigestCommands)
            }
            if let ec = s.errorCategory {
                d.errorCategory = preferErrorCategory(d.errorCategory, ec)
            } else if isErrorStep(s) {
                d.errorCategory = preferErrorCategory(d.errorCategory, "STEP_ERROR")
            }
            if d.gateToolName == nil, let gt = s.gateToolName {
                d.gateToolName = gt
            }
        }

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
                    if we > ws {
                        drafts.append(Draft(
                            kind: .humanWait, startSec: ws, endSec: we, stepCount: 0, errorCount: 0, cost: 0,
                            label: "Human Wait", gateToolName: prev.gateToolName
                        ))
                    }
                } else if gap > trackBurstSplitGapSec { flush() }
            }
            if let ci = retryAt[i] {
                flush()
                let r = retryRanges[ci]
                var d = Draft(
                    kind: .retryLoop, startSec: warp.map(steps[r.start].timestamp), endSec: warp.map(steps[r.end].timestamp),
                    stepCount: r.end - r.start + 1, errorCount: r.errors,
                    cost: (r.start...r.end).reduce(0.0) { $0 + stepCosts[$1] }, label: "\(r.errors)x retry loop"
                )
                for k in r.start...r.end { addStepTelemetry(steps[k], to: &d) }
                drafts.append(d)
                i = r.end + 1
            } else {
                let s = steps[i]
                let (sec, err) = (warp.map(s.timestamp), isErrorStep(s) ? 1 : 0)
                if var w = openWork {
                    (w.endSec, w.stepCount, w.errorCount, w.cost) = (max(w.endSec, sec), w.stepCount + 1, w.errorCount + err, w.cost + stepCosts[i])
                    addStepTelemetry(s, to: &w)
                    openWork = w
                } else {
                    var w = Draft(kind: baseKind, startSec: sec, endSec: sec, stepCount: 1, errorCount: err, cost: stepCosts[i], label: isVerify ? "Verify" : nil)
                    addStepTelemetry(s, to: &w)
                    openWork = w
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
            let domTool = pickDominantTool(durationByName: d.toolDur, countByName: d.toolCnt)
            let errCat = d.errorCategory ?? (d.errorCount > 0 ? "STEP_ERROR" : nil)
            let rawDigest = ReplayStepDigest(
                editedFiles: d.editedFiles,
                readFiles: d.readFiles,
                commands: d.commands,
                toolCounts: sortedToolCallCounts(d.toolCnt),
                errorCategory: errCat,
                gateToolName: d.gateToolName
            )
            return ReplaySegment(
                id: "\(id)::seg-\(idx)", kind: d.kind, startSec: d.startSec, endSec: end,
                stepCount: d.stepCount, errorCount: d.errorCount, estimatedCostUSD: d.cost, label: d.label,
                thinkingTokens: d.thinkingTokens, ttftSec: d.ttftSec, decodeSec: d.decodeSec,
                toolName: domTool, isError: d.errorCount > 0,
                digest: rawDigest.isEmpty ? nil : rawDigest
            )
        }

        let trackAnatomy: ReplayPhaseAnatomy? = {
            if let sq = sqliteData, (!sq.steps.isEmpty || !sq.genMetadata.isEmpty) { return sq.anatomy }
            guard hasStepAnatomy else { return nil }
            return ReplayPhaseAnatomy(
                ttftSec: sumTTFT, decodeSec: sumDec, toolSec: sumTool, gateWaitSec: sumGate,
                thinkingTokens: sumThink, responseTokens: sumResp,
                dominantToolName: pickDominantTool(durationByName: trackToolDur, countByName: trackToolCnt),
                errorStepCount: sumErrors, checkpointCount: sumCheckpoints
            )
        }()

        return ReplayTrack(
            id: id, name: name, roleLabel: roleLabel, kind: kind, parentTrackId: parentTrackId, depth: depth,
            modelClass: modelClass, segments: segments, totalTokens: totalTok, outputTokens: outTok,
            estimatedCostUSD: totalCost, retryCount: retryCount, retryWasteUSD: retryWaste,
            anatomy: trackAnatomy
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

    private static func sortedToolCallCounts(_ counts: [String: Int]) -> [ReplayToolCallCount] {
        counts.compactMap { k, v -> ReplayToolCallCount? in
            let name = CoreKit.trim(k)
            return (!name.isEmpty && v > 0) ? ReplayToolCallCount(name: name, count: v) : nil
        }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    private static func segmentPriority(_ kind: ReplaySegmentKind) -> Int {
        switch kind {
        case .retryLoop: 4
        case .verify: 3
        case .work: 2
        case .humanWait: 1
        }
    }

    private static func inspectionSegmentPriority(_ kind: ReplaySegmentKind) -> Int {
        switch kind {
        case .retryLoop: 4
        case .humanWait: 3
        case .verify: 2
        case .work: 1
        }
    }

    private static func bestOverlappingSegment(in track: ReplayTrack, at sec: Double) -> ReplaySegment? {
        guard sec.isFinite else { return nil }
        var best: ReplaySegment?
        var bestPrio = -1
        for seg in track.segments where sec >= seg.startSec && sec <= seg.endSec {
            let p = inspectionSegmentPriority(seg.kind)
            if p > bestPrio || (p == bestPrio && best.map({ seg.durationSec < $0.durationSec }) == true) {
                bestPrio = p
                best = seg
            }
        }
        return best
    }

    public static func inspectedSegment(
        in timeline: ReplayTimeline,
        currentSec: Double,
        hoveredTrackId: String?,
        hoveredSec: Double?
    ) -> (track: ReplayTrack, segment: ReplaySegment)? {
        if let hid = hoveredTrackId, let track = timeline.tracks.first(where: { $0.id == hid }) {
            if let hSec = hoveredSec, hSec.isFinite {
                return bestOverlappingSegment(in: track, at: hSec).map { (track, $0) }
            }
            if currentSec.isFinite, let seg = bestOverlappingSegment(in: track, at: currentSec) {
                return (track, seg)
            }
        }
        guard currentSec.isFinite else { return nil }
        var chosen: (track: ReplayTrack, segment: ReplaySegment)?
        var chosenPrio = -1
        for track in timeline.tracks {
            guard let seg = bestOverlappingSegment(in: track, at: currentSec) else { continue }
            let p = inspectionSegmentPriority(seg.kind)
            if p > chosenPrio {
                chosenPrio = p
                chosen = (track, seg)
            }
        }
        return chosen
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
    case pruneDisabledSources(Set<AgentSource>, loadFallbackTimeline: Bool = true)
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
        case .pruneDisabledSources(let enabled, let loadFallback):
            var allowed = enabled
            allowed.insert(.antigravity)
            func idSource(_ id: String) -> AgentSource {
                if id.hasPrefix("cdx:") { return .codex }
                if id.hasPrefix("cc:") { return .claudeCode }
                return .antigravity
            }
            switch state.indexPhase {
            case .idle:
                break
            case .loading(let cached, _):
                state.indexGeneration += 1
                let filtered = cached.filter { allowed.contains($0.source) && allowed.contains(idSource($0.id)) }
                state.indexPhase = filtered.isEmpty ? .idle : .loaded(filtered, loadedAt: .distantPast)
            case .loaded(let list, let at):
                let filtered = list.filter { allowed.contains($0.source) && allowed.contains(idSource($0.id)) }
                if filtered.count != list.count {
                    state.indexPhase = .loaded(filtered, loadedAt: at)
                }
            }
            if let pref = state.pendingPreferredMissionId, !allowed.contains(idSource(pref)) {
                state.pendingPreferredMissionId = nil
            }
            let selDisallowed = state.selectedMissionId.map { !allowed.contains(idSource($0)) } ?? false
            let tlDisallowed: Bool = {
                switch state.timelinePhase {
                case .idle: return false
                case .loaded(let tl): return !allowed.contains(tl.source) || !allowed.contains(idSource(tl.id))
                case .loading(let id, _), .unavailable(let id): return !allowed.contains(idSource(id))
                }
            }()
            if selDisallowed || tlDisallowed {
                if loadFallback, let first = state.missions.first {
                    return startTimelineLoad(&state, missionId: first.id, force: false).map { [$0] } ?? []
                }
                clearTimelineSelection(&state)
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
