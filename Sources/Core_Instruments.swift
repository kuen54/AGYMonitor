import Foundation

// MARK: - Unconventional Instrument Geometry & Scalar Field Math — pure core
//
// Foundation-only (part of AGYCore): uses Double instead of CGFloat and imports
// zero UI/App frameworks. Powers Topographic Ridge, Borehole Core Strata,
// Folded Token Flow, 24h Polar Chronometer, Marching-Squares Year Contour Field,
// Orbital Phase Gauge, and Agent Telemetry Radar.

public struct Point2D: Equatable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct Segment2D: Equatable, Sendable {
    public let a: Point2D
    public let b: Point2D

    public init(a: Point2D, b: Point2D) {
        self.a = a
        self.b = b
    }
}

// MARK: - 1. Cost: Topographic Ridgeline & Borehole Strata

public struct TopographicRidgeLayer: Equatable, Sendable {
    public let level: Int
    public let factor: Double
    public let points: [Point2D]

    public init(level: Int, factor: Double, points: [Point2D]) {
        self.level = level
        self.factor = factor
        self.points = points
    }
}

public struct TopographicRidgeResult: Equatable, Sendable {
    public let layers: [TopographicRidgeLayer]
    public let dayAnchors: [Point2D]
    public let peakIndex: Int?
    public let peakValue: Double
    public let maxValue: Double

    public init(
        layers: [TopographicRidgeLayer],
        dayAnchors: [Point2D],
        peakIndex: Int?,
        peakValue: Double,
        maxValue: Double
    ) {
        self.layers = layers
        self.dayAnchors = dayAnchors
        self.peakIndex = peakIndex
        self.peakValue = peakValue
        self.maxValue = maxValue
    }
}

public struct BoreholeSlice: Identifiable, Equatable, Sendable {
    public let id: String
    public let fraction: Double
    public let yStart: Double
    public let yEnd: Double

    public var midY: Double { (yStart + yEnd) * 0.5 }

    public init(id: String, fraction: Double, yStart: Double, yEnd: Double) {
        self.id = id
        self.fraction = fraction
        self.yStart = yStart
        self.yEnd = yEnd
    }
}

// MARK: - 2. Tokens: Folded Token Flow

public enum TokenChannel: Int, CaseIterable, Codable, Sendable {
    case cacheRead
    case input
    case output
    case cacheWrite
}

public struct FlowNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let value: Int
    public let y0: Double
    public let y1: Double

    public var midY: Double { (y0 + y1) * 0.5 }

    public init(id: String, label: String, value: Int, y0: Double, y1: Double) {
        self.id = id
        self.label = label
        self.value = value
        self.y0 = y0
        self.y1 = y1
    }
}

public struct FlowLink: Identifiable, Equatable, Sendable {
    public let modelId: String
    public let channel: TokenChannel
    public let value: Int
    public let srcY0: Double
    public let srcY1: Double
    public let dstY0: Double
    public let dstY1: Double

    public var id: String { "\(modelId)->\(channel.rawValue)" }

    public init(
        modelId: String,
        channel: TokenChannel,
        value: Int,
        srcY0: Double,
        srcY1: Double,
        dstY0: Double,
        dstY1: Double
    ) {
        self.modelId = modelId
        self.channel = channel
        self.value = value
        self.srcY0 = srcY0
        self.srcY1 = srcY1
        self.dstY0 = dstY0
        self.dstY1 = dstY1
    }
}

public struct TokenFlowLayout: Equatable, Sendable {
    public let leftNodes: [FlowNode]
    public let rightNodes: [FlowNode]
    public let links: [FlowLink]
    public let totalTokens: Int

    public init(
        leftNodes: [FlowNode],
        rightNodes: [FlowNode],
        links: [FlowLink],
        totalTokens: Int
    ) {
        self.leftNodes = leftNodes
        self.rightNodes = rightNodes
        self.links = links
        self.totalTokens = totalTokens
    }
}

// MARK: - 3. Time: 24h Polar Chronometer, Month Diurnal Profile & Year Contour Field

public struct PolarArc: Equatable, Sendable {
    public let dayIndex: Int
    public let dayKey: String
    public let startAngle: Double
    public let endAngle: Double
    public let interval: ActiveInterval
    public let inMonth: Bool

    public init(
        dayIndex: Int,
        dayKey: String,
        startAngle: Double,
        endAngle: Double,
        interval: ActiveInterval,
        inMonth: Bool
    ) {
        self.dayIndex = dayIndex
        self.dayKey = dayKey
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.interval = interval
        self.inMonth = inMonth
    }
}

public struct MonthDiurnalProfile: Equatable, Sendable {
    public let bins: [Double]
    public let maxBinHours: Double
    public let peakWindowStartBin: Int?
    public let peakWindowEndBin: Int?

    public init(
        bins: [Double],
        maxBinHours: Double,
        peakWindowStartBin: Int?,
        peakWindowEndBin: Int?
    ) {
        self.bins = bins
        self.maxBinHours = maxBinHours
        self.peakWindowStartBin = peakWindowStartBin
        self.peakWindowEndBin = peakWindowEndBin
    }
}

public struct ContourLevel: Equatable, Sendable {
    public let level: Int
    public let thresholdHours: Double
    public let segments: [Segment2D]

    public init(level: Int, thresholdHours: Double, segments: [Segment2D]) {
        self.level = level
        self.thresholdHours = thresholdHours
        self.segments = segments
    }
}

public struct ContourPeak: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let hours: Double
    public let dayKey: String

    public init(x: Double, y: Double, hours: Double, dayKey: String) {
        self.x = x
        self.y = y
        self.hours = hours
        self.dayKey = dayKey
    }
}

public struct ContourFieldResult: Equatable, Sendable {
    public let levels: [ContourLevel]
    public let peaks: [ContourPeak]
    public let maxHours: Double
    public let cutoffNormX: Double?

    public init(
        levels: [ContourLevel],
        peaks: [ContourPeak],
        maxHours: Double,
        cutoffNormX: Double? = nil
    ) {
        self.levels = levels
        self.peaks = peaks
        self.maxHours = maxHours
        self.cutoffNormX = cutoffNormX
    }
}

// MARK: - 4. Plan: Orbital Phase Gauge

public struct OrbitalGaugeAngles: Equatable, Sendable {
    public let startAngle: Double
    public let endAngle: Double
    public let remainingEndAngle: Double
    public let paceAngle: Double?
    public let isDeficit: Bool

    public init(
        startAngle: Double,
        endAngle: Double,
        remainingEndAngle: Double,
        paceAngle: Double?,
        isDeficit: Bool
    ) {
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.remainingEndAngle = remainingEndAngle
        self.paceAngle = paceAngle
        self.isDeficit = isDeficit
    }
}

// MARK: - 5. Live Sessions: Agent Telemetry Radar

public struct RadarHub: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let pos: Point2D

    public init(id: String, label: String, pos: Point2D) {
        self.id = id
        self.label = label
        self.pos = pos
    }
}

public struct RadarNode: Identifiable, Equatable, Sendable {
    public let id: String
    public let session: SessionInfo
    public let workspaceLabel: String
    public let surfaceCode: String?
    public let hubPos: Point2D
    public let pos: Point2D
    public let parentNodePos: Point2D?

    public init(
        id: String,
        session: SessionInfo,
        workspaceLabel: String,
        surfaceCode: String?,
        hubPos: Point2D,
        pos: Point2D,
        parentNodePos: Point2D?
    ) {
        self.id = id
        self.session = session
        self.workspaceLabel = workspaceLabel
        self.surfaceCode = surfaceCode
        self.hubPos = hubPos
        self.pos = pos
        self.parentNodePos = parentNodePos
    }
}

public struct SessionRadarLayout: Equatable, Sendable {
    public let hubs: [RadarHub]
    public let nodes: [RadarNode]

    public init(hubs: [RadarHub], nodes: [RadarNode]) {
        self.hubs = hubs
        self.nodes = nodes
    }
}

// MARK: - Pure Math Engine

public enum InstrumentMath {

    // MARK: 1a. Topographic Ridgeline (Monotone Cubic Hermite Spline)

    /// Edge-to-edge normalized X position (`0.0...1.0`) for a 1-based calendar day within a month.
    /// Day 1 maps flush to `0.0`, the last day maps flush to `1.0`, and a single-day month centers at `0.5`.
    public static func normalizedDayX(day: Int, daysInMonth: Int) -> Double {
        guard daysInMonth > 1 else { return 0.5 }
        let clampedDay = min(max(1, day), daysInMonth)
        return Double(clampedDay - 1) / Double(daysInMonth - 1)
    }

    /// Nearest 1-based calendar day for a normalized X position (`0.0...1.0`) on the edge-to-edge scale.
    /// Non-finite inputs clamp safely to `0.0` (Day 1).
    public static func nearestDay(normalizedX: Double, daysInMonth: Int) -> Int {
        guard daysInMonth > 1 else { return 1 }
        let clampedX = normalizedX.isFinite ? min(1.0, max(0.0, normalizedX)) : 0.0
        let rawDay = Int((clampedX * Double(daysInMonth - 1)).rounded()) + 1
        return min(max(1, rawDay), daysInMonth)
    }

    public static func buildTopographicRidges(
        dailyValues: [Double],
        layerCount: Int = 6,
        samplesPerDay: Int = 4
    ) -> TopographicRidgeResult {
        guard !dailyValues.isEmpty, layerCount >= 1 else {
            return TopographicRidgeResult(layers: [], dayAnchors: [], peakIndex: nil, peakValue: 0, maxValue: 0)
        }

        let sanitized = dailyValues.map { ($0.isFinite && $0 > 0.0) ? $0 : 0.0 }
        var maxIdx: Int? = nil
        var maxVal: Double = 0
        for (i, v) in sanitized.enumerated() where v > maxVal {
            maxVal = v
            maxIdx = i
        }
        guard maxVal.isFinite, maxVal > 0 else {
            return TopographicRidgeResult(layers: [], dayAnchors: [], peakIndex: nil, peakValue: 0, maxValue: 0)
        }

        let n = sanitized.count
        let normalizedY = sanitized.map { min(1.0, max(0.0, $0 / maxVal)) }
        let anchors: [Point2D] = (0..<n).map { i in
            let nx = normalizedDayX(day: i + 1, daysInMonth: n)
            return Point2D(x: nx, y: normalizedY[i])
        }

        let basePoints = sampleMonotoneHermite(anchors: anchors, samplesPerSegment: max(2, samplesPerDay))
        var layers: [TopographicRidgeLayer] = []
        for layerIdx in 0..<layerCount {
            let factor = layerCount == 1
                ? 1.0
                : max(0.14, 1.0 - Double(layerIdx) * (0.82 / Double(layerCount - 1)))
            let pts = basePoints.map { pt in
                Point2D(x: pt.x, y: min(1.0, max(0.0, pt.y * factor)))
            }
            layers.append(TopographicRidgeLayer(level: layerIdx, factor: factor, points: pts))
        }

        return TopographicRidgeResult(
            layers: layers,
            dayAnchors: anchors,
            peakIndex: maxIdx,
            peakValue: maxVal,
            maxValue: maxVal
        )
    }

    private static func sampleMonotoneHermite(anchors: [Point2D], samplesPerSegment: Int) -> [Point2D] {
        let n = anchors.count
        if n == 1 {
            return [Point2D(x: 0.0, y: anchors[0].y), anchors[0], Point2D(x: 1.0, y: anchors[0].y)]
        }

        // Compute secant slopes between adjacent anchors
        var secants = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            let dx = anchors[i + 1].x - anchors[i].x
            secants[i] = dx > 1e-9 ? (anchors[i + 1].y - anchors[i].y) / dx : 0
        }

        // Fritsch-Carlson tangent computation (strictly monotone, zero overshoot)
        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = secants[0]
        tangents[n - 1] = secants[n - 2]
        for i in 1..<(n - 1) {
            let s0 = secants[i - 1]
            let s1 = secants[i]
            if s0 * s1 <= 0 {
                tangents[i] = 0
            } else {
                tangents[i] = (s0 + s1) * 0.5
            }
        }
        for i in 0..<(n - 1) {
            let s = secants[i]
            if abs(s) < 1e-9 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let a = tangents[i] / s
                let b = tangents[i + 1] / s
                let mag = a * a + b * b
                if mag > 9.0 {
                    let scale = 3.0 / sqrt(mag)
                    tangents[i] = scale * a * s
                    tangents[i + 1] = scale * b * s
                }
            }
        }

        var out: [Point2D] = []
        out.reserveCapacity((n - 1) * samplesPerSegment + 1)
        for i in 0..<(n - 1) {
            let p0 = anchors[i]
            let p1 = anchors[i + 1]
            let h = p1.x - p0.x
            for s in 0..<samplesPerSegment {
                let t = Double(s) / Double(samplesPerSegment)
                let t2 = t * t
                let t3 = t2 * t
                let h00 = 2 * t3 - 3 * t2 + 1
                let h10 = t3 - 2 * t2 + t
                let h01 = -2 * t3 + 3 * t2
                let h11 = t3 - t2
                let y = h00 * p0.y + h10 * h * tangents[i] + h01 * p1.y + h11 * h * tangents[i + 1]
                out.append(Point2D(x: p0.x + t * h, y: min(1.0, max(0.0, y))))
            }
        }
        out.append(anchors[n - 1])
        return out
    }

    // MARK: 1b. Stratigraphic Borehole

    public static func buildBoreholeSlices(
        items: [(id: String, value: Double)],
        minSliceFraction: Double = 0.06
    ) -> [BoreholeSlice] {
        let positive = items.filter { $0.value.isFinite && $0.value > 0 }
        let total = positive.reduce(0.0) { $0 + $1.value }
        guard !positive.isEmpty, total.isFinite, total > 0 else { return [] }

        let safeMin = minSliceFraction.isFinite ? minSliceFraction : 0.0
        let count = positive.count
        let clampedMin = min(max(0.0, safeMin), 0.85 / Double(count))
        let rawFractions = positive.map { $0.value / total }

        let remainder = max(0.0, 1.0 - Double(count) * clampedMin)
        let visualFractions = rawFractions.map { clampedMin + $0 * remainder }

        var cursor = 0.0
        var slices: [BoreholeSlice] = []
        for (i, item) in positive.enumerated() {
            let yStart = cursor
            let yEnd = (i == count - 1) ? 1.0 : min(1.0, cursor + visualFractions[i])
            slices.append(BoreholeSlice(id: item.id, fraction: rawFractions[i], yStart: yStart, yEnd: yEnd))
            cursor = yEnd
        }
        return slices
    }

    // MARK: 2a. Folded Token Flow (Model -> Token Channel Sankey)

    public static func buildTokenFlowLayout(
        models: [ModelUsage],
        maxModels: Int = 6,
        nodeGap: Double = 0.036
    ) -> TokenFlowLayout {
        let activeModels = models
            .filter { $0.totalTokens > 0 }
            .sorted { $0.totalTokens > $1.totalTokens }
        let keptModels = Array(activeModels.prefix(max(1, maxModels)))
        let total = keptModels.reduce(0) { $0 + $1.totalTokens }
        guard !keptModels.isEmpty, total > 0 else {
            return TokenFlowLayout(leftNodes: [], rightNodes: [], links: [], totalTokens: 0)
        }

        func modelChannelValue(_ m: ModelUsage, _ ch: TokenChannel) -> Int {
            switch ch {
            case .cacheRead:  return max(0, m.cacheRead)
            case .input:      return max(0, m.inputTokens)
            case .output:     return max(0, m.outputTokens)
            case .cacheWrite: return max(0, m.cacheWrite)
            }
        }

        let leftSpans = allocateSpans(
            values: keptModels.map(\.totalTokens),
            minSpan: 0.055,
            gap: nodeGap
        )
        let leftNodes: [FlowNode] = keptModels.enumerated().map { idx, m in
            let mc = ModelClass(rawValue: m.id.lowercased()) ?? ModelClass.classify(m.id)
            return FlowNode(
                id: m.id,
                label: mc.shortCode,
                value: m.totalTokens,
                y0: leftSpans[idx].y0,
                y1: leftSpans[idx].y1
            )
        }

        var activeChannels: [(channel: TokenChannel, total: Int)] = []
        for ch in TokenChannel.allCases {
            let chTotal = keptModels.reduce(0) { $0 + modelChannelValue($1, ch) }
            if chTotal > 0 {
                activeChannels.append((ch, chTotal))
            }
        }
        let rightSpans = allocateSpans(
            values: activeChannels.map(\.total),
            minSpan: 0.065,
            gap: max(nodeGap, 0.045)
        )
        let rightNodes: [FlowNode] = activeChannels.enumerated().map { idx, item in
            FlowNode(
                id: "ch_\(item.channel.rawValue)",
                label: channelTag(item.channel),
                value: item.total,
                y0: rightSpans[idx].y0,
                y1: rightSpans[idx].y1
            )
        }

        // Compute outgoing sub-spans along each left node (in channel order)
        var srcSpans: [String: (Double, Double)] = [:]
        for (idx, m) in keptModels.enumerated() {
            let node = leftNodes[idx]
            let height = node.y1 - node.y0
            let nodeSum = max(1, activeChannels.reduce(0) { $0 + modelChannelValue(m, $1.channel) })
            var cursor = node.y0
            for item in activeChannels {
                let v = modelChannelValue(m, item.channel)
                guard v > 0 else { continue }
                let h = height * (Double(v) / Double(nodeSum))
                srcSpans["\(m.id)->\(item.channel.rawValue)"] = (cursor, cursor + h)
                cursor += h
            }
        }

        // Compute incoming sub-spans along each right node (in matching model order so ribbons stay untangled)
        var dstSpans: [String: (Double, Double)] = [:]
        for (cIdx, item) in activeChannels.enumerated() {
            let node = rightNodes[cIdx]
            let height = node.y1 - node.y0
            var cursor = node.y0
            for m in keptModels {
                let v = modelChannelValue(m, item.channel)
                guard v > 0 else { continue }
                let h = height * (Double(v) / Double(max(1, item.total)))
                dstSpans["\(m.id)->\(item.channel.rawValue)"] = (cursor, cursor + h)
                cursor += h
            }
        }

        var links: [FlowLink] = []
        for m in keptModels {
            for item in activeChannels {
                let v = modelChannelValue(m, item.channel)
                guard v > 0,
                      let s = srcSpans["\(m.id)->\(item.channel.rawValue)"],
                      let d = dstSpans["\(m.id)->\(item.channel.rawValue)"] else { continue }
                links.append(FlowLink(
                    modelId: m.id,
                    channel: item.channel,
                    value: v,
                    srcY0: s.0,
                    srcY1: s.1,
                    dstY0: d.0,
                    dstY1: d.1
                ))
            }
        }

        return TokenFlowLayout(
            leftNodes: leftNodes,
            rightNodes: rightNodes,
            links: links,
            totalTokens: total
        )
    }

    private static func channelTag(_ channel: TokenChannel) -> String {
        switch channel {
        case .cacheRead:  return "CR"
        case .input:      return "IN"
        case .output:     return "OUT"
        case .cacheWrite: return "CW"
        }
    }

    private static func allocateSpans(
        values: [Int],
        minSpan: Double,
        gap: Double
    ) -> [(y0: Double, y1: Double)] {
        let count = values.count
        guard count > 0 else { return [] }
        if count == 1 { return [(0.0, 1.0)] }

        let safeGap = gap.isFinite ? max(0.0, gap) : 0.0
        let safeMinSpan = minSpan.isFinite ? max(0.0, minSpan) : 0.0
        let totalGap = safeGap * Double(count - 1)
        let usable = max(0.25, 1.0 - totalGap)
        let effMin = min(safeMinSpan, (usable * 0.85) / Double(count))
        let remainder = max(0.0, usable - Double(count) * effMin)
        let sum = Double(max(1, values.reduce(0, +)))

        var spans: [(Double, Double)] = []
        var cursor = 0.0
        for (i, val) in values.enumerated() {
            let h = effMin + remainder * (Double(max(0, val)) / sum)
            let y0 = cursor
            let y1 = (i == count - 1) ? 1.0 : min(1.0, cursor + h)
            spans.append((y0, y1))
            cursor = y1 + safeGap
        }
        return spans
    }

    // MARK: 2b. Density Matrix Quantizer

    public static func densityLevel(value: Double, maxValue: Double) -> Int {
        guard value.isFinite, maxValue.isFinite, value > 0, maxValue > 0 else { return 0 }
        let raw = value / maxValue
        guard raw.isFinite else { return 0 }
        let ratio = min(1.0, max(0.0, raw))
        return 1 + min(4, Int(floor(ratio * 4.999)))
    }

    // MARK: 3a. 24h Polar Chronometer

    public static func polarAngle(secondsOfDay: Int) -> Double {
        let clamped = min(max(secondsOfDay, 0), 86400)
        return -Double.pi * 0.5 + (Double(clamped) / 86400.0) * 2.0 * Double.pi
    }

    public static func buildPolarWeekArcs(
        dayKeys: [String],
        days: [String: DayTimeUsage],
        monthPrefix: String,
        minAngularSeconds: Int = 420
    ) -> [PolarArc] {
        var out: [PolarArc] = []
        let minDelta = Double(max(60, minAngularSeconds)) / 86400.0 * 2.0 * Double.pi
        for (idx, key) in dayKeys.enumerated() {
            let inMonth = key.hasPrefix(monthPrefix)
            guard let day = days[key] else { continue }
            for interval in day.intervals {
                let s = polarAngle(secondsOfDay: interval.startSec)
                var e = polarAngle(secondsOfDay: interval.endSec)
                if e - s < minDelta {
                    e = s + minDelta
                }
                out.append(PolarArc(
                    dayIndex: idx,
                    dayKey: key,
                    startAngle: s,
                    endAngle: e,
                    interval: interval,
                    inMonth: inMonth
                ))
            }
        }
        return out
    }

    /// Radial distance for day ring `dayIndex` (0 = Mon ... 6 = Sun), supporting an optional
    /// 5 + 2 weekday/weekend radial gap (`weekendGap`) between Fri (`dayIndex == 4`) and Sat (`dayIndex == 5`).
    public static func polarRingRadius(
        dayIndex: Int,
        outerRadius: Double,
        ringStep: Double,
        weekendGap: Double = 0.0
    ) -> Double {
        let safeOuter = outerRadius.isFinite ? outerRadius : 0.0
        let safeStep = ringStep.isFinite ? ringStep : 0.0
        let safeGap = weekendGap.isFinite ? weekendGap : 0.0
        let base = safeOuter - Double(dayIndex) * safeStep
        return dayIndex >= 5 ? base - safeGap : base
    }

    public static func hitTestPolarArc(
        dx: Double,
        dy: Double,
        outerRadius: Double,
        ringStep: Double,
        ringCount: Int,
        weekendGap: Double = 0.0,
        arcs: [PolarArc]
    ) -> PolarArc? {
        guard dx.isFinite, dy.isFinite,
              outerRadius.isFinite, ringStep.isFinite, weekendGap.isFinite,
              ringCount > 0, ringStep > 0 else { return nil }
        let r = hypot(dx, dy)
        let tolerance = ringStep * 0.55

        var matchedRing: Int? = nil
        var bestDist = Double.greatestFiniteMagnitude
        for idx in 0..<ringCount {
            let ringR = polarRingRadius(
                dayIndex: idx,
                outerRadius: outerRadius,
                ringStep: ringStep,
                weekendGap: weekendGap
            )
            let d = abs(r - ringR)
            if d <= tolerance && d < bestDist {
                bestDist = d
                matchedRing = idx
            }
        }
        guard let ringIdx = matchedRing else { return nil }

        var angle = atan2(dy, dx)
        if angle < -Double.pi * 0.5 {
            angle += 2.0 * Double.pi
        }
        let tol = 0.035
        return arcs.first { arc in
            guard arc.dayIndex == ringIdx else { return false }
            let start = arc.startAngle - tol
            let end = arc.endAngle + tol
            if angle >= start && angle <= end { return true }
            let wrapped = angle + 2.0 * Double.pi
            return wrapped >= start && wrapped <= end
        }
    }

    // MARK: 3b. Month 24H Diurnal Profile

    /// Distributes a single day's active intervals into `binCount` equal bins across `00:00..24:00`,
    /// returning each bin's active hours in `0...(24.0 / Double(binCount))`.
    public static func buildDayDiurnalBins(
        intervals: [ActiveInterval],
        binCount: Int = 48
    ) -> [Double] {
        guard binCount > 0 else { return [] }
        var bins = Array(repeating: 0.0, count: binCount)
        let binSec = 86400.0 / Double(binCount)
        let binHoursCap = 24.0 / Double(binCount)

        for iv in intervals {
            guard iv.endSec > iv.startSec else { continue }
            let s = max(0.0, min(86400.0, Double(iv.startSec)))
            let e = max(s, min(86400.0, Double(iv.endSec)))
            guard e > s else { continue }

            let firstBin = max(0, min(binCount - 1, Int(floor(s / binSec))))
            let lastBin = max(firstBin, min(binCount - 1, Int(ceil(e / binSec)) - 1))
            for b in firstBin...lastBin {
                let bStart = Double(b) * binSec
                let bEnd = Double(b + 1) * binSec
                let overlap = min(e, bEnd) - max(s, bStart)
                if overlap > 0 {
                    bins[b] = min(binHoursCap, bins[b] + overlap / 3600.0)
                }
            }
        }
        return bins
    }

    /// Aggregates all in-month days (`YYYY-MM-` prefix) into `binCount` diurnal bins (total active hours)
    /// and locates the earliest contiguous `peakWindowBins` window with maximum total hours.
    public static func buildMonthDiurnalProfile(
        days: [String: DayTimeUsage],
        year: Int,
        month: Int,
        binCount: Int = 48,
        peakWindowBins: Int = 4
    ) -> MonthDiurnalProfile {
        guard binCount > 0 else {
            return MonthDiurnalProfile(bins: [], maxBinHours: 0, peakWindowStartBin: nil, peakWindowEndBin: nil)
        }
        guard year >= 1, (1...12).contains(month) else {
            return MonthDiurnalProfile(
                bins: Array(repeating: 0.0, count: binCount),
                maxBinHours: 0,
                peakWindowStartBin: nil,
                peakWindowEndBin: nil
            )
        }

        let monthPrefix = String(format: "%04d-%02d-", year, month)
        var bins = Array(repeating: 0.0, count: binCount)

        for key in days.keys.sorted() where key.hasPrefix(monthPrefix) {
            guard let usage = days[key] else { continue }
            let dayBins = buildDayDiurnalBins(intervals: usage.intervals, binCount: binCount)
            for b in 0..<binCount {
                bins[b] += dayBins[b]
            }
        }

        let maxBinHours = bins.max() ?? 0.0
        guard maxBinHours > 0, peakWindowBins > 0, binCount >= peakWindowBins else {
            return MonthDiurnalProfile(
                bins: bins,
                maxBinHours: maxBinHours,
                peakWindowStartBin: nil,
                peakWindowEndBin: nil
            )
        }

        var bestStart: Int? = nil
        var bestSum = -1.0
        for start in 0...(binCount - peakWindowBins) {
            var windowSum = 0.0
            for b in start..<(start + peakWindowBins) {
                windowSum += bins[b]
            }
            if bestStart == nil || windowSum > bestSum + 1e-12 {
                bestSum = windowSum
                bestStart = start
            }
        }

        let peakStart = bestStart
        let peakEnd = peakStart.map { $0 + peakWindowBins }
        return MonthDiurnalProfile(
            bins: bins,
            maxBinHours: maxBinHours,
            peakWindowStartBin: peakStart,
            peakWindowEndBin: peakEnd
        )
    }

    // MARK: 3c. Year Marching-Squares Isoline Field

    /// Aggregate active hours into 12 calendar-month buckets (`index 0 = Jan ... index 11 = Dec`)
    /// for `year`, ignoring other years, malformed keys, and non-positive durations.
    public static func yearMonthlyHours(days: [String: Int], year: Int) -> [Double] {
        var monthSecs = Array(repeating: 0, count: 12)
        guard year >= 1 else { return Array(repeating: 0.0, count: 12) }
        let yearPrefix = String(format: "%04d-", year)
        for (key, sec) in days where sec > 0 && key.hasPrefix(yearPrefix) {
            let parts = key.split(separator: "-")
            if parts.count == 3,
               let mo = Int(parts[1]), (1...12).contains(mo),
               let day = Int(parts[2]), (1...31).contains(day) {
                monthSecs[mo - 1] += sec
            }
        }
        return monthSecs.map { Double($0) / 3600.0 }
    }

    public static func buildYearContourField(
        days: [String: Int],
        year: Int,
        levelCount: Int = 5,
        cutoffDayKey: String? = nil
    ) -> ContourFieldResult {
        guard let startMonday = TimeLogic.yearGridStartMonday(year: year), levelCount >= 1 else {
            return ContourFieldResult(levels: [], peaks: [], maxHours: 0)
        }

        let colsRaw = 53
        let rowsRaw = 7
        let yearPrefix = String(format: "%04d-", year)
        let finalDayKey = String(format: "%04d-12-31", year)

        // Resolve optional in-year cutoff (e.g. today for the current year) when strictly before
        // the final column or final day of the year.
        let cutoffPos: (col: Int, row: Int)?
        let activeCutoffKey: String?
        if let rawCutoff = cutoffDayKey,
           rawCutoff.hasPrefix(yearPrefix),
           let pos = TimeLogic.gridPosition(dayKey: rawCutoff, startMonday: startMonday),
           (pos.col < colsRaw - 1 || rawCutoff < finalDayKey) {
            cutoffPos = pos
            activeCutoffKey = rawCutoff
        } else {
            cutoffPos = nil
            activeCutoffKey = nil
        }

        let cutoffNormX: Double? = cutoffPos.map { pos in
            min(1.0, max(0.0, Double(pos.col + 1) / Double(colsRaw)))
        }

        func isFuture(col: Int, row: Int) -> Bool {
            guard let pos = cutoffPos else { return false }
            return col > pos.col || (col == pos.col && row > pos.row)
        }

        var rawGrid = Array(repeating: Array(repeating: 0.0, count: colsRaw), count: rowsRaw)
        var rawKeys = Array(repeating: Array(repeating: "", count: colsRaw), count: rowsRaw)
        var maxRawHours = 0.0

        for row in 0..<rowsRaw {
            for col in 0..<colsRaw {
                guard !isFuture(col: col, row: row) else { continue }
                if let key = TimeLogic.dayKey(col: col, row: row, startMonday: startMonday),
                   key.hasPrefix(yearPrefix) {
                    if let cutoffKey = activeCutoffKey, key > cutoffKey { continue }
                    rawKeys[row][col] = key
                    let hrs = Double(max(0, days[key] ?? 0)) / 3600.0
                    rawGrid[row][col] = hrs
                    if hrs > maxRawHours { maxRawHours = hrs }
                }
            }
        }

        guard maxRawHours > 0 else {
            return ContourFieldResult(levels: [], peaks: [], maxHours: 0, cutoffNormX: cutoffNormX)
        }

        // Honest Neumann boundary extension at todayCol so Gaussian smoothing never creates
        // an artificial drop-to-zero cliff against uncharted future dates.
        if let pos = cutoffPos {
            let tc = pos.col
            let tr = pos.row
            for r in (tr + 1)..<rowsRaw {
                rawGrid[r][tc] = tc > 0 ? rawGrid[r][tc - 1] : rawGrid[r][tc]
            }
            if tc + 1 < colsRaw {
                for r in 0..<rowsRaw {
                    let edgeVal = rawGrid[r][tc]
                    for c in (tc + 1)..<colsRaw {
                        rawGrid[r][c] = edgeVal
                    }
                }
            }
        }

        // Upsample 2x in X (106 interior) and 4x in Y (27 interior) + 1-cell zero border pad.
        // When a cutoff is active, extend 12 Neumann buffer columns past innerCols before the
        // far-right zero closing frame so late-year dates stay cliff-free while contour loops
        // remain closed for scanline parity stippling inside [0, cutoffNormX].
        let innerCols = colsRaw * 2          // 106
        let extraRightCols = (cutoffPos != nil) ? 12 : 0
        let extInnerCols = innerCols + extraRightCols
        let innerRows = 27                   // 27 interior rows (29 with zero border)
        let cols = extInnerCols + 2          // 108 (full year) or 120 (cutoff active)
        let rows = innerRows + 2             // 29
        var field = Array(repeating: Array(repeating: 0.0, count: cols), count: rows)
        let maxRawCol = Double(colsRaw - 1)
        let maxRawRow = Double(rowsRaw - 1)

        for yr in 0..<innerRows {
            let fy = min(maxRawRow, max(0.0, ((Double(yr) + 0.5) / Double(innerRows)) * Double(rowsRaw) - 0.5))
            let r0 = min(rowsRaw - 1, Int(floor(fy)))
            let r1 = min(rowsRaw - 1, r0 + 1)
            let fr = fy - Double(r0)
            let oneMinusFr = 1.0 - fr

            for xc in 0..<innerCols {
                let fx = min(maxRawCol, max(0.0, ((Double(xc) + 0.5) / Double(innerCols)) * Double(colsRaw) - 0.5))
                let c0 = min(colsRaw - 1, Int(floor(fx)))
                let c1 = min(colsRaw - 1, c0 + 1)
                let fc = fx - Double(c0)
                let top = rawGrid[r0][c0] * (1.0 - fc) + rawGrid[r0][c1] * fc
                let bot = rawGrid[r1][c0] * (1.0 - fc) + rawGrid[r1][c1] * fc
                field[yr + 1][xc + 1] = top * oneMinusFr + bot * fr
            }
            if extraRightCols > 0 {
                let rightEdge = field[yr + 1][innerCols]
                for xc in innerCols..<extInnerCols {
                    field[yr + 1][xc + 1] = rightEdge
                }
            }
        }

        // Three separable Gaussian-like smoothing passes keeping zero perimeter intact
        field = smoothField(field, passes: 3)

        let chartedMaxC: Int = {
            if let pos = cutoffPos {
                return min(innerCols, (pos.col + 1) * 2)
            }
            return innerCols
        }()
        var smoothPeak = 0.0
        for r in 1..<(rows - 1) {
            for c in 1...max(1, chartedMaxC) {
                let v = field[r][c]
                if v > smoothPeak { smoothPeak = v }
            }
        }
        guard smoothPeak > 0.01 else {
            return ContourFieldResult(levels: [], peaks: [], maxHours: maxRawHours, cutoffNormX: cutoffNormX)
        }

        let ratios: [Double] = (0..<levelCount).map { idx in
            levelCount == 1
                ? 0.5
                : 0.12 + (0.78 * Double(idx)) / Double(levelCount - 1)
        }

        var levels: [ContourLevel] = []
        for (idx, ratio) in ratios.enumerated() {
            let threshold = smoothPeak * ratio
            let segs = marchingSquaresSegments(
                field: field,
                threshold: threshold,
                innerCols: innerCols,
                innerRows: innerRows,
                clampMaxX: cutoffPos == nil
            )
            levels.append(ContourLevel(level: idx, thresholdHours: threshold, segments: segs))
        }

        // Pick up to 3 well-separated high-elevation peaks strictly from charted days
        var candidates: [(col: Int, row: Int, hours: Double, key: String)] = []
        for r in 0..<rowsRaw {
            for c in 0..<colsRaw {
                guard !isFuture(col: c, row: r) else { continue }
                let key = rawKeys[r][c]
                guard !key.isEmpty else { continue }
                if let cutoffKey = activeCutoffKey, key > cutoffKey { continue }
                let hrs = rawGrid[r][c]
                guard hrs >= 0.5 else { continue }
                candidates.append((c, r, hrs, key))
            }
        }
        candidates.sort { $0.hours > $1.hours }

        var peaks: [ContourPeak] = []
        for cand in candidates {
            let nx = (Double(cand.col) + 0.5) / Double(colsRaw)
            let ny = (Double(cand.row) + 0.5) / Double(rowsRaw)
            if peaks.allSatisfy({ abs($0.x - nx) >= 0.16 }) {
                peaks.append(ContourPeak(x: nx, y: ny, hours: cand.hours, dayKey: cand.key))
                if peaks.count == 3 { break }
            }
        }

        return ContourFieldResult(
            levels: levels,
            peaks: peaks,
            maxHours: maxRawHours,
            cutoffNormX: cutoffNormX
        )
    }

    private static func smoothField(_ input: [[Double]], passes: Int) -> [[Double]] {
        let rows = input.count
        let cols = input.first?.count ?? 0
        guard rows > 2, cols > 2 else { return input }
        var current = input
        for _ in 0..<passes {
            var temp = current
            for r in 1..<(rows - 1) {
                for c in 1..<(cols - 1) {
                    temp[r][c] = 0.25 * current[r][c - 1] + 0.5 * current[r][c] + 0.25 * current[r][c + 1]
                }
            }
            var next = temp
            for r in 1..<(rows - 1) {
                for c in 1..<(cols - 1) {
                    next[r][c] = 0.25 * temp[r - 1][c] + 0.5 * temp[r][c] + 0.25 * temp[r + 1][c]
                }
            }
            current = next
        }
        return current
    }

    private static func marchingSquaresSegments(
        field: [[Double]],
        threshold: Double,
        innerCols: Int,
        innerRows: Int,
        clampMaxX: Bool
    ) -> [Segment2D] {
        let rows = field.count
        let cols = field.first?.count ?? 0
        guard rows >= 2, cols >= 2 else { return [] }

        let xDenom = Double(max(1, innerCols))
        let yDenom = Double(max(1, innerRows))

        func normX(_ gridC: Double) -> Double {
            let raw = max(0.0, (gridC - 0.5) / xDenom)
            return clampMaxX ? min(1.0, raw) : raw
        }
        func normY(_ gridR: Double) -> Double {
            min(1.0, max(0.0, (gridR - 0.5) / yDenom))
        }
        func interp(_ v1: Double, _ v2: Double) -> Double {
            let dv = v2 - v1
            if abs(dv) < 1e-9 { return 0.5 }
            return min(1.0, max(0.0, (threshold - v1) / dv))
        }

        var segments: [Segment2D] = []
        for r in 0..<(rows - 1) {
            for c in 0..<(cols - 1) {
                let tl = field[r][c]
                let tr = field[r][c + 1]
                let br = field[r + 1][c + 1]
                let bl = field[r + 1][c]

                let mask = (tl >= threshold ? 8 : 0)
                    | (tr >= threshold ? 4 : 0)
                    | (br >= threshold ? 2 : 0)
                    | (bl >= threshold ? 1 : 0)
                if mask == 0 || mask == 15 { continue }

                let fc = Double(c)
                let fr = Double(r)
                let top    = Point2D(x: normX(fc + interp(tl, tr)), y: normY(fr))
                let right  = Point2D(x: normX(fc + 1.0),             y: normY(fr + interp(tr, br)))
                let bottom = Point2D(x: normX(fc + interp(bl, br)), y: normY(fr + 1.0))
                let left   = Point2D(x: normX(fc),                   y: normY(fr + interp(tl, bl)))

                switch mask {
                case 1:  segments.append(Segment2D(a: left,   b: bottom))
                case 2:  segments.append(Segment2D(a: bottom, b: right))
                case 3:  segments.append(Segment2D(a: left,   b: right))
                case 4:  segments.append(Segment2D(a: top,    b: right))
                case 5:
                    let center = (tl + tr + br + bl) * 0.25
                    if center >= threshold {
                        segments.append(Segment2D(a: left, b: top))
                        segments.append(Segment2D(a: bottom, b: right))
                    } else {
                        segments.append(Segment2D(a: left, b: bottom))
                        segments.append(Segment2D(a: top, b: right))
                    }
                case 6:  segments.append(Segment2D(a: top,    b: bottom))
                case 7:  segments.append(Segment2D(a: left,   b: top))
                case 8:  segments.append(Segment2D(a: left,   b: top))
                case 9:  segments.append(Segment2D(a: top,    b: bottom))
                case 10:
                    let center = (tl + tr + br + bl) * 0.25
                    if center >= threshold {
                        segments.append(Segment2D(a: left, b: bottom))
                        segments.append(Segment2D(a: top, b: right))
                    } else {
                        segments.append(Segment2D(a: left, b: top))
                        segments.append(Segment2D(a: bottom, b: right))
                    }
                case 11: segments.append(Segment2D(a: top,    b: right))
                case 12: segments.append(Segment2D(a: left,   b: right))
                case 13: segments.append(Segment2D(a: bottom, b: right))
                case 14: segments.append(Segment2D(a: left,   b: bottom))
                default: break
                }
            }
        }
        return segments
    }

    // MARK: 4. Plan: Orbital Phase Gauge

    public static let orbitalStartAngle: Double = 0.75 * Double.pi
    public static let orbitalEndAngle: Double = 2.25 * Double.pi

    public static func orbitalAngleRad(fraction: Double) -> Double {
        guard fraction.isFinite else { return orbitalStartAngle }
        let clamped = min(1.0, max(0.0, fraction))
        return orbitalStartAngle + clamped * 1.5 * Double.pi
    }

    public static func orbitalGaugeAngles(
        remainingFraction: Double,
        paceExpectedRemainingFraction: Double?,
        isOverPaceWarning: Bool
    ) -> OrbitalGaugeAngles {
        let safeRem = remainingFraction.isFinite ? remainingFraction : 0.0
        let safePace = paceExpectedRemainingFraction.flatMap { $0.isFinite ? $0 : nil }
        let remEnd = orbitalAngleRad(fraction: safeRem)
        let paceAng = safePace.map { orbitalAngleRad(fraction: $0) }
        let deficit: Bool = {
            if isOverPaceWarning { return true }
            if let exp = safePace {
                return safeRem < exp - 0.005
            }
            return false
        }()
        return OrbitalGaugeAngles(
            startAngle: orbitalStartAngle,
            endAngle: orbitalEndAngle,
            remainingEndAngle: remEnd,
            paceAngle: paceAng,
            isDeficit: deficit
        )
    }

    // MARK: 5. Live Sessions: Agent Telemetry Radar

    public static func buildSessionRadarLayout(
        sessions: [SessionInfo],
        labels: [String: String]
    ) -> SessionRadarLayout {
        guard !sessions.isEmpty else {
            return SessionRadarLayout(hubs: [], nodes: [])
        }

        // Group sessions by workspace cwd deterministically
        var grouped: [String: [SessionInfo]] = [:]
        for s in sessions {
            grouped[s.cwd, default: []].append(s)
        }
        let sortedCwds = grouped.keys.sorted { a, b in
            let ca = grouped[a]?.count ?? 0
            let cb = grouped[b]?.count ?? 0
            if ca != cb { return ca > cb }
            return a < b
        }

        let hubAnchors = computeHubAnchors(count: sortedCwds.count)
        var hubs: [RadarHub] = []
        var hubByCwd: [String: RadarHub] = [:]
        for (idx, cwd) in sortedCwds.enumerated() {
            let label = labels[cwd] ?? SessionLogic.basename(cwd)
            let hub = RadarHub(id: cwd, label: label, pos: hubAnchors[idx])
            hubs.append(hub)
            hubByCwd[cwd] = hub
        }

        // Pass 1: Place every session on a deterministic orbit around its workspace hub
        var posById: [String: Point2D] = [:]
        var draftNodes: [(session: SessionInfo, hub: RadarHub, pos: Point2D)] = []
        for (hIdx, cwd) in sortedCwds.enumerated() {
            guard let hub = hubByCwd[cwd] else { continue }
            let members = (grouped[cwd] ?? []).sorted { a, b in
                if a.status != b.status {
                    return statusSortRank(a.status) < statusSortRank(b.status)
                }
                return a.sessionId < b.sessionId
            }
            let total = members.count
            let baseAngle = -Double.pi * 0.4 + Double(hIdx) * 1.15
            for (mIdx, s) in members.enumerated() {
                let angle = baseAngle + (Double(mIdx) / Double(max(1, total))) * 2.0 * Double.pi
                let rx = (total == 1) ? 0.085 : 0.115
                let ry = (total == 1) ? 0.145 : 0.195
                let px = min(0.92, max(0.08, hub.pos.x + cos(angle) * rx))
                let py = min(0.82, max(0.18, hub.pos.y + sin(angle) * ry))
                let pt = Point2D(x: px, y: py)
                posById[s.sessionId] = pt
                draftNodes.append((s, hub, pt))
            }
        }

        // Pass 2: Resolve parentSessionId links & surface tags
        let nodes: [RadarNode] = draftNodes.map { entry in
            let parentPos = entry.session.parentSessionId.flatMap { posById[$0] }
            let surfaceCode: String? = {
                switch SessionSurfaceBadge.from(entrypoint: entry.session.entrypoint, surface: entry.session.surface) {
                case .cli:     return "CLI"
                case .desktop: return "DESK"
                case .ide:     return "IDE"
                case .none:    return nil
                }
            }()
            return RadarNode(
                id: entry.session.sessionId,
                session: entry.session,
                workspaceLabel: entry.hub.label,
                surfaceCode: surfaceCode,
                hubPos: entry.hub.pos,
                pos: entry.pos,
                parentNodePos: parentPos
            )
        }

        return SessionRadarLayout(hubs: hubs, nodes: nodes)
    }

    private static func computeHubAnchors(count: Int) -> [Point2D] {
        switch count {
        case 0:
            return []
        case 1:
            return [Point2D(x: 0.46, y: 0.52)]
        case 2:
            return [Point2D(x: 0.28, y: 0.50), Point2D(x: 0.72, y: 0.50)]
        case 3:
            return [Point2D(x: 0.23, y: 0.54), Point2D(x: 0.52, y: 0.34), Point2D(x: 0.78, y: 0.56)]
        case 4:
            return [
                Point2D(x: 0.24, y: 0.36),
                Point2D(x: 0.74, y: 0.36),
                Point2D(x: 0.26, y: 0.66),
                Point2D(x: 0.76, y: 0.66),
            ]
        default:
            return (0..<count).map { idx in
                let cols = min(3, count)
                let row = idx / cols
                let col = idx % cols
                let totalRows = (count + cols - 1) / cols
                let x = 0.22 + (Double(col) / Double(max(1, cols - 1))) * 0.56
                let y = totalRows == 1
                    ? 0.50
                    : 0.32 + (Double(row) / Double(max(1, totalRows - 1))) * 0.38
                return Point2D(x: x, y: y)
            }
        }
    }

    private static func statusSortRank(_ status: SessionStatus) -> Int {
        switch status {
        case .waiting: return 0
        case .busy:    return 1
        case .idle:    return 2
        case .shell:   return 3
        case .unknown: return 4
        }
    }

    // MARK: - 6. Deterministic Geometric Hit-Testing (Hover & Tap Accuracy)

    /// Exact borehole stratum hit-test from normalized vertical position `ny ∈ [0, 1]`.
    public static func hitTestBoreholeSlice(
        normalizedY: Double,
        slices: [BoreholeSlice]
    ) -> String? {
        guard !slices.isEmpty, normalizedY.isFinite, normalizedY >= 0.0, normalizedY <= 1.0 else { return nil }
        for (idx, slice) in slices.enumerated() {
            let isLast = (idx == slices.count - 1)
            if normalizedY >= slice.yStart && (normalizedY < slice.yEnd || (isLast && normalizedY <= slice.yEnd)) {
                return slice.id
            }
        }
        return slices.last?.id
    }

    /// Nearest vertical label hit-test (used by FoldedTokenFlowChart relaxed left/right label columns).
    public static func hitTestLabelCenters(
        y: Double,
        centers: [Double],
        ids: [String],
        maxDistance: Double = 11.0
    ) -> String? {
        let count = min(centers.count, ids.count)
        guard count > 0, y.isFinite, maxDistance.isFinite, maxDistance > 0 else { return nil }
        var bestId: String? = nil
        var bestDist = maxDistance
        for i in 0..<count {
            guard centers[i].isFinite else { continue }
            let d = abs(y - centers[i])
            if d <= bestDist {
                bestDist = d
                bestId = ids[i]
            }
        }
        return bestId
    }

    /// Nearest radar node hit-test in viewport pixel space.
    public static func hitTestRadarNode(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        nodes: [RadarNode],
        maxRadius: Double = 18.0
    ) -> RadarNode? {
        guard x.isFinite, y.isFinite,
              width.isFinite, height.isFinite, maxRadius.isFinite,
              width > 0, height > 0, maxRadius > 0,
              !nodes.isEmpty else { return nil }
        var best: RadarNode? = nil
        var bestDist = maxRadius
        for node in nodes {
            let nx = node.pos.x * width
            let ny = node.pos.y * height
            let d = hypot(x - nx, y - ny)
            if d <= bestDist {
                bestDist = d
                best = node
            }
        }
        return best
    }

    /// Map pointer coordinates inside the Year Topographic Contour plot (respecting `padY`)
    /// to `(col ∈ 0...52, row ∈ 0...6, normX ∈ [0,1], normY ∈ [0,1])`.
    public static func yearContourCell(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        padY: Double
    ) -> (col: Int, row: Int, normX: Double, normY: Double)? {
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, padY.isFinite,
              width > 0, height > 0 else { return nil }
        let innerH = max(1.0, height - padY * 2.0)
        guard innerH.isFinite else { return nil }
        let rawNX = x / width
        let rawNY = (y - padY) / innerH
        guard rawNX.isFinite, rawNY.isFinite else { return nil }
        let nx = min(0.9999, max(0.0, rawNX))
        let ny = min(0.9999, max(0.0, rawNY))
        let col = min(52, max(0, Int(nx * 53.0)))
        let row = min(6, max(0, Int(ny * 7.0)))
        return (col: col, row: row, normX: nx, normY: ny)
    }
}
