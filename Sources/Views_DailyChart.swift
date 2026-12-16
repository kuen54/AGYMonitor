import SwiftUI
import AppKit
import QuartzCore

// MARK: - Classic Daily Telemetry Bar Chart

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
    var sourceScopeKey: String = ""
    var modelSourcesById: [String: Set<AgentSource>] = [:]
    var dailyModelSources: [String: [String: Set<AgentSource>]] = [:]
    var onSelectDay: ((Int, DailyUsage?) -> Void)? = nil
    var focusObservable: ModelFocusObservable? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @StateObject private var hoverBox = DailyChartHoverBox()

    private static let chartHeight: CGFloat = 86

    private let isCost: Bool
    private let inspectionScope: String, cursorToken: String, titleSuffix: String
    private let daysInMonth: Int, dayLookup: [Int: DailyUsage]
    private let normalizedModelSources: [String: Set<AgentSource>]
    private let normalizedDailyModelSources: [String: [String: Set<AgentSource>]]
    private let maxValue: Double, avgValue: Double
    private let todayDay: Int?, labelDays: [Int]
    private let dailyDigest: UInt64, dayPeakNormY: [Double?]
    private let avgText: String, maxText: String

    init(
        data: [DailyUsage], mode: DisplayTab, year: Int, month: Int,
        focusedModelId: String? = nil, selectedDay: Int? = nil,
        sourceScopeKey: String = "",
        modelSourcesById: [String: Set<AgentSource>] = [:],
        dailyModelSources: [String: [String: Set<AgentSource>]] = [:],
        onSelectDay: ((Int, DailyUsage?) -> Void)? = nil,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.data = data; self.mode = mode; self.year = year; self.month = month
        self.focusedModelId = focusedModelId; self.selectedDay = selectedDay
        self.sourceScopeKey = sourceScopeKey; self.modelSourcesById = modelSourcesById
        self.dailyModelSources = dailyModelSources
        self.onSelectDay = onSelectDay; self.focusObservable = focusObservable

        var normSources: [String: Set<AgentSource>] = [:]
        normSources.reserveCapacity(modelSourcesById.count)
        for (k, v) in modelSourcesById { normSources[k.lowercased(), default: []].formUnion(v) }
        self.normalizedModelSources = normSources

        var normDaily: [String: [String: Set<AgentSource>]] = [:]
        normDaily.reserveCapacity(dailyModelSources.count)
        for (dayKey, dayMap) in dailyModelSources {
            var inner: [String: Set<AgentSource>] = [:]
            inner.reserveCapacity(dayMap.count)
            for (mid, srcs) in dayMap { inner[mid.lowercased(), default: []].formUnion(srcs) }
            normDaily[dayKey] = inner
        }
        self.normalizedDailyModelSources = normDaily

        let costMode = (mode == .cost)
        self.isCost = costMode
        self.inspectionScope = "\(year)-\(month)-\(mode.rawValue)-\(sourceScopeKey)"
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

        // Collision-free digest using canonical finite Double.bitPattern + per-day source masks (P1-06 / P1-07).
        var digest: UInt64 = 14695981039346656037
        fnvMix(&digest, AGYTheme.bucketStyleRevision)
        fnvMix(&digest, costMode ? 1 : 0)
        fnvMix(&digest, totalDays)
        fnvMix(&digest, sourceScopeKey)
        fnvMix(&digest, InstrumentMath.canonicalPositiveDoubleBits(computedMax))
        fnvMix(&digest, InstrumentMath.canonicalPositiveDoubleBits(computedAvg))

        let refH = Double(Self.chartHeight)
        var peakNorms = [Double?](repeating: nil, count: totalDays)
        for day in 1...totalDays {
            fnvMix(&digest, day)
            guard let u = lookup[day] else { continue }
            let total = costMode ? u.cost : Double(u.totalTokens)
            fnvMix(&digest, InstrumentMath.canonicalPositiveDoubleBits(total))
            fnvMix(&digest, u.models.count)
            for m in u.models {
                let daySources = Self.resolveSources(dayKey: u.dateString, modelId: m.id, daily: normDaily, fallback: normSources)
                fnvMix(&digest, m.id)
                fnvMix(&digest, AGYTheme.sourceMask(daySources))
                fnvMix(&digest, InstrumentMath.canonicalPositiveDoubleBits(costMode ? m.cost : Double(m.totalTokens)))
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

    fileprivate static func resolveSources(
        dayKey: String,
        modelId: String,
        daily: [String: [String: Set<AgentSource>]],
        fallback: [String: Set<AgentSource>]
    ) -> Set<AgentSource> {
        let lower = modelId.lowercased()
        if let dayMap = daily[dayKey], let set = dayMap[lower], !set.isEmpty {
            return set
        }
        return fallback[lower] ?? []
    }

    static func == (lhs: DailyChart, rhs: DailyChart) -> Bool {
        lhs.mode == rhs.mode
            && lhs.year == rhs.year
            && lhs.month == rhs.month
            && lhs.todayDay == rhs.todayDay
            && lhs.selectedDay == rhs.selectedDay
            && lhs.sourceScopeKey == rhs.sourceScopeKey
            && lhs.normalizedModelSources == rhs.normalizedModelSources
            && lhs.normalizedDailyModelSources == rhs.normalizedDailyModelSources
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

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                monoText("\(loc("dailyTelemetry")) // \(titleSuffix)", 9, weight: .semibold, color: theme.inkSecondary, tracking: 0.5)
                    .lineLimit(1)
                Spacer()
                headerTrailing(pinned: pinnedHeader, avg: avgHeader, max: maxHeader)
            }
            .frame(height: 12)
            .help(onSelectDay != nil ? loc("drillDownClickHint") : "")

            GeometryReader { geo in
                ZStack {
                    DailyChartBarsArtwork(
                        isCost: isCost, daysInMonth: daysInMonth, dayLookup: dayLookup,
                        modelSourcesById: normalizedModelSources,
                        dailyModelSources: normalizedDailyModelSources,
                        maxValue: maxValue, avgValue: avgValue, dailyDigest: dailyDigest,
                        width: geo.size.width, height: geo.size.height,
                        staticFocusedModelId: focusedModelId,
                        usesObservable: focusObservable != nil,
                        focusObservable: focusObservable ?? .inert
                    )

                    if isStaticRender {
                        if let img = DailyOverlayLayout.staticOverlayImage(
                            size: geo.size, daysInMonth: daysInMonth,
                            dayPeakNormY: dayPeakNormY, selectedDay: selectedDay, theme: theme
                        ) {
                            Image(nsImage: img).resizable().frame(width: geo.size.width, height: geo.size.height).allowsHitTesting(false)
                        }
                    } else {
                        DailyChartCAOverlayView(
                            inputs: DailyOverlayInputs(
                                isCost: isCost, month: month, daysInMonth: daysInMonth,
                                dayLookup: dayLookup, modelSourcesById: normalizedModelSources,
                                dailyModelSources: normalizedDailyModelSources,
                                dayPeakNormY: dayPeakNormY, dailyDigest: dailyDigest,
                                selectedDay: selectedDay, inspectionScope: inspectionScope, cursorToken: cursorToken,
                                noDataText: loc("noData").uppercased(),
                                pinnedHeader: pinnedHeader, avgHeader: avgHeader, maxHeader: maxHeader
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

    @ViewBuilder
    private func headerTrailing(pinned: String?, avg: String, max maxStr: String) -> some View {
        let fallback = Group {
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

        if isStaticRender {
            fallback
        } else {
            let _ = hoverBox.headerMemo.resolve(pinned: pinned, avg: avg, max: maxStr, theme: theme)
            DirectHeaderBadgeView(channel: hoverBox.headerChannel, restingBadge: hoverBox.headerMemo.restingBadge, height: 12) { fallback }
                .frame(width: hoverBox.headerMemo.slotWidth, height: 12, alignment: .trailing)
        }
    }

    fileprivate static func drawStaticBars(
        in ctx: CGContext, size: CGSize, isCost: Bool, daysInMonth: Int,
        dayLookup: [Int: DailyUsage], modelSourcesById: [String: Set<AgentSource>],
        dailyModelSources: [String: [String: Set<AgentSource>]],
        maxValue: Double, avgValue: Double,
        focusedTarget: ModelFocusTarget?, theme: AGYTheme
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
        var capRects: [CGRect] = [], emptyRects: [CGRect] = []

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
                    let isMatched = focusedTarget.map { ModelFocusMatcher.matches(m, target: $0) } ?? false
                    let sources = Self.resolveSources(dayKey: usage.dateString, modelId: m.id, daily: dailyModelSources, fallback: modelSourcesById)
                    let col = theme.bucketColor(id: m.id, sources: sources, focused: isMatched, anyFocused: focusedTarget != nil)
                    drawCGStrataRect(in: ctx, rect: CGRect(x: x, y: segY, width: barW, height: segH), color: col, pattern: theme.bucketPattern(id: m.id, sources: sources), isDark: isDark)
                    cursorY = segY - 0.5
                }
                capRects.append(CGRect(x: x, y: max(0, cursorY), width: barW, height: 1.2))
            } else {
                emptyRects.append(CGRect(x: x, y: size.height - 1, width: barW, height: 1))
            }
        }
        if !capRects.isEmpty { ctx.setFillColor(normalCapColor); ctx.fill(capRects) }
        if !emptyRects.isEmpty { ctx.setFillColor(emptyTickColor); ctx.fill(emptyRects) }

        // Baseline
        ctx.setFillColor(resolveCGColor(theme.hairlineStrong, isDark: isDark))
        ctx.fill(CGRect(x: 0, y: size.height - 0.8, width: size.width, height: 0.8))
    }
}

private struct DailyChartBarsArtwork: View {
    let isCost: Bool, daysInMonth: Int, dayLookup: [Int: DailyUsage]
    let modelSourcesById: [String: Set<AgentSource>]
    let dailyModelSources: [String: [String: Set<AgentSource>]]
    let maxValue: Double, avgValue: Double, dailyDigest: UInt64
    let width: CGFloat, height: CGFloat
    let staticFocusedModelId: String?, usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedTarget: ModelFocusTarget? = usesObservable
            ? (isStaticRender ? staticFocusedModelId.map(ModelFocusTarget.single) : focusObservable.focusedTarget)
            : staticFocusedModelId.map(ModelFocusTarget.single)
        let artKey = TelemetryArtKey(
            "dailyChart",
            ints: [
                AGYTheme.bucketStyleRevision,
                isCost ? 0 : 1, daysInMonth,
                Int(truncatingIfNeeded: dailyDigest & 0xFFFF_FFFF),
                Int(truncatingIfNeeded: (dailyDigest >> 32) & 0xFFFF_FFFF),
            ],
            strings: effectiveFocusedTarget.map { [$0.cacheKeyString] } ?? [],
            theme: theme.cacheKey
        )
        let currentTheme = theme

        CachedCGTelemetryArtwork(key: artKey, width: width, height: height) { ctx, size in
            DailyChart.drawStaticBars(
                in: ctx, size: size, isCost: isCost, daysInMonth: daysInMonth,
                dayLookup: dayLookup, modelSourcesById: modelSourcesById,
                dailyModelSources: dailyModelSources,
                maxValue: maxValue, avgValue: avgValue,
                focusedTarget: effectiveFocusedTarget, theme: currentTheme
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
    private struct Key: Hashable { let pinned: String?, avg: String, max: String, theme: AGYTheme.CacheKey }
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
            CGBadgeTextRun(avg, size: 8.5, weight: .medium, color: resolveCGColor(theme.accentSecondary.opacity(isDark ? 0.90 : 0.86), isDark: isDark), tabular: true),
            CGBadgeTextRun(maxText, size: 8.5, weight: .medium, color: resolveCGColor(theme.inkMuted, isDark: isDark), tabular: true),
        ]
        let summary = rasterizeCGMonoLineBadge(runs: summaryRuns, spacing: 3, height: 12, scale: 2.0)
        let summaryW = Swift.max(
            summary?.size.width ?? 0,
            measureCGMonoText(avg, size: 8.5, weight: .medium).width + 3 + measureCGMonoText(maxText, size: 8.5, weight: .medium).width
        )
        if let pinned {
            let pin = rasterizeCGMonoLineBadge(
                runs: [CGBadgeTextRun(pinned, size: 8.5, weight: .semibold, color: resolveCGColor(theme.accent, isDark: isDark), tabular: true)],
                spacing: 3, height: 12, scale: 2.0
            )
            restingBadge = pin
            hoverBadge = summary
            slotWidth = ceil(Swift.max(summaryW, pin?.size.width ?? 0, measureCGMonoText(pinned, size: 8.5, weight: .semibold).width)) + 2
        } else {
            restingBadge = summary
            hoverBadge = nil
            slotWidth = ceil(summaryW) + 2
        }
    }
}

// MARK: - Single-Source Overlay Geometry & Static Render (SpecimenExporter + Live CA)

private struct DailyOverlayLayout {
    struct SelectionGeometry {
        let washRect: CGRect, capRect: CGRect, hasPeak: Bool
        let centerX: CGFloat, stemEndY: CGFloat, peakY: CGFloat?

        var stemAlpha: CGFloat { hasPeak ? 0.55 : 0.50 }
        func makeStemPath() -> CGPath {
            let p = CGMutablePath()
            p.move(to: CGPoint(x: centerX, y: 0))
            p.addLine(to: CGPoint(x: centerX, y: stemEndY))
            return p
        }
        func makeDiamondPath() -> CGPath? {
            guard let peakY else { return nil }
            var d = Path()
            d.addDiamond(at: CGPoint(x: centerX, y: peakY), radius: 2.8)
            return d.cgPath
        }
    }

    let size: CGSize, dayCount: Int, slotW: CGFloat, barW: CGFloat
    let dayPeakNormY: [Double?]

    init(size: CGSize, daysInMonth: Int, dayPeakNormY: [Double?]) {
        self.size = size
        let count = max(1, daysInMonth)
        self.dayCount = count
        let sw = size.width / CGFloat(count)
        self.slotW = sw
        self.barW = max(3.0, min(6.5, sw * 0.62))
        self.dayPeakNormY = dayPeakNormY
    }

    @inline(__always) func centerX(for day: Int) -> CGFloat { (CGFloat(day) - 0.5) * slotW }
    @inline(__always) func normY(for day: Int) -> Double? { (day >= 1 && day - 1 < dayPeakNormY.count) ? dayPeakNormY[day - 1] : nil }
    @inline(__always) func day(at pt: CGPoint) -> Int { min(dayCount, max(1, Int(pt.x / max(1, slotW)) + 1)) }
    func validSelectedDay(_ selectedDay: Int?) -> Int? { selectedDay.flatMap { (1...dayCount).contains($0) ? $0 : nil } }

    /// Bar-envelope dim rect for a single day (leaving AVG/graticule/baseline untouched).
    func dimBarRect(for day: Int) -> CGRect? {
        guard day >= 1, day <= dayCount, let ny = normY(for: day) else { return nil }
        let dimBottom = max(0, size.height - 0.8)
        let topY = max(0, size.height * (1.0 - CGFloat(ny)) - 0.5)
        let bh = dimBottom - topY
        guard bh > 0 else { return nil }
        return CGRect(x: centerX(for: day) - barW * 0.5 - 0.25, y: topY, width: barW + 0.5, height: bh)
    }

    func selectionGeometry(for day: Int) -> SelectionGeometry {
        let cx = centerX(for: day), x = cx - barW * 0.5
        let washRect = CGRect(x: cx - slotW * 0.44, y: 0, width: slotW * 0.88, height: size.height)
        if let ny = normY(for: day) {
            let cursorY = size.height * (1.0 - CGFloat(ny)), peakY = max(2.5, cursorY)
            return SelectionGeometry(washRect: washRect, capRect: CGRect(x: x, y: max(0, cursorY), width: barW, height: 1.6), hasPeak: true, centerX: cx, stemEndY: peakY, peakY: peakY)
        }
        return SelectionGeometry(washRect: washRect, capRect: CGRect(x: x, y: size.height - 1, width: barW, height: 1.5), hasPeak: false, centerX: cx, stemEndY: size.height, peakY: nil)
    }

    /// CoreGraphics static renderer for `telemetryStaticRender == true` (SpecimenExporter),
    /// sharing the exact bar-envelope & selection geometry used by `DailyChartCAOverlayNSView`.
    static func staticOverlayImage(
        size: CGSize, daysInMonth: Int, dayPeakNormY: [Double?], selectedDay: Int?, theme: AGYTheme
    ) -> NSImage? {
        let layout = DailyOverlayLayout(size: size, daysInMonth: daysInMonth, dayPeakNormY: dayPeakNormY)
        guard let sel = layout.validSelectedDay(selectedDay) else { return nil }
        return renderCGArtworkNSImage(size: size, scale: 2.0) { ctx, _ in
            let isDark = theme.isDark
            let canvasCG = resolveCGColor(theme.canvas, isDark: isDark)
            let accentCG = resolveCGColor(theme.accent, isDark: isDark)
            let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)

            var dimRects: [CGRect] = []
            dimRects.reserveCapacity(layout.dayCount)
            for day in 1...layout.dayCount where day != sel {
                if let r = layout.dimBarRect(for: day) { dimRects.append(r) }
            }
            if !dimRects.isEmpty {
                ctx.addRects(dimRects)
                ctx.setFillColor(cgColorWithAlphaScale(canvasCG, 0.48))
                ctx.fillPath()
            }

            let g = layout.selectionGeometry(for: sel)
            ctx.setFillColor(cgColorWithAlphaScale(accentCG, isDark ? 0.14 : 0.09))
            ctx.fill(g.washRect)
            ctx.setFillColor(g.hasPeak ? inkPrimaryCG : accentCG)
            ctx.fill(g.capRect)

            ctx.saveGState()
            ctx.addPath(g.makeStemPath())
            ctx.setStrokeColor(cgColorWithAlphaScale(accentCG, g.stemAlpha))
            ctx.setLineWidth(0.75)
            ctx.setLineDash(phase: 0, lengths: [2, 2])
            ctx.strokePath()
            ctx.restoreGState()

            if let diamond = g.makeDiamondPath() {
                ctx.addPath(diamond)
                ctx.setFillColor(accentCG)
                ctx.fillPath()
            }
        }
    }
}

// MARK: - Pure AppKit NSView + GPU CoreAnimation Hover Engine (Classic DailyChart)

private struct DailyOverlayInputs {
    let isCost: Bool, month: Int, daysInMonth: Int
    let dayLookup: [Int: DailyUsage], modelSourcesById: [String: Set<AgentSource>]
    let dailyModelSources: [String: [String: Set<AgentSource>]]
    let dayPeakNormY: [Double?], dailyDigest: UInt64
    let selectedDay: Int?, inspectionScope: String, cursorToken: String, noDataText: String
    let pinnedHeader: String?, avgHeader: String, maxHeader: String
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
            inputs: inputs, theme: theme, hapticsEnabled: hapticsEnabled, isPanelVisible: isPanelVisible,
            onSelectDay: onSelectDay, headerChannel: headerChannel, headerMemo: headerMemo
        )
    }

    static func dismantleNSView(_ nsView: DailyChartCAOverlayNSView, coordinator: ()) { nsView.teardown() }
}

/// Zero-SwiftUI hover engine for the Classic daily bar chart: `ChartTrackingOverlayNSView` → day slot →
/// (short-circuit when unchanged) → toggle/move pre-built GPU layers + swap a lazily
/// pre-rasterized @2x tooltip card `CGImage`. No `@Published` writes, no SwiftUI tooltip mounts.
private final class DailyChartCAOverlayNSView: ChartTrackingOverlayNSView {
    private static let maxDays = 31
    private static let tooltipMaxW: CGFloat = 142, tooltipMinW: CGFloat = 114

    private struct BuildKey: Equatable {
        let isCost: Bool, daysInMonth: Int, dailyDigest: UInt64, theme: AGYTheme.CacheKey
        let selectedDay: Int?, width: CGFloat, height: CGFloat, scale: CGFloat
        let noDataText: String, month: Int
    }
    private struct StateKey: Equatable { let hovering: Bool, onSelected: Bool }

    private var inputs: DailyOverlayInputs?, theme: AGYTheme?, hapticsEnabled = false
    private var onSelectDay: ((Int, DailyUsage?) -> Void)?
    private weak var headerChannel: DirectHeaderBadgeChannel?
    private weak var headerMemo: DailyChartHeaderMemo?

    private var builtKey: BuildKey?, layout: DailyOverlayLayout?, appliedState: StateKey?
    private var currentHoveredDay: Int?, selectedValid: Int?
    private var tooltipCache: [Int: CGPlacedImage] = [:]

    private var isDark = true
    private var accentCG = CGColor(gray: 1, alpha: 1), inkPrimaryCG = CGColor(gray: 1, alpha: 1)
    private var reticleCG = CGColor(gray: 1, alpha: 1), hairlineStrongCG = CGColor(gray: 0.5, alpha: 1)
    private var invertedBgCG = CGColor(gray: 1, alpha: 1), invertedInkCG = CGColor(gray: 0, alpha: 1)

    private let dimContainer = makeNoActionLayer()
    private var dimBars: [CALayer] = []
    private let selWashLayer = makeNoActionLayer(), selCapLayer = makeNoActionLayer()
    private let selStemLayer = makeNoActionShapeLayer(), selDiamondLayer = makeNoActionShapeLayer()
    private let hovCapLayer = makeNoActionLayer(), hovVLineLayer = makeNoActionLayer()
    private let hovHDashLayer = makeNoActionShapeLayer()
    private let hovPeakLayer = makeNoActionLayer(), tooltipLayer = makeNoActionLayer()

    private var allLayers: [CALayer] {
        [dimContainer, selWashLayer, selCapLayer, selStemLayer, selDiamondLayer, hovCapLayer, hovVLineLayer, hovHDashLayer, hovPeakLayer, tooltipLayer]
    }
    private var hoverLayers: [CALayer] { [hovCapLayer, hovVLineLayer, hovHDashLayer, hovPeakLayer, tooltipLayer] }

    override func installLayers(into root: CALayer) {
        for l in allLayers { l.isHidden = true; root.addSublayer(l) }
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

    override func handleBoundsOrScaleChanged() { rebuildIfNeeded() }

    // MARK: Configuration (SwiftUI updateNSView — never on the hover hot path)

    func configure(
        inputs next: DailyOverlayInputs, theme: AGYTheme, hapticsEnabled: Bool, isPanelVisible: Bool,
        onSelectDay: ((Int, DailyUsage?) -> Void)?,
        headerChannel: DirectHeaderBadgeChannel, headerMemo: DailyChartHeaderMemo
    ) {
        if let prev = inputs, prev.inspectionScope != next.inspectionScope || prev.cursorToken != next.cursorToken {
            handleHoverExit()
        } else if let day = currentHoveredDay, day > next.daysInMonth {
            handleHoverExit()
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
        if onSelectDay == nil { cancelPendingClick() }
        setInteractionEnabled(isPanelVisible)
        if !isPanelVisible { handleHoverExit() }
        syncCursor()
        rebuildIfNeeded()
        if currentHoveredDay != nil {
            // Selection may have changed while hovering; keep the header swap consistent.
            headerChannel.setHoverBadge(selectedValid != nil ? headerMemo.hoverBadge : nil)
        }
    }

    func teardown() {
        handleHoverExit()
        onSelectDay = nil
    }

    // MARK: Static GPU layer build (data / theme / size / selection change only)

    private func rebuildIfNeeded() {
        guard let inputs, let theme, bounds.width > 2, bounds.height > 2 else { return }
        let key = BuildKey(
            isCost: inputs.isCost, daysInMonth: inputs.daysInMonth, dailyDigest: inputs.dailyDigest, theme: theme.cacheKey,
            selectedDay: inputs.selectedDay, width: bounds.width, height: bounds.height, scale: currentBackingScale,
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
        let scale = currentBackingScale
        layer?.contentsScale = scale
        for l in allLayers { l.contentsScale = scale }

        let nextLayout = DailyOverlayLayout(size: bounds.size, daysInMonth: inputs.daysInMonth, dayPeakNormY: inputs.dayPeakNormY)
        layout = nextLayout
        selectedValid = nextLayout.validSelectedDay(inputs.selectedDay)

        // Per-day dim envelopes (only bar envelopes; graticule / AVG / baseline / grain stay undimmed).
        dimContainer.frame = bounds
        for (i, bar) in dimBars.enumerated() {
            let day = i + 1
            bar.backgroundColor = canvasCG
            if let rect = nextLayout.dimBarRect(for: day) {
                bar.frame = rect
                bar.isHidden = (day == selectedValid)
            } else {
                bar.frame = .zero
                bar.isHidden = true
            }
        }

        // Selected-day wash / cap / stem / diamond (shared geometry with static render).
        if let sel = selectedValid {
            let g = nextLayout.selectionGeometry(for: sel)
            selWashLayer.frame = g.washRect
            selCapLayer.frame = g.capRect
            selCapLayer.backgroundColor = g.hasPeak ? inkPrimaryCG : accentCG
            selStemLayer.path = g.makeStemPath()
            selStemLayer.strokeColor = cgColorWithAlphaScale(accentCG, g.stemAlpha)
            selDiamondLayer.path = g.makeDiamondPath()
            if g.hasPeak { selDiamondLayer.fillColor = accentCG }
        }

        // Hover reticle layers.
        let hp = CGMutablePath()
        hp.move(to: .zero)
        hp.addLine(to: CGPoint(x: bounds.width, y: 0))
        hovHDashLayer.path = hp
        hovHDashLayer.strokeColor = cgColorWithAlphaScale(reticleCG, 0.55)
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
            selWashLayer.backgroundColor = cgColorWithAlphaScale(accentCG, isDark ? (emphasized ? 0.14 : 0.08) : (emphasized ? 0.09 : 0.05))
            selCapLayer.isHidden = false
            selStemLayer.isHidden = key.onSelected
            selDiamondLayer.isHidden = key.onSelected || (layout?.normY(for: sel) == nil)
        } else {
            for l in [selWashLayer, selCapLayer, selStemLayer, selDiamondLayer] { l.isHidden = true }
        }
        if !key.hovering { for l in hoverLayers { l.isHidden = true } }
    }

    // MARK: Hover hot path

    private func renderHover(day: Int) {
        guard let layout else { return }
        let h = bounds.height, cx = layout.centerX(for: day), bw = layout.barW, x = cx - bw * 0.5
        let notSelected = (selectedValid != day)
        if let ny = layout.normY(for: day) {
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
            hovVLineLayer.backgroundColor = cgColorWithAlphaScale(reticleCG, 0.65)
            hovHDashLayer.isHidden = true
            hovPeakLayer.isHidden = true
        }
        hovVLineLayer.isHidden = false
        hovVLineLayer.frame = CGRect(x: cx - 0.5, y: 0, width: 1, height: h)

        if let entry = tooltipEntry(for: day) {
            let alignTrailing = (day <= layout.dayCount / 2)
            let ox = alignTrailing ? bounds.width - entry.frame.width : 0
            tooltipLayer.contents = entry.image
            tooltipLayer.frame = CGRect(x: ox, y: 2, width: entry.frame.width, height: entry.frame.height)
            tooltipLayer.isHidden = false
        } else {
            tooltipLayer.isHidden = true
        }
    }

    /// Pre-rasterized @2x tooltip card (inverted plate, corner reticle brackets, date/total header,
    /// divider, up to 4 model swatch rows) — exact geometry of the legacy SwiftUI tooltip.
    private func tooltipEntry(for day: Int) -> CGPlacedImage? {
        if let hit = tooltipCache[day] { return hit }
        guard let inputs, let theme else { return nil }
        let usage = inputs.dayLookup[day], isCost = inputs.isCost
        let nonZero = Array((usage?.models ?? []).filter { isCost ? $0.cost >= 0.005 : $0.totalTokens > 0 }.prefix(4))

        let cardW = floor(max(Self.tooltipMinW, min(Self.tooltipMaxW, bounds.width)))
        let padX: CGFloat = 8, padY: CGFloat = 6
        let dateText = String(format: "%02d/%02d", inputs.month, day)
        let valueText: String? = usage.map { isCost ? formatCostTabular($0.cost) : formatTokensShort($0.totalTokens).uppercased() }
        let dateH = measureCGMonoText(dateText, size: 9.5, weight: .semibold).height
        let valH = valueText.map { measureCGMonoText($0, size: 10, weight: .bold).height } ?? measureCGMonoText(inputs.noDataText, size: 9, weight: .regular).height
        let row1H = max(dateH, valH)
        let rowH = max(5, measureCGMonoText("M", size: 8.5, weight: .bold).height)
        var cardH = padY + row1H + padY
        if !nonZero.isEmpty { cardH += 3 + 1 + CGFloat(nonZero.count) * (3 + rowH) }
        let size = CGSize(width: cardW, height: ceil(cardH))

        let isDark = self.isDark
        let bg = cgColorWithAlphaScale(invertedBgCG, 0.96), ink = invertedInkCG
        let dayKey = usage?.dateString ?? ""
        let rows: [(code: String, value: String, swatch: CGColor)] = nonZero.map { m in
            let sources = DailyChart.resolveSources(dayKey: dayKey, modelId: m.id, daily: inputs.dailyModelSources, fallback: inputs.modelSourcesById)
            return (m.shortCode, isCost ? formatCostTabular(m.cost) : formatTokensShort(m.totalTokens).uppercased(), resolveCGColor(theme.bucketColor(id: m.id, sources: sources), isDark: isDark))
        }
        let noData = inputs.noDataText
        guard let placed = renderCGPlacedImage(rect: CGRect(origin: .zero, size: size), scale: currentBackingScale, draw: { ctx in
            ctx.setFillColor(bg)
            ctx.fill(CGRect(origin: .zero, size: size))
            let r1y = padY + row1H * 0.5
            drawCGMonoText(in: ctx, text: dateText, size: 9.5, weight: .semibold, color: cgColorWithAlphaScale(ink, 0.72), at: CGPoint(x: padX, y: r1y), anchor: .leading)
            if let valueText {
                drawCGMonoText(in: ctx, text: valueText, size: 10, weight: .bold, color: ink, at: CGPoint(x: size.width - padX, y: r1y), anchor: .trailing)
            } else {
                drawCGMonoText(in: ctx, text: noData, size: 9, weight: .regular, color: cgColorWithAlphaScale(ink, 0.6), at: CGPoint(x: size.width - padX, y: r1y), anchor: .trailing)
            }
            if !rows.isEmpty {
                let divY = padY + row1H + 3
                ctx.setFillColor(cgColorWithAlphaScale(ink, 0.22))
                ctx.fill(CGRect(x: padX, y: divY, width: size.width - padX * 2, height: 1))
                var top = divY + 1 + 3
                for row in rows {
                    let cy = top + rowH * 0.5
                    ctx.setFillColor(row.swatch)
                    ctx.fill(CGRect(x: padX, y: cy - 2.5, width: 5, height: 5))
                    drawCGMonoText(in: ctx, text: row.code, size: 8.5, weight: .bold, color: cgColorWithAlphaScale(ink, 0.85), at: CGPoint(x: padX + 10, y: cy), anchor: .leading)
                    drawCGMonoText(in: ctx, text: row.value, size: 8.5, weight: .regular, color: ink, at: CGPoint(x: size.width - padX, y: cy), anchor: .trailing)
                    top += rowH + 3
                }
            }
            var brackets = Path()
            let inset = CGRect(x: 0.5, y: 0.5, width: max(0, size.width - 1), height: max(0, size.height - 1))
            brackets.addCornerBrackets(rect: inset, arm: min(4, min(size.width, size.height) / 3))
            ctx.addPath(brackets.cgPath)
            ctx.setStrokeColor(cgColorWithAlphaScale(ink, 0.45))
            ctx.setLineWidth(1)
            ctx.setLineCap(.square)
            ctx.setLineJoin(.miter)
            ctx.strokePath()
        }) else { return nil }
        if tooltipCache.count >= 32 { tooltipCache.removeAll(keepingCapacity: true) }
        tooltipCache[day] = placed
        return placed
    }

    private func syncCursor() {
        setPointingCursor(currentHoveredDay != nil && onSelectDay != nil && isPanelVisible, token: inputs?.cursorToken)
    }

    override func handlePointerMove(event: NSEvent, localPoint: CGPoint) {
        if layout == nil { rebuildIfNeeded() }
        guard let layout else { return }
        let nextDay = layout.day(at: localPoint)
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

    override func canAcceptClick(at point: CGPoint) -> Bool {
        inputs != nil && onSelectDay != nil
    }

    override func handleClickRelease(at point: CGPoint) {
        if layout == nil { rebuildIfNeeded() }
        guard let inputs, let layout, let onSelectDay else { return }
        let d = layout.day(at: point)
        CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled)
        onSelectDay(d, inputs.dayLookup[d])
    }

    override func handleHoverExit() {
        super.handleHoverExit()
        guard let previous = currentHoveredDay else { return }
        currentHoveredDay = nil
        caWithoutActions { applyState(hoverDay: nil, previous: previous) }
        headerChannel?.setHoverBadge(nil)
    }
}
