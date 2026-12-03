import Combine
import Foundation

class UsageStore: ObservableObject {
    @Published var today: PeriodUsage?
    @Published var week: PeriodUsage?
    @Published var month: PeriodUsage?
    @Published var isLoading = true
    @Published var lastUpdate: Date?
    @Published var currentMonthLoadPhase: LoadPhase<CurrentMonthBundle> = .loading(cached: nil)
    @Published var historicalMonthLoadPhase: LoadPhase<HistoricalMonthBundle> = .idle
    @Published var yearLoadPhase: LoadPhase<[String: Int]> = .idle
    @Published var selectedTab: DisplayTab = .cost {
        didSet {
            guard selectedTab != oldValue else { return }
            syncActiveLoadingFlag()
            syncCostDrillDownScope()
            if selectedTab == .cost { refreshGitOutcomesIfNeeded() }
            if selectedTab == .subscription,
               QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: quotaState, cooldownUntil: SubscriptionQuotaService.shared.rateLimitCooldownUntil, now: Date()) {
                DispatchQueue.main.async { [weak self] in self?.refreshQuota(force: true) }
            }
        }
    }
    @Published var viewingYear: Int { didSet { syncViewingNavIfNeeded() } }
    @Published var viewingMonth: Int { didSet { syncViewingNavIfNeeded() } }
    @Published var currentMonthData: PeriodUsage?
    @Published var dailyBreakdown: [DailyUsage]?
    @Published var currentTimeData: TimeData?
    @Published var viewingTimeData: TimeData?
    @Published var timeTodaySeconds = 0
    @Published var timeRange: TimeRange = .week { didSet { if timeRange != oldValue { syncActiveLoadingFlag() } } }
    @Published var viewingTimeYear: Int
    @Published var selectedWeekMonday: Date?
    @Published var yearTimeDays: [String: Int]?

    @Published var language: AppLanguage
    @Published var archiveHistoryLocally = true
    @Published var displayMode: DisplayMode = .menubar
    @Published var selectedPeriodScope: UsagePeriodScope = .today {
        didSet {
            guard selectedPeriodScope != oldValue else { return }
            syncCostDrillDownScope()
            if selectedTab == .cost { refreshGitOutcomesIfNeeded() }
        }
    }
    @Published var menuBarMetric: MenuBarMetricPreference = .followTab
    @Published var globalHotkeyEnabled = true
    @Published var themePreset: TelemetryThemePreset = .monolith
    @Published var visualMode: TelemetryVisualMode = .instrument
    @Published var craftPreferences: CraftPreferences = .default
    @Published var isPanelVisible = false {
        didSet {
            panelVisibleBox.set(isPanelVisible ? 1 : 0)
            if isPanelVisible && !oldValue && selectedTab == .cost {
                refreshGitOutcomesIfNeeded(force: true)
            }
        }
    }
    @Published var costDrillDown = CostDrillDownState()
    @Published var workspaceGitOutcomes: [String: WorkspaceGitOutcome] = [:]

    let sessionStore = SessionStore()
    let updateService = UpdateService()

    @Published var quotaState: QuotaPhase<OAuthUsage> = .noAccount
    @Published var subscriptionQuota: OAuthUsage?
    @Published var hasOAuthToken = false { didSet { if !hasOAuthToken && selectedTab == .subscription { selectedTab = .cost } } }
    @Published var quotaError: QuotaError?
    @Published var quotaUpdatedAt: Date?
    @Published var quotaRetryAt: Date?
    @Published private(set) var quotaBurnProjector = QuotaBurnProjector()
    var onRefreshTriggered: ((Date) -> Void)?

    private static let maxYearCache = 6
    private var yearTimeCache: [Int: [String: Int]] = [:]
    private let usageScanner = NativeUsageScanner.shared, archive = UsageArchive()
    private lazy var gitOutcomeService = GitOutcomeService()
    private let drillDownGenBox = AtomicIntBox()
    private let gitOutcomeGenBox = AtomicIntBox()
    private let panelVisibleBox = AtomicIntBox()
    private var lastGitOutcomeRequestKey: String?
    private var lastGitOutcomeRangeKey: String?
    private var currentWeekStartKey: String?
    private let scannerQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.scanner", qos: .utility)

    private final class AtomicIntBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func set(_ v: Int) { lock.withLock { value = v } }
        @discardableResult
        func next() -> Int { lock.withLock { value &+= 1; return value } }
        func matches(_ expected: Int) -> Bool { lock.withLock { value == expected } }
    }
    private var historicalLoadGate = HistoricalMonthLoadGate(), refreshQueue = RefreshQueueState()
    private var monthNav: MonthNavigationState, yearLoadGate = YearLoadGate(), archiveSweepGate = ArchiveSweepGate()
    private var quotaFetchGen = QuotaFetchGenerationState(), wallpaperState = BlueprintWallpaperState()
    private var isSyncingMonthNav = false
    private var lastLiveQuotaEmail: String?
    private var topologyCancellable: AnyCancellable?
    private var lastScanFingerprint: String?, lastScanResults: ScanResults?

    private struct ScanResults {
        let today, week, month: PeriodUsage
        let daily: [DailyUsage]?
        let time: TimeData?
    }

    private lazy var cacheDir: String = {
        let dir = (AGYLocator.cacheDir(home: NSHomeDirectory()) as NSString).appendingPathComponent("snapshots")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }()

    private func calYear(_ d: Date = Date()) -> Int { AppDate.gregorian.component(.year, from: d) }
    private func ymKey(_ y: Int, _ m: Int) -> String { String(format: "%04d-%02d", y, m) }
    private func assign<T: Equatable>(_ kp: ReferenceWritableKeyPath<UsageStore, T>, _ v: T) { if self[keyPath: kp] != v { self[keyPath: kp] = v } }

    var isCurrentMonth: Bool { monthNav.isViewingCurrentMonth() }
    var canRestorePreviousWallpaper: Bool { wallpaperState.canRestorePrevious }
    var archivedDayCount: Int { archive.dayCount }
    var viewingMonthCompactLabel: String { String(format: "%04d.%02d", viewingYear, viewingMonth) }
    var resolvedWeekMonday: Date? { selectedWeekMonday ?? TimeLogic.defaultWeekMonday(year: viewingYear, month: viewingMonth, today: Date()) }

    var effectiveCurrentMonthPhase: LoadPhase<CurrentMonthBundle> {
        if case .idle = currentMonthLoadPhase, let t = today, let w = week, let m = month {
            return .loaded(CurrentMonthBundle(today: t, week: w, month: m, dailyBreakdown: dailyBreakdown, time: currentTimeData))
        }
        return currentMonthLoadPhase
    }

    var effectiveHistoricalMonthPhase: LoadPhase<HistoricalMonthBundle> {
        if case .idle = historicalMonthLoadPhase, let m = month { return .loaded(HistoricalMonthBundle(month: m, dailyBreakdown: dailyBreakdown, time: viewingTimeData)) }
        return historicalMonthLoadPhase
    }

    var effectiveYearPhase: LoadPhase<[String: Int]> {
        (yearLoadPhase == .idle || yearLoadPhase == .loading(cached: nil)) ? (yearTimeDays.map(LoadPhase.loaded) ?? yearLoadPhase) : yearLoadPhase
    }

    var effectiveQuotaPhase: QuotaPhase<OAuthUsage> {
        if (quotaState == .noAccount || quotaState == .loading), let sub = subscriptionQuota {
            let notice: QuotaRefreshNotice = quotaError.map { $0 == .rateLimited ? .rateLimited(retryAt: quotaRetryAt) : .staleError($0) } ?? .none
            return .ready(snapshot: sub, source: sub.isOfflineCached ? .offlineCache : .live, updatedAt: quotaUpdatedAt, notice: notice, isRefreshing: quotaState.isLoading)
        }
        return quotaState
    }

    var canDisplayMenuBarValue: Bool {
        MenuBarAnchorState.shouldPublishMenuBarValue(metric: menuBarMetric, tabRawValue: selectedTab.rawValue, hasTodayData: today != nil, hasCurrentMonthData: currentMonthData != nil, hasSubscriptionQuota: subscriptionQuota != nil)
    }

    var menuBarValue: String {
        let quotaText: (OAuthUsage) -> String = { q in
            let rem = max(0, 100 - q.five_hour.displayPercent)
            return q.five_hour.resets_at != nil ? "5h \(rem)%" : "\(rem)%"
        }
        let sessionsText = { [sessionStore] in sessionStore.anyWaiting ? "▲\(sessionStore.liveCount)" : (sessionStore.anyBusy ? "▸\(sessionStore.liveCount)" : "\(sessionStore.liveCount)") }
        switch menuBarMetric {
        case .followTab:
            switch selectedTab {
            case .cost:         return currentMonthData.map { formatCost($0.cost) } ?? "…"
            case .tokens:       return currentMonthData.map { formatTokensShort($0.totalTokens) } ?? "…"
            case .subscription: return subscriptionQuota.map(quotaText) ?? currentMonthData.map { formatCost($0.cost) } ?? "…"
            case .time:         return (currentMonthData != nil || currentTimeData != nil) ? TimeLogic.formatDurationShort(timeTodaySeconds) : "…"
            case .session:      return sessionsText()
            }
        case .todayCost:    return (today ?? currentMonthData).map { formatCost($0.cost) } ?? "…"
        case .quota5h:      return subscriptionQuota.map(quotaText) ?? "—"
        case .liveSessions: return sessionsText()
        case .costAndQuota:
            let c = (today ?? currentMonthData).map { formatCost($0.cost) }, q = subscriptionQuota.map { "\(max(0, 100 - $0.five_hour.displayPercent))%" }
            return (c != nil && q != nil) ? "\(c!) · \(q!)" : (c ?? q ?? "…")
        }
    }

    init() {
        let nav = MonthNavigationState(), ud = UserDefaults.standard
        monthNav = nav
        viewingYear = nav.viewingYear
        viewingMonth = nav.viewingMonth
        viewingTimeYear = nav.viewingYear
        func raw<T: RawRepresentable>(_ key: String) -> T? where T.RawValue == String { ud.string(forKey: key).flatMap(T.init(rawValue:)) }

        language = raw("appLanguage") ?? AppLanguage.fromSystem()
        if ud.object(forKey: "archiveHistoryLocally") != nil { archiveHistoryLocally = ud.bool(forKey: "archiveHistoryLocally") }
        if ud.object(forKey: "globalHotkeyEnabled") != nil { globalHotkeyEnabled = ud.bool(forKey: "globalHotkeyEnabled") }
        if let v: DisplayMode = raw("displayMode") { displayMode = v }
        if let v: MenuBarMetricPreference = raw("menuBarMetric") { menuBarMetric = v }
        if let v: TelemetryThemePreset = raw("themePreset") { themePreset = v }
        if let v: TelemetryVisualMode = raw("visualMode") { visualMode = v }
        costDrillDown = CostDrillDownState(scope: CostDrillDownScope(
            tabRawValue: String(selectedTab.rawValue),
            periodRawValue: selectedPeriodScope.rawValue,
            monthKey: String(format: "%04d-%02d", nav.viewingYear, nav.viewingMonth)
        ))
        if let d = ud.data(forKey: "craftPreferences"), let c = try? JSONDecoder().decode(CraftPreferences.self, from: d) { craftPreferences = c }
        wallpaperState = BlueprintWallpaperState(
            lastAppliedDateKey: craftPreferences.lastWallpaperDateKey,
            lastAppliedStyle: craftPreferences.lastWallpaperDateKey != nil ? craftPreferences.wallpaperStyle : nil,
            previousWallpaperPath: craftPreferences.previousWallpaperPath
        )
        applyQuotaEvent(.tokenPresenceChanged(SubscriptionQuotaService.shared.hasOAuthToken))
        updateService.languageProvider = { [weak self] in self?.language ?? .en }
        topologyCancellable = Publishers.CombineLatest3(
            sessionStore.$sessions,
            sessionStore.$titles,
            sessionStore.$liveTPS.map(\.activeSubagentCount).removeDuplicates()
        )
        .map { [weak self] sessions, titles, activeSubs -> ActiveTopologyDriver in
            let liveTopos = self?.sessionStore.replayMissions
                .filter(\.isLive)
                .map { (topology: $0.topology, trackCount: $0.trackCount) } ?? []
            return ActiveTopologyDriver.derive(
                from: sessions,
                titles: titles,
                activeSubagentCount: activeSubs,
                liveTopologies: liveTopos
            )
        }
        .removeDuplicates()
        .dropFirst()
        .sink { [weak self] _ in
            guard let self = self, self.selectedTab == .subscription else { return }
            self.objectWillChange.send()
        }
    }

    private func syncViewingNavIfNeeded() {
        guard !isSyncingMonthNav else { return }
        monthNav.setViewing(year: viewingYear, month: viewingMonth)
        syncActiveLoadingFlag()
        syncCostDrillDownScope()
        if selectedTab == .cost { refreshGitOutcomesIfNeeded() }
    }

    private func syncMonthNavToPublished() {
        isSyncingMonthNav = true
        viewingYear = monthNav.viewingYear
        viewingMonth = monthNav.viewingMonth
        isSyncingMonthNav = false
        selectedWeekMonday = nil
        historicalLoadGate.invalidate()
        syncCostDrillDownScope()
        if selectedTab == .cost { refreshGitOutcomesIfNeeded() }
    }

    // MARK: - Cost Drill-Down & Read-Only Git Outcome Telemetry

    private var currentDrillDownScope: CostDrillDownScope {
        CostDrillDownScope(
            tabRawValue: String(selectedTab.rawValue),
            periodRawValue: (isCurrentMonth ? selectedPeriodScope : .month).rawValue,
            monthKey: ymKey(viewingYear, viewingMonth)
        )
    }

    private func syncCostDrillDownScope() {
        var next = costDrillDown
        _ = CostDrillDownMachine.reduce(&next, event: .syncScope(currentDrillDownScope))
        drillDownGenBox.set(next.generation)
        if next != costDrillDown { costDrillDown = next }
    }

    func toggleDayDrillDown(day: Int, daily: DailyUsage?) {
        let maxDay = AppDate.daysInMonth(year: viewingYear, month: viewingMonth) ?? 31
        guard day >= 1 && day <= maxDay else { return }
        let dateStr = daily?.dateString ?? String(format: "%04d-%02d-%02d", viewingYear, viewingMonth, day)
        dispatchDrillDown(.toggle(.day(dateString: dateStr, day: day, expectedCostUSD: daily?.cost ?? 0)))
    }

    func toggleWorkspaceDrillDown(_ workspace: WorkspaceUsage) {
        dispatchDrillDown(.toggle(.workspace(name: workspace.name, expectedCostUSD: workspace.cost)))
    }

    func collapseDrillDown() {
        dispatchDrillDown(.collapse)
    }

    @discardableResult
    func dismissActiveDrillDownIfNeeded() -> Bool {
        guard (selectedTab == .cost || selectedTab == .tokens), costDrillDown.isExpanded else { return false }
        dispatchDrillDown(.collapse)
        return true
    }

    func openDrillDownReplay(sessionId: String) {
        let isPlayable = costDrillDown.phase.sessions.first(where: { $0.id == sessionId })?.isPlayable ?? false
        guard isPlayable, AGYLocator.isSafeConversationId(sessionId) else { return }
        dispatchDrillDown(.activateSession(id: sessionId, isPlayable: true))
    }

    private func dispatchDrillDown(_ event: CostDrillDownEvent) {
        var next = costDrillDown
        _ = CostDrillDownMachine.reduce(&next, event: .syncScope(currentDrillDownScope))
        let effects = CostDrillDownMachine.reduce(&next, event: event)
        drillDownGenBox.set(next.generation)
        if next != costDrillDown { costDrillDown = next }
        for effect in effects {
            switch effect {
            case .fetchSessions(let target, let gen):
                let filter: SessionDrillDownFilter
                switch target {
                case .day(let dateString, _, _):
                    filter = .day(dateString)
                case .workspace(let name, _):
                    let w = GitOutcomeLogic.queryWindow(
                        scope: isCurrentMonth ? selectedPeriodScope : .month,
                        isCurrentMonth: isCurrentMonth,
                        viewingYear: viewingYear,
                        viewingMonth: viewingMonth,
                        weekStart: currentWeekStartKey
                    )
                    filter = .workspace(name: name, startEpoch: w.startDate.timeIntervalSince1970, endEpoch: w.endDate.timeIntervalSince1970)
                }
                let genBox = drillDownGenBox
                let targetKey = target.identityKey
                sessionStore.queryTopSessions(filter: filter, limit: CostDrillDownMachine.maxSessions, isCurrent: { genBox.matches(gen) }) { [weak self] rows in
                    self?.dispatchDrillDown(.resultsLoaded(generation: gen, targetKey: targetKey, sessions: rows))
                }
            case .openReplay(let missionId):
                let alreadyListed = sessionStore.replayMissions.contains { $0.id == missionId }
                sessionStore.deckMode = .blackBox
                sessionStore.openBlackBox(preferredMissionId: missionId, force: !alreadyListed)
                selectedTab = .session
            }
        }
    }

    func refreshGitOutcomesIfNeeded(force: Bool = false) {
        guard selectedTab == .cost, isPanelVisible || force else { return }
        let now = Date()
        let activeScope: UsagePeriodScope = isCurrentMonth ? selectedPeriodScope : .month
        let usage: PeriodUsage?
        let daily: [DailyUsage]?
        if isCurrentMonth {
            let bundle = effectiveCurrentMonthPhase.value
            usage = bundle.map { activeScope == .today ? $0.today : (activeScope == .week ? $0.week : $0.month) }
            daily = bundle?.dailyBreakdown
        } else {
            let bundle = effectiveHistoricalMonthPhase.value
            usage = bundle?.month
            daily = bundle?.dailyBreakdown
        }
        guard let usage else {
            gitOutcomeGenBox.next()
            lastGitOutcomeRequestKey = nil
            lastGitOutcomeRangeKey = nil
            if !workspaceGitOutcomes.isEmpty { workspaceGitOutcomes = [:] }
            return
        }
        let todayEntry: DailyUsage? = (activeScope == .today) ? daily?.first(where: { $0.dateString == AppDate.dayKey(now) }) : nil
        let topWorkspaces = Array((!usage.workspaces.isEmpty ? usage.workspaces : (todayEntry?.workspaces ?? [])).prefix(GitOutcomeService.maxWorkspaces))
        guard !topWorkspaces.isEmpty else {
            gitOutcomeGenBox.next()
            lastGitOutcomeRequestKey = nil
            lastGitOutcomeRangeKey = nil
            if !workspaceGitOutcomes.isEmpty { workspaceGitOutcomes = [:] }
            return
        }
        let window = GitOutcomeLogic.queryWindow(
            scope: activeScope,
            isCurrentMonth: isCurrentMonth,
            viewingYear: viewingYear,
            viewingMonth: viewingMonth,
            weekStart: currentWeekStartKey,
            now: now
        )
        let wsKey = topWorkspaces.map(\.name).joined(separator: "\u{1F}")
        let reqKey = "\(window.rangeKey)|\(wsKey)"
        if !force && lastGitOutcomeRequestKey == reqKey && !workspaceGitOutcomes.isEmpty { return }
        if lastGitOutcomeRangeKey != window.rangeKey && !workspaceGitOutcomes.isEmpty {
            workspaceGitOutcomes = [:]
        }
        lastGitOutcomeRangeKey = window.rangeKey
        lastGitOutcomeRequestKey = reqKey
        let gen = gitOutcomeGenBox.next()
        let genBox = gitOutcomeGenBox
        gitOutcomeService.queryOutcomesAsync(workspaces: topWorkspaces, window: window, isCurrent: { genBox.matches(gen) }) { [weak self] outcomes in
            guard let self = self, genBox.matches(gen) else { return }
            if self.workspaceGitOutcomes != outcomes { self.workspaceGitOutcomes = outcomes }
        }
    }

    // MARK: - Updates, Quota & Preferences

    func startUpdateChecking() { updateService.start() }
    func stopUpdateChecking() { updateService.stop() }
    func handleSystemWakeForUpdates() { updateService.handleWake() }
    func checkForUpdatesManually() { updateService.checkForUpdatesManually() }
    func reconcileQuotaCooldown(now: Date = Date()) { applyQuotaEvent(.cooldownExpired(now: now)) }

    var activeTopologyDriver: ActiveTopologyDriver {
        let liveTopos = sessionStore.replayMissions
            .filter(\.isLive)
            .map { (topology: $0.topology, trackCount: $0.trackCount) }
        return ActiveTopologyDriver.derive(
            from: sessionStore.sessions,
            titles: sessionStore.titles,
            activeSubagentCount: sessionStore.liveTPS.activeSubagentCount,
            liveTopologies: liveTopos
        )
    }

    func quotaBurnProjection(for trackKey: String, now: Date = Date()) -> QuotaBurnProjection? {
        quotaBurnProjector.projection(for: trackKey, now: now)
    }

    func recordLiveQuotaBurnSamples(_ usage: OAuthUsage, at timestamp: Date = Date()) {
        guard !usage.isOfflineCached else { return }
        let email = usage.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prev = lastLiveQuotaEmail, let cur = email, !cur.isEmpty, prev != cur {
            quotaBurnProjector.reset()
        }
        if let cur = email, !cur.isEmpty { lastLiveQuotaEmail = cur }

        func nonEmpty(_ s: String?) -> Bool {
            !(s?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        func remainingPct(_ utilization: Double) -> Double {
            guard utilization.isFinite else { return 100.0 }
            return min(100.0, max(0.0, 100.0 - utilization))
        }

        let hasGemini5h = usage.five_hour.resets_at != nil || usage.five_hour.utilization > 0
            || nonEmpty(usage.five_hour.label) || usage.scopedModelLimits.isEmpty
        if hasGemini5h {
            quotaBurnProjector.record(
                trackKey: QuotaBurnProjector.gemini5hKey,
                remainingPercent: remainingPct(usage.five_hour.utilization),
                resetsAt: usage.fiveHourResetDate,
                at: timestamp
            )
        }

        let hasClaude5h = usage.seven_day.resets_at != nil || usage.seven_day.utilization > 0 || nonEmpty(usage.seven_day.label)
        if hasClaude5h {
            quotaBurnProjector.record(
                trackKey: QuotaBurnProjector.claude5hKey,
                remainingPercent: remainingPct(usage.seven_day.utilization),
                resetsAt: usage.sevenDayResetDate,
                at: timestamp
            )
        }

        for lim in usage.scopedModelLimits {
            guard let pct = lim.percent, pct.isFinite else { continue }
            let rawId = lim.scope?.model?.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let trackKey: String
            switch rawId {
            case "gemini_weekly":         trackKey = QuotaBurnProjector.geminiWeeklyKey
            case "claude_partner_weekly": trackKey = QuotaBurnProjector.claudeWeeklyKey
            default:                      trackKey = !rawId.isEmpty ? rawId : (lim.modelDisplayName ?? "")
            }
            guard !trackKey.isEmpty else { continue }
            quotaBurnProjector.record(
                trackKey: trackKey,
                remainingPercent: remainingPct(pct),
                resetsAt: lim.resetDate,
                at: timestamp
            )
        }

        if let sonnet = usage.seven_day_sonnet, sonnet.displayPercent > 0 || sonnet.resets_at != nil {
            quotaBurnProjector.record(
                trackKey: "claude_sonnet",
                remainingPercent: remainingPct(sonnet.utilization),
                resetsAt: usage.sevenDaySonnetResetDate,
                at: timestamp
            )
        }
    }

    private func applyQuotaEvent(_ event: QuotaStateEvent<OAuthUsage>) {
        let next = QuotaStateReducer.reduce(quotaState, event: event)
        if next == .noAccount {
            quotaFetchGen.invalidate()
            quotaBurnProjector.reset()
            lastLiveQuotaEmail = nil
        } else if case .fetched(let q, let src, let at, _) = event, src == .live, !q.isOfflineCached {
            recordLiveQuotaBurnSamples(q, at: at)
        }
        assign(\.quotaState, next)
        assign(\.hasOAuthToken, next.hasAccountSurface)
        assign(\.subscriptionQuota, next.snapshot)
        assign(\.quotaError, next.error)
        assign(\.quotaUpdatedAt, next.updatedAt)
        assign(\.quotaRetryAt, next.retryAt)
        syncActiveLoadingFlag()
    }

    private func syncActiveLoadingFlag() {
        let active: Bool
        switch selectedTab {
        case .subscription:                  active = quotaState.isLoading
        case .session:                       active = false
        case .time where timeRange == .year: active = yearLoadPhase.isLoading
        case .time, .cost, .tokens:          active = isCurrentMonth ? currentMonthLoadPhase.isLoading : historicalMonthLoadPhase.isLoading
        }
        assign(\.isLoading, active)
    }

    func refreshQuota(force: Bool = false) {
        let svc = SubscriptionQuotaService.shared
        guard force ? svc.probeTokenPresenceNow() : svc.hasOAuthToken else {
            quotaFetchGen.invalidate()
            applyQuotaEvent(.tokenPresenceChanged(false))
            return
        }
        applyQuotaEvent(.tokenPresenceChanged(true))
        let gen = quotaFetchGen.beginFetch()
        applyQuotaEvent(.beginFetch)
        svc.fetch(forceRefresh: force) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.quotaFetchGen.complete(gen) else { return }
                let now = Date()
                switch result {
                case .success(let q):
                    self.applyQuotaEvent(.fetched(q, source: q.isOfflineCached ? .offlineCache : .live, at: svc.lastSuccessAt ?? now, notice: .none))
                case .fallbackWithNotice(let q, let err, let retryAt):
                    self.applyQuotaEvent(.fetched(q, source: .offlineCache, at: svc.lastSuccessAt ?? now, notice: err == .rateLimited ? .rateLimited(retryAt: retryAt) : .staleError(err)))
                case .noToken:
                    self.quotaFetchGen.invalidate()
                    self.applyQuotaEvent(.tokenPresenceChanged(false))
                case .unauthorized:   self.applyQuotaEvent(.fetchFailed(.unauthorized, retryAt: nil, at: now))
                case .rateLimited:    self.applyQuotaEvent(.fetchFailed(.rateLimited, retryAt: svc.rateLimitCooldownUntil, at: now))
                case .networkFailure: self.applyQuotaEvent(.fetchFailed(.networkFailure, retryAt: nil, at: now))
                case .decodeFailure:  self.applyQuotaEvent(.fetchFailed(.decodeFailure, retryAt: nil, at: now))
                }
            }
        }
    }

    private func setRaw<T: RawRepresentable & Equatable>(_ kp: ReferenceWritableKeyPath<UsageStore, T>, _ v: T, key: String, force: Bool = false) where T.RawValue == String {
        guard force || self[keyPath: kp] != v else { return }
        self[keyPath: kp] = v
        UserDefaults.standard.set(v.rawValue, forKey: key)
    }

    func setLanguage(_ lang: AppLanguage) { setRaw(\.language, lang, key: "appLanguage", force: true) }
    func setDisplayMode(_ mode: DisplayMode) { setRaw(\.displayMode, mode, key: "displayMode") }
    func setMenuBarMetric(_ metric: MenuBarMetricPreference) { setRaw(\.menuBarMetric, metric, key: "menuBarMetric") }
    func setThemePreset(_ preset: TelemetryThemePreset) { setRaw(\.themePreset, preset, key: "themePreset") }
    func cycleThemePreset() { setThemePreset(themePreset.next) }
    func setVisualMode(_ mode: TelemetryVisualMode) { setRaw(\.visualMode, mode, key: "visualMode") }
    func toggleVisualMode() { setVisualMode(visualMode.toggled) }

    func setGlobalHotkeyEnabled(_ enabled: Bool) {
        guard globalHotkeyEnabled != enabled else { return }
        globalHotkeyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "globalHotkeyEnabled")
    }

    // MARK: - Craft Preferences & Daily Blueprint Wallpaper

    private func persistCraft() { if let d = try? JSONEncoder().encode(craftPreferences) { UserDefaults.standard.set(d, forKey: "craftPreferences") } }

    private func setCraft<T: Equatable>(_ kp: WritableKeyPath<CraftPreferences, T>, _ v: T) -> Bool {
        guard craftPreferences[keyPath: kp] != v else { return false }
        craftPreferences[keyPath: kp] = v
        persistCraft()
        return true
    }

    func setHapticsEnabled(_ enabled: Bool) { _ = setCraft(\.hapticsEnabled, enabled) }

    func setAcousticChimesEnabled(_ enabled: Bool) {
        if setCraft(\.acousticChimesEnabled, enabled), !enabled { Task { @MainActor in CraftEngine.shared.teardownAudioEngine() } }
    }

    private func fireWallpaper(_ build: (String, BlueprintWallpaperStyle, Bool, Double) -> BlueprintWallpaperEvent) {
        let now = Date()
        dispatchWallpaperEvent(build(AppDate.dayKey(now), craftPreferences.wallpaperStyle, yearTimeCache[calYear(now)] != nil, now.timeIntervalSince1970))
    }

    func setDailyWallpaperEnabled(_ enabled: Bool) {
        guard setCraft(\.dailyWallpaperEnabled, enabled) else { return }
        fireWallpaper { enabled ? .dailyCheck(enabled: true, todayKey: $0, style: $1, hasYearCache: $2, now: $3) : .styleChanged(enabled: false, todayKey: $0, style: $1, hasYearCache: $2, now: $3) }
    }

    func setWallpaperStyle(_ style: BlueprintWallpaperStyle) {
        guard setCraft(\.wallpaperStyle, style) else { return }
        let on = craftPreferences.dailyWallpaperEnabled
        fireWallpaper { .styleChanged(enabled: on, todayKey: $0, style: $1, hasYearCache: $2, now: $3) }
    }

    func applyBlueprintWallpaperNow() { fireWallpaper { .manualApply(todayKey: $0, style: $1, hasYearCache: $2, now: $3) } }
    func restorePreviousWallpaper() { dispatchWallpaperEvent(.restoreRequested) }
    func checkDailyWallpaperIfNeeded() {
        let on = craftPreferences.dailyWallpaperEnabled
        fireWallpaper { .dailyCheck(enabled: on, todayKey: $0, style: $1, hasYearCache: $2, now: $3) }
    }

    func handleCalendarDayChanged(now: Date = Date()) {
        let curYear = calYear(now)
        yearTimeCache.removeValue(forKey: curYear)
        yearLoadGate.invalidateAll()
        if selectedTab == .time && timeRange == .year && viewingTimeYear == curYear { loadYearTime(curYear, force: true) }
        refresh()
    }

    private func mergedBlueprintYearDays(year: Int) -> [String: Int] {
        var merged = yearTimeCache[year] ?? (viewingTimeYear == year ? yearTimeDays : nil) ?? (archiveHistoryLocally ? archive.yearSeconds(year: year) : [:])
        let prefix = String(format: "%04d-", year)
        for (k, day) in currentTimeData?.days ?? [:] where k.hasPrefix(prefix) && day.totalSeconds > 0 { merged[k] = max(merged[k] ?? 0, day.totalSeconds) }
        return merged
    }

    private func dispatchWallpaperEvent(_ event: BlueprintWallpaperEvent) {
        for effect in BlueprintWallpaperMachine.reduce(&wallpaperState, event: event) {
            switch effect {
            case .fetchYearDataSilently(let gen):
                let y = calYear()
                fetchYearTimeOffMain(year: y) { [weak self] res in
                    guard let self = self else { return }
                    let now = Date()
                    if let days = res.days {
                        self.storeYearTimeCache(days, for: y)
                        if self.viewingTimeYear == y && self.yearTimeDays == nil && !self.yearLoadPhase.isLoading { self.applyLoadedYearDays(days) }
                        self.dispatchWallpaperEvent(.yearDataReady(todayKey: AppDate.dayKey(now), generation: gen))
                    } else { self.dispatchWallpaperEvent(.yearDataFailed(generation: gen, now: now.timeIntervalSince1970)) }
                }
            case .renderAndApply(let gen, let style, let dateKey):
                let y = calYear(), days = mergedBlueprintYearDays(year: y)
                let prev = WallpaperGenerator.capturePreviousWallpaperPathIfNeeded(existingSavedPath: wallpaperState.previousWallpaperPath)
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let url = WallpaperGenerator.renderBlueprintPNG(days: days, year: y, style: style, dateKey: dateKey)
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, case .applying(_, _, _, let activeGen) = self.wallpaperState.phase, activeGen == gen else { return }
                        let ok = url.map { WallpaperGenerator.applyDesktopImage(at: $0) } ?? false
                        self.dispatchWallpaperEvent(.applyCompleted(generation: gen, succeeded: ok, dateKey: dateKey, style: style, capturedPreviousPath: prev, now: Date().timeIntervalSince1970))
                    }
                }
            case .restoreDesktop(let path):
                let exists = WallpaperGenerator.fileExists(atPath: path), ok = exists && WallpaperGenerator.applyDesktopImage(at: URL(fileURLWithPath: path))
                if ok { craftPreferences.dailyWallpaperEnabled = false }
                dispatchWallpaperEvent(.restoreCompleted(succeeded: ok, fileMissing: !exists))
            case .persistPreferences:
                craftPreferences.lastWallpaperDateKey = wallpaperState.lastAppliedDateKey
                craftPreferences.previousWallpaperPath = wallpaperState.previousWallpaperPath
                persistCraft()
            }
        }
    }

    // MARK: - Sessions & Archive

    func startSessionMonitoring() { sessionStore.startMonitoring() }
    func stopSessionMonitoring() { sessionStore.stopMonitoring() }
    func setSessionMonitorActive(_ active: Bool) {
        assign(\.isPanelVisible, active)
        sessionStore.setActive(active)
    }

    func trimIdleMemory() {
        sessionStore.trimIdleMemory()
        scannerQueue.async { [weak self] in
            self?.usageScanner.trimIdleMemory()
        }
    }

    private func invalidateYearCache() {
        yearTimeCache.removeAll()
        yearLoadGate.invalidateAll()
    }

    private func applyLoadedYearDays(_ days: [String: Int]) {
        yearTimeDays = days
        yearLoadPhase = .loaded(days)
        syncActiveLoadingFlag()
    }

    private func resetYearAndArchive() {
        archiveSweepGate.reset()
        invalidateYearCache()
        yearTimeDays = nil
        yearLoadPhase = .idle
        syncActiveLoadingFlag()
    }

    private func republishAfterArchiveChange() {
        if !isCurrentMonth { loadHistoricalMonth(force: false) }
        if selectedTab == .time && timeRange == .year { loadYearTime(viewingTimeYear, force: true) }
    }

    func setArchiveHistoryLocally(_ on: Bool) {
        guard archiveHistoryLocally != on else { return }
        archiveHistoryLocally = on
        UserDefaults.standard.set(on, forKey: "archiveHistoryLocally")
        if on {
            invalidateYearCache()
            archiveSweepIfNeeded(force: true)
        } else { resetYearAndArchive() }
        republishAfterArchiveChange()
    }

    func clearArchive() {
        UserDefaults.standard.removeObject(forKey: "archiveSweptThrough")
        archive.clear()
        resetYearAndArchive()
        republishAfterArchiveChange()
    }

    private func archiveOverlayHistorical(month: PeriodUsage?, daily: [DailyUsage]?, time: TimeData?, yearMonth: String) -> (PeriodUsage?, [DailyUsage]?, TimeData?) {
        guard archiveHistoryLocally else { return (month, daily, time) }
        let (ad, at) = archive.overlay(mergingDaily: daily, time: time, yearMonth: yearMonth)
        let finalDaily = ad.isEmpty ? daily : ad, finalTime = at.isEmpty ? time : TimeData(gapMinutes: time?.gapMinutes ?? 10, days: at)
        return ((finalDaily?.isEmpty == false) ? UsageParser.mergeDailyUsages(finalDaily!) : month, finalDaily, finalTime)
    }

    func archiveSweepIfNeeded(force: Bool = false) {
        guard let gen = archiveSweepGate.beginSweep(force: force, enabled: archiveHistoryLocally) else { return }
        let now = Date(), todayKey = AppDate.dayKey(now)
        let startKey = (UserDefaults.standard.string(forKey: "archiveSweptThrough").flatMap { hwm in
            AppDate.gregorian.date(byAdding: .day, value: -2, to: now).map { min(hwm, AppDate.dayKey($0)) }
        }) ?? AppDate.gregorian.date(byAdding: .day, value: -200, to: now).map(AppDate.dayKey) ?? todayKey

        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let (daily, time, ok) = autoreleasepool { () -> ([DailyUsage]?, TimeData?, Bool) in
                let report = self.usageScanner.scanRange("\(startKey):\(todayKey)", now: now)
                let d = report.map { $0.dailyBreakdown.isEmpty ? nil : $0.dailyBreakdown } ?? nil
                return (d, report?.time, report != nil)
            }
            if !self.panelVisibleBox.matches(1) {
                self.usageScanner.trimIdleMemory()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.archiveSweepGate.finish(generation: gen, succeeded: ok),
                      self.archiveHistoryLocally, ok else { return }
                self.archive.merge(daily: daily, time: time)
                UserDefaults.standard.set(todayKey, forKey: "archiveSweptThrough")
            }
        }
    }

    // MARK: - Month Navigation, Historical & Current Month Refresh

    func navigateMonth(offset: Int) {
        guard monthNav.navigate(offset: offset) else { return }
        syncMonthNavToPublished()
        if isCurrentMonth { refresh() } else { loadHistoricalMonth(force: false) }
        syncActiveLoadingFlag()
    }

    private func setDisplayedMonthFields(today t: PeriodUsage?, week w: PeriodUsage?, month m: PeriodUsage?, daily: [DailyUsage]?, time: TimeData?) {
        today = t
        week = w
        month = m
        dailyBreakdown = daily
        viewingTimeData = time
    }

    private func applyHistoricalPhase(_ phase: LoadPhase<HistoricalMonthBundle>) {
        historicalMonthLoadPhase = phase
        setDisplayedMonthFields(today: nil, week: nil, month: phase.value?.month, daily: phase.value?.dailyBreakdown, time: phase.value?.time)
        syncActiveLoadingFlag()
        if selectedTab == .cost && isPanelVisible { refreshGitOutcomesIfNeeded() }
    }

    func loadHistoricalMonth(force: Bool = false) {
        let y = viewingYear, m = viewingMonth, ym = ymKey(y, m)
        if !force, let snap = loadCacheSnapshot(year: y, month: m), snap.dailyBreakdown != nil, snap.time != nil,
           SnapshotFreshnessPolicy.isCompleteHistoricalSnapshot(year: y, month: m, lastUpdated: snap.lastUpdated) {
            historicalLoadGate.invalidate()
            let (om, od, ot) = archiveOverlayHistorical(month: snap.data, daily: snap.dailyBreakdown, time: snap.time, yearMonth: ym)
            applyHistoricalPhase(UsageStateLogic.classifyHistoricalMonth(month: om, dailyBreakdown: od, time: ot, scriptSucceeded: true, cached: nil))
            return
        }
        guard let gen = historicalLoadGate.beginLoad(yearMonth: ym, force: force) else { return }
        if !force { viewingTimeData = nil }
        historicalMonthLoadPhase = force ? historicalMonthLoadPhase.transitioningToLoading() : .loading(cached: nil)
        syncActiveLoadingFlag()
        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let (data, daily, time) = self.fetchMonthData(AppDate.monthDateRange(year: y, month: m), yearMonth: ym)
            DispatchQueue.main.async {
                self.historicalLoadGate.completeLoad(generation: gen)
                guard self.historicalLoadGate.isCurrent(generation: gen, yearMonth: ym, currentYearMonth: self.ymKey(self.viewingYear, self.viewingMonth)) else { return }
                let cached = self.historicalMonthLoadPhase.value
                if let data = data {
                    self.saveCache(year: y, month: m, data: data, daily: daily, time: time)
                    let (om, od, ot) = self.archiveOverlayHistorical(month: data, daily: daily, time: time, yearMonth: ym)
                    self.applyHistoricalPhase(UsageStateLogic.classifyHistoricalMonth(month: om, dailyBreakdown: od, time: ot, scriptSucceeded: true, cached: cached))
                } else {
                    self.applyHistoricalPhase(UsageStateLogic.classifyHistoricalMonth(month: nil, dailyBreakdown: nil, time: nil, scriptSucceeded: false, cached: cached))
                }
            }
        }
    }

    func refresh(force: Bool = false) {
        onRefreshTriggered?(Date())
        if monthNav.syncClock() { syncMonthNavToPublished() }
        refreshQuota(force: force)
        if force {
            invalidateYearCache()
            if selectedTab == .time && timeRange == .year { loadYearTime(viewingTimeYear, force: true) }
        }
        if isCurrentMonth {
            if today == nil { loadCacheForCurrentMonth() }
            if currentMonthLoadPhase.value == nil || force {
                currentMonthLoadPhase = currentMonthLoadPhase.transitioningToLoading()
                syncActiveLoadingFlag()
            }
        } else if force || historicalMonthLoadPhase == .idle { loadHistoricalMonth(force: force) }
        let req = refreshQueue.request(force: force)
        if req.shouldStartNow { startCurrentMonthScanRefresh(force: req.effectiveForce) }
        archiveSweepIfNeeded(force: force)
    }

    private func applyCurrentMonthResults(_ res: ScanResults, fetchedYear: Int, fetchedMonth: Int, weekStart: String?, persist: Bool) {
        let applyNow = Date()
        guard SnapshotFreshnessPolicy.isFreshCurrentMonthFetch(fetchedYear: fetchedYear, fetchedMonth: fetchedMonth, now: applyNow) else {
            if monthNav.syncClock(now: applyNow) { syncMonthNavToPublished() }
            _ = refreshQueue.request(force: true)
            completeRefreshQueueAndCheckFollowUp()
            return
        }
        let phase = UsageStateLogic.classifyCurrentMonth(today: res.today, week: res.week, month: res.month, dailyBreakdown: res.daily, time: res.time, scriptSucceeded: true, cached: nil)
        currentMonthData = res.month
        currentTimeData = res.time
        currentMonthLoadPhase = refreshQueue.phaseForIntermediateResult(phase)
        if persist {
            if archiveHistoryLocally { archive.merge(daily: res.daily, time: res.time) }
            saveCache(year: fetchedYear, month: fetchedMonth, data: res.month, daily: res.daily, week: res.week, weekStart: weekStart, time: res.time)
        }
        recomputeTimeToday(now: applyNow)
        lastUpdate = applyNow
        if let ws = weekStart { currentWeekStartKey = ws }
        if isCurrentMonth {
            setDisplayedMonthFields(today: res.today, week: res.week, month: res.month, daily: res.daily, time: res.time)
            if selectedTab == .cost && isPanelVisible { refreshGitOutcomesIfNeeded(force: persist) }
        }
        completeRefreshQueueAndCheckFollowUp()
    }

    private func startCurrentMonthScanRefresh(force: Bool) {
        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date(), y = self.calYear(now), m = AppDate.gregorian.component(.month, from: now)
            let ym = self.ymKey(y, m), monday = AppDate.mondayOfWeek(containing: now)
            var fp = self.computeScanFingerprint(monthKey: ym, dayKey: AppDate.dayKey(now), weekCrossesMonth: monday.map { AppDate.monthKey($0) != ym } ?? false)
            if !force, let fp = fp, fp == self.lastScanFingerprint, let cached = self.lastScanResults {
                DispatchQueue.main.async { self.applyCurrentMonthResults(cached, fetchedYear: y, fetchedMonth: m, weekStart: nil, persist: false) }
                return
            }

            let (resOpt, weekStart): (ScanResults?, String?) = autoreleasepool {
                let (monthUsage, daily, monthTime) = self.fetchMonthData("month", yearMonth: ym, now: now)
                guard let validMonth = monthUsage else { return (nil, nil) }
                let t = AppDate.deriveToday(daily, now: now)
                var w = AppDate.deriveWeek(daily, now: now), crossTime: TimeData?
                let ws = monday.map(AppDate.dayKey)
                if let monday = monday, let sk = ws, AppDate.monthKey(monday) != ym {
                    if let crossReport = self.usageScanner.scanRange("\(sk):\(AppDate.dayKey(now))", now: now),
                       crossReport.period.cost >= w.cost {
                        w = crossReport.period
                        crossTime = crossReport.time
                    } else { fp = nil }
                }
                return (ScanResults(today: t, week: w, month: validMonth, daily: daily, time: UsageParser.mergeTimeData(base: monthTime, override: crossTime)), ws)
            }
            guard let res = resOpt else {
                self.lastScanFingerprint = nil
                self.lastScanResults = nil
                if !self.panelVisibleBox.matches(1) { self.usageScanner.trimIdleMemory() }
                DispatchQueue.main.async {
                    let c = self.currentMonthLoadPhase.value
                    let failed = UsageStateLogic.classifyCurrentMonth(today: c?.today, week: c?.week, month: nil, dailyBreakdown: c?.dailyBreakdown, time: c?.time, scriptSucceeded: false, cached: c)
                    self.currentMonthLoadPhase = self.refreshQueue.phaseForIntermediateResult(failed)
                    self.completeRefreshQueueAndCheckFollowUp()
                }
                return
            }
            self.lastScanFingerprint = fp
            self.lastScanResults = res
            if !self.panelVisibleBox.matches(1) { self.usageScanner.trimIdleMemory() }
            DispatchQueue.main.async { self.applyCurrentMonthResults(res, fetchedYear: y, fetchedMonth: m, weekStart: weekStart, persist: true) }
        }
    }

    private func completeRefreshQueueAndCheckFollowUp() {
        switch refreshQueue.completeAction() {
        case .runFollowUp(let force):
            currentMonthLoadPhase = currentMonthLoadPhase.transitioningToLoading()
            syncActiveLoadingFlag()
            startCurrentMonthScanRefresh(force: force)
        case .idle:
            syncActiveLoadingFlag()
            checkDailyWallpaperIfNeeded()
        }
    }

    // MARK: - Snapshot Cache, Year & Week Time

    private func cachePath(year: Int, month: Int) -> String { (cacheDir as NSString).appendingPathComponent("\(ymKey(year, month)).json") }

    private func saveCache(year: Int, month: Int, data: PeriodUsage, daily: [DailyUsage]? = nil, week: PeriodUsage? = nil, weekStart: String? = nil, time: TimeData? = nil) {
        var snap = MonthlySnapshot(year: year, month: month, data: data, lastUpdated: Date())
        snap.dailyBreakdown = daily
        snap.week = week
        snap.weekStart = weekStart
        snap.time = time
        let path = cachePath(year: year, month: month)
        scannerQueue.async { if let raw = UsageParser.encodeSnapshot(snap) { try? raw.write(to: URL(fileURLWithPath: path), options: .atomic) } }
    }

    private func loadCacheSnapshot(year: Int, month: Int) -> MonthlySnapshot? {
        (try? Data(contentsOf: URL(fileURLWithPath: cachePath(year: year, month: month)))).flatMap(UsageParser.decodeSnapshot)
    }

    func loadCacheForCurrentMonth() {
        let now = Date(), y = calYear(now), m = AppDate.gregorian.component(.month, from: now)
        guard let snap = loadCacheSnapshot(year: y, month: m) else {
            currentTimeData = nil
            setDisplayedMonthFields(today: nil, week: nil, month: nil, daily: nil, time: nil)
            currentMonthLoadPhase = .loading(cached: nil)
            recomputeTimeToday()
            syncActiveLoadingFlag()
            return
        }
        let daily = snap.dailyBreakdown, empty = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        let rToday = daily != nil ? AppDate.deriveToday(daily) : empty
        let rWeek: PeriodUsage = {
            guard daily != nil else { return empty }
            let d = AppDate.deriveWeek(daily)
            if let cw = snap.week, let cs = snap.weekStart, let mon = AppDate.mondayOfWeek(containing: now), cs == AppDate.dayKey(mon), cw.cost >= d.cost { return cw }
            return d
        }()
        currentMonthData = snap.data
        currentTimeData = snap.time
        setDisplayedMonthFields(today: rToday, week: rWeek, month: snap.data, daily: daily, time: snap.time)
        currentMonthLoadPhase = .loaded(CurrentMonthBundle(today: rToday, week: rWeek, month: snap.data, dailyBreakdown: daily, time: snap.time))
        recomputeTimeToday()
        lastUpdate = snap.lastUpdated
        if let ws = snap.weekStart { currentWeekStartKey = ws }
        syncActiveLoadingFlag()
        if selectedTab == .cost && isPanelVisible { refreshGitOutcomesIfNeeded() }
    }

    private func recomputeTimeToday(now: Date = Date()) { assign(\.timeTodaySeconds, currentTimeData?.days[AppDate.dayKey(now)]?.totalSeconds ?? 0) }

    private func storeYearTimeCache(_ days: [String: Int], for year: Int) {
        yearTimeCache[year] = days
        guard yearTimeCache.count > Self.maxYearCache else { return }
        let protected: Set<Int> = [calYear(), viewingTimeYear, year]
        let order = yearTimeCache.keys.filter { $0 != year }.sorted {
            let p0 = protected.contains($0), p1 = protected.contains($1)
            return p0 != p1 ? !p0 : $0 < $1
        }
        for k in order.prefix(yearTimeCache.count - Self.maxYearCache) { yearTimeCache.removeValue(forKey: k) }
    }

    private func fetchYearTimeOffMain(year: Int, completion: @escaping ((days: [String: Int]?, scanFailed: Bool)) -> Void) {
        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let parsed = self.usageScanner.scanYearTime(year: year)
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let parsed = parsed, parsed.year == year {
                    if self.archiveHistoryLocally {
                        self.archive.mergeYearSeconds(parsed.days)
                        let ov = self.archive.yearSeconds(year: year)
                        completion((ov.isEmpty ? parsed.days : ov, false))
                    } else { completion((parsed.days, false)) }
                } else {
                    let archived = self.archiveHistoryLocally ? self.archive.yearSeconds(year: year) : [:]
                    completion((archived.isEmpty ? nil : archived, parsed == nil))
                }
            }
        }
    }

    func loadYearTime(_ year: Int, force: Bool = false) {
        let clamped = SnapshotFreshnessPolicy.clampedYear(year)
        viewingTimeYear = clamped
        let cached = yearTimeCache[clamped]
        guard let gen = yearLoadGate.beginLoad(year: clamped, force: force, hasCachedValue: cached != nil) else {
            if let cached = cached { applyLoadedYearDays(cached) }
            return
        }
        if !force { yearTimeDays = nil }
        yearLoadPhase = .loading(cached: force ? cached : nil)
        syncActiveLoadingFlag()
        fetchYearTimeOffMain(year: clamped) { [weak self] res in
            guard let self = self else { return }
            self.yearLoadGate.completeLoad(generation: gen)
            guard gen == self.yearLoadGate.generation, self.viewingTimeYear == clamped else { return }
            if let days = res.days {
                self.storeYearTimeCache(days, for: clamped)
                self.applyLoadedYearDays(days)
            } else {
                self.yearLoadPhase = res.scanFailed ? .failed(.scriptFailed, cached: self.yearTimeCache[clamped]) : .loaded([:])
                self.yearTimeDays = self.yearLoadPhase.value
                self.syncActiveLoadingFlag()
            }
            let now = Date(), curYear = self.calYear(now)
            if clamped == curYear, let val = self.yearLoadPhase.value {
                if self.yearTimeCache[curYear] == nil { self.storeYearTimeCache(val, for: curYear) }
                if case .awaitingYearData = self.wallpaperState.phase { self.dispatchWallpaperEvent(.yearDataReady(todayKey: AppDate.dayKey(now))) }
                else { self.checkDailyWallpaperIfNeeded() }
            }
        }
    }

    func navigateTimeYear(offset: Int) {
        let target = SnapshotFreshnessPolicy.clampedYear(viewingTimeYear + offset)
        if target != viewingTimeYear { loadYearTime(target) }
    }

    func navigateTimeWeek(offset: Int) {
        let weeks = TimeLogic.weeksOfMonth(year: viewingYear, month: viewingMonth)
        guard !weeks.isEmpty else { return }
        let idx = resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) } ?? 0
        selectedWeekMonday = weeks[min(max(idx + offset, 0), weeks.count - 1)]
    }

    private func fetchMonthData(_ range: String, yearMonth: String, now: Date = Date()) -> (PeriodUsage?, [DailyUsage]?, TimeData?) {
        guard let report = usageScanner.scanRange(range, now: now) else { return (nil, nil, nil) }
        return (report.period, report.dailyBreakdown(forYearMonth: yearMonth), report.time)
    }

    private func computeScanFingerprint(monthKey: String, dayKey: String, weekCrossesMonth: Bool) -> String? {
        var hasher = Hasher(), count = 0, sawAnyRoot = false
        let home = NSHomeDirectory()
        func addStat(_ path: String, _ tag: UInt8) {
            guard let st = AppFS.stat(path), !st.isDir else { return }
            hasher.combine(tag)
            hasher.combine(path)
            hasher.combine(st.mtime.bitPattern)
            hasher.combine(st.size)
            count += 1
        }
        for brainRoot in AGYLocator.brainDirs(home: home) where AppFS.isDir(brainRoot) {
            sawAnyRoot = true
            guard let convIds = try? FileManager.default.contentsOfDirectory(atPath: brainRoot) else { return nil }
            let dbDir = ((brainRoot as NSString).deletingLastPathComponent as NSString).appendingPathComponent("conversations")
            hasher.combine(brainRoot)
            for id in convIds.sorted() where !id.hasPrefix(".") {
                hasher.combine(id)
                addStat(AGYLocator.transcriptPath(brainDir: brainRoot, conversationId: id), 1)
                let db = (dbDir as NSString).appendingPathComponent("\(id).db")
                addStat(db, 2)
                addStat(db + "-wal", 3)
            }
        }
        for (_, summaryDB) in AGYLocator.conversationSummariesDBPaths(home: home) {
            addStat(summaryDB, 4)
            addStat(summaryDB + "-wal", 5)
        }
        for surface in AGYSurface.allCases {
            let root = AGYLocator.surfaceRoot(home: home, surface: surface)
            let convSummaryDB = ((root as NSString).appendingPathComponent("conversations") as NSString)
                .appendingPathComponent("conversation_summaries.db")
            addStat(convSummaryDB, 6)
            addStat(convSummaryDB + "-wal", 7)
            let metaJSON = ((root as NSString).appendingPathComponent("cache") as NSString)
                .appendingPathComponent("conversation_metadata.json")
            addStat(metaJSON, 8)
        }
        let pricingPath = (AGYLocator.cacheDir(home: home) as NSString)
            .appendingPathComponent(NativeUsageScanner.pricingCacheFileName)
        addStat(pricingPath, 9)
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: .autoupdatingCurrent)
        return sawAnyRoot
            ? "\(hasher.finalize())|n=\(count)|\(monthKey)|\(dayKey)|w=\(weekCrossesMonth)|tz=\(tzStamp)|native-v\(NativeScannerLogic.version)"
            : nil
    }
}
