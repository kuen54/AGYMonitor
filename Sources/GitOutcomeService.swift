import Foundation

/// Read-only local Git outcome probe for Top 5 Workspaces (150 ms hard timeout, zero lock files).
final class GitOutcomeService {
    init(homeDir: String = NSHomeDirectory(), envDataDir: String? = ProcessInfo.processInfo.environment["ANTIGRAVITY_DATA_DIR"]) {}

    func queryOutcomesAsync(
        workspaces: [WorkspaceUsage],
        window: GitOutcomeQueryWindow,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping ([String: WorkspaceGitOutcome]) -> Void
    ) {
        DispatchQueue.main.async { completion([:]) }
    }
}
