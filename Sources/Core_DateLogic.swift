import Foundation

// MARK: - Date utilities (Gregorian, locale-stable) — pure core
public enum AppDate {
    public static let gregorian: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = .current; return c }()
    public static let utcGregorian: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(secondsFromGMT: 0)!; return c }()

    private struct TZTable: Sendable {
        static let minEpoch = 0.0, maxEpoch = 4_102_444_800.0
        let initialOffset: Int, lastOffset: Int, lastEpoch: Double, epochs: [Double], offsets: [Int]
        init(timeZone tz: TimeZone) {
            let initOff = tz.secondsFromGMT(for: Date(timeIntervalSince1970: Self.minEpoch))
            var eps: [Double] = [], offs: [Int] = [], cursor = Date(timeIntervalSince1970: Self.minEpoch)
            while let next = tz.nextDaylightSavingTimeTransition(after: cursor) {
                let ep = next.timeIntervalSince1970
                if ep >= Self.maxEpoch || ep <= cursor.timeIntervalSince1970 { break }
                eps.append(ep); offs.append(tz.secondsFromGMT(for: next)); cursor = next
            }
            initialOffset = initOff; epochs = eps; offsets = offs
            lastEpoch = eps.last ?? Self.minEpoch; lastOffset = offs.last ?? initOff
        }
        @inline(__always)
        func offsetSeconds(forEpoch ep: Double) -> Int {
            if ep >= lastEpoch && ep < Self.maxEpoch { return lastOffset }
            if ep >= Self.minEpoch && ep < Self.maxEpoch {
                if epochs.isEmpty || ep < epochs[0] { return initialOffset }
                var lo = 0, hi = epochs.count - 1
                while lo < hi { let mid = (lo + hi + 1) >> 1; if epochs[mid] <= ep { lo = mid } else { hi = mid - 1 } }
                return offsets[lo]
            }
            return AppDate.gregorian.timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: ep))
        }
    }

    private static let localTZ = TZTable(timeZone: gregorian.timeZone)
    private static let digits2: [UInt8] = (0..<100).flatMap { (n: Int) -> [UInt8] in [UInt8(48 + n / 10), UInt8(48 + n % 10)] }
    private static let pow10Inv: [Double] = [1.0, 1e-1, 1e-2, 1e-3, 1e-4, 1e-5, 1e-6, 1e-7, 1e-8, 1e-9]

    // MARK: - Howard Hinnant proleptic Gregorian civil-day arithmetic

    @inline(__always) internal static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = year - (month <= 2 ? 1 : 0), era = (y >= 0 ? y : y - 399) / 400, yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    @inline(__always) internal static func civilFromDays(_ z: Int) -> (year: Int, month: Int, day: Int) {
        let zz = z + 719_468, era = (zz >= 0 ? zz : zz - 146_096) / 146_097, doe = zz - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100), mp = (5 * doy + 2) / 153
        let m = mp + (mp < 10 ? 3 : -9)
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }

    @inline(__always) internal static func daysFromMonday(civilDays z: Int) -> Int { let r = (z + 3) % 7; return r >= 0 ? r : r + 7 }

    @inline(__always) internal static func gregorianDaysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2: return ((year & 3 == 0 && year % 100 != 0) || year % 400 == 0) ? 29 : 28
        default: return 0
        }
    }

    @inline(__always) internal static func localCivilDay(_ date: Date) -> Int {
        let ep = date.timeIntervalSince1970
        let localSec = (ep >= 0.0 ? Int64(ep) : Int64(floor(ep))) &+ Int64(localTZ.offsetSeconds(forEpoch: ep))
        let q = localSec / 86_400; return Int((localSec % 86_400) < 0 ? q - 1 : q)
    }

    @inline(__always) internal static func localMidnightDate(civilDays: Int) -> Date? {
        let utcMid = Double(civilDays) * 86_400.0, off1 = localTZ.offsetSeconds(forEpoch: utcMid), cand = utcMid - Double(off1)
        let off2 = localTZ.offsetSeconds(forEpoch: cand)
        if off1 == off2 && localTZ.offsetSeconds(forEpoch: cand - 1.0) <= off2 { return Date(timeIntervalSince1970: cand) }
        let c = civilFromDays(civilDays)
        return gregorian.date(from: DateComponents(year: c.year, month: c.month, day: c.day))
    }

    @inline(__always) private static func write2(_ buf: UnsafeMutableBufferPointer<UInt8>, _ idx: Int, _ val: Int) {
        let o = val &* 2; buf[idx] = digits2[o]; buf[idx &+ 1] = digits2[o &+ 1]
    }

    @inline(__always) internal static func formatDayKey(year: Int, month: Int, day: Int) -> String {
        guard (0...9999).contains(year), (0...99).contains(month), (0...99).contains(day) else { return String(format: "%04d-%02d-%02d", year, month, day) }
        let yHi = year / 100, yLo = year &- yHi &* 100
        return String(unsafeUninitializedCapacity: 10) { b in write2(b, 0, yHi); write2(b, 2, yLo); b[4] = 45; write2(b, 5, month); b[7] = 45; write2(b, 8, day); return 10 }
    }

    @inline(__always) internal static func formatDayKey(civilDays: Int) -> String {
        let c = civilFromDays(civilDays); return formatDayKey(year: c.year, month: c.month, day: c.day)
    }

    @inline(__always) internal static func formatMonthKey(year: Int, month: Int) -> String {
        guard (0...9999).contains(year), (0...99).contains(month) else { return String(format: "%04d-%02d", year, month) }
        let yHi = year / 100, yLo = year &- yHi &* 100
        return String(unsafeUninitializedCapacity: 7) { b in write2(b, 0, yHi); write2(b, 2, yLo); b[4] = 45; write2(b, 5, month); return 7 }
    }

    // MARK: - Public Date API

    public static func dayKey(_ date: Date) -> String {
        let ep = date.timeIntervalSince1970
        guard ep.isFinite, ep > -62_135_596_800.0, ep < 253_402_300_800.0 else {
            let c = gregorian.dateComponents([.year, .month, .day], from: date)
            return formatDayKey(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0)
        }
        return formatDayKey(civilDays: localCivilDay(date))
    }

    public static func monthKey(_ date: Date) -> String {
        let ep = date.timeIntervalSince1970
        guard ep.isFinite, ep > -62_135_596_800.0, ep < 253_402_300_800.0 else {
            let c = gregorian.dateComponents([.year, .month], from: date)
            return formatMonthKey(year: c.year ?? 0, month: c.month ?? 0)
        }
        let c = civilFromDays(localCivilDay(date))
        return formatMonthKey(year: c.year, month: c.month)
    }

    public static func mondayOfWeek(containing date: Date) -> Date? {
        let ep = date.timeIntervalSince1970
        guard ep.isFinite, ep > -62_135_596_800.0, ep < 253_402_300_800.0 else {
            let wd = gregorian.component(.weekday, from: date)
            return gregorian.date(byAdding: .day, value: -((wd + 5) % 7), to: date).map { gregorian.startOfDay(for: $0) }
        }
        let z = localCivilDay(date); return localMidnightDate(civilDays: z &- daysFromMonday(civilDays: z))
    }

    public static func daysInMonth(year: Int, month: Int) -> Int? {
        ((1...12).contains(month) && year >= 1) ? gregorianDaysInMonth(year: year, month: month) : nil
    }

    public static func monthDateRange(year: Int, month: Int) -> String {
        let day = daysInMonth(year: year, month: month) ?? 28
        guard (0...9999).contains(year), (0...99).contains(month) else { return String(format: "%04d-%02d-01:%04d-%02d-%02d", year, month, year, month, day) }
        let yHi = year / 100, yLo = year &- yHi &* 100
        return String(unsafeUninitializedCapacity: 21) { b in
            write2(b, 0, yHi); write2(b, 2, yLo); b[4] = 45; write2(b, 5, month); b[7] = 45; b[8] = 48; b[9] = 49; b[10] = 58
            write2(b, 11, yHi); write2(b, 13, yLo); b[15] = 45; write2(b, 16, month); b[18] = 45; write2(b, 19, day); return 21
        }
    }

    public static func deriveToday(_ daily: [DailyUsage]?, now: Date = Date()) -> PeriodUsage {
        let todayStr = dayKey(now)
        if let day = daily?.first(where: { $0.dateString == todayStr }) {
            return PeriodUsage(cost: day.cost, models: day.models, totalMessages: day.models.reduce(0) { $0 + $1.messages }, totalTokens: day.totalTokens)
        }
        return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
    }

    public static func deriveWeek(_ daily: [DailyUsage]?, now: Date = Date()) -> PeriodUsage {
        guard let daily = daily, let monday = mondayOfWeek(containing: now) else {
            return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        }
        let monDay = localCivilDay(monday), monStr = formatDayKey(civilDays: monDay), sunStr = formatDayKey(civilDays: monDay &+ 6)
        return UsageParser.mergeDailyUsages(daily.filter { isValidDayKey($0.dateString) && $0.dateString >= monStr && $0.dateString <= sunStr })
    }

    // MARK: - Zero-Allocation UTF-8 Helpers & Validators

    @inline(__always) private static func isASCIIWS(_ b: UInt8) -> Bool { b <= 32 && (b == 32 || (b >= 9 && b <= 13)) }
    @inline(__always) internal static func asciiInt2(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> Int {
        let a = Int(p[i]) &- 48, b = Int(p[i &+ 1]) &- 48
        return ((a | b) < 0 || a > 9 || b > 9) ? -1 : a &* 10 &+ b
    }
    @inline(__always) internal static func asciiInt4(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> Int {
        let hi = asciiInt2(p, i), lo = asciiInt2(p, i &+ 2); return (hi | lo) < 0 ? -1 : hi &* 100 &+ lo
    }

    @inline(__always) internal static func withReadOnlyUTF8<R>(_ s: String, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        if let res = s.utf8.withContiguousStorageIfAvailable(body) { return res }
        let count = s.utf8.count
        if count <= 64 {
            return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(1, count)) { tmp in
                var i = 0; for b in s.utf8 { tmp[i] = b; i &+= 1 }
                return body(UnsafeBufferPointer(start: tmp.baseAddress, count: count))
            }
        }
        var copy = s; return copy.withUTF8(body)
    }

    private static func checkSentinel(_ raw: String, dayKeyOnly: Bool) -> Bool {
        if raw.isEmpty { return true }
        return withReadOnlyUTF8(raw) { buf in
            var s = 0, e = buf.count
            while s < e && isASCIIWS(buf[s]) { s &+= 1 }; while e > s && isASCIIWS(buf[e &- 1]) { e &-= 1 }
            if s == e { return true }
            if buf[s] >= 128 || buf[e &- 1] >= 128 {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty || t.hasPrefix("0000-") || t.hasPrefix(dayKeyOnly ? "0001-" : "0001-01-01")
            }
            let len = e &- s
            guard len >= 5, buf[s] == 48, buf[s &+ 1] == 48, buf[s &+ 2] == 48, buf[s &+ 4] == 45 else { return false }
            if buf[s &+ 3] == 48 { return true }
            guard buf[s &+ 3] == 49 else { return false }
            return dayKeyOnly || (len >= 10 && buf[s &+ 5] == 48 && buf[s &+ 6] == 49 && buf[s &+ 7] == 45 && buf[s &+ 8] == 48 && buf[s &+ 9] == 49)
        }
    }

    public static func isSentinelTimestamp(_ raw: String?) -> Bool { raw.map { checkSentinel($0, dayKeyOnly: false) } ?? true }
    public static func isSentinelDayKey(_ dayKey: String) -> Bool { checkSentinel(dayKey, dayKeyOnly: true) }

    public static func isValidMonthKey(_ key: String) -> Bool {
        let u = key.utf8; guard u.count == 7 else { return false }
        var it = u.makeIterator()
        let y0 = Int(it.next()!) &- 48, y1 = Int(it.next()!) &- 48, y2 = Int(it.next()!) &- 48, y3 = Int(it.next()!) &- 48
        guard it.next()! == 45 else { return false }
        let m0 = Int(it.next()!) &- 48, m1 = Int(it.next()!) &- 48
        if (y0 | y1 | y2 | y3 | m0 | m1) < 0 || y0 > 9 || y1 > 9 || y2 > 9 || y3 > 9 || m0 > 9 || m1 > 9 { return false }
        let year = y0 &* 1000 &+ y1 &* 100 &+ y2 &* 10 &+ y3, month = m0 &* 10 &+ m1
        return year >= 1970 && year <= 9998 && month >= 1 && month <= 12
    }

    @inline(__always)
    internal static func parseDayKeyComponents(_ key: String, minYear: Int = 1970, maxYear: Int = 9998) -> (year: Int, month: Int, day: Int)? {
        let u = key.utf8; guard u.count == 10 else { return nil }
        var it = u.makeIterator()
        let y0 = Int(it.next()!) &- 48, y1 = Int(it.next()!) &- 48, y2 = Int(it.next()!) &- 48, y3 = Int(it.next()!) &- 48
        guard it.next()! == 45 else { return nil }
        let m0 = Int(it.next()!) &- 48, m1 = Int(it.next()!) &- 48
        guard it.next()! == 45 else { return nil }
        let d0 = Int(it.next()!) &- 48, d1 = Int(it.next()!) &- 48
        if (y0 | y1 | y2 | y3 | m0 | m1 | d0 | d1) < 0
            || y0 > 9 || y1 > 9 || y2 > 9 || y3 > 9 || m0 > 9 || m1 > 9 || d0 > 9 || d1 > 9 { return nil }
        let year = y0 &* 1000 &+ y1 &* 100 &+ y2 &* 10 &+ y3, month = m0 &* 10 &+ m1, day = d0 &* 10 &+ d1
        guard year >= minYear, year <= maxYear, month >= 1, month <= 12, day >= 1, day <= gregorianDaysInMonth(year: year, month: month) else { return nil }
        return (year, month, day)
    }

    public static func isValidDayKey(_ key: String) -> Bool { parseDayKeyComponents(key) != nil }

    // MARK: - Zero-Allocation RFC3339 / ISO-8601 Parser

    @inline(__always)
    internal static func parseISO8601Epoch(_ buf: UnsafeBufferPointer<UInt8>, start rawStart: Int, end rawEnd: Int) -> Double? {
        var s = rawStart, e = rawEnd
        while s < e && isASCIIWS(buf[s]) { s &+= 1 }; while e > s && isASCIIWS(buf[e &- 1]) { e &-= 1 }
        guard e &- s >= 20, buf[s &+ 4] == 45, buf[s &+ 7] == 45,
              (buf[s &+ 10] == 84 || buf[s &+ 10] == 116 || buf[s &+ 10] == 32), buf[s &+ 13] == 58, buf[s &+ 16] == 58 else { return nil }
        let year = asciiInt4(buf, s), month = asciiInt2(buf, s &+ 5), day = asciiInt2(buf, s &+ 8)
        let hour = asciiInt2(buf, s &+ 11), minute = asciiInt2(buf, s &+ 14), second = asciiInt2(buf, s &+ 17)
        guard year >= 2, month >= 1, month <= 12, day >= 1, day <= gregorianDaysInMonth(year: year, month: month),
              hour >= 0, hour <= 23, minute >= 0, minute <= 59, second >= 0, second <= 60 else { return nil }
        var i = s &+ 19, frac = 0.0
        if i < e && (buf[i] == 46 || buf[i] == 44) {
            i &+= 1; let fs = i; var digits: Int64 = 0, cnt = 0
            while i < e {
                let d = Int64(buf[i]) &- 48; if d < 0 || d > 9 { break }
                if cnt < 9 { digits = digits &* 10 &+ d; cnt &+= 1 }; i &+= 1
            }
            guard i > fs else { return nil }; frac = Double(digits) * pow10Inv[cnt]
        }
        guard i < e else { return nil }
        let tzOff: Int, b = buf[i]
        if b == 90 || b == 122 { guard i &+ 1 == e else { return nil }; tzOff = 0 }
        else if b == 43 || b == 45 {
            let sign = b == 43 ? 1 : -1; i &+= 1; guard i &+ 2 <= e else { return nil }
            let tzH = asciiInt2(buf, i); guard tzH >= 0 && tzH <= 23 else { return nil }; i &+= 2
            var tzM = 0
            if i < e { if buf[i] == 58 { i &+= 1 }; guard i &+ 2 == e else { return nil }; tzM = asciiInt2(buf, i); guard tzM >= 0 && tzM <= 59 else { return nil } }
            tzOff = sign &* (tzH &* 3600 &+ tzM &* 60)
        } else { return nil }
        let baseSec = Int64(daysFromCivil(year: year, month: month, day: day)) &* 86_400 &+ Int64(hour &* 3600 &+ minute &* 60 &+ min(second, 59) &- tzOff)
        return Double(baseSec) + frac + (second == 60 ? 1.0 : 0.0)
    }

    public static func parseISO8601(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        let ep = withReadOnlyUTF8(raw) { buf -> Double? in
            if !buf.isEmpty && (buf[0] >= 128 || buf[buf.count &- 1] >= 128) { return Double.nan }
            return parseISO8601Epoch(buf, start: 0, end: buf.count)
        }
        guard let val = ep else { return nil }
        if val.isNaN {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return withReadOnlyUTF8(t) { parseISO8601Epoch($0, start: 0, end: $0.count).map(Date.init(timeIntervalSince1970:)) }
        }
        return Date(timeIntervalSince1970: val)
    }
}
