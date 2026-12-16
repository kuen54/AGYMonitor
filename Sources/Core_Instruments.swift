import Foundation

// MARK: - Unconventional Instrument Geometry & Scalar Field Math — pure core

public struct Point2D: Equatable, Sendable {
    public let x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}
public struct Segment2D: Equatable, Sendable {
    public let a: Point2D, b: Point2D
    public init(a: Point2D, b: Point2D) { self.a = a; self.b = b }
}
public struct TopographicRidgeLayer: Equatable, Sendable {
    public let level: Int, factor: Double, points: [Point2D]
    public init(level: Int, factor: Double, points: [Point2D]) { self.level = level; self.factor = factor; self.points = points }
}
public struct TopographicRidgeResult: Equatable, Sendable {
    public let layers: [TopographicRidgeLayer], dayAnchors: [Point2D], peakIndex: Int?, peakValue: Double, maxValue: Double
    public init(layers: [TopographicRidgeLayer], dayAnchors: [Point2D], peakIndex: Int?, peakValue: Double, maxValue: Double) {
        self.layers = layers; self.dayAnchors = dayAnchors; self.peakIndex = peakIndex; self.peakValue = peakValue; self.maxValue = maxValue
    }
}
public struct BoreholeSlice: Identifiable, Equatable, Sendable {
    public let id: String, fraction: Double, yStart: Double, yEnd: Double
    public var midY: Double { (yStart + yEnd) * 0.5 }
    public init(id: String, fraction: Double, yStart: Double, yEnd: Double) {
        self.id = id; self.fraction = fraction; self.yStart = yStart; self.yEnd = yEnd
    }
}
public enum TokenChannel: Int, CaseIterable, Codable, Sendable { case cacheRead, input, output, cacheWrite }
public struct FlowNode: Identifiable, Equatable, Sendable {
    public let id: String, label: String, value: Int, y0: Double, y1: Double
    public var midY: Double { (y0 + y1) * 0.5 }
    public init(id: String, label: String, value: Int, y0: Double, y1: Double) {
        self.id = id; self.label = label; self.value = value; self.y0 = y0; self.y1 = y1
    }
}
public struct FlowLink: Identifiable, Equatable, Sendable {
    public let modelId: String, channel: TokenChannel, value: Int, srcY0: Double, srcY1: Double, dstY0: Double, dstY1: Double
    public var id: String { "\(modelId)->\(channel.rawValue)" }
    public init(modelId: String, channel: TokenChannel, value: Int, srcY0: Double, srcY1: Double, dstY0: Double, dstY1: Double) {
        self.modelId = modelId; self.channel = channel; self.value = value
        self.srcY0 = srcY0; self.srcY1 = srcY1; self.dstY0 = dstY0; self.dstY1 = dstY1
    }
}
public struct SplitBarSegmentLayout: Equatable, Sendable {
    public let index: Int
    public let x: Double
    public let width: Double
    public init(index: Int, x: Double, width: Double) {
        self.index = index
        self.x = x
        self.width = width
    }
}
public struct TokenFlowCacheSignature: Hashable, Equatable, Sendable {
    public let ints: [Int]
    public let strings: [String]
    public init(ints: [Int], strings: [String]) {
        self.ints = ints
        self.strings = strings
    }
}
public struct TokenFlowLayout: Equatable, Sendable {
    public let leftNodes: [FlowNode], rightNodes: [FlowNode], links: [FlowLink], totalTokens: Int
    public init(leftNodes: [FlowNode], rightNodes: [FlowNode], links: [FlowLink], totalTokens: Int) {
        self.leftNodes = leftNodes; self.rightNodes = rightNodes; self.links = links; self.totalTokens = totalTokens
    }
}
public struct PolarArc: Equatable, Sendable {
    public let dayIndex: Int, dayKey: String, startAngle: Double, endAngle: Double, interval: ActiveInterval, inMonth: Bool
    public init(dayIndex: Int, dayKey: String, startAngle: Double, endAngle: Double, interval: ActiveInterval, inMonth: Bool) {
        self.dayIndex = dayIndex; self.dayKey = dayKey; self.startAngle = startAngle
        self.endAngle = endAngle; self.interval = interval; self.inMonth = inMonth
    }
}
public struct MonthDiurnalProfile: Equatable, Sendable {
    public let bins: [Double], maxBinHours: Double, peakWindowStartBin: Int?, peakWindowEndBin: Int?
    public init(bins: [Double], maxBinHours: Double, peakWindowStartBin: Int?, peakWindowEndBin: Int?) {
        self.bins = bins; self.maxBinHours = maxBinHours; self.peakWindowStartBin = peakWindowStartBin; self.peakWindowEndBin = peakWindowEndBin
    }
}
public struct ContourLevel: Equatable, Sendable {
    public let level: Int, thresholdHours: Double, segments: [Segment2D]
    public init(level: Int, thresholdHours: Double, segments: [Segment2D]) {
        self.level = level; self.thresholdHours = thresholdHours; self.segments = segments
    }
}
public struct ContourPeak: Equatable, Sendable {
    public let x: Double, y: Double, hours: Double, dayKey: String
    public init(x: Double, y: Double, hours: Double, dayKey: String) { self.x = x; self.y = y; self.hours = hours; self.dayKey = dayKey }
}
public struct ContourFieldResult: Equatable, Sendable {
    public let levels: [ContourLevel], peaks: [ContourPeak], maxHours: Double, cutoffNormX: Double?
    public init(levels: [ContourLevel], peaks: [ContourPeak], maxHours: Double, cutoffNormX: Double? = nil) {
        self.levels = levels; self.peaks = peaks; self.maxHours = maxHours; self.cutoffNormX = cutoffNormX
    }
}
public struct OrbitalGaugeAngles: Equatable, Sendable {
    public let startAngle: Double, endAngle: Double, remainingEndAngle: Double, paceAngle: Double?, isDeficit: Bool
    public init(startAngle: Double, endAngle: Double, remainingEndAngle: Double, paceAngle: Double?, isDeficit: Bool) {
        self.startAngle = startAngle; self.endAngle = endAngle; self.remainingEndAngle = remainingEndAngle
        self.paceAngle = paceAngle; self.isDeficit = isDeficit
    }
}
public struct RadarHub: Identifiable, Equatable, Sendable {
    public let id: String, label: String, pos: Point2D
    public init(id: String, label: String, pos: Point2D) { self.id = id; self.label = label; self.pos = pos }
}
public struct RadarNode: Identifiable, Equatable, Sendable {
    public let id: String, session: SessionInfo, workspaceLabel: String, surfaceCode: String?, hubPos: Point2D, pos: Point2D, parentNodePos: Point2D?
    public let sessionKey: SessionKey
    public let parentSessionKey: SessionKey?
    public let delegationKey: DelegationKey?
    public init(
        id: String,
        session: SessionInfo,
        workspaceLabel: String,
        surfaceCode: String?,
        hubPos: Point2D,
        pos: Point2D,
        parentNodePos: Point2D?,
        sessionKey: SessionKey? = nil,
        parentSessionKey: SessionKey? = nil,
        delegationKey: DelegationKey? = nil,
        preserveExplicitNilParent: Bool = false
    ) {
        self.id = id; self.session = session; self.workspaceLabel = workspaceLabel; self.surfaceCode = surfaceCode
        self.hubPos = hubPos; self.pos = pos; self.parentNodePos = parentNodePos
        self.sessionKey = sessionKey ?? session.sessionKey
        let resolvedParent: SessionKey? = preserveExplicitNilParent ? parentSessionKey : (parentSessionKey ?? session.parentSessionKey)
        self.parentSessionKey = resolvedParent
        self.delegationKey = delegationKey ?? (resolvedParent != nil ? session.delegationJobId.map {
            DelegationKey(childSource: session.source, jobId: $0, round: session.delegationRound ?? 1)
        } : nil)
    }
}
public struct SessionRadarLayout: Equatable, Sendable {
    public let hubs: [RadarHub], nodes: [RadarNode]
    public init(hubs: [RadarHub], nodes: [RadarNode]) { self.hubs = hubs; self.nodes = nodes }
}

// MARK: - Pure Math Engine

public enum InstrumentMath {
    private struct InterpWeight: Sendable { let i0: Int, i1: Int, w0: Double, w1: Double }
    private static func makeWeights(src: Int, dst: Int) -> [InterpWeight] {
        let maxS = Double(src - 1)
        return (0..<dst).map { i in
            let f = min(maxS, max(0.0, ((Double(i) + 0.5) / Double(dst)) * Double(src) - 0.5))
            let i0 = min(src - 1, Int(floor(f))), i1 = min(src - 1, i0 + 1), t = f - Double(i0)
            return InterpWeight(i0: i0, i1: i1, w0: 1.0 - t, w1: t)
        }
    }
    private static let contourX53 = makeWeights(src: 53, dst: 106)
    private static let contourX54 = makeWeights(src: 54, dst: 108)
    private static let contourY27 = makeWeights(src: 7, dst: 27)
    private static let monthDOYNormal = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    private static let monthDOYLeap   = [0, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335]

    // MARK: 1a. Topographic Ridgeline (Monotone Cubic Hermite Spline)

    public static func normalizedDayX(day: Int, daysInMonth: Int) -> Double {
        daysInMonth > 1 ? Double(min(max(1, day), daysInMonth) - 1) / Double(daysInMonth - 1) : 0.5
    }

    public static func nearestDay(normalizedX: Double, daysInMonth: Int) -> Int {
        guard daysInMonth > 1 else { return 1 }
        let cx = normalizedX.isFinite ? min(1.0, max(0.0, normalizedX)) : 0.0
        return min(max(1, Int((cx * Double(daysInMonth - 1)).rounded()) + 1), daysInMonth)
    }

    public struct MagneticDaySnapResult: Equatable, Sendable {
        public let snappedDay: Int
        public let snappedNormalizedX: Double
        public let isLockedToNode: Bool
        public let blendToNeighbor: Double
    }

    /// Keep the day discrete while easing the reticle a fraction of a step toward its neighbor.
    public static func magneticSnapDayPosition(
        normalizedX: Double,
        daysInMonth: Int,
        deadzoneRatio: Double = 0.34,
        maxTransitionPullRatio: Double = 0.22
    ) -> MagneticDaySnapResult {
        guard daysInMonth > 1, normalizedX.isFinite else {
            return .init(snappedDay: 1, snappedNormalizedX: 0, isLockedToNode: true, blendToNeighbor: 0)
        }
        let nx = min(1, max(0, normalizedX))
        let step = 1.0 / Double(daysInMonth - 1)
        let day = nearestDay(normalizedX: nx, daysInMonth: daysInMonth)
        let center = normalizedDayX(day: day, daysInMonth: daysInMonth)
        let u = min(0.5, max(-0.5, (nx - center) / step))
        let deadzone = deadzoneRatio.isFinite ? min(0.5, max(0, deadzoneRatio)) : 0.34
        // Compare in plot coordinates so exact center ± deadzone * step survives roundoff.
        if abs(u) <= deadzone || (nx >= center - deadzone * step && nx <= center + deadzone * step) {
            return .init(snappedDay: day, snappedNormalizedX: center, isLockedToNode: true, blendToNeighbor: 0)
        }
        let pull = maxTransitionPullRatio.isFinite ? min(0.5, max(0, maxTransitionPullRatio)) : 0.22
        let t = max(0, abs(u) - deadzone) / max(1e-6, 0.5 - deadzone)
        let ease = t * t * (3 - 2 * t)
        let x = center + (u < 0 ? -1 : 1) * ease * pull * step
        return .init(snappedDay: day, snappedNormalizedX: min(1, max(0, x)), isLockedToNode: false, blendToNeighbor: ease)
    }

    public static func buildTopographicRidges(dailyValues: [Double], layerCount: Int = 6, samplesPerDay: Int = 4) -> TopographicRidgeResult {
        let n = dailyValues.count
        guard n > 0, layerCount >= 1 else { return TopographicRidgeResult(layers: [], dayAnchors: [], peakIndex: nil, peakValue: 0, maxValue: 0) }
        var maxIdx: Int? = nil, maxVal = 0.0
        for i in 0..<n { let v = dailyValues[i]; if v.isFinite && v > maxVal { maxVal = v; maxIdx = i } }
        guard maxVal > 0 else { return TopographicRidgeResult(layers: [], dayAnchors: [], peakIndex: nil, peakValue: 0, maxValue: 0) }
        let invSpan = n > 1 ? 1.0 / Double(n - 1) : 0.0
        var anchors: [Point2D] = []
        anchors.reserveCapacity(n)
        for i in 0..<n {
            let raw = dailyValues[i]
            anchors.append(Point2D(x: n > 1 ? Double(i) * invSpan : 0.5, y: (raw.isFinite && raw > 0.0) ? min(1.0, raw / maxVal) : 0.0))
        }
        let base = sampleMonotoneHermite(anchors: anchors, samplesPerSegment: max(2, samplesPerDay))
        let step = layerCount > 1 ? 0.82 / Double(layerCount - 1) : 0.0
        let layers = (0..<layerCount).map { li -> TopographicRidgeLayer in
            let factor = layerCount == 1 ? 1.0 : max(0.14, 1.0 - Double(li) * step)
            let pts = factor == 1.0 ? base : base.map { Point2D(x: $0.x, y: min(1.0, max(0.0, $0.y * factor))) }
            return TopographicRidgeLayer(level: li, factor: factor, points: pts)
        }
        return TopographicRidgeResult(layers: layers, dayAnchors: anchors, peakIndex: maxIdx, peakValue: maxVal, maxValue: maxVal)
    }

    private static func sampleMonotoneHermite(anchors: [Point2D], samplesPerSegment: Int) -> [Point2D] {
        let n = anchors.count
        if n == 1 { return [Point2D(x: 0.0, y: anchors[0].y), anchors[0], Point2D(x: 1.0, y: anchors[0].y)] }
        let secOff = 0, tanOff = n - 1, basOff = 2 * n - 1
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: basOff + samplesPerSegment * 5) { buf in
            for i in 0..<(n - 1) {
                let dx = anchors[i + 1].x - anchors[i].x
                buf[secOff + i] = dx > 1e-9 ? (anchors[i + 1].y - anchors[i].y) / dx : 0
            }
            buf[tanOff] = buf[secOff]; buf[tanOff + n - 1] = buf[secOff + n - 2]
            for i in 1..<(n - 1) {
                let s0 = buf[secOff + i - 1], s1 = buf[secOff + i]
                buf[tanOff + i] = (s0 * s1 <= 0) ? 0 : (s0 + s1) * 0.5
            }
            for i in 0..<(n - 1) {
                let s = buf[secOff + i]
                if abs(s) < 1e-9 { buf[tanOff + i] = 0; buf[tanOff + i + 1] = 0 }
                else {
                    let a = buf[tanOff + i] / s, b = buf[tanOff + i + 1] / s, mag = a * a + b * b
                    if mag > 9.0 { let sc = 3.0 / sqrt(mag); buf[tanOff + i] = sc * a * s; buf[tanOff + i + 1] = sc * b * s }
                }
            }
            let invS = 1.0 / Double(samplesPerSegment)
            for s in 0..<samplesPerSegment {
                let t = Double(s) * invS, t2 = t * t, t3 = t2 * t, o = basOff + s * 5
                buf[o] = t; buf[o + 1] = 2 * t3 - 3 * t2 + 1; buf[o + 2] = t3 - 2 * t2 + t; buf[o + 3] = -2 * t3 + 3 * t2; buf[o + 4] = t3 - t2
            }
            var out: [Point2D] = []
            out.reserveCapacity((n - 1) * samplesPerSegment + 1)
            for i in 0..<(n - 1) {
                let p0 = anchors[i], p1 = anchors[i + 1], h = p1.x - p0.x
                let m0 = h * buf[tanOff + i], m1 = h * buf[tanOff + i + 1]
                for s in 0..<samplesPerSegment {
                    let o = basOff + s * 5
                    let y = buf[o + 1] * p0.y + buf[o + 2] * m0 + buf[o + 3] * p1.y + buf[o + 4] * m1
                    out.append(Point2D(x: p0.x + buf[o] * h, y: min(1.0, max(0.0, y))))
                }
            }
            out.append(anchors[n - 1])
            return out
        }
    }

    // MARK: 1b. Stratigraphic Borehole (LIVE-BUG-002 safe)

    public static func buildBoreholeSlices(items: [(id: String, value: Double)], minSliceFraction: Double = 0.06) -> [BoreholeSlice] {
        var pos = items.filter { $0.value.isFinite && $0.value > 0 }
        var total = pos.reduce(0.0) { $0 + $1.value }
        guard !pos.isEmpty, total.isFinite, total > 0 else { return [] }
        let safeMin = minSliceFraction.isFinite ? max(0.0, minSliceFraction) : 0.06
        var cMin = min(safeMin, 0.85 / Double(pos.count)), rem = max(0.0, 1.0 - Double(pos.count) * cMin)
        if cMin < 1e-12 {
            let vis = pos.filter { cMin + ($0.value / total) * rem >= 1e-12 }
            guard !vis.isEmpty else { return [] }
            if vis.count != pos.count {
                pos = vis; total = pos.reduce(0.0) { $0 + $1.value }
                guard total.isFinite, total > 0 else { return [] }
                cMin = min(safeMin, 0.85 / Double(pos.count)); rem = max(0.0, 1.0 - Double(pos.count) * cMin)
            }
        }
        var cursor = 0.0, slices: [BoreholeSlice] = []
        slices.reserveCapacity(pos.count)
        for i in 0..<pos.count {
            let frac = pos[i].value / total
            let yEnd = (i == pos.count - 1) ? 1.0 : min(1.0, cursor + cMin + frac * rem)
            slices.append(BoreholeSlice(id: pos[i].id, fraction: frac, yStart: cursor, yEnd: yEnd))
            cursor = yEnd
        }
        return slices
    }

    // MARK: 1c. Canonical Chart Cache Key Helpers & Proportional Split Bar Allocator (P1-02 / P1-06)

    /// Canonicalizes a non-negative chart scalar into a collision-free `UInt64` bit pattern:
    /// `-0.0`, negative, and non-finite inputs normalize to `0`, while every distinct positive
    /// finite `Double` (including sub-millidollar `$0.0001` vs `$0.0004`) maps uniquely.
    @inline(__always)
    public static func canonicalPositiveDoubleBits(_ value: Double) -> UInt64 {
        guard value.isFinite, value > 0.0 else { return 0 }
        return value.bitPattern
    }

    /// Maps a series of chart scalars to collision-free canonical `UInt64` bit patterns.
    public static func canonicalPositiveDoubleBitsSeries(_ values: [Double]) -> [UInt64] {
        values.map(canonicalPositiveDoubleBits)
    }

    /// Appends the low/high 32-bit halves of `canonicalPositiveDoubleBits(value)` into an integer cache key buffer.
    @inline(__always)
    public static func appendCanonicalDoubleBits(_ value: Double, into ints: inout [Int]) {
        let bits = canonicalPositiveDoubleBits(value)
        ints.append(Int(truncatingIfNeeded: bits & 0xFFFF_FFFF))
        ints.append(Int(truncatingIfNeeded: (bits >> 32) & 0xFFFF_FFFF))
    }

    /// Allocates horizontal widths for every positive finite value inside `totalWidth`, reserving
    /// `minSegmentWidth` for EVERY positive segment FIRST before distributing remaining width
    /// proportionally so extreme ratios (e.g. `1 / 9998 / 1`) never collapse the final segment to 0.
    public static func allocateSplitBarSegments(
        values: [Double],
        totalWidth: Double,
        gap: Double = 1.5,
        minSegmentWidth: Double = 2.0
    ) -> [SplitBarSegmentLayout] {
        let active: [(index: Int, value: Double)] = values.enumerated().compactMap { offset, v in
            (v.isFinite && v > 0.0) ? (offset, v) : nil
        }
        guard !active.isEmpty, totalWidth.isFinite, totalWidth > 0.0 else { return [] }
        let n = active.count
        let safeGap: Double = (gap.isFinite && gap > 0.0 && n > 1)
            ? min(gap, (totalWidth * 0.25) / Double(n - 1))
            : 0.0
        let totalGap = safeGap * Double(max(0, n - 1))
        let usable = max(0.0, totalWidth - totalGap)
        guard usable > 0.0 else { return [] }
        let sum = active.reduce(0.0) { $0 + $1.value }
        guard sum.isFinite, sum > 0.0 else { return [] }
        let reqMin = (minSegmentWidth.isFinite && minSegmentWidth > 0.0) ? minSegmentWidth : 0.0
        let effectiveMin = min(reqMin, usable / Double(n))
        let flex = max(0.0, usable - effectiveMin * Double(n))

        var out: [SplitBarSegmentLayout] = []
        out.reserveCapacity(n)
        var cursor = 0.0
        var remainingUsable = usable
        for i in 0..<n {
            let isLast = (i == n - 1)
            let w: Double
            if isLast {
                w = max(0.0, remainingUsable)
            } else {
                let raw = effectiveMin + flex * (active[i].value / sum)
                let maxAllowed = max(effectiveMin, remainingUsable - effectiveMin * Double(n - 1 - i))
                w = min(maxAllowed, max(effectiveMin, raw))
            }
            out.append(SplitBarSegmentLayout(index: active[i].index, x: cursor, width: w))
            cursor += w + safeGap
            remainingUsable = max(0.0, remainingUsable - w)
        }
        return out
    }

    /// Collision-free cache key signature for `TokenFlowLayout`: binds every ordered link's
    /// exact `(modelId, channel)` endpoint AND value so swapping two rows' channels with identical
    /// row/column totals and non-zero multiset ALWAYS yields a distinct signature.
    public static func tokenFlowCacheSignature(
        layout: TokenFlowLayout,
        styleRevision: Int,
        leftSourceMasks: [Int],
        dominantLinkId: String?
    ) -> TokenFlowCacheSignature {
        var ints: [Int] = [
            styleRevision,
            layout.leftNodes.count,
            layout.rightNodes.count,
            layout.links.count,
            layout.totalTokens,
        ]
        ints.reserveCapacity(5 + layout.leftNodes.count * 2 + layout.rightNodes.count + layout.links.count * 2)
        for (idx, n) in layout.leftNodes.enumerated() {
            ints.append(n.value)
            ints.append(idx < leftSourceMasks.count ? leftSourceMasks[idx] : 0)
        }
        for n in layout.rightNodes {
            ints.append(n.value)
        }
        for l in layout.links {
            ints.append(l.channel.rawValue)
            ints.append(l.value)
        }
        var strings: [String] = []
        strings.reserveCapacity(layout.leftNodes.count + layout.rightNodes.count + 1 + layout.links.count)
        strings.append(contentsOf: layout.leftNodes.map(\.id))
        strings.append(contentsOf: layout.rightNodes.map(\.id))
        strings.append(dominantLinkId ?? "")
        strings.append(contentsOf: layout.links.map(\.id))
        return TokenFlowCacheSignature(ints: ints, strings: strings)
    }

    // MARK: 2a. Folded Token Flow (CE-05 & P1-05 conserved tail rollup safe)

    @inline(__always)
    private static func channelValue(_ m: ModelUsage, _ ch: TokenChannel) -> Int {
        switch ch { case .cacheRead: return max(0, m.cacheRead); case .input: return max(0, m.inputTokens); case .output: return max(0, m.outputTokens); case .cacheWrite: return max(0, m.cacheWrite) }
    }

    /// Returns display-capped model entries for Folded Token Flow, conserving 100% of positive
    /// model tokens by rolling any tail beyond `maxModels` into a synthetic `"other_strata"` bucket.
    public static func tokenFlowDisplayEntries(models: [ModelUsage], maxModels: Int = 6) -> [DisplayModelEntry] {
        let positive = models.filter { $0.totalTokens > 0 }.sorted {
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            return $0.id < $1.id
        }
        guard !positive.isEmpty else { return [] }
        let limit = max(1, maxModels)
        if positive.count <= limit {
            return positive.map { DisplayModelEntry(usage: $0, focusTarget: .single($0.id)) }
        }
        if limit == 1 {
            let existingLower = Set(positive.map { $0.id.lowercased() })
            var syntheticId = ModelFocusTarget.aggregatedTailPrefix
            if existingLower.contains(syntheticId) {
                var suffix = 2
                while existingLower.contains("\(ModelFocusTarget.aggregatedTailPrefix)_\(suffix)") { suffix += 1 }
                syntheticId = "\(ModelFocusTarget.aggregatedTailPrefix)_\(suffix)"
            }
            let rolled = ModelUsage(
                id: syntheticId,
                name: "Other",
                cost: positive.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) },
                messages: positive.reduce(0) { $0 + max(0, $1.messages) },
                inputTokens: positive.reduce(0) { $0 + max(0, $1.inputTokens) },
                outputTokens: positive.reduce(0) { $0 + max(0, $1.outputTokens) },
                cacheRead: positive.reduce(0) { $0 + max(0, $1.cacheRead) },
                cacheWrite: positive.reduce(0) { $0 + max(0, $1.cacheWrite) }
            )
            let target = ModelFocusTarget(
                rowId: syntheticId,
                memberIds: Set(positive.map { $0.id.lowercased() }),
                isAggregated: true,
                shortCode: ModelClass.other.shortCode
            )
            return [DisplayModelEntry(usage: rolled, focusTarget: target)]
        }
        return capDisplayModels(positive, maxRows: limit, byCost: false)
    }

    /// Reconciles an active `ModelFocusTarget` against refreshed row targets.
    /// If the hovered row ID still exists (for example synthetic `"other_strata"` after a 5th/6th rank swap),
    /// returns the updated target with the fresh `memberIds` set instead of keeping stale members;
    /// if the row disappeared, falls back to `fallbackRowId` (when still valid) or `nil`.
    public static func reconcileFocusedTarget(
        _ current: ModelFocusTarget?,
        validTargets: [ModelFocusTarget],
        fallbackRowId: String? = nil
    ) -> ModelFocusTarget? {
        guard let cur = current else { return nil }
        let map = Dictionary(validTargets.map { ($0.rowId, $0) }, uniquingKeysWith: { _, l in l })
        if let updated = map[cur.rowId] {
            return updated
        }
        return fallbackRowId.flatMap { map[$0] }
    }

    public static func buildTokenFlowLayout(models: [ModelUsage], maxModels: Int = 6, nodeGap: Double = 0.036) -> TokenFlowLayout {
        let displayEntries = tokenFlowDisplayEntries(models: models, maxModels: maxModels)
        let kept = displayEntries.map(\.usage)
        let mCount = kept.count, total = kept.reduce(0) { $0 + $1.totalTokens }
        guard mCount > 0, total > 0 else { return TokenFlowLayout(leftNodes: [], rightNodes: [], links: [], totalTokens: 0) }
        let leftSpans = allocateSpans(values: kept.map(\.totalTokens), minSpan: 0.055, gap: nodeGap)
        let leftNodes = (0..<mCount).map { i -> FlowNode in
            let m = kept[i]
            let code = displayEntries[i].focusTarget.shortCode
            return FlowNode(id: m.id, label: code, value: m.totalTokens, y0: leftSpans[i].y0, y1: leftSpans[i].y1)
        }
        let activeCh = TokenChannel.allCases.compactMap { ch -> (TokenChannel, Int)? in
            let s = kept.reduce(0) { $0 + channelValue($1, ch) }
            return s > 0 ? (ch, s) : nil
        }
        let cCount = activeCh.count, tags = ["CR", "IN", "OUT", "CW"]
        let rightSpans = allocateSpans(values: activeCh.map(\.1), minSpan: 0.065, gap: max(nodeGap, 0.045))
        let rightNodes = (0..<cCount).map { i in
            FlowNode(id: "ch_\(activeCh[i].0.rawValue)", label: tags[activeCh[i].0.rawValue], value: activeCh[i].1, y0: rightSpans[i].y0, y1: rightSpans[i].y1)
        }
        let nCells = mCount * cCount
        let links: [FlowLink] = withUnsafeTemporaryAllocation(of: Int.self, capacity: max(1, nCells)) { vals in
            withUnsafeTemporaryAllocation(of: Double.self, capacity: max(1, nCells * 4)) { g in
                let s0 = 0, s1 = nCells, d0 = nCells * 2, d1 = nCells * 3
                for mi in 0..<mCount {
                    var sum = 0
                    for ci in 0..<cCount { let v = channelValue(kept[mi], activeCh[ci].0); vals[mi * cCount + ci] = v; sum += v }
                    let inv = 1.0 / Double(max(1, sum)), height = leftNodes[mi].y1 - leftNodes[mi].y0
                    var cur = leftNodes[mi].y0
                    for ci in 0..<cCount {
                        let idx = mi * cCount + ci, v = vals[idx]; guard v > 0 else { continue }
                        let h = height * (Double(v) * inv); g[s0 + idx] = cur; g[s1 + idx] = cur + h; cur += h
                    }
                }
                for ci in 0..<cCount {
                    let inv = 1.0 / Double(max(1, activeCh[ci].1)), height = rightNodes[ci].y1 - rightNodes[ci].y0
                    var cur = rightNodes[ci].y0
                    for mi in 0..<mCount {
                        let idx = mi * cCount + ci, v = vals[idx]; guard v > 0 else { continue }
                        let h = height * (Double(v) * inv); g[d0 + idx] = cur; g[d1 + idx] = cur + h; cur += h
                    }
                }
                var out: [FlowLink] = []; out.reserveCapacity(nCells)
                for mi in 0..<mCount {
                    for ci in 0..<cCount {
                        let idx = mi * cCount + ci, v = vals[idx]; guard v > 0 else { continue }
                        out.append(FlowLink(modelId: kept[mi].id, channel: activeCh[ci].0, value: v,
                                            srcY0: g[s0 + idx], srcY1: g[s1 + idx], dstY0: g[d0 + idx], dstY1: g[d1 + idx]))
                    }
                }
                return out
            }
        }
        return TokenFlowLayout(leftNodes: leftNodes, rightNodes: rightNodes, links: links, totalTokens: total)
    }

    private static func allocateSpans(values: [Int], minSpan: Double, gap: Double) -> [(y0: Double, y1: Double)] {
        let count = values.count
        guard count > 0 else { return [] }
        if count == 1 { return [(0.0, 1.0)] }
        let safeGap = min(gap.isFinite ? max(0.0, gap) : 0.0, 0.75 / Double(count - 1))
        let usable = max(0.25, 1.0 - safeGap * Double(count - 1))
        let effMin = min(minSpan.isFinite ? max(0.0, minSpan) : 0.0, (usable * 0.85) / Double(count))
        let rem = max(0.0, usable - Double(count) * effMin), invSum = 1.0 / Double(max(1, values.reduce(0, +)))
        var spans: [(Double, Double)] = [], cur = 0.0
        spans.reserveCapacity(count)
        for i in 0..<count {
            let y1 = (i == count - 1) ? 1.0 : min(1.0, cur + effMin + rem * (Double(max(0, values[i])) * invSum))
            spans.append((cur, y1)); cur = y1 + safeGap
        }
        return spans
    }

    // MARK: 2b & 3a. Density Quantizer & 24h Polar Chronometer

    public static func densityLevel(value: Double, maxValue: Double) -> Int {
        guard value.isFinite, maxValue.isFinite, value > 0, maxValue > 0 else { return 0 }
        let raw = value / maxValue
        return raw.isFinite ? 1 + min(4, Int(floor(min(1.0, max(0.0, raw)) * 4.999))) : 0
    }

    public static func polarAngle(secondsOfDay: Int) -> Double {
        -Double.pi * 0.5 + Double(min(max(secondsOfDay, 0), 86_400)) * (2.0 * Double.pi / 86_400.0)
    }

    public static func buildPolarWeekArcs(dayKeys: [String], days: [String: DayTimeUsage], monthPrefix: String, minAngularSeconds: Int = 420) -> [PolarArc] {
        var out: [PolarArc] = []
        let minDelta = Double(max(60, minAngularSeconds)) * (2.0 * Double.pi / 86_400.0)
        for (idx, key) in dayKeys.enumerated() {
            guard let day = days[key], !day.intervals.isEmpty else { continue }
            let inMonth = key.hasPrefix(monthPrefix)
            for iv in day.intervals {
                let s = polarAngle(secondsOfDay: iv.startSec)
                out.append(PolarArc(dayIndex: idx, dayKey: key, startAngle: s, endAngle: max(s + minDelta, polarAngle(secondsOfDay: iv.endSec)), interval: iv, inMonth: inMonth))
            }
        }
        return out
    }

    public static func peakPolarArc(in arcs: [PolarArc]) -> PolarArc? {
        arcs.filter { $0.interval.durationSeconds > 0 }.max { $0.interval.durationSeconds < $1.interval.durationSeconds }
    }

    public static func polarRingRadius(dayIndex: Int, outerRadius: Double, ringStep: Double, weekendGap: Double = 0.0) -> Double {
        let base = (outerRadius.isFinite ? outerRadius : 0.0) - Double(dayIndex) * (ringStep.isFinite ? ringStep : 0.0)
        return dayIndex >= 5 ? base - (weekendGap.isFinite ? weekendGap : 0.0) : base
    }

    public static func hitTestPolarArc(dx: Double, dy: Double, outerRadius: Double, ringStep: Double, ringCount: Int, weekendGap: Double = 0.0, arcs: [PolarArc]) -> PolarArc? {
        guard dx.isFinite, dy.isFinite, outerRadius.isFinite, ringStep.isFinite, weekendGap.isFinite, ringCount > 0, ringStep > 0 else { return nil }
        let r = hypot(dx, dy), tolR = ringStep * 0.55
        var ring: Int? = nil, best = Double.greatestFiniteMagnitude
        for idx in 0..<ringCount {
            let d = abs(r - polarRingRadius(dayIndex: idx, outerRadius: outerRadius, ringStep: ringStep, weekendGap: weekendGap))
            if d <= tolR && d < best { best = d; ring = idx }
        }
        guard let ringIdx = ring else { return nil }
        var ang = atan2(dy, dx); if ang < -Double.pi * 0.5 { ang += 2.0 * Double.pi }
        let wrapped = ang + 2.0 * Double.pi, tol = 0.035
        return arcs.first { a in a.dayIndex == ringIdx && ((ang >= a.startAngle - tol && ang <= a.endAngle + tol) || (wrapped >= a.startAngle - tol && wrapped <= a.endAngle + tol)) }
    }

    // MARK: 3b. Month 24H Diurnal Profile

    @inline(__always)
    private static func fillDayDiurnalBins(intervals: [ActiveInterval], binCount: Int, binSec: Double, invBinSec: Double, cap: Double, into bins: UnsafeMutableBufferPointer<Double>) {
        let inv3600 = 1.0 / 3600.0
        for iv in intervals where iv.endSec > iv.startSec {
            let s = max(0.0, min(86_400.0, Double(iv.startSec))), e = max(s, min(86_400.0, Double(iv.endSec)))
            guard e > s else { continue }
            let first = max(0, min(binCount - 1, Int(floor(s * invBinSec)))), last = max(first, min(binCount - 1, Int(ceil(e * invBinSec)) - 1))
            for b in first...last {
                let bs = Double(b) * binSec, ov = min(e, bs + binSec) - max(s, bs)
                if ov > 0 { bins[b] = min(cap, bins[b] + ov * inv3600) }
            }
        }
    }

    public static func buildDayDiurnalBins(intervals: [ActiveInterval], binCount: Int = 48) -> [Double] {
        guard binCount > 0 else { return [] }
        var bins = [Double](repeating: 0.0, count: binCount)
        bins.withUnsafeMutableBufferPointer {
            fillDayDiurnalBins(intervals: intervals, binCount: binCount, binSec: 86_400.0 / Double(binCount),
                               invBinSec: Double(binCount) / 86_400.0, cap: 24.0 / Double(binCount), into: $0)
        }
        return bins
    }

    public static func buildMonthDiurnalProfile(days: [String: DayTimeUsage], year: Int, month: Int, binCount: Int = 48, peakWindowBins: Int = 4) -> MonthDiurnalProfile {
        guard binCount > 0 else { return MonthDiurnalProfile(bins: [], maxBinHours: 0, peakWindowStartBin: nil, peakWindowEndBin: nil) }
        guard year >= 1, (1...12).contains(month) else {
            return MonthDiurnalProfile(bins: [Double](repeating: 0.0, count: binCount), maxBinHours: 0, peakWindowStartBin: nil, peakWindowEndBin: nil)
        }
        let monthPrefix = AppDate.formatMonthKey(year: year, month: month) + "-"
        var bins = [Double](repeating: 0.0, count: binCount)
        let binSec = 86_400.0 / Double(binCount), invBinSec = Double(binCount) / 86_400.0, cap = 24.0 / Double(binCount)
        withUnsafeTemporaryAllocation(of: Double.self, capacity: binCount) { scratch in
            for (key, usage) in days where !usage.intervals.isEmpty && key.hasPrefix(monthPrefix) {
                scratch.initialize(repeating: 0.0)
                fillDayDiurnalBins(intervals: usage.intervals, binCount: binCount, binSec: binSec, invBinSec: invBinSec, cap: cap, into: scratch)
                for b in 0..<binCount { bins[b] += scratch[b] }
            }
        }
        let maxH = bins.max() ?? 0.0
        guard maxH > 0, peakWindowBins > 0, binCount >= peakWindowBins else {
            return MonthDiurnalProfile(bins: bins, maxBinHours: maxH, peakWindowStartBin: nil, peakWindowEndBin: nil)
        }
        var win = bins.prefix(peakWindowBins).reduce(0.0, +), bestStart = 0, bestSum = win
        if binCount > peakWindowBins {
            for start in 1...(binCount - peakWindowBins) {
                win += bins[start + peakWindowBins - 1] - bins[start - 1]
                if win > bestSum + 1e-12 { bestSum = win; bestStart = start }
            }
        }
        return MonthDiurnalProfile(bins: bins, maxBinHours: maxH, peakWindowStartBin: bestStart, peakWindowEndBin: bestStart + peakWindowBins)
    }

    // MARK: 3c. Year Marching-Squares Isoline Field (CE-01 & CE-06 safe)

    public static func yearMonthlyHours(days: [String: Int], year: Int) -> [Double] {
        guard year >= 1 else { return [Double](repeating: 0.0, count: 12) }
        var secs = [Int](repeating: 0, count: 12)
        let fast = (1...9999).contains(year)
        for (key, sec) in days where sec > 0 {
            if fast, let c = AppDate.parseDayKeyComponents(key, minYear: year, maxYear: year) { secs[c.month &- 1] &+= sec; continue }
            let p = key.split(separator: "-")
            if p.count == 3, let y = Int(p[0]), y == year, let mo = Int(p[1]), (1...12).contains(mo),
               let d = Int(p[2]), d >= 1, d <= AppDate.gregorianDaysInMonth(year: year, month: mo) { secs[mo &- 1] &+= sec }
        }
        return secs.map { Double($0) / 3600.0 }
    }

    public static func buildYearContourField(days: [String: Int], year: Int, levelCount: Int = 5, cutoffDayKey: String? = nil) -> ContourFieldResult {
        guard year >= 1, levelCount >= 1 else { return ContourFieldResult(levels: [], peaks: [], maxHours: 0) }
        let rowsRaw = 7, isLeap = (year & 3 == 0 && year % 100 != 0) || year % 400 == 0
        let monthDOY = isLeap ? monthDOYLeap : monthDOYNormal
        let jan1Day = AppDate.daysFromCivil(year: year, month: 1, day: 1), jan1Off = AppDate.daysFromMonday(civilDays: jan1Day)
        let dec31DOY = isLeap ? 365 : 364, colsRaw = max(53, ((dec31DOY &+ jan1Off) / 7) &+ 1)

        var cutoffPos: (col: Int, row: Int)? = nil, activeCutoffDOY = dec31DOY
        if let rawCut = cutoffDayKey, let cc = AppDate.parseDayKeyComponents(rawCut, minYear: year, maxYear: year) {
            let cutDOY = monthDOY[cc.month &- 1] &+ cc.day &- 1, off = cutDOY &+ jan1Off, c = off / 7
            if c < colsRaw && (c < colsRaw - 1 || cutDOY < dec31DOY) { cutoffPos = (c, off % 7); activeCutoffDOY = cutDOY }
        }
        let cutoffNormX = cutoffPos.map { min(1.0, max(0.0, Double($0.col + 1) / Double(colsRaw))) }
        let innerCols = colsRaw * 2, extraRight = cutoffPos != nil ? 12 : 0, extInner = innerCols + extraRight
        let innerRows = 27, cols = extInner + 2, rows = innerRows + 2
        let rawCount = rowsRaw * colsRaw, gridSize = rows * cols

        // Single stack temporary allocation for [rawGrid | fieldA | fieldB | rowMax].
        return withUnsafeTemporaryAllocation(of: Double.self, capacity: rawCount + gridSize * 2 + rows) { mem in
            mem.initialize(repeating: 0.0)
            let base = mem.baseAddress!
            let rawGrid = UnsafeMutableBufferPointer(start: base, count: rawCount)
            let a = UnsafeMutableBufferPointer(start: base.advanced(by: rawCount), count: gridSize)
            let b = UnsafeMutableBufferPointer(start: base.advanced(by: rawCount + gridSize), count: gridSize)
            let rowMax = UnsafeMutableBufferPointer(start: base.advanced(by: rawCount + gridSize * 2), count: rows)

            var maxRawHours = 0.0, peakCands: [(col: Int, row: Int, hours: Double, civilDay: Int)] = []
            peakCands.reserveCapacity(32)
            let inv3600 = 1.0 / 3600.0
            for (key, sec) in days where sec > 0 {
                guard let c = AppDate.parseDayKeyComponents(key, minYear: year, maxYear: year) else { continue }
                let doy = monthDOY[c.month &- 1] &+ c.day &- 1; guard doy <= activeCutoffDOY else { continue }
                let off = doy &+ jan1Off, col = off / 7; guard col < colsRaw else { continue }
                let row = off % 7, hrs = Double(sec) * inv3600
                rawGrid[row &* colsRaw &+ col] = hrs
                if hrs > maxRawHours { maxRawHours = hrs }
                if hrs >= 0.5 { peakCands.append((col, row, hrs, jan1Day &+ doy)) }
            }
            guard maxRawHours > 0 else { return ContourFieldResult(levels: [], peaks: [], maxHours: 0, cutoffNormX: cutoffNormX) }

            if let pos = cutoffPos {
                if pos.col > 0 { for r in (pos.row + 1)..<rowsRaw { rawGrid[r &* colsRaw &+ pos.col] = rawGrid[r &* colsRaw &+ (pos.col - 1)] } }
                if pos.col + 1 < colsRaw {
                    for r in 0..<rowsRaw {
                        let rb = r &* colsRaw, ev = rawGrid[rb &+ pos.col]
                        for c in (pos.col + 1)..<colsRaw { rawGrid[rb &+ c] = ev }
                    }
                }
            }

            let xW = colsRaw == 53 ? contourX53 : (colsRaw == 54 ? contourX54 : makeWeights(src: colsRaw, dst: innerCols))
            for yr in 0..<innerRows {
                let wy = contourY27[yr], r0 = wy.i0 &* colsRaw, r1 = wy.i1 &* colsRaw, dst = (yr &+ 1) &* cols
                for xc in 0..<innerCols {
                    let wx = xW[xc]
                    let top = rawGrid[r0 &+ wx.i0] * wx.w0 + rawGrid[r0 &+ wx.i1] * wx.w1
                    let bot = rawGrid[r1 &+ wx.i0] * wx.w0 + rawGrid[r1 &+ wx.i1] * wx.w1
                    a[dst &+ xc &+ 1] = top * wy.w0 + bot * wy.w1
                }
                if extraRight > 0 {
                    let edge = a[dst &+ innerCols]
                    for xc in innerCols..<extInner { a[dst &+ xc &+ 1] = edge }
                }
            }
            for _ in 0..<3 {
                for r in 1..<(rows - 1) {
                    let rb = r &* cols
                    for c in 1..<(cols - 1) { b[rb &+ c] = 0.25 * a[rb &+ c &- 1] + 0.5 * a[rb &+ c] + 0.25 * a[rb &+ c &+ 1] }
                }
                for r in 1..<(rows - 1) {
                    let up = (r &- 1) &* cols, cur = r &* cols, dn = (r &+ 1) &* cols
                    for c in 1..<(cols - 1) { a[cur &+ c] = 0.25 * b[up &+ c] + 0.5 * b[cur &+ c] + 0.25 * b[dn &+ c] }
                }
            }

            let chartedMaxC = cutoffPos.map { min(innerCols, ($0.col + 1) * 2) } ?? innerCols
            var smoothPeak = 0.0
            for r in 1..<(rows - 1) {
                let rb = r &* cols; var rMax = 0.0
                for c in 1..<(cols - 1) {
                    let v = a[rb &+ c]; if v > rMax { rMax = v }; if c <= chartedMaxC && v > smoothPeak { smoothPeak = v }
                }
                rowMax[r] = rMax
            }
            guard smoothPeak > 0.01 else { return ContourFieldResult(levels: [], peaks: [], maxHours: maxRawHours, cutoffNormX: cutoffNormX) }

            let thresholds: [Double] = (0..<levelCount).map { idx -> Double in
                let frac: Double = levelCount == 1 ? 0.5 : (0.12 + (0.78 * Double(idx)) / Double(levelCount - 1))
                return smoothPeak * frac
            }
            let segsByLevel = marchingSquaresMultiLevel(
                field: UnsafeBufferPointer(a), rowMax: UnsafeBufferPointer(rowMax),
                rows: rows, cols: cols, thresholds: thresholds, innerCols: innerCols, innerRows: innerRows, clampMaxX: cutoffPos == nil
            )
            let levels = (0..<levelCount).map { ContourLevel(level: $0, thresholdHours: thresholds[$0], segments: segsByLevel[$0]) }
            peakCands.sort { $0.hours > $1.hours }
            var peaks: [ContourPeak] = []; peaks.reserveCapacity(3)
            let invC = 1.0 / Double(colsRaw), invR = 1.0 / Double(rowsRaw)
            for cand in peakCands {
                let nx = (Double(cand.col) + 0.5) * invC
                if peaks.allSatisfy({ abs($0.x - nx) >= 0.16 }) {
                    peaks.append(ContourPeak(x: nx, y: (Double(cand.row) + 0.5) * invR, hours: cand.hours, dayKey: AppDate.formatDayKey(civilDays: cand.civilDay)))
                    if peaks.count == 3 { break }
                }
            }
            return ContourFieldResult(levels: levels, peaks: peaks, maxHours: maxRawHours, cutoffNormX: cutoffNormX)
        }
    }

    private static func marchingSquaresMultiLevel(
        field: UnsafeBufferPointer<Double>, rowMax: UnsafeBufferPointer<Double>,
        rows: Int, cols: Int, thresholds: [Double], innerCols: Int, innerRows: Int, clampMaxX: Bool
    ) -> [[Segment2D]] {
        let lvlCount = thresholds.count
        var out = Array(repeating: [Segment2D](), count: lvlCount)
        guard rows >= 2, cols >= 2, lvlCount > 0 else { return out }
        for i in 0..<lvlCount { out[i].reserveCapacity(96) }
        let tMin = thresholds[0], tMax = thresholds[lvlCount &- 1]
        let invX = 1.0 / Double(max(1, innerCols)), invY = 1.0 / Double(max(1, innerRows))
        @inline(__always) func nx(_ gc: Double) -> Double { let r = max(0.0, (gc - 0.5) * invX); return clampMaxX ? min(1.0, r) : r }
        @inline(__always) func ny(_ gr: Double) -> Double { min(1.0, max(0.0, (gr - 0.5) * invY)) }
        @inline(__always) func ip(_ v1: Double, _ v2: Double, _ th: Double) -> Double {
            let dv = v2 - v1; return abs(dv) < 1e-9 ? 0.5 : min(1.0, max(0.0, (th - v1) / dv))
        }
        for r in 0..<(rows - 1) {
            if rowMax[r] < tMin && rowMax[r &+ 1] < tMin { continue }
            let r0 = r &* cols, r1 = (r &+ 1) &* cols, fr = Double(r), yT = ny(fr), yB = ny(fr + 1.0)
            for c in 0..<(cols - 1) {
                let tl = field[r0 &+ c], tr = field[r0 &+ c &+ 1], br = field[r1 &+ c &+ 1], bl = field[r1 &+ c]
                let cMax = max(max(tl, tr), max(br, bl)); if cMax < tMin { continue }
                let cMin = min(min(tl, tr), min(br, bl)); if cMin >= tMax { continue }
                let fc = Double(c), xL = nx(fc), xR = nx(fc + 1.0), avg = (tl + tr + br + bl) * 0.25
                for li in 0..<lvlCount {
                    let th = thresholds[li]; if cMin >= th || cMax < th { continue }
                    let mask = (tl >= th ? 8 : 0) | (tr >= th ? 4 : 0) | (br >= th ? 2 : 0) | (bl >= th ? 1 : 0)
                    @inline(__always) func top() -> Point2D { Point2D(x: nx(fc + ip(tl, tr, th)), y: yT) }
                    @inline(__always) func right() -> Point2D { Point2D(x: xR, y: ny(fr + ip(tr, br, th))) }
                    @inline(__always) func bot() -> Point2D { Point2D(x: nx(fc + ip(bl, br, th)), y: yB) }
                    @inline(__always) func left() -> Point2D { Point2D(x: xL, y: ny(fr + ip(tl, bl, th))) }
                    switch mask {
                    case 1, 14: out[li].append(Segment2D(a: left(), b: bot()))
                    case 2, 13: out[li].append(Segment2D(a: bot(), b: right()))
                    case 3, 12: out[li].append(Segment2D(a: left(), b: right()))
                    case 4, 11: out[li].append(Segment2D(a: top(), b: right()))
                    case 6, 9:  out[li].append(Segment2D(a: top(), b: bot()))
                    case 7, 8:  out[li].append(Segment2D(a: left(), b: top()))
                    case 5, 10:
                        let l = left(), t = top(), b = bot(), ri = right(), saddle = (mask == 5) == (avg >= th)
                        if saddle { out[li].append(Segment2D(a: l, b: t)); out[li].append(Segment2D(a: b, b: ri)) }
                        else { out[li].append(Segment2D(a: l, b: b)); out[li].append(Segment2D(a: t, b: ri)) }
                    default: break
                    }
                }
            }
        }
        return out
    }

    // MARK: 4. Orbital Gauge, 5. Telemetry Radar, 6. Hit-Testing

    public static let orbitalStartAngle: Double = 0.75 * Double.pi, orbitalEndAngle: Double = 2.25 * Double.pi
    public static func orbitalAngleRad(fraction: Double) -> Double {
        fraction.isFinite ? orbitalStartAngle + min(1.0, max(0.0, fraction)) * 1.5 * Double.pi : orbitalStartAngle
    }
    public static func orbitalGaugeAngles(remainingFraction: Double, paceExpectedRemainingFraction: Double?, isOverPaceWarning: Bool) -> OrbitalGaugeAngles {
        let safeRem = remainingFraction.isFinite ? remainingFraction : 0.0
        let safePace = paceExpectedRemainingFraction.flatMap { $0.isFinite ? $0 : nil }
        return OrbitalGaugeAngles(startAngle: orbitalStartAngle, endAngle: orbitalEndAngle,
                                  remainingEndAngle: orbitalAngleRad(fraction: safeRem), paceAngle: safePace.map(orbitalAngleRad(fraction:)),
                                  isDeficit: isOverPaceWarning || (safePace.map { safeRem < $0 - 0.005 } ?? false))
    }

    public static func buildSessionRadarLayout(sessions: [SessionInfo], labels: [String: String]) -> SessionRadarLayout {
        guard !sessions.isEmpty else { return SessionRadarLayout(hubs: [], nodes: []) }
        let uniqueSessions = SessionLogic.dedupBySessionKey(sessions)
        var grouped: [String: [SessionInfo]] = [:]
        for s in uniqueSessions { grouped[s.cwd, default: []].append(s) }
        let sortedCwds = grouped.keys.sorted { let ca = grouped[$0]?.count ?? 0, cb = grouped[$1]?.count ?? 0; return ca != cb ? ca > cb : $0 < $1 }
        let anchors = computeHubAnchors(count: sortedCwds.count)
        var hubs: [RadarHub] = [], posByKey: [SessionKey: Point2D] = [:], parentByKey: [SessionKey: SessionKey] = [:], drafts: [(SessionInfo, RadarHub, Point2D)] = []
        hubs.reserveCapacity(sortedCwds.count); posByKey.reserveCapacity(uniqueSessions.count); drafts.reserveCapacity(uniqueSessions.count)
        for (hIdx, cwd) in sortedCwds.enumerated() {
            let hub = RadarHub(id: cwd, label: labels[cwd] ?? SessionLogic.basename(cwd), pos: anchors[hIdx]); hubs.append(hub)
            let members = (grouped[cwd] ?? []).sorted {
                if $0.status != $1.status { return statusSortRank($0.status) < statusSortRank($1.status) }
                if $0.source != $1.source { return $0.source.rawValue < $1.source.rawValue }
                return $0.sessionId < $1.sessionId
            }
            let n = members.count, baseAng = -Double.pi * 0.4 + Double(hIdx) * 1.15, step = 2.0 * Double.pi / Double(max(1, n))
            let rx = n == 1 ? 0.085 : 0.115, ry = n == 1 ? 0.145 : 0.195
            for (mIdx, s) in members.enumerated() {
                let ang = baseAng + Double(mIdx) * step
                let pt = Point2D(x: min(0.92, max(0.08, hub.pos.x + cos(ang) * rx)), y: min(0.82, max(0.18, hub.pos.y + sin(ang) * ry)))
                let sk = s.sessionKey
                posByKey[sk] = pt
                if let pk = s.parentSessionKey, pk != sk { parentByKey[sk] = pk }
                drafts.append((s, hub, pt))
            }
        }
        let nodes = drafts.map { s, hub, pt -> RadarNode in
            let code: String?
            switch SessionSurfaceBadge.from(entrypoint: s.entrypoint, surface: s.surface) {
            case .cli: code = "CLI"; case .desktop: code = "DESK"; case .ide: code = "IDE"; case .none: code = nil
            }
            let sk = s.sessionKey
            let validParentKey: SessionKey? = {
                guard let pk = s.parentSessionKey,
                      pk != sk,
                      posByKey[pk] != nil,
                      !SessionLogic.hasParentCycle(startingAt: sk, parentByKey: parentByKey),
                      parentByKey[pk] == nil else {
                    return nil
                }
                return pk
            }()
            return RadarNode(
                id: s.sessionId,
                session: s,
                workspaceLabel: hub.label,
                surfaceCode: code,
                hubPos: hub.pos,
                pos: pt,
                parentNodePos: validParentKey.flatMap { posByKey[$0] },
                sessionKey: sk,
                parentSessionKey: validParentKey,
                delegationKey: validParentKey != nil ? s.delegationJobId.map {
                    DelegationKey(childSource: s.source, jobId: $0, round: s.delegationRound ?? 1)
                } : nil,
                preserveExplicitNilParent: true
            )
        }
        return SessionRadarLayout(hubs: hubs, nodes: nodes)
    }

    private static func computeHubAnchors(count: Int) -> [Point2D] {
        switch count {
        case 0: return []
        case 1: return [Point2D(x: 0.46, y: 0.52)]
        case 2: return [Point2D(x: 0.28, y: 0.50), Point2D(x: 0.72, y: 0.50)]
        case 3: return [Point2D(x: 0.23, y: 0.54), Point2D(x: 0.52, y: 0.34), Point2D(x: 0.78, y: 0.56)]
        case 4: return [Point2D(x: 0.24, y: 0.36), Point2D(x: 0.74, y: 0.36), Point2D(x: 0.26, y: 0.66), Point2D(x: 0.76, y: 0.66)]
        default:
            let cols = min(3, count), rows = (count + cols - 1) / cols
            let colDen = Double(max(1, cols - 1)), rowDen = Double(max(1, rows - 1))
            return (0..<count).map { i -> Point2D in
                let x = 0.22 + (Double(i % cols) / colDen) * 0.56
                let y = rows == 1 ? 0.50 : 0.32 + (Double(i / cols) / rowDen) * 0.38
                return Point2D(x: x, y: y)
            }
        }
    }

    private static func statusSortRank(_ s: SessionStatus) -> Int {
        switch s { case .waiting: return 0; case .busy: return 1; case .idle: return 2; case .shell: return 3; case .unknown: return 4 }
    }

    public static func hitTestBoreholeSlice(normalizedY: Double, slices: [BoreholeSlice]) -> String? {
        guard !slices.isEmpty, normalizedY.isFinite, normalizedY >= 0.0, normalizedY <= 1.0 else { return nil }
        for (i, s) in slices.enumerated() where normalizedY >= s.yStart && (normalizedY < s.yEnd || (i == slices.count - 1 && normalizedY <= s.yEnd)) { return s.id }
        return slices.last?.id
    }

    public static func hitTestLabelCenters(y: Double, centers: [Double], ids: [String], maxDistance: Double = 11.0) -> String? {
        let count = min(centers.count, ids.count)
        guard count > 0, y.isFinite, maxDistance.isFinite, maxDistance > 0 else { return nil }
        var bestId: String? = nil, bestDist = maxDistance
        for i in 0..<count where centers[i].isFinite { let d = abs(y - centers[i]); if d <= bestDist { bestDist = d; bestId = ids[i] } }
        return bestId
    }

    public static func hitTestRadarNode(x: Double, y: Double, width: Double, height: Double, nodes: [RadarNode], maxRadius: Double = 18.0) -> RadarNode? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, maxRadius.isFinite, width > 0, height > 0, maxRadius > 0, !nodes.isEmpty else { return nil }
        var best: RadarNode? = nil
        var bestDist = maxRadius
        var bestDistSq = maxRadius * maxRadius
        for n in nodes {
            let dx = x - n.pos.x * width
            if abs(dx) > bestDist { continue }
            let dy = y - n.pos.y * height
            if abs(dy) > bestDist { continue }
            let dSq = dx * dx + dy * dy
            if dSq <= bestDistSq {
                bestDistSq = dSq
                bestDist = dSq.squareRoot()
                best = n
            }
        }
        return best
    }

    public static func yearContourCell(x: Double, y: Double, width: Double, height: Double, padY: Double) -> (col: Int, row: Int, normX: Double, normY: Double)? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, padY.isFinite, width > 0, height > 0 else { return nil }
        let innerH = max(1.0, height - padY * 2.0), rnx = x / width, rny = (y - padY) / innerH
        guard innerH.isFinite, rnx.isFinite, rny.isFinite else { return nil }
        let nx = min(0.9999, max(0.0, rnx)), ny = min(0.9999, max(0.0, rny))
        return (col: min(52, max(0, Int(nx * 53.0))), row: min(6, max(0, Int(ny * 7.0))), normX: nx, normY: ny)
    }

    // MARK: 6. Display Model Capping & Exact-Bucket Focus Projection (P0-6 / P1-5)

    /// Caps a period's model list to at most `maxRows` display entries, collapsing any tail
    /// beyond `maxRows - 1` into a dedicated synthetic `"other_strata"` row carrying the exact
    /// set of collapsed member bucket IDs so it never collides with real AGY `"other"`.
    public static func capDisplayModels(_ raw: [ModelUsage], maxRows: Int = 6, byCost: Bool = true) -> [DisplayModelEntry] {
        guard maxRows >= 2, raw.count > maxRows else {
            return raw.map { DisplayModelEntry(usage: $0, focusTarget: .single($0.id)) }
        }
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
        let tail = Array(sorted.dropFirst(maxRows - 1))
        let existingLower = Set(raw.map { $0.id.lowercased() })
        let syntheticId: String = {
            if !existingLower.contains(ModelFocusTarget.aggregatedTailPrefix) {
                return ModelFocusTarget.aggregatedTailPrefix
            }
            var suffix = 2
            while existingLower.contains("\(ModelFocusTarget.aggregatedTailPrefix)_\(suffix)") {
                suffix += 1
            }
            return "\(ModelFocusTarget.aggregatedTailPrefix)_\(suffix)"
        }()
        let tailUsage = ModelUsage(
            id: syntheticId,
            name: "Other",
            cost: tail.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) },
            messages: tail.reduce(0) { $0 + max(0, $1.messages) },
            inputTokens: tail.reduce(0) { $0 + max(0, $1.inputTokens) },
            outputTokens: tail.reduce(0) { $0 + max(0, $1.outputTokens) },
            cacheRead: tail.reduce(0) { $0 + max(0, $1.cacheRead) },
            cacheWrite: tail.reduce(0) { $0 + max(0, $1.cacheWrite) }
        )
        let tailTarget = ModelFocusTarget(
            rowId: syntheticId,
            memberIds: Set(tail.map { $0.id.lowercased() }),
            isAggregated: true,
            shortCode: ModelClass.other.shortCode
        )
        var entries = head.map { DisplayModelEntry(usage: $0, focusTarget: .single($0.id)) }
        entries.append(DisplayModelEntry(usage: tailUsage, focusTarget: tailTarget))
        return entries
    }
}

/// Identifies a focused model row across Cost/Tokens charts, preserving exact member bucket IDs
/// for synthetic aggregated tail rows ("Other") so they never collide with real AGY `"other"`.
public struct ModelFocusTarget: Hashable, Equatable, Sendable {
    public static let aggregatedTailPrefix = "other_strata"

    public let rowId: String
    public let memberIds: Set<String>
    public let isAggregated: Bool
    public let shortCode: String

    public init(rowId: String, memberIds: Set<String>? = nil, isAggregated: Bool = false, shortCode: String? = nil) {
        self.rowId = rowId
        if let memberIds {
            self.memberIds = Set(memberIds.map { $0.lowercased() })
        } else {
            self.memberIds = [rowId.lowercased()]
        }
        self.isAggregated = isAggregated
        if let shortCode, !shortCode.isEmpty {
            self.shortCode = shortCode
        } else if isAggregated {
            self.shortCode = ModelClass.other.shortCode
        } else {
            self.shortCode = Self.defaultShortCode(for: rowId)
        }
    }

    public static func single(_ modelId: String) -> ModelFocusTarget {
        ModelFocusTarget(rowId: modelId, memberIds: [modelId.lowercased()], isAggregated: false)
    }

    public static func defaultShortCode(for modelId: String) -> String {
        let lower = modelId.lowercased()
        if let ext = ExternalModelBucket(rawValue: lower) { return ext.shortCode }
        return (ModelClass(rawValue: lower) ?? ModelClass.classify(modelId)).shortCode
    }

    /// Stable, collision-free cache key encoding exact member sets for aggregated rows.
    public var cacheKeyString: String {
        if !isAggregated { return rowId }
        return "\(rowId):\(memberIds.sorted().joined(separator: ","))"
    }
}

public struct DisplayModelEntry: Identifiable, Equatable, Sendable {
    public var id: String { usage.id }
    public let usage: ModelUsage
    public let focusTarget: ModelFocusTarget

    public init(usage: ModelUsage, focusTarget: ModelFocusTarget) {
        self.usage = usage
        self.focusTarget = focusTarget
    }
}

/// Pure-Core exact-bucket & aggregated-tail focus projection shared by Instrument SignalPlot,
/// Classic DailyChart, and Hero StrataBar.
public enum ModelFocusMatcher {
    public struct FocusedDailySeries: Equatable, Sendable {
        public let target: ModelFocusTarget
        public let values: [Double]
        public let dayTopCode: [String?]
        public let dayCacheHit: [Int?]
        public let matchedDayCount: Int
    }

    /// Matches `model` against `target`:
    /// - Exact case-insensitive membership in `target.memberIds` always matches.
    /// - Canonical `ExternalModelBucket` IDs never fall back to `ModelClass`.
    /// - Canonical non-`.other` AGY `ModelClass` members match un-normalized legacy AGY raw IDs
    ///   only when `model.id` is neither an `ExternalModelBucket`, a canonical `ModelClass`,
    ///   nor a synthetic `other_strata*` ID.
    public static func matches(_ model: ModelUsage, target: ModelFocusTarget) -> Bool {
        let modelIdLower = model.id.lowercased()
        if target.memberIds.contains(modelIdLower) { return true }
        guard ExternalModelBucket(rawValue: modelIdLower) == nil,
              ModelClass(rawValue: modelIdLower) == nil,
              !modelIdLower.hasPrefix(ModelFocusTarget.aggregatedTailPrefix) else {
            return false
        }
        let classified = ModelClass.classify(modelIdLower)
        guard classified != .other else { return false }
        return target.memberIds.contains(classified.rawValue)
    }

    /// Projects daily values, per-day short codes, and cache hit percentages strictly for `target`.
    /// Days without matching usage produce `0` value, `nil` cache hit, and `target.shortCode`
    /// so Cost and Tokens readouts never leak another model's amount or short code.
    public static func focusedDailySeries(
        target: ModelFocusTarget,
        daysInMonth: Int,
        dayLookup: [Int: DailyUsage],
        isCost: Bool
    ) -> FocusedDailySeries {
        let count = max(0, daysInMonth)
        var values = [Double](repeating: 0, count: count)
        let topCodes = [String?](repeating: target.shortCode, count: count)
        var hits = [Int?](repeating: nil, count: count)
        var matchedDays = 0

        if count > 0 {
            for day in 1...count {
                let idx = day - 1
                guard let u = dayLookup[day] else { continue }
                let matching = u.models.filter { matches($0, target: target) }
                guard !matching.isEmpty else { continue }
                matchedDays += 1
                if isCost {
                    values[idx] = matching.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
                } else {
                    let totalTok = matching.reduce(0) { $0 + max(0, $1.totalTokens) }
                    let inp = matching.reduce(0) { $0 + max(0, $1.inputTokens) }
                    let cr = matching.reduce(0) { $0 + max(0, $1.cacheRead) }
                    values[idx] = Double(totalTok)
                    hits[idx] = UsageTelemetryLogic.cacheHitPercent(input: inp, cacheRead: cr).map { Int($0.rounded()) }
                }
            }
        }

        return FocusedDailySeries(
            target: target,
            values: values,
            dayTopCode: topCodes,
            dayCacheHit: hits,
            matchedDayCount: matchedDays
        )
    }

    /// Normalized `(x, y)` anchor for `day` on `focusedRidge`, scaled against `baseMaxValue`.
    /// All-zero focused curves (`focusedRidge.maxValue <= 0`) anchor strictly at `y == 0`.
    public static func focusedDayAnchor(
        day: Int,
        daysInMonth: Int,
        baseMaxValue: Double,
        focusedRidge: TopographicRidgeResult
    ) -> Point2D {
        let count = max(1, daysInMonth)
        let idx = day - 1
        let nx = InstrumentMath.normalizedDayX(day: day, daysInMonth: count)
        guard baseMaxValue.isFinite, baseMaxValue > 0, focusedRidge.maxValue.isFinite, focusedRidge.maxValue > 0 else {
            return Point2D(x: nx, y: 0)
        }
        let scale = min(1.0, focusedRidge.maxValue / baseMaxValue)
        if idx >= 0, idx < focusedRidge.dayAnchors.count {
            let fa = focusedRidge.dayAnchors[idx]
            return Point2D(x: fa.x, y: max(0.0, min(1.0, fa.y * scale)))
        }
        return Point2D(x: nx, y: 0)
    }
}
