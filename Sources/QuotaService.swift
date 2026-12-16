import CryptoKit
import Foundation
import SQLite3

/// App version, single-sourced from Info.plist (CFBundleShortVersionString).
let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "3.4.0"

typealias QuotaError = CoreQuotaError

enum QuotaFetchResult {
    case success(OAuthUsage)
    case liveWithNotice(OAuthUsage, error: CoreQuotaError, retryAt: Date?)
    case fallbackWithNotice(OAuthUsage, error: CoreQuotaError, retryAt: Date?)
    case noToken
    case unauthorized(identity: PlanAccountIdentity? = nil)
    case rateLimited(identity: PlanAccountIdentity? = nil)
    case networkFailure(identity: PlanAccountIdentity? = nil)
    case decodeFailure(identity: PlanAccountIdentity? = nil)

    func observedIdentity(for source: AgentSource) -> PlanAccountIdentity? {
        switch self {
        case .success(let q), .liveWithNotice(let q, _, _), .fallbackWithNotice(let q, _, _):
            let id = q.asPlanQuotaSnapshot().accountIdentity(for: source)
            return id == .anonymous ? nil : id
        case .noToken:
            return nil
        case .unauthorized(let id), .rateLimited(let id), .networkFailure(let id), .decodeFailure(let id):
            return id
        }
    }
}

// MARK: - Antigravity Local Auth & State Discovery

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

    static func readCachedDesktopState(home: String = NSHomeDirectory(), now: Date = Date()) -> AGYDesktopDBRecord {
        let sql = "SELECT key, value FROM ItemTable WHERE key IN ('\(AGYLocator.userStatusStateKey)', '\(AGYLocator.modelCreditsStateKey)', 'antigravityAuthStatus', '\(unifiedOAuthTokenStateKey)')"
        var records: [AGYDesktopDBRecord] = []
        for dbPath in candidateStateDBPaths(home: home) {
            let modDate = AppFS.dbWalStamp(at: dbPath).map { Date(timeIntervalSince1970: $0.activityMtime) }
            var status: AGYDecodedUserStatus?, credits: Int?, authStatusToken: String?, unifiedSyncToken: String?
            let _: Void? = AppSQLite.withReadOnly(at: dbPath) { db in
                _ = AppSQLite.stepEach(db, sql: sql) { s in
                    guard let bytes = AppSQLite.bytes(s, 1) else { return }
                    let val = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !val.isEmpty else { return }
                    switch AppSQLite.text(s, 0) {
                    case AGYLocator.userStatusStateKey:
                        if let d = AGYQuotaParser.parseUserStatusValue(val),
                           status == nil || (status?.buckets.isEmpty == true && !d.buckets.isEmpty) {
                            status = d
                        }
                    case AGYLocator.modelCreditsStateKey:
                        if credits == nil { credits = AGYQuotaParser.parseModelCreditsValue(val) }
                    case "antigravityAuthStatus":
                        if authStatusToken == nil {
                            authStatusToken = AGYQuotaParser.extractDesktopOAuthAccessToken(from: val, fileModifiedAt: modDate, now: now)
                        }
                    case unifiedOAuthTokenStateKey:
                        if unifiedSyncToken == nil {
                            unifiedSyncToken = AGYQuotaParser.extractUnifiedStateSyncAccessToken(val, fileModifiedAt: modDate, now: now)
                        }
                    default: break
                    }
                }
            }
            let rec = AGYDesktopDBRecord(userStatus: status, modelCredits: credits, accessToken: authStatusToken ?? unifiedSyncToken)
            if rec.hasAnyData {
                records.append(rec)
                // Newest DB with a live access token immediately wins (single-DB isolation; R3 P0-2).
                if rec.accessToken != nil { break }
            }
        }
        return AGYAuthResolutionLogic.selectDesktopRecord(records)
    }

    static func readCLILogAccountInfo(home: String = NSHomeDirectory()) -> AGYCLILogAccountRecord {
        let dir = AGYLocator.cliLogDir(home: home)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return AGYCLILogAccountRecord() }
        let logs = names.filter { $0.hasPrefix("cli-") && $0.hasSuffix(".log") }.compactMap { name -> (String, String, AppFS.Stat)? in
            let p = (dir as NSString).appendingPathComponent(name)
            return AppFS.stat(p).map { (p, name, $0) }
        }.sorted { $0.2.mtime != $1.2.mtime ? $0.2.mtime > $1.2.mtime : $0.1 > $1.1 }

        var records: [AGYCLILogAccountRecord] = []
        records.reserveCapacity(5)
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
            let rec = AGYCLILogAccountRecord(email: parsed.email, tier: parsed.tier)
            records.append(rec)
            // Stop as soon as the newest identified log already contains both email & tier.
            if records.first(where: { $0.email != nil })?.tier != nil { break }
        }
        return AGYAuthResolutionLogic.selectCLILogAccount(records)
    }

    static func resolveOAuthFileToken(home: String = NSHomeDirectory()) -> String? {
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

    static func resolveLiveAuth(
        cachedDesktopToken: String?,
        desktopEmail: String?,
        now: Date = Date(),
        home: String = NSHomeDirectory()
    ) -> AGYResolvedAuth {
        let envTok = envAccessToken()
        var kcTok: String?
        var kcEmail: String?
        var kcExpired = false
        if envTok == nil,
           let res = ProcessRunner.run("/usr/bin/security", ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"], timeout: 4.0),
           res.status == 0, let kc = AGYQuotaParser.parseGoKeyringAuthPayload(res.output) {
            if let tok = kc.accessToken, !tok.isEmpty, (kc.expiry.map { $0 > now.addingTimeInterval(30) } ?? true) {
                kcTok = tok
                kcEmail = kc.email
            } else {
                kcEmail = kc.email
                kcExpired = true
            }
        }
        let fileTok = (envTok == nil && kcTok == nil && (cachedDesktopToken?.isEmpty ?? true)) ? resolveOAuthFileToken(home: home) : nil
        return AGYAuthResolutionLogic.resolve(
            envToken: envTok,
            keychainToken: kcTok,
            keychainEmail: kcEmail,
            keychainExpired: kcExpired,
            desktopToken: cachedDesktopToken,
            desktopEmail: desktopEmail,
            oauthFileToken: fileTok
        )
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

        // Keep Codex windows typed. The legacy provider fields are not Codex observations.
        let planSnap = PlanQuotaSnapshot(codex: usage, planTier: usage.planTier, isOfflineCached: false)
        let snapshot = OAuthUsage(
            codex: usage,
            five_hour: OAuthUsageWindow(utilization: 0),
            planTier: usage.planTier,
            planSnapshot: planSnap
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

    private struct CachedEntry {
        let quota: OAuthUsage
        let at: Date
        let epoch: UInt64
        let liveError: CoreQuotaError?
        let retryAt: Date?
    }

    private let ttls: [AgentSource: TimeInterval] = QuotaStateReducer.defaultTabEntryFreshIntervals
    private var gates: [AgentSource: QuotaServiceSourceGate] = [
        .antigravity: QuotaServiceSourceGate(),
        .codex: QuotaServiceSourceGate(),
        .claudeCode: QuotaServiceSourceGate(),
    ]
    private var caches: [AgentSource: CachedEntry] = [:]
    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.quota.work", qos: .utility)
    private let probeQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.quota.probe", qos: .utility, attributes: .concurrent)
    private var activeCompletionsBySource: [AgentSource: [UInt64: [(QuotaFetchResult) -> Void]]] = [:]
    private var queuedForcedCompletionsBySource: [AgentSource: [UInt64: [(QuotaFetchResult) -> Void]]] = [:]
    private var tokenPresence = TokenPresenceProbeState(ttl: 60)
    private var codexPresence = TokenPresenceProbeState(ttl: 60)
    private var claudePresence = TokenPresenceProbeState(ttl: 60)
    private let tokenPresenceLock = NSLock()

    private struct FetchMeta {
        let desktop: AGYDesktopDBRecord
        let auth: AGYResolvedAuth
        let cliEmail: String?
        let cliTier: String?
        let liveEmail: String?
        let liveFingerprint: String?
        let liveRawTier: String?
        let livePromptCredits, liveFlowCredits, liveFlexCredits: Int?
        let offlineEmail: String?
        let offlineFingerprint: String?
        let offlineRawTier: String?
        let offlinePromptCredits, offlineFlowCredits, offlineFlexCredits: Int?
    }

    private func isEpochCurrent(_ epoch: UInt64, for source: AgentSource) -> Bool {
        lock.withLock { gates[source]?.authorizationEpoch == epoch }
    }

    private func reconcileCredentialIdentity(_ identity: PlanAccountIdentity, for source: AgentSource, epoch: UInt64) {
        lock.withLock {
            var gate = gates[source] ?? QuotaServiceSourceGate()
            if gate.recordObservedIdentity(identity, epoch: epoch) {
                caches.removeValue(forKey: source)
            }
            gates[source] = gate
        }
    }

    private static func cachedEntryMatchesIdentity(
        _ entry: CachedEntry,
        source: AgentSource,
        observedIdentity: PlanAccountIdentity?
    ) -> Bool {
        guard let observedIdentity else { return true }
        return entry.quota.asPlanQuotaSnapshot().accountIdentity(for: source) == observedIdentity
    }

    private static func opaqueFingerprint(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data(trimmed.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    var hasOAuthToken: Bool {
        let epoch = authorizationEpoch(for: .antigravity)
        let (action, gen) = tokenPresenceLock.withLock { (tokenPresence.evaluate(now: Date()), tokenPresence.generation) }
        switch action {
        case .returnCached(let v): return v
        case .returnCachedAndRevalidate(let v):
            probeQueue.async { [weak self] in
                guard let self = self, self.isEpochCurrent(epoch, for: .antigravity) else { return }
                let refreshed = AGYStateStore.probePresenceFast()
                guard self.isEpochCurrent(epoch, for: .antigravity) else { return }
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

    var lastSuccessAt: Date? { lastSuccessAt(for: .antigravity) }
    var rateLimitCooldownUntil: Date? { rateLimitCooldownUntil(for: .antigravity) }

    func authorizationEpoch(for source: AgentSource) -> UInt64 {
        lock.withLock { gates[source]?.authorizationEpoch ?? 1 }
    }

    /// Advances the source's authorization epoch, isolates any in-flight work/queues and queued SWR probes
    /// from prior epochs, and clears its cached snapshot while preserving any active server 429 cooldown (P0-4, R2 P1-1, R3 P1-2).
    /// On `.confirmedLogout`, keeps the negative presence cache under the new epoch so repeated panel opens
    /// while signed out do not re-scan Codex logs or hit Keychain.
    @discardableResult
    func invalidateSource(_ source: AgentSource, reason: QuotaSourceInvalidationReason = .sourceDisabled) -> UInt64 {
        let now = Date()
        let newEpoch: UInt64 = lock.withLock {
            var gate = gates[source] ?? QuotaServiceSourceGate()
            let next = gate.invalidateAuthorization()
            gates[source] = gate
            caches.removeValue(forKey: source)
            return next
        }
        tokenPresenceLock.withLock {
            switch source {
            case .antigravity: tokenPresence.applyInvalidation(reason: reason, at: now)
            case .codex:       codexPresence.applyInvalidation(reason: reason, at: now)
            case .claudeCode:  claudePresence.applyInvalidation(reason: reason, at: now)
            }
        }
        workQueue.async { [weak self] in
            guard let self = self else { return }
            self.activeCompletionsBySource[source] = self.activeCompletionsBySource[source]?.filter { $0.key >= newEpoch }
            self.queuedForcedCompletionsBySource[source] = self.queuedForcedCompletionsBySource[source]?.filter { $0.key >= newEpoch }
        }
        return newEpoch
    }

    func hasQuotaCredential(for source: AgentSource) -> Bool {
        switch source {
        case .antigravity: return hasOAuthToken
        case .codex:
            let epoch = authorizationEpoch(for: .codex)
            let (action, gen) = tokenPresenceLock.withLock { (codexPresence.evaluate(now: Date()), codexPresence.generation) }
            switch action {
            case .returnCached(let v): return v
            case .returnCachedAndRevalidate(let v):
                probeQueue.async { [weak self] in
                    guard let self = self, self.isEpochCurrent(epoch, for: .codex) else { return }
                    let refreshed = CodexQuotaStore.probePresenceFast()
                    guard self.isEpochCurrent(epoch, for: .codex) else { return }
                    _ = self.tokenPresenceLock.withLock { self.codexPresence.recordRevalidatedResult(refreshed, generation: gen, at: Date()) }
                }
                return v
            case .probeSynchronously: return probeQuotaCredentialNow(for: .codex)
            }
        case .claudeCode:
            let epoch = authorizationEpoch(for: .claudeCode)
            let (action, gen) = tokenPresenceLock.withLock { (claudePresence.evaluate(now: Date()), claudePresence.generation) }
            switch action {
            case .returnCached(let v): return v
            case .returnCachedAndRevalidate(let v):
                probeQueue.async { [weak self] in
                    guard let self = self, self.isEpochCurrent(epoch, for: .claudeCode) else { return }
                    let refreshed = ClaudeCredentialStore.probePresenceFast()
                    guard self.isEpochCurrent(epoch, for: .claudeCode) else { return }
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
        lock.withLock {
            guard let entry = caches[source],
                  let gate = gates[source],
                  entry.epoch == gate.authorizationEpoch else { return nil }
            return entry.at
        }
    }

    func rateLimitCooldownUntil(for source: AgentSource) -> Date? {
        if source == .codex { return nil }
        return lock.withLock { gates[source]?.activeCooldownDeadline(at: Date()) }
    }

    func fetch(forceRefresh: Bool = false, completion: @escaping (QuotaFetchResult) -> Void) {
        fetch(source: .antigravity, forceRefresh: forceRefresh, completion: completion)
    }

    func fetch(
        source: AgentSource,
        forceRefresh: Bool = false,
        bypassCache: Bool = false,
        authorizationEpoch: UInt64? = nil,
        completion: @escaping (QuotaFetchResult) -> Void
    ) {
        let reqEpoch = authorizationEpoch ?? self.authorizationEpoch(for: source)
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            let ttl = self.ttls[source] ?? 60
            let (decision, cachedEntry, observedIdentity): (QuotaServiceGateDecision, CachedEntry?, PlanAccountIdentity?) = self.lock.withLock {
                var gate = self.gates[source] ?? QuotaServiceSourceGate()
                let dec = gate.request(
                    epoch: reqEpoch,
                    force: forceRefresh,
                    bypassCache: bypassCache,
                    ttl: ttl,
                    now: now
                )
                self.gates[source] = gate
                let entry = self.caches[source].flatMap { $0.epoch == reqEpoch ? $0 : nil }
                return (dec, entry, gate.lastObservedIdentity)
            }

            switch decision {
            case .dropStaleEpoch:
                return
            case .serveCache:
                if let c = cachedEntry {
                    let r: QuotaFetchResult = {
                        guard let err = c.liveError else { return .success(c.quota) }
                        return c.quota.isOfflineCached
                            ? .fallbackWithNotice(c.quota, error: err, retryAt: c.retryAt)
                            : .liveWithNotice(c.quota, error: err, retryAt: c.retryAt)
                    }()
                    DispatchQueue.main.async { completion(r) }
                }
            case .serveCooldown(let dl):
                let r: QuotaFetchResult = {
                    if source == .antigravity,
                       let c = cachedEntry,
                       Self.cachedEntryMatchesIdentity(c, source: source, observedIdentity: observedIdentity) {
                        return c.quota.isOfflineCached
                            ? .fallbackWithNotice(c.quota, error: .rateLimited, retryAt: dl)
                            : .liveWithNotice(c.quota, error: .rateLimited, retryAt: dl)
                    }
                    return .rateLimited(identity: observedIdentity)
                }()
                DispatchQueue.main.async { completion(r) }
            case .startNetworkFetch(let effForce):
                self.activeCompletionsBySource[source, default: [:]][reqEpoch, default: []].append(completion)
                self.startFetch(source: source, force: effForce, epoch: reqEpoch)
            case .coalesceIntoInFlight(let queueForForcedFollowUp):
                if queueForForcedFollowUp {
                    self.queuedForcedCompletionsBySource[source, default: [:]][reqEpoch, default: []].append(completion)
                } else {
                    self.activeCompletionsBySource[source, default: [:]][reqEpoch, default: []].append(completion)
                }
            }
        }
    }

    private func startFetch(source: AgentSource, force: Bool, epoch: UInt64) {
        switch source {
        case .antigravity:
            probeQueue.async { [weak self] in
                guard let self = self, self.isEpochCurrent(epoch, for: .antigravity) else { return }
                self.performAGYFetch(forceRefresh: force, epoch: epoch) { result, outcome, cachePayload in
                    self.finishFetch(source: .antigravity, epoch: epoch, result: result, outcome: outcome, cachePayload: cachePayload)
                }
            }
        case .codex:
            startCodexFetch(epoch: epoch)
        case .claudeCode:
            startClaudeFetch(epoch: epoch)
        }
    }

    private func startCodexFetch(epoch: UInt64) {
        probeQueue.async { [weak self] in
            guard let self = self, self.isEpochCurrent(epoch, for: .codex) else { return }
            let now = Date()
            let result = CodexQuotaStore.fetchLocalQuota(now: now)
            let isCurrentEpoch = self.isEpochCurrent(epoch, for: .codex)
            guard isCurrentEpoch else { return }
            switch result {
            case .success(let snap):
                self.tokenPresenceLock.withLock { self.codexPresence.recordResult(true, at: now) }
                self.finishFetch(
                    source: .codex,
                    epoch: epoch,
                    result: result,
                    outcome: .liveSuccess,
                    cachePayload: (snap, nil, nil)
                )
            case .noToken:
                self.tokenPresenceLock.withLock { self.codexPresence.recordResult(false, at: now) }
                self.finishFetch(source: .codex, epoch: epoch, result: .noToken, outcome: .noToken, cachePayload: nil)
            default:
                self.finishFetch(source: .codex, epoch: epoch, result: result, outcome: .otherFailure, cachePayload: nil)
            }
        }
    }

    private func startClaudeFetch(epoch: UInt64) {
        probeQueue.async { [weak self] in
            guard let self = self, self.isEpochCurrent(epoch, for: .claudeCode) else { return }
            guard let creds = ClaudeCredentialStore.loadCredentials() else {
                guard self.isEpochCurrent(epoch, for: .claudeCode) else { return }
                self.tokenPresenceLock.withLock { self.claudePresence.recordResult(false, at: Date()) }
                self.finishFetch(source: .claudeCode, epoch: epoch, result: .noToken, outcome: .noToken, cachePayload: nil)
                return
            }
            guard self.isEpochCurrent(epoch, for: .claudeCode) else { return }
            let fingerprint = Self.opaqueFingerprint("tok:\(creds.accessToken)")
            let identity: PlanAccountIdentity = fingerprint.map { .identified("fp:\($0)") } ?? .anonymous
            self.reconcileCredentialIdentity(identity, for: .claudeCode, epoch: epoch)

            let now = Date()
            if let expMs = creds.expiresAtMs, now.timeIntervalSince1970 * 1000.0 >= expMs {
                self.finishFetch(source: .claudeCode, epoch: epoch, result: .unauthorized(identity: identity), outcome: .unauthorized, cachePayload: nil)
                return
            }
            guard self.anthropicUsageURL.scheme == "https" else {
                self.finishFetch(source: .claudeCode, epoch: epoch, result: .networkFailure(identity: identity), outcome: .otherFailure, cachePayload: nil)
                return
            }
            var req = URLRequest(url: self.anthropicUsageURL)
            req.httpMethod = "GET"
            req.timeoutInterval = 8
            req.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("AGYMonitor/\(appVersion)", forHTTPHeaderField: "User-Agent")

            guard self.isEpochCurrent(epoch, for: .claudeCode) else { return }
            Self.ephemeralSession.dataTask(with: req) { [weak self] data, resp, _ in
                guard let self = self, self.isEpochCurrent(epoch, for: .claudeCode) else { return }
                let http = resp as? HTTPURLResponse
                let status = http?.statusCode ?? -1
                switch status {
                case 200:
                    let tier = ClaudeQuotaParser.formatSubscriptionTier(creds.subscriptionType)
                    guard let data, let parsed = ClaudeQuotaParser.parseAnthropicUsage(data, planTier: tier) else {
                        self.finishFetch(source: .claudeCode, epoch: epoch, result: .decodeFailure(identity: identity), outcome: .otherFailure, cachePayload: nil)
                        return
                    }
                    let snap = Self.buildClaudeQuotaSnapshot(parsed: parsed, accountFingerprint: fingerprint)
                    let fetchedAt = Date()
                    if self.isEpochCurrent(epoch, for: .claudeCode) {
                        self.tokenPresenceLock.withLock { self.claudePresence.recordResult(true, at: fetchedAt) }
                    }
                    self.finishFetch(
                        source: .claudeCode,
                        epoch: epoch,
                        result: .success(snap),
                        outcome: .liveSuccess,
                        cachePayload: (snap, nil, nil)
                    )
                case 401, 403:
                    self.finishFetch(source: .claudeCode, epoch: epoch, result: .unauthorized(identity: identity), outcome: .unauthorized, cachePayload: nil)
                case 429:
                    let dl = Self.retryDeadline(from: http, default: 60)
                    self.finishFetch(source: .claudeCode, epoch: epoch, result: .rateLimited(identity: identity), outcome: .rateLimited(retryAt: dl), cachePayload: nil)
                default:
                    self.finishFetch(source: .claudeCode, epoch: epoch, result: .networkFailure(identity: identity), outcome: .otherFailure, cachePayload: nil)
                }
            }.resume()
        }
    }

    private func finishFetch(
        source: AgentSource,
        epoch: UInt64,
        result: QuotaFetchResult,
        outcome: QuotaServiceFlightOutcome,
        cachePayload: (quota: OAuthUsage, liveError: CoreQuotaError?, retryAt: Date?)?
    ) {
        workQueue.async { [weak self] in
            guard let self = self else { return }
            let now = Date()
            let resultIdentity = result.observedIdentity(for: source)
            let (decision, fallbackCache): (QuotaServiceCompletionDecision, CachedEntry?) = self.lock.withLock {
                var gate = self.gates[source] ?? QuotaServiceSourceGate()
                let dec = gate.completeInFlight(
                    epoch: epoch,
                    outcome: outcome,
                    observedIdentity: resultIdentity,
                    now: now
                )
                self.gates[source] = gate

                if dec != .dropStaleEpoch {
                    switch outcome {
                    case .liveSuccess, .livePartialRateLimited, .offlineFallback:
                        if let payload = cachePayload {
                            self.caches[source] = CachedEntry(
                                quota: payload.quota,
                                at: now,
                                epoch: epoch,
                                liveError: payload.liveError,
                                retryAt: payload.retryAt
                            )
                        }
                    case .noToken, .unauthorized:
                        self.caches.removeValue(forKey: source)
                    case .rateLimited, .otherFailure:
                        break
                    }
                }
                let entry = self.caches[source].flatMap { $0.epoch == epoch ? $0 : nil }
                return (dec, entry)
            }

            let active = self.activeCompletionsBySource[source]?.removeValue(forKey: epoch) ?? []
            let queued = self.queuedForcedCompletionsBySource[source]?.removeValue(forKey: epoch) ?? []

            switch decision {
            case .dropStaleEpoch:
                return
            case .deliver:
                let all = active + queued
                if !all.isEmpty {
                    DispatchQueue.main.async { all.forEach { $0(result) } }
                }
            case .deliverAndStartForcedFollowUp:
                if !active.isEmpty {
                    DispatchQueue.main.async { active.forEach { $0(result) } }
                }
                self.activeCompletionsBySource[source, default: [:]][epoch] = queued
                self.startFetch(source: source, force: true, epoch: epoch)
            case .deliverAndCooldownFollowUp(let dl, let observedId):
                if !active.isEmpty {
                    DispatchQueue.main.async { active.forEach { $0(result) } }
                }
                if !queued.isEmpty {
                    let effectiveId = resultIdentity ?? observedId
                    let fb: QuotaFetchResult = {
                        if source == .antigravity,
                           let c = fallbackCache,
                           Self.cachedEntryMatchesIdentity(c, source: source, observedIdentity: effectiveId) {
                            return c.quota.isOfflineCached
                                ? .fallbackWithNotice(c.quota, error: .rateLimited, retryAt: dl)
                                : .liveWithNotice(c.quota, error: .rateLimited, retryAt: dl)
                        }
                        return .rateLimited(identity: effectiveId)
                    }()
                    DispatchQueue.main.async { queued.forEach { $0(fb) } }
                }
            }
        }
    }

    static func buildClaudeQuotaSnapshot(
        parsed: ClaudeParsedQuotaUsage,
        accountFingerprint: String? = nil
    ) -> OAuthUsage {
        let planSnap = PlanSummaryBuilder.buildClaudeQuotaSnapshot(
            parsed: parsed,
            accountFingerprint: accountFingerprint,
            accountEmail: nil,
            isOfflineCached: false
        )
        let limitItems = parsed.scopedLimits.map { lim in
            OAuthUsageLimit(
                kind: lim.durationTag == "5H" ? "session" : (lim.durationTag == "7D" ? "weekly_scoped" : nil),
                group: lim.durationTag == "5H" ? "session" : (lim.durationTag == "7D" ? "weekly" : nil),
                percent: lim.percent,
                resets_at: lim.resetsAt,
                scope: OAuthLimitScope(model: OAuthLimitModel(id: lim.id, display_name: lim.name)),
                is_active: true
            )
        }
        return OAuthUsage(
            five_hour: parsed.fiveHour.map {
                OAuthUsageWindow(utilization: $0.utilization, resets_at: $0.resetsAt, label: "Claude · 5h")
            } ?? OAuthUsageWindow(utilization: 0, resets_at: nil, label: nil),
            seven_day: parsed.sevenDay.map {
                OAuthUsageWindow(utilization: $0.utilization, resets_at: $0.resetsAt, label: "Claude · 7d")
            } ?? OAuthUsageWindow(utilization: 0, resets_at: nil, label: nil),
            extra_usage: parsed.extraUsage.map {
                OAuthExtraUsage(is_enabled: $0.enabled, used_credits: $0.usedCredits, monthly_limit: $0.monthlyLimit)
            },
            seven_day_sonnet: parsed.sonnet7d.map {
                OAuthUsageWindow(utilization: $0.utilization, resets_at: $0.resetsAt, label: "Sonnet · 7d")
            },
            limits: limitItems.isEmpty ? nil : OAuthLimitList(items: limitItems),
            accountEmail: nil,
            planTier: parsed.planTier,
            isOfflineCached: false,
            planSnapshot: planSnap
        )
    }

    // MARK: - Multi-Source Pipeline

    private typealias AGYFetchCompletion = (
        QuotaFetchResult,
        QuotaServiceFlightOutcome,
        (quota: OAuthUsage, liveError: CoreQuotaError?, retryAt: Date?)?
    ) -> Void

    private func completeLiveSuccess(
        buckets: [AGYModelQuotaBucket],
        tier: String?,
        rateLimitRetryAt: Date? = nil,
        meta: FetchMeta,
        completion: AGYFetchCompletion
    ) {
        let snapNow = Date()
        let snap = Self.buildQuotaSnapshot(
            buckets: buckets, email: meta.liveEmail, accountFingerprint: meta.liveFingerprint, rawTier: Self.nonEmpty(tier) ?? meta.liveRawTier,
            promptCredits: meta.livePromptCredits, flowCredits: meta.liveFlowCredits, flexCredits: meta.liveFlexCredits, isOfflineCached: false, now: snapNow
        )
        if let dl = rateLimitRetryAt {
            completion(.liveWithNotice(snap, error: .rateLimited, retryAt: dl), .livePartialRateLimited(retryAt: dl), (snap, .rateLimited, dl))
        } else {
            completion(.success(snap), .liveSuccess, (snap, nil, nil))
        }
    }

    private func performAGYFetch(forceRefresh: Bool, epoch: UInt64, completion: @escaping AGYFetchCompletion) {
        guard isEpochCurrent(epoch, for: .antigravity) else { return }
        let now = Date(), desktop = AGYStateStore.readCachedDesktopState(now: now), cliAccount = AGYStateStore.readCLILogAccountInfo()
        guard isEpochCurrent(epoch, for: .antigravity) else { return }
        let desktopEmail = Self.nonEmpty(desktop.userStatus?.email)
        let desktopTier = Self.nonEmpty(desktop.userStatus?.planName)
        let cliEmail = Self.nonEmpty(cliAccount.email)
        let cliTier = Self.nonEmpty(cliAccount.tier)
        let auth = AGYStateStore.resolveLiveAuth(cachedDesktopToken: desktop.accessToken, desktopEmail: desktopEmail, now: now)
        guard isEpochCurrent(epoch, for: .antigravity) else { return }

        // Bind live identity strictly to the actual credential used (never an unverified email from another store; R2 P0-3, R3 P0-2).
        let liveFingerprint = auth.token.flatMap { Self.opaqueFingerprint("tok:\($0)") }
        let offlineFingerprint = desktop.accessToken.flatMap { Self.opaqueFingerprint("tok:\($0)") }
            ?? desktopEmail.flatMap { Self.opaqueFingerprint("desktop:\($0.lowercased())") }
        let liveIdentity: PlanAccountIdentity? = liveFingerprint.map { .identified("fp:\($0)") }
        if let id = liveIdentity {
            reconcileCredentialIdentity(id, for: .antigravity, epoch: epoch)
        }

        // Attach local CLI tier and Desktop credits/tier to live results ONLY when identity is verified to match (R3 P0-2).
        let canAttachCLI = AGYAuthResolutionLogic.canMergeCLISupplement(auth: auth, cliEmail: cliEmail)
        let canAttachDesktop = AGYAuthResolutionLogic.canAttachDesktopMetadata(auth: auth, desktopEmail: desktopEmail)
        let offlinePrompt = desktop.userStatus?.promptCredits ?? desktop.modelCredits
        let offlineFlow = desktop.userStatus?.flowCredits
        let offlineFlex = desktop.userStatus?.flexCredits
        let offlineTier = desktopTier ?? (AGYAuthResolutionLogic.emailsMatchVerified(desktopEmail, cliEmail) ? cliTier : nil)

        let meta = FetchMeta(
            desktop: desktop,
            auth: auth,
            cliEmail: cliEmail,
            cliTier: cliTier,
            liveEmail: auth.verifiedEmail,
            liveFingerprint: liveFingerprint,
            liveRawTier: (canAttachCLI ? cliTier : nil) ?? (canAttachDesktop ? desktopTier : nil),
            livePromptCredits: canAttachDesktop ? offlinePrompt : nil,
            liveFlowCredits: canAttachDesktop ? offlineFlow : nil,
            liveFlexCredits: canAttachDesktop ? offlineFlex : nil,
            offlineEmail: desktopEmail,
            offlineFingerprint: offlineFingerprint,
            offlineRawTier: offlineTier,
            offlinePromptCredits: offlinePrompt,
            offlineFlowCredits: offlineFlow,
            offlineFlexCredits: offlineFlex
        )
        guard let token = auth.token else {
            completeViaCLIFallback(
                meta: meta,
                epoch: epoch,
                err: auth.hadExpiredKeychainAuth ? .unauthorized : nil,
                allowLocalProbe: !auth.hadExpiredKeychainAuth && (forceRefresh || desktop.userStatus == nil),
                completion: completion
            )
            return
        }
        fetchLiveCloudCodeQuota(bearerToken: token, meta: meta, epoch: epoch) { [weak self] outcome in
            self?.probeQueue.async {
                guard let self = self, self.isEpochCurrent(epoch, for: .antigravity) else { return }
                switch outcome {
                case .live(let buckets, let tier, let partialRL):
                    self.completeLiveSuccess(buckets: buckets, tier: tier, rateLimitRetryAt: partialRL, meta: meta, completion: completion)
                case .rateLimited(let dl):
                    self.completeWithLocalFallback(meta: meta, epoch: epoch, allowCLIProbe: forceRefresh, liveError: .rateLimited, retryAt: dl, observedIdentity: liveIdentity, completion: completion)
                case .unauthorized:
                    // Preserve original 401/403 failure without merging cross-account CLI/Desktop data (R2 P0-3).
                    completion(.unauthorized(identity: liveIdentity), .unauthorized, nil)
                case .decodeFailure:
                    self.completeWithLocalFallback(meta: meta, epoch: epoch, allowCLIProbe: forceRefresh, liveError: .decodeFailure, retryAt: nil, observedIdentity: liveIdentity, completion: completion)
                case .networkFailure:
                    self.completeWithLocalFallback(meta: meta, epoch: epoch, allowCLIProbe: forceRefresh, liveError: .networkFailure, retryAt: nil, observedIdentity: liveIdentity, completion: completion)
                }
            }
        }
    }

    private func completeViaCLIFallback(meta: FetchMeta, epoch: UInt64, err: CoreQuotaError?, allowLocalProbe: Bool, completion: @escaping AGYFetchCompletion) {
        guard isEpochCurrent(epoch, for: .antigravity) else { return }
        if err == .unauthorized {
            // Preserve expired Keychain auth failure rather than masking or timing out into networkFailure (R2 P0-3).
            completion(.unauthorized(identity: nil), .unauthorized, nil)
            return
        }
        switch AGYStateStore.fetchCLIUsageJSON() {
        case .data(let cliData):
            let cliPayload = AGYQuotaParser.parseCLIUsagePayload(cliData)
            if !cliPayload.buckets.isEmpty {
                // Bind CLI fallback identity & metadata strictly to the current `/usage` output (R4 P0-2).
                let verifiedCLIEmail = cliPayload.accountEmail
                let cliFingerprint = verifiedCLIEmail.flatMap { Self.opaqueFingerprint("cli:\($0.lowercased())") }
                if let fp = cliFingerprint {
                    reconcileCredentialIdentity(.identified("fp:\(fp)"), for: .antigravity, epoch: epoch)
                }
                let logMatchesCLI = AGYAuthResolutionLogic.emailsMatchVerified(verifiedCLIEmail, meta.cliEmail)
                let cliMatchesDesktop = AGYAuthResolutionLogic.emailsMatchVerified(verifiedCLIEmail, meta.offlineEmail)
                let cliMeta = FetchMeta(
                    desktop: meta.desktop,
                    auth: meta.auth,
                    cliEmail: verifiedCLIEmail,
                    cliTier: cliPayload.planTier ?? (logMatchesCLI ? meta.cliTier : nil),
                    liveEmail: verifiedCLIEmail,
                    liveFingerprint: cliFingerprint,
                    liveRawTier: cliPayload.planTier
                        ?? (logMatchesCLI ? meta.cliTier : nil)
                        ?? (cliMatchesDesktop ? Self.nonEmpty(meta.desktop.userStatus?.planName) : nil),
                    livePromptCredits: cliMatchesDesktop ? meta.offlinePromptCredits : nil,
                    liveFlowCredits: cliMatchesDesktop ? meta.offlineFlowCredits : nil,
                    liveFlexCredits: cliMatchesDesktop ? meta.offlineFlexCredits : nil,
                    offlineEmail: meta.offlineEmail,
                    offlineFingerprint: meta.offlineFingerprint,
                    offlineRawTier: meta.offlineRawTier,
                    offlinePromptCredits: meta.offlinePromptCredits,
                    offlineFlowCredits: meta.offlineFlowCredits,
                    offlineFlexCredits: meta.offlineFlexCredits
                )
                completeLiveSuccess(buckets: cliPayload.buckets, tier: nil, meta: cliMeta, completion: completion)
            } else {
                completeWithLocalFallback(meta: meta, epoch: epoch, allowCLIProbe: allowLocalProbe, liveError: err, retryAt: nil, observedIdentity: nil, completion: completion)
            }
        case .timedOut:
            let effectiveErr = AGYAuthResolutionLogic.effectiveErrorAfterCLITimeout(priorError: err)
            completeWithLocalFallback(meta: meta, epoch: epoch, allowCLIProbe: false, liveError: effectiveErr, retryAt: nil, observedIdentity: nil, completion: completion)
        case .unavailable:
            completeWithLocalFallback(meta: meta, epoch: epoch, allowCLIProbe: allowLocalProbe, liveError: err, retryAt: nil, observedIdentity: nil, completion: completion)
        }
    }

    private func completeWithLocalFallback(
        meta: FetchMeta,
        epoch: UInt64,
        allowCLIProbe: Bool,
        liveError: CoreQuotaError?,
        retryAt: Date?,
        observedIdentity: PlanAccountIdentity?,
        completion: @escaping AGYFetchCompletion
    ) {
        guard isEpochCurrent(epoch, for: .antigravity) else { return }
        // Filter expired cached desktop buckets against current fallback time (not request start time; R2 P0-1, R3 P1-1).
        let fallbackNow = Date()
        let buckets = PlanSummaryBuilder.filterActiveOfflineBuckets(meta.desktop.userStatus?.buckets ?? [], now: fallbackNow)
        let hasLocal = !buckets.isEmpty || meta.offlineEmail != nil || meta.offlineRawTier != nil
            || meta.offlinePromptCredits != nil || meta.offlineFlowCredits != nil || meta.offlineFlexCredits != nil
            || (allowCLIProbe && AGYStateStore.probeAGYModelsAvailable())

        // Never fall back to Desktop offline cache belonging to a different account when a live credential was already resolved.
        let desktopMatchesLive = AGYAuthResolutionLogic.canFallbackToDesktopOffline(auth: meta.auth, desktopEmail: meta.offlineEmail)

        if hasLocal && desktopMatchesLive {
            let snap = Self.buildQuotaSnapshot(
                buckets: buckets, email: meta.offlineEmail, accountFingerprint: meta.offlineFingerprint, rawTier: meta.offlineRawTier,
                promptCredits: meta.offlinePromptCredits, flowCredits: meta.offlineFlowCredits, flexCredits: meta.offlineFlexCredits, isOfflineCached: true, now: fallbackNow
            )
            let result = liveError.map { QuotaFetchResult.fallbackWithNotice(snap, error: $0, retryAt: retryAt) } ?? .success(snap)
            let outcome: QuotaServiceFlightOutcome = (liveError == .unauthorized)
                ? .unauthorized
                : .offlineFallback(rateLimitRetryAt: liveError == .rateLimited ? retryAt : nil)
            completion(result, outcome, liveError == .unauthorized ? nil : (snap, liveError, retryAt))
            return
        }
        switch liveError {
        case .unauthorized:
            completion(.unauthorized(identity: observedIdentity), .unauthorized, nil)
        case .rateLimited:
            completion(.rateLimited(identity: observedIdentity), .rateLimited(retryAt: retryAt ?? Date().addingTimeInterval(60)), nil)
        case .decodeFailure:
            completion(.decodeFailure(identity: observedIdentity), .otherFailure, nil)
        case .networkFailure:
            completion(.networkFailure(identity: observedIdentity), .otherFailure, nil)
        case nil:
            completion(.noToken, .noToken, nil)
        }
    }

    private enum LivePAOutcome {
        case live(buckets: [AGYModelQuotaBucket], tier: String?, rateLimitRetryAt: Date?)
        case rateLimited(Date), unauthorized, networkFailure, decodeFailure
    }

    private func fetchLiveCloudCodeQuota(bearerToken: String, meta: FetchMeta, epoch: UInt64, completion: @escaping (LivePAOutcome) -> Void) {
        guard isEpochCurrent(epoch, for: .antigravity) else { return }
        postJSON(url: loadCodeAssistURL, bearerToken: bearerToken, body: ["metadata": ["ideType": "ANTIGRAVITY", "pluginType": "GEMINI"]]) { [weak self] lcaData, lcaHTTP in
            guard let self = self, self.isEpochCurrent(epoch, for: .antigravity) else { return }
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
                guard self.isEpochCurrent(epoch, for: .antigravity) else { return }
                let (models, summary, statuses, dl) = stateLock.withLock { (mData, sData, [mSt, sSt], deadline) }
                var merged = AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: models, quotaSummaryData: summary)
                let detailed = LiveQuotaHTTPOutcome.classifyLiveHTTPDetailed(hasMergedBuckets: !merged.isEmpty, statuses: statuses, rateLimitDeadline: dl)
                switch detailed.outcome {
                case .live:
                    if !AGYQuotaParser.hasGeminiWeeklyBucket(merged),
                       !statuses.contains(429),
                       CoreKit.nonEmpty(meta.auth.verifiedEmail) != nil,
                       case .data(let cli) = AGYStateStore.fetchCLIUsageJSON() {
                        // Verify account ownership from the actual `/usage` output itself — never trust pre-call historical logs (R4 P0-2).
                        merged = AGYAuthResolutionLogic.mergeVerifiedCLISupplement(
                            availableModelsData: models,
                            quotaSummaryData: summary,
                            auth: meta.auth,
                            cliUsageData: cli
                        )
                    }
                    completion(.live(buckets: merged, tier: lca.tier, rateLimitRetryAt: detailed.partialRateLimitDeadline))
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
        buckets: [AGYModelQuotaBucket], email: String?, accountFingerprint: String? = nil, rawTier: String?,
        promptCredits: Int?, flowCredits: Int?, flexCredits: Int?, isOfflineCached: Bool, now: Date
    ) -> OAuthUsage {
        let prettyTier = prettyPlanTier(rawTier)
        let planSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: buckets,
            email: email,
            accountFingerprint: accountFingerprint,
            planTier: prettyTier,
            promptCredits: promptCredits,
            flowCredits: flowCredits,
            flexCredits: flexCredits,
            isOfflineCached: isOfflineCached,
            now: now
        )
        func iso(_ d: Date?) -> String? { (d.map { $0 > now } == true) ? OAuthUsage.formatISO(d) : nil }
        let legacyScopedInputs = planSnap.agyGeminiWeekly + planSnap.agyPartnerWeekly + planSnap.scopedLimits
        let scoped = legacyScopedInputs.map { lim in
            OAuthUsageLimit(
                kind: lim.durationTag == "7D" ? "weekly_scoped" : nil,
                group: lim.durationTag == "7D" ? "weekly" : nil,
                percent: lim.utilization,
                resets_at: iso(lim.resetsAt),
                scope: OAuthLimitScope(model: OAuthLimitModel(id: lim.id, display_name: lim.displayName ?? lim.label)),
                is_active: true
            )
        }
        return OAuthUsage(
            five_hour: planSnap.fiveHour.map {
                OAuthUsageWindow(utilization: $0.utilization, resets_at: iso($0.resetsAt), label: $0.label ?? $0.displayName)
            } ?? OAuthUsageWindow(utilization: 0, resets_at: nil, label: nil),
            seven_day: planSnap.sevenDay.map {
                OAuthUsageWindow(utilization: $0.utilization, resets_at: iso($0.resetsAt), label: $0.label ?? $0.displayName)
            } ?? OAuthUsageWindow(utilization: 0, resets_at: nil, label: nil),
            limits: scoped.isEmpty ? nil : OAuthLimitList(items: scoped),
            accountEmail: email, planTier: prettyTier,
            promptCredits: promptCredits, flowCredits: flowCredits, flexCredits: flexCredits,
            isOfflineCached: isOfflineCached,
            planSnapshot: planSnap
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
