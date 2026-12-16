import SwiftUI
import AppKit
import QuartzCore

// Time tab + oscilloscope Week / Month / Year single-plane precision charts.

private struct TimeStripHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

private struct TimeInteractionScope: Hashable {
    let usageFilter: UsageSourceFilter
    let effectiveSourcesMask: Int
    let deviceScopeRevision: UInt64
}

private struct TimeToolbar: View {
    @Binding var range: TimeRange
    let filters: [UsageSourceFilter]
    let selection: UsageSourceFilter
    let selectSource: (UsageSourceFilter) -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(TimeRange.allCases, id: \.self) { item in
                    rangeTab(item)
                        .frame(width: filters.isEmpty ? nil : 66)
                }
                if !filters.isEmpty {
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        ForEach(filters, id: \.self) { filter in sourcePill(filter) }
                    }
                }
            }
            .padding(.horizontal, filters.isEmpty ? 0 : 12)
            .frame(height: 27)
            HairlineRule(showCrosshairs: true)
        }
        .onDisappear { if !isStaticRender { hovered = nil } }
    }

    private func rangeTab(_ item: TimeRange) -> some View {
        let selected = range == item
        let token = "time-range-\(item.rawValue)"
        let label = item.label(loc)
        return monoText(label.uppercased(), 9.5, weight: selected ? .semibold : .regular,
                        color: selected ? theme.inkPrimary : theme.inkSecondary, tracking: 0.8)
            .fixedSize()
            .frame(maxWidth: .infinity).frame(height: 27)
            .background(alignment: .bottom) {
                if selected {
                    Rectangle().fill(theme.accent).frame(height: 1.5)
                } else if !isStaticRender && hovered == token {
                    theme.surfaceRaised.opacity(0.42)
                }
            }
            .modifier(action(token, label: label, selected: selected) {
                // The panel's timeRange observer already plays the tab detent.
                range = item
            })
    }

    private func sourcePill(_ filter: UsageSourceFilter) -> some View {
        let selected = selection == filter
        let token = "time-source-\(filter.rawValue)"
        let name = filter.agentSource?.displayName ?? filter.pillLabel
        let pill = Capsule()
        return monoText(filter.agentSource?.badgeCode ?? filter.pillLabel, 8.5,
                        weight: selected ? .semibold : .regular,
                        color: selected ? theme.inkPrimary : theme.inkSecondary, tracking: 0.5)
            .fixedSize()
            .frame(width: 38, height: 19)
            .background {
                if selected {
                    pill.fill(theme.accent.opacity(theme.isDark ? 0.16 : 0.10))
                    pill.strokeBorder(theme.hairline, lineWidth: 0.65)
                } else if !isStaticRender && hovered == token {
                    pill.fill(theme.surfaceRaised.opacity(0.42))
                }
            }
            .frame(height: 27)
            .modifier(action(token, label: name, selected: selected) {
                CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled)
                selectSource(filter)
            })
    }

    private func action(_ token: String, label: String, selected: Bool, activate: @escaping () -> Void) -> TelemetryStaticSafeActionModifier {
        TelemetryStaticSafeActionModifier(
            isStaticRender: isStaticRender, cursorToken: token, enabled: true,
            helpText: label, a11yLabel: label, isSelected: selected,
            onHoverChanged: { inside in hovered = inside ? token : (hovered == token ? nil : hovered) },
            onActivate: { if !selected { activate() } }
        )
    }
}

struct TimeTabView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @State private var rangeTransition: TabTransitionState<TimeRange>
    @State private var stripHeight: CGFloat = 28

    init(store: UsageStore) {
        self.store = store
        _rangeTransition = State(initialValue: TabTransitionState(initial: store.timeRange))
    }

    var body: some View {
        let activeRange = rangeTransition.activeId
        let activeKey = PanelHeightKey.make(store: store, tabOverride: .time, timeRangeOverride: activeRange)
        let anim: Animation? = isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : (theme.isNotch ? TelemetryMotion.tabContent : TelemetryMotion.popoverTabContent))

        VStack(spacing: 0) {
            TimeToolbar(range: $store.timeRange, filters: store.dataSources.visibleUsageFilters,
                        selection: store.dataSources.usageFilter, selectSource: store.selectUsageSourceFilter)
                .background(GeometryReader { Color.clear.preference(key: TimeStripHeightKey.self, value: $0.size.height) })
                .onPreferenceChange(TimeStripHeightKey.self) { if $0 > 1, abs($0 - stripHeight) > 0.5 { stripHeight = $0 } }

            ZStack(alignment: .top) {
                rangeContent(for: activeRange).id(activeRange)
                    .background(GeometryReader { Color.clear.preference(key: ContentHeightsKey.self, value: [activeKey: stripHeight + $0.size.height]) })
                    .transition(TelemetryMotion.tabContentTransition(direction: rangeTransition.direction, isNotch: theme.isNotch, reduceMotion: reduceMotion))
            }
            .frame(maxWidth: .infinity, alignment: .top).clipped().animation(anim, value: rangeTransition)
        }
        .onChange(of: store.timeRange) { nextRange in
            var next = rangeTransition
            next.transition(to: nextRange, in: TimeRange.allCases)
            rangeTransition = next
        }
    }

    @ViewBuilder
    private func rangeContent(for range: TimeRange) -> some View {
        let timeData = store.activeTimeData(for: range)
        let activeFilter = store.dataSources.usageFilter
        let effectiveMask = store.dataSources.effectiveUsageSourcesMask
        let deviceScopeRev = store.deviceScopeRevision
        let todayKey = store.currentCalendarIdentity().localDayKey
        let interactionScope = TimeInteractionScope(
            usageFilter: activeFilter,
            effectiveSourcesMask: effectiveMask,
            deviceScopeRevision: deviceScopeRev
        )
        VStack(spacing: 0) {
            switch range {
            case .week:
                if let data = timeData {
                    if store.visualMode == .instrument {
                        PolarChronometerWeekChart(store: store, timeData: data).id(interactionScope)
                    } else {
                        WeekTimeChart(store: store, timeData: data)
                    }
                    timeDisclosureFootnote(for: .week)
                } else { timeStateView }
            case .month:
                if let data = timeData {
                    if store.visualMode == .instrument {
                        MonthElevationInstrumentChart(timeData: data, year: store.viewingYear, month: store.viewingMonth)
                            .equatable()
                            .id(interactionScope)
                    } else {
                        MonthTimeChart(
                            timeData: data,
                            year: store.viewingYear,
                            month: store.viewingMonth,
                            usageFilter: activeFilter,
                            effectiveSourcesMask: effectiveMask,
                            deviceScopeRevision: deviceScopeRev,
                            todayKey: todayKey
                        )
                        .equatable()
                    }
                    timeDisclosureFootnote(for: .month)
                } else { timeStateView }
            case .year:
                if store.visualMode == .instrument {
                    TopographicYearContourChart(store: store).id(interactionScope)
                } else {
                    YearHeatmap(store: store)
                }
                if store.effectiveYearPhase.value != nil || store.effectiveYearPhase == .empty {
                    timeDisclosureFootnote(for: .year)
                }
            }
        }
    }

    @ViewBuilder
    private func timeDisclosureFootnote(for range: TimeRange) -> some View {
        let isMultiAll = store.dataSources.hasMultipleSources && store.dataSources.usageFilter == .all
        let hasEstimated = store.activeTimeHasEstimatedDuration(for: range)
        let isPartial = store.activeTimeIsPartial(for: range)
        let hasMergedOverlaps = store.activeTimeHasMergedOverlaps(for: range)
        if isPartial || hasEstimated || hasMergedOverlaps || isMultiAll {
            HairlineRule(showCrosshairs: false)
            HStack(spacing: 5) {
                if isPartial {
                    DiamondTagBadge(text: loc("timePartialSourcesBadge"), color: theme.signalAmber, fontSize: 7.0)
                }
                if hasEstimated {
                    DiamondTagBadge(text: loc("timeEstimatedBadge"), color: theme.accentSecondary, fontSize: 7.0, showDiamond: false)
                }
                if !isPartial && !hasEstimated {
                    monoText("*", 9.5, weight: .bold, color: theme.accent)
                }
                Text(loc(isPartial ? "timePartialSourcesNote" : (hasEstimated ? "timeEstimatedNote" : "timeOverlapMergedNote")))
                    .font(.system(size: 8.5))
                    .foregroundColor(theme.inkMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
    }

    @ViewBuilder
    private var timeStateView: some View {
        let isFailed = store.isCurrentMonth ? store.effectiveCurrentMonthPhase.hasFailedWithoutValue : store.effectiveHistoricalMonthPhase.hasFailedWithoutValue
        let isLoading = store.isCurrentMonth ? store.effectiveCurrentMonthPhase.isLoading : store.effectiveHistoricalMonthPhase.isLoading
        if isLoading || store.isLoading { TelemetrySkeleton() }
        else {
            TelemetryStateBox(icon: isFailed ? "exclamationmark.triangle" : "tray", tint: isFailed ? theme.signalAmber : theme.inkMuted,
                              text: loc(isFailed ? "loadFailed" : "noData"), retryAction: isFailed ? { store.refresh(force: true) } : nil)
        }
    }
}

// MARK: - Shared Year Phase Container, Cached Date Formatters, Interval Hit-Test & KPI Strip

struct YearPhaseContainer<Content: View>: View {
    @ObservedObject var store: UsageStore
    @ViewBuilder let content: ([String: Int]) -> Content
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    private var yearRequestKey: String {
        "\(store.viewingTimeYear)|\(store.dataSources.effectiveUsageSourcesMask)|\(store.dataSources.enabledSourcesMask)|\(store.yearTimeDataRevision)|\(store.deviceScopeRevision)|\(store.currentCalendarIdentity().timeZoneId)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch store.effectiveYearPhase {
            case .loaded(let d), .loading(cached: .some(let d)), .failed(_, cached: .some(let d)): content(d)
            case .empty: content([:])
            case .failed(_, cached: nil):
                TelemetryStateBox(icon: "exclamationmark.triangle", tint: theme.signalAmber, text: loc("loadFailed")) {
                    store.loadYearTime(store.viewingTimeYear, force: true)
                }
            case .idle, .loading(cached: nil): TelemetrySkeleton()
            }
        }
        .onAppear {
            if !isStaticRender { store.ensureYearTimeLoaded(for: store.viewingTimeYear) }
        }
        .onChange(of: yearRequestKey) { _ in
            if !isStaticRender { store.ensureYearTimeLoaded(for: store.viewingTimeYear) }
        }
    }
}

enum TimeDateFormatters {
    private static let lock = NSLock()
    private static var mediumDateByLocale: [String: DateFormatter] = [:], weekdaySymbolsByLocale: [String: [String]] = [:]

    static func displayDate(_ dayKey: String, languageCode: String) -> String {
        guard let date = TimeLogic.date(fromDayKey: dayKey) else { return dayKey }
        lock.lock()
        defer { lock.unlock() }
        let df = mediumDateByLocale[languageCode] ?? {
            let d = DateFormatter()
            d.dateStyle = .medium
            d.timeStyle = .none
            d.locale = Locale(identifier: languageCode)
            mediumDateByLocale[languageCode] = d
            return d
        }()
        return df.string(from: date)
    }

    static func mondayFirstWeekdaySymbols(languageCode: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = weekdaySymbolsByLocale[languageCode] { return cached }
        let df = DateFormatter()
        df.locale = Locale(identifier: languageCode)
        let s = df.shortWeekdaySymbols ?? []
        let result = s.count == 7 ? (0..<7).map { s[($0 + 1) % 7] } : ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
        weekdaySymbolsByLocale[languageCode] = result
        return result
    }
}

func mondayFirstWeekdaySymbols(_ loc: Localizer) -> [String] { TimeDateFormatters.mondayFirstWeekdaySymbols(languageCode: loc.language.rawValue) }

private struct HoveredTimeInterval: Equatable, Sendable { let dayKey: String, interval: ActiveInterval }

private func hitTestTimeInterval(x: CGFloat, innerX0: CGFloat, innerW: CGFloat, minBarW: CGFloat, tolerance: CGFloat, intervals: [ActiveInterval]) -> ActiveInterval? {
    guard innerW > 0, !intervals.isEmpty else { return nil }
    var best: ActiveInterval?, bestDist = CGFloat.greatestFiniteMagnitude
    for iv in intervals {
        let barW = max(minBarW, innerW * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
        let bx = innerX0 + min(max(0, innerW * CGFloat(iv.startSec) / 86400.0), max(0, innerW - barW))
        if x >= bx - tolerance && x <= bx + barW + tolerance {
            let d = abs(x - (bx + barW * 0.5))
            if d < bestDist {
                bestDist = d
                best = iv
            }
        }
    }
    return best
}

private func alignedChartAxis<Content: View>(@ViewBuilder _ content: @escaping (CGFloat) -> Content) -> some View {
    HStack(spacing: 6) {
        Color.clear.frame(width: 32, height: 1)
        GeometryReader { content($0.size.width) }.frame(height: 10)
        Color.clear.frame(width: 44, height: 1)
    }
}

struct TimeKpiStrip: View {
    let items: [(label: String, value: String)]
    @Environment(\.agyTheme) private var theme

    private static func splitKpiValue(_ raw: String) -> (number: String, unit: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return ("", "") }
        let idx = t.firstIndex { !($0.isNumber || $0 == "." || $0 == "," || $0 == "-" || $0 == "+") } ?? t.endIndex
        return idx == t.startIndex ? (t.uppercased(), "") : (String(t[..<idx]), String(t[idx...]).trimmingCharacters(in: .whitespaces).uppercased())
    }

    var body: some View {
        VStack(spacing: 0) {
            DividedRow(items: items, dividerOpacity: 0.8) { _, item in
                let p = Self.splitKpiValue(item.value)
                VStack(alignment: .leading, spacing: 2) {
                    monoText(item.label.uppercased(), 7.5, color: theme.inkMuted, tracking: 0.8).lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                        monoText(p.number, 21, weight: .ultraLight, color: theme.inkPrimary, tabular: true).lineLimit(1).minimumScaleFactor(0.75)
                        if !p.unit.isEmpty { monoText(p.unit, 8.5, color: theme.inkMuted, tracking: 0.5).lineLimit(1) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 8)
            }
            HairlineRule(showCrosshairs: true)
        }
    }
}

// MARK: - Classic Hover Isolation Models & Dedicated Row Artwork Cache

@MainActor private let classicTimeRowArtworkCache = TelemetryArtworkCache(maxEntries: 20, observeMemoryPressure: true)

@MainActor
private final class TimeIntervalHoverModel<Scope: Equatable & Sendable>: ObservableObject {
    @Published private(set) var inspection: ChartInspectionState<Scope, HoveredTimeInterval>

    init(initialScope: Scope) {
        self.inspection = ChartInspectionState(scope: initialScope)
    }

    @inline(__always)
    func hovered(for scope: Scope) -> HoveredTimeInterval? {
        inspection.scope == scope ? inspection.target : nil
    }

    func syncScope(_ scope: Scope) {
        guard inspection.scope != scope else { return }
        var next = inspection
        next.syncScope(scope)
        inspection = next
    }

    func setHovered(_ target: HoveredTimeInterval, scope: Scope) {
        if inspection.scope == scope && inspection.target == target { return }
        var next = inspection
        next.syncScope(scope)
        next.setTarget(target)
        inspection = next
    }

    func clearIfDayMatches(_ predicate: (String) -> Bool, scope: Scope) {
        guard inspection.scope == scope, let cur = inspection.target, predicate(cur.dayKey) else { return }
        var next = inspection
        next.reset()
        inspection = next
    }

    func reset() {
        guard inspection.target != nil else { return }
        var next = inspection
        next.reset()
        inspection = next
    }
}

/// Inert lifetime box owned via `@StateObject` so Classic Week/Month hover sweeps never re-evaluate outer KPIs or static rows.
@MainActor
private final class TimeIntervalHoverBox<Scope: Equatable & Sendable>: ObservableObject {
    let model: TimeIntervalHoverModel<Scope>
    init(initialScope: Scope) {
        self.model = TimeIntervalHoverModel(initialScope: initialScope)
    }
}

// MARK: - Classic Week Oscilloscope Chart

private struct WeekTimeRowData: Equatable {
    let index: Int
    let dayKey: String
    let inMonth: Bool
    let isToday: Bool
    let hasDay: Bool
    let totalSeconds: Int
    let intervals: [ActiveInterval]
    let nowMin: Int
    let nowFrac: CGFloat
    let digest: Int
}

private struct WeekTimeChartData: Equatable {
    let dayKeys: [String]
    let rows: [WeekTimeRowData]
    let weekTotal: Int
    let avgTotal: Int
    let longestSec: Int
    let weekRangeLabel: String
    let canDecrement: Bool
    let canIncrement: Bool

    static func build(
        viewingYear: Int,
        viewingMonth: Int,
        resolvedWeekMonday: Date?,
        timeData: TimeData,
        todayKey: String = AppDate.dayKey(Date())
    ) -> WeekTimeChartData {
        let monthPrefix = String(format: "%04d-%02d-", viewingYear, viewingMonth)
        let weeks = TimeLogic.weeksOfMonth(year: viewingYear, month: viewingMonth)
        let idx = resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) }
        let dayKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        let now = Date()
        let rendered = TimeLogic.renderedDayKeys(dayKeys, monthPrefix: monthPrefix, days: timeData.days)
        let weekTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: rendered)
        let avgTotal = weekTotal / TimeLogic.avgDivisor(dayKeys: dayKeys, todayKey: todayKey, renderedCount: rendered.count)
        let longestSec = TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: rendered)
        let c = AppDate.gregorian.dateComponents([.hour, .minute], from: now)
        let nowMin = min(max((c.hour ?? 0) * 60 + (c.minute ?? 0), 0), 1440)
        let nowFrac = CGFloat(nowMin * 60) / 86400.0

        let rows: [WeekTimeRowData] = dayKeys.enumerated().map { offset, key in
            let inMonth = key.hasPrefix(monthPrefix)
            let day = timeData.days[key]
            let isToday = (key == todayKey)
            let intervals = day?.intervals ?? []
            var acc: UInt64 = 14695981039346656037
            fnvMix(&acc, inMonth ? 1 : 0)
            fnvMix(&acc, isToday ? nowMin : -1)
            fnvMix(&acc, intervals.count)
            for iv in intervals {
                fnvMix(&acc, iv.startSec)
                fnvMix(&acc, iv.endSec)
                if let m = iv.model { fnvMix(&acc, m) }
            }
            return WeekTimeRowData(
                index: offset,
                dayKey: key,
                inMonth: inMonth,
                isToday: isToday,
                hasDay: day != nil,
                totalSeconds: day?.totalSeconds ?? 0,
                intervals: intervals,
                nowMin: isToday ? nowMin : -1,
                nowFrac: nowFrac,
                digest: Int(truncatingIfNeeded: acc)
            )
        }
        return WeekTimeChartData(
            dayKeys: dayKeys,
            rows: rows,
            weekTotal: weekTotal,
            avgTotal: avgTotal,
            longestSec: longestSec,
            weekRangeLabel: "\(shortMonthDay(dayKeys.first ?? "")) – \(shortMonthDay(dayKeys.last ?? ""))",
            canDecrement: (idx ?? 0) > 0,
            canIncrement: idx.map { $0 < weeks.count - 1 } ?? false
        )
    }
}

private struct WeekTimeHoverScope: Equatable, Sendable {
    let dayKeys: [String]
    let usageFilter: UsageSourceFilter
    let effectiveSourcesMask: Int
    let deviceScopeRevision: UInt64
}

struct WeekTimeChart: View {
    @ObservedObject var store: UsageStore
    let timeData: TimeData

    @StateObject private var hoverBox = TimeIntervalHoverBox<WeekTimeHoverScope>(
        initialScope: WeekTimeHoverScope(dayKeys: [], usageFilter: .all, effectiveSourcesMask: 0, deviceScopeRevision: 0)
    )

    var body: some View {
        let data = WeekTimeChartData.build(
            viewingYear: store.viewingYear,
            viewingMonth: store.viewingMonth,
            resolvedWeekMonday: store.resolvedWeekMonday,
            timeData: timeData,
            todayKey: store.currentCalendarIdentity().localDayKey
        )
        let scope = WeekTimeHoverScope(
            dayKeys: data.dayKeys,
            usageFilter: store.dataSources.usageFilter,
            effectiveSourcesMask: store.dataSources.effectiveUsageSourcesMask,
            deviceScopeRevision: store.deviceScopeRevision
        )
        WeekTimeChartPlate(
            data: data,
            hoverScope: scope,
            hoverBox: hoverBox,
            onDecrement: { store.navigateTimeWeek(offset: -1) },
            onIncrement: { store.navigateTimeWeek(offset: 1) }
        )
        .equatable()
    }
}

private struct WeekTimeChartPlate: View, Equatable {
    let data: WeekTimeChartData
    let hoverScope: WeekTimeHoverScope
    let hoverBox: TimeIntervalHoverBox<WeekTimeHoverScope>
    let onDecrement: () -> Void
    let onIncrement: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible

    fileprivate static let gridHours = [0, 6, 12, 18, 24]

    static func == (lhs: WeekTimeChartPlate, rhs: WeekTimeChartPlate) -> Bool {
        lhs.data == rhs.data && lhs.hoverScope == rhs.hoverScope && lhs.hoverBox === rhs.hoverBox
    }

    var body: some View {
        let symbols = mondayFirstWeekdaySymbols(loc)

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeWeekTotal"), TimeLogic.formatDurationShort(data.weekTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(data.avgTotal)),
                (loc("timeLongest"), TimeLogic.formatDurationShort(data.longestSec)),
            ])
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    TelemetryStepper(
                        label: data.weekRangeLabel,
                        canDecrement: data.canDecrement,
                        canIncrement: data.canIncrement,
                        onDecrement: onDecrement,
                        onIncrement: onIncrement
                    )
                    Spacer()
                    WeekTimeHoverReadout(scope: hoverScope, hoverModel: hoverBox.model)
                }
                VStack(spacing: 2) {
                    ForEach(data.rows, id: \.dayKey) { row in
                        WeekTimeRowView(
                            row: row,
                            scope: hoverScope,
                            symbol: symbols.indices.contains(row.index) ? symbols[row.index].uppercased() : "",
                            hoverBox: hoverBox
                        )
                    }
                }
                .background(DotGraticuleBackground(spacing: 12))
                alignedChartAxis { w in
                    ZStack(alignment: .leading) {
                        ForEach(Self.gridHours, id: \.self) { h in
                            monoText(String(format: "%02d", h), 8, color: theme.inkMuted).position(x: min(max(w * CGFloat(h) / 24.0, 6), w - 8), y: 5)
                        }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .onAppear { hoverBox.model.syncScope(hoverScope) }
        .onChange(of: hoverScope) { hoverBox.model.syncScope($0) }
        .onChange(of: isPanelVisible) { if !$0 { hoverBox.model.reset() } }
        .onDisappear { hoverBox.model.reset() }
    }
}

private struct WeekTimeHoverReadout: View {
    let scope: WeekTimeHoverScope
    @ObservedObject var hoverModel: TimeIntervalHoverModel<WeekTimeHoverScope>

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hovered = isStaticRender ? nil : hoverModel.hovered(for: scope)
        HStack(spacing: 5) {
            if let h = hovered {
                Rectangle().fill(theme.modelColor(h.interval.model)).frame(width: 5, height: 5)
                monoText(shortMonthDay(h.dayKey), 9.5, color: theme.inkSecondary).lineLimit(1)
                monoText("\(TimeLogic.formatClock(h.interval.startSec))–\(TimeLogic.formatClock(h.interval.endSec))", 9.5, weight: .bold, color: theme.inkPrimary, tabular: true).lineLimit(1)
                monoText(TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased(), 9.5, color: theme.accent, tabular: true).lineLimit(1)
            }
        }
        .frame(height: 12)
    }
}

private struct WeekTimeRowView: View {
    let row: WeekTimeRowData
    let scope: WeekTimeHoverScope
    let symbol: String
    let hoverBox: TimeIntervalHoverBox<WeekTimeHoverScope>

    @Environment(\.agyTheme) private var theme

    var body: some View {
        let currentTheme = theme
        let artKey = TelemetryArtKey(
            "classicWeekRowCG",
            ints: [row.inMonth ? 1 : 0, row.nowMin, row.digest],
            strings: [row.dayKey],
            theme: currentTheme.cacheKey
        )

        HStack(spacing: 6) {
            monoText(symbol, 8.5, weight: row.isToday ? .bold : .medium, color: row.isToday ? theme.accent : theme.inkSecondary)
                .frame(width: 32, alignment: .leading)
            GeometryReader { geo in
                ZStack {
                    CachedCGTelemetryArtwork(
                        key: artKey,
                        width: geo.size.width,
                        height: geo.size.height,
                        cache: classicTimeRowArtworkCache
                    ) { ctx, sz in
                        Self.drawCGStaticRow(in: ctx, size: sz, row: row, theme: currentTheme)
                    }
                    .allowsHitTesting(false)

                    WeekTimeRowInteractiveLayer(
                        row: row,
                        scope: scope,
                        rowWidth: geo.size.width,
                        hoverModel: hoverBox.model
                    )
                }
            }
            .frame(height: 21)
            monoText(row.inMonth || row.hasDay ? TimeLogic.formatDurationShort(row.totalSeconds).uppercased() : "", 9,
                     weight: row.totalSeconds > 0 ? .semibold : .regular, color: row.totalSeconds > 0 ? theme.inkPrimary : theme.inkMuted)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.vertical, 1).background(row.isToday ? theme.accentSoft : Color.clear)
    }

    private static func drawCGStaticRow(in ctx: CGContext, size sz: CGSize, row: WeekTimeRowData, theme: AGYTheme) {
        let isDark = theme.isDark
        if !row.inMonth {
            ctx.setFillColor(resolveCGColor(theme.hairline.opacity(0.4), isDark: isDark))
            ctx.fill(CGRect(x: 1, y: 1, width: max(0, sz.width - 2), height: sz.height - 2))
        }
        let grid = CGMutablePath()
        for h in WeekTimeChartPlate.gridHours {
            let gx = min(sz.width - 1, sz.width * CGFloat(h) / 24.0)
            grid.move(to: CGPoint(x: gx, y: 0))
            grid.addLine(to: CGPoint(x: gx, y: sz.height))
        }
        let midY = sz.height * 0.5
        grid.move(to: CGPoint(x: 0, y: midY))
        grid.addLine(to: CGPoint(x: sz.width, y: midY))
        ctx.setStrokeColor(resolveCGColor(theme.hairline, isDark: isDark))
        ctx.setLineWidth(1)
        ctx.addPath(grid)
        ctx.strokePath()

        if row.isToday {
            ctx.setFillColor(resolveCGColor(theme.accent, isDark: isDark))
            ctx.fill(CGRect(x: min(sz.width - 1.2, sz.width * row.nowFrac), y: 0, width: 1.2, height: sz.height))
        }

        for iv in row.intervals {
            let bw = max(3, sz.width * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
            let x = min(max(0, sz.width * CGFloat(iv.startSec) / 86400.0), max(0, sz.width - bw))
            let col = theme.modelColor(iv.model)
            let capH: CGFloat = 8, barH: CGFloat = 4
            let capCG = resolveCGColor(col, isDark: isDark)
            ctx.setFillColor(capCG)
            ctx.fill([
                CGRect(x: x, y: midY - capH * 0.5, width: 1, height: capH),
                CGRect(x: x + bw - 1, y: midY - capH * 0.5, width: 1, height: capH),
            ])
            ctx.setFillColor(resolveCGColor(col.opacity(0.92), isDark: isDark))
            ctx.fill(CGRect(x: x + 1, y: midY - barH * 0.5, width: max(1, bw - 2), height: barH))
        }
    }
}

private struct WeekTimeRowInteractiveLayer: View {
    let row: WeekTimeRowData
    let scope: WeekTimeHoverScope
    let rowWidth: CGFloat
    @ObservedObject var hoverModel: TimeIntervalHoverModel<WeekTimeHoverScope>

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hovered = isStaticRender ? nil : hoverModel.hovered(for: scope)
        let activeInterval: ActiveInterval? = (hovered?.dayKey == row.dayKey) ? hovered?.interval : nil

        ZStack {
            Canvas { ctx, sz in
                guard let iv = activeInterval else { return }
                let midY = sz.height * 0.5
                let bw = max(3, sz.width * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
                let x = min(max(0, sz.width * CGFloat(iv.startSec) / 86400.0), max(0, sz.width - bw))
                let col = theme.modelColor(iv.model)
                let capH: CGFloat = 10, barH: CGFloat = 5.5
                ctx.fillRect(CGRect(x: x, y: midY - capH * 0.5, width: 1, height: capH), color: col)
                ctx.fillRect(CGRect(x: x + 1, y: midY - barH * 0.5, width: max(1, bw - 2), height: barH), color: col)
                ctx.fillRect(CGRect(x: x + bw - 1, y: midY - capH * 0.5, width: 1, height: capH), color: col)
            }
            .allowsHitTesting(false)

            if !isStaticRender {
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        if case .active(let pt) = phase {
                            if let hit = hitTestTimeInterval(x: pt.x, innerX0: 0, innerW: rowWidth, minBarW: 3, tolerance: 3, intervals: row.intervals) {
                                hoverModel.setHovered(HoveredTimeInterval(dayKey: row.dayKey, interval: hit), scope: scope)
                            } else {
                                hoverModel.clearIfDayMatches({ $0 == row.dayKey }, scope: scope)
                            }
                        } else {
                            hoverModel.clearIfDayMatches({ $0 == row.dayKey }, scope: scope)
                        }
                    }
            }
        }
    }
}

// MARK: - Classic Month Oscilloscope Chart

private struct MonthDayCellData: Equatable {
    let dayKey: String
    let inMonth: Bool
    let isToday: Bool
    let dayNumberText: String?
    let intervals: [ActiveInterval]
}

private struct MonthWeekRowData: Equatable {
    let weekIndex: Int
    let dayKeys: [String]
    let dayKeySet: Set<String>
    let firstDayLabel: String
    let weekTotal: Int
    let cells: [MonthDayCellData]
    let digest: Int
}

struct MonthTimeChart: View, Equatable {
    let timeData: TimeData, year: Int, month: Int, usageFilter: UsageSourceFilter
    let effectiveSourcesMask: Int, deviceScopeRevision: UInt64
    private let todayKey: String

    init(
        timeData: TimeData,
        year: Int,
        month: Int,
        usageFilter: UsageSourceFilter = .all,
        effectiveSourcesMask: Int = 0,
        deviceScopeRevision: UInt64 = 0,
        todayKey: String = AppDate.dayKey(Date())
    ) {
        self.timeData = timeData
        self.year = year
        self.month = month
        self.usageFilter = usageFilter
        self.effectiveSourcesMask = effectiveSourcesMask
        self.deviceScopeRevision = deviceScopeRevision
        self.todayKey = todayKey
    }

    static func == (lhs: MonthTimeChart, rhs: MonthTimeChart) -> Bool {
        lhs.year == rhs.year
            && lhs.month == rhs.month
            && lhs.usageFilter == rhs.usageFilter
            && lhs.effectiveSourcesMask == rhs.effectiveSourcesMask
            && lhs.deviceScopeRevision == rhs.deviceScopeRevision
            && lhs.todayKey == rhs.todayKey
            && lhs.timeData == rhs.timeData
    }

    var body: some View {
        MonthTimePlateContent(
            timeData: timeData,
            year: year,
            month: month,
            usageFilter: usageFilter,
            effectiveSourcesMask: effectiveSourcesMask,
            deviceScopeRevision: deviceScopeRevision,
            todayKey: todayKey
        )
    }
}

private struct MonthTimePlateContent: View {
    let timeData: TimeData, year: Int, month: Int, usageFilter: UsageSourceFilter

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @StateObject private var hoverBox = TimeIntervalHoverBox<String>(initialScope: "")

    private let monthPrefix: String
    private let hoverScopeKey: String
    private let monthTotal: Int
    private let avgSec: Int
    private let longestSec: Int
    private let weekRows: [MonthWeekRowData]

    init(
        timeData: TimeData,
        year: Int,
        month: Int,
        usageFilter: UsageSourceFilter,
        effectiveSourcesMask: Int,
        deviceScopeRevision: UInt64,
        todayKey: String
    ) {
        self.timeData = timeData
        self.year = year
        self.month = month
        self.usageFilter = usageFilter
        let prefix = String(format: "%04d-%02d-", year, month)
        self.monthPrefix = prefix
        self.hoverScopeKey = "\(prefix)|\(usageFilter.rawValue)|\(effectiveSourcesMask)|\(deviceScopeRevision)"
        let cal = AppDate.gregorian

        let monthKeys = timeData.days.keys.filter { $0.hasPrefix(prefix) }
        let total = TimeLogic.totalSeconds(in: timeData.days, dayKeys: monthKeys)
        let activeDays = monthKeys.filter { (timeData.days[$0]?.totalSeconds ?? 0) > 0 }.count
        self.monthTotal = total
        self.avgSec = activeDays > 0 ? total / activeDays : 0
        self.longestSec = TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: monthKeys)

        let rawWeeks = TimeLogic.weeksOfMonth(year: year, month: month).map(TimeLogic.weekDayKeys)
        self.weekRows = rawWeeks.enumerated().map { wIdx, keys in
            let wTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: keys.filter { $0.hasPrefix(prefix) })
            var acc: UInt64 = 14695981039346656037
            let cells: [MonthDayCellData] = keys.map { key in
                let inM = key.hasPrefix(prefix)
                let isT = (key == todayKey)
                let dayNumText: String? = inM ? TimeLogic.date(fromDayKey: key).map { String(format: "%02d", cal.component(.day, from: $0)) } : nil
                let ivs = inM ? (timeData.days[key]?.intervals ?? []) : []
                fnvMix(&acc, key)
                fnvMix(&acc, inM ? 1 : 0)
                fnvMix(&acc, isT ? 1 : 0)
                fnvMix(&acc, ivs.count)
                for iv in ivs {
                    fnvMix(&acc, iv.startSec)
                    fnvMix(&acc, iv.endSec)
                    if let m = iv.model { fnvMix(&acc, m) }
                }
                return MonthDayCellData(dayKey: key, inMonth: inM, isToday: isT, dayNumberText: dayNumText, intervals: ivs)
            }
            return MonthWeekRowData(
                weekIndex: wIdx,
                dayKeys: keys,
                dayKeySet: Set(keys),
                firstDayLabel: shortMonthDay(keys.first ?? ""),
                weekTotal: wTotal,
                cells: cells,
                digest: Int(truncatingIfNeeded: acc)
            )
        }
    }

    var body: some View {
        let symbols = mondayFirstWeekdaySymbols(loc)

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeMonthTotal"), TimeLogic.formatDurationShort(monthTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(avgSec)),
                (loc("timeLongest"), TimeLogic.formatDurationShort(longestSec)),
            ])
            VStack(alignment: .leading, spacing: 6) {
                MonthTimeHoverReadout(scope: hoverScopeKey, hoverModel: hoverBox.model)
                alignedChartAxis { w in
                    ZStack(alignment: .leading) {
                        ForEach(0..<7, id: \.self) { i in
                            monoText(symbols[i].uppercased(), 7.5, color: theme.inkMuted, tracking: 0.6).position(x: (w / 7) * (CGFloat(i) + 0.5), y: 5)
                        }
                    }
                }
                VStack(spacing: 2) {
                    ForEach(weekRows, id: \.weekIndex) { row in
                        MonthTimeWeekRowView(row: row, hoverScopeKey: hoverScopeKey, year: year, month: month, hoverBox: hoverBox)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .onAppear { hoverBox.model.syncScope(hoverScopeKey) }
        .onChange(of: hoverScopeKey) { hoverBox.model.syncScope($0) }
        .onChange(of: isPanelVisible) { if !$0 { hoverBox.model.reset() } }
        .onDisappear { hoverBox.model.reset() }
    }
}

private struct MonthTimeHoverReadout: View {
    let scope: String
    @ObservedObject var hoverModel: TimeIntervalHoverModel<String>

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hovered = isStaticRender ? nil : hoverModel.hovered(for: scope)
        HStack {
            if let h = hovered {
                Rectangle().fill(theme.modelColor(h.interval.model)).frame(width: 5, height: 5)
                monoText("\(shortMonthDay(h.dayKey)) · \(TimeLogic.formatClock(h.interval.startSec))–\(TimeLogic.formatClock(h.interval.endSec))", 9, weight: .medium, color: theme.inkPrimary, tabular: true).lineLimit(1)
                monoText(TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased(), 9, color: theme.accent, tabular: true).lineLimit(1)
            }
            Spacer()
        }
        .frame(height: 12)
    }
}

private struct MonthTimeWeekRowView: View {
    let row: MonthWeekRowData
    let hoverScopeKey: String
    let year: Int
    let month: Int
    let hoverBox: TimeIntervalHoverBox<String>

    @Environment(\.agyTheme) private var theme

    var body: some View {
        let currentTheme = theme
        let artKey = TelemetryArtKey(
            "classicMonthRowCG",
            ints: [year, month, row.weekIndex, row.digest],
            theme: currentTheme.cacheKey
        )

        HStack(spacing: 6) {
            monoText(row.firstDayLabel, 8.5, color: theme.inkMuted, tabular: true).frame(width: 32, alignment: .leading)
            GeometryReader { geo in
                ZStack {
                    CachedCGTelemetryArtwork(
                        key: artKey,
                        width: geo.size.width,
                        height: geo.size.height,
                        cache: classicTimeRowArtworkCache
                    ) { ctx, sz in
                        Self.drawCGStaticMonthRow(in: ctx, size: sz, cells: row.cells, theme: currentTheme)
                    }
                    .allowsHitTesting(false)

                    MonthTimeRowInteractiveLayer(
                        row: row,
                        hoverScopeKey: hoverScopeKey,
                        rowWidth: geo.size.width,
                        hoverModel: hoverBox.model
                    )
                }
            }
            .frame(height: 25)
            monoText(TimeLogic.formatDurationShort(row.weekTotal).uppercased(), 8.5, weight: row.weekTotal > 0 ? .medium : .regular,
                     color: row.weekTotal > 0 ? theme.inkPrimary : theme.inkMuted, tabular: true)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.vertical, 1)
    }

    private static func drawCGStaticMonthRow(in ctx: CGContext, size sz: CGSize, cells: [MonthDayCellData], theme: AGYTheme) {
        let isDark = theme.isDark
        let dayW = sz.width / 7.0
        let outFill = resolveCGColor(theme.hairline.opacity(0.40), isDark: isDark)
        let todayFill = resolveCGColor(theme.accentSoft, isDark: isDark)
        let inFill = resolveCGColor(theme.surface.opacity(0.75), isDark: isDark)
        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
        let strokeIn = resolveCGColor(theme.hairline.opacity(0.55), isDark: isDark)
        let strokeOut = resolveCGColor(theme.hairline.opacity(0.25), isDark: isDark)
        let mutedCG = resolveCGColor(theme.inkMuted, isDark: isDark)

        for (i, cell) in cells.enumerated() {
            let rect = CGRect(x: dayW * CGFloat(i) + 1, y: 1, width: max(0, dayW - 2), height: sz.height - 2)
            ctx.setFillColor(!cell.inMonth ? outFill : (cell.isToday ? todayFill : inFill))
            ctx.fill(rect)

            let inset = rect.insetBy(dx: 0.5, dy: 0.5)
            if !inset.isNull && inset.width >= 0 && inset.height >= 0 {
                ctx.setStrokeColor(cell.isToday ? accentCG : (cell.inMonth ? strokeIn : strokeOut))
                ctx.setLineWidth(1)
                ctx.stroke(inset)
            }

            if let dayText = cell.dayNumberText {
                drawCGMonoText(
                    in: ctx,
                    text: dayText,
                    size: 7,
                    weight: cell.isToday ? .medium : .regular,
                    color: cell.isToday ? accentCG : mutedCG,
                    at: CGPoint(x: rect.minX + 3, y: 6.5),
                    anchor: .leading
                )
            }

            if !cell.intervals.isEmpty {
                let innerW = max(1, dayW - 4)
                let h: CGFloat = 3.5
                let barY = sz.height * 0.5 + 5.5 - h * 0.5
                for iv in cell.intervals {
                    let cw = max(2, innerW * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
                    let bx = dayW * CGFloat(i) + 2 + min(max(0, innerW * CGFloat(iv.startSec) / 86400.0), max(0, innerW - cw))
                    ctx.setFillColor(resolveCGColor(theme.modelColor(iv.model).opacity(0.92), isDark: isDark))
                    ctx.fill(CGRect(x: bx, y: barY, width: cw, height: h))
                }
            }
        }
    }
}

private struct MonthTimeRowInteractiveLayer: View {
    let row: MonthWeekRowData
    let hoverScopeKey: String
    let rowWidth: CGFloat
    @ObservedObject var hoverModel: TimeIntervalHoverModel<String>

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hovered = isStaticRender ? nil : hoverModel.hovered(for: hoverScopeKey)
        let activeMatch: (colIdx: Int, interval: ActiveInterval)? = hovered.flatMap { h in
            row.dayKeys.firstIndex(of: h.dayKey).map { ($0, h.interval) }
        }

        ZStack {
            Canvas { ctx, sz in
                guard let match = activeMatch else { return }
                let dayW = sz.width / 7.0
                let innerW = max(1, dayW - 4)
                let iv = match.interval
                let cw = max(2, innerW * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
                let bx = dayW * CGFloat(match.colIdx) + 2 + min(max(0, innerW * CGFloat(iv.startSec) / 86400.0), max(0, innerW - cw))
                let h: CGFloat = 5.0
                ctx.fillRect(CGRect(x: bx, y: sz.height * 0.5 + 5.5 - h * 0.5, width: cw, height: h), color: theme.modelColor(iv.model))
            }
            .allowsHitTesting(false)

            if !isStaticRender {
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        let dayW = rowWidth / 7.0
                        if case .active(let pt) = phase, dayW > 0, !row.cells.isEmpty {
                            let idx = min(row.cells.count - 1, max(0, Int(floor(pt.x / dayW))))
                            let cell = row.cells[idx]
                            if cell.inMonth,
                               let hit = hitTestTimeInterval(x: pt.x, innerX0: dayW * CGFloat(idx) + 2, innerW: max(1, dayW - 4), minBarW: 2, tolerance: 2.5, intervals: cell.intervals) {
                                hoverModel.setHovered(HoveredTimeInterval(dayKey: cell.dayKey, interval: hit), scope: hoverScopeKey)
                            } else {
                                hoverModel.clearIfDayMatches({ row.dayKeySet.contains($0) }, scope: hoverScopeKey)
                            }
                        } else {
                            hoverModel.clearIfDayMatches({ row.dayKeySet.contains($0) }, scope: hoverScopeKey)
                        }
                    }
            }
        }
    }
}

// MARK: - Classic Year View (Cached CGContext 53x7 Matrix Heatmap + Pure GPU CALayer Hover Outline)

/// Inert lifetime box owned via `@StateObject` (ZERO `@Published`) so 365-cell hover sweeps never re-evaluate summary,
/// static grid, or footer SwiftUI — the footer readout is a direct `CALayer.contents` badge channel.
@MainActor
private final class YearHeatmapHoverBox: ObservableObject {
    let channel = DirectHeaderBadgeChannel()
}

struct YearHeatmap: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        YearPhaseContainer(store: store) { days in
            YearHeatmapFirewall(
                days: days,
                year: store.viewingTimeYear,
                usageFilter: store.dataSources.usageFilter,
                effectiveSourcesMask: store.dataSources.effectiveUsageSourcesMask,
                deviceScopeRevision: store.deviceScopeRevision
            ).equatable()
        }
    }
}

private struct YearHeatmapFirewall: View, Equatable {
    let days: [String: Int]
    let year: Int
    let usageFilter: UsageSourceFilter
    let effectiveSourcesMask: Int
    let deviceScopeRevision: UInt64

    static func == (lhs: YearHeatmapFirewall, rhs: YearHeatmapFirewall) -> Bool {
        lhs.year == rhs.year
            && lhs.usageFilter == rhs.usageFilter
            && lhs.effectiveSourcesMask == rhs.effectiveSourcesMask
            && lhs.deviceScopeRevision == rhs.deviceScopeRevision
            && lhs.days == rhs.days
    }

    var body: some View {
        YearHeatmapPlate(
            days: days,
            year: year,
            usageFilter: usageFilter,
            effectiveSourcesMask: effectiveSourcesMask,
            deviceScopeRevision: deviceScopeRevision
        )
    }
}

private struct YearHeatmapPlate: View {
    let days: [String: Int]
    let year: Int
    let usageFilter: UsageSourceFilter
    let effectiveSourcesMask: Int
    let deviceScopeRevision: UInt64

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @StateObject private var hoverBox = YearHeatmapHoverBox()

    private let summary: TimeLogic.YearTimeSummary
    private let months: [(month: Int, col: Int)]
    private let cellKeys: [String?]
    private let cellLevels: [UInt8]
    private let artDigestLo: Int
    private let artDigestHi: Int
    private let dataDigest: Int

    private static let cellSize: CGFloat = 5.9
    private static let gapSize: CGFloat = 1.1
    private static let stepSize: CGFloat = cellSize + gapSize
    private static let axisW: CGFloat = 14
    private static let gridW: CGFloat = 53 * cellSize + 52 * gapSize
    private static let gridH: CGFloat = 7 * cellSize + 6 * gapSize

    init(
        days: [String: Int],
        year: Int,
        usageFilter: UsageSourceFilter,
        effectiveSourcesMask: Int,
        deviceScopeRevision: UInt64
    ) {
        self.days = days
        self.year = year
        self.usageFilter = usageFilter
        self.effectiveSourcesMask = effectiveSourcesMask
        self.deviceScopeRevision = deviceScopeRevision
        self.summary = TimeLogic.yearSummary(days: days, year: year)
        self.months = TimeLogic.monthLabelColumns(year: year)

        var keys = [String?](repeating: nil, count: 53 * 7)
        var levels = [UInt8](repeating: 255, count: 53 * 7)
        var acc: UInt64 = 14695981039346656037
        var dataAcc: UInt64 = 14695981039346656037
        fnvMix(&acc, year)
        fnvMix(&dataAcc, year)

        if let startMonday = TimeLogic.yearGridStartMonday(year: year) {
            let yearPrefix = String(format: "%04d-", year)
            for row in 0..<7 {
                for col in 0..<53 {
                    let idx = row * 53 + col
                    if let key = TimeLogic.dayKey(col: col, row: row, startMonday: startMonday), key.hasPrefix(yearPrefix) {
                        keys[idx] = key
                        let secs = days[key] ?? 0
                        let lvl = UInt8(min(4, max(0, TimeLogic.heatLevel(secs))))
                        levels[idx] = lvl
                        fnvMix(&acc, Int(lvl))
                        fnvMix(&dataAcc, secs)
                    } else {
                        fnvMix(&acc, 255)
                    }
                }
            }
        }
        self.cellKeys = keys
        self.cellLevels = levels
        self.artDigestLo = Int(truncatingIfNeeded: acc & 0xFFFF_FFFF)
        self.artDigestHi = Int(truncatingIfNeeded: (acc >> 32) & 0xFFFF_FFFF)
        self.dataDigest = Int(truncatingIfNeeded: dataAcc)
    }

    var body: some View {
        let currentTheme = theme
        let artKey = TelemetryArtKey("yearHeatmapCG", ints: [year, artDigestLo, artDigestHi], theme: currentTheme.cacheKey)
        let levels = cellLevels

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeYearTotal"), TimeLogic.formatDurationShort(summary.totalSeconds)),
                (loc("timeActiveDays"), String(format: loc("daysUnitFmt"), summary.activeDays)),
                (loc("timeStreak"), String(format: loc("daysUnitFmt"), summary.longestStreakDays)),
            ])
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Color.clear.frame(width: Self.axisW, height: 1)
                    ZStack(alignment: .leading) {
                        ForEach(months, id: \.month) { monoText(shortMonthNames[$0.month - 1], 7.5, weight: .medium, color: theme.inkMuted).offset(x: CGFloat($0.col) * Self.stepSize) }
                    }
                    .frame(width: Self.gridW, height: 10, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 4) {
                    VStack(spacing: Self.gapSize) {
                        ForEach(0..<7, id: \.self) { r in
                            monoText(r == 0 ? "M" : (r == 2 ? "W" : (r == 4 ? "F" : "")), 7.5, weight: .medium, color: theme.inkMuted)
                                .frame(width: Self.axisW, height: Self.cellSize, alignment: .trailing)
                        }
                    }
                    ZStack {
                        CachedCGTelemetryArtwork(key: artKey, width: Self.gridW, height: Self.gridH) { ctx, _ in
                            Self.drawCGHeatmapMatrix(in: ctx, cellLevels: levels, theme: currentTheme)
                        }
                        .allowsHitTesting(false)

                        if !isStaticRender {
                            YearHeatmapCAOverlayView(
                                days: days,
                                year: year,
                                usageFilterRaw: usageFilter.rawValue,
                                effectiveSourcesMask: effectiveSourcesMask,
                                deviceScopeRevision: deviceScopeRevision,
                                dataDigest: dataDigest,
                                cellKeys: cellKeys,
                                cellSize: Self.cellSize,
                                stepSize: Self.stepSize,
                                channel: hoverBox.channel
                            )
                        }
                    }
                    .frame(width: Self.gridW, height: Self.gridH)
                }
                HStack(spacing: 4) {
                    // Static render: hover never active, so the footer readout stays empty while preserving right-aligned legend.
                    DirectHeaderBadgeView(channel: hoverBox.channel, restingBadge: nil, height: 12, alignment: .leading) {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                    HStack(spacing: 2.5) {
                        monoText(loc("timeLess").uppercased(), 7.5, color: theme.inkMuted)
                        ForEach(0..<5, id: \.self) { Rectangle().fill(theme.heatmapColor(level: $0)).frame(width: Self.cellSize, height: Self.cellSize) }
                        monoText(loc("timeMore").uppercased(), 7.5, color: theme.inkMuted)
                    }
                    .fixedSize()
                }
                .frame(height: 12)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
    }

    private static func drawCGHeatmapMatrix(in ctx: CGContext, cellLevels: [UInt8], theme: AGYTheme) {
        let isDark = theme.isDark
        var batches = Array(repeating: [CGRect](), count: 5)
        for row in 0..<7 {
            let y = CGFloat(row) * stepSize
            let rowBase = row * 53
            for col in 0..<53 {
                let lvl = Int(cellLevels[rowBase + col])
                guard lvl < 5 else { continue }
                batches[lvl].append(CGRect(x: CGFloat(col) * stepSize, y: y, width: cellSize, height: cellSize))
            }
        }
        for lvl in 0..<5 where !batches[lvl].isEmpty {
            ctx.setFillColor(resolveCGColor(theme.heatmapColor(level: lvl), isDark: isDark))
            ctx.fill(batches[lvl])
        }
    }
}

private struct YearHeatmapCAToken: Hashable {
    let year: Int
    let usageFilterRaw: String
    let effectiveSourcesMask: Int
    let deviceScopeRevision: UInt64
    let dataDigest: Int
    let theme: AGYTheme.CacheKey
    let language: String
}

/// Pure AppKit `NSTrackingArea` + single GPU `CALayer` 1pt outline box moved to `(col * step, row * step)`.
/// ZERO `@Published` updates, ZERO SwiftUI `Canvas` redraws, ZERO footer SwiftUI invalidation during 365-cell sweeps.
private struct YearHeatmapCAOverlayView: NSViewRepresentable {
    let days: [String: Int]
    let year: Int
    let usageFilterRaw: String
    let effectiveSourcesMask: Int
    let deviceScopeRevision: UInt64
    let dataDigest: Int
    let cellKeys: [String?]
    let cellSize: CGFloat
    let stepSize: CGFloat
    let channel: DirectHeaderBadgeChannel

    @Environment(\.agyTheme) private var theme
    @Environment(\.localizer) private var loc
    @Environment(\.telemetryPanelVisible) private var isPanelVisible

    func makeNSView(context: Context) -> YearHeatmapCAOverlayNSView { YearHeatmapCAOverlayNSView(frame: .zero) }

    func updateNSView(_ nsView: YearHeatmapCAOverlayNSView, context: Context) {
        let isDark = theme.isDark
        let ink = resolveCGColor(theme.inkPrimary, isDark: isDark)
        let lang = loc.language.rawValue
        let days = self.days
        nsView.configure(
            token: YearHeatmapCAToken(
                year: year,
                usageFilterRaw: usageFilterRaw,
                effectiveSourcesMask: effectiveSourcesMask,
                deviceScopeRevision: deviceScopeRevision,
                dataDigest: dataDigest,
                theme: theme.cacheKey,
                language: lang
            ),
            cellKeys: cellKeys,
            cellSize: cellSize,
            stepSize: stepSize,
            outlineColor: ink,
            channel: channel,
            makeBadge: { key in
                let text = "+ \(TimeDateFormatters.displayDate(key, languageCode: lang)) · \(TimeLogic.formatDurationShort(days[key] ?? 0).uppercased())"
                return rasterizeCGMonoLineBadge(runs: [CGBadgeTextRun(text, size: 9, weight: .semibold, color: ink)], height: 12)
            }
        )
        nsView.setInteractionEnabled(isPanelVisible)
    }

    static func dismantleNSView(_ nsView: YearHeatmapCAOverlayNSView, coordinator: ()) { nsView.handleHoverExit() }
}

private final class YearHeatmapCAOverlayNSView: ChartTrackingOverlayNSView {
    private static let maxBadgeCacheEntries = 96

    private let outlineLayer = makeNoActionLayer()
    private var token: YearHeatmapCAToken?
    private var cellKeys: [String?] = []
    private var cellSize: CGFloat = 5.9
    private var stepSize: CGFloat = 7
    private weak var channel: DirectHeaderBadgeChannel?
    private var makeBadge: ((String) -> CGRasterizedBadge?)?
    private var badgeCache: [String: CGRasterizedBadge] = [:]
    private var hoverCol = -1
    private var hoverRow = -1

    override func installLayers(into root: CALayer) {
        enableHitTesting = false
        outlineLayer.borderWidth = 1
        outlineLayer.isHidden = true
        root.addSublayer(outlineLayer)
    }

    func configure(
        token: YearHeatmapCAToken,
        cellKeys: [String?],
        cellSize: CGFloat,
        stepSize: CGFloat,
        outlineColor: CGColor,
        channel: DirectHeaderBadgeChannel,
        makeBadge: @escaping (String) -> CGRasterizedBadge?
    ) {
        self.makeBadge = makeBadge
        if self.channel !== channel {
            self.channel?.setHoverBadge(nil)
            self.channel = channel
        }
        guard token != self.token || cellSize != self.cellSize || stepSize != self.stepSize else { return }
        handleHoverExit()
        self.token = token
        self.cellKeys = cellKeys
        self.cellSize = cellSize
        self.stepSize = stepSize
        badgeCache.removeAll(keepingCapacity: true)
        caWithoutActions { outlineLayer.borderColor = outlineColor }
    }

    override func handlePointerMove(event: NSEvent, localPoint p: CGPoint) {
        guard stepSize > 0 else { return }
        let col = Int(floor(p.x / stepSize)), row = Int(floor(p.y / stepSize))
        // Hot path: same-cell sub-pixel moves return immediately.
        if col == hoverCol && row == hoverRow { return }
        guard (0..<53).contains(col), (0..<7).contains(row), cellKeys.indices.contains(row * 53 + col), let key = cellKeys[row * 53 + col] else {
            handleHoverExit()
            return
        }
        hoverCol = col
        hoverRow = row
        caWithoutActions {
            // CALayer borders are drawn inside bounds: a 1pt border on the cell rect == the old inset-0.5 1pt stroke.
            outlineLayer.frame = CGRect(x: CGFloat(col) * stepSize, y: CGFloat(row) * stepSize, width: cellSize, height: cellSize)
            outlineLayer.isHidden = false
        }
        channel?.setHoverBadge(badge(for: key))
    }

    override func handleHoverExit() {
        super.handleHoverExit()
        guard hoverCol >= 0 else { return }
        hoverCol = -1
        hoverRow = -1
        caWithoutActions { outlineLayer.isHidden = true }
        channel?.setHoverBadge(nil)
    }

    private func badge(for key: String) -> CGRasterizedBadge? {
        if let hit = badgeCache[key] { return hit }
        guard let built = makeBadge?(key) else { return nil }
        if badgeCache.count >= Self.maxBadgeCacheEntries { badgeCache.removeAll(keepingCapacity: true) }
        badgeCache[key] = built
        return built
    }
}
