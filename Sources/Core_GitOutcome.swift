import Foundation

// Pure Foundation Git shortstat parser, period window resolver, and compact outcome formatters.
public enum GitOutcomeLogic {
    public static func parseGitLogShortstat(_ output: String) -> (commitCount: Int, insertions: Int, deletions: Int) {
        (0, 0, 0)
    }

    public static func queryWindow(
        scope: UsagePeriodScope,
        isCurrentMonth: Bool,
        viewingYear: Int,
        viewingMonth: Int,
        weekStart: String? = nil,
        now: Date = Date()
    ) -> GitOutcomeQueryWindow {
        GitOutcomeQueryWindow(rangeKey: "", startDate: now, endDate: now)
    }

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
        return cost / Double(commitCount)
    }
}
