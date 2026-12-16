import Foundation

// Schema v7. Same-device watermarks are monotonic within a pricing/bucket revision & timezone.
// A covering rescan replaces obsolete buckets atomically, independently per source and day.
// Archived time days record `timeZoneId` (v7) so timezone changes rebuild rescanable local days
// cleanly without unioning cross-timezone wall-clock intervals, while legacy v2–v6 days stay intact.
// Cross-device projections sum usage and union intervals, never writing totals to local shards.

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

/// Preserved secondary time layer on an `ArchivedDay` when two distinct timezone frames or
/// blocked cross-month / collision-protected records coexist on the same `YYYY-MM-DD` key (P0-01/P0-02/P0-03/R6 M1-M3).
/// Omitted (`nil`) from JSON when empty so wire format remains 100% backwards-compatible.
public struct ArchivedTimeLayer: Codable, Equatable, Sendable {
    public var timeSeconds: Int
    public var timeIntervals: [ActiveInterval]?
    public var utcIntervals: [UTCEpochInterval]?
    public var timeZoneId: String?
    public var timeIsEstimated: Bool?

    public init(
        timeSeconds: Int = 0,
        timeIntervals: [ActiveInterval]? = nil,
        utcIntervals: [UTCEpochInterval]? = nil,
        timeZoneId: String? = nil,
        timeIsEstimated: Bool? = nil
    ) {
        self.timeSeconds = min(86_400, max(0, timeSeconds))
        self.timeIntervals = timeIntervals.flatMap { $0.isEmpty ? nil : $0 }
        self.utcIntervals = utcIntervals.flatMap { $0.isEmpty ? nil : $0 }
        self.timeZoneId = timeZoneId.flatMap(CoreKit.nonEmpty)
        self.timeIsEstimated = (timeIsEstimated == true) ? true : nil
    }

    enum CodingKeys: String, CodingKey {
        case timeSeconds, timeIntervals, utcIntervals, timeZoneId, timeIsEstimated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        timeSeconds = min(86_400, max(0, try c.decodeIfPresent(Int.self, forKey: .timeSeconds) ?? 0))
        let rawIvs = try c.decodeIfPresent([ActiveInterval].self, forKey: .timeIntervals)
        timeIntervals = rawIvs.flatMap { $0.isEmpty ? nil : $0 }
        let rawUTC = try c.decodeIfPresent([UTCEpochInterval].self, forKey: .utcIntervals)
        utcIntervals = rawUTC.flatMap { $0.isEmpty ? nil : $0 }
        timeZoneId = try c.decodeIfPresent(String.self, forKey: .timeZoneId).flatMap(CoreKit.nonEmpty)
        let rawEst = try c.decodeIfPresent(Bool.self, forKey: .timeIsEstimated)
        timeIsEstimated = (rawEst == true) ? true : nil
    }
}

public struct ArchivedDay: Codable, Equatable, Sendable {
    // One month may contain both rebuilt days and retained days whose logs are gone.
    public var pricingRevision: Int
    public var models: [String: ArchivedModel]
    public var timeSeconds: Int
    public var timeIntervals: [ActiveInterval]?
    public var utcIntervals: [UTCEpochInterval]?
    public var timeZoneId: String?
    public var timeIsEstimated: Bool?
    public var extraTimeLayers: [ArchivedTimeLayer]?
    public var cacheCliffs: Int
    public var cacheCliffCost: Double
    public var workspaces: [String: ArchivedWorkspace]?
    public var totalCost: Double { models.values.reduce(0) { $0 + $1.cost } }
    public var totalTokens: Int { models.values.reduce(0) { $0 + $1.totalTokens } }
    public var hasPrimaryTimeData: Bool {
        timeSeconds > 0 || !(timeIntervals?.isEmpty ?? true) || !(utcIntervals?.isEmpty ?? true)
    }
    public var hasAnyTimeData: Bool {
        hasPrimaryTimeData || !(extraTimeLayers?.isEmpty ?? true)
    }

    public init(
        models: [String: ArchivedModel] = [:],
        timeSeconds: Int = 0,
        timeIntervals: [ActiveInterval]? = nil,
        utcIntervals: [UTCEpochInterval]? = nil,
        timeZoneId: String? = nil,
        timeIsEstimated: Bool? = nil,
        extraTimeLayers: [ArchivedTimeLayer]? = nil,
        cacheCliffs: Int = 0,
        cacheCliffCost: Double = 0.0,
        workspaces: [String: ArchivedWorkspace]? = nil,
        pricingRevision: Int = UsageArchiveData.currentPricingRevision
    ) {
        self.pricingRevision = pricingRevision
        (self.models, self.timeSeconds, self.timeIntervals) = (models, timeSeconds, timeIntervals)
        self.utcIntervals = utcIntervals.flatMap { $0.isEmpty ? nil : $0 }
        self.timeZoneId = timeZoneId.flatMap(CoreKit.nonEmpty)
        self.timeIsEstimated = (timeIsEstimated == true) ? true : nil
        self.extraTimeLayers = extraTimeLayers.flatMap { $0.isEmpty ? nil : $0 }
        (self.cacheCliffs, self.cacheCliffCost) = (cacheCliffs, cacheCliffCost)
        self.workspaces = workspaces.flatMap { $0.isEmpty ? nil : $0 }
    }

    enum CodingKeys: String, CodingKey {
        case pricingRevision, models, timeSeconds, timeIntervals, utcIntervals, timeZoneId, timeIsEstimated, extraTimeLayers, cacheCliffs, cacheCliffCost, workspaces
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pricingRevision = try c.decodeIfPresent(Int.self, forKey: .pricingRevision) ?? 0
        models = try c.decodeIfPresent([String: ArchivedModel].self, forKey: .models) ?? [:]
        timeSeconds = try c.decodeIfPresent(Int.self, forKey: .timeSeconds) ?? 0
        timeIntervals = try c.decodeIfPresent([ActiveInterval].self, forKey: .timeIntervals)
        let rawUTC = try c.decodeIfPresent([UTCEpochInterval].self, forKey: .utcIntervals)
        utcIntervals = rawUTC.flatMap { $0.isEmpty ? nil : $0 }
        timeZoneId = try c.decodeIfPresent(String.self, forKey: .timeZoneId).flatMap(CoreKit.nonEmpty)
        let rawEst = try c.decodeIfPresent(Bool.self, forKey: .timeIsEstimated)
        timeIsEstimated = (rawEst == true) ? true : nil
        let rawExtra = try c.decodeIfPresent([ArchivedTimeLayer].self, forKey: .extraTimeLayers)
        extraTimeLayers = rawExtra.flatMap { $0.isEmpty ? nil : $0 }
        cacheCliffs = try c.decodeIfPresent(Int.self, forKey: .cacheCliffs) ?? 0
        cacheCliffCost = try c.decodeIfPresent(Double.self, forKey: .cacheCliffCost) ?? 0.0
        let rawWS = try c.decodeIfPresent([String: ArchivedWorkspace].self, forKey: .workspaces)
        workspaces = rawWS.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct ArchivedDayTimeEntry: Equatable, Sendable {
    public let usage: DayTimeUsage
    public let timeZoneId: String?
    public let isEstimated: Bool
    public let extraLayers: [ArchivedTimeLayer]

    public init(
        usage: DayTimeUsage,
        timeZoneId: String?,
        isEstimated: Bool = false,
        extraLayers: [ArchivedTimeLayer] = []
    ) {
        self.usage = usage
        self.timeZoneId = timeZoneId
        self.isEstimated = isEstimated
        self.extraLayers = extraLayers
    }
}

public struct UsageArchiveData: Codable, Equatable, Sendable {
    public static let currentSchema = 7
    /// Increment on pricing corrections or model reclassification. Revision 1 splits TER/LUN.
    public static let currentPricingRevision = 1
    public var schemaVersion: Int
    public var sources: [AgentSource: [String: ArchivedDay]]

    public func earliestRebuildDay(for source: AgentSource) -> String? {
        sources[source]?.compactMap { key, day in
            day.pricingRevision < Self.currentPricingRevision && !day.models.isEmpty
                && AppDate.isValidDayKey(key) ? key : nil
        }.min()
    }

    public func monthShard(_ month: String, sources allowed: Set<AgentSource>) -> UsageArchiveData {
        guard AppDate.isValidMonthKey(month) else { return UsageArchiveData() }
        let prefix = month + "-"
        var result = UsageArchiveData()
        for src in allowed {
            guard let days = sources[src] else { continue }
            let filtered = days.filter { $0.key.hasPrefix(prefix) && AppDate.isValidDayKey($0.key) }
            if !filtered.isEmpty { result.sources[src] = filtered }
        }
        return result
    }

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
            // Lossless migration from flat v2/v3 shard (`days`) into current `sources[.antigravity]`.
            let legacyDays = try c.decodeIfPresent([String: ArchivedDay].self, forKey: .days) ?? [:]
            self.schemaVersion = Self.currentSchema
            self.sources = legacyDays.isEmpty ? [:] : [.antigravity: legacyDays]
            return
        }

        if (4...Self.currentSchema).contains(rawVersion) {
            // v4 introduced sources, v5 workspaces. Missing per-day revisions remain legacy until rescanned.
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
    public static func mergeDay(
        _ day: DailyUsage, into data: inout UsageArchiveData, for source: AgentSource = .antigravity,
        pricingRevision: Int = UsageArchiveData.currentPricingRevision
    ) -> Bool {
        guard AppDate.isValidDayKey(day.dateString) else { return false }
        var stored = data.sources[source]?[day.dateString] ?? ArchivedDay(pricingRevision: pricingRevision)
        var changed = false
        if stored.pricingRevision != pricingRevision {
            // Never mix buckets from incompatible scanners. A truncated rescan must not
            // erase history or add reclassified tokens alongside the old aggregate.
            guard !day.models.isEmpty, stored.models.isEmpty || (
                pricingRevision > stored.pricingRevision &&
                day.models.reduce(0, { $0 + $1.totalTokens }) >= stored.totalTokens &&
                day.models.reduce(0, { $0 + $1.messages }) >= stored.models.values.reduce(0, { $0 + $1.messages })
            ) else { return false }
            stored = ArchivedDay(
                timeSeconds: stored.timeSeconds,
                timeIntervals: stored.timeIntervals,
                utcIntervals: stored.utcIntervals,
                timeZoneId: stored.timeZoneId,
                timeIsEstimated: stored.timeIsEstimated,
                extraTimeLayers: stored.extraTimeLayers,
                pricingRevision: pricingRevision
            )
            changed = true
        }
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

    /// Migrates any known-timezone archived time days in `source`'s bucket whose `timeZoneId != targetTimeZoneId`
    /// onto the `targetTimeZoneId` calendar frame via the DST-exact unified UTC timeline (M1 + M2 + M3 + P0-01 + P0-02).
    /// NEVER deletes an old day unless conversion is unambiguous, duration-reconciled, fits completely within `targetDayFilter`,
    /// and does not collide with an unmigrated/unknown-TZ target day!
    /// Enriches a `DayTimeUsage` with resolved `utcIntervals` ONLY when its peer carries `utcIntervals`
    /// so same-TZ unions never discard persisted UTC evidence (R6 M1).
    private static func enrichUTCIfNeeded(
        _ usage: DayTimeUsage,
        dayKey: String,
        timeZoneId: String?
    ) -> DayTimeUsage {
        guard usage.utcIntervals.isEmpty,
              let tz = timeZoneId.flatMap(CoreKit.nonEmpty),
              !usage.intervals.isEmpty,
              let resolved = ExternalParsersLogic.resolveWallIntervalsToUTC(
                  dayKey: dayKey,
                  intervals: usage.intervals,
                  timeZoneId: tz
              ), !resolved.isEmpty else {
            return usage
        }
        return DayTimeUsage(intervals: usage.intervals, totalSeconds: usage.totalSeconds, utcIntervals: resolved)
    }

    private static func normalizedPersistedUTC(_ utcIntervals: [UTCEpochInterval]) -> [UTCEpochInterval]? {
        guard !utcIntervals.isEmpty else { return nil }
        let u = ExternalParsersLogic.unionUTCEpochIntervals(utcIntervals).intervals
        return u.isEmpty ? nil : u
    }

    /// Merges a known-TZ or unknown-TZ secondary layer into `stored.extraTimeLayers` idempotently (P0-02 + P0-03 + R6 M1/M3).
    @discardableResult
    private static func upsertExtraTimeLayer(
        dayKey: String,
        usage: DayTimeUsage,
        timeZoneId: String?,
        isEstimated: Bool,
        dayStatus: SourceScanStatus = .complete,
        into stored: inout ArchivedDay
    ) -> Bool {
        let normTZ = timeZoneId.flatMap(CoreKit.nonEmpty)
        let normUsage = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: usage, archived: nil) ?? usage
        let secs = min(86_400, max(0, normUsage.totalSeconds))
        guard secs > 0 || !normUsage.intervals.isEmpty || !normUsage.utcIntervals.isEmpty else { return false }
        let incomingUTC = normalizedPersistedUTC(normUsage.utcIntervals)
        let incomingWallSecs = normUsage.intervals.isEmpty ? 0 : ExternalParsersLogic.unionDayIntervals(normUsage.intervals).totalSeconds
        let incomingUTCSecs = incomingUTC.map { ExternalParsersLogic.unionUTCEpochIntervals($0).totalSeconds } ?? 0
        let incomingExactSecs = max(incomingWallSecs, incomingUTCSecs)
        let incomingLayer = ArchivedTimeLayer(
            timeSeconds: secs,
            timeIntervals: normUsage.intervals,
            utcIntervals: incomingUTC,
            timeZoneId: normTZ,
            timeIsEstimated: isEstimated || (normUsage.intervals.isEmpty && incomingUTC == nil && secs > 0) || incomingExactSecs < secs
        )
        var layers = stored.extraTimeLayers ?? []
        if let tz = normTZ, let idx = layers.firstIndex(where: { $0.timeZoneId == tz }) {
            let prev = layers[idx]
            var prevUsage = DayTimeUsage(intervals: prev.timeIntervals ?? [], totalSeconds: prev.timeSeconds, utcIntervals: prev.utcIntervals ?? [])
            var incUsage = normUsage
            if !incUsage.utcIntervals.isEmpty && prevUsage.utcIntervals.isEmpty {
                prevUsage = enrichUTCIfNeeded(prevUsage, dayKey: dayKey, timeZoneId: tz)
            } else if incUsage.utcIntervals.isEmpty && !prevUsage.utcIntervals.isEmpty {
                incUsage = enrichUTCIfNeeded(incUsage, dayKey: dayKey, timeZoneId: tz)
            }
            let merged = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: incUsage, archived: prevUsage) ?? incUsage
            let prevEstKept: Bool = {
                guard prev.timeIsEstimated == true else { return false }
                if isEstimated { return true }
                return !ExternalParsersLogic.measuredScanCoversArchivedDay(scanned: incUsage, archived: prevUsage, scanStatus: dayStatus)
            }()
            let mergedWallSecs = merged.intervals.isEmpty ? 0 : ExternalParsersLogic.unionDayIntervals(merged.intervals).totalSeconds
            let mergedUTCSecs = merged.utcIntervals.isEmpty ? 0 : ExternalParsersLogic.unionUTCEpochIntervals(merged.utcIntervals).totalSeconds
            let mergedExactSecs = max(mergedWallSecs, mergedUTCSecs)
            let mergedEst = isEstimated
                || prevEstKept
                || (merged.intervals.isEmpty && merged.utcIntervals.isEmpty)
                || mergedExactSecs < merged.totalSeconds
            let nextLayer = ArchivedTimeLayer(
                timeSeconds: merged.totalSeconds,
                timeIntervals: merged.intervals,
                utcIntervals: normalizedPersistedUTC(merged.utcIntervals),
                timeZoneId: tz,
                timeIsEstimated: mergedEst
            )
            if layers[idx] != nextLayer {
                layers[idx] = nextLayer
                stored.extraTimeLayers = layers
                return true
            }
            return false
        }
        if layers.contains(incomingLayer) { return false }
        layers.append(incomingLayer)
        stored.extraTimeLayers = layers
        return true
    }

    private static func promoteExtraLayerIfPrimaryEmpty(_ day: inout ArchivedDay, preferredTimeZoneId: String?) {
        guard !day.hasPrimaryTimeData,
              var layers = day.extraTimeLayers, !layers.isEmpty else { return }
        let idx = preferredTimeZoneId.flatMap { tz in layers.firstIndex(where: { $0.timeZoneId == tz }) } ?? 0
        let chosen = layers.remove(at: idx)
        day.timeSeconds = chosen.timeSeconds
        day.timeIntervals = chosen.timeIntervals
        day.utcIntervals = chosen.utcIntervals
        day.timeZoneId = chosen.timeZoneId
        day.timeIsEstimated = chosen.timeIsEstimated
        day.extraTimeLayers = layers.isEmpty ? nil : layers
    }

    private static func resolveExactStoredUTCIntervals(
        dayKey: String,
        usage: DayTimeUsage,
        timeZoneId: String?
    ) -> [UTCEpochInterval]? {
        let secs = min(86_400, max(0, usage.totalSeconds))
        if !usage.utcIntervals.isEmpty {
            let u = ExternalParsersLogic.unionUTCEpochIntervals(usage.utcIntervals)
            if !u.intervals.isEmpty && u.totalSeconds >= secs {
                return u.intervals
            }
        }
        guard let tz = timeZoneId.flatMap(CoreKit.nonEmpty),
              !usage.intervals.isEmpty else { return nil }
        let u = ExternalParsersLogic.unionDayIntervals(usage.intervals)
        guard u.totalSeconds >= secs else { return nil }
        return ExternalParsersLogic.resolveWallIntervalsToUTC(dayKey: dayKey, intervals: u.intervals, timeZoneId: tz)
    }

    private static func resolveExactIncomingUTCIntervals(
        dayKey: String,
        usage: DayTimeUsage,
        timeZoneId: String
    ) -> [UTCEpochInterval]? {
        let secs = min(86_400, max(0, usage.totalSeconds))
        if !usage.utcIntervals.isEmpty {
            let u = ExternalParsersLogic.unionUTCEpochIntervals(usage.utcIntervals)
            if !u.intervals.isEmpty && u.totalSeconds >= secs { return u.intervals }
        }
        guard !usage.intervals.isEmpty else { return nil }
        let w = ExternalParsersLogic.unionDayIntervals(usage.intervals)
        guard w.totalSeconds >= secs else { return nil }
        return ExternalParsersLogic.resolveWallIntervalsToUTC(dayKey: dayKey, intervals: w.intervals, timeZoneId: timeZoneId)
    }

    /// Checks whether `targetUTC` is ALREADY 100% covered by existing exact UTC intervals in `bucket`
    /// across `[dayKey - 2d ... dayKey + 2d]` (prevents mixed-TZ repeated sync pushes from re-inserting migrated days; R6 S1).
    private static func isUTCCoveredInNearbyBucket(
        _ targetUTC: [UTCEpochInterval],
        aroundDayKey dayKey: String,
        in bucket: [String: ArchivedDay]
    ) -> Bool {
        let tgt = ExternalParsersLogic.unionUTCEpochIntervals(targetUTC).intervals
        guard !tgt.isEmpty else { return false }
        var nearbyUTC: [UTCEpochInterval] = []
        for delta in -2...2 {
            guard let nk = (delta == 0) ? dayKey : ExternalParsersLogic.offsetDayKey(dayKey, byDays: delta),
                  let day = bucket[nk] else { continue }
            if day.hasPrimaryTimeData {
                let pUsage = DayTimeUsage(
                    intervals: day.timeIntervals ?? [],
                    totalSeconds: day.timeSeconds,
                    utcIntervals: day.utcIntervals ?? []
                )
                if let pUTC = resolveExactStoredUTCIntervals(dayKey: nk, usage: pUsage, timeZoneId: day.timeZoneId) {
                    nearbyUTC.append(contentsOf: pUTC)
                }
            }
            for layer in day.extraTimeLayers ?? [] {
                let lUsage = DayTimeUsage(
                    intervals: layer.timeIntervals ?? [],
                    totalSeconds: layer.timeSeconds,
                    utcIntervals: layer.utcIntervals ?? []
                )
                if let lUTC = resolveExactStoredUTCIntervals(dayKey: nk, usage: lUsage, timeZoneId: layer.timeZoneId) {
                    nearbyUTC.append(contentsOf: lUTC)
                }
            }
        }
        guard !nearbyUTC.isEmpty else { return false }
        return ExternalParsersLogic.utcIntervalsCover(nearbyUTC, target: tgt)
    }

    /// Verifies that storing `wallIntervals` under `(dayKey, targetTimeZoneId)` is an exact lossless UTC bijection
    /// with `expectedUTCIntervals` (rejects DST fall-back repeated hours, spring-forward gaps, wall-clock collapse, and >24h totals; P0-01).
    private static func isLosslessWallRepresentation(
        dayKey: String,
        wallIntervals: [ActiveInterval],
        expectedUTCIntervals: [UTCEpochInterval],
        targetTimeZoneId: String
    ) -> Bool {
        let wallU = ExternalParsersLogic.unionDayIntervals(wallIntervals)
        let utcU = ExternalParsersLogic.unionUTCEpochIntervals(expectedUTCIntervals)
        guard wallU.totalSeconds == utcU.totalSeconds, utcU.totalSeconds <= 86_400 else {
            return false
        }
        guard let roundTripUTC = ExternalParsersLogic.resolveWallIntervalsToUTC(
            dayKey: dayKey,
            intervals: wallU.intervals,
            timeZoneId: targetTimeZoneId
        ) else {
            return false
        }
        return ExternalParsersLogic.utcIntervalsCover(roundTripUTC, target: utcU.intervals)
            && ExternalParsersLogic.utcIntervalsCover(utcU.intervals, target: roundTripUTC)
    }

    private struct MigrationLayerRef: Hashable {
        let srcDayKey: String
        /// `-1` for primary slot; `0..<N` for `extraTimeLayers[extraIndex]`.
        let extraIndex: Int
    }

    private struct MigrationCandidate {
        let single: ExternalParsersLogic.SingleEntryRebucketResult
        let hadPersistedUTC: Bool
    }

    @discardableResult
    public static func migrateKnownTimeZoneDays(
        in data: inout UsageArchiveData,
        for source: AgentSource,
        toTimeZoneId targetTimeZoneId: String,
        withinPaddedRange range: (start: String, end: String)? = nil,
        skipSourceDayKeys: Set<String> = [],
        sourceDayFilter: ((String) -> Bool)? = nil,
        targetDayFilter: ((String) -> Bool)? = nil
    ) -> Set<String> {
        guard var bucket = data.sources[source], !bucket.isEmpty else { return [] }
        guard ExternalParsersLogic.resolveTimeZone(fromStamp: targetTimeZoneId) != nil else { return [] }

        // Stage 1 (M1 + M3 + R6 M2 + R6 M4): Extract & convert ALL candidate layers (primary AND every extraTimeLayer)
        // BEFORE mutating `bucket` — never prematurely promote an extra layer during primary iteration!
        var candidates: [MigrationLayerRef: MigrationCandidate] = [:]
        for (dk, day) in bucket where AppDate.isValidDayKey(dk) {
            if let r = range, dk < r.start || dk > r.end { continue }
            if skipSourceDayKeys.contains(dk) { continue }
            if let sf = sourceDayFilter, !sf(dk) { continue }

            // Primary layer candidate (`extraIndex == -1`)
            if let srcTZ = day.timeZoneId.flatMap(CoreKit.nonEmpty),
               srcTZ != targetTimeZoneId,
               day.hasPrimaryTimeData {
                let ivs = day.timeIntervals ?? []
                let utcIvs = day.utcIntervals ?? []
                let entry = ArchivedDayTimeEntry(
                    usage: DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, day.timeSeconds)), utcIntervals: utcIvs),
                    timeZoneId: srcTZ,
                    isEstimated: day.timeIsEstimated == true
                )
                let single = ExternalParsersLogic.rebucketSingleEntry(
                    srcDayKey: dk,
                    entry: entry,
                    intoTimeZoneId: targetTimeZoneId
                )
                if single.convertedCleanly,
                   !single.hasTargetFallBackWallOverlap,
                   !single.intervalsByDay.isEmpty,
                   !(targetDayFilter.map { f in single.intervalsByDay.keys.contains(where: { !f($0) }) } ?? false) {
                    candidates[MigrationLayerRef(srcDayKey: dk, extraIndex: -1)] = MigrationCandidate(
                        single: single,
                        hadPersistedUTC: !utcIvs.isEmpty
                    )
                }
            }

            // Extra layer candidates (`extraIndex == 0..<N`)
            if let layers = day.extraTimeLayers, !layers.isEmpty {
                for (idx, layer) in layers.enumerated() {
                    guard let lTZ = layer.timeZoneId.flatMap(CoreKit.nonEmpty) else { continue }
                    let lIvs = layer.timeIntervals ?? []
                    let lUTCIvs = layer.utcIntervals ?? []
                    guard layer.timeSeconds > 0 || !lIvs.isEmpty || !lUTCIvs.isEmpty else { continue }
                    let lUsage = DayTimeUsage(intervals: lIvs, totalSeconds: min(86_400, max(0, layer.timeSeconds)), utcIntervals: lUTCIvs)
                    let lEst = layer.timeIsEstimated == true
                    if lTZ == targetTimeZoneId {
                        // Already in target TZ: eligible to fold into `dk` primary if `dk` is allowed & UTC-exact!
                        if let tf = targetDayFilter, !tf(dk) { continue }
                        guard !lIvs.isEmpty,
                              let lUTC = resolveExactStoredUTCIntervals(dayKey: dk, usage: lUsage, timeZoneId: lTZ) else {
                            continue
                        }
                        let utcTotal = ExternalParsersLogic.unionUTCEpochIntervals(lUTC).totalSeconds
                        let single = ExternalParsersLogic.SingleEntryRebucketResult(
                            convertedCleanly: true,
                            intervalsByDay: [dk: lIvs],
                            utcIntervalsByDay: [dk: lUTC],
                            utcDurationByDay: [dk: utcTotal],
                            hasTargetFallBackWallOverlap: false,
                            estimatedDayKeys: lEst ? [dk] : []
                        )
                        candidates[MigrationLayerRef(srcDayKey: dk, extraIndex: idx)] = MigrationCandidate(
                            single: single,
                            hadPersistedUTC: !lUTCIvs.isEmpty
                        )
                    } else {
                        let entry = ArchivedDayTimeEntry(usage: lUsage, timeZoneId: lTZ, isEstimated: lEst)
                        let single = ExternalParsersLogic.rebucketSingleEntry(
                            srcDayKey: dk,
                            entry: entry,
                            intoTimeZoneId: targetTimeZoneId
                        )
                        if single.convertedCleanly,
                           !single.hasTargetFallBackWallOverlap,
                           !single.intervalsByDay.isEmpty,
                           !(targetDayFilter.map { f in single.intervalsByDay.keys.contains(where: { !f($0) }) } ?? false) {
                            candidates[MigrationLayerRef(srcDayKey: dk, extraIndex: idx)] = MigrationCandidate(
                                single: single,
                                hadPersistedUTC: !lUTCIvs.isEmpty
                            )
                        }
                    }
                }
            }
        }

        // Stage 2 (M2 + P0-01 + R6 M2): Fixed-point pruning across ALL candidate layers simultaneously!
        var migrating = Set(candidates.keys)
        var pruned = true
        while pruned {
            pruned = false
            // (a) Collision with an unmigrated non-target-TZ primary slot at `dstKey`
            for ref in Array(migrating) {
                guard let cand = candidates[ref] else { continue }
                let hasCollision = cand.single.intervalsByDay.keys.contains { dstKey in
                    guard let existingDst = bucket[dstKey], existingDst.hasPrimaryTimeData else { return false }
                    let dstTZ = existingDst.timeZoneId.flatMap(CoreKit.nonEmpty)
                    if dstTZ == targetTimeZoneId { return false }
                    return !migrating.contains(MigrationLayerRef(srcDayKey: dstKey, extraIndex: -1))
                }
                if hasCollision {
                    migrating.remove(ref)
                    pruned = true
                }
            }
            // (b) P0-01 lossless UTC bijection check per destination day across ALL migrating layers + unmigrated target-TZ primary
            var dstToRefs: [String: [MigrationLayerRef]] = [:]
            for ref in migrating {
                guard let cand = candidates[ref] else { continue }
                for dstKey in cand.single.intervalsByDay.keys {
                    dstToRefs[dstKey, default: []].append(ref)
                }
            }
            for (dstKey, refs) in dstToRefs {
                var allWall: [ActiveInterval] = []
                var allUTC: [UTCEpochInterval] = []
                var lossless = true
                for ref in refs {
                    guard let cand = candidates[ref] else { continue }
                    allWall.append(contentsOf: cand.single.intervalsByDay[dstKey] ?? [])
                    allUTC.append(contentsOf: cand.single.utcIntervalsByDay[dstKey] ?? [])
                }
                let dstPrimaryRef = MigrationLayerRef(srcDayKey: dstKey, extraIndex: -1)
                if let existingDst = bucket[dstKey],
                   !migrating.contains(dstPrimaryRef),
                   existingDst.timeZoneId.flatMap(CoreKit.nonEmpty) == targetTimeZoneId,
                   existingDst.hasPrimaryTimeData {
                    let eUsage = DayTimeUsage(
                        intervals: existingDst.timeIntervals ?? [],
                        totalSeconds: existingDst.timeSeconds,
                        utcIntervals: existingDst.utcIntervals ?? []
                    )
                    if let existingUTC = resolveExactStoredUTCIntervals(dayKey: dstKey, usage: eUsage, timeZoneId: targetTimeZoneId) {
                        allWall.append(contentsOf: eUsage.intervals)
                        allUTC.append(contentsOf: existingUTC)
                    } else {
                        lossless = false
                    }
                }
                if lossless {
                    if !isLosslessWallRepresentation(
                        dayKey: dstKey,
                        wallIntervals: allWall,
                        expectedUTCIntervals: allUTC,
                        targetTimeZoneId: targetTimeZoneId
                    ) {
                        lossless = false
                    }
                }
                if !lossless {
                    for ref in refs {
                        if migrating.remove(ref) != nil { pruned = true }
                    }
                }
            }
        }

        guard !migrating.isEmpty else { return [] }

        // Aggregate verified target payloads BEFORE mutating any slot!
        var aggregatedWallByDay: [String: [ActiveInterval]] = [:]
        var aggregatedUTCByDay: [String: [UTCEpochInterval]] = [:]
        var aggregatedEstKeys = Set<String>()
        var aggregatedPreserveUTCKeys = Set<String>()
        var migratingIndicesByDay: [String: Set<Int>] = [:]
        for ref in migrating {
            migratingIndicesByDay[ref.srcDayKey, default: []].insert(ref.extraIndex)
            guard let cand = candidates[ref] else { continue }
            for (dstKey, dayIvs) in cand.single.intervalsByDay {
                aggregatedWallByDay[dstKey, default: []].append(contentsOf: dayIvs)
                aggregatedUTCByDay[dstKey, default: []].append(contentsOf: cand.single.utcIntervalsByDay[dstKey] ?? [])
                if cand.hadPersistedUTC {
                    aggregatedPreserveUTCKeys.insert(dstKey)
                }
            }
            aggregatedEstKeys.formUnion(cand.single.estimatedDayKeys)
        }

        var changed = Set<String>()
        var touchedKeys = Set<String>()

        // Stage 3 (R6 M2): Clear ONLY verified migrating slots — DO NOT promote extraTimeLayers yet!
        for (srcKey, indices) in migratingIndicesByDay {
            guard var day = bucket[srcKey] else { continue }
            if indices.contains(-1) {
                day.timeSeconds = 0
                day.timeIntervals = nil
                day.utcIntervals = nil
                day.timeZoneId = nil
                day.timeIsEstimated = nil
            }
            if let layers = day.extraTimeLayers, !layers.isEmpty {
                var remaining: [ArchivedTimeLayer] = []
                remaining.reserveCapacity(layers.count)
                for (idx, layer) in layers.enumerated() where !indices.contains(idx) {
                    remaining.append(layer)
                }
                day.extraTimeLayers = remaining.isEmpty ? nil : remaining
            }
            bucket[srcKey] = day
            touchedKeys.insert(srcKey)
            changed.insert(srcKey)
        }

        // Stage 4: Write ALL migrated payloads cleanly into destination primary slots (preserving any remaining extraTimeLayers)!
        for (dstKey, dayIvs) in aggregatedWallByDay where AppDate.isValidDayKey(dstKey) && !dayIvs.isEmpty {
            let wallU = ExternalParsersLogic.unionDayIntervals(dayIvs)
            let utcU = ExternalParsersLogic.unionUTCEpochIntervals(aggregatedUTCByDay[dstKey] ?? [])
            guard wallU.totalSeconds > 0 || !wallU.intervals.isEmpty else { continue }
            var stored = bucket[dstKey] ?? ArchivedDay()
            let existingHadUTC = !(stored.utcIntervals?.isEmpty ?? true)
            let keepPersistedUTC = aggregatedPreserveUTCKeys.contains(dstKey) || existingHadUTC
            let dtu = DayTimeUsage(
                intervals: wallU.intervals,
                totalSeconds: max(wallU.totalSeconds, utcU.totalSeconds),
                utcIntervals: keepPersistedUTC ? utcU.intervals : []
            )
            if stored.hasPrimaryTimeData, stored.timeZoneId == targetTimeZoneId {
                var existing = DayTimeUsage(
                    intervals: stored.timeIntervals ?? [],
                    totalSeconds: stored.timeSeconds,
                    utcIntervals: stored.utcIntervals ?? []
                )
                if keepPersistedUTC && existing.utcIntervals.isEmpty {
                    existing = enrichUTCIfNeeded(existing, dayKey: dstKey, timeZoneId: targetTimeZoneId)
                }
                let merged = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: dtu, archived: existing) ?? dtu
                stored.timeSeconds = merged.totalSeconds
                stored.timeIntervals = merged.intervals.isEmpty ? nil : merged.intervals
                stored.utcIntervals = keepPersistedUTC ? normalizedPersistedUTC(merged.utcIntervals) : nil
                stored.timeZoneId = targetTimeZoneId
                if aggregatedEstKeys.contains(dstKey) || stored.timeIsEstimated == true {
                    stored.timeIsEstimated = true
                }
            } else {
                stored.timeSeconds = dtu.totalSeconds
                stored.timeIntervals = dtu.intervals.isEmpty ? nil : dtu.intervals
                stored.utcIntervals = keepPersistedUTC ? normalizedPersistedUTC(dtu.utcIntervals) : nil
                stored.timeZoneId = targetTimeZoneId
                stored.timeIsEstimated = aggregatedEstKeys.contains(dstKey) ? true : nil
            }
            bucket[dstKey] = stored
            touchedKeys.insert(dstKey)
            changed.insert(dstKey)
        }

        // Stage 5: ONLY after all writes complete, promote remaining extraTimeLayers on emptied days and prune truly empty days!
        for dk in touchedKeys {
            guard var day = bucket[dk] else { continue }
            promoteExtraLayerIfPrimaryEmpty(&day, preferredTimeZoneId: targetTimeZoneId)
            if !day.hasAnyTimeData && day.models.isEmpty && (day.workspaces?.isEmpty ?? true) && day.cacheCliffs == 0 && day.cacheCliffCost == 0 {
                bucket.removeValue(forKey: dk)
            } else {
                bucket[dk] = day
            }
        }

        if !changed.isEmpty { data.sources[source] = bucket }
        return changed
    }

    @discardableResult
    public static func mergeTime(
        _ time: TimeData?,
        into data: inout UsageArchiveData,
        for source: AgentSource = .antigravity,
        timeZoneId: String? = nil,
        scanStatus: SourceScanStatus = .complete,
        coveredRange: (start: String, end: String)? = nil,
        partialDayKeys: Set<String> = []
    ) -> Set<String> {
        let normTZ = timeZoneId.flatMap(CoreKit.nonEmpty)
        var changed: Set<String> = []

        // Cross-day / cross-year / date-line TZ migration: ±2 days padded window (S1 + M1 + M2)!
        if let tz = normTZ, scanStatus == .complete {
            let migrateWindow: (start: String, end: String)? = {
                if let cr = coveredRange, AppDate.isValidDayKey(cr.start), AppDate.isValidDayKey(cr.end) {
                    let ps = ExternalParsersLogic.offsetDayKey(cr.start, byDays: -2) ?? cr.start
                    let pe = ExternalParsersLogic.offsetDayKey(cr.end, byDays: 2) ?? cr.end
                    return (ps, pe)
                }
                if let days = time?.days, !days.isEmpty {
                    let validKeys = days.keys.filter { AppDate.isValidDayKey($0) && !partialDayKeys.contains($0) }
                    if let lo = validKeys.min(), let hi = validKeys.max() {
                        let ps = ExternalParsersLogic.offsetDayKey(lo, byDays: -2) ?? lo
                        let pe = ExternalParsersLogic.offsetDayKey(hi, byDays: 2) ?? hi
                        return (ps, pe)
                    }
                }
                return nil
            }()
            if let win = migrateWindow {
                changed.formUnion(migrateKnownTimeZoneDays(
                    in: &data,
                    for: source,
                    toTimeZoneId: tz,
                    withinPaddedRange: win,
                    skipSourceDayKeys: partialDayKeys
                ))
            }
        }

        guard let time else { return changed }
        var bucket = data.sources[source] ?? [:]
        for (key, dtu) in time.days where AppDate.isValidDayKey(key) && dtu.totalSeconds >= 0 && (dtu.totalSeconds > 0 || !dtu.intervals.isEmpty || !dtu.utcIntervals.isEmpty) {
            let dayStatus: SourceScanStatus = (scanStatus != .complete || partialDayKeys.contains(key)) ? .partial : .complete
            var stored = bucket[key] ?? ArchivedDay()
            var existing: DayTimeUsage? = stored.hasPrimaryTimeData
                ? DayTimeUsage(intervals: stored.timeIntervals ?? [], totalSeconds: stored.timeSeconds, utcIntervals: stored.utcIntervals ?? [])
                : nil

            // M2 + P0-02 + R6 M1/M3 unified protection for any remaining non-target-TZ day:
            if let existingVal = existing, let tz = normTZ, stored.timeZoneId != tz {
                let dtuWallSecs = ExternalParsersLogic.unionDayIntervals(dtu.intervals).totalSeconds
                let dtuUTCSecs = ExternalParsersLogic.unionUTCEpochIntervals(dtu.utcIntervals).totalSeconds
                let dtuHasCompleteIntervals = (!dtu.intervals.isEmpty || !dtu.utcIntervals.isEmpty) && max(dtuWallSecs, dtuUTCSecs) >= min(86_400, dtu.totalSeconds)
                if let storedTZ = stored.timeZoneId.flatMap(CoreKit.nonEmpty) {
                    // P0-02: Known DIFFERENT timezone whose migration was blocked (collision, DST ambiguity, or cross-month guard)!
                    // ONLY replace if `dayStatus == .complete` AND scanned absolute UTC intervals PROVE 100% coverage over `stored`'s exact UTC intervals!
                    let storedUTC = resolveExactStoredUTCIntervals(dayKey: key, usage: existingVal, timeZoneId: storedTZ)
                    let scannedUTC = (dayStatus == .complete) ? resolveExactIncomingUTCIntervals(dayKey: key, usage: dtu, timeZoneId: tz) : nil
                    let provenUTCCovered: Bool = {
                        guard let sUTC = storedUTC, let nUTC = scannedUTC, !sUTC.isEmpty else { return false }
                        return ExternalParsersLogic.utcIntervalsCover(nUTC, target: sUTC)
                    }()
                    if !provenUTCCovered {
                        if storedUTC != nil {
                            // Preserve original unmigrated `stored` intact in primary slot AND store incoming `dtu` in `extraTimeLayers` (zero loss, idempotent)!
                            if upsertExtraTimeLayer(dayKey: key, usage: dtu, timeZoneId: tz, isEstimated: dayStatus != .complete || !dtuHasCompleteIntervals, dayStatus: dayStatus, into: &stored) {
                                bucket[key] = stored
                                changed.insert(key)
                            }
                        } else {
                            // R6 M3: Unconvertible shortfall / interval-less / DST-ambiguous `stored`:
                            // Keep `stored` primary intact as estimated AND preserve any locatable incoming layer in `extraTimeLayers`!
                            var didModify = false
                            if stored.timeIsEstimated != true {
                                stored.timeIsEstimated = true
                                didModify = true
                            }
                            if !dtu.intervals.isEmpty || !dtu.utcIntervals.isEmpty {
                                let resolvedInUTC = resolveExactIncomingUTCIntervals(dayKey: key, usage: dtu, timeZoneId: tz) ?? dtu.utcIntervals
                                let locatableDTU = DayTimeUsage(intervals: dtu.intervals, totalSeconds: dtu.totalSeconds, utcIntervals: resolvedInUTC)
                                if upsertExtraTimeLayer(dayKey: key, usage: locatableDTU, timeZoneId: tz, isEstimated: dayStatus != .complete || !dtuHasCompleteIntervals, dayStatus: dayStatus, into: &stored) {
                                    didModify = true
                                }
                            } else {
                                let nextSecs = min(86_400, max(stored.timeSeconds, dtu.totalSeconds))
                                if stored.timeSeconds != nextSecs {
                                    stored.timeSeconds = nextSecs
                                    didModify = true
                                }
                            }
                            if didModify {
                                bucket[key] = stored
                                changed.insert(key)
                            }
                        }
                        continue
                    }
                } else {
                    // v6 unknown-TZ (`stored.timeZoneId == nil`): ONLY replace when complete scan with complete intervals covers >= stored duration!
                    let canReplaceUnknownTZ = (dayStatus == .complete) && dtuHasCompleteIntervals && (dtu.totalSeconds >= existingVal.totalSeconds)
                    if !canReplaceUnknownTZ {
                        let nextSecs = min(86_400, max(stored.timeSeconds, dtu.totalSeconds))
                        if stored.timeSeconds != nextSecs || stored.timeIsEstimated != true {
                            stored.timeSeconds = nextSecs
                            stored.timeIsEstimated = true
                            bucket[key] = stored
                            changed.insert(key)
                        }
                        continue
                    }
                }
            }

            // R7/R8 P0-1 (symmetric): Even when `stored.timeZoneId == tz` (SAME timezone!), whenever EXACTLY ONE side
            // is uniquely invertible to full-duration exact UTC and the other side is uninvertible (legacy fall-back
            // ambiguity, shortfall, or interval-less), canonically keep the uninvertible record in primary with
            // `timeIsEstimated = true` and preserve the exact-UTC record(s) in `extraTimeLayers` (idempotent across repeats & restarts)!
            if let tz = normTZ, stored.timeZoneId == tz, let existingVal = existing {
                let storedUTC = resolveExactStoredUTCIntervals(dayKey: key, usage: existingVal, timeZoneId: tz)
                let incomingLocUTC = resolveExactIncomingUTCIntervals(dayKey: key, usage: dtu, timeZoneId: tz)
                if storedUTC == nil, let inUTC = incomingLocUTC {
                    let dtuWallSecs = ExternalParsersLogic.unionDayIntervals(dtu.intervals).totalSeconds
                    let dtuUTCSecs = ExternalParsersLogic.unionUTCEpochIntervals(inUTC).totalSeconds
                    let dtuComplete = (!dtu.intervals.isEmpty || !inUTC.isEmpty) && max(dtuWallSecs, dtuUTCSecs) >= min(86_400, dtu.totalSeconds)
                    var didModify = false
                    if stored.timeIsEstimated != true {
                        stored.timeIsEstimated = true
                        didModify = true
                    }
                    let locatableDTU = DayTimeUsage(intervals: dtu.intervals, totalSeconds: dtu.totalSeconds, utcIntervals: inUTC)
                    if upsertExtraTimeLayer(dayKey: key, usage: locatableDTU, timeZoneId: tz, isEstimated: dayStatus != .complete || !dtuComplete, dayStatus: dayStatus, into: &stored) {
                        didModify = true
                    }
                    if didModify {
                        bucket[key] = stored
                        changed.insert(key)
                    }
                    continue
                } else if let sUTC = storedUTC, incomingLocUTC == nil {
                    // R8 P0-1 reverse symmetry: `stored` is exact-UTC, incoming `dtu` is uninvertible same-TZ!
                    let locatableStored = DayTimeUsage(intervals: existingVal.intervals, totalSeconds: existingVal.totalSeconds, utcIntervals: sUTC)
                    _ = upsertExtraTimeLayer(dayKey: key, usage: locatableStored, timeZoneId: tz, isEstimated: stored.timeIsEstimated == true, into: &stored)
                    let inIvs = dtu.intervals.isEmpty ? nil : ExternalParsersLogic.unionDayIntervals(dtu.intervals).intervals
                    stored.timeSeconds = min(86_400, max(0, dtu.totalSeconds))
                    stored.timeIntervals = inIvs
                    stored.utcIntervals = nil
                    stored.timeZoneId = tz
                    stored.timeIsEstimated = true
                    bucket[key] = stored
                    changed.insert(key)
                    continue
                }
            }

            var incomingForMerge = dtu
            if let tz = normTZ, stored.timeZoneId == tz, let ex = existing {
                if !incomingForMerge.utcIntervals.isEmpty && ex.utcIntervals.isEmpty {
                    existing = enrichUTCIfNeeded(ex, dayKey: key, timeZoneId: tz)
                } else if incomingForMerge.utcIntervals.isEmpty && !ex.utcIntervals.isEmpty {
                    incomingForMerge = enrichUTCIfNeeded(incomingForMerge, dayKey: key, timeZoneId: tz)
                }
            }

            let nextUsage: DayTimeUsage
            let nextTZ: String?
            let nextEst: Bool?
            if let tz = normTZ {
                guard let auth = ExternalParsersLogic.selectAuthoritativeLocalDayTime(
                    scanned: incomingForMerge,
                    archived: existing,
                    archivedTimeZoneId: stored.timeZoneId,
                    currentTimeZoneId: tz
                ) else { continue }
                nextUsage = auth.usage
                nextTZ = auth.timeZoneId ?? tz
                // S2 + R8 P0-1: Preserve `timeIsEstimated` on same-TZ v7 archive until a complete, UTC-invertible measured scan covers 100% of retained intervals!
                let prevEstSameTZ: Bool = {
                    guard stored.timeZoneId == tz, stored.timeIsEstimated == true else { return false }
                    guard let existing else { return false }
                    guard resolveExactIncomingUTCIntervals(dayKey: key, usage: incomingForMerge, timeZoneId: tz) != nil else { return true }
                    return !ExternalParsersLogic.measuredScanCoversArchivedDay(scanned: incomingForMerge, archived: existing, scanStatus: dayStatus)
                }()
                nextEst = (auth.isEstimated || prevEstSameTZ) ? true : nil
            } else {
                guard let chosen = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: incomingForMerge, archived: existing) else { continue }
                nextUsage = chosen
                nextTZ = stored.timeZoneId
                nextEst = stored.timeIsEstimated
            }
            let nextIntervals: [ActiveInterval]? = nextUsage.intervals.isEmpty
                ? ((normTZ != nil && stored.timeZoneId != normTZ) ? nil : ((stored.timeIntervals?.isEmpty ?? true) ? (dtu.intervals.isEmpty ? nil : dtu.intervals) : stored.timeIntervals))
                : nextUsage.intervals
            let nextUTCIntervals: [UTCEpochInterval]? = normalizedPersistedUTC(nextUsage.utcIntervals)
            if stored.timeSeconds != nextUsage.totalSeconds
                || stored.timeIntervals != nextIntervals
                || stored.utcIntervals != nextUTCIntervals
                || stored.timeZoneId != nextTZ
                || stored.timeIsEstimated != nextEst {
                stored.timeSeconds = nextUsage.totalSeconds
                stored.timeIntervals = nextIntervals
                stored.utcIntervals = nextUTCIntervals
                stored.timeZoneId = nextTZ
                stored.timeIsEstimated = nextEst
                bucket[key] = stored
                changed.insert(key)
            }
        }
        if !changed.isEmpty { data.sources[source] = bucket }
        return changed
    }

    /// Merges per-day v7 archived time entries (preserving `timeZoneId`, `utcIntervals`, `timeIsEstimated`, and `extraTimeLayers`,
    /// applying safe UTC-timeline re-bucketing on timezone switch without cascading into unloaded months or duplicating mixed-TZ records)
    /// (M2 + M3 + P0-02 + R6 M1/M3/M4/S1).
    @discardableResult
    public static func mergeArchivedDayTimeEntries(
        from incoming: UsageArchiveData,
        into data: inout UsageArchiveData,
        for source: AgentSource,
        monthPrefix: String? = nil,
        sourceDayFilter: ((String) -> Bool)? = nil,
        targetDayFilter: ((String) -> Bool)? = nil
    ) -> Set<String> {
        guard let inBucket = incoming.sources[source], !inBucket.isEmpty else { return [] }
        var changed = Set<String>()

        // Detect dominant incoming v7 timezone and safely migrate ONLY eligible source days whose entire converted
        // result stays inside `effectiveTargetFilter` (M3 + R6 M4 + R6 S1)!
        let dominantTZ: String? = inBucket
            .filter { AppDate.isValidDayKey($0.key) && $0.value.hasPrimaryTimeData }
            .sorted { $0.key > $1.key }
            .compactMap { $0.value.timeZoneId.flatMap(CoreKit.nonEmpty) }
            .first
        if let tz = dominantTZ {
            let effectiveTargetFilter: ((String) -> Bool)? = {
                if let tf = targetDayFilter, let p = monthPrefix {
                    return { $0.hasPrefix(p) && tf($0) }
                }
                if let tf = targetDayFilter { return tf }
                return monthPrefix.map { p in { $0.hasPrefix(p) } }
            }()
            // R6 S1: Never migrate an existing day away from its TZ when `incoming` itself still carries that same `(dayKey, timeZoneId)`!
            var skipKeys = Set<String>()
            if let existingBucket = data.sources[source] {
                for (dk, inDay) in inBucket where AppDate.isValidDayKey(dk) && inDay.hasPrimaryTimeData {
                    if let inTZ = inDay.timeZoneId.flatMap(CoreKit.nonEmpty),
                       let exTZ = existingBucket[dk]?.timeZoneId.flatMap(CoreKit.nonEmpty),
                       inTZ == exTZ {
                        skipKeys.insert(dk)
                    }
                }
            }
            changed.formUnion(migrateKnownTimeZoneDays(
                in: &data,
                for: source,
                toTimeZoneId: tz,
                withinPaddedRange: nil,
                skipSourceDayKeys: skipKeys,
                sourceDayFilter: sourceDayFilter,
                targetDayFilter: effectiveTargetFilter
            ))
        }

        var bucket = data.sources[source] ?? [:]
        for (key, inDay) in inBucket where AppDate.isValidDayKey(key) {
            if let p = monthPrefix, !key.hasPrefix(p) { continue }
            let inIvs = inDay.timeIntervals ?? []
            let inUTCIvs = inDay.utcIntervals ?? []
            let inHasPrimary = inDay.hasPrimaryTimeData
            let inExtraLayers = inDay.extraTimeLayers ?? []
            guard inHasPrimary || !inExtraLayers.isEmpty else { continue }

            var stored = bucket[key] ?? ArchivedDay()
            if inHasPrimary {
                let inUsage = DayTimeUsage(intervals: inIvs, totalSeconds: min(86_400, max(0, inDay.timeSeconds)), utcIntervals: inUTCIvs)
                let inTZ = inDay.timeZoneId.flatMap(CoreKit.nonEmpty)
                let inEst = (inDay.timeIsEstimated == true) || (inIvs.isEmpty && inUTCIvs.isEmpty && inDay.timeSeconds > 0)
                var existing: DayTimeUsage? = stored.hasPrimaryTimeData
                    ? DayTimeUsage(intervals: stored.timeIntervals ?? [], totalSeconds: stored.timeSeconds, utcIntervals: stored.utcIntervals ?? [])
                    : nil

                var didHandlePrimary = false
                if let tz = inTZ {
                    let inWallSecs = ExternalParsersLogic.unionDayIntervals(inUsage.intervals).totalSeconds
                    let inUTCSecs = ExternalParsersLogic.unionUTCEpochIntervals(inUsage.utcIntervals).totalSeconds
                    let inComplete = (!inUsage.intervals.isEmpty || !inUsage.utcIntervals.isEmpty) && max(inWallSecs, inUTCSecs) >= inUsage.totalSeconds
                    let inUTC = (!inEst && inComplete) ? resolveExactIncomingUTCIntervals(dayKey: key, usage: inUsage, timeZoneId: tz) : nil

                    // R6 S1: If `stored` does NOT already own `tz` and `inUsage`'s exact UTC intervals are ALREADY 100% covered
                    // by previously migrated days in `bucket[key - 2d ... key + 2d]`, do not re-create a duplicate old-TZ day!
                    if stored.timeZoneId != tz, let u = inUTC, isUTCCoveredInNearbyBucket(u, aroundDayKey: key, in: bucket) {
                        didHandlePrimary = true
                    } else if let existingVal = existing, stored.timeZoneId != tz {
                        if let storedTZ = stored.timeZoneId.flatMap(CoreKit.nonEmpty) {
                            // P0-02 + P0-03 + R6 M1/M3: Two DIFFERENT known TZs on same day key!
                            let storedUTC = resolveExactStoredUTCIntervals(dayKey: key, usage: existingVal, timeZoneId: storedTZ)
                            let provenUTCCovered: Bool = {
                                guard let sUTC = storedUTC, let nUTC = inUTC, !sUTC.isEmpty else { return false }
                                return ExternalParsersLogic.utcIntervalsCover(nUTC, target: sUTC)
                            }()
                            if provenUTCCovered {
                                stored.timeSeconds = inUsage.totalSeconds
                                stored.timeIntervals = inUsage.intervals.isEmpty ? nil : inUsage.intervals
                                stored.utcIntervals = normalizedPersistedUTC(inUsage.utcIntervals)
                                stored.timeZoneId = tz
                                stored.timeIsEstimated = nil
                                changed.insert(key)
                            } else if storedUTC != nil {
                                // Keep existing unmigrated primary intact AND store incoming TZ layer losslessly in `extraTimeLayers`!
                                if upsertExtraTimeLayer(dayKey: key, usage: inUsage, timeZoneId: tz, isEstimated: inEst, into: &stored) {
                                    changed.insert(key)
                                }
                            } else {
                                // R6 M3: Unconvertible/shortfall/ambiguous known-TZ stored record:
                                // Preserve primary as estimated AND retain locatable incoming layer in `extraTimeLayers`!
                                if stored.timeIsEstimated != true {
                                    stored.timeIsEstimated = true
                                    changed.insert(key)
                                }
                                if !inUsage.intervals.isEmpty || !inUsage.utcIntervals.isEmpty {
                                    let resolvedInUTC = resolveExactIncomingUTCIntervals(dayKey: key, usage: inUsage, timeZoneId: tz) ?? inUsage.utcIntervals
                                    let locatableIn = DayTimeUsage(intervals: inUsage.intervals, totalSeconds: inUsage.totalSeconds, utcIntervals: resolvedInUTC)
                                    if upsertExtraTimeLayer(dayKey: key, usage: locatableIn, timeZoneId: tz, isEstimated: inEst, into: &stored) {
                                        changed.insert(key)
                                    }
                                } else {
                                    let bounded = min(86_400, max(stored.timeSeconds, inUsage.totalSeconds))
                                    if stored.timeSeconds != bounded {
                                        stored.timeSeconds = bounded
                                        changed.insert(key)
                                    }
                                }
                            }
                            didHandlePrimary = true
                        } else {
                            // Unknown-TZ (v6) existing vs known-TZ incoming: replace only when complete incoming >= existing!
                            if !inEst && inComplete && inUsage.totalSeconds >= existingVal.totalSeconds {
                                stored.timeSeconds = inUsage.totalSeconds
                                stored.timeIntervals = inUsage.intervals.isEmpty ? nil : inUsage.intervals
                                stored.utcIntervals = normalizedPersistedUTC(inUsage.utcIntervals)
                                stored.timeZoneId = tz
                                stored.timeIsEstimated = nil
                                changed.insert(key)
                            } else {
                                let bounded = min(86_400, max(stored.timeSeconds, inUsage.totalSeconds))
                                if stored.timeSeconds != bounded || stored.timeIsEstimated != true {
                                    stored.timeSeconds = bounded
                                    stored.timeIsEstimated = true
                                    changed.insert(key)
                                }
                            }
                            didHandlePrimary = true
                        }
                    } else {
                        // R7/R8 P0-1 (symmetric): Same-TZ where exactly one side is exact-UTC and the other is uninvertible!
                        // Canonically place the uninvertible record in primary (`timeIsEstimated = true`) and union exact-UTC record(s) in `extraTimeLayers`!
                        let sameTZStoredUTC: [UTCEpochInterval]? = (stored.timeZoneId == tz)
                            ? existing.flatMap { resolveExactStoredUTCIntervals(dayKey: key, usage: $0, timeZoneId: tz) }
                            : nil
                        let sameTZIncomingUTC: [UTCEpochInterval]? = (stored.timeZoneId == tz)
                            ? resolveExactIncomingUTCIntervals(dayKey: key, usage: inUsage, timeZoneId: tz)
                            : nil
                        if stored.timeZoneId == tz,
                           existing != nil,
                           sameTZStoredUTC == nil,
                           let inLocUTC = sameTZIncomingUTC {
                            if stored.timeIsEstimated != true {
                                stored.timeIsEstimated = true
                                changed.insert(key)
                            }
                            let locatableIn = DayTimeUsage(intervals: inUsage.intervals, totalSeconds: inUsage.totalSeconds, utcIntervals: inLocUTC)
                            if upsertExtraTimeLayer(dayKey: key, usage: locatableIn, timeZoneId: tz, isEstimated: inEst, into: &stored) {
                                changed.insert(key)
                            }
                            didHandlePrimary = true
                        } else if stored.timeZoneId == tz,
                                  let existingVal = existing,
                                  let sUTC = sameTZStoredUTC,
                                  sameTZIncomingUTC == nil {
                            // R8 P0-1 reverse symmetry: existing primary is exact-UTC, incoming primary is uninvertible same-TZ!
                            let locatableStored = DayTimeUsage(intervals: existingVal.intervals, totalSeconds: existingVal.totalSeconds, utcIntervals: sUTC)
                            _ = upsertExtraTimeLayer(dayKey: key, usage: locatableStored, timeZoneId: tz, isEstimated: stored.timeIsEstimated == true, into: &stored)
                            let inIvsNorm = inUsage.intervals.isEmpty ? nil : ExternalParsersLogic.unionDayIntervals(inUsage.intervals).intervals
                            stored.timeSeconds = inUsage.totalSeconds
                            stored.timeIntervals = inIvsNorm
                            stored.utcIntervals = nil
                            stored.timeZoneId = tz
                            stored.timeIsEstimated = true
                            changed.insert(key)
                            didHandlePrimary = true
                        } else {
                            var inForMerge = inUsage
                            if stored.timeZoneId == tz, let ex = existing {
                                if !inForMerge.utcIntervals.isEmpty && ex.utcIntervals.isEmpty {
                                    existing = enrichUTCIfNeeded(ex, dayKey: key, timeZoneId: tz)
                                } else if inForMerge.utcIntervals.isEmpty && !ex.utcIntervals.isEmpty {
                                    inForMerge = enrichUTCIfNeeded(inForMerge, dayKey: key, timeZoneId: tz)
                                }
                            }
                            if let auth = ExternalParsersLogic.selectAuthoritativeLocalDayTime(
                                scanned: inForMerge,
                                archived: existing,
                                archivedTimeZoneId: stored.timeZoneId,
                                currentTimeZoneId: tz
                            ) {
                                let nextTZ = auth.timeZoneId ?? tz
                                let prevEstKept: Bool = {
                                    guard stored.timeZoneId == tz, stored.timeIsEstimated == true, let existing else { return false }
                                    if inEst { return true }
                                    guard resolveExactIncomingUTCIntervals(dayKey: key, usage: inForMerge, timeZoneId: tz) != nil else { return true }
                                    return !ExternalParsersLogic.measuredScanCoversArchivedDay(scanned: inForMerge, archived: existing, scanStatus: .complete)
                                }()
                                let nextEst: Bool? = (auth.isEstimated || inEst || prevEstKept) ? true : nil
                                let nextIntervals: [ActiveInterval]? = auth.usage.intervals.isEmpty ? nil : auth.usage.intervals
                                let nextUTC: [UTCEpochInterval]? = normalizedPersistedUTC(auth.usage.utcIntervals)
                                if stored.timeSeconds != auth.usage.totalSeconds
                                    || stored.timeIntervals != nextIntervals
                                    || stored.utcIntervals != nextUTC
                                    || stored.timeZoneId != nextTZ
                                    || stored.timeIsEstimated != nextEst {
                                    stored.timeSeconds = auth.usage.totalSeconds
                                    stored.timeIntervals = nextIntervals
                                    stored.utcIntervals = nextUTC
                                    stored.timeZoneId = nextTZ
                                    stored.timeIsEstimated = nextEst
                                    changed.insert(key)
                                }
                                didHandlePrimary = true
                            }
                        }
                    }
                } else {
                    // Incoming unknown-TZ (v6 `inTZ == nil`):
                    if let existing {
                        if stored.timeZoneId != nil {
                            // Known-TZ existing vs unknown-TZ incoming (M3)
                            if inUsage.totalSeconds > existing.totalSeconds {
                                stored.timeSeconds = min(86_400, inUsage.totalSeconds)
                                stored.timeIntervals = inUsage.intervals.isEmpty ? nil : inUsage.intervals
                                stored.utcIntervals = nil
                                stored.timeZoneId = nil
                                stored.timeIsEstimated = true
                                changed.insert(key)
                            } else if stored.timeIsEstimated != true {
                                stored.timeIsEstimated = true
                                changed.insert(key)
                            }
                        } else {
                            // P1-01: Unknown-TZ vs Unknown-TZ — NEVER blindly union differing wall-clock frames!
                            // Preserve exact equality if identical; otherwise take conservative max keeping dominant record's traceable intervals & timeIsEstimated = true!
                            let sameIvs = existing.intervals == inUsage.intervals
                            let sameSecs = existing.totalSeconds == inUsage.totalSeconds
                            if !(sameIvs && sameSecs) {
                                if inUsage.totalSeconds > existing.totalSeconds {
                                    stored.timeSeconds = min(86_400, inUsage.totalSeconds)
                                    stored.timeIntervals = inUsage.intervals.isEmpty ? nil : inUsage.intervals
                                    stored.utcIntervals = nil
                                    stored.timeZoneId = nil
                                    stored.timeIsEstimated = true
                                    changed.insert(key)
                                } else if stored.timeIsEstimated != true {
                                    stored.timeIsEstimated = true
                                    changed.insert(key)
                                }
                            } else if inEst && stored.timeIsEstimated != true {
                                stored.timeIsEstimated = true
                                changed.insert(key)
                            }
                        }
                    } else {
                        stored.timeSeconds = inUsage.totalSeconds
                        stored.timeIntervals = inUsage.intervals.isEmpty ? nil : inUsage.intervals
                        stored.utcIntervals = nil
                        stored.timeZoneId = nil
                        stored.timeIsEstimated = inEst ? true : nil
                        changed.insert(key)
                    }
                    didHandlePrimary = true
                }
                _ = didHandlePrimary
            }

            // Preserve any incoming `extraTimeLayers` idempotently (deduping against primary & nearby migrated days)!
            for layer in inExtraLayers {
                let lUsage = DayTimeUsage(intervals: layer.timeIntervals ?? [], totalSeconds: layer.timeSeconds, utcIntervals: layer.utcIntervals ?? [])
                let lTZ = layer.timeZoneId.flatMap(CoreKit.nonEmpty)
                let lEst = (layer.timeIsEstimated == true) || ((layer.timeIntervals?.isEmpty ?? true) && (layer.utcIntervals?.isEmpty ?? true) && layer.timeSeconds > 0)
                if let tz = lTZ,
                   !lEst,
                   stored.timeZoneId != tz,
                   let lUTC = resolveExactIncomingUTCIntervals(dayKey: key, usage: lUsage, timeZoneId: tz),
                   isUTCCoveredInNearbyBucket(lUTC, aroundDayKey: key, in: bucket) {
                    continue
                }
                if let tz = lTZ, stored.timeZoneId == tz {
                    var existing = DayTimeUsage(intervals: stored.timeIntervals ?? [], totalSeconds: stored.timeSeconds, utcIntervals: stored.utcIntervals ?? [])
                    let storedUTC = resolveExactStoredUTCIntervals(dayKey: key, usage: existing, timeZoneId: tz)
                    let layerLocUTC = resolveExactIncomingUTCIntervals(dayKey: key, usage: lUsage, timeZoneId: tz)
                    if storedUTC == nil, let lUTC = layerLocUTC {
                        // R7 P0-1: Do NOT fold an exact-UTC extra layer back into an uninvertible same-TZ primary!
                        if stored.timeIsEstimated != true {
                            stored.timeIsEstimated = true
                            changed.insert(key)
                        }
                        let locatableLayer = DayTimeUsage(intervals: lUsage.intervals, totalSeconds: lUsage.totalSeconds, utcIntervals: lUTC)
                        if upsertExtraTimeLayer(dayKey: key, usage: locatableLayer, timeZoneId: tz, isEstimated: lEst, into: &stored) {
                            changed.insert(key)
                        }
                    } else if let sUTC = storedUTC, layerLocUTC == nil {
                        // R8 P0-1 reverse symmetry on `inExtraLayers`: do NOT fold an uninvertible extra layer into an exact-UTC primary!
                        let locatableStored = DayTimeUsage(intervals: existing.intervals, totalSeconds: existing.totalSeconds, utcIntervals: sUTC)
                        _ = upsertExtraTimeLayer(dayKey: key, usage: locatableStored, timeZoneId: tz, isEstimated: stored.timeIsEstimated == true, into: &stored)
                        let lIvsNorm = lUsage.intervals.isEmpty ? nil : ExternalParsersLogic.unionDayIntervals(lUsage.intervals).intervals
                        stored.timeSeconds = lUsage.totalSeconds
                        stored.timeIntervals = lIvsNorm
                        stored.utcIntervals = nil
                        stored.timeZoneId = tz
                        stored.timeIsEstimated = true
                        changed.insert(key)
                    } else {
                        var lForMerge = lUsage
                        if !lForMerge.utcIntervals.isEmpty && existing.utcIntervals.isEmpty {
                            existing = enrichUTCIfNeeded(existing, dayKey: key, timeZoneId: tz)
                        } else if lForMerge.utcIntervals.isEmpty && !existing.utcIntervals.isEmpty {
                            lForMerge = enrichUTCIfNeeded(lForMerge, dayKey: key, timeZoneId: tz)
                        }
                        if let merged = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: lForMerge, archived: existing) {
                            let nextIvs: [ActiveInterval]? = merged.intervals.isEmpty ? nil : merged.intervals
                            let nextUTC: [UTCEpochInterval]? = normalizedPersistedUTC(merged.utcIntervals)
                            let nextEst: Bool? = (lEst || stored.timeIsEstimated == true) ? true : nil
                            if stored.timeSeconds != merged.totalSeconds || stored.timeIntervals != nextIvs || stored.utcIntervals != nextUTC || stored.timeIsEstimated != nextEst {
                                stored.timeSeconds = merged.totalSeconds
                                stored.timeIntervals = nextIvs
                                stored.utcIntervals = nextUTC
                                stored.timeIsEstimated = nextEst
                                changed.insert(key)
                            }
                        }
                    }
                } else if !stored.hasAnyTimeData {
                    stored.timeSeconds = layer.timeSeconds
                    stored.timeIntervals = layer.timeIntervals
                    stored.utcIntervals = layer.utcIntervals
                    stored.timeZoneId = lTZ
                    stored.timeIsEstimated = lEst ? true : nil
                    changed.insert(key)
                } else {
                    if upsertExtraTimeLayer(dayKey: key, usage: lUsage, timeZoneId: lTZ, isEstimated: lEst, into: &stored) {
                        changed.insert(key)
                    }
                }
            }
            if stored.hasAnyTimeData || !stored.models.isEmpty || !(stored.workspaces?.isEmpty ?? true) || stored.cacheCliffs > 0 || stored.cacheCliffCost > 0 {
                bucket[key] = stored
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

    public static func timeDaysInRange(
        _ data: UsageArchiveData,
        startDayKey: String,
        endDayKey: String,
        source: AgentSource
    ) -> [String: DayTimeUsage] {
        guard AppDate.isValidDayKey(startDayKey), AppDate.isValidDayKey(endDayKey), startDayKey <= endDayKey else { return [:] }
        var out: [String: DayTimeUsage] = [:]
        for (key, day) in data.sources[source] ?? [:]
        where AppDate.isValidDayKey(key) && key >= startDayKey && key <= endDayKey {
            let ivs = day.timeIntervals ?? []
            let utcIvs = day.utcIntervals ?? []
            if day.timeSeconds > 0 || !ivs.isEmpty || !utcIvs.isEmpty {
                out[key] = DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, day.timeSeconds)), utcIntervals: utcIvs)
            }
        }
        return out
    }

    public static func yearTimeDays(_ data: UsageArchiveData, year: Int, source: AgentSource) -> [String: DayTimeUsage] {
        guard (1970...9998).contains(year) else { return [:] }
        let prefix = String(format: "%04d-", year)
        var out: [String: DayTimeUsage] = [:]
        for (key, day) in data.sources[source] ?? [:] where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) {
            let ivs = day.timeIntervals ?? []
            let utcIvs = day.utcIntervals ?? []
            if day.timeSeconds > 0 || !ivs.isEmpty || !utcIvs.isEmpty {
                out[key] = DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, day.timeSeconds)), utcIntervals: utcIvs)
            }
        }
        return out
    }

    /// Extracts ALL detailed time entries (primary + `extraTimeLayers`, including persisted `utcIntervals`) for `source` across every valid day in `data`.
    public static func archivedDayTimeEntries(
        _ data: UsageArchiveData,
        source: AgentSource
    ) -> [String: ArchivedDayTimeEntry] {
        var out: [String: ArchivedDayTimeEntry] = [:]
        for (key, day) in data.sources[source] ?? [:] where AppDate.isValidDayKey(key) && day.hasAnyTimeData {
            let ivs = day.timeIntervals ?? []
            let utcIvs = day.utcIntervals ?? []
            let usage = DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, day.timeSeconds)), utcIntervals: utcIvs)
            out[key] = ArchivedDayTimeEntry(
                usage: usage,
                timeZoneId: day.timeZoneId,
                isEstimated: (day.timeIsEstimated == true) || (ivs.isEmpty && utcIvs.isEmpty && day.timeSeconds > 0),
                extraLayers: day.extraTimeLayers ?? []
            )
        }
        return out
    }

    public static func timeDaysDetailedInRange(
        _ data: UsageArchiveData,
        startDayKey: String,
        endDayKey: String,
        source: AgentSource
    ) -> [String: ArchivedDayTimeEntry] {
        guard AppDate.isValidDayKey(startDayKey), AppDate.isValidDayKey(endDayKey), startDayKey <= endDayKey else { return [:] }
        var out: [String: ArchivedDayTimeEntry] = [:]
        for (key, day) in data.sources[source] ?? [:]
        where AppDate.isValidDayKey(key) && key >= startDayKey && key <= endDayKey && day.hasAnyTimeData {
            let ivs = day.timeIntervals ?? []
            let utcIvs = day.utcIntervals ?? []
            let usage = DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, day.timeSeconds)), utcIntervals: utcIvs)
            out[key] = ArchivedDayTimeEntry(
                usage: usage,
                timeZoneId: day.timeZoneId,
                isEstimated: (day.timeIsEstimated == true) || (ivs.isEmpty && utcIvs.isEmpty && day.timeSeconds > 0),
                extraLayers: day.extraTimeLayers ?? []
            )
        }
        return out
    }

    public static func yearTimeDaysDetailed(_ data: UsageArchiveData, year: Int, source: AgentSource) -> [String: ArchivedDayTimeEntry] {
        guard (1970...9998).contains(year) else { return [:] }
        let prefix = String(format: "%04d-", year)
        var out: [String: ArchivedDayTimeEntry] = [:]
        for (key, day) in data.sources[source] ?? [:] where key.hasPrefix(prefix) && AppDate.isValidDayKey(key) && day.hasAnyTimeData {
            let ivs = day.timeIntervals ?? []
            let utcIvs = day.utcIntervals ?? []
            let usage = DayTimeUsage(intervals: ivs, totalSeconds: min(86_400, max(0, day.timeSeconds)), utcIntervals: utcIvs)
            out[key] = ArchivedDayTimeEntry(
                usage: usage,
                timeZoneId: day.timeZoneId,
                isEstimated: (day.timeIsEstimated == true) || (ivs.isEmpty && utcIvs.isEmpty && day.timeSeconds > 0),
                extraLayers: day.extraTimeLayers ?? []
            )
        }
        return out
    }

    /// Reads detailed time entries across a ±2-day padded window `[start-2d ... end+2d]`
    /// so cross-midnight, cross-year, and International Date Line (`UTC-11` ↔ `UTC+14`) timezone re-bucketing sees all boundary intervals (P0-01 + S1).
    public static func timeDaysDetailedPadded(
        _ data: UsageArchiveData,
        startDayKey: String,
        endDayKey: String,
        source: AgentSource
    ) -> [String: ArchivedDayTimeEntry] {
        guard AppDate.isValidDayKey(startDayKey), AppDate.isValidDayKey(endDayKey), startDayKey <= endDayKey else { return [:] }
        let ps = ExternalParsersLogic.offsetDayKey(startDayKey, byDays: -2) ?? startDayKey
        let pe = ExternalParsersLogic.offsetDayKey(endDayKey, byDays: 2) ?? endDayKey
        return timeDaysDetailedInRange(data, startDayKey: ps, endDayKey: pe, source: source)
    }

    /// Reads detailed time entries across `[(year-1)-12-30 ... (year+1)-01-02]` for cross-year & date-line TZ re-bucketing (P0-01 + S1).
    public static func yearTimeDaysDetailedPadded(
        _ data: UsageArchiveData,
        year: Int,
        source: AgentSource
    ) -> [String: ArchivedDayTimeEntry] {
        guard (1970...9998).contains(year) else { return [:] }
        let startKey = String(format: "%04d-01-01", year)
        let endKey = String(format: "%04d-12-31", year)
        return timeDaysDetailedPadded(data, startDayKey: startKey, endDayKey: endKey, source: source)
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

    // MARK: Scoped Remote Device Provenance & Workspace Truncation Evidence

    private static func archivedDayHasUsage(_ d: ArchivedDay) -> Bool {
        d.models.values.contains { $0.totalTokens > 0 || $0.messages > 0 || CoreKit.nonNeg($0.cost) > 0 }
    }

    private static func archivedDayHasTime(_ d: ArchivedDay) -> Bool {
        d.timeSeconds > 0 || !(d.timeIntervals?.isEmpty ?? true)
    }

    /// Returns the exact set of non-excluded remote device IDs that contributed usage OR time data
    /// for `sources` matching `dayFilter`.
    public static func contributingRemoteDeviceIds(
        remoteDevices: [String: UsageArchiveData],
        sources: Set<AgentSource>,
        excludingDeviceIds: Set<String> = [],
        includeTime: Bool = true,
        includeUsage: Bool = true,
        dayFilter: (String) -> Bool
    ) -> Set<String> {
        guard !sources.isEmpty else { return [] }
        var ids = Set<String>()
        for (deviceId, shard) in remoteDevices where !excludingDeviceIds.contains(deviceId) && !shard.isEmpty {
            var matched = false
            for src in sources where !matched {
                for (key, day) in shard.sources[src] ?? [:] where AppDate.isValidDayKey(key) && dayFilter(key) {
                    if (includeUsage && archivedDayHasUsage(day)) || (includeTime && archivedDayHasTime(day)) {
                        matched = true
                        break
                    }
                }
            }
            if matched { ids.insert(deviceId) }
        }
        return ids
    }

    public static func contributingRemoteDeviceIdsForMonth(
        remoteDevices: [String: UsageArchiveData],
        yearMonth: String,
        sources: Set<AgentSource>,
        excludingDeviceIds: Set<String> = []
    ) -> Set<String> {
        guard AppDate.isValidMonthKey(yearMonth) else { return [] }
        let prefix = yearMonth + "-"
        return contributingRemoteDeviceIds(
            remoteDevices: remoteDevices,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds,
            includeTime: true,
            includeUsage: true,
            dayFilter: { $0.hasPrefix(prefix) }
        )
    }

    public static func contributingRemoteDeviceIdsInRange(
        remoteDevices: [String: UsageArchiveData],
        startDayKey: String,
        endDayKey: String,
        sources: Set<AgentSource>,
        excludingDeviceIds: Set<String> = [],
        includeTime: Bool = false
    ) -> Set<String> {
        guard AppDate.isValidDayKey(startDayKey), AppDate.isValidDayKey(endDayKey), startDayKey <= endDayKey else { return [] }
        return contributingRemoteDeviceIds(
            remoteDevices: remoteDevices,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds,
            includeTime: includeTime,
            includeUsage: true,
            dayFilter: { $0 >= startDayKey && $0 <= endDayKey }
        )
    }

    public static func contributingRemoteDeviceIdsForYearTime(
        remoteDevices: [String: UsageArchiveData],
        year: Int,
        sources: Set<AgentSource>,
        excludingDeviceIds: Set<String> = []
    ) -> Set<String> {
        guard (1970...9998).contains(year) else { return [] }
        let prefix = String(format: "%04d-", year)
        return contributingRemoteDeviceIds(
            remoteDevices: remoteDevices,
            sources: sources,
            excludingDeviceIds: excludingDeviceIds,
            includeTime: true,
            includeUsage: false,
            dayFilter: { $0.hasPrefix(prefix) }
        )
    }

    /// Inspects remote device shards for one source & day predicate to report:
    /// - unique contributing remote device IDs (usage),
    /// - whether any remote device had >= 5 workspaces (top-5 truncated),
    /// - whether any remote device contributed cost without workspace attribution (e.g. legacy v4 shard).
    public static func remoteWorkspaceCoverage(
        remoteDevices: [String: UsageArchiveData],
        source: AgentSource,
        excludingDeviceIds: Set<String> = [],
        dayFilter: (String) -> Bool
    ) -> (deviceIds: Set<String>, hasTruncatedWorkspaces: Bool, hasUnattributedCost: Bool) {
        var deviceIds = Set<String>()
        var truncated = false
        var unattributed = false
        for (deviceId, shard) in remoteDevices where !excludingDeviceIds.contains(deviceId) && !shard.isEmpty {
            guard let srcDays = shard.sources[source], !srcDays.isEmpty else { continue }
            var devCost = 0.0
            var devHasUsage = false
            var devWsNames = Set<String>()
            var devWsCost = 0.0
            for (key, day) in srcDays where AppDate.isValidDayKey(key) && dayFilter(key) {
                if archivedDayHasUsage(day) {
                    devHasUsage = true
                    let dayCost = CoreKit.nonNeg(day.totalCost)
                    devCost += dayCost
                    if let wsMap = day.workspaces, !wsMap.isEmpty {
                        if wsMap.count >= 5 { truncated = true }
                        var dayWsSum = 0.0
                        for (name, w) in wsMap where CoreKit.nonEmpty(name) != nil {
                            devWsNames.insert(name)
                            dayWsSum += CoreKit.nonNeg(w.cost)
                        }
                        devWsCost += dayWsSum
                        // Detect BOTH zero workspace attribution AND partial positive unattributed cost (M6, allowing $0.002 quantization tolerance).
                        if dayCost > 0.002 && (dayWsSum + 0.002) < dayCost { unattributed = true }
                    } else if dayCost > 0.002 {
                        unattributed = true
                    }
                }
            }
            if devHasUsage {
                deviceIds.insert(deviceId)
                if devWsNames.count >= 5 { truncated = true }
                if devCost > 0.002 && (devWsCost + 0.002) < devCost { unattributed = true }
            }
        }
        return (deviceIds, truncated, unattributed)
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
