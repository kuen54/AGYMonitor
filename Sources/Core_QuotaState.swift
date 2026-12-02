import Foundation

// Plan quota, auth, 429 cooldown, fetch coalescing, generation guard & SWR token probe.
public enum CoreQuotaError: String, Equatable, Sendable { case unauthorized, rateLimited, networkFailure, decodeFailure }
public enum QuotaSource: String, Equatable, Sendable { case live, offlineCache }
public enum QuotaRefreshNotice: Equatable, Sendable { case none, rateLimited(retryAt: Date?), staleError(CoreQuotaError) }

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

    public static func shouldAutoRefreshOnTabEntry<Snapshot: Equatable & Sendable>(
        phase: QuotaPhase<Snapshot>, cooldownUntil: Date?, now: Date = Date(), minFreshInterval: TimeInterval = 30
    ) -> Bool {
        if phase.isLoading || (cooldownUntil.map { $0 > now } == true) || (phase.retryAt.map { $0 > now } == true) { return false }
        return phase.updatedAt.map { now.timeIntervalSince($0) > minFreshInterval } ?? true
    }
}

public struct QuotaFetchGenerationState: Equatable, Sendable {
    public private(set) var generation: UInt64
    public private(set) var activeGeneration: UInt64?
    public var hasActiveFetch: Bool { activeGeneration != nil }
    public init(generation: UInt64 = 0, activeGeneration: UInt64? = nil) { (self.generation, self.activeGeneration) = (generation, activeGeneration) }

    private mutating func bump() {
        generation &+= 1
        if generation == 0 { generation = 1 }
    }
    @discardableResult
    public mutating func beginFetch() -> UInt64 {
        bump()
        activeGeneration = generation
        return generation
    }
    public mutating func invalidate() {
        bump()
        activeGeneration = nil
    }
    public func isCurrent(_ gen: UInt64) -> Bool { activeGeneration == gen && generation == gen }
    @discardableResult
    public mutating func complete(_ gen: UInt64) -> Bool {
        guard isCurrent(gen) else { return false }
        activeGeneration = nil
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
}
