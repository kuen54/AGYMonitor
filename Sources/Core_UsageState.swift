import Foundation

// Usage loading phases, refresh queue, month navigation, load/archive gates & freshness policy.
public enum UsageLoadError: String, Equatable, Sendable { case scriptFailed }

public enum LoadPhase<Value: Equatable & Sendable>: Equatable, Sendable {
    case idle, loading(cached: Value?), loaded(Value), empty, failed(UsageLoadError, cached: Value?)
    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
    public var value: Value? {
        switch self {
        case .loaded(let v): v
        case .loading(let c), .failed(_, let c): c
        case .idle, .empty: nil
        }
    }
    public var cachedValue: Value? { value }
    public var error: UsageLoadError? {
        if case .failed(let e, _) = self { return e }
        return nil
    }
    public var hasFailedWithoutValue: Bool { error != nil && value == nil }
    public func transitioningToLoading() -> LoadPhase<Value> { .loading(cached: value) }
}

public struct CurrentMonthBundle: Equatable, Sendable {
    public let today, week, month: PeriodUsage
    public let dailyBreakdown: [DailyUsage]?
    public let time: TimeData?
    public init(today: PeriodUsage, week: PeriodUsage, month: PeriodUsage, dailyBreakdown: [DailyUsage]?, time: TimeData?) {
        (self.today, self.week, self.month, self.dailyBreakdown, self.time) = (today, week, month, dailyBreakdown, time)
    }
}

public struct HistoricalMonthBundle: Equatable, Sendable {
    public let month: PeriodUsage
    public let dailyBreakdown: [DailyUsage]?
    public let time: TimeData?
    public init(month: PeriodUsage, dailyBreakdown: [DailyUsage]?, time: TimeData?) {
        (self.month, self.dailyBreakdown, self.time) = (month, dailyBreakdown, time)
    }
}

public enum RefreshQueueCompletion: Equatable, Sendable { case idle, runFollowUp(force: Bool) }

public enum RefreshQueueGenerationCompletion: Equatable, Sendable {
    case ignored
    case idle
    case runFollowUp(force: Bool, generation: UInt64)
}

public struct RefreshQueueState: Equatable, Sendable {
    public private(set) var isInFlight = false
    public private(set) var currentForce = false
    public private(set) var pendingFollowUp = false
    public private(set) var pendingForce = false
    public private(set) var generation: UInt64 = 0
    public var hasPendingFollowUp: Bool { pendingFollowUp }
    public init() {}

    public mutating func request(force: Bool) -> (shouldStartNow: Bool, effectiveForce: Bool) {
        let res = beginRequest(force: force)
        return (res.shouldStartNow, res.effectiveForce)
    }

    public mutating func beginRequest(force: Bool) -> (shouldStartNow: Bool, effectiveForce: Bool, generation: UInt64) {
        if !isInFlight {
            generation &+= 1
            (isInFlight, currentForce, pendingFollowUp, pendingForce) = (true, force, false, false)
            return (true, force, generation)
        }
        if force { (pendingFollowUp, pendingForce) = (true, true) }
        return (false, false, generation)
    }

    public func isCurrent(generation token: UInt64) -> Bool {
        isInFlight && token > 0 && token == generation
    }

    public func phaseForIntermediateResult<Value: Equatable & Sendable>(_ resultPhase: LoadPhase<Value>) -> LoadPhase<Value> {
        pendingFollowUp ? resultPhase.transitioningToLoading() : resultPhase
    }

    public mutating func complete() -> (shouldRunFollowUp: Bool, followUpForce: Bool) {
        if pendingFollowUp {
            let nextForce = pendingForce
            generation &+= 1
            (isInFlight, currentForce, pendingFollowUp, pendingForce) = (true, nextForce, false, false)
            return (true, nextForce)
        }
        (isInFlight, currentForce) = (false, false)
        return (false, false)
    }

    public mutating func completeAction() -> RefreshQueueCompletion {
        let next = complete()
        return next.shouldRunFollowUp ? .runFollowUp(force: next.followUpForce) : .idle
    }

    public mutating func completeAction(generation token: UInt64) -> RefreshQueueGenerationCompletion {
        guard isCurrent(generation: token) else { return .ignored }
        let next = complete()
        return next.shouldRunFollowUp ? .runFollowUp(force: next.followUpForce, generation: generation) : .idle
    }

    /// Cancels any queued or in-flight refresh on MainActor by advancing generation and clearing `isInFlight`,
    /// preventing stale callbacks from terminating a newer flight AND preventing cancelled work items from deadlocking the queue (M1).
    @discardableResult
    public mutating func cancelInFlight(
        requeueFollowUp: Bool = false,
        force: Bool = false
    ) -> (shouldStartNow: Bool, effectiveForce: Bool, generation: UInt64)? {
        generation &+= 1
        (isInFlight, currentForce, pendingFollowUp, pendingForce) = (false, false, false, false)
        guard requeueFollowUp else { return nil }
        return beginRequest(force: force)
    }

    public mutating func reset() {
        generation &+= 1
        (isInFlight, currentForce, pendingFollowUp, pendingForce) = (false, false, false, false)
    }
}

public struct MonthNavigationState: Equatable, Sendable {
    public private(set) var viewingYear, viewingMonth: Int
    public private(set) var followingCurrentMonth: Bool
    public var yearMonthKey: String { SnapshotFreshnessPolicy.yearMonthKey(year: viewingYear, month: viewingMonth) }

    public init(now: Date = Date()) {
        let cal = AppDate.gregorian
        (viewingYear, viewingMonth, followingCurrentMonth) = (cal.component(.year, from: now), cal.component(.month, from: now), true)
    }
    public init(year: Int, month: Int, followingCurrentMonth: Bool) {
        (self.viewingYear, self.viewingMonth, self.followingCurrentMonth) = (year, month, followingCurrentMonth)
    }
    public func isViewingCurrentMonth(now: Date = Date()) -> Bool { Self.isCurrentMonth(year: viewingYear, month: viewingMonth, now: now) }
    public static func isCurrentMonth(year: Int, month: Int, now: Date = Date()) -> Bool {
        SnapshotFreshnessPolicy.isFreshCurrentMonthFetch(fetchedYear: year, fetchedMonth: month, now: now)
    }
    public mutating func setViewing(year: Int, month: Int, now: Date = Date()) {
        (viewingYear, viewingMonth) = (year, month)
        followingCurrentMonth = isViewingCurrentMonth(now: now)
    }
    @discardableResult
    public mutating func navigate(offset: Int, now: Date = Date()) -> Bool {
        let cal = AppDate.gregorian
        guard let date = cal.date(from: DateComponents(year: viewingYear, month: viewingMonth + offset, day: 1)) else { return false }
        setViewing(year: cal.component(.year, from: date), month: cal.component(.month, from: date), now: now)
        return true
    }
    @discardableResult
    public mutating func syncClock(now: Date = Date()) -> Bool {
        guard followingCurrentMonth else { return false }
        let cal = AppDate.gregorian
        let (y, m) = (cal.component(.year, from: now), cal.component(.month, from: now))
        guard viewingYear != y || viewingMonth != m else { return false }
        (viewingYear, viewingMonth) = (y, m)
        return true
    }
}

public struct YearLoadGate: Equatable, Sendable {
    public private(set) var activeYear: Int? = nil
    public private(set) var generation = 0
    public init() {}

    public mutating func beginLoad(year: Int, force: Bool, hasCachedValue: Bool) -> Int? {
        if !force && hasCachedValue {
            if activeYear != nil { invalidateAll() }
            return nil
        }
        if !force && activeYear == year { return nil }
        generation += 1
        activeYear = year
        return generation
    }
    public mutating func completeLoad(generation gen: Int) { if gen == generation { activeYear = nil } }
    public mutating func invalidateAll() {
        activeYear = nil
        generation += 1
    }
}

public struct HistoricalMonthLoadGate: Equatable, Sendable {
    public private(set) var activeYearMonth: String? = nil
    public private(set) var generation = 0
    public init() {}

    public mutating func beginLoad(yearMonth: String, force: Bool) -> Int? {
        if !force && activeYearMonth == yearMonth { return nil }
        generation += 1
        activeYearMonth = yearMonth
        return generation
    }
    public func isCurrent(generation gen: Int, yearMonth: String, currentYearMonth: String) -> Bool {
        gen == generation && yearMonth == currentYearMonth
    }
    public mutating func completeLoad(generation gen: Int) { if gen == generation { activeYearMonth = nil } }
    public mutating func invalidate() {
        activeYearMonth = nil
        generation += 1
    }
}

public struct ArchiveSweepGate: Equatable, Sendable {
    public private(set) var isInFlight = false
    public private(set) var lastSucceededAt: Date?
    public private(set) var generation = 0
    public let minInterval: TimeInterval

    public init(minInterval: TimeInterval = 6 * 3600, lastSucceededAt: Date? = nil) {
        (self.minInterval, self.lastSucceededAt) = (minInterval, lastSucceededAt)
    }
    public mutating func shouldStart(force: Bool, enabled: Bool, now: Date = Date()) -> Bool {
        beginSweep(force: force, enabled: enabled, now: now) != nil
    }
    public mutating func beginSweep(force: Bool, enabled: Bool, now: Date = Date()) -> Int? {
        guard enabled, !isInFlight else { return nil }
        if !force, let last = lastSucceededAt, now.timeIntervalSince(last) < minInterval { return nil }
        isInFlight = true
        generation += 1
        return generation
    }
    public func isCurrent(generation token: Int) -> Bool { token == generation }
    public mutating func finish(succeeded: Bool, now: Date = Date()) {
        isInFlight = false
        if succeeded { lastSucceededAt = now }
    }
    @discardableResult
    public mutating func finish(generation token: Int, succeeded: Bool, now: Date = Date()) -> Bool {
        guard isInFlight, token > 0, token == generation else { return false }
        finish(succeeded: succeeded, now: now)
        return true
    }
    public mutating func reset() {
        (isInFlight, lastSucceededAt) = (false, nil)
        generation += 1
    }
}

public enum SnapshotFreshnessPolicy {
    public static func yearMonthKey(year: Int, month: Int) -> String { String(format: "%04d-%02d", year, month) }
    public static func currentYearMonthKey(now: Date = Date()) -> String {
        let cal = AppDate.gregorian
        return yearMonthKey(year: cal.component(.year, from: now), month: cal.component(.month, from: now))
    }
    public static func isFreshCurrentMonthFetch(fetchedYear: Int, fetchedMonth: Int, now: Date = Date()) -> Bool {
        let cal = AppDate.gregorian
        return fetchedYear == cal.component(.year, from: now) && fetchedMonth == cal.component(.month, from: now)
    }
    public static func isFreshCurrentMonthFetch(fetchedYearMonth: String, now: Date = Date()) -> Bool {
        fetchedYearMonth == currentYearMonthKey(now: now)
    }
    public static func isCompleteHistoricalSnapshot(year: Int, month: Int, lastUpdated: Date) -> Bool {
        AppDate.gregorian.date(from: DateComponents(year: year, month: month + 1, day: 1)).map { lastUpdated >= $0 } ?? false
    }
    public static func clampedYear(_ year: Int, now: Date = Date()) -> Int {
        min(max(year, 1970), AppDate.gregorian.component(.year, from: now))
    }
}

public enum UsageStateLogic {
    public static func isEffectivelyEmpty(month: PeriodUsage, dailyBreakdown: [DailyUsage]?, time: TimeData?) -> Bool {
        let hasDaily = !(dailyBreakdown?.isEmpty ?? true)
        let hasTime = time?.days.values.contains { $0.totalSeconds > 0 || !$0.intervals.isEmpty } ?? false
        return month.cost == 0 && month.totalTokens == 0 && month.totalMessages == 0 && !hasDaily && !hasTime
    }
    public static func classifyCurrentMonth(
        today: PeriodUsage?, week: PeriodUsage?, month: PeriodUsage?,
        dailyBreakdown: [DailyUsage]?, time: TimeData?, scriptSucceeded: Bool, cached: CurrentMonthBundle?
    ) -> LoadPhase<CurrentMonthBundle> {
        guard scriptSucceeded, let m = month else { return .failed(.scriptFailed, cached: cached) }
        let zero = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        return .loaded(CurrentMonthBundle(today: today ?? zero, week: week ?? zero, month: m, dailyBreakdown: dailyBreakdown, time: time))
    }
    public static func classifyHistoricalMonth(
        month: PeriodUsage?, dailyBreakdown: [DailyUsage]?, time: TimeData?, scriptSucceeded: Bool, cached: HistoricalMonthBundle?
    ) -> LoadPhase<HistoricalMonthBundle> {
        guard scriptSucceeded, let m = month else { return .failed(.scriptFailed, cached: cached) }
        return isEffectivelyEmpty(month: m, dailyBreakdown: dailyBreakdown, time: time)
            ? .empty
            : .loaded(HistoricalMonthBundle(month: m, dailyBreakdown: dailyBreakdown, time: time))
    }
}

// MARK: - v3.1.0 Multi-Harness Data Source Selection State Machine (Zero Shadow Booleans)

public struct DataSourceSelectionState: Equatable, Sendable {
    public private(set) var enabledSources: Set<AgentSource>
    public private(set) var usageFilter: UsageSourceFilter
    public private(set) var selectedPlanSource: AgentSource

    public init(
        externalRawValues: [String] = [],
        usageFilter: UsageSourceFilter = .all,
        selectedPlanSource: AgentSource = .antigravity
    ) {
        var sources: Set<AgentSource> = [.antigravity]
        for raw in externalRawValues {
            if let s = AgentSource(rawValue: CoreKit.trim(raw)), s != .antigravity {
                sources.insert(s)
            }
        }
        self.enabledSources = sources
        if sources.count <= 1 {
            self.usageFilter = .all
        } else if let target = usageFilter.agentSource, !sources.contains(target) {
            self.usageFilter = .all
        } else {
            self.usageFilter = usageFilter
        }
        self.selectedPlanSource = sources.contains(selectedPlanSource) ? selectedPlanSource : .antigravity
    }

    public init(
        enabledSources: Set<AgentSource>,
        usageFilter: UsageSourceFilter = .all,
        selectedPlanSource: AgentSource = .antigravity
    ) {
        var sources = enabledSources
        sources.insert(.antigravity)
        self.enabledSources = sources
        if sources.count <= 1 {
            self.usageFilter = .all
        } else if let target = usageFilter.agentSource, !sources.contains(target) {
            self.usageFilter = .all
        } else {
            self.usageFilter = usageFilter
        }
        self.selectedPlanSource = sources.contains(selectedPlanSource) ? selectedPlanSource : .antigravity
    }

    public func isEnabled(_ source: AgentSource) -> Bool {
        source == .antigravity || enabledSources.contains(source)
    }

    public var hasMultipleSources: Bool {
        enabledSources.count > 1
    }

    public var orderedEnabledSources: [AgentSource] {
        AgentSource.allCases.filter(enabledSources.contains)
    }

    public var visibleUsageFilters: [UsageSourceFilter] {
        guard hasMultipleSources else { return [] }
        return [.all] + orderedEnabledSources.map(UsageSourceFilter.init(source:))
    }

    public var effectiveUsageSources: Set<AgentSource> {
        guard hasMultipleSources else { return [.antigravity] }
        if let single = usageFilter.agentSource, enabledSources.contains(single) {
            return [single]
        }
        return enabledSources
    }

    public var enabledSourcesMask: Int {
        orderedEnabledSources.reduce(0) { $0 | $1.maskBit }
    }

    public var effectiveUsageSourcesMask: Int {
        AgentSource.allCases.filter(effectiveUsageSources.contains).reduce(0) { $0 | $1.maskBit }
    }

    public var persistedExternalRawValues: [String] {
        orderedEnabledSources.filter { $0 != .antigravity }.map(\.rawValue)
    }

    fileprivate mutating func setEnabledSources(_ next: Set<AgentSource>) {
        var normalized = next
        normalized.insert(.antigravity)
        enabledSources = normalized
        if normalized.count <= 1 {
            usageFilter = .all
        } else if let single = usageFilter.agentSource, !normalized.contains(single) {
            usageFilter = .all
        }
        if !normalized.contains(selectedPlanSource) {
            selectedPlanSource = .antigravity
        }
    }

    fileprivate mutating func setUsageFilter(_ next: UsageSourceFilter) {
        guard hasMultipleSources else {
            usageFilter = .all
            return
        }
        if let single = next.agentSource, !enabledSources.contains(single) {
            usageFilter = .all
        } else {
            usageFilter = next
        }
    }

    fileprivate mutating func setPlanSource(_ next: AgentSource) {
        selectedPlanSource = enabledSources.contains(next) ? next : .antigravity
    }
}

public enum DataSourceSelectionEvent: Equatable, Sendable {
    case setSourceEnabled(AgentSource, Bool)
    case toggleSource(AgentSource)
    case selectUsageFilter(UsageSourceFilter)
    case selectPlanSource(AgentSource)
    case resetToDefault
}

public enum DataSourceSelectionEffect: Equatable, Sendable {
    case persistExternalSources([String])
    case reloadSources(Set<AgentSource>)
}

public enum DataSourceSelectionMachine {
    public static func reduce(_ state: inout DataSourceSelectionState, event: DataSourceSelectionEvent) -> [DataSourceSelectionEffect] {
        let prevSources = state.enabledSources
        switch event {
        case .setSourceEnabled(let source, let enabled):
            guard source != .antigravity else { return [] }
            var next = prevSources
            if enabled { next.insert(source) } else { next.remove(source) }
            state.setEnabledSources(next)
            guard state.enabledSources != prevSources else { return [] }
            return [.persistExternalSources(state.persistedExternalRawValues), .reloadSources(state.enabledSources)]

        case .toggleSource(let source):
            guard source != .antigravity else { return [] }
            let wantEnabled = !prevSources.contains(source)
            return reduce(&state, event: .setSourceEnabled(source, wantEnabled))

        case .selectUsageFilter(let filter):
            state.setUsageFilter(filter)
            return []

        case .selectPlanSource(let source):
            state.setPlanSource(source)
            return []

        case .resetToDefault:
            state.setEnabledSources([.antigravity])
            state.setUsageFilter(.all)
            state.setPlanSource(.antigravity)
            guard state.enabledSources != prevSources else { return [] }
            return [.persistExternalSources([]), .reloadSources(state.enabledSources)]
        }
    }
}

// MARK: - Stage 3 Identified Month Results, Per-Source Yearly Cache, Multi-Consumer Coordinator & Specimen State Machine

/// Complete projection identity for current-month and historical-month results.
/// Any scope mismatch synchronously drops cached bundles instead of misattributing stale sources/dates.
public struct MonthProjectionIdentity: Hashable, Equatable, Sendable {
    public let year: Int
    public let month: Int
    public let effectiveSources: Set<AgentSource>
    public let enabledSources: Set<AgentSource>
    public let syncEnabled: Bool
    public let excludedDeviceIds: Set<String>
    public let deviceScopeRevision: UInt64
    public let timeZoneId: String
    public let dataRevision: UInt64
    /// Non-nil for current-month projections; nil for historical months.
    public let calendarIdentity: ScanCalendarIdentity?

    public var yearMonthKey: String { String(format: "%04d-%02d", year, month) }
    public var effectiveSourcesMask: Int { AgentSource.allCases.filter(effectiveSources.contains).reduce(0) { $0 | $1.maskBit } }
    public var enabledSourcesMask: Int { AgentSource.allCases.filter(enabledSources.contains).reduce(0) { $0 | $1.maskBit } }

    public init(
        year: Int,
        month: Int,
        effectiveSources: Set<AgentSource>,
        enabledSources: Set<AgentSource>,
        syncEnabled: Bool,
        excludedDeviceIds: Set<String>,
        deviceScopeRevision: UInt64,
        timeZoneId: String,
        dataRevision: UInt64 = 0,
        calendarIdentity: ScanCalendarIdentity? = nil
    ) {
        self.year = year
        self.month = month
        self.effectiveSources = effectiveSources
        self.enabledSources = enabledSources
        self.syncEnabled = syncEnabled
        self.excludedDeviceIds = excludedDeviceIds
        self.deviceScopeRevision = deviceScopeRevision
        self.timeZoneId = timeZoneId
        self.dataRevision = dataRevision
        self.calendarIdentity = calendarIdentity
    }

    /// True iff two month projections share the exact same year/month, source scope, device scope, timezone,
    /// and (for current month) Gregorian calendar day & week identity.
    public func isScopeCompatible(with other: MonthProjectionIdentity) -> Bool {
        year == other.year
            && month == other.month
            && effectiveSources == other.effectiveSources
            && enabledSources == other.enabledSources
            && syncEnabled == other.syncEnabled
            && excludedDeviceIds == other.excludedDeviceIds
            && deviceScopeRevision == other.deviceScopeRevision
            && timeZoneId == other.timeZoneId
            && calendarIdentity == other.calendarIdentity
    }
}

public struct DateRangeSpan: Hashable, Equatable, Sendable {
    public let start: String
    public let end: String

    public init(start: String, end: String) {
        self.start = start
        self.end = end
    }

    public func contains(_ dayKey: String) -> Bool {
        dayKey >= start && dayKey <= end
    }

    public func intersects(dayKeys: [String]) -> Bool {
        dayKeys.contains { contains($0) }
    }
}

public struct IdentifiedCurrentMonthResult: Equatable, Sendable {
    public let identity: MonthProjectionIdentity
    public let bundle: CurrentMonthBundle
    public let attributions: [UsagePeriodScope: UsageSourceBreakdown]
    public let completenessByScope: [UsagePeriodScope: SpecimenScopeCompleteness]
    public let failedSourcesByScope: [UsagePeriodScope: Set<AgentSource>]
    public let partialSourcesByScope: [UsagePeriodScope: Set<AgentSource>]
    public let dailyModelSources: [String: [String: Set<AgentSource>]]
    public let timeEstimatedDayKeys: Set<String>
    public let timeOverlappedDayKeys: Set<String>
    public let contributingRemoteDeviceIdsByScope: [UsagePeriodScope: Set<String>]
    public let localWorkspaceCostByScope: [UsagePeriodScope: [String: Double]]
    public let selectedWeekTimeIsPartial: Bool
    public let isPinnableCompletedBatch: Bool
    public let failedTimeDateRangesBySource: [AgentSource: [DateRangeSpan]]
    public let batchCoveredSources: Set<AgentSource>
    public let batchTerminalSources: Set<AgentSource>
    public let batchScanAuthEpoch: UInt64
    public let batchDataRevision: UInt64

    public init(
        identity: MonthProjectionIdentity,
        bundle: CurrentMonthBundle,
        attributions: [UsagePeriodScope: UsageSourceBreakdown],
        completenessByScope: [UsagePeriodScope: SpecimenScopeCompleteness],
        failedSourcesByScope: [UsagePeriodScope: Set<AgentSource>] = [:],
        partialSourcesByScope: [UsagePeriodScope: Set<AgentSource>] = [:],
        dailyModelSources: [String: [String: Set<AgentSource>]] = [:],
        timeEstimatedDayKeys: Set<String> = [],
        timeOverlappedDayKeys: Set<String> = [],
        contributingRemoteDeviceIdsByScope: [UsagePeriodScope: Set<String>] = [:],
        localWorkspaceCostByScope: [UsagePeriodScope: [String: Double]] = [:],
        selectedWeekTimeIsPartial: Bool = false,
        isPinnableCompletedBatch: Bool = true,
        failedTimeDateRangesBySource: [AgentSource: [DateRangeSpan]] = [:],
        batchCoveredSources: Set<AgentSource> = [],
        batchTerminalSources: Set<AgentSource> = [],
        batchScanAuthEpoch: UInt64 = 0,
        batchDataRevision: UInt64 = 0
    ) {
        self.identity = identity
        self.bundle = bundle
        self.attributions = attributions
        self.completenessByScope = completenessByScope
        self.failedSourcesByScope = failedSourcesByScope
        self.partialSourcesByScope = partialSourcesByScope
        self.dailyModelSources = dailyModelSources
        self.timeEstimatedDayKeys = timeEstimatedDayKeys
        self.timeOverlappedDayKeys = timeOverlappedDayKeys
        self.contributingRemoteDeviceIdsByScope = contributingRemoteDeviceIdsByScope
        self.localWorkspaceCostByScope = localWorkspaceCostByScope
        self.selectedWeekTimeIsPartial = selectedWeekTimeIsPartial
        self.isPinnableCompletedBatch = isPinnableCompletedBatch
        self.failedTimeDateRangesBySource = failedTimeDateRangesBySource
        self.batchCoveredSources = batchCoveredSources
        self.batchTerminalSources = batchTerminalSources
        self.batchScanAuthEpoch = batchScanAuthEpoch
        self.batchDataRevision = batchDataRevision
    }
}

public struct IdentifiedHistoricalMonthResult: Equatable, Sendable {
    public let identity: MonthProjectionIdentity
    public let bundle: HistoricalMonthBundle
    public let attribution: UsageSourceBreakdown
    public let completeness: SpecimenScopeCompleteness
    public let failedSources: Set<AgentSource>
    public let partialSources: Set<AgentSource>
    public let isExplicitEmpty: Bool
    public let dailyModelSources: [String: [String: Set<AgentSource>]]
    public let timeEstimatedDayKeys: Set<String>
    public let timeOverlappedDayKeys: Set<String>
    public let contributingRemoteDeviceIds: Set<String>
    public let localWorkspaceCostByName: [String: Double]
    public let selectedWeekTimeIsPartial: Bool
    public let isPinnableCompletedBatch: Bool
    public let failedTimeDateRangesBySource: [AgentSource: [DateRangeSpan]]
    public let batchCoveredSources: Set<AgentSource>
    public let batchTerminalSources: Set<AgentSource>
    public let batchScanAuthEpoch: UInt64
    public let batchDataRevision: UInt64

    public init(
        identity: MonthProjectionIdentity,
        bundle: HistoricalMonthBundle,
        attribution: UsageSourceBreakdown,
        completeness: SpecimenScopeCompleteness,
        failedSources: Set<AgentSource> = [],
        partialSources: Set<AgentSource> = [],
        isExplicitEmpty: Bool = false,
        dailyModelSources: [String: [String: Set<AgentSource>]] = [:],
        timeEstimatedDayKeys: Set<String> = [],
        timeOverlappedDayKeys: Set<String> = [],
        contributingRemoteDeviceIds: Set<String> = [],
        localWorkspaceCostByName: [String: Double] = [:],
        selectedWeekTimeIsPartial: Bool = false,
        isPinnableCompletedBatch: Bool = true,
        failedTimeDateRangesBySource: [AgentSource: [DateRangeSpan]] = [:],
        batchCoveredSources: Set<AgentSource> = [],
        batchTerminalSources: Set<AgentSource> = [],
        batchScanAuthEpoch: UInt64 = 0,
        batchDataRevision: UInt64 = 0
    ) {
        self.identity = identity
        self.bundle = bundle
        self.attribution = attribution
        self.completeness = completeness
        self.failedSources = failedSources
        self.partialSources = partialSources
        self.isExplicitEmpty = isExplicitEmpty
        self.dailyModelSources = dailyModelSources
        self.timeEstimatedDayKeys = timeEstimatedDayKeys
        self.timeOverlappedDayKeys = timeOverlappedDayKeys
        self.contributingRemoteDeviceIds = contributingRemoteDeviceIds
        self.localWorkspaceCostByName = localWorkspaceCostByName
        self.selectedWeekTimeIsPartial = selectedWeekTimeIsPartial
        self.isPinnableCompletedBatch = isPinnableCompletedBatch
        self.failedTimeDateRangesBySource = failedTimeDateRangesBySource
        self.batchCoveredSources = batchCoveredSources
        self.batchTerminalSources = batchTerminalSources
        self.batchScanAuthEpoch = batchScanAuthEpoch
        self.batchDataRevision = batchDataRevision
    }
}

public enum YearTimeConsumer: String, Hashable, Equatable, Sendable {
    case foreground
    case wallpaper
    case specimen
}

/// Tracks per-year time data revisions independently from persistence (`archiveHistoryLocally` / Cloud Sync)
/// and from unrelated years or cost-only edits.
public struct YearTimeRevisionTracker: Equatable, Sendable {
    public private(set) var perYearDataRevision: [Int: UInt64] = [:]
    public private(set) var deviceScopeRevision: UInt64 = 0

    public init() {}

    public func yearDataRevision(for year: Int) -> UInt64 {
        perYearDataRevision[year] ?? 0
    }

    @discardableResult
    public mutating func bumpYear(_ year: Int) -> UInt64 {
        let next = (perYearDataRevision[year] ?? 0) &+ 1
        perYearDataRevision[year] = next
        return next
    }

    public mutating func bumpYears(_ years: Set<Int>) {
        for y in years { _ = bumpYear(y) }
    }

    @discardableResult
    public mutating func bumpDeviceScope() -> UInt64 {
        deviceScopeRevision &+= 1
        return deviceScopeRevision
    }
}

public struct YearTimeCacheKey: Hashable, Equatable, Sendable {
    public let year: Int
    public let enabledSourcesMask: Int
    public let timeZoneId: String
    public let yearDataRev: UInt64
    public let deviceScopeRev: UInt64

    /// Composite revision token preserving backwards compatibility with callers inspecting a single revision integer.
    public var archiveRemoteRev: UInt64 {
        deviceScopeRev == 0 ? yearDataRev : (yearDataRev ^ (deviceScopeRev &* 0x9E37_79B9_7F4A_7C15))
    }

    public init(year: Int, enabledSourcesMask: Int, timeZoneId: String, yearDataRev: UInt64, deviceScopeRev: UInt64) {
        self.year = year
        self.enabledSourcesMask = enabledSourcesMask
        self.timeZoneId = timeZoneId
        self.yearDataRev = yearDataRev
        self.deviceScopeRev = deviceScopeRev
    }

    public init(year: Int, enabledSourcesMask: Int, timeZoneId: String, archiveRemoteRev: UInt64) {
        self.year = year
        self.enabledSourcesMask = enabledSourcesMask
        self.timeZoneId = timeZoneId
        self.yearDataRev = archiveRemoteRev
        self.deviceScopeRev = 0
    }
}

public struct YearTimeProjectionIdentity: Hashable, Equatable, Sendable {
    public let year: Int
    public let effectiveSourcesMask: Int
    public let timeZoneId: String
    public let yearDataRev: UInt64
    public let deviceScopeRev: UInt64
    public let consumer: YearTimeConsumer

    public var archiveRemoteRev: UInt64 {
        deviceScopeRev == 0 ? yearDataRev : (yearDataRev ^ (deviceScopeRev &* 0x9E37_79B9_7F4A_7C15))
    }

    public init(
        year: Int,
        effectiveSourcesMask: Int,
        timeZoneId: String,
        yearDataRev: UInt64,
        deviceScopeRev: UInt64,
        consumer: YearTimeConsumer
    ) {
        self.year = year
        self.effectiveSourcesMask = effectiveSourcesMask
        self.timeZoneId = timeZoneId
        self.yearDataRev = yearDataRev
        self.deviceScopeRev = deviceScopeRev
        self.consumer = consumer
    }

    public init(
        year: Int,
        effectiveSourcesMask: Int,
        timeZoneId: String,
        archiveRemoteRev: UInt64,
        consumer: YearTimeConsumer
    ) {
        self.year = year
        self.effectiveSourcesMask = effectiveSourcesMask
        self.timeZoneId = timeZoneId
        self.yearDataRev = archiveRemoteRev
        self.deviceScopeRev = 0
        self.consumer = consumer
    }
}

public enum YearTimeSourceAvailability: Equatable, Sendable {
    case available
    case partial
    case failed
}

public struct YearTimeCachedYear: Equatable, Sendable {
    public let key: YearTimeCacheKey
    public let perSourceDays: [AgentSource: [String: DayTimeUsage]]
    public let sourceAvailability: [AgentSource: YearTimeSourceAvailability]
    /// Per-source remote peer day maps (each element is one non-excluded remote device's days for that source).
    public let remoteDaysBySource: [AgentSource: [[String: DayTimeUsage]]]
    /// Per-source contributing non-excluded remote device IDs (for accurate cross-source unique device counts).
    public let remoteDeviceIdsBySource: [AgentSource: Set<String>]
    /// Explicit per-source local estimated day keys (e.g. v7 `timeIsEstimated == true` or DST/legacy fallback, P1-04).
    public let perSourceEstimatedDayKeys: [AgentSource: Set<String>]
    /// Explicit per-source remote estimated day keys (P0-02 + P1-04).
    public let remoteEstimatedDayKeysBySource: [AgentSource: Set<String>]

    public init(
        key: YearTimeCacheKey,
        perSourceDays: [AgentSource: [String: DayTimeUsage]],
        sourceAvailability: [AgentSource: YearTimeSourceAvailability],
        remoteDaysBySource: [AgentSource: [[String: DayTimeUsage]]] = [:],
        remoteDeviceIdsBySource: [AgentSource: Set<String>] = [:],
        perSourceEstimatedDayKeys: [AgentSource: Set<String>] = [:],
        remoteEstimatedDayKeysBySource: [AgentSource: Set<String>] = [:]
    ) {
        self.key = key
        self.perSourceDays = perSourceDays
        self.sourceAvailability = sourceAvailability
        self.remoteDaysBySource = remoteDaysBySource
        self.remoteDeviceIdsBySource = remoteDeviceIdsBySource
        self.perSourceEstimatedDayKeys = perSourceEstimatedDayKeys
        self.remoteEstimatedDayKeysBySource = remoteEstimatedDayKeysBySource
    }

    public func isSourceAvailable(_ source: AgentSource) -> Bool {
        sourceAvailability[source] == .available
    }

    public func hasUsableData(for source: AgentSource) -> Bool {
        let av = sourceAvailability[source]
        return av == .available || av == .partial
    }

    /// Strict completeness check: EVERY requested source must be `.available` (neither `.partial` nor `.failed`).
    public func hasAllRequestedSources(_ sources: Set<AgentSource>) -> Bool {
        !sources.isEmpty && sources.allSatisfy { sourceAvailability[$0] == .available }
    }
}

public struct YearTimeProjection: Equatable, Sendable {
    public let identity: YearTimeProjectionIdentity
    public let days: [String: Int]
    public let availableSources: Set<AgentSource>
    public let partialSources: Set<AgentSource>
    public let missingSources: Set<AgentSource>
    public let overlappedDayKeys: Set<String>
    public let estimatedDayKeys: Set<String>
    public let hasMergedOverlaps: Bool
    public let hasEstimatedDuration: Bool
    public let hasRemoteData: Bool
    public let contributingRemoteDeviceCount: Int

    public var isComplete: Bool { missingSources.isEmpty && partialSources.isEmpty }
    public var isAllFailed: Bool { availableSources.isEmpty && !missingSources.isEmpty }
    public var completeSources: Set<AgentSource> { availableSources.subtracting(partialSources) }

    public init(
        identity: YearTimeProjectionIdentity,
        days: [String: Int],
        availableSources: Set<AgentSource>,
        partialSources: Set<AgentSource> = [],
        missingSources: Set<AgentSource>,
        overlappedDayKeys: Set<String> = [],
        estimatedDayKeys: Set<String> = [],
        hasMergedOverlaps: Bool = false,
        hasEstimatedDuration: Bool = false,
        hasRemoteData: Bool = false,
        contributingRemoteDeviceCount: Int = 0
    ) {
        self.identity = identity
        self.days = days
        self.availableSources = availableSources
        self.partialSources = partialSources
        self.missingSources = missingSources
        self.overlappedDayKeys = overlappedDayKeys
        self.estimatedDayKeys = estimatedDayKeys
        self.hasMergedOverlaps = hasMergedOverlaps || !overlappedDayKeys.isEmpty
        self.hasEstimatedDuration = hasEstimatedDuration || !estimatedDayKeys.isEmpty
        self.hasRemoteData = hasRemoteData || contributingRemoteDeviceCount > 0
        self.contributingRemoteDeviceCount = max(0, contributingRemoteDeviceCount)
    }
}

/// Bounded per-source yearly active-time interval cache keyed by `(year, enabledSourcesMask, timeZoneId, yearDataRev, deviceScopeRev)`.
/// Warm source switching (`ALL → Codex → Claude`) within a cached year re-projects in memory with zero disk rescans.
public struct YearTimeIntervalCache: Equatable, Sendable {
    public let maxYears: Int
    public private(set) var entriesByYear: [Int: YearTimeCachedYear] = [:]

    public init(maxYears: Int = 6) {
        self.maxYears = max(1, maxYears)
    }

    public func entry(for key: YearTimeCacheKey) -> YearTimeCachedYear? {
        guard let hit = entriesByYear[key.year], hit.key == key else { return nil }
        return hit
    }

    public mutating func store(
        _ entry: YearTimeCachedYear,
        protectedYears: Set<Int> = []
    ) {
        entriesByYear[entry.key.year] = entry
        guard entriesByYear.count > maxYears else { return }
        var protected = protectedYears
        protected.insert(entry.key.year)
        let order = entriesByYear.keys.filter { $0 != entry.key.year }.sorted {
            let p0 = protected.contains($0), p1 = protected.contains($1)
            return p0 != p1 ? !p0 : $0 < $1
        }
        for k in order.prefix(entriesByYear.count - maxYears) {
            entriesByYear.removeValue(forKey: k)
        }
    }

    /// Coverage-aware local day hot-patch for `(year, source)`:
    /// - Complete scans covering `[coveredStartDayKey, coveredEndDayKey]` AUTHORITATIVELY REPLACE all days inside the
    ///   covered range (shrinking, shifting, or deleting removed days when archive is OFF; keeping days outside the range).
    /// - Partial scans only update observed days and downgrade `.available -> .partial`.
    /// - If the cached entry currently marks `source` as `.failed` or `.partial` and the scan does NOT cover the full year
    ///   completely, returns `nil` so the caller evicts and triggers a full-year recovery scan (M2).
    @discardableResult
    public mutating func hotPatchLocalDaysInRange(
        year: Int,
        expectedPreviousKey: YearTimeCacheKey,
        newKey: YearTimeCacheKey,
        source: AgentSource,
        coveredStartDayKey: String,
        coveredEndDayKey: String,
        scanStatus: SourceScanStatus,
        authoritativeDaysInRange: [String: DayTimeUsage],
        authoritativeEstimatedDayKeysInRange: Set<String> = []
    ) -> YearTimeCachedYear? {
        guard let existing = entriesByYear[year],
              existing.key == expectedPreviousKey,
              AppDate.isValidDayKey(coveredStartDayKey),
              AppDate.isValidDayKey(coveredEndDayKey),
              coveredStartDayKey <= coveredEndDayKey else { return nil }

        let yearStart = String(format: "%04d-01-01", year)
        let yearEnd = String(format: "%04d-12-31", year)
        let clampedStart = max(coveredStartDayKey, yearStart)
        let clampedEnd = min(coveredEndDayKey, yearEnd)
        guard clampedStart <= clampedEnd else { return nil }

        let coversFullYear = (clampedStart <= yearStart && clampedEnd >= yearEnd)
        let prevAvail = existing.sourceAvailability[source]

        // Failed or partial cached source CANNOT be silently promoted or patched without full-year proof -> force full rescan!
        if (prevAvail == .failed || prevAvail == .partial || prevAvail == nil) && !(coversFullYear && scanStatus == .complete) {
            return nil
        }
        if scanStatus == .failed {
            return nil
        }

        let prefix = String(format: "%04d-", year)
        var nextPerSource = existing.perSourceDays
        var nextAvail = existing.sourceAvailability
        var nextEstBySource = existing.perSourceEstimatedDayKeys
        var days = nextPerSource[source] ?? [:]
        var estDays = nextEstBySource[source] ?? []

        if scanStatus == .complete {
            // Authoritative replacement within [clampedStart, clampedEnd]: deletes vanished days & replaces shifted/shrunk intervals!
            for k in Array(days.keys) where k >= clampedStart && k <= clampedEnd {
                days.removeValue(forKey: k)
            }
            for k in Array(estDays) where k >= clampedStart && k <= clampedEnd {
                estDays.remove(k)
            }
            for (k, d) in authoritativeDaysInRange
            where k.hasPrefix(prefix) && k >= clampedStart && k <= clampedEnd && AppDate.isValidDayKey(k)
                && (d.totalSeconds > 0 || !d.intervals.isEmpty || !d.utcIntervals.isEmpty) {
                days[k] = d
            }
            for k in authoritativeEstimatedDayKeysInRange
            where k.hasPrefix(prefix) && k >= clampedStart && k <= clampedEnd && days[k] != nil {
                estDays.insert(k)
            }
            if coversFullYear {
                nextAvail[source] = .available
            }
        } else {
            // Partial scan: update observed days without deleting unread days, and honestly downgrade availability to `.partial` (P0-03).
            for (k, d) in authoritativeDaysInRange
            where k.hasPrefix(prefix) && k >= clampedStart && k <= clampedEnd && AppDate.isValidDayKey(k)
                && (d.totalSeconds > 0 || !d.intervals.isEmpty || !d.utcIntervals.isEmpty) {
                days[k] = d
            }
            for k in authoritativeEstimatedDayKeysInRange
            where k.hasPrefix(prefix) && k >= clampedStart && k <= clampedEnd && days[k] != nil {
                estDays.insert(k)
            }
            nextAvail[source] = .partial
        }

        nextPerSource[source] = days
        if estDays.isEmpty {
            nextEstBySource.removeValue(forKey: source)
        } else {
            nextEstBySource[source] = estDays
        }
        let updated = YearTimeCachedYear(
            key: newKey,
            perSourceDays: nextPerSource,
            sourceAvailability: nextAvail,
            remoteDaysBySource: existing.remoteDaysBySource,
            remoteDeviceIdsBySource: existing.remoteDeviceIdsBySource,
            perSourceEstimatedDayKeys: nextEstBySource,
            remoteEstimatedDayKeysBySource: existing.remoteEstimatedDayKeysBySource
        )
        entriesByYear[year] = updated
        return updated
    }

    /// Backwards-compatible day-key hot-patch helper for pure unit tests (updates explicit day keys in-place).
    @discardableResult
    public mutating func hotPatchLocalDays(
        year: Int,
        expectedPreviousKey: YearTimeCacheKey,
        newKey: YearTimeCacheKey,
        updatedLocalDaysBySource: [AgentSource: [String: DayTimeUsage]],
        sourceStatusBySource: [AgentSource: YearTimeSourceAvailability] = [:]
    ) -> YearTimeCachedYear? {
        guard let existing = entriesByYear[year], existing.key == expectedPreviousKey else { return nil }
        let prefix = String(format: "%04d-", year)
        var nextPerSource = existing.perSourceDays
        var nextAvail = existing.sourceAvailability
        for (src, incoming) in updatedLocalDaysBySource {
            if existing.sourceAvailability[src] == .failed || existing.sourceAvailability[src] == .partial {
                return nil
            }
            var days = nextPerSource[src] ?? [:]
            for (k, d) in incoming where k.hasPrefix(prefix) && AppDate.isValidDayKey(k) {
                if d.totalSeconds > 0 || !d.intervals.isEmpty {
                    days[k] = d
                } else {
                    days.removeValue(forKey: k)
                }
            }
            nextPerSource[src] = days
            if let status = sourceStatusBySource[src] {
                if existing.sourceAvailability[src] == .available && status == .partial {
                    nextAvail[src] = .partial
                } else if existing.sourceAvailability[src] == nil {
                    nextAvail[src] = status
                }
            }
        }
        let updated = YearTimeCachedYear(
            key: newKey,
            perSourceDays: nextPerSource,
            sourceAvailability: nextAvail,
            remoteDaysBySource: existing.remoteDaysBySource,
            remoteDeviceIdsBySource: existing.remoteDeviceIdsBySource,
            perSourceEstimatedDayKeys: existing.perSourceEstimatedDayKeys,
            remoteEstimatedDayKeysBySource: existing.remoteEstimatedDayKeysBySource
        )
        entriesByYear[year] = updated
        return updated
    }

    public mutating func removeYear(_ year: Int) {
        entriesByYear.removeValue(forKey: year)
    }

    /// Immediately purges any cached year whose `enabledSourcesMask` or stored source maps do not match `enabledSources`.
    public mutating func purgeDisabledSources(enabledSources: Set<AgentSource>) {
        var normalized = enabledSources
        normalized.insert(.antigravity)
        let mask = AgentSource.allCases.filter(normalized.contains).reduce(0) { $0 | $1.maskBit }
        entriesByYear = entriesByYear.filter { _, entry in
            entry.key.enabledSourcesMask == mask
                && Set(entry.perSourceDays.keys).isSubset(of: normalized)
                && Set(entry.remoteDaysBySource.keys).isSubset(of: normalized)
                && Set(entry.remoteDeviceIdsBySource.keys).isSubset(of: normalized)
                && Set(entry.sourceAvailability.keys).isSubset(of: normalized)
                && Set(entry.perSourceEstimatedDayKeys.keys).isSubset(of: normalized)
                && Set(entry.remoteEstimatedDayKeysBySource.keys).isSubset(of: normalized)
        }
    }

    public mutating func removeAll() {
        entriesByYear.removeAll()
    }

    /// Pure in-memory projection from cached per-source intervals for any requested `effectiveSources` subset
    /// (`foreground`, `wallpaper`, or `specimen`).
    public static func project(
        entry: YearTimeCachedYear,
        effectiveSources: Set<AgentSource>,
        consumer: YearTimeConsumer
    ) -> YearTimeProjection {
        let ordered = AgentSource.allCases.filter(effectiveSources.contains)
        let effMask = ordered.reduce(0) { $0 | $1.maskBit }
        let identity = YearTimeProjectionIdentity(
            year: entry.key.year,
            effectiveSourcesMask: effMask,
            timeZoneId: entry.key.timeZoneId,
            yearDataRev: entry.key.yearDataRev,
            deviceScopeRev: entry.key.deviceScopeRev,
            consumer: consumer
        )
        let yearPrefix = String(format: "%04d-", entry.key.year)
        var available: Set<AgentSource> = []
        var partial: Set<AgentSource> = []
        var missing: Set<AgentSource> = []
        var contributions: [[String: DayTimeUsage]] = []
        var explicitEstimatedKeys = Set<String>()
        var hasRemote = false
        var uniqueRemoteIds = Set<String>()

        for src in ordered {
            switch entry.sourceAvailability[src] {
            case .available?:
                available.insert(src)
            case .partial?:
                available.insert(src)
                partial.insert(src)
            case .failed?, nil:
                missing.insert(src)
            }
            if let localDays = entry.perSourceDays[src], !localDays.isEmpty {
                contributions.append(localDays)
            }
            if let localEst = entry.perSourceEstimatedDayKeys[src] {
                for dk in localEst where dk.hasPrefix(yearPrefix) {
                    explicitEstimatedKeys.insert(dk)
                }
            }
            if let remotes = entry.remoteDaysBySource[src] {
                for r in remotes where !r.isEmpty {
                    hasRemote = true
                    contributions.append(r)
                }
            }
            if let remoteEst = entry.remoteEstimatedDayKeysBySource[src] {
                for dk in remoteEst where dk.hasPrefix(yearPrefix) {
                    explicitEstimatedKeys.insert(dk)
                }
            }
            if let ids = entry.remoteDeviceIdsBySource[src], !ids.isEmpty {
                hasRemote = true
                uniqueRemoteIds.formUnion(ids)
            }
        }

        let combined = ExternalParsersLogic.combineAttributedTimeDays(
            contributions,
            dayFilter: { $0.hasPrefix(yearPrefix) }
        )
        var secondsMap: [String: Int] = [:]
        secondsMap.reserveCapacity(combined.days.count)
        for (k, v) in combined.days where v.totalSeconds > 0 {
            secondsMap[k] = min(86_400, v.totalSeconds)
        }
        var mergedEstimated = combined.estimatedDayKeys
        for dk in explicitEstimatedKeys where secondsMap[dk] != nil {
            mergedEstimated.insert(dk)
        }

        let remoteCount = max(uniqueRemoteIds.count, hasRemote ? 1 : 0)
        return YearTimeProjection(
            identity: identity,
            days: secondsMap,
            availableSources: available,
            partialSources: partial,
            missingSources: missing,
            overlappedDayKeys: combined.overlappedDayKeys,
            estimatedDayKeys: mergedEstimated,
            hasMergedOverlaps: combined.hasMergedOverlaps,
            hasEstimatedDuration: !mergedEstimated.isEmpty,
            hasRemoteData: hasRemote,
            contributingRemoteDeviceCount: remoteCount
        )
    }
}

/// Generation-stamped foreground year-time load gate keyed by `YearTimeProjectionIdentity` & `YearTimeCacheKey`.
/// Preserved for pure unit tests and foreground compatibility alongside `YearTimeConsumerCoordinator`.
public struct YearTimeProjectionGate: Equatable, Sendable {
    public private(set) var activeIdentity: YearTimeProjectionIdentity? = nil
    public private(set) var activeCacheKey: YearTimeCacheKey? = nil
    public private(set) var generation: Int = 0

    public init() {}

    public mutating func beginLoad(
        identity: YearTimeProjectionIdentity,
        cacheKey: YearTimeCacheKey,
        force: Bool,
        hasCachedValue: Bool
    ) -> Int? {
        if !force && hasCachedValue {
            if activeIdentity != nil || activeCacheKey != nil {
                invalidateAll()
            }
            return nil
        }
        if !force, let curKey = activeCacheKey, curKey == cacheKey {
            activeIdentity = identity
            return nil
        }
        generation += 1
        activeIdentity = identity
        activeCacheKey = cacheKey
        return generation
    }

    public func isCurrent(generation gen: Int, cacheKey: YearTimeCacheKey, currentCacheKey: YearTimeCacheKey) -> Bool {
        gen == generation && cacheKey == currentCacheKey
    }

    public mutating func completeLoad(generation gen: Int) {
        if gen == generation {
            activeIdentity = nil
            activeCacheKey = nil
        }
    }

    public mutating func invalidateAll() {
        activeIdentity = nil
        activeCacheKey = nil
        generation += 1
    }
}

/// Pure multi-consumer year-time scan coordinator shared across Foreground, Wallpaper, and Specimen.
/// Guarantees:
/// 1. Identical `(year, enabledSourcesMask, timeZoneId, yearDataRev, deviceScopeRev)` requests coalesce into ONE in-flight scan.
/// 2. Foreground, Wallpaper, and Specimen maintain isolated consumer waits & generations (Specimen never mutates foreground navigation).
/// 3. Centralized invalidation reissues coalesced fresh scans for every waiting consumer whose key changed (zero infinite `.loading` stalls).
/// 4. Stale completions from an old `flightId` or `scanAuthEpoch` are rejected without terminating newer flights.
public struct YearTimeConsumerCoordinator: Equatable, Sendable {
    public struct InFlightScan: Equatable, Sendable {
        public let flightId: UInt64
        public let scanAuthEpoch: UInt64
        public let key: YearTimeCacheKey
        public var consumers: Set<YearTimeConsumer>

        public init(flightId: UInt64, scanAuthEpoch: UInt64, key: YearTimeCacheKey, consumers: Set<YearTimeConsumer>) {
            self.flightId = flightId
            self.scanAuthEpoch = scanAuthEpoch
            self.key = key
            self.consumers = consumers
        }
    }

    public struct ConsumerWait: Equatable, Sendable {
        public let consumer: YearTimeConsumer
        public let year: Int
        public let key: YearTimeCacheKey
        public let generation: UInt64
        public let flightId: UInt64

        public init(consumer: YearTimeConsumer, year: Int, key: YearTimeCacheKey, generation: UInt64, flightId: UInt64) {
            self.consumer = consumer
            self.year = year
            self.key = key
            self.generation = generation
            self.flightId = flightId
        }
    }

    public enum RequestDecision: Equatable, Sendable {
        case serveFromCache(cancelledFlightIds: [UInt64])
        case joinedInFlight(flightId: UInt64, generation: UInt64, cancelledFlightIds: [UInt64])
        case startFlight(flightId: UInt64, generation: UInt64, key: YearTimeCacheKey, cancelledFlightIds: [UInt64])
    }

    public struct FlightCompletionDecision: Equatable, Sendable {
        public let isAuthorizedForCommit: Bool
        public let deliverWaits: [ConsumerWait]
        public let staleFlight: Bool

        public init(isAuthorizedForCommit: Bool, deliverWaits: [ConsumerWait], staleFlight: Bool) {
            self.isAuthorizedForCommit = isAuthorizedForCommit
            self.deliverWaits = deliverWaits
            self.staleFlight = staleFlight
        }
    }

    public enum ReconcileAction: Equatable, Sendable {
        case serveFromCache(consumer: YearTimeConsumer, year: Int, key: YearTimeCacheKey, generation: UInt64)
        case startFlight(flightId: UInt64, key: YearTimeCacheKey, waits: [ConsumerWait])
        case cancelFlight(flightId: UInt64)
    }

    public private(set) var nextFlightId: UInt64 = 0
    public private(set) var nextConsumerGeneration: UInt64 = 0
    public private(set) var flightsById: [UInt64: InFlightScan] = [:]
    public private(set) var waitsByConsumer: [YearTimeConsumer: ConsumerWait] = [:]

    public init() {}

    public func isWaiting(_ consumer: YearTimeConsumer) -> Bool {
        waitsByConsumer[consumer] != nil
    }

    public func wait(for consumer: YearTimeConsumer) -> ConsumerWait? {
        waitsByConsumer[consumer]
    }

    @discardableResult
    public mutating func cancel(consumer: YearTimeConsumer) -> [UInt64] {
        guard let existing = waitsByConsumer.removeValue(forKey: consumer) else { return [] }
        return detach(consumer: consumer, fromFlight: existing.flightId)
    }

    public mutating func request(
        consumer: YearTimeConsumer,
        year: Int,
        key: YearTimeCacheKey,
        scanAuthEpoch: UInt64,
        force: Bool,
        hasUsableCache: Bool
    ) -> RequestDecision {
        if !force && hasUsableCache {
            let cancelled = cancel(consumer: consumer)
            return .serveFromCache(cancelledFlightIds: cancelled)
        }

        // If this consumer is ALREADY subscribed to an in-flight flight for the exact same (key, epoch) and not forcing:
        if !force,
           let curWait = waitsByConsumer[consumer],
           curWait.key == key,
           let flight = flightsById[curWait.flightId],
           flight.scanAuthEpoch == scanAuthEpoch,
           flight.key == key {
            return .joinedInFlight(flightId: curWait.flightId, generation: curWait.generation, cancelledFlightIds: [])
        }

        var cancelled = cancel(consumer: consumer)

        // Coalesce into an existing in-flight scan for the exact same (key, scanAuthEpoch) unless force == true.
        if !force,
           let matchingId = flightsById.values
            .filter({ $0.key == key && $0.scanAuthEpoch == scanAuthEpoch })
            .map(\.flightId)
            .min() {
            nextConsumerGeneration &+= 1
            let gen = nextConsumerGeneration
            flightsById[matchingId]?.consumers.insert(consumer)
            waitsByConsumer[consumer] = ConsumerWait(consumer: consumer, year: year, key: key, generation: gen, flightId: matchingId)
            return .joinedInFlight(flightId: matchingId, generation: gen, cancelledFlightIds: cancelled)
        }

        // If force == true, supersede any prior same-key flight whose subscribers will move if needed,
        // while keeping other consumers attached to their own waits (or migrating them if same key/epoch).
        nextFlightId &+= 1
        let fid = nextFlightId
        nextConsumerGeneration &+= 1
        let gen = nextConsumerGeneration
        var subscribers: Set<YearTimeConsumer> = [consumer]

        if force {
            // Migrate any other waiting consumers for the exact same (key, epoch) onto the fresh forced flight so we never run duplicates.
            for (otherConsumer, otherWait) in waitsByConsumer where otherWait.key == key {
                if let oldFlight = flightsById[otherWait.flightId], oldFlight.scanAuthEpoch == scanAuthEpoch {
                    cancelled.append(contentsOf: detach(consumer: otherConsumer, fromFlight: otherWait.flightId))
                    subscribers.insert(otherConsumer)
                    waitsByConsumer[otherConsumer] = ConsumerWait(
                        consumer: otherConsumer,
                        year: otherWait.year,
                        key: key,
                        generation: otherWait.generation,
                        flightId: fid
                    )
                }
            }
        }

        flightsById[fid] = InFlightScan(flightId: fid, scanAuthEpoch: scanAuthEpoch, key: key, consumers: subscribers)
        waitsByConsumer[consumer] = ConsumerWait(consumer: consumer, year: year, key: key, generation: gen, flightId: fid)
        return .startFlight(flightId: fid, generation: gen, key: key, cancelledFlightIds: cancelled)
    }

    public mutating func completeFlight(
        flightId: UInt64,
        key: YearTimeCacheKey,
        scanAuthEpoch: UInt64,
        currentAuthEpoch: UInt64,
        resolveCurrentKey: (Int) -> YearTimeCacheKey
    ) -> FlightCompletionDecision {
        guard let flight = flightsById.removeValue(forKey: flightId) else {
            return FlightCompletionDecision(isAuthorizedForCommit: false, deliverWaits: [], staleFlight: true)
        }
        guard flight.scanAuthEpoch == scanAuthEpoch,
              scanAuthEpoch == currentAuthEpoch,
              flight.key == key,
              resolveCurrentKey(key.year) == key else {
            // Stale completion: never terminate newer waits that already migrated onto a newer flight.
            return FlightCompletionDecision(isAuthorizedForCommit: false, deliverWaits: [], staleFlight: true)
        }

        var deliver: [ConsumerWait] = []
        for consumer in [YearTimeConsumer.foreground, .wallpaper, .specimen] where flight.consumers.contains(consumer) {
            if let wait = waitsByConsumer[consumer], wait.flightId == flightId {
                waitsByConsumer.removeValue(forKey: consumer)
                deliver.append(wait)
            }
        }
        return FlightCompletionDecision(isAuthorizedForCommit: true, deliverWaits: deliver, staleFlight: false)
    }

    /// Centralized invalidation across all waiting consumers (and optional extra consumers that must reload).
    /// Guarantees zero stalled `.loading` waits: every affected waiting consumer either serves immediately from
    /// updated cache or is coalesced onto ONE fresh flight per distinct new `YearTimeCacheKey`.
    public mutating func reconcileAfterInvalidation(
        affectedYears: Set<Int>?,
        scanAuthEpoch: UInt64,
        resolveCurrentKey: (Int) -> YearTimeCacheKey,
        canServeFromCache: (YearTimeConsumer, Int, YearTimeCacheKey) -> Bool,
        dropConsumerPredicate: (YearTimeConsumer, ConsumerWait) -> Bool = { _, _ in false },
        remapConsumerYear: (YearTimeConsumer, Int) -> Int = { _, year in year }
    ) -> [ReconcileAction] {
        var actions: [ReconcileAction] = []
        var cancelledFlightIds = Set<UInt64>()
        var toReissue: [(consumer: YearTimeConsumer, year: Int, key: YearTimeCacheKey, generation: UInt64)] = []

        let orderedConsumers: [YearTimeConsumer] = [.foreground, .wallpaper, .specimen]
        for consumer in orderedConsumers {
            guard let wait = waitsByConsumer[consumer] else { continue }
            let targetYear = remapConsumerYear(consumer, wait.year)
            let yearRemapped = (targetYear != wait.year)
            if !yearRemapped, let affectedYears, !affectedYears.contains(wait.year) { continue }
            let liveKey = resolveCurrentKey(targetYear)
            let flight = flightsById[wait.flightId]
            let isStillValid = (!yearRemapped && wait.key == liveKey && flight?.scanAuthEpoch == scanAuthEpoch && flight?.key == liveKey)
            if isStillValid { continue }

            // Old wait is stale: detach it from its old flight.
            waitsByConsumer.removeValue(forKey: consumer)
            for cid in detach(consumer: consumer, fromFlight: wait.flightId) {
                cancelledFlightIds.insert(cid)
            }

            if dropConsumerPredicate(consumer, wait) {
                continue
            }

            if canServeFromCache(consumer, targetYear, liveKey) {
                actions.append(.serveFromCache(consumer: consumer, year: targetYear, key: liveKey, generation: wait.generation))
            } else {
                toReissue.append((consumer: consumer, year: targetYear, key: liveKey, generation: wait.generation))
            }
        }

        // Also cancel any orphaned flights whose epoch or key is obsolete and have no valid waits.
        for (fid, flight) in flightsById {
            let liveKey = resolveCurrentKey(flight.key.year)
            if flight.scanAuthEpoch != scanAuthEpoch || flight.key != liveKey || flight.consumers.isEmpty {
                flightsById.removeValue(forKey: fid)
                cancelledFlightIds.insert(fid)
            }
        }

        for cid in cancelledFlightIds.sorted() {
            actions.append(.cancelFlight(flightId: cid))
        }

        // Coalesce all consumers needing reissue by their new `YearTimeCacheKey`.
        var groupedByKey: [YearTimeCacheKey: [(consumer: YearTimeConsumer, year: Int, generation: UInt64)]] = [:]
        var keyOrder: [YearTimeCacheKey] = []
        for item in toReissue {
            if groupedByKey[item.key] == nil { keyOrder.append(item.key) }
            groupedByKey[item.key, default: []].append((item.consumer, item.year, item.generation))
        }

        for key in keyOrder {
            guard let members = groupedByKey[key], !members.isEmpty else { continue }
            if let existingId = flightsById.values
                .filter({ $0.key == key && $0.scanAuthEpoch == scanAuthEpoch })
                .map(\.flightId)
                .min() {
                for m in members {
                    flightsById[existingId]?.consumers.insert(m.consumer)
                    waitsByConsumer[m.consumer] = ConsumerWait(
                        consumer: m.consumer,
                        year: m.year,
                        key: key,
                        generation: m.generation,
                        flightId: existingId
                    )
                }
            } else {
                nextFlightId &+= 1
                let fid = nextFlightId
                var newWaits: [ConsumerWait] = []
                var subscriberSet = Set<YearTimeConsumer>()
                for m in members {
                    subscriberSet.insert(m.consumer)
                    let w = ConsumerWait(
                        consumer: m.consumer,
                        year: m.year,
                        key: key,
                        generation: m.generation,
                        flightId: fid
                    )
                    waitsByConsumer[m.consumer] = w
                    newWaits.append(w)
                }
                flightsById[fid] = InFlightScan(flightId: fid, scanAuthEpoch: scanAuthEpoch, key: key, consumers: subscriberSet)
                actions.append(.startFlight(flightId: fid, key: key, waits: newWaits))
            }
        }

        return actions
    }

    private mutating func detach(consumer: YearTimeConsumer, fromFlight flightId: UInt64) -> [UInt64] {
        guard var flight = flightsById[flightId] else { return [] }
        flight.consumers.remove(consumer)
        if flight.consumers.isEmpty {
            flightsById.removeValue(forKey: flightId)
            return [flightId]
        } else {
            flightsById[flightId] = flight
            return []
        }
    }
}

/// Complete render/apply identity verified on MainActor right before applying a rendered Blueprint Wallpaper PNG.
public struct WallpaperApplyIdentity: Hashable, Equatable, Sendable {
    public let year: Int
    public let enabledSourcesMask: Int
    public let timeZoneId: String
    public let deviceScopeRev: UInt64
    public let yearDataRev: UInt64
    public let localDayKey: String

    public init(
        year: Int,
        enabledSourcesMask: Int,
        timeZoneId: String,
        deviceScopeRev: UInt64,
        yearDataRev: UInt64,
        localDayKey: String
    ) {
        self.year = year
        self.enabledSourcesMask = enabledSourcesMask
        self.timeZoneId = timeZoneId
        self.deviceScopeRev = deviceScopeRev
        self.yearDataRev = yearDataRev
        self.localDayKey = localDayKey
    }
}

/// Pure Core Specimen export pinning state machine replacing ad-hoc parallel `isAwaitingData` / `pinnedSnapshot` flags.
/// Cancellation returns cleanly to `.idle` and NEVER transitions into `.pinned` or `.missing`.
public enum SpecimenExportState<Snapshot: Equatable & Sendable>: Equatable, Sendable {
    case idle
    case awaiting(request: SpecimenRequestKey, generation: UInt64)
    case pinned(request: SpecimenRequestKey, generation: UInt64, snapshot: Snapshot)

    public var isAwaiting: Bool {
        if case .awaiting = self { return true }
        return false
    }

    public var pinnedSnapshot: Snapshot? {
        if case .pinned(_, _, let snap) = self { return snap }
        return nil
    }

    public var activeRequest: SpecimenRequestKey? {
        switch self {
        case .idle: return nil
        case .awaiting(let req, _), .pinned(let req, _, _): return req
        }
    }

    public var activeGeneration: UInt64? {
        switch self {
        case .idle: return nil
        case .awaiting(_, let gen), .pinned(_, let gen, _): return gen
        }
    }
}

public struct SpecimenExportCoordinator<Snapshot: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var state: SpecimenExportState<Snapshot> = .idle
    public private(set) var generationCounter: UInt64 = 0

    public init(state: SpecimenExportState<Snapshot> = .idle, generationCounter: UInt64 = 0) {
        self.state = state
        self.generationCounter = generationCounter
    }

    @discardableResult
    public mutating func begin(request: SpecimenRequestKey) -> UInt64 {
        generationCounter &+= 1
        let gen = generationCounter
        state = .awaiting(request: request, generation: gen)
        return gen
    }

    /// Pins `snapshot` ONLY if currently `.awaiting` the exact matching `(request, generation)`.
    /// Once `.pinned`, subsequent callbacks cannot overwrite the pinned snapshot.
    @discardableResult
    public mutating func pinIfMatching(
        request: SpecimenRequestKey,
        generation: UInt64,
        snapshot: Snapshot
    ) -> Bool {
        guard case .awaiting(let activeReq, let activeGen) = state,
              activeGen == generation,
              activeReq == request else {
            return false
        }
        state = .pinned(request: activeReq, generation: activeGen, snapshot: snapshot)
        return true
    }

    /// Updates ONLY presentation appearance of an already-pinned snapshot without altering its pinned scope or data.
    @discardableResult
    public mutating func transformPinned(_ transform: (Snapshot) -> Snapshot) -> Bool {
        guard case .pinned(let req, let gen, let snap) = state else { return false }
        let next = transform(snap)
        if next != snap {
            state = .pinned(request: req, generation: gen, snapshot: next)
            return true
        }
        return false
    }

    /// Cancels any awaiting/pinned session cleanly back to `.idle` and bumps generation so late callbacks are dropped.
    public mutating func cancel() {
        generationCounter &+= 1
        state = .idle
    }
}
