import Foundation
import Testing
@testable import AGYCore

@Suite("Core_QuotaState")
struct QuotaStateTests {

    @Test("QuotaCooldownState keeps 429 deadline across offline fallback and clears only on live success")
    func cooldownPreservedAcrossOfflineFallback() {
        let now = Date(timeIntervalSince1970: 10_000)
        let deadline = now.addingTimeInterval(300)
        var cooldown = QuotaCooldownState()

        cooldown.recordRateLimit(until: deadline)
        #expect(cooldown.isCoolingDown(at: now))
        #expect(cooldown.activeDeadline(at: now) == deadline)

        // Offline fallback MUST NOT clear cooldown
        cooldown.recordOfflineFallback()
        #expect(cooldown.isCoolingDown(at: now.addingTimeInterval(30)))
        #expect(cooldown.activeDeadline(at: now.addingTimeInterval(30)) == deadline)

        // Past deadline expires naturally
        #expect(!cooldown.isCoolingDown(at: deadline.addingTimeInterval(1)))

        // Live success clears immediately even before deadline
        cooldown.recordRateLimit(until: deadline)
        cooldown.recordLiveSuccess()
        #expect(!cooldown.isCoolingDown(at: now))
    }

    @Test("LiveQuotaHTTPOutcome distinguishes 429, 401/403, 200-empty decode error, and network failure")
    func httpClassification() {
        let dl = Date(timeIntervalSince1970: 20_000)
        #expect(LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: true, statuses: [200], rateLimitDeadline: nil) == .live)
        #expect(LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: false, statuses: [200, 429, 500], rateLimitDeadline: dl) == .rateLimited(retryAt: dl))
        #expect(LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: false, statuses: [401, 404], rateLimitDeadline: nil) == .unauthorized)
        #expect(LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: false, statuses: [403, -1], rateLimitDeadline: nil) == .unauthorized)
        #expect(LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: false, statuses: [200, 200], rateLimitDeadline: nil) == .decodeFailure)
        #expect(LiveQuotaHTTPOutcome.classifyLiveHTTP(hasMergedBuckets: false, statuses: [-1, 503], rateLimitDeadline: nil) == .networkFailure)
    }

    @Test("QuotaStateReducer preserves Plan tab visibility on .unauthorized and keeps 429 notice on offline snapshot")
    func quotaPhaseTransitions() {
        let t1 = Date(timeIntervalSince1970: 5_000)
        let retry = Date(timeIntervalSince1970: 5_300)
        var phase: QuotaPhase<String> = .noAccount
        #expect(!phase.hasAccountSurface)

        phase = QuotaStateReducer.reduce(phase, event: .tokenPresenceChanged(true))
        #expect(phase == .loading)
        #expect(phase.hasAccountSurface)

        // Auth failure MUST keep Plan tab visible so user can read the expired-auth hint
        phase = QuotaStateReducer.reduce(phase, event: .fetchFailed(.unauthorized, retryAt: nil, at: t1))
        #expect(phase == .failed(error: .unauthorized, retryAt: nil))
        #expect(phase.hasAccountSurface)

        // 429 + offline cache stays ready WITH rateLimited notice + retryAt
        phase = QuotaStateReducer.reduce(
            phase,
            event: .fetched("offline-snap", source: .offlineCache, at: t1, notice: .rateLimited(retryAt: retry))
        )
        #expect(phase.snapshot == "offline-snap")
        #expect(phase.isOfflineCached)
        #expect(phase.error == .rateLimited)
        #expect(phase.retryAt == retry)

        // Stale network error while ready preserves existing live snapshot with .staleError notice
        phase = QuotaStateReducer.reduce(
            phase,
            event: .fetched("live-snap", source: .live, at: t1, notice: .none)
        )
        phase = QuotaStateReducer.reduce(
            phase,
            event: .fetchFailed(.networkFailure, retryAt: nil, at: t1.addingTimeInterval(60))
        )
        #expect(phase.snapshot == "live-snap")
        #expect(phase.error == .networkFailure)

        // Live 401 when prior state was live moves directly to .failed(.unauthorized)
        phase = QuotaStateReducer.reduce(
            phase,
            event: .fetchFailed(.unauthorized, retryAt: nil, at: t1.addingTimeInterval(90))
        )
        #expect(phase == .failed(error: .unauthorized, retryAt: nil))
        #expect(phase.hasAccountSurface)
    }

    @Test("QuotaFetchGate serves cache/cooldown, coalesces in-flight, and queues forced follow-up on ⌘R")
    func quotaFetchGateCoalescingAndUpgrade() {
        var gate = QuotaFetchGate()
        let t0 = Date(timeIntervalSince1970: 10_000)

        // Fresh cache short-circuits non-forced fetch
        #expect(gate.request(force: false, cacheTimestamp: t0.addingTimeInterval(-10), ttl: 60, cooldownDeadline: nil, now: t0) == .serveCache)

        // Active 429 cooldown blocks even forced refreshes from hammering server
        let until = t0.addingTimeInterval(120)
        #expect(gate.request(force: true, cacheTimestamp: nil, ttl: 60, cooldownDeadline: until, now: t0) == .serveCooldown(retryAt: until))

        // Start a non-forced network fetch
        #expect(gate.request(force: false, cacheTimestamp: nil, ttl: 60, cooldownDeadline: nil, now: t0) == .startNetworkFetch(force: false))
        #expect(gate.isInFlight)

        // Non-forced caller coalesces without queueing a follow-up
        #expect(gate.request(force: false, cacheTimestamp: nil, ttl: 60, cooldownDeadline: nil, now: t0) == .coalesceIntoInFlight)
        #expect(!gate.pendingForcedFollowUp)

        // Forced ⌘R during non-forced in-flight queues a single forced follow-up
        #expect(gate.request(force: true, cacheTimestamp: nil, ttl: 60, cooldownDeadline: nil, now: t0) == .coalesceIntoInFlight)
        #expect(gate.pendingForcedFollowUp)

        // Completing the first fetch triggers the forced follow-up
        #expect(gate.complete() == true)
        #expect(gate.isInFlight)
        #expect(gate.currentForce)

        // Completing the forced follow-up leaves gate idle
        #expect(gate.complete() == false)
        #expect(!gate.isInFlight)
    }

    @Test("TokenPresenceProbeState performs SWR revalidation without overlapping probes")
    func tokenPresenceSWR() {
        var swr = TokenPresenceProbeState(ttl: 60)
        let t0 = Date(timeIntervalSince1970: 1_000)

        #expect(swr.evaluate(now: t0) == .probeSynchronously)
        swr.recordResult(true, at: t0)

        // Fresh within TTL
        #expect(swr.evaluate(now: t0.addingTimeInterval(30)) == .returnCached(true))

        // Stale past TTL triggers one background revalidation
        #expect(swr.evaluate(now: t0.addingTimeInterval(65)) == .returnCachedAndRevalidate(true))
        // Second call while revalidating does NOT spawn duplicate probe
        #expect(swr.evaluate(now: t0.addingTimeInterval(66)) == .returnCached(true))

        swr.recordResult(false, at: t0.addingTimeInterval(67))
        #expect(swr.evaluate(now: t0.addingTimeInterval(70)) == .returnCached(false))
    }

    @Test("shouldAutoRefreshOnTabEntry skips redundant probes during .loading and active 429 cooldown")
    func tabEntryAutoRefreshGate() {
        let now = Date(timeIntervalSince1970: 50_000)
        let future = now.addingTimeInterval(90)

        #expect(!QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: QuotaPhase<String>.loading, cooldownUntil: nil, now: now))
        #expect(!QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: QuotaPhase<String>.failed(error: .rateLimited, retryAt: future), cooldownUntil: nil, now: now))
        #expect(!QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: QuotaPhase<String>.noAccount, cooldownUntil: future, now: now))

        // Fresh snapshot (< 30s) skips refresh; stale snapshot (> 30s) refreshes
        let freshReady: QuotaPhase<String> = .ready(snapshot: "ok", source: .live, updatedAt: now.addingTimeInterval(-10), notice: .none)
        let staleReady: QuotaPhase<String> = .ready(snapshot: "ok", source: .live, updatedAt: now.addingTimeInterval(-45), notice: .none)
        #expect(!QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: freshReady, cooldownUntil: nil, now: now))
        #expect(QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: staleReady, cooldownUntil: nil, now: now))
    }

    @Test("QuotaFetchGate prioritizes active 429 cooldown over TTL cache, Retry enters .loading, cooldownExpired recovers, and SWR checks generation")
    func quotaCooldownPrecedenceAndRecovery() {
        var gate = QuotaFetchGate()
        let t0 = Date(timeIntervalSince1970: 80_000)
        let until = t0.addingTimeInterval(180)

        // Even with a fresh 10s-old offline cache, active 429 cooldown MUST return .serveCooldown (never wipe banner!)
        #expect(
            gate.request(
                force: false,
                cacheTimestamp: t0.addingTimeInterval(-10),
                ttl: 60,
                cooldownDeadline: until,
                now: t0
            ) == .serveCooldown(retryAt: until)
        )

        // Clicking Retry (.beginFetch) from .failed transitions immediately to .loading
        let failed: QuotaPhase<String> = .failed(error: .networkFailure, retryAt: nil)
        #expect(QuotaStateReducer.reduce(failed, event: .beginFetch) == .loading)

        // Cooldown expiry clears expired .rateLimited notice on ready snapshot and unlocks Retry on .failed
        let readyRL: QuotaPhase<String> = .ready(snapshot: "s", source: .offlineCache, updatedAt: t0, notice: .rateLimited(retryAt: until))
        #expect(QuotaStateReducer.reduce(readyRL, event: .cooldownExpired(now: until.addingTimeInterval(-1))) == readyRL)
        #expect(QuotaStateReducer.reduce(readyRL, event: .cooldownExpired(now: until)) == .ready(snapshot: "s", source: .offlineCache, updatedAt: t0, notice: .none))

        let failedRL: QuotaPhase<String> = .failed(error: .rateLimited, retryAt: until)
        #expect(QuotaStateReducer.reduce(failedRL, event: .cooldownExpired(now: until)) == .failed(error: .rateLimited, retryAt: nil))

        // Generation-stamped SWR probe never overwrites a newer forced probe
        var swr = TokenPresenceProbeState(ttl: 60)
        swr.recordResult(true, at: t0)
        _ = swr.evaluate(now: t0.addingTimeInterval(70))
        let staleGen = swr.generation
        // Forced probe supersedes SWR
        swr.recordResult(false, at: t0.addingTimeInterval(71))
        let staleRevalAccepted = swr.recordRevalidatedResult(true, generation: staleGen, at: t0.addingTimeInterval(72))
        #expect(!staleRevalAccepted)
        #expect(swr.cachedValue == false)
    }

    @Test("QuotaPhase tracks isRefreshing on .ready during .beginFetch and clears on completion, failure, or logout")
    func readyRefreshingFlagAndLoadingSemantics() {
        let t0 = Date(timeIntervalSince1970: 100_000)
        let retry = t0.addingTimeInterval(120)

        var phase: QuotaPhase<String> = .ready(snapshot: "snap-1", source: .live, updatedAt: t0, notice: .none)
        #expect(!phase.isLoading)
        #expect(!phase.isRefreshing)

        // Manual/background refresh while ready keeps snapshot visible AND flips isLoading/isRefreshing true
        phase = QuotaStateReducer.reduce(phase, event: .beginFetch)
        #expect(phase.isLoading)
        #expect(phase.isRefreshing)
        #expect(phase.snapshot == "snap-1")
        // Already refreshing -> tab entry gate skips redundant trigger
        #expect(!QuotaStateReducer.shouldAutoRefreshOnTabEntry(phase: phase, cooldownUntil: nil, now: t0.addingTimeInterval(60)))

        // Successful fetch clears isRefreshing
        phase = QuotaStateReducer.reduce(phase, event: .fetched("snap-2", source: .live, at: t0.addingTimeInterval(61), notice: .none))
        #expect(!phase.isLoading)
        #expect(!phase.isRefreshing)
        #expect(phase.snapshot == "snap-2")

        // Refreshing -> stale network failure clears isRefreshing while keeping snapshot + error notice
        phase = QuotaStateReducer.reduce(phase, event: .beginFetch)
        #expect(phase.isRefreshing)
        phase = QuotaStateReducer.reduce(phase, event: .fetchFailed(.rateLimited, retryAt: retry, at: t0.addingTimeInterval(70)))
        #expect(!phase.isRefreshing)
        #expect(!phase.isLoading)
        #expect(phase.error == .rateLimited)
        #expect(phase.retryAt == retry)

        // Cooldown expiry preserves isRefreshing if a refresh was started
        phase = QuotaStateReducer.reduce(phase, event: .beginFetch)
        #expect(phase.isRefreshing)
        phase = QuotaStateReducer.reduce(phase, event: .cooldownExpired(now: retry))
        #expect(phase.error == nil)
        #expect(phase.isRefreshing)

        // Logout clears everything to .noAccount
        phase = QuotaStateReducer.reduce(phase, event: .tokenPresenceChanged(false))
        #expect(phase == .noAccount)
        #expect(!phase.isLoading)
        #expect(!phase.isRefreshing)
    }

    @Test("QuotaFetchGenerationState prevents in-flight fetch from resurrecting Plan tab after logout or superseding refresh")
    func fetchGenerationPreventsPostLogoutResurrection() {
        var genState = QuotaFetchGenerationState()
        #expect(!genState.hasActiveFetch)
        #expect(!genState.isCurrent(0))

        // Fetch 1 starts
        let g1 = genState.beginFetch()
        #expect(g1 == 1)
        #expect(genState.hasActiveFetch)
        #expect(genState.isCurrent(g1))

        // User logs out (.noAccount) while fetch 1 is still in flight
        genState.invalidate()
        #expect(!genState.hasActiveFetch)
        #expect(!genState.isCurrent(g1))
        let staleAfterLogout = genState.complete(g1)
        #expect(!staleAfterLogout)

        // User signs back in; fetch 2 starts, then ⌘R starts fetch 3
        let g2 = genState.beginFetch()
        let g3 = genState.beginFetch()
        #expect(g2 < g3)
        #expect(!genState.isCurrent(g2))
        let staleSuperseded = genState.complete(g2)
        #expect(!staleSuperseded)
        #expect(genState.isCurrent(g3))
        let currentCompleted = genState.complete(g3)
        #expect(currentCompleted)
        // Duplicate completion for g3 is rejected
        let duplicateCompleted = genState.complete(g3)
        #expect(!duplicateCompleted)
        #expect(!genState.hasActiveFetch)
    }

    @Test("QuotaBurnProjector catches Swarm burst when cumulative QuotaPaceLogic says under budget (used < elapsed)")
    func burnProjectorCatchesSwarmBurstDespiteCumulativeUnderBudget() throws {
        // Empirical blind spot: idle 3.5h of a 5h window (elapsed = 70%), then Swarm burns 40% in 20m.
        // At t = 3h50m (70m before reset): used = 40%, elapsed = 76.7% -> cumulative delta = -37% (safe!),
        // yet instantaneous burn is 120%/h -> remaining 60% hits 0% in 30m (40m before resetAt)!
        let windowStart = Date(timeIntervalSince1970: 1_800_000_000)
        let resetAt = windowStart.addingTimeInterval(QuotaPaceLogic.fiveHourWindowSeconds)
        var projector = QuotaBurnProjector()

        // Operator sits idle at 100% for 3.5h
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100.0, resetsAt: resetAt, at: windowStart)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100.0, resetsAt: resetAt, at: windowStart.addingTimeInterval(1 * 3600))
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100.0, resetsAt: resetAt, at: windowStart.addingTimeInterval(2 * 3600))
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100.0, resetsAt: resetAt, at: windowStart.addingTimeInterval(3.5 * 3600))

        // Swarm burns 40% in 20m -> 60% left at t = 3h50m
        let burstNow = windowStart.addingTimeInterval(3.5 * 3600 + 20 * 60)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 60.0, resetsAt: resetAt, at: burstNow)

        // Verify cumulative QuotaPaceLogic misses it (delta < 0, isOverPaceWarning == false)
        let pace = try #require(QuotaPaceLogic.compute(
            usedPercent: 40,
            resetAt: resetAt,
            windowDurationSeconds: QuotaPaceLogic.fiveHourWindowSeconds,
            now: burstNow
        ))
        #expect(pace.paceDeltaPercent < 0)
        #expect(pace.isOverPaceWarning == false)

        // QuotaBurnProjector MUST detect 120%/h burn -> ETA 30m -> willExhaustBeforeReset == true
        let proj = try #require(projector.projection(for: QuotaBurnProjector.gemini5hKey, now: burstNow))
        #expect(abs(proj.burnPctPerHour - 120.0) < 0.01)
        let secs = try #require(proj.secondsToExhaustion)
        #expect(abs(secs - 1800.0) < 1.0)
        #expect(proj.projectedExhaustionAt == burstNow.addingTimeInterval(secs))
        #expect(proj.willExhaustBeforeReset == true)
    }

    @Test("QuotaBurnProjector purges pre-reset slope on resetAt shift > 60s or remaining jump > 1.5% and never computes negative burn")
    func burnProjectorResetBoundaryAndMonotonicity() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_100_000)
        let reset1 = t0.addingTimeInterval(2 * 3600)
        var projector = QuotaBurnProjector()

        // Heavy burn before reset: 80% -> 40% in 20m (120%/h -> willExhaustBeforeReset == true)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 80.0, resetsAt: reset1, at: t0)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 40.0, resetsAt: reset1, at: t0.addingTimeInterval(20 * 60))
        let preReset = try #require(projector.projection(for: QuotaBurnProjector.gemini5hKey))
        #expect(preReset.willExhaustBeforeReset == true)

        // Case 1: remainingPercent jumps up by > 1.5% (e.g. top-up or reset) -> purge prior samples!
        let tJump = t0.addingTimeInterval(25 * 60)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100.0, resetsAt: reset1, at: tJump)
        #expect(projector.samples(for: QuotaBurnProjector.gemini5hKey).count == 1)
        #expect(projector.projection(for: QuotaBurnProjector.gemini5hKey) == nil)

        // Case 2: resetsAt shifts forward by > 60s even when remaining doesn't jump up -> purge!
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 70.0, resetsAt: reset1, at: tJump.addingTimeInterval(10 * 60))
        #expect(projector.projection(for: QuotaBurnProjector.gemini5hKey)?.willExhaustBeforeReset == true)
        let reset2 = reset1.addingTimeInterval(5 * 3600)
        let tShift = tJump.addingTimeInterval(15 * 60)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 70.0, resetsAt: reset2, at: tShift)
        #expect(projector.samples(for: QuotaBurnProjector.gemini5hKey).count == 1)
        #expect(projector.projection(for: QuotaBurnProjector.gemini5hKey) == nil)

        // Case 3: Small upward jitter (<= 1.5%) and minor reset jitter (<= 60s) do NOT purge and clamp burn >= 0
        projector.record(trackKey: QuotaBurnProjector.claude5hKey, remainingPercent: 80.0, resetsAt: reset2, at: t0)
        projector.record(trackKey: QuotaBurnProjector.claude5hKey, remainingPercent: 81.0, resetsAt: reset2.addingTimeInterval(30), at: t0.addingTimeInterval(600))
        #expect(projector.samples(for: QuotaBurnProjector.claude5hKey).count == 2)
        let flatProj = try #require(projector.projection(for: QuotaBurnProjector.claude5hKey))
        #expect(flatProj.burnPctPerHour == 0.0)
        #expect(flatProj.projectedExhaustionAt == nil)
        #expect(flatProj.willExhaustBeforeReset == false)
    }

    @Test("QuotaBurnProjector deduplicates <15s spam refreshes, bounds ring buffer to 6, and handles 7D weekly ETA & edge cases")
    func burnProjectorDedupRingCapAndWeeklyETA() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_200_000)
        let reset5h = t0.addingTimeInterval(5 * 3600)
        var projector = QuotaBurnProjector()

        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 100.0, resetsAt: reset5h, at: t0)
        projector.record(trackKey: QuotaBurnProjector.gemini5hKey, remainingPercent: 90.0, resetsAt: reset5h, at: t0.addingTimeInterval(600))

        // Spam-refresh 10 times within <15s intervals with identical 90% remaining -> must NOT evict baseline sample!
        for step in 1...10 {
            projector.record(
                trackKey: QuotaBurnProjector.gemini5hKey,
                remainingPercent: 90.0,
                resetsAt: reset5h,
                at: t0.addingTimeInterval(600 + Double(step))
            )
        }
        let samplesAfterSpam = projector.samples(for: QuotaBurnProjector.gemini5hKey)
        #expect(samplesAfterSpam.count == 2)
        #expect(samplesAfterSpam.first?.timestamp == t0)
        #expect(samplesAfterSpam.first?.remainingPercent == 100.0)

        // Ring buffer stays strictly bounded to 6 samples when distinct samples arrive
        for i in 1...10 {
            projector.record(
                trackKey: QuotaBurnProjector.claude5hKey,
                remainingPercent: Double(100 - i * 2),
                resetsAt: reset5h,
                at: t0.addingTimeInterval(Double(i) * 120.0)
            )
        }
        #expect(projector.samples(for: QuotaBurnProjector.claude5hKey).count == QuotaBurnProjector.maxSamplesPerTrack)

        // dt < 30s returns nil; NaN/Inf/out-of-order samples are ignored
        projector.record(trackKey: "short_span", remainingPercent: 100.0, resetsAt: reset5h, at: t0)
        projector.record(trackKey: "short_span", remainingPercent: 95.0, resetsAt: reset5h, at: t0.addingTimeInterval(20))
        #expect(projector.projection(for: "short_span") == nil)
        projector.record(trackKey: "short_span", remainingPercent: .nan, resetsAt: reset5h, at: t0.addingTimeInterval(60))
        projector.record(trackKey: "short_span", remainingPercent: 90.0, resetsAt: reset5h, at: t0.addingTimeInterval(-10))
        #expect(projector.samples(for: "short_span").count == 2)

        // 7D weekly track: burning 1%/h with 18% remaining -> ETA 18h < 5d reset -> willExhaustBeforeReset == true
        let reset7d = t0.addingTimeInterval(5 * 86_400)
        projector.record(trackKey: QuotaBurnProjector.geminiWeeklyKey, remainingPercent: 20.0, resetsAt: reset7d, at: t0)
        projector.record(trackKey: QuotaBurnProjector.geminiWeeklyKey, remainingPercent: 18.0, resetsAt: reset7d, at: t0.addingTimeInterval(2 * 3600))
        let weeklyProj = try #require(projector.projection(for: QuotaBurnProjector.geminiWeeklyKey))
        #expect(abs(weeklyProj.burnPctPerHour - 1.0) < 0.01)
        #expect(abs((weeklyProj.secondsToExhaustion ?? 0) - 18 * 3600) < 1.0)
        #expect(weeklyProj.willExhaustBeforeReset == true)

        // Slow burn (< 0.5%/h) or exhausted (0%) or nil resetsAt never fires willExhaustBeforeReset
        projector.record(trackKey: QuotaBurnProjector.claudeWeeklyKey, remainingPercent: 90.0, resetsAt: reset7d, at: t0)
        projector.record(trackKey: QuotaBurnProjector.claudeWeeklyKey, remainingPercent: 89.8, resetsAt: reset7d, at: t0.addingTimeInterval(3600))
        let slowProj = try #require(projector.projection(for: QuotaBurnProjector.claudeWeeklyKey))
        #expect(slowProj.projectedExhaustionAt == nil)
        #expect(slowProj.willExhaustBeforeReset == false)

        // Single 1% quantization tick after slow trickle does not falsely extrapolate 60%/h
        projector.record(trackKey: "quant_noise", remainingPercent: 100.0, resetsAt: reset5h, at: t0)
        projector.record(trackKey: "quant_noise", remainingPercent: 99.0, resetsAt: reset5h, at: t0.addingTimeInterval(29 * 60))
        projector.record(trackKey: "quant_noise", remainingPercent: 98.0, resetsAt: reset5h, at: t0.addingTimeInterval(30 * 60))
        let noiseProj = try #require(projector.projection(for: "quant_noise"))
        #expect(noiseProj.burnPctPerHour < 10.0)
        #expect(noiseProj.willExhaustBeforeReset == false)
    }
}
