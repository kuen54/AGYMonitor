import SwiftUI
import AppKit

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

func resolveEffectiveWorkspaces(usage: PeriodUsage, scope: UsagePeriodScope, daily: [DailyUsage]?) -> [WorkspaceUsage] {
    if !usage.workspaces.isEmpty { return usage.workspaces }
    guard scope == .today else { return [] }
    let todayKey = AppDate.dayKey(Date())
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
            if let bundle, let binding = selectedScope {
                HairlineRule(showCrosshairs: false)
                UsageScopeStrip(isInstrument: true, metric: metric, bundle: bundle, selection: binding, year: year, month: month)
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

struct CostInstrumentView: View {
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

    var body: some View {
        InstrumentUsageShell(metric: .cost, usage: usage, bundle: bundle, dailyOverride: dailyOverride, selectedScope: selectedScope, year: year, month: month, includesCodexRates: includesCodexRates) { daily, activeScope in
            let effectiveWorkspaces = resolveEffectiveWorkspaces(usage: usage, scope: activeScope, daily: daily)
            if let daily, !daily.isEmpty {
                HairlineRule(showCrosshairs: true)
                TopographicSignalPlot(
                    kind: .costRelief,
                    data: daily,
                    year: year,
                    month: month,
                    focusedModelId: focusedModelId,
                    selectedDay: drillDownPhase.activeDay,
                    plotHeightOverride: (showSourceBadge && drillDownPhase.activeTarget != nil) ? 112 : nil,
                    onSelectDay: onToggleDay
                )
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
            BoreholeModelSection(usage: usage, focusedModelId: $focusedModelId)
            if !effectiveWorkspaces.isEmpty {
                HairlineRule(showCrosshairs: true)
                TopWorkspacesSection(
                    workspaces: effectiveWorkspaces,
                    totalCost: usage.cost,
                    gitOutcomes: gitOutcomes,
                    selectedWorkspaceName: drillDownPhase.activeWorkspaceName,
                    onSelectWorkspace: onToggleWorkspace
                )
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
    private static let lru = ThreadSafeLRU<Key, TopographicRidgeResult>(maxEntries: 16)
    static func ridge(values: [Double], scaleFactor: Double, layerCount: Int, samplesPerDay: Int) -> TopographicRidgeResult {
        lru.getOrBuild(Key(scaled: values.map { safeRoundedInt($0 * scaleFactor) }, layerCount: layerCount, samplesPerDay: samplesPerDay)) {
            InstrumentMath.buildTopographicRidges(dailyValues: values, layerCount: layerCount, samplesPerDay: samplesPerDay)
        }
    }
}

private let bayer4x4Matrix: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { $0 / 16.0 }

struct TopographicSignalPlot: View {
    let kind: SignalPlotKind
    let data: [DailyUsage]
    let year: Int
    let month: Int
    var focusedModelId: String? = nil
    var selectedDay: Int? = nil
    var plotHeightOverride: CGFloat? = nil
    var onSelectDay: ((Int, DailyUsage?) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var inspection = ChartInspectionState<String, Int>(scope: "")

    private var inspectionScope: String { "\(year)-\(month)-\(kind.isCost ? 0 : 1)" }
    private var cursorToken: String { kind.isCost ? "signalPlot-cost" : "signalPlot-tokens" }
    private var hoveredDay: Int? { inspection.scope == inspectionScope ? inspection.target : nil }

    private let daysInMonth: Int, dailyKey: [Int], activeValues: [Double], dayTopCode: [String?], dayCacheHit: [Int?], dayCacheCliffs: [Int]
    private let dayLookup: [Int: DailyUsage]
    private let maxValue: Double, avgValue: Double, ridge: TopographicRidgeResult, focusedRidge: TopographicRidgeResult?
    private let labelDays: [Int], todayDay: Int?

    init(
        kind: SignalPlotKind,
        data: [DailyUsage],
        year: Int,
        month: Int,
        focusedModelId: String? = nil,
        selectedDay: Int? = nil,
        plotHeightOverride: CGFloat? = nil,
        onSelectDay: ((Int, DailyUsage?) -> Void)? = nil
    ) {
        self.kind = kind
        self.data = data
        self.year = year
        self.month = month
        self.focusedModelId = focusedModelId
        self.selectedDay = selectedDay
        self.plotHeightOverride = plotHeightOverride
        self.onSelectDay = onSelectDay

        let totalDays = AppDate.daysInMonth(year: year, month: month) ?? 30
        self.daysInMonth = totalDays
        let lookup = Dictionary(data.map { ($0.day, $0) }, uniquingKeysWith: { _, l in l }), scale: Double = kind.isCost ? 1000.0 : 1.0
        self.dayLookup = lookup
        var totalVals = [Double](repeating: 0, count: totalDays), focusedVals = [Double](repeating: 0, count: totalDays)
        var topCodes = [String?](repeating: nil, count: totalDays), hits = [Int?](repeating: nil, count: totalDays)
        var cliffs = [Int](repeating: 0, count: totalDays)
        let fidLower = focusedModelId?.lowercased(), targetClass = fidLower.flatMap { ExternalModelBucket(rawValue: $0)?.fallbackModelClass ?? ModelClass.parse($0) }

        for day in 1...totalDays {
            let idx = day - 1
            guard let u = lookup[day] else { continue }
            totalVals[idx] = kind.isCost ? u.cost : Double(u.totalTokens)
            cliffs[idx] = max(0, u.cacheCliffs)
            if let fid = focusedModelId {
                if kind.isCost {
                    if let exact = u.models.first(where: { $0.id == fid || $0.id.lowercased() == fidLower }) { focusedVals[idx] = exact.cost }
                    else if let cls = targetClass { focusedVals[idx] = u.models.filter { $0.modelClass == cls }.reduce(0) { $0 + $1.cost } }
                    topCodes[idx] = u.models.max(by: { $0.cost < $1.cost })?.shortCode
                } else if let m = u.models.first(where: { $0.id == fid }) {
                    focusedVals[idx] = Double(m.totalTokens)
                    hits[idx] = UsageTelemetryLogic.cacheHitPercent(input: m.inputTokens, cacheRead: m.cacheRead).map { Int($0.rounded()) }
                    topCodes[idx] = m.shortCode
                }
            } else {
                focusedVals[idx] = totalVals[idx]
                if kind.isCost { topCodes[idx] = u.models.max(by: { $0.cost < $1.cost })?.shortCode }
                else {
                    hits[idx] = UsageTelemetryLogic.cacheHitPercent(input: u.models.reduce(0) { $0 + $1.inputTokens },
                                                                    cacheRead: u.models.reduce(0) { $0 + $1.cacheRead }).map { Int($0.rounded()) }
                    topCodes[idx] = u.models.max(by: { $0.totalTokens < $1.totalTokens })?.shortCode
                }
            }
        }
        self.dailyKey = totalVals.map { safeRoundedInt($0 * scale) }
        self.activeValues = kind.isCost ? totalVals : focusedVals
        self.dayTopCode = topCodes
        self.dayCacheHit = hits
        self.dayCacheCliffs = cliffs
        self.maxValue = totalVals.max() ?? 0
        self.avgValue = UsageTelemetryLogic.dailyAverage(daily: data, modeIsCost: kind.isCost)
        self.ridge = SignalRidgeCache.ridge(values: totalVals, scaleFactor: scale, layerCount: kind.layerCount, samplesPerDay: kind.samplesPerDay)
        self.focusedRidge = focusedModelId.map { _ in SignalRidgeCache.ridge(values: focusedVals, scaleFactor: scale, layerCount: 4, samplesPerDay: 6) }
        var labels: Set<Int> = [1, totalDays]
        if totalDays >= 8 { for d in stride(from: 5, through: totalDays - 3, by: 5) { labels.insert(d) } }
        self.labelDays = labels.sorted()
        let now = AppDate.gregorian.dateComponents([.year, .month, .day], from: Date())
        self.todayDay = (now.year == year && now.month == month) ? now.day : nil
    }

    var body: some View {
        let artKey = TelemetryArtKey("signalPlot", ints: [kind.isCost ? 0 : 1, safeRoundedInt(avgValue * (kind.isCost ? 1000.0 : 1.0), min: 0)] + dailyKey, theme: theme.cacheKey)
        VStack(alignment: .leading, spacing: 6) {
            headerRow
            GeometryReader { geo in
                ZStack {
                    CachedTelemetryArtwork(key: artKey, width: geo.size.width, height: geo.size.height) { staticPlotCanvas }
                        .opacity(focusedModelId != nil ? 0.24 : 1.0).allowsHitTesting(false)
                    if let fRidge = focusedRidge { focusedSubCanvas(fRidge).allowsHitTesting(false) }
                    overlayCanvas.padding(.horizontal, -9).allowsHitTesting(false)

                    Color.clear.contentShape(Rectangle())
                        .onContinuousHover(coordinateSpace: .local) { phase in
                            if case .active(let pt) = phase {
                                PointingCursorCoordinator.shared.setPointing(onSelectDay != nil, token: cursorToken)
                                let nextDay = InstrumentMath.nearestDay(normalizedX: Double(pt.x) / max(1.0, Double(geo.size.width)), daysInMonth: max(1, daysInMonth))
                                inspection.syncScope(inspectionScope)
                                if inspection.target != nextDay {
                                    inspection.setTarget(nextDay)
                                    let idx = nextDay - 1, activeRidge = focusedRidge ?? ridge
                                    let isPeak = activeRidge.peakValue > 0 && activeRidge.peakIndex == idx
                                    if kind.isCost { CraftEngine.shared.perform(isPeak ? .costRidgePeak : .costRidgeDay, enabled: hapticsEnabled && !isStaticRender) }
                                    else if idx >= 0 && idx < activeValues.count && activeValues[idx] > 0 {
                                        CraftEngine.shared.perform(isPeak ? .tokenMatrixPeak : .tokenMatrixCell, enabled: hapticsEnabled && !isStaticRender)
                                    }
                                }
                            } else {
                                PointingCursorCoordinator.shared.setPointing(false, token: cursorToken)
                                if inspection.target != nil { inspection.reset() }
                            }
                        }
                        .onTapGesture(coordinateSpace: .local) { pt in
                            guard let onSelectDay else { return }
                            let day = InstrumentMath.nearestDay(normalizedX: Double(pt.x) / max(1.0, Double(geo.size.width)), daysInMonth: max(1, daysInMonth))
                            CraftEngine.shared.perform(.chronometerPin, enabled: hapticsEnabled && !isStaticRender)
                            onSelectDay(day, dayLookup[day])
                        }
                }
            }
            .frame(height: plotHeightOverride ?? kind.plotHeight)
            CalibratedDayAxis(daysInMonth: daysInMonth, labelDays: labelDays, todayDay: todayDay)
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 9)
        .syncInspection($inspection, scope: inspectionScope, panelVisible: isPanelVisible, cursorToken: cursorToken)
        .onChange(of: onSelectDay != nil) { enabled in
            if !enabled { PointingCursorCoordinator.shared.setPointing(false, token: cursorToken) }
        }
    }

    private var headerRow: some View {
        let avgText = kind.isCost ? formatCost(avgValue) : formatTokensShort(safeRoundedInt(avgValue, min: 0)).uppercased()
        let maxText = kind.isCost ? formatCost(maxValue) : formatTokensShort(safeRoundedInt(maxValue, min: 0)).uppercased()
        let inspectedDay = hoveredDay ?? selectedDay
        let isPinnedOnly = (hoveredDay == nil && selectedDay != nil)
        return PlateHeaderRow(index: kind.isCost ? "01.1" : "02.2",
                              title: "\(loc(kind.isCost ? "topoRidgeTitle" : "densityMatrixTitle")) // \(String(format: "%04d.%02d", year, month))") {
            if let day = inspectedDay, day >= 1, day <= daysInMonth {
                let idx = day - 1, val = activeValues[idx]
                let formatted = kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased()
                let suffix = (!kind.isCost ? dayCacheHit[idx].map { " · HIT \($0)%" } : nil) ?? dayTopCode[idx].map { " · \($0)" } ?? ""
                let prefix = isPinnedOnly ? "◆ " : ""
                HStack(spacing: 3) {
                    monoText(String(format: "%@D%02d · %@%@", prefix, day, formatted, suffix), 8, weight: .semibold, color: theme.accent, tabular: true).lineLimit(1)
                    if !kind.isCost && dayCacheCliffs[idx] > 0 {
                        monoText("· CLIFF \(dayCacheCliffs[idx])", 8, weight: .semibold, color: theme.signalAmber, tabular: true).lineLimit(1)
                    }
                }
            } else if let fid = focusedModelId {
                let code = ExternalModelBucket(rawValue: fid.lowercased())?.shortCode
                    ?? (ModelClass(rawValue: fid.lowercased()) ?? ModelClass.classify(fid)).shortCode
                monoText("\(code) · ISOLATED", 8, weight: .semibold, color: theme.accent)
            } else {
                HStack(spacing: 3) {
                    monoText("\(String(format: loc("avgFmt"), avgText))/D", 8,
                             color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(theme.isDark ? 0.90 : 0.86), tabular: true)
                    monoText("· \(String(format: loc("maxFmt"), maxText))", 8, color: theme.inkMuted, tabular: true)
                }
            }
        }
        .help(onSelectDay != nil ? loc("drillDownClickHint") : "")
    }

    private var staticPlotCanvas: some View {
        Canvas { context, size in
            drawStaticPlot(in: context, size: size)
        }
    }

    private func drawStaticPlot(in context: GraphicsContext, size: CGSize) {
            let topPad = kind.topPad, baseY = size.height - 1, usableH = max(20, baseY - topPad)
            let outerPoints = ridge.layers.first?.points ?? []
            func toPt(_ p: Point2D) -> CGPoint { CGPoint(x: CGFloat(p.x) * size.width, y: baseY - CGFloat(p.y) * usableH) }

            if !kind.isCost {
                var matrix = Path()
                matrix.addDotGrid(in: CGRect(x: 0, y: topPad, width: size.width, height: max(0, baseY - topPad - 2)), spacing: 4.8, dotSize: 0.85)
                context.fill(matrix, with: .color(theme.hairline.opacity(0.46)))
            }
            if ridge.maxValue > 0 && avgValue > 0 {
                let avgCol = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
                let ay = baseY - CGFloat(min(1.0, avgValue / ridge.maxValue)) * usableH
                context.strokeLine(CGPoint(x: 0, y: ay), CGPoint(x: size.width, y: ay), color: avgCol.opacity(theme.isDark ? 0.55 : 0.48), lineWidth: 0.75, dash: [2.5, 3.5])
                let leftClear = max(sampleRidgeCrestNormY(outerPoints: outerPoints, at: 0), sampleRidgeCrestNormY(outerPoints: outerPoints, at: 0.04))
                    <= max(sampleRidgeCrestNormY(outerPoints: outerPoints, at: 1), sampleRidgeCrestNormY(outerPoints: outerPoints, at: 0.96))
                context.drawMono("AVG", size: 6.5, weight: .medium, color: avgCol.opacity(theme.isDark ? 0.90 : 0.84),
                                 at: CGPoint(x: leftClear ? 2 : size.width - 2, y: max(6, ay - 5)), anchor: leftClear ? .leading : .trailing)
            }
            if outerPoints.count >= 2 {
                let mapped = outerPoints.map(toPt)
                var silhouette = Path()
                silhouette.addAreaUnderCurve(mapped, baseY: baseY)
                let washStops: [Gradient.Stop] = theme.isMultiColorSpectrum
                    ? [.init(color: theme.accent.opacity(theme.isDark ? 0.16 : 0.095), location: 0), .init(color: theme.accentSecondary.opacity(theme.isDark ? 0.12 : 0.075), location: 0.36),
                       .init(color: theme.accentTertiary.opacity(theme.isDark ? 0.11 : 0.07), location: 0.68), .init(color: theme.accentQuaternary.opacity(theme.isDark ? 0.08 : 0.05), location: 1)]
                    : [.init(color: theme.accent.opacity(theme.isDark ? 0.15 : 0.09), location: 0), .init(color: theme.accentSecondary.opacity(theme.isDark ? 0.10 : 0.065), location: 0.56),
                       .init(color: theme.accentSecondary.opacity(0.012), location: 1)]
                context.fill(silhouette, with: .linearGradient(Gradient(stops: washStops), startPoint: CGPoint(x: 0, y: topPad), endPoint: CGPoint(x: 0, y: baseY)))

                if kind.isCost { drawCostStipple(in: context, size: size, silhouette: silhouette, outerPoints: outerPoints, topPad: topPad, baseY: baseY, usableH: usableH) }
                else { drawTokenStipple(in: context, size: size, outerPoints: outerPoints, topPad: topPad, baseY: baseY, usableH: usableH) }

                let isoLayers = kind.isCost ? Array(ridge.layers.dropFirst().reversed()) : Array(ridge.layers.dropFirst().prefix(3).reversed())
                for layer in isoLayers where layer.points.count >= 2 {
                    var iso = Path()
                    iso.addPolyline(layer.points.map(toPt))
                    let col: Color = theme.isMultiColorSpectrum
                        ? theme.elevationColor(normalized: layer.factor).opacity(kind.isCost ? ((theme.isDark ? 0.44 : 0.40) + 0.30 * layer.factor) : (theme.isDark ? 0.62 : 0.56))
                        : (layer.factor < 0.72 ? theme.accentSecondary.opacity(0.29 + 0.25 * max(0, min(1, layer.factor / 0.72)))
                           : theme.accent.opacity(kind.isCost ? ((theme.isDark ? 0.34 : 0.28) + 0.24 * layer.factor) : (theme.isDark ? 0.50 : 0.42)))
                    context.stroke(iso, with: .color(col), lineWidth: kind.isCost ? 0.70 : 0.68)
                }

                var crest = Path()
                crest.addPolyline(mapped)
                context.stroke(crest, with: .linearGradient(Gradient(stops: [.init(color: theme.accent.opacity(theme.isDark ? 0.26 : 0.13), location: 0), .init(color: theme.accent.opacity(0), location: 0.64)]),
                                                            startPoint: CGPoint(x: 0, y: topPad), endPoint: CGPoint(x: 0, y: baseY)),
                               lineWidth: theme.isDark ? (kind.isCost ? 4.5 : 3.8) : (kind.isCost ? 3.0 : 2.6))
                if theme.isDark { context.stroke(crest, with: .color(theme.inkPrimary.opacity(0.21)), lineWidth: kind.isCost ? 2.0 : 1.8) }
                let crestStops: [Gradient.Stop] = theme.isMultiColorSpectrum
                    ? [.init(color: theme.accent, location: 0), .init(color: theme.accentSecondary, location: 0.40),
                       .init(color: theme.accentTertiary, location: 0.72), .init(color: theme.accentQuaternary, location: 1)]
                    : [.init(color: theme.accent, location: 0), .init(color: theme.inkPrimary.opacity(0.88), location: 0.57),
                       .init(color: theme.accentSecondary.opacity(0.81), location: 1)]
                context.stroke(crest, with: .linearGradient(Gradient(stops: crestStops), startPoint: CGPoint(x: 0, y: topPad), endPoint: CGPoint(x: 0, y: baseY)),
                               lineWidth: kind.isCost ? 1.15 : 1.05)
            }
            context.fillRect(CGRect(x: 0, y: baseY, width: size.width, height: 0.85), color: theme.hairlineStrong)
    }

    private func drawCostStipple(in context: GraphicsContext, size: CGSize, silhouette: Path, outerPoints: [Point2D], topPad: CGFloat, baseY: CGFloat, usableH: CGFloat) {
        context.drawLayer { layer in
            layer.clip(to: silhouette)
            var bands = [Path(), Path(), Path(), Path()], sy = topPad + 1, rowIdx = 0
            while sy < baseY - 2 {
                let bi = min(3, max(0, Int(Double(max(0, min(1, (baseY - sy) / usableH))) * 4.0)))
                var x = -CGFloat((rowIdx * 3) % 7) * 1.1
                while x < size.width {
                    let x0 = max(0, x), x1 = min(size.width, x + 5.5)
                    if x1 > x0 { bands[bi].addSegment(CGPoint(x: x0, y: sy), CGPoint(x: x1, y: sy)) }
                    x += 8.7
                }
                sy += 3.6
                rowIdx += 1
            }
            let colors: [Color] = theme.isMultiColorSpectrum
                ? [theme.accentQuaternary.opacity(theme.isDark ? 0.22 : 0.16), theme.accentTertiary.opacity(theme.isDark ? 0.24 : 0.18),
                   theme.accentSecondary.opacity(theme.isDark ? 0.22 : 0.16), theme.accent.opacity(theme.isDark ? 0.26 : 0.18)]
                : [theme.accentSecondary.opacity(theme.isDark ? 0.14 : 0.11), theme.accentSecondary.opacity(theme.isDark ? 0.19 : 0.15),
                   theme.inkPrimary.opacity(0.098), theme.accent.opacity(theme.isDark ? 0.22 : 0.16)]
            for i in 0..<4 { layer.strokeIfNonEmpty(bands[i], color: colors[i], lineWidth: 0.65) }
        }
        let step: CGFloat = 2.3, cols = Int(ceil(size.width / step)), rows = Int((baseY - topPad + 4) / step)
        var peak = Path(), dense = Path(), midLow = Path(), valley = Path()
        for ix in 0...cols {
            let px = CGFloat(ix) * step, crestNorm = sampleRidgeCrestNormY(outerPoints: outerPoints, at: Double(px / max(1, size.width)))
            guard crestNorm > 0.025 else { continue }
            let crestY = baseY - CGFloat(crestNorm) * usableH
            let r0 = max(0, Int((crestY - topPad - 3) / step)), r1 = min(rows, Int((baseY - topPad) / step))
            guard r0 <= r1 else { continue }
            for iy in r0...r1 {
                let h = stippleHash(ix, iy)
                let stepD = Double(step)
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
                    if elev >= 0.72 { peak.addRect(r) } else if elev >= 0.48 { dense.addRect(r) } else if elev >= 0.24 { midLow.addRect(r) } else { valley.addRect(r) }
                } else {
                    if dist >= -2 && dist < 10 && crestNorm >= 0.70 { peak.addRect(r) } else if dist >= 0 && dist < 13 { dense.addRect(r) } else { valley.addRect(r) }
                }
            }
        }
        context.fillIfNonEmpty(valley, color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(theme.isDark ? 0.56 : 0.48))
        context.fillIfNonEmpty(midLow, color: theme.accentTertiary.opacity(theme.isDark ? 0.64 : 0.56))
        context.fillIfNonEmpty(dense, color: (theme.isMultiColorSpectrum ? theme.accentSecondary : theme.inkPrimary).opacity(theme.isDark ? 0.68 : 0.60))
        context.fillIfNonEmpty(peak, color: theme.accent.opacity(theme.isDark ? 0.88 : 0.80))
    }

    private func drawTokenStipple(in context: GraphicsContext, size: CGSize, outerPoints: [Point2D], topPad: CGFloat, baseY: CGFloat, usableH: CGFloat) {
        let cell: CGFloat = 2.5, cols = max(1, Int((size.width / cell).rounded())), stepX = size.width / CGFloat(cols), rows = Int((baseY - topPad + 2) / cell)
        var low = Path(), midLow = Path(), mid = Path(), peak = Path()
        for ix in 0..<cols {
            let px = (CGFloat(ix) + 0.5) * stepX, crestNorm = sampleRidgeCrestNormY(outerPoints: outerPoints, at: Double(px / max(1, size.width)))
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
                    if (iy & 1) == 0 && ((h >> 22) & 3) == 0 { peak.addRect(CGRect(x: max(0, min(size.width - 2.5, dx - 1.2)), y: dy - 0.42, width: 2.5, height: 0.85)) }
                    else { peak.addRect(.centered(at: CGPoint(x: dx, y: dy), size: ((h >> 24) & 1 == 0) ? 1.15 : 1.35)) }
                } else if theme.isMultiColorSpectrum {
                    let r = CGRect.centered(at: CGPoint(x: dx, y: dy), size: relH > 0.55 ? 1.15 : 0.95)
                    if elev >= 0.52 { mid.addRect(r) } else if elev >= 0.26 { midLow.addRect(r) } else { low.addRect(r) }
                } else if elev < 0.48 { low.addRect(.centered(at: CGPoint(x: dx, y: dy), size: relH > 0.52 ? 1.1 : (relH > 0.25 ? 0.95 : 0.85))) }
                else if relH > 0.72 && (iy & 1) == 0 && ((h >> 22) & 3) == 0 { mid.addRect(CGRect(x: max(0, min(size.width - 2.2, dx - 1.1)), y: dy - 0.38, width: 2.2, height: 0.75)) }
                else { mid.addRect(.centered(at: CGPoint(x: dx, y: dy), size: relH > 0.58 ? 1.18 : 1.02)) }
            }
        }
        context.fillIfNonEmpty(low, color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(theme.isDark ? 0.60 : 0.52))
        context.fillIfNonEmpty(midLow, color: theme.accentTertiary.opacity(theme.isDark ? 0.68 : 0.58))
        context.fillIfNonEmpty(mid, color: (theme.isMultiColorSpectrum ? theme.accentSecondary : theme.inkPrimary).opacity(theme.isDark ? 0.68 : 0.60))
        if !peak.isEmpty {
            if theme.isDark { context.stroke(peak, with: .color(theme.accent.opacity(0.24)), lineWidth: 2.2) }
            context.fill(peak, with: .color(theme.accent.opacity(theme.isDark ? 0.96 : 0.92)))
        }
    }

    private func focusedSubCanvas(_ fRidge: TopographicRidgeResult) -> some View {
        Canvas { context, size in
            let topPad = kind.topPad, baseY = size.height - 1, usableH = max(20, baseY - topPad)
            guard ridge.maxValue > 0, (kind.isCost ? fRidge.maxValue > 0 : true), let fOuter = fRidge.layers.first, fOuter.points.count >= 2 else { return }
            let scale = min(1.0, fRidge.maxValue / ridge.maxValue)
            func toPt(_ p: Point2D) -> CGPoint { CGPoint(x: CGFloat(p.x) * size.width, y: baseY - CGFloat(p.y * scale) * usableH) }
            let mapped = fOuter.points.map(toPt)
            var area = Path()
            area.addAreaUnderCurve(mapped, baseY: baseY)
            context.fill(area, with: .linearGradient(Gradient(colors: [theme.accent.opacity(theme.isDark ? 0.28 : 0.20), theme.accent.opacity(0.028)]),
                                                     startPoint: CGPoint(x: 0, y: topPad), endPoint: CGPoint(x: 0, y: baseY)))
            if !kind.isCost {
                var dots = Path()
                let step: CGFloat = 3.2, cols = max(1, Int((size.width / step).rounded())), stepX = size.width / CGFloat(cols), rows = Int((baseY - topPad) / step)
                for ix in 0..<cols {
                    let px = (CGFloat(ix) + 0.5) * stepX, cNorm = sampleRidgeCrestNormY(outerPoints: fOuter.points, at: Double(px / max(1, size.width))) * scale
                    guard cNorm > 0.015 else { continue }
                    let cy = baseY - CGFloat(cNorm) * usableH, r0 = max(0, Int((cy - topPad) / step)), r1 = min(rows, Int((baseY - topPad - 1) / step))
                    guard r0 <= r1 else { continue }
                    for iy in r0...r1 {
                        let py = topPad + CGFloat(iy) * step
                        guard py >= cy else { continue }
                        if bayer4x4Matrix[((iy & 3) << 2) | (ix & 3)] < 0.25 + 0.55 * Double((baseY - py) / max(1.0, baseY - cy)) {
                            dots.addRect(.centered(at: CGPoint(x: px, y: py), size: 1.1))
                        }
                    }
                }
                context.fillIfNonEmpty(dots, color: theme.accent.opacity(theme.isDark ? 0.64 : 0.54))
            }
            for sub in fRidge.layers.dropFirst() where sub.points.count >= 2 {
                var p = Path()
                p.addPolyline(sub.points.map(toPt))
                context.stroke(p, with: .color(theme.accent.opacity(0.34 * sub.factor)), lineWidth: kind.isCost ? 0.7 : 0.55)
            }
            var crest = Path()
            crest.addPolyline(mapped)
            if theme.isDark { context.stroke(crest, with: .color(theme.accent.opacity(0.31)), lineWidth: 3.7) }
            context.stroke(crest, with: .color(theme.accent), lineWidth: kind.isCost ? 1.4 : 1.3)
        }
    }

    private var overlayCanvas: some View {
        Canvas { context, size in
            drawOverlay(in: context, size: size)
        }
    }

    private func drawOverlay(in context: GraphicsContext, size: CGSize) {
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
                if !kind.isCost, let fRidge = focusedRidge, idx < fRidge.dayAnchors.count {
                    let fa = fRidge.dayAnchors[idx]
                    return Point2D(x: fa.x, y: fa.y * (maxValue > 0 ? min(1.0, fRidge.maxValue / maxValue) : 0))
                } else if idx < ridge.dayAnchors.count { return ridge.dayAnchors[idx] }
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
                let sAnchor = anchorFor(day: sel), sPt = toPt(sAnchor), isActiveOnly = (hoveredDay == nil)
                let lineAlpha: Double = isActiveOnly ? 0.68 : 0.34
                context.strokeLine(CGPoint(x: sPt.x, y: 0), CGPoint(x: sPt.x, y: sPt.y), color: theme.accent.opacity(lineAlpha * 0.55), lineWidth: 0.75, dash: [2, 2.5])
                context.strokeLine(sPt, CGPoint(x: sPt.x, y: baseY), color: theme.accent.opacity(lineAlpha), lineWidth: isActiveOnly ? 1.15 : 0.85)
                if hoveredDay != sel {
                    if theme.isDark && isActiveOnly { context.fillCircle(at: sPt, radius: 7.5, color: theme.accent.opacity(0.18)) }
                    context.fill(diamondPath(at: sPt, radius: isActiveOnly ? 3.8 : 2.9), with: .color(theme.accent.opacity(isActiveOnly ? 0.96 : 0.65)))
                    context.fill(diamondPath(at: CGPoint(x: sPt.x, y: baseY), radius: 2.1), with: .color(theme.accent.opacity(isActiveOnly ? 0.9 : 0.55)))
                }
            }

            if let day = hoveredDay, day >= 1, day <= count {
                let idx = day - 1, val = idx < activeValues.count ? activeValues[idx] : 0
                let anchor = anchorFor(day: day)
                let pt = toPt(anchor)
                context.strokeLine(CGPoint(x: pt.x, y: 0), CGPoint(x: pt.x, y: baseY), color: theme.accent.opacity(0.55), lineWidth: 0.75)
                if kind.isCost || val > 0 {
                    context.strokeLine(CGPoint(x: plotMinX, y: pt.y), CGPoint(x: plotMaxX, y: pt.y), color: theme.accent.opacity(0.36), lineWidth: 0.75, dash: [2, 2.5])
                    context.strokeLine(pt, CGPoint(x: pt.x, y: baseY), color: theme.accent, lineWidth: 1.25)
                    context.strokeReticle(at: pt, radius: kind.isCost ? 6.5 : 6.0, arm: 3.1, color: theme.accent, lineWidth: 0.85)
                    context.fillRect(.centered(at: pt, size: 3.8), color: theme.accent)
                }
                let l1 = String(format: "D%02d  %@", day, kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased())
                let l2 = (!kind.isCost ? dayCacheHit[idx].map { String(format: "HIT %d%%  Y%.2f", $0, anchor.y) } : nil) ?? String(format: "X%.2f  Y%.2f", anchor.x, anchor.y)
                drawHUD(l1: l1, l2: l2, l2Col: theme.inkSecondary, right: anchor.x < 0.62, refX: pt.x, refY: max(11, min(baseY - 18, pt.y - 7)), gap: 11)
            } else if let sel = selectedDay, sel >= 1, sel <= count {
                let idx = sel - 1, val = idx < activeValues.count ? activeValues[idx] : 0
                let anchor = anchorFor(day: sel), pt = toPt(anchor)
                let valStr = kind.isCost ? formatCostTabular(val) : formatTokensShort(safeRoundedInt(val, min: 0)).uppercased()
                let l1 = String(format: "◆ D%02d  %@", sel, valStr)
                let l2 = (!kind.isCost ? dayCacheHit[idx].map { String(format: "HIT %d%%  PIN", $0) } : nil) ?? String(format: "X%.2f  Y%.2f", anchor.x, anchor.y)
                drawHUD(l1: l1, l2: l2, l2Col: theme.inkMuted, right: anchor.x < 0.62, refX: pt.x, refY: max(11, min(baseY - 18, pt.y - 7)), gap: 10, withBackdrop: true)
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

// MARK: - Borehole Geological Core Model Section

struct BoreholeModelSection: View {
    let usage: PeriodUsage
    @Binding var focusedModelId: String?

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var focusState = ModelFocusState()

    private let rowHeight: CGFloat = 21, depthRulerWidth: CGFloat = 22, coreWidth: CGFloat = 52, bracketAllowance: CGFloat = 6, leaderWidth: CGFloat = 22

    var body: some View {
        let models = capDisplayModels(usage.models.filter { $0.cost >= 0.005 }, maxRows: 6, byCost: true)
        let totalCost = usage.cost > 0 ? usage.cost : models.reduce(0) { $0 + $1.cost }
        let slices = InstrumentMath.buildBoreholeSlices(items: models.map { ($0.id, $0.cost) }, minSliceFraction: 0.085)
        let diagramH = max(68, CGFloat(models.count) * rowHeight), bracketTargetId = focusedModelId ?? models.max(by: { $0.cost < $1.cost })?.id

        VStack(alignment: .leading, spacing: 7) {
            PlateHeaderRow(index: "01.2", title: loc("boreholeTitle")) {
                if let fid = focusedModelId, let fm = models.first(where: { $0.id == fid }) {
                    monoText(String(format: "%@ · %.1f%%", fm.shortCode, totalCost > 0 ? (fm.cost / totalCost) * 100 : 0), 8, weight: .semibold, color: theme.accent)
                } else {
                    let wsTooltip = usage.workspaces.prefix(3).map { ws -> String in
                        let p = totalCost > 0 ? safeRoundedInt((CoreKit.nonNeg(ws.cost) / totalCost) * 100.0, min: 0, max: 100) : 0
                        return "\(ws.name): \(formatCostTabular(ws.cost)) (\(p)%)"
                    }.joined(separator: "\n")
                    monoText(String(format: "%02d STRATA", models.count), 8, weight: .medium, color: theme.accentSecondary.opacity(theme.isDark ? 0.88 : 0.82))
                        .help(wsTooltip)
                }
            }
            if models.isEmpty {
                monoText(loc("noData").uppercased(), 9.5, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 14)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    boreholeCoreColumn(models: models, slices: slices, bracketTargetId: bracketTargetId, height: diagramH)
                    leaderLinesCanvas(models: models, slices: slices, bracketTargetId: bracketTargetId).frame(width: leaderWidth, height: diagramH)
                    VStack(spacing: 0) {
                        ForEach(Array(models.enumerated()), id: \.element.id) { idx, m in
                            modelCalloutRow(m, index: idx, totalCost: totalCost, isBracketed: m.id == bracketTargetId).frame(height: rowHeight)
                        }
                    }
                    .frame(height: diagramH, alignment: .top)
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 11)
        .onChange(of: focusedModelId) { if $0 == nil { focusState.reset() } }
        .onChange(of: models.map(\.id)) { ids in
            let valid = Set(ids)
            focusState.reconcile(validIds: valid)
            if let fid = focusedModelId, !valid.contains(fid) { focusedModelId = focusState.effectiveFocusedId }
        }
        .onDisappear {
            focusState.reset()
            if focusedModelId != nil { focusedModelId = nil }
        }
    }

    private func boreholeCoreColumn(models: [ModelUsage], slices: [BoreholeSlice], bracketTargetId: String?, height: CGFloat) -> some View {
        let modelById = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { _, l in l })
        let strata: [(id: String, cls: ModelClass, y0: Double, y1: Double)] = slices.compactMap { s in modelById[s.id].map { (s.id, $0.modelClass, s.yStart, s.yEnd) } }
        let colW = depthRulerWidth + coreWidth + bracketAllowance
        let artKey = TelemetryArtKey("borehole", ints: strata.flatMap { [$0.cls.rawValue.hashValue, Int(($0.y0 * 10000).rounded()), Int(($0.y1 * 10000).rounded())] },
                                     strings: strata.map(\.id), theme: theme.cacheKey)

        return ZStack(alignment: .topLeading) {
            CachedTelemetryArtwork(key: artKey, width: colW, height: height) {
                Canvas { context, size in
                    let coreX = depthRulerWidth, innerH = size.height - 1, coreRect = CGRect(x: coreX, y: 0.5, width: coreWidth, height: innerH)
                    context.fillRect(coreRect, color: theme.surface)
                    context.drawDepthRuler(x: coreX, height: size.height, tickMajor: 5, tickMinor: 3, labelOffset: 7, fontSize: 6.5, labelWeight: .medium,
                                           labelColor: theme.accentSecondary.opacity(theme.isDark ? 0.82 : 0.76),
                                           minorColor: theme.accentSecondary.opacity(theme.isDark ? 0.30 : 0.26), majorColor: theme.accentSecondary.opacity(theme.isDark ? 0.58 : 0.50))
                    let usesMono = theme.preset.usesMonochromeStrata
                    var seams = Path()
                    for s in strata {
                        let y0 = 0.5 + CGFloat(s.y0) * innerH, y1 = 0.5 + CGFloat(s.y1) * innerH
                        let rect = CGRect(x: coreX + 0.5, y: y0, width: coreWidth - 1, height: max(1, y1 - y0))
                        let ink = usesMono ? theme.inkPrimary.opacity(0.80) : theme.modelColor(s.cls).opacity(theme.isDark ? 0.92 : 0.88)
                        var ctx = context
                        Self.drawLithology(in: &ctx, rect: rect, modelClass: s.cls, ink: ink, isDark: theme.isDark)
                        if s.y1 < 0.999 { seams.addSegment(CGPoint(x: coreX, y: y1), CGPoint(x: coreX + coreWidth, y: y1)) }
                    }
                    context.strokeIfNonEmpty(seams, color: theme.inkPrimary.opacity(0.45), lineWidth: 0.75)
                    context.strokeRect(coreRect, color: theme.hairlineStrong.opacity(0.95), lineWidth: 0.85)
                }
            }
            .allowsHitTesting(false)

            Canvas { context, size in
                let innerH = size.height - 1
                var dim = Path()
                for s in strata {
                    let y0 = 0.5 + CGFloat(s.y0) * innerH, y1 = 0.5 + CGFloat(s.y1) * innerH
                    if let fid = focusedModelId, fid != s.id { dim.addRect(CGRect(x: depthRulerWidth + 0.5, y: y0, width: coreWidth - 1, height: max(1, y1 - y0))) }
                    if s.id == bracketTargetId { context.fillRect(CGRect(x: depthRulerWidth + coreWidth + 2.5, y: y0 + 0.5, width: 2.2, height: max(3, (y1 - y0) - 1)), color: theme.accent) }
                }
                context.fillIfNonEmpty(dim, color: theme.surface.opacity(theme.isDark ? 0.62 : 0.66))
            }
            .allowsHitTesting(false)
        }
        .frame(width: colW, height: height).contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            let hit: String? = { if case .active(let pt) = phase { return InstrumentMath.hitTestBoreholeSlice(normalizedY: min(1, max(0, Double(pt.y / max(1, height)))), slices: slices) } else { return nil } }()
            if focusState.columnHoveredId != hit { focusState.setColumnHover(hit) }
            let next = focusState.effectiveFocusedId
            if focusedModelId != next {
                focusedModelId = next
                if next != nil { CraftEngine.shared.perform(.costStrataShift, enabled: hapticsEnabled) }
            }
        }
    }

    private static func drawLithology(in context: inout GraphicsContext, rect: CGRect, modelClass: ModelClass, ink: Color, isDark: Bool) {
        guard rect.width > 1, rect.height > 1 else { return }
        context.drawLayer { layer in
            layer.clip(to: Path(rect))
            switch modelClass {
            case .carbon:
                layer.fillRect(rect, color: ink.opacity(isDark ? 0.14 : 0.08))
                var dots = Path()
                for r in 0...(Int(rect.height / 2.8) + 1) {
                    for c in 0...(Int(rect.width / 2.8) + 1) {
                        let h = stippleHash(c, r, 11)
                        guard (h & 7) < 5 else { continue }
                        let px = rect.minX + CGFloat(c) * 2.8 + (CGFloat((h >> 3) & 0xF) / 15.0 - 0.5) * 1.8
                        let py = rect.minY + CGFloat(r) * 2.8 + (CGFloat((h >> 7) & 0xF) / 15.0 - 0.5) * 1.8
                        let sz: CGFloat = ((h >> 12) & 1 == 0) ? 0.9 : 1.2
                        dots.addRect(CGRect(x: px, y: py, width: sz, height: sz))
                    }
                }
                layer.fill(dots, with: .color(ink.opacity(0.68)))
            case .argon:
                layer.fillRect(rect, color: ink.opacity(isDark ? 0.08 : 0.045))
                var waves = Path(), y = rect.minY + 2.2, row = 0
                while y < rect.maxY + 2 {
                    var pts: [CGPoint] = [], x = rect.minX - 2
                    while x <= rect.maxX + 2 {
                        pts.append(CGPoint(x: x, y: y + CGFloat(sin(Double(x) * 0.24 + Double(row) * 1.15)) * 1.25))
                        x += 2.0
                    }
                    waves.addPolyline(pts)
                    y += 3.4
                    row += 1
                }
                layer.stroke(waves, with: .color(ink.opacity(0.62)), lineWidth: 0.72)
            case .neon:
                layer.fillRect(rect, color: ink.opacity(isDark ? 0.09 : 0.05))
                var hatch = Path()
                hatch.addDiagonalHatch(in: rect, step: 3.8)
                layer.stroke(hatch, with: .color(ink.opacity(0.58)), lineWidth: 0.7)
            case .hydrogen:
                layer.fillRect(rect, color: ink.opacity(isDark ? 0.06 : 0.035))
                var pebbles = Path(), grains = Path()
                for r in 0...(Int(rect.height / 5.4) + 1) {
                    for c in 0...(Int(rect.width / 5.4) + 1) {
                        let h = stippleHash(c, r, 37)
                        let cx = rect.minX + (CGFloat(c) + 0.4) * 5.4 + (CGFloat(h & 0x1F) / 31.0 - 0.5) * 3.0
                        let cy = rect.minY + (CGFloat(r) + 0.4) * 5.4 + (CGFloat((h >> 5) & 0x1F) / 31.0 - 0.5) * 3.0
                        if (h >> 10) & 3 == 0 {
                            let pw = 1.8 + CGFloat((h >> 12) & 3) * 0.35, ph = 1.4 + CGFloat((h >> 14) & 3) * 0.25
                            pebbles.addEllipse(in: CGRect(x: cx - pw * 0.5, y: cy - ph * 0.5, width: pw, height: ph))
                        } else { grains.addRect(CGRect(x: cx, y: cy, width: 1, height: 1)) }
                    }
                }
                layer.stroke(pebbles, with: .color(ink.opacity(0.68)), lineWidth: 0.75)
                layer.fill(grains, with: .color(ink.opacity(0.55)))
            case .claude:
                layer.fillRect(rect, color: ink.opacity(isDark ? 0.09 : 0.05))
                var lam = Path(), y = rect.minY + 1.8, row = 0
                while y < rect.maxY {
                    lam.addSegment(CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y))
                    y += (row % 3 == 0) ? 2.1 : 3.2
                    row += 1
                }
                layer.stroke(lam, with: .color(ink.opacity(0.60)), lineWidth: 0.7)
            case .flash:
                layer.fillRect(rect, color: ink.opacity(isDark ? 0.07 : 0.04))
                var dashes = Path(), y = rect.minY + 2.2, row = 0
                while y < rect.maxY {
                    var x = rect.minX + (row % 2 == 0 ? 1.5 : 5.0)
                    while x < rect.maxX - 1 {
                        dashes.addSegment(CGPoint(x: x, y: y), CGPoint(x: min(rect.maxX - 1, x + 4.5), y: y))
                        x += 7.5
                    }
                    y += 3.2
                    row += 1
                }
                layer.stroke(dashes, with: .color(ink.opacity(0.58)), lineWidth: 0.72)
            case .other:
                var grains = Path(), y = rect.minY + 2.5, r = 0
                while y < rect.maxY {
                    var x = rect.minX + (r % 2 == 0 ? 2.5 : 5.0)
                    while x < rect.maxX {
                        grains.addRect(CGRect(x: x, y: y, width: 1, height: 1))
                        x += 5.0
                    }
                    y += 3.8
                    r += 1
                }
                layer.fill(grains, with: .color(ink.opacity(0.45)))
            }
        }
    }

    private func leaderLinesCanvas(models: [ModelUsage], slices: [BoreholeSlice], bracketTargetId: String?) -> some View {
        let sliceById = Dictionary(slices.map { ($0.id, $0) }, uniquingKeysWith: { _, l in l })
        return Canvas { context, size in
            let innerH = size.height - 1, anyF = (focusedModelId != nil)
            for (idx, m) in models.enumerated() {
                guard let s = sliceById[m.id] else { continue }
                let sy = 0.5 + CGFloat(s.midY) * innerH, ry = (CGFloat(idx) + 0.5) * rowHeight, isF = (focusedModelId == m.id), isB = (m.id == bracketTargetId)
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

    private func modelCalloutRow(_ m: ModelUsage, index: Int, totalCost: Double, isBracketed: Bool) -> some View {
        let frac = totalCost > 0 ? max(0, min(1, m.cost / totalCost)) : 0, isF = (focusedModelId == m.id), anyF = (focusedModelId != nil)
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
            focusState.setRowHover(m.id, inside: inside)
            let next = focusState.effectiveFocusedId
            if focusedModelId != next {
                focusedModelId = next
                if next != nil { CraftEngine.shared.perform(.costStrataShift, enabled: hapticsEnabled) }
            }
        }
    }
}

// MARK: - Plate 01.3 — Top Workspaces & Read-Only Git Outcomes (ImageRenderer-safe, ZERO SwiftUI Buttons)

struct TopWorkspacesSection: View {
    let workspaces: [WorkspaceUsage]
    let totalCost: Double
    var gitOutcomes: [String: WorkspaceGitOutcome] = [:]
    var selectedWorkspaceName: String? = nil
    var isClassic: Bool = false
    var onSelectWorkspace: ((WorkspaceUsage) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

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
