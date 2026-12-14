import SwiftUI
import AppKit
import QuartzCore

// Time Tab Instrument Visualization 3A + Shared Time Instrument Primitives:
// TopographicYearContourChart — 12-band Marching Squares isobar field + NOW cutoff + 12-month elevation strip.
// Companion files: Views_TimePolar.swift (1A Polar Chronometer) & Views_TimeElevation.swift (M3 Month Elevation).

// MARK: - Shared Time Instrument Cache Keys, Resting Badge Cache & CGContext Primitives

struct TimeDigestCacheKey: Hashable {
    let ints: [Int]
    let strings: [String]
}

struct TimeBadgeKey: Hashable {
    let text: String
    let theme: AGYTheme.CacheKey
}

/// Tiny bounded cache for resting header `CGImage` badges (built on rare body evaluations only).
@MainActor
final class TimeRestingBadgeCache {
    private var entries: [TimeBadgeKey: CGRasterizedBadge?] = [:]

    func badge(_ key: TimeBadgeKey, build: () -> CGRasterizedBadge?) -> CGRasterizedBadge? {
        if let hit = entries[key] { return hit }
        if entries.count >= 8 { entries.removeAll(keepingCapacity: true) }
        let built = build()
        entries[key] = .some(built)
        return built
    }
}

func polarGateWeekdayLetters(for language: AppLanguage) -> [String] {
    switch language {
    case .en:              return ["M", "T", "W", "T", "F", "S", "S"]
    case .zhHans, .zhHant: return ["一", "二", "三", "四", "五", "六", "日"]
    case .ja:              return ["月", "火", "水", "木", "金", "土", "日"]
    }
}

func formatCompactHours(_ seconds: Int, prefix: String = "") -> String {
    guard seconds > 0 else { return prefix.isEmpty ? "0M" : "\(prefix)0M" }
    let hrs = Double(seconds) / 3600.0
    return hrs >= 1.0 ? String(format: "%@%.1fH", prefix, hrs) : String(format: "%@%dM", prefix, max(1, seconds / 60))
}

@inline(__always)
func cgAddSegment(_ path: CGMutablePath, _ a: CGPoint, _ b: CGPoint) {
    path.move(to: a)
    path.addLine(to: b)
}

func cgAddDiagonalHatch(_ path: CGMutablePath, in rect: CGRect, step: CGFloat = 5.2) {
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

func cgStrokePath(_ ctx: CGContext, _ path: CGPath, color: CGColor, lineWidth: CGFloat, lineCap: CGLineCap = .butt, lineJoin: CGLineJoin = .miter, dash: [CGFloat] = []) {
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

func cgStrokeLine(_ ctx: CGContext, _ a: CGPoint, _ b: CGPoint, color: CGColor, lineWidth: CGFloat = 1, dash: [CGFloat] = []) {
    ctx.saveGState()
    ctx.setStrokeColor(color)
    ctx.setLineWidth(lineWidth)
    if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: dash) }
    ctx.move(to: a)
    ctx.addLine(to: b)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Year Contour Memoization Cache (Polyline Chaining + RDP Decimation + Precomputed Stipple Spans)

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
    private static let lru = ThreadSafeLRU<TimeDigestCacheKey, ContourFieldResult>(maxEntries: 8)
    private static let renderLRU = ThreadSafeLRU<TimeDigestCacheKey, YearContourRenderData>(maxEntries: 8)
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
        lru.getOrBuild(TimeDigestCacheKey(ints: [year, days.count, totalSeconds, days.values.max() ?? 0, digest], strings: [cutoffDayKey ?? ""])) {
            InstrumentMath.buildYearContourField(days: days, year: year, levelCount: 12, cutoffDayKey: cutoffDayKey)
        }
    }

    fileprivate static func renderData(days: [String: Int], year: Int, totalSeconds: Int, cutoffDayKey: String?, digest: Int) -> YearContourRenderData {
        let key = TimeDigestCacheKey(ints: [year, days.count, totalSeconds, days.values.max() ?? 0, digest], strings: [cutoffDayKey ?? ""])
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

// MARK: - Year Contour Drawing Primitives & SDF Capsule Rasterizer (Also Used by Views_Specimen)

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
            return (isDark ? (cgColorWithAlphaScale(accentCG, 0.18), 3.2) : nil, (accentCG, 1.15))
        } else if level == total - 2 && total >= 2 {
            return (isDark ? (cgColorWithAlphaScale(accentCG, 0.11), 2.3) : nil, (cgColorWithAlphaScale(accentCG, 0.84), 0.95))
        } else if theme.isMultiColorSpectrum {
            let base = norm < 0.28 ? accentQuatCG : (norm < 0.54 ? accentTertCG : (norm < 0.78 ? accentSecCG : accentCG))
            let alpha = CGFloat((isDark ? 0.42 : 0.38) + norm * 0.42)
            return (nil, (cgColorWithAlphaScale(base, alpha), 0.58 + CGFloat(norm) * 0.36))
        } else if norm < 0.55 {
            let t = norm / 0.55
            return (nil, (cgColorWithAlphaScale(accentSecCG, CGFloat(0.24 + t * 0.54)), 0.55 + CGFloat(t) * 0.25))
        } else {
            let t = (norm - 0.55) / 0.45
            return (nil, (cgColorWithAlphaScale(accentCG, CGFloat(0.46 + t * 0.34)), 0.78 + CGFloat(t) * 0.14))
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
    ctx.setFillColor(cgColorWithAlphaScale(hairlineCG, isDark ? 0.16 : 0.12))
    ctx.fill(r)
    let h = CGMutablePath()
    cgAddDiagonalHatch(h, in: r, step: step)
    cgStrokePath(ctx, h, color: cgColorWithAlphaScale(hairlineCG, isDark ? 0.44 : 0.40), lineWidth: 0.55)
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
    cgStrokePath(ctx, meridians, color: cgColorWithAlphaScale(mColCG, isDark ? 0.18 : 0.14), lineWidth: 0.6)
    cgStrokePath(ctx, ticks, color: cgColorWithAlphaScale(mColCG, isDark ? 0.48 : 0.40), lineWidth: 0.7)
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
    cgStrokeLine(ctx, CGPoint(x: cutoffX, y: 0), CGPoint(x: cutoffX, y: height), color: cgColorWithAlphaScale(colCG, isDark ? 0.90 : 0.84), lineWidth: 0.9, dash: [2.5, 2.0])
    ctx.setFillColor(colCG)
    if topTick { ctx.fill(CGRect(x: cutoffX - 1.25, y: 0, width: 2.5, height: 2)) }
    if bottomTick { ctx.fill(CGRect(x: cutoffX - 1.25, y: height - 2, width: 2.5, height: 2)) }
    guard showTag else { return nil }
    let r = CGRect(x: cutoffX > canvasWidth - 36 ? max(2, cutoffX - 24) : min(max(2, canvasWidth - 23), cutoffX + 3), y: 3.5, width: 21, height: 9.5)
    ctx.setFillColor(resolveCGColor(theme.canvas.opacity(0.95), isDark: isDark))
    ctx.fill(r)
    ctx.setStrokeColor(cgColorWithAlphaScale(colCG, 0.78))
    ctx.setLineWidth(0.65)
    ctx.stroke(r)
    drawCGMonoText(in: ctx, text: "NOW", size: 6, weight: .bold, color: colCG, at: CGPoint(x: r.midX, y: r.midY), anchor: .center, tracking: 0.3)
    return r
}

// MARK: - Year Topographic Contour Field (Year 3A)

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
        cgStrokeLine(ctx, CGPoint(x: 0, y: wy), CGPoint(x: cutoffX, y: wy), color: cgColorWithAlphaScale(hairlineStrongCG, isDark ? 0.48 : 0.42), lineWidth: 0.6, dash: [2, 2.5])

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
                ctx.setFillColor(cgColorWithAlphaScale(midBase, isDark ? 0.40 : 0.32))
                ctx.fill(midRects)
            }
            if !sumRects.isEmpty {
                let sumBase = theme.isMultiColorSpectrum ? resolveCGColor(theme.accentTertiary, isDark: isDark) : accentCG
                ctx.setFillColor(cgColorWithAlphaScale(sumBase, isDark ? 0.48 : 0.40))
                ctx.fill(sumRects)
            }
            if !coreRects.isEmpty {
                ctx.setFillColor(cgColorWithAlphaScale(accentCG, isDark ? 0.58 : 0.48))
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
            drawCGMonoText(in: ctx, text: noDataLabel, size: 9, weight: .regular, color: resolveCGColor(theme.inkMuted, isDark: isDark), at: CGPoint(x: cutoffX * 0.5, y: size.height * 0.5), anchor: .center)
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
        let canvas92 = cgColorWithAlphaScale(canvasCG, 0.92)
        let canvas76 = cgColorWithAlphaScale(canvasCG, 0.76)
        let accent84 = cgColorWithAlphaScale(accentCG, 0.84)
        let accent88 = cgColorWithAlphaScale(accentCG, 0.88)
        let inkPrimary88 = cgColorWithAlphaScale(inkPrimaryCG, 0.88)
        for (idx, pk) in field.peaks.enumerated() {
            let p = centers[idx], prim = (idx == 0)
            let circleRect = CGRect.centered(at: p, radius: cR)
            ctx.setFillColor(canvas92)
            ctx.fillEllipse(in: circleRect)
            ctx.setStrokeColor(prim ? accentCG : accent84)
            ctx.setLineWidth(0.75)
            ctx.strokeEllipse(in: circleRect)
            drawCGMonoText(in: ctx, text: "H", size: 6, weight: .semibold, color: prim ? accentCG : accent88, at: p, anchor: .center)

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
            drawCGMonoText(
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

    static func dismantleNSView(_ nsView: YearContourCAOverlayNSView, coordinator: ()) { nsView.handleHoverExit() }
}

private final class YearContourCAOverlayNSView: ChartTrackingOverlayNSView {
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
        enableHitTesting = false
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
        handleHoverExit()
        self.token = token
        self.days = days
        self.cellKeys = cellKeys
        self.peakDayKeys = peakDayKeys
        self.cutoffNormX = cutoffNormX
        self.padY = padY
        badgeCache.removeAll(keepingCapacity: true)
        let line = cgColorWithAlphaScale(accent, 0.62)
        caWithoutActions {
            vLineLayer.backgroundColor = line
            hLineLayer.backgroundColor = line
            centerDotLayer.backgroundColor = accent
        }
    }

    override func handlePointerMove(event: NSEvent, localPoint p: CGPoint) {
        guard let cell = InstrumentMath.yearContourCell(x: Double(p.x), y: Double(p.y), width: Double(bounds.width), height: Double(bounds.height), padY: Double(padY)),
              !(cutoffNormX.map { cell.normX > $0 } ?? false) else {
            handleHoverExit()
            return
        }
        // Hot path: sub-pixel / same-cell moves return immediately (no layer, badge or haptic work).
        if cell.col == hoverCol && cell.row == hoverRow { return }
        let idx = cell.row * 53 + cell.col
        guard cellKeys.indices.contains(idx), let key = cellKeys[idx] else {
            handleHoverExit()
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

    override func handleHoverExit() {
        super.handleHoverExit()
        guard hoverCol >= 0 || hoverKey != nil else { return }
        hoverCol = -1
        hoverRow = -1
        hoverKey = nil
        caWithoutActions { applyCrosshair(visible: false) }
        channel?.setHoverBadge(nil)
    }

    override func handleBoundsOrScaleChanged() {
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
