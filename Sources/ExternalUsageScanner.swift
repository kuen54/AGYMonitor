import Darwin
import Foundation

// MARK: - Read-Only External Harness Usage Scanner Shell (Codex & Claude Code)

final class ExternalUsageScanner: @unchecked Sendable {
    static let shared = ExternalUsageScanner()
    let homeDir: String

    init(homeDir: String = NSHomeDirectory()) {
        self.homeDir = homeDir
    }

    func hasLocalData(for source: AgentSource) -> Bool {
        false
    }

    func sourceFingerprint(_ source: AgentSource) -> String? {
        nil
    }

    func scanSource(
        _ source: AgentSource,
        rangeSpec: String,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> ExternalSourceScanReport? {
        nil
    }

    func scanYearTime(
        source: AgentSource,
        year: Int,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [String: Int]? {
        nil
    }

    func queryTopSessions(
        sources: Set<AgentSource>,
        filter: SessionDrillDownFilter,
        liveSessionIds: Set<String> = [],
        limit: Int = 5,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> [SessionSummaryDigest] {
        []
    }

    func listRecentMissions(
        sources: Set<AgentSource>,
        liveSessionIds: Set<String> = [],
        limit: Int = 30
    ) -> [ReplayMissionSummary] {
        []
    }

    func loadTimeline(missionId: String) -> ReplayTimeline? {
        nil
    }

    func trimIdleMemory() {}
}
