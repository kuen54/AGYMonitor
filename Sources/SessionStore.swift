import AppKit
import Combine
import Darwin
import Foundation

struct AcousticSessionSnapshot: Equatable, Sendable {
    let waitingIds, doneUnseenIds: Set<String>
}

/// Atomic immutable snapshot of live sessions, per-delegation resolution & source-qualified metadata.
/// Deliberately excludes `liveTPS` so high-frequency TPS ticks never trigger structural UI recomputation.
struct LiveSessionSnapshot: Equatable {
    let revision: UInt64
    let scannedAt: Double
    let resolution: DelegationResolution
    let labels: [String: String]
    let targetsByKey: [SessionKey: SessionTarget]
    let titlesByKey: [SessionKey: String]
    let instructionsByKey: [SessionKey: String]
    let contextSnapshotsByKey: [SessionKey: SessionContextSnapshot]
    let doneUnseenKeys: Set<SessionKey>
    let enabledSources: Set<AgentSource>
    var sourceAuthEpoch: UInt64 = 0

    static let empty = LiveSessionSnapshot(
        revision: 0,
        scannedAt: 0,
        resolution: .empty,
        labels: [:],
        targetsByKey: [:],
        titlesByKey: [:],
        instructionsByKey: [:],
        contextSnapshotsByKey: [:],
        doneUnseenKeys: [],
        enabledSources: [.antigravity]
    )

    var sessions: [SessionInfo] { resolution.sessions }
    var topLevelSessions: [SessionInfo] { SessionLogic.topLevelSessions(resolution.sessions) }
    var anyDoneUnseen: Bool { !doneUnseenKeys.isEmpty }
    var hasAnyDelegation: Bool { resolution.hasAnyActiveDelegation }
}

/// Pending Live tab reveal triggered from Notch delegated wing click (consumed once by `SessionTabView`).
struct PendingLiveReveal: Equatable {
    let id: UInt64
    let ownerSessionKey: SessionKey
    let delegationKey: DelegationKey
}

/// Live Antigravity session & Black Box replay store.
final class SessionStore: ObservableObject {
    // Stage 2 atomic structural snapshot (excludes liveTPS for 120Hz isolation!)
    @Published private(set) var liveSnapshot: LiveSessionSnapshot = .empty
    @Published private(set) var pendingLiveReveal: PendingLiveReveal?
    /// Monotonic revision bumped ONLY when background standalone-replay playability cache updates (R2 P1-4).
    @Published private(set) var standaloneReplayProbeRevision: UInt64 = 0

    // Legacy deduplicated published fields (retained for backwards compatibility across existing observers)
    @Published var sessions: [SessionInfo] = []
    @Published var labels: [String: String] = [:]
    @Published var targets: [String: SessionTarget] = [:]
    @Published var titles: [String: String] = [:]
    @Published var instructions: [String: String] = [:]
    @Published var jumpHint: String?
    @Published var anyDoneUnseen = false
    @Published var doneUnseen: Set<String> = []
    @Published var contextSnapshots: [String: SessionContextSnapshot] = [:]
    @Published var liveTPS: LiveTPSSnapshot = .idle
    @Published var hasCompletedInitialScan = false
    @Published var acousticSnapshot: AcousticSessionSnapshot?
    @Published var deckMode: SessionDeckMode = .live {
        didSet {
            if oldValue != deckMode {
                invalidateReplayNavigation()
            }
        }
    }
    @Published var replayState = ReplayStoreState()

    var replayMissions: [ReplayMissionSummary] { replayState.missions }
    var selectedReplayMissionId: String? { replayState.selectedMissionId }
    var activeReplay: ReplayTimeline? { replayState.activeReplay }
    var isReplayIndexLoading: Bool { replayState.isIndexLoading }
    var activeReplayDelegationFocus: ReplayDelegationFocusResolution? { replayState.resolvedDelegationFocus }
    var activeReplayTargetNotice: ReplayTargetNotice? { replayState.targetNotice }

    var topLevelSessions: [SessionInfo] { SessionLogic.topLevelSessions(sessions) }
    var liveCount: Int { topLevelSessions.count }
    var anyBusy: Bool { sessions.contains { $0.status == .busy } }
    var anyWaiting: Bool { topLevelSessions.contains(where: \.needsAttention) }

    var groups: [SessionGroup] {
        SessionLogic.grouped(topLevelSessions).map { g in
            guard let refined = labels[g.cwd], refined != g.label else { return g }
            return SessionGroup(cwd: g.cwd, label: refined, sessions: g.sessions)
        }
    }

    var onSecondaryFocusWillActivate: (() -> Void)?
    var onSecondaryFocusDidFinish: ((Bool) -> Void)?

    private lazy var monitor = SessionMonitor { [weak self] in self?.applyScan($0) }
    private let jumper = SessionJumper()
    private var jumpHintBanner = TransientBannerState()
    private var jumpHintClear: DispatchWorkItem?
    private lazy var replayService = SessionReplayService()
    private let replayGenBox = AtomicGenerationBox()
    private var snapshotRevision: UInt64 = 0
    private var revealCounter: UInt64 = 0
    private var enabledSources: Set<AgentSource> = [.antigravity]
    private var sourceAuthEpoch: UInt64 = 0
    private var acousticFilter = BoundedAcousticDelegationFilter()
    private var lastObservedSessions: [SessionInfo] = []
    private var lastDelegationManifests: [DelegationManifestRecord] = []
    private var lastAlivePids: Set<Int> = []
    private var jumpRequestSeq: UInt64 = 0
    private var inFlightSecondaryFocusSeq: UInt64?

    private struct StandaloneReplayProbeKey: Hashable {
        let authEpoch: UInt64
        let source: AgentSource
        let threadId: String
    }
    private static let standaloneProbeTTL: TimeInterval = 15.0
    private var standalonePlayabilityCache: [StandaloneReplayProbeKey: (playable: Bool, checkedAt: Double)] = [:]
    private var inFlightStandaloneProbes = Set<StandaloneReplayProbeKey>()
    private var replayNavGate = ReplayNavigationGate()

    enum SessionFocusIntent {
        case primaryRootJump
        case secondaryFocus
    }

    private final class AtomicGenerationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var timelineGen = 0
        private var indexGen = 0
        private var authEpoch: UInt64 = 0
        private var navGen: UInt64 = 0
        func setTimeline(_ gen: Int, authEpoch epoch: UInt64) {
            lock.withLock { timelineGen = gen; authEpoch = epoch }
        }
        func setIndex(_ gen: Int, authEpoch epoch: UInt64) {
            lock.withLock { indexGen = gen; authEpoch = epoch }
        }
        func setAuthEpoch(_ epoch: UInt64) {
            lock.withLock { authEpoch = epoch }
        }
        func setNavGen(_ gen: UInt64, authEpoch epoch: UInt64) {
            lock.withLock { navGen = gen; authEpoch = epoch }
        }
        func matchesTimeline(_ expected: Int, authEpoch expectedEpoch: UInt64) -> Bool {
            lock.withLock { timelineGen == expected && authEpoch == expectedEpoch }
        }
        func matchesIndex(_ expected: Int, authEpoch expectedEpoch: UInt64) -> Bool {
            lock.withLock { indexGen == expected && authEpoch == expectedEpoch }
        }
        func matchesAuthEpoch(_ expectedEpoch: UInt64) -> Bool {
            lock.withLock { authEpoch == expectedEpoch }
        }
        func matchesNav(_ expectedGen: UInt64, authEpoch expectedEpoch: UInt64) -> Bool {
            lock.withLock { navGen == expectedGen && authEpoch == expectedEpoch }
        }
    }

    private func invalidateReplayNavigation(authEpoch: UInt64? = nil) {
        let nextGen = replayNavGate.invalidate(authEpoch: authEpoch)
        replayGenBox.setNavGen(nextGen, authEpoch: replayNavGate.authEpoch)
    }

    private func assign<T: Equatable>(_ kp: ReferenceWritableKeyPath<SessionStore, T>, _ value: T) {
        if self[keyPath: kp] != value { self[keyPath: kp] = value }
    }

    private func applyScan(_ scan: SessionScan) {
        // P0-12: Drop any out-of-order scan from an older source authorization epoch.
        guard scan.sourceAuthEpoch == sourceAuthEpoch, scan.enabledSources == enabledSources else { return }
        lastObservedSessions = scan.rawObservedSessions
        lastDelegationManifests = scan.delegationManifests
        lastAlivePids = scan.alivePids

        let structuralChanged =
            liveSnapshot.resolution != scan.resolution
            || liveSnapshot.labels != scan.labels
            || liveSnapshot.targetsByKey != scan.targetsByKey
            || liveSnapshot.titlesByKey != scan.titlesByKey
            || liveSnapshot.instructionsByKey != scan.instructionsByKey
            || liveSnapshot.contextSnapshotsByKey != scan.contextSnapshotsByKey
            || liveSnapshot.doneUnseenKeys != scan.doneUnseenKeys
            || liveSnapshot.enabledSources != scan.enabledSources

        if structuralChanged {
            snapshotRevision &+= 1
            liveSnapshot = LiveSessionSnapshot(
                revision: snapshotRevision,
                scannedAt: scan.scannedAt,
                resolution: scan.resolution,
                labels: scan.labels,
                targetsByKey: scan.targetsByKey,
                titlesByKey: scan.titlesByKey,
                instructionsByKey: scan.instructionsByKey,
                contextSnapshotsByKey: scan.contextSnapshotsByKey,
                doneUnseenKeys: scan.doneUnseenKeys,
                enabledSources: scan.enabledSources, sourceAuthEpoch: sourceAuthEpoch
            )
        }

        assign(\.sessions, scan.sessions)
        assign(\.labels, scan.labels)
        assign(\.targets, scan.targets)
        assign(\.titles, scan.titles)
        assign(\.instructions, scan.instructions)
        assign(\.anyDoneUnseen, scan.anyDoneUnseen)
        assign(\.doneUnseen, scan.doneUnseenIds)
        assign(\.contextSnapshots, scan.contextSnapshots)
        assign(\.liveTPS, scan.liveTPS)
        assign(\.hasCompletedInitialScan, true)

        // P0-09: Separate top-level direct parent waiting from 120s source-qualified delegation dedup.
        let visible = SessionLogic.topLevelSessions(scan.sessions)
        let visibleKeys = Set(visible.map(\.sessionKey))
        let waiting = acousticFilter.stabilizeWaitingIds(resolution: scan.resolution, now: scan.scannedAt)
        let audibleDone = Set(scan.doneUnseenKeys.intersection(visibleKeys).map {
            $0.source == .antigravity ? $0.rawId : "\($0.source.rawValue)\u{001F}\($0.rawId)"
        })
        assign(\.acousticSnapshot, AcousticSessionSnapshot(waitingIds: waiting, doneUnseenIds: audibleDone))

        // R2 P1-4: Pre-warm background playability cache for verified delegated threads (never blocking UI render).
        for item in scan.resolution.itemByKey.values {
            prefetchStandaloneReplayPlayability(for: item)
        }
    }

    func startMonitoring() { monitor.start() }

    func setEnabledSources(_ sources: Set<AgentSource>) {
        var normalized = sources
        normalized.insert(.antigravity)
        guard normalized != enabledSources else { return }
        enabledSources = normalized
        sourceAuthEpoch &+= 1
        let epoch = sourceAuthEpoch
        replayGenBox.setAuthEpoch(epoch)
        invalidateReplayNavigation(authEpoch: epoch)
        standalonePlayabilityCache.removeAll(keepingCapacity: false)
        inFlightStandaloneProbes.removeAll(keepingCapacity: false)
        standaloneReplayProbeRevision &+= 1
        monitor.setEnabledSources(normalized, authEpoch: epoch)
        replayService.setEnabledSources(normalized, authEpoch: epoch)

        // R2 P0-5: Immediately purge all disabled external sessions, external-log fields, legacy maps,
        // liveTPS, acoustic state & stale reveals without waiting for the next scan!
        pruneLiveSnapshotForDisabledSources(normalized)

        // R2 P0-1: Route through ReplayStoreMachine.enabledSourcesChanged so strict targeted/standalone
        // replays preserve unavailable notice instead of silently redirecting to AGY missions[0].
        dispatchReplay(.enabledSourcesChanged(normalized, isBlackBoxActive: deckMode == .blackBox, now: Date()))
    }

    private func pruneLiveSnapshotForDisabledSources(_ allowed: Set<AgentSource>) {
        let cur = liveSnapshot
        let now = cur.scannedAt > 0 ? cur.scannedAt : Date().timeIntervalSince1970
        let observedToKeep = lastObservedSessions.filter { allowed.contains($0.source) }
        lastObservedSessions = observedToKeep
        // R3 P0-2: Rebuild strictly from pre-reconciliation observed sessions so synthetic placeholders
        // reusing `manifest.childThreadId` can NEVER be promoted to `.matchedLive` on unrelated source toggles!
        let prunedResolution = SessionLogic.pruneForDisabledSources(
            resolution: cur.resolution,
            rawObservedSessions: observedToKeep,
            manifests: lastDelegationManifests,
            alivePids: lastAlivePids,
            allowedSources: allowed,
            now: now
        )
        let realObservedKeys = prunedResolution.observedSessionKeys.subtracting(prunedResolution.syntheticSessionKeys)
        let keptTargetsByKey = cur.targetsByKey.filter { allowed.contains($0.key.source) && realObservedKeys.contains($0.key) }
        let keptTitlesByKey = cur.titlesByKey.filter { allowed.contains($0.key.source) && realObservedKeys.contains($0.key) }
        let keptInstByKey = cur.instructionsByKey.filter { allowed.contains($0.key.source) && realObservedKeys.contains($0.key) }
        let keptCtxByKey = cur.contextSnapshotsByKey.filter { allowed.contains($0.key.source) && realObservedKeys.contains($0.key) }
        let keptDoneKeys = cur.doneUnseenKeys.filter { allowed.contains($0.source) && realObservedKeys.contains($0) }
        let keptSessions = prunedResolution.sessions
        // R3 P1-1: Synchronously prune workspace labels strictly to surviving sessions' cwds!
        let keptLabels = SessionLogic.pruneWorkspaceLabels(cur.labels, for: keptSessions)

        let rawIdCounts = Dictionary(keptSessions.map { ($0.sessionId, 1) }, uniquingKeysWith: +)
        func projectUnambiguous<V>(_ map: [SessionKey: V]) -> [String: V] {
            var out: [String: V] = [:]
            for (k, v) in map where (rawIdCounts[k.rawId] ?? 0) <= 1 { out[k.rawId] = v }
            return out
        }
        func projectBestEffort<V>(_ map: [SessionKey: V]) -> [String: V] {
            var out: [String: V] = [:]
            for (k, v) in map where k.source != .antigravity { out[k.rawId] = v }
            for (k, v) in map where k.source == .antigravity { out[k.rawId] = v }
            return out
        }

        snapshotRevision &+= 1
        liveSnapshot = LiveSessionSnapshot(
            revision: snapshotRevision,
            scannedAt: now,
            resolution: prunedResolution,
            labels: keptLabels,
            targetsByKey: keptTargetsByKey,
            titlesByKey: keptTitlesByKey,
            instructionsByKey: keptInstByKey,
            contextSnapshotsByKey: keptCtxByKey,
            doneUnseenKeys: keptDoneKeys,
            enabledSources: allowed, sourceAuthEpoch: sourceAuthEpoch
        )

        if let pending = pendingLiveReveal {
            let stillValid = prunedResolution.itemByKey[pending.delegationKey]?.parentSessionKey == pending.ownerSessionKey
                && keptSessions.contains(where: { $0.sessionKey == pending.ownerSessionKey })
            if !stillValid {
                pendingLiveReveal = nil
            }
        }

        assign(\.sessions, keptSessions)
        assign(\.labels, keptLabels)
        assign(\.targets, projectUnambiguous(keptTargetsByKey))
        assign(\.titles, projectBestEffort(keptTitlesByKey))
        assign(\.instructions, projectBestEffort(keptInstByKey))
        assign(\.contextSnapshots, projectBestEffort(keptCtxByKey))
        assign(\.doneUnseen, Set(keptDoneKeys.map(\.rawId)))
        assign(\.anyDoneUnseen, !keptDoneKeys.isEmpty)
        assign(\.liveTPS, .idle)

        let visible = SessionLogic.topLevelSessions(keptSessions)
        let visibleKeys = Set(visible.map(\.sessionKey))
        let waiting = acousticFilter.stabilizeWaitingIds(resolution: prunedResolution, now: now)
        let audibleDone = Set(keptDoneKeys.intersection(visibleKeys).map {
            $0.source == .antigravity ? $0.rawId : "\($0.source.rawValue)\u{001F}\($0.rawId)"
        })
        assign(\.acousticSnapshot, AcousticSessionSnapshot(waitingIds: waiting, doneUnseenIds: audibleDone))

        for item in prunedResolution.itemByKey.values {
            prefetchStandaloneReplayPlayability(for: item)
        }
    }

    private func cancelInFlightSecondaryFocusIfNeeded() {
        if inFlightSecondaryFocusSeq != nil {
            inFlightSecondaryFocusSeq = nil
            onSecondaryFocusDidFinish?(false)
        }
    }

    func markSeen(_ sessionKey: SessionKey) { monitor.markSeen(sessionKey: sessionKey) }
    func markSeen(_ sessionId: String) { monitor.markSeen(sessionId: sessionId) }
    func trimIdleMemory() { monitor.trimIdleCaches() }

    func setActive(_ active: Bool) {
        if !active {
            setJumpHint(nil)
            cancelInFlightSecondaryFocusIfNeeded()
        }
        monitor.setActive(active)
    }

    func stopMonitoring() {
        cancelInFlightSecondaryFocusIfNeeded()
        invalidateReplayNavigation()
        lastObservedSessions.removeAll(keepingCapacity: false)
        lastDelegationManifests.removeAll(keepingCapacity: false)
        lastAlivePids.removeAll(keepingCapacity: false)
        monitor.stop()
        acousticFilter.reset()
        assign(\.hasCompletedInitialScan, false)
        assign(\.acousticSnapshot, nil)
    }

    // MARK: - Notch -> Live Tab Reveal Handoff (P0-08)

    /// Re-verifies current ownership & round before switching to Live and requesting reveal.
    /// Returns false and shows `"taskUpdated"` without mutating deck/filter if the alert is stale!
    @discardableResult
    func requestRevealDelegation(ownerSessionKey: SessionKey, delegationKey: DelegationKey) -> Bool {
        guard let current = liveSnapshot.resolution.itemByKey[delegationKey],
              current.parentSessionKey == ownerSessionKey,
              current.round == delegationKey.round,
              liveSnapshot.resolution.sessions.contains(where: { $0.sessionKey == ownerSessionKey }) else {
            setJumpHint("taskUpdated")
            return false
        }
        invalidateReplayNavigation()
        deckMode = .live
        revealCounter &+= 1
        pendingLiveReveal = PendingLiveReveal(
            id: revealCounter,
            ownerSessionKey: ownerSessionKey,
            delegationKey: delegationKey
        )
        return true
    }

    func consumePendingLiveReveal(id: UInt64) {
        if pendingLiveReveal?.id == id {
            pendingLiveReveal = nil
        }
    }

    // MARK: - Black Box Replay & Targeted Delegation Jump

    func openBlackBox(preferredMissionId: String? = nil, force: Bool = false) {
        invalidateReplayNavigation()
        let liveIds = encodedLiveReplayIds()
        let targetId = (preferredMissionId?.isEmpty == false) ? preferredMissionId : replayState.selectedMissionId
        let effectiveForce = force || targetId.map { liveIds.contains($0) } == true
        dispatchReplay(.openBlackBox(preferredMissionId: preferredMissionId, force: effectiveForce, now: Date()))
    }

    /// Background/⌘R refresh preserving any active targeted delegation or strict standalone mission (P0-10).
    func refreshBlackBox(force: Bool = true) {
        dispatchReplay(.refreshKeepingTarget(force: force, now: Date()))
    }

    /// Re-verifies the immutable delegation fingerprint against the latest live snapshot, opens AGY combined replay
    /// (root first, verified parent fallback), and seeks to the exact dispatch beam matching `(source, jobId, round)`.
    @discardableResult
    func openBlackBoxForDelegation(_ fingerprint: DelegationActionFingerprint) -> Bool {
        switch SessionLogic.verifyDelegationReplayTarget(
            fingerprint: fingerprint,
            currentResolution: liveSnapshot.resolution,
            enabledSources: enabledSources
        ) {
        case .verifiedOpenReplay(let target, _):
            invalidateReplayNavigation()
            deckMode = .blackBox
            dispatchReplay(.openForDelegation(target: target, force: true, now: Date()))
            return true
        case .stale(let reason):
            setJumpHint(reason)
            return false
        case .verifiedCopy, .verifiedJumpParent, .verifiedFocusChild:
            return false
        }
    }

    @discardableResult
    func openBlackBoxForDelegation(_ expected: DelegationItem) -> Bool {
        openBlackBoxForDelegation(expected.actionFingerprint)
    }

    /// Non-blocking O(1) playability check for standalone child-only Replay (R2 P1-4):
    /// NEVER scans disk on the UI render thread; populates & refreshes asynchronously on background queue.
    func canOpenStandaloneDelegationReplay(for item: DelegationItem) -> Bool {
        guard enabledSources.contains(item.childSource),
              let tid = item.verifiedThreadId,
              !SessionLogic.isSyntheticTemporarySessionId(tid) else { return false }
        let key = StandaloneReplayProbeKey(authEpoch: sourceAuthEpoch, source: item.childSource, threadId: tid)
        let now = Date().timeIntervalSinceReferenceDate
        if let hit = standalonePlayabilityCache[key] {
            if now - hit.checkedAt >= Self.standaloneProbeTTL {
                scheduleStandaloneReplayProbe(key: key)
            }
            return hit.playable
        }
        scheduleStandaloneReplayProbe(key: key)
        return false
    }

    func prefetchStandaloneReplayPlayability(for item: DelegationItem) {
        guard enabledSources.contains(item.childSource),
              let tid = item.verifiedThreadId,
              !SessionLogic.isSyntheticTemporarySessionId(tid) else { return }
        let key = StandaloneReplayProbeKey(authEpoch: sourceAuthEpoch, source: item.childSource, threadId: tid)
        let now = Date().timeIntervalSinceReferenceDate
        if let hit = standalonePlayabilityCache[key], now - hit.checkedAt < Self.standaloneProbeTTL { return }
        scheduleStandaloneReplayProbe(key: key)
    }

    private func scheduleStandaloneReplayProbe(key: StandaloneReplayProbeKey) {
        guard !inFlightStandaloneProbes.contains(key) else { return }
        // Defer state mutation off any active SwiftUI body evaluation pass.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sourceAuthEpoch == key.authEpoch,
                  self.enabledSources.contains(key.source),
                  !self.inFlightStandaloneProbes.contains(key) else { return }
            self.inFlightStandaloneProbes.insert(key)
            let box = self.replayGenBox
            let epoch = key.authEpoch
            self.replayService.checkStandaloneReplayPlayableAsync(
                source: key.source,
                rawThreadId: key.threadId,
                isCurrent: { box.matchesAuthEpoch(epoch) }
            ) { [weak self] playable in
                guard let self else { return }
                self.inFlightStandaloneProbes.remove(key)
                guard self.sourceAuthEpoch == epoch, self.enabledSources.contains(key.source) else { return }
                let prev = self.standalonePlayabilityCache[key]?.playable
                self.standalonePlayabilityCache[key] = (playable, Date().timeIntervalSinceReferenceDate)
                if prev != playable {
                    self.standaloneReplayProbeRevision &+= 1
                }
            }
        }
    }

    /// Re-verifies immutable fingerprint in memory, then asynchronously re-verifies actual step playability
    /// on background queue before switching to `.blackBox` / opening strict standalone replay (R2 P1-4).
    /// When `onVerifiedOpen` is supplied, caller switches local deck mode strictly inside that callback!
    @discardableResult
    func openStandaloneDelegationReplay(
        for fingerprint: DelegationActionFingerprint,
        onVerifiedOpen: (() -> Void)? = nil
    ) -> Bool {
        switch SessionLogic.verifyDelegationReplayTarget(
            fingerprint: fingerprint,
            currentResolution: liveSnapshot.resolution,
            enabledSources: enabledSources
        ) {
        case .verifiedOpenReplay(let target, let current):
            guard let standalone = target.standaloneChildMissionId,
                  let tid = current.verifiedThreadId,
                  !SessionLogic.isSyntheticTemporarySessionId(tid) else {
                setJumpHint("taskUpdated")
                return false
            }
            let ticket = replayNavGate.beginRequest()
            replayGenBox.setNavGen(ticket.generation, authEpoch: ticket.authEpoch)
            let probeKey = StandaloneReplayProbeKey(authEpoch: ticket.authEpoch, source: current.childSource, threadId: tid)
            let box = replayGenBox
            replayService.checkStandaloneReplayPlayableAsync(
                source: current.childSource,
                rawThreadId: tid,
                isCurrent: { box.matchesNav(ticket.generation, authEpoch: ticket.authEpoch) }
            ) { [weak self] playable in
                guard let self,
                      self.replayNavGate.isCurrent(generation: ticket.generation, authEpoch: ticket.authEpoch),
                      self.sourceAuthEpoch == ticket.authEpoch else { return }
                let prev = self.standalonePlayabilityCache[probeKey]?.playable
                self.standalonePlayabilityCache[probeKey] = (playable, Date().timeIntervalSinceReferenceDate)
                if prev != playable {
                    self.standaloneReplayProbeRevision &+= 1
                }
                guard playable,
                      case .verifiedOpenReplay(let liveTarget, _) = SessionLogic.verifyDelegationReplayTarget(
                        fingerprint: fingerprint,
                        currentResolution: self.liveSnapshot.resolution,
                        enabledSources: self.enabledSources
                      ),
                      let liveStandalone = liveTarget.standaloneChildMissionId,
                      liveStandalone == standalone else {
                    self.setJumpHint("taskUpdated")
                    return
                }
                self.deckMode = .blackBox
                // P0-10: Strict standalone open — NEVER falls back to missions.first if the log disappears!
                self.dispatchReplay(.openStrictMission(missionId: liveStandalone, delegationKey: fingerprint.key, force: true, now: Date()))
                onVerifiedOpen?()
            }
            return true
        case .stale(let reason):
            setJumpHint(reason)
            return false
        case .verifiedCopy, .verifiedJumpParent, .verifiedFocusChild:
            return false
        }
    }

    @discardableResult
    func openStandaloneDelegationReplay(for expected: DelegationItem, onVerifiedOpen: (() -> Void)? = nil) -> Bool {
        openStandaloneDelegationReplay(for: expected.actionFingerprint, onVerifiedOpen: onVerifiedOpen)
    }

    func selectReplayMission(_ id: String, force: Bool = false) {
        if !id.isEmpty {
            invalidateReplayNavigation()
            dispatchReplay(.selectMission(id: id, force: force))
        }
    }

    private func liveSessionKeys() -> Set<SessionKey> {
        Set(liveSnapshot.sessions.map(\.sessionKey))
    }

    private func encodedLiveReplayIds() -> Set<String> {
        Set(liveSnapshot.sessions.map(\.sessionKey.replayMissionId).filter { !$0.isEmpty })
    }

    func queryTopSessions(
        filter: SessionDrillDownFilter,
        sources: Set<AgentSource> = [.antigravity],
        limit: Int = CostDrillDownMachine.maxSessions,
        isCurrent: (@Sendable () -> Bool)? = nil,
        completion: @escaping ([SessionSummaryDigest]) -> Void
    ) {
        let epoch = sourceAuthEpoch
        let box = replayGenBox
        replayService.queryTopSessionsAsync(
            filter: filter,
            sources: sources,
            liveSessionKeys: liveSessionKeys(),
            limit: limit,
            isCurrent: { box.matchesAuthEpoch(epoch) && (isCurrent?() ?? true) },
            completion: completion
        )
    }

    private func dispatchReplay(_ event: ReplayStoreEvent) {
        let effects = ReplayStoreMachine.reduce(&replayState, event: event)
        let epoch = sourceAuthEpoch
        replayGenBox.setTimeline(replayState.timelineGeneration, authEpoch: epoch)
        replayGenBox.setIndex(replayState.indexGeneration, authEpoch: epoch)
        for effect in effects {
            switch effect {
            case .scanIndex(let gen):
                let ensuredId = replayState.pendingPreferredMissionId ?? replayState.selectedMissionId
                let box = replayGenBox
                replayService.listRecentMissionsAsync(
                    liveSessionKeys: liveSessionKeys(),
                    ensuringMissionId: ensuredId,
                    isCurrent: { box.matchesIndex(gen, authEpoch: epoch) }
                ) { [weak self] m in
                    guard let self, self.sourceAuthEpoch == epoch else { return }
                    self.dispatchReplay(.indexLoaded(generation: gen, missions: m, now: Date()))
                }
            case .loadTimeline(let id, let gen):
                let box = replayGenBox
                replayService.loadTimelineAsync(
                    missionId: id,
                    isCurrent: { box.matchesTimeline(gen, authEpoch: epoch) }
                ) { [weak self] tl in
                    guard let self, self.sourceAuthEpoch == epoch else { return }
                    self.dispatchReplay(.timelineLoaded(generation: gen, missionId: id, timeline: tl))
                }
            }
        }
    }

    // MARK: - Live Action Re-Verification & Source-Qualified Jump Targeting

    @MainActor
    func openDelegationInCodexApp(key: DelegationKey, fingerprint: DelegationActionFingerprint) {
        guard let url = SessionLogic.verifiedCodexThreadURL(
            key: key, fingerprint: fingerprint, currentResolution: liveSnapshot.resolution,
            enabledSources: enabledSources, sourceAuthEpoch: sourceAuthEpoch
        ) else {
            setJumpHint("taskUpdated")
            return
        }
        onSecondaryFocusWillActivate?()
        let opened = NSWorkspace.shared.open(url)
        onSecondaryFocusDidFinish?(opened)
        if !opened { setJumpHint("sessionJumpFailed") }
    }

    /// Owned by one visible drawer's SwiftUI task. No file observation in the session scan.
    @MainActor
    func observeDelegationStream(
        key: DelegationKey, epoch: UInt64, update: ([DelegationStreamPreviewEntry]) -> Void
    ) async {
        let reader = DelegationTailReader()
        let box = replayGenBox
        while !Task.isCancelled, epoch == sourceAuthEpoch, enabledSources.contains(key.childSource),
              let item = liveSnapshot.resolution.itemByKey[key], let root = item.manifestDir {
            let entries = await reader.preview(root: root, key: key) { box.matchesAuthEpoch(epoch) }
            guard !Task.isCancelled, epoch == sourceAuthEpoch, enabledSources.contains(key.childSource),
                  liveSnapshot.resolution.itemByKey[key]?.manifestDir == root else { return }
            update(entries)
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
        }
    }

    /// Re-verifies full immutable `DelegationActionFingerprint` before copying.
    func verifiedCopyCommand(for fingerprint: DelegationActionFingerprint, action: LiveCopyAction) -> String? {
        switch SessionLogic.verifyDelegationCopyAction(
            fingerprint: fingerprint,
            action: action,
            currentResolution: liveSnapshot.resolution,
            enabledSources: enabledSources
        ) {
        case .verifiedCopy(let cmd):
            return cmd
        case .stale(let reason):
            setJumpHint(reason)
            return nil
        case .verifiedJumpParent, .verifiedFocusChild, .verifiedOpenReplay:
            return nil
        }
    }

    func verifiedCopyCommand(for expected: DelegationItem, action: LiveCopyAction) -> String? {
        verifiedCopyCommand(for: expected.actionFingerprint, action: action)
    }

    /// Re-verifies full fingerprint and secondary-focuses parent AGY session (no markSeen, preserves panel open) (P0-04/P0-05).
    @discardableResult
    func jumpToVerifiedDelegationParent(for fingerprint: DelegationActionFingerprint) -> Bool {
        switch SessionLogic.verifyDelegationJumpParent(
            fingerprint: fingerprint,
            currentResolution: liveSnapshot.resolution
        ) {
        case .verifiedJumpParent(let parentKey):
            return focusSession(sessionKey: parentKey, intent: .secondaryFocus)
        case .stale(let reason):
            setJumpHint(reason)
            return false
        case .verifiedCopy, .verifiedFocusChild, .verifiedOpenReplay:
            return false
        }
    }

    @discardableResult
    func jumpToVerifiedDelegationParent(for expected: DelegationItem) -> Bool {
        jumpToVerifiedDelegationParent(for: expected.actionFingerprint)
    }

    private func hasInteractiveTarget(for sessionKey: SessionKey) -> Bool {
        guard let target = liveSnapshot.targetsByKey[sessionKey] else { return false }
        return SessionLogic.devTTY(target.tty) != nil || target.appPid != nil || target.terminal != .unknown
    }

    /// True iff a live delegated child (or orphan) has a verified interactive terminal TTY or GUI app target.
    func canFocusInteractiveChild(for item: DelegationItem) -> Bool {
        guard item.kind == .matchedLive,
              enabledSources.contains(item.childSource),
              let ck = item.childSessionKey else { return false }
        return hasInteractiveTarget(for: ck)
    }

    /// True iff a top-level root session (including lockless `proc-` roots and authorized interactive orphans)
    /// can be focused in an OS window or terminal (R2 P1-1).
    func canFocusInteractiveSession(_ sessionKey: SessionKey) -> Bool {
        guard let session = liveSnapshot.sessions.first(where: { $0.sessionKey == sessionKey }) else { return false }
        return SessionLogic.canFocusInteractiveSession(
            session: session,
            resolution: liveSnapshot.resolution,
            hasInteractiveTarget: hasInteractiveTarget(for: sessionKey),
            enabledSources: enabledSources
        )
    }

    /// Secondary-focuses an interactive delegated child only after full fingerprint re-verification (P0-04/P0-05).
    @discardableResult
    func focusInteractiveChild(for fingerprint: DelegationActionFingerprint) -> Bool {
        switch SessionLogic.verifyDelegationFocusChild(
            fingerprint: fingerprint,
            currentResolution: liveSnapshot.resolution,
            enabledSources: enabledSources
        ) {
        case .verifiedFocusChild(let ck):
            guard hasInteractiveTarget(for: ck) else {
                setJumpHint("taskUpdated")
                return false
            }
            return focusSession(sessionKey: ck, intent: .secondaryFocus)
        case .stale(let reason):
            setJumpHint(reason)
            return false
        case .verifiedCopy, .verifiedJumpParent, .verifiedOpenReplay:
            return false
        }
    }

    @discardableResult
    func focusInteractiveChild(for expected: DelegationItem) -> Bool {
        focusInteractiveChild(for: expected.actionFingerprint)
    }

    /// True iff `sessionKey` is on a known interactive surface that supports `/compact` command paste.
    func canCopyCompactHint(for sessionKey: SessionKey) -> Bool {
        guard liveSnapshot.contextSnapshotsByKey[sessionKey]?.needsCompactHint == true,
              let session = liveSnapshot.sessions.first(where: { $0.sessionKey == sessionKey }),
              session.kind != "delegated",
              !SessionLogic.isSyntheticDelegationSessionId(session.sessionId) else { return false }
        let surface = (session.surface ?? session.entrypoint ?? "").lowercased()
        switch session.source {
        case .antigravity:
            return surface == "cli" || surface == "agy" || surface == "antigravity-cli"
                || surface == "antigravity" || surface == "desktop"
                || surface == "antigravity-ide" || surface == "ide"
        case .codex:
            return surface == "codex" || surface == "codex-app" || surface == "cli"
        case .claudeCode:
            return surface == "claude" || surface == "cli"
        }
    }

    func jump(sessionKey: SessionKey) {
        _ = focusSession(sessionKey: sessionKey, intent: .primaryRootJump)
    }

    /// Transition-period legacy raw-ID jump: refuses to jump if multiple sources share `sessionId`!
    func jump(legacySessionId sessionId: String) {
        let matches = liveSnapshot.sessions.filter { $0.sessionId == sessionId }
        guard matches.count == 1, let only = matches.first else { return }
        _ = focusSession(only, intent: .primaryRootJump)
    }

    func jump(_ session: SessionInfo) {
        _ = focusSession(session, intent: .primaryRootJump)
    }

    @discardableResult
    func focusSession(sessionKey: SessionKey, intent: SessionFocusIntent) -> Bool {
        guard let match = liveSnapshot.sessions.first(where: { $0.sessionKey == sessionKey })
            ?? sessions.first(where: { $0.sessionKey == sessionKey }) else { return false }
        return focusSession(match, intent: intent)
    }

    @discardableResult
    private func focusSession(_ session: SessionInfo, intent: SessionFocusIntent) -> Bool {
        // R2 P1-1: Never allow an earlier secondary focus exemption to leak across a primary jump.
        if intent == .primaryRootJump {
            cancelInFlightSecondaryFocusIfNeeded()
        }

        let effective: SessionInfo = {
            guard session.isDelegatedChild, let pk = session.parentSessionKey,
                  let parent = liveSnapshot.sessions.first(where: { $0.sessionKey == pk })
                      ?? sessions.first(where: { $0.sessionKey == pk }) else { return session }
            let isHeadless = !hasInteractiveTarget(for: session.sessionKey)
            return isHeadless ? parent : session
        }()

        // R2 P1-1: Judge interactive jumpability by source, object kind, delegation resolution & real target
        // (never rejecting ordinary lockless `proc-`/`codex-proc-`/`cc-proc-` roots merely by prefix).
        guard SessionLogic.canFocusInteractiveSession(
            session: effective,
            resolution: liveSnapshot.resolution,
            hasInteractiveTarget: hasInteractiveTarget(for: effective.sessionKey),
            enabledSources: enabledSources
        ) else {
            if intent == .secondaryFocus {
                cancelInFlightSecondaryFocusIfNeeded()
            }
            setJumpHint("sessionJumpFailed")
            return false
        }

        jumpRequestSeq &+= 1
        let reqSeq = jumpRequestSeq

        // P0-05: Secondary focus actions (Parent ↗ / Focus child) MUST NOT markSeen and suppress transient panel auto-dismiss.
        if intent == .primaryRootJump {
            markSeen(effective.sessionKey)
        } else {
            inFlightSecondaryFocusSeq = reqSeq
            onSecondaryFocusWillActivate?()
        }

        let target = liveSnapshot.targetsByKey[effective.sessionKey] ?? SessionTarget(
            tty: nil, terminal: .unknown, appName: nil, bundleId: nil,
            appPid: nil, multiplexed: false, cwd: effective.cwd, surface: effective.surface ?? effective.entrypoint
        )
        jumper.jump(session: effective, target: target, knownTitle: liveSnapshot.titlesByKey[effective.sessionKey]) { [weak self] outcome in
            guard let self = self else { return }
            let didActivate: Bool
            switch outcome {
            case .focusedPane:
                self.setJumpHint(nil)
                didActivate = true
            case .appOnly(let r):
                self.setJumpHint(r == .permissionDenied ? "sessionJumpNeedsPermission" : "sessionJumpAppOnly")
                didActivate = (r != .permissionDenied)
            case .failed:
                self.setJumpHint("sessionJumpFailed")
                didActivate = false
            }
            if intent == .secondaryFocus && self.inFlightSecondaryFocusSeq == reqSeq {
                self.inFlightSecondaryFocusSeq = nil
                self.onSecondaryFocusDidFinish?(didActivate)
            }
        }
        return true
    }

    /// Discovers a live Antigravity Desktop daemon (`hub_*.json` with live PID) and sends a loopback POST to create a new Desktop session.
    func createNewDesktopSession() {
        let home = NSHomeDirectory()
        DispatchQueue.global(qos: .userInitiated).async {
            let daemonDir = (AGYLocator.surfaceRoot(home: home, surface: .desktop) as NSString).appendingPathComponent("daemon")
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: daemonDir) else { return }
            let hubFiles = entries.filter { $0.hasPrefix("hub_") && $0.hasSuffix(".json") }
                .compactMap { name -> (path: String, mtime: Double)? in
                    let fp = (daemonDir as NSString).appendingPathComponent(name)
                    guard let st = AppFS.stat(fp), !st.isDir else { return nil }
                    return (fp, st.mtime)
                }
                .sorted { $0.mtime > $1.mtime }

            var liveHub: AGYDaemonHubInfo?
            for item in hubFiles {
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: item.path)),
                      let hub = SessionLogic.parseDaemonHubJSON(data) else { continue }
                let rc = kill(pid_t(hub.pid), 0)
                if rc == 0 || (rc == -1 && errno == EPERM) {
                    liveHub = hub
                    break
                }
            }
            guard let hub = liveHub,
                  let url = URL(string: "http://127.0.0.1:\(hub.httpPort)/product.v1.ConversationService/CreateConversation") else { return }

            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 1.5
            cfg.timeoutIntervalForResource = 1.5
            let session = URLSession(configuration: cfg)
            var req = URLRequest(url: url, timeoutInterval: 1.5)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
            req.setValue(hub.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
            req.httpBody = Data("{}".utf8)

            let task = session.dataTask(with: req) { _, _, _ in
                session.finishTasksAndInvalidate()
            }
            task.resume()
        }
    }

    func showTransientHint(_ key: String?) {
        setJumpHint(key)
    }

    private func setJumpHint(_ key: String?) {
        jumpHintClear.cancelAndClear()
        let token = jumpHintBanner.show(key)
        assign(\.jumpHint, jumpHintBanner.messageKey)
        guard let token = token else { return }
        jumpHintClear.schedule(after: 4.5) { [weak self] in
            if let self = self, self.jumpHintBanner.expire(generation: token) { self.jumpHint = self.jumpHintBanner.messageKey }
        }
    }
}

/// One cache per drawer. Only the serial queue accesses cached file metadata and entries.
private final class DelegationTailReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.kuen54.AGYMonitor.delegation-tail", qos: .utility)
    private struct Stamp: Equatable {
        let key: DelegationKey
        let device: dev_t
        let inode: ino_t
        let seconds: time_t
        let nanos: Int
        let size: off_t
    }
    private var cache: (Stamp, [DelegationStreamPreviewEntry])?

    func preview(root: String, key: DelegationKey, authorized: @escaping @Sendable () -> Bool) async -> [DelegationStreamPreviewEntry] {
        await withCheckedContinuation { continuation in
            queue.async {
                let result = authorized() ? self.readTail(root: root, key: key, authorized: authorized) : []
                continuation.resume(returning: result)
            }
        }
    }

    private func readTail(root: String, key: DelegationKey, authorized: () -> Bool) -> [DelegationStreamPreviewEntry] {
        guard SessionLogic.isSafeAgy2CodexJobId(key.jobId) else { return [] }
        // Root comes only from the scanner's AGYLocator. Pin each directory descriptor
        // so replacing a directory with a symlink between checks cannot redirect the read.
        // Darwin rejects O_NOFOLLOW_ANY combined with O_NOFOLLOW (EINVAL).
        let readFlags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
        let flags = readFlags | O_NOFOLLOW
        let base = Darwin.open(root, readFlags | O_DIRECTORY | O_NOFOLLOW_ANY)
        guard base >= 0 else { return [] }
        defer { Darwin.close(base) }
        let jobs = Darwin.openat(base, "jobs", flags | O_DIRECTORY)
        guard jobs >= 0 else { return [] }
        defer { Darwin.close(jobs) }
        let job = Darwin.openat(jobs, key.jobId, flags | O_DIRECTORY)
        guard job >= 0 else { return [] }
        defer { Darwin.close(job) }
        var fd = Darwin.openat(job, "stream.jsonl", flags)
        if fd < 0 && errno == ENOENT { fd = Darwin.openat(job, "events.jsonl", flags) }
        guard fd >= 0 else { return [] }
        defer { Darwin.close(fd) }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, authorized() else { return [] }
        let stamp = Stamp(key: key, device: info.st_dev, inode: info.st_ino, seconds: info.st_mtimespec.tv_sec,
                          nanos: info.st_mtimespec.tv_nsec, size: info.st_size)
        if let cache, cache.0 == stamp { return cache.1 }
        let count = min(Int(info.st_size), 24 * 1024)
        let offset = info.st_size - off_t(count)
        guard Darwin.lseek(fd, offset, SEEK_SET) == offset else { return [] }
        var bytes = Data(count: count)
        let n = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, count) }
        guard n == count, authorized() else { return [] }
        let entries = SessionLogic.parseDelegationStreamTail(data: bytes, maxEntries: 5, round: key.round)
        cache = (stamp, entries)
        return entries
    }
}
