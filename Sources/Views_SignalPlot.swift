import SwiftUI
import AppKit
import QuartzCore
import Combine

// Unified Topographic Relief (Cost Plate 01.1) & Halftone Spectrogram (Tokens Plate 02.2) Plot:
// - Single-source CoreGraphics static artwork, focused model sub-plot, and static/GPU overlay rendering
// - Pure-AppKit / CoreAnimation 120Hz Continuous Ridge Glide engine subclassing ChartTrackingOverlayNSView

enum SignalPlotKind: Hashable {
    case costRelief, tokenSpectrogram
    var isCost: Bool { self == .costRelief }
    var plotHeight: CGFloat { isCost ? 140 : 118 }
    var topPad: CGFloat { isCost ? 22 : 20 }
    var layerCount: Int { isCost ? 8 : 5 }
    var samplesPerDay: Int { isCost ? 8 : 6 }
}

private enum SignalRidgeCache {
    struct Key: Hashable {
        let bits: [UInt64]
        let layerCount: Int
        let samplesPerDay: Int
    }
    private static let lru = ThreadSafeLRU<Key, TopographicRidgeResult>(maxEntries: 32)
    static func ridge(values: [Double], layerCount: Int, samplesPerDay: Int) -> TopographicRidgeResult {
        lru.getOrBuild(Key(bits: InstrumentMath.canonicalPositiveDoubleBitsSeries(values), layerCount: layerCount, samplesPerDay: samplesPerDay)) {
            InstrumentMath.buildTopographicRidges(dailyValues: values, layerCount: layerCount, samplesPerDay: samplesPerDay)
        }
    }
}

private let bayer4x4Matrix: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { $0 / 16.0 }
private let signalOverlayBleedX: CGFloat = 9

private struct SignalRGBAStop {
    let r, g, b, a, loc: CGFloat
}

@inline(__always)
private func signalRGBAStop(_ color: CGColor, alphaScale: CGFloat = 1.0, loc: CGFloat) -> SignalRGBAStop {
    let comps = color.components ?? [0, 0, 0, 1]
    if comps.count >= 4 {
        return SignalRGBAStop(r: comps[0], g: comps[1], b: comps[2], a: comps[3] * alphaScale, loc: loc)
    } else if comps.count == 2 {
        return SignalRGBAStop(r: comps[0], g: comps[0], b: comps[0], a: comps[1] * alphaScale, loc: loc)
    }
    return SignalRGBAStop(r: 0, g: 0, b: 0, a: color.alpha * alphaScale, loc: loc)
}

@inline(__always)
private func sampleSignalStops(_ stops: [SignalRGBAStop], at t: CGFloat) -> CGColor {
    let ct = max(0, min(1, t))
    var i = 0
    while i + 1 < stops.count - 1 && stops[i + 1].loc < ct { i += 1 }
    let s0 = stops[i], s1 = stops[min(stops.count - 1, i + 1)]
    let span = s1.loc - s0.loc
    let f: CGFloat = span > 1e-6 ? max(0, min(1, (ct - s0.loc) / span)) : 0
    return CGColor(colorSpace: agySRGBColorSpace, components: [
        s0.r + (s1.r - s0.r) * f,
        s0.g + (s1.g - s0.g) * f,
        s0.b + (s1.b - s0.b) * f,
        s0.a + (s1.a - s0.a) * f,
    ]) ?? CGColor(red: s0.r, green: s0.g, blue: s0.b, alpha: s0.a)
}

@inline(__always)
private func sampleMonotonicCrestY(_ pts: [Point2D], nx: Double, segIdx: inout Int, lastSegIdx: Int) -> Double {
    if nx <= pts[0].x { return pts[0].y }
    if nx >= pts[pts.count - 1].x { return pts[pts.count - 1].y }
    while segIdx < lastSegIdx && pts[segIdx + 1].x < nx { segIdx += 1 }
    let p0 = pts[segIdx], p1 = pts[segIdx + 1], dx = p1.x - p0.x
    return dx > 1e-9 ? p0.y + (p1.y - p0.y) * ((nx - p0.x) / dx) : p0.y
}

/// Fills an axis-aligned vertical gradient as pixel-snapped (0.5pt = 1px @2x) solid strips,
/// avoiding CGContext.drawLinearGradient's per-pixel shader overhead while remaining seamless.
private func fillSignalVerticalGradient(
    in ctx: CGContext,
    rect: CGRect,
    startY: CGFloat,
    endY: CGFloat,
    stops: [SignalRGBAStop],
    bands: Int = 24
) {
    guard !stops.isEmpty, rect.width > 0, rect.height > 0 else { return }
    let minY = floor(rect.minY * 2.0) * 0.5
    let maxY = ceil(rect.maxY * 2.0) * 0.5
    let spanY = max(0.5, endY - startY)
    let step = (maxY - minY) / CGFloat(max(1, bands))
    var prevY = minY
    for b in 1...max(1, bands) {
        let nextY = (b == bands) ? maxY : ((minY + CGFloat(b) * step) * 2.0).rounded() * 0.5
        if nextY <= prevY { continue }
        let midY = (prevY + nextY) * 0.5
        ctx.setFillColor(sampleSignalStops(stops, at: (midY - startY) / spanY))
        ctx.fill(CGRect(x: rect.minX, y: prevY, width: rect.width, height: nextY - prevY))
        prevY = nextY
    }
}

/// Strokes a polyline with a vertical linear gradient using pixel-snapped horizontal clip bands
/// and per-band segment culling, avoiding expensive `replacePathWithStrokedPath()` outline expansion.
private func strokeSignalPolylineVerticalGradient(
    in ctx: CGContext,
    points: [CGPoint],
    lineWidth: CGFloat,
    clipRect: CGRect,
    startY: CGFloat,
    endY: CGFloat,
    stops: [SignalRGBAStop],
    bands: Int
) {
    guard points.count >= 2, !stops.isEmpty, clipRect.width > 0, clipRect.height > 0 else { return }
    let minY = floor(clipRect.minY * 2.0) * 0.5
    let maxY = ceil(clipRect.maxY * 2.0) * 0.5
    let spanY = max(0.5, endY - startY)
    let count = max(1, bands)
    let step = (maxY - minY) / CGFloat(count)
    let pad = lineWidth * 0.75 + 1.0
    var prevY = minY
    for b in 1...count {
        let nextY = (b == count) ? maxY : ((minY + CGFloat(b) * step) * 2.0).rounded() * 0.5
        if nextY <= prevY { continue }
        let bandMin = prevY - pad, bandMax = nextY + pad
        var started = false
        var hasAny = false
        ctx.saveGState()
        ctx.clip(to: CGRect(x: clipRect.minX, y: prevY, width: clipRect.width, height: nextY - prevY))
        ctx.setLineWidth(lineWidth)
        for i in 0..<(points.count - 1) {
            let p0 = points[i], p1 = points[i + 1]
            let lo = min(p0.y, p1.y), hi = max(p0.y, p1.y)
            if hi >= bandMin && lo <= bandMax {
                if !started {
                    ctx.move(to: p0)
                    started = true
                }
                ctx.addLine(to: p1)
                hasAny = true
            } else {
                started = false
            }
        }
        if hasAny {
            let midY = (prevY + nextY) * 0.5
            ctx.setStrokeColor(sampleSignalStops(stops, at: (midY - startY) / spanY))
            ctx.strokePath()
        }
        ctx.restoreGState()
        prevY = nextY
    }
}

private struct SignalOverlayInputs {
    let kind: SignalPlotKind
    let daysInMonth: Int
    let totalVals: [Double]
    let baseTopCode: [String?]
    let baseCacheHit: [Int?]
    let dayCacheCliffs: [Int]
    let dayLookup: [Int: DailyUsage]
    let modelSourcesById: [String: Set<AgentSource>]
    let dailyModelSources: [String: [String: Set<AgentSource>]]
    let dataDigest: UInt64
    let maxValue: Double
    let ridge: TopographicRidgeResult
    let selectedDay: Int?
    let inspectionScope: String
    let cursorToken: String
    let staticFocusedModelId: String?
    let usesObservable: Bool

    func focusSources(for target: ModelFocusTarget) -> Set<AgentSource> {
        var out: Set<AgentSource> = []
        if !dailyModelSources.isEmpty {
            for u in dayLookup.values {
                guard let dayMap = dailyModelSources[u.dateString] else { continue }
                for m in u.models where ModelFocusMatcher.matches(m, target: target) {
                    if let s = dayMap[m.id.lowercased()] { out.formUnion(s) }
                }
            }
        }
        if out.isEmpty {
            out = modelSourcesById[target.rowId.lowercased()] ?? []
            if out.isEmpty {
                for id in target.memberIds {
                    if let s = modelSourcesById[id] { out.formUnion(s) }
                }
            }
        }
        return out
    }
}

private struct SignalPlotFocusedSnapshot {
    let target: ModelFocusTarget
    let focusedCode: String
    let focusedKeyBits: [UInt64]
    let focusedRidge: TopographicRidgeResult
    let activeValues: [Double]
    let dayTopCode: [String?]
    let dayCacheHit: [Int?]
}

@MainActor
private final class SignalPlotFocusCache {
    private var lastDigest: UInt64 = 0
    private var entries: [String: SignalPlotFocusedSnapshot] = [:]

    func snapshot(for target: ModelFocusTarget, inputs: SignalOverlayInputs) -> SignalPlotFocusedSnapshot {
        if lastDigest != inputs.dataDigest {
            lastDigest = inputs.dataDigest
            entries.removeAll(keepingCapacity: true)
        }
        let cacheKey = target.cacheKeyString
        if let hit = entries[cacheKey] { return hit }

        let kind = inputs.kind
        let series = ModelFocusMatcher.focusedDailySeries(
            target: target,
            daysInMonth: inputs.daysInMonth,
            dayLookup: inputs.dayLookup,
            isCost: kind.isCost
        )
        let focusedKeyBits = InstrumentMath.canonicalPositiveDoubleBitsSeries(series.values)
        let focusedRidge = SignalRidgeCache.ridge(values: series.values, layerCount: 4, samplesPerDay: 6)
        let built = SignalPlotFocusedSnapshot(
            target: target,
            focusedCode: target.shortCode,
            focusedKeyBits: focusedKeyBits,
            focusedRidge: focusedRidge,
            activeValues: series.values,
            dayTopCode: series.dayTopCode,
            dayCacheHit: series.dayCacheHit
        )
        if entries.count >= 12 { entries.removeAll(keepingCapacity: true) }
        entries[cacheKey] = built
        return built
    }
}

/// Inert lifetime box owned via `@StateObject` on `TopographicSignalPlot`.
/// Never publishes on itself: hover sweeps are owned entirely by `SignalPlotCAOverlayNSView`
/// (AppKit tracking + CoreAnimation layers) and the header readout is swapped through
/// `headerChannel` (direct `CALayer.contents`), so no SwiftUI view is invalidated while hovering.
@MainActor
private final class SignalPlotHoverBox: ObservableObject {
    let headerChannel = DirectHeaderBadgeChannel()
    let focusCache = SignalPlotFocusCache()
    let headerMemo = SignalHeaderBadgeMemo()
}

struct TopographicSignalPlot: View, Equatable {
    let kind: SignalPlotKind
    let data: [DailyUsage]
    let year: Int
    let month: Int
    var focusedModelId: String? = nil
    var selectedDay: Int? = nil
    var plotHeightOverride: CGFloat? = nil
    var sourceScopeKey: String = ""
    var modelSourcesById: [String: Set<AgentSource>] = [:]
    var dailyModelSources: [String: [String: Set<AgentSource>]] = [:]
    var onSelectDay: ((Int, DailyUsage?) -> Void)? = nil
    var focusObservable: ModelFocusObservable? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @StateObject private var hoverBox = SignalPlotHoverBox()

    private let inspectionScope: String
    private let cursorToken: String
    private let titleSuffix: String
    private let avgText: String
    private let maxText: String
    private let daysInMonth: Int
    private let dailyKeyBits: [UInt64]
    private let totalVals: [Double]
    private let baseTopCode: [String?]
    private let baseCacheHit: [Int?]
    private let dayCacheCliffs: [Int]
    private let dayLookup: [Int: DailyUsage]
    private let normalizedModelSources: [String: Set<AgentSource>]
    private let normalizedDailyModelSources: [String: [String: Set<AgentSource>]]
    private let maxValue: Double, avgValue: Double, ridge: TopographicRidgeResult
    private let labelDays: [Int], todayDay: Int?
    private let dataDigest: UInt64

    init(
        kind: SignalPlotKind,
        data: [DailyUsage],
        year: Int,
        month: Int,
        focusedModelId: String? = nil,
        selectedDay: Int? = nil,
        plotHeightOverride: CGFloat? = nil,
        sourceScopeKey: String = "",
        modelSourcesById: [String: Set<AgentSource>] = [:],
        dailyModelSources: [String: [String: Set<AgentSource>]] = [:],
        onSelectDay: ((Int, DailyUsage?) -> Void)? = nil,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.kind = kind
        self.data = data
        self.year = year
        self.month = month
        self.focusedModelId = focusedModelId
        self.selectedDay = selectedDay
        self.plotHeightOverride = plotHeightOverride
        self.sourceScopeKey = sourceScopeKey
        self.modelSourcesById = modelSourcesById
        self.dailyModelSources = dailyModelSources
        self.onSelectDay = onSelectDay
        self.focusObservable = focusObservable
        self.inspectionScope = "\(year)-\(month)-\(kind.isCost ? 0 : 1)-\(sourceScopeKey)"
        self.cursorToken = kind.isCost ? "signalPlot-cost" : "signalPlot-tokens"
        self.titleSuffix = String(format: "%04d.%02d", year, month)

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

        let totalDays = AppDate.daysInMonth(year: year, month: month) ?? 30
        self.daysInMonth = totalDays
        let lookup = Dictionary(data.map { ($0.day, $0) }, uniquingKeysWith: { _, l in l })
        self.dayLookup = lookup
        var vals = [Double](repeating: 0, count: totalDays)
        var topCodes = [String?](repeating: nil, count: totalDays), hits = [Int?](repeating: nil, count: totalDays)
        var cliffs = [Int](repeating: 0, count: totalDays)

        // Collision-free digest using canonical finite Double.bitPattern + per-day source masks (P1-06 / P1-07).
        var digest: UInt64 = 14695981039346656037
        fnvMix(&digest, AGYTheme.bucketStyleRevision)
        fnvMix(&digest, kind.isCost ? 1 : 0)
        fnvMix(&digest, year)
        fnvMix(&digest, month)
        fnvMix(&digest, totalDays)
        fnvMix(&digest, sourceScopeKey)

        for day in 1...totalDays {
            let idx = day - 1
            fnvMix(&digest, day)
            guard let u = lookup[day] else { continue }
            let dayTotal = kind.isCost ? u.cost : Double(u.totalTokens)
            vals[idx] = dayTotal
            cliffs[idx] = max(0, u.cacheCliffs)
            fnvMix(&digest, InstrumentMath.canonicalPositiveDoubleBits(dayTotal))
            fnvMix(&digest, u.models.count)
            let daySourceMap = normDaily[u.dateString]
            for m in u.models {
                let lower = m.id.lowercased()
                let mSources: Set<AgentSource> = {
                    if let s = daySourceMap?[lower], !s.isEmpty { return s }
                    return normSources[lower] ?? []
                }()
                fnvMix(&digest, m.id)
                fnvMix(&digest, AGYTheme.sourceMask(mSources))
                if kind.isCost {
                    fnvMix(&digest, InstrumentMath.canonicalPositiveDoubleBits(m.cost))
                } else {
                    fnvMix(&digest, m.totalTokens)
                    fnvMix(&digest, m.inputTokens)
                    fnvMix(&digest, m.cacheRead)
                }
            }
            if kind.isCost {
                topCodes[idx] = u.models.max(by: { $0.cost < $1.cost })?.shortCode
            } else {
                hits[idx] = UsageTelemetryLogic.cacheHitPercent(
                    input: u.models.reduce(0) { $0 + $1.inputTokens },
                    cacheRead: u.models.reduce(0) { $0 + $1.cacheRead }
                ).map { Int($0.rounded()) }
                topCodes[idx] = u.models.max(by: { $0.totalTokens < $1.totalTokens })?.shortCode
            }
        }
        for key in normSources.keys.sorted() {
            fnvMix(&digest, key)
            fnvMix(&digest, AGYTheme.sourceMask(normSources[key] ?? []))
        }
        for dayKey in normDaily.keys.sorted() {
            fnvMix(&digest, dayKey)
            if let dayMap = normDaily[dayKey] {
                for mid in dayMap.keys.sorted() {
                    fnvMix(&digest, mid)
                    fnvMix(&digest, AGYTheme.sourceMask(dayMap[mid] ?? []))
                }
            }
        }
        self.dataDigest = digest
        self.totalVals = vals
        self.dailyKeyBits = InstrumentMath.canonicalPositiveDoubleBitsSeries(vals)
        self.baseTopCode = topCodes
        self.baseCacheHit = hits
        self.dayCacheCliffs = cliffs
        let computedMax = vals.max() ?? 0
        let computedAvg = UsageTelemetryLogic.dailyAverage(daily: data, modeIsCost: kind.isCost)
        self.maxValue = computedMax
        self.avgValue = computedAvg
        self.avgText = kind.isCost ? formatCost(computedAvg) : formatTokensShort(safeRoundedInt(computedAvg, min: 0)).uppercased()
        self.maxText = kind.isCost ? formatCost(computedMax) : formatTokensShort(safeRoundedInt(computedMax, min: 0)).uppercased()
        self.ridge = SignalRidgeCache.ridge(values: vals, layerCount: kind.layerCount, samplesPerDay: kind.samplesPerDay)
        var labels: Set<Int> = [1, totalDays]
        if totalDays >= 8 { for d in stride(from: 5, through: totalDays - 3, by: 5) { labels.insert(d) } }
        self.labelDays = labels.sorted()
        let now = AppDate.gregorian.dateComponents([.year, .month, .day], from: Date())
        self.todayDay = (now.year == year && now.month == month) ? now.day : nil
    }

    static func == (lhs: TopographicSignalPlot, rhs: TopographicSignalPlot) -> Bool {
        lhs.kind == rhs.kind
            && lhs.year == rhs.year
            && lhs.month == rhs.month
            && lhs.todayDay == rhs.todayDay
            && lhs.selectedDay == rhs.selectedDay
            && lhs.plotHeightOverride == rhs.plotHeightOverride
            && lhs.sourceScopeKey == rhs.sourceScopeKey
            && lhs.normalizedModelSources == rhs.normalizedModelSources
            && lhs.normalizedDailyModelSources == rhs.normalizedDailyModelSources
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
            && (lhs.onSelectDay != nil) == (rhs.onSelectDay != nil)
            && lhs.data == rhs.data
    }

    var body: some View {
        let usesObservable = (focusObservable != nil)
        let obs = focusObservable ?? .inert
        let overlayInputs = SignalOverlayInputs(
            kind: kind,
            daysInMonth: daysInMonth,
            totalVals: totalVals,
            baseTopCode: baseTopCode,
            baseCacheHit: baseCacheHit,
            dayCacheCliffs: dayCacheCliffs,
            dayLookup: dayLookup,
            modelSourcesById: normalizedModelSources,
            dailyModelSources: normalizedDailyModelSources,
            dataDigest: dataDigest,
            maxValue: maxValue,
            ridge: ridge,
            selectedDay: selectedDay,
            inspectionScope: inspectionScope,
            cursorToken: cursorToken,
            staticFocusedModelId: focusedModelId,
            usesObservable: usesObservable
        )

        VStack(alignment: .leading, spacing: 6) {
            PlateHeaderRow(
                index: kind.isCost ? "01.1" : "02.2",
                title: "\(loc(kind.isCost ? "topoRidgeTitle" : "densityMatrixTitle")) // \(titleSuffix)"
            ) {
                SignalPlotHeaderTrailing(
                    inputs: overlayInputs,
                    avgText: avgText,
                    maxText: maxText,
                    focusCache: hoverBox.focusCache,
                    headerChannel: hoverBox.headerChannel,
                    badgeMemo: hoverBox.headerMemo,
                    focusObservable: obs
                )
            }
            .frame(height: 12)
            .help(onSelectDay != nil ? loc("drillDownClickHint") : "")

            GeometryReader { geo in
                ZStack {
                    SignalPlotFocusedLayer(
                        staticArtwork: SignalPlotStaticArtwork(
                            kind: kind,
                            dailyKeyBits: dailyKeyBits,
                            avgValue: avgValue,
                            ridge: ridge,
                            width: geo.size.width,
                            height: geo.size.height
                        ),
                        inputs: overlayInputs,
                        width: geo.size.width,
                        height: geo.size.height,
                        focusCache: hoverBox.focusCache,
                        focusObservable: obs
                    )

                    if isStaticRender {
                        SignalPlotStaticOverlay(
                            inputs: overlayInputs,
                            width: geo.size.width,
                            height: geo.size.height,
                            focusCache: hoverBox.focusCache
                        )
                    } else {
                        SignalPlotCAOverlayView(
                            inputs: overlayInputs,
                            onSelectDay: onSelectDay,
                            focusCache: hoverBox.focusCache,
                            focusObservable: obs,
                            headerChannel: hoverBox.headerChannel
                        )
                        .padding(.horizontal, -signalOverlayBleedX)
                    }
                }
            }
            .frame(height: plotHeightOverride ?? kind.plotHeight)

            CalibratedDayAxis(daysInMonth: daysInMonth, labelDays: labelDays, todayDay: todayDay)
                .equatable()
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 9)
    }

    // MARK: - Static CoreGraphics Relief / Spectrogram & Focused Sub-Plot Drawers

    private struct StaticPalette {
        let isDark, isMulti: Bool
        let accent, accent2, accent3, accent4, inkPrimary, hairline, hairlineStrong: CGColor
        init(_ theme: AGYTheme) {
            isDark = theme.isDark
            isMulti = theme.isMultiColorSpectrum
            accent = resolveCGColor(theme.accent, isDark: isDark)
            accent2 = resolveCGColor(theme.accentSecondary, isDark: isDark)
            accent3 = isMulti ? resolveCGColor(theme.accentTertiary, isDark: isDark) : accent2
            accent4 = isMulti ? resolveCGColor(theme.accentQuaternary, isDark: isDark) : accent
            inkPrimary = resolveCGColor(theme.inkPrimary, isDark: isDark)
            hairline = resolveCGColor(theme.hairline, isDark: isDark)
            hairlineStrong = resolveCGColor(theme.hairlineStrong, isDark: isDark)
        }
    }

    fileprivate static func drawStaticPlot(
        in ctx: CGContext,
        size: CGSize,
        kind: SignalPlotKind,
        ridge: TopographicRidgeResult,
        avgValue: Double,
        theme: AGYTheme
    ) {
        let topPad = kind.topPad, baseY = size.height - 1, usableH = max(20, baseY - topPad)
        let outerPoints = ridge.layers.first?.points ?? []
        let pal = StaticPalette(theme)
        let isDark = pal.isDark
        func toPt(_ p: Point2D) -> CGPoint { CGPoint(x: CGFloat(p.x) * size.width, y: baseY - CGFloat(p.y) * usableH) }

        if !kind.isCost {
            let gridRect = CGRect(x: 0, y: topPad, width: size.width, height: max(0, baseY - topPad - 2))
            let spacing: CGFloat = 4.8, dotSize: CGFloat = 0.85
            var dotRects: [CGRect] = []
            dotRects.reserveCapacity(Int(gridRect.width / spacing + 1) * Int(gridRect.height / spacing + 1))
            var y = gridRect.minY + spacing * 0.5
            while y < gridRect.maxY {
                var x = gridRect.minX + spacing * 0.5
                while x < gridRect.maxX {
                    dotRects.append(CGRect(x: x, y: y, width: dotSize, height: dotSize))
                    x += spacing
                }
                y += spacing
            }
            if !dotRects.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(pal.hairline, 0.46))
                ctx.fill(dotRects)
            }
        }

        if ridge.maxValue > 0 && avgValue > 0 {
            let avgBaseCG = pal.isMulti ? pal.accent4 : pal.accent2
            let ay = baseY - CGFloat(min(1.0, avgValue / ridge.maxValue)) * usableH
            ctx.saveGState()
            ctx.setStrokeColor(cgColorWithAlphaScale(avgBaseCG, isDark ? 0.55 : 0.48))
            ctx.setLineWidth(0.75)
            ctx.setLineDash(phase: 0, lengths: [2.5, 3.5])
            ctx.move(to: CGPoint(x: 0, y: ay))
            ctx.addLine(to: CGPoint(x: size.width, y: ay))
            ctx.strokePath()
            ctx.restoreGState()

            let leftClear = max(sampleRidgeCrestNormY(outerPoints: outerPoints, at: 0), sampleRidgeCrestNormY(outerPoints: outerPoints, at: 0.04))
                <= max(sampleRidgeCrestNormY(outerPoints: outerPoints, at: 1), sampleRidgeCrestNormY(outerPoints: outerPoints, at: 0.96))
            drawCGMonoText(
                in: ctx,
                text: "AVG",
                size: 6.5,
                weight: .medium,
                color: cgColorWithAlphaScale(avgBaseCG, isDark ? 0.90 : 0.84),
                at: CGPoint(x: leftClear ? 2 : size.width - 2, y: max(6, ay - 5)),
                anchor: leftClear ? .leading : .trailing
            )
        }

        if outerPoints.count >= 2 {
            let canvasRect = CGRect(origin: .zero, size: size)
            let mapped = outerPoints.map(toPt)
            let silhouette = CGMutablePath()
            if let first = mapped.first, let last = mapped.last {
                silhouette.move(to: CGPoint(x: first.x, y: baseY))
                for pt in mapped { silhouette.addLine(to: pt) }
                silhouette.addLine(to: CGPoint(x: last.x, y: baseY))
                silhouette.closeSubpath()
            }
            let silBounds = silhouette.boundingBoxOfPath.intersection(canvasRect)

            let washStops: [SignalRGBAStop] = pal.isMulti
                ? [signalRGBAStop(pal.accent, alphaScale: isDark ? 0.16 : 0.095, loc: 0),
                   signalRGBAStop(pal.accent2, alphaScale: isDark ? 0.12 : 0.075, loc: 0.36),
                   signalRGBAStop(pal.accent3, alphaScale: isDark ? 0.11 : 0.07, loc: 0.68),
                   signalRGBAStop(pal.accent4, alphaScale: isDark ? 0.08 : 0.05, loc: 1)]
                : [signalRGBAStop(pal.accent, alphaScale: isDark ? 0.15 : 0.09, loc: 0),
                   signalRGBAStop(pal.accent2, alphaScale: isDark ? 0.10 : 0.065, loc: 0.56),
                   signalRGBAStop(pal.accent2, alphaScale: 0.012, loc: 1)]

            // Share a single silhouette clip pass for both the gradient wash and cost horizontal hatch bands.
            ctx.saveGState()
            ctx.addPath(silhouette)
            ctx.clip()
            if !silBounds.isNull && !silBounds.isEmpty {
                fillSignalVerticalGradient(in: ctx, rect: silBounds, startY: topPad, endY: baseY, stops: washStops, bands: 24)
            }
            if kind.isCost {
                drawCostHatchBands(in: ctx, size: size, topPad: topPad, baseY: baseY, usableH: usableH, pal: pal)
            }
            ctx.restoreGState()

            if kind.isCost {
                drawCostStipple(in: ctx, size: size, outerPoints: outerPoints, topPad: topPad, baseY: baseY, usableH: usableH, pal: pal)
            } else {
                drawTokenStipple(in: ctx, size: size, outerPoints: outerPoints, topPad: topPad, baseY: baseY, usableH: usableH, pal: pal)
            }

            let isoLayers = kind.isCost ? Array(ridge.layers.dropFirst().reversed()) : Array(ridge.layers.dropFirst().prefix(3).reversed())
            ctx.setLineWidth(kind.isCost ? 0.70 : 0.68)
            for layer in isoLayers where layer.points.count >= 2 {
                let strokeCG: CGColor
                if pal.isMulti {
                    let baseCG = layer.factor < 0.28 ? pal.accent4 : (layer.factor < 0.54 ? pal.accent3 : (layer.factor < 0.78 ? pal.accent2 : pal.accent))
                    let alpha = kind.isCost ? ((isDark ? 0.44 : 0.40) + 0.30 * layer.factor) : (isDark ? 0.62 : 0.56)
                    strokeCG = cgColorWithAlphaScale(baseCG, CGFloat(alpha))
                } else if layer.factor < 0.72 {
                    strokeCG = cgColorWithAlphaScale(pal.accent2, CGFloat(0.29 + 0.25 * max(0, min(1, layer.factor / 0.72))))
                } else {
                    let alpha = kind.isCost ? ((isDark ? 0.34 : 0.28) + 0.24 * layer.factor) : (isDark ? 0.50 : 0.42)
                    strokeCG = cgColorWithAlphaScale(pal.accent, CGFloat(alpha))
                }
                ctx.setStrokeColor(strokeCG)
                ctx.move(to: toPt(layer.points[0]))
                for pt in layer.points.dropFirst() { ctx.addLine(to: toPt(pt)) }
                ctx.strokePath()
            }

            var minCrestY = CGFloat.greatestFiniteMagnitude, maxCrestY = -CGFloat.greatestFiniteMagnitude
            for pt in mapped {
                if pt.y < minCrestY { minCrestY = pt.y }
                if pt.y > maxCrestY { maxCrestY = pt.y }
            }
            let crestBounds = CGRect(x: 0, y: minCrestY - 3, width: size.width, height: max(0, (maxCrestY - minCrestY) + 6))
                .intersection(canvasRect)

            if !crestBounds.isNull && !crestBounds.isEmpty {
                let glowMaxY = min(size.height, topPad + 0.65 * (baseY - topPad) + 3)
                let glowClip = crestBounds.intersection(CGRect(x: 0, y: 0, width: size.width, height: max(0, glowMaxY)))
                if !glowClip.isNull && !glowClip.isEmpty {
                    let glowStops = [
                        signalRGBAStop(pal.accent, alphaScale: isDark ? 0.26 : 0.13, loc: 0),
                        signalRGBAStop(pal.accent, alphaScale: 0, loc: 0.64),
                    ]
                    strokeSignalPolylineVerticalGradient(
                        in: ctx, points: mapped,
                        lineWidth: isDark ? (kind.isCost ? 4.5 : 3.8) : (kind.isCost ? 3.0 : 2.6),
                        clipRect: glowClip, startY: topPad, endY: baseY, stops: glowStops, bands: 12
                    )
                }
            }

            if isDark {
                ctx.setStrokeColor(cgColorWithAlphaScale(pal.inkPrimary, 0.21))
                ctx.setLineWidth(kind.isCost ? 2.0 : 1.8)
                ctx.move(to: mapped[0])
                for pt in mapped.dropFirst() { ctx.addLine(to: pt) }
                ctx.strokePath()
            }

            if !crestBounds.isNull && !crestBounds.isEmpty {
                let crestStops: [SignalRGBAStop] = pal.isMulti
                    ? [signalRGBAStop(pal.accent, loc: 0), signalRGBAStop(pal.accent2, loc: 0.40),
                       signalRGBAStop(pal.accent3, loc: 0.72), signalRGBAStop(pal.accent4, loc: 1)]
                    : [signalRGBAStop(pal.accent, loc: 0), signalRGBAStop(pal.inkPrimary, alphaScale: 0.88, loc: 0.57),
                       signalRGBAStop(pal.accent2, alphaScale: 0.81, loc: 1)]
                strokeSignalPolylineVerticalGradient(
                    in: ctx, points: mapped, lineWidth: kind.isCost ? 1.15 : 1.05,
                    clipRect: crestBounds, startY: topPad, endY: baseY, stops: crestStops, bands: 16
                )
            }
        }

        ctx.setFillColor(pal.hairlineStrong)
        ctx.fill(CGRect(x: 0, y: baseY, width: size.width, height: 0.85))
    }

    /// Draws the 4-band horizontal hatch stripes directly as axis-aligned rects inside the already-clipped silhouette.
    private static func drawCostHatchBands(in ctx: CGContext, size: CGSize, topPad: CGFloat, baseY: CGFloat, usableH: CGFloat, pal: StaticPalette) {
        let isDark = pal.isDark
        let estRowsPerBand = max(4, Int((baseY - topPad) / (3.6 * 4.0)) + 2)
        let estPerRow = max(4, Int(size.width / 8.7) + 2)
        var bandRects: [[CGRect]] = (0..<4).map { _ in
            var arr: [CGRect] = []
            arr.reserveCapacity(estRowsPerBand * estPerRow)
            return arr
        }
        var sy = topPad + 1, rowIdx = 0
        while sy < baseY - 2 {
            let bi = min(3, max(0, Int(Double(max(0, min(1, (baseY - sy) / usableH))) * 4.0)))
            let ry = sy - 0.325
            var x = -CGFloat((rowIdx * 3) % 7) * 1.1
            while x < size.width {
                let x0 = max(0, x), x1 = min(size.width, x + 5.5)
                if x1 > x0 { bandRects[bi].append(CGRect(x: x0, y: ry, width: x1 - x0, height: 0.65)) }
                x += 8.7
            }
            sy += 3.6
            rowIdx += 1
        }
        let colors: [CGColor] = pal.isMulti
            ? [cgColorWithAlphaScale(pal.accent4, isDark ? 0.22 : 0.16), cgColorWithAlphaScale(pal.accent3, isDark ? 0.24 : 0.18),
               cgColorWithAlphaScale(pal.accent2, isDark ? 0.22 : 0.16), cgColorWithAlphaScale(pal.accent, isDark ? 0.26 : 0.18)]
            : [cgColorWithAlphaScale(pal.accent2, isDark ? 0.14 : 0.11), cgColorWithAlphaScale(pal.accent2, isDark ? 0.19 : 0.15),
               cgColorWithAlphaScale(pal.inkPrimary, 0.098), cgColorWithAlphaScale(pal.accent, isDark ? 0.22 : 0.16)]
        for i in 0..<4 where !bandRects[i].isEmpty {
            ctx.setFillColor(colors[i])
            ctx.fill(bandRects[i])
        }
    }

    private static func drawCostStipple(in ctx: CGContext, size: CGSize, outerPoints: [Point2D], topPad: CGFloat, baseY: CGFloat, usableH: CGFloat, pal: StaticPalette) {
        let isDark = pal.isDark
        let step: CGFloat = 2.3, cols = Int(ceil(size.width / step)), rows = Int((baseY - topPad + 4) / step)
        var peak: [CGRect] = [], dense: [CGRect] = [], midLow: [CGRect] = [], valley: [CGRect] = []
        peak.reserveCapacity(256)
        dense.reserveCapacity(512)
        valley.reserveCapacity(1024)
        if pal.isMulti { midLow.reserveCapacity(512) }

        let stepD = Double(step)
        let invWidth = 1.0 / Double(max(1, size.width))
        let lastSegIdx = max(0, outerPoints.count - 2)
        var segIdx = 0
        for ix in 0...cols {
            let px = CGFloat(ix) * step
            let crestNorm = sampleMonotonicCrestY(outerPoints, nx: Double(px) * invWidth, segIdx: &segIdx, lastSegIdx: lastSegIdx)
            guard crestNorm > 0.025 else { continue }
            let crestY = baseY - CGFloat(crestNorm) * usableH
            let r0 = max(0, Int((crestY - topPad - 3) / step)), r1 = min(rows, Int((baseY - topPad) / step))
            guard r0 <= r1 else { continue }
            for iy in r0...r1 {
                let h = stippleHash(ix, iy)
                let jx: Double = Double(h & 0xFF) / 255.0 - 0.5
                let jy: Double = Double((h >> 8) & 0xFF) / 255.0 - 0.5
                let gx: CGFloat = px + CGFloat(jx * stepD * 0.92)
                let gy: CGFloat = topPad + CGFloat(iy) * step + CGFloat(jy * stepD * 0.92)
                let sz: CGFloat = ((h >> 26) & 1 == 0) ? 1.0 : 1.3
                guard gx >= 0, gx + sz <= size.width, gy <= baseY - 1 else { continue }
                let dist = gy - crestY
                let prob = dist < 0 ? (crestNorm > 0.35 ? max(0, (1.0 - Double(-dist) / 3.4) * 0.34 * crestNorm) : 0)
                    : min(0.90, exp(-Double(dist) / (17.0 + 20.0 * crestNorm)) * (0.40 + 0.56 * crestNorm))
                guard Double((h >> 16) & 0x3FF) / 1023.0 < prob else { continue }
                let r = CGRect(x: gx, y: gy, width: sz, height: sz)
                if pal.isMulti {
                    let elev = Double(max(0, min(1, (baseY - gy) / usableH)))
                    if elev >= 0.72 { peak.append(r) } else if elev >= 0.48 { dense.append(r) } else if elev >= 0.24 { midLow.append(r) } else { valley.append(r) }
                } else {
                    if dist >= -2 && dist < 10 && crestNorm >= 0.70 { peak.append(r) } else if dist >= 0 && dist < 13 { dense.append(r) } else { valley.append(r) }
                }
            }
        }
        if !valley.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.isMulti ? pal.accent4 : pal.accent2, isDark ? 0.56 : 0.48)); ctx.fill(valley) }
        if !midLow.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.accent3, isDark ? 0.64 : 0.56)); ctx.fill(midLow) }
        if !dense.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.isMulti ? pal.accent2 : pal.inkPrimary, isDark ? 0.68 : 0.60)); ctx.fill(dense) }
        if !peak.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.accent, isDark ? 0.88 : 0.80)); ctx.fill(peak) }
    }

    private static func drawTokenStipple(in ctx: CGContext, size: CGSize, outerPoints: [Point2D], topPad: CGFloat, baseY: CGFloat, usableH: CGFloat, pal: StaticPalette) {
        let isDark = pal.isDark
        let cell: CGFloat = 2.5, cols = max(1, Int((size.width / cell).rounded())), stepX = size.width / CGFloat(cols), rows = Int((baseY - topPad + 2) / cell)
        var low: [CGRect] = [], midLow: [CGRect] = [], mid: [CGRect] = [], peak: [CGRect] = []
        low.reserveCapacity(1024)
        mid.reserveCapacity(512)
        peak.reserveCapacity(256)
        if pal.isMulti { midLow.reserveCapacity(512) }

        let invWidth = 1.0 / Double(max(1, size.width))
        let lastSegIdx = max(0, outerPoints.count - 2)
        var segIdx = 0
        for ix in 0..<cols {
            let px = (CGFloat(ix) + 0.5) * stepX
            let crestNorm = sampleMonotonicCrestY(outerPoints, nx: Double(px) * invWidth, segIdx: &segIdx, lastSegIdx: lastSegIdx)
            guard crestNorm > 0.02 else { continue }
            let crestY = baseY - CGFloat(crestNorm) * usableH, localSpan = max(1.0, baseY - crestY)
            let r0 = max(0, Int((crestY - topPad - 1.5) / cell)), r1 = min(rows, Int((baseY - topPad - 1.0) / cell))
            guard r0 <= r1 else { continue }
            for iy in r0...r1 {
                let py = topPad + CGFloat(iy) * cell
                guard py >= crestY - 0.6, py <= baseY - 1.0 else { continue }
                let elev = Double((baseY - py) / usableH), relH = min(1.0, max(0.0, Double((baseY - py) / localSpan))), h = stippleHash(ix, iy, 53)
                let th = 0.64 * bayer4x4Matrix[((iy & 3) << 2) | (ix & 3)] + 0.36 * (Double(h & 0x3FF) / 1023.0)
                let boost = exp(-max(0.0, Double(py - crestY)) / (14.0 + 16.0 * crestNorm))
                guard th < min(0.92, 0.14 + 0.34 * relH + 0.44 * boost * (0.45 + 0.55 * crestNorm)) else { continue }
                let dx = px + (CGFloat((h >> 10) & 0x3F) / 63.0 - 0.5) * 0.52, dy = py + (CGFloat((h >> 16) & 0x3F) / 63.0 - 0.5) * 0.52
                guard dx >= 0.6, dx <= size.width - 0.6, dy <= baseY - 1.0 else { continue }
                if elev >= 0.78 {
                    if (iy & 1) == 0 && ((h >> 22) & 3) == 0 {
                        peak.append(CGRect(x: max(0, min(size.width - 2.5, dx - 1.2)), y: dy - 0.42, width: 2.5, height: 0.85))
                    } else {
                        peak.append(.centered(at: CGPoint(x: dx, y: dy), size: ((h >> 24) & 1 == 0) ? 1.15 : 1.35))
                    }
                } else if pal.isMulti {
                    let r = CGRect.centered(at: CGPoint(x: dx, y: dy), size: relH > 0.55 ? 1.15 : 0.95)
                    if elev >= 0.52 { mid.append(r) } else if elev >= 0.26 { midLow.append(r) } else { low.append(r) }
                } else if elev < 0.48 {
                    low.append(.centered(at: CGPoint(x: dx, y: dy), size: relH > 0.52 ? 1.1 : (relH > 0.25 ? 0.95 : 0.85)))
                } else if relH > 0.72 && (iy & 1) == 0 && ((h >> 22) & 3) == 0 {
                    mid.append(CGRect(x: max(0, min(size.width - 2.2, dx - 1.1)), y: dy - 0.38, width: 2.2, height: 0.75))
                } else {
                    mid.append(.centered(at: CGPoint(x: dx, y: dy), size: relH > 0.58 ? 1.18 : 1.02))
                }
            }
        }
        if !low.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.isMulti ? pal.accent4 : pal.accent2, isDark ? 0.60 : 0.52)); ctx.fill(low) }
        if !midLow.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.accent3, isDark ? 0.68 : 0.58)); ctx.fill(midLow) }
        if !mid.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(pal.isMulti ? pal.accent2 : pal.inkPrimary, isDark ? 0.68 : 0.60)); ctx.fill(mid) }
        if !peak.isEmpty {
            if isDark {
                // Every peak rect has min(w, h) <= 1.35 < 2.2, so a 2.2pt miter stroke around r
                // has exact outer bounds r.insetBy(dx: -1.1, dy: -1.1). Filling inside a bounded
                // transparency layer preserves uniform non-accumulating 0.24 alpha on overlaps
                // while hitting CoreGraphics' fast batch-rect blitter instead of CPU stroke expansion.
                var glowRects: [CGRect] = []
                glowRects.reserveCapacity(peak.count)
                var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
                var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
                for r in peak {
                    let g = r.insetBy(dx: -1.1, dy: -1.1)
                    glowRects.append(g)
                    if g.minX < minX { minX = g.minX }
                    if g.minY < minY { minY = g.minY }
                    if g.maxX > maxX { maxX = g.maxX }
                    if g.maxY > maxY { maxY = g.maxY }
                }
                let glowBounds = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
                    .intersection(CGRect(origin: .zero, size: size))
                if !glowBounds.isNull && !glowBounds.isEmpty {
                    ctx.saveGState()
                    ctx.setAlpha(0.24)
                    ctx.beginTransparencyLayer(in: glowBounds, auxiliaryInfo: nil)
                    ctx.setFillColor(pal.accent)
                    ctx.fill(glowRects)
                    ctx.endTransparencyLayer()
                    ctx.restoreGState()
                }
            }
            ctx.setFillColor(cgColorWithAlphaScale(pal.accent, isDark ? 0.96 : 0.92))
            ctx.fill(peak)
        }
    }

    fileprivate static func drawFocusedSubPlot(
        in ctx: CGContext,
        size: CGSize,
        kind: SignalPlotKind,
        baseMaxValue: Double,
        fRidge: TopographicRidgeResult,
        focusColor: Color,
        theme: AGYTheme
    ) {
        let topPad = kind.topPad, baseY = size.height - 1, usableH = max(20, baseY - topPad), isDark = theme.isDark
        guard baseMaxValue > 0 else { return }
        let accentCG = resolveCGColor(focusColor, isDark: isDark)
        guard fRidge.maxValue > 0, let fOuter = fRidge.layers.first, fOuter.points.count >= 2 else {
            // Explicit zero-elevation baseline in accent so all-zero focused Cost/Tokens series
            // render cleanly at y = 0 rather than vanishing ambiguously.
            ctx.setStrokeColor(cgColorWithAlphaScale(accentCG, isDark ? 0.72 : 0.65))
            ctx.setLineWidth(1.1)
            ctx.move(to: CGPoint(x: 0, y: baseY))
            ctx.addLine(to: CGPoint(x: size.width, y: baseY))
            ctx.strokePath()
            return
        }
        let scale = min(1.0, fRidge.maxValue / baseMaxValue)
        func toPt(_ p: Point2D) -> CGPoint { CGPoint(x: CGFloat(p.x) * size.width, y: baseY - CGFloat(p.y * scale) * usableH) }
        let mapped = fOuter.points.map(toPt)

        let area = CGMutablePath()
        if let first = mapped.first, let last = mapped.last {
            area.move(to: CGPoint(x: first.x, y: baseY))
            for pt in mapped { area.addLine(to: pt) }
            area.addLine(to: CGPoint(x: last.x, y: baseY))
            area.closeSubpath()
        }
        let areaBounds = area.boundingBoxOfPath.intersection(CGRect(origin: .zero, size: size))
        if !areaBounds.isNull && !areaBounds.isEmpty {
            let areaStops = [
                signalRGBAStop(accentCG, alphaScale: isDark ? 0.28 : 0.20, loc: 0),
                signalRGBAStop(accentCG, alphaScale: 0.028, loc: 1),
            ]
            ctx.saveGState()
            ctx.addPath(area)
            ctx.clip()
            fillSignalVerticalGradient(in: ctx, rect: areaBounds, startY: topPad, endY: baseY, stops: areaStops, bands: 20)
            ctx.restoreGState()
        }

        if !kind.isCost {
            var dots: [CGRect] = []
            dots.reserveCapacity(512)
            let step: CGFloat = 3.2, cols = max(1, Int((size.width / step).rounded())), stepX = size.width / CGFloat(cols), rows = Int((baseY - topPad) / step)
            let invWidth = 1.0 / Double(max(1, size.width))
            let pts = fOuter.points
            let lastSegIdx = max(0, pts.count - 2)
            var segIdx = 0
            for ix in 0..<cols {
                let px = (CGFloat(ix) + 0.5) * stepX
                let rawNorm = sampleMonotonicCrestY(pts, nx: Double(px) * invWidth, segIdx: &segIdx, lastSegIdx: lastSegIdx)
                let cNorm = rawNorm * scale
                guard cNorm > 0.015 else { continue }
                let cy = baseY - CGFloat(cNorm) * usableH, r0 = max(0, Int((cy - topPad) / step)), r1 = min(rows, Int((baseY - topPad - 1) / step))
                guard r0 <= r1 else { continue }
                for iy in r0...r1 {
                    let py = topPad + CGFloat(iy) * step
                    guard py >= cy else { continue }
                    if bayer4x4Matrix[((iy & 3) << 2) | (ix & 3)] < 0.25 + 0.55 * Double((baseY - py) / max(1.0, baseY - cy)) {
                        dots.append(.centered(at: CGPoint(x: px, y: py), size: 1.1))
                    }
                }
            }
            if !dots.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(accentCG, isDark ? 0.64 : 0.54))
                ctx.fill(dots)
            }
        }

        ctx.setLineWidth(kind.isCost ? 0.7 : 0.55)
        for sub in fRidge.layers.dropFirst() where sub.points.count >= 2 {
            ctx.setStrokeColor(cgColorWithAlphaScale(accentCG, CGFloat(0.34 * sub.factor)))
            ctx.move(to: toPt(sub.points[0]))
            for pt in sub.points.dropFirst() { ctx.addLine(to: toPt(pt)) }
            ctx.strokePath()
        }

        let crest = CGMutablePath()
        crest.addLines(between: mapped)
        if isDark {
            ctx.setStrokeColor(cgColorWithAlphaScale(accentCG, 0.31))
            ctx.setLineWidth(3.7)
            ctx.addPath(crest)
            ctx.strokePath()
        }
        ctx.setStrokeColor(accentCG)
        ctx.setLineWidth(kind.isCost ? 1.4 : 1.3)
        ctx.addPath(crest)
        ctx.strokePath()
    }
}

private struct SignalPlotStaticArtwork: View, Equatable {
    let kind: SignalPlotKind
    let dailyKeyBits: [UInt64]
    let avgValue: Double
    let ridge: TopographicRidgeResult
    let width: CGFloat
    let height: CGFloat

    @Environment(\.agyTheme) private var theme

    static func == (lhs: SignalPlotStaticArtwork, rhs: SignalPlotStaticArtwork) -> Bool {
        lhs.kind == rhs.kind
            && lhs.dailyKeyBits == rhs.dailyKeyBits
            && InstrumentMath.canonicalPositiveDoubleBits(lhs.avgValue) == InstrumentMath.canonicalPositiveDoubleBits(rhs.avgValue)
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }

    var body: some View {
        let keyInts: [Int] = {
            var out: [Int] = [kind.isCost ? 0 : 1]
            out.reserveCapacity(3 + dailyKeyBits.count * 2)
            InstrumentMath.appendCanonicalDoubleBits(avgValue, into: &out)
            for bits in dailyKeyBits {
                out.append(Int(truncatingIfNeeded: bits & 0xFFFF_FFFF))
                out.append(Int(truncatingIfNeeded: (bits >> 32) & 0xFFFF_FFFF))
            }
            return out
        }()
        let artKey = TelemetryArtKey("signalPlot", ints: keyInts, theme: theme.cacheKey)
        let currentTheme = theme
        CachedCGTelemetryArtwork(key: artKey, width: width, height: height) { ctx, size in
            TopographicSignalPlot.drawStaticPlot(in: ctx, size: size, kind: kind, ridge: ridge, avgValue: avgValue, theme: currentTheme)
        }
    }
}

private struct SignalPlotFocusedLayer: View {
    let staticArtwork: SignalPlotStaticArtwork
    let inputs: SignalOverlayInputs
    let width: CGFloat
    let height: CGFloat
    let focusCache: SignalPlotFocusCache
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedTarget: ModelFocusTarget? = inputs.usesObservable
            ? (isStaticRender ? inputs.staticFocusedModelId.map(ModelFocusTarget.single) : focusObservable.focusedTarget)
            : inputs.staticFocusedModelId.map(ModelFocusTarget.single)
        let focusedSnapshot = effectiveFocusedTarget.map { focusCache.snapshot(for: $0, inputs: inputs) }
        let currentTheme = theme

        ZStack {
            staticArtwork
                .equatable()
                .opacity(effectiveFocusedTarget != nil ? 0.24 : 1.0)
                .allowsHitTesting(false)

            if let snap = focusedSnapshot {
                let focusedSources = inputs.focusSources(for: snap.target)
                let focusColor = currentTheme.bucketColor(id: snap.target.rowId, sources: focusedSources, focused: true, anyFocused: true)
                let focusInts: [Int] = {
                    var out: [Int] = [
                        AGYTheme.bucketStyleRevision,
                        AGYTheme.sourceMask(focusedSources),
                        inputs.kind.isCost ? 0 : 1,
                    ]
                    out.reserveCapacity(5 + snap.focusedKeyBits.count * 2)
                    InstrumentMath.appendCanonicalDoubleBits(inputs.ridge.maxValue, into: &out)
                    for bits in snap.focusedKeyBits {
                        out.append(Int(truncatingIfNeeded: bits & 0xFFFF_FFFF))
                        out.append(Int(truncatingIfNeeded: (bits >> 32) & 0xFFFF_FFFF))
                    }
                    return out
                }()
                let focusArtKey = TelemetryArtKey(
                    "signalPlotFocus",
                    ints: focusInts,
                    strings: [snap.target.cacheKeyString],
                    theme: currentTheme.cacheKey
                )
                CachedCGTelemetryArtwork(key: focusArtKey, width: width, height: height) { ctx, size in
                    TopographicSignalPlot.drawFocusedSubPlot(
                        in: ctx,
                        size: size,
                        kind: inputs.kind,
                        baseMaxValue: inputs.ridge.maxValue,
                        fRidge: snap.focusedRidge,
                        focusColor: focusColor,
                        theme: currentTheme
                    )
                }
                .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Signal Plot Header Readout (DirectHeaderBadgeView, zero SwiftUI hover invalidation)

private enum SignalHeaderResting: Hashable {
    case pinned(text: String, cliffs: Int)
    case isolated(code: String)
    case summary(avg: String, max: String)
}

private struct SignalHoverHeaderText {
    let main: String
    let cliff: String?
}

/// Shared hover/pinned header readout text (identical formatting to the legacy SwiftUI header).
/// Day-aggregate `cacheCliffs` cannot be attributed to an individual focused model/bucket, so
/// `CLIFF` is suppressed whenever `isFocused == true`.
private func signalHeaderText(
    kind: SignalPlotKind,
    day: Int,
    pinned: Bool,
    isFocused: Bool,
    activeValues: [Double],
    dayTopCode: [String?],
    dayCacheHit: [Int?],
    dayCacheCliffs: [Int]
) -> SignalHoverHeaderText {
    let idx = day - 1
    let val = (idx >= 0 && idx < activeValues.count) ? activeValues[idx] : 0
    let formatted = kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased()
    let hit: Int? = (idx >= 0 && idx < dayCacheHit.count) ? dayCacheHit[idx] : nil
    let top: String? = (idx >= 0 && idx < dayTopCode.count) ? dayTopCode[idx] : nil
    let suffix = (!kind.isCost ? hit.map { " · HIT \($0)%" } : nil) ?? top.map { " · \($0)" } ?? ""
    let cliffs = (!kind.isCost && !isFocused && idx >= 0 && idx < dayCacheCliffs.count) ? dayCacheCliffs[idx] : 0
    return SignalHoverHeaderText(
        main: String(format: "%@D%02d · %@%@", pinned ? "◆ " : "", day, formatted, suffix),
        cliff: cliffs > 0 ? "· CLIFF \(cliffs)" : nil
    )
}

/// Memoizes the resting header badge + a stable slot width (max of resting and every hover readout)
/// so swapping badges via `DirectHeaderBadgeChannel` never changes `PlateHeaderRow` layout.
@MainActor
private final class SignalHeaderBadgeMemo {
    private struct Key: Hashable {
        let resting: SignalHeaderResting
        let theme: AGYTheme.CacheKey
        let dataDigest: UInt64
        let focusedId: String?
    }
    private var key: Key?
    private var badge: CGRasterizedBadge?
    private var slotWidth: CGFloat = 0

    func resolve(
        resting: SignalHeaderResting,
        theme: AGYTheme,
        dataDigest: UInt64,
        focusedId: String?,
        build: () -> (badge: CGRasterizedBadge?, slotWidth: CGFloat)
    ) -> (badge: CGRasterizedBadge?, slotWidth: CGFloat) {
        let next = Key(resting: resting, theme: theme.cacheKey, dataDigest: dataDigest, focusedId: focusedId)
        if next == key { return (badge, slotWidth) }
        let built = build()
        key = next
        badge = built.badge
        slotWidth = built.slotWidth
        return built
    }
}

private struct SignalPlotHeaderTrailing: View {
    let inputs: SignalOverlayInputs
    let avgText: String
    let maxText: String
    let focusCache: SignalPlotFocusCache
    let headerChannel: DirectHeaderBadgeChannel
    let badgeMemo: SignalHeaderBadgeMemo
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedTarget: ModelFocusTarget? = inputs.usesObservable
            ? (isStaticRender ? inputs.staticFocusedModelId.map(ModelFocusTarget.single) : focusObservable.focusedTarget)
            : inputs.staticFocusedModelId.map(ModelFocusTarget.single)
        let focusedSnap = effectiveFocusedTarget.map { focusCache.snapshot(for: $0, inputs: inputs) }
        let isFocused = (focusedSnap != nil)
        let activeValues = focusedSnap?.activeValues ?? inputs.totalVals
        let dayTopCode = focusedSnap?.dayTopCode ?? inputs.baseTopCode
        let dayCacheHit = focusedSnap?.dayCacheHit ?? inputs.baseCacheHit
        let focusAccent: Color = focusedSnap.map {
            theme.bucketColor(id: $0.target.rowId, sources: inputs.focusSources(for: $0.target), focused: true, anyFocused: true)
        } ?? theme.accent
        let resting: SignalHeaderResting = {
            if let day = inputs.selectedDay, day >= 1, day <= inputs.daysInMonth {
                let t = signalHeaderText(kind: inputs.kind, day: day, pinned: true, isFocused: isFocused, activeValues: activeValues, dayTopCode: dayTopCode, dayCacheHit: dayCacheHit, dayCacheCliffs: inputs.dayCacheCliffs)
                let cliffs = (!inputs.kind.isCost && !isFocused) ? inputs.dayCacheCliffs[day - 1] : 0
                return .pinned(text: t.main, cliffs: cliffs)
            } else if let code = focusedSnap?.focusedCode {
                return .isolated(code: code)
            }
            return .summary(avg: "\(String(format: loc("avgFmt"), avgText))/D", max: "· \(String(format: loc("maxFmt"), maxText))")
        }()

        if isStaticRender {
            fallback(resting, accent: focusAccent)
        } else {
            let resolved = badgeMemo.resolve(resting: resting, theme: theme, dataDigest: inputs.dataDigest, focusedId: effectiveFocusedTarget?.cacheKeyString) {
                buildResting(resting, accent: focusAccent, isFocused: isFocused, activeValues: activeValues, dayTopCode: dayTopCode, dayCacheHit: dayCacheHit)
            }
            DirectHeaderBadgeView(channel: headerChannel, restingBadge: resolved.badge, height: 12) {
                fallback(resting, accent: focusAccent)
            }
            .frame(width: resolved.slotWidth, height: 12, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func fallback(_ resting: SignalHeaderResting, accent: Color) -> some View {
        Group {
            switch resting {
            case .pinned(let text, let cliffs):
                HStack(spacing: 3) {
                    monoText(text, 8, weight: .semibold, color: accent, tabular: true).lineLimit(1)
                    if cliffs > 0 {
                        monoText("· CLIFF \(cliffs)", 8, weight: .semibold, color: theme.signalAmber, tabular: true).lineLimit(1)
                    }
                }
            case .isolated(let code):
                monoText("\(code) · ISOLATED", 8, weight: .semibold, color: accent).lineLimit(1)
            case .summary(let avg, let max):
                HStack(spacing: 3) {
                    monoText(avg, 8, color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(theme.isDark ? 0.90 : 0.86), tabular: true).lineLimit(1)
                    monoText(max, 8, color: theme.inkMuted, tabular: true).lineLimit(1)
                }
            }
        }
        .frame(height: 12)
    }

    private func buildResting(
        _ resting: SignalHeaderResting,
        accent: Color,
        isFocused: Bool,
        activeValues: [Double],
        dayTopCode: [String?],
        dayCacheHit: [Int?]
    ) -> (badge: CGRasterizedBadge?, slotWidth: CGFloat) {
        let isDark = theme.isDark
        let accentCG = resolveCGColor(accent, isDark: isDark)
        let runs: [CGBadgeTextRun]
        switch resting {
        case .pinned(let text, let cliffs):
            var r = [CGBadgeTextRun(text, size: 8, weight: .semibold, color: accentCG, tabular: true)]
            if cliffs > 0 {
                r.append(CGBadgeTextRun("· CLIFF \(cliffs)", size: 8, weight: .semibold, color: resolveCGColor(theme.signalAmber, isDark: isDark), tabular: true))
            }
            runs = r
        case .isolated(let code):
            runs = [CGBadgeTextRun("\(code) · ISOLATED", size: 8, weight: .semibold, color: accentCG, tabular: false)]
        case .summary(let avg, let max):
            let avgCol = (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(theme.isDark ? 0.90 : 0.86)
            runs = [
                CGBadgeTextRun(avg, size: 8, weight: .regular, color: resolveCGColor(avgCol, isDark: isDark), tabular: true),
                CGBadgeTextRun(max, size: 8, weight: .regular, color: resolveCGColor(theme.inkMuted, isDark: isDark), tabular: true),
            ]
        }
        let badge = rasterizeCGMonoLineBadge(runs: runs, spacing: 3, height: 12, scale: 2.0)
        let restingMeasured = runs.enumerated().reduce(CGFloat(0)) { acc, e in
            acc + measureCGMonoText(e.element.text, size: 8, weight: e.element.weight).width + (e.offset > 0 ? 3 : 0)
        }
        var widest = max(badge?.size.width ?? 0, restingMeasured)
        // Widest hover readout across the month keeps the slot width stable during sweeps.
        let mainW8 = measureCGMonoText("0", size: 8, weight: .semibold).width
        for day in 1...max(1, inputs.daysInMonth) where day <= inputs.daysInMonth {
            let t = signalHeaderText(kind: inputs.kind, day: day, pinned: false, isFocused: isFocused, activeValues: activeValues, dayTopCode: dayTopCode, dayCacheHit: dayCacheHit, dayCacheCliffs: inputs.dayCacheCliffs)
            var w = CGFloat(t.main.count) * mainW8
            if let c = t.cliff { w += 3 + CGFloat(c.count) * mainW8 }
            widest = max(widest, w)
        }
        return (badge, ceil(widest) + 2)
    }
}

// MARK: - Single-Source CoreGraphics Overlay Geometry & Static Rendering

private struct SignalHUDLayout {
    let l1: String, l2: String
    let l1Color: CGColor, l2Color: CGColor
    let tagX: CGFloat, refY: CGFloat, right: Bool
    let backdrop: CGRect?
    let bounds: CGRect
}

private func layoutSignalHUD(
    l1: String, l2: String, l1Color: CGColor, l2Color: CGColor,
    right: Bool, refX: CGFloat, refY: CGFloat, gap: CGFloat, withBackdrop: Bool,
    isCost: Bool, plotMinX: CGFloat, plotMaxX: CGFloat
) -> SignalHUDLayout {
    let s1 = measureCGMonoText(l1, size: 8, weight: .semibold), s2 = measureCGMonoText(l2, size: 6.8, weight: .regular)
    let w = max(s1.width, s2.width)
    let pad: CGFloat = (isCost && !withBackdrop) ? 2 : 5, minX = plotMinX + pad, maxX = plotMaxX - pad
    let rightLimit = max(minX, maxX - w)
    let leftLimit = min(maxX, minX + w)
    let tagX = right ? min(rightLimit, max(minX, refX + gap)) : max(leftLimit, min(maxX, refX - gap))
    var backdrop: CGRect?
    if !isCost || withBackdrop {
        let mw = w + 6
        let rawMX = right ? (tagX - 3) : (tagX - mw + 3)
        let maxMX = max(plotMinX + 2, plotMaxX - 2 - mw)
        let mx = min(max(plotMinX + 2, rawMX), maxMX)
        backdrop = CGRect(x: mx, y: refY - s1.height * 0.5 - 1, width: mw, height: s1.height + s2.height + 3)
    }
    let t1 = CGRect(x: right ? tagX : tagX - s1.width, y: refY - s1.height * 0.5, width: s1.width, height: s1.height)
    let t2 = CGRect(x: right ? tagX : tagX - s2.width, y: refY + 8.8 - s2.height * 0.5, width: s2.width, height: s2.height)
    var b = t1.union(t2)
    if let bd = backdrop { b = b.union(bd) }
    return SignalHUDLayout(l1: l1, l2: l2, l1Color: l1Color, l2Color: l2Color, tagX: tagX, refY: refY, right: right,
                           backdrop: backdrop, bounds: b.insetBy(dx: -1.5, dy: -1.5))
}

private func drawSignalHUD(_ h: SignalHUDLayout, in ctx: CGContext, backdropColor: CGColor) {
    if let bd = h.backdrop {
        ctx.setFillColor(backdropColor)
        ctx.fill(bd)
    }
    let anchor: UnitPoint = h.right ? .leading : .trailing
    drawCGMonoText(in: ctx, text: h.l1, size: 8, weight: .semibold, color: h.l1Color, at: CGPoint(x: h.tagX, y: h.refY), anchor: anchor)
    drawCGMonoText(in: ctx, text: h.l2, size: 6.8, weight: .regular, color: h.l2Color, at: CGPoint(x: h.tagX, y: h.refY + 8.8), anchor: anchor)
}

private func signalDiamondCGPath(at c: CGPoint, radius r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: c.x, y: c.y - r))
    p.addLine(to: CGPoint(x: c.x + r, y: c.y))
    p.addLine(to: CGPoint(x: c.x, y: c.y + r))
    p.addLine(to: CGPoint(x: c.x - r, y: c.y))
    p.closeSubpath()
    return p
}

private func signalReticleCGPath(center: CGPoint, radius: CGFloat, arm: CGFloat) -> CGPath {
    var p = Path()
    p.addCornerReticle(center: center, radius: radius, arm: arm)
    return p.cgPath
}

private func signalPlotPoint(_ p: Point2D, kind: SignalPlotKind, size: CGSize) -> CGPoint {
    let plotW = max(1, size.width - 2 * signalOverlayBleedX)
    let baseY = size.height - 1
    let usableH = max(20, baseY - kind.topPad)
    return CGPoint(x: signalOverlayBleedX + CGFloat(p.x) * plotW, y: baseY - CGFloat(p.y) * usableH)
}

private func signalAnchorFor(
    day: Int,
    inputs: SignalOverlayInputs,
    snapshot: SignalPlotFocusedSnapshot?
) -> Point2D {
    let idx = day - 1, ridge = inputs.ridge, count = max(1, inputs.daysInMonth)
    if let fRidge = snapshot?.focusedRidge {
        return ModelFocusMatcher.focusedDayAnchor(
            day: day,
            daysInMonth: count,
            baseMaxValue: inputs.maxValue,
            focusedRidge: fRidge
        )
    } else if idx >= 0, idx < ridge.dayAnchors.count {
        return ridge.dayAnchors[idx]
    }
    let nx = InstrumentMath.normalizedDayX(day: day, daysInMonth: count)
    return Point2D(x: nx, y: sampleRidgeCrestNormY(outerPoints: ridge.layers.first?.points ?? [], at: nx))
}

private struct SignalOverlayPalette {
    let isDark: Bool
    let accent, canvas, inkSecondary, inkMuted, signalAmber, backdrop: CGColor

    static let fallback = SignalOverlayPalette(
        isDark: true,
        accent: CGColor(gray: 1, alpha: 1),
        canvas: CGColor(gray: 0, alpha: 1),
        inkSecondary: CGColor(gray: 0.7, alpha: 1),
        inkMuted: CGColor(gray: 0.5, alpha: 1),
        signalAmber: CGColor(red: 1, green: 0.7, blue: 0, alpha: 1),
        backdrop: CGColor(gray: 0, alpha: 0.85)
    )

    init(_ theme: AGYTheme, accentOverride: Color? = nil) {
        let dark = theme.isDark
        let cv = resolveCGColor(theme.canvas, isDark: dark)
        self.isDark = dark
        self.accent = resolveCGColor(accentOverride ?? theme.accent, isDark: dark)
        self.canvas = cv
        self.inkSecondary = resolveCGColor(theme.inkSecondary, isDark: dark)
        self.inkMuted = resolveCGColor(theme.inkMuted, isDark: dark)
        self.signalAmber = resolveCGColor(theme.signalAmber, isDark: dark)
        self.backdrop = cgColorWithAlphaScale(cv, 0.85)
    }

    private init(isDark: Bool, accent: CGColor, canvas: CGColor, inkSecondary: CGColor, inkMuted: CGColor, signalAmber: CGColor, backdrop: CGColor) {
        self.isDark = isDark; self.accent = accent; self.canvas = canvas
        self.inkSecondary = inkSecondary; self.inkMuted = inkMuted
        self.signalAmber = signalAmber; self.backdrop = backdrop
    }
}

private struct SignalSelectedDaySpec {
    let day: Int
    let point: CGPoint
    let baseY: CGFloat
    let hud: SignalHUDLayout
    let palette: SignalOverlayPalette
}

private struct SignalRestingPeakSpec {
    let point: CGPoint
    let baseY: CGFloat
    let radius: CGFloat
    let leaderPts: [CGPoint]
    let hud: SignalHUDLayout
    let bbox: CGRect
    let palette: SignalOverlayPalette
}

private func makeSignalSelectedDaySpec(
    size: CGSize, inputs: SignalOverlayInputs, snapshot: SignalPlotFocusedSnapshot?, palette: SignalOverlayPalette
) -> SignalSelectedDaySpec? {
    let count = max(1, inputs.daysInMonth)
    guard let sel = inputs.selectedDay, (1...count).contains(sel) else { return nil }
    let plotMinX = signalOverlayBleedX, plotMaxX = plotMinX + max(1, size.width - 2 * signalOverlayBleedX)
    let by = size.height - 1, kind = inputs.kind
    let sAnchor = signalAnchorFor(day: sel, inputs: inputs, snapshot: snapshot)
    let sPt = signalPlotPoint(sAnchor, kind: kind, size: size)
    let values = snapshot?.activeValues ?? inputs.totalVals
    let hits = snapshot?.dayCacheHit ?? inputs.baseCacheHit
    let idx = sel - 1, val = (idx >= 0 && idx < values.count) ? values[idx] : 0
    let valStr = kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased()
    let l1 = String(format: "◆ D%02d  %@", sel, valStr)
    let hit: Int? = (idx >= 0 && idx < hits.count) ? hits[idx] : nil
    let l2: String = {
        if !kind.isCost, let h = hit {
            return String(format: "HIT %d%%  PIN", h)
        }
        if let code = snapshot?.focusedCode {
            return String(format: "%@  Y%.2f  PIN", code, sAnchor.y)
        }
        return String(format: "X%.2f  Y%.2f", sAnchor.x, sAnchor.y)
    }()
    let hud = layoutSignalHUD(
        l1: l1, l2: l2, l1Color: palette.accent, l2Color: palette.inkMuted, right: sAnchor.x < 0.62,
        refX: sPt.x, refY: max(11, min(by - 18, sPt.y - 7)), gap: 10, withBackdrop: true,
        isCost: kind.isCost, plotMinX: plotMinX, plotMaxX: plotMaxX
    )
    return SignalSelectedDaySpec(day: sel, point: sPt, baseY: by, hud: hud, palette: palette)
}

private func makeSignalRestingPeakSpec(
    size: CGSize, inputs: SignalOverlayInputs, isFocused: Bool, palette: SignalOverlayPalette
) -> SignalRestingPeakSpec? {
    let count = max(1, inputs.daysInMonth)
    guard !isFocused, inputs.selectedDay.flatMap({ (1...count).contains($0) ? $0 : nil }) == nil else { return nil }
    let ridge = inputs.ridge, kind = inputs.kind
    guard let pIdx = ridge.peakIndex, pIdx < ridge.dayAnchors.count, (kind.isCost || ridge.peakValue > 0) else { return nil }
    let plotMinX = signalOverlayBleedX, plotMaxX = plotMinX + max(1, size.width - 2 * signalOverlayBleedX)
    let by = size.height - 1
    let a = ridge.dayAnchors[pIdx], pt = signalPlotPoint(a, kind: kind, size: size), r: CGFloat = kind.isCost ? 6.5 : 6.0
    let right = a.x < 0.62, elbowX = pt.x + (right ? 17 : -17), elbowY = max(10, pt.y - 5.5)
    let leaderPts = [
        CGPoint(x: pt.x + (right ? r + 1 : -(r + 1)), y: pt.y),
        CGPoint(x: elbowX, y: elbowY),
        CGPoint(x: elbowX + (right ? 6.8 : -6.8), y: elbowY),
    ]
    let pkVal = kind.isCost ? formatCost(ridge.peakValue) : formatTokensShort(safeRoundedInt(ridge.peakValue, min: 0)).uppercased()
    let hud = layoutSignalHUD(
        l1: String(format: "PK.%02d  %@", pIdx + 1, pkVal), l2: String(format: "X%.2f  Y%.2f", a.x, a.y),
        l1Color: palette.accent, l2Color: palette.inkMuted, right: right, refX: elbowX, refY: elbowY - 0.8, gap: 9.5, withBackdrop: false,
        isCost: kind.isCost, plotMinX: plotMinX, plotMaxX: plotMaxX
    )
    var bbox = CGRect.centered(at: pt, radius: 9)
        .union(CGRect(x: pt.x - 1, y: pt.y, width: 2, height: max(1, by - pt.y + 1)))
        .union(hud.bounds)
    for lp in leaderPts { bbox = bbox.union(CGRect.centered(at: lp, radius: 1.5)) }
    return SignalRestingPeakSpec(point: pt, baseY: by, radius: r, leaderPts: leaderPts, hud: hud, bbox: bbox, palette: palette)
}

private func drawSignalRestingPeak(_ spec: SignalRestingPeakSpec, in ctx: CGContext) {
    let pt = spec.point, r = spec.radius, pal = spec.palette
    if pal.isDark {
        ctx.setFillColor(cgColorWithAlphaScale(pal.accent, 0.18))
        ctx.fillEllipse(in: .centered(at: pt, radius: 8))
    }
    ctx.saveGState()
    ctx.setStrokeColor(cgColorWithAlphaScale(pal.accent, 0.32))
    ctx.setLineWidth(0.75)
    ctx.setLineDash(phase: 0, lengths: [2, 2.5])
    ctx.move(to: CGPoint(x: pt.x, y: pt.y + r))
    ctx.addLine(to: CGPoint(x: pt.x, y: spec.baseY))
    ctx.strokePath()
    ctx.restoreGState()
    ctx.setStrokeColor(cgColorWithAlphaScale(pal.accent, 0.90))
    ctx.setLineWidth(0.85)
    ctx.addPath(signalReticleCGPath(center: pt, radius: r, arm: 3.1))
    ctx.strokePath()
    ctx.setFillColor(pal.accent)
    ctx.fill(CGRect.centered(at: pt, size: 3.5))
    ctx.setStrokeColor(cgColorWithAlphaScale(pal.accent, 0.75))
    ctx.setLineWidth(0.75)
    ctx.addLines(between: spec.leaderPts)
    ctx.strokePath()
    drawSignalHUD(spec.hud, in: ctx, backdropColor: pal.backdrop)
}

private func drawSignalSelectedDay(_ spec: SignalSelectedDaySpec, in ctx: CGContext) {
    let sPt = spec.point, pal = spec.palette, lineAlpha: CGFloat = 0.68
    ctx.saveGState()
    ctx.setStrokeColor(cgColorWithAlphaScale(pal.accent, lineAlpha * 0.55))
    ctx.setLineWidth(0.75)
    ctx.setLineDash(phase: 0, lengths: [2, 2.5])
    ctx.move(to: CGPoint(x: sPt.x, y: 0))
    ctx.addLine(to: sPt)
    ctx.strokePath()
    ctx.restoreGState()
    ctx.setStrokeColor(cgColorWithAlphaScale(pal.accent, lineAlpha))
    ctx.setLineWidth(1.15)
    ctx.move(to: sPt)
    ctx.addLine(to: CGPoint(x: sPt.x, y: spec.baseY))
    ctx.strokePath()
    if pal.isDark {
        ctx.setFillColor(cgColorWithAlphaScale(pal.accent, 0.18))
        ctx.fillEllipse(in: .centered(at: sPt, radius: 7.5))
    }
    ctx.setFillColor(cgColorWithAlphaScale(pal.accent, 0.96))
    ctx.addPath(signalDiamondCGPath(at: sPt, radius: 3.8))
    ctx.fillPath()
    ctx.setFillColor(cgColorWithAlphaScale(pal.accent, 0.9))
    ctx.addPath(signalDiamondCGPath(at: CGPoint(x: sPt.x, y: spec.baseY), radius: 2.1))
    ctx.fillPath()
    drawSignalHUD(spec.hud, in: ctx, backdropColor: pal.backdrop)
}

/// Shared CoreGraphics resting overlay renderer (selected-day pin or resting peak annotation).
/// Drives `SignalPlotStaticOverlay` directly and shares exact geometry/draw routines with `SignalPlotCAOverlayNSView`.
private func drawSignalStaticOverlay(
    in ctx: CGContext, size: CGSize, inputs: SignalOverlayInputs, snapshot: SignalPlotFocusedSnapshot?, theme: AGYTheme
) {
    let focusColor: Color? = snapshot.map {
        theme.bucketColor(id: $0.target.rowId, sources: inputs.focusSources(for: $0.target), focused: true, anyFocused: true)
    }
    let pal = SignalOverlayPalette(theme, accentOverride: focusColor)
    if let selSpec = makeSignalSelectedDaySpec(size: size, inputs: inputs, snapshot: snapshot, palette: pal) {
        drawSignalSelectedDay(selSpec, in: ctx)
    } else if let peakSpec = makeSignalRestingPeakSpec(size: size, inputs: inputs, isFocused: snapshot != nil, palette: pal) {
        drawSignalRestingPeak(peakSpec, in: ctx)
    }
}

/// SpecimenExporter static overlay (`telemetryStaticRender == true`) rendered via the shared CoreGraphics path.
private struct SignalPlotStaticOverlay: View {
    let inputs: SignalOverlayInputs
    let width: CGFloat
    let height: CGFloat
    let focusCache: SignalPlotFocusCache

    @Environment(\.agyTheme) private var theme

    var body: some View {
        let focusedSnap = inputs.staticFocusedModelId.map { focusCache.snapshot(for: .single($0), inputs: inputs) }
        let safeW = width.isFinite ? max(0, width) : 0
        let safeH = height.isFinite ? max(0, height) : 0
        let fullWidth = safeW + 2 * signalOverlayBleedX
        let count = max(1, inputs.daysInMonth)
        let hasSelected = inputs.selectedDay.map { (1...count).contains($0) } ?? false
        let hasPeak = !hasSelected && focusedSnap == nil
            && (inputs.ridge.peakIndex.map { $0 < inputs.ridge.dayAnchors.count } ?? false)
            && (inputs.kind.isCost || inputs.ridge.peakValue > 0)
        let currentTheme = theme

        Group {
            if (hasSelected || hasPeak), safeW > 1, safeH > 2,
               let img = renderCGArtworkNSImage(
                   size: CGSize(width: fullWidth, height: safeH),
                   scale: 2.0,
                   draw: { ctx, size in
                       drawSignalStaticOverlay(in: ctx, size: size, inputs: inputs, snapshot: focusedSnap, theme: currentTheme)
                   }
               ) {
                Image(nsImage: img)
                    .resizable()
                    .frame(width: fullWidth, height: safeH)
            } else {
                Color.clear.frame(width: fullWidth, height: safeH)
            }
        }
        .padding(.horizontal, -signalOverlayBleedX)
        .allowsHitTesting(false)
    }
}

// MARK: - Pure AppKit NSView + GPU CoreAnimation 120Hz Continuous Ridge Glide Engine

private struct SignalPlotCAOverlayView: NSViewRepresentable {
    let inputs: SignalOverlayInputs
    let onSelectDay: ((Int, DailyUsage?) -> Void)?
    let focusCache: SignalPlotFocusCache
    let focusObservable: ModelFocusObservable
    let headerChannel: DirectHeaderBadgeChannel

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    func makeNSView(context: Context) -> SignalPlotCAOverlayNSView {
        let view = SignalPlotCAOverlayNSView(frame: .zero)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: SignalPlotCAOverlayNSView, context: Context) {
        nsView.configure(
            inputs: inputs,
            theme: theme,
            hapticsEnabled: hapticsEnabled,
            isPanelVisible: isPanelVisible,
            onSelectDay: onSelectDay,
            focusCache: focusCache,
            focusObservable: focusObservable,
            headerChannel: headerChannel
        )
    }

    static func dismantleNSView(_ nsView: SignalPlotCAOverlayNSView, coordinator: ()) {
        nsView.teardown()
    }
}

/// Zero-SwiftUI 120Hz continuous ridge-glide engine.
/// `NSTrackingArea` / `PointerWakeBus` engage a `HighRefreshDisplayDriver` (ProMotion VSync) that pulls the live
/// hardware pointer (`NSEvent.mouseLocation`) every frame — immune to background event coalescing while
/// `NSApp.isActive == false` — and glides the crosshair / reticle / HUD pixel-smoothly along the precomputed
/// ridge crest. Day-snapped work (HUD / header `CGImage` swap, haptics, state) only runs on day changes.
/// Never mutates `@Published` state or invalidates any SwiftUI view during hover sweeps; the display link
/// auto-pauses after 120ms of stillness and is fully torn down on exit.
private final class SignalPlotCAOverlayNSView: ChartTrackingOverlayNSView {
    static let bleedX: CGFloat = signalOverlayBleedX

    private struct BuildKey: Equatable {
        let kind: SignalPlotKind
        let daysInMonth: Int
        let dataDigest: UInt64
        let theme: AGYTheme.CacheKey
        let selectedDay: Int?
        let focusedTarget: ModelFocusTarget?
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
    }
    private struct SnapshotKey: Equatable { let focusedTarget: ModelFocusTarget?; let dataDigest: UInt64; let kind: SignalPlotKind }
    private struct StateKey: Equatable { let hovering: Bool; let onSelected: Bool }

    private var inputs: SignalOverlayInputs?
    private var theme: AGYTheme?
    private var hapticsEnabled = false
    private var onSelectDay: ((Int, DailyUsage?) -> Void)?
    private var focusCache: SignalPlotFocusCache?
    private weak var headerChannel: DirectHeaderBadgeChannel?
    private weak var observedFocus: ModelFocusObservable?
    private var focusSubscription: AnyCancellable?
    private var observedFocusedTarget: ModelFocusTarget?
    private var focusedTarget: ModelFocusTarget?
    private var snapshotKey: SnapshotKey?
    private var snapshot: SignalPlotFocusedSnapshot?

    private var builtKey: BuildKey?
    private var appliedState: StateKey?
    private var currentHoveredDay: Int?
    private var cursorToken: String?
    private var hudCache: [Int: CGPlacedImage] = [:]
    private var headerCache: [Int: CGRasterizedBadge] = [:]
    private var peakAvailable = false
    private var selectedValid: Int?
    private var selPoint: CGPoint = .zero
    private var selActiveDiamond: CGPath?
    private var selDimDiamond: CGPath?

    // 120Hz magnetic ridge glide state.
    private var dayAnchorPoints: [CGPoint] = []
    private var activeOuterPoints: [Point2D] = []
    private var activeYScale: Double = 1.0
    private var builtScale: CGFloat = 2.0
    private var lastGlidePt: CGPoint?
    private var lastGlidedX: CGFloat = -.greatestFiniteMagnitude
    private var lastScreenMouseLocation: NSPoint?
    private var sawPhysicalMove = false
    private var hudRight = true
    private var hudContentImage: CGImage?
    private var glideEngaged = false
    private lazy var displayDriver = HighRefreshDisplayDriver()

    private var palette = SignalOverlayPalette.fallback

    private let nodeDotsLayer = makeNoActionShapeLayer()
    private let peakLayer = makeNoActionLayer()
    private let selGlowLayer = makeNoActionShapeLayer()
    private let selUpperLayer = makeNoActionShapeLayer()
    private let selLowerLayer = makeNoActionLayer()
    private let selDiamondLayer = makeNoActionShapeLayer()
    private let selBaseDiamondLayer = makeNoActionShapeLayer()
    private let selHUDLayer = makeNoActionLayer()
    private let vLineLayer = makeNoActionLayer()
    private let hDashLayer = makeNoActionShapeLayer()
    private let dropBarLayer = makeNoActionLayer()
    private let reticleLayer = makeNoActionShapeLayer()
    private let snapHaloLayer = makeNoActionShapeLayer()
    private let dotLayer = makeNoActionLayer()
    private let hudLayer = makeNoActionLayer()

    private var allLayers: [CALayer] {
        [nodeDotsLayer, peakLayer, selGlowLayer, selUpperLayer, selLowerLayer, selDiamondLayer, selBaseDiamondLayer, selHUDLayer,
         vLineLayer, hDashLayer, dropBarLayer, reticleLayer, snapHaloLayer, dotLayer, hudLayer]
    }
    private var hoverLayers: [CALayer] { [vLineLayer, hDashLayer, dropBarLayer, reticleLayer, snapHaloLayer, dotLayer, hudLayer] }
    private var selLayers: [CALayer] { [selGlowLayer, selUpperLayer, selLowerLayer, selDiamondLayer, selBaseDiamondLayer, selHUDLayer] }

    private var plotMinX: CGFloat { Self.bleedX }
    private var plotW: CGFloat { max(1, bounds.width - 2 * Self.bleedX) }
    private var plotMaxX: CGFloat { plotMinX + plotW }
    private var baseY: CGFloat { bounds.height - 1 }

    override var interactiveRect: CGRect { bounds.insetBy(dx: Self.bleedX, dy: 0) }

    deinit {
        if glideEngaged {
            let id = ObjectIdentifier(self)
            if Thread.isMainThread {
                MainActor.assumeIsolated { PointerWakeBus.shared.unregister(id: id) }
            } else {
                DispatchQueue.main.async { PointerWakeBus.shared.unregister(id: id) }
            }
        }
    }

    override func installLayers(into root: CALayer) {
        for l in allLayers {
            l.isHidden = true
            root.addSublayer(l)
        }
        for l in [hDashLayer, reticleLayer, snapHaloLayer] as [CALayer] {
            l.anchorPoint = .zero
            l.bounds = .zero
        }
        hDashLayer.fillColor = nil
        hDashLayer.lineWidth = 0.75
        hDashLayer.lineDashPattern = [2, 2.5]
        reticleLayer.fillColor = nil
        reticleLayer.lineWidth = 0.85
        snapHaloLayer.fillColor = nil
        snapHaloLayer.path = CGPath(ellipseIn: .centered(at: .zero, radius: 4), transform: nil)
        selUpperLayer.fillColor = nil
        selUpperLayer.lineWidth = 0.75
        selUpperLayer.lineDashPattern = [2, 2.5]
        dotLayer.bounds = CGRect(x: 0, y: 0, width: 3.8, height: 3.8)
    }

    override func handleBoundsOrScaleChanged() {
        rebuildIfNeeded()
    }

    // MARK: Configuration (SwiftUI updateNSView — never on the hover hot path)

    func configure(
        inputs next: SignalOverlayInputs,
        theme: AGYTheme,
        hapticsEnabled: Bool,
        isPanelVisible: Bool,
        onSelectDay: ((Int, DailyUsage?) -> Void)?,
        focusCache: SignalPlotFocusCache,
        focusObservable: ModelFocusObservable,
        headerChannel: DirectHeaderBadgeChannel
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
        self.inputs = next
        self.theme = theme
        self.hapticsEnabled = hapticsEnabled
        self.onSelectDay = onSelectDay
        if onSelectDay == nil { cancelPendingClick() }
        self.focusCache = focusCache
        self.cursorToken = next.cursorToken
        self.isPanelVisible = isPanelVisible
        if !isPanelVisible { handleHoverExit() }

        if next.usesObservable {
            if observedFocus !== focusObservable {
                observedFocus = focusObservable
                observedFocusedTarget = focusObservable.focusedTarget
                focusSubscription = focusObservable.$focusedTarget
                    .removeDuplicates()
                    .sink { [weak self] target in
                        guard let self else { return }
                        guard target != self.observedFocusedTarget else { return }
                        self.observedFocusedTarget = target
                        self.refreshFocus()
                    }
            }
        } else if focusSubscription != nil || observedFocus != nil {
            focusSubscription = nil
            observedFocus = nil
            observedFocusedTarget = nil
        }
        syncCursor()
        refreshFocus()
    }

    func teardown() {
        cancelPendingClick()
        handleHoverExit()
        focusSubscription = nil
        observedFocus = nil
        onSelectDay = nil
    }

    private func refreshFocus() {
        guard let inputs else { return }
        let target = inputs.usesObservable ? observedFocusedTarget : inputs.staticFocusedModelId.map(ModelFocusTarget.single)
        let key = SnapshotKey(focusedTarget: target, dataDigest: inputs.dataDigest, kind: inputs.kind)
        if key != snapshotKey {
            snapshotKey = key
            focusedTarget = target
            snapshot = target.flatMap { focusCache?.snapshot(for: $0, inputs: inputs) }
        }
        rebuildIfNeeded()
    }

    // MARK: Static GPU layer build (data / theme / size / selection / focus change only)

    private func rebuildIfNeeded() {
        guard let inputs, let theme, bounds.width > 2 * Self.bleedX, bounds.height > 2 else { return }
        let key = BuildKey(
            kind: inputs.kind, daysInMonth: inputs.daysInMonth, dataDigest: inputs.dataDigest, theme: theme.cacheKey,
            selectedDay: inputs.selectedDay, focusedTarget: focusedTarget, width: bounds.width, height: bounds.height, scale: currentBackingScale
        )
        guard key != builtKey else { return }
        builtKey = key
        hudCache.removeAll(keepingCapacity: true)
        headerCache.removeAll(keepingCapacity: true)
        hudContentImage = nil
        caWithoutActions {
            buildStaticLayers(inputs: inputs, theme: theme)
            applyState(hoverDay: currentHoveredDay, force: true)
        }
        if currentHoveredDay != nil, let pt = lastGlidePt { applyGlide(at: pt, silent: true) }
        if let day = currentHoveredDay { headerChannel?.setHoverBadge(headerBadge(for: day)) }
    }

    private func buildStaticLayers(inputs: SignalOverlayInputs, theme: AGYTheme) {
        let focusColor: Color? = snapshot.map {
            theme.bucketColor(id: $0.target.rowId, sources: inputs.focusSources(for: $0.target), focused: true, anyFocused: true)
        }
        let pal = SignalOverlayPalette(theme, accentOverride: focusColor)
        palette = pal
        let scale = currentBackingScale
        builtScale = scale
        layer?.contentsScale = scale
        for l in allLayers { l.contentsScale = scale }

        let kind = inputs.kind

        // Continuous glide curve: tracks the exact focused ridge for BOTH Cost and Tokens
        // (rescaled against baseMaxValue like `drawFocusedSubPlot` / `signalAnchorFor`; an
        // all-zero focused series keeps an empty curve and 0 scale so it stays on y = 0).
        if let fRidge = snapshot?.focusedRidge {
            activeOuterPoints = fRidge.layers.first?.points ?? []
            activeYScale = (inputs.maxValue > 0 && fRidge.maxValue > 0) ? min(1.0, fRidge.maxValue / inputs.maxValue) : 0
        } else {
            activeOuterPoints = inputs.ridge.layers.first?.points ?? []
            activeYScale = 1.0
        }

        // Rebuild nodes with the active ridge so focus, selection and hover share the same anchors.
        let values = snapshot?.activeValues ?? inputs.totalVals
        let nodes = CGMutablePath()
        dayAnchorPoints.removeAll(keepingCapacity: true)
        dayAnchorPoints.reserveCapacity(max(1, inputs.daysInMonth))
        for day in 1...max(1, inputs.daysInMonth) {
            let anchor = signalAnchorFor(day: day, inputs: inputs, snapshot: snapshot)
            let point = signalPlotPoint(anchor, kind: kind, size: bounds.size)
            dayAnchorPoints.append(point)
            if day <= values.count, values[day - 1] > 0 {
                nodes.addEllipse(in: .centered(at: point, radius: 1.6))
            }
        }
        nodeDotsLayer.path = nodes
        nodeDotsLayer.fillColor = cgColorWithAlphaScale(pal.accent, 0.42)
        nodeDotsLayer.isHidden = nodes.isEmpty

        // Hover crosshair layers (moved via frame/position only during sweeps).
        vLineLayer.backgroundColor = cgColorWithAlphaScale(pal.accent, 0.55)
        hDashLayer.strokeColor = cgColorWithAlphaScale(pal.accent, 0.36)
        let hp = CGMutablePath()
        hp.move(to: CGPoint(x: plotMinX, y: 0))
        hp.addLine(to: CGPoint(x: plotMaxX, y: 0))
        hDashLayer.path = hp
        dropBarLayer.backgroundColor = pal.accent
        reticleLayer.strokeColor = pal.accent
        reticleLayer.path = signalReticleCGPath(center: .zero, radius: kind.isCost ? 6.5 : 6.0, arm: 3.1)
        snapHaloLayer.strokeColor = cgColorWithAlphaScale(pal.accent, 0.75)
        snapHaloLayer.lineWidth = 1 / max(1, scale)
        dotLayer.backgroundColor = pal.accent

        // Selected-day marker layers (geometry & HUD shared with static overlay renderer).
        selectedValid = nil
        selHUDLayer.contents = nil
        if let selSpec = makeSignalSelectedDaySpec(size: bounds.size, inputs: inputs, snapshot: snapshot, palette: pal) {
            selectedValid = selSpec.day
            let sPt = selSpec.point
            selPoint = sPt
            let up = CGMutablePath()
            up.move(to: CGPoint(x: sPt.x, y: 0))
            up.addLine(to: sPt)
            selUpperLayer.path = up
            selGlowLayer.path = CGPath(ellipseIn: .centered(at: sPt, radius: 7.5), transform: nil)
            selGlowLayer.fillColor = cgColorWithAlphaScale(pal.accent, 0.18)
            selActiveDiamond = signalDiamondCGPath(at: sPt, radius: 3.8)
            selDimDiamond = signalDiamondCGPath(at: sPt, radius: 2.9)
            selBaseDiamondLayer.path = signalDiamondCGPath(at: CGPoint(x: sPt.x, y: selSpec.baseY), radius: 2.1)
            if let art = renderCGPlacedImage(rect: selSpec.hud.bounds, scale: scale, draw: { drawSignalHUD(selSpec.hud, in: $0, backdropColor: pal.backdrop) }) {
                selHUDLayer.contents = art.image
                selHUDLayer.frame = art.frame
            }
        }

        // Resting peak annotation (single pre-rasterized CGImage shared with static overlay, hidden while hovering).
        peakAvailable = false
        peakLayer.contents = nil
        if let peakSpec = makeSignalRestingPeakSpec(size: bounds.size, inputs: inputs, isFocused: focusedTarget != nil, palette: pal) {
            if let art = renderCGPlacedImage(rect: peakSpec.bbox, scale: scale, draw: { drawSignalRestingPeak(peakSpec, in: $0) }) {
                peakLayer.contents = art.image
                peakLayer.frame = art.frame
                peakAvailable = true
            }
        }
    }

    /// Toggles resting vs hovering visibility (only when the (hovering, onSelected) state flips).
    private func applyState(hoverDay: Int?, force: Bool = false) {
        let key = StateKey(hovering: hoverDay != nil, onSelected: hoverDay != nil && hoverDay == selectedValid)
        guard force || key != appliedState else { return }
        // Crossing a pinned node during a sweep only toggles the diamonds. Keep the existing
        // dimmed colors and paths instead of allocating new CGColors on a warm day change.
        if !force, key.hovering, appliedState?.hovering == true {
            appliedState = key
            selDiamondLayer.isHidden = key.onSelected
            selBaseDiamondLayer.isHidden = key.onSelected
            return
        }
        appliedState = key
        peakLayer.isHidden = key.hovering || !peakAvailable
        if selectedValid != nil {
            let active = !key.hovering, showDiamonds = !key.onSelected
            let lineAlpha: CGFloat = active ? 0.68 : 0.34
            let lw: CGFloat = active ? 1.15 : 0.85
            selUpperLayer.isHidden = false
            selUpperLayer.strokeColor = cgColorWithAlphaScale(palette.accent, lineAlpha * 0.55)
            selLowerLayer.isHidden = false
            selLowerLayer.backgroundColor = cgColorWithAlphaScale(palette.accent, lineAlpha)
            selLowerLayer.frame = CGRect(x: selPoint.x - lw * 0.5, y: selPoint.y, width: lw, height: max(0, baseY - selPoint.y))
            selGlowLayer.isHidden = !(palette.isDark && active && showDiamonds)
            selDiamondLayer.isHidden = !showDiamonds
            selDiamondLayer.path = active ? selActiveDiamond : selDimDiamond
            selDiamondLayer.fillColor = cgColorWithAlphaScale(palette.accent, active ? 0.96 : 0.65)
            selBaseDiamondLayer.isHidden = !showDiamonds
            selBaseDiamondLayer.fillColor = cgColorWithAlphaScale(palette.accent, active ? 0.9 : 0.55)
            selHUDLayer.isHidden = key.hovering || selHUDLayer.contents == nil
        } else {
            for l in selLayers { l.isHidden = true }
        }
        if !key.hovering {
            for l in hoverLayers { l.isHidden = true }
        }
    }

    // MARK: 120Hz magnetic ridge glide hot path

    private func daySnap(at x: CGFloat, daysInMonth: Int) -> InstrumentMath.MagneticDaySnapResult {
        let rawNx = Double(x - plotMinX) / Double(plotW)
        return InstrumentMath.magneticSnapDayPosition(normalizedX: rawNx, daysInMonth: max(1, daysInMonth))
    }

    /// Moves the hover layers together around the day's anchor (pure frame/position moves, zero
    /// allocations on warm frames) and runs the day-snapped work (state, HUD/header `CGImage` swap, cursor,
    /// haptic tick) only when the nearest calendar day changes.
    private func applyGlide(at pt: CGPoint, silent: Bool = false) {
        guard let inputs else { return }
        let snap = daySnap(at: pt.x, daysInMonth: inputs.daysInMonth)
        let nextDay = snap.snappedDay, idx = nextDay - 1
        guard dayAnchorPoints.indices.contains(idx) else { return }
        let nx = snap.snappedNormalizedX
        let anchor = dayAnchorPoints[idx]
        let by = baseY, usableH = max(20, by - inputs.kind.topPad)
        let glidePt: CGPoint
        if snap.isLockedToNode {
            glidePt = anchor
        } else {
            let x = plotMinX + CGFloat(nx) * plotW
            let crest = sampleRidgeCrestNormY(outerPoints: activeOuterPoints, at: nx)
            // X snaps from 0.22 to 0.78 steps at crossover. Ease both sides toward the same
            // midpoint height so a steep ridge doesn't introduce a vertical step there.
            let neighbor = x < anchor.x ? idx - 1 : idx + 1
            let midpoint = Double(idx + neighbor) * 0.5 / Double(inputs.daysInMonth - 1)
            let middle = sampleRidgeCrestNormY(outerPoints: activeOuterPoints, at: midpoint)
            let blend = snap.blendToNeighbor * snap.blendToNeighbor
            let y = by - CGFloat((crest + (middle - crest) * blend) * activeYScale) * usableH
            glidePt = CGPoint(x: x, y: y)
        }
        let rawNormY = Double((by - glidePt.y) / usableH)
        lastGlidedX = pt.x
        lastGlidePt = pt

        // HUD side hysteresis around nx ≈ 0.62 so it never flip-flops while hovering near the threshold.
        if currentHoveredDay == nil {
            hudRight = nx < 0.62
        } else if hudRight, nx > 0.64 {
            hudRight = false
        } else if !hudRight, nx < 0.58 {
            hudRight = true
        }

        let dayChanged = nextDay != currentHoveredDay
        let values = snapshot?.activeValues ?? inputs.totalVals
        let dayVal = (idx >= 0 && idx < values.count) ? values[idx] : 0
        if dayChanged {
            currentHoveredDay = nextDay
            syncCursor()
            if !silent {
                let activeRidge = snapshot?.focusedRidge ?? inputs.ridge
                let isPeak = activeRidge.peakValue > 0 && activeRidge.peakIndex == idx
                if inputs.kind.isCost {
                    if snapshot == nil || dayVal > 0 {
                        CraftEngine.shared.perform(isPeak ? .costRidgePeak : .costRidgeDay, enabled: hapticsEnabled)
                    }
                } else if dayVal > 0 {
                    CraftEngine.shared.perform(isPeak ? .tokenMatrixPeak : .tokenMatrixCell, enabled: hapticsEnabled)
                }
            }
        }

        caWithoutActions {
            if dayChanged { applyState(hoverDay: nextDay) }
            renderGlide(snap: snap, glidePt: glidePt, rawNormY: rawNormY, dayVal: dayVal, inputs: inputs)
            if dayChanged { headerChannel?.setHoverBadge(headerBadge(for: nextDay)) }
        }
    }

    private func renderGlide(snap: InstrumentMath.MagneticDaySnapResult, glidePt: CGPoint, rawNormY: Double, dayVal: Double, inputs: SignalOverlayInputs) {
        let by = baseY
        if vLineLayer.isHidden { vLineLayer.isHidden = false }
        vLineLayer.frame = CGRect(x: glidePt.x - 0.375, y: 0, width: 0.75, height: max(0, by))
        let showBar = (inputs.kind.isCost && snapshot == nil) || rawNormY > 0.002 || dayVal > 0
        let showHalo = showBar && snap.isLockedToNode
        if snapHaloLayer.isHidden == showHalo { snapHaloLayer.isHidden = !showHalo }
        if showHalo { snapHaloLayer.position = glidePt }
        if hDashLayer.isHidden == showBar {
            hDashLayer.isHidden = !showBar
            dropBarLayer.isHidden = !showBar
            reticleLayer.isHidden = !showBar
            dotLayer.isHidden = !showBar
        }
        if showBar {
            hDashLayer.position = CGPoint(x: 0, y: glidePt.y)
            dropBarLayer.frame = CGRect(x: glidePt.x - 0.625, y: glidePt.y, width: 1.25, height: max(0, by - glidePt.y))
            reticleLayer.position = glidePt
            dotLayer.position = glidePt
        }

        guard let entry = glideHUD(day: snap.snappedDay, right: hudRight, dayVal: dayVal, inputs: inputs) else {
            hudLayer.isHidden = true
            return
        }
        if hudContentImage !== entry.image {
            hudContentImage = entry.image
            hudLayer.contents = entry.image
        }
        // `entry.frame` is relative to the glide anchor (refX = 0, refY = 0); follow the reticle and clamp.
        let size = entry.frame.size, s = max(1, builtScale)
        let refY = max(11, min(by - 18, glidePt.y - 7))
        let x = min(max(plotMinX, glidePt.x + entry.frame.minX), max(plotMinX, plotMaxX - size.width))
        let y = min(max(0, refY + entry.frame.minY), max(0, by - size.height))
        hudLayer.frame = CGRect(x: (x * s).rounded() / s, y: (y * s).rounded() / s, width: size.width, height: size.height)
        if hudLayer.isHidden { hudLayer.isHidden = false }
    }

    /// Lazily pre-rasterized @2x HUD badge per (day, side), laid out around a (0, 0) anchor so the same
    /// image glides with the reticle. Text uses the snapped day's exact cached values.
    private func glideHUD(day: Int, right: Bool, dayVal: Double, inputs: SignalOverlayInputs) -> CGPlacedImage? {
        let key = day &* 2 &+ (right ? 1 : 0)
        if let hit = hudCache[key] { return hit }
        let kind = inputs.kind, idx = day - 1
        let anchor = signalAnchorFor(day: day, inputs: inputs, snapshot: snapshot)
        let hits = snapshot?.dayCacheHit ?? inputs.baseCacheHit
        let hit: Int? = (idx >= 0 && idx < hits.count) ? hits[idx] : nil
        let l1 = String(format: "D%02d  %@", day, kind.isCost ? formatCostTabular(dayVal) : formatTokensShort(safeRoundedInt(dayVal, min: 0)).uppercased())
        let l2: String = {
            if !kind.isCost, let h = hit {
                return String(format: "HIT %d%%  Y%.2f", h, anchor.y)
            }
            if let code = snapshot?.focusedCode {
                return String(format: "%@  Y%.2f", code, anchor.y)
            }
            return String(format: "X%.2f  Y%.2f", anchor.x, anchor.y)
        }()
        let hud = layoutSignalHUD(
            l1: l1, l2: l2, l1Color: palette.accent, l2Color: palette.inkSecondary, right: right,
            refX: 0, refY: 0, gap: 11, withBackdrop: false,
            isCost: kind.isCost, plotMinX: -100_000, plotMaxX: 100_000
        )
        let backdrop = palette.backdrop
        guard let entry = renderCGPlacedImage(rect: hud.bounds, scale: builtScale, draw: { drawSignalHUD(hud, in: $0, backdropColor: backdrop) }) else { return nil }
        if hudCache.count >= 2 * 32 { hudCache.removeAll(keepingCapacity: true) }
        hudCache[key] = entry
        return entry
    }

    private func headerBadge(for day: Int) -> CGRasterizedBadge? {
        if let hit = headerCache[day] { return hit }
        guard let inputs else { return nil }
        let t = signalHeaderText(
            kind: inputs.kind, day: day, pinned: false,
            isFocused: snapshot != nil,
            activeValues: snapshot?.activeValues ?? inputs.totalVals,
            dayTopCode: snapshot?.dayTopCode ?? inputs.baseTopCode,
            dayCacheHit: snapshot?.dayCacheHit ?? inputs.baseCacheHit,
            dayCacheCliffs: inputs.dayCacheCliffs
        )
        var runs = [CGBadgeTextRun(t.main, size: 8, weight: .semibold, color: palette.accent, tabular: true)]
        if let c = t.cliff { runs.append(CGBadgeTextRun(c, size: 8, weight: .semibold, color: palette.signalAmber, tabular: true)) }
        guard let badge = rasterizeCGMonoLineBadge(runs: runs, spacing: 3, height: 12, scale: 2.0) else { return nil }
        if headerCache.count >= 32 { headerCache.removeAll(keepingCapacity: true) }
        headerCache[day] = badge
        return badge
    }

    private func syncCursor() {
        let want = currentHoveredDay != nil && onSelectDay != nil && isPanelVisible
        setPointingCursor(want, token: cursorToken)
    }

    // MARK: Pointer, 120Hz Display Link & Click Hooks (ChartTrackingOverlayNSView)

    /// Event path: engages / wakes the 120Hz pull loop and glides synchronously (0-frame latency on entry;
    /// synthetic `NSEvent`s stay fully deterministic).
    override func handlePointerMove(event: NSEvent, localPoint: CGPoint) {
        guard inputs != nil else { return }
        var targetPt = localPoint
        if let win = window {
            // Distinguish live hardware motion from synthetic `NSEvent` benchmarks/tests:
            // - When `NSEvent.mouseLocation` actually changed, pull the freshest live coordinate directly from
            //   WindowServer so coalesced events never step backwards behind VSync.
            // - When `NSEvent.mouseLocation` is unchanged during an active live pull, ignore stale coalesced
            //   events (the VSync loop already glided to that coordinate); when `sawPhysicalMove == false`
            //   (synthetic tests where the OS cursor stays still), glide directly to `localPoint`.
            let screen = NSEvent.mouseLocation
            if let last = lastScreenMouseLocation {
                if screen != last {
                    lastScreenMouseLocation = screen
                    sawPhysicalMove = true
                    let hwPt = convert(win.convertPoint(fromScreen: screen), from: nil)
                    guard activeHitRect.contains(hwPt) else {
                        handleHoverExit()
                        return
                    }
                    targetPt = hwPt
                } else if sawPhysicalMove, glideEngaged {
                    if !displayDriver.isPaused { displayDriver.wake() }
                    return
                }
            } else {
                lastScreenMouseLocation = screen
            }
            engageGlideLoop(in: win)
        }
        if currentHoveredDay != nil, targetPt.x == lastGlidedX { return }
        applyGlide(at: targetPt)
    }

    private func engageGlideLoop(in win: NSWindow) {
        if glideEngaged {
            displayDriver.wake()
            return
        }
        glideEngaged = true
        PointerWakeBus.shared.register(id: ObjectIdentifier(self)) { [weak self] in
            self?.displayDriver.wake()
        }
        displayDriver.engage(in: win, idlePauseSeconds: 0.12) { [weak self] _ in
            self?.stepDisplayLinkFrame() ?? false
        }
        displayDriver.wake()
    }

    private func stopGlideLoop() {
        lastScreenMouseLocation = nil
        sawPhysicalMove = false
        lastGlidedX = -.greatestFiniteMagnitude
        guard glideEngaged else { return }
        glideEngaged = false
        PointerWakeBus.shared.unregister(id: ObjectIdentifier(self))
        displayDriver.disengage()
    }

    /// One ProMotion VSync: pulls the live hardware pointer straight from WindowServer. Returns `true` only when
    /// the glide moved (stationary frames let the driver auto-pause to 0% CPU after 120ms).
    private func stepDisplayLinkFrame() -> Bool {
        guard let win = window, isPanelVisible, inputs != nil else {
            handleHoverExit()
            return false
        }
        let screen = NSEvent.mouseLocation
        if let last = lastScreenMouseLocation, last == screen { return false }
        lastScreenMouseLocation = screen
        sawPhysicalMove = true
        let pt = convert(win.convertPoint(fromScreen: screen), from: nil)
        guard activeHitRect.contains(pt) else {
            handleHoverExit()
            return false
        }
        if pt.x == lastGlidedX, currentHoveredDay != nil { return false }
        applyGlide(at: pt)
        return true
    }

    override func canAcceptClick(at point: CGPoint) -> Bool {
        inputs != nil && onSelectDay != nil
    }

    override func handleClickRelease(at point: CGPoint) {
        guard let inputs, let onSelectDay else { return }
        let day = daySnap(at: point.x, daysInMonth: inputs.daysInMonth).snappedDay
        CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled)
        onSelectDay(day, inputs.dayLookup[day])
    }

    override func handleHoverExit() {
        super.handleHoverExit()
        stopGlideLoop()
        lastGlidePt = nil
        guard currentHoveredDay != nil else { return }
        currentHoveredDay = nil
        caWithoutActions {
            applyState(hoverDay: nil)
        }
        headerChannel?.setHoverBadge(nil)
    }
}
