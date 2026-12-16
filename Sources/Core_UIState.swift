import Foundation

// Interactive UI state machines: Sessions deck/keys, cursor stack, focus arbiters,
// chart inspection, panel height, bounded LRU, animation gate & tab transitions.
public enum SessionDeckMode: String, CaseIterable, Equatable, Sendable { case live, blackBox }

// MARK: - Stage 2 Typed Live Row Keys, Layout Signature & Projection

public enum LiveRowKey: Hashable, Equatable, Sendable {
    case root(SessionKey)
    case delegation(DelegationKey)
    case more(parentKey: SessionKey)

    public var rootSessionKey: SessionKey? {
        if case .root(let k) = self { return k }
        return nil
    }

    public var delegationKey: DelegationKey? {
        if case .delegation(let k) = self { return k }
        return nil
    }

    public var moreParentKey: SessionKey? {
        if case .more(let k) = self { return k }
        return nil
    }
}

public enum LiveCopyAction: String, Codable, Equatable, Hashable, Sendable {
    case watch
    case steer
    case takeover
    case resume
    case handoffOnly
    case compact
}

public enum DelegationRowAction: Equatable, Sendable {
    case parent, codex, copy(LiveCopyAction), starting, none
}

extension DelegationItem {
    public func rowAction(codexAvailable: Bool) -> DelegationRowAction {
        if state.needsParentInput || kind == .needParentInput {
            return parentSessionKey != nil ? .parent : .none
        }
        if codexAvailable, codexThreadURL != nil { return .codex }
        if backend == "app-server", watchCommand != nil { return .copy(.watch) }
        switch actionCapability {
        case .jumpParent: return .parent
        case .copyTakeover: return .copy(.takeover)
        case .copyResume: return .copy(.resume)
        case .copyHandoffOnly: return .copy(.handoffOnly)
        case .awaitingThread: return .starting
        case .none: return .none
        }
    }

    public var phaseCue: String? {
        guard state == .running else { return nil }
        switch phase {
        case "thinking": return "THINK"
        case "executing_command": return "CMD"
        case "editing_files": return "EDIT"
        case "responding": return "REPLY"
        case "finalizing": return "FINAL"
        case "planning": return "PLAN"
        default: return nil
        }
    }
}

public enum LiveCopyOutcome: String, Codable, Equatable, Hashable, Sendable {
    case copied
    case failed
    case taskUpdated
}

public struct LiveCopyFeedback: Equatable, Hashable, Sendable {
    public let rowKey: LiveRowKey
    public let action: LiveCopyAction
    public let outcome: LiveCopyOutcome
    public let generation: Int

    public init(rowKey: LiveRowKey, action: LiveCopyAction, outcome: LiveCopyOutcome, generation: Int) {
        (self.rowKey, self.action, self.outcome, self.generation) = (rowKey, action, outcome, generation)
    }
}

public struct LiveFilterCounts: Equatable, Sendable {
    public let all: Int
    public let running: Int
    public let waiting: Int
    public let done: Int

    public init(all: Int = 0, running: Int = 0, waiting: Int = 0, done: Int = 0) {
        (self.all, self.running, self.waiting, self.done) = (max(0, all), max(0, running), max(0, waiting), max(0, done))
    }
}

/// Strictly finite height-cache key for the Live Sessions tab (zero unbounded IDs, rounds, timestamps, hover, or copy cues).
public struct LiveLayoutSignature: Hashable, Equatable, Sendable {
    public let filter: SessionStatusFilter
    public let isEmpty: Bool
    public let hasAnyDelegation: Bool
    public let sectionBucket: Int       // 0...4
    public let parentRowBucket: Int     // 0...6
    public let childRowBucket: Int      // 0...6
    public let tallChildRowBucket: Int  // 0...6 (44pt 2-line child rows: large/accessibility text or round >= 100)
    public let moreRowBucket: Int       // 0...2
    public let hasExpandedDetail: Bool
    public let hasExpandedOrphanDetail: Bool
    public let hasExpandedMore: Bool
    public let isOverflow: Bool
    public let viewportHeightBucket: Int // 0 (<360pt), 1 (360..<520pt), 2 (>=520pt)

    public static let empty = LiveLayoutSignature(
        filter: .all, isEmpty: true, hasAnyDelegation: false,
        sectionBucket: 0, parentRowBucket: 0, childRowBucket: 0, tallChildRowBucket: 0, moreRowBucket: 0,
        hasExpandedDetail: false, hasExpandedOrphanDetail: false, hasExpandedMore: false, isOverflow: false, viewportHeightBucket: 2
    )

    public var hasTransientLayoutState: Bool {
        hasExpandedDetail || hasExpandedOrphanDetail || hasExpandedMore
    }

    public var shouldPersistSharedHeight: Bool {
        filter == .all && !hasTransientLayoutState
    }

    public static func bucketForAvailableListHeight(_ heightPt: Double?) -> Int {
        guard let h = heightPt, h.isFinite, h > 0 else { return 2 }
        if h < 360.0 { return 0 }
        if h < 520.0 { return 1 }
        return 2
    }

    public init(
        filter: SessionStatusFilter,
        isEmpty: Bool,
        hasAnyDelegation: Bool,
        sectionBucket: Int,
        parentRowBucket: Int,
        childRowBucket: Int,
        tallChildRowBucket: Int = 0,
        moreRowBucket: Int,
        hasExpandedDetail: Bool,
        hasExpandedOrphanDetail: Bool = false,
        hasExpandedMore: Bool,
        isOverflow: Bool,
        viewportHeightBucket: Int = 2
    ) {
        self.filter = filter
        self.isEmpty = isEmpty
        self.hasAnyDelegation = hasAnyDelegation
        self.hasExpandedDetail = hasExpandedDetail
        self.hasExpandedOrphanDetail = hasExpandedOrphanDetail
        self.hasExpandedMore = hasExpandedMore
        self.viewportHeightBucket = min(2, max(0, viewportHeightBucket))
        if isEmpty {
            self.sectionBucket = 0
            self.parentRowBucket = 0
            self.childRowBucket = 0
            self.tallChildRowBucket = 0
            self.moreRowBucket = 0
            self.isOverflow = false
        } else if isOverflow {
            self.sectionBucket = 4
            self.parentRowBucket = 6
            self.childRowBucket = 6
            self.tallChildRowBucket = 6
            self.moreRowBucket = 2
            self.isOverflow = true
        } else {
            self.sectionBucket = min(4, max(0, sectionBucket))
            self.parentRowBucket = min(6, max(0, parentRowBucket))
            let clampedChild = min(6, max(0, childRowBucket))
            self.childRowBucket = clampedChild
            self.tallChildRowBucket = min(clampedChild, max(0, tallChildRowBucket))
            self.moreRowBucket = min(2, max(0, moreRowBucket))
            self.isOverflow = false
        }
    }
}

public struct LiveRootGroupProjection: Equatable, Identifiable, Sendable {
    public var id: SessionKey { session.sessionKey }
    public let session: SessionInfo
    public let originalParentState: OriginalParentState
    public let allChildren: [DelegationItem]
    public let visibleChildren: [DelegationItem]
    public let hiddenOrdinaryCount: Int
    public let canCollapseMore: Bool
    public let isAttentionPromoted: Bool
    public let isDoneUnseen: Bool
    public let workspaceLabel: String
    /// Non-nil iff this root row represents an authorized orphan delegation (no live parent).
    public let orphanDelegation: DelegationItem?

    /// True when this parent has at least one exited `need_parent_input` child without a standalone Radar node (P1-1 Radar cue).
    public var hasExitedNeedParentInputChild: Bool {
        allChildren.contains { $0.kind == .needParentInput && $0.childSessionKey == nil }
    }

    public init(
        session: SessionInfo,
        originalParentState: OriginalParentState,
        allChildren: [DelegationItem],
        visibleChildren: [DelegationItem],
        hiddenOrdinaryCount: Int,
        canCollapseMore: Bool,
        isAttentionPromoted: Bool,
        isDoneUnseen: Bool,
        workspaceLabel: String,
        orphanDelegation: DelegationItem? = nil
    ) {
        self.session = session
        self.originalParentState = originalParentState
        self.allChildren = allChildren
        self.visibleChildren = visibleChildren
        self.hiddenOrdinaryCount = max(0, hiddenOrdinaryCount)
        self.canCollapseMore = canCollapseMore
        self.isAttentionPromoted = isAttentionPromoted
        self.isDoneUnseen = isDoneUnseen
        self.workspaceLabel = workspaceLabel
        self.orphanDelegation = orphanDelegation
    }
}

public struct LiveWorkspaceSection: Equatable, Identifiable, Sendable {
    public var id: String { cwd }
    public let cwd: String
    public let label: String
    public let groups: [LiveRootGroupProjection]

    public init(cwd: String, label: String, groups: [LiveRootGroupProjection]) {
        (self.cwd, self.label, self.groups) = (cwd, label, groups)
    }
}

public struct LiveProjection: Equatable, Sendable {
    public static let defaultVisibleOrdinaryChildrenPerParent = 2
    public static let overflowEstimatedHeightPt = 520

    public let filter: SessionStatusFilter
    public let attentionGroups: [LiveRootGroupProjection]
    public let workspaceSections: [LiveWorkspaceSection]
    public let orderedRowKeys: [LiveRowKey]
    public let visibleRootKeys: Set<SessionKey>
    public let visibleDelegationKeys: Set<DelegationKey>
    public let radarInteractiveKeys: Set<SessionKey>
    public let radarNodeToVisibleRow: [SessionKey: LiveRowKey]
    public let parentKeyByRowKey: [LiveRowKey: SessionKey]
    public let delegationByKey: [DelegationKey: DelegationItem]
    public let rootGroupByKey: [SessionKey: LiveRootGroupProjection]
    public let filterCounts: LiveFilterCounts
    public let hasAnyDelegation: Bool
    public let totalTopLevelCount: Int
    public let layoutSignature: LiveLayoutSignature

    public static let empty = LiveProjection(
        filter: .all,
        attentionGroups: [],
        workspaceSections: [],
        orderedRowKeys: [],
        visibleRootKeys: [],
        visibleDelegationKeys: [],
        radarInteractiveKeys: [],
        radarNodeToVisibleRow: [:],
        parentKeyByRowKey: [:],
        delegationByKey: [:],
        rootGroupByKey: [:],
        filterCounts: LiveFilterCounts(),
        hasAnyDelegation: false,
        totalTopLevelCount: 0,
        layoutSignature: .empty
    )

    public init(
        filter: SessionStatusFilter,
        attentionGroups: [LiveRootGroupProjection],
        workspaceSections: [LiveWorkspaceSection],
        orderedRowKeys: [LiveRowKey],
        visibleRootKeys: Set<SessionKey>,
        visibleDelegationKeys: Set<DelegationKey>,
        radarInteractiveKeys: Set<SessionKey>,
        radarNodeToVisibleRow: [SessionKey: LiveRowKey],
        parentKeyByRowKey: [LiveRowKey: SessionKey],
        delegationByKey: [DelegationKey: DelegationItem],
        rootGroupByKey: [SessionKey: LiveRootGroupProjection],
        filterCounts: LiveFilterCounts,
        hasAnyDelegation: Bool,
        totalTopLevelCount: Int,
        layoutSignature: LiveLayoutSignature
    ) {
        self.filter = filter
        self.attentionGroups = attentionGroups
        self.workspaceSections = workspaceSections
        self.orderedRowKeys = orderedRowKeys
        self.visibleRootKeys = visibleRootKeys
        self.visibleDelegationKeys = visibleDelegationKeys
        self.radarInteractiveKeys = radarInteractiveKeys
        self.radarNodeToVisibleRow = radarNodeToVisibleRow
        self.parentKeyByRowKey = parentKeyByRowKey
        self.delegationByKey = delegationByKey
        self.rootGroupByKey = rootGroupByKey
        self.filterCounts = filterCounts
        self.hasAnyDelegation = hasAnyDelegation
        self.totalTopLevelCount = totalTopLevelCount
        self.layoutSignature = layoutSignature
    }

    public static func build(
        resolution: DelegationResolution,
        labels: [String: String],
        doneUnseenKeys: Set<SessionKey>,
        filter: SessionStatusFilter,
        expandedMoreParents: Set<SessionKey> = [],
        expandedDetailKey: DelegationKey? = nil,
        expandedOrphanKey: SessionKey? = nil,
        selectedRowKey: LiveRowKey? = nil,
        revealedDelegationKey: DelegationKey? = nil,
        maxOrdinaryChildrenPerParent: Int = LiveProjection.defaultVisibleOrdinaryChildrenPerParent,
        availableListHeightPt: Double? = nil,
        usesLargeTypeForChildren: Bool = false
    ) -> LiveProjection {
        let cap = max(1, maxOrdinaryChildrenPerParent)
        let topLevel = SessionLogic.topLevelSessions(resolution.sessions)
        let hasAnyDelegation = resolution.hasAnyActiveDelegation

        func effectiveRootState(for s: SessionInfo) -> OriginalParentState {
            // P0-07: For orphan delegation roots, use reconciled fault/stall/status rather than raw pre-reconciliation state.
            if resolution.orphanBySessionKey[s.sessionKey] != nil {
                return OriginalParentState(from: s)
            }
            return resolution.originalParentStates[s.sessionKey] ?? OriginalParentState(from: s)
        }
        func rawChildren(for s: SessionInfo) -> [DelegationItem] {
            resolution.delegationsByParent[s.sessionKey] ?? []
        }
        func matchesAttention(_ s: SessionInfo) -> Bool {
            if let orphan = resolution.orphanBySessionKey[s.sessionKey] {
                return orphan.urgency != .none || s.needsAttention
            }
            return s.needsAttention
        }
        func matchesRunning(_ s: SessionInfo) -> Bool {
            if let orphan = resolution.orphanBySessionKey[s.sessionKey] {
                return orphan.isRunningOrStalled
            }
            let orig = effectiveRootState(for: s)
            return orig.status == .busy || rawChildren(for: s).contains(where: \.isRunningOrStalled)
        }

        let runningCount = topLevel.filter(matchesRunning).count
        let waitingCount = topLevel.filter(matchesAttention).count
        let doneCount = topLevel.filter { doneUnseenKeys.contains($0.sessionKey) }.count
        let filterCounts = LiveFilterCounts(all: topLevel.count, running: runningCount, waiting: waitingCount, done: doneCount)

        let selectedDelegationKey = selectedRowKey?.delegationKey
        let pinnedKeys: Set<DelegationKey> = Set([expandedDetailKey, revealedDelegationKey, selectedDelegationKey].compactMap { $0 })

        func makeRootProjection(_ s: SessionInfo, isAttentionPromoted: Bool) -> LiveRootGroupProjection {
            let sk = s.sessionKey
            let orig = effectiveRootState(for: s)
            let unfilteredKids = rawChildren(for: s)
            let matchedKids: [DelegationItem] = {
                switch filter {
                case .all:     return unfilteredKids
                case .waiting: return unfilteredKids.filter { $0.urgency != .none }
                case .running: return unfilteredKids.filter(\.isRunningOrStalled)
                case .done:    return []
                }
            }()
            let urgentKids = matchedKids.filter { $0.urgency != .none }
            let ordinaryKids = matchedKids.filter { $0.urgency == .none }
            let isExpanded = expandedMoreParents.contains(sk)
            let visibleOrdinary: [DelegationItem]
            if isExpanded || ordinaryKids.count <= cap {
                visibleOrdinary = ordinaryKids
            } else {
                visibleOrdinary = ordinaryKids.enumerated().compactMap { idx, item in
                    (idx < cap || pinnedKeys.contains(item.key)) ? item : nil
                }
            }
            let hiddenOrdinary = max(0, ordinaryKids.count - visibleOrdinary.count)
            let canCollapseMore = isExpanded && ordinaryKids.count > cap
            let wsLabel = labels[s.cwd] ?? SessionLogic.basename(s.cwd)
            return LiveRootGroupProjection(
                session: s,
                originalParentState: orig,
                allChildren: matchedKids,
                visibleChildren: urgentKids + visibleOrdinary,
                hiddenOrdinaryCount: hiddenOrdinary,
                canCollapseMore: canCollapseMore,
                isAttentionPromoted: isAttentionPromoted,
                isDoneUnseen: doneUnseenKeys.contains(sk),
                workspaceLabel: wsLabel,
                orphanDelegation: resolution.orphanBySessionKey[sk]
            )
        }

        func attentionRank(_ s: SessionInfo) -> Int {
            let orig = effectiveRootState(for: s)
            if orig.status == .waiting && orig.waitReason == .needsConfirmation { return 5 }
            let kids = rawChildren(for: s)
            if kids.contains(where: { $0.urgency == .error })
                || resolution.orphanBySessionKey[s.sessionKey]?.urgency == .error
                || s.isFaultedDelegationRoot { return 4 }
            if kids.contains(where: { $0.urgency == .stalled }) || orig.isStalled { return 3 }
            if orig.status == .waiting { return 2 }
            if kids.contains(where: { $0.urgency == .waiting }) { return 1 }
            return 0
        }

        // P1-6: Stable root ordering independent of heartbeat `updatedAt` ticks so rows never shuffle live.
        func stableSessionTieOrder(_ a: SessionInfo, _ b: SessionInfo) -> Bool {
            let as0 = a.startedAt ?? Double.greatestFiniteMagnitude
            let bs0 = b.startedAt ?? Double.greatestFiniteMagnitude
            if as0 != bs0 { return as0 < bs0 }
            if a.source != b.source { return a.source.rawValue < b.source.rawValue }
            return a.sessionId < b.sessionId
        }
        func stableRootOrder(_ a: SessionInfo, _ b: SessionInfo) -> Bool {
            let ab = (a.status == .busy), bb = (b.status == .busy)
            if ab != bb { return ab }
            return stableSessionTieOrder(a, b)
        }

        let attentionSessions: [SessionInfo]
        let workspacePool: [SessionInfo]
        switch filter {
        case .all:
            attentionSessions = topLevel.filter(matchesAttention)
            workspacePool = topLevel.filter { !matchesAttention($0) }
        case .waiting:
            attentionSessions = topLevel.filter(matchesAttention)
            workspacePool = []
        case .running:
            attentionSessions = []
            workspacePool = topLevel.filter(matchesRunning)
        case .done:
            attentionSessions = []
            workspacePool = topLevel.filter { doneUnseenKeys.contains($0.sessionKey) }
        }

        let sortedAttention = attentionSessions.sorted { a, b in
            let ra = attentionRank(a), rb = attentionRank(b)
            if ra != rb { return ra > rb }
            return stableSessionTieOrder(a, b)
        }
        let attentionGroups = sortedAttention.map { makeRootProjection($0, isAttentionPromoted: true) }

        var byCwd: [String: [SessionInfo]] = [:]
        for s in workspacePool {
            byCwd[s.cwd, default: []].append(s)
        }
        let sortedCwds = byCwd.keys.sorted { ca, cb in
            let la = byCwd[ca] ?? [], lb = byCwd[cb] ?? []
            let aBusy = la.contains { $0.status == .busy }, bBusy = lb.contains { $0.status == .busy }
            if aBusy != bBusy { return aBusy }
            let aStart = la.compactMap(\.startedAt).min() ?? Double.greatestFiniteMagnitude
            let bStart = lb.compactMap(\.startedAt).min() ?? Double.greatestFiniteMagnitude
            if aStart != bStart { return aStart < bStart }
            return ca < cb
        }
        let workspaceSections: [LiveWorkspaceSection] = sortedCwds.map { cwd in
            let label = labels[cwd] ?? SessionLogic.basename(cwd)
            let members = (byCwd[cwd] ?? []).sorted(by: stableRootOrder)
            let rootGroups = members.map { makeRootProjection($0, isAttentionPromoted: false) }
            return LiveWorkspaceSection(cwd: cwd, label: label, groups: rootGroups)
        }

        var orderedRowKeys: [LiveRowKey] = []
        var visibleRootKeys = Set<SessionKey>()
        var visibleDelegationKeys = Set<DelegationKey>()
        var radarInteractiveKeys = Set<SessionKey>()
        var radarNodeToVisibleRow: [SessionKey: LiveRowKey] = [:]
        var parentKeyByRowKey: [LiveRowKey: SessionKey] = [:]
        var delegationByKey: [DelegationKey: DelegationItem] = [:]
        var rootGroupByKey: [SessionKey: LiveRootGroupProjection] = [:]

        var visibleParentCount = 0
        var visibleChildCount = 0
        var visibleTallChildCount = 0
        var moreRowCount = 0

        func ingestGroup(_ g: LiveRootGroupProjection) {
            let rk = g.session.sessionKey
            let rootRow = LiveRowKey.root(rk)
            orderedRowKeys.append(rootRow)
            visibleRootKeys.insert(rk)
            rootGroupByKey[rk] = g
            radarInteractiveKeys.insert(rk)
            radarNodeToVisibleRow[rk] = rootRow
            visibleParentCount += 1

            var visChildKeys = Set<DelegationKey>()
            for child in g.visibleChildren {
                let cRow = LiveRowKey.delegation(child.key)
                orderedRowKeys.append(cRow)
                visibleDelegationKeys.insert(child.key)
                visChildKeys.insert(child.key)
                parentKeyByRowKey[cRow] = rk
                delegationByKey[child.key] = child
                visibleChildCount += 1
                if usesLargeTypeForChildren || child.round >= 100 {
                    visibleTallChildCount += 1
                }
                if let ck = child.childSessionKey {
                    radarInteractiveKeys.insert(ck)
                    radarNodeToVisibleRow[ck] = cRow
                }
            }
            // Collapsed (non-visible) children matching the filter remain interactive on Radar
            // and map hover to their visible parent row.
            for child in g.allChildren where !visChildKeys.contains(child.key) {
                delegationByKey[child.key] = child
                if let ck = child.childSessionKey {
                    radarInteractiveKeys.insert(ck)
                    radarNodeToVisibleRow[ck] = rootRow
                }
            }
            if g.hiddenOrdinaryCount > 0 {
                let mRow = LiveRowKey.more(parentKey: rk)
                orderedRowKeys.append(mRow)
                parentKeyByRowKey[mRow] = rk
                moreRowCount += 1
            }
        }

        for g in attentionGroups { ingestGroup(g) }
        for sec in workspaceSections {
            for g in sec.groups { ingestGroup(g) }
        }

        let sectionCount = (attentionGroups.isEmpty ? 0 : 1) + workspaceSections.count
        let activeDetailVisible = expandedDetailKey.map { visibleDelegationKeys.contains($0) } ?? false
        let activeOrphanDetailVisible = expandedOrphanKey.map {
            visibleRootKeys.contains($0) && resolution.orphanBySessionKey[$0] != nil
        } ?? false
        let activeExpandedMore = !expandedMoreParents.intersection(visibleRootKeys).isEmpty
        let visibleCompactChildCount = max(0, visibleChildCount - visibleTallChildCount)
        let estHeight = sectionCount * 34
            + visibleParentCount * 42
            + visibleCompactChildCount * 32
            + visibleTallChildCount * 44
            + moreRowCount * 28
            + ((activeDetailVisible || activeOrphanDetailVisible) ? 96 : 0)
        let overflowThreshold = max(160.0, availableListHeightPt.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil } ?? Double(overflowEstimatedHeightPt))
        let signature = LiveLayoutSignature(
            filter: filter,
            isEmpty: topLevel.isEmpty || orderedRowKeys.isEmpty,
            hasAnyDelegation: hasAnyDelegation,
            sectionBucket: sectionCount,
            parentRowBucket: visibleParentCount,
            childRowBucket: visibleChildCount,
            tallChildRowBucket: visibleTallChildCount,
            moreRowBucket: moreRowCount,
            hasExpandedDetail: activeDetailVisible,
            hasExpandedOrphanDetail: activeOrphanDetailVisible,
            hasExpandedMore: activeExpandedMore,
            isOverflow: Double(estHeight) >= overflowThreshold,
            viewportHeightBucket: LiveLayoutSignature.bucketForAvailableListHeight(availableListHeightPt)
        )

        return LiveProjection(
            filter: filter,
            attentionGroups: attentionGroups,
            workspaceSections: workspaceSections,
            orderedRowKeys: orderedRowKeys,
            visibleRootKeys: visibleRootKeys,
            visibleDelegationKeys: visibleDelegationKeys,
            radarInteractiveKeys: radarInteractiveKeys,
            radarNodeToVisibleRow: radarNodeToVisibleRow,
            parentKeyByRowKey: parentKeyByRowKey,
            delegationByKey: delegationByKey,
            rootGroupByKey: rootGroupByKey,
            filterCounts: filterCounts,
            hasAnyDelegation: hasAnyDelegation,
            totalTopLevelCount: topLevel.count,
            layoutSignature: signature
        )
    }
}

/// Explicit selection lifecycle distinguishing first-time keyboard activation from invalidated selections (P0-06).
public enum LiveSelectionStatus: Hashable, Equatable, Sendable {
    case initialUnselected
    case selected(LiveRowKey)
    case selectionInvalidated

    public var rowKey: LiveRowKey? {
        if case .selected(let k) = self { return k }
        return nil
    }
}

public struct SessionDeckState: Equatable, Sendable {
    public var mode: SessionDeckMode
    public var filter: SessionStatusFilter
    public var selectedSessionId, hoveredSessionId: String?
    // Stage 2 typed row navigation, inline detail drawer, `.more` expansion & reveal state
    public var selectionStatus: LiveSelectionStatus
    public var selectedRowKey: LiveRowKey? {
        get { selectionStatus.rowKey }
        set {
            if let k = newValue {
                selectionStatus = .selected(k)
            } else if case .selected = selectionStatus {
                selectionStatus = .selectionInvalidated
            }
        }
    }
    public var hoveredRowKey: LiveRowKey?
    public var expandedMoreParents: Set<SessionKey>
    public var expandedDetailKey: DelegationKey?
    public var pendingScrollTarget: LiveRowKey?
    public var scrollTargetGeneration: Int
    public var copyFeedback: LiveCopyFeedback?
    public var copyFeedbackGeneration: Int

    public init(
        mode: SessionDeckMode = .live,
        filter: SessionStatusFilter = .all,
        selectedSessionId: String? = nil,
        hoveredSessionId: String? = nil,
        selectedRowKey: LiveRowKey? = nil,
        selectionStatus: LiveSelectionStatus? = nil,
        hoveredRowKey: LiveRowKey? = nil,
        expandedMoreParents: Set<SessionKey> = [],
        expandedDetailKey: DelegationKey? = nil,
        pendingScrollTarget: LiveRowKey? = nil,
        scrollTargetGeneration: Int = 0,
        copyFeedback: LiveCopyFeedback? = nil,
        copyFeedbackGeneration: Int = 0
    ) {
        self.mode = mode
        self.filter = filter
        self.selectedSessionId = selectedSessionId
        self.hoveredSessionId = hoveredSessionId
        if let explicitStatus = selectionStatus {
            self.selectionStatus = explicitStatus
        } else if let row = selectedRowKey {
            self.selectionStatus = .selected(row)
        } else {
            self.selectionStatus = .initialUnselected
        }
        self.hoveredRowKey = hoveredRowKey
        self.expandedMoreParents = expandedMoreParents
        self.expandedDetailKey = expandedDetailKey
        self.pendingScrollTarget = pendingScrollTarget
        self.scrollTargetGeneration = max(0, scrollTargetGeneration)
        self.copyFeedback = copyFeedback
        self.copyFeedbackGeneration = max(0, copyFeedbackGeneration)
    }
}

public enum SessionDeckEvent: Equatable, Sendable {
    // Legacy Stage 1 events (preserved for backwards compatibility)
    case setMode(SessionDeckMode), openBlackBox(preferredMissionId: String? = nil)
    case selectFilter(SessionStatusFilter, visibleIds: [String]), reconcileVisibleIds([String])
    case moveKeyboardSelection(delta: Int, visibleIds: [String]), activateSelected(visibleIds: [String])
    case setHoveredSession(String?, visibleIds: [String])

    // Stage 2 typed LiveProjection events
    case syncProjection(LiveProjection)
    case selectFilterProjected(SessionStatusFilter, projection: LiveProjection)
    case moveSelectionRow(delta: Int, projection: LiveProjection)
    case expandSelectionRow(projection: LiveProjection)
    case collapseSelectionRow(projection: LiveProjection)
    case activateSelectedRow(projection: LiveProjection)
    case activateRow(LiveRowKey, projection: LiveProjection)
    case toggleDetail(DelegationKey, projection: LiveProjection)
    case expandMore(parentKey: SessionKey, projection: LiveProjection)
    case collapseMore(parentKey: SessionKey, projection: LiveProjection)
    case revealDelegation(DelegationKey, parentKey: SessionKey?, isCurrentlyVisible: Bool)
    case requestDelegationAction(DelegationKey, projection: LiveProjection)
    case requestDelegationHandoffOnly(DelegationKey, projection: LiveProjection)
    case requestDelegationReplay(DelegationKey, projection: LiveProjection)
    case requestCopyCompact(SessionKey, projection: LiveProjection)
    case recordCopyFeedback(rowKey: LiveRowKey, action: LiveCopyAction, outcome: LiveCopyOutcome)
    case expireCopyFeedback(generation: Int)
    case clearScrollTarget
    /// Generation-checked scroll consumption (P0-08): ignores stale async callbacks from an older reveal.
    case consumeScrollTarget(generation: Int)
    case setHoveredRow(LiveRowKey?, projection: LiveProjection)
}

public enum SessionDeckEffect: Equatable, Sendable {
    // Legacy Stage 1 effects
    case jumpToSession(String), openBlackBox(preferredMissionId: String?)

    // Stage 2 typed effects
    case jumpToSessionKey(SessionKey)
    case revealRow(LiveRowKey)
    /// Carries full immutable fingerprint including expected command (P0-04).
    case copyDelegationCommand(fingerprint: DelegationActionFingerprint, action: LiveCopyAction)
    /// Secondary parent focus intent (P0-04/P0-05): re-verified, no markSeen, preserves panel open.
    case focusDelegationParent(fingerprint: DelegationActionFingerprint)
    case copyCompactCommand(sessionKey: SessionKey)
    /// Re-verified targeted Replay jump (P0-04): does NOT mutate deck mode until SessionStore verifies live target!
    case openBlackBoxForDelegation(fingerprint: DelegationActionFingerprint)
    case scheduleCopyFeedbackClear(generation: Int, after: TimeInterval)
}

public enum SessionDeckMachine {
    public static let copyFeedbackDuration: TimeInterval = 1.5

    @discardableResult
    public static func reduce(_ state: inout SessionDeckState, event: SessionDeckEvent) -> [SessionDeckEffect] {
        switch event {
        case .setMode(let target):
            guard state.mode != target else { return [] }
            state.mode = target
            guard target == .blackBox else { return [] }
            state.hoveredSessionId = nil
            state.hoveredRowKey = nil
            if state.pendingScrollTarget != nil {
                state.pendingScrollTarget = nil
                state.scrollTargetGeneration += 1
            }
            return [.openBlackBox(preferredMissionId: nil)]

        case .openBlackBox(let pref):
            state.mode = .blackBox
            state.hoveredSessionId = nil
            state.hoveredRowKey = nil
            if state.pendingScrollTarget != nil {
                state.pendingScrollTarget = nil
                state.scrollTargetGeneration += 1
            }
            return [.openBlackBox(preferredMissionId: (pref?.isEmpty == false) ? pref : nil)]

        case .selectFilter(let f, let ids):
            state.filter = f
            reconcile(&state, visibleIds: ids)
            return []

        case .reconcileVisibleIds(let ids):
            reconcile(&state, visibleIds: ids)
            return []

        case .moveKeyboardSelection(let delta, let ids):
            guard state.mode == .live else { return [] }
            state.selectedSessionId = SessionNavLogic.moveSelection(currentId: state.selectedSessionId, orderedIds: ids, delta: delta)
            return []

        case .activateSelected(let ids):
            guard state.mode == .live else { return [] }
            reconcile(&state, visibleIds: ids)
            return (state.selectedSessionId ?? ids.first).map { [.jumpToSession($0)] } ?? []

        case .setHoveredSession(let sid, let ids):
            state.hoveredSessionId = (state.mode == .live && sid.map(ids.contains) == true) ? sid : nil
            return []

        // MARK: Stage 2 Typed Projection Reducers

        case .syncProjection(let projection):
            reconcileProjection(&state, projection: projection)
            return []

        case .selectFilterProjected(let nextFilter, let projection):
            state.filter = nextFilter
            reconcileProjection(&state, projection: projection)
            return []

        case .moveSelectionRow(let delta, let projection):
            guard state.mode == .live else { return [] }
            reconcileProjection(&state, projection: projection)
            guard let next = moveRowSelection(current: state.selectedRowKey, ordered: projection.orderedRowKeys, delta: delta) else {
                state.selectedRowKey = nil
                state.selectedSessionId = nil
                return []
            }
            setSelectedRow(&state, next, scroll: true)
            return [.revealRow(next)]

        case .expandSelectionRow(let projection):
            guard state.mode == .live else { return [] }
            reconcileProjection(&state, projection: projection)
            guard let sel = state.selectedRowKey else { return [] }
            switch sel {
            case .delegation(let dk):
                guard projection.visibleDelegationKeys.contains(dk) else { return [] }
                state.expandedDetailKey = dk
                return []
            case .more(let pk):
                guard projection.visibleRootKeys.contains(pk) else { return [] }
                state.expandedMoreParents.insert(pk)
                setSelectedRow(&state, .root(pk), scroll: false)
                return []
            case .root(let pk):
                if let g = projection.rootGroupByKey[pk], g.hiddenOrdinaryCount > 0 {
                    state.expandedMoreParents.insert(pk)
                }
                return []
            }

        case .collapseSelectionRow(let projection):
            guard state.mode == .live else { return [] }
            reconcileProjection(&state, projection: projection)
            guard let sel = state.selectedRowKey else { return [] }
            switch sel {
            case .delegation(let dk):
                if state.expandedDetailKey == dk {
                    state.expandedDetailKey = nil
                    return []
                }
                if let pk = projection.parentKeyByRowKey[sel], projection.visibleRootKeys.contains(pk) {
                    setSelectedRow(&state, .root(pk), scroll: true)
                    return [.revealRow(.root(pk))]
                }
                return []
            case .more(let pk):
                if projection.visibleRootKeys.contains(pk) {
                    setSelectedRow(&state, .root(pk), scroll: true)
                    return [.revealRow(.root(pk))]
                }
                return []
            case .root(let pk):
                if let openDetail = state.expandedDetailKey,
                   projection.parentKeyByRowKey[.delegation(openDetail)] == pk {
                    state.expandedDetailKey = nil
                    return []
                }
                if let g = projection.rootGroupByKey[pk], g.canCollapseMore {
                    collapseParentMore(&state, parentKey: pk, projection: projection)
                }
                return []
            }

        case .activateSelectedRow(let projection):
            guard state.mode == .live else { return [] }
            reconcileProjection(&state, projection: projection)
            // P0-06: Only `.initialUnselected` may default Return to row 0.
            // If a previously selected row vanished or was filtered out (`.selectionInvalidated`), discard cleanly!
            let target: LiveRowKey?
            switch state.selectionStatus {
            case .selected(let row):
                target = row
            case .initialUnselected:
                target = projection.orderedRowKeys.first
            case .selectionInvalidated:
                target = nil
            }
            guard let row = target else { return [] }
            return activateVisibleRow(&state, rowKey: row, projection: projection)

        case .activateRow(let rowKey, let projection):
            guard state.mode == .live, projection.orderedRowKeys.contains(rowKey) else { return [] }
            return activateVisibleRow(&state, rowKey: rowKey, projection: projection)

        case .toggleDetail(let dk, let projection):
            guard state.mode == .live, projection.visibleDelegationKeys.contains(dk) else { return [] }
            if state.expandedDetailKey == dk {
                state.expandedDetailKey = nil
            } else {
                state.expandedDetailKey = dk
                setSelectedRow(&state, .delegation(dk), scroll: false)
            }
            return []

        case .expandMore(let pk, let projection):
            guard state.mode == .live, projection.visibleRootKeys.contains(pk) else { return [] }
            state.expandedMoreParents.insert(pk)
            if state.selectedRowKey == .more(parentKey: pk) {
                setSelectedRow(&state, .root(pk), scroll: false)
            }
            return []

        case .collapseMore(let pk, let projection):
            guard state.mode == .live else { return [] }
            collapseParentMore(&state, parentKey: pk, projection: projection)
            return []

        case .revealDelegation(let dk, let parentKey, let isCurrentlyVisible):
            state.mode = .live
            if !isCurrentlyVisible && state.filter != .all {
                state.filter = .all
            }
            if let pk = parentKey {
                state.expandedMoreParents.insert(pk)
            }
            state.expandedDetailKey = dk
            let row = LiveRowKey.delegation(dk)
            setSelectedRow(&state, row, scroll: true)
            return [.revealRow(row)]

        case .requestDelegationAction(let dk, let projection):
            guard state.mode == .live,
                  projection.visibleDelegationKeys.contains(dk),
                  let item = projection.delegationByKey[dk] else { return [] }
            switch item.actionCapability {
            case .copyTakeover(let cmd):
                return [.copyDelegationCommand(fingerprint: item.actionFingerprint(expectedCommand: cmd), action: .takeover)]
            case .copyResume(let cmd):
                return [.copyDelegationCommand(fingerprint: item.actionFingerprint(expectedCommand: cmd), action: .resume)]
            case .copyHandoffOnly(let cmd):
                return [.copyDelegationCommand(fingerprint: item.actionFingerprint(expectedCommand: cmd), action: .handoffOnly)]
            case .jumpParent:
                return item.parentSessionKey != nil ? [.focusDelegationParent(fingerprint: item.actionFingerprint)] : []
            case .awaitingThread, .none:
                return []
            }

        case .requestDelegationHandoffOnly(let dk, let projection):
            guard state.mode == .live,
                  projection.visibleDelegationKeys.contains(dk),
                  let item = projection.delegationByKey[dk],
                  let cmd = item.handoffOnlyCommand else { return [] }
            return [.copyDelegationCommand(fingerprint: item.actionFingerprint(expectedCommand: cmd), action: .handoffOnly)]

        case .requestDelegationReplay(let dk, let projection):
            guard state.mode == .live,
                  projection.visibleDelegationKeys.contains(dk),
                  let item = projection.delegationByKey[dk] else { return [] }
            // P0-04: Do NOT flip `state.mode = .blackBox` before live verification succeeds!
            return [.openBlackBoxForDelegation(fingerprint: item.actionFingerprint)]

        case .requestCopyCompact(let sk, let projection):
            guard state.mode == .live, projection.visibleRootKeys.contains(sk) else { return [] }
            return [.copyCompactCommand(sessionKey: sk)]

        case .recordCopyFeedback(let rowKey, let action, let outcome):
            state.copyFeedbackGeneration += 1
            let gen = state.copyFeedbackGeneration
            state.copyFeedback = LiveCopyFeedback(rowKey: rowKey, action: action, outcome: outcome, generation: gen)
            return [.scheduleCopyFeedbackClear(generation: gen, after: copyFeedbackDuration)]

        case .expireCopyFeedback(let gen):
            if state.copyFeedback?.generation == gen {
                state.copyFeedback = nil
            }
            return []

        case .clearScrollTarget:
            state.pendingScrollTarget = nil
            return []

        case .consumeScrollTarget(let gen):
            if state.scrollTargetGeneration == gen {
                state.pendingScrollTarget = nil
            }
            return []

        case .setHoveredRow(let rowKey, let projection):
            guard state.mode == .live, let rk = rowKey, projection.orderedRowKeys.contains(rk) else {
                state.hoveredRowKey = nil
                state.hoveredSessionId = nil
                return []
            }
            state.hoveredRowKey = rk
            state.hoveredSessionId = rk.rootSessionKey?.rawId
            return []
        }
    }

    private static func moveRowSelection(current: LiveRowKey?, ordered: [LiveRowKey], delta: Int) -> LiveRowKey? {
        guard !ordered.isEmpty else { return nil }
        guard let current, let idx = ordered.firstIndex(of: current) else {
            return delta >= 0 ? ordered.first : ordered.last
        }
        let n = ordered.count
        return ordered[((idx + delta) % n + n) % n]
    }

    private static func setSelectedRow(_ state: inout SessionDeckState, _ row: LiveRowKey?, scroll: Bool) {
        if let row {
            state.selectionStatus = .selected(row)
        } else if case .selected = state.selectionStatus {
            state.selectionStatus = .selectionInvalidated
        }
        state.selectedSessionId = row?.rootSessionKey?.rawId
        if scroll, let row {
            state.pendingScrollTarget = row
            state.scrollTargetGeneration += 1
        }
    }

    private static func activateVisibleRow(_ state: inout SessionDeckState, rowKey: LiveRowKey, projection: LiveProjection) -> [SessionDeckEffect] {
        switch rowKey {
        case .root(let sk):
            guard projection.visibleRootKeys.contains(sk) else { return [] }
            setSelectedRow(&state, rowKey, scroll: false)
            return [.jumpToSessionKey(sk)]
        case .delegation(let dk):
            guard projection.visibleDelegationKeys.contains(dk) else { return [] }
            setSelectedRow(&state, rowKey, scroll: false)
            state.expandedDetailKey = (state.expandedDetailKey == dk) ? nil : dk
            return []
        case .more(let pk):
            guard projection.visibleRootKeys.contains(pk) else { return [] }
            state.expandedMoreParents.insert(pk)
            setSelectedRow(&state, .root(pk), scroll: false)
            return []
        }
    }

    private static func collapseParentMore(_ state: inout SessionDeckState, parentKey: SessionKey, projection: LiveProjection) {
        state.expandedMoreParents.remove(parentKey)
        guard let group = projection.rootGroupByKey[parentKey] else { return }
        let ordinary = group.allChildren.filter { $0.urgency == .none }
        let hiddenAfterCollapse = Set(ordinary.dropFirst(LiveProjection.defaultVisibleOrdinaryChildrenPerParent).map(\.key))
        if let open = state.expandedDetailKey, hiddenAfterCollapse.contains(open) {
            state.expandedDetailKey = nil
        }
        // R2 P1-3: Clear stale pending scroll target on collapse & bump generation so revealed 3rd child
        // is never pinned visible and any in-flight async scroll callback is discarded.
        if let pending = state.pendingScrollTarget {
            switch pending {
            case .delegation(let dk) where hiddenAfterCollapse.contains(dk):
                state.pendingScrollTarget = nil
                state.scrollTargetGeneration += 1
            case .more(let pk) where pk == parentKey:
                state.pendingScrollTarget = nil
                state.scrollTargetGeneration += 1
            default:
                break
            }
        }
        switch state.selectedRowKey {
        case .delegation(let dk) where hiddenAfterCollapse.contains(dk):
            setSelectedRow(&state, .root(parentKey), scroll: false)
        case .more(let pk) where pk == parentKey:
            setSelectedRow(&state, .root(parentKey), scroll: false)
        default:
            break
        }
    }

    private static func reconcileProjection(_ state: inout SessionDeckState, projection: LiveProjection) {
        let validRows = Set(projection.orderedRowKeys)
        if case .selected(let sel) = state.selectionStatus, !validRows.contains(sel) {
            state.selectionStatus = .selectionInvalidated
            state.selectedSessionId = nil
        }
        if let hov = state.hoveredRowKey, !validRows.contains(hov) {
            state.hoveredRowKey = nil
            state.hoveredSessionId = nil
        }
        if let detail = state.expandedDetailKey, !projection.visibleDelegationKeys.contains(detail) {
            state.expandedDetailKey = nil
        }
        if let pending = state.pendingScrollTarget, !validRows.contains(pending) {
            state.pendingScrollTarget = nil
        }
        if let fb = state.copyFeedback, !validRows.contains(fb.rowKey) {
            state.copyFeedback = nil
        }
        if projection.filter == .all {
            state.expandedMoreParents.formIntersection(projection.visibleRootKeys)
        }
    }

    private static func reconcile(_ state: inout SessionDeckState, visibleIds: [String]) {
        if let sel = state.selectedSessionId, !visibleIds.contains(sel) { state.selectedSessionId = nil }
        if let hov = state.hoveredSessionId, !visibleIds.contains(hov) { state.hoveredSessionId = nil }
    }
}

public enum CursorStackTransition: Equatable, Sendable { case none, pushPointingHand, popPointingHand }

public struct CursorStackState: Equatable, Sendable {
    public private(set) var activeTokens: Set<String> = []
    public init() {}
    public var isPointingHandPushed: Bool { !activeTokens.isEmpty }
    public mutating func setActive(_ active: Bool, token: String) -> CursorStackTransition {
        let wasEmpty = activeTokens.isEmpty
        if active {
            activeTokens.insert(token)
            return wasEmpty ? .pushPointingHand : .none
        }
        activeTokens.remove(token)
        return (!wasEmpty && activeTokens.isEmpty) ? .popPointingHand : .none
    }
    public mutating func releaseAll() -> CursorStackTransition {
        guard !activeTokens.isEmpty else { return .none }
        activeTokens.removeAll()
        return .popPointingHand
    }
}

public struct ModelFocusState: Equatable, Sendable {
    public var columnHoveredId, rowHoveredId: String?
    public var effectiveFocusedId: String? { columnHoveredId ?? rowHoveredId }
    public init(columnHoveredId: String? = nil, rowHoveredId: String? = nil) { (self.columnHoveredId, self.rowHoveredId) = (columnHoveredId, rowHoveredId) }
    public mutating func setColumnHover(_ id: String?) { columnHoveredId = id }
    public mutating func setRowHover(_ id: String?, inside: Bool) {
        if inside { rowHoveredId = id } else if rowHoveredId == id { rowHoveredId = nil }
    }
    public mutating func reconcile(validIds: Set<String>) {
        if let c = columnHoveredId, !validIds.contains(c) { columnHoveredId = nil }
        if let r = rowHoveredId, !validIds.contains(r) { rowHoveredId = nil }
    }
    public mutating func reset() { (columnHoveredId, rowHoveredId) = (nil, nil) }
}

public struct TransientBannerState: Equatable, Sendable {
    public private(set) var messageKey: String? = nil
    public private(set) var generation = 0
    public init() {}
    public mutating func show(_ key: String?) -> Int? {
        generation += 1
        messageKey = key
        return key != nil ? generation : nil
    }
    @discardableResult
    public mutating func expire(generation token: Int) -> Bool {
        guard token == generation, messageKey != nil else { return false }
        messageKey = nil
        return true
    }
}

public enum SlideDirection: Int, Equatable, Sendable { case forward = 1, backward = -1 }

public struct TabTransitionState<ID: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var activeId: ID
    public private(set) var direction: SlideDirection
    public init(initial: ID, direction: SlideDirection = .forward) { (self.activeId, self.direction) = (initial, direction) }

    @discardableResult
    public mutating func transition(to next: ID, in orderedIds: [ID]) -> SlideDirection? {
        guard next != activeId else { return nil }
        if let oldIdx = orderedIds.firstIndex(of: activeId), let newIdx = orderedIds.firstIndex(of: next) {
            direction = newIdx >= oldIdx ? .forward : .backward
        } else {
            direction = .forward
        }
        activeId = next
        return direction
    }
}

public struct SessionKeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt
    public init(rawValue: UInt) { self.rawValue = rawValue }
    public static let command = SessionKeyModifiers(rawValue: 1 << 0)
    public static let option = SessionKeyModifiers(rawValue: 1 << 1)
    public static let control = SessionKeyModifiers(rawValue: 1 << 2)
    public static let shift = SessionKeyModifiers(rawValue: 1 << 3)
    public static let numericPad = SessionKeyModifiers(rawValue: 1 << 4)
    public static let function = SessionKeyModifiers(rawValue: 1 << 5)
    public static let arrowKeyBenign: SessionKeyModifiers = [.numericPad, .function]
}

public enum SessionKeyAction: Equatable, Sendable {
    case moveSelection(delta: Int), activateSelected, expandSelection, collapseSelection
    case replayTogglePlay, replayStepPrev, replayStepNext, ignore
}

public enum SessionKeyRouter {
    public static let keyCodeReturn: UInt16 = 36
    public static let keyCodeSpace: UInt16 = 49
    public static let keyCodeEnter: UInt16 = 76
    public static let keyCodeLeftArrow: UInt16 = 123
    public static let keyCodeRightArrow: UInt16 = 124
    public static let keyCodeDownArrow: UInt16 = 125
    public static let keyCodeUpArrow: UInt16 = 126

    public static func route(keyCode: UInt16, modifiers: SessionKeyModifiers, isPanelVisible: Bool, isSessionTabActive: Bool, mode: SessionDeckMode = .live) -> SessionKeyAction {
        guard isPanelVisible, isSessionTabActive, modifiers.subtracting(.arrowKeyBenign).isEmpty else { return .ignore }
        switch (mode, keyCode) {
        case (.live, keyCodeDownArrow): return .moveSelection(delta: 1)
        case (.live, keyCodeUpArrow): return .moveSelection(delta: -1)
        case (.live, keyCodeRightArrow): return .expandSelection
        case (.live, keyCodeLeftArrow): return .collapseSelection
        case (.live, keyCodeReturn), (.live, keyCodeEnter): return .activateSelected
        case (.blackBox, keyCodeSpace): return modifiers.isEmpty ? .replayTogglePlay : .ignore
        case (.blackBox, keyCodeLeftArrow): return .replayStepPrev
        case (.blackBox, keyCodeRightArrow): return .replayStepNext
        default: return .ignore
        }
    }
}

public enum TokenFlowFocus<Channel: Hashable & Sendable>: Equatable, Sendable {
    case none, model(String), channel(Channel)
    public var modelId: String? {
        if case .model(let id) = self { return id }
        return nil
    }
    public var channel: Channel? {
        if case .channel(let ch) = self { return ch }
        return nil
    }
    public mutating func setModel(_ id: String?) {
        if let id { self = .model(id) } else if case .model = self { self = .none }
    }
    public mutating func setChannel(_ ch: Channel?) {
        if let ch { self = .channel(ch) } else if case .channel = self { self = .none }
    }
    public mutating func reconcile(validModelIds: Set<String>) {
        if case .model(let id) = self, !validModelIds.contains(id) { self = .none }
    }
    public mutating func reset() { self = .none }
}

public struct ChartInspectionState<Scope: Equatable & Sendable, Target: Equatable & Sendable>: Equatable, Sendable {
    public private(set) var scope: Scope
    public private(set) var target: Target?
    public init(scope: Scope, target: Target? = nil) { (self.scope, self.target) = (scope, target) }
    @discardableResult
    public mutating func syncScope(_ nextScope: Scope) -> Bool {
        guard nextScope != scope else { return false }
        (scope, target) = (nextScope, nil)
        return true
    }
    public mutating func setTarget(_ next: Target?) { target = next }
    public mutating func reset() { target = nil }
}

public enum PanelHeightPhase: Equatable, Sendable { case unmeasured, measured }

public struct PanelHeightUpdate: Equatable, Sendable {
    public let height: Double
    public let animate: Bool
    public init(height: Double, animate: Bool) { (self.height, self.animate) = (height, animate) }
}

public struct PanelHeightState<Key: Hashable & Sendable>: Equatable, Sendable {
    public static var defaultMaxMemoryEntries: Int { 64 }

    public private(set) var activeKey: Key
    public private(set) var currentHeight: Double
    public private(set) var phase: PanelHeightPhase = .unmeasured
    public private(set) var memory: [Key: Double]
    public let maxMemoryEntries: Int
    private var memoryOrder: [Key]

    public init(
        initialKey: Key,
        defaultHeight: Double = 460.0,
        memory: [Key: Double] = [:],
        maxMemoryEntries: Int = 64
    ) {
        let cap = max(1, maxMemoryEntries)
        self.maxMemoryEntries = cap
        let safeDefault = (defaultHeight.isFinite && defaultHeight > 1.0) ? defaultHeight : 460.0
        var cleanMem = memory.filter { $0.value.isFinite && $0.value > 1.0 }
        var order = Array(cleanMem.keys)
        if order.count > cap {
            var keep: [Key] = []
            keep.reserveCapacity(cap)
            if cleanMem[initialKey] != nil { keep.append(initialKey) }
            for k in order where k != initialKey && keep.count < cap {
                keep.append(k)
            }
            let keepSet = Set(keep)
            cleanMem = cleanMem.filter { keepSet.contains($0.key) }
            order = keep
        }
        self.activeKey = initialKey
        self.memory = cleanMem
        self.memoryOrder = order
        self.currentHeight = cleanMem[initialKey] ?? safeDefault
    }
    public mutating func recordMeasurement(for key: Key, height: Double, allowsAnimation: Bool = true) -> PanelHeightUpdate? {
        guard height.isFinite, height > 1.0 else { return nil }
        let norm = allowsAnimation ? height : ceil(height)
        memory[key] = norm
        touchMemoryKey(key)
        guard key == activeKey else { return nil }
        let wasMeasured = phase == .measured
        phase = .measured
        guard abs(norm - currentHeight) > 0.5 else { return nil }
        currentHeight = norm
        return PanelHeightUpdate(height: norm, animate: allowsAnimation && wasMeasured)
    }
    public mutating func switchKey(to nextKey: Key, allowsAnimation: Bool = true) -> PanelHeightUpdate? {
        activeKey = nextKey
        guard let remembered = memory[nextKey], remembered.isFinite, remembered > 1.0 else { return nil }
        touchMemoryKey(nextKey)
        let target = allowsAnimation ? remembered : ceil(remembered)
        guard abs(target - currentHeight) > 0.5 else { return nil }
        currentHeight = target
        return PanelHeightUpdate(height: target, animate: allowsAnimation && phase == .measured)
    }
    private mutating func touchMemoryKey(_ key: Key) {
        if let idx = memoryOrder.firstIndex(of: key) {
            memoryOrder.remove(at: idx)
        }
        memoryOrder.append(key)
        while memory.count > maxMemoryEntries, let evictIdx = memoryOrder.firstIndex(where: { $0 != activeKey && $0 != key }) ?? memoryOrder.indices.first {
            let victim = memoryOrder.remove(at: evictIdx)
            memory.removeValue(forKey: victim)
        }
    }
}

public enum PanelHeightBudget {
    public static let notchMaxWindowHeight = 860.0
    public static let menuBarMaxPanelHeight = 820.0
    public static let minContentHeight = 220.0

    public static func maxContentHeight(hostAvailableHeight: Double, isNotch: Bool, notchClosedHeight: Double = 0, hasUpdateBanner: Bool = false) -> Double {
        let safeHost = (hostAvailableHeight.isFinite && hostAvailableHeight > 0) ? hostAvailableHeight : 900.0
        let chrome = 132.0 + (hasUpdateBanner ? 36.0 : 0.0)
        if isNotch {
            let notchTop = max(8.0, ((notchClosedHeight.isFinite && notchClosedHeight > 0) ? notchClosedHeight : 0) - 5.0)
            return max(minContentHeight, floor(min(safeHost, notchMaxWindowHeight) - (notchTop + 14.0 + chrome)))
        }
        return max(minContentHeight, floor(min(safeHost - 24.0, menuBarMaxPanelHeight) - chrome))
    }
}

public struct BoundedLRUState<Key: Hashable, Value> {
    public let maxEntries: Int
    private var entries: [Key: Value] = [:]
    private var order: [Key] = []
    public init(maxEntries: Int) { self.maxEntries = max(1, maxEntries) }
    public var count: Int { entries.count }
    public var keysInLRUOrder: [Key] { order }

    public mutating func get(_ key: Key) -> Value? {
        guard let hit = entries[key] else { return nil }
        if let idx = order.firstIndex(of: key), idx != order.count - 1 {
            order.remove(at: idx)
            order.append(key)
        }
        return hit
    }
    public mutating func set(_ value: Value, for key: Key) {
        entries[key] = value
        if let idx = order.firstIndex(of: key) { order.remove(at: idx) }
        order.append(key)
        while order.count > maxEntries { entries.removeValue(forKey: order.removeFirst()) }
    }
    public mutating func trim(to maxCount: Int) {
        trim(to: maxCount, keeping: [])
    }
    public mutating func trim(to maxCount: Int, keeping protectedKeys: Set<Key>) {
        let target = max(0, maxCount)
        if protectedKeys.isEmpty {
            guard target > 0 else {
                removeAll()
                return
            }
            guard order.count > target else { return }
            let n = order.count - target
            for key in order.prefix(n) { entries.removeValue(forKey: key) }
            order.removeFirst(n)
            return
        }
        guard order.count > target else { return }
        var remaining = order.count
        var kept: [Key] = []
        kept.reserveCapacity(max(target, min(order.count, protectedKeys.count)))
        for key in order {
            if remaining > target && !protectedKeys.contains(key) {
                entries.removeValue(forKey: key)
                remaining -= 1
            } else {
                kept.append(key)
            }
        }
        order = kept
    }
    public mutating func removeAll() {
        entries.removeAll()
        order.removeAll()
    }
}

extension BoundedLRUState: Equatable where Value: Equatable {}
extension BoundedLRUState: Sendable where Key: Sendable, Value: Sendable {}

public enum TelemetryAnimationGate {
    public static func shouldAnimate(active: Bool = true, panelVisible: Bool, reduceMotion: Bool, staticRender: Bool) -> Bool {
        active && panelVisible && !reduceMotion && !staticRender
    }
}

public enum PolarHoverTarget: Equatable, Sendable {
    case arc(PolarArc), day(String)
    public var dayKey: String {
        switch self {
        case .arc(let a): a.dayKey
        case .day(let k): k
        }
    }
    public var arc: PolarArc? {
        if case .arc(let a) = self { return a }
        return nil
    }
    public var ledgerDayKey: String? {
        if case .day(let k) = self { return k }
        return nil
    }
}

public struct PolarChronometerInspectionState: Equatable, Sendable {
    public private(set) var scopeDayKeys: [String]
    public private(set) var hover: PolarHoverTarget?
    public private(set) var pinnedDayKey: String?
    public var hoveredArc: PolarArc? { hover?.arc }
    public var hoveredDayKey: String? { hover?.ledgerDayKey }
    public var effectiveDayKey: String? { hover?.dayKey ?? pinnedDayKey }
    public var isPinnedOnly: Bool { hover == nil && pinnedDayKey != nil }
    public var hasAnyFocus: Bool { hover != nil || pinnedDayKey != nil }

    public init(scopeDayKeys: [String] = [], hover: PolarHoverTarget? = nil, pinnedDayKey: String? = nil) {
        (self.scopeDayKeys, self.hover, self.pinnedDayKey) = (scopeDayKeys, hover, pinnedDayKey)
    }
    private func inScope(_ dayKey: String) -> Bool { scopeDayKeys.isEmpty || scopeDayKeys.contains(dayKey) }
    public mutating func setHoveredArc(_ arc: PolarArc?) {
        if let arc {
            if inScope(arc.dayKey) { hover = .arc(arc) } else if case .arc = hover { hover = nil }
        } else if case .arc = hover { hover = nil }
    }
    public mutating func setHoveredDay(_ dayKey: String, inside: Bool) {
        if inside { if inScope(dayKey) { hover = .day(dayKey) } } else if hover == .day(dayKey) { hover = nil }
    }
    @discardableResult
    public mutating func togglePin(dayKey: String) -> Bool {
        if pinnedDayKey == dayKey {
            pinnedDayKey = nil
            return false
        }
        guard inScope(dayKey) else { return false }
        pinnedDayKey = dayKey
        return true
    }
    @discardableResult
    public mutating func clearPin() -> Bool {
        guard pinnedDayKey != nil else { return false }
        pinnedDayKey = nil
        return true
    }
    @discardableResult
    public mutating func tapDial() -> Bool? {
        if let arc = hoveredArc { return togglePin(dayKey: arc.dayKey) }
        return clearPin() ? false : nil
    }
    @discardableResult
    public mutating func reconcile(dayKeys: [String], validArcs: [PolarArc]? = nil) -> Bool {
        if dayKeys != scopeDayKeys {
            (scopeDayKeys, hover, pinnedDayKey) = (dayKeys, nil, nil)
            return true
        }
        if let pin = pinnedDayKey, !dayKeys.contains(pin) { pinnedDayKey = nil }
        switch hover {
        case .arc(let a) where !dayKeys.contains(a.dayKey) || validArcs.map({ !$0.contains(a) }) == true: hover = nil
        case .day(let k) where !dayKeys.contains(k): hover = nil
        default: break
        }
        return false
    }
    public mutating func reset() { (hover, pinnedDayKey) = (nil, nil) }
}

public enum MonthElevationFocus: Equatable, Sendable {
    case day(Int), diurnalBin(Int)
    public var dayIndex: Int? {
        if case .day(let i) = self { return i }
        return nil
    }
    public var diurnalBinIndex: Int? {
        if case .diurnalBin(let i) = self { return i }
        return nil
    }
}

public struct YearContourHoverTarget: Equatable, Sendable {
    public let dayKey: String
    public let normX, normY: Double
    public var normPos: Point2D { Point2D(x: normX, y: normY) }
    public init(dayKey: String, normX: Double, normY: Double) { (self.dayKey, self.normX, self.normY) = (dayKey, normX, normY) }
}

// MARK: - v2.3.0 Cost / Tokens Inline Drill-Down State Machine

public struct CostDrillDownScope: Equatable, Hashable, Sendable {
    public let tabRawValue, periodRawValue, monthKey: String
    public init(tabRawValue: String = "", periodRawValue: String = "", monthKey: String = "") {
        (self.tabRawValue, self.periodRawValue, self.monthKey) = (tabRawValue, periodRawValue, monthKey)
    }
}

public enum CostDrillDownTarget: Equatable, Hashable, Sendable {
    case day(dateString: String, day: Int, expectedCostUSD: Double)
    case workspace(name: String, expectedCostUSD: Double)

    public var identityKey: String {
        switch self {
        case .day(let dateString, _, _): return "d:\(dateString)"
        case .workspace(let name, _): return "w:\(name)"
        }
    }

    public var expectedCostUSD: Double {
        switch self {
        case .day(_, _, let cost), .workspace(_, let cost):
            return CoreKit.nonNeg(cost)
        }
    }

    public var dayNumber: Int? {
        if case .day(_, let day, _) = self { return day }
        return nil
    }

    public var dateString: String? {
        if case .day(let dateString, _, _) = self { return dateString }
        return nil
    }

    public var workspaceName: String? {
        if case .workspace(let name, _) = self { return name }
        return nil
    }

    fileprivate var normalized: CostDrillDownTarget? {
        switch self {
        case .day(let dateString, let day, let cost):
            guard let clean = CoreKit.nonEmpty(dateString) else { return nil }
            return .day(dateString: clean, day: day, expectedCostUSD: CoreKit.nonNeg(cost))
        case .workspace(let name, let cost):
            guard let clean = CoreKit.nonEmpty(name) else { return nil }
            return .workspace(name: clean, expectedCostUSD: CoreKit.nonNeg(cost))
        }
    }
}

public enum CostDrillDownPhase: Equatable, Sendable {
    case collapsed
    case loading(target: CostDrillDownTarget, generation: Int)
    case loaded(target: CostDrillDownTarget, sessions: [SessionSummaryDigest])
    case prunedArchiveOnly(target: CostDrillDownTarget)
    case empty(target: CostDrillDownTarget)

    public var activeTarget: CostDrillDownTarget? {
        switch self {
        case .collapsed: return nil
        case .loading(let target, _),
             .loaded(let target, _),
             .prunedArchiveOnly(let target),
             .empty(let target):
            return target
        }
    }

    public var isExpanded: Bool {
        if case .collapsed = self { return false }
        return true
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    public var sessions: [SessionSummaryDigest] {
        if case .loaded(_, let sessions) = self { return sessions }
        return []
    }

    public var activeDay: Int? { activeTarget?.dayNumber }
    public var activeWorkspaceName: String? { activeTarget?.workspaceName }
}

public struct CostDrillDownState: Equatable, Sendable {
    public private(set) var scope: CostDrillDownScope
    public private(set) var phase: CostDrillDownPhase
    public private(set) var generation: Int

    public init(scope: CostDrillDownScope = CostDrillDownScope(), phase: CostDrillDownPhase = .collapsed, generation: Int = 0) {
        self.scope = scope
        self.phase = phase
        self.generation = max(0, generation)
    }

    public var isExpanded: Bool { phase.isExpanded }

    fileprivate mutating func beginLoading(_ target: CostDrillDownTarget) -> Int {
        generation += 1
        phase = .loading(target: target, generation: generation)
        return generation
    }

    fileprivate mutating func setResolvedPhase(_ nextPhase: CostDrillDownPhase) {
        phase = nextPhase
    }

    fileprivate mutating func collapseAndCancelIfLoading() {
        if case .loading = phase { generation += 1 }
        phase = .collapsed
    }

    fileprivate mutating func updateScopeAndCollapse(_ nextScope: CostDrillDownScope) {
        scope = nextScope
        collapseAndCancelIfLoading()
    }
}

public enum CostDrillDownEvent: Equatable, Sendable {
    case toggle(CostDrillDownTarget)
    case resultsLoaded(generation: Int, targetKey: String, sessions: [SessionSummaryDigest])
    case activateSession(id: String, isPlayable: Bool)
    case collapse
    case syncScope(CostDrillDownScope)
}

public enum CostDrillDownEffect: Equatable, Sendable {
    case fetchSessions(target: CostDrillDownTarget, generation: Int)
    case openReplay(missionId: String)
}

public enum CostDrillDownMachine {
    public static let maxSessions = 5

    @discardableResult
    public static func reduce(_ state: inout CostDrillDownState, event: CostDrillDownEvent) -> [CostDrillDownEffect] {
        switch event {
        case .toggle(let rawTarget):
            guard let normalized = rawTarget.normalized else { return [] }
            if state.phase.activeTarget?.identityKey == normalized.identityKey {
                state.collapseAndCancelIfLoading()
                return []
            }
            let gen = state.beginLoading(normalized)
            return [.fetchSessions(target: normalized, generation: gen)]

        case .resultsLoaded(let gen, let targetKey, let sessions):
            guard case .loading(let activeTarget, let activeGen) = state.phase,
                  gen == activeGen,
                  gen == state.generation,
                  targetKey == activeTarget.identityKey else {
                return []
            }
            if !sessions.isEmpty {
                state.setResolvedPhase(.loaded(target: activeTarget, sessions: Array(sessions.prefix(maxSessions))))
            } else if activeTarget.expectedCostUSD > 0.0001 {
                state.setResolvedPhase(.prunedArchiveOnly(target: activeTarget))
            } else {
                state.setResolvedPhase(.empty(target: activeTarget))
            }
            return []

        case .activateSession(let id, let isPlayable):
            guard isPlayable, let trimmed = CoreKit.nonEmpty(id) else { return [] }
            state.collapseAndCancelIfLoading()
            return [.openReplay(missionId: trimmed)]

        case .collapse:
            guard state.isExpanded else { return [] }
            state.collapseAndCancelIfLoading()
            return []

        case .syncScope(let nextScope):
            guard nextScope != state.scope else { return [] }
            state.updateScopeAndCollapse(nextScope)
            return []
        }
    }
}
