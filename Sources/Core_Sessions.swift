import Foundation

// Live Antigravity sessions, presence locks, conversation metadata, swarm/subagent records & jump targeting.
public enum SessionStatus: String, Codable, Equatable, Sendable {
    case busy, shell, idle, waiting, unknown
    public init(from decoder: Decoder) throws {
        self = SessionStatus(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
public enum SessionWaitReason: Equatable, Sendable { case needsConfirmation, needsInput }

public enum DelegatedChildUrgency: String, Codable, Equatable, Sendable, Comparable {
    case none
    case waiting
    case stalled
    case error

    private var rank: Int {
        switch self {
        case .none:    return 0
        case .waiting: return 1
        case .stalled: return 2
        case .error:   return 3
        }
    }

    public static func < (lhs: DelegatedChildUrgency, rhs: DelegatedChildUrgency) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct DelegatedChildSummary: Codable, Equatable, Sendable {
    public let childCount: Int
    public let primarySource: AgentSource
    public let primaryRound: Int
    public let primaryLiveActivity: String?
    public let bubbledUrgency: DelegatedChildUrgency
    public let primaryJobId: String
    public let primaryChildSessionId: String?
    public let primaryTakeoverCommand: String?
    public let primaryErrorSummary: String?
    public let activeSince: Double?
    // Optional for backwards-compatible decoding of previously serialized rows.
    public let pendingInputIds: Set<String>?
    public let primaryHarness: String?
    public var primaryNeedsInput: Bool { pendingInputIds?.contains("\(primaryJobId):\(primaryRound)") == true }

    public init(
        childCount: Int,
        primarySource: AgentSource = .codex,
        primaryRound: Int = 1,
        primaryLiveActivity: String? = nil,
        bubbledUrgency: DelegatedChildUrgency = .none,
        primaryJobId: String,
        primaryChildSessionId: String? = nil,
        primaryTakeoverCommand: String? = nil,
        primaryErrorSummary: String? = nil,
        activeSince: Double? = nil,
        pendingInputIds: Set<String> = [],
        primaryHarness: String? = nil
    ) {
        self.childCount = max(1, childCount)
        self.primarySource = primarySource
        self.primaryRound = max(1, primaryRound)
        self.primaryLiveActivity = primaryLiveActivity.flatMap(CoreKit.nonEmpty)
        self.bubbledUrgency = bubbledUrgency
        self.primaryJobId = CoreKit.trim(primaryJobId)
        self.primaryChildSessionId = primaryChildSessionId.flatMap(CoreKit.nonEmpty)
        self.primaryTakeoverCommand = primaryTakeoverCommand.flatMap(CoreKit.nonEmpty)
        self.primaryErrorSummary = primaryErrorSummary.flatMap(CoreKit.nonEmpty)
        self.pendingInputIds = pendingInputIds.isEmpty ? nil : pendingInputIds
        self.primaryHarness = primaryHarness.flatMap(CoreKit.nonEmpty).map { $0.lowercased() }
        self.activeSince = activeSince.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    }

    /// Compact 420pt-safe Line-2 inline child status, e.g. `↳ CDX · R2 · Edit SettingsPanel.swift` or `↳ CDX ×2 · ...`.
    public var inlineSubtitle: String {
        let prefix = childCount > 1
            ? "↳ \(primarySource.badgeCode) ×\(childCount)"
            : "↳ \(primarySource.badgeCode) · R\(primaryRound)"
        switch bubbledUrgency {
        case .error:
            let reason = primaryErrorSummary ?? "ERR"
            return "\(prefix) · ERR · \(reason)"
        case .stalled:
            if let act = primaryLiveActivity { return "\(prefix) · STALLED · \(act)" }
            return "\(prefix) · STALLED"
        case .waiting:
            if primaryNeedsInput { return "\(prefix) · INPUT" }
            if let act = primaryLiveActivity { return "\(prefix) · WAIT · \(act)" }
            return "\(prefix) · WAIT"
        case .none:
            if let act = primaryLiveActivity { return "\(prefix) · \(act)" }
            return childCount > 1 ? "\(prefix) · R\(primaryRound)" : prefix
        }
    }
}

// `SessionKey` and `DelegationKey` are defined in `Core_Replay.swift` so both
// `AGYCore`/app builds and the standalone native-oracle CLI build share one definition.

public enum ParsedManifestSource: Equatable, Hashable, Sendable {
    case known(AgentSource)
    case defaulted(AgentSource)
    case unknown(String)

    public var knownSource: AgentSource? {
        switch self {
        case .known(let s), .defaulted(let s): return s
        case .unknown: return nil
        }
    }
}

public enum DelegationItemKind: String, Codable, Equatable, Hashable, Sendable {
    case matchedLive
    case syntheticActive
    case needParentInput
    case faultRecord
}

public enum DelegationActionCapability: Equatable, Hashable, Sendable {
    case copyTakeover(command: String)
    case copyHandoffOnly(command: String)
    case awaitingThread
    case copyResume(command: String)
    case jumpParent
    case none

    public var copyableCommand: String? {
        switch self {
        case .copyTakeover(let cmd), .copyHandoffOnly(let cmd), .copyResume(let cmd):
            return cmd
        case .awaitingThread, .jumpParent, .none:
            return nil
        }
    }
}

public struct OriginalParentState: Equatable, Sendable {
    public let status: SessionStatus
    public let liveActivity: String?
    public let waitingFor: String?
    public let waitingToolName: String?
    public let waitReason: SessionWaitReason?
    public let hasError: Bool
    public let faultReason: String?
    public let isStalled: Bool

    public init(
        status: SessionStatus,
        liveActivity: String? = nil,
        waitingFor: String? = nil,
        waitingToolName: String? = nil,
        waitReason: SessionWaitReason? = nil,
        hasError: Bool = false,
        faultReason: String? = nil,
        isStalled: Bool = false
    ) {
        self.status = status
        self.liveActivity = liveActivity.flatMap(CoreKit.nonEmpty)
        self.waitingFor = waitingFor.flatMap(CoreKit.nonEmpty)
        self.waitingToolName = waitingToolName.flatMap(CoreKit.nonEmpty)
        self.waitReason = waitReason
        self.hasError = hasError
        self.faultReason = faultReason.flatMap(CoreKit.nonEmpty)
        self.isStalled = isStalled
    }

    public init(from session: SessionInfo) {
        self.init(
            status: session.status,
            liveActivity: session.liveActivity,
            waitingFor: session.waitingFor,
            waitingToolName: session.waitingToolName,
            waitReason: session.waitReason,
            hasError: session.hasError,
            faultReason: session.faultReason,
            isStalled: session.isStalled
        )
    }
}

public struct DelegationActionFingerprint: Equatable, Hashable, Sendable {
    public let key: DelegationKey
    public let parentSessionKey: SessionKey?
    public let rootSessionKey: SessionKey?
    public let childSessionKey: SessionKey?
    public let verifiedThreadId: String?
    /// Independent manifest/discovered thread identity (populated even on exited `need_parent_input` where `verifiedThreadId` is nil).
    public let manifestThreadId: String?
    public let state: DelegationState
    public let kind: DelegationItemKind
    public let liveStatus: SessionStatus
    public let urgency: DelegatedChildUrgency
    public let harness: String?
    public let actionCapability: DelegationActionCapability
    public let handoffOnlyCommand: String?
    public let expectedCommand: String?
    public let sourceAuthEpoch: UInt64?
    public let backend: String?
    public let activeTurnId: String?

    public init(
        key: DelegationKey,
        parentSessionKey: SessionKey?,
        rootSessionKey: SessionKey?,
        childSessionKey: SessionKey?,
        verifiedThreadId: String?,
        manifestThreadId: String? = nil,
        state: DelegationState,
        kind: DelegationItemKind,
        liveStatus: SessionStatus = .unknown,
        urgency: DelegatedChildUrgency = .none,
        harness: String?,
        actionCapability: DelegationActionCapability,
        handoffOnlyCommand: String?,
        expectedCommand: String? = nil,
        sourceAuthEpoch: UInt64? = nil,
        backend: String? = nil,
        activeTurnId: String? = nil
    ) {
        self.key = key
        self.parentSessionKey = parentSessionKey
        self.rootSessionKey = rootSessionKey
        self.childSessionKey = childSessionKey
        self.verifiedThreadId = verifiedThreadId.flatMap(CoreKit.nonEmpty)
        self.manifestThreadId = manifestThreadId.flatMap(CoreKit.nonEmpty)
        self.state = state
        self.kind = kind
        self.liveStatus = liveStatus
        self.urgency = urgency
        self.harness = harness.flatMap(CoreKit.nonEmpty).map { $0.lowercased() }
        self.actionCapability = actionCapability
        self.handoffOnlyCommand = handoffOnlyCommand.flatMap(CoreKit.nonEmpty)
        self.sourceAuthEpoch = sourceAuthEpoch
        self.expectedCommand = expectedCommand.flatMap(CoreKit.nonEmpty)
        self.backend = backend
        self.activeTurnId = activeTurnId
    }

    public init(item: DelegationItem, expectedCommand: String? = nil, sourceAuthEpoch: UInt64? = nil) {
        self.init(
            key: item.key,
            parentSessionKey: item.parentSessionKey,
            rootSessionKey: item.rootSessionKey,
            childSessionKey: item.childSessionKey,
            verifiedThreadId: item.verifiedThreadId,
            manifestThreadId: item.manifestThreadId,
            state: item.state,
            kind: item.kind,
            liveStatus: item.liveStatus,
            urgency: item.urgency,
            harness: item.harness,
            actionCapability: item.actionCapability,
            handoffOnlyCommand: item.handoffOnlyCommand,
            expectedCommand: expectedCommand,
            sourceAuthEpoch: sourceAuthEpoch,
            backend: item.backend,
            activeTurnId: item.activeTurnId
        )
    }

    public func matches(_ current: DelegationItem) -> Bool {
        current.key == key
            && current.round == key.round
            && current.parentSessionKey == parentSessionKey
            && current.rootSessionKey == rootSessionKey
            && current.childSessionKey == childSessionKey
            && current.verifiedThreadId == verifiedThreadId
            && current.manifestThreadId == manifestThreadId
            && current.state == state
            && current.kind == kind
            && current.liveStatus == liveStatus
            && current.urgency == urgency
            && current.backend == backend
            && current.activeTurnId == activeTurnId
            && current.harness == harness
            && current.actionCapability == actionCapability
            && current.handoffOnlyCommand == handoffOnlyCommand
    }
}

public struct DelegationItem: Equatable, Hashable, Sendable {
    public let key: DelegationKey
    public let parentSessionKey: SessionKey?
    public let rootSessionKey: SessionKey?
    public let childSessionKey: SessionKey?
    public let verifiedThreadId: String?
    /// Manifest/observed thread identity retained independently of command action capability (R2 P0-3).
    public let manifestThreadId: String?
    public let childSource: AgentSource
    public let round: Int
    public let state: DelegationState
    public let kind: DelegationItemKind
    public let urgency: DelegatedChildUrgency
    public let liveStatus: SessionStatus
    public let waitingToolName: String?
    public let waitReason: SessionWaitReason?
    public let title: String?
    public let liveActivity: String?
    public let errorSummary: String?
    public let model: String?
    public let effort: String?
    public let workDir: String?
    public let isWorktree: Bool
    public let harness: String?
    public let startedAt: Double?
    public let lastEventAt: Double?
    public let actionCapability: DelegationActionCapability
    public let handoffOnlyCommand: String?

    public let backend: String?
    public let phase: String?
    public let activeTurnId: String?
    public let controlSocketPath: String?
    public let managedWorktree: Bool
    public let jobDir: String?
    public let timings: DelegationTimings?
    public let manifestDir: String?
    public let codexThreadURL: URL?

    public init(
        key: DelegationKey,
        parentSessionKey: SessionKey? = nil,
        rootSessionKey: SessionKey? = nil,
        childSessionKey: SessionKey? = nil,
        verifiedThreadId: String? = nil,
        manifestThreadId: String? = nil,
        childSource: AgentSource,
        round: Int,
        state: DelegationState,
        kind: DelegationItemKind,
        urgency: DelegatedChildUrgency,
        liveStatus: SessionStatus? = nil,
        waitingToolName: String? = nil,
        waitReason: SessionWaitReason? = nil,
        title: String? = nil,
        liveActivity: String? = nil,
        errorSummary: String? = nil,
        model: String? = nil,
        effort: String? = nil,
        workDir: String? = nil,
        isWorktree: Bool = false,
        harness: String? = nil,
        startedAt: Double? = nil,
        lastEventAt: Double? = nil,
        actionCapability: DelegationActionCapability = .none,
        handoffOnlyCommand: String? = nil,
        backend: String? = nil,
        phase: String? = nil,
        activeTurnId: String? = nil,
        controlSocketPath: String? = nil,
        managedWorktree: Bool = false,
        jobDir: String? = nil,
        timings: DelegationTimings? = nil,
        manifestDir: String? = nil
    ) {
        self.key = key
        self.parentSessionKey = parentSessionKey
        self.rootSessionKey = rootSessionKey
        self.childSessionKey = childSessionKey
        self.verifiedThreadId = verifiedThreadId.flatMap(CoreKit.nonEmpty)
        self.manifestThreadId = manifestThreadId.flatMap(CoreKit.nonEmpty) ?? self.verifiedThreadId
        // Command-derived resume hints are never an independent URL source.
        self.codexThreadURL = childSource == .codex ? SessionLogic.buildCodexThreadDeepLink(threadId: manifestThreadId) : nil
        self.childSource = childSource
        self.round = max(1, round)
        self.state = state
        self.kind = kind
        self.urgency = urgency
        let resolvedStatus: SessionStatus = liveStatus ?? {
            if kind == .needParentInput || urgency == .waiting { return .waiting }
            if kind == .faultRecord || urgency == .error { return .idle }
            if state.isActive || urgency == .stalled { return .busy }
            return .idle
        }()
        self.liveStatus = resolvedStatus
        self.waitingToolName = waitingToolName.flatMap(CoreKit.nonEmpty)
        self.waitReason = waitReason ?? (kind == .needParentInput ? .needsInput : nil)
        self.title = title.flatMap(CoreKit.nonEmpty)
        self.liveActivity = liveActivity.flatMap(CoreKit.nonEmpty)
        self.errorSummary = errorSummary.flatMap(CoreKit.nonEmpty)
        self.model = model.flatMap(CoreKit.nonEmpty)
        self.effort = effort.flatMap(CoreKit.nonEmpty)
        self.workDir = workDir.flatMap(CoreKit.nonEmpty)
        self.isWorktree = isWorktree
        self.harness = harness.flatMap(CoreKit.nonEmpty).map { $0.lowercased() }
        self.startedAt = startedAt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.lastEventAt = lastEventAt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.actionCapability = actionCapability
        self.handoffOnlyCommand = handoffOnlyCommand.flatMap(CoreKit.nonEmpty)
        self.backend = backend
        self.phase = phase
        self.activeTurnId = activeTurnId
        self.controlSocketPath = controlSocketPath
        self.managedWorktree = managedWorktree
        self.jobDir = jobDir
        self.timings = timings
        self.manifestDir = manifestDir
    }

    public var watchCommand: String? {
        guard state == .running else { return nil }
        return SessionLogic.buildWatchCommand(jobId: key.jobId, harness: harness)
    }

    public var steerCommand: String? {
        guard state == .running, backend == "app-server", CoreKit.nonEmpty(activeTurnId) != nil else { return nil }
        return SessionLogic.buildSteerCommand(jobId: key.jobId, harness: harness)
    }

    public var isRunningOrStalled: Bool {
        if urgency == .error || urgency == .waiting || liveStatus == .waiting || kind == .needParentInput || kind == .faultRecord {
            return false
        }
        return urgency == .stalled || liveStatus == .busy || state.isActive
    }

    public var actionFingerprint: DelegationActionFingerprint {
        DelegationActionFingerprint(item: self)
    }

    public func actionFingerprint(expectedCommand: String?) -> DelegationActionFingerprint {
        DelegationActionFingerprint(item: self, expectedCommand: expectedCommand)
    }
}

public struct DelegationResolution: Equatable, Sendable {
    public let sessions: [SessionInfo]
    public let originalParentStates: [SessionKey: OriginalParentState]
    public let originalParentActivities: [SessionKey: String]
    public let originalParentWaitReasons: [SessionKey: SessionWaitReason]
    public let delegationsByParent: [SessionKey: [DelegationItem]]
    public let orphanDelegations: [DelegationItem]
    public let itemByKey: [DelegationKey: DelegationItem]
    /// Strictly parented children ONLY (`parentSessionKey != nil`). Orphans live in `orphanBySessionKey`.
    public let itemByChildSessionKey: [SessionKey: DelegationItem]
    /// Strictly orphan delegation roots (`parentSessionKey == nil`), keyed by their root `SessionKey`.
    public let orphanBySessionKey: [SessionKey: DelegationItem]
    public let drainingChildKeys: Set<SessionKey>
    /// Pre-reconciliation scanned session keys (NEVER includes manifest-synthesized placeholders) (R3 P0-2).
    public let observedSessionKeys: Set<SessionKey>
    /// Session keys synthesized purely from manifests (even when reusing `manifest.childThreadId` as rawId) (R3 P0-2).
    public let syntheticSessionKeys: Set<SessionKey>

    public static let empty = DelegationResolution(
        sessions: [],
        originalParentStates: [:],
        originalParentActivities: [:],
        originalParentWaitReasons: [:],
        delegationsByParent: [:],
        orphanDelegations: [],
        itemByKey: [:],
        itemByChildSessionKey: [:],
        orphanBySessionKey: [:],
        drainingChildKeys: [],
        observedSessionKeys: [],
        syntheticSessionKeys: []
    )

    public init(
        sessions: [SessionInfo],
        originalParentStates: [SessionKey: OriginalParentState] = [:],
        originalParentActivities: [SessionKey: String] = [:],
        originalParentWaitReasons: [SessionKey: SessionWaitReason] = [:],
        delegationsByParent: [SessionKey: [DelegationItem]] = [:],
        orphanDelegations: [DelegationItem] = [],
        itemByKey: [DelegationKey: DelegationItem] = [:],
        itemByChildSessionKey: [SessionKey: DelegationItem] = [:],
        orphanBySessionKey: [SessionKey: DelegationItem] = [:],
        drainingChildKeys: Set<SessionKey> = [],
        observedSessionKeys: Set<SessionKey>? = nil,
        syntheticSessionKeys: Set<SessionKey> = []
    ) {
        self.sessions = sessions
        self.originalParentStates = originalParentStates
        self.originalParentActivities = originalParentActivities
        self.originalParentWaitReasons = originalParentWaitReasons
        self.delegationsByParent = delegationsByParent
        self.orphanDelegations = orphanDelegations
        self.itemByKey = itemByKey
        self.itemByChildSessionKey = itemByChildSessionKey
        self.orphanBySessionKey = orphanBySessionKey
        self.drainingChildKeys = drainingChildKeys
        self.syntheticSessionKeys = syntheticSessionKeys
        self.observedSessionKeys = observedSessionKeys ?? Set(sessions.map(\.sessionKey)).subtracting(syntheticSessionKeys)
    }

    public var hasAnyActiveDelegation: Bool {
        !orphanDelegations.isEmpty || delegationsByParent.values.contains { !$0.isEmpty }
    }
}

public struct DoneUnseenKeyedState: Equatable, Sendable {
    public private(set) var prevStatuses: [SessionKey: SessionStatus] = [:]
    public private(set) var doneUnseen: [SessionKey: Double] = [:]

    public init() {}

    public var keys: Set<SessionKey> { Set(doneUnseen.keys) }
    public var legacyIds: Set<String> { Set(doneUnseen.keys.map(\.rawId)) }
    public var anyUnseen: Bool { !doneUnseen.isEmpty }

    public mutating func step(sessions: [SessionInfo], now: Double) {
        (prevStatuses, doneUnseen) = SessionLogic.stepDoneUnseenKeys(
            prev: prevStatuses,
            current: sessions,
            doneUnseen: doneUnseen,
            seenAll: false,
            now: now
        )
    }

    @discardableResult
    public mutating func markSeen(_ key: SessionKey) -> Bool {
        doneUnseen.removeValue(forKey: key) != nil
    }

    /// Legacy raw-ID markSeen helper: removes only an unambiguous single-source match.
    @discardableResult
    public mutating func markSeenLegacy(_ rawId: String) -> Bool {
        let matches = doneUnseen.keys.filter { $0.rawId == rawId }
        guard matches.count == 1, let only = matches.first else { return false }
        return doneUnseen.removeValue(forKey: only) != nil
    }

    public mutating func reset() {
        prevStatuses.removeAll()
        doneUnseen.removeAll()
    }
}

extension DelegationManifestRecord {
    public var fullTakeoverCommand: String? {
        SessionLogic.buildFullTakeoverCommand(
            jobId: jobId,
            childThreadId: childThreadId,
            manifestTakeoverCommand: takeoverCommand,
            harness: harness,
            childSource: childSource
        )
    }
}

extension ReplayLogic {
    public static func replayId(for session: SessionInfo) -> String {
        replaySessionKey(source: session.source, sessionId: session.sessionId)
    }
}

public struct SessionInfo: Codable, Equatable, Identifiable, Sendable {
    public let pid: Int
    public let sessionId, cwd: String
    public let status: SessionStatus
    public let waitingFor: String?
    public let startedAt, updatedAt, statusUpdatedAt: Double?
    public let version, kind, entrypoint, surface, title: String?
    public let isInternal: Bool
    public let parentSessionId: String?
    public let waitingToolName: String?
    public let hasError: Bool
    public let faultReason: String?
    public let swarmWorkerCount: Int
    public let source: AgentSource
    public let liveActivity: String?
    public let isStalled: Bool
    public let delegationJobId: String?
    public let delegationRound: Int?
    public let delegationHarness: String?
    public let delegationTakeoverCommand: String?
    public let delegatedChildSummary: DelegatedChildSummary?
    public var id: String { sessionId }
    public var sessionKey: SessionKey { SessionKey(source: source, rawId: sessionId) }
    public var parentSessionKey: SessionKey? {
        guard let pid = CoreKit.nonEmpty(parentSessionId) else { return nil }
        let key = SessionKey(source: .antigravity, rawId: pid)
        return key == sessionKey ? nil : key
    }
    public var shortId: String { String(sessionId.prefix(8)) }
    public var acousticSessionKey: String {
        source == .antigravity ? sessionId : "\(source.rawValue)\u{001F}\(sessionId)"
    }
    public var acousticWaitingIds: Set<String> {
        guard needsAttention else { return [] }
        // Keep the parent key stable if AGY itself enters waiting while a child
        // request is outstanding. A new job/round still triggers a single ping.
        let pending = delegatedChildSummary?.pendingInputIds ?? []
        return Set([acousticSessionKey]).union(pending.map { "delegate-input:\($0)" })
    }
    public var effectiveBubbledUrgency: DelegatedChildUrgency { delegatedChildSummary?.bubbledUrgency ?? .none }
    /// True iff this top-level session is an orphan delegated job in a faulted state (R2 P1-2: unified alert eligibility).
    public var isFaultedDelegationRoot: Bool { kind == "delegated" && !isDelegatedChild && hasError }
    public var needsAttention: Bool { status == .waiting || isStalled || isFaultedDelegationRoot || effectiveBubbledUrgency != .none }
    public var isDelegatedChild: Bool { parentSessionKey != nil }
    public var takeoverCommandForCopy: String? {
        if let childCmd = delegatedChildSummary?.primaryTakeoverCommand { return childCmd }
        if let ownCmd = delegationTakeoverCommand { return ownCmd }
        if let childJob = delegatedChildSummary?.primaryJobId {
            return SessionLogic.buildFullTakeoverCommand(
                jobId: childJob,
                childThreadId: delegatedChildSummary?.primaryChildSessionId,
                harness: delegatedChildSummary?.primaryHarness,
                childSource: delegatedChildSummary?.primarySource ?? .codex
            )
        }
        if let ownJob = delegationJobId {
            let threadId = (source == .codex && !SessionLogic.isSyntheticTemporarySessionId(sessionId)) ? sessionId : nil
            return SessionLogic.buildFullTakeoverCommand(
                jobId: ownJob,
                childThreadId: threadId,
                harness: delegationHarness,
                childSource: source
            )
        }
        return nil
    }
    public var bubbledNotchToolTag: String? {
        if status == .waiting { return waitingToolName }
        switch effectiveBubbledUrgency {
        case .error:   return "cdx_err"
        case .stalled: return "cdx_stalled"
        case .waiting: return "cdx_wait"
        case .none:    return isStalled ? "stalled" : nil
        }
    }
    public var waitReason: SessionWaitReason? {
        guard status == .waiting else { return nil }
        if let tool = waitingToolName, !tool.isEmpty {
            let low = tool.lowercased()
            if low == "ask_question" || low == "ask_user" || low == "ask_followup_question" || low == "request_user_input" { return .needsInput }
            return .needsConfirmation
        }
        switch waitingFor {
        case "permission prompt", "tool confirmation", "approval needed": return .needsConfirmation
        default: return .needsInput
        }
    }

    enum CodingKeys: String, CodingKey {
        case pid, sessionId, cwd, status, waitingFor, startedAt, updatedAt, statusUpdatedAt
        case version, kind, entrypoint, surface, title, isInternal, parentSessionId
        case waitingToolName, hasError, faultReason, swarmWorkerCount, source
        case liveActivity, isStalled, delegationJobId, delegationRound, delegationHarness, delegationTakeoverCommand, delegatedChildSummary
    }
    public init(
        pid: Int, sessionId: String, cwd: String, status: SessionStatus, waitingFor: String? = nil,
        startedAt: Double? = nil, updatedAt: Double? = nil, statusUpdatedAt: Double? = nil,
        version: String? = nil, kind: String? = nil, entrypoint: String? = nil,
        surface: String? = nil, title: String? = nil, isInternal: Bool = false, parentSessionId: String? = nil,
        waitingToolName: String? = nil, hasError: Bool = false, faultReason: String? = nil, swarmWorkerCount: Int = 0,
        source: AgentSource = .antigravity,
        liveActivity: String? = nil, isStalled: Bool = false, delegationJobId: String? = nil,
        delegationRound: Int? = nil, delegationHarness: String? = nil, delegationTakeoverCommand: String? = nil,
        delegatedChildSummary: DelegatedChildSummary? = nil
    ) {
        (self.pid, self.sessionId, self.cwd, self.status, self.waitingFor) = (pid, sessionId, cwd, status, waitingFor)
        (self.startedAt, self.updatedAt, self.statusUpdatedAt, self.version, self.kind) = (startedAt, updatedAt, statusUpdatedAt, version, kind)
        (self.entrypoint, self.surface, self.title, self.isInternal, self.parentSessionId) = (entrypoint, surface, title, isInternal, parentSessionId)
        let wt = waitingToolName.flatMap(CoreKit.nonEmpty)
        let fr = faultReason.flatMap(CoreKit.nonEmpty)
        (self.waitingToolName, self.hasError, self.faultReason, self.swarmWorkerCount) = (wt, hasError, fr, max(0, swarmWorkerCount))
        self.source = source
        self.liveActivity = liveActivity.flatMap(CoreKit.nonEmpty)
        self.isStalled = isStalled
        self.delegationJobId = delegationJobId.flatMap(CoreKit.nonEmpty)
        self.delegationRound = delegationRound.flatMap { $0 > 0 ? $0 : nil }
        self.delegationHarness = delegationHarness.flatMap(CoreKit.nonEmpty).map { $0.lowercased() }
        self.delegationTakeoverCommand = delegationTakeoverCommand.flatMap(CoreKit.nonEmpty)
        self.delegatedChildSummary = delegatedChildSummary
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ k: CodingKeys) -> T? { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil }
        guard let pid: Int = opt(.pid) else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "session file missing pid"))
        }
        guard let sid: String = opt(.sessionId), !sid.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "session file missing sessionId"))
        }
        (self.pid, self.sessionId, self.cwd, self.status, self.waitingFor) = (pid, sid, opt(.cwd) ?? "", opt(.status) ?? .unknown, opt(.waitingFor))
        (self.startedAt, self.updatedAt, self.statusUpdatedAt, self.version, self.kind) = (opt(.startedAt), opt(.updatedAt), opt(.statusUpdatedAt), opt(.version), opt(.kind))
        (self.entrypoint, self.surface, self.title, self.isInternal, self.parentSessionId) = (opt(.entrypoint), opt(.surface), opt(.title), opt(.isInternal) ?? false, opt(.parentSessionId))
        self.waitingToolName = (opt(.waitingToolName) as String?).flatMap(CoreKit.nonEmpty)
        self.hasError = opt(.hasError) ?? false
        self.faultReason = (opt(.faultReason) as String?).flatMap(CoreKit.nonEmpty)
        self.swarmWorkerCount = max(0, opt(.swarmWorkerCount) ?? 0)
        self.source = opt(.source) ?? .antigravity
        self.liveActivity = (opt(.liveActivity) as String?).flatMap(CoreKit.nonEmpty)
        self.isStalled = opt(.isStalled) ?? false
        self.delegationJobId = (opt(.delegationJobId) as String?).flatMap(CoreKit.nonEmpty)
        self.delegationRound = (opt(.delegationRound) as Int?).flatMap { $0 > 0 ? $0 : nil }
        self.delegationHarness = (opt(.delegationHarness) as String?).flatMap(CoreKit.nonEmpty).map { $0.lowercased() }
        self.delegationTakeoverCommand = (opt(.delegationTakeoverCommand) as String?).flatMap(CoreKit.nonEmpty)
        self.delegatedChildSummary = opt(.delegatedChildSummary)
    }
}

public struct SessionGroup: Identifiable, Equatable, Sendable {
    public let cwd, label: String
    public let sessions: [SessionInfo]
    public var id: String { cwd }
    public var anyBusy: Bool { sessions.contains { $0.status == .busy } }
    public var mostRecentUpdate: Double { sessions.compactMap(\.updatedAt).max() ?? 0 }
    public init(cwd: String, label: String, sessions: [SessionInfo]) { (self.cwd, self.label, self.sessions) = (cwd, label, sessions) }
}

public enum TerminalKind: String, Equatable, Sendable { case otty, appleTerminal, iterm2, ghostty, wezterm, kitty, alacritty, antigravity, unknown }
public struct OttyPane: Equatable, Sendable {
    public let id, cwd, title: String
    public init(id: String, cwd: String, title: String) { (self.id, self.cwd, self.title) = (id, cwd, title) }
}
public enum OttyMatch: Equatable, Sendable { case exact(paneId: String), ambiguous, none }

public struct AGYPresenceLock: Equatable, Sendable {
    public let pid: Int
    public let conversationId, lockPath: String
    public let cwd, command: String?
    public init(pid: Int, conversationId: String, cwd: String? = nil, command: String? = nil, lockPath: String) {
        (self.pid, self.conversationId, self.cwd, self.command, self.lockPath) = (pid, conversationId, cwd, command, lockPath)
    }
}

public struct AGYConversationMeta: Equatable, Sendable {
    public let conversationId: String
    public let title, preview: String?
    public let stepCount: Int
    public let updatedAt, lastModifiedAt: Date?
    public let workspacePaths: [String]
    public let appDataDir, status: String?
    public let notFullyIdle, isInternal, isKilled: Bool
    public let agentName, parentConversationId: String?
    public let nestingDepth: Int
    public var primaryWorkspace: String? { workspacePaths.first }
    public var effectiveUpdatedAtMs: Double? {
        switch (updatedAt, lastModifiedAt) {
        case let (u?, m?): max(u.timeIntervalSince1970, m.timeIntervalSince1970) * 1000.0
        case let (u?, nil): u.timeIntervalSince1970 * 1000.0
        case let (nil, m?): stepCount > 0 ? m.timeIntervalSince1970 * 1000.0 : nil
        case (nil, nil): nil
        }
    }
    public init(
        conversationId: String, title: String? = nil, preview: String? = nil, stepCount: Int = 0,
        updatedAt: Date? = nil, lastModifiedAt: Date? = nil, workspacePaths: [String] = [],
        appDataDir: String? = nil, status: String? = nil, notFullyIdle: Bool = false,
        isInternal: Bool = false, isKilled: Bool = false, agentName: String? = nil,
        parentConversationId: String? = nil, nestingDepth: Int = 0
    ) {
        (self.conversationId, self.title, self.preview, self.stepCount, self.updatedAt, self.lastModifiedAt) = (conversationId, title, preview, stepCount, updatedAt, lastModifiedAt)
        (self.workspacePaths, self.appDataDir, self.status, self.notFullyIdle, self.isInternal, self.isKilled) = (workspacePaths, appDataDir, status, notFullyIdle, isInternal, isKilled)
        (self.agentName, self.parentConversationId, self.nestingDepth) = (agentName, parentConversationId, nestingDepth)
    }
}

public struct AGYSwarmMember: Equatable, Sendable {
    public let name, conversationId, role, phase: String
    public let wakeMode, appliedModel, desiredModel: String?
    public let killed: Bool
    public let waitSince: Date?
    public let waitSinceSeq, lastReadSeq: Int?
    public var isActivelyWorking: Bool { !killed && phase.uppercased() == "RUNNING" && wakeMode?.lowercased() == "working" }
    public init(
        name: String, conversationId: String, role: String, phase: String,
        wakeMode: String? = nil, killed: Bool = false, appliedModel: String? = nil,
        desiredModel: String? = nil, waitSince: Date? = nil, waitSinceSeq: Int? = nil, lastReadSeq: Int? = nil
    ) {
        (self.name, self.conversationId, self.role, self.phase) = (name, conversationId, role, phase)
        (self.wakeMode, self.killed, self.appliedModel, self.desiredModel) = (wakeMode, killed, appliedModel, desiredModel)
        (self.waitSince, self.waitSinceSeq, self.lastReadSeq) = (waitSince, waitSinceSeq, lastReadSeq)
    }
}

public struct AGYDaemonHubInfo: Equatable, Sendable {
    public let pid: Int
    public let httpPort: Int
    public let csrfToken: String
    public init(pid: Int, httpPort: Int, csrfToken: String) {
        (self.pid, self.httpPort, self.csrfToken) = (pid, httpPort, csrfToken)
    }
}

public struct SubagentRecord: Equatable, Sendable {
    public let conversationId, state: String
    public let typeName, role: String?
    public var isAlive: Bool { state.uppercased() == "SUBAGENT_STATE_ALIVE" }
    public init(conversationId: String, state: String, typeName: String? = nil, role: String? = nil) {
        (self.conversationId, self.state, self.typeName, self.role) = (conversationId, state, typeName, role)
    }
}

public enum SessionLogic {
    private static let listableEntrypoints: Set<String> = ["cli", "agy", "ide", "desktop", "antigravity-cli", "antigravity", "antigravity-ide"]
    private static let validEpochFloor = 946_684_800.0

    public static func parse(jsonData: Data) -> SessionInfo? { try? JSONDecoder().decode(SessionInfo.self, from: jsonData) }
    public static func listable(_ s: SessionInfo) -> Bool {
        !s.isInternal && (s.parentSessionId ?? "").isEmpty && s.entrypoint.map(listableEntrypoints.contains) == true && s.status != .unknown && s.kind != "bg"
    }
    public static func basename(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }
    public static func grouped(_ sessions: [SessionInfo]) -> [SessionGroup] {
        var byCwd: [String: [SessionInfo]] = [:]
        var order: [String] = []
        for s in sessions {
            if byCwd[s.cwd] == nil { order.append(s.cwd) }
            byCwd[s.cwd, default: []].append(s)
        }
        return order.map { SessionGroup(cwd: $0, label: basename($0), sessions: (byCwd[$0] ?? []).sorted(by: sessionOrder)) }.sorted(by: groupOrder)
    }
    public static func sessionOrder(_ a: SessionInfo, _ b: SessionInfo) -> Bool {
        let (ab, bb) = (a.status == .busy, b.status == .busy)
        if ab != bb { return ab }
        let (au, bu) = (a.updatedAt ?? 0, b.updatedAt ?? 0)
        if au != bu { return au > bu }
        if a.sessionId != b.sessionId { return a.sessionId < b.sessionId }
        return a.source.rawValue < b.source.rawValue
    }
    public static func groupOrder(_ a: SessionGroup, _ b: SessionGroup) -> Bool {
        if a.anyBusy != b.anyBusy { return a.anyBusy }
        if a.mostRecentUpdate != b.mostRecentUpdate { return a.mostRecentUpdate > b.mostRecentUpdate }
        return a.cwd < b.cwd
    }
    public static func dedupBySessionKey(_ sessions: [SessionInfo]) -> [SessionInfo] {
        var winner: [SessionKey: SessionInfo] = [:]
        var order: [SessionKey] = []
        for s in sessions {
            let key = s.sessionKey
            if let cur = winner[key] { if isFresher(s, than: cur) { winner[key] = s } }
            else {
                winner[key] = s
                order.append(key)
            }
        }
        return order.compactMap { winner[$0] }
    }
    public static func dedupBySessionId(_ sessions: [SessionInfo]) -> [SessionInfo] {
        dedupBySessionKey(sessions)
    }
    public static func isFresher(_ a: SessionInfo, than b: SessionInfo) -> Bool {
        let (af, bf) = (freshness(a), freshness(b))
        return af != bf ? af > bf : a.pid > b.pid
    }
    public static func freshness(_ s: SessionInfo) -> Double { max(s.updatedAt ?? 0, s.statusUpdatedAt ?? 0, s.startedAt ?? 0) }

    public static func conversationId(fromLockPath path: String) -> String? {
        let trimmed = CoreKit.trim(path)
        guard trimmed.hasSuffix(".lock") else { return nil }
        let file = (trimmed as NSString).lastPathComponent
        guard !file.hasPrefix(".") else { return nil }
        let stem = String(file.dropLast(5))
        return (!stem.isEmpty && stem.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-" || $0.isLetter || $0.isNumber || $0 == "_") }) ? stem : nil
    }
    public static func extractPresenceLockId(fromPath path: String) -> String? {
        let trimmed = CoreKit.trim(path)
        guard !trimmed.isEmpty, trimmed.contains("/presence/"), trimmed.hasSuffix(".lock"),
              ((trimmed as NSString).deletingLastPathComponent as NSString).lastPathComponent == "presence" else { return nil }
        return conversationId(fromLockPath: trimmed)
    }
    public static func isAGYProcess(comm: String) -> Bool {
        let trimmed = CoreKit.trim(comm)
        let base = (trimmed as NSString).lastPathComponent.lowercased()
        if base == "agy" || base == "antigravity" || base == "antigravity-cli" { return true }
        let low = trimmed.lowercased()
        return low.contains("/antigravity.app/") || low.contains("/antigravity ide.app/")
    }
    public static func isCodexProcess(comm: String) -> Bool {
        let trimmed = CoreKit.trim(comm)
        guard !trimmed.isEmpty else { return false }
        let low = trimmed.lowercased()
        if low.hasSuffix("/codex.app/contents/macos/codex") { return false }
        let base = (trimmed as NSString).lastPathComponent.lowercased()
        if base == "codex" || base == "codex-cli" { return true }
        if base.hasPrefix("codex-") && (base.contains("darwin") || base.contains("apple") || base.contains("aarch64") || base.contains("x86_64")) {
            return true
        }
        return low.contains("/codexcli.app/contents/macos/codex")
    }
    public static func isClaudeProcess(comm: String) -> Bool {
        let trimmed = CoreKit.trim(comm)
        guard !trimmed.isEmpty else { return false }
        let low = trimmed.lowercased()
        if low.contains("/claude.app/") { return false }
        let base = (trimmed as NSString).lastPathComponent.lowercased()
        if base == "claude" || base == "claude-code" { return true }
        return low.contains("/claude/versions/") || low.contains("/claude-code/")
    }
    public static func isCodexDesktopApp(pathOrBundleId: String) -> Bool {
        let low = CoreKit.trim(pathOrBundleId).lowercased()
        return low.contains("chatgpt.app") || low.contains("codex.app")
            || low.hasPrefix("com.openai.chat") || low.hasPrefix("com.openai.codex")
    }
    public static func isCodexSessionJSONLPath(_ path: String, codexSessionsDir: String) -> Bool {
        let normPath = (CoreKit.trim(path) as NSString).standardizingPath
        let normDir = (CoreKit.trim(codexSessionsDir) as NSString).standardizingPath
        guard normPath.hasSuffix(".jsonl"), !normDir.isEmpty else { return false }
        let prefix = normDir.hasSuffix("/") ? normDir : (normDir + "/")
        return normPath.hasPrefix(prefix)
    }
    public static func isAntigravityDesktopApp(pathOrBundleId: String) -> Bool {
        let low = pathOrBundleId.lowercased()
        return ["antigravity.app", "antigravity ide.app", "google.antigravity", "antigravity-ide"].contains(where: low.contains)
    }
    public static func antigravityAppCandidates(forSurface surface: String?) -> [(bundleId: String, appName: String, appPath: String)] {
        let ide = ("com.google.antigravity.ide", "Antigravity IDE", "/Applications/Antigravity IDE.app")
        let desktop = ("com.google.antigravity", "Antigravity", "/Applications/Antigravity.app")
        return surface == AGYSurface.ide.rawValue ? [ide, desktop] : [desktop, ide]
    }

    public static func parseLsofPresence(_ output: String) -> [AGYPresenceLock] {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: true)
        guard let first = lines.first else { return [] }
        var cwds: [Int: String] = [:]
        var raw: [(pid: Int, cmd: String?, convId: String, lockPath: String)] = []

        if first.first == "p", Int(first.dropFirst()) != nil {
            var (pid, cmd, fd) = (Int?.none, String?.none, String?.none)
            for line in lines {
                guard let tag = line.first else { continue }
                let val = String(line.dropFirst())
                switch tag {
                case "p": (pid, cmd, fd) = (Int(val), nil, nil)
                case "c": cmd = val
                case "f": fd = val
                case "n":
                    guard let p = pid else { continue }
                    if fd == "cwd" { cwds[p] = val }
                    else if let cid = extractPresenceLockId(fromPath: val) { raw.append((p, cmd, cid, val)) }
                default: break
                }
            }
        } else {
            for sub in lines {
                let line = sub.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("COMMAND ") { continue }
                let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard cols.count >= 9, let p = Int(cols[1]), let path = extractTrailingPath(line) else { continue }
                if cols[3] == "cwd" { cwds[p] = path }
                else if let cid = extractPresenceLockId(fromPath: path) { raw.append((p, String(cols[0]), cid, path)) }
            }
        }
        var seen = Set<String>()
        return raw.compactMap {
            seen.insert("\($0.pid):\($0.convId)").inserted ? AGYPresenceLock(pid: $0.pid, conversationId: $0.convId, cwd: cwds[$0.pid], command: $0.cmd, lockPath: $0.lockPath) : nil
        }
    }

    private static func extractTrailingPath(_ line: String) -> String? {
        var idx = line.startIndex
        for _ in 0..<8 {
            while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") { idx = line.index(after: idx) }
            guard idx < line.endIndex else { return nil }
            while idx < line.endIndex && line[idx] != " " && line[idx] != "\t" { idx = line.index(after: idx) }
        }
        let rem = line[idx...].trimmingCharacters(in: .whitespaces)
        guard let slash = rem.firstIndex(of: "/") else { return nil }
        var path = String(rem[slash...])
        if let r = path.range(of: ".lock ") { path = String(path[..<r.lowerBound]) + ".lock" }
        return path
    }

    public static func parseLsofCwds(_ output: String) -> [Int: String] {
        var cwds: [Int: String] = [:]
        var pid: Int?
        for sub in output.split(separator: "\n") {
            guard let tag = sub.first else { continue }
            let rest = String(sub.dropFirst())
            if tag == "p" { pid = Int(rest) } else if tag == "n", let p = pid, !rest.isEmpty { cwds[p] = rest }
        }
        return cwds
    }
    public static func parseSingleLsofCwd(_ output: String) -> String? {
        output.split(separator: "\n").first { $0.hasPrefix("n") && $0.count > 1 }.map { String($0.dropFirst()) }
    }

    public static func workspacePath(fromURI uri: String) -> String? {
        guard let trimmed = CoreKit.nonEmpty(uri) else { return nil }
        let path: String
        if trimmed.lowercased().hasPrefix("file://") {
            if let url = URL(string: trimmed), url.isFileURL { path = url.path }
            else {
                var stripped = String(trimmed.dropFirst(7))
                if stripped.hasPrefix("localhost/") { stripped = "/" + stripped.dropFirst(10) }
                path = stripped.removingPercentEncoding ?? stripped
            }
        } else if trimmed.hasPrefix("/") {
            path = trimmed
        } else {
            return nil
        }
        guard !path.isEmpty else { return nil }
        return (path.count > 1 && path.hasSuffix("/")) ? String(path.dropLast()) : path
    }

    public static func parseWorkspaceURIsJSON(_ jsonString: String?) -> [String] {
        guard let s = CoreKit.nonEmpty(jsonString) else { return [] }
        if s == "[]" { return [] }
        // Zero-ObjC fast path for standard single-element `["file:///..."]` without escapes
        if s.hasPrefix("[\""), s.hasSuffix("\"]"), s.count >= 4 {
            let inner = s.dropFirst(2).dropLast(2)
            if !inner.contains("\"") && !inner.contains("\\") {
                return workspacePath(fromURI: String(inner)).map { [$0] } ?? []
            }
        }
        guard let data = s.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [String] else { return [] }
        return arr.compactMap(workspacePath(fromURI:))
    }

    public static func parseConversationMetadataJSON(_ data: Data) -> [String: AGYConversationMeta] {
        guard let root = CoreKit.jsonDict(data) else { return [:] }
        let convDict = (root["conversations"] as? [String: Any]) ?? root
        var out: [String: AGYConversationMeta] = [:]
        for (convId, raw) in convDict where !convId.isEmpty {
            guard let e = raw as? [String: Any] else { continue }
            let s = e["summary"] as? [String: Any]
            let id = (s?["ID"] as? String) ?? convId
            let workspaces = (s?["WorkspaceURIs"] as? [String])?.compactMap(workspacePath(fromURI:))
                ?? (e["workspace_uris"] as? String).map(parseWorkspaceURIsJSON) ?? []
            func optStr(_ a: Any?, _ b: Any?) -> String? { ((a as? String) ?? (b as? String)).flatMap { $0.isEmpty ? nil : $0 } }
            out[id] = AGYConversationMeta(
                conversationId: id,
                title: TranscriptParse.cleaned((s?["Title"] as? String) ?? (e["title"] as? String)),
                preview: TranscriptParse.cleaned((s?["Preview"] as? String) ?? (e["preview"] as? String)),
                stepCount: (s?["NumSteps"] as? Int) ?? (e["step_count"] as? Int) ?? 0,
                updatedAt: AppDate.parseISO8601((s?["UpdatedAt"] as? String) ?? (e["updated_at"] as? String)),
                lastModifiedAt: AppDate.parseISO8601(e["last_modified_time"] as? String),
                workspacePaths: workspaces,
                appDataDir: optStr(s?["AppDataDir"], e["app_data_dir"]),
                status: optStr(s?["Status"], e["status"]),
                notFullyIdle: CoreKit.flag(e, "not_fully_idle") ?? (s?["NotFullyIdle"] as? Bool) ?? false,
                isInternal: (e["is_internal"] as? Bool) ?? (s?["Internal"] as? Bool) ?? false,
                isKilled: CoreKit.flag(e, "killed") ?? (s?["Killed"] as? Bool) ?? false,
                agentName: optStr(s?["AgentName"], e["agent_name"]),
                parentConversationId: optStr(s?["ParentConversationID"], e["parent_conversation_id"]),
                nestingDepth: (s?["NestingDepth"] as? Int) ?? (e["nesting_depth"] as? Int) ?? 0
            )
        }
        return out
    }

    public static func isSubagentOrInternal(_ meta: AGYConversationMeta) -> Bool {
        meta.isInternal || meta.nestingDepth > 0 || !(meta.parentConversationId ?? "").isEmpty
    }
    public static func isUserVisibleConversation(_ meta: AGYConversationMeta, hasLiveLock: Bool = false) -> Bool {
        !meta.isKilled && !isSubagentOrInternal(meta) && (meta.stepCount > 0 || meta.updatedAt != nil || hasLiveLock)
    }

    public static func mapCascadeStatus(_ rawStatus: String?, notFullyIdle: Bool = false, transcriptSummary: TranscriptSummary? = nil, now: Date = Date()) -> (status: SessionStatus, waitingFor: String?) {
        if transcriptSummary?.isWaitingForQuestion == true { return (.waiting, "input needed") }
        if let raw = CoreKit.nonEmpty(rawStatus)?.uppercased() {
            let needsConfirm = raw.contains("CONFIRM") || raw.contains("PERMISSION") || raw.contains("APPROVAL")
            if needsConfirm || raw.contains("WAITING") { return (.waiting, needsConfirm ? "permission prompt" : "input needed") }
            if raw.contains("RUNNING") || raw.contains("BUSY") || raw.contains("EXECUTING") { return (.busy, nil) }
            if raw.contains("IDLE") && !notFullyIdle {
                if let inf = transcriptSummary?.inferredStatus(notFullyIdle: false, now: now), inf.status == .waiting { return inf }
                return (.idle, nil)
            }
        }
        if let ts = transcriptSummary { return ts.inferredStatus(notFullyIdle: notFullyIdle ? true : nil, now: now) }
        return notFullyIdle ? (.busy, nil) : (.idle, nil)
    }

    private static func parseStrictInt(_ raw: Any?) -> Int? {
        guard let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = num.doubleValue
        guard d.isFinite, d.rounded(.towardZero) == d, d >= Double(Int.min), d <= Double(Int.max) else { return nil }
        return num.intValue
    }

    private static func parseOptionalWaitSince(_ raw: Any?) -> (date: Date?, seq: Int?) {
        if let s = raw as? String {
            return (AppDate.parseISO8601(s), nil)
        }
        if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            let d = num.doubleValue
            guard d.isFinite, d >= 0 else { return (nil, nil) }
            if d >= validEpochFloor {
                let sec = d > 10_000_000_000 ? d / 1000.0 : d
                return (Date(timeIntervalSince1970: sec), nil)
            }
            if d.rounded(.towardZero) == d, d <= Double(Int.max) {
                return (nil, num.intValue)
            }
        }
        return (nil, nil)
    }

    public static func parseSwarmMembersJSON(_ data: Data) -> (title: String?, members: [AGYSwarmMember])? {
        guard let root = CoreKit.jsonDict(data), let dict = root["members"] as? [String: Any] else { return nil }
        let members: [AGYSwarmMember] = dict.keys.sorted().compactMap { name in
            guard let m = dict[name] as? [String: Any], let cid = m["conversation_id"] as? String else { return nil }
            let desired = (CoreKit.str(m, "desired_model", "desiredModel")).flatMap(CoreKit.nonEmpty)
            let waitParsed = parseOptionalWaitSince(m["wait_since"] ?? m["waitSince"])
            let lastRead = parseStrictInt(m["last_read_seq"] ?? m["lastReadSeq"])
            return AGYSwarmMember(
                name: name, conversationId: cid, role: (m["role"] as? String) ?? "worker",
                phase: (m["phase"] as? String) ?? "UNKNOWN", wakeMode: m["wake_mode"] as? String,
                killed: (m["killed"] as? Bool) ?? false, appliedModel: m["applied_model"] as? String,
                desiredModel: desired, waitSince: waitParsed.date, waitSinceSeq: waitParsed.seq, lastReadSeq: lastRead
            )
        }
        return (TranscriptParse.cleaned(root["title"] as? String), members)
    }
    public static func anySwarmWorkerBusy(_ members: [AGYSwarmMember]) -> Bool { members.contains(where: \.isActivelyWorking) }

    public static func parseDaemonHubJSON(_ data: Data) -> AGYDaemonHubInfo? {
        guard let dict = CoreKit.jsonDict(data),
              let pid = parseStrictInt(dict["pid"]), pid > 0,
              let port = parseStrictInt(dict["httpPort"]), (1...65535).contains(port),
              let token = CoreKit.nonEmpty(dict["csrfToken"] as? String) else { return nil }
        return AGYDaemonHubInfo(pid: pid, httpPort: port, csrfToken: token)
    }

    public static func parseSubagentRecordJSON(_ data: Data) -> SubagentRecord? {
        guard let root = CoreKit.jsonDict(data), let cid = CoreKit.nonEmptyStr(root, "conversationId", "conversation_id") else { return nil }
        let desc = CoreKit.dict(root, "subagentDescriptor", "subagent_descriptor")
        return SubagentRecord(conversationId: cid, state: (root["state"] as? String).map(CoreKit.trim) ?? "", typeName: TranscriptParse.cleaned(CoreKit.str(desc, "typeName", "type_name")), role: TranscriptParse.cleaned(desc?["role"] as? String))
    }

    public static func resolveRootAncestor(for id: String, parentById: [String: String], maxDepth: Int = 8) -> String {
        guard maxDepth > 0 else { return id }
        var (cur, visited) = (id, Set([id]))
        for _ in 0..<maxDepth {
            guard let p = CoreKit.nonEmpty(parentById[cur]), visited.insert(p).inserted else { break }
            cur = p
        }
        return cur
    }

    public static func resolveRootAncestor(for key: SessionKey, parentByKey: [SessionKey: SessionKey], maxDepth: Int = 8) -> SessionKey {
        guard maxDepth > 0 else { return key }
        var (cur, visited) = (key, Set([key]))
        for _ in 0..<maxDepth {
            guard let p = parentByKey[cur], visited.insert(p).inserted else { break }
            cur = p
        }
        return cur
    }

    public static func hasParentCycle(startingAt key: SessionKey, parentByKey: [SessionKey: SessionKey], maxDepth: Int = 16) -> Bool {
        var cur = key
        var visited: Set<SessionKey> = [key]
        for _ in 0..<max(1, maxDepth) {
            guard let p = parentByKey[cur] else { return false }
            if !visited.insert(p).inserted { return true }
            cur = p
        }
        return true
    }

    private static func isRecent(_ ts: Double?, now: Double, maxAge: Double) -> Bool {
        guard let ts, ts.isFinite, now.isFinite, ts > validEpochFloor else { return false }
        let age = now - ts
        return age >= -5.0 && age <= maxAge
    }

    public static func isSubagentActivelyGenerating(
        rawStatus: String?, notFullyIdle: Bool, killed: Bool, isAliveDescriptor: Bool,
        transcriptSummary: TranscriptSummary?, transcriptFileMtime: Double?, now: Double,
        hasLiveRoot: Bool = true, metaUpdatedAt: Double? = nil, hasLiveGeneratingDBStep: Bool = false, dbActivityMtime: Double? = nil
    ) -> Bool {
        if killed { return false }
        let bestAge: Double? = now.isFinite ? [transcriptFileMtime, dbActivityMtime, transcriptSummary?.lastStepAt?.timeIntervalSince1970, transcriptSummary?.recentOutputSamples.last?.timestamp]
            .compactMap { ($0?.isFinite == true && $0! > validEpochFloor) ? (now - $0!) : nil }.min() : nil
        if hasLiveGeneratingDBStep, (bestAge ?? 0) >= -5, (bestAge ?? 0) <= 1800 { return true }
        if notFullyIdle || CoreKit.nonEmpty(rawStatus)?.uppercased() == "CASCADE_RUN_STATUS_RUNNING" {
            if let age = bestAge { return age >= -5 && age <= 900 }
            return hasLiveRoot || isRecent(metaUpdatedAt, now: now, maxAge: 900)
        }
        if transcriptSummary?.lastStepStatus == .running { return bestAge.map { $0 >= -5 && $0 <= 180 } ?? hasLiveRoot }
        if isAliveDescriptor {
            if transcriptSummary?.lastStepHadError != true && (isRecent(transcriptFileMtime, now: now, maxAge: 35) || isRecent(dbActivityMtime, now: now, maxAge: 35)) { return true }
            if let sum = transcriptSummary, !sum.pendingToolNames.isEmpty, isRecent(sum.lastStepAt?.timeIntervalSince1970, now: now, maxAge: 180) { return true }
            if isRecent(transcriptSummary?.recentOutputSamples.last?.timestamp, now: now, maxAge: 35) { return true }
        }
        return false
    }

    public struct SurfaceConversationSummary: Equatable, Sendable {
        public var id, title, preview: String
        public var stepCount: Int
        public var updatedAtMs: Double?
        public var cwd, rawStatus: String
        public var notFullyIdle, killed, isInternal: Bool
        public var parentConversationId, appDataDir, source, dbSurface: String

        public var isCrossSurfaceMirror: Bool {
            let (db, app) = (CoreKit.trim(dbSurface).lowercased(), CoreKit.trim(appDataDir).lowercased())
            return (db != "antigravity-cli" && CoreKit.trim(source).uppercased().contains("CLI")) || (!db.isEmpty && !app.isEmpty && db != app)
        }
        public var isActivelyRunning: Bool { notFullyIdle || CoreKit.trim(rawStatus).uppercased() == "CASCADE_RUN_STATUS_RUNNING" }

        public init(
            id: String, title: String, preview: String, stepCount: Int, updatedAtMs: Double?,
            cwd: String, rawStatus: String, notFullyIdle: Bool, killed: Bool, isInternal: Bool,
            parentConversationId: String, appDataDir: String, source: String = "", dbSurface: String = ""
        ) {
            (self.id, self.title, self.preview, self.stepCount, self.updatedAtMs, self.cwd, self.rawStatus) = (id, title, preview, stepCount, updatedAtMs, cwd, rawStatus)
            (self.notFullyIdle, self.killed, self.isInternal, self.parentConversationId, self.appDataDir, self.source, self.dbSurface) =
                (notFullyIdle, killed, isInternal, parentConversationId, appDataDir, source, dbSurface)
        }
    }

    /// Associative, commutative, NaN-safe multi-surface join: owner > mirror, active > idle, newer finite ms.
    public static func mergeConversationSummaryRows(_ lhs: SurfaceConversationSummary, _ rhs: SurfaceConversationSummary) -> SurfaceConversationSummary {
        func finiteMs(_ v: Double?) -> Double? { v.flatMap { $0.isFinite ? $0 : nil } }
        func rank(_ r: SurfaceConversationSummary) -> (Int, Int, Double, Int, Int, String) {
            let tie = "\(r.notFullyIdle ? 1 : 0)\0\(r.rawStatus)\0\(r.dbSurface)\0\(r.appDataDir)\0\(r.source)\0\(r.parentConversationId)\0\(r.title)\0\(r.preview)\0\(r.cwd)"
            return (r.isCrossSurfaceMirror ? 0 : 1, r.isActivelyRunning ? 1 : 0, finiteMs(r.updatedAtMs) ?? -Double.infinity, r.parentConversationId.isEmpty ? 0 : 1, r.stepCount, tie)
        }
        let rhsWins = rank(rhs) > rank(lhs)
        var primary = rhsWins ? rhs : lhs
        let secondary = rhsWins ? lhs : rhs
        if secondary.killed { primary.killed = true }
        if primary.parentConversationId.isEmpty { primary.parentConversationId = secondary.parentConversationId }
        if secondary.isInternal || !primary.parentConversationId.isEmpty { primary.isInternal = true }
        if primary.title.isEmpty { primary.title = secondary.title }
        if primary.preview.isEmpty { primary.preview = secondary.preview }
        if primary.cwd.isEmpty { primary.cwd = secondary.cwd }
        if primary.appDataDir.isEmpty,
           primary.isCrossSurfaceMirror || primary.dbSurface.isEmpty || CoreKit.trim(primary.dbSurface).lowercased() == CoreKit.trim(secondary.appDataDir).lowercased() {
            primary.appDataDir = secondary.appDataDir
        }
        primary.updatedAtMs = [finiteMs(primary.updatedAtMs), finiteMs(secondary.updatedAtMs)].compactMap { $0 }.max()
        primary.stepCount = max(primary.stepCount, secondary.stepCount)
        return primary
    }

    public static func shouldProbeRunningSubagentMeta(updatedAtMs: Double?, nowMs: Double, maxAgeMs: Double = 15 * 60 * 1000) -> Bool {
        guard let ts = updatedAtMs else { return true }
        return ts.isFinite && nowMs.isFinite && (nowMs - ts) < maxAgeMs
    }

    public static func isOrphanSubagentFresh(
        transcriptSummary: TranscriptSummary?, transcriptFileMtime: Double?, now: Double,
        hasLiveGeneratingDBStep: Bool = false, dbActivityMtime: Double? = nil
    ) -> Bool {
        guard now.isFinite else { return false }
        if hasLiveGeneratingDBStep && isRecent(dbActivityMtime ?? transcriptFileMtime, now: now, maxAge: 600) { return true }
        if transcriptSummary?.lastStepHadError != true && (isRecent(dbActivityMtime, now: now, maxAge: 300) || isRecent(transcriptFileMtime, now: now, maxAge: 300)) { return true }
        return isRecent(transcriptSummary?.recentOutputSamples.last?.timestamp, now: now, maxAge: 90)
    }

    public static func appBundlePath(fromExecPath path: String) -> String? {
        if let r = path.range(of: ".app/") { return String(path[..<path.index(r.lowerBound, offsetBy: 4)]) }
        return path.hasSuffix(".app") ? path : nil
    }
    public static func isMultiplexer(comm: String) -> Bool {
        let base = (comm as NSString).lastPathComponent.lowercased()
        return base == "tmux" || base.hasPrefix("tmux:") || base == "screen" || base == "screen-256color"
    }
    public static func classifyTerminal(commPath: String) -> TerminalKind {
        let p = commPath.lowercased()
        if p.contains("/antigravity ide.app/") || p.contains("/antigravity.app/") { return .antigravity }
        if p.contains("/otty.app/") || p.hasSuffix("/otty") { return .otty }
        if p.contains("/ghostty.app/") || p.contains("ghostty") { return .ghostty }
        if p.contains("/iterm.app/") || p.contains("/iterm2") { return .iterm2 }
        if p.contains("/wezterm.app/") || p.contains("wezterm") { return .wezterm }
        if p.contains("/kitty.app/") || p.hasSuffix("/kitty") { return .kitty }
        if p.contains("/alacritty.app/") || p.contains("alacritty") { return .alacritty }
        return p.contains("/terminal.app/") ? .appleTerminal : .unknown
    }
    public static func devTTY(_ tty: String?) -> String? {
        guard let raw = tty, !raw.isEmpty, raw != "??" else { return nil }
        let suffix = raw.hasPrefix("/dev/") ? raw.dropFirst(5) : Substring(raw)
        let ok: Bool = suffix == "console"
            || (suffix.hasPrefix("tty") && suffix.count > 3 && suffix.dropFirst(3).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
            || (suffix.hasPrefix("pts/") && suffix.count > 4 && suffix.dropFirst(4).allSatisfy { $0.isASCII && $0.isNumber })
        return ok ? "/dev/\(suffix)" : nil
    }
    public static func normalizeOttyTitle(_ s: String) -> String {
        CoreKit.trim(String(s.unicodeScalars.drop { !CharacterSet.alphanumerics.contains($0) }))
    }
    public static func matchOttyPane(cwd: String, title: String?, panes: [OttyPane]) -> OttyMatch {
        let byCwd = panes.filter { $0.cwd == cwd }
        if byCwd.isEmpty { return .none }
        if let t = title.map(normalizeOttyTitle), !t.isEmpty {
            let hits = byCwd.filter { normalizeOttyTitle($0.title) == t }
            if hits.count == 1 { return .exact(paneId: hits[0].id) }
        }
        return byCwd.count == 1 ? .exact(paneId: byCwd[0].id) : .ambiguous
    }
    public static func parseOttyPanes(_ json: String) -> [OttyPane]? {
        guard let arr = CoreKit.jsonDict(json)?["data"] as? [[String: Any]] else { return nil }
        return arr.compactMap { p in
            guard let id = p["id"] as? String, let cwd = p["cwd"] as? String else { return nil }
            return OttyPane(id: id, cwd: cwd, title: (p["process"] as? String) ?? "")
        }
    }

    public struct ProcRow: Equatable, Sendable {
        public let ppid: Int
        public let tty, comm: String
        public init(ppid: Int, tty: String, comm: String) { (self.ppid, self.tty, self.comm) = (ppid, tty, comm) }
    }
    public static func parseProcTable(_ out: String) -> [Int: ProcRow] {
        var table: [Int: ProcRow] = [:]
        for line in out.split(separator: "\n") {
            let t = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard t.count >= 4, let pid = Int(t[0]), let ppid = Int(t[1]) else { continue }
            table[pid] = ProcRow(ppid: ppid, tty: String(t[2]), comm: t[3...].joined(separator: " "))
        }
        return table
    }
    public static func parsePsLine(_ line: String) -> (pid: Int, lstart: String, comm: String)? {
        let t = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard t.count >= 7, let pid = Int(t[0]) else { return nil }
        return (pid, t[1...5].joined(separator: " "), t[6...].joined(separator: " "))
    }

    public struct ProcTarget: Equatable, Sendable {
        public let tty: String?
        public let terminal: TerminalKind
        public let appBundlePath: String?
        public let appPid: Int?
        public let multiplexed, pidPresent: Bool
        public init(tty: String?, terminal: TerminalKind, appBundlePath: String?, appPid: Int?, multiplexed: Bool, pidPresent: Bool) {
            (self.tty, self.terminal, self.appBundlePath, self.appPid, self.multiplexed, self.pidPresent) = (tty, terminal, appBundlePath, appPid, multiplexed, pidPresent)
        }
    }
    public static func resolveTarget(table: [Int: ProcRow], pid: Int) -> ProcTarget {
        let own = table[pid]
        var (multiplexed, terminal, appPid, appBundle, cursor) = (false, TerminalKind.unknown, Int?.none, String?.none, own?.ppid ?? 0)
        for _ in 0..<12 {
            guard let row = table[cursor] else { break }
            if isMultiplexer(comm: row.comm) { multiplexed = true }
            if let bundle = appBundlePath(fromExecPath: row.comm) {
                (appBundle, appPid, terminal) = (bundle, cursor, classifyTerminal(commPath: row.comm))
                break
            }
            if row.ppid <= 1 { break }
            cursor = row.ppid
        }
        return ProcTarget(tty: own?.tty, terminal: terminal, appBundlePath: appBundle, appPid: appPid, multiplexed: multiplexed, pidPresent: own != nil)
    }

    public static func resolveCodexTarget(table: [Int: ProcRow], pid: Int) -> (procTarget: ProcTarget, isDesktopApp: Bool) {
        let pt = resolveTarget(table: table, pid: pid)
        if let bundle = pt.appBundlePath, isCodexDesktopApp(pathOrBundleId: bundle) {
            return (ProcTarget(tty: nil, terminal: .unknown, appBundlePath: bundle, appPid: pt.appPid, multiplexed: false, pidPresent: pt.pidPresent), true)
        }
        if pt.terminal == .unknown,
           !pt.multiplexed,
           let own = table[pid],
           devTTY(own.tty) == nil,
           let ownBundle = appBundlePath(fromExecPath: own.comm),
           isCodexDesktopApp(pathOrBundleId: ownBundle) {
            var guiPid: Int?
            var cursor = own.ppid
            for _ in 0..<12 {
                guard let row = table[cursor] else { break }
                if !row.comm.contains(".app/Contents/Frameworks/"),
                   let b = appBundlePath(fromExecPath: row.comm),
                   b.caseInsensitiveCompare(ownBundle) == .orderedSame {
                    guiPid = cursor
                    break
                }
                if row.ppid <= 1 { break }
                cursor = row.ppid
            }
            let isEmbeddedCLI = own.comm.lowercased().contains("/codex-cli/")
            if guiPid != nil || (!isEmbeddedCLI && own.ppid <= 1) {
                return (ProcTarget(tty: nil, terminal: .unknown, appBundlePath: ownBundle, appPid: guiPid, multiplexed: false, pidPresent: true), true)
            }
        }
        return (pt, false)
    }

    // MARK: - Pure Codex Live Session Head/Tail Parser

    struct CodexLiveTitleCache: Equatable, Sendable {
        private var titles = BoundedLRUState<String, String>(maxEntries: 512)

        mutating func resolve(sessionId: String, parsedTitle: String?) -> String? {
            if let cached = titles.get(sessionId) { return cached }
            guard let title = CoreKit.nonEmpty(parsedTitle), !SessionLogic.isCodexBoilerplatePrompt(title) else { return nil }
            titles.set(title, for: sessionId)
            return title
        }
    }

    public struct CodexLiveSessionSummary: Equatable, Sendable {
        public let sessionId: String?
        public let cwd: String?
        public let model: String?
        public let rawStatus: SessionStatus
        public let waitingFor: String?
        public let waitingToolName: String?
        public let title: String?
        public let instruction: String?
        public let contextUsedTokens: Int?
        public let contextWindowTokens: Int?
        public let cacheHitRatio: Double?
        public let lastActivityAt: Double?
        public let lastModelResponseAt: Double?
        public let recentOutputSamples: [OutputTokenSample]
        public let liveActivity: String?
        public let hasError: Bool
        public let faultReason: String?

        public init(
            sessionId: String? = nil, cwd: String? = nil, model: String? = nil,
            rawStatus: SessionStatus = .idle, waitingFor: String? = nil, waitingToolName: String? = nil,
            title: String? = nil, instruction: String? = nil,
            contextUsedTokens: Int? = nil, contextWindowTokens: Int? = nil, cacheHitRatio: Double? = nil,
            lastActivityAt: Double? = nil, lastModelResponseAt: Double? = nil, recentOutputSamples: [OutputTokenSample] = [],
            liveActivity: String? = nil, hasError: Bool = false, faultReason: String? = nil
        ) {
            self.sessionId = CoreKit.nonEmpty(sessionId)
            self.cwd = CoreKit.nonEmpty(cwd)
            self.model = CoreKit.nonEmpty(model)
            self.rawStatus = rawStatus
            self.waitingFor = CoreKit.nonEmpty(waitingFor)
            self.waitingToolName = CoreKit.nonEmpty(waitingToolName)
            self.title = CoreKit.nonEmpty(title)
            self.instruction = CoreKit.nonEmpty(instruction)
            self.contextUsedTokens = contextUsedTokens.flatMap { $0 > 0 ? $0 : nil }
            self.contextWindowTokens = contextWindowTokens.flatMap { $0 > 0 ? $0 : nil }
            self.cacheHitRatio = cacheHitRatio.flatMap { $0.isFinite ? CoreKit.clamp01($0) : nil }
            self.lastModelResponseAt = lastModelResponseAt.flatMap { $0.isFinite && $0 > SessionLogic.validEpochFloor ? $0 : nil }
            self.lastActivityAt = lastActivityAt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            self.recentOutputSamples = recentOutputSamples
            self.liveActivity = CoreKit.nonEmpty(liveActivity)
            self.hasError = hasError
            self.faultReason = CoreKit.nonEmpty(faultReason)
        }

        public func resolvedStatus(
            fileMtime: Double?,
            now: Double,
            busyRecencySeconds: Double = 180.0,
            waitingRecencySeconds: Double = 3600.0,
            isDelegatedLiveProcess: Bool = false,
            manifestLastEventAt: Double? = nil
        ) -> (status: SessionStatus, waitingFor: String?, waitingToolName: String?, isStalled: Bool) {
            let bestTs: Double? = [fileMtime, lastActivityAt, manifestLastEventAt].compactMap { t -> Double? in
                guard let t, t.isFinite, t > SessionLogic.validEpochFloor else { return nil }
                return t
            }.max()
            let age = bestTs.map { now - $0 }
            switch rawStatus {
            case .waiting:
                if let age, age > waitingRecencySeconds { return (.idle, nil, nil, false) }
                return (.waiting, waitingFor ?? "input needed", waitingToolName, false)
            case .busy:
                let fresh = age.map { $0 >= -5.0 && $0 < busyRecencySeconds } ?? true
                if fresh { return (.busy, nil, nil, false) }
                if isDelegatedLiveProcess { return (.busy, nil, nil, true) }
                return (.idle, nil, nil, false)
            case .idle, .shell, .unknown:
                return (.idle, nil, nil, false)
            }
        }
    }

    // MARK: - Delegation Manifest Parsing, Live Activity Formatting & Reconciliation

    public static func parseManifestSource(_ raw: String?, default fallback: AgentSource) -> ParsedManifestSource {
        guard let raw else { return .defaulted(fallback) }
        let trimmed = CoreKit.trim(raw)
        guard !trimmed.isEmpty else { return .unknown("") }
        switch trimmed.lowercased() {
        case "antigravity", "agy": return .known(.antigravity)
        case "codex", "cdx": return .known(.codex)
        case "claude", "claudecode", "claude_code", "claude-code", "cc": return .known(.claudeCode)
        default: return .unknown(trimmed)
        }
    }

    /// Reserved prefix for synthetic delegation session IDs (uses ASCII Unit Separator `\u{001F}`
    /// which real conversation/thread IDs can never contain, preventing live/synthetic collisions).
    public static let syntheticSessionIdPrefix = "__agy_synth__\u{001F}"

    /// Temporary synthetic process/job identifiers synthesized before a real thread ID exists;
    /// MUST NEVER be passed to `codex resume` or treated as a verified thread ID.
    public static func isSyntheticTemporarySessionId(_ raw: String) -> Bool {
        raw.hasPrefix(syntheticSessionIdPrefix)
            || raw.hasPrefix("codex-job-")
            || raw.hasPrefix("codex-proc-")
            || raw.hasPrefix("cc-proc-")
            || raw.hasPrefix("proc-")
    }

    public static func makeSyntheticDelegationSessionId(
        source: AgentSource,
        jobId: String,
        avoiding existingKeys: Set<SessionKey>
    ) -> String {
        let base = "\(syntheticSessionIdPrefix)\(source.rawValue)\u{001F}\(jobId)"
        if !existingKeys.contains(SessionKey(source: source, rawId: base)) {
            return base
        }
        var n = 2
        while existingKeys.contains(SessionKey(source: source, rawId: "\(base)#\(n)")) {
            n += 1
        }
        return "\(base)#\(n)"
    }

    /// Strict shell-safe identifier predicate for CLI arguments (jobId, threadId):
    /// ASCII-only, starts with `[A-Za-z0-9]` (blocks leading `-` CLI flag injection),
    /// contains only `[A-Za-z0-9._:-]` (blocks all shell metacharacters & whitespace), and no `..`.
    public static func isSafeShellToken(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.utf8.count <= 256, !raw.contains("..") else { return false }
        let scalars = raw.unicodeScalars
        guard let first = scalars.first else { return false }
        let firstVal = first.value
        let isFirstAlnum = (firstVal >= 0x30 && firstVal <= 0x39)
            || (firstVal >= 0x41 && firstVal <= 0x5A)
            || (firstVal >= 0x61 && firstVal <= 0x7A)
        guard isFirstAlnum else { return false }
        for s in scalars {
            let v = s.value
            let ok = (v >= 0x30 && v <= 0x39)
                || (v >= 0x41 && v <= 0x5A)
                || (v >= 0x61 && v <= 0x7A)
                || v == 0x2E || v == 0x5F || v == 0x3A || v == 0x2D
            if !ok { return false }
        }
        return true
    }

    /// Stricter `agy2codex` / `delegate-codex` jobId contract (<= 128 UTF-8 bytes and no `:` separator).
    public static func isSafeAgy2CodexJobId(_ raw: String) -> Bool {
        isSafeShellToken(raw) && raw.utf8.count <= 128 && !raw.contains(":")
    }

    /// Strict security allowlist of lock-aware delegation harnesses permitted to emit
    /// `<harness> takeover <jobId>` prefixes. Unknown or omitted harnesses fall back to
    /// universal native resume commands (e.g. `codex resume ...`) and never interpolate
    /// untrusted binary names from disk JSON.
    public static let supportedTakeoverHarnesses: Set<String> = ["agy2codex", "delegate-codex"]

    private static func extractVerifiedCodexThreadId(
        explicitThreadId: String?,
        matchedThreadId: String?,
        manifestTakeoverCommand: String?,
        childSource: AgentSource
    ) -> (tid: String?, invalidExplicit: Bool) {
        if let explicit = CoreKit.nonEmpty(explicitThreadId) {
            guard isSafeShellToken(explicit), !isSyntheticTemporarySessionId(explicit) else {
                return (nil, true)
            }
            return (explicit, false)
        }
        if let matched = CoreKit.nonEmpty(matchedThreadId),
           isSafeShellToken(matched),
           !isSyntheticTemporarySessionId(matched) {
            return (matched, false)
        }
        guard childSource == .codex,
              let raw = CoreKit.nonEmpty(manifestTakeoverCommand),
              !raw.contains("\n"), !raw.contains("\r"),
              !raw.contains(";"), !raw.contains("&"), !raw.contains("|"),
              !raw.contains("$"), !raw.contains("`"), !raw.contains("("),
              !raw.contains(")"), !raw.contains("'"), !raw.contains("\""),
              !raw.contains("<"), !raw.contains(">"), !raw.contains("\\") else {
            return (nil, false)
        }
        let tokens = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if tokens.count >= 3, tokens[0] == "codex", tokens[1] == "resume" {
            let middleFlags = tokens.dropFirst(2).dropLast()
            let allowedFlags: Set<String> = ["--all", "--include-non-interactive"]
            if middleFlags.allSatisfy({ allowedFlags.contains($0) }),
               let candidate = tokens.last,
               isSafeShellToken(candidate),
               !isSyntheticTemporarySessionId(candidate) {
                return (candidate, false)
            }
        }
        return (nil, false)
    }

    public static func buildFullTakeoverCommand(
        jobId: String,
        childThreadId: String?,
        manifestTakeoverCommand: String? = nil,
        harness: String? = nil,
        childSource: AgentSource = .codex
    ) -> String? {
        guard let cleanJob = CoreKit.nonEmpty(jobId), isSafeShellToken(cleanJob) else { return nil }
        let extracted = extractVerifiedCodexThreadId(
            explicitThreadId: childThreadId,
            matchedThreadId: nil,
            manifestTakeoverCommand: manifestTakeoverCommand,
            childSource: childSource
        )
        guard !extracted.invalidExplicit else { return nil }
        let allowedHarness = CoreKit.nonEmpty(harness).map { $0.lowercased() }.flatMap {
            supportedTakeoverHarnesses.contains($0) ? $0 : nil
        }
        if let cleanHarness = allowedHarness {
            guard isSafeAgy2CodexJobId(cleanJob) else { return nil }
            if childSource == .codex, let tid = extracted.tid {
                return "\(cleanHarness) takeover \(cleanJob) && codex resume --all --include-non-interactive \(tid)"
            }
            return "\(cleanHarness) takeover \(cleanJob)"
        }
        if childSource == .codex, let tid = extracted.tid {
            return "codex resume --all --include-non-interactive \(tid)"
        }
        return nil
    }

    /// Resolves typed Stage 2 action capability and optional secondary handoff-only command for a delegation item.
    /// Never disguises stop-only handoff as full resume while `.starting`, never falls back to raw `takeoverCommand`
    /// when explicit `childThreadId` is invalid, and enforces strict `agy2codex` jobId rules (`<= 128` bytes, no `:`).
    public static func resolveDelegationActionCapability(
        jobId: String,
        explicitThreadId: String?,
        matchedThreadId: String? = nil,
        manifestTakeoverCommand: String? = nil,
        harness: String? = nil,
        childSource: AgentSource?,
        state: DelegationState,
        hasLiveParent: Bool
    ) -> (primary: DelegationActionCapability, handoffOnlyCommand: String?, verifiedThreadId: String?) {
        if state == .needParentInput {
            return (hasLiveParent ? .jumpParent : .none, nil, nil)
        }
        if state == .unknown || state == .done || state == .cancelled || state == .humanTakeover {
            return (.none, nil, nil)
        }
        guard let source = childSource,
              let cleanJob = CoreKit.nonEmpty(jobId),
              isSafeShellToken(cleanJob) else {
            return (.none, nil, nil)
        }
        let extracted = extractVerifiedCodexThreadId(
            explicitThreadId: explicitThreadId,
            matchedThreadId: matchedThreadId,
            manifestTakeoverCommand: manifestTakeoverCommand,
            childSource: source
        )
        guard !extracted.invalidExplicit else { return (.none, nil, nil) }
        let verifiedTid = (source == .codex) ? extracted.tid : nil

        let allowedHarness = CoreKit.nonEmpty(harness).map { $0.lowercased() }.flatMap {
            supportedTakeoverHarnesses.contains($0) ? $0 : nil
        }
        if let cleanHarness = allowedHarness {
            guard isSafeAgy2CodexJobId(cleanJob) else { return (.none, nil, verifiedTid) }
            let handoffCmd = "\(cleanHarness) takeover \(cleanJob)"
            if source == .codex, let tid = verifiedTid {
                let fullCmd = "\(handoffCmd) && codex resume --all --include-non-interactive \(tid)"
                return (.copyTakeover(command: fullCmd), handoffCmd, tid)
            }
            if source == .codex, state == .starting {
                return (.awaitingThread, handoffCmd, nil)
            }
            return (.copyHandoffOnly(command: handoffCmd), handoffCmd, nil)
        }

        if source == .codex {
            if let tid = verifiedTid {
                return (.copyResume(command: "codex resume --all --include-non-interactive \(tid)"), nil, tid)
            }
            if state == .starting {
                return (.awaitingThread, nil, nil)
            }
        }
        return (.none, nil, verifiedTid)
    }

    public static func redactWorkDirHint(_ rawPath: String?) -> String? {
        guard let raw = CoreKit.nonEmpty(rawPath) else { return nil }
        if let sanitized = ReplayLogic.sanitizeFilePath(raw) {
            return sanitized
        }
        let norm = canonicalComparePath(raw)
        let comps = norm.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !comps.isEmpty else { return nil }
        let c0 = comps[0].lowercased()
        if (c0 == "users" || c0 == "home") && comps.count >= 2 {
            let tail = comps.dropFirst(2)
            guard !tail.isEmpty else { return nil }
            let kept = Array(tail.suffix(2)).joined(separator: "/")
            return tail.count > 2 ? "…/\(kept)" : "~/\(kept)"
        }
        let kept = Array(comps.suffix(2)).joined(separator: "/")
        return comps.count > 2 ? "…/\(kept)" : kept
    }

    public static func buildWatchCommand(jobId: String, harness: String?) -> String? {
        guard harness == "agy2codex", isSafeAgy2CodexJobId(jobId) else { return nil }
        return "agy2codex watch " + jobId
    }

    public static func buildSteerCommand(jobId: String, harness: String?) -> String? {
        guard harness == "agy2codex", isSafeAgy2CodexJobId(jobId) else { return nil }
        return "agy2codex steer " + jobId + " --message \"\""
    }

    public static func buildCodexThreadDeepLink(threadId: String?) -> URL? {
        guard let id = threadId, (8...128).contains(id.utf8.count),
              !isSyntheticTemporarySessionId(id), !id.contains(".."),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 46 || $0 == 95 }) else { return nil }
        return URL(string: "codex://threads/\(id)")
    }

    public static func parseDelegationManifest(data: Data) -> DelegationManifestRecord? {
        parseDelegationManifestJSON(data)
    }

    /// Strict Delegation Manifest v1 file decoder enforcing `expectedFilename == "\(jobId).json"`
    /// so misnamed files in the delegations directory can never spoof another job's identity.
    public static func parseDelegationManifestJSON(_ data: Data, expectedFilename: String, manifestDir: String? = nil) -> DelegationManifestRecord? {
        guard expectedFilename.hasSuffix(".json"), !expectedFilename.hasPrefix(".") else { return nil }
        let stem = String(expectedFilename.dropLast(5))
        guard AGYLocator.isSafeConversationId(stem),
              let rec = decodeDelegationManifest(data, manifestDir: manifestDir),
              rec.jobId == stem else {
            return nil
        }
        return rec
    }

    public static func parseDelegationManifestJSON(_ data: Data) -> DelegationManifestRecord? {
        decodeDelegationManifest(data, manifestDir: nil)
    }

    private static func decodeDelegationManifest(_ data: Data, manifestDir: String?) -> DelegationManifestRecord? {
        guard let root = CoreKit.jsonDict(data),
              let jobId = CoreKit.nonEmptyStr(root, "jobId"),
              AGYLocator.isSafeConversationId(jobId) else { return nil }
        let schemaVersion: Int
        if let rawSchema = root["schemaVersion"] {
            guard let sv = parseStrictInt(rawSchema), sv > 0 else { return nil }
            schemaVersion = sv
        } else {
            schemaVersion = 1
        }
        func resolveSourceField(_ key: String, fallback: AgentSource) -> AgentSource? {
            if let rawVal = root[key], !(rawVal is NSNull) {
                guard let strVal = rawVal as? String else { return nil }
                return parseManifestSource(strVal, default: fallback).knownSource
            }
            return fallback
        }
        func resolveStrictOptionalIdentity(_ key: String) -> (presentAndValid: Bool, value: String?) {
            guard let rawVal = root[key], !(rawVal is NSNull) else {
                return (true, nil)
            }
            guard let strVal = rawVal as? String else {
                return (false, nil)
            }
            let trimmed = CoreKit.trim(strVal)
            guard !trimmed.isEmpty else {
                return (false, nil)
            }
            return (true, trimmed)
        }
        guard let parentSource = resolveSourceField("parentSource", fallback: .antigravity),
              let childSource = resolveSourceField("childSource", fallback: .codex) else {
            return nil
        }
        let parsedParentId = resolveStrictOptionalIdentity("parentConversationId")
        let parsedRootId = resolveStrictOptionalIdentity("rootConversationId")
        let parsedChildThreadId = resolveStrictOptionalIdentity("childThreadId")
        guard parsedParentId.presentAndValid,
              parsedRootId.presentAndValid,
              parsedChildThreadId.presentAndValid else {
            return nil
        }
        let round = max(1, parseStrictInt(root["round"]) ?? 1)
        let childPid = parseStrictInt(root["childPid"]).flatMap { $0 > 0 ? $0 : nil }
        let supervisorPid = parseStrictInt(root["supervisorPid"]).flatMap { $0 > 0 ? $0 : nil }
        let harness = CoreKit.nonEmptyStr(root, "harness").map { $0.lowercased() }.flatMap { isSafeShellToken($0) ? $0 : nil }
        let timings = (root["timings"] as? [String: Any]).map { values in
            DelegationTimings(
                spawnedAt: AppDate.parseISO8601(values["spawnedAt"] as? String),
                initializedAt: AppDate.parseISO8601(values["initializedAt"] as? String),
                threadReadyAt: AppDate.parseISO8601(values["threadReadyAt"] as? String),
                turnStartedAt: AppDate.parseISO8601(values["turnStartedAt"] as? String),
                firstEventAt: AppDate.parseISO8601(values["firstEventAt"] as? String),
                turnCompletedAt: AppDate.parseISO8601(values["turnCompletedAt"] as? String),
                finalizedAt: AppDate.parseISO8601(values["finalizedAt"] as? String)
            )
        }
        return DelegationManifestRecord(
            schemaVersion: schemaVersion,
            jobId: jobId,
            parentConversationId: parsedParentId.value,
            rootConversationId: parsedRootId.value,
            parentAppDataDir: CoreKit.nonEmptyStr(root, "parentAppDataDir"),
            parentSource: parentSource,
            childSource: childSource,
            childThreadId: root["childThreadId"] as? String,
            childPid: childPid,
            supervisorPid: supervisorPid,
            repoRoot: CoreKit.nonEmptyStr(root, "repoRoot"),
            workDir: CoreKit.nonEmptyStr(root, "workDir"),
            isWorktree: CoreKit.flag(root, "isWorktree") ?? false,
            baseCommit: CoreKit.nonEmptyStr(root, "baseCommit"),
            title: TranscriptParse.cleaned(CoreKit.str(root, "title")),
            model: CoreKit.nonEmptyStr(root, "model"),
            effort: CoreKit.nonEmptyStr(root, "effort"),
            mode: CoreKit.nonEmptyStr(root, "mode"),
            round: round,
            state: DelegationState(raw: CoreKit.str(root, "state")),
            lastTool: TranscriptParse.cleaned(CoreKit.str(root, "lastTool")),
            lastEventAt: CoreKit.nonEmptyStr(root, "lastEventAt").flatMap(AppDate.parseISO8601),
            startedAt: CoreKit.nonEmptyStr(root, "startedAt").flatMap(AppDate.parseISO8601),
            endedAt: CoreKit.nonEmptyStr(root, "endedAt").flatMap(AppDate.parseISO8601),
            errorSummary: TranscriptParse.cleaned(CoreKit.str(root, "errorSummary")),
            takeoverCommand: CoreKit.nonEmptyStr(root, "takeoverCommand"),
            harness: harness,
            backend: CoreKit.nonEmptyStr(root, "backend"),
            phase: CoreKit.nonEmptyStr(root, "phase"),
            activeTurnId: CoreKit.nonEmptyStr(root, "activeTurnId"),
            controlSocketPath: CoreKit.nonEmptyStr(root, "controlSocketPath"),
            managedWorktree: CoreKit.flag(root, "managedWorktree") ?? false,
            jobDir: CoreKit.nonEmptyStr(root, "jobDir"),
            timings: timings,
            manifestDir: manifestDir
        )
    }

    public static func unwrapShellCommand(_ raw: String) -> String {
        let s = CoreKit.trim(raw)
        guard !s.isEmpty else { return "" }
        let parts = s.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
        if parts.count == 3 {
            let binBase = (String(parts[0]) as NSString).lastPathComponent.lowercased()
            let flag = String(parts[1])
            let isShell = (binBase == "sh" || binBase == "zsh" || binBase == "bash" || binBase == "dash" || binBase == "ash")
            let isCmdFlag = flag.hasPrefix("-") && flag.hasSuffix("c") && flag.count >= 2 && flag.dropFirst().allSatisfy(\.isLetter)
            if isShell && isCmdFlag {
                var rest = CoreKit.trim(String(parts[2]))
                if rest.count >= 2, (rest.first == "\"" && rest.last == "\"") || (rest.first == "'" && rest.last == "'") {
                    rest = CoreKit.trim(String(rest.dropFirst().dropLast()))
                }
                return rest
            }
        }
        return s
    }

    private static func truncateActivity(_ raw: String, maxLen: Int = 44) -> String {
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard collapsed.count > maxLen, maxLen >= 4 else { return collapsed }
        return String(collapsed.prefix(maxLen - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func extractCommandFromJSExecInput(_ rawInput: String) -> String? {
        for marker in ["cmd:\"", "cmd: \"", "command:\"", "command: \"", "const cmd=\"", "const cmd = \""] {
            guard let range = rawInput.range(of: marker) else { continue }
            var out = ""
            var escaped = false
            for ch in rawInput[range.upperBound...] {
                if escaped {
                    if ch == "n" || ch == "r" || ch == "t" { out.append(" ") } else { out.append(ch) }
                    escaped = false
                    continue
                }
                if ch == "\\" { escaped = true; continue }
                if ch == "\"" { break }
                out.append(ch)
                if out.count >= 120 { break }
            }
            if let cleaned = CoreKit.nonEmpty(out) { return cleaned }
        }
        return nil
    }

    private static func extractFileFromApplyPatch(_ rawInput: String) -> String? {
        let prefixes = ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "+++ b/"]
        for rawLine in rawInput.split(whereSeparator: \.isNewline) {
            let line = CoreKit.trim(String(rawLine))
            for pref in prefixes where line.hasPrefix(pref) {
                let path = CoreKit.trim(String(line.dropFirst(pref.count)))
                if !path.isEmpty { return path }
            }
        }
        return nil
    }

    private static func containsUnsafeActivityPayload(_ s: String) -> Bool {
        let low = s.lowercased()
        if low.contains("/users/") || low.contains("/home/") || low.contains("/private/") || low.contains("/var/")
            || low.contains("/opt/") || low.contains("/volumes/") || low.contains("~/") || low.contains("://")
            || low.contains("=") || low.contains("?") || low.contains("..") {
            return true
        }
        return false
    }

    private static let sensitiveActivityPathComponents: Set<String> = [
        ".ssh", ".aws", ".gnupg", ".kube", ".docker", ".gemini", ".codex", ".claude",
        "keychains", "credentials", "secrets", "secret", "private",
    ]

    private static func isSensitiveActivityPath(_ rawPath: String, basename base: String) -> Bool {
        let lowBase = base.lowercased()
        if lowBase == ".env" || lowBase.hasPrefix(".env.") || lowBase == ".netrc" || lowBase == ".npmrc"
            || lowBase == "id_rsa" || lowBase == "id_ed25519" || lowBase == "id_ecdsa" || lowBase == "id_dsa"
            || lowBase.hasSuffix(".pem") || lowBase.hasSuffix(".key") || lowBase.hasSuffix(".p12") || lowBase.hasSuffix(".pfx")
            || lowBase.contains("credential") || lowBase.contains("secret") || lowBase.contains("token") {
            return true
        }
        let comps = rawPath.split(separator: "/").map { String($0).lowercased() }
        for c in comps {
            if sensitiveActivityPathComponents.contains(c) { return true }
        }
        return false
    }

    private static func safeActivityFileName(_ rawPath: String) -> String? {
        guard let sanitized = ReplayLogic.sanitizeFilePath(rawPath) else { return nil }
        let base = basename(sanitized)
        guard !base.isEmpty, base != "/", base != "~", !base.contains(".."),
              !isSensitiveActivityPath(rawPath, basename: base) else { return nil }
        return truncateActivity(base, maxLen: 32)
    }

    private static func safeActivityToken(_ raw: String, maxLen: Int = 32) -> String? {
        let trimmed = CoreKit.trim(raw)
        guard !trimmed.isEmpty, !containsUnsafeActivityPayload(trimmed) else { return nil }
        let cleaned = ReplayLogic.sanitizeSessionTitle(trimmed)
        guard !cleaned.isEmpty, !containsUnsafeActivityPayload(cleaned) else { return nil }
        return truncateActivity(cleaned, maxLen: maxLen)
    }

    public static func formatLiveActivity(
        toolName: String,
        arguments: [String: Any]? = nil,
        rawInput: String? = nil
    ) -> String? {
        let trimmedName = CoreKit.trim(toolName)
        guard !trimmedName.isEmpty else { return nil }
        let bareName = trimmedName.hasPrefix("default_api:") ? String(trimmedName.dropFirst(12)) : trimmedName
        let low = bareName.lowercased()
        if low == "swarm_wait" || low == "update_steps" { return nil }

        // 1. Shell / Command execution
        if low == "run_command" || low == "exec" || low == "exec_command"
            || low == "shell" || low == "shell_command" || low == "bash" {
            var rawCmd: String? = CoreKit.nonEmptyStr(arguments, "CommandLine", "command_line", "cmd", "command")
            if rawCmd == nil, let arr = arguments?["command"] as? [String], !arr.isEmpty {
                rawCmd = arr.joined(separator: " ")
            }
            if rawCmd == nil, let raw = rawInput {
                rawCmd = extractCommandFromJSExecInput(raw)
            }
            if let cmd = rawCmd {
                let unwrapped = unwrapShellCommand(cmd)
                if let safeCmd = ReplayLogic.sanitizeCommandHead(unwrapped) {
                    return truncateActivity("Run \(safeCmd)")
                }
                return "Run command"
            }
            if let summary = CoreKit.nonEmptyStr(arguments, "toolSummary"),
               let safeSummary = safeActivityToken(summary, maxLen: 36) {
                return safeSummary
            }
            return "Run command"
        }

        // 2. File Edit / Write / Patch
        if low == "edit_file" || low == "write_file" || low == "write_to_file"
            || low == "replace_file_content" || low == "multi_replace_file_content"
            || low == "apply_patch" || low == "edit" || low == "write" || low == "notebook_edit" {
            let rawPath = CoreKit.nonEmptyStr(arguments, "Path", "TargetFile", "file_path", "path", "target_file", "notebook_path")
                ?? rawInput.flatMap(extractFileFromApplyPatch)
            if let path = rawPath, let file = safeActivityFileName(path) {
                return truncateActivity("Edit \(file)")
            }
            return "Edit file"
        }

        // 3. File Read / View / List
        if low == "read_file" || low == "view_file" || low == "view_file_outline"
            || low == "view_code_item" || low == "list_dir" || low == "read" {
            if let path = CoreKit.nonEmptyStr(arguments, "Path", "AbsolutePath", "DirectoryPath", "file_path", "path"),
               let file = safeActivityFileName(path) {
                return truncateActivity("Read \(file)")
            }
            return "Read file"
        }

        // 4. Search / Grep / Web
        if low == "grep_search" || low == "find_by_name" || low == "search_web" || low == "web_search" || low == "grep" || low == "glob" {
            if let q = CoreKit.nonEmptyStr(arguments, "Query", "query", "Pattern", "pattern"),
               let cleanQ = safeActivityToken(q, maxLen: 32) {
                return truncateActivity("Search \(cleanQ)")
            }
            return "Search"
        }

        // 5. Generic tool fallback
        let pretty = bareName.replacingOccurrences(of: "_", with: " ")
        return safeActivityToken(pretty, maxLen: 36)
    }

    public static func formatLiveActivityFromManifestTool(_ rawTool: String?) -> String? {
        guard let raw = TranscriptParse.cleaned(rawTool) else { return nil }
        let low = raw.lowercased()
        if low == "thinking" || low.hasPrefix("thinking:") { return "Thinking…" }
        if low == "planning" { return "Planning" }
        if low.hasPrefix("cmd:") {
            let rest = CoreKit.trim(String(raw.dropFirst(4)))
            let unwrapped = unwrapShellCommand(rest)
            if let safe = ReplayLogic.sanitizeCommandHead(unwrapped) { return truncateActivity("Run \(safe)") }
            return "Run command"
        }
        if low.hasPrefix("edit:") {
            let rest = CoreKit.trim(String(raw.dropFirst(5)))
            if let file = safeActivityFileName(rest) { return truncateActivity("Edit \(file)") }
            return "Edit file"
        }
        if low.hasPrefix("read:") {
            let rest = CoreKit.trim(String(raw.dropFirst(5)))
            if let file = safeActivityFileName(rest) { return truncateActivity("Read \(file)") }
            return "Read file"
        }
        if low.hasPrefix("mcp:") {
            let rest = CoreKit.trim(String(raw.dropFirst(4)))
            if let safe = safeActivityToken(rest, maxLen: 32), isSafeShellToken(safe) {
                return truncateActivity("MCP \(safe)")
            }
            return "MCP tool"
        }
        if low == "search" { return "Search" }
        if low.hasPrefix("search:") {
            let rest = CoreKit.trim(String(raw.dropFirst(7)))
            if let safe = safeActivityToken(rest, maxLen: 32) { return truncateActivity("Search \(safe)") }
            return "Search"
        }
        if low == "collab" { return "Collab" }
        if low.hasPrefix("collab:") {
            let rest = CoreKit.trim(String(raw.dropFirst(7)))
            if let safe = safeActivityToken(rest, maxLen: 32) { return truncateActivity("Collab \(safe)") }
            return "Collab"
        }
        if low.hasPrefix("error:") {
            let rest = CoreKit.trim(String(raw.dropFirst(6)))
            guard !rest.isEmpty, !containsUnsafeActivityPayload(rest) else { return "Error" }
            if let redacted = ConversationDBStepDecoder.redactFaultReason(rest),
               !containsUnsafeActivityPayload(redacted) {
                return truncateActivity("Err \(redacted)")
            }
            return "Error"
        }
        return safeActivityToken(raw, maxLen: 36)
    }

    public static func isDelegatedProcessStalled(
        lastHeartbeatAt: Double?,
        now: Double,
        stallThresholdSeconds: Double = 180.0
    ) -> Bool {
        guard let ts = lastHeartbeatAt, ts.isFinite, now.isFinite, ts > validEpochFloor else { return false }
        return (now - ts) > stallThresholdSeconds
    }

    public static func resolveDelegationParentId(
        for manifest: DelegationManifestRecord,
        liveParentIds: Set<String>
    ) -> String? {
        guard manifest.parentSource == .antigravity else { return nil }
        if let pid = manifest.parentConversationId, liveParentIds.contains(pid) { return pid }
        if let rid = manifest.rootConversationId, liveParentIds.contains(rid) { return rid }
        return nil
    }

    public static func resolveDelegationParentKey(
        for manifest: DelegationManifestRecord,
        liveParentKeys: Set<SessionKey>
    ) -> SessionKey? {
        guard manifest.parentSource == .antigravity else { return nil }
        if let pid = manifest.parentConversationId {
            let key = SessionKey(source: .antigravity, rawId: pid)
            if liveParentKeys.contains(key) { return key }
        }
        if let rid = manifest.rootConversationId {
            let key = SessionKey(source: .antigravity, rawId: rid)
            if liveParentKeys.contains(key) { return key }
        }
        return nil
    }

    public static func isManifestLiveActive(
        _ manifest: DelegationManifestRecord,
        alivePids: Set<Int>,
        now: Double,
        startupGraceSeconds: Double = 10.0
    ) -> Bool {
        guard manifest.state.isActive else { return false }
        if let cp = manifest.childPid, alivePids.contains(cp) { return true }
        if let sp = manifest.supervisorPid, alivePids.contains(sp) { return true }
        if manifest.state == .starting, manifest.childPid == nil, manifest.supervisorPid == nil,
           let ref = manifest.lastEventAtEpoch ?? manifest.startedAtEpoch, ref.isFinite, now.isFinite,
           (now - ref) >= -5.0, (now - ref) <= startupGraceSeconds {
            return true
        }
        return false
    }

    public static func isFoldedDelegatedChild(_ session: SessionInfo, visibleSessionKeys: Set<SessionKey>) -> Bool {
        guard session.delegationJobId != nil,
              let parentKey = session.parentSessionKey,
              parentKey != session.sessionKey else { return false }
        return visibleSessionKeys.contains(parentKey)
    }

    public static func isFoldedDelegatedChild(_ session: SessionInfo, visibleSessionIds: Set<String>) -> Bool {
        guard let parentId = CoreKit.nonEmpty(session.parentSessionId),
              (session.source != .antigravity || parentId != session.sessionId),
              session.delegationJobId != nil else { return false }
        return visibleSessionIds.contains(parentId)
    }

    public static func topLevelSessions(_ sessions: [SessionInfo]) -> [SessionInfo] {
        let liveKeys = Set(sessions.map(\.sessionKey))
        var parentByKey: [SessionKey: SessionKey] = [:]
        for s in sessions where isFoldedDelegatedChild(s, visibleSessionKeys: liveKeys) {
            if let pk = s.parentSessionKey {
                parentByKey[s.sessionKey] = pk
            }
        }
        return sessions.filter { s in
            let sk = s.sessionKey
            guard let pk = parentByKey[sk] else { return true }
            // Never fold a node participating in a cycle or whose parent is itself folded (multi-hop).
            if hasParentCycle(startingAt: sk, parentByKey: parentByKey) { return true }
            if parentByKey[pk] != nil { return true }
            return false
        }
    }

    /// Returns true if a radar hover ID matches a top-level SessionRow directly or via one of its folded delegated children.
    public static func matchesRadarHover(
        hoveredId: String?,
        forRow session: SessionInfo,
        allSessions: [SessionInfo]
    ) -> Bool {
        guard let hid = hoveredId, !hid.isEmpty else { return false }
        if hid == session.sessionId { return true }
        if session.delegatedChildSummary?.primaryChildSessionId == hid { return true }
        if let hovered = allSessions.first(where: { $0.sessionId == hid }),
           hovered.isDelegatedChild,
           hovered.parentSessionKey == session.sessionKey {
            return true
        }
        return false
    }

    /// Normalizes macOS `/private/tmp` <-> `/tmp` and `/private/var` <-> `/var` symlink prefixes for cwd equality comparison.
    public static func canonicalComparePath(_ path: String) -> String {
        var s = CoreKit.trim(path)
        while s.count > 1 && s.hasSuffix("/") { s.removeLast() }
        if s == "/private/tmp" { return "/tmp" }
        if s.hasPrefix("/private/tmp/") { return "/tmp/" + s.dropFirst("/private/tmp/".count) }
        if s == "/private/var" { return "/var" }
        if s.hasPrefix("/private/var/") { return "/var/" + s.dropFirst("/private/var/".count) }
        return s
    }

    private static func resolvedDelegatedCwd(
        rawChildCwd: String,
        parentCwd: String?,
        isWorktree: Bool
    ) -> String {
        guard !rawChildCwd.isEmpty else { return parentCwd ?? "" }
        guard !isWorktree, let pCwd = parentCwd, !pCwd.isEmpty else { return rawChildCwd }
        if canonicalComparePath(rawChildCwd) == canonicalComparePath(pCwd) {
            return pCwd
        }
        return rawChildCwd
    }

    struct JobSourceKey: Hashable {
        let childSource: AgentSource
        let jobId: String
    }

    /// Pick one version of each `(childSource, jobId)` before filtering for liveness. A later round
    /// supersedes all earlier rounds, even if an old process still has an open FD.
    /// Source-qualified thread claims prevent cross-source same-ID collisions, and
    /// deterministic tie-breaking ensures directory enumeration order never changes selection.
    static func latestDelegations(_ manifests: [DelegationManifestRecord]) -> [DelegationManifestRecord] {
        func timestamp(_ m: DelegationManifestRecord) -> Double {
            m.endedAtEpoch ?? m.lastEventAtEpoch ?? m.startedAtEpoch ?? 0
        }
        func precedence(_ m: DelegationManifestRecord) -> Int {
            if m.state.needsParentInput { return 1 }
            return m.state.isTerminal ? 2 : 0
        }
        func deterministicTie(_ m: DelegationManifestRecord) -> String {
            "\(m.childSource.rawValue)\u{001F}\(m.state.rawValue)\u{001F}\(m.childThreadId ?? "")\u{001F}\(m.childPid ?? 0)\u{001F}\(m.supervisorPid ?? 0)\u{001F}\(m.lastTool ?? "")\u{001F}\(m.title ?? "")\u{001F}\(m.errorSummary ?? "")"
        }
        // 1. Find the highest round per `(childSource, jobId)` FIRST so a conflicting highest round
        //    can NEVER resurrect an older superseded round (R2 P1-6: R2 conflict must not revive R1!).
        var maxRoundByJob: [JobSourceKey: Int] = [:]
        for m in manifests {
            let jk = JobSourceKey(childSource: m.childSource, jobId: m.jobId)
            if let cur = maxRoundByJob[jk] {
                if m.round > cur { maxRoundByJob[jk] = m.round }
            } else {
                maxRoundByJob[jk] = m.round
            }
        }
        // 2. Reject same-job highest-round ownership conflicts across BOTH `parentConversationId` and
        //    pure `rootConversationId` (rejecting the entire job without falling back to R1).
        struct OwnerIdentity: Hashable {
            let parentSource: AgentSource
            let ownerId: String
        }
        var effectiveOwnersByJob: [JobSourceKey: Set<OwnerIdentity>] = [:]
        var rootsByJob: [JobSourceKey: Set<OwnerIdentity>] = [:]
        for m in manifests {
            let jk = JobSourceKey(childSource: m.childSource, jobId: m.jobId)
            guard m.round == maxRoundByJob[jk] else { continue }
            if let effOwner = m.parentConversationId ?? m.rootConversationId {
                effectiveOwnersByJob[jk, default: []].insert(OwnerIdentity(parentSource: m.parentSource, ownerId: effOwner))
            }
            if let rid = m.rootConversationId {
                rootsByJob[jk, default: []].insert(OwnerIdentity(parentSource: m.parentSource, ownerId: rid))
            }
        }
        var conflictedJobs = Set<JobSourceKey>()
        for (jk, owners) in effectiveOwnersByJob where owners.count > 1 {
            conflictedJobs.insert(jk)
        }
        for (jk, roots) in rootsByJob where roots.count > 1 {
            conflictedJobs.insert(jk)
        }

        var byJob: [JobSourceKey: DelegationManifestRecord] = [:]
        for m in manifests {
            let jk = JobSourceKey(childSource: m.childSource, jobId: m.jobId)
            guard !conflictedJobs.contains(jk), m.round == maxRoundByJob[jk] else { continue }
            if let old = byJob[jk] {
                let lhs = (m.round, timestamp(m), precedence(m))
                let rhs = (old.round, timestamp(old), precedence(old))
                if lhs < rhs { continue }
                if lhs == rhs && deterministicTie(m) <= deterministicTie(old) { continue }
            }
            byJob[jk] = m
        }
        var claimedThreads = Set<SessionKey>()
        return byJob.values.sorted { a, b in
            let ta = timestamp(a), tb = timestamp(b)
            if ta != tb { return ta > tb }
            if a.round != b.round { return a.round > b.round }
            if a.jobId != b.jobId { return a.jobId < b.jobId }
            return a.childSource.rawValue < b.childSource.rawValue
        }.filter { m in
            guard let tid = m.childThreadId else { return true }
            return claimedThreads.insert(SessionKey(source: m.childSource, rawId: tid)).inserted
        }
    }

    /// Match only original observations. Synthetic children and manifest timestamps
    /// are never evidence for a PID match. Reserve explicit threads across all jobs
    /// and enforce unique child ownership per SessionKey.
    static func delegationBindings(
        sessions: [SessionInfo], latest: [DelegationManifestRecord]
    ) -> [JobSourceKey: Int] {
        var matches: [JobSourceKey: Int] = [:]
        var reservedIndices = Set<Int>()
        var reservedKeys = Set<SessionKey>()
        for m in latest {
            guard let tid = m.childThreadId else { continue }
            let targetKey = SessionKey(source: m.childSource, rawId: tid)
            guard let idx = sessions.indices.first(where: { !reservedIndices.contains($0) && sessions[$0].sessionKey == targetKey }) else { continue }
            guard reservedKeys.insert(targetKey).inserted else { continue }
            reservedIndices.insert(idx)
            matches[JobSourceKey(childSource: m.childSource, jobId: m.jobId)] = idx
        }
        for m in latest where m.childThreadId == nil {
            guard let pid = m.childPid, let start = m.startedAtEpoch, start.isFinite, start > 0 else { continue }
            let candidates = sessions.indices.filter { idx in
                let s = sessions[idx]
                guard s.source == m.childSource, s.pid == pid, let ms = s.startedAt, ms > 0 else { return false }
                return abs(ms / 1000 - start) <= 30
            }
            guard candidates.count == 1, let idx = candidates.first else { continue }
            let key = sessions[idx].sessionKey
            guard !reservedIndices.contains(idx), reservedKeys.insert(key).inserted else { continue }
            reservedIndices.insert(idx)
            matches[JobSourceKey(childSource: m.childSource, jobId: m.jobId)] = idx
        }
        return matches
    }

    private static func displayOrderDelegations(_ a: DelegationItem, _ b: DelegationItem) -> Bool {
        if a.urgency != b.urgency { return a.urgency > b.urgency }
        let as0 = a.startedAt ?? Double.greatestFiniteMagnitude
        let bs0 = b.startedAt ?? Double.greatestFiniteMagnitude
        if as0 != bs0 { return as0 < bs0 }
        if a.key.jobId != b.key.jobId { return a.key.jobId < b.key.jobId }
        if a.key.childSource.rawValue != b.key.childSource.rawValue { return a.key.childSource.rawValue < b.key.childSource.rawValue }
        return a.key.round < b.key.round
    }

    /// Pure Stage 2 per-delegation reconciliation producing both reconciled `[SessionInfo]`
    /// and complete per-job `DelegationItem` records (including exited `need_parent_input`,
    /// preserving original parent activities/wait reasons, excluding draining teardown from
    /// actionable lists, and enforcing source-qualified identity & authorization).
    public static func reconcileDelegationsDetailed(
        sessions: [SessionInfo],
        manifests: [DelegationManifestRecord],
        alivePids: Set<Int>,
        authorizedOrphanSources: Set<AgentSource>,
        now: Double,
        stallThresholdSeconds: Double = 180.0,
        recentFaultWindowSeconds: Double = 120.0
    ) -> DelegationResolution {
        var originalParentStates: [SessionKey: OriginalParentState] = [:]
        var originalParentActivities: [SessionKey: String] = [:]
        var originalParentWaitReasons: [SessionKey: SessionWaitReason] = [:]
        let preReconciliationObservedKeys = Set(sessions.map(\.sessionKey))
        for s in sessions {
            let orig = OriginalParentState(from: s)
            originalParentStates[s.sessionKey] = orig
            if let act = orig.liveActivity { originalParentActivities[s.sessionKey] = act }
            if let wr = orig.waitReason { originalParentWaitReasons[s.sessionKey] = wr }
        }

        guard !manifests.isEmpty else {
            return DelegationResolution(
                sessions: sessions,
                originalParentStates: originalParentStates,
                originalParentActivities: originalParentActivities,
                originalParentWaitReasons: originalParentWaitReasons,
                observedSessionKeys: preReconciliationObservedKeys,
                syntheticSessionKeys: []
            )
        }

        // Only top-level verified AGY sessions can own v1 delegations (prevents cycles & cross-source mis-attachment).
        let agyParents = sessions.filter {
            $0.source == .antigravity && $0.parentSessionKey == nil && $0.delegationJobId == nil
        }
        let agyKeys = Set(agyParents.map(\.sessionKey))
        let agyByKey = Dictionary(agyParents.map { ($0.sessionKey, $0) }, uniquingKeysWith: { a, _ in a })

        let uniqueManifests = latestDelegations(manifests)
        let matches = delegationBindings(sessions: sessions, latest: uniqueManifests)

        struct SurfaceableManifest {
            let manifest: DelegationManifestRecord
            let parentKey: SessionKey?
            let isLiveActive: Bool
            let isFault: Bool
        }
        var surfaceable: [SurfaceableManifest] = []
        var lingeringTerminal: [(manifest: DelegationManifestRecord, parentKey: SessionKey)] = []

        for m in uniqueManifests {
            let parentKey = resolveDelegationParentKey(for: m, liveParentKeys: agyKeys)
            if parentKey == nil && !authorizedOrphanSources.contains(m.childSource) { continue }

            let liveActive = isManifestLiveActive(m, alivePids: alivePids, now: now)
            if liveActive {
                surfaceable.append(SurfaceableManifest(manifest: m, parentKey: parentKey, isLiveActive: true, isFault: false))
                continue
            }

            // Parent requests share the fault attention window, independent of PID lifetime.
            let refTs = m.endedAtEpoch ?? m.lastEventAtEpoch ?? m.startedAtEpoch
            let withinAttentionWindow = refTs.map { $0.isFinite && now.isFinite && (now - $0) >= -5.0 && (now - $0) <= recentFaultWindowSeconds } ?? false
            if m.state.needsParentInput, parentKey != nil, withinAttentionWindow {
                surfaceable.append(SurfaceableManifest(manifest: m, parentKey: parentKey, isLiveActive: false, isFault: false))
                continue
            }
            let crashedActive = m.state.isActive && !liveActive
            if (m.state.isFault || crashedActive) && withinAttentionWindow {
                if let pk = parentKey, let parent = agyByKey[pk],
                   let parentUpdSec = parent.updatedAt.map({ $0 / 1000.0 }),
                   let faultSec = refTs,
                   parent.status != .busy,
                   (parentUpdSec - faultSec) > 30.0 {
                    continue
                }
                surfaceable.append(SurfaceableManifest(manifest: m, parentKey: parentKey, isLiveActive: false, isFault: true))
                continue
            }

            // Keep recently finished non-takeover child processes folded & acoustically muted while draining
            // (e.g. codex-cli draining MCP background tasks right after task_complete while parent AGY is busy).
            if let pk = parentKey, m.state != .humanTakeover, m.state.isTerminal {
                lingeringTerminal.append((m, pk))
            }
        }
        guard !surfaceable.isEmpty || !lingeringTerminal.isEmpty else {
            return DelegationResolution(
                sessions: sessions,
                originalParentStates: originalParentStates,
                originalParentActivities: originalParentActivities,
                originalParentWaitReasons: originalParentWaitReasons,
                observedSessionKeys: preReconciliationObservedKeys,
                syntheticSessionKeys: []
            )
        }

        // Pre-mutation graph validation (P0-01): validate ownership, self-loops, mutual cycles (A <-> B),
        // multi-hop chains (A -> B -> C), and synthetic key uniqueness across BOTH normal & draining edges
        // BEFORE mutating any SessionInfo. On conflict, reject conflicting edges & keep native roots intact!
        let existingLiveKeys = Set(sessions.map(\.sessionKey))
        var allocatedSyntheticKeys = Set<SessionKey>()
        var syntheticIdBySurfaceableIdx: [Int: String] = [:]
        var proposedChildKeyBySurfaceableIdx: [Int: SessionKey] = [:]
        var proposedParentsByChild: [SessionKey: Set<SessionKey>] = [:]

        let eligibleDraining: [(manifest: DelegationManifestRecord, parentKey: SessionKey, matchIdx: Int, childKey: SessionKey)] = lingeringTerminal.compactMap { entry in
            let m = entry.manifest
            let refTs = m.endedAtEpoch ?? m.lastEventAtEpoch
            let recentlyEnded = refTs.map { $0.isFinite && now.isFinite && (now - $0) >= -5.0 && (now - $0) <= 30.0 } ?? false
            guard recentlyEnded,
                  let idx = matches[JobSourceKey(childSource: m.childSource, jobId: m.jobId)] else { return nil }
            let ck = sessions[idx].sessionKey
            guard entry.parentKey != ck else { return nil }
            return (m, entry.parentKey, idx, ck)
        }

        for (sIdx, entry) in surfaceable.enumerated() {
            let m = entry.manifest
            let matchIdx = matches[JobSourceKey(childSource: m.childSource, jobId: m.jobId)]
            if let idx = matchIdx {
                let ck = sessions[idx].sessionKey
                proposedChildKeyBySurfaceableIdx[sIdx] = ck
                if let pk = entry.parentKey {
                    if pk != ck {
                        proposedParentsByChild[ck, default: []].insert(pk)
                    }
                }
            } else {
                let usableTid: String? = m.childThreadId.flatMap { tid in
                    guard isSafeShellToken(tid), !isSyntheticTemporarySessionId(tid) else { return nil }
                    let candidateKey = SessionKey(source: m.childSource, rawId: tid)
                    guard !existingLiveKeys.contains(candidateKey), !allocatedSyntheticKeys.contains(candidateKey) else { return nil }
                    return tid
                }
                let sid = usableTid ?? makeSyntheticDelegationSessionId(
                    source: m.childSource,
                    jobId: m.jobId,
                    avoiding: existingLiveKeys.union(allocatedSyntheticKeys)
                )
                let synthKey = SessionKey(source: m.childSource, rawId: sid)
                syntheticIdBySurfaceableIdx[sIdx] = sid
                proposedChildKeyBySurfaceableIdx[sIdx] = synthKey
                if !m.state.needsParentInput {
                    allocatedSyntheticKeys.insert(synthKey)
                    if let pk = entry.parentKey, pk != synthKey {
                        proposedParentsByChild[synthKey, default: []].insert(pk)
                    }
                }
            }
        }
        for d in eligibleDraining {
            proposedParentsByChild[d.childKey, default: []].insert(d.parentKey)
        }

        // 1. Reject children with duplicate distinct proposed parents
        var singleParentByChild: [SessionKey: SessionKey] = [:]
        var conflictedChildren = Set<SessionKey>()
        for (ck, parents) in proposedParentsByChild {
            if parents.count == 1, let only = parents.first, only != ck {
                singleParentByChild[ck] = only
            } else {
                conflictedChildren.insert(ck)
            }
        }
        // 2. Reject ALL nodes participating in any cycle (e.g. A <-> B) so BOTH native roots remain intact
        var cyclicNodes = Set<SessionKey>()
        for ck in singleParentByChild.keys {
            if hasParentCycle(startingAt: ck, parentByKey: singleParentByChild) {
                cyclicNodes.insert(ck)
            }
        }
        // 3. Reject unsupported multi-hop chains (A -> B -> C): a valid depth-1 parent must NOT itself be folded
        var acceptedParentByChild: [SessionKey: SessionKey] = [:]
        for (ck, pk) in singleParentByChild {
            guard !conflictedChildren.contains(ck),
                  !cyclicNodes.contains(ck),
                  !cyclicNodes.contains(pk),
                  singleParentByChild[pk] == nil else {
                continue
            }
            acceptedParentByChild[ck] = pk
        }
        let foldedChildKeys = Set(acceptedParentByChild.keys)

        var result = sessions
        var childrenByParent: [SessionKey: [(child: SessionInfo, manifest: DelegationManifestRecord, urgency: DelegatedChildUrgency)]] = [:]
        var itemsByParent: [SessionKey: [DelegationItem]] = [:]
        var orphanItems: [DelegationItem] = []
        var itemByKey: [DelegationKey: DelegationItem] = [:]
        var itemByChildSessionKey: [SessionKey: DelegationItem] = [:]
        var orphanBySessionKey: [SessionKey: DelegationItem] = [:]
        var drainingChildKeys = Set<SessionKey>()
        var syntheticSessionKeys = Set<SessionKey>()

        for (sIdx, entry) in surfaceable.enumerated() {
            let m = entry.manifest
            let matchIdx = matches[JobSourceKey(childSource: m.childSource, jobId: m.jobId)]
            let needsInput = m.state.needsParentInput
            guard let proposedChildKey = proposedChildKeyBySurfaceableIdx[sIdx] else { continue }

            // Enforce pre-validated edge acceptance before mutating any SessionInfo!
            if let pk = entry.parentKey {
                if matchIdx != nil || !needsInput {
                    guard acceptedParentByChild[proposedChildKey] == pk else { continue }
                } else {
                    // Exited need_parent_input attaches only to a verified non-folded, non-cyclic root parent.
                    guard pk != proposedChildKey, !foldedChildKeys.contains(pk), !cyclicNodes.contains(pk) else { continue }
                }
            }

            let draining = m.state == .running && m.phase == "finalizing"
            let manifestHeartbeat = m.endedAtEpoch ?? m.lastEventAtEpoch ?? m.startedAtEpoch
            let manifestActivity = needsInput ? nil : formatLiveActivityFromManifestTool(m.lastTool)
            let parentIdRaw = entry.parentKey?.rawId
            let rootKey: SessionKey? = {
                guard m.parentSource == .antigravity else { return nil }
                if let rid = m.rootConversationId, AGYLocator.isSafeConversationId(rid) {
                    return SessionKey(source: .antigravity, rawId: rid)
                }
                return entry.parentKey
            }()

            let childSession: SessionInfo
            let itemKind: DelegationItemKind
            let matchedChildSessionKey: SessionKey?
            let matchedLiveThreadId: String?

            if let idx = matchIdx {
                let ex = result[idx]
                if entry.parentKey == ex.sessionKey { continue }
                let exActSec = ex.updatedAt.map { $0 / 1000.0 }
                let bestHeartbeat = [exActSec, manifestHeartbeat].compactMap { $0 }.max()
                let isFaulted = entry.isFault || (!needsInput && ex.hasError)
                let effectiveStatus: SessionStatus = {
                    if needsInput { return .waiting }
                    if isFaulted { return .idle }
                    if ex.status == .waiting { return .waiting }
                    if entry.isLiveActive { return .busy }
                    return ex.status
                }()
                let stalled = entry.isLiveActive && !draining && !isFaulted && effectiveStatus != .waiting
                    && isDelegatedProcessStalled(lastHeartbeatAt: bestHeartbeat, now: now, stallThresholdSeconds: stallThresholdSeconds)
                let faultMsg: String? = isFaulted
                    ? (ex.faultReason ?? m.errorSummary.flatMap(ConversationDBStepDecoder.redactFaultReason) ?? "DELEGATION ERROR")
                    : nil
                let mergedUpdMs: Double? = bestHeartbeat.map { $0 * 1000.0 } ?? ex.updatedAt
                let rawChildCwd = !ex.cwd.isEmpty ? ex.cwd : (m.effectiveWorkDir ?? "")
                let effectiveCwd = resolvedDelegatedCwd(
                    rawChildCwd: rawChildCwd,
                    parentCwd: entry.parentKey.flatMap { agyByKey[$0]?.cwd },
                    isWorktree: m.isWorktree
                )
                matchedLiveThreadId = (ex.source == .codex && !isSyntheticTemporarySessionId(ex.sessionId)) ? ex.sessionId : nil
                let matchedThreadId: String? = m.childThreadId ?? matchedLiveThreadId
                let matchedTakeoverCmd = SessionLogic.buildFullTakeoverCommand(
                    jobId: m.jobId,
                    childThreadId: matchedThreadId,
                    manifestTakeoverCommand: m.takeoverCommand,
                    harness: m.harness,
                    childSource: ex.source
                )
                let updated = SessionInfo(
                    pid: ex.pid > 0 ? ex.pid : (m.childPid ?? m.supervisorPid ?? 0),
                    sessionId: ex.sessionId,
                    cwd: effectiveCwd,
                    status: effectiveStatus,
                    waitingFor: needsInput ? "input needed" : (effectiveStatus == .waiting ? ex.waitingFor : nil),
                    startedAt: ex.startedAt ?? m.startedAtEpoch.map { $0 * 1000.0 },
                    updatedAt: mergedUpdMs,
                    statusUpdatedAt: mergedUpdMs ?? ex.statusUpdatedAt,
                    version: ex.version,
                    kind: "delegated",
                    entrypoint: ex.source == .codex ? "cli" : ex.entrypoint,
                    surface: ex.source == .codex ? "codex" : ex.surface,
                    title: ex.title ?? m.title,
                    isInternal: ex.isInternal,
                    parentSessionId: parentIdRaw ?? ex.parentSessionId,
                    waitingToolName: !needsInput && effectiveStatus == .waiting ? ex.waitingToolName : nil,
                    hasError: isFaulted,
                    faultReason: faultMsg,
                    swarmWorkerCount: ex.swarmWorkerCount,
                    source: ex.source,
                    liveActivity: needsInput ? nil : (ex.liveActivity ?? manifestActivity),
                    isStalled: stalled,
                    delegationJobId: m.jobId,
                    delegationRound: m.round,
                    delegationHarness: m.harness,
                    delegationTakeoverCommand: matchedTakeoverCmd,
                    delegatedChildSummary: ex.delegatedChildSummary
                )
                result[idx] = updated
                childSession = updated
                matchedChildSessionKey = updated.sessionKey
                itemKind = needsInput ? .needParentInput : (isFaulted ? .faultRecord : .matchedLive)
            } else {
                guard let sid = syntheticIdBySurfaceableIdx[sIdx] else { continue }
                let synthKey = SessionKey(source: m.childSource, rawId: sid)
                if entry.parentKey == synthKey { continue }
                let pid = m.childPid ?? m.supervisorPid ?? 0
                let cwd = resolvedDelegatedCwd(
                    rawChildCwd: m.effectiveWorkDir ?? "",
                    parentCwd: entry.parentKey.flatMap { agyByKey[$0]?.cwd },
                    isWorktree: m.isWorktree
                )
                let isFaulted = entry.isFault
                let stalled = entry.isLiveActive && !draining && !isFaulted
                    && isDelegatedProcessStalled(lastHeartbeatAt: manifestHeartbeat, now: now, stallThresholdSeconds: stallThresholdSeconds)
                let faultMsg: String? = isFaulted
                    ? (m.errorSummary.flatMap(ConversationDBStepDecoder.redactFaultReason)
                       ?? (m.state.isActive ? "PROCESS EXITED" : "DELEGATION ERROR"))
                    : nil
                let startedMs = m.startedAtEpoch.map { $0 * 1000.0 }
                let updMs = (manifestHeartbeat ?? m.startedAtEpoch).map { $0 * 1000.0 }
                let fullCmd = m.fullTakeoverCommand
                let synth = SessionInfo(
                    pid: pid,
                    sessionId: sid,
                    cwd: cwd,
                    status: needsInput ? .waiting : (entry.isLiveActive ? .busy : .idle),
                    waitingFor: nil,
                    startedAt: startedMs,
                    updatedAt: updMs,
                    statusUpdatedAt: updMs,
                    version: nil,
                    kind: "delegated",
                    entrypoint: "cli",
                    surface: m.childSource == .codex ? "codex" : "claude",
                    title: m.title,
                    isInternal: false,
                    parentSessionId: parentIdRaw,
                    waitingToolName: nil,
                    hasError: isFaulted,
                    faultReason: faultMsg,
                    swarmWorkerCount: 0,
                    source: m.childSource,
                    liveActivity: manifestActivity,
                    isStalled: stalled,
                    delegationJobId: m.jobId,
                    delegationRound: m.round,
                    delegationHarness: m.harness,
                    delegationTakeoverCommand: fullCmd
                )
                // An exited need_parent_input child contributes to its parent only, never a phantom live node.
                if !needsInput {
                    result.append(synth)
                    matchedChildSessionKey = synth.sessionKey
                    syntheticSessionKeys.insert(synth.sessionKey)
                } else {
                    matchedChildSessionKey = nil
                }
                childSession = synth
                matchedLiveThreadId = nil
                itemKind = needsInput ? .needParentInput : (isFaulted ? .faultRecord : .syntheticActive)
            }

            let urgency: DelegatedChildUrgency = childSession.hasError ? .error
                : (childSession.isStalled ? .stalled
                   : (childSession.status == .waiting ? .waiting : .none))

            let resolvedCap = resolveDelegationActionCapability(
                jobId: m.jobId,
                explicitThreadId: m.childThreadId,
                matchedThreadId: matchedLiveThreadId,
                manifestTakeoverCommand: m.takeoverCommand,
                harness: m.harness,
                childSource: childSession.source,
                state: m.state,
                hasLiveParent: entry.parentKey != nil
            )
            let safeTitle: String? = (childSession.title ?? m.title).flatMap { raw in
                let cleaned = ReplayLogic.sanitizeSessionTitle(raw)
                return cleaned.isEmpty ? nil : cleaned
            }
            let dKey = DelegationKey(childSource: childSession.source, jobId: m.jobId, round: m.round)
            let resolvedWaitReason: SessionWaitReason? = {
                if needsInput { return .needsInput }
                if childSession.status == .waiting { return childSession.waitReason ?? .needsInput }
                return nil
            }()
            let dItem = DelegationItem(
                key: dKey,
                parentSessionKey: entry.parentKey,
                rootSessionKey: rootKey,
                childSessionKey: matchedChildSessionKey,
                verifiedThreadId: resolvedCap.verifiedThreadId,
                manifestThreadId: m.rawChildThreadId ?? matchedLiveThreadId,
                childSource: childSession.source,
                round: m.round,
                state: m.state,
                kind: itemKind,
                urgency: urgency,
                liveStatus: childSession.status,
                waitingToolName: childSession.waitingToolName,
                waitReason: resolvedWaitReason,
                title: safeTitle,
                liveActivity: childSession.liveActivity,
                errorSummary: childSession.faultReason,
                model: m.model,
                effort: m.effort,
                workDir: redactWorkDirHint(m.effectiveWorkDir ?? childSession.cwd),
                isWorktree: m.isWorktree,
                harness: m.harness,
                startedAt: m.startedAtEpoch ?? childSession.startedAt.map { $0 / 1000.0 },
                lastEventAt: manifestHeartbeat ?? childSession.updatedAt.map { $0 / 1000.0 },
                actionCapability: resolvedCap.primary,
                handoffOnlyCommand: resolvedCap.handoffOnlyCommand,
                backend: m.backend,
                phase: m.phase,
                activeTurnId: m.activeTurnId,
                controlSocketPath: m.controlSocketPath,
                managedWorktree: m.managedWorktree,
                jobDir: m.jobDir,
                timings: m.timings,
                manifestDir: m.manifestDir
            )
            itemByKey[dKey] = dItem

            if let pk = entry.parentKey {
                if let ck = matchedChildSessionKey {
                    itemByChildSessionKey[ck] = dItem
                }
                childrenByParent[pk, default: []].append((childSession, m, urgency))
                itemsByParent[pk, default: []].append(dItem)
            } else {
                orphanItems.append(dItem)
                if let ck = matchedChildSessionKey {
                    orphanBySessionKey[ck] = dItem
                }
            }
        }

        // Link lingering draining child processes (non-takeover terminal manifests) to their parent AGY
        // only when their edge passed the unified pre-mutation graph validation.
        for entry in eligibleDraining {
            let m = entry.manifest
            guard acceptedParentByChild[entry.childKey] == entry.parentKey else { continue }
            let idx = entry.matchIdx
            let ex = result[idx]
            if entry.parentKey == ex.sessionKey { continue }
            let lingeringCwd = resolvedDelegatedCwd(
                rawChildCwd: ex.cwd,
                parentCwd: agyByKey[entry.parentKey]?.cwd,
                isWorktree: m.isWorktree
            )
            let lingeringThreadId: String? = m.childThreadId ?? (
                (ex.source == .codex && !isSyntheticTemporarySessionId(ex.sessionId))
                ? ex.sessionId : nil
            )
            let lingeringTakeoverCmd = SessionLogic.buildFullTakeoverCommand(
                jobId: m.jobId,
                childThreadId: lingeringThreadId,
                manifestTakeoverCommand: m.takeoverCommand,
                harness: m.harness,
                childSource: ex.source
            )
            let folded = SessionInfo(
                pid: ex.pid, sessionId: ex.sessionId, cwd: lingeringCwd, status: ex.status, waitingFor: ex.waitingFor,
                startedAt: ex.startedAt, updatedAt: ex.updatedAt, statusUpdatedAt: ex.statusUpdatedAt,
                version: ex.version, kind: ex.kind ?? "delegated", entrypoint: ex.entrypoint, surface: ex.surface,
                title: ex.title ?? m.title, isInternal: ex.isInternal, parentSessionId: entry.parentKey.rawId,
                waitingToolName: ex.waitingToolName, hasError: ex.hasError, faultReason: ex.faultReason,
                swarmWorkerCount: ex.swarmWorkerCount, source: ex.source, liveActivity: ex.liveActivity,
                isStalled: false, delegationJobId: m.jobId, delegationRound: m.round,
                delegationHarness: m.harness, delegationTakeoverCommand: lingeringTakeoverCmd,
                delegatedChildSummary: ex.delegatedChildSummary
            )
            result[idx] = folded
            drainingChildKeys.insert(folded.sessionKey)
        }

        // Sort each parent's actionable items stably by (urgency desc, startedAt asc, jobId asc)
        // so heartbeats never shuffle child rows.
        var sortedItemsByParent: [SessionKey: [DelegationItem]] = [:]
        sortedItemsByParent.reserveCapacity(itemsByParent.count)
        for (pk, list) in itemsByParent {
            sortedItemsByParent[pk] = list.sorted(by: displayOrderDelegations)
        }
        orphanItems.sort(by: displayOrderDelegations)

        // Attach DelegatedChildSummary rollups to each parent AGY session (keyed strictly by SessionKey!)
        for idx in result.indices {
            let s = result[idx]
            guard let kids = childrenByParent[s.sessionKey], !kids.isEmpty else { continue }
            let orderedKids = kids.sorted { a, b in
                if a.urgency != b.urgency { return a.urgency > b.urgency }
                let au = a.child.updatedAt ?? a.child.startedAt ?? 0
                let bu = b.child.updatedAt ?? b.child.startedAt ?? 0
                if au != bu { return au > bu }
                if a.manifest.round != b.manifest.round { return a.manifest.round > b.manifest.round }
                return a.manifest.jobId < b.manifest.jobId
            }
            let primary = orderedKids[0]
            let activeSince = kids.compactMap { $0.manifest.startedAtEpoch ?? $0.child.startedAt.map { $0 / 1000.0 } }.min()
            let summary = DelegatedChildSummary(
                childCount: kids.count,
                primarySource: primary.child.source,
                primaryRound: primary.manifest.round,
                primaryLiveActivity: primary.child.liveActivity,
                bubbledUrgency: primary.urgency,
                primaryJobId: primary.manifest.jobId,
                primaryChildSessionId: primary.manifest.childThreadId ?? (isSyntheticTemporarySessionId(primary.child.sessionId) ? nil : primary.child.sessionId),
                primaryTakeoverCommand: primary.child.delegationTakeoverCommand ?? primary.manifest.fullTakeoverCommand,
                primaryErrorSummary: primary.child.faultReason ?? primary.manifest.errorSummary.flatMap(ConversationDBStepDecoder.redactFaultReason),
                activeSince: activeSince,
                pendingInputIds: Set(kids.filter { $0.manifest.state.needsParentInput }.map { "\($0.manifest.jobId):\($0.manifest.round)" }),
                primaryHarness: primary.manifest.harness
            )
            let anyRunningChild = kids.contains { $0.child.status == .busy && !$0.child.hasError }
            let nextStatus: SessionStatus = (s.status == .idle && anyRunningChild) ? .busy : s.status
            result[idx] = SessionInfo(
                pid: s.pid, sessionId: s.sessionId, cwd: s.cwd, status: nextStatus, waitingFor: s.waitingFor,
                startedAt: s.startedAt, updatedAt: s.updatedAt, statusUpdatedAt: s.statusUpdatedAt,
                version: s.version, kind: s.kind, entrypoint: s.entrypoint, surface: s.surface, title: s.title,
                isInternal: s.isInternal, parentSessionId: s.parentSessionId, waitingToolName: s.waitingToolName,
                hasError: s.hasError, faultReason: s.faultReason, swarmWorkerCount: s.swarmWorkerCount,
                source: s.source, liveActivity: s.liveActivity, isStalled: s.isStalled,
                delegationJobId: s.delegationJobId, delegationRound: s.delegationRound,
                delegationHarness: s.delegationHarness, delegationTakeoverCommand: s.delegationTakeoverCommand,
                delegatedChildSummary: summary
            )
        }

        return DelegationResolution(
            sessions: result,
            originalParentStates: originalParentStates,
            originalParentActivities: originalParentActivities,
            originalParentWaitReasons: originalParentWaitReasons,
            delegationsByParent: sortedItemsByParent,
            orphanDelegations: orphanItems,
            itemByKey: itemByKey,
            itemByChildSessionKey: itemByChildSessionKey,
            orphanBySessionKey: orphanBySessionKey,
            drainingChildKeys: drainingChildKeys,
            observedSessionKeys: preReconciliationObservedKeys,
            syntheticSessionKeys: syntheticSessionKeys
        )
    }

    /// Pure immediate purge when external sources are disabled (R2 P0-5 / R3 P0-2):
    /// Rebuilds strictly from pre-reconciliation observed sessions (never mistaking a synthetic child
    /// whose `sessionId == manifest.childThreadId` for a real observed session when toggling an unrelated source!),
    /// drops disabled external sessions & external-log-derived child fields immediately, and rebuilds
    /// manifest-only parented delegations strictly from AGY's own manifests without waiting for the next scan.
    public static func pruneForDisabledSources(
        resolution: DelegationResolution,
        rawObservedSessions: [SessionInfo]? = nil,
        manifests: [DelegationManifestRecord],
        alivePids: Set<Int>,
        allowedSources: Set<AgentSource>,
        now: Double
    ) -> DelegationResolution {
        var allowed = allowedSources
        allowed.insert(.antigravity)

        let cleanAllowedBase: [SessionInfo]
        if let observed = rawObservedSessions {
            cleanAllowedBase = observed.filter { allowed.contains($0.source) }
        } else {
            cleanAllowedBase = resolution.sessions.compactMap { s -> SessionInfo? in
                let sk = s.sessionKey
                guard allowed.contains(s.source),
                      resolution.observedSessionKeys.contains(sk),
                      !resolution.syntheticSessionKeys.contains(sk),
                      !isSyntheticDelegationSessionId(s.sessionId) else {
                    return nil
                }
                let orig = resolution.originalParentStates[sk]
                return SessionInfo(
                    pid: s.pid,
                    sessionId: s.sessionId,
                    cwd: s.cwd,
                    status: orig?.status ?? s.status,
                    waitingFor: orig?.waitingFor ?? s.waitingFor,
                    startedAt: s.startedAt,
                    updatedAt: s.updatedAt,
                    statusUpdatedAt: s.statusUpdatedAt,
                    version: s.version,
                    kind: s.kind == "delegated" ? nil : s.kind,
                    entrypoint: s.entrypoint,
                    surface: s.surface,
                    title: s.title,
                    isInternal: s.isInternal,
                    parentSessionId: s.delegationJobId != nil ? nil : s.parentSessionId,
                    waitingToolName: orig?.waitingToolName ?? s.waitingToolName,
                    hasError: orig?.hasError ?? s.hasError,
                    faultReason: orig?.faultReason ?? s.faultReason,
                    swarmWorkerCount: s.swarmWorkerCount,
                    source: s.source,
                    liveActivity: orig?.liveActivity ?? s.liveActivity,
                    isStalled: orig?.isStalled ?? s.isStalled,
                    delegationJobId: nil,
                    delegationRound: nil,
                    delegationHarness: nil,
                    delegationTakeoverCommand: nil,
                    delegatedChildSummary: nil
                )
            }
        }
        return reconcileDelegationsDetailed(
            sessions: cleanAllowedBase,
            manifests: manifests,
            alivePids: alivePids,
            authorizedOrphanSources: allowed.subtracting([.antigravity]),
            now: now
        )
    }

    /// Rebuilds workspace labels strictly for the `cwd`s of surviving sessions (R3 P1-1),
    /// stripping paths belonging solely to disabled external sources.
    public static func pruneWorkspaceLabels(
        _ labels: [String: String],
        for survivingSessions: [SessionInfo]
    ) -> [String: String] {
        let activeCwds = Set(survivingSessions.lazy.map(\.cwd).filter { !$0.isEmpty })
        var out: [String: String] = [:]
        out.reserveCapacity(activeCwds.count)
        for cwd in activeCwds {
            out[cwd] = labels[cwd] ?? basename(cwd)
        }
        return out
    }

    /// True iff `sessionId` is an internal synthetic delegation placeholder generated by AGYMonitor.
    public static func isSyntheticDelegationSessionId(_ sessionId: String) -> Bool {
        sessionId.hasPrefix(syntheticSessionIdPrefix)
    }

    /// Pure interactive focus/jump eligibility (R2 P1-1 / R3 P0-2):
    /// Judges by source, object kind, delegation resolution & real TTY/GUI target — rejecting
    /// synthetic manifest placeholders (even when reusing `childThreadId`!) while keeping
    /// real lockless roots (`proc-`/`codex-proc-`/`cc-proc-`) focusable.
    public static func canFocusInteractiveSession(
        session: SessionInfo,
        resolution: DelegationResolution,
        hasInteractiveTarget: Bool,
        enabledSources: Set<AgentSource>
    ) -> Bool {
        let sk = session.sessionKey
        if resolution.syntheticSessionKeys.contains(sk) || isSyntheticDelegationSessionId(session.sessionId) {
            return false
        }
        if let orphan = resolution.orphanBySessionKey[sk] {
            return orphan.kind == .matchedLive
                && enabledSources.contains(orphan.childSource)
                && hasInteractiveTarget
        }
        if let child = resolution.itemByChildSessionKey[sk] {
            return child.kind == .matchedLive
                && enabledSources.contains(child.childSource)
                && hasInteractiveTarget
        }
        guard enabledSources.contains(session.source) else { return false }
        if session.kind == "delegated" {
            return hasInteractiveTarget
        }
        if session.source == .antigravity {
            return true
        }
        return hasInteractiveTarget || session.pid > 0 || (session.surface ?? session.entrypoint) == "codex-app"
    }

    /// Backwards-compatible reconciliation entry point forwarding directly to `reconcileDelegationsDetailed`.
    public static func reconcileDelegations(
        sessions: [SessionInfo],
        manifests: [DelegationManifestRecord],
        alivePids: Set<Int>,
        includeOrphanCodex: Bool,
        now: Double,
        stallThresholdSeconds: Double = 180.0,
        recentFaultWindowSeconds: Double = 120.0
    ) -> [SessionInfo] {
        reconcileDelegationsDetailed(
            sessions: sessions,
            manifests: manifests,
            alivePids: alivePids,
            authorizedOrphanSources: includeOrphanCodex ? [.codex] : [],
            now: now,
            stallThresholdSeconds: stallThresholdSeconds,
            recentFaultWindowSeconds: recentFaultWindowSeconds
        ).sessions
    }

    private static let codexPromptJunkPrefixes = [
        "<environment_context", "<instructions", "<permissions", "<collaboration_mode",
        "<user_instructions", "# agents.md", "<turn_aborted", "<system_message",
        "<app-context", "<skill>",
    ]

    private static func isCodexBoilerplatePrompt(_ trimmed: String) -> Bool {
        if TranscriptParse.isJunk(trimmed) { return true }
        let low = trimmed.lowercased()
        return codexPromptJunkPrefixes.contains(where: low.hasPrefix)
    }

    private static func extractCodexUserText(fromPayload payload: [String: Any]) -> String? {
        if let msg = CoreKit.nonEmptyStr(payload, "message", "text") {
            let trimmed = CoreKit.trim(msg)
            return (!trimmed.isEmpty && !isCodexBoilerplatePrompt(trimmed)) ? trimmed : nil
        }
        if let s = payload["content"] as? String {
            let trimmed = CoreKit.trim(s)
            return (!trimmed.isEmpty && !isCodexBoilerplatePrompt(trimmed)) ? trimmed : nil
        }
        if let parts = payload["content"] as? [[String: Any]] {
            for part in parts {
                let pType = CoreKit.str(part, "type")?.lowercased() ?? ""
                guard pType.isEmpty || pType == "input_text" || pType == "text" else { continue }
                guard let raw = CoreKit.nonEmptyStr(part, "text") else { continue }
                if !isCodexBoilerplatePrompt(raw) { return raw }
            }
        }
        return nil
    }

    private static func forEachJSONLineData(_ data: Data, _ body: ([String: Any]) -> Void) {
        guard !data.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            var start = 0
            while start < n {
                var end = n
                if let nl = memchr(base.advanced(by: start), 0x0A, n &- start) {
                    end = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
                }
                var s = start, e = end
                start = end &+ 1
                while s < e && base[s] <= 0x20 { s &+= 1 }
                while e > s && base[e &- 1] <= 0x20 { e &-= 1 }
                guard e &- s >= 2, base[s] == 0x7B, base[e &- 1] == 0x7D else { continue }
                if let obj = CoreKit.jsonDict(Data(bytes: base.advanced(by: s), count: e &- s)) {
                    body(obj)
                }
            }
        }
    }

    /// A record and a legacy token_count can describe the same response. Only
    /// per-response counts are occupancy evidence. Totals identify repeated reports.
    private struct CodexLiveUsage: Equatable, Sendable {
        var used: Int?
        var cacheRatio: Double?
        var lastResponse: Double?
        var samples: [OutputTokenSample] = []
        private var responseIds = Set<String>()
        private var lastCheckpoint: Int?
        private var lastUsage: CodexUsageCounts?
        private var unpairedKind: CodexRawEventKind?

        mutating func noteResponse(_ ts: Double?) {
            guard let ts, ts.isFinite, ts > SessionLogic.validEpochFloor else { return }
            lastResponse = max(ts, lastResponse ?? ts)
        }

        mutating func observe(_ payload: [String: Any], kind: CodexRawEventKind, timestamp: Double?) {
            let record = kind == .tokenUsageRecord
            let usage = CoreKit.dict(payload, record ? "usage" : "last_token_usage")
            let total = CoreKit.dict(payload, record ? "thread_token_usage" : "total_token_usage")
            let checkpoint = SessionLogic.parseStrictInt(total?["output_tokens"])
            let input = max(0, SessionLogic.parseStrictInt(usage?["input_tokens"]) ?? 0)
            let output = max(0, SessionLogic.parseStrictInt(usage?["output_tokens"]) ?? 0)
            let cached = SessionLogic.parseStrictInt(usage?["cached_input_tokens"])
            let reported = SessionLogic.parseStrictInt(usage?["total_tokens"]) ?? 0
            let sum = input.addingReportingOverflow(output)
            guard !sum.overflow else { return }
            let count = reported > 0 ? reported : sum.partialValue
            guard count > 0 else {
                // A new checkpoint without a response breakdown cannot give a context percentage.
                if let checkpoint, checkpoint != lastCheckpoint, unpairedKind != .tokenUsageRecord {
                    used = nil
                    cacheRatio = nil
                }
                if let checkpoint { lastCheckpoint = checkpoint }
                return
            }
            if let id = CoreKit.nonEmptyStr(payload, "response_id"), !responseIds.insert(id).inserted { return }
            let counts = CodexUsageCounts(inputTokens: input, cachedInputTokens: cached ?? 0,
                                          outputTokens: output, totalTokens: count)
            let repeated = !record && checkpoint != nil && checkpoint == lastCheckpoint
            let paired = unpairedKind != nil && unpairedKind != kind && lastUsage == counts
                && (checkpoint == nil || lastCheckpoint == nil || checkpoint == lastCheckpoint)
            lastCheckpoint = checkpoint
            if paired { unpairedKind = nil }
            guard !repeated && !paired else { return }
            unpairedKind = kind
            lastUsage = counts
            used = count
            cacheRatio = cached.flatMap { input > 0 && (0...input).contains($0) ? Double($0) / Double(input) : nil }
            // Missing timestamps cannot be replaced by the file modification time.
            guard let ts = timestamp, ts > SessionLogic.validEpochFloor,
                  let step = Int(exactly: (ts * 1_000_000).rounded()) else { return }
            noteResponse(ts)
            guard output > 0 else { return }
            let elapsed = samples.last.map { ts - $0.timestamp }
            let duration = elapsed.flatMap { (1...300).contains($0) ? $0 : nil }
            samples.append(OutputTokenSample(stepIndex: step, timestamp: ts, outputTokens: output, durationSeconds: duration))
            if samples.count > 12 { samples.removeFirst() }
        }
    }

    public static func parseCodexLiveSession(
        headData: Data,
        tailData: Data,
        fileMtime: Double? = nil,
        homeDir: String? = nil
    ) -> CodexLiveSessionSummary {
        var sessionId: String?
        var cwd: String?
        var model: String?
        var contextWindow: Int?
        var usage = CodexLiveUsage()
        var firstPrompt: String?
        var latestPrompt: String?
        var rawStatus: SessionStatus = .idle
        var waitingFor: String?
        var waitingToolName: String?
        var lastEventTs: Double?
        var liveActivity: String?
        var hasError = false
        var faultReason: String?

        func parseEventTimestamp(_ obj: [String: Any]) -> Double? {
            if let s = CoreKit.nonEmptyStr(obj, "timestamp"), let d = AppDate.parseISO8601(s) {
                return d.timeIntervalSince1970
            }
            if let n = CoreKit.number(obj, "timestamp"), n > validEpochFloor {
                return n > 10_000_000_000 ? n / 1000.0 : n
            }
            return nil
        }

        func readWindow(_ payload: [String: Any]) {
            if let window = parseStrictInt(payload["model_context_window"]), window > 0 {
                contextWindow = window
            }
        }

        // Pass 1: Head scan (session_meta + first clean user prompt)
        forEachJSONLineData(headData) { obj in
            let type = CoreKit.str(obj, "type") ?? ""
            let payload = CoreKit.dict(obj, "payload")
            if let ts = parseEventTimestamp(obj) {
                lastEventTs = lastEventTs.map { max($0, ts) } ?? ts
            }
            if type == "session_meta", let pl = payload {
                if sessionId == nil { sessionId = CoreKit.nonEmptyStr(pl, "id", "session_id") }
                if cwd == nil { cwd = CoreKit.nonEmptyStr(pl, "cwd") }
                if contextWindow == nil, let cw = parseStrictInt(pl["context_window"]), cw > 0 {
                    contextWindow = cw
                }
            } else if type == "event_msg", let pl = payload, CoreKit.str(pl, "type") == "task_started" {
                readWindow(pl)
            } else if type == "turn_context", let pl = payload {
                if cwd == nil { cwd = CoreKit.nonEmptyStr(pl, "cwd") }
                if model == nil { model = CoreKit.nonEmptyStr(pl, "model") }
            } else if firstPrompt == nil {
                if type == "response_item", let pl = payload,
                   CoreKit.str(pl, "type") == "message", CoreKit.str(pl, "role") == "user",
                   let txt = extractCodexUserText(fromPayload: pl) {
                    firstPrompt = txt
                } else if type == "event_msg", let pl = payload,
                          CoreKit.str(pl, "type") == "user_message",
                          let txt = extractCodexUserText(fromPayload: pl) {
                    firstPrompt = txt
                }
            }
        }

        // Pass 2: Tail scan (live status, latest model/cwd, context window & output token deltas)

        forEachJSONLineData(tailData) { obj in
            let type = CoreKit.str(obj, "type") ?? ""
            let payload = CoreKit.dict(obj, "payload")
            let ts = parseEventTimestamp(obj)
            if let ts { lastEventTs = lastEventTs.map { max($0, ts) } ?? ts }

            switch type {
            case "session_meta":
                if let pl = payload {
                    if sessionId == nil { sessionId = CoreKit.nonEmptyStr(pl, "id", "session_id") }
                    if cwd == nil { cwd = CoreKit.nonEmptyStr(pl, "cwd") }
                    if contextWindow == nil, let cw = parseStrictInt(pl["context_window"]), cw > 0 {
                        contextWindow = cw
                    }
                }
            case "turn_context":
                if let pl = payload {
                    if let c = CoreKit.nonEmptyStr(pl, "cwd") { cwd = c }
                    if let m = CoreKit.nonEmptyStr(pl, "model") { model = m }
                }
            case "token_usage_record":
                guard let pl = payload else { break }
                if let thread = CoreKit.nonEmptyStr(pl, "thread_id"), let sessionId, thread != sessionId { break }
                if let m = CoreKit.nonEmptyStr(pl, "model") { model = m }
                readWindow(pl)
                usage.observe(pl, kind: .tokenUsageRecord, timestamp: ts)
            case "response_item":
                guard let pl = payload, let pType = CoreKit.str(pl, "type") else { break }
                if pType == "function_call" || pType == "custom_tool_call" {
                    rawStatus = .busy
                    waitingFor = nil
                    waitingToolName = nil
                    hasError = false
                    faultReason = nil
                    if let toolName = CoreKit.nonEmptyStr(pl, "name") {
                        let argsDict: [String: Any]? = {
                            if let d = pl["arguments"] as? [String: Any] { return d }
                            if let s = pl["arguments"] as? String { return CoreKit.jsonDict(s) }
                            if let d = pl["input"] as? [String: Any] { return d }
                            if let s = pl["input"] as? String { return CoreKit.jsonDict(s) }
                            return nil
                        }()
                        let rawIn = (pl["input"] as? String) ?? (pl["arguments"] as? String)
                        if let act = formatLiveActivity(toolName: toolName, arguments: argsDict, rawInput: rawIn) {
                            liveActivity = act
                        }
                    }
                } else if pType == "reasoning" {
                    rawStatus = .busy
                    waitingFor = nil
                    waitingToolName = nil
                    if liveActivity == nil { liveActivity = "Thinking…" }
                } else if pType == "message", CoreKit.str(pl, "role") == "assistant" {
                    usage.noteResponse(ts)
                } else if pType == "message", CoreKit.str(pl, "role") == "user",
                          let txt = extractCodexUserText(fromPayload: pl) {
                    if firstPrompt == nil { firstPrompt = txt }
                    latestPrompt = txt
                    hasError = false
                    faultReason = nil
                }
            case "error", "turn.failed":
                rawStatus = .idle
                waitingFor = nil
                waitingToolName = nil
                hasError = true
                let rawErr = CoreKit.nonEmptyStr(obj, "message")
                    ?? CoreKit.nonEmptyStr(CoreKit.dict(obj, "error"), "message")
                    ?? CoreKit.nonEmptyStr(obj, "error")
                    ?? CoreKit.nonEmptyStr(payload, "message", "reason", "error")
                faultReason = rawErr.flatMap(ConversationDBStepDecoder.redactFaultReason) ?? (type == "turn.failed" ? "TURN FAILED" : "CODEX ERROR")
            case "event_msg":
                guard let pl = payload, let evType = CoreKit.str(pl, "type") else { break }
                switch evType {
                case "agent_message":
                    usage.noteResponse(ts)
                case "task_started":
                    readWindow(pl)
                    rawStatus = .busy
                    waitingFor = nil
                    waitingToolName = nil
                    hasError = false
                    faultReason = nil
                    liveActivity = "Thinking…"
                case "exec_approval_request":
                    rawStatus = .waiting
                    waitingFor = "tool confirmation"
                    waitingToolName = "exec"
                case "apply_patch_approval_request":
                    rawStatus = .waiting
                    waitingFor = "tool confirmation"
                    waitingToolName = "apply_patch"
                case "request_user_input":
                    rawStatus = .waiting
                    waitingFor = "input needed"
                    waitingToolName = "request_user_input"
                case "task_complete":
                    rawStatus = .idle
                    waitingFor = nil
                    waitingToolName = nil
                    hasError = false
                    faultReason = nil
                case "turn_aborted", "turn_failed", "turn.failed", "error":
                    rawStatus = .idle
                    waitingFor = nil
                    waitingToolName = nil
                    hasError = true
                    let rawErr = CoreKit.nonEmptyStr(pl, "message", "reason")
                        ?? CoreKit.nonEmptyStr(CoreKit.dict(pl, "error"), "message")
                        ?? CoreKit.nonEmptyStr(pl, "error")
                    faultReason = rawErr.flatMap(ConversationDBStepDecoder.redactFaultReason)
                        ?? (evType == "turn_aborted" ? "TURN ABORTED" : "CODEX ERROR")
                case "item_completed":
                    if let item = CoreKit.dict(pl, "item"), let itype = CoreKit.str(item, "type") {
                        switch itype {
                        case "CommandExecution":
                            var cmdStr: String?
                            if let parsedCmds = item["parsed_cmd"] as? [[String: Any]],
                               let firstCmd = parsedCmds.first.flatMap({ CoreKit.nonEmptyStr($0, "cmd") }) {
                                cmdStr = firstCmd
                            } else if let arr = item["command"] as? [String], !arr.isEmpty {
                                cmdStr = arr.joined(separator: " ")
                            } else if let s = CoreKit.nonEmptyStr(item, "command") {
                                cmdStr = s
                            }
                            if let cmd = cmdStr, let act = formatLiveActivity(toolName: "exec", arguments: ["cmd": cmd], rawInput: nil) {
                                liveActivity = act
                            }
                        case "FileChange":
                            if let changes = item["changes"] as? [String: Any], let firstPath = changes.keys.sorted().first,
                               let act = formatLiveActivity(toolName: "edit_file", arguments: ["path": firstPath], rawInput: nil) {
                                liveActivity = act
                            }
                        case "McpToolCall":
                            let tname = CoreKit.nonEmptyStr(item, "tool", "name") ?? CoreKit.nonEmptyStr(item, "server") ?? "tool"
                            liveActivity = truncateActivity("MCP \(tname)")
                        case "Error", "error":
                            hasError = true
                            let rawErr = CoreKit.nonEmptyStr(item, "message", "reason")
                            faultReason = rawErr.flatMap(ConversationDBStepDecoder.redactFaultReason) ?? "CODEX ERROR"
                        default:
                            break
                        }
                    }
                case "user_message":
                    if let txt = extractCodexUserText(fromPayload: pl) {
                        if firstPrompt == nil { firstPrompt = txt }
                        latestPrompt = txt
                    }
                    hasError = false
                    faultReason = nil
                case "token_count":
                    if let info = CoreKit.dict(pl, "info") {
                        readWindow(info)
                        usage.observe(info, kind: .legacyTokenCount, timestamp: ts)
                    }
                default:
                    break
                }
            default:
                break
            }
        }

        let safeTitle = firstPrompt.flatMap { raw -> String? in
            let s = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
            return s.isEmpty ? nil : s
        }
        let safeInstruction = (latestPrompt ?? firstPrompt).flatMap { raw -> String? in
            let s = ReplayLogic.sanitizeSessionTitle(raw, homeDir: homeDir)
            return s.isEmpty ? nil : s
        }
        let effectiveActivity = [lastEventTs, fileMtime].compactMap { $0 }.max()

        return CodexLiveSessionSummary(
            sessionId: sessionId,
            cwd: cwd,
            model: model,
            rawStatus: rawStatus,
            waitingFor: waitingFor,
            waitingToolName: waitingToolName,
            title: safeTitle,
            instruction: safeInstruction,
            contextUsedTokens: usage.used,
            contextWindowTokens: contextWindow,
            cacheHitRatio: usage.cacheRatio,
            lastActivityAt: effectiveActivity,
            lastModelResponseAt: usage.lastResponse,
            recentOutputSamples: usage.samples,
            liveActivity: liveActivity,
            hasError: hasError,
            faultReason: faultReason
        )
    }

    public enum SessionDotKind: Equatable, Sendable { case busy, waiting, doneUnseen, grey }
    public static func dotKind(status: SessionStatus, doneUnseen: Bool) -> SessionDotKind {
        switch status {
        case .busy: .busy
        case .waiting: .waiting
        case .idle, .shell, .unknown: doneUnseen ? .doneUnseen : .grey
        }
    }

    private static func sanitizeAppleScriptLiteral(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for s in raw.unicodeScalars where s.value >= 0x20 && s.value != 0x7F && s != "\"" {
            if s == "\\" { out.append("\\\\") } else { out.unicodeScalars.append(s) }
        }
        return out
    }
    public static func appleTerminalFocusScript(devTTY: String) -> String {
        let tty = sanitizeAppleScriptLiteral(devTTY)
        return """
        tell application "Terminal"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    if tty of t is "\(tty)" then
                        set selected of t to true
                        set index of w to 1
                        return "ok"
                    end if
                end repeat
            end repeat
        end tell
        return "notfound"
        """
    }
    public static func itermFocusScript(devTTY: String) -> String {
        let tty = sanitizeAppleScriptLiteral(devTTY)
        return """
        tell application "iTerm2"
            activate
            repeat with w in windows
                repeat with t in tabs of w
                    repeat with s in sessions of t
                        if tty of s is "\(tty)" then
                            select s
                            select t
                            select w
                            return "ok"
                        end if
                    end repeat
                end repeat
            end repeat
        end tell
        return "notfound"
        """
    }

    public static func justFinished(previous: [String: SessionStatus], current: [SessionInfo]) -> [String] {
        current.compactMap { s in
            guard !s.hasError, !s.needsAttention,
                  !s.isDelegatedChild,
                  let prev = previous[s.sessionId], (prev == .busy || prev == .waiting),
                  (s.status == .idle || s.status == .shell) else { return nil }
            return s.sessionId
        }
    }
    public static func stepDoneUnseen(prev: [String: SessionStatus], current: [SessionInfo], doneUnseen: [String: Double], seenAll: Bool, now: Double) -> (prev: [String: SessionStatus], doneUnseen: [String: Double]) {
        let cur = Dictionary(current.map { ($0.sessionId, $0.status) }, uniquingKeysWith: { _, b in b })
        guard !seenAll else { return (cur, [:]) }
        var next = doneUnseen
        for id in justFinished(previous: prev, current: current) { next[id] = now }
        let suppressed = Set(current.lazy.filter { $0.hasError || $0.needsAttention || $0.isDelegatedChild }.map(\.sessionId))
        for id in Array(next.keys) where cur[id] == nil || cur[id] == .busy || cur[id] == .waiting || suppressed.contains(id) { next.removeValue(forKey: id) }
        return (cur, next)
    }

    public static func justFinishedKeys(previous: [SessionKey: SessionStatus], current: [SessionInfo]) -> [SessionKey] {
        current.compactMap { s in
            guard !s.hasError, !s.needsAttention,
                  !s.isDelegatedChild,
                  let prev = previous[s.sessionKey], (prev == .busy || prev == .waiting),
                  (s.status == .idle || s.status == .shell) else { return nil }
            return s.sessionKey
        }
    }

    public static func stepDoneUnseenKeys(
        prev: [SessionKey: SessionStatus],
        current: [SessionInfo],
        doneUnseen: [SessionKey: Double],
        seenAll: Bool,
        now: Double
    ) -> (prev: [SessionKey: SessionStatus], doneUnseen: [SessionKey: Double]) {
        let cur = Dictionary(current.map { ($0.sessionKey, $0.status) }, uniquingKeysWith: { _, b in b })
        guard !seenAll else { return (cur, [:]) }
        var next = doneUnseen
        for key in justFinishedKeys(previous: prev, current: current) { next[key] = now }
        let suppressed = Set(current.lazy.filter { $0.hasError || $0.needsAttention || $0.isDelegatedChild }.map(\.sessionKey))
        for key in Array(next.keys) where cur[key] == nil || cur[key] == .busy || cur[key] == .waiting || suppressed.contains(key) {
            next.removeValue(forKey: key)
        }
        return (cur, next)
    }
    public static func matchWeztermPaneId(devTTY: String, jsonString: String) -> String? {
        let trimmed = CoreKit.trim(devTTY)
        let bare = trimmed.hasPrefix("/dev/") ? String(trimmed.dropFirst(5)) : trimmed
        guard !bare.isEmpty, let data = jsonString.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let hit = rows.first {
            guard let t = $0["tty_name"] as? String else { return false }
            return t == trimmed || t == bare || t.hasSuffix("/\(bare)") || t.hasSuffix(bare)
        }
        return hit?["pane_id"].map { "\($0)" }
    }
}

public enum DelegationActionVerificationResult: Equatable, Sendable {
    case verifiedCopy(command: String)
    case verifiedJumpParent(parentKey: SessionKey)
    case verifiedFocusChild(childSessionKey: SessionKey)
    case verifiedOpenReplay(target: ReplayDelegationTarget, item: DelegationItem)
    case stale(reason: String)

    public var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
}

extension SessionLogic {
    public static func verifiedCodexThreadURL(
        key: DelegationKey, fingerprint: DelegationActionFingerprint, currentResolution: DelegationResolution,
        enabledSources: Set<AgentSource>, sourceAuthEpoch: UInt64
    ) -> URL? {
        guard fingerprint.sourceAuthEpoch == sourceAuthEpoch, enabledSources.contains(.codex),
              let current = currentResolution.itemByKey[key], fingerprint.matches(current) else { return nil }
        return current.codexThreadURL
    }

    static func resolvedCopyCommand(for item: DelegationItem, action: LiveCopyAction) -> String? {
        switch action {
        case .watch: return item.watchCommand
        case .steer: return item.steerCommand
        case .takeover:
            if case .copyTakeover(let cmd) = item.actionCapability { return cmd }
            return nil
        case .resume:
            if case .copyResume(let cmd) = item.actionCapability { return cmd }
            return nil
        case .handoffOnly:
            if case .copyHandoffOnly(let cmd) = item.actionCapability { return cmd }
            return item.handoffOnlyCommand
        case .compact:
            return nil
        }
    }

    /// Re-verifies full immutable `DelegationActionFingerprint` against live `DelegationResolution`
    /// & `enabledSources` before copying any delegation command.
    public static func verifyDelegationCopyAction(
        fingerprint expected: DelegationActionFingerprint,
        action: LiveCopyAction,
        currentResolution: DelegationResolution,
        enabledSources: Set<AgentSource>
    ) -> DelegationActionVerificationResult {
        guard let current = currentResolution.itemByKey[expected.key],
              expected.matches(current) else {
            return .stale(reason: "taskUpdated")
        }
        if current.parentSessionKey == nil && !enabledSources.contains(current.childSource) {
            return .stale(reason: "taskUpdated")
        }
        guard let liveCmd = resolvedCopyCommand(for: current, action: action) else {
            return .stale(reason: "taskUpdated")
        }
        if let expectedCmd = expected.expectedCommand, expectedCmd != liveCmd {
            return .stale(reason: "taskUpdated")
        }
        return .verifiedCopy(command: liveCmd)
    }

    public static func verifyDelegationCopyAction(
        expected: DelegationItem,
        action: LiveCopyAction,
        currentResolution: DelegationResolution,
        enabledSources: Set<AgentSource>
    ) -> DelegationActionVerificationResult {
        verifyDelegationCopyAction(
            fingerprint: DelegationActionFingerprint(
                item: expected,
                expectedCommand: resolvedCopyCommand(for: expected, action: action)
            ),
            action: action,
            currentResolution: currentResolution,
            enabledSources: enabledSources
        )
    }

    /// Re-verifies full fingerprint & live parent presence before secondary-focusing parent AGY session.
    public static func verifyDelegationJumpParent(
        fingerprint expected: DelegationActionFingerprint,
        currentResolution: DelegationResolution
    ) -> DelegationActionVerificationResult {
        guard let current = currentResolution.itemByKey[expected.key],
              expected.matches(current),
              let pk = current.parentSessionKey,
              currentResolution.sessions.contains(where: { $0.sessionKey == pk }) else {
            return .stale(reason: "taskUpdated")
        }
        return .verifiedJumpParent(parentKey: pk)
    }

    public static func verifyDelegationJumpParent(
        expected: DelegationItem,
        currentResolution: DelegationResolution
    ) -> DelegationActionVerificationResult {
        verifyDelegationJumpParent(
            fingerprint: expected.actionFingerprint,
            currentResolution: currentResolution
        )
    }

    /// Re-verifies full fingerprint, live match, and source authorization before secondary-focusing interactive child.
    public static func verifyDelegationFocusChild(
        fingerprint expected: DelegationActionFingerprint,
        currentResolution: DelegationResolution,
        enabledSources: Set<AgentSource>
    ) -> DelegationActionVerificationResult {
        guard let current = currentResolution.itemByKey[expected.key],
              expected.matches(current),
              current.kind == .matchedLive,
              let ck = current.childSessionKey,
              currentResolution.sessions.contains(where: { $0.sessionKey == ck }) else {
            return .stale(reason: "taskUpdated")
        }
        if current.parentSessionKey == nil && !enabledSources.contains(current.childSource) {
            return .stale(reason: "taskUpdated")
        }
        return .verifiedFocusChild(childSessionKey: ck)
    }

    /// Re-verifies full fingerprint and builds the targeted AGY combined Replay jump (root first, verified parent fallback).
    public static func verifyDelegationReplayTarget(
        fingerprint expected: DelegationActionFingerprint,
        currentResolution: DelegationResolution,
        enabledSources: Set<AgentSource>
    ) -> DelegationActionVerificationResult {
        guard let current = currentResolution.itemByKey[expected.key],
              expected.matches(current) else {
            return .stale(reason: "taskUpdated")
        }
        if current.parentSessionKey == nil && !enabledSources.contains(current.childSource) {
            return .stale(reason: "taskUpdated")
        }
        let primaryId = current.rootSessionKey?.replayMissionId ?? current.parentSessionKey?.replayMissionId
        let fallbackId: String? = {
            guard let p = current.parentSessionKey?.replayMissionId, p != primaryId else { return nil }
            return p
        }()
        let standaloneId: String? = {
            guard enabledSources.contains(current.childSource),
                  let tid = current.verifiedThreadId,
                  !isSyntheticTemporarySessionId(tid) else { return nil }
            let key = ReplayLogic.replaySessionKey(source: current.childSource, sessionId: tid)
            return key.isEmpty ? nil : key
        }()
        let target = ReplayDelegationTarget(
            delegationKey: current.key,
            primaryMissionId: primaryId,
            fallbackMissionId: fallbackId,
            standaloneChildMissionId: standaloneId
        )
        return .verifiedOpenReplay(target: target, item: current)
    }

    public static func verifyDelegationReplayTarget(
        expected: DelegationItem,
        currentResolution: DelegationResolution,
        enabledSources: Set<AgentSource>
    ) -> DelegationActionVerificationResult {
        verifyDelegationReplayTarget(
            fingerprint: expected.actionFingerprint,
            currentResolution: currentResolution,
            enabledSources: enabledSources
        )
    }
}

public struct JumpRequestGate: Equatable, Sendable {
    public private(set) var latestGeneration = 0
    public init() {}
    public mutating func beginRequest() -> Int {
        latestGeneration += 1
        return latestGeneration
    }
    public func isLatest(_ generation: Int) -> Bool { generation == latestGeneration }
}

// MARK: - Read-only delegation preview (app-server stream and exec events)

public struct DelegationStreamPreviewEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case command = "CMD", fileChange = "EDIT", agent = "AGENT", reasoning = "THINK"
        case plan = "PLAN", steer = "STEER", status = "TURN"
    }

    public let id: Int
    public let kind: Kind
    public let summary: String
    public let timestamp: Date?
}

extension SessionLogic {
    public static func parseDelegationStreamTail(data: Data, maxEntries: Int = 5) -> [DelegationStreamPreviewEntry] {
        parseDelegationStreamTail(data: data, maxEntries: maxEntries, round: nil)
    }

    static func parseDelegationStreamTail(
        data: Data, maxEntries: Int, round: Int?
    ) -> [DelegationStreamPreviewEntry] {
        guard maxEntries > 0 else { return [] }
        typealias Entry = DelegationStreamPreviewEntry
        var structured: [Entry] = []
        var deltas: [Entry] = []
        var pending: (kind: Entry.Kind, id: String?, offset: Int, text: String, ts: Date?)?

        func entry(_ kind: Entry.Kind, _ raw: String?, _ offset: Int, _ ts: Date?) -> Entry? {
            guard let cleaned = TranscriptParse.cleaned(raw) else { return nil }
            let text = String(cleaned.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            let summary = ReplayLogic.sanitizeSessionTitle(text)
            guard !summary.isEmpty else { return nil }
            let low = summary.lowercased()
            let sensitive = ["bearer ", "password", "api_key", "api-key", "token=", "sk-", "ghp_", "secret="]
                .contains(where: low.contains)
            return Entry(id: offset, kind: kind, summary: sensitive ? "•••" : truncateActivity(summary, maxLen: 88), timestamp: ts)
        }
        func flush() {
            if let p = pending, let result = entry(p.kind, p.text, p.offset, p.ts) { deltas.append(result) }
            pending = nil
        }

        // Each line is independent. Invalid fragments at either end cannot poison the tail.
        for line in data.split(separator: 10) {
            guard let event = CoreKit.jsonDict(Data(line)), let type = event["type"] as? String,
                  round == nil || event["round"] == nil || parseStrictInt(event["round"]) == round else {
                flush()
                continue
            }
            let ts = AppDate.parseISO8601(CoreKit.str(event, "ts", "timestamp"))
            if structured.isEmpty, type == "agent_message.delta" || type == "reasoning.delta" {
                let kind: Entry.Kind = type == "reasoning.delta" ? .reasoning : .agent
                let id = event["itemId"] as? String
                if pending?.kind != kind || pending?.id != id {
                    flush()
                    pending = (kind, id, line.startIndex, "", ts)
                }
                pending?.text += event["delta"] as? String ?? ""
                continue
            }
            flush()
            let kind: Entry.Kind
            let raw: String?
            switch type {
            case "item.started", "item.completed", "item.updated":
                guard let item = event["item"] as? [String: Any] else { continue }
                switch CoreKit.str(item, "type") {
                case "commandExecution", "command_execution":
                    kind = .command
                    raw = formatLiveActivity(toolName: "exec", arguments: item)
                case "fileChange", "file_change":
                    kind = .fileChange
                    let changes = item["changes"] as? [[String: Any]]
                    let path = CoreKit.str(changes?.first, "path") ?? CoreKit.str(item, "path")
                    raw = path.flatMap(safeActivityFileName) ?? "•••"
                case "agentMessage", "agent_message":
                    kind = .agent
                    raw = CoreKit.str(item, "text", "message")
                case "reasoning":
                    kind = .reasoning
                    raw = CoreKit.str(item, "text", "summary") ?? (item["summary"] as? [String])?.first
                case "mcpToolCall", "mcp_tool_call":
                    kind = .command
                    raw = "MCP " + (CoreKit.str(item, "tool", "name").flatMap { safeActivityToken($0) } ?? "•••")
                case "todo_list", "plan":
                    kind = .plan
                    raw = CoreKit.str(item, "text") ?? CoreKit.str((item["items"] as? [[String: Any]])?.first, "text")
                default: continue
                }
            case "plan.delta", "plan.updated", "turn.plan.updated":
                kind = .plan
                let steps = event["plan"] as? [[String: Any]] ?? []
                let step = steps.first { $0["status"] as? String == "inProgress" } ?? steps.first
                raw = CoreKit.str(step, "step", "text") ?? CoreKit.str(event, "delta", "explanation", "plan")
            case "turn.completed", "turn.failed":
                kind = .status
                raw = type
            case _ where type == "steer" || type == "turn.steered" || type.hasPrefix("steer."):
                kind = .steer
                // The supervisor's message can contain private instructions. Show the marker only.
                raw = event["ok"] as? Bool == false ? "steer.failed" : type
            default: continue
            }
            if let result = entry(kind, raw, line.startIndex, ts) { structured.append(result) }
        }
        flush()
        return Array((structured.isEmpty ? deltas : structured).suffix(maxEntries))
    }
}
