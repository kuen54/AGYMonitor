import SwiftUI
import AppKit
import QuartzCore
import CoreText
import Combine

// Cost Tab Instrument & Shared Cost/Tokens Specimen Primitives:
// - InstrumentUsageShell, TopographicSignalPlot, BoreholeModelSection, TopWorkspacesSection, CostDrillDownDrawerView

func capDisplayModels(_ raw: [ModelUsage], maxRows: Int = 6, byCost: Bool = true) -> [ModelUsage] {
    guard maxRows >= 2, raw.count > maxRows else { return raw }
    let sorted = raw.sorted {
        if byCost {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
        } else {
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            if $0.cost != $1.cost { return $0.cost > $1.cost }
        }
        return $0.id < $1.id
    }
    let head = Array(sorted.prefix(maxRows - 1))
    let tail = sorted.dropFirst(maxRows - 1)
    let other = ModelUsage(
        id: head.contains(where: { $0.id == "other" }) ? "other_strata" : "other",
        name: "Other",
        cost: tail.reduce(0) { $0 + $1.cost },
        messages: tail.reduce(0) { $0 + $1.messages },
        inputTokens: tail.reduce(0) { $0 + $1.inputTokens },
        outputTokens: tail.reduce(0) { $0 + $1.outputTokens },
        cacheRead: tail.reduce(0) { $0 + $1.cacheRead },
        cacheWrite: tail.reduce(0) { $0 + $1.cacheWrite }
    )
    return head + [other]
}

func resolveEffectiveWorkspaces(
    usage: PeriodUsage,
    scope: UsagePeriodScope,
    daily: [DailyUsage]?,
    todayKey: String = AppDate.dayKey(Date())
) -> [WorkspaceUsage] {
    if !usage.workspaces.isEmpty { return usage.workspaces }
    guard scope == .today else { return [] }
    return daily?.first(where: { $0.dateString == todayKey })?.workspaces ?? []
}

struct InstrumentUsageShell<Content: View>: View {
    let metric: DisplayTab
    let usage: PeriodUsage
    let bundle: CurrentMonthBundle?
    let dailyOverride: [DailyUsage]?
    let selectedScope: Binding<UsagePeriodScope>?
    let year: Int
    let month: Int
    var includesCodexRates: Bool = false
    @ViewBuilder let content: (_ daily: [DailyUsage]?, _ activeScope: UsagePeriodScope) -> Content
    @Environment(\.localizer) private var loc

    var body: some View {
        let isCost = (metric == .cost), daily = bundle?.dailyBreakdown ?? dailyOverride, activeScope = selectedScope?.wrappedValue ?? .month
        VStack(spacing: 0) {
            UsageHeroHeader(isInstrument: true, metric: metric, scope: activeScope, usage: usage, dailyBreakdown: daily)
                .equatable()
            if let bundle, let binding = selectedScope {
                HairlineRule(showCrosshairs: false)
                UsageScopeStrip(isInstrument: true, metric: metric, bundle: bundle, selection: binding, year: year, month: month)
                    .equatable()
            }
            content(daily, activeScope)
            HairlineRule(showCrosshairs: false)
            SpecimenColophon(
                note: isCost ? "* \(loc(includesCodexRates ? "costApiEquivMultiNote" : "costApiEquivNote"))" : "* Token counts combine uncached input, completion, and prompt-cache reads",
                figure: isCost ? "FIG. 01" : "FIG. 02"
            )
        }
    }
}

struct CostInstrumentView: View, Equatable {
    let usage: PeriodUsage
    let bundle: CurrentMonthBundle?
    var dailyOverride: [DailyUsage]? = nil
    var selectedScope: Binding<UsagePeriodScope>?
    let year: Int
    let month: Int
    @Binding var focusedModelId: String?
    var gitOutcomes: [String: WorkspaceGitOutcome] = [:]
    var drillDownPhase: CostDrillDownPhase = .collapsed
    var showSourceBadge: Bool = false
    var includesCodexRates: Bool = false
    var onToggleDay: ((Int, DailyUsage?) -> Void)? = nil
    var onToggleWorkspace: ((WorkspaceUsage) -> Void)? = nil
    var onCollapseDrillDown: (() -> Void)? = nil
    var onOpenReplay: ((String) -> Void)? = nil
    var focusObservable: ModelFocusObservable? = nil

    private let todayKey: String

    init(
        usage: PeriodUsage,
        bundle: CurrentMonthBundle?,
        dailyOverride: [DailyUsage]? = nil,
        selectedScope: Binding<UsagePeriodScope>?,
        year: Int,
        month: Int,
        focusedModelId: Binding<String?>,
        gitOutcomes: [String: WorkspaceGitOutcome] = [:],
        drillDownPhase: CostDrillDownPhase = .collapsed,
        showSourceBadge: Bool = false,
        includesCodexRates: Bool = false,
        onToggleDay: ((Int, DailyUsage?) -> Void)? = nil,
        onToggleWorkspace: ((WorkspaceUsage) -> Void)? = nil,
        onCollapseDrillDown: (() -> Void)? = nil,
        onOpenReplay: ((String) -> Void)? = nil,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.usage = usage
        self.bundle = bundle
        self.dailyOverride = dailyOverride
        self.selectedScope = selectedScope
        self.year = year
        self.month = month
        self._focusedModelId = focusedModelId
        self.gitOutcomes = gitOutcomes
        self.drillDownPhase = drillDownPhase
        self.showSourceBadge = showSourceBadge
        self.includesCodexRates = includesCodexRates
        self.onToggleDay = onToggleDay
        self.onToggleWorkspace = onToggleWorkspace
        self.onCollapseDrillDown = onCollapseDrillDown
        self.onOpenReplay = onOpenReplay
        self.focusObservable = focusObservable
        self.todayKey = AppDate.dayKey(Date())
    }

    static func == (lhs: CostInstrumentView, rhs: CostInstrumentView) -> Bool {
        lhs.usage == rhs.usage
            && lhs.bundle == rhs.bundle
            && lhs.dailyOverride == rhs.dailyOverride
            && (lhs.selectedScope != nil) == (rhs.selectedScope != nil)
            && lhs.selectedScope?.wrappedValue == rhs.selectedScope?.wrappedValue
            && lhs.year == rhs.year
            && lhs.month == rhs.month
            && lhs.todayKey == rhs.todayKey
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
            && lhs.gitOutcomes == rhs.gitOutcomes
            && lhs.drillDownPhase == rhs.drillDownPhase
            && lhs.showSourceBadge == rhs.showSourceBadge
            && lhs.includesCodexRates == rhs.includesCodexRates
            && (lhs.onToggleDay != nil) == (rhs.onToggleDay != nil)
            && (lhs.onToggleWorkspace != nil) == (rhs.onToggleWorkspace != nil)
            && (lhs.onCollapseDrillDown != nil) == (rhs.onCollapseDrillDown != nil)
            && (lhs.onOpenReplay != nil) == (rhs.onOpenReplay != nil)
    }

    var body: some View {
        InstrumentUsageShell(metric: .cost, usage: usage, bundle: bundle, dailyOverride: dailyOverride, selectedScope: selectedScope, year: year, month: month, includesCodexRates: includesCodexRates) { daily, activeScope in
            let effectiveWorkspaces = resolveEffectiveWorkspaces(usage: usage, scope: activeScope, daily: daily, todayKey: todayKey)
            if let daily, !daily.isEmpty {
                HairlineRule(showCrosshairs: true)
                TopographicSignalPlot(
                    kind: .costRelief,
                    data: daily,
                    year: year,
                    month: month,
                    focusedModelId: focusObservable == nil ? focusedModelId : nil,
                    selectedDay: drillDownPhase.activeDay,
                    plotHeightOverride: (showSourceBadge && drillDownPhase.activeTarget != nil) ? 112 : nil,
                    onSelectDay: onToggleDay,
                    focusObservable: focusObservable
                )
                .equatable()
                if drillDownPhase.activeDay != nil {
                    CostDrillDownDrawerView(
                        phase: drillDownPhase,
                        showSourceBadge: showSourceBadge,
                        onCollapse: onCollapseDrillDown,
                        onOpenReplay: onOpenReplay
                    )
                }
            }
            HairlineRule(showCrosshairs: true)
            BoreholeModelSection(usage: usage, focusedModelId: $focusedModelId, focusObservable: focusObservable)
                .equatable()
            if !effectiveWorkspaces.isEmpty {
                HairlineRule(showCrosshairs: true)
                TopWorkspacesSection(
                    workspaces: effectiveWorkspaces,
                    totalCost: usage.cost,
                    gitOutcomes: gitOutcomes,
                    selectedWorkspaceName: drillDownPhase.activeWorkspaceName,
                    onSelectWorkspace: onToggleWorkspace
                )
                .equatable()
                if drillDownPhase.activeWorkspaceName != nil {
                    CostDrillDownDrawerView(
                        phase: drillDownPhase,
                        showSourceBadge: showSourceBadge,
                        onCollapse: onCollapseDrillDown,
                        onOpenReplay: onOpenReplay
                    )
                }
            }
        }
    }
}

// MARK: - Unified Topographic Relief / Halftone Spectrogram Plot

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
        let scaled: [Int]
        let layerCount: Int
        let samplesPerDay: Int
    }
    private static let lru = ThreadSafeLRU<Key, TopographicRidgeResult>(maxEntries: 32)
    static func ridge(values: [Double], scaleFactor: Double, layerCount: Int, samplesPerDay: Int) -> TopographicRidgeResult {
        lru.getOrBuild(Key(scaled: values.map { safeRoundedInt($0 * scaleFactor) }, layerCount: layerCount, samplesPerDay: samplesPerDay)) {
            InstrumentMath.buildTopographicRidges(dailyValues: values, layerCount: layerCount, samplesPerDay: samplesPerDay)
        }
    }
}

private let bayer4x4Matrix: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { $0 / 16.0 }
private let signalSRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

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
    return CGColor(colorSpace: signalSRGBColorSpace, components: [
        s0.r + (s1.r - s0.r) * f,
        s0.g + (s1.g - s0.g) * f,
        s0.b + (s1.b - s0.b) * f,
        s0.a + (s1.a - s0.a) * f,
    ]) ?? CGColor(red: s0.r, green: s0.g, blue: s0.b, alpha: s0.a)
}

@inline(__always)
private func withAlphaScale(_ color: CGColor, _ factor: CGFloat) -> CGColor {
    color.copy(alpha: color.alpha * factor) ?? color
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

private struct SignalPlotFocusedSnapshot {
    let modelId: String
    let focusedCode: String
    let focusedKey: [Int]
    let focusedRidge: TopographicRidgeResult
    let activeValues: [Double]
    let dayTopCode: [String?]
    let dayCacheHit: [Int?]
}

@MainActor
private final class SignalPlotFocusCache {
    private var lastDigest: UInt64 = 0
    private var entries: [String: SignalPlotFocusedSnapshot] = [:]

    func snapshot(
        for fid: String,
        dataDigest: UInt64,
        kind: SignalPlotKind,
        daysInMonth: Int,
        dayLookup: [Int: DailyUsage],
        totalVals: [Double],
        baseTopCode: [String?],
        baseCacheHit: [Int?]
    ) -> SignalPlotFocusedSnapshot {
        if lastDigest != dataDigest {
            lastDigest = dataDigest
            entries.removeAll(keepingCapacity: true)
        }
        if let hit = entries[fid] {
            return hit
        }

        let scale: Double = kind.isCost ? 1000.0 : 1.0
        var focusedVals = [Double](repeating: 0, count: daysInMonth)
        var topCodes: [String?] = kind.isCost ? baseTopCode : [String?](repeating: nil, count: daysInMonth)
        var hits: [Int?] = kind.isCost ? baseCacheHit : [Int?](repeating: nil, count: daysInMonth)
        let fidLower = fid.lowercased()
        let targetClass = ExternalModelBucket(rawValue: fidLower)?.fallbackModelClass ?? ModelClass.parse(fidLower)

        for day in 1...daysInMonth {
            let idx = day - 1
            guard let u = dayLookup[day] else { continue }
            if kind.isCost {
                if let exact = u.models.first(where: { $0.id == fid || $0.id.lowercased() == fidLower }) {
                    focusedVals[idx] = exact.cost
                } else if let cls = targetClass {
                    focusedVals[idx] = u.models.filter { $0.modelClass == cls }.reduce(0) { $0 + $1.cost }
                }
            } else if let m = u.models.first(where: { $0.id == fid }) {
                focusedVals[idx] = Double(m.totalTokens)
                hits[idx] = UsageTelemetryLogic.cacheHitPercent(input: m.inputTokens, cacheRead: m.cacheRead).map { Int($0.rounded()) }
                topCodes[idx] = m.shortCode
            }
        }

        let focusedCode = ExternalModelBucket(rawValue: fidLower)?.shortCode
            ?? (ModelClass(rawValue: fidLower) ?? ModelClass.classify(fid)).shortCode
        let focusedKey = focusedVals.map { safeRoundedInt($0 * scale) }
        let focusedRidge = SignalRidgeCache.ridge(values: focusedVals, scaleFactor: scale, layerCount: 4, samplesPerDay: 6)
        let built = SignalPlotFocusedSnapshot(
            modelId: fid,
            focusedCode: focusedCode,
            focusedKey: focusedKey,
            focusedRidge: focusedRidge,
            activeValues: kind.isCost ? totalVals : focusedVals,
            dayTopCode: topCodes,
            dayCacheHit: hits
        )
        if entries.count >= 12 { entries.removeAll(keepingCapacity: true) }
        entries[fid] = built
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
    private let dailyKey: [Int]
    private let totalVals: [Double]
    private let baseTopCode: [String?]
    private let baseCacheHit: [Int?]
    private let dayCacheCliffs: [Int]
    private let dayLookup: [Int: DailyUsage]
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
        self.onSelectDay = onSelectDay
        self.focusObservable = focusObservable
        self.inspectionScope = "\(year)-\(month)-\(kind.isCost ? 0 : 1)"
        self.cursorToken = kind.isCost ? "signalPlot-cost" : "signalPlot-tokens"
        self.titleSuffix = String(format: "%04d.%02d", year, month)

        let totalDays = AppDate.daysInMonth(year: year, month: month) ?? 30
        self.daysInMonth = totalDays
        let lookup = Dictionary(data.map { ($0.day, $0) }, uniquingKeysWith: { _, l in l }), scale: Double = kind.isCost ? 1000.0 : 1.0
        self.dayLookup = lookup
        var vals = [Double](repeating: 0, count: totalDays)
        var topCodes = [String?](repeating: nil, count: totalDays), hits = [Int?](repeating: nil, count: totalDays)
        var cliffs = [Int](repeating: 0, count: totalDays)

        var digest: UInt64 = 14695981039346656037
        fnvMix(&digest, kind.isCost ? 1 : 0)
        fnvMix(&digest, year)
        fnvMix(&digest, month)
        fnvMix(&digest, totalDays)

        for day in 1...totalDays {
            let idx = day - 1
            fnvMix(&digest, day)
            guard let u = lookup[day] else { continue }
            let dayTotal = kind.isCost ? u.cost : Double(u.totalTokens)
            vals[idx] = dayTotal
            cliffs[idx] = max(0, u.cacheCliffs)
            fnvMix(&digest, safeRoundedInt(dayTotal * scale, min: 0))
            fnvMix(&digest, u.models.count)
            for m in u.models {
                fnvMix(&digest, m.id)
                if kind.isCost {
                    fnvMix(&digest, safeRoundedInt(m.cost * scale, min: 0))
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
        self.dataDigest = digest
        self.totalVals = vals
        self.dailyKey = vals.map { safeRoundedInt($0 * scale) }
        self.baseTopCode = topCodes
        self.baseCacheHit = hits
        self.dayCacheCliffs = cliffs
        let computedMax = vals.max() ?? 0
        let computedAvg = UsageTelemetryLogic.dailyAverage(daily: data, modeIsCost: kind.isCost)
        self.maxValue = computedMax
        self.avgValue = computedAvg
        self.avgText = kind.isCost ? formatCost(computedAvg) : formatTokensShort(safeRoundedInt(computedAvg, min: 0)).uppercased()
        self.maxText = kind.isCost ? formatCost(computedMax) : formatTokensShort(safeRoundedInt(computedMax, min: 0)).uppercased()
        self.ridge = SignalRidgeCache.ridge(values: vals, scaleFactor: scale, layerCount: kind.layerCount, samplesPerDay: kind.samplesPerDay)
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
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
            && (lhs.onSelectDay != nil) == (rhs.onSelectDay != nil)
            && lhs.data == rhs.data
    }

    var body: some View {
        let usesObservable = (focusObservable != nil)
        let obs = focusObservable ?? .inert

        VStack(alignment: .leading, spacing: 6) {
            PlateHeaderRow(
                index: kind.isCost ? "01.1" : "02.2",
                title: "\(loc(kind.isCost ? "topoRidgeTitle" : "densityMatrixTitle")) // \(titleSuffix)"
            ) {
                SignalPlotHeaderTrailing(
                    kind: kind,
                    daysInMonth: daysInMonth,
                    totalVals: totalVals,
                    baseTopCode: baseTopCode,
                    baseCacheHit: baseCacheHit,
                    dayCacheCliffs: dayCacheCliffs,
                    dayLookup: dayLookup,
                    dataDigest: dataDigest,
                    selectedDay: selectedDay,
                    avgText: avgText,
                    maxText: maxText,
                    staticFocusedModelId: focusedModelId,
                    usesObservable: usesObservable,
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
                            dailyKey: dailyKey,
                            avgValue: avgValue,
                            ridge: ridge,
                            width: geo.size.width,
                            height: geo.size.height
                        ),
                        kind: kind,
                        width: geo.size.width,
                        height: geo.size.height,
                        baseRidge: ridge,
                        dataDigest: dataDigest,
                        daysInMonth: daysInMonth,
                        dayLookup: dayLookup,
                        totalVals: totalVals,
                        baseTopCode: baseTopCode,
                        baseCacheHit: baseCacheHit,
                        staticFocusedModelId: focusedModelId,
                        usesObservable: usesObservable,
                        focusCache: hoverBox.focusCache,
                        focusObservable: obs
                    )

                    if isStaticRender {
                        SignalPlotStaticOverlay(
                            kind: kind,
                            daysInMonth: daysInMonth,
                            totalVals: totalVals,
                            baseTopCode: baseTopCode,
                            baseCacheHit: baseCacheHit,
                            dayLookup: dayLookup,
                            dataDigest: dataDigest,
                            maxValue: maxValue,
                            ridge: ridge,
                            selectedDay: selectedDay,
                            staticFocusedModelId: focusedModelId,
                            focusCache: hoverBox.focusCache
                        )
                    } else {
                        SignalPlotCAOverlayView(
                            inputs: SignalOverlayInputs(
                                kind: kind,
                                daysInMonth: daysInMonth,
                                totalVals: totalVals,
                                baseTopCode: baseTopCode,
                                baseCacheHit: baseCacheHit,
                                dayCacheCliffs: dayCacheCliffs,
                                dayLookup: dayLookup,
                                dataDigest: dataDigest,
                                maxValue: maxValue,
                                ridge: ridge,
                                selectedDay: selectedDay,
                                inspectionScope: inspectionScope,
                                cursorToken: cursorToken,
                                staticFocusedModelId: focusedModelId,
                                usesObservable: usesObservable
                            ),
                            onSelectDay: onSelectDay,
                            focusCache: hoverBox.focusCache,
                            focusObservable: obs,
                            headerChannel: hoverBox.headerChannel
                        )
                        .padding(.horizontal, -SignalPlotCAOverlayNSView.bleedX)
                    }
                }
            }
            .frame(height: plotHeightOverride ?? kind.plotHeight)

            CalibratedDayAxis(daysInMonth: daysInMonth, labelDays: labelDays, todayDay: todayDay)
                .equatable()
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 9)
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
        let isDark = theme.isDark
        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
        let accent2CG = resolveCGColor(theme.accentSecondary, isDark: isDark)
        let accent3CG = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentTertiary, isDark: isDark) : accent2CG
        let accent4CG = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentQuaternary, isDark: isDark) : accentCG
        let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)
        let hairlineCG = resolveCGColor(theme.hairline, isDark: isDark)
        let hairlineStrongCG = resolveCGColor(theme.hairlineStrong, isDark: isDark)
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
                ctx.setFillColor(withAlphaScale(hairlineCG, 0.46))
                ctx.fill(dotRects)
            }
        }

        if ridge.maxValue > 0 && avgValue > 0 {
            let avgBaseCG = theme.isMultiColorSpectrum ? accent4CG : accent2CG
            let ay = baseY - CGFloat(min(1.0, avgValue / ridge.maxValue)) * usableH
            ctx.saveGState()
            ctx.setStrokeColor(withAlphaScale(avgBaseCG, isDark ? 0.55 : 0.48))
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
                color: withAlphaScale(avgBaseCG, isDark ? 0.90 : 0.84),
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

            let washStops: [SignalRGBAStop] = theme.isMultiColorSpectrum
                ? [signalRGBAStop(accentCG, alphaScale: isDark ? 0.16 : 0.095, loc: 0),
                   signalRGBAStop(accent2CG, alphaScale: isDark ? 0.12 : 0.075, loc: 0.36),
                   signalRGBAStop(accent3CG, alphaScale: isDark ? 0.11 : 0.07, loc: 0.68),
                   signalRGBAStop(accent4CG, alphaScale: isDark ? 0.08 : 0.05, loc: 1)]
                : [signalRGBAStop(accentCG, alphaScale: isDark ? 0.15 : 0.09, loc: 0),
                   signalRGBAStop(accent2CG, alphaScale: isDark ? 0.10 : 0.065, loc: 0.56),
                   signalRGBAStop(accent2CG, alphaScale: 0.012, loc: 1)]

            // Share a single silhouette clip pass for both the gradient wash and cost horizontal hatch bands.
            ctx.saveGState()
            ctx.addPath(silhouette)
            ctx.clip()
            if !silBounds.isNull && !silBounds.isEmpty {
                fillSignalVerticalGradient(in: ctx, rect: silBounds, startY: topPad, endY: baseY, stops: washStops, bands: 24)
            }
            if kind.isCost {
                drawCostHatchBands(
                    in: ctx, size: size, topPad: topPad, baseY: baseY, usableH: usableH, theme: theme,
                    accentCG: accentCG, accent2CG: accent2CG, accent3CG: accent3CG, accent4CG: accent4CG, inkPrimaryCG: inkPrimaryCG
                )
            }
            ctx.restoreGState()

            if kind.isCost {
                drawCostStipple(
                    in: ctx, size: size, outerPoints: outerPoints, topPad: topPad, baseY: baseY, usableH: usableH, theme: theme,
                    accentCG: accentCG, accent2CG: accent2CG, accent3CG: accent3CG, accent4CG: accent4CG, inkPrimaryCG: inkPrimaryCG
                )
            } else {
                drawTokenStipple(
                    in: ctx, size: size, outerPoints: outerPoints, topPad: topPad, baseY: baseY, usableH: usableH, theme: theme,
                    accentCG: accentCG, accent2CG: accent2CG, accent3CG: accent3CG, accent4CG: accent4CG, inkPrimaryCG: inkPrimaryCG
                )
            }

            let isoLayers = kind.isCost ? Array(ridge.layers.dropFirst().reversed()) : Array(ridge.layers.dropFirst().prefix(3).reversed())
            ctx.setLineWidth(kind.isCost ? 0.70 : 0.68)
            for layer in isoLayers where layer.points.count >= 2 {
                let strokeCG: CGColor
                if theme.isMultiColorSpectrum {
                    let baseCG = layer.factor < 0.28 ? accent4CG : (layer.factor < 0.54 ? accent3CG : (layer.factor < 0.78 ? accent2CG : accentCG))
                    let alpha = kind.isCost ? ((isDark ? 0.44 : 0.40) + 0.30 * layer.factor) : (isDark ? 0.62 : 0.56)
                    strokeCG = withAlphaScale(baseCG, CGFloat(alpha))
                } else if layer.factor < 0.72 {
                    strokeCG = withAlphaScale(accent2CG, CGFloat(0.29 + 0.25 * max(0, min(1, layer.factor / 0.72))))
                } else {
                    let alpha = kind.isCost ? ((isDark ? 0.34 : 0.28) + 0.24 * layer.factor) : (isDark ? 0.50 : 0.42)
                    strokeCG = withAlphaScale(accentCG, CGFloat(alpha))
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
                        signalRGBAStop(accentCG, alphaScale: isDark ? 0.26 : 0.13, loc: 0),
                        signalRGBAStop(accentCG, alphaScale: 0, loc: 0.64),
                    ]
                    strokeSignalPolylineVerticalGradient(
                        in: ctx,
                        points: mapped,
                        lineWidth: isDark ? (kind.isCost ? 4.5 : 3.8) : (kind.isCost ? 3.0 : 2.6),
                        clipRect: glowClip,
                        startY: topPad,
                        endY: baseY,
                        stops: glowStops,
                        bands: 12
                    )
                }
            }

            if isDark {
                ctx.setStrokeColor(withAlphaScale(inkPrimaryCG, 0.21))
                ctx.setLineWidth(kind.isCost ? 2.0 : 1.8)
                ctx.move(to: mapped[0])
                for pt in mapped.dropFirst() { ctx.addLine(to: pt) }
                ctx.strokePath()
            }

            if !crestBounds.isNull && !crestBounds.isEmpty {
                let crestStops: [SignalRGBAStop] = theme.isMultiColorSpectrum
                    ? [signalRGBAStop(accentCG, loc: 0), signalRGBAStop(accent2CG, loc: 0.40),
                       signalRGBAStop(accent3CG, loc: 0.72), signalRGBAStop(accent4CG, loc: 1)]
                    : [signalRGBAStop(accentCG, loc: 0), signalRGBAStop(inkPrimaryCG, alphaScale: 0.88, loc: 0.57),
                       signalRGBAStop(accent2CG, alphaScale: 0.81, loc: 1)]
                strokeSignalPolylineVerticalGradient(
                    in: ctx,
                    points: mapped,
                    lineWidth: kind.isCost ? 1.15 : 1.05,
                    clipRect: crestBounds,
                    startY: topPad,
                    endY: baseY,
                    stops: crestStops,
                    bands: 16
                )
            }
        }

        ctx.setFillColor(hairlineStrongCG)
        ctx.fill(CGRect(x: 0, y: baseY, width: size.width, height: 0.85))
    }

    /// Draws the 4-band horizontal hatch stripes directly as axis-aligned rects inside the already-clipped silhouette.
    private static func drawCostHatchBands(
        in ctx: CGContext,
        size: CGSize,
        topPad: CGFloat,
        baseY: CGFloat,
        usableH: CGFloat,
        theme: AGYTheme,
        accentCG: CGColor,
        accent2CG: CGColor,
        accent3CG: CGColor,
        accent4CG: CGColor,
        inkPrimaryCG: CGColor
    ) {
        let isDark = theme.isDark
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
                if x1 > x0 {
                    bandRects[bi].append(CGRect(x: x0, y: ry, width: x1 - x0, height: 0.65))
                }
                x += 8.7
            }
            sy += 3.6
            rowIdx += 1
        }
        let colors: [CGColor] = theme.isMultiColorSpectrum
            ? [withAlphaScale(accent4CG, isDark ? 0.22 : 0.16), withAlphaScale(accent3CG, isDark ? 0.24 : 0.18),
               withAlphaScale(accent2CG, isDark ? 0.22 : 0.16), withAlphaScale(accentCG, isDark ? 0.26 : 0.18)]
            : [withAlphaScale(accent2CG, isDark ? 0.14 : 0.11), withAlphaScale(accent2CG, isDark ? 0.19 : 0.15),
               withAlphaScale(inkPrimaryCG, 0.098), withAlphaScale(accentCG, isDark ? 0.22 : 0.16)]
        for i in 0..<4 where !bandRects[i].isEmpty {
            ctx.setFillColor(colors[i])
            ctx.fill(bandRects[i])
        }
    }

    private static func drawCostStipple(
        in ctx: CGContext,
        size: CGSize,
        outerPoints: [Point2D],
        topPad: CGFloat,
        baseY: CGFloat,
        usableH: CGFloat,
        theme: AGYTheme,
        accentCG: CGColor,
        accent2CG: CGColor,
        accent3CG: CGColor,
        accent4CG: CGColor,
        inkPrimaryCG: CGColor
    ) {
        let isDark = theme.isDark
        let step: CGFloat = 2.3, cols = Int(ceil(size.width / step)), rows = Int((baseY - topPad + 4) / step)
        var peak: [CGRect] = [], dense: [CGRect] = [], midLow: [CGRect] = [], valley: [CGRect] = []
        peak.reserveCapacity(256)
        dense.reserveCapacity(512)
        valley.reserveCapacity(1024)
        if theme.isMultiColorSpectrum { midLow.reserveCapacity(512) }

        let stepD = Double(step)
        let invWidth = 1.0 / Double(max(1, size.width))
        let lastSegIdx = max(0, outerPoints.count - 2)
        var segIdx = 0
        for ix in 0...cols {
            let px = CGFloat(ix) * step
            let nx = Double(px) * invWidth
            let crestNorm: Double
            if nx <= outerPoints[0].x {
                crestNorm = outerPoints[0].y
            } else if nx >= outerPoints[outerPoints.count - 1].x {
                crestNorm = outerPoints[outerPoints.count - 1].y
            } else {
                while segIdx < lastSegIdx && outerPoints[segIdx + 1].x < nx { segIdx += 1 }
                let p0 = outerPoints[segIdx], p1 = outerPoints[segIdx + 1], dx = p1.x - p0.x
                crestNorm = dx > 1e-9 ? p0.y + (p1.y - p0.y) * ((nx - p0.x) / dx) : p0.y
            }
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
                if theme.isMultiColorSpectrum {
                    let elev = Double(max(0, min(1, (baseY - gy) / usableH)))
                    if elev >= 0.72 { peak.append(r) } else if elev >= 0.48 { dense.append(r) } else if elev >= 0.24 { midLow.append(r) } else { valley.append(r) }
                } else {
                    if dist >= -2 && dist < 10 && crestNorm >= 0.70 { peak.append(r) } else if dist >= 0 && dist < 13 { dense.append(r) } else { valley.append(r) }
                }
            }
        }
        if !valley.isEmpty {
            ctx.setFillColor(withAlphaScale(theme.isMultiColorSpectrum ? accent4CG : accent2CG, isDark ? 0.56 : 0.48))
            ctx.fill(valley)
        }
        if !midLow.isEmpty {
            ctx.setFillColor(withAlphaScale(accent3CG, isDark ? 0.64 : 0.56))
            ctx.fill(midLow)
        }
        if !dense.isEmpty {
            ctx.setFillColor(withAlphaScale(theme.isMultiColorSpectrum ? accent2CG : inkPrimaryCG, isDark ? 0.68 : 0.60))
            ctx.fill(dense)
        }
        if !peak.isEmpty {
            ctx.setFillColor(withAlphaScale(accentCG, isDark ? 0.88 : 0.80))
            ctx.fill(peak)
        }
    }

    private static func drawTokenStipple(
        in ctx: CGContext,
        size: CGSize,
        outerPoints: [Point2D],
        topPad: CGFloat,
        baseY: CGFloat,
        usableH: CGFloat,
        theme: AGYTheme,
        accentCG: CGColor,
        accent2CG: CGColor,
        accent3CG: CGColor,
        accent4CG: CGColor,
        inkPrimaryCG: CGColor
    ) {
        let isDark = theme.isDark
        let cell: CGFloat = 2.5, cols = max(1, Int((size.width / cell).rounded())), stepX = size.width / CGFloat(cols), rows = Int((baseY - topPad + 2) / cell)
        var low: [CGRect] = [], midLow: [CGRect] = [], mid: [CGRect] = [], peak: [CGRect] = []
        low.reserveCapacity(1024)
        mid.reserveCapacity(512)
        peak.reserveCapacity(256)
        if theme.isMultiColorSpectrum { midLow.reserveCapacity(512) }

        let invWidth = 1.0 / Double(max(1, size.width))
        let lastSegIdx = max(0, outerPoints.count - 2)
        var segIdx = 0
        for ix in 0..<cols {
            let px = (CGFloat(ix) + 0.5) * stepX
            let nx = Double(px) * invWidth
            let crestNorm: Double
            if nx <= outerPoints[0].x {
                crestNorm = outerPoints[0].y
            } else if nx >= outerPoints[outerPoints.count - 1].x {
                crestNorm = outerPoints[outerPoints.count - 1].y
            } else {
                while segIdx < lastSegIdx && outerPoints[segIdx + 1].x < nx { segIdx += 1 }
                let p0 = outerPoints[segIdx], p1 = outerPoints[segIdx + 1], dx = p1.x - p0.x
                crestNorm = dx > 1e-9 ? p0.y + (p1.y - p0.y) * ((nx - p0.x) / dx) : p0.y
            }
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
                } else if theme.isMultiColorSpectrum {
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
        if !low.isEmpty {
            ctx.setFillColor(withAlphaScale(theme.isMultiColorSpectrum ? accent4CG : accent2CG, isDark ? 0.60 : 0.52))
            ctx.fill(low)
        }
        if !midLow.isEmpty {
            ctx.setFillColor(withAlphaScale(accent3CG, isDark ? 0.68 : 0.58))
            ctx.fill(midLow)
        }
        if !mid.isEmpty {
            ctx.setFillColor(withAlphaScale(theme.isMultiColorSpectrum ? accent2CG : inkPrimaryCG, isDark ? 0.68 : 0.60))
            ctx.fill(mid)
        }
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
                    ctx.setFillColor(accentCG)
                    ctx.fill(glowRects)
                    ctx.endTransparencyLayer()
                    ctx.restoreGState()
                }
            }
            ctx.setFillColor(withAlphaScale(accentCG, isDark ? 0.96 : 0.92))
            ctx.fill(peak)
        }
    }

    fileprivate static func drawFocusedSubPlot(
        in ctx: CGContext,
        size: CGSize,
        kind: SignalPlotKind,
        baseMaxValue: Double,
        fRidge: TopographicRidgeResult,
        theme: AGYTheme
    ) {
        let topPad = kind.topPad, baseY = size.height - 1, usableH = max(20, baseY - topPad), isDark = theme.isDark
        guard baseMaxValue > 0, (kind.isCost ? fRidge.maxValue > 0 : true), let fOuter = fRidge.layers.first, fOuter.points.count >= 2 else { return }
        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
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
                let nx = Double(px) * invWidth
                let rawNorm: Double
                if nx <= pts[0].x {
                    rawNorm = pts[0].y
                } else if nx >= pts[pts.count - 1].x {
                    rawNorm = pts[pts.count - 1].y
                } else {
                    while segIdx < lastSegIdx && pts[segIdx + 1].x < nx { segIdx += 1 }
                    let p0 = pts[segIdx], p1 = pts[segIdx + 1], dx = p1.x - p0.x
                    rawNorm = dx > 1e-9 ? p0.y + (p1.y - p0.y) * ((nx - p0.x) / dx) : p0.y
                }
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
                ctx.setFillColor(withAlphaScale(accentCG, isDark ? 0.64 : 0.54))
                ctx.fill(dots)
            }
        }

        ctx.setLineWidth(kind.isCost ? 0.7 : 0.55)
        for sub in fRidge.layers.dropFirst() where sub.points.count >= 2 {
            ctx.setStrokeColor(withAlphaScale(accentCG, CGFloat(0.34 * sub.factor)))
            ctx.move(to: toPt(sub.points[0]))
            for pt in sub.points.dropFirst() { ctx.addLine(to: toPt(pt)) }
            ctx.strokePath()
        }

        let crest = CGMutablePath()
        crest.addLines(between: mapped)
        if isDark {
            ctx.setStrokeColor(withAlphaScale(accentCG, 0.31))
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
    let dailyKey: [Int]
    let avgValue: Double
    let ridge: TopographicRidgeResult
    let width: CGFloat
    let height: CGFloat

    @Environment(\.agyTheme) private var theme

    static func == (lhs: SignalPlotStaticArtwork, rhs: SignalPlotStaticArtwork) -> Bool {
        lhs.kind == rhs.kind
            && lhs.dailyKey == rhs.dailyKey
            && lhs.avgValue == rhs.avgValue
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }

    var body: some View {
        let scale: Double = kind.isCost ? 1000.0 : 1.0
        let artKey = TelemetryArtKey("signalPlot", ints: [kind.isCost ? 0 : 1, safeRoundedInt(avgValue * scale, min: 0)] + dailyKey, theme: theme.cacheKey)
        let currentTheme = theme
        CachedCGTelemetryArtwork(key: artKey, width: width, height: height) { ctx, size in
            TopographicSignalPlot.drawStaticPlot(in: ctx, size: size, kind: kind, ridge: ridge, avgValue: avgValue, theme: currentTheme)
        }
    }
}

private struct SignalPlotFocusedLayer: View {
    let staticArtwork: SignalPlotStaticArtwork
    let kind: SignalPlotKind
    let width: CGFloat
    let height: CGFloat
    let baseRidge: TopographicRidgeResult
    let dataDigest: UInt64
    let daysInMonth: Int
    let dayLookup: [Int: DailyUsage]
    let totalVals: [Double]
    let baseTopCode: [String?]
    let baseCacheHit: [Int?]
    let staticFocusedModelId: String?
    let usesObservable: Bool
    let focusCache: SignalPlotFocusCache
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? staticFocusedModelId : focusObservable.focusedModelId)
            : staticFocusedModelId
        let focusedSnapshot = effectiveFocusedId.map { fid in
            focusCache.snapshot(
                for: fid,
                dataDigest: dataDigest,
                kind: kind,
                daysInMonth: daysInMonth,
                dayLookup: dayLookup,
                totalVals: totalVals,
                baseTopCode: baseTopCode,
                baseCacheHit: baseCacheHit
            )
        }
        let scale: Double = kind.isCost ? 1000.0 : 1.0
        let currentTheme = theme

        ZStack {
            staticArtwork
                .equatable()
                .opacity(effectiveFocusedId != nil ? 0.24 : 1.0)
                .allowsHitTesting(false)

            if let snap = focusedSnapshot {
                let focusArtKey = TelemetryArtKey(
                    "signalPlotFocus",
                    ints: [kind.isCost ? 0 : 1, safeRoundedInt(baseRidge.maxValue * scale, min: 0)] + snap.focusedKey,
                    strings: [snap.modelId],
                    theme: currentTheme.cacheKey
                )
                CachedCGTelemetryArtwork(key: focusArtKey, width: width, height: height) { ctx, size in
                    TopographicSignalPlot.drawFocusedSubPlot(
                        in: ctx,
                        size: size,
                        kind: kind,
                        baseMaxValue: baseRidge.maxValue,
                        fRidge: snap.focusedRidge,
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
private func signalHeaderText(
    kind: SignalPlotKind,
    day: Int,
    pinned: Bool,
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
    let cliffs = (idx >= 0 && idx < dayCacheCliffs.count) ? dayCacheCliffs[idx] : 0
    return SignalHoverHeaderText(
        main: String(format: "%@D%02d · %@%@", pinned ? "◆ " : "", day, formatted, suffix),
        cliff: (!kind.isCost && cliffs > 0) ? "· CLIFF \(cliffs)" : nil
    )
}

private func signalMonoTextSize(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGSize {
    guard !text.isEmpty else { return .zero }
    let font = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    return CGSize(width: width, height: ascent + descent + leading)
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
    let kind: SignalPlotKind
    let daysInMonth: Int
    let totalVals: [Double]
    let baseTopCode: [String?]
    let baseCacheHit: [Int?]
    let dayCacheCliffs: [Int]
    let dayLookup: [Int: DailyUsage]
    let dataDigest: UInt64
    let selectedDay: Int?
    let avgText: String
    let maxText: String
    let staticFocusedModelId: String?
    let usesObservable: Bool
    let focusCache: SignalPlotFocusCache
    let headerChannel: DirectHeaderBadgeChannel
    let badgeMemo: SignalHeaderBadgeMemo
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? staticFocusedModelId : focusObservable.focusedModelId)
            : staticFocusedModelId
        let focusedSnap = effectiveFocusedId.map { fid in
            focusCache.snapshot(
                for: fid,
                dataDigest: dataDigest,
                kind: kind,
                daysInMonth: daysInMonth,
                dayLookup: dayLookup,
                totalVals: totalVals,
                baseTopCode: baseTopCode,
                baseCacheHit: baseCacheHit
            )
        }
        let activeValues = focusedSnap?.activeValues ?? totalVals
        let dayTopCode = focusedSnap?.dayTopCode ?? baseTopCode
        let dayCacheHit = focusedSnap?.dayCacheHit ?? baseCacheHit
        let resting: SignalHeaderResting = {
            if let day = selectedDay, day >= 1, day <= daysInMonth {
                let t = signalHeaderText(kind: kind, day: day, pinned: true, activeValues: activeValues, dayTopCode: dayTopCode, dayCacheHit: dayCacheHit, dayCacheCliffs: dayCacheCliffs)
                return .pinned(text: t.main, cliffs: kind.isCost ? 0 : dayCacheCliffs[day - 1])
            } else if let code = focusedSnap?.focusedCode {
                return .isolated(code: code)
            }
            return .summary(avg: "\(String(format: loc("avgFmt"), avgText))/D", max: "· \(String(format: loc("maxFmt"), maxText))")
        }()

        if isStaticRender {
            fallback(resting)
        } else {
            let resolved = badgeMemo.resolve(resting: resting, theme: theme, dataDigest: dataDigest, focusedId: effectiveFocusedId) {
                buildResting(resting, activeValues: activeValues, dayTopCode: dayTopCode, dayCacheHit: dayCacheHit)
            }
            DirectHeaderBadgeView(channel: headerChannel, restingBadge: resolved.badge, height: 12) {
                fallback(resting)
            }
            .frame(width: resolved.slotWidth, height: 12, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func fallback(_ resting: SignalHeaderResting) -> some View {
        Group {
            switch resting {
            case .pinned(let text, let cliffs):
                HStack(spacing: 3) {
                    monoText(text, 8, weight: .semibold, color: theme.accent, tabular: true).lineLimit(1)
                    if cliffs > 0 {
                        monoText("· CLIFF \(cliffs)", 8, weight: .semibold, color: theme.signalAmber, tabular: true).lineLimit(1)
                    }
                }
            case .isolated(let code):
                monoText("\(code) · ISOLATED", 8, weight: .semibold, color: theme.accent).lineLimit(1)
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
        activeValues: [Double],
        dayTopCode: [String?],
        dayCacheHit: [Int?]
    ) -> (badge: CGRasterizedBadge?, slotWidth: CGFloat) {
        let isDark = theme.isDark
        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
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
            acc + signalMonoTextSize(e.element.text, size: 8, weight: e.element.weight).width + (e.offset > 0 ? 3 : 0)
        }
        var widest = max(badge?.size.width ?? 0, restingMeasured)
        // Widest hover readout across the month keeps the slot width stable during sweeps.
        let mainW8 = signalMonoTextSize("0", size: 8, weight: .semibold).width
        for day in 1...max(1, daysInMonth) where day <= daysInMonth {
            let t = signalHeaderText(kind: kind, day: day, pinned: false, activeValues: activeValues, dayTopCode: dayTopCode, dayCacheHit: dayCacheHit, dayCacheCliffs: dayCacheCliffs)
            var w = CGFloat(t.main.count) * mainW8
            if let c = t.cliff { w += 3 + CGFloat(c.count) * mainW8 }
            widest = max(widest, w)
        }
        return (badge, ceil(widest) + 2)
    }
}

// MARK: - SpecimenExporter Static Overlay (telemetryStaticRender == true, pixel-identical legacy Canvas)

private struct SignalPlotStaticOverlay: View {
    let kind: SignalPlotKind
    let daysInMonth: Int
    let totalVals: [Double]
    let baseTopCode: [String?]
    let baseCacheHit: [Int?]
    let dayLookup: [Int: DailyUsage]
    let dataDigest: UInt64
    let maxValue: Double
    let ridge: TopographicRidgeResult
    let selectedDay: Int?
    let staticFocusedModelId: String?
    let focusCache: SignalPlotFocusCache

    @Environment(\.agyTheme) private var theme

    var body: some View {
        let focusedSnap = staticFocusedModelId.map { fid in
            focusCache.snapshot(
                for: fid,
                dataDigest: dataDigest,
                kind: kind,
                daysInMonth: daysInMonth,
                dayLookup: dayLookup,
                totalVals: totalVals,
                baseTopCode: baseTopCode,
                baseCacheHit: baseCacheHit
            )
        }
        let activeValues = focusedSnap?.activeValues ?? totalVals
        let dayCacheHit = focusedSnap?.dayCacheHit ?? baseCacheHit
        let focusedRidge = focusedSnap?.focusedRidge

        Canvas { context, size in
            drawOverlay(
                in: context,
                size: size,
                activeValues: activeValues,
                dayCacheHit: dayCacheHit,
                focusedRidge: focusedRidge,
                focusedModelId: staticFocusedModelId
            )
        }
        .padding(.horizontal, -9)
        .allowsHitTesting(false)
    }

    private func drawOverlay(
        in context: GraphicsContext,
        size: CGSize,
        activeValues: [Double],
        dayCacheHit: [Int?],
        focusedRidge: TopographicRidgeResult?,
        focusedModelId: String?
    ) {
        let bleedX: CGFloat = 9, plotMinX = bleedX, plotW = max(1, size.width - 2 * bleedX), plotMaxX = plotMinX + plotW
        let topPad = kind.topPad, baseY = size.height - 1, usableH = max(20, baseY - topPad), count = max(1, daysInMonth)
        let outerPoints = ridge.layers.first?.points ?? []
        func toPt(_ p: Point2D) -> CGPoint { CGPoint(x: plotMinX + CGFloat(p.x) * plotW, y: baseY - CGFloat(p.y) * usableH) }
        func drawHUD(l1: String, l2: String, l2Col: Color, right: Bool, refX: CGFloat, refY: CGFloat, gap: CGFloat, withBackdrop: Bool = false) {
            let r1 = context.resolve(monoText(l1, 8, weight: .semibold, color: theme.accent)), r2 = context.resolve(monoText(l2, 6.8, color: l2Col))
            let s1 = r1.measure(in: size), s2 = r2.measure(in: size), w = max(s1.width, s2.width)
            let pad: CGFloat = (kind.isCost && !withBackdrop) ? 2 : 5, minX = plotMinX + pad, maxX = plotMaxX - pad
            let rightLimit = max(minX, maxX - w)
            let leftLimit = min(maxX, minX + w)
            let tagX = right ? min(rightLimit, max(minX, refX + gap)) : max(leftLimit, min(maxX, refX - gap))
            if !kind.isCost || withBackdrop {
                let mw = w + 6
                let rawMX = right ? (tagX - 3) : (tagX - mw + 3)
                let maxMX = max(plotMinX + 2, plotMaxX - 2 - mw)
                let mx = min(max(plotMinX + 2, rawMX), maxMX)
                context.fillRect(CGRect(x: mx, y: refY - s1.height * 0.5 - 1, width: mw, height: s1.height + s2.height + 3), color: theme.canvas.opacity(0.85))
            }
            let anc: UnitPoint = right ? .leading : .trailing
            context.draw(r1, at: CGPoint(x: tagX, y: refY), anchor: anc)
            context.draw(r2, at: CGPoint(x: tagX, y: refY + 8.8), anchor: anc)
        }

        func anchorFor(day: Int) -> Point2D {
            let idx = day - 1
            if !kind.isCost, let fRidge = focusedRidge {
                if idx >= 0, idx < fRidge.dayAnchors.count {
                    let fa = fRidge.dayAnchors[idx]
                    return Point2D(x: fa.x, y: fa.y * (maxValue > 0 ? min(1.0, fRidge.maxValue / maxValue) : 0))
                }
                return Point2D(x: InstrumentMath.normalizedDayX(day: day, daysInMonth: count), y: 0)
            } else if idx >= 0, idx < ridge.dayAnchors.count { return ridge.dayAnchors[idx] }
            let nx = InstrumentMath.normalizedDayX(day: day, daysInMonth: count)
            return Point2D(x: nx, y: sampleRidgeCrestNormY(outerPoints: outerPoints, at: nx))
        }
        func diamondPath(at center: CGPoint, radius r: CGFloat) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: center.x, y: center.y - r))
            p.addLine(to: CGPoint(x: center.x + r, y: center.y))
            p.addLine(to: CGPoint(x: center.x, y: center.y + r))
            p.addLine(to: CGPoint(x: center.x - r, y: center.y))
            p.closeSubpath()
            return p
        }

        if let sel = selectedDay, sel >= 1, sel <= count {
            let sAnchor = anchorFor(day: sel), sPt = toPt(sAnchor)
            let lineAlpha: Double = 0.68
            context.strokeLine(CGPoint(x: sPt.x, y: 0), CGPoint(x: sPt.x, y: sPt.y), color: theme.accent.opacity(lineAlpha * 0.55), lineWidth: 0.75, dash: [2, 2.5])
            context.strokeLine(sPt, CGPoint(x: sPt.x, y: baseY), color: theme.accent.opacity(lineAlpha), lineWidth: 1.15)
            if theme.isDark { context.fillCircle(at: sPt, radius: 7.5, color: theme.accent.opacity(0.18)) }
            context.fill(diamondPath(at: sPt, radius: 3.8), with: .color(theme.accent.opacity(0.96)))
            context.fill(diamondPath(at: CGPoint(x: sPt.x, y: baseY), radius: 2.1), with: .color(theme.accent.opacity(0.9)))

            let idx = sel - 1, val = idx < activeValues.count ? activeValues[idx] : 0
            let valStr = kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased()
            let l1 = String(format: "◆ D%02d  %@", sel, valStr)
            let l2 = (!kind.isCost ? dayCacheHit[idx].map { String(format: "HIT %d%%  PIN", $0) } : nil) ?? String(format: "X%.2f  Y%.2f", sAnchor.x, sAnchor.y)
            drawHUD(l1: l1, l2: l2, l2Col: theme.inkMuted, right: sAnchor.x < 0.62, refX: sPt.x, refY: max(11, min(baseY - 18, sPt.y - 7)), gap: 10, withBackdrop: true)
        } else if focusedModelId == nil, let pIdx = ridge.peakIndex, pIdx < ridge.dayAnchors.count, (kind.isCost || ridge.peakValue > 0) {
            let a = ridge.dayAnchors[pIdx], pt = toPt(a), r: CGFloat = kind.isCost ? 6.5 : 6.0
            if theme.isDark { context.fillCircle(at: pt, radius: 8, color: theme.accent.opacity(0.18)) }
            context.strokeLine(CGPoint(x: pt.x, y: pt.y + r), CGPoint(x: pt.x, y: baseY), color: theme.accent.opacity(0.32), lineWidth: 0.75, dash: [2, 2.5])
            context.strokeReticle(at: pt, radius: r, arm: 3.1, color: theme.accent.opacity(0.90), lineWidth: 0.85)
            context.fillRect(.centered(at: pt, size: 3.5), color: theme.accent)
            let right = a.x < 0.62, elbowX = pt.x + (right ? 17 : -17), elbowY = max(10, pt.y - 5.5)
            var leader = Path()
            leader.addPolyline([CGPoint(x: pt.x + (right ? r + 1 : -(r + 1)), y: pt.y), CGPoint(x: elbowX, y: elbowY), CGPoint(x: elbowX + (right ? 6.8 : -6.8), y: elbowY)])
            context.stroke(leader, with: .color(theme.accent.opacity(0.75)), lineWidth: 0.75)
            let pkVal = kind.isCost ? formatCost(ridge.peakValue) : formatTokensShort(safeRoundedInt(ridge.peakValue, min: 0)).uppercased()
            drawHUD(l1: String(format: "PK.%02d  %@", pIdx + 1, pkVal), l2: String(format: "X%.2f  Y%.2f", a.x, a.y),
                    l2Col: theme.inkMuted, right: right, refX: elbowX, refY: elbowY - 0.8, gap: 9.5)
        }
    }
}

// MARK: - Pure AppKit NSView + GPU CoreAnimation Hover Engine (TopographicSignalPlot)

private struct SignalHUDLayout {
    let l1: String, l2: String
    let l1Color: CGColor, l2Color: CGColor
    let tagX: CGFloat, refY: CGFloat, right: Bool
    let backdrop: CGRect?
    let bounds: CGRect
}

/// Exact CoreGraphics port of the legacy `drawHUD` clamping / bleed / left-right / backdrop logic.
private func layoutSignalHUD(
    l1: String, l2: String, l1Color: CGColor, l2Color: CGColor,
    right: Bool, refX: CGFloat, refY: CGFloat, gap: CGFloat, withBackdrop: Bool,
    isCost: Bool, plotMinX: CGFloat, plotMaxX: CGFloat
) -> SignalHUDLayout {
    let s1 = signalMonoTextSize(l1, size: 8, weight: .semibold), s2 = signalMonoTextSize(l2, size: 6.8, weight: .regular)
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

/// Renders view-coordinate CG drawing clipped to `rect` into a crisp top-left-origin CGImage.
private func renderSignalLayerImage(rect: CGRect, scale: CGFloat, draw: (CGContext) -> Void) -> (image: CGImage, frame: CGRect)? {
    guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite else { return nil }
    let r = CGRect(x: floor(rect.minX), y: floor(rect.minY), width: ceil(rect.maxX) - floor(rect.minX), height: ceil(rect.maxY) - floor(rect.minY))
    guard r.width >= 1, r.height >= 1, r.width <= 4096, r.height <= 4096, scale.isFinite, scale > 0 else { return nil }
    let wPx = max(1, Int((r.width * scale).rounded())), hPx = max(1, Int((r.height * scale).rounded()))
    guard let ctx = CGContext(
        data: nil, width: wPx, height: hPx, bitsPerComponent: 8, bytesPerRow: 0,
        space: signalSRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSubpixelPositioning(true)
    ctx.setShouldSubpixelPositionFonts(true)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 0, y: r.height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.translateBy(x: -r.minX, y: -r.minY)
    draw(ctx)
    guard let img = ctx.makeImage() else { return nil }
    return (img, r)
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

private struct SignalOverlayInputs {
    let kind: SignalPlotKind
    let daysInMonth: Int
    let totalVals: [Double]
    let baseTopCode: [String?]
    let baseCacheHit: [Int?]
    let dayCacheCliffs: [Int]
    let dayLookup: [Int: DailyUsage]
    let dataDigest: UInt64
    let maxValue: Double
    let ridge: TopographicRidgeResult
    let selectedDay: Int?
    let inspectionScope: String
    let cursorToken: String
    let staticFocusedModelId: String?
    let usesObservable: Bool
}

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
private final class SignalPlotCAOverlayNSView: NSView {
    static let bleedX: CGFloat = 9

    private struct BuildKey: Equatable {
        let kind: SignalPlotKind
        let daysInMonth: Int
        let dataDigest: UInt64
        let theme: AGYTheme.CacheKey
        let selectedDay: Int?
        let focusedId: String?
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
    }
    private struct SnapshotKey: Equatable { let focusedId: String?; let dataDigest: UInt64; let kind: SignalPlotKind }
    private struct StateKey: Equatable { let hovering: Bool; let onSelected: Bool }
    private struct HUDEntry { let image: CGImage; let frame: CGRect }

    private var inputs: SignalOverlayInputs?
    private var theme: AGYTheme?
    private var hapticsEnabled = false
    private var isPanelVisible = true
    private var onSelectDay: ((Int, DailyUsage?) -> Void)?
    private var focusCache: SignalPlotFocusCache?
    private weak var headerChannel: DirectHeaderBadgeChannel?
    private weak var observedFocus: ModelFocusObservable?
    private var focusSubscription: AnyCancellable?
    private var observedFocusedId: String?
    private var focusedId: String?
    private var snapshotKey: SnapshotKey?
    private var snapshot: SignalPlotFocusedSnapshot?

    private var builtKey: BuildKey?
    private var appliedState: StateKey?
    private var currentHoveredDay: Int?
    private var mouseDownPt: CGPoint?
    private var cursorActive = false
    private var cursorToken: String?
    private var trackingArea: NSTrackingArea?
    private var hudCache: [Int: HUDEntry] = [:]
    private var headerCache: [Int: CGRasterizedBadge] = [:]
    private var peakAvailable = false
    private var selectedValid: Int?
    private var selPoint: CGPoint = .zero
    private var selActiveDiamond: CGPath?
    private var selDimDiamond: CGPath?

    // 120Hz continuous ridge glide state.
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

    private var isDark = true
    private var accentCG: CGColor = CGColor(gray: 1, alpha: 1)
    private var canvasCG: CGColor = CGColor(gray: 0, alpha: 1)
    private var inkSecondaryCG: CGColor = CGColor(gray: 0.7, alpha: 1)
    private var inkMutedCG: CGColor = CGColor(gray: 0.5, alpha: 1)
    private var signalAmberCG: CGColor = CGColor(red: 1, green: 0.7, blue: 0, alpha: 1)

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
    private let dotLayer = makeNoActionLayer()
    private let hudLayer = makeNoActionLayer()

    private var allLayers: [CALayer] {
        [peakLayer, selGlowLayer, selUpperLayer, selLowerLayer, selDiamondLayer, selBaseDiamondLayer, selHUDLayer,
         vLineLayer, hDashLayer, dropBarLayer, reticleLayer, dotLayer, hudLayer]
    }
    private var hoverLayers: [CALayer] { [vLineLayer, hDashLayer, dropBarLayer, reticleLayer, dotLayer, hudLayer] }
    private var selLayers: [CALayer] { [selGlowLayer, selUpperLayer, selLowerLayer, selDiamondLayer, selBaseDiamondLayer, selHUDLayer] }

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
        for l in [hDashLayer, reticleLayer] as [CALayer] {
            l.anchorPoint = .zero
            l.bounds = .zero
        }
        hDashLayer.fillColor = nil
        hDashLayer.lineWidth = 0.75
        hDashLayer.lineDashPattern = [2, 2.5]
        reticleLayer.fillColor = nil
        reticleLayer.lineWidth = 0.85
        selUpperLayer.fillColor = nil
        selUpperLayer.lineWidth = 0.75
        selUpperLayer.lineDashPattern = [2, 2.5]
        dotLayer.bounds = CGRect(x: 0, y: 0, width: 3.8, height: 3.8)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        if glideEngaged, Thread.isMainThread {
            let id = ObjectIdentifier(self)
            MainActor.assumeIsolated { PointerWakeBus.shared.unregister(id: id) }
        }
    }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var interactiveRect: CGRect { bounds.insetBy(dx: Self.bleedX, dy: 0) }
    private var activeHitRect: CGRect { interactiveRect.intersection(visibleRect) }
    private var plotMinX: CGFloat { Self.bleedX }
    private var plotW: CGFloat { max(1, bounds.width - 2 * Self.bleedX) }
    private var plotMaxX: CGFloat { plotMinX + plotW }
    private var baseY: CGFloat { bounds.height - 1 }
    private var currentScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0 }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, isPanelVisible, let sv = superview else { return nil }
        return activeHitRect.contains(convert(point, from: sv)) ? self : nil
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
        if newWindow == nil || (window != nil && newWindow !== window) {
            endHover()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rebuildIfNeeded() }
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
            endHover()
        } else if let day = currentHoveredDay, day > next.daysInMonth {
            endHover()
        }
        if self.headerChannel !== headerChannel {
            self.headerChannel?.setHoverBadge(nil)
            self.headerChannel = headerChannel
        }
        self.inputs = next
        self.theme = theme
        self.hapticsEnabled = hapticsEnabled
        self.onSelectDay = onSelectDay
        if onSelectDay == nil { mouseDownPt = nil }
        self.focusCache = focusCache
        self.cursorToken = next.cursorToken
        self.isPanelVisible = isPanelVisible
        if !isPanelVisible { endHover() }

        if next.usesObservable {
            if observedFocus !== focusObservable {
                observedFocus = focusObservable
                observedFocusedId = focusObservable.focusedModelId
                focusSubscription = focusObservable.$focusedModelId
                    .removeDuplicates()
                    .sink { [weak self] id in
                        guard let self else { return }
                        guard id != self.observedFocusedId else { return }
                        self.observedFocusedId = id
                        self.refreshFocus()
                    }
            }
        } else if focusSubscription != nil || observedFocus != nil {
            focusSubscription = nil
            observedFocus = nil
            observedFocusedId = nil
        }
        syncCursor()
        refreshFocus()
    }

    func teardown() {
        mouseDownPt = nil
        endHover()
        focusSubscription = nil
        observedFocus = nil
        onSelectDay = nil
    }

    private func refreshFocus() {
        guard let inputs else { return }
        let fid = inputs.usesObservable ? observedFocusedId : inputs.staticFocusedModelId
        let key = SnapshotKey(focusedId: fid, dataDigest: inputs.dataDigest, kind: inputs.kind)
        if key != snapshotKey {
            snapshotKey = key
            focusedId = fid
            snapshot = fid.flatMap { id in
                focusCache?.snapshot(
                    for: id,
                    dataDigest: inputs.dataDigest,
                    kind: inputs.kind,
                    daysInMonth: inputs.daysInMonth,
                    dayLookup: inputs.dayLookup,
                    totalVals: inputs.totalVals,
                    baseTopCode: inputs.baseTopCode,
                    baseCacheHit: inputs.baseCacheHit
                )
            }
        }
        rebuildIfNeeded()
    }

    // MARK: Static GPU layer build (data / theme / size / selection / focus change only)

    private func rebuildIfNeeded() {
        guard let inputs, let theme, bounds.width > 2 * Self.bleedX, bounds.height > 2 else { return }
        let key = BuildKey(
            kind: inputs.kind, daysInMonth: inputs.daysInMonth, dataDigest: inputs.dataDigest, theme: theme.cacheKey,
            selectedDay: inputs.selectedDay, focusedId: focusedId, width: bounds.width, height: bounds.height, scale: currentScale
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

    private func toPt(_ p: Point2D, kind: SignalPlotKind) -> CGPoint {
        let usableH = max(20, baseY - kind.topPad)
        return CGPoint(x: plotMinX + CGFloat(p.x) * plotW, y: baseY - CGFloat(p.y) * usableH)
    }

    private func anchorFor(day: Int, inputs: SignalOverlayInputs) -> Point2D {
        let idx = day - 1, ridge = inputs.ridge
        if !inputs.kind.isCost, let fRidge = snapshot?.focusedRidge {
            if idx >= 0, idx < fRidge.dayAnchors.count {
                let fa = fRidge.dayAnchors[idx]
                return Point2D(x: fa.x, y: fa.y * (inputs.maxValue > 0 ? min(1.0, fRidge.maxValue / inputs.maxValue) : 0))
            }
            return Point2D(x: InstrumentMath.normalizedDayX(day: day, daysInMonth: max(1, inputs.daysInMonth)), y: 0)
        } else if idx >= 0, idx < ridge.dayAnchors.count {
            return ridge.dayAnchors[idx]
        }
        let nx = InstrumentMath.normalizedDayX(day: day, daysInMonth: max(1, inputs.daysInMonth))
        return Point2D(x: nx, y: sampleRidgeCrestNormY(outerPoints: ridge.layers.first?.points ?? [], at: nx))
    }

    private func buildStaticLayers(inputs: SignalOverlayInputs, theme: AGYTheme) {
        isDark = theme.isDark
        accentCG = resolveCGColor(theme.accent, isDark: isDark)
        canvasCG = resolveCGColor(theme.canvas, isDark: isDark)
        inkSecondaryCG = resolveCGColor(theme.inkSecondary, isDark: isDark)
        inkMutedCG = resolveCGColor(theme.inkMuted, isDark: isDark)
        signalAmberCG = resolveCGColor(theme.signalAmber, isDark: isDark)
        let scale = currentScale
        builtScale = scale
        layer?.contentsScale = scale
        for l in allLayers { l.contentsScale = scale }

        let kind = inputs.kind, by = baseY, count = max(1, inputs.daysInMonth)

        // Continuous glide curve: the exact outer crest the static artwork strokes (focused Tokens ridge is
        // rescaled against the base max exactly like `drawFocusedSubPlot` / `anchorFor`; a 0-token focused
        // model keeps an empty curve and 0 scale so it never floats on the dimmed total curve).
        if !kind.isCost, let fRidge = snapshot?.focusedRidge {
            activeOuterPoints = fRidge.layers.first?.points ?? []
            activeYScale = (inputs.maxValue > 0 && fRidge.maxValue > 0) ? min(1.0, fRidge.maxValue / inputs.maxValue) : 0
        } else {
            activeOuterPoints = inputs.ridge.layers.first?.points ?? []
            activeYScale = 1.0
        }

        // Hover crosshair layers (moved via frame/position only during sweeps).
        vLineLayer.backgroundColor = withAlphaScale(accentCG, 0.55)
        hDashLayer.strokeColor = withAlphaScale(accentCG, 0.36)
        let hp = CGMutablePath()
        hp.move(to: CGPoint(x: plotMinX, y: 0))
        hp.addLine(to: CGPoint(x: plotMaxX, y: 0))
        hDashLayer.path = hp
        dropBarLayer.backgroundColor = accentCG
        reticleLayer.strokeColor = accentCG
        reticleLayer.path = signalReticleCGPath(center: .zero, radius: kind.isCost ? 6.5 : 6.0, arm: 3.1)
        dotLayer.backgroundColor = accentCG

        // Selected-day marker layers.
        selectedValid = inputs.selectedDay.flatMap { (1...count).contains($0) ? $0 : nil }
        selHUDLayer.contents = nil
        if let sel = selectedValid {
            let sAnchor = anchorFor(day: sel, inputs: inputs), sPt = toPt(sAnchor, kind: kind)
            selPoint = sPt
            let up = CGMutablePath()
            up.move(to: CGPoint(x: sPt.x, y: 0))
            up.addLine(to: sPt)
            selUpperLayer.path = up
            selGlowLayer.path = CGPath(ellipseIn: .centered(at: sPt, radius: 7.5), transform: nil)
            selGlowLayer.fillColor = withAlphaScale(accentCG, 0.18)
            selActiveDiamond = signalDiamondCGPath(at: sPt, radius: 3.8)
            selDimDiamond = signalDiamondCGPath(at: sPt, radius: 2.9)
            selBaseDiamondLayer.path = signalDiamondCGPath(at: CGPoint(x: sPt.x, y: by), radius: 2.1)

            let values = snapshot?.activeValues ?? inputs.totalVals
            let hits = snapshot?.dayCacheHit ?? inputs.baseCacheHit
            let idx = sel - 1, val = idx < values.count ? values[idx] : 0
            let valStr = kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased()
            let l1 = String(format: "◆ D%02d  %@", sel, valStr)
            let hit: Int? = idx < hits.count ? hits[idx] : nil
            let l2 = (!kind.isCost ? hit.map { String(format: "HIT %d%%  PIN", $0) } : nil) ?? String(format: "X%.2f  Y%.2f", sAnchor.x, sAnchor.y)
            let hud = layoutSignalHUD(
                l1: l1, l2: l2, l1Color: accentCG, l2Color: inkMutedCG, right: sAnchor.x < 0.62,
                refX: sPt.x, refY: max(11, min(by - 18, sPt.y - 7)), gap: 10, withBackdrop: true,
                isCost: kind.isCost, plotMinX: plotMinX, plotMaxX: plotMaxX
            )
            let backdrop = withAlphaScale(canvasCG, 0.85)
            if let art = renderSignalLayerImage(rect: hud.bounds, scale: scale, draw: { drawSignalHUD(hud, in: $0, backdropColor: backdrop) }) {
                selHUDLayer.contents = art.image
                selHUDLayer.frame = art.frame
            }
        }

        // Resting peak annotation (single pre-rasterized CGImage, hidden while hovering).
        peakAvailable = false
        peakLayer.contents = nil
        let ridge = inputs.ridge
        if selectedValid == nil, focusedId == nil, let pIdx = ridge.peakIndex, pIdx < ridge.dayAnchors.count, (kind.isCost || ridge.peakValue > 0) {
            let a = ridge.dayAnchors[pIdx], pt = toPt(a, kind: kind), r: CGFloat = kind.isCost ? 6.5 : 6.0
            let right = a.x < 0.62, elbowX = pt.x + (right ? 17 : -17), elbowY = max(10, pt.y - 5.5)
            let leaderPts = [CGPoint(x: pt.x + (right ? r + 1 : -(r + 1)), y: pt.y), CGPoint(x: elbowX, y: elbowY), CGPoint(x: elbowX + (right ? 6.8 : -6.8), y: elbowY)]
            let pkVal = kind.isCost ? formatCost(ridge.peakValue) : formatTokensShort(safeRoundedInt(ridge.peakValue, min: 0)).uppercased()
            let hud = layoutSignalHUD(
                l1: String(format: "PK.%02d  %@", pIdx + 1, pkVal), l2: String(format: "X%.2f  Y%.2f", a.x, a.y),
                l1Color: accentCG, l2Color: inkMutedCG, right: right, refX: elbowX, refY: elbowY - 0.8, gap: 9.5, withBackdrop: false,
                isCost: kind.isCost, plotMinX: plotMinX, plotMaxX: plotMaxX
            )
            var bbox = CGRect.centered(at: pt, radius: 9).union(CGRect(x: pt.x - 1, y: pt.y, width: 2, height: max(1, by - pt.y + 1))).union(hud.bounds)
            for lp in leaderPts { bbox = bbox.union(CGRect.centered(at: lp, radius: 1.5)) }
            let accent = accentCG, dark = isDark, backdrop = withAlphaScale(canvasCG, 0.85)
            let reticle = signalReticleCGPath(center: pt, radius: r, arm: 3.1)
            if let art = renderSignalLayerImage(rect: bbox, scale: scale, draw: { ctx in
                if dark {
                    ctx.setFillColor(withAlphaScale(accent, 0.18))
                    ctx.fillEllipse(in: .centered(at: pt, radius: 8))
                }
                ctx.saveGState()
                ctx.setStrokeColor(withAlphaScale(accent, 0.32))
                ctx.setLineWidth(0.75)
                ctx.setLineDash(phase: 0, lengths: [2, 2.5])
                ctx.move(to: CGPoint(x: pt.x, y: pt.y + r))
                ctx.addLine(to: CGPoint(x: pt.x, y: by))
                ctx.strokePath()
                ctx.restoreGState()
                ctx.setStrokeColor(withAlphaScale(accent, 0.90))
                ctx.setLineWidth(0.85)
                ctx.addPath(reticle)
                ctx.strokePath()
                ctx.setFillColor(accent)
                ctx.fill(CGRect.centered(at: pt, size: 3.5))
                ctx.setStrokeColor(withAlphaScale(accent, 0.75))
                ctx.setLineWidth(0.75)
                ctx.addLines(between: leaderPts)
                ctx.strokePath()
                drawSignalHUD(hud, in: ctx, backdropColor: backdrop)
            }) {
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
        appliedState = key
        peakLayer.isHidden = key.hovering || !peakAvailable
        if selectedValid != nil {
            let active = !key.hovering, showDiamonds = !key.onSelected
            let lineAlpha: CGFloat = active ? 0.68 : 0.34
            let lw: CGFloat = active ? 1.15 : 0.85
            selUpperLayer.isHidden = false
            selUpperLayer.strokeColor = withAlphaScale(accentCG, lineAlpha * 0.55)
            selLowerLayer.isHidden = false
            selLowerLayer.backgroundColor = withAlphaScale(accentCG, lineAlpha)
            selLowerLayer.frame = CGRect(x: selPoint.x - lw * 0.5, y: selPoint.y, width: lw, height: max(0, baseY - selPoint.y))
            selGlowLayer.isHidden = !(isDark && active && showDiamonds)
            selDiamondLayer.isHidden = !showDiamonds
            selDiamondLayer.path = active ? selActiveDiamond : selDimDiamond
            selDiamondLayer.fillColor = withAlphaScale(accentCG, active ? 0.96 : 0.65)
            selBaseDiamondLayer.isHidden = !showDiamonds
            selBaseDiamondLayer.fillColor = withAlphaScale(accentCG, active ? 0.9 : 0.55)
            selHUDLayer.isHidden = key.hovering || selHUDLayer.contents == nil
        } else {
            for l in selLayers { l.isHidden = true }
        }
        if !key.hovering {
            for l in hoverLayers { l.isHidden = true }
        }
    }

    // MARK: 120Hz continuous ridge glide hot path

    /// Glides every hover layer to the continuous crest point under `pt` (pure frame/position moves, zero
    /// allocations on warm frames) and runs the day-snapped work (state, HUD/header `CGImage` swap, cursor,
    /// haptic tick) only when the nearest calendar day changes.
    private func applyGlide(at pt: CGPoint, silent: Bool = false) {
        guard let inputs else { return }
        let w = plotW, by = baseY
        let nx = min(1.0, max(0.0, Double(pt.x - Self.bleedX) / max(1.0, Double(w))))
        let usableH = max(20, by - inputs.kind.topPad)
        let rawNormY = max(0, sampleRidgeCrestNormY(outerPoints: activeOuterPoints, at: nx) * activeYScale)
        let glidePt = CGPoint(x: plotMinX + CGFloat(nx) * w, y: by - CGFloat(rawNormY) * usableH)
        let nextDay = InstrumentMath.nearestDay(normalizedX: nx, daysInMonth: max(1, inputs.daysInMonth))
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
        let idx = nextDay - 1
        let values = snapshot?.activeValues ?? inputs.totalVals
        let dayVal = (idx >= 0 && idx < values.count) ? values[idx] : 0
        if dayChanged {
            currentHoveredDay = nextDay
            syncCursor()
            if !silent {
                let activeRidge = snapshot?.focusedRidge ?? inputs.ridge
                let isPeak = activeRidge.peakValue > 0 && activeRidge.peakIndex == idx
                if inputs.kind.isCost {
                    CraftEngine.shared.perform(isPeak ? .costRidgePeak : .costRidgeDay, enabled: hapticsEnabled)
                } else if dayVal > 0 {
                    CraftEngine.shared.perform(isPeak ? .tokenMatrixPeak : .tokenMatrixCell, enabled: hapticsEnabled)
                }
            }
        }

        caWithoutActions {
            if dayChanged { applyState(hoverDay: nextDay) }
            renderGlide(day: nextDay, glidePt: glidePt, rawNormY: rawNormY, dayVal: dayVal, inputs: inputs)
            if dayChanged { headerChannel?.setHoverBadge(headerBadge(for: nextDay)) }
        }
    }

    private func renderGlide(day: Int, glidePt: CGPoint, rawNormY: Double, dayVal: Double, inputs: SignalOverlayInputs) {
        let by = baseY
        if vLineLayer.isHidden { vLineLayer.isHidden = false }
        vLineLayer.frame = CGRect(x: glidePt.x - 0.375, y: 0, width: 0.75, height: max(0, by))
        let showBar = inputs.kind.isCost || rawNormY > 0.002 || dayVal > 0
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

        guard let entry = glideHUD(day: day, right: hudRight, dayVal: dayVal, inputs: inputs) else {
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
    private func glideHUD(day: Int, right: Bool, dayVal: Double, inputs: SignalOverlayInputs) -> HUDEntry? {
        let key = day &* 2 &+ (right ? 1 : 0)
        if let hit = hudCache[key] { return hit }
        let kind = inputs.kind, idx = day - 1
        let anchor = anchorFor(day: day, inputs: inputs)
        let hits = snapshot?.dayCacheHit ?? inputs.baseCacheHit
        let hit: Int? = (idx >= 0 && idx < hits.count) ? hits[idx] : nil
        let l1 = String(format: "D%02d  %@", day, kind.isCost ? formatCostTabular(dayVal) : formatTokensShort(safeRoundedInt(dayVal, min: 0)).uppercased())
        let l2 = (!kind.isCost ? hit.map { String(format: "HIT %d%%  Y%.2f", $0, anchor.y) } : nil) ?? String(format: "X%.2f  Y%.2f", anchor.x, anchor.y)
        let hud = layoutSignalHUD(
            l1: l1, l2: l2, l1Color: accentCG, l2Color: inkSecondaryCG, right: right,
            refX: 0, refY: 0, gap: 11, withBackdrop: false,
            isCost: kind.isCost, plotMinX: -100_000, plotMaxX: 100_000
        )
        let backdrop = withAlphaScale(canvasCG, 0.85)
        guard let art = renderSignalLayerImage(rect: hud.bounds, scale: builtScale, draw: { drawSignalHUD(hud, in: $0, backdropColor: backdrop) }) else { return nil }
        let entry = HUDEntry(image: art.image, frame: art.frame)
        if hudCache.count >= 2 * 32 { hudCache.removeAll(keepingCapacity: true) }
        hudCache[key] = entry
        return entry
    }

    private func headerBadge(for day: Int) -> CGRasterizedBadge? {
        if let hit = headerCache[day] { return hit }
        guard let inputs else { return nil }
        let t = signalHeaderText(
            kind: inputs.kind, day: day, pinned: false,
            activeValues: snapshot?.activeValues ?? inputs.totalVals,
            dayTopCode: snapshot?.dayTopCode ?? inputs.baseTopCode,
            dayCacheHit: snapshot?.dayCacheHit ?? inputs.baseCacheHit,
            dayCacheCliffs: inputs.dayCacheCliffs
        )
        var runs = [CGBadgeTextRun(t.main, size: 8, weight: .semibold, color: accentCG, tabular: true)]
        if let c = t.cliff { runs.append(CGBadgeTextRun(c, size: 8, weight: .semibold, color: signalAmberCG, tabular: true)) }
        guard let badge = rasterizeCGMonoLineBadge(runs: runs, spacing: 3, height: 12, scale: 2.0) else { return nil }
        if headerCache.count >= 32 { headerCache.removeAll(keepingCapacity: true) }
        headerCache[day] = badge
        return badge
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

    /// Event path: engages / wakes the 120Hz pull loop and glides synchronously (0-frame latency on entry;
    /// synthetic `NSEvent`s stay fully deterministic).
    private func handleMove(_ event: NSEvent) {
        guard inputs != nil, isPanelVisible else { return }
        let eventPt = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(eventPt) else {
            endHover()
            return
        }
        var targetPt = eventPt
        if let win = window {
            // Distinguish live hardware motion from synthetic `NSEvent` benchmarks/tests:
            // - When `NSEvent.mouseLocation` actually changed, pull the freshest live coordinate directly from
            //   WindowServer so coalesced events never step backwards behind VSync.
            // - When `NSEvent.mouseLocation` is unchanged during an active live pull, ignore stale coalesced
            //   events (the VSync loop already glided to that coordinate); when `sawPhysicalMove == false`
            //   (synthetic tests where the OS cursor stays still), glide directly to `eventPt`.
            let screen = NSEvent.mouseLocation
            if let last = lastScreenMouseLocation {
                if screen != last {
                    lastScreenMouseLocation = screen
                    sawPhysicalMove = true
                    let hwPt = convert(win.convertPoint(fromScreen: screen), from: nil)
                    guard activeHitRect.contains(hwPt) else {
                        endHover()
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
        if currentHoveredDay != nil, abs(targetPt.x - lastGlidedX) < 0.25 { return }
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
            endHover()
            return false
        }
        let screen = NSEvent.mouseLocation
        if let last = lastScreenMouseLocation, last == screen { return false }
        lastScreenMouseLocation = screen
        sawPhysicalMove = true
        let pt = convert(win.convertPoint(fromScreen: screen), from: nil)
        guard activeHitRect.contains(pt) else {
            endHover()
            return false
        }
        if abs(pt.x - lastGlidedX) < 0.25, currentHoveredDay != nil { return false }
        applyGlide(at: pt)
        return true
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
        let day = InstrumentMath.nearestDay(normalizedX: Double(upPt.x - Self.bleedX) / max(1.0, Double(plotW)), daysInMonth: max(1, inputs.daysInMonth))
        CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled)
        onSelectDay(day, inputs.dayLookup[day])
    }

    private func endHover() {
        mouseDownPt = nil
        stopGlideLoop()
        lastGlidePt = nil
        if cursorActive, let token = cursorToken {
            cursorActive = false
            PointingCursorCoordinator.shared.setPointing(false, token: token)
        }
        guard currentHoveredDay != nil else { return }
        currentHoveredDay = nil
        caWithoutActions {
            applyState(hoverDay: nil)
        }
        headerChannel?.setHoverBadge(nil)
    }
}

// MARK: - Shared CoreGraphics Depth Ruler (Cost Borehole + Tokens Folded Flow)

func drawCGDepthRuler(
    in ctx: CGContext,
    x: CGFloat,
    height: CGFloat,
    tickMajor: CGFloat,
    tickMinor: CGFloat,
    labelOffset: CGFloat,
    fontSize: CGFloat,
    labelWeight: NSFont.Weight,
    labelColor: CGColor,
    minorColor: CGColor,
    majorColor: CGColor
) {
    let innerH = max(1, height - 1.0)
    let major = CGMutablePath()
    let minor = CGMutablePath()
    for step in 0...4 {
        let ty = 0.5 + innerH * CGFloat(step) / 4.0
        if step % 2 == 0 {
            major.move(to: CGPoint(x: x - tickMajor, y: ty))
            major.addLine(to: CGPoint(x: x, y: ty))
            drawCGMonoText(
                in: ctx,
                text: String(format: "%02d", step * 25),
                size: fontSize,
                weight: labelWeight,
                color: labelColor,
                at: CGPoint(x: x - labelOffset, y: step == 0 ? ty + 3.5 : (step == 4 ? ty - 3.5 : ty)),
                anchor: .trailing
            )
        } else {
            minor.move(to: CGPoint(x: x - tickMinor, y: ty))
            minor.addLine(to: CGPoint(x: x, y: ty))
        }
    }
    ctx.saveGState()
    ctx.setStrokeColor(minorColor)
    ctx.setLineWidth(0.65)
    ctx.addPath(minor)
    ctx.strokePath()
    ctx.setStrokeColor(majorColor)
    ctx.setLineWidth(0.75)
    ctx.addPath(major)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Borehole Geological Core Model Section

private struct BoreholeStratum: Equatable {
    let id: String
    let cls: ModelClass
    let y0: Double
    let y1: Double
}

@MainActor
private final class BoreholeFocusController {
    private var state = ModelFocusState()
    var columnHoveredId: String? { state.columnHoveredId }
    var effectiveFocusedId: String? { state.effectiveFocusedId }

    @discardableResult
    func setColumnHover(_ id: String?) -> String? {
        state.setColumnHover(id)
        return state.effectiveFocusedId
    }

    func setRowHoverIfChanged(_ id: String?, inside: Bool) -> String?? {
        let prev = state.rowHoveredId
        state.setRowHover(id, inside: inside)
        guard state.rowHoveredId != prev else { return nil }
        return .some(state.effectiveFocusedId)
    }

    func reconcile(validIds: Set<String>) {
        state.reconcile(validIds: validIds)
    }

    func reset() {
        state.reset()
    }
}

/// Inert lifetime box owned via `@StateObject` on `BoreholeModelSection`.
/// Never publishes on itself so hovering the borehole column or callout rows
/// never re-evaluates `BoreholeModelSection.body` or its static CG core artwork.
@MainActor
private final class BoreholeFocusBox: ObservableObject {
    let controller = BoreholeFocusController()
}

struct BoreholeModelSection: View, Equatable {
    let usage: PeriodUsage
    @Binding var focusedModelId: String?
    var focusObservable: ModelFocusObservable? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @StateObject private var focusBox = BoreholeFocusBox()

    fileprivate static let rowHeight: CGFloat = 21
    fileprivate static let depthRulerWidth: CGFloat = 22
    fileprivate static let coreWidth: CGFloat = 52
    fileprivate static let bracketAllowance: CGFloat = 6
    fileprivate static let leaderWidth: CGFloat = 22

    private let models: [ModelUsage]
    private let modelIds: [String]
    private let totalCost: Double
    private let slices: [BoreholeSlice]
    private let sliceById: [String: BoreholeSlice]
    private let strata: [BoreholeStratum]
    private let diagramHeight: CGFloat
    private let defaultBracketTargetId: String?
    private let wsTooltip: String
    private let artKeyInts: [Int]
    private let artKeyStrings: [String]

    init(
        usage: PeriodUsage,
        focusedModelId: Binding<String?>,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.usage = usage
        self._focusedModelId = focusedModelId
        self.focusObservable = focusObservable

        let capped = capDisplayModels(usage.models.filter { $0.cost >= 0.005 }, maxRows: 6, byCost: true)
        self.models = capped
        self.modelIds = capped.map(\.id)
        let computedTotal = usage.cost > 0 ? usage.cost : capped.reduce(0) { $0 + $1.cost }
        self.totalCost = computedTotal
        let builtSlices = InstrumentMath.buildBoreholeSlices(items: capped.map { ($0.id, $0.cost) }, minSliceFraction: 0.085)
        self.slices = builtSlices
        self.sliceById = Dictionary(builtSlices.map { ($0.id, $0) }, uniquingKeysWith: { _, l in l })
        let modelById = Dictionary(capped.map { ($0.id, $0) }, uniquingKeysWith: { _, l in l })
        let builtStrata: [BoreholeStratum] = builtSlices.compactMap { s in
            modelById[s.id].map { BoreholeStratum(id: s.id, cls: $0.modelClass, y0: s.yStart, y1: s.yEnd) }
        }
        self.strata = builtStrata
        self.diagramHeight = max(68, CGFloat(capped.count) * Self.rowHeight)
        self.defaultBracketTargetId = capped.max(by: { $0.cost < $1.cost })?.id
        self.wsTooltip = usage.workspaces.prefix(3).map { ws -> String in
            let p = computedTotal > 0 ? safeRoundedInt((CoreKit.nonNeg(ws.cost) / computedTotal) * 100.0, min: 0, max: 100) : 0
            return "\(ws.name): \(formatCostTabular(ws.cost)) (\(p)%)"
        }.joined(separator: "\n")
        self.artKeyInts = builtStrata.flatMap { s in
            [ModelClass.allCases.firstIndex(of: s.cls) ?? 0, Int((s.y0 * 10000).rounded()), Int((s.y1 * 10000).rounded())]
        }
        self.artKeyStrings = builtStrata.map(\.id)
    }

    static func == (lhs: BoreholeModelSection, rhs: BoreholeModelSection) -> Bool {
        lhs.usage == rhs.usage
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
    }

    var body: some View {
        let usesObservable = (focusObservable != nil)
        let obs = focusObservable ?? .inert
        let colW = Self.depthRulerWidth + Self.coreWidth + Self.bracketAllowance

        VStack(alignment: .leading, spacing: 7) {
            PlateHeaderRow(index: "01.2", title: loc("boreholeTitle")) {
                BoreholeHeaderTrailing(
                    models: models,
                    totalCost: totalCost,
                    wsTooltip: wsTooltip,
                    legacyFocusedModelId: usesObservable ? nil : focusedModelId,
                    usesObservable: usesObservable,
                    focusObservable: obs
                )
            }
            .frame(height: 12)

            if models.isEmpty {
                monoText(loc("noData").uppercased(), 9.5, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 14)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ZStack(alignment: .topLeading) {
                        BoreholeStaticCoreArtwork(
                            strata: strata,
                            artKeyInts: artKeyInts,
                            artKeyStrings: artKeyStrings,
                            width: colW,
                            height: diagramHeight
                        )
                        .equatable()
                        .allowsHitTesting(false)

                        BoreholeCoreOverlay(
                            slices: slices,
                            strata: strata,
                            defaultBracketTargetId: defaultBracketTargetId,
                            width: colW,
                            height: diagramHeight,
                            focusController: focusBox.controller,
                            legacyFocusedModelId: $focusedModelId,
                            usesObservable: usesObservable,
                            focusObservable: obs
                        )
                    }
                    .frame(width: colW, height: diagramHeight)

                    BoreholeLeaderLines(
                        models: models,
                        sliceById: sliceById,
                        defaultBracketTargetId: defaultBracketTargetId,
                        legacyFocusedModelId: usesObservable ? nil : focusedModelId,
                        usesObservable: usesObservable,
                        focusObservable: obs
                    )
                    .frame(width: Self.leaderWidth, height: diagramHeight)

                    BoreholeCalloutRows(
                        models: models,
                        totalCost: totalCost,
                        defaultBracketTargetId: defaultBracketTargetId,
                        diagramHeight: diagramHeight,
                        focusController: focusBox.controller,
                        legacyFocusedModelId: $focusedModelId,
                        usesObservable: usesObservable,
                        focusObservable: obs
                    )
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 11)
        .onChange(of: focusedModelId) { next in
            if !usesObservable && next == nil { focusBox.controller.reset() }
        }
        .onChange(of: modelIds) { ids in
            let valid = Set(ids)
            focusBox.controller.reconcile(validIds: valid)
            if let obs = focusObservable {
                if let fid = obs.focusedModelId, !valid.contains(fid) {
                    obs.setFocusedModelId(focusBox.controller.effectiveFocusedId)
                }
            } else if let fid = focusedModelId, !valid.contains(fid) {
                focusedModelId = focusBox.controller.effectiveFocusedId
            }
        }
        .onDisappear {
            focusBox.controller.reset()
            if let obs = focusObservable {
                if obs.focusedModelId != nil { obs.setFocusedModelId(nil) }
            } else if focusedModelId != nil {
                focusedModelId = nil
            }
        }
    }

    fileprivate static func drawStaticCore(in ctx: CGContext, size: CGSize, strata: [BoreholeStratum], theme: AGYTheme) {
        let isDark = theme.isDark
        let coreX = Self.depthRulerWidth
        let innerH = size.height - 1
        let coreRect = CGRect(x: coreX, y: 0.5, width: Self.coreWidth, height: innerH)

        ctx.setFillColor(resolveCGColor(theme.surface, isDark: isDark))
        ctx.fill(coreRect)

        let acc2CG = resolveCGColor(theme.accentSecondary, isDark: isDark)
        drawCGDepthRuler(
            in: ctx,
            x: coreX,
            height: size.height,
            tickMajor: 5,
            tickMinor: 3,
            labelOffset: 7,
            fontSize: 6.5,
            labelWeight: .medium,
            labelColor: withAlphaScale(acc2CG, isDark ? 0.82 : 0.76),
            minorColor: withAlphaScale(acc2CG, isDark ? 0.30 : 0.26),
            majorColor: withAlphaScale(acc2CG, isDark ? 0.58 : 0.50)
        )

        let usesMono = theme.preset.usesMonochromeStrata
        let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)
        let seams = CGMutablePath()
        for s in strata {
            let y0 = 0.5 + CGFloat(s.y0) * innerH
            let y1 = 0.5 + CGFloat(s.y1) * innerH
            let rect = CGRect(x: coreX + 0.5, y: y0, width: Self.coreWidth - 1, height: max(1, y1 - y0))
            let inkCG: CGColor = usesMono
                ? withAlphaScale(inkPrimaryCG, 0.80)
                : withAlphaScale(resolveCGColor(theme.modelColor(s.cls), isDark: isDark), isDark ? 0.92 : 0.88)
            drawCGLithology(in: ctx, rect: rect, modelClass: s.cls, ink: inkCG, isDark: isDark)
            if s.y1 < 0.999 {
                seams.move(to: CGPoint(x: coreX, y: y1))
                seams.addLine(to: CGPoint(x: coreX + Self.coreWidth, y: y1))
            }
        }
        if !seams.isEmpty {
            ctx.setStrokeColor(withAlphaScale(inkPrimaryCG, 0.45))
            ctx.setLineWidth(0.75)
            ctx.addPath(seams)
            ctx.strokePath()
        }
        ctx.setStrokeColor(withAlphaScale(resolveCGColor(theme.hairlineStrong, isDark: isDark), 0.95))
        ctx.setLineWidth(0.85)
        ctx.stroke(coreRect)
    }

    private static func drawCGLithology(in ctx: CGContext, rect: CGRect, modelClass: ModelClass, ink: CGColor, isDark: Bool) {
        guard rect.width > 1, rect.height > 1 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        switch modelClass {
        case .carbon:
            ctx.setFillColor(withAlphaScale(ink, isDark ? 0.14 : 0.08))
            ctx.fill(rect)
            var dots: [CGRect] = []
            dots.reserveCapacity((Int(rect.height / 2.8) + 2) * (Int(rect.width / 2.8) + 2))
            for r in 0...(Int(rect.height / 2.8) + 1) {
                for c in 0...(Int(rect.width / 2.8) + 1) {
                    let h = stippleHash(c, r, 11)
                    guard (h & 7) < 5 else { continue }
                    let px = rect.minX + CGFloat(c) * 2.8 + (CGFloat((h >> 3) & 0xF) / 15.0 - 0.5) * 1.8
                    let py = rect.minY + CGFloat(r) * 2.8 + (CGFloat((h >> 7) & 0xF) / 15.0 - 0.5) * 1.8
                    let sz: CGFloat = ((h >> 12) & 1 == 0) ? 0.9 : 1.2
                    dots.append(CGRect(x: px, y: py, width: sz, height: sz))
                }
            }
            if !dots.isEmpty {
                ctx.setFillColor(withAlphaScale(ink, 0.68))
                ctx.fill(dots)
            }
        case .argon:
            ctx.setFillColor(withAlphaScale(ink, isDark ? 0.08 : 0.045))
            ctx.fill(rect)
            ctx.beginPath()
            var y = rect.minY + 2.2, row = 0
            while y < rect.maxY + 2 {
                var x = rect.minX - 2
                var first = true
                while x <= rect.maxX + 2 {
                    let pt = CGPoint(x: x, y: y + CGFloat(sin(Double(x) * 0.24 + Double(row) * 1.15)) * 1.25)
                    if first { ctx.move(to: pt); first = false } else { ctx.addLine(to: pt) }
                    x += 2.0
                }
                y += 3.4
                row += 1
            }
            ctx.setStrokeColor(withAlphaScale(ink, 0.62))
            ctx.setLineWidth(0.72)
            ctx.strokePath()
        case .neon:
            ctx.setFillColor(withAlphaScale(ink, isDark ? 0.09 : 0.05))
            ctx.fill(rect)
            ctx.beginPath()
            var hx = rect.minX - rect.height
            while hx < rect.maxX {
                let x0 = max(rect.minX, hx), x1 = min(rect.maxX, hx + rect.height)
                if x1 > x0 {
                    ctx.move(to: CGPoint(x: x0, y: rect.maxY - max(0, rect.minX - hx)))
                    ctx.addLine(to: CGPoint(x: x1, y: rect.minY + max(0, (hx + rect.height) - rect.maxX)))
                }
                hx += 3.8
            }
            ctx.setStrokeColor(withAlphaScale(ink, 0.58))
            ctx.setLineWidth(0.7)
            ctx.strokePath()
        case .hydrogen:
            ctx.setFillColor(withAlphaScale(ink, isDark ? 0.06 : 0.035))
            ctx.fill(rect)
            let pebbles = CGMutablePath()
            var grains: [CGRect] = []
            for r in 0...(Int(rect.height / 5.4) + 1) {
                for c in 0...(Int(rect.width / 5.4) + 1) {
                    let h = stippleHash(c, r, 37)
                    let cx = rect.minX + (CGFloat(c) + 0.4) * 5.4 + (CGFloat(h & 0x1F) / 31.0 - 0.5) * 3.0
                    let cy = rect.minY + (CGFloat(r) + 0.4) * 5.4 + (CGFloat((h >> 5) & 0x1F) / 31.0 - 0.5) * 3.0
                    if (h >> 10) & 3 == 0 {
                        let pw = 1.8 + CGFloat((h >> 12) & 3) * 0.35, ph = 1.4 + CGFloat((h >> 14) & 3) * 0.25
                        pebbles.addEllipse(in: CGRect(x: cx - pw * 0.5, y: cy - ph * 0.5, width: pw, height: ph))
                    } else {
                        grains.append(CGRect(x: cx, y: cy, width: 1, height: 1))
                    }
                }
            }
            if !pebbles.isEmpty {
                ctx.setStrokeColor(withAlphaScale(ink, 0.68))
                ctx.setLineWidth(0.75)
                ctx.addPath(pebbles)
                ctx.strokePath()
            }
            if !grains.isEmpty {
                ctx.setFillColor(withAlphaScale(ink, 0.55))
                ctx.fill(grains)
            }
        case .claude:
            ctx.setFillColor(withAlphaScale(ink, isDark ? 0.09 : 0.05))
            ctx.fill(rect)
            ctx.beginPath()
            var y = rect.minY + 1.8, row = 0
            while y < rect.maxY {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += (row % 3 == 0) ? 2.1 : 3.2
                row += 1
            }
            ctx.setStrokeColor(withAlphaScale(ink, 0.60))
            ctx.setLineWidth(0.7)
            ctx.strokePath()
        case .flash:
            ctx.setFillColor(withAlphaScale(ink, isDark ? 0.07 : 0.04))
            ctx.fill(rect)
            ctx.beginPath()
            var y = rect.minY + 2.2, row = 0
            while y < rect.maxY {
                var x = rect.minX + (row % 2 == 0 ? 1.5 : 5.0)
                while x < rect.maxX - 1 {
                    ctx.move(to: CGPoint(x: x, y: y))
                    ctx.addLine(to: CGPoint(x: min(rect.maxX - 1, x + 4.5), y: y))
                    x += 7.5
                }
                y += 3.2
                row += 1
            }
            ctx.setStrokeColor(withAlphaScale(ink, 0.58))
            ctx.setLineWidth(0.72)
            ctx.strokePath()
        case .other:
            var grains: [CGRect] = []
            var y = rect.minY + 2.5, r = 0
            while y < rect.maxY {
                var x = rect.minX + (r % 2 == 0 ? 2.5 : 5.0)
                while x < rect.maxX {
                    grains.append(CGRect(x: x, y: y, width: 1, height: 1))
                    x += 5.0
                }
                y += 3.8
                r += 1
            }
            if !grains.isEmpty {
                ctx.setFillColor(withAlphaScale(ink, 0.45))
                ctx.fill(grains)
            }
        }
    }
}

private struct BoreholeStaticCoreArtwork: View, Equatable {
    let strata: [BoreholeStratum]
    let artKeyInts: [Int]
    let artKeyStrings: [String]
    let width: CGFloat
    let height: CGFloat

    @Environment(\.agyTheme) private var theme

    static func == (lhs: BoreholeStaticCoreArtwork, rhs: BoreholeStaticCoreArtwork) -> Bool {
        lhs.strata == rhs.strata && lhs.width == rhs.width && lhs.height == rhs.height
    }

    var body: some View {
        let artKey = TelemetryArtKey("borehole", ints: artKeyInts, strings: artKeyStrings, theme: theme.cacheKey)
        let currentTheme = theme
        CachedCGTelemetryArtwork(key: artKey, width: width, height: height) { ctx, size in
            BoreholeModelSection.drawStaticCore(in: ctx, size: size, strata: strata, theme: currentTheme)
        }
    }
}

private struct BoreholeHeaderTrailing: View {
    let models: [ModelUsage]
    let totalCost: Double
    let wsTooltip: String
    let legacyFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId
        Group {
            if let fid = effectiveFocusedId, let fm = models.first(where: { $0.id == fid }) {
                monoText(String(format: "%@ · %.1f%%", fm.shortCode, totalCost > 0 ? (fm.cost / totalCost) * 100 : 0), 8, weight: .semibold, color: theme.accent)
            } else {
                monoText(String(format: "%02d STRATA", models.count), 8, weight: .medium, color: theme.accentSecondary.opacity(theme.isDark ? 0.88 : 0.82))
                    .help(wsTooltip)
            }
        }
        .frame(height: 12)
    }
}

private struct BoreholeCoreOverlay: View {
    let slices: [BoreholeSlice]
    let strata: [BoreholeStratum]
    let defaultBracketTargetId: String?
    let width: CGFloat
    let height: CGFloat
    let focusController: BoreholeFocusController
    let legacyFocusedModelId: Binding<String?>
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId.wrappedValue
        let bracketTargetId = effectiveFocusedId ?? defaultBracketTargetId

        Canvas { context, size in
            let innerH = size.height - 1
            var dim = Path()
            for s in strata {
                let y0 = 0.5 + CGFloat(s.y0) * innerH, y1 = 0.5 + CGFloat(s.y1) * innerH
                if let fid = effectiveFocusedId, fid != s.id {
                    dim.addRect(CGRect(x: BoreholeModelSection.depthRulerWidth + 0.5, y: y0, width: BoreholeModelSection.coreWidth - 1, height: max(1, y1 - y0)))
                }
                if s.id == bracketTargetId {
                    context.fillRect(
                        CGRect(x: BoreholeModelSection.depthRulerWidth + BoreholeModelSection.coreWidth + 2.5, y: y0 + 0.5, width: 2.2, height: max(3, (y1 - y0) - 1)),
                        color: theme.accent
                    )
                }
            }
            context.fillIfNonEmpty(dim, color: theme.surface.opacity(theme.isDark ? 0.62 : 0.66))
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            let hit: String? = {
                if case .active(let pt) = phase {
                    return InstrumentMath.hitTestBoreholeSlice(normalizedY: min(1, max(0, Double(pt.y / max(1, height)))), slices: slices)
                }
                return nil
            }()
            guard hit != focusController.columnHoveredId else { return }
            let next = focusController.setColumnHover(hit)
            if usesObservable {
                let prev = focusObservable.focusedModelId
                if prev != next {
                    focusObservable.setFocusedModelId(next)
                    if next != nil && focusObservable.focusedModelId != prev {
                        CraftEngine.shared.perform(.costStrataShift, enabled: hapticsEnabled && !isStaticRender)
                    }
                }
            } else if legacyFocusedModelId.wrappedValue != next {
                legacyFocusedModelId.wrappedValue = next
                if next != nil { CraftEngine.shared.perform(.costStrataShift, enabled: hapticsEnabled && !isStaticRender) }
            }
        }
        .onChange(of: focusObservable.focusedModelId) { next in
            if usesObservable && next == nil { focusController.reset() }
        }
    }
}

private struct BoreholeLeaderLines: View {
    let models: [ModelUsage]
    let sliceById: [String: BoreholeSlice]
    let defaultBracketTargetId: String?
    let legacyFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId
        let bracketTargetId = effectiveFocusedId ?? defaultBracketTargetId

        Canvas { context, size in
            let innerH = size.height - 1, anyF = (effectiveFocusedId != nil)
            for (idx, m) in models.enumerated() {
                guard let s = sliceById[m.id] else { continue }
                let sy = 0.5 + CGFloat(s.midY) * innerH, ry = (CGFloat(idx) + 0.5) * BoreholeModelSection.rowHeight
                let isF = (effectiveFocusedId == m.id), isB = (m.id == bracketTargetId)
                let sc = theme.isMultiColorSpectrum ? theme.modelColor(m.modelClass) : theme.accentSecondary
                let lineCol: Color = isF ? (theme.isMultiColorSpectrum ? sc : theme.accent)
                    : (anyF ? theme.hairline : (theme.isMultiColorSpectrum ? sc.opacity(isB ? 0.85 : (theme.isDark ? 0.58 : 0.52))
                                                : (isB ? theme.accent.opacity(0.76) : theme.accentSecondary.opacity(theme.isDark ? 0.44 : 0.38))))
                var p = Path()
                p.addPolyline([CGPoint(x: 0, y: sy), CGPoint(x: size.width * 0.34, y: sy), CGPoint(x: size.width * 0.68, y: ry), CGPoint(x: size.width - 2.5, y: ry)])
                context.stroke(p, with: .color(lineCol), lineWidth: isF ? 1.05 : 0.72)
                let ds: CGFloat = isF ? 3.0 : 2.0
                let dotCol: Color = theme.isMultiColorSpectrum ? sc.opacity(anyF && !isF ? 0.28 : 0.92)
                    : ((isF || (!anyF && isB)) ? theme.accent : theme.accentSecondary.opacity(anyF ? 0.28 : (theme.isDark ? 0.84 : 0.78)))
                context.fillRect(CGRect(x: size.width - ds, y: ry - ds * 0.5, width: ds, height: ds), color: dotCol)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct BoreholeCalloutRows: View {
    let models: [ModelUsage]
    let totalCost: Double
    let defaultBracketTargetId: String?
    let diagramHeight: CGFloat
    let focusController: BoreholeFocusController
    let legacyFocusedModelId: Binding<String?>
    let usesObservable: Bool
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        let effectiveFocusedId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId.wrappedValue
        let bracketTargetId = effectiveFocusedId ?? defaultBracketTargetId

        VStack(spacing: 0) {
            ForEach(Array(models.enumerated()), id: \.element.id) { idx, m in
                modelCalloutRow(m, index: idx, effectiveFocusedId: effectiveFocusedId, isBracketed: m.id == bracketTargetId)
                    .frame(height: BoreholeModelSection.rowHeight)
            }
        }
        .frame(height: diagramHeight, alignment: .top)
    }

    private func modelCalloutRow(_ m: ModelUsage, index: Int, effectiveFocusedId: String?, isBracketed: Bool) -> some View {
        let frac = totalCost > 0 ? max(0, min(1, m.cost / totalCost)) : 0, isF = (effectiveFocusedId == m.id), anyF = (effectiveFocusedId != nil)
        let rowAccent = theme.isMultiColorSpectrum ? theme.modelColor(m.modelClass) : theme.accentSecondary
        let idxCol = isF ? (theme.isMultiColorSpectrum ? rowAccent : theme.accent)
            : (theme.isMultiColorSpectrum ? rowAccent.opacity(0.86) : (isBracketed ? theme.accent.opacity(0.85) : theme.accentSecondary.opacity(0.72)))
        let codeCol = isF ? (theme.isMultiColorSpectrum ? rowAccent : theme.accent)
            : (theme.isMultiColorSpectrum ? rowAccent : (isBracketed ? theme.inkPrimary : theme.accentSecondary.opacity(theme.isDark ? 0.92 : 0.88)))

        return HStack(spacing: 5) {
            monoText(String(format: "%02d", index + 1), 7, color: idxCol).frame(width: 14, alignment: .leading)
            monoText(m.shortCode, 9, weight: (isF || isBracketed) ? .semibold : .medium, color: codeCol)
            Text(m.name).font(.system(size: 9.5)).foregroundColor(theme.inkSecondary).lineLimit(1)
            Spacer(minLength: 4)
            monoText(String(format: "%.1f%%", frac * 100), 8.5, color: theme.inkMuted, tabular: true).frame(width: 38, alignment: .trailing)
            monoText(formatCostTabular(m.cost), 9.5, weight: isF ? .semibold : .medium, color: isF ? theme.accent : theme.inkPrimary, tabular: true)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 4).background(isF ? theme.accent.opacity(theme.isDark ? 0.12 : 0.06) : Color.clear)
        .opacity(anyF && !isF ? 0.36 : 1.0).contentShape(Rectangle())
        .onHover { inside in
            guard let next = focusController.setRowHoverIfChanged(m.id, inside: inside) else { return }
            if usesObservable {
                let prev = focusObservable.focusedModelId
                if prev != next {
                    focusObservable.setFocusedModelId(next)
                    if next != nil && focusObservable.focusedModelId != prev {
                        CraftEngine.shared.perform(.costStrataShift, enabled: hapticsEnabled && !isStaticRender)
                    }
                }
            } else if legacyFocusedModelId.wrappedValue != next {
                legacyFocusedModelId.wrappedValue = next
                if next != nil { CraftEngine.shared.perform(.costStrataShift, enabled: hapticsEnabled && !isStaticRender) }
            }
        }
    }
}

// MARK: - Plate 01.3 — Top Workspaces & Read-Only Git Outcomes (ImageRenderer-safe, ZERO SwiftUI Buttons)

struct TopWorkspacesSection: View, Equatable {
    let workspaces: [WorkspaceUsage]
    let totalCost: Double
    var gitOutcomes: [String: WorkspaceGitOutcome] = [:]
    var selectedWorkspaceName: String? = nil
    var isClassic: Bool = false
    var onSelectWorkspace: ((WorkspaceUsage) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    static func == (lhs: TopWorkspacesSection, rhs: TopWorkspacesSection) -> Bool {
        lhs.workspaces == rhs.workspaces
            && lhs.totalCost == rhs.totalCost
            && lhs.gitOutcomes == rhs.gitOutcomes
            && lhs.selectedWorkspaceName == rhs.selectedWorkspaceName
            && lhs.isClassic == rhs.isClassic
            && (lhs.onSelectWorkspace != nil) == (rhs.onSelectWorkspace != nil)
    }

    var body: some View {
        let topRows = Array(workspaces.prefix(CostDrillDownMachine.maxSessions))
        if !topRows.isEmpty {
            let maxCost = topRows.map { CoreKit.nonNeg($0.cost) }.max() ?? 0
            let denom = totalCost > 0 ? totalCost : topRows.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
            let selectedRow = selectedWorkspaceName.flatMap { name in topRows.first(where: { $0.name == name }) }

            VStack(alignment: .leading, spacing: 5) {
                headerRow(count: topRows.count, selected: selectedRow, denom: denom)
                VStack(spacing: 1.5) {
                    ForEach(Array(topRows.enumerated()), id: \.element.id) { idx, ws in
                        WorkspaceOutcomeRow(
                            index: idx,
                            workspace: ws,
                            fraction: maxCost > 0 ? min(1, max(0, CoreKit.nonNeg(ws.cost) / maxCost)) : 0,
                            outcome: gitOutcomes[ws.name],
                            isSelected: selectedWorkspaceName == ws.name,
                            isInteractive: onSelectWorkspace != nil,
                            onSelect: { onSelectWorkspace?(ws) }
                        )
                    }
                }
            }
            .padding(.horizontal, isClassic ? 12 : 14)
            .padding(.top, 8)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private func headerRow(count: Int, selected: WorkspaceUsage?, denom: Double) -> some View {
        let trailingView = Group {
            if let sel = selected {
                let pct = denom > 0 ? (CoreKit.nonNeg(sel.cost) / denom) * 100.0 : 0
                monoText(String(format: "◆ %.1f%%", pct), 8, weight: .semibold, color: theme.accent, tabular: true)
            } else {
                monoText(String(format: "%02d", count), 8, weight: .medium, color: theme.accentSecondary.opacity(theme.isDark ? 0.88 : 0.82), tabular: true)
            }
        }
        Group {
            if isClassic {
                HStack(spacing: 4) {
                    monoText(loc("topWorkspacesTitle").uppercased(), 9, weight: .semibold, color: theme.inkSecondary, tracking: 0.5).lineLimit(1)
                    Spacer(minLength: 4)
                    trailingView
                }
            } else {
                PlateHeaderRow(index: "01.3", title: loc("topWorkspacesTitle")) { trailingView }
            }
        }
        .help(onSelectWorkspace != nil ? loc("drillDownClickHint") : "")
    }
}

private struct WorkspaceOutcomeRow: View {
    let index: Int
    let workspace: WorkspaceUsage
    let fraction: Double
    let outcome: WorkspaceGitOutcome?
    let isSelected: Bool
    let isInteractive: Bool
    let onSelect: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var hovering = false

    private var tooltipText: String {
        let tokStr = formatTokensShort(max(0, workspace.tokens)).uppercased()
        var base = String(format: loc("workspaceSessionsTokensFmt"), max(0, workspace.sessions), tokStr)
        if loc.language == .en && workspace.sessions == 1 {
            base = base.replacingOccurrences(of: "1 sessions", with: "1 session")
        }
        guard let outcome else { return base }
        switch outcome.status {
        case .gitRepo:
            if outcome.commitCount > 0 {
                let avg = GitOutcomeLogic.averageCostPerCommit(cost: workspace.cost, commitCount: outcome.commitCount)
                let avgStr = formatCostTabular(avg ?? 0)
                var summary = String(format: loc("gitTooltipSummaryFmt"), outcome.commitCount, outcome.insertions, outcome.deletions, avgStr)
                if loc.language == .en && outcome.commitCount == 1 {
                    summary = summary.replacingOccurrences(of: "1 commits", with: "1 commit")
                }
                return "\(summary)\n\(base)"
            }
            var lines = [loc("gitTooltipZeroFmt")]
            if outcome.hasUncommittedChanges { lines.append(loc("gitDirtyWorkingTreeNote")) }
            lines.append(base)
            return lines.joined(separator: "\n")
        case .missingDirectory:
            return "\(base)\n\(loc("gitDirRemovedNote"))"
        case .nonGitDirectory:
            return base
        }
    }

    var body: some View {
        let isEmph = isSelected || hovering
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 4) {
                monoText(String(format: "%02d", index + 1), 7, color: isSelected ? theme.accent : theme.inkMuted.opacity(0.85), tabular: true)
                    .frame(width: 13, alignment: .leading)
                if isInteractive || isSelected {
                    monoText(isSelected ? "▾" : "▸", 7.5, weight: isSelected ? .semibold : .regular,
                             color: isSelected ? theme.accent : theme.inkMuted.opacity(hovering ? 0.92 : 0.58))
                        .frame(width: 8, alignment: .center)
                }
                Text(workspace.name)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isEmph ? theme.inkPrimary : theme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                rightMetrics
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(theme.hairline.opacity(0.32))
                    Rectangle()
                        .fill(isSelected ? theme.accent.opacity(0.82)
                              : (hovering ? theme.accent.opacity(0.48) : theme.accentSecondary.opacity(theme.isDark ? 0.30 : 0.24)))
                        .frame(width: max(fraction > 0 ? 2 : 0, geo.size.width * CGFloat(fraction)))
                }
            }
            .frame(height: 1.0)
            .allowsHitTesting(false)
        }
        .frame(height: 18.5)
        .background(
            isSelected ? theme.accent.opacity(theme.isDark ? 0.14 : 0.08)
                : (hovering && isInteractive ? theme.surfaceRaised.opacity(theme.isDark ? 0.48 : 0.72) : Color.clear)
        )
        .overlay(alignment: .leading) {
            if isSelected { Rectangle().fill(theme.accent).frame(width: 1.5) }
        }
        .contentShape(Rectangle())
        .pointingCursor("top-workspace-\(workspace.name)", enabled: isInteractive) { hovering = $0 }
        .onTapGesture {
            guard isInteractive else { return }
            CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled && !isStaticRender)
            onSelect()
        }
        .help(tooltipText)
    }

    private var rightMetrics: some View {
        HStack(spacing: 3.5) {
            monoText(formatCostTabular(workspace.cost), 9.2, weight: isSelected ? .semibold : .medium,
                     color: isSelected ? theme.accent : theme.inkPrimary, tabular: true)
            if let outcome, outcome.status == .gitRepo {
                monoText("·", 8, color: theme.inkMuted.opacity(0.55))
                if outcome.commitCount > 0 {
                    monoText(String(format: loc("gitCommitsShortFmt"), outcome.commitCount), 7.8, weight: .medium,
                             color: theme.inkSecondary, tabular: true)
                    monoText(GitOutcomeLogic.formatCompactLineDelta(insertions: outcome.insertions, deletions: outcome.deletions),
                             7.6, color: theme.accentSecondary.opacity(theme.isDark ? 0.92 : 0.86), tabular: true)
                } else {
                    monoText(loc("gitZeroCommits"), 7.6, color: theme.inkMuted, tabular: true)
                }
            }
        }
        .fixedSize()
    }
}

// MARK: - Inline Top 5 Sessions Drill-Down Drawer (ImageRenderer-safe, ZERO SwiftUI Buttons)

struct CostDrillDownDrawerView: View {
    let phase: CostDrillDownPhase
    var isClassic: Bool = false
    var showSourceBadge: Bool = false
    var onCollapse: (() -> Void)? = nil
    var onOpenReplay: ((String) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var closeHovered = false

    var body: some View {
        if let target = phase.activeTarget {
            VStack(alignment: .leading, spacing: 0) {
                drawerHeader(target: target)
                Rectangle().fill(theme.hairline.opacity(0.70)).frame(height: 0.75)
                drawerBody
            }
            .background(theme.surfaceRaised.opacity(theme.isDark ? 0.52 : 0.72))
            .overlay(Rectangle().stroke(theme.hairline.opacity(0.85), lineWidth: 0.75))
            .overlay(alignment: .leading) {
                Rectangle().fill(theme.accent).frame(width: 1.5)
            }
            .padding(.horizontal, isClassic ? 12 : 14)
            .padding(.bottom, 8)
        }
    }

    private func drawerHeader(target: CostDrillDownTarget) -> some View {
        let badge: String = {
            switch target {
            case .day(let dateString, let day, _):
                return String(format: "D%02d · %@", day, dateString)
            case .workspace(let name, _):
                return name.uppercased()
            }
        }()
        return HStack(spacing: 5) {
            monoText(badge, 7.5, weight: .semibold, color: theme.accent, tracking: 0.4, tabular: true)
                .lineLimit(1)
                .truncationMode(.tail)
            monoText("//", 7.2, color: theme.inkMuted.opacity(0.6))
            monoText(loc("drillDownTopSessionsTag").uppercased(), 7.2, weight: .medium, color: theme.inkMuted, tracking: 0.5)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 4)
            monoText("✕", 8.2, weight: .medium, color: closeHovered ? theme.accent : theme.inkMuted)
                .frame(width: 18, height: 16)
                .background(closeHovered && onCollapse != nil ? theme.accent.opacity(theme.isDark ? 0.14 : 0.08) : Color.clear)
                .contentShape(Rectangle())
                .pointingCursor(phase.activeDay != nil ? "drilldown-close-day" : "drilldown-close-ws", enabled: onCollapse != nil) { closeHovered = $0 }
                .onTapGesture {
                    guard let onCollapse else { return }
                    CraftEngine.shared.perform(.chronometerUnpin, enabled: hapticsEnabled && !isStaticRender)
                    onCollapse()
                }
                .help(loc("drillDownCloseHelp"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 18.5)
    }

    @ViewBuilder
    private var drawerBody: some View {
        switch phase {
        case .collapsed:
            EmptyView()
        case .loading:
            monoText(loc("drillDownLoading"), 7.8, color: theme.inkMuted, tracking: 0.4)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
        case .prunedArchiveOnly:
            Text(loc("drillDownPrunedNotice"))
                .font(.system(size: 8.6))
                .foregroundColor(theme.inkMuted)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
        case .empty:
            Text(phase.activeWorkspaceName != nil ? loc("noData") : loc("drillDownEmptyDay"))
                .font(.system(size: 8.6))
                .foregroundColor(theme.inkMuted)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
        case .loaded(_, let sessions):
            let rows = Array(sessions.prefix(CostDrillDownMachine.maxSessions))
            let list = VStack(spacing: 1) {
                ForEach(rows) { session in
                    DrillDownSessionRow(session: session, showSourceBadge: showSourceBadge, onOpenReplay: onOpenReplay)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)

            if rows.count > 4 && !isStaticRender {
                ScrollView(.vertical, showsIndicators: true) {
                    list
                }
                .frame(maxHeight: 108)
            } else {
                list
            }
        }
    }
}

private struct DrillDownSessionRow: View {
    let session: SessionSummaryDigest
    var showSourceBadge: Bool = false
    var onOpenReplay: ((String) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var hovering = false

    private var topologyColor: Color {
        switch session.topology {
        case .swarm: return theme.accent
        case .dynamicWorkflow: return theme.isDark ? Color(rgb: 0x75A8E6) : Color(rgb: 0x3D6BA8)
        case .subagentTree: return theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
        case .battle: return theme.signalAmber
        case .solo: return theme.inkSecondary
        }
    }

    private var rowTooltip: String {
        let tokStr = formatTokensShort(max(0, session.totalTokens)).uppercased()
        let base = "\(session.title) · \(tokStr) TOK"
        return session.isPlayable ? "\(base)\n\(loc("drillDownReplayHelp"))" : base
    }

    var body: some View {
        let canReplay = session.isPlayable && onOpenReplay != nil
        let topoCol = topologyColor

        HStack(spacing: 4) {
            if showSourceBadge {
                AgentSourceMicroBadge(source: session.source, fontSize: 6.4)
            }
            monoText(session.topology.badgeCode, 6.2, weight: .semibold, color: topoCol, tracking: 0.35)
                .padding(.horizontal, 3.5)
                .padding(.vertical, 1.5)
                .background(topoCol.opacity(theme.isDark ? 0.14 : 0.09))
                .overlay(Rectangle().stroke(topoCol.opacity(0.50), lineWidth: 0.6))
                .fixedSize()

            Text(session.title)
                .font(.system(size: 8.8, weight: hovering && canReplay ? .medium : .regular))
                .foregroundColor(hovering && canReplay ? theme.inkPrimary : theme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 3)

            monoText(session.dominantModel.shortCode, 7.2, weight: .medium,
                     color: theme.isMultiColorSpectrum ? theme.modelColor(session.dominantModel) : theme.inkMuted)
                .fixedSize()

            monoText(formatDrillDownDuration(session.durationSec), 7.2, color: theme.inkMuted, tabular: true)
                .fixedSize()

            monoText(formatCostTabular(session.costUSD), 8.2, weight: .medium,
                     color: hovering && canReplay ? theme.accent : theme.inkPrimary, tabular: true)
                .frame(minWidth: 42, alignment: .trailing)
                .fixedSize()

            if session.isPlayable {
                monoText(loc("drillDownReplayBtn"), 6.4, weight: .semibold,
                         color: hovering && canReplay ? theme.invertedInk : theme.accent, tracking: 0.25)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(hovering && canReplay ? theme.accent : theme.accent.opacity(theme.isDark ? 0.14 : 0.08))
                    .overlay(Rectangle().stroke(theme.accent.opacity(0.58), lineWidth: 0.65))
                    .fixedSize()
                    .help(loc("drillDownReplayHelp"))
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 20.5)
        .background(hovering && canReplay ? theme.accent.opacity(theme.isDark ? 0.12 : 0.06) : Color.clear)
        .contentShape(Rectangle())
        .pointingCursor("drilldown-session-\(session.id)", enabled: canReplay) { hovering = $0 }
        .onTapGesture {
            guard canReplay else { return }
            CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled && !isStaticRender)
            onOpenReplay?(session.id)
        }
        .help(rowTooltip)
    }
}

private func formatDrillDownDuration(_ sec: Double) -> String {
    guard sec.isFinite, sec > 0 else { return "0s" }
    let t = max(0, Int(sec.rounded()))
    if t < 60 { return "\(t)s" }
    let h = t / 3600
    let m = (t % 3600) / 60
    if h > 0 { return m > 0 ? "\(h)h \(m)m" : "\(h)h" }
    return "\(m)m"
}
