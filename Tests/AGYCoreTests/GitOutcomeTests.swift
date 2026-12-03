import Foundation
import Testing
@testable import AGYCore

@Suite("Core_GitOutcome")
struct GitOutcomeTests {

    private static func sha1(_ hexChar: Character) -> String {
        String(repeating: hexChar, count: 40)
    }

    private static func sha256(_ hexChar: Character) -> String {
        String(repeating: hexChar, count: 64)
    }

    // MARK: - parseGitLogShortstat

    @Test("parseGitLogShortstat returns zeros for empty and whitespace-only output")
    func parseEmptyAndWhitespace() {
        #expect(GitOutcomeLogic.parseGitLogShortstat("") == (0, 0, 0))
        #expect(GitOutcomeLogic.parseGitLogShortstat("   \n\t\r\n  \r  ") == (0, 0, 0))
    }

    @Test("parseGitLogShortstat parses standard COMMIT: SHA-1 and bare SHA-1 lines")
    func parseStandardAndBareSHA1() {
        let s1 = Self.sha1("a")
        let s2 = Self.sha1("b")
        let s3 = "6f2e6fd24a6daf445407e21802e2c6f2ea07be74"
        let output = """
        COMMIT:\(s1)

         10 files changed, 640 insertions(+), 5 deletions(-)
        \(s2)

         3 files changed, 45 insertions(+), 12 deletions(-)
        COMMIT:\(s3)
         1 file changed, 1 insertion(+), 1 deletion(-)
        """
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (3, 686, 18))
    }

    @Test("parseGitLogShortstat parses COMMIT: SHA-256 and bare SHA-256 lines")
    func parseSHA256() {
        let h1 = Self.sha256("1")
        let h2 = Self.sha256("f")
        let output = """
        COMMIT:\(h1)

         2 files changed, 100 insertions(+), 25 deletions(-)
        \(h2)

         1 file changed, 7 deletions(-)
        """
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (2, 100, 32))
    }

    @Test("parseGitLogShortstat deduplicates lowercased SHAs across COMMIT: and bare lines and skips duplicate shortstats")
    func deduplicatesSHAsAndSkipsShortstat() {
        let lower = "abcdef0123456789abcdef0123456789abcdef01"
        let upper = lower.uppercased()
        let mixed = "AbCdEf0123456789aBcDeF0123456789AbCdEf01"
        let unique2 = Self.sha1("2")
        let sha256Lower = Self.sha256("e")
        let sha256Upper = Self.sha256("E")

        let output = """
        COMMIT:\(lower)

         2 files changed, 10 insertions(+), 3 deletions(-)
        COMMIT:\(upper)

         9 files changed, 999 insertions(+), 888 deletions(-)
        \(mixed)
         4 files changed, 500 insertions(+)
        COMMIT:\(lower)
        COMMIT:\(unique2)

         1 file changed, 20 insertions(+), 5 deletions(-)
        COMMIT:\(sha256Upper)

         3 files changed, 8 insertions(+)
        \(sha256Lower)

         7 files changed, 777 insertions(+), 666 deletions(-)
        """
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (3, 38, 8))
    }

    @Test("parseGitLogShortstat handles empty commits in leading, consecutive, middle, and trailing positions")
    func parseEmptyCommits() {
        let c1 = Self.sha1("1")
        let c2 = Self.sha1("2")
        let c3 = Self.sha1("3")
        let c4 = Self.sha1("4")
        let c5 = Self.sha1("5")
        let output = """
        COMMIT:\(c1)
        COMMIT:\(c2)

        COMMIT:\(c3)

         3 files changed, 45 insertions(+)
        COMMIT:\(c4)
        COMMIT:\(c5)
        """
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (5, 45, 0))
    }

    @Test("parseGitLogShortstat handles insertions-only, deletions-only, binary/zero-delta, and singular/plural")
    func parseVariantsAndSingularPlural() {
        let output = """
        COMMIT:\(Self.sha1("1"))
         3 files changed, 45 insertions(+)
        COMMIT:\(Self.sha1("2"))
         1 file changed, 12 deletions(-)
        COMMIT:\(Self.sha1("3"))
         1 file changed, 1 insertion(+), 1 deletion(-)
        COMMIT:\(Self.sha1("4"))
         1 file changed, 1 insertion(+)
        COMMIT:\(Self.sha1("5"))
         1 file changed, 1 deletion(-)
        COMMIT:\(Self.sha1("6"))
         2 files changed, 0 insertions(+), 0 deletions(-)
        COMMIT:\(Self.sha1("7"))
         1 file changed
        """
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (7, 47, 14))
    }

    @Test("parseGitLogShortstat handles CRLF, bare CR, and leading/trailing whitespace")
    func parseCRLFAndWhitespace() {
        let c1 = Self.sha1("a")
        let c2 = Self.sha1("b")
        let c3 = Self.sha1("c")
        let output = "  COMMIT:\(c1)  \r\n\r\n\t 2 files changed, 15 insertions(+), 4 deletions(-)\t\r\n"
            + "COMMIT:\(c2)\r 1 file changed, 6 insertions(+)\r"
            + "\u{00A0}COMMIT:\(c3)\u{00A0}\r\n 1 file changed, 2 deletions(-)\r\n"
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (3, 21, 6))
    }

    @Test("parseGitLogShortstat clamps individual and cumulative overflows to Int.max")
    func parseOverflowClamping() {
        let huge = "999999999999999999999999999999999999"
        let nearMax = "\(Int.max - 5)"
        let output1 = """
        COMMIT:\(Self.sha1("1"))
         \(huge) files changed, \(huge) insertions(+), \(huge) deletions(-)
        """
        #expect(GitOutcomeLogic.parseGitLogShortstat(output1) == (1, Int.max, Int.max))

        let output2 = """
        COMMIT:\(Self.sha1("2"))
         1 file changed, \(nearMax) insertions(+), \(nearMax) deletions(-)
        COMMIT:\(Self.sha1("3"))
         1 file changed, 100 insertions(+), 100 deletions(-)
        """
        #expect(GitOutcomeLogic.parseGitLogShortstat(output2) == (2, Int.max, Int.max))
    }

    @Test("parseGitLogShortstat ignores malformed and garbage lines without leaking stats")
    func parseMalformedAndGarbage() {
        let valid1 = Self.sha1("1")
        let valid2 = Self.sha1("2")
        let valid3 = Self.sha1("3")
        let short39 = String(repeating: "a", count: 39)
        let long41 = String(repeating: "a", count: 41)
        let short63 = String(repeating: "b", count: 63)
        let long65 = String(repeating: "b", count: 65)
        let nonHex40 = String(repeating: "g", count: 40)

        let output = """
         5 files changed, 123 insertions(+), 45 deletions(-)
        COMMIT:
        COMMIT:abcdef1
        COMMIT:\(short39)
        COMMIT:\(long41)
        COMMIT:\(short63)
        COMMIT:\(long65)
        COMMIT:\(nonHex40)
        \(short39)
        \(long41)
        \(nonHex40)
        random garbage line 🚀 \0 binary
        COMMIT:\(valid1)
        COMMIT:not-a-valid-sha
         9 files changed, 999 insertions(+), 999 deletions(-)
        COMMIT:\(valid2)
         2 files changed, 10 insertions(+), 4 deletions(-)
         8 files changed, 888 insertions(+), 777 deletions(-)
        COMMIT:\(valid3)
         1 file changed, -5 insertions(+)
        COMMIT:\(Self.sha1("4"))
         1 file changed, 5 insertions(+), 5 insertions(+)
        COMMIT:\(Self.sha1("5"))
         1 file changed, 5 insertions(+),
        COMMIT:\(Self.sha1("6"))
         1 file changed, 5 insertions(+), bogus
        """
        // valid1 (empty, followed by invalid COMMIT: so 999/999 must NOT leak onto it)
        // valid2 (10 ins, 4 del; second shortstat line 888/777 ignored)
        // valid3, sha1("4"), sha1("5"), sha1("6") (counted as commits; malformed shortstats ignored)
        let res = GitOutcomeLogic.parseGitLogShortstat(output)
        #expect(res == (6, 10, 4))
    }

    // MARK: - queryWindow

    @Test("queryWindow computes today window on pinned Gregorian calendar including year-end rollover")
    func queryWindowToday() throws {
        let cal = AppDate.gregorian
        let midday = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 14, minute: 35, second: 12)))
        let win = GitOutcomeLogic.queryWindow(scope: .today, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 12, now: midday)
        #expect(win.rangeKey == "today:2026-12-03")
        #expect(win.startDate == cal.startOfDay(for: midday))
        #expect(AppDate.dayKey(win.endDate) == "2026-12-04")
        #expect(win.endDate > win.startDate)

        // Dec 31 -> Jan 1 rollover
        let nye = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23, minute: 59, second: 59)))
        let nyeWin = GitOutcomeLogic.queryWindow(scope: .today, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 12, now: nye)
        #expect(nyeWin.rangeKey == "today:2026-12-31")
        #expect(AppDate.dayKey(nyeWin.startDate) == "2026-12-31")
        #expect(AppDate.dayKey(nyeWin.endDate) == "2027-01-01")
    }

    @Test("queryWindow computes week window with explicit weekStart")
    func queryWindowWeekExplicit() throws {
        let cal = AppDate.gregorian
        let now = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12)))
        let win = GitOutcomeLogic.queryWindow(
            scope: .week, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 12,
            weekStart: "2026-11-30", now: now
        )
        #expect(win.rangeKey == "week:2026-11-30")
        #expect(AppDate.dayKey(win.startDate) == "2026-11-30")
        #expect(AppDate.dayKey(win.endDate) == "2026-12-07")

        // Cross-year explicit weekStart
        let crossYear = GitOutcomeLogic.queryWindow(
            scope: .week, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 12,
            weekStart: "2026-12-28", now: now
        )
        #expect(crossYear.rangeKey == "week:2026-12-28")
        #expect(AppDate.dayKey(crossYear.startDate) == "2026-12-28")
        #expect(AppDate.dayKey(crossYear.endDate) == "2027-01-04")

        // Leap Feb weekStart
        let leapWeek = GitOutcomeLogic.queryWindow(
            scope: .week, isCurrentMonth: true, viewingYear: 2024, viewingMonth: 2,
            weekStart: "2024-02-26", now: now
        )
        #expect(leapWeek.rangeKey == "week:2024-02-26")
        #expect(AppDate.dayKey(leapWeek.endDate) == "2024-03-04")
    }

    @Test("queryWindow computes default Monday week window including Sunday edge cases and invalid weekStart fallback")
    func queryWindowWeekDefaultMonday() throws {
        let cal = AppDate.gregorian
        // Sunday 2026-11-22 -> Monday 2026-11-16
        let sunday = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 21)))
        let sunWin = GitOutcomeLogic.queryWindow(scope: .week, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 11, now: sunday)
        #expect(sunWin.rangeKey == "week:2026-11-16")
        #expect(AppDate.dayKey(sunWin.startDate) == "2026-11-16")
        #expect(AppDate.dayKey(sunWin.endDate) == "2026-11-23")

        // Monday 2026-11-16 -> stays 2026-11-16
        let monday = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 0, minute: 5)))
        let monWin = GitOutcomeLogic.queryWindow(scope: .week, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 11, now: monday)
        #expect(monWin.rangeKey == "week:2026-11-16")
        #expect(AppDate.dayKey(monWin.endDate) == "2026-11-23")

        // Cross-year Sunday 2026-01-04 -> Monday 2025-12-29
        let nySun = try #require(cal.date(from: DateComponents(year: 2026, month: 1, day: 4, hour: 10)))
        let nyWin = GitOutcomeLogic.queryWindow(scope: .week, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 1, now: nySun)
        #expect(nyWin.rangeKey == "week:2025-12-29")
        #expect(AppDate.dayKey(nyWin.startDate) == "2025-12-29")
        #expect(AppDate.dayKey(nyWin.endDate) == "2026-01-05")

        // Invalid weekStart strings fall back to Monday containing now
        for bad in ["", "invalid", "2026-02-29", "0001-01-01", " 2026-11-16 ", "2026-13-01"] {
            let fb = GitOutcomeLogic.queryWindow(
                scope: .week, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 11,
                weekStart: bad, now: sunday
            )
            #expect(fb.rangeKey == "week:2026-11-16")
            #expect(AppDate.dayKey(fb.endDate) == "2026-11-23")
        }
    }

    @Test("queryWindow computes current month, historical override, Dec->Jan rollover, leap Feb, and clamping")
    func queryWindowMonthAndEdgeCases() throws {
        let cal = AppDate.gregorian
        let now = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12)))

        // Current month scope == .month (December rollover -> 2027-01-01)
        let dec = GitOutcomeLogic.queryWindow(scope: .month, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 12, now: now)
        #expect(dec.rangeKey == "month:2026-12")
        #expect(AppDate.dayKey(dec.startDate) == "2026-12-01")
        #expect(AppDate.dayKey(dec.endDate) == "2027-01-01")

        // Historical month forces month window even if scope is .today or .week
        for scope in [UsagePeriodScope.today, .week, .month] {
            let hist = GitOutcomeLogic.queryWindow(
                scope: scope, isCurrentMonth: false, viewingYear: 2025, viewingMonth: 12,
                weekStart: "2026-11-30", now: now
            )
            #expect(hist.rangeKey == "month:2025-12")
            #expect(AppDate.dayKey(hist.startDate) == "2025-12-01")
            #expect(AppDate.dayKey(hist.endDate) == "2026-01-01")
        }

        // Leap February 2024 vs non-leap February 2026
        let febLeap = GitOutcomeLogic.queryWindow(scope: .month, isCurrentMonth: false, viewingYear: 2024, viewingMonth: 2, now: now)
        #expect(febLeap.rangeKey == "month:2024-02")
        #expect(AppDate.dayKey(febLeap.startDate) == "2024-02-01")
        #expect(AppDate.dayKey(febLeap.endDate) == "2024-03-01")
        #expect(cal.dateComponents([.day], from: febLeap.startDate, to: febLeap.endDate).day == 29)

        let febNormal = GitOutcomeLogic.queryWindow(scope: .month, isCurrentMonth: false, viewingYear: 2026, viewingMonth: 2, now: now)
        #expect(febNormal.rangeKey == "month:2026-02")
        #expect(cal.dateComponents([.day], from: febNormal.startDate, to: febNormal.endDate).day == 28)

        // Clamping extreme years & months
        let low = GitOutcomeLogic.queryWindow(scope: .month, isCurrentMonth: false, viewingYear: 1800, viewingMonth: 0, now: now)
        #expect(low.rangeKey == "month:1970-01")
        #expect(AppDate.dayKey(low.startDate) == "1970-01-01")
        #expect(AppDate.dayKey(low.endDate) == "1970-02-01")

        let high = GitOutcomeLogic.queryWindow(scope: .month, isCurrentMonth: false, viewingYear: 12_345, viewingMonth: 99, now: now)
        #expect(high.rangeKey == "month:9998-12")
        #expect(AppDate.dayKey(high.startDate) == "9998-12-01")
        #expect(AppDate.dayKey(high.endDate) == "9999-01-01")

        // Non-finite `now` does not crash
        let nanWin = GitOutcomeLogic.queryWindow(
            scope: .today, isCurrentMonth: true, viewingYear: 2026, viewingMonth: 12,
            now: Date(timeIntervalSince1970: .nan)
        )
        #expect(nanWin.rangeKey.hasPrefix("today:"))
        #expect(nanWin.endDate > nanWin.startDate)
    }

    // MARK: - iso8601Timestamp

    @Test("iso8601Timestamp formats deterministic UTC timestamps and handles boundaries")
    func iso8601Formatting() throws {
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: 1.999)) == "1970-01-01T00:00:01Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: -0.001)) == "1969-12-31T23:59:59Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: -1.0)) == "1969-12-31T23:59:59Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: -86_400.0)) == "1969-12-31T00:00:00Z")

        let samples = [
            "1900-01-01T00:00:00Z",
            "2000-02-29T12:34:56Z",
            "2024-02-29T23:59:59Z",
            "2026-12-03T05:26:43Z",
            "2026-12-31T23:59:59Z",
            "2038-01-19T03:14:07Z",
            "2100-03-01T00:00:00Z",
        ]
        for s in samples {
            let parsed = try #require(AppDate.parseISO8601(s))
            #expect(GitOutcomeLogic.iso8601Timestamp(parsed) == s)
        }

        // Non-finite and extreme clamping
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: .nan)) == "1970-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: .infinity)) == "1970-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: -.infinity)) == "1970-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date.distantPast) == "0001-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date.distantFuture) == "4001-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: -62_135_596_800.0)) == "0001-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: -70_000_000_000.0)) == "0001-01-01T00:00:00Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: 253_402_300_799.0)) == "9999-12-31T23:59:59Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: 253_402_300_800.0)) == "9999-12-31T23:59:59Z")
        #expect(GitOutcomeLogic.iso8601Timestamp(Date(timeIntervalSince1970: 300_000_000_000.0)) == "9999-12-31T23:59:59Z")
    }

    // MARK: - resolveWorkspaceDisplayName

    @Test("resolveWorkspaceDisplayName matches analyze_usage.py _workspace_display_name parity")
    func workspaceDisplayNameParity() {
        let home = "/Users/alice"
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("", homeDir: home) == "unknown")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("   \t\n ", homeDir: home) == "unknown")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice", homeDir: home) == "~")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice/", homeDir: home) == "~")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice///", homeDir: "/Users/alice/") == "~")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("~", homeDir: home) == "~")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("~/", homeDir: home) == "~")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice/Developer/AGYMonitor", homeDir: home) == "AGYMonitor")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice/Developer/AGYMonitor/", homeDir: home) == "AGYMonitor")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("~/Developer/AGYMonitor///", homeDir: home) == "AGYMonitor")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/opt/repos/widget", homeDir: home) == "widget")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice2", homeDir: home) == "alice2")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice2/proj", homeDir: home) == "proj")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/", homeDir: home) == "/")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("///", homeDir: home) == "/")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("AGYMonitor", homeDir: home) == "AGYMonitor")
        #expect(GitOutcomeLogic.resolveWorkspaceDisplayName("/Users/alice/   /", homeDir: home) == "~/   ")
    }

    // MARK: - resolveGitDirPath

    @Test("resolveGitDirPath handles standard .git directories, absolute/relative worktree files, and invalid input")
    func gitDirPathResolution() {
        // Normal .git directory
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: nil) == "/repo/.git")
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git/", dotGitFileContents: nil) == "/repo/.git")
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/sub/../.git", dotGitFileContents: nil) == "/repo/.git")

        // Absolute worktree gitdir
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "/tmp/wt/.git",
                dotGitFileContents: "gitdir: /Users/alice/Developer/AGYMonitor/.git/worktrees/git-outcome\n"
            ) == "/Users/alice/Developer/AGYMonitor/.git/worktrees/git-outcome"
        )
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "/tmp/wt/.git",
                dotGitFileContents: "gitdir:   /Users/alice/My Repo/.git/worktrees/wt 1  \r\nextra ignored line\r\n"
            ) == "/Users/alice/My Repo/.git/worktrees/wt 1"
        )

        // Relative worktree & submodule gitdir
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "/repos/wt/.git",
                dotGitFileContents: "gitdir: ../main/.git/worktrees/wt\n"
            ) == "/repos/main/.git/worktrees/wt"
        )
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "/repos/main/sub/.git",
                dotGitFileContents: "gitdir: ../.git/modules/sub\r\n"
            ) == "/repos/main/.git/modules/sub"
        )
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "/repos/main/.git",
                dotGitFileContents: "gitdir: ./custom-git"
            ) == "/repos/main/custom-git"
        )
        // Excessive parent traversal clamps safely at root "/"
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "/repos/wt/.git",
                dotGitFileContents: "gitdir: ../../../../../escape"
            ) == "/escape"
        )
        // Relative dotGitPath
        #expect(
            GitOutcomeLogic.resolveGitDirPath(
                dotGitPath: "wt/.git",
                dotGitFileContents: "gitdir: ../main/.git/worktrees/wt"
            ) == "main/.git/worktrees/wt"
        )

        // Worktree commondir relative helper
        #expect(
            GitOutcomeLogic.resolveGitRelativePath("../..", baseDir: "/repos/main/.git/worktrees/wt") == "/repos/main/.git"
        )
        #expect(
            GitOutcomeLogic.resolveGitRelativePath("/abs/common", baseDir: "/repos/main/.git/worktrees/wt") == "/abs/common"
        )

        // Invalid / malformed cases
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "", dotGitFileContents: nil) == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "   ", dotGitFileContents: nil) == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/\0/.git", dotGitFileContents: nil) == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "") == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "   \n") == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "gitdir:") == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "gitdir:   \r\n") == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "ref: refs/heads/main\n") == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "\ngitdir: /repo/.git") == nil)
        #expect(GitOutcomeLogic.resolveGitDirPath(dotGitPath: "/repo/.git", dotGitFileContents: "gitdir: /repo/\0bad") == nil)
    }

    // MARK: - formatCompactCount & formatCompactLineDelta

    @Test("formatCompactCount and formatCompactLineDelta format compact counts and clamp negatives")
    func compactFormatting() {
        #expect(GitOutcomeLogic.formatCompactCount(-42) == "0")
        #expect(GitOutcomeLogic.formatCompactCount(0) == "0")
        #expect(GitOutcomeLogic.formatCompactCount(42) == "42")
        #expect(GitOutcomeLogic.formatCompactCount(680) == "680")
        #expect(GitOutcomeLogic.formatCompactCount(999) == "999")
        #expect(GitOutcomeLogic.formatCompactCount(1_000) == "1.0k")
        #expect(GitOutcomeLogic.formatCompactCount(2_400) == "2.4k")
        #expect(GitOutcomeLogic.formatCompactCount(3_400) == "3.4k")
        #expect(GitOutcomeLogic.formatCompactCount(10_000) == "10k")
        #expect(GitOutcomeLogic.formatCompactCount(12_400) == "12k")
        #expect(GitOutcomeLogic.formatCompactCount(12_600) == "13k")
        #expect(GitOutcomeLogic.formatCompactCount(1_000_000) == "1.0M")
        #expect(GitOutcomeLogic.formatCompactCount(1_200_000) == "1.2M")
        #expect(GitOutcomeLogic.formatCompactCount(Int.max).hasSuffix("M"))

        #expect(GitOutcomeLogic.formatCompactLineDelta(insertions: 2_400, deletions: 680) == "+2.4k/-680")
        #expect(GitOutcomeLogic.formatCompactLineDelta(insertions: 42, deletions: 0) == "+42/-0")
        #expect(GitOutcomeLogic.formatCompactLineDelta(insertions: 1_200_000, deletions: 3_400) == "+1.2M/-3.4k")
        #expect(GitOutcomeLogic.formatCompactLineDelta(insertions: -5, deletions: -9) == "+0/-0")
    }

    // MARK: - averageCostPerCommit & WorkspaceGitOutcome model

    @Test("averageCostPerCommit handles valid values, zero cost, non-positive commits, and non-finite inputs")
    func averageCostPerCommitCases() throws {
        let avg = try #require(GitOutcomeLogic.averageCostPerCommit(cost: 142.80, commitCount: 18))
        #expect(abs(avg - (142.80 / 18.0)) < 1e-9)

        let zero = try #require(GitOutcomeLogic.averageCostPerCommit(cost: 0.0, commitCount: 5))
        #expect(zero == 0.0)
        #expect(zero.sign == .plus)

        let negZero = try #require(GitOutcomeLogic.averageCostPerCommit(cost: -0.0, commitCount: 5))
        #expect(negZero == 0.0)
        #expect(negZero.sign == .plus)

        #expect(GitOutcomeLogic.averageCostPerCommit(cost: 10.0, commitCount: 0) == nil)
        #expect(GitOutcomeLogic.averageCostPerCommit(cost: 10.0, commitCount: -3) == nil)
        #expect(GitOutcomeLogic.averageCostPerCommit(cost: -0.01, commitCount: 2) == nil)
        #expect(GitOutcomeLogic.averageCostPerCommit(cost: .nan, commitCount: 2) == nil)
        #expect(GitOutcomeLogic.averageCostPerCommit(cost: .infinity, commitCount: 2) == nil)
        #expect(GitOutcomeLogic.averageCostPerCommit(cost: -.infinity, commitCount: 2) == nil)
    }

    @Test("WorkspaceGitOutcome clamps negative counts and derives status properties")
    func workspaceGitOutcomeProperties() {
        let active = WorkspaceGitOutcome(workspaceName: "AGYMonitor", status: .gitRepo, commitCount: 3, insertions: 10, deletions: 2)
        #expect(active.isGitRepo)
        #expect(active.hasCommits)

        let zeroDirty = WorkspaceGitOutcome(workspaceName: "AGYMonitor", status: .gitRepo, commitCount: -1, insertions: -5, deletions: -2, hasUncommittedChanges: true)
        #expect(zeroDirty.isGitRepo)
        #expect(!zeroDirty.hasCommits)
        #expect(zeroDirty.commitCount == 0)
        #expect(zeroDirty.insertions == 0)
        #expect(zeroDirty.deletions == 0)
        #expect(zeroDirty.hasUncommittedChanges)

        let nonGit = WorkspaceGitOutcome(workspaceName: "~", status: .nonGitDirectory, commitCount: 5)
        #expect(!nonGit.isGitRepo)
        #expect(!nonGit.hasCommits)

        let missing = WorkspaceGitOutcome(workspaceName: "old-repo", status: .missingDirectory)
        #expect(!missing.isGitRepo)
        #expect(!missing.hasCommits)
    }
}
