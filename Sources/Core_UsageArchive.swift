import Foundation

// Durable, monotonic per-source per-day usage archive (Schema v5).
// Never lowers tokens, messages, cost, cache cliffs, workspaces, or non-empty intervals;
// isolates Antigravity, Codex, and Claude Code into independent source buckets so toggling external
// sources on/off produces zero drift, losslessly migrates Schema v2/v3/v4 archives, and provides
// pure multi-device aggregation (`MultiDeviceArchiveLogic`) where cross-device metrics are SUMMED
// and active-time intervals are UNIONED without ever persisting combined totals back into local shards.

public struct ArchivedModel: Codable, Equatable, Sendable {
    public var inputTokens, outputTokens, cacheRead, cacheWrite, messages: Int
    public var cost: Double
    public var totalTokens: Int { inputTokens + outputTokens + cacheRead + cacheWrite }

    public init(inputTokens: Int, outputTokens: Int, cacheRead: Int, cacheWrite: Int, messages: Int, cost: Double) {
        (self.inputTokens, self.outputTokens, self.cacheRead, self.cacheWrite, self.messages, self.cost) =
            (inputTokens, outputTokens, cacheRead, cacheWrite, messages, cost)
    }
}

public struct ArchivedWorkspace: Codable, Equatable, Sendable {
    public var cost: Double
    public var tokens: Int
    public var sessions: Int

    public init(cost: Double = 0.0, tokens: Int = 0, sessions: Int = 0) {
        self.cost = CoreKit.nonNeg(cost)
        self.tokens = max(0, tokens)
        self.sessions = max(0, sessions)
    }

    enum CodingKeys: String, CodingKey {
        case cost, tokens, sessions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cost = CoreKit.nonNeg(try c.decodeIfPresent(Double.self, forKey: .cost) ?? 0.0)
        tokens = max(0, try c.decodeIfPresent(Int.self, forKey: .tokens) ?? 0)
        sessions = max(0, try c.decodeIfPresent(Int.self, forKey: .sessions) ?? 0)
    }
}

public struct ArchivedDay: Codable, Equatable, Sendable {
    public var models: [String: ArchivedModel]
    public var timeSeconds: Int
    public var timeIntervals: [ActiveInterval]?
    public var cacheCliffs: Int
    public var cacheCliffCost: Double
    public var workspaces: [String: ArchivedWorkspace]?
    public var totalCost: Double { models.values.reduce(0) { $0 + $1.cost } }
    public var totalTokens: Int { models.values.reduce(0) { $0 + $1.totalTokens } }

    public init(
        models: [String: ArchivedModel] = [:],
        timeSeconds: Int = 0,
        timeIntervals: [ActiveInterval]? = nil,
        cacheCliffs: Int = 0,
        cacheCliffCost: Double = 0.0,
        workspaces: [String: ArchivedWorkspace]? = nil
    ) {
        (self.models, self.timeSeconds, self.timeIntervals) = (models, timeSeconds, timeIntervals)
        (self.cacheCliffs, self.cacheCliffCost) = (cacheCliffs, cacheCliffCost)
        self.workspaces = workspaces.flatMap { $0.isEmpty ? nil : $0 }
    }

    enum CodingKeys: String, CodingKey {
        case models, timeSeconds, timeIntervals, cacheCliffs, cacheCliffCost, workspaces
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try c.decodeIfPresent([String: ArchivedModel].self, forKey: .models) ?? [:]
        timeSeconds = try c.decodeIfPresent(Int.self, forKey: .timeSeconds) ?? 0
        timeIntervals = try c.decodeIfPresent([ActiveInterval].self, forKey: .timeIntervals)
        cacheCliffs = try c.decodeIfPresent(Int.self, forKey: .cacheCliffs) ?? 0
        cacheCliffCost = try c.decodeIfPresent(Double.self, forKey: .cacheCliffCost) ?? 0.0
        let rawWS = try c.decodeIfPresent([String: ArchivedWorkspace].self, forKey: .workspaces)
        workspaces = rawWS.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct UsageArchiveData: Codable, Equatable, Sendable {
    public static let currentSchema = 5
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

    private static func decodeSourcesMap(
        from container: KeyedDecodingContainer<CodingKeys>
    ) throws -> [AgentSource: [String: ArchivedDay]] {
        if let rawSources = try container.decodeIfPresent([String: [String: ArchivedDay]].self, forKey: .sources) {
            var parsed: [AgentSource: [String: ArchivedDay]] = [:]
            for (rawKey, dayMap) in rawSources where !dayMap.isEmpty {
                if let src = AgentSource(rawValue: rawKey) {
                    parsed[src] = dayMap
                }
            }
            return parsed
        }
        if let fallbackDays = try container.decodeIfPresent([String: ArchivedDay].self, forKey: .days), !fallbackDays.isEmpty {
            return [.antigravity: fallbackDays]
        }
        return [:]
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0

        if rawVersion == 2 || rawVersion == 3 {
            // Lossless migration from flat v2/v3 shard (`days`) into Schema v5 `sources[.antigravity]`.
            let legacyDays = try c.decodeIfPresent([String: ArchivedDay].self, forKey: .days) ?? [:]
            self.schemaVersion = Self.currentSchema
            self.sources = legacyDays.isEmpty ? [:] : [.antigravity: legacyDays]
            return
        }

        if rawVersion == 4 || rawVersion == Self.currentSchema {
            // Lossless migration from v4 (multi-source without workspaces) and native v5 (with workspaces).
            self.schemaVersion = Self.currentSchema
            self.sources = try Self.decodeSourcesMap(from: c)
            return
        }

        // Older (<2) or future (>currentSchema) versions preserve their schemaVersion verbatim.
        self.schemaVersion = rawVersion
        self.sources = try Self.decodeSourcesMap(from: c)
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
        if !day.workspaces.isEmpty {
            var wsMap = stored.workspaces ?? [:]
            var wsChanged = false
            for ws in day.workspaces {
                guard let name = CoreKit.nonEmpty(ws.name) else { continue }
                let inc = ArchivedWorkspace(cost: ws.cost, tokens: ws.tokens, sessions: ws.sessions)
                let cur = wsMap[name]
                if cur == nil && inc.tokens == 0 && inc.cost == 0 && inc.sessions == 0 { continue }
                let merged: ArchivedWorkspace = cur.map { c in
                    ArchivedWorkspace(
                        cost: max(CoreKit.nonNeg(c.cost), inc.cost),
                        tokens: max(max(0, c.tokens), inc.tokens),
                        sessions: max(max(0, c.sessions), inc.sessions)
                    )
                } ?? inc
                if merged != cur {
                    wsMap[name] = merged
                    wsChanged = true
                }
            }
            if wsChanged {
                stored.workspaces = wsMap.isEmpty ? nil : wsMap
                changed = true
            }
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

    internal static func reconstructWorkspaces(_ wsMap: [String: ArchivedWorkspace]?) -> [WorkspaceUsage] {
        guard let wsMap, !wsMap.isEmpty else { return [] }
        return wsMap.compactMap { rawName, ws -> WorkspaceUsage? in
            guard let name = CoreKit.nonEmpty(rawName) else { return nil }
            let cost = CoreKit.nonNeg(ws.cost)
            let tokens = max(0, ws.tokens)
            let sessions = max(0, ws.sessions)
            guard cost > 0 || tokens > 0 || sessions > 0 else { return nil }
            return WorkspaceUsage(name: name, cost: cost, tokens: tokens, sessions: sessions)
        }.sorted {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
            return $0.name < $1.name
        }
    }

    internal static func buildDailyUsage(dateStr: String, day: ArchivedDay, source: AgentSource) -> DailyUsage? {
        guard AppDate.isValidDayKey(dateStr), !day.models.isEmpty, let dayNum = Int(dateStr.suffix(2)) else { return nil }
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
            cacheCliffs: max(0, day.cacheCliffs), cacheCliffCost: CoreKit.nonNeg(day.cacheCliffCost),
            workspaces: reconstructWorkspaces(day.workspaces)
        )
    }

    private static func singleSourceDailyBreakdown(_ srcDays: [String: ArchivedDay], yearMonth: String, source: AgentSource) -> [DailyUsage] {
        let prefix = yearMonth + "-"
        return srcDays.keys.sorted().compactMap { dateStr in
            guard dateStr.hasPrefix(prefix), let day = srcDays[dateStr] else { return nil }
            return buildDailyUsage(dateStr: dateStr, day: day, source: source)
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

    internal static func combineArchivedDayTime(_ group: [ArchivedDay]) -> DayTimeUsage? {
        guard !group.isEmpty else { return nil }
        if group.count == 1 {
            let d = group[0]
            let ivs = d.timeIntervals ?? []
            guard d.timeSeconds > 0 || !ivs.isEmpty else { return nil }
            return DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, d.timeSeconds)))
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

// MARK: - Pure Multi-Device Aggregation Engine (Read/Projection-Only, Never Persisted Back to Local Shards)

public enum MultiDeviceArchiveLogic {
    private static let modelOrderRank: [String: Int] = {
        var r: [String: Int] = [:]
        var idx = 0
        for cls in ModelClass.allCases { r[cls.rawValue] = idx; idx += 1 }
        for ext in ExternalModelBucket.allCases { r[ext.rawValue] = idx; idx += 1 }
        return r
    }()

    @inline(__always)
    private static func neumaierAdd(_ sum: inout Double, _ comp: inout Double, _ val: Double) {
        let t = sum + val
        if abs(sum) >= abs(val) { comp += (sum - t) + val } else { comp += (val - t) + sum }
        sum = t
    }

    private static func activeRemoteShards(
        _ remoteDevices: [String: UsageArchiveData],
        excludingDeviceIds: Set<String> = []
    ) -> [UsageArchiveData] {
        remoteDevices.keys.sorted().compactMap { deviceId in
            guard !excludingDeviceIds.contains(deviceId),
                  let shard = remoteDevices[deviceId],
                  !shard.isEmpty else { return nil }
            return shard
        }
    }

    /// Sums tokens, cost, messages, cache cliffs, and workspaces across DIFFERENT devices for one `(source, dayKey)`,
    /// and unions active-time intervals (capped at 86,400s/day).
    private static func sumArchivedDaysAcrossDevices(_ group: [ArchivedDay]) -> ArchivedDay {
        guard !group.isEmpty else { return ArchivedDay() }
        if group.count == 1 {
            let d = group[0]
            var cleanModels: [String: ArchivedModel] = [:]
            for (k, m) in d.models {
                cleanModels[k] = ArchivedModel(
                    inputTokens: max(0, m.inputTokens),
                    outputTokens: max(0, m.outputTokens),
                    cacheRead: max(0, m.cacheRead),
                    cacheWrite: max(0, m.cacheWrite),
                    messages: max(0, m.messages),
                    cost: NativeScannerLogic.safeCost(CoreKit.nonNeg(m.cost))
                )
            }
            var cleanWS: [String: ArchivedWorkspace] = [:]
            if let wsMap = d.workspaces {
                for (name, w) in wsMap {
                    guard let clean = CoreKit.nonEmpty(name) else { continue }
                    let entry = ArchivedWorkspace(cost: NativeScannerLogic.safeCost(CoreKit.nonNeg(w.cost)), tokens: max(0, w.tokens), sessions: max(0, w.sessions))
                    if entry.cost > 0 || entry.tokens > 0 || entry.sessions > 0 {
                        cleanWS[clean] = entry
                    }
                }
            }
            let combinedTime = UsageArchiveLogic.combineArchivedDayTime([d])
            return ArchivedDay(
                models: cleanModels,
                timeSeconds: combinedTime?.totalSeconds ?? 0,
                timeIntervals: combinedTime.flatMap { $0.intervals.isEmpty ? nil : $0.intervals },
                cacheCliffs: max(0, d.cacheCliffs),
                cacheCliffCost: NativeScannerLogic.safeCost(CoreKit.nonNeg(d.cacheCliffCost)),
                workspaces: cleanWS.isEmpty ? nil : cleanWS
            )
        }

        var modelMap: [String: (inp: Int, out: Int, cr: Int, cw: Int, msgs: Int, cost: Double, comp: Double)] = [:]
        var wsMap: [String: (cost: Double, comp: Double, tokens: Int, sessions: Int)] = [:]
        var cliffs = 0
        var cliffCost = 0.0
        var cliffComp = 0.0

        for d in group {
            cliffs &+= max(0, d.cacheCliffs)
            neumaierAdd(&cliffCost, &cliffComp, CoreKit.nonNeg(d.cacheCliffCost))

            for (key, m) in d.models {
                var cur = modelMap[key] ?? (0, 0, 0, 0, 0, 0.0, 0.0)
                cur.inp &+= max(0, m.inputTokens)
                cur.out &+= max(0, m.outputTokens)
                cur.cr &+= max(0, m.cacheRead)
                cur.cw &+= max(0, m.cacheWrite)
                cur.msgs &+= max(0, m.messages)
                neumaierAdd(&cur.cost, &cur.comp, CoreKit.nonNeg(m.cost))
                modelMap[key] = cur
            }

            if let workspaces = d.workspaces {
                for (rawName, w) in workspaces {
                    guard let name = CoreKit.nonEmpty(rawName) else { continue }
                    var cur = wsMap[name] ?? (0.0, 0.0, 0, 0)
                    neumaierAdd(&cur.cost, &cur.comp, CoreKit.nonNeg(w.cost))
                    cur.tokens &+= max(0, w.tokens)
                    cur.sessions &+= max(0, w.sessions)
                    wsMap[name] = cur
                }
            }
        }

        var outModels: [String: ArchivedModel] = [:]
        outModels.reserveCapacity(modelMap.count)
        for (k, v) in modelMap {
            let cost = NativeScannerLogic.safeCost(v.cost + v.comp)
            let m = ArchivedModel(inputTokens: v.inp, outputTokens: v.out, cacheRead: v.cr, cacheWrite: v.cw, messages: v.msgs, cost: cost)
            if m.totalTokens != 0 || m.messages != 0 || m.cost != 0 {
                outModels[k] = m
            }
        }

        var outWS: [String: ArchivedWorkspace] = [:]
        outWS.reserveCapacity(wsMap.count)
        for (k, v) in wsMap {
            let cost = NativeScannerLogic.safeCost(v.cost + v.comp)
            if cost > 0 || v.tokens > 0 || v.sessions > 0 {
                outWS[k] = ArchivedWorkspace(cost: cost, tokens: v.tokens, sessions: v.sessions)
            }
        }

        let combinedTime = UsageArchiveLogic.combineArchivedDayTime(group)
        return ArchivedDay(
            models: outModels,
            timeSeconds: combinedTime?.totalSeconds ?? 0,
            timeIntervals: combinedTime.flatMap { $0.intervals.isEmpty ? nil : $0.intervals },
            cacheCliffs: cliffs,
            cacheCliffCost: NativeScannerLogic.safeCost(cliffCost + cliffComp),
            workspaces: outWS.isEmpty ? nil : outWS
        )
    }

    private struct CombineModelAccum {
        var name: String
        var cost = 0.0
        var costComp = 0.0
        var messages = 0
        var inputTokens = 0
        var outputTokens = 0
        var cacheRead = 0
        var cacheWrite = 0
    }

    private static func sumPeriods(_ items: [PeriodUsage], workspaceLimit: Int?) -> PeriodUsage {
        guard !items.isEmpty else { return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0) }
        var totalCost = 0.0, totalCostComp = 0.0
        var totalMsgs = 0, totalToks = 0, cliffs = 0
        var cliffCost = 0.0, cliffCostComp = 0.0
        var modelMap: [String: CombineModelAccum] = [:]
        var modelOrder: [String] = []
        var wsMap: [String: (cost: Double, comp: Double, tokens: Int, sessions: Int)] = [:]

        for p in items {
            neumaierAdd(&totalCost, &totalCostComp, CoreKit.nonNeg(p.cost))
            totalMsgs &+= max(0, p.totalMessages)
            totalToks &+= max(0, p.totalTokens)
            cliffs &+= max(0, p.cacheCliffs)
            neumaierAdd(&cliffCost, &cliffCostComp, CoreKit.nonNeg(p.cacheCliffCost))

            for m in p.models {
                if var prev = modelMap[m.id] {
                    neumaierAdd(&prev.cost, &prev.costComp, CoreKit.nonNeg(m.cost))
                    prev.messages &+= max(0, m.messages)
                    prev.inputTokens &+= max(0, m.inputTokens)
                    prev.outputTokens &+= max(0, m.outputTokens)
                    prev.cacheRead &+= max(0, m.cacheRead)
                    prev.cacheWrite &+= max(0, m.cacheWrite)
                    modelMap[m.id] = prev
                } else {
                    var acc = CombineModelAccum(name: m.name)
                    acc.cost = CoreKit.nonNeg(m.cost)
                    acc.messages = max(0, m.messages)
                    acc.inputTokens = max(0, m.inputTokens)
                    acc.outputTokens = max(0, m.outputTokens)
                    acc.cacheRead = max(0, m.cacheRead)
                    acc.cacheWrite = max(0, m.cacheWrite)
                    modelMap[m.id] = acc
                    modelOrder.append(m.id)
                }
            }

            for w in p.workspaces {
                guard let name = CoreKit.nonEmpty(w.name) else { continue }
                var cur = wsMap[name] ?? (0.0, 0.0, 0, 0)
                neumaierAdd(&cur.cost, &cur.comp, CoreKit.nonNeg(w.cost))
                cur.tokens &+= max(0, w.tokens)
                cur.sessions &+= max(0, w.sessions)
                wsMap[name] = cur
            }
        }

        let orderedModelIds = modelOrder.sorted { a, b in
            let ra = modelOrderRank[a] ?? Int.max
            let rb = modelOrderRank[b] ?? Int.max
            return ra != rb ? ra < rb : a < b
        }
        let mergedModels: [ModelUsage] = orderedModelIds.compactMap { id in
            guard let a = modelMap[id] else { return nil }
            let cost = NativeScannerLogic.safeCost(a.cost + a.costComp)
            let mu = ModelUsage(
                id: id,
                name: a.name,
                cost: cost,
                messages: a.messages,
                inputTokens: a.inputTokens,
                outputTokens: a.outputTokens,
                cacheRead: a.cacheRead,
                cacheWrite: a.cacheWrite
            )
            return (mu.totalTokens != 0 || mu.messages != 0 || mu.cost != 0) ? mu : nil
        }

        let allWS = wsMap.compactMap { name, v -> WorkspaceUsage? in
            let cost = NativeScannerLogic.safeCost(v.cost + v.comp)
            guard cost > 0 || v.tokens > 0 || v.sessions > 0 else { return nil }
            return WorkspaceUsage(name: name, cost: cost, tokens: v.tokens, sessions: v.sessions)
        }.sorted {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            if $0.sessions != $1.sessions { return $0.sessions > $1.sessions }
            return $0.name < $1.name
        }
        let sortedWS = workspaceLimit.map { allWS.count > $0 ? Array(allWS.prefix($0)) : allWS } ?? allWS

        return PeriodUsage(
            cost: NativeScannerLogic.safeCost(totalCost + totalCostComp),
            models: mergedModels,
            totalMessages: totalMsgs,
            totalTokens: totalToks,
            cacheCliffs: cliffs,
            cacheCliffCost: NativeScannerLogic.safeCost(cliffCost + cliffCostComp),
            workspaces: sortedWS
        )
    }

    private static func periodFromDaily(_ days: [DailyUsage], workspaceLimit: Int?) -> PeriodUsage {
        guard !days.isEmpty else { return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0) }
        let items = days.map {
            PeriodUsage(
                cost: $0.cost,
                models: $0.models,
                totalMessages: $0.models.reduce(0) { $0 + $1.messages },
                totalTokens: $0.totalTokens,
                cacheCliffs: $0.cacheCliffs,
                cacheCliffCost: $0.cacheCliffCost,
                workspaces: $0.workspaces
            )
        }
        return sumPeriods(items, workspaceLimit: workspaceLimit)
    }

    private static func combineDailyLists(_ lists: [[DailyUsage]]) -> [DailyUsage] {
        let flat = lists.flatMap { $0 }
        guard !flat.isEmpty else { return [] }
        var byDate: [String: [DailyUsage]] = [:]
        for d in flat where AppDate.isValidDayKey(d.dateString) {
            byDate[d.dateString, default: []].append(d)
        }
        return byDate.keys.sorted().compactMap { key -> DailyUsage? in
            guard let group = byDate[key], let first = group.first else { return nil }
            if group.count == 1 { return first }
            let merged = periodFromDaily(group, workspaceLimit: nil)
            return DailyUsage(
                dateString: key,
                day: first.day,
                cost: merged.cost,
                totalTokens: merged.totalTokens,
                models: merged.models,
                cacheCliffs: merged.cacheCliffs,
                cacheCliffCost: merged.cacheCliffCost,
                workspaces: merged.workspaces
            )
        }
    }

    private static func dailyFromShards(
        _ shards: [UsageArchiveData],
        sources: Set<AgentSource>,
        dayFilter: (String) -> Bool
    ) -> [DailyUsage] {
        guard !shards.isEmpty, !sources.isEmpty else { return [] }
        let ordered = AgentSource.allCases.filter(sources.contains)
        var perSourceLists: [[DailyUsage]] = []
        perSourceLists.reserveCapacity(ordered.count)

        for src in ordered {
            var dayKeys = Set<String>()
            for shard in shards {
                for key in (shard.sources[src]?.keys ?? [:].keys) where AppDate.isValidDayKey(key) && dayFilter(key) {
                    dayKeys.insert(key)
                }
            }
            guard !dayKeys.isEmpty else { continue }
            let srcList: [DailyUsage] = dayKeys.sorted().compactMap { key in
                let group = shards.compactMap { $0.sources[src]?[key] }
                guard !group.isEmpty else { return nil }
                let summed = sumArchivedDaysAcrossDevices(group)
                return UsageArchiveLogic.buildDailyUsage(dateStr: key, day: summed, source: src)
            }
            if !srcList.isEmpty { perSourceLists.append(srcList) }
        }
        if perSourceLists.isEmpty { return [] }
        if perSourceLists.count == 1 { return perSourceLists[0] }
        return combineDailyLists(perSourceLists)
    }

    private static func timeDaysFromShards(
        _ shards: [UsageArchiveData],
        extraLocalDays: [String: DayTimeUsage]? = nil,
        sources: Set<AgentSource>,
        dayFilter: (String) -> Bool
    ) -> [String: DayTimeUsage] {
        guard !sources.isEmpty else { return [:] }
        let ordered = AgentSource.allCases.filter(sources.contains)
        var allKeys = Set<String>()
        if let extraLocalDays {
            for (key, d) in extraLocalDays where AppDate.isValidDayKey(key) && dayFilter(key) && (d.totalSeconds > 0 || !d.intervals.isEmpty) {
                allKeys.insert(key)
            }
        }
        for shard in shards {
            for src in ordered {
                for (key, d) in shard.sources[src] ?? [:]
                where AppDate.isValidDayKey(key) && dayFilter(key) && (d.timeSeconds > 0 || !(d.timeIntervals?.isEmpty ?? true)) {
                    allKeys.insert(key)
                }
            }
        }
        var out: [String: DayTimeUsage] = [:]
        out.reserveCapacity(allKeys.count)
        for key in allKeys {
            var group: [ArchivedDay] = []
            if let local = extraLocalDays?[key], local.totalSeconds > 0 || !local.intervals.isEmpty {
                group.append(ArchivedDay(
                    timeSeconds: max(0, local.totalSeconds),
                    timeIntervals: local.intervals.isEmpty ? nil : local.intervals
                ))
            }
            for shard in shards {
                for src in ordered {
                    if let d = shard.sources[src]?[key], d.timeSeconds > 0 || !(d.timeIntervals?.isEmpty ?? true) {
                        group.append(d)
                    }
                }
            }
            if let combined = UsageArchiveLogic.combineArchivedDayTime(group) {
                out[key] = combined
            }
        }
        return out
    }

    // MARK: - Public Multi-Device Aggregation API

    /// Combines multiple peer devices' `UsageArchiveData` shards into a single aggregated `UsageArchiveData`.
    /// Cross-device tokens, costs, messages, cache cliffs, and workspaces are SUMMED (never maxed);
    /// active-time intervals are UNIONED (capped at 86,400s/day). Sources remain strictly isolated.
    /// NEVER write the returned combined archive back into the local device's archive or cloud shard!
    public static func combineRemoteShards(
        _ remoteDevices: [String: UsageArchiveData],
        excludingDeviceIds: Set<String> = []
    ) -> UsageArchiveData {
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return UsageArchiveData() }
        var combinedSources: [AgentSource: [String: ArchivedDay]] = [:]
        for src in AgentSource.allCases {
            var dayKeys = Set<String>()
            for shard in active {
                for key in (shard.sources[src]?.keys ?? [:].keys) where AppDate.isValidDayKey(key) {
                    dayKeys.insert(key)
                }
            }
            guard !dayKeys.isEmpty else { continue }
            var bucket: [String: ArchivedDay] = [:]
            bucket.reserveCapacity(dayKeys.count)
            for key in dayKeys {
                let group = active.compactMap { $0.sources[src]?[key] }
                guard !group.isEmpty else { continue }
                bucket[key] = sumArchivedDaysAcrossDevices(group)
            }
            if !bucket.isEmpty {
                combinedSources[src] = bucket
            }
        }
        return UsageArchiveData(schemaVersion: UsageArchiveData.currentSchema, sources: combinedSources)
    }

    // MARK: Remote-Only Queries

    public static func remoteDailyBreakdown(
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [DailyUsage] {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return [] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return [] }
        let prefix = yearMonth + "-"
        return dailyFromShards(active, sources: sources) { $0.hasPrefix(prefix) }
    }

    public static func remoteDailyInRange(
        remoteDevices: [String: UsageArchiveData],
        startDayKey: String,
        endDayKey: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [DailyUsage] {
        guard AppDate.isValidDayKey(startDayKey), AppDate.isValidDayKey(endDayKey),
              startDayKey <= endDayKey, !sources.isEmpty else { return [] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return [] }
        return dailyFromShards(active, sources: sources) { $0 >= startDayKey && $0 <= endDayKey }
    }

    public static func remotePeriodUsage(
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> PeriodUsage {
        let days = remoteDailyBreakdown(
            remoteDevices: remoteDevices,
            yearMonth: yearMonth,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds
        )
        return periodFromDaily(days, workspaceLimit: 5)
    }

    public static func remotePeriodUsageInRange(
        remoteDevices: [String: UsageArchiveData],
        startDayKey: String,
        endDayKey: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> PeriodUsage {
        let days = remoteDailyInRange(
            remoteDevices: remoteDevices,
            startDayKey: startDayKey,
            endDayKey: endDayKey,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds
        )
        return periodFromDaily(days, workspaceLimit: 5)
    }

    public static func remoteTimeDays(
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: DayTimeUsage] {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return [:] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return [:] }
        let prefix = yearMonth + "-"
        return timeDaysFromShards(active, sources: sources) { $0.hasPrefix(prefix) }
    }

    public static func remoteTimeDaysInRange(
        remoteDevices: [String: UsageArchiveData],
        startDayKey: String,
        endDayKey: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: DayTimeUsage] {
        guard AppDate.isValidDayKey(startDayKey), AppDate.isValidDayKey(endDayKey),
              startDayKey <= endDayKey, !sources.isEmpty else { return [:] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return [:] }
        return timeDaysFromShards(active, sources: sources) { $0 >= startDayKey && $0 <= endDayKey }
    }

    public static func remoteYearSeconds(
        remoteDevices: [String: UsageArchiveData],
        year: Int,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: Int] {
        guard (1970...9998).contains(year), !sources.isEmpty else { return [:] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return [:] }
        let prefix = String(format: "%04d-", year)
        let combined = timeDaysFromShards(active, sources: sources) { $0.hasPrefix(prefix) }
        var out: [String: Int] = [:]
        out.reserveCapacity(combined.count)
        for (k, v) in combined where v.totalSeconds > 0 { out[k] = v.totalSeconds }
        return out
    }

    // MARK: Local Archive + Remote Unified Queries (Historical Months & Year View)

    public static func dailyBreakdown(
        local: UsageArchiveData,
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [DailyUsage] {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return [] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        if active.isEmpty {
            return UsageArchiveLogic.dailyBreakdown(local, yearMonth: yearMonth, sources: sources)
        }
        let prefix = yearMonth + "-"
        var allShards: [UsageArchiveData] = []
        if !local.isEmpty { allShards.append(local) }
        allShards.append(contentsOf: active)
        return dailyFromShards(allShards, sources: sources) { $0.hasPrefix(prefix) }
    }

    public static func timeDays(
        local: UsageArchiveData,
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: DayTimeUsage] {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return [:] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        if active.isEmpty {
            return UsageArchiveLogic.timeDays(local, yearMonth: yearMonth, sources: sources)
        }
        let prefix = yearMonth + "-"
        var allShards: [UsageArchiveData] = []
        if !local.isEmpty { allShards.append(local) }
        allShards.append(contentsOf: active)
        return timeDaysFromShards(allShards, sources: sources) { $0.hasPrefix(prefix) }
    }

    public static func yearSeconds(
        local: UsageArchiveData,
        remoteDevices: [String: UsageArchiveData],
        year: Int,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: Int] {
        guard (1970...9998).contains(year), !sources.isEmpty else { return [:] }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        if active.isEmpty {
            return UsageArchiveLogic.yearSeconds(local, year: year, sources: sources)
        }
        let prefix = String(format: "%04d-", year)
        var allShards: [UsageArchiveData] = []
        if !local.isEmpty { allShards.append(local) }
        allShards.append(contentsOf: active)
        let combined = timeDaysFromShards(allShards, sources: sources) { $0.hasPrefix(prefix) }
        var out: [String: Int] = [:]
        out.reserveCapacity(combined.count)
        for (k, v) in combined where v.totalSeconds > 0 { out[k] = v.totalSeconds }
        return out
    }

    // MARK: Local Live Scan + Remote Unified Combiners (Current Month & archiveHistoryLocally == false)

    public static func combineLocalAndRemotePeriod(
        local: PeriodUsage,
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> PeriodUsage {
        let remoteDays = remoteDailyBreakdown(
            remoteDevices: remoteDevices,
            yearMonth: yearMonth,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds
        )
        guard !remoteDays.isEmpty else { return local }
        // Keep all remote workspaces before combining with local, then cap top 5 at the PeriodUsage boundary.
        let remotePeriod = periodFromDaily(remoteDays, workspaceLimit: nil)
        return sumPeriods([local, remotePeriod], workspaceLimit: 5)
    }

    public static func combineLocalAndRemotePeriod(
        local: PeriodUsage,
        remoteDevices: [String: UsageArchiveData],
        startDayKey: String,
        endDayKey: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> PeriodUsage {
        let remoteDays = remoteDailyInRange(
            remoteDevices: remoteDevices,
            startDayKey: startDayKey,
            endDayKey: endDayKey,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds
        )
        guard !remoteDays.isEmpty else { return local }
        let remotePeriod = periodFromDaily(remoteDays, workspaceLimit: nil)
        return sumPeriods([local, remotePeriod], workspaceLimit: 5)
    }

    public static func combineLocalAndRemoteDaily(
        local: [DailyUsage]?,
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [DailyUsage]? {
        let remoteDays = remoteDailyBreakdown(
            remoteDevices: remoteDevices,
            yearMonth: yearMonth,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds
        )
        guard !remoteDays.isEmpty else { return local }
        let merged = combineDailyLists([local ?? [], remoteDays])
        return merged.isEmpty ? nil : merged
    }

    public static func combineLocalAndRemoteTime(
        local: TimeData?,
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        extraStartDayKey: String? = nil,
        extraEndDayKey: String? = nil,
        sources: Set<AgentSource> = [.antigravity],
        gapMinutes: Int = 10,
        excludingDeviceIds: Set<String> = []
    ) -> TimeData? {
        guard AppDate.isValidMonthKey(yearMonth), !sources.isEmpty else { return local }
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        guard !active.isEmpty else { return local }

        let prefix = yearMonth + "-"
        let validExtraRange: (start: String, end: String)? = {
            guard let s = extraStartDayKey, let e = extraEndDayKey,
                  AppDate.isValidDayKey(s), AppDate.isValidDayKey(e), s <= e else { return nil }
            return (s, e)
        }()
        let localDayKeys = Set(local?.days.keys ?? [:].keys)
        let combined = timeDaysFromShards(active, extraLocalDays: local?.days, sources: sources) { key in
            if localDayKeys.contains(key) || key.hasPrefix(prefix) { return true }
            if let r = validExtraRange, key >= r.start && key <= r.end { return true }
            return false
        }
        if local == nil && combined.isEmpty { return nil }
        return TimeData(gapMinutes: local?.gapMinutes ?? gapMinutes, days: combined)
    }

    public static func combineLocalAndRemoteYearSeconds(
        localDays: [String: DayTimeUsage],
        remoteDevices: [String: UsageArchiveData],
        year: Int,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: Int] {
        guard (1970...9998).contains(year), !sources.isEmpty else { return [:] }
        let prefix = String(format: "%04d-", year)
        let active = activeRemoteShards(remoteDevices, excludingDeviceIds: excludingDeviceIds)
        if active.isEmpty {
            var out: [String: Int] = [:]
            for (k, v) in localDays where k.hasPrefix(prefix) && AppDate.isValidDayKey(k) && v.totalSeconds > 0 {
                out[k] = min(86_400, v.totalSeconds)
            }
            return out
        }
        let combined = timeDaysFromShards(active, extraLocalDays: localDays, sources: sources) { $0.hasPrefix(prefix) }
        var out: [String: Int] = [:]
        out.reserveCapacity(combined.count)
        for (k, v) in combined where v.totalSeconds > 0 { out[k] = v.totalSeconds }
        return out
    }

    public static func combineLocalAndRemoteYearSeconds(
        localSeconds: [String: Int],
        remoteDevices: [String: UsageArchiveData],
        year: Int,
        sources: Set<AgentSource> = [.antigravity],
        excludingDeviceIds: Set<String> = []
    ) -> [String: Int] {
        var asDays: [String: DayTimeUsage] = [:]
        asDays.reserveCapacity(localSeconds.count)
        for (k, secs) in localSeconds where secs > 0 {
            asDays[k] = DayTimeUsage(intervals: [], totalSeconds: min(86_400, secs))
        }
        return combineLocalAndRemoteYearSeconds(
            localDays: asDays,
            remoteDevices: remoteDevices,
            year: year,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds
        )
    }

    /// Unified current-month overlay combining local live scan metrics (Today, Week incl. cross-month weeks,
    /// Month, Daily Breakdown, and Active Time) with all remote peer device shards.
    public static func overlayCurrentMonth(
        localDaily: [DailyUsage]?,
        localTime: TimeData?,
        localToday: PeriodUsage,
        localWeek: PeriodUsage,
        localMonth: PeriodUsage,
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        todayKey: String,
        weekStartKey: String,
        weekEndKey: String,
        usageSources: Set<AgentSource> = [.antigravity],
        timeSources: Set<AgentSource>? = nil,
        gapMinutes: Int = 10,
        excludingDeviceIds: Set<String> = []
    ) -> CurrentMonthBundle {
        let effectiveTimeSources = timeSources ?? usageSources
        let unifiedToday = combineLocalAndRemotePeriod(
            local: localToday,
            remoteDevices: remoteDevices,
            startDayKey: todayKey,
            endDayKey: todayKey,
            sources: usageSources,
            excludingDeviceIds: excludingDeviceIds
        )
        let unifiedWeek = combineLocalAndRemotePeriod(
            local: localWeek,
            remoteDevices: remoteDevices,
            startDayKey: weekStartKey,
            endDayKey: weekEndKey,
            sources: usageSources,
            excludingDeviceIds: excludingDeviceIds
        )
        let unifiedMonth = combineLocalAndRemotePeriod(
            local: localMonth,
            remoteDevices: remoteDevices,
            yearMonth: yearMonth,
            sources: usageSources,
            excludingDeviceIds: excludingDeviceIds
        )
        let unifiedDaily = combineLocalAndRemoteDaily(
            local: localDaily,
            remoteDevices: remoteDevices,
            yearMonth: yearMonth,
            sources: usageSources,
            excludingDeviceIds: excludingDeviceIds
        )
        let unifiedTime = combineLocalAndRemoteTime(
            local: localTime,
            remoteDevices: remoteDevices,
            yearMonth: yearMonth,
            extraStartDayKey: weekStartKey,
            extraEndDayKey: weekEndKey,
            sources: effectiveTimeSources,
            gapMinutes: gapMinutes,
            excludingDeviceIds: excludingDeviceIds
        )
        return CurrentMonthBundle(
            today: unifiedToday,
            week: unifiedWeek,
            month: unifiedMonth,
            dailyBreakdown: unifiedDaily,
            time: unifiedTime
        )
    }
}
