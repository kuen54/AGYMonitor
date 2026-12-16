import Foundation
import Testing
@testable import AGYCore

@Suite("Core_Instruments")
struct InstrumentTests {

    @Test("TelemetryVisualMode defaults cleanly and toggles between instrument and classic")
    func visualModeToggle() {
        #expect(TelemetryVisualMode.allCases == [.instrument, .classic])
        #expect(TelemetryVisualMode.instrument.toggled == .classic)
        #expect(TelemetryVisualMode.classic.toggled == .instrument)
    }

    @Test("Topographic ridges stay bounded in [0, 1], align flush edge-to-edge, preserve exact peak day, and stack layers monotonically")
    func topographicRidges() throws {
        let empty = InstrumentMath.buildTopographicRidges(dailyValues: [])
        #expect(empty.layers.isEmpty)
        #expect(empty.peakIndex == nil)

        let zeroOnly = InstrumentMath.buildTopographicRidges(dailyValues: [0, 0, 0])
        #expect(zeroOnly.layers.isEmpty)

        let daily: [Double] = [10, 40, 250, 90, 15, 0, 120]
        let ridge = InstrumentMath.buildTopographicRidges(dailyValues: daily, layerCount: 6, samplesPerDay: 4)
        #expect(ridge.peakIndex == 2)
        #expect(abs(ridge.peakValue - 250) < 0.001)
        #expect(ridge.layers.count == 6)
        #expect(ridge.dayAnchors.count == daily.count)
        #expect(abs(ridge.dayAnchors[2].y - 1.0) < 0.0001)

        // Edge anchors sit strictly flush at x = 0.0 and x = 1.0
        let firstAnchor = try #require(ridge.dayAnchors.first)
        let lastAnchor = try #require(ridge.dayAnchors.last)
        #expect(firstAnchor.x == 0.0)
        #expect(lastAnchor.x == 1.0)
        #expect(abs(firstAnchor.y - (10.0 / 250.0)) < 1e-12)
        #expect(abs(lastAnchor.y - (120.0 / 250.0)) < 1e-12)

        // Crest (layer 0) endpoints match anchors exactly — zero * 0.65 fake edge drop-off
        let crest = try #require(ridge.layers.first?.points)
        let crestFirst = try #require(crest.first)
        let crestLast = try #require(crest.last)
        #expect(crestFirst == firstAnchor)
        #expect(crestLast == lastAnchor)
        #expect(crest.count == (daily.count - 1) * 4 + 1)

        // Strictly increasing X and bounded Y across every layer, with monotone zero-overshoot segments
        for layer in ridge.layers {
            for pt in layer.points {
                #expect(pt.x >= 0.0 && pt.x <= 1.0)
                #expect(pt.y >= 0.0 && pt.y <= 1.0)
            }
            for i in 1..<layer.points.count {
                #expect(layer.points[i].x > layer.points[i - 1].x)
            }
        }
        for segIdx in 0..<(daily.count - 1) {
            let y0 = ridge.dayAnchors[segIdx].y
            let y1 = ridge.dayAnchors[segIdx + 1].y
            let lo = min(y0, y1) - 1e-9
            let hi = max(y0, y1) + 1e-9
            for s in 0...4 {
                let pt = crest[segIdx * 4 + s]
                #expect(pt.y >= lo && pt.y <= hi)
            }
        }

        // Lower contour factors sit underneath or equal to upper contour layers
        let topPts = ridge.layers[0].points
        let bottomPts = ridge.layers[5].points
        #expect(topPts.count == bottomPts.count)
        for idx in topPts.indices {
            #expect(bottomPts[idx].y <= topPts[idx].y + 1e-9)
        }
    }

    @Test("Topographic ridges preserve full edge height when Day 1 and/or Last Day are peaks and center single-day months")
    func topographicRidgeEdgeCases() throws {
        // Both Day 1 and Last Day are peaks (1.0) — must stay at y == 1.0 on both edges (no * 0.65 drop-off)
        let bothEdgePeaks = InstrumentMath.buildTopographicRidges(
            dailyValues: [200, 50, 20, 80, 200],
            layerCount: 3,
            samplesPerDay: 4
        )
        #expect(bothEdgePeaks.dayAnchors.first == Point2D(x: 0.0, y: 1.0))
        #expect(bothEdgePeaks.dayAnchors.last == Point2D(x: 1.0, y: 1.0))
        let bothCrest = try #require(bothEdgePeaks.layers.first?.points)
        #expect(bothCrest.first == Point2D(x: 0.0, y: 1.0))
        #expect(bothCrest.last == Point2D(x: 1.0, y: 1.0))

        // Day 1 peak only
        let day1Peak = InstrumentMath.buildTopographicRidges(dailyValues: [100, 40, 10])
        #expect(day1Peak.peakIndex == 0)
        #expect(day1Peak.dayAnchors.first == Point2D(x: 0.0, y: 1.0))
        #expect(day1Peak.layers.first?.points.first == Point2D(x: 0.0, y: 1.0))
        #expect(day1Peak.layers.first?.points.last == Point2D(x: 1.0, y: 0.1))

        // Last Day peak only (repro shape: quiet start, high ending day)
        var lastDayHigh = [Double](repeating: 0, count: 30)
        lastDayHigh[18] = 80
        lastDayHigh[29] = 100
        let lastPeak = InstrumentMath.buildTopographicRidges(dailyValues: lastDayHigh)
        #expect(lastPeak.peakIndex == 29)
        #expect(lastPeak.dayAnchors.first == Point2D(x: 0.0, y: 0.0))
        #expect(lastPeak.dayAnchors.last == Point2D(x: 1.0, y: 1.0))
        #expect(lastPeak.layers.first?.points.first == Point2D(x: 0.0, y: 0.0))
        #expect(lastPeak.layers.first?.points.last == Point2D(x: 1.0, y: 1.0))

        // Two-day month: anchors at 0.0 and 1.0, crest starts/ends strictly at anchors
        let twoDay = InstrumentMath.buildTopographicRidges(dailyValues: [30, 60], samplesPerDay: 4)
        #expect(twoDay.dayAnchors == [Point2D(x: 0.0, y: 0.5), Point2D(x: 1.0, y: 1.0)])
        #expect(twoDay.layers.first?.points.first == Point2D(x: 0.0, y: 0.5))
        #expect(twoDay.layers.first?.points.last == Point2D(x: 1.0, y: 1.0))

        // Single-day month (n == 1): anchor at x == 0.5, flat crest spanning [0.0, 0.5, 1.0]
        let singleDay = InstrumentMath.buildTopographicRidges(dailyValues: [42.0])
        #expect(singleDay.peakIndex == 0)
        #expect(singleDay.dayAnchors == [Point2D(x: 0.5, y: 1.0)])
        #expect(singleDay.layers.first?.points == [
            Point2D(x: 0.0, y: 1.0),
            Point2D(x: 0.5, y: 1.0),
            Point2D(x: 1.0, y: 1.0),
        ])
    }

    @Test("normalizedDayX and nearestDay map edge-to-edge boundaries, midpoints, single-day, clamping, and non-finite inputs")
    func edgeToEdgeDayCoordinateHelpers() {
        // daysInMonth <= 1
        for invalidCount in [-5, 0, 1] {
            #expect(InstrumentMath.normalizedDayX(day: 1, daysInMonth: invalidCount) == 0.5)
            #expect(InstrumentMath.normalizedDayX(day: 15, daysInMonth: invalidCount) == 0.5)
            #expect(InstrumentMath.nearestDay(normalizedX: 0.0, daysInMonth: invalidCount) == 1)
            #expect(InstrumentMath.nearestDay(normalizedX: 0.5, daysInMonth: invalidCount) == 1)
            #expect(InstrumentMath.nearestDay(normalizedX: 1.0, daysInMonth: invalidCount) == 1)
            #expect(InstrumentMath.nearestDay(normalizedX: .nan, daysInMonth: invalidCount) == 1)
        }

        // Standard 30-day & 31-day boundaries and midpoints
        #expect(InstrumentMath.normalizedDayX(day: 1, daysInMonth: 30) == 0.0)
        #expect(InstrumentMath.normalizedDayX(day: 30, daysInMonth: 30) == 1.0)
        #expect(abs(InstrumentMath.normalizedDayX(day: 15, daysInMonth: 30) - (14.0 / 29.0)) < 1e-12)
        #expect(InstrumentMath.normalizedDayX(day: 1, daysInMonth: 31) == 0.0)
        #expect(InstrumentMath.normalizedDayX(day: 16, daysInMonth: 31) == 0.5)
        #expect(InstrumentMath.normalizedDayX(day: 31, daysInMonth: 31) == 1.0)

        // Day clamping in normalizedDayX
        #expect(InstrumentMath.normalizedDayX(day: -10, daysInMonth: 30) == 0.0)
        #expect(InstrumentMath.normalizedDayX(day: 0, daysInMonth: 30) == 0.0)
        #expect(InstrumentMath.normalizedDayX(day: 31, daysInMonth: 30) == 1.0)
        #expect(InstrumentMath.normalizedDayX(day: 999, daysInMonth: 30) == 1.0)

        // Exact round-trip for every day across 2, 28, 29, 30, 31-day months
        for daysInMonth in [2, 28, 29, 30, 31] {
            for day in 1...daysInMonth {
                let nx = InstrumentMath.normalizedDayX(day: day, daysInMonth: daysInMonth)
                #expect(nx >= 0.0 && nx <= 1.0)
                #expect(InstrumentMath.nearestDay(normalizedX: nx, daysInMonth: daysInMonth) == day)
            }
        }

        // Midpoint and boundary rounding in nearestDay
        #expect(InstrumentMath.nearestDay(normalizedX: 0.0, daysInMonth: 31) == 1)
        #expect(InstrumentMath.nearestDay(normalizedX: 0.5, daysInMonth: 31) == 16)
        #expect(InstrumentMath.nearestDay(normalizedX: 1.0, daysInMonth: 31) == 31)
        #expect(InstrumentMath.nearestDay(normalizedX: 0.5, daysInMonth: 30) == 16) // 14.5 rounds to 15 -> day 16
        #expect(InstrumentMath.nearestDay(normalizedX: 0.49, daysInMonth: 2) == 1)
        #expect(InstrumentMath.nearestDay(normalizedX: 0.5, daysInMonth: 2) == 2)

        // Out-of-bounds clamping and non-finite inputs in nearestDay
        #expect(InstrumentMath.nearestDay(normalizedX: -0.25, daysInMonth: 30) == 1)
        #expect(InstrumentMath.nearestDay(normalizedX: 1.25, daysInMonth: 30) == 30)
        #expect(InstrumentMath.nearestDay(normalizedX: .nan, daysInMonth: 30) == 1)
        #expect(InstrumentMath.nearestDay(normalizedX: .infinity, daysInMonth: 30) == 1)
        #expect(InstrumentMath.nearestDay(normalizedX: -.infinity, daysInMonth: 30) == 1)
    }

    @Test("Magnetic hover locks to the exact node throughout the inclusive deadzone", arguments: [28, 29, 30, 31])
    func magneticDayLock(days: Int) {
        let step = 1.0 / Double(days - 1)
        for day in 1...days {
            let center = InstrumentMath.normalizedDayX(day: day, daysInMonth: days)
            for offset in [-0.34, -0.33, 0, 0.33, 0.34] {
                let snap = InstrumentMath.magneticSnapDayPosition(normalizedX: center + offset * step, daysInMonth: days)
                #expect(snap.snappedDay == day)
                #expect(snap.snappedNormalizedX == center)
                #expect(snap.isLockedToNode)
                #expect(snap.blendToNeighbor == 0)
            }
        }
    }

    @Test("Magnetic pull is symmetric, monotone, bounded and halfway eased at 0.42 steps")
    func magneticDayPull() {
        let step = 1.0 / 30.0
        let center = InstrumentMath.normalizedDayX(day: 16, daysInMonth: 31)
        for sign in [-1.0, 1.0] {
            var previous = 0.0
            for offset in [0.35, 0.38, 0.42, 0.46, 0.499999] {
                let snap = InstrumentMath.magneticSnapDayPosition(normalizedX: center + sign * offset * step, daysInMonth: 31)
                let pull = sign * (snap.snappedNormalizedX - center) / step
                #expect(snap.snappedDay == 16)
                #expect(!snap.isLockedToNode)
                #expect(pull > previous && pull <= 0.22)
                #expect(abs(pull - 0.22 * snap.blendToNeighbor) < 1e-12)
                if offset == 0.42 {
                    #expect(abs(snap.blendToNeighbor - 0.5) < 1e-12)
                    #expect(abs(pull - 0.11) < 1e-12)
                }
                previous = pull
            }
        }
    }

    @Test("Magnetic crossover follows nearestDay at the midpoint and relocks at the next deadzone")
    func magneticDayCrossover() {
        let before = InstrumentMath.magneticSnapDayPosition(normalizedX: 0.5.nextDown, daysInMonth: 2)
        let midpoint = InstrumentMath.magneticSnapDayPosition(normalizedX: 0.5, daysInMonth: 2)
        let after = InstrumentMath.magneticSnapDayPosition(normalizedX: 0.67, daysInMonth: 2)
        #expect(before.snappedDay == 1 && before.snappedNormalizedX < 0.5)
        #expect(midpoint.snappedDay == 2 && midpoint.snappedNormalizedX == 0.78)
        #expect(!midpoint.isLockedToNode && midpoint.blendToNeighbor == 1)
        #expect(after.snappedDay == 2 && after.snappedNormalizedX == 1)
        #expect(after.isLockedToNode && after.blendToNeighbor == 0)
    }

    @Test("Magnetic hover safely clamps invalid days, nonfinite coordinates and plot edges")
    func magneticDayEdges() {
        let first = InstrumentMath.magneticSnapDayPosition(normalizedX: 0, daysInMonth: 31)
        let last = InstrumentMath.magneticSnapDayPosition(normalizedX: 1, daysInMonth: 31)
        #expect(first.snappedDay == 1 && first.snappedNormalizedX == 0 && first.isLockedToNode)
        #expect(last.snappedDay == 31 && last.snappedNormalizedX == 1 && last.isLockedToNode)
        for days in [-1, 0, 1] {
            #expect(InstrumentMath.magneticSnapDayPosition(normalizedX: 0.9, daysInMonth: days) == first)
        }
        for x in [Double.nan, .infinity, -.infinity, -0.1] {
            #expect(InstrumentMath.magneticSnapDayPosition(normalizedX: x, daysInMonth: 31) == first)
        }
        #expect(InstrumentMath.magneticSnapDayPosition(normalizedX: 1.5, daysInMonth: 31) == last)
    }

    @Test("Borehole slices normalize contiguous [0, 1] vertical bounds and enforce minimum slice height")
    func boreholeSlices() {
        #expect(InstrumentMath.buildBoreholeSlices(items: []).isEmpty)

        let items: [(id: String, value: Double)] = [
            ("carbon", 100.0),
            ("argon", 50.0),
            ("flash", 0.5),
            ("zero", 0.0),
        ]
        let slices = InstrumentMath.buildBoreholeSlices(items: items, minSliceFraction: 0.08)
        #expect(slices.count == 3)
        #expect(abs(slices.first!.yStart - 0.0) < 1e-9)
        #expect(abs(slices.last!.yEnd - 1.0) < 1e-9)

        // Even tiny positive flash row gets at least ~8% visual thickness
        let flash = slices[2]
        #expect(flash.id == "flash")
        #expect((flash.yEnd - flash.yStart) >= 0.08 - 1e-6)
        #expect(abs(slices.reduce(0.0) { $0 + $1.fraction } - 1.0) < 1e-9)
    }

    @Test("Folded Token Flow links all positive model channels within [0, 1] without crossing bounds")
    func tokenFlowLayout() {
        let m1 = ModelUsage(
            id: "carbon", name: "Carbon", cost: 100, messages: 20,
            inputTokens: 1_000_000, outputTokens: 200_000, cacheRead: 8_000_000, cacheWrite: 100_000
        )
        let m2 = ModelUsage(
            id: "flash", name: "Flash", cost: 5, messages: 10,
            inputTokens: 500_000, outputTokens: 50_000, cacheRead: 1_000_000, cacheWrite: 0
        )
        let flow = InstrumentMath.buildTokenFlowLayout(models: [m2, m1])
        #expect(flow.leftNodes.map(\.id) == ["carbon", "flash"])
        #expect(flow.rightNodes.count == 4)
        // carbon has 4 positive channels, flash has 3 -> 7 links
        #expect(flow.links.count == 7)

        for n in flow.leftNodes + flow.rightNodes {
            #expect(n.y0 >= 0.0 && n.y1 <= 1.0 && n.y1 > n.y0)
        }
        for l in flow.links {
            #expect(l.srcY0 >= 0.0 && l.srcY1 <= 1.0 && l.srcY1 > l.srcY0)
            #expect(l.dstY0 >= 0.0 && l.dstY1 <= 1.0 && l.dstY1 > l.dstY0)
        }
    }

    @Test("Density matrix quantizer maps 0 to 0 and positive ratios across 1...5")
    func densityQuantizer() {
        #expect(InstrumentMath.densityLevel(value: 0, maxValue: 100) == 0)
        #expect(InstrumentMath.densityLevel(value: -5, maxValue: 100) == 0)
        #expect(InstrumentMath.densityLevel(value: 1, maxValue: 100) == 1)
        #expect(InstrumentMath.densityLevel(value: 50, maxValue: 100) == 3)
        #expect(InstrumentMath.densityLevel(value: 100, maxValue: 100) == 5)
    }

    @Test("24h Polar Chronometer maps 00h/06h/12h/18h accurately, pads tiny arcs, and hit-tests cleanly")
    func polarChronometerMath() {
        #expect(abs(InstrumentMath.polarAngle(secondsOfDay: 0) - (-Double.pi * 0.5)) < 1e-6)
        #expect(abs(InstrumentMath.polarAngle(secondsOfDay: 21_600) - 0.0) < 1e-6)
        #expect(abs(InstrumentMath.polarAngle(secondsOfDay: 43_200) - (Double.pi * 0.5)) < 1e-6)
        #expect(abs(InstrumentMath.polarAngle(secondsOfDay: 64_800) - Double.pi) < 1e-6)

        let iv1 = ActiveInterval(startSec: 21_600, endSec: 21_660, model: "carbon") // 1 min -> padded
        let dayKey = "2026-11-16"
        let arcs = InstrumentMath.buildPolarWeekArcs(
            dayKeys: [dayKey, "2026-11-17"],
            days: [dayKey: DayTimeUsage(intervals: [iv1], totalSeconds: 60)],
            monthPrefix: "2026-11-"
        )
        #expect(arcs.count == 1)
        #expect(arcs[0].endAngle - arcs[0].startAngle >= (420.0 / 86400.0) * 2.0 * Double.pi - 1e-6)

        // Point right at outer ring (dayIndex = 0, radius = 90) & 06:00 angle (dx = 90, dy = 0)
        let hit = InstrumentMath.hitTestPolarArc(
            dx: 90, dy: 0, outerRadius: 90, ringStep: 10, ringCount: 7, arcs: arcs
        )
        #expect(hit?.dayKey == dayKey)
        // Center miss
        let miss = InstrumentMath.hitTestPolarArc(
            dx: 5, dy: 0, outerRadius: 90, ringStep: 10, ringCount: 7, arcs: arcs
        )
        #expect(miss == nil)
    }

    @Test("Year Marching-Squares field emits closed bounded segments and spaced [H] peaks")
    func yearContourField() {
        let empty = InstrumentMath.buildYearContourField(days: [:], year: 2026)
        #expect(empty.levels.isEmpty)
        #expect(empty.peaks.isEmpty)

        let days: [String: Int] = [
            "2026-03-10": 18_000,
            "2026-03-11": 28_800, // 8h peak
            "2026-03-12": 21_600,
            "2026-09-15": 25_200, // 7h secondary peak far in X
            "2026-09-16": 19_000,
        ]
        let contour = InstrumentMath.buildYearContourField(days: days, year: 2026, levelCount: 5)
        #expect(contour.levels.count == 5)
        #expect(abs(contour.maxHours - 8.0) < 0.001)
        #expect(contour.peaks.count == 2)
        #expect(abs(contour.peaks[0].x - contour.peaks[1].x) >= 0.16)
        let totalSegments = contour.levels.reduce(0) { $0 + $1.segments.count }
        #expect(totalSegments > 10)
        for lvl in contour.levels {
            for seg in lvl.segments {
                #expect(seg.a.x >= 0.0 && seg.a.x <= 1.0 && seg.a.y >= 0.0 && seg.a.y <= 1.0)
                #expect(seg.b.x >= 0.0 && seg.b.x <= 1.0 && seg.b.y >= 0.0 && seg.b.y <= 1.0)
            }
        }
    }

    @Test("Orbital gauge angles sweep 270 deg and flag burn deficits")
    func orbitalGaugeMath() {
        let zero = InstrumentMath.orbitalAngleRad(fraction: 0.0)
        let full = InstrumentMath.orbitalAngleRad(fraction: 1.0)
        #expect(abs((full - zero) - 1.5 * Double.pi) < 1e-6)

        let deficit = InstrumentMath.orbitalGaugeAngles(
            remainingFraction: 0.36,
            paceExpectedRemainingFraction: 0.76,
            isOverPaceWarning: true
        )
        #expect(deficit.isDeficit == true)
        #expect(deficit.paceAngle != nil)

        let safe = InstrumentMath.orbitalGaugeAngles(
            remainingFraction: 0.78,
            paceExpectedRemainingFraction: 0.48,
            isOverPaceWarning: false
        )
        #expect(safe.isDeficit == false)
    }

    @Test("Session radar layout clamps all beacons inside viewport and wires parentSessionId links")
    func sessionRadarLayout() {
        let s1 = SessionInfo(pid: 1, sessionId: "coord", cwd: "/dev/app", status: .busy, entrypoint: "cli")
        let s2 = SessionInfo(
            pid: 2, sessionId: "worker", cwd: "/dev/app", status: .idle,
            entrypoint: "antigravity-ide", isInternal: true, parentSessionId: "coord"
        )
        let s3 = SessionInfo(pid: 3, sessionId: "wait", cwd: "/dev/other", status: .waiting, waitingFor: "permission prompt", entrypoint: "cli")

        let layout = InstrumentMath.buildSessionRadarLayout(
            sessions: [s1, s2, s3],
            labels: ["/dev/app": "App", "/dev/other": "Other"]
        )
        #expect(layout.hubs.count == 2)
        #expect(layout.nodes.count == 3)
        let workerNode = layout.nodes.first { $0.id == "worker" }
        #expect(workerNode?.parentNodePos != nil)
        #expect(workerNode?.surfaceCode == "IDE")
        for node in layout.nodes {
            #expect(node.pos.x >= 0.08 && node.pos.x <= 0.92)
            #expect(node.pos.y >= 0.18 && node.pos.y <= 0.82)
        }
    }

    @Test("Deterministic hit-testing selects exact Borehole stratum, Flow label, Radar node, and Year cell")
    func deterministicHitTesting() {
        // 1. Borehole stratum hit-test: top hits carbon, middle hits hydrogen, bottom hits claude
        let slices = InstrumentMath.buildBoreholeSlices(
            items: [("carbon", 15.2), ("argon", 3.4), ("neon", 4.4), ("hydrogen", 8.0), ("claude", 4.9)],
            minSliceFraction: 0.085
        )
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 0.02, slices: slices) == "carbon")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: slices[0].midY, slices: slices) == "carbon")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: slices[3].midY, slices: slices) == "hydrogen")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 0.99, slices: slices) == "claude")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: -0.1, slices: slices) == nil)
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 1.2, slices: slices) == nil)

        // 2. Relaxed flow label centers hit-test
        let centers = [14.0, 44.0, 74.0, 104.0]
        let ids = ["carbon", "hydrogen", "claude", "flash"]
        #expect(InstrumentMath.hitTestLabelCenters(y: 12.0, centers: centers, ids: ids) == "carbon")
        #expect(InstrumentMath.hitTestLabelCenters(y: 46.0, centers: centers, ids: ids) == "hydrogen")
        #expect(InstrumentMath.hitTestLabelCenters(y: 105.0, centers: centers, ids: ids) == "flash")
        #expect(InstrumentMath.hitTestLabelCenters(y: 140.0, centers: centers, ids: ids, maxDistance: 10.0) == nil)

        // 3. Radar node nearest hit-test
        let s1 = SessionInfo(pid: 1, sessionId: "a", cwd: "/dev/a", status: .busy, entrypoint: "cli")
        let s2 = SessionInfo(pid: 2, sessionId: "b", cwd: "/dev/b", status: .waiting, entrypoint: "cli")
        let radar = InstrumentMath.buildSessionRadarLayout(sessions: [s1, s2], labels: [:])
        let target = radar.nodes[0]
        let hit = InstrumentMath.hitTestRadarNode(
            x: target.pos.x * 392.0 + 3.0,
            y: target.pos.y * 152.0 - 2.0,
            width: 392.0,
            height: 152.0,
            nodes: radar.nodes,
            maxRadius: 18.0
        )
        #expect(hit?.id == target.id)
        let miss = InstrumentMath.hitTestRadarNode(
            x: 0.0, y: 0.0, width: 392.0, height: 152.0, nodes: radar.nodes, maxRadius: 8.0
        )
        #expect(miss == nil)

        // 4. Year contour cell accounts for padY
        let topCell = InstrumentMath.yearContourCell(x: 200.0, y: 16.0, width: 392.0, height: 184.0, padY: 16.0)
        #expect(topCell?.row == 0)
        let botCell = InstrumentMath.yearContourCell(x: 200.0, y: 167.0, width: 392.0, height: 184.0, padY: 16.0)
        #expect(botCell?.row == 6)
    }

    @Test("polarRingRadius follows linear 5+2 spacing with extra Fri-to-Sat weekend gap")
    func polarRingRadiusFivePlusTwo() {
        let outer = 82.0
        let step = 7.4
        let gap = 3.2

        let radii = (0..<7).map {
            InstrumentMath.polarRingRadius(dayIndex: $0, outerRadius: outer, ringStep: step, weekendGap: gap)
        }

        // Mon..Fri linear progression
        for idx in 0..<5 {
            #expect(abs(radii[idx] - (outer - Double(idx) * step)) < 1e-9)
        }
        for idx in 0..<4 {
            #expect(abs((radii[idx] - radii[idx + 1]) - step) < 1e-9)
        }

        // Fri (4) -> Sat (5) includes extra weekend gap
        #expect(abs((radii[4] - radii[5]) - (step + gap)) < 1e-9)

        // Sat (5) -> Sun (6) returns to linear step
        #expect(abs((radii[5] - radii[6]) - step) < 1e-9)
        #expect(abs(radii[6] - (outer - 6.0 * step - gap)) < 1e-9)

        // Default weekendGap == 0 matches pure linear spacing
        #expect(abs(InstrumentMath.polarRingRadius(dayIndex: 5, outerRadius: outer, ringStep: step) - (outer - 5.0 * step)) < 1e-9)
    }

    @Test("hitTestPolarArc with 5+2 weekendGap hits Mon/Fri/Sat/Sun accurately and rejects weekend gap")
    func hitTestPolarArcWithWeekendGap() {
        let outer = 82.0
        let step = 7.4
        let gap = 3.2
        let weekKeys = [
            "2026-11-16", // Mon (0)
            "2026-11-17", // Tue (1)
            "2026-11-18", // Wed (2)
            "2026-11-19", // Thu (3)
            "2026-11-20", // Fri (4)
            "2026-11-21", // Sat (5)
            "2026-11-22", // Sun (6)
        ]
        // Place a 05:30–06:30 arc (straddling 06:00 -> angle 0, positive +X axis) on every day
        let iv = ActiveInterval(startSec: 19_800, endSec: 23_400, model: "carbon")
        var dayMap: [String: DayTimeUsage] = [:]
        for key in weekKeys {
            dayMap[key] = DayTimeUsage(intervals: [iv], totalSeconds: 3600)
        }
        let arcs = InstrumentMath.buildPolarWeekArcs(
            dayKeys: weekKeys,
            days: dayMap,
            monthPrefix: "2026-11-"
        )

        // Direct hits on Mon (0), Fri (4), Sat (5), Sun (6)
        for targetIdx in [0, 4, 5, 6] {
            let r = InstrumentMath.polarRingRadius(dayIndex: targetIdx, outerRadius: outer, ringStep: step, weekendGap: gap)
            let hit = InstrumentMath.hitTestPolarArc(
                dx: r, dy: 0, outerRadius: outer, ringStep: step, ringCount: 7, weekendGap: gap, arcs: arcs
            )
            #expect(hit?.dayIndex == targetIdx)
            #expect(hit?.dayKey == weekKeys[targetIdx])
        }

        // No dead zone at midpoint between adjacent weekday rings (Mon & Tue)
        let rMon = InstrumentMath.polarRingRadius(dayIndex: 0, outerRadius: outer, ringStep: step, weekendGap: gap)
        let rTue = InstrumentMath.polarRingRadius(dayIndex: 1, outerRadius: outer, ringStep: step, weekendGap: gap)
        let midWeekdayHit = InstrumentMath.hitTestPolarArc(
            dx: (rMon + rTue) * 0.5, dy: 0, outerRadius: outer, ringStep: step, ringCount: 7, weekendGap: gap, arcs: arcs
        )
        #expect(midWeekdayHit != nil)

        // Midpoint inside the Fri->Sat weekend gap (distance 5.3 > 7.4 * 0.55 = 4.07) must be rejected
        let rFri = InstrumentMath.polarRingRadius(dayIndex: 4, outerRadius: outer, ringStep: step, weekendGap: gap)
        let rSat = InstrumentMath.polarRingRadius(dayIndex: 5, outerRadius: outer, ringStep: step, weekendGap: gap)
        let gapMidR = (rFri + rSat) * 0.5
        let gapHit = InstrumentMath.hitTestPolarArc(
            dx: gapMidR, dy: 0, outerRadius: outer, ringStep: step, ringCount: 7, weekendGap: gap, arcs: arcs
        )
        #expect(gapHit == nil)
    }

    @Test("buildYearContourField with cutoffDayKey sets cutoffNormX, excludes future peaks, and eliminates right-edge cliff")
    func yearContourFieldHonestCutoff() throws {
        let year = 2026
        let cutoffKey = "2026-11-18" // Wed in mid-November
        let startMonday = try #require(TimeLogic.yearGridStartMonday(year: year))
        let cutoffPos = try #require(TimeLogic.gridPosition(dayKey: cutoffKey, startMonday: startMonday))
        let expectedNormX = Double(cutoffPos.col + 1) / 53.0

        // Build a steady 6h/day plateau from Jan 1 through cutoffKey, plus a massive future spike
        // in December to verify future dates never leak into peaks or maxHours.
        var days: [String: Int] = [:]
        for col in 0..<53 {
            for row in 0..<7 {
                guard let key = TimeLogic.dayKey(col: col, row: row, startMonday: startMonday),
                      key.hasPrefix("2026-") else { continue }
                if key <= cutoffKey {
                    days[key] = 21_600 // 6.0h steady plateau
                }
            }
        }
        days["2026-12-10"] = 43_200 // 12.0h future day — must be ignored when cutoffKey is set

        let honest = InstrumentMath.buildYearContourField(
            days: days,
            year: year,
            levelCount: 5,
            cutoffDayKey: cutoffKey
        )
        let normX = try #require(honest.cutoffNormX)
        #expect(abs(normX - expectedNormX) < 1e-9)
        #expect(abs(honest.maxHours - 6.0) < 1e-6)
        #expect(!honest.peaks.isEmpty)
        for peak in honest.peaks {
            #expect(peak.dayKey <= cutoffKey)
            #expect(peak.x <= normX)
        }

        // Compare against un-clamped zero-padded future (without the Dec spike) to verify
        // Neumann right-boundary extension eliminates the artificial vertical cliff at cutoffNormX.
        var plateauOnly = days
        plateauOnly.removeValue(forKey: "2026-12-10")
        let zeroPadded = InstrumentMath.buildYearContourField(
            days: plateauOnly,
            year: year,
            levelCount: 5,
            cutoffDayKey: nil
        )
        let honestPlateau = InstrumentMath.buildYearContourField(
            days: plateauOnly,
            year: year,
            levelCount: 5,
            cutoffDayKey: cutoffKey
        )

        func countRightEdgeCliffSegments(_ field: ContourFieldResult, around cutX: Double) -> Int {
            var count = 0
            for lvl in field.levels {
                for seg in lvl.segments {
                    let mx = (seg.a.x + seg.b.x) * 0.5
                    let my = (seg.a.y + seg.b.y) * 0.5
                    let dx = abs(seg.b.x - seg.a.x)
                    let dy = abs(seg.b.y - seg.a.y)
                    if mx >= cutX - 0.05 && mx <= cutX + 0.02 && my >= 0.25 && my <= 0.75 && dy > dx {
                        count += 1
                    }
                }
            }
            return count
        }

        let zeroPaddedCliff = countRightEdgeCliffSegments(zeroPadded, around: expectedNormX)
        let honestCliff = countRightEdgeCliffSegments(honestPlateau, around: expectedNormX)
        #expect(zeroPaddedCliff >= 10)
        #expect(honestCliff == 0)
    }

    @Test("buildYearContourField returns nil cutoffNormX for past years, mismatched cutoff years, and Dec 31")
    func yearContourFieldPastAndCompleteYears() {
        let days2025: [String: Int] = [
            "2025-05-10": 18_000,
            "2025-05-11": 21_600,
        ]
        let pastNil = InstrumentMath.buildYearContourField(days: days2025, year: 2025, levelCount: 5, cutoffDayKey: nil)
        #expect(pastNil.cutoffNormX == nil)
        #expect(!pastNil.levels.isEmpty)

        // Cutoff belongs to 2026 while building 2025 -> ignored
        let mismatched = InstrumentMath.buildYearContourField(days: days2025, year: 2025, levelCount: 5, cutoffDayKey: "2026-11-18")
        #expect(mismatched.cutoffNormX == nil)
        #expect(mismatched == pastNil)

        // Cutoff on Dec 31 of the same year -> complete year, nil cutoffNormX
        let dec31 = InstrumentMath.buildYearContourField(days: days2025, year: 2025, levelCount: 5, cutoffDayKey: "2025-12-31")
        #expect(dec31.cutoffNormX == nil)
    }

    @Test("yearMonthlyHours aggregates 12 calendar months and ignores other years or negative seconds")
    func yearMonthlyHoursAggregation() {
        let days: [String: Int] = [
            "2026-01-02": 3_600,   // Jan +1.0h
            "2026-01-15": 5_400,   // Jan +1.5h -> 2.5h
            "2026-06-20": 10_800,  // Jun 3.0h
            "2026-12-31": 7_200,   // Dec 2.0h
            "2026-03-10": -3_600,  // negative -> ignored
            "2026-03-11": 0,       // zero -> ignored
            "2025-01-10": 36_000,  // other year -> ignored
            "2027-12-01": 14_400,  // other year -> ignored
            "2026-13-01": 3_600,   // invalid month -> ignored
            "2026-bad": 3_600,     // malformed -> ignored
        ]

        let monthly = InstrumentMath.yearMonthlyHours(days: days, year: 2026)
        #expect(monthly.count == 12)
        #expect(abs(monthly[0] - 2.5) < 1e-9)   // Jan
        #expect(abs(monthly[1] - 0.0) < 1e-9)   // Feb
        #expect(abs(monthly[2] - 0.0) < 1e-9)   // Mar
        #expect(abs(monthly[5] - 3.0) < 1e-9)   // Jun
        #expect(abs(monthly[11] - 2.0) < 1e-9)  // Dec
        #expect(abs(monthly.reduce(0.0, +) - 7.5) < 1e-9)
    }

    @Test("buildDayDiurnalBins splits multi-boundary, sub-bin, and clamped intervals accurately")
    func dayDiurnalBinsCalculation() {
        let intervals: [ActiveInterval] = [
            // Spans multiple 30-min boundaries: 09:15 (33_300) .. 11:45 (42_300) = 2.5h
            ActiveInterval(startSec: 33_300, endSec: 42_300, model: "carbon"),
            // Sub-bin interval inside bin 28 (14:00..14:30): 14:05 (50_700) .. 14:20 (51_600) = 0.25h
            ActiveInterval(startSec: 50_700, endSec: 51_600, model: "argon"),
            // Clamped across midnight start: -600 .. 900 -> 0 .. 900 = 0.25h in bin 0
            ActiveInterval(startSec: -600, endSec: 900, model: "flash"),
            // Clamped across midnight end: 85_500 .. 90_000 -> 85_500 .. 86_400 = 0.25h in bin 47
            ActiveInterval(startSec: 85_500, endSec: 90_000, model: "neon"),
            // Invalid / out-of-range / zero-length intervals (all ignored)
            ActiveInterval(startSec: -3_600, endSec: -600, model: nil),
            ActiveInterval(startSec: 86_400, endSec: 90_000, model: nil),
            ActiveInterval(startSec: 3_600, endSec: 3_600, model: nil),
            ActiveInterval(startSec: 7_200, endSec: 3_600, model: nil),
        ]

        let bins = InstrumentMath.buildDayDiurnalBins(intervals: intervals)
        #expect(bins.count == 48)
        for v in bins {
            #expect(v >= 0.0 && v <= 0.5 + 1e-12)
        }

        // Clamped start & end bins
        #expect(abs(bins[0] - 0.25) < 1e-9)
        #expect(abs(bins[47] - 0.25) < 1e-9)

        // Multi-boundary 09:15..11:45 -> bins 18..23
        #expect(abs(bins[17] - 0.0) < 1e-9)
        #expect(abs(bins[18] - 0.25) < 1e-9)
        #expect(abs(bins[19] - 0.50) < 1e-9)
        #expect(abs(bins[20] - 0.50) < 1e-9)
        #expect(abs(bins[21] - 0.50) < 1e-9)
        #expect(abs(bins[22] - 0.50) < 1e-9)
        #expect(abs(bins[23] - 0.25) < 1e-9)
        #expect(abs(bins[24] - 0.0) < 1e-9)

        // Sub-bin 14:05..14:20 -> bin 28
        #expect(abs(bins[27] - 0.0) < 1e-9)
        #expect(abs(bins[28] - 0.25) < 1e-9)
        #expect(abs(bins[29] - 0.0) < 1e-9)

        // Total active hours matches sum of clamped positive durations: 2.5 + 0.25 + 0.25 + 0.25 = 3.25h
        #expect(abs(bins.reduce(0.0, +) - 3.25) < 1e-9)

        // Custom bin count (24 one-hour bins) and zero bin count
        let hourly = InstrumentMath.buildDayDiurnalBins(intervals: [
            ActiveInterval(startSec: 3_600, endSec: 9_000, model: "carbon"), // 01:00..02:30
        ], binCount: 24)
        #expect(hourly.count == 24)
        #expect(abs(hourly[1] - 1.0) < 1e-9)
        #expect(abs(hourly[2] - 0.5) < 1e-9)
        #expect(InstrumentMath.buildDayDiurnalBins(intervals: intervals, binCount: 0).isEmpty)
    }

    @Test("buildMonthDiurnalProfile filters YYYY-MM-, sums across days, finds peak window, breaks ties deterministically, and handles empty months")
    func monthDiurnalProfileAggregation() {
        let days: [String: DayTimeUsage] = [
            // In-month (2026-11): heavy 14:00..16:00 (bins 28..31) + lighter 09:00..11:00 (bins 18..21)
            "2026-11-01": DayTimeUsage(
                intervals: [
                    ActiveInterval(startSec: 32_400, endSec: 39_600, model: "carbon"), // 09:00..11:00 (2h)
                    ActiveInterval(startSec: 50_400, endSec: 57_600, model: "carbon"), // 14:00..16:00 (2h)
                ],
                totalSeconds: 14_400
            ),
            "2026-11-15": DayTimeUsage(
                intervals: [
                    ActiveInterval(startSec: 50_400, endSec: 57_600, model: "hydrogen"), // 14:00..16:00 (2h)
                ],
                totalSeconds: 7_200
            ),
            "2026-11-30": DayTimeUsage(
                intervals: [
                    ActiveInterval(startSec: 52_200, endSec: 55_800, model: "claude"), // 14:30..15:30 (1h)
                ],
                totalSeconds: 3_600
            ),
            // Out-of-month / other-year / malformed keys — MUST be ignored
            "2026-10-31": DayTimeUsage(
                intervals: [ActiveInterval(startSec: 0, endSec: 28_800, model: "carbon")],
                totalSeconds: 28_800
            ),
            "2026-12-01": DayTimeUsage(
                intervals: [ActiveInterval(startSec: 0, endSec: 28_800, model: "carbon")],
                totalSeconds: 28_800
            ),
            "2025-11-15": DayTimeUsage(
                intervals: [ActiveInterval(startSec: 0, endSec: 28_800, model: "carbon")],
                totalSeconds: 28_800
            ),
            "2026-1-15": DayTimeUsage(
                intervals: [ActiveInterval(startSec: 0, endSec: 28_800, model: "carbon")],
                totalSeconds: 28_800
            ),
        ]

        let profile = InstrumentMath.buildMonthDiurnalProfile(days: days, year: 2026, month: 11)
        #expect(profile.bins.count == 48)
        // Out-of-month 00:00..08:00 intervals must not leak into bins 0..15
        for b in 0..<16 {
            #expect(abs(profile.bins[b] - 0.0) < 1e-9)
        }
        // 09:00..11:00 (bins 18..21): 0.5h each from day 01
        for b in 18..<22 {
            #expect(abs(profile.bins[b] - 0.5) < 1e-9)
        }
        // 14:00..16:00 (bins 28..31): bin 28 = 1.0h, bin 29 = 1.5h, bin 30 = 1.5h, bin 31 = 1.0h
        #expect(abs(profile.bins[28] - 1.0) < 1e-9)
        #expect(abs(profile.bins[29] - 1.5) < 1e-9)
        #expect(abs(profile.bins[30] - 1.5) < 1e-9)
        #expect(abs(profile.bins[31] - 1.0) < 1e-9)
        #expect(abs(profile.maxBinHours - 1.5) < 1e-9)
        #expect(profile.peakWindowStartBin == 28)
        #expect(profile.peakWindowEndBin == 32)

        // Deterministic tie-breaking: identical 2-hour windows at 08:00..10:00 (bins 16..20)
        // and 18:00..20:00 (bins 36..40) must always pick the earliest window [16, 20).
        let tiedDays: [String: DayTimeUsage] = [
            "2026-11-02": DayTimeUsage(
                intervals: [
                    ActiveInterval(startSec: 28_800, endSec: 31_200, model: "carbon"), // 40m
                    ActiveInterval(startSec: 31_200, endSec: 36_000, model: "carbon"), // 80m -> total 2.0h in 08:00..10:00
                ],
                totalSeconds: 7_200
            ),
            "2026-11-03": DayTimeUsage(
                intervals: [
                    ActiveInterval(startSec: 64_800, endSec: 72_000, model: "carbon"), // 2.0h in 18:00..20:00
                ],
                totalSeconds: 7_200
            ),
        ]
        let tiedProfile = InstrumentMath.buildMonthDiurnalProfile(days: tiedDays, year: 2026, month: 11)
        #expect(tiedProfile.peakWindowStartBin == 16)
        #expect(tiedProfile.peakWindowEndBin == 20)

        // Empty month returns zeroed bins + nil peak window
        let empty = InstrumentMath.buildMonthDiurnalProfile(days: days, year: 2026, month: 2)
        #expect(empty.bins.count == 48)
        #expect(empty.bins.allSatisfy { $0 == 0.0 })
        #expect(empty.maxBinHours == 0.0)
        #expect(empty.peakWindowStartBin == nil)
        #expect(empty.peakWindowEndBin == nil)

        // binCount < peakWindowBins yields nil window while preserving bin sums
        let tooNarrow = InstrumentMath.buildMonthDiurnalProfile(
            days: tiedDays, year: 2026, month: 11, binCount: 2, peakWindowBins: 4
        )
        #expect(tooNarrow.bins.count == 2)
        #expect(tooNarrow.maxBinHours > 0)
        #expect(tooNarrow.peakWindowStartBin == nil)
        #expect(tooNarrow.peakWindowEndBin == nil)
    }

    @Test("InstrumentMath filters and clamps NaN/Infinity without trapping or emitting non-finite geometry")
    func nonFiniteInputsNeverTrapOrEmitNaN() {
        // 1. Topographic ridges with NaN, +Inf, -Inf mixed with valid values
        let mixedRidges = InstrumentMath.buildTopographicRidges(
            dailyValues: [.nan, 2.0, .infinity, -.infinity, 10.0, 5.0]
        )
        #expect(mixedRidges.peakIndex == 4)
        #expect(mixedRidges.peakValue == 10.0)
        #expect(mixedRidges.dayAnchors.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        for layer in mixedRidges.layers {
            #expect(layer.factor.isFinite)
            #expect(layer.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        }

        // All non-finite ridges -> cleanly empty
        let onlyBadRidges = InstrumentMath.buildTopographicRidges(dailyValues: [.nan, .infinity, -.infinity])
        #expect(onlyBadRidges.layers.isEmpty)
        #expect(onlyBadRidges.peakIndex == nil)

        // 2. Borehole slices with NaN, +Inf, -Inf, and overflowing sum
        let mixedSlices = InstrumentMath.buildBoreholeSlices(
            items: [
                ("nan", .nan),
                ("inf", .infinity),
                ("negInf", -.infinity),
                ("carbon", 30.0),
                ("flash", 70.0),
            ],
            minSliceFraction: .nan
        )
        #expect(mixedSlices.map(\.id) == ["carbon", "flash"])
        #expect(mixedSlices.allSatisfy { $0.fraction.isFinite && $0.yStart.isFinite && $0.yEnd.isFinite })

        let overflowSlices = InstrumentMath.buildBoreholeSlices(
            items: [("a", Double.greatestFiniteMagnitude), ("b", Double.greatestFiniteMagnitude)]
        )
        #expect(overflowSlices.isEmpty)

        // 3. densityLevel never traps on +Inf/+Inf or NaN
        #expect(InstrumentMath.densityLevel(value: .infinity, maxValue: .infinity) == 0)
        #expect(InstrumentMath.densityLevel(value: .nan, maxValue: 10.0) == 0)
        #expect(InstrumentMath.densityLevel(value: 10.0, maxValue: .infinity) == 0)
        #expect(InstrumentMath.densityLevel(value: 10.0, maxValue: .nan) == 0)

        // 4. Orbital gauge & hit-testing helpers never trap or return NaN
        #expect(InstrumentMath.orbitalAngleRad(fraction: .nan).isFinite)
        #expect(InstrumentMath.orbitalAngleRad(fraction: .infinity).isFinite)
        let orb = InstrumentMath.orbitalGaugeAngles(
            remainingFraction: .nan,
            paceExpectedRemainingFraction: .infinity,
            isOverPaceWarning: false
        )
        #expect(orb.remainingEndAngle.isFinite)
        #expect(orb.paceAngle == nil)

        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: .nan, slices: mixedSlices) == nil)
        #expect(InstrumentMath.hitTestLabelCenters(y: .nan, centers: [10.0, .nan], ids: ["a", "b"]) == nil)
        #expect(InstrumentMath.hitTestLabelCenters(y: 10.0, centers: [.nan, 10.0], ids: ["a", "b"]) == "b")
        #expect(InstrumentMath.hitTestPolarArc(dx: .nan, dy: 0, outerRadius: 50, ringStep: 5, ringCount: 7, arcs: []) == nil)
        #expect(InstrumentMath.yearContourCell(x: .nan, y: 10, width: 100, height: 50, padY: 4) == nil)
        #expect(InstrumentMath.yearContourCell(x: .infinity, y: .infinity, width: 100, height: 50, padY: .nan) == nil)
    }

    @Test("peakPolarArc includes cross-month week days and matches TimeLogic.longestIntervalSeconds")
    func crossMonthWeekPolarPeakMatchesLongest() {
        let dayKeys = ["2026-11-30", "2026-12-01", "2026-12-02", "2026-12-03", "2026-12-04", "2026-12-05", "2026-12-06"]
        let monLong = ActiveInterval(startSec: 52_407, endSec: 69_532, model: "neon") // 4.76h on Nov 30 (out-of-month Monday)
        let wedShorter = ActiveInterval(startSec: 44_400, endSec: 55_980, model: "carbon") // 3.22h on Dec 02
        let days: [String: DayTimeUsage] = [
            "2026-11-30": DayTimeUsage(intervals: [monLong], totalSeconds: monLong.durationSeconds),
            "2026-12-02": DayTimeUsage(intervals: [wedShorter], totalSeconds: wedShorter.durationSeconds),
        ]
        let rendered = TimeLogic.renderedDayKeys(dayKeys, monthPrefix: "2026-12-", days: days)
        let arcs = InstrumentMath.buildPolarWeekArcs(dayKeys: dayKeys, days: days, monthPrefix: "2026-12-")
        let peak = InstrumentMath.peakPolarArc(in: arcs)

        #expect(arcs.contains { $0.dayKey == "2026-11-30" && $0.dayIndex == 0 && !$0.inMonth })
        #expect(peak?.dayKey == "2026-11-30")
        #expect(peak?.interval.durationSeconds == TimeLogic.longestIntervalSeconds(in: days, dayKeys: rendered))
    }

    @Test("InstrumentMath hit-testing enforces exact boundaries, clamping, tie-breaking, and midnight wraparound")
    func hitTestingAccuracyAndBoundaryClamping() throws {
        // 1. nearestDay half-step thresholds & clamping across 28/30/31-day months
        for daysInMonth in [28, 30, 31] {
            let span = Double(daysInMonth - 1)
            for day in 1..<daysInMonth {
                let beforeHalf = (Double(day - 1) + 0.4999) / span
                let afterHalf = (Double(day - 1) + 0.5001) / span
                #expect(InstrumentMath.nearestDay(normalizedX: beforeHalf, daysInMonth: daysInMonth) == day)
                #expect(InstrumentMath.nearestDay(normalizedX: afterHalf, daysInMonth: daysInMonth) == day + 1)
            }
            #expect(InstrumentMath.nearestDay(normalizedX: -100.0, daysInMonth: daysInMonth) == 1)
            #expect(InstrumentMath.nearestDay(normalizedX: 100.0, daysInMonth: daysInMonth) == daysInMonth)
        }

        // 2. hitTestBoreholeSlice seam half-open [yStart, yEnd) and inclusive final [yStart, 1.0]
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 0.5, slices: []) == nil)
        let slices = InstrumentMath.buildBoreholeSlices(items: [("top", 50), ("mid", 30), ("bot", 20)], minSliceFraction: 0.05)
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 0.0, slices: slices) == "top")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: slices[0].yEnd, slices: slices) == "mid")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: slices[1].yEnd, slices: slices) == "bot")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 1.0, slices: slices) == "bot")
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: -1e-9, slices: slices) == nil)
        #expect(InstrumentMath.hitTestBoreholeSlice(normalizedY: 1.0 + 1e-9, slices: slices) == nil)

        // 3. hitTestLabelCenters inclusive maxDistance, closest-wins, equidistant tie, mismatched lengths, non-finite guards
        let centers = [20.0, 40.0, 60.0, 80.0]
        let ids = ["a", "b", "c"] // intentionally shorter than centers
        #expect(InstrumentMath.hitTestLabelCenters(y: 20.0 - 10.0, centers: centers, ids: ids, maxDistance: 10.0) == "a")
        #expect(InstrumentMath.hitTestLabelCenters(y: 20.0 - 10.001, centers: centers, ids: ids, maxDistance: 10.0) == nil)
        #expect(InstrumentMath.hitTestLabelCenters(y: 30.0, centers: centers, ids: ids, maxDistance: 10.0) == "b") // exact midpoint tie (<= bestDist)
        #expect(InstrumentMath.hitTestLabelCenters(y: 38.0, centers: centers, ids: ids, maxDistance: 15.0) == "b")
        #expect(InstrumentMath.hitTestLabelCenters(y: 80.0, centers: centers, ids: ids, maxDistance: 10.0) == nil) // out-of-bounds of ids
        #expect(InstrumentMath.hitTestLabelCenters(y: 20.0, centers: centers, ids: ids, maxDistance: 0.0) == nil)
        #expect(InstrumentMath.hitTestLabelCenters(y: 20.0, centers: centers, ids: ids, maxDistance: -5.0) == nil)
        #expect(InstrumentMath.hitTestLabelCenters(y: 20.0, centers: centers, ids: ids, maxDistance: .infinity) == nil)

        // 4. hitTestPolarArc midnight wraparound, radial/angular tolerance boundaries, and degenerate guards
        let lateNight = ActiveInterval(startSec: 86_100, endSec: 86_400, model: "carbon") // 23:55..24:00 (padded past 24:00)
        let wrapArcs = InstrumentMath.buildPolarWeekArcs(
            dayKeys: ["2026-11-16"],
            days: ["2026-11-16": DayTimeUsage(intervals: [lateNight], totalSeconds: 300)],
            monthPrefix: "2026-11-",
            minAngularSeconds: 600 // pads endAngle past 3π/2 into wrapped 00:05 region
        )
        // Test pointer at 00:02 (120s past midnight -> angle slightly > -π/2, wrapped matches padded late-night arc!)
        let ang0002 = InstrumentMath.polarAngle(secondsOfDay: 120)
        let r0 = 80.0
        let wrapHit = InstrumentMath.hitTestPolarArc(
            dx: cos(ang0002) * r0, dy: sin(ang0002) * r0,
            outerRadius: r0, ringStep: 10.0, ringCount: 7, arcs: wrapArcs
        )
        #expect(wrapHit?.dayKey == "2026-11-16")
        // Just inside vs just outside radial tolerance (ringStep * 0.55 = 5.5)
        let ang2357 = InstrumentMath.polarAngle(secondsOfDay: 86_220)
        #expect(InstrumentMath.hitTestPolarArc(
            dx: cos(ang2357) * (r0 + 5.4), dy: sin(ang2357) * (r0 + 5.4),
            outerRadius: r0, ringStep: 10.0, ringCount: 7, arcs: wrapArcs
        )?.dayKey == "2026-11-16")
        #expect(InstrumentMath.hitTestPolarArc(
            dx: cos(ang2357) * (r0 + 5.6), dy: sin(ang2357) * (r0 + 5.6),
            outerRadius: r0, ringStep: 10.0, ringCount: 7, arcs: wrapArcs
        ) == nil)
        // Degenerate polar parameters return nil safely
        #expect(InstrumentMath.hitTestPolarArc(dx: r0, dy: 0, outerRadius: r0, ringStep: 0, ringCount: 7, arcs: wrapArcs) == nil)
        #expect(InstrumentMath.hitTestPolarArc(dx: r0, dy: 0, outerRadius: r0, ringStep: 10, ringCount: 0, arcs: wrapArcs) == nil)

        // 5. yearContourCell exact corners, out-of-bounds clamping, and tight padY clamping
        let tl = try #require(InstrumentMath.yearContourCell(x: 0.0, y: 16.0, width: 392.0, height: 184.0, padY: 16.0))
        #expect(tl.col == 0 && tl.row == 0 && tl.normX == 0.0 && tl.normY == 0.0)
        let br = try #require(InstrumentMath.yearContourCell(x: 392.0, y: 168.0, width: 392.0, height: 184.0, padY: 16.0))
        #expect(br.col == 52 && br.row == 6 && br.normX == 0.9999 && br.normY == 0.9999)
        let clampedNeg = try #require(InstrumentMath.yearContourCell(x: -50.0, y: -20.0, width: 392.0, height: 184.0, padY: 16.0))
        #expect(clampedNeg.col == 0 && clampedNeg.row == 0 && clampedNeg.normX == 0.0 && clampedNeg.normY == 0.0)
        let clampedOver = try #require(InstrumentMath.yearContourCell(x: 999.0, y: 999.0, width: 392.0, height: 184.0, padY: 16.0))
        #expect(clampedOver.col == 52 && clampedOver.row == 6)
        let collapsedPad = try #require(InstrumentMath.yearContourCell(x: 100.0, y: 20.0, width: 200.0, height: 20.0, padY: 20.0))
        #expect((0...52).contains(collapsedPad.col) && (0...6).contains(collapsedPad.row))
        #expect(InstrumentMath.yearContourCell(x: 10.0, y: 10.0, width: 0.0, height: 100.0, padY: 8.0) == nil)
        #expect(InstrumentMath.yearContourCell(x: 10.0, y: 10.0, width: 100.0, height: -5.0, padY: 8.0) == nil)

        // 6. hitTestRadarNode exact maxRadius boundary, closer-of-two arbitration, and invalid bounds guards
        let n1 = RadarNode(
            id: "left",
            session: SessionInfo(pid: 10, sessionId: "left", cwd: "/a", status: .busy, entrypoint: "cli"),
            workspaceLabel: "A", surfaceCode: "CLI",
            hubPos: Point2D(x: 0.25, y: 0.5), pos: Point2D(x: 0.30, y: 0.50), parentNodePos: nil
        )
        let n2 = RadarNode(
            id: "right",
            session: SessionInfo(pid: 11, sessionId: "right", cwd: "/a", status: .waiting, entrypoint: "cli"),
            workspaceLabel: "A", surfaceCode: "CLI",
            hubPos: Point2D(x: 0.25, y: 0.5), pos: Point2D(x: 0.35, y: 0.50), parentNodePos: nil
        )
        // At width=400, height=150: n1=(120, 75), n2=(140, 75), midpoint x=130
        #expect(InstrumentMath.hitTestRadarNode(x: 129.0, y: 75.0, width: 400, height: 150, nodes: [n1, n2], maxRadius: 20)?.id == "left")
        #expect(InstrumentMath.hitTestRadarNode(x: 131.0, y: 75.0, width: 400, height: 150, nodes: [n1, n2], maxRadius: 20)?.id == "right")
        // Exact maxRadius boundary hits; just outside misses
        #expect(InstrumentMath.hitTestRadarNode(x: 100.0, y: 75.0, width: 400, height: 150, nodes: [n1, n2], maxRadius: 20.0)?.id == "left")
        #expect(InstrumentMath.hitTestRadarNode(x: 99.99, y: 75.0, width: 400, height: 150, nodes: [n1, n2], maxRadius: 20.0) == nil)
        // Degenerate radar hit-test parameters
        #expect(InstrumentMath.hitTestRadarNode(x: 120, y: 75, width: 400, height: 150, nodes: [], maxRadius: 20) == nil)
        #expect(InstrumentMath.hitTestRadarNode(x: 120, y: 75, width: 0, height: 150, nodes: [n1], maxRadius: 20) == nil)
        #expect(InstrumentMath.hitTestRadarNode(x: 120, y: 75, width: 400, height: 150, nodes: [n1], maxRadius: 0) == nil)
        #expect(InstrumentMath.hitTestRadarNode(x: .nan, y: 75, width: 400, height: 150, nodes: [n1], maxRadius: 20) == nil)
    }

    // MARK: - P0-6 & P1-5: Bidirectional External↔AGY Focus & Synthetic "Other" Tail Rollup

    @Test("P0-6: Bidirectional external<->AGY exact-bucket focus isolates missing days, zero-cost-with-tokens days, mixed days, and all-zero Cost curves")
    func exactBucketFocusBidirectional() {
        func m(_ id: String, name: String, cost: Double, inp: Int = 1_000, out: Int = 500, cr: Int = 0) -> ModelUsage {
            ModelUsage(id: id, name: name, cost: cost, messages: 1, inputTokens: inp, outputTokens: out, cacheRead: cr)
        }
        func day(_ d: Int, _ models: [ModelUsage]) -> DailyUsage {
            DailyUsage(
                dateString: String(format: "2026-12-%02d", d),
                day: d,
                cost: models.reduce(0) { $0 + $1.cost },
                totalTokens: models.reduce(0) { $0 + $1.totalTokens },
                models: models
            )
        }

        // Day 1: Legacy un-normalized AGY raw ID ("gemini-2.5-pro") -> should match AGY carbon ONLY, never gpt_astra.
        // Day 2: AGY-only day (carbon $12, claude $7, other $4) -> missing-bucket day for gpt_astra / claude_opus / external_other.
        // Day 3: Mixed day (carbon $12 + gpt_astra $4.50, claude $5 + claude_opus $3, other $2 + external_other $1.50).
        // Day 4: External-only day (gpt_astra $9, claude_opus $6, external_other $2.50) -> missing-bucket day for AGY carbon / claude / other.
        // Day 5: Zero-cost-with-tokens day for gpt_astra (cost=$0, inp=10k, cr=40k -> 80% hit) + AGY carbon ($15, 60k tok).
        let dayLookup: [Int: DailyUsage] = [
            1: day(1, [m("gemini-2.5-pro", name: "Gemini Pro Legacy", cost: 8.0, inp: 5_000, out: 1_000)]),
            2: day(2, [
                m("carbon", name: "Carbon", cost: 12.0, inp: 20_000, out: 5_000, cr: 80_000),
                m("claude", name: "Claude", cost: 7.0, inp: 10_000, out: 2_000),
                m("other", name: "Other", cost: 4.0, inp: 4_000, out: 1_000),
            ]),
            3: day(3, [
                m("carbon", name: "Carbon", cost: 12.0, inp: 20_000, out: 4_000),
                m("gpt_astra", name: "GPT Astra", cost: 4.5, inp: 8_000, out: 2_000, cr: 32_000),
                m("claude", name: "Claude", cost: 5.0, inp: 6_000, out: 2_000),
                m("claude_opus", name: "Claude Opus", cost: 3.0, inp: 4_000, out: 1_000),
                m("other", name: "Other", cost: 2.0, inp: 2_000, out: 500),
                m("external_other", name: "Other", cost: 1.5, inp: 1_500, out: 500),
            ]),
            4: day(4, [
                m("gpt_astra", name: "GPT Astra", cost: 9.0, inp: 12_000, out: 3_000),
                m("claude_opus", name: "Claude Opus", cost: 6.0, inp: 9_000, out: 2_000),
                m("external_other", name: "Other", cost: 2.5, inp: 3_000, out: 1_000),
            ]),
            5: day(5, [
                m("gpt_astra", name: "GPT Astra", cost: 0.0, inp: 10_000, out: 0, cr: 40_000),
                m("carbon", name: "Carbon", cost: 15.0, inp: 40_000, out: 20_000),
            ]),
        ]
        let baseCostVals = (1...5).map { dayLookup[$0]?.cost ?? 0 }
        let baseCostMax = baseCostVals.max() ?? 0 // Day 3 = $28.0

        // 1. Focus external `gpt_astra` (fallback .carbon) across Cost & Tokens
        let astraTarget = ModelFocusTarget.single("gpt_astra")
        let astraCost = ModelFocusMatcher.focusedDailySeries(target: astraTarget, daysInMonth: 5, dayLookup: dayLookup, isCost: true)
        #expect(astraCost.values == [0.0, 0.0, 4.5, 9.0, 0.0]) // D1 legacy=0, D2 Carbon-only=0, D3 mixed=4.5, D4 ext-only=9.0, D5 $0-with-tokens=0
        #expect(astraCost.dayTopCode == ["AST", "AST", "AST", "AST", "AST"]) // Never leaks CRB!
        #expect(astraCost.dayCacheHit == [nil, nil, nil, nil, nil])

        let astraCostRidge = InstrumentMath.buildTopographicRidges(dailyValues: astraCost.values, layerCount: 4, samplesPerDay: 6)
        let d2Anchor = ModelFocusMatcher.focusedDayAnchor(day: 2, daysInMonth: 5, baseMaxValue: baseCostMax, focusedRidge: astraCostRidge)
        let d3Anchor = ModelFocusMatcher.focusedDayAnchor(day: 3, daysInMonth: 5, baseMaxValue: baseCostMax, focusedRidge: astraCostRidge)
        let d5Anchor = ModelFocusMatcher.focusedDayAnchor(day: 5, daysInMonth: 5, baseMaxValue: baseCostMax, focusedRidge: astraCostRidge)
        #expect(d2Anchor.y == 0.0) // Missing day pins strictly at y = 0, never dimmed Carbon peak!
        #expect(abs(d3Anchor.y - (4.5 / baseCostMax)) < 1e-9)
        #expect(d5Anchor.y == 0.0) // Zero-cost-with-tokens day pins strictly at y = 0 in Cost mode!

        let astraTok = ModelFocusMatcher.focusedDailySeries(target: astraTarget, daysInMonth: 5, dayLookup: dayLookup, isCost: false)
        #expect(astraTok.values == [0, 0, 42_000, 15_000, 50_000])
        #expect(astraTok.dayCacheHit[1] == nil) // D2 missing
        #expect(astraTok.dayCacheHit[2] == 80)  // D3: 32k / (8k + 32k) = 80%
        #expect(astraTok.dayCacheHit[4] == 80)  // D5: 40k / (10k + 40k) = 80% (zero-cost day still has real tokens & hit%)

        // 2. Reverse direction: focus AGY `carbon` -> NEVER sums `gpt_astra` on D4, DOES match D1 legacy AGY raw ID
        let carbonCost = ModelFocusMatcher.focusedDailySeries(target: .single("carbon"), daysInMonth: 5, dayLookup: dayLookup, isCost: true)
        #expect(carbonCost.values == [8.0, 12.0, 12.0, 0.0, 15.0])
        #expect(carbonCost.dayTopCode == ["CRB", "CRB", "CRB", "CRB", "CRB"])

        // 3. Pair 2: `claude_opus` <-> AGY `claude`
        let opusCost = ModelFocusMatcher.focusedDailySeries(target: .single("claude_opus"), daysInMonth: 5, dayLookup: dayLookup, isCost: true)
        #expect(opusCost.values == [0.0, 0.0, 3.0, 6.0, 0.0])
        #expect(opusCost.dayTopCode == ["OPS", "OPS", "OPS", "OPS", "OPS"])

        let agyClaudeCost = ModelFocusMatcher.focusedDailySeries(target: .single("claude"), daysInMonth: 5, dayLookup: dayLookup, isCost: true)
        #expect(agyClaudeCost.values == [0.0, 7.0, 5.0, 0.0, 0.0])
        #expect(agyClaudeCost.dayTopCode == ["CLD", "CLD", "CLD", "CLD", "CLD"])

        // 4. Pair 3: `external_other` <-> AGY `other`
        let extOtherCost = ModelFocusMatcher.focusedDailySeries(target: .single("external_other"), daysInMonth: 5, dayLookup: dayLookup, isCost: true)
        #expect(extOtherCost.values == [0.0, 0.0, 1.5, 2.5, 0.0])
        #expect(extOtherCost.dayTopCode == ["OTH", "OTH", "OTH", "OTH", "OTH"])

        let agyOtherCost = ModelFocusMatcher.focusedDailySeries(target: .single("other"), daysInMonth: 5, dayLookup: dayLookup, isCost: true)
        #expect(agyOtherCost.values == [0.0, 4.0, 2.0, 0.0, 0.0])
        #expect(agyOtherCost.dayTopCode == ["OTH", "OTH", "OTH", "OTH", "OTH"])

        // 5. All-zero focused Cost curve (e.g. `gpt_astra` only had zero-cost-with-tokens usage in the month)
        let zeroCostMonth: [Int: DailyUsage] = [
            2: day(2, [m("carbon", name: "Carbon", cost: 12.0, inp: 20_000, out: 5_000)]),
            5: day(5, [m("gpt_astra", name: "GPT Astra", cost: 0.0, inp: 10_000, out: 0, cr: 40_000)]),
        ]
        let allZeroAstraCost = ModelFocusMatcher.focusedDailySeries(target: astraTarget, daysInMonth: 5, dayLookup: zeroCostMonth, isCost: true)
        #expect(allZeroAstraCost.values == [0.0, 0.0, 0.0, 0.0, 0.0])
        let allZeroRidge = InstrumentMath.buildTopographicRidges(dailyValues: allZeroAstraCost.values, layerCount: 4, samplesPerDay: 6)
        #expect(allZeroRidge.maxValue == 0.0)
        for d in 1...5 {
            let anchor = ModelFocusMatcher.focusedDayAnchor(day: d, daysInMonth: 5, baseMaxValue: 12.0, focusedRidge: allZeroRidge)
            #expect(anchor.y == 0.0)
        }
    }

    @Test("P1-5: capDisplayModels gives synthetic Other tail an isolated ID and exact member set across all 3 real-Other placements")
    func syntheticOtherTailRollup() throws {
        func m(_ id: String, cost: Double, tok: Int = 1_000) -> ModelUsage {
            ModelUsage(id: id, name: id, cost: cost, messages: 1, inputTokens: tok, outputTokens: 0)
        }
        func day(_ d: Int, _ models: [ModelUsage]) -> DailyUsage {
            DailyUsage(
                dateString: String(format: "2026-12-%02d", d),
                day: d,
                cost: models.reduce(0) { $0 + $1.cost },
                totalTokens: models.reduce(0) { $0 + $1.totalTokens },
                models: models
            )
        }

        let dailyLookup: [Int: DailyUsage] = [
            1: day(1, [m("other", cost: 50.0), m("carbon", cost: 20.0)]),
            2: day(2, [m("gpt_luna", cost: 3.0), m("claude_haiku", cost: 2.0), m("carbon", cost: 15.0)]),
            3: day(3, [m("other", cost: 4.0), m("gpt_luna", cost: 1.5), m("claude_haiku", cost: 0.5)]),
        ]

        // Case A: Real AGY `other` is in top 5 (rank #3); tail has `gpt_luna` + `claude_haiku`.
        let caseAModels = [
            m("carbon", cost: 40), m("argon", cost: 30), m("other", cost: 25),
            m("claude", cost: 20), m("gpt_astra", cost: 10),
            m("gpt_luna", cost: 3), m("claude_haiku", cost: 2),
        ]
        let caseA = InstrumentMath.capDisplayModels(caseAModels, maxRows: 6, byCost: true)
        #expect(caseA.count == 6)
        let realOtherA = try #require(caseA.first { $0.id == "other" })
        #expect(!realOtherA.focusTarget.isAggregated)
        #expect(realOtherA.focusTarget.memberIds == ["other"])
        let tailA = try #require(caseA.last)
        #expect(tailA.id == "other_strata")
        #expect(tailA.focusTarget.isAggregated)
        #expect(tailA.focusTarget.memberIds == ["gpt_luna", "claude_haiku"])
        #expect(abs(tailA.usage.cost - 5.0) < 1e-9)

        // Focusing real `other` matches ONLY AGY `other`; focusing synthetic tail sums ONLY `gpt_luna` + `claude_haiku`.
        let realOtherASeries = ModelFocusMatcher.focusedDailySeries(target: realOtherA.focusTarget, daysInMonth: 3, dayLookup: dailyLookup, isCost: true)
        #expect(realOtherASeries.values == [50.0, 0.0, 4.0])
        let tailASeries = ModelFocusMatcher.focusedDailySeries(target: tailA.focusTarget, daysInMonth: 3, dayLookup: dailyLookup, isCost: true)
        #expect(tailASeries.values == [0.0, 5.0, 2.0]) // D1 AGY `other` ($50) is NOT included!

        // Case B: Real AGY `other` is inside the collapsed tail alongside `gpt_luna` + `claude_haiku`.
        let caseBModels = [
            m("carbon", cost: 40), m("argon", cost: 30), m("claude", cost: 25),
            m("gpt_astra", cost: 20), m("claude_opus", cost: 10),
            m("other", cost: 4), m("gpt_luna", cost: 3), m("claude_haiku", cost: 2),
        ]
        let caseB = InstrumentMath.capDisplayModels(caseBModels, maxRows: 6, byCost: true)
        #expect(caseB.count == 6)
        let tailB = try #require(caseB.last)
        #expect(tailB.id == "other_strata") // Dedicated synthetic ID even when real `other` is in tail
        #expect(tailB.focusTarget.isAggregated)
        #expect(tailB.focusTarget.memberIds == ["other", "gpt_luna", "claude_haiku"])
        let tailBSeries = ModelFocusMatcher.focusedDailySeries(target: tailB.focusTarget, daysInMonth: 3, dayLookup: dailyLookup, isCost: true)
        #expect(tailBSeries.values == [50.0, 5.0, 6.0]) // Sums ALL 3 tail members (other + gpt_luna + claude_haiku)

        // Case C: Real AGY `other` is ABSENT from period; tail has `gpt_luna` + `claude_haiku`.
        // Must NEVER steal ID "other" or falsely match Day 1's unrelated AGY `other` ($50)!
        let caseCModels = [
            m("carbon", cost: 40), m("argon", cost: 30), m("claude", cost: 25),
            m("gpt_astra", cost: 20), m("claude_opus", cost: 10),
            m("gpt_luna", cost: 3), m("claude_haiku", cost: 2),
        ]
        let caseC = InstrumentMath.capDisplayModels(caseCModels, maxRows: 6, byCost: true)
        #expect(caseC.count == 6)
        let tailC = try #require(caseC.last)
        #expect(tailC.id == "other_strata")
        #expect(tailC.id != "other")
        #expect(tailC.focusTarget.isAggregated)
        #expect(tailC.focusTarget.memberIds == ["gpt_luna", "claude_haiku"])
        let tailCSeries = ModelFocusMatcher.focusedDailySeries(target: tailC.focusTarget, daysInMonth: 3, dayLookup: dailyLookup, isCost: true)
        #expect(tailCSeries.values == [0.0, 5.0, 2.0]) // D1 unrelated AGY `other` ($50) stays $0.00!

        // Classic DailyChart per-model matching respects the exact member set too
        #expect(!ModelFocusMatcher.matches(m("other", cost: 50), target: tailC.focusTarget))
        #expect(ModelFocusMatcher.matches(m("gpt_luna", cost: 3), target: tailC.focusTarget))
        #expect(ModelFocusMatcher.matches(m("claude_haiku", cost: 2), target: tailC.focusTarget))
        #expect(ModelFocusMatcher.matches(m("other", cost: 50), target: tailB.focusTarget))

        // Distinct member sets under the same `other_strata` row ID yield distinct cache keys
        #expect(tailB.focusTarget.cacheKeyString != tailC.focusTarget.cacheKeyString)
    }

    @Test("P1-02: allocateSplitBarSegments reserves min visible width first so 1 / 9998 / 1 never collapses tail segment")
    func splitBarSegmentWidthAllocation() throws {
        let segs = InstrumentMath.allocateSplitBarSegments(
            values: [1, 9998, 1],
            totalWidth: 420.0,
            gap: 1.5,
            minSegmentWidth: 2.0
        )
        #expect(segs.count == 3)
        #expect(segs.map(\.index) == [0, 1, 2])
        for seg in segs {
            #expect(seg.width >= 2.0 - 1e-9)
        }
        // Symmetric ends and exact coverage of totalWidth including 2 × 1.5pt gaps
        #expect(abs(segs[0].width - segs[2].width) < 1e-9)
        let totalDrawn = segs.reduce(0.0) { $0 + $1.width } + 3.0
        #expect(abs(totalDrawn - 420.0) < 1e-9)
        let last = try #require(segs.last)
        #expect(abs((last.x + last.width) - 420.0) < 1e-9)

        // Zero, negative, and non-finite entries are omitted without breaking remaining indices
        let sparse = InstrumentMath.allocateSplitBarSegments(
            values: [0, 25, -5, .nan, 75],
            totalWidth: 200.0,
            gap: 1.5,
            minSegmentWidth: 2.0
        )
        #expect(sparse.map(\.index) == [1, 4])
        #expect(abs((sparse[1].x + sparse[1].width) - 200.0) < 1e-9)
    }

    @Test("P1-05: buildTokenFlowLayout rolls up >6 buckets into synthetic other_strata so channel shares never exceed 100%")
    func tokenFlowTailRollupConservation() throws {
        let sevenModels = (1...7).map { idx in
            ModelUsage(
                id: "m\(idx)",
                name: "Model \(idx)",
                cost: Double(8 - idx),
                messages: 1,
                inputTokens: 100,
                outputTokens: 0,
                cacheRead: 0,
                cacheWrite: 0
            )
        }
        let layout = InstrumentMath.buildTokenFlowLayout(models: sevenModels, maxModels: 6, nodeGap: 0.042)
        #expect(layout.leftNodes.count == 6)
        #expect(layout.totalTokens == 700)
        #expect(layout.leftNodes.reduce(0) { $0 + $1.value } == 700)
        let tailNode = try #require(layout.leftNodes.last)
        #expect(tailNode.id == ModelFocusTarget.aggregatedTailPrefix)
        #expect(tailNode.value == 200)

        let inNode = try #require(layout.rightNodes.first { $0.id == "ch_\(TokenChannel.input.rawValue)" })
        #expect(inNode.value == 700)
        let hoverPct = Int((Double(inNode.value) / Double(layout.totalTokens) * 100.0).rounded())
        #expect(hoverPct == 100)
        #expect(layout.links.reduce(0) { $0 + $1.value } == 700)

        // maxModels == 1 also conserves 100% of tokens
        let singleCap = InstrumentMath.buildTokenFlowLayout(models: sevenModels, maxModels: 1)
        #expect(singleCap.leftNodes.count == 1)
        #expect(singleCap.totalTokens == 700)
        #expect(singleCap.rightNodes.first?.value == 700)
    }

    @Test("P1-06: chart artwork cache signatures distinguish swapped TokenFlow links and sub-millidollar Daily/Ridge swaps")
    func chartCacheKeyCollisionCounterexamples() {
        // Counterexample 1: A/B/C with identical row sums (30, 10, 10), col sums (40, 10),
        // non-zero value multiset [30, 10, 10], and dominant link A->IN, swapping B & C channels.
        let modelsBefore = [
            ModelUsage(id: "carbon", name: "Carbon", cost: 3, messages: 1, inputTokens: 30, outputTokens: 0),
            ModelUsage(id: "gpt_astra", name: "Astra", cost: 1, messages: 1, inputTokens: 10, outputTokens: 0),
            ModelUsage(id: "claude_opus", name: "Opus", cost: 1, messages: 1, inputTokens: 0, outputTokens: 10),
        ]
        let modelsSwapped = [
            ModelUsage(id: "carbon", name: "Carbon", cost: 3, messages: 1, inputTokens: 30, outputTokens: 0),
            ModelUsage(id: "gpt_astra", name: "Astra", cost: 1, messages: 1, inputTokens: 0, outputTokens: 10),
            ModelUsage(id: "claude_opus", name: "Opus", cost: 1, messages: 1, inputTokens: 10, outputTokens: 0),
        ]
        let flowBefore = InstrumentMath.buildTokenFlowLayout(models: modelsBefore)
        let flowSwapped = InstrumentMath.buildTokenFlowLayout(models: modelsSwapped)
        #expect(flowBefore.leftNodes.map(\.value) == flowSwapped.leftNodes.map(\.value))
        #expect(flowBefore.rightNodes.map(\.value) == flowSwapped.rightNodes.map(\.value))
        #expect(flowBefore.links.map(\.value) == [30, 10, 10])
        #expect(flowSwapped.links.map(\.value) == [30, 10, 10])
        #expect(flowBefore.links != flowSwapped.links)

        let sigBefore = InstrumentMath.tokenFlowCacheSignature(
            layout: flowBefore,
            styleRevision: 3,
            leftSourceMasks: [1, 2, 4],
            dominantLinkId: flowBefore.links.max(by: { $0.value < $1.value })?.id
        )
        let sigSwapped = InstrumentMath.tokenFlowCacheSignature(
            layout: flowSwapped,
            styleRevision: 3,
            leftSourceMasks: [1, 2, 4],
            dominantLinkId: flowSwapped.links.max(by: { $0.value < $1.value })?.id
        )
        #expect(sigBefore != sigSwapped)

        // Counterexample 2: Sub-millidollar swap ($0.0001 vs $0.0004) must alter BOTH cache bits AND ridge geometry.
        let subBefore = [0.0001, 0.0004]
        let subSwapped = [0.0004, 0.0001]
        let bitsBefore = InstrumentMath.canonicalPositiveDoubleBitsSeries(subBefore)
        let bitsSwapped = InstrumentMath.canonicalPositiveDoubleBitsSeries(subSwapped)
        #expect(bitsBefore != bitsSwapped)
        #expect(InstrumentMath.canonicalPositiveDoubleBits(-0.0) == 0)
        #expect(InstrumentMath.canonicalPositiveDoubleBits(0.0) == 0)
        #expect(InstrumentMath.canonicalPositiveDoubleBits(.nan) == 0)
        #expect(InstrumentMath.canonicalPositiveDoubleBits(.infinity) == 0)

        let ridgeBefore = InstrumentMath.buildTopographicRidges(dailyValues: subBefore, layerCount: 4, samplesPerDay: 4)
        let ridgeSwapped = InstrumentMath.buildTopographicRidges(dailyValues: subSwapped, layerCount: 4, samplesPerDay: 4)
        #expect(ridgeBefore.peakIndex == 1)
        #expect(ridgeSwapped.peakIndex == 0)
        #expect(ridgeBefore.dayAnchors != ridgeSwapped.dayAnchors)
        #expect(abs(ridgeBefore.dayAnchors[0].y - 0.25) < 1e-9)
        #expect(abs(ridgeSwapped.dayAnchors[0].y - 1.0) < 1e-9)
    }

    @Test("P1-07: per-day model sources isolate yesterday vs today external_other and focus scope resets on source mask/device rev change")
    func perDaySourcesAndFocusScopeReset() {
        let breakdown = UsageSourceBreakdown(
            requestedSources: [.antigravity, .codex, .claudeCode],
            entries: [
                SourceUsageShare(source: .antigravity, costUSD: 5, totalTokens: 100, isAvailable: true),
                SourceUsageShare(source: .codex, costUSD: 3, totalTokens: 60, isAvailable: true),
                SourceUsageShare(source: .claudeCode, costUSD: 2, totalTokens: 40, isAvailable: true),
            ],
            totalCostUSD: 10,
            totalTokens: 200,
            modelSourcesById: ["external_other": [.codex]], // Today-scoped attribution only saw Codex
            dailyModelSources: [
                "2026-12-14": ["external_other": [.claudeCode]],
                "2026-12-15": ["external_other": [.codex]],
            ]
        )
        #expect(breakdown.orderedSources(forDayKey: "2026-12-14", modelId: "external_other") == [.claudeCode])
        #expect(breakdown.orderedSources(forDayKey: "2026-12-15", modelId: "external_other") == [.codex])

        struct ScopeKey: Equatable {
            let filter: UsageSourceFilter
            let effectiveSourcesMask: Int
            let deviceScopeRevision: UInt64
        }
        var inspection = ChartInspectionState<ScopeKey, ModelFocusTarget>(
            scope: ScopeKey(filter: .all, effectiveSourcesMask: 7, deviceScopeRevision: 1)
        )
        inspection.setTarget(.single("carbon"))
        #expect(inspection.target == .single("carbon"))

        // Disabling Codex while staying in `ALL` changes `effectiveSourcesMask` (7 -> 5) and resets stale focus.
        let resetByMask = inspection.syncScope(ScopeKey(filter: .all, effectiveSourcesMask: 5, deviceScopeRevision: 1))
        #expect(resetByMask)
        #expect(inspection.target == nil)

        // Excluding a remote device bumps `deviceScopeRevision` (1 -> 2) and resets stale focus too.
        inspection.setTarget(.single("carbon"))
        let resetByDevice = inspection.syncScope(ScopeKey(filter: .all, effectiveSourcesMask: 5, deviceScopeRevision: 2))
        #expect(resetByDevice)
        #expect(inspection.target == nil)
    }

    @Test("P1-09: SpecimenLogic computes cache grade independently and hides archetype when monthly time data is missing")
    func specimenIndependentCacheGradeAndMissingTimeArchetype() throws {
        // Cache grade works purely from tokens without time data
        let rating = SpecimenLogic.classifyCacheGrade(totalInputTokens: 80_000, totalCacheReadTokens: 920_000)
        #expect(rating.cacheGrade == "A+")
        #expect(rating.cacheHitPercent == 92)

        let zeroRating = SpecimenLogic.classifyCacheGrade(totalInputTokens: 0, totalCacheReadTokens: 0)
        #expect(zeroRating.cacheGrade == "--")
        #expect(zeroRating.cacheHitPercent == nil)

        // Missing monthly time data MUST return nil instead of fabricating `steadyPilot`
        let emptyDiurnal = MonthDiurnalProfile(bins: [], maxBinHours: 0, peakWindowStartBin: nil, peakWindowEndBin: nil)
        let missingTimeArchetype = SpecimenLogic.classifyArchetypeIfTimeAvailable(
            diurnalProfile: emptyDiurnal,
            activeHours: 0,
            totalInputTokens: 80_000,
            totalCacheReadTokens: 920_000,
            hasTimeData: false
        )
        #expect(missingTimeArchetype == nil)

        // Genuine 0h month WITH valid time data still classifies cleanly
        let zeroHoursArchetype = try #require(SpecimenLogic.classifyArchetypeIfTimeAvailable(
            diurnalProfile: emptyDiurnal,
            activeHours: 0,
            totalInputTokens: 80_000,
            totalCacheReadTokens: 920_000,
            hasTimeData: true
        ))
        #expect(zeroHoursArchetype.kind == .steadyPilot)
        #expect(zeroHoursArchetype.cacheGrade == "A+")
        #expect(zeroHoursArchetype.cacheHitPercent == 92)
    }

    @Test("S4: reconcileFocusedTarget rebinds hovered synthetic other_strata memberIds when 5th and 6th models swap ranks")
    func tokenFlowAggregatedTailMemberRebindOnRankSwap() throws {
        func m(_ id: String, tok: Int) -> ModelUsage {
            ModelUsage(id: id, name: id, cost: Double(tok) * 0.001, messages: 1, inputTokens: tok, outputTokens: 0)
        }
        func day(_ d: Int, _ models: [ModelUsage]) -> DailyUsage {
            DailyUsage(
                dateString: String(format: "2026-12-%02d", d),
                day: d,
                cost: models.reduce(0) { $0 + $1.cost },
                totalTokens: models.reduce(0) { $0 + $1.totalTokens },
                models: models
            )
        }

        // Before refresh: rank #5 = argon (600), rank #6 = claude_sonnet (500), rank #7 = gpt_luna (200).
        // `other_strata` contains {claude_sonnet, gpt_luna}.
        let beforeModels = [
            m("carbon", tok: 2000), m("gpt_astra", tok: 1500), m("claude_opus", tok: 1200),
            m("gpt_sol", tok: 900), m("argon", tok: 600),
            m("claude_sonnet", tok: 500), m("gpt_luna", tok: 200),
        ]
        // After background refresh in the SAME ALL scope: rank #5 and #6 swap!
        // Now rank #5 = claude_sonnet (700), rank #6 = argon (600), rank #7 = gpt_luna (200).
        // `other_strata` still has rowId == "other_strata", but its memberIds changed to {argon, gpt_luna}!
        let afterModels = [
            m("carbon", tok: 2000), m("gpt_astra", tok: 1500), m("claude_opus", tok: 1200),
            m("gpt_sol", tok: 900), m("claude_sonnet", tok: 700),
            m("argon", tok: 600), m("gpt_luna", tok: 200),
        ]

        let beforeEntries = InstrumentMath.tokenFlowDisplayEntries(models: beforeModels, maxModels: 6)
        let afterEntries = InstrumentMath.tokenFlowDisplayEntries(models: afterModels, maxModels: 6)
        let hoveredTailBefore = try #require(beforeEntries.last?.focusTarget)
        #expect(hoveredTailBefore.rowId == ModelFocusTarget.aggregatedTailPrefix)
        #expect(hoveredTailBefore.memberIds == ["claude_sonnet", "gpt_luna"])

        let rebound = try #require(InstrumentMath.reconcileFocusedTarget(
            hoveredTailBefore,
            validTargets: afterEntries.map(\.focusTarget),
            fallbackRowId: hoveredTailBefore.rowId
        ))
        #expect(rebound.rowId == ModelFocusTarget.aggregatedTailPrefix)
        #expect(rebound.memberIds == ["argon", "gpt_luna"])
        #expect(rebound != hoveredTailBefore)

        // Daily chart focused series switches cleanly from old tail (claude_sonnet=500 on D1) to new tail (argon=600 on D2)!
        let dailyLookup: [Int: DailyUsage] = [
            1: day(1, [m("claude_sonnet", tok: 500)]),
            2: day(2, [m("argon", tok: 600)]),
            3: day(3, [m("gpt_luna", tok: 200)]),
        ]
        let oldSeries = ModelFocusMatcher.focusedDailySeries(target: hoveredTailBefore, daysInMonth: 3, dayLookup: dailyLookup, isCost: false)
        let newSeries = ModelFocusMatcher.focusedDailySeries(target: rebound, daysInMonth: 3, dayLookup: dailyLookup, isCost: false)
        #expect(oldSeries.values == [500, 0, 200])
        #expect(newSeries.values == [0, 600, 200])

        // Disappearing focused row clears cleanly (or uses valid fallback)
        #expect(InstrumentMath.reconcileFocusedTarget(.single("vanished"), validTargets: afterEntries.map(\.focusTarget)) == nil)
        #expect(InstrumentMath.reconcileFocusedTarget(.single("vanished"), validTargets: afterEntries.map(\.focusTarget), fallbackRowId: "carbon")?.rowId == "carbon")
    }
}
