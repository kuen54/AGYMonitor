import SwiftUI
import AppKit

// Tokens Tab Instrument Visualizations: TokensInstrumentView + FoldedTokenFlowChart (Plate 02.1)

struct TokensInstrumentView: View, Equatable {
    let usage: PeriodUsage
    let bundle: CurrentMonthBundle?
    var dailyOverride: [DailyUsage]? = nil
    var selectedScope: Binding<UsagePeriodScope>?
    let year: Int
    let month: Int
    @Binding var focusedModelId: String?
    var drillDownPhase: CostDrillDownPhase = .collapsed
    var showSourceBadge: Bool = false
    var usageFilter: UsageSourceFilter = .all
    var effectiveUsageSources: Set<AgentSource> = [.antigravity]
    var deviceScopeRevision: UInt64 = 0
    var dailyModelSources: [String: [String: Set<AgentSource>]] = [:]
    var sourceBreakdown: UsageSourceBreakdown? = nil
    var onToggleDay: ((Int, DailyUsage?) -> Void)? = nil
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
        drillDownPhase: CostDrillDownPhase = .collapsed,
        showSourceBadge: Bool = false,
        usageFilter: UsageSourceFilter = .all,
        effectiveUsageSources: Set<AgentSource> = [.antigravity],
        deviceScopeRevision: UInt64 = 0,
        dailyModelSources: [String: [String: Set<AgentSource>]] = [:],
        sourceBreakdown: UsageSourceBreakdown? = nil,
        onToggleDay: ((Int, DailyUsage?) -> Void)? = nil,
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
        self.drillDownPhase = drillDownPhase
        self.showSourceBadge = showSourceBadge
        self.usageFilter = usageFilter
        self.effectiveUsageSources = effectiveUsageSources
        self.deviceScopeRevision = deviceScopeRevision
        self.dailyModelSources = dailyModelSources
        self.sourceBreakdown = sourceBreakdown
        self.onToggleDay = onToggleDay
        self.onCollapseDrillDown = onCollapseDrillDown
        self.onOpenReplay = onOpenReplay
        self.focusObservable = focusObservable
        self.todayKey = AppDate.dayKey(Date())
    }

    static func == (lhs: TokensInstrumentView, rhs: TokensInstrumentView) -> Bool {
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
            && lhs.drillDownPhase == rhs.drillDownPhase
            && lhs.showSourceBadge == rhs.showSourceBadge
            && lhs.usageFilter == rhs.usageFilter
            && lhs.effectiveUsageSources == rhs.effectiveUsageSources
            && lhs.deviceScopeRevision == rhs.deviceScopeRevision
            && lhs.dailyModelSources == rhs.dailyModelSources
            && lhs.sourceBreakdown == rhs.sourceBreakdown
            && (lhs.onToggleDay != nil) == (rhs.onToggleDay != nil)
            && (lhs.onCollapseDrillDown != nil) == (rhs.onCollapseDrillDown != nil)
            && (lhs.onOpenReplay != nil) == (rhs.onOpenReplay != nil)
    }

    var body: some View {
        let modelSources = sourceBreakdown?.modelSourcesById ?? [:]
        let effectiveDailySources = dailyModelSources.isEmpty ? (sourceBreakdown?.dailyModelSources ?? [:]) : dailyModelSources
        let chartScopeKey = "\(usageFilter.rawValue)-m\(AGYTheme.sourceMask(effectiveUsageSources))-d\(deviceScopeRevision)"
        InstrumentUsageShell(
            metric: .tokens,
            usage: usage,
            bundle: bundle,
            dailyOverride: dailyOverride,
            selectedScope: selectedScope,
            year: year,
            month: month,
            effectiveUsageSources: effectiveUsageSources,
            sourceBreakdown: sourceBreakdown
        ) { daily, activeScope in
            HairlineRule(showCrosshairs: true)
            FoldedTokenFlowChart(
                usage: usage,
                scopeKey: "\(year)-\(month)-\(activeScope.rawValue)-\(chartScopeKey)",
                focusedModelId: $focusedModelId,
                modelSourcesById: modelSources,
                showSourceAttribution: showSourceBadge,
                focusObservable: focusObservable
            )
            .equatable()
            if let daily, !daily.isEmpty {
                HairlineRule(showCrosshairs: true)
                TopographicSignalPlot(
                    kind: .tokenSpectrogram,
                    data: daily,
                    year: year,
                    month: month,
                    focusedModelId: focusObservable == nil ? focusedModelId : nil,
                    selectedDay: drillDownPhase.activeDay,
                    sourceScopeKey: chartScopeKey,
                    modelSourcesById: modelSources,
                    dailyModelSources: effectiveDailySources,
                    onSelectDay: onToggleDay,
                    focusObservable: focusObservable
                )
                .equatable()
                if drillDownPhase.activeDay != nil {
                    CostDrillDownDrawerView(
                        phase: drillDownPhase,
                        metric: .tokens,
                        showSourceBadge: showSourceBadge,
                        onCollapse: onCollapseDrillDown,
                        onOpenReplay: onOpenReplay
                    )
                }
            }
        }
    }
}

// MARK: - Plate 02.1 — Folded Token Flow

@MainActor
private final class TokenFlowFocusModel: ObservableObject {
    @Published private(set) var flowFocus: TokenFlowFocus<TokenChannel> = .none

    func setModel(_ id: String?) {
        var next = flowFocus
        next.setModel(id)
        if next != flowFocus { flowFocus = next }
    }

    func setChannel(_ ch: TokenChannel?) {
        var next = flowFocus
        next.setChannel(ch)
        if next != flowFocus { flowFocus = next }
    }

    func reconcile(validModelIds: Set<String>) {
        var next = flowFocus
        next.reconcile(validModelIds: validModelIds)
        if next != flowFocus { flowFocus = next }
    }

    func reconcileChannels(validRightIds: [String]) {
        if let ch = flowFocus.channel, !validRightIds.contains(where: { FoldedTokenFlowChart.channelFromNodeId($0) == ch }) {
            var next = flowFocus
            next.setChannel(nil)
            if next != flowFocus { flowFocus = next }
        }
    }

    func reset() {
        guard flowFocus != .none else { return }
        flowFocus.reset()
    }
}

/// Inert lifetime box owned via `@StateObject` on `FoldedTokenFlowChart`.
/// Never publishes on itself so hovering left models or right channels never
/// re-evaluates `FoldedTokenFlowChart.body` or its static CG ribbon artwork.
@MainActor
private final class TokenFlowFocusBox: ObservableObject {
    let model = TokenFlowFocusModel()
}

struct FoldedTokenFlowChart: View, Equatable {
    let usage: PeriodUsage
    let scopeKey: String
    @Binding var focusedModelId: String?
    var modelSourcesById: [String: Set<AgentSource>] = [:]
    var showSourceAttribution: Bool = false
    var focusObservable: ModelFocusObservable? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @StateObject private var focusBox = TokenFlowFocusBox()

    private let layout: TokenFlowLayout
    private let modelById: [String: ModelUsage]
    private let focusTargets: [ModelFocusTarget]
    private let targetByRowId: [String: ModelFocusTarget]
    private let normalizedModelSources: [String: Set<AgentSource>]
    private let channelTotals: [TokenChannel: Int]
    private let dominantLinkId: String?
    private let dominantModelId: String?
    private let dominantChannel: TokenChannel
    private let leftLabelCenters: [CGFloat]
    private let rightLabelCenters: [CGFloat]
    private let leftLabelCentersDouble: [Double]
    private let rightLabelCentersDouble: [Double]
    private let leftIds: [String]
    private let rightIds: [String]
    private let flowKeyInts: [Int]
    private let flowKeyStrings: [String]
    private let modelsByChannel: [TokenChannel: Set<String>]
    private let channelsByModel: [String: Set<TokenChannel>]

    fileprivate static let flowHeight: CGFloat = 158
    fileprivate static let leftLabelWidth: CGFloat = 88
    fileprivate static let leftLabelWidthAttributed: CGFloat = 98
    fileprivate static let rightLabelWidth: CGFloat = 94
    fileprivate static let leftBarX: CGFloat = 15.0
    fileprivate static let barW: CGFloat = 2.5

    init(
        usage: PeriodUsage,
        scopeKey: String = "",
        focusedModelId: Binding<String?>,
        modelSourcesById: [String: Set<AgentSource>] = [:],
        showSourceAttribution: Bool = false,
        focusObservable: ModelFocusObservable? = nil
    ) {
        self.usage = usage
        self.scopeKey = scopeKey
        self._focusedModelId = focusedModelId
        self.modelSourcesById = modelSourcesById
        self.showSourceAttribution = showSourceAttribution
        self.focusObservable = focusObservable

        var normSources: [String: Set<AgentSource>] = [:]
        normSources.reserveCapacity(modelSourcesById.count)
        for (k, v) in modelSourcesById { normSources[k.lowercased(), default: []].formUnion(v) }
        let displayEntries = InstrumentMath.tokenFlowDisplayEntries(models: usage.models, maxModels: 6)
        let targetMap = Dictionary(displayEntries.map { ($0.id, $0.focusTarget) }, uniquingKeysWith: { _, l in l })
        // Enrich normalizedModelSources with aggregated tail member sources so synthetic `other_strata` rows
        // inherit all contributing sources of their rolled-up tail buckets.
        for entry in displayEntries where entry.focusTarget.isAggregated {
            var unionSet: Set<AgentSource> = []
            for mid in entry.focusTarget.memberIds {
                if let s = normSources[mid] { unionSet.formUnion(s) }
            }
            if !unionSet.isEmpty { normSources[entry.id.lowercased(), default: []].formUnion(unionSet) }
        }
        self.normalizedModelSources = normSources
        self.focusTargets = displayEntries.map(\.focusTarget)
        self.targetByRowId = targetMap

        let built = InstrumentMath.buildTokenFlowLayout(models: usage.models, maxModels: 6, nodeGap: 0.042)
        self.layout = built
        var byId = Dictionary(usage.models.map { ($0.id, $0) }, uniquingKeysWith: { _, l in l })
        for entry in displayEntries { byId[entry.id] = entry.usage }
        self.modelById = byId
        // P1-05: Channel totals come strictly from the conserved `built.rightNodes` population (<= layout.totalTokens).
        var chTotals: [TokenChannel: Int] = [:]
        for node in built.rightNodes {
            if let ch = Self.channelFromNodeId(node.id) { chTotals[ch] = node.value }
        }
        self.channelTotals = chTotals
        let dom = built.links.max(by: { $0.value < $1.value })
        self.dominantLinkId = dom?.id
        self.dominantModelId = dom?.modelId
        self.dominantChannel = dom?.channel ?? (built.rightNodes.contains { Self.channelFromNodeId($0.id) == .cacheRead } ? .cacheRead
                                                : built.rightNodes.max(by: { $0.value < $1.value }).flatMap { Self.channelFromNodeId($0.id) } ?? .cacheRead)
        let leftCenters = Self.resolveLabelCenters(raw: built.leftNodes.map { CGFloat($0.midY) * Self.flowHeight }, minSpacing: 16, height: Self.flowHeight)
        let rightCenters = Self.resolveLabelCenters(raw: built.rightNodes.map { CGFloat($0.midY) * Self.flowHeight }, minSpacing: 18, height: Self.flowHeight)
        self.leftLabelCenters = leftCenters
        self.rightLabelCenters = rightCenters
        self.leftLabelCentersDouble = leftCenters.map(Double.init)
        self.rightLabelCentersDouble = rightCenters.map(Double.init)
        let lIds = built.leftNodes.map(\.id)
        let rIds = built.rightNodes.map(\.id)
        self.leftIds = lIds
        self.rightIds = rIds

        // P1-06: Collision-free cache key encoding every ordered link's exact `(modelId, channel)` endpoint + value.
        let leftMasks = built.leftNodes.map { AGYTheme.sourceMask(normSources[$0.id.lowercased()] ?? []) }
        let sig = InstrumentMath.tokenFlowCacheSignature(
            layout: built,
            styleRevision: AGYTheme.bucketStyleRevision,
            leftSourceMasks: leftMasks,
            dominantLinkId: dom?.id
        )
        self.flowKeyInts = sig.ints
        self.flowKeyStrings = sig.strings

        var byChannel: [TokenChannel: Set<String>] = [:]
        var byModel: [String: Set<TokenChannel>] = [:]
        for link in built.links {
            byChannel[link.channel, default: []].insert(link.modelId)
            byModel[link.modelId, default: []].insert(link.channel)
        }
        self.modelsByChannel = byChannel
        self.channelsByModel = byModel
    }

    static func == (lhs: FoldedTokenFlowChart, rhs: FoldedTokenFlowChart) -> Bool {
        lhs.usage == rhs.usage
            && lhs.scopeKey == rhs.scopeKey
            && lhs.showSourceAttribution == rhs.showSourceAttribution
            && lhs.normalizedModelSources == rhs.normalizedModelSources
            && lhs.focusObservable === rhs.focusObservable
            && (lhs.focusObservable != nil || lhs.focusedModelId == rhs.focusedModelId)
    }

    private func resetFocus() {
        focusBox.model.reset()
        if let obs = focusObservable {
            if obs.focusedModelId != nil { obs.setFocusedModelId(nil) }
        } else if focusedModelId != nil {
            focusedModelId = nil
        }
    }

    var body: some View {
        let usesObservable = (focusObservable != nil)
        let obs = focusObservable ?? .inert

        VStack(alignment: .leading, spacing: 7) {
            PlateHeaderRow(index: "02.1", title: loc("tokenFlowTitle")) {
                TokenFlowHeaderTrailing(
                    layout: layout,
                    modelById: modelById,
                    modelSourcesById: normalizedModelSources,
                    channelTotals: channelTotals,
                    legacyFocusedModelId: usesObservable ? nil : focusedModelId,
                    usesObservable: usesObservable,
                    flowModel: focusBox.model,
                    focusObservable: obs
                )
            }
            .frame(height: 12)

            if layout.leftNodes.isEmpty {
                monoText(loc("noData").uppercased(), 9.5, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 20)
            } else {
                HStack(spacing: 3) {
                    TokenFlowLeftColumn(
                        layout: layout,
                        modelById: modelById,
                        targetByRowId: targetByRowId,
                        modelSourcesById: normalizedModelSources,
                        showSourceAttribution: showSourceAttribution,
                        labelWidth: showSourceAttribution ? Self.leftLabelWidthAttributed : Self.leftLabelWidth,
                        dominantModelId: dominantModelId,
                        leftLabelCenters: leftLabelCenters,
                        leftLabelCentersDouble: leftLabelCentersDouble,
                        leftIds: leftIds,
                        modelsByChannel: modelsByChannel,
                        legacyFocusedModelId: $focusedModelId,
                        usesObservable: usesObservable,
                        flowModel: focusBox.model,
                        focusObservable: obs
                    )
                    GeometryReader { geo in
                        TokenFlowRibbonStage(
                            staticArtwork: TokenFlowStaticRibbonArtwork(
                                layout: layout,
                                modelSourcesById: normalizedModelSources,
                                dominantLinkId: dominantLinkId,
                                flowKeyInts: flowKeyInts,
                                flowKeyStrings: flowKeyStrings,
                                width: geo.size.width,
                                height: Self.flowHeight
                            ),
                            layout: layout,
                            modelSourcesById: normalizedModelSources,
                            leftIds: leftIds,
                            legacyFocusedModelId: usesObservable ? nil : focusedModelId,
                            usesObservable: usesObservable,
                            flowModel: focusBox.model,
                            focusObservable: obs
                        )
                    }
                    .frame(height: Self.flowHeight).allowsHitTesting(false)
                    TokenFlowRightColumn(
                        layout: layout,
                        dominantChannel: dominantChannel,
                        rightLabelCenters: rightLabelCenters,
                        rightLabelCentersDouble: rightLabelCentersDouble,
                        rightIds: rightIds,
                        channelsByModel: channelsByModel,
                        legacyFocusedModelId: $focusedModelId,
                        usesObservable: usesObservable,
                        flowModel: focusBox.model,
                        focusObservable: obs
                    )
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 10)
        .onChange(of: focusedModelId) { nextId in
            guard !usesObservable else { return }
            if let id = nextId {
                if leftIds.contains(id) {
                    if focusBox.model.flowFocus != .model(id) { focusBox.model.setModel(id) }
                } else {
                    resetFocus()
                }
            } else if focusBox.model.flowFocus.modelId != nil {
                focusBox.model.setModel(nil)
            }
        }
        .onChange(of: scopeKey) { _ in resetFocus() }
        .onChange(of: focusTargets) { targets in
            let valid = Set(targets.map(\.rowId))
            focusBox.model.reconcile(validModelIds: valid)
            if let obs = focusObservable {
                let next = InstrumentMath.reconcileFocusedTarget(
                    obs.focusedTarget,
                    validTargets: targets,
                    fallbackRowId: focusBox.model.flowFocus.modelId
                )
                if next != obs.focusedTarget { obs.setFocusedTarget(next) }
            } else if focusedModelId != focusBox.model.flowFocus.modelId {
                focusedModelId = focusBox.model.flowFocus.modelId
            }
        }
        .onChange(of: rightIds) { ids in
            focusBox.model.reconcileChannels(validRightIds: ids)
        }
        .onChange(of: isPanelVisible) { if !$0 { resetFocus() } }
        .onDisappear { resetFocus() }
    }

    // MARK: - Shared Helpers & CoreGraphics Static Ribbon Renderer

    fileprivate enum RibbonTier { case normal, dominant, focused }
    fileprivate struct RibbonPaths { var fills = Path(), outer = Path(), folds = Path(), stipple = Path() }

    private static let ribbonBands = 7
    private static let ribbonStepsPerBand = 4
    private static let ribbonTotalSteps = ribbonBands * ribbonStepsPerBand // 28 segments (<0.14pt chord error)
    private static let ribbonBxNorm: [CGFloat] = (0...ribbonTotalSteps).map { i in
        let t = CGFloat(i) / CGFloat(ribbonTotalSteps), u = 1 - t
        return 1.32 * u * u * t + 1.68 * u * t * t + t * t * t
    }
    private static let ribbonByNorm: [CGFloat] = (0...ribbonTotalSteps).map { i in
        let t = CGFloat(i) / CGFloat(ribbonTotalSteps)
        return 3 * t * t - 2 * t * t * t
    }

    private struct RibbonGeom {
        let sy0, sy1, dy0, dy1: CGFloat
        let drawBottomOuter: Bool
        let foldCount: Int
    }

    private struct RibbonGroup {
        var geoms: [RibbonGeom] = []
        var stipple: [CGRect] = []
    }

    fileprivate static func resolvedModelColor(
        _ id: String,
        modelSourcesById: [String: Set<AgentSource>],
        theme: AGYTheme,
        focused: Bool = false,
        anyFocused: Bool = false
    ) -> Color {
        let sources = modelSourcesById[id.lowercased()] ?? []
        return theme.bucketColor(id: id, sources: sources, focused: focused, anyFocused: anyFocused)
    }

    fileprivate static func channelName(_ ch: TokenChannel, loc: Localizer) -> String {
        switch ch {
        case .cacheRead: return loc("tokCacheReadShort")
        case .input: return loc("tokInputShort")
        case .output: return loc("tokOutputShort")
        case .cacheWrite: return loc("tokCacheWriteShort")
        }
    }

    fileprivate static func channelFromNodeId(_ id: String) -> TokenChannel? {
        guard id.hasPrefix("ch_"), let raw = Int(id.dropFirst(3)) else { return nil }
        return TokenChannel(rawValue: raw)
    }

    private static func resolveLabelCenters(raw: [CGFloat], minSpacing: CGFloat, height: CGFloat) -> [CGFloat] {
        guard !raw.isEmpty else { return [] }
        let pad = minSpacing * 0.5, maxY = height - pad
        var ys = raw.map { min(max(pad, $0), maxY) }
        guard ys.count > 1 else { return ys }
        for i in 1..<ys.count where ys[i] < ys[i - 1] + minSpacing { ys[i] = ys[i - 1] + minSpacing }
        if ys[ys.count - 1] > maxY {
            ys[ys.count - 1] = maxY
            for i in stride(from: ys.count - 2, through: 0, by: -1) where ys[i] > ys[i + 1] - minSpacing { ys[i] = ys[i + 1] - minSpacing }
        }
        return ys.map { min(max(pad, $0), maxY) }
    }

    fileprivate static func barRect(x: CGFloat, y0: Double, y1: Double, height: CGFloat) -> CGRect {
        let top = CGFloat(y0) * height
        return CGRect(x: x, y: top, width: barW, height: max(2, CGFloat(y1) * height - top))
    }

    private struct FlowRGBAStop {
        let r, g, b, a, loc: CGFloat
    }

    @inline(__always)
    private static func flowRGBAStop(_ color: CGColor, alphaScale: CGFloat = 1.0, loc: CGFloat) -> FlowRGBAStop {
        let comps = color.components ?? [0, 0, 0, 1]
        if comps.count >= 4 {
            return FlowRGBAStop(r: comps[0], g: comps[1], b: comps[2], a: comps[3] * alphaScale, loc: loc)
        } else if comps.count == 2 {
            return FlowRGBAStop(r: comps[0], g: comps[0], b: comps[0], a: comps[1] * alphaScale, loc: loc)
        }
        return FlowRGBAStop(r: 0, g: 0, b: 0, a: color.alpha * alphaScale, loc: loc)
    }

    @inline(__always)
    private static func lerpFlowColor2(_ s0: FlowRGBAStop, _ s1: FlowRGBAStop, at t: CGFloat) -> CGColor {
        let f = max(0, min(1, t))
        return CGColor(colorSpace: agySRGBColorSpace, components: [
            s0.r + (s1.r - s0.r) * f,
            s0.g + (s1.g - s0.g) * f,
            s0.b + (s1.b - s0.b) * f,
            s0.a + (s1.a - s0.a) * f,
        ]) ?? CGColor(red: s0.r, green: s0.g, blue: s0.b, alpha: s0.a)
    }

    @inline(__always)
    private static func lerpFlowColor3(_ s0: FlowRGBAStop, _ sMid: FlowRGBAStop, _ s1: FlowRGBAStop, at t: CGFloat) -> CGColor {
        let ct = max(0, min(1, t))
        if ct <= sMid.loc {
            let f = sMid.loc > 1e-6 ? ct / sMid.loc : 0
            return lerpFlowColor2(s0, sMid, at: f)
        }
        let span = 1.0 - sMid.loc
        let f = span > 1e-6 ? (ct - sMid.loc) / span : 1.0
        return lerpFlowColor2(sMid, s1, at: f)
    }

    private struct StyledRibbonSpec {
        let group: RibbonGroup
        let fill0: FlowRGBAStop
        let fillMid: FlowRGBAStop?
        let fill1: FlowRGBAStop
        let fold0: FlowRGBAStop
        let fold1: FlowRGBAStop
        let foldSolid: CGColor?
        let foldW: CGFloat
        let stippleCol: CGColor
        let outer0: FlowRGBAStop
        let outer1: FlowRGBAStop
        let outerW: CGFloat
        let glow0: FlowRGBAStop?
        let glow1: FlowRGBAStop?
        let innerGlowSolid: CGColor?
    }

    private static func makeRibbonSpec(
        group: RibbonGroup,
        src: CGColor,
        dst: CGColor,
        tier: RibbonTier,
        isSpectrum: Bool,
        isDark: Bool
    ) -> StyledRibbonSpec {
        switch tier {
        case .normal:
            let fill0 = flowRGBAStop(src, alphaScale: isSpectrum ? (isDark ? 0.15 : 0.10) : (isDark ? 0.09 : 0.055), loc: 0)
            let fill1 = flowRGBAStop(dst, alphaScale: isSpectrum ? (isDark ? 0.16 : 0.11) : (isDark ? 0.15 : 0.105), loc: 1)
            let foldAlpha: CGFloat = isSpectrum ? (isDark ? 0.34 : 0.28) : (isDark ? 0.28 : 0.22)
            let fold0 = flowRGBAStop(isSpectrum ? src : dst, alphaScale: foldAlpha, loc: 0)
            let fold1 = flowRGBAStop(dst, alphaScale: foldAlpha, loc: 1)
            let foldSolid: CGColor? = isSpectrum ? nil : cgColorWithAlphaScale(dst, foldAlpha)
            let stippleCol = cgColorWithAlphaScale(isSpectrum ? src : dst, isSpectrum ? (isDark ? 0.44 : 0.36) : (isDark ? 0.36 : 0.28))
            let outer0 = flowRGBAStop(src, alphaScale: isSpectrum ? (isDark ? 0.68 : 0.60) : (isDark ? 0.42 : 0.34), loc: 0)
            let outer1 = flowRGBAStop(dst, alphaScale: isSpectrum ? (isDark ? 0.68 : 0.60) : (isDark ? 0.60 : 0.52), loc: 1)
            return StyledRibbonSpec(
                group: group,
                fill0: fill0,
                fillMid: nil,
                fill1: fill1,
                fold0: fold0,
                fold1: fold1,
                foldSolid: foldSolid,
                foldW: 0.55,
                stippleCol: stippleCol,
                outer0: outer0,
                outer1: outer1,
                outerW: isSpectrum ? 0.78 : 0.75,
                glow0: nil,
                glow1: nil,
                innerGlowSolid: nil
            )
        case .dominant, .focused:
            let fill0 = flowRGBAStop(src, alphaScale: isDark ? 0.23 : 0.15, loc: 0)
            let fillMid = flowRGBAStop(src, alphaScale: isDark ? 0.16 : 0.105, loc: 0.52)
            let fill1 = flowRGBAStop(dst, alphaScale: isSpectrum ? (isDark ? 0.22 : 0.15) : (isDark ? 0.18 : 0.12), loc: 1)
            let fold0 = flowRGBAStop(src, alphaScale: isDark ? 0.46 : 0.36, loc: 0)
            let fold1 = flowRGBAStop(dst, alphaScale: isDark ? 0.44 : 0.34, loc: 1)
            let stippleCol = cgColorWithAlphaScale(src, isDark ? 0.58 : 0.48)
            let outer0 = flowRGBAStop(src, alphaScale: isDark ? 0.96 : 0.91, loc: 0)
            let outer1 = flowRGBAStop(dst, alphaScale: isDark ? 0.94 : 0.89, loc: 1)
            let glow0: FlowRGBAStop? = isDark ? flowRGBAStop(src, alphaScale: 0.21, loc: 0) : nil
            let glow1: FlowRGBAStop? = isDark ? flowRGBAStop(dst, alphaScale: 0.19, loc: 1) : nil
            let innerGlow: CGColor? = (isDark && tier == .dominant && !isSpectrum) ? cgColorWithAlphaScale(src, 0.22) : nil
            return StyledRibbonSpec(
                group: group,
                fill0: fill0,
                fillMid: fillMid,
                fill1: fill1,
                fold0: fold0,
                fold1: fold1,
                foldSolid: nil,
                foldW: (tier == .dominant && isSpectrum) ? 0.6 : 0.55,
                stippleCol: stippleCol,
                outer0: outer0,
                outer1: outer1,
                outerW: isSpectrum ? 0.95 : 0.92,
                glow0: glow0,
                glow1: glow1,
                innerGlowSolid: innerGlow
            )
        }
    }

    @inline(__always)
    private static func appendRibbonPolyCurve(
        in ctx: CGContext,
        xs: [CGFloat],
        sy: CGFloat,
        dy: CGFloat,
        k0: Int,
        k1: Int
    ) {
        let by = Self.ribbonByNorm
        let dY = dy - sy
        ctx.move(to: CGPoint(x: xs[k0], y: sy + dY * by[k0]))
        for k in (k0 + 1)...k1 {
            ctx.addLine(to: CGPoint(x: xs[k], y: sy + dY * by[k]))
        }
    }

    /// Renders a batch of ribbons using precomputed normalized cubic-Bezier basis tables:
    /// - Ribbon fills clip to a fast polyline polygon (zero CG Bezier flattening) and paint 8 pixel-snapped (`0.5pt`)
    ///   vertical strips across `[x0, x1]`.
    /// - Ribbon gradient strokes (`folds`, dark glow, `outer`) emit ONLY the local sub-range `k0...k1` per horizontal
    ///   band directly with `ctx.strokePath()` — zero `replacePathWithStrokedPath()`, zero `drawLinearGradient()`,
    ///   and zero redundant off-band curve traversal!
    private static func drawCGRibbonBatch(
        in ctx: CGContext,
        specs: [StyledRibbonSpec],
        xs: [CGFloat],
        size: CGSize,
        x0: CGFloat,
        x1: CGFloat,
        fillBands: Int = 8
    ) {
        guard !specs.isEmpty else { return }
        let spanX = max(0.5, x1 - x0)
        let by = Self.ribbonByNorm
        let totalSteps = Self.ribbonTotalSteps
        let minFillX = floor(x0 * 2.0) * 0.5
        let maxFillX = ceil(x1 * 2.0) * 0.5
        let fillCount = max(1, fillBands)
        let fillStep = (maxFillX - minFillX) / CGFloat(fillCount)

        var anyGradientStroke = false
        for spec in specs {
            guard !spec.group.geoms.isEmpty else { continue }
            var minY = size.height
            var maxY: CGFloat = 0
            ctx.saveGState()
            ctx.beginPath()
            for g in spec.group.geoms {
                let dTop = g.dy0 - g.sy0, dBot = g.dy1 - g.sy1
                let lo = min(g.sy0, g.dy0), hi = max(g.sy1, g.dy1)
                if lo < minY { minY = lo }
                if hi > maxY { maxY = hi }
                ctx.move(to: CGPoint(x: xs[0], y: g.sy0))
                for k in 1...totalSteps {
                    ctx.addLine(to: CGPoint(x: xs[k], y: g.sy0 + dTop * by[k]))
                }
                ctx.addLine(to: CGPoint(x: xs[totalSteps], y: g.dy1))
                for k in stride(from: totalSteps - 1, through: 0, by: -1) {
                    ctx.addLine(to: CGPoint(x: xs[k], y: g.sy1 + dBot * by[k]))
                }
                ctx.closePath()
            }
            let clampMinY = max(0, floor(minY * 2.0) * 0.5)
            let clampMaxY = min(size.height, ceil(maxY * 2.0) * 0.5)
            if clampMaxY > clampMinY {
                ctx.clip()
                var prevX = minFillX
                for b in 1...fillCount {
                    let nextX = (b == fillCount) ? maxFillX : ((minFillX + CGFloat(b) * fillStep) * 2.0).rounded() * 0.5
                    if nextX <= prevX { continue }
                    let t = ((prevX + nextX) * 0.5 - x0) / spanX
                    let col = spec.fillMid.map { lerpFlowColor3(spec.fill0, $0, spec.fill1, at: t) }
                        ?? lerpFlowColor2(spec.fill0, spec.fill1, at: t)
                    ctx.setFillColor(col)
                    ctx.fill(CGRect(x: prevX, y: clampMinY, width: nextX - prevX, height: clampMaxY - clampMinY))
                    prevX = nextX
                }
            }
            ctx.restoreGState()

            if let foldSolid = spec.foldSolid {
                var hasFolds = false
                ctx.beginPath()
                for g in spec.group.geoms where g.foldCount > 0 {
                    hasFolds = true
                    for k in 1...g.foldCount {
                        let f = CGFloat(k) / CGFloat(g.foldCount + 1)
                        Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy0 + (g.sy1 - g.sy0) * f, dy: g.dy0 + (g.dy1 - g.dy0) * f, k0: 0, k1: totalSteps)
                    }
                }
                if hasFolds {
                    ctx.setStrokeColor(foldSolid)
                    ctx.setLineWidth(spec.foldW)
                    ctx.strokePath()
                }
            }
            if !spec.group.stipple.isEmpty {
                ctx.setFillColor(spec.stippleCol)
                ctx.fill(spec.group.stipple)
            }
            anyGradientStroke = true
        }

        guard anyGradientStroke else { return }
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setLineCap(.butt)
        for b in 0..<Self.ribbonBands {
            let k0 = b * Self.ribbonStepsPerBand
            let k1 = k0 + Self.ribbonStepsPerBand
            let t = ((xs[k0] + xs[k1]) * 0.5 - x0) / spanX
            for spec in specs where !spec.group.geoms.isEmpty {
                if spec.foldSolid == nil {
                    var hasFolds = false
                    ctx.beginPath()
                    for g in spec.group.geoms where g.foldCount > 0 {
                        hasFolds = true
                        for k in 1...g.foldCount {
                            let f = CGFloat(k) / CGFloat(g.foldCount + 1)
                            Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy0 + (g.sy1 - g.sy0) * f, dy: g.dy0 + (g.dy1 - g.dy0) * f, k0: k0, k1: k1)
                        }
                    }
                    if hasFolds {
                        ctx.setStrokeColor(lerpFlowColor2(spec.fold0, spec.fold1, at: t))
                        ctx.setLineWidth(spec.foldW)
                        ctx.strokePath()
                    }
                }

                if let g0 = spec.glow0, let g1 = spec.glow1 {
                    ctx.beginPath()
                    for g in spec.group.geoms {
                        Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy0, dy: g.dy0, k0: k0, k1: k1)
                        if g.drawBottomOuter {
                            Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy1, dy: g.dy1, k0: k0, k1: k1)
                        }
                    }
                    ctx.setStrokeColor(lerpFlowColor2(g0, g1, at: t))
                    ctx.setLineWidth(3.5)
                    ctx.strokePath()
                }

                if let innerGlow = spec.innerGlowSolid {
                    ctx.beginPath()
                    for g in spec.group.geoms {
                        Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy0, dy: g.dy0, k0: k0, k1: k1)
                        if g.drawBottomOuter {
                            Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy1, dy: g.dy1, k0: k0, k1: k1)
                        }
                    }
                    ctx.setStrokeColor(innerGlow)
                    ctx.setLineWidth(1.8)
                    ctx.strokePath()
                }

                ctx.beginPath()
                for g in spec.group.geoms {
                    Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy0, dy: g.dy0, k0: k0, k1: k1)
                    if g.drawBottomOuter {
                        Self.appendRibbonPolyCurve(in: ctx, xs: xs, sy: g.sy1, dy: g.dy1, k0: k0, k1: k1)
                    }
                }
                ctx.setStrokeColor(lerpFlowColor2(spec.outer0, spec.outer1, at: t))
                ctx.setLineWidth(spec.outerW)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    fileprivate static func drawBaseCG(
        in ctx: CGContext,
        size: CGSize,
        layout: TokenFlowLayout,
        modelSourcesById: [String: Set<AgentSource>],
        dominantLinkId: String?,
        theme: AGYTheme
    ) {
        let (w, h) = (size.width, size.height)
        let x0 = Self.leftBarX + Self.barW + 1
        let x1 = w - Self.barW - 1
        let spanX = max(1, x1 - x0)
        let midX = (x0 + x1) * 0.5
        let isDark = theme.isDark

        let hairlineCG = resolveCGColor(theme.hairline, isDark: isDark)
        let hairlineStrongCG = resolveCGColor(theme.hairlineStrong, isDark: isDark)
        let inkMutedCG = resolveCGColor(theme.inkMuted, isDark: isDark)
        let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)
        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
        let accent2CG = resolveCGColor(theme.accentSecondary, isDark: isDark)

        // Center vertical dashed meridian
        ctx.saveGState()
        ctx.setStrokeColor(cgColorWithAlphaScale(hairlineCG, 0.70))
        ctx.setLineWidth(0.65)
        ctx.setLineDash(phase: 0, lengths: [2, 3.5])
        ctx.move(to: CGPoint(x: midX, y: 3))
        ctx.addLine(to: CGPoint(x: midX, y: h - 3))
        ctx.strokePath()
        ctx.restoreGState()

        // Center calibration ticks
        let ticks = CGMutablePath()
        ticks.move(to: CGPoint(x: midX - 2.5, y: 2.5))
        ticks.addLine(to: CGPoint(x: midX + 2.5, y: 2.5))
        ticks.move(to: CGPoint(x: midX - 2.5, y: h - 2.5))
        ticks.addLine(to: CGPoint(x: midX + 2.5, y: h - 2.5))
        var ty: CGFloat = 16
        while ty <= h - 14 {
            ticks.move(to: CGPoint(x: midX - 1.5, y: ty))
            ticks.addLine(to: CGPoint(x: midX + 1.5, y: ty))
            ty += 16
        }
        ctx.setStrokeColor(cgColorWithAlphaScale(accent2CG, isDark ? 0.42 : 0.36))
        ctx.setLineWidth(0.65)
        ctx.addPath(ticks)
        ctx.strokePath()

        // Depth ruler along left bar axis
        drawCGDepthRuler(
            in: ctx,
            x: Self.leftBarX,
            height: h,
            tickMajor: 3.2,
            tickMinor: 2.0,
            labelOffset: 4.2,
            fontSize: 6.0,
            labelWeight: .regular,
            labelColor: cgColorWithAlphaScale(inkMutedCG, 0.80),
            minorColor: cgColorWithAlphaScale(hairlineCG, 0.85),
            majorColor: cgColorWithAlphaScale(hairlineStrongCG, 0.90)
        )

        let xs = Self.ribbonBxNorm.map { x0 + spanX * $0 }

        var modelColors: [String: CGColor] = [:]
        modelColors.reserveCapacity(layout.leftNodes.count)
        for n in layout.leftNodes {
            modelColors[n.id] = resolveCGColor(Self.resolvedModelColor(n.id, modelSourcesById: modelSourcesById, theme: theme), isDark: isDark)
        }

        if theme.isMultiColorSpectrum {
            var channelColors: [TokenChannel: CGColor] = [:]
            channelColors.reserveCapacity(TokenChannel.allCases.count)
            for ch in TokenChannel.allCases {
                channelColors[ch] = resolveCGColor(theme.tokenChannelColor(ch), isDark: isDark)
            }

            var normalSpecs: [StyledRibbonSpec] = []
            normalSpecs.reserveCapacity(layout.links.count)
            var dom: FlowLink?
            for link in layout.links {
                if link.id == dominantLinkId {
                    dom = link
                    continue
                }
                let avgT = CGFloat(((link.srcY1 - link.srcY0) + (link.dstY1 - link.dstY0)) * 0.5) * h
                var grp = RibbonGroup()
                Self.appendRibbonGeom(link, size: size, into: &grp, includeStipple: avgT >= 14)
                let srcCG = modelColors[link.modelId]
                    ?? resolveCGColor(Self.resolvedModelColor(link.modelId, modelSourcesById: modelSourcesById, theme: theme), isDark: isDark)
                let dstCG = channelColors[link.channel] ?? resolveCGColor(theme.tokenChannelColor(link.channel), isDark: isDark)
                normalSpecs.append(Self.makeRibbonSpec(group: grp, src: srcCG, dst: dstCG, tier: .normal, isSpectrum: true, isDark: isDark))
            }
            Self.drawCGRibbonBatch(in: ctx, specs: normalSpecs, xs: xs, size: size, x0: x0, x1: x1)

            if let dom {
                var grp = RibbonGroup()
                Self.appendRibbonGeom(dom, size: size, into: &grp, includeStipple: true)
                let srcCG = modelColors[dom.modelId]
                    ?? resolveCGColor(Self.resolvedModelColor(dom.modelId, modelSourcesById: modelSourcesById, theme: theme), isDark: isDark)
                let dstCG = channelColors[dom.channel] ?? resolveCGColor(theme.tokenChannelColor(dom.channel), isDark: isDark)
                let domSpec = Self.makeRibbonSpec(group: grp, src: srcCG, dst: dstCG, tier: .dominant, isSpectrum: true, isDark: isDark)
                Self.drawCGRibbonBatch(in: ctx, specs: [domSpec], xs: xs, size: size, x0: x0, x1: x1)
            }
            for n in layout.leftNodes {
                ctx.setFillColor(modelColors[n.id] ?? resolveCGColor(Self.resolvedModelColor(n.id, modelSourcesById: modelSourcesById, theme: theme), isDark: isDark))
                ctx.fill(Self.barRect(x: Self.leftBarX, y0: n.y0, y1: n.y1, height: h))
            }
            for n in layout.rightNodes {
                let ch = Self.channelFromNodeId(n.id) ?? .cacheRead
                ctx.setFillColor(channelColors[ch] ?? resolveCGColor(theme.tokenChannelColor(ch), isDark: isDark))
                ctx.fill(Self.barRect(x: w - Self.barW, y0: n.y0, y1: n.y1, height: h))
            }
            return
        }

        var mono = RibbonGroup(), externalSpecs: [StyledRibbonSpec] = [], accent = RibbonGroup(), dom: FlowLink?
        mono.geoms.reserveCapacity(layout.links.count)
        for link in layout.links {
            if link.id == dominantLinkId {
                dom = link
                Self.appendRibbonGeom(link, size: size, into: &accent, includeStipple: true)
            } else if ExternalModelBucket(rawValue: link.modelId.lowercased()) != nil {
                let avgT = CGFloat(((link.srcY1 - link.srcY0) + (link.dstY1 - link.dstY0)) * 0.5) * h
                var grp = RibbonGroup()
                Self.appendRibbonGeom(link, size: size, into: &grp, includeStipple: avgT >= 14)
                let srcCG = modelColors[link.modelId] ?? inkPrimaryCG
                externalSpecs.append(Self.makeRibbonSpec(group: grp, src: srcCG, dst: accent2CG, tier: .normal, isSpectrum: true, isDark: isDark))
            } else {
                let avgT = CGFloat(((link.srcY1 - link.srcY0) + (link.dstY1 - link.dstY0)) * 0.5) * h
                Self.appendRibbonGeom(link, size: size, into: &mono, includeStipple: avgT >= 14)
            }
        }
        Self.drawCGRibbonBatch(
            in: ctx,
            specs: [Self.makeRibbonSpec(group: mono, src: inkPrimaryCG, dst: accent2CG, tier: .normal, isSpectrum: false, isDark: isDark)] + externalSpecs,
            xs: xs,
            size: size,
            x0: x0,
            x1: x1
        )
        let domSrcCG: CGColor = {
            guard let dom else { return accentCG }
            if ExternalModelBucket(rawValue: dom.modelId.lowercased()) != nil {
                return modelColors[dom.modelId] ?? accentCG
            }
            return accentCG
        }()
        Self.drawCGRibbonBatch(
            in: ctx,
            specs: [Self.makeRibbonSpec(group: accent, src: domSrcCG, dst: accent2CG, tier: .dominant, isSpectrum: false, isDark: isDark)],
            xs: xs,
            size: size,
            x0: x0,
            x1: x1
        )

        for n in layout.leftNodes {
            let isExternal = ExternalModelBucket(rawValue: n.id.lowercased()) != nil
            let col = isExternal ? (modelColors[n.id] ?? inkPrimaryCG) : cgColorWithAlphaScale(inkPrimaryCG, isDark ? 0.68 : 0.64)
            ctx.setFillColor(col)
            ctx.fill(Self.barRect(x: Self.leftBarX, y0: n.y0, y1: n.y1, height: h))
        }
        let rightRects = layout.rightNodes.map { Self.barRect(x: w - Self.barW, y0: $0.y0, y1: $0.y1, height: h) }
        if !rightRects.isEmpty {
            ctx.setFillColor(cgColorWithAlphaScale(accent2CG, isDark ? 0.74 : 0.68))
            ctx.fill(rightRects)
        }
        if let dom {
            ctx.setFillColor(domSrcCG)
            ctx.fill(Self.barRect(x: Self.leftBarX, y0: dom.srcY0, y1: dom.srcY1, height: h))
            ctx.setFillColor(accent2CG)
            ctx.fill(Self.barRect(x: w - Self.barW, y0: dom.dstY0, y1: dom.dstY1, height: h))
        }
    }

    private static func appendRibbonGeom(_ link: FlowLink, size: CGSize, into out: inout RibbonGroup, includeStipple: Bool) {
        let x0 = leftBarX + barW + 1.0, x1 = size.width - barW - 1.0, spanX = max(1, x1 - x0)
        let c1 = x0 + spanX * 0.44, c2 = x0 + spanX * 0.56
        let sy0 = CGFloat(link.srcY0) * size.height, sy1 = max(sy0 + 0.9, CGFloat(link.srcY1) * size.height)
        let dy0 = CGFloat(link.dstY0) * size.height, dy1 = max(dy0 + 0.9, CGFloat(link.dstY1) * size.height)
        let avgT = ((sy1 - sy0) + (dy1 - dy0)) * 0.5
        let foldCount = avgT >= 28 ? 5 : (avgT >= 16 ? 4 : (avgT >= 9 ? 3 : (avgT >= 5 ? 2 : (avgT >= 3 ? 1 : 0))))
        out.geoms.append(RibbonGeom(sy0: sy0, sy1: sy1, dy0: dy0, dy1: dy1, drawBottomOuter: avgT >= 2.2, foldCount: foldCount))

        if includeStipple && avgT >= 3.5 {
            let steps = max(18, Int(spanX / 3.4)), bandMax = min(11.0, avgT * 0.45)
            let depthRows = max(2, min(4, Int((bandMax / 2.6).rounded(.up)))), salt = link.channel.rawValue &* 31 &+ link.value
            for i in 1..<steps {
                let t = CGFloat(i) / CGFloat(steps), u = 1 - t
                let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
                let bx = w0 * x0 + w1 * c1 + w2 * c2 + w3 * x1
                let yTop = (w0 + w1) * sy0 + (w2 + w3) * dy0, yBot = (w0 + w1) * sy1 + (w2 + w3) * dy1
                let maxD = min(bandMax, max(1.0, yBot - yTop) - 1.2)
                guard maxD >= 1.2 else { continue }
                for r in 0..<depthRows {
                    let hv = stippleHash(i, r, salt), px = bx + (CGFloat(hv & 0xFF) / 255.0 - 0.5) * 2.2
                    let py = yTop + (CGFloat(r) + 0.55) * (maxD / CGFloat(depthRows)) + (CGFloat((hv >> 8) & 0xFF) / 255.0 - 0.5) * 1.4
                    guard px > x0 + 1.5, px < x1 - 1.5, py > yTop + 0.5, py < yBot - 0.8,
                          Double((hv >> 16) & 0x3FF) / 1023.0 < exp(-Double(py - yTop) / 5.2) * 0.72 else { continue }
                    let sz: CGFloat = ((hv >> 26) & 1 == 0) ? 0.95 : 1.2
                    out.stipple.append(CGRect(x: px, y: py, width: sz, height: sz))
                }
            }
        }
    }

    fileprivate static func drawStyledRibbon(
        in ctx: GraphicsContext, paths: RibbonPaths, x0: CGFloat, x1: CGFloat,
        src: Color, dst: Color, tier: RibbonTier, isSpectrum: Bool, theme: AGYTheme, stippleDst: Bool = false
    ) {
        guard !paths.fills.isEmpty else { return }
        let d = theme.isDark, p0 = CGPoint(x: x0, y: 0), p1 = CGPoint(x: x1, y: 0)
        let fillStops: [Gradient.Stop]
        let foldCols: [Color]
        let outerStops: [Gradient.Stop]
        let stippleCol: Color
        let outerW: CGFloat
        switch tier {
        case .normal:
            fillStops = [.init(color: src.opacity(isSpectrum ? (d ? 0.15 : 0.10) : (d ? 0.09 : 0.055)), location: 0),
                         .init(color: dst.opacity(isSpectrum ? (d ? 0.16 : 0.11) : (d ? 0.15 : 0.105)), location: 1)]
            foldCols = isSpectrum ? [src.opacity(d ? 0.34 : 0.28), dst.opacity(d ? 0.34 : 0.28)] : [dst.opacity(d ? 0.28 : 0.22), dst.opacity(d ? 0.28 : 0.22)]
            stippleCol = (isSpectrum ? src : dst).opacity(isSpectrum ? (d ? 0.44 : 0.36) : (d ? 0.36 : 0.28))
            outerStops = [.init(color: src.opacity(isSpectrum ? (d ? 0.68 : 0.60) : (d ? 0.42 : 0.34)), location: 0),
                          .init(color: dst.opacity(isSpectrum ? (d ? 0.68 : 0.60) : (d ? 0.60 : 0.52)), location: 1)]
            outerW = isSpectrum ? 0.78 : 0.75
        case .dominant:
            fillStops = [.init(color: src.opacity(d ? 0.23 : 0.15), location: 0), .init(color: src.opacity(d ? 0.16 : 0.105), location: 0.52),
                         .init(color: dst.opacity(isSpectrum ? (d ? 0.22 : 0.15) : (d ? 0.18 : 0.12)), location: 1)]
            foldCols = [src.opacity(d ? 0.46 : 0.36), dst.opacity(d ? 0.44 : 0.34)]
            stippleCol = src.opacity(d ? 0.58 : 0.48)
            outerStops = [.init(color: src.opacity(d ? 0.96 : 0.91), location: 0), .init(color: dst.opacity(d ? 0.94 : 0.89), location: 1)]
            outerW = isSpectrum ? 0.95 : 0.92
        case .focused:
            fillStops = [.init(color: src.opacity(d ? 0.24 : 0.15), location: 0), .init(color: dst.opacity(d ? 0.24 : 0.15), location: 1)]
            foldCols = [src.opacity(d ? 0.46 : 0.36), dst.opacity(d ? 0.46 : 0.36)]
            stippleCol = (stippleDst ? dst : src).opacity(d ? 0.58 : 0.48)
            outerStops = [.init(color: src, location: 0), .init(color: dst, location: 1)]
            outerW = 1.05
        }
        ctx.fill(paths.fills, with: .linearGradient(Gradient(stops: fillStops), startPoint: p0, endPoint: p1))
        ctx.stroke(paths.folds, with: .linearGradient(Gradient(colors: foldCols), startPoint: p0, endPoint: p1), lineWidth: (tier == .dominant && isSpectrum) ? 0.6 : 0.55)
        ctx.fillIfNonEmpty(paths.stipple, color: stippleCol)
        if d && tier != .normal {
            ctx.stroke(paths.outer, with: .linearGradient(Gradient(colors: [src.opacity(0.21), dst.opacity(0.19)]), startPoint: p0, endPoint: p1), lineWidth: tier == .focused ? 3.8 : 3.5)
            if tier == .dominant && !isSpectrum { ctx.stroke(paths.outer, with: .color(src.opacity(0.22)), lineWidth: 1.8) }
        }
        ctx.stroke(paths.outer, with: .linearGradient(Gradient(stops: outerStops), startPoint: p0, endPoint: p1), lineWidth: outerW)
    }

    fileprivate static func appendLink(_ link: FlowLink, size: CGSize, into out: inout RibbonPaths, includeStipple: Bool) {
        let x0 = leftBarX + barW + 1.0, x1 = size.width - barW - 1.0, spanX = max(1, x1 - x0)
        let c1 = x0 + spanX * 0.44, c2 = x0 + spanX * 0.56
        let sy0 = CGFloat(link.srcY0) * size.height, sy1 = max(sy0 + 0.9, CGFloat(link.srcY1) * size.height)
        let dy0 = CGFloat(link.dstY0) * size.height, dy1 = max(dy0 + 0.9, CGFloat(link.dstY1) * size.height)
        out.fills.move(to: CGPoint(x: x0, y: sy0))
        out.fills.addCurve(to: CGPoint(x: x1, y: dy0), control1: CGPoint(x: c1, y: sy0), control2: CGPoint(x: c2, y: dy0))
        out.fills.addLine(to: CGPoint(x: x1, y: dy1))
        out.fills.addCurve(to: CGPoint(x: x0, y: sy1), control1: CGPoint(x: c2, y: dy1), control2: CGPoint(x: c1, y: sy1))
        out.fills.closeSubpath()

        out.outer.move(to: CGPoint(x: x0, y: sy0))
        out.outer.addCurve(to: CGPoint(x: x1, y: dy0), control1: CGPoint(x: c1, y: sy0), control2: CGPoint(x: c2, y: dy0))
        let avgT = ((sy1 - sy0) + (dy1 - dy0)) * 0.5
        if avgT >= 2.2 {
            out.outer.move(to: CGPoint(x: x0, y: sy1))
            out.outer.addCurve(to: CGPoint(x: x1, y: dy1), control1: CGPoint(x: c1, y: sy1), control2: CGPoint(x: c2, y: dy1))
        }
        let foldCount = avgT >= 28 ? 5 : (avgT >= 16 ? 4 : (avgT >= 9 ? 3 : (avgT >= 5 ? 2 : (avgT >= 3 ? 1 : 0))))
        if foldCount > 0 {
            for k in 1...foldCount {
                let f = CGFloat(k) / CGFloat(foldCount + 1), sy = sy0 + (sy1 - sy0) * f, dy = dy0 + (dy1 - dy0) * f
                out.folds.move(to: CGPoint(x: x0, y: sy))
                out.folds.addCurve(to: CGPoint(x: x1, y: dy), control1: CGPoint(x: c1, y: sy), control2: CGPoint(x: c2, y: dy))
            }
        }
        if includeStipple && avgT >= 3.5 {
            let steps = max(18, Int(spanX / 3.4)), bandMax = min(11.0, avgT * 0.45)
            let depthRows = max(2, min(4, Int((bandMax / 2.6).rounded(.up)))), salt = link.channel.rawValue &* 31 &+ link.value
            for i in 1..<steps {
                let t = CGFloat(i) / CGFloat(steps), u = 1 - t
                let w0 = u * u * u, w1 = 3 * u * u * t, w2 = 3 * u * t * t, w3 = t * t * t
                let bx = w0 * x0 + w1 * c1 + w2 * c2 + w3 * x1
                let yTop = (w0 + w1) * sy0 + (w2 + w3) * dy0, yBot = (w0 + w1) * sy1 + (w2 + w3) * dy1
                let maxD = min(bandMax, max(1.0, yBot - yTop) - 1.2)
                guard maxD >= 1.2 else { continue }
                for r in 0..<depthRows {
                    let hv = stippleHash(i, r, salt), px = bx + (CGFloat(hv & 0xFF) / 255.0 - 0.5) * 2.2
                    let py = yTop + (CGFloat(r) + 0.55) * (maxD / CGFloat(depthRows)) + (CGFloat((hv >> 8) & 0xFF) / 255.0 - 0.5) * 1.4
                    guard px > x0 + 1.5, px < x1 - 1.5, py > yTop + 0.5, py < yBot - 0.8,
                          Double((hv >> 16) & 0x3FF) / 1023.0 < exp(-Double(py - yTop) / 5.2) * 0.72 else { continue }
                    let sz: CGFloat = ((hv >> 26) & 1 == 0) ? 0.95 : 1.2
                    out.stipple.addRect(CGRect(x: px, y: py, width: sz, height: sz))
                }
            }
        }
    }
}

private struct TokenFlowStaticRibbonArtwork: View, Equatable {
    let layout: TokenFlowLayout
    let modelSourcesById: [String: Set<AgentSource>]
    let dominantLinkId: String?
    let flowKeyInts: [Int]
    let flowKeyStrings: [String]
    let width: CGFloat
    let height: CGFloat

    @Environment(\.agyTheme) private var theme

    static func == (lhs: TokenFlowStaticRibbonArtwork, rhs: TokenFlowStaticRibbonArtwork) -> Bool {
        lhs.layout == rhs.layout
            && lhs.modelSourcesById == rhs.modelSourcesById
            && lhs.flowKeyInts == rhs.flowKeyInts
            && lhs.flowKeyStrings == rhs.flowKeyStrings
            && lhs.dominantLinkId == rhs.dominantLinkId
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }

    var body: some View {
        let flowKey = TelemetryArtKey("tokenFlow", ints: flowKeyInts, strings: flowKeyStrings, theme: theme.cacheKey)
        let currentTheme = theme
        CachedCGTelemetryArtwork(key: flowKey, width: width, height: height) { ctx, size in
            FoldedTokenFlowChart.drawBaseCG(
                in: ctx,
                size: size,
                layout: layout,
                modelSourcesById: modelSourcesById,
                dominantLinkId: dominantLinkId,
                theme: currentTheme
            )
        }
    }
}

private struct TokenFlowHeaderTrailing: View {
    let layout: TokenFlowLayout
    let modelById: [String: ModelUsage]
    let modelSourcesById: [String: Set<AgentSource>]
    let channelTotals: [TokenChannel: Int]
    let legacyFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var flowModel: TokenFlowFocusModel
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hoveredChannel: TokenChannel? = isStaticRender ? nil : flowModel.flowFocus.channel
        let externalModelId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId
        let activeFocusedModelId: String? = isStaticRender
            ? externalModelId
            : (flowModel.flowFocus.modelId ?? (hoveredChannel == nil ? externalModelId : nil))

        Group {
            if let ch = hoveredChannel {
                let v = channelTotals[ch] ?? 0, pct = layout.totalTokens > 0 ? Int((Double(v) / Double(layout.totalTokens) * 100.0).rounded()) : 0
                monoText("→ \(FoldedTokenFlowChart.channelName(ch, loc: loc)) · \(formatTokensShort(v).uppercased()) (\(pct)%)", 8, weight: .semibold, color: theme.accentSecondary, tabular: true)
            } else if let fid = activeFocusedModelId, let m = modelById[fid] {
                let hit = UsageTelemetryLogic.cacheHitPercent(input: m.inputTokens, cacheRead: m.cacheRead).map { "HIT \(Int($0.rounded()))%" } ?? formatTokensShort(m.totalTokens).uppercased()
                let focusCol = FoldedTokenFlowChart.resolvedModelColor(m.id, modelSourcesById: modelSourcesById, theme: theme, focused: true, anyFocused: true)
                monoText("\(m.shortCode) · \(formatTokensShort(m.totalTokens).uppercased()) · \(hit)", 8, weight: .semibold, color: focusCol, tabular: true)
            } else {
                HStack(spacing: 3) {
                    monoText(String(format: "%02d MOD", layout.leftNodes.count), 8, color: theme.inkMuted, tabular: true)
                    monoText("→", 8, color: theme.inkMuted)
                    monoText(String(format: "%02d CH", layout.rightNodes.count), 8, color: theme.accentSecondary.opacity(theme.isDark ? 0.90 : 0.85), tabular: true)
                }
            }
        }
        .frame(height: 12)
    }
}

private struct TokenFlowRibbonStage: View {
    let staticArtwork: TokenFlowStaticRibbonArtwork
    let layout: TokenFlowLayout
    let modelSourcesById: [String: Set<AgentSource>]
    let leftIds: [String]
    let legacyFocusedModelId: String?
    let usesObservable: Bool
    @ObservedObject var flowModel: TokenFlowFocusModel
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let hoveredChannel: TokenChannel? = isStaticRender ? nil : flowModel.flowFocus.channel
        let externalModelId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId
        let currentModelId: String? = isStaticRender
            ? externalModelId
            : (flowModel.flowFocus.modelId ?? (hoveredChannel == nil ? externalModelId : nil))
        let anyFocus = (currentModelId != nil || hoveredChannel != nil)

        ZStack {
            staticArtwork
                .equatable()
                .opacity(anyFocus ? 0.22 : 1.0)

            if anyFocus {
                Canvas { context, size in
                    let (w, h) = (size.width, size.height)
                    var rp = FoldedTokenFlowChart.RibbonPaths(), activeLeft = Set<String>(), activeRight = Set<TokenChannel>()
                    for link in layout.links {
                        let hit = hoveredChannel.map { link.channel == $0 } ?? (currentModelId.map { link.modelId == $0 } ?? false)
                        guard hit else { continue }
                        activeLeft.insert(link.modelId)
                        activeRight.insert(link.channel)
                        FoldedTokenFlowChart.appendLink(link, size: size, into: &rp, includeStipple: true)
                    }
                    let isCh = (hoveredChannel != nil)
                    let focusSrcColor: Color = {
                        if let mid = currentModelId, !isCh {
                            return FoldedTokenFlowChart.resolvedModelColor(mid, modelSourcesById: modelSourcesById, theme: theme, focused: true, anyFocused: true)
                        }
                        return theme.accent.opacity(0.85)
                    }()
                    FoldedTokenFlowChart.drawStyledRibbon(
                        in: context,
                        paths: rp,
                        x0: FoldedTokenFlowChart.leftBarX + FoldedTokenFlowChart.barW + 1,
                        x1: w - FoldedTokenFlowChart.barW - 1,
                        src: focusSrcColor,
                        dst: theme.accentSecondary,
                        tier: .focused,
                        isSpectrum: false,
                        theme: theme,
                        stippleDst: isCh
                    )
                    var lb = Path(), rb = Path()
                    for n in layout.leftNodes where activeLeft.contains(n.id) {
                        lb.addRect(FoldedTokenFlowChart.barRect(x: FoldedTokenFlowChart.leftBarX, y0: n.y0, y1: n.y1, height: h))
                    }
                    for n in layout.rightNodes {
                        if let ch = FoldedTokenFlowChart.channelFromNodeId(n.id), activeRight.contains(ch) {
                            rb.addRect(FoldedTokenFlowChart.barRect(x: w - FoldedTokenFlowChart.barW, y0: n.y0, y1: n.y1, height: h))
                        }
                    }
                    context.fillIfNonEmpty(lb, color: focusSrcColor)
                    context.fillIfNonEmpty(rb, color: theme.accentSecondary)
                }
            }
        }
        .onChange(of: focusObservable.focusedModelId) { nextId in
            guard usesObservable else { return }
            if let id = nextId {
                if leftIds.contains(id) {
                    if flowModel.flowFocus != .model(id) { flowModel.setModel(id) }
                } else {
                    flowModel.reset()
                    focusObservable.setFocusedModelId(nil)
                }
            } else if flowModel.flowFocus.modelId != nil {
                flowModel.setModel(nil)
            }
        }
    }
}

private struct TokenFlowLeftColumn: View {
    let layout: TokenFlowLayout
    let modelById: [String: ModelUsage]
    let targetByRowId: [String: ModelFocusTarget]
    let modelSourcesById: [String: Set<AgentSource>]
    let showSourceAttribution: Bool
    let labelWidth: CGFloat
    let dominantModelId: String?
    let leftLabelCenters: [CGFloat]
    let leftLabelCentersDouble: [Double]
    let leftIds: [String]
    let modelsByChannel: [TokenChannel: Set<String>]
    let legacyFocusedModelId: Binding<String?>
    let usesObservable: Bool
    @ObservedObject var flowModel: TokenFlowFocusModel
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        let hoveredChannel: TokenChannel? = isStaticRender ? nil : flowModel.flowFocus.channel
        let externalModelId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId.wrappedValue
        let curId: String? = isStaticRender
            ? externalModelId
            : (flowModel.flowFocus.modelId ?? (hoveredChannel == nil ? externalModelId : nil))
        let anyF = (curId != nil || hoveredChannel != nil)
        let linked = hoveredChannel.flatMap { modelsByChannel[$0] } ?? []

        let columnContent = ZStack(alignment: .topLeading) {
            ForEach(Array(layout.leftNodes.enumerated()), id: \.element.id) { idx, node in
                let isF = (curId == node.id), emph = isF || (node.id == dominantModelId && !anyF)
                let dimmed = curId.map { $0 != node.id } ?? (hoveredChannel != nil && !linked.contains(node.id))
                let sources = modelSourcesById[node.id.lowercased()] ?? []
                let isExternal = (ExternalModelBucket(rawValue: node.id.lowercased()) != nil)
                let useBucketHue = theme.isMultiColorSpectrum || isExternal
                let nc = useBucketHue
                    ? FoldedTokenFlowChart.resolvedModelColor(node.id, modelSourcesById: modelSourcesById, theme: theme, focused: isF, anyFocused: false)
                    : theme.accent
                let labelCode = modelById[node.id]?.shortCode ?? ExternalModelBucket(rawValue: node.id.lowercased())?.shortCode ?? node.label
                HStack(spacing: 2.5) {
                    monoText(String(format: "%02d", idx + 1), 7,
                             color: isF ? nc : (useBucketHue ? nc.opacity(0.88) : (emph ? theme.accent.opacity(0.88) : theme.inkMuted.opacity(0.75))))
                        .frame(width: 11, alignment: .leading)
                    if showSourceAttribution && !sources.isEmpty {
                        SourceAttributionIconCluster(
                            sources: sources,
                            iconSize: 9.5,
                            color: isF ? theme.inkPrimary : theme.inkSecondary,
                            compactMixed: true
                        )
                    }
                    monoText(labelCode, 8.5, weight: emph ? .medium : .regular, color: isF ? nc : (useBucketHue ? nc : theme.inkPrimary)).lineLimit(1)
                    Spacer(minLength: 2)
                    monoText(formatTokensShort(node.value).uppercased(), 8.5, weight: emph ? .medium : .regular,
                             color: isF ? nc : (emph ? nc.opacity(0.92) : theme.inkSecondary), tabular: true).lineLimit(1)
                }
                .padding(.horizontal, 2.5).frame(width: labelWidth, height: 15)
                .background(isF ? nc.opacity(theme.isDark ? 0.12 : 0.06) : Color.clear).opacity(dimmed ? 0.36 : 1.0)
                .position(x: labelWidth * 0.5, y: idx < leftLabelCenters.count ? leftLabelCenters[idx] : CGFloat(node.midY) * FoldedTokenFlowChart.flowHeight)
                .allowsHitTesting(false)
            }
        }
        .frame(width: labelWidth, height: FoldedTokenFlowChart.flowHeight)

        if isStaticRender {
            columnContent
        } else {
            columnContent
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    let hit: String? = {
                        if case .active(let pt) = phase {
                            return InstrumentMath.hitTestLabelCenters(y: Double(pt.y), centers: leftLabelCentersDouble, ids: leftIds, maxDistance: 12)
                        }
                        return nil
                    }()
                    let prev = flowModel.flowFocus.modelId
                    if hit == prev {
                        if usesObservable, let activeId = hit {
                            let expectedTarget = targetByRowId[activeId] ?? ModelFocusTarget.single(activeId)
                            if focusObservable.focusedTarget != expectedTarget {
                                focusObservable.setFocusedTarget(expectedTarget)
                            }
                        }
                        return
                    }
                    flowModel.setModel(hit)
                    let nextModelId = flowModel.flowFocus.modelId
                    if usesObservable {
                        let nextTarget = nextModelId.flatMap { targetByRowId[$0] ?? ModelFocusTarget.single($0) }
                        if focusObservable.focusedTarget != nextTarget { focusObservable.setFocusedTarget(nextTarget) }
                    } else if legacyFocusedModelId.wrappedValue != nextModelId {
                        legacyFocusedModelId.wrappedValue = nextModelId
                    }
                    if let next = nextModelId, next != prev {
                        CraftEngine.shared.perform(.tokenStreamLock, enabled: hapticsEnabled)
                    }
                }
        }
    }
}

private struct TokenFlowRightColumn: View {
    let layout: TokenFlowLayout
    let dominantChannel: TokenChannel
    let rightLabelCenters: [CGFloat]
    let rightLabelCentersDouble: [Double]
    let rightIds: [String]
    let channelsByModel: [String: Set<TokenChannel>]
    let legacyFocusedModelId: Binding<String?>
    let usesObservable: Bool
    @ObservedObject var flowModel: TokenFlowFocusModel
    @ObservedObject var focusObservable: ModelFocusObservable

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        let hoveredChannel: TokenChannel? = isStaticRender ? nil : flowModel.flowFocus.channel
        let externalModelId: String? = usesObservable
            ? (isStaticRender ? nil : focusObservable.focusedModelId)
            : legacyFocusedModelId.wrappedValue
        let curId: String? = isStaticRender
            ? externalModelId
            : (flowModel.flowFocus.modelId ?? (hoveredChannel == nil ? externalModelId : nil))
        let anyF = (hoveredChannel != nil || curId != nil)
        let linked = curId.flatMap { channelsByModel[$0] } ?? []

        let columnContent = ZStack(alignment: .topLeading) {
            ForEach(Array(layout.rightNodes.enumerated()), id: \.element.id) { idx, node in
                let ch = FoldedTokenFlowChart.channelFromNodeId(node.id)
                let isF = (ch != nil && hoveredChannel == ch)
                let emph = isF || (ch == dominantChannel && !anyF)
                let dimmed = hoveredChannel != nil ? !isF : (curId != nil && !(ch.map { linked.contains($0) } ?? false))
                let pct = layout.totalTokens > 0 ? Int((Double(node.value) / Double(layout.totalTokens) * 100.0).rounded()) : 0
                let cc = theme.tokenChannelColor(ch ?? .cacheRead)
                HStack(spacing: 3) {
                    monoText(FoldedTokenFlowChart.channelName(ch ?? .cacheRead, loc: loc), 8.5, weight: emph ? .medium : .regular, color: emph ? cc : cc.opacity(theme.isDark ? 0.86 : 0.84)).lineLimit(1)
                    Spacer(minLength: 2)
                    monoText("\(pct)%", 8.5, weight: emph ? .medium : .regular, color: isF ? cc : (emph ? cc.opacity(0.95) : theme.inkMuted), tabular: true).lineLimit(1)
                }
                .padding(.horizontal, 3).frame(width: FoldedTokenFlowChart.rightLabelWidth, height: 15)
                .background(isF ? cc.opacity(theme.isDark ? 0.14 : 0.08) : Color.clear).opacity(dimmed ? 0.36 : 1.0)
                .position(x: FoldedTokenFlowChart.rightLabelWidth * 0.5, y: idx < rightLabelCenters.count ? rightLabelCenters[idx] : CGFloat(node.midY) * FoldedTokenFlowChart.flowHeight)
                .allowsHitTesting(false)
            }
        }
        .frame(width: FoldedTokenFlowChart.rightLabelWidth, height: FoldedTokenFlowChart.flowHeight)

        if isStaticRender {
            columnContent
        } else {
            columnContent
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    let hit: TokenChannel? = {
                        if case .active(let pt) = phase {
                            return InstrumentMath.hitTestLabelCenters(y: Double(pt.y), centers: rightLabelCentersDouble, ids: rightIds, maxDistance: 12).flatMap(FoldedTokenFlowChart.channelFromNodeId)
                        }
                        return nil
                    }()
                    let prev = flowModel.flowFocus.channel
                    guard hit != prev else { return }
                    flowModel.setChannel(hit)
                    let nextModelId = flowModel.flowFocus.modelId
                    if usesObservable {
                        if focusObservable.focusedModelId != nextModelId { focusObservable.setFocusedModelId(nextModelId) }
                    } else if legacyFocusedModelId.wrappedValue != nextModelId {
                        legacyFocusedModelId.wrappedValue = nextModelId
                    }
                    if let next = flowModel.flowFocus.channel, next != prev {
                        CraftEngine.shared.perform(.tokenStreamLock, enabled: hapticsEnabled)
                    }
                }
        }
    }
}
