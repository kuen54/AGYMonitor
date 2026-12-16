import SwiftUI
import AppKit

// Time Tab Instrument Visualization 1A:
// PolarChronometerWeekChart — 24h concentric Mon–Sun polar chronometer + 00:00 Meridian Gate + click-to-pin ledger.

// MARK: - Memoization Cache

private enum PolarWeekArcsCache {
    private static let lru = ThreadSafeLRU<TimeDigestCacheKey, [PolarArc]>(maxEntries: 8)
    static func arcsAndDigest(dayKeys: [String], days: [String: DayTimeUsage], monthPrefix: String) -> (arcs: [PolarArc], digest: Int) {
        var total = 0, count = 0, acc: UInt64 = 14695981039346656037
        for k in dayKeys {
            fnvMix(&acc, k)
            if let d = days[k] {
                total += d.totalSeconds
                count += d.intervals.count
                for iv in d.intervals {
                    fnvMix(&acc, iv.startSec)
                    fnvMix(&acc, iv.endSec)
                    if let m = iv.model { fnvMix(&acc, m) }
                }
            }
        }
        let digest = Int(truncatingIfNeeded: acc)
        let arcs = lru.getOrBuild(TimeDigestCacheKey(ints: [total, count, digest], strings: [monthPrefix] + dayKeys)) {
            InstrumentMath.buildPolarWeekArcs(dayKeys: dayKeys, days: days, monthPrefix: monthPrefix, minAngularSeconds: 420)
        }
        return (arcs, digest)
    }
}

// MARK: - Polar CGContext Primitives & Bezel Drawers (Also Used by Views_Specimen)

@inline(__always)
private func cgAddRadialSegment(_ path: CGMutablePath, center c: CGPoint, angle: Double, r0: CGFloat, r1: CGFloat) {
    let ca = CGFloat(cos(angle)), sa = CGFloat(sin(angle))
    cgAddSegment(path, CGPoint(x: c.x + ca * r0, y: c.y + sa * r0), CGPoint(x: c.x + ca * r1, y: c.y + sa * r1))
}

@inline(__always)
private func cgAddArcSegment(_ path: CGMutablePath, center c: CGPoint, radius r: CGFloat, start: Double, end: Double) {
    path.move(to: CGPoint(x: c.x + CGFloat(cos(start)) * r, y: c.y + CGFloat(sin(start)) * r))
    path.addArc(center: c, radius: r, startAngle: CGFloat(start), endAngle: CGFloat(end), clockwise: false)
}

private func cgAddDiamond(_ path: CGMutablePath, at p: CGPoint, radius r: CGFloat) {
    path.move(to: CGPoint(x: p.x, y: p.y - r))
    path.addLine(to: CGPoint(x: p.x + r, y: p.y))
    path.addLine(to: CGPoint(x: p.x, y: p.y + r))
    path.addLine(to: CGPoint(x: p.x - r, y: p.y))
    path.closeSubpath()
}

private func cgStrokeRadial(_ ctx: CGContext, center: CGPoint, angle: Double, r0: CGFloat, r1: CGFloat, color: CGColor, lineWidth: CGFloat = 1, dash: [CGFloat] = []) {
    let ca = CGFloat(cos(angle)), sa = CGFloat(sin(angle))
    cgStrokeLine(ctx, CGPoint(x: center.x + ca * r0, y: center.y + sa * r0), CGPoint(x: center.x + ca * r1, y: center.y + sa * r1), color: color, lineWidth: lineWidth, dash: dash)
}

func drawPolarBezel(in ctx: inout GraphicsContext, center: CGPoint, bezelR: CGFloat, compassR: CGFloat, hubR: CGFloat, detailed: Bool, theme: AGYTheme) {
    var cardSpokes = Path(), octSpokes = Path()
    for h in (detailed ? [6, 12, 18] : [0, 6, 12, 18]) { cardSpokes.addRadialSegment(center: center, angle: InstrumentMath.polarAngle(secondsOfDay: h * 3600), r0: hubR, r1: bezelR) }
    for h in [3, 9, 15, 21] { octSpokes.addRadialSegment(center: center, angle: InstrumentMath.polarAngle(secondsOfDay: h * 3600), r0: hubR, r1: bezelR) }
    ctx.strokeIfNonEmpty(octSpokes, color: theme.hairline.opacity(detailed ? 0.34 : 0.42), lineWidth: detailed ? 0.5 : 0.55, dash: detailed ? [1.5, 3.0] : [2, 3])
    ctx.stroke(cardSpokes, with: .color(theme.hairlineStrong.opacity(detailed ? (theme.isDark ? 0.36 : 0.30) : 0.45)), lineWidth: detailed ? 0.6 : 0.65)
    ctx.strokeCircle(at: center, radius: compassR, color: theme.hairline.opacity(detailed ? 0.42 : 0.45), lineWidth: detailed ? 0.45 : 0.5)
    ctx.strokeCircle(at: center, radius: bezelR, color: theme.hairlineStrong.opacity(detailed ? 0.88 : 0.85), lineWidth: detailed ? 0.75 : 0.85)
    func cardinalColor(_ h: Int) -> Color { h == 0 ? theme.accent : (h == 6 ? theme.accentQuaternary : (h == 12 ? theme.accentTertiary : theme.accentSecondary)) }

    var cardT = Path(), octT = Path(), minT = Path()
    for h in 0..<24 {
        let ang = InstrumentMath.polarAngle(secondsOfDay: h * 3600), isC = (h % 6 == 0), isO = detailed && (h % 3 == 0 && !isC)
        let r0 = bezelR - (isC ? (detailed && h == 0 ? 2.4 : (detailed ? 4.4 : 4.2)) : (isO ? 3.0 : (detailed ? 1.7 : 2.0)))
        let r1 = bezelR + (isC ? (detailed ? 2.8 : 3.2) : (isO ? 1.8 : (detailed ? 0.9 : 1.2)))
        if detailed && isC && theme.isMultiColorSpectrum { ctx.strokeRadial(center: center, angle: ang, r0: r0, r1: r1, color: cardinalColor(h).opacity(0.86), lineWidth: 1.05) }
        else if isC { cardT.addRadialSegment(center: center, angle: ang, r0: r0, r1: r1) }
        else if isO { octT.addRadialSegment(center: center, angle: ang, r0: r0, r1: r1) }
        else { minT.addRadialSegment(center: center, angle: ang, r0: r0, r1: r1) }
    }
    ctx.stroke(minT, with: .color(theme.hairlineStrong.opacity(detailed ? 0.78 : 0.65)), lineWidth: 0.55)
    ctx.strokeIfNonEmpty(octT, color: theme.inkSecondary.opacity(0.74), lineWidth: 0.7)
    ctx.strokeIfNonEmpty(cardT, color: theme.inkPrimary.opacity(detailed ? 0.78 : 0.80), lineWidth: detailed ? 0.95 : 1.0)
    if detailed {
        var dots = Path()
        for step in 0..<72 where step % 9 != 0 {
            let ang = -Double.pi * 0.5 + (Double(step) / 72.0) * 2.0 * Double.pi
            dots.addRect(.centered(at: CGPoint(x: center.x + CGFloat(cos(ang)) * compassR, y: center.y + CGFloat(sin(ang)) * compassR), size: 0.9))
        }
        ctx.fill(dots, with: .color(theme.inkMuted.opacity(0.46)))
    }
    let labelR = bezelR + (detailed ? 11.8 : 12.0)
    for h in stride(from: 0, to: 24, by: detailed ? 3 : 6) {
        let ang = InstrumentMath.polarAngle(secondsOfDay: h * 3600), isP = (h % 6 == 0)
        let col = detailed ? (isP ? (theme.isMultiColorSpectrum ? cardinalColor(h).opacity(0.90) : theme.inkPrimary.opacity(0.84)) : theme.inkMuted.opacity(0.84)) : theme.inkSecondary
        ctx.drawMono(String(format: "%02d", h), size: detailed ? (isP ? 7.6 : 6.5) : 8.0, weight: isP ? .semibold : .regular, color: col,
                     at: CGPoint(x: center.x + CGFloat(cos(ang)) * labelR, y: center.y + CGFloat(sin(ang)) * labelR))
    }
}

func drawCGPolarBezel(in ctx: CGContext, center: CGPoint, bezelR: CGFloat, compassR: CGFloat, hubR: CGFloat, theme: AGYTheme) {
    let isDark = theme.isDark
    let cardSpokes = CGMutablePath(), octSpokes = CGMutablePath()
    for h in [6, 12, 18] { cgAddRadialSegment(cardSpokes, center: center, angle: InstrumentMath.polarAngle(secondsOfDay: h * 3600), r0: hubR, r1: bezelR) }
    for h in [3, 9, 15, 21] { cgAddRadialSegment(octSpokes, center: center, angle: InstrumentMath.polarAngle(secondsOfDay: h * 3600), r0: hubR, r1: bezelR) }
    cgStrokePath(ctx, octSpokes, color: resolveCGColor(theme.hairline.opacity(0.34), isDark: isDark), lineWidth: 0.5, dash: [1.5, 3.0])
    cgStrokePath(ctx, cardSpokes, color: resolveCGColor(theme.hairlineStrong.opacity(isDark ? 0.36 : 0.30), isDark: isDark), lineWidth: 0.6)

    ctx.setStrokeColor(resolveCGColor(theme.hairline.opacity(0.42), isDark: isDark))
    ctx.setLineWidth(0.45)
    ctx.strokeEllipse(in: .centered(at: center, radius: compassR))
    ctx.setStrokeColor(resolveCGColor(theme.hairlineStrong.opacity(0.88), isDark: isDark))
    ctx.setLineWidth(0.75)
    ctx.strokeEllipse(in: .centered(at: center, radius: bezelR))

    func cardinalColor(_ h: Int) -> Color { h == 0 ? theme.accent : (h == 6 ? theme.accentQuaternary : (h == 12 ? theme.accentTertiary : theme.accentSecondary)) }
    let cardT = CGMutablePath(), octT = CGMutablePath(), minT = CGMutablePath()
    for h in 0..<24 {
        let ang = InstrumentMath.polarAngle(secondsOfDay: h * 3600), isC = (h % 6 == 0), isO = (h % 3 == 0 && !isC)
        let r0 = bezelR - (isC ? (h == 0 ? 2.4 : 4.4) : (isO ? 3.0 : 1.7))
        let r1 = bezelR + (isC ? 2.8 : (isO ? 1.8 : 0.9))
        if isC && theme.isMultiColorSpectrum {
            cgStrokeRadial(ctx, center: center, angle: ang, r0: r0, r1: r1, color: resolveCGColor(cardinalColor(h).opacity(0.86), isDark: isDark), lineWidth: 1.05)
        } else if isC { cgAddRadialSegment(cardT, center: center, angle: ang, r0: r0, r1: r1) }
        else if isO { cgAddRadialSegment(octT, center: center, angle: ang, r0: r0, r1: r1) }
        else { cgAddRadialSegment(minT, center: center, angle: ang, r0: r0, r1: r1) }
    }
    cgStrokePath(ctx, minT, color: resolveCGColor(theme.hairlineStrong.opacity(0.78), isDark: isDark), lineWidth: 0.55)
    cgStrokePath(ctx, octT, color: resolveCGColor(theme.inkSecondary.opacity(0.74), isDark: isDark), lineWidth: 0.7)
    cgStrokePath(ctx, cardT, color: resolveCGColor(theme.inkPrimary.opacity(0.78), isDark: isDark), lineWidth: 0.95)

    var dotRects: [CGRect] = []
    dotRects.reserveCapacity(64)
    for step in 0..<72 where step % 9 != 0 {
        let ang = -Double.pi * 0.5 + (Double(step) / 72.0) * 2.0 * Double.pi
        dotRects.append(.centered(at: CGPoint(x: center.x + CGFloat(cos(ang)) * compassR, y: center.y + CGFloat(sin(ang)) * compassR), size: 0.9))
    }
    if !dotRects.isEmpty {
        ctx.setFillColor(resolveCGColor(theme.inkMuted.opacity(0.46), isDark: isDark))
        ctx.fill(dotRects)
    }

    let labelR = bezelR + 11.8
    for h in stride(from: 0, to: 24, by: 3) {
        let ang = InstrumentMath.polarAngle(secondsOfDay: h * 3600), isP = (h % 6 == 0)
        let col = isP ? (theme.isMultiColorSpectrum ? cardinalColor(h).opacity(0.90) : theme.inkPrimary.opacity(0.84)) : theme.inkMuted.opacity(0.84)
        drawCGMonoText(
            in: ctx,
            text: String(format: "%02d", h),
            size: isP ? 7.6 : 6.5,
            weight: isP ? .semibold : .regular,
            color: resolveCGColor(col, isDark: isDark),
            at: CGPoint(x: center.x + CGFloat(cos(ang)) * labelR, y: center.y + CGFloat(sin(ang)) * labelR),
            anchor: .center
        )
    }
}

// MARK: - 24h Polar Chronometer (Week 1A)

@MainActor private let polarSweepArtworkCache = TelemetryArtworkCache(maxEntries: 2, observeMemoryPressure: false)

private enum PolarChronometerGeom {
    static let dialHeight: CGFloat = 236
    static let outerRadius: CGFloat = 82
    static let ringStep: CGFloat = 7.4
    static let weekendGap: CGFloat = 3.2
    static let gateHalfW: CGFloat = 6.8
    static let railOffset: CGFloat = 2.0
    static let bezelR: CGFloat = outerRadius + 7.5
    static let compassR: CGFloat = bezelR + 4.4
    static let labelR: CGFloat = bezelR + 11.8
    static let hubR: CGFloat = ringR(6) - 6.8
    static let sepR: CGFloat = (ringR(4) + ringR(5)) * 0.5 + 0.4

    static func ringR(_ idx: Int) -> CGFloat {
        CGFloat(InstrumentMath.polarRingRadius(dayIndex: idx, outerRadius: Double(outerRadius), ringStep: Double(ringStep), weekendGap: Double(weekendGap)))
    }
}

private struct PolarArcBatch {
    var main = Path(), rail = Path(), ticks = Path()
    mutating func append(center: CGPoint, radius r: CGFloat, start: Double, end: Double, railOffset: CGFloat) {
        main.addArcSegment(center: center, radius: r, start: start, end: end)
        rail.addArcSegment(center: center, radius: r + railOffset, start: start, end: end)
        for a in [start, end] { ticks.addRadialSegment(center: center, angle: a, r0: r - 1.4, r1: r + railOffset + 0.35) }
        if end - start > 0.068 * 1.4 {
            var a = start + 0.068
            while a < end - 0.068 * 0.55 {
                ticks.addRadialSegment(center: center, angle: a, r0: r - 0.85, r1: r + railOffset)
                a += 0.068
            }
        }
    }
    func stroke(in ctx: GraphicsContext, mainColor: Color, mainW: CGFloat, railColor: Color, railW: CGFloat, ticksColor: Color, ticksW: CGFloat, glowColor: Color? = nil, glowW: CGFloat = 0) {
        guard !main.isEmpty else { return }
        if let gc = glowColor { ctx.stroke(main, with: .color(gc), style: StrokeStyle(lineWidth: glowW, lineCap: .butt)) }
        ctx.stroke(main, with: .color(mainColor), style: StrokeStyle(lineWidth: mainW, lineCap: .butt))
        ctx.strokeIfNonEmpty(rail, color: railColor, lineWidth: railW)
        ctx.strokeIfNonEmpty(ticks, color: ticksColor, lineWidth: ticksW)
    }
}

private struct CGPolarArcBatch {
    let main = CGMutablePath(), rail = CGMutablePath(), ticks = CGMutablePath()
    func append(center: CGPoint, radius r: CGFloat, start: Double, end: Double, railOffset: CGFloat) {
        cgAddArcSegment(main, center: center, radius: r, start: start, end: end)
        cgAddArcSegment(rail, center: center, radius: r + railOffset, start: start, end: end)
        for a in [start, end] { cgAddRadialSegment(ticks, center: center, angle: a, r0: r - 1.4, r1: r + railOffset + 0.35) }
        if end - start > 0.068 * 1.4 {
            var a = start + 0.068
            while a < end - 0.068 * 0.55 {
                cgAddRadialSegment(ticks, center: center, angle: a, r0: r - 0.85, r1: r + railOffset)
                a += 0.068
            }
        }
    }
    func stroke(in ctx: CGContext, isDark: Bool, mainColor: Color, mainW: CGFloat, railColor: Color, railW: CGFloat, ticksColor: Color, ticksW: CGFloat, glowColor: Color? = nil, glowW: CGFloat = 0) {
        guard !main.isEmpty else { return }
        if let gc = glowColor { cgStrokePath(ctx, main, color: resolveCGColor(gc, isDark: isDark), lineWidth: glowW, lineCap: .butt) }
        cgStrokePath(ctx, main, color: resolveCGColor(mainColor, isDark: isDark), lineWidth: mainW, lineCap: .butt)
        cgStrokePath(ctx, rail, color: resolveCGColor(railColor, isDark: isDark), lineWidth: railW)
        cgStrokePath(ctx, ticks, color: resolveCGColor(ticksColor, isDark: isDark), lineWidth: ticksW)
    }
}

private struct PolarChronometerData: Equatable {
    let dayKeys: [String]
    let todayKey: String
    let todayIndex: Int?
    let weekTotal: Int
    let avgTotal: Int
    let longestSec: Int
    let arcs: [PolarArc]
    let arcsDigest: Int
    let peakArc: PolarArc?
    let dayTotals: [Int]
    let weekRangeLabel: String
    let canDecrement: Bool
    let canIncrement: Bool

    var showsToday: Bool { todayIndex != nil }

    static func build(
        viewingYear: Int,
        viewingMonth: Int,
        resolvedWeekMonday: Date?,
        timeData: TimeData,
        todayKey: String = AppDate.dayKey(Date())
    ) -> PolarChronometerData {
        let prefix = String(format: "%04d-%02d-", viewingYear, viewingMonth)
        let weeks = TimeLogic.weeksOfMonth(year: viewingYear, month: viewingMonth)
        let selIdx = resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) }
        let dayKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        let rendered = TimeLogic.renderedDayKeys(dayKeys, monthPrefix: prefix, days: timeData.days)
        let weekTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: rendered)
        let avgDivisor = TimeLogic.avgDivisor(dayKeys: dayKeys, todayKey: todayKey, renderedCount: rendered.count)
        let avgTotal = weekTotal / avgDivisor
        let longestSec = TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: rendered)
        let cached = PolarWeekArcsCache.arcsAndDigest(dayKeys: dayKeys, days: timeData.days, monthPrefix: prefix)
        let peakArc = InstrumentMath.peakPolarArc(in: cached.arcs)
        let dayTotals = dayKeys.map { timeData.days[$0]?.totalSeconds ?? 0 }
        let weekRangeLabel = "\(shortMonthDay(dayKeys.first ?? "")) – \(shortMonthDay(dayKeys.last ?? ""))"
        return PolarChronometerData(
            dayKeys: dayKeys,
            todayKey: todayKey,
            todayIndex: dayKeys.firstIndex(of: todayKey),
            weekTotal: weekTotal,
            avgTotal: avgTotal,
            longestSec: longestSec,
            arcs: cached.arcs,
            arcsDigest: cached.digest,
            peakArc: peakArc,
            dayTotals: dayTotals,
            weekRangeLabel: weekRangeLabel,
            canDecrement: (selIdx ?? 0) > 0,
            canIncrement: selIdx.map { $0 < weeks.count - 1 } ?? false
        )
    }
}

@MainActor
private final class PolarChronometerHoverModel: ObservableObject {
    @Published private(set) var inspection = PolarChronometerInspectionState()
    private var dialCursorActive = false

    struct ResolvedFocus: Equatable {
        let hoveredArc: PolarArc?
        let hoveredDayKey: String?
        let pinnedDayKey: String?
        let effectiveDayKey: String?
        var hasAnyFocus: Bool { hoveredArc != nil || hoveredDayKey != nil || pinnedDayKey != nil }
    }

    func resolvedFocus(dayKeys: [String], validArcs: [PolarArc]) -> ResolvedFocus {
        let inScope = inspection.scopeDayKeys.isEmpty || inspection.scopeDayKeys == dayKeys
        guard inScope else { return ResolvedFocus(hoveredArc: nil, hoveredDayKey: nil, pinnedDayKey: nil, effectiveDayKey: nil) }
        let hoveredArc = inspection.hoveredArc.flatMap { validArcs.contains($0) ? $0 : nil }
        let hoveredDayKey = inspection.hoveredDayKey
        let pinnedDayKey = inspection.pinnedDayKey
        let effectiveDayKey: String? = inspection.hoveredArc.map { validArcs.contains($0) ? $0.dayKey : pinnedDayKey } ?? inspection.effectiveDayKey
        return ResolvedFocus(hoveredArc: hoveredArc, hoveredDayKey: hoveredDayKey, pinnedDayKey: pinnedDayKey, effectiveDayKey: effectiveDayKey)
    }

    func releaseAllCursors() {
        if dialCursorActive {
            dialCursorActive = false
            PointingCursorCoordinator.shared.setPointing(false, token: "polar-dial-arc")
        }
        for i in 0..<7 { PointingCursorCoordinator.shared.setPointing(false, token: "polar-ledger-\(i)") }
    }

    func reconcile(dayKeys: [String], validArcs: [PolarArc]) {
        var next = inspection
        let scopeChanged = next.reconcile(dayKeys: dayKeys, validArcs: validArcs)
        if scopeChanged { releaseAllCursors() }
        if next != inspection { inspection = next }
    }

    func updateDialHover(hit: PolarArc?, dayKeys: [String], validArcs: [PolarArc], hapticsEnabled: Bool) {
        let wantCursor = (hit != nil)
        if wantCursor != dialCursorActive {
            dialCursorActive = wantCursor
            PointingCursorCoordinator.shared.setPointing(wantCursor, token: "polar-dial-arc")
        }
        if inspection.scopeDayKeys == dayKeys {
            if let hit {
                if inspection.hover == .arc(hit) { return }
            } else if inspection.hoveredArc == nil {
                return
            }
        }
        var next = inspection
        let scopeChanged = next.reconcile(dayKeys: dayKeys, validArcs: validArcs)
        if scopeChanged {
            for i in 0..<7 { PointingCursorCoordinator.shared.setPointing(false, token: "polar-ledger-\(i)") }
        }
        let prevArc = next.hoveredArc
        if prevArc != hit {
            if let nextIdx = hit?.dayIndex, nextIdx != prevArc?.dayIndex {
                CraftEngine.shared.perform(.chronometerCrown, enabled: hapticsEnabled)
            }
            next.setHoveredArc(hit)
        }
        if next != inspection { inspection = next }
    }

    func endDialHover() {
        if dialCursorActive {
            dialCursorActive = false
            PointingCursorCoordinator.shared.setPointing(false, token: "polar-dial-arc")
        }
        guard inspection.hoveredArc != nil else { return }
        var next = inspection
        next.setHoveredArc(nil)
        if next != inspection { inspection = next }
    }

    func tapDial(dayKeys: [String], validArcs: [PolarArc], hapticsEnabled: Bool) {
        var next = inspection
        next.reconcile(dayKeys: dayKeys, validArcs: validArcs)
        if let pinned = next.tapDial() {
            CraftEngine.shared.perform(pinned ? .chronometerPin : .chronometerUnpin, enabled: hapticsEnabled)
        }
        if next != inspection { inspection = next }
    }

    func setLedgerHover(dayKey: String, inside: Bool, dayKeys: [String], validArcs: [PolarArc], hapticsEnabled: Bool) {
        if inspection.scopeDayKeys == dayKeys {
            if inside {
                if inspection.hover == .day(dayKey) { return }
            } else if inspection.hover != .day(dayKey) {
                return
            }
        }
        var next = inspection
        next.reconcile(dayKeys: dayKeys, validArcs: validArcs)
        let prev = next.hoveredDayKey
        next.setHoveredDay(dayKey, inside: inside)
        if inside && next.hoveredDayKey == dayKey && prev != dayKey {
            CraftEngine.shared.perform(.chronometerCrown, enabled: hapticsEnabled)
        }
        if next != inspection { inspection = next }
    }

    func toggleLedgerPin(dayKey: String, dayKeys: [String], validArcs: [PolarArc], hapticsEnabled: Bool) {
        var next = inspection
        next.reconcile(dayKeys: dayKeys, validArcs: validArcs)
        CraftEngine.shared.perform(next.togglePin(dayKey: dayKey) ? .chronometerPin : .chronometerUnpin, enabled: hapticsEnabled)
        if next != inspection { inspection = next }
    }

    func resetAll() {
        releaseAllCursors()
        guard inspection.hasAnyFocus else { return }
        var next = inspection
        next.reset()
        if next != inspection { inspection = next }
    }
}

/// Inert lifetime box owned via `@StateObject` so hover/pin updates never invalidate outer PolarChronometer body.
@MainActor
private final class PolarChronometerHoverBox: ObservableObject {
    let model = PolarChronometerHoverModel()
}

struct PolarChronometerWeekChart: View {
    @ObservedObject var store: UsageStore
    let timeData: TimeData

    @StateObject private var hoverBox = PolarChronometerHoverBox()

    var body: some View {
        let data = PolarChronometerData.build(
            viewingYear: store.viewingYear,
            viewingMonth: store.viewingMonth,
            resolvedWeekMonday: store.resolvedWeekMonday,
            timeData: timeData,
            todayKey: store.currentCalendarIdentity().localDayKey
        )
        let scopeResetKey = "\(store.dataSources.usageFilter.rawValue)|\(store.dataSources.effectiveUsageSourcesMask)|\(store.deviceScopeRevision)"
        PolarChronometerPlate(
            data: data,
            scopeResetKey: scopeResetKey,
            hoverBox: hoverBox,
            onDecrement: { store.navigateTimeWeek(offset: -1) },
            onIncrement: { store.navigateTimeWeek(offset: 1) }
        )
        .equatable()
    }
}

private struct PolarChronometerPlate: View, Equatable {
    let data: PolarChronometerData
    let scopeResetKey: String
    let hoverBox: PolarChronometerHoverBox
    let onDecrement: () -> Void
    let onIncrement: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion

    static func == (lhs: PolarChronometerPlate, rhs: PolarChronometerPlate) -> Bool {
        lhs.data == rhs.data && lhs.scopeResetKey == rhs.scopeResetKey && lhs.hoverBox === rhs.hoverBox
    }

    var body: some View {
        let symbols = mondayFirstWeekdaySymbols(loc)
        let currentTheme = theme
        let bezelKey = TelemetryArtKey(
            "polarBezelCG",
            ints: [Int((PolarChronometerGeom.outerRadius * 10).rounded()), Int((PolarChronometerGeom.hubR * 10).rounded())],
            theme: currentTheme.cacheKey
        )

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeWeekTotal"), TimeLogic.formatDurationShort(data.weekTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(data.avgTotal)),
                (loc("timeLongest"), TimeLogic.formatDurationShort(data.longestSec)),
            ])
            VStack(spacing: 6) {
                PlateHeaderRow(index: "03.1", title: loc("polarClockTitle")) {
                    TelemetryStepper(
                        label: data.weekRangeLabel,
                        canDecrement: data.canDecrement,
                        canIncrement: data.canIncrement,
                        onDecrement: onDecrement,
                        onIncrement: onIncrement
                    )
                }
                GeometryReader { geo in
                    ZStack {
                        CachedCGTelemetryArtwork(
                            key: bezelKey,
                            width: PolarChronometerGeom.dialHeight,
                            height: PolarChronometerGeom.dialHeight
                        ) { ctx, size in
                            drawCGPolarBezel(
                                in: ctx,
                                center: CGPoint(x: size.width * 0.5, y: size.height * 0.5),
                                bezelR: PolarChronometerGeom.bezelR,
                                compassR: PolarChronometerGeom.compassR,
                                hubR: PolarChronometerGeom.hubR,
                                theme: currentTheme
                            )
                        }
                        .allowsHitTesting(false)

                        if TelemetryAnimationGate.shouldAnimate(active: data.showsToday, panelVisible: isPanelVisible, reduceMotion: reduceMotion, staticRender: isStaticRender) {
                            TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 30.0)) {
                                polarSweepLayer(now: $0.date, showsToday: true, theme: currentTheme)
                            }
                        } else {
                            polarSweepLayer(now: Date(), showsToday: data.showsToday, theme: currentTheme)
                        }

                        PolarDialInteractiveLayer(
                            data: data,
                            symbols: symbols,
                            stageSize: geo.size,
                            hoverModel: hoverBox.model
                        )
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(maxWidth: .infinity).frame(height: PolarChronometerGeom.dialHeight)

                PolarChronometerReadoutRow(
                    data: data,
                    symbols: symbols,
                    hoverModel: hoverBox.model
                )
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 7)

            HairlineRule(showCrosshairs: false)
            PolarChronometerLedgerStrip(
                data: data,
                symbols: symbols,
                hoverModel: hoverBox.model
            )
            HairlineRule(showCrosshairs: false)
            SpecimenColophon(note: "* Concentric 24-hour chronometer · 00:00 meridian index (01 Mon outer → 07 Sun inner)", figure: "FIG. 03")
        }
        .onAppear { hoverBox.model.reconcile(dayKeys: data.dayKeys, validArcs: data.arcs) }
        .onChange(of: scopeResetKey) { _ in hoverBox.model.resetAll() }
        .onChange(of: data.dayKeys) { hoverBox.model.reconcile(dayKeys: $0, validArcs: data.arcs) }
        .onChange(of: data.arcs) { hoverBox.model.reconcile(dayKeys: data.dayKeys, validArcs: $0) }
        .onChange(of: isPanelVisible) { if !$0 { hoverBox.model.resetAll() } }
        .onDisappear { hoverBox.model.resetAll() }
    }

    private func polarSweepLayer(now: Date, showsToday: Bool, theme: AGYTheme) -> some View {
        let c = AppDate.gregorian.dateComponents([.hour, .minute], from: now), nowMin = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let nowSec = nowMin * 60, nowAng = InstrumentMath.polarAngle(secondsOfDay: nowSec)
        let hubR = PolarChronometerGeom.hubR, bezelR = PolarChronometerGeom.bezelR
        let key = TelemetryArtKey("polarSweepCG", ints: [nowMin, showsToday ? 1 : 0, Int((hubR * 10).rounded())], theme: theme.cacheKey)
        return CachedCGTelemetryArtwork(
            key: key,
            width: PolarChronometerGeom.dialHeight,
            height: PolarChronometerGeom.dialHeight,
            cache: polarSweepArtworkCache
        ) { ctx, size in
            let isDark = theme.isDark
            let cx = size.width * 0.5, cy = size.height * 0.5, center = CGPoint(x: cx, y: cy)
            let sweepCol = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
            let sweepCG = resolveCGColor(sweepCol, isDark: isDark)

            if showsToday {
                let trail = 0.28
                let sweep = CGMutablePath()
                sweep.move(to: center)
                sweep.addArc(center: center, radius: bezelR, startAngle: CGFloat(nowAng - trail), endAngle: CGFloat(nowAng), clockwise: false)
                sweep.closeSubpath()
                ctx.setFillColor(resolveCGColor(sweepCol.opacity(isDark ? 0.11 : 0.065), isDark: isDark))
                ctx.addPath(sweep)
                ctx.fillPath()

                var denseRects: [CGRect] = [], softRects: [CGRect] = []
                for ir in 0...max(0, Int((bezelR - hubR - 5) / 3.2)) {
                    let baseR = hubR + 3.5 + CGFloat(ir) * 3.2
                    guard baseR < bezelR - 1.5 else { break }
                    for ia in 1...max(1, Int(trail / 0.028)) {
                        let lag = Double(ia) * 0.028
                        guard lag <= trail else { break }
                        let h = stippleHash(ir, ia)
                        let jr: Double = Double(h & 0xFF) / 255.0 - 0.5
                        let ja: Double = Double((h >> 8) & 0xFF) / 255.0 - 0.5
                        let dr: CGFloat = baseR + CGFloat(jr * 3.2 * 0.72)
                        let eff: Double = lag + ja * 0.028 * 0.72
                        guard dr > hubR + 2, dr < bezelR - 1.2, eff > 0.008, eff < trail, Double((h >> 16) & 0x3FF) / 1023.0 < exp(-eff / 0.13) * 0.70 else { continue }
                        let ang = nowAng - eff, r = CGRect.centered(at: CGPoint(x: cx + CGFloat(cos(ang)) * dr, y: cy + CGFloat(sin(ang)) * dr), size: ((h >> 26) & 1 == 0) ? 0.85 : 1.1)
                        if eff < 0.095 { denseRects.append(r) } else { softRects.append(r) }
                    }
                }
                if !softRects.isEmpty {
                    ctx.setFillColor(resolveCGColor(sweepCol.opacity(isDark ? 0.34 : 0.25), isDark: isDark))
                    ctx.fill(softRects)
                }
                if !denseRects.isEmpty {
                    ctx.setFillColor(resolveCGColor(sweepCol.opacity(isDark ? 0.64 : 0.52), isDark: isDark))
                    ctx.fill(denseRects)
                }
                if isDark {
                    cgStrokeRadial(ctx, center: center, angle: nowAng, r0: hubR, r1: bezelR, color: resolveCGColor(sweepCol.opacity(0.26), isDark: isDark), lineWidth: 3)
                }
                cgStrokeRadial(ctx, center: center, angle: nowAng, r0: hubR, r1: bezelR, color: sweepCG, lineWidth: 1.1)
                ctx.setFillColor(sweepCG)
                ctx.fill(.centered(at: CGPoint(x: cx + CGFloat(cos(nowAng)) * bezelR, y: cy + CGFloat(sin(nowAng)) * bezelR), size: 3.5))
            }

            let hubRect = CGRect.centered(at: center, radius: hubR)
            ctx.setFillColor(resolveCGColor(theme.canvas, isDark: isDark))
            ctx.fillEllipse(in: hubRect)
            ctx.setStrokeColor(resolveCGColor(showsToday ? sweepCol.opacity(0.82) : theme.hairlineStrong.opacity(0.85), isDark: isDark))
            ctx.setLineWidth(showsToday ? 0.9 : 0.75)
            ctx.strokeEllipse(in: hubRect)
            ctx.setStrokeColor(resolveCGColor(theme.hairline.opacity(0.45), isDark: isDark))
            ctx.setLineWidth(0.45)
            ctx.strokeEllipse(in: .centered(at: center, radius: hubR - 2.6))
            cgStrokeLine(ctx, CGPoint(x: cx - 10, y: cy + 2), CGPoint(x: cx + 10, y: cy + 2), color: resolveCGColor(theme.hairline.opacity(0.75), isDark: isDark), lineWidth: 0.5)
            drawCGMonoText(in: ctx, text: TimeLogic.formatClock(nowSec), size: 9, weight: .semibold, color: resolveCGColor(theme.inkPrimary, isDark: isDark), at: CGPoint(x: cx, y: cy - 4.2), anchor: .center)
            drawCGMonoText(in: ctx, text: "24H", size: 6.4, weight: .medium, color: resolveCGColor(showsToday ? sweepCol.opacity(0.88) : theme.inkMuted, isDark: isDark), at: CGPoint(x: cx, y: cy + 7.2), anchor: .center, tracking: 0.8)
        }
        .allowsHitTesting(false)
    }
}

private struct PolarStaticActivityLayer: View, Equatable {
    let data: PolarChronometerData
    let symbols: [String]
    let dimmed: Bool
    let width: CGFloat
    let height: CGFloat

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    static func == (lhs: PolarStaticActivityLayer, rhs: PolarStaticActivityLayer) -> Bool {
        lhs.data == rhs.data
            && lhs.symbols == rhs.symbols
            && lhs.dimmed == rhs.dimmed
            && abs(lhs.width - rhs.width) < 0.25
            && abs(lhs.height - rhs.height) < 0.25
    }

    var body: some View {
        let gateLetters = polarGateWeekdayLetters(for: loc.language)
        let currentTheme = theme
        let artKey = TelemetryArtKey(
            "polarStaticActCG",
            ints: [data.arcsDigest, data.todayIndex ?? -1, dimmed ? 1 : 0, Int((PolarChronometerGeom.outerRadius * 10).rounded())],
            strings: [loc.language.rawValue, data.todayKey],
            theme: currentTheme.cacheKey
        )
        CachedCGTelemetryArtwork(key: artKey, width: width, height: height) { ctx, size in
            drawCGStaticActivity(in: ctx, size: size, gateLetters: gateLetters, theme: currentTheme)
        }
        .allowsHitTesting(false)
    }

    private func drawCGStaticActivity(in ctx: CGContext, size: CGSize, gateLetters: [String], theme: AGYTheme) {
        let isDark = theme.isDark
        let cx = size.width * 0.5, cy = size.height * 0.5, center = CGPoint(x: cx, y: cy)
        let bezelR = PolarChronometerGeom.bezelR, labelR = PolarChronometerGeom.labelR
        let railOffset = PolarChronometerGeom.railOffset, sepR = PolarChronometerGeom.sepR
        let gateHalfW = PolarChronometerGeom.gateHalfW, hubR = PolarChronometerGeom.hubR
        let idleGateIdx: Int? = dimmed ? nil : data.todayIndex

        func addGated(_ path: CGMutablePath, r: CGFloat) {
            let gap = asin(min(0.95, Double(gateHalfW / r)))
            cgAddArcSegment(path, center: center, radius: r, start: -Double.pi * 0.5 + gap, end: Double.pi * 1.5 - gap)
        }

        let wkRings = CGMutablePath(), weRings = CGMutablePath(), accRings = CGMutablePath(), sepRing = CGMutablePath()
        for i in 0..<7 {
            if idleGateIdx == i { addGated(accRings, r: PolarChronometerGeom.ringR(i)) }
            else if i >= 5 { addGated(weRings, r: PolarChronometerGeom.ringR(i)) }
            else { addGated(wkRings, r: PolarChronometerGeom.ringR(i)) }
        }
        addGated(sepRing, r: sepR)
        cgStrokePath(ctx, wkRings, color: resolveCGColor(theme.hairline.opacity(0.68), isDark: isDark), lineWidth: 0.6)
        cgStrokePath(ctx, weRings, color: resolveCGColor(theme.hairline.opacity(0.55), isDark: isDark), lineWidth: 0.55)
        cgStrokePath(ctx, sepRing, color: resolveCGColor(theme.hairlineStrong.opacity(isDark ? 0.62 : 0.52), isDark: isDark), lineWidth: 0.65, dash: [2.2, 2.8])
        cgStrokePath(ctx, accRings, color: resolveCGColor(theme.accent.opacity(isDark ? 0.52 : 0.42), isDark: isDark), lineWidth: 0.9)

        let wk = CGPolarArcBatch(), we = CGPolarArcBatch(), pk = CGPolarArcBatch(), td = CGPolarArcBatch()
        var byModel: [ModelClass: CGPolarArcBatch] = [:]
        for arc in data.arcs {
            let r = PolarChronometerGeom.ringR(arc.dayIndex)
            if !dimmed && arc.dayKey == data.todayKey {
                td.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
            } else if arc == data.peakArc && !theme.isMultiColorSpectrum {
                pk.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
            } else if theme.isMultiColorSpectrum {
                let raw = arc.interval.model ?? ""
                let mc = raw.isEmpty ? .other : (ModelClass(rawValue: raw.lowercased()) ?? ModelClass.classify(raw))
                let batch = byModel[mc] ?? {
                    let b = CGPolarArcBatch()
                    byModel[mc] = b
                    return b
                }()
                batch.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
            } else if arc.dayIndex >= 5 {
                we.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
            } else {
                wk.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
            }
        }

        if theme.isMultiColorSpectrum {
            for mc in ModelClass.allCases {
                let c = theme.modelColor(mc)
                byModel[mc]?.stroke(
                    in: ctx, isDark: isDark,
                    mainColor: c.opacity(dimmed ? 0.22 : 0.78), mainW: 2.25,
                    railColor: c.opacity(dimmed ? 0.11 : 0.40), railW: 0.5,
                    ticksColor: c.opacity(dimmed ? 0.11 : 0.44), ticksW: 0.48
                )
            }
        } else {
            wk.stroke(
                in: ctx, isDark: isDark,
                mainColor: theme.inkPrimary.opacity(dimmed ? (isDark ? 0.24 : 0.22) : (isDark ? 0.74 : 0.70)), mainW: 2.2,
                railColor: theme.inkPrimary.opacity(dimmed ? 0.12 : (isDark ? 0.36 : 0.34)), railW: 0.5,
                ticksColor: theme.inkPrimary.opacity(dimmed ? 0.12 : (isDark ? 0.42 : 0.40)), ticksW: 0.48
            )
            we.stroke(
                in: ctx, isDark: isDark,
                mainColor: theme.inkSecondary.opacity(dimmed ? (isDark ? 0.22 : 0.20) : (isDark ? 0.68 : 0.66)), mainW: 2.1,
                railColor: theme.inkSecondary.opacity(dimmed ? 0.11 : (isDark ? 0.34 : 0.32)), railW: 0.5,
                ticksColor: theme.inkSecondary.opacity(dimmed ? 0.11 : (isDark ? 0.38 : 0.36)), ticksW: 0.48
            )
            pk.stroke(
                in: ctx, isDark: isDark,
                mainColor: theme.inkPrimary.opacity(dimmed ? 0.30 : 0.96), mainW: 2.55,
                railColor: theme.accentSecondary.opacity(dimmed ? 0.28 : 0.88), railW: 0.7,
                ticksColor: theme.inkPrimary.opacity(dimmed ? 0.18 : 0.60), ticksW: 0.52
            )
        }
        if !dimmed {
            td.stroke(
                in: ctx, isDark: isDark,
                mainColor: theme.accent, mainW: 2.7,
                railColor: theme.accent.opacity(0.68), railW: 0.6,
                ticksColor: theme.accent.opacity(0.75), ticksW: 0.55,
                glowColor: theme.accent.opacity(isDark ? 0.26 : 0.14), glowW: isDark ? 5.8 : 5.2
            )
        }

        if let peak = data.peakArc {
            let pAlpha: Double = dimmed ? 0.34 : 1.0
            let pR = PolarChronometerGeom.ringR(peak.dayIndex), mid = (peak.startAngle + peak.endAngle) * 0.5
            let cm = CGFloat(cos(mid)), sm = CGFloat(sin(mid)), pCol = theme.accentSecondary
            cgStrokeRadial(ctx, center: center, angle: mid, r0: pR + railOffset + 1.6, r1: bezelR + 1.2, color: resolveCGColor(pCol.opacity(0.76 * pAlpha), isDark: isDark), lineWidth: 0.75, dash: [2, 2])
            let dm = CGMutablePath()
            cgAddDiamond(dm, at: CGPoint(x: cx + cm * pR, y: cy + sm * pR), radius: 3.2)
            ctx.setFillColor(resolveCGColor(theme.canvas, isDark: isDark))
            ctx.addPath(dm)
            ctx.fillPath()
            cgStrokePath(ctx, dm, color: resolveCGColor(pCol.opacity(pAlpha), isDark: isDark), lineWidth: 1.2)
            let tipR = bezelR + 1.4, baseR = bezelR + 6.0
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: cx + cm * tipR, y: cy + sm * tipR))
            tri.addLine(to: CGPoint(x: cx + cm * baseR - sm * 2.5, y: cy + sm * baseR + cm * 2.5))
            tri.addLine(to: CGPoint(x: cx + cm * baseR + sm * 2.5, y: cy + sm * baseR - cm * 2.5))
            tri.closeSubpath()
            ctx.setFillColor(resolveCGColor(pCol.opacity(pAlpha), isDark: isDark))
            ctx.addPath(tri)
            ctx.fillPath()

            if size.width >= 310 {
                let goLeft = cm < -0.05, nearHour = abs(mid - (mid / (Double.pi * 0.25)).rounded() * (Double.pi * 0.25)) < 0.22
                var cyT = cy + sm * (bezelR + 16)
                if nearHour { cyT += abs(sm) < 0.25 ? (sm <= 0 ? -15 : 15) : (abs(cm) >= 0.25 ? (sm > 0 ? -10 : 10) : 0) }
                cyT = min(max(cyT, 14), size.height - 19)
                let clearR = labelR + 11.5, minDx = sqrt(max(0, clearR * clearR - (cyT - cy) * (cyT - cy))) + 5
                let tagRect = CGRect(x: goLeft ? max(3, min(cx - minDx, cx - 70) - 46) : min(size.width - 49, max(cx + minDx, cx + 70)), y: cyT - 6.75, width: 46, height: 13.5)
                let start = CGPoint(x: cx + cm * (baseR + 1.4), y: cy + sm * (baseR + 1.4))
                let kneeX = (nearHour && abs(sm) < 0.25) ? (start.x + (goLeft ? -4 : 4))
                    : (goLeft ? max(tagRect.maxX + 6, cx + cm * (baseR + 10)) : min(tagRect.minX - 6, cx + cm * (baseR + 10)))
                let ldr = CGMutablePath()
                ldr.move(to: start)
                ldr.addLine(to: CGPoint(x: kneeX, y: tagRect.midY))
                ldr.addLine(to: CGPoint(x: goLeft ? tagRect.maxX : tagRect.minX, y: tagRect.midY))
                cgStrokePath(ctx, ldr, color: resolveCGColor(pCol.opacity(0.75 * pAlpha), isDark: isDark), lineWidth: 0.7)
                ctx.setFillColor(resolveCGColor(theme.canvas.opacity(0.96), isDark: isDark))
                ctx.fill(tagRect)
                ctx.setFillColor(resolveCGColor(pCol.opacity((isDark ? 0.14 : 0.08) * pAlpha), isDark: isDark))
                ctx.fill(tagRect)
                ctx.setStrokeColor(resolveCGColor(pCol.opacity(0.78 * pAlpha), isDark: isDark))
                ctx.setLineWidth(0.75)
                ctx.stroke(tagRect)
                drawCGMonoText(in: ctx, text: formatCompactHours(peak.interval.durationSeconds, prefix: "PK "), size: 7.3, weight: .bold, color: resolveCGColor(pCol.opacity(pAlpha), isDark: isDark), at: CGPoint(x: tagRect.midX, y: tagRect.midY), anchor: .center)
                let sym = (symbols.indices.contains(peak.dayIndex) ? symbols[peak.dayIndex] : "").uppercased()
                drawCGMonoText(
                    in: ctx,
                    text: "\(sym) \(TimeLogic.formatClock(peak.interval.startSec))–\(TimeLogic.formatClock(peak.interval.endSec))",
                    size: 6.2,
                    weight: .medium,
                    color: resolveCGColor(theme.inkSecondary.opacity(0.86 * pAlpha), isDark: isDark),
                    at: CGPoint(x: tagRect.midX, y: tagRect.maxY + 6.5),
                    anchor: .center
                )
            }
        }

        // 00:00 Meridian Gate
        let gTop = cy - (PolarChronometerGeom.outerRadius + 4), gBot = cy - (hubR + 1.6)
        ctx.setFillColor(resolveCGColor(theme.canvas.opacity(0.96), isDark: isDark))
        ctx.fill(CGRect(x: cx - gateHalfW, y: gTop, width: gateHalfW * 2, height: gBot - gTop))
        let rails = CGMutablePath()
        for sx in [-gateHalfW, gateHalfW] {
            cgAddSegment(rails, CGPoint(x: cx + sx, y: gTop), CGPoint(x: cx + sx, y: gBot))
            cgAddSegment(rails, CGPoint(x: cx + sx - 1.5, y: gTop), CGPoint(x: cx + sx + 1.5, y: gTop))
        }
        cgStrokePath(ctx, rails, color: resolveCGColor(theme.hairlineStrong.opacity(0.65), isDark: isDark), lineWidth: 0.55)
        cgStrokeLine(ctx, CGPoint(x: cx - gateHalfW - 1.6, y: cy - sepR), CGPoint(x: cx + gateHalfW + 1.6, y: cy - sepR), color: resolveCGColor(theme.hairlineStrong.opacity(0.85), isDark: isDark), lineWidth: 0.65)
        for i in 0..<7 {
            let ly = cy - PolarChronometerGeom.ringR(i), hi = (idleGateIdx == i)
            if hi {
                ctx.setFillColor(resolveCGColor(theme.accent.opacity(isDark ? 0.22 : 0.14), isDark: isDark))
                ctx.fill(CGRect(x: cx - gateHalfW + 0.6, y: ly - 3.3, width: gateHalfW * 2 - 1.2, height: 6.6))
                ctx.setFillColor(resolveCGColor(theme.accent, isDark: isDark))
                for sx in [-gateHalfW, gateHalfW] { ctx.fill(.centered(at: CGPoint(x: cx + sx, y: ly), size: 2.2)) }
            }
            drawCGMonoText(
                in: ctx,
                text: gateLetters.indices.contains(i) ? gateLetters[i] : "",
                size: hi ? 6.2 : 5.8,
                weight: hi ? .bold : .medium,
                color: resolveCGColor(hi ? theme.accent : (i >= 5 ? theme.inkMuted : theme.inkSecondary), isDark: isDark),
                at: CGPoint(x: cx, y: ly),
                anchor: .center
            )
        }
    }
}

private struct PolarDialInteractiveLayer: View {
    let data: PolarChronometerData
    let symbols: [String]
    let stageSize: CGSize
    @ObservedObject var hoverModel: PolarChronometerHoverModel

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        let focus = isStaticRender
            ? PolarChronometerHoverModel.ResolvedFocus(hoveredArc: nil, hoveredDayKey: nil, pinnedDayKey: nil, effectiveDayKey: nil)
            : hoverModel.resolvedFocus(dayKeys: data.dayKeys, validArcs: data.arcs)
        let gateLetters = polarGateWeekdayLetters(for: loc.language)

        let dialStage = ZStack {
            PolarStaticActivityLayer(
                data: data,
                symbols: symbols,
                dimmed: focus.hasAnyFocus,
                width: stageSize.width,
                height: stageSize.height
            )
            .equatable()

            Canvas { ctx, size in
                drawActiveOverlay(in: ctx, size: size, focus: focus, gateLetters: gateLetters)
            }
            .allowsHitTesting(false)
        }
        .frame(width: stageSize.width, height: stageSize.height)

        if isStaticRender {
            dialStage
        } else {
            dialStage
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    if case .active(let pt) = phase {
                        let hit = InstrumentMath.hitTestPolarArc(
                            dx: Double(pt.x - stageSize.width * 0.5),
                            dy: Double(pt.y - stageSize.height * 0.5),
                            outerRadius: Double(PolarChronometerGeom.outerRadius),
                            ringStep: Double(PolarChronometerGeom.ringStep),
                            ringCount: 7,
                            weekendGap: Double(PolarChronometerGeom.weekendGap),
                            arcs: data.arcs
                        )
                        hoverModel.updateDialHover(
                            hit: hit,
                            dayKeys: data.dayKeys,
                            validArcs: data.arcs,
                            hapticsEnabled: hapticsEnabled
                        )
                    } else {
                        hoverModel.endDialHover()
                    }
                }
                .onTapGesture {
                    hoverModel.tapDial(dayKeys: data.dayKeys, validArcs: data.arcs, hapticsEnabled: hapticsEnabled)
                }
                .onDisappear { hoverModel.endDialHover() }
        }
    }

    private func drawActiveOverlay(in ctx: GraphicsContext, size: CGSize, focus: PolarChronometerHoverModel.ResolvedFocus, gateLetters: [String]) {
        guard let activeUserKey = focus.hoveredArc?.dayKey ?? focus.hoveredDayKey ?? focus.pinnedDayKey else { return }
        let cx = size.width * 0.5, cy = size.height * 0.5, center = CGPoint(x: cx, y: cy)
        let bezelR = PolarChronometerGeom.bezelR, labelR = PolarChronometerGeom.labelR
        let railOffset = PolarChronometerGeom.railOffset, gateHalfW = PolarChronometerGeom.gateHalfW
        let hubR = PolarChronometerGeom.hubR
        let gateIdx = data.dayKeys.firstIndex(of: activeUserKey)

        // 1. Focused ring highlight (1 ring)
        if let gi = gateIdx {
            let r = PolarChronometerGeom.ringR(gi)
            let gap = asin(min(0.95, Double(gateHalfW / r)))
            var accRing = Path()
            accRing.addArcSegment(center: center, radius: r, start: -Double.pi * 0.5 + gap, end: Double.pi * 1.5 - gap)
            ctx.strokeIfNonEmpty(accRing, color: theme.accent.opacity(theme.isDark ? 0.58 : 0.48), lineWidth: 0.9)
        }

        // 2. Focused arc(s) only (1 arc when hoveredArc != nil, or 1 day's arcs when hoveredDay/pinned)
        var foc = PolarArcBatch()
        if let h = focus.hoveredArc {
            foc.append(center: center, radius: PolarChronometerGeom.ringR(h.dayIndex), start: h.startAngle, end: h.endAngle, railOffset: railOffset)
        } else {
            for arc in data.arcs where arc.dayKey == activeUserKey {
                foc.append(center: center, radius: PolarChronometerGeom.ringR(arc.dayIndex), start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
            }
        }
        foc.stroke(
            in: ctx,
            mainColor: theme.accent, mainW: 2.85,
            railColor: theme.accent.opacity(0.76), railW: 0.62,
            ticksColor: theme.accent.opacity(0.76), ticksW: 0.58,
            glowColor: theme.accent.opacity(theme.isDark ? 0.30 : 0.16), glowW: 6.4
        )

        // 3. Peak emphasis if peak is currently focused
        if let peak = data.peakArc,
           focus.hoveredArc == peak || (focus.hoveredArc == nil && activeUserKey == peak.dayKey) {
            let pR = PolarChronometerGeom.ringR(peak.dayIndex), mid = (peak.startAngle + peak.endAngle) * 0.5
            let cm = CGFloat(cos(mid)), sm = CGFloat(sin(mid)), pCol = theme.accentSecondary
            ctx.strokeRadial(center: center, angle: mid, r0: pR + railOffset + 1.6, r1: bezelR + 1.2, color: pCol.opacity(0.76), lineWidth: 0.75, dash: [2, 2])
            var dm = Path()
            dm.addDiamond(at: CGPoint(x: cx + cm * pR, y: cy + sm * pR), radius: 3.2)
            ctx.fill(dm, with: .color(theme.canvas))
            ctx.stroke(dm, with: .color(pCol), lineWidth: 1.2)
            let tipR = bezelR + 1.4, baseR = bezelR + 6.0
            ctx.fillTriangle(
                CGPoint(x: cx + cm * tipR, y: cy + sm * tipR),
                CGPoint(x: cx + cm * baseR - sm * 2.5, y: cy + sm * baseR + cm * 2.5),
                CGPoint(x: cx + cm * baseR + sm * 2.5, y: cy + sm * baseR - cm * 2.5),
                color: pCol
            )
            if size.width >= 310 {
                let goLeft = cm < -0.05, nearHour = abs(mid - (mid / (Double.pi * 0.25)).rounded() * (Double.pi * 0.25)) < 0.22
                var cyT = cy + sm * (bezelR + 16)
                if nearHour { cyT += abs(sm) < 0.25 ? (sm <= 0 ? -15 : 15) : (abs(cm) >= 0.25 ? (sm > 0 ? -10 : 10) : 0) }
                cyT = min(max(cyT, 14), size.height - 19)
                let clearR = labelR + 11.5, minDx = sqrt(max(0, clearR * clearR - (cyT - cy) * (cyT - cy))) + 5
                let tagRect = CGRect(x: goLeft ? max(3, min(cx - minDx, cx - 70) - 46) : min(size.width - 49, max(cx + minDx, cx + 70)), y: cyT - 6.75, width: 46, height: 13.5)
                let start = CGPoint(x: cx + cm * (baseR + 1.4), y: cy + sm * (baseR + 1.4))
                let kneeX = (nearHour && abs(sm) < 0.25) ? (start.x + (goLeft ? -4 : 4))
                    : (goLeft ? max(tagRect.maxX + 6, cx + cm * (baseR + 10)) : min(tagRect.minX - 6, cx + cm * (baseR + 10)))
                var ldr = Path()
                ldr.addPolyline([start, CGPoint(x: kneeX, y: tagRect.midY), CGPoint(x: goLeft ? tagRect.maxX : tagRect.minX, y: tagRect.midY)])
                ctx.stroke(ldr, with: .color(pCol.opacity(0.75)), lineWidth: 0.7)
                ctx.fillRect(tagRect, color: theme.canvas)
                ctx.fillRect(tagRect, color: pCol.opacity(theme.isDark ? 0.14 : 0.08))
                ctx.strokeRect(tagRect, color: pCol.opacity(0.78), lineWidth: 0.75)
                ctx.drawMono(formatCompactHours(peak.interval.durationSeconds, prefix: "PK "), size: 7.3, weight: .bold, color: pCol, at: CGPoint(x: tagRect.midX, y: tagRect.midY))
                let sym = (symbols.indices.contains(peak.dayIndex) ? symbols[peak.dayIndex] : "").uppercased()
                let subRect = CGRect(x: tagRect.minX - 6, y: tagRect.maxY + 2, width: tagRect.width + 12, height: 9)
                ctx.fillRect(subRect, color: theme.canvas)
                ctx.drawMono("\(sym) \(TimeLogic.formatClock(peak.interval.startSec))–\(TimeLogic.formatClock(peak.interval.endSec))", size: 6.2, weight: .medium, color: theme.inkSecondary.opacity(0.86), at: CGPoint(x: tagRect.midX, y: tagRect.maxY + 6.5))
            }
        }

        // 4. Hovered arc reticle & bezel tick
        if let h = focus.hoveredArc {
            let r = PolarChronometerGeom.ringR(h.dayIndex), mid = (h.startAngle + h.endAngle) * 0.5
            ctx.fillRect(.centered(at: CGPoint(x: cx + CGFloat(cos(mid)) * r, y: cy + CGFloat(sin(mid)) * r), size: 3.6), color: theme.inkPrimary)
            ctx.strokeRadial(center: center, angle: mid, r0: bezelR - 2, r1: bezelR + 3.6, color: theme.accent, lineWidth: 1.1)
        }

        // 5. Focused meridian gate row (1 cell)
        if let gi = gateIdx {
            let ly = cy - PolarChronometerGeom.ringR(gi)
            let cellRect = CGRect(x: cx - gateHalfW + 0.6, y: ly - 3.3, width: gateHalfW * 2 - 1.2, height: 6.6)
            ctx.fillRect(cellRect, color: theme.canvas)
            ctx.fillRect(cellRect, color: theme.accent.opacity(theme.isDark ? 0.22 : 0.14))
            for sx in [-gateHalfW, gateHalfW] { ctx.fillRect(.centered(at: CGPoint(x: cx + sx, y: ly), size: 2.2), color: theme.accent) }
            ctx.drawMono(gateLetters.indices.contains(gi) ? gateLetters[gi] : "", size: 6.2, weight: .bold, color: theme.accent, at: CGPoint(x: cx, y: ly))
        }

        // 6. Hub focus readout
        let hubFocus: (top: String, bottom: String)? = focus.hoveredArc.map { h in
            ((symbols.indices.contains(h.dayIndex) ? symbols[h.dayIndex] : "").uppercased(), TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased())
        } ?? focus.effectiveDayKey.flatMap { key in
            data.dayKeys.firstIndex(of: key).map { idx in
                let tot = data.dayTotals.indices.contains(idx) ? data.dayTotals[idx] : 0
                return ((symbols.indices.contains(idx) ? symbols[idx] : "").uppercased(), tot > 0 ? TimeLogic.formatDurationShort(tot).uppercased() : "0M")
            }
        }
        if let hf = hubFocus {
            ctx.fillCircle(at: center, radius: hubR, color: theme.canvas)
            ctx.strokeCircle(at: center, radius: hubR, color: theme.accent.opacity(0.92), lineWidth: 0.95)
            ctx.strokeCircle(at: center, radius: hubR - 2.6, color: theme.accent.opacity(0.28), lineWidth: 0.45)
            ctx.strokeLine(CGPoint(x: cx - 10, y: cy + 0.5), CGPoint(x: cx + 10, y: cy + 0.5), color: theme.hairline.opacity(0.80), lineWidth: 0.5)
            ctx.drawMono(hf.top, size: 7, weight: .semibold, color: theme.inkSecondary, at: CGPoint(x: cx, y: cy - 6), tracking: 0.5)
            ctx.drawMono(hf.bottom, size: 8.6, weight: .bold, color: theme.accent, at: CGPoint(x: cx, y: cy + 7))
        }
    }
}

private struct PolarChronometerReadoutRow: View {
    let data: PolarChronometerData
    let symbols: [String]
    @ObservedObject var hoverModel: PolarChronometerHoverModel

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    var body: some View {
        let focus = isStaticRender
            ? PolarChronometerHoverModel.ResolvedFocus(hoveredArc: nil, hoveredDayKey: nil, pinnedDayKey: nil, effectiveDayKey: nil)
            : hoverModel.resolvedFocus(dayKeys: data.dayKeys, validArcs: data.arcs)

        HStack(spacing: 6) {
            if let h = focus.hoveredArc {
                Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                monoText("\(shortMonthDay(h.dayKey)) · \(TimeLogic.formatClock(h.interval.startSec))–\(TimeLogic.formatClock(h.interval.endSec))", 8.5, weight: .medium, color: theme.inkPrimary, tabular: true)
                Spacer(minLength: 4)
                monoText(TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased(), 8.5, weight: .semibold, color: theme.accent, tabular: true)
            } else if let key = focus.effectiveDayKey, let idx = data.dayKeys.firstIndex(of: key) {
                let sym = (symbols.indices.contains(idx) ? symbols[idx] : "").uppercased()
                let total = data.dayTotals.indices.contains(idx) ? data.dayTotals[idx] : 0
                Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                if focus.hoveredArc == nil && focus.hoveredDayKey == nil && focus.pinnedDayKey != nil {
                    monoText("PIN", 6.6, weight: .bold, color: theme.accent, tracking: 0.4).padding(.horizontal, 3).padding(.vertical, 0.5)
                        .overlay(Rectangle().stroke(theme.accent.opacity(0.65), lineWidth: 0.6))
                }
                monoText("\(String(format: "%02d", idx + 1)) \(sym) · \(shortMonthDay(key))", 8.5, weight: .medium, color: theme.inkPrimary, tabular: true)
                Spacer(minLength: 4)
                monoText(total > 0 ? TimeLogic.formatDurationShort(total).uppercased() : "0M", 8.5, weight: .semibold, color: theme.accent, tabular: true)
            } else {
                HStack(spacing: 3.5) {
                    Rectangle().fill(theme.accent).frame(width: 4.5, height: 4.5)
                    monoText(loc("today").uppercased(), 7.2, weight: .semibold, color: theme.accent, tracking: 0.5)
                }
                if let pk = data.peakArc {
                    HStack(spacing: 3.5) {
                        Rectangle().stroke(theme.accentSecondary, lineWidth: 1).frame(width: 4.5, height: 4.5).rotationEffect(.degrees(45))
                        monoText(formatCompactHours(pk.interval.durationSeconds, prefix: "PK "), 7.2, weight: .semibold, color: theme.accentSecondary, tracking: 0.5)
                    }
                }
                Spacer(minLength: 4)
                monoText("01–07 · CLICK TO PIN · 5+2", 7, color: theme.inkMuted, tracking: 0.4)
            }
        }
        .frame(height: 12)
    }
}

private struct PolarChronometerLedgerStrip: View {
    let data: PolarChronometerData
    let symbols: [String]
    @ObservedObject var hoverModel: PolarChronometerHoverModel

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    var body: some View {
        let focus = isStaticRender
            ? PolarChronometerHoverModel.ResolvedFocus(hoveredArc: nil, hoveredDayKey: nil, pinnedDayKey: nil, effectiveDayKey: nil)
            : hoverModel.resolvedFocus(dayKeys: data.dayKeys, validArcs: data.arcs)
        let anyFocus = focus.hasAnyFocus
        let peakDayKey = data.peakArc?.dayKey

        HStack(spacing: 0) {
            ForEach(Array(data.dayKeys.enumerated()), id: \.element) { idx, key in
                let total = data.dayTotals.indices.contains(idx) ? data.dayTotals[idx] : 0
                let isToday = (key == data.todayKey), isPinned = (focus.pinnedDayKey == key)
                let focused = isPinned || focus.hoveredDayKey == key || focus.hoveredArc?.dayKey == key || (!anyFocus && isToday)
                let dayCell = VStack(spacing: 2) {
                    HStack(spacing: 2) {
                        if isToday { Rectangle().fill(focused ? theme.accent : theme.accent.opacity(0.65)).frame(width: 3.2, height: 3.2) }
                        monoText(String(format: "%02d", idx + 1), 6, weight: focused ? .semibold : .regular, color: focused ? theme.accent.opacity(0.92) : theme.inkMuted.opacity(0.78))
                        monoText((symbols.indices.contains(idx) ? symbols[idx] : "").uppercased(), 7.3, weight: focused ? .bold : .medium,
                                 color: focused ? theme.inkPrimary : (idx >= 5 ? theme.inkMuted : theme.inkSecondary), tracking: 0.2).lineLimit(1)
                        if key == peakDayKey && !isToday { Rectangle().stroke(theme.accentSecondary, lineWidth: 0.9).frame(width: 3.3, height: 3.3).rotationEffect(.degrees(45)) }
                    }
                    monoText(total > 0 ? TimeLogic.formatDurationShort(total).uppercased() : "—", 8.5, weight: focused ? .semibold : .regular,
                             color: focused ? theme.accent : (total > 0 ? theme.inkPrimary.opacity(idx >= 5 ? 0.68 : 0.86) : theme.inkMuted.opacity(0.75)), tabular: true)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 6)
                .background(ZStack(alignment: .top) {
                    if focused {
                        Rectangle().fill(theme.surfaceRaised.opacity(theme.isNotch ? 1.0 : (theme.isDark ? 0.50 : 0.72)))
                        Rectangle().fill(theme.accent).frame(height: isPinned ? 2.0 : 1.5)
                    } else if idx >= 5 { Rectangle().fill(theme.surface.opacity(theme.isDark ? 0.24 : 0.34)) }
                })

                if isStaticRender {
                    dayCell
                } else {
                    dayCell
                        .contentShape(Rectangle())
                        .pointingCursor("polar-ledger-\(idx)") { inside in
                            hoverModel.setLedgerHover(
                                dayKey: key,
                                inside: inside,
                                dayKeys: data.dayKeys,
                                validArcs: data.arcs,
                                hapticsEnabled: hapticsEnabled
                            )
                        }
                        .onTapGesture {
                            hoverModel.toggleLedgerPin(
                                dayKey: key,
                                dayKeys: data.dayKeys,
                                validArcs: data.arcs,
                                hapticsEnabled: hapticsEnabled
                            )
                        }
                }
                if idx < data.dayKeys.count - 1 {
                    if idx == 4 {
                        HStack(spacing: 1.5) {
                            Rectangle().fill(theme.hairlineStrong.opacity(0.65)).frame(width: 0.75)
                            Rectangle().fill(theme.hairlineStrong.opacity(0.65)).frame(width: 0.75)
                        }
                    } else { Rectangle().fill(theme.hairline.opacity(0.75)).frame(width: 0.75) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
