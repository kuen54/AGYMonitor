import SwiftUI
import AppKit

// Plan Tab Instrument Visualization (FIG. 05):
// Dual 270° Swiss Drafting Protractor Gauges + paired 48-line 7D Swiss caliper verniers.

struct PlanVernierItem {
    let title: String
    let usedPercent: Int
    let resetAt: Date?
    let windowDurationSeconds: TimeInterval
    let useSecondaryAccent: Bool
    let projection: QuotaBurnProjection?
    var remainingPercent: Int { max(0, min(100, 100 - usedPercent)) }
}

struct PlanWeeklyVernierStrip: View {
    let items: [PlanVernierItem]
    var topologyDriver: ActiveTopologyDriver = .idle

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var hoveredIndex: Int?

    var body: some View {
        let now = Date()
        let rows: [[(offset: Int, item: PlanVernierItem)]] = stride(from: 0, to: items.count, by: 2).map { start in
            let end = min(items.count, start + 2)
            return (start..<end).map { ($0, items[$0]) }
        }
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, rowItems in
                if rowIdx > 0 { HairlineRule(showCrosshairs: false) }
                DividedRow(items: rowItems, dividerOpacity: 0.85) { _, pair in
                    let idx = pair.offset
                    let entry = pair.item
                    let remaining = entry.remainingPercent
                    let isWeekly = entry.windowDurationSeconds >= QuotaPaceLogic.sevenDayWindowSeconds
                    let pace = QuotaPaceLogic.compute(
                        usedPercent: entry.usedPercent,
                        resetAt: entry.resetAt,
                        windowDurationSeconds: entry.windowDurationSeconds,
                        now: now
                    )
                    let familyAccent = quotaFamilyAccent(useSecondaryAccent: entry.useSecondaryAccent, theme: theme)
                    let alertCol: Color? = remaining >= 30 ? nil : (remaining >= 10 ? theme.signalAmber : theme.signalRed)
                    let etaBadge = entry.projection.flatMap {
                        formatQuotaBurnETABadge(projection: $0, driver: topologyDriver, includeDays: isWeekly, includeTopology: topologyDriver.isMultiAgent)
                    }
                    let etaAlertCol = entry.projection.map {
                        quotaBurnAlertColor(projection: $0, remaining: remaining, windowSec: entry.windowDurationSeconds, theme: theme)
                    }
                    let helpTip = formatQuotaBurnTooltip(projection: entry.projection, driver: topologyDriver, includeDays: isWeekly)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            monoText(entry.title, 8, color: theme.inkSecondary, tracking: 0.7).lineLimit(1)
                            Spacer(minLength: 2)
                            if let r = entry.resetAt {
                                monoText(String(format: loc("planResetShortFmt"), formatQuotaResetDuration(r).uppercased()), 7.5, color: theme.inkMuted, tabular: true)
                            }
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            monoText("\(remaining)%", 17, weight: .light, color: alertCol ?? theme.inkPrimary, tabular: true)
                            monoText("LEFT", 7.5, color: theme.inkMuted, tracking: 0.8)
                            Spacer(minLength: 4)
                            if let eta = etaBadge, let col = etaAlertCol {
                                monoText("▲ \(eta)", 7.5, weight: .medium, color: col, tabular: true).lineLimit(1).minimumScaleFactor(0.85)
                            } else if let p = pace {
                                let s = formatSignedPaceDelta(p.paceDeltaPercent)
                                monoText(p.isOverPaceWarning ? "▲ \(s)" : s, 8, weight: .medium, color: p.isOverPaceWarning ? theme.signalAmber : theme.inkSecondary, tabular: true)
                            }
                        }
                        DraftingVernierCanvas(
                            fraction: max(0, min(1, CGFloat(remaining) / 100.0)), litColor: alertCol ?? familyAccent.opacity(0.88),
                            paceMarkerFraction: pace.map { CGFloat($0.expectedRemainingFraction) },
                            paceMarkerColor: (pace?.isOverPaceWarning == true) ? theme.signalAmber : familyAccent,
                            isOverPace: pace?.isOverPaceWarning == true, ticks: 48, barSeed: idx + 1, theme: theme
                        )
                        .equatable().frame(height: 18)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 9)
                    .background(hoveredIndex == idx ? theme.surfaceRaised.opacity(theme.isDark ? 0.20 : 0.32) : Color.clear)
                    .contentShape(Rectangle())
                    .help(helpTip)
                    .onHover { inside in
                        if inside, hoveredIndex != idx {
                            hoveredIndex = idx
                            let warn = pace?.isOverPaceWarning == true || entry.projection?.willExhaustBeforeReset == true || remaining < 30
                            CraftEngine.shared.perform(warn ? .orbitalDeficitWarn : .creditsTick, enabled: hapticsEnabled)
                        } else if !inside, hoveredIndex == idx { hoveredIndex = nil }
                    }
                }
            }
        }
        .onChange(of: isPanelVisible) { if !$0 { hoveredIndex = nil } }
        .onDisappear { hoveredIndex = nil }
    }
}

struct MultiSourceQuotaOverviewCellData: Equatable {
    let source: AgentSource
    let remainingPercent: Int?
    let windowTag: String?
    let etaText: String?
    let etaUrgent: Bool
    let isLoading: Bool
    let hasError: Bool
}

struct MultiSourceQuotaOverviewStrip: View {
    let cells: [MultiSourceQuotaOverviewCellData]
    let selectedSource: AgentSource
    let onSelect: (AgentSource) -> Void

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @Namespace private var planOverviewNS
    @State private var hoveredSource: AgentSource?

    var body: some View {
        let anim: Animation? = isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : TelemetryMotion.popoverTabIndicator)
        DividedRow(items: cells, dividerOpacity: 0.80) { _, cell in
            let selected = (cell.source == selectedSource)
            let hovered = (cell.source == hoveredSource)
            let barCol: Color = {
                guard let rem = cell.remainingPercent else {
                    return cell.hasError ? theme.signalAmber : theme.hairlineStrong
                }
                return rem >= 30 ? theme.accent : (rem >= 10 ? theme.signalAmber : theme.signalRed)
            }()
            let etaCol = cell.etaUrgent ? theme.signalRed : theme.signalAmber

            VStack(alignment: .leading, spacing: 3.5) {
                HStack(spacing: 4) {
                    if selected {
                        Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                    } else {
                        Circle().fill(cell.remainingPercent != nil ? barCol.opacity(0.75) : theme.inkMuted.opacity(0.45))
                            .frame(width: 3.5, height: 3.5)
                    }
                    monoText(cell.source.shortLabel, 8.2, weight: selected ? .semibold : .medium,
                             color: selected ? theme.inkPrimary : (hovered ? theme.inkPrimary.opacity(0.88) : theme.inkSecondary),
                             tracking: 0.7).lineLimit(1)
                    Spacer(minLength: 2)
                    if let tag = cell.windowTag {
                        monoText(tag, 7, color: theme.inkMuted, tracking: 0.4).fixedSize()
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    if let rem = cell.remainingPercent {
                        monoText("\(rem)%", 14, weight: selected ? .medium : .light,
                                 color: rem < 30 ? barCol : theme.inkPrimary, tabular: true)
                    } else if cell.isLoading {
                        monoText("…", 13, weight: .light, color: theme.accent)
                    } else {
                        monoText("—", 13, weight: .light, color: theme.inkMuted)
                    }
                    Spacer(minLength: 2)
                    if let eta = cell.etaText {
                        monoText("▲ \(eta)", 7.2, weight: .semibold, color: etaCol, tabular: true)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(theme.hairline.opacity(theme.isDark ? 0.85 : 0.75))
                        if let rem = cell.remainingPercent, rem > 0 {
                            let frac = max(0, min(1, CGFloat(rem) / 100.0))
                            Rectangle().fill(barCol).frame(width: max(2, geo.size.width * frac))
                        }
                    }
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 11).padding(.top, 7).padding(.bottom, 7)
            .background(ZStack(alignment: .bottom) {
                if selected {
                    Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.42 : 0.65))
                        .matchedGeometryEffect(id: "planSrcPlate", in: planOverviewNS)
                    Rectangle().fill(theme.accent).frame(height: 1.5)
                        .matchedGeometryEffect(id: "planSrcRule", in: planOverviewNS)
                } else if hovered {
                    Rectangle().fill(theme.surfaceRaised.opacity(0.32))
                }
            })
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(cell.source.displayName) \(cell.remainingPercent.map { "\($0)%" } ?? "—")")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .pointingCursor("plan-src-\(cell.source.rawValue)") { inside in
                hoveredSource = inside ? cell.source : (hoveredSource == cell.source ? nil : hoveredSource)
            }
            .onTapGesture {
                guard selectedSource != cell.source else { return }
                CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled && !isStaticRender)
                onSelect(cell.source)
            }
        }
        .animation(anim, value: selectedSource)
        .onDisappear { hoveredSource = nil }
    }
}

struct OrbitalPlanDeck: View {
    let quota: OAuthUsage
    let geminiWeeklyLimits: [OAuthUsageLimit]
    let claudeWeeklyLimits: [OAuthUsageLimit]
    let hasGemini5h: Bool
    let hasClaude5h: Bool
    var gemini5hProjection: QuotaBurnProjection? = nil
    var claude5hProjection: QuotaBurnProjection? = nil
    var geminiWeeklyProjection: QuotaBurnProjection? = nil
    var claudeWeeklyProjection: QuotaBurnProjection? = nil
    var topologyDriver: ActiveTopologyDriver = .idle

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    var body: some View {
        let hasWeekly = !geminiWeeklyLimits.isEmpty || !claudeWeeklyLimits.isEmpty
        VStack(spacing: 0) {
            if hasGemini5h || hasClaude5h {
                HStack(spacing: 0) {
                    if hasGemini5h {
                        OrbitalQuotaDial(indexTag: "05.1", title: stripLeadingIndexPrefix(loc("planGeminiFamily")), codes: "CRB · ARG · NEO",
                                         usedPercent: quota.five_hour.displayPercent, resetAt: quota.fiveHourResetDate,
                                         windowDurationSeconds: QuotaPaceLogic.fiveHourWindowSeconds, dialSeed: 11,
                                         projection: gemini5hProjection, topologyDriver: topologyDriver)
                            .frame(maxWidth: .infinity)
                    }
                    if hasGemini5h && hasClaude5h { Rectangle().fill(theme.hairline.opacity(0.85)).frame(width: 1) }
                    if hasClaude5h {
                        OrbitalQuotaDial(indexTag: "05.2", title: stripLeadingIndexPrefix(loc("planClaudeFamily")), codes: "CLD · OTH",
                                         usedPercent: quota.seven_day.displayPercent, resetAt: quota.sevenDayResetDate,
                                         windowDurationSeconds: QuotaPaceLogic.fiveHourWindowSeconds, dialSeed: 29, useSecondaryAccent: true,
                                         projection: claude5hProjection, topologyDriver: topologyDriver)
                            .frame(maxWidth: .infinity)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                if hasWeekly { HairlineRule(showCrosshairs: true) }
            }
            if hasWeekly {
                let items: [PlanVernierItem] =
                    geminiWeeklyLimits.map {
                        PlanVernierItem(title: "GEMINI · 7D", usedPercent: $0.displayPercent, resetAt: $0.resetDate,
                                        windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: false, projection: geminiWeeklyProjection)
                    }
                    + claudeWeeklyLimits.map {
                        PlanVernierItem(title: "CLAUDE · 7D", usedPercent: $0.displayPercent, resetAt: $0.resetDate,
                                        windowDurationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, useSecondaryAccent: true, projection: claudeWeeklyProjection)
                    }
                PlanWeeklyVernierStrip(items: items, topologyDriver: topologyDriver)
            }
        }
    }
}

// MARK: - Single Swiss Drafting Protractor Gauge

struct OrbitalQuotaDial: View {
    let indexTag: String, title: String, codes: String, usedPercent: Int, resetAt: Date?, windowDurationSeconds: TimeInterval, dialSeed: Int
    var useSecondaryAccent: Bool = false
    var projection: QuotaBurnProjection? = nil
    var topologyDriver: ActiveTopologyDriver = .idle

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var isHovered = false

    var body: some View {
        let remaining = max(0, 100 - usedPercent), remFrac = max(0.0, min(1.0, Double(remaining) / 100.0))
        let dialAccent = quotaFamilyAccent(useSecondaryAccent: useSecondaryAccent, theme: theme)
        let status = quotaStatusColor(remaining: remaining, useSecondaryAccent: useSecondaryAccent, theme: theme)
        let pace = QuotaPaceLogic.compute(usedPercent: usedPercent, resetAt: resetAt, windowDurationSeconds: windowDurationSeconds, now: Date())
        let etaBadge = projection.flatMap {
            formatQuotaBurnETABadge(projection: $0, driver: topologyDriver, includeDays: false, includeTopology: true)
        }
        let helpTip = formatQuotaBurnTooltip(projection: projection, driver: topologyDriver, includeDays: false)
        let angles = InstrumentMath.orbitalGaugeAngles(remainingFraction: remFrac, paceExpectedRemainingFraction: pace?.expectedRemainingFraction, isOverPaceWarning: pace?.isOverPaceWarning == true)
        let artKey = TelemetryArtKey("orbitalDial",
                                     ints: [usedPercent, angles.paceAngle.map { Int(($0 / 0.04).rounded()) } ?? -999,
                                            pace?.isOverPaceWarning == true ? 1 : 0, dialSeed, useSecondaryAccent ? 1 : 0],
                                     theme: theme.cacheKey)

        VStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    monoText(indexTag, 8, weight: .semibold, color: dialAccent.opacity(0.9))
                    monoText(title, 8.5, weight: .medium, color: theme.inkPrimary, tracking: 0.6).lineLimit(1)
                }
                monoText(codes, 7.5, color: theme.inkMuted, tracking: 0.4).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack {
                CachedTelemetryArtwork(key: artKey, width: 152, height: 132) { protractorCanvas(remFrac: remFrac, angles: angles, statusColor: status) }
                    .allowsHitTesting(false)
                VStack(spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 1.5) {
                        monoText("%", 10, weight: .light, color: .clear).accessibilityHidden(true)
                        monoText("\(remaining)", remaining >= 100 ? 24 : 26, weight: .ultraLight, color: remaining < 30 ? status : theme.inkPrimary, tabular: true)
                            .contentTransition((isStaticRender || reduceMotion) ? .identity : .numericText())
                        monoText("%", 10, weight: .light, color: theme.inkSecondary)
                    }
                    monoText("LEFT", 7, color: theme.inkMuted, tracking: 1.0).padding(.leading, 1)
                }
                .offset(y: 7.5)
            }
            .frame(height: 132)

            HStack(spacing: 4) {
                monoText(resetAt.map { String(format: loc("planResetShortFmt"), formatQuotaResetDuration($0).uppercased()) } ?? loc("planWindow5h"),
                         8, color: theme.inkMuted, tabular: true).lineLimit(1)
                Spacer(minLength: 2)
                if let proj = projection, let eta = etaBadge {
                    DiamondTagBadge(text: eta, color: quotaBurnAlertColor(projection: proj, remaining: remaining, windowSec: windowDurationSeconds, theme: theme), tracking: 0)
                } else if let p = pace {
                    let s = formatSignedPaceDelta(p.paceDeltaPercent)
                    if p.isOverPaceWarning { DiamondTagBadge(text: "\(loc("paceFast")) \(s)", color: theme.signalAmber, tracking: 0) }
                    else { monoText("\(loc("paceSafe")) \(s)", 8, weight: .medium, color: theme.inkSecondary, tabular: true).lineLimit(1) }
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 10)
        .background(isHovered ? theme.surfaceRaised.opacity(theme.isDark ? 0.20 : 0.32) : Color.clear).contentShape(Rectangle())
        .help(helpTip)
        .onHover { inside in
            guard isHovered != inside else { return }
            isHovered = inside
            if inside {
                let warn = pace?.isOverPaceWarning == true || projection?.willExhaustBeforeReset == true || remaining < 30
                CraftEngine.shared.perform(warn ? .orbitalDeficitWarn : .orbitalDialInspect, enabled: hapticsEnabled)
            }
        }
        .onChange(of: isPanelVisible) { if !$0 { isHovered = false } }
        .onDisappear { isHovered = false }
    }

    private func protractorCanvas(remFrac: Double, angles: OrbitalGaugeAngles, statusColor: Color) -> some View {
        Canvas { context, size in
            drawProtractor(in: context, size: size, remFrac: remFrac, angles: angles, statusColor: statusColor)
        }
    }

    private func drawProtractor(in context: GraphicsContext, size: CGSize, remFrac: Double, angles: OrbitalGaugeAngles, statusColor: Color) {
        let cx = size.width * 0.5, cy = size.height * 0.556, center = CGPoint(x: cx, y: cy)
        let radius: CGFloat = 44.5, innerR: CGFloat = 34.5, tickInnerR: CGFloat = 49.0, majorOuterR: CGFloat = 56.2, crossR: CGFloat = 58.0

        var cross = Path()
        cross.addSegment(CGPoint(x: cx - crossR, y: cy), CGPoint(x: cx - innerR + 2, y: cy))
        cross.addSegment(CGPoint(x: cx + innerR - 2, y: cy), CGPoint(x: cx + crossR, y: cy))
        cross.addSegment(CGPoint(x: cx, y: cy - crossR), CGPoint(x: cx, y: cy - innerR + 2))
        cross.addSegment(CGPoint(x: cx, y: cy + innerR + 2.5), CGPoint(x: cx, y: cy + radius + 5))
        context.stroke(cross, with: .color(theme.hairline.opacity(0.55)), lineWidth: 0.5)

        if remFrac > 0.008 {
            drawProtractorWashAndStipple(in: context, center: center, innerR: innerR, radius: radius, remFrac: remFrac, angles: angles, statusColor: statusColor)
        }
        drawProtractorTicksAndLabels(in: context, center: center, tickInnerR: tickInnerR, majorOuterR: majorOuterR, remFrac: remFrac)
        drawProtractorArcsAndPace(in: context, center: center, innerR: innerR, radius: radius, majorOuterR: majorOuterR, remFrac: remFrac, angles: angles, statusColor: statusColor)
    }

    private func drawProtractorWashAndStipple(
        in context: GraphicsContext, center: CGPoint, innerR: CGFloat, radius: CGFloat,
        remFrac: Double, angles: OrbitalGaugeAngles, statusColor: Color
    ) {
        var wash = Path()
        wash.addArc(center: center, radius: (innerR + radius) * 0.5, startAngle: .radians(angles.startAngle), endAngle: .radians(angles.remainingEndAngle), clockwise: false)
        context.stroke(wash, with: .color(statusColor.opacity(theme.isDark ? 0.065 : 0.042)), style: StrokeStyle(lineWidth: radius - innerR - 1.5, lineCap: .butt))

        let rMin = innerR - 0.6, rMax = radius - 1.8
        let angStep: Double = (angles.endAngle - angles.startAngle) / 80.0
        let radStep: CGFloat = (rMax - rMin) / 5.0
        let radStepD = Double(radStep)
        var dots = Path()
        for ia in 0..<80 {
            if (Double(ia) + 0.5) / 80.0 > remFrac + 0.004 { break }
            let baseA = angles.startAngle + (Double(ia) + 0.5) * angStep
            for ir in 0..<5 {
                let h = stippleHash(ia, ir, dialSeed)
                let ja = Double(h & 0xFF) / 255.0 - 0.5
                let jr = Double((h >> 8) & 0xFF) / 255.0 - 0.5
                let ang = baseA + ja * angStep * 0.90
                let r = rMin + (CGFloat(ir) + 0.5) * radStep + CGFloat(jr * radStepD * 0.88)
                guard ang >= angles.startAngle + 0.004, ang <= angles.remainingEndAngle - 0.004, r >= rMin, r <= rMax else { continue }
                let rn = Double(max(0, min(1, (r - rMin) / max(1, rMax - rMin))))
                if Double((h >> 16) & 0x3FF) / 1023.0 < 0.14 + 0.72 * pow(rn, 1.35) {
                    let pt = CGPoint(x: center.x + CGFloat(cos(ang)) * r, y: center.y + CGFloat(sin(ang)) * r)
                    let dotSize: CGFloat = ((h >> 26) & 3 == 0) ? 1.15 : 0.95
                    dots.addRect(.centered(at: pt, size: dotSize))
                }
            }
        }
        context.fillIfNonEmpty(dots, color: statusColor.opacity(theme.isDark ? 0.44 : 0.36))
    }

    private func drawProtractorTicksAndLabels(in context: GraphicsContext, center: CGPoint, tickInnerR: CGFloat, majorOuterR: CGFloat, remFrac: Double) {
        var litMin = Path(), dimMin = Path(), litMaj = Path(), dimMaj = Path()
        for i in 0...60 {
            let f = Double(i) / 60.0, ang = InstrumentMath.orbitalAngleRad(fraction: f), isMaj = (i % 15 == 0)
            let r1: CGFloat = isMaj ? majorOuterR : ((i % 5 == 0) ? 54.3 : 52.5), lit = f <= remFrac + 0.001
            if isMaj {
                if lit { litMaj.addRadialSegment(center: center, angle: ang, r0: tickInnerR, r1: r1) }
                else { dimMaj.addRadialSegment(center: center, angle: ang, r0: tickInnerR, r1: r1) }
            } else {
                if lit { litMin.addRadialSegment(center: center, angle: ang, r0: tickInnerR, r1: r1) }
                else { dimMin.addRadialSegment(center: center, angle: ang, r0: tickInnerR, r1: r1) }
            }
        }
        let litCol = theme.inkPrimary.opacity(0.80), dimCol = theme.hairlineStrong.opacity(0.45)
        context.strokeIfNonEmpty(dimMin, color: dimCol, lineWidth: 0.65)
        context.strokeIfNonEmpty(litMin, color: litCol, lineWidth: 0.65)
        context.strokeIfNonEmpty(dimMaj, color: dimCol, lineWidth: 1.0)
        context.strokeIfNonEmpty(litMaj, color: litCol, lineWidth: 1.0)

        let sAng = InstrumentMath.orbitalAngleRad(fraction: 0), eAng = InstrumentMath.orbitalAngleRad(fraction: 1), scaleInk = theme.inkMuted.opacity(0.90)
        context.drawMono("0", size: 6.5, color: scaleInk, at: CGPoint(x: center.x + CGFloat(cos(sAng)) * 61.8, y: center.y + CGFloat(sin(sAng)) * 61.8 + 0.5), anchor: .trailing)
        context.drawMono("50", size: 6.5, color: scaleInk, at: CGPoint(x: center.x, y: center.y - 61.5), anchor: .bottom)
        context.drawMono("100", size: 6.5, color: scaleInk, at: CGPoint(x: center.x + CGFloat(cos(eAng)) * 61.8, y: center.y + CGFloat(sin(eAng)) * 61.8 + 0.5), anchor: .leading)
    }

    private func drawProtractorArcsAndPace(
        in context: GraphicsContext, center: CGPoint, innerR: CGFloat, radius: CGFloat, majorOuterR: CGFloat,
        remFrac: Double, angles: OrbitalGaugeAngles, statusColor: Color
    ) {
        let cx = center.x, cy = center.y
        var track = Path()
        track.addArc(center: center, radius: radius, startAngle: .radians(angles.startAngle), endAngle: .radians(angles.endAngle), clockwise: false)
        context.stroke(track, with: .color(theme.hairlineStrong.opacity(theme.isDark ? 0.30 : 0.26)), style: StrokeStyle(lineWidth: 2.8, lineCap: .butt))

        if let pAng = angles.paceAngle, pAng > angles.remainingEndAngle + 0.02 {
            let defCol = angles.isDeficit ? theme.signalAmber : theme.inkMuted, span = pAng - angles.remainingEndAngle, r0 = radius - 3.2, r1 = radius + 3.2
            var tint = Path(), hatch = Path(), box = Path()
            tint.addArc(center: center, radius: radius, startAngle: .radians(angles.remainingEndAngle), endAngle: .radians(pAng), clockwise: false)
            context.stroke(tint, with: .color(defCol.opacity(theme.isDark ? 0.13 : 0.10)), style: StrokeStyle(lineWidth: 6.4, lineCap: .butt))
            let count = max(2, Int(ceil(span / 0.065)))
            for h in 0...count {
                let a0 = angles.remainingEndAngle + (Double(h) / Double(count)) * span, a1 = min(pAng, a0 + 0.052)
                hatch.addSegment(CGPoint(x: cx + CGFloat(cos(a0)) * r0, y: cy + CGFloat(sin(a0)) * r0), CGPoint(x: cx + CGFloat(cos(a1)) * r1, y: cy + CGFloat(sin(a1)) * r1))
            }
            context.stroke(hatch, with: .color(defCol.opacity(0.70)), lineWidth: 0.72)
            box.addArc(center: center, radius: r1, startAngle: .radians(angles.remainingEndAngle), endAngle: .radians(pAng), clockwise: false)
            box.addLine(to: CGPoint(x: cx + CGFloat(cos(pAng)) * r0, y: cy + CGFloat(sin(pAng)) * r0))
            box.addArc(center: center, radius: r0, startAngle: .radians(pAng), endAngle: .radians(angles.remainingEndAngle), clockwise: true)
            box.closeSubpath()
            context.stroke(box, with: .color(defCol.opacity(0.42)), lineWidth: 0.55)
        }

        if remFrac > 0.004 {
            var rem = Path()
            rem.addArc(center: center, radius: radius, startAngle: .radians(angles.startAngle), endAngle: .radians(angles.remainingEndAngle), clockwise: false)
            if theme.isDark {
                context.stroke(rem, with: .color(statusColor.opacity(0.14)), style: StrokeStyle(lineWidth: 7.6, lineCap: .butt))
                context.stroke(rem, with: .color(statusColor.opacity(0.28)), style: StrokeStyle(lineWidth: 4.5, lineCap: .butt))
            }
            context.stroke(rem, with: .color(statusColor), style: StrokeStyle(lineWidth: 2.8, lineCap: .butt))
            context.strokeRadial(center: center, angle: angles.remainingEndAngle, r0: radius - 3.6, r1: radius + 3.6, color: statusColor, lineWidth: 0.9)
        }

        var innerTrack = Path()
        innerTrack.addArc(center: center, radius: innerR, startAngle: .radians(angles.startAngle), endAngle: .radians(angles.endAngle), clockwise: false)
        context.strokeIfNonEmpty(innerTrack, color: theme.hairline.opacity(0.9), lineWidth: 0.8, dash: [2, 2.5])

        if let pAng = angles.paceAngle {
            let pCol = angles.isDeficit ? theme.signalAmber : theme.inkSecondary, rTip = majorOuterR + 1.2, ca = CGFloat(cos(pAng)), sa = CGFloat(sin(pAng))
            var elapsed = Path(), ray = Path()
            elapsed.addArc(center: center, radius: innerR, startAngle: .radians(angles.startAngle), endAngle: .radians(pAng), clockwise: false)
            context.stroke(elapsed, with: .color(pCol.opacity(0.75)), lineWidth: 0.95)
            ray.addRadialSegment(center: center, angle: pAng, r0: innerR - 2.5, r1: rTip - 2.8)
            let ax = cx + ca * radius, ay = cy + sa * radius
            ray.addSegment(CGPoint(x: ax + sa * 2.2, y: ay - ca * 2.2), CGPoint(x: ax - sa * 2.2, y: ay + ca * 2.2))
            context.stroke(ray, with: .color(pCol), lineWidth: 0.95)
            let tip = CGPoint(x: cx + ca * rTip, y: cy + sa * rTip)
            context.strokeReticle(at: tip, radius: 3.2, arm: 1.5, color: pCol.opacity(0.92), lineWidth: 0.75)
            context.fillRect(.centered(at: tip, size: 2.4), color: pCol)
        }
    }
}

// MARK: - 48-Line Swiss Caliper Vernier Bar

private struct DraftingVernierCanvas: View, Equatable {
    let fraction: CGFloat, litColor: Color, paceMarkerFraction: CGFloat?, paceMarkerColor: Color, isOverPace: Bool, ticks: Int, barSeed: Int, theme: AGYTheme

    var body: some View {
        let clamped = max(0, min(1, fraction))
        Canvas { ctx, size in
            let topPad: CGFloat = 5.0, barBottom = size.height - 0.6, usableH = max(4, barBottom - topPad), splitX = clamped * size.width
            if splitX < size.width - 1.5 {
                let defEnd = paceMarkerFraction.flatMap { $0 > clamped + 0.01 ? min(size.width, $0 * size.width) : nil }
                var consumed = Path(), deficit = Path()
                for ix in max(0, Int(floor(splitX / 2.5)))...Int(ceil(size.width / 2.5)) {
                    for iy in 0...max(1, Int((usableH - 1.5) / 2.2)) {
                        let h = stippleHash(ix, iy, barSeed)
                        let px = CGFloat(ix) * 2.5 + (CGFloat(h & 0xFF) / 255.0 - 0.5) * 1.9
                        let py = topPad + 1.0 + CGFloat(iy) * 2.2 + (CGFloat((h >> 8) & 0xFF) / 255.0 - 0.5) * 1.7
                        guard px >= splitX + 0.5, px <= size.width - 0.5, py >= topPad + 0.8, py <= barBottom - 0.8 else { continue }
                        let inDef = defEnd.map { px <= $0 } ?? false
                        if ((h >> 16) & 0x3FF) < (inDef ? 560 : 340) {
                            let r = CGRect.centered(at: CGPoint(x: px, y: py), size: 0.9)
                            if inDef { deficit.addRect(r) } else { consumed.addRect(r) }
                        }
                    }
                }
                ctx.fillIfNonEmpty(consumed, color: theme.inkMuted.opacity(theme.isDark ? 0.30 : 0.24))
                ctx.fillIfNonEmpty(deficit, color: (isOverPace ? paceMarkerColor : theme.inkSecondary).opacity(theme.isDark ? 0.44 : 0.34))
            }
            ctx.fillRect(CGRect(x: 0, y: barBottom, width: size.width, height: 0.6), color: theme.hairlineStrong.opacity(theme.isDark ? 0.50 : 0.45))
            ctx.drawVernierTicksAndPace(size: size, fraction: clamped, ticks: ticks, topPad: topPad, barBottom: barBottom,
                                        litColor: litColor, dimColor: theme.hairlineStrong.opacity(theme.isDark ? 0.42 : 0.36),
                                        paceMarkerFraction: paceMarkerFraction, paceColor: paceMarkerColor, caliperStyle: true)
        }
    }
}
