import SwiftUI
import AppKit
import QuartzCore
import CoreText

// Cost / Tokens overview router, shared Hero & Scope Strip, and Classic telemetry cards.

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

// MARK: - Classic Model Breakdown Ledger & Daily Telemetry Chart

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

/// Inert lifetime box owned via `@StateObject` on `DailyChart`.
/// Never publishes on itself: hover sweeps are owned entirely by `DailyChartCAOverlayNSView`
/// (AppKit tracking + CoreAnimation layers + pre-rasterized tooltip), and the header readout is
/// swapped through `headerChannel` (direct `CALayer.contents`), so no SwiftUI view is invalidated.
@MainActor
private final class DailyChartHoverBox: ObservableObject {
    let headerChannel = DirectHeaderBadgeChannel()
    let headerMemo = DailyChartHeaderMemo()
}

struct DailyChart: View, Equatable {
    let data: [DailyUsage], mode: DisplayTab, year: Int, month: Int
    var focusedModelId: String? = nil
    var selectedDay: Int? = nil
    var onSelectDay: ((Int, DailyUsage?) -> Void)? = nil
    var focusObservable: ModelFocusObservable? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @StateObject private var hoverBox = DailyChartHoverBox()

    private static let chartHeight: CGFloat = 86

    private let isCost: Bool
    private let inspectionScope: String
    private let cursorToken: String
    private let titleSuffix: String
    private let daysInMonth: Int
    private let dayLookup: [Int: DailyUsage]
    private let maxValue: Double
    private let avgValue: Double
    private let todayDay: Int?
    private let labelDays: [Int]
    private let dailyDigest: UInt64
    private let dayPeakNormY: [Double?]
    private let avgText: String
    private let maxText: String

    init(
        data: [DailyUsage],
        mode: DisplayTab,
        year: Int,
        month: Int,
        focusedModelId: String? = nil,
        selectedDay: Int? = nil,
        onSelectDay: ((Int, DailyUsage?) -> Void)? = nil,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.data = data
        self.mode = mode
        self.year = year
        self.month = month
        self.focusedModelId = focusedModelId
        self.selectedDay = selectedDay
        self.onSelectDay = onSelectDay
        self.focusObservable = focusObservable

        let costMode = (mode == .cost)
        self.isCost = costMode
        self.inspectionScope = "\(year)-\(month)-\(mode.rawValue)"
        self.cursorToken = "dailyChart-\(mode.rawValue)"
        self.titleSuffix = String(format: "%04d.%02d", year, month)

        let totalDays = AppDate.daysInMonth(year: year, month: month) ?? 30
        self.daysInMonth = totalDays
        let lookup = Dictionary(data.map { ($0.day, $0) }, uniquingKeysWith: { _, l in l })
        self.dayLookup = lookup
        let computedMax = data.map { costMode ? $0.cost : Double($0.totalTokens) }.max() ?? 1
        let computedAvg = UsageTelemetryLogic.dailyAverage(daily: data, modeIsCost: costMode)
        self.maxValue = computedMax
        self.avgValue = computedAvg
        self.avgText = costMode ? formatCost(computedAvg) : formatTokensShort(safeRoundedInt(computedAvg, min: 0)).uppercased()
        self.maxText = costMode ? formatCost(computedMax) : formatTokensShort(safeRoundedInt(computedMax, min: 0)).uppercased()

        let c = AppDate.gregorian.dateComponents([.year, .month, .day], from: Date())
        self.todayDay = (c.year == year && c.month == month) ? c.day : nil
        var labels: Set<Int> = [1, totalDays]
        if totalDays >= 8 { for d in stride(from: 5, through: totalDays - 3, by: 5) { labels.insert(d) } }
        self.labelDays = labels.sorted()

        let scale: Double = costMode ? 1000.0 : 1.0
        var digest: UInt64 = 14695981039346656037
        fnvMix(&digest, costMode ? 1 : 0)
        fnvMix(&digest, totalDays)
        fnvMix(&digest, safeRoundedInt(computedMax * scale, min: 0))
        fnvMix(&digest, safeRoundedInt(computedAvg * scale, min: 0))

        let refH = Double(Self.chartHeight)
        var peakNorms = [Double?](repeating: nil, count: totalDays)
        for day in 1...totalDays {
            fnvMix(&digest, day)
            guard let u = lookup[day] else { continue }
            let total = costMode ? u.cost : Double(u.totalTokens)
            fnvMix(&digest, safeRoundedInt(total * scale, min: 0))
            fnvMix(&digest, u.models.count)
            for m in u.models {
                fnvMix(&digest, m.id)
                fnvMix(&digest, safeRoundedInt((costMode ? m.cost : Double(m.totalTokens)) * scale, min: 0))
            }
            if total > 0 && computedMax > 0 {
                let totalH = max(2.5, (total / computedMax) * (refH - 4.0))
                var cursorY = refH
                for m in u.models.reversed() {
                    let mv = costMode ? m.cost : Double(m.totalTokens)
                    guard mv > 0 else { continue }
                    let segH = max(0.8, (mv / total) * totalH)
                    cursorY = (cursorY - segH) - 0.5
                }
                peakNorms[day - 1] = max(0.0, min(1.0, (refH - max(0.0, cursorY)) / refH))
            }
        }
        self.dailyDigest = digest
        self.dayPeakNormY = peakNorms
    }

    static func == (lhs: DailyChart, rhs: DailyChart) -> Bool {
        lhs.mode == rhs.mode
            && lhs.year == rhs.year
            && lhs.month == rhs.month
            && lhs.todayDay == rhs.todayDay
            && lhs.selectedDay == rhs.selectedDay
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
            && (lhs.onSelectDay != nil) == (rhs.onSelectDay != nil)
            && lhs.data == rhs.data
    }

    var body: some View {
        let pinnedHeader: String? = selectedDay.flatMap { sel -> String? in
            guard sel >= 1, sel <= daysInMonth else { return nil }
            let selUsage = dayLookup[sel]
            let selVal = isCost ? formatCostTabular(selUsage?.cost ?? 0) : formatTokensShort(selUsage?.totalTokens ?? 0).uppercased()
            return String(format: "◆ D%02d · %@", sel, selVal)
        }
        let avgHeader = "\(String(format: loc("avgFmt"), avgText))/D"
        let maxHeader = "· \(String(format: loc("maxFmt"), maxText))"
        let _ = {
            if !isStaticRender {
                hoverBox.headerMemo.resolve(pinned: pinnedHeader, avg: avgHeader, max: maxHeader, theme: theme)
            }
        }()

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                monoText("\(loc("dailyTelemetry")) // \(titleSuffix)", 9, weight: .semibold, color: theme.inkSecondary, tracking: 0.5)
                    .lineLimit(1)
                Spacer()
                DailyChartHeaderTrailing(
                    isCost: isCost,
                    daysInMonth: daysInMonth,
                    dayLookup: dayLookup,
                    selectedDay: selectedDay,
                    avgText: avgText,
                    maxText: maxText,
                    headerChannel: hoverBox.headerChannel,
                    memo: hoverBox.headerMemo
                )
            }
            .frame(height: 12)
            .help(onSelectDay != nil ? loc("drillDownClickHint") : "")

            GeometryReader { geo in
                ZStack {
                    DailyChartBarsArtwork(
                        isCost: isCost,
                        daysInMonth: daysInMonth,
                        dayLookup: dayLookup,
                        maxValue: maxValue,
                        avgValue: avgValue,
                        dailyDigest: dailyDigest,
                        width: geo.size.width,
                        height: geo.size.height,
                        staticFocusedModelId: focusedModelId,
                        usesObservable: focusObservable != nil,
                        focusObservable: focusObservable ?? .inert
                    )

                    if isStaticRender {
                        DailyChartStaticOverlay(daysInMonth: daysInMonth, dayPeakNormY: dayPeakNormY, selectedDay: selectedDay)
                    } else {
                        DailyChartCAOverlayView(
                            inputs: DailyOverlayInputs(
                                isCost: isCost,
                                month: month,
                                daysInMonth: daysInMonth,
                                dayLookup: dayLookup,
                                dayPeakNormY: dayPeakNormY,
                                dailyDigest: dailyDigest,
                                selectedDay: selectedDay,
                                inspectionScope: inspectionScope,
                                cursorToken: cursorToken,
                                noDataText: loc("noData").uppercased(),
                                pinnedHeader: pinnedHeader,
                                avgHeader: avgHeader,
                                maxHeader: maxHeader
                            ),
                            onSelectDay: onSelectDay,
                            headerChannel: hoverBox.headerChannel,
                            headerMemo: hoverBox.headerMemo
                        )
                    }
                }
            }
            .frame(height: Self.chartHeight)

            CalibratedDayAxis(daysInMonth: daysInMonth, labelDays: labelDays, todayDay: todayDay, showTicks: false)
                .equatable()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    fileprivate static func drawStaticBars(
        in ctx: CGContext,
        size: CGSize,
        isCost: Bool,
        daysInMonth: Int,
        dayLookup: [Int: DailyUsage],
        maxValue: Double,
        avgValue: Double,
        focusedModelId: String?,
        theme: AGYTheme
    ) {
        let isDark = theme.isDark

        // Dot graticule backdrop (spacing: 11, dotSize: 1.0)
        let spacing: CGFloat = 11
        var dotRects: [CGRect] = []
        dotRects.reserveCapacity(Int(size.width / spacing + 1) * Int(size.height / spacing + 1))
        var gy = spacing * 0.5
        while gy < size.height {
            var gx = spacing * 0.5
            while gx < size.width {
                dotRects.append(CGRect(x: gx, y: gy, width: 1.0, height: 1.0))
                gx += spacing
            }
            gy += spacing
        }
        if !dotRects.isEmpty {
            ctx.setFillColor(resolveCGColor(theme.hairline.opacity(0.65), isDark: isDark))
            ctx.fill(dotRects)
        }

        // AVG dashed line
        if maxValue > 0, avgValue > 0 {
            let y = max(1, size.height - CGFloat(min(1.0, avgValue / maxValue)) * size.height)
            ctx.saveGState()
            ctx.setStrokeColor(resolveCGColor(theme.accentSecondary.opacity(isDark ? 0.62 : 0.55), isDark: isDark))
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: size.width, y: y))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Stacked strata model bars, normal caps, and empty day ticks
        let slotW = size.width / CGFloat(max(1, daysInMonth)), barW = max(3.0, min(6.5, slotW * 0.62))
        let normalCapColor = resolveCGColor(theme.accent.opacity(0.9), isDark: isDark)
        let emptyTickColor = resolveCGColor(theme.hairline, isDark: isDark)
        var capRects: [CGRect] = []
        var emptyRects: [CGRect] = []

        for day in 1...daysInMonth {
            let cx = (CGFloat(day) - 0.5) * slotW, x = cx - barW * 0.5
            if let usage = dayLookup[day], (isCost ? usage.cost : Double(usage.totalTokens)) > 0, maxValue > 0 {
                let total = isCost ? usage.cost : Double(usage.totalTokens)
                let totalH = max(2.5, CGFloat(total / maxValue) * (size.height - 4))
                var cursorY = size.height
                for m in usage.models.reversed() {
                    let mv = isCost ? m.cost : Double(m.totalTokens)
                    guard mv > 0 else { continue }
                    let segH = max(0.8, CGFloat(mv / total) * totalH), segY = cursorY - segH
                    let col = theme.modelColor(m.modelClass, focused: focusedModelId == m.id, anyFocused: focusedModelId != nil)
                    drawCGStrataRect(in: ctx, rect: CGRect(x: x, y: segY, width: barW, height: segH), color: col, pattern: theme.modelPattern(m.modelClass), isDark: isDark)
                    cursorY = segY - 0.5
                }
                capRects.append(CGRect(x: x, y: max(0, cursorY), width: barW, height: 1.2))
            } else {
                emptyRects.append(CGRect(x: x, y: size.height - 1, width: barW, height: 1))
            }
        }
        if !capRects.isEmpty {
            ctx.setFillColor(normalCapColor)
            ctx.fill(capRects)
        }
        if !emptyRects.isEmpty {
            ctx.setFillColor(emptyTickColor)
            ctx.fill(emptyRects)
        }

        // Baseline
        ctx.setFillColor(resolveCGColor(theme.hairlineStrong, isDark: isDark))
        ctx.fill(CGRect(x: 0, y: size.height - 0.8, width: size.width, height: 0.8))
    }
}

private struct DailyChartBarsArtwork: View {
    let isCost: Bool
    let daysInMonth: Int
    let dayLookup: [Int: DailyUsage]
    let maxValue: Double
    let avgValue: Double
    let dailyDigest: UInt64
    let width: CGFloat
    let height: CGFloat
    let staticFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? staticFocusedModelId : focusObservable.focusedModelId)
            : staticFocusedModelId
        let digestLo = Int(truncatingIfNeeded: dailyDigest & 0xFFFF_FFFF)
        let digestHi = Int(truncatingIfNeeded: (dailyDigest >> 32) & 0xFFFF_FFFF)
        let artKey = TelemetryArtKey(
            "dailyChart",
            ints: [isCost ? 0 : 1, daysInMonth, digestLo, digestHi],
            strings: effectiveFocusedId.map { [$0] } ?? [],
            theme: theme.cacheKey
        )
        let currentTheme = theme

        CachedCGTelemetryArtwork(key: artKey, width: width, height: height) { ctx, size in
            DailyChart.drawStaticBars(
                in: ctx,
                size: size,
                isCost: isCost,
                daysInMonth: daysInMonth,
                dayLookup: dayLookup,
                maxValue: maxValue,
                avgValue: avgValue,
                focusedModelId: effectiveFocusedId,
                theme: currentTheme
            )
        }
        .allowsHitTesting(false)
    }
}

// MARK: - DailyChart Header Readout (DirectHeaderBadgeView, zero SwiftUI hover invalidation)

/// Memoizes the pinned / summary header badges + a stable slot width so the hover swap
/// (pinned → AVG/MAX while inspecting another day) never changes header layout.
@MainActor
private final class DailyChartHeaderMemo {
    private struct Key: Hashable {
        let pinned: String?
        let avg: String
        let max: String
        let theme: AGYTheme.CacheKey
    }
    private var key: Key?
    private(set) var restingBadge: CGRasterizedBadge?
    /// AVG/MAX badge shown while hovering when a day is pinned (nil when nothing is pinned).
    private(set) var hoverBadge: CGRasterizedBadge?
    private(set) var slotWidth: CGFloat = 0

    func resolve(pinned: String?, avg: String, max maxText: String, theme: AGYTheme) {
        let next = Key(pinned: pinned, avg: avg, max: maxText, theme: theme.cacheKey)
        guard next != key else { return }
        key = next
        let isDark = theme.isDark
        let summaryRuns = [
            CGBadgeTextRun(avg, size: 8.5, weight: .medium, color: resolveCGColor(theme.accentSecondary.opacity(theme.isDark ? 0.90 : 0.86), isDark: isDark), tabular: true),
            CGBadgeTextRun(maxText, size: 8.5, weight: .medium, color: resolveCGColor(theme.inkMuted, isDark: isDark), tabular: true),
        ]
        let summary = rasterizeCGMonoLineBadge(runs: summaryRuns, spacing: 3, height: 12, scale: 2.0)
        let summaryW = Swift.max(summary?.size.width ?? 0, dailyMonoTextWidth(avg, size: 8.5, weight: .medium) + 3 + dailyMonoTextWidth(maxText, size: 8.5, weight: .medium))
        if let pinned {
            let pin = rasterizeCGMonoLineBadge(
                runs: [CGBadgeTextRun(pinned, size: 8.5, weight: .semibold, color: resolveCGColor(theme.accent, isDark: isDark), tabular: true)],
                spacing: 3, height: 12, scale: 2.0
            )
            restingBadge = pin
            hoverBadge = summary
            slotWidth = ceil(Swift.max(summaryW, pin?.size.width ?? 0, dailyMonoTextWidth(pinned, size: 8.5, weight: .semibold))) + 2
        } else {
            restingBadge = summary
            hoverBadge = nil
            slotWidth = ceil(summaryW) + 2
        }
    }
}

private func dailyMonoTextWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
    dailyMonoTextSize(text, size: size, weight: weight).width
}

private func dailyMonoTextSize(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGSize {
    guard !text.isEmpty else { return .zero }
    let font = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    return CGSize(width: width, height: ascent + descent + leading)
}

private struct DailyChartHeaderTrailing: View {
    let isCost: Bool
    let daysInMonth: Int
    let dayLookup: [Int: DailyUsage]
    let selectedDay: Int?
    let avgText: String
    let maxText: String
    let headerChannel: DirectHeaderBadgeChannel
    let memo: DailyChartHeaderMemo

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let pinned: String? = selectedDay.flatMap { sel -> String? in
            guard sel >= 1, sel <= daysInMonth else { return nil }
            let selUsage = dayLookup[sel]
            let selVal = isCost ? formatCostTabular(selUsage?.cost ?? 0) : formatTokensShort(selUsage?.totalTokens ?? 0).uppercased()
            return String(format: "◆ D%02d · %@", sel, selVal)
        }
        let avg = "\(String(format: loc("avgFmt"), avgText))/D"
        let maxStr = "· \(String(format: loc("maxFmt"), maxText))"

        if isStaticRender {
            fallback(pinned: pinned, avg: avg, max: maxStr)
        } else {
            let _ = memo.resolve(pinned: pinned, avg: avg, max: maxStr, theme: theme)
            DirectHeaderBadgeView(channel: headerChannel, restingBadge: memo.restingBadge, height: 12) {
                fallback(pinned: pinned, avg: avg, max: maxStr)
            }
            .frame(width: memo.slotWidth, height: 12, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func fallback(pinned: String?, avg: String, max maxStr: String) -> some View {
        Group {
            if let pinned {
                monoText(pinned, 8.5, weight: .semibold, color: theme.accent, tabular: true).lineLimit(1)
            } else {
                HStack(spacing: 3) {
                    monoText(avg, 8.5, weight: .medium, color: theme.accentSecondary.opacity(theme.isDark ? 0.90 : 0.86), tabular: true).lineLimit(1)
                    monoText(maxStr, 8.5, weight: .medium, color: theme.inkMuted, tabular: true).lineLimit(1)
                }
            }
        }
        .frame(height: 12)
    }
}

// MARK: - SpecimenExporter Static Overlay (telemetryStaticRender == true, pixel-identical legacy Canvas)

private struct DailyChartStaticOverlay: View {
    let daysInMonth: Int
    let dayPeakNormY: [Double?]
    let selectedDay: Int?

    @Environment(\.agyTheme) private var theme

    var body: some View {
        Canvas { context, size in
            drawInteractiveOverlay(in: context, size: size)
        }
        .allowsHitTesting(false)
    }

    private func drawInteractiveOverlay(in context: GraphicsContext, size: CGSize) {
        let count = max(1, daysInMonth)
        let slotW = size.width / CGFloat(count), barW = max(3.0, min(6.5, slotW * 0.62))
        guard let sel = selectedDay.flatMap({ (1...count).contains($0) ? $0 : nil }) else { return }

        // Dimming wash scoped tightly to non-active bar envelopes (<= 30 rects in 1 Path),
        // leaving dot graticule, AVG dashed line, empty day ticks, baseline, and grain untouched.
        let dimBottom = max(0, size.height - 0.8)
        var dimPath = Path()
        for day in 1...count where day != sel {
            guard let normY = dayPeakNormY[day - 1] else { continue }
            let cx = (CGFloat(day) - 0.5) * slotW
            let topY = max(0, size.height * (1.0 - CGFloat(normY)) - 0.5)
            let h = dimBottom - topY
            if h > 0 {
                dimPath.addRect(CGRect(x: cx - barW * 0.5 - 0.25, y: topY, width: barW + 0.5, height: h))
            }
        }
        context.fillIfNonEmpty(dimPath, color: theme.canvas.opacity(0.48))

        // Selected-day wash, cap highlight, dashed stem, and diamond marker
        let cx = (CGFloat(sel) - 0.5) * slotW, x = cx - barW * 0.5
        context.fillRect(
            CGRect(x: cx - slotW * 0.44, y: 0, width: slotW * 0.88, height: size.height),
            color: theme.accent.opacity(theme.isDark ? 0.14 : 0.09)
        )
        if let normY = dayPeakNormY[sel - 1] {
            let cursorY = size.height * (1.0 - CGFloat(normY))
            context.fillRect(CGRect(x: x, y: max(0, cursorY), width: barW, height: 1.6), color: theme.inkPrimary)
            let peakY = max(2.5, cursorY)
            context.strokeLine(CGPoint(x: cx, y: 0), CGPoint(x: cx, y: peakY), color: theme.accent.opacity(0.55), lineWidth: 0.75, dash: [2, 2])
            context.fillDiamond(at: CGPoint(x: cx, y: peakY), radius: 2.8, color: theme.accent)
        } else {
            context.fillRect(CGRect(x: x, y: size.height - 1, width: barW, height: 1.5), color: theme.accent)
            context.strokeLine(CGPoint(x: cx, y: 0), CGPoint(x: cx, y: size.height), color: theme.accent.opacity(0.50), lineWidth: 0.75, dash: [2, 2])
        }
    }
}

// MARK: - Pure AppKit NSView + GPU CoreAnimation Hover Engine (Classic DailyChart)

private let dailySRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

@inline(__always)
private func dailyAlpha(_ color: CGColor, _ factor: CGFloat) -> CGColor {
    color.copy(alpha: color.alpha * factor) ?? color
}

/// Renders a top-left-origin CG drawing of `size` points into a crisp CGImage.
private func renderDailyLayerImage(size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
    guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1,
          size.width <= 4096, size.height <= 4096, scale.isFinite, scale > 0 else { return nil }
    let wPx = max(1, Int((size.width * scale).rounded())), hPx = max(1, Int((size.height * scale).rounded()))
    guard let ctx = CGContext(
        data: nil, width: wPx, height: hPx, bitsPerComponent: 8, bytesPerRow: 0,
        space: dailySRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSubpixelPositioning(true)
    ctx.setShouldSubpixelPositionFonts(true)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    return ctx.makeImage()
}

private struct DailyOverlayInputs {
    let isCost: Bool
    let month: Int
    let daysInMonth: Int
    let dayLookup: [Int: DailyUsage]
    let dayPeakNormY: [Double?]
    let dailyDigest: UInt64
    let selectedDay: Int?
    let inspectionScope: String
    let cursorToken: String
    let noDataText: String
    let pinnedHeader: String?
    let avgHeader: String
    let maxHeader: String
}

private struct DailyChartCAOverlayView: NSViewRepresentable {
    let inputs: DailyOverlayInputs
    let onSelectDay: ((Int, DailyUsage?) -> Void)?
    let headerChannel: DirectHeaderBadgeChannel
    let headerMemo: DailyChartHeaderMemo

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    func makeNSView(context: Context) -> DailyChartCAOverlayNSView {
        let view = DailyChartCAOverlayNSView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DailyChartCAOverlayNSView, context: Context) {
        nsView.configure(
            inputs: inputs,
            theme: theme,
            hapticsEnabled: hapticsEnabled,
            isPanelVisible: isPanelVisible,
            onSelectDay: onSelectDay,
            headerChannel: headerChannel,
            headerMemo: headerMemo
        )
    }

    static func dismantleNSView(_ nsView: DailyChartCAOverlayNSView, coordinator: ()) {
        nsView.teardown()
    }
}

/// Zero-SwiftUI hover engine for the Classic daily bar chart: `NSTrackingArea` → day slot →
/// (short-circuit when unchanged) → toggle/move pre-built GPU layers + swap a lazily
/// pre-rasterized @2x tooltip card `CGImage`. No `@Published` writes, no SwiftUI tooltip mounts.
private final class DailyChartCAOverlayNSView: NSView {
    private static let maxDays = 31
    private static let tooltipMaxW: CGFloat = 142
    private static let tooltipMinW: CGFloat = 114

    private struct BuildKey: Equatable {
        let isCost: Bool
        let daysInMonth: Int
        let dailyDigest: UInt64
        let theme: AGYTheme.CacheKey
        let selectedDay: Int?
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
        let noDataText: String
        let month: Int
    }
    private struct StateKey: Equatable { let hovering: Bool; let onSelected: Bool }
    private struct TooltipEntry { let image: CGImage; let size: CGSize }

    private var inputs: DailyOverlayInputs?
    private var theme: AGYTheme?
    private var hapticsEnabled = false
    private var isPanelVisible = true
    private var onSelectDay: ((Int, DailyUsage?) -> Void)?
    private weak var headerChannel: DirectHeaderBadgeChannel?
    private weak var headerMemo: DailyChartHeaderMemo?

    private var builtKey: BuildKey?
    private var appliedState: StateKey?
    private var currentHoveredDay: Int?
    private var mouseDownPt: CGPoint?
    private var cursorActive = false
    private var cursorToken: String?
    private var trackingArea: NSTrackingArea?
    private var tooltipCache: [Int: TooltipEntry] = [:]
    private var selectedValid: Int?

    private var isDark = true
    private var accentCG: CGColor = CGColor(gray: 1, alpha: 1)
    private var inkPrimaryCG: CGColor = CGColor(gray: 1, alpha: 1)
    private var reticleCG: CGColor = CGColor(gray: 1, alpha: 1)
    private var hairlineStrongCG: CGColor = CGColor(gray: 0.5, alpha: 1)
    private var invertedBgCG: CGColor = CGColor(gray: 1, alpha: 1)
    private var invertedInkCG: CGColor = CGColor(gray: 0, alpha: 1)

    private let dimContainer = makeNoActionLayer()
    private var dimBars: [CALayer] = []
    private let selWashLayer = makeNoActionLayer()
    private let selCapLayer = makeNoActionLayer()
    private let selStemLayer = makeNoActionShapeLayer()
    private let selDiamondLayer = makeNoActionShapeLayer()
    private let hovCapLayer = makeNoActionLayer()
    private let hovVLineLayer = makeNoActionLayer()
    private let hovHDashLayer = makeNoActionShapeLayer()
    private let hovPeakLayer = makeNoActionLayer()
    private let tooltipLayer = makeNoActionLayer()

    private var allLayers: [CALayer] {
        [dimContainer, selWashLayer, selCapLayer, selStemLayer, selDiamondLayer, hovCapLayer, hovVLineLayer, hovHDashLayer, hovPeakLayer, tooltipLayer]
    }
    private var hoverLayers: [CALayer] { [hovCapLayer, hovVLineLayer, hovHDashLayer, hovPeakLayer, tooltipLayer] }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = false
        root.actions = caNoActions
        for l in allLayers {
            l.isHidden = true
            root.addSublayer(l)
        }
        dimBars = (0..<Self.maxDays).map { _ in
            let bar = makeNoActionLayer()
            bar.isHidden = true
            dimContainer.addSublayer(bar)
            return bar
        }
        hovHDashLayer.anchorPoint = .zero
        hovHDashLayer.bounds = .zero
        hovHDashLayer.fillColor = nil
        hovHDashLayer.lineWidth = 1
        hovHDashLayer.lineDashPattern = [2, 2]
        selStemLayer.fillColor = nil
        selStemLayer.lineWidth = 0.75
        selStemLayer.lineDashPattern = [2, 2]
        hovPeakLayer.bounds = CGRect(x: 0, y: 0, width: 4, height: 4)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var activeHitRect: CGRect { bounds.intersection(visibleRect) }
    private var currentScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0 }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, isPanelVisible, let sv = superview else { return nil }
        return activeHitRect.contains(convert(point, from: sv)) ? self : nil
    }
    private var dayCount: Int { max(1, inputs?.daysInMonth ?? 1) }
    private var slotW: CGFloat { bounds.width / CGFloat(dayCount) }
    private var barW: CGFloat { max(3.0, min(6.5, slotW * 0.62)) }
    private func centerX(_ day: Int) -> CGFloat { (CGFloat(day) - 0.5) * slotW }
    private func normY(_ day: Int) -> Double? {
        guard let inputs, day >= 1, day - 1 < inputs.dayPeakNormY.count else { return nil }
        return inputs.dayPeakNormY[day - 1]
    }

    override func updateTrackingAreas() {
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta)
        trackingArea = ta
        super.updateTrackingAreas()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        rebuildIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuildIfNeeded()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { endHover() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rebuildIfNeeded() }
    }

    // MARK: Configuration (SwiftUI updateNSView — never on the hover hot path)

    func configure(
        inputs next: DailyOverlayInputs,
        theme: AGYTheme,
        hapticsEnabled: Bool,
        isPanelVisible: Bool,
        onSelectDay: ((Int, DailyUsage?) -> Void)?,
        headerChannel: DirectHeaderBadgeChannel,
        headerMemo: DailyChartHeaderMemo
    ) {
        if let prev = inputs, prev.inspectionScope != next.inspectionScope || prev.cursorToken != next.cursorToken {
            endHover()
        } else if let day = currentHoveredDay, day > next.daysInMonth {
            endHover()
        }
        if self.headerChannel !== headerChannel {
            self.headerChannel?.setHoverBadge(nil)
            self.headerChannel = headerChannel
        }
        self.headerMemo = headerMemo
        headerMemo.resolve(pinned: next.pinnedHeader, avg: next.avgHeader, max: next.maxHeader, theme: theme)
        self.inputs = next
        self.theme = theme
        self.hapticsEnabled = hapticsEnabled
        self.onSelectDay = onSelectDay
        if onSelectDay == nil { mouseDownPt = nil }
        self.cursorToken = next.cursorToken
        self.isPanelVisible = isPanelVisible
        if !isPanelVisible { endHover() }
        syncCursor()
        rebuildIfNeeded()
        if currentHoveredDay != nil {
            // Selection may have changed while hovering; keep the header swap consistent.
            headerChannel.setHoverBadge(selectedValid != nil ? headerMemo.hoverBadge : nil)
        }
    }

    func teardown() {
        mouseDownPt = nil
        endHover()
        onSelectDay = nil
    }

    // MARK: Static GPU layer build (data / theme / size / selection change only)

    private func rebuildIfNeeded() {
        guard let inputs, let theme, bounds.width > 2, bounds.height > 2 else { return }
        let key = BuildKey(
            isCost: inputs.isCost, daysInMonth: inputs.daysInMonth, dailyDigest: inputs.dailyDigest, theme: theme.cacheKey,
            selectedDay: inputs.selectedDay, width: bounds.width, height: bounds.height, scale: currentScale,
            noDataText: inputs.noDataText, month: inputs.month
        )
        guard key != builtKey else { return }
        builtKey = key
        tooltipCache.removeAll(keepingCapacity: true)
        caWithoutActions {
            buildStaticLayers(inputs: inputs, theme: theme)
            applyState(hoverDay: currentHoveredDay, previous: nil, force: true)
            if let day = currentHoveredDay { renderHover(day: day) }
        }
    }

    private func buildStaticLayers(inputs: DailyOverlayInputs, theme: AGYTheme) {
        isDark = theme.isDark
        accentCG = resolveCGColor(theme.accent, isDark: isDark)
        inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)
        reticleCG = resolveCGColor(theme.reticle, isDark: isDark)
        hairlineStrongCG = resolveCGColor(theme.hairlineStrong, isDark: isDark)
        invertedBgCG = resolveCGColor(theme.invertedBg, isDark: isDark)
        invertedInkCG = resolveCGColor(theme.invertedInk, isDark: isDark)
        let canvasCG = resolveCGColor(theme.canvas, isDark: isDark)
        let scale = currentScale
        layer?.contentsScale = scale
        for l in allLayers { l.contentsScale = scale }

        let count = dayCount, w = bounds.width, h = bounds.height, bw = barW
        selectedValid = inputs.selectedDay.flatMap { (1...count).contains($0) ? $0 : nil }

        // Per-day dim envelopes (only bar envelopes; graticule / AVG / baseline / grain stay undimmed).
        dimContainer.frame = bounds
        let dimBottom = max(0, h - 0.8)
        for (i, bar) in dimBars.enumerated() {
            let day = i + 1
            bar.backgroundColor = canvasCG
            guard day <= count, let ny = normY(day) else {
                bar.isHidden = true
                bar.frame = .zero
                continue
            }
            let topY = max(0, h * (1.0 - CGFloat(ny)) - 0.5)
            let bh = dimBottom - topY
            if bh > 0 {
                bar.frame = CGRect(x: centerX(day) - bw * 0.5 - 0.25, y: topY, width: bw + 0.5, height: bh)
                bar.isHidden = (day == selectedValid)
            } else {
                bar.frame = .zero
                bar.isHidden = true
            }
        }

        // Selected-day wash / cap / stem / diamond.
        if let sel = selectedValid {
            let cx = centerX(sel), x = cx - bw * 0.5
            selWashLayer.frame = CGRect(x: cx - slotW * 0.44, y: 0, width: slotW * 0.88, height: h)
            let stem = CGMutablePath()
            if let ny = normY(sel) {
                let cursorY = h * (1.0 - CGFloat(ny)), peakY = max(2.5, cursorY)
                selCapLayer.frame = CGRect(x: x, y: max(0, cursorY), width: bw, height: 1.6)
                selCapLayer.backgroundColor = inkPrimaryCG
                stem.move(to: CGPoint(x: cx, y: 0))
                stem.addLine(to: CGPoint(x: cx, y: peakY))
                selStemLayer.strokeColor = dailyAlpha(accentCG, 0.55)
                var d = Path()
                d.addDiamond(at: CGPoint(x: cx, y: peakY), radius: 2.8)
                selDiamondLayer.path = d.cgPath
                selDiamondLayer.fillColor = accentCG
            } else {
                selCapLayer.frame = CGRect(x: x, y: h - 1, width: bw, height: 1.5)
                selCapLayer.backgroundColor = accentCG
                stem.move(to: CGPoint(x: cx, y: 0))
                stem.addLine(to: CGPoint(x: cx, y: h))
                selStemLayer.strokeColor = dailyAlpha(accentCG, 0.50)
                selDiamondLayer.path = nil
            }
            selStemLayer.path = stem
        }

        // Hover reticle layers.
        let hp = CGMutablePath()
        hp.move(to: .zero)
        hp.addLine(to: CGPoint(x: w, y: 0))
        hovHDashLayer.path = hp
        hovHDashLayer.strokeColor = dailyAlpha(reticleCG, 0.55)
        hovPeakLayer.backgroundColor = accentCG
    }

    /// Toggles resting vs hovering visibility and moves the single hovered dim slot.
    private func applyState(hoverDay: Int?, previous: Int?, force: Bool = false) {
        // Dim slot swap: restore previous hovered bar, hide newly hovered bar (O(1), zero path allocation).
        if let prev = previous, prev != selectedValid, prev >= 1, prev <= dimBars.count {
            let bar = dimBars[prev - 1]
            bar.isHidden = bar.frame.isEmpty
        }
        if let day = hoverDay, day >= 1, day <= dimBars.count {
            dimBars[day - 1].isHidden = true
        }
        let key = StateKey(hovering: hoverDay != nil, onSelected: hoverDay != nil && hoverDay == selectedValid)
        guard force || key != appliedState else { return }
        appliedState = key
        dimContainer.isHidden = !key.hovering && selectedValid == nil
        dimContainer.opacity = key.hovering ? 0.70 : 0.48
        if let sel = selectedValid {
            let emphasized = !key.hovering || key.onSelected
            selWashLayer.isHidden = false
            selWashLayer.backgroundColor = dailyAlpha(accentCG, isDark ? (emphasized ? 0.14 : 0.08) : (emphasized ? 0.09 : 0.05))
            selCapLayer.isHidden = false
            selStemLayer.isHidden = key.onSelected
            selDiamondLayer.isHidden = key.onSelected || normY(sel) == nil
        } else {
            for l in [selWashLayer, selCapLayer, selStemLayer, selDiamondLayer] { l.isHidden = true }
        }
        if !key.hovering {
            for l in hoverLayers { l.isHidden = true }
        }
    }

    // MARK: Hover hot path

    private func renderHover(day: Int) {
        let h = bounds.height, cx = centerX(day), bw = barW, x = cx - bw * 0.5
        let notSelected = (selectedValid != day)
        if let ny = normY(day) {
            let cursorY = h * (1.0 - CGFloat(ny)), peakY = max(2, cursorY)
            hovCapLayer.isHidden = !notSelected
            if notSelected {
                hovCapLayer.frame = CGRect(x: x, y: max(0, cursorY), width: bw, height: 1.2)
                hovCapLayer.backgroundColor = inkPrimaryCG
            }
            hovVLineLayer.backgroundColor = reticleCG
            hovHDashLayer.isHidden = false
            hovHDashLayer.position = CGPoint(x: 0, y: peakY)
            hovPeakLayer.isHidden = false
            hovPeakLayer.position = CGPoint(x: cx, y: peakY)
        } else {
            hovCapLayer.isHidden = !notSelected
            if notSelected {
                hovCapLayer.frame = CGRect(x: x, y: h - 1, width: bw, height: 1)
                hovCapLayer.backgroundColor = hairlineStrongCG
            }
            hovVLineLayer.backgroundColor = dailyAlpha(reticleCG, 0.65)
            hovHDashLayer.isHidden = true
            hovPeakLayer.isHidden = true
        }
        hovVLineLayer.isHidden = false
        hovVLineLayer.frame = CGRect(x: cx - 0.5, y: 0, width: 1, height: h)

        if let entry = tooltipEntry(for: day) {
            let alignTrailing = (day <= dayCount / 2)
            let ox = alignTrailing ? bounds.width - entry.size.width : 0
            tooltipLayer.contents = entry.image
            tooltipLayer.frame = CGRect(x: ox, y: 2, width: entry.size.width, height: entry.size.height)
            tooltipLayer.isHidden = false
        } else {
            tooltipLayer.isHidden = true
        }
    }

    /// Pre-rasterized @2x tooltip card (inverted plate, corner reticle brackets, date/total header,
    /// divider, up to 4 model swatch rows) — exact geometry of the legacy SwiftUI tooltip.
    private func tooltipEntry(for day: Int) -> TooltipEntry? {
        if let hit = tooltipCache[day] { return hit }
        guard let inputs, let theme else { return nil }
        let usage = inputs.dayLookup[day]
        let isCost = inputs.isCost
        let nonZero = Array((usage?.models ?? []).filter { isCost ? $0.cost >= 0.005 : $0.totalTokens > 0 }.prefix(4))

        let cardW = max(Self.tooltipMinW, min(Self.tooltipMaxW, bounds.width))
        let padX: CGFloat = 8, padY: CGFloat = 6
        let dateText = String(format: "%02d/%02d", inputs.month, day)
        let valueText: String? = usage.map { isCost ? formatCostTabular($0.cost) : formatTokensShort($0.totalTokens).uppercased() }
        let dateH = dailyMonoTextSize(dateText, size: 9.5, weight: .semibold).height
        let valH = valueText.map { dailyMonoTextSize($0, size: 10, weight: .bold).height } ?? dailyMonoTextSize(inputs.noDataText, size: 9, weight: .regular).height
        let row1H = max(dateH, valH)
        let rowH = max(5, dailyMonoTextSize("M", size: 8.5, weight: .bold).height)
        var cardH = padY + row1H + padY
        if !nonZero.isEmpty { cardH += 3 + 1 + CGFloat(nonZero.count) * (3 + rowH) }
        let size = CGSize(width: cardW, height: ceil(cardH))

        let isDark = self.isDark
        let bg = dailyAlpha(invertedBgCG, 0.96), ink = invertedInkCG
        let rows: [(code: String, value: String, swatch: CGColor)] = nonZero.map { m in
            (m.shortCode, isCost ? formatCostTabular(m.cost) : formatTokensShort(m.totalTokens).uppercased(), resolveCGColor(theme.modelColor(m.modelClass), isDark: isDark))
        }
        let noData = inputs.noDataText
        guard let image = renderDailyLayerImage(size: size, scale: currentScale, draw: { ctx in
            ctx.setFillColor(bg)
            ctx.fill(CGRect(origin: .zero, size: size))
            let r1y = padY + row1H * 0.5
            drawCGMonoText(in: ctx, text: dateText, size: 9.5, weight: .semibold, color: dailyAlpha(ink, 0.72), at: CGPoint(x: padX, y: r1y), anchor: .leading)
            if let valueText {
                drawCGMonoText(in: ctx, text: valueText, size: 10, weight: .bold, color: ink, at: CGPoint(x: size.width - padX, y: r1y), anchor: .trailing)
            } else {
                drawCGMonoText(in: ctx, text: noData, size: 9, weight: .regular, color: dailyAlpha(ink, 0.6), at: CGPoint(x: size.width - padX, y: r1y), anchor: .trailing)
            }
            if !rows.isEmpty {
                let divY = padY + row1H + 3
                ctx.setFillColor(dailyAlpha(ink, 0.22))
                ctx.fill(CGRect(x: padX, y: divY, width: size.width - padX * 2, height: 1))
                var top = divY + 1 + 3
                for row in rows {
                    let cy = top + rowH * 0.5
                    ctx.setFillColor(row.swatch)
                    ctx.fill(CGRect(x: padX, y: cy - 2.5, width: 5, height: 5))
                    drawCGMonoText(in: ctx, text: row.code, size: 8.5, weight: .bold, color: dailyAlpha(ink, 0.85), at: CGPoint(x: padX + 10, y: cy), anchor: .leading)
                    drawCGMonoText(in: ctx, text: row.value, size: 8.5, weight: .regular, color: ink, at: CGPoint(x: size.width - padX, y: cy), anchor: .trailing)
                    top += rowH + 3
                }
            }
            var brackets = Path()
            let inset = CGRect(x: 0.5, y: 0.5, width: max(0, size.width - 1), height: max(0, size.height - 1))
            brackets.addCornerBrackets(rect: inset, arm: min(4, min(size.width, size.height) / 3))
            ctx.addPath(brackets.cgPath)
            ctx.setStrokeColor(dailyAlpha(ink, 0.45))
            ctx.setLineWidth(1)
            ctx.setLineCap(.square)
            ctx.setLineJoin(.miter)
            ctx.strokePath()
        }) else { return nil }
        let entry = TooltipEntry(image: image, size: size)
        if tooltipCache.count >= 32 { tooltipCache.removeAll(keepingCapacity: true) }
        tooltipCache[day] = entry
        return entry
    }

    private func syncCursor() {
        guard let token = cursorToken else { return }
        let want = currentHoveredDay != nil && onSelectDay != nil && isPanelVisible
        guard want != cursorActive else { return }
        cursorActive = want
        PointingCursorCoordinator.shared.setPointing(want, token: token)
    }

    override func mouseEntered(with event: NSEvent) { handleMove(event) }
    override func mouseMoved(with event: NSEvent) { handleMove(event) }
    override func mouseExited(with event: NSEvent) { endHover() }

    @inline(__always)
    private func day(at pt: CGPoint, daysInMonth: Int) -> Int {
        let sw = max(1, bounds.width / CGFloat(max(1, daysInMonth)))
        return min(daysInMonth, max(1, Int(pt.x / sw) + 1))
    }

    private func handleMove(_ event: NSEvent) {
        guard let inputs, isPanelVisible else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(pt) else {
            endHover()
            return
        }
        let nextDay = day(at: pt, daysInMonth: max(1, inputs.daysInMonth))
        if nextDay == currentHoveredDay { return }
        let previous = currentHoveredDay
        currentHoveredDay = nextDay
        syncCursor()
        caWithoutActions {
            applyState(hoverDay: nextDay, previous: previous)
            renderHover(day: nextDay)
            headerChannel?.setHoverBadge(selectedValid != nil ? headerMemo?.hoverBadge : nil)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isPanelVisible, inputs != nil, onSelectDay != nil else {
            mouseDownPt = nil
            super.mouseDown(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(pt) else {
            mouseDownPt = nil
            super.mouseDown(with: event)
            return
        }
        mouseDownPt = pt
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPt = nil }
        guard let down = mouseDownPt else {
            super.mouseUp(with: event)
            return
        }
        guard isPanelVisible, let inputs, let onSelectDay else { return }
        let upPt = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(upPt), hypot(upPt.x - down.x, upPt.y - down.y) <= 6 else { return }
        let d = day(at: upPt, daysInMonth: max(1, inputs.daysInMonth))
        CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled)
        onSelectDay(d, inputs.dayLookup[d])
    }

    private func endHover() {
        mouseDownPt = nil
        if cursorActive, let token = cursorToken {
            cursorActive = false
            PointingCursorCoordinator.shared.setPointing(false, token: token)
        }
        guard let previous = currentHoveredDay else { return }
        currentHoveredDay = nil
        caWithoutActions {
            applyState(hoverDay: nil, previous: previous)
        }
        headerChannel?.setHoverBadge(nil)
    }
}
