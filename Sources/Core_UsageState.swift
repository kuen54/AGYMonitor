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

public struct RefreshQueueState: Equatable, Sendable {
    public private(set) var isInFlight = false
    public private(set) var currentForce = false
    public private(set) var pendingFollowUp = false
    public private(set) var pendingForce = false
    public var hasPendingFollowUp: Bool { pendingFollowUp }
    public init() {}

    public mutating func request(force: Bool) -> (shouldStartNow: Bool, effectiveForce: Bool) {
        if !isInFlight {
            (isInFlight, currentForce, pendingFollowUp, pendingForce) = (true, force, false, false)
            return (true, force)
        }
        if force { (pendingFollowUp, pendingForce) = (true, true) }
        return (false, false)
    }
    public func phaseForIntermediateResult<Value: Equatable & Sendable>(_ resultPhase: LoadPhase<Value>) -> LoadPhase<Value> {
        pendingFollowUp ? resultPhase.transitioningToLoading() : resultPhase
    }
    public mutating func complete() -> (shouldRunFollowUp: Bool, followUpForce: Bool) {
        if pendingFollowUp {
            let nextForce = pendingForce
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
    public mutating func reset() { (isInFlight, currentForce, pendingFollowUp, pendingForce) = (false, false, false, false) }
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
