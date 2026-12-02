import Foundation

// Durable, monotonic per-day usage archive (never lowers tokens, messages, cost, or non-empty intervals).
public struct ArchivedModel: Codable, Equatable, Sendable {
    public var inputTokens, outputTokens, cacheRead, cacheWrite, messages: Int
    public var cost: Double
    public var totalTokens: Int { inputTokens + outputTokens + cacheRead + cacheWrite }

    public init(inputTokens: Int, outputTokens: Int, cacheRead: Int, cacheWrite: Int, messages: Int, cost: Double) {
        (self.inputTokens, self.outputTokens, self.cacheRead, self.cacheWrite, self.messages, self.cost) =
            (inputTokens, outputTokens, cacheRead, cacheWrite, messages, cost)
    }
}

public struct ArchivedDay: Codable, Equatable, Sendable {
    public var models: [String: ArchivedModel]
    public var timeSeconds: Int
    public var timeIntervals: [ActiveInterval]?
    public var cacheCliffs: Int
    public var cacheCliffCost: Double
    public var totalCost: Double { models.values.reduce(0) { $0 + $1.cost } }
    public var totalTokens: Int { models.values.reduce(0) { $0 + $1.totalTokens } }

    public init(
        models: [String: ArchivedModel] = [:], timeSeconds: Int = 0, timeIntervals: [ActiveInterval]? = nil,
        cacheCliffs: Int = 0, cacheCliffCost: Double = 0.0
    ) {
        (self.models, self.timeSeconds, self.timeIntervals) = (models, timeSeconds, timeIntervals)
        (self.cacheCliffs, self.cacheCliffCost) = (cacheCliffs, cacheCliffCost)
    }

    enum CodingKeys: String, CodingKey {
        case models, timeSeconds, timeIntervals, cacheCliffs, cacheCliffCost
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try c.decodeIfPresent([String: ArchivedModel].self, forKey: .models) ?? [:]
        timeSeconds = try c.decodeIfPresent(Int.self, forKey: .timeSeconds) ?? 0
        timeIntervals = try c.decodeIfPresent([ActiveInterval].self, forKey: .timeIntervals)
        cacheCliffs = try c.decodeIfPresent(Int.self, forKey: .cacheCliffs) ?? 0
        cacheCliffCost = try c.decodeIfPresent(Double.self, forKey: .cacheCliffCost) ?? 0.0
    }
}

public struct UsageArchiveData: Codable, Equatable, Sendable {
    public static let currentSchema = 3
    public var schemaVersion: Int
    public var days: [String: ArchivedDay]

    public init(schemaVersion: Int = UsageArchiveData.currentSchema, days: [String: ArchivedDay] = [:]) {
        (self.schemaVersion, self.days) = (schemaVersion, days)
    }
}

public enum UsageArchiveLogic {
    @discardableResult
    public static func mergeDay(_ day: DailyUsage, into data: inout UsageArchiveData) -> Bool {
        guard AppDate.isValidDayKey(day.dateString) else { return false }
        var stored = data.days[day.dateString] ?? ArchivedDay()
        var changed = false
        for m in day.models {
            let key = (ModelClass.parse(m.id) ?? ModelClass.classify(m.id)).rawValue
            let inc = ArchivedModel(
                inputTokens: max(0, m.inputTokens), outputTokens: max(0, m.outputTokens),
                cacheRead: max(0, m.cacheRead), cacheWrite: max(0, m.cacheWrite),
                messages: max(0, m.messages), cost: CoreKit.nonNeg(m.cost)
            )
            let cur = stored.models[key]
            if cur == nil && inc.totalTokens == 0 && inc.messages == 0 && inc.cost == 0 { continue }
            let merged: ArchivedModel = cur.map { c in
                let tok = inc.totalTokens >= c.totalTokens ? inc : c
                return ArchivedModel(
                    inputTokens: tok.inputTokens, outputTokens: tok.outputTokens,
                    cacheRead: tok.cacheRead, cacheWrite: tok.cacheWrite,
                    messages: max(c.messages, inc.messages), cost: max(CoreKit.nonNeg(c.cost), inc.cost)
                )
            } ?? inc
            if merged != cur {
                stored.models[key] = merged
                changed = true
            }
        }
        let nextCliffs = max(max(0, stored.cacheCliffs), max(0, day.cacheCliffs))
        let nextCliffCost = max(CoreKit.nonNeg(stored.cacheCliffCost), CoreKit.nonNeg(day.cacheCliffCost))
        if nextCliffs != stored.cacheCliffs || nextCliffCost != stored.cacheCliffCost {
            stored.cacheCliffs = nextCliffs
            stored.cacheCliffCost = nextCliffCost
            changed = true
        }
        if changed { data.days[day.dateString] = stored }
        return changed
    }

    @discardableResult
    public static func mergeDaily(_ daily: [DailyUsage]?, into data: inout UsageArchiveData) -> Set<String> {
        guard let daily else { return [] }
        return Set(daily.filter { mergeDay($0, into: &data) }.map(\.dateString))
    }

    @discardableResult
    public static func mergeTime(_ time: TimeData?, into data: inout UsageArchiveData) -> Set<String> {
        guard let time else { return [] }
        var changed: Set<String> = []
        for (key, dtu) in time.days where AppDate.isValidDayKey(key) && dtu.totalSeconds >= 0 && (dtu.totalSeconds > 0 || !dtu.intervals.isEmpty) {
            var stored = data.days[key] ?? ArchivedDay()
            if dtu.totalSeconds >= stored.timeSeconds {
                let nextIntervals = (!dtu.intervals.isEmpty || stored.timeIntervals?.isEmpty != false) ? dtu.intervals : stored.timeIntervals
                if stored.timeSeconds != dtu.totalSeconds || stored.timeIntervals != nextIntervals {
                    (stored.timeSeconds, stored.timeIntervals) = (dtu.totalSeconds, nextIntervals)
                    data.days[key] = stored
                    changed.insert(key)
                }
            }
        }
        return changed
    }

    @discardableResult
    public static func mergeYearSeconds(_ days: [String: Int], into data: inout UsageArchiveData) -> Set<String> {
        var changed: Set<String> = []
        for (key, seconds) in days where seconds > 0 && AppDate.isValidDayKey(key) {
            var stored = data.days[key] ?? ArchivedDay()
            if seconds > stored.timeSeconds {
                stored.timeSeconds = seconds
                data.days[key] = stored
                changed.insert(key)
            }
        }
        return changed
    }

    public static func dailyBreakdown(_ data: UsageArchiveData, yearMonth: String) -> [DailyUsage] {
        guard AppDate.isValidMonthKey(yearMonth) else { return [] }
        let prefix = yearMonth + "-"
        return data.days.keys.sorted().compactMap { dateStr in
            guard dateStr.hasPrefix(prefix), AppDate.isValidDayKey(dateStr),
                  let day = data.days[dateStr], !day.models.isEmpty, let dayNum = Int(dateStr.suffix(2)) else { return nil }
            let models: [ModelUsage] = ModelClass.allCases.compactMap { cls in
                guard let a = day.models[cls.rawValue], a.totalTokens != 0 || a.messages != 0 || a.cost != 0 else { return nil }
                return ModelUsage(id: cls.rawValue, name: cls.displayName, cost: a.cost, messages: a.messages, inputTokens: a.inputTokens, outputTokens: a.outputTokens, cacheRead: a.cacheRead, cacheWrite: a.cacheWrite)
            }
            guard !models.isEmpty else { return nil }
            return DailyUsage(
                dateString: dateStr, day: dayNum, cost: models.reduce(0) { $0 + $1.cost },
                totalTokens: models.reduce(0) { $0 + $1.totalTokens }, models: models,
                cacheCliffs: max(0, day.cacheCliffs), cacheCliffCost: CoreKit.nonNeg(day.cacheCliffCost)
            )
        }
    }

    public static func timeDays(_ data: UsageArchiveData, yearMonth: String) -> [String: DayTimeUsage] {
        guard AppDate.isValidMonthKey(yearMonth) else { return [:] }
        let prefix = yearMonth + "-"
        var out: [String: DayTimeUsage] = [:]
        for (key, day) in data.days where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) {
            let ivs = day.timeIntervals ?? []
            if day.timeSeconds > 0 || !ivs.isEmpty { out[key] = DayTimeUsage(intervals: ivs, totalSeconds: day.timeSeconds) }
        }
        return out
    }

    public static func yearSeconds(_ data: UsageArchiveData, year: Int) -> [String: Int] {
        guard (1970...9998).contains(year) else { return [:] }
        let prefix = String(format: "%04d-", year)
        var out: [String: Int] = [:]
        for (key, day) in data.days where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) && day.timeSeconds > 0 { out[key] = day.timeSeconds }
        return out
    }
}
