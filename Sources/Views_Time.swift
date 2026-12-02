import SwiftUI
import AppKit

// Time tab + oscilloscope Week / Month / Year single-plane precision charts.

private struct TimeStripHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

struct TimeTabView: View {
    @ObservedObject var store: UsageStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @State private var rangeTransition: TabTransitionState<TimeRange>
    @State private var stripHeight: CGFloat = 25

    init(store: UsageStore) {
        self.store = store
        _rangeTransition = State(initialValue: TabTransitionState(initial: store.timeRange))
    }

    var body: some View {
        let activeRange = rangeTransition.activeId
        let activeKey = PanelHeightKey.make(store: store, tabOverride: .time, timeRangeOverride: activeRange)
        let anim: Animation? = isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : (theme.isNotch ? TelemetryMotion.tabContent : TelemetryMotion.popoverTabContent))

        VStack(spacing: 0) {
            TelemetrySegmentedStrip(items: TimeRange.allCases, selection: $store.timeRange, label: { $0.label(loc) })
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
        let timeData = store.isCurrentMonth ? store.effectiveCurrentMonthPhase.value?.time : store.effectiveHistoricalMonthPhase.value?.time
        switch range {
        case .week:
            if let data = timeData {
                if store.visualMode == .instrument { PolarChronometerWeekChart(store: store, timeData: data) } else { WeekTimeChart(store: store, timeData: data) }
            } else { timeStateView }
        case .month:
            if let data = timeData {
                if store.visualMode == .instrument { MonthElevationInstrumentChart(timeData: data, year: store.viewingYear, month: store.viewingMonth) }
                else { MonthTimeChart(timeData: data, year: store.viewingYear, month: store.viewingMonth) }
            } else { timeStateView }
        case .year:
            if store.visualMode == .instrument { TopographicYearContourChart(store: store) } else { YearHeatmap(store: store) }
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
        .onAppear { if case .idle = store.effectiveYearPhase { store.loadYearTime(store.viewingTimeYear) } }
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

// MARK: - Classic Week & Month Oscilloscope Charts

struct WeekTimeChart: View {
    @ObservedObject var store: UsageStore
    let timeData: TimeData
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @State private var inspection = ChartInspectionState<[String], HoveredTimeInterval>(scope: [])

    private let gridHours = [0, 6, 12, 18, 24]
    private var monthPrefix: String { String(format: "%04d-%02d-", store.viewingYear, store.viewingMonth) }
    private var dayKeys: [String] { store.resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? [] }
    private var hovered: HoveredTimeInterval? { inspection.scope == dayKeys ? inspection.target : nil }

    var body: some View {
        let weeks = TimeLogic.weeksOfMonth(year: store.viewingYear, month: store.viewingMonth)
        let idx = store.resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) }
        let todayKey = AppDate.dayKey(Date()), rendered = TimeLogic.renderedDayKeys(dayKeys, monthPrefix: monthPrefix, days: timeData.days)
        let weekTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: rendered), symbols = mondayFirstWeekdaySymbols(loc)
        let c = AppDate.gregorian.dateComponents([.hour, .minute], from: Date())
        let nowFrac = CGFloat(min(max((c.hour ?? 0) * 3600 + (c.minute ?? 0) * 60, 0), 86400)) / 86400.0

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeWeekTotal"), TimeLogic.formatDurationShort(weekTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(weekTotal / TimeLogic.avgDivisor(dayKeys: dayKeys, todayKey: todayKey, renderedCount: rendered.count))),
                (loc("timeLongest"), TimeLogic.formatDurationShort(TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: rendered))),
            ])
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    TelemetryStepper(label: "\(shortMonthDay(dayKeys.first ?? "")) – \(shortMonthDay(dayKeys.last ?? ""))",
                                     canDecrement: (idx ?? 0) > 0, canIncrement: idx.map { $0 < weeks.count - 1 } ?? false,
                                     onDecrement: { store.navigateTimeWeek(offset: -1) }, onIncrement: { store.navigateTimeWeek(offset: 1) })
                    Spacer()
                    HStack(spacing: 5) {
                        if let h = hovered {
                            Rectangle().fill(theme.modelColor(h.interval.model)).frame(width: 5, height: 5)
                            monoText(shortMonthDay(h.dayKey), 9.5, color: theme.inkSecondary)
                            monoText("\(TimeLogic.formatClock(h.interval.startSec))–\(TimeLogic.formatClock(h.interval.endSec))", 9.5, weight: .bold, color: theme.inkPrimary)
                            monoText(TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased(), 9.5, color: theme.accent)
                        }
                    }
                    .frame(height: 14)
                }
                VStack(spacing: 2) {
                    ForEach(Array(dayKeys.enumerated()), id: \.element) { weekRow(index: $0.offset, dayKey: $0.element, todayKey: todayKey, nowFrac: nowFrac, symbols: symbols) }
                }
                .background(DotGraticuleBackground(spacing: 12))
                alignedChartAxis { w in
                    ZStack(alignment: .leading) {
                        ForEach(gridHours, id: \.self) { h in
                            monoText(String(format: "%02d", h), 8, color: theme.inkMuted).position(x: min(max(w * CGFloat(h) / 24.0, 6), w - 8), y: 5)
                        }
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .syncInspection($inspection, scope: dayKeys, panelVisible: isPanelVisible)
    }

    private func weekRow(index: Int, dayKey: String, todayKey: String, nowFrac: CGFloat, symbols: [String]) -> some View {
        let inMonth = dayKey.hasPrefix(monthPrefix), day = timeData.days[dayKey]
        let total = day?.totalSeconds ?? 0, isToday = (dayKey == todayKey), intervals = day?.intervals ?? []

        return HStack(spacing: 6) {
            monoText((symbols.indices.contains(index) ? symbols[index] : "").uppercased(), 8.5,
                     weight: isToday ? .bold : .medium, color: isToday ? theme.accent : theme.inkSecondary).frame(width: 32, alignment: .leading)
            GeometryReader { geo in
                Canvas { ctx, sz in
                    if !inMonth { ctx.fillRect(CGRect(x: 1, y: 1, width: max(0, sz.width - 2), height: sz.height - 2), color: theme.hairline.opacity(0.4)) }
                    var grid = Path()
                    for h in gridHours {
                        let gx = min(sz.width - 1, sz.width * CGFloat(h) / 24.0)
                        grid.addSegment(CGPoint(x: gx, y: 0), CGPoint(x: gx, y: sz.height))
                    }
                    grid.addSegment(CGPoint(x: 0, y: sz.height * 0.5), CGPoint(x: sz.width, y: sz.height * 0.5))
                    ctx.stroke(grid, with: .color(theme.hairline), lineWidth: 1)
                    if isToday { ctx.fillRect(CGRect(x: min(sz.width - 1.2, sz.width * nowFrac), y: 0, width: 1.2, height: sz.height), color: theme.accent) }
                    let midY = sz.height * 0.5
                    for iv in intervals {
                        let bw = max(3, sz.width * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
                        let x = min(max(0, sz.width * CGFloat(iv.startSec) / 86400.0), max(0, sz.width - bw))
                        let col = theme.modelColor(iv.model), isH = (hovered == HoveredTimeInterval(dayKey: dayKey, interval: iv))
                        let capH: CGFloat = isH ? 10 : 8, barH: CGFloat = isH ? 5.5 : 4
                        ctx.fillRect(CGRect(x: x, y: midY - capH * 0.5, width: 1, height: capH), color: col)
                        ctx.fillRect(CGRect(x: x + 1, y: midY - barH * 0.5, width: max(1, bw - 2), height: barH), color: col.opacity(isH ? 1.0 : 0.92))
                        ctx.fillRect(CGRect(x: x + bw - 1, y: midY - capH * 0.5, width: 1, height: capH), color: col)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    if case .active(let pt) = phase {
                        inspection.syncScope(dayKeys)
                        if let hit = hitTestTimeInterval(x: pt.x, innerX0: 0, innerW: geo.size.width, minBarW: 3, tolerance: 3, intervals: intervals) {
                            inspection.setTarget(HoveredTimeInterval(dayKey: dayKey, interval: hit))
                        } else if hovered?.dayKey == dayKey { inspection.reset() }
                    } else if hovered?.dayKey == dayKey { inspection.reset() }
                }
            }
            .frame(height: 21)
            monoText(inMonth || day != nil ? TimeLogic.formatDurationShort(total).uppercased() : "", 9,
                     weight: total > 0 ? .semibold : .regular, color: total > 0 ? theme.inkPrimary : theme.inkMuted).frame(width: 44, alignment: .trailing)
        }
        .padding(.vertical, 1).background(isToday ? theme.accentSoft : Color.clear)
    }
}

struct MonthTimeChart: View {
    let timeData: TimeData, year: Int, month: Int
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @State private var inspection = ChartInspectionState<String, HoveredTimeInterval>(scope: "")

    private var monthPrefix: String { String(format: "%04d-%02d-", year, month) }
    private var hovered: HoveredTimeInterval? { inspection.scope == monthPrefix ? inspection.target : nil }

    var body: some View {
        let weeks = TimeLogic.weeksOfMonth(year: year, month: month).map(TimeLogic.weekDayKeys)
        let monthKeys = timeData.days.keys.filter { $0.hasPrefix(monthPrefix) }, monthTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: monthKeys)
        let activeDays = monthKeys.filter { (timeData.days[$0]?.totalSeconds ?? 0) > 0 }.count
        let symbols = mondayFirstWeekdaySymbols(loc), todayKey = AppDate.dayKey(Date())

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeMonthTotal"), TimeLogic.formatDurationShort(monthTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(activeDays > 0 ? monthTotal / activeDays : 0)),
                (loc("timeLongest"), TimeLogic.formatDurationShort(TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: monthKeys))),
            ])
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let h = hovered {
                        Rectangle().fill(theme.modelColor(h.interval.model)).frame(width: 5, height: 5)
                        monoText("\(shortMonthDay(h.dayKey)) · \(TimeLogic.formatClock(h.interval.startSec))–\(TimeLogic.formatClock(h.interval.endSec))", 9, weight: .medium, color: theme.inkPrimary)
                        monoText(TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased(), 9, color: theme.accent)
                    }
                    Spacer()
                }
                .frame(height: 12)
                alignedChartAxis { w in
                    ZStack(alignment: .leading) {
                        ForEach(0..<7, id: \.self) { i in monoText(symbols[i].uppercased(), 7.5, color: theme.inkMuted, tracking: 0.6).position(x: (w / 7) * (CGFloat(i) + 0.5), y: 5) }
                    }
                }
                VStack(spacing: 2) {
                    ForEach(Array(weeks.enumerated()), id: \.offset) { weekRow(dayKeys: $0.element, todayKey: todayKey) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .syncInspection($inspection, scope: monthPrefix, panelVisible: isPanelVisible)
    }

    private func weekRow(dayKeys: [String], todayKey: String) -> some View {
        let total = TimeLogic.totalSeconds(in: timeData.days, dayKeys: dayKeys.filter { $0.hasPrefix(monthPrefix) })
        return HStack(spacing: 6) {
            monoText(shortMonthDay(dayKeys.first ?? ""), 8.5, color: theme.inkMuted, tabular: true).frame(width: 32, alignment: .leading)
            GeometryReader { geo in
                let dayW = geo.size.width / 7
                Canvas { ctx, sz in
                    for (i, key) in dayKeys.enumerated() {
                        let inM = key.hasPrefix(monthPrefix), isT = (key == todayKey)
                        let rect = CGRect(x: dayW * CGFloat(i) + 1, y: 1, width: max(0, dayW - 2), height: sz.height - 2)
                        ctx.fillRect(rect, color: !inM ? theme.hairline.opacity(0.40) : (isT ? theme.accentSoft : theme.surface.opacity(0.75)))
                        ctx.strokeRect(rect.insetBy(dx: 0.5, dy: 0.5), color: isT ? theme.accent : theme.hairline.opacity(inM ? 0.55 : 0.25))
                        if inM, let date = TimeLogic.date(fromDayKey: key) {
                            ctx.drawMono(String(format: "%02d", AppDate.gregorian.component(.day, from: date)), size: 7, weight: isT ? .medium : .regular,
                                         color: isT ? theme.accent : theme.inkMuted, at: CGPoint(x: rect.minX + 3, y: 6.5), anchor: .leading)
                        }
                        if inM, let day = timeData.days[key] {
                            let innerW = max(1, dayW - 4)
                            for iv in day.intervals {
                                let cw = max(2, innerW * CGFloat(max(iv.durationSeconds, 120)) / 86400.0)
                                let bx = dayW * CGFloat(i) + 2 + min(max(0, innerW * CGFloat(iv.startSec) / 86400.0), max(0, innerW - cw))
                                let isH = (hovered == HoveredTimeInterval(dayKey: key, interval: iv)), h: CGFloat = isH ? 5 : 3.5
                                ctx.fillRect(CGRect(x: bx, y: sz.height * 0.5 + 5.5 - h * 0.5, width: cw, height: h), color: theme.modelColor(iv.model).opacity(isH ? 1.0 : 0.92))
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    if case .active(let pt) = phase, dayW > 0 {
                        inspection.syncScope(monthPrefix)
                        let idx = min(dayKeys.count - 1, max(0, Int(floor(pt.x / dayW)))), key = dayKeys[idx]
                        if key.hasPrefix(monthPrefix), let day = timeData.days[key],
                           let hit = hitTestTimeInterval(x: pt.x, innerX0: dayW * CGFloat(idx) + 2, innerW: max(1, dayW - 4), minBarW: 2, tolerance: 2.5, intervals: day.intervals) {
                            inspection.setTarget(HoveredTimeInterval(dayKey: key, interval: hit))
                        } else if let h = hovered, dayKeys.contains(h.dayKey) { inspection.reset() }
                    } else if let h = hovered, dayKeys.contains(h.dayKey) { inspection.reset() }
                }
            }
            .frame(height: 25)
            monoText(TimeLogic.formatDurationShort(total).uppercased(), 8.5, weight: total > 0 ? .medium : .regular,
                     color: total > 0 ? theme.inkPrimary : theme.inkMuted, tabular: true).frame(width: 44, alignment: .trailing)
        }
        .padding(.vertical, 1)
    }
}

// MARK: - Classic Year View (Single-Canvas 53x7 Matrix Heatmap)

struct YearHeatmap: View {
    @ObservedObject var store: UsageStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @State private var inspection = ChartInspectionState<Int, String>(scope: 0)
    private var hoveredKey: String? { inspection.scope == store.viewingTimeYear ? inspection.target : nil }

    var body: some View {
        YearPhaseContainer(store: store) { days in
            let year = store.viewingTimeYear, summary = TimeLogic.yearSummary(days: days, year: year), months = TimeLogic.monthLabelColumns(year: year)
            let cell: CGFloat = 5.9, gap: CGFloat = 1.1, step = cell + gap, axisW: CGFloat = 14, gridW = 53 * cell + 52 * gap, gridH = 7 * cell + 6 * gap
            let startMonday = TimeLogic.yearGridStartMonday(year: year), yearPrefix = String(format: "%04d-", year)

            TimeKpiStrip(items: [
                (loc("timeYearTotal"), TimeLogic.formatDurationShort(summary.totalSeconds)),
                (loc("timeActiveDays"), String(format: loc("daysUnitFmt"), summary.activeDays)),
                (loc("timeStreak"), String(format: loc("daysUnitFmt"), summary.longestStreakDays)),
            ])
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Color.clear.frame(width: axisW, height: 1)
                    ZStack(alignment: .leading) {
                        ForEach(months, id: \.month) { monoText(shortMonthNames[$0.month - 1], 7.5, weight: .medium, color: theme.inkMuted).offset(x: CGFloat($0.col) * step) }
                    }
                    .frame(width: gridW, height: 10, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 4) {
                    VStack(spacing: gap) {
                        ForEach(0..<7, id: \.self) { r in
                            monoText(r == 0 ? "M" : (r == 2 ? "W" : (r == 4 ? "F" : "")), 7.5, weight: .medium, color: theme.inkMuted).frame(width: axisW, height: cell, alignment: .trailing)
                        }
                    }
                    Canvas { ctx, _ in
                        guard let startMonday else { return }
                        var byLevel = Array(repeating: Path(), count: 5), hoverRect: CGRect?
                        for row in 0..<7 {
                            for col in 0..<53 {
                                guard let key = TimeLogic.dayKey(col: col, row: row, startMonday: startMonday), key.hasPrefix(yearPrefix) else { continue }
                                let rect = CGRect(x: CGFloat(col) * step, y: CGFloat(row) * step, width: cell, height: cell)
                                byLevel[min(4, max(0, TimeLogic.heatLevel(days[key] ?? 0)))].addRect(rect)
                                if key == hoveredKey { hoverRect = rect }
                            }
                        }
                        for lvl in 0..<5 { ctx.fillIfNonEmpty(byLevel[lvl], color: theme.heatmapColor(level: lvl)) }
                        if let hr = hoverRect { ctx.strokeRect(hr.insetBy(dx: 0.5, dy: 0.5), color: theme.inkPrimary) }
                    }
                    .frame(width: gridW, height: gridH).contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        if case .active(let pt) = phase, let startMonday,
                           let col = (0..<53).contains(Int(floor(pt.x / step))) ? Int(floor(pt.x / step)) : nil,
                           let row = (0..<7).contains(Int(floor(pt.y / step))) ? Int(floor(pt.y / step)) : nil,
                           let key = TimeLogic.dayKey(col: col, row: row, startMonday: startMonday), key.hasPrefix(yearPrefix) {
                            inspection.syncScope(year)
                            if inspection.target != key { inspection.setTarget(key) }
                        } else if hoveredKey != nil { inspection.reset() }
                    }
                }
                HStack {
                    if let key = hoveredKey {
                        monoText("+ \(TimeDateFormatters.displayDate(key, languageCode: loc.language.rawValue)) · \(TimeLogic.formatDurationShort(days[key] ?? 0).uppercased())",
                                 9, weight: .semibold, color: theme.inkPrimary)
                    }
                    Spacer()
                    HStack(spacing: 2.5) {
                        monoText(loc("timeLess").uppercased(), 7.5, color: theme.inkMuted)
                        ForEach(0..<5, id: \.self) { Rectangle().fill(theme.heatmapColor(level: $0)).frame(width: cell, height: cell) }
                        monoText(loc("timeMore").uppercased(), 7.5, color: theme.inkMuted)
                    }
                }
                .frame(height: 12)
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
        }
        .syncInspection($inspection, scope: store.viewingTimeYear, panelVisible: isPanelVisible)
    }
}
