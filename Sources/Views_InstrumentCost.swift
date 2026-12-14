import SwiftUI
import AppKit

// Cost Tab Instrument & Shared Cost/Tokens Specimen Primitives:
// - InstrumentUsageShell, CostInstrumentView, drawCGDepthRuler, BoreholeModelSection, TopWorkspacesSection, CostDrillDownDrawerView
// (TopographicSignalPlot lives in Views_SignalPlot.swift)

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
            labelColor: cgColorWithAlphaScale(acc2CG, isDark ? 0.82 : 0.76),
            minorColor: cgColorWithAlphaScale(acc2CG, isDark ? 0.30 : 0.26),
            majorColor: cgColorWithAlphaScale(acc2CG, isDark ? 0.58 : 0.50)
        )

        let usesMono = theme.preset.usesMonochromeStrata
        let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)
        let seams = CGMutablePath()
        for s in strata {
            let y0 = 0.5 + CGFloat(s.y0) * innerH
            let y1 = 0.5 + CGFloat(s.y1) * innerH
            let rect = CGRect(x: coreX + 0.5, y: y0, width: Self.coreWidth - 1, height: max(1, y1 - y0))
            let inkCG: CGColor = usesMono
                ? cgColorWithAlphaScale(inkPrimaryCG, 0.80)
                : cgColorWithAlphaScale(resolveCGColor(theme.modelColor(s.cls), isDark: isDark), isDark ? 0.92 : 0.88)
            drawCGLithology(in: ctx, rect: rect, modelClass: s.cls, ink: inkCG, isDark: isDark)
            if s.y1 < 0.999 {
                seams.move(to: CGPoint(x: coreX, y: y1))
                seams.addLine(to: CGPoint(x: coreX + Self.coreWidth, y: y1))
            }
        }
        if !seams.isEmpty {
            ctx.setStrokeColor(cgColorWithAlphaScale(inkPrimaryCG, 0.45))
            ctx.setLineWidth(0.75)
            ctx.addPath(seams)
            ctx.strokePath()
        }
        ctx.setStrokeColor(cgColorWithAlphaScale(resolveCGColor(theme.hairlineStrong, isDark: isDark), 0.95))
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
            ctx.setFillColor(cgColorWithAlphaScale(ink, isDark ? 0.14 : 0.08))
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
                ctx.setFillColor(cgColorWithAlphaScale(ink, 0.68))
                ctx.fill(dots)
            }
        case .argon:
            ctx.setFillColor(cgColorWithAlphaScale(ink, isDark ? 0.08 : 0.045))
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
            ctx.setStrokeColor(cgColorWithAlphaScale(ink, 0.62))
            ctx.setLineWidth(0.72)
            ctx.strokePath()
        case .neon:
            ctx.setFillColor(cgColorWithAlphaScale(ink, isDark ? 0.09 : 0.05))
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
            ctx.setStrokeColor(cgColorWithAlphaScale(ink, 0.58))
            ctx.setLineWidth(0.7)
            ctx.strokePath()
        case .hydrogen:
            ctx.setFillColor(cgColorWithAlphaScale(ink, isDark ? 0.06 : 0.035))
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
                ctx.setStrokeColor(cgColorWithAlphaScale(ink, 0.68))
                ctx.setLineWidth(0.75)
                ctx.addPath(pebbles)
                ctx.strokePath()
            }
            if !grains.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(ink, 0.55))
                ctx.fill(grains)
            }
        case .claude:
            ctx.setFillColor(cgColorWithAlphaScale(ink, isDark ? 0.09 : 0.05))
            ctx.fill(rect)
            ctx.beginPath()
            var y = rect.minY + 1.8, row = 0
            while y < rect.maxY {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += (row % 3 == 0) ? 2.1 : 3.2
                row += 1
            }
            ctx.setStrokeColor(cgColorWithAlphaScale(ink, 0.60))
            ctx.setLineWidth(0.7)
            ctx.strokePath()
        case .flash:
            ctx.setFillColor(cgColorWithAlphaScale(ink, isDark ? 0.07 : 0.04))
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
            ctx.setStrokeColor(cgColorWithAlphaScale(ink, 0.58))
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
                ctx.setFillColor(cgColorWithAlphaScale(ink, 0.45))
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

@MainActor
private func applyBoreholeFocus(
    _ next: String?,
    usesObservable: Bool,
    focusObservable: ModelFocusObservable,
    legacyFocusedModelId: Binding<String?>,
    hapticsEnabled: Bool,
    isStaticRender: Bool
) {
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
            applyBoreholeFocus(next, usesObservable: usesObservable, focusObservable: focusObservable, legacyFocusedModelId: legacyFocusedModelId, hapticsEnabled: hapticsEnabled, isStaticRender: isStaticRender)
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
            applyBoreholeFocus(next, usesObservable: usesObservable, focusObservable: focusObservable, legacyFocusedModelId: legacyFocusedModelId, hapticsEnabled: hapticsEnabled, isStaticRender: isStaticRender)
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
