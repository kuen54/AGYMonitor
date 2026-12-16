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
            if isPlanAuthDisclosureExpanded { isPlanAuthDisclosureExpanded = false }
            syncActiveLoadingFlag()
            syncCostDrillDownScope()
            if selectedTab == .cost { refreshGitOutcomesIfNeeded() }
            if selectedTab == .subscription {
                DispatchQueue.main.async { [weak self] in self?.refreshPlanOnEntry() }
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
    @Published private(set) var currentMonthResult: IdentifiedCurrentMonthResult?
    @Published private(set) var historicalMonthResult: IdentifiedHistoricalMonthResult?
    @Published private(set) var currentMonthAttributions: [UsagePeriodScope: UsageSourceBreakdown] = [:]
    @Published private(set) var historicalMonthAttribution: UsageSourceBreakdown?
    @Published private(set) var currentDailyModelSources: [String: [String: Set<AgentSource>]] = [:]
    @Published private(set) var historicalDailyModelSources: [String: [String: Set<AgentSource>]] = [:]
    @Published private(set) var yearTimeProjection: YearTimeProjection?
    @Published private(set) var currentTimeHasMergedOverlaps = false
    @Published private(set) var currentTimeHasEstimatedDuration = false
    @Published private(set) var historicalTimeHasMergedOverlaps = false
    @Published private(set) var historicalTimeHasEstimatedDuration = false
    @Published private(set) var deviceScopeRevision: UInt64 = 0
    @Published private(set) var yearTimeDataRevision: UInt64 = 0
    @Published private(set) var monthDataRevision: UInt64 = 0
    @Published private(set) var specimenYearProjection: YearTimeProjection?
    @Published private(set) var specimenYearPhase: LoadPhase<[String: Int]> = .idle
    @Published private(set) var specimenYearRevision: UInt64 = 0
    @Published private(set) var pendingSpecimenRequest: SpecimenRequestKey?

    @Published var language: AppLanguage
    @Published var archiveHistoryLocally = true
    @Published var displayMode: DisplayMode = .menubar
    @Published var selectedPeriodScope: UsagePeriodScope = .today {
        didSet {
            guard selectedPeriodScope != oldValue else { return }
            syncCostDrillDownScope()
            invalidatePublishedGitOutcomes()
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
                    self.refreshPlanOnEntry()
                    self.handlePanelOpenedForCloudSync()
                }
                panelOpenStaggerWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
            } else if isPlanAuthDisclosureExpanded {
                isPlanAuthDisclosureExpanded = false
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
    @Published private(set) var quotaBurnStore = MultiSourceQuotaBurnStore()
    @Published private(set) var quotaClockRevision: UInt64 = 0
    @Published var isPlanAuthDisclosureExpanded = false
    var onRefreshTriggered: ((Date) -> Void)?

    struct ScannerHooks: @unchecked Sendable {
        var scanAGYRange: (_ rangeSpec: String, _ now: Date, _ timeZone: TimeZone) -> (report: NativeScanReport?, diagnostics: SourceScanDiagnostics)
        var scanExternalRange: (_ source: AgentSource, _ rangeSpec: String, _ now: Date, _ timeZone: TimeZone, _ authGuard: ExternalAuthGuard) -> (report: ExternalSourceScanReport?, diagnostics: SourceScanDiagnostics)
        var scanAGYYear: (_ year: Int, _ now: Date, _ timeZone: TimeZone) -> (days: [String: DayTimeUsage], gapMinutes: Int, diagnostics: SourceScanDiagnostics)
        var scanExternalYear: (_ source: AgentSource, _ year: Int, _ now: Date, _ timeZone: TimeZone, _ authGuard: ExternalAuthGuard) -> ExternalUsageScanner.ExternalYearTimeScanOutcome
        var hasExternalLocalData: (_ source: AgentSource, _ authGuard: ExternalAuthGuard) -> Bool
        var externalFingerprint: (_ source: AgentSource, _ authGuard: ExternalAuthGuard) -> String?
        var customFingerprint: ((_ monthKey: String, _ dayKey: String, _ weekCrossesMonth: Bool, _ enabledSources: [AgentSource], _ enabledSourcesMask: Int, _ timeZone: TimeZone) -> String?)?

        static func live(usageScanner: NativeUsageScanner = .shared, externalScanner: ExternalUsageScanner = .shared) -> ScannerHooks {
            ScannerHooks(
                scanAGYRange: { rangeSpec, now, tz in
                    usageScanner.scanRangeOutcome(rangeSpec, now: now, timeZone: tz)
                },
                scanExternalRange: { src, rangeSpec, now, tz, authGuard in
                    externalScanner.scanSourceOutcome(src, rangeSpec: rangeSpec, now: now, timeZone: tz, authGuard: authGuard)
                },
                scanAGYYear: { year, _, tz in
                    guard let parsed = usageScanner.scanYearTimeOutcome(year: year, timeZone: tz), parsed.year == year else {
                        return ([:], NativeScannerLogic.defaultGapMinutes, .failedAll(missingDateRanges: ["\(year)"]))
                    }
                    return (parsed.days, parsed.gapMinutes, parsed.diagnostics)
                },
                scanExternalYear: { src, year, now, tz, authGuard in
                    externalScanner.scanYearTimeOutcome(source: src, year: year, now: now, timeZone: tz, authGuard: authGuard)
                },
                hasExternalLocalData: { externalScanner.hasLocalData(for: $0, authGuard: $1) },
                externalFingerprint: { externalScanner.sourceFingerprint($0, authGuard: $1) },
                customFingerprint: nil
            )
        }
    }

    struct WallpaperHooks: @unchecked Sendable {
        var capturePreviousWallpaperPath: (_ existing: String?) -> String?
        var renderBlueprintPNG: (_ days: [String: Int], _ year: Int, _ style: BlueprintWallpaperStyle, _ dateKey: String) -> URL?
        var applyDesktopImage: (_ url: URL) -> Bool
        var fileExists: (_ path: String) -> Bool

        static let live = WallpaperHooks(
            capturePreviousWallpaperPath: { WallpaperGenerator.capturePreviousWallpaperPathIfNeeded(existingSavedPath: $0) },
            renderBlueprintPNG: { WallpaperGenerator.renderBlueprintPNG(days: $0, year: $1, style: $2, dateKey: $3) },
            applyDesktopImage: { WallpaperGenerator.applyDesktopImage(at: $0) },
            fileExists: { WallpaperGenerator.fileExists(atPath: $0) }
        )
    }

    /// Thread-safe authorization epoch checked on background scan queues before starting work and before reading
    /// each external source, as well as on MainActor before archive/sync/cache side effects.
    private final class ScanAuthorizationState: @unchecked Sendable {
        private let lock = NSLock()
        private var epoch: UInt64 = 1
        private var enabledSources: Set<AgentSource>
        private var timeZoneId: String

        init(enabledSources: Set<AgentSource>, timeZoneId: String) {
            self.enabledSources = enabledSources
            self.timeZoneId = timeZoneId
        }

        func snapshot() -> (epoch: UInt64, enabledSources: Set<AgentSource>, timeZoneId: String) {
            lock.withLock { (epoch, enabledSources, timeZoneId) }
        }

        @discardableResult
        func advance(enabledSources nextSources: Set<AgentSource>? = nil, timeZoneId nextTZ: String? = nil) -> UInt64 {
            lock.withLock {
                epoch &+= 1
                if let nextSources { enabledSources = nextSources }
                if let nextTZ { timeZoneId = nextTZ }
                return epoch
            }
        }

        func isAuthorized(epoch expectedEpoch: UInt64, source: AgentSource? = nil, timeZoneId expectedTZ: String? = nil) -> Bool {
            lock.withLock {
                guard epoch == expectedEpoch else { return false }
                if let expectedTZ, timeZoneId != expectedTZ { return false }
                if let source, !enabledSources.contains(source) { return false }
                return true
            }
        }

        /// Executes a short microsecond critical section (e.g. `Darwin.open` or `Darwin.rename`) under the
        /// exact same authorization lock as `advance(...)`, preventing post-revocation races.
        func runIfAuthorized<T>(
            epoch expectedEpoch: UInt64,
            source: AgentSource? = nil,
            timeZoneId expectedTZ: String? = nil,
            _ op: () -> T
        ) -> T? {
            lock.withLock {
                guard epoch == expectedEpoch else { return nil }
                if let expectedTZ, timeZoneId != expectedTZ { return nil }
                if let source, !enabledSources.contains(source) { return nil }
                return op()
            }
        }

        func makeExternalAuthGuard(
            epoch expectedEpoch: UInt64,
            source: AgentSource,
            timeZoneId expectedTZ: String? = nil
        ) -> ExternalAuthGuard {
            ExternalAuthGuard(
                isCurrent: { [self] in
                    self.isAuthorized(epoch: expectedEpoch, source: source, timeZoneId: expectedTZ)
                },
                runCritical: { [self] op in
                    self.runIfAuthorized(epoch: expectedEpoch, source: source, timeZoneId: expectedTZ, op)
                }
            )
        }
    }

    var nowProvider: () -> Date = Date.init
    var timeZoneProvider: () -> TimeZone = { .autoupdatingCurrent }
    var scannerHooks: ScannerHooks = .live()
    var wallpaperHooks: WallpaperHooks = .live
    var enqueueScanWork: (@escaping () -> Void) -> DispatchWorkItem = { work in
        let item = DispatchWorkItem(block: work)
        return item
    }
    var enqueueWallpaperRender: (@escaping () -> Void) -> Void = { block in
        DispatchQueue.global(qos: .userInitiated).async(execute: block)
    }
    var dispatchToMain: (@escaping () -> Void) -> Void = { block in
        DispatchQueue.main.async(execute: block)
    }

    private static let maxYearCache = 6
    private static let yearPartialRetryBackoffSeconds: TimeInterval = 15.0
    private static let enabledExternalSourcesKey = "enabledExternalSources"
    private static let archiveSweptThroughPrefix = "archiveSweptThrough."
    private static let archiveSweepFailedStartPrefix = "archiveSweepFailedStart."
    private static let cloudSyncEnabledKey = "cloudSyncEnabled"
    private static let cloudSyncDestinationKindKey = "cloudSyncDestinationKind"
    private static let cloudSyncCustomFolderPathKey = "cloudSyncCustomFolderPath"
    private var yearTimeIntervalCache = YearTimeIntervalCache(maxYears: UsageStore.maxYearCache)
    private var yearTimeRevisions = YearTimeRevisionTracker()
    private var yearCoordinator = YearTimeConsumerCoordinator()
    private var yearPartialRetryNotBefore: [String: Date] = [:]
    private var archiveSweepFailedStartBySource: [AgentSource: String] = [:]
    private var ephemeralSyncSweepFailedStartBySource: [AgentSource: String] = [:]
    private var inFlightYearWorkItems: [UInt64: DispatchWorkItem] = [:]
    private var pendingScanWorkItems: [UInt64: DispatchWorkItem] = [:]
    private var nextScanWorkId: UInt64 = 0
    private var lastKnownLocalTimeDaysBySource: [AgentSource: [String: DayTimeUsage]] = [:]
    private let usageScanner = NativeUsageScanner.shared
    let archive: UsageArchive
    private let cloudSyncService = CloudSyncService()
    private lazy var gitOutcomeService = GitOutcomeService()
    private let drillDownGenBox = AtomicIntBox()
    private let gitOutcomeGenBox = AtomicIntBox()
    private let panelVisibleBox = AtomicIntBox()
    private let syncExportGeneration = AtomicIntBox()
    private let scanAuth: ScanAuthorizationState
    private var lastObservedCalendar: ScanCalendarIdentity
    private var tzObserver: NSObjectProtocol?
    private var cacheDirOverridePath: String?
    private var isPreviewInjectedFixture = false
    private var usesCustomScanScheduler = false
    private var lastGitOutcomeRequestKey: String?
    private var lastGitOutcomeRangeKey: String?
    private var publishedGitOutcomeScopeKey: String?
    var gitOutcomeFetcher: ((
        _ workspaces: [WorkspaceUsage],
        _ window: GitOutcomeQueryWindow,
        _ localPathsByName: [String: Set<String>],
        _ isCurrent: @escaping () -> Bool,
        _ completion: @escaping ([String: WorkspaceGitOutcome]) -> Void
    ) -> Void)?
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
    private var monthNav: MonthNavigationState, archiveSweepGate = ArchiveSweepGate()
    private var sourceQuotaFetchGens: [AgentSource: QuotaFetchGenerationState] = [
        .antigravity: QuotaFetchGenerationState(),
        .codex: QuotaFetchGenerationState(),
        .claudeCode: QuotaFetchGenerationState(),
    ]
    private var wallpaperState = BlueprintWallpaperState()
    private var isSyncingMonthNav = false
    private var codexExpiryWorkItem: DispatchWorkItem?
    private var scheduledCodexExpiryDeadline: Date?

    private struct CurrentMonthScanBatch {
        let calendarIdentity: ScanCalendarIdentity
        let enabledSources: Set<AgentSource>
        let scanAuthEpoch: UInt64
        let dataRevision: UInt64
        var bySource: [AgentSource: ScanResults]
        var completedSources: Set<AgentSource>
        var failedSources: Set<AgentSource>
        var hasLocalData: [AgentSource: Bool]
        let scanCompleted: Bool

        var terminalSources: Set<AgentSource> { completedSources.union(failedSources) }

        func timeZoneIdMatch(_ tzId: String) -> Bool {
            calendarIdentity.timeZoneId == tzId
        }
    }

    private struct HistoricalMonthScanBatch {
        let yearMonth: String
        let timeZoneId: String
        let enabledSources: Set<AgentSource>
        let scanAuthEpoch: UInt64
        let dataRevision: UInt64
        var bySource: [AgentSource: HistoricalSourceData]
        var completedSources: Set<AgentSource>
        var failedSources: Set<AgentSource>
        var partialSources: Set<AgentSource>
        var failedTimeDateRangesBySource: [AgentSource: [DateRangeSpan]]
        let scanCompleted: Bool

        var terminalSources: Set<AgentSource> { completedSources.union(failedSources) }
    }

    private struct FingerprintScanCache {
        let fingerprint: String
        let calendarIdentity: ScanCalendarIdentity
        let scanAuthEpoch: UInt64
        let enabledSourcesMask: Int
        let bySource: [AgentSource: ScanResults]
        let failedSources: Set<AgentSource>
        let hasLocalData: [AgentSource: Bool]
        let weekStart: String?
    }

    private struct NeighborOnlyWeekTimeFallback {
        let identity: MonthProjectionIdentity
        let time: TimeData
        let estimatedDayKeys: Set<String>
        let overlappedDayKeys: Set<String>
    }

    private var currentMonthScanBatch: CurrentMonthScanBatch?
    private var historicalMonthScanBatch: HistoricalMonthScanBatch?
    private var currentMonthNeighborWeekFallback: NeighborOnlyWeekTimeFallback?
    private var historicalMonthNeighborWeekFallback: NeighborOnlyWeekTimeFallback?
    private var lastScanFingerprintCache: FingerprintScanCache?

    private struct ScanResults {
        let today, week, month: PeriodUsage
        let daily: [DailyUsage]?
        let time: TimeData?
        let crossMonthDaily: [DailyUsage]?
        let todayStatus: SourceScanStatus
        let weekStatus: SourceScanStatus
        let monthStatus: SourceScanStatus
        let failedDateRanges: [DateRangeSpan]
        let workspaceDistinctPathsByName: [String: Set<String>]
        let todayWorkspacePathsByName: [String: Set<String>]
        let weekWorkspacePathsByName: [String: Set<String>]
        let monthWorkspacePathsByName: [String: Set<String>]
        let coveredRange: DateRangeSpan?
        let weekHasDroppedWorkspaceRows: Bool
        let localWorkspaceEvidenceComplete: Bool

        init(
            today: PeriodUsage,
            week: PeriodUsage,
            month: PeriodUsage,
            daily: [DailyUsage]?,
            time: TimeData?,
            crossMonthDaily: [DailyUsage]? = nil,
            todayStatus: SourceScanStatus = .complete,
            weekStatus: SourceScanStatus = .complete,
            monthStatus: SourceScanStatus = .complete,
            failedDateRanges: [DateRangeSpan] = [],
            workspaceDistinctPathsByName: [String: Set<String>] = [:],
            todayWorkspacePathsByName: [String: Set<String>]? = nil,
            weekWorkspacePathsByName: [String: Set<String>]? = nil,
            monthWorkspacePathsByName: [String: Set<String>]? = nil,
            coveredRange: DateRangeSpan? = nil,
            weekHasDroppedWorkspaceRows: Bool = false,
            localWorkspaceEvidenceComplete: Bool = true
        ) {
            self.today = today
            self.week = week
            self.month = month
            self.daily = daily
            self.time = time
            self.crossMonthDaily = crossMonthDaily
            self.todayStatus = todayStatus
            self.weekStatus = weekStatus
            self.monthStatus = monthStatus
            self.failedDateRanges = failedDateRanges
            self.workspaceDistinctPathsByName = workspaceDistinctPathsByName
            self.todayWorkspacePathsByName = todayWorkspacePathsByName ?? workspaceDistinctPathsByName
            self.weekWorkspacePathsByName = weekWorkspacePathsByName ?? workspaceDistinctPathsByName
            self.monthWorkspacePathsByName = monthWorkspacePathsByName ?? workspaceDistinctPathsByName
            self.coveredRange = coveredRange
            self.weekHasDroppedWorkspaceRows = weekHasDroppedWorkspaceRows
            self.localWorkspaceEvidenceComplete = localWorkspaceEvidenceComplete
        }
    }

    private struct HistoricalSourceData {
        let month: PeriodUsage
        let daily: [DailyUsage]?
        let time: TimeData?
        let status: SourceScanStatus
        let failedDateRanges: [DateRangeSpan]
        let workspaceDistinctPathsByName: [String: Set<String>]
        let coveredRange: DateRangeSpan?
        let localWorkspaceEvidenceComplete: Bool

        init(
            month: PeriodUsage,
            daily: [DailyUsage]?,
            time: TimeData?,
            status: SourceScanStatus = .complete,
            failedDateRanges: [DateRangeSpan] = [],
            workspaceDistinctPathsByName: [String: Set<String>] = [:],
            coveredRange: DateRangeSpan? = nil,
            localWorkspaceEvidenceComplete: Bool = true
        ) {
            self.month = month
            self.daily = daily
            self.time = time
            self.status = status
            self.failedDateRanges = failedDateRanges
            self.workspaceDistinctPathsByName = workspaceDistinctPathsByName
            self.coveredRange = coveredRange
            self.localWorkspaceEvidenceComplete = localWorkspaceEvidenceComplete
        }
    }

    private lazy var cacheDir: String = {
        let dir = cacheDirOverridePath ?? (AGYLocator.cacheDir(home: NSHomeDirectory()) as NSString).appendingPathComponent("snapshots")
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }()

    func currentCalendarIdentity(now: Date? = nil) -> ScanCalendarIdentity {
        ScanCalendarIdentity.make(now: now ?? nowProvider(), timeZone: timeZoneProvider())
    }

    var currentCalendarYear: Int { currentCalendarIdentity().year }

    private func calYear(_ d: Date? = nil) -> Int { currentCalendarIdentity(now: d).year }
    private func ymKey(_ y: Int, _ m: Int) -> String { String(format: "%04d-%02d", y, m) }
    private func assign<T: Equatable>(_ kp: ReferenceWritableKeyPath<UsageStore, T>, _ v: T) { if self[keyPath: kp] != v { self[keyPath: kp] = v } }

    func isCurrentMonth(year: Int, month: Int, now: Date? = nil) -> Bool {
        let cal = currentCalendarIdentity(now: now)
        return year == cal.year && month == cal.month
    }

    var isCurrentMonth: Bool { isCurrentMonth(year: viewingYear, month: viewingMonth) }
    var canRestorePreviousWallpaper: Bool { wallpaperState.canRestorePrevious }
    var archivedDayCount: Int { archive.dayCount(for: dataSources.enabledSources) }
    var viewingMonthCompactLabel: String { String(format: "%04d.%02d", viewingYear, viewingMonth) }
    var resolvedWeekMonday: Date? {
        if let sel = selectedWeekMonday { return sel }
        let cal = currentCalendarIdentity()
        if viewingYear == cal.year && viewingMonth == cal.month {
            return TimeLogic.date(fromDayKey: cal.weekStartDayKey) ?? TimeLogic.defaultWeekMonday(year: viewingYear, month: viewingMonth, today: nowProvider())
        }
        return TimeLogic.weeksOfMonth(year: viewingYear, month: viewingMonth).first
    }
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
        let activeScope: UsagePeriodScope = isCurrentMonth ? selectedPeriodScope : .month
        // Only classify as clean empty when the active scope completed cleanly with zero failures/partials (S2)!
        let bd = activeUsageAttribution(for: activeScope, isCurrentMonth: isCurrentMonth)
        guard bd.isComplete else { return false }
        let usage: PeriodUsage?
        let daily: [DailyUsage]?
        if isCurrentMonth {
            let b = effectiveCurrentMonthPhase.value
            usage = b.map { activeScope == .today ? $0.today : (activeScope == .week ? $0.week : $0.month) }
            daily = b?.dailyBreakdown
        } else {
            let b = effectiveHistoricalMonthPhase.value
            usage = b?.month
            daily = b?.dailyBreakdown
        }
        guard let usage else { return false }
        return usage.totalTokens == 0 && usage.cost == 0 && (daily?.isEmpty ?? true)
    }

    var activeTimeHasMergedOverlaps: Bool {
        activeTimeHasMergedOverlaps(for: timeRange)
    }

    var activeTimeHasEstimatedDuration: Bool {
        activeTimeHasEstimatedDuration(for: timeRange)
    }

    /// Returns time data scoped strictly to the requested `TimeRange` (P1-01):
    /// - `.month` uses ONLY target-month validated bundles (never faking 0h when all target-month sources failed).
    /// - `.week` allows adjacent-month observed days on a cross-month week even when the target month itself failed with zero target-month evidence.
    func activeTimeData(for range: TimeRange) -> TimeData? {
        let phaseTime = isCurrentMonth ? effectiveCurrentMonthPhase.value?.time : effectiveHistoricalMonthPhase.value?.time
        if let phaseTime { return phaseTime }
        guard range == .week else { return nil }
        let weekKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        guard !weekKeys.isEmpty else { return nil }
        if isCurrentMonth {
            guard effectiveCurrentMonthPhase.hasFailedWithoutValue,
                  let fb = currentMonthNeighborWeekFallback,
                  fb.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()),
                  weekKeys.contains(where: { fb.time.days[$0] != nil }) else { return nil }
            return fb.time
        } else {
            guard effectiveHistoricalMonthPhase.hasFailedWithoutValue,
                  let fb = historicalMonthNeighborWeekFallback,
                  fb.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)),
                  weekKeys.contains(where: { fb.time.days[$0] != nil }) else { return nil }
            return fb.time
        }
    }

    func activeTimeHasEstimatedDuration(for range: TimeRange) -> Bool {
        if isPreviewInjectedFixture && currentMonthResult == nil && historicalMonthResult == nil {
            return isCurrentMonth ? currentTimeHasEstimatedDuration : historicalTimeHasEstimatedDuration
        }
        switch range {
        case .year:
            return yearTimeProjection?.hasEstimatedDuration == true
        case .month:
            let prefix = ymKey(viewingYear, viewingMonth) + "-"
            let keys: Set<String>
            if isCurrentMonth {
                keys = (currentMonthResult.flatMap { $0.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) ? $0.timeEstimatedDayKeys : nil }) ?? []
            } else {
                keys = (historicalMonthResult.flatMap { $0.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) ? $0.timeEstimatedDayKeys : nil }) ?? []
            }
            return keys.contains { $0.hasPrefix(prefix) }
        case .week:
            let weekKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
            let keys: Set<String>
            if isCurrentMonth {
                if let res = currentMonthResult, res.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) {
                    keys = res.timeEstimatedDayKeys
                } else if let fb = currentMonthNeighborWeekFallback, fb.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) {
                    keys = fb.estimatedDayKeys
                } else {
                    keys = []
                }
            } else {
                if let res = historicalMonthResult, res.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                    keys = res.timeEstimatedDayKeys
                } else if let fb = historicalMonthNeighborWeekFallback, fb.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                    keys = fb.estimatedDayKeys
                } else {
                    keys = []
                }
            }
            return weekKeys.contains { keys.contains($0) }
        }
    }

    func activeTimeHasMergedOverlaps(for range: TimeRange) -> Bool {
        if isPreviewInjectedFixture && currentMonthResult == nil && historicalMonthResult == nil {
            return isCurrentMonth ? currentTimeHasMergedOverlaps : historicalTimeHasMergedOverlaps
        }
        switch range {
        case .year:
            return yearTimeProjection?.hasMergedOverlaps == true
        case .month:
            let prefix = ymKey(viewingYear, viewingMonth) + "-"
            let keys: Set<String>
            if isCurrentMonth {
                keys = (currentMonthResult.flatMap { $0.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) ? $0.timeOverlappedDayKeys : nil }) ?? []
            } else {
                keys = (historicalMonthResult.flatMap { $0.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) ? $0.timeOverlappedDayKeys : nil }) ?? []
            }
            return keys.contains { $0.hasPrefix(prefix) }
        case .week:
            let weekKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
            let keys: Set<String>
            if isCurrentMonth {
                if let res = currentMonthResult, res.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) {
                    keys = res.timeOverlappedDayKeys
                } else if let fb = currentMonthNeighborWeekFallback, fb.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) {
                    keys = fb.overlappedDayKeys
                } else {
                    keys = []
                }
            } else {
                if let res = historicalMonthResult, res.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                    keys = res.timeOverlappedDayKeys
                } else if let fb = historicalMonthNeighborWeekFallback, fb.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                    keys = fb.overlappedDayKeys
                } else {
                    keys = []
                }
            }
            return weekKeys.contains { keys.contains($0) }
        }
    }

    func activeTimeIsPartial(for range: TimeRange) -> Bool {
        switch range {
        case .year:
            return yearTimeProjection?.isComplete == false
        case .week:
            let weekKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
            let monthPrefix = ymKey(viewingYear, viewingMonth) + "-"
            let effSources = dataSources.effectiveUsageSources
            if isCurrentMonth {
                if let res = currentMonthResult, res.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) {
                    let rangeFailed = effSources.contains { src in
                        (res.failedTimeDateRangesBySource[src] ?? []).contains { $0.intersects(dayKeys: weekKeys) }
                    }
                    let inMonthDay = weekKeys.contains { $0.hasPrefix(monthPrefix) }
                    let targetMonthPartial = inMonthDay && (res.attributions[.month]?.isComplete == false)
                    return rangeFailed || targetMonthPartial
                }
                if let fb = currentMonthNeighborWeekFallback,
                   fb.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()),
                   weekKeys.contains(where: { fb.time.days[$0] != nil }) {
                    return true
                }
                return false
            }
            if let res = historicalMonthResult, res.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                let rangeFailed = effSources.contains { src in
                    (res.failedTimeDateRangesBySource[src] ?? []).contains { $0.intersects(dayKeys: weekKeys) }
                }
                let inMonthDay = weekKeys.contains { $0.hasPrefix(monthPrefix) }
                let targetMonthPartial = inMonthDay && (res.attribution.isComplete == false)
                return rangeFailed || targetMonthPartial
            }
            if let fb = historicalMonthNeighborWeekFallback,
               fb.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)),
               weekKeys.contains(where: { fb.time.days[$0] != nil }) {
                return true
            }
            return false
        case .month:
            if isCurrentMonth {
                guard let res = currentMonthResult, res.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) else { return false }
                return res.attributions[.month]?.isComplete == false
            }
            guard let res = historicalMonthResult, res.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) else { return false }
            return res.attribution.isComplete == false
        }
    }

    func activeDailyModelSources(isCurrentMonth current: Bool) -> [String: [String: Set<AgentSource>]] {
        if current {
            if let res = currentMonthResult, res.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()) {
                return res.dailyModelSources
            }
            return isPreviewInjectedFixture ? currentDailyModelSources : [:]
        } else {
            if let res = historicalMonthResult,
               res.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                return res.dailyModelSources
            }
            return isPreviewInjectedFixture ? historicalDailyModelSources : [:]
        }
    }

    private func expectedCurrentMonthIdentity(now: Date? = nil) -> MonthProjectionIdentity {
        let cal = currentCalendarIdentity(now: now)
        return MonthProjectionIdentity(
            year: cal.year,
            month: cal.month,
            effectiveSources: dataSources.effectiveUsageSources,
            enabledSources: dataSources.enabledSources,
            syncEnabled: syncState.isEnabled,
            excludedDeviceIds: syncExcludedDeviceIds,
            deviceScopeRevision: yearTimeRevisions.deviceScopeRevision,
            timeZoneId: cal.timeZoneId,
            dataRevision: monthDataRevision,
            calendarIdentity: cal
        )
    }

    private func expectedHistoricalMonthIdentity(year: Int, month: Int) -> MonthProjectionIdentity {
        MonthProjectionIdentity(
            year: year,
            month: month,
            effectiveSources: dataSources.effectiveUsageSources,
            enabledSources: dataSources.enabledSources,
            syncEnabled: syncState.isEnabled,
            excludedDeviceIds: syncExcludedDeviceIds,
            deviceScopeRevision: yearTimeRevisions.deviceScopeRevision,
            timeZoneId: currentTimeZoneId,
            dataRevision: monthDataRevision,
            calendarIdentity: nil
        )
    }

    private func unavailableBreakdown(for requested: Set<AgentSource>) -> UsageSourceBreakdown {
        UsageSourceBreakdown(
            requestedSources: requested,
            entries: AgentSource.allCases.filter(requested.contains).map {
                SourceUsageShare(source: $0, costUSD: 0, totalTokens: 0, isAvailable: false)
            },
            totalCostUSD: 0,
            totalTokens: 0,
            missingSources: requested
        )
    }

    /// Returns the conserved breakdown ONLY when backed by an identity-verified result (or preview fixture).
    /// NEVER infers a missing/stale bundle's source from the current filter.
    func activeUsageAttribution(for scope: UsagePeriodScope, isCurrentMonth current: Bool) -> UsageSourceBreakdown {
        let requested = dataSources.effectiveUsageSources
        if current {
            if let res = currentMonthResult,
               res.identity.isScopeCompatible(with: expectedCurrentMonthIdentity()),
               let hit = res.attributions[scope] {
                return hit
            }
            if isPreviewInjectedFixture, let hit = currentMonthAttributions[scope] { return hit }
            return unavailableBreakdown(for: requested)
        } else {
            if let res = historicalMonthResult,
               res.identity.isScopeCompatible(with: expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)) {
                return res.attribution
            }
            if isPreviewInjectedFixture, let hit = historicalMonthAttribution { return hit }
            return unavailableBreakdown(for: requested)
        }
    }

    // MARK: - Independent Specimen Request & Snapshot API (Zero Foreground Time Coupling)

    func captureSpecimenRequest(year: Int? = nil, month: Int? = nil, now: Date? = nil) -> SpecimenRequestKey {
        let effNow = now ?? nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: effNow)
        let cal = currentCalendarIdentity(now: effNow)
        let targetYear = year ?? viewingYear
        let targetMonth = month ?? viewingMonth
        return SpecimenRequestKey(
            year: targetYear,
            month: targetMonth,
            usageFilter: dataSources.usageFilter,
            effectiveSources: dataSources.effectiveUsageSources,
            enabledSources: dataSources.enabledSources,
            timeZoneId: cal.timeZoneId,
            syncEnabled: syncState.isEnabled,
            excludedDeviceIds: syncExcludedDeviceIds,
            monthDataRevision: monthDataRevision,
            yearDataRevision: yearTimeRevisions.yearDataRevision(for: targetYear),
            deviceScopeRevision: yearTimeRevisions.deviceScopeRevision,
            calendarDayKey: cal.localDayKey
        )
    }

    /// Registers an explicit Specimen target scope and initiates independent `.specimen` year loading
    /// WITHOUT mutating foreground `viewingTimeYear`, `yearLoadPhase`, `yearTimeDays`, or foreground waits.
    @discardableResult
    func prepareSpecimenExport(year: Int, month: Int) -> SpecimenRequestKey {
        let req = captureSpecimenRequest(year: year, month: month)
        assign(\.pendingSpecimenRequest, req)
        _ = requestSpecimenYearTime(for: req)
        return req
    }

    /// Synchronizes `pendingSpecimenRequest` whenever the Specimen host updates its active request scope (M5).
    func updateSpecimenRequest(_ request: SpecimenRequestKey) {
        assign(\.pendingSpecimenRequest, request)
    }

    private func isYearEntryWarmHit(
        _ entry: YearTimeCachedYear,
        effectiveSources: Set<AgentSource>,
        consumer: YearTimeConsumer,
        now: Date
    ) -> Bool {
        if consumer == .wallpaper {
            return entry.hasAllRequestedSources(dataSources.enabledSources)
        }
        let proj = YearTimeIntervalCache.project(entry: entry, effectiveSources: effectiveSources, consumer: consumer)
        if proj.isComplete { return true }
        if proj.isAllFailed { return false }
        let retryKey = "\(entry.key.year)|\(proj.identity.effectiveSourcesMask)|\(consumer.rawValue)"
        if let notBefore = yearPartialRetryNotBefore[retryKey], now < notBefore {
            return true
        }
        return false
    }

    @discardableResult
    func requestSpecimenYearTime(for request: SpecimenRequestKey, force: Bool = false) -> UInt64 {
        let now = nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: now)
        let clamped = SnapshotFreshnessPolicy.clampedYear(request.year, now: now)
        let cacheKey = currentYearCacheKey(year: clamped)
        let syncedRequest = request.withUpdatedRevisions(
            monthDataRevision: monthDataRevision,
            yearDataRevision: cacheKey.yearDataRev,
            deviceScopeRevision: cacheKey.deviceScopeRev
        )
        assign(\.pendingSpecimenRequest, syncedRequest)
        let authSnap = scanAuth.snapshot()
        let cachedEntry = yearTimeIntervalCache.entry(for: cacheKey)
        let cachedProjection = cachedEntry.map {
            YearTimeIntervalCache.project(entry: $0, effectiveSources: syncedRequest.effectiveSources, consumer: .specimen)
        }
        let hasUsableCache = cachedEntry.map {
            isYearEntryWarmHit($0, effectiveSources: syncedRequest.effectiveSources, consumer: .specimen, now: now)
        } ?? false
        let decision = yearCoordinator.request(
            consumer: .specimen,
            year: clamped,
            key: cacheKey,
            scanAuthEpoch: authSnap.epoch,
            force: force,
            hasUsableCache: hasUsableCache
        )
        switch decision {
        case .serveFromCache(let cancelled):
            cancelYearFlights(cancelled)
            if let proj = cachedProjection {
                assign(\.specimenYearProjection, proj)
                assign(\.specimenYearPhase, .loaded(proj.days))
                bumpSpecimenRevision()
            }
            return yearCoordinator.nextConsumerGeneration
        case .joinedInFlight(_, let gen, let cancelled):
            cancelYearFlights(cancelled)
            if let proj = cachedProjection, !proj.isAllFailed {
                assign(\.specimenYearProjection, proj)
                assign(\.specimenYearPhase, .loading(cached: proj.days))
            } else {
                assign(\.specimenYearProjection, nil)
                assign(\.specimenYearPhase, .loading(cached: nil))
            }
            bumpSpecimenRevision()
            return gen
        case .startFlight(let fid, let gen, let key, let cancelled):
            cancelYearFlights(cancelled)
            if let proj = cachedProjection, !proj.isAllFailed {
                assign(\.specimenYearProjection, proj)
                assign(\.specimenYearPhase, .loading(cached: proj.days))
            } else {
                assign(\.specimenYearProjection, nil)
                assign(\.specimenYearPhase, .loading(cached: nil))
            }
            bumpSpecimenRevision()
            startSharedYearScanFlight(flightId: fid, cacheKey: key, authSnap: authSnap)
            return gen
        }
    }

    func cancelSpecimenYearTime(generation: UInt64? = nil) {
        if let gen = generation, let cur = yearCoordinator.wait(for: .specimen), cur.generation != gen {
            return
        }
        let cancelled = yearCoordinator.cancel(consumer: .specimen)
        cancelYearFlights(cancelled)
        assign(\.pendingSpecimenRequest, nil)
        assign(\.specimenYearProjection, nil)
        assign(\.specimenYearPhase, .idle)
        bumpSpecimenRevision()
    }

    private func bumpSpecimenRevision() {
        specimenYearRevision &+= 1
    }

    /// Strictly scoped, zero-fallback snapshot for `SpecimenCardSnapshot` / `SpecimenExporter`.
    /// Historical months never fall back to current month; missing year data is never fabricated from month data;
    /// stale or mismatched identities stay `.loading` or `.missing` instead of misattributing old sources/dates.
    func specimenDataSnapshot(for request: SpecimenRequestKey, now: Date? = nil) -> SpecimenSourceData {
        let effNow = now ?? nowProvider()
        let cal = currentCalendarIdentity(now: effNow)
        let year = request.year
        let month = request.month
        let isCur = (year == cal.year && month == cal.month)
        let usageFilter = request.usageFilter
        let enabled = request.enabledSources
        let effective = request.effectiveSources
        let monthPrefix = ymKey(year, month) + "-"
        let yearPrefix = String(format: "%04d-", year)
        let weekMonday: Date? = {
            if viewingYear == year && viewingMonth == month { return resolvedWeekMonday }
            if isCur { return TimeLogic.date(fromDayKey: cal.weekStartDayKey) ?? TimeLogic.defaultWeekMonday(year: year, month: month, today: effNow) }
            return TimeLogic.weeksOfMonth(year: year, month: month).first
        }()
        let weekDayKeys = weekMonday.map(TimeLogic.weekDayKeys) ?? []

        let monthPeriod: PeriodUsage?
        let monthBreakdown: UsageSourceBreakdown?
        let monthCompleteness: SpecimenScopeCompleteness
        let monthAvailableSources: Set<AgentSource>
        let monthTimeData: TimeData?
        let monthEstKeys: Set<String>
        let monthOverlapKeys: Set<String>
        let monthRemoteCount: Int

        var producedMonthRev = request.monthDataRevision
        var producedYearRev = request.yearDataRevision
        var producedDeviceRev = request.deviceScopeRevision

        if isCur {
            let expectedId = expectedCurrentMonthIdentity(now: effNow)
            let curAuthEpoch = scanAuth.snapshot().epoch
            if let res = currentMonthResult,
               res.identity.isScopeCompatible(with: expectedId),
               res.identity.effectiveSources == effective,
               res.identity.enabledSources == enabled {
                let batchCoversScope = res.isPinnableCompletedBatch
                    && res.batchScanAuthEpoch == curAuthEpoch
                    && effective.isSubset(of: res.batchTerminalSources)
                if !batchCoversScope {
                    // Temporary restored disk snapshot OR stale-epoch / missing-source batch is NEVER pinnable by Specimen (P0-06 + M5)!
                    monthPeriod = nil
                    monthBreakdown = nil
                    monthTimeData = nil
                    monthAvailableSources = []
                    monthCompleteness = .loading
                    monthEstKeys = []
                    monthOverlapKeys = []
                    monthRemoteCount = 0
                } else {
                    let bd = res.attributions[.month]
                    monthPeriod = res.bundle.month
                    monthBreakdown = bd
                    monthTimeData = res.bundle.time
                    monthAvailableSources = bd?.availableSources ?? []
                    monthCompleteness = res.completenessByScope[.month] ?? ((bd?.isComplete == true) ? .complete : .partial)
                    monthEstKeys = res.timeEstimatedDayKeys.filter { $0.hasPrefix(monthPrefix) }
                    monthOverlapKeys = res.timeOverlappedDayKeys.filter { $0.hasPrefix(monthPrefix) }
                    monthRemoteCount = res.contributingRemoteDeviceIdsByScope[.month]?.count ?? 0
                    producedMonthRev = res.batchDataRevision > 0 ? res.batchDataRevision : res.identity.dataRevision
                    producedDeviceRev = res.identity.deviceScopeRevision
                }
            } else if isPreviewInjectedFixture, case .loaded(let b) = currentMonthLoadPhase {
                let bd = currentMonthAttributions[.month]
                monthPeriod = b.month
                monthBreakdown = bd
                monthTimeData = b.time
                monthAvailableSources = bd?.availableSources ?? effective
                monthCompleteness = (bd?.isComplete == false) ? .partial : .complete
                monthEstKeys = []
                monthOverlapKeys = []
                monthRemoteCount = bd?.contributingRemoteDeviceCount ?? 0
            } else if case .failed(_, cached: nil) = currentMonthLoadPhase, !refreshQueue.isInFlight {
                monthPeriod = nil
                monthBreakdown = nil
                monthTimeData = nil
                monthAvailableSources = []
                monthCompleteness = .missing
                monthEstKeys = []
                monthOverlapKeys = []
                monthRemoteCount = 0
            } else {
                monthPeriod = nil
                monthBreakdown = nil
                monthTimeData = nil
                monthAvailableSources = []
                monthCompleteness = .loading
                monthEstKeys = []
                monthOverlapKeys = []
                monthRemoteCount = 0
            }
        } else if viewingYear == year && viewingMonth == month {
            let expectedId = expectedHistoricalMonthIdentity(year: year, month: month)
            let curAuthEpoch = scanAuth.snapshot().epoch
            if let res = historicalMonthResult,
               res.identity.isScopeCompatible(with: expectedId),
               res.identity.effectiveSources == effective,
               res.identity.enabledSources == enabled {
                let batchCoversScope = res.isPinnableCompletedBatch
                    && res.batchScanAuthEpoch == curAuthEpoch
                    && effective.isSubset(of: res.batchTerminalSources)
                if !batchCoversScope {
                    monthPeriod = nil
                    monthBreakdown = nil
                    monthTimeData = nil
                    monthAvailableSources = []
                    monthCompleteness = .loading
                    monthEstKeys = []
                    monthOverlapKeys = []
                    monthRemoteCount = 0
                } else {
                    let bd = res.attribution
                    monthPeriod = res.bundle.month
                    monthBreakdown = bd
                    monthTimeData = res.bundle.time
                    monthAvailableSources = bd.availableSources
                    monthCompleteness = res.completeness
                    monthEstKeys = res.timeEstimatedDayKeys.filter { $0.hasPrefix(monthPrefix) }
                    monthOverlapKeys = res.timeOverlappedDayKeys.filter { $0.hasPrefix(monthPrefix) }
                    monthRemoteCount = res.contributingRemoteDeviceIds.count
                    producedMonthRev = res.batchDataRevision > 0 ? res.batchDataRevision : res.identity.dataRevision
                    producedDeviceRev = res.identity.deviceScopeRevision
                }
            } else if isPreviewInjectedFixture, case .loaded(let b) = historicalMonthLoadPhase {
                let bd = historicalMonthAttribution
                monthPeriod = b.month
                monthBreakdown = bd
                monthTimeData = b.time
                monthAvailableSources = bd?.availableSources ?? effective
                monthCompleteness = (bd?.isComplete == false) ? .partial : .complete
                monthEstKeys = []
                monthOverlapKeys = []
                monthRemoteCount = bd?.contributingRemoteDeviceCount ?? 0
            } else if case .failed(_, cached: nil) = historicalMonthLoadPhase,
                      historicalLoadGate.activeYearMonth != ymKey(year, month) {
                monthPeriod = nil
                monthBreakdown = nil
                monthTimeData = nil
                monthAvailableSources = []
                monthCompleteness = .missing
                monthEstKeys = []
                monthOverlapKeys = []
                monthRemoteCount = 0
            } else {
                monthPeriod = nil
                monthBreakdown = nil
                monthTimeData = nil
                monthAvailableSources = []
                monthCompleteness = .loading
                monthEstKeys = []
                monthOverlapKeys = []
                monthRemoteCount = 0
            }
        } else {
            monthPeriod = nil
            monthBreakdown = nil
            monthTimeData = nil
            monthAvailableSources = []
            monthCompleteness = .missing
            monthEstKeys = []
            monthOverlapKeys = []
            monthRemoteCount = 0
        }

        let yearDays: [String: Int]?
        let yearCompleteness: SpecimenScopeCompleteness
        let yearAvailableSources: Set<AgentSource>
        let yearEstKeys: Set<String>
        let yearOverlapKeys: Set<String>
        let yearRemoteCount: Int

        let yearKey = currentYearCacheKey(year: year)
        let expectedSpecIdentity = YearTimeProjectionIdentity(
            year: year,
            effectiveSourcesMask: request.effectiveSourcesMask,
            timeZoneId: yearKey.timeZoneId,
            yearDataRev: yearKey.yearDataRev,
            deviceScopeRev: yearKey.deviceScopeRev,
            consumer: .specimen
        )

        if let wait = yearCoordinator.wait(for: .specimen), wait.year == year {
            yearDays = nil
            yearCompleteness = .loading
            yearAvailableSources = []
            yearEstKeys = []
            yearOverlapKeys = []
            yearRemoteCount = 0
            producedYearRev = yearKey.yearDataRev
            producedDeviceRev = yearKey.deviceScopeRev
        } else if let cachedEntry = yearTimeIntervalCache.entry(for: yearKey) {
            let proj = YearTimeIntervalCache.project(entry: cachedEntry, effectiveSources: effective, consumer: .specimen)
            if proj.isAllFailed {
                yearDays = proj.days.isEmpty ? nil : proj.days
                yearCompleteness = proj.days.isEmpty ? .missing : .partial
            } else {
                yearDays = proj.days
                yearCompleteness = proj.isComplete ? .complete : .partial
            }
            yearAvailableSources = proj.availableSources
            yearEstKeys = proj.estimatedDayKeys.filter { $0.hasPrefix(yearPrefix) }
            yearOverlapKeys = proj.overlappedDayKeys.filter { $0.hasPrefix(yearPrefix) }
            yearRemoteCount = proj.contributingRemoteDeviceCount
            producedYearRev = cachedEntry.key.yearDataRev
            producedDeviceRev = cachedEntry.key.deviceScopeRev
        } else if let proj = specimenYearProjection, proj.identity == expectedSpecIdentity {
            if proj.isAllFailed {
                yearDays = proj.days.isEmpty ? nil : proj.days
                yearCompleteness = proj.days.isEmpty ? .missing : .partial
            } else {
                yearDays = proj.days
                yearCompleteness = proj.isComplete ? .complete : .partial
            }
            yearAvailableSources = proj.availableSources
            yearEstKeys = proj.estimatedDayKeys.filter { $0.hasPrefix(yearPrefix) }
            yearOverlapKeys = proj.overlappedDayKeys.filter { $0.hasPrefix(yearPrefix) }
            yearRemoteCount = proj.contributingRemoteDeviceCount
            producedYearRev = proj.identity.yearDataRev
            producedDeviceRev = proj.identity.deviceScopeRev
        } else if case .failed(_, cached: nil) = specimenYearPhase {
            yearDays = nil
            yearCompleteness = .missing
            yearAvailableSources = []
            yearEstKeys = []
            yearOverlapKeys = []
            yearRemoteCount = 0
            producedYearRev = yearKey.yearDataRev
            producedDeviceRev = yearKey.deviceScopeRev
        } else if isPreviewInjectedFixture, let proj = yearTimeProjection, proj.identity.year == year {
            yearDays = proj.days
            yearCompleteness = proj.isComplete ? .complete : .partial
            yearAvailableSources = proj.availableSources
            yearEstKeys = proj.estimatedDayKeys.filter { $0.hasPrefix(yearPrefix) }
            yearOverlapKeys = proj.overlappedDayKeys.filter { $0.hasPrefix(yearPrefix) }
            yearRemoteCount = proj.contributingRemoteDeviceCount
            producedYearRev = proj.identity.yearDataRev
            producedDeviceRev = proj.identity.deviceScopeRev
        } else if pendingSpecimenRequest?.year == year && yearKey.yearDataRev != request.yearDataRevision {
            // Year cache invalidated by a revision bump while awaiting — stay `.loading` until refreshed (M5)!
            yearDays = nil
            yearCompleteness = .loading
            yearAvailableSources = []
            yearEstKeys = []
            yearOverlapKeys = []
            yearRemoteCount = 0
            producedYearRev = yearKey.yearDataRev
            producedDeviceRev = yearKey.deviceScopeRev
        } else {
            yearDays = nil
            yearCompleteness = .missing
            yearAvailableSources = []
            yearEstKeys = []
            yearOverlapKeys = []
            yearRemoteCount = 0
            producedYearRev = yearKey.yearDataRev
            producedDeviceRev = yearKey.deviceScopeRev
        }

        // Tag returned snapshot with the ACTUAL revisions that produced its month & year data (M5).
        let producedRequestKey = request.withUpdatedRevisions(
            monthDataRevision: producedMonthRev,
            yearDataRevision: producedYearRev,
            deviceScopeRevision: producedDeviceRev
        )

        return SpecimenSourceData(
            requestKey: producedRequestKey,
            year: year,
            month: month,
            isCurrentMonth: isCur,
            usageFilter: usageFilter,
            enabledSources: enabled,
            effectiveSources: effective,
            monthAvailableSources: monthAvailableSources,
            yearAvailableSources: yearAvailableSources,
            timeZoneId: request.timeZoneId,
            syncEnabled: request.syncEnabled,
            monthContributingRemoteDeviceCount: monthRemoteCount,
            yearContributingRemoteDeviceCount: yearRemoteCount,
            hasRemoteDevices: monthRemoteCount > 0 || yearRemoteCount > 0,
            observedAt: effNow,
            monthPeriod: monthPeriod,
            monthBreakdown: monthBreakdown,
            monthCompleteness: monthCompleteness,
            monthTimeData: monthTimeData,
            monthTimeHasEstimatedDuration: !monthEstKeys.isEmpty || (isPreviewInjectedFixture && isCur && currentTimeHasEstimatedDuration),
            monthTimeHasMergedOverlaps: !monthOverlapKeys.isEmpty || (isPreviewInjectedFixture && isCur && currentTimeHasMergedOverlaps),
            monthTimeEstimatedDayKeys: monthEstKeys,
            monthTimeOverlappedDayKeys: monthOverlapKeys,
            yearDays: yearDays,
            yearCompleteness: yearCompleteness,
            yearTimeHasEstimatedDuration: !yearEstKeys.isEmpty,
            yearTimeHasMergedOverlaps: !yearOverlapKeys.isEmpty,
            yearTimeEstimatedDayKeys: yearEstKeys,
            yearTimeOverlappedDayKeys: yearOverlapKeys,
            weekDayKeys: weekDayKeys
        )
    }

    func specimenDataSnapshot(for year: Int, month: Int, now: Date? = nil) -> SpecimenSourceData {
        let req = captureSpecimenRequest(year: year, month: month, now: now)
        return specimenDataSnapshot(for: req, now: now)
    }

    var effectiveCurrentMonthPhase: LoadPhase<CurrentMonthBundle> {
        if isPreviewInjectedFixture, case .idle = currentMonthLoadPhase, let t = today, let w = week, let m = month {
            return .loaded(CurrentMonthBundle(today: t, week: w, month: m, dailyBreakdown: dailyBreakdown, time: currentTimeData))
        }
        if !isPreviewInjectedFixture, currentMonthLoadPhase.value != nil {
            let expected = expectedCurrentMonthIdentity()
            guard let res = currentMonthResult, res.identity.isScopeCompatible(with: expected) else {
                return .loading(cached: nil)
            }
        }
        return currentMonthLoadPhase
    }

    var effectiveHistoricalMonthPhase: LoadPhase<HistoricalMonthBundle> {
        if isPreviewInjectedFixture, case .idle = historicalMonthLoadPhase, let m = month {
            return .loaded(HistoricalMonthBundle(month: m, dailyBreakdown: dailyBreakdown, time: viewingTimeData))
        }
        if !isPreviewInjectedFixture, historicalMonthLoadPhase.value != nil {
            let expected = expectedHistoricalMonthIdentity(year: viewingYear, month: viewingMonth)
            guard let res = historicalMonthResult, res.identity.isScopeCompatible(with: expected) else {
                return .loading(cached: nil)
            }
        }
        return historicalMonthLoadPhase
    }

    var effectiveYearPhase: LoadPhase<[String: Int]> {
        if isPreviewInjectedFixture, (yearLoadPhase == .idle || yearLoadPhase == .loading(cached: nil)), let days = yearTimeDays {
            return .loaded(days)
        }
        if !isPreviewInjectedFixture, yearLoadPhase.value != nil {
            let expected = currentYearProjectionIdentity(year: viewingTimeYear, consumer: .foreground)
            guard let proj = yearTimeProjection, proj.identity == expected else {
                return .loading(cached: nil)
            }
        }
        return yearLoadPhase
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

    var activePlanRetryAt: Date? {
        var phases: [AgentSource: QuotaPhase<OAuthUsage>] = [:]
        for src in dataSources.orderedEnabledSources {
            phases[src] = effectiveQuotaPhase(for: src)
        }
        return PlanSummaryBuilder.earliestPendingRetryAt(
            orderedSources: dataSources.orderedEnabledSources,
            phases: phases
        )
    }

    var activePlanUpdatedAt: Date? {
        // A single footer timestamp must not overstate the freshness of older sources.
        planSourceSummaries().compactMap { $0.isSampleTimestampFallback ? nil : $0.updatedAt }.min()
    }

    func quotaBurnProjector(for source: AgentSource) -> QuotaBurnProjector {
        quotaBurnStore.projector(for: source)
    }

    func planSourceSummary(for source: AgentSource, now: Date = Date()) -> PlanSourceSummary {
        PlanSummaryBuilder.buildSourceSummary(
            source: source,
            phase: effectiveQuotaPhase(for: source).mapSnapshot { $0.asPlanQuotaSnapshot() },
            burnProjector: quotaBurnProjector(for: source),
            now: now
        )
    }

    func planSourceSummaries(now: Date = Date()) -> [PlanSourceSummary] {
        dataSources.orderedEnabledSources.map { planSourceSummary(for: $0, now: now) }
    }

    var activePlanLayoutBucket: PlanFlatLayoutBucket {
        let now = Date()
        return PlanFlatLayoutBucket(selection: dataSources) { source in
            let phase = effectiveQuotaPhase(for: source).mapSnapshot { $0.asPlanQuotaSnapshot() }
            let summary = PlanSummaryBuilder.buildSourceSummary(
                source: source, phase: phase, burnProjector: quotaBurnProjector(for: source), now: now
            )
            return PlanSummaryBuilder.detailLayoutBucket(for: summary, snapshot: phase.snapshot, visualMode: visualMode)
        }
    }

    var canDisplayMenuBarValue: Bool {
        canDisplayMenuBarValue(hasPreviouslyPublished: false)
    }

    func canDisplayMenuBarValue(hasPreviouslyPublished: Bool) -> Bool {
        let now = Date()
        let selectedSrc: AgentSource = dataSources.hasMultipleSources ? dataSources.selectedPlanSource : .antigravity
        let isExternalPlan = dataSources.hasMultipleSources && selectedSrc != .antigravity
        let hasQuotaForMetric: Bool = {
            if menuBarMetric == .followTab && selectedTab == .subscription {
                return planSourceSummary(for: selectedSrc, now: now).menuBarText != nil
            }
            return PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: planSourceSummary(for: .antigravity, now: now)) != nil
        }()
        return MenuBarAnchorState.shouldPublishMenuBarValue(
            metric: menuBarMetric,
            tabRawValue: selectedTab.rawValue,
            hasTodayData: today != nil,
            hasCurrentMonthData: currentMonthData != nil,
            hasSubscriptionQuota: hasQuotaForMetric,
            isExternalPlanSource: isExternalPlan,
            hasPreviouslyPublished: hasPreviouslyPublished
        )
    }

    var menuBarValue: String {
        let hasSettled = !isLoading
            || today != nil
            || currentMonthData != nil
            || subscriptionQuota != nil
            || sourceQuotaStates.values.contains { $0.snapshot != nil }
        return menuBarValue(hasPreviouslyPublished: hasSettled)
    }

    func menuBarValue(hasPreviouslyPublished: Bool) -> String {
        let now = Date()
        let placeholder = hasPreviouslyPublished ? "—" : "…"
        let sessionsText = { [sessionStore] in sessionStore.anyWaiting ? "▲\(sessionStore.liveCount)" : (sessionStore.anyBusy ? "▸\(sessionStore.liveCount)" : "\(sessionStore.liveCount)") }
        switch menuBarMetric {
        case .followTab:
            switch selectedTab {
            case .cost:         return currentMonthData.map { formatCost($0.cost) } ?? placeholder
            case .tokens:       return currentMonthData.map { formatTokensShort($0.totalTokens) } ?? placeholder
            case .subscription:
                let selectedSrc: AgentSource = dataSources.hasMultipleSources ? dataSources.selectedPlanSource : .antigravity
                let summary = planSourceSummary(for: selectedSrc, now: now)
                return PlanSummaryBuilder.menuBarValueForPlanTab(
                    selectedSource: selectedSrc,
                    summary: summary,
                    currentMonthCostText: currentMonthData.map { formatCost($0.cost) },
                    hasPreviouslyPublished: hasPreviouslyPublished
                )
            case .time:         return (currentMonthData != nil || currentTimeData != nil) ? TimeLogic.formatDurationShort(timeTodaySeconds) : placeholder
            case .session:      return sessionsText()
            }
        case .todayCost:    return (today ?? currentMonthData).map { formatCost($0.cost) } ?? placeholder
        case .quota5h:
            let agySummary = planSourceSummary(for: .antigravity, now: now)
            return PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: agySummary) ?? "—"
        case .liveSessions: return sessionsText()
        case .costAndQuota:
            let c = (today ?? currentMonthData).map { formatCost($0.cost) }
            let agySummary = planSourceSummary(for: .antigravity, now: now)
            return PlanSummaryBuilder.fixedCostAndQuotaMenuBarText(costText: c, agySummary: agySummary) ?? placeholder
        }
    }

    init(
        archiveOverride: UsageArchive? = nil,
        cacheDirOverride: String? = nil,
        nowProvider: (() -> Date)? = nil,
        timeZoneProvider: (() -> TimeZone)? = nil,
        enabledExternalSourcesOverride: [String]? = nil,
        archiveHistoryLocallyOverride: Bool? = nil,
        syncEnabledOverride: Bool? = nil,
        skipInitialSystemProbes: Bool = false
    ) {
        self.archive = archiveOverride ?? UsageArchive()
        self.cacheDirOverridePath = cacheDirOverride
        if let nowProvider { self.nowProvider = nowProvider }
        if let timeZoneProvider { self.timeZoneProvider = timeZoneProvider }
        let bootNow = self.nowProvider()
        let bootTZ = self.timeZoneProvider()
        let bootCal = ScanCalendarIdentity.make(now: bootNow, timeZone: bootTZ)
        self.lastObservedCalendar = bootCal

        let nav = MonthNavigationState(year: bootCal.year, month: bootCal.month, followingCurrentMonth: true)
        let ud = UserDefaults.standard
        monthNav = nav
        viewingYear = nav.viewingYear
        viewingMonth = nav.viewingMonth
        viewingTimeYear = nav.viewingYear
        let savedExternal = enabledExternalSourcesOverride ?? (ud.stringArray(forKey: Self.enabledExternalSourcesKey) ?? [])
        let initialSources = DataSourceSelectionState(externalRawValues: savedExternal)
        dataSources = initialSources
        self.scanAuth = ScanAuthorizationState(enabledSources: initialSources.enabledSources, timeZoneId: bootCal.timeZoneId)

        let savedSyncEnabled = syncEnabledOverride ?? ud.bool(forKey: Self.cloudSyncEnabledKey)
        let savedSyncDest = CloudSyncDestination.fromPersisted(
            kind: ud.string(forKey: Self.cloudSyncDestinationKindKey),
            customFolderPath: ud.string(forKey: Self.cloudSyncCustomFolderPathKey)
        )
        syncState = CloudSyncState(isEnabled: savedSyncEnabled, destination: savedSyncDest)
        func raw<T: RawRepresentable>(_ key: String) -> T? where T.RawValue == String { ud.string(forKey: key).flatMap(T.init(rawValue:)) }

        language = raw("appLanguage") ?? AppLanguage.fromSystem()
        if let archOv = archiveHistoryLocallyOverride {
            archiveHistoryLocally = archOv
        } else if ud.object(forKey: "archiveHistoryLocally") != nil {
            archiveHistoryLocally = ud.bool(forKey: "archiveHistoryLocally")
        }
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
        if !skipInitialSystemProbes, let d = ud.data(forKey: "craftPreferences"), let c = try? JSONDecoder().decode(CraftPreferences.self, from: d) {
            craftPreferences = c
        }
        wallpaperState = BlueprintWallpaperState(
            lastAppliedDateKey: craftPreferences.lastWallpaperDateKey,
            lastAppliedStyle: craftPreferences.lastWallpaperDateKey != nil ? craftPreferences.wallpaperStyle : nil,
            previousWallpaperPath: craftPreferences.previousWallpaperPath
        )
        sessionStore.setEnabledSources(dataSources.enabledSources)
        if !skipInitialSystemProbes {
            for src in dataSources.orderedEnabledSources {
                applyQuotaEvent(.tokenPresenceChanged(SubscriptionQuotaService.shared.hasQuotaCredential(for: src)), for: src)
            }
        }
        updateService.languageProvider = { [weak self] in self?.language ?? .en }
        self.enqueueScanWork = { [weak self] block in
            let item = DispatchWorkItem(block: block)
            self?.scannerQueue.async(execute: item)
            return item
        }
        if !skipInitialSystemProbes {
            tzObserver = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
                self?.handleTimeZoneChanged()
            }
        }
    }

    deinit {
        panelOpenStaggerWorkItem?.cancel()
        codexExpiryWorkItem?.cancel()
        if let tzObserver { NotificationCenter.default.removeObserver(tzObserver) }
        cancelAllPendingScanWorkItems()
    }

    private func syncViewingNavIfNeeded() {
        guard !isSyncingMonthNav else { return }
        monthNav.setViewing(year: viewingYear, month: viewingMonth, now: nowProvider())
        syncActiveLoadingFlag()
        syncCostDrillDownScope()
        invalidatePublishedGitOutcomes()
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
        invalidatePublishedGitOutcomes()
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

    /// Scope-bound Git outcomes for the active (month, period, effectiveSources, workspace-paths) scope (M6).
    /// Returns `[:]` immediately whenever published outcomes belong to a different source/filter/period/month/path set,
    /// so stale Git badges or $/commit from a prior scope can NEVER render during pending refreshes.
    var activeWorkspaceGitOutcomes: [String: WorkspaceGitOutcome] {
        guard !workspaceGitOutcomes.isEmpty,
              let publishedKey = publishedGitOutcomeScopeKey,
              let ctx = computeActiveGitOutcomeContext(),
              publishedKey == ctx.scopeKey else {
            return [:]
        }
        return workspaceGitOutcomes
    }

    private func invalidatePublishedGitOutcomes() {
        gitOutcomeGenBox.next()
        lastGitOutcomeRequestKey = nil
        lastGitOutcomeRangeKey = nil
        publishedGitOutcomeScopeKey = nil
        if !workspaceGitOutcomes.isEmpty { workspaceGitOutcomes = [:] }
    }

    private func computeActiveGitOutcomeContext(now: Date? = nil) -> (
        scopeKey: String,
        topWorkspaces: [WorkspaceUsage],
        window: GitOutcomeQueryWindow,
        localPathsByName: [String: Set<String>]
    )? {
        let effNow = now ?? nowProvider()
        let cal = currentCalendarIdentity(now: effNow)
        let todayKey = cal.localDayKey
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
        guard let usage else { return nil }
        let todayEntry: DailyUsage? = (activeScope == .today) ? daily?.first(where: { $0.dateString == todayKey }) : nil
        let topWorkspaces = Array((!usage.workspaces.isEmpty ? usage.workspaces : (todayEntry?.workspaces ?? [])).prefix(GitOutcomeService.maxWorkspaces))
        guard !topWorkspaces.isEmpty else { return nil }
        let window = GitOutcomeLogic.queryWindow(
            scope: activeScope,
            isCurrentMonth: isCurrentMonth,
            viewingYear: viewingYear,
            viewingMonth: viewingMonth,
            weekStart: currentWeekStartKey,
            now: effNow
        )
        let activeBreakdown = activeUsageAttribution(for: activeScope, isCurrentMonth: isCurrentMonth)
        let localPathsByName = activeBreakdown.localWorkspacePathsByName
        let wsKey = topWorkspaces.map { ws -> String in
            let paths = (localPathsByName[ws.name] ?? []).sorted().joined(separator: "\u{1E}")
            return "\(ws.name)=\(paths)"
        }.joined(separator: "\u{1F}")
        let monthTag = isCurrentMonth ? "cur:\(cal.yearMonthKey)" : "hist:\(ymKey(viewingYear, viewingMonth))"
        let scopeKey = "\(monthTag)|\(activeScope.rawValue)|\(window.rangeKey)|e\(dataSources.effectiveUsageSourcesMask)|en\(dataSources.enabledSourcesMask)|s\(syncState.isEnabled ? 1 : 0)|d\(yearTimeRevisions.deviceScopeRevision)|tz\(cal.timeZoneId)|\(wsKey)"
        return (scopeKey, topWorkspaces, window, localPathsByName)
    }

    func refreshGitOutcomesIfNeeded(force: Bool = false) {
        guard selectedTab == .cost, isPanelVisible || force else { return }
        guard let ctx = computeActiveGitOutcomeContext() else {
            invalidatePublishedGitOutcomes()
            return
        }
        let reqKey = ctx.scopeKey
        if !force && lastGitOutcomeRequestKey == reqKey {
            return
        }
        // Clear any prior scope's published Git outcomes IMMEDIATELY before launching the new query (M6)!
        if publishedGitOutcomeScopeKey != reqKey && !workspaceGitOutcomes.isEmpty {
            publishedGitOutcomeScopeKey = nil
            workspaceGitOutcomes = [:]
        }
        lastGitOutcomeRangeKey = ctx.window.rangeKey
        lastGitOutcomeRequestKey = reqKey
        let gen = gitOutcomeGenBox.next()
        let genBox = gitOutcomeGenBox
        let onComplete: ([String: WorkspaceGitOutcome]) -> Void = { [weak self] outcomes in
            guard let self = self, genBox.matches(gen) else { return }
            guard let liveCtx = self.computeActiveGitOutcomeContext(), liveCtx.scopeKey == reqKey else {
                if self.publishedGitOutcomeScopeKey != nil || !self.workspaceGitOutcomes.isEmpty {
                    self.publishedGitOutcomeScopeKey = nil
                    self.workspaceGitOutcomes = [:]
                }
                return
            }
            let prevUnverified = Set(self.activeWorkspaceGitOutcomes.values.filter { $0.isAmbiguousRepoName || ($0.isGitRepo && !$0.hasVerifiedMatchingRepoRoot) }.map(\.workspaceName))
            let nextUnverified = Set(outcomes.values.filter { $0.isAmbiguousRepoName || ($0.isGitRepo && !$0.hasVerifiedMatchingRepoRoot) }.map(\.workspaceName))
            self.publishedGitOutcomeScopeKey = reqKey
            if self.workspaceGitOutcomes != outcomes { self.workspaceGitOutcomes = outcomes }
            if prevUnverified != nextUnverified {
                if self.isCurrentMonth {
                    if let batch = self.currentMonthScanBatch, batch.calendarIdentity == self.currentCalendarIdentity() {
                        self.projectCurrentMonthFromMemory(persistRefreshGit: false)
                    }
                } else if let batch = self.historicalMonthScanBatch, batch.yearMonth == self.ymKey(self.viewingYear, self.viewingMonth) {
                    self.projectHistoricalMonth(year: self.viewingYear, month: self.viewingMonth, batch: batch, cached: nil)
                }
            }
        }
        if let fetcher = gitOutcomeFetcher {
            fetcher(ctx.topWorkspaces, ctx.window, ctx.localPathsByName, { genBox.matches(gen) }, onComplete)
        } else {
            gitOutcomeService.queryOutcomesAsync(
                workspaces: ctx.topWorkspaces,
                window: ctx.window,
                localPathsByName: ctx.localPathsByName,
                isCurrent: { genBox.matches(gen) },
                completion: onComplete
            )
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
        quotas: [AgentSource: QuotaPhase<OAuthUsage>]? = nil,
        currentAttributions: [UsagePeriodScope: UsageSourceBreakdown]? = nil,
        historicalAttribution: UsageSourceBreakdown? = nil,
        yearProjection: YearTimeProjection? = nil,
        currentTimeHasMergedOverlaps: Bool? = nil,
        currentTimeHasEstimatedDuration: Bool? = nil,
        currentDailyModelSources: [String: [String: Set<AgentSource>]]? = nil,
        historicalDailyModelSources: [String: [String: Set<AgentSource>]]? = nil
    ) {
        isPreviewInjectedFixture = true
        dataSources = state
        _ = scanAuth.advance(enabledSources: state.enabledSources, timeZoneId: currentTimeZoneId)
        sessionStore.setEnabledSources(state.enabledSources)
        if let hasLocalData { sourceHasLocalData = hasLocalData }
        if let quotas { sourceQuotaStates = quotas }
        if let currentAttributions { currentMonthAttributions = currentAttributions }
        if let historicalAttribution { self.historicalMonthAttribution = historicalAttribution }
        if let currentDailyModelSources { self.currentDailyModelSources = currentDailyModelSources }
        if let historicalDailyModelSources { self.historicalDailyModelSources = historicalDailyModelSources }
        if let yearProjection {
            self.yearTimeProjection = yearProjection
            self.yearTimeDays = yearProjection.days
            self.yearLoadPhase = .loaded(yearProjection.days)
            self.viewingTimeYear = yearProjection.identity.year
        }
        if let currentTimeHasMergedOverlaps { self.currentTimeHasMergedOverlaps = currentTimeHasMergedOverlaps }
        if let currentTimeHasEstimatedDuration { self.currentTimeHasEstimatedDuration = currentTimeHasEstimatedDuration }
    }

    private func dropHistoricalDisplayedState(to phase: LoadPhase<HistoricalMonthBundle> = .loading(cached: nil)) {
        historicalMonthScanBatch = nil
        historicalMonthNeighborWeekFallback = nil
        assign(\.historicalMonthResult, nil)
        assign(\.historicalMonthAttribution, nil)
        assign(\.historicalDailyModelSources, [:])
        assign(\.historicalTimeHasMergedOverlaps, false)
        assign(\.historicalTimeHasEstimatedDuration, false)
        assign(\.historicalMonthLoadPhase, phase)
        if !isCurrentMonth {
            setDisplayedMonthFields(today: nil, week: nil, month: nil, daily: nil, time: nil)
        }
        syncActiveLoadingFlag()
    }

    private func dropCurrentDisplayedState(to phase: LoadPhase<CurrentMonthBundle> = .loading(cached: nil)) {
        currentMonthNeighborWeekFallback = nil
        assign(\.currentMonthResult, nil)
        assign(\.currentMonthAttributions, [:])
        assign(\.currentDailyModelSources, [:])
        assign(\.currentTimeHasMergedOverlaps, false)
        assign(\.currentTimeHasEstimatedDuration, false)
        assign(\.currentMonthData, nil)
        assign(\.currentTimeData, nil)
        assign(\.timeTodaySeconds, 0)
        assign(\.currentMonthLoadPhase, phase)
        if isCurrentMonth {
            setDisplayedMonthFields(today: nil, week: nil, month: nil, daily: nil, time: nil)
        }
        syncActiveLoadingFlag()
    }

    private func dispatchDataSourceEvent(_ event: DataSourceSelectionEvent) {
        let now = nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: now)
        let prev = dataSources
        var next = dataSources
        let effects = DataSourceSelectionMachine.reduce(&next, event: event)
        if next.enabledSources != prev.enabledSources {
            // Advance thread-safe scan authorization epoch and cancel queued scans BEFORE publishing new sources.
            _ = scanAuth.advance(enabledSources: next.enabledSources, timeZoneId: currentTimeZoneId)
            cancelAllPendingScanWorkItems()
            syncExportGeneration.next()
            archiveSweepGate.reset()
        }
        if next != prev { dataSources = next }
        if !hasPlanTabSurface && selectedTab == .subscription { selectedTab = .cost }

        var reloadedSources = false
        for effect in effects {
            switch effect {
            case .persistExternalSources(let raws):
                UserDefaults.standard.set(raws, forKey: Self.enabledExternalSourcesKey)
            case .reloadSources(let enabled):
                reloadedSources = true
                invalidatePublishedGitOutcomes()
                sessionStore.setEnabledSources(enabled)
                reconcileDisabledSourceState(enabled: enabled)
                lastScanFingerprintCache = nil
                monthDataRevision &+= 1
                yearTimeIntervalCache.purgeDisabledSources(enabledSources: enabled)
                bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: true)
                historicalLoadGate.invalidate()
                // Synchronously drop incompatible historical cached bundle before reloading (P0-01).
                dropHistoricalDisplayedState(to: isCurrentMonth ? .idle : .loading(cached: nil))
                collapseDrillDown()
                if let batch = currentMonthScanBatch,
                   batch.calendarIdentity == currentCalendarIdentity(now: now),
                   !batch.bySource.isEmpty {
                    // Only retain already-authorized sources if effective scope is still satisfied; else drop to loading.
                    let allEffectivePresent = dataSources.effectiveUsageSources.allSatisfy { batch.bySource[$0] != nil }
                    if allEffectivePresent {
                        projectCurrentMonthFromMemory(now: now)
                    } else {
                        dropCurrentDisplayedState(to: .loading(cached: nil))
                    }
                } else {
                    currentMonthScanBatch = nil
                    dropCurrentDisplayedState(to: .loading(cached: nil))
                }
                // Single coalesced refresh (no duplicate `loadYearTime(force: true)` before `refresh(force: true)`!).
                refresh(force: true)
            }
        }

        if !reloadedSources && next.usageFilter != prev.usageFilter {
            collapseDrillDown()
            invalidatePublishedGitOutcomes()
            if let batch = currentMonthScanBatch, batch.calendarIdentity == currentCalendarIdentity(now: now) {
                // Always re-project current month so MenuBar (currentMonthData + timeTodaySeconds)
                // never retains the previous source even while viewing a historical month.
                projectCurrentMonthFromMemory(now: now)
            } else if currentMonthResult != nil {
                dropCurrentDisplayedState(to: .loading(cached: nil))
            }
            if !isCurrentMonth {
                projectHistoricalMonthFromMemoryOrArchive(yearMonth: ymKey(viewingYear, viewingMonth))
            }
            reprojectYearTimeForFilterChange()
            if selectedTab == .cost && isPanelVisible {
                refreshGitOutcomesIfNeeded(force: false)
            }
            bumpSpecimenRevision()
        }

        if !next.isEnabled(.codex) && isPlanAuthDisclosureExpanded {
            isPlanAuthDisclosureExpanded = false
        }

        if next.enabledSources != prev.enabledSources {
            syncActiveLoadingFlag()
        }
    }

    private func reconcileDisabledSourceState(enabled: Set<AgentSource>) {
        let svc = SubscriptionQuotaService.shared
        for src in AgentSource.allCases where src != .antigravity && !enabled.contains(src) {
            svc.invalidateSource(src, reason: .sourceDisabled)
            sourceQuotaFetchGens[src, default: QuotaFetchGenerationState()].invalidate()
            if sourceQuotaStates[src] != nil { sourceQuotaStates.removeValue(forKey: src) }
            currentMonthScanBatch?.bySource.removeValue(forKey: src)
            currentMonthScanBatch?.completedSources.remove(src)
            currentMonthScanBatch?.failedSources.remove(src)
            lastKnownLocalTimeDaysBySource.removeValue(forKey: src)
            if sourceHasLocalData[src] != nil { sourceHasLocalData.removeValue(forKey: src) }
        }
        yearTimeIntervalCache.purgeDisabledSources(enabledSources: enabled)
        quotaBurnStore.pruneDisabledSources(enabled)
        scheduleCodexExpiryCheckIfNeeded(forceFlushPastDeadline: false)
        for src in dataSources.orderedEnabledSources where src != .antigravity && sourceQuotaStates[src] == nil {
            applyQuotaEvent(.tokenPresenceChanged(svc.hasQuotaCredential(for: src)), for: src)
        }
    }

    private func clearBurnTracks(for source: AgentSource) {
        quotaBurnStore.clear(source: source)
    }

    private func flushCodexExpiryTick(at tickNow: Date) {
        if let snap = effectiveQuotaPhase(for: .codex).snapshot, snap.codex != nil {
            quotaBurnStore.record(snapshot: snap.asPlanQuotaSnapshot(), for: .codex, at: tickNow)
        }
        quotaClockRevision &+= 1
    }

    private func scheduleCodexExpiryCheckIfNeeded(now: Date = Date(), forceFlushPastDeadline: Bool = false) {
        guard dataSources.isEnabled(.codex),
              let codex = effectiveQuotaPhase(for: .codex).snapshot?.codex else {
            codexExpiryWorkItem?.cancel()
            codexExpiryWorkItem = nil
            scheduledCodexExpiryDeadline = nil
            return
        }

        // Flush any already-crossed scheduled deadline before picking the next future reset (P1-4).
        if let pending = scheduledCodexExpiryDeadline, pending <= now {
            scheduledCodexExpiryDeadline = nil
            codexExpiryWorkItem?.cancel()
            codexExpiryWorkItem = nil
            flushCodexExpiryTick(at: now)
        } else if forceFlushPastDeadline {
            let hasExpiredWindow = codex.windows.contains { $0.observation(at: now) == .staleExpired }
            if hasExpiredWindow {
                flushCodexExpiryTick(at: now)
            }
        }

        let nextDeadline = codex.windows.compactMap(\.resetAt).filter { $0 > now }.min()
        if codexExpiryWorkItem != nil && scheduledCodexExpiryDeadline == nextDeadline && !forceFlushPastDeadline {
            return
        }

        codexExpiryWorkItem?.cancel()
        codexExpiryWorkItem = nil
        scheduledCodexExpiryDeadline = nextDeadline

        guard let earliest = nextDeadline else { return }
        let rawDelay = earliest.timeIntervalSince(now) + 0.25
        guard rawDelay.isFinite else {
            scheduledCodexExpiryDeadline = nil
            return
        }
        // Cap single dispatch span to 7 days to avoid overflow on far-future timestamps (P0-8).
        let delay = min(7.0 * 86_400.0, max(0.25, rawDelay))
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.codexExpiryWorkItem = nil
            let tickNow = Date()
            if tickNow >= earliest {
                self.scheduledCodexExpiryDeadline = nil
                self.flushCodexExpiryTick(at: tickNow)
            } else {
                self.scheduledCodexExpiryDeadline = nil
            }
            self.scheduleCodexExpiryCheckIfNeeded(now: tickNow)
        }
        codexExpiryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Updates, Quota & Preferences

    func startUpdateChecking() { updateService.start() }
    func stopUpdateChecking() { updateService.stop() }
    func handleSystemWakeForUpdates() { updateService.handleWake() }
    func handleSystemWakeForQuota(now: Date = Date()) {
        reconcileQuotaCooldown(now: now)
        scheduleCodexExpiryCheckIfNeeded(now: now, forceFlushPastDeadline: true)
    }
    func checkForUpdatesManually() { updateService.checkForUpdatesManually() }
    func reconcileQuotaCooldown(now: Date = Date()) {
        for src in dataSources.orderedEnabledSources {
            applyQuotaEvent(.cooldownExpired(now: now), for: src)
        }
    }

    func activeTopologyDriver(for source: AgentSource) -> ActiveTopologyDriver {
        // Pool-level topology attribution is unproven across harnesses; avoid cross-source Swarm tags on quota ETA badges.
        _ = source
        return .idle
    }

    func quotaBurnProjection(for source: AgentSource, trackKey: String, now: Date = Date()) -> QuotaBurnProjection? {
        quotaBurnStore.projection(for: source, trackKey: trackKey, now: now)
    }

    func recordLiveQuotaBurnSamples(_ usage: OAuthUsage, for source: AgentSource = .antigravity, at timestamp: Date = Date()) {
        quotaBurnStore.record(snapshot: usage.asPlanQuotaSnapshot(), for: source, at: timestamp)
    }

    private func applyQuotaEvent(
        _ event: QuotaStateEvent<OAuthUsage>,
        for source: AgentSource = .antigravity,
        observedIdentity: PlanAccountIdentity? = nil
    ) {
        let original = source == .antigravity ? quotaState : (sourceQuotaStates[source] ?? .noAccount)
        var current = original
        if let id = observedIdentity, quotaBurnStore.reconcileAccountBoundary(source: source, identity: id) {
            current = QuotaStateReducer.phaseAfterAccountBoundaryChange(current)
        }
        let next = QuotaStateReducer.reduce(current, event: event)
        if next == .noAccount {
            sourceQuotaFetchGens[source, default: QuotaFetchGenerationState()].invalidate()
            clearBurnTracks(for: source)
        } else if case .fetchFailed(let err, _, _) = event, err == .unauthorized {
            quotaBurnStore.handleUnauthorized(source: source)
        } else if case .fetched(let q, let src, let at, let notice) = event {
            let planSnap = q.asPlanQuotaSnapshot()
            if case .staleError(.unauthorized) = notice {
                quotaBurnStore.handleUnauthorized(source: source)
            } else if src == .live && !q.isOfflineCached {
                // A cached Codex fetch can straddle resets_at. Gate against the receipt time,
                // while recordCodex uses the log timestamp for the actual burn sample.
                quotaBurnStore.record(snapshot: planSnap, for: source, at: source == .codex ? Date() : at)
            } else {
                // Reconcile account boundary even on offline snapshots so stale tracks from a prior account are purged (P0-3).
                quotaBurnStore.reconcileAccountBoundary(source: source, identity: planSnap.accountIdentity(for: source))
            }
        }
        if sourceQuotaStates[source] != next {
            sourceQuotaStates[source] = next
        }
        if source == .codex && next != original {
            if isPlanAuthDisclosureExpanded {
                let before = original.snapshot?.codex
                let after = next.snapshot?.codex
                if before?.accountEmail != after?.accountEmail || before?.authPlanTier != after?.authPlanTier {
                    isPlanAuthDisclosureExpanded = false
                }
            }
            scheduleCodexExpiryCheckIfNeeded()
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
        case .subscription:                  active = dataSources.orderedEnabledSources.contains { effectiveQuotaPhase(for: $0).isLoading }
        case .session:                       active = false
        case .time where timeRange == .year: active = yearLoadPhase.isLoading
        case .time, .cost, .tokens:          active = isCurrentMonth ? currentMonthLoadPhase.isLoading : historicalMonthLoadPhase.isLoading
        }
        assign(\.isLoading, active)
    }

    // Evaluate the current enabled set at dispatch time, including a panel reopened on Plan.
    private func refreshPlanOnEntry() {
        guard selectedTab == .subscription, !isPreviewInjectedFixture else { return }
        let service = SubscriptionQuotaService.shared
        for source in dataSources.orderedEnabledSources {
            guard QuotaStateReducer.shouldAutoRefreshOnTabEntry(
                phase: effectiveQuotaPhase(for: source),
                cooldownUntil: service.rateLimitCooldownUntil(for: source),
                now: Date(),
                minFreshInterval: QuotaStateReducer.defaultTabEntryFreshIntervals[source] ?? 30
            ) else { continue }
            refreshQuota(for: source, force: false, bypassCache: true)
        }
    }

    func refreshQuota(force: Bool = false) {
        for src in dataSources.orderedEnabledSources {
            refreshQuota(for: src, force: force)
        }
    }

    func refreshQuota(for source: AgentSource, force: Bool = false, bypassCache: Bool = false) {
        guard dataSources.isEnabled(source) else { return }
        let svc = SubscriptionQuotaService.shared
        let hasCred = force ? svc.probeQuotaCredentialNow(for: source) : svc.hasQuotaCredential(for: source)
        guard hasCred else {
            // Only advance authorization epoch on a confirmed logout transition (not repeated checks while
            // already `.noAccount`), and preserve the new epoch's negative presence cache (R2 P0-4, R3 P1-2).
            let hasActiveFetch = sourceQuotaFetchGens[source]?.hasActiveFetch == true
            if QuotaStateReducer.isConfirmedLogoutTransition(phase: effectiveQuotaPhase(for: source), hasActiveFetch: hasActiveFetch) {
                svc.invalidateSource(source, reason: .confirmedLogout)
                sourceQuotaFetchGens[source, default: QuotaFetchGenerationState()].invalidate()
                applyQuotaEvent(.tokenPresenceChanged(false), for: source)
            }
            return
        }
        var genState = sourceQuotaFetchGens[source] ?? QuotaFetchGenerationState()
        // Never let a weaker normal refresh bump UI generation and swallow an in-flight refresh (R2 P0-5).
        if genState.shouldCoalesceIntoActiveFetch(force: force, bypassCache: bypassCache) {
            return
        }
        let authEpoch = svc.authorizationEpoch(for: source)
        applyQuotaEvent(.tokenPresenceChanged(true), for: source)
        let gen = genState.beginFetch(force: force)
        sourceQuotaFetchGens[source] = genState
        applyQuotaEvent(.beginFetch, for: source)
        svc.fetch(source: source, forceRefresh: force, bypassCache: bypassCache, authorizationEpoch: authEpoch) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                var curGen = self.sourceQuotaFetchGens[source] ?? QuotaFetchGenerationState()
                guard curGen.complete(gen) else { return }
                self.sourceQuotaFetchGens[source] = curGen
                guard self.dataSources.isEnabled(source),
                      svc.authorizationEpoch(for: source) == authEpoch else { return }
                let now = Date()
                switch result {
                case .success(let q):
                    self.applyQuotaEvent(.fetched(q, source: q.isOfflineCached ? .offlineCache : .live, at: svc.lastSuccessAt(for: source) ?? now, notice: .none), for: source)
                case .liveWithNotice(let q, let err, let retryAt):
                    self.applyQuotaEvent(.fetched(q, source: .live, at: svc.lastSuccessAt(for: source) ?? now, notice: err == .rateLimited ? .rateLimited(retryAt: retryAt) : .staleError(err)), for: source)
                case .fallbackWithNotice(let q, let err, let retryAt):
                    self.applyQuotaEvent(.fetched(q, source: .offlineCache, at: svc.lastSuccessAt(for: source) ?? now, notice: err == .rateLimited ? .rateLimited(retryAt: retryAt) : .staleError(err)), for: source)
                case .noToken:
                    svc.invalidateSource(source, reason: .confirmedLogout)
                    curGen.invalidate()
                    self.sourceQuotaFetchGens[source] = curGen
                    self.applyQuotaEvent(.tokenPresenceChanged(false), for: source)
                case .unauthorized(let id):
                    self.applyQuotaEvent(.fetchFailed(.unauthorized, retryAt: nil, at: now), for: source, observedIdentity: id)
                case .rateLimited(let id):
                    self.applyQuotaEvent(.fetchFailed(.rateLimited, retryAt: svc.rateLimitCooldownUntil(for: source), at: now), for: source, observedIdentity: id)
                case .networkFailure(let id):
                    self.applyQuotaEvent(.fetchFailed(.networkFailure, retryAt: nil, at: now), for: source, observedIdentity: id)
                case .decodeFailure(let id):
                    self.applyQuotaEvent(.fetchFailed(.decodeFailure, retryAt: nil, at: now), for: source, observedIdentity: id)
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

    private var currentTimeZoneId: String {
        NativeScannerLogic.timeZoneStamp(for: timeZoneProvider())
    }

    private func currentYearCacheKey(year: Int) -> YearTimeCacheKey {
        YearTimeCacheKey(
            year: year,
            enabledSourcesMask: dataSources.enabledSourcesMask,
            timeZoneId: currentTimeZoneId,
            yearDataRev: yearTimeRevisions.yearDataRevision(for: year),
            deviceScopeRev: yearTimeRevisions.deviceScopeRevision
        )
    }

    private func currentYearProjectionIdentity(year: Int, consumer: YearTimeConsumer = .foreground) -> YearTimeProjectionIdentity {
        let mask = (consumer == .wallpaper) ? dataSources.enabledSourcesMask : dataSources.effectiveUsageSourcesMask
        return YearTimeProjectionIdentity(
            year: year,
            effectiveSourcesMask: mask,
            timeZoneId: currentTimeZoneId,
            yearDataRev: yearTimeRevisions.yearDataRevision(for: year),
            deviceScopeRev: yearTimeRevisions.deviceScopeRevision,
            consumer: consumer
        )
    }

    private func currentWallpaperApplyIdentity(year: Int, localDayKey: String) -> WallpaperApplyIdentity {
        WallpaperApplyIdentity(
            year: year,
            enabledSourcesMask: dataSources.enabledSourcesMask,
            timeZoneId: currentTimeZoneId,
            deviceScopeRev: yearTimeRevisions.deviceScopeRevision,
            yearDataRev: yearTimeRevisions.yearDataRevision(for: year),
            localDayKey: localDayKey
        )
    }

    @discardableResult
    private func enqueueTrackedScanWork(_ block: @escaping () -> Void) -> (id: UInt64, item: DispatchWorkItem) {
        nextScanWorkId &+= 1
        let id = nextScanWorkId
        let item = enqueueScanWork { [weak self] in
            block()
            self?.dispatchToMain { [weak self] in
                self?.pendingScanWorkItems.removeValue(forKey: id)
            }
        }
        pendingScanWorkItems[id] = item
        return (id, item)
    }

    private func cancelAllPendingScanWorkItems() {
        for item in pendingScanWorkItems.values { item.cancel() }
        pendingScanWorkItems.removeAll()
        for item in inFlightYearWorkItems.values { item.cancel() }
        inFlightYearWorkItems.removeAll()
        // Explicitly clear & bump generations on MainActor gates so cancelled work items NEVER deadlock the queue (M1)!
        _ = refreshQueue.cancelInFlight(requeueFollowUp: false, force: false)
        archiveSweepGate.reset()
        historicalLoadGate.invalidate()
    }

    private func cancelYearFlights(_ flightIds: [UInt64]) {
        for fid in flightIds {
            if let item = inFlightYearWorkItems.removeValue(forKey: fid) {
                item.cancel()
            }
        }
    }

    /// Re-buckets remote peer time entries onto the viewer's `targetTimeZoneId` via the unified UTC timeline
    /// BEFORE filtering by `dayFilter`, preserving v7 `timeIsEstimated` flags into projections (P0-02 + P1-04 + S3).
    /// When `targetMonthPrefix` (e.g. `"2026-12-"`) is provided, `targetMonthDeviceIds` contains ONLY devices whose
    /// re-bucketed viewer-TZ days land inside that month (never raw stored-day-key membership).
    private func remoteTimeDayMaps(
        remoteDevices: [String: UsageArchiveData],
        source: AgentSource,
        excludingDeviceIds: Set<String>,
        targetTimeZoneId: String? = nil,
        targetMonthPrefix: String? = nil,
        dayFilter: (String) -> Bool
    ) -> (maps: [[String: DayTimeUsage]], deviceIds: Set<String>, targetMonthDeviceIds: Set<String>, estimatedDayKeys: Set<String>) {
        let tzId = targetTimeZoneId ?? currentTimeZoneId
        var out: [[String: DayTimeUsage]] = []
        var ids = Set<String>()
        var targetMonthIds = Set<String>()
        var estKeys = Set<String>()
        for deviceId in remoteDevices.keys.sorted() where !excludingDeviceIds.contains(deviceId) {
            guard let shard = remoteDevices[deviceId] else { continue }
            let detailed = UsageArchiveLogic.archivedDayTimeEntries(shard, source: source)
            guard !detailed.isEmpty else { continue }
            let rebucketed = withoutActuallyEscaping(dayFilter) { filter in
                ExternalParsersLogic.rebucketTimeEntries(
                    detailed,
                    intoTimeZoneId: tzId,
                    dayFilter: filter
                )
            }
            if !rebucketed.days.isEmpty {
                out.append(rebucketed.days)
                ids.insert(deviceId)
                if let mp = targetMonthPrefix,
                   rebucketed.days.keys.contains(where: { $0.hasPrefix(mp) }) {
                    targetMonthIds.insert(deviceId)
                }
                estKeys.formUnion(rebucketed.estimatedDayKeys)
            }
        }
        return (out, ids, targetMonthIds, estKeys)
    }

    private func localArchivedYearDaysDetailed(year: Int, source: AgentSource) -> [String: ArchivedDayTimeEntry] {
        archive.readYearTimeDaysDetailedPadded(source: source, year: year)
    }

    /// ALL-enabled-sources current-month time days strictly for Blueprint Wallpaper isolation (never affected by `usageFilter`),
    /// using the exact timezone-aware unified local scan-vs-archive selection rule.
    private func currentAllEnabledTimeDays(year: Int) -> [String: DayTimeUsage] {
        let prefix = String(format: "%04d-", year)
        let enabled = dataSources.orderedEnabledSources
        var contributions: [[String: DayTimeUsage]] = []
        let includeRemote = syncState.isEnabled && archive.hasRemoteDeviceData
        let remoteDevices = includeRemote ? archive.remoteDeviceShardsSnapshot() : [:]
        let excluded = syncExcludedDeviceIds
        let tzId = currentTimeZoneId
        let currentBySource = currentMonthScanBatch?.bySource ?? [:]
        for src in enabled {
            let scanned = currentBySource[src]?.time?.days
            let scanStatus = currentBySource[src]?.monthStatus ?? .complete
            let partialDays = Self.expandDateRangeSpans(currentBySource[src]?.failedDateRanges ?? [])
            let archived: [String: ArchivedDayTimeEntry]? = archiveHistoryLocally ? localArchivedYearDaysDetailed(year: year, source: src) : nil
            let localSelected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                scanned: scanned,
                archived: archived,
                currentTimeZoneId: tzId,
                scanStatus: scanStatus,
                partialDayKeys: partialDays,
                dayFilter: { $0.hasPrefix(prefix) }
            ).days
            if !localSelected.isEmpty {
                contributions.append(localSelected)
            }
            if includeRemote {
                let remotes = remoteTimeDayMaps(
                    remoteDevices: remoteDevices,
                    source: src,
                    excludingDeviceIds: excluded,
                    targetTimeZoneId: tzId,
                    dayFilter: { $0.hasPrefix(prefix) }
                )
                contributions.append(contentsOf: remotes.maps)
            }
        }
        return ExternalParsersLogic.combineAttributedTimeDays(contributions, dayFilter: { $0.hasPrefix(prefix) }).days
    }

    /// Strict completeness check for Blueprint Wallpaper: requires EVERY enabled source to be `.available`.
    private func hasCompleteWallpaperYearCache(year: Int) -> Bool {
        guard let entry = yearTimeIntervalCache.entry(for: currentYearCacheKey(year: year)) else { return false }
        return entry.hasAllRequestedSources(dataSources.enabledSources)
    }

    private func fireWallpaper(_ build: (String, BlueprintWallpaperStyle, Bool, Double) -> BlueprintWallpaperEvent) {
        let now = nowProvider()
        let cal = currentCalendarIdentity(now: now)
        let hasCache = hasCompleteWallpaperYearCache(year: cal.year)
        dispatchWallpaperEvent(build(cal.localDayKey, craftPreferences.wallpaperStyle, hasCache, now.timeIntervalSince1970))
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

    @discardableResult
    func reconcileClockAndTimeZoneIfNeeded(now: Date? = nil) -> Bool {
        let effNow = now ?? nowProvider()
        let nextCal = currentCalendarIdentity(now: effNow)
        let prevCal = lastObservedCalendar
        guard nextCal != prevCal else { return false }
        lastObservedCalendar = nextCal
        invalidatePublishedGitOutcomes()

        if nextCal.timeZoneId != prevCal.timeZoneId {
            _ = scanAuth.advance(enabledSources: dataSources.enabledSources, timeZoneId: nextCal.timeZoneId)
            cancelAllPendingScanWorkItems()
            lastScanFingerprintCache = nil
            currentMonthScanBatch = nil
            lastKnownLocalTimeDaysBySource.removeAll()
            yearPartialRetryNotBefore.removeAll()
            monthDataRevision &+= 1
            if monthNav.followingCurrentMonth && (monthNav.viewingYear != nextCal.year || monthNav.viewingMonth != nextCal.month) {
                monthNav = MonthNavigationState(year: nextCal.year, month: nextCal.month, followingCurrentMonth: true)
                syncMonthNavToPublished()
            }
            dropCurrentDisplayedState(to: .loading(cached: nil))
            dropHistoricalDisplayedState(to: isCurrentMonth ? .idle : .loading(cached: nil))
            yearTimeIntervalCache.removeAll()
            bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: true)
            migrateAwaitingWallpaperAcrossYearIfNeeded(nextCal: nextCal, now: effNow)
            return true
        }

        if nextCal.year != prevCal.year || nextCal.month != prevCal.month {
            lastScanFingerprintCache = nil
            currentMonthScanBatch = nil
            monthDataRevision &+= 1
            if monthNav.followingCurrentMonth {
                monthNav = MonthNavigationState(year: nextCal.year, month: nextCal.month, followingCurrentMonth: true)
                syncMonthNavToPublished()
            }
            dropCurrentDisplayedState(to: .loading(cached: nil))
            let affected: Set<Int> = [prevCal.year, nextCal.year]
            yearTimeRevisions.bumpYears(affected)
            yearTimeDataRevision &+= 1
            for y in affected { yearTimeIntervalCache.removeYear(y) }
            reconcileYearConsumersAfterInvalidation(affectedYears: affected)
            if nextCal.year != prevCal.year {
                migrateAwaitingWallpaperAcrossYearIfNeeded(nextCal: nextCal, now: effNow)
            }
            return true
        }

        // Same month and timezone, but local calendar day or Monday week boundary rolled over.
        lastScanFingerprintCache = nil
        currentMonthScanBatch = nil
        monthDataRevision &+= 1
        dropCurrentDisplayedState(to: .loading(cached: nil))
        let affected: Set<Int> = [nextCal.year]
        yearTimeRevisions.bumpYears(affected)
        yearTimeDataRevision &+= 1
        yearTimeIntervalCache.removeYear(nextCal.year)
        reconcileYearConsumersAfterInvalidation(affectedYears: affected)
        return true
    }

    /// Migrates an in-flight `.awaitingYearData` Blueprint Wallpaper wait cleanly to `nextCal.year` on Dec 31 → Jan 1
    /// (or TZ-induced year jump) so Wallpaper is NEVER permanently stuck awaiting the old year (S3).
    private func migrateAwaitingWallpaperAcrossYearIfNeeded(nextCal: ScanCalendarIdentity, now: Date) {
        guard case .awaitingYearData(let trigger, let style, _, let oldGen) = wallpaperState.phase else { return }
        if !yearCoordinator.isWaiting(.wallpaper) || yearCoordinator.wait(for: .wallpaper)?.year != nextCal.year {
            let fetchGen = wallpaperState.yearFetchGeneration ?? oldGen
            dispatchWallpaperEvent(.yearDataFailed(generation: fetchGen, now: .nan))
            let hasCache = hasCompleteWallpaperYearCache(year: nextCal.year)
            switch trigger {
            case .manualApply:
                dispatchWallpaperEvent(.manualApply(todayKey: nextCal.localDayKey, style: style, hasYearCache: hasCache, now: now.timeIntervalSince1970))
            case .styleChange:
                dispatchWallpaperEvent(.styleChanged(enabled: craftPreferences.dailyWallpaperEnabled, todayKey: nextCal.localDayKey, style: style, hasYearCache: hasCache, now: now.timeIntervalSince1970))
            case .dailyAuto:
                dispatchWallpaperEvent(.dailyCheck(enabled: craftPreferences.dailyWallpaperEnabled, todayKey: nextCal.localDayKey, style: style, hasYearCache: hasCache, now: now.timeIntervalSince1970))
            }
        }
    }

    func handleTimeZoneChanged(now: Date? = nil) {
        let effNow = now ?? nowProvider()
        if !reconcileClockAndTimeZoneIfNeeded(now: effNow) {
            let cal = currentCalendarIdentity(now: effNow)
            invalidatePublishedGitOutcomes()
            _ = scanAuth.advance(enabledSources: dataSources.enabledSources, timeZoneId: cal.timeZoneId)
            cancelAllPendingScanWorkItems()
            lastScanFingerprintCache = nil
            currentMonthScanBatch = nil
            lastKnownLocalTimeDaysBySource.removeAll()
            yearPartialRetryNotBefore.removeAll()
            monthDataRevision &+= 1
            dropCurrentDisplayedState(to: .loading(cached: nil))
            dropHistoricalDisplayedState(to: isCurrentMonth ? .idle : .loading(cached: nil))
            yearTimeIntervalCache.removeAll()
            bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: true)
            migrateAwaitingWallpaperAcrossYearIfNeeded(nextCal: cal, now: effNow)
        }
        // `refresh(force: true)` schedules `loadHistoricalMonth(force: true)` once when `!isCurrentMonth` (P1-02).
        refresh(force: true)
    }

    func handleCalendarDayChanged(now: Date? = nil) {
        let effNow = now ?? nowProvider()
        let changed = reconcileClockAndTimeZoneIfNeeded(now: effNow)
        let curYear = currentCalendarIdentity(now: effNow).year
        if !changed {
            yearTimeRevisions.bumpYear(curYear)
            yearTimeDataRevision &+= 1
            yearTimeIntervalCache.removeYear(curYear)
            reconcileYearConsumersAfterInvalidation(affectedYears: [curYear])
        }
        if selectedTab == .time && timeRange == .year && viewingTimeYear == curYear {
            loadYearTime(curYear, force: true)
        }
        refresh()
    }

    /// Blueprint Wallpaper strictly renders ALL enabled sources (`consumer: .wallpaper`) and NEVER depends on `usageFilter`.
    private func mergedBlueprintYearDays(year: Int) -> [String: Int]? {
        let enabled = dataSources.enabledSources
        guard let cachedEntry = yearTimeIntervalCache.entry(for: currentYearCacheKey(year: year)),
              cachedEntry.hasAllRequestedSources(enabled) else {
            return nil
        }
        var merged = YearTimeIntervalCache.project(entry: cachedEntry, effectiveSources: enabled, consumer: .wallpaper).days
        let prefix = String(format: "%04d-", year)
        for (k, day) in currentAllEnabledTimeDays(year: year) where k.hasPrefix(prefix) && day.totalSeconds > 0 {
            merged[k] = max(merged[k] ?? 0, day.totalSeconds)
        }
        return merged
    }

    private func dispatchWallpaperEvent(_ event: BlueprintWallpaperEvent) {
        for effect in BlueprintWallpaperMachine.reduce(&wallpaperState, event: event) {
            switch effect {
            case .fetchYearDataSilently(let gen):
                let now = nowProvider()
                let cal = currentCalendarIdentity(now: now)
                let y = cal.year
                let key = currentYearCacheKey(year: y)
                let authSnap = scanAuth.snapshot()
                let hasUsableCache = hasCompleteWallpaperYearCache(year: y)
                let decision = yearCoordinator.request(
                    consumer: .wallpaper,
                    year: y,
                    key: key,
                    scanAuthEpoch: authSnap.epoch,
                    force: false,
                    hasUsableCache: hasUsableCache
                )
                switch decision {
                case .serveFromCache(let cancelled):
                    cancelYearFlights(cancelled)
                    dispatchWallpaperEvent(.yearDataReady(todayKey: cal.localDayKey, generation: gen))
                case .joinedInFlight(_, _, let cancelled):
                    cancelYearFlights(cancelled)
                case .startFlight(let fid, _, let flightKey, let cancelled):
                    cancelYearFlights(cancelled)
                    startSharedYearScanFlight(flightId: fid, cacheKey: flightKey, authSnap: authSnap)
                }
            case .renderAndApply(let gen, let style, let dateKey):
                let now = nowProvider()
                let cal = currentCalendarIdentity(now: now)
                let y = cal.year
                guard let days = mergedBlueprintYearDays(year: y) else {
                    // Reject incomplete cache: keep existing wallpaper and retry cleanly.
                    dispatchWallpaperEvent(.applyCompleted(generation: gen, succeeded: false, dateKey: dateKey, style: style, capturedPreviousPath: nil, now: now.timeIntervalSince1970))
                    return
                }
                let expectedApplyId = currentWallpaperApplyIdentity(year: y, localDayKey: dateKey)
                let prev = wallpaperHooks.capturePreviousWallpaperPath(wallpaperState.previousWallpaperPath)
                let hooks = wallpaperHooks
                enqueueWallpaperRender { [weak self] in
                    let url = hooks.renderBlueprintPNG(days, y, style, dateKey)
                    self?.dispatchToMain { [weak self] in
                        guard let self = self, case .applying(let trigger, _, _, let activeGen) = self.wallpaperState.phase, activeGen == gen else { return }
                        let applyNow = self.nowProvider()
                        let applyCal = self.currentCalendarIdentity(now: applyNow)
                        let liveApplyId = self.currentWallpaperApplyIdentity(year: applyCal.year, localDayKey: applyCal.localDayKey)
                        guard liveApplyId == expectedApplyId, self.hasCompleteWallpaperYearCache(year: applyCal.year) else {
                            // State changed while PNG rendered: discard stale PNG without applying and reschedule!
                            self.dispatchWallpaperEvent(.applyCompleted(generation: gen, succeeded: false, dateKey: dateKey, style: style, capturedPreviousPath: nil, now: .nan))
                            switch trigger {
                            case .manualApply: self.applyBlueprintWallpaperNow()
                            case .styleChange: self.fireWallpaper { .styleChanged(enabled: self.craftPreferences.dailyWallpaperEnabled, todayKey: $0, style: $1, hasYearCache: $2, now: $3) }
                            case .dailyAuto: self.checkDailyWallpaperIfNeeded()
                            }
                            return
                        }
                        let ok = url.map { self.wallpaperHooks.applyDesktopImage($0) } ?? false
                        self.dispatchWallpaperEvent(.applyCompleted(generation: gen, succeeded: ok, dateKey: dateKey, style: style, capturedPreviousPath: prev, now: applyNow.timeIntervalSince1970))
                    }
                }
            case .restoreDesktop(let path):
                let exists = wallpaperHooks.fileExists(path), ok = exists && wallpaperHooks.applyDesktopImage(URL(fileURLWithPath: path))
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
        dispatchCloudSync(.appLaunched(now: nowProvider().timeIntervalSince1970))
    }

    func stopCloudSync() {
        dispatchCloudSync(.appWillTerminate)
    }

    func handleSystemWakeForCloudSync() {
        dispatchCloudSync(.systemWake(now: nowProvider().timeIntervalSince1970))
    }

    func handlePanelOpenedForCloudSync() {
        dispatchCloudSync(.panelOpened(now: nowProvider().timeIntervalSince1970))
    }

    func setCloudSyncEnabled(_ enabled: Bool) {
        let wasEnabled = syncState.isEnabled
        dispatchCloudSync(.setEnabled(enabled, now: nowProvider().timeIntervalSince1970))
        if enabled && !wasEnabled {
            archiveSweepIfNeeded(force: true)
        }
    }

    func setCloudSyncDestination(_ dest: CloudSyncDestination) {
        dispatchCloudSync(.setDestination(dest, now: nowProvider().timeIntervalSince1970))
    }

    func triggerCloudSyncNow() {
        dispatchCloudSync(.manualSyncRequested(now: nowProvider().timeIntervalSince1970))
    }

    func removeSyncedDevice(_ deviceId: String) {
        dispatchCloudSync(.removeRemoteDevice(deviceId: deviceId, now: nowProvider().timeIntervalSince1970))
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

    /// Thread-safe test seam simulating a main-thread source disable mid-flight (advancing `scanAuth` atomically).
    nonisolated func revokeSourceAuthorizationForTesting(_ source: AgentSource) {
        let snap = scanAuth.snapshot()
        var next = snap.enabledSources
        next.remove(source)
        _ = scanAuth.advance(enabledSources: next, timeZoneId: snap.timeZoneId)
    }

    /// Deterministic test seam for updating remote shards & device exclusions without filesystem/iCloud side effects.
    func applyRemoteDeviceShardsForTesting(
        _ shards: [String: UsageArchiveData],
        syncEnabled: Bool,
        hiddenDeviceIds: Set<String> = []
    ) {
        let prevRemote = archive.remoteDeviceShardsSnapshot()
        let prevEnabled = syncState.isEnabled
        let prevExcluded = syncExcludedDeviceIds
        var nextSync = CloudSyncState(
            isEnabled: syncEnabled,
            destination: syncState.destination,
            identity: syncState.identity,
            remoteDevices: syncState.remoteDevices,
            lastSyncedAt: syncState.lastSyncedAt
        )
        nextSync.hiddenDeviceIds = hiddenDeviceIds
        syncState = nextSync
        archive.setRemoteDeviceShards(shards, excludingDeviceIds: syncExcludedDeviceIds)
        let nextRemote = archive.remoteDeviceShardsSnapshot()
        let scopeChanged = (prevEnabled != syncState.isEnabled || prevExcluded != syncExcludedDeviceIds)
        if scopeChanged {
            reprojectAfterRemoteDataChange(affectedYears: nil, deviceScopeChanged: true)
        } else if prevRemote != nextRemote {
            let touched = Self.changedRemoteTimeYears(previous: prevRemote, next: nextRemote)
            reprojectAfterRemoteDataChange(affectedYears: touched, deviceScopeChanged: false)
        }
    }

    private static func changedRemoteTimeYears(
        previous: [String: UsageArchiveData],
        next: [String: UsageArchiveData]
    ) -> Set<Int> {
        var years = Set<Int>()
        let allDevices = Set(previous.keys).union(next.keys)
        for dev in allDevices {
            let pShard = previous[dev]
            let nShard = next[dev]
            if pShard == nShard { continue }
            for src in AgentSource.allCases {
                let pDays = pShard?.sources[src] ?? [:]
                let nDays = nShard?.sources[src] ?? [:]
                if pDays == nDays { continue }
                for key in Set(pDays.keys).union(nDays.keys) where AppDate.isValidDayKey(key) {
                    // Normalize nil vs empty-time (0s + no intervals) so cost-only days never bust warm year cache (S6),
                    // while detecting `timeZoneId` or `timeIsEstimated` changes on non-empty time days and boundary years (P0-02)!
                    let pd = pDays[key]
                    let nd = nDays[key]
                    let pSec = max(0, pd?.timeSeconds ?? 0)
                    let nSec = max(0, nd?.timeSeconds ?? 0)
                    let pIvs = (pd?.timeIntervals?.isEmpty == false) ? pd?.timeIntervals : nil
                    let nIvs = (nd?.timeIntervals?.isEmpty == false) ? nd?.timeIntervals : nil
                    let pUTC = (pd?.utcIntervals?.isEmpty == false) ? pd?.utcIntervals : nil
                    let nUTC = (nd?.utcIntervals?.isEmpty == false) ? nd?.utcIntervals : nil
                    let pExtra = (pd?.extraTimeLayers?.isEmpty == false) ? pd?.extraTimeLayers : nil
                    let nExtra = (nd?.extraTimeLayers?.isEmpty == false) ? nd?.extraTimeLayers : nil
                    let pHasTime = pSec > 0 || pIvs != nil || pUTC != nil || pExtra != nil
                    let nHasTime = nSec > 0 || nIvs != nil || nUTC != nil || nExtra != nil
                    let pTZ = pHasTime ? pd?.timeZoneId.flatMap(CoreKit.nonEmpty) : nil
                    let nTZ = nHasTime ? nd?.timeZoneId.flatMap(CoreKit.nonEmpty) : nil
                    let pEst = pHasTime && (pd?.timeIsEstimated == true)
                    let nEst = nHasTime && (nd?.timeIsEstimated == true)
                    if pSec != nSec || pIvs != nIvs || pUTC != nUTC || pExtra != nExtra || pTZ != nTZ || pEst != nEst {
                        if let y = Int(key.prefix(4)) {
                            years.insert(y)
                            // S1: UTC-11 ↔ UTC+14 can shift a day by up to ±2 civil days across year boundaries.
                            if key.hasSuffix("-12-30") || key.hasSuffix("-12-31") { years.insert(y &+ 1) }
                            if key.hasSuffix("-01-01") || key.hasSuffix("-01-02") { years.insert(y &- 1) }
                        }
                    }
                }
            }
        }
        return years
    }

    private func dispatchCloudSync(_ event: CloudSyncEvent) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.dispatchCloudSync(event) }
            return
        }
        let prevEnabled = syncState.isEnabled
        let prevExcluded = syncExcludedDeviceIds
        var next = syncState
        let effects = CloudSyncMachine.reduce(&next, event: event)
        if next.syncGeneration != syncState.syncGeneration { syncExportGeneration.next() }
        if next != syncState { syncState = next }
        let revBeforeEffects = yearTimeRevisions.deviceScopeRevision
        for effect in effects {
            executeCloudSyncEffect(effect)
        }
        let nextExcluded = syncExcludedDeviceIds
        if (prevEnabled != syncState.isEnabled || prevExcluded != nextExcluded) && yearTimeRevisions.deviceScopeRevision == revBeforeEffects {
            reprojectAfterRemoteDataChange(affectedYears: nil, deviceScopeChanged: true)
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
                let now = self.nowProvider().timeIntervalSince1970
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
                let now = self.nowProvider().timeIntervalSince1970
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
                guard let self = self else { return }
                self.dispatchCloudSync(.remoteChangeDetected(now: self.nowProvider().timeIntervalSince1970))
            }

        case .stopWatching:
            cloudSyncService.stopWatching()

        case .scheduleDebouncedSync(let afterSeconds):
            cloudSyncService.scheduleDebouncedSync(afterSeconds: afterSeconds) { [weak self] in
                guard let self = self else { return }
                self.dispatchCloudSync(.debouncedSyncFired(now: self.nowProvider().timeIntervalSince1970))
            }

        case .cancelScheduledSync:
            cloudSyncService.cancelScheduledSync()

        case .performSync(let generation, let destination, let identity, let dirtyMonths, let pushAllLocal, let pullRemote):
            let policy = SyncExportPolicy(enabledSources: dataSources.enabledSources)
            let exportToken = syncExportGeneration.next()
            let useDisk = archiveHistoryLocally
            let shardsToPush: [String: UsageArchiveData]
            let shouldPush: Bool
            if pushAllLocal {
                shardsToPush = archive.exportMonthShards(nil, useDiskArchive: useDisk, policy: policy)
                shouldPush = true
            } else if !dirtyMonths.isEmpty {
                shardsToPush = archive.exportMonthShards(dirtyMonths, useDiskArchive: useDisk, policy: policy)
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
                policy: policy,
                isCurrent: { [syncExportGeneration] in syncExportGeneration.matches(exportToken) },
                pullRemote: pullRemote,
                excludingDeviceIds: excluded
            ) { [weak self] result in
                guard let self = self else { return }
                let now = self.nowProvider().timeIntervalSince1970
                switch result {
                case .success(let payload):
                    guard self.syncState.isEnabled, self.syncState.syncGeneration == generation else { return }
                    var remoteDataChanged = false
                    var touchedYears = Set<Int>()
                    if let payload {
                        let prevRemote = self.archive.remoteDeviceShardsSnapshot()
                        var excludedNow = self.syncExcludedDeviceIds
                        excludedNow.insert(identity.deviceId)
                        self.archive.setRemoteDeviceShards(payload.remoteShards, excludingDeviceIds: excludedNow)
                        let nextRemote = self.archive.remoteDeviceShardsSnapshot()
                        remoteDataChanged = (prevRemote != nextRemote)
                        if remoteDataChanged {
                            touchedYears = Self.changedRemoteTimeYears(previous: prevRemote, next: nextRemote)
                        }
                    }
                    self.dispatchCloudSync(.syncSucceeded(generation: generation, remoteDevices: payload?.remoteDevices, now: now))
                    if remoteDataChanged {
                        self.reprojectAfterRemoteDataChange(affectedYears: touchedYears, deviceScopeChanged: false)
                    }
                case .failure(let err):
                    self.dispatchCloudSync(.syncFailed(generation: generation, kind: err.kind, message: err.message, now: now))
                }
            }

        case .deleteRemoteDevice(let destination, let deviceId):
            let prevRemote = archive.remoteDeviceShardsSnapshot()
            archive.removeRemoteDeviceShard(deviceId: deviceId)
            let nextRemote = archive.remoteDeviceShardsSnapshot()
            if prevRemote != nextRemote {
                reprojectAfterRemoteDataChange(affectedYears: nil, deviceScopeChanged: true)
            }
            guard let ownId = syncState.localDeviceId else { return }
            cloudSyncService.deleteRemoteDevice(destination: destination, deviceId: deviceId, ownDeviceId: ownId) { [weak self] result in
                guard let self = self else { return }
                let now = self.nowProvider().timeIntervalSince1970
                switch result {
                case .success:
                    let prevRemote = self.archive.remoteDeviceShardsSnapshot()
                    self.archive.removeRemoteDeviceShard(deviceId: deviceId)
                    self.dispatchCloudSync(.remoteDeviceRemoved(deviceId: deviceId, succeeded: true, errorKind: nil, errorMessage: nil, now: now))
                    if prevRemote != self.archive.remoteDeviceShardsSnapshot() {
                        self.reprojectAfterRemoteDataChange(affectedYears: nil, deviceScopeChanged: true)
                    }
                case .failure(let err):
                    self.dispatchCloudSync(.remoteDeviceRemoved(deviceId: deviceId, succeeded: false, errorKind: err.kind, errorMessage: err.message, now: now))
                }
            }

        case .clearRemoteData:
            let hadRemote = archive.hasRemoteDeviceData
            archive.clearRemoteDeviceShards()
            if hadRemote {
                reprojectAfterRemoteDataChange(affectedYears: nil, deviceScopeChanged: true)
            }
        }
    }

    private func reprojectAfterRemoteDataChange(affectedYears: Set<Int>?, deviceScopeChanged: Bool) {
        let now = nowProvider()
        invalidatePublishedGitOutcomes()
        monthDataRevision &+= 1
        if deviceScopeChanged || affectedYears == nil {
            bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: false)
        } else if let years = affectedYears, !years.isEmpty {
            yearTimeRevisions.bumpYears(years)
            yearTimeDataRevision &+= 1
            for y in years { yearTimeIntervalCache.removeYear(y) }
            reconcileYearConsumersAfterInvalidation(affectedYears: years)
        }
        if let batch = currentMonthScanBatch, batch.calendarIdentity == currentCalendarIdentity(now: now) {
            projectCurrentMonthFromMemory(now: now)
        }
        if !isCurrentMonth {
            projectHistoricalMonthFromMemoryOrArchive(yearMonth: ymKey(viewingYear, viewingMonth))
        }
        if selectedTab == .time && timeRange == .year {
            let needReload = deviceScopeChanged || affectedYears == nil || (affectedYears?.contains(viewingTimeYear) == true)
            if needReload {
                loadYearTime(viewingTimeYear, force: false)
            }
        } else {
            let fgAffected = deviceScopeChanged || affectedYears == nil || (affectedYears?.contains(viewingTimeYear) == true)
            if fgAffected {
                // Also clean up non-Time.Year in-flight foreground requests whose projection is still nil (P0-03).
                let cancelled = yearCoordinator.cancel(consumer: .foreground)
                cancelYearFlights(cancelled)
                if yearTimeProjection != nil || yearTimeDays != nil || yearLoadPhase != .idle {
                    assign(\.yearTimeProjection, nil)
                    assign(\.yearTimeDays, nil)
                    assign(\.yearLoadPhase, .idle)
                    syncActiveLoadingFlag()
                }
            }
        }
        // If Specimen has an active request for an affected year (even if it already received an older year projection
        // while still waiting on historical month!), immediately re-subscribe to the new year revision (M5)!
        if let specReq = pendingSpecimenRequest {
            let specAffected = deviceScopeChanged || affectedYears == nil || (affectedYears?.contains(specReq.year) == true)
            if specAffected && !yearCoordinator.isWaiting(.specimen) {
                _ = requestSpecimenYearTime(for: specReq)
            }
        }
        bumpSpecimenRevision()
    }

    /// Expands small date-range spans (failed/partial neighbor or month spans) into exact `YYYY-MM-DD` day keys
    /// so per-day completeness is enforced across archive merge and local scan-vs-archive selection (M2 Branch C).
    private static func expandDateRangeSpans(_ spans: [DateRangeSpan]) -> Set<String> {
        guard !spans.isEmpty else { return [] }
        var out = Set<String>()
        for span in spans {
            guard let sc = AppDate.parseDayKeyComponents(span.start, minYear: 1970, maxYear: 9998),
                  let ec = AppDate.parseDayKeyComponents(span.end, minYear: 1970, maxYear: 9998) else { continue }
            let sDay = AppDate.daysFromCivil(year: sc.year, month: sc.month, day: sc.day)
            let eDay = AppDate.daysFromCivil(year: ec.year, month: ec.month, day: ec.day)
            guard sDay <= eDay, (eDay - sDay) <= 400 else { continue }
            for d in sDay...eDay {
                out.insert(AppDate.formatDayKey(civilDays: d))
            }
        }
        return out
    }

    private static func dayTimeSemanticallyEqual(_ lhs: DayTimeUsage?, _ rhs: DayTimeUsage?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case (let l?, let r?): return l.semanticallyEqual(to: r)
        default: return false
        }
    }

    /// Detects actual local time-day changes per year (growth, shrink, shift, deletion, UTC-interval change, status degradation, and failed-source recovery)
    /// independently of `archiveHistoryLocally` / `syncState.isEnabled`, hot-updates covered ranges authoritatively
    /// in matching cached year entries, and bumps ONLY the affected years' revisions (M2 + M3 + P0-01 + P0-03 + P1-04).
    private func recordLocalScanData(
        daily: [DailyUsage]?,
        time: TimeData?,
        for source: AgentSource,
        sourceTimeStatus: YearTimeSourceAvailability = .available,
        coveredRange: DateRangeSpan? = nil,
        scanStatus: SourceScanStatus = .complete,
        partialDayKeys: Set<String> = [],
        timeZoneId: String? = nil,
        invalidateAffectedYearCache: Bool = true
    ) {
        let effTZ = timeZoneId ?? currentTimeZoneId
        var changedTimeYears = Set<Int>()
        var authoritativeDaysByYear: [Int: [String: DayTimeUsage]] = [:]
        var authoritativeEstKeysByYear: [Int: Set<String>] = [:]

        // Build normalized scanned days map (skipping empty 0s entries).
        var scannedClean: [String: DayTimeUsage] = [:]
        if let timeDays = time?.days {
            for (dk, d) in timeDays where AppDate.isValidDayKey(dk) && (d.totalSeconds > 0 || !d.intervals.isEmpty) {
                if let norm = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: d, archived: nil) {
                    scannedClean[dk] = norm
                }
            }
        }

        // First persist into archive (with explicit `timeZoneId`, `scanStatus`, `coveredRange`, and per-day `partialDayKeys`, M2!) or ephemeral local store.
        let tupleRange = coveredRange.map { ($0.start, $0.end) }
        var changedMonths = Set<String>()
        if scanStatus != .failed {
            if archiveHistoryLocally {
                let res = archive.mergeDetailed(
                    daily: daily,
                    time: time,
                    for: source,
                    timeZoneId: effTZ,
                    scanStatus: scanStatus,
                    coveredRange: tupleRange,
                    partialDayKeys: partialDayKeys
                )
                changedMonths = res.changedMonths
                for dk in res.changedTimeDays {
                    if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                }
            } else if syncState.isEnabled {
                let res = archive.mergeEphemeralLocalDetailed(
                    daily: daily,
                    time: time,
                    for: source,
                    timeZoneId: effTZ,
                    scanStatus: scanStatus,
                    coveredRange: tupleRange,
                    partialDayKeys: partialDayKeys
                )
                changedMonths = res.changedMonths
                for dk in res.changedTimeDays {
                    if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                }
            }
        }

        // Compute authoritative local day map over the covered range (or scanned keys) to detect growth, shrink, shift, deletion, AND status degradation (M2 + P0-03)!
        var known = lastKnownLocalTimeDaysBySource[source] ?? [:]
        if let range = coveredRange, scanStatus == .complete {
            let archivedDetailed: [String: ArchivedDayTimeEntry]? = archiveHistoryLocally
                ? archive.readTimeDaysDetailedPadded(source: source, startDayKey: range.start, endDayKey: range.end)
                : nil
            let selectedInRange = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                scanned: scannedClean,
                archived: archivedDetailed,
                currentTimeZoneId: effTZ,
                scanStatus: .complete,
                partialDayKeys: partialDayKeys,
                dayFilter: { $0 >= range.start && $0 <= range.end }
            )
            let authoritativeInRange = selectedInRange.days

            let prevKeysInRange = Set(known.keys.filter { $0 >= range.start && $0 <= range.end })
            let allKeysInRange = prevKeysInRange.union(authoritativeInRange.keys)
            for dk in allKeysInRange {
                let prevVal = known[dk]
                let nextVal = authoritativeInRange[dk]
                if !Self.dayTimeSemanticallyEqual(prevVal, nextVal) {
                    if let nextVal {
                        known[dk] = nextVal
                        if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                    } else if !partialDayKeys.contains(dk) {
                        known.removeValue(forKey: dk)
                        if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                    }
                }
                if let nextVal, let y = Int(dk.prefix(4)) {
                    authoritativeDaysByYear[y, default: [:]][dk] = nextVal
                }
            }
            for dk in selectedInRange.estimatedDayKeys {
                if let y = Int(dk.prefix(4)) {
                    authoritativeEstKeysByYear[y, default: []].insert(dk)
                }
            }
            // Also detect failed/partial recovery in any cached year OR terminal failed year projection overlapped by this complete covered range (M4 + M5)!
            if let sy = Int(range.start.prefix(4)), let ey = Int(range.end.prefix(4)), sy <= ey {
                for y in sy...ey {
                    if let cached = yearTimeIntervalCache.entriesByYear[y] {
                        let av = cached.sourceAvailability[source]
                        if av == .failed || av == .partial || av == nil {
                            changedTimeYears.insert(y)
                        }
                    } else {
                        if let fg = yearTimeProjection, fg.identity.year == y, fg.isAllFailed {
                            changedTimeYears.insert(y)
                        }
                        if let sp = specimenYearProjection, sp.identity.year == y, sp.isAllFailed {
                            changedTimeYears.insert(y)
                        }
                    }
                }
            }
            lastKnownLocalTimeDaysBySource[source] = known
        } else if scanStatus == .partial {
            if let range = coveredRange {
                let archivedDetailed: [String: ArchivedDayTimeEntry]? = archiveHistoryLocally
                    ? archive.readTimeDaysDetailedPadded(source: source, startDayKey: range.start, endDayKey: range.end)
                    : nil
                let selectedInRange = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                    scanned: scannedClean,
                    archived: archivedDetailed,
                    currentTimeZoneId: effTZ,
                    scanStatus: .partial,
                    partialDayKeys: partialDayKeys,
                    dayFilter: { $0 >= range.start && $0 <= range.end }
                )
                for (dk, nextVal) in selectedInRange.days {
                    if !Self.dayTimeSemanticallyEqual(known[dk], nextVal) {
                        known[dk] = nextVal
                        if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                    }
                    if let y = Int(dk.prefix(4)) {
                        authoritativeDaysByYear[y, default: [:]][dk] = nextVal
                    }
                }
                for dk in selectedInRange.estimatedDayKeys {
                    if let y = Int(dk.prefix(4)) {
                        authoritativeEstKeysByYear[y, default: []].insert(dk)
                    }
                }
                // P0-03: Degrading a previously `.available` cached year to `.partial` MUST propagate even if seconds did not change!
                if let sy = Int(range.start.prefix(4)), let ey = Int(range.end.prefix(4)), sy <= ey {
                    for y in sy...ey {
                        if let cached = yearTimeIntervalCache.entriesByYear[y],
                           cached.sourceAvailability[source] == .available {
                            changedTimeYears.insert(y)
                        }
                    }
                }
                lastKnownLocalTimeDaysBySource[source] = known
            } else if !scannedClean.isEmpty {
                for (dk, incoming) in scannedClean {
                    let archivedDetailed: [String: ArchivedDayTimeEntry]? = archiveHistoryLocally
                        ? archive.readTimeDaysDetailedPadded(source: source, startDayKey: dk, endDayKey: dk)
                        : nil
                    let selected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                        scanned: [dk: incoming],
                        archived: archivedDetailed,
                        currentTimeZoneId: effTZ,
                        scanStatus: .partial,
                        partialDayKeys: partialDayKeys,
                        dayFilter: { $0 == dk }
                    )
                    guard let nextVal = selected.days[dk] else { continue }
                    if !Self.dayTimeSemanticallyEqual(known[dk], nextVal) {
                        known[dk] = nextVal
                        if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                    }
                    if let y = Int(dk.prefix(4)) {
                        authoritativeDaysByYear[y, default: [:]][dk] = nextVal
                        if selected.estimatedDayKeys.contains(dk) {
                            authoritativeEstKeysByYear[y, default: []].insert(dk)
                        }
                        if let cached = yearTimeIntervalCache.entriesByYear[y],
                           cached.sourceAvailability[source] == .available || cached.sourceAvailability[source] == .failed || cached.sourceAvailability[source] == nil {
                            changedTimeYears.insert(y)
                        }
                    }
                }
                lastKnownLocalTimeDaysBySource[source] = known
            }
        } else if scanStatus == .failed {
            // P0-03 + M5: A failed month scan MUST invalidate any cached year where this source was previously `.available` or `.partial`,
            // AND clear `lastKnownLocalTimeDaysBySource` within `coveredRange` so subsequent recovery bumps the affected year!
            if let range = coveredRange {
                known = known.filter { $0.key < range.start || $0.key > range.end }
                lastKnownLocalTimeDaysBySource[source] = known
                if let sy = Int(range.start.prefix(4)), let ey = Int(range.end.prefix(4)), sy <= ey {
                    for y in sy...ey {
                        if let cached = yearTimeIntervalCache.entriesByYear[y] {
                            let av = cached.sourceAvailability[source]
                            if av == .available || av == .partial {
                                changedTimeYears.insert(y)
                            }
                        }
                    }
                }
            }
        } else if !scannedClean.isEmpty {
            for (dk, incoming) in scannedClean {
                let archivedDetailed: [String: ArchivedDayTimeEntry]? = archiveHistoryLocally
                    ? archive.readTimeDaysDetailedPadded(source: source, startDayKey: dk, endDayKey: dk)
                    : nil
                let selected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                    scanned: [dk: incoming],
                    archived: archivedDetailed,
                    currentTimeZoneId: effTZ,
                    scanStatus: scanStatus,
                    partialDayKeys: partialDayKeys,
                    dayFilter: { $0 == dk }
                )
                guard let nextVal = selected.days[dk] else { continue }
                if !Self.dayTimeSemanticallyEqual(known[dk], nextVal) {
                    known[dk] = nextVal
                    if let y = Int(dk.prefix(4)) { changedTimeYears.insert(y) }
                }
                if let y = Int(dk.prefix(4)) {
                    authoritativeDaysByYear[y, default: [:]][dk] = nextVal
                    if selected.estimatedDayKeys.contains(dk) {
                        authoritativeEstKeysByYear[y, default: []].insert(dk)
                    }
                    if let cached = yearTimeIntervalCache.entriesByYear[y] {
                        let av = cached.sourceAvailability[source]
                        if av == .failed || av == .partial || av == nil {
                            changedTimeYears.insert(y)
                        }
                    }
                }
            }
            lastKnownLocalTimeDaysBySource[source] = known
        }

        if invalidateAffectedYearCache && !changedTimeYears.isEmpty {
            var hotPatchedYears = Set<Int>()
            var evictedYears = Set<Int>()
            for y in changedTimeYears {
                let prevKey = currentYearCacheKey(year: y)
                yearTimeRevisions.bumpYear(y)
                let nextKey = currentYearCacheKey(year: y)
                if scanStatus != .failed,
                   let range = coveredRange,
                   yearTimeIntervalCache.hotPatchLocalDaysInRange(
                       year: y,
                       expectedPreviousKey: prevKey,
                       newKey: nextKey,
                       source: source,
                       coveredStartDayKey: range.start,
                       coveredEndDayKey: range.end,
                       scanStatus: scanStatus,
                       authoritativeDaysInRange: authoritativeDaysByYear[y] ?? [:],
                       authoritativeEstimatedDayKeysInRange: authoritativeEstKeysByYear[y] ?? []
                   ) != nil {
                    hotPatchedYears.insert(y)
                    if scanStatus == .partial {
                        yearPartialRetryNotBefore = yearPartialRetryNotBefore.filter { !$0.key.hasPrefix("\(y)|") }
                    }
                } else {
                    yearTimeIntervalCache.removeYear(y)
                    evictedYears.insert(y)
                    yearPartialRetryNotBefore = yearPartialRetryNotBefore.filter { !$0.key.hasPrefix("\(y)|") }
                }
            }
            yearTimeDataRevision &+= 1
            reconcileYearConsumersAfterInvalidation(affectedYears: changedTimeYears)
            // Clear stale foreground/specimen projections for any evicted year (P0-03).
            if !evictedYears.isEmpty {
                if let curProj = yearTimeProjection, evictedYears.contains(curProj.identity.year), !yearCoordinator.isWaiting(.foreground) {
                    assign(\.yearTimeProjection, nil)
                    assign(\.yearTimeDays, nil)
                    assign(\.yearLoadPhase, .idle)
                    syncActiveLoadingFlag()
                }
                if let specProj = specimenYearProjection, evictedYears.contains(specProj.identity.year), !yearCoordinator.isWaiting(.specimen) {
                    assign(\.specimenYearProjection, nil)
                    assign(\.specimenYearPhase, .idle)
                    bumpSpecimenRevision()
                }
            }
            // If foreground is already displaying one of the hot-patched years (not waiting), re-project immediately!
            if hotPatchedYears.contains(viewingTimeYear),
               !yearCoordinator.isWaiting(.foreground),
               (yearTimeProjection != nil || (selectedTab == .time && timeRange == .year)),
               let hit = yearTimeIntervalCache.entry(for: currentYearCacheKey(year: viewingTimeYear)) {
                let proj = YearTimeIntervalCache.project(entry: hit, effectiveSources: dataSources.effectiveUsageSources, consumer: .foreground)
                if !proj.isAllFailed {
                    applyProjectedYear(proj)
                }
            }
            // If Specimen cached projection is for one of the affected years, hot-refresh or re-subscribe cleanly (M5).
            if let specReq = pendingSpecimenRequest, changedTimeYears.contains(specReq.year) {
                if hotPatchedYears.contains(specReq.year),
                   !yearCoordinator.isWaiting(.specimen),
                   let hit = yearTimeIntervalCache.entry(for: currentYearCacheKey(year: specReq.year)) {
                    let proj = YearTimeIntervalCache.project(entry: hit, effectiveSources: specReq.effectiveSources, consumer: .specimen)
                    assign(\.specimenYearProjection, proj)
                    assign(\.specimenYearPhase, proj.isAllFailed ? .failed(.scriptFailed, cached: proj.days.isEmpty ? nil : proj.days) : .loaded(proj.days))
                    bumpSpecimenRevision()
                } else if !yearCoordinator.isWaiting(.specimen) {
                    _ = requestSpecimenYearTime(for: specReq)
                }
            } else if let specProj = specimenYearProjection,
                      hotPatchedYears.contains(specProj.identity.year),
                      !yearCoordinator.isWaiting(.specimen),
                      let hit = yearTimeIntervalCache.entry(for: currentYearCacheKey(year: specProj.identity.year)) {
                let proj = YearTimeIntervalCache.project(entry: hit, effectiveSources: dataSources.effectiveUsageSources, consumer: .specimen)
                assign(\.specimenYearProjection, proj)
                assign(\.specimenYearPhase, proj.isAllFailed ? .failed(.scriptFailed, cached: proj.days.isEmpty ? nil : proj.days) : .loaded(proj.days))
                bumpSpecimenRevision()
            }
        }

        if !changedMonths.isEmpty && syncState.isEnabled {
            dispatchCloudSync(.localMonthsDirtied(changedMonths, now: nowProvider().timeIntervalSince1970))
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

    private func bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: Bool) {
        yearTimeRevisions.bumpDeviceScope()
        assign(\.deviceScopeRevision, yearTimeRevisions.deviceScopeRevision)
        yearTimeDataRevision &+= 1
        yearTimeIntervalCache.removeAll()
        if clearDisplayedYear {
            assign(\.yearTimeProjection, nil)
            assign(\.yearTimeDays, nil)
            assign(\.yearLoadPhase, yearCoordinator.isWaiting(.foreground) ? .loading(cached: nil) : .idle)
            syncActiveLoadingFlag()
        }
        reconcileYearConsumersAfterInvalidation(affectedYears: nil)
    }

    private func applyProjectedYear(_ projection: YearTimeProjection) {
        assign(\.yearTimeProjection, projection)
        assign(\.yearTimeDays, projection.days)
        assign(\.yearLoadPhase, .loaded(projection.days))
        syncActiveLoadingFlag()
    }

    private func persistedArchiveSweepFailedStart(for source: AgentSource) -> String? {
        if let mem = archiveSweepFailedStartBySource[source], AppDate.isValidDayKey(mem) {
            return mem
        }
        if let stored = UserDefaults.standard.string(forKey: Self.archiveSweepFailedStartPrefix + source.rawValue),
           AppDate.isValidDayKey(stored) {
            archiveSweepFailedStartBySource[source] = stored
            return stored
        }
        return nil
    }

    private func setPersistedArchiveSweepFailedStart(_ startDayKey: String?, for source: AgentSource) {
        let key = Self.archiveSweepFailedStartPrefix + source.rawValue
        if let startDayKey, AppDate.isValidDayKey(startDayKey) {
            let earliest = persistedArchiveSweepFailedStart(for: source).map { min($0, startDayKey) } ?? startDayKey
            archiveSweepFailedStartBySource[source] = earliest
            if archiveHistoryLocally {
                UserDefaults.standard.set(earliest, forKey: key)
            }
        } else {
            archiveSweepFailedStartBySource.removeValue(forKey: source)
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func reissueCurrentMonthScanAfterCancel() {
        let req = refreshQueue.beginRequest(force: true)
        if req.shouldStartNow {
            startCurrentMonthScanRefresh(force: req.effectiveForce, generation: req.generation)
        }
        syncActiveLoadingFlag()
    }

    private func resetYearAndArchive() {
        _ = scanAuth.advance(enabledSources: dataSources.enabledSources, timeZoneId: currentTimeZoneId)
        cancelAllPendingScanWorkItems()
        lastScanFingerprintCache = nil
        lastKnownLocalTimeDaysBySource.removeAll()
        yearPartialRetryNotBefore.removeAll()
        archiveSweepGate.reset()
        monthDataRevision &+= 1
        bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: true)
    }

    private func republishAfterArchiveChange() {
        historicalLoadGate.invalidate()
        dropHistoricalDisplayedState(to: isCurrentMonth ? .idle : .loading(cached: nil))
        if !isCurrentMonth { loadHistoricalMonth(force: true) }
        if selectedTab == .time && timeRange == .year { loadYearTime(viewingTimeYear, force: true) }
        bumpSpecimenRevision()
    }

    func setArchiveHistoryLocally(_ on: Bool) {
        guard archiveHistoryLocally != on else { return }
        invalidatePublishedGitOutcomes()
        let hadInFlightRefresh = refreshQueue.isInFlight
        archiveHistoryLocally = on
        UserDefaults.standard.set(on, forKey: "archiveHistoryLocally")
        if on {
            archive.clearEphemeralLocal()
            _ = scanAuth.advance(enabledSources: dataSources.enabledSources, timeZoneId: currentTimeZoneId)
            cancelAllPendingScanWorkItems()
            lastScanFingerprintCache = nil
            yearPartialRetryNotBefore.removeAll()
            monthDataRevision &+= 1
            bumpDeviceScopeAndReconcileYearConsumers(clearDisplayedYear: false)
            archiveSweepIfNeeded(force: true)
        } else {
            resetYearAndArchive()
            if syncState.isEnabled {
                archiveSweepIfNeeded(force: true)
            }
        }
        let cal = currentCalendarIdentity()
        if let batch = currentMonthScanBatch, batch.calendarIdentity == cal {
            projectCurrentMonthFromMemory(now: nowProvider())
        } else {
            dropCurrentDisplayedState(to: .loading(cached: nil))
        }
        // Re-issue cancelled or stale-epoch current-month scan immediately (P1-02 + P0-06).
        if hadInFlightRefresh
            || currentMonthScanBatch == nil
            || currentMonthScanBatch?.calendarIdentity != cal
            || currentMonthScanBatch?.scanAuthEpoch != scanAuth.snapshot().epoch {
            reissueCurrentMonthScanAfterCancel()
        }
        republishAfterArchiveChange()
    }

    func clearArchive() {
        let hadInFlightRefresh = refreshQueue.isInFlight
        let ud = UserDefaults.standard
        ud.removeObject(forKey: "archiveSweptThrough")
        for src in AgentSource.allCases {
            ud.removeObject(forKey: Self.archiveSweptThroughPrefix + src.rawValue)
            ud.removeObject(forKey: Self.archiveSweepFailedStartPrefix + src.rawValue)
            ud.removeObject(forKey: "archiveSweptPricingRevision." + src.rawValue)
        }
        archiveSweepFailedStartBySource.removeAll()
        ephemeralSyncSweepFailedStartBySource.removeAll()
        invalidatePublishedGitOutcomes()
        archive.clear()
        resetYearAndArchive()
        let cal = currentCalendarIdentity()
        if let batch = currentMonthScanBatch, batch.calendarIdentity == cal {
            projectCurrentMonthFromMemory(now: nowProvider())
        } else {
            dropCurrentDisplayedState(to: .loading(cached: nil))
        }
        // Re-issue cancelled or stale-epoch current-month scan WITHOUT invoking archiveSweepIfNeeded (P1-02 + P0-06)!
        if hadInFlightRefresh
            || currentMonthScanBatch == nil
            || currentMonthScanBatch?.calendarIdentity != cal
            || currentMonthScanBatch?.scanAuthEpoch != scanAuth.snapshot().epoch {
            reissueCurrentMonthScanAfterCancel()
        }
        republishAfterArchiveChange()
    }

    private static func periodUsageFromDaily(_ daily: [DailyUsage], fallbackWorkspaces: [WorkspaceUsage] = []) -> PeriodUsage {
        ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(daily, fallbackWorkspaces: fallbackWorkspaces)
    }

    private static func deriveLocalToday(_ daily: [DailyUsage]?, dayKey todayKey: String) -> PeriodUsage {
        guard let day = daily?.first(where: { $0.dateString == todayKey }) else {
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

    private static func deriveExternalToday(_ days: [DailyUsage], dayKey todayKey: String) -> PeriodUsage {
        deriveLocalToday(days, dayKey: todayKey)
    }

    private static func deriveWeekFromDaysDetailed(
        _ days: [DailyUsage],
        weekStartKey: String,
        weekEndKey: String
    ) -> (period: PeriodUsage, hasWorkspaceCoverageGap: Bool) {
        let weekDays = days.filter { AppDate.isValidDayKey($0.dateString) && $0.dateString >= weekStartKey && $0.dateString <= weekEndKey }
        return (periodUsageFromDaily(weekDays), ExternalParsersLogic.dailyListHasWorkspaceCoverageGap(weekDays))
    }

    private static func deriveWeekFromDays(_ days: [DailyUsage], weekStartKey: String, weekEndKey: String) -> PeriodUsage {
        deriveWeekFromDaysDetailed(days, weekStartKey: weekStartKey, weekEndKey: weekEndKey).period
    }

    func archiveSweepIfNeeded(force: Bool = false) {
        let sweepCapturedLocalArchive = archiveHistoryLocally
        let captureEnabled = sweepCapturedLocalArchive || syncState.isEnabled
        let now = nowProvider()
        guard let gen = archiveSweepGate.beginSweep(force: force, enabled: captureEnabled, now: now) else { return }
        let tz = timeZoneProvider()
        let cal = currentCalendarIdentity(now: now)
        let todayKey = cal.localDayKey
        let authSnap = scanAuth.snapshot()
        let enabledSources = dataSources.orderedEnabledSources
        let revision = UsageArchiveData.currentPricingRevision
        let ud = UserDefaults.standard
        let revisionKeys = Dictionary(uniqueKeysWithValues: enabledSources.map {
            ($0, "archiveSweptPricingRevision." + $0.rawValue)
        })
        let sweptKeys = Dictionary(uniqueKeysWithValues: enabledSources.map {
            ($0, Self.archiveSweptThroughPrefix + $0.rawValue)
        })
        var gCal = Calendar(identifier: .gregorian)
        gCal.timeZone = tz
        let twoDaysAgoKey = gCal.date(byAdding: .day, value: -2, to: now).map { ScanCalendarIdentity.make(now: $0, timeZone: tz).localDayKey } ?? todayKey
        let twoHundredDaysAgoKey = gCal.date(byAdding: .day, value: -200, to: now).map { ScanCalendarIdentity.make(now: $0, timeZone: tz).localDayKey } ?? todayKey

        // Compute independent per-source sweep start keys so one source's failure never advances another source's watermark (S5 + S4)!
        // Sync-only sweeps (`!sweepCapturedLocalArchive`) use ephemeral failure state and NEVER read or clear persisted local-disk failed starts!
        var rangeSpecBySource: [AgentSource: (start: String, end: String)] = [:]
        for src in enabledSources {
            var startKey: String
            if sweepCapturedLocalArchive {
                let perSourceSwept = sweptKeys[src].flatMap { ud.string(forKey: $0) }
                    ?? (src == .antigravity ? ud.string(forKey: "archiveSweptThrough") : nil)
                startKey = perSourceSwept.map { min($0, twoDaysAgoKey) } ?? twoHundredDaysAgoKey
                if let failedStart = persistedArchiveSweepFailedStart(for: src) {
                    startKey = min(startKey, failedStart)
                }
                if let revKey = revisionKeys[src], ud.integer(forKey: revKey) < revision,
                   let earliest = archive.earliestRebuildDay(for: src) {
                    startKey = min(startKey, earliest)
                }
            } else {
                startKey = twoHundredDaysAgoKey
                if let ephFailed = ephemeralSyncSweepFailedStartBySource[src] {
                    startKey = min(startKey, ephFailed)
                }
            }
            rangeSpecBySource[src] = (startKey, todayKey)
        }

        let hooks = scannerHooks
        let auth = scanAuth
        _ = enqueueTrackedScanWork { [weak self] in
            guard let self = self else { return }
            guard auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: cal.timeZoneId) else {
                self.dispatchToMain { [weak self] in
                    _ = self?.archiveSweepGate.finish(generation: gen, succeeded: false, now: now)
                }
                return
            }
            struct SourceSweepOutcome {
                let source: AgentSource
                let daily: [DailyUsage]?
                let time: TimeData?
                let diagnostics: SourceScanDiagnostics
                let range: DateRangeSpan
            }
            let outcomes: [SourceSweepOutcome] = autoreleasepool {
                var results: [SourceSweepOutcome] = []
                for src in enabledSources {
                    guard auth.isAuthorized(epoch: authSnap.epoch, source: src, timeZoneId: cal.timeZoneId) else { break }
                    let r = rangeSpecBySource[src] ?? (twoHundredDaysAgoKey, todayKey)
                    let spec = "\(r.start):\(r.end)"
                    let span = DateRangeSpan(start: r.start, end: r.end)
                    if src == .antigravity {
                        let (report, diag) = hooks.scanAGYRange(spec, now, tz)
                        let d = report.map { $0.dailyBreakdown.isEmpty ? nil : $0.dailyBreakdown } ?? nil
                        results.append(SourceSweepOutcome(source: .antigravity, daily: d, time: report?.time, diagnostics: diag, range: span))
                    } else {
                        let srcGuard = auth.makeExternalAuthGuard(epoch: authSnap.epoch, source: src, timeZoneId: cal.timeZoneId)
                        let (ext, extDiag) = hooks.scanExternalRange(src, spec, now, tz, srcGuard)
                        guard srcGuard.isCurrent() else { break }
                        let d = ext.map { $0.allDays.isEmpty ? nil : $0.allDays } ?? nil
                        results.append(SourceSweepOutcome(source: src, daily: d, time: ext?.time, diagnostics: extDiag, range: span))
                    }
                }
                return results
            }
            if !self.panelVisibleBox.matches(1) {
                self.usageScanner.trimIdleMemory()
                ExternalUsageScanner.shared.trimIdleMemory()
            }
            self.dispatchToMain { [weak self] in
                guard let self = self else { return }
                let outcomeBySource = Dictionary(uniqueKeysWithValues: outcomes.map { ($0.source, $0) })
                let allComplete = enabledSources.allSatisfy { outcomeBySource[$0]?.diagnostics.isComplete == true }
                guard self.archiveSweepGate.finish(generation: gen, succeeded: allComplete, now: self.nowProvider()),
                      auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: cal.timeZoneId),
                      (self.archiveHistoryLocally || self.syncState.isEnabled) else { return }

                // S4: Only a sweep that ACTUALLY persisted to local disk (`sweepCapturedLocalArchive && self.archiveHistoryLocally`)
                // may clear or advance persisted local-archive failed starts and watermarks!
                let canCommitLocalDiskArchiveState = sweepCapturedLocalArchive && self.archiveHistoryLocally

                // Commit EVERY succeeding source independently (even if AGY failed!) and persist failed ranges per source across restarts (S5 + P1-03 + S4).
                for src in enabledSources where self.dataSources.isEnabled(src) {
                    guard let out = outcomeBySource[src] else {
                        if let r = rangeSpecBySource[src] {
                            if canCommitLocalDiskArchiveState {
                                self.setPersistedArchiveSweepFailedStart(r.start, for: src)
                            } else {
                                let prev = self.ephemeralSyncSweepFailedStartBySource[src]
                                self.ephemeralSyncSweepFailedStartBySource[src] = prev.map { min($0, r.start) } ?? r.start
                            }
                        }
                        continue
                    }
                    if !out.diagnostics.isFailed {
                        let status: YearTimeSourceAvailability = out.diagnostics.isComplete ? .available : .partial
                        self.recordLocalScanData(
                            daily: out.daily,
                            time: out.time,
                            for: src,
                            sourceTimeStatus: status,
                            coveredRange: out.range,
                            scanStatus: out.diagnostics.status,
                            timeZoneId: cal.timeZoneId
                        )
                    }
                    if out.diagnostics.isComplete {
                        if canCommitLocalDiskArchiveState {
                            let existingFailed = self.persistedArchiveSweepFailedStart(for: src)
                            let coversStoredFailure = (existingFailed == nil || out.range.start <= existingFailed!) && out.range.end >= todayKey
                            if coversStoredFailure {
                                self.setPersistedArchiveSweepFailedStart(nil, for: src)
                                if let sKey = sweptKeys[src] { ud.set(todayKey, forKey: sKey) }
                                if src == .antigravity { ud.set(todayKey, forKey: "archiveSweptThrough") }
                                if let rKey = revisionKeys[src] { ud.set(revision, forKey: rKey) }
                            }
                        } else {
                            let existingEph = self.ephemeralSyncSweepFailedStartBySource[src]
                            if existingEph == nil || (out.range.start <= existingEph! && out.range.end >= todayKey) {
                                self.ephemeralSyncSweepFailedStartBySource.removeValue(forKey: src)
                            }
                        }
                    } else {
                        if canCommitLocalDiskArchiveState {
                            self.setPersistedArchiveSweepFailedStart(out.range.start, for: src)
                        } else {
                            let prev = self.ephemeralSyncSweepFailedStartBySource[src]
                            self.ephemeralSyncSweepFailedStartBySource[src] = prev.map { min($0, out.range.start) } ?? out.range.start
                        }
                    }
                }
            }
        }
    }

    // MARK: - Month Navigation, Historical & Current Month Refresh

    func navigateMonth(offset: Int) {
        let now = nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: now)
        guard monthNav.navigate(offset: offset, now: now) else { return }
        syncMonthNavToPublished()
        if isCurrentMonth {
            if let batch = currentMonthScanBatch, batch.calendarIdentity == currentCalendarIdentity(now: now) {
                projectCurrentMonthFromMemory(now: now)
            } else {
                dropCurrentDisplayedState(to: .loading(cached: nil))
            }
            refresh()
        } else {
            dropHistoricalDisplayedState(to: .loading(cached: nil))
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

    private static func previousDayKey(before dayKey: String) -> String? {
        guard let c = AppDate.parseDayKeyComponents(dayKey, minYear: 1970, maxYear: 9998) else { return nil }
        return AppDate.formatDayKey(civilDays: AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day) &- 1)
    }

    private static func nextDayKey(after dayKey: String) -> String? {
        guard let c = AppDate.parseDayKeyComponents(dayKey, minYear: 1970, maxYear: 9998) else { return nil }
        return AppDate.formatDayKey(civilDays: AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day) &+ 1)
    }

    private static func neighborMonthEdgeRanges(year: Int, month: Int, clampEndDayKey: String? = nil) -> [(start: String, end: String)] {
        guard let span = ScanCalendarIdentity.monthWeekSpan(year: year, month: month),
              let daysInM = AppDate.daysInMonth(year: year, month: month) else { return [] }
        let firstOfMonth = String(format: "%04d-%02d-01", year, month)
        let lastOfMonth = String(format: "%04d-%02d-%02d", year, month, daysInM)
        var edges: [(start: String, end: String)] = []
        if span.startDayKey < firstOfMonth, let prevEnd = previousDayKey(before: firstOfMonth) {
            let effEnd = clampEndDayKey.map { min(prevEnd, $0) } ?? prevEnd
            if span.startDayKey <= effEnd {
                edges.append((span.startDayKey, effEnd))
            }
        }
        if span.endDayKey > lastOfMonth, let nextStart = nextDayKey(after: lastOfMonth) {
            let effEnd = clampEndDayKey.map { min(span.endDayKey, $0) } ?? span.endDayKey
            if nextStart <= effEnd {
                edges.append((nextStart, effEnd))
            }
        }
        return edges
    }

    private static func filterTimeData(_ td: TimeData?, matching predicate: (String) -> Bool) -> TimeData? {
        guard let td else { return nil }
        let filtered = td.days.filter { predicate($0.key) }
        return filtered.isEmpty ? nil : TimeData(gapMinutes: td.gapMinutes, days: filtered)
    }

    private static func scopedWorkspacePaths(
        fromDayPaths byDay: [String: [String: Set<String>]],
        fallbackAllPaths: [String: Set<String>],
        startDayKey: String,
        endDayKey: String,
        activePeriod: PeriodUsage
    ) -> [String: Set<String>] {
        if !byDay.isEmpty {
            var out: [String: Set<String>] = [:]
            for (dk, wsMap) in byDay where dk >= startDayKey && dk <= endDayKey {
                for (name, paths) in wsMap where !paths.isEmpty {
                    out[name, default: []].formUnion(paths)
                }
            }
            return out
        }
        guard !fallbackAllPaths.isEmpty else { return [:] }
        let activeNames = Set(activePeriod.workspaces.filter { $0.cost > 0 }.map(\.name))
        guard !activeNames.isEmpty else { return [:] }
        return fallbackAllPaths.filter { activeNames.contains($0.key) }
    }

    /// Verifies per-workspace live-scan cost coverage for historical months when local disk archive days are present (M6).
    /// Any workspace whose archived local cost exceeds live-scanned cost (aggregate or on any archived day) is stripped
    /// from verified local paths AND marked unverified so neither wrong-repo Git commits nor `$/commit` can appear.
    private static func verifiedHistoricalWorkspacePaths(
        localPeriod: PeriodUsage?,
        archDaily: [DailyUsage],
        raw: HistoricalSourceData?
    ) -> (verifiedPaths: [String: Set<String>], unverifiedNames: Set<String>, evidenceComplete: Bool) {
        guard let raw else {
            let names = Set((localPeriod?.workspaces ?? []).filter { !$0.name.isEmpty && $0.cost > 0 }.map(\.name))
            return ([:], names, false)
        }
        guard raw.localWorkspaceEvidenceComplete else {
            let names = Set((localPeriod?.workspaces ?? []).filter { !$0.name.isEmpty && $0.cost > 0 }.map(\.name))
            return ([:], names, false)
        }
        guard !archDaily.isEmpty else {
            return (raw.workspaceDistinctPathsByName, [], true)
        }

        let liveDaily = raw.daily ?? []
        var liveDayTotalByKey: [String: Double] = [:]
        var liveDayWsCostByKey: [String: [String: Double]] = [:]
        for d in liveDaily {
            liveDayTotalByKey[d.dateString, default: 0] += CoreKit.nonNeg(d.cost)
            for w in d.workspaces where !w.name.isEmpty {
                liveDayWsCostByKey[d.dateString, default: [:]][w.name, default: 0] += CoreKit.nonNeg(w.cost)
            }
        }
        var liveMonthWsCost: [String: Double] = [:]
        for w in raw.month.workspaces where !w.name.isEmpty {
            liveMonthWsCost[w.name, default: 0] += CoreKit.nonNeg(w.cost)
        }

        // If any archived day has archive-only cost NOT accounted for by its workspace rows (e.g. legacy or top-5 truncated day),
        // we cannot prove which local repo root produced that unattributed archived cost (P1-03: require live day presence before applying $0.002 tolerance!).
        var hasUnaccountedArchiveOnlyDayCost = false
        for ad in archDaily {
            let archCost = CoreKit.nonNeg(ad.cost)
            let accountedWs = ad.workspaces.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
            let unattributed = archCost - accountedWs
            if let liveCost = liveDayTotalByKey[ad.dateString] {
                if archCost > liveCost + 0.002 && unattributed > 0.002 {
                    hasUnaccountedArchiveOnlyDayCost = true
                    break
                }
            } else if archCost > 0 && unattributed > 0 {
                hasUnaccountedArchiveOnlyDayCost = true
                break
            }
        }

        var candidateNames = Set((localPeriod?.workspaces ?? []).filter { !$0.name.isEmpty && $0.cost > 0 }.map(\.name))
        for ad in archDaily {
            for w in ad.workspaces where !w.name.isEmpty && w.cost > 0 {
                candidateNames.insert(w.name)
            }
        }
        candidateNames.formUnion(raw.workspaceDistinctPathsByName.keys)

        if hasUnaccountedArchiveOnlyDayCost {
            return ([:], candidateNames, false)
        }

        var localMonthWsCost: [String: Double] = [:]
        for w in localPeriod?.workspaces ?? [] where !w.name.isEmpty {
            localMonthWsCost[w.name, default: 0] += CoreKit.nonNeg(w.cost)
        }

        var verifiedPaths = raw.workspaceDistinctPathsByName
        var unverifiedNames = Set<String>()
        for name in candidateNames {
            let aggArch = localMonthWsCost[name] ?? 0
            // P1-03: Only apply $0.002 quantization tolerance when a verified live row actually EXISTS for `(dayKey, workspaceName)`!
            // If the live row is absent, ANY positive archived cost (even $0.0015) immediately marks the workspace unverified!
            var hasArchiveOnlyCost: Bool
            if aggArch > 0 {
                if let aggLive = liveMonthWsCost[name] {
                    hasArchiveOnlyCost = aggArch > aggLive + 0.002
                } else {
                    hasArchiveOnlyCost = true
                }
            } else {
                hasArchiveOnlyCost = false
            }
            if !hasArchiveOnlyCost {
                for ad in archDaily {
                    let dayArch = ad.workspaces.filter { $0.name == name }.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
                    guard dayArch > 0 else { continue }
                    if let dayLive = liveDayWsCostByKey[ad.dateString]?[name] {
                        if dayArch > dayLive + 0.002 {
                            hasArchiveOnlyCost = true
                            break
                        }
                    } else {
                        hasArchiveOnlyCost = true
                        break
                    }
                }
            }
            if hasArchiveOnlyCost {
                verifiedPaths.removeValue(forKey: name)
                unverifiedNames.insert(name)
            }
        }
        return (verifiedPaths, unverifiedNames, true)
    }

    private func projectHistoricalMonth(
        year: Int,
        month: Int,
        batch: HistoricalMonthScanBatch,
        cached: HistoricalMonthBundle?
    ) {
        let ym = ymKey(year, month)
        let expectedIdentity = expectedHistoricalMonthIdentity(year: year, month: month)
        guard batch.yearMonth == ym, batch.timeZoneId == expectedIdentity.timeZoneId else {
            dropHistoricalDisplayedState(to: .loading(cached: nil))
            return
        }

        let usageSources = AgentSource.allCases.filter { dataSources.effectiveUsageSources.contains($0) }
        let includeRemote = syncState.isEnabled && archive.hasRemoteDeviceData
        let remoteDevices = includeRemote ? archive.remoteDeviceShardsSnapshot() : [:]
        let excluded = syncExcludedDeviceIds
        let monthPrefix = ym + "-"
        let span = ScanCalendarIdentity.monthWeekSpan(year: year, month: month)
        let spanStart = span?.startDayKey ?? "\(ym)-01"
        let spanEnd = span?.endDayKey ?? "\(ym)-31"
        let selectedWeekKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        let ambiguousGitNames = Set(
            activeWorkspaceGitOutcomes.values
                .filter { $0.isAmbiguousRepoName || ($0.isGitRepo && !$0.hasVerifiedMatchingRepoRoot) }
                .map(\.workspaceName)
        )

        var sourceInputs: [ExternalParsersLogic.SourcePeriodInput] = []
        sourceInputs.reserveCapacity(usageSources.count)
        var perSourceDailyLists: [(source: AgentSource, daily: [DailyUsage])] = []
        var timeContributions: [[String: DayTimeUsage]] = []
        var localEstimatedDayKeys = Set<String>()
        var hasAnyLocalTime = false
        var gapMinutes = NativeScannerLogic.defaultGapMinutes
        var allContributingRemoteIds = Set<String>()
        var anyEffectivePartial = false
        var anyEffectiveFailed = false

        for src in usageSources {
            let raw = batch.bySource[src]
            let srcCompleted = batch.completedSources.contains(src)
            let srcFailed = batch.failedSources.contains(src)
            let srcPartial = batch.partialSources.contains(src) || (raw?.status == .partial)
            if srcFailed { anyEffectiveFailed = true }
            if srcPartial { anyEffectivePartial = true }
            if let rt = raw?.time {
                if rt.days.keys.contains(where: { $0.hasPrefix(monthPrefix) }) { hasAnyLocalTime = true }
                gapMinutes = rt.gapMinutes
            }

            let remoteCoverage = includeRemote
                ? MultiDeviceArchiveLogic.remoteWorkspaceCoverage(
                    remoteDevices: remoteDevices,
                    source: src,
                    excludingDeviceIds: excluded,
                    dayFilter: { $0.hasPrefix(monthPrefix) }
                )
                : (deviceIds: Set<String>(), hasTruncatedWorkspaces: false, hasUnattributedCost: false)
            allContributingRemoteIds.formUnion(remoteCoverage.deviceIds)

            let remoteDailySrc = includeRemote
                ? MultiDeviceArchiveLogic.remoteDailyBreakdown(remoteDevices: remoteDevices, yearMonth: ym, sources: [src], excludingDeviceIds: excluded)
                : []
            var hasTargetMonthRemote = !remoteDailySrc.isEmpty || !remoteCoverage.deviceIds.isEmpty

            var localPeriodForSrc: PeriodUsage?
            var periodForSrc: PeriodUsage?
            var dailyForSrc: [DailyUsage] = []
            var archDailyForPathVerify: [DailyUsage] = []
            var wsTruncatedForSrc = remoteCoverage.hasTruncatedWorkspaces
            var droppedBeforeMergeForSrc = false
            var hasTargetMonthArchive = false
            let partialDayKeysForSrc = Self.expandDateRangeSpans(raw?.failedDateRanges ?? [])

            if archiveHistoryLocally {
                let (archDaily, _) = archive.readOverlay(sources: [src], yearMonth: ym)
                archDailyForPathVerify = archDaily
                let archSpanTime = archive.readTimeDaysDetailedPadded(source: src, startDayKey: spanStart, endDayKey: spanEnd)
                let archMonthTimePresent = !ExternalParsersLogic.rebucketTimeEntries(
                    archSpanTime,
                    intoTimeZoneId: batch.timeZoneId,
                    dayFilter: { $0.hasPrefix(monthPrefix) }
                ).days.isEmpty
                hasTargetMonthArchive = !archDaily.isEmpty || archMonthTimePresent

                let localDailySrc = archDaily.isEmpty ? (raw?.daily ?? []) : archDaily
                if !archDaily.isEmpty {
                    localPeriodForSrc = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(archDaily, fallbackWorkspaces: raw?.month.workspaces ?? [])
                    droppedBeforeMergeForSrc = ExternalParsersLogic.dailyListHasWorkspaceCoverageGap(archDaily)
                } else if !localDailySrc.isEmpty && raw?.month == nil {
                    localPeriodForSrc = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(localDailySrc)
                    droppedBeforeMergeForSrc = ExternalParsersLogic.dailyListHasWorkspaceCoverageGap(localDailySrc)
                } else {
                    localPeriodForSrc = raw?.month
                }

                if !remoteDailySrc.isEmpty {
                    if !archDaily.isEmpty {
                        dailyForSrc = archive.readUnifiedOverlay(sources: [src], yearMonth: ym, includeLocalArchive: true, excludingDeviceIds: excluded).daily
                    } else {
                        dailyForSrc = MultiDeviceArchiveLogic.combineLocalAndRemoteDaily(
                            local: raw?.daily,
                            remoteDevices: remoteDevices,
                            yearMonth: ym,
                            sources: [src],
                            excludingDeviceIds: excluded
                        ) ?? []
                    }
                    let remotePeriod = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(remoteDailySrc)
                    periodForSrc = localPeriodForSrc.map {
                        ExternalParsersLogic.combinePeriodUsagesPreservingWorkspaces([$0, remotePeriod])
                    } ?? remotePeriod
                } else {
                    dailyForSrc = localDailySrc
                    periodForSrc = localPeriodForSrc
                }

                if (localPeriodForSrc?.workspaces.count ?? 0) >= 5
                    || localDailySrc.contains(where: { $0.workspaces.count >= 5 })
                    || (raw?.month.workspaces.count ?? 0) >= 5 {
                    wsTruncatedForSrc = true
                }

                let localTimeSelected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                    scanned: raw?.time?.days,
                    archived: archSpanTime,
                    currentTimeZoneId: batch.timeZoneId,
                    scanStatus: raw?.status ?? (srcFailed ? .failed : .complete),
                    partialDayKeys: partialDayKeysForSrc,
                    dayFilter: { ($0 >= spanStart && $0 <= spanEnd) || $0.hasPrefix(monthPrefix) }
                )
                localEstimatedDayKeys.formUnion(localTimeSelected.estimatedDayKeys)
                if !localTimeSelected.days.isEmpty {
                    if localTimeSelected.days.keys.contains(where: { $0.hasPrefix(monthPrefix) }) {
                        hasAnyLocalTime = true
                    }
                    timeContributions.append(localTimeSelected.days)
                }
            } else {
                localPeriodForSrc = raw?.month
                if !remoteDailySrc.isEmpty {
                    dailyForSrc = MultiDeviceArchiveLogic.combineLocalAndRemoteDaily(
                        local: raw?.daily,
                        remoteDevices: remoteDevices,
                        yearMonth: ym,
                        sources: [src],
                        excludingDeviceIds: excluded
                    ) ?? []
                    let remotePeriod = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(remoteDailySrc)
                    periodForSrc = localPeriodForSrc.map {
                        ExternalParsersLogic.combinePeriodUsagesPreservingWorkspaces([$0, remotePeriod])
                    } ?? remotePeriod
                } else {
                    dailyForSrc = raw?.daily ?? []
                    periodForSrc = localPeriodForSrc
                }
                if (localPeriodForSrc?.workspaces.count ?? 0) >= 5 {
                    wsTruncatedForSrc = true
                }
                let localTimeSelected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                    scanned: raw?.time?.days,
                    archived: nil,
                    currentTimeZoneId: batch.timeZoneId,
                    scanStatus: raw?.status ?? (srcFailed ? .failed : .complete),
                    partialDayKeys: partialDayKeysForSrc,
                    dayFilter: { ($0 >= spanStart && $0 <= spanEnd) || $0.hasPrefix(monthPrefix) }
                )
                localEstimatedDayKeys.formUnion(localTimeSelected.estimatedDayKeys)
                if !localTimeSelected.days.isEmpty {
                    if localTimeSelected.days.keys.contains(where: { $0.hasPrefix(monthPrefix) }) {
                        hasAnyLocalTime = true
                    }
                    timeContributions.append(localTimeSelected.days)
                }
            }

            if includeRemote {
                let remoteTime = remoteTimeDayMaps(
                    remoteDevices: remoteDevices,
                    source: src,
                    excludingDeviceIds: excluded,
                    targetTimeZoneId: batch.timeZoneId,
                    targetMonthPrefix: monthPrefix,
                    dayFilter: { key in
                        key.hasPrefix(monthPrefix) || (key >= spanStart && key <= spanEnd)
                    }
                )
                localEstimatedDayKeys.formUnion(remoteTime.estimatedDayKeys)
                if !remoteTime.maps.isEmpty {
                    timeContributions.append(contentsOf: remoteTime.maps)
                    // Only target-month viewer-TZ re-bucketed remote time counts as target-month evidence (S2 + S3)!
                    if !remoteTime.targetMonthDeviceIds.isEmpty {
                        hasTargetMonthRemote = true
                    }
                }
                allContributingRemoteIds.formUnion(remoteTime.targetMonthDeviceIds)
            }

            if !dailyForSrc.isEmpty {
                perSourceDailyLists.append((src, dailyForSrc))
            }

            let hasAnyTargetMonthDataForSrc = (periodForSrc != nil) || !dailyForSrc.isEmpty || hasTargetMonthArchive || hasTargetMonthRemote
            let isAvailable: Bool
            let isPartial: Bool
            if srcFailed {
                isAvailable = hasAnyTargetMonthDataForSrc
                isPartial = hasAnyTargetMonthDataForSrc
            } else if srcPartial {
                isAvailable = true
                isPartial = true
            } else {
                isAvailable = srcCompleted || hasAnyTargetMonthDataForSrc
                isPartial = !srcCompleted
            }

            let pathCheck = Self.verifiedHistoricalWorkspacePaths(
                localPeriod: localPeriodForSrc,
                archDaily: archDailyForPathVerify,
                raw: raw
            )
            sourceInputs.append(ExternalParsersLogic.SourcePeriodInput(
                source: src,
                period: periodForSrc,
                localPeriod: pathCheck.evidenceComplete ? localPeriodForSrc : nil,
                isAvailable: isAvailable,
                isPartial: isPartial,
                hasRemoteData: hasTargetMonthRemote,
                contributingRemoteDeviceIds: remoteCoverage.deviceIds,
                contributingDeviceCount: (localPeriodForSrc != nil ? 1 : 0) + remoteCoverage.deviceIds.count,
                isWorkspaceTop5Truncated: wsTruncatedForSrc,
                hasWorkspaceDroppedRowsBeforeMerge: droppedBeforeMergeForSrc,
                hasUnattributedRemoteWorkspaceCost: remoteCoverage.hasUnattributedCost,
                ambiguousLocalWorkspaceNames: ambiguousGitNames.union(pathCheck.unverifiedNames),
                localWorkspaceDistinctPathsByName: pathCheck.verifiedPaths,
                localWorkspaceEvidenceComplete: pathCheck.evidenceComplete
            ))
        }

        let (finalMonth, rawBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages(sourceInputs)
        let (finalDaily, dailyModelSources) = ExternalParsersLogic.combineAttributedDailyBreakdowns(perSourceDailyLists)
        let breakdown = rawBreakdown.withDailyModelSources(dailyModelSources)
        let timeRes = ExternalParsersLogic.combineAttributedTimeDays(timeContributions)
        let combinedEstimatedKeys = timeRes.estimatedDayKeys.union(localEstimatedDayKeys)
        let hasTargetMonthTime = timeRes.days.keys.contains(where: { $0.hasPrefix(monthPrefix) })
        let finalTime: TimeData? = (hasAnyLocalTime || !timeRes.days.isEmpty) ? TimeData(gapMinutes: gapMinutes, days: timeRes.days) : nil

        let weekInTargetMonth = selectedWeekKeys.contains { $0.hasPrefix(monthPrefix) }
        let weekRangeFailed = usageSources.contains { src in
            (batch.failedTimeDateRangesBySource[src] ?? []).contains { $0.intersects(dayKeys: selectedWeekKeys) }
        }
        let selectedWeekPartial = weekRangeFailed || (weekInTargetMonth && !breakdown.isComplete)

        let allSourcesExplicitlyCompleted = !usageSources.isEmpty && usageSources.allSatisfy { batch.completedSources.contains($0) }
        // Only target-month observations prove target-month validity (neighbor-only time must NEVER fake $0/0h for a failed month, S2)!
        let hasAnyTargetMonthContent = !UsageStateLogic.isEffectivelyEmpty(month: finalMonth, dailyBreakdown: finalDaily, time: nil) || hasTargetMonthTime
        let allRequestedFailedWithoutData = !usageSources.isEmpty
            && usageSources.allSatisfy(batch.failedSources.contains)
            && !hasAnyTargetMonthContent

        if allRequestedFailedWithoutData {
            historicalMonthNeighborWeekFallback = !timeRes.days.isEmpty ? NeighborOnlyWeekTimeFallback(
                identity: expectedIdentity,
                time: TimeData(gapMinutes: gapMinutes, days: timeRes.days),
                estimatedDayKeys: combinedEstimatedKeys,
                overlappedDayKeys: timeRes.overlappedDayKeys
            ) : nil
            assign(\.historicalMonthResult, nil)
            assign(\.historicalMonthAttribution, breakdown)
            assign(\.historicalDailyModelSources, [:])
            assign(\.historicalTimeHasMergedOverlaps, false)
            assign(\.historicalTimeHasEstimatedDuration, false)
            applyHistoricalPhase(UsageStateLogic.classifyHistoricalMonth(month: nil, dailyBreakdown: nil, time: nil, scriptSucceeded: false, cached: nil))
            bumpSpecimenRevision()
            return
        }

        // Never classify an uncompleted / in-flight scan as `.empty` (P0-01)!
        if !hasAnyTargetMonthContent && (!allSourcesExplicitlyCompleted || anyEffectiveFailed || anyEffectivePartial) {
            if historicalLoadGate.activeYearMonth == ym {
                dropHistoricalDisplayedState(to: .loading(cached: nil))
                bumpSpecimenRevision()
                return
            }
        }

        let isExplicitEmpty = !hasAnyTargetMonthContent && allSourcesExplicitlyCompleted && breakdown.isComplete
        let completeness: SpecimenScopeCompleteness = breakdown.isComplete ? .complete : .partial
        let bundle = HistoricalMonthBundle(month: finalMonth, dailyBreakdown: finalDaily, time: finalTime)
        let currentAuthEpoch = scanAuth.snapshot().epoch
        let isPinnable = batch.scanCompleted
            && batch.scanAuthEpoch == currentAuthEpoch
            && dataSources.effectiveUsageSources.isSubset(of: batch.terminalSources)
        let result = IdentifiedHistoricalMonthResult(
            identity: expectedIdentity,
            bundle: bundle,
            attribution: breakdown,
            completeness: completeness,
            failedSources: batch.failedSources.intersection(dataSources.effectiveUsageSources),
            partialSources: breakdown.partialSources,
            isExplicitEmpty: isExplicitEmpty,
            dailyModelSources: dailyModelSources,
            timeEstimatedDayKeys: combinedEstimatedKeys,
            timeOverlappedDayKeys: timeRes.overlappedDayKeys,
            contributingRemoteDeviceIds: allContributingRemoteIds,
            localWorkspaceCostByName: breakdown.localWorkspaceCostByName,
            selectedWeekTimeIsPartial: selectedWeekPartial,
            isPinnableCompletedBatch: isPinnable,
            failedTimeDateRangesBySource: batch.failedTimeDateRangesBySource,
            batchCoveredSources: batch.enabledSources,
            batchTerminalSources: batch.terminalSources,
            batchScanAuthEpoch: batch.scanAuthEpoch,
            batchDataRevision: batch.dataRevision
        )

        historicalMonthNeighborWeekFallback = nil
        assign(\.historicalMonthResult, result)
        assign(\.historicalMonthAttribution, breakdown)
        assign(\.historicalDailyModelSources, dailyModelSources)
        assign(\.historicalTimeHasMergedOverlaps, timeRes.hasOverlaps(withPrefix: monthPrefix))
        assign(\.historicalTimeHasEstimatedDuration, combinedEstimatedKeys.contains { $0.hasPrefix(monthPrefix) })

        let phase: LoadPhase<HistoricalMonthBundle> = isExplicitEmpty ? .empty : .loaded(bundle)
        applyHistoricalPhase(phase)
        bumpSpecimenRevision()
    }

    private func projectHistoricalMonthFromMemoryOrArchive(yearMonth ym: String) {
        let usageSources = dataSources.effectiveUsageSources
        let tzId = currentTimeZoneId
        if let batch = historicalMonthScanBatch,
           batch.yearMonth == ym,
           batch.timeZoneId == tzId,
           usageSources.allSatisfy({ batch.completedSources.contains($0) || batch.failedSources.contains($0) }) {
            projectHistoricalMonth(year: viewingYear, month: viewingMonth, batch: batch, cached: nil)
            return
        }
        // If a scan for this historical month is already in flight, stay `.loading(cached: nil)` — NEVER emit fake `.empty`!
        if historicalLoadGate.activeYearMonth == ym {
            dropHistoricalDisplayedState(to: .loading(cached: nil))
            bumpSpecimenRevision()
            return
        }
        loadHistoricalMonth(force: false)
    }

    func loadHistoricalMonth(force: Bool = false) {
        let now = nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: now)
        let y = viewingYear, m = viewingMonth, ym = ymKey(y, m)
        let cal = currentCalendarIdentity(now: now)
        let tz = timeZoneProvider()
        let tzId = cal.timeZoneId
        let authSnap = scanAuth.snapshot()
        let enabledSources = dataSources.orderedEnabledSources
        let neighborEdges = Self.neighborMonthEdgeRanges(year: y, month: m, clampEndDayKey: cal.localDayKey)
        let monthStart = String(format: "%04d-%02d-01", y, m)
        let monthEnd = String(format: "%04d-%02d-%02d", y, m, AppDate.daysInMonth(year: y, month: m) ?? 28)
        let monthSpan = DateRangeSpan(start: monthStart, end: monthEnd)

        // Require persisted timezone + explicit completion flags before trusting a disk MonthlySnapshot (M5)!
        let completeAGYSnap: MonthlySnapshot? = {
            guard !force, neighborEdges.isEmpty,
                  let snap = loadCacheSnapshot(year: y, month: m),
                  snap.pricingRevision == UsageArchiveData.currentPricingRevision,
                  snap.timeZoneId == tzId,
                  snap.monthComplete == true,
                  snap.scanCompleted == true,
                  snap.dailyBreakdown != nil, snap.time != nil,
                  SnapshotFreshnessPolicy.isCompleteHistoricalSnapshot(year: y, month: m, lastUpdated: snap.lastUpdated) else { return nil }
            return snap
        }()

        if enabledSources == [.antigravity], let snap = completeAGYSnap {
            historicalLoadGate.invalidate()
            recordLocalScanData(
                daily: snap.dailyBreakdown,
                time: snap.time,
                for: .antigravity,
                sourceTimeStatus: .available,
                coveredRange: monthSpan,
                scanStatus: .complete,
                timeZoneId: tzId
            )
            let bySource: [AgentSource: HistoricalSourceData] = [
                .antigravity: HistoricalSourceData(
                    month: snap.data,
                    daily: snap.dailyBreakdown,
                    time: snap.time,
                    status: .complete,
                    coveredRange: monthSpan,
                    localWorkspaceEvidenceComplete: false
                )
            ]
            monthDataRevision &+= 1
            let batch = HistoricalMonthScanBatch(
                yearMonth: ym,
                timeZoneId: tzId,
                enabledSources: dataSources.enabledSources,
                scanAuthEpoch: authSnap.epoch,
                dataRevision: monthDataRevision,
                bySource: bySource,
                completedSources: [.antigravity],
                failedSources: [],
                partialSources: [],
                failedTimeDateRangesBySource: [:],
                scanCompleted: true
            )
            historicalMonthScanBatch = batch
            projectHistoricalMonth(year: y, month: m, batch: batch, cached: nil)
            return
        }

        guard let gen = historicalLoadGate.beginLoad(yearMonth: ym, force: force) else { return }
        let expectedId = expectedHistoricalMonthIdentity(year: y, month: m)
        let compatibleCached: HistoricalMonthBundle? = (force && historicalMonthResult?.identity.isScopeCompatible(with: expectedId) == true)
            ? historicalMonthResult?.bundle
            : nil
        if compatibleCached == nil {
            dropHistoricalDisplayedState(to: .loading(cached: nil))
        } else {
            assign(\.historicalMonthLoadPhase, .loading(cached: compatibleCached))
            syncActiveLoadingFlag()
        }

        let rangeSpec = AppDate.monthDateRange(year: y, month: m)
        let hooks = scannerHooks
        let auth = scanAuth

        _ = enqueueTrackedScanWork { [weak self] in
            guard let self = self else { return }
            guard auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: tzId) else {
                self.dispatchToMain { [weak self] in
                    self?.historicalLoadGate.completeLoad(generation: gen)
                }
                return
            }

            var bySource: [AgentSource: HistoricalSourceData] = [:]
            var completedSources = Set<AgentSource>()
            var failedSources = Set<AgentSource>()
            var partialSources = Set<AgentSource>()
            var failedRangesBySource: [AgentSource: [DateRangeSpan]] = [:]
            var agyFreshlyScanned: HistoricalSourceData? = nil

            let (agyReport, agyDiag) = hooks.scanAGYRange(rangeSpec, now, tz)
            if let agyReport, !agyDiag.isFailed {
                var mergedTime: TimeData? = agyReport.time
                var agyFailedRanges: [DateRangeSpan] = agyDiag.isPartial ? [monthSpan] : []
                var agyCoveredStart = monthStart
                var agyCoveredEnd = monthEnd
                for edge in neighborEdges {
                    guard auth.isAuthorized(epoch: authSnap.epoch, source: .antigravity, timeZoneId: tzId) else { break }
                    let edgeSpan = DateRangeSpan(start: edge.start, end: edge.end)
                    let (edgeReport, edgeDiag) = hooks.scanAGYRange("\(edge.start):\(edge.end)", now, tz)
                    if let edgeReport, !edgeDiag.isFailed {
                        let clippedEdgeTime = Self.filterTimeData(edgeReport.time, matching: { $0 >= edge.start && $0 <= edge.end })
                        mergedTime = UsageParser.mergeTimeData(base: mergedTime, override: clippedEdgeTime)
                        if edgeDiag.isComplete {
                            if edge.end < monthStart { agyCoveredStart = min(agyCoveredStart, edge.start) }
                            if edge.start > monthEnd { agyCoveredEnd = max(agyCoveredEnd, edge.end) }
                        } else {
                            agyFailedRanges.append(edgeSpan)
                        }
                    } else {
                        agyFailedRanges.append(edgeSpan)
                    }
                }
                let agyCovered: DateRangeSpan? = DateRangeSpan(start: agyCoveredStart, end: agyCoveredEnd)
                let agyMonthPaths = Self.scopedWorkspacePaths(
                    fromDayPaths: agyReport.workspacePathsByDay,
                    fallbackAllPaths: agyReport.workspaceDistinctPathsByName,
                    startDayKey: monthStart,
                    endDayKey: monthEnd,
                    activePeriod: agyReport.period
                )
                let agy = HistoricalSourceData(
                    month: agyReport.period,
                    daily: agyReport.dailyBreakdown(forYearMonth: ym),
                    time: mergedTime,
                    status: agyDiag.status,
                    failedDateRanges: agyFailedRanges,
                    workspaceDistinctPathsByName: agyMonthPaths,
                    coveredRange: agyCovered
                )
                bySource[.antigravity] = agy
                completedSources.insert(.antigravity)
                if agyDiag.isPartial { partialSources.insert(.antigravity) }
                if !agyFailedRanges.isEmpty { failedRangesBySource[.antigravity] = agyFailedRanges }
                if agyDiag.isComplete { agyFreshlyScanned = agy }
            } else {
                failedSources.insert(.antigravity)
                failedRangesBySource[.antigravity] = [monthSpan] + neighborEdges.map { DateRangeSpan(start: $0.start, end: $0.end) }
            }

            for src in enabledSources where src != .antigravity {
                let srcGuard = auth.makeExternalAuthGuard(epoch: authSnap.epoch, source: src, timeZoneId: tzId)
                guard srcGuard.isCurrent() else { break }
                let (ext, extDiag) = hooks.scanExternalRange(src, rangeSpec, now, tz, srcGuard)
                guard srcGuard.isCurrent() else { break }
                if let ext, !extDiag.isFailed {
                    var mergedTime: TimeData? = ext.time
                    var extFailedRanges: [DateRangeSpan] = extDiag.isPartial ? [monthSpan] : []
                    var extCoveredStart = monthStart
                    var extCoveredEnd = monthEnd
                    for edge in neighborEdges {
                        guard srcGuard.isCurrent() else { break }
                        let edgeSpan = DateRangeSpan(start: edge.start, end: edge.end)
                        let (edgeExt, edgeDiag) = hooks.scanExternalRange(src, "\(edge.start):\(edge.end)", now, tz, srcGuard)
                        guard srcGuard.isCurrent() else { break }
                        if let edgeExt, !edgeDiag.isFailed {
                            let clippedEdgeTime = Self.filterTimeData(edgeExt.time, matching: { $0 >= edge.start && $0 <= edge.end })
                            mergedTime = UsageParser.mergeTimeData(base: mergedTime, override: clippedEdgeTime)
                            if edgeDiag.isComplete {
                                if edge.end < monthStart { extCoveredStart = min(extCoveredStart, edge.start) }
                                if edge.start > monthEnd { extCoveredEnd = max(extCoveredEnd, edge.end) }
                            } else {
                                extFailedRanges.append(edgeSpan)
                            }
                        } else {
                            extFailedRanges.append(edgeSpan)
                        }
                    }
                    let extCovered: DateRangeSpan? = DateRangeSpan(start: extCoveredStart, end: extCoveredEnd)
                    let extMonthPaths = Self.scopedWorkspacePaths(
                        fromDayPaths: ext.workspacePathsByDay,
                        fallbackAllPaths: ext.workspaceDistinctPathsByName,
                        startDayKey: monthStart,
                        endDayKey: monthEnd,
                        activePeriod: ext.period
                    )
                    bySource[src] = HistoricalSourceData(
                        month: ext.period,
                        daily: ext.dailyBreakdown(forYearMonth: ym),
                        time: mergedTime,
                        status: extDiag.status,
                        failedDateRanges: extFailedRanges,
                        workspaceDistinctPathsByName: extMonthPaths,
                        coveredRange: extCovered
                    )
                    completedSources.insert(src)
                    if extDiag.isPartial { partialSources.insert(src) }
                    if !extFailedRanges.isEmpty { failedRangesBySource[src] = extFailedRanges }
                } else {
                    failedSources.insert(src)
                    failedRangesBySource[src] = [monthSpan] + neighborEdges.map { DateRangeSpan(start: $0.start, end: $0.end) }
                }
            }

            self.dispatchToMain { [weak self] in
                guard let self = self else { return }
                self.historicalLoadGate.completeLoad(generation: gen)
                // Validate full authorization epoch, timezone, and month gate BEFORE any archive/cache side effects (P0-04)!
                guard auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: tzId),
                      self.historicalLoadGate.isCurrent(generation: gen, yearMonth: ym, currentYearMonth: self.ymKey(self.viewingYear, self.viewingMonth)),
                      self.currentTimeZoneId == tzId else { return }

                let activeBySource = bySource.filter { self.dataSources.isEnabled($0.key) }
                let activeCompleted = completedSources.intersection(self.dataSources.enabledSources)
                let activeFailed = failedSources.intersection(self.dataSources.enabledSources)
                let activePartial = partialSources.intersection(self.dataSources.enabledSources)
                let activeFailedRanges = failedRangesBySource.filter { self.dataSources.isEnabled($0.key) }

                if let agy = agyFreshlyScanned, !activePartial.contains(.antigravity) {
                    self.saveCache(
                        year: y,
                        month: m,
                        data: agy.month,
                        daily: agy.daily,
                        time: agy.time,
                        timeZoneId: tzId,
                        snapshotDayKey: cal.localDayKey,
                        weekComplete: nil,
                        monthComplete: true,
                        scanCompleted: true
                    )
                }
                for (src, item) in activeBySource {
                    let tStatus: YearTimeSourceAvailability = (item.status == .partial) ? .partial : .available
                    self.recordLocalScanData(
                        daily: item.daily,
                        time: item.time,
                        for: src,
                        sourceTimeStatus: tStatus,
                        coveredRange: item.coveredRange ?? monthSpan,
                        scanStatus: item.status,
                        partialDayKeys: Self.expandDateRangeSpans(item.failedDateRanges),
                        timeZoneId: tzId
                    )
                }
                // P0-03: Degrade/evict any cached year where a previously available/partial source just failed!
                for src in activeFailed {
                    self.recordLocalScanData(
                        daily: nil,
                        time: nil,
                        for: src,
                        sourceTimeStatus: .failed,
                        coveredRange: monthSpan,
                        scanStatus: .failed,
                        timeZoneId: tzId
                    )
                }

                self.monthDataRevision &+= 1
                let batch = HistoricalMonthScanBatch(
                    yearMonth: ym,
                    timeZoneId: tzId,
                    enabledSources: self.dataSources.enabledSources,
                    scanAuthEpoch: authSnap.epoch,
                    dataRevision: self.monthDataRevision,
                    bySource: activeBySource,
                    completedSources: activeCompleted,
                    failedSources: activeFailed,
                    partialSources: activePartial,
                    failedTimeDateRangesBySource: activeFailedRanges,
                    scanCompleted: true
                )
                self.historicalMonthScanBatch = batch
                // Always run `projectHistoricalMonth` even when all local sources failed so same-scope remote data still merges (P0-05)!
                self.projectHistoricalMonth(year: y, month: m, batch: batch, cached: compatibleCached)
            }
        }
    }

    func refresh(force: Bool = false) {
        let now = nowProvider()
        onRefreshTriggered?(now)
        let clockRolled = reconcileClockAndTimeZoneIfNeeded(now: now)
        refreshQuota(force: force)
        if force {
            lastScanFingerprintCache = nil
            yearPartialRetryNotBefore.removeAll()
            if selectedTab == .time && timeRange == .year {
                loadYearTime(viewingTimeYear, force: true)
            }
            if selectedTab == .session && sessionStore.deckMode == .blackBox {
                sessionStore.refreshBlackBox(force: true)
            }
            if syncState.isEnabled && syncState.pendingMigration == nil {
                triggerCloudSyncNow()
            }
        }
        if isCurrentMonth {
            let expectedId = expectedCurrentMonthIdentity(now: now)
            let hasCompatibleResult = (currentMonthResult?.identity.isScopeCompatible(with: expectedId) == true)
            if !hasCompatibleResult && !clockRolled && currentMonthScanBatch == nil {
                loadCacheForCurrentMonth()
            }
            let stillCompatible = (currentMonthResult?.identity.isScopeCompatible(with: expectedId) == true)
            if !stillCompatible {
                dropCurrentDisplayedState(to: .loading(cached: nil))
            } else if force {
                assign(\.currentMonthLoadPhase, .loading(cached: currentMonthResult?.bundle))
                syncActiveLoadingFlag()
            }
        } else if force || historicalMonthLoadPhase == .idle || historicalMonthResult == nil {
            loadHistoricalMonth(force: force)
        }
        let req = refreshQueue.beginRequest(force: force || clockRolled)
        if req.shouldStartNow {
            startCurrentMonthScanRefresh(force: req.effectiveForce, generation: req.generation)
        }
        archiveSweepIfNeeded(force: force)
    }

    private func projectCurrentMonthFromMemory(
        now: Date? = nil,
        applyIntermediateLoading: Bool = false,
        persistRefreshGit: Bool = false
    ) {
        let effNow = now ?? nowProvider()
        let cal = currentCalendarIdentity(now: effNow)
        let expectedIdentity = expectedCurrentMonthIdentity(now: effNow)

        guard let batch = currentMonthScanBatch,
              batch.calendarIdentity == cal,
              batch.timeZoneIdMatch(cal.timeZoneId) else {
            dropCurrentDisplayedState(to: .loading(cached: nil))
            bumpSpecimenRevision()
            return
        }

        let usageSources = AgentSource.allCases.filter { dataSources.effectiveUsageSources.contains($0) }
        let includeRemote = syncState.isEnabled && archive.hasRemoteDeviceData
        let remoteDevices = includeRemote ? archive.remoteDeviceShardsSnapshot() : [:]
        let excluded = syncExcludedDeviceIds

        let ym = cal.yearMonthKey
        let monthPrefix = ym + "-"
        let todayKey = cal.localDayKey
        let weekStartKey = cal.weekStartDayKey
        let weekEndKey = cal.weekEndDayKey
        let monthSpan = ScanCalendarIdentity.monthWeekSpan(year: cal.year, month: cal.month)
        let timeSpanStart = min(monthSpan?.startDayKey ?? "\(ym)-01", weekStartKey)
        let timeSpanEnd = max(monthSpan?.endDayKey ?? todayKey, weekEndKey)
        let selectedWeekKeys = (viewingYear == cal.year && viewingMonth == cal.month)
            ? (resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? [])
            : ScanCalendarIdentity.weekDayKeys(containingDayKey: todayKey)
        let ambiguousGitNames = Set(
            activeWorkspaceGitOutcomes.values
                .filter { $0.isAmbiguousRepoName || ($0.isGitRepo && !$0.hasVerifiedMatchingRepoRoot) }
                .map(\.workspaceName)
        )

        func combineSourcePeriod(
            local: PeriodUsage?,
            remoteDays: [DailyUsage],
            remoteCov: (deviceIds: Set<String>, hasTruncatedWorkspaces: Bool, hasUnattributedCost: Bool)
        ) -> (period: PeriodUsage?, hasRemote: Bool, wsTruncated: Bool) {
            let localTrunc = (local?.workspaces.count ?? 0) >= 5
            guard !remoteDays.isEmpty else {
                return (local, !remoteCov.deviceIds.isEmpty, localTrunc || remoteCov.hasTruncatedWorkspaces)
            }
            let remoteTrunc = remoteCov.hasTruncatedWorkspaces || remoteDays.contains { $0.workspaces.count >= 5 }
            let remotePeriod = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(remoteDays)
            let combined = local.map { ExternalParsersLogic.combinePeriodUsagesPreservingWorkspaces([$0, remotePeriod]) } ?? remotePeriod
            return (combined, true, localTrunc || remoteTrunc)
        }

        var todayInputs: [ExternalParsersLogic.SourcePeriodInput] = []
        var weekInputs: [ExternalParsersLogic.SourcePeriodInput] = []
        var monthInputs: [ExternalParsersLogic.SourcePeriodInput] = []
        var perSourceDailyLists: [(source: AgentSource, daily: [DailyUsage])] = []
        var timeContributions: [[String: DayTimeUsage]] = []
        var localEstimatedDayKeys = Set<String>()
        var hasAnyLocalTime = false
        var gapMinutes = NativeScannerLogic.defaultGapMinutes

        var remoteIdsToday = Set<String>()
        var remoteIdsWeek = Set<String>()
        var remoteIdsMonth = Set<String>()
        var failedToday = Set<AgentSource>()
        var failedWeek = Set<AgentSource>()
        var failedMonth = Set<AgentSource>()
        var failedTimeRangesBySource: [AgentSource: [DateRangeSpan]] = [:]

        for src in usageSources {
            let localOpt = batch.bySource[src]
            let srcMainFailed = batch.failedSources.contains(src)
            if let lt = localOpt?.time {
                hasAnyLocalTime = true
                gapMinutes = lt.gapMinutes
            }

            if let localOpt {
                if !localOpt.failedDateRanges.isEmpty {
                    failedTimeRangesBySource[src] = localOpt.failedDateRanges
                }
            } else {
                failedTimeRangesBySource[src] = [DateRangeSpan(start: timeSpanStart, end: timeSpanEnd)]
            }

            let covToday = includeRemote
                ? MultiDeviceArchiveLogic.remoteWorkspaceCoverage(remoteDevices: remoteDevices, source: src, excludingDeviceIds: excluded, dayFilter: { $0 == todayKey })
                : (deviceIds: Set<String>(), hasTruncatedWorkspaces: false, hasUnattributedCost: false)
            let covWeek = includeRemote
                ? MultiDeviceArchiveLogic.remoteWorkspaceCoverage(remoteDevices: remoteDevices, source: src, excludingDeviceIds: excluded, dayFilter: { $0 >= weekStartKey && $0 <= weekEndKey })
                : (deviceIds: Set<String>(), hasTruncatedWorkspaces: false, hasUnattributedCost: false)
            let covMonth = includeRemote
                ? MultiDeviceArchiveLogic.remoteWorkspaceCoverage(remoteDevices: remoteDevices, source: src, excludingDeviceIds: excluded, dayFilter: { $0.hasPrefix(monthPrefix) })
                : (deviceIds: Set<String>(), hasTruncatedWorkspaces: false, hasUnattributedCost: false)

            remoteIdsToday.formUnion(covToday.deviceIds)
            remoteIdsWeek.formUnion(covWeek.deviceIds)
            remoteIdsMonth.formUnion(covMonth.deviceIds)

            let remoteTodayDays = includeRemote
                ? MultiDeviceArchiveLogic.remoteDailyInRange(remoteDevices: remoteDevices, startDayKey: todayKey, endDayKey: todayKey, sources: [src], excludingDeviceIds: excluded)
                : []
            let remoteWeekDays = includeRemote
                ? MultiDeviceArchiveLogic.remoteDailyInRange(remoteDevices: remoteDevices, startDayKey: weekStartKey, endDayKey: weekEndKey, sources: [src], excludingDeviceIds: excluded)
                : []
            let remoteMonthDays = includeRemote
                ? MultiDeviceArchiveLogic.remoteDailyBreakdown(remoteDevices: remoteDevices, yearMonth: ym, sources: [src], excludingDeviceIds: excluded)
                : []

            let tPair = combineSourcePeriod(local: localOpt?.today, remoteDays: remoteTodayDays, remoteCov: covToday)
            let wPair = combineSourcePeriod(local: localOpt?.week, remoteDays: remoteWeekDays, remoteCov: covWeek)
            let mPair = combineSourcePeriod(local: localOpt?.month, remoteDays: remoteMonthDays, remoteCov: covMonth)

            func periodAvailability(status: SourceScanStatus?, hasLocal: Bool, hasRemote: Bool) -> (isAvailable: Bool, isPartial: Bool, isFailed: Bool) {
                if srcMainFailed || !hasLocal {
                    if hasRemote { return (true, true, true) }
                    return (false, false, srcMainFailed)
                }
                switch status ?? .complete {
                case .complete: return (true, false, false)
                case .partial:  return (true, true, false)
                case .failed:   return (hasRemote, hasRemote, true)
                }
            }

            let tAv = periodAvailability(status: localOpt?.todayStatus, hasLocal: localOpt != nil, hasRemote: tPair.hasRemote)
            let wAv = periodAvailability(status: localOpt?.weekStatus, hasLocal: localOpt != nil, hasRemote: wPair.hasRemote)
            let mAv = periodAvailability(status: localOpt?.monthStatus, hasLocal: localOpt != nil, hasRemote: mPair.hasRemote)
            if tAv.isFailed { failedToday.insert(src) }
            if wAv.isFailed { failedWeek.insert(src) }
            if mAv.isFailed { failedMonth.insert(src) }

            let todayWsPaths = localOpt?.todayWorkspacePathsByName ?? [:]
            let weekWsPaths = localOpt?.weekWorkspacePathsByName ?? [:]
            let monthWsPaths = localOpt?.monthWorkspacePathsByName ?? [:]
            let wsEvidenceComplete = localOpt?.localWorkspaceEvidenceComplete ?? true
            let todayDropped: Bool = {
                guard let td = localOpt?.today else { return false }
                return td.cost > 0.002 && td.workspaces.isEmpty
            }()

            todayInputs.append(ExternalParsersLogic.SourcePeriodInput(
                source: src,
                period: tPair.period,
                localPeriod: wsEvidenceComplete ? localOpt?.today : nil,
                isAvailable: tAv.isAvailable,
                isPartial: tAv.isPartial,
                hasRemoteData: tPair.hasRemote,
                contributingRemoteDeviceIds: covToday.deviceIds,
                contributingDeviceCount: (localOpt != nil ? 1 : 0) + covToday.deviceIds.count,
                isWorkspaceTop5Truncated: tPair.wsTruncated,
                hasWorkspaceDroppedRowsBeforeMerge: todayDropped,
                hasUnattributedRemoteWorkspaceCost: covToday.hasUnattributedCost,
                ambiguousLocalWorkspaceNames: ambiguousGitNames,
                localWorkspaceDistinctPathsByName: todayWsPaths,
                localWorkspaceEvidenceComplete: wsEvidenceComplete
            ))
            weekInputs.append(ExternalParsersLogic.SourcePeriodInput(
                source: src,
                period: wPair.period,
                localPeriod: wsEvidenceComplete ? localOpt?.week : nil,
                isAvailable: wAv.isAvailable,
                isPartial: wAv.isPartial,
                hasRemoteData: wPair.hasRemote,
                contributingRemoteDeviceIds: covWeek.deviceIds,
                contributingDeviceCount: (localOpt != nil ? 1 : 0) + covWeek.deviceIds.count,
                isWorkspaceTop5Truncated: wPair.wsTruncated,
                hasWorkspaceDroppedRowsBeforeMerge: localOpt?.weekHasDroppedWorkspaceRows == true,
                hasUnattributedRemoteWorkspaceCost: covWeek.hasUnattributedCost,
                ambiguousLocalWorkspaceNames: ambiguousGitNames,
                localWorkspaceDistinctPathsByName: weekWsPaths,
                localWorkspaceEvidenceComplete: wsEvidenceComplete
            ))
            monthInputs.append(ExternalParsersLogic.SourcePeriodInput(
                source: src,
                period: mPair.period,
                localPeriod: wsEvidenceComplete ? localOpt?.month : nil,
                isAvailable: mAv.isAvailable,
                isPartial: mAv.isPartial,
                hasRemoteData: mPair.hasRemote,
                contributingRemoteDeviceIds: covMonth.deviceIds,
                contributingDeviceCount: (localOpt != nil ? 1 : 0) + covMonth.deviceIds.count,
                isWorkspaceTop5Truncated: mPair.wsTruncated,
                hasWorkspaceDroppedRowsBeforeMerge: false,
                hasUnattributedRemoteWorkspaceCost: covMonth.hasUnattributedCost,
                ambiguousLocalWorkspaceNames: ambiguousGitNames,
                localWorkspaceDistinctPathsByName: monthWsPaths,
                localWorkspaceEvidenceComplete: wsEvidenceComplete
            ))

            if includeRemote && !remoteMonthDays.isEmpty {
                if let mergedDaily = MultiDeviceArchiveLogic.combineLocalAndRemoteDaily(
                    local: localOpt?.daily,
                    remoteDevices: remoteDevices,
                    yearMonth: ym,
                    sources: [src],
                    excludingDeviceIds: excluded
                ), !mergedDaily.isEmpty {
                    perSourceDailyLists.append((src, mergedDaily))
                }
            } else if let ld = localOpt?.daily, !ld.isEmpty {
                perSourceDailyLists.append((src, ld))
            }

            // Unified timezone-aware per-(source, localDevice, dayKey) scan-vs-archive selection matching Year identically (M3 + P0-01 + P0-06 + M2)!
            let archSpanTime: [String: ArchivedDayTimeEntry]? = archiveHistoryLocally
                ? archive.readTimeDaysDetailedPadded(source: src, startDayKey: timeSpanStart, endDayKey: timeSpanEnd)
                : nil
            let partialDayKeysForSrc = Self.expandDateRangeSpans(localOpt?.failedDateRanges ?? [])
            let localSelectedTime = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                scanned: localOpt?.time?.days,
                archived: archSpanTime,
                currentTimeZoneId: cal.timeZoneId,
                scanStatus: localOpt?.monthStatus ?? (srcMainFailed ? .failed : .complete),
                partialDayKeys: partialDayKeysForSrc,
                dayFilter: { key in
                    key.hasPrefix(monthPrefix) || (key >= timeSpanStart && key <= timeSpanEnd)
                }
            )
            localEstimatedDayKeys.formUnion(localSelectedTime.estimatedDayKeys)
            if !localSelectedTime.days.isEmpty {
                hasAnyLocalTime = true
                timeContributions.append(localSelectedTime.days)
            }
            if includeRemote {
                let remoteTime = remoteTimeDayMaps(
                    remoteDevices: remoteDevices,
                    source: src,
                    excludingDeviceIds: excluded,
                    targetTimeZoneId: cal.timeZoneId,
                    targetMonthPrefix: monthPrefix,
                    dayFilter: { key in
                        localSelectedTime.days[key] != nil || key.hasPrefix(monthPrefix) || (key >= timeSpanStart && key <= timeSpanEnd)
                    }
                )
                localEstimatedDayKeys.formUnion(remoteTime.estimatedDayKeys)
                timeContributions.append(contentsOf: remoteTime.maps)
                remoteIdsMonth.formUnion(remoteTime.targetMonthDeviceIds)
            }
        }

        let (todayVal, todayRawBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages(todayInputs)
        let (weekVal, weekRawBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages(weekInputs)
        let (monthVal, monthRawBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages(monthInputs)
        let (dailyVal, dailyModelSources) = ExternalParsersLogic.combineAttributedDailyBreakdowns(perSourceDailyLists)

        let todayBreakdown = todayRawBreakdown.withDailyModelSources(dailyModelSources)
        let weekBreakdown = weekRawBreakdown.withDailyModelSources(dailyModelSources)
        let monthBreakdown = monthRawBreakdown.withDailyModelSources(dailyModelSources)

        let timeRes = ExternalParsersLogic.combineAttributedTimeDays(timeContributions)
        let combinedEstimatedKeys = timeRes.estimatedDayKeys.union(localEstimatedDayKeys)
        let timeVal: TimeData? = (hasAnyLocalTime || !timeRes.days.isEmpty) ? TimeData(gapMinutes: gapMinutes, days: timeRes.days) : nil

        // Per-week range intersection (never propagate today's week failure to unrelated weeks in the month, S2)!
        let weekInTargetMonth = selectedWeekKeys.contains { $0.hasPrefix(monthPrefix) }
        let weekRangeFailed = usageSources.contains { src in
            (failedTimeRangesBySource[src] ?? []).contains { $0.intersects(dayKeys: selectedWeekKeys) }
        }
        let selectedWeekPartial = weekRangeFailed || (weekInTargetMonth && !monthBreakdown.isComplete)

        // P1-01: Neighbor-only prior-month archive/remote time MUST NOT masquerade as valid target-month data when all local scans failed!
        let hasTargetMonthTime = timeRes.days.keys.contains(where: { $0.hasPrefix(monthPrefix) })
        let hasTargetMonthContent = !UsageStateLogic.isEffectivelyEmpty(month: monthVal, dailyBreakdown: dailyVal, time: nil) || hasTargetMonthTime
        let allMissingWithoutRemote = !usageSources.isEmpty
            && usageSources.allSatisfy { batch.bySource[$0] == nil }
            && !monthBreakdown.hasRemoteData
            && !todayBreakdown.hasRemoteData
            && !hasTargetMonthContent

        if allMissingWithoutRemote {
            let allFailed = usageSources.allSatisfy(batch.failedSources.contains)
            currentMonthNeighborWeekFallback = (allFailed && !timeRes.days.isEmpty) ? NeighborOnlyWeekTimeFallback(
                identity: expectedIdentity,
                time: TimeData(gapMinutes: gapMinutes, days: timeRes.days),
                estimatedDayKeys: combinedEstimatedKeys,
                overlappedDayKeys: timeRes.overlappedDayKeys
            ) : nil
            let phase: LoadPhase<CurrentMonthBundle> = allFailed
                ? UsageStateLogic.classifyCurrentMonth(today: nil, week: nil, month: nil, dailyBreakdown: nil, time: nil, scriptSucceeded: false, cached: nil)
                : .loading(cached: nil)
            assign(\.currentMonthResult, nil)
            assign(\.currentMonthAttributions, [.today: todayBreakdown, .week: weekBreakdown, .month: monthBreakdown])
            assign(\.currentDailyModelSources, [:])
            assign(\.currentTimeHasMergedOverlaps, false)
            assign(\.currentTimeHasEstimatedDuration, false)
            assign(\.currentMonthData, nil)
            assign(\.currentTimeData, nil)
            assign(\.currentMonthLoadPhase, applyIntermediateLoading ? refreshQueue.phaseForIntermediateResult(phase) : phase)
            recomputeTimeToday(now: effNow)
            if isCurrentMonth {
                setDisplayedMonthFields(today: nil, week: nil, month: nil, daily: nil, time: nil)
            }
            bumpSpecimenRevision()
            return
        }

        let bundle = CurrentMonthBundle(today: todayVal, week: weekVal, month: monthVal, dailyBreakdown: dailyVal, time: timeVal)
        let nextAttributions: [UsagePeriodScope: UsageSourceBreakdown] = [
            .today: todayBreakdown,
            .week: weekBreakdown,
            .month: monthBreakdown,
        ]
        let completenessByScope: [UsagePeriodScope: SpecimenScopeCompleteness] = [
            .today: todayBreakdown.isComplete ? .complete : .partial,
            .week: weekBreakdown.isComplete ? .complete : .partial,
            .month: monthBreakdown.isComplete ? .complete : .partial,
        ]
        let currentAuthEpoch = scanAuth.snapshot().epoch
        let isPinnable = batch.scanCompleted
            && batch.scanAuthEpoch == currentAuthEpoch
            && dataSources.effectiveUsageSources.isSubset(of: batch.terminalSources)
        let identified = IdentifiedCurrentMonthResult(
            identity: expectedIdentity,
            bundle: bundle,
            attributions: nextAttributions,
            completenessByScope: completenessByScope,
            failedSourcesByScope: [.today: failedToday, .week: failedWeek, .month: failedMonth],
            partialSourcesByScope: [
                .today: todayBreakdown.partialSources,
                .week: weekBreakdown.partialSources,
                .month: monthBreakdown.partialSources,
            ],
            dailyModelSources: dailyModelSources,
            timeEstimatedDayKeys: combinedEstimatedKeys,
            timeOverlappedDayKeys: timeRes.overlappedDayKeys,
            contributingRemoteDeviceIdsByScope: [
                .today: remoteIdsToday,
                .week: remoteIdsWeek,
                .month: remoteIdsMonth,
            ],
            localWorkspaceCostByScope: [
                .today: todayBreakdown.localWorkspaceCostByName,
                .week: weekBreakdown.localWorkspaceCostByName,
                .month: monthBreakdown.localWorkspaceCostByName,
            ],
            selectedWeekTimeIsPartial: selectedWeekPartial,
            isPinnableCompletedBatch: isPinnable,
            failedTimeDateRangesBySource: failedTimeRangesBySource,
            batchCoveredSources: batch.enabledSources,
            batchTerminalSources: batch.terminalSources,
            batchScanAuthEpoch: batch.scanAuthEpoch,
            batchDataRevision: batch.dataRevision
        )

        currentMonthNeighborWeekFallback = nil
        assign(\.currentMonthResult, identified)
        assign(\.currentMonthAttributions, nextAttributions)
        assign(\.currentDailyModelSources, dailyModelSources)
        assign(\.currentTimeHasMergedOverlaps, timeRes.hasOverlaps(withPrefix: monthPrefix))
        assign(\.currentTimeHasEstimatedDuration, combinedEstimatedKeys.contains { $0.hasPrefix(monthPrefix) })

        let phase: LoadPhase<CurrentMonthBundle> = .loaded(bundle)
        assign(\.currentMonthData, monthVal)
        assign(\.currentTimeData, timeVal)
        assign(\.currentMonthLoadPhase, applyIntermediateLoading ? refreshQueue.phaseForIntermediateResult(phase) : phase)
        recomputeTimeToday(now: effNow)
        if isCurrentMonth {
            setDisplayedMonthFields(today: todayVal, week: weekVal, month: monthVal, daily: dailyVal, time: timeVal)
            if selectedTab == .cost && isPanelVisible { refreshGitOutcomesIfNeeded(force: persistRefreshGit) }
        }
        bumpSpecimenRevision()
    }

    private func applyCurrentMonthMultiSourceResults(
        _ scanned: [AgentSource: ScanResults],
        hasLocalData: [AgentSource: Bool],
        failedSources: Set<AgentSource>,
        scanCalendar: ScanCalendarIdentity,
        scanAuthEpoch: UInt64,
        generation: UInt64,
        weekStart: String?,
        persist: Bool
    ) {
        // Match queue generation FIRST so a cancelled/superseded callback NEVER clears or corrupts a newer flight (M1)!
        guard refreshQueue.isCurrent(generation: generation) else { return }

        let applyNow = nowProvider()
        // Validate thread-safe authorization epoch BEFORE any archive/sync/cache side effects (P0-04)!
        guard scanAuth.isAuthorized(epoch: scanAuthEpoch, timeZoneId: scanCalendar.timeZoneId) else {
            completeRefreshQueueAndCheckFollowUp(generation: generation)
            return
        }
        // Validate FULL calendar identity (localDayKey, weekStartDayKey, year, month, timeZoneId) before committing (P0-02)!
        let liveCal = currentCalendarIdentity(now: applyNow)
        guard scanCalendar == liveCal else {
            _ = reconcileClockAndTimeZoneIfNeeded(now: applyNow)
            let req = refreshQueue.beginRequest(force: true)
            if req.shouldStartNow {
                startCurrentMonthScanRefresh(force: req.effectiveForce, generation: req.generation)
            } else {
                completeRefreshQueueAndCheckFollowUp(generation: generation)
            }
            return
        }

        var activeScanned: [AgentSource: ScanResults] = [:]
        var activeLocalData: [AgentSource: Bool] = [.antigravity: true]
        for src in dataSources.orderedEnabledSources {
            if let res = scanned[src] { activeScanned[src] = res }
            if let has = hasLocalData[src] { activeLocalData[src] = has }
        }
        let activeFailed = failedSources.intersection(dataSources.enabledSources)
        monthDataRevision &+= 1
        currentMonthScanBatch = CurrentMonthScanBatch(
            calendarIdentity: scanCalendar,
            enabledSources: dataSources.enabledSources,
            scanAuthEpoch: scanAuthEpoch,
            dataRevision: monthDataRevision,
            bySource: activeScanned,
            completedSources: Set(activeScanned.keys),
            failedSources: activeFailed,
            hasLocalData: activeLocalData,
            scanCompleted: true
        )
        if sourceHasLocalData != activeLocalData { sourceHasLocalData = activeLocalData }

        if persist {
            let curMonthSpan = DateRangeSpan(start: "\(scanCalendar.yearMonthKey)-01", end: scanCalendar.localDayKey)
            for src in dataSources.orderedEnabledSources {
                if let res = activeScanned[src] {
                    let tStatus: YearTimeSourceAvailability = (res.monthStatus == .partial || res.weekStatus == .partial) ? .partial : .available
                    recordLocalScanData(
                        daily: res.daily,
                        time: res.time,
                        for: src,
                        sourceTimeStatus: tStatus,
                        coveredRange: res.coveredRange ?? curMonthSpan,
                        scanStatus: res.monthStatus,
                        partialDayKeys: Self.expandDateRangeSpans(res.failedDateRanges),
                        timeZoneId: scanCalendar.timeZoneId
                    )
                    if let crossDaily = res.crossMonthDaily, !crossDaily.isEmpty {
                        recordLocalScanData(
                            daily: crossDaily,
                            time: nil,
                            for: src,
                            sourceTimeStatus: tStatus,
                            coveredRange: nil,
                            scanStatus: res.weekStatus,
                            timeZoneId: scanCalendar.timeZoneId
                        )
                    }
                } else if activeFailed.contains(src) {
                    // P0-03: Failed current-month scan MUST invalidate any previously `.available`/`.partial` cached year!
                    recordLocalScanData(
                        daily: nil,
                        time: nil,
                        for: src,
                        sourceTimeStatus: .failed,
                        coveredRange: curMonthSpan,
                        scanStatus: .failed,
                        timeZoneId: scanCalendar.timeZoneId
                    )
                }
            }
            if let agy = activeScanned[.antigravity], agy.monthStatus == .complete {
                let weekIsComplete = (agy.weekStatus == .complete)
                saveCache(
                    year: scanCalendar.year,
                    month: scanCalendar.month,
                    data: agy.month,
                    daily: agy.daily,
                    week: weekIsComplete ? agy.week : nil,
                    weekStart: weekIsComplete ? weekStart : nil,
                    time: agy.time,
                    timeZoneId: scanCalendar.timeZoneId,
                    snapshotDayKey: scanCalendar.localDayKey,
                    weekComplete: weekIsComplete,
                    monthComplete: true,
                    scanCompleted: true,
                    weekHasDroppedWorkspaceRows: agy.weekHasDroppedWorkspaceRows,
                    localWorkspaceEvidenceComplete: false
                )
            }
        }
        assign(\.lastUpdate, applyNow)
        if let ws = weekStart { currentWeekStartKey = ws }
        projectCurrentMonthFromMemory(now: applyNow, applyIntermediateLoading: true, persistRefreshGit: persist)
        completeRefreshQueueAndCheckFollowUp(generation: generation)
    }

    private func startCurrentMonthScanRefresh(force: Bool, generation: UInt64) {
        let enabledSources = dataSources.orderedEnabledSources
        let enabledMask = dataSources.enabledSourcesMask
        let authSnap = scanAuth.snapshot()
        let tz = timeZoneProvider()
        let hooks = scannerHooks
        let auth = scanAuth
        let cachedFP = lastScanFingerprintCache

        _ = enqueueTrackedScanWork { [weak self] in
            guard let self = self else { return }
            func finishAbortedOnMain() {
                self.dispatchToMain { [weak self] in
                    self?.completeRefreshQueueAndCheckFollowUp(generation: generation)
                }
            }
            guard auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: authSnap.timeZoneId) else {
                finishAbortedOnMain()
                return
            }

            let now = self.nowProvider()
            let scanCal = ScanCalendarIdentity.make(now: now, timeZone: tz)
            guard auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: scanCal.timeZoneId) else {
                finishAbortedOnMain()
                return
            }

            let ym = scanCal.yearMonthKey
            let firstOfMonth = "\(ym)-01"
            let weekCrossesMonth = scanCal.weekStartDayKey < firstOfMonth
            let fp = self.computeScanFingerprint(
                monthKey: ym,
                dayKey: scanCal.localDayKey,
                weekCrossesMonth: weekCrossesMonth,
                enabledSources: enabledSources,
                enabledSourcesMask: enabledMask,
                timeZone: tz,
                externalAuthGuard: { src in
                    auth.makeExternalAuthGuard(epoch: authSnap.epoch, source: src, timeZoneId: scanCal.timeZoneId)
                }
            )
            guard auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: scanCal.timeZoneId) else {
                finishAbortedOnMain()
                return
            }

            if !force,
               let fp,
               let hit = cachedFP,
               hit.fingerprint == fp,
               hit.calendarIdentity == scanCal,
               hit.scanAuthEpoch == authSnap.epoch,
               hit.enabledSourcesMask == enabledMask {
                self.dispatchToMain { [weak self] in
                    self?.applyCurrentMonthMultiSourceResults(
                        hit.bySource,
                        hasLocalData: hit.hasLocalData,
                        failedSources: hit.failedSources,
                        scanCalendar: scanCal,
                        scanAuthEpoch: authSnap.epoch,
                        generation: generation,
                        weekStart: hit.weekStart,
                        persist: false
                    )
                }
                return
            }

            let monthRangeSpec = "\(firstOfMonth):\(scanCal.localDayKey)"
            let monthSpan = DateRangeSpan(start: firstOfMonth, end: scanCal.localDayKey)
            let prevMonthEdgeEnd = Self.previousDayKey(before: firstOfMonth)
            let priorMonthWeekRange: String? = weekCrossesMonth ? "\(scanCal.weekStartDayKey):\(scanCal.localDayKey)" : nil
            let neighborEdges = Self.neighborMonthEdgeRanges(year: scanCal.year, month: scanCal.month, clampEndDayKey: scanCal.localDayKey)
                .filter { edge in
                    // Skip edge already covered by today's cross-month week scan.
                    if weekCrossesMonth, let prevEnd = prevMonthEdgeEnd, edge.start >= scanCal.weekStartDayKey && edge.end <= prevEnd {
                        return false
                    }
                    return true
                }

            let (bySource, hasLocalMap, failedSet, weekStart): ([AgentSource: ScanResults], [AgentSource: Bool], Set<AgentSource>, String) = autoreleasepool {
                let ws = scanCal.weekStartDayKey
                let extSources = enabledSources.filter { $0 != .antigravity }

                var extResults: [AgentSource: (ScanResults, Bool)] = [:]
                var extFailed = Set<AgentSource>()
                var extHasLocalFallback: [AgentSource: Bool] = [:]
                let extLock = NSLock()
                let extGroup = DispatchGroup()

                if !extSources.isEmpty {
                    extGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        var localExt: [AgentSource: (ScanResults, Bool)] = [:]
                        var localFailed = Set<AgentSource>()
                        var localFallbackFlags: [AgentSource: Bool] = [:]
                        for src in extSources {
                            let srcGuard = auth.makeExternalAuthGuard(epoch: authSnap.epoch, source: src, timeZoneId: scanCal.timeZoneId)
                            guard srcGuard.isCurrent() else { break }
                            autoreleasepool {
                                let (extOpt, extDiag) = hooks.scanExternalRange(src, monthRangeSpec, now, tz, srcGuard)
                                guard srcGuard.isCurrent() else { return }
                                if let ext = extOpt, !extDiag.isFailed {
                                    let extDaily = ext.dailyBreakdown(forYearMonth: ym)
                                    let extToday = Self.deriveExternalToday(ext.allDays, dayKey: scanCal.localDayKey)
                                    let initWeek = Self.deriveWeekFromDaysDetailed(ext.allDays, weekStartKey: ws, weekEndKey: scanCal.weekEndDayKey)
                                    var extWeek = initWeek.period
                                    var weekHasDropped = initWeek.hasWorkspaceCoverageGap
                                    var extTime: TimeData? = ext.time
                                    var crossMonthDaily: [DailyUsage]? = nil
                                    var weekStatus: SourceScanStatus = extDiag.status
                                    var failedRanges: [DateRangeSpan] = extDiag.isPartial ? [monthSpan] : []
                                    let todayPaths = Self.scopedWorkspacePaths(
                                        fromDayPaths: ext.workspacePathsByDay,
                                        fallbackAllPaths: ext.workspaceDistinctPathsByName,
                                        startDayKey: scanCal.localDayKey,
                                        endDayKey: scanCal.localDayKey,
                                        activePeriod: extToday
                                    )
                                    let monthPaths = Self.scopedWorkspacePaths(
                                        fromDayPaths: ext.workspacePathsByDay,
                                        fallbackAllPaths: ext.workspaceDistinctPathsByName,
                                        startDayKey: firstOfMonth,
                                        endDayKey: scanCal.localDayKey,
                                        activePeriod: ext.period
                                    )
                                    var weekPaths = Self.scopedWorkspacePaths(
                                        fromDayPaths: ext.workspacePathsByDay,
                                        fallbackAllPaths: ext.workspaceDistinctPathsByName,
                                        startDayKey: max(ws, firstOfMonth),
                                        endDayKey: min(scanCal.weekEndDayKey, scanCal.localDayKey),
                                        activePeriod: extWeek
                                    )
                                    var covStart = firstOfMonth
                                    var covEnd = scanCal.localDayKey

                                    if let crossRange = priorMonthWeekRange {
                                        guard srcGuard.isCurrent() else { return }
                                        let crossFailedSpan = DateRangeSpan(start: ws, end: prevMonthEdgeEnd ?? scanCal.localDayKey)
                                        let (crossExt, crossDiag) = hooks.scanExternalRange(src, crossRange, now, tz, srcGuard)
                                        guard srcGuard.isCurrent() else { return }
                                        if let crossExt, !crossDiag.isFailed {
                                            // P0-05: Never allow a partial cross-month backfill to overwrite complete current-month days!
                                            let priorDays = crossExt.allDays.filter { $0.dateString >= ws && $0.dateString < firstOfMonth }
                                            if crossDiag.isComplete {
                                                let crossWeek = Self.deriveWeekFromDaysDetailed(crossExt.allDays, weekStartKey: ws, weekEndKey: scanCal.weekEndDayKey)
                                                extWeek = crossWeek.period
                                                weekHasDropped = crossWeek.hasWorkspaceCoverageGap
                                                let crossTimeSlice = Self.filterTimeData(
                                                    crossExt.time,
                                                    matching: { extDiag.isComplete ? ($0 >= ws && $0 < firstOfMonth) : ($0 >= ws && $0 <= scanCal.localDayKey) }
                                                )
                                                extTime = UsageParser.mergeTimeData(base: extTime, override: crossTimeSlice)
                                                covStart = min(covStart, ws)
                                            } else {
                                                let currentMonthWeekDays = ext.allDays.filter { $0.dateString >= firstOfMonth && $0.dateString <= scanCal.weekEndDayKey }
                                                let combinedWeek = Self.deriveWeekFromDaysDetailed(priorDays + currentMonthWeekDays, weekStartKey: ws, weekEndKey: scanCal.weekEndDayKey)
                                                extWeek = combinedWeek.period
                                                weekHasDropped = combinedWeek.hasWorkspaceCoverageGap
                                                let priorTimeSlice = Self.filterTimeData(crossExt.time, matching: { $0 >= ws && $0 < firstOfMonth })
                                                extTime = UsageParser.mergeTimeData(base: extTime, override: priorTimeSlice)
                                                weekStatus = .partial
                                                failedRanges.append(crossFailedSpan)
                                            }
                                            let crossPathEnd = (crossDiag.isComplete && !extDiag.isComplete)
                                                ? scanCal.localDayKey
                                                : (prevMonthEdgeEnd ?? scanCal.localDayKey)
                                            let crossWeekPaths = Self.scopedWorkspacePaths(
                                                fromDayPaths: crossExt.workspacePathsByDay,
                                                fallbackAllPaths: crossExt.workspaceDistinctPathsByName,
                                                startDayKey: ws,
                                                endDayKey: crossPathEnd,
                                                activePeriod: extWeek
                                            )
                                            for (name, paths) in crossWeekPaths {
                                                weekPaths[name, default: []].formUnion(paths)
                                            }
                                            if !priorDays.isEmpty { crossMonthDaily = priorDays }
                                        } else {
                                            weekStatus = .partial
                                            failedRanges.append(crossFailedSpan)
                                        }
                                    }

                                    for edge in neighborEdges {
                                        guard srcGuard.isCurrent() else { break }
                                        let edgeSpan = DateRangeSpan(start: edge.start, end: edge.end)
                                        let (edgeExt, edgeDiag) = hooks.scanExternalRange(src, "\(edge.start):\(edge.end)", now, tz, srcGuard)
                                        guard srcGuard.isCurrent() else { break }
                                        if let edgeExt, !edgeDiag.isFailed {
                                            let clippedEdgeTime = Self.filterTimeData(edgeExt.time, matching: { $0 >= edge.start && $0 <= edge.end })
                                            extTime = UsageParser.mergeTimeData(base: extTime, override: clippedEdgeTime)
                                            if edgeDiag.isComplete {
                                                if edge.end < firstOfMonth { covStart = min(covStart, edge.start) }
                                                if edge.start > scanCal.localDayKey { covEnd = max(covEnd, edge.end) }
                                            } else {
                                                failedRanges.append(edgeSpan)
                                            }
                                        } else {
                                            failedRanges.append(edgeSpan)
                                        }
                                    }

                                    let coveredRange: DateRangeSpan? = DateRangeSpan(start: covStart, end: covEnd)
                                    localExt[src] = (
                                        ScanResults(
                                            today: extToday,
                                            week: extWeek,
                                            month: ext.period,
                                            daily: extDaily,
                                            time: extTime,
                                            crossMonthDaily: crossMonthDaily,
                                            todayStatus: extDiag.status,
                                            weekStatus: weekStatus,
                                            monthStatus: extDiag.status,
                                            failedDateRanges: failedRanges,
                                            workspaceDistinctPathsByName: monthPaths,
                                            todayWorkspacePathsByName: todayPaths,
                                            weekWorkspacePathsByName: weekPaths,
                                            monthWorkspacePathsByName: monthPaths,
                                            coveredRange: coveredRange,
                                            weekHasDroppedWorkspaceRows: weekHasDropped
                                        ),
                                        ext.hasAnyLocalData
                                    )
                                } else {
                                    guard srcGuard.isCurrent() else { return }
                                    localFailed.insert(src)
                                    // Re-verify per-source authorization BEFORE and DURING calling hasExternalLocalData (S1 + P0-A)!
                                    if srcGuard.isCurrent() {
                                        localFallbackFlags[src] = hooks.hasExternalLocalData(src, srcGuard)
                                    }
                                }
                            }
                        }
                        extLock.withLock {
                            extResults = localExt
                            extFailed = localFailed
                            extHasLocalFallback = localFallbackFlags
                        }
                        extGroup.leave()
                    }
                }

                let agyRes: ScanResults? = autoreleasepool {
                    guard auth.isAuthorized(epoch: authSnap.epoch, source: .antigravity, timeZoneId: scanCal.timeZoneId) else { return nil }
                    let (monthReport, monthDiag) = hooks.scanAGYRange(monthRangeSpec, now, tz)
                    guard let monthReport, !monthDiag.isFailed else { return nil }
                    let daily = monthReport.dailyBreakdown(forYearMonth: ym)
                    let t = Self.deriveLocalToday(daily, dayKey: scanCal.localDayKey)
                    let initWeek = Self.deriveWeekFromDaysDetailed(daily ?? [], weekStartKey: ws, weekEndKey: scanCal.weekEndDayKey)
                    var w = initWeek.period
                    var weekHasDropped = initWeek.hasWorkspaceCoverageGap
                    var mergedTime: TimeData? = monthReport.time
                    var crossMonthDaily: [DailyUsage]? = nil
                    var weekStatus: SourceScanStatus = monthDiag.status
                    var failedRanges: [DateRangeSpan] = monthDiag.isPartial ? [monthSpan] : []
                    let todayPaths = Self.scopedWorkspacePaths(
                        fromDayPaths: monthReport.workspacePathsByDay,
                        fallbackAllPaths: monthReport.workspaceDistinctPathsByName,
                        startDayKey: scanCal.localDayKey,
                        endDayKey: scanCal.localDayKey,
                        activePeriod: t
                    )
                    let monthPaths = Self.scopedWorkspacePaths(
                        fromDayPaths: monthReport.workspacePathsByDay,
                        fallbackAllPaths: monthReport.workspaceDistinctPathsByName,
                        startDayKey: firstOfMonth,
                        endDayKey: scanCal.localDayKey,
                        activePeriod: monthReport.period
                    )
                    var weekPaths = Self.scopedWorkspacePaths(
                        fromDayPaths: monthReport.workspacePathsByDay,
                        fallbackAllPaths: monthReport.workspaceDistinctPathsByName,
                        startDayKey: max(ws, firstOfMonth),
                        endDayKey: min(scanCal.weekEndDayKey, scanCal.localDayKey),
                        activePeriod: w
                    )
                    var covStart = firstOfMonth
                    var covEnd = scanCal.localDayKey

                    if let crossRange = priorMonthWeekRange {
                        guard auth.isAuthorized(epoch: authSnap.epoch, source: .antigravity, timeZoneId: scanCal.timeZoneId) else { return nil }
                        let crossFailedSpan = DateRangeSpan(start: ws, end: prevMonthEdgeEnd ?? scanCal.localDayKey)
                        let (crossReport, crossDiag) = hooks.scanAGYRange(crossRange, now, tz)
                        if let crossReport, !crossDiag.isFailed {
                            // P0-05: Never allow a partial cross-month backfill to overwrite complete current-month days!
                            let priorDays = crossReport.dailyBreakdown.filter { $0.dateString >= ws && $0.dateString < firstOfMonth }
                            if crossDiag.isComplete {
                                w = crossReport.period
                                weekHasDropped = false
                                let crossTimeSlice = Self.filterTimeData(
                                    crossReport.time,
                                    matching: { monthDiag.isComplete ? ($0 >= ws && $0 < firstOfMonth) : ($0 >= ws && $0 <= scanCal.localDayKey) }
                                )
                                mergedTime = UsageParser.mergeTimeData(base: mergedTime, override: crossTimeSlice)
                                covStart = min(covStart, ws)
                            } else {
                                let currentMonthWeekDays = (daily ?? []).filter { $0.dateString >= firstOfMonth && $0.dateString <= scanCal.weekEndDayKey }
                                let combinedWeek = Self.deriveWeekFromDaysDetailed(priorDays + currentMonthWeekDays, weekStartKey: ws, weekEndKey: scanCal.weekEndDayKey)
                                w = combinedWeek.period
                                weekHasDropped = combinedWeek.hasWorkspaceCoverageGap
                                let priorTimeSlice = Self.filterTimeData(crossReport.time, matching: { $0 >= ws && $0 < firstOfMonth })
                                mergedTime = UsageParser.mergeTimeData(base: mergedTime, override: priorTimeSlice)
                                weekStatus = .partial
                                failedRanges.append(crossFailedSpan)
                            }
                            let crossPathEnd = (crossDiag.isComplete && !monthDiag.isComplete)
                                ? scanCal.localDayKey
                                : (prevMonthEdgeEnd ?? scanCal.localDayKey)
                            let crossWeekPaths = Self.scopedWorkspacePaths(
                                fromDayPaths: crossReport.workspacePathsByDay,
                                fallbackAllPaths: crossReport.workspaceDistinctPathsByName,
                                startDayKey: ws,
                                endDayKey: crossPathEnd,
                                activePeriod: w
                            )
                            for (name, paths) in crossWeekPaths {
                                weekPaths[name, default: []].formUnion(paths)
                            }
                            if !priorDays.isEmpty { crossMonthDaily = priorDays }
                        } else {
                            weekStatus = .partial
                            failedRanges.append(crossFailedSpan)
                        }
                    }

                    for edge in neighborEdges {
                        guard auth.isAuthorized(epoch: authSnap.epoch, source: .antigravity, timeZoneId: scanCal.timeZoneId) else { break }
                        let edgeSpan = DateRangeSpan(start: edge.start, end: edge.end)
                        let (edgeReport, edgeDiag) = hooks.scanAGYRange("\(edge.start):\(edge.end)", now, tz)
                        if let edgeReport, !edgeDiag.isFailed {
                            let clippedEdgeTime = Self.filterTimeData(edgeReport.time, matching: { $0 >= edge.start && $0 <= edge.end })
                            mergedTime = UsageParser.mergeTimeData(base: mergedTime, override: clippedEdgeTime)
                            if edgeDiag.isComplete {
                                if edge.end < firstOfMonth { covStart = min(covStart, edge.start) }
                                if edge.start > scanCal.localDayKey { covEnd = max(covEnd, edge.end) }
                            } else {
                                failedRanges.append(edgeSpan)
                            }
                        } else {
                            failedRanges.append(edgeSpan)
                        }
                    }

                    let coveredRange: DateRangeSpan? = DateRangeSpan(start: covStart, end: covEnd)
                    return ScanResults(
                        today: t,
                        week: w,
                        month: monthReport.period,
                        daily: daily,
                        time: mergedTime,
                        crossMonthDaily: crossMonthDaily,
                        todayStatus: monthDiag.status,
                        weekStatus: weekStatus,
                        monthStatus: monthDiag.status,
                        failedDateRanges: failedRanges,
                        workspaceDistinctPathsByName: monthPaths,
                        todayWorkspacePathsByName: todayPaths,
                        weekWorkspacePathsByName: weekPaths,
                        monthWorkspacePathsByName: monthPaths,
                        coveredRange: coveredRange,
                        weekHasDroppedWorkspaceRows: weekHasDropped
                    )
                }

                if !extSources.isEmpty { extGroup.wait() }
                let (finishedExt, finishedExtFailed, finishedExtFlags) = extLock.withLock { (extResults, extFailed, extHasLocalFallback) }

                var allBySource: [AgentSource: ScanResults] = [:]
                var allFailed = finishedExtFailed
                var localFlags: [AgentSource: Bool] = [.antigravity: agyRes != nil]
                if let agyRes {
                    allBySource[.antigravity] = agyRes
                } else {
                    allFailed.insert(.antigravity)
                }
                for src in extSources {
                    if let pair = finishedExt[src] {
                        allBySource[src] = pair.0
                        localFlags[src] = pair.1
                    } else if let flag = finishedExtFlags[src] {
                        localFlags[src] = flag
                    }
                }
                return (allBySource, localFlags, allFailed, ws)
            }

            if !self.panelVisibleBox.matches(1) {
                self.usageScanner.trimIdleMemory()
                ExternalUsageScanner.shared.trimIdleMemory()
            }

            self.dispatchToMain { [weak self] in
                guard let self = self else { return }
                let allSourcesClean = failedSet.isEmpty && enabledSources.allSatisfy { src in
                    guard let r = bySource[src] else { return false }
                    return r.todayStatus == .complete && r.weekStatus == .complete && r.monthStatus == .complete && r.failedDateRanges.isEmpty
                }
                // ONLY cache scan fingerprint when EVERY enabled source completed cleanly with 0 failures/partials (M4)!
                if self.refreshQueue.isCurrent(generation: generation),
                   auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: scanCal.timeZoneId) {
                    if allSourcesClean, let fp {
                        self.lastScanFingerprintCache = FingerprintScanCache(
                            fingerprint: fp,
                            calendarIdentity: scanCal,
                            scanAuthEpoch: authSnap.epoch,
                            enabledSourcesMask: enabledMask,
                            bySource: bySource,
                            failedSources: failedSet,
                            hasLocalData: hasLocalMap,
                            weekStart: weekStart
                        )
                    } else {
                        self.lastScanFingerprintCache = nil
                    }
                }
                // Always deliver to `applyCurrentMonthMultiSourceResults` even if all local sources failed,
                // so same-scope remote data still merges honestly before classifying!
                self.applyCurrentMonthMultiSourceResults(
                    bySource,
                    hasLocalData: hasLocalMap,
                    failedSources: failedSet,
                    scanCalendar: scanCal,
                    scanAuthEpoch: authSnap.epoch,
                    generation: generation,
                    weekStart: weekStart,
                    persist: true
                )
            }
        }
    }

    private func completeRefreshQueueAndCheckFollowUp(generation: UInt64) {
        switch refreshQueue.completeAction(generation: generation) {
        case .ignored:
            return
        case .runFollowUp(let force, let nextGen):
            let expectedId = expectedCurrentMonthIdentity()
            let compatibleCached = (currentMonthResult?.identity.isScopeCompatible(with: expectedId) == true) ? currentMonthResult?.bundle : nil
            assign(\.currentMonthLoadPhase, .loading(cached: compatibleCached))
            syncActiveLoadingFlag()
            startCurrentMonthScanRefresh(force: force, generation: nextGen)
        case .idle:
            syncActiveLoadingFlag()
            checkDailyWallpaperIfNeeded()
        }
    }

    // MARK: - Snapshot Cache, Shared Multi-Consumer Year Coordinator & Week Time

    private func cachePath(year: Int, month: Int) -> String { (cacheDir as NSString).appendingPathComponent("\(ymKey(year, month)).json") }

    private func saveCache(
        year: Int,
        month: Int,
        data: PeriodUsage,
        daily: [DailyUsage]? = nil,
        week: PeriodUsage? = nil,
        weekStart: String? = nil,
        time: TimeData? = nil,
        timeZoneId: String? = nil,
        snapshotDayKey: String? = nil,
        weekComplete: Bool? = nil,
        monthComplete: Bool? = nil,
        scanCompleted: Bool? = nil,
        weekHasDroppedWorkspaceRows: Bool? = nil,
        localWorkspaceEvidenceComplete: Bool? = nil
    ) {
        var snap = MonthlySnapshot(year: year, month: month, data: data, lastUpdated: nowProvider())
        snap.pricingRevision = UsageArchiveData.currentPricingRevision
        snap.dailyBreakdown = daily
        snap.week = week
        snap.weekStart = weekStart
        snap.time = time
        snap.timeZoneId = timeZoneId ?? currentTimeZoneId
        snap.snapshotDayKey = snapshotDayKey
        snap.weekComplete = weekComplete
        snap.monthComplete = monthComplete
        snap.scanCompleted = scanCompleted
        snap.weekHasDroppedWorkspaceRows = weekHasDroppedWorkspaceRows
        snap.localWorkspaceEvidenceComplete = localWorkspaceEvidenceComplete
        let path = cachePath(year: year, month: month)
        scannerQueue.async { if let raw = UsageParser.encodeSnapshot(snap) { try? raw.write(to: URL(fileURLWithPath: path), options: .atomic) } }
    }

    private func loadCacheSnapshot(year: Int, month: Int) -> MonthlySnapshot? {
        (try? Data(contentsOf: URL(fileURLWithPath: cachePath(year: year, month: month)))).flatMap(UsageParser.decodeSnapshot)
    }

    func loadCacheForCurrentMonth() {
        let now = nowProvider()
        let cal = currentCalendarIdentity(now: now)
        // Require explicit persisted timezone + dayKey + completion flags before hydrating disk snapshot (M5)!
        guard let snap = loadCacheSnapshot(year: cal.year, month: cal.month),
              snap.timeZoneId == cal.timeZoneId,
              snap.snapshotDayKey == cal.localDayKey,
              snap.monthComplete == true,
              snap.scanCompleted == true,
              SnapshotFreshnessPolicy.isFreshCurrentMonthFetch(fetchedYear: snap.year, fetchedMonth: snap.month, now: now) else {
            dropCurrentDisplayedState(to: .loading(cached: nil))
            return
        }
        let firstOfMonth = "\(cal.yearMonthKey)-01"
        let weekCrossesMonth = cal.weekStartDayKey < firstOfMonth
        let daily = snap.dailyBreakdown, empty = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        let rToday = daily != nil ? Self.deriveLocalToday(daily, dayKey: cal.localDayKey) : empty

        let rWeek: PeriodUsage
        let weekStatus: SourceScanStatus
        var weekHasDropped = false
        var failedRanges: [DateRangeSpan] = []
        if snap.weekComplete == true, let cw = snap.week, let cs = snap.weekStart, cs == cal.weekStartDayKey {
            rWeek = cw
            // P0-08: Restore persisted dropped-row coverage flag (never assume false on legacy snapshots!).
            if let persistedGap = snap.weekHasDroppedWorkspaceRows {
                weekHasDropped = persistedGap
            } else if !weekCrossesMonth, let daily {
                weekHasDropped = Self.deriveWeekFromDaysDetailed(daily, weekStartKey: cal.weekStartDayKey, weekEndKey: cal.weekEndDayKey).hasWorkspaceCoverageGap
            } else {
                weekHasDropped = true
            }
            weekStatus = .complete
        } else if !weekCrossesMonth, let daily {
            let derived = Self.deriveWeekFromDaysDetailed(daily, weekStartKey: cal.weekStartDayKey, weekEndKey: cal.weekEndDayKey)
            rWeek = derived.period
            weekHasDropped = derived.hasWorkspaceCoverageGap
            weekStatus = .complete
        } else {
            let derived = Self.deriveWeekFromDaysDetailed(daily ?? [], weekStartKey: cal.weekStartDayKey, weekEndKey: cal.weekEndDayKey)
            rWeek = derived.period
            weekHasDropped = derived.hasWorkspaceCoverageGap
            weekStatus = .partial
            if weekCrossesMonth {
                let prevEnd = Self.previousDayKey(before: firstOfMonth) ?? cal.localDayKey
                failedRanges.append(DateRangeSpan(start: cal.weekStartDayKey, end: prevEnd))
            }
        }

        let agyRes = ScanResults(
            today: rToday,
            week: rWeek,
            month: snap.data,
            daily: daily,
            time: snap.time,
            todayStatus: .complete,
            weekStatus: weekStatus,
            monthStatus: .complete,
            failedDateRanges: failedRanges,
            weekHasDroppedWorkspaceRows: weekHasDropped,
            localWorkspaceEvidenceComplete: false
        )
        // `scanCompleted: false` ensures this temporary disk snapshot can render in panel UI while Specimen waits for live scan (M5)!
        currentMonthScanBatch = CurrentMonthScanBatch(
            calendarIdentity: cal,
            enabledSources: dataSources.enabledSources,
            scanAuthEpoch: scanAuth.snapshot().epoch,
            dataRevision: monthDataRevision,
            bySource: [.antigravity: agyRes],
            completedSources: [.antigravity],
            failedSources: [],
            hasLocalData: [.antigravity: true],
            scanCompleted: false
        )
        assign(\.lastUpdate, snap.lastUpdated)
        if let ws = snap.weekStart, snap.weekComplete == true { currentWeekStartKey = ws }
        projectCurrentMonthFromMemory(now: now, applyIntermediateLoading: false, persistRefreshGit: false)
        syncActiveLoadingFlag()
    }

    private func recomputeTimeToday(now: Date? = nil) {
        let todayKey = currentCalendarIdentity(now: now).localDayKey
        assign(\.timeTodaySeconds, currentTimeData?.days[todayKey]?.totalSeconds ?? 0)
    }

    private func storeYearIntervalCache(_ entry: YearTimeCachedYear) {
        let protected: Set<Int> = [calYear(), viewingTimeYear, entry.key.year]
        yearTimeIntervalCache.store(entry, protectedYears: protected)
    }

    /// Centralized non-stalling invalidation across ALL waiting consumers (Foreground, Wallpaper, Specimen).
    /// Every affected waiting consumer either serves immediately from hot-patched cache OR gets ONE coalesced fresh flight!
    private func reconcileYearConsumersAfterInvalidation(affectedYears: Set<Int>?) {
        let now = nowProvider()
        let currentYear = currentCalendarIdentity(now: now).year
        let authSnap = scanAuth.snapshot()
        let actions = yearCoordinator.reconcileAfterInvalidation(
            affectedYears: affectedYears,
            scanAuthEpoch: authSnap.epoch,
            resolveCurrentKey: { [self] y in self.currentYearCacheKey(year: y) },
            canServeFromCache: { [self] consumer, _, key in
                guard let hit = self.yearTimeIntervalCache.entry(for: key) else { return false }
                let eff: Set<AgentSource> = (consumer == .specimen)
                    ? (self.pendingSpecimenRequest?.effectiveSources ?? self.dataSources.effectiveUsageSources)
                    : self.dataSources.effectiveUsageSources
                return self.isYearEntryWarmHit(hit, effectiveSources: eff, consumer: consumer, now: now)
            },
            dropConsumerPredicate: { [self] consumer, _ in
                // Drop obsolete foreground year wait if user already left Time.Year (P0-03).
                consumer == .foreground && !(self.selectedTab == .time && self.timeRange == .year)
            },
            remapConsumerYear: { consumer, year in
                // Migrate waiting Wallpaper consumer automatically across Dec 31 → Jan 1 rollover (S3)!
                consumer == .wallpaper ? currentYear : year
            }
        )

        for action in actions {
            switch action {
            case .cancelFlight(let fid):
                cancelYearFlights([fid])
            case .serveFromCache(let consumer, let y, let key, _):
                guard let entry = yearTimeIntervalCache.entry(for: key) else { continue }
                deliverYearEntry(entry, to: consumer, targetYear: y)
            case .startFlight(let fid, let key, _):
                startSharedYearScanFlight(flightId: fid, cacheKey: key, authSnap: authSnap)
            }
        }
    }

    private func deliverYearEntry(_ entry: YearTimeCachedYear, to consumer: YearTimeConsumer, targetYear: Int) {
        switch consumer {
        case .foreground:
            guard viewingTimeYear == targetYear else { return }
            let proj = YearTimeIntervalCache.project(entry: entry, effectiveSources: dataSources.effectiveUsageSources, consumer: .foreground)
            if proj.isAllFailed {
                let fallback: [String: Int]? = proj.days.isEmpty ? nil : proj.days
                assign(\.yearTimeProjection, proj)
                assign(\.yearLoadPhase, .failed(.scriptFailed, cached: fallback))
                assign(\.yearTimeDays, fallback)
                syncActiveLoadingFlag()
            } else {
                applyProjectedYear(proj)
            }
        case .wallpaper:
            let now = nowProvider()
            let cal = currentCalendarIdentity(now: now)
            guard targetYear == cal.year,
                  case .awaitingYearData = wallpaperState.phase else { return }
            if entry.hasAllRequestedSources(dataSources.enabledSources) {
                dispatchWallpaperEvent(.yearDataReady(todayKey: cal.localDayKey, generation: wallpaperState.yearFetchGeneration))
            } else if let wGen = wallpaperState.yearFetchGeneration {
                // Reject partial-source result for Blueprint Wallpaper (P1-04).
                dispatchWallpaperEvent(.yearDataFailed(generation: wGen, now: now.timeIntervalSince1970))
            }
        case .specimen:
            let effSources = pendingSpecimenRequest?.effectiveSources ?? dataSources.effectiveUsageSources
            let proj = YearTimeIntervalCache.project(entry: entry, effectiveSources: effSources, consumer: .specimen)
            assign(\.specimenYearProjection, proj)
            if proj.isAllFailed {
                assign(\.specimenYearPhase, .failed(.scriptFailed, cached: proj.days.isEmpty ? nil : proj.days))
            } else {
                assign(\.specimenYearPhase, .loaded(proj.days))
            }
            bumpSpecimenRevision()
        }
    }

    /// Launches ONE shared background per-source year scan for `flightId` / `cacheKey` serving Foreground, Wallpaper, and Specimen.
    private func startSharedYearScanFlight(
        flightId: UInt64,
        cacheKey: YearTimeCacheKey,
        authSnap: (epoch: UInt64, enabledSources: Set<AgentSource>, timeZoneId: String)
    ) {
        let year = cacheKey.year
        let tz = timeZoneProvider()
        let tzId = cacheKey.timeZoneId
        let now = nowProvider()
        let enabledSources = AgentSource.allCases.filter(authSnap.enabledSources.contains)
        let hooks = scannerHooks
        let auth = scanAuth

        let workItem = enqueueScanWork { [weak self] in
            guard let self = self,
                  auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: tzId) else { return }

            let agyOutcome = hooks.scanAGYYear(year, now, tz)
            let gap = agyOutcome.gapMinutes

            var extOutcomes: [AgentSource: ExternalUsageScanner.ExternalYearTimeScanOutcome] = [:]
            for src in enabledSources where src != .antigravity {
                let srcGuard = auth.makeExternalAuthGuard(epoch: authSnap.epoch, source: src, timeZoneId: tzId)
                guard srcGuard.isCurrent() else { break }
                let outcome = hooks.scanExternalYear(src, year, now, tz, srcGuard)
                guard srcGuard.isCurrent() else { break }
                extOutcomes[src] = outcome
            }

            self.dispatchToMain { [weak self] in
                guard let self = self else { return }
                _ = self.inFlightYearWorkItems.removeValue(forKey: flightId)
                let curAuthEpoch = self.scanAuth.snapshot().epoch
                let decision = self.yearCoordinator.completeFlight(
                    flightId: flightId,
                    key: cacheKey,
                    scanAuthEpoch: authSnap.epoch,
                    currentAuthEpoch: curAuthEpoch,
                    resolveCurrentKey: { [self] y in self.currentYearCacheKey(year: y) }
                )

                // Validate FULL key & authorization epoch BEFORE any archive, sync, or cache side effects (P0-04)!
                guard decision.isAuthorizedForCommit,
                      auth.isAuthorized(epoch: authSnap.epoch, timeZoneId: tzId) else {
                    return
                }

                // Persist local year scan data ONLY after full epoch + key validation!
                let yearSpan = DateRangeSpan(
                    start: String(format: "%04d-01-01", year),
                    end: String(format: "%04d-12-31", year)
                )
                if !agyOutcome.diagnostics.isFailed {
                    let agyAvail: YearTimeSourceAvailability = agyOutcome.diagnostics.isPartial ? .partial : .available
                    self.recordLocalScanData(
                        daily: nil,
                        time: agyOutcome.days.isEmpty ? nil : TimeData(gapMinutes: gap, days: agyOutcome.days),
                        for: .antigravity,
                        sourceTimeStatus: agyAvail,
                        coveredRange: agyOutcome.diagnostics.isComplete ? yearSpan : nil,
                        scanStatus: agyOutcome.diagnostics.status,
                        timeZoneId: tzId,
                        invalidateAffectedYearCache: false
                    )
                }
                for src in enabledSources where src != .antigravity && self.dataSources.isEnabled(src) {
                    if let ext = extOutcomes[src], !ext.diagnostics.isFailed {
                        let extAvail: YearTimeSourceAvailability = ext.diagnostics.isPartial ? .partial : .available
                        self.recordLocalScanData(
                            daily: nil,
                            time: ext.days.isEmpty ? nil : TimeData(gapMinutes: gap, days: ext.days),
                            for: src,
                            sourceTimeStatus: extAvail,
                            coveredRange: ext.diagnostics.isComplete ? yearSpan : nil,
                            scanStatus: ext.diagnostics.status,
                            timeZoneId: tzId,
                            invalidateAffectedYearCache: false
                        )
                    }
                }

                let includeRemote = self.syncState.isEnabled && self.archive.hasRemoteDeviceData
                let remoteSnapshot = includeRemote ? self.archive.remoteDeviceShardsSnapshot() : [:]
                let excluded = self.syncExcludedDeviceIds
                let yearPrefix = String(format: "%04d-", year)

                var perSourceDays: [AgentSource: [String: DayTimeUsage]] = [:]
                var perSourceEstimated: [AgentSource: Set<String>] = [:]
                var availability: [AgentSource: YearTimeSourceAvailability] = [:]
                var remoteBySource: [AgentSource: [[String: DayTimeUsage]]] = [:]
                var remoteIdsBySource: [AgentSource: Set<String>] = [:]
                var remoteEstimatedBySource: [AgentSource: Set<String>] = [:]

                for src in enabledSources {
                    let scannedDays: [String: DayTimeUsage]?
                    let diag: SourceScanDiagnostics
                    if src == .antigravity {
                        scannedDays = agyOutcome.diagnostics.isFailed ? nil : agyOutcome.days
                        diag = agyOutcome.diagnostics
                    } else if let ext = extOutcomes[src] {
                        scannedDays = ext.diagnostics.isFailed ? nil : ext.days
                        diag = ext.diagnostics
                    } else {
                        scannedDays = nil
                        diag = .failedAll(missingDateRanges: ["\(year)"])
                    }

                    let archivedLocal: [String: ArchivedDayTimeEntry]? = self.archiveHistoryLocally
                        ? self.localArchivedYearDaysDetailed(year: year, source: src)
                        : nil
                    // Unified timezone-aware local day selector matching Week & Month identically (M3 + P0-01 + P1-04)!
                    let localSelected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                        scanned: scannedDays,
                        archived: archivedLocal,
                        currentTimeZoneId: tzId,
                        scanStatus: diag.status,
                        dayFilter: { $0.hasPrefix(yearPrefix) }
                    )
                    perSourceDays[src] = localSelected.days
                    if !localSelected.estimatedDayKeys.isEmpty {
                        perSourceEstimated[src] = localSelected.estimatedDayKeys
                    }

                    if includeRemote {
                        let remotes = self.remoteTimeDayMaps(
                            remoteDevices: remoteSnapshot,
                            source: src,
                            excludingDeviceIds: excluded,
                            targetTimeZoneId: tzId,
                            dayFilter: { $0.hasPrefix(yearPrefix) }
                        )
                        if !remotes.maps.isEmpty {
                            remoteBySource[src] = remotes.maps
                            remoteIdsBySource[src] = remotes.deviceIds
                        }
                        if !remotes.estimatedDayKeys.isEmpty {
                            remoteEstimatedBySource[src] = remotes.estimatedDayKeys
                        }
                    }

                    let hasRemoteForSrc = !(remoteBySource[src]?.isEmpty ?? true)
                    let hasArchivedTargetYearForSrc = !localSelected.days.isEmpty
                    switch diag.status {
                    case .complete:
                        availability[src] = .available
                    case .partial:
                        availability[src] = .partial
                    case .failed:
                        availability[src] = (hasRemoteForSrc || hasArchivedTargetYearForSrc) ? .partial : .failed
                    }
                }

                let entry = YearTimeCachedYear(
                    key: cacheKey,
                    perSourceDays: perSourceDays,
                    sourceAvailability: availability,
                    remoteDaysBySource: remoteBySource,
                    remoteDeviceIdsBySource: remoteIdsBySource,
                    perSourceEstimatedDayKeys: perSourceEstimated,
                    remoteEstimatedDayKeysBySource: remoteEstimatedBySource
                )

                if availability.values.contains(where: { $0 == .available || $0 == .partial }) {
                    self.storeYearIntervalCache(entry)
                } else {
                    // M4: Full-failed year scan evicts stale cache WITHOUT bumping `yearTimeRevisions`/`yearTimeDataRevision`,
                    // preventing infinite feedback loops in Views_Time (`yearRequestKey`) and SpecimenExporter (`syncAwaitingSnapshotIfNeeded`).
                    self.yearTimeIntervalCache.removeYear(year)
                    self.yearPartialRetryNotBefore = self.yearPartialRetryNotBefore.filter { !$0.key.hasPrefix("\(year)|") }
                    if self.yearTimeProjection?.identity.year == year && !decision.deliverWaits.contains(where: { $0.consumer == .foreground }) {
                        if self.selectedTab == .time && self.timeRange == .year && self.viewingTimeYear == year {
                            let fgProj = YearTimeIntervalCache.project(entry: entry, effectiveSources: self.dataSources.effectiveUsageSources, consumer: .foreground)
                            self.assign(\.yearTimeProjection, fgProj)
                            self.assign(\.yearTimeDays, nil)
                            self.assign(\.yearLoadPhase, .failed(.scriptFailed, cached: nil))
                            self.syncActiveLoadingFlag()
                        } else {
                            self.assign(\.yearTimeProjection, nil)
                            self.assign(\.yearTimeDays, nil)
                            self.assign(\.yearLoadPhase, .idle)
                            self.syncActiveLoadingFlag()
                        }
                    }
                    if self.specimenYearProjection?.identity.year == year && !decision.deliverWaits.contains(where: { $0.consumer == .specimen }) {
                        self.assign(\.specimenYearProjection, nil)
                        self.assign(\.specimenYearPhase, .idle)
                        self.bumpSpecimenRevision()
                    }
                }

                let nowDone = self.nowProvider()
                // Track bounded partial retry backoff per consumer/scope (M4).
                for wait in decision.deliverWaits where wait.consumer != .wallpaper {
                    let eff: Set<AgentSource> = (wait.consumer == .specimen)
                        ? (self.pendingSpecimenRequest?.effectiveSources ?? self.dataSources.effectiveUsageSources)
                        : self.dataSources.effectiveUsageSources
                    let proj = YearTimeIntervalCache.project(entry: entry, effectiveSources: eff, consumer: wait.consumer)
                    let retryKey = "\(year)|\(proj.identity.effectiveSourcesMask)|\(wait.consumer.rawValue)"
                    if proj.isComplete {
                        self.yearPartialRetryNotBefore.removeValue(forKey: retryKey)
                    } else if !proj.isAllFailed {
                        self.yearPartialRetryNotBefore[retryKey] = nowDone.addingTimeInterval(Self.yearPartialRetryBackoffSeconds)
                    } else {
                        self.yearPartialRetryNotBefore.removeValue(forKey: retryKey)
                    }
                }

                for wait in decision.deliverWaits {
                    self.deliverYearEntry(entry, to: wait.consumer, targetYear: wait.year)
                }

                // If current year completed with ALL enabled sources cleanly available and Wallpaper wasn't already delivered, trigger daily check.
                let deliveredWallpaper = decision.deliverWaits.contains { $0.consumer == .wallpaper }
                let curYear = self.currentCalendarIdentity(now: nowDone).year
                if !deliveredWallpaper && year == curYear && entry.hasAllRequestedSources(self.dataSources.enabledSources) {
                    if case .awaitingYearData = self.wallpaperState.phase {
                        self.dispatchWallpaperEvent(.yearDataReady(todayKey: self.currentCalendarIdentity(now: nowDone).localDayKey, generation: self.wallpaperState.yearFetchGeneration))
                    } else {
                        self.checkDailyWallpaperIfNeeded()
                    }
                }
            }
        }
        inFlightYearWorkItems[flightId] = workItem
    }

    private func reprojectYearTimeForFilterChange() {
        let now = nowProvider()
        let clamped = SnapshotFreshnessPolicy.clampedYear(viewingTimeYear, now: now)
        let cacheKey = currentYearCacheKey(year: clamped)
        if let hit = yearTimeIntervalCache.entry(for: cacheKey) {
            let eff = dataSources.effectiveUsageSources
            let proj = YearTimeIntervalCache.project(entry: hit, effectiveSources: eff, consumer: .foreground)
            if proj.isAllFailed {
                let fallback: [String: Int]? = proj.days.isEmpty ? nil : proj.days
                assign(\.yearTimeProjection, proj)
                assign(\.yearLoadPhase, .failed(.scriptFailed, cached: fallback))
                assign(\.yearTimeDays, fallback)
                syncActiveLoadingFlag()
                return
            }
            if isYearEntryWarmHit(hit, effectiveSources: eff, consumer: .foreground, now: now) {
                applyProjectedYear(proj)
                return
            }
            // Partial entry whose retry backoff has expired -> keep visible cached partial days while re-scanning if on Time.Year (M4).
            if selectedTab == .time && timeRange == .year {
                loadYearTime(clamped, force: false)
            } else {
                applyProjectedYear(proj)
            }
            return
        }
        if selectedTab == .time && timeRange == .year {
            loadYearTime(clamped, force: false)
        } else {
            let cancelled = yearCoordinator.cancel(consumer: .foreground)
            cancelYearFlights(cancelled)
            if yearTimeDays != nil || yearTimeProjection != nil || yearLoadPhase != .idle {
                assign(\.yearTimeProjection, nil)
                assign(\.yearTimeDays, nil)
                assign(\.yearLoadPhase, .idle)
                syncActiveLoadingFlag()
            }
        }
    }

    func ensureYearTimeLoaded(for year: Int) {
        let now = nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: now)
        let clamped = SnapshotFreshnessPolicy.clampedYear(year, now: now)
        if isPreviewInjectedFixture, case .loaded = yearLoadPhase, yearTimeProjection == nil, viewingTimeYear == clamped {
            return
        }
        let expectedIdentity = currentYearProjectionIdentity(year: clamped, consumer: .foreground)
        if let cur = yearTimeProjection, cur.identity == expectedIdentity, yearLoadPhase != .idle {
            if cur.isComplete { return }
            let retryKey = "\(clamped)|\(cur.identity.effectiveSourcesMask)|\(YearTimeConsumer.foreground.rawValue)"
            if let notBefore = yearPartialRetryNotBefore[retryKey], now < notBefore {
                return
            }
        }
        loadYearTime(clamped, force: false)
    }

    func loadYearTime(_ year: Int, force: Bool = false) {
        let now = nowProvider()
        reconcileClockAndTimeZoneIfNeeded(now: now)
        let clamped = SnapshotFreshnessPolicy.clampedYear(year, now: now)
        assign(\.viewingTimeYear, clamped)
        let cacheKey = currentYearCacheKey(year: clamped)
        let identity = currentYearProjectionIdentity(year: clamped, consumer: .foreground)
        let authSnap = scanAuth.snapshot()
        let eff = dataSources.effectiveUsageSources

        if force {
            yearPartialRetryNotBefore.removeValue(forKey: "\(clamped)|\(identity.effectiveSourcesMask)|\(YearTimeConsumer.foreground.rawValue)")
        }

        let cachedEntry = yearTimeIntervalCache.entry(for: cacheKey)
        let cachedProjection = cachedEntry.map {
            YearTimeIntervalCache.project(entry: $0, effectiveSources: eff, consumer: .foreground)
        }
        let hasUsableCache = cachedEntry.map {
            isYearEntryWarmHit($0, effectiveSources: eff, consumer: .foreground, now: now)
        } ?? false

        let decision = yearCoordinator.request(
            consumer: .foreground,
            year: clamped,
            key: cacheKey,
            scanAuthEpoch: authSnap.epoch,
            force: force,
            hasUsableCache: hasUsableCache
        )

        switch decision {
        case .serveFromCache(let cancelled):
            cancelYearFlights(cancelled)
            if let proj = cachedProjection {
                applyProjectedYear(proj)
            }
        case .joinedInFlight(_, _, let cancelled):
            cancelYearFlights(cancelled)
            if yearTimeProjection?.identity != identity {
                if let proj = cachedProjection, !proj.isAllFailed {
                    assign(\.yearTimeProjection, proj)
                    assign(\.yearTimeDays, proj.days)
                    assign(\.yearLoadPhase, .loading(cached: proj.days))
                } else {
                    assign(\.yearTimeProjection, nil)
                    assign(\.yearTimeDays, nil)
                    assign(\.yearLoadPhase, .loading(cached: nil))
                }
                syncActiveLoadingFlag()
            }
        case .startFlight(let fid, _, let key, let cancelled):
            cancelYearFlights(cancelled)
            let sameScopeCached: [String: Int]? = {
                if let proj = cachedProjection, !proj.isAllFailed { return proj.days }
                if force, let cur = yearTimeProjection, cur.identity == identity, !cur.isAllFailed { return cur.days }
                return nil
            }()
            if sameScopeCached == nil {
                assign(\.yearTimeProjection, nil)
                assign(\.yearTimeDays, nil)
            } else if let proj = cachedProjection, !proj.isAllFailed {
                assign(\.yearTimeProjection, proj)
                assign(\.yearTimeDays, proj.days)
            }
            assign(\.yearLoadPhase, .loading(cached: sameScopeCached))
            syncActiveLoadingFlag()
            startSharedYearScanFlight(flightId: fid, cacheKey: key, authSnap: authSnap)
        }
    }

    func navigateTimeYear(offset: Int) {
        let target = SnapshotFreshnessPolicy.clampedYear(viewingTimeYear + offset, now: nowProvider())
        if target != viewingTimeYear { loadYearTime(target) }
    }

    func navigateTimeWeek(offset: Int) {
        let weeks = TimeLogic.weeksOfMonth(year: viewingYear, month: viewingMonth)
        guard !weeks.isEmpty else { return }
        let idx = resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) } ?? 0
        assign(\.selectedWeekMonday, weeks[min(max(idx + offset, 0), weeks.count - 1)])
        // Re-evaluate week-scoped partial / estimated / overlapped state for the newly selected week!
        if isCurrentMonth {
            if let batch = currentMonthScanBatch, batch.calendarIdentity == currentCalendarIdentity() {
                projectCurrentMonthFromMemory()
            }
        } else if let batch = historicalMonthScanBatch, batch.yearMonth == ymKey(viewingYear, viewingMonth) {
            projectHistoricalMonth(year: viewingYear, month: viewingMonth, batch: batch, cached: nil)
        }
    }

    func computeScanFingerprintForTesting(
        home: String,
        monthKey: String,
        dayKey: String,
        weekCrossesMonth: Bool,
        timeZone: TimeZone
    ) -> String? {
        computeScanFingerprint(
            monthKey: monthKey,
            dayKey: dayKey,
            weekCrossesMonth: weekCrossesMonth,
            enabledSources: dataSources.orderedEnabledSources,
            enabledSourcesMask: dataSources.enabledSourcesMask,
            timeZone: timeZone,
            homeOverride: home,
            externalAuthGuard: { _ in .alwaysAuthorized }
        )
    }

    private func computeScanFingerprint(
        monthKey: String,
        dayKey: String,
        weekCrossesMonth: Bool,
        enabledSources: [AgentSource],
        enabledSourcesMask: Int,
        timeZone: TimeZone,
        homeOverride: String? = nil,
        externalAuthGuard: @escaping @Sendable (AgentSource) -> ExternalAuthGuard
    ) -> String? {
        if homeOverride == nil, let custom = scannerHooks.customFingerprint {
            return custom(monthKey, dayKey, weekCrossesMonth, enabledSources, enabledSourcesMask, timeZone)
        }
        var hasher = Hasher(), count = 0, sawAnyRoot = false
        let home = homeOverride ?? NSHomeDirectory()
        // P0-04: Differentiate ENOENT/ENOTDIR from EACCES/EPERM/EIO — unreadable roots MUST return nil (never a cacheable fingerprint!).
        func statForFingerprint(_ path: String) -> (exists: Bool, isDir: Bool, mtime: Double, size: Int64)? {
            var st = Darwin.stat()
            if stat(path, &st) == 0 {
                let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
                return (true, (st.st_mode & S_IFMT) == S_IFDIR, mtime, Int64(st.st_size))
            }
            let err = errno
            if err == ENOENT || err == ENOTDIR {
                return (false, false, 0, 0)
            }
            return nil
        }
        func addStat(_ path: String, _ tag: UInt8, requireReadable: Bool = false) -> Bool {
            guard let st = statForFingerprint(path) else { return false }
            guard st.exists && !st.isDir else { return true }
            if requireReadable && Darwin.access(path, R_OK) != 0 { return false }
            hasher.combine(tag)
            hasher.combine(path)
            hasher.combine(st.mtime.bitPattern)
            hasher.combine(st.size)
            count += 1
            return true
        }
        for brainRoot in AGYLocator.brainDirs(home: home) {
            guard let rootStat = statForFingerprint(brainRoot) else { return nil }
            guard rootStat.exists && rootStat.isDir else { continue }
            sawAnyRoot = true
            guard let convIds = try? FileManager.default.contentsOfDirectory(atPath: brainRoot) else { return nil }
            let dbDir = ((brainRoot as NSString).deletingLastPathComponent as NSString).appendingPathComponent("conversations")
            if let dbDirStat = statForFingerprint(dbDir) {
                if dbDirStat.exists && dbDirStat.isDir && Darwin.access(dbDir, R_OK | X_OK) != 0 {
                    return nil
                }
            } else {
                return nil
            }
            hasher.combine(brainRoot)
            for id in convIds.sorted() where !id.hasPrefix(".") {
                hasher.combine(id)
                guard addStat(AGYLocator.transcriptPath(brainDir: brainRoot, conversationId: id), 1, requireReadable: true) else { return nil }
                let db = (dbDir as NSString).appendingPathComponent("\(id).db")
                guard addStat(db, 2, requireReadable: true) else { return nil }
                guard addStat(db + "-wal", 3, requireReadable: true) else { return nil }
            }
        }
        for (_, summaryDB) in AGYLocator.conversationSummariesDBPaths(home: home) {
            guard addStat(summaryDB, 4) else { return nil }
            guard addStat(summaryDB + "-wal", 5) else { return nil }
        }
        for surface in AGYSurface.allCases {
            let root = AGYLocator.surfaceRoot(home: home, surface: surface)
            guard statForFingerprint(root) != nil else { return nil }
            let convSummaryDB = ((root as NSString).appendingPathComponent("conversations") as NSString)
                .appendingPathComponent("conversation_summaries.db")
            guard addStat(convSummaryDB, 6) else { return nil }
            guard addStat(convSummaryDB + "-wal", 7) else { return nil }
            let metaJSON = ((root as NSString).appendingPathComponent("cache") as NSString)
                .appendingPathComponent("conversation_metadata.json")
            guard addStat(metaJSON, 8) else { return nil }
        }
        let pricingPath = (AGYLocator.cacheDir(home: home) as NSString)
            .appendingPathComponent(NativeUsageScanner.pricingCacheFileName)
        guard addStat(pricingPath, 9) else { return nil }
        var extFPs: [String] = []
        for src in enabledSources where src != .antigravity {
            // Re-verify per-source authorization RIGHT BEFORE and THROUGHOUT touching any external directory (S1 + P0-A)!
            let srcGuard = externalAuthGuard(src)
            guard srcGuard.isCurrent() else { return nil }
            let extFP = scannerHooks.externalFingerprint(src, srcGuard) ?? "none"
            guard srcGuard.isCurrent() else { return nil }
            // M5: Unreadable external session files / directories MUST invalidate the outer scan fingerprint!
            if extFP.contains(":err=") { return nil }
            hasher.combine(src.rawValue)
            hasher.combine(extFP)
            extFPs.append("\(src.rawValue)=\(extFP)")
            if extFP != "none" { sawAnyRoot = true }
        }
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: timeZone)
        let extSuffix = extFPs.isEmpty ? "" : "|ext=\(extFPs.joined(separator: ","))"
        return sawAnyRoot
            ? "\(hasher.finalize())|n=\(count)|m=\(enabledSourcesMask)|\(monthKey)|\(dayKey)|w=\(weekCrossesMonth)|tz=\(tzStamp)|native-v\(NativeScannerLogic.version)\(extSuffix)"
            : nil
    }
}

extension OAuthUsage {
    func asPlanQuotaSnapshot() -> PlanQuotaSnapshot {
        if let snap = planSnapshot { return snap }
        if let codex = codex {
            return PlanQuotaSnapshot(
                codex: codex,
                planTier: codex.planTier ?? planTier,
                isOfflineCached: isOfflineCached
            )
        }
        let hasFiveHour = fiveHourResetDate != nil
            || five_hour.utilization > 0
            || CoreKit.nonEmpty(five_hour.label) != nil
        let hasSevenDay = sevenDayResetDate != nil
            || seven_day.utilization > 0
            || CoreKit.nonEmpty(seven_day.label) != nil
        let fiveHourInput: PlanQuotaWindowInput? = hasFiveHour ? PlanQuotaWindowInput(
            label: five_hour.label,
            utilization: five_hour.utilization,
            resetsAt: fiveHourResetDate,
            durationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
            durationTag: "5H"
        ) : nil
        let sevenDayInput: PlanQuotaWindowInput? = hasSevenDay ? PlanQuotaWindowInput(
            label: seven_day.label,
            utilization: seven_day.utilization,
            resetsAt: sevenDayResetDate
        ) : nil

        var agyGeminiWeekly: [PlanQuotaWindowInput] = []
        var agyPartnerWeekly: [PlanQuotaWindowInput] = []
        var scoped: [PlanQuotaWindowInput] = []
        for lim in scopedModelLimits {
            guard let pct = lim.percent, pct.isFinite else { continue }
            let rawId = CoreKit.nonEmpty(lim.scope?.model?.id)
            let kind = lim.kind?.lowercased() ?? ""
            let group = lim.group?.lowercased() ?? ""
            let dur: (TimeInterval, String)? = {
                if group == "weekly" || kind == "weekly_scoped" || kind == "weekly" || kind == "weekly_all" {
                    return (QuotaPaceLogic.sevenDayWindowSeconds, "7D")
                }
                if group == "session" || kind == "session" || kind == "five_hour" {
                    return (QuotaPaceLogic.fiveHourWindowSeconds, "5H")
                }
                return PlanSummaryBuilder.verifiedWindowDuration(label: (rawId ?? "") + " " + (lim.modelDisplayName ?? ""))
            }()
            let input = PlanQuotaWindowInput(
                id: rawId,
                displayName: lim.modelDisplayName,
                label: lim.modelDisplayName,
                utilization: pct,
                resetsAt: lim.resetDate,
                durationSeconds: dur?.0,
                durationTag: dur?.1
            )
            if rawId == "gemini_weekly" {
                agyGeminiWeekly.append(input)
            } else if rawId == "claude_partner_weekly" {
                agyPartnerWeekly.append(input)
            } else {
                scoped.append(input)
            }
        }

        return PlanQuotaSnapshot(
            codex: nil,
            fiveHour: fiveHourInput,
            sevenDay: sevenDayInput,
            agyGeminiWeekly: agyGeminiWeekly,
            agyPartnerWeekly: agyPartnerWeekly,
            sevenDaySonnet: seven_day_sonnet.map {
                let dur = PlanSummaryBuilder.verifiedSonnetWindowDuration(label: $0.label)
                return PlanQuotaWindowInput(
                    label: $0.label,
                    utilization: $0.utilization,
                    resetsAt: sevenDaySonnetResetDate,
                    durationSeconds: dur?.seconds,
                    durationTag: dur?.tag
                )
            },
            scopedLimits: scoped,
            planTier: planTier,
            accountEmail: accountEmail,
            isOfflineCached: isOfflineCached,
            hasCredits: hasCredits,
            hasExtraUsageEnabled: extra_usage?.is_enabled == true
        )
    }
}
