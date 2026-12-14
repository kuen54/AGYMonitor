import SwiftUI
import AppKit
import QuartzCore

// Time Tab Instrument Visualization M3:
// MonthElevationInstrumentChart — 30-day elevation sequence + 48-bin 24h diurnal profile + pure GPU CoreAnimation overlays.

// MARK: - Memoization Cache & Elevation CGContext Helpers

private enum MonthDiurnalProfileCache {
    private static let lru = ThreadSafeLRU<TimeDigestCacheKey, MonthDiurnalProfile>(maxEntries: 8)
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
        return (lru.getOrBuild(TimeDigestCacheKey(ints: [year, month, keys.count, total, count, digest], strings: [])) {
            InstrumentMath.buildMonthDiurnalProfile(days: days, year: year, month: month, binCount: 48, peakWindowBins: 4)
        }, digest)
    }
}

private func cgAddCornerBrackets(_ path: CGMutablePath, rect: CGRect, arm: CGFloat) {
    let a = min(arm, min(rect.width * 0.45, rect.height * 0.45))
    guard a > 0.5 else { return }
    let (x0, x1, y0, y1) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
    path.move(to: CGPoint(x: x0, y: y0 + a)); path.addLine(to: CGPoint(x: x0, y: y0)); path.addLine(to: CGPoint(x: x0 + a, y: y0))
    path.move(to: CGPoint(x: x1 - a, y: y0)); path.addLine(to: CGPoint(x: x1, y: y0)); path.addLine(to: CGPoint(x: x1, y: y0 + a))
    path.move(to: CGPoint(x: x0, y: y1 - a)); path.addLine(to: CGPoint(x: x0, y: y1)); path.addLine(to: CGPoint(x: x0 + a, y: y1))
    path.move(to: CGPoint(x: x1 - a, y: y1)); path.addLine(to: CGPoint(x: x1, y: y1)); path.addLine(to: CGPoint(x: x1, y: y1 - a))
}

/// Single-pass clipped diagonal hatch across an arbitrary batch of column/band rects (<= 2.2 ms cold render).
private func cgStrokeClippedDiagonalHatch(in ctx: CGContext, rects: [CGRect], step: CGFloat, color: CGColor, lineWidth: CGFloat) {
    guard !rects.isEmpty else { return }
    var bounds = rects[0]
    for r in rects.dropFirst() { bounds = bounds.union(r) }
    guard bounds.width > 0.5, bounds.height > 0.5 else { return }
    ctx.saveGState()
    ctx.clip(to: rects)
    let hatch = CGMutablePath()
    cgAddDiagonalHatch(hatch, in: bounds, step: step)
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    ctx.addPath(hatch)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Month Elevation Sequence + 24H Diurnal Profile (Month M3)

private struct MonthElevationSlot: Equatable {
    let dayNum: Int, key: String, seconds: Int, hours: Double, sessionCount: Int
    let isWeekend: Bool, isMonday: Bool, isToday: Bool, shortMondayLabel: String?, weekdayIndex: Int
    let intervalSpanText: String?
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

private struct CGHatchedColumnBatch {
    var washRects: [CGRect] = [], capRects: [CGRect] = []
    let walls = CGMutablePath()
    mutating func append(_ rect: CGRect, capOutset: CGFloat, capH: CGFloat) {
        washRects.append(rect)
        cgAddSegment(walls, CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.minY))
        cgAddSegment(walls, CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.minY))
        capRects.append(CGRect(x: rect.minX - capOutset, y: rect.minY, width: rect.width + capOutset * 2, height: capH))
    }
    func draw(in ctx: CGContext, hatchStep: CGFloat, washCol: CGColor, hatchCol: CGColor, hatchW: CGFloat, wallCol: CGColor, wallW: CGFloat, capCol: CGColor) {
        guard !washRects.isEmpty else { return }
        ctx.setFillColor(washCol)
        ctx.fill(washRects)
        cgStrokeClippedDiagonalHatch(in: ctx, rects: washRects, step: hatchStep, color: hatchCol, lineWidth: hatchW)
        cgStrokePath(ctx, walls, color: wallCol, lineWidth: wallW)
        ctx.setFillColor(capCol)
        ctx.fill(capRects)
    }
}

private struct MonthElevationCAToken: Hashable {
    let monthPrefix: String
    let todayKey: String
    let monthTotal: Int
    let peakIdx: Int
    let profileDigest: Int
    let theme: AGYTheme.CacheKey
}

/// Immutable snapshot handed to both CoreAnimation overlays (rebuilt only on rare plate body evaluations).
private struct MonthElevationCAConfig {
    let token: MonthElevationCAToken
    let month: Int
    let timeData: TimeData
    let slots: [MonthElevationSlot]
    let peakIdx: Int?
    let scale: MonthElevationScale
    let monthTotal: Int
    let profile: MonthDiurnalProfile
    let theme: AGYTheme
}

private struct MonthElevationCAPalette {
    let isDark: Bool
    let accent: CGColor
    let inkSecondary: CGColor
    let inkMuted: CGColor
    let bandFill: CGColor, bandStroke: CGColor
    let colWash: CGColor, colHatch: CGColor
    let binBand: CGColor, binBar: CGColor, binVLine: CGColor

    init(theme: AGYTheme) {
        let d = theme.isDark
        let a = resolveCGColor(theme.accent, isDark: d)
        isDark = d
        accent = a
        inkSecondary = resolveCGColor(theme.inkSecondary, isDark: d)
        inkMuted = resolveCGColor(theme.inkMuted, isDark: d)
        bandFill = cgColorWithAlphaScale(a, d ? 0.10 : 0.06)
        bandStroke = cgColorWithAlphaScale(a, d ? 0.55 : 0.45)
        colWash = cgColorWithAlphaScale(a, d ? 0.34 : 0.22)
        colHatch = cgColorWithAlphaScale(a, d ? 0.85 : 0.72)
        binBand = cgColorWithAlphaScale(a, d ? 0.18 : 0.11)
        binBar = cgColorWithAlphaScale(a, d ? 0.52 : 0.42)
        binVLine = cgColorWithAlphaScale(a, 0.82)
    }
}

/// Tiny non-ObservableObject `@MainActor` hub linking the upper 31-day elevation `NSView` and the lower 24H diurnal `NSView`.
/// Day hover (upper) swaps BOTH header `CGImage` badges and the lower per-day diurnal `CGImage` overlay; bin hover (lower)
/// swaps the lower header badge — all via direct `CALayer.contents` mutation with ZERO SwiftUI invalidation.
@MainActor
private final class MonthElevationCACoordinator {
    let upperChannel = DirectHeaderBadgeChannel()
    let lowerChannel = DirectHeaderBadgeChannel()
    let restingCache = TimeRestingBadgeCache()
    weak var upperView: MonthElevationUpperCAView?
    weak var lowerView: MonthDiurnalLowerCAView?

    private(set) var config: MonthElevationCAConfig?
    private(set) var palette: MonthElevationCAPalette?
    private var upperDayBadges: [Int: CGRasterizedBadge] = [:]
    private var lowerDayBadges: [Int: CGRasterizedBadge] = [:]
    private var lowerBinBadges: [Int: CGRasterizedBadge] = [:]
    private var dayBinsCache: [Int: [Double]] = [:]

    func sync(_ next: MonthElevationCAConfig) {
        let changed = config?.token != next.token
        config = next
        guard changed else { return }
        palette = MonthElevationCAPalette(theme: next.theme)
        upperDayBadges.removeAll(keepingCapacity: true)
        lowerDayBadges.removeAll(keepingCapacity: true)
        lowerBinBadges.removeAll(keepingCapacity: true)
        dayBinsCache.removeAll(keepingCapacity: true)
        upperView?.resetForConfigChange()
        lowerView?.resetForConfigChange()
        upperChannel.setHoverBadge(nil)
        lowerChannel.setHoverBadge(nil)
    }

    /// Upper elevation day focus changed (`nil` == hover ended).
    func upperDayHover(_ idx: Int?) {
        guard let idx, let cfg = config, let pal = palette, cfg.slots.indices.contains(idx) else {
            upperChannel.setHoverBadge(nil)
            if lowerView?.isHoveringBin != true { lowerChannel.setHoverBadge(nil) }
            lowerView?.showDayOverlay(nil)
            return
        }
        if lowerView?.isHoveringBin == true { lowerView?.handleHoverExit() }
        upperChannel.setHoverBadge(upperDayBadge(idx, cfg, pal))
        lowerChannel.setHoverBadge(lowerDayBadge(idx, cfg, pal))
        lowerView?.showDayOverlay(idx)
    }

    /// Lower diurnal bin focus changed (`nil` == hover ended).
    func lowerBinHover(_ idx: Int?) {
        guard let idx, let cfg = config, let pal = palette, cfg.profile.bins.indices.contains(idx) else {
            if upperView?.isHoveringDay != true { lowerChannel.setHoverBadge(nil) }
            return
        }
        if upperView?.isHoveringDay == true { upperView?.handleHoverExit() }
        lowerChannel.setHoverBadge(lowerBinBadge(idx, cfg, pal))
    }

    func dayBins(_ idx: Int) -> [Double] {
        if let hit = dayBinsCache[idx] { return hit }
        guard let cfg = config, cfg.slots.indices.contains(idx) else { return [] }
        let built = InstrumentMath.buildDayDiurnalBins(intervals: cfg.timeData.days[cfg.slots[idx].key]?.intervals ?? [], binCount: cfg.profile.bins.count)
        dayBinsCache[idx] = built
        return built
    }

    private func upperDayBadge(_ idx: Int, _ cfg: MonthElevationCAConfig, _ pal: MonthElevationCAPalette) -> CGRasterizedBadge? {
        if let hit = upperDayBadges[idx] { return hit }
        let s = cfg.slots[idx], tag = String(format: "%02d/%02d", cfg.month, s.dayNum)
        let text = s.seconds > 0 ? "\(tag) · \(TimeLogic.formatDurationShort(s.seconds).uppercased()) · \(s.sessionCount) SESS" : "\(tag) · 0M"
        let built = rasterizeCGMonoLineBadge(
            runs: [
                CGBadgeTextRun("▪", size: 8, weight: .semibold, color: pal.accent, tabular: false),
                CGBadgeTextRun(text, size: 8, weight: .semibold, color: s.seconds > 0 ? pal.accent : pal.inkSecondary),
            ],
            spacing: 3,
            height: 12
        )
        upperDayBadges[idx] = built
        return built
    }

    private func lowerDayBadge(_ idx: Int, _ cfg: MonthElevationCAConfig, _ pal: MonthElevationCAPalette) -> CGRasterizedBadge? {
        if let hit = lowerDayBadges[idx] { return hit }
        let s = cfg.slots[idx], tag = String(format: "%02d/%02d", cfg.month, s.dayNum)
        let run: CGBadgeTextRun = s.intervalSpanText.map { CGBadgeTextRun("\(tag) · \($0)", size: 7.5, weight: .semibold, color: pal.accent) }
            ?? CGBadgeTextRun("\(tag) · 0M", size: 7.5, color: pal.inkMuted)
        let built = rasterizeCGMonoLineBadge(runs: [run], height: 11)
        lowerDayBadges[idx] = built
        return built
    }

    private func lowerBinBadge(_ idx: Int, _ cfg: MonthElevationCAConfig, _ pal: MonthElevationCAPalette) -> CGRasterizedBadge? {
        if let hit = lowerBinBadges[idx] { return hit }
        let bc = max(1, cfg.profile.bins.count), secs = Int((cfg.profile.bins[idx] * 3600).rounded())
        let text = "\(MonthElevationInstrumentChart.formatBinWindowClock(startBin: idx, endBin: idx + 1, binCount: bc)) · \(formatCompactHours(secs))"
        let built = rasterizeCGMonoLineBadge(runs: [CGBadgeTextRun(text, size: 7.5, weight: .semibold, color: secs > 0 ? pal.accent : pal.inkMuted)], height: 11)
        lowerBinBadges[idx] = built
        return built
    }
}

/// Inert lifetime box owned via `@StateObject` (ZERO `@Published`) so MonthElevation hover sweeps never invalidate outer body or static canvases.
@MainActor
private final class MonthElevationHoverBox: ObservableObject {
    let coordinator = MonthElevationCACoordinator()
}

struct MonthElevationInstrumentChart: View, Equatable {
    let timeData: TimeData, year: Int, month: Int
    private let todayKey: String

    init(timeData: TimeData, year: Int, month: Int) {
        self.timeData = timeData
        self.year = year
        self.month = month
        self.todayKey = AppDate.dayKey(Date())
    }

    static func == (lhs: MonthElevationInstrumentChart, rhs: MonthElevationInstrumentChart) -> Bool {
        lhs.year == rhs.year && lhs.month == rhs.month && lhs.todayKey == rhs.todayKey && lhs.timeData == rhs.timeData
    }

    var body: some View {
        MonthElevationPlateContent(timeData: timeData, year: year, month: month, todayKey: todayKey)
    }

    fileprivate static func plotRect(for size: CGSize) -> CGRect { CGRect(x: 22, y: 13, width: max(40, size.width - 22), height: max(40, size.height - 30)) }
    fileprivate static func yForHours(_ h: Double, ceiling: Double, plotRect: CGRect) -> CGFloat {
        ceiling > 0 ? plotRect.maxY - CGFloat(min(1, max(0, h / ceiling))) * plotRect.height : plotRect.maxY
    }
    fileprivate static func columnRect(index: Int, hours: Double, ceiling: Double, plotRect: CGRect, slotW: CGFloat) -> CGRect {
        let topY = yForHours(hours, ceiling: ceiling, plotRect: plotRect)
        return CGRect(x: plotRect.minX + CGFloat(index) * slotW + 1.45, y: topY, width: max(2, slotW - 2.9), height: max(2, plotRect.maxY - topY))
    }
    fileprivate static func formatBinWindowClock(startBin: Int, endBin: Int, binCount: Int) -> String {
        let s = 86400 / max(1, binCount)
        return "\(TimeLogic.formatClock(max(0, min(86400, startBin * s))))–\(TimeLogic.formatClock(max(0, min(86400, endBin * s))))"
    }
    fileprivate static func diurnalPlotRect(for size: CGSize) -> CGRect { CGRect(x: 0, y: 2, width: max(40, size.width), height: max(20, size.height - 16)) }

    /// Resting (no-hover) peak-window highlight of the 24H diurnal profile — shared by the GPU overlay's pre-rasterized
    /// resting `CGImage` layer and the `telemetryStaticRender` CG artwork fallback (pixel-identical in both paths).
    fileprivate static func diurnalPeakWindowBounds(size: CGSize, profile: MonthDiurnalProfile) -> CGRect? {
        let bc = profile.bins.count
        guard bc > 0, profile.maxBinHours > 0, let s = profile.peakWindowStartBin, let e = profile.peakWindowEndBin, e > s else { return nil }
        let pr = diurnalPlotRect(for: size), bw = pr.width / CGFloat(bc)
        let cs = max(0, min(bc - 1, s)), ce = max(cs + 1, min(bc, e))
        return CGRect(x: pr.minX + CGFloat(cs) * bw - 1, y: pr.minY - 1, width: CGFloat(ce - cs) * bw + 2, height: pr.height + 2)
    }

    fileprivate static func drawCGDiurnalPeakWindow(in ctx: CGContext, size: CGSize, profile: MonthDiurnalProfile, accent: CGColor, isDark: Bool) {
        let bins = profile.bins, bc = bins.count
        guard bc > 0, profile.maxBinHours > 0, let s = profile.peakWindowStartBin, let e = profile.peakWindowEndBin, e > s else { return }
        let pr = diurnalPlotRect(for: size), bw = pr.width / CGFloat(bc), uH = pr.height - 4, maxV = profile.maxBinHours
        let cs = max(0, min(bc - 1, s)), ce = max(cs + 1, min(bc, e)), px0 = pr.minX + CGFloat(cs) * bw, pw = CGFloat(ce - cs) * bw
        ctx.setFillColor(cgColorWithAlphaScale(accent, isDark ? 0.11 : 0.065))
        ctx.fill(CGRect(x: px0, y: pr.minY, width: pw, height: pr.height))
        ctx.setFillColor(accent)
        ctx.fill(CGRect(x: px0, y: pr.minY, width: pw, height: 1.5))
        var dots: [CGRect] = []
        appendCGDiurnalStipple(into: &dots, bins: bins, binRange: cs..<ce, maxVal: maxV, plotRect: pr, usableH: uH)
        var stems: [CGRect] = []
        let crest = CGMutablePath()
        for i in cs..<ce {
            let norm = CGFloat(min(1, max(0, bins[i] / maxV))), x0 = pr.minX + CGFloat(i) * bw, ty = pr.maxY - norm * uH
            if norm > 0.01 { stems.append(CGRect(x: x0 + bw * 0.5 - 0.8, y: ty, width: 1.6, height: pr.maxY - ty)) }
            cgAddSegment(crest, CGPoint(x: x0, y: ty), CGPoint(x: x0 + bw, y: ty))
        }
        if !dots.isEmpty {
            ctx.setFillColor(cgColorWithAlphaScale(accent, isDark ? 0.72 : 0.62))
            ctx.fill(dots)
        }
        if !stems.isEmpty {
            ctx.setFillColor(cgColorWithAlphaScale(accent, isDark ? 0.90 : 0.85))
            ctx.fill(stems)
        }
        cgStrokePath(ctx, crest, color: accent, lineWidth: 1.35)
    }

    fileprivate static func appendCGDiurnalStipple(into rects: inout [CGRect], bins: [Double], binRange: Range<Int>, maxVal: Double, plotRect: CGRect, usableH: CGFloat) {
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
                if Double(stippleHash(ix + 11, iy + 37) & 0xFF) / 255.0 < (0.55 - 0.25 * depth) * Double(0.45 + 0.55 * norm) {
                    rects.append(CGRect(x: px, y: py, width: 1, height: 1))
                }
            }
        }
    }
}

private struct MonthElevationPlateContent: View {
    let timeData: TimeData, year: Int, month: Int

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @StateObject private var hoverBox = MonthElevationHoverBox()

    private let monthPrefix: String
    private let titleSuffix: String
    private let todayKey: String
    private let dayCount: Int
    private let slots: [MonthElevationSlot]
    private let monthTotal: Int
    private let activeDays: Int
    private let avgSec: Int
    private let longest: Int
    private let peakIdx: Int?
    private let peakSlot: MonthElevationSlot?
    private let profile: MonthDiurnalProfile
    private let profileDigest: Int
    private let scale: MonthElevationScale

    init(timeData: TimeData, year: Int, month: Int, todayKey: String) {
        self.timeData = timeData
        self.year = year
        self.month = month
        let prefix = String(format: "%04d-%02d-", year, month)
        self.monthPrefix = prefix
        self.titleSuffix = String(format: "%04d.%02d", year, month)
        let cal = AppDate.gregorian
        self.todayKey = todayKey
        let count = AppDate.daysInMonth(year: year, month: month) ?? 30
        self.dayCount = count

        let monthKeys = timeData.days.keys.filter { $0.hasPrefix(prefix) }
        let total = TimeLogic.totalSeconds(in: timeData.days, dayKeys: monthKeys)
        self.monthTotal = total
        self.longest = TimeLogic.longestIntervalSeconds(in: timeData.days, dayKeys: monthKeys)

        var builtSlots: [MonthElevationSlot] = [], active = 0, pIdx: Int?, pSec = 0
        builtSlots.reserveCapacity(count)
        for d in 1...count {
            let key = String(format: "%04d-%02d-%02d", year, month, d), u = timeData.days[key], secs = u?.totalSeconds ?? 0
            if secs > 0 {
                active += 1
                if secs > pSec {
                    pSec = secs
                    pIdx = d - 1
                }
            }
            let wd = cal.date(from: DateComponents(year: year, month: month, day: d)).map { cal.component(.weekday, from: $0) } ?? 2
            let spanText: String? = {
                guard let ivs = u?.intervals, let mn = ivs.map(\.startSec).min(), let mx = ivs.map(\.endSec).max(), mx > mn else { return nil }
                return "\(TimeLogic.formatClock(mn))–\(TimeLogic.formatClock(mx))"
            }()
            builtSlots.append(MonthElevationSlot(
                dayNum: d, key: key, seconds: secs, hours: Double(secs) / 3600.0, sessionCount: u?.intervals.count ?? 0,
                isWeekend: wd == 1 || wd == 7, isMonday: wd == 2, isToday: key == todayKey,
                shortMondayLabel: wd == 2 ? String(format: "%02d/%02d", month, d) : nil,
                weekdayIndex: (wd + 5) % 7,
                intervalSpanText: spanText
            ))
        }
        self.slots = builtSlots
        self.activeDays = active
        self.avgSec = active > 0 ? total / active : 0
        self.peakIdx = pIdx
        self.peakSlot = pIdx.map { builtSlots[$0] }
        let cached = MonthDiurnalProfileCache.profile(days: timeData.days, year: year, month: month)
        self.profile = cached.profile
        self.profileDigest = cached.digest
        self.scale = MonthElevationScale.make(peakHours: Double(pSec) / 3600.0)
    }

    var body: some View {
        let noDataLabel = loc("noData").uppercased()
        let weekdaySymbols = mondayFirstWeekdaySymbols(loc)
        let currentTheme = theme
        let lang = loc.language
        let upperKey = TelemetryArtKey("monthElevCG", ints: [year, month, monthTotal, avgSec, peakIdx ?? -1, profileDigest], strings: [todayKey, lang.rawValue, noDataLabel], theme: currentTheme.cacheKey)
        let lowerKey = TelemetryArtKey("monthDiurnalCG", ints: [year, month, monthTotal, Int((profile.maxBinHours * 100).rounded()), profileDigest], strings: [noDataLabel], theme: currentTheme.cacheKey)
        let coordinator = hoverBox.coordinator
        let caConfig = MonthElevationCAConfig(
            token: MonthElevationCAToken(monthPrefix: monthPrefix, todayKey: todayKey, monthTotal: monthTotal, peakIdx: peakIdx ?? -1, profileDigest: profileDigest, theme: currentTheme.cacheKey),
            month: month,
            timeData: timeData,
            slots: slots,
            peakIdx: peakIdx,
            scale: scale,
            monthTotal: monthTotal,
            profile: profile,
            theme: currentTheme
        )
        let upperResting = upperRestingBadge(coordinator: coordinator, theme: currentTheme)
        let lowerResting = lowerRestingBadge(coordinator: coordinator, theme: currentTheme)

        return VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeMonthTotal"), TimeLogic.formatDurationShort(monthTotal)),
                (loc("timeDailyAvg"), TimeLogic.formatDurationShort(avgSec)),
                (loc("timeLongest"), TimeLogic.formatDurationShort(longest)),
            ])
            VStack(alignment: .leading, spacing: 6) {
                PlateHeaderRow(index: "03.2", title: "MONTH ELEVATION // \(titleSuffix)") {
                    DirectHeaderBadgeView(channel: coordinator.upperChannel, restingBadge: upperResting, height: 12) {
                        MonthElevationUpperHeaderStatic(monthTotal: monthTotal, avgSec: avgSec, peakSlot: peakSlot)
                    }
                    .frame(width: isStaticRender ? nil : max(146, ceil(upperResting?.size.width ?? 0)), alignment: .trailing)
                }
                .frame(height: 12)

                GeometryReader { geo in
                    ZStack {
                        CachedCGTelemetryArtwork(key: upperKey, width: geo.size.width, height: geo.size.height) { ctx, size in
                            drawCGStaticElevation(
                                in: ctx,
                                size: size,
                                weekdaySymbols: weekdaySymbols,
                                language: lang,
                                noDataLabel: noDataLabel,
                                theme: currentTheme
                            )
                        }
                        .allowsHitTesting(false)

                        if !isStaticRender {
                            MonthElevationUpperCAOverlay(config: caConfig, caCoordinator: coordinator)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(height: 148)
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 9)

            HairlineRule(showCrosshairs: true)

            VStack(alignment: .leading, spacing: 5) {
                MonthElevationDiurnalHeader(profile: profile, channel: coordinator.lowerChannel, restingBadge: lowerResting)

                GeometryReader { geo in
                    ZStack {
                        CachedCGTelemetryArtwork(key: lowerKey, width: geo.size.width, height: geo.size.height) { ctx, size in
                            drawCGStaticDiurnal(
                                in: ctx,
                                size: size,
                                noDataLabel: noDataLabel,
                                theme: currentTheme
                            )
                        }
                        .allowsHitTesting(false)

                        if monthTotal > 0 {
                            if isStaticRender {
                                let peakKey = TelemetryArtKey("monthDiurnalPeakCG", ints: [year, month, monthTotal, profileDigest], theme: currentTheme.cacheKey)
                                let peakProfile = profile
                                CachedCGTelemetryArtwork(key: peakKey, width: geo.size.width, height: geo.size.height) { ctx, size in
                                    MonthElevationInstrumentChart.drawCGDiurnalPeakWindow(
                                        in: ctx,
                                        size: size,
                                        profile: peakProfile,
                                        accent: resolveCGColor(currentTheme.accent, isDark: currentTheme.isDark),
                                        isDark: currentTheme.isDark
                                    )
                                }
                                .allowsHitTesting(false)
                            } else {
                                MonthDiurnalLowerCAOverlay(config: caConfig, caCoordinator: coordinator)
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(height: 54)
            }
            .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 9)
            HairlineRule(showCrosshairs: false)
            SpecimenColophon(note: "* Daily active elevation (01–\(dayCount)) & aggregated 24h diurnal rhythm", figure: "FIG. 03")
        }
    }

    private func upperRestingBadge(coordinator: MonthElevationCACoordinator, theme: AGYTheme) -> CGRasterizedBadge? {
        guard monthTotal > 0 else { return nil }
        let avgText = "AVG \(TimeLogic.formatDurationShort(avgSec).uppercased())"
        let peakText = peakSlot.map { "PEAK \(TimeLogic.formatDurationShort($0.seconds).uppercased())" }
        return coordinator.restingCache.badge(TimeBadgeKey(text: "U|\(avgText)|\(peakText ?? "")", theme: theme.cacheKey)) {
            let isDark = theme.isDark
            let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
            var runs = [CGBadgeTextRun(avgText, size: 8, color: resolveCGColor(colTone.opacity(isDark ? 0.92 : 0.88), isDark: isDark))]
            if let pk = peakText {
                runs.append(CGBadgeTextRun("·", size: 8, color: resolveCGColor(theme.inkMuted, isDark: isDark), tabular: false))
                runs.append(CGBadgeTextRun(pk, size: 8, weight: .semibold, color: resolveCGColor(theme.accent, isDark: isDark)))
            }
            return rasterizeCGMonoLineBadge(runs: runs, spacing: 3, height: 12)
        }
    }

    private func lowerRestingBadge(coordinator: MonthElevationCACoordinator, theme: AGYTheme) -> CGRasterizedBadge? {
        guard let s = profile.peakWindowStartBin, let e = profile.peakWindowEndBin, e > s else { return nil }
        let text = "PEAK \(MonthElevationInstrumentChart.formatBinWindowClock(startBin: s, endBin: e, binCount: max(1, profile.bins.count)))"
        return coordinator.restingCache.badge(TimeBadgeKey(text: "L|\(text)", theme: theme.cacheKey)) {
            rasterizeCGMonoLineBadge(runs: [CGBadgeTextRun(text, size: 7.5, weight: .semibold, color: resolveCGColor(theme.accent, isDark: theme.isDark))], height: 11)
        }
    }

    private func drawCGStaticElevation(in ctx: CGContext, size: CGSize, weekdaySymbols: [String], language: AppLanguage, noDataLabel: String, theme: AGYTheme) {
        let isDark = theme.isDark
        let avgHours = Double(avgSec) / 3600.0
        let count = max(1, slots.count), pr = MonthElevationInstrumentChart.plotRect(for: size), slotW = pr.width / CGFloat(count)
        let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary

        // Resolve theme base colors once per render (zero redundant NSAppearance transitions)
        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
        let colToneCG = resolveCGColor(colTone, isDark: isDark)
        let hairlineCG = resolveCGColor(theme.hairline, isDark: isDark)
        let hairlineStrongCG = resolveCGColor(theme.hairlineStrong, isDark: isDark)
        let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)
        let inkSecondaryCG = resolveCGColor(theme.inkSecondary, isDark: isDark)
        let mutedCG = resolveCGColor(theme.inkMuted, isDark: isDark)
        let canvasCG = resolveCGColor(theme.canvas, isDark: isDark)
        let surfaceCG = resolveCGColor(theme.surface, isDark: isDark)
        let surfaceRaisedCG = resolveCGColor(theme.surfaceRaised, isDark: isDark)

        ctx.setFillColor(theme.isNotch ? cgColorWithAlphaScale(surfaceRaisedCG, 0.55) : (isDark ? cgColorWithAlphaScale(surfaceCG, 0.42) : cgColorWithAlphaScale(surfaceRaisedCG, 0.50)))
        ctx.fill(pr)

        var wkFillRects: [CGRect] = []
        wkFillRects.reserveCapacity(10)
        for (i, s) in slots.enumerated() where s.isWeekend {
            wkFillRects.append(CGRect(x: pr.minX + CGFloat(i) * slotW, y: pr.minY, width: slotW, height: pr.height))
        }
        if !wkFillRects.isEmpty {
            let wkFillCG = theme.isNotch
                ? resolveCGColor(Color.white.opacity(0.035), isDark: isDark)
                : (isDark ? resolveCGColor(Color.white.opacity(0.026), isDark: isDark) : cgColorWithAlphaScale(surfaceCG, 0.62))
            ctx.setFillColor(wkFillCG)
            ctx.fill(wkFillRects)
            cgStrokeClippedDiagonalHatch(
                in: ctx,
                rects: wkFillRects,
                step: 5.5,
                color: cgColorWithAlphaScale(hairlineCG, theme.isNotch ? 0.44 : (isDark ? 0.36 : 0.34)),
                lineWidth: 0.45
            )
        }

        let hGrid = CGMutablePath(), monLines = CGMutablePath(), monTicks = CGMutablePath(), yTicks = CGMutablePath()
        for refH in [scale.midTick, scale.topTick] {
            let ry = MonthElevationInstrumentChart.yForHours(refH, ceiling: scale.ceiling, plotRect: pr)
            cgAddSegment(hGrid, CGPoint(x: pr.minX, y: ry), CGPoint(x: pr.maxX, y: ry))
        }
        cgStrokePath(ctx, hGrid, color: cgColorWithAlphaScale(hairlineCG, isDark ? 0.65 : 0.60), lineWidth: 0.5, dash: [1.5, 2.5])

        var weekIdx = 0, lastR: CGFloat = -1000
        for (i, s) in slots.enumerated() where s.isMonday {
            let bx = pr.minX + CGFloat(i) * slotW
            if i > 0 { cgAddSegment(monLines, CGPoint(x: bx, y: pr.minY), CGPoint(x: bx, y: pr.maxY)) }
            cgAddSegment(monTicks, CGPoint(x: bx, y: pr.minY - 3.5), CGPoint(x: bx, y: pr.minY))
            weekIdx += 1
            if let lbl = s.shortMondayLabel {
                let dx = max(pr.minX + 1.5, bx + 2.5)
                if dx + 36 <= pr.maxX + 2 && dx >= lastR + 4 {
                    drawCGMonoText(in: ctx, text: "W\(weekIdx) \(lbl)", size: 6.5, weight: .regular, color: mutedCG, at: CGPoint(x: dx, y: pr.minY - 3), anchor: .bottomLeading)
                    lastR = dx + 36
                }
            }
        }
        cgStrokePath(ctx, monLines, color: cgColorWithAlphaScale(hairlineStrongCG, isDark ? 0.52 : 0.46), lineWidth: 0.6)
        cgStrokePath(ctx, monTicks, color: cgColorWithAlphaScale(hairlineStrongCG, isDark ? 0.85 : 0.78), lineWidth: 0.75)

        for (v, lbl) in [(0.0, "0H"), (scale.midTick, scale.midLabel), (scale.topTick, scale.topLabel)] {
            let ry = MonthElevationInstrumentChart.yForHours(v, ceiling: scale.ceiling, plotRect: pr)
            cgAddSegment(yTicks, CGPoint(x: pr.minX - 3, y: ry), CGPoint(x: pr.minX, y: ry))
            drawCGMonoText(in: ctx, text: lbl, size: 6.5, weight: .regular, color: mutedCG, at: CGPoint(x: pr.minX - 4.5, y: ry), anchor: .trailing)
        }
        cgStrokePath(ctx, yTicks, color: cgColorWithAlphaScale(hairlineStrongCG, 0.85), lineWidth: 0.7)
        if theme.isMultiColorSpectrum {
            let my = MonthElevationInstrumentChart.yForHours(scale.midTick, ceiling: scale.ceiling, plotRect: pr)
            cgStrokeLine(ctx, CGPoint(x: pr.minX - 3, y: my), CGPoint(x: pr.minX, y: my), color: resolveCGColor(theme.accentTertiary.opacity(0.95), isDark: isDark), lineWidth: 0.95)
        }

        if monthTotal > 0 {
            var reg = CGHatchedColumnBatch(), above = CGHatchedColumnBatch(), pkBatch = CGHatchedColumnBatch()
            let zeros = CGMutablePath()
            var pkRect: CGRect?, pkSlot: MonthElevationSlot?, todayRect: CGRect?
            for (i, s) in slots.enumerated() {
                if s.seconds <= 0 {
                    let cx = pr.minX + (CGFloat(i) + 0.5) * slotW
                    cgAddSegment(zeros, CGPoint(x: cx - 2, y: pr.maxY - 1.2), CGPoint(x: cx + 2, y: pr.maxY - 1.2))
                    continue
                }
                let r = MonthElevationInstrumentChart.columnRect(index: i, hours: s.hours, ceiling: scale.ceiling, plotRect: pr, slotW: slotW)
                if s.isToday { todayRect = r }
                if i == peakIdx {
                    pkRect = r
                    pkSlot = s
                    pkBatch.append(r, capOutset: 0.5, capH: 1.8)
                } else if s.hours >= avgHours {
                    above.append(r, capOutset: 0.3, capH: 1.4)
                } else {
                    reg.append(r, capOutset: 0.2, capH: 1.2)
                }
            }
            reg.draw(
                in: ctx, hatchStep: 3.4,
                washCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.14 : 0.10),
                hatchCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.38 : 0.34), hatchW: 0.6,
                wallCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.56 : 0.48), wallW: 0.6,
                capCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.85 : 0.78)
            )
            above.draw(
                in: ctx, hatchStep: 3.1,
                washCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.24 : 0.18),
                hatchCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.62 : 0.56), hatchW: 0.65,
                wallCol: cgColorWithAlphaScale(colToneCG, isDark ? 0.84 : 0.78), wallW: 0.7,
                capCol: isDark ? colToneCG : cgColorWithAlphaScale(inkPrimaryCG, 0.86)
            )
            cgStrokePath(ctx, zeros, color: cgColorWithAlphaScale(mutedCG, isDark ? 0.55 : 0.50), lineWidth: 0.9)

            if let tr = todayRect, slots.firstIndex(where: \.isToday) != peakIdx {
                let o = CGRect(x: tr.minX - 0.6, y: tr.minY - 0.6, width: tr.width + 1.2, height: tr.height + 0.6)
                ctx.setStrokeColor(cgColorWithAlphaScale(accentCG, isDark ? 0.58 : 0.52))
                ctx.setLineWidth(0.75)
                ctx.stroke(o)
                ctx.setFillColor(cgColorWithAlphaScale(accentCG, 0.85))
                ctx.fill(CGRect(x: o.minX, y: o.minY, width: o.width, height: 1.5))
            }

            var pkCallout: CGRect?, pkBracket: CGRect?
            if let r = pkRect, let ps = pkSlot, let pi = peakIdx {
                if isDark {
                    ctx.setFillColor(cgColorWithAlphaScale(accentCG, 0.14))
                    ctx.fill(r.insetBy(dx: -2, dy: -2))
                }
                pkBatch.draw(
                    in: ctx, hatchStep: 2.9,
                    washCol: cgColorWithAlphaScale(accentCG, isDark ? 0.28 : 0.17),
                    hatchCol: cgColorWithAlphaScale(accentCG, isDark ? 0.76 : 0.64), hatchW: 0.7,
                    wallCol: cgColorWithAlphaScale(accentCG, 0.95), wallW: 0.9,
                    capCol: accentCG
                )
                let br = CGRect(x: r.minX - 2.6, y: max(pr.minY + 1, r.minY - 2.6), width: r.width + 5.2, height: min(r.height + 2.6, 18))
                pkBracket = br
                let fred = CGMutablePath()
                cgAddCornerBrackets(fred, rect: br, arm: 3.4)
                cgStrokePath(ctx, fred, color: accentCG, lineWidth: 0.95)
                ctx.setFillColor(accentCG)
                ctx.fill(.centered(at: CGPoint(x: r.midX, y: r.minY), size: 3))

                let cw: CGFloat = 68, ch: CGFloat = 19.5, reach: CGFloat = 87.7
                let flipL = ((Double(pi + 1) / Double(count)) > 0.62 || (r.maxX + reach) > (pr.maxX - 3)) && (r.minX - reach) >= (pr.minX + 3)
                let ay = min(pr.maxY - 6, max(pr.minY + 4, r.minY + 1.5)), cMinY = min(pr.maxY - ch - 2.5, max(pr.minY + 2.5, r.minY - 9)), ey = cMinY + 5.5
                let ax = flipL ? (r.minX - 3.2) : (r.maxX + 3.2), ex = ax + (flipL ? -9 : 9), lx = ex + (flipL ? -6 : 6)
                let cr = CGRect(x: flipL ? max(pr.minX + 3, lx - 1.5 - cw) : min(pr.maxX - 3 - cw, lx + 1.5), y: cMinY, width: cw, height: ch)
                pkCallout = cr
                let ldr = CGMutablePath()
                ldr.move(to: CGPoint(x: ax, y: ay))
                ldr.addLine(to: CGPoint(x: ex, y: ey))
                ldr.addLine(to: CGPoint(x: lx, y: ey))
                cgStrokePath(ctx, ldr, color: cgColorWithAlphaScale(accentCG, 0.84), lineWidth: 0.8)
                ctx.setFillColor(theme.isNotch ? resolveCGColor(Color.black.opacity(0.92), isDark: isDark) : cgColorWithAlphaScale(isDark ? canvasCG : surfaceRaisedCG, 0.88))
                ctx.fill(cr)

                let enW = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]
                let sub = language == .en
                    ? String(format: "%@  %@ %02d", enW.indices.contains(ps.weekdayIndex) ? enW[ps.weekdayIndex] : "DAY", (1...12).contains(month) ? shortMonthNames[month - 1] : String(format: "%02d", month), ps.dayNum)
                    : String(format: "%@ %02d/%02d", weekdaySymbols.indices.contains(ps.weekdayIndex) ? weekdaySymbols[ps.weekdayIndex].uppercased() : "", month, ps.dayNum)
                let tx = flipL ? cr.maxX - 2 : cr.minX + 2, anc: UnitPoint = flipL ? .trailing : .leading
                drawCGMonoText(in: ctx, text: String(format: "PK.%02d · %@", ps.dayNum, formatCompactHours(ps.seconds)), size: 7.5, weight: .bold, color: accentCG, at: CGPoint(x: tx, y: ey), anchor: anc)
                drawCGMonoText(in: ctx, text: sub, size: 6.2, weight: .regular, color: inkSecondaryCG, at: CGPoint(x: tx, y: ey + 8.5), anchor: anc)
            }

            if avgSec > 0 {
                let ay = MonthElevationInstrumentChart.yForHours(avgHours, ceiling: scale.ceiling, plotRect: pr)
                cgStrokeLine(ctx, CGPoint(x: pr.minX, y: ay), CGPoint(x: pr.maxX, y: ay), color: cgColorWithAlphaScale(inkPrimaryCG, isDark ? 0.58 : 0.48), lineWidth: 0.85, dash: [3.2, 2.4])
                if theme.isMultiColorSpectrum {
                    ctx.setFillColor(resolveCGColor(theme.accentSecondary, isDark: isDark))
                    ctx.fill([CGRect(x: pr.minX, y: ay - 1.25, width: 2.2, height: 2.5), CGRect(x: pr.maxX - 2.2, y: ay - 1.25, width: 2.2, height: 2.5)])
                }
                let ty = min(pr.maxY - 12, max(pr.minY + 2.5, (ay - 13) >= pr.minY + 3 ? ay - 13 : ay + 3.5))
                let lt = CGRect(x: pr.minX + 3.5, y: ty, width: 42, height: 9.5), rt = CGRect(x: pr.maxX - 45.5, y: ty, width: 42, height: 9.5), padL = lt.insetBy(dx: -3, dy: -3)
                let tr = ((peakIdx.map { $0 < 6 } ?? false) || (pkCallout?.intersects(padL) ?? false) || (pkBracket?.intersects(padL) ?? false)) ? rt : lt
                ctx.setFillColor(theme.isNotch ? resolveCGColor(Color.black.opacity(0.95), isDark: isDark) : cgColorWithAlphaScale(canvasCG, 0.94))
                ctx.fill(tr)
                ctx.setStrokeColor(cgColorWithAlphaScale(hairlineStrongCG, theme.isNotch ? 0.78 : 0.55))
                ctx.setLineWidth(0.5)
                ctx.stroke(tr)
                drawCGMonoText(in: ctx, text: "AVG \(formatCompactHours(avgSec))", size: 6.3, weight: .semibold, color: inkSecondaryCG, at: CGPoint(x: tr.midX, y: tr.midY), anchor: .center)
            }
        } else {
            drawCGMonoText(in: ctx, text: noDataLabel, size: 9, weight: .regular, color: mutedCG, at: CGPoint(x: pr.midX, y: pr.midY), anchor: .center, tracking: 0.8)
        }

        ctx.setStrokeColor(cgColorWithAlphaScale(hairlineStrongCG, theme.isNotch ? 0.85 : (isDark ? 0.72 : 0.65)))
        ctx.setLineWidth(0.7)
        ctx.stroke(pr)

        let lastDay = slots.count, labelSet: Set<Int> = [1, 5, 10, 15, 20, 25, lastDay]
        var minRects: [CGRect] = [], majRects: [CGRect] = [], tdRects: [CGRect] = [], pkRects: [CGRect] = []
        for (i, s) in slots.enumerated() {
            let cx = pr.minX + (CGFloat(i) + 0.5) * slotW, isM = labelSet.contains(s.dayNum), isP = (i == peakIdx)
            let tr = CGRect(x: cx - 0.4, y: pr.maxY, width: 0.8, height: (isM || s.isToday || isP) ? 4.2 : 2.0)
            if s.isToday {
                tdRects.append(tr)
                tdRects.append(isM ? CGRect(x: cx - 1.3, y: pr.maxY - 2.6, width: 2.6, height: 2.6) : CGRect(x: cx - 1.6, y: pr.maxY + 6.5, width: 3.2, height: 3.2))
            } else if isP { pkRects.append(tr) } else if isM { majRects.append(tr) } else { minRects.append(tr) }
            if isM {
                drawCGMonoText(
                    in: ctx,
                    text: String(format: "%02d", s.dayNum),
                    size: 7,
                    weight: (isP || s.isToday) ? .semibold : .regular,
                    color: (isP || s.isToday) ? accentCG : mutedCG,
                    at: CGPoint(x: s.dayNum == 1 ? pr.minX : (s.dayNum == lastDay ? pr.maxX : cx), y: pr.maxY + 5.5),
                    anchor: s.dayNum == 1 ? .topLeading : (s.dayNum == lastDay ? .topTrailing : .top)
                )
            }
        }
        if !minRects.isEmpty { ctx.setFillColor(hairlineCG); ctx.fill(minRects) }
        if !majRects.isEmpty { ctx.setFillColor(hairlineStrongCG); ctx.fill(majRects) }
        if !pkRects.isEmpty { ctx.setFillColor(accentCG); ctx.fill(pkRects) }
        if !tdRects.isEmpty { ctx.setFillColor(accentCG); ctx.fill(tdRects) }
    }

    private func drawCGStaticDiurnal(in ctx: CGContext, size: CGSize, noDataLabel: String, theme: AGYTheme) {
        let isDark = theme.isDark
        let pr = CGRect(x: 0, y: 2, width: max(40, size.width), height: max(20, size.height - 16))
        let bins = profile.bins, bc = max(1, bins.count), bw = pr.width / CGFloat(bc), maxV = max(0.0001, profile.maxBinHours)
        let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary

        let colToneCG = resolveCGColor(colTone, isDark: isDark)
        let hairlineCG = resolveCGColor(theme.hairline, isDark: isDark)
        let hairlineStrongCG = resolveCGColor(theme.hairlineStrong, isDark: isDark)
        let mutedCG = resolveCGColor(theme.inkMuted, isDark: isDark)
        let surfaceCG = resolveCGColor(theme.surface, isDark: isDark)
        let surfaceRaisedCG = resolveCGColor(theme.surfaceRaised, isDark: isDark)

        ctx.setFillColor(theme.isNotch ? cgColorWithAlphaScale(surfaceRaisedCG, 0.50) : (isDark ? cgColorWithAlphaScale(surfaceCG, 0.38) : cgColorWithAlphaScale(surfaceRaisedCG, 0.45)))
        ctx.fill(pr)

        let grid = CGMutablePath()
        for q in 1...3 {
            let qx = pr.minX + pr.width * CGFloat(q) * 0.25
            cgAddSegment(grid, CGPoint(x: qx, y: pr.minY), CGPoint(x: qx, y: pr.maxY))
        }
        cgAddSegment(grid, CGPoint(x: pr.minX, y: pr.midY), CGPoint(x: pr.maxX, y: pr.midY))
        cgStrokePath(ctx, grid, color: cgColorWithAlphaScale(hairlineCG, isDark ? 0.88 : 0.72), lineWidth: 0.55, dash: [1.5, 2.2])

        if monthTotal > 0 && profile.maxBinHours > 0 {
            let uH = pr.height - 4
            let area = CGMutablePath(), crest = CGMutablePath()
            var stemRects: [CGRect] = [], dotRects: [CGRect] = []
            area.move(to: CGPoint(x: pr.minX, y: pr.maxY))
            for i in 0..<bc {
                let norm = CGFloat(min(1, max(0, bins[i] / maxV))), x0 = pr.minX + CGFloat(i) * bw, x1 = x0 + bw, y = pr.maxY - norm * uH
                area.addLine(to: CGPoint(x: x0, y: y))
                area.addLine(to: CGPoint(x: x1, y: y))
                if i == 0 { crest.move(to: CGPoint(x: x0, y: y)) } else { crest.addLine(to: CGPoint(x: x0, y: y)) }
                crest.addLine(to: CGPoint(x: x1, y: y))
                if norm > 0.01 { stemRects.append(CGRect(x: x0 + bw * 0.5 - 0.8, y: y, width: 1.6, height: pr.maxY - y)) }
            }
            area.addLine(to: CGPoint(x: pr.maxX, y: pr.maxY))
            area.closeSubpath()

            let topGrad = cgColorWithAlphaScale(colToneCG, isDark ? 0.24 : 0.16)
            let botGrad = cgColorWithAlphaScale(colToneCG, isDark ? 0.04 : 0.025)
            if let grad = CGGradient(colorsSpace: agySRGBColorSpace, colors: [topGrad, botGrad] as CFArray, locations: [0.0, 1.0]) {
                ctx.saveGState()
                ctx.addPath(area)
                ctx.clip()
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: pr.minY), end: CGPoint(x: 0, y: pr.maxY), options: [])
                ctx.restoreGState()
            }

            MonthElevationInstrumentChart.appendCGDiurnalStipple(into: &dotRects, bins: bins, binRange: 0..<bc, maxVal: maxV, plotRect: pr, usableH: uH)
            if !dotRects.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(colToneCG, isDark ? 0.52 : 0.44))
                ctx.fill(dotRects)
            }
            if !stemRects.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(colToneCG, isDark ? 0.64 : 0.56))
                ctx.fill(stemRects)
            }
            let crestCG = isDark ? cgColorWithAlphaScale(colToneCG, 0.90) : resolveCGColor(theme.inkPrimary.opacity(0.75), isDark: isDark)
            cgStrokePath(ctx, crest, color: crestCG, lineWidth: 0.9)
        } else {
            drawCGMonoText(in: ctx, text: noDataLabel, size: 8.5, weight: .regular, color: mutedCG, at: CGPoint(x: pr.midX, y: pr.midY), anchor: .center, tracking: 0.8)
        }

        ctx.setStrokeColor(cgColorWithAlphaScale(hairlineStrongCG, theme.isNotch ? 0.85 : (isDark ? 0.68 : 0.60)))
        ctx.setLineWidth(0.65)
        ctx.stroke(pr)

        var minRects: [CGRect] = [], medRects: [CGRect] = [], majRects: [CGRect] = []
        for h in 0...24 {
            let tx = pr.minX + (CGFloat(h) / 24.0) * pr.width
            if h % 6 == 0 {
                majRects.append(CGRect(x: tx - 0.45, y: pr.maxY, width: 0.9, height: 4.2))
                drawCGMonoText(
                    in: ctx,
                    text: String(format: "%02d", h),
                    size: 7,
                    weight: .regular,
                    color: mutedCG,
                    at: CGPoint(x: tx, y: pr.maxY + 5),
                    anchor: h == 0 ? .topLeading : (h == 24 ? .topTrailing : .top)
                )
            } else if h % 3 == 0 { medRects.append(CGRect(x: tx - 0.35, y: pr.maxY, width: 0.7, height: 2.8)) }
            else { minRects.append(CGRect(x: tx - 0.3, y: pr.maxY, width: 0.6, height: 1.7)) }
        }
        if !minRects.isEmpty { ctx.setFillColor(hairlineCG); ctx.fill(minRects) }
        if !medRects.isEmpty { ctx.setFillColor(cgColorWithAlphaScale(hairlineStrongCG, 0.70)); ctx.fill(medRects) }
        if !majRects.isEmpty { ctx.setFillColor(hairlineStrongCG); ctx.fill(majRects) }
        if theme.isMultiColorSpectrum {
            ctx.setFillColor(resolveCGColor(theme.accentTertiary, isDark: isDark))
            ctx.fill(CGRect(x: pr.midX - 0.55, y: pr.maxY, width: 1.1, height: 4.2))
        }
    }
}

/// SwiftUI resting upper header (SpecimenExporter / `telemetryStaticRender == true` fallback only).
private struct MonthElevationUpperHeaderStatic: View {
    let monthTotal: Int
    let avgSec: Int
    let peakSlot: MonthElevationSlot?

    @Environment(\.agyTheme) private var theme

    var body: some View {
        let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
        Group {
            if monthTotal > 0 {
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
    }
}

/// Lower diurnal header: static title row + direct `CALayer` readout slot (resting PEAK window / hovered day span / hovered bin).
private struct MonthElevationDiurnalHeader: View {
    let profile: MonthDiurnalProfile
    let channel: DirectHeaderBadgeChannel
    let restingBadge: CGRasterizedBadge?

    @Environment(\.agyTheme) private var theme

    var body: some View {
        let colTone = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
        HStack(spacing: 5) {
            Rectangle().fill(colTone).frame(width: 4, height: 4)
            monoText("24H DIURNAL PROFILE", 7.5, color: theme.inkSecondary, tracking: 0.8).fixedSize()
            DirectHeaderBadgeView(channel: channel, restingBadge: restingBadge, height: 11) {
                MonthElevationDiurnalHeaderStatic(profile: profile)
            }
        }
        .frame(height: 11)
    }
}

private struct MonthElevationDiurnalHeaderStatic: View {
    let profile: MonthDiurnalProfile
    @Environment(\.agyTheme) private var theme

    var body: some View {
        Group {
            if let s = profile.peakWindowStartBin, let e = profile.peakWindowEndBin, e > s {
                monoText("PEAK \(MonthElevationInstrumentChart.formatBinWindowClock(startBin: s, endBin: e, binCount: max(1, profile.bins.count)))", 7.5, weight: .semibold, color: theme.accent, tabular: true).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: 11)
    }
}

// MARK: - Month Elevation GPU Overlays (Pure AppKit NSView + CoreAnimation)

private struct MonthElevationUpperCAOverlay: NSViewRepresentable {
    let config: MonthElevationCAConfig
    let caCoordinator: MonthElevationCACoordinator

    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    func makeNSView(context: Context) -> MonthElevationUpperCAView { MonthElevationUpperCAView(frame: .zero) }

    func updateNSView(_ nsView: MonthElevationUpperCAView, context: Context) {
        let firstAttach = nsView.caCoordinator !== caCoordinator
        nsView.caCoordinator = caCoordinator
        nsView.hapticsEnabled = hapticsEnabled
        caCoordinator.upperView = nsView
        caCoordinator.sync(config)
        if firstAttach { nsView.resetForConfigChange() }
        nsView.setInteractionEnabled(isPanelVisible)
    }

    static func dismantleNSView(_ nsView: MonthElevationUpperCAView, coordinator: ()) {
        nsView.handleHoverExit()
        if nsView.caCoordinator?.upperView === nsView { nsView.caCoordinator?.upperView = nil }
    }
}

private final class MonthElevationUpperCAView: ChartTrackingOverlayNSView {
    weak var caCoordinator: MonthElevationCACoordinator?
    var hapticsEnabled = false

    private let bandLayer = makeNoActionLayer()
    private let columnLayer = makeNoActionLayer()
    private let zeroLayer = makeNoActionLayer()
    private let tickLayer = makeNoActionLayer()
    private var columnImages: [Int: CGPlacedImage] = [:]
    private var hoverIdx = -1

    var isHoveringDay: Bool { hoverIdx >= 0 }

    override func installLayers(into root: CALayer) {
        enableHitTesting = false
        bandLayer.borderWidth = 0.65
        for l in [bandLayer, columnLayer, zeroLayer, tickLayer] {
            l.isHidden = true
            root.addSublayer(l)
        }
    }

    func resetForConfigChange() {
        hoverIdx = -1
        columnImages.removeAll(keepingCapacity: true)
        caWithoutActions {
            hideAll()
            if let pal = caCoordinator?.palette {
                bandLayer.backgroundColor = pal.bandFill
                bandLayer.borderColor = pal.bandStroke
                zeroLayer.backgroundColor = pal.accent
                tickLayer.backgroundColor = pal.accent
            }
        }
    }

    override func handlePointerMove(event: NSEvent, localPoint p: CGPoint) {
        guard let co = caCoordinator, let cfg = co.config, cfg.monthTotal > 0, !cfg.slots.isEmpty else {
            handleHoverExit()
            return
        }
        let pr = MonthElevationInstrumentChart.plotRect(for: bounds.size)
        guard p.x >= pr.minX, p.x <= pr.maxX, p.y >= pr.minY - 6, p.y <= pr.maxY + 14 else {
            handleHoverExit()
            return
        }
        let n = cfg.slots.count
        let idx = min(n - 1, max(0, Int(floor((p.x - pr.minX) / (pr.width / CGFloat(n))))))
        // Hot path: same-day sub-pixel moves return immediately.
        if idx == hoverIdx { return }
        hoverIdx = idx
        caWithoutActions { applyHighlight(cfg) }
        let slot = cfg.slots[idx]
        if slot.seconds > 0 {
            CraftEngine.shared.perform(idx == cfg.peakIdx ? .chronometerPin : .chronometerCrown, enabled: hapticsEnabled)
        }
        co.upperDayHover(idx)
    }

    override func handleHoverExit() {
        super.handleHoverExit()
        guard hoverIdx >= 0 else { return }
        hoverIdx = -1
        caWithoutActions { hideAll() }
        caCoordinator?.upperDayHover(nil)
    }

    override func handleBoundsOrScaleChanged() {
        columnImages.removeAll(keepingCapacity: true)
        guard hoverIdx >= 0, let cfg = caCoordinator?.config else { return }
        caWithoutActions { applyHighlight(cfg) }
    }

    private func hideAll() {
        bandLayer.isHidden = true
        columnLayer.isHidden = true
        zeroLayer.isHidden = true
        tickLayer.isHidden = true
    }

    private func applyHighlight(_ cfg: MonthElevationCAConfig) {
        guard cfg.slots.indices.contains(hoverIdx) else {
            hideAll()
            return
        }
        let idx = hoverIdx, slot = cfg.slots[idx]
        let pr = MonthElevationInstrumentChart.plotRect(for: bounds.size), slotW = pr.width / CGFloat(max(1, cfg.slots.count))
        let bx = pr.minX + CGFloat(idx) * slotW, cx = bx + slotW * 0.5
        bandLayer.frame = CGRect(x: bx, y: pr.minY, width: slotW, height: pr.height)
        bandLayer.isHidden = false
        if slot.seconds > 0 {
            zeroLayer.isHidden = true
            if let img = columnImage(idx, slot: slot, cfg: cfg, pr: pr, slotW: slotW) {
                columnLayer.contents = img.image
                columnLayer.frame = img.frame
                columnLayer.isHidden = false
            } else {
                columnLayer.isHidden = true
            }
        } else {
            columnLayer.isHidden = true
            zeroLayer.frame = CGRect(x: cx - 2, y: pr.maxY - 2.2, width: 4, height: 2.2)
            zeroLayer.isHidden = false
        }
        tickLayer.frame = CGRect(x: cx - 0.55, y: pr.maxY, width: 1.1, height: 4.6)
        tickLayer.isHidden = false
    }

    /// Lazily pre-rasterized hatched column highlight (<= 31 entries, invalidated on size/scale/config change).
    private func columnImage(_ idx: Int, slot: MonthElevationSlot, cfg: MonthElevationCAConfig, pr: CGRect, slotW: CGFloat) -> CGPlacedImage? {
        if let hit = columnImages[idx] { return hit }
        guard let pal = caCoordinator?.palette else { return nil }
        let r = MonthElevationInstrumentChart.columnRect(index: idx, hours: slot.hours, ceiling: cfg.scale.ceiling, plotRect: pr, slotW: slotW)
        let built = renderCGPlacedImage(rect: r.insetBy(dx: -1.5, dy: -1.5), scale: max(2.0, currentBackingScale)) { ctx in
            var col = CGHatchedColumnBatch()
            col.append(r, capOutset: 0.5, capH: 1.9)
            col.draw(in: ctx, hatchStep: 2.9, washCol: pal.colWash, hatchCol: pal.colHatch, hatchW: 0.75, wallCol: pal.accent, wallW: 0.95, capCol: pal.accent)
        }
        if let built { columnImages[idx] = built }
        return built
    }
}

private struct MonthDiurnalLowerCAOverlay: NSViewRepresentable {
    let config: MonthElevationCAConfig
    let caCoordinator: MonthElevationCACoordinator

    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    func makeNSView(context: Context) -> MonthDiurnalLowerCAView { MonthDiurnalLowerCAView(frame: .zero) }

    func updateNSView(_ nsView: MonthDiurnalLowerCAView, context: Context) {
        let firstAttach = nsView.caCoordinator !== caCoordinator
        nsView.caCoordinator = caCoordinator
        nsView.hapticsEnabled = hapticsEnabled
        caCoordinator.lowerView = nsView
        caCoordinator.sync(config)
        if firstAttach { nsView.resetForConfigChange() }
        nsView.setInteractionEnabled(isPanelVisible)
    }

    static func dismantleNSView(_ nsView: MonthDiurnalLowerCAView, coordinator: ()) {
        nsView.handleHoverExit()
        nsView.showDayOverlay(nil)
        if nsView.caCoordinator?.lowerView === nsView { nsView.caCoordinator?.lowerView = nil }
    }
}

private final class MonthDiurnalLowerCAView: ChartTrackingOverlayNSView {
    weak var caCoordinator: MonthElevationCACoordinator?
    var hapticsEnabled = false

    private let restingLayer = makeNoActionLayer()
    private let dayLayer = makeNoActionLayer()
    private let binBandLayer = makeNoActionLayer()
    private let binCapLayer = makeNoActionLayer()
    private let binBarLayer = makeNoActionLayer()
    private let binCrestLayer = makeNoActionLayer()
    private let binVLineLayer = makeNoActionLayer()
    private let binDotLayer = makeNoActionLayer()
    private let binTickLayer = makeNoActionLayer()
    private var binLayers: [CALayer] { [binBandLayer, binCapLayer, binBarLayer, binCrestLayer, binVLineLayer, binDotLayer, binTickLayer] }

    private var restingImage: CGPlacedImage?
    private var restingBuiltForSize: CGSize?
    private var restingBuiltForScale: CGFloat = 0
    private var dayImages: [Int: CGPlacedImage?] = [:]
    private var hoverBin = -1
    private var dayIdx = -1

    var isHoveringBin: Bool { hoverBin >= 0 }

    override func installLayers(into root: CALayer) {
        enableHitTesting = false
        for l in [restingLayer, dayLayer] + binLayers {
            l.isHidden = true
            root.addSublayer(l)
        }
    }

    func resetForConfigChange() {
        hoverBin = -1
        dayIdx = -1
        dayImages.removeAll(keepingCapacity: true)
        restingBuiltForSize = nil
        restingBuiltForScale = 0
        caWithoutActions {
            if let pal = caCoordinator?.palette {
                binBandLayer.backgroundColor = pal.binBand
                binCapLayer.backgroundColor = pal.accent
                binBarLayer.backgroundColor = pal.binBar
                binCrestLayer.backgroundColor = pal.accent
                binVLineLayer.backgroundColor = pal.binVLine
                binDotLayer.backgroundColor = pal.accent
                binTickLayer.backgroundColor = pal.accent
            }
            rebuildRestingIfNeeded()
            applyVisibility()
        }
    }

    /// Driven by the upper elevation view through the coordinator (`nil` == no day focus).
    func showDayOverlay(_ idx: Int?) {
        let next = idx ?? -1
        guard next != dayIdx else { return }
        dayIdx = next
        caWithoutActions {
            if next >= 0, let img = dayImage(next) {
                dayLayer.contents = img.image
                dayLayer.frame = img.frame
            } else {
                dayLayer.contents = nil
            }
            applyVisibility()
        }
    }

    override func handlePointerMove(event: NSEvent, localPoint p: CGPoint) {
        guard let co = caCoordinator, let cfg = co.config, !cfg.profile.bins.isEmpty else {
            handleHoverExit()
            return
        }
        let pr = MonthElevationInstrumentChart.diurnalPlotRect(for: bounds.size)
        guard p.x >= pr.minX, p.x <= pr.maxX, p.y >= pr.minY - 2, p.y <= pr.maxY + 14 else {
            handleHoverExit()
            return
        }
        let bc = cfg.profile.bins.count
        let idx = min(bc - 1, max(0, Int(floor((p.x - pr.minX) / (pr.width / CGFloat(bc))))))
        // Hot path: same-bin sub-pixel moves return immediately.
        if idx == hoverBin { return }
        hoverBin = idx
        caWithoutActions {
            applyBin(cfg)
            applyVisibility()
        }
        if cfg.profile.bins[idx] > 0 { CraftEngine.shared.perform(.chronometerUnpin, enabled: hapticsEnabled) }
        co.lowerBinHover(idx)
    }

    override func handleHoverExit() {
        super.handleHoverExit()
        guard hoverBin >= 0 else { return }
        hoverBin = -1
        caWithoutActions { applyVisibility() }
        caCoordinator?.lowerBinHover(nil)
    }

    override func handleBoundsOrScaleChanged() {
        dayImages.removeAll(keepingCapacity: true)
        caWithoutActions {
            rebuildRestingIfNeeded()
            if dayIdx >= 0, let img = dayImage(dayIdx) {
                dayLayer.contents = img.image
                dayLayer.frame = img.frame
            } else {
                dayLayer.contents = nil
            }
            if hoverBin >= 0, let cfg = caCoordinator?.config { applyBin(cfg) }
            applyVisibility()
        }
    }

    private func applyVisibility() {
        let binOn = hoverBin >= 0
        let dayOn = !binOn && dayIdx >= 0
        if !binOn { for l in binLayers { l.isHidden = true } }
        dayLayer.isHidden = !(dayOn && dayLayer.contents != nil)
        restingLayer.isHidden = binOn || dayOn || restingImage == nil
    }

    private func rebuildRestingIfNeeded() {
        let size = bounds.size
        let scale = max(2.0, currentBackingScale)
        guard restingBuiltForSize != size || abs(restingBuiltForScale - scale) > 0.01 else { return }
        restingBuiltForSize = size
        restingBuiltForScale = scale
        restingImage = nil
        if size.width >= 2, size.height >= 2, let cfg = caCoordinator?.config, let pal = caCoordinator?.palette,
           let rect = MonthElevationInstrumentChart.diurnalPeakWindowBounds(size: size, profile: cfg.profile) {
            let profile = cfg.profile
            restingImage = renderCGPlacedImage(rect: rect, scale: scale) { ctx in
                MonthElevationInstrumentChart.drawCGDiurnalPeakWindow(in: ctx, size: size, profile: profile, accent: pal.accent, isDark: pal.isDark)
            }
        }
        restingLayer.contents = restingImage?.image
        if let img = restingImage { restingLayer.frame = img.frame }
    }

    private func applyBin(_ cfg: MonthElevationCAConfig) {
        let bins = cfg.profile.bins, bc = bins.count, maxV = cfg.profile.maxBinHours
        guard bins.indices.contains(hoverBin), maxV > 0 else {
            for l in binLayers { l.isHidden = true }
            return
        }
        let pr = MonthElevationInstrumentChart.diurnalPlotRect(for: bounds.size)
        let bw = pr.width / CGFloat(bc), uH = pr.height - 4
        let x0 = pr.minX + CGFloat(hoverBin) * bw, cx = x0 + bw * 0.5
        let norm = CGFloat(min(1, max(0, bins[hoverBin] / maxV))), cy = pr.maxY - norm * uH
        binBandLayer.frame = CGRect(x: x0, y: pr.minY, width: bw, height: pr.height)
        binCapLayer.frame = CGRect(x: x0, y: pr.minY, width: bw, height: 1.5)
        let hasBar = norm > 0.005
        if hasBar {
            binBarLayer.frame = CGRect(x: x0 + 0.5, y: cy, width: max(1.6, bw - 1), height: pr.maxY - cy)
            binCrestLayer.frame = CGRect(x: x0, y: cy - 0.5, width: bw, height: 1.6)
        }
        binVLineLayer.frame = CGRect(x: cx - 0.4, y: pr.minY, width: 0.8, height: pr.height)
        binDotLayer.frame = CGRect(x: cx - 1.5, y: cy - 1.5, width: 3, height: 3)
        binTickLayer.frame = CGRect(x: cx - 0.55, y: pr.maxY, width: 1.1, height: 4.4)
        for l in [binBandLayer, binCapLayer, binVLineLayer, binDotLayer, binTickLayer] { l.isHidden = false }
        binBarLayer.isHidden = !hasBar
        binCrestLayer.isHidden = !hasBar
    }

    /// Lazily pre-rasterized per-day diurnal overlay (<= 31 entries, cropped to the active-bin span; `nil` == empty day).
    private func dayImage(_ idx: Int) -> CGPlacedImage? {
        if let hit = dayImages[idx] { return hit }
        guard let co = caCoordinator, let cfg = co.config, let pal = co.palette else { return nil }
        let dayBins = co.dayBins(idx), bc = cfg.profile.bins.count, n = min(bc, dayBins.count)
        var lo = -1, hi = -1
        for i in 0..<n where dayBins[i] > 0.0005 {
            if lo < 0 { lo = i }
            hi = i
        }
        guard lo >= 0, bounds.width >= 2, bounds.height >= 2 else {
            dayImages[idx] = .some(nil)
            return nil
        }
        let pr = MonthElevationInstrumentChart.diurnalPlotRect(for: bounds.size), bw = pr.width / CGFloat(bc), uH = pr.height - 4
        let rect = CGRect(x: pr.minX + CGFloat(lo) * bw - 1, y: pr.minY - 1, width: CGFloat(hi - lo + 1) * bw + 2, height: pr.height + 2)
        let accent = pal.accent, isDark = pal.isDark
        let built = renderCGPlacedImage(rect: rect, scale: max(2.0, currentBackingScale)) { ctx in
            let cap = 24.0 / Double(max(1, dayBins.count))
            var caps: [CGRect] = [], stems: [CGRect] = []
            let crest = CGMutablePath()
            for i in lo...hi where dayBins[i] > 0.0005 {
                let inten = min(1, max(0, dayBins[i] / cap)), x0 = pr.minX + CGFloat(i) * bw, cx = x0 + bw * 0.5
                ctx.setFillColor(cgColorWithAlphaScale(accent, CGFloat((isDark ? 0.16 : 0.10) * (0.45 + 0.55 * inten))))
                ctx.fill(CGRect(x: x0, y: pr.minY, width: bw, height: pr.height))
                caps.append(CGRect(x: x0, y: pr.minY, width: bw, height: 1.5))
                let sh = max(3.5, CGFloat(inten) * uH), sw = max(1.8, min(2.6, bw * 0.34)), ty = pr.maxY - sh
                stems.append(CGRect(x: cx - sw * 0.5, y: ty, width: sw, height: sh))
                cgAddSegment(crest, CGPoint(x: x0, y: ty), CGPoint(x: x0 + bw, y: ty))
            }
            if !caps.isEmpty {
                ctx.setFillColor(accent)
                ctx.fill(caps)
            }
            if !stems.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(accent, isDark ? 0.92 : 0.86))
                ctx.fill(stems)
            }
            cgStrokePath(ctx, crest, color: accent, lineWidth: 1.35)
        }
        dayImages[idx] = .some(built)
        return built
    }
}
