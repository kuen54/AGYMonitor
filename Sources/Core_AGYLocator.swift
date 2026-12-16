import Foundation

// Deterministic path & SQLite WAL read-only URI resolution for Antigravity surfaces.
public enum AGYSurface: String, CaseIterable, Codable, Equatable, Sendable {
    case cli     = "antigravity-cli"
    case desktop = "antigravity"
    case ide     = "antigravity-ide"
    public var displayName: String {
        switch self {
        case .cli: "Antigravity CLI"
        case .desktop: "Antigravity"
        case .ide: "Antigravity IDE"
        }
    }
}

public enum AGYLocator {
    public static let appName = "AGYMonitor"
    public static let bundleIdentifier = "com.kuen54.AGYMonitor"
    public static let userStatusStateKey = "antigravityUnifiedStateSync.userStatus"
    public static let modelCreditsStateKey = "antigravityUnifiedStateSync.modelCredits"
    public static let syncIdentityFileName = "sync-identity.json"
    public static let syncDevicesDirName = "devices"
    public static let syncDeviceMetaFileName = "device.json"

    private static func join(_ base: String, _ parts: String...) -> String {
        parts.reduce(base) { ($0 as NSString).appendingPathComponent($1) }
    }
    private static func deduplicated(_ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.compactMap { p in
            guard !p.isEmpty else { return nil }
            let norm = (p as NSString).standardizingPath
            return seen.insert(norm).inserted ? norm : nil
        }
    }

    public static func isSafeConversationId(_ id: String) -> Bool {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains(".."),
              !id.contains("/"), !id.contains("\\"), !id.contains("\0") else { return false }
        return id.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
    }

    public static func geminiRoot(home: String) -> String { join(home, ".gemini") }
    public static func surfaceRoot(home: String, surface: AGYSurface) -> String { join(home, ".gemini", surface.rawValue) }
    public static func surfaceRoots(home: String, envDataDir: String? = nil) -> [String] {
        deduplicated((CoreKit.nonEmpty(envDataDir).map { [$0] } ?? []) + AGYSurface.allCases.map { surfaceRoot(home: home, surface: $0) })
    }
    public static func brainDirs(home: String, envDataDir: String? = nil) -> [String] {
        let env = CoreKit.nonEmpty(envDataDir).map { [($0 as NSString).lastPathComponent == "brain" ? $0 : join($0, "brain")] } ?? []
        return deduplicated(env + AGYSurface.allCases.map { join(surfaceRoot(home: home, surface: $0), "brain") })
    }
    public static func transcriptPath(brainDir: String, conversationId: String) -> String {
        join(brainDir, conversationId, ".system_generated", "logs", "transcript.jsonl")
    }
    public static func candidateTranscriptPaths(home: String, conversationId: String, preferredSurface: String? = nil, envDataDir: String? = nil) -> [String] {
        guard isSafeConversationId(conversationId) else { return [] }
        let pref = CoreKit.nonEmpty(preferredSurface).flatMap(AGYSurface.init(rawValue:)).map { [join(surfaceRoot(home: home, surface: $0), "brain")] } ?? []
        return deduplicated(pref + brainDirs(home: home, envDataDir: envDataDir)).map { transcriptPath(brainDir: $0, conversationId: conversationId) }
    }
    public static func swarmMembersPath(brainDir: String, conversationId: String) -> String {
        join(brainDir, conversationId, ".system_generated", "swarm", "members.json")
    }
    public static func subagentsDir(brainDir: String, conversationId: String) -> String {
        join(brainDir, conversationId, ".system_generated", "subagents")
    }
    public static func presenceDir(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "presence") }
    public static func presenceLockPath(home: String, conversationId: String) -> String { join(presenceDir(home: home), "\(conversationId).lock") }
    public static func resolvedDelegationsEnvDir(environment: [String: String]) -> String? {
        CoreKit.nonEmpty(environment["AGY_DELEGATIONS_DIR"])
            ?? CoreKit.nonEmpty(environment["AGY2CODEX_DIR"])
            ?? CoreKit.nonEmpty(environment["DELEGATE_CODEX_DIR"])
    }
    public static func delegationsDir(home: String, envDelegationsDir: String? = nil) -> String {
        CoreKit.nonEmpty(envDelegationsDir).map { ($0 as NSString).expandingTildeInPath }
            ?? join(surfaceRoot(home: home, surface: .cli), "delegations")
    }
    public static func delegationManifestPath(home: String, jobId: String, envDelegationsDir: String? = nil) -> String? {
        guard isSafeConversationId(jobId) else { return nil }
        return join(delegationsDir(home: home, envDelegationsDir: envDelegationsDir), "\(jobId).json")
    }
    public static func conversationSummariesDBPath(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "conversation_summaries.db") }

    public static func conversationSummariesDBPaths(home: String, envDataDir: String? = nil) -> [(surface: AGYSurface, path: String)] {
        let env: [(AGYSurface, String)] = CoreKit.nonEmpty(envDataDir).map { [(.cli, join($0, "conversation_summaries.db"))] } ?? []
        let all = env + AGYSurface.allCases.map { ($0, join(surfaceRoot(home: home, surface: $0), "conversation_summaries.db")) }
        var seen = Set<String>()
        return all.compactMap { s, p in
            guard !p.isEmpty else { return nil }
            let norm = (p as NSString).standardizingPath
            return seen.insert(norm).inserted ? (surface: s, path: norm) : nil
        }
    }

    public static func conversationMetadataJSONPath(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "cache", "conversation_metadata.json") }
    public static func lastConversationsJSONPath(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "cache", "last_conversations.json") }
    public static func historyJSONLPath(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "history.jsonl") }
    public static func annotationsDir(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "annotations") }
    public static func annotationPath(home: String, conversationId: String) -> String { join(annotationsDir(home: home), "\(conversationId).pbtxt") }
    public static func candidateAnnotationPaths(home: String, conversationId: String, envDataDir: String? = nil) -> [String] {
        isSafeConversationId(conversationId) ? surfaceRoots(home: home, envDataDir: envDataDir).map { join($0, "annotations", "\(conversationId).pbtxt") } : []
    }
    public static func oauthCredsPaths(home: String) -> [String] {
        [join(geminiRoot(home: home), "oauth_creds.json"), join(surfaceRoot(home: home, surface: .cli), "oauth_creds.json")]
    }
    public static func conversationDBPath(surfaceRoot: String, conversationId: String) -> String { join(surfaceRoot, "conversations", "\(conversationId).db") }
    public static func candidateConversationDBPaths(home: String, conversationId: String, envDataDir: String? = nil) -> [String] {
        isSafeConversationId(conversationId) ? surfaceRoots(home: home, envDataDir: envDataDir).map { conversationDBPath(surfaceRoot: $0, conversationId: conversationId) } : []
    }
    public static func cliLogDir(home: String) -> String { join(surfaceRoot(home: home, surface: .cli), "log") }
    public static func candidateStateVSCDBPaths(home: String) -> [String] {
        ["Antigravity", "Antigravity IDE"].map { join(home, "Library", "Application Support", $0, "User", "globalStorage", "state.vscdb") }
    }
    public static func candidateAGYBinaryPaths(home: String, envPath: String? = nil) -> [String] {
        let fromEnv = (envPath ?? "").split(separator: ":").compactMap { CoreKit.nonEmpty(String($0)).map { join($0, "agy") } }
        return deduplicated(fromEnv + [
            join(home, ".local/bin", "agy"), "/opt/homebrew/bin/agy", "/usr/local/bin/agy",
            "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
            "/Applications/Antigravity IDE.app/Contents/Resources/app/extensions/agy/bin/agy",
        ])
    }
    public static func appSupportDir(home: String) -> String { join(home, "Library", "Application Support", appName) }
    public static func archiveDir(home: String) -> String { join(appSupportDir(home: home), "archive") }
    public static func cacheDir(home: String) -> String { join(home, "Library", "Caches", appName) }
    public static func externalScanCachePath(home: String) -> String { join(cacheDir(home: home), "external-scan-cache-v1.bin") }

    // MARK: - Multi-Device Cloud Sync Paths & Placeholder Helpers

    public static func isSafeDeviceId(_ id: String) -> Bool {
        guard !id.isEmpty,
              CoreKit.trim(id) == id,
              !id.hasPrefix("."),
              !id.contains(".."),
              !id.contains("/"),
              !id.contains("\\"),
              !id.contains("\0") else { return false }
        return id.unicodeScalars.allSatisfy { s in
            s.value >= 0x20 && s.value != 0x7F && !(s.value >= 0x80 && s.value <= 0x9F)
        }
    }

    public static func syncIdentityPath(home: String) -> String {
        join(appSupportDir(home: home), syncIdentityFileName)
    }

    public static func defaultICloudDriveSyncDir(home: String) -> String {
        join(home, "Library", "Mobile Documents", "com~apple~CloudDocs", appName)
    }

    public static func syncDevicesDir(root: String) -> String {
        join(root, syncDevicesDirName)
    }

    public static func syncDeviceDir(root: String, deviceId: String) -> String? {
        guard let cleanRoot = CoreKit.nonEmpty(root), isSafeDeviceId(deviceId) else { return nil }
        return join(syncDevicesDir(root: cleanRoot), deviceId)
    }

    public static func syncDeviceMetaPath(root: String, deviceId: String) -> String? {
        syncDeviceDir(root: root, deviceId: deviceId).map { join($0, syncDeviceMetaFileName) }
    }

    public static func syncDeviceShardPath(root: String, deviceId: String, yearMonth: String) -> String? {
        guard AppDate.isValidMonthKey(yearMonth),
              let dir = syncDeviceDir(root: root, deviceId: deviceId) else { return nil }
        return join(dir, "\(yearMonth).json")
    }

    /// Maps a macOS iCloud Drive evicted placeholder filename (e.g. `.2026-12.json.icloud`, `.device.json.icloud`)
    /// to its underlying synced filename (`2026-12.json`, `device.json`). Returns `nil` for non-placeholders or unsafe names.
    public static func icloudPlaceholderUnderlyingName(_ filename: String) -> String? {
        guard filename.hasPrefix("."),
              filename.hasSuffix(".icloud"),
              !filename.contains("/"),
              !filename.contains("\\") else { return nil }
        let suffixLen = 7 // ".icloud".count
        guard filename.count > 1 + suffixLen else { return nil }
        let start = filename.index(after: filename.startIndex)
        let end = filename.index(filename.endIndex, offsetBy: -suffixLen)
        let underlying = String(filename[start..<end])
        guard isSafeDeviceId(underlying) else { return nil }
        return underlying
    }

    /// Extracts a valid `YYYY-MM` month key from a shard filename (`"2026-12.json"` -> `"2026-12"`).
    public static func syncShardMonthKey(fromFilename filename: String) -> String? {
        guard filename.hasSuffix(".json"), !filename.contains("/"), !filename.contains("\\") else { return nil }
        let monthKey = String(filename.dropLast(5))
        return AppDate.isValidMonthKey(monthKey) ? monthKey : nil
    }

    // MARK: - Optional Read-Only External Harness Paths (Codex & Claude Code)

    public static func codexRoot(home: String, envCodexHome: String? = nil) -> String {
        CoreKit.nonEmpty(envCodexHome).map { ($0 as NSString).expandingTildeInPath } ?? join(home, ".codex")
    }
    public static func codexSessionsDir(home: String, envCodexHome: String? = nil) -> String {
        join(codexRoot(home: home, envCodexHome: envCodexHome), "sessions")
    }
    public static func codexArchivedSessionsDir(home: String, envCodexHome: String? = nil) -> String {
        join(codexRoot(home: home, envCodexHome: envCodexHome), "archived_sessions")
    }
    public static func codexAuthPath(home: String, envCodexHome: String? = nil) -> String {
        join(codexRoot(home: home, envCodexHome: envCodexHome), "auth.json")
    }

    public static func claudeRoot(home: String, envConfigDir: String? = nil) -> String {
        CoreKit.nonEmpty(envConfigDir).map { ($0 as NSString).expandingTildeInPath } ?? join(home, ".claude")
    }
    public static func claudeProjectsDir(home: String, envConfigDir: String? = nil) -> String {
        join(claudeRoot(home: home, envConfigDir: envConfigDir), "projects")
    }
    public static func claudeSessionsDir(home: String, envConfigDir: String? = nil) -> String {
        join(claudeRoot(home: home, envConfigDir: envConfigDir), "sessions")
    }

    public static func sqliteReadOnlyURIs(forPath path: String) -> [String] {
        guard !path.isEmpty else { return [] }
        let enc = encodeSQLiteURIPath(path)
        return ["file:\(enc)?mode=ro", "file:\(enc)?mode=ro&immutable=1"]
    }
    public static func encodeSQLiteURIPath(_ path: String) -> String {
        var out = ""
        out.reserveCapacity(path.count + 8)
        for s in path.unicodeScalars {
            switch s {
            case "%": out.append("%25")
            case "?": out.append("%3F")
            case "#": out.append("%23")
            case " ": out.append("%20")
            default: out.unicodeScalars.append(s)
            }
        }
        return out
    }
}
