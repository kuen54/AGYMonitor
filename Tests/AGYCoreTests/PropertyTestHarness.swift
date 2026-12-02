import Foundation
import Testing
@testable import AGYCore

// MARK: - Deterministic Seeded PRNG (SplitMix64)

/// Deterministic, zero-dependency 64-bit SplitMix64 PRNG for reproducible property-based tests.
/// Same seed produces bit-identical trial sequences across macOS arm64 / x86_64 and Swift versions.
struct SeededPRNG: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextBool(probability: Double = 0.5) -> Bool {
        nextUnitDouble() < probability
    }

    /// Uniform Double in `[0.0, 1.0)`.
    mutating func nextUnitDouble() -> Double {
        Double(next() >> 11) * (1.0 / Double(UInt64(1) << 53))
    }

    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        guard range.lowerBound < range.upperBound else { return range.lowerBound }
        return range.lowerBound + nextUnitDouble() * (range.upperBound - range.lowerBound)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let lower = range.lowerBound
        let upper = range.upperBound
        guard lower < upper else { return lower }
        let span = UInt64(bitPattern: Int64(upper) &- Int64(lower)) &+ 1
        if span == 0 {
            return Int(truncatingIfNeeded: next())
        }
        return Int(Int64(lower) &+ Int64(bitPattern: next() % span))
    }

    mutating func nextUInt32(in range: ClosedRange<UInt32>) -> UInt32 {
        let span = UInt64(range.upperBound - range.lowerBound) + 1
        return range.lowerBound + UInt32(next() % span)
    }

    mutating func nextUInt64(in range: ClosedRange<UInt64>) -> UInt64 {
        let lower = range.lowerBound
        let upper = range.upperBound
        guard lower < upper else { return lower }
        let span = upper - lower
        if span == UInt64.max { return next() }
        return lower + (next() % (span + 1))
    }

    mutating func pick<T>(_ items: [T]) -> T {
        precondition(!items.isEmpty, "Cannot pick from empty array")
        return items[nextInt(in: 0...(items.count - 1))]
    }

    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var copy = items
        if copy.count <= 1 { return copy }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = nextInt(in: 0...i)
            copy.swapAt(i, j)
        }
        return copy
    }

    /// Generates both normal and adversarial floating-point values (`NaN`, `±Infinity`, `-0.0`, `0.0`, huge).
    mutating func nextAdversarialDouble(normalRange: ClosedRange<Double> = -1000.0...1000.0) -> Double {
        switch nextInt(in: 0...11) {
        case 0: return .nan
        case 1: return .infinity
        case 2: return -.infinity
        case 3: return -0.0
        case 4: return 0.0
        case 5: return 1e308
        case 6: return -1e308
        case 7: return Double.leastNonzeroMagnitude
        default: return nextDouble(in: normalRange)
        }
    }

    mutating func nextString(alphabet: [Character], lengthRange: ClosedRange<Int>) -> String {
        let len = nextInt(in: lengthRange)
        var out = ""
        out.reserveCapacity(len)
        for _ in 0..<len {
            out.append(pick(alphabet))
        }
        return out
    }

    static let alnumChars: [Character] = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
    static let lowerAlphaChars: [Character] = Array("abcdefghijklmnopqrstuvwxyz")
    static let unicodeSampleChars: [Character] = [
        "a", "Z", "0", "-", "_", " ", "/", "中", "文", "日", "本", "語", "é", "ü", "λ", "🚀", "⚡", "π"
    ]

    mutating func nextSafeId(lengthRange: ClosedRange<Int> = 4...18) -> String {
        let first = pick(Self.lowerAlphaChars)
        let restLen = max(0, nextInt(in: lengthRange) - 1)
        return String(first) + nextString(alphabet: Self.alnumChars, lengthRange: restLen...restLen)
    }

    mutating func nextUnicodeString(lengthRange: ClosedRange<Int> = 1...24) -> String {
        nextString(alphabet: Self.unicodeSampleChars, lengthRange: lengthRange)
    }

    mutating func nextRandomData(lengthRange: ClosedRange<Int> = 0...64) -> Data {
        let len = nextInt(in: lengthRange)
        var bytes = [UInt8]()
        bytes.reserveCapacity(len)
        for _ in 0..<len {
            bytes.append(UInt8(truncatingIfNeeded: next()))
        }
        return Data(bytes)
    }
}

// MARK: - Domain Generators

enum Gen {
    static let modelTokens: [String] = [
        "gemini-4-carbon", "gemini-4-argon", "gemini-4-neon", "gemini-4-hydrogen",
        "gemini-3.8-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro", "gemini-1.5-ultra",
        "gemini-pro-orchestrator", "gemini-pro-orchestrator-argon", "gemini-pro-orchestrator-neon",
        "gemini-flash-worker-agy", "claude-opus-5-5", "claude-sonnet-4-6", "claude-haiku-4-5",
        "gpt-oss-120b", "custom-model", "Orchestrator (Neon)", "Orchestrator (Argon)",
        "Gemini 4 Hydrogen (Orchestrator)", "unknown-x"
    ]

    static let modelPrefixes: [String] = ["", "gemini/", "vertex_ai/", "anthropic/", "  ", "\t"]
    static let modelSuffixes: [String] = ["", "-low", "-medium", "-high", "-xhigh", "-tiered", "-tiered-xhigh", "  "]

    static func modelString(_ rng: inout SeededPRNG) -> String {
        if rng.nextBool(probability: 0.15) {
            return rng.nextString(alphabet: SeededPRNG.alnumChars, lengthRange: 0...20)
        }
        let prefix = rng.pick(modelPrefixes)
        let core = rng.pick(modelTokens)
        let suffix = rng.pick(modelSuffixes)
        var s = prefix + core + suffix
        if rng.nextBool(probability: 0.3) { s = s.uppercased() }
        return s
    }

    static func daysInGregorianMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
            return leap ? 29 : 28
        default: return 0
        }
    }

    struct CalendarSample: Equatable, Sendable {
        let year: Int
        let month: Int
        let day: Int
        let dayKey: String
        let monthKey: String
        let localNoonDate: Date
    }

    static func validCalendarSample(
        _ rng: inout SeededPRNG,
        yearRange: ClosedRange<Int> = 1975...2099
    ) -> CalendarSample {
        let y = rng.nextInt(in: yearRange)
        let m = rng.nextInt(in: 1...12)
        let maxD = daysInGregorianMonth(year: y, month: m)
        let d = rng.nextInt(in: 1...maxD)
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 12
        comps.minute = rng.nextInt(in: 0...59)
        comps.second = rng.nextInt(in: 0...59)
        let date = AppDate.gregorian.date(from: comps) ?? Date(timeIntervalSince1970: 1_760_000_000)
        let dayKey = String(format: "%04d-%02d-%02d", y, m, d)
        let monthKey = String(format: "%04d-%02d", y, m)
        return CalendarSample(year: y, month: m, day: d, dayKey: dayKey, monthKey: monthKey, localNoonDate: date)
    }

    static func iso8601String(
        _ rng: inout SeededPRNG,
        yearRange: ClosedRange<Int> = 2000...2050
    ) -> (raw: String, expectedEpoch: Double) {
        let y = rng.nextInt(in: yearRange)
        let m = rng.nextInt(in: 1...12)
        let maxD = daysInGregorianMonth(year: y, month: m)
        let d = rng.nextInt(in: 1...maxD)
        let hh = rng.nextInt(in: 0...23)
        let mm = rng.nextInt(in: 0...59)
        let ss = rng.nextInt(in: 0...59)

        let fracDigits = rng.nextInt(in: 0...9)
        var fracStr = ""
        var fracVal = 0.0
        if fracDigits > 0 {
            var nanos: Int64 = 0
            var digits = ""
            for _ in 0..<fracDigits {
                let dig = rng.nextInt(in: 0...9)
                digits.append(Character("\(dig)"))
                nanos = nanos * 10 + Int64(dig)
            }
            for _ in fracDigits..<9 { nanos *= 10 }
            fracStr = "." + digits
            fracVal = Double(nanos) / 1_000_000_000.0
        }

        let tzStyle = rng.nextInt(in: 0...3)
        let tzStr: String
        let tzOffsetSec: Int
        switch tzStyle {
        case 0:
            tzStr = "Z"
            tzOffsetSec = 0
        case 1:
            tzStr = "z"
            tzOffsetSec = 0
        case 2:
            let sign = rng.nextBool() ? 1 : -1
            let oh = rng.nextInt(in: 0...14)
            let om = rng.pick([0, 15, 30, 45])
            tzStr = String(format: "%@%02d:%02d", sign > 0 ? "+" : "-", oh, om)
            tzOffsetSec = sign * (oh * 3600 + om * 60)
        default:
            let sign = rng.nextBool() ? 1 : -1
            let oh = rng.nextInt(in: 0...14)
            let om = rng.pick([0, 30])
            tzStr = String(format: "%@%02d%02d", sign > 0 ? "+" : "-", oh, om)
            tzOffsetSec = sign * (oh * 3600 + om * 60)
        }

        let sep = rng.pick(["T", "t", " "])
        let raw = String(format: "%04d-%02d-%02d%@%02d:%02d:%02d%@%@", y, m, d, sep, hh, mm, ss, fracStr, tzStr)

        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = hh
        comps.minute = mm
        comps.second = ss
        let base = AppDate.utcGregorian.date(from: comps)!
        let expected = base.timeIntervalSince1970 + fracVal - Double(tzOffsetSec)
        return (raw, expected)
    }

    static func invalidDayKey(_ rng: inout SeededPRNG) -> String {
        switch rng.nextInt(in: 0...11) {
        case 0: return "0001-01-01"
        case 1: return "0000-01-01"
        case 2: return "unknown"
        case 3: return ""
        case 4: return "2026-02-29" // 2026 is not leap
        case 5: return "2026-02-30"
        case 6: return "2026-04-31"
        case 7: return "2026-13-01"
        case 8: return "2026-00-10"
        case 9: return "1969-12-31"
        case 10: return "9999-01-01"
        default: return "2026-11-00"
        }
    }

    static func unsafeConversationId(_ rng: inout SeededPRNG) -> String {
        switch rng.nextInt(in: 0...7) {
        case 0: return ""
        case 1: return "../escape"
        case 2: return "a/b"
        case 3: return "a\\b"
        case 4: return ".hidden"
        case 5: return "abc..def"
        case 6: return "bad\0id"
        default: return "ctrl\u{07}id"
        }
    }

    static func dailyUsage(
        _ rng: inout SeededPRNG,
        year: Int,
        month: Int,
        day: Int
    ) -> DailyUsage {
        let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
        let modelCount = rng.nextInt(in: 1...4)
        var picked = Array(rng.shuffled(ModelClass.allCases).prefix(modelCount))
        picked.sort {
            (ModelClass.allCases.firstIndex(of: $0) ?? 0) < (ModelClass.allCases.firstIndex(of: $1) ?? 0)
        }
        var models: [ModelUsage] = []
        var totalCost = 0.0
        var totalTokens = 0
        for cls in picked {
            let inp = rng.nextInt(in: 0...50_000)
            let out = rng.nextInt(in: 0...10_000)
            let cr = rng.nextInt(in: 0...80_000)
            let cw = rng.nextInt(in: 0...20_000)
            let msgs = rng.nextInt(in: 1...25)
            let cost = Double(rng.nextInt(in: 1...2500)) / 100.0
            let mu = ModelUsage(
                id: cls.rawValue,
                name: cls.displayName,
                cost: cost,
                messages: msgs,
                inputTokens: inp,
                outputTokens: out,
                cacheRead: cr,
                cacheWrite: cw
            )
            models.append(mu)
            totalCost += cost
            totalTokens += mu.totalTokens
        }
        return DailyUsage(
            dateString: dateStr,
            day: day,
            cost: totalCost,
            totalTokens: totalTokens,
            models: models
        )
    }

    static func activeIntervals(_ rng: inout SeededPRNG, countRange: ClosedRange<Int> = 1...8) -> [ActiveInterval] {
        let n = rng.nextInt(in: countRange)
        var pts: [Int] = []
        pts.reserveCapacity(n * 2)
        for _ in 0..<(n * 2) {
            pts.append(rng.nextInt(in: 0...86400))
        }
        pts.sort()
        var out: [ActiveInterval] = []
        var i = 0
        while i + 1 < pts.count {
            let s = pts[i]
            let e = pts[i + 1]
            if e > s {
                let model = rng.nextBool(probability: 0.85) ? rng.pick(ModelClass.allCases).rawValue : nil
                out.append(ActiveInterval(startSec: s, endSec: e, model: model))
            }
            i += 2
        }
        return out
    }

    /// Encode UTF-8 string using protobuf text-format octal escapes (`\ooo`) for non-ASCII bytes.
    static func pbtxtOctalEscape(_ text: String) -> String {
        var out = ""
        for b in text.utf8 {
            if b == 0x5C {
                out.append("\\\\")
            } else if b == 0x22 {
                out.append("\\\"")
            } else if b == 0x0A {
                out.append("\\n")
            } else if b >= 0x20 && b < 0x7F {
                out.append(Character(UnicodeScalar(b)))
            } else {
                out.append(String(format: "\\%03o", b))
            }
        }
        return out
    }

    static func menuBarDisplay(
        _ rng: inout SeededPRNG,
        displayId: UInt32,
        xOrigin: Double? = nil,
        notched: Bool? = nil,
        ephemeral: Bool? = nil,
        isBuiltin: Bool = false,
        isMain: Bool = false
    ) -> MenuBarDisplayDescriptor {
        let w = Double(rng.pick([1280, 1440, 1512, 1728, 1920, 2560]))
        let h = Double(rng.pick([800, 900, 982, 1080, 1117, 1440]))
        let ox = xOrigin ?? Double(rng.pick([-2560, -1920, 0, 1512]))
        let oy = Double(rng.pick([-200, 0, 100]))
        let hasNotch = notched ?? rng.nextBool(probability: 0.4)
        let isEph = ephemeral ?? rng.nextBool(probability: 0.25)
        let menuH: Double = isEph ? 0.0 : (hasNotch ? 37.0 : 25.0)
        let dockBottom: Double = rng.nextBool(probability: 0.5) ? 54.0 : 0.0
        let frame = ScreenRect(x: ox, y: oy, width: w, height: h)
        let visible = ScreenRect(x: ox, y: oy + dockBottom, width: w, height: h - menuH - dockBottom)

        var auxLeft: ScreenRect? = nil
        var auxRight: ScreenRect? = nil
        var safeTop = 0.0
        if hasNotch {
            safeTop = 37.0
            let notchW = 200.0
            let sideW = (w - notchW) * 0.5
            auxLeft = ScreenRect(x: ox, y: oy + h - safeTop, width: sideW, height: safeTop)
            auxRight = ScreenRect(x: ox + sideW + notchW, y: oy + h - safeTop, width: sideW, height: safeTop)
        }
        return MenuBarDisplayDescriptor(
            displayId: displayId,
            frame: frame,
            visibleFrame: visible,
            auxiliaryTopLeftArea: auxLeft,
            auxiliaryTopRightArea: auxRight,
            safeAreaTop: safeTop,
            isBuiltin: isBuiltin,
            isMain: isMain,
            isFullscreen: isEph && rng.nextBool()
        )
    }

    static func protobufTimestamp(_ epochSeconds: Int64, nanos: Int32 = 0) -> Data {
        var out = ProtobufWire.encodeVarintField(1, UInt64(bitPattern: epochSeconds))
        if nanos != 0 {
            out.append(ProtobufWire.encodeVarintField(2, UInt64(bitPattern: Int64(nanos))))
        }
        return out
    }

    static func randomProtobufNoise(_ rng: inout SeededPRNG) -> Data {
        switch rng.nextInt(in: 0...4) {
        case 0:
            return rng.nextRandomData(lengthRange: 0...64)
        case 1:
            // Truncated varint (all high bits set)
            return Data(repeating: 0xFF, count: rng.nextInt(in: 1...20))
        case 2:
            // Valid tag with huge length claiming more bytes than remain
            var d = ProtobufWire.encodeTag(fieldNumber: rng.nextInt(in: 1...30), wireType: 2)
            d.append(ProtobufWire.encodeVarint(999_999))
            d.append(rng.nextRandomData(lengthRange: 0...8))
            return d
        case 3:
            // Nested valid fields with random wire types
            var d = Data()
            let count = rng.nextInt(in: 1...8)
            for _ in 0..<count {
                let f = rng.nextInt(in: 1...32)
                switch rng.nextInt(in: 0...2) {
                case 0: d.append(ProtobufWire.encodeVarintField(f, rng.next()))
                case 1: d.append(ProtobufWire.encodeBytesField(f, rng.nextRandomData(lengthRange: 0...12)))
                default: d.append(ProtobufWire.encodeFloat64Field(f, rng.nextAdversarialDouble()))
                }
            }
            return d
        default:
            return Data()
        }
    }
}

// MARK: - Automatic Minimal-Counterexample Shrinkers

enum Shrink {
    static func int(_ v: Int) -> [Int] {
        guard v != 0 else { return [] }
        var out: [Int] = [0]
        var cur = v / 2
        while cur != 0 && cur != v {
            out.append(cur)
            cur /= 2
        }
        let towardZero = v > 0 ? v - 1 : v + 1
        if towardZero != 0 && !out.contains(towardZero) {
            out.append(towardZero)
        }
        return out
    }

    static func double(_ v: Double) -> [Double] {
        guard v.isFinite, v != 0.0 else { return [] }
        var out: [Double] = [0.0]
        let trunc = v.rounded(.towardZero)
        if trunc != v { out.append(trunc) }
        let half = v * 0.5
        if abs(half) > 1e-6 && half != v { out.append(half) }
        return out
    }

    static func string(_ s: String) -> [String] {
        guard !s.isEmpty else { return [] }
        var out: [String] = [""]
        let chars = Array(s)
        if chars.count > 1 {
            let mid = chars.count / 2
            out.append(String(chars[0..<mid]))
            out.append(String(chars[mid..<chars.count]))
            for i in 0..<min(chars.count, 16) {
                var copy = chars
                copy.remove(at: i)
                out.append(String(copy))
            }
        }
        return out
    }

    static func array<T>(_ arr: [T], elementShrink: ((T) -> [T])? = nil) -> [[T]] {
        guard !arr.isEmpty else { return [] }
        var out: [[T]] = [[]]
        if arr.count > 1 {
            let mid = arr.count / 2
            out.append(Array(arr[0..<mid]))
            out.append(Array(arr[mid..<arr.count]))
            for i in 0..<min(arr.count, 16) {
                var copy = arr
                copy.remove(at: i)
                out.append(copy)
            }
        }
        if let shrinkElem = elementShrink {
            for i in 0..<min(arr.count, 8) {
                for candidate in shrinkElem(arr[i]).prefix(4) {
                    var copy = arr
                    copy[i] = candidate
                    out.append(copy)
                }
            }
        }
        return out
    }

    static func data(_ d: Data) -> [Data] {
        guard !d.isEmpty else { return [] }
        var out: [Data] = [Data()]
        if d.count > 1 {
            let mid = d.count / 2
            out.append(d.prefix(mid))
            out.append(d.suffix(d.count - mid))
            for i in 0..<min(d.count, 16) {
                var copy = d
                copy.remove(at: copy.index(copy.startIndex, offsetBy: i))
                out.append(copy)
            }
        }
        return out
    }
}

// MARK: - Property Runner with Automatic Shrinking

enum PropertyVerdict: Equatable, Sendable {
    case pass
    case fail(String)
}

enum PropertyRunner {
    static let defaultTrials: Int = 250
    static let maxShrinkSteps: Int = 400

    /// Runs `trials` randomized inputs generated deterministically from `seed`.
    /// On the first failure, greedily shrinks the failing input using `shrink` to produce a minimal
    /// counterexample and records a Swift Testing `Issue` with full reproduction metadata.
    static func forAll<Input>(
        _ name: String,
        seed: UInt64,
        trials: Int = defaultTrials,
        sourceLocation: SourceLocation = #_sourceLocation,
        generate: (inout SeededPRNG) -> Input,
        shrink: ((Input) -> [Input])? = nil,
        property: (Input) -> PropertyVerdict
    ) {
        var rng = SeededPRNG(seed: seed)
        for trial in 0..<trials {
            let input = generate(&rng)
            if case .fail(let initialReason) = property(input) {
                var minimal = input
                var minimalReason = initialReason
                var steps = 0

                if let shrinkFn = shrink {
                    var improved = true
                    while improved && steps < maxShrinkSteps {
                        improved = false
                        for candidate in shrinkFn(minimal) {
                            steps += 1
                            if steps > maxShrinkSteps { break }
                            if case .fail(let reason) = property(candidate) {
                                minimal = candidate
                                minimalReason = reason
                                improved = true
                                break
                            }
                        }
                    }
                }

                let message = """
                Property FAILED: \(name)
                  seed: 0x\(String(seed, radix: 16))
                  trial: \(trial)/\(trials)
                  shrinkSteps: \(steps)
                  reason: \(minimalReason)
                  minimalCounterexample: \(String(describing: minimal).prefix(600))
                """
                Issue.record(Comment(rawValue: message), sourceLocation: sourceLocation)
                return
            }
        }
    }
}

/// Convenience assertion helper returning `PropertyVerdict`.
@inline(__always)
func propCheck(_ condition: Bool, _ message: @autoclosure () -> String) -> PropertyVerdict {
    condition ? .pass : .fail(message())
}
