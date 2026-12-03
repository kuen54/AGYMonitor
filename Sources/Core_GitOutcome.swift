import Foundation

// Pure Foundation Git shortstat parser, period window resolver, path helpers, and compact outcome formatters.
public enum GitOutcomeLogic {
    private static let minEpochSec = -62_135_596_800.0 // 0001-01-01T00:00:00Z
    private static let maxEpochSec = 253_402_300_800.0 // 10000-01-01T00:00:00Z
    private static let digits2: [UInt8] = (0..<100).flatMap { (n: Int) -> [UInt8] in [UInt8(48 + n / 10), UInt8(48 + n % 10)] }

    private enum CommitStatState {
        case none
        case awaitingStat
        case skipDuplicate
    }

    // MARK: - Shortstat Log Parser

    /// Parses output from:
    /// `/usr/bin/git log --branches --no-merges --since=... --until=... --shortstat --format=COMMIT:%H`
    /// Also accepts bare 40-char SHA-1 or 64-char SHA-256 hex commit lines.
    /// Deduplicates strictly by lowercased Commit SHA and skips duplicate commits' shortstat lines.
    public static func parseGitLogShortstat(_ output: String) -> (commitCount: Int, insertions: Int, deletions: Int) {
        guard !output.isEmpty else { return (0, 0, 0) }
        return AppDate.withReadOnlyUTF8(output) { buf in
            var seenSHAs = Set<String>()
            var commitCount = 0
            var insertions = 0
            var deletions = 0
            var state = CommitStatState.none

            let count = buf.count
            var lineStart = 0
            while lineStart <= count {
                var lineEnd = lineStart
                while lineEnd < count && buf[lineEnd] != 0x0A && buf[lineEnd] != 0x0D {
                    lineEnd &+= 1
                }
                let hasLine = lineStart < count || lineEnd > lineStart
                if hasLine {
                    var s = lineStart
                    var e = lineEnd
                    while s < e && isASCIIWhitespace(buf[s]) { s &+= 1 }
                    while e > s && isASCIIWhitespace(buf[e &- 1]) { e &-= 1 }

                    if s < e {
                        if buf[s] >= 128 || buf[e &- 1] >= 128 {
                            let rawLine = String(decoding: buf[s..<e], as: UTF8.self)
                            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty {
                                AppDate.withReadOnlyUTF8(trimmed) { tbuf in
                                    processTrimmedLine(
                                        tbuf, start: 0, end: tbuf.count,
                                        seenSHAs: &seenSHAs,
                                        commitCount: &commitCount,
                                        insertions: &insertions,
                                        deletions: &deletions,
                                        state: &state
                                    )
                                }
                            }
                        } else {
                            processTrimmedLine(
                                buf, start: s, end: e,
                                seenSHAs: &seenSHAs,
                                commitCount: &commitCount,
                                insertions: &insertions,
                                deletions: &deletions,
                                state: &state
                            )
                        }
                    }
                }
                if lineEnd >= count { break }
                if buf[lineEnd] == 0x0D && lineEnd &+ 1 < count && buf[lineEnd &+ 1] == 0x0A {
                    lineStart = lineEnd &+ 2
                } else {
                    lineStart = lineEnd &+ 1
                }
            }
            return (commitCount, insertions, deletions)
        }
    }

    private static func processTrimmedLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        start s: Int,
        end e: Int,
        seenSHAs: inout Set<String>,
        commitCount: inout Int,
        insertions: inout Int,
        deletions: inout Int,
        state: inout CommitStatState
    ) {
        if hasPrefixCOMMITColon(buf, start: s, end: e) {
            let shaStart = s &+ 7
            if let sha = parseLowercasedCommitSHA(buf, start: shaStart, end: e) {
                if seenSHAs.insert(sha).inserted {
                    commitCount = saturatingAdd(commitCount, 1)
                    state = .awaitingStat
                } else {
                    state = .skipDuplicate
                }
            } else {
                state = .none
            }
            return
        }

        if let bareSHA = parseLowercasedCommitSHA(buf, start: s, end: e) {
            if seenSHAs.insert(bareSHA).inserted {
                commitCount = saturatingAdd(commitCount, 1)
                state = .awaitingStat
            } else {
                state = .skipDuplicate
            }
            return
        }

        if let stat = parseShortstatLine(buf, start: s, end: e) {
            switch state {
            case .awaitingStat:
                insertions = saturatingAdd(insertions, stat.insertions)
                deletions = saturatingAdd(deletions, stat.deletions)
                state = .none
            case .skipDuplicate, .none:
                state = .none
            }
            return
        }

        // Unrecognized non-blank line: reset pending stat state so orphan lines cannot leak onto an empty commit.
        state = .none
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || (b >= 0x09 && b <= 0x0D)
    }

    @inline(__always)
    private static func hasPrefixCOMMITColon(_ buf: UnsafeBufferPointer<UInt8>, start s: Int, end e: Int) -> Bool {
        e &- s >= 7
            && buf[s] == 0x43       // C
            && buf[s &+ 1] == 0x4F  // O
            && buf[s &+ 2] == 0x4D  // M
            && buf[s &+ 3] == 0x4D  // M
            && buf[s &+ 4] == 0x49  // I
            && buf[s &+ 5] == 0x54  // T
            && buf[s &+ 6] == 0x3A  // :
    }

    private static func parseLowercasedCommitSHA(_ buf: UnsafeBufferPointer<UInt8>, start s: Int, end e: Int) -> String? {
        let len = e &- s
        guard len == 40 || len == 64 else { return nil }
        for i in s..<e {
            let b = buf[i]
            let isDigit = b >= 0x30 && b <= 0x39
            let isLowerHex = b >= 0x61 && b <= 0x66
            let isUpperHex = b >= 0x41 && b <= 0x46
            if !(isDigit || isLowerHex || isUpperHex) { return nil }
        }
        return String(unsafeUninitializedCapacity: len) { out in
            for i in 0..<len {
                let b = buf[s &+ i]
                out[i] = (b >= 0x41 && b <= 0x46) ? (b | 0x20) : b
            }
            return len
        }
    }

    private static func parseShortstatLine(
        _ buf: UnsafeBufferPointer<UInt8>,
        start s: Int,
        end e: Int
    ) -> (insertions: Int, deletions: Int)? {
        var idx = s
        guard let firstSeg = nextCommaSegment(buf, idx: &idx, end: e),
              isFilesChangedClause(buf, start: firstSeg.start, end: firstSeg.end) else {
            return nil
        }

        var lineInsertions = 0
        var lineDeletions = 0
        var sawInsertions = false
        var sawDeletions = false

        while let seg = nextCommaSegment(buf, idx: &idx, end: e) {
            if let ins = parseDeltaClause(buf, start: seg.start, end: seg.end, singular: "insertion(+)", plural: "insertions(+)") {
                guard !sawInsertions else { return nil }
                sawInsertions = true
                lineInsertions = ins
            } else if let del = parseDeltaClause(buf, start: seg.start, end: seg.end, singular: "deletion(-)", plural: "deletions(-)") {
                guard !sawDeletions else { return nil }
                sawDeletions = true
                lineDeletions = del
            } else {
                return nil
            }
        }
        return (lineInsertions, lineDeletions)
    }

    private static func nextCommaSegment(
        _ buf: UnsafeBufferPointer<UInt8>,
        idx: inout Int,
        end: Int
    ) -> (start: Int, end: Int)? {
        guard idx < end else { return nil }
        let segStart = idx
        var comma = idx
        while comma < end && buf[comma] != 0x2C { comma &+= 1 }
        var s = segStart
        var e = comma
        while s < e && isASCIIWhitespace(buf[s]) { s &+= 1 }
        while e > s && isASCIIWhitespace(buf[e &- 1]) { e &-= 1 }
        idx = comma < end ? (comma &+ 1) : end
        // Reject trailing comma with empty segment (e.g. "1 file changed,")
        if comma < end && idx == end {
            return (0, 0)
        }
        return (s, e)
    }

    private static func isFilesChangedClause(_ buf: UnsafeBufferPointer<UInt8>, start s: Int, end e: Int) -> Bool {
        var i = s
        guard parseSaturatingUIntToken(buf, idx: &i, end: e) != nil,
              skipRequiredASCIIWhitespace(buf, idx: &i, end: e),
              let noun = nextToken(buf, idx: &i, end: e),
              (equalsASCII(buf, noun.start, noun.end, "file") || equalsASCII(buf, noun.start, noun.end, "files")),
              skipRequiredASCIIWhitespace(buf, idx: &i, end: e),
              let verb = nextToken(buf, idx: &i, end: e),
              equalsASCII(buf, verb.start, verb.end, "changed"),
              i == e else {
            return false
        }
        return true
    }

    private static func parseDeltaClause(
        _ buf: UnsafeBufferPointer<UInt8>,
        start s: Int,
        end e: Int,
        singular: StaticString,
        plural: StaticString
    ) -> Int? {
        var i = s
        guard let value = parseSaturatingUIntToken(buf, idx: &i, end: e),
              skipRequiredASCIIWhitespace(buf, idx: &i, end: e),
              let label = nextToken(buf, idx: &i, end: e),
              i == e,
              (equalsASCII(buf, label.start, label.end, singular) || equalsASCII(buf, label.start, label.end, plural)) else {
            return nil
        }
        return value
    }

    private static func parseSaturatingUIntToken(_ buf: UnsafeBufferPointer<UInt8>, idx: inout Int, end: Int) -> Int? {
        let start = idx
        var acc = 0
        while idx < end {
            let b = buf[idx]
            guard b >= 0x30 && b <= 0x39 else { break }
            let digit = Int(b &- 0x30)
            if acc < Int.max {
                let (mul, ov1) = acc.multipliedReportingOverflow(by: 10)
                if ov1 {
                    acc = Int.max
                } else {
                    let (sum, ov2) = mul.addingReportingOverflow(digit)
                    acc = ov2 ? Int.max : sum
                }
            }
            idx &+= 1
        }
        return idx > start ? acc : nil
    }

    @inline(__always)
    private static func skipRequiredASCIIWhitespace(_ buf: UnsafeBufferPointer<UInt8>, idx: inout Int, end: Int) -> Bool {
        let start = idx
        while idx < end && isASCIIWhitespace(buf[idx]) { idx &+= 1 }
        return idx > start
    }

    @inline(__always)
    private static func nextToken(_ buf: UnsafeBufferPointer<UInt8>, idx: inout Int, end: Int) -> (start: Int, end: Int)? {
        let start = idx
        while idx < end && !isASCIIWhitespace(buf[idx]) { idx &+= 1 }
        return idx > start ? (start, idx) : nil
    }

    @inline(__always)
    private static func equalsASCII(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ expected: StaticString) -> Bool {
        let len = expected.utf8CodeUnitCount
        guard e &- s == len else { return false }
        return expected.withUTF8Buffer { exp in
            for i in 0..<len {
                if buf[s &+ i] != exp[i] { return false }
            }
            return true
        }
    }

    @inline(__always)
    private static func saturatingAdd(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? Int.max : sum
    }

    // MARK: - Period Query Window (Pinned Gregorian Calendar)

    public static func queryWindow(
        scope: UsagePeriodScope,
        isCurrentMonth: Bool,
        viewingYear: Int,
        viewingMonth: Int,
        weekStart: String? = nil,
        now: Date = Date()
    ) -> GitOutcomeQueryWindow {
        let cal = AppDate.gregorian
        if !isCurrentMonth || scope == .month {
            let year = min(max(viewingYear, 1970), 9998)
            let month = min(max(viewingMonth, 1), 12)
            let (nextYear, nextMonth) = month == 12 ? (year + 1, 1) : (year, month + 1)
            let start = localMidnight(year: year, month: month, day: 1, calendar: cal)
            let end = localMidnight(year: nextYear, month: nextMonth, day: 1, calendar: cal)
            return GitOutcomeQueryWindow(
                rangeKey: "month:\(AppDate.formatMonthKey(year: year, month: month))",
                startDate: start,
                endDate: end
            )
        }

        let safeNow = now.timeIntervalSince1970.isFinite ? now : Date(timeIntervalSince1970: 0)

        switch scope {
        case .today:
            let start = cal.startOfDay(for: safeNow)
            let end = cal.date(byAdding: .day, value: 1, to: start).map(cal.startOfDay(for:))
                ?? start.addingTimeInterval(86_400)
            return GitOutcomeQueryWindow(
                rangeKey: "today:\(AppDate.dayKey(start))",
                startDate: start,
                endDate: end
            )

        case .week:
            let start: Date
            let startKey: String
            if let rawWeekStart = weekStart,
               let comps = AppDate.parseDayKeyComponents(rawWeekStart) {
                start = localMidnight(year: comps.year, month: comps.month, day: comps.day, calendar: cal)
                startKey = AppDate.formatDayKey(year: comps.year, month: comps.month, day: comps.day)
            } else {
                let monday = AppDate.mondayOfWeek(containing: safeNow) ?? {
                    let wd = cal.component(.weekday, from: safeNow)
                    let daysBack = (wd + 5) % 7
                    return cal.date(byAdding: .day, value: -daysBack, to: safeNow).map(cal.startOfDay(for:))
                        ?? cal.startOfDay(for: safeNow)
                }()
                start = cal.startOfDay(for: monday)
                startKey = AppDate.dayKey(start)
            }
            let end = cal.date(byAdding: .day, value: 7, to: start).map(cal.startOfDay(for:))
                ?? start.addingTimeInterval(7 * 86_400)
            return GitOutcomeQueryWindow(
                rangeKey: "week:\(startKey)",
                startDate: start,
                endDate: end
            )

        case .month:
            // Handled above; kept exhaustive for compiler safety.
            let year = min(max(viewingYear, 1970), 9998)
            let month = min(max(viewingMonth, 1), 12)
            let (nextYear, nextMonth) = month == 12 ? (year + 1, 1) : (year, month + 1)
            let start = localMidnight(year: year, month: month, day: 1, calendar: cal)
            let end = localMidnight(year: nextYear, month: nextMonth, day: 1, calendar: cal)
            return GitOutcomeQueryWindow(
                rangeKey: "month:\(AppDate.formatMonthKey(year: year, month: month))",
                startDate: start,
                endDate: end
            )
        }
    }

    private static func localMidnight(year: Int, month: Int, day: Int, calendar: Calendar) -> Date {
        if let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) {
            return calendar.startOfDay(for: date)
        }
        let z = AppDate.daysFromCivil(year: year, month: month, day: day)
        return AppDate.localMidnightDate(civilDays: z) ?? Date(timeIntervalSince1970: Double(z) * 86_400.0)
    }

    // MARK: - Deterministic UTC ISO-8601 Timestamp

    /// Formats a `Date` as deterministic UTC `yyyy-MM-dd'T'HH:mm:ssZ` using pure proleptic Gregorian arithmetic.
    public static func iso8601Timestamp(_ date: Date) -> String {
        let ep = date.timeIntervalSince1970
        guard ep.isFinite else { return "1970-01-01T00:00:00Z" }
        if ep < minEpochSec { return "0001-01-01T00:00:00Z" }
        if ep >= maxEpochSec { return "9999-12-31T23:59:59Z" }

        let sec = Int64(floor(ep))
        var days = sec / 86_400
        var rem = sec % 86_400
        if rem < 0 {
            rem &+= 86_400
            days &-= 1
        }
        let civil = AppDate.civilFromDays(Int(days))
        let r = Int(rem)
        let hour = r / 3600
        let minute = (r % 3600) / 60
        let second = r % 60
        let yHi = civil.year / 100
        let yLo = civil.year &- yHi &* 100

        return String(unsafeUninitializedCapacity: 20) { b in
            write2(b, 0, yHi)
            write2(b, 2, yLo)
            b[4] = 0x2D // -
            write2(b, 5, civil.month)
            b[7] = 0x2D // -
            write2(b, 8, civil.day)
            b[10] = 0x54 // T
            write2(b, 11, hour)
            b[13] = 0x3A // :
            write2(b, 14, minute)
            b[16] = 0x3A // :
            write2(b, 17, second)
            b[19] = 0x5A // Z
            return 20
        }
    }

    @inline(__always)
    private static func write2(_ buf: UnsafeMutableBufferPointer<UInt8>, _ idx: Int, _ val: Int) {
        let o = val &* 2
        buf[idx] = digits2[o]
        buf[idx &+ 1] = digits2[o &+ 1]
    }

    // MARK: - Workspace Display Name & Git Directory Resolution

    /// Matches `Resources/analyze_usage.py`'s `_workspace_display_name`.
    public static func resolveWorkspaceDisplayName(_ rawPath: String, homeDir: String) -> String {
        var p = CoreKit.trim(rawPath)
        if p.count > 1 {
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        }
        if p.isEmpty { return "unknown" }

        var hs = CoreKit.trim(homeDir)
        while hs.hasSuffix("/") { hs.removeLast() }

        if (!hs.isEmpty && p == hs) || p == "~" { return "~" }
        if !hs.isEmpty && p.hasPrefix(hs + "/") {
            p = "~" + p.dropFirst(hs.count)
        }
        if let slash = p.lastIndex(of: "/") {
            let base = CoreKit.trim(String(p[p.index(after: slash)...]))
            if !base.isEmpty { return base }
        }
        return p
    }

    /// Resolves standard `.git` directory (`dotGitFileContents == nil`) or a git worktree/submodule
    /// `.git` file containing `gitdir: <abs-or-relative-path>` without touching `FileManager`.
    public static func resolveGitDirPath(dotGitPath: String, dotGitFileContents: String?) -> String? {
        guard let trimmedDotGit = CoreKit.nonEmpty(dotGitPath), !trimmedDotGit.contains("\0") else {
            return nil
        }
        let normalizedDotGit = normalizePOSIXPath(trimmedDotGit)
        guard let contents = dotGitFileContents else {
            return normalizedDotGit
        }
        guard !contents.contains("\0") else { return nil }
        let firstLine = extractFirstLine(contents)
        let trimmedLine = CoreKit.trim(firstLine)
        guard trimmedLine.hasPrefix("gitdir:") else { return nil }
        let rawTarget = String(trimmedLine.dropFirst("gitdir:".count))
        let repoRoot = parentPOSIXPath(of: normalizedDotGit)
        return resolveGitRelativePath(rawTarget, baseDir: repoRoot)
    }

    /// Resolves an absolute or relative POSIX target path (such as a `.git` file `gitdir:` or `commondir` entry)
    /// against `baseDir` using pure lexical normalization (zero `FileManager` access).
    internal static func resolveGitRelativePath(_ rawTarget: String, baseDir: String) -> String? {
        guard let target = CoreKit.nonEmpty(rawTarget), !target.contains("\0"),
              let cleanBase = CoreKit.nonEmpty(baseDir), !cleanBase.contains("\0") else {
            return nil
        }
        if target.hasPrefix("/") {
            return normalizePOSIXPath(target)
        }
        let normBase = normalizePOSIXPath(cleanBase)
        let joined: String
        if normBase == "/" {
            joined = "/" + target
        } else if normBase == "." {
            joined = target
        } else {
            joined = normBase + "/" + target
        }
        return normalizePOSIXPath(joined)
    }

    private static func extractFirstLine(_ text: String) -> String {
        AppDate.withReadOnlyUTF8(text) { buf in
            var end = 0
            while end < buf.count && buf[end] != 0x0A && buf[end] != 0x0D {
                end &+= 1
            }
            return String(decoding: buf[0..<end], as: UTF8.self)
        }
    }

    private static func parentPOSIXPath(of normalizedPath: String) -> String {
        if normalizedPath == "/" { return "/" }
        guard let slash = normalizedPath.lastIndex(of: "/") else { return "." }
        if slash == normalizedPath.startIndex { return "/" }
        return String(normalizedPath[..<slash])
    }

    private static func normalizePOSIXPath(_ raw: String) -> String {
        let isAbsolute = raw.hasPrefix("/")
        var stack: [Substring] = []
        for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                if let last = stack.last, last != ".." {
                    stack.removeLast()
                } else if !isAbsolute {
                    stack.append("..")
                }
            } else {
                stack.append(part)
            }
        }
        if isAbsolute {
            return stack.isEmpty ? "/" : "/" + stack.joined(separator: "/")
        }
        return stack.isEmpty ? "." : stack.joined(separator: "/")
    }

    // MARK: - Compact Formatters & Cost Ratio

    public static func formatCompactCount(_ value: Int) -> String {
        let v = max(0, value)
        if v >= 1_000_000 { return String(format: "%.1fM", Double(v) / 1_000_000.0) }
        if v >= 10_000 { return "\(Int((Double(v) / 1_000.0).rounded()))k" }
        if v >= 1_000 { return String(format: "%.1fk", Double(v) / 1_000.0) }
        return "\(v)"
    }

    public static func formatCompactLineDelta(insertions: Int, deletions: Int) -> String {
        "+\(formatCompactCount(insertions))/-\(formatCompactCount(deletions))"
    }

    public static func averageCostPerCommit(cost: Double, commitCount: Int) -> Double? {
        guard commitCount > 0, cost.isFinite, cost >= 0 else { return nil }
        return cost == 0 ? 0.0 : cost / Double(commitCount)
    }
}
