import SwiftUI
import AppKit

// Time Tab Instrument Visualizations:
// 1. PolarChronometerWeekChart (1A) — 24h concentric Mon–Sun polar chronometer + 00:00 Meridian Gate + click-to-pin ledger
// 2. TopographicYearContourChart (3A) — 12-band Marching Squares isobar field + NOW cutoff + 12-month elevation strip
// 3. MonthElevationInstrumentChart (M3) — 30-day elevation sequence + 48-bin 24h diurnal profile

// MARK: - Memoization Caches

private struct DigestCacheKey: Hashable { let ints: [Int], strings: [String] }

enum YearContourFieldCache {
    private static let lru = ThreadSafeLRU<DigestCacheKey, ContourFieldResult>(maxEntries: 8)
    static func dataDigest(days: [String: Int]) -> Int {
        var acc: UInt64 = 14695981039346656037
        for k in days.keys.sorted() {
            fnvMix(&acc, k)
            fnvMix(&acc, days[k] ?? 0)
        }
        return Int(truncatingIfNeeded: acc)
    }
    static func field(days: [String: Int], year: Int, totalSeconds: Int, cutoffDayKey: String?) -> ContourFieldResult {
        lru.getOrBuild(DigestCacheKey(ints: [year, days.count, totalSeconds, days.values.max() ?? 0, dataDigest(days: days)], strings: [cutoffDayKey ?? ""])) {
            InstrumentMath.buildYearContourField(days: days, year: year, levelCount: 12, cutoffDayKey: cutoffDayKey)
        }
    }
}

private enum PolarWeekArcsCache {
    private static let lru = ThreadSafeLRU<DigestCacheKey, [PolarArc]>(maxEntries: 8)
    static func arcs(dayKeys: [String], days: [String: DayTimeUsage], monthPrefix: String) -> [PolarArc] {
        var total = 0, count = 0, acc: UInt64 = 14695981039346656037
        for k in dayKeys {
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
        return lru.getOrBuild(DigestCacheKey(ints: [total, count, Int(truncatingIfNeeded: acc)], strings: [monthPrefix] + dayKeys)) {
            InstrumentMath.buildPolarWeekArcs(dayKeys: dayKeys, days: days, monthPrefix: monthPrefix, minAngularSeconds: 420)
        }
    }
}

private enum MonthDiurnalProfileCache {
    private static let lru = ThreadSafeLRU<DigestCacheKey, MonthDiurnalProfile>(maxEntries: 8)
    static func profile(days: [String: DayTimeUsage], year: Int, month: Int) -> (profile: MonthDiurnalProfile, digest: Int) {
        let prefix = String(format: "%04d-%02d-", year, month), keys = days.keys.filter { $0.hasPrefix(prefix) }.sorted()
        var total = 0, count = 0, acc: UInt64 = 14695981039346656037
        for k in keys {
            fnvMix(&acc, k)
            if let d = days[k] {
                total += d.totalSeconds
                count += d.intervals.count
                fnvMix(&acc, d.totalSeconds)
                for iv in d.intervals {
                    fnvMix(&acc, iv.startSec)
                    fnvMix(&acc, iv.endSec)
                }
            }
        }
        let digest = Int(truncatingIfNeeded: acc)
        return (lru.getOrBuild(DigestCacheKey(ints: [year, month, keys.count, total, count, digest], strings: [])) {
            InstrumentMath.buildMonthDiurnalProfile(days: days, year: year, month: month, binCount: 48, peakWindowBins: 4)
        }, digest)
    }
}

// MARK: - Shared Polar Bezel & Year Contour Primitives (Also Used by Views_Specimen)

private func polarGateWeekdayLetters(for language: AppLanguage) -> [String] {
    switch language {
    case .en:              return ["M", "T", "W", "T", "F", "S", "S"]
    case .zhHans, .zhHant: return ["一", "二", "三", "四", "五", "六", "日"]
    case .ja:              return ["月", "火", "水", "木", "金", "土", "日"]
    }
}

private func formatCompactHours(_ seconds: Int, prefix: String = "") -> String {
    guard seconds > 0 else { return prefix.isEmpty ? "0M" : "\(prefix)0M" }
    let hrs = Double(seconds) / 3600.0
    return hrs >= 1.0 ? String(format: "%@%.1fH", prefix, hrs) : String(format: "%@%dM", prefix, max(1, seconds / 60))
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

func drawYearContourLevels(in ctx: inout GraphicsContext, levels: [ContourLevel], pt: (Point2D) -> CGPoint, theme: AGYTheme, specimenStyle: Bool = false) {
    let total = levels.count
    for lvl in levels where !lvl.segments.isEmpty {
        var path = Path()
        for s in lvl.segments { path.addSegment(pt(s.a), pt(s.b)) }
        let norm = total > 1 ? Double(lvl.level) / Double(total - 1) : 1.0
        if lvl.level == total - 1 {
            if theme.isDark { ctx.stroke(path, with: .color(theme.accent.opacity(specimenStyle ? 0.22 : 0.18)), lineWidth: 3.2) }
            ctx.stroke(path, with: .color(theme.accent), lineWidth: specimenStyle ? 1.2 : 1.15)
        } else if !specimenStyle && lvl.level == total - 2 && total >= 2 {
            if theme.isDark { ctx.stroke(path, with: .color(theme.accent.opacity(0.11)), lineWidth: 2.3) }
            ctx.stroke(path, with: .color(theme.accent.opacity(0.84)), lineWidth: 0.95)
        } else if !specimenStyle && theme.isMultiColorSpectrum {
            ctx.stroke(path, with: .color(theme.elevationColor(normalized: norm).opacity((theme.isDark ? 0.42 : 0.38) + norm * 0.42)), lineWidth: 0.58 + CGFloat(norm) * 0.36)
        } else if norm < 0.55 {
            let t = norm / 0.55
            ctx.stroke(path, with: .color(theme.accentSecondary.opacity(0.24 + t * (specimenStyle ? 0.52 : 0.54))), lineWidth: specimenStyle ? 0.65 : (0.55 + CGFloat(t) * 0.25))
        } else {
            let t = (norm - 0.55) / 0.45
            ctx.stroke(path, with: .color(theme.accent.opacity((specimenStyle ? 0.45 : 0.46) + t * (specimenStyle ? 0.35 : 0.34))), lineWidth: specimenStyle ? 0.85 : (0.78 + CGFloat(t) * 0.14))
        }
    }
}

func drawYearFutureHatch(in ctx: inout GraphicsContext, cutoffX: CGFloat, size: CGSize, step: CGFloat = 5.2, theme: AGYTheme) {
    guard cutoffX < size.width else { return }
    let r = CGRect(x: cutoffX, y: 0, width: size.width - cutoffX, height: size.height)
    ctx.fillRect(r, color: theme.hairline.opacity(theme.isDark ? 0.16 : 0.12))
    var h = Path()
    h.addDiagonalHatch(in: r, step: step)
    ctx.stroke(h, with: .color(theme.hairline.opacity(theme.isDark ? 0.44 : 0.40)), lineWidth: 0.55)
}

private func drawMonthMeridians(in ctx: inout GraphicsContext, columns: [Int], size: CGSize, withTicks: Bool, theme: AGYTheme) {
    var meridians = Path(), ticks = Path()
    for col in columns where col > 0 {
        let mx = size.width * CGFloat(col) / 53
        meridians.addSegment(CGPoint(x: mx, y: 0), CGPoint(x: mx, y: size.height))
        if withTicks {
            ticks.addSegment(CGPoint(x: mx, y: 0), CGPoint(x: mx, y: 3.5))
            ticks.addSegment(CGPoint(x: mx, y: size.height - 3.5), CGPoint(x: mx, y: size.height))
        }
    }
    let mCol = theme.isMultiColorSpectrum ? theme.inkMuted : theme.inkSecondary
    ctx.stroke(meridians, with: .color(mCol.opacity(theme.isDark ? 0.18 : 0.14)), lineWidth: 0.6)
    ctx.strokeIfNonEmpty(ticks, color: mCol.opacity(theme.isDark ? 0.48 : 0.40), lineWidth: 0.7)
}

@discardableResult
private func drawYearNowDatum(in ctx: inout GraphicsContext, cutoffX: CGFloat, canvasWidth: CGFloat, height: CGFloat, showTag: Bool, topTick: Bool, bottomTick: Bool, theme: AGYTheme) -> CGRect? {
    let col = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
    ctx.strokeLine(CGPoint(x: cutoffX, y: 0), CGPoint(x: cutoffX, y: height), color: col.opacity(theme.isDark ? 0.90 : 0.84), lineWidth: 0.9, dash: [2.5, 2.0])
    if topTick { ctx.fillRect(CGRect(x: cutoffX - 1.25, y: 0, width: 2.5, height: 2), color: col) }
    if bottomTick { ctx.fillRect(CGRect(x: cutoffX - 1.25, y: height - 2, width: 2.5, height: 2), color: col) }
    guard showTag else { return nil }
    let r = CGRect(x: cutoffX > canvasWidth - 36 ? max(2, cutoffX - 24) : min(max(2, canvasWidth - 23), cutoffX + 3), y: 3.5, width: 21, height: 9.5)
    ctx.fillRect(r, color: theme.canvas.opacity(0.95))
    ctx.strokeRect(r, color: col.opacity(0.78), lineWidth: 0.65)
    ctx.drawMono("NOW", size: 6, weight: .bold, color: col, at: CGPoint(x: r.midX, y: r.midY), tracking: 0.3)
    return r
}

// MARK: - 1. 24h Polar Chronometer (Week 1A)

@MainActor private let polarSweepArtworkCache = TelemetryArtworkCache(maxEntries: 2, observeMemoryPressure: false)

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

struct PolarChronometerWeekChart: View {
    @ObservedObject var store: UsageStore
    let timeData: TimeData

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var inspection = PolarChronometerInspectionState()

    private let dialHeight: CGFloat = 236, outerRadius: CGFloat = 82, ringStep: CGFloat = 7.4, weekendGap: CGFloat = 3.2, gateHalfW: CGFloat = 6.8
    private func ringR(_ idx: Int) -> CGFloat {
        CGFloat(InstrumentMath.polarRingRadius(dayIndex: idx, outerRadius: Double(outerRadius), ringStep: Double(ringStep), weekendGap: Double(weekendGap)))
    }
    private func releaseCursors() {
        PointingCursorCoordinator.shared.setPointing(false, token: "polar-dial-arc")
        for i in 0..<7 { PointingCursorCoordinator.shared.setPointing(false, token: "polar-ledger-\(i)") }
    }

    var body: some View {
        let prefix = String(format: "%04d-%02d-", store.viewingYear, store.viewingMonth)
        let weeks = TimeLogic.weeksOfMonth(year: store.viewingYear, month: store.viewingMonth)
        let selIdx = store.resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) }
        let dayKeys = store.resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        let rendered = TimeLogic.renderedDayKeys(dayKeys, monthPrefix: prefix, days: timeData.days), todayKey = AppDate.dayKey(Date())
        let weekTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: rendered)
        let arcs = PolarWeekArcsCache.arcs(dayKeys: dayKeys, days: timeData.days, monthPrefix: prefix)
        let peakArc = arcs.filter { $0.inMonth && $0.interval.durationSeconds > 0 }.max { $0.interval.durationSeconds < $1.interval.durationSeconds }
        let symbols = mondayFirstWeekdaySymbols(loc), inScope = inspection.scopeDayKeys.isEmpty || inspection.scopeDayKeys == dayKeys
        let hoveredArc = inScope ? inspection.hoveredArc.flatMap { arcs.contains($0) ? $0 : nil } : nil
        let hoveredDayKey = inScope ? inspection.hoveredDayKey : nil, pinnedDayKey = inScope ? inspection.pinnedDayKey : nil
        let effectiveDayKey: String? = inScope ? (inspection.hoveredArc.map { arcs.contains($0) ? $0.dayKey : inspection.pinnedDayKey } ?? inspection.effectiveDayKey) : nil

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeWeekTotal"), TimeLogic.formatDurationShort(weekTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(weekTotal / TimeLogic.avgDivisor(dayKeys: dayKeys, todayKey: todayKey, renderedCount: rendered.count))),
                (loc("timeLongest"), TimeLogic.formatDurationShort(TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: rendered))),
            ])
            VStack(spacing: 6) {
                PlateHeaderRow(index: "03.1", title: loc("polarClockTitle")) {
                    TelemetryStepper(label: "\(shortMonthDay(dayKeys.first ?? "")) – \(shortMonthDay(dayKeys.last ?? ""))",
                                     canDecrement: (selIdx ?? 0) > 0, canIncrement: selIdx.map { $0 < weeks.count - 1 } ?? false,
                                     onDecrement: { store.navigateTimeWeek(offset: -1) }, onIncrement: { store.navigateTimeWeek(offset: 1) })
                }
                chronometerStage(arcs: arcs, dayKeys: dayKeys, todayKey: todayKey, symbols: symbols, peakArc: peakArc,
                                 hoveredArc: hoveredArc, hoveredDayKey: hoveredDayKey, pinnedDayKey: pinnedDayKey, effectiveDayKey: effectiveDayKey)
                    .frame(maxWidth: .infinity).frame(height: dialHeight)
                hoverReadoutRow(dayKeys: dayKeys, symbols: symbols, peakArc: peakArc, hoveredArc: hoveredArc,
                                hoveredDayKey: hoveredDayKey, pinnedDayKey: pinnedDayKey, effectiveDayKey: effectiveDayKey)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 7)

            HairlineRule(showCrosshairs: false)
            weekdayLedgerStrip(arcs: arcs, dayKeys: dayKeys, todayKey: todayKey, symbols: symbols, peakDayKey: peakArc?.dayKey,
                               hoveredArc: hoveredArc, hoveredDayKey: hoveredDayKey, pinnedDayKey: pinnedDayKey)
            HairlineRule(showCrosshairs: false)
            SpecimenColophon(note: "* Concentric 24-hour chronometer · 00:00 meridian index (01 Mon outer → 07 Sun inner)", figure: "FIG. 03")
        }
        .onAppear { inspection.reconcile(dayKeys: dayKeys, validArcs: arcs) }
        .onChange(of: dayKeys) { if inspection.reconcile(dayKeys: $0, validArcs: arcs) { releaseCursors() } }
        .onChange(of: arcs) { inspection.reconcile(dayKeys: dayKeys, validArcs: $0) }
        .onChange(of: isPanelVisible) {
            if !$0 {
                releaseCursors()
                inspection.reset()
            }
        }
        .onDisappear {
            releaseCursors()
            inspection.reset()
        }
    }

    private func hoverReadoutRow(dayKeys: [String], symbols: [String], peakArc: PolarArc?, hoveredArc: PolarArc?, hoveredDayKey: String?, pinnedDayKey: String?, effectiveDayKey: String?) -> some View {
        HStack(spacing: 6) {
            if let h = hoveredArc {
                Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                monoText("\(shortMonthDay(h.dayKey)) · \(TimeLogic.formatClock(h.interval.startSec))–\(TimeLogic.formatClock(h.interval.endSec))", 8.5, weight: .medium, color: theme.inkPrimary, tabular: true)
                Spacer(minLength: 4)
                monoText(TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased(), 8.5, weight: .semibold, color: theme.accent, tabular: true)
            } else if let key = effectiveDayKey, let idx = dayKeys.firstIndex(of: key) {
                let sym = (symbols.indices.contains(idx) ? symbols[idx] : "").uppercased(), total = timeData.days[key]?.totalSeconds ?? 0
                Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                if hoveredArc == nil && hoveredDayKey == nil && pinnedDayKey != nil {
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
                if let pk = peakArc {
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

    private func chronometerStage(arcs: [PolarArc], dayKeys: [String], todayKey: String, symbols: [String], peakArc: PolarArc?, hoveredArc: PolarArc?, hoveredDayKey: String?, pinnedDayKey: String?, effectiveDayKey: String?) -> some View {
        let showsToday = dayKeys.contains(todayKey), hubR = ringR(6) - 6.8
        let hubFocus: (top: String, bottom: String)? = hoveredArc.map { h in
            ((symbols.indices.contains(h.dayIndex) ? symbols[h.dayIndex] : "").uppercased(), TimeLogic.formatDurationShort(h.interval.durationSeconds).uppercased())
        } ?? effectiveDayKey.flatMap { key in
            dayKeys.firstIndex(of: key).map { idx in
                let tot = timeData.days[key]?.totalSeconds ?? 0
                return ((symbols.indices.contains(idx) ? symbols[idx] : "").uppercased(), tot > 0 ? TimeLogic.formatDurationShort(tot).uppercased() : "0M")
            }
        }
        return GeometryReader { geo in
            ZStack {
                CachedTelemetryArtwork(key: TelemetryArtKey("polarBezel", ints: [Int((outerRadius * 10).rounded()), Int((hubR * 10).rounded())], theme: theme.cacheKey), width: dialHeight, height: dialHeight) {
                    Canvas { ctx, size in
                        var c = ctx
                        let bezelR = outerRadius + 7.5
                        drawPolarBezel(in: &c, center: CGPoint(x: size.width * 0.5, y: size.height * 0.5), bezelR: bezelR, compassR: bezelR + 4.4, hubR: hubR, detailed: true, theme: theme)
                    }
                }
                .allowsHitTesting(false)
                if TelemetryAnimationGate.shouldAnimate(active: showsToday, panelVisible: isPanelVisible, reduceMotion: reduceMotion, staticRender: isStaticRender) {
                    TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 30.0)) { polarSweepLayer(now: $0.date, showsToday: true, hubR: hubR) }
                } else { polarSweepLayer(now: Date(), showsToday: showsToday, hubR: hubR) }
                polarActivityCanvas(arcs: arcs, dayKeys: dayKeys, symbols: symbols, todayKey: todayKey, peakArc: peakArc,
                                    hoveredArc: hoveredArc, hoveredDayKey: hoveredDayKey, pinnedDayKey: pinnedDayKey, hubFocus: hubFocus, hubR: hubR)
            }
            .frame(width: geo.size.width, height: geo.size.height).contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                if case .active(let pt) = phase {
                    inspection.reconcile(dayKeys: dayKeys, validArcs: arcs)
                    let hit = InstrumentMath.hitTestPolarArc(dx: Double(pt.x - geo.size.width * 0.5), dy: Double(pt.y - geo.size.height * 0.5),
                                                             outerRadius: Double(outerRadius), ringStep: Double(ringStep), ringCount: 7, weekendGap: Double(weekendGap), arcs: arcs)
                    PointingCursorCoordinator.shared.setPointing(hit != nil, token: "polar-dial-arc")
                    if inspection.hoveredArc != hit {
                        if let nextIdx = hit?.dayIndex, nextIdx != inspection.hoveredArc?.dayIndex { CraftEngine.shared.perform(.chronometerCrown, enabled: hapticsEnabled && !isStaticRender) }
                        inspection.setHoveredArc(hit)
                    }
                } else {
                    PointingCursorCoordinator.shared.setPointing(false, token: "polar-dial-arc")
                    inspection.setHoveredArc(nil)
                }
            }
            .onTapGesture {
                inspection.reconcile(dayKeys: dayKeys, validArcs: arcs)
                if let pinned = inspection.tapDial() { CraftEngine.shared.perform(pinned ? .chronometerPin : .chronometerUnpin, enabled: hapticsEnabled && !isStaticRender) }
            }
            .onDisappear { PointingCursorCoordinator.shared.setPointing(false, token: "polar-dial-arc") }
        }
    }

    private func polarSweepLayer(now: Date, showsToday: Bool, hubR: CGFloat) -> some View {
        let c = AppDate.gregorian.dateComponents([.hour, .minute], from: now), nowMin = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let nowSec = nowMin * 60, nowAng = InstrumentMath.polarAngle(secondsOfDay: nowSec)
        return CachedTelemetryArtwork(key: TelemetryArtKey("polarSweep", ints: [nowMin, showsToday ? 1 : 0, Int((hubR * 10).rounded())], theme: theme.cacheKey),
                                      width: dialHeight, height: dialHeight, cache: polarSweepArtworkCache) {
            Canvas { ctx, size in
                let cx = size.width * 0.5, cy = size.height * 0.5, center = CGPoint(x: cx, y: cy)
                let bezelR = outerRadius + 7.5, sweepCol = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
                if showsToday {
                    let trail = 0.28
                    var sweep = Path(), dense = Path(), soft = Path()
                    sweep.move(to: center)
                    sweep.addArc(center: center, radius: bezelR, startAngle: .radians(nowAng - trail), endAngle: .radians(nowAng), clockwise: false)
                    sweep.closeSubpath()
                    ctx.fill(sweep, with: .color(sweepCol.opacity(theme.isDark ? 0.11 : 0.065)))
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
                            if eff < 0.095 { dense.addRect(r) } else { soft.addRect(r) }
                        }
                    }
                    ctx.fillIfNonEmpty(soft, color: sweepCol.opacity(theme.isDark ? 0.34 : 0.25))
                    ctx.fillIfNonEmpty(dense, color: sweepCol.opacity(theme.isDark ? 0.64 : 0.52))
                    if theme.isDark { ctx.strokeRadial(center: center, angle: nowAng, r0: hubR, r1: bezelR, color: sweepCol.opacity(0.26), lineWidth: 3) }
                    ctx.strokeRadial(center: center, angle: nowAng, r0: hubR, r1: bezelR, color: sweepCol, lineWidth: 1.1)
                    ctx.fillRect(.centered(at: CGPoint(x: cx + CGFloat(cos(nowAng)) * bezelR, y: cy + CGFloat(sin(nowAng)) * bezelR), size: 3.5), color: sweepCol)
                }
                ctx.fillCircle(at: center, radius: hubR, color: theme.canvas)
                ctx.strokeCircle(at: center, radius: hubR, color: showsToday ? sweepCol.opacity(0.82) : theme.hairlineStrong.opacity(0.85), lineWidth: showsToday ? 0.9 : 0.75)
                ctx.strokeCircle(at: center, radius: hubR - 2.6, color: theme.hairline.opacity(0.45), lineWidth: 0.45)
                ctx.strokeLine(CGPoint(x: cx - 10, y: cy + 2), CGPoint(x: cx + 10, y: cy + 2), color: theme.hairline.opacity(0.75), lineWidth: 0.5)
                ctx.drawMono(TimeLogic.formatClock(nowSec), size: 9, weight: .semibold, color: theme.inkPrimary, at: CGPoint(x: cx, y: cy - 4.2))
                ctx.drawMono("24H", size: 6.4, weight: .medium, color: showsToday ? sweepCol.opacity(0.88) : theme.inkMuted, at: CGPoint(x: cx, y: cy + 7.2), tracking: 0.8)
            }
            .allowsHitTesting(false)
        }
        .allowsHitTesting(false)
    }

    private func polarActivityCanvas(arcs: [PolarArc], dayKeys: [String], symbols: [String], todayKey: String, peakArc: PolarArc?, hoveredArc: PolarArc?, hoveredDayKey: String?, pinnedDayKey: String?, hubFocus: (top: String, bottom: String)?, hubR: CGFloat) -> some View {
        let gateLetters = polarGateWeekdayLetters(for: loc.language)
        return Canvas { ctx, size in
            drawPolarActivity(in: ctx, size: size, arcs: arcs, dayKeys: dayKeys, symbols: symbols, todayKey: todayKey, peakArc: peakArc, hoveredArc: hoveredArc, hoveredDayKey: hoveredDayKey, pinnedDayKey: pinnedDayKey, hubFocus: hubFocus, hubR: hubR, gateLetters: gateLetters)
        }
        .allowsHitTesting(false)
    }

    private func drawPolarActivity(in ctx: GraphicsContext, size: CGSize, arcs: [PolarArc], dayKeys: [String], symbols: [String], todayKey: String, peakArc: PolarArc?, hoveredArc: PolarArc?, hoveredDayKey: String?, pinnedDayKey: String?, hubFocus: (top: String, bottom: String)?, hubR: CGFloat, gateLetters: [String]) {
            let cx = size.width * 0.5, cy = size.height * 0.5, center = CGPoint(x: cx, y: cy), bezelR = outerRadius + 7.5
            let labelR = bezelR + 11.8, railOffset: CGFloat = 2.0, sepR = (ringR(4) + ringR(5)) * 0.5 + 0.4
            let activeUserKey = hoveredArc?.dayKey ?? hoveredDayKey ?? pinnedDayKey, anyFocus = (activeUserKey != nil)
            let gateIdx = (activeUserKey ?? (dayKeys.contains(todayKey) ? todayKey : nil)).flatMap { dayKeys.firstIndex(of: $0) }
            func addGated(_ path: inout Path, r: CGFloat) {
                let gap = asin(min(0.95, Double(gateHalfW / r)))
                path.addArcSegment(center: center, radius: r, start: -Double.pi * 0.5 + gap, end: Double.pi * 1.5 - gap)
            }

            var wkRings = Path(), weRings = Path(), accRings = Path(), sepRing = Path()
            for i in 0..<7 {
                if gateIdx == i { addGated(&accRings, r: ringR(i)) } else if i >= 5 { addGated(&weRings, r: ringR(i)) } else { addGated(&wkRings, r: ringR(i)) }
            }
            addGated(&sepRing, r: sepR)
            ctx.stroke(wkRings, with: .color(theme.hairline.opacity(0.68)), lineWidth: 0.6)
            ctx.stroke(weRings, with: .color(theme.hairline.opacity(0.55)), lineWidth: 0.55)
            ctx.strokeIfNonEmpty(sepRing, color: theme.hairlineStrong.opacity(theme.isDark ? 0.62 : 0.52), lineWidth: 0.65, dash: [2.2, 2.8])
            ctx.strokeIfNonEmpty(accRings, color: theme.accent.opacity(anyFocus ? (theme.isDark ? 0.58 : 0.48) : (theme.isDark ? 0.52 : 0.42)), lineWidth: 0.9)

            var outMonth = Path(), wk = PolarArcBatch(), we = PolarArcBatch(), pk = PolarArcBatch(), td = PolarArcBatch(), foc = PolarArcBatch()
            var byModel: [ModelClass: PolarArcBatch] = [:]
            for arc in arcs {
                let r = ringR(arc.dayIndex)
                if hoveredArc == arc || (hoveredArc == nil && activeUserKey != nil && activeUserKey == arc.dayKey) { foc.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset) }
                else if !arc.inMonth { outMonth.addArcSegment(center: center, radius: r, start: arc.startAngle, end: arc.endAngle) }
                else if arc.dayKey == todayKey && !anyFocus { td.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset) }
                else if arc == peakArc && !theme.isMultiColorSpectrum { pk.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset) }
                else if theme.isMultiColorSpectrum {
                    let raw = arc.interval.model ?? ""
                    let mc = raw.isEmpty ? .other : (ModelClass(rawValue: raw.lowercased()) ?? ModelClass.classify(raw))
                    byModel[mc, default: PolarArcBatch()].append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset)
                } else if arc.dayIndex >= 5 { we.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset) }
                else { wk.append(center: center, radius: r, start: arc.startAngle, end: arc.endAngle, railOffset: railOffset) }
            }
            ctx.strokeIfNonEmpty(outMonth, color: theme.inkMuted.opacity(anyFocus ? 0.14 : 0.28), lineWidth: 1.8)
            if theme.isMultiColorSpectrum {
                for mc in ModelClass.allCases {
                    let c = theme.modelColor(mc)
                    byModel[mc]?.stroke(in: ctx, mainColor: c.opacity(anyFocus ? 0.22 : 0.78), mainW: 2.25, railColor: c.opacity(anyFocus ? 0.11 : 0.40), railW: 0.5, ticksColor: c.opacity(anyFocus ? 0.11 : 0.44), ticksW: 0.48)
                }
            } else {
                wk.stroke(in: ctx, mainColor: theme.inkPrimary.opacity(anyFocus ? (theme.isDark ? 0.24 : 0.22) : (theme.isDark ? 0.74 : 0.70)), mainW: 2.2,
                          railColor: theme.inkPrimary.opacity(anyFocus ? 0.12 : (theme.isDark ? 0.36 : 0.34)), railW: 0.5, ticksColor: theme.inkPrimary.opacity(anyFocus ? 0.12 : (theme.isDark ? 0.42 : 0.40)), ticksW: 0.48)
                we.stroke(in: ctx, mainColor: theme.inkSecondary.opacity(anyFocus ? (theme.isDark ? 0.22 : 0.20) : (theme.isDark ? 0.68 : 0.66)), mainW: 2.1,
                          railColor: theme.inkSecondary.opacity(anyFocus ? 0.11 : (theme.isDark ? 0.34 : 0.32)), railW: 0.5, ticksColor: theme.inkSecondary.opacity(anyFocus ? 0.11 : (theme.isDark ? 0.38 : 0.36)), ticksW: 0.48)
                pk.stroke(in: ctx, mainColor: theme.inkPrimary.opacity(anyFocus ? 0.30 : 0.96), mainW: 2.55, railColor: theme.accentSecondary.opacity(anyFocus ? 0.28 : 0.88), railW: 0.7, ticksColor: theme.inkPrimary.opacity(anyFocus ? 0.18 : 0.60), ticksW: 0.52)
            }
            td.stroke(in: ctx, mainColor: theme.accent, mainW: 2.7, railColor: theme.accent.opacity(0.68), railW: 0.6, ticksColor: theme.accent.opacity(0.75), ticksW: 0.55, glowColor: theme.accent.opacity(theme.isDark ? 0.26 : 0.14), glowW: theme.isDark ? 5.8 : 5.2)
            foc.stroke(in: ctx, mainColor: theme.accent, mainW: 2.85, railColor: theme.accent.opacity(0.76), railW: 0.62, ticksColor: theme.accent.opacity(0.76), ticksW: 0.58, glowColor: theme.accent.opacity(theme.isDark ? 0.30 : 0.16), glowW: 6.4)

            if let peak = peakArc {
                let pAlpha: Double = (!anyFocus || hoveredArc == peak || (hoveredArc == nil && activeUserKey == peak.dayKey)) ? 1.0 : 0.34
                let pR = ringR(peak.dayIndex), mid = (peak.startAngle + peak.endAngle) * 0.5, cm = CGFloat(cos(mid)), sm = CGFloat(sin(mid)), pCol = theme.accentSecondary
                ctx.strokeRadial(center: center, angle: mid, r0: pR + railOffset + 1.6, r1: bezelR + 1.2, color: pCol.opacity(0.76 * pAlpha), lineWidth: 0.75, dash: [2, 2])
                var dm = Path()
                dm.addDiamond(at: CGPoint(x: cx + cm * pR, y: cy + sm * pR), radius: 3.2)
                ctx.fill(dm, with: .color(theme.canvas))
                ctx.stroke(dm, with: .color(pCol.opacity(pAlpha)), lineWidth: 1.2)
                let tipR = bezelR + 1.4, baseR = bezelR + 6.0
                ctx.fillTriangle(CGPoint(x: cx + cm * tipR, y: cy + sm * tipR), CGPoint(x: cx + cm * baseR - sm * 2.5, y: cy + sm * baseR + cm * 2.5),
                                 CGPoint(x: cx + cm * baseR + sm * 2.5, y: cy + sm * baseR - cm * 2.5), color: pCol.opacity(pAlpha))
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
                    ctx.stroke(ldr, with: .color(pCol.opacity(0.75 * pAlpha)), lineWidth: 0.7)
                    ctx.fillRect(tagRect, color: theme.canvas.opacity(0.96))
                    ctx.fillRect(tagRect, color: pCol.opacity((theme.isDark ? 0.14 : 0.08) * pAlpha))
                    ctx.strokeRect(tagRect, color: pCol.opacity(0.78 * pAlpha), lineWidth: 0.75)
                    ctx.drawMono(formatCompactHours(peak.interval.durationSeconds, prefix: "PK "), size: 7.3, weight: .bold, color: pCol.opacity(pAlpha), at: CGPoint(x: tagRect.midX, y: tagRect.midY))
                    let sym = (symbols.indices.contains(peak.dayIndex) ? symbols[peak.dayIndex] : "").uppercased()
                    ctx.drawMono("\(sym) \(TimeLogic.formatClock(peak.interval.startSec))–\(TimeLogic.formatClock(peak.interval.endSec))", size: 6.2, weight: .medium,
                                 color: theme.inkSecondary.opacity(0.86 * pAlpha), at: CGPoint(x: tagRect.midX, y: tagRect.maxY + 6.5))
                }
            }
            if let h = hoveredArc {
                let r = ringR(h.dayIndex), mid = (h.startAngle + h.endAngle) * 0.5
                ctx.fillRect(.centered(at: CGPoint(x: cx + CGFloat(cos(mid)) * r, y: cy + CGFloat(sin(mid)) * r), size: 3.6), color: theme.inkPrimary)
                ctx.strokeRadial(center: center, angle: mid, r0: bezelR - 2, r1: bezelR + 3.6, color: theme.accent, lineWidth: 1.1)
            }

            let gTop = cy - (outerRadius + 4), gBot = cy - (hubR + 1.6)
            ctx.fillRect(CGRect(x: cx - gateHalfW, y: gTop, width: gateHalfW * 2, height: gBot - gTop), color: theme.canvas.opacity(0.96))
            var rails = Path()
            for sx in [-gateHalfW, gateHalfW] {
                rails.addSegment(CGPoint(x: cx + sx, y: gTop), CGPoint(x: cx + sx, y: gBot))
                rails.addSegment(CGPoint(x: cx + sx - 1.5, y: gTop), CGPoint(x: cx + sx + 1.5, y: gTop))
            }
            ctx.stroke(rails, with: .color(theme.hairlineStrong.opacity(0.65)), lineWidth: 0.55)
            ctx.strokeLine(CGPoint(x: cx - gateHalfW - 1.6, y: cy - sepR), CGPoint(x: cx + gateHalfW + 1.6, y: cy - sepR), color: theme.hairlineStrong.opacity(0.85), lineWidth: 0.65)
            for i in 0..<7 {
                let ly = cy - ringR(i), hi = (gateIdx == i)
                if hi {
                    ctx.fillRect(CGRect(x: cx - gateHalfW + 0.6, y: ly - 3.3, width: gateHalfW * 2 - 1.2, height: 6.6), color: theme.accent.opacity(theme.isDark ? 0.22 : 0.14))
                    for sx in [-gateHalfW, gateHalfW] { ctx.fillRect(.centered(at: CGPoint(x: cx + sx, y: ly), size: 2.2), color: theme.accent) }
                }
                ctx.drawMono(gateLetters.indices.contains(i) ? gateLetters[i] : "", size: hi ? 6.2 : 5.8, weight: hi ? .bold : .medium,
                             color: hi ? theme.accent : (i >= 5 ? theme.inkMuted : theme.inkSecondary), at: CGPoint(x: cx, y: ly))
            }
            if let focus = hubFocus {
                ctx.fillCircle(at: center, radius: hubR, color: theme.canvas)
                ctx.strokeCircle(at: center, radius: hubR, color: theme.accent.opacity(0.92), lineWidth: 0.95)
                ctx.strokeCircle(at: center, radius: hubR - 2.6, color: theme.accent.opacity(0.28), lineWidth: 0.45)
                ctx.strokeLine(CGPoint(x: cx - 10, y: cy + 0.5), CGPoint(x: cx + 10, y: cy + 0.5), color: theme.hairline.opacity(0.80), lineWidth: 0.5)
                ctx.drawMono(focus.top, size: 7, weight: .semibold, color: theme.inkSecondary, at: CGPoint(x: cx, y: cy - 6), tracking: 0.5)
                ctx.drawMono(focus.bottom, size: 8.6, weight: .bold, color: theme.accent, at: CGPoint(x: cx, y: cy + 7))
            }
    }

    private func weekdayLedgerStrip(arcs: [PolarArc], dayKeys: [String], todayKey: String, symbols: [String], peakDayKey: String?, hoveredArc: PolarArc?, hoveredDayKey: String?, pinnedDayKey: String?) -> some View {
        let anyFocus = (hoveredArc != nil || hoveredDayKey != nil || pinnedDayKey != nil)
        return HStack(spacing: 0) {
            ForEach(Array(dayKeys.enumerated()), id: \.element) { idx, key in
                let total = timeData.days[key]?.totalSeconds ?? 0, isToday = (key == todayKey), isPinned = (pinnedDayKey == key)
                let focused = isPinned || hoveredDayKey == key || hoveredArc?.dayKey == key || (!anyFocus && isToday)
                VStack(spacing: 2) {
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
                .contentShape(Rectangle())
                .pointingCursor("polar-ledger-\(idx)") { inside in
                    inspection.reconcile(dayKeys: dayKeys, validArcs: arcs)
                    let prev = inspection.hoveredDayKey
                    inspection.setHoveredDay(key, inside: inside)
                    if inside && inspection.hoveredDayKey == key && prev != key { CraftEngine.shared.perform(.chronometerCrown, enabled: hapticsEnabled && !isStaticRender) }
                }
                .onTapGesture {
                    inspection.reconcile(dayKeys: dayKeys, validArcs: arcs)
                    CraftEngine.shared.perform(inspection.togglePin(dayKey: key) ? .chronometerPin : .chronometerUnpin, enabled: hapticsEnabled && !isStaticRender)
                }
                if idx < dayKeys.count - 1 {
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

// MARK: - 2. Year Topographic Contour Field (Year 3A)

struct TopographicYearContourChart: View {
    @ObservedObject var store: UsageStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var inspection = ChartInspectionState<Int, YearContourHoverTarget>(scope: 0)

    private var activeHover: YearContourHoverTarget? { inspection.scope == store.viewingTimeYear ? inspection.target : nil }
    private static let leftAxisW: CGFloat = 16, plotH: CGFloat = 164, padY: CGFloat = 12

    var body: some View {
        YearPhaseContainer(store: store) { yearContourContent($0) }
            .syncInspection($inspection, scope: store.viewingTimeYear, panelVisible: isPanelVisible)
    }

    @ViewBuilder
    private func yearContourContent(_ days: [String: Int]) -> some View {
        let year = store.viewingTimeYear, now = Date()
        let cutoff = (year == AppDate.gregorian.component(.year, from: now)) ? AppDate.dayKey(now) : nil
        let summary = TimeLogic.yearSummary(days: days, year: year)
        let field = YearContourFieldCache.field(days: days, year: year, totalSeconds: summary.totalSeconds, cutoffDayKey: cutoff)
        let startMonday = TimeLogic.yearGridStartMonday(year: year), monthCols = TimeLogic.monthLabelColumns(year: year)
        let monthlyHours = InstrumentMath.yearMonthlyHours(days: days, year: year), yearPrefix = String(format: "%04d-", year), noDataLabel = loc("noData").uppercased()
        let artKey = TelemetryArtKey("yearContour", ints: [year, summary.totalSeconds, summary.activeDays, Int((field.maxHours * 100).rounded()), YearContourFieldCache.dataDigest(days: days)],
                                     strings: [cutoff ?? "", loc.language.rawValue, noDataLabel], theme: theme.cacheKey)

        TimeKpiStrip(items: [
            (loc("timeYearTotal"), TimeLogic.formatDurationShort(summary.totalSeconds)),
            (loc("timeActiveDays"), String(format: loc("daysUnitFmt"), summary.activeDays)),
            (loc("timeStreak"), String(format: loc("daysUnitFmt"), summary.longestStreakDays)),
        ])
        VStack(alignment: .leading, spacing: 5) {
            PlateHeaderRow(index: "03.3", title: "\(loc("yearContourTitle")) // \(year)") {
                if let key = activeHover?.dayKey {
                    monoText("\(TimeDateFormatters.displayDate(key, languageCode: loc.language.rawValue)) · \(TimeLogic.formatDurationShort(days[key] ?? 0).uppercased())", 8, weight: .semibold, color: theme.accent, tabular: true)
                } else if field.maxHours > 0 {
                    monoText(String(format: "%@ %.1fH", loc("peakTag"), field.maxHours), 8, weight: .medium, color: theme.inkSecondary, tabular: true)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    ForEach(monthCols, id: \.month) { e in
                        monoText(shortMonthNames[e.month - 1], 7, weight: .medium, color: theme.isMultiColorSpectrum ? theme.inkSecondary : theme.inkSecondary.opacity(0.88), tracking: 0.3)
                            .offset(x: geo.size.width * CGFloat(e.col) / 53.0)
                    }
                }
            }
            .frame(height: 10).padding(.leading, Self.leftAxisW)

            VStack(spacing: -0.75) {
                HStack(alignment: .top, spacing: 0) {
                    weekdayYAxisRuler
                    GeometryReader { geo in
                        ZStack {
                            CachedTelemetryArtwork(key: artKey, width: geo.size.width, height: geo.size.height) {
                                staticContourCanvas(field: field, monthColumns: monthCols.map(\.col), noDataLabel: noDataLabel)
                            }
                            .allowsHitTesting(false)
                            Canvas { ctx, sz in
                                guard let hp = activeHover?.normPos else { return }
                                let hx = CGFloat(hp.x) * sz.width, hy = Self.padY + CGFloat(hp.y) * max(1, sz.height - Self.padY * 2)
                                ctx.strokeLine(CGPoint(x: hx, y: 0), CGPoint(x: hx, y: sz.height), color: theme.accent.opacity(0.62), lineWidth: 0.75)
                                ctx.strokeLine(CGPoint(x: 0, y: hy), CGPoint(x: sz.width, y: hy), color: theme.accent.opacity(0.62), lineWidth: 0.75)
                                ctx.fillRect(.centered(at: CGPoint(x: hx, y: hy), size: 3.5), color: theme.accent)
                            }
                            .allowsHitTesting(false)
                        }
                        .overlay(Rectangle().stroke(theme.hairline.opacity(0.85), lineWidth: 0.75).allowsHitTesting(false))
                        .contentShape(Rectangle())
                        .onContinuousHover(coordinateSpace: .local) { phase in
                            if case .active(let pt) = phase,
                               let cell = InstrumentMath.yearContourCell(x: Double(pt.x), y: Double(pt.y), width: Double(geo.size.width), height: Double(geo.size.height), padY: Double(Self.padY)),
                               !(field.cutoffNormX.map { cell.normX > $0 } ?? false),
                               let key = startMonday.flatMap({ TimeLogic.dayKey(col: cell.col, row: cell.row, startMonday: $0) }),
                               key.hasPrefix(yearPrefix), !(cutoff.map { key > $0 } ?? false) {
                                inspection.syncScope(year)
                                let prev = inspection.target?.dayKey, next = YearContourHoverTarget(dayKey: key, normX: cell.normX, normY: cell.normY)
                                if inspection.target != next {
                                    inspection.setTarget(next)
                                    if prev != key, (days[key] ?? 0) > 0 { CraftEngine.shared.perform(field.peaks.contains { $0.dayKey == key } ? .contourPeakLock : .contourRidgeStep, enabled: hapticsEnabled) }
                                }
                            } else if activeHover != nil { inspection.reset() }
                        }
                    }
                    .frame(height: Self.plotH)
                }
                monthlyElevationStrip(monthCols: monthCols, monthlyHours: monthlyHours, cutoffNormX: field.cutoffNormX)
            }
            HStack {
                monoText("ISO // 12-BAND + MO Σ", 7.2, color: theme.inkMuted, tracking: 0.5)
                Spacer()
                HStack(spacing: 4) {
                    monoText(loc("timeLess").uppercased(), 7, color: theme.inkMuted)
                    HStack(spacing: 2.5) {
                        let swatches: [(Color, CGFloat)] = theme.isMultiColorSpectrum
                            ? [(theme.accentQuaternary, 1.0), (theme.accentTertiary, 1.1), (theme.accentSecondary, 1.25), (theme.accent, 1.5)]
                            : [(theme.accentSecondary.opacity(0.38), 0.75), (theme.accentSecondary.opacity(0.78), 0.95), (theme.accent.opacity(0.68), 1.15), (theme.accent, 1.5)]
                        ForEach(Array(swatches.enumerated()), id: \.offset) { Rectangle().fill($0.element.0).frame(width: 8, height: $0.element.1) }
                    }
                    monoText(loc("timeMore").uppercased(), 7, color: theme.inkMuted)
                }
            }
            .frame(height: 11).padding(.top, 1)
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
        HairlineRule(showCrosshairs: false)
        SpecimenColophon(note: "* Contours of daily active density (Mon–Sun) & monthly totals", figure: "FIG. 03")
    }

    private var weekdayYAxisRuler: some View {
        let innerH = max(20, Self.plotH - Self.padY * 2), letters = polarGateWeekdayLetters(for: loc.language)
        return Canvas { ctx, sz in
            var ticks = Path()
            for r in 0..<7 {
                let ry = Self.padY + ((CGFloat(r) + 0.5) / 7.0) * innerH
                ticks.addSegment(CGPoint(x: sz.width - (r % 2 == 0 ? 3.0 : 1.6), y: ry), CGPoint(x: sz.width, y: ry))
            }
            ctx.stroke(ticks, with: .color(theme.hairlineStrong.opacity(0.72)), lineWidth: 0.65)
            let wy = Self.padY + (5.0 / 7.0) * innerH
            ctx.strokeLine(CGPoint(x: sz.width - 4.2, y: wy), CGPoint(x: sz.width, y: wy), color: theme.accentSecondary.opacity(0.60), lineWidth: 0.7)
            for r in [0, 2, 4, 6] {
                ctx.drawMono(letters[r], size: 6.6, weight: .medium, color: r == 6 ? theme.inkMuted : theme.inkSecondary, at: CGPoint(x: sz.width - 9.2, y: Self.padY + ((CGFloat(r) + 0.5) / 7.0) * innerH))
            }
        }
        .frame(width: Self.leftAxisW, height: Self.plotH).allowsHitTesting(false)
    }

    private func monthlyElevationStrip(monthCols: [(month: Int, col: Int)], monthlyHours: [Double], cutoffNormX: Double?) -> some View {
        HStack(spacing: 0) {
            Canvas { ctx, sz in
                ctx.strokeLine(CGPoint(x: sz.width - 3, y: sz.height - 2.5), CGPoint(x: sz.width, y: sz.height - 2.5), color: theme.hairlineStrong.opacity(0.72), lineWidth: 0.65)
                ctx.drawMono("MO", size: 6, weight: .semibold, color: theme.inkSecondary.opacity(0.88), at: CGPoint(x: sz.width - 9.2, y: sz.height * 0.5 - 3.6))
                ctx.drawMono("HR", size: 5.4, color: theme.inkMuted, at: CGPoint(x: sz.width - 9.2, y: sz.height * 0.5 + 3.8))
            }
            .frame(width: Self.leftAxisW, height: 32)
            Canvas { context, sz in
                var ctx = context
                let w = sz.width, h = sz.height, baseY = h - 2.5, maxBarH = max(6, baseY - 12), cutoffX = cutoffNormX.map { CGFloat($0) * w }
                if let cx = cutoffX { drawYearFutureHatch(in: &ctx, cutoffX: cx, size: sz, theme: theme) }
                drawMonthMeridians(in: &ctx, columns: monthCols.map(\.col), size: sz, withTicks: false, theme: theme)
                let chartedW = cutoffX ?? w
                ctx.strokeLine(CGPoint(x: 0, y: baseY), CGPoint(x: chartedW, y: baseY), color: theme.hairlineStrong.opacity(0.55), lineWidth: 0.6)
                if let maxPair = monthlyHours.enumerated().max(by: { $0.element < $1.element }), maxPair.element > 0.05 {
                    let secCol = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
                    var lastMaxX: CGFloat = -100
                    for (idx, e) in monthCols.enumerated() {
                        let mi = e.month - 1
                        guard monthlyHours.indices.contains(mi), monthlyHours[mi] > 0.05 else { continue }
                        let sX = w * CGFloat(e.col) / 53
                        var eX = w * CGFloat(idx + 1 < monthCols.count ? monthCols[idx + 1].col : 53) / 53
                        if let cx = cutoffX { if sX >= cx - 2 { continue } else { eX = min(eX, cx - 1.5) } }
                        let span = eX - sX
                        guard span >= 2.5 else { continue }
                        let pad = min(2.4, max(0.6, span * 0.12)), bh = max(2.2, CGFloat(min(1, monthlyHours[mi] / maxPair.element)) * maxBarH)
                        let r = CGRect(x: sX + pad, y: baseY - bh, width: max(2, span - pad * 2), height: bh), isPk = (mi == maxPair.offset), col = isPk ? theme.accent : secCol
                        ctx.fillRect(r, color: col.opacity(isPk ? (theme.isDark ? 0.24 : 0.16) : (theme.isDark ? 0.14 : 0.10)))
                        var ht = Path()
                        ht.addDiagonalHatch(in: r, step: isPk ? 3.4 : 3.8)
                        ctx.stroke(ht, with: .color(col.opacity(isPk ? (theme.isDark ? 0.48 : 0.42) : (theme.isDark ? 0.36 : 0.30))), lineWidth: isPk ? 0.55 : 0.5)
                        ctx.strokeRect(r, color: col.opacity(isPk ? 0.85 : 0.55), lineWidth: isPk ? 0.7 : 0.55)
                        ctx.fillRect(CGRect(x: r.minX, y: r.minY, width: r.width, height: isPk ? 1.5 : 1.15), color: isPk ? col : col.opacity(0.92))
                        let txt = "\(max(1, Int(monthlyHours[mi].rounded())))\(isPk ? "H" : "")", hw = CGFloat(txt.count) * 2.2 + 1.5
                        let rightLim = chartedW - 2, mx = min(max(r.midX, hw + 1.5), rightLim - hw)
                        if mx - hw >= lastMaxX + 2, mx + hw <= rightLim {
                            ctx.drawMono(txt, size: isPk ? 6.5 : 6.0, weight: isPk ? .bold : .medium, color: isPk ? theme.accent : theme.inkSecondary.opacity(theme.isDark ? 0.88 : 0.82), at: CGPoint(x: mx, y: max(5.6, r.minY - 5)))
                            lastMaxX = mx + hw
                        }
                    }
                }
                if let cx = cutoffX { drawYearNowDatum(in: &ctx, cutoffX: cx, canvasWidth: w, height: h, showTag: false, topTick: false, bottomTick: true, theme: theme) }
            }
            .frame(height: 32).overlay(Rectangle().stroke(theme.hairline.opacity(0.85), lineWidth: 0.75))
        }
        .allowsHitTesting(false)
    }

    private func staticContourCanvas(field: ContourFieldResult, monthColumns: [Int], noDataLabel: String) -> some View {
        Canvas { context, size in
            var ctx = context
            drawStaticContour(in: &ctx, size: size, field: field, monthColumns: monthColumns, noDataLabel: noDataLabel)
        }
        .allowsHitTesting(false)
    }

    private func drawStaticContour(in ctx: inout GraphicsContext, size: CGSize, field: ContourFieldResult, monthColumns: [Int], noDataLabel: String) {
        let padY = Self.padY, innerH = max(20, size.height - padY * 2), cutoffX = field.cutoffNormX.map { CGFloat($0) * size.width } ?? size.width
            let pt: (Point2D) -> CGPoint = { CGPoint(x: CGFloat($0.x) * size.width, y: padY + CGFloat($0.y) * innerH) }
            drawMonthMeridians(in: &ctx, columns: monthColumns, size: size, withTicks: true, theme: theme)
            let wy = padY + (5.0 / 7.0) * innerH
            ctx.strokeLine(CGPoint(x: 0, y: wy), CGPoint(x: cutoffX, y: wy), color: theme.hairlineStrong.opacity(theme.isDark ? 0.48 : 0.42), lineWidth: 0.6, dash: [2, 2.5])

            if !field.levels.isEmpty {
                var clipped = ctx
                clipped.clip(to: Path(CGRect(x: 0, y: 0, width: cutoffX, height: size.height)))
                let n = field.levels.count, midS = field.levels[min(n - 1, (n * 4) / 12)].segments
                let sumIdx = min(n - 1, max((n * 4) / 12, (n * 7) / 12)), sumS = field.levels[sumIdx].segments
                let coreIdx = min(n - 1, max(sumIdx, (n * 9) / 12)), coreS = coreIdx > sumIdx ? field.levels[coreIdx].segments : [], outerS = !midS.isEmpty ? midS : sumS
                if !outerS.isEmpty {
                    var midP = Path(), sumP = Path(), coreP = Path(), oXs: [CGFloat] = [], sXs: [CGFloat] = [], cXs: [CGFloat] = []
                    for iy in 0...max(0, Int(innerH / 2.45)) {
                        let py = padY + CGFloat(iy) * 2.45, ny = Double((py - padY) / innerH)
                        guard ny > 0 && ny < 1 else { continue }
                        Self.scanline(outerS, ny: ny, width: size.width, out: &oXs)
                        guard oXs.count >= 2 else { continue }
                        Self.scanline(sumS, ny: ny, width: size.width, out: &sXs)
                        Self.scanline(coreS, ny: ny, width: size.width, out: &cXs)
                        var si = 0
                        while si + 1 < oXs.count {
                            let x0 = oXs[si], x1 = min(cutoffX, oXs[si + 1])
                            si += 2
                            guard x1 - x0 > 1.2 else { continue }
                            let i0 = max(0, Int(ceil(x0 / 2.45))), i1 = Int(floor(x1 / 2.45))
                            guard i0 <= i1 else { continue }
                            for ix in i0...i1 {
                                let h = stippleHash(ix, iy)
                                let jx: Double = Double(h & 0xFF) / 255.0 - 0.5
                                let jy: Double = Double((h >> 8) & 0xFF) / 255.0 - 0.5
                                let gx: CGFloat = CGFloat(ix) * 2.45 + CGFloat(jx * 2.45 * 0.86)
                                let gy: CGFloat = py + CGFloat(jy * 2.45 * 0.86)
                                guard gx >= x0 + 0.4, gx <= x1 - 0.4, gy >= padY, gy <= size.height - padY else { continue }
                                let inC = Self.inSpans(gx, cXs), inS = inC || Self.inSpans(gx, sXs)
                                if Double((h >> 16) & 0x3FF) / 1023.0 < (inC ? 0.72 : (inS ? 0.42 : 0.24)) {
                                    let sz: CGFloat = ((h >> 26) & 1 == 0) ? 0.95 : 1.25, r = CGRect(x: gx, y: gy, width: sz, height: sz)
                                    if inC { coreP.addRect(r) } else if inS { sumP.addRect(r) } else { midP.addRect(r) }
                                }
                            }
                        }
                    }
                    clipped.fillIfNonEmpty(midP, color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(theme.isDark ? 0.40 : 0.32))
                    clipped.fillIfNonEmpty(sumP, color: (theme.isMultiColorSpectrum ? theme.accentTertiary : theme.accent).opacity(theme.isDark ? 0.48 : 0.40))
                    clipped.fillIfNonEmpty(coreP, color: theme.accent.opacity(theme.isDark ? 0.58 : 0.48))
                }
                drawYearContourLevels(in: &clipped, levels: field.levels, pt: pt, theme: theme)
            }

            var nowTag: CGRect?
            if field.cutoffNormX != nil {
                drawYearFutureHatch(in: &ctx, cutoffX: cutoffX, size: size, theme: theme)
                nowTag = drawYearNowDatum(in: &ctx, cutoffX: cutoffX, canvasWidth: size.width, height: size.height, showTag: true, topTick: true, bottomTick: false, theme: theme)
            }
            if field.levels.isEmpty {
                ctx.drawMono(noDataLabel, size: 9, color: theme.inkMuted, at: CGPoint(x: cutoffX * 0.5, y: size.height * 0.5))
                return
            }

            let cR: CGFloat = 4.5, valW: CGFloat = 24, valH: CGFloat = 9.5
            var placed: [CGRect] = nowTag.map { [$0.insetBy(dx: -2, dy: -2)] } ?? []
            let clampMaxX = max(CGFloat(7), cutoffX - 7.5), clampMaxY = max(CGFloat(7), size.height - 7)
            let centers = field.peaks.map { pk -> CGPoint in
                let raw = pt(Point2D(x: pk.x, y: pk.y))
                let cp = CGPoint(x: min(max(raw.x, 7), clampMaxX), y: min(max(raw.y, 7), clampMaxY))
                placed.append(.centered(at: cp, radius: 6))
                return cp
            }
            let minCX = valW * 0.5 + 2.5
            let maxCX = max(minCX, cutoffX - valW * 0.5 - 3)
            let minCY = valH * 0.5 + 2
            let maxCY = max(minCY, size.height - valH * 0.5 - 2)
            func clampPeakLabel(_ p: CGPoint) -> CGPoint {
                CGPoint(x: min(max(p.x, minCX), maxCX), y: min(max(p.y, minCY), maxCY))
            }
            for (idx, pk) in field.peaks.enumerated() {
                let p = centers[idx], prim = (idx == 0)
                ctx.fillCircle(at: p, radius: cR, color: theme.canvas.opacity(0.92))
                ctx.strokeCircle(at: p, radius: cR, color: theme.accent.opacity(prim ? 1.0 : 0.84), lineWidth: 0.75)
                ctx.drawMono("H", size: 6, weight: .semibold, color: theme.accent.opacity(prim ? 1.0 : 0.88), at: p)
                let dx: CGFloat = cR + valW * 0.5 + 3.5, prefL = (p.x + dx + valW * 0.5 + 2.5) > cutoffX
                let altDx: CGFloat = (prefL ? -dx : dx) * 0.85
                var cands: [CGPoint] = prefL ? [] : [CGPoint(x: p.x + dx, y: p.y)]
                cands.append(contentsOf: [
                    CGPoint(x: p.x - dx, y: p.y), CGPoint(x: p.x + altDx, y: p.y - 8.5),
                    CGPoint(x: p.x + altDx, y: p.y + 8.5), CGPoint(x: p.x, y: p.y - 10.5), CGPoint(x: p.x, y: p.y + 10.5),
                ])
                var chosen = clampPeakLabel(cands[0])
                for c in cands {
                    let cp = clampPeakLabel(c)
                    let rect = CGRect(x: cp.x - valW * 0.5 - 1.5, y: cp.y - valH * 0.5 - 1, width: valW + 3, height: valH + 2)
                    if placed.allSatisfy({ !$0.intersects(rect) }) {
                        chosen = cp
                        placed.append(rect)
                        break
                    }
                }
                ctx.fill(Path(roundedRect: CGRect(x: chosen.x - valW * 0.5, y: chosen.y - valH * 0.5, width: valW, height: valH), cornerRadius: valH * 0.5), with: .color(theme.canvas.opacity(0.76)))
                ctx.drawMono(String(format: "%.1fh", pk.hours), size: 7, weight: .medium, color: prim ? theme.accent : theme.inkPrimary.opacity(0.88), at: chosen)
            }
    }

    private static func scanline(_ segs: [Segment2D], ny: Double, width: CGFloat, out: inout [CGFloat]) {
        out.removeAll(keepingCapacity: true)
        for s in segs where (s.a.y <= ny && s.b.y > ny) || (s.b.y <= ny && s.a.y > ny) {
            out.append(CGFloat(s.a.x + ((ny - s.a.y) / (s.b.y - s.a.y)) * (s.b.x - s.a.x)) * width)
        }
        if out.count > 1 { out.sort() }
    }
    private static func inSpans(_ x: CGFloat, _ spans: [CGFloat]) -> Bool {
        var i = 0
        while i + 1 < spans.count { if x >= spans[i] && x <= spans[i + 1] { return true } else { i += 2 } }
        return false
    }
}

// MARK: - 3. Month Elevation Sequence + 24H Diurnal Profile (Month M3)

private struct MonthElevationSlot: Equatable {
    let dayNum: Int, key: String, seconds: Int, hours: Double, sessionCount: Int
    let isWeekend: Bool, isMonday: Bool, isToday: Bool, shortMondayLabel: String?, weekdayIndex: Int
}

private struct MonthElevationScale: Equatable {
    let ceiling: Double, topTick: Double, midTick: Double, topLabel: String, midLabel: String
    static func make(peakHours: Double) -> MonthElevationScale {
        guard peakHours > 0 else { return .init(ceiling: 8.8, topTick: 8, midTick: 4, topLabel: "8H", midLabel: "4H") }
        let table: [(Double, Double, Double, String, String)] = [
            (1, 1.15, 0.5, "1H", "0.5H"), (2, 2.25, 1, "2H", "1H"), (4, 4.45, 2, "4H", "2H"), (6, 6.65, 3, "6H", "3H"),
            (9, 10.0, 5, "9H", "5H"), (12, 13.2, 6, "12H", "6H"), (16, 17.6, 8, "16H", "8H"), (20, 22.0, 10, "20H", "10H"),
        ]
        if let e = table.first(where: { peakHours <= $0.0 }) { return .init(ceiling: e.1, topTick: e.0, midTick: e.2, topLabel: e.3, midLabel: e.4) }
        return .init(ceiling: 26, topTick: 24, midTick: 12, topLabel: "24H", midLabel: "12H")
    }
}

private struct HatchedColumnBatch {
    var wash = Path(), hatch = Path(), walls = Path(), caps = Path()
    mutating func append(_ rect: CGRect, hatchStep: CGFloat, capOutset: CGFloat, capH: CGFloat) {
        wash.addRect(rect)
        hatch.addDiagonalHatch(in: rect, step: hatchStep)
        walls.addSegment(CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY))
        walls.addSegment(CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY))
        caps.addRect(CGRect(x: rect.minX - capOutset, y: rect.minY, width: rect.width + capOutset * 2, height: capH))
    }
    func draw(in ctx: GraphicsContext, washCol: Color, hatchCol: Color, hatchW: CGFloat, wallCol: Color, wallW: CGFloat, capCol: Color) {
        guard !wash.isEmpty else { return }
        ctx.fill(wash, with: .color(washCol))
        ctx.stroke(hatch, with: .color(hatchCol), lineWidth: hatchW)
        ctx.stroke(walls, with: .color(wallCol), lineWidth: wallW)
        ctx.fill(caps, with: .color(capCol))
    }
}

struct MonthElevationInstrumentChart: View {
    let timeData: TimeData, year: Int, month: Int

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var inspection = ChartInspectionState<String, MonthElevationFocus>(scope: "")

    private var monthPrefix: String { String(format: "%04d-%02d-", year, month) }
    private var activeFocus: MonthElevationFocus? { inspection.scope == monthPrefix ? inspection.target : nil }

    private static func plotRect(for size: CGSize) -> CGRect { CGRect(x: 22, y: 13, width: max(40, size.width - 22), height: max(40, size.height - 30)) }
    private static func yForHours(_ h: Double, ceiling: Double, plotRect: CGRect) -> CGFloat {
        ceiling > 0 ? plotRect.maxY - CGFloat(min(1, max(0, h / ceiling))) * plotRect.height : plotRect.maxY
    }
    private static func columnRect(index: Int, hours: Double, ceiling: Double, plotRect: CGRect, slotW: CGFloat) -> CGRect {
        let topY = yForHours(hours, ceiling: ceiling, plotRect: plotRect)
        return CGRect(x: plotRect.minX + CGFloat(index) * slotW + 1.45, y: topY, width: max(2, slotW - 2.9), height: max(2, plotRect.maxY - topY))
    }
    private static func formatBinWindowClock(startBin: Int, endBin: Int, binCount: Int) -> String {
        let s = 86400 / max(1, binCount)
        return "\(TimeLogic.formatClock(max(0, min(86400, startBin * s))))–\(TimeLogic.formatClock(max(0, min(86400, endBin * s))))"
    }
    private static func addDiurnalStipple(into dots: inout Path, bins: [Double], binRange: Range<Int>, maxVal: Double, plotRect: CGRect, usableH: CGFloat) {
        let bc = max(1, bins.count), bw = plotRect.width / CGFloat(bc)
        let i0 = max(0, Int(floor((CGFloat(binRange.lowerBound) * bw) / 2.6))), i1 = Int(ceil((CGFloat(binRange.upperBound) * bw) / 2.6)), rows = Int(plotRect.height / 2.4)
        for ix in i0...i1 {
            let px = plotRect.minX + CGFloat(ix) * 2.6, b = min(bc - 1, max(0, Int((px - plotRect.minX) / bw)))
            guard binRange.contains(b) else { continue }
            let norm = CGFloat(min(1, max(0, bins[b] / maxVal)))
            guard norm > 0.05 else { continue }
            let crestY = plotRect.maxY - norm * usableH
            for iy in 0...rows {
                let py = plotRect.minY + CGFloat(iy) * 2.4
                guard py >= crestY + 1 && py <= plotRect.maxY - 1.2 else { continue }
                let depth = Double((py - crestY) / max(1, plotRect.maxY - crestY))
                if Double(stippleHash(ix + 11, iy + 37) & 0xFF) / 255.0 < (0.55 - 0.25 * depth) * Double(0.45 + 0.55 * norm) { dots.addRect(CGRect(x: px, y: py, width: 1, height: 1)) }
            }
        }
    }

    var body: some View {
        let cal = AppDate.gregorian, prefix = monthPrefix, todayKey = AppDate.dayKey(Date()), dayCount = AppDate.daysInMonth(year: year, month: month) ?? 30
        let monthKeys = timeData.days.keys.filter { $0.hasPrefix(prefix) }, monthTotal = TimeLogic.totalSeconds(in: timeData.days, dayKeys: monthKeys)
        let longest = TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: monthKeys), haptics = hapticsEnabled && !isStaticRender

        var slots: [MonthElevationSlot] = [], activeDays = 0, peakIdx: Int?, peakSec = 0
        slots.reserveCapacity(dayCount)
        for d in 1...dayCount {
            let key = String(format: "%04d-%02d-%02d", year, month, d), u = timeData.days[key], secs = u?.totalSeconds ?? 0
            if secs > 0 {
                activeDays += 1
                if secs > peakSec {
                    peakSec = secs
                    peakIdx = d - 1
                }
            }
            let wd = cal.date(from: DateComponents(year: year, month: month, day: d)).map { cal.component(.weekday, from: $0) } ?? 2
            slots.append(MonthElevationSlot(dayNum: d, key: key, seconds: secs, hours: Double(secs) / 3600.0, sessionCount: u?.intervals.count ?? 0,
                                            isWeekend: wd == 1 || wd == 7, isMonday: wd == 2, isToday: key == todayKey,
                                            shortMondayLabel: wd == 2 ? String(format: "%02d/%02d", month, d) : nil, weekdayIndex: (wd + 5) % 7))
        }
        let avgSec = activeDays > 0 ? monthTotal / activeDays : 0, cached = MonthDiurnalProfileCache.profile(days: timeData.days, year: year, month: month), profile = cached.profile
        let scale = MonthElevationScale.make(peakHours: Double(peakSec) / 3600.0), noDataLabel = loc("noData").uppercased(), colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
        let hovDay: Int? = { if case .day(let i) = activeFocus { return slots.indices.contains(i) ? i : nil } else { return nil } }()
        let hovBin: Int? = { if case .diurnalBin(let i) = activeFocus { return profile.bins.indices.contains(i) ? i : nil } else { return nil } }()
        let hovSlot = hovDay.map { slots[$0] }, peakSlot = peakIdx.map { slots[$0] }, hovIntervals = hovSlot.flatMap { timeData.days[$0.key]?.intervals } ?? []
        let hovBins = hovSlot.map { InstrumentMath.buildDayDiurnalBins(intervals: timeData.days[$0.key]?.intervals ?? [], binCount: profile.bins.count) }
        let upperKey = TelemetryArtKey("monthElev", ints: [year, month, monthTotal, avgSec, peakIdx ?? -1, cached.digest], strings: [todayKey, loc.language.rawValue, noDataLabel], theme: theme.cacheKey)
        let lowerKey = TelemetryArtKey("monthDiurnal", ints: [year, month, monthTotal, Int((profile.maxBinHours * 100).rounded()), cached.digest], strings: [noDataLabel], theme: theme.cacheKey)

        return VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [(loc("timeMonthTotal"), TimeLogic.formatDurationShort(monthTotal)), (loc("timeDailyAvg"), TimeLogic.formatDurationShort(avgSec)), (loc("timeLongest"), TimeLogic.formatDurationShort(longest))])
            VStack(alignment: .leading, spacing: 6) {
                PlateHeaderRow(index: "03.2", title: "MONTH ELEVATION // \(String(format: "%04d.%02d", year, month))") {
                    if let h = hovSlot {
                        HStack(spacing: 4) {
                            Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                            let tag = String(format: "%02d/%02d", month, h.dayNum)
                            monoText(h.seconds > 0 ? "\(tag) · \(TimeLogic.formatDurationShort(h.seconds).uppercased()) · \(h.sessionCount) SESS" : "\(tag) · 0M", 8, weight: .semibold, color: h.seconds > 0 ? theme.accent : theme.inkSecondary, tabular: true).lineLimit(1)
                        }
                    } else if monthTotal > 0 {
                        HStack(spacing: 3) {
                            monoText("AVG \(TimeLogic.formatDurationShort(avgSec).uppercased())", 8, color: colTone.opacity(theme.isDark ? 0.92 : 0.88), tabular: true)
                            if let pk = peakSlot {
                                monoText("·", 8, color: theme.inkMuted)
                                monoText("PEAK \(TimeLogic.formatDurationShort(pk.seconds).uppercased())", 8, weight: .semibold, color: theme.accent, tabular: true)
                            }
                        }
                        .lineLimit(1)
                    }
                }
                .frame(height: 12)
                GeometryReader { geo in
                    ZStack {
                        CachedTelemetryArtwork(key: upperKey, width: geo.size.width, height: geo.size.height) {
                            staticElevationCanvas(slots: slots, monthTotal: monthTotal, avgSec: avgSec, peakIndex: peakIdx, scale: scale, weekdaySymbols: mondayFirstWeekdaySymbols(loc), noDataLabel: noDataLabel)
                        }
                        .allowsHitTesting(false)
                        elevationHoverCanvas(slots: slots, hoveredDayIndex: hovDay, scale: scale).allowsHitTesting(false)
                    }
                    .frame(width: geo.size.width, height: geo.size.height).contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        guard monthTotal > 0, !slots.isEmpty else {
                            if hovDay != nil { inspection.reset() }
                            return
                        }
                        if case .active(let pt) = phase {
                            let pr = Self.plotRect(for: geo.size)
                            if pt.x >= pr.minX && pt.x <= pr.maxX && pt.y >= pr.minY - 6 && pt.y <= pr.maxY + 14 {
                                let idx = min(slots.count - 1, max(0, Int(floor((pt.x - pr.minX) / (pr.width / CGFloat(slots.count))))))
                                inspection.syncScope(prefix)
                                if inspection.target != .day(idx) {
                                    inspection.setTarget(.day(idx))
                                    if slots[idx].seconds > 0 { CraftEngine.shared.perform(idx == peakIdx ? .chronometerPin : .chronometerCrown, enabled: haptics) }
                                }
                                return
                            }
                        }
                        if hovDay != nil { inspection.reset() }
                    }
                }
                .frame(height: 148)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 9)

            HairlineRule(showCrosshairs: true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Rectangle().fill((hovDay != nil || hovBin != nil) ? theme.accent : colTone).frame(width: 4, height: 4)
                    monoText("24H DIURNAL PROFILE", 7.5, color: theme.inkSecondary, tracking: 0.8).lineLimit(1)
                    Spacer(minLength: 4)
                    let bc = max(1, profile.bins.count)
                    if let b = hovBin, profile.bins.indices.contains(b) {
                        let s = Int((profile.bins[b] * 3600).rounded())
                        monoText("\(Self.formatBinWindowClock(startBin: b, endBin: b + 1, binCount: bc)) · \(formatCompactHours(s))", 7.5, weight: .semibold, color: s > 0 ? theme.accent : theme.inkMuted, tabular: true).lineLimit(1)
                    } else if let h = hovSlot {
                        let tag = String(format: "%02d/%02d", month, h.dayNum)
                        if let mn = hovIntervals.map(\.startSec).min(), let mx = hovIntervals.map(\.endSec).max(), mx > mn {
                            monoText("\(tag) · \(TimeLogic.formatClock(mn))–\(TimeLogic.formatClock(mx))", 7.5, weight: .semibold, color: theme.accent, tabular: true).lineLimit(1)
                        } else { monoText("\(tag) · 0M", 7.5, color: theme.inkMuted).lineLimit(1) }
                    } else if let s = profile.peakWindowStartBin, let e = profile.peakWindowEndBin, e > s {
                        monoText("PEAK \(Self.formatBinWindowClock(startBin: s, endBin: e, binCount: bc))", 7.5, weight: .semibold, color: theme.accent, tabular: true).lineLimit(1)
                    }
                }
                .frame(height: 11)
                GeometryReader { geo in
                    ZStack {
                        CachedTelemetryArtwork(key: lowerKey, width: geo.size.width, height: geo.size.height) {
                            staticDiurnalCanvas(profile: profile, monthTotal: monthTotal, noDataLabel: noDataLabel)
                        }
                        .allowsHitTesting(false)
                        if monthTotal > 0 { diurnalOverlayCanvas(profile: profile, hoveredDayBins: hovBins, hoveredBinIndex: hovBin).allowsHitTesting(false) }
                    }
                    .frame(width: geo.size.width, height: geo.size.height).contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        guard monthTotal > 0, !profile.bins.isEmpty else {
                            if hovBin != nil { inspection.reset() }
                            return
                        }
                        if case .active(let pt) = phase {
                            let pr = CGRect(x: 0, y: 2, width: max(40, geo.size.width), height: max(20, geo.size.height - 16))
                            if pt.x >= pr.minX && pt.x <= pr.maxX && pt.y >= pr.minY - 2 && pt.y <= pr.maxY + 14 {
                                let binW: CGFloat = pr.width / CGFloat(profile.bins.count)
                                let rawIdx = Int(floor((pt.x - pr.minX) / binW))
                                let idx = min(profile.bins.count - 1, max(0, rawIdx))
                                inspection.syncScope(prefix)
                                if inspection.target != .diurnalBin(idx) {
                                    inspection.setTarget(.diurnalBin(idx))
                                    if profile.bins[idx] > 0 { CraftEngine.shared.perform(.chronometerUnpin, enabled: haptics) }
                                }
                                return
                            }
                        }
                        if hovBin != nil { inspection.reset() }
                    }
                }
                .frame(height: 54)
            }
            .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 9)
            HairlineRule(showCrosshairs: false)
            SpecimenColophon(note: "* Daily active elevation (01–\(dayCount)) & aggregated 24h diurnal rhythm", figure: "FIG. 03")
        }
        .syncInspection($inspection, scope: prefix, panelVisible: isPanelVisible)
    }

    private func staticElevationCanvas(slots: [MonthElevationSlot], monthTotal: Int, avgSec: Int, peakIndex: Int?, scale: MonthElevationScale, weekdaySymbols: [String], noDataLabel: String) -> some View {
        let avgHours = Double(avgSec) / 3600.0
        return Canvas { ctx, size in
            drawStaticElevation(in: ctx, size: size, slots: slots, monthTotal: monthTotal, avgSec: avgSec, avgHours: avgHours, peakIndex: peakIndex, scale: scale, weekdaySymbols: weekdaySymbols, noDataLabel: noDataLabel)
        }
    }

    private func drawStaticElevation(in ctx: GraphicsContext, size: CGSize, slots: [MonthElevationSlot], monthTotal: Int, avgSec: Int, avgHours: Double, peakIndex: Int?, scale: MonthElevationScale, weekdaySymbols: [String], noDataLabel: String) {
            let count = max(1, slots.count), pr = Self.plotRect(for: size), slotW = pr.width / CGFloat(count)
            let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
            ctx.fillRect(pr, color: theme.isNotch ? theme.surfaceRaised.opacity(0.55) : (theme.isDark ? theme.surface.opacity(0.42) : theme.surfaceRaised.opacity(0.50)))

            var wkFill = Path(), wkHatch = Path()
            for (i, s) in slots.enumerated() where s.isWeekend {
                let r = CGRect(x: pr.minX + CGFloat(i) * slotW, y: pr.minY, width: slotW, height: pr.height)
                wkFill.addRect(r)
                wkHatch.addDiagonalHatch(in: r, step: 5.5)
            }
            if !wkFill.isEmpty {
                ctx.fill(wkFill, with: .color(theme.isNotch ? Color.white.opacity(0.035) : (theme.isDark ? Color.white.opacity(0.026) : theme.surface.opacity(0.62))))
                ctx.stroke(wkHatch, with: .color(theme.hairline.opacity(theme.isNotch ? 0.44 : (theme.isDark ? 0.36 : 0.34))), lineWidth: 0.45)
            }

            var hGrid = Path(), monLines = Path(), monTicks = Path(), yTicks = Path()
            for refH in [scale.midTick, scale.topTick] {
                let ry = Self.yForHours(refH, ceiling: scale.ceiling, plotRect: pr)
                hGrid.addSegment(CGPoint(x: pr.minX, y: ry), CGPoint(x: pr.maxX, y: ry))
            }
            ctx.strokeIfNonEmpty(hGrid, color: theme.hairline.opacity(theme.isDark ? 0.65 : 0.60), lineWidth: 0.5, dash: [1.5, 2.5])

            var weekIdx = 0, lastR: CGFloat = -1000
            for (i, s) in slots.enumerated() where s.isMonday {
                let bx = pr.minX + CGFloat(i) * slotW
                if i > 0 { monLines.addSegment(CGPoint(x: bx, y: pr.minY), CGPoint(x: bx, y: pr.maxY)) }
                monTicks.addSegment(CGPoint(x: bx, y: pr.minY - 3.5), CGPoint(x: bx, y: pr.minY))
                weekIdx += 1
                if let lbl = s.shortMondayLabel {
                    let dx = max(pr.minX + 1.5, bx + 2.5)
                    if dx + 36 <= pr.maxX + 2 && dx >= lastR + 4 {
                        ctx.drawMono("W\(weekIdx) \(lbl)", size: 6.5, color: theme.inkMuted, at: CGPoint(x: dx, y: pr.minY - 3), anchor: .bottomLeading)
                        lastR = dx + 36
                    }
                }
            }
            ctx.stroke(monLines, with: .color(theme.hairlineStrong.opacity(theme.isDark ? 0.52 : 0.46)), lineWidth: 0.6)
            ctx.stroke(monTicks, with: .color(theme.hairlineStrong.opacity(theme.isDark ? 0.85 : 0.78)), lineWidth: 0.75)

            for (v, lbl) in [(0.0, "0H"), (scale.midTick, scale.midLabel), (scale.topTick, scale.topLabel)] {
                let ry = Self.yForHours(v, ceiling: scale.ceiling, plotRect: pr)
                yTicks.addSegment(CGPoint(x: pr.minX - 3, y: ry), CGPoint(x: pr.minX, y: ry))
                ctx.drawMono(lbl, size: 6.5, color: theme.inkMuted, at: CGPoint(x: pr.minX - 4.5, y: ry), anchor: .trailing)
            }
            ctx.stroke(yTicks, with: .color(theme.hairlineStrong.opacity(0.85)), lineWidth: 0.7)
            if theme.isMultiColorSpectrum {
                let my = Self.yForHours(scale.midTick, ceiling: scale.ceiling, plotRect: pr)
                ctx.strokeLine(CGPoint(x: pr.minX - 3, y: my), CGPoint(x: pr.minX, y: my), color: theme.accentTertiary.opacity(0.95), lineWidth: 0.95)
            }

            if monthTotal > 0 {
                var reg = HatchedColumnBatch(), above = HatchedColumnBatch(), pkBatch = HatchedColumnBatch(), zeros = Path()
                var pkRect: CGRect?, pkSlot: MonthElevationSlot?, todayRect: CGRect?
                for (i, s) in slots.enumerated() {
                    if s.seconds <= 0 {
                        let cx = pr.minX + (CGFloat(i) + 0.5) * slotW
                        zeros.addSegment(CGPoint(x: cx - 2, y: pr.maxY - 1.2), CGPoint(x: cx + 2, y: pr.maxY - 1.2))
                        continue
                    }
                    let r = Self.columnRect(index: i, hours: s.hours, ceiling: scale.ceiling, plotRect: pr, slotW: slotW)
                    if s.isToday { todayRect = r }
                    if i == peakIndex {
                        pkRect = r
                        pkSlot = s
                        pkBatch.append(r, hatchStep: 2.9, capOutset: 0.5, capH: 1.8)
                    }
                    else if s.hours >= avgHours { above.append(r, hatchStep: 3.1, capOutset: 0.3, capH: 1.4) }
                    else { reg.append(r, hatchStep: 3.4, capOutset: 0.2, capH: 1.2) }
                }
                reg.draw(in: ctx, washCol: colTone.opacity(theme.isDark ? 0.14 : 0.10), hatchCol: colTone.opacity(theme.isDark ? 0.38 : 0.34), hatchW: 0.6, wallCol: colTone.opacity(theme.isDark ? 0.56 : 0.48), wallW: 0.6, capCol: colTone.opacity(theme.isDark ? 0.85 : 0.78))
                above.draw(in: ctx, washCol: colTone.opacity(theme.isDark ? 0.24 : 0.18), hatchCol: colTone.opacity(theme.isDark ? 0.62 : 0.56), hatchW: 0.65, wallCol: colTone.opacity(theme.isDark ? 0.84 : 0.78), wallW: 0.7, capCol: theme.isDark ? colTone : theme.inkPrimary.opacity(0.86))
                ctx.strokeIfNonEmpty(zeros, color: theme.inkMuted.opacity(theme.isDark ? 0.55 : 0.50), lineWidth: 0.9)
                if let tr = todayRect, slots.firstIndex(where: \.isToday) != peakIndex {
                    let o = CGRect(x: tr.minX - 0.6, y: tr.minY - 0.6, width: tr.width + 1.2, height: tr.height + 0.6)
                    ctx.strokeRect(o, color: theme.accent.opacity(theme.isDark ? 0.58 : 0.52), lineWidth: 0.75)
                    ctx.fillRect(CGRect(x: o.minX, y: o.minY, width: o.width, height: 1.5), color: theme.accent.opacity(0.85))
                }
                var pkCallout: CGRect?, pkBracket: CGRect?
                if let r = pkRect, let ps = pkSlot, let pi = peakIndex {
                    if theme.isDark { ctx.fillRect(r.insetBy(dx: -2, dy: -2), color: theme.accent.opacity(0.14)) }
                    pkBatch.draw(in: ctx, washCol: theme.accent.opacity(theme.isDark ? 0.28 : 0.17), hatchCol: theme.accent.opacity(theme.isDark ? 0.76 : 0.64), hatchW: 0.7, wallCol: theme.accent.opacity(0.95), wallW: 0.9, capCol: theme.accent)
                    let br = CGRect(x: r.minX - 2.6, y: max(pr.minY + 1, r.minY - 2.6), width: r.width + 5.2, height: min(r.height + 2.6, 18))
                    pkBracket = br
                    var fred = Path()
                    fred.addCornerBrackets(rect: br, arm: 3.4)
                    ctx.stroke(fred, with: .color(theme.accent), lineWidth: 0.95)
                    ctx.fillRect(.centered(at: CGPoint(x: r.midX, y: r.minY), size: 3), color: theme.accent)

                    let cw: CGFloat = 68, ch: CGFloat = 19.5, reach: CGFloat = 87.7
                    let flipL = ((Double(pi + 1) / Double(count)) > 0.62 || (r.maxX + reach) > (pr.maxX - 3)) && (r.minX - reach) >= (pr.minX + 3)
                    let ay = min(pr.maxY - 6, max(pr.minY + 4, r.minY + 1.5)), cMinY = min(pr.maxY - ch - 2.5, max(pr.minY + 2.5, r.minY - 9)), ey = cMinY + 5.5
                    let ax = flipL ? (r.minX - 3.2) : (r.maxX + 3.2), ex = ax + (flipL ? -9 : 9), lx = ex + (flipL ? -6 : 6)
                    let cr = CGRect(x: flipL ? max(pr.minX + 3, lx - 1.5 - cw) : min(pr.maxX - 3 - cw, lx + 1.5), y: cMinY, width: cw, height: ch)
                    pkCallout = cr
                    var ldr = Path()
                    ldr.addPolyline([CGPoint(x: ax, y: ay), CGPoint(x: ex, y: ey), CGPoint(x: lx, y: ey)])
                    ctx.stroke(ldr, with: .color(theme.accent.opacity(0.84)), lineWidth: 0.8)
                    ctx.fillRect(cr, color: theme.isNotch ? Color.black.opacity(0.92) : (theme.isDark ? theme.canvas : theme.surfaceRaised).opacity(0.88))
                    let enW = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]
                    let sub = loc.language == .en
                        ? String(format: "%@  %@ %02d", enW.indices.contains(ps.weekdayIndex) ? enW[ps.weekdayIndex] : "DAY", (1...12).contains(month) ? shortMonthNames[month - 1] : String(format: "%02d", month), ps.dayNum)
                        : String(format: "%@ %02d/%02d", weekdaySymbols.indices.contains(ps.weekdayIndex) ? weekdaySymbols[ps.weekdayIndex].uppercased() : "", month, ps.dayNum)
                    let tx = flipL ? cr.maxX - 2 : cr.minX + 2, anc: UnitPoint = flipL ? .trailing : .leading
                    ctx.drawMono(String(format: "PK.%02d · %@", ps.dayNum, formatCompactHours(ps.seconds)), size: 7.5, weight: .bold, color: theme.accent, at: CGPoint(x: tx, y: ey), anchor: anc)
                    ctx.drawMono(sub, size: 6.2, color: theme.inkSecondary, at: CGPoint(x: tx, y: ey + 8.5), anchor: anc)
                }
                if avgSec > 0 {
                    let ay = Self.yForHours(avgHours, ceiling: scale.ceiling, plotRect: pr)
                    ctx.strokeLine(CGPoint(x: pr.minX, y: ay), CGPoint(x: pr.maxX, y: ay), color: theme.inkPrimary.opacity(theme.isDark ? 0.58 : 0.48), lineWidth: 0.85, dash: [3.2, 2.4])
                    if theme.isMultiColorSpectrum {
                        ctx.fillRect(CGRect(x: pr.minX, y: ay - 1.25, width: 2.2, height: 2.5), color: theme.accentSecondary)
                        ctx.fillRect(CGRect(x: pr.maxX - 2.2, y: ay - 1.25, width: 2.2, height: 2.5), color: theme.accentSecondary)
                    }
                    let ty = min(pr.maxY - 12, max(pr.minY + 2.5, (ay - 13) >= pr.minY + 3 ? ay - 13 : ay + 3.5))
                    let lt = CGRect(x: pr.minX + 3.5, y: ty, width: 42, height: 9.5), rt = CGRect(x: pr.maxX - 45.5, y: ty, width: 42, height: 9.5), padL = lt.insetBy(dx: -3, dy: -3)
                    let tr = ((peakIndex.map { $0 < 6 } ?? false) || (pkCallout?.intersects(padL) ?? false) || (pkBracket?.intersects(padL) ?? false)) ? rt : lt
                    ctx.fillRect(tr, color: theme.isNotch ? Color.black.opacity(0.95) : theme.canvas.opacity(0.94))
                    ctx.strokeRect(tr, color: theme.hairlineStrong.opacity(theme.isNotch ? 0.78 : 0.55), lineWidth: 0.5)
                    ctx.drawMono("AVG \(formatCompactHours(avgSec))", size: 6.3, weight: .semibold, color: theme.inkSecondary, at: CGPoint(x: tr.midX, y: tr.midY))
                }
            } else { ctx.drawMono(noDataLabel, size: 9, color: theme.inkMuted, at: CGPoint(x: pr.midX, y: pr.midY), tracking: 0.8) }

            ctx.strokeRect(pr, color: theme.hairlineStrong.opacity(theme.isNotch ? 0.85 : (theme.isDark ? 0.72 : 0.65)), lineWidth: 0.7)
            let lastDay = slots.count, labelSet: Set<Int> = [1, 5, 10, 15, 20, 25, lastDay]
            var minT = Path(), majT = Path(), tdT = Path(), pkT = Path()
            for (i, s) in slots.enumerated() {
                let cx = pr.minX + (CGFloat(i) + 0.5) * slotW, isM = labelSet.contains(s.dayNum), isP = (i == peakIndex)
                let tr = CGRect(x: cx - 0.4, y: pr.maxY, width: 0.8, height: (isM || s.isToday || isP) ? 4.2 : 2.0)
                if s.isToday {
                    tdT.addRect(tr)
                    tdT.addRect(isM ? CGRect(x: cx - 1.3, y: pr.maxY - 2.6, width: 2.6, height: 2.6) : CGRect(x: cx - 1.6, y: pr.maxY + 6.5, width: 3.2, height: 3.2))
                } else if isP { pkT.addRect(tr) } else if isM { majT.addRect(tr) } else { minT.addRect(tr) }
                if isM {
                    ctx.drawMono(String(format: "%02d", s.dayNum), size: 7, weight: (isP || s.isToday) ? .semibold : .regular, color: (isP || s.isToday) ? theme.accent : theme.inkMuted,
                                 at: CGPoint(x: s.dayNum == 1 ? pr.minX : (s.dayNum == lastDay ? pr.maxX : cx), y: pr.maxY + 5.5),
                                 anchor: s.dayNum == 1 ? .topLeading : (s.dayNum == lastDay ? .topTrailing : .top))
                }
            }
            ctx.fill(minT, with: .color(theme.hairline))
            ctx.fill(majT, with: .color(theme.hairlineStrong))
            ctx.fillIfNonEmpty(pkT, color: theme.accent)
            ctx.fillIfNonEmpty(tdT, color: theme.accent)
    }

    private func elevationHoverCanvas(slots: [MonthElevationSlot], hoveredDayIndex: Int?, scale: MonthElevationScale) -> some View {
        Canvas { ctx, size in
            guard let idx = hoveredDayIndex, slots.indices.contains(idx) else { return }
            let slot = slots[idx], pr = Self.plotRect(for: size), slotW = pr.width / CGFloat(max(1, slots.count))
            let bx = pr.minX + CGFloat(idx) * slotW, band = CGRect(x: bx, y: pr.minY, width: slotW, height: pr.height)
            ctx.fillRect(band, color: theme.accent.opacity(theme.isDark ? 0.10 : 0.06))
            ctx.strokeRect(band, color: theme.accent.opacity(theme.isDark ? 0.55 : 0.45), lineWidth: 0.65)
            if slot.seconds > 0 {
                var col = HatchedColumnBatch()
                col.append(Self.columnRect(index: idx, hours: slot.hours, ceiling: scale.ceiling, plotRect: pr, slotW: slotW), hatchStep: 2.9, capOutset: 0.5, capH: 1.9)
                col.draw(in: ctx, washCol: theme.accent.opacity(theme.isDark ? 0.34 : 0.22), hatchCol: theme.accent.opacity(theme.isDark ? 0.85 : 0.72), hatchW: 0.75, wallCol: theme.accent, wallW: 0.95, capCol: theme.accent)
            } else { ctx.fillRect(CGRect(x: bx + slotW * 0.5 - 2, y: pr.maxY - 2.2, width: 4, height: 2.2), color: theme.accent) }
            ctx.fillRect(CGRect(x: bx + slotW * 0.5 - 0.55, y: pr.maxY, width: 1.1, height: 4.6), color: theme.accent)
        }
    }

    private func staticDiurnalCanvas(profile: MonthDiurnalProfile, monthTotal: Int, noDataLabel: String) -> some View {
        Canvas { ctx, size in
            let pr = CGRect(x: 0, y: 2, width: max(40, size.width), height: max(20, size.height - 16))
            let bins = profile.bins, bc = max(1, bins.count), bw = pr.width / CGFloat(bc), maxV = max(0.0001, profile.maxBinHours)
            let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
            ctx.fillRect(pr, color: theme.isNotch ? theme.surfaceRaised.opacity(0.50) : (theme.isDark ? theme.surface.opacity(0.38) : theme.surfaceRaised.opacity(0.45)))

            var grid = Path()
            for q in 1...3 { grid.addSegment(CGPoint(x: pr.minX + pr.width * CGFloat(q) * 0.25, y: pr.minY), CGPoint(x: pr.minX + pr.width * CGFloat(q) * 0.25, y: pr.maxY)) }
            grid.addSegment(CGPoint(x: pr.minX, y: pr.midY), CGPoint(x: pr.maxX, y: pr.midY))
            ctx.strokeIfNonEmpty(grid, color: theme.hairline.opacity(theme.isDark ? 0.88 : 0.72), lineWidth: 0.55, dash: [1.5, 2.2])

            if monthTotal > 0 && profile.maxBinHours > 0 {
                let uH = pr.height - 4
                var area = Path(), crest = Path(), stems = Path(), dots = Path()
                area.move(to: CGPoint(x: pr.minX, y: pr.maxY))
                for i in 0..<bc {
                    let norm = CGFloat(min(1, max(0, bins[i] / maxV))), x0 = pr.minX + CGFloat(i) * bw, x1 = x0 + bw, y = pr.maxY - norm * uH
                    area.addLine(to: CGPoint(x: x0, y: y))
                    area.addLine(to: CGPoint(x: x1, y: y))
                    if i == 0 { crest.move(to: CGPoint(x: x0, y: y)) } else { crest.addLine(to: CGPoint(x: x0, y: y)) }
                    crest.addLine(to: CGPoint(x: x1, y: y))
                    if norm > 0.01 { stems.addRect(CGRect(x: x0 + bw * 0.5 - 0.8, y: y, width: 1.6, height: pr.maxY - y)) }
                }
                area.addLine(to: CGPoint(x: pr.maxX, y: pr.maxY))
                area.closeSubpath()
                ctx.fill(area, with: .linearGradient(Gradient(colors: [colTone.opacity(theme.isDark ? 0.24 : 0.16), colTone.opacity(theme.isDark ? 0.04 : 0.025)]), startPoint: CGPoint(x: 0, y: pr.minY), endPoint: CGPoint(x: 0, y: pr.maxY)))
                Self.addDiurnalStipple(into: &dots, bins: bins, binRange: 0..<bc, maxVal: maxV, plotRect: pr, usableH: uH)
                ctx.fillIfNonEmpty(dots, color: colTone.opacity(theme.isDark ? 0.52 : 0.44))
                ctx.fillIfNonEmpty(stems, color: colTone.opacity(theme.isDark ? 0.64 : 0.56))
                ctx.stroke(crest, with: .color(theme.isDark ? colTone.opacity(0.90) : theme.inkPrimary.opacity(0.75)), lineWidth: 0.9)
            } else { ctx.drawMono(noDataLabel, size: 8.5, color: theme.inkMuted, at: CGPoint(x: pr.midX, y: pr.midY), tracking: 0.8) }

            ctx.strokeRect(pr, color: theme.hairlineStrong.opacity(theme.isNotch ? 0.85 : (theme.isDark ? 0.68 : 0.60)), lineWidth: 0.65)
            var minT = Path(), medT = Path(), majT = Path()
            for h in 0...24 {
                let tx = pr.minX + (CGFloat(h) / 24.0) * pr.width
                if h % 6 == 0 {
                    majT.addRect(CGRect(x: tx - 0.45, y: pr.maxY, width: 0.9, height: 4.2))
                    ctx.drawMono(String(format: "%02d", h), size: 7, color: theme.inkMuted, at: CGPoint(x: tx, y: pr.maxY + 5), anchor: h == 0 ? .topLeading : (h == 24 ? .topTrailing : .top))
                } else if h % 3 == 0 { medT.addRect(CGRect(x: tx - 0.35, y: pr.maxY, width: 0.7, height: 2.8)) }
                else { minT.addRect(CGRect(x: tx - 0.3, y: pr.maxY, width: 0.6, height: 1.7)) }
            }
            ctx.fill(minT, with: .color(theme.hairline))
            ctx.fill(medT, with: .color(theme.hairlineStrong.opacity(0.70)))
            ctx.fill(majT, with: .color(theme.hairlineStrong))
            if theme.isMultiColorSpectrum { ctx.fillRect(CGRect(x: pr.midX - 0.55, y: pr.maxY, width: 1.1, height: 4.2), color: theme.accentTertiary) }
        }
    }

    private func diurnalOverlayCanvas(profile: MonthDiurnalProfile, hoveredDayBins: [Double]?, hoveredBinIndex: Int?) -> some View {
        Canvas { ctx, size in
            let bins = profile.bins, bc = bins.count
            guard bc > 0, profile.maxBinHours > 0 else { return }
            let pr = CGRect(x: 0, y: 2, width: max(40, size.width), height: max(20, size.height - 16))
            let bw = pr.width / CGFloat(bc), uH = pr.height - 4, maxV = profile.maxBinHours

            if let b = hoveredBinIndex, bins.indices.contains(b) {
                let x0 = pr.minX + CGFloat(b) * bw, cx = x0 + bw * 0.5, norm = CGFloat(min(1, max(0, bins[b] / maxV))), cy = pr.maxY - norm * uH
                ctx.fillRect(CGRect(x: x0, y: pr.minY, width: bw, height: pr.height), color: theme.accent.opacity(theme.isDark ? 0.18 : 0.11))
                ctx.fillRect(CGRect(x: x0, y: pr.minY, width: bw, height: 1.5), color: theme.accent)
                if norm > 0.005 {
                    ctx.fillRect(CGRect(x: x0 + 0.5, y: cy, width: max(1.6, bw - 1), height: pr.maxY - cy), color: theme.accent.opacity(theme.isDark ? 0.52 : 0.42))
                    ctx.fillRect(CGRect(x: x0, y: cy - 0.5, width: bw, height: 1.6), color: theme.accent)
                }
                ctx.strokeLine(CGPoint(x: cx, y: pr.minY), CGPoint(x: cx, y: pr.maxY), color: theme.accent.opacity(0.82), lineWidth: 0.8)
                ctx.fillRect(.centered(at: CGPoint(x: cx, y: cy), size: 3), color: theme.accent)
                ctx.fillRect(CGRect(x: cx - 0.55, y: pr.maxY, width: 1.1, height: 4.4), color: theme.accent)
            } else if let dayBins = hoveredDayBins {
                let cap = 24.0 / Double(max(1, dayBins.count))
                var caps = Path(), stems = Path(), crest = Path()
                for i in 0..<min(bc, dayBins.count) where dayBins[i] > 0.0005 {
                    let inten = min(1, max(0, dayBins[i] / cap)), x0 = pr.minX + CGFloat(i) * bw, cx = x0 + bw * 0.5
                    ctx.fillRect(CGRect(x: x0, y: pr.minY, width: bw, height: pr.height), color: theme.accent.opacity((theme.isDark ? 0.16 : 0.10) * (0.45 + 0.55 * inten)))
                    caps.addRect(CGRect(x: x0, y: pr.minY, width: bw, height: 1.5))
                    let sh = max(3.5, CGFloat(inten) * uH), sw = max(1.8, min(2.6, bw * 0.34)), ty = pr.maxY - sh
                    stems.addRect(CGRect(x: cx - sw * 0.5, y: ty, width: sw, height: sh))
                    crest.addSegment(CGPoint(x: x0, y: ty), CGPoint(x: x0 + bw, y: ty))
                }
                ctx.fillIfNonEmpty(caps, color: theme.accent)
                ctx.fillIfNonEmpty(stems, color: theme.accent.opacity(theme.isDark ? 0.92 : 0.86))
                ctx.strokeIfNonEmpty(crest, color: theme.accent, lineWidth: 1.35)
            } else if let s = profile.peakWindowStartBin, let e = profile.peakWindowEndBin, e > s {
                let cs = max(0, min(bc - 1, s)), ce = max(cs + 1, min(bc, e)), px0 = pr.minX + CGFloat(cs) * bw, pw = CGFloat(ce - cs) * bw
                ctx.fillRect(CGRect(x: px0, y: pr.minY, width: pw, height: pr.height), color: theme.accent.opacity(theme.isDark ? 0.11 : 0.065))
                ctx.fillRect(CGRect(x: px0, y: pr.minY, width: pw, height: 1.5), color: theme.accent)
                var dots = Path(), stems = Path(), crest = Path()
                Self.addDiurnalStipple(into: &dots, bins: bins, binRange: cs..<ce, maxVal: maxV, plotRect: pr, usableH: uH)
                for i in cs..<ce {
                    let norm = CGFloat(min(1, max(0, bins[i] / maxV))), x0 = pr.minX + CGFloat(i) * bw, ty = pr.maxY - norm * uH
                    if norm > 0.01 { stems.addRect(CGRect(x: x0 + bw * 0.5 - 0.8, y: ty, width: 1.6, height: pr.maxY - ty)) }
                    crest.addSegment(CGPoint(x: x0, y: ty), CGPoint(x: x0 + bw, y: ty))
                }
                ctx.fillIfNonEmpty(dots, color: theme.accent.opacity(theme.isDark ? 0.72 : 0.62))
                ctx.fillIfNonEmpty(stems, color: theme.accent.opacity(theme.isDark ? 0.90 : 0.85))
                ctx.strokeIfNonEmpty(crest, color: theme.accent, lineWidth: 1.35)
            }
        }
    }
}
