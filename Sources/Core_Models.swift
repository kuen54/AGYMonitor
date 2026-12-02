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

public struct PeriodUsage: Codable, Equatable, Sendable {
    public let cost: Double
    public let models: [ModelUsage]
    public let totalMessages, totalTokens: Int
    public var totalInput: Int { models.reduce(0) { $0 + $1.inputTokens } }
    public var totalOutput: Int { models.reduce(0) { $0 + $1.outputTokens } }
    public var totalCacheRead: Int { models.reduce(0) { $0 + $1.cacheRead } }
    public var totalCacheWrite: Int { models.reduce(0) { $0 + $1.cacheWrite } }

    public init(cost: Double, models: [ModelUsage], totalMessages: Int, totalTokens: Int) {
        (self.cost, self.models, self.totalMessages, self.totalTokens) = (cost, models, totalMessages, totalTokens)
    }
}

public struct DailyUsage: Codable, Identifiable, Equatable, Sendable {
    public var id: String { dateString }
    public let dateString: String
    public let day: Int
    public let cost: Double
    public let totalTokens: Int
    public let models: [ModelUsage]

    public init(dateString: String, day: Int, cost: Double, totalTokens: Int, models: [ModelUsage]) {
        (self.dateString, self.day, self.cost, self.totalTokens, self.models) = (dateString, day, cost, totalTokens, models)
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
