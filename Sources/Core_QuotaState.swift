import Foundation

// Plan quota, auth, 429 cooldown, fetch coalescing, generation guard & SWR token probe.
public enum CoreQuotaError: String, Equatable, Sendable { case unauthorized, rateLimited, networkFailure, decodeFailure }
public enum QuotaSource: String, Equatable, Sendable { case live, offlineCache }
public enum QuotaRefreshNotice: Equatable, Sendable { case none, rateLimited(retryAt: Date?), staleError(CoreQuotaError) }

public enum CodexQuotaObservation: Equatable, Sendable {
    case unobserved, observed, staleExpired

    static func window(resetAt: Date?, now: Date) -> Self {
        if let resetAt, resetAt <= now { return .staleExpired }
        return .observed
    }
}

/// The OAuth hint and the log snapshot have no verified account binding.
public struct CodexQuotaUsage: Equatable, Sendable {
    public enum Credits: Equatable, Sendable {
        case unlimited
        case metered(Decimal?)
    }

    public struct Window: Equatable, Sendable {
        public let limitId: String
        public let slot: Int
        public let displayName: String
        public let isMain: Bool
        public let usedPercent: Double
        public let windowMinutes: Int
        public let resetAt: Date?
        public let sampledAt: Date?
        public let observation: CodexQuotaObservation
        public let isFallbackTimestamp: Bool

        public init(
            limitId: String,
            slot: Int,
            displayName: String,
            isMain: Bool,
            usedPercent: Double,
            windowMinutes: Int,
            resetAt: Date?,
            sampledAt: Date?,
            observation: CodexQuotaObservation,
            isFallbackTimestamp: Bool = false
        ) {
            self.limitId = limitId
            self.slot = slot
            self.displayName = displayName
            self.isMain = isMain
            self.usedPercent = usedPercent
            self.windowMinutes = windowMinutes
            self.resetAt = resetAt
            self.sampledAt = sampledAt
            self.observation = observation
            self.isFallbackTimestamp = isFallbackTimestamp
        }

        public var trackKey: String { "codex:\(limitId):\(slot):\(windowMinutes)" }
        public var durationSeconds: TimeInterval { Double(windowMinutes) * 60 }
        public var durationTag: String {
            if windowMinutes.isMultiple(of: 1440) { return "\(windowMinutes / 1440)D" }
            if windowMinutes.isMultiple(of: 60) { return "\(windowMinutes / 60)H" }
            return "\(windowMinutes)M"
        }

        public func observation(at now: Date) -> CodexQuotaObservation {
            observation == .observed ? .window(resetAt: resetAt, now: now) : observation
        }

        public func remainingPercent(at now: Date) -> Double? {
            observation(at: now) == .observed ? 100 - usedPercent : nil
        }
    }

    public let windows: [Window]
    public let sampledAt: Date?
    public let planTier: String?
    public let authPlanTier: String?
    public let accountEmail: String?
    public let credits: Credits?
    public let limitReasons: [CodexLimitReason]
    public let isFallbackTimestamp: Bool

    public init(
        windows: [Window],
        sampledAt: Date?,
        planTier: String?,
        authPlanTier: String?,
        accountEmail: String?,
        credits: Credits?,
        limitReasons: [CodexLimitReason],
        isFallbackTimestamp: Bool = false
    ) {
        self.windows = windows
        self.sampledAt = sampledAt
        self.planTier = planTier
        self.authPlanTier = authPlanTier
        self.accountEmail = accountEmail
        self.credits = credits
        self.limitReasons = limitReasons
        self.isFallbackTimestamp = isFallbackTimestamp
    }

    public func observation(at now: Date) -> CodexQuotaObservation {
        if windows.isEmpty { return .unobserved }
        return windows.contains { $0.observation(at: now) == .observed } ? .observed : .staleExpired
    }

    public func primaryWindow(at now: Date) -> Window? {
        let current = windows.filter { $0.isMain && $0.observation(at: now) == .observed }
        return current.first { $0.windowMinutes == 300 } ?? current.first
    }
}

public enum QuotaPhase<Snapshot: Equatable & Sendable>: Equatable, Sendable {
    case noAccount, loading
    case ready(snapshot: Snapshot, source: QuotaSource, updatedAt: Date?, notice: QuotaRefreshNotice, isRefreshing: Bool)
    case failed(error: CoreQuotaError, retryAt: Date?)

    public static func ready(snapshot: Snapshot, source: QuotaSource, updatedAt: Date?, notice: QuotaRefreshNotice) -> QuotaPhase<Snapshot> {
        .ready(snapshot: snapshot, source: source, updatedAt: updatedAt, notice: notice, isRefreshing: false)
    }
    public var hasAccountSurface: Bool {
        if case .noAccount = self { return false }
        return true
    }
    public var isLoading: Bool {
        switch self {
        case .loading: true
        case .ready(_, _, _, _, let r): r
        case .noAccount, .failed: false
        }
    }
    public var isRefreshing: Bool {
        if case .ready(_, _, _, _, let r) = self { return r }
        return false
    }
    public var snapshot: Snapshot? {
        if case .ready(let s, _, _, _, _) = self { return s }
        return nil
    }
    public var error: CoreQuotaError? {
        switch self {
        case .failed(let e, _): e
        case .ready(_, _, _, .rateLimited, _): .rateLimited
        case .ready(_, _, _, .staleError(let e), _): e
        case .ready(_, _, _, .none, _), .noAccount, .loading: nil
        }
    }
    public var retryAt: Date? {
        switch self {
        case .failed(_, let r), .ready(_, _, _, .rateLimited(let r), _): r
        case .ready, .noAccount, .loading: nil
        }
    }
    public var updatedAt: Date? {
        if case .ready(_, _, let u, _, _) = self { return u }
        return nil
    }
    public var isOfflineCached: Bool {
        if case .ready(_, .offlineCache, _, _, _) = self { return true }
        return false
    }
    public func mapSnapshot<T: Equatable & Sendable>(_ transform: (Snapshot) -> T) -> QuotaPhase<T> {
        switch self {
        case .noAccount: return .noAccount
        case .loading: return .loading
        case .ready(let s, let src, let u, let n, let r):
            return .ready(snapshot: transform(s), source: src, updatedAt: u, notice: n, isRefreshing: r)
        case .failed(let e, let r):
            return .failed(error: e, retryAt: r)
        }
    }
}

public struct QuotaCooldownState: Equatable, Sendable {
    public private(set) var rateLimitedUntil: Date?
    public init(rateLimitedUntil: Date? = nil) { self.rateLimitedUntil = rateLimitedUntil }
    public mutating func recordRateLimit(until: Date) { rateLimitedUntil = rateLimitedUntil.map { max($0, until) } ?? until }
    public mutating func recordLiveSuccess() { rateLimitedUntil = nil }
    public mutating func recordOfflineFallback() {}
    public func activeDeadline(at now: Date = Date()) -> Date? { rateLimitedUntil.flatMap { $0 > now ? $0 : nil } }
    public func isCoolingDown(at now: Date = Date()) -> Bool { activeDeadline(at: now) != nil }
}

public enum LiveQuotaHTTPOutcome: Equatable, Sendable {
    case live, rateLimited(retryAt: Date), unauthorized, networkFailure, decodeFailure
    public static func classifyLiveHTTP(
        hasMergedBuckets: Bool, statuses: [Int], rateLimitDeadline: Date?, defaultDeadline: Date = Date().addingTimeInterval(60)
    ) -> LiveQuotaHTTPOutcome {
        if hasMergedBuckets { return .live }
        if statuses.contains(429) { return .rateLimited(retryAt: rateLimitDeadline ?? defaultDeadline) }
        if statuses.contains(401) || statuses.contains(403) { return .unauthorized }
        return statuses.contains(200) ? .decodeFailure : .networkFailure
    }

    /// Preserves partial 429 cooldown deadline when one endpoint succeeded (200) and a sibling returned 429 (R2 P1-3).
    public static func classifyLiveHTTPDetailed(
        hasMergedBuckets: Bool, statuses: [Int], rateLimitDeadline: Date?, defaultDeadline: Date = Date().addingTimeInterval(60)
    ) -> (outcome: LiveQuotaHTTPOutcome, partialRateLimitDeadline: Date?) {
        let outcome = classifyLiveHTTP(
            hasMergedBuckets: hasMergedBuckets,
            statuses: statuses,
            rateLimitDeadline: rateLimitDeadline,
            defaultDeadline: defaultDeadline
        )
        let partial429: Date? = (hasMergedBuckets && statuses.contains(429)) ? (rateLimitDeadline ?? defaultDeadline) : nil
        return (outcome, partial429)
    }
}

public enum AGYCredentialOrigin: Equatable, Sendable {
    case env, keychain, desktop, oauthFile, none
}

public struct AGYResolvedAuth: Equatable, Sendable {
    public let token: String?
    public let verifiedEmail: String?
    public let origin: AGYCredentialOrigin
    public let hadExpiredKeychainAuth: Bool

    public init(
        token: String?,
        verifiedEmail: String?,
        origin: AGYCredentialOrigin,
        hadExpiredKeychainAuth: Bool
    ) {
        self.token = CoreKit.nonEmpty(token)
        self.verifiedEmail = CoreKit.nonEmpty(verifiedEmail)
        self.origin = origin
        self.hadExpiredKeychainAuth = hadExpiredKeychainAuth
    }
}

public struct AGYDesktopDBRecord: Equatable, Sendable {
    public let userStatus: AGYDecodedUserStatus?
    public let modelCredits: Int?
    public let accessToken: String?

    public init(
        userStatus: AGYDecodedUserStatus? = nil,
        modelCredits: Int? = nil,
        accessToken: String? = nil
    ) {
        self.userStatus = userStatus
        self.modelCredits = modelCredits
        self.accessToken = CoreKit.nonEmpty(accessToken)
    }

    public var hasBuckets: Bool {
        userStatus?.buckets.isEmpty == false
    }

    public var hasAnyData: Bool {
        userStatus != nil || modelCredits != nil || accessToken != nil
    }
}

public struct AGYCLILogAccountRecord: Equatable, Sendable {
    public let email: String?
    public let tier: String?

    public init(email: String? = nil, tier: String? = nil) {
        self.email = CoreKit.nonEmpty(email)
        self.tier = CoreKit.nonEmpty(tier)
    }
}

/// Pure-Core credential identity & cross-account fallback policy for Antigravity (R2 P0-3, R3 P0-2, R4 P0-2).
public enum AGYAuthResolutionLogic {
    /// Selects the newest CLI log account record without ever stitching one account's email
    /// to a different account's (or unattributed) tier from another log file (R4 P0-2).
    /// Input `records` is ordered newest-mtime first.
    public static func selectCLILogAccount(_ records: [AGYCLILogAccountRecord]) -> AGYCLILogAccountRecord {
        guard let primaryIdx = records.firstIndex(where: { $0.email != nil }) else {
            return AGYCLILogAccountRecord()
        }
        let primary = records[primaryIdx]
        if let tier = primary.tier {
            return AGYCLILogAccountRecord(email: primary.email, tier: tier)
        }
        // Only fill a missing tier from older logs whose verified email matches `primary.email`.
        // Stop on an explicit account switch and skip logs without a verified email.
        for rec in records.dropFirst(primaryIdx + 1) {
            if let otherEmail = rec.email {
                guard emailsMatchVerified(otherEmail, primary.email) else { break }
                if let tier = rec.tier {
                    return AGYCLILogAccountRecord(email: primary.email, tier: tier)
                }
            }
        }
        return AGYCLILogAccountRecord(email: primary.email, tier: nil)
    }

    /// Merges a CLI `/usage` supplement into live AGY buckets ONLY when the `/usage` payload itself
    /// carries a verified account email matching `auth.verifiedEmail` — never trusting pre-call historical CLI logs (R4 P0-2).
    public static func mergeVerifiedCLISupplement(
        availableModelsData: Data?,
        quotaSummaryData: Data?,
        auth: AGYResolvedAuth,
        cliUsageData: Data
    ) -> [AGYModelQuotaBucket] {
        let payload = AGYQuotaParser.parseCLIUsagePayload(cliUsageData)
        guard canMergeCLISupplement(auth: auth, cliEmail: payload.accountEmail) else {
            return AGYQuotaParser.mergeLiveQuotaBuckets(
                availableModelsData: availableModelsData,
                quotaSummaryData: quotaSummaryData
            )
        }
        return AGYQuotaParser.mergeLiveQuotaBuckets(
            availableModelsData: availableModelsData,
            quotaSummaryData: quotaSummaryData,
            aicodeQuotaData: nil,
            cliUsageData: cliUsageData
        )
    }
    /// Selects a single Desktop `state.vscdb` record without ever mixing token, email,
    /// credits, or buckets across two different database files (R3 P0-2).
    /// Input `records` is ordered newest-mtime first.
    public static func selectDesktopRecord(_ records: [AGYDesktopDBRecord]) -> AGYDesktopDBRecord {
        if let withToken = records.first(where: { $0.accessToken != nil }) {
            return withToken
        }
        if let withBuckets = records.first(where: { $0.hasBuckets }) {
            return withBuckets
        }
        if let withData = records.first(where: { $0.hasAnyData }) {
            return withData
        }
        return AGYDesktopDBRecord()
    }

    /// True only when both emails are non-empty and case-insensitively equal.
    public static func emailsMatchVerified(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let a = CoreKit.nonEmpty(lhs),
              let b = CoreKit.nonEmpty(rhs) else { return false }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }

    /// Resolves the active live credential without ever pairing an expired Keychain account's email
    /// with a fallback Desktop/env/file token belonging to another account.
    public static func resolve(
        envToken: String?,
        keychainToken: String?,
        keychainEmail: String?,
        keychainExpired: Bool,
        desktopToken: String?,
        desktopEmail: String?,
        oauthFileToken: String?
    ) -> AGYResolvedAuth {
        if let env = CoreKit.nonEmpty(envToken) {
            return AGYResolvedAuth(token: env, verifiedEmail: nil, origin: .env, hadExpiredKeychainAuth: false)
        }
        if let kcTok = CoreKit.nonEmpty(keychainToken), !keychainExpired {
            return AGYResolvedAuth(token: kcTok, verifiedEmail: keychainEmail, origin: .keychain, hadExpiredKeychainAuth: false)
        }
        if let deskTok = CoreKit.nonEmpty(desktopToken) {
            return AGYResolvedAuth(token: deskTok, verifiedEmail: desktopEmail, origin: .desktop, hadExpiredKeychainAuth: false)
        }
        if let fileTok = CoreKit.nonEmpty(oauthFileToken) {
            return AGYResolvedAuth(token: fileTok, verifiedEmail: nil, origin: .oauthFile, hadExpiredKeychainAuth: false)
        }
        return AGYResolvedAuth(token: nil, verifiedEmail: nil, origin: .none, hadExpiredKeychainAuth: keychainExpired)
    }

    /// CLI `/usage` supplements and CLI log tier metadata may only merge into live API results
    /// when BOTH the active live credential and the CLI account have verified matching emails (R3 P0-2).
    public static func canMergeCLISupplement(auth: AGYResolvedAuth, cliEmail: String?) -> Bool {
        emailsMatchVerified(auth.verifiedEmail, cliEmail)
    }

    /// Desktop cached credits and plan tier may only attach to a live result when the live credential
    /// originated from that same Desktop store OR its verified email matches the Desktop email (R3 P0-2).
    public static func canAttachDesktopMetadata(auth: AGYResolvedAuth, desktopEmail: String?) -> Bool {
        if auth.origin == .desktop { return true }
        return emailsMatchVerified(auth.verifiedEmail, desktopEmail)
    }

    /// Offline fallback to Desktop cache is allowed when no live credential existed (`.none`),
    /// when the live credential came from Desktop itself (`.desktop`), or when verified emails match (R3 P0-2).
    public static func canFallbackToDesktopOffline(auth: AGYResolvedAuth, desktopEmail: String?) -> Bool {
        if auth.origin == .desktop || auth.origin == .none { return true }
        return emailsMatchVerified(auth.verifiedEmail, desktopEmail)
    }

    /// Preserves an original `.unauthorized` failure even if a subsequent CLI probe times out.
    public static func effectiveErrorAfterCLITimeout(priorError: CoreQuotaError?) -> CoreQuotaError {
        priorError == .unauthorized ? .unauthorized : .networkFailure
    }
}

public enum QuotaStateEvent<Snapshot: Equatable & Sendable>: Equatable, Sendable {
    case tokenPresenceChanged(Bool), beginFetch
    case fetched(Snapshot, source: QuotaSource, at: Date, notice: QuotaRefreshNotice)
    case fetchFailed(CoreQuotaError, retryAt: Date?, at: Date), cooldownExpired(now: Date)
}

public enum QuotaStateReducer {
    public static func reduce<Snapshot: Equatable & Sendable>(_ phase: QuotaPhase<Snapshot>, event: QuotaStateEvent<Snapshot>) -> QuotaPhase<Snapshot> {
        switch event {
        case .tokenPresenceChanged(false): return .noAccount
        case .tokenPresenceChanged(true):
            if case .noAccount = phase { return .loading }
            return phase
        case .beginFetch:
            if case .ready(let s, let src, let u, let n, _) = phase {
                return .ready(snapshot: s, source: src, updatedAt: u, notice: n, isRefreshing: true)
            }
            return .loading
        case .fetched(let s, let src, let at, let n):
            return .ready(snapshot: s, source: src, updatedAt: at, notice: n, isRefreshing: false)
        case .fetchFailed(let err, let retryAt, _):
            if case .ready(let s, let src, let u, _, _) = phase {
                if err == .unauthorized && src == .live { return .failed(error: .unauthorized, retryAt: nil) }
                return .ready(snapshot: s, source: src, updatedAt: u, notice: err == .rateLimited ? .rateLimited(retryAt: retryAt) : .staleError(err), isRefreshing: false)
            }
            return .failed(error: err, retryAt: retryAt)
        case .cooldownExpired(let now):
            switch phase {
            case .ready(let s, let src, let u, .rateLimited(let r?), let ref) where r <= now:
                return .ready(snapshot: s, source: src, updatedAt: u, notice: .none, isRefreshing: ref)
            case .failed(.rateLimited, let r?) where r <= now:
                return .failed(error: .rateLimited, retryAt: nil)
            default: return phase
            }
        }
    }

    /// Drops a prior account's `.ready` snapshot when a different credential identity is observed
    /// so subsequent 429 / network failures never leave the old account's balance/ETA on screen (R2 P0-4).
    public static func phaseAfterAccountBoundaryChange<Snapshot: Equatable & Sendable>(
        _ phase: QuotaPhase<Snapshot>
    ) -> QuotaPhase<Snapshot> {
        if case .ready = phase { return .loading }
        return phase
    }

    /// Distinguishes a confirmed logout transition (from an active account/loading/failed surface or active fetch)
    /// from repeated negative presence checks while already signed out (`.noAccount`) (R3 P1-2).
    public static func isConfirmedLogoutTransition<Snapshot: Equatable & Sendable>(
        phase: QuotaPhase<Snapshot>,
        hasActiveFetch: Bool
    ) -> Bool {
        phase != .noAccount || hasActiveFetch
    }

    public static func shouldAutoRefreshOnTabEntry<Snapshot: Equatable & Sendable>(
        phase: QuotaPhase<Snapshot>, cooldownUntil: Date?, now: Date = Date(), minFreshInterval: TimeInterval = 30
    ) -> Bool {
        if phase.isLoading || (cooldownUntil.map { $0 > now } == true) || (phase.retryAt.map { $0 > now } == true) { return false }
        return phase.updatedAt.map { now.timeIntervalSince($0) > minFreshInterval } ?? true
    }

    public static let defaultTabEntryFreshIntervals: [AgentSource: TimeInterval] = [
        .antigravity: 60,
        .codex: 30,
        .claudeCode: 300,
    ]

    public static func sourcesNeedingAutoRefreshOnTabEntry<Snapshot: Equatable & Sendable>(
        orderedSources: [AgentSource],
        phases: [AgentSource: QuotaPhase<Snapshot>],
        cooldowns: [AgentSource: Date?],
        now: Date = Date(),
        minFreshInterval: TimeInterval? = nil,
        minFreshIntervals: [AgentSource: TimeInterval] = defaultTabEntryFreshIntervals
    ) -> [AgentSource] {
        orderedSources.filter { src in
            let fresh = minFreshInterval ?? minFreshIntervals[src] ?? 30
            return shouldAutoRefreshOnTabEntry(
                phase: phases[src] ?? .noAccount,
                cooldownUntil: cooldowns[src] ?? nil,
                now: now,
                minFreshInterval: fresh
            )
        }
    }
}

// MARK: - Per-Source Authorization-Epoch Fetch Coordinator (P0-4 & P1-3)

public enum QuotaServiceGateDecision: Equatable, Sendable {
    case dropStaleEpoch
    case serveCache
    case serveCooldown(retryAt: Date)
    case startNetworkFetch(force: Bool)
    case coalesceIntoInFlight(queueForForcedFollowUp: Bool)
}

public enum QuotaServiceFlightOutcome: Equatable, Sendable {
    case liveSuccess
    case livePartialRateLimited(retryAt: Date)
    case offlineFallback(rateLimitRetryAt: Date? = nil)
    case noToken
    case unauthorized
    case rateLimited(retryAt: Date)
    case otherFailure
}

public enum QuotaSourceInvalidationReason: Equatable, Sendable {
    case sourceDisabled
    case confirmedLogout
}

public enum QuotaServiceCompletionDecision: Equatable, Sendable {
    case dropStaleEpoch
    case deliver
    case deliverAndStartForcedFollowUp
    case deliverAndCooldownFollowUp(retryAt: Date, observedIdentity: PlanAccountIdentity?)
}

/// Pure-Core per-source service gate binding cache, in-flight coalescing, and completion delivery
/// to a monotonic `authorizationEpoch`, while preserving active 429 cooldown across disable/re-enable.
public struct QuotaServiceSourceGate: Equatable, Sendable {
    public private(set) var authorizationEpoch: UInt64
    public private(set) var activeFlightEpoch: UInt64?
    public private(set) var fetchGate: QuotaFetchGate
    public private(set) var cooldown: QuotaCooldownState
    public private(set) var cachedAt: Date?
    public private(set) var cachedEpoch: UInt64?
    public private(set) var lastObservedIdentity: PlanAccountIdentity?

    public init(authorizationEpoch: UInt64 = 1) {
        self.authorizationEpoch = max(1, authorizationEpoch)
        self.activeFlightEpoch = nil
        self.fetchGate = QuotaFetchGate()
        self.cooldown = QuotaCooldownState()
        self.cachedAt = nil
        self.cachedEpoch = nil
        self.lastObservedIdentity = nil
    }

    public func activeCooldownDeadline(at now: Date = Date()) -> Date? {
        cooldown.activeDeadline(at: now)
    }

    public var hasValidCacheForCurrentEpoch: Bool {
        cachedAt != nil && cachedEpoch == authorizationEpoch
    }

    @discardableResult
    public mutating func invalidateAuthorization() -> UInt64 {
        authorizationEpoch &+= 1
        if authorizationEpoch == 0 { authorizationEpoch = 1 }
        activeFlightEpoch = nil
        fetchGate.reset()
        cachedAt = nil
        cachedEpoch = nil
        lastObservedIdentity = nil
        // Preserve `cooldown` so disabling & re-enabling cannot bypass an active server 429 window.
        return authorizationEpoch
    }

    public mutating func clearCache() {
        cachedAt = nil
        cachedEpoch = nil
    }

    /// Records the credential identity observed in the current authorization epoch, clearing any prior
    /// account's cached snapshot on mismatch while preserving active 429 cooldown (R3 P0-3).
    @discardableResult
    public mutating func recordObservedIdentity(_ identity: PlanAccountIdentity, epoch: UInt64) -> Bool {
        guard epoch == authorizationEpoch else { return false }
        let changed = lastObservedIdentity != nil && lastObservedIdentity != identity
        if changed {
            clearCache()
        }
        lastObservedIdentity = identity
        return changed
    }

    public mutating func request(
        epoch: UInt64,
        force: Bool,
        bypassCache: Bool = false,
        ttl: TimeInterval,
        now: Date = Date()
    ) -> QuotaServiceGateDecision {
        guard epoch == authorizationEpoch else { return .dropStaleEpoch }
        if let until = cooldown.activeDeadline(at: now) {
            return .serveCooldown(retryAt: until)
        }
        // Coalesce into an already-running flight BEFORE serving TTL cache so a normal refresh
        // inside TTL can never swallow an in-flight forced refresh (R2 P0-5).
        if activeFlightEpoch == epoch && fetchGate.isInFlight {
            let wasCurrentForce = fetchGate.currentForce
            _ = fetchGate.request(force: force, cacheTimestamp: nil, ttl: ttl, cooldownDeadline: nil, now: now)
            return .coalesceIntoInFlight(queueForForcedFollowUp: force && !wasCurrentForce)
        }
        if !force && !bypassCache, cachedEpoch == authorizationEpoch, let at = cachedAt, now.timeIntervalSince(at) < ttl {
            return .serveCache
        }
        if activeFlightEpoch != epoch {
            fetchGate.reset()
            activeFlightEpoch = nil
        }
        let wasCurrentForce = fetchGate.currentForce
        switch fetchGate.request(force: force, cacheTimestamp: nil, ttl: ttl, cooldownDeadline: nil, now: now) {
        case .serveCache:
            return .serveCache
        case .serveCooldown(let until):
            return .serveCooldown(retryAt: until)
        case .startNetworkFetch(let f):
            activeFlightEpoch = epoch
            return .startNetworkFetch(force: f)
        case .coalesceIntoInFlight:
            return .coalesceIntoInFlight(queueForForcedFollowUp: force && !wasCurrentForce)
        }
    }

    public mutating func completeInFlight(
        epoch: UInt64,
        outcome: QuotaServiceFlightOutcome,
        observedIdentity: PlanAccountIdentity? = nil,
        now: Date = Date()
    ) -> QuotaServiceCompletionDecision {
        guard epoch == authorizationEpoch, activeFlightEpoch == epoch else {
            return .dropStaleEpoch
        }
        if let id = observedIdentity {
            _ = recordObservedIdentity(id, epoch: epoch)
        }
        switch outcome {
        case .liveSuccess:
            cachedAt = now
            cachedEpoch = epoch
            cooldown.recordLiveSuccess()
        case .livePartialRateLimited(let dl):
            cachedAt = now
            cachedEpoch = epoch
            cooldown.recordRateLimit(until: dl)
        case .offlineFallback(let rl):
            cachedAt = now
            cachedEpoch = epoch
            if let dl = rl {
                cooldown.recordRateLimit(until: dl)
            } else {
                cooldown.recordOfflineFallback()
            }
        case .noToken, .unauthorized:
            cachedAt = nil
            cachedEpoch = nil
        case .rateLimited(let until):
            cooldown.recordRateLimit(until: until)
        case .otherFailure:
            break
        }
        let runFollowUp = fetchGate.complete()
        if runFollowUp {
            if let until = cooldown.activeDeadline(at: now) {
                fetchGate.reset()
                activeFlightEpoch = nil
                return .deliverAndCooldownFollowUp(retryAt: until, observedIdentity: observedIdentity ?? lastObservedIdentity)
            }
            return .deliverAndStartForcedFollowUp
        }
        activeFlightEpoch = nil
        return .deliver
    }
}

public struct QuotaFetchGenerationState: Equatable, Sendable {
    public private(set) var generation: UInt64
    public private(set) var activeGeneration: UInt64?
    public private(set) var activeIsForced: Bool = false
    public var hasActiveFetch: Bool { activeGeneration != nil }
    public init(generation: UInt64 = 0, activeGeneration: UInt64? = nil) { (self.generation, self.activeGeneration) = (generation, activeGeneration) }

    private mutating func bump() {
        generation &+= 1
        if generation == 0 { generation = 1 }
    }
    /// True when an active fetch is already running and a weaker non-forced request should not
    /// bump generation and swallow the in-flight response (R2 P0-5).
    public func shouldCoalesceIntoActiveFetch(force: Bool, bypassCache: Bool) -> Bool {
        activeGeneration != nil && !force && !bypassCache
    }
    @discardableResult
    public mutating func beginFetch(force: Bool = false) -> UInt64 {
        bump()
        activeGeneration = generation
        activeIsForced = force
        return generation
    }
    public mutating func invalidate() {
        bump()
        activeGeneration = nil
        activeIsForced = false
    }
    public func isCurrent(_ gen: UInt64) -> Bool { activeGeneration == gen && generation == gen }
    @discardableResult
    public mutating func complete(_ gen: UInt64) -> Bool {
        guard isCurrent(gen) else { return false }
        activeGeneration = nil
        activeIsForced = false
        return true
    }
}

public enum QuotaFetchDecision: Equatable, Sendable {
    case serveCache, serveCooldown(retryAt: Date), startNetworkFetch(force: Bool), coalesceIntoInFlight
}

public struct QuotaFetchGate: Equatable, Sendable {
    public private(set) var isInFlight = false
    public private(set) var currentForce = false
    public private(set) var pendingForcedFollowUp = false
    public init() {}

    public mutating func request(force: Bool, cacheTimestamp: Date?, ttl: TimeInterval, cooldownDeadline: Date?, now: Date = Date()) -> QuotaFetchDecision {
        if let until = cooldownDeadline, until > now { return .serveCooldown(retryAt: until) }
        if !force, let cachedAt = cacheTimestamp, now.timeIntervalSince(cachedAt) < ttl { return .serveCache }
        if !isInFlight {
            (isInFlight, currentForce, pendingForcedFollowUp) = (true, force, false)
            return .startNetworkFetch(force: force)
        }
        if force && !currentForce { pendingForcedFollowUp = true }
        return .coalesceIntoInFlight
    }
    public mutating func complete() -> Bool {
        if pendingForcedFollowUp {
            (isInFlight, currentForce, pendingForcedFollowUp) = (true, true, false)
            return true
        }
        (isInFlight, currentForce) = (false, false)
        return false
    }
    public mutating func reset() { (isInFlight, currentForce, pendingForcedFollowUp) = (false, false, false) }
}

public enum TokenPresenceAction: Equatable, Sendable { case returnCached(Bool), returnCachedAndRevalidate(Bool), probeSynchronously }

public struct TokenPresenceProbeState: Equatable, Sendable {
    public private(set) var cachedValue: Bool?
    public private(set) var cachedAt: Date?
    public private(set) var isRevalidating = false
    public private(set) var generation = 0
    public let ttl: TimeInterval
    public init(ttl: TimeInterval = 60) { self.ttl = ttl }

    public mutating func evaluate(now: Date = Date()) -> TokenPresenceAction {
        guard let value = cachedValue, let at = cachedAt else { return .probeSynchronously }
        if now.timeIntervalSince(at) < ttl || isRevalidating { return .returnCached(value) }
        isRevalidating = true
        generation += 1
        return .returnCachedAndRevalidate(value)
    }
    public mutating func recordResult(_ value: Bool, at now: Date = Date()) {
        generation += 1
        (cachedValue, cachedAt, isRevalidating) = (value, now, false)
    }
    @discardableResult
    public mutating func recordRevalidatedResult(_ value: Bool, generation token: Int, at now: Date = Date()) -> Bool {
        guard isRevalidating, token > 0, token == generation else { return false }
        (cachedValue, cachedAt, isRevalidating) = (value, now, false)
        return true
    }
    public mutating func invalidate() {
        generation += 1
        (cachedValue, cachedAt, isRevalidating) = (nil, nil, false)
    }
    /// Applies source invalidation while keeping the negative presence cache after a confirmed logout
    /// so repeated panel opens do not re-scan Codex logs or hit Keychain (R3 P1-2).
    public mutating func applyInvalidation(reason: QuotaSourceInvalidationReason, at now: Date = Date()) {
        switch reason {
        case .sourceDisabled:
            invalidate()
        case .confirmedLogout:
            recordResult(false, at: now)
        }
    }
}

public struct QuotaBurnSample: Equatable, Sendable {
    public let timestamp: Date
    public let remainingPercent: Double
    public let resetsAt: Date?

    public init(timestamp: Date, remainingPercent: Double, resetsAt: Date?) {
        self.timestamp = timestamp
        self.remainingPercent = CoreKit.clamp(remainingPercent, 0.0, 100.0)
        self.resetsAt = resetsAt.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil }
    }
}

public struct QuotaBurnProjection: Equatable, Sendable {
    public let burnPctPerHour: Double
    public let projectedExhaustionAt: Date?
    public let secondsToExhaustion: TimeInterval?
    public let willExhaustBeforeReset: Bool

    public init(
        burnPctPerHour: Double,
        projectedExhaustionAt: Date?,
        secondsToExhaustion: TimeInterval?,
        willExhaustBeforeReset: Bool
    ) {
        self.burnPctPerHour = CoreKit.nonNeg(burnPctPerHour)
        self.projectedExhaustionAt = projectedExhaustionAt
        self.secondsToExhaustion = secondsToExhaustion.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        self.willExhaustBeforeReset = willExhaustBeforeReset
    }

    public static let idle = QuotaBurnProjection(
        burnPctPerHour: 0,
        projectedExhaustionAt: nil,
        secondsToExhaustion: nil,
        willExhaustBeforeReset: false
    )
}

public struct QuotaBurnProjector: Equatable, Sendable {
    public static let gemini5hKey = "gemini_5h"
    public static let claude5hKey = "claude_5h"
    public static let geminiWeeklyKey = "gemini_weekly"
    public static let claudeWeeklyKey = "claude_weekly"
    public static let agySonnetKey = "builtin:agy_sonnet"
    public static let claudeCode5hKey = "builtin:cc_5h"
    public static let claudeCodeWeeklyKey = "builtin:cc_weekly"
    public static let claudeCodeSonnetKey = "builtin:cc_sonnet"

    public static func customTrackKey(_ raw: String) -> String {
        let trimmed = CoreKit.trim(raw)
        return trimmed.isEmpty ? "" : "custom:\(trimmed)"
    }

    public static let maxSamplesPerTrack = 6
    public static let maxTracks = 16
    public static let resetShiftThresholdSeconds: TimeInterval = 60.0
    public static let remainingIncreaseResetThreshold: Double = 1.5
    public static let dedupWindowSeconds: TimeInterval = 15.0
    public static let minSlopeSpanSeconds: TimeInterval = 30.0
    public static let recentSlopeTargetSpanSeconds: TimeInterval = 300.0
    public static let recentBurstDropThresholdPercent: Double = 3.0
    public static let minBurnPctPerHourForETA: Double = 0.5

    public private(set) var tracks: [String: [QuotaBurnSample]] = [:]

    public init() {}

    public func samples(for trackKey: String) -> [QuotaBurnSample] {
        tracks[CoreKit.trim(trackKey)] ?? []
    }

    public mutating func clear(trackKey: String) {
        tracks.removeValue(forKey: CoreKit.trim(trackKey))
    }

    public mutating func clearCodexTracks() {
        tracks = tracks.filter { !$0.key.hasPrefix("codex:") }
    }

    public mutating func recordCodex(_ quota: CodexQuotaUsage, now: Date) {
        let prioritized = quota.windows
            .filter { $0.observation(at: now) == .observed && $0.sampledAt != nil && !$0.isFallbackTimestamp }
            .sorted { lhs, rhs in
                let lhsMain300 = lhs.isMain && lhs.windowMinutes == 300
                let rhsMain300 = rhs.isMain && rhs.windowMinutes == 300
                if lhsMain300 != rhsMain300 { return lhsMain300 }
                if lhs.isMain != rhs.isMain { return lhs.isMain }
                if lhs.windowMinutes != rhs.windowMinutes { return lhs.windowMinutes < rhs.windowMinutes }
                if lhs.limitId != rhs.limitId { return lhs.limitId < rhs.limitId }
                return lhs.slot < rhs.slot
            }
        let kept = Array(prioritized.prefix(Self.maxTracks))
        let keys = Set(kept.map(\.trackKey))
        tracks = tracks.filter { !$0.key.hasPrefix("codex:") || keys.contains($0.key) }
        for window in kept {
            guard let at = window.sampledAt, let remaining = window.remainingPercent(at: now) else { continue }
            record(trackKey: window.trackKey, remainingPercent: remaining, resetsAt: window.resetAt, at: at)
        }
    }

    public mutating func reset() {
        tracks.removeAll(keepingCapacity: false)
    }

    public mutating func record(
        trackKey: String,
        remainingPercent: Double,
        resetsAt: Date?,
        at timestamp: Date
    ) {
        let key = CoreKit.trim(trackKey)
        guard !key.isEmpty, remainingPercent.isFinite, timestamp.timeIntervalSince1970.isFinite else { return }
        let sample = QuotaBurnSample(timestamp: timestamp, remainingPercent: remainingPercent, resetsAt: resetsAt)

        var buf = tracks[key] ?? []
        if let prev = buf.last {
            if sample.timestamp < prev.timestamp { return }

            let resetShiftedForward: Bool = {
                guard let pr = prev.resetsAt, let nr = sample.resetsAt else { return false }
                return nr.timeIntervalSince(pr) > Self.resetShiftThresholdSeconds
            }()
            let remainingJumpedUp = (sample.remainingPercent - prev.remainingPercent) > Self.remainingIncreaseResetThreshold
            let oldWindowExpiredIntoUnused = (prev.resetsAt.map { sample.timestamp >= $0 } == true) && sample.resetsAt == nil

            if resetShiftedForward || remainingJumpedUp || oldWindowExpiredIntoUnused {
                buf = [sample]
            } else {
                let dt = sample.timestamp.timeIntervalSince(prev.timestamp)
                let sameRemaining = abs(sample.remainingPercent - prev.remainingPercent) < 1e-9
                if dt < Self.dedupWindowSeconds && sameRemaining {
                    if prev.resetsAt == nil && sample.resetsAt != nil {
                        buf[buf.count - 1] = QuotaBurnSample(
                            timestamp: prev.timestamp,
                            remainingPercent: prev.remainingPercent,
                            resetsAt: sample.resetsAt
                        )
                        tracks[key] = buf
                    }
                    return
                }
                if dt == 0 {
                    buf[buf.count - 1] = sample
                } else {
                    buf.append(sample)
                    if buf.count > Self.maxSamplesPerTrack {
                        buf.removeFirst(buf.count - Self.maxSamplesPerTrack)
                    }
                }
            }
        } else {
            if tracks.count >= Self.maxTracks, let victim = evictableTrackKey() {
                tracks.removeValue(forKey: victim)
            }
            buf = [sample]
        }
        tracks[key] = buf
    }

    public func projection(for trackKey: String, now: Date? = nil) -> QuotaBurnProjection? {
        let key = CoreKit.trim(trackKey)
        guard let buf = tracks[key], buf.count >= 2, let latest = buf.last else { return nil }
        let evalNow = now.flatMap { $0.timeIntervalSince1970.isFinite ? $0 : nil } ?? latest.timestamp
        if let resetAt = latest.resetsAt, evalNow >= resetAt { return nil }

        // Trim leading flat idle plateau (e.g. 3.5h at 100% before a Swarm burst begins)
        // while keeping at least `minSlopeSpanSeconds` of observation span.
        var startIdx = 0
        while startIdx + 1 < buf.count,
              abs(buf[startIdx + 1].remainingPercent - buf[startIdx].remainingPercent) < 1e-9,
              latest.timestamp.timeIntervalSince(buf[startIdx + 1].timestamp) >= Self.minSlopeSpanSeconds {
            startIdx += 1
        }

        let earliest = buf[startIdx]
        let spanDt = latest.timestamp.timeIntervalSince(earliest.timestamp)
        guard spanDt >= Self.minSlopeSpanSeconds else { return nil }

        let spanDrop = max(0.0, earliest.remainingPercent - latest.remainingPercent)
        let spanSlope = spanDrop / (spanDt / 3600.0)

        // Pick a recent active anchor (>= 5m span, or >= 3% multi-percent burst over >= 30s)
        // so sudden Swarm bursts after slow solo usage trigger immediate ETA warnings
        // without amplifying 1% single-poll rounding noise.
        var recentIdx = startIdx
        for idx in stride(from: buf.count - 2, through: startIdx, by: -1) {
            let dt = latest.timestamp.timeIntervalSince(buf[idx].timestamp)
            guard dt >= Self.minSlopeSpanSeconds else { continue }
            let drop = buf[idx].remainingPercent - latest.remainingPercent
            if dt >= Self.recentSlopeTargetSpanSeconds || drop >= Self.recentBurstDropThresholdPercent {
                recentIdx = idx
                break
            }
        }

        let rawBurn: Double
        if recentIdx == startIdx {
            rawBurn = spanSlope
        } else {
            let recentDt = latest.timestamp.timeIntervalSince(buf[recentIdx].timestamp)
            let recentDrop = max(0.0, buf[recentIdx].remainingPercent - latest.remainingPercent)
            let recentSlope = recentDt >= Self.minSlopeSpanSeconds ? (recentDrop / (recentDt / 3600.0)) : spanSlope
            rawBurn = 0.70 * recentSlope + 0.30 * spanSlope
        }
        let burnPctPerHour = CoreKit.nonNeg(rawBurn)

        let rem = latest.remainingPercent
        let secondsToExhaustion: TimeInterval?
        let projectedExhaustionAt: Date?
        if burnPctPerHour >= Self.minBurnPctPerHourForETA && rem > 0 {
            let secs = (rem / burnPctPerHour) * 3600.0
            if secs.isFinite && secs > 0 {
                secondsToExhaustion = secs
                projectedExhaustionAt = evalNow.addingTimeInterval(secs)
            } else {
                secondsToExhaustion = nil
                projectedExhaustionAt = nil
            }
        } else {
            secondsToExhaustion = nil
            projectedExhaustionAt = nil
        }

        let willExhaustBeforeReset: Bool = {
            guard let eta = projectedExhaustionAt, let resetAt = latest.resetsAt else { return false }
            return eta < resetAt
        }()

        return QuotaBurnProjection(
            burnPctPerHour: burnPctPerHour,
            projectedExhaustionAt: projectedExhaustionAt,
            secondsToExhaustion: secondsToExhaustion,
            willExhaustBeforeReset: willExhaustBeforeReset
        )
    }

    /// Returns a burn projection ONLY when the latest recorded burn sample reconciles with
    /// the window being displayed (matching remaining %, resetAt, and optional event timestamp).
    public func reconciledProjection(
        for trackKey: String,
        expectedRemainingPercent: Double,
        expectedResetAt: Date?,
        expectedSampledAt: Date? = nil,
        isFallbackTimestamp: Bool = false,
        now: Date
    ) -> QuotaBurnProjection? {
        guard !isFallbackTimestamp, expectedRemainingPercent.isFinite else { return nil }
        let key = CoreKit.trim(trackKey)
        guard let buf = tracks[key], let latest = buf.last else { return nil }
        let clampedExpected = CoreKit.clamp(expectedRemainingPercent, 0.0, 100.0)
        switch (latest.resetsAt, expectedResetAt) {
        case (nil, nil):
            break
        case let (lr?, er?):
            guard abs(lr.timeIntervalSince(er)) <= Self.resetShiftThresholdSeconds else { return nil }
        default:
            return nil
        }
        if let expSample = expectedSampledAt {
            let dt = expSample.timeIntervalSince(latest.timestamp)
            // Reject ANY negative time delta (older/out-of-order sample) and any sample beyond dedup window (R2 P1-2).
            guard dt >= 0, dt <= Self.dedupWindowSeconds else { return nil }
            // Require exact remaining match for both same-timestamp and forward-deduped samples.
            let tol = (dt == 0) ? 1e-4 : 1e-6
            guard abs(latest.remainingPercent - clampedExpected) <= tol else { return nil }
        } else {
            guard abs(latest.remainingPercent - clampedExpected) <= 1e-4 else { return nil }
        }
        return projection(for: key, now: now)
    }

    private static func isProtectedTrackKey(_ key: String) -> Bool {
        key == gemini5hKey
            || key == claude5hKey
            || key == geminiWeeklyKey
            || key == claudeWeeklyKey
            || key.hasPrefix("builtin:")
            || key.hasPrefix("codex:codex:")
    }

    private func evictableTrackKey() -> String? {
        let nonProtected = tracks.filter { !Self.isProtectedTrackKey($0.key) }
        let pool = nonProtected.isEmpty ? tracks : nonProtected
        return pool.min { lhs, rhs in
            let lt = lhs.value.last?.timestamp.timeIntervalSince1970 ?? -Double.infinity
            let rt = rhs.value.last?.timestamp.timeIntervalSince1970 ?? -Double.infinity
            return lt != rt ? lt < rt : lhs.key < rhs.key
        }?.key
    }
}

// MARK: - Pure-Core Multi-Source Plan Projection & Per-Source Burn Store

public enum PlanAccountIdentity: Equatable, Sendable {
    case anonymous
    case identified(String)
}

public struct PlanQuotaWindowInput: Equatable, Sendable {
    public let id: String?
    public let displayName: String?
    public let label: String?
    public let utilization: Double
    public let resetsAt: Date?
    public let durationSeconds: TimeInterval?
    public let durationTag: String?

    public init(
        id: String? = nil,
        displayName: String? = nil,
        label: String? = nil,
        utilization: Double = 0,
        resetsAt: Date? = nil,
        durationSeconds: TimeInterval? = nil,
        durationTag: String? = nil
    ) {
        self.id = CoreKit.nonEmpty(id)
        self.displayName = CoreKit.nonEmpty(displayName)
        self.label = CoreKit.nonEmpty(label)
        self.utilization = utilization.isFinite ? CoreKit.clamp(utilization, 0.0, 100.0) : 0.0
        self.resetsAt = resetsAt.flatMap { d in
            CodexRateLimitWindow.sanitizeEpochSeconds(d.timeIntervalSince1970).map(Date.init(timeIntervalSince1970:))
        }
        self.durationSeconds = durationSeconds.flatMap {
            ($0.isFinite && $0 > 0 && $0 <= PlanSummaryBuilder.maxFormattableDurationSeconds) ? $0 : nil
        }
        self.durationTag = CoreKit.nonEmpty(durationTag)
    }

    public var displayPercent: Int {
        Int(utilization.rounded())
    }

    public var remainingPercent: Int {
        max(0, min(100, 100 - displayPercent))
    }

    public var remainingFractionPercent: Double {
        CoreKit.clamp(100.0 - utilization, 0.0, 100.0)
    }
}

public struct PlanQuotaSnapshot: Equatable, Sendable {
    public let codex: CodexQuotaUsage?
    public let fiveHour: PlanQuotaWindowInput?
    public let sevenDay: PlanQuotaWindowInput?
    public let agyGeminiWeekly: [PlanQuotaWindowInput]
    public let agyPartnerWeekly: [PlanQuotaWindowInput]
    public let sevenDaySonnet: PlanQuotaWindowInput?
    public let scopedLimits: [PlanQuotaWindowInput]
    public let planTier: String?
    public let accountEmail: String?
    public let accountFingerprint: String?
    public let isOfflineCached: Bool
    public let hasCredits: Bool
    public let hasExtraUsageEnabled: Bool

    public init(
        codex: CodexQuotaUsage? = nil,
        fiveHour: PlanQuotaWindowInput? = nil,
        sevenDay: PlanQuotaWindowInput? = nil,
        agyGeminiWeekly: [PlanQuotaWindowInput] = [],
        agyPartnerWeekly: [PlanQuotaWindowInput] = [],
        sevenDaySonnet: PlanQuotaWindowInput? = nil,
        scopedLimits: [PlanQuotaWindowInput] = [],
        planTier: String? = nil,
        accountEmail: String? = nil,
        accountFingerprint: String? = nil,
        isOfflineCached: Bool = false,
        hasCredits: Bool = false,
        hasExtraUsageEnabled: Bool = false
    ) {
        self.codex = codex
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.agyGeminiWeekly = agyGeminiWeekly
        self.agyPartnerWeekly = agyPartnerWeekly
        self.sevenDaySonnet = sevenDaySonnet
        self.scopedLimits = scopedLimits
        self.planTier = CoreKit.nonEmpty(planTier)
        self.accountEmail = CoreKit.nonEmpty(accountEmail)
        self.accountFingerprint = CoreKit.nonEmpty(accountFingerprint)
        self.isOfflineCached = isOfflineCached
        self.hasCredits = hasCredits
        self.hasExtraUsageEnabled = hasExtraUsageEnabled
    }

    public func accountIdentity(for source: AgentSource) -> PlanAccountIdentity {
        switch source {
        case .codex:
            // Local Codex session logs do not prove which OAuth account produced them.
            return .anonymous
        case .antigravity, .claudeCode:
            if let fp = accountFingerprint {
                return .identified("fp:\(fp)")
            }
            if let email = accountEmail?.lowercased() {
                return .identified("email:\(email)")
            }
            return .anonymous
        }
    }
}

public struct MultiSourceQuotaBurnStore: Equatable, Sendable {
    public private(set) var projectors: [AgentSource: QuotaBurnProjector] = [:]
    public private(set) var lastAccountIdentityBySource: [AgentSource: PlanAccountIdentity] = [:]

    public init() {}

    public func projector(for source: AgentSource) -> QuotaBurnProjector {
        projectors[source] ?? QuotaBurnProjector()
    }

    public func projection(for source: AgentSource, trackKey: String, now: Date? = nil) -> QuotaBurnProjection? {
        projectors[source]?.projection(for: trackKey, now: now)
    }

    public mutating func clear(source: AgentSource) {
        projectors.removeValue(forKey: source)
        lastAccountIdentityBySource.removeValue(forKey: source)
    }

    public mutating func handleUnauthorized(source: AgentSource) {
        clear(source: source)
    }

    @discardableResult
    public mutating func reconcileAccountBoundary(source: AgentSource, identity: PlanAccountIdentity) -> Bool {
        let changed: Bool
        if let prev = lastAccountIdentityBySource[source], prev != identity {
            projectors.removeValue(forKey: source)
            changed = true
        } else {
            changed = false
        }
        lastAccountIdentityBySource[source] = identity
        return changed
    }

    public mutating func pruneDisabledSources(_ enabledSources: Set<AgentSource>) {
        for src in AgentSource.allCases where src != .antigravity && !enabledSources.contains(src) {
            clear(source: src)
        }
    }

    public mutating func record(snapshot: PlanQuotaSnapshot, for source: AgentSource, at timestamp: Date) {
        reconcileAccountBoundary(source: source, identity: snapshot.accountIdentity(for: source))
        guard !snapshot.isOfflineCached else { return }

        var proj = projectors[source] ?? QuotaBurnProjector()

        switch source {
        case .antigravity:
            if let g5 = snapshot.fiveHour {
                proj.record(
                    trackKey: QuotaBurnProjector.gemini5hKey,
                    remainingPercent: g5.remainingFractionPercent,
                    resetsAt: g5.resetsAt,
                    at: timestamp
                )
            }
            if let p5 = snapshot.sevenDay {
                proj.record(
                    trackKey: QuotaBurnProjector.claude5hKey,
                    remainingPercent: p5.remainingFractionPercent,
                    resetsAt: p5.resetsAt,
                    at: timestamp
                )
            }
            if snapshot.agyGeminiWeekly.count == 1, let gw = snapshot.agyGeminiWeekly.first {
                proj.record(
                    trackKey: QuotaBurnProjector.geminiWeeklyKey,
                    remainingPercent: gw.remainingFractionPercent,
                    resetsAt: gw.resetsAt,
                    at: timestamp
                )
            } else if snapshot.agyGeminiWeekly.count > 1 {
                proj.clear(trackKey: QuotaBurnProjector.geminiWeeklyKey)
            }
            if snapshot.agyPartnerWeekly.count == 1, let pw = snapshot.agyPartnerWeekly.first {
                proj.record(
                    trackKey: QuotaBurnProjector.claudeWeeklyKey,
                    remainingPercent: pw.remainingFractionPercent,
                    resetsAt: pw.resetsAt,
                    at: timestamp
                )
            } else if snapshot.agyPartnerWeekly.count > 1 {
                proj.clear(trackKey: QuotaBurnProjector.claudeWeeklyKey)
            }

            let scopedKeys = snapshot.scopedLimits.map { PlanSummaryBuilder.customScopedTrackKey(for: $0) }
            let ambiguous = PlanSummaryBuilder.ambiguousTrackKeys(scopedKeys)
            for key in ambiguous { proj.clear(trackKey: key) }
            for (lim, key) in zip(snapshot.scopedLimits, scopedKeys) where !key.isEmpty && !ambiguous.contains(key) {
                proj.record(
                    trackKey: key,
                    remainingPercent: lim.remainingFractionPercent,
                    resetsAt: lim.resetsAt,
                    at: timestamp
                )
            }

            if let sonnet = snapshot.sevenDaySonnet {
                proj.record(
                    trackKey: QuotaBurnProjector.agySonnetKey,
                    remainingPercent: sonnet.remainingFractionPercent,
                    resetsAt: sonnet.resetsAt,
                    at: timestamp
                )
            }

        case .codex:
            if let codex = snapshot.codex {
                proj.recordCodex(codex, now: timestamp)
            } else {
                proj.reset()
            }

        case .claudeCode:
            if let c5 = snapshot.fiveHour {
                proj.record(
                    trackKey: QuotaBurnProjector.claudeCode5hKey,
                    remainingPercent: c5.remainingFractionPercent,
                    resetsAt: c5.resetsAt,
                    at: timestamp
                )
            }
            if let c7 = snapshot.sevenDay {
                proj.record(
                    trackKey: QuotaBurnProjector.claudeCodeWeeklyKey,
                    remainingPercent: c7.remainingFractionPercent,
                    resetsAt: c7.resetsAt,
                    at: timestamp
                )
            }
            if let sonnet = snapshot.sevenDaySonnet {
                proj.record(
                    trackKey: QuotaBurnProjector.claudeCodeSonnetKey,
                    remainingPercent: sonnet.remainingFractionPercent,
                    resetsAt: sonnet.resetsAt,
                    at: timestamp
                )
            }
            let scopedKeys = snapshot.scopedLimits.map { PlanSummaryBuilder.customScopedTrackKey(for: $0) }
            let ambiguous = PlanSummaryBuilder.ambiguousTrackKeys(scopedKeys)
            for key in ambiguous { proj.clear(trackKey: key) }
            for (lim, key) in zip(snapshot.scopedLimits, scopedKeys) where !key.isEmpty && !ambiguous.contains(key) {
                proj.record(
                    trackKey: key,
                    remainingPercent: lim.remainingFractionPercent,
                    resetsAt: lim.resetsAt,
                    at: timestamp
                )
            }
        }

        projectors[source] = proj
    }
}

public enum PlanWindowObservation: String, Equatable, Sendable {
    case unobserved, observed, staleExpired
}

public enum PlanWindowPoolKind: String, Equatable, Sendable {
    case agyGemini5h
    case agyPartner5h
    case agyGemini7d
    case agyPartner7d
    case agyCustomScoped
    case agySonnet
    case codexMain
    case codexScoped
    case claudeAccount5h
    case claudeAccount7d
    case claudeSonnet7d
    case claudeCustomScoped
}

public enum PlanWindowAlertLevel: String, Equatable, Sendable {
    case normal, warning, critical
}

extension QuotaPaceLogic {
    /// Weekly formatting and urgency include longer windows and the Codex 7D lower tolerance.
    public static func isWeeklyWindowDuration(_ seconds: TimeInterval) -> Bool {
        seconds.isFinite && seconds >= sevenDayWindowSeconds - 60
    }
}

public struct PlanWindowSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let source: AgentSource
    public let poolKind: PlanWindowPoolKind
    public let poolId: String
    public let slot: Int
    public let trackKey: String
    public let label: String
    public let rawDisplayName: String?
    public let durationSeconds: TimeInterval?
    public let durationTag: String?
    public let isMain: Bool
    public let observation: PlanWindowObservation
    public let usedPercent: Int
    public let remainingPercent: Int?
    public let resetAt: Date?
    public let sampledAt: Date?
    public let isFallbackTimestamp: Bool
    public let pace: QuotaPaceSnapshot?
    public let burnProjection: QuotaBurnProjection?
    public let willExhaustBeforeReset: Bool
    public let secondsToExhaustion: TimeInterval?
    public let isUrgentExhaustion: Bool
    public let alertLevel: PlanWindowAlertLevel

    public var isLowRisk: Bool {
        remainingPercent.map { $0 < 15 } ?? false
    }

    public var prefersETADisplay: Bool {
        willExhaustBeforeReset && secondsToExhaustion != nil
    }

    public var isEligibleFor5hDial: Bool {
        switch source {
        case .antigravity:
            return poolKind == .agyGemini5h || poolKind == .agyPartner5h
        case .codex:
            return observation == .observed && isMain && poolId == "codex" && durationSeconds == QuotaPaceLogic.fiveHourWindowSeconds
        case .claudeCode:
            return poolKind == .claudeAccount5h || poolKind == .claudeSonnet7d
        }
    }

    public init(
        id: String,
        source: AgentSource,
        poolKind: PlanWindowPoolKind,
        poolId: String,
        slot: Int,
        trackKey: String,
        label: String,
        rawDisplayName: String? = nil,
        durationSeconds: TimeInterval?,
        durationTag: String?,
        isMain: Bool,
        observation: PlanWindowObservation,
        usedPercent: Int,
        remainingPercent: Int?,
        resetAt: Date?,
        sampledAt: Date?,
        isFallbackTimestamp: Bool = false,
        pace: QuotaPaceSnapshot?,
        burnProjection: QuotaBurnProjection?
    ) {
        self.id = id
        self.source = source
        self.poolKind = poolKind
        self.poolId = poolId
        self.slot = slot
        self.trackKey = trackKey
        self.label = label
        self.rawDisplayName = CoreKit.nonEmpty(rawDisplayName)
        self.durationSeconds = durationSeconds.flatMap {
            ($0.isFinite && $0 > 0 && $0 <= PlanSummaryBuilder.maxFormattableDurationSeconds) ? $0 : nil
        }
        self.durationTag = CoreKit.nonEmpty(durationTag)
        self.isMain = isMain
        self.observation = observation
        self.usedPercent = max(0, min(100, usedPercent))
        let clampedRem = remainingPercent.map { max(0, min(100, $0)) }
        self.remainingPercent = clampedRem
        self.resetAt = resetAt.flatMap { d in
            CodexRateLimitWindow.sanitizeEpochSeconds(d.timeIntervalSince1970).map(Date.init(timeIntervalSince1970:))
        }
        self.sampledAt = sampledAt.flatMap { d in
            CodexRateLimitWindow.sanitizeEpochSeconds(d.timeIntervalSince1970).map(Date.init(timeIntervalSince1970:))
        }
        self.isFallbackTimestamp = isFallbackTimestamp
        self.pace = (observation == .observed && self.durationSeconds != nil) ? pace : nil
        let validProj = (observation == .observed && !isFallbackTimestamp) ? burnProjection : nil
        self.burnProjection = validProj
        let exhausts = validProj?.willExhaustBeforeReset == true && validProj?.secondsToExhaustion != nil
        self.willExhaustBeforeReset = exhausts
        let secs = exhausts ? validProj?.secondsToExhaustion : nil
        self.secondsToExhaustion = secs
        if let s = secs, let rem = clampedRem {
            if let dur = self.durationSeconds {
                let isWeekly = QuotaPaceLogic.isWeeklyWindowDuration(dur)
                let urgentSec: TimeInterval = isWeekly ? (6 * 3600) : (30 * 60)
                self.isUrgentExhaustion = (rem < 15) || (s <= urgentSec)
            } else {
                // Unknown duration: avoid guessing 5H vs 7D urgency threshold.
                self.isUrgentExhaustion = (rem < 15)
            }
        } else {
            self.isUrgentExhaustion = false
        }
        if let rem = clampedRem {
            if rem < 10 || self.isUrgentExhaustion {
                self.alertLevel = .critical
            } else if rem < 30 || exhausts || self.pace?.isOverPaceWarning == true {
                self.alertLevel = .warning
            } else {
                self.alertLevel = .normal
            }
        } else {
            self.alertLevel = .normal
        }
    }
}

public enum PlanSourceRowStatus: Equatable, Sendable {
    case ready
    case loading
    case unobserved
    case staleExpired
    case failed(error: CoreQuotaError, retryAt: Date?)
    case noAccount
}

public struct PlanSourceSummary: Identifiable, Equatable, Sendable {
    public var id: AgentSource { source }
    public let source: AgentSource
    public let status: PlanSourceRowStatus
    public let isRefreshing: Bool
    public let isOfflineCached: Bool
    public let notice: QuotaRefreshNotice
    public let planTier: String?
    public let updatedAt: Date?
    public let logUpdatedAt: Date?
    public let isSampleTimestampFallback: Bool
    public let activeWindows: [PlanWindowSummary]
    public let expiredWindows: [PlanWindowSummary]
    public let slot1: PlanWindowSummary?
    public let slot2: PlanWindowSummary?
    public let overflowCount: Int
    public let hasOtherPoolRisk: Bool
    public let isOtherPoolRiskCritical: Bool

    public var primaryWindow: PlanWindowSummary? { slot1 }

    public var menuBarText: String? {
        guard let w = primaryWindow, let rem = w.remainingPercent else { return nil }
        if source == .codex {
            if let tag = w.durationTag { return "\(tag) \(rem)%" }
            return "\(rem)%"
        }
        if let tag = w.durationTag {
            if w.resetAt != nil || tag != "5H" {
                return "\(tag.lowercased()) \(rem)%"
            }
        }
        return "\(rem)%"
    }

    public init(
        source: AgentSource,
        status: PlanSourceRowStatus,
        isRefreshing: Bool,
        isOfflineCached: Bool,
        notice: QuotaRefreshNotice,
        planTier: String?,
        updatedAt: Date?,
        logUpdatedAt: Date? = nil,
        isSampleTimestampFallback: Bool = false,
        activeWindows: [PlanWindowSummary],
        expiredWindows: [PlanWindowSummary]
    ) {
        self.source = source
        self.status = status
        self.isRefreshing = isRefreshing
        self.isOfflineCached = isOfflineCached
        self.notice = notice
        self.planTier = CoreKit.nonEmpty(planTier)
        self.updatedAt = updatedAt
        self.logUpdatedAt = logUpdatedAt ?? updatedAt
        self.isSampleTimestampFallback = isSampleTimestampFallback
        self.activeWindows = activeWindows
        self.expiredWindows = expiredWindows
        self.slot1 = activeWindows.indices.contains(0) ? activeWindows[0] : nil
        self.slot2 = activeWindows.indices.contains(1) ? activeWindows[1] : nil
        let overflow = activeWindows.count > 2 ? Array(activeWindows.dropFirst(2)) : []
        self.overflowCount = overflow.count
        self.hasOtherPoolRisk = overflow.contains { $0.willExhaustBeforeReset || $0.isLowRisk }
        self.isOtherPoolRiskCritical = overflow.contains { $0.isUrgentExhaustion || (($0.remainingPercent ?? 100) < 10) }
    }
}

public struct PlanDetailLayoutBucket: Hashable, Equatable, Sendable {
    public let detailPhase: Int
    public let dialRows: Int
    public let vernierRows: Int
    public let extrasMask: Int

    public init(detailPhase: Int, dialRows: Int, vernierRows: Int, extrasMask: Int) {
        self.detailPhase = detailPhase
        self.dialRows = dialRows
        self.vernierRows = vernierRows
        self.extrasMask = extrasMask
    }
}

/// One bounded entry per enabled source. Selection preferences and changing
/// telemetry (percentages, account names, timestamps) never enter the key.
public struct PlanFlatLayoutBucket: Hashable, Sendable {
    public struct Section: Hashable, Sendable {
        public let source: AgentSource
        public let layout: PlanDetailLayoutBucket
    }

    public let sections: [Section]

    public init(selection: DataSourceSelectionState, layout: (AgentSource) -> PlanDetailLayoutBucket) {
        sections = selection.orderedEnabledSources.map { Section(source: $0, layout: layout($0)) }
    }

    /// Only a fully populated, settled stack may seed shared panel height.
    public var contentPhase: Int {
        sections.allSatisfy { $0.layout.detailPhase == 0 } ? 0 : 1
    }
}

public enum PlanSummaryBuilder {
    /// Upper bound (100 years) for duration formatting and scheduling arithmetic (P0-8).
    public static let maxFormattableDurationSeconds: TimeInterval = 365.0 * 100.0 * 86_400.0

    private static let isoLock = NSLock()
    private static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let isoNoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let str = CoreKit.nonEmpty(raw) else { return nil }
        let parsed: Date? = isoLock.withLock {
            isoWithFrac.date(from: str) ?? isoNoFrac.date(from: str)
        }
        guard let d = parsed, CodexRateLimitWindow.sanitizeEpochSeconds(d.timeIntervalSince1970) != nil else {
            return nil
        }
        return d
    }

    public static func customScopedTrackKey(for lim: PlanQuotaWindowInput) -> String {
        let raw = lim.id ?? lim.displayName ?? lim.label ?? ""
        return QuotaBurnProjector.customTrackKey(raw)
    }

    public static func ambiguousTrackKeys(_ keys: [String]) -> Set<String> {
        var counts: [String: Int] = [:]
        for k in keys where !k.isEmpty {
            counts[k, default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    // MARK: - Overflow-Safe Formatters (P0-8)

    public static func safeClampedSeconds(_ raw: TimeInterval) -> Int? {
        guard raw.isFinite, raw >= 0, raw <= maxFormattableDurationSeconds else { return nil }
        return Int(raw)
    }

    public static func formatResetDuration(until target: Date, now: Date, includeDays: Bool = true) -> String {
        let diff = target.timeIntervalSince(now)
        guard diff.isFinite, diff <= maxFormattableDurationSeconds else { return "—" }
        if diff <= 0 { return "<1m" }
        let totalSeconds = Int(diff)
        if totalSeconds < 60 { return "<1m" }
        if totalSeconds < 3600 { return "\(totalSeconds / 60)m" }
        if !includeDays || totalSeconds < 86_400 {
            let h = totalSeconds / 3600, m = (totalSeconds % 3600) / 60
            return m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        let d = totalSeconds / 86_400, h = (totalSeconds % 86_400) / 3600
        return h > 0 ? "\(d)d \(h)h" : "\(d)d"
    }

    public static func formatBurnETADuration(_ seconds: TimeInterval, includeDays: Bool = false) -> String {
        guard let totalSeconds = safeClampedSeconds(seconds) else { return "—" }
        if totalSeconds < 60 { return "<1m" }
        if totalSeconds < 3600 { return "\(totalSeconds / 60)m" }
        if !includeDays || totalSeconds < 86_400 {
            let h = totalSeconds / 3600, m = (totalSeconds % 3600) / 60
            return (h >= 10 || m == 0) ? "\(h)h" : "\(h)h\(m)m"
        }
        let d = totalSeconds / 86_400, h = (totalSeconds % 86_400) / 3600
        return h > 0 ? "\(d)d\(h)h" : "\(d)d"
    }

    public static func formatCompactAge(since date: Date, now: Date) -> String {
        let diff = now.timeIntervalSince(date)
        guard diff.isFinite, diff >= -60, diff <= maxFormattableDurationSeconds else { return "—" }
        let age = max(0, Int(diff))
        if age < 60 { return "<1m" }
        if age < 3600 { return "\(age / 60)m" }
        if age < 86_400 { return "\(age / 3600)h" }
        return "\(age / 86_400)d"
    }

    // MARK: - Strict Duration Verification (P1-1)

    /// Verifies window duration strictly by alphanumeric token boundaries and rejects conflicting evidence.
    /// Rejects false positives such as "15h", "17d", "biweekly", and conflicting "5h 7d".
    public static func verifiedWindowDuration(label: String?) -> (seconds: TimeInterval, tag: String)? {
        guard let raw = CoreKit.nonEmpty(label)?.lowercased() else { return nil }
        let tokens = raw.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !tokens.isEmpty else { return nil }

        var matched = Set<String>()
        for (i, tok) in tokens.enumerated() {
            let next = (i + 1 < tokens.count) ? tokens[i + 1] : nil
            if tok == "5h" || tok == "5hr" || tok == "5hrs"
                || ((tok == "5" || tok == "five") && (next == "h" || next == "hr" || next == "hrs" || next == "hour" || next == "hours")) {
                matched.insert("5H")
            } else if tok == "1d" || tok == "24h" || tok == "24hr" || tok == "24hrs" || tok == "daily"
                || (tok == "1" && (next == "d" || next == "day"))
                || (tok == "24" && (next == "h" || next == "hr" || next == "hrs" || next == "hour" || next == "hours")) {
                matched.insert("1D")
            } else if tok == "7d" || tok == "weekly"
                || ((tok == "7" || tok == "seven") && (next == "d" || next == "day" || next == "days"))
                || (tok == "1" && (next == "w" || next == "wk" || next == "week")) {
                matched.insert("7D")
            }
        }
        guard matched.count == 1, let only = matched.first else { return nil }
        switch only {
        case "5H": return (QuotaPaceLogic.fiveHourWindowSeconds, "5H")
        case "1D": return (86_400.0, "1D")
        case "7D": return (QuotaPaceLogic.sevenDayWindowSeconds, "7D")
        default:   return nil
        }
    }

    public static func verifiedSonnetWindowDuration(label: String?) -> (seconds: TimeInterval, tag: String)? {
        guard let v = verifiedWindowDuration(label: label), v.tag == "5H" || v.tag == "7D" else { return nil }
        return v
    }

    // MARK: - Production Raw-to-Snapshot Adapters (P0-1, P0-2, P1-1)

    /// Discards expired cached desktop fallback buckets (`resetAt <= now`) instead of rewriting them
    /// to fake `100%` remaining, while preserving non-expired siblings and genuine observed 0%-used pools (R2 P0-1).
    public static func filterActiveOfflineBuckets(_ buckets: [AGYModelQuotaBucket], now: Date) -> [AGYModelQuotaBucket] {
        buckets.filter { b in
            guard let r = b.resetAt else { return true }
            return r > now
        }
    }

    private static let canonicalAGYGemini5hIds: Set<String> = ["gemini", "gemini_5h", "1p", "1p_5h", "1p-5h"]
    private static let canonicalAGYGemini7dIds: Set<String> = ["gemini_weekly", "1p_weekly", "1p-weekly"]
    private static let canonicalAGYPartner5hIds: Set<String> = ["claude_partner", "claude_partner_5h", "3p", "3p_5h", "3p-5h"]
    private static let canonicalAGYPartner7dIds: Set<String> = ["claude_partner_weekly", "3p_weekly", "3p-weekly"]

    private static let nonStandardPeriodTokens: Set<String> = [
        "biweekly", "fortnightly", "monthly", "daily", "hourly", "quarterly", "yearly", "annual",
        "1d", "2d", "3d", "14d", "28d", "30d", "1h", "2h", "3h", "4h", "6h", "8h", "12h", "24h", "48h", "2w", "2wk", "4w", "4wk",
    ]

    private static func hasNonStandardPeriodToken(_ text: String) -> Bool {
        let tokens = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return tokens.contains { nonStandardPeriodTokens.contains($0) }
    }

    /// Converts raw AGY quota buckets into a typed `PlanQuotaSnapshot` without ever fabricating
    /// absent/expired pools or promoting specialized buckets (`veo_custom`, `gemini_special`, `biweekly`) to main 5H/7D tracks.
    public static func buildAGYQuotaSnapshot(
        buckets: [AGYModelQuotaBucket],
        email: String?,
        accountFingerprint: String? = nil,
        planTier: String?,
        promptCredits: Int?,
        flowCredits: Int?,
        flexCredits: Int?,
        extraUsageEnabled: Bool = false,
        isOfflineCached: Bool,
        now: Date
    ) -> PlanQuotaSnapshot {
        func usedPct(_ rem: Double) -> Double {
            CoreKit.clamp((1.0 - CoreKit.clamp01(rem)) * 100.0, 0.0, 100.0)
        }
        func validFutureReset(_ d: Date?) -> Date? {
            guard let d,
                  CodexRateLimitWindow.sanitizeEpochSeconds(d.timeIntervalSince1970) != nil,
                  d > now else { return nil }
            return d
        }

        let effectiveBuckets = isOfflineCached ? filterActiveOfflineBuckets(buckets, now: now) : buckets

        var gemini5h: PlanQuotaWindowInput?
        var partner5h: PlanQuotaWindowInput?
        var geminiWeekly: [PlanQuotaWindowInput] = []
        var partnerWeekly: [PlanQuotaWindowInput] = []
        var scoped: [PlanQuotaWindowInput] = []

        for b in effectiveBuckets {
            let lowerId = b.id.lowercased()
            let combinedLabel = b.id + " " + b.title
            let verifiedDur = verifiedWindowDuration(label: combinedLabel)
            let isNonStd = hasNonStandardPeriodToken(combinedLabel)

            if !isNonStd && canonicalAGYGemini7dIds.contains(lowerId) {
                geminiWeekly.append(PlanQuotaWindowInput(
                    id: b.id,
                    displayName: b.title,
                    label: b.title,
                    utilization: usedPct(b.remainingFraction),
                    resetsAt: validFutureReset(b.resetAt),
                    durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds,
                    durationTag: "7D"
                ))
            } else if !isNonStd && canonicalAGYPartner7dIds.contains(lowerId) {
                partnerWeekly.append(PlanQuotaWindowInput(
                    id: b.id,
                    displayName: b.title,
                    label: b.title,
                    utilization: usedPct(b.remainingFraction),
                    resetsAt: validFutureReset(b.resetAt),
                    durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds,
                    durationTag: "7D"
                ))
            } else if !isNonStd && verifiedDur?.tag != "7D" && gemini5h == nil && canonicalAGYGemini5hIds.contains(lowerId) {
                gemini5h = PlanQuotaWindowInput(
                    id: b.id,
                    displayName: b.title,
                    label: b.title,
                    utilization: usedPct(b.remainingFraction),
                    resetsAt: validFutureReset(b.resetAt),
                    durationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
                    durationTag: "5H"
                )
            } else if !isNonStd && verifiedDur?.tag != "7D" && partner5h == nil && canonicalAGYPartner5hIds.contains(lowerId) {
                partner5h = PlanQuotaWindowInput(
                    id: b.id,
                    displayName: b.title,
                    label: b.title,
                    utilization: usedPct(b.remainingFraction),
                    resetsAt: validFutureReset(b.resetAt),
                    durationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
                    durationTag: "5H"
                )
            } else {
                scoped.append(PlanQuotaWindowInput(
                    id: b.id,
                    displayName: b.title,
                    label: b.title,
                    utilization: usedPct(b.remainingFraction),
                    resetsAt: validFutureReset(b.resetAt),
                    durationSeconds: verifiedDur?.seconds,
                    durationTag: verifiedDur?.tag
                ))
            }
        }

        let hasCredits = promptCredits != nil || flowCredits != nil || flexCredits != nil
        return PlanQuotaSnapshot(
            codex: nil,
            fiveHour: gemini5h,
            sevenDay: partner5h,
            agyGeminiWeekly: geminiWeekly,
            agyPartnerWeekly: partnerWeekly,
            sevenDaySonnet: nil,
            scopedLimits: scoped,
            planTier: planTier,
            accountEmail: email,
            accountFingerprint: accountFingerprint,
            isOfflineCached: isOfflineCached,
            hasCredits: hasCredits,
            hasExtraUsageEnabled: extraUsageEnabled
        )
    }

    /// Converts strictly parsed Anthropic `/api/oauth/usage` into a typed `PlanQuotaSnapshot`
    /// preserving missing vs observed 0% windows and keeping every custom scoped pool isolated.
    public static func buildClaudeQuotaSnapshot(
        parsed: ClaudeParsedQuotaUsage,
        accountFingerprint: String? = nil,
        accountEmail: String? = nil,
        isOfflineCached: Bool = false
    ) -> PlanQuotaSnapshot {
        let fiveHour = parsed.fiveHour.map { w in
            PlanQuotaWindowInput(
                id: "cc_5h",
                displayName: "Claude · 5h",
                label: "Claude · 5h",
                utilization: w.utilization,
                resetsAt: parseISO8601Date(w.resetsAt),
                durationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
                durationTag: "5H"
            )
        }
        let sevenDay = parsed.sevenDay.map { w in
            PlanQuotaWindowInput(
                id: "cc_weekly",
                displayName: "Claude · 7d",
                label: "Claude · 7d",
                utilization: w.utilization,
                resetsAt: parseISO8601Date(w.resetsAt),
                durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds,
                durationTag: "7D"
            )
        }
        let sonnet7d = parsed.sonnet7d.map { w in
            PlanQuotaWindowInput(
                id: "cc_sonnet",
                displayName: "Sonnet · 7d",
                label: "Sonnet · 7d",
                utilization: w.utilization,
                resetsAt: parseISO8601Date(w.resetsAt),
                durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds,
                durationTag: "7D"
            )
        }
        let scoped = parsed.scopedLimits.map { lim -> PlanQuotaWindowInput in
            let dur: (seconds: TimeInterval, tag: String)? = {
                if let s = lim.durationSeconds, let t = lim.durationTag { return (s, t) }
                return verifiedWindowDuration(label: lim.id + " " + lim.name)
            }()
            return PlanQuotaWindowInput(
                id: lim.id,
                displayName: lim.name,
                label: lim.name,
                utilization: lim.percent,
                resetsAt: parseISO8601Date(lim.resetsAt),
                durationSeconds: dur?.seconds,
                durationTag: dur?.tag
            )
        }
        return PlanQuotaSnapshot(
            codex: nil,
            fiveHour: fiveHour,
            sevenDay: sevenDay,
            agyGeminiWeekly: [],
            agyPartnerWeekly: [],
            sevenDaySonnet: sonnet7d,
            scopedLimits: scoped,
            planTier: parsed.planTier,
            accountEmail: accountEmail,
            accountFingerprint: accountFingerprint,
            isOfflineCached: isOfflineCached,
            hasCredits: false,
            hasExtraUsageEnabled: parsed.extraUsage?.enabled ?? false
        )
    }

    public static func compactTierLabel(_ raw: String?) -> String? {
        guard let t = CoreKit.nonEmpty(raw) else { return nil }
        switch t.uppercased() {
        case "G1_ULTRA_TIER", "G1_ULTRA_LITE_TIER", "GOOGLE_ONE_AI_ULTRA", "GOOGLE_AI_ULTRA", "GOOGLE AI ULTRA", "ULTRA", "ULTRA_TIER":
            return "Ultra"
        case "G1_PRO_TIER", "G1_PRO_LITE_TIER", "GOOGLE_ONE_AI_PRO", "GOOGLE_AI_PRO", "GOOGLE AI PRO", "PRO", "PRO_TIER":
            return "Pro"
        case "CHATGPT PLUS", "PLUS":
            return "Plus"
        case "CHATGPT PRO":
            return "Pro"
        case "CHATGPT TEAM", "TEAM":
            return "Team"
        case "CHATGPT ENTERPRISE", "ENTERPRISE_AGENT_TIER", "ENTERPRISE_TIER", "ENTERPRISE":
            return "Ent"
        case "CLAUDE MAX", "MAX":
            return "Max"
        case "CLAUDE PRO":
            return "Pro"
        case "FREE_TIER", "FREE":
            return "Free"
        default:
            return t
        }
    }

    public static func buildSourceSummary(
        source: AgentSource,
        phase: QuotaPhase<PlanQuotaSnapshot>,
        burnProjector: QuotaBurnProjector,
        now: Date
    ) -> PlanSourceSummary {
        switch phase {
        case .noAccount:
            return PlanSourceSummary(
                source: source, status: .noAccount, isRefreshing: false, isOfflineCached: false,
                notice: .none, planTier: nil, updatedAt: nil, activeWindows: [], expiredWindows: []
            )
        case .loading:
            return PlanSourceSummary(
                source: source, status: .loading, isRefreshing: true, isOfflineCached: false,
                notice: .none, planTier: nil, updatedAt: nil, activeWindows: [], expiredWindows: []
            )
        case .failed(let err, let retryAt):
            return PlanSourceSummary(
                source: source, status: .failed(error: err, retryAt: retryAt), isRefreshing: false, isOfflineCached: false,
                notice: .none, planTier: nil, updatedAt: nil, activeWindows: [], expiredWindows: []
            )
        case .ready(let snap, let quotaSource, let updatedAt, let notice, let isRefreshing):
            let offline = (quotaSource == .offlineCache) || snap.isOfflineCached
            switch source {
            case .antigravity:
                let windows = buildAGYWindows(
                    snap: snap,
                    burnProjector: burnProjector,
                    updatedAt: updatedAt,
                    isOffline: offline,
                    now: now
                )
                return PlanSourceSummary(
                    source: .antigravity,
                    status: windows.isEmpty ? .unobserved : .ready,
                    isRefreshing: isRefreshing,
                    isOfflineCached: offline,
                    notice: notice,
                    planTier: snap.planTier,
                    updatedAt: updatedAt,
                    activeWindows: windows,
                    expiredWindows: []
                )

            case .codex:
                let (active, expired, status) = buildCodexWindows(
                    codex: snap.codex,
                    burnProjector: burnProjector,
                    isOffline: offline,
                    now: now
                )
                let primarySampledAt = active.first?.sampledAt ?? expired.first?.sampledAt ?? snap.codex?.sampledAt
                let isFallback = active.first?.isFallbackTimestamp
                    ?? expired.first?.isFallbackTimestamp
                    ?? (snap.codex?.isFallbackTimestamp ?? false)
                return PlanSourceSummary(
                    source: .codex,
                    status: status,
                    isRefreshing: isRefreshing,
                    isOfflineCached: offline,
                    notice: notice,
                    planTier: snap.codex?.planTier ?? snap.planTier,
                    updatedAt: primarySampledAt,
                    logUpdatedAt: snap.codex?.sampledAt,
                    isSampleTimestampFallback: isFallback,
                    activeWindows: active,
                    expiredWindows: expired
                )

            case .claudeCode:
                let windows = buildClaudeCodeWindows(
                    snap: snap,
                    burnProjector: burnProjector,
                    updatedAt: updatedAt,
                    isOffline: offline,
                    now: now
                )
                return PlanSourceSummary(
                    source: .claudeCode,
                    status: windows.isEmpty ? .unobserved : .ready,
                    isRefreshing: isRefreshing,
                    isOfflineCached: offline,
                    notice: notice,
                    planTier: snap.planTier,
                    updatedAt: updatedAt,
                    activeWindows: windows,
                    expiredWindows: []
                )
            }
        }
    }

    public static func buildSourceSummaries(
        orderedSources: [AgentSource],
        phases: [AgentSource: QuotaPhase<PlanQuotaSnapshot>],
        burnStore: MultiSourceQuotaBurnStore,
        now: Date
    ) -> [PlanSourceSummary] {
        orderedSources.map { src in
            buildSourceSummary(
                source: src,
                phase: phases[src] ?? .noAccount,
                burnProjector: burnStore.projector(for: src),
                now: now
            )
        }
    }

    public static func menuBarValueForPlanTab(
        selectedSource: AgentSource,
        summary: PlanSourceSummary,
        currentMonthCostText: String?,
        hasPreviouslyPublished: Bool = false
    ) -> String {
        if let text = summary.menuBarText { return text }
        if selectedSource != .antigravity { return "—" }
        if let cost = currentMonthCostText { return cost }
        return hasPreviouslyPublished ? "—" : "…"
    }

    /// Fixed `.quota5h` menu bar reading: ONLY uses a real observed AGY Gemini 5H window (P0-1, P0-7).
    public static func fixedQuota5hMenuBarText(agySummary: PlanSourceSummary) -> String? {
        guard let w = agySummary.activeWindows.first(where: { $0.poolKind == .agyGemini5h }),
              let rem = w.remainingPercent else { return nil }
        return w.resetAt != nil ? "5h \(rem)%" : "\(rem)%"
    }

    /// Fixed `.costAndQuota` menu bar reading: degrades to cost when only cost exists, or returns nil when both absent (P0-7).
    public static func fixedCostAndQuotaMenuBarText(costText: String?, agySummary: PlanSourceSummary) -> String? {
        let q: String? = agySummary.activeWindows
            .first(where: { $0.poolKind == .agyGemini5h })
            .flatMap(\.remainingPercent)
            .map { "\($0)%" }
        switch (costText, q) {
        case let (c?, q?): return "\(c) · \(q)"
        case let (c?, nil): return c
        case let (nil, q?): return q
        case (nil, nil): return nil
        }
    }

    public static func earliestPendingRetryAt<Snapshot: Equatable & Sendable>(
        orderedSources: [AgentSource],
        phases: [AgentSource: QuotaPhase<Snapshot>]
    ) -> Date? {
        orderedSources.compactMap { phases[$0]?.retryAt }.min()
    }

    /// Plan presentation only. Keep the summary's slot order for the menu bar.
    /// Duplicate durations remain visible as verniers after the first matching dial.
    public static func partitionCodexInstrumentWindows(
        _ active: [PlanWindowSummary]
    ) -> (primaryDials: [PlanWindowSummary], secondaryVerniers: [PlanWindowSummary]) {
        var fiveHour: PlanWindowSummary?
        var weekly: PlanWindowSummary?
        var secondary: [PlanWindowSummary] = []
        for window in active {
            guard window.source == .codex, window.observation == .observed,
                  window.isMain, window.poolKind == .codexMain, window.poolId == "codex",
                  let duration = window.durationSeconds else {
                secondary.append(window)
                continue
            }
            if fiveHour == nil && window.isEligibleFor5hDial {
                fiveHour = window
            } else if weekly == nil && abs(duration - QuotaPaceLogic.sevenDayWindowSeconds) <= 60 {
                weekly = window
            } else {
                secondary.append(window)
            }
        }
        return ([fiveHour, weekly].compactMap { $0 }, secondary)
    }

    public static func detailLayoutBucket(
        for summary: PlanSourceSummary,
        snapshot: PlanQuotaSnapshot?,
        visualMode: TelemetryVisualMode
    ) -> PlanDetailLayoutBucket {
        let phaseCode: Int
        switch summary.status {
        case .ready:
            phaseCode = summary.activeWindows.isEmpty ? 1 : 0
        case .unobserved, .staleExpired:
            phaseCode = 1
        case .loading:
            phaseCode = 2
        case .failed, .noAccount:
            phaseCode = 3
        }
        guard phaseCode <= 1 else {
            return PlanDetailLayoutBucket(detailPhase: phaseCode, dialRows: 0, vernierRows: 0, extrasMask: 0)
        }

        let dialRows: Int
        let vernierRows: Int
        switch visualMode {
        case .instrument:
            switch summary.source {
            case .antigravity:
                let hasDial = summary.activeWindows.contains { $0.poolKind == .agyGemini5h || $0.poolKind == .agyPartner5h }
                dialRows = hasDial ? 1 : 0
                let weekly = summary.activeWindows.filter { $0.poolKind == .agyGemini7d || $0.poolKind == .agyPartner7d }.count
                let custom = summary.activeWindows.filter { $0.poolKind == .agyCustomScoped || $0.poolKind == .agySonnet }.count
                vernierRows = min(3, (weekly > 0 ? (weekly + 1) / 2 : 0) + custom)
            case .codex:
                let groups = partitionCodexInstrumentWindows(summary.activeWindows)
                dialRows = groups.primaryDials.isEmpty ? 0 : 1
                vernierRows = min(3, (groups.secondaryVerniers.count + 1) / 2)
            case .claudeCode:
                let hasDial = summary.activeWindows.contains { $0.poolKind == .claudeAccount5h || $0.poolKind == .claudeSonnet7d }
                dialRows = hasDial ? 1 : 0
                let rest = summary.activeWindows.filter { $0.poolKind == .claudeAccount7d || $0.poolKind == .claudeCustomScoped }.count
                vernierRows = min(3, rest > 0 ? (rest + 1) / 2 : 0)
            }
        case .classic:
            dialRows = 0
            vernierRows = min(4, summary.activeWindows.count)
        }

        var extras = 0
        if snapshot?.hasCredits == true || snapshot?.codex?.credits != nil { extras |= 1 << 0 }
        if snapshot?.hasExtraUsageEnabled == true { extras |= 1 << 1 }
        if summary.notice != .none { extras |= 1 << 2 }
        if !summary.expiredWindows.isEmpty { extras |= 1 << 3 }
        if snapshot?.codex?.limitReasons.isEmpty == false { extras |= 1 << 4 }

        return PlanDetailLayoutBucket(
            // Keep visible rows during a refresh or a stale-data notice, but don't persist them.
            detailPhase: summary.isRefreshing || summary.notice != .none ? 4 : phaseCode,
            dialRows: dialRows,
            vernierRows: vernierRows,
            extrasMask: extras
        )
    }

    // MARK: - Per-Source Window Builders

    private static func buildAGYWindows(
        snap: PlanQuotaSnapshot,
        burnProjector: QuotaBurnProjector,
        updatedAt: Date?,
        isOffline: Bool,
        now: Date
    ) -> [PlanWindowSummary] {
        func activeReset(_ d: Date?) -> Date? {
            guard let d, d > now else { return nil }
            return d
        }
        /// Offline cached windows whose reset deadline has elapsed must be excluded instead of
        /// erasing `resetAt` while keeping an obsolete balance as `.observed` (R3 P1-1).
        func isExpiredOffline(_ d: Date?) -> Bool {
            guard isOffline, let d else { return false }
            return d <= now
        }
        func reconciledBurn(trackKey: String, input: PlanQuotaWindowInput, reset: Date?, ambiguous: Bool) -> QuotaBurnProjection? {
            guard !isOffline, !ambiguous, !trackKey.isEmpty else { return nil }
            return burnProjector.reconciledProjection(
                for: trackKey,
                expectedRemainingPercent: input.remainingFractionPercent,
                expectedResetAt: reset,
                expectedSampledAt: updatedAt,
                isFallbackTimestamp: false,
                now: now
            )
        }

        let gemini5hWin: PlanWindowSummary? = snap.fiveHour.flatMap { w in
            guard !isExpiredOffline(w.resetsAt) else { return nil }
            let reset = activeReset(w.resetsAt)
            let used = w.displayPercent
            let dur = w.durationSeconds ?? QuotaPaceLogic.fiveHourWindowSeconds
            let tag = w.durationTag ?? "5H"
            return PlanWindowSummary(
                id: "agy:\(QuotaBurnProjector.gemini5hKey)",
                source: .antigravity,
                poolKind: .agyGemini5h,
                poolId: "gemini_5h",
                slot: 0,
                trackKey: QuotaBurnProjector.gemini5hKey,
                label: "GEMINI",
                rawDisplayName: w.label ?? w.displayName,
                durationSeconds: dur,
                durationTag: tag,
                isMain: true,
                observation: .observed,
                usedPercent: used,
                remainingPercent: w.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.gemini5hKey, input: w, reset: reset, ambiguous: false)
            )
        }

        let partner5hWin: PlanWindowSummary? = snap.sevenDay.flatMap { w in
            guard !isExpiredOffline(w.resetsAt) else { return nil }
            let reset = activeReset(w.resetsAt)
            let used = w.displayPercent
            let dur = w.durationSeconds ?? QuotaPaceLogic.fiveHourWindowSeconds
            let tag = w.durationTag ?? "5H"
            return PlanWindowSummary(
                id: "agy:\(QuotaBurnProjector.claude5hKey)",
                source: .antigravity,
                poolKind: .agyPartner5h,
                poolId: "claude_partner_5h",
                slot: 1,
                trackKey: QuotaBurnProjector.claude5hKey,
                label: "PARTNER",
                rawDisplayName: w.label ?? w.displayName,
                durationSeconds: dur,
                durationTag: tag,
                isMain: true,
                observation: .observed,
                usedPercent: used,
                remainingPercent: w.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.claude5hKey, input: w, reset: reset, ambiguous: false)
            )
        }

        let dupGeminiWeekly = snap.agyGeminiWeekly.count > 1
        let gemini7dWins: [PlanWindowSummary] = snap.agyGeminiWeekly.enumerated().compactMap { idx, lim in
            guard !isExpiredOffline(lim.resetsAt) else { return nil }
            let reset = activeReset(lim.resetsAt)
            let used = lim.displayPercent
            let dur = lim.durationSeconds ?? QuotaPaceLogic.sevenDayWindowSeconds
            let tag = lim.durationTag ?? "7D"
            return PlanWindowSummary(
                id: "agy:\(QuotaBurnProjector.geminiWeeklyKey):\(idx)",
                source: .antigravity,
                poolKind: .agyGemini7d,
                poolId: "gemini_weekly",
                slot: idx,
                trackKey: QuotaBurnProjector.geminiWeeklyKey,
                label: "GEMINI",
                rawDisplayName: lim.displayName ?? lim.label,
                durationSeconds: dur,
                durationTag: tag,
                isMain: false,
                observation: .observed,
                usedPercent: used,
                remainingPercent: lim.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.geminiWeeklyKey, input: lim, reset: reset, ambiguous: dupGeminiWeekly)
            )
        }

        let dupPartnerWeekly = snap.agyPartnerWeekly.count > 1
        let partner7dWins: [PlanWindowSummary] = snap.agyPartnerWeekly.enumerated().compactMap { idx, lim in
            guard !isExpiredOffline(lim.resetsAt) else { return nil }
            let reset = activeReset(lim.resetsAt)
            let used = lim.displayPercent
            let dur = lim.durationSeconds ?? QuotaPaceLogic.sevenDayWindowSeconds
            let tag = lim.durationTag ?? "7D"
            return PlanWindowSummary(
                id: "agy:\(QuotaBurnProjector.claudeWeeklyKey):\(idx)",
                source: .antigravity,
                poolKind: .agyPartner7d,
                poolId: "claude_partner_weekly",
                slot: idx,
                trackKey: QuotaBurnProjector.claudeWeeklyKey,
                label: "PARTNER",
                rawDisplayName: lim.displayName ?? lim.label,
                durationSeconds: dur,
                durationTag: tag,
                isMain: false,
                observation: .observed,
                usedPercent: used,
                remainingPercent: lim.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.claudeWeeklyKey, input: lim, reset: reset, ambiguous: dupPartnerWeekly)
            )
        }

        let scopedKeys = snap.scopedLimits.map { customScopedTrackKey(for: $0) }
        let ambiguousCustom = ambiguousTrackKeys(scopedKeys)
        let customWins: [PlanWindowSummary] = snap.scopedLimits.enumerated().compactMap { idx, lim in
            guard !isExpiredOffline(lim.resetsAt) else { return nil }
            let reset = activeReset(lim.resetsAt)
            let used = lim.displayPercent
            let trackKey = scopedKeys[idx]
            let verified: (seconds: TimeInterval, tag: String)? = {
                if let s = lim.durationSeconds, let t = lim.durationTag { return (s, t) }
                return verifiedWindowDuration(label: (lim.id ?? "") + " " + (lim.displayName ?? lim.label ?? ""))
            }()
            let pace = verified.flatMap {
                QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: $0.seconds, now: now)
            }
            let name = lim.displayName ?? lim.label ?? lim.id ?? "SCOPED"
            return PlanWindowSummary(
                id: "agy:\(trackKey):\(idx)",
                source: .antigravity,
                poolKind: .agyCustomScoped,
                poolId: lim.id ?? name,
                slot: idx,
                trackKey: trackKey,
                label: name.uppercased(),
                rawDisplayName: name,
                durationSeconds: verified?.seconds,
                durationTag: verified?.tag,
                isMain: false,
                observation: .observed,
                usedPercent: used,
                remainingPercent: lim.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: pace,
                burnProjection: reconciledBurn(trackKey: trackKey, input: lim, reset: reset, ambiguous: ambiguousCustom.contains(trackKey))
            )
        }

        let sonnetWin: PlanWindowSummary? = snap.sevenDaySonnet.flatMap { sonnet in
            guard !isExpiredOffline(sonnet.resetsAt) else { return nil }
            let reset = activeReset(sonnet.resetsAt)
            let used = sonnet.displayPercent
            let verified: (seconds: TimeInterval, tag: String)? = {
                if let s = sonnet.durationSeconds, let t = sonnet.durationTag { return (s, t) }
                return verifiedSonnetWindowDuration(label: sonnet.label ?? sonnet.displayName)
            }()
            let pace = verified.flatMap {
                QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: $0.seconds, now: now)
            }
            return PlanWindowSummary(
                id: "agy:\(QuotaBurnProjector.agySonnetKey)",
                source: .antigravity,
                poolKind: .agySonnet,
                poolId: "agy_sonnet",
                slot: 0,
                trackKey: QuotaBurnProjector.agySonnetKey,
                label: "SONNET",
                rawDisplayName: sonnet.label ?? sonnet.displayName,
                durationSeconds: verified?.seconds,
                durationTag: verified?.tag,
                isMain: false,
                observation: .observed,
                usedPercent: used,
                remainingPercent: sonnet.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: pace,
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.agySonnetKey, input: sonnet, reset: reset, ambiguous: false)
            )
        }

        // Family-first slot promotion (P1-1):
        // Primary Gemini (5H, else 7D) -> Primary Partner (5H, else 7D) -> remaining weekly -> custom -> Sonnet.
        var out: [PlanWindowSummary] = []
        var promotedIds = Set<String>()

        if let gPrimary = gemini5hWin ?? gemini7dWins.first {
            out.append(gPrimary)
            promotedIds.insert(gPrimary.id)
        }
        if let pPrimary = partner5hWin ?? partner7dWins.first {
            out.append(pPrimary)
            promotedIds.insert(pPrimary.id)
        }
        for w in gemini7dWins where !promotedIds.contains(w.id) { out.append(w) }
        for w in partner7dWins where !promotedIds.contains(w.id) { out.append(w) }
        out.append(contentsOf: customWins)
        if let s = sonnetWin { out.append(s) }

        return out
    }

    private static func buildCodexWindows(
        codex: CodexQuotaUsage?,
        burnProjector: QuotaBurnProjector,
        isOffline: Bool,
        now: Date
    ) -> (active: [PlanWindowSummary], expired: [PlanWindowSummary], status: PlanSourceRowStatus) {
        guard let codex, !codex.windows.isEmpty else {
            return ([], [], .unobserved)
        }

        let observedRaw = codex.windows.filter { $0.observation(at: now) == .observed }.sorted { lhs, rhs in
            let lhsMain300 = lhs.isMain && lhs.windowMinutes == 300
            let rhsMain300 = rhs.isMain && rhs.windowMinutes == 300
            if lhsMain300 != rhsMain300 { return lhsMain300 }
            if lhs.isMain != rhs.isMain { return lhs.isMain }
            if lhs.windowMinutes != rhs.windowMinutes { return lhs.windowMinutes < rhs.windowMinutes }
            if lhs.limitId != rhs.limitId { return lhs.limitId < rhs.limitId }
            return lhs.slot < rhs.slot
        }

        let expiredRaw = codex.windows.filter { $0.observation(at: now) == .staleExpired }
        let ambiguousObserved = ambiguousTrackKeys(observedRaw.map(\.trackKey))

        let active = observedRaw.enumerated().map { idx, w -> PlanWindowSummary in
            let used = Int(CoreKit.clamp(w.usedPercent, 0.0, 100.0).rounded())
            let rem = max(0, min(100, 100 - used))
            let remDouble = CoreKit.clamp(100.0 - w.usedPercent, 0.0, 100.0)
            let isAmbiguous = ambiguousObserved.contains(w.trackKey)
            let burn: QuotaBurnProjection? = (!isOffline && !isAmbiguous && !w.isFallbackTimestamp && w.sampledAt != nil)
                ? burnProjector.reconciledProjection(
                    for: w.trackKey,
                    expectedRemainingPercent: remDouble,
                    expectedResetAt: w.resetAt,
                    expectedSampledAt: w.sampledAt,
                    isFallbackTimestamp: w.isFallbackTimestamp,
                    now: now
                )
                : nil
            return PlanWindowSummary(
                id: isAmbiguous ? "\(w.trackKey):\(idx)" : w.trackKey,
                source: .codex,
                poolKind: w.isMain ? .codexMain : .codexScoped,
                poolId: w.limitId,
                slot: w.slot,
                trackKey: w.trackKey,
                label: w.displayName.uppercased(),
                rawDisplayName: w.displayName,
                durationSeconds: w.durationSeconds,
                durationTag: w.durationTag,
                isMain: w.isMain,
                observation: .observed,
                usedPercent: used,
                remainingPercent: rem,
                resetAt: w.resetAt,
                sampledAt: w.sampledAt,
                isFallbackTimestamp: w.isFallbackTimestamp,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: w.resetAt, windowDurationSeconds: w.durationSeconds, now: now),
                burnProjection: burn
            )
        }

        let expired = expiredRaw.enumerated().map { idx, w -> PlanWindowSummary in
            let used = Int(CoreKit.clamp(w.usedPercent, 0.0, 100.0).rounded())
            return PlanWindowSummary(
                id: "\(w.trackKey):expired:\(idx)",
                source: .codex,
                poolKind: w.isMain ? .codexMain : .codexScoped,
                poolId: w.limitId,
                slot: w.slot,
                trackKey: w.trackKey,
                label: w.displayName.uppercased(),
                rawDisplayName: w.displayName,
                durationSeconds: w.durationSeconds,
                durationTag: w.durationTag,
                isMain: w.isMain,
                observation: .staleExpired,
                usedPercent: used,
                remainingPercent: nil,
                resetAt: w.resetAt,
                sampledAt: w.sampledAt,
                isFallbackTimestamp: w.isFallbackTimestamp,
                pace: nil,
                burnProjection: nil
            )
        }

        return (active, expired, active.isEmpty ? .staleExpired : .ready)
    }

    private static func buildClaudeCodeWindows(
        snap: PlanQuotaSnapshot,
        burnProjector: QuotaBurnProjector,
        updatedAt: Date?,
        isOffline: Bool,
        now: Date
    ) -> [PlanWindowSummary] {
        var out: [PlanWindowSummary] = []

        func activeReset(_ d: Date?) -> Date? {
            guard let d, d > now else { return nil }
            return d
        }
        func isExpiredOffline(_ d: Date?) -> Bool {
            guard isOffline, let d else { return false }
            return d <= now
        }
        func reconciledBurn(trackKey: String, input: PlanQuotaWindowInput, reset: Date?, ambiguous: Bool) -> QuotaBurnProjection? {
            guard !isOffline, !ambiguous, !trackKey.isEmpty else { return nil }
            return burnProjector.reconciledProjection(
                for: trackKey,
                expectedRemainingPercent: input.remainingFractionPercent,
                expectedResetAt: reset,
                expectedSampledAt: updatedAt,
                isFallbackTimestamp: false,
                now: now
            )
        }

        if let c5 = snap.fiveHour, !isExpiredOffline(c5.resetsAt) {
            let reset = activeReset(c5.resetsAt)
            let used = c5.displayPercent
            let dur = c5.durationSeconds ?? QuotaPaceLogic.fiveHourWindowSeconds
            let tag = c5.durationTag ?? "5H"
            out.append(PlanWindowSummary(
                id: "cc:\(QuotaBurnProjector.claudeCode5hKey)",
                source: .claudeCode,
                poolKind: .claudeAccount5h,
                poolId: "cc_5h",
                slot: 0,
                trackKey: QuotaBurnProjector.claudeCode5hKey,
                label: "CLAUDE",
                rawDisplayName: c5.label ?? c5.displayName,
                durationSeconds: dur,
                durationTag: tag,
                isMain: true,
                observation: .observed,
                usedPercent: used,
                remainingPercent: c5.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.claudeCode5hKey, input: c5, reset: reset, ambiguous: false)
            ))
        }

        if let c7 = snap.sevenDay, !isExpiredOffline(c7.resetsAt) {
            let reset = activeReset(c7.resetsAt)
            let used = c7.displayPercent
            let dur = c7.durationSeconds ?? QuotaPaceLogic.sevenDayWindowSeconds
            let tag = c7.durationTag ?? "7D"
            out.append(PlanWindowSummary(
                id: "cc:\(QuotaBurnProjector.claudeCodeWeeklyKey)",
                source: .claudeCode,
                poolKind: .claudeAccount7d,
                poolId: "cc_weekly",
                slot: 0,
                trackKey: QuotaBurnProjector.claudeCodeWeeklyKey,
                label: "CLAUDE",
                rawDisplayName: c7.label ?? c7.displayName,
                durationSeconds: dur,
                durationTag: tag,
                isMain: true,
                observation: .observed,
                usedPercent: used,
                remainingPercent: c7.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.claudeCodeWeeklyKey, input: c7, reset: reset, ambiguous: false)
            ))
        }

        if let sonnet = snap.sevenDaySonnet, !isExpiredOffline(sonnet.resetsAt) {
            let reset = activeReset(sonnet.resetsAt)
            let used = sonnet.displayPercent
            let dur = sonnet.durationSeconds ?? QuotaPaceLogic.sevenDayWindowSeconds
            let tag = sonnet.durationTag ?? "7D"
            out.append(PlanWindowSummary(
                id: "cc:\(QuotaBurnProjector.claudeCodeSonnetKey)",
                source: .claudeCode,
                poolKind: .claudeSonnet7d,
                poolId: "cc_sonnet",
                slot: 0,
                trackKey: QuotaBurnProjector.claudeCodeSonnetKey,
                label: "SONNET",
                rawDisplayName: sonnet.label ?? sonnet.displayName,
                durationSeconds: dur,
                durationTag: tag,
                isMain: false,
                observation: .observed,
                usedPercent: used,
                remainingPercent: sonnet.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: dur, now: now),
                burnProjection: reconciledBurn(trackKey: QuotaBurnProjector.claudeCodeSonnetKey, input: sonnet, reset: reset, ambiguous: false)
            ))
        }

        let scopedKeys = snap.scopedLimits.map { customScopedTrackKey(for: $0) }
        let ambiguous = ambiguousTrackKeys(scopedKeys)
        for (idx, lim) in snap.scopedLimits.enumerated() where !isExpiredOffline(lim.resetsAt) {
            let reset = activeReset(lim.resetsAt)
            let used = lim.displayPercent
            let trackKey = scopedKeys[idx]
            let verified: (seconds: TimeInterval, tag: String)? = {
                if let s = lim.durationSeconds, let t = lim.durationTag { return (s, t) }
                return verifiedWindowDuration(label: (lim.id ?? "") + " " + (lim.displayName ?? lim.label ?? ""))
            }()
            let pace = verified.flatMap {
                QuotaPaceLogic.compute(usedPercent: used, resetAt: reset, windowDurationSeconds: $0.seconds, now: now)
            }
            let name = lim.displayName ?? lim.label ?? lim.id ?? "SCOPED"
            out.append(PlanWindowSummary(
                id: "cc:\(trackKey):\(idx)",
                source: .claudeCode,
                poolKind: .claudeCustomScoped,
                poolId: lim.id ?? name,
                slot: idx,
                trackKey: trackKey,
                label: name.uppercased(),
                rawDisplayName: name,
                durationSeconds: verified?.seconds,
                durationTag: verified?.tag,
                isMain: false,
                observation: .observed,
                usedPercent: used,
                remainingPercent: lim.remainingPercent,
                resetAt: reset,
                sampledAt: updatedAt,
                pace: pace,
                burnProjection: reconciledBurn(trackKey: trackKey, input: lim, reset: reset, ambiguous: ambiguous.contains(trackKey))
            ))
        }

        return out
    }
}
