import Foundation

/// Read-only local Git outcome probe for Top 5 Workspaces (150 ms hard timeout, zero lock files).
final class GitOutcomeService {
    static let maxWorkspaces = 5
    static let logTimeoutSeconds: TimeInterval = 0.15
    static let statusTimeoutSeconds: TimeInterval = 0.10

    private static let maxCacheEntries = 128
    private static let maxGitPointerFileBytes: Int64 = 16_384
    private static let gitExecutable = "/usr/bin/git"
    private static let readOnlyGitEnvironment: [String: String] = [
        "LC_ALL": "C",
        "LANG": "C",
        "GIT_OPTIONAL_LOCKS": "0",
        "GIT_TERMINAL_PROMPT": "0",
        "PATH": "/usr/bin:/bin",
    ]

    private struct WorkspaceCandidate {
        let path: String
        let lastModifiedSec: Double
    }

    private struct FileStamp: Hashable {
        let exists: Bool
        let mtime: Double
        let size: Int64

        static let absent = FileStamp(exists: false, mtime: 0, size: -1)

        static func read(_ path: String) -> FileStamp {
            guard let st = AppFS.stat(path) else { return .absent }
            return FileStamp(exists: true, mtime: st.mtime, size: st.size)
        }
    }

    private struct GitStamp: Hashable {
        let dotGitFile: FileStamp
        let head: FileStamp
        let packedRefs: FileStamp
        let index: FileStamp
        let headLog: FileStamp
        let commonPackedRefs: FileStamp
        let commonHeadLog: FileStamp
        let refsHeadsDir: FileStamp
    }

    private struct CacheKey: Hashable {
        let repoRoot: String
        let gitStamp: GitStamp
        let rangeKey: String
        // P1-02: Include exact absolute [start, end) epoch bounds so TZ switches on identical rangeKey
        // (e.g. "month:2026-12" UTC vs Asia/Shanghai) never return stale cached commit counts!
        let windowStartEpoch: Int64
        let windowEndEpoch: Int64
    }

    private let homeDir: String
    private let standardizedHomeDir: String
    private let envDataDir: String?
    private let queue = DispatchQueue(label: "com.kuen54.AGYMonitor.gitOutcome", qos: .userInitiated)

    // Mutable caches accessed exclusively on `queue`.
    private var cachedSQLiteByPath: [String: (stamp: AppFS.DBWalStamp, pathsByName: [String: [String: Double]])] = [:]
    private var cachedSQLiteHealthy = false
    private var cachedJSONStamp: (mtime: Double, size: Int64) = (0, -1)
    private var cachedJSONPathsByName: [String: [String: Double]] = [:]
    private var cachedCandidatesByName: [String: [WorkspaceCandidate]] = [:]
    private var hasBuiltCandidateIndex = false
    private var outcomeCache = BoundedLRUState<CacheKey, WorkspaceGitOutcome>(maxEntries: maxCacheEntries)

    init(
        homeDir: String = NSHomeDirectory(),
        envDataDir: String? = ProcessInfo.processInfo.environment["ANTIGRAVITY_DATA_DIR"]
    ) {
        self.homeDir = homeDir
        self.standardizedHomeDir = Self.standardizePath(homeDir)
        self.envDataDir = envDataDir
    }

    func queryOutcomesAsync(
        workspaces: [WorkspaceUsage],
        window: GitOutcomeQueryWindow,
        localPathsByName: [String: Set<String>]? = nil,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping ([String: WorkspaceGitOutcome]) -> Void
    ) {
        let topWorkspaces = Array(workspaces.prefix(Self.maxWorkspaces))
        guard isCurrent?() ?? true else { return }

        if topWorkspaces.isEmpty {
            DispatchQueue.main.async {
                guard isCurrent?() ?? true else { return }
                completion([:])
            }
            return
        }

        queue.async { [weak self] in
            guard let self, isCurrent?() ?? true else { return }
            let outcomes = self.queryOutcomesSync(
                workspaces: topWorkspaces,
                window: window,
                localPathsByName: localPathsByName,
                isCurrent: isCurrent
            )
            guard isCurrent?() ?? true else { return }
            DispatchQueue.main.async {
                guard isCurrent?() ?? true else { return }
                completion(outcomes)
            }
        }
    }

    /// Synchronous test seam for evaluating exact in-memory local repo root matching without global timers.
    func queryOutcomesSyncForTesting(
        workspaces: [WorkspaceUsage],
        window: GitOutcomeQueryWindow,
        localPathsByName: [String: Set<String>]? = nil
    ) -> [String: WorkspaceGitOutcome] {
        queue.sync {
            queryOutcomesSync(
                workspaces: Array(workspaces.prefix(Self.maxWorkspaces)),
                window: window,
                localPathsByName: localPathsByName,
                isCurrent: nil
            )
        }
    }

    // MARK: - Background Evaluation (`queue` only)

    private func queryOutcomesSync(
        workspaces: [WorkspaceUsage],
        window: GitOutcomeQueryWindow,
        localPathsByName: [String: Set<String>]?,
        isCurrent: (@Sendable () -> Bool)?
    ) -> [String: WorkspaceGitOutcome] {
        let needsFallbackResolver = (localPathsByName == nil)
            && workspaces.contains { !$0.name.isEmpty && $0.name != "unknown" && $0.name != "~" }
        let candidatesByName = needsFallbackResolver ? loadWorkspaceCandidatesCached() : [:]

        var results: [String: WorkspaceGitOutcome] = [:]
        results.reserveCapacity(workspaces.count)
        var seenNames = Set<String>()

        for ws in workspaces {
            guard isCurrent?() ?? true else { return [:] }
            guard seenNames.insert(ws.name).inserted else { continue }
            if let outcome = evaluateWorkspace(
                name: ws.name,
                window: window,
                explicitLocalPaths: localPathsByName,
                candidatesByName: candidatesByName,
                isCurrent: isCurrent
            ) {
                results[ws.name] = outcome
            }
        }
        return results
    }

    private func evaluateWorkspace(
        name: String,
        window: GitOutcomeQueryWindow,
        explicitLocalPaths: [String: Set<String>]?,
        candidatesByName: [String: [WorkspaceCandidate]],
        isCurrent: (@Sendable () -> Bool)?
    ) -> WorkspaceGitOutcome? {
        guard !name.isEmpty, name != "unknown", name != "~" else {
            return WorkspaceGitOutcome(workspaceName: name, status: .nonGitDirectory, hasVerifiedMatchingRepoRoot: false)
        }

        let repoRoot: String
        let isAmbiguousRepoName: Bool
        let hasVerifiedMatchingRepoRoot: Bool

        if let explicitMap = explicitLocalPaths {
            // Strict P0-07 provenance: resolve Git root EXCLUSIVELY from in-memory local cost-contributing paths
            // for the active effective scope (NEVER attach an unrelated AGY same-basename repo to Codex/historical names!).
            let contributingPaths = explicitMap[name] ?? []
            guard !contributingPaths.isEmpty else {
                return WorkspaceGitOutcome(
                    workspaceName: name,
                    status: .nonGitDirectory,
                    isAmbiguousRepoName: false,
                    hasVerifiedMatchingRepoRoot: false
                )
            }

            var resolvedRoots = Set<String>()
            var existingCount = 0
            var missingCount = 0
            var nonGitCount = 0

            for rawPath in contributingPaths.sorted() {
                let stdPath = Self.standardizePath(rawPath)
                guard !stdPath.isEmpty, stdPath != standardizedHomeDir else {
                    nonGitCount += 1
                    continue
                }
                guard AppFS.isDir(stdPath) else {
                    missingCount += 1
                    continue
                }
                existingCount += 1
                if let rawTop = AppFS.gitTopLevel(for: stdPath) {
                    let root = Self.standardizePath(rawTop)
                    if !root.isEmpty && root != standardizedHomeDir {
                        resolvedRoots.insert(root)
                    } else {
                        nonGitCount += 1
                    }
                } else {
                    nonGitCount += 1
                }
            }

            if existingCount == 0 && missingCount > 0 {
                return WorkspaceGitOutcome(
                    workspaceName: name,
                    status: .missingDirectory,
                    isAmbiguousRepoName: false,
                    hasVerifiedMatchingRepoRoot: false
                )
            }
            if resolvedRoots.count > 1 {
                // Multiple distinct local Git roots share this display name in the active scope:
                // omit misleading single-repo commits & mark ambiguous!
                return WorkspaceGitOutcome(
                    workspaceName: name,
                    status: .nonGitDirectory,
                    isAmbiguousRepoName: true,
                    hasVerifiedMatchingRepoRoot: false
                )
            }
            guard let onlyRoot = resolvedRoots.first else {
                return WorkspaceGitOutcome(
                    workspaceName: name,
                    status: .nonGitDirectory,
                    isAmbiguousRepoName: false,
                    hasVerifiedMatchingRepoRoot: false
                )
            }
            repoRoot = onlyRoot
            isAmbiguousRepoName = false
            // Verified only when EVERY contributing local path resolves cleanly into this single Git root!
            hasVerifiedMatchingRepoRoot = (missingCount == 0 && nonGitCount == 0)
        } else {
            // Legacy fallback without cost-path provenance: never claim verified root match for $/commit.
            guard let resolved = selectBestCandidate(for: name, in: candidatesByName) else {
                return WorkspaceGitOutcome(workspaceName: name, status: .nonGitDirectory, hasVerifiedMatchingRepoRoot: false)
            }
            guard resolved.exists else {
                return WorkspaceGitOutcome(workspaceName: name, status: .missingDirectory, hasVerifiedMatchingRepoRoot: false)
            }
            let stdPath = Self.standardizePath(resolved.path)
            guard !stdPath.isEmpty, stdPath != standardizedHomeDir else {
                return WorkspaceGitOutcome(workspaceName: name, status: .nonGitDirectory, hasVerifiedMatchingRepoRoot: false)
            }
            guard let rawTopLevel = AppFS.gitTopLevel(for: stdPath) else {
                return WorkspaceGitOutcome(workspaceName: name, status: .nonGitDirectory, hasVerifiedMatchingRepoRoot: false)
            }
            let root = Self.standardizePath(rawTopLevel)
            guard !root.isEmpty, root != standardizedHomeDir else {
                return WorkspaceGitOutcome(workspaceName: name, status: .nonGitDirectory, hasVerifiedMatchingRepoRoot: false)
            }
            var distinctRepoRoots: Set<String> = [root]
            if let allCandidates = candidatesByName[name], allCandidates.count > 1 {
                for cand in allCandidates where AppFS.isDir(cand.path) {
                    let s = Self.standardizePath(cand.path)
                    guard !s.isEmpty, s != standardizedHomeDir, s != stdPath else { continue }
                    if let top = AppFS.gitTopLevel(for: s) {
                        let r = Self.standardizePath(top)
                        if !r.isEmpty && r != standardizedHomeDir {
                            distinctRepoRoots.insert(r)
                            if distinctRepoRoots.count > 1 { break }
                        }
                    }
                }
            }
            repoRoot = root
            isAmbiguousRepoName = distinctRepoRoots.count > 1
            hasVerifiedMatchingRepoRoot = false
        }

        guard let gitStamp = readGitStamp(repoRoot: repoRoot) else {
            return WorkspaceGitOutcome(
                workspaceName: name,
                status: .nonGitDirectory,
                isAmbiguousRepoName: isAmbiguousRepoName,
                hasVerifiedMatchingRepoRoot: false
            )
        }

        let cacheKey = CacheKey(
            repoRoot: repoRoot,
            gitStamp: gitStamp,
            rangeKey: window.rangeKey,
            windowStartEpoch: Int64(floor(window.startDate.timeIntervalSince1970)),
            windowEndEpoch: Int64(floor(window.endDate.timeIntervalSince1970))
        )
        if let hit = outcomeCache.get(cacheKey) {
            return (hit.workspaceName == name
                    && hit.isAmbiguousRepoName == isAmbiguousRepoName
                    && hit.hasVerifiedMatchingRepoRoot == hasVerifiedMatchingRepoRoot) ? hit : WorkspaceGitOutcome(
                workspaceName: name,
                status: hit.status,
                commitCount: hit.commitCount,
                insertions: hit.insertions,
                deletions: hit.deletions,
                hasUncommittedChanges: hit.hasUncommittedChanges,
                isAmbiguousRepoName: isAmbiguousRepoName,
                hasVerifiedMatchingRepoRoot: hasVerifiedMatchingRepoRoot
            )
        }

        guard isCurrent?() ?? true else { return nil }

        let startISO = GitOutcomeLogic.iso8601Timestamp(window.startDate)
        let endISO = GitOutcomeLogic.iso8601Timestamp(window.endDate)
        let logArgs = [
            "-C", repoRoot,
            "--no-optional-locks",
            "log",
            "--branches",
            "--no-merges",
            "--no-renames",
            "--since=\(startISO)",
            "--until=\(endISO)",
            "--shortstat",
            "--format=COMMIT:%H",
        ]

        // Silently omit on timeout or non-zero exit so large repos never block UI or show fake 0 commits.
        guard let logResult = ProcessRunner.runDetailed(
            Self.gitExecutable,
            logArgs,
            timeout: Self.logTimeoutSeconds,
            environment: Self.readOnlyGitEnvironment
        ), !logResult.timedOut, logResult.status == 0 else {
            return nil
        }

        let parsed = GitOutcomeLogic.parseGitLogShortstat(logResult.output)
        var hasUncommitted = false
        if parsed.commitCount == 0 {
            guard isCurrent?() ?? true else { return nil }
            if let statusResult = ProcessRunner.runDetailed(
                Self.gitExecutable,
                ["-C", repoRoot, "--no-optional-locks", "status", "--porcelain"],
                timeout: Self.statusTimeoutSeconds,
                environment: Self.readOnlyGitEnvironment
            ), !statusResult.timedOut, statusResult.status == 0 {
                hasUncommitted = !statusResult.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }

        let outcome = WorkspaceGitOutcome(
            workspaceName: name,
            status: .gitRepo,
            commitCount: parsed.commitCount,
            insertions: parsed.insertions,
            deletions: parsed.deletions,
            hasUncommittedChanges: hasUncommitted,
            isAmbiguousRepoName: isAmbiguousRepoName,
            hasVerifiedMatchingRepoRoot: hasVerifiedMatchingRepoRoot
        )
        // Cache commit-bearing outcomes strictly by (repoRoot, gitStamp, rangeKey); 0-commit repos re-check working-tree dirtiness.
        if parsed.commitCount > 0 {
            outcomeCache.set(outcome, for: cacheKey)
        }
        return outcome
    }

    // MARK: - Stat-Cached Workspace Path Resolver (`queue` only)

    private func selectBestCandidate(
        for name: String,
        in candidatesByName: [String: [WorkspaceCandidate]]
    ) -> (path: String, lastModifiedSec: Double, exists: Bool)? {
        guard let candidates = candidatesByName[name], !candidates.isEmpty else { return nil }
        // Candidates are pre-sorted newest-first. Prefer an existing directory over a deleted one.
        for candidate in candidates where AppFS.isDir(candidate.path) {
            return (candidate.path, candidate.lastModifiedSec, true)
        }
        let newest = candidates[0]
        return (newest.path, newest.lastModifiedSec, false)
    }

    private func loadWorkspaceCandidatesCached() -> [String: [WorkspaceCandidate]] {
        let sqlChanged = refreshSQLiteCandidatesIfNeeded()
        let jsonChanged = refreshJSONCandidatesIfNeeded()
        if !sqlChanged && !jsonChanged && hasBuiltCandidateIndex {
            return cachedCandidatesByName
        }

        var merged: [String: [String: Double]] = [:]
        for entry in cachedSQLiteByPath.values {
            mergePaths(entry.pathsByName, into: &merged)
        }
        mergePaths(cachedJSONPathsByName, into: &merged)

        var built: [String: [WorkspaceCandidate]] = [:]
        built.reserveCapacity(merged.count)
        for (displayName, pathMap) in merged {
            let sorted = pathMap
                .map { WorkspaceCandidate(path: $0.key, lastModifiedSec: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.lastModifiedSec != rhs.lastModifiedSec {
                        return lhs.lastModifiedSec > rhs.lastModifiedSec
                    }
                    return lhs.path < rhs.path
                }
            if !sorted.isEmpty {
                built[displayName] = sorted
            }
        }
        cachedCandidatesByName = built
        hasBuiltCandidateIndex = true
        return built
    }

    private func refreshSQLiteCandidatesIfNeeded() -> Bool {
        let existing = AGYLocator.conversationSummariesDBPaths(home: homeDir, envDataDir: envDataDir)
            .compactMap { item in AppFS.dbWalStamp(at: item.path).map { (item.path, $0) } }

        if existing.isEmpty {
            let hadData = !cachedSQLiteByPath.isEmpty
            cachedSQLiteByPath.removeAll()
            cachedSQLiteHealthy = true
            return hadData
        }

        let pathSet = Set(existing.map(\.0))
        let pruned = cachedSQLiteByPath.count != pathSet.count
        if pruned {
            cachedSQLiteByPath = cachedSQLiteByPath.filter { pathSet.contains($0.key) }
        }
        if cachedSQLiteHealthy && !pruned && existing.allSatisfy({ cachedSQLiteByPath[$0.0]?.stamp == $0.1 }) {
            return false
        }

        var changed = pruned
        var allHealthy = true
        for (path, stamp) in existing {
            if cachedSQLiteByPath[path]?.stamp == stamp { continue }
            if let rows = AppSQLite.readConversationSummaries(at: path) {
                var byName: [String: [String: Double]] = [:]
                for row in rows where !row.workspacePath.isEmpty {
                    let modSec = AITitleReader.parseEpochSec(row.lastModifiedRaw) ?? 0
                    recordCandidate(rawPath: row.workspacePath, lastModifiedSec: modSec, into: &byName)
                }
                cachedSQLiteByPath[path] = (stamp, byName)
                changed = true
            } else {
                allHealthy = false
            }
        }
        cachedSQLiteHealthy = allHealthy
        return changed
    }

    private func refreshJSONCandidatesIfNeeded() -> Bool {
        let path = AGYLocator.conversationMetadataJSONPath(home: homeDir)
        guard let st = AppFS.stat(path), !st.isDir else {
            let hadData = cachedJSONStamp.size >= 0 || !cachedJSONPathsByName.isEmpty
            cachedJSONStamp = (0, -1)
            cachedJSONPathsByName.removeAll()
            return hadData
        }
        if st.mtime == cachedJSONStamp.mtime && st.size == cachedJSONStamp.size {
            return false
        }
        guard st.size > 0 else {
            let hadData = !cachedJSONPathsByName.isEmpty
            cachedJSONStamp = (st.mtime, st.size)
            cachedJSONPathsByName.removeAll()
            return hadData
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) != nil else {
            // Keep prior cached map on transient partial write; retry next query.
            return false
        }

        var byName: [String: [String: Double]] = [:]
        for meta in SessionLogic.parseConversationMetadataJSON(data).values where !meta.workspacePaths.isEmpty {
            let rawMod = max(
                meta.updatedAt?.timeIntervalSince1970 ?? 0,
                meta.lastModifiedAt?.timeIntervalSince1970 ?? 0
            )
            let modSec = rawMod.isFinite ? rawMod : 0
            for rawPath in meta.workspacePaths {
                recordCandidate(rawPath: rawPath, lastModifiedSec: modSec, into: &byName)
            }
        }
        cachedJSONStamp = (st.mtime, st.size)
        cachedJSONPathsByName = byName
        return true
    }

    private func recordCandidate(
        rawPath: String,
        lastModifiedSec: Double,
        into map: inout [String: [String: Double]]
    ) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded: String
        if trimmed == "~" {
            expanded = standardizedHomeDir
        } else if trimmed.hasPrefix("~/") {
            expanded = standardizedHomeDir + String(trimmed.dropFirst(1))
        } else {
            expanded = trimmed
        }
        let std = Self.standardizePath(expanded)
        guard !std.isEmpty else { return }
        let displayName = GitOutcomeLogic.resolveWorkspaceDisplayName(std, homeDir: standardizedHomeDir)
        guard !displayName.isEmpty, displayName != "unknown", displayName != "~" else { return }
        let safeMod = lastModifiedSec.isFinite ? lastModifiedSec : 0
        if let prev = map[displayName]?[std], prev >= safeMod { return }
        map[displayName, default: [:]][std] = safeMod
    }

    private func mergePaths(_ source: [String: [String: Double]], into target: inout [String: [String: Double]]) {
        for (name, paths) in source {
            for (path, modSec) in paths {
                if let prev = target[name]?[path], prev >= modSec { continue }
                target[name, default: [:]][path] = modSec
            }
        }
    }

    // MARK: - Git Directory & Stamp Inspection

    private func readGitStamp(repoRoot: String) -> GitStamp? {
        let dotGitPath = (repoRoot as NSString).appendingPathComponent(".git")
        guard let dotGitStat = AppFS.stat(dotGitPath) else { return nil }

        let dotGitFileStamp: FileStamp
        let gitDir: String
        if dotGitStat.isDir {
            dotGitFileStamp = .absent
            guard let resolved = GitOutcomeLogic.resolveGitDirPath(dotGitPath: dotGitPath, dotGitFileContents: nil) else {
                return nil
            }
            gitDir = resolved
        } else {
            dotGitFileStamp = FileStamp(exists: true, mtime: dotGitStat.mtime, size: dotGitStat.size)
            guard let contents = Self.readSmallUTF8File(at: dotGitPath, maxBytes: Self.maxGitPointerFileBytes),
                  let resolved = GitOutcomeLogic.resolveGitDirPath(dotGitPath: dotGitPath, dotGitFileContents: contents),
                  AppFS.isDir(resolved) else {
                return nil
            }
            gitDir = resolved
        }

        let head = FileStamp.read((gitDir as NSString).appendingPathComponent("HEAD"))
        guard head.exists else { return nil }

        let packedRefs = FileStamp.read((gitDir as NSString).appendingPathComponent("packed-refs"))
        let index = FileStamp.read((gitDir as NSString).appendingPathComponent("index"))
        let headLog = FileStamp.read(((gitDir as NSString).appendingPathComponent("logs") as NSString).appendingPathComponent("HEAD"))

        var commonPackedRefs = FileStamp.absent
        var commonHeadLog = FileStamp.absent
        var refsHeadsDir = FileStamp.read(((gitDir as NSString).appendingPathComponent("refs") as NSString).appendingPathComponent("heads"))

        let commonDirFile = (gitDir as NSString).appendingPathComponent("commondir")
        if let rawCommon = Self.readSmallUTF8File(at: commonDirFile, maxBytes: Self.maxGitPointerFileBytes) {
            let firstLine = String(rawCommon.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" })
            if let commonDir = GitOutcomeLogic.resolveGitRelativePath(firstLine, baseDir: gitDir),
               AppFS.isDir(commonDir) {
                commonPackedRefs = FileStamp.read((commonDir as NSString).appendingPathComponent("packed-refs"))
                commonHeadLog = FileStamp.read(((commonDir as NSString).appendingPathComponent("logs") as NSString).appendingPathComponent("HEAD"))
                refsHeadsDir = FileStamp.read(((commonDir as NSString).appendingPathComponent("refs") as NSString).appendingPathComponent("heads"))
            }
        }

        return GitStamp(
            dotGitFile: dotGitFileStamp,
            head: head,
            packedRefs: packedRefs,
            index: index,
            headLog: headLog,
            commonPackedRefs: commonPackedRefs,
            commonHeadLog: commonHeadLog,
            refsHeadsDir: refsHeadsDir
        )
    }

    private static func readSmallUTF8File(at path: String, maxBytes: Int64) -> String? {
        guard let st = AppFS.stat(path), !st.isDir, st.size > 0, st.size <= maxBytes,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Int(st.size)), !data.isEmpty else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func standardizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let std = (trimmed as NSString).standardizingPath
        return (std.count > 1 && std.hasSuffix("/")) ? String(std.dropLast()) : std
    }
}
