import Foundation

// Telemetry math, quota pace, Notch Live Wing state machine, session nav & tabular currency.
public enum UsagePeriodScope: String, CaseIterable, Codable, Sendable { case today, week, month }

public enum UsageTelemetryLogic {
    public static func cacheHitPercent(input: Int, cacheRead: Int) -> Double? {
        guard input >= 0, cacheRead >= 0 else { return nil }
        let denom = Double(input) + Double(cacheRead)
        return denom > 0 ? (Double(cacheRead) / denom) * 100.0 : nil
    }
    public static func costDeltaPercent(todayCost: Double, daily: [DailyUsage], todayDay: Int) -> Double? {
        let prior = daily.filter { $0.day < todayDay && $0.cost > 0 }.sorted { $0.day < $1.day }.suffix(7)
        guard !prior.isEmpty else { return nil }
        let avg = prior.reduce(0.0) { $0 + $1.cost } / Double(prior.count)
        return avg > 0.01 ? ((todayCost - avg) / avg) * 100.0 : nil
    }
    public static func dailyAverage(daily: [DailyUsage], modeIsCost: Bool) -> Double {
        let vals = daily.map { modeIsCost ? $0.cost : Double($0.totalTokens) }.filter { $0 > 0 }
        return vals.isEmpty ? 0 : vals.reduce(0.0, +) / Double(vals.count)
    }
}

public struct QuotaPaceSnapshot: Equatable, Sendable {
    public let elapsedFraction, expectedRemainingFraction, actualRemainingFraction: Double
    public let paceDeltaPercent: Int
    public let isOverPaceWarning: Bool
    public init(elapsedFraction: Double, expectedRemainingFraction: Double, actualRemainingFraction: Double, paceDeltaPercent: Int, isOverPaceWarning: Bool) {
        (self.elapsedFraction, self.expectedRemainingFraction, self.actualRemainingFraction, self.paceDeltaPercent, self.isOverPaceWarning) =
            (elapsedFraction, expectedRemainingFraction, actualRemainingFraction, paceDeltaPercent, isOverPaceWarning)
    }
}

public enum QuotaPaceLogic {
    public static let fiveHourWindowSeconds: TimeInterval = 5 * 3600
    public static let sevenDayWindowSeconds: TimeInterval = 7 * 86400

    public static func compute(usedPercent: Int, resetAt: Date?, windowDurationSeconds: TimeInterval, now: Date) -> QuotaPaceSnapshot? {
        guard let resetAt, windowDurationSeconds > 0 else { return nil }
        let rem = resetAt.timeIntervalSince(now)
        guard rem > 0 else { return nil }
        let elapsed = CoreKit.clamp01(1.0 - min(max(rem, 0), windowDurationSeconds) / windowDurationSeconds)
        let used = Double(max(0, min(100, usedPercent))) / 100.0
        let actualRem = CoreKit.clamp01(1.0 - used)
        let delta = Int(((used - elapsed) * 100.0).rounded())
        return QuotaPaceSnapshot(elapsedFraction: elapsed, expectedRemainingFraction: CoreKit.clamp01(1.0 - elapsed), actualRemainingFraction: actualRem, paceDeltaPercent: delta, isOverPaceWarning: delta >= 12 && actualRem < 0.70)
    }
}

public enum ActiveTopologyDriver: Equatable, Sendable {
    case swarm(workers: Int)
    case workflow(agents: Int)
    case subagents(count: Int)
    case solo
    case idle

    public var badgeText: String? {
        switch self {
        case .swarm(let workers):   return "SWARM×\(max(1, workers))"
        case .workflow(let agents): return "FLOW×\(max(1, agents))"
        case .subagents(let count): return "SUB×\(max(1, count))"
        case .solo:                 return "SOLO"
        case .idle:                 return nil
        }
    }

    public var isMultiAgent: Bool {
        switch self {
        case .swarm, .workflow, .subagents: return true
        case .solo, .idle: return false
        }
    }

    public static func derive(
        from sessions: [SessionInfo],
        titles: [String: String] = [:],
        activeSubagentCount: Int = 0,
        liveTopologies: [(topology: SessionTopologyKind, trackCount: Int)] = []
    ) -> ActiveTopologyDriver {
        let clampedActiveSubs = max(0, activeSubagentCount)
        let busy = sessions.filter { $0.status == .busy }

        func normalizedKind(_ s: SessionInfo) -> String { CoreKit.trim(s.kind ?? "").lowercased() }
        func resolvedTitle(_ s: SessionInfo) -> String { (s.title ?? titles[s.sessionId] ?? "").lowercased() }
        func isChild(_ s: SessionInfo) -> Bool { s.isInternal || !(s.parentSessionId ?? "").isEmpty }
        func isSwarmKind(_ s: SessionInfo) -> Bool { normalizedKind(s).contains("swarm") }
        func isWorkflowKind(_ s: SessionInfo) -> Bool {
            let k = normalizedKind(s)
            return k == "flow" || k.contains("workflow")
        }
        func isSubagentKind(_ s: SessionInfo) -> Bool {
            let k = normalizedKind(s)
            return k == "sub" || k.contains("subagent")
        }

        var busyChildrenByParent: [String: Int] = [:]
        for s in busy {
            if let pid = CoreKit.nonEmpty(s.parentSessionId) {
                busyChildrenByParent[pid, default: 0] += 1
            }
        }

        let explicitSwarm = busy.filter { isSwarmKind($0) || $0.swarmWorkerCount > 0 }
        let explicitSwarmRootIds = Set(explicitSwarm.filter { ($0.parentSessionId ?? "").isEmpty }.map(\.sessionId))
        let explicitSwarmChildren = busy.filter { s in
            if let pid = CoreKit.nonEmpty(s.parentSessionId), explicitSwarmRootIds.contains(pid) { return true }
            return isSwarmKind(s) && isChild(s)
        }
        let memberSwarmWorkers = busy.map(\.swarmWorkerCount).max() ?? 0
        let titleBackedSwarmRoots = busy.filter { s in
            resolvedTitle(s).contains("swarm") && (clampedActiveSubs > 0 || (busyChildrenByParent[s.sessionId] ?? 0) > 0)
        }
        let liveSwarmTracks = liveTopologies.filter { $0.topology == .swarm }.map { max(1, $0.trackCount - 1) }.max()

        if !explicitSwarm.isEmpty {
            let workerCount = max(
                explicitSwarmChildren.isEmpty ? explicitSwarm.count : explicitSwarmChildren.count,
                memberSwarmWorkers,
                clampedActiveSubs,
                liveSwarmTracks ?? 0
            )
            return .swarm(workers: max(1, workerCount))
        }
        if !titleBackedSwarmRoots.isEmpty || (liveSwarmTracks != nil && (!busy.isEmpty || clampedActiveSubs > 0)) {
            let childCount = titleBackedSwarmRoots.reduce(0) { $0 + (busyChildrenByParent[$1.sessionId] ?? 0) }
            let workerCount = max(childCount, clampedActiveSubs, liveSwarmTracks ?? 0)
            return .swarm(workers: max(1, workerCount))
        }

        let explicitWorkflow = busy.filter(isWorkflowKind)
        let explicitWorkflowRootIds = Set(explicitWorkflow.filter { ($0.parentSessionId ?? "").isEmpty }.map(\.sessionId))
        let explicitWorkflowChildren = busy.filter { s in
            if let pid = CoreKit.nonEmpty(s.parentSessionId), explicitWorkflowRootIds.contains(pid) { return true }
            return isWorkflowKind(s) && isChild(s)
        }
        let titleBackedWorkflowRoots = busy.filter { s in
            resolvedTitle(s).contains("workflow") && (clampedActiveSubs > 0 || (busyChildrenByParent[s.sessionId] ?? 0) > 0)
        }
        let liveWorkflowTracks = liveTopologies.filter { $0.topology == .dynamicWorkflow }.map { max(1, $0.trackCount - 1) }.max()

        if !explicitWorkflow.isEmpty {
            let agentCount = max(
                explicitWorkflowChildren.isEmpty ? explicitWorkflow.count : explicitWorkflowChildren.count,
                clampedActiveSubs,
                liveWorkflowTracks ?? 0
            )
            return .workflow(agents: max(1, agentCount))
        }
        if !titleBackedWorkflowRoots.isEmpty || (liveWorkflowTracks != nil && (!busy.isEmpty || clampedActiveSubs > 0)) {
            let childCount = titleBackedWorkflowRoots.reduce(0) { $0 + (busyChildrenByParent[$1.sessionId] ?? 0) }
            let agentCount = max(childCount, clampedActiveSubs, liveWorkflowTracks ?? 0)
            return .workflow(agents: max(1, agentCount))
        }

        let explicitSubagents = busy.filter { isSubagentKind($0) || isChild($0) }
        let liveSubagentTracks = liveTopologies.filter { $0.topology == .subagentTree }.map { max(1, $0.trackCount - 1) }.max()
        let subCount = max(explicitSubagents.count, clampedActiveSubs, !busy.isEmpty ? (liveSubagentTracks ?? 0) : 0)
        if subCount > 0 {
            return .subagents(count: subCount)
        }

        return busy.isEmpty ? .idle : .solo
    }
}

/// Bounded 120-second per-`jobId:round` retention window so transient scan dropouts or
/// parent re-attachments never double-chime or re-pop an already-acknowledged Notch alert,
/// while a new round (`job1:2`) or second job (`job2:1`) on the same parent still triggers.
public struct BoundedDelegationRequestWindow: Equatable, Sendable {
    public static let defaultRetentionSeconds: TimeInterval = 120.0
    public static let maxEntries: Int = 256

    public private(set) var seenAtByRequestKey: [String: Double] = [:]

    public init() {}

    public func contains(_ key: String, now: Double, retentionSeconds: TimeInterval = defaultRetentionSeconds) -> Bool {
        guard now.isFinite, let ts = seenAtByRequestKey[key], ts.isFinite else { return false }
        let age = now - ts
        return age >= -5.0 && age <= max(0, retentionSeconds)
    }

    public mutating func prune(now: Double, retentionSeconds: TimeInterval = defaultRetentionSeconds) {
        guard now.isFinite else { return }
        let maxAge = max(0, retentionSeconds)
        for (k, ts) in seenAtByRequestKey {
            let age = now - ts
            if !ts.isFinite || age > maxAge || age < -5.0 {
                seenAtByRequestKey.removeValue(forKey: k)
            }
        }
    }

    public mutating func record(_ keys: Set<String>, now: Double, retentionSeconds: TimeInterval = defaultRetentionSeconds) {
        guard now.isFinite else { return }
        prune(now: now, retentionSeconds: retentionSeconds)
        for k in keys where seenAtByRequestKey[k] == nil {
            seenAtByRequestKey[k] = now
        }
        enforceCap(protecting: keys)
    }

    @discardableResult
    public mutating func reconcile(
        activeRequestKeys: Set<String>,
        now: Double,
        retentionSeconds: TimeInterval = defaultRetentionSeconds
    ) -> (retainedKeys: Set<String>, newlyObservedKeys: Set<String>) {
        guard now.isFinite else {
            return (activeRequestKeys, [])
        }
        prune(now: now, retentionSeconds: retentionSeconds)
        var newlyObserved = Set<String>()
        for k in activeRequestKeys {
            if seenAtByRequestKey[k] == nil {
                newlyObserved.insert(k)
                seenAtByRequestKey[k] = now
            }
        }
        enforceCap(protecting: activeRequestKeys)
        return (Set(seenAtByRequestKey.keys), newlyObserved)
    }

    public mutating func reset() {
        seenAtByRequestKey.removeAll()
    }

    private mutating func enforceCap(protecting activeKeys: Set<String>) {
        guard seenAtByRequestKey.count > Self.maxEntries else { return }
        let overflow = seenAtByRequestKey.count - Self.maxEntries
        let removable = seenAtByRequestKey
            .filter { !activeKeys.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
        for (k, _) in removable.prefix(overflow) {
            seenAtByRequestKey.removeValue(forKey: k)
        }
        if seenAtByRequestKey.count > Self.maxEntries {
            let stillOver = seenAtByRequestKey.count - Self.maxEntries
            let oldest = seenAtByRequestKey.sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
            for (k, _) in oldest.prefix(stillOver) {
                seenAtByRequestKey.removeValue(forKey: k)
            }
        }
    }
}

/// Stateful acoustic waiting-ID stabilizer keeping direct top-level waiting strictly separated
/// from bounded 120s source-qualified `(childSource, jobId, round, urgency)` delegation dedup.
/// - Reparenting the same `(childSource, jobId, round)` from Parent A to Parent B NEVER double-chimes.
/// - A parent's own direct confirmation within 120s after a child finishes ALWAYS chimes (zero parent poisoning).
/// - Transient single-scan dropouts of an active delegation alert stay deduplicated for 120s.
public struct BoundedAcousticDelegationFilter: Equatable, Sendable {
    public static let retentionSeconds: TimeInterval = BoundedDelegationRequestWindow.defaultRetentionSeconds

    public private(set) var requestWindow = BoundedDelegationRequestWindow()

    public init() {}

    /// Stage 2 canonical entry point reading `DelegationResolution` directly so direct parent waiting
    /// and source-qualified delegation attention stay completely orthogonal.
    public mutating func stabilizeWaitingIds(
        resolution: DelegationResolution,
        now: Double
    ) -> Set<String> {
        var directWaitingIds = Set<String>()
        var activeDelegKeys = Set<String>()

        let topLevel = SessionLogic.topLevelSessions(resolution.sessions)
        for s in topLevel {
            let sk = s.sessionKey
            if let orphan = resolution.orphanBySessionKey[sk] {
                if orphan.urgency != .none {
                    activeDelegKeys.insert(Self.delegationAcousticKey(for: orphan.key))
                }
                continue
            }
            let orig = resolution.originalParentStates[sk] ?? OriginalParentState(from: s)
            // R2 P1-2: Unify top-level eligibility with SessionInfo.needsAttention (plain idle + hasError does NOT chime).
            if orig.status == .waiting || orig.isStalled {
                directWaitingIds.insert("direct\u{001F}\(sk.source.rawValue)\u{001F}\(sk.rawId)")
            }
            for item in resolution.delegationsByParent[sk] ?? [] where item.urgency != .none {
                activeDelegKeys.insert(Self.delegationAcousticKey(for: item.key))
            }
        }

        let (retainedDelegKeys, _) = requestWindow.reconcile(
            activeRequestKeys: activeDelegKeys,
            now: now,
            retentionSeconds: Self.retentionSeconds
        )
        return directWaitingIds.union(retainedDelegKeys)
    }

    /// Backwards-compatible fallback when only `[SessionInfo]` is provided without `DelegationResolution`.
    public mutating func stabilizeWaitingIds(
        topLevelSessions: [SessionInfo],
        now: Double
    ) -> Set<String> {
        var directIds = Set<String>()
        var activeRequests = Set<String>()

        for s in topLevelSessions where s.needsAttention {
            let sk = s.sessionKey
            let hasDirectAttention = s.status == .waiting || s.isStalled || s.isFaultedDelegationRoot
            if hasDirectAttention {
                directIds.insert("direct\u{001F}\(sk.source.rawValue)\u{001F}\(sk.rawId)")
            }
            if let summary = s.delegatedChildSummary {
                if let pending = summary.pendingInputIds, !pending.isEmpty {
                    for req in pending {
                        activeRequests.insert("deleg\u{001F}\(summary.primarySource.rawValue)\u{001F}\(req)")
                    }
                } else if summary.bubbledUrgency != .none {
                    activeRequests.insert("deleg\u{001F}\(summary.primarySource.rawValue)\u{001F}\(summary.primaryJobId)\u{001F}\(summary.primaryRound)")
                }
            }
        }

        let (retainedRequests, _) = requestWindow.reconcile(
            activeRequestKeys: activeRequests,
            now: now,
            retentionSeconds: Self.retentionSeconds
        )
        return directIds.union(retainedRequests)
    }

    /// Deduplicates delegation chimes strictly by `(childSource, jobId, round)` so urgency transitions
    /// (`waiting -> stalled -> error`) within the same round do not double-chime (R2 P1-2).
    private static func delegationAcousticKey(for key: DelegationKey) -> String {
        "deleg\u{001F}\(key.childSource.rawValue)\u{001F}\(key.jobId)\u{001F}\(key.round)"
    }

    public mutating func reset() {
        requestWindow.reset()
    }
}

public enum NotchWingAlertReason: String, Codable, Equatable, Hashable, Sendable {
    case parentConfirm
    case childError
    case parentError
    case childStalled
    case parentStalled
    case parentInput
    case childInput
    case done

    /// Priority ordering per §3.5:
    /// parentConfirm (5) > childError/parentError (4) > childStalled/parentStalled (3) > parentInput (2) > childInput (1) > done (0).
    public var priorityRank: Int {
        switch self {
        case .parentConfirm: return 5
        case .childError:    return 4
        case .parentError:   return 4
        case .childStalled:  return 3
        case .parentStalled: return 3
        case .parentInput:   return 2
        case .childInput:    return 1
        case .done:          return 0
        }
    }

    public var isError: Bool { self == .childError || self == .parentError }
    public var isDelegated: Bool {
        self == .childError || self == .childStalled || self == .childInput
    }
}

public struct NotchWingAlertCandidate: Equatable, Hashable, Sendable {
    public let ownerSessionKey: SessionKey
    public let triggerSource: AgentSource
    public let delegationKey: DelegationKey?
    public let reason: NotchWingAlertReason
    public let needsConfirm: Bool
    public let toolTag: String?

    public init(
        ownerSessionKey: SessionKey,
        triggerSource: AgentSource,
        delegationKey: DelegationKey? = nil,
        reason: NotchWingAlertReason,
        needsConfirm: Bool,
        toolTag: String? = nil
    ) {
        self.ownerSessionKey = ownerSessionKey
        self.triggerSource = triggerSource
        self.delegationKey = delegationKey
        self.reason = reason
        self.needsConfirm = needsConfirm
        self.toolTag = toolTag.flatMap(CoreKit.nonEmpty)
    }

    public var alertKey: NotchDismissedAlertKey {
        NotchDismissedAlertKey(ownerSessionKey: ownerSessionKey, reason: reason, delegationKey: delegationKey)
    }
}

public struct NotchDismissedAlertKey: Equatable, Hashable, Sendable {
    public let ownerSessionKey: SessionKey
    public let reason: NotchWingAlertReason
    public let delegationKey: DelegationKey?

    public init(ownerSessionKey: SessionKey, reason: NotchWingAlertReason, delegationKey: DelegationKey? = nil) {
        self.ownerSessionKey = ownerSessionKey
        self.reason = reason
        self.delegationKey = delegationKey
    }
}

public struct NotchWingPresentation: Equatable, Hashable, Sendable {
    public let ownerSessionKey: SessionKey
    public let triggerSource: AgentSource
    public let delegationKey: DelegationKey?
    public let workspace: String
    public let surface: String?
    public let reason: NotchWingAlertReason
    public let needsConfirm: Bool
    public let toolTag: String?
    public let isDone: Bool

    public var isDelegatedReveal: Bool { !isDone && delegationKey != nil }

    public init(
        ownerSessionKey: SessionKey,
        triggerSource: AgentSource,
        delegationKey: DelegationKey? = nil,
        workspace: String,
        surface: String? = nil,
        reason: NotchWingAlertReason,
        needsConfirm: Bool,
        toolTag: String? = nil,
        isDone: Bool = false
    ) {
        self.ownerSessionKey = ownerSessionKey
        self.triggerSource = triggerSource
        self.delegationKey = delegationKey
        self.workspace = workspace
        self.surface = surface
        self.reason = reason
        self.needsConfirm = needsConfirm
        self.toolTag = toolTag.flatMap(CoreKit.nonEmpty)
        self.isDone = isDone
    }
}

public enum NotchWingTapRoute: Equatable, Sendable {
    case jumpOwner(SessionKey)
    case revealDelegation(ownerSessionKey: SessionKey, delegationKey: DelegationKey)
}

public struct NotchWingSessionSnapshot: Equatable, Sendable {
    public let sessionId, workspace: String
    public let surface: String?
    public let isWaiting, needsConfirm, isDoneUnseen: Bool
    public let pendingInputIds: Set<String>
    public let ownerSessionKey: SessionKey
    public let triggerSource: AgentSource
    public let delegationKey: DelegationKey?
    public let reason: NotchWingAlertReason
    public let toolTag: String?
    /// Complete ordered list of all active alert candidates for this top-level session (P0-08:
    /// filtered against dismissed alerts BEFORE selecting winner so dismissing Child A reveals Child B).
    public let alertCandidates: [NotchWingAlertCandidate]

    public init(
        sessionId: String,
        workspace: String,
        surface: String?,
        isWaiting: Bool,
        needsConfirm: Bool,
        isDoneUnseen: Bool,
        pendingInputIds: Set<String> = [],
        ownerSessionKey: SessionKey? = nil,
        triggerSource: AgentSource? = nil,
        delegationKey: DelegationKey? = nil,
        reason: NotchWingAlertReason? = nil,
        toolTag: String? = nil,
        alertCandidates: [NotchWingAlertCandidate]? = nil
    ) {
        self.sessionId = sessionId
        self.workspace = workspace
        self.surface = surface
        self.isWaiting = isWaiting
        self.needsConfirm = needsConfirm
        self.isDoneUnseen = isDoneUnseen
        self.pendingInputIds = pendingInputIds
        let resolvedOwner = ownerSessionKey ?? SessionKey(source: .antigravity, rawId: sessionId)
        self.ownerSessionKey = resolvedOwner
        let resolvedTrigger = triggerSource ?? resolvedOwner.source
        self.triggerSource = resolvedTrigger
        self.delegationKey = delegationKey
        let resolvedReason = reason ?? (isWaiting ? (needsConfirm ? .parentConfirm : .parentInput) : .done)
        self.reason = resolvedReason
        let resolvedToolTag = toolTag.flatMap(CoreKit.nonEmpty)
        self.toolTag = resolvedToolTag
        if let explicit = alertCandidates {
            self.alertCandidates = explicit
        } else if isWaiting {
            if delegationKey == nil && !pendingInputIds.isEmpty {
                self.alertCandidates = pendingInputIds.sorted().map { req in
                    NotchWingAlertCandidate(
                        ownerSessionKey: resolvedOwner,
                        triggerSource: resolvedTrigger,
                        delegationKey: DelegationKey(childSource: resolvedTrigger, jobId: req, round: 1),
                        reason: resolvedReason,
                        needsConfirm: needsConfirm,
                        toolTag: resolvedToolTag
                    )
                }
            } else {
                self.alertCandidates = [NotchWingAlertCandidate(
                    ownerSessionKey: resolvedOwner,
                    triggerSource: resolvedTrigger,
                    delegationKey: delegationKey,
                    reason: resolvedReason,
                    needsConfirm: needsConfirm,
                    toolTag: resolvedToolTag
                )]
            }
        } else {
            self.alertCandidates = []
        }
    }

    /// Pure Stage 2 builder collecting EVERY active alert candidate for a top-level session
    /// (separating `ownerSessionKey` from `triggerSource` and `delegationKey`, using reconciled
    /// fault/stall state for orphan roots, and ordering by
    /// `parentConfirm > childError/parentError > childStalled/parentStalled > parentInput > childInput`).
    public static func make(
        session: SessionInfo,
        originalParent: OriginalParentState? = nil,
        delegations: [DelegationItem] = [],
        orphanDelegation: DelegationItem? = nil,
        workspace: String,
        isDoneUnseen: Bool
    ) -> NotchWingSessionSnapshot {
        let orig = originalParent ?? OriginalParentState(from: session)
        let ownerKey = session.sessionKey
        let ws = workspace.isEmpty ? "session" : workspace
        let surf = SessionSurfaceBadge.from(entrypoint: session.entrypoint, surface: session.surface)?.rawValue
        let pendingIds = Set(
            delegations.filter { $0.state.needsParentInput }.map { "\($0.key.childSource.rawValue)\u{001F}\($0.key.jobId)\u{001F}\($0.key.round)" }
        )

        var candidates: [NotchWingAlertCandidate] = []
        let isOrphanRoot = orphanDelegation != nil || (delegations.isEmpty && session.isDelegatedChild && session.parentSessionKey == nil)

        // 1. parentConfirm (ONLY real parent confirmation sets needsConfirm = true!)
        if !isOrphanRoot && orig.status == .waiting && orig.waitReason == .needsConfirmation {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: session.source,
                delegationKey: nil,
                reason: .parentConfirm,
                needsConfirm: true,
                toolTag: orig.waitingToolName
            ))
        }
        // 2a. ALL childError candidates (preserving stable delegation order)
        for errChild in delegations where errChild.urgency == .error {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: errChild.childSource,
                delegationKey: errChild.key,
                reason: .childError,
                needsConfirm: false,
                toolTag: nil
            ))
        }
        // 2b. Faulted orphan delegation root (R2 P1-2: unified with SessionInfo.needsAttention;
        // plain idle + hasError non-delegated roots do NOT alert in Notch/Waiting/acoustics).
        if isOrphanRoot && (session.hasError || orphanDelegation?.urgency == .error) {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: session.source,
                delegationKey: nil,
                reason: .parentError,
                needsConfirm: false,
                toolTag: nil
            ))
        }
        // 3a. ALL childStalled candidates
        for stallChild in delegations where stallChild.urgency == .stalled {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: stallChild.childSource,
                delegationKey: stallChild.key,
                reason: .childStalled,
                needsConfirm: false,
                toolTag: nil
            ))
        }
        // 3b. parentStalled / reconciled orphan stalled
        if orig.isStalled || (isOrphanRoot && (session.isStalled || orphanDelegation?.urgency == .stalled)) {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: session.source,
                delegationKey: nil,
                reason: .parentStalled,
                needsConfirm: false,
                toolTag: "stalled"
            ))
        }
        // 4. parentInput (or orphan waiting)
        if !isOrphanRoot && orig.status == .waiting && orig.waitReason != .needsConfirmation {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: session.source,
                delegationKey: nil,
                reason: .parentInput,
                needsConfirm: false,
                toolTag: orig.waitingToolName
            ))
        } else if isOrphanRoot && (session.status == .waiting || orphanDelegation?.urgency == .waiting) {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: session.source,
                delegationKey: nil,
                reason: .parentInput,
                needsConfirm: false,
                toolTag: session.waitingToolName
            ))
        }
        // 5. ALL childInput candidates (need_parent_input or live child waiting)
        for waitChild in delegations where waitChild.urgency == .waiting {
            candidates.append(NotchWingAlertCandidate(
                ownerSessionKey: ownerKey,
                triggerSource: waitChild.childSource,
                delegationKey: waitChild.key,
                reason: .childInput,
                needsConfirm: false,
                toolTag: waitChild.waitingToolName
            ))
        }

        if let primary = candidates.first {
            return NotchWingSessionSnapshot(
                sessionId: session.sessionId,
                workspace: ws,
                surface: surf,
                isWaiting: true,
                needsConfirm: primary.needsConfirm,
                isDoneUnseen: isDoneUnseen,
                pendingInputIds: pendingIds,
                ownerSessionKey: ownerKey,
                triggerSource: primary.triggerSource,
                delegationKey: primary.delegationKey,
                reason: primary.reason,
                toolTag: primary.toolTag,
                alertCandidates: candidates
            )
        }
        return NotchWingSessionSnapshot(
            sessionId: session.sessionId,
            workspace: ws,
            surface: surf,
            isWaiting: false,
            needsConfirm: false,
            isDoneUnseen: isDoneUnseen,
            pendingInputIds: pendingIds,
            ownerSessionKey: ownerKey,
            triggerSource: session.source,
            delegationKey: nil,
            reason: .done,
            toolTag: nil,
            alertCandidates: []
        )
    }
}

public enum NotchWingKind: Equatable, Sendable {
    case waiting(sessionId: String, workspace: String, surface: String?, needsConfirm: Bool)
    case done(sessionId: String, workspace: String, surface: String?)
    public var sessionId: String { switch self { case .waiting(let id, _, _, _), .done(let id, _, _): id } }
    public var workspace: String { switch self { case .waiting(_, let ws, _, _), .done(_, let ws, _): ws } }
    public var surface: String? { switch self { case .waiting(_, _, let s, _), .done(_, _, let s): s } }
    public var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}

public struct NotchLiveWingState: Equatable, Sendable {
    public var activeWing: NotchWingKind?
    public var activePresentation: NotchWingPresentation?
    public var doneBannerExpiresAt: Date?
    /// Synchronized read-only projection mirrors for legacy observers/tests; NEVER used for cross-source gating!
    public var announcedDoneIds, dismissedWaitingIds: Set<String>
    public var announcedDoneKeys, dismissedWaitingKeys: Set<SessionKey>
    public var dismissedAlertKeys: Set<NotchDismissedAlertKey>
    fileprivate var dismissedDelegationWindow = BoundedDelegationRequestWindow()
    fileprivate var lastObservedNow: Double = 0
    /// Retained latest snapshot list so dismissing candidate A immediately re-ranks & surfaces
    /// any remaining eligible waiting candidate B without waiting for a new scan (R2 P0-2).
    fileprivate var retainedSnapshots: [NotchWingSessionSnapshot] = []

    /// Active keys currently inside the 120s delegation dismissal suppression window (for formal verification).
    public func suppressedDelegationWindowKeys(at now: Date) -> Set<String> {
        let nowSec = now.timeIntervalSince1970
        let cutoff = nowSec - BoundedDelegationRequestWindow.defaultRetentionSeconds
        return Set(dismissedDelegationWindow.seenAtByRequestKey.compactMap { (k, ts) in
            (ts.isFinite && ts >= cutoff && ts <= nowSec + 5.0) ? k : nil
        })
    }

    public var suppressedDelegationWindowKeySet: Set<String> {
        Set(dismissedDelegationWindow.seenAtByRequestKey.keys)
    }

    public var retainedAlertKeySet: Set<NotchDismissedAlertKey> {
        Set(retainedSnapshots.flatMap { $0.alertCandidates.map(\.alertKey) })
    }

    public init(
        activeWing: NotchWingKind? = nil,
        doneBannerExpiresAt: Date? = nil,
        announcedDoneIds: Set<String> = [],
        dismissedWaitingIds: Set<String> = [],
        activePresentation: NotchWingPresentation? = nil,
        announcedDoneKeys: Set<SessionKey> = [],
        dismissedWaitingKeys: Set<SessionKey> = [],
        dismissedAlertKeys: Set<NotchDismissedAlertKey> = []
    ) {
        self.activeWing = activeWing
        self.activePresentation = activePresentation
        self.doneBannerExpiresAt = doneBannerExpiresAt
        let seededDoneKeys = announcedDoneKeys.union(announcedDoneIds.map { SessionKey(source: .antigravity, rawId: $0) })
        let seededDismissKeys = dismissedWaitingKeys.union(dismissedWaitingIds.map { SessionKey(source: .antigravity, rawId: $0) })
        self.announcedDoneKeys = seededDoneKeys
        self.dismissedWaitingKeys = seededDismissKeys
        var seededAlerts = dismissedAlertKeys
        for dk in seededDismissKeys {
            seededAlerts.insert(NotchDismissedAlertKey(ownerSessionKey: dk, reason: .parentInput, delegationKey: nil))
            seededAlerts.insert(NotchDismissedAlertKey(ownerSessionKey: dk, reason: .parentConfirm, delegationKey: nil))
        }
        self.dismissedAlertKeys = seededAlerts
        self.announcedDoneIds = Set(seededDoneKeys.map(\.rawId))
        self.dismissedWaitingIds = Set(seededAlerts.map(\.ownerSessionKey.rawId))
    }
}

public enum NotchLiveWingEvent: Equatable, Sendable {
    case sessionsUpdated([NotchWingSessionSnapshot], now: Date)
    case doneTimerFired(now: Date)
    case dismissed(sessionId: String)
    case dismissedPresentation(ownerSessionKey: SessionKey)
    /// Stage 2 exact-identity dismiss (P0-08): only dismisses when `activePresentation == presentation`
    /// so a delayed R1 tap arriving after R2 replaced the wing NEVER dismisses R2.
    case dismissedExactPresentation(NotchWingPresentation)
}
public enum NotchLiveWingEffect: Equatable, Sendable { case scheduleDoneRetract(after: TimeInterval), cancelDoneRetract }

public enum NotchLiveWingMachine {
    public static let doneHoldDuration: TimeInterval = 5.0

    public static func tapRoute(for presentation: NotchWingPresentation) -> NotchWingTapRoute {
        if !presentation.isDone, let dk = presentation.delegationKey {
            return .revealDelegation(ownerSessionKey: presentation.ownerSessionKey, delegationKey: dk)
        }
        return .jumpOwner(presentation.ownerSessionKey)
    }

    private static func delegationWindowKey(delegationKey: DelegationKey, reason: NotchWingAlertReason) -> String {
        "\(delegationKey.childSource.rawValue)\u{001F}\(delegationKey.jobId)\u{001F}\(delegationKey.round)\u{001F}\(reason.rawValue)"
    }

    private static func syncLegacyMirrors(_ state: inout NotchLiveWingState) {
        state.announcedDoneIds = Set(state.announcedDoneKeys.map(\.rawId))
        state.dismissedWaitingKeys = Set(state.dismissedAlertKeys.map(\.ownerSessionKey))
        state.dismissedWaitingIds = Set(state.dismissedAlertKeys.map(\.ownerSessionKey.rawId))
    }

    private static func recordDismissal(_ state: inout NotchLiveWingState, presentation: NotchWingPresentation) {
        let alertKey = NotchDismissedAlertKey(
            ownerSessionKey: presentation.ownerSessionKey,
            reason: presentation.reason,
            delegationKey: presentation.delegationKey
        )
        state.dismissedAlertKeys.insert(alertKey)
        if let dk = presentation.delegationKey {
            state.dismissedDelegationWindow.record(
                [delegationWindowKey(delegationKey: dk, reason: presentation.reason)],
                now: state.lastObservedNow
            )
        }
        syncLegacyMirrors(&state)
    }

    @discardableResult
    public static func reduce(_ state: inout NotchLiveWingState, event: NotchLiveWingEvent) -> [NotchLiveWingEffect] {
        switch event {
        case .sessionsUpdated(let snaps, let now):
            let nowSec = now.timeIntervalSince1970
            state.lastObservedNow = nowSec
            state.retainedSnapshots = snaps
            state.dismissedDelegationWindow.prune(now: nowSec)

            // Flatten ALL active alert candidates across all snaps BEFORE filtering dismissals (P0-08).
            var activeAlertKeys = Set<NotchDismissedAlertKey>()
            for snap in snaps {
                for cand in snap.alertCandidates {
                    activeAlertKeys.insert(cand.alertKey)
                }
            }
            // Also keep compatibility if a caller initialized legacy dismissedWaitingKeys for a single-candidate snap
            state.dismissedAlertKeys.formIntersection(activeAlertKeys)

            let doneKeys = Set(snaps.lazy.filter(\.isDoneUnseen).map(\.ownerSessionKey))
            state.announcedDoneKeys.formIntersection(doneKeys)
            syncLegacyMirrors(&state)

            if applyBestWaitingCandidate(&state, nowSec: nowSec) {
                let hadTimer = state.doneBannerExpiresAt != nil
                state.doneBannerExpiresAt = nil
                return hadTimer ? [.cancelDoneRetract] : []
            }
            if case .waiting = state.activeWing {
                state.activeWing = nil
                state.activePresentation = nil
            }
            var clearedDone = false
            if case .done(let activeId, _, _) = state.activeWing {
                let expired = state.doneBannerExpiresAt.map { now >= $0 } ?? true
                let activeKey = state.activePresentation?.ownerSessionKey
                if !expired, let u = snaps.first(where: { snap in
                    snap.isDoneUnseen && (activeKey.map { $0 == snap.ownerSessionKey } ?? (snap.sessionId == activeId))
                }) {
                    state.activeWing = .done(sessionId: u.sessionId, workspace: u.workspace, surface: u.surface)
                    state.activePresentation = NotchWingPresentation(
                        ownerSessionKey: u.ownerSessionKey,
                        triggerSource: u.triggerSource,
                        delegationKey: nil,
                        workspace: u.workspace,
                        surface: u.surface,
                        reason: .done,
                        needsConfirm: false,
                        toolTag: nil,
                        isDone: true
                    )
                    return []
                }
                (state.activeWing, state.activePresentation, state.doneBannerExpiresAt, clearedDone) = (nil, nil, nil, true)
            }
            // Done gating uses ONLY source-qualified ownerSessionKey (P0-02: AGY x never blocks Codex x).
            if let fresh = snaps.first(where: { $0.isDoneUnseen && !state.announcedDoneKeys.contains($0.ownerSessionKey) }) {
                state.announcedDoneKeys.insert(fresh.ownerSessionKey)
                syncLegacyMirrors(&state)
                state.activeWing = .done(sessionId: fresh.sessionId, workspace: fresh.workspace, surface: fresh.surface)
                state.activePresentation = NotchWingPresentation(
                    ownerSessionKey: fresh.ownerSessionKey,
                    triggerSource: fresh.triggerSource,
                    delegationKey: nil,
                    workspace: fresh.workspace,
                    surface: fresh.surface,
                    reason: .done,
                    needsConfirm: false,
                    toolTag: nil,
                    isDone: true
                )
                state.doneBannerExpiresAt = now.addingTimeInterval(doneHoldDuration)
                return [.scheduleDoneRetract(after: doneHoldDuration)]
            }
            return clearedDone ? [.cancelDoneRetract] : []

        case .doneTimerFired(let now):
            guard case .done = state.activeWing else {
                state.doneBannerExpiresAt = nil
                return []
            }
            if let exp = state.doneBannerExpiresAt, now < exp { return [] }
            (state.activeWing, state.activePresentation, state.doneBannerExpiresAt) = (nil, nil, nil)
            return [.cancelDoneRetract]

        case .dismissed(let sid):
            switch state.activeWing {
            case .waiting(let activeId, _, _, _) where activeId == sid:
                if let p = state.activePresentation {
                    recordDismissal(&state, presentation: p)
                } else {
                    let fallback = NotchWingPresentation(
                        ownerSessionKey: SessionKey(source: .antigravity, rawId: sid),
                        triggerSource: .antigravity,
                        delegationKey: nil,
                        workspace: "",
                        surface: nil,
                        reason: .parentInput,
                        needsConfirm: false,
                        isDone: false
                    )
                    recordDismissal(&state, presentation: fallback)
                }
                let hadTimer = state.doneBannerExpiresAt != nil
                (state.activeWing, state.activePresentation, state.doneBannerExpiresAt) = (nil, nil, nil)
                _ = applyBestWaitingCandidate(&state, nowSec: state.lastObservedNow)
                return hadTimer ? [.cancelDoneRetract] : []
            case .done(let activeId, _, _) where activeId == sid:
                (state.activeWing, state.activePresentation, state.doneBannerExpiresAt) = (nil, nil, nil)
                return [.cancelDoneRetract]
            default:
                if state.doneBannerExpiresAt != nil && state.activeWing == nil {
                    state.doneBannerExpiresAt = nil
                    return [.cancelDoneRetract]
                }
                return []
            }

        case .dismissedPresentation(let ownerKey):
            guard let p = state.activePresentation, p.ownerSessionKey == ownerKey else {
                if state.doneBannerExpiresAt != nil && state.activeWing == nil {
                    state.doneBannerExpiresAt = nil
                    return [.cancelDoneRetract]
                }
                return []
            }
            return dismissMatchedPresentation(&state, presentation: p)

        case .dismissedExactPresentation(let expected):
            guard let p = state.activePresentation, p == expected else {
                if state.doneBannerExpiresAt != nil && state.activeWing == nil {
                    state.doneBannerExpiresAt = nil
                    return [.cancelDoneRetract]
                }
                return []
            }
            return dismissMatchedPresentation(&state, presentation: p)
        }
    }

    private static func dismissMatchedPresentation(_ state: inout NotchLiveWingState, presentation p: NotchWingPresentation) -> [NotchLiveWingEffect] {
        if !p.isDone {
            recordDismissal(&state, presentation: p)
            let hadTimer = state.doneBannerExpiresAt != nil
            (state.activeWing, state.activePresentation, state.doneBannerExpiresAt) = (nil, nil, nil)
            // R2 P0-2: Immediately re-rank remaining active waiting candidates (e.g. sibling B) without waiting for next scan.
            _ = applyBestWaitingCandidate(&state, nowSec: state.lastObservedNow)
            return hadTimer ? [.cancelDoneRetract] : []
        } else {
            (state.activeWing, state.activePresentation, state.doneBannerExpiresAt) = (nil, nil, nil)
            return [.cancelDoneRetract]
        }
    }

    @discardableResult
    private static func applyBestWaitingCandidate(_ state: inout NotchLiveWingState, nowSec: Double) -> Bool {
        var eligible: [(snap: NotchWingSessionSnapshot, candidate: NotchWingAlertCandidate)] = []
        for snap in state.retainedSnapshots {
            for cand in snap.alertCandidates {
                if state.dismissedAlertKeys.contains(cand.alertKey) { continue }
                if let dk = cand.delegationKey,
                   state.dismissedDelegationWindow.contains(delegationWindowKey(delegationKey: dk, reason: cand.reason), now: nowSec) {
                    continue
                }
                eligible.append((snap, cand))
            }
        }
        guard let (snap, cand) = bestCandidate(in: eligible) else { return false }
        state.activeWing = .waiting(sessionId: snap.sessionId, workspace: snap.workspace, surface: snap.surface, needsConfirm: cand.needsConfirm)
        state.activePresentation = NotchWingPresentation(
            ownerSessionKey: cand.ownerSessionKey,
            triggerSource: cand.triggerSource,
            delegationKey: cand.delegationKey,
            workspace: snap.workspace,
            surface: snap.surface,
            reason: cand.reason,
            needsConfirm: cand.needsConfirm,
            toolTag: cand.toolTag,
            isDone: false
        )
        return true
    }

    private static func bestCandidate(
        in eligible: [(snap: NotchWingSessionSnapshot, candidate: NotchWingAlertCandidate)]
    ) -> (snap: NotchWingSessionSnapshot, candidate: NotchWingAlertCandidate)? {
        var best: (snap: NotchWingSessionSnapshot, candidate: NotchWingAlertCandidate)?
        for pair in eligible {
            guard let cur = best else {
                best = pair
                continue
            }
            if pair.candidate.reason.priorityRank > cur.candidate.reason.priorityRank {
                best = pair
            }
        }
        return best
    }
}

public enum SessionStatusFilter: String, CaseIterable, Sendable { case all, running, waiting, done }

public enum SessionNavLogic {
    public static func moveSelection(currentId: String?, orderedIds: [String], delta: Int) -> String? {
        guard !orderedIds.isEmpty else { return nil }
        guard let currentId, let idx = orderedIds.firstIndex(of: currentId) else { return delta >= 0 ? orderedIds.first : orderedIds.last }
        let n = orderedIds.count
        return orderedIds[((idx + delta) % n + n) % n]
    }
}

public enum SessionFilterLogic {
    public static func nonWaitingGroups(from groups: [SessionGroup]) -> [SessionGroup] {
        groups.compactMap { g in
            let rem = g.sessions.filter { !$0.needsAttention }
            return rem.isEmpty ? nil : SessionGroup(cwd: g.cwd, label: g.label, sessions: rem)
        }
    }
}

public enum TelemetryThemePreset: String, CaseIterable, Codable, Sendable {
    case monolith, google, blueprint, risograph, amber, racing, volt
    public var next: TelemetryThemePreset {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
    public var usesMonochromeStrata: Bool { self == .monolith }
}

public enum TelemetryVisualMode: String, CaseIterable, Codable, Sendable {
    case instrument, classic
    public var toggled: TelemetryVisualMode { self == .instrument ? .classic : .instrument }
}

public struct CurrencyParts: Equatable, Sendable {
    public let prefix, whole, fraction: String
    public var formatted: String { prefix + whole + fraction }
    public init(prefix: String, whole: String, fraction: String) { (self.prefix, self.whole, self.fraction) = (prefix, whole, fraction) }
}

public enum CurrencyFormatting {
    public static func tabularParts(for value: Double) -> CurrencyParts {
        let v = value.isFinite ? value : 0
        let (neg, mag) = (v < 0, abs(v))
        let scaled = (mag * 100.0).rounded()
        if scaled.isFinite && scaled < 9e15 {
            let cents = Int64(scaled)
            return CurrencyParts(prefix: (neg && cents > 0) ? "-$" : "$", whole: groupDigits(String(cents / 100)), fraction: String(format: ".%02lld", cents % 100))
        }
        let prefix = neg ? "-$" : "$"
        let raw = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), mag)
        if let dot = raw.lastIndex(of: ".") {
            return CurrencyParts(prefix: prefix, whole: groupDigits(String(raw[..<dot])), fraction: String(raw[dot...]))
        }
        return CurrencyParts(prefix: prefix, whole: groupDigits(raw), fraction: ".00")
    }
    public static func formatTabular(_ value: Double) -> String { tabularParts(for: value).formatted }
    private static func groupDigits(_ digits: String) -> String {
        let n = digits.count
        guard n > 3 else { return digits }
        var out = ""
        out.reserveCapacity(n + (n - 1) / 3)
        for (i, ch) in digits.enumerated() {
            if i > 0 && (n - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return out
    }
}
