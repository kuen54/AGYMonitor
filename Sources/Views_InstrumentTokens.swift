import SwiftUI
import AppKit

// Tokens Tab Instrument Visualizations: TokensInstrumentView + FoldedTokenFlowChart (Plate 02.1)

struct TokensInstrumentView: View {
    let usage: PeriodUsage
    let bundle: CurrentMonthBundle?
    var dailyOverride: [DailyUsage]? = nil
    var selectedScope: Binding<UsagePeriodScope>?
    let year: Int
    let month: Int
    @Binding var focusedModelId: String?
    var drillDownPhase: CostDrillDownPhase = .collapsed
    var showSourceBadge: Bool = false
    var onToggleDay: ((Int, DailyUsage?) -> Void)? = nil
    var onCollapseDrillDown: (() -> Void)? = nil
    var onOpenReplay: ((String) -> Void)? = nil

    var body: some View {
        InstrumentUsageShell(metric: .tokens, usage: usage, bundle: bundle, dailyOverride: dailyOverride, selectedScope: selectedScope, year: year, month: month) { daily, activeScope in
            HairlineRule(showCrosshairs: true)
            FoldedTokenFlowChart(usage: usage, scopeKey: "\(year)-\(month)-\(activeScope.rawValue)", focusedModelId: $focusedModelId)
            if let daily, !daily.isEmpty {
                HairlineRule(showCrosshairs: true)
                TopographicSignalPlot(
                    kind: .tokenSpectrogram,
                    data: daily,
                    year: year,
                    month: month,
                    focusedModelId: focusedModelId,
                    selectedDay: drillDownPhase.activeDay,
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
        }
    }
}

// MARK: - Plate 02.1 — Folded Token Flow

struct FoldedTokenFlowChart: View {
    let usage: PeriodUsage
    let scopeKey: String
    @Binding var focusedModelId: String?

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var flowFocus: TokenFlowFocus<TokenChannel> = .none

    private var hoveredChannel: TokenChannel? { flowFocus.channel }
    private var activeFocusedModelId: String? { flowFocus.modelId ?? (flowFocus.channel == nil ? focusedModelId : nil) }

    private let layout: TokenFlowLayout, modelById: [String: ModelUsage], channelTotals: [TokenChannel: Int]
    private let dominantLinkId: String?, dominantModelId: String?, dominantChannel: TokenChannel
    private let leftLabelCenters: [CGFloat], rightLabelCenters: [CGFloat], leftIds: [String], rightIds: [String]

    private static let flowHeight: CGFloat = 158, leftLabelWidth: CGFloat = 88, rightLabelWidth: CGFloat = 94, leftBarX: CGFloat = 15.0, barW: CGFloat = 2.5

    init(usage: PeriodUsage, scopeKey: String = "", focusedModelId: Binding<String?>) {
        self.usage = usage
        self.scopeKey = scopeKey
        self._focusedModelId = focusedModelId
        let built = InstrumentMath.buildTokenFlowLayout(models: usage.models, maxModels: 6, nodeGap: 0.042)
        self.layout = built
        self.modelById = Dictionary(usage.models.map { ($0.id, $0) }, uniquingKeysWith: { _, l in l })
        self.channelTotals = [.cacheRead: usage.totalCacheRead, .input: usage.totalInput, .output: usage.totalOutput, .cacheWrite: usage.totalCacheWrite]
        let dom = built.links.max(by: { $0.value < $1.value })
        self.dominantLinkId = dom?.id
        self.dominantModelId = dom?.modelId
        self.dominantChannel = dom?.channel ?? (built.rightNodes.contains { Self.channelFromNodeId($0.id) == .cacheRead } ? .cacheRead
                                                : built.rightNodes.max(by: { $0.value < $1.value }).flatMap { Self.channelFromNodeId($0.id) } ?? .cacheRead)
        self.leftLabelCenters = Self.resolveLabelCenters(raw: built.leftNodes.map { CGFloat($0.midY) * Self.flowHeight }, minSpacing: 16, height: Self.flowHeight)
        self.rightLabelCenters = Self.resolveLabelCenters(raw: built.rightNodes.map { CGFloat($0.midY) * Self.flowHeight }, minSpacing: 18, height: Self.flowHeight)
        self.leftIds = built.leftNodes.map(\.id)
        self.rightIds = built.rightNodes.map(\.id)
    }

    private func resetFocus() {
        flowFocus.reset()
        if focusedModelId != nil { focusedModelId = nil }
    }

    var body: some View {
        let currentModelId = activeFocusedModelId, anyFocus = (currentModelId != nil || hoveredChannel != nil)
        let flowKey = TelemetryArtKey("tokenFlow",
                                      ints: layout.leftNodes.map(\.value) + layout.rightNodes.map(\.value) + layout.links.map(\.value),
                                      strings: leftIds + rightIds + [dominantLinkId ?? ""], theme: theme.cacheKey)

        VStack(alignment: .leading, spacing: 7) {
            headerRow
            if layout.leftNodes.isEmpty {
                monoText(loc("noData").uppercased(), 9.5, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 20)
            } else {
                HStack(spacing: 3) {
                    leftModelColumn
                    GeometryReader { geo in
                        ZStack {
                            CachedTelemetryArtwork(key: flowKey, width: geo.size.width, height: Self.flowHeight) { baseCanvas }
                                .opacity(anyFocus ? 0.22 : 1.0)
                            if anyFocus { focusCanvas(focusedModelId: currentModelId) }
                        }
                    }
                    .frame(height: Self.flowHeight).allowsHitTesting(false)
                    rightChannelColumn
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 10)
        .onChange(of: focusedModelId) { nextId in
            if let id = nextId {
                if leftIds.contains(id) { if flowFocus != .model(id) { flowFocus.setModel(id) } } else { resetFocus() }
            } else if flowFocus.modelId != nil { flowFocus.setModel(nil) }
        }
        .onChange(of: scopeKey) { _ in resetFocus() }
        .onChange(of: leftIds) { ids in
            flowFocus.reconcile(validModelIds: Set(ids))
            if focusedModelId != flowFocus.modelId { focusedModelId = flowFocus.modelId }
        }
        .onChange(of: rightIds) { ids in
            if let ch = flowFocus.channel, !ids.contains(where: { Self.channelFromNodeId($0) == ch }) { flowFocus.setChannel(nil) }
        }
        .onChange(of: isPanelVisible) { if !$0 { resetFocus() } }
        .onDisappear { resetFocus() }
    }

    private var headerRow: some View {
        PlateHeaderRow(index: "02.1", title: loc("tokenFlowTitle")) {
            if let ch = hoveredChannel {
                let v = channelTotals[ch] ?? 0, pct = layout.totalTokens > 0 ? Int((Double(v) / Double(layout.totalTokens) * 100.0).rounded()) : 0
                monoText("→ \(channelName(ch)) · \(formatTokensShort(v).uppercased()) (\(pct)%)", 8, weight: .semibold, color: theme.accentSecondary, tabular: true)
            } else if let fid = activeFocusedModelId, let m = modelById[fid] {
                let hit = UsageTelemetryLogic.cacheHitPercent(input: m.inputTokens, cacheRead: m.cacheRead).map { "HIT \(Int($0.rounded()))%" } ?? formatTokensShort(m.totalTokens).uppercased()
                monoText("\(m.shortCode) · \(formatTokensShort(m.totalTokens).uppercased()) · \(hit)", 8, weight: .semibold, color: theme.accent, tabular: true)
            } else {
                HStack(spacing: 3) {
                    monoText(String(format: "%02d MOD", layout.leftNodes.count), 8, color: theme.inkMuted, tabular: true)
                    monoText("→", 8, color: theme.inkMuted)
                    monoText(String(format: "%02d CH", layout.rightNodes.count), 8, color: theme.accentSecondary.opacity(theme.isDark ? 0.90 : 0.85), tabular: true)
                }
            }
        }
    }

    private func resolvedModelColor(_ id: String) -> Color {
        if let m = modelById[id] { return theme.modelColor(m.modelClass) }
        if let ext = ExternalModelBucket(rawValue: id.lowercased()) { return theme.modelColor(ext.fallbackModelClass) }
        return theme.modelColor(id)
    }

    private var leftModelColumn: some View {
        let curId = activeFocusedModelId, anyF = (curId != nil || hoveredChannel != nil)
        let linked = hoveredChannel.map { ch in Set(layout.links.filter { $0.channel == ch }.map(\.modelId)) } ?? []
        return ZStack(alignment: .topLeading) {
            ForEach(Array(layout.leftNodes.enumerated()), id: \.element.id) { idx, node in
                let isF = (curId == node.id), emph = isF || (node.id == dominantModelId && !anyF)
                let dimmed = curId.map { $0 != node.id } ?? (hoveredChannel != nil && !linked.contains(node.id))
                let nc = theme.isMultiColorSpectrum ? resolvedModelColor(node.id) : theme.accent
                let labelCode = modelById[node.id]?.shortCode ?? ExternalModelBucket(rawValue: node.id.lowercased())?.shortCode ?? node.label
                HStack(spacing: 3) {
                    monoText(String(format: "%02d", idx + 1), 7,
                             color: isF ? nc : (theme.isMultiColorSpectrum ? nc.opacity(0.88) : (emph ? theme.accent.opacity(0.88) : theme.inkMuted.opacity(0.75))))
                        .frame(width: 12, alignment: .leading)
                    monoText(labelCode, 8.5, weight: emph ? .medium : .regular, color: isF ? nc : (theme.isMultiColorSpectrum ? nc : theme.inkPrimary)).lineLimit(1)
                    Spacer(minLength: 2)
                    monoText(formatTokensShort(node.value).uppercased(), 8.5, weight: emph ? .medium : .regular,
                             color: isF ? nc : (emph ? nc.opacity(0.92) : theme.inkSecondary), tabular: true).lineLimit(1)
                }
                .padding(.horizontal, 3).frame(width: Self.leftLabelWidth, height: 15)
                .background(isF ? theme.accent.opacity(theme.isDark ? 0.12 : 0.06) : Color.clear).opacity(dimmed ? 0.36 : 1.0)
                .position(x: Self.leftLabelWidth * 0.5, y: idx < leftLabelCenters.count ? leftLabelCenters[idx] : CGFloat(node.midY) * Self.flowHeight)
                .allowsHitTesting(false)
            }
        }
        .frame(width: Self.leftLabelWidth, height: Self.flowHeight).contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            let hit: String? = { if case .active(let pt) = phase { return InstrumentMath.hitTestLabelCenters(y: Double(pt.y), centers: leftLabelCenters.map(Double.init), ids: leftIds, maxDistance: 12) } else { return nil } }()
            let prev = flowFocus.modelId
            flowFocus.setModel(hit)
            if focusedModelId != flowFocus.modelId { focusedModelId = flowFocus.modelId }
            if let next = flowFocus.modelId, next != prev { CraftEngine.shared.perform(.tokenStreamLock, enabled: hapticsEnabled) }
        }
    }

    private var rightChannelColumn: some View {
        let curId = activeFocusedModelId, anyF = (hoveredChannel != nil || curId != nil)
        let linked = curId.map { fid in Set(layout.links.filter { $0.modelId == fid }.map(\.channel)) } ?? []
        return ZStack(alignment: .topLeading) {
            ForEach(Array(layout.rightNodes.enumerated()), id: \.element.id) { idx, node in
                let ch = Self.channelFromNodeId(node.id), isF = (ch != nil && hoveredChannel == ch), emph = isF || (ch == dominantChannel && !anyF)
                let dimmed = hoveredChannel != nil ? !isF : (curId != nil && !(ch.map { linked.contains($0) } ?? false))
                let pct = layout.totalTokens > 0 ? Int((Double(node.value) / Double(layout.totalTokens) * 100.0).rounded()) : 0
                let cc = theme.tokenChannelColor(ch ?? .cacheRead)
                HStack(spacing: 3) {
                    monoText(channelName(ch ?? .cacheRead), 8.5, weight: emph ? .medium : .regular, color: emph ? cc : cc.opacity(theme.isDark ? 0.86 : 0.84)).lineLimit(1)
                    Spacer(minLength: 2)
                    monoText("\(pct)%", 8.5, weight: emph ? .medium : .regular, color: isF ? cc : (emph ? cc.opacity(0.95) : theme.inkMuted), tabular: true).lineLimit(1)
                }
                .padding(.horizontal, 3).frame(width: Self.rightLabelWidth, height: 15)
                .background(isF ? cc.opacity(theme.isDark ? 0.14 : 0.08) : Color.clear).opacity(dimmed ? 0.36 : 1.0)
                .position(x: Self.rightLabelWidth * 0.5, y: idx < rightLabelCenters.count ? rightLabelCenters[idx] : CGFloat(node.midY) * Self.flowHeight)
                .allowsHitTesting(false)
            }
        }
        .frame(width: Self.rightLabelWidth, height: Self.flowHeight).contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            let hit: TokenChannel? = { if case .active(let pt) = phase { return InstrumentMath.hitTestLabelCenters(y: Double(pt.y), centers: rightLabelCenters.map(Double.init), ids: rightIds, maxDistance: 12).flatMap(Self.channelFromNodeId) } else { return nil } }()
            let prev = flowFocus.channel
            flowFocus.setChannel(hit)
            if focusedModelId != flowFocus.modelId { focusedModelId = flowFocus.modelId }
            if let next = flowFocus.channel, next != prev { CraftEngine.shared.perform(.tokenStreamLock, enabled: hapticsEnabled) }
        }
    }

    private enum RibbonTier { case normal, dominant, focused }
    private struct RibbonPaths { var fills = Path(), outer = Path(), folds = Path(), stipple = Path() }

    private var baseCanvas: some View {
        Canvas { context, size in
            drawBase(in: context, size: size)
        }
    }

    private func drawBase(in context: GraphicsContext, size: CGSize) {
            let (w, h) = (size.width, size.height), x0 = Self.leftBarX + Self.barW + 1, x1 = w - Self.barW - 1, midX = (x0 + x1) * 0.5
            context.strokeLine(CGPoint(x: midX, y: 3), CGPoint(x: midX, y: h - 3), color: theme.hairline.opacity(0.70), lineWidth: 0.65, dash: [2, 3.5])
            var ticks = Path()
            ticks.addSegment(CGPoint(x: midX - 2.5, y: 2.5), CGPoint(x: midX + 2.5, y: 2.5))
            ticks.addSegment(CGPoint(x: midX - 2.5, y: h - 2.5), CGPoint(x: midX + 2.5, y: h - 2.5))
            var ty: CGFloat = 16
            while ty <= h - 14 {
                ticks.addSegment(CGPoint(x: midX - 1.5, y: ty), CGPoint(x: midX + 1.5, y: ty))
                ty += 16
            }
            context.stroke(ticks, with: .color(theme.accentSecondary.opacity(theme.isDark ? 0.42 : 0.36)), lineWidth: 0.65)
            context.drawDepthRuler(x: Self.leftBarX, height: h, tickMajor: 3.2, tickMinor: 2.0, labelOffset: 4.2, fontSize: 6.0, labelWeight: .regular,
                                   labelColor: theme.inkMuted.opacity(0.80), minorColor: theme.hairline.opacity(0.85), majorColor: theme.hairlineStrong.opacity(0.90))

            if theme.isMultiColorSpectrum {
                var dom: FlowLink?
                for link in layout.links {
                    if link.id == dominantLinkId {
                        dom = link
                        continue
                    }
                    let avgT = CGFloat(((link.srcY1 - link.srcY0) + (link.dstY1 - link.dstY0)) * 0.5) * h
                    var rp = RibbonPaths()
                    Self.appendLink(link, size: size, into: &rp, includeStipple: avgT >= 14)
                    drawStyledRibbon(in: context, paths: rp, x0: x0, x1: x1, src: resolvedModelColor(link.modelId), dst: theme.tokenChannelColor(link.channel), tier: .normal, isSpectrum: true)
                }
                if let dom {
                    var rp = RibbonPaths()
                    Self.appendLink(dom, size: size, into: &rp, includeStipple: true)
                    drawStyledRibbon(in: context, paths: rp, x0: x0, x1: x1, src: resolvedModelColor(dom.modelId), dst: theme.tokenChannelColor(dom.channel), tier: .dominant, isSpectrum: true)
                }
                for n in layout.leftNodes { context.fillRect(Self.barRect(x: Self.leftBarX, y0: n.y0, y1: n.y1, height: h), color: resolvedModelColor(n.id)) }
                for n in layout.rightNodes { context.fillRect(Self.barRect(x: w - Self.barW, y0: n.y0, y1: n.y1, height: h), color: theme.tokenChannelColor(Self.channelFromNodeId(n.id) ?? .cacheRead)) }
                return
            }

            var mono = RibbonPaths(), accent = RibbonPaths(), dom: FlowLink?
            for link in layout.links {
                if link.id == dominantLinkId {
                    dom = link
                    Self.appendLink(link, size: size, into: &accent, includeStipple: true)
                } else {
                    let avgT = CGFloat(((link.srcY1 - link.srcY0) + (link.dstY1 - link.dstY0)) * 0.5) * h
                    Self.appendLink(link, size: size, into: &mono, includeStipple: avgT >= 14)
                }
            }
            drawStyledRibbon(in: context, paths: mono, x0: x0, x1: x1, src: theme.inkPrimary, dst: theme.accentSecondary, tier: .normal, isSpectrum: false)
            drawStyledRibbon(in: context, paths: accent, x0: x0, x1: x1, src: theme.accent, dst: theme.accentSecondary, tier: .dominant, isSpectrum: false)

            var leftBars = Path(), rightBars = Path()
            for n in layout.leftNodes { leftBars.addRect(Self.barRect(x: Self.leftBarX, y0: n.y0, y1: n.y1, height: h)) }
            for n in layout.rightNodes { rightBars.addRect(Self.barRect(x: w - Self.barW, y0: n.y0, y1: n.y1, height: h)) }
            context.fill(leftBars, with: .color(theme.inkPrimary.opacity(theme.isDark ? 0.68 : 0.64)))
            context.fill(rightBars, with: .color(theme.accentSecondary.opacity(theme.isDark ? 0.74 : 0.68)))
            if let dom {
                context.fillRect(Self.barRect(x: Self.leftBarX, y0: dom.srcY0, y1: dom.srcY1, height: h), color: theme.accent)
                context.fillRect(Self.barRect(x: w - Self.barW, y0: dom.dstY0, y1: dom.dstY1, height: h), color: theme.accentSecondary)
            }
    }

    private func focusCanvas(focusedModelId curModelId: String?) -> some View {
        Canvas { context, size in
            let (w, h) = (size.width, size.height)
            var rp = RibbonPaths(), activeLeft = Set<String>(), activeRight = Set<TokenChannel>()
            for link in layout.links {
                let hit = hoveredChannel.map { link.channel == $0 } ?? (curModelId.map { link.modelId == $0 } ?? false)
                guard hit else { continue }
                activeLeft.insert(link.modelId)
                activeRight.insert(link.channel)
                Self.appendLink(link, size: size, into: &rp, includeStipple: true)
            }
            let isCh = (hoveredChannel != nil)
            drawStyledRibbon(in: context, paths: rp, x0: Self.leftBarX + Self.barW + 1, x1: w - Self.barW - 1,
                             src: isCh ? theme.accent.opacity(0.85) : theme.accent, dst: theme.accentSecondary, tier: .focused, isSpectrum: false, stippleDst: isCh)
            var lb = Path(), rb = Path()
            for n in layout.leftNodes where activeLeft.contains(n.id) { lb.addRect(Self.barRect(x: Self.leftBarX, y0: n.y0, y1: n.y1, height: h)) }
            for n in layout.rightNodes {
                if let ch = Self.channelFromNodeId(n.id), activeRight.contains(ch) { rb.addRect(Self.barRect(x: w - Self.barW, y0: n.y0, y1: n.y1, height: h)) }
            }
            context.fillIfNonEmpty(lb, color: theme.accent)
            context.fillIfNonEmpty(rb, color: theme.accentSecondary)
        }
    }

    private func drawStyledRibbon(
        in ctx: GraphicsContext, paths: RibbonPaths, x0: CGFloat, x1: CGFloat,
        src: Color, dst: Color, tier: RibbonTier, isSpectrum: Bool, stippleDst: Bool = false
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

    private func channelName(_ ch: TokenChannel) -> String {
        switch ch {
        case .cacheRead: return loc("tokCacheReadShort")
        case .input: return loc("tokInputShort")
        case .output: return loc("tokOutputShort")
        case .cacheWrite: return loc("tokCacheWriteShort")
        }
    }

    private static func channelFromNodeId(_ id: String) -> TokenChannel? {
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

    private static func barRect(x: CGFloat, y0: Double, y1: Double, height: CGFloat) -> CGRect {
        let top = CGFloat(y0) * height
        return CGRect(x: x, y: top, width: barW, height: max(2, CGFloat(y1) * height - top))
    }

    private static func appendLink(_ link: FlowLink, size: CGSize, into out: inout RibbonPaths, includeStipple: Bool) {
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
