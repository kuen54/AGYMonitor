import Foundation

// Durable, monotonic per-source per-day usage archive (Schema v4).
// Never lowers tokens, messages, cost, cache cliffs, or non-empty intervals;
// isolates Antigravity, Codex, and Claude Code into independent source buckets so toggling external
// sources on/off produces zero drift and losslessly migrates Schema v2/v3 flat archives.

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
    public static let currentSchema = 4
    public var schemaVersion: Int
    public var sources: [AgentSource: [String: ArchivedDay]]

    /// Backward-compatible projection & mutator for the primary `.antigravity` source bucket.
    public var days: [String: ArchivedDay] {
        get { sources[.antigravity] ?? [:] }
        set {
            if newValue.isEmpty {
                sources.removeValue(forKey: .antigravity)
            } else {
                sources[.antigravity] = newValue
            }
        }
    }

    public var isEmpty: Bool {
        sources.values.allSatisfy(\.isEmpty)
    }

    public func days(for source: AgentSource) -> [String: ArchivedDay] {
        sources[source] ?? [:]
    }

    public init(schemaVersion: Int = UsageArchiveData.currentSchema, sources: [AgentSource: [String: ArchivedDay]]) {
        self.schemaVersion = schemaVersion
        self.sources = sources.filter { !$0.value.isEmpty }
    }

    public init(schemaVersion: Int = UsageArchiveData.currentSchema, days: [String: ArchivedDay] = [:]) {
        self.schemaVersion = schemaVersion
        self.sources = days.isEmpty ? [:] : [.antigravity: days]
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, sources, days
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0

        if rawVersion == 2 || rawVersion == 3 {
            // Lossless migration from flat v2/v3 shard (`days`) into Schema v4 `sources[.antigravity]`.
            let legacyDays = try c.decodeIfPresent([String: ArchivedDay].self, forKey: .days) ?? [:]
            self.schemaVersion = Self.currentSchema
            self.sources = legacyDays.isEmpty ? [:] : [.antigravity: legacyDays]
            return
        }

        if rawVersion == Self.currentSchema {
            self.schemaVersion = rawVersion
            if let rawSources = try c.decodeIfPresent([String: [String: ArchivedDay]].self, forKey: .sources) {
                var parsed: [AgentSource: [String: ArchivedDay]] = [:]
                for (rawKey, dayMap) in rawSources where !dayMap.isEmpty {
                    if let src = AgentSource(rawValue: rawKey) {
                        parsed[src] = dayMap
                    }
                }
                self.sources = parsed
            } else if let fallbackDays = try c.decodeIfPresent([String: ArchivedDay].self, forKey: .days), !fallbackDays.isEmpty {
                self.sources = [.antigravity: fallbackDays]
            } else {
                self.sources = [:]
            }
            return
        }

        // Older (<2) or future (>currentSchema) versions preserve their schemaVersion verbatim.
        self.schemaVersion = rawVersion
        if let rawSources = try c.decodeIfPresent([String: [String: ArchivedDay]].self, forKey: .sources) {
            var parsed: [AgentSource: [String: ArchivedDay]] = [:]
            for (rawKey, dayMap) in rawSources where !dayMap.isEmpty {
                if let src = AgentSource(rawValue: rawKey) { parsed[src] = dayMap }
            }
            self.sources = parsed
        } else if let legacyDays = try c.decodeIfPresent([String: ArchivedDay].self, forKey: .days), !legacyDays.isEmpty {
            self.sources = [.antigravity: legacyDays]
        } else {
            self.sources = [:]
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        var rawSources: [String: [String: ArchivedDay]] = [:]
        rawSources.reserveCapacity(sources.count)
        for src in AgentSource.allCases {
            if let dayMap = sources[src], !dayMap.isEmpty {
                rawSources[src.rawValue] = dayMap
            }
        }
        try c.encode(rawSources, forKey: .sources)
    }
}

public enum UsageArchiveLogic {
    private static func canonicalModelKey(_ rawId: String, for source: AgentSource) -> String {
        switch source {
        case .antigravity:
            return (ModelClass.parse(rawId) ?? ModelClass.classify(rawId)).rawValue
        case .codex, .claudeCode:
            if let bucket = ExternalModelBucket(rawValue: CoreKit.trim(rawId).lowercased()) {
                return bucket.rawValue
            }
            return ExternalModelBucket.classify(rawId, source: source).rawValue
        }
    }

    @discardableResult
    public static func mergeDay(_ day: DailyUsage, into data: inout UsageArchiveData, for source: AgentSource = .antigravity) -> Bool {
        guard AppDate.isValidDayKey(day.dateString) else { return false }
        var stored = data.sources[source]?[day.dateString] ?? ArchivedDay()
        var changed = false
        for m in day.models {
            let key = canonicalModelKey(m.id, for: source)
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
        if changed {
            var bucket = data.sources[source] ?? [:]
            bucket[day.dateString] = stored
            data.sources[source] = bucket
        }
        return changed
    }

    @discardableResult
    public static func mergeDaily(_ daily: [DailyUsage]?, into data: inout UsageArchiveData, for source: AgentSource = .antigravity) -> Set<String> {
        guard let daily else { return [] }
        return Set(daily.filter { mergeDay($0, into: &data, for: source) }.map(\.dateString))
    }

    @discardableResult
    public static func mergeTime(_ time: TimeData?, into data: inout UsageArchiveData, for source: AgentSource = .antigravity) -> Set<String> {
        guard let time else { return [] }
        var changed: Set<String> = []
        var bucket = data.sources[source] ?? [:]
        for (key, dtu) in time.days where AppDate.isValidDayKey(key) && dtu.totalSeconds >= 0 && (dtu.totalSeconds > 0 || !dtu.intervals.isEmpty) {
            var stored = bucket[key] ?? ArchivedDay()
            if dtu.totalSeconds >= stored.timeSeconds {
                let nextIntervals = (!dtu.intervals.isEmpty || stored.timeIntervals?.isEmpty != false) ? dtu.intervals : stored.timeIntervals
                if stored.timeSeconds != dtu.totalSeconds || stored.timeIntervals != nextIntervals {
                    (stored.timeSeconds, stored.timeIntervals) = (dtu.totalSeconds, nextIntervals)
                    bucket[key] = stored
                    changed.insert(key)
                }
            }
        }
        if !changed.isEmpty { data.sources[source] = bucket }
        return changed
    }

    @discardableResult
    public static func mergeYearSeconds(_ days: [String: Int], into data: inout UsageArchiveData, for source: AgentSource = .antigravity) -> Set<String> {
        var changed: Set<String> = []
        var bucket = data.sources[source] ?? [:]
        for (key, seconds) in days where seconds > 0 && AppDate.isValidDayKey(key) {
            var stored = bucket[key] ?? ArchivedDay()
            if seconds > stored.timeSeconds {
                stored.timeSeconds = seconds
                bucket[key] = stored
                changed.insert(key)
            }
        }
        if !changed.isEmpty { data.sources[source] = bucket }
        return changed
    }

    private static func singleSourceDailyBreakdown(_ srcDays: [String: ArchivedDay], yearMonth: String, source: AgentSource) -> [DailyUsage] {
        let prefix = yearMonth + "-"
        return srcDays.keys.sorted().compactMap { dateStr in
            guard dateStr.hasPrefix(prefix), AppDate.isValidDayKey(dateStr),
                  let day = srcDays[dateStr], !day.models.isEmpty, let dayNum = Int(dateStr.suffix(2)) else { return nil }
            let models: [ModelUsage]
            switch source {
            case .antigravity:
                models = ModelClass.allCases.compactMap { cls in
                    guard let a = day.models[cls.rawValue], a.totalTokens != 0 || a.messages != 0 || a.cost != 0 else { return nil }
                    return ModelUsage(
                        id: cls.rawValue, name: cls.displayName, cost: a.cost, messages: a.messages,
                        inputTokens: a.inputTokens, outputTokens: a.outputTokens, cacheRead: a.cacheRead, cacheWrite: a.cacheWrite
                    )
                }
            case .codex, .claudeCode:
                models = ExternalModelBucket.allCases.compactMap { b in
                    guard let a = day.models[b.rawValue], a.totalTokens != 0 || a.messages != 0 || a.cost != 0 else { return nil }
                    return ModelUsage(
                        id: b.rawValue, name: b.displayName, cost: a.cost, messages: a.messages,
                        inputTokens: a.inputTokens, outputTokens: a.outputTokens, cacheRead: a.cacheRead, cacheWrite: a.cacheWrite
                    )
                }
            }
            guard !models.isEmpty else { return nil }
            return DailyUsage(
                dateString: dateStr, day: dayNum, cost: models.reduce(0) { $0 + $1.cost },
                totalTokens: models.reduce(0) { $0 + $1.totalTokens }, models: models,
                cacheCliffs: max(0, day.cacheCliffs), cacheCliffCost: CoreKit.nonNeg(day.cacheCliffCost)
            )
        }
    }

    public static func dailyBreakdown(_ data: UsageArchiveData, yearMonth: String, sources: Set<AgentSource> = [.antigravity]) -> [DailyUsage] {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return [] }
        let ordered = AgentSource.allCases.filter(sources.contains)
        if ordered.count == 1, let only = ordered.first {
            return singleSourceDailyBreakdown(data.sources[only] ?? [:], yearMonth: yearMonth, source: only)
        }
        let lists = ordered.map { singleSourceDailyBreakdown(data.sources[$0] ?? [:], yearMonth: yearMonth, source: $0) }
        return ExternalParsersLogic.combineDailyBreakdowns(lists) ?? []
    }

    private static func combineArchivedDayTime(_ group: [ArchivedDay]) -> DayTimeUsage? {
        guard !group.isEmpty else { return nil }
        if group.count == 1 {
            let d = group[0]
            let ivs = d.timeIntervals ?? []
            guard d.timeSeconds > 0 || !ivs.isEmpty else { return nil }
            return DayTimeUsage(intervals: ivs, totalSeconds: d.timeSeconds)
        }
        var allIvs: [ActiveInterval] = []
        var intervalLessSeconds = 0
        var maxSingleSeconds = 0
        for d in group {
            let secs = max(0, d.timeSeconds)
            if secs > maxSingleSeconds { maxSingleSeconds = secs }
            if let ivs = d.timeIntervals, !ivs.isEmpty {
                allIvs.append(contentsOf: ivs)
            } else if secs > 0 {
                intervalLessSeconds &+= secs
            }
        }
        let union = allIvs.isEmpty ? DayTimeUsage(intervals: [], totalSeconds: 0) : ExternalParsersLogic.unionDayIntervals(allIvs)
        let combinedSecs = min(86_400, max(union.totalSeconds &+ intervalLessSeconds, maxSingleSeconds))
        guard combinedSecs > 0 || !union.intervals.isEmpty else { return nil }
        return DayTimeUsage(intervals: union.intervals, totalSeconds: combinedSecs)
    }

    public static func timeDays(_ data: UsageArchiveData, yearMonth: String, sources: Set<AgentSource> = [.antigravity]) -> [String: DayTimeUsage] {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return [:] }
        let prefix = yearMonth + "-"
        let ordered = AgentSource.allCases.filter(sources.contains)
        if ordered.count == 1, let only = ordered.first {
            var out: [String: DayTimeUsage] = [:]
            for (key, day) in data.sources[only] ?? [:] where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) {
                let ivs = day.timeIntervals ?? []
                if day.timeSeconds > 0 || !ivs.isEmpty {
                    out[key] = DayTimeUsage(intervals: ivs, totalSeconds: day.timeSeconds)
                }
            }
            return out
        }

        var keys = Set<String>()
        for src in ordered {
            for key in (data.sources[src]?.keys ?? [:].keys) where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) {
                keys.insert(key)
            }
        }
        var out: [String: DayTimeUsage] = [:]
        out.reserveCapacity(keys.count)
        for key in keys {
            let group = ordered.compactMap { src -> ArchivedDay? in
                guard let d = data.sources[src]?[key], d.timeSeconds > 0 || !(d.timeIntervals?.isEmpty ?? true) else { return nil }
                return d
            }
            if let combined = combineArchivedDayTime(group) {
                out[key] = combined
            }
        }
        return out
    }

    public static func yearSeconds(_ data: UsageArchiveData, year: Int, sources: Set<AgentSource> = [.antigravity]) -> [String: Int] {
        guard (1970...9998).contains(year), !sources.isEmpty else { return [:] }
        let prefix = String(format: "%04d-", year)
        let ordered = AgentSource.allCases.filter(sources.contains)
        if ordered.count == 1, let only = ordered.first {
            var out: [String: Int] = [:]
            for (key, day) in data.sources[only] ?? [:] where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) && day.timeSeconds > 0 {
                out[key] = day.timeSeconds
            }
            return out
        }

        var keys = Set<String>()
        for src in ordered {
            for (key, day) in data.sources[src] ?? [:]
            where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) && (day.timeSeconds > 0 || !(day.timeIntervals?.isEmpty ?? true)) {
                keys.insert(key)
            }
        }
        var out: [String: Int] = [:]
        out.reserveCapacity(keys.count)
        for key in keys {
            let group = ordered.compactMap { src -> ArchivedDay? in
                guard let d = data.sources[src]?[key], d.timeSeconds > 0 || !(d.timeIntervals?.isEmpty ?? true) else { return nil }
                return d
            }
            if let combined = combineArchivedDayTime(group), combined.totalSeconds > 0 {
                out[key] = combined.totalSeconds
            }
        }
        return out
    }
}
