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
            let parsed: (email: String?, tier: String?)
            if let hit = logLock.withLock({ logCache[path] }), hit.mtime == st.mtime, hit.size == st.size {
                parsed = (hit.email, hit.tier)
            } else if let ht = AppFS.readHeadTailData(at: path, headBytes: 256 * 1024, tailBytes: 256 * 1024) {
                let head = String(decoding: ht.head, as: UTF8.self)
                parsed = AGYQuotaParser.parseCLILogAccountInfo(ht.size <= 512 * 1024 ? head : head + "\n" + String(decoding: ht.tail, as: UTF8.self))
                logLock.withLock {
                    if logCache.count > 16 { logCache.removeAll(keepingCapacity: true) }
                    logCache[path] = (st.mtime, st.size, parsed.email, parsed.tier)
                }
            } else { continue }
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

    private let ttl: TimeInterval = 60
    private var cached: (quota: OAuthUsage, at: Date, liveError: CoreQuotaError?, retryAt: Date?)?
    private var cooldown = QuotaCooldownState()
    private let lock = NSLock()
    private let workQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.quota.work", qos: .utility)
    private let probeQueue = DispatchQueue(label: "com.kuen54.AGYMonitor.quota.probe", qos: .utility, attributes: .concurrent)
    private var fetchGate = QuotaFetchGate()
    private var activeCompletions: [(QuotaFetchResult) -> Void] = []
    private var queuedForcedCompletions: [(QuotaFetchResult) -> Void] = []
    private var tokenPresence = TokenPresenceProbeState(ttl: 60)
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
        source == .antigravity ? hasOAuthToken : false
    }

    @discardableResult
    func probeQuotaCredentialNow(for source: AgentSource) -> Bool {
        source == .antigravity ? probeTokenPresenceNow() : false
    }

    func lastSuccessAt(for source: AgentSource) -> Date? {
        source == .antigravity ? lastSuccessAt : nil
    }

    func rateLimitCooldownUntil(for source: AgentSource) -> Date? {
        source == .antigravity ? rateLimitCooldownUntil : nil
    }

    func fetch(source: AgentSource, forceRefresh: Bool = false, completion: @escaping (QuotaFetchResult) -> Void) {
        if source == .antigravity {
            fetch(forceRefresh: forceRefresh, completion: completion)
        } else {
            DispatchQueue.main.async { completion(.noToken) }
        }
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
