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
            if selectedTab == .subscription {
                let now = Date()
                let svc = SubscriptionQuotaService.shared
                let needsRefresh = dataSources.orderedEnabledSources.contains { src in
                    QuotaStateReducer.shouldAutoRefreshOnTabEntry(
                        phase: effectiveQuotaPhase(for: src),
                        cooldownUntil: svc.rateLimitCooldownUntil(for: src),
                        now: now
                    )
                }
                if needsRefresh {
                    DispatchQueue.main.async { [weak self] in self?.refreshQuota(force: true) }
                }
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
            guard isPanelVisible != oldValue else { return }
            panelOpenStaggerWorkItem?.cancel()
            panelOpenStaggerWorkItem = nil
            if isPanelVisible {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isPanelVisible else { return }
                    self.panelOpenStaggerWorkItem = nil
                    if self.selectedTab == .cost { self.refreshGitOutcomesIfNeeded(force: true) }
                    self.handlePanelOpenedForCloudSync()
                }
                panelOpenStaggerWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
            }
        }
    }
    @Published var costDrillDown = CostDrillDownState()
    @Published var workspaceGitOutcomes: [String: WorkspaceGitOutcome] = [:]
    @Published private(set) var dataSources: DataSourceSelectionState
    @Published private(set) var sourceHasLocalData: [AgentSource: Bool] = [.antigravity: true]
    @Published private(set) var syncState: CloudSyncState

    let sessionStore = SessionStore()
    let updateService = UpdateService()

    @Published private(set) var sourceQuotaStates: [AgentSource: QuotaPhase<OAuthUsage>] = [.antigravity: .noAccount]
    @Published var quotaState: QuotaPhase<OAuthUsage> = .noAccount
    @Published var subscriptionQuota: OAuthUsage?
    @Published var hasOAuthToken = false { didSet { if !hasPlanTabSurface && selectedTab == .subscription { selectedTab = .cost } } }
    @Published var quotaError: QuotaError?
    @Published var quotaUpdatedAt: Date?
    @Published var quotaRetryAt: Date?
    @Published private(set) var quotaBurnProjector = QuotaBurnProjector()
    var onRefreshTriggered: ((Date) -> Void)?

    private static let maxYearCache = 6
    private static let enabledExternalSourcesKey = "enabledExternalSources"
    private static let cloudSyncEnabledKey = "cloudSyncEnabled"
    private static let cloudSyncDestinationKindKey = "cloudSyncDestinationKind"
    private static let cloudSyncCustomFolderPathKey = "cloudSyncCustomFolderPath"
    private var yearTimeCache: [Int: [String: Int]] = [:]
    private let usageScanner = NativeUsageScanner.shared, archive = UsageArchive()
    private let cloudSyncService = CloudSyncService()
    private lazy var gitOutcomeService = GitOutcomeService()
    private let drillDownGenBox = AtomicIntBox()
    private let gitOutcomeGenBox = AtomicIntBox()
    private let panelVisibleBox = AtomicIntBox()
    private var lastGitOutcomeRequestKey: String?
    private var lastGitOutcomeRangeKey: String?
    private var currentWeekStartKey: String?
    private var panelOpenStaggerWorkItem: DispatchWorkItem?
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
    private var sourceQuotaFetchGens: [AgentSource: QuotaFetchGenerationState] = [
        .antigravity: QuotaFetchGenerationState(),
        .codex: QuotaFetchGenerationState(),
        .claudeCode: QuotaFetchGenerationState(),
    ]
    private var wallpaperState = BlueprintWallpaperState()
    private var isSyncingMonthNav = false
    private var lastLiveQuotaEmailBySource: [AgentSource: String] = [:]
    private var topologyCancellable: AnyCancellable?
    private var perSourceCurrentMonth: [AgentSource: ScanResults] = [:]
    private var historicalMonthCache: (yearMonth: String, bySource: [AgentSource: HistoricalSourceData])?
    private var lastScanFingerprint: String?, lastPerSourceResults: [AgentSource: ScanResults]?
    private var lastScannedHasLocalData: [AgentSource: Bool] = [.antigravity: true]

    private struct ScanResults {
        let today, week, month: PeriodUsage
        let daily: [DailyUsage]?
        let time: TimeData?
        let crossMonthDaily: [DailyUsage]?

        init(
            today: PeriodUsage,
            week: PeriodUsage,
            month: PeriodUsage,
            daily: [DailyUsage]?,
            time: TimeData?,
            crossMonthDaily: [DailyUsage]? = nil
        ) {
            self.today = today
            self.week = week
            self.month = month
            self.daily = daily
            self.time = time
            self.crossMonthDaily = crossMonthDaily
        }
    }

    private struct HistoricalSourceData {
        let month: PeriodUsage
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
    var archivedDayCount: Int { archive.dayCount(for: dataSources.enabledSources) }
    var viewingMonthCompactLabel: String { String(format: "%04d.%02d", viewingYear, viewingMonth) }
    var resolvedWeekMonday: Date? { selectedWeekMonday ?? TimeLogic.defaultWeekMonday(year: viewingYear, month: viewingMonth, today: Date()) }
    var hasPlanTabSurface: Bool { dataSources.hasMultipleSources || hasOAuthToken }

    var isCloudSyncEnabled: Bool { syncState.isEnabled }
    var syncDestination: CloudSyncDestination { syncState.destination }
    var syncedRemoteDevices: [SyncDeviceMeta] { syncState.remoteDevices }
    var localSyncDeviceName: String { syncState.localDeviceName ?? cloudSyncService.localDeviceName() }
    var pendingHardwareMigration: PendingHardwareMigration? { syncState.pendingMigration }

    private var syncExcludedDeviceIds: Set<String> {
        var ids = syncState.hiddenDeviceIds
        if let own = syncState.localDeviceId { ids.insert(own) }
        return ids
    }

    var isSelectedExternalSourceEmpty: Bool {
        guard dataSources.hasMultipleSources,
              let src = dataSources.usageFilter.agentSource,
              src != .antigravity else { return false }
        let usage: PeriodUsage?
        let daily: [DailyUsage]?
        if isCurrentMonth {
            let b = effectiveCurrentMonthPhase.value
            let sc = selectedPeriodScope
            usage = b.map { sc == .today ? $0.today : (sc == .week ? $0.week : $0.month) }
            daily = b?.dailyBreakdown
        } else {
            let b = effectiveHistoricalMonthPhase.value
            usage = b?.month
            daily = b?.dailyBreakdown
        }
        guard let usage else { return false }
        return usage.totalTokens == 0 && usage.cost == 0 && (daily?.isEmpty ?? true)
    }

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

    func effectiveQuotaPhase(for source: AgentSource) -> QuotaPhase<OAuthUsage> {
        if source == .antigravity { return effectiveQuotaPhase }
        return sourceQuotaStates[source] ?? .noAccount
    }

    var activePlanQuotaPhase: QuotaPhase<OAuthUsage> {
        effectiveQuotaPhase(for: dataSources.selectedPlanSource)
    }

    var activePlanRetryAt: Date? {
        if let retry = activePlanQuotaPhase.retryAt { return retry }
        return dataSources.orderedEnabledSources.compactMap { effectiveQuotaPhase(for: $0).retryAt }.min()
    }

    var activePlanUpdatedAt: Date? {
        activePlanQuotaPhase.updatedAt ?? (dataSources.selectedPlanSource == .antigravity ? quotaUpdatedAt : nil)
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
            case .subscription: return (activePlanQuotaPhase.snapshot ?? subscriptionQuota).map(quotaText) ?? currentMonthData.map { formatCost($0.cost) } ?? "…"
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
        let savedExternal = ud.stringArray(forKey: Self.enabledExternalSourcesKey) ?? []
        dataSources = DataSourceSelectionState(externalRawValues: savedExternal)
        let savedSyncEnabled = ud.bool(forKey: Self.cloudSyncEnabledKey)
        let savedSyncDest = CloudSyncDestination.fromPersisted(
            kind: ud.string(forKey: Self.cloudSyncDestinationKindKey),
            customFolderPath: ud.string(forKey: Self.cloudSyncCustomFolderPathKey)
        )
        syncState = CloudSyncState(isEnabled: savedSyncEnabled, destination: savedSyncDest)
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
        sessionStore.setEnabledSources(dataSources.enabledSources)
        for src in dataSources.orderedEnabledSources {
            applyQuotaEvent(.tokenPresenceChanged(SubscriptionQuotaService.shared.hasQuotaCredential(for: src)), for: src)
        }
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

    deinit {
        panelOpenStaggerWorkItem?.cancel()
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
        assign(\.viewingYear, monthNav.viewingYear)
        assign(\.viewingMonth, monthNav.viewingMonth)
        isSyncingMonthNav = false
        assign(\.selectedWeekMonday, nil)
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
                sessionStore.queryTopSessions(
                    filter: filter,
                    sources: dataSources.effectiveUsageSources,
                    limit: CostDrillDownMachine.maxSessions,
                    isCurrent: { genBox.matches(gen) }
                ) { [weak self] rows in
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

    // MARK: - Multi-Harness Data Sources (DataSourceSelectionMachine)

    func isSourceEnabled(_ source: AgentSource) -> Bool {
        dataSources.isEnabled(source)
    }

    func toggleDataSource(_ source: AgentSource) {
        dispatchDataSourceEvent(.toggleSource(source))
    }

    func setDataSource(_ source: AgentSource, enabled: Bool) {
        dispatchDataSourceEvent(.setSourceEnabled(source, enabled))
    }

    func selectUsageSourceFilter(_ filter: UsageSourceFilter) {
        dispatchDataSourceEvent(.selectUsageFilter(filter))
    }

    func selectPlanSource(_ source: AgentSource) {
        dispatchDataSourceEvent(.selectPlanSource(source))
    }

    func setPreviewMultiSource(
        state: DataSourceSelectionState,
        hasLocalData: [AgentSource: Bool]? = nil,
        quotas: [AgentSource: QuotaPhase<OAuthUsage>]? = nil
    ) {
        dataSources = state
        sessionStore.setEnabledSources(state.enabledSources)
        if let hasLocalData { sourceHasLocalData = hasLocalData }
        if let quotas { sourceQuotaStates = quotas }
    }

    private func dispatchDataSourceEvent(_ event: DataSourceSelectionEvent) {
        let prev = dataSources
        var next = dataSources
        let effects = DataSourceSelectionMachine.reduce(&next, event: event)
        if next != prev { dataSources = next }
        if !hasPlanTabSurface && selectedTab == .subscription { selectedTab = .cost }

        var reloadedSources = false
        for effect in effects {
            switch effect {
            case .persistExternalSources(let raws):
                UserDefaults.standard.set(raws, forKey: Self.enabledExternalSourcesKey)
            case .reloadSources(let enabled):
                reloadedSources = true
                sessionStore.setEnabledSources(enabled)
                reconcileDisabledSourceState(enabled: enabled)
                scannerQueue.async { [weak self] in
                    self?.lastScanFingerprint = nil
                    self?.lastPerSourceResults = nil
                }
                invalidateYearCache()
                historicalMonthCache = nil
                historicalLoadGate.invalidate()
                collapseDrillDown()
                if isCurrentMonth && !perSourceCurrentMonth.isEmpty {
                    projectCurrentMonthFromMemory()
                }
                refresh(force: true)
            }
        }

        if !reloadedSources && next.usageFilter != prev.usageFilter {
            collapseDrillDown()
            if isCurrentMonth {
                projectCurrentMonthFromMemory()
            } else {
                projectHistoricalMonthFromMemoryOrArchive(yearMonth: ymKey(viewingYear, viewingMonth))
            }
            if selectedTab == .cost && isPanelVisible {
                refreshGitOutcomesIfNeeded(force: true)
            }
        }

        if !reloadedSources && next.selectedPlanSource != prev.selectedPlanSource {
            syncActiveLoadingFlag()
            let targetSrc = next.selectedPlanSource
            let svc = SubscriptionQuotaService.shared
            if selectedTab == .subscription,
               QuotaStateReducer.shouldAutoRefreshOnTabEntry(
                   phase: effectiveQuotaPhase(for: targetSrc),
                   cooldownUntil: svc.rateLimitCooldownUntil(for: targetSrc),
                   now: Date()
               ) {
                refreshQuota(for: targetSrc, force: true)
            }
        }
    }

    private func reconcileDisabledSourceState(enabled: Set<AgentSource>) {
        for src in AgentSource.allCases where src != .antigravity && !enabled.contains(src) {
            sourceQuotaFetchGens[src, default: QuotaFetchGenerationState()].invalidate()
            if sourceQuotaStates[src] != nil { sourceQuotaStates.removeValue(forKey: src) }
            lastLiveQuotaEmailBySource.removeValue(forKey: src)
            clearBurnTracks(for: src)
            perSourceCurrentMonth.removeValue(forKey: src)
            if sourceHasLocalData[src] != nil { sourceHasLocalData.removeValue(forKey: src) }
        }
        for src in dataSources.orderedEnabledSources where src != .antigravity && sourceQuotaStates[src] == nil {
            applyQuotaEvent(.tokenPresenceChanged(SubscriptionQuotaService.shared.hasQuotaCredential(for: src)), for: src)
        }
    }

    private func clearBurnTracks(for source: AgentSource) {
        switch source {
        case .antigravity:
            for key in [QuotaBurnProjector.gemini5hKey, QuotaBurnProjector.claude5hKey,
                        QuotaBurnProjector.geminiWeeklyKey, QuotaBurnProjector.claudeWeeklyKey, "claude_sonnet"] {
                quotaBurnProjector.clear(trackKey: key)
            }
        case .codex:
            quotaBurnProjector.clear(trackKey: "codex_5h")
            quotaBurnProjector.clear(trackKey: "codex_weekly")
        case .claudeCode:
            quotaBurnProjector.clear(trackKey: "cc_5h")
            quotaBurnProjector.clear(trackKey: "cc_weekly")
            quotaBurnProjector.clear(trackKey: "cc_sonnet")
        }
    }

    // MARK: - Updates, Quota & Preferences

    func startUpdateChecking() { updateService.start() }
    func stopUpdateChecking() { updateService.stop() }
    func handleSystemWakeForUpdates() { updateService.handleWake() }
    func checkForUpdatesManually() { updateService.checkForUpdatesManually() }
    func reconcileQuotaCooldown(now: Date = Date()) {
        for src in dataSources.orderedEnabledSources {
            applyQuotaEvent(.cooldownExpired(now: now), for: src)
        }
    }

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

    func recordLiveQuotaBurnSamples(_ usage: OAuthUsage, for source: AgentSource = .antigravity, at timestamp: Date = Date()) {
        guard !usage.isOfflineCached else { return }
        let email = usage.accountEmail?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let prev = lastLiveQuotaEmailBySource[source], let cur = email, !cur.isEmpty, prev != cur {
            clearBurnTracks(for: source)
        }
        if let cur = email, !cur.isEmpty { lastLiveQuotaEmailBySource[source] = cur }

        func nonEmpty(_ s: String?) -> Bool {
            !(s?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        func remainingPct(_ utilization: Double) -> Double {
            guard utilization.isFinite else { return 100.0 }
            return min(100.0, max(0.0, 100.0 - utilization))
        }

        switch source {
        case .antigravity:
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

        case .codex:
            let has5h = usage.five_hour.resets_at != nil || usage.five_hour.utilization > 0 || nonEmpty(usage.five_hour.label)
            if has5h {
                quotaBurnProjector.record(
                    trackKey: "codex_5h",
                    remainingPercent: remainingPct(usage.five_hour.utilization),
                    resetsAt: usage.fiveHourResetDate,
                    at: timestamp
                )
            }
            var recordedWeekly = false
            for lim in usage.scopedModelLimits {
                guard let pct = lim.percent, pct.isFinite else { continue }
                let rawId = lim.scope?.model?.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if rawId == "codex_weekly" {
                    quotaBurnProjector.record(
                        trackKey: "codex_weekly",
                        remainingPercent: remainingPct(pct),
                        resetsAt: lim.resetDate,
                        at: timestamp
                    )
                    recordedWeekly = true
                } else if !rawId.isEmpty {
                    quotaBurnProjector.record(
                        trackKey: rawId,
                        remainingPercent: remainingPct(pct),
                        resetsAt: lim.resetDate,
                        at: timestamp
                    )
                }
            }
            if !recordedWeekly && (usage.seven_day.resets_at != nil || usage.seven_day.utilization > 0 || nonEmpty(usage.seven_day.label)) {
                quotaBurnProjector.record(
                    trackKey: "codex_weekly",
                    remainingPercent: remainingPct(usage.seven_day.utilization),
                    resetsAt: usage.sevenDayResetDate,
                    at: timestamp
                )
            }

        case .claudeCode:
            let has5h = usage.five_hour.resets_at != nil || usage.five_hour.utilization > 0 || nonEmpty(usage.five_hour.label)
            if has5h {
                quotaBurnProjector.record(
                    trackKey: "cc_5h",
                    remainingPercent: remainingPct(usage.five_hour.utilization),
                    resetsAt: usage.fiveHourResetDate,
                    at: timestamp
                )
            }
            var recordedWeekly = false
            var recordedSonnet = false
            for lim in usage.scopedModelLimits {
                guard let pct = lim.percent, pct.isFinite else { continue }
                let rawId = lim.scope?.model?.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let lower = (rawId + " " + (lim.modelDisplayName ?? "")).lowercased()
                if rawId == "claude_partner_weekly" || rawId == "cc_weekly" {
                    quotaBurnProjector.record(
                        trackKey: "cc_weekly",
                        remainingPercent: remainingPct(pct),
                        resetsAt: lim.resetDate,
                        at: timestamp
                    )
                    recordedWeekly = true
                } else if rawId == "cc_sonnet" || lower.contains("sonnet") {
                    quotaBurnProjector.record(
                        trackKey: "cc_sonnet",
                        remainingPercent: remainingPct(pct),
                        resetsAt: lim.resetDate,
                        at: timestamp
                    )
                    recordedSonnet = true
                } else if !rawId.isEmpty {
                    quotaBurnProjector.record(
                        trackKey: rawId,
                        remainingPercent: remainingPct(pct),
                        resetsAt: lim.resetDate,
                        at: timestamp
                    )
                }
            }
            if !recordedWeekly && (usage.seven_day.resets_at != nil || usage.seven_day.utilization > 0 || nonEmpty(usage.seven_day.label)) {
                quotaBurnProjector.record(
                    trackKey: "cc_weekly",
                    remainingPercent: remainingPct(usage.seven_day.utilization),
                    resetsAt: usage.sevenDayResetDate,
                    at: timestamp
                )
            }
            if !recordedSonnet, let sonnet = usage.seven_day_sonnet, sonnet.displayPercent > 0 || sonnet.resets_at != nil {
                quotaBurnProjector.record(
                    trackKey: "cc_sonnet",
                    remainingPercent: remainingPct(sonnet.utilization),
                    resetsAt: usage.sevenDaySonnetResetDate,
                    at: timestamp
                )
            }
        }
    }

    private func applyQuotaEvent(_ event: QuotaStateEvent<OAuthUsage>, for source: AgentSource = .antigravity) {
        let current = source == .antigravity ? quotaState : (sourceQuotaStates[source] ?? .noAccount)
        let next = QuotaStateReducer.reduce(current, event: event)
        if next == .noAccount {
            sourceQuotaFetchGens[source, default: QuotaFetchGenerationState()].invalidate()
            clearBurnTracks(for: source)
            lastLiveQuotaEmailBySource.removeValue(forKey: source)
        } else if case .fetched(let q, let src, let at, _) = event, src == .live, !q.isOfflineCached {
            recordLiveQuotaBurnSamples(q, for: source, at: at)
        }
        if sourceQuotaStates[source] != next {
            sourceQuotaStates[source] = next
        }
        if source == .antigravity {
            assign(\.quotaState, next)
            assign(\.hasOAuthToken, next.hasAccountSurface)
            assign(\.subscriptionQuota, next.snapshot)
            assign(\.quotaError, next.error)
            assign(\.quotaUpdatedAt, next.updatedAt)
            assign(\.quotaRetryAt, next.retryAt)
        }
        syncActiveLoadingFlag()
    }

    private func syncActiveLoadingFlag() {
        let active: Bool
        switch selectedTab {
        case .subscription:                  active = activePlanQuotaPhase.isLoading
        case .session:                       active = false
        case .time where timeRange == .year: active = yearLoadPhase.isLoading
        case .time, .cost, .tokens:          active = isCurrentMonth ? currentMonthLoadPhase.isLoading : historicalMonthLoadPhase.isLoading
        }
        assign(\.isLoading, active)
    }

    func refreshQuota(force: Bool = false) {
        for src in dataSources.orderedEnabledSources {
            refreshQuota(for: src, force: force)
        }
    }

    func refreshQuota(for source: AgentSource, force: Bool = false) {
        guard dataSources.isEnabled(source) else { return }
        let svc = SubscriptionQuotaService.shared
        let hasCred = force ? svc.probeQuotaCredentialNow(for: source) : svc.hasQuotaCredential(for: source)
        guard hasCred else {
            sourceQuotaFetchGens[source, default: QuotaFetchGenerationState()].invalidate()
            applyQuotaEvent(.tokenPresenceChanged(false), for: source)
            return
        }
        applyQuotaEvent(.tokenPresenceChanged(true), for: source)
        var genState = sourceQuotaFetchGens[source] ?? QuotaFetchGenerationState()
        let gen = genState.beginFetch()
        sourceQuotaFetchGens[source] = genState
        applyQuotaEvent(.beginFetch, for: source)
        svc.fetch(source: source, forceRefresh: force) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                var curGen = self.sourceQuotaFetchGens[source] ?? QuotaFetchGenerationState()
                guard curGen.complete(gen) else { return }
                self.sourceQuotaFetchGens[source] = curGen
                guard self.dataSources.isEnabled(source) else { return }
                let now = Date()
                switch result {
                case .success(let q):
                    self.applyQuotaEvent(.fetched(q, source: q.isOfflineCached ? .offlineCache : .live, at: svc.lastSuccessAt(for: source) ?? now, notice: .none), for: source)
                case .fallbackWithNotice(let q, let err, let retryAt):
                    self.applyQuotaEvent(.fetched(q, source: .offlineCache, at: svc.lastSuccessAt(for: source) ?? now, notice: err == .rateLimited ? .rateLimited(retryAt: retryAt) : .staleError(err)), for: source)
                case .noToken:
                    curGen.invalidate()
                    self.sourceQuotaFetchGens[source] = curGen
                    self.applyQuotaEvent(.tokenPresenceChanged(false), for: source)
                case .unauthorized:   self.applyQuotaEvent(.fetchFailed(.unauthorized, retryAt: nil, at: now), for: source)
                case .rateLimited:    self.applyQuotaEvent(.fetchFailed(.rateLimited, retryAt: svc.rateLimitCooldownUntil(for: source), at: now), for: source)
                case .networkFailure: self.applyQuotaEvent(.fetchFailed(.networkFailure, retryAt: nil, at: now), for: source)
                case .decodeFailure:  self.applyQuotaEvent(.fetchFailed(.decodeFailure, retryAt: nil, at: now), for: source)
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
        let includeRemote = syncState.isEnabled && archive.hasRemoteDeviceData
        let fallbackArchive: [String: Int]
        if includeRemote {
            fallbackArchive = archive.unifiedYearSeconds(
                year: year,
                sources: dataSources.enabledSources,
                includeLocalArchive: archiveHistoryLocally,
                excludingDeviceIds: syncExcludedDeviceIds
            )
        } else if archiveHistoryLocally {
            fallbackArchive = archive.yearSeconds(year: year, sources: dataSources.enabledSources)
        } else {
            fallbackArchive = [:]
        }
        var merged = yearTimeCache[year] ?? (viewingTimeYear == year ? yearTimeDays : nil) ?? fallbackArchive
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
                if ok && craftPreferences.dailyWallpaperEnabled { craftPreferences.dailyWallpaperEnabled = false }
                dispatchWallpaperEvent(.restoreCompleted(succeeded: ok, fileMissing: !exists))
            case .persistPreferences:
                if craftPreferences.lastWallpaperDateKey != wallpaperState.lastAppliedDateKey
                    || craftPreferences.previousWallpaperPath != wallpaperState.previousWallpaperPath {
                    var nextCraft = craftPreferences
                    nextCraft.lastWallpaperDateKey = wallpaperState.lastAppliedDateKey
                    nextCraft.previousWallpaperPath = wallpaperState.previousWallpaperPath
                    craftPreferences = nextCraft
                }
                persistCraft()
            }
        }
    }

    // MARK: - Multi-Device Cloud Sync (CloudSyncMachine)

    func startCloudSyncIfEnabled() {
        dispatchCloudSync(.appLaunched(now: Date().timeIntervalSince1970))
    }

    func stopCloudSync() {
        dispatchCloudSync(.appWillTerminate)
    }

    func handleSystemWakeForCloudSync() {
        dispatchCloudSync(.systemWake(now: Date().timeIntervalSince1970))
    }

    func handlePanelOpenedForCloudSync() {
        dispatchCloudSync(.panelOpened(now: Date().timeIntervalSince1970))
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        let wasEnabled = syncState.isEnabled
        dispatchCloudSync(.setEnabled(enabled, now: Date().timeIntervalSince1970))
        if enabled && !wasEnabled {
            archiveSweepIfNeeded(force: true)
        }
    }

    func setCloudSyncDestination(_ dest: CloudSyncDestination) {
        dispatchCloudSync(.setDestination(dest, now: Date().timeIntervalSince1970))
    }

    func triggerCloudSyncNow() {
        dispatchCloudSync(.manualSyncRequested(now: Date().timeIntervalSince1970))
    }

    func removeSyncedDevice(_ deviceId: String) {
        dispatchCloudSync(.removeRemoteDevice(deviceId: deviceId, now: Date().timeIntervalSince1970))
    }

    func resolveHardwareMigration(_ decision: HardwareMigrationResolution) {
        dispatchCloudSync(.resolveHardwareMigration(decision))
    }

    func deferHardwareMigrationPrompt() {
        dispatchCloudSync(.migrationPromptDeferred)
    }

    func consumeAutoMigrationPromptIfNeeded() -> PendingHardwareMigration? {
        guard syncState.shouldAutoPromptMigration, let migration = syncState.pendingMigration else { return nil }
        dispatchCloudSync(.migrationPromptShown)
        return migration
    }

    func syncFolderURL() -> URL? {
        guard syncState.isEnabled else { return nil }
        return cloudSyncService.syncFolderURL(for: syncState.destination)
    }

    private func dispatchCloudSync(_ event: CloudSyncEvent) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.dispatchCloudSync(event) }
            return
        }
        var next = syncState
        let effects = CloudSyncMachine.reduce(&next, event: event)
        if next != syncState { syncState = next }
        for effect in effects {
            executeCloudSyncEffect(effect)
        }
    }

    private func executeCloudSyncEffect(_ effect: CloudSyncEffect) {
        switch effect {
        case .persistConfig(let enabled, let destination):
            let ud = UserDefaults.standard
            ud.set(enabled, forKey: Self.cloudSyncEnabledKey)
            ud.set(destination.storageKindRawValue, forKey: Self.cloudSyncDestinationKindKey)
            if let path = destination.customFolderPath {
                ud.set(path, forKey: Self.cloudSyncCustomFolderPathKey)
            } else {
                ud.removeObject(forKey: Self.cloudSyncCustomFolderPathKey)
            }

        case .resolveIdentity:
            cloudSyncService.resolveIdentity { [weak self] result in
                guard let self = self else { return }
                let now = Date().timeIntervalSince1970
                switch result {
                case .success(.ready(let identity)):
                    self.dispatchCloudSync(.identityResolved(identity, now: now))
                case .success(.migrationRequired(let migration)):
                    self.dispatchCloudSync(.hardwareMigrationDetected(migration))
                case .failure(let err):
                    self.dispatchCloudSync(.identityFailed(kind: err.kind, message: err.message, now: now))
                }
            }

        case .applyHardwareMigration(let migration, let resolution):
            cloudSyncService.applyHardwareMigration(migration: migration, resolution: resolution) { [weak self] result in
                guard let self = self else { return }
                let now = Date().timeIntervalSince1970
                switch result {
                case .success(let identity):
                    self.dispatchCloudSync(.identityResolved(identity, now: now))
                case .failure(let err):
                    self.dispatchCloudSync(.identityFailed(kind: err.kind, message: err.message, now: now))
                }
            }

        case .startWatching(let destination):
            guard let ownId = syncState.localDeviceId else { return }
            cloudSyncService.startWatching(destination: destination, ownDeviceId: ownId) { [weak self] in
                self?.dispatchCloudSync(.remoteChangeDetected(now: Date().timeIntervalSince1970))
            }

        case .stopWatching:
            cloudSyncService.stopWatching()

        case .scheduleDebouncedSync(let afterSeconds):
            cloudSyncService.scheduleDebouncedSync(afterSeconds: afterSeconds) { [weak self] in
                self?.dispatchCloudSync(.debouncedSyncFired(now: Date().timeIntervalSince1970))
            }

        case .cancelScheduledSync:
            cloudSyncService.cancelScheduledSync()

        case .performSync(let generation, let destination, let identity, let dirtyMonths, let pushAllLocal, let pullRemote):
            let useDisk = archiveHistoryLocally
            let shardsToPush: [String: UsageArchiveData]
            let shouldPush: Bool
            if pushAllLocal {
                shardsToPush = archive.exportMonthShards(nil, useDiskArchive: useDisk)
                shouldPush = true
            } else if !dirtyMonths.isEmpty {
                shardsToPush = archive.exportMonthShards(dirtyMonths, useDiskArchive: useDisk)
                shouldPush = !shardsToPush.isEmpty
            } else {
                shardsToPush = [:]
                shouldPush = false
            }
            let excluded = syncExcludedDeviceIds
            cloudSyncService.performSync(
                destination: destination,
                identity: identity,
                shouldPush: shouldPush,
                monthShardsToPush: shardsToPush,
                pullRemote: pullRemote,
                excludingDeviceIds: excluded
            ) { [weak self] result in
                guard let self = self else { return }
                let now = Date().timeIntervalSince1970
                switch result {
                case .success(let payload):
                    guard self.syncState.isEnabled, self.syncState.syncGeneration == generation else { return }
                    var remoteDataChanged = false
                    if let payload {
                        let prevRemote = self.archive.remoteDeviceShardsSnapshot()
                        var excludedNow = self.syncExcludedDeviceIds
                        excludedNow.insert(identity.deviceId)
                        self.archive.setRemoteDeviceShards(payload.remoteShards, excludingDeviceIds: excludedNow)
                        let nextRemote = self.archive.remoteDeviceShardsSnapshot()
                        remoteDataChanged = (prevRemote != nextRemote)
                    }
                    self.dispatchCloudSync(.syncSucceeded(generation: generation, remoteDevices: payload?.remoteDevices, now: now))
                    if remoteDataChanged {
                        self.reprojectAfterRemoteDataChange()
                    }
                case .failure(let err):
                    self.dispatchCloudSync(.syncFailed(generation: generation, kind: err.kind, message: err.message, now: now))
                }
            }

        case .deleteRemoteDevice(let destination, let deviceId):
            let prevRemote = archive.remoteDeviceShardsSnapshot()
            archive.removeRemoteDeviceShard(deviceId: deviceId)
            if prevRemote != archive.remoteDeviceShardsSnapshot() {
                reprojectAfterRemoteDataChange()
            }
            guard let ownId = syncState.localDeviceId else { return }
            cloudSyncService.deleteRemoteDevice(destination: destination, deviceId: deviceId, ownDeviceId: ownId) { [weak self] result in
                guard let self = self else { return }
                let now = Date().timeIntervalSince1970
                switch result {
                case .success:
                    let prevRemote = self.archive.remoteDeviceShardsSnapshot()
                    self.archive.removeRemoteDeviceShard(deviceId: deviceId)
                    self.dispatchCloudSync(.remoteDeviceRemoved(deviceId: deviceId, succeeded: true, errorKind: nil, errorMessage: nil, now: now))
                    if prevRemote != self.archive.remoteDeviceShardsSnapshot() {
                        self.reprojectAfterRemoteDataChange()
                    }
                case .failure(let err):
                    self.dispatchCloudSync(.remoteDeviceRemoved(deviceId: deviceId, succeeded: false, errorKind: err.kind, errorMessage: err.message, now: now))
                }
            }

        case .clearRemoteData:
            let hadRemote = archive.hasRemoteDeviceData
            archive.clearRemoteDeviceShards()
            if hadRemote {
                reprojectAfterRemoteDataChange()
            }
        }
    }

    private func reprojectAfterRemoteDataChange() {
        invalidateYearCache()
        if !perSourceCurrentMonth.isEmpty {
            projectCurrentMonthFromMemory()
        }
        if !isCurrentMonth {
            projectHistoricalMonthFromMemoryOrArchive(yearMonth: ymKey(viewingYear, viewingMonth))
        }
        if selectedTab == .time && timeRange == .year {
            loadYearTime(viewingTimeYear, force: true)
        }
    }

    private func recordLocalScanData(daily: [DailyUsage]?, time: TimeData?, for source: AgentSource) {
        let changedMonths: Set<String>
        if archiveHistoryLocally {
            changedMonths = archive.merge(daily: daily, time: time, for: source)
        } else if syncState.isEnabled {
            changedMonths = archive.mergeEphemeralLocal(daily: daily, time: time, for: source)
        } else {
            return
        }
        if !changedMonths.isEmpty && syncState.isEnabled {
            dispatchCloudSync(.localMonthsDirtied(changedMonths, now: Date().timeIntervalSince1970))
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
            ExternalUsageScanner.shared.trimIdleMemory()
        }
    }

    private func invalidateYearCache() {
        yearTimeCache.removeAll()
        yearLoadGate.invalidateAll()
    }

    private func applyLoadedYearDays(_ days: [String: Int]) {
        assign(\.yearTimeDays, days)
        assign(\.yearLoadPhase, .loaded(days))
        syncActiveLoadingFlag()
    }

    private func resetYearAndArchive() {
        archiveSweepGate.reset()
        invalidateYearCache()
        assign(\.yearTimeDays, nil)
        assign(\.yearLoadPhase, .idle)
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
            archive.clearEphemeralLocal()
            invalidateYearCache()
            archiveSweepIfNeeded(force: true)
        } else {
            resetYearAndArchive()
            if syncState.isEnabled {
                archiveSweepIfNeeded(force: true)
            }
        }
        republishAfterArchiveChange()
    }

    func clearArchive() {
        UserDefaults.standard.removeObject(forKey: "archiveSweptThrough")
        archive.clear()
        resetYearAndArchive()
        republishAfterArchiveChange()
    }

    private static func periodUsageFromDaily(_ daily: [DailyUsage], fallbackWorkspaces: [WorkspaceUsage] = []) -> PeriodUsage {
        let periods = daily.map {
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
        let combined = ExternalParsersLogic.combinePeriodUsages(periods)
        if combined.workspaces.isEmpty && !fallbackWorkspaces.isEmpty {
            return PeriodUsage(
                cost: combined.cost,
                models: combined.models,
                totalMessages: combined.totalMessages,
                totalTokens: combined.totalTokens,
                cacheCliffs: combined.cacheCliffs,
                cacheCliffCost: combined.cacheCliffCost,
                workspaces: fallbackWorkspaces
            )
        }
        return combined
    }

    private static func deriveLocalToday(_ daily: [DailyUsage]?, now: Date = Date()) -> PeriodUsage {
        let base = AppDate.deriveToday(daily, now: now)
        let todayKey = AppDate.dayKey(now)
        guard let day = daily?.first(where: { $0.dateString == todayKey }) else { return base }
        return PeriodUsage(
            cost: base.cost,
            models: base.models,
            totalMessages: base.totalMessages,
            totalTokens: base.totalTokens,
            cacheCliffs: day.cacheCliffs,
            cacheCliffCost: day.cacheCliffCost,
            workspaces: day.workspaces
        )
    }

    private static func deriveExternalToday(_ days: [DailyUsage], now: Date) -> PeriodUsage {
        let todayKey = AppDate.dayKey(now)
        guard let day = days.first(where: { $0.dateString == todayKey }) else {
            return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        }
        return PeriodUsage(
            cost: day.cost,
            models: day.models,
            totalMessages: day.models.reduce(0) { $0 + $1.messages },
            totalTokens: day.totalTokens,
            cacheCliffs: day.cacheCliffs,
            cacheCliffCost: day.cacheCliffCost,
            workspaces: day.workspaces
        )
    }

    private static func deriveExternalWeek(_ days: [DailyUsage], now: Date) -> PeriodUsage {
        guard let monday = AppDate.mondayOfWeek(containing: now) else {
            return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        }
        let monKey = AppDate.dayKey(monday)
        let sunDate = AppDate.gregorian.date(byAdding: .day, value: 6, to: monday) ?? now
        let sunKey = AppDate.dayKey(sunDate)
        let weekDays = days.filter { AppDate.isValidDayKey($0.dateString) && $0.dateString >= monKey && $0.dateString <= sunKey }
        return periodUsageFromDaily(weekDays)
    }

    func archiveSweepIfNeeded(force: Bool = false) {
        let captureEnabled = archiveHistoryLocally || syncState.isEnabled
        guard let gen = archiveSweepGate.beginSweep(force: force, enabled: captureEnabled) else { return }
        let now = Date(), todayKey = AppDate.dayKey(now)
        let enabledSources = dataSources.orderedEnabledSources
        let startKey: String
        if archiveHistoryLocally {
            startKey = (UserDefaults.standard.string(forKey: "archiveSweptThrough").flatMap { hwm in
                AppDate.gregorian.date(byAdding: .day, value: -2, to: now).map { min(hwm, AppDate.dayKey($0)) }
            }) ?? AppDate.gregorian.date(byAdding: .day, value: -200, to: now).map(AppDate.dayKey) ?? todayKey
        } else {
            startKey = AppDate.gregorian.date(byAdding: .day, value: -200, to: now).map(AppDate.dayKey) ?? todayKey
        }

        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let (agyDaily, agyTime, extSweeps, ok) = autoreleasepool { () -> ([DailyUsage]?, TimeData?, [(AgentSource, [DailyUsage]?, TimeData?)], Bool) in
                let rangeSpec = "\(startKey):\(todayKey)"
                let report = self.usageScanner.scanRange(rangeSpec, now: now)
                let d = report.map { $0.dailyBreakdown.isEmpty ? nil : $0.dailyBreakdown } ?? nil
                var externals: [(AgentSource, [DailyUsage]?, TimeData?)] = []
                for src in enabledSources where src != .antigravity {
                    if let ext = ExternalUsageScanner.shared.scanSource(src, rangeSpec: rangeSpec, now: now) {
                        externals.append((src, ext.allDays.isEmpty ? nil : ext.allDays, ext.time))
                    }
                }
                return (d, report?.time, externals, report != nil)
            }
            if !self.panelVisibleBox.matches(1) {
                self.usageScanner.trimIdleMemory()
                ExternalUsageScanner.shared.trimIdleMemory()
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.archiveSweepGate.finish(generation: gen, succeeded: ok),
                      (self.archiveHistoryLocally || self.syncState.isEnabled), ok else { return }
                self.recordLocalScanData(daily: agyDaily, time: agyTime, for: .antigravity)
                for (src, extDaily, extTime) in extSweeps where self.dataSources.isEnabled(src) {
                    self.recordLocalScanData(daily: extDaily, time: extTime, for: src)
                }
                if self.archiveHistoryLocally {
                    UserDefaults.standard.set(todayKey, forKey: "archiveSweptThrough")
                }
            }
        }
    }

    // MARK: - Month Navigation, Historical & Current Month Refresh

    func navigateMonth(offset: Int) {
        guard monthNav.navigate(offset: offset) else { return }
        syncMonthNavToPublished()
        if isCurrentMonth {
            if !perSourceCurrentMonth.isEmpty { projectCurrentMonthFromMemory() }
            refresh()
        } else {
            loadHistoricalMonth(force: false)
        }
        syncActiveLoadingFlag()
    }

    private func setDisplayedMonthFields(today t: PeriodUsage?, week w: PeriodUsage?, month m: PeriodUsage?, daily: [DailyUsage]?, time: TimeData?) {
        assign(\.today, t)
        assign(\.week, w)
        assign(\.month, m)
        assign(\.dailyBreakdown, daily)
        assign(\.viewingTimeData, time)
    }

    private func applyHistoricalPhase(_ phase: LoadPhase<HistoricalMonthBundle>) {
        assign(\.historicalMonthLoadPhase, phase)
        setDisplayedMonthFields(today: nil, week: nil, month: phase.value?.month, daily: phase.value?.dailyBreakdown, time: phase.value?.time)
        syncActiveLoadingFlag()
        if selectedTab == .cost && isPanelVisible { refreshGitOutcomesIfNeeded() }
    }

    private func projectHistoricalMonth(yearMonth ym: String, bySource: [AgentSource: HistoricalSourceData], cached: HistoricalMonthBundle?) {
        let usageSources = AgentSource.allCases.filter { dataSources.effectiveUsageSources.contains($0) }
        let timeSources = dataSources.orderedEnabledSources

        let rawUsageList = usageSources.compactMap { bySource[$0]?.month }
        let rawMonth = ExternalParsersLogic.combinePeriodUsages(rawUsageList)
        let rawDaily = ExternalParsersLogic.combineDailyBreakdowns(usageSources.compactMap { bySource[$0]?.daily })
        let rawTime = ExternalParsersLogic.combineTimeData(timeSources.compactMap { bySource[$0]?.time })

        let includeRemote = syncState.isEnabled && archive.hasRemoteDeviceData
        let excluded = syncExcludedDeviceIds
        let finalMonth: PeriodUsage?
        let finalDaily: [DailyUsage]?
        let finalTime: TimeData?
        if archiveHistoryLocally {
            let (ad, _) = includeRemote
                ? archive.readUnifiedOverlay(sources: Set(usageSources), yearMonth: ym, includeLocalArchive: true, excludingDeviceIds: excluded)
                : archive.readOverlay(sources: Set(usageSources), yearMonth: ym)
            let (_, at) = includeRemote
                ? archive.readUnifiedOverlay(sources: Set(timeSources), yearMonth: ym, includeLocalArchive: true, excludingDeviceIds: excluded)
                : archive.readOverlay(sources: Set(timeSources), yearMonth: ym)
            finalDaily = ad.isEmpty ? rawDaily : ad
            if let fd = finalDaily, !fd.isEmpty {
                let baseMonth = (usageSources == [.antigravity])
                    ? UsageParser.mergeDailyUsages(fd)
                    : Self.periodUsageFromDaily(fd, fallbackWorkspaces: rawMonth.workspaces)
                if baseMonth.workspaces.isEmpty && !rawMonth.workspaces.isEmpty {
                    finalMonth = PeriodUsage(
                        cost: baseMonth.cost,
                        models: baseMonth.models,
                        totalMessages: baseMonth.totalMessages,
                        totalTokens: baseMonth.totalTokens,
                        cacheCliffs: baseMonth.cacheCliffs,
                        cacheCliffCost: baseMonth.cacheCliffCost,
                        workspaces: rawMonth.workspaces
                    )
                } else {
                    finalMonth = baseMonth
                }
            } else {
                finalMonth = rawMonth
            }
            finalTime = at.isEmpty ? rawTime : TimeData(gapMinutes: rawTime?.gapMinutes ?? 10, days: at)
        } else if includeRemote {
            let unified = archive.combineHistoricalScanWithRemote(
                localDaily: rawDaily,
                localTime: rawTime,
                localMonth: rawMonth,
                yearMonth: ym,
                usageSources: Set(usageSources),
                timeSources: Set(timeSources),
                gapMinutes: rawTime?.gapMinutes ?? 10,
                excludingDeviceIds: excluded
            )
            finalMonth = unified.month
            finalDaily = unified.daily
            finalTime = unified.time
        } else {
            finalMonth = rawMonth
            finalDaily = rawDaily
            finalTime = rawTime
        }
        applyHistoricalPhase(UsageStateLogic.classifyHistoricalMonth(month: finalMonth, dailyBreakdown: finalDaily, time: finalTime, scriptSucceeded: true, cached: cached))
    }

    private func projectHistoricalMonthFromMemoryOrArchive(yearMonth ym: String) {
        if let cache = historicalMonthCache, cache.yearMonth == ym {
            projectHistoricalMonth(yearMonth: ym, bySource: cache.bySource, cached: nil)
            return
        }
        if archiveHistoryLocally {
            projectHistoricalMonth(yearMonth: ym, bySource: [:], cached: nil)
        } else {
            loadHistoricalMonth(force: false)
        }
    }

    func loadHistoricalMonth(force: Bool = false) {
        let y = viewingYear, m = viewingMonth, ym = ymKey(y, m)
        let enabledSources = dataSources.orderedEnabledSources
        let completeAGYSnap: MonthlySnapshot? = {
            guard !force, let snap = loadCacheSnapshot(year: y, month: m),
                  snap.dailyBreakdown != nil, snap.time != nil,
                  SnapshotFreshnessPolicy.isCompleteHistoricalSnapshot(year: y, month: m, lastUpdated: snap.lastUpdated) else { return nil }
            return snap
        }()

        if enabledSources == [.antigravity], let snap = completeAGYSnap {
            historicalLoadGate.invalidate()
            recordLocalScanData(daily: snap.dailyBreakdown, time: snap.time, for: .antigravity)
            let bySource: [AgentSource: HistoricalSourceData] = [
                .antigravity: HistoricalSourceData(month: snap.data, daily: snap.dailyBreakdown, time: snap.time)
            ]
            historicalMonthCache = (ym, bySource)
            projectHistoricalMonth(yearMonth: ym, bySource: bySource, cached: nil)
            return
        }

        guard let gen = historicalLoadGate.beginLoad(yearMonth: ym, force: force) else { return }
        if !force { assign(\.viewingTimeData, nil) }
        assign(\.historicalMonthLoadPhase, force ? historicalMonthLoadPhase.transitioningToLoading() : .loading(cached: nil))
        syncActiveLoadingFlag()
        let rangeSpec = AppDate.monthDateRange(year: y, month: m)
        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            var bySource: [AgentSource: HistoricalSourceData] = [:]
            var agyFreshlyScanned: HistoricalSourceData? = nil
            var agySucceeded = false
            if let snap = completeAGYSnap {
                bySource[.antigravity] = HistoricalSourceData(month: snap.data, daily: snap.dailyBreakdown, time: snap.time)
                agySucceeded = true
            } else {
                let (data, daily, time) = self.fetchMonthData(rangeSpec, yearMonth: ym)
                if let data = data {
                    let agy = HistoricalSourceData(month: data, daily: daily, time: time)
                    bySource[.antigravity] = agy
                    agyFreshlyScanned = agy
                    agySucceeded = true
                }
            }
            for src in enabledSources where src != .antigravity {
                if let ext = ExternalUsageScanner.shared.scanSource(src, rangeSpec: rangeSpec) {
                    bySource[src] = HistoricalSourceData(
                        month: ext.period,
                        daily: ext.dailyBreakdown(forYearMonth: ym),
                        time: ext.time
                    )
                }
            }
            DispatchQueue.main.async {
                self.historicalLoadGate.completeLoad(generation: gen)
                guard self.historicalLoadGate.isCurrent(generation: gen, yearMonth: ym, currentYearMonth: self.ymKey(self.viewingYear, self.viewingMonth)) else { return }
                let cached = self.historicalMonthLoadPhase.value
                if agySucceeded {
                    if let agy = agyFreshlyScanned {
                        self.saveCache(year: y, month: m, data: agy.month, daily: agy.daily, time: agy.time)
                    }
                    for (src, item) in bySource where self.dataSources.isEnabled(src) {
                        self.recordLocalScanData(daily: item.daily, time: item.time, for: src)
                    }
                    self.historicalMonthCache = (ym, bySource)
                    self.projectHistoricalMonth(yearMonth: ym, bySource: bySource, cached: cached)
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
            if syncState.isEnabled && syncState.pendingMigration == nil { triggerCloudSyncNow() }
        }
        if isCurrentMonth {
            if today == nil { loadCacheForCurrentMonth() }
            if currentMonthLoadPhase.value == nil || force {
                assign(\.currentMonthLoadPhase, currentMonthLoadPhase.transitioningToLoading())
                syncActiveLoadingFlag()
            }
        } else if force || historicalMonthLoadPhase == .idle { loadHistoricalMonth(force: force) }
        let req = refreshQueue.request(force: force)
        if req.shouldStartNow { startCurrentMonthScanRefresh(force: req.effectiveForce) }
        archiveSweepIfNeeded(force: force)
    }

    private func projectCurrentMonthFromMemory(now: Date = Date(), applyIntermediateLoading: Bool = false, persistRefreshGit: Bool = false) {
        let usageSources = AgentSource.allCases.filter { dataSources.effectiveUsageSources.contains($0) }
        let timeSources = dataSources.orderedEnabledSources

        let localToday = ExternalParsersLogic.combinePeriodUsages(usageSources.compactMap { perSourceCurrentMonth[$0]?.today })
        let localWeek = ExternalParsersLogic.combinePeriodUsages(usageSources.compactMap { perSourceCurrentMonth[$0]?.week })
        let localMonth = ExternalParsersLogic.combinePeriodUsages(usageSources.compactMap { perSourceCurrentMonth[$0]?.month })
        let localDaily = ExternalParsersLogic.combineDailyBreakdowns(usageSources.compactMap { perSourceCurrentMonth[$0]?.daily })
        let localTime = ExternalParsersLogic.combineTimeData(timeSources.compactMap { perSourceCurrentMonth[$0]?.time })

        let todayVal: PeriodUsage
        let weekVal: PeriodUsage
        let monthVal: PeriodUsage
        let dailyVal: [DailyUsage]?
        let timeVal: TimeData?

        if syncState.isEnabled && archive.hasRemoteDeviceData {
            let ym = AppDate.monthKey(now)
            let todayKey = AppDate.dayKey(now)
            let monday = AppDate.mondayOfWeek(containing: now)
            let weekStartKey = monday.map(AppDate.dayKey) ?? todayKey
            let weekEndKey = monday.flatMap { AppDate.gregorian.date(byAdding: .day, value: 6, to: $0) }.map(AppDate.dayKey) ?? todayKey
            let unified = archive.overlayCurrentMonth(
                localDaily: localDaily,
                localTime: localTime,
                localToday: localToday,
                localWeek: localWeek,
                localMonth: localMonth,
                yearMonth: ym,
                todayKey: todayKey,
                weekStartKey: weekStartKey,
                weekEndKey: weekEndKey,
                usageSources: Set(usageSources),
                timeSources: Set(timeSources),
                gapMinutes: localTime?.gapMinutes ?? NativeScannerLogic.defaultGapMinutes,
                excludingDeviceIds: syncExcludedDeviceIds
            )
            todayVal = unified.today
            weekVal = unified.week
            monthVal = unified.month
            dailyVal = unified.dailyBreakdown
            timeVal = unified.time
        } else {
            todayVal = localToday
            weekVal = localWeek
            monthVal = localMonth
            dailyVal = localDaily
            timeVal = localTime
        }

        let phase = UsageStateLogic.classifyCurrentMonth(
            today: todayVal,
            week: weekVal,
            month: monthVal,
            dailyBreakdown: dailyVal,
            time: timeVal,
            scriptSucceeded: true,
            cached: nil
        )
        assign(\.currentMonthData, monthVal)
        assign(\.currentTimeData, timeVal)
        assign(\.currentMonthLoadPhase, applyIntermediateLoading ? refreshQueue.phaseForIntermediateResult(phase) : phase)
        recomputeTimeToday(now: now)
        if isCurrentMonth {
            setDisplayedMonthFields(today: todayVal, week: weekVal, month: monthVal, daily: dailyVal, time: timeVal)
            if selectedTab == .cost && isPanelVisible { refreshGitOutcomesIfNeeded(force: persistRefreshGit) }
        }
    }

    private func applyCurrentMonthMultiSourceResults(
        _ scanned: [AgentSource: ScanResults],
        hasLocalData: [AgentSource: Bool],
        fetchedYear: Int,
        fetchedMonth: Int,
        weekStart: String?,
        persist: Bool
    ) {
        let applyNow = Date()
        guard SnapshotFreshnessPolicy.isFreshCurrentMonthFetch(fetchedYear: fetchedYear, fetchedMonth: fetchedMonth, now: applyNow) else {
            if monthNav.syncClock(now: applyNow) { syncMonthNavToPublished() }
            _ = refreshQueue.request(force: true)
            completeRefreshQueueAndCheckFollowUp()
            return
        }
        var activeScanned: [AgentSource: ScanResults] = [:]
        var activeLocalData: [AgentSource: Bool] = [.antigravity: true]
        for src in dataSources.orderedEnabledSources {
            if let res = scanned[src] { activeScanned[src] = res }
            if let has = hasLocalData[src] { activeLocalData[src] = has }
        }
        perSourceCurrentMonth = activeScanned
        if sourceHasLocalData != activeLocalData { sourceHasLocalData = activeLocalData }

        if persist {
            for src in dataSources.orderedEnabledSources {
                if let res = activeScanned[src] {
                    recordLocalScanData(daily: res.daily, time: res.time, for: src)
                    if let crossDaily = res.crossMonthDaily, !crossDaily.isEmpty {
                        recordLocalScanData(daily: crossDaily, time: nil, for: src)
                    }
                }
            }
            if let agy = activeScanned[.antigravity] {
                saveCache(year: fetchedYear, month: fetchedMonth, data: agy.month, daily: agy.daily, week: agy.week, weekStart: weekStart, time: agy.time)
            }
        }
        assign(\.lastUpdate, applyNow)
        if let ws = weekStart { currentWeekStartKey = ws }
        projectCurrentMonthFromMemory(now: applyNow, applyIntermediateLoading: true, persistRefreshGit: persist)
        completeRefreshQueueAndCheckFollowUp()
    }

    private func startCurrentMonthScanRefresh(force: Bool) {
        let enabledSources = dataSources.orderedEnabledSources
        let enabledMask = dataSources.enabledSourcesMask
        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date(), y = self.calYear(now), m = AppDate.gregorian.component(.month, from: now)
            let ym = self.ymKey(y, m), monday = AppDate.mondayOfWeek(containing: now)
            let weekCrossesMonth = monday.map { AppDate.monthKey($0) != ym } ?? false
            var fp = self.computeScanFingerprint(
                monthKey: ym,
                dayKey: AppDate.dayKey(now),
                weekCrossesMonth: weekCrossesMonth,
                enabledSources: enabledSources,
                enabledSourcesMask: enabledMask
            )
            if !force, let fp = fp, fp == self.lastScanFingerprint, let cached = self.lastPerSourceResults {
                let cachedHasLocal = self.lastScannedHasLocalData
                DispatchQueue.main.async {
                    self.applyCurrentMonthMultiSourceResults(cached, hasLocalData: cachedHasLocal, fetchedYear: y, fetchedMonth: m, weekStart: nil, persist: false)
                }
                return
            }

            let (scannedOpt, hasLocalMap, weekStart): ([AgentSource: ScanResults]?, [AgentSource: Bool], String?) = autoreleasepool {
                let ws = monday.map(AppDate.dayKey)
                let zero = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
                let extSources = enabledSources.filter { $0 != .antigravity }

                var extResults: [AgentSource: (ScanResults, Bool)] = [:]
                let extLock = NSLock()
                let extGroup = DispatchGroup()
                if !extSources.isEmpty {
                    extGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        var localExt: [AgentSource: (ScanResults, Bool)] = [:]
                        for src in extSources {
                            autoreleasepool {
                                if let ext = ExternalUsageScanner.shared.scanSource(src, rangeSpec: "month", now: now) {
                                    let extDaily = ext.dailyBreakdown(forYearMonth: ym)
                                    let extToday = Self.deriveExternalToday(ext.allDays, now: now)
                                    var extWeek = Self.deriveExternalWeek(ext.allDays, now: now)
                                    var extTime: TimeData? = ext.time
                                    var crossMonthDaily: [DailyUsage]? = nil
                                    if let monday = monday, let sk = ws, AppDate.monthKey(monday) != ym {
                                        if let crossExt = ExternalUsageScanner.shared.scanSource(src, rangeSpec: "\(sk):\(AppDate.dayKey(now))", now: now) {
                                            if crossExt.period.cost >= extWeek.cost { extWeek = crossExt.period }
                                            extTime = UsageParser.mergeTimeData(base: extTime, override: crossExt.time)
                                            let priorDays = crossExt.allDays.filter { !$0.dateString.hasPrefix(ym + "-") }
                                            if !priorDays.isEmpty { crossMonthDaily = priorDays }
                                        }
                                    }
                                    localExt[src] = (ScanResults(today: extToday, week: extWeek, month: ext.period, daily: extDaily, time: extTime, crossMonthDaily: crossMonthDaily), ext.hasAnyLocalData)
                                } else {
                                    localExt[src] = (ScanResults(today: zero, week: zero, month: zero, daily: nil, time: nil), ExternalUsageScanner.shared.hasLocalData(for: src))
                                }
                            }
                        }
                        extLock.withLock { extResults = localExt }
                        extGroup.leave()
                    }
                }

                let agyPair: (res: ScanResults?, clearFP: Bool) = autoreleasepool {
                    let (monthUsage, daily, monthTime) = self.fetchMonthData("month", yearMonth: ym, now: now)
                    guard let validMonth = monthUsage else { return (nil, false) }
                    let t = Self.deriveLocalToday(daily, now: now)
                    var w = AppDate.deriveWeek(daily, now: now), crossTime: TimeData?
                    var crossMonthDaily: [DailyUsage]? = nil
                    var clear = false
                    if let monday = monday, let sk = ws, AppDate.monthKey(monday) != ym {
                        if let crossReport = self.usageScanner.scanRange("\(sk):\(AppDate.dayKey(now))", now: now),
                           crossReport.period.cost >= w.cost {
                            w = crossReport.period
                            crossTime = crossReport.time
                            let priorDays = crossReport.dailyBreakdown.filter { !$0.dateString.hasPrefix(ym + "-") }
                            if !priorDays.isEmpty { crossMonthDaily = priorDays }
                        } else { clear = true }
                    }
                    return (ScanResults(today: t, week: w, month: validMonth, daily: daily, time: UsageParser.mergeTimeData(base: monthTime, override: crossTime), crossMonthDaily: crossMonthDaily), clear)
                }
                if !extSources.isEmpty { extGroup.wait() }
                if agyPair.clearFP { fp = nil }
                guard let agyRes = agyPair.res else { return (nil, [.antigravity: false], nil) }
                var bySource: [AgentSource: ScanResults] = [.antigravity: agyRes]
                var localFlags: [AgentSource: Bool] = [.antigravity: true]

                let finishedExt = extLock.withLock { extResults }
                for src in extSources {
                    if let pair = finishedExt[src] {
                        bySource[src] = pair.0
                        localFlags[src] = pair.1
                    }
                }
                return (bySource, localFlags, ws)
            }
            guard let scanned = scannedOpt else {
                self.lastScanFingerprint = nil
                self.lastPerSourceResults = nil
                if !self.panelVisibleBox.matches(1) {
                    self.usageScanner.trimIdleMemory()
                    ExternalUsageScanner.shared.trimIdleMemory()
                }
                DispatchQueue.main.async {
                    let c = self.currentMonthLoadPhase.value
                    let failed = UsageStateLogic.classifyCurrentMonth(today: c?.today, week: c?.week, month: nil, dailyBreakdown: c?.dailyBreakdown, time: c?.time, scriptSucceeded: false, cached: c)
                    self.assign(\.currentMonthLoadPhase, self.refreshQueue.phaseForIntermediateResult(failed))
                    self.completeRefreshQueueAndCheckFollowUp()
                }
                return
            }
            self.lastScanFingerprint = fp
            self.lastPerSourceResults = scanned
            self.lastScannedHasLocalData = hasLocalMap
            if !self.panelVisibleBox.matches(1) {
                self.usageScanner.trimIdleMemory()
                ExternalUsageScanner.shared.trimIdleMemory()
            }
            DispatchQueue.main.async {
                self.applyCurrentMonthMultiSourceResults(scanned, hasLocalData: hasLocalMap, fetchedYear: y, fetchedMonth: m, weekStart: weekStart, persist: true)
            }
        }
    }

    private func completeRefreshQueueAndCheckFollowUp() {
        switch refreshQueue.completeAction() {
        case .runFollowUp(let force):
            assign(\.currentMonthLoadPhase, currentMonthLoadPhase.transitioningToLoading())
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
            assign(\.currentTimeData, nil)
            setDisplayedMonthFields(today: nil, week: nil, month: nil, daily: nil, time: nil)
            assign(\.currentMonthLoadPhase, .loading(cached: nil))
            recomputeTimeToday()
            syncActiveLoadingFlag()
            return
        }
        let daily = snap.dailyBreakdown, empty = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        let rToday = daily != nil ? Self.deriveLocalToday(daily, now: now) : empty
        let rWeek: PeriodUsage = {
            guard daily != nil else { return empty }
            let d = AppDate.deriveWeek(daily)
            if let cw = snap.week, let cs = snap.weekStart, let mon = AppDate.mondayOfWeek(containing: now), cs == AppDate.dayKey(mon), cw.cost >= d.cost { return cw }
            return d
        }()
        perSourceCurrentMonth[.antigravity] = ScanResults(today: rToday, week: rWeek, month: snap.data, daily: daily, time: snap.time)
        assign(\.lastUpdate, snap.lastUpdated)
        if let ws = snap.weekStart { currentWeekStartKey = ws }
        projectCurrentMonthFromMemory(now: now, applyIntermediateLoading: false, persistRefreshGit: false)
        syncActiveLoadingFlag()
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
        let enabledSources = dataSources.orderedEnabledSources
        scannerQueue.async { [weak self] in
            guard let self = self else { return }
            let parsed = self.usageScanner.scanYearTimeIntervals(year: year)
            var extBySource: [(AgentSource, [String: DayTimeUsage])] = []
            for src in enabledSources where src != .antigravity {
                if let extDays = ExternalUsageScanner.shared.scanYearTimeIntervals(source: src, year: year), !extDays.isEmpty {
                    extBySource.append((src, extDays))
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                let gap = parsed?.gapMinutes ?? NativeScannerLogic.defaultGapMinutes
                let agyDays: [String: DayTimeUsage]? = (parsed?.year == year) ? parsed?.days : nil
                var timeDataItems: [TimeData] = []
                if let agyDays, !agyDays.isEmpty {
                    timeDataItems.append(TimeData(gapMinutes: gap, days: agyDays))
                }
                for (src, extDays) in extBySource where self.dataSources.isEnabled(src) {
                    timeDataItems.append(TimeData(gapMinutes: gap, days: extDays))
                }
                let combinedLocalDays = ExternalParsersLogic.combineTimeData(timeDataItems, gapMinutes: gap)?.days ?? [:]
                let includeRemote = self.syncState.isEnabled && self.archive.hasRemoteDeviceData
                let excluded = self.syncExcludedDeviceIds

                if agyDays != nil || !extBySource.isEmpty {
                    if let agyDays, !agyDays.isEmpty {
                        self.recordLocalScanData(daily: nil, time: TimeData(gapMinutes: gap, days: agyDays), for: .antigravity)
                    }
                    for (src, extDays) in extBySource where self.dataSources.isEnabled(src) {
                        self.recordLocalScanData(daily: nil, time: TimeData(gapMinutes: gap, days: extDays), for: src)
                    }
                    if self.archiveHistoryLocally {
                        let ov = includeRemote
                            ? self.archive.unifiedYearSeconds(year: year, sources: self.dataSources.enabledSources, includeLocalArchive: true, excludingDeviceIds: excluded)
                            : self.archive.yearSeconds(year: year, sources: self.dataSources.enabledSources)
                        let fallback = includeRemote
                            ? self.archive.combineLocalYearDaysWithRemote(localDays: combinedLocalDays, year: year, sources: self.dataSources.enabledSources, excludingDeviceIds: excluded)
                            : combinedLocalDays.mapValues(\.totalSeconds)
                        completion((ov.isEmpty ? fallback : ov, false))
                    } else {
                        let unified = includeRemote
                            ? self.archive.combineLocalYearDaysWithRemote(localDays: combinedLocalDays, year: year, sources: self.dataSources.enabledSources, excludingDeviceIds: excluded)
                            : combinedLocalDays.mapValues(\.totalSeconds)
                        completion((unified, false))
                    }
                } else {
                    let archived: [String: Int]
                    if includeRemote {
                        archived = self.archive.unifiedYearSeconds(year: year, sources: self.dataSources.enabledSources, includeLocalArchive: self.archiveHistoryLocally, excludingDeviceIds: excluded)
                    } else if self.archiveHistoryLocally {
                        archived = self.archive.yearSeconds(year: year, sources: self.dataSources.enabledSources)
                    } else {
                        archived = [:]
                    }
                    completion((archived.isEmpty ? nil : archived, parsed == nil))
                }
            }
        }
    }

    func loadYearTime(_ year: Int, force: Bool = false) {
        let clamped = SnapshotFreshnessPolicy.clampedYear(year)
        assign(\.viewingTimeYear, clamped)
        let cached = yearTimeCache[clamped]
        guard let gen = yearLoadGate.beginLoad(year: clamped, force: force, hasCachedValue: cached != nil) else {
            if let cached = cached { applyLoadedYearDays(cached) }
            return
        }
        if !force { assign(\.yearTimeDays, nil) }
        assign(\.yearLoadPhase, .loading(cached: force ? cached : nil))
        syncActiveLoadingFlag()
        fetchYearTimeOffMain(year: clamped) { [weak self] res in
            guard let self = self else { return }
            self.yearLoadGate.completeLoad(generation: gen)
            guard gen == self.yearLoadGate.generation, self.viewingTimeYear == clamped else { return }
            if let days = res.days {
                self.storeYearTimeCache(days, for: clamped)
                self.applyLoadedYearDays(days)
            } else {
                self.assign(\.yearLoadPhase, res.scanFailed ? .failed(.scriptFailed, cached: self.yearTimeCache[clamped]) : .loaded([:]))
                self.assign(\.yearTimeDays, self.yearLoadPhase.value)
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
        assign(\.selectedWeekMonday, weeks[min(max(idx + offset, 0), weeks.count - 1)])
    }

    private func fetchMonthData(_ range: String, yearMonth: String, now: Date = Date()) -> (PeriodUsage?, [DailyUsage]?, TimeData?) {
        guard let report = usageScanner.scanRange(range, now: now) else { return (nil, nil, nil) }
        return (report.period, report.dailyBreakdown(forYearMonth: yearMonth), report.time)
    }

    private func computeScanFingerprint(
        monthKey: String,
        dayKey: String,
        weekCrossesMonth: Bool,
        enabledSources: [AgentSource],
        enabledSourcesMask: Int
    ) -> String? {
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
        var extFPs: [String] = []
        for src in enabledSources where src != .antigravity {
            let extFP = ExternalUsageScanner.shared.sourceFingerprint(src) ?? "none"
            hasher.combine(src.rawValue)
            hasher.combine(extFP)
            extFPs.append("\(src.rawValue)=\(extFP)")
            if extFP != "none" { sawAnyRoot = true }
        }
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: .autoupdatingCurrent)
        let extSuffix = extFPs.isEmpty ? "" : "|ext=\(extFPs.joined(separator: ","))"
        return sawAnyRoot
            ? "\(hasher.finalize())|n=\(count)|m=\(enabledSourcesMask)|\(monthKey)|\(dayKey)|w=\(weekCrossesMonth)|tz=\(tzStamp)|native-v\(NativeScannerLogic.version)\(extSuffix)"
            : nil
    }
}
