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
    public let year, month: Int
    public let data: PeriodUsage
    public let lastUpdated: Date
    public var dailyBreakdown: [DailyUsage]?
    public var week: PeriodUsage?
    public var weekStart: String?
    public var time: TimeData?

    public init(
        year: Int, month: Int, data: PeriodUsage, lastUpdated: Date,
        dailyBreakdown: [DailyUsage]? = nil, week: PeriodUsage? = nil, weekStart: String? = nil, time: TimeData? = nil
    ) {
        (self.year, self.month, self.data, self.lastUpdated) = (year, month, data, lastUpdated)
        (self.dailyBreakdown, self.week, self.weekStart, self.time) = (dailyBreakdown, week, weekStart, time)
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

public struct DayTimeUsage: Codable, Equatable, Sendable {
    public let intervals: [ActiveInterval]
    public let totalSeconds: Int
    public init(intervals: [ActiveInterval], totalSeconds: Int) { (self.intervals, self.totalSeconds) = (intervals, totalSeconds) }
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

    public init(
        workspaceName: String,
        status: WorkspaceGitRepoStatus,
        commitCount: Int = 0,
        insertions: Int = 0,
        deletions: Int = 0,
        hasUncommittedChanges: Bool = false
    ) {
        self.workspaceName = workspaceName
        self.status = status
        self.commitCount = max(0, commitCount)
        self.insertions = max(0, insertions)
        self.deletions = max(0, deletions)
        self.hasUncommittedChanges = hasUncommittedChanges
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
