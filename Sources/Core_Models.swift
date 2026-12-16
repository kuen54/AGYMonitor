import Foundation

// Internal pure helpers shared across AGYCore (collision-free namespace) + core data models.
internal enum CoreKit {
    private static let cfBoolClass: AnyClass = type(of: NSNumber(value: true))
    static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    static func nonEmpty(_ s: String?) -> String? { s.map(trim).flatMap { $0.isEmpty ? nil : $0 } }
    static func clamp(_ x: Double, _ lo: Double, _ hi: Double, fallback: Double = 0) -> Double { x.isFinite ? min(hi, max(lo, x)) : fallback }
    static func clamp01(_ x: Double) -> Double { clamp(x, 0, 1) }
    static func nonNeg(_ x: Double) -> Double { x.isFinite ? max(0, x) : 0 }
    static func finiteOr(_ x: Double, _ def: Double) -> Double { x.isFinite ? x : def }
    static func uniqueSorted(_ xs: [String]) -> [String] { Array(Set(xs)).sorted() }
    static func jsonDict(_ data: Data) -> [String: Any]? { data.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }
    static func jsonDict(_ text: String) -> [String: Any]? { text.data(using: .utf8).flatMap(jsonDict) }

    static func str(_ d: [String: Any]?, _ keys: String...) -> String? {
        for k in keys { if let v = d?[k] as? String { return v } }
        return nil
    }
    static func nonEmptyStr(_ d: [String: Any]?, _ keys: String...) -> String? {
        for k in keys { if let v = nonEmpty(d?[k] as? String) { return v } }
        return nil
    }
    static func dict(_ d: [String: Any]?, _ keys: String...) -> [String: Any]? {
        for k in keys { if let v = d?[k] as? [String: Any] { return v } }
        return nil
    }
    static func flag(_ d: [String: Any]?, _ keys: String...) -> Bool? {
        for k in keys {
            if let b = d?[k] as? Bool { return b }
            if let i = d?[k] as? Int { return i != 0 }
        }
        return nil
    }
    static func number(_ d: [String: Any]?, _ keys: String...) -> Double? {
        for k in keys {
            guard let raw = d?[k], type(of: raw) != Bool.self else { continue }
            if let num = raw as? NSNumber {
                if type(of: num) === cfBoolClass { continue }
                let v = num.doubleValue
                if v.isFinite { return v }
            } else if let v = raw as? Double, v.isFinite { return v }
            else if let i = raw as? Int { return Double(i) }
        }
        return nil
    }
}

public struct ModelUsage: Identifiable, Codable, Equatable, Sendable {
    public let id, name: String
    public let cost: Double
    public let messages, inputTokens, outputTokens, cacheRead, cacheWrite: Int
    public var totalTokens: Int { inputTokens + outputTokens + cacheRead + cacheWrite }

    public init(id: String, name: String, cost: Double, messages: Int, inputTokens: Int, outputTokens: Int, cacheRead: Int = 0, cacheWrite: Int = 0) {
        (self.id, self.name, self.cost, self.messages) = (id, name, cost, messages)
        (self.inputTokens, self.outputTokens, self.cacheRead, self.cacheWrite) = (inputTokens, outputTokens, cacheRead, cacheWrite)
    }
}

public struct WorkspaceUsage: Identifiable, Codable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let cost: Double
    public let tokens: Int
    public let sessions: Int

    public init(name: String, cost: Double, tokens: Int, sessions: Int) {
        (self.name, self.cost, self.tokens, self.sessions) = (name, cost, tokens, sessions)
    }
}

public struct PeriodUsage: Codable, Equatable, Sendable {
    public let cost: Double
    public let models: [ModelUsage]
    public let totalMessages, totalTokens: Int
    public let cacheCliffs: Int
    public let cacheCliffCost: Double
    public let workspaces: [WorkspaceUsage]
    public var totalInput: Int { models.reduce(0) { $0 + $1.inputTokens } }
    public var totalOutput: Int { models.reduce(0) { $0 + $1.outputTokens } }
    public var totalCacheRead: Int { models.reduce(0) { $0 + $1.cacheRead } }
    public var totalCacheWrite: Int { models.reduce(0) { $0 + $1.cacheWrite } }

    public init(
        cost: Double, models: [ModelUsage], totalMessages: Int, totalTokens: Int,
        cacheCliffs: Int = 0, cacheCliffCost: Double = 0.0, workspaces: [WorkspaceUsage] = []
    ) {
        (self.cost, self.models, self.totalMessages, self.totalTokens) = (cost, models, totalMessages, totalTokens)
        (self.cacheCliffs, self.cacheCliffCost, self.workspaces) = (cacheCliffs, cacheCliffCost, workspaces)
    }

    enum CodingKeys: String, CodingKey {
        case cost, models, totalMessages, totalTokens, cacheCliffs, cacheCliffCost, workspaces
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cost = try c.decode(Double.self, forKey: .cost)
        models = try c.decode([ModelUsage].self, forKey: .models)
        totalMessages = try c.decode(Int.self, forKey: .totalMessages)
        totalTokens = try c.decode(Int.self, forKey: .totalTokens)
        cacheCliffs = try c.decodeIfPresent(Int.self, forKey: .cacheCliffs) ?? 0
        cacheCliffCost = try c.decodeIfPresent(Double.self, forKey: .cacheCliffCost) ?? 0.0
        workspaces = try c.decodeIfPresent([WorkspaceUsage].self, forKey: .workspaces) ?? []
    }
}

public struct DailyUsage: Codable, Identifiable, Equatable, Sendable {
    public var id: String { dateString }
    public let dateString: String
    public let day: Int
    public let cost: Double
    public let totalTokens: Int
    public let models: [ModelUsage]
    public let cacheCliffs: Int
    public let cacheCliffCost: Double
    public let workspaces: [WorkspaceUsage]

    public init(
        dateString: String, day: Int, cost: Double, totalTokens: Int, models: [ModelUsage],
        cacheCliffs: Int = 0, cacheCliffCost: Double = 0.0, workspaces: [WorkspaceUsage] = []
    ) {
        (self.dateString, self.day, self.cost, self.totalTokens, self.models) = (dateString, day, cost, totalTokens, models)
        (self.cacheCliffs, self.cacheCliffCost, self.workspaces) = (cacheCliffs, cacheCliffCost, workspaces)
    }

    enum CodingKeys: String, CodingKey {
        case dateString, day, cost, totalTokens, models, cacheCliffs, cacheCliffCost, workspaces
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dateString = try c.decode(String.self, forKey: .dateString)
        day = try c.decode(Int.self, forKey: .day)
        cost = try c.decode(Double.self, forKey: .cost)
        totalTokens = try c.decode(Int.self, forKey: .totalTokens)
        models = try c.decode([ModelUsage].self, forKey: .models)
        cacheCliffs = try c.decodeIfPresent(Int.self, forKey: .cacheCliffs) ?? 0
        cacheCliffCost = try c.decodeIfPresent(Double.self, forKey: .cacheCliffCost) ?? 0.0
        workspaces = try c.decodeIfPresent([WorkspaceUsage].self, forKey: .workspaces) ?? []
    }
}

public struct MonthlySnapshot: Codable, Equatable, Sendable {
    public var pricingRevision: Int?
    public let year, month: Int
    public let data: PeriodUsage
    public let lastUpdated: Date
    public var dailyBreakdown: [DailyUsage]?
    public var week: PeriodUsage?
    public var weekStart: String?
    public var time: TimeData?
    public var timeZoneId: String?
    public var snapshotDayKey: String?
    public var weekComplete: Bool?
    public var monthComplete: Bool?
    public var scanCompleted: Bool?
    public var weekHasDroppedWorkspaceRows: Bool?
    public var localWorkspaceEvidenceComplete: Bool?

    public init(
        year: Int, month: Int, data: PeriodUsage, lastUpdated: Date,
        dailyBreakdown: [DailyUsage]? = nil, week: PeriodUsage? = nil, weekStart: String? = nil, time: TimeData? = nil,
        timeZoneId: String? = nil, snapshotDayKey: String? = nil,
        weekComplete: Bool? = nil, monthComplete: Bool? = nil, scanCompleted: Bool? = nil,
        weekHasDroppedWorkspaceRows: Bool? = nil, localWorkspaceEvidenceComplete: Bool? = nil
    ) {
        (self.year, self.month, self.data, self.lastUpdated) = (year, month, data, lastUpdated)
        (self.dailyBreakdown, self.week, self.weekStart, self.time) = (dailyBreakdown, week, weekStart, time)
        self.timeZoneId = timeZoneId
        self.snapshotDayKey = snapshotDayKey
        self.weekComplete = weekComplete
        self.monthComplete = monthComplete
        self.scanCompleted = scanCompleted
        self.weekHasDroppedWorkspaceRows = weekHasDroppedWorkspaceRows
        self.localWorkspaceEvidenceComplete = localWorkspaceEvidenceComplete
    }
}

public struct ActiveInterval: Codable, Equatable, Sendable {
    public let startSec, endSec: Int
    public let model: String?
    public var durationSeconds: Int { endSec - startSec }

    public init(startSec: Int, endSec: Int, model: String? = nil) {
        (self.startSec, self.endSec, self.model) = (startSec, endSec, model)
    }
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        startSec = try c.decode(Int.self)
        endSec = try c.decode(Int.self)
        model = c.isAtEnd ? nil : try c.decodeIfPresent(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(startSec)
        try c.encode(endSec)
        try c.encode(model)
    }
}

/// Exact half-open UTC epoch interval `[startEpoch, endEpoch)` retained in memory and optionally persisted
/// on v7 `ArchivedDay`/`ArchivedTimeLayer` records so DST fall-back repeated hours never falsely collide
/// or lose absolute timestamps across restarts and timezone switches (P0-01 / R6 M1).
public struct UTCEpochInterval: Codable, Equatable, Hashable, Sendable {
    public let startEpoch: Int
    public let endEpoch: Int
    public let model: String?
    public var durationSeconds: Int { max(0, endEpoch &- startEpoch) }

    public init(startEpoch: Int, endEpoch: Int, model: String? = nil) {
        self.startEpoch = startEpoch
        self.endEpoch = endEpoch
        self.model = model
    }

    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        startEpoch = try c.decode(Int.self)
        endEpoch = try c.decode(Int.self)
        model = c.isAtEnd ? nil : try c.decodeIfPresent(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(startEpoch)
        try c.encode(endEpoch)
        try c.encode(model)
    }

    /// Unions overlapping/touching absolute UTC epoch intervals `[startEpoch, endEpoch)` (P0-01).
    public static func union(_ intervals: [UTCEpochInterval]) -> (intervals: [UTCEpochInterval], totalSeconds: Int) {
        let valid = intervals.filter { $0.endEpoch > $0.startEpoch }
            .sorted { $0.startEpoch != $1.startEpoch ? $0.startEpoch < $1.startEpoch : $0.endEpoch < $1.endEpoch }
        guard !valid.isEmpty else { return ([], 0) }
        var merged: [UTCEpochInterval] = []
        merged.reserveCapacity(valid.count)
        for iv in valid {
            if let last = merged.last, iv.startEpoch <= last.endEpoch {
                if iv.endEpoch > last.endEpoch || (last.model == nil && iv.model != nil) {
                    merged[merged.count &- 1] = UTCEpochInterval(
                        startEpoch: last.startEpoch,
                        endEpoch: max(last.endEpoch, iv.endEpoch),
                        model: last.model ?? iv.model
                    )
                }
            } else {
                merged.append(iv)
            }
        }
        let secs = merged.reduce(0) { $0 &+ max(0, $1.endEpoch &- $1.startEpoch) }
        return (merged, secs)
    }
}

public struct DayTimeUsage: Codable, Equatable, Sendable {
    public let intervals: [ActiveInterval]
    public let totalSeconds: Int
    /// Optional in-memory exact UTC epoch intervals (never persisted to `DayTimeUsage` JSON wire format;
    /// persisted separately on `ArchivedDay`/`ArchivedTimeLayer` when needed for DST lossless round-trip).
    public let utcIntervals: [UTCEpochInterval]

    enum CodingKeys: String, CodingKey {
        case intervals, totalSeconds
    }

    public init(intervals: [ActiveInterval], totalSeconds: Int, utcIntervals: [UTCEpochInterval] = []) {
        self.intervals = intervals
        self.totalSeconds = totalSeconds
        self.utcIntervals = utcIntervals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        intervals = try c.decode([ActiveInterval].self, forKey: .intervals)
        totalSeconds = try c.decode(Int.self, forKey: .totalSeconds)
        utcIntervals = []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(intervals, forKey: .intervals)
        try c.encode(totalSeconds, forKey: .totalSeconds)
    }

    /// Value equality compares wire-level `(intervals, totalSeconds)` so JSON round-trip & oracle parity remain exact.
    public static func == (lhs: DayTimeUsage, rhs: DayTimeUsage) -> Bool {
        lhs.intervals == rhs.intervals && lhs.totalSeconds == rhs.totalSeconds
    }

    /// Full semantic equality including exact `utcIntervals` (R6 S2) for cache invalidation and hot-patching.
    public func semanticallyEqual(to other: DayTimeUsage) -> Bool {
        intervals == other.intervals && totalSeconds == other.totalSeconds && utcIntervals == other.utcIntervals
    }
}

public struct TimeData: Codable, Equatable, Sendable {
    public let gapMinutes: Int
    public var days: [String: DayTimeUsage]
    public init(gapMinutes: Int, days: [String: DayTimeUsage]) { (self.gapMinutes, self.days) = (gapMinutes, days) }
}

// MARK: - v2.3.0 Cost Drill-Down, Readable Black Box & Git Outcome Value Models

public struct ReplayToolCallCount: Codable, Equatable, Sendable {
    public let name: String
    public let count: Int
    public init(name: String, count: Int) {
        self.name = CoreKit.trim(name)
        self.count = max(0, count)
    }
}

public struct ReplayStepDigest: Codable, Equatable, Sendable {
    public let editedFiles: [String]
    public let readFiles: [String]
    public let commands: [String]
    public let toolCounts: [ReplayToolCallCount]
    public let errorCategory: String?
    public let gateToolName: String?

    public init(
        editedFiles: [String] = [],
        readFiles: [String] = [],
        commands: [String] = [],
        toolCounts: [ReplayToolCallCount] = [],
        errorCategory: String? = nil,
        gateToolName: String? = nil
    ) {
        self.editedFiles = editedFiles.compactMap(CoreKit.nonEmpty)
        self.readFiles = readFiles.compactMap(CoreKit.nonEmpty)
        self.commands = commands.compactMap(CoreKit.nonEmpty)
        self.toolCounts = toolCounts.filter { !$0.name.isEmpty && $0.count > 0 }
        self.errorCategory = CoreKit.nonEmpty(errorCategory)
        self.gateToolName = CoreKit.nonEmpty(gateToolName)
    }

    public var isEmpty: Bool {
        editedFiles.isEmpty && readFiles.isEmpty && commands.isEmpty
            && toolCounts.isEmpty && errorCategory == nil && gateToolName == nil
    }

    public var totalToolCalls: Int {
        toolCounts.reduce(0) { $0 + $1.count }
    }
}

public struct SessionSummaryDigest: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let workspaceLabel: String
    public let topology: SessionTopologyKind
    public let dominantModel: ModelClass
    public let durationSec: Double
    public let costUSD: Double
    public let totalTokens: Int
    public let startedAt: Double
    public let isPlayable: Bool
    public let isLive: Bool
    public let source: AgentSource

    public init(
        id: String,
        title: String,
        workspaceLabel: String = "",
        topology: SessionTopologyKind = .solo,
        dominantModel: ModelClass = .other,
        durationSec: Double = 0,
        costUSD: Double = 0,
        totalTokens: Int = 0,
        startedAt: Double = 0,
        isPlayable: Bool = true,
        isLive: Bool = false,
        source: AgentSource = .antigravity
    ) {
        self.id = id
        self.title = CoreKit.nonEmpty(title) ?? "Session \(id.prefix(8))"
        self.workspaceLabel = workspaceLabel
        self.topology = topology
        self.dominantModel = dominantModel
        self.durationSec = CoreKit.nonNeg(durationSec)
        self.costUSD = CoreKit.nonNeg(costUSD)
        self.totalTokens = max(0, totalTokens)
        self.startedAt = CoreKit.nonNeg(startedAt)
        self.isPlayable = isPlayable
        self.isLive = isLive
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case id, title, workspaceLabel, topology, dominantModel, durationSec, costUSD, totalTokens, startedAt, isPlayable, isLive, source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        let rawTitle = try c.decodeIfPresent(String.self, forKey: .title)
        title = CoreKit.nonEmpty(rawTitle) ?? "Session \(id.prefix(8))"
        workspaceLabel = try c.decodeIfPresent(String.self, forKey: .workspaceLabel) ?? ""
        topology = try c.decodeIfPresent(SessionTopologyKind.self, forKey: .topology) ?? .solo
        dominantModel = try c.decodeIfPresent(ModelClass.self, forKey: .dominantModel) ?? .other
        durationSec = CoreKit.nonNeg(try c.decodeIfPresent(Double.self, forKey: .durationSec) ?? 0)
        costUSD = CoreKit.nonNeg(try c.decodeIfPresent(Double.self, forKey: .costUSD) ?? 0)
        totalTokens = max(0, try c.decodeIfPresent(Int.self, forKey: .totalTokens) ?? 0)
        startedAt = CoreKit.nonNeg(try c.decodeIfPresent(Double.self, forKey: .startedAt) ?? 0)
        isPlayable = try c.decodeIfPresent(Bool.self, forKey: .isPlayable) ?? true
        isLive = try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false
        source = try c.decodeIfPresent(AgentSource.self, forKey: .source) ?? .antigravity
    }
}

// MARK: - v3.1.0 Multi-Harness Sovereign Ledger Value Models

public enum AgentSource: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case antigravity = "antigravity"
    case codex       = "codex"
    case claudeCode  = "claudeCode"

    public var badgeCode: String {
        switch self {
        case .antigravity: "AGY"
        case .codex:       "CDX"
        case .claudeCode:  "CC"
        }
    }

    public var shortLabel: String {
        switch self {
        case .antigravity: "AGY"
        case .codex:       "CODEX"
        case .claudeCode:  "CLAUDE"
        }
    }

    public var displayName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex:       "Codex"
        case .claudeCode:  "Claude Code"
        }
    }

    public var homeDirectoryHint: String {
        switch self {
        case .antigravity: "~/.gemini"
        case .codex:       "~/.codex"
        case .claudeCode:  "~/.claude"
        }
    }

    public var maskBit: Int {
        switch self {
        case .antigravity: 1 << 0
        case .codex:       1 << 1
        case .claudeCode:  1 << 2
        }
    }
}

public enum UsageSourceFilter: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case all         = "all"
    case antigravity = "antigravity"
    case codex       = "codex"
    case claudeCode  = "claudeCode"

    public init(source: AgentSource) {
        switch source {
        case .antigravity: self = .antigravity
        case .codex:       self = .codex
        case .claudeCode:  self = .claudeCode
        }
    }

    public var agentSource: AgentSource? {
        switch self {
        case .all:         nil
        case .antigravity: .antigravity
        case .codex:       .codex
        case .claudeCode:  .claudeCode
        }
    }

    public var pillLabel: String {
        switch self {
        case .all:         "ALL"
        case .antigravity: "AGY"
        case .codex:       "CODEX"
        case .claudeCode:  "CLAUDE"
        }
    }
}

public enum ExternalModelBucket: String, CaseIterable, Codable, Equatable, Sendable {
    case gptAstra      = "gpt_astra"
    case gptSol        = "gpt_sol"
    case gptTerra      = "gpt_terra"
    case gptLuna       = "gpt_luna"
    case gptCodex      = "gpt_codex"
    case claudeFable   = "claude_fable"
    case claudeOpus    = "claude_opus"
    case claudeSonnet  = "claude_sonnet"
    case claudeHaiku   = "claude_haiku"
    case externalOther = "external_other"

    public var displayName: String {
        switch self {
        case .gptAstra:      "GPT Astra"
        case .gptSol:        "GPT Sol"
        case .gptTerra:      "GPT Terra"
        case .gptLuna:       "GPT Luna"
        case .gptCodex:      "GPT Codex"
        case .claudeFable:   "Claude Fable"
        case .claudeOpus:    "Claude Opus"
        case .claudeSonnet:  "Claude Sonnet"
        case .claudeHaiku:   "Claude Haiku"
        case .externalOther: "Other"
        }
    }

    public var shortCode: String {
        switch self {
        case .gptAstra:      "AST"
        case .gptSol:        "SOL"
        case .gptTerra:      "TER"
        case .gptLuna:       "LUN"
        case .gptCodex:      "CDX"
        case .claudeFable:   "FBL"
        case .claudeOpus:    "OPS"
        case .claudeSonnet:  "SNT"
        case .claudeHaiku:   "HKU"
        case .externalOther: "OTH"
        }
    }

    public var fallbackModelClass: ModelClass {
        switch self {
        case .gptAstra:      .carbon
        case .gptSol:        .argon
        case .gptTerra:      .neon
        case .gptLuna:       .neon
        case .gptCodex:      .neon
        case .claudeFable:   .carbon
        case .claudeOpus:    .claude
        case .claudeSonnet:  .claude
        case .claudeHaiku:   .flash
        case .externalOther: .other
        }
    }

    public static func classify(_ raw: String, source: AgentSource) -> ExternalModelBucket {
        let s = CoreKit.trim(raw).lowercased()
        if s.isEmpty || s == "unknown" || s.hasPrefix("<") { return .externalOther }
        switch source {
        case .codex:
            if s.contains("-terra") { return .gptTerra }
            if s.contains("-luna") { return .gptLuna }
            if s.contains("astra") { return .gptAstra }
            if s.contains("-sol") || s.hasSuffix("sol") { return .gptSol }
            if s.contains("gpt") || s.contains("codex") || s.hasPrefix("o1") || s.hasPrefix("o3") || s.hasPrefix("o4") {
                return .gptCodex
            }
            if s.contains("fable") { return .claudeFable }
            if s.contains("opus") { return .claudeOpus }
            if s.contains("sonnet") { return .claudeSonnet }
            if s.contains("haiku") { return .claudeHaiku }
            return .externalOther
        case .claudeCode:
            if s.contains("fable") { return .claudeFable }
            if s.contains("opus") { return .claudeOpus }
            if s.contains("sonnet") { return .claudeSonnet }
            if s.contains("haiku") { return .claudeHaiku }
            if s.contains("-terra") { return .gptTerra }
            if s.contains("-luna") { return .gptLuna }
            if s.contains("astra") { return .gptAstra }
            if s.contains("-sol") || s.hasSuffix("sol") { return .gptSol }
            if s.contains("gpt") || s.contains("codex") { return .gptCodex }
            return .externalOther
        case .antigravity:
            return .externalOther
        }
    }
}

public enum SessionDrillDownFilter: Equatable, Hashable, Sendable {
    case day(String)
    case workspace(name: String, startEpoch: Double, endEpoch: Double)
}

public enum WorkspaceGitRepoStatus: String, Codable, Equatable, Sendable {
    case gitRepo
    case nonGitDirectory
    case missingDirectory
}

public struct WorkspaceGitOutcome: Codable, Equatable, Sendable {
    public let workspaceName: String
    public let status: WorkspaceGitRepoStatus
    public let commitCount: Int
    public let insertions: Int
    public let deletions: Int
    public let hasUncommittedChanges: Bool
    public let isAmbiguousRepoName: Bool
    /// True only when this Git outcome was resolved from the exact local cost-contributing workspace path(s)
    /// matching a single unambiguous Git repository root for the active scope (P0-07).
    public let hasVerifiedMatchingRepoRoot: Bool

    public init(
        workspaceName: String,
        status: WorkspaceGitRepoStatus,
        commitCount: Int = 0,
        insertions: Int = 0,
        deletions: Int = 0,
        hasUncommittedChanges: Bool = false,
        isAmbiguousRepoName: Bool = false,
        hasVerifiedMatchingRepoRoot: Bool = true
    ) {
        self.workspaceName = workspaceName
        self.status = status
        self.commitCount = max(0, commitCount)
        self.insertions = max(0, insertions)
        self.deletions = max(0, deletions)
        self.hasUncommittedChanges = hasUncommittedChanges
        self.isAmbiguousRepoName = isAmbiguousRepoName
        self.hasVerifiedMatchingRepoRoot = hasVerifiedMatchingRepoRoot
    }

    enum CodingKeys: String, CodingKey {
        case workspaceName, status, commitCount, insertions, deletions, hasUncommittedChanges, isAmbiguousRepoName, hasVerifiedMatchingRepoRoot
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaceName = try c.decode(String.self, forKey: .workspaceName)
        status = try c.decode(WorkspaceGitRepoStatus.self, forKey: .status)
        commitCount = max(0, try c.decodeIfPresent(Int.self, forKey: .commitCount) ?? 0)
        insertions = max(0, try c.decodeIfPresent(Int.self, forKey: .insertions) ?? 0)
        deletions = max(0, try c.decodeIfPresent(Int.self, forKey: .deletions) ?? 0)
        hasUncommittedChanges = try c.decodeIfPresent(Bool.self, forKey: .hasUncommittedChanges) ?? false
        isAmbiguousRepoName = try c.decodeIfPresent(Bool.self, forKey: .isAmbiguousRepoName) ?? false
        hasVerifiedMatchingRepoRoot = try c.decodeIfPresent(Bool.self, forKey: .hasVerifiedMatchingRepoRoot) ?? true
    }

    public var isGitRepo: Bool { status == .gitRepo }
    public var hasCommits: Bool { status == .gitRepo && commitCount > 0 }
}

public struct GitOutcomeQueryWindow: Hashable, Equatable, Sendable {
    public let rangeKey: String
    public let startDate: Date
    public let endDate: Date

    public init(rangeKey: String, startDate: Date, endDate: Date) {
        self.rangeKey = rangeKey
        self.startDate = startDate
        self.endDate = endDate
    }
}

// MARK: - Cross-Harness Delegation Manifest Model (Shared by Core_Sessions & Core_Replay)

public enum DelegationState: String, Codable, Equatable, Sendable {
    case starting
    case running
    case done
    case needParentInput = "need_parent_input"
    case blocked
    case failed
    case humanTakeover = "human_takeover"
    case cancelled
    case unknown

    public init(raw: String?) {
        let norm = raw.map { CoreKit.trim($0).lowercased() } ?? ""
        self = DelegationState(rawValue: norm) ?? .unknown
    }

    public var isActive: Bool { self == .starting || self == .running }
    public var isTerminal: Bool { !isActive && self != .unknown }
    public var isFault: Bool { self == .failed || self == .blocked }
    public var needsParentInput: Bool { self == .needParentInput }
}

public struct DelegationTimings: Hashable, Sendable {
    public let spawnedAt: Date?
    public let initializedAt: Date?
    public let threadReadyAt: Date?
    public let turnStartedAt: Date?
    public let firstEventAt: Date?
    public let turnCompletedAt: Date?
    public let finalizedAt: Date?

    public init(
        spawnedAt: Date? = nil,
        initializedAt: Date? = nil,
        threadReadyAt: Date? = nil,
        turnStartedAt: Date? = nil,
        firstEventAt: Date? = nil,
        turnCompletedAt: Date? = nil,
        finalizedAt: Date? = nil
    ) {
        self.spawnedAt = spawnedAt
        self.initializedAt = initializedAt
        self.threadReadyAt = threadReadyAt
        self.turnStartedAt = turnStartedAt
        self.firstEventAt = firstEventAt
        self.turnCompletedAt = turnCompletedAt
        self.finalizedAt = finalizedAt
    }
}

public struct DelegationManifestRecord: Equatable, Sendable {
    public let schemaVersion: Int
    public let jobId: String
    public let parentConversationId: String?
    public let rootConversationId: String?
    public let parentAppDataDir: String?
    public let parentSource: AgentSource
    public let childSource: AgentSource
    public let childThreadId: String?
    public let childPid: Int?
    public let supervisorPid: Int?
    public let repoRoot: String?
    public let workDir: String?
    public let isWorktree: Bool
    public let baseCommit: String?
    public let title: String?
    public let model: String?
    public let effort: String?
    public let mode: String?
    public let round: Int
    public let state: DelegationState
    public let lastTool: String?
    public let lastEventAt: Date?
    public let startedAt: Date?
    public let endedAt: Date?
    public let errorSummary: String?
    public let takeoverCommand: String?
    public let harness: String?

    /// Preserve the original token for URL validation. Legacy matching trims IDs.
    let rawChildThreadId: String?
    public let backend: String?
    public let phase: String?
    public let activeTurnId: String?
    public let controlSocketPath: String?
    public let managedWorktree: Bool
    public let jobDir: String?
    public let timings: DelegationTimings?
    public let manifestDir: String?

    public var effectiveParentId: String? { parentConversationId ?? rootConversationId }
    public var effectiveWorkDir: String? { workDir ?? repoRoot }
    public var startedAtEpoch: Double? { startedAt?.timeIntervalSince1970 }
    public var lastEventAtEpoch: Double? { lastEventAt?.timeIntervalSince1970 }
    public var endedAtEpoch: Double? { endedAt?.timeIntervalSince1970 }

    public init(
        schemaVersion: Int = 1,
        jobId: String,
        parentConversationId: String? = nil,
        rootConversationId: String? = nil,
        parentAppDataDir: String? = nil,
        parentSource: AgentSource = .antigravity,
        childSource: AgentSource = .codex,
        childThreadId: String? = nil,
        childPid: Int? = nil,
        supervisorPid: Int? = nil,
        repoRoot: String? = nil,
        workDir: String? = nil,
        isWorktree: Bool = false,
        baseCommit: String? = nil,
        title: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        mode: String? = nil,
        round: Int = 1,
        state: DelegationState = .starting,
        lastTool: String? = nil,
        lastEventAt: Date? = nil,
        startedAt: Date? = nil,
        endedAt: Date? = nil,
        errorSummary: String? = nil,
        takeoverCommand: String? = nil,
        harness: String? = nil,
        backend: String? = nil,
        phase: String? = nil,
        activeTurnId: String? = nil,
        controlSocketPath: String? = nil,
        managedWorktree: Bool = false,
        jobDir: String? = nil,
        timings: DelegationTimings? = nil,
        manifestDir: String? = nil
    ) {
        self.schemaVersion = max(1, schemaVersion)
        self.jobId = CoreKit.trim(jobId)
        self.parentConversationId = parentConversationId.flatMap(CoreKit.nonEmpty)
        self.rootConversationId = rootConversationId.flatMap(CoreKit.nonEmpty)
        self.parentAppDataDir = parentAppDataDir.flatMap(CoreKit.nonEmpty)
        self.parentSource = parentSource
        self.childSource = childSource
        self.rawChildThreadId = childThreadId
        self.childThreadId = childThreadId.flatMap(CoreKit.nonEmpty)
        self.childPid = childPid.flatMap { $0 > 0 ? $0 : nil }
        self.supervisorPid = supervisorPid.flatMap { $0 > 0 ? $0 : nil }
        self.repoRoot = repoRoot.flatMap(CoreKit.nonEmpty)
        self.workDir = workDir.flatMap(CoreKit.nonEmpty)
        self.isWorktree = isWorktree
        self.baseCommit = baseCommit.flatMap(CoreKit.nonEmpty)
        self.title = title.flatMap(CoreKit.nonEmpty)
        self.model = model.flatMap(CoreKit.nonEmpty)
        self.effort = effort.flatMap(CoreKit.nonEmpty)
        self.mode = mode.flatMap(CoreKit.nonEmpty)
        self.round = max(1, round)
        self.state = state
        self.lastTool = lastTool.flatMap(CoreKit.nonEmpty)
        self.lastEventAt = lastEventAt
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.errorSummary = errorSummary.flatMap(CoreKit.nonEmpty)
        self.takeoverCommand = takeoverCommand.flatMap(CoreKit.nonEmpty)
        self.harness = harness.flatMap(CoreKit.nonEmpty).map { $0.lowercased() }
        self.backend = backend
        self.phase = phase
        self.activeTurnId = activeTurnId
        self.controlSocketPath = controlSocketPath
        self.managedWorktree = managedWorktree
        self.jobDir = jobDir
        self.timings = timings
        self.manifestDir = manifestDir
    }
}

// MARK: - Stage 3 Conserved Multi-Source Attribution, Scan Diagnostics & Specimen Scope Models

public enum SourceScanStatus: String, Codable, Equatable, Sendable {
    case complete
    case partial
    case failed
}

public struct SourceScanDiagnostics: Equatable, Sendable {
    public let status: SourceScanStatus
    public let discoveredFileCount: Int
    public let readableFileCount: Int
    public let failedFileCount: Int
    public let failedDirectoryCount: Int
    public let missingDateRanges: [String]

    public var isComplete: Bool { status == .complete }
    public var isPartial: Bool { status == .partial }
    public var isFailed: Bool { status == .failed }
    public var hasErrors: Bool { failedFileCount > 0 || failedDirectoryCount > 0 || !missingDateRanges.isEmpty || status != .complete }

    public init(
        status: SourceScanStatus = .complete,
        discoveredFileCount: Int = 0,
        readableFileCount: Int = 0,
        failedFileCount: Int = 0,
        failedDirectoryCount: Int = 0,
        missingDateRanges: [String] = []
    ) {
        self.status = status
        self.discoveredFileCount = max(0, discoveredFileCount)
        self.readableFileCount = max(0, readableFileCount)
        self.failedFileCount = max(0, failedFileCount)
        self.failedDirectoryCount = max(0, failedDirectoryCount)
        self.missingDateRanges = missingDateRanges
    }

    public static let completeClean = SourceScanDiagnostics(status: .complete)

    public static func failedAll(
        discoveredFileCount: Int = 0,
        failedFileCount: Int = 0,
        failedDirectoryCount: Int = 0,
        missingDateRanges: [String] = []
    ) -> SourceScanDiagnostics {
        SourceScanDiagnostics(
            status: .failed,
            discoveredFileCount: discoveredFileCount,
            readableFileCount: 0,
            failedFileCount: failedFileCount,
            failedDirectoryCount: failedDirectoryCount,
            missingDateRanges: missingDateRanges
        )
    }

    public func merging(_ other: SourceScanDiagnostics) -> SourceScanDiagnostics {
        let mergedRanges = CoreKit.uniqueSorted(missingDateRanges + other.missingDateRanges)
        let nextStatus: SourceScanStatus
        if status == .failed && other.status == .failed {
            nextStatus = .failed
        } else if status == .complete && other.status == .complete && mergedRanges.isEmpty {
            nextStatus = .complete
        } else {
            nextStatus = .partial
        }
        return SourceScanDiagnostics(
            status: nextStatus,
            discoveredFileCount: discoveredFileCount &+ other.discoveredFileCount,
            readableFileCount: readableFileCount &+ other.readableFileCount,
            failedFileCount: failedFileCount &+ other.failedFileCount,
            failedDirectoryCount: failedDirectoryCount &+ other.failedDirectoryCount,
            missingDateRanges: mergedRanges
        )
    }
}

/// Timezone-aware Gregorian calendar identity for scan batches, current-month caches, and rollover checks.
public struct ScanCalendarIdentity: Hashable, Equatable, Sendable {
    public let localDayKey: String
    public let weekStartDayKey: String
    public let weekEndDayKey: String
    public let year: Int
    public let month: Int
    public let timeZoneId: String

    public var yearMonthKey: String { String(format: "%04d-%02d", year, month) }

    public init(
        localDayKey: String,
        weekStartDayKey: String,
        weekEndDayKey: String,
        year: Int,
        month: Int,
        timeZoneId: String
    ) {
        self.localDayKey = localDayKey
        self.weekStartDayKey = weekStartDayKey
        self.weekEndDayKey = weekEndDayKey
        self.year = year
        self.month = month
        self.timeZoneId = timeZoneId
    }

    public static func make(now: Date, timeZone: TimeZone = .autoupdatingCurrent) -> ScanCalendarIdentity {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        let civil = AppDate.daysFromCivil(year: y, month: m, day: d)
        let localKey = AppDate.formatDayKey(year: y, month: m, day: d)
        let monCivil = civil &- AppDate.daysFromMonday(civilDays: civil)
        let sunCivil = monCivil &+ 6
        return ScanCalendarIdentity(
            localDayKey: localKey,
            weekStartDayKey: AppDate.formatDayKey(civilDays: monCivil),
            weekEndDayKey: AppDate.formatDayKey(civilDays: sunCivil),
            year: y,
            month: m,
            timeZoneId: NativeScannerLogic.timeZoneStamp(for: timeZone)
        )
    }

    /// Returns the 7 Gregorian day keys (`YYYY-MM-DD`, Monday..Sunday) for the week containing `dayKey`.
    public static func weekDayKeys(containingDayKey dayKey: String) -> [String] {
        guard let c = AppDate.parseDayKeyComponents(dayKey, minYear: 1970, maxYear: 9998) else { return [] }
        let civil = AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day)
        let mon = civil &- AppDate.daysFromMonday(civilDays: civil)
        return (0..<7).map { AppDate.formatDayKey(civilDays: mon &+ $0) }
    }

    /// Returns the full `[firstWeekMondayKey, lastWeekSundayKey]` Gregorian span covering every week row of `(year, month)`.
    public static func monthWeekSpan(year: Int, month: Int) -> (startDayKey: String, endDayKey: String)? {
        guard (1970...9998).contains(year), (1...12).contains(month) else { return nil }
        let firstCivil = AppDate.daysFromCivil(year: year, month: month, day: 1)
        let lastCivil = firstCivil &+ AppDate.gregorianDaysInMonth(year: year, month: month) &- 1
        let startMon = firstCivil &- AppDate.daysFromMonday(civilDays: firstCivil)
        let lastMon = lastCivil &- AppDate.daysFromMonday(civilDays: lastCivil)
        let endSun = lastMon &+ 6
        return (AppDate.formatDayKey(civilDays: startMon), AppDate.formatDayKey(civilDays: endSun))
    }
}

/// Complete immutable request identity for an Archival Specimen export session.
public struct SpecimenRequestKey: Hashable, Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let usageFilter: UsageSourceFilter
    public let effectiveSources: Set<AgentSource>
    public let enabledSources: Set<AgentSource>
    public let timeZoneId: String
    public let syncEnabled: Bool
    public let excludedDeviceIds: Set<String>
    public let monthDataRevision: UInt64
    public let yearDataRevision: UInt64
    public let deviceScopeRevision: UInt64
    public let calendarDayKey: String

    public var effectiveSourcesMask: Int {
        AgentSource.allCases.filter(effectiveSources.contains).reduce(0) { $0 | $1.maskBit }
    }

    public var enabledSourcesMask: Int {
        AgentSource.allCases.filter(enabledSources.contains).reduce(0) { $0 | $1.maskBit }
    }

    public init(
        year: Int,
        month: Int,
        usageFilter: UsageSourceFilter,
        effectiveSources: Set<AgentSource>,
        enabledSources: Set<AgentSource>,
        timeZoneId: String,
        syncEnabled: Bool = false,
        excludedDeviceIds: Set<String> = [],
        monthDataRevision: UInt64 = 0,
        yearDataRevision: UInt64 = 0,
        deviceScopeRevision: UInt64 = 0,
        calendarDayKey: String = ""
    ) {
        self.year = year
        self.month = month
        self.usageFilter = usageFilter
        self.effectiveSources = effectiveSources
        self.enabledSources = enabledSources
        self.timeZoneId = timeZoneId
        self.syncEnabled = syncEnabled
        self.excludedDeviceIds = excludedDeviceIds
        self.monthDataRevision = monthDataRevision
        self.yearDataRevision = yearDataRevision
        self.deviceScopeRevision = deviceScopeRevision
        self.calendarDayKey = calendarDayKey
    }

    /// Scope equivalence ignoring pure data-revision bumps so UI can distinguish a user scope switch from an in-scope refresh.
    public func matchesUserScope(_ other: SpecimenRequestKey) -> Bool {
        year == other.year
            && month == other.month
            && usageFilter == other.usageFilter
            && effectiveSources == other.effectiveSources
            && enabledSources == other.enabledSources
            && timeZoneId == other.timeZoneId
            && syncEnabled == other.syncEnabled
            && excludedDeviceIds == other.excludedDeviceIds
            && deviceScopeRevision == other.deviceScopeRevision
            && calendarDayKey == other.calendarDayKey
    }

    public func withUpdatedRevisions(
        monthDataRevision nextMonthRev: UInt64? = nil,
        yearDataRevision nextYearRev: UInt64? = nil,
        deviceScopeRevision nextDeviceRev: UInt64? = nil
    ) -> SpecimenRequestKey {
        SpecimenRequestKey(
            year: year,
            month: month,
            usageFilter: usageFilter,
            effectiveSources: effectiveSources,
            enabledSources: enabledSources,
            timeZoneId: timeZoneId,
            syncEnabled: syncEnabled,
            excludedDeviceIds: excludedDeviceIds,
            monthDataRevision: nextMonthRev ?? monthDataRevision,
            yearDataRevision: nextYearRev ?? yearDataRevision,
            deviceScopeRevision: nextDeviceRev ?? deviceScopeRevision,
            calendarDayKey: calendarDayKey
        )
    }
}

public struct SourceUsageShare: Equatable, Sendable {
    public let source: AgentSource
    public let costUSD: Double
    public let totalTokens: Int
    public let isAvailable: Bool
    public let isPartial: Bool

    public init(source: AgentSource, costUSD: Double, totalTokens: Int, isAvailable: Bool, isPartial: Bool = false) {
        self.source = source
        self.costUSD = CoreKit.nonNeg(costUSD)
        self.totalTokens = max(0, totalTokens)
        self.isAvailable = isAvailable
        self.isPartial = isPartial
    }
}

public struct UsageSourceBreakdown: Equatable, Sendable {
    public let requestedSources: Set<AgentSource>
    public let entries: [SourceUsageShare]
    public let totalCostUSD: Double
    public let totalTokens: Int
    public let modelSourcesById: [String: Set<AgentSource>]
    public let dailyModelSources: [String: [String: Set<AgentSource>]]
    public let workspaceKnownSourcesByName: [String: Set<AgentSource>]
    public let workspaceAttributionIsTop5Truncated: Bool
    public let workspaceSharesAreApproximate: Bool
    public let localWorkspaceCostByName: [String: Double]
    public let ambiguousLocalWorkspaceNames: Set<String>
    public let localWorkspaceCostIsIncomplete: Bool
    /// In-memory-only contributing local workspace directory paths per display name for the active effective scope (P0-07).
    /// NEVER persisted to archives, cloud sync shards, or Specimen exports.
    public let localWorkspacePathsByName: [String: Set<String>]
    public let missingSources: Set<AgentSource>
    public let partialSources: Set<AgentSource>
    public let hasRemoteData: Bool
    public let contributingRemoteDeviceCount: Int

    public var isComplete: Bool { missingSources.isEmpty && partialSources.isEmpty }
    public var availableSources: Set<AgentSource> { requestedSources.subtracting(missingSources) }
    public var completeSources: Set<AgentSource> { requestedSources.subtracting(missingSources).subtracting(partialSources) }

    public init(
        requestedSources: Set<AgentSource>,
        entries: [SourceUsageShare],
        totalCostUSD: Double,
        totalTokens: Int,
        modelSourcesById: [String: Set<AgentSource>] = [:],
        dailyModelSources: [String: [String: Set<AgentSource>]] = [:],
        workspaceKnownSourcesByName: [String: Set<AgentSource>] = [:],
        workspaceAttributionIsTop5Truncated: Bool = false,
        workspaceSharesAreApproximate: Bool? = nil,
        localWorkspaceCostByName: [String: Double] = [:],
        ambiguousLocalWorkspaceNames: Set<String> = [],
        localWorkspaceCostIsIncomplete: Bool = false,
        localWorkspacePathsByName: [String: Set<String>] = [:],
        missingSources: Set<AgentSource> = [],
        partialSources: Set<AgentSource> = [],
        hasRemoteData: Bool = false,
        contributingRemoteDeviceCount: Int = 0
    ) {
        self.requestedSources = requestedSources
        self.entries = entries
        self.totalCostUSD = CoreKit.nonNeg(totalCostUSD)
        self.totalTokens = max(0, totalTokens)
        self.modelSourcesById = modelSourcesById
        self.dailyModelSources = dailyModelSources
        self.workspaceKnownSourcesByName = workspaceKnownSourcesByName
        self.workspaceAttributionIsTop5Truncated = workspaceAttributionIsTop5Truncated
        self.workspaceSharesAreApproximate = workspaceSharesAreApproximate
            ?? (workspaceAttributionIsTop5Truncated || !missingSources.isEmpty || !partialSources.isEmpty)
        self.ambiguousLocalWorkspaceNames = ambiguousLocalWorkspaceNames
        self.localWorkspaceCostIsIncomplete = localWorkspaceCostIsIncomplete
        self.localWorkspacePathsByName = localWorkspacePathsByName
        if localWorkspaceCostIsIncomplete {
            self.localWorkspaceCostByName = [:]
        } else if ambiguousLocalWorkspaceNames.isEmpty {
            self.localWorkspaceCostByName = localWorkspaceCostByName
        } else {
            self.localWorkspaceCostByName = localWorkspaceCostByName.filter { !ambiguousLocalWorkspaceNames.contains($0.key) }
        }
        self.missingSources = missingSources
        self.partialSources = partialSources
        self.hasRemoteData = hasRemoteData
        self.contributingRemoteDeviceCount = max(0, contributingRemoteDeviceCount)
    }

    public func entry(for source: AgentSource) -> SourceUsageShare? {
        entries.first { $0.source == source }
    }

    /// Exact unrounded cost share in [0, 1], returning `nil` when denominator <= 0 or the source is unavailable.
    public func costFraction(for source: AgentSource) -> Double? {
        guard totalCostUSD > 0, let e = entry(for: source), e.isAvailable else { return nil }
        return CoreKit.clamp01(e.costUSD / totalCostUSD)
    }

    /// Exact unrounded token share in [0, 1], returning `nil` when denominator <= 0 or the source is unavailable.
    public func tokenFraction(for source: AgentSource) -> Double? {
        guard totalTokens > 0, let e = entry(for: source), e.isAvailable else { return nil }
        return CoreKit.clamp01(Double(e.totalTokens) / Double(totalTokens))
    }

    /// Ordered contributing sources for a model bucket ID across the active period.
    public func orderedSources(forModelId id: String) -> [AgentSource] {
        guard let set = modelSourcesById[id], !set.isEmpty else { return [] }
        return AgentSource.allCases.filter(set.contains)
    }

    /// Ordered contributing sources for a specific `(dayKey, modelId)` before cross-source daily merge.
    public func orderedSources(forDayKey dayKey: String, modelId: String) -> [AgentSource] {
        if let dayMap = dailyModelSources[dayKey] {
            let direct = dayMap[modelId] ?? dayMap[modelId.lowercased()]
            if let set = direct, !set.isEmpty {
                return AgentSource.allCases.filter(set.contains)
            }
            return []
        }
        return orderedSources(forModelId: modelId)
    }

    /// Ordered known contributing sources for a workspace name.
    public func orderedKnownSources(forWorkspaceName name: String) -> [AgentSource] {
        guard let set = workspaceKnownSourcesByName[name], !set.isEmpty else { return [] }
        return AgentSource.allCases.filter(set.contains)
    }

    /// Local-only cost for a workspace name in the active period (zero remote dollars; nil if ambiguous, truncated/incomplete, or unverified).
    public func localWorkspaceCost(forName name: String) -> Double? {
        guard !localWorkspaceCostIsIncomplete,
              !ambiguousLocalWorkspaceNames.contains(name),
              let v = localWorkspaceCostByName[name], v.isFinite, v > 0 else { return nil }
        return v
    }

    /// Single-denominator exact unrounded conservation check against an active Hero `PeriodUsage`.
    public func isConserved(against period: PeriodUsage) -> Bool {
        let sumCost = entries.reduce(0.0) { $0 + $1.costUSD }
        let sumTokens = entries.reduce(0) { $0 + $1.totalTokens }
        let periodCost = CoreKit.nonNeg(period.cost)
        return abs(sumCost - totalCostUSD) <= 1e-9
            && abs(totalCostUSD - periodCost) <= 1e-9
            && sumTokens == totalTokens
            && totalTokens == max(0, period.totalTokens)
    }

    public func withDailyModelSources(_ map: [String: [String: Set<AgentSource>]]) -> UsageSourceBreakdown {
        UsageSourceBreakdown(
            requestedSources: requestedSources,
            entries: entries,
            totalCostUSD: totalCostUSD,
            totalTokens: totalTokens,
            modelSourcesById: modelSourcesById,
            dailyModelSources: map,
            workspaceKnownSourcesByName: workspaceKnownSourcesByName,
            workspaceAttributionIsTop5Truncated: workspaceAttributionIsTop5Truncated,
            workspaceSharesAreApproximate: workspaceSharesAreApproximate,
            localWorkspaceCostByName: localWorkspaceCostByName,
            ambiguousLocalWorkspaceNames: ambiguousLocalWorkspaceNames,
            localWorkspaceCostIsIncomplete: localWorkspaceCostIsIncomplete,
            localWorkspacePathsByName: localWorkspacePathsByName,
            missingSources: missingSources,
            partialSources: partialSources,
            hasRemoteData: hasRemoteData,
            contributingRemoteDeviceCount: contributingRemoteDeviceCount
        )
    }

    public static let empty = UsageSourceBreakdown(
        requestedSources: [],
        entries: [],
        totalCostUSD: 0,
        totalTokens: 0
    )
}

public enum SpecimenScopeCompleteness: String, Equatable, Sendable {
    case complete
    case partial
    case missing
    case loading
}

/// Strictly scoped, zero-fallback archival data snapshot for `SpecimenCardSnapshot`.
public struct SpecimenSourceData: Equatable, Sendable {
    public let requestKey: SpecimenRequestKey?
    public let year: Int
    public let month: Int
    public let isCurrentMonth: Bool
    public let usageFilter: UsageSourceFilter
    public let enabledSources: Set<AgentSource>
    public let effectiveSources: Set<AgentSource>
    public let monthAvailableSources: Set<AgentSource>
    public let yearAvailableSources: Set<AgentSource>
    public let timeZoneId: String
    public let syncEnabled: Bool
    public let monthContributingRemoteDeviceCount: Int
    public let yearContributingRemoteDeviceCount: Int
    public let hasRemoteDevices: Bool
    public let observedAt: Date

    public let monthPeriod: PeriodUsage?
    public let monthBreakdown: UsageSourceBreakdown?
    public let monthCompleteness: SpecimenScopeCompleteness

    public let monthTimeData: TimeData?
    public let monthTimeHasEstimatedDuration: Bool
    public let monthTimeHasMergedOverlaps: Bool
    public let monthTimeEstimatedDayKeys: Set<String>
    public let monthTimeOverlappedDayKeys: Set<String>

    public let yearDays: [String: Int]?
    public let yearCompleteness: SpecimenScopeCompleteness
    public let yearTimeHasEstimatedDuration: Bool
    public let yearTimeHasMergedOverlaps: Bool
    public let yearTimeEstimatedDayKeys: Set<String>
    public let yearTimeOverlappedDayKeys: Set<String>

    public let weekDayKeys: [String]

    public var monthHasContributingRemoteData: Bool { monthContributingRemoteDeviceCount > 0 }
    public var yearHasContributingRemoteData: Bool { yearContributingRemoteDeviceCount > 0 }

    public var orderedEffectiveSources: [AgentSource] {
        AgentSource.allCases.filter(effectiveSources.contains)
    }

    public var orderedEnabledSources: [AgentSource] {
        AgentSource.allCases.filter(enabledSources.contains)
    }

    public var availableSources: Set<AgentSource> {
        switch (monthCompleteness, yearCompleteness) {
        case (.missing, _), (.loading, _):
            return yearAvailableSources
        case (_, .missing), (_, .loading):
            return monthAvailableSources
        default:
            return monthAvailableSources.intersection(yearAvailableSources)
        }
    }

    public init(
        requestKey: SpecimenRequestKey? = nil,
        year: Int,
        month: Int,
        isCurrentMonth: Bool,
        usageFilter: UsageSourceFilter,
        enabledSources: Set<AgentSource>,
        effectiveSources: Set<AgentSource>,
        monthAvailableSources: Set<AgentSource>,
        yearAvailableSources: Set<AgentSource>,
        timeZoneId: String = "",
        syncEnabled: Bool = false,
        monthContributingRemoteDeviceCount: Int = 0,
        yearContributingRemoteDeviceCount: Int = 0,
        hasRemoteDevices: Bool? = nil,
        observedAt: Date,
        monthPeriod: PeriodUsage?,
        monthBreakdown: UsageSourceBreakdown?,
        monthCompleteness: SpecimenScopeCompleteness,
        monthTimeData: TimeData?,
        monthTimeHasEstimatedDuration: Bool = false,
        monthTimeHasMergedOverlaps: Bool = false,
        monthTimeEstimatedDayKeys: Set<String> = [],
        monthTimeOverlappedDayKeys: Set<String> = [],
        yearDays: [String: Int]?,
        yearCompleteness: SpecimenScopeCompleteness,
        yearTimeHasEstimatedDuration: Bool = false,
        yearTimeHasMergedOverlaps: Bool = false,
        yearTimeEstimatedDayKeys: Set<String> = [],
        yearTimeOverlappedDayKeys: Set<String> = [],
        weekDayKeys: [String] = []
    ) {
        self.requestKey = requestKey
        self.year = year
        self.month = month
        self.isCurrentMonth = isCurrentMonth
        self.usageFilter = usageFilter
        self.enabledSources = enabledSources
        self.effectiveSources = effectiveSources
        self.monthAvailableSources = monthAvailableSources
        self.yearAvailableSources = yearAvailableSources
        self.timeZoneId = timeZoneId
        self.syncEnabled = syncEnabled
        self.monthContributingRemoteDeviceCount = max(0, monthContributingRemoteDeviceCount)
        self.yearContributingRemoteDeviceCount = max(0, yearContributingRemoteDeviceCount)
        self.hasRemoteDevices = hasRemoteDevices ?? (monthContributingRemoteDeviceCount > 0 || yearContributingRemoteDeviceCount > 0)
        self.observedAt = observedAt
        self.monthPeriod = monthPeriod
        self.monthBreakdown = monthBreakdown
        self.monthCompleteness = monthCompleteness
        self.monthTimeData = monthTimeData
        self.monthTimeHasEstimatedDuration = monthTimeHasEstimatedDuration || !monthTimeEstimatedDayKeys.isEmpty
        self.monthTimeHasMergedOverlaps = monthTimeHasMergedOverlaps || !monthTimeOverlappedDayKeys.isEmpty
        self.monthTimeEstimatedDayKeys = monthTimeEstimatedDayKeys
        self.monthTimeOverlappedDayKeys = monthTimeOverlappedDayKeys
        self.yearDays = yearDays
        self.yearCompleteness = yearCompleteness
        self.yearTimeHasEstimatedDuration = yearTimeHasEstimatedDuration || !yearTimeEstimatedDayKeys.isEmpty
        self.yearTimeHasMergedOverlaps = yearTimeHasMergedOverlaps || !yearTimeOverlappedDayKeys.isEmpty
        self.yearTimeEstimatedDayKeys = yearTimeEstimatedDayKeys
        self.yearTimeOverlappedDayKeys = yearTimeOverlappedDayKeys
        self.weekDayKeys = weekDayKeys
    }
}
