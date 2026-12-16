import SwiftUI

// Cost / Tokens overview router, shared Hero & Scope Strip, and Classic Model Ledger.

struct UsageFocusScope: Equatable, Sendable {
    let tab: DisplayTab, period: UsagePeriodScope, monthKey: String, visualMode: TelemetryVisualMode
    let usageFilter: UsageSourceFilter, effectiveSourcesMask: Int, deviceScopeRevision: UInt64, isPanelVisible: Bool
}

@MainActor
final class ModelFocusObservable: ObservableObject {
    static let inert = ModelFocusObservable()

    @Published private(set) var focusedModelId: String? = nil
    @Published private(set) var focusedTarget: ModelFocusTarget? = nil
    private var state = ChartInspectionState<UsageFocusScope, ModelFocusTarget>(
        scope: UsageFocusScope(tab: .cost, period: .month, monthKey: "", visualMode: .instrument, usageFilter: .all, effectiveSourcesMask: 0, deviceScopeRevision: 0, isPanelVisible: false)
    )

    func syncScope(_ scope: UsageFocusScope) {
        guard self !== Self.inert else { return }
        let changed = state.syncScope(scope)
        let resolved: ModelFocusTarget? = scope.isPanelVisible ? state.target : nil
        if focusedTarget != resolved {
            focusedTarget = resolved
            focusedModelId = resolved?.rowId
        } else if changed && focusedTarget != nil {
            focusedTarget = nil
            focusedModelId = nil
        }
    }

    func setFocusedTarget(_ target: ModelFocusTarget?) {
        guard self !== Self.inert else { return }
        let next = state.scope.isPanelVisible ? target : nil
        if state.target == next && focusedTarget == next && focusedModelId == next?.rowId { return }
        state.setTarget(next)
        if focusedTarget != next {
            focusedTarget = next
        }
        if focusedModelId != next?.rowId {
            focusedModelId = next?.rowId
        }
    }

    func setFocusedModelId(_ id: String?) {
        setFocusedTarget(id.map(ModelFocusTarget.single))
    }

    func reset() {
        guard self !== Self.inert else { return }
        state.reset()
        if focusedTarget != nil {
            focusedTarget = nil
        }
        if focusedModelId != nil {
            focusedModelId = nil
        }
    }
}

/// Inert lifetime box owned via `@StateObject` on `UsageOverviewSection`.
/// Never publishes on itself so hovering any model row never re-evaluates
/// `UsageOverviewSection`, `CostInstrumentView`, `TokensInstrumentView`,
/// `UsageHeroHeader`, `UsageScopeStrip`, or `TopWorkspacesSection`.
@MainActor
final class ModelFocusBox: ObservableObject {
    let observable = ModelFocusObservable()
}

struct UsageOverviewSection: View {
    @ObservedObject var store: UsageStore
    var metricOverride: DisplayTab? = nil
    var gitOutcomes: [String: WorkspaceGitOutcome] = [:]
    var drillDownPhase: CostDrillDownPhase = .collapsed
    var onToggleDay: ((Int, DailyUsage?) -> Void)? = nil
    var onToggleWorkspace: ((WorkspaceUsage) -> Void)? = nil
    var onCollapseDrillDown: (() -> Void)? = nil
    var onOpenReplay: ((String) -> Void)? = nil
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @StateObject private var modelFocusBox = ModelFocusBox()

    private var activeMetric: DisplayTab { metricOverride ?? store.selectedTab }
    private var focusScope: UsageFocusScope {
        UsageFocusScope(
            tab: activeMetric,
            period: store.selectedPeriodScope,
            monthKey: "\(store.viewingYear)-\(store.viewingMonth)",
            visualMode: store.visualMode,
            usageFilter: store.dataSources.usageFilter,
            effectiveSourcesMask: store.dataSources.effectiveUsageSourcesMask,
            deviceScopeRevision: store.deviceScopeRevision,
            isPanelVisible: isPanelVisible
        )
    }

    private enum ResolvedUsage {
        case ready(usage: PeriodUsage, bundle: CurrentMonthBundle?, daily: [DailyUsage]?, scope: UsagePeriodScope, selectable: Bool)
        case loading, empty, failed
    }

    private func isIdentityCompatible(_ id: MonthProjectionIdentity) -> Bool {
        id.year == store.viewingYear
            && id.month == store.viewingMonth
            && id.effectiveSources == store.dataSources.effectiveUsageSources
            && id.enabledSources == store.dataSources.enabledSources
            && id.deviceScopeRevision == store.deviceScopeRevision
            && id.syncEnabled == store.syncState.isEnabled
    }

    private var resolved: ResolvedUsage {
        if store.isCurrentMonth {
            let identified = store.currentMonthResult
            let compatible = identified.map { isIdentityCompatible($0.identity) } ?? false
            switch store.effectiveCurrentMonthPhase {
            case .loaded(let b):
                // Live scans always carry an identified result; reject stale mismatched identities.
                if identified != nil && !compatible { return .loading }
                let sc = store.selectedPeriodScope
                return .ready(usage: sc == .today ? b.today : (sc == .week ? b.week : b.month), bundle: b, daily: b.dailyBreakdown, scope: sc, selectable: true)
            case .loading(cached: .some(let b)):
                guard compatible else { return .loading }
                let sc = store.selectedPeriodScope
                return .ready(usage: sc == .today ? b.today : (sc == .week ? b.week : b.month), bundle: b, daily: b.dailyBreakdown, scope: sc, selectable: true)
            case .failed(_, cached: .some(let b)):
                guard compatible else { return .failed }
                let sc = store.selectedPeriodScope
                return .ready(usage: sc == .today ? b.today : (sc == .week ? b.week : b.month), bundle: b, daily: b.dailyBreakdown, scope: sc, selectable: true)
            case .loading(cached: nil), .idle: return .loading
            case .empty: return .empty
            case .failed(_, cached: nil): return .failed
            }
        }
        let identified = store.historicalMonthResult
        let compatible = identified.map { isIdentityCompatible($0.identity) } ?? false
        switch store.effectiveHistoricalMonthPhase {
        case .loaded(let b):
            if identified != nil && !compatible { return .loading }
            return .ready(usage: b.month, bundle: nil, daily: b.dailyBreakdown, scope: .month, selectable: false)
        case .loading(cached: .some(let b)):
            guard compatible else { return .loading }
            return .ready(usage: b.month, bundle: nil, daily: b.dailyBreakdown, scope: .month, selectable: false)
        case .failed(_, cached: .some(let b)):
            guard compatible else { return .failed }
            return .ready(usage: b.month, bundle: nil, daily: b.dailyBreakdown, scope: .month, selectable: false)
        case .loading(cached: nil), .idle: return .loading
        case .empty: return .empty
        case .failed(_, cached: nil): return .failed
        }
    }

    enum ExternalZeroPresentation: Equatable {
        case renderUsageContent
        case emptyLocalSource(AgentSource)
        case incompleteSourceWarning(AgentSource)
    }

    static func resolveExternalZeroPresentation(
        hasMultipleSources: Bool,
        usageFilter: UsageSourceFilter,
        isZeroAndEmptyDaily: Bool,
        attribution: UsageSourceBreakdown,
        hasUsageContent: Bool
    ) -> ExternalZeroPresentation {
        guard hasMultipleSources,
              let src = usageFilter.agentSource,
              src != .antigravity,
              isZeroAndEmptyDaily else {
            return .renderUsageContent
        }
        // Empty local state requires complete, unfailed attribution for this scope (S2).
        if attribution.isComplete {
            return .emptyLocalSource(src)
        }
        if !hasUsageContent || attribution.missingSources.contains(src) {
            return .incompleteSourceWarning(src)
        }
        return .renderUsageContent
    }

    private func splitSummary(for result: ResolvedUsage) -> UsageSourceSplitSummary? {
        guard activeMetric == .cost || activeMetric == .tokens,
              case let .ready(usage, _, _, scope, _) = result else { return nil }
        return UsageSourceSplitSummary(
            metric: activeMetric, usage: usage,
            breakdown: store.activeUsageAttribution(for: scope, isCurrentMonth: store.isCurrentMonth)
        )
    }

    var body: some View {
        let result = resolved
        let summary = splitSummary(for: result)
        VStack(spacing: 0) {
            if store.dataSources.hasMultipleSources {
                UsageSourceFilterStrip(
                    filters: store.dataSources.visibleUsageFilters,
                    selection: store.dataSources.usageFilter,
                    splitSummary: summary,
                    onSelect: { store.selectUsageSourceFilter($0) }
                )
                .equatable()
            }
            switch result {
            case .ready(let usage, let bundle, let daily, let scope, let selectable):
                let attribution = summary?.breakdown ?? store.activeUsageAttribution(for: scope, isCurrentMonth: store.isCurrentMonth)
                let zeroEmpty = usage.totalTokens == 0 && usage.cost == 0 && (daily?.isEmpty ?? true)
                switch Self.resolveExternalZeroPresentation(
                    hasMultipleSources: store.dataSources.hasMultipleSources,
                    usageFilter: store.dataSources.usageFilter,
                    isZeroAndEmptyDaily: zeroEmpty,
                    attribution: attribution,
                    hasUsageContent: true
                ) {
                case .emptyLocalSource(let src):
                    TelemetryStateBox(
                        icon: "tray",
                        tint: theme.inkSecondary,
                        text: String(format: loc("externalSourceEmptyFmt"), src.displayName, src.homeDirectoryHint),
                        height: 130
                    )
                case .incompleteSourceWarning(let src):
                    TelemetryStateBox(
                        icon: "exclamationmark.triangle",
                        tint: theme.signalAmber,
                        text: String(format: loc("sourcePartialHelpFmt"), src.displayName),
                        height: 130,
                        invertedRetry: true
                    ) {
                        store.refresh(force: true)
                    }
                case .renderUsageContent:
                    usageContent(usage: usage, attribution: attribution, bundle: bundle, daily: daily, scope: scope, selectedScope: selectable ? $store.selectedPeriodScope : nil)
                        .environment(\.agyTheme, theme.forUsageFilter(
                            store.dataSources.usageFilter,
                            hasFable: usage.models.contains { $0.id == ExternalModelBucket.claudeFable.rawValue }
                        ))
                }
            case .loading: TelemetrySkeleton()
            case .empty:
                let emptyScope: UsagePeriodScope = store.isCurrentMonth ? store.selectedPeriodScope : .month
                let attribution = store.activeUsageAttribution(for: emptyScope, isCurrentMonth: store.isCurrentMonth)
                switch Self.resolveExternalZeroPresentation(
                    hasMultipleSources: store.dataSources.hasMultipleSources,
                    usageFilter: store.dataSources.usageFilter,
                    isZeroAndEmptyDaily: true,
                    attribution: attribution,
                    hasUsageContent: false
                ) {
                case .emptyLocalSource(let src):
                    TelemetryStateBox(
                        icon: "tray",
                        tint: theme.inkSecondary,
                        text: String(format: loc("externalSourceEmptyFmt"), src.displayName, src.homeDirectoryHint),
                        height: 130
                    )
                case .incompleteSourceWarning(let src):
                    TelemetryStateBox(
                        icon: "exclamationmark.triangle",
                        tint: theme.signalAmber,
                        text: String(format: loc("sourcePartialHelpFmt"), src.displayName),
                        height: 130,
                        invertedRetry: true
                    ) {
                        store.refresh(force: true)
                    }
                case .renderUsageContent:
                    TelemetryStateBox(icon: "tray", tint: theme.inkSecondary, text: loc("noMonthData"), height: 130, invertedRetry: true)
                }
            case .failed:
                TelemetryStateBox(icon: "exclamationmark.triangle", tint: theme.signalAmber, text: loc("loadFailed"), height: 130, invertedRetry: true) {
                    store.refresh(force: true)
                }
            }
        }
        .onAppear { modelFocusBox.observable.syncScope(focusScope) }
        .onChange(of: focusScope) { modelFocusBox.observable.syncScope($0) }
        .onDisappear { modelFocusBox.observable.reset() }
    }

    @ViewBuilder
    private func usageContent(usage: PeriodUsage, attribution: UsageSourceBreakdown, bundle: CurrentMonthBundle?, daily: [DailyUsage]?, scope: UsagePeriodScope, selectedScope: Binding<UsagePeriodScope>?) -> some View {
        let showSourceBadges = store.dataSources.hasMultipleSources
        let usageFilter = store.dataSources.usageFilter
        let effectiveSources = store.dataSources.effectiveUsageSources
        let effectiveSourcesMask = store.dataSources.effectiveUsageSourcesMask
        let deviceScopeRev = store.deviceScopeRevision
        let modelSources = attribution.modelSourcesById
        let rawDailySources = store.activeDailyModelSources(isCurrentMonth: store.isCurrentMonth)
        let dailyModelSources = rawDailySources.isEmpty ? attribution.dailyModelSources : rawDailySources
        let wsKnownSources = attribution.workspaceKnownSourcesByName
        let wsTruncated = attribution.workspaceAttributionIsTop5Truncated
        let wsApprox = attribution.workspaceSharesAreApproximate || wsTruncated
        let localWsCost = attribution.localWorkspaceCostByName
        let ambiguousLocalWs = attribution.ambiguousLocalWorkspaceNames
        let localWsIncomplete = attribution.localWorkspaceCostIsIncomplete
        let chartScopeKey = "\(usageFilter.rawValue)-m\(effectiveSourcesMask)-d\(deviceScopeRev)"
        let focusObs = modelFocusBox.observable
        if store.visualMode == .instrument && (activeMetric == .cost || activeMetric == .tokens) {
            if activeMetric == .cost {
                CostInstrumentView(
                    usage: usage,
                    bundle: bundle,
                    dailyOverride: daily,
                    selectedScope: selectedScope,
                    year: store.viewingYear,
                    month: store.viewingMonth,
                    focusedModelId: .constant(nil),
                    gitOutcomes: gitOutcomes,
                    drillDownPhase: drillDownPhase,
                    showSourceBadge: showSourceBadges,
                    usageFilter: usageFilter,
                    effectiveUsageSources: effectiveSources,
                    deviceScopeRevision: deviceScopeRev,
                    dailyModelSources: dailyModelSources,
                    sourceBreakdown: attribution,
                    onToggleDay: onToggleDay,
                    onToggleWorkspace: onToggleWorkspace,
                    onCollapseDrillDown: onCollapseDrillDown,
                    onOpenReplay: onOpenReplay,
                    focusObservable: focusObs
                )
                .equatable()
            } else {
                TokensInstrumentView(
                    usage: usage,
                    bundle: bundle,
                    dailyOverride: daily,
                    selectedScope: selectedScope,
                    year: store.viewingYear,
                    month: store.viewingMonth,
                    focusedModelId: .constant(nil),
                    drillDownPhase: drillDownPhase,
                    showSourceBadge: showSourceBadges,
                    usageFilter: usageFilter,
                    effectiveUsageSources: effectiveSources,
                    deviceScopeRevision: deviceScopeRev,
                    dailyModelSources: dailyModelSources,
                    sourceBreakdown: attribution,
                    onToggleDay: onToggleDay,
                    onCollapseDrillDown: onCollapseDrillDown,
                    onOpenReplay: onOpenReplay,
                    focusObservable: focusObs
                )
                .equatable()
            }
        } else {
            let effectiveWorkspaces = activeMetric == .cost ? resolveEffectiveWorkspaces(usage: usage, scope: scope, daily: daily) : []
            VStack(spacing: 0) {
                UsageHeroHeader(
                    isInstrument: false,
                    metric: activeMetric,
                    scope: scope,
                    usage: usage,
                    dailyBreakdown: daily,
                    modelSourcesById: modelSources,
                    workspaceSharesAreApproximate: wsApprox,
                    workspaceKnownSourcesByName: wsKnownSources,
                    isPartialData: !attribution.isComplete,
                    focusedModelId: nil,
                    focusObservable: focusObs
                )
                .equatable()
                if let bundle, let selectedScope {
                    HairlineRule(showCrosshairs: true)
                    UsageScopeStrip(
                        isInstrument: false,
                        metric: activeMetric,
                        bundle: bundle,
                        selection: selectedScope,
                        year: store.viewingYear,
                        month: store.viewingMonth
                    )
                    .equatable()
                }
                HairlineRule(showCrosshairs: true)
                ModelLedgerSection(
                    metric: activeMetric,
                    usage: usage,
                    focusedModelId: .constant(nil),
                    modelSourcesById: modelSources,
                    showSourceAttribution: showSourceBadges,
                    focusObservable: focusObs
                )
                .equatable()
                if let daily, !daily.isEmpty {
                    HairlineRule(showCrosshairs: true)
                    DailyChart(
                        data: daily,
                        mode: activeMetric,
                        year: store.viewingYear,
                        month: store.viewingMonth,
                        focusedModelId: nil,
                        selectedDay: drillDownPhase.activeDay,
                        sourceScopeKey: chartScopeKey,
                        modelSourcesById: modelSources,
                        dailyModelSources: dailyModelSources,
                        onSelectDay: onToggleDay,
                        focusObservable: focusObs
                    )
                    .equatable()
                    if drillDownPhase.activeDay != nil {
                        CostDrillDownDrawerView(
                            phase: drillDownPhase,
                            metric: activeMetric,
                            isClassic: true,
                            showSourceBadge: showSourceBadges,
                            onCollapse: onCollapseDrillDown,
                            onOpenReplay: onOpenReplay
                        )
                    }
                }
                if activeMetric == .cost && !effectiveWorkspaces.isEmpty {
                    HairlineRule(showCrosshairs: true)
                    TopWorkspacesSection(
                        workspaces: effectiveWorkspaces,
                        totalCost: usage.cost,
                        gitOutcomes: gitOutcomes,
                        workspaceKnownSourcesByName: wsKnownSources,
                        workspaceAttributionIsTop5Truncated: wsTruncated,
                        workspaceSharesAreApproximate: wsApprox,
                        localWorkspaceCostByName: localWsCost,
                        ambiguousLocalWorkspaceNames: ambiguousLocalWs,
                        localWorkspaceCostIsIncomplete: localWsIncomplete,
                        showSourceAttribution: showSourceBadges,
                        selectedWorkspaceName: drillDownPhase.activeWorkspaceName,
                        isClassic: true,
                        onSelectWorkspace: onToggleWorkspace
                    )
                    .equatable()
                    if drillDownPhase.activeWorkspaceName != nil {
                        CostDrillDownDrawerView(
                            phase: drillDownPhase,
                            metric: .cost,
                            isClassic: true,
                            showSourceBadge: showSourceBadges,
                            onCollapse: onCollapseDrillDown,
                            onOpenReplay: onOpenReplay
                        )
                    }
                }
                if activeMetric == .cost {
                    HairlineRule(showCrosshairs: false)
                    HStack(spacing: 5) {
                        monoText("*", 10, weight: .bold, color: theme.accent)
                        Text(loc(costRateFootnoteKey(for: effectiveSources))).font(.system(size: 9)).foregroundColor(theme.inkMuted)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
        }
    }
}

// MARK: - Multi-Harness Source Filter Strip (26 pt, 0 px when single-source)

struct UsageSourceSplitSummary: Equatable {
    let metric: DisplayTab
    let usage: PeriodUsage
    let breakdown: UsageSourceBreakdown
    let showBar: Bool
    let conserved: Bool

    init(metric: DisplayTab, usage: PeriodUsage, breakdown: UsageSourceBreakdown) {
        self.metric = metric
        self.usage = usage
        self.breakdown = breakdown
        conserved = breakdown.isConserved(against: usage)
        let denom = metric == .cost ? breakdown.totalCostUSD : Double(breakdown.totalTokens)
        // A filtered, single-source projection has no denominator for cross-source shares.
        showBar = breakdown.isComplete && conserved && denom > 0
            && breakdown.requestedSources.count >= 2
            && breakdown.requestedSources.allSatisfy { source in
                guard let entry = breakdown.entry(for: source) else { return false }
                return entry.isAvailable && !entry.isPartial
            }
    }

    func isPartial(_ source: AgentSource) -> Bool {
        guard breakdown.requestedSources.contains(source) else { return false }
        guard let entry = breakdown.entry(for: source) else { return true }
        return !conserved || !entry.isAvailable || entry.isPartial
            || breakdown.missingSources.contains(source) || breakdown.partialSources.contains(source)
    }

    func percentage(_ source: AgentSource) -> String? {
        guard showBar, breakdown.requestedSources.contains(source) else { return nil }
        let fraction = metric == .cost ? breakdown.costFraction(for: source) : breakdown.tokenFraction(for: source)
        guard let fraction else { return nil }
        let pct = fraction * 100
        if pct > 0 && pct < 0.5 { return "<1%" }
        return "\(Int(pct.rounded()))%"
    }
}

struct UsageSourceFilterStrip: View, Equatable {
    let filters: [UsageSourceFilter]
    let selection: UsageSourceFilter
    var splitSummary: UsageSourceSplitSummary? = nil
    let onSelect: (UsageSourceFilter) -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @Namespace private var filterNS
    @State private var hovered: UsageSourceFilter?

    static func == (lhs: UsageSourceFilterStrip, rhs: UsageSourceFilterStrip) -> Bool {
        lhs.filters == rhs.filters && lhs.selection == rhs.selection && lhs.splitSummary == rhs.splitSummary
    }

    private var showRibbon: Bool { selection == .all && splitSummary?.showBar == true }

    var body: some View {
        let anim: Animation? = isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : TelemetryMotion.popoverTabIndicator)
        DividedRow(items: filters, dividerOpacity: 0.75) { _, filter in
            let selected = (filter == selection)
            let isHovered = !isStaticRender && (filter == hovered)
            let name = filter.agentSource?.displayName ?? filter.pillLabel
            let share = filter.agentSource.flatMap { splitSummary?.percentage($0) }
            let partial = filter.agentSource.map { splitSummary?.isPartial($0) == true } ?? false
            let detail = partial ? loc("sourcePartialTag") : share
            let label = detail.map { String(format: loc("sourceSplitSelectA11yFmt"), name, $0) } ?? name
            // A conservation failure alone doesn't identify a missing source.
            let helpText: String = if !partial { "" }
                else if splitSummary?.conserved == false { loc("sourcePartialTag") }
                else { String(format: loc("sourcePartialHelpFmt"), name) }
            let activate: () -> Void = {
                guard selection != filter else { return }
                CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled)
                onSelect(filter)
            }
            filterCellContent(filter: filter, selected: selected, isHovered: isHovered, share: share, partial: partial)
                .modifier(TelemetryStaticSafeActionModifier(
                    isStaticRender: isStaticRender,
                    cursorToken: "usage-src-filter-\(filter.rawValue)",
                    enabled: true,
                    helpText: helpText,
                    a11yLabel: label,
                    isSelected: selected,
                    onHoverChanged: { inside in
                        hovered = inside ? filter : (hovered == filter ? nil : hovered)
                    },
                    onActivate: activate
                ))
        }
        .animation(anim, value: selection)
        .background(alignment: .bottom) { HairlineRule(showCrosshairs: false) }
        .overlay(alignment: .bottom) {
            if showRibbon, let summary = splitSummary {
                let entries = filters.compactMap { $0.agentSource }.compactMap { summary.breakdown.entry(for: $0) }
                let values = entries.map { summary.metric == .cost ? $0.costUSD : Double($0.totalTokens) }
                Canvas { ctx, size in
                    let segments = InstrumentMath.allocateSplitBarSegments(
                        values: values, totalWidth: Double(size.width), gap: 1.5, minSegmentWidth: 2.0
                    )
                    for segment in segments {
                        ctx.fillRect(
                            CGRect(x: segment.x, y: 0, width: segment.width, height: size.height),
                            color: theme.sourceAccent(for: entries[segment.index].source)
                        )
                    }
                }
                .frame(height: 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .onDisappear { if !isStaticRender { hovered = nil } }
    }

    @ViewBuilder
    private func filterCellContent(filter: UsageSourceFilter, selected: Bool, isHovered: Bool, share: String?, partial: Bool) -> some View {
        HStack(spacing: filters.count >= 4 ? 3 : 4) {
            if let src = filter.agentSource {
                AgentSourceIcon(
                    source: src,
                    size: 10.5,
                    color: selected ? theme.inkPrimary : theme.inkSecondary
                )
            } else if selected {
                Rectangle().fill(theme.accent).frame(width: 3.5, height: 3.5)
            }
            monoText(
                filter.agentSource?.badgeCode ?? filter.pillLabel,
                8.2,
                weight: selected ? .semibold : .regular,
                color: selected ? theme.inkPrimary : (isHovered ? theme.inkPrimary.opacity(0.88) : theme.inkSecondary),
                tracking: 0.75
            )
            .lineLimit(1)
            .fixedSize()
            if partial {
                Circle().fill(theme.signalAmber).frame(width: 3.5, height: 3.5)
            } else if let share {
                monoText(share, 7.4, weight: .medium, color: selected ? theme.inkSecondary : theme.inkMuted, tabular: true)
                    .fixedSize()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(ZStack(alignment: .bottom) {
            if selected {
                if isStaticRender {
                    Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.42 : 0.65))
                    if !showRibbon { Rectangle().fill(theme.accent).frame(height: 1.5) }
                } else {
                    Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.42 : 0.65))
                        .matchedGeometryEffect(id: "usageSrcPlate", in: filterNS)
                    if !showRibbon {
                        Rectangle().fill(theme.accent).frame(height: 1.5)
                            .matchedGeometryEffect(id: "usageSrcRule", in: filterNS)
                    }
                }
            } else if isHovered {
                Rectangle().fill(theme.surfaceRaised.opacity(0.36))
            }
        })
    }
}

/// Selects the honest API-equivalent rate footnote strictly from `effectiveUsageSources`.
/// Never mentions Codex/OpenAI rates when viewing AGY-only or Claude-only filters.
func costRateFootnoteKey(for effectiveSources: Set<AgentSource>) -> String {
    let hasAGY = effectiveSources.contains(.antigravity)
    let hasCodex = effectiveSources.contains(.codex)
    let hasClaude = effectiveSources.contains(.claudeCode)
    if hasCodex {
        return hasAGY ? "costApiEquivMultiNote" : "costApiEquivCodexNote"
    }
    if hasClaude && !hasAGY {
        return "costApiEquivClaudeNote"
    }
    return "costApiEquivNote"
}

/// Monochrome vector source icon(s) for multi-source model rows & workspace rows (ImageRenderer-safe, zero Buttons).
struct SourceAttributionIconCluster: View, Equatable {
    let sources: Set<AgentSource>
    var iconSize: CGFloat = 10
    var color: Color? = nil
    var compactMixed: Bool = false
    @Environment(\.agyTheme) private var theme
    @Environment(\.localizer) private var loc

    private var orderedSources: [AgentSource] {
        AgentSource.allCases.filter { sources.contains($0) }
    }

    static func == (lhs: SourceAttributionIconCluster, rhs: SourceAttributionIconCluster) -> Bool {
        lhs.sources == rhs.sources
            && lhs.iconSize == rhs.iconSize
            && lhs.color == rhs.color
            && lhs.compactMixed == rhs.compactMixed
    }

    var body: some View {
        let ordered = orderedSources
        let tint = color ?? theme.inkSecondary
        if ordered.count == 1, let single = ordered.first {
            AgentSourceIcon(source: single, size: iconSize, color: tint)
        } else if ordered.count > 1 {
            if compactMixed {
                monoText(loc("sourceMixedShort").uppercased(), max(6.0, iconSize - 3.2), weight: .semibold, color: tint, tracking: 0.2)
                    .padding(.horizontal, 2.5)
                    .padding(.vertical, 0.5)
                    .overlay(Rectangle().strokeBorder(tint.opacity(0.45), lineWidth: 0.6))
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(ordered.map(\.displayName).joined(separator: ", "))
            } else {
                HStack(spacing: 1.5) {
                    ForEach(ordered, id: \.self) { src in
                        AgentSourceIcon(source: src, size: max(9, iconSize - 0.5), color: tint)
                    }
                }
                .fixedSize()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(ordered.map(\.displayName).joined(separator: ", "))
            }
        }
    }
}

// MARK: - Shared Hero Header & 3-Column Period Scope Strip (Classic + Instrument)

struct UsageHeroHeader: View, Equatable {
    let isInstrument: Bool, metric: DisplayTab, scope: UsagePeriodScope, usage: PeriodUsage, dailyBreakdown: [DailyUsage]?
    var modelSourcesById: [String: Set<AgentSource>] = [:]
    var workspaceSharesAreApproximate: Bool = false
    var workspaceKnownSourcesByName: [String: Set<AgentSource>] = [:]
    var isPartialData: Bool = false
    var focusedModelId: String? = nil
    var focusObservable: ModelFocusObservable? = nil
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    private let todayKey: String
    private let todayDay: Int
    private let normalizedModelSources: [String: Set<AgentSource>]

    init(
        isInstrument: Bool,
        metric: DisplayTab,
        scope: UsagePeriodScope,
        usage: PeriodUsage,
        dailyBreakdown: [DailyUsage]?,
        modelSourcesById: [String: Set<AgentSource>] = [:],
        workspaceSharesAreApproximate: Bool = false,
        workspaceKnownSourcesByName: [String: Set<AgentSource>] = [:],
        isPartialData: Bool = false,
        focusedModelId: String? = nil,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.isInstrument = isInstrument
        self.metric = metric
        self.scope = scope
        self.usage = usage
        self.dailyBreakdown = dailyBreakdown
        self.modelSourcesById = modelSourcesById
        self.workspaceSharesAreApproximate = workspaceSharesAreApproximate
        self.workspaceKnownSourcesByName = workspaceKnownSourcesByName
        self.isPartialData = isPartialData
        self.focusedModelId = focusedModelId
        self.focusObservable = focusObservable
        var norm: [String: Set<AgentSource>] = [:]
        norm.reserveCapacity(modelSourcesById.count)
        for (k, v) in modelSourcesById { norm[k.lowercased(), default: []].formUnion(v) }
        self.normalizedModelSources = norm
        let now = Date()
        self.todayKey = AppDate.dayKey(now)
        self.todayDay = AppDate.gregorian.component(.day, from: now)
    }

    static func == (lhs: UsageHeroHeader, rhs: UsageHeroHeader) -> Bool {
        lhs.isInstrument == rhs.isInstrument
            && lhs.metric == rhs.metric
            && lhs.scope == rhs.scope
            && lhs.usage == rhs.usage
            && lhs.dailyBreakdown == rhs.dailyBreakdown
            && lhs.normalizedModelSources == rhs.normalizedModelSources
            && lhs.workspaceSharesAreApproximate == rhs.workspaceSharesAreApproximate
            && lhs.workspaceKnownSourcesByName == rhs.workspaceKnownSourcesByName
            && lhs.isPartialData == rhs.isPartialData
            && lhs.todayKey == rhs.todayKey
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
    }

    private static func formatTopWorkspace(
        workspaces: [WorkspaceUsage],
        totalCost: Double,
        sharesAreApproximate: Bool,
        knownSourcesByName: [String: Set<AgentSource>],
        loc: Localizer
    ) -> (label: String, compact: String, tooltip: String)? {
        guard let top = workspaces.first, !top.name.isEmpty else { return nil }
        let shortFull = top.name.count > 12 ? String(top.name.prefix(11)) + "…" : top.name
        let shortCompact = top.name.count > 9 ? String(top.name.prefix(8)) + "…" : top.name
        if sharesAreApproximate {
            let knownTag = loc("workspaceKnownSourcesTag").uppercased()
            let knownAmount = formatCost(top.cost)
            let rows = workspaces.prefix(3).map { ws -> String in
                let srcs = AgentSource.allCases
                    .filter { knownSourcesByName[ws.name]?.contains($0) == true }
                    .map(\.displayName)
                    .joined(separator: ", ")
                let suffix = srcs.isEmpty ? "" : " (\(srcs))"
                return "\(ws.name): \(formatCostTabular(ws.cost))\(suffix)"
            }
            let tooltip = (rows + [loc("workspaceApproxFootnote")]).joined(separator: "\n")
            return (
                label: "\(knownTag) · \(shortFull.uppercased()) \(knownAmount)",
                compact: "\(knownTag) · \(shortCompact.uppercased()) \(knownAmount)",
                tooltip: tooltip
            )
        }
        let denom = totalCost > 0 ? totalCost : workspaces.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
        let pct = denom > 0 ? safeRoundedInt((CoreKit.nonNeg(top.cost) / denom) * 100.0, min: 0, max: 100) : 0
        let tooltip = workspaces.prefix(3).map { ws -> String in
            let p = denom > 0 ? safeRoundedInt((CoreKit.nonNeg(ws.cost) / denom) * 100.0, min: 0, max: 100) : 0
            return "\(ws.name): \(formatCostTabular(ws.cost)) (\(p)%)"
        }.joined(separator: "\n")
        return (label: "TOP · \(shortFull.uppercased()) \(pct)%", compact: "\(shortCompact.uppercased()) \(pct)%", tooltip: tooltip)
    }

    var body: some View {
        let isCost = (metric == .cost)
        let scopeTitle = loc(scope == .today ? "periodTodayShort" : (scope == .week ? "periodWeekShort" : "periodMonthShort"))
        let todayEntry: DailyUsage? = (scope == .today) ? dailyBreakdown?.first(where: { $0.dateString == todayKey }) : nil
        let todayDelta: Double? = (isCost && scope == .today)
            ? dailyBreakdown.flatMap { UsageTelemetryLogic.costDeltaPercent(todayCost: usage.cost, daily: $0, todayDay: todayDay) }
            : nil
        let cacheHit: Double? = !isCost ? UsageTelemetryLogic.cacheHitPercent(input: usage.totalInput, cacheRead: usage.totalCacheRead) : nil
        let effectiveCliffs = usage.cacheCliffs > 0 ? usage.cacheCliffs : (todayEntry?.cacheCliffs ?? 0)
        let effectiveCliffCost = usage.cacheCliffs > 0 ? usage.cacheCliffCost : (todayEntry?.cacheCliffCost ?? 0)
        let effectiveWorkspaces = !usage.workspaces.isEmpty ? usage.workspaces : (todayEntry?.workspaces ?? [])
        let topWorkspace = isCost ? Self.formatTopWorkspace(
            workspaces: effectiveWorkspaces,
            totalCost: usage.cost,
            sharesAreApproximate: workspaceSharesAreApproximate,
            knownSourcesByName: workspaceKnownSourcesByName,
            loc: loc
        ) : nil

        VStack(alignment: .leading, spacing: isInstrument ? 6 : 8) {
            HStack(spacing: isInstrument ? 5 : 6) {
                if isInstrument { monoText(isCost ? "01." : "02.", 8.5, weight: .semibold, color: theme.accent).lineLimit(1) }
                monoText("\(loc(isCost ? "apiEquivTag" : "tokensTag")) // \(scopeTitle.uppercased())",
                         isInstrument ? 8.5 : 9, weight: isInstrument ? .regular : .semibold,
                         color: isInstrument ? theme.inkMuted : theme.inkSecondary, tracking: isInstrument ? 1.0 : 0.8)
                    .lineLimit(1)
                if isPartialData {
                    monoText(loc("sourcePartialTag").uppercased(), 6.8, weight: .semibold, color: theme.signalAmber, tracking: 0.3)
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 0.5)
                        .overlay(Rectangle().strokeBorder(theme.signalAmber.opacity(0.6), lineWidth: 0.6))
                        .fixedSize()
                }
                Spacer(minLength: 4)
                if let delta = todayDelta {
                    HStack(spacing: 4) {
                        if let topWs = topWorkspace {
                            monoText(topWs.compact, isInstrument ? 8.5 : 9, weight: .medium, color: theme.inkMuted, tabular: isInstrument)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .help(topWs.tooltip)
                            monoText("·", isInstrument ? 8.5 : 9, color: theme.inkMuted)
                        }
                        monoText(String(format: loc("vs7dAvgFmt"), formatSignedPercent(delta)).uppercased(),
                                 isInstrument ? 8.5 : 9, weight: isInstrument ? .medium : .bold, color: delta > 0 ? theme.accent : theme.accentSecondary)
                            .lineLimit(1)
                    }
                } else if isCost, let topWs = topWorkspace {
                    monoText(topWs.label, isInstrument ? 8.5 : 9, weight: isInstrument ? .medium : .semibold, color: theme.accentSecondary, tabular: isInstrument)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .help(topWs.tooltip)
                } else if let hit = cacheHit {
                    let txt = String(format: loc("cacheHitFmt"), Int(hit.rounded()))
                    HStack(spacing: 4) {
                        monoText(isInstrument ? txt.uppercased() : txt, isInstrument ? 8.5 : 9, weight: isInstrument ? .medium : .bold,
                                 color: (isInstrument && theme.isMultiColorSpectrum) ? theme.accentQuaternary : theme.accentSecondary, tabular: isInstrument)
                            .lineLimit(1)
                        if effectiveCliffs > 0 {
                            let cliffCostStr = formatCostTabular(effectiveCliffCost)
                            monoText("· CLIFF \(effectiveCliffs) (-\(cliffCostStr))", isInstrument ? 8.5 : 9, weight: isInstrument ? .semibold : .bold, color: theme.signalAmber, tabular: true)
                                .lineLimit(1)
                                .help("Cache Cliffs: \(effectiveCliffs) turns · \(cliffCostStr) excess uncached input")
                        }
                    }
                } else if !isCost && effectiveCliffs > 0 {
                    let cliffCostStr = formatCostTabular(effectiveCliffCost)
                    monoText("CLIFF \(effectiveCliffs) (-\(cliffCostStr))", isInstrument ? 8.5 : 9, weight: isInstrument ? .semibold : .bold, color: theme.signalAmber, tabular: true)
                        .lineLimit(1)
                        .help("Cache Cliffs: \(effectiveCliffs) turns · \(cliffCostStr) excess uncached input")
                }
            }

            HStack(alignment: .firstTextBaseline) {
                if isCost {
                    let p = splitCurrencyParts(usage.cost)
                    PrecisionHeroNumber(prefix: p.prefix, whole: p.whole, fraction: p.frac, size: isInstrument ? 40 : 34, weight: isInstrument ? .ultraLight : .light)
                } else {
                    let p = splitTokenParts(usage.totalTokens)
                    PrecisionHeroNumber(whole: p.number, suffix: p.unit.isEmpty ? nil : p.unit, size: isInstrument ? 40 : 34, weight: isInstrument ? .ultraLight : .light)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: isInstrument ? 2.5 : 2) {
                    monoText("\(formatNumber(usage.totalMessages)) MSG", isInstrument ? 9 : 9.5, weight: isInstrument ? .regular : .medium,
                             color: isInstrument ? theme.inkMuted : theme.inkSecondary)
                    monoText(isCost ? "\(formatTokensShort(usage.totalTokens).uppercased()) TOK" : formatCostTabular(usage.cost),
                             9.5, weight: isInstrument ? .medium : .semibold, color: isInstrument ? theme.inkSecondary : theme.inkPrimary, tabular: true)
                }
            }

            if !isInstrument {
                if isCost, !usage.models.isEmpty {
                    FocusedStrataBarView(
                        models: usage.models,
                        modelSourcesById: normalizedModelSources,
                        totalCost: usage.cost,
                        staticFocusedModelId: focusedModelId,
                        usesObservable: focusObservable != nil,
                        focusObservable: focusObservable ?? .inert,
                        height: 5
                    )
                } else if !isCost, usage.totalTokens > 0 { TokenTypeBar(usage: usage) }
            }
        }
        .padding(.horizontal, isInstrument ? 14 : 12).padding(.top, isInstrument ? 12 : 11).padding(.bottom, isInstrument ? 10 : 11)
    }
}

private struct FocusedStrataBarView: View {
    let models: [ModelUsage]
    let modelSourcesById: [String: Set<AgentSource>]
    let totalCost: Double
    let staticFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable
    let height: CGFloat

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedTarget: ModelFocusTarget? = usesObservable
            ? (isStaticRender ? staticFocusedModelId.map(ModelFocusTarget.single) : focusObservable.focusedTarget)
            : staticFocusedModelId.map(ModelFocusTarget.single)
        StrataBarView(
            segments: models.map { m in
                let sources = modelSourcesById[m.id.lowercased()] ?? []
                return StrataSegment(
                    id: m.id,
                    color: theme.bucketColor(id: m.id, sources: sources),
                    pattern: theme.bucketPattern(id: m.id, sources: sources),
                    fraction: totalCost > 0 ? m.cost / totalCost : 0
                )
            },
            focusedTarget: effectiveFocusedTarget,
            height: height
        )
    }
}

struct UsageScopeStrip: View, Equatable {
    let isInstrument: Bool, metric: DisplayTab, bundle: CurrentMonthBundle
    @Binding var selection: UsagePeriodScope
    let year: Int, month: Int

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @Namespace private var scopeNS
    @State private var hovered: UsagePeriodScope?

    static func == (lhs: UsageScopeStrip, rhs: UsageScopeStrip) -> Bool {
        lhs.isInstrument == rhs.isInstrument
            && lhs.metric == rhs.metric
            && lhs.bundle == rhs.bundle
            && lhs.selection == rhs.selection
            && lhs.year == rhs.year
            && lhs.month == rhs.month
    }

    private var isCost: Bool { metric == .cost }
    private var anim: Animation? { isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : TelemetryMotion.tabIndicator) }

    var body: some View {
        let monthTotal = isCost ? max(0, bundle.month.cost) : Double(max(0, bundle.month.totalTokens))
        let valText: (PeriodUsage) -> String = { isCost ? formatCost($0.cost) : formatTokensShort($0.totalTokens).uppercased() }
        let cells: [(scope: UsagePeriodScope, title: String, raw: Double, text: String)] = [
            (.today, loc("periodTodayShort"), isCost ? bundle.today.cost : Double(bundle.today.totalTokens), valText(bundle.today)),
            (.week,  loc("periodWeekShort"),  isCost ? bundle.week.cost  : Double(bundle.week.totalTokens),  valText(bundle.week)),
            (.month, loc("periodMonthShort"), isCost ? bundle.month.cost : Double(bundle.month.totalTokens), valText(bundle.month)),
        ]
        let plateId = isInstrument ? (isCost ? "costScope" : "tokensScope") : "classicScope"

        if isStaticRender {
            DividedRow(items: cells, dividerOpacity: isInstrument ? 0.8 : 1.0) { _, item in
                let selected = (item.scope == selection)
                scopeCellContent(item: item, selected: selected, isHov: false, monthTotal: monthTotal)
                    .background(ZStack(alignment: .top) {
                        if selected {
                            if isInstrument {
                                Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.55))
                                Rectangle().fill(theme.accent).frame(height: 1.5)
                            } else {
                                Rectangle().fill(theme.invertedBg)
                            }
                        }
                    })
            }
        } else {
            DividedRow(items: cells, dividerOpacity: isInstrument ? 0.8 : 1.0) { _, item in
                let selected = (item.scope == selection), isHov = (item.scope == hovered)
                scopeCellContent(item: item, selected: selected, isHov: isHov, monthTotal: monthTotal)
                    .background(ZStack(alignment: .top) {
                        if selected {
                            if isInstrument {
                                Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.55)).matchedGeometryEffect(id: "\(plateId)Plate", in: scopeNS)
                                Rectangle().fill(theme.accent).frame(height: 1.5).matchedGeometryEffect(id: "\(plateId)Rule", in: scopeNS)
                            } else { Rectangle().fill(theme.invertedBg).matchedGeometryEffect(id: "\(plateId)Plate", in: scopeNS) }
                        } else if isHov { Rectangle().fill(theme.surfaceRaised.opacity(isInstrument ? 0.35 : 0.65)) }
                    })
                    .contentShape(Rectangle())
                    .onHover { hovered = $0 ? item.scope : (hovered == item.scope ? nil : hovered) }
                    .onTapGesture {
                        guard selection != item.scope else { return }
                        if isInstrument { CraftEngine.shared.perform(isCost ? .costStrataShift : .tabDetent, enabled: hapticsEnabled) }
                        withAnimation(anim) { selection = item.scope }
                    }
            }
            .animation(anim, value: selection)
            .onDisappear { hovered = nil }
        }
    }

    private func scopeCellContent(
        item: (scope: UsagePeriodScope, title: String, raw: Double, text: String),
        selected: Bool,
        isHov: Bool,
        monthTotal: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: isInstrument ? 2 : 1.5) {
            if isInstrument {
                HStack(spacing: 4) {
                    if selected { Rectangle().fill(theme.accent).frame(width: 4, height: 4) }
                    monoText(item.title.uppercased(), 8, weight: selected ? .semibold : .regular, color: selected ? theme.inkPrimary : theme.inkMuted, tracking: 0.7)
                }
                if selected {
                    let sub: String = item.scope == .month ? String(format: "%04d.%02d", year, month)
                        : (monthTotal > (isCost ? 0.01 : 0.5) ? String(format: "%02d%% OF MO", safeRoundedInt((item.raw / monthTotal) * 100.0, min: 0, max: 100))
                           : (item.scope == .today ? "ACTIVE" : "7D WINDOW"))
                    monoText(sub, 9.5, weight: .medium, color: theme.accent, tabular: true)
                } else { monoText(item.text, 11, color: isHov ? theme.inkPrimary : theme.inkSecondary, tabular: true) }
            } else {
                monoText(selected ? "▸ \(item.title.uppercased())" : item.title.uppercased(), 8.5, weight: selected ? .bold : .medium,
                         color: selected ? theme.invertedInk.opacity(0.75) : theme.inkMuted)
                monoText(item.text, 12.5, weight: selected ? .bold : .semibold, color: selected ? theme.invertedInk : theme.inkPrimary, tabular: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, isInstrument ? 14 : 12).padding(.vertical, 7)
    }
}

// MARK: - Classic Model Breakdown Ledger

struct ModelLedgerSection: View, Equatable {
    let metric: DisplayTab, usage: PeriodUsage
    @Binding var focusedModelId: String?
    var modelSourcesById: [String: Set<AgentSource>] = [:]
    var showSourceAttribution: Bool = false
    var focusObservable: ModelFocusObservable? = nil
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    private let entries: [DisplayModelEntry]
    private let focusTargets: [ModelFocusTarget]
    private let normalizedModelSources: [String: Set<AgentSource>]

    init(
        metric: DisplayTab,
        usage: PeriodUsage,
        focusedModelId: Binding<String?>,
        modelSourcesById: [String: Set<AgentSource>] = [:],
        showSourceAttribution: Bool = false,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.metric = metric
        self.usage = usage
        self._focusedModelId = focusedModelId
        self.modelSourcesById = modelSourcesById
        self.showSourceAttribution = showSourceAttribution
        self.focusObservable = focusObservable
        var norm: [String: Set<AgentSource>] = [:]
        norm.reserveCapacity(modelSourcesById.count)
        for (k, v) in modelSourcesById { norm[k.lowercased(), default: []].formUnion(v) }
        self.normalizedModelSources = norm
        let capped = InstrumentMath.capDisplayModels(
            usage.models.filter { metric == .cost ? $0.cost >= 0.005 : $0.totalTokens > 0 },
            maxRows: 6,
            byCost: metric == .cost
        )
        self.entries = capped
        self.focusTargets = capped.map(\.focusTarget)
    }

    static func == (lhs: ModelLedgerSection, rhs: ModelLedgerSection) -> Bool {
        lhs.metric == rhs.metric
            && lhs.usage == rhs.usage
            && lhs.showSourceAttribution == rhs.showSourceAttribution
            && lhs.normalizedModelSources == rhs.normalizedModelSources
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
    }

    var body: some View {
        let costModelColW: CGFloat = showSourceAttribution ? 130 : 112
        let tokModelColW: CGFloat = showSourceAttribution ? 86 : 66
        VStack(alignment: .leading, spacing: 3) {
            if entries.isEmpty {
                monoText(loc("noData").uppercased(), 10, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 12)
            } else {
                Group {
                    if metric == .cost {
                        HStack(spacing: 6) {
                            Text(loc("colModel")).frame(width: costModelColW, alignment: .leading)
                            Text(loc("colDist")).frame(maxWidth: .infinity, alignment: .leading)
                            Text(loc("colShare")).frame(width: 44, alignment: .trailing)
                            Text(loc("colAmount")).frame(width: 68, alignment: .trailing)
                        }
                    } else {
                        HStack(spacing: 4) {
                            Text(loc("colModel")).frame(width: tokModelColW, alignment: .leading)
                            Spacer(minLength: 2)
                            Text(loc("colTotal")).frame(width: 52, alignment: .trailing)
                            Text(loc("tkIn").uppercased()).frame(width: 46, alignment: .trailing)
                            Text(loc("tkOut").uppercased()).frame(width: 46, alignment: .trailing)
                            Text(loc("tkCR").uppercased()).frame(width: 52, alignment: .trailing)
                            Text(loc("colHit")).frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                .font(.mono(8.5, weight: .semibold)).foregroundColor(theme.inkMuted).padding(.horizontal, 2)
                Rectangle().fill(theme.hairline).frame(height: 1).padding(.bottom, 2)
                ModelLedgerRowsView(
                    metric: metric,
                    entries: entries,
                    normalizedModelSources: normalizedModelSources,
                    showSourceAttribution: showSourceAttribution,
                    costModelColW: costModelColW,
                    tokModelColW: tokModelColW,
                    totalCost: usage.cost,
                    legacyFocusedModelId: $focusedModelId,
                    usesObservable: focusObservable != nil,
                    focusObservable: focusObservable ?? .inert
                )
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .onChange(of: focusTargets) { targets in
            if let obs = focusObservable {
                let next = InstrumentMath.reconcileFocusedTarget(obs.focusedTarget, validTargets: targets)
                if next != obs.focusedTarget { obs.setFocusedTarget(next) }
            } else if let fid = focusedModelId, !targets.contains(where: { $0.rowId == fid }) {
                focusedModelId = nil
            }
        }
        .onDisappear {
            if let obs = focusObservable {
                if obs.focusedTarget != nil { obs.setFocusedTarget(nil) }
            } else if focusedModelId != nil {
                focusedModelId = nil
            }
        }
    }
}

private struct ModelLedgerRowsView: View {
    let metric: DisplayTab
    let entries: [DisplayModelEntry]
    let normalizedModelSources: [String: Set<AgentSource>]
    let showSourceAttribution: Bool
    let costModelColW: CGFloat
    let tokModelColW: CGFloat
    let totalCost: Double
    let legacyFocusedModelId: Binding<String?>
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId.wrappedValue
        ForEach(entries) { modelRow($0, effectiveFocusedId: effectiveFocusedId) }
    }

    private func resolvedSources(for entry: DisplayModelEntry) -> Set<AgentSource> {
        var out = normalizedModelSources[entry.usage.id.lowercased()] ?? []
        if out.isEmpty {
            for member in entry.focusTarget.memberIds {
                if let s = normalizedModelSources[member] { out.formUnion(s) }
            }
        }
        return out
    }

    private func modelRow(_ entry: DisplayModelEntry, effectiveFocusedId: String?) -> some View {
        let m = entry.usage
        let isFocused = (effectiveFocusedId == m.id)
        let sources = resolvedSources(for: entry)
        let swatch = theme.bucketColor(id: m.id, sources: sources, focused: isFocused, anyFocused: effectiveFocusedId != nil)
        let pat = theme.bucketPattern(id: m.id, sources: sources)
        let base = Group {
            if metric == .cost {
                let frac = totalCost > 0 ? max(0, min(1, m.cost / totalCost)) : 0
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        StrataSwatch(color: swatch, pattern: pat, size: 7)
                        if showSourceAttribution && !sources.isEmpty {
                            SourceAttributionIconCluster(
                                sources: sources,
                                iconSize: 10,
                                color: isFocused ? theme.inkPrimary : theme.inkSecondary
                            )
                        }
                        monoText(m.shortCode, 9.5, weight: .bold, color: isFocused ? swatch : theme.inkPrimary).fixedSize()
                        Text(m.name).font(.system(size: 10.5)).foregroundColor(theme.inkSecondary).lineLimit(1)
                    }
                    .frame(width: costModelColW, alignment: .leading)
                    Canvas { context, size in
                        let y = size.height * 0.5 - 1.5
                        context.fillRect(CGRect(x: 0, y: y, width: size.width, height: 3), color: theme.hairline)
                        var ctx = context
                        drawStrataRect(in: &ctx, rect: CGRect(x: 0, y: y, width: max(2, size.width * CGFloat(frac)), height: 3), color: swatch, pattern: pat)
                    }
                    .frame(height: 14)
                    monoText(String(format: "%.1f%%", frac * 100), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 44, alignment: .trailing)
                    monoText(formatCostTabular(m.cost), 10.5, weight: .semibold, color: isFocused ? theme.accent : theme.inkPrimary, tabular: true).frame(width: 68, alignment: .trailing)
                }
            } else {
                let hit = UsageTelemetryLogic.cacheHitPercent(input: m.inputTokens, cacheRead: m.cacheRead).map { "\(Int($0.rounded()))%" } ?? "—"
                HStack(spacing: 4) {
                    HStack(spacing: 4) {
                        StrataSwatch(color: swatch, pattern: pat, size: 7)
                        if showSourceAttribution && !sources.isEmpty {
                            SourceAttributionIconCluster(
                                sources: sources,
                                iconSize: 10,
                                color: isFocused ? theme.inkPrimary : theme.inkSecondary,
                                compactMixed: true
                            )
                        }
                        monoText(m.shortCode, 10, weight: .bold, color: isFocused ? swatch : theme.inkPrimary).fixedSize()
                    }
                    .frame(width: tokModelColW, alignment: .leading)
                    Spacer(minLength: 2)
                    monoText(formatTokensShort(m.totalTokens).uppercased(), 10, weight: .bold, color: isFocused ? theme.accent : theme.inkPrimary, tabular: true).frame(width: 52, alignment: .trailing)
                    monoText(formatTokensShort(m.inputTokens).uppercased(), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 46, alignment: .trailing)
                    monoText(formatTokensShort(m.outputTokens).uppercased(), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 46, alignment: .trailing)
                    monoText(formatTokensShort(m.cacheRead).uppercased(), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 52, alignment: .trailing)
                    monoText(hit, 9.5, weight: .semibold, color: theme.accentSecondary, tabular: true).frame(width: 36, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 2).padding(.vertical, 2.5).background(isFocused ? theme.surfaceRaised.opacity(0.9) : Color.clear)

        return Group {
            if isStaticRender {
                base
            } else {
                base
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if usesObservable {
                            let current = focusObservable.focusedTarget
                            let next: ModelFocusTarget? = inside ? entry.focusTarget : (current?.rowId == entry.id ? nil : current)
                            guard next != current else { return }
                            focusObservable.setFocusedTarget(next)
                        } else {
                            let current = legacyFocusedModelId.wrappedValue
                            let next: String? = inside ? m.id : (current == m.id ? nil : current)
                            guard next != current else { return }
                            legacyFocusedModelId.wrappedValue = next
                        }
                    }
            }
        }
    }
}
