import SwiftUI

// Cost / Tokens overview router, shared Hero & Scope Strip, and Classic Model Ledger.

struct UsageFocusScope: Equatable, Sendable {
    let tab: DisplayTab, period: UsagePeriodScope, monthKey: String, visualMode: TelemetryVisualMode, usageFilter: UsageSourceFilter, isPanelVisible: Bool
}

@MainActor
final class ModelFocusObservable: ObservableObject {
    static let inert = ModelFocusObservable()

    @Published private(set) var focusedModelId: String? = nil
    private var state = ChartInspectionState<UsageFocusScope, String>(
        scope: UsageFocusScope(tab: .cost, period: .month, monthKey: "", visualMode: .instrument, usageFilter: .all, isPanelVisible: false)
    )

    func syncScope(_ scope: UsageFocusScope) {
        guard self !== Self.inert else { return }
        let changed = state.syncScope(scope)
        let resolved: String? = scope.isPanelVisible ? state.target : nil
        if focusedModelId != resolved {
            focusedModelId = resolved
        } else if changed && focusedModelId != nil {
            focusedModelId = nil
        }
    }

    func setFocusedModelId(_ id: String?) {
        guard self !== Self.inert else { return }
        let next = state.scope.isPanelVisible ? id : nil
        if state.target == next && focusedModelId == next { return }
        state.setTarget(next)
        if focusedModelId != next {
            focusedModelId = next
        }
    }

    func reset() {
        guard self !== Self.inert else { return }
        state.reset()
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
        UsageFocusScope(tab: activeMetric, period: store.selectedPeriodScope, monthKey: "\(store.viewingYear)-\(store.viewingMonth)",
                        visualMode: store.visualMode, usageFilter: store.dataSources.usageFilter, isPanelVisible: isPanelVisible)
    }

    private enum ResolvedUsage {
        case ready(usage: PeriodUsage, bundle: CurrentMonthBundle?, daily: [DailyUsage]?, scope: UsagePeriodScope, selectable: Bool)
        case loading, empty, failed
    }

    private var resolved: ResolvedUsage {
        if store.isCurrentMonth {
            switch store.effectiveCurrentMonthPhase {
            case .loaded(let b), .loading(cached: .some(let b)), .failed(_, cached: .some(let b)):
                let sc = store.selectedPeriodScope
                return .ready(usage: sc == .today ? b.today : (sc == .week ? b.week : b.month), bundle: b, daily: b.dailyBreakdown, scope: sc, selectable: true)
            case .loading(cached: nil), .idle: return .loading
            case .empty: return .empty
            case .failed(_, cached: nil): return .failed
            }
        }
        switch store.effectiveHistoricalMonthPhase {
        case .loaded(let b), .loading(cached: .some(let b)), .failed(_, cached: .some(let b)):
            return .ready(usage: b.month, bundle: nil, daily: b.dailyBreakdown, scope: .month, selectable: false)
        case .loading(cached: nil), .idle: return .loading
        case .empty: return .empty
        case .failed(_, cached: nil): return .failed
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.dataSources.hasMultipleSources {
                UsageSourceFilterStrip(
                    filters: store.dataSources.visibleUsageFilters,
                    selection: store.dataSources.usageFilter,
                    onSelect: { store.selectUsageSourceFilter($0) }
                )
                .equatable()
            }
            switch resolved {
            case .ready(let usage, let bundle, let daily, let scope, let selectable):
                if store.dataSources.hasMultipleSources,
                   let src = store.dataSources.usageFilter.agentSource,
                   src != .antigravity,
                   usage.totalTokens == 0 && usage.cost == 0 && (daily?.isEmpty ?? true) {
                    TelemetryStateBox(
                        icon: "tray",
                        tint: theme.inkSecondary,
                        text: String(format: loc("externalSourceEmptyFmt"), src.displayName, src.homeDirectoryHint),
                        height: 130
                    )
                } else {
                    usageContent(usage: usage, bundle: bundle, daily: daily, scope: scope, selectedScope: selectable ? $store.selectedPeriodScope : nil)
                }
            case .loading: TelemetrySkeleton()
            case .empty:
                if store.dataSources.hasMultipleSources,
                   let src = store.dataSources.usageFilter.agentSource,
                   src != .antigravity {
                    TelemetryStateBox(
                        icon: "tray",
                        tint: theme.inkSecondary,
                        text: String(format: loc("externalSourceEmptyFmt"), src.displayName, src.homeDirectoryHint),
                        height: 130
                    )
                } else {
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
    private func usageContent(usage: PeriodUsage, bundle: CurrentMonthBundle?, daily: [DailyUsage]?, scope: UsagePeriodScope, selectedScope: Binding<UsagePeriodScope>?) -> some View {
        let showSourceBadges = store.dataSources.hasMultipleSources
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
                    includesCodexRates: store.dataSources.isEnabled(.codex),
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
                        onSelectDay: onToggleDay,
                        focusObservable: focusObs
                    )
                    .equatable()
                    if drillDownPhase.activeDay != nil {
                        CostDrillDownDrawerView(
                            phase: drillDownPhase,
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
                        selectedWorkspaceName: drillDownPhase.activeWorkspaceName,
                        isClassic: true,
                        onSelectWorkspace: onToggleWorkspace
                    )
                    .equatable()
                    if drillDownPhase.activeWorkspaceName != nil {
                        CostDrillDownDrawerView(
                            phase: drillDownPhase,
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
                        Text(loc(store.dataSources.isEnabled(.codex) ? "costApiEquivMultiNote" : "costApiEquivNote")).font(.system(size: 9)).foregroundColor(theme.inkMuted)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 6)
                }
            }
        }
    }
}

// MARK: - Multi-Harness Source Filter Strip (26 pt, 0 px when single-source)

struct UsageSourceFilterStrip: View, Equatable {
    let filters: [UsageSourceFilter]
    let selection: UsageSourceFilter
    let onSelect: (UsageSourceFilter) -> Void

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @Namespace private var filterNS
    @State private var hovered: UsageSourceFilter?

    static func == (lhs: UsageSourceFilterStrip, rhs: UsageSourceFilterStrip) -> Bool {
        lhs.filters == rhs.filters && lhs.selection == rhs.selection
    }

    var body: some View {
        let anim: Animation? = isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : TelemetryMotion.popoverTabIndicator)
        VStack(spacing: 0) {
            DividedRow(items: filters, dividerOpacity: 0.75) { _, filter in
                let selected = (filter == selection)
                let isHovered = (filter == hovered)
                HStack(spacing: 4) {
                    if selected {
                        Rectangle().fill(theme.accent).frame(width: 3.5, height: 3.5)
                    }
                    monoText(
                        filter.pillLabel,
                        8.5,
                        weight: selected ? .semibold : .regular,
                        color: selected ? theme.inkPrimary : (isHovered ? theme.inkPrimary.opacity(0.88) : theme.inkSecondary),
                        tracking: 0.75
                    )
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 25)
                .background(ZStack(alignment: .bottom) {
                    if selected {
                        Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.42 : 0.65))
                            .matchedGeometryEffect(id: "usageSrcPlate", in: filterNS)
                        Rectangle().fill(theme.accent).frame(height: 1.5)
                            .matchedGeometryEffect(id: "usageSrcRule", in: filterNS)
                    } else if isHovered {
                        Rectangle().fill(theme.surfaceRaised.opacity(0.36))
                    }
                })
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(filter.pillLabel)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .pointingCursor("usage-src-filter-\(filter.rawValue)") { inside in
                    hovered = inside ? filter : (hovered == filter ? nil : hovered)
                }
                .onTapGesture {
                    guard selection != filter else { return }
                    CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled && !isStaticRender)
                    onSelect(filter)
                }
            }
            .animation(anim, value: selection)
            HairlineRule(showCrosshairs: false)
        }
        .onDisappear { hovered = nil }
    }
}

// MARK: - Shared Hero Header & 3-Column Period Scope Strip (Classic + Instrument)

struct UsageHeroHeader: View, Equatable {
    let isInstrument: Bool, metric: DisplayTab, scope: UsagePeriodScope, usage: PeriodUsage, dailyBreakdown: [DailyUsage]?
    var focusedModelId: String? = nil
    var focusObservable: ModelFocusObservable? = nil
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    private let todayKey: String
    private let todayDay: Int

    init(
        isInstrument: Bool,
        metric: DisplayTab,
        scope: UsagePeriodScope,
        usage: PeriodUsage,
        dailyBreakdown: [DailyUsage]?,
        focusedModelId: String? = nil,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.isInstrument = isInstrument
        self.metric = metric
        self.scope = scope
        self.usage = usage
        self.dailyBreakdown = dailyBreakdown
        self.focusedModelId = focusedModelId
        self.focusObservable = focusObservable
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
            && lhs.todayKey == rhs.todayKey
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
    }

    private static func formatTopWorkspace(workspaces: [WorkspaceUsage], totalCost: Double) -> (label: String, compact: String, tooltip: String)? {
        guard let top = workspaces.first, !top.name.isEmpty else { return nil }
        let denom = totalCost > 0 ? totalCost : workspaces.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
        let pct = denom > 0 ? safeRoundedInt((CoreKit.nonNeg(top.cost) / denom) * 100.0, min: 0, max: 100) : 0
        let shortFull = top.name.count > 14 ? String(top.name.prefix(13)) + "…" : top.name
        let shortCompact = top.name.count > 10 ? String(top.name.prefix(9)) + "…" : top.name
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
        let topWorkspace = isCost ? Self.formatTopWorkspace(workspaces: effectiveWorkspaces, totalCost: usage.cost) : nil

        VStack(alignment: .leading, spacing: isInstrument ? 6 : 8) {
            HStack(spacing: isInstrument ? 5 : 6) {
                if isInstrument { monoText(isCost ? "01." : "02.", 8.5, weight: .semibold, color: theme.accent).lineLimit(1) }
                monoText("\(loc(isCost ? "apiEquivTag" : "tokensTag")) // \(scopeTitle.uppercased())",
                         isInstrument ? 8.5 : 9, weight: isInstrument ? .regular : .semibold,
                         color: isInstrument ? theme.inkMuted : theme.inkSecondary, tracking: isInstrument ? 1.0 : 0.8)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let delta = todayDelta {
                    HStack(spacing: 4) {
                        if let topWs = topWorkspace {
                            monoText(topWs.compact, isInstrument ? 8.5 : 9, weight: .medium, color: theme.inkMuted, tabular: isInstrument)
                                .lineLimit(1)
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
    let totalCost: Double
    let staticFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable
    let height: CGFloat

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? staticFocusedModelId : focusObservable.focusedModelId)
            : staticFocusedModelId
        StrataBarView(
            segments: models.map {
                StrataSegment(
                    id: $0.id,
                    color: theme.modelColor($0.modelClass),
                    pattern: theme.modelPattern($0.modelClass),
                    fraction: totalCost > 0 ? $0.cost / totalCost : 0
                )
            },
            focusedId: effectiveFocusedId,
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

        DividedRow(items: cells, dividerOpacity: isInstrument ? 0.8 : 1.0) { _, item in
            let selected = (item.scope == selection), isHov = (item.scope == hovered)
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

// MARK: - Classic Model Breakdown Ledger

struct ModelLedgerSection: View, Equatable {
    let metric: DisplayTab, usage: PeriodUsage
    @Binding var focusedModelId: String?
    var focusObservable: ModelFocusObservable? = nil
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    private let models: [ModelUsage]
    private let modelIds: [String]

    init(
        metric: DisplayTab,
        usage: PeriodUsage,
        focusedModelId: Binding<String?>,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.metric = metric
        self.usage = usage
        self._focusedModelId = focusedModelId
        self.focusObservable = focusObservable
        let capped = capDisplayModels(
            usage.models.filter { metric == .cost ? $0.cost >= 0.005 : $0.totalTokens > 0 },
            maxRows: 6,
            byCost: metric == .cost
        )
        self.models = capped
        self.modelIds = capped.map(\.id)
    }

    static func == (lhs: ModelLedgerSection, rhs: ModelLedgerSection) -> Bool {
        lhs.metric == rhs.metric
            && lhs.usage == rhs.usage
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if models.isEmpty {
                monoText(loc("noData").uppercased(), 10, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 12)
            } else {
                Group {
                    if metric == .cost {
                        HStack(spacing: 6) {
                            Text(loc("colModel")).frame(width: 112, alignment: .leading)
                            Text(loc("colDist")).frame(maxWidth: .infinity, alignment: .leading)
                            Text(loc("colShare")).frame(width: 44, alignment: .trailing)
                            Text(loc("colAmount")).frame(width: 68, alignment: .trailing)
                        }
                    } else {
                        HStack(spacing: 4) {
                            Text(loc("colModel")).frame(width: 66, alignment: .leading)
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
                    models: models,
                    totalCost: usage.cost,
                    legacyFocusedModelId: $focusedModelId,
                    usesObservable: focusObservable != nil,
                    focusObservable: focusObservable ?? .inert
                )
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .onChange(of: modelIds) { ids in
            let valid = Set(ids)
            if let obs = focusObservable {
                if let fid = obs.focusedModelId, !valid.contains(fid) {
                    obs.setFocusedModelId(nil)
                }
            } else if let fid = focusedModelId, !valid.contains(fid) {
                focusedModelId = nil
            }
        }
        .onDisappear {
            if let obs = focusObservable {
                if obs.focusedModelId != nil { obs.setFocusedModelId(nil) }
            } else if focusedModelId != nil {
                focusedModelId = nil
            }
        }
    }
}

private struct ModelLedgerRowsView: View {
    let metric: DisplayTab
    let models: [ModelUsage]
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
        ForEach(models) { modelRow($0, effectiveFocusedId: effectiveFocusedId) }
    }

    private func modelRow(_ m: ModelUsage, effectiveFocusedId: String?) -> some View {
        let isFocused = (effectiveFocusedId == m.id)
        let swatch = theme.modelColor(m.modelClass, focused: isFocused, anyFocused: effectiveFocusedId != nil), pat = theme.modelPattern(m.modelClass)
        return Group {
            if metric == .cost {
                let frac = totalCost > 0 ? max(0, min(1, m.cost / totalCost)) : 0
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        StrataSwatch(color: swatch, pattern: pat, size: 7)
                        monoText(m.shortCode, 9.5, weight: .bold, color: isFocused ? theme.accent : theme.inkPrimary)
                        Text(m.name).font(.system(size: 10.5)).foregroundColor(theme.inkSecondary).lineLimit(1)
                    }
                    .frame(width: 112, alignment: .leading)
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
                    HStack(spacing: 5) {
                        StrataSwatch(color: swatch, pattern: pat, size: 7)
                        monoText(m.shortCode, 10, weight: .bold, color: isFocused ? theme.accent : theme.inkPrimary)
                    }
                    .frame(width: 66, alignment: .leading)
                    Spacer(minLength: 2)
                    monoText(formatTokensShort(m.totalTokens).uppercased(), 10, weight: .bold, color: isFocused ? theme.accent : theme.inkPrimary, tabular: true).frame(width: 52, alignment: .trailing)
                    monoText(formatTokensShort(m.inputTokens).uppercased(), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 46, alignment: .trailing)
                    monoText(formatTokensShort(m.outputTokens).uppercased(), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 46, alignment: .trailing)
                    monoText(formatTokensShort(m.cacheRead).uppercased(), 9.5, color: theme.inkSecondary, tabular: true).frame(width: 52, alignment: .trailing)
                    monoText(hit, 9.5, weight: .semibold, color: theme.accentSecondary, tabular: true).frame(width: 36, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 2).padding(.vertical, 2.5).background(isFocused ? theme.surfaceRaised.opacity(0.9) : Color.clear).contentShape(Rectangle())
        .onHover { inside in
            let current = usesObservable ? focusObservable.focusedModelId : legacyFocusedModelId.wrappedValue
            let next: String? = inside ? m.id : (current == m.id ? nil : current)
            guard next != current else { return }
            if usesObservable {
                focusObservable.setFocusedModelId(next)
            } else {
                legacyFocusedModelId.wrappedValue = next
            }
        }
    }
}
