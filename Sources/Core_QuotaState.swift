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

    private func evictableTrackKey() -> String? {
        tracks.min { lhs, rhs in
            let lt = lhs.value.last?.timestamp.timeIntervalSince1970 ?? -Double.infinity
            let rt = rhs.value.last?.timestamp.timeIntervalSince1970 ?? -Double.infinity
            return lt != rt ? lt < rt : lhs.key < rhs.key
        }?.key
    }
}
