import CryptoKit
import Foundation
import SQLite3

/// App version, single-sourced from Info.plist (CFBundleShortVersionString).
let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "3.1.0"

typealias QuotaError = CoreQuotaError

enum QuotaFetchResult {
    case success(OAuthUsage)
    case fallbackWithNotice(OAuthUsage, error: CoreQuotaError, retryAt: Date?)
    case noToken, unauthorized, rateLimited, networkFailure, decodeFailure
}

// MARK: - Antigravity Local Auth & State Discovery

private struct DesktopCachedState {
    let userStatus: AGYDecodedUserStatus?
    let modelCredits: Int?
    let accessToken: String?
}

private enum AGYStateStore {
    private static let envKeys = ["AGY_ACCESS_TOKEN", "CLOUDCODE_ACCESS_TOKEN", "GOOGLE_OAUTH_ACCESS_TOKEN"]
    private static let unifiedOAuthTokenStateKey = "antigravityUnifiedStateSync.oauthToken"
    private static let logLock = NSLock()
    private static var logCache: [String: (mtime: Double, size: Int64, email: String?, tier: String?)] = [:]

    static func envAccessToken() -> String? {
        let env = ProcessInfo.processInfo.environment
        return envKeys.lazy.compactMap { env[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
    }

    static func candidateStateDBPaths(home: String = NSHomeDirectory()) -> [String] {
        AGYLocator.candidateStateVSCDBPaths(home: home).compactMap { p in AppFS.stat(p).map { (p, $0.mtime) } }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    static func resolveAGYBinary(home: String = NSHomeDirectory()) -> String? {
        AGYLocator.candidateAGYBinaryPaths(home: home, envPath: ProcessInfo.processInfo.environment["PATH"]).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func probePresenceFast(home: String = NSHomeDirectory()) -> Bool {
        envAccessToken() != nil || !candidateStateDBPaths(home: home).isEmpty
            || (try? FileManager.default.contentsOfDirectory(atPath: AGYLocator.cliLogDir(home: home)))?.contains { $0.hasPrefix("cli-") && $0.hasSuffix(".log") } == true
            || AppFS.stat(AGYLocator.conversationSummariesDBPath(home: home)) != nil || resolveAGYBinary(home: home) != nil
    }

    static func readCachedDesktopState(home: String = NSHomeDirectory(), now: Date = Date()) -> DesktopCachedState {
        var bestStatus: AGYDecodedUserStatus?, bestCredits: Int?, authStatusToken: String?, unifiedSyncToken: String?
        let sql = "SELECT key, value FROM ItemTable WHERE key IN ('\(AGYLocator.userStatusStateKey)', '\(AGYLocator.modelCreditsStateKey)', 'antigravityAuthStatus', '\(unifiedOAuthTokenStateKey)')"
        for dbPath in candidateStateDBPaths(home: home) {
            let modDate = AppFS.dbWalStamp(at: dbPath).map { Date(timeIntervalSince1970: $0.activityMtime) }
            let _: Void? = AppSQLite.withReadOnly(at: dbPath) { db in
                _ = AppSQLite.stepEach(db, sql: sql) { s in
                    guard let bytes = AppSQLite.bytes(s, 1) else { return }
                    let val = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !val.isEmpty else { return }
                    switch AppSQLite.text(s, 0) {
                    case AGYLocator.userStatusStateKey:
                        if let d = AGYQuotaParser.parseUserStatusValue(val), bestStatus == nil || (bestStatus?.buckets.isEmpty == true && !d.buckets.isEmpty) { bestStatus = d }
                    case AGYLocator.modelCreditsStateKey:
                        if bestCredits == nil { bestCredits = AGYQuotaParser.parseModelCreditsValue(val) }
                    case "antigravityAuthStatus":
                        if authStatusToken == nil { authStatusToken = AGYQuotaParser.extractDesktopOAuthAccessToken(from: val, fileModifiedAt: modDate, now: now) }
                    case unifiedOAuthTokenStateKey:
                        if unifiedSyncToken == nil { unifiedSyncToken = AGYQuotaParser.extractUnifiedStateSyncAccessToken(val, fileModifiedAt: modDate, now: now) }
                    default: break
                    }
                }
            }
            if bestStatus?.buckets.isEmpty == false { break }
        }
        return DesktopCachedState(userStatus: bestStatus, modelCredits: bestCredits, accessToken: authStatusToken ?? unifiedSyncToken)
    }

    static func readCLILogAccountInfo(home: String = NSHomeDirectory()) -> (email: String?, tier: String?) {
        let dir = AGYLocator.cliLogDir(home: home)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return (nil, nil) }
        let logs = names.filter { $0.hasPrefix("cli-") && $0.hasSuffix(".log") }.compactMap { name -> (String, String, AppFS.Stat)? in
            let p = (dir as NSString).appendingPathComponent(name)
            return AppFS.stat(p).map { (p, name, $0) }
        }.sorted { $0.2.mtime != $1.2.mtime ? $0.2.mtime > $1.2.mtime : $0.1 > $1.1 }

        var email: String?, tier: String?
        for (path, _, st) in logs.prefix(5) {
            let parsed: (email: String?, tier: String?) = autoreleasepool {
                if let hit = logLock.withLock({ logCache[path] }), hit.mtime == st.mtime, hit.size == st.size {
                    return (hit.email, hit.tier)
                } else if let ht = AppFS.readHeadTailData(at: path, headBytes: 256 * 1024, tailBytes: 256 * 1024) {
                    let head = String(decoding: ht.head, as: UTF8.self)
                    let p = AGYQuotaParser.parseCLILogAccountInfo(ht.size <= 512 * 1024 ? head : head + "\n" + String(decoding: ht.tail, as: UTF8.self))
                    logLock.withLock {
                        if logCache.count > 16 { logCache.removeAll(keepingCapacity: true) }
                        logCache[path] = (st.mtime, st.size, p.email, p.tier)
                    }
                    return p
                }
                return (nil, nil)
            }
            if email == nil, let e = parsed.email, !e.isEmpty { email = e }
            if tier == nil, let t = parsed.tier, !t.isEmpty { tier = t }
            if email != nil && tier != nil { break }
        }
        return (email, tier)
    }

    static func resolveAccessibleOAuthToken(cachedToken: String?, home: String = NSHomeDirectory()) -> String? {
        if let env = envAccessToken() { return env }
        if let t = cachedToken, !t.isEmpty { return t }
        for path in AGYLocator.oauthCredsPaths(home: home) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let exp = json["expiry_date"] as? Double, exp > 10_000_000_000, Date().timeIntervalSince1970 * 1000 >= exp - 30_000 { continue }
            if let tok = (json["access_token"] as? String) ?? (json["accessToken"] as? String), !tok.isEmpty { return tok }
        }
        return nil
    }

    private static func cliEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        return env
    }

    static func probeAGYModelsAvailable(home: String = NSHomeDirectory()) -> Bool {
        guard let bin = resolveAGYBinary(home: home),
              let res = ProcessRunner.run(bin, ["models"], timeout: 6.0, environment: cliEnv()) else { return false }
        return res.status == 0 && res.output.contains("gemini")
    }

    enum CLIUsageFetchResult { case data(Data), timedOut, unavailable }

    static func fetchCLIUsageJSON(home: String = NSHomeDirectory()) -> CLIUsageFetchResult {
        guard let bin = resolveAGYBinary(home: home),
              let res = ProcessRunner.runDetailed(bin, ["-p", "/usage", "--output-format", "json", "--print-timeout", "20s"], timeout: 24.0, environment: cliEnv()) else { return .unavailable }
        if res.timedOut { return .timedOut }
        return (res.status == 0 && !res.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? .data(Data(res.output.utf8)) : .unavailable
    }

    static func resolveLiveAuth(cachedDesktopToken: String?, now: Date = Date(), home: String = NSHomeDirectory()) -> (token: String?, email: String?, hadExpiredAuth: Bool) {
        if let env = envAccessToken() { return (env, nil, false) }
        if let res = ProcessRunner.run("/usr/bin/security", ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"], timeout: 4.0),
           res.status == 0, let kc = AGYQuotaParser.parseGoKeyringAuthPayload(res.output) {
            if let tok = kc.accessToken, !tok.isEmpty, (kc.expiry.map { $0 > now.addingTimeInterval(30) } ?? true) { return (tok, kc.email, false) }
            if let fb = resolveAccessibleOAuthToken(cachedToken: cachedDesktopToken, home: home) { return (fb, kc.email, false) }
            return (nil, kc.email, true)
        }
        return (resolveAccessibleOAuthToken(cachedToken: cachedDesktopToken, home: home), nil, false)
    }
}

// MARK: - Codex Read-Only Local Quota Store

private enum CodexQuotaStore {
    private static let maxRecentFiles = 16
    private static let tailReadBytes = 128 * 1024

    private static var envCodexHome: String? {
        ProcessInfo.processInfo.environment["CODEX_HOME"]
    }

    static func newestSessionJSONLFiles(home: String = NSHomeDirectory(), limit: Int = maxRecentFiles) -> [(path: String, mtime: Double)] {
        let root = AGYLocator.codexSessionsDir(home: home, envCodexHome: envCodexHome)
        guard AppFS.isDir(root) else { return [] }
        let fm = FileManager.default
        var collected: [(path: String, mtime: Double)] = []
        collected.reserveCapacity(64)

        func collect(in dir: String, depth: Int) {
            guard depth <= 4, let entries = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in entries where !name.hasPrefix(".") {
                let full = (dir as NSString).appendingPathComponent(name)
                if name.hasSuffix(".jsonl") {
                    if let st = AppFS.stat(full), !st.isDir, st.size > 0 {
                        collected.append((full, st.mtime))
                    }
                } else if depth < 4, AppFS.isDir(full) {
                    collect(in: full, depth: depth + 1)
                }
            }
        }
        collect(in: root, depth: 0)
        collected.sort { a, b in
            a.mtime != b.mtime ? a.mtime > b.mtime : a.path > b.path
        }
        return Array(collected.prefix(max(1, limit)))
    }

    static func probePresenceFast(home: String = NSHomeDirectory()) -> Bool {
        let authPath = AGYLocator.codexAuthPath(home: home, envCodexHome: envCodexHome)
        if let data = try? Data(contentsOf: URL(fileURLWithPath: authPath)),
           CodexQuotaParser.parseAuthJSON(data).hasAuth {
            return true
        }
        for file in newestSessionJSONLFiles(home: home, limit: maxRecentFiles) {
            let hasLimits = autoreleasepool {
                guard let ht = AppFS.readHeadTailData(at: file.path, headBytes: 0, tailBytes: tailReadBytes) else { return false }
                return !CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: ht.tail).isEmpty
            }
            if hasLimits { return true }
        }
        return false
    }

    static func fetchLocalQuota(home: String = NSHomeDirectory(), now: Date = Date()) -> QuotaFetchResult {
        let authPath = AGYLocator.codexAuthPath(home: home, envCodexHome: envCodexHome)
        let auth: (planTier: String?, email: String?, hasAuth: Bool) = {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: authPath)) else { return (nil, nil, false) }
            return CodexQuotaParser.parseAuthJSON(data)
        }()

        var mergedLimits: [String: CodexRateLimitEntry] = [:]
        for file in newestSessionJSONLFiles(home: home, limit: maxRecentFiles) {
            autoreleasepool {
                guard let ht = AppFS.readHeadTailData(at: file.path, headBytes: 0, tailBytes: tailReadBytes) else { return }
                let found = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: ht.tail)
                if !found.isEmpty {
                    mergedLimits = CodexQuotaParser.mergeRateLimits(mergedLimits, with: found, incomingFallbackTimestamp: file.mtime)
                }
            }
        }

        guard let usage = CodexQuotaParser.buildCodexQuotaUsage(
            rateLimits: mergedLimits,
            authPlanTier: auth.planTier,
            authEmail: auth.email,
            hasAuth: auth.hasAuth,
            now: now
        ) else {
            return .noToken
        }

        let fiveHourISO = usage.fiveHour.resetsAtEpoch.flatMap { OAuthUsage.formatISO(Date(timeIntervalSince1970: $0)) }
        let scopedItems: [OAuthUsageLimit] = usage.scopedLimits.map { lim in
            let resetISO = lim.resetsAtEpoch.flatMap { OAuthUsage.formatISO(Date(timeIntervalSince1970: $0)) }
            return OAuthUsageLimit(
                kind: lim.isWeekly ? "weekly_scoped" : "session_scoped",
                group: lim.isWeekly ? "weekly" : "session",
                percent: lim.usedPercent,
                resets_at: resetISO,
                scope: OAuthLimitScope(model: OAuthLimitModel(id: lim.id, display_name: lim.displayName)),
                is_active: true
            )
        }
        let snapshot = OAuthUsage(
            five_hour: OAuthUsageWindow(
                utilization: usage.fiveHour.utilization,
                resets_at: fiveHourISO,
                label: usage.hasFiveHour ? (usage.fiveHour.label ?? "Codex · 5h") : nil
            ),
            seven_day: OAuthUsageWindow(utilization: 0, resets_at: nil, label: nil),
            limits: scopedItems.isEmpty ? nil : OAuthLimitList(items: scopedItems),
            accountEmail: usage.accountEmail,
            planTier: usage.planTier,
            promptCredits: usage.promptCredits,
            isOfflineCached: false
        )
        return .success(snapshot)
    }
}

// MARK: - Claude Code Strictly Read-Only Credential Store

private enum ClaudeCredentialStore {
    struct Credentials {
        let accessToken: String
        let expiresAtMs: Double?
        let subscriptionType: String?
    }

    private static var envConfigDir: String? {
        ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
    }

    private static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Attributes-only Keychain lookup (NO `-w`): never triggers a password prompt.
    static func resolveKeychainService(home: String = NSHomeDirectory()) -> String? {
        let services = CredentialLocator.candidateServices(envConfigDir: envConfigDir, home: home, sha256Hex: sha256Hex)
        let found: [(service: String, modDate: String?)] = services.compactMap { service in
            guard let res = ProcessRunner.run("/usr/bin/security", ["find-generic-password", "-s", service], timeout: 3.0),
                  res.status == 0 else { return nil }
            return (service, CredentialLocator.parseModDate(res.output))
        }
        return CredentialLocator.pickNewest(found)
    }

    static func probePresenceFast(home: String = NSHomeDirectory()) -> Bool {
        if let env = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return true
        }
        for path in CredentialLocator.candidateCredentialFiles(envConfigDir: envConfigDir, home: home) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               ClaudeQuotaParser.parseCredentialsJSON(data) != nil {
                return true
            }
        }
        return resolveKeychainService(home: home) != nil
    }

    /// Strictly read-only credential read (env -> plaintext file -> Keychain `-w`). Never refreshes or writes back.
    static func loadCredentials(home: String = NSHomeDirectory()) -> Credentials? {
        if let env = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return Credentials(accessToken: env, expiresAtMs: nil, subscriptionType: nil)
        }
        for path in CredentialLocator.candidateCredentialFiles(envConfigDir: envConfigDir, home: home) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let parsed = ClaudeQuotaParser.parseCredentialsJSON(data) {
                return Credentials(accessToken: parsed.accessToken, expiresAtMs: parsed.expiresAtMs, subscriptionType: parsed.subscriptionType)
            }
        }
        if let service = resolveKeychainService(home: home),
           let res = ProcessRunner.run("/usr/bin/security", ["find-generic-password", "-s", service, "-w"], timeout: 4.0),
           res.status == 0,
           let decoded = KeychainCodec.decodeSecurityValue(res.output)?.data(using: .utf8),
           let parsed = ClaudeQuotaParser.parseCredentialsJSON(decoded) {
            return Credentials(accessToken: parsed.accessToken, expiresAtMs: parsed.expiresAtMs, subscriptionType: parsed.subscriptionType)
        }
        return nil
    }
}

// MARK: - Quota & AI Credits Service

final class SubscriptionQuotaService {
    static let shared = SubscriptionQuotaService()
    private static let ephemeralSession = URLSession(configuration: .ephemeral)
    private static let rfc1123Lock = NSLock()
    private static let rfc1123Fmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return f
    }()
    private static let userAgent: String = {
        #if arch(arm64)
        return "antigravity/hub/2.24.0 (aidev_client; os_type=darwin; arch=arm64; cl=963137146)"
        #else
        return "antigravity/hub/2.24.0 (aidev_client; os_type=darwin; arch=amd64; cl=963137146)"
        #endif
    }()

    private let quotaSummaryURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!
    private let availableModelsURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:fetchAvailableModels")!
    private let loadCodeAssistURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    private let anthropicUsageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private let ttl: TimeInterval = 60
    private let codexTTL: TimeInterval = 30
    private let claudeTTL: TimeInterval = 300
    private var cached: (quota: OAuthUsage, at: Date, liveError: CoreQuotaError?, retryAt: Date?)?
    private var codexCached: (quota: OAuthUsage, at: Date)?
    private var claudeCached: (quota: OAuthUsage, at: Date)?
    private var cooldown = QuotaCooldownState()
    private var claudeCooldown = QuotaCooldownState()
    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.quota.work", qos: .utility)
    private let probeQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.quota.probe", qos: .utility, attributes: .concurrent)
    private var fetchGate = QuotaFetchGate()
    private var activeCompletions: [(QuotaFetchResult) -> Void] = []
    private var queuedForcedCompletions: [(QuotaFetchResult) -> Void] = []
    private var codexFetchGate = QuotaFetchGate()
    private var codexActiveCompletions: [(QuotaFetchResult) -> Void] = []
    private var codexQueuedForcedCompletions: [(QuotaFetchResult) -> Void] = []
    private var claudeFetchGate = QuotaFetchGate()
    private var claudeActiveCompletions: [(QuotaFetchResult) -> Void] = []
    private var claudeQueuedForcedCompletions: [(QuotaFetchResult) -> Void] = []
    private var tokenPresence = TokenPresenceProbeState(ttl: 60)
    private var codexPresence = TokenPresenceProbeState(ttl: 60)
    private var claudePresence = TokenPresenceProbeState(ttl: 60)
    private let tokenPresenceLock = NSLock()

    private struct FetchMeta {
        let desktop: DesktopCachedState
        let email, rawTier: String?
        let promptCredits, flowCredits, flexCredits: Int?
        let now: Date
    }

    var hasOAuthToken: Bool {
        let (action, gen) = tokenPresenceLock.withLock { (tokenPresence.evaluate(now: Date()), tokenPresence.generation) }
        switch action {
        case .returnCached(let v): return v
        case .returnCachedAndRevalidate(let v):
            probeQueue.async { [weak self] in
                guard let self = self else { return }
                let refreshed = AGYStateStore.probePresenceFast()
                _ = self.tokenPresenceLock.withLock { self.tokenPresence.recordRevalidatedResult(refreshed, generation: gen, at: Date()) }
            }
            return v
        case .probeSynchronously: return probeTokenPresenceNow()
        }
    }

    @discardableResult
    func probeTokenPresenceNow() -> Bool {
        let v = AGYStateStore.probePresenceFast()
        tokenPresenceLock.withLock { tokenPresence.recordResult(v, at: Date()) }
        return v
    }

    var lastSuccessAt: Date? { lock.withLock { cached?.at } }
    var rateLimitCooldownUntil: Date? { lock.withLock { cooldown.activeDeadline() } }

    func hasQuotaCredential(for source: AgentSource) -> Bool {
        switch source {
        case .antigravity: return hasOAuthToken
        case .codex:
            let (action, gen) = tokenPresenceLock.withLock { (codexPresence.evaluate(now: Date()), codexPresence.generation) }
            switch action {
            case .returnCached(let v): return v
            case .returnCachedAndRevalidate(let v):
                probeQueue.async { [weak self] in
                    guard let self = self else { return }
                    let refreshed = CodexQuotaStore.probePresenceFast()
                    _ = self.tokenPresenceLock.withLock { self.codexPresence.recordRevalidatedResult(refreshed, generation: gen, at: Date()) }
                }
                return v
            case .probeSynchronously: return probeQuotaCredentialNow(for: .codex)
            }
        case .claudeCode:
            let (action, gen) = tokenPresenceLock.withLock { (claudePresence.evaluate(now: Date()), claudePresence.generation) }
            switch action {
            case .returnCached(let v): return v
            case .returnCachedAndRevalidate(let v):
                probeQueue.async { [weak self] in
                    guard let self = self else { return }
                    let refreshed = ClaudeCredentialStore.probePresenceFast()
                    _ = self.tokenPresenceLock.withLock { self.claudePresence.recordRevalidatedResult(refreshed, generation: gen, at: Date()) }
                }
                return v
            case .probeSynchronously: return probeQuotaCredentialNow(for: .claudeCode)
            }
        }
    }

    @discardableResult
    func probeQuotaCredentialNow(for source: AgentSource) -> Bool {
        switch source {
        case .antigravity: return probeTokenPresenceNow()
        case .codex:
            let v = CodexQuotaStore.probePresenceFast()
            tokenPresenceLock.withLock { codexPresence.recordResult(v, at: Date()) }
            return v
        case .claudeCode:
            let v = ClaudeCredentialStore.probePresenceFast()
            tokenPresenceLock.withLock { claudePresence.recordResult(v, at: Date()) }
            return v
        }
    }

    func lastSuccessAt(for source: AgentSource) -> Date? {
        switch source {
        case .antigravity: return lastSuccessAt
        case .codex:       return lock.withLock { codexCached?.at }
        case .claudeCode:  return lock.withLock { claudeCached?.at }
        }
    }

    func rateLimitCooldownUntil(for source: AgentSource) -> Date? {
        switch source {
        case .antigravity: return rateLimitCooldownUntil
        case .codex:       return nil
        case .claudeCode:  return lock.withLock { claudeCooldown.activeDeadline() }
        }
    }

    func fetch(source: AgentSource, forceRefresh: Bool = false, completion: @escaping (QuotaFetchResult) -> Void) {
        switch source {
        case .antigravity:
            fetch(forceRefresh: forceRefresh, completion: completion)
        case .codex:
            fetchCodex(forceRefresh: forceRefresh, completion: completion)
        case .claudeCode:
            fetchClaude(forceRefresh: forceRefresh, completion: completion)
        }
    }

    private func fetchCodex(forceRefresh: Bool, completion: @escaping (QuotaFetchResult) -> Void) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            let cachedTuple = self.lock.withLock { self.codexCached }
            switch self.codexFetchGate.request(force: forceRefresh, cacheTimestamp: cachedTuple?.at, ttl: self.codexTTL, cooldownDeadline: nil, now: now) {
            case .serveCache:
                if let c = cachedTuple { DispatchQueue.main.async { completion(.success(c.quota)) } }
            case .serveCooldown:
                DispatchQueue.main.async { completion(.rateLimited) }
            case .startNetworkFetch:
                self.codexActiveCompletions.append(completion)
                self.startCodexFetch()
            case .coalesceIntoInFlight:
                if forceRefresh && !self.codexFetchGate.currentForce { self.codexQueuedForcedCompletions.append(completion) }
                else { self.codexActiveCompletions.append(completion) }
            }
        }
    }

    private func startCodexFetch() {
        probeQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            let result = CodexQuotaStore.fetchLocalQuota(now: now)
            if case .success(let snap) = result {
                self.lock.withLock { self.codexCached = (snap, now) }
                self.tokenPresenceLock.withLock { self.codexPresence.recordResult(true, at: now) }
            } else if case .noToken = result {
                self.lock.withLock { self.codexCached = nil }
                self.tokenPresenceLock.withLock { self.codexPresence.recordResult(false, at: now) }
            }
            self.finishCodexFetch(result)
        }
    }

    private func finishCodexFetch(_ result: QuotaFetchResult) {
        workQueue.async {
            let completions = self.codexActiveCompletions
            self.codexActiveCompletions = []
            let runFollowUp = self.codexFetchGate.complete()
            DispatchQueue.main.async { completions.forEach { $0(result) } }

            let extra = self.codexQueuedForcedCompletions
            self.codexQueuedForcedCompletions = []
            if runFollowUp {
                self.codexActiveCompletions = extra
                self.startCodexFetch()
            } else if !extra.isEmpty {
                DispatchQueue.main.async { extra.forEach { $0(result) } }
            }
        }
    }

    private func fetchClaude(forceRefresh: Bool, completion: @escaping (QuotaFetchResult) -> Void) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            let (cachedTuple, until) = self.lock.withLock { (self.claudeCached, self.claudeCooldown.activeDeadline(at: now)) }
            switch self.claudeFetchGate.request(force: forceRefresh, cacheTimestamp: cachedTuple?.at, ttl: self.claudeTTL, cooldownDeadline: until, now: now) {
            case .serveCache:
                if let c = cachedTuple { DispatchQueue.main.async { completion(.success(c.quota)) } }
            case .serveCooldown:
                DispatchQueue.main.async { completion(.rateLimited) }
            case .startNetworkFetch:
                self.claudeActiveCompletions.append(completion)
                self.startClaudeFetch()
            case .coalesceIntoInFlight:
                if forceRefresh && !self.claudeFetchGate.currentForce { self.claudeQueuedForcedCompletions.append(completion) }
                else { self.claudeActiveCompletions.append(completion) }
            }
        }
    }

    private func startClaudeFetch() {
        probeQueue.async { [weak self] in
            guard let self = self else { return }
            guard let creds = ClaudeCredentialStore.loadCredentials() else {
                self.tokenPresenceLock.withLock { self.claudePresence.recordResult(false, at: Date()) }
                self.finishClaudeFetch(.noToken)
                return
            }
            let now = Date()
            if let expMs = creds.expiresAtMs, now.timeIntervalSince1970 * 1000.0 >= expMs {
                self.finishClaudeFetch(.unauthorized)
                return
            }
            guard self.anthropicUsageURL.scheme == "https" else {
                self.finishClaudeFetch(.networkFailure)
                return
            }
            var req = URLRequest(url: self.anthropicUsageURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 8
            req.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("AGYMonitor/\(appVersion)", forHTTPHeaderField: "User-Agent")

            Self.ephemeralSession.dataTask(with: req) { [weak self] data, resp, _ in
                guard let self = self else { return }
                let http = resp as? HTTPURLResponse
                let status = http?.statusCode ?? -1
                switch status {
                case 200:
                    let tier = ClaudeQuotaParser.formatSubscriptionTier(creds.subscriptionType)
                    guard let data, let parsed = ClaudeQuotaParser.parseAnthropicUsageJSON(data, planTier: tier) else {
                        self.finishClaudeFetch(.decodeFailure)
                        return
                    }
                    let snap = Self.buildClaudeQuotaSnapshot(parsed: parsed, planTier: tier)
                    let fetchedAt = Date()
                    self.lock.withLock {
                        self.claudeCached = (snap, fetchedAt)
                        self.claudeCooldown.recordLiveSuccess()
                    }
                    self.tokenPresenceLock.withLock { self.claudePresence.recordResult(true, at: fetchedAt) }
                    self.finishClaudeFetch(.success(snap))
                case 401, 403:
                    self.finishClaudeFetch(.unauthorized)
                case 429:
                    let dl = Self.retryDeadline(from: http, default: 60)
                    self.lock.withLock { self.claudeCooldown.recordRateLimit(until: dl) }
                    self.finishClaudeFetch(.rateLimited)
                default:
                    self.finishClaudeFetch(.networkFailure)
                }
            }.resume()
        }
    }

    private func finishClaudeFetch(_ result: QuotaFetchResult) {
        workQueue.async {
            let completions = self.claudeActiveCompletions
            self.claudeActiveCompletions = []
            let runFollowUp = self.claudeFetchGate.complete()
            DispatchQueue.main.async { completions.forEach { $0(result) } }

            let extra = self.claudeQueuedForcedCompletions
            self.claudeQueuedForcedCompletions = []
            if runFollowUp {
                let until = self.lock.withLock { self.claudeCooldown.activeDeadline(at: Date()) }
                if until != nil {
                    self.claudeFetchGate.reset()
                    DispatchQueue.main.async { extra.forEach { $0(.rateLimited) } }
                } else {
                    self.claudeActiveCompletions = extra
                    self.startClaudeFetch()
                }
            } else if !extra.isEmpty {
                DispatchQueue.main.async { extra.forEach { $0(result) } }
            }
        }
    }

    private static func buildClaudeQuotaSnapshot(
        parsed: (
            fiveHour: (utilization: Double, resetsAt: String?),
            sevenDay: (utilization: Double, resetsAt: String?),
            sonnet7d: (utilization: Double, resetsAt: String?)?,
            scopedLimits: [(id: String, name: String, percent: Double, resetsAt: String?)],
            extraUsage: (enabled: Bool, usedCredits: Double?, monthlyLimit: Double?)?
        ),
        planTier: String?
    ) -> OAuthUsage {
        var limitItems: [OAuthUsageLimit] = [
            OAuthUsageLimit(
                kind: "weekly_all",
                group: "weekly",
                percent: parsed.sevenDay.utilization,
                resets_at: parsed.sevenDay.resetsAt,
                scope: OAuthLimitScope(model: OAuthLimitModel(id: "claude_partner_weekly", display_name: "Claude")),
                is_active: true
            ),
        ]
        for lim in parsed.scopedLimits where lim.id != "claude_partner_weekly" {
            limitItems.append(OAuthUsageLimit(
                kind: "weekly_scoped",
                group: "weekly",
                percent: lim.percent,
                resets_at: lim.resetsAt,
                scope: OAuthLimitScope(model: OAuthLimitModel(id: lim.id, display_name: lim.name)),
                is_active: true
            ))
        }
        return OAuthUsage(
            five_hour: OAuthUsageWindow(
                utilization: parsed.fiveHour.utilization,
                resets_at: parsed.fiveHour.resetsAt,
                label: "Claude · 5h"
            ),
            seven_day: OAuthUsageWindow(
                utilization: parsed.sevenDay.utilization,
                resets_at: parsed.sevenDay.resetsAt,
                label: nil
            ),
            extra_usage: parsed.extraUsage.map {
                OAuthExtraUsage(is_enabled: $0.enabled, used_credits: $0.usedCredits, monthly_limit: $0.monthlyLimit)
            },
            seven_day_sonnet: parsed.sonnet7d.map {
                OAuthUsageWindow(utilization: $0.utilization, resets_at: $0.resetsAt, label: "Sonnet · 7d")
            },
            limits: OAuthLimitList(items: limitItems),
            accountEmail: nil,
            planTier: planTier,
            isOfflineCached: false
        )
    }

    private func startFetch(force: Bool) {
        probeQueue.async { [weak self] in self?.performAGYFetch(forceRefresh: force) { self?.finishFetch($0) } }
    }

    func fetch(forceRefresh: Bool = false, completion: @escaping (QuotaFetchResult) -> Void) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            let (cachedTuple, until) = self.lock.withLock { (self.cached, self.cooldown.activeDeadline(at: now)) }
            switch self.fetchGate.request(force: forceRefresh, cacheTimestamp: cachedTuple?.at, ttl: self.ttl, cooldownDeadline: until, now: now) {
            case .serveCache:
                if let c = cachedTuple {
                    let r: QuotaFetchResult = c.liveError.map { .fallbackWithNotice(c.quota, error: $0, retryAt: c.retryAt) } ?? .success(c.quota)
                    DispatchQueue.main.async { completion(r) }
                }
            case .serveCooldown(let dl):
                let r: QuotaFetchResult = cachedTuple.map { .fallbackWithNotice($0.quota, error: .rateLimited, retryAt: dl) } ?? .rateLimited
                DispatchQueue.main.async { completion(r) }
            case .startNetworkFetch(let effForce):
                self.activeCompletions.append(completion)
                self.startFetch(force: effForce)
            case .coalesceIntoInFlight:
                if forceRefresh && !self.fetchGate.currentForce { self.queuedForcedCompletions.append(completion) }
                else { self.activeCompletions.append(completion) }
            }
        }
    }

    private func finishFetch(_ result: QuotaFetchResult) {
        workQueue.async {
            let completions = self.activeCompletions
            self.activeCompletions = []
            let runFollowUp = self.fetchGate.complete()
            DispatchQueue.main.async { completions.forEach { $0(result) } }

            let extra = self.queuedForcedCompletions
            self.queuedForcedCompletions = []
            if runFollowUp {
                let (cachedTuple, until) = self.lock.withLock { (self.cached, self.cooldown.activeDeadline(at: Date())) }
                if let dl = until {
                    self.fetchGate.reset()
                    let fb: QuotaFetchResult = cachedTuple.map { .fallbackWithNotice($0.quota, error: .rateLimited, retryAt: dl) } ?? .rateLimited
                    DispatchQueue.main.async { extra.forEach { $0(fb) } }
                } else {
                    self.activeCompletions = extra
                    self.startFetch(force: true)
                }
            } else if !extra.isEmpty {
                DispatchQueue.main.async { extra.forEach { $0(result) } }
            }
        }
    }

    // MARK: - Multi-Source Pipeline

    private func completeLiveSuccess(buckets: [AGYModelQuotaBucket], tier: String?, meta: FetchMeta, completion: (QuotaFetchResult) -> Void) {
        let snap = Self.buildQuotaSnapshot(
            buckets: buckets, email: meta.email, rawTier: Self.nonEmpty(tier) ?? meta.rawTier,
            promptCredits: meta.promptCredits, flowCredits: meta.flowCredits, flexCredits: meta.flexCredits, isOfflineCached: false, now: meta.now
        )
        storeCache(snap, liveError: nil, retryAt: nil, isLive: true)
        completion(.success(snap))
    }

    private func performAGYFetch(forceRefresh: Bool, completion: @escaping (QuotaFetchResult) -> Void) {
        let now = Date(), desktop = AGYStateStore.readCachedDesktopState(now: now), cliAccount = AGYStateStore.readCLILogAccountInfo()
        let auth = AGYStateStore.resolveLiveAuth(cachedDesktopToken: desktop.accessToken, now: now)
        let meta = FetchMeta(
            desktop: desktop,
            email: Self.nonEmpty(auth.email) ?? Self.nonEmpty(cliAccount.email) ?? Self.nonEmpty(desktop.userStatus?.email),
            rawTier: Self.nonEmpty(cliAccount.tier) ?? Self.nonEmpty(desktop.userStatus?.planName),
            promptCredits: desktop.userStatus?.promptCredits ?? desktop.modelCredits,
            flowCredits: desktop.userStatus?.flowCredits, flexCredits: desktop.userStatus?.flexCredits, now: now
        )
        guard let token = auth.token else {
            completeViaCLIFallback(meta: meta, err: auth.hadExpiredAuth ? .unauthorized : nil, allowLocalProbe: !auth.hadExpiredAuth && (forceRefresh || desktop.userStatus == nil), completion: completion)
            return
        }
        fetchLiveCloudCodeQuota(bearerToken: token) { [weak self] outcome in
            self?.probeQueue.async {
                guard let self = self else { return }
                switch outcome {
                case .live(let buckets, let tier):
                    self.completeLiveSuccess(buckets: buckets, tier: tier, meta: meta, completion: completion)
                case .rateLimited(let dl):
                    self.lock.withLock { self.cooldown.recordRateLimit(until: dl) }
                    self.completeWithLocalFallback(meta: meta, allowCLIProbe: forceRefresh, liveError: .rateLimited, retryAt: dl, completion: completion)
                case .unauthorized:
                    self.completeViaCLIFallback(meta: meta, err: .unauthorized, allowLocalProbe: false, completion: completion)
                case .decodeFailure:
                    self.completeWithLocalFallback(meta: meta, allowCLIProbe: forceRefresh, liveError: .decodeFailure, retryAt: nil, completion: completion)
                case .networkFailure:
                    self.completeWithLocalFallback(meta: meta, allowCLIProbe: forceRefresh, liveError: .networkFailure, retryAt: nil, completion: completion)
                }
            }
        }
    }

    private func completeViaCLIFallback(meta: FetchMeta, err: CoreQuotaError?, allowLocalProbe: Bool, completion: @escaping (QuotaFetchResult) -> Void) {
        switch AGYStateStore.fetchCLIUsageJSON() {
        case .data(let cliData):
            let buckets = AGYQuotaParser.parseCLIUsageJSON(cliData)
            if !buckets.isEmpty { completeLiveSuccess(buckets: buckets, tier: nil, meta: meta, completion: completion) }
            else { completeWithLocalFallback(meta: meta, allowCLIProbe: allowLocalProbe, liveError: err, retryAt: nil, completion: completion) }
        case .timedOut:
            completeWithLocalFallback(meta: meta, allowCLIProbe: false, liveError: .networkFailure, retryAt: nil, completion: completion)
        case .unavailable:
            completeWithLocalFallback(meta: meta, allowCLIProbe: allowLocalProbe, liveError: err, retryAt: nil, completion: completion)
        }
    }

    private func completeWithLocalFallback(meta: FetchMeta, allowCLIProbe: Bool, liveError: CoreQuotaError?, retryAt: Date?, completion: @escaping (QuotaFetchResult) -> Void) {
        let buckets = (meta.desktop.userStatus?.buckets ?? []).map { b -> AGYModelQuotaBucket in
            (b.resetAt.map { $0 <= meta.now } == true) ? AGYModelQuotaBucket(id: b.id, title: b.title, remainingFraction: 1.0, resetAt: nil, modelClasses: b.modelClasses) : b
        }
        let hasLocal = !buckets.isEmpty || meta.email != nil || meta.rawTier != nil
            || meta.promptCredits != nil || meta.flowCredits != nil || meta.flexCredits != nil
            || (allowCLIProbe && AGYStateStore.probeAGYModelsAvailable())

        if hasLocal {
            let snap = Self.buildQuotaSnapshot(
                buckets: buckets, email: meta.email, rawTier: meta.rawTier,
                promptCredits: meta.promptCredits, flowCredits: meta.flowCredits, flexCredits: meta.flexCredits, isOfflineCached: true, now: meta.now
            )
            storeCache(snap, liveError: liveError, retryAt: retryAt, isLive: false)
            completion(liveError.map { .fallbackWithNotice(snap, error: $0, retryAt: retryAt) } ?? .success(snap))
            return
        }
        let map: [CoreQuotaError: QuotaFetchResult] = [.unauthorized: .unauthorized, .rateLimited: .rateLimited, .decodeFailure: .decodeFailure, .networkFailure: .networkFailure]
        completion(liveError.flatMap { map[$0] } ?? .noToken)
    }

    private func storeCache(_ quota: OAuthUsage, liveError: CoreQuotaError?, retryAt: Date?, isLive: Bool) {
        lock.withLock {
            cached = (quota, Date(), liveError, retryAt)
            if isLive { cooldown.recordLiveSuccess() } else { cooldown.recordOfflineFallback() }
        }
    }

    private enum LivePAOutcome {
        case live(buckets: [AGYModelQuotaBucket], tier: String?), rateLimited(Date), unauthorized, networkFailure, decodeFailure
    }

    private func fetchLiveCloudCodeQuota(bearerToken: String, completion: @escaping (LivePAOutcome) -> Void) {
        postJSON(url: loadCodeAssistURL, bearerToken: bearerToken, body: ["metadata": ["ideType": "ANTIGRAVITY", "pluginType": "GEMINI"]]) { [weak self] lcaData, lcaHTTP in
            guard let self = self else {
                completion(.networkFailure)
                return
            }
            let st = lcaHTTP?.statusCode ?? -1
            if st == 429 {
                completion(.rateLimited(Self.retryDeadline(from: lcaHTTP, default: 60)))
                return
            }
            if st == 401 || st == 403 {
                completion(.unauthorized)
                return
            }
            let lca: (tier: String?, projectId: String?) = st == 200 ? (lcaData.map(AGYQuotaParser.parseLoadCodeAssistJSON) ?? (nil, nil)) : (nil, nil)
            let body: [String: Any] = lca.projectId.map { ["project": $0] } ?? [:]
            let group = DispatchGroup(), stateLock = NSLock()
            var mData: Data?, sData: Data?, mSt = -1, sSt = -1, deadline: Date?
            func call(_ url: URL, assign: @escaping (Data?, Int) -> Void) {
                group.enter()
                self.postJSON(url: url, bearerToken: bearerToken, body: body) { data, http in
                    let code = http?.statusCode ?? -1
                    stateLock.withLock {
                        assign(code == 200 ? data : nil, code)
                        if code == 429 {
                            let dl = Self.retryDeadline(from: http, default: 60)
                            deadline = deadline.map { max($0, dl) } ?? dl
                        }
                    }
                    group.leave()
                }
            }
            call(self.availableModelsURL) { d, s in
                mData = d
                mSt = s
            }
            call(self.quotaSummaryURL) { d, s in
                sData = d
                sSt = s
            }
            group.notify(queue: self.probeQueue) {
                let (models, summary, statuses, dl) = stateLock.withLock { (mData, sData, [mSt, sSt], deadline) }
                var merged = AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: models, quotaSummaryData: summary)
                switch LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: !merged.isEmpty, statuses: statuses, rateLimitDeadline: dl) {
                case .live:
                    if !AGYQuotaParser.hasGeminiWeeklyBucket(merged), !statuses.contains(429),
                       case .data(let cli) = AGYStateStore.fetchCLIUsageJSON() {
                        merged = AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: models, quotaSummaryData: summary, aicodeQuotaData: nil, cliUsageData: cli)
                    }
                    completion(.live(buckets: merged, tier: lca.tier))
                case .rateLimited(let d): completion(.rateLimited(d))
                case .unauthorized:       completion(.unauthorized)
                case .decodeFailure:      completion(.decodeFailure)
                case .networkFailure:     completion(.networkFailure)
                }
            }
        }
    }

    private func postJSON(url: URL, bearerToken: String, body: [String: Any] = [:], completion: @escaping (Data?, HTTPURLResponse?) -> Void) {
        guard url.scheme == "https" else {
            completion(nil, nil)
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        Self.ephemeralSession.dataTask(with: req) { data, resp, _ in completion(data, resp as? HTTPURLResponse) }.resume()
    }

    // MARK: - Snapshot Construction

    static func buildQuotaSnapshot(
        buckets: [AGYModelQuotaBucket], email: String?, rawTier: String?,
        promptCredits: Int?, flowCredits: Int?, flexCredits: Int?, isOfflineCached: Bool, now: Date
    ) -> OAuthUsage {
        var gemini: AGYModelQuotaBucket?, claude: AGYModelQuotaBucket?, extra: [AGYModelQuotaBucket] = []
        for b in buckets {
            let lower = (b.id + " " + b.title).lowercased(), weekly = lower.contains("weekly")
            if gemini == nil && (b.id == "gemini" || (!weekly && (lower.contains("gemini") || b.modelClasses.contains(where: \.isGeminiFamily)))) {
                gemini = b
            } else if claude == nil && (b.id == "claude_partner" || (!weekly && (
                lower.contains("claude") || lower.contains("partner") || lower.contains("anthropic") || lower.contains("gpt")
                || b.modelClasses.contains { $0 == .claude || $0 == .other }
            ))) {
                claude = b
            } else { extra.append(b) }
        }
        if gemini == nil, let i = extra.firstIndex(where: { !$0.id.lowercased().contains("weekly") }) { gemini = extra.remove(at: i) }
        if claude == nil, let i = extra.firstIndex(where: { !$0.id.lowercased().contains("weekly") }) { claude = extra.remove(at: i) }

        func used(_ rem: Double) -> Double { min(100.0, max(0.0, (1.0 - min(1.0, max(0.0, rem))) * 100.0)) }
        func iso(_ d: Date?) -> String? { (d.map { $0 > now } == true) ? OAuthUsage.formatISO(d) : nil }

        let scoped = extra.map {
            OAuthUsageLimit(kind: "weekly_scoped", group: "session", percent: used($0.remainingFraction), resets_at: iso($0.resetAt),
                            scope: OAuthLimitScope(model: OAuthLimitModel(id: $0.id, display_name: $0.title)), is_active: true)
        }
        return OAuthUsage(
            five_hour: OAuthUsageWindow(utilization: used(gemini?.remainingFraction ?? 1), resets_at: iso(gemini?.resetAt), label: gemini?.title ?? "Gemini Models"),
            seven_day: OAuthUsageWindow(utilization: used(claude?.remainingFraction ?? 1), resets_at: iso(claude?.resetAt), label: claude?.title ?? "Claude & GPT · 5h"),
            limits: scoped.isEmpty ? nil : OAuthLimitList(items: scoped),
            accountEmail: email, planTier: prettyPlanTier(rawTier),
            promptCredits: promptCredits, flowCredits: flowCredits, flexCredits: flexCredits, isOfflineCached: isOfflineCached
        )
    }

    private static func prettyPlanTier(_ raw: String?) -> String? {
        guard let t = nonEmpty(raw) else { return nil }
        switch t.uppercased() {
        case "G1_PRO_TIER", "G1_PRO_LITE_TIER", "GOOGLE_ONE_AI_PRO", "GOOGLE_AI_PRO", "GOOGLE AI PRO", "PRO", "PRO_TIER": return "Google AI Pro"
        case "G1_ULTRA_TIER", "G1_ULTRA_LITE_TIER", "GOOGLE_ONE_AI_ULTRA", "GOOGLE_AI_ULTRA", "GOOGLE AI ULTRA", "ULTRA", "ULTRA_TIER": return "Google AI Ultra"
        case "ENTERPRISE_AGENT_TIER", "ENTERPRISE_TIER", "ENTERPRISE": return "Enterprise"
        case "FREE_TIER", "FREE": return "Free"
        default: return t
        }
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private static func retryDeadline(from http: HTTPURLResponse?, default def: TimeInterval) -> Date {
        let now = Date(), cap: TimeInterval = 3600
        if let raw = http?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            if let secs = TimeInterval(raw) { return now.addingTimeInterval(min(cap, max(0, secs))) }
            if let d = rfc1123Lock.withLock({ rfc1123Fmt.date(from: raw) }), d > now { return min(d, now.addingTimeInterval(cap)) }
        }
        return now.addingTimeInterval(def)
    }
}

typealias QuotaService = SubscriptionQuotaService
