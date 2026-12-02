import Foundation

// MARK: - Active-time formatting / bucketing / grid math — pure core
public enum TimeLogic {
    public static func formatDurationShort(_ seconds: Int) -> String {
        if seconds <= 0 { return "0min" }
        if seconds < 3600 { return "\(max(1, seconds / 60))min" }
        if seconds <= 1_000_000_000 {
            let t = Int(((Double(seconds) / 3600.0) * 10.0).rounded(.toNearestOrEven))
            return "\(t / 10).\(t % 10)hr"
        }
        return String(format: "%.1fhr", Double(seconds) / 3600.0)
    }

    public static func formatClock(_ secondsOfDay: Int) -> String {
        let s = min(max(secondsOfDay, 0), 86_400), h = s / 3600, m = (s % 3600) / 60
        return String(unsafeUninitializedCapacity: 5) { b in
            b[0] = UInt8(48 + h / 10); b[1] = UInt8(48 + h % 10); b[2] = 58
            b[3] = UInt8(48 + m / 10); b[4] = UInt8(48 + m % 10); return 5
        }
    }

    public static func heatLevel(_ seconds: Int) -> Int {
        seconds <= 0 ? 0 : (seconds < 3600 ? 1 : (seconds < 10_800 ? 2 : (seconds < 21_600 ? 3 : 4)))
    }

    public static func weekDayKeys(monday: Date) -> [String] {
        let start = AppDate.localCivilDay(monday)
        return (0..<7).map { AppDate.formatDayKey(civilDays: start &+ $0) }
    }

    public static func weeksOfMonth(year: Int, month: Int) -> [Date] {
        guard (1...12).contains(month), year >= 1 else { return [] }
        let first = AppDate.daysFromCivil(year: year, month: month, day: 1), end = first &+ AppDate.gregorianDaysInMonth(year: year, month: month)
        var mon = first &- AppDate.daysFromMonday(civilDays: first), out: [Date] = []
        out.reserveCapacity(6)
        while mon < end { if let d = AppDate.localMidnightDate(civilDays: mon) { out.append(d) }; mon &+= 7 }
        return out
    }

    public static func defaultWeekMonday(year: Int, month: Int, today: Date) -> Date? {
        let tc = AppDate.civilFromDays(AppDate.localCivilDay(today))
        return (tc.year == year && tc.month == month) ? AppDate.mondayOfWeek(containing: today) : weeksOfMonth(year: year, month: month).first
    }

    public static func weekIndex(of monday: Date, in weeks: [Date]) -> Int? {
        let target = AppDate.localCivilDay(monday); return weeks.firstIndex { AppDate.localCivilDay($0) == target }
    }

    public static func totalSeconds(in days: [String: DayTimeUsage], dayKeys: [String]) -> Int {
        var total = 0; for k in dayKeys { total &+= days[k]?.totalSeconds ?? 0 }; return total
    }

    public static func longestIntervalSeconds(in days: [String: DayTimeUsage], dayKeys: [String]) -> Int {
        var longest = 0
        for k in dayKeys { if let ivs = days[k]?.intervals { for iv in ivs where iv.durationSeconds > longest { longest = iv.durationSeconds } } }
        return longest
    }

    public static func renderedDayKeys(_ dayKeys: [String], monthPrefix: String, days: [String: DayTimeUsage]) -> [String] {
        dayKeys.filter { $0.hasPrefix(monthPrefix) || days[$0] != nil }
    }

    public static func avgDivisor(dayKeys: [String], todayKey: String, renderedCount: Int) -> Int {
        if let idx = dayKeys.firstIndex(of: todayKey) { return idx + 1 }
        guard let first = dayKeys.first, first <= todayKey else { return 1 }
        return max(1, renderedCount)
    }

    // MARK: Year grid (53/54 cols x 7 rows, Monday-first — CE-01 safe)

    @inline(__always) internal static func yearGridStartMondayDay(year: Int) -> Int {
        let jan1 = AppDate.daysFromCivil(year: year, month: 1, day: 1)
        return jan1 &- AppDate.daysFromMonday(civilDays: jan1)
    }

    public static func yearGridStartMonday(year: Int) -> Date? {
        year >= 1 ? AppDate.localMidnightDate(civilDays: yearGridStartMondayDay(year: year)) : nil
    }

    public static func date(fromDayKey key: String) -> Date? {
        guard let c = AppDate.parseDayKeyComponents(key, minYear: 2, maxYear: 9999) else { return nil }
        return AppDate.localMidnightDate(civilDays: AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day))
    }

    public static func gridPosition(dayKey: String, startMonday: Date) -> (col: Int, row: Int)? {
        guard let c = AppDate.parseDayKeyComponents(dayKey, minYear: 2, maxYear: 9999) else { return nil }
        let dayCount = AppDate.daysFromCivil(year: c.year, month: c.month, day: c.day) &- AppDate.localCivilDay(startMonday)
        guard dayCount >= 0 else { return nil }
        let col = dayCount / 7; guard col < 54 else { return nil }
        return (col: col, row: dayCount % 7)
    }

    public static func dayKey(col: Int, row: Int, startMonday: Date) -> String? {
        AppDate.formatDayKey(civilDays: AppDate.localCivilDay(startMonday) &+ col &* 7 &+ row)
    }

    public struct YearTimeSummary: Equatable, Sendable {
        public let totalSeconds: Int, activeDays: Int, longestStreakDays: Int
        public init(totalSeconds: Int, activeDays: Int, longestStreakDays: Int) {
            self.totalSeconds = totalSeconds; self.activeDays = activeDays; self.longestStreakDays = longestStreakDays
        }
    }

    private static let monthDOYNormal = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334]
    private static let monthDOYLeap   = [0, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335]

    public static func yearSummary(days: [String: Int], year: Int) -> YearTimeSummary {
        guard year >= 1 else { return YearTimeSummary(totalSeconds: 0, activeDays: 0, longestStreakDays: 0) }
        let isLeap = (year & 3 == 0 && year % 100 != 0) || year % 400 == 0
        let totalDays = isLeap ? 366 : 365, mOff = isLeap ? monthDOYLeap : monthDOYNormal
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: totalDays) { buf in
            buf.initialize(repeating: 0)
            for (key, secs) in days where secs > 0 {
                guard let c = AppDate.parseDayKeyComponents(key, minYear: year, maxYear: year) else { continue }
                buf[mOff[c.month &- 1] &+ c.day &- 1] = secs
            }
            var total = 0, active = 0, cur = 0, longest = 0
            for i in 0..<totalDays {
                let s = buf[i]
                if s > 0 { total += s; active &+= 1; cur &+= 1; if cur > longest { longest = cur } } else { cur = 0 }
            }
            return YearTimeSummary(totalSeconds: total, activeDays: active, longestStreakDays: longest)
        }
    }

    public static func monthLabelColumns(year: Int) -> [(month: Int, col: Int)] {
        guard year >= 1 else { return [] }
        let start = yearGridStartMondayDay(year: year)
        var out: [(month: Int, col: Int)] = []; out.reserveCapacity(12)
        for m in 1...12 {
            let dc = AppDate.daysFromCivil(year: year, month: m, day: 1) &- start, col = dc / 7
            if dc >= 0 && col < 54 { out.append((month: m, col: col)) }
        }
        return out
    }
}
