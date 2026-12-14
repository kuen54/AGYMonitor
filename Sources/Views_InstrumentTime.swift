import SwiftUI
import AppKit
import CoreText
import QuartzCore

// Time Tab Instrument Visualizations:
// 1. PolarChronometerWeekChart (1A) — 24h concentric Mon–Sun polar chronometer + 00:00 Meridian Gate + click-to-pin ledger
// 2. TopographicYearContourChart (3A) — 12-band Marching Squares isobar field + NOW cutoff + 12-month elevation strip
// 3. MonthElevationInstrumentChart (M3) — 30-day elevation sequence + 48-bin 24h diurnal profile

// MARK: - Memoization Caches

private struct DigestCacheKey: Hashable { let ints: [Int], strings: [String] }

private struct ContourPolyline {
    let points: [Point2D]
    let isClosed: Bool
}

private struct ContourLevelPolylines {
    let level: Int
    let polylines: [ContourPolyline]
}

private struct YearContourStippleRow {
    let iy: Int
    let outerSpans: [Double]
    let sumSpans: [Double]
    let coreSpans: [Double]
}

private struct YearContourRenderData {
    let field: ContourFieldResult
    let levelPolylines: [ContourLevelPolylines]
    let stippleRows: [YearContourStippleRow]
    let stippleInnerH: CGFloat
}

enum YearContourFieldCache {
    private static let lru = ThreadSafeLRU<DigestCacheKey, ContourFieldResult>(maxEntries: 8)
    private static let renderLRU = ThreadSafeLRU<DigestCacheKey, YearContourRenderData>(maxEntries: 8)
    private static let defaultStippleInnerH: CGFloat = 140.0

    static func dataDigest(days: [String: Int]) -> Int {
        var acc: UInt64 = 14695981039346656037
        for k in days.keys.sorted() {
            fnvMix(&acc, k)
            fnvMix(&acc, days[k] ?? 0)
        }
        return Int(truncatingIfNeeded: acc)
    }
    static func field(days: [String: Int], year: Int, totalSeconds: Int, cutoffDayKey: String?) -> ContourFieldResult {
        field(days: days, year: year, totalSeconds: totalSeconds, cutoffDayKey: cutoffDayKey, digest: dataDigest(days: days))
    }
    static func field(days: [String: Int], year: Int, totalSeconds: Int, cutoffDayKey: String?, digest: Int) -> ContourFieldResult {
        lru.getOrBuild(DigestCacheKey(ints: [year, days.count, totalSeconds, days.values.max() ?? 0, digest], strings: [cutoffDayKey ?? ""])) {
            InstrumentMath.buildYearContourField(days: days, year: year, levelCount: 12, cutoffDayKey: cutoffDayKey)
        }
    }
    fileprivate static func renderData(days: [String: Int], year: Int, totalSeconds: Int, cutoffDayKey: String?, digest: Int) -> YearContourRenderData {
        let key = DigestCacheKey(ints: [year, days.count, totalSeconds, days.values.max() ?? 0, digest], strings: [cutoffDayKey ?? ""])
        return renderLRU.getOrBuild(key) {
            let builtField = field(days: days, year: year, totalSeconds: totalSeconds, cutoffDayKey: cutoffDayKey, digest: digest)
            let polylines = builtField.levels.map { lvl in
                ContourLevelPolylines(level: lvl.level, polylines: chainAndSimplify(segments: lvl.segments))
            }
            let stippleRows = buildStippleRows(levels: builtField.levels, innerH: defaultStippleInnerH)
            return YearContourRenderData(field: builtField, levelPolylines: polylines, stippleRows: stippleRows, stippleInnerH: defaultStippleInnerH)
        }
    }

    private struct PtKey: Hashable {
        let x: Int64, y: Int64
        @inline(__always)
        init(_ p: Point2D) {
            self.x = Int64((p.x * 1_000_000.0).rounded())
            self.y = Int64((p.y * 1_000_000.0).rounded())
        }
    }

    @inline(__always)
    private static func distSqPt(_ a: Point2D, _ b: Point2D) -> Double {
        let dx = (b.x - a.x) * 376.0, dy = (b.y - a.y) * 140.0
        return dx * dx + dy * dy
    }

    @inline(__always)
    private static func pointToSegDistSqPt(_ p: Point2D, _ a: Point2D, _ b: Point2D) -> Double {
        let ax = a.x * 376.0, ay = a.y * 140.0
        let bx = b.x * 376.0, by = b.y * 140.0
        let px = p.x * 376.0, py = p.y * 140.0
        let dx = bx - ax, dy = by - ay
        let lenSq = dx * dx + dy * dy
        if lenSq <= 1e-12 {
            let ex = px - ax, ey = py - ay
            return ex * ex + ey * ey
        }
        let t = min(1.0, max(0.0, ((px - ax) * dx + (py - ay) * dy) / lenSq))
        let ex = px - (ax + t * dx), ey = py - (ay + t * dy)
        return ex * ex + ey * ey
    }

    private static func rdpOpen(_ pts: [Point2D], epsSq: Double) -> [Point2D] {
        let n = pts.count
        guard n > 2 else { return pts }
        var keep = [Bool](repeating: false, count: n)
        keep[0] = true
        keep[n - 1] = true
        var stack: [(Int, Int)] = [(0, n - 1)]
        stack.reserveCapacity(32)
        while let (lo, hi) = stack.popLast() {
            guard hi - lo > 1 else { continue }
            var maxDist = -1.0
            var maxIdx = lo
            let a = pts[lo], b = pts[hi]
            for i in (lo + 1)..<hi {
                let d = pointToSegDistSqPt(pts[i], a, b)
                if d > maxDist {
                    maxDist = d
                    maxIdx = i
                }
            }
            if maxDist > epsSq {
                keep[maxIdx] = true
                stack.append((lo, maxIdx))
                stack.append((maxIdx, hi))
            }
        }
        var out: [Point2D] = []
        out.reserveCapacity(n / 4 + 2)
        for i in 0..<n where keep[i] { out.append(pts[i]) }
        return out
    }

    private static func simplifyPolyline(_ pts: [Point2D], isClosed: Bool) -> ContourPolyline {
        let epsSq = 0.25 * 0.25 // <= 0.25pt (<= 0.5px @2x) visual tolerance
        guard pts.count > 2 else { return ContourPolyline(points: pts, isClosed: false) }
        if !isClosed {
            return ContourPolyline(points: rdpOpen(pts, epsSq: epsSq), isClosed: false)
        }
        let openLoop = pts.count >= 2 && PtKey(pts[0]) == PtKey(pts[pts.count - 1]) ? Array(pts.dropLast()) : pts
        guard openLoop.count >= 4 else { return ContourPolyline(points: openLoop, isClosed: openLoop.count >= 3) }
        var farIdx = 1, farDist = -1.0
        for i in 1..<openLoop.count {
            let d = distSqPt(openLoop[0], openLoop[i])
            if d > farDist {
                farDist = d
                farIdx = i
            }
        }
        let halfA = rdpOpen(Array(openLoop[0...farIdx]), epsSq: epsSq)
        var secondSlice = Array(openLoop[farIdx..<openLoop.count])
        secondSlice.append(openLoop[0])
        let halfB = rdpOpen(secondSlice, epsSq: epsSq)
        var combined = halfA
        if halfB.count > 2 {
            combined.append(contentsOf: halfB[1..<(halfB.count - 1)])
        }
        if combined.count < 3 {
            return ContourPolyline(points: openLoop, isClosed: true)
        }
        return ContourPolyline(points: combined, isClosed: true)
    }

    private static func chainAndSimplify(segments: [Segment2D]) -> [ContourPolyline] {
        let count = segments.count
        guard count > 0 else { return [] }
        var keyA: [PtKey] = []
        var keyB: [PtKey] = []
        keyA.reserveCapacity(count)
        keyB.reserveCapacity(count)
        var adj: [PtKey: [Int]] = [:]
        adj.reserveCapacity(count)
        for i in 0..<count {
            let ka = PtKey(segments[i].a), kb = PtKey(segments[i].b)
            keyA.append(ka)
            keyB.append(kb)
            adj[ka, default: []].append(i)
            adj[kb, default: []].append(i)
        }

        var visited = [Bool](repeating: false, count: count)
        var result: [ContourPolyline] = []
        result.reserveCapacity(max(8, count / 16))

        func trace(from startSeg: Int, startAtA: Bool) {
            visited[startSeg] = true
            let s0 = segments[startSeg]
            let startKey = startAtA ? keyA[startSeg] : keyB[startSeg]
            var curKey = startAtA ? keyB[startSeg] : keyA[startSeg]
            var pts: [Point2D] = [startAtA ? s0.a : s0.b, startAtA ? s0.b : s0.a]
            pts.reserveCapacity(32)
            while true {
                guard let incident = adj[curKey] else { break }
                var nextSeg = -1
                for idx in incident where !visited[idx] {
                    nextSeg = idx
                    break
                }
                if nextSeg < 0 { break }
                visited[nextSeg] = true
                if keyA[nextSeg] == curKey {
                    curKey = keyB[nextSeg]
                    pts.append(segments[nextSeg].b)
                } else {
                    curKey = keyA[nextSeg]
                    pts.append(segments[nextSeg].a)
                }
                if curKey == startKey { break }
            }
            let closed = (curKey == startKey) && pts.count >= 4
            result.append(simplifyPolyline(pts, isClosed: closed))
        }

        // First trace open chains starting from degree-1 (or odd-degree) boundary vertices
        for (k, incident) in adj where (incident.count & 1) == 1 {
            for segIdx in incident where !visited[segIdx] {
                trace(from: segIdx, startAtA: keyA[segIdx] == k)
            }
        }
        // Then trace all remaining closed contour loops
        for i in 0..<count where !visited[i] {
            trace(from: i, startAtA: true)
        }
        return result
    }

    private static func scanlineNorm(_ segs: [Segment2D], ny: Double, out: inout [Double]) {
        out.removeAll(keepingCapacity: true)
        for s in segs where (s.a.y <= ny && s.b.y > ny) || (s.b.y <= ny && s.a.y > ny) {
            out.append(s.a.x + ((ny - s.a.y) / (s.b.y - s.a.y)) * (s.b.x - s.a.x))
        }
        if out.count > 1 { out.sort() }
    }

    private static func buildStippleRows(levels: [ContourLevel], innerH: CGFloat) -> [YearContourStippleRow] {
        guard !levels.isEmpty, innerH > 1 else { return [] }
        let n = levels.count
        let midS = levels[min(n - 1, (n * 4) / 12)].segments
        let sumIdx = min(n - 1, max((n * 4) / 12, (n * 7) / 12)), sumS = levels[sumIdx].segments
        let coreIdx = min(n - 1, max(sumIdx, (n * 9) / 12)), coreS = coreIdx > sumIdx ? levels[coreIdx].segments : []
        let outerS = !midS.isEmpty ? midS : sumS
        guard !outerS.isEmpty else { return [] }

        let maxRow = max(0, Int(innerH / 2.45))
        var rows: [YearContourStippleRow] = []
        rows.reserveCapacity(maxRow + 1)
        var oXs: [Double] = [], sXs: [Double] = [], cXs: [Double] = []
        for iy in 0...maxRow {
            let ny = Double(CGFloat(iy) * 2.45 / innerH)
            guard ny > 0 && ny < 1 else { continue }
            scanlineNorm(outerS, ny: ny, out: &oXs)
            guard oXs.count >= 2 else { continue }
            scanlineNorm(sumS, ny: ny, out: &sXs)
            scanlineNorm(coreS, ny: ny, out: &cXs)
            rows.append(YearContourStippleRow(iy: iy, outerSpans: oXs, sumSpans: sXs, coreSpans: cXs))
        }
        return rows
    }
}

private enum PolarWeekArcsCache {
    private static let lru = ThreadSafeLRU<DigestCacheKey, [PolarArc]>(maxEntries: 8)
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
        let arcs = lru.getOrBuild(DigestCacheKey(ints: [total, count, digest], strings: [monthPrefix] + dayKeys)) {
            InstrumentMath.buildPolarWeekArcs(dayKeys: dayKeys, days: days, monthPrefix: monthPrefix, minAngularSeconds: 420)
        }
        return (arcs, digest)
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

// MARK: - Shared Polar Bezel, Year Contour & CGContext Primitives (Also Used by Views_Specimen)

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

@inline(__always)
private func cgAddSegment(_ path: CGMutablePath, _ a: CGPoint, _ b: CGPoint) {
    path.move(to: a)
    path.addLine(to: b)
}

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

private func cgAddDiagonalHatch(_ path: CGMutablePath, in rect: CGRect, step: CGFloat = 5.2) {
    guard rect.width > 0.5, rect.height > 0.5 else { return }
    var hx = rect.minX - rect.height
    while hx < rect.maxX {
        let x0 = max(rect.minX, hx), x1 = min(rect.maxX, hx + rect.height)
        if x1 > x0 {
            cgAddSegment(path, CGPoint(x: x0, y: rect.maxY - max(0, rect.minX - hx)), CGPoint(x: x1, y: rect.minY + max(0, (hx + rect.height) - rect.maxX)))
        }
        hx += step
    }
}

private func cgAddDiamond(_ path: CGMutablePath, at p: CGPoint, radius r: CGFloat) {
    path.move(to: CGPoint(x: p.x, y: p.y - r))
    path.addLine(to: CGPoint(x: p.x + r, y: p.y))
    path.addLine(to: CGPoint(x: p.x, y: p.y + r))
    path.addLine(to: CGPoint(x: p.x - r, y: p.y))
    path.closeSubpath()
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

@inline(__always)
private func cgAlpha(_ base: CGColor, _ factor: CGFloat) -> CGColor {
    base.copy(alpha: base.alpha * factor) ?? base
}

private enum CGMonoTextCache {
    private struct FontKey: Hashable {
        let sizeTenths: Int
        let weightRaw: Int
    }
    private static let lock = NSLock()
    private static var fonts: [FontKey: NSFont] = [:]

    static func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = FontKey(sizeTenths: Int((size * 10.0).rounded()), weightRaw: Int((weight.rawValue * 1000.0).rounded()))
        lock.lock()
        if let hit = fonts[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let f = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
        lock.lock()
        fonts[key] = f
        lock.unlock()
        return f
    }

    static func draw(
        in ctx: CGContext,
        text: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: CGColor,
        at point: CGPoint,
        anchor: UnitPoint = .center,
        tracking: CGFloat = 0
    ) {
        guard !text.isEmpty, size > 0 else { return }
        let f = font(size: size, weight: weight)
        let attrs: [NSAttributedString.Key: Any] = tracking == 0
            ? [
                NSAttributedString.Key(kCTFontAttributeName as String): f,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            : [
                NSAttributedString.Key(kCTFontAttributeName as String): f,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTKernAttributeName as String): tracking,
            ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let lineH = ascent + descent
        let drawX = point.x - width * anchor.x
        let baselineY = point.y - lineH * anchor.y + ascent
        ctx.saveGState()
        ctx.translateBy(x: drawX, y: baselineY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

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

private func cgStrokePath(_ ctx: CGContext, _ path: CGPath, color: CGColor, lineWidth: CGFloat, lineCap: CGLineCap = .butt, lineJoin: CGLineJoin = .miter, dash: [CGFloat] = []) {
    guard !path.isEmpty else { return }
    ctx.saveGState()
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    ctx.setLineCap(lineCap)
    ctx.setLineJoin(lineJoin)
    if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash) }
    ctx.addPath(path)
    ctx.strokePath()
    ctx.restoreGState()
}

private func cgStrokeLine(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, color: CGColor, lineWidth: CGFloat = 1, dash: [CGFloat] = []) {
    ctx.saveGState()
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash) }
    ctx.move(to: a)
    ctx.addLine(to: b)
    ctx.strokePath()
    ctx.restoreGState()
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

private func drawCGPolarBezel(in ctx: CGContext, center: CGPoint, bezelR: CGFloat, compassR: CGFloat, hubR: CGFloat, theme: AGYTheme) {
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
        CGMonoTextCache.draw(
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

private func rasterizeContourLevelSDF(
    buf: UnsafeMutablePointer<UInt8>,
    bytesPerRow: Int,
    wPx: Int,
    hPx: Int,
    cutoffPx: Int,
    cov: UnsafeMutablePointer<UInt8>,
    dirty: inout [UInt32],
    polylines: [ContourPolyline],
    sizeW: Float,
    padY: Float,
    innerH: Float,
    scaleX: Float,
    scaleY: Float,
    lineWidthPt: CGFloat,
    color: CGColor
) {
    guard wPx > 0, hPx > 0, cutoffPx > 0 else { return }
    let comps = color.components ?? [0, 0, 0, 1]
    let srcR: Float, srcG: Float, srcB: Float, srcA: Float
    if comps.count >= 4 {
        srcR = Float(comps[0]); srcG = Float(comps[1]); srcB = Float(comps[2]); srcA = Float(comps[3])
    } else if comps.count == 2 {
        srcR = Float(comps[0]); srcG = Float(comps[0]); srcB = Float(comps[0]); srcA = Float(comps[1])
    } else { return }
    guard srcA > 0.001 else { return }

    let halfW = Float(lineWidthPt) * scaleX * 0.5
    let r = halfW + 0.5
    let rSq = r * r
    let innerR = max(0.0, halfW - 0.5)
    let innerRSq = innerR * innerR
    let maxXLim = min(wPx - 1, cutoffPx - 1)
    let maxYLim = hPx - 1
    guard maxXLim >= 0, maxYLim >= 0 else { return }

    dirty.removeAll(keepingCapacity: true)

    @inline(__always)
    func rasterizeSeg(_ ax: Float, _ ay: Float, _ bx: Float, _ by: Float) {
        let dx = bx - ax, dy = by - ay
        let lenSq = dx * dx + dy * dy
        let invLenSq: Float = lenSq > 1e-6 ? (1.0 / lenSq) : 0.0

        let y0 = max(0, Int(floorf(min(ay, by) - r)))
        let y1 = min(maxYLim, Int(ceilf(max(ay, by) + r)))
        guard y0 <= y1 else { return }

        let nearHoriz = fabsf(dy) < 0.001
        let invDy: Float = nearHoriz ? 0.0 : (1.0 / dy)
        let hMinX = min(ax, bx), hMaxX = max(ax, bx)

        for py in y0...y1 {
            let yc = Float(py) + 0.5
            let xSpanLo: Float
            let xSpanHi: Float
            if nearHoriz {
                xSpanLo = hMinX - r
                xSpanHi = hMaxX + r
            } else {
                let t0 = min(1.0, max(0.0, (yc - r - ay) * invDy))
                let t1 = min(1.0, max(0.0, (yc + r - ay) * invDy))
                let xa = ax + t0 * dx, xb = ax + t1 * dx
                xSpanLo = min(xa, xb) - r
                xSpanHi = max(xa, xb) + r
            }
            let x0 = max(0, Int(floorf(xSpanLo)))
            let x1 = min(maxXLim, Int(ceilf(xSpanHi)))
            guard x0 <= x1 else { continue }

            let rowOff = py &* wPx
            let pyAy = yc - ay
            let pyPack = UInt32(py) << 16
            var pxAx = (Float(x0) + 0.5) - ax
            for px in x0...x1 {
                let t = min(1.0, max(0.0, (pxAx * dx + pyAy * dy) * invLenSq))
                let ex = pxAx - t * dx
                let ey = pyAy - t * dy
                let dSq = ex * ex + ey * ey
                if dSq < rSq {
                    let cByte: UInt8 = (dSq <= innerRSq) ? 255 : UInt8(min(255.0, max(0.0, (r - sqrtf(dSq)) * 255.0 + 0.5)))
                    let idx = rowOff &+ px
                    let old = cov[idx]
                    if cByte > old {
                        if old == 0 { dirty.append(pyPack | UInt32(px)) }
                        cov[idx] = cByte
                    }
                }
                pxAx += 1.0
            }
        }
    }

    let sx = sizeW * scaleX
    let sy = innerH * scaleY
    let oy = padY * scaleY
    for poly in polylines where poly.points.count >= 2 {
        let pts = poly.points
        let n = pts.count
        var prevX = Float(pts[0].x) * sx
        var prevY = oy + Float(pts[0].y) * sy
        let firstX = prevX, firstY = prevY
        for i in 1..<n {
            let nx = Float(pts[i].x) * sx
            let ny = oy + Float(pts[i].y) * sy
            rasterizeSeg(prevX, prevY, nx, ny)
            prevX = nx
            prevY = ny
        }
        if poly.isClosed {
            rasterizeSeg(prevX, prevY, firstX, firstY)
        }
    }

    guard !dirty.isEmpty else { return }
    let inv255: Float = 1.0 / 255.0
    let r255 = srcR * 255.0, g255 = srcG * 255.0, b255 = srcB * 255.0
    for packed in dirty {
        let py = Int(packed >> 16)
        let px = Int(packed & 0xFFFF)
        let idx = py &* wPx &+ px
        let cByte = cov[idx]
        cov[idx] = 0
        guard cByte > 0 else { continue }
        let a = srcA * (Float(cByte) * inv255)
        let invA = 1.0 - a
        let pOff = py &* bytesPerRow &+ (px &* 4)
        buf[pOff]      = UInt8(min(255.0, r255 * a + Float(buf[pOff])      * invA + 0.5))
        buf[pOff &+ 1] = UInt8(min(255.0, g255 * a + Float(buf[pOff &+ 1]) * invA + 0.5))
        buf[pOff &+ 2] = UInt8(min(255.0, b255 * a + Float(buf[pOff &+ 2]) * invA + 0.5))
        buf[pOff &+ 3] = UInt8(min(255.0, 255.0 * a + Float(buf[pOff &+ 3]) * invA + 0.5))
    }
}

private func drawCGYearContourPolylines(
    in ctx: CGContext,
    levels: [ContourLevelPolylines],
    size: CGSize,
    padY: CGFloat,
    innerH: CGFloat,
    cutoffX: CGFloat,
    accentCG: CGColor,
    accentSecCG: CGColor,
    theme: AGYTheme
) {
    let total = levels.count, isDark = theme.isDark
    let accentTertCG = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentTertiary, isDark: isDark) : accentCG
    let accentQuatCG = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentQuaternary, isDark: isDark) : accentSecCG

    @inline(__always)
    func levelStyle(_ level: Int) -> (glow: (CGColor, CGFloat)?, stroke: (CGColor, CGFloat)) {
        let norm = total > 1 ? Double(level) / Double(total - 1) : 1.0
        if level == total - 1 {
            return (isDark ? (cgAlpha(accentCG, 0.18), 3.2) : nil, (accentCG, 1.15))
        } else if level == total - 2 && total >= 2 {
            return (isDark ? (cgAlpha(accentCG, 0.11), 2.3) : nil, (cgAlpha(accentCG, 0.84), 0.95))
        } else if theme.isMultiColorSpectrum {
            let base = norm < 0.28 ? accentQuatCG : (norm < 0.54 ? accentTertCG : (norm < 0.78 ? accentSecCG : accentCG))
            let alpha = CGFloat((isDark ? 0.42 : 0.38) + norm * 0.42)
            return (nil, (cgAlpha(base, alpha), 0.58 + CGFloat(norm) * 0.36))
        } else if norm < 0.55 {
            let t = norm / 0.55
            return (nil, (cgAlpha(accentSecCG, CGFloat(0.24 + t * 0.54)), 0.55 + CGFloat(t) * 0.25))
        } else {
            let t = (norm - 0.55) / 0.45
            return (nil, (cgAlpha(accentCG, CGFloat(0.46 + t * 0.34)), 0.78 + CGFloat(t) * 0.14))
        }
    }

    if let rawData = ctx.data,
       ctx.bitsPerComponent == 8,
       ctx.bitsPerPixel == 32,
       (ctx.bitmapInfo.rawValue & CGBitmapInfo.alphaInfoMask.rawValue) == CGImageAlphaInfo.premultipliedLast.rawValue,
       ctx.width > 0, ctx.height > 0, ctx.width <= 65_535, ctx.height <= 65_535, size.width > 0, size.height > 0 {
        let wPx = ctx.width, hPx = ctx.height, bpr = ctx.bytesPerRow
        let scaleX = Float(wPx) / Float(size.width)
        let scaleY = Float(hPx) / Float(size.height)
        let cutoffPx = min(wPx, max(0, Int((Float(cutoffX) * scaleX).rounded())))
        let buf = rawData.assumingMemoryBound(to: UInt8.self)
        var covArr = [UInt8](repeating: 0, count: wPx * hPx)
        var dirty: [UInt32] = []
        dirty.reserveCapacity(8192)
        covArr.withUnsafeMutableBufferPointer { cb in
            guard let covBase = cb.baseAddress else { return }
            for lvl in levels where !lvl.polylines.isEmpty {
                let style = levelStyle(lvl.level)
                if let glow = style.glow {
                    rasterizeContourLevelSDF(
                        buf: buf, bytesPerRow: bpr, wPx: wPx, hPx: hPx, cutoffPx: cutoffPx,
                        cov: covBase, dirty: &dirty, polylines: lvl.polylines,
                        sizeW: Float(size.width), padY: Float(padY), innerH: Float(innerH),
                        scaleX: scaleX, scaleY: scaleY, lineWidthPt: glow.1, color: glow.0
                    )
                }
                rasterizeContourLevelSDF(
                    buf: buf, bytesPerRow: bpr, wPx: wPx, hPx: hPx, cutoffPx: cutoffPx,
                    cov: covBase, dirty: &dirty, polylines: lvl.polylines,
                    sizeW: Float(size.width), padY: Float(padY), innerH: Float(innerH),
                    scaleX: scaleX, scaleY: scaleY, lineWidthPt: style.stroke.1, color: style.stroke.0
                )
            }
        }
        return
    }

    // Fallback for non-bitmap contexts
    let pt: (Point2D) -> CGPoint = { CGPoint(x: CGFloat($0.x) * size.width, y: padY + CGFloat($0.y) * innerH) }
    var cgPts: [CGPoint] = []
    cgPts.reserveCapacity(64)
    for lvl in levels where !lvl.polylines.isEmpty {
        let path = CGMutablePath()
        for poly in lvl.polylines where poly.points.count >= 2 {
            cgPts.removeAll(keepingCapacity: true)
            for p in poly.points { cgPts.append(pt(p)) }
            path.addLines(between: cgPts)
            if poly.isClosed { path.closeSubpath() }
        }
        guard !path.isEmpty else { continue }
        let style = levelStyle(lvl.level)
        if let glow = style.glow {
            cgStrokePath(ctx, path, color: glow.0, lineWidth: glow.1, lineCap: .butt, lineJoin: .bevel)
        }
        cgStrokePath(ctx, path, color: style.stroke.0, lineWidth: style.stroke.1, lineCap: .butt, lineJoin: .bevel)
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

private func drawCGYearFutureHatch(in ctx: CGContext, cutoffX: CGFloat, size: CGSize, step: CGFloat = 5.2, theme: AGYTheme) {
    guard cutoffX < size.width else { return }
    let isDark = theme.isDark
    let hairlineCG = resolveCGColor(theme.hairline, isDark: isDark)
    let r = CGRect(x: cutoffX, y: 0, width: size.width - cutoffX, height: size.height)
    ctx.setFillColor(cgAlpha(hairlineCG, isDark ? 0.16 : 0.12))
    ctx.fill(r)
    let h = CGMutablePath()
    cgAddDiagonalHatch(h, in: r, step: step)
    cgStrokePath(ctx, h, color: cgAlpha(hairlineCG, isDark ? 0.44 : 0.40), lineWidth: 0.55)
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

private func drawCGMonthMeridians(in ctx: CGContext, columns: [Int], size: CGSize, withTicks: Bool, theme: AGYTheme) {
    let isDark = theme.isDark
    let meridians = CGMutablePath(), ticks = CGMutablePath()
    for col in columns where col > 0 {
        let mx = size.width * CGFloat(col) / 53
        cgAddSegment(meridians, CGPoint(x: mx, y: 0), CGPoint(x: mx, y: size.height))
        if withTicks {
            cgAddSegment(ticks, CGPoint(x: mx, y: 0), CGPoint(x: mx, y: 3.5))
            cgAddSegment(ticks, CGPoint(x: mx, y: size.height - 3.5), CGPoint(x: mx, y: size.height))
        }
    }
    let mCol = theme.isMultiColorSpectrum ? theme.inkMuted : theme.inkSecondary
    let mColCG = resolveCGColor(mCol, isDark: isDark)
    cgStrokePath(ctx, meridians, color: cgAlpha(mColCG, isDark ? 0.18 : 0.14), lineWidth: 0.6)
    cgStrokePath(ctx, ticks, color: cgAlpha(mColCG, isDark ? 0.48 : 0.40), lineWidth: 0.7)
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

@discardableResult
private func drawCGYearNowDatum(in ctx: CGContext, cutoffX: CGFloat, canvasWidth: CGFloat, height: CGFloat, showTag: Bool, topTick: Bool, bottomTick: Bool, theme: AGYTheme) -> CGRect? {
    let isDark = theme.isDark
    let col = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
    let colCG = resolveCGColor(col, isDark: isDark)
    cgStrokeLine(ctx, CGPoint(x: cutoffX, y: 0), CGPoint(x: cutoffX, y: height), color: cgAlpha(colCG, isDark ? 0.90 : 0.84), lineWidth: 0.9, dash: [2.5, 2.0])
    ctx.setFillColor(colCG)
    if topTick { ctx.fill(CGRect(x: cutoffX - 1.25, y: 0, width: 2.5, height: 2)) }
    if bottomTick { ctx.fill(CGRect(x: cutoffX - 1.25, y: height - 2, width: 2.5, height: 2)) }
    guard showTag else { return nil }
    let r = CGRect(x: cutoffX > canvasWidth - 36 ? max(2, cutoffX - 24) : min(max(2, canvasWidth - 23), cutoffX + 3), y: 3.5, width: 21, height: 9.5)
    ctx.setFillColor(resolveCGColor(theme.canvas.opacity(0.95), isDark: isDark))
    ctx.fill(r)
    ctx.setStrokeColor(cgAlpha(colCG, 0.78))
    ctx.setLineWidth(0.65)
    ctx.stroke(r)
    CGMonoTextCache.draw(in: ctx, text: "NOW", size: 6, weight: .bold, color: colCG, at: CGPoint(x: r.midX, y: r.midY), anchor: .center, tracking: 0.3)
    return r
}

// MARK: - 1. 24h Polar Chronometer (Week 1A)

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
        timeData: TimeData
    ) -> PolarChronometerData {
        let prefix = String(format: "%04d-%02d-", viewingYear, viewingMonth)
        let weeks = TimeLogic.weeksOfMonth(year: viewingYear, month: viewingMonth)
        let selIdx = resolvedWeekMonday.flatMap { TimeLogic.weekIndex(of: $0, in: weeks) }
        let dayKeys = resolvedWeekMonday.map(TimeLogic.weekDayKeys) ?? []
        let rendered = TimeLogic.renderedDayKeys(dayKeys, monthPrefix: prefix, days: timeData.days)
        let todayKey = AppDate.dayKey(Date())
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
            timeData: timeData
        )
        PolarChronometerPlate(
            data: data,
            hoverBox: hoverBox,
            onDecrement: { store.navigateTimeWeek(offset: -1) },
            onIncrement: { store.navigateTimeWeek(offset: 1) }
        )
        .equatable()
    }
}

private struct PolarChronometerPlate: View, Equatable {
    let data: PolarChronometerData
    let hoverBox: PolarChronometerHoverBox
    let onDecrement: () -> Void
    let onIncrement: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion

    static func == (lhs: PolarChronometerPlate, rhs: PolarChronometerPlate) -> Bool {
        lhs.data == rhs.data && lhs.hoverBox === rhs.hoverBox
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
            CGMonoTextCache.draw(in: ctx, text: TimeLogic.formatClock(nowSec), size: 9, weight: .semibold, color: resolveCGColor(theme.inkPrimary, isDark: isDark), at: CGPoint(x: cx, y: cy - 4.2), anchor: .center)
            CGMonoTextCache.draw(in: ctx, text: "24H", size: 6.4, weight: .medium, color: resolveCGColor(showsToday ? sweepCol.opacity(0.88) : theme.inkMuted, isDark: isDark), at: CGPoint(x: cx, y: cy + 7.2), anchor: .center, tracking: 0.8)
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
                CGMonoTextCache.draw(in: ctx, text: formatCompactHours(peak.interval.durationSeconds, prefix: "PK "), size: 7.3, weight: .bold, color: resolveCGColor(pCol.opacity(pAlpha), isDark: isDark), at: CGPoint(x: tagRect.midX, y: tagRect.midY), anchor: .center)
                let sym = (symbols.indices.contains(peak.dayIndex) ? symbols[peak.dayIndex] : "").uppercased()
                CGMonoTextCache.draw(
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
            CGMonoTextCache.draw(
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

        ZStack {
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
                    hapticsEnabled: hapticsEnabled && !isStaticRender
                )
            } else {
                hoverModel.endDialHover()
            }
        }
        .onTapGesture {
            hoverModel.tapDial(dayKeys: data.dayKeys, validArcs: data.arcs, hapticsEnabled: hapticsEnabled && !isStaticRender)
        }
        .onDisappear { hoverModel.endDialHover() }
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
                    hoverModel.setLedgerHover(
                        dayKey: key,
                        inside: inside,
                        dayKeys: data.dayKeys,
                        validArcs: data.arcs,
                        hapticsEnabled: hapticsEnabled && !isStaticRender
                    )
                }
                .onTapGesture {
                    hoverModel.toggleLedgerPin(
                        dayKey: key,
                        dayKeys: data.dayKeys,
                        validArcs: data.arcs,
                        hapticsEnabled: hapticsEnabled && !isStaticRender
                    )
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

// MARK: - 2. Year Topographic Contour Field (Year 3A)

/// Inert lifetime box owned via `@StateObject` (ZERO `@Published`): owns the direct CALayer header badge channel
/// + resting badge cache so 365-day contour sweeps never re-evaluate plate/KPI/static artwork or header SwiftUI.
@MainActor
private final class YearContourHoverBox: ObservableObject {
    let channel = DirectHeaderBadgeChannel()
    let restingCache = TimeRestingBadgeCache()
}

struct TopographicYearContourChart: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        YearPhaseContainer(store: store) { days in
            YearContourFirewall(days: days, year: store.viewingTimeYear).equatable()
        }
    }
}

private struct YearContourFirewall: View, Equatable {
    let days: [String: Int]
    let year: Int
    private let cutoffKey: String?

    init(days: [String: Int], year: Int) {
        self.days = days
        self.year = year
        let now = Date()
        self.cutoffKey = (year == AppDate.gregorian.component(.year, from: now)) ? AppDate.dayKey(now) : nil
    }

    static func == (lhs: YearContourFirewall, rhs: YearContourFirewall) -> Bool {
        lhs.year == rhs.year && lhs.cutoffKey == rhs.cutoffKey && lhs.days == rhs.days
    }

    var body: some View {
        YearContourPlateContent(days: days, year: year, cutoffKey: cutoffKey)
    }
}

private struct YearContourPlateContent: View {
    let days: [String: Int]
    let year: Int

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @StateObject private var hoverBox = YearContourHoverBox()

    private let cutoff: String?
    private let summary: TimeLogic.YearTimeSummary
    private let dataDigest: Int
    private let renderData: YearContourRenderData
    private let monthCols: [(month: Int, col: Int)]
    private let monthColumnIndices: [Int]
    private let monthlyHours: [Double]
    private let cellKeys: [String?]
    private let peakDayKeys: Set<String>

    private var field: ContourFieldResult { renderData.field }
    private static let leftAxisW: CGFloat = 16, plotH: CGFloat = 164, padY: CGFloat = 12

    init(days: [String: Int], year: Int, cutoffKey: String?) {
        self.days = days
        self.year = year
        self.cutoff = cutoffKey
        let computedSummary = TimeLogic.yearSummary(days: days, year: year)
        self.summary = computedSummary
        let digest = YearContourFieldCache.dataDigest(days: days)
        self.dataDigest = digest
        let computedRender = YearContourFieldCache.renderData(days: days, year: year, totalSeconds: computedSummary.totalSeconds, cutoffDayKey: cutoffKey, digest: digest)
        self.renderData = computedRender
        let cols = TimeLogic.monthLabelColumns(year: year)
        self.monthCols = cols
        self.monthColumnIndices = cols.map(\.col)
        self.monthlyHours = InstrumentMath.yearMonthlyHours(days: days, year: year)
        self.peakDayKeys = Set(computedRender.field.peaks.map(\.dayKey))

        let yearPrefix = String(format: "%04d-", year)
        var gridKeys = [String?](repeating: nil, count: 53 * 7)
        if let startMonday = TimeLogic.yearGridStartMonday(year: year) {
            for row in 0..<7 {
                for col in 0..<53 {
                    if let key = TimeLogic.dayKey(col: col, row: row, startMonday: startMonday),
                       key.hasPrefix(yearPrefix),
                       !(cutoffKey.map { key > $0 } ?? false) {
                        gridKeys[row * 53 + col] = key
                    }
                }
            }
        }
        self.cellKeys = gridKeys
    }

    var body: some View {
        let noDataLabel = loc("noData").uppercased()
        let currentTheme = theme
        let artKey = TelemetryArtKey(
            "yearContourCG",
            ints: [year, summary.totalSeconds, summary.activeDays, Int((field.maxHours * 100).rounded()), dataDigest],
            strings: [cutoff ?? "", loc.language.rawValue, noDataLabel],
            theme: currentTheme.cacheKey
        )
        let maxHours = field.maxHours
        let restingText: String? = maxHours > 0 ? String(format: "%@ %.1fH", loc("peakTag"), maxHours) : nil
        let restingBadge: CGRasterizedBadge? = restingText.flatMap { text in
            hoverBox.restingCache.badge(TimeBadgeKey(text: text, theme: currentTheme.cacheKey)) {
                rasterizeCGMonoLineBadge(
                    runs: [CGBadgeTextRun(text, size: 8, weight: .medium, color: resolveCGColor(currentTheme.inkSecondary, isDark: currentTheme.isDark))],
                    height: 12
                )
            }
        }

        VStack(alignment: .leading, spacing: 0) {
            TimeKpiStrip(items: [
                (loc("timeYearTotal"), TimeLogic.formatDurationShort(summary.totalSeconds)),
                (loc("timeActiveDays"), String(format: loc("daysUnitFmt"), summary.activeDays)),
                (loc("timeStreak"), String(format: loc("daysUnitFmt"), summary.longestStreakDays)),
            ])
            VStack(alignment: .leading, spacing: 5) {
                PlateHeaderRow(index: "03.3", title: "\(loc("yearContourTitle")) // \(year)") {
                    DirectHeaderBadgeView(channel: hoverBox.channel, restingBadge: restingBadge, height: 12) {
                        YearContourHeaderStatic(maxHours: maxHours)
                    }
                    .frame(width: isStaticRender ? nil : max(136, ceil(restingBadge?.size.width ?? 0)), alignment: .trailing)
                }
                .frame(height: 12)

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
                                CachedCGTelemetryArtwork(key: artKey, width: geo.size.width, height: geo.size.height) { ctx, size in
                                    Self.drawCGStaticContour(
                                        in: ctx,
                                        size: size,
                                        renderData: renderData,
                                        monthColumns: monthColumnIndices,
                                        noDataLabel: noDataLabel,
                                        theme: currentTheme
                                    )
                                }
                                .allowsHitTesting(false)

                                if !isStaticRender {
                                    YearContourCAOverlayView(
                                        days: days,
                                        year: year,
                                        dataDigest: dataDigest,
                                        cutoffKey: cutoff,
                                        cutoffNormX: field.cutoffNormX,
                                        cellKeys: cellKeys,
                                        peakDayKeys: peakDayKeys,
                                        padY: Self.padY,
                                        channel: hoverBox.channel
                                    )
                                }
                            }
                            .overlay(Rectangle().stroke(theme.hairline.opacity(0.85), lineWidth: 0.75).allowsHitTesting(false))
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

    private static func drawCGStaticContour(in ctx: CGContext, size: CGSize, renderData: YearContourRenderData, monthColumns: [Int], noDataLabel: String, theme: AGYTheme) {
        let field = renderData.field
        let isDark = theme.isDark
        let padY = Self.padY, innerH = max(20, size.height - padY * 2)
        let cutoffX = field.cutoffNormX.map { CGFloat($0) * size.width } ?? size.width
        let pt: (Point2D) -> CGPoint = { CGPoint(x: CGFloat($0.x) * size.width, y: padY + CGFloat($0.y) * innerH) }

        let accentCG = resolveCGColor(theme.accent, isDark: isDark)
        let accentSecCG = resolveCGColor(theme.accentSecondary, isDark: isDark)
        let hairlineStrongCG = resolveCGColor(theme.hairlineStrong, isDark: isDark)
        let canvasCG = resolveCGColor(theme.canvas, isDark: isDark)
        let inkPrimaryCG = resolveCGColor(theme.inkPrimary, isDark: isDark)

        drawCGMonthMeridians(in: ctx, columns: monthColumns, size: size, withTicks: true, theme: theme)
        let wy = padY + (5.0 / 7.0) * innerH
        cgStrokeLine(ctx, CGPoint(x: 0, y: wy), CGPoint(x: cutoffX, y: wy), color: cgAlpha(hairlineStrongCG, isDark ? 0.48 : 0.42), lineWidth: 0.6, dash: [2, 2.5])

        if !field.levels.isEmpty {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: cutoffX, height: size.height))

            var midRects: [CGRect] = [], sumRects: [CGRect] = [], coreRects: [CGRect] = []
            midRects.reserveCapacity(768)
            sumRects.reserveCapacity(512)
            coreRects.reserveCapacity(384)

            if abs(innerH - renderData.stippleInnerH) < 0.5 && !renderData.stippleRows.isEmpty && size.width > 1 {
                let invW = 1.0 / Double(size.width)
                for row in renderData.stippleRows {
                    let py = padY + CGFloat(row.iy) * 2.45
                    let oSpans = row.outerSpans
                    var si = 0
                    while si + 1 < oSpans.count {
                        let x0 = CGFloat(oSpans[si]) * size.width
                        let x1 = min(cutoffX, CGFloat(oSpans[si + 1]) * size.width)
                        si += 2
                        guard x1 - x0 > 1.2 else { continue }
                        let i0 = max(0, Int(ceil(x0 / 2.45))), i1 = Int(floor(x1 / 2.45))
                        guard i0 <= i1 else { continue }
                        for ix in i0...i1 {
                            let h = stippleHash(ix, row.iy)
                            let jx: Double = Double(h & 0xFF) / 255.0 - 0.5
                            let jy: Double = Double((h >> 8) & 0xFF) / 255.0 - 0.5
                            let gx: CGFloat = CGFloat(ix) * 2.45 + CGFloat(jx * 2.45 * 0.86)
                            let gy: CGFloat = py + CGFloat(jy * 2.45 * 0.86)
                            guard gx >= x0 + 0.4, gx <= x1 - 0.4, gy >= padY, gy <= size.height - padY else { continue }
                            let gnx = Double(gx) * invW
                            let inC = Self.inSpansDouble(gnx, row.coreSpans)
                            let inS = inC || Self.inSpansDouble(gnx, row.sumSpans)
                            if Double((h >> 16) & 0x3FF) / 1023.0 < (inC ? 0.72 : (inS ? 0.42 : 0.24)) {
                                let sz: CGFloat = ((h >> 26) & 1 == 0) ? 0.95 : 1.25
                                let r = CGRect(x: gx, y: gy, width: sz, height: sz)
                                if inC { coreRects.append(r) } else if inS { sumRects.append(r) } else { midRects.append(r) }
                            }
                        }
                    }
                }
            } else {
                let n = field.levels.count, midS = field.levels[min(n - 1, (n * 4) / 12)].segments
                let sumIdx = min(n - 1, max((n * 4) / 12, (n * 7) / 12)), sumS = field.levels[sumIdx].segments
                let coreIdx = min(n - 1, max(sumIdx, (n * 9) / 12)), coreS = coreIdx > sumIdx ? field.levels[coreIdx].segments : [], outerS = !midS.isEmpty ? midS : sumS
                if !outerS.isEmpty {
                    var oXs: [CGFloat] = [], sXs: [CGFloat] = [], cXs: [CGFloat] = []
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
                                    let sz: CGFloat = ((h >> 26) & 1 == 0) ? 0.95 : 1.25
                                    let r = CGRect(x: gx, y: gy, width: sz, height: sz)
                                    if inC { coreRects.append(r) } else if inS { sumRects.append(r) } else { midRects.append(r) }
                                }
                            }
                        }
                    }
                }
            }

            if !midRects.isEmpty {
                let midBase = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentQuaternary, isDark: isDark) : accentSecCG
                ctx.setFillColor(cgAlpha(midBase, isDark ? 0.40 : 0.32))
                ctx.fill(midRects)
            }
            if !sumRects.isEmpty {
                let sumBase = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentTertiary, isDark: isDark) : accentCG
                ctx.setFillColor(cgAlpha(sumBase, isDark ? 0.48 : 0.40))
                ctx.fill(sumRects)
            }
            if !coreRects.isEmpty {
                ctx.setFillColor(cgAlpha(accentCG, isDark ? 0.58 : 0.48))
                ctx.fill(coreRects)
            }

            drawCGYearContourPolylines(
                in: ctx,
                levels: renderData.levelPolylines,
                size: size,
                padY: padY,
                innerH: innerH,
                cutoffX: cutoffX,
                accentCG: accentCG,
                accentSecCG: accentSecCG,
                theme: theme
            )
            ctx.restoreGState()
        }

        var nowTag: CGRect?
        if field.cutoffNormX != nil {
            drawCGYearFutureHatch(in: ctx, cutoffX: cutoffX, size: size, theme: theme)
            nowTag = drawCGYearNowDatum(in: ctx, cutoffX: cutoffX, canvasWidth: size.width, height: size.height, showTag: true, topTick: true, bottomTick: false, theme: theme)
        }
        if field.levels.isEmpty {
            CGMonoTextCache.draw(in: ctx, text: noDataLabel, size: 9, weight: .regular, color: resolveCGColor(theme.inkMuted, isDark: isDark), at: CGPoint(x: cutoffX * 0.5, y: size.height * 0.5), anchor: .center)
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
        let canvas92 = cgAlpha(canvasCG, 0.92)
        let canvas76 = cgAlpha(canvasCG, 0.76)
        let accent84 = cgAlpha(accentCG, 0.84)
        let accent88 = cgAlpha(accentCG, 0.88)
        let inkPrimary88 = cgAlpha(inkPrimaryCG, 0.88)
        for (idx, pk) in field.peaks.enumerated() {
            let p = centers[idx], prim = (idx == 0)
            let circleRect = CGRect.centered(at: p, radius: cR)
            ctx.setFillColor(canvas92)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(prim ? accentCG : accent84)
            ctx.setLineWidth(0.75)
            ctx.strokeEllipse(in: circleRect)
            CGMonoTextCache.draw(in: ctx, text: "H", size: 6, weight: .semibold, color: prim ? accentCG : accent88, at: p, anchor: .center)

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
            let pillRect = CGRect(x: chosen.x - valW * 0.5, y: chosen.y - valH * 0.5, width: valW, height: valH)
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: valH * 0.5, cornerHeight: valH * 0.5, transform: nil)
            ctx.setFillColor(canvas76)
            ctx.addPath(pillPath)
            ctx.fillPath()
            CGMonoTextCache.draw(
                in: ctx,
                text: String(format: "%.1fh", pk.hours),
                size: 7,
                weight: .medium,
                color: prim ? accentCG : inkPrimary88,
                at: chosen,
                anchor: .center
            )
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
    @inline(__always)
    private static func inSpansDouble(_ x: Double, _ spans: [Double]) -> Bool {
        var i = 0
        while i + 1 < spans.count { if x >= spans[i] && x <= spans[i + 1] { return true } else { i += 2 } }
        return false
    }
}

/// SwiftUI resting header (SpecimenExporter / `telemetryStaticRender == true` fallback only — never re-evaluated during hover).
private struct YearContourHeaderStatic: View {
    let maxHours: Double

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    var body: some View {
        Group {
            if maxHours > 0 {
                monoText(String(format: "%@ %.1fH", loc("peakTag"), maxHours), 8, weight: .medium, color: theme.inkSecondary, tabular: true).lineLimit(1)
            }
        }
        .frame(height: 12)
    }
}

private struct YearContourCAToken: Hashable {
    let year: Int
    let dataDigest: Int
    let cutoffKey: String?
    let theme: AGYTheme.CacheKey
    let language: String
}

/// Pure AppKit `NSTrackingArea` + GPU `CALayer` crosshair for the 365-day contour field.
/// ZERO `@Published` updates, ZERO SwiftUI `Canvas` redraws, ZERO SwiftUI header invalidation during sweeps.
private struct YearContourCAOverlayView: NSViewRepresentable {
    let days: [String: Int]
    let year: Int
    let dataDigest: Int
    let cutoffKey: String?
    let cutoffNormX: Double?
    let cellKeys: [String?]
    let peakDayKeys: Set<String>
    let padY: CGFloat
    let channel: DirectHeaderBadgeChannel

    @Environment(\.agyTheme) private var theme
    @Environment(\.localizer) private var loc
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    func makeNSView(context: Context) -> YearContourCAOverlayNSView { YearContourCAOverlayNSView(frame: .zero) }

    func updateNSView(_ nsView: YearContourCAOverlayNSView, context: Context) {
        let accent = resolveCGColor(theme.accent, isDark: theme.isDark)
        let lang = loc.language.rawValue
        let days = self.days
        nsView.configure(
            token: YearContourCAToken(year: year, dataDigest: dataDigest, cutoffKey: cutoffKey, theme: theme.cacheKey, language: lang),
            days: days,
            cellKeys: cellKeys,
            peakDayKeys: peakDayKeys,
            cutoffNormX: cutoffNormX,
            padY: padY,
            accent: accent,
            hapticsEnabled: hapticsEnabled,
            channel: channel,
            makeBadge: { key in
                let text = "\(TimeDateFormatters.displayDate(key, languageCode: lang)) · \(TimeLogic.formatDurationShort(days[key] ?? 0).uppercased())"
                return rasterizeCGMonoLineBadge(runs: [CGBadgeTextRun(text, size: 8, weight: .semibold, color: accent)], height: 12)
            }
        )
        nsView.setInteractionEnabled(isPanelVisible)
    }

    static func dismantleNSView(_ nsView: YearContourCAOverlayNSView, coordinator: ()) { nsView.resetHover() }
}

private final class YearContourCAOverlayNSView: TimeChartTrackingNSView {
    private static let maxBadgeCacheEntries = 96

    private let vLineLayer = makeNoActionLayer()
    private let hLineLayer = makeNoActionLayer()
    private let centerDotLayer = makeNoActionLayer()

    private var token: YearContourCAToken?
    private var days: [String: Int] = [:]
    private var cellKeys: [String?] = []
    private var peakDayKeys: Set<String> = []
    private var cutoffNormX: Double?
    private var padY: CGFloat = 12
    private var hapticsEnabled = false
    private weak var channel: DirectHeaderBadgeChannel?
    private var makeBadge: ((String) -> CGRasterizedBadge?)?
    private var badgeCache: [String: CGRasterizedBadge] = [:]

    private var hoverCol = -1
    private var hoverRow = -1
    private var hoverKey: String?

    override func installLayers(into root: CALayer) {
        for l in [vLineLayer, hLineLayer, centerDotLayer] {
            l.isHidden = true
            root.addSublayer(l)
        }
    }

    func configure(
        token: YearContourCAToken,
        days: [String: Int],
        cellKeys: [String?],
        peakDayKeys: Set<String>,
        cutoffNormX: Double?,
        padY: CGFloat,
        accent: CGColor,
        hapticsEnabled: Bool,
        channel: DirectHeaderBadgeChannel,
        makeBadge: @escaping (String) -> CGRasterizedBadge?
    ) {
        self.hapticsEnabled = hapticsEnabled
        self.makeBadge = makeBadge
        if self.channel !== channel {
            self.channel?.setHoverBadge(nil)
            self.channel = channel
        }
        guard token != self.token else { return }
        resetHover()
        self.token = token
        self.days = days
        self.cellKeys = cellKeys
        self.peakDayKeys = peakDayKeys
        self.cutoffNormX = cutoffNormX
        self.padY = padY
        badgeCache.removeAll(keepingCapacity: true)
        let line = cgAlpha(accent, 0.62)
        caWithoutActions {
            vLineLayer.backgroundColor = line
            hLineLayer.backgroundColor = line
            centerDotLayer.backgroundColor = accent
        }
    }

    override func handleHover(at p: CGPoint) {
        guard let cell = InstrumentMath.yearContourCell(x: Double(p.x), y: Double(p.y), width: Double(bounds.width), height: Double(bounds.height), padY: Double(padY)),
              !(cutoffNormX.map { cell.normX > $0 } ?? false) else {
            resetHover()
            return
        }
        // Hot path: sub-pixel / same-cell moves return immediately (no layer, badge or haptic work).
        if cell.col == hoverCol && cell.row == hoverRow { return }
        let idx = cell.row * 53 + cell.col
        guard cellKeys.indices.contains(idx), let key = cellKeys[idx] else {
            resetHover()
            return
        }
        let prevKey = hoverKey
        hoverCol = cell.col
        hoverRow = cell.row
        hoverKey = key
        caWithoutActions { applyCrosshair(visible: true) }
        if prevKey != key, (days[key] ?? 0) > 0 {
            CraftEngine.shared.perform(peakDayKeys.contains(key) ? .contourPeakLock : .contourRidgeStep, enabled: hapticsEnabled)
        }
        channel?.setHoverBadge(badge(for: key))
    }

    override func resetHover() {
        guard hoverCol >= 0 || hoverKey != nil else { return }
        hoverCol = -1
        hoverRow = -1
        hoverKey = nil
        caWithoutActions { applyCrosshair(visible: false) }
        channel?.setHoverBadge(nil)
    }

    override func boundsSizeDidChange() {
        guard hoverCol >= 0 else { return }
        caWithoutActions { applyCrosshair(visible: true) }
    }

    private func applyCrosshair(visible: Bool) {
        guard visible, hoverCol >= 0, hoverRow >= 0 else {
            vLineLayer.isHidden = true
            hLineLayer.isHidden = true
            centerDotLayer.isHidden = true
            return
        }
        let w = bounds.width, h = bounds.height, innerH = max(1, h - padY * 2)
        let hx = (CGFloat(hoverCol) + 0.5) / 53.0 * w
        let hy = padY + (CGFloat(hoverRow) + 0.5) / 7.0 * innerH
        vLineLayer.frame = CGRect(x: hx - 0.375, y: 0, width: 0.75, height: h)
        hLineLayer.frame = CGRect(x: 0, y: hy - 0.375, width: w, height: 0.75)
        centerDotLayer.frame = CGRect(x: hx - 1.75, y: hy - 1.75, width: 3.5, height: 3.5)
        vLineLayer.isHidden = false
        hLineLayer.isHidden = false
        centerDotLayer.isHidden = false
    }

    private func badge(for key: String) -> CGRasterizedBadge? {
        if let hit = badgeCache[key] { return hit }
        guard let built = makeBadge?(key) else { return nil }
        if badgeCache.count >= Self.maxBadgeCacheEntries { badgeCache.removeAll(keepingCapacity: true) }
        badgeCache[key] = built
        return built
    }
}

// MARK: - 3. Month Elevation Sequence + 24H Diurnal Profile (Month M3)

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
        bandFill = cgAlpha(a, d ? 0.10 : 0.06)
        bandStroke = cgAlpha(a, d ? 0.55 : 0.45)
        colWash = cgAlpha(a, d ? 0.34 : 0.22)
        colHatch = cgAlpha(a, d ? 0.85 : 0.72)
        binBand = cgAlpha(a, d ? 0.18 : 0.11)
        binBar = cgAlpha(a, d ? 0.52 : 0.42)
        binVLine = cgAlpha(a, 0.82)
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
        if lowerView?.isHoveringBin == true { lowerView?.resetHover() }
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
        if upperView?.isHoveringDay == true { upperView?.resetHover() }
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
        ctx.setFillColor(cgAlpha(accent, isDark ? 0.11 : 0.065))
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
            ctx.setFillColor(cgAlpha(accent, isDark ? 0.72 : 0.62))
            ctx.fill(dots)
        }
        if !stems.isEmpty {
            ctx.setFillColor(cgAlpha(accent, isDark ? 0.90 : 0.85))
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

        ctx.setFillColor(theme.isNotch ? cgAlpha(surfaceRaisedCG, 0.55) : (isDark ? cgAlpha(surfaceCG, 0.42) : cgAlpha(surfaceRaisedCG, 0.50)))
        ctx.fill(pr)

        var wkFillRects: [CGRect] = []
        wkFillRects.reserveCapacity(10)
        for (i, s) in slots.enumerated() where s.isWeekend {
            wkFillRects.append(CGRect(x: pr.minX + CGFloat(i) * slotW, y: pr.minY, width: slotW, height: pr.height))
        }
        if !wkFillRects.isEmpty {
            let wkFillCG = theme.isNotch
                ? resolveCGColor(Color.white.opacity(0.035), isDark: isDark)
                : (isDark ? resolveCGColor(Color.white.opacity(0.026), isDark: isDark) : cgAlpha(surfaceCG, 0.62))
            ctx.setFillColor(wkFillCG)
            ctx.fill(wkFillRects)
            cgStrokeClippedDiagonalHatch(
                in: ctx,
                rects: wkFillRects,
                step: 5.5,
                color: cgAlpha(hairlineCG, theme.isNotch ? 0.44 : (isDark ? 0.36 : 0.34)),
                lineWidth: 0.45
            )
        }

        let hGrid = CGMutablePath(), monLines = CGMutablePath(), monTicks = CGMutablePath(), yTicks = CGMutablePath()
        for refH in [scale.midTick, scale.topTick] {
            let ry = MonthElevationInstrumentChart.yForHours(refH, ceiling: scale.ceiling, plotRect: pr)
            cgAddSegment(hGrid, CGPoint(x: pr.minX, y: ry), CGPoint(x: pr.maxX, y: ry))
        }
        cgStrokePath(ctx, hGrid, color: cgAlpha(hairlineCG, isDark ? 0.65 : 0.60), lineWidth: 0.5, dash: [1.5, 2.5])

        var weekIdx = 0, lastR: CGFloat = -1000
        for (i, s) in slots.enumerated() where s.isMonday {
            let bx = pr.minX + CGFloat(i) * slotW
            if i > 0 { cgAddSegment(monLines, CGPoint(x: bx, y: pr.minY), CGPoint(x: bx, y: pr.maxY)) }
            cgAddSegment(monTicks, CGPoint(x: bx, y: pr.minY - 3.5), CGPoint(x: bx, y: pr.minY))
            weekIdx += 1
            if let lbl = s.shortMondayLabel {
                let dx = max(pr.minX + 1.5, bx + 2.5)
                if dx + 36 <= pr.maxX + 2 && dx >= lastR + 4 {
                    CGMonoTextCache.draw(in: ctx, text: "W\(weekIdx) \(lbl)", size: 6.5, weight: .regular, color: mutedCG, at: CGPoint(x: dx, y: pr.minY - 3), anchor: .bottomLeading)
                    lastR = dx + 36
                }
            }
        }
        cgStrokePath(ctx, monLines, color: cgAlpha(hairlineStrongCG, isDark ? 0.52 : 0.46), lineWidth: 0.6)
        cgStrokePath(ctx, monTicks, color: cgAlpha(hairlineStrongCG, isDark ? 0.85 : 0.78), lineWidth: 0.75)

        for (v, lbl) in [(0.0, "0H"), (scale.midTick, scale.midLabel), (scale.topTick, scale.topLabel)] {
            let ry = MonthElevationInstrumentChart.yForHours(v, ceiling: scale.ceiling, plotRect: pr)
            cgAddSegment(yTicks, CGPoint(x: pr.minX - 3, y: ry), CGPoint(x: pr.minX, y: ry))
            CGMonoTextCache.draw(in: ctx, text: lbl, size: 6.5, weight: .regular, color: mutedCG, at: CGPoint(x: pr.minX - 4.5, y: ry), anchor: .trailing)
        }
        cgStrokePath(ctx, yTicks, color: cgAlpha(hairlineStrongCG, 0.85), lineWidth: 0.7)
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
                washCol: cgAlpha(colToneCG, isDark ? 0.14 : 0.10),
                hatchCol: cgAlpha(colToneCG, isDark ? 0.38 : 0.34), hatchW: 0.6,
                wallCol: cgAlpha(colToneCG, isDark ? 0.56 : 0.48), wallW: 0.6,
                capCol: cgAlpha(colToneCG, isDark ? 0.85 : 0.78)
            )
            above.draw(
                in: ctx, hatchStep: 3.1,
                washCol: cgAlpha(colToneCG, isDark ? 0.24 : 0.18),
                hatchCol: cgAlpha(colToneCG, isDark ? 0.62 : 0.56), hatchW: 0.65,
                wallCol: cgAlpha(colToneCG, isDark ? 0.84 : 0.78), wallW: 0.7,
                capCol: isDark ? colToneCG : cgAlpha(inkPrimaryCG, 0.86)
            )
            cgStrokePath(ctx, zeros, color: cgAlpha(mutedCG, isDark ? 0.55 : 0.50), lineWidth: 0.9)

            if let tr = todayRect, slots.firstIndex(where: \.isToday) != peakIdx {
                let o = CGRect(x: tr.minX - 0.6, y: tr.minY - 0.6, width: tr.width + 1.2, height: tr.height + 0.6)
                ctx.setStrokeColor(cgAlpha(accentCG, isDark ? 0.58 : 0.52))
                ctx.setLineWidth(0.75)
                ctx.stroke(o)
                ctx.setFillColor(cgAlpha(accentCG, 0.85))
                ctx.fill(CGRect(x: o.minX, y: o.minY, width: o.width, height: 1.5))
            }

            var pkCallout: CGRect?, pkBracket: CGRect?
            if let r = pkRect, let ps = pkSlot, let pi = peakIdx {
                if isDark {
                    ctx.setFillColor(cgAlpha(accentCG, 0.14))
                    ctx.fill(r.insetBy(dx: -2, dy: -2))
                }
                pkBatch.draw(
                    in: ctx, hatchStep: 2.9,
                    washCol: cgAlpha(accentCG, isDark ? 0.28 : 0.17),
                    hatchCol: cgAlpha(accentCG, isDark ? 0.76 : 0.64), hatchW: 0.7,
                    wallCol: cgAlpha(accentCG, 0.95), wallW: 0.9,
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
                cgStrokePath(ctx, ldr, color: cgAlpha(accentCG, 0.84), lineWidth: 0.8)
                ctx.setFillColor(theme.isNotch ? resolveCGColor(Color.black.opacity(0.92), isDark: isDark) : cgAlpha(isDark ? canvasCG : surfaceRaisedCG, 0.88))
                ctx.fill(cr)

                let enW = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]
                let sub = language == .en
                    ? String(format: "%@  %@ %02d", enW.indices.contains(ps.weekdayIndex) ? enW[ps.weekdayIndex] : "DAY", (1...12).contains(month) ? shortMonthNames[month - 1] : String(format: "%02d", month), ps.dayNum)
                    : String(format: "%@ %02d/%02d", weekdaySymbols.indices.contains(ps.weekdayIndex) ? weekdaySymbols[ps.weekdayIndex].uppercased() : "", month, ps.dayNum)
                let tx = flipL ? cr.maxX - 2 : cr.minX + 2, anc: UnitPoint = flipL ? .trailing : .leading
                CGMonoTextCache.draw(in: ctx, text: String(format: "PK.%02d · %@", ps.dayNum, formatCompactHours(ps.seconds)), size: 7.5, weight: .bold, color: accentCG, at: CGPoint(x: tx, y: ey), anchor: anc)
                CGMonoTextCache.draw(in: ctx, text: sub, size: 6.2, weight: .regular, color: inkSecondaryCG, at: CGPoint(x: tx, y: ey + 8.5), anchor: anc)
            }

            if avgSec > 0 {
                let ay = MonthElevationInstrumentChart.yForHours(avgHours, ceiling: scale.ceiling, plotRect: pr)
                cgStrokeLine(ctx, CGPoint(x: pr.minX, y: ay), CGPoint(x: pr.maxX, y: ay), color: cgAlpha(inkPrimaryCG, isDark ? 0.58 : 0.48), lineWidth: 0.85, dash: [3.2, 2.4])
                if theme.isMultiColorSpectrum {
                    ctx.setFillColor(resolveCGColor(theme.accentSecondary, isDark: isDark))
                    ctx.fill([CGRect(x: pr.minX, y: ay - 1.25, width: 2.2, height: 2.5), CGRect(x: pr.maxX - 2.2, y: ay - 1.25, width: 2.2, height: 2.5)])
                }
                let ty = min(pr.maxY - 12, max(pr.minY + 2.5, (ay - 13) >= pr.minY + 3 ? ay - 13 : ay + 3.5))
                let lt = CGRect(x: pr.minX + 3.5, y: ty, width: 42, height: 9.5), rt = CGRect(x: pr.maxX - 45.5, y: ty, width: 42, height: 9.5), padL = lt.insetBy(dx: -3, dy: -3)
                let tr = ((peakIdx.map { $0 < 6 } ?? false) || (pkCallout?.intersects(padL) ?? false) || (pkBracket?.intersects(padL) ?? false)) ? rt : lt
                ctx.setFillColor(theme.isNotch ? resolveCGColor(Color.black.opacity(0.95), isDark: isDark) : cgAlpha(canvasCG, 0.94))
                ctx.fill(tr)
                ctx.setStrokeColor(cgAlpha(hairlineStrongCG, theme.isNotch ? 0.78 : 0.55))
                ctx.setLineWidth(0.5)
                ctx.stroke(tr)
                CGMonoTextCache.draw(in: ctx, text: "AVG \(formatCompactHours(avgSec))", size: 6.3, weight: .semibold, color: inkSecondaryCG, at: CGPoint(x: tr.midX, y: tr.midY), anchor: .center)
            }
        } else {
            CGMonoTextCache.draw(in: ctx, text: noDataLabel, size: 9, weight: .regular, color: mutedCG, at: CGPoint(x: pr.midX, y: pr.midY), anchor: .center, tracking: 0.8)
        }

        ctx.setStrokeColor(cgAlpha(hairlineStrongCG, theme.isNotch ? 0.85 : (isDark ? 0.72 : 0.65)))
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
                CGMonoTextCache.draw(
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

        ctx.setFillColor(theme.isNotch ? cgAlpha(surfaceRaisedCG, 0.50) : (isDark ? cgAlpha(surfaceCG, 0.38) : cgAlpha(surfaceRaisedCG, 0.45)))
        ctx.fill(pr)

        let grid = CGMutablePath()
        for q in 1...3 {
            let qx = pr.minX + pr.width * CGFloat(q) * 0.25
            cgAddSegment(grid, CGPoint(x: qx, y: pr.minY), CGPoint(x: qx, y: pr.maxY))
        }
        cgAddSegment(grid, CGPoint(x: pr.minX, y: pr.midY), CGPoint(x: pr.maxX, y: pr.midY))
        cgStrokePath(ctx, grid, color: cgAlpha(hairlineCG, isDark ? 0.88 : 0.72), lineWidth: 0.55, dash: [1.5, 2.2])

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

            let topGrad = cgAlpha(colToneCG, isDark ? 0.24 : 0.16)
            let botGrad = cgAlpha(colToneCG, isDark ? 0.04 : 0.025)
            if let space = CGColorSpace(name: CGColorSpace.sRGB),
               let grad = CGGradient(colorsSpace: space, colors: [topGrad, botGrad] as CFArray, locations: [0.0, 1.0]) {
                ctx.saveGState()
                ctx.addPath(area)
                ctx.clip()
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: pr.minY), end: CGPoint(x: 0, y: pr.maxY), options: [])
                ctx.restoreGState()
            }

            MonthElevationInstrumentChart.appendCGDiurnalStipple(into: &dotRects, bins: bins, binRange: 0..<bc, maxVal: maxV, plotRect: pr, usableH: uH)
            if !dotRects.isEmpty {
                ctx.setFillColor(cgAlpha(colToneCG, isDark ? 0.52 : 0.44))
                ctx.fill(dotRects)
            }
            if !stemRects.isEmpty {
                ctx.setFillColor(cgAlpha(colToneCG, isDark ? 0.64 : 0.56))
                ctx.fill(stemRects)
            }
            let crestCG = isDark ? cgAlpha(colToneCG, 0.90) : resolveCGColor(theme.inkPrimary.opacity(0.75), isDark: isDark)
            cgStrokePath(ctx, crest, color: crestCG, lineWidth: 0.9)
        } else {
            CGMonoTextCache.draw(in: ctx, text: noDataLabel, size: 8.5, weight: .regular, color: mutedCG, at: CGPoint(x: pr.midX, y: pr.midY), anchor: .center, tracking: 0.8)
        }

        ctx.setStrokeColor(cgAlpha(hairlineStrongCG, theme.isNotch ? 0.85 : (isDark ? 0.68 : 0.60)))
        ctx.setLineWidth(0.65)
        ctx.stroke(pr)

        var minRects: [CGRect] = [], medRects: [CGRect] = [], majRects: [CGRect] = []
        for h in 0...24 {
            let tx = pr.minX + (CGFloat(h) / 24.0) * pr.width
            if h % 6 == 0 {
                majRects.append(CGRect(x: tx - 0.45, y: pr.maxY, width: 0.9, height: 4.2))
                CGMonoTextCache.draw(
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
        if !medRects.isEmpty { ctx.setFillColor(cgAlpha(hairlineStrongCG, 0.70)); ctx.fill(medRects) }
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
        nsView.resetHover()
        if nsView.caCoordinator?.upperView === nsView { nsView.caCoordinator?.upperView = nil }
    }
}

private final class MonthElevationUpperCAView: TimeChartTrackingNSView {
    weak var caCoordinator: MonthElevationCACoordinator?
    var hapticsEnabled = false

    private let bandLayer = makeNoActionLayer()
    private let columnLayer = makeNoActionLayer()
    private let zeroLayer = makeNoActionLayer()
    private let tickLayer = makeNoActionLayer()
    private var columnImages: [Int: TimePlacedImage] = [:]
    private var hoverIdx = -1

    var isHoveringDay: Bool { hoverIdx >= 0 }

    override func installLayers(into root: CALayer) {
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

    override func handleHover(at p: CGPoint) {
        guard let co = caCoordinator, let cfg = co.config, cfg.monthTotal > 0, !cfg.slots.isEmpty else {
            resetHover()
            return
        }
        let pr = MonthElevationInstrumentChart.plotRect(for: bounds.size)
        guard p.x >= pr.minX, p.x <= pr.maxX, p.y >= pr.minY - 6, p.y <= pr.maxY + 14 else {
            resetHover()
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

    override func resetHover() {
        guard hoverIdx >= 0 else { return }
        hoverIdx = -1
        caWithoutActions { hideAll() }
        caCoordinator?.upperDayHover(nil)
    }

    override func boundsSizeDidChange() {
        columnImages.removeAll(keepingCapacity: true)
        guard hoverIdx >= 0, let cfg = caCoordinator?.config else { return }
        caWithoutActions { applyHighlight(cfg) }
    }

    override func backingScaleDidChange() {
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

    /// Lazily pre-rasterized hatched column highlight (<= 31 entries, invalidated on size/config change).
    private func columnImage(_ idx: Int, slot: MonthElevationSlot, cfg: MonthElevationCAConfig, pr: CGRect, slotW: CGFloat) -> TimePlacedImage? {
        if let hit = columnImages[idx] { return hit }
        guard let pal = caCoordinator?.palette else { return nil }
        let r = MonthElevationInstrumentChart.columnRect(index: idx, hours: slot.hours, ceiling: cfg.scale.ceiling, plotRect: pr, slotW: slotW)
        let built = timeRasterizePlaced(rect: r.insetBy(dx: -1.5, dy: -1.5), scale: max(2.0, backingScale)) { ctx in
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
        nsView.resetHover()
        nsView.showDayOverlay(nil)
        if nsView.caCoordinator?.lowerView === nsView { nsView.caCoordinator?.lowerView = nil }
    }
}

private final class MonthDiurnalLowerCAView: TimeChartTrackingNSView {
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

    private var restingImage: TimePlacedImage?
    private var restingBuiltForSize: CGSize?
    private var dayImages: [Int: TimePlacedImage?] = [:]
    private var hoverBin = -1
    private var dayIdx = -1

    var isHoveringBin: Bool { hoverBin >= 0 }

    override func installLayers(into root: CALayer) {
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

    override func handleHover(at p: CGPoint) {
        guard let co = caCoordinator, let cfg = co.config, !cfg.profile.bins.isEmpty else {
            resetHover()
            return
        }
        let pr = MonthElevationInstrumentChart.diurnalPlotRect(for: bounds.size)
        guard p.x >= pr.minX, p.x <= pr.maxX, p.y >= pr.minY - 2, p.y <= pr.maxY + 14 else {
            resetHover()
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

    override func resetHover() {
        guard hoverBin >= 0 else { return }
        hoverBin = -1
        caWithoutActions { applyVisibility() }
        caCoordinator?.lowerBinHover(nil)
    }

    override func boundsSizeDidChange() {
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

    override func backingScaleDidChange() {
        dayImages.removeAll(keepingCapacity: true)
        restingBuiltForSize = nil
        caWithoutActions {
            rebuildRestingIfNeeded()
            if dayIdx >= 0, let img = dayImage(dayIdx) {
                dayLayer.contents = img.image
                dayLayer.frame = img.frame
            } else {
                dayLayer.contents = nil
            }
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
        guard restingBuiltForSize != size else { return }
        restingBuiltForSize = size
        restingImage = nil
        if size.width >= 2, size.height >= 2, let cfg = caCoordinator?.config, let pal = caCoordinator?.palette,
           let rect = MonthElevationInstrumentChart.diurnalPeakWindowBounds(size: size, profile: cfg.profile) {
            let profile = cfg.profile
            restingImage = timeRasterizePlaced(rect: rect, scale: max(2.0, backingScale)) { ctx in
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
    private func dayImage(_ idx: Int) -> TimePlacedImage? {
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
        let built = timeRasterizePlaced(rect: rect, scale: max(2.0, backingScale)) { ctx in
            let cap = 24.0 / Double(max(1, dayBins.count))
            var caps: [CGRect] = [], stems: [CGRect] = []
            let crest = CGMutablePath()
            for i in lo...hi where dayBins[i] > 0.0005 {
                let inten = min(1, max(0, dayBins[i] / cap)), x0 = pr.minX + CGFloat(i) * bw, cx = x0 + bw * 0.5
                ctx.setFillColor(cgAlpha(accent, CGFloat((isDark ? 0.16 : 0.10) * (0.45 + 0.55 * inten))))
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
                ctx.setFillColor(cgAlpha(accent, isDark ? 0.92 : 0.86))
                ctx.fill(stems)
            }
            cgStrokePath(ctx, crest, color: accent, lineWidth: 1.35)
        }
        dayImages[idx] = .some(built)
        return built
    }
}

// MARK: - Shared Time-Tab Pure AppKit / CoreAnimation Hover Infrastructure

private struct TimeBadgeKey: Hashable {
    let text: String
    let theme: AGYTheme.CacheKey
}

/// Tiny bounded cache for resting header `CGImage` badges (built on rare body evaluations only).
@MainActor
private final class TimeRestingBadgeCache {
    private var entries: [TimeBadgeKey: CGRasterizedBadge?] = [:]

    func badge(_ key: TimeBadgeKey, build: () -> CGRasterizedBadge?) -> CGRasterizedBadge? {
        if let hit = entries[key] { return hit }
        if entries.count >= 8 { entries.removeAll(keepingCapacity: true) }
        let built = build()
        entries[key] = .some(built)
        return built
    }
}

/// Pre-rasterized layer content snapped to the device pixel grid (`frame` in the overlay's flipped point space).
private struct TimePlacedImage {
    let image: CGImage
    let frame: CGRect
}

private let timeCASRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

/// Rasterizes `draw` (top-left origin, overlay point coordinates) into an RGBA8 sRGB `CGImage` covering `rect`.
private func timeRasterizePlaced(rect: CGRect, scale: CGFloat, draw: (CGContext) -> Void) -> TimePlacedImage? {
    guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
          rect.width > 0, rect.height > 0, rect.width <= 4096, rect.height <= 4096,
          scale.isFinite, scale > 0, scale <= 8 else { return nil }
    let px0 = floor(rect.minX * scale), py0 = floor(rect.minY * scale)
    let px1 = ceil(rect.maxX * scale), py1 = ceil(rect.maxY * scale)
    let wPx = Int(px1 - px0), hPx = Int(py1 - py0)
    guard wPx >= 1, hPx >= 1,
          let ctx = CGContext(data: nil, width: wPx, height: hPx, bitsPerComponent: 8, bytesPerRow: 0,
                              space: timeCASRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let origin = CGPoint(x: px0 / scale, y: py0 / scale)
    let size = CGSize(width: CGFloat(wPx) / scale, height: CGFloat(hPx) / scale)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.translateBy(x: -origin.x, y: -origin.y)
    draw(ctx)
    guard let image = ctx.makeImage() else { return nil }
    return TimePlacedImage(image: image, frame: CGRect(origin: origin, size: size))
}

/// Base `NSView` for Time-tab GPU hover overlays: flipped, layer-backed, local
/// `NSTrackingArea(.mouseMoved | .mouseEnteredAndExited | .activeAlways | .inVisibleRect)` delivering `mouseMoved`
/// straight to `handleHover(at:)` — no SwiftUI `.onContinuousHover`, no `@Published`, no body re-evaluation.
class TimeChartTrackingNSView: NSView {
    private var hoverTrackingArea: NSTrackingArea?
    private(set) var interactionEnabled = true
    private var lastBackingScale: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        if let root = layer {
            root.masksToBounds = false
            root.actions = caNoActions
            installLayers(into: root)
        }
        syncContentsScale()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Subclass hook: add pre-built sublayers (called once from `init`).
    func installLayers(into root: CALayer) {}
    /// Subclass hook: pointer moved inside the view (flipped local point coordinates).
    func handleHover(at point: CGPoint) {}
    /// Subclass hook: drop hover state (must be idempotent and cheap when already idle).
    func resetHover() {}
    /// Subclass hook: the view's size changed (re-place active hover layers / drop size-dependent caches).
    func boundsSizeDidChange() {}
    /// Subclass hook: display backing scale factor changed (drop scale-dependent cached CGImages).
    func backingScaleDidChange() {}

    var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0 }

    func setInteractionEnabled(_ enabled: Bool) {
        guard enabled != interactionEnabled else { return }
        interactionEnabled = enabled
        if !enabled { resetHover() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = hoverTrackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        hoverTrackingArea = t
    }

    override func mouseEntered(with event: NSEvent) { routeHover(event) }
    override func mouseMoved(with event: NSEvent) { routeHover(event) }
    override func mouseExited(with event: NSEvent) { resetHover() }

    override func removeFromSuperview() {
        resetHover()
        super.removeFromSuperview()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { resetHover() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncContentsScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncContentsScale()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { boundsSizeDidChange() }
    }

    @inline(__always)
    private func routeHover(_ event: NSEvent) {
        guard interactionEnabled, window != nil else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(pt) else {
            resetHover()
            return
        }
        handleHover(at: pt)
    }

    private func syncContentsScale() {
        let s = backingScale
        let changed = lastBackingScale > 0 && abs(s - lastBackingScale) > 0.01
        lastBackingScale = s
        if let root = layer {
            caWithoutActions {
                root.contentsScale = s
                for l in root.sublayers ?? [] { l.contentsScale = s }
            }
        }
        if changed { backingScaleDidChange() }
    }
}
