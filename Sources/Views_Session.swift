import SwiftUI
import AppKit

// Sessions tab (04 — Live Multi-Harness Command Deck with Tree-Nested Delegations + Black Box Replay switcher).
// Stage 2:
// - 14pt monochrome AgentSourceIcon column when multi-source or any active delegation exists (zero [AGY]/[CDX] text badges)
// - Parent rows always show parent's OWN live activity & wait reason + mutually-exclusive left-click /compact badge
// - Tree-nested 32pt delegation child rows with Canvas connector rail, always-visible primary & replay hit targets (min 24pt),
//   verified NSPasteboard copy with 1.5s keyed feedback & VoiceOver announcement, and single fixed-rhythm inline detail drawer
// - O(1) hover isolation via SessionHoverObservable.hoveredRowKey + atomic LiveSessionSnapshot (TPS ticks never rebuild rows)
// - Strict ImageRenderer safety: zero SwiftUI Buttons, zero contextMenu/window probe/timers/hover/haptics in staticRender

private struct HostWindowProbe: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ nsView: NSView, context: Context) { DispatchQueue.main.async { onWindow(nsView.window) } }
}

private final class SessionMonitorState {
    var isPanelVisible = true
    var isActiveTab = true
    var deckMode: SessionDeckMode = .live
    weak var window: NSWindow?
    var onKeyAction: ((SessionKeyAction) -> Bool)?
    var focusedActionTokens: Set<UUID> = []

    var hasFocusedActionControl: Bool { !focusedActionTokens.isEmpty }

    func setActionFocused(_ token: UUID, focused: Bool) {
        if focused { focusedActionTokens.insert(token) }
        else { focusedActionTokens.remove(token) }
    }
}

/// Per-row targeted copy feedback state so recording/clearing copy feedback notifies ONLY the affected row (P1-5).
@MainActor
final class LiveRowCopyFeedbackState: ObservableObject {
    @Published private(set) var feedback: LiveCopyFeedback? = nil

    func setFeedback(_ next: LiveCopyFeedback?) {
        guard feedback != next else { return }
        feedback = next
    }
}

@MainActor
final class LiveCopyFeedbackObservable {
    private var state = SessionDeckState()
    private var rowStates: [LiveRowKey: LiveRowCopyFeedbackState] = [:]
    private var clearWork: DispatchWorkItem?

    func rowState(for key: LiveRowKey) -> LiveRowCopyFeedbackState {
        if let existing = rowStates[key] { return existing }
        let initial = (state.copyFeedback?.rowKey == key) ? state.copyFeedback : nil
        let created = LiveRowCopyFeedbackState()
        created.setFeedback(initial)
        rowStates[key] = created
        return created
    }

    func record(rowKey: LiveRowKey, action: LiveCopyAction, outcome: LiveCopyOutcome, staticRender: Bool) {
        let oldRow = state.copyFeedback?.rowKey
        let effects = SessionDeckMachine.reduce(&state, event: .recordCopyFeedback(rowKey: rowKey, action: action, outcome: outcome))
        if let oldRow, oldRow != rowKey { rowStates[oldRow]?.setFeedback(nil) }
        rowStates[rowKey]?.setFeedback(state.copyFeedback)
        guard !staticRender else { return }
        for effect in effects {
            if case .scheduleCopyFeedbackClear(let gen, let delay) = effect {
                clearWork.cancelAndClear()
                clearWork.schedule(after: delay) { [weak self] in
                    self?.expire(generation: gen)
                }
            }
        }
    }

    func expire(generation: Int) {
        let oldRow = state.copyFeedback?.rowKey
        _ = SessionDeckMachine.reduce(&state, event: .expireCopyFeedback(generation: generation))
        if state.copyFeedback == nil, let oldRow {
            rowStates[oldRow]?.setFeedback(nil)
        }
    }

    func reconcile(validRows: Set<LiveRowKey>) {
        if let fb = state.copyFeedback, !validRows.contains(fb.rowKey) {
            let oldRow = fb.rowKey
            state.copyFeedback = nil
            rowStates[oldRow]?.setFeedback(nil)
        }
        if rowStates.count > validRows.count {
            rowStates = rowStates.filter { validRows.contains($0.key) || $0.key == state.copyFeedback?.rowKey }
        }
    }

    func cancelTimers() {
        clearWork.cancelAndClear()
    }
}

@MainActor
final class LiveCopyFeedbackBox: ObservableObject {
    let observable = LiveCopyFeedbackObservable()
}

struct SessionTabView: View {
    let sessionStore: SessionStore
    var visualMode: TelemetryVisualMode = .instrument
    var isActiveTab: Bool = true
    var showSourceBadges: Bool = false
    var availableListHeightPt: Double? = nil
    private let previewSnapshot: LiveSessionSnapshot?
    var onClose: (() -> Void)? = nil
    var onLayoutSignatureChange: ((LiveLayoutSignature, Bool) -> Void)? = nil
    var onRequestScrollToRow: ((LiveRowKey) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @Environment(\.sizeCategory) private var sizeCategory

    @State private var codexHandlerAvailable = false
    @State private var snapshot: LiveSessionSnapshot
    @State private var deckMode: SessionDeckMode
    @State private var jumpHint: String?
    @State private var deck: SessionDeckState
    @State private var cachedProjection: LiveProjection
    @State private var expandedOrphanKey: SessionKey? = nil
    @State private var lastHandledRevealId: UInt64 = 0
    @State private var standaloneReplayProbeRev: UInt64 = 0
    @StateObject private var hoverBox = SessionHoverBox()
    @StateObject private var copyFeedbackBox = LiveCopyFeedbackBox()
    @State private var hoveredFilter: SessionStatusFilter?
    @State private var hoveredMode: SessionDeckMode?
    @State private var monitorState = SessionMonitorState()
    @State private var keyMonitor: Any?
    @State private var replayKeyTrigger: ReplayKeyboardTrigger?

    init(
        sessionStore: SessionStore,
        visualMode: TelemetryVisualMode = .instrument,
        isActiveTab: Bool = true,
        showSourceBadges: Bool = false,
        availableListHeightPt: Double? = nil,
        previewSnapshot: LiveSessionSnapshot? = nil,
        initialExpandedDetailKey: DelegationKey? = nil,
        initialExpandedMoreParents: Set<SessionKey> = [],
        onClose: (() -> Void)? = nil,
        onLayoutSignatureChange: ((LiveLayoutSignature, Bool) -> Void)? = nil,
        onRequestScrollToRow: ((LiveRowKey) -> Void)? = nil
    ) {
        self.sessionStore = sessionStore
        self.visualMode = visualMode
        self.isActiveTab = isActiveTab
        self.showSourceBadges = showSourceBadges
        self.availableListHeightPt = availableListHeightPt
        self.previewSnapshot = previewSnapshot
        self.onClose = onClose
        self.onLayoutSignatureChange = onLayoutSignatureChange
        self.onRequestScrollToRow = onRequestScrollToRow
        let initialSnap = previewSnapshot ?? sessionStore.liveSnapshot
        let initialDeck = SessionDeckState(
            mode: sessionStore.deckMode,
            expandedMoreParents: initialExpandedMoreParents,
            expandedDetailKey: initialExpandedDetailKey
        )
        let initialProj = LiveProjection.build(
            resolution: initialSnap.resolution,
            labels: initialSnap.labels,
            doneUnseenKeys: initialSnap.doneUnseenKeys,
            filter: initialDeck.filter,
            expandedMoreParents: initialDeck.expandedMoreParents,
            expandedDetailKey: initialDeck.expandedDetailKey,
            selectedRowKey: initialDeck.selectedRowKey,
            revealedDelegationKey: initialDeck.pendingScrollTarget?.delegationKey,
            availableListHeightPt: availableListHeightPt
        )
        _snapshot = State(initialValue: initialSnap)
        _deckMode = State(initialValue: sessionStore.deckMode)
        _jumpHint = State(initialValue: sessionStore.jumpHint)
        _deck = State(initialValue: initialDeck)
        _cachedProjection = State(initialValue: initialProj)
    }

    private var activeSnapshot: LiveSessionSnapshot { previewSnapshot ?? (isStaticRender ? sessionStore.liveSnapshot : snapshot) }
    private var activeDeckMode: SessionDeckMode { isStaticRender ? sessionStore.deckMode : deckMode }
    private var activeJumpHint: String? { isStaticRender ? sessionStore.jumpHint : jumpHint }
    private var hasTransientHeight: Bool { activeJumpHint != nil || expandedOrphanKey != nil }
    private var usesLargeTypeForChildren: Bool { sizeCategory.isAccessibilityCategory || sizeCategory >= .extraLarge }

    private func buildProjection(
        for snap: LiveSessionSnapshot,
        filter: SessionStatusFilter,
        expandedMoreParents: Set<SessionKey>,
        expandedDetailKey: DelegationKey?,
        expandedOrphanKey orphanKey: SessionKey? = nil,
        selectedRowKey: LiveRowKey?,
        revealedDelegationKey: DelegationKey? = nil
    ) -> LiveProjection {
        LiveProjection.build(
            resolution: snap.resolution,
            labels: snap.labels,
            doneUnseenKeys: snap.doneUnseenKeys,
            filter: filter,
            expandedMoreParents: expandedMoreParents,
            expandedDetailKey: expandedDetailKey,
            expandedOrphanKey: orphanKey,
            selectedRowKey: selectedRowKey,
            revealedDelegationKey: revealedDelegationKey,
            availableListHeightPt: availableListHeightPt,
            usesLargeTypeForChildren: usesLargeTypeForChildren
        )
    }

    private func computeCurrentProjection(for snap: LiveSessionSnapshot? = nil) -> LiveProjection {
        buildProjection(
            for: snap ?? activeSnapshot,
            filter: deck.filter,
            expandedMoreParents: deck.expandedMoreParents,
            expandedDetailKey: deck.expandedDetailKey,
            expandedOrphanKey: expandedOrphanKey,
            selectedRowKey: deck.selectedRowKey,
            revealedDelegationKey: deck.pendingScrollTarget?.delegationKey
        )
    }

    @discardableResult
    private func refreshCachedProjection(for snap: LiveSessionSnapshot? = nil) -> LiveProjection {
        let next = computeCurrentProjection(for: snap)
        if cachedProjection != next { cachedProjection = next }
        let validRows = Set(next.orderedRowKeys)
        hoverBox.observable.pruneRowStates(keeping: validRows)
        copyFeedbackBox.observable.reconcile(validRows: validRows)
        return next
    }

    private func canFocusRootSession(_ sk: SessionKey, in snap: LiveSessionSnapshot) -> Bool {
        if previewSnapshot != nil {
            guard let session = snap.sessions.first(where: { $0.sessionKey == sk }),
                  !SessionLogic.isSyntheticTemporarySessionId(session.sessionId) else { return false }
            if let orphan = snap.resolution.orphanBySessionKey[sk] {
                guard orphan.kind == .matchedLive,
                      snap.enabledSources.contains(orphan.childSource),
                      let target = snap.targetsByKey[sk] else { return false }
                return SessionLogic.devTTY(target.tty) != nil || target.appPid != nil
            }
            return true
        }
        return sessionStore.canFocusInteractiveSession(sk)
    }

    private func handleRootTapOrActivate(_ sk: SessionKey) {
        let snap = activeSnapshot
        if snap.resolution.orphanBySessionKey[sk] != nil, !canFocusRootSession(sk, in: snap) {
            toggleOrphanDetail(sk)
        } else {
            sessionStore.jump(sessionKey: sk)
        }
    }

    private func toggleOrphanDetail(_ sk: SessionKey) {
        if expandedOrphanKey == sk {
            expandedOrphanKey = nil
        } else {
            if deck.expandedDetailKey != nil {
                deck.expandedDetailKey = nil
            }
            expandedOrphanKey = sk
        }
        let updated = refreshCachedProjection()
        onLayoutSignatureChange?(updated.layoutSignature, hasTransientHeight)
    }

    private func writePasteboardVerified(_ text: String) -> Bool {
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.setString(text, forType: .string)
    }

    private func announceVoiceOver(_ message: String) {
        guard !isStaticRender else { return }
        let target: Any = monitorState.window ?? (NSApp as Any)
        NSAccessibility.post(
            element: target,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    private func performVerifiedDelegationCopy(
        fingerprint: DelegationActionFingerprint,
        rowKey: LiveRowKey,
        action: LiveCopyAction
    ) {
        // P0-04: Always verify captured immutable fingerprint against current live snapshot; NEVER re-read activeSnapshot!
        guard let verifiedCmd = sessionStore.verifiedCopyCommand(for: fingerprint, action: action) else {
            copyFeedbackBox.observable.record(rowKey: rowKey, action: action, outcome: .taskUpdated, staticRender: isStaticRender)
            return
        }
        let ok = writePasteboardVerified(verifiedCmd)
        copyFeedbackBox.observable.record(rowKey: rowKey, action: action, outcome: ok ? .copied : .failed, staticRender: isStaticRender)
        if ok {
            CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled && !isStaticRender)
            announceVoiceOver(String(format: loc("voiceOverCopiedFmt"), verifiedCmd))
        } else {
            announceVoiceOver(loc("voiceOverCopyFailed"))
        }
    }

    private func openVerifiedDelegationReplay(fingerprint: DelegationActionFingerprint) {
        guard sessionStore.openBlackBoxForDelegation(fingerprint) else { return }
        // P0-04: Only switch local deck mode AFTER live verification succeeds; never emit `.openBlackBox(nil)`!
        hoveredFilter = nil
        hoverBox.observable.endHover()
        deck.mode = .blackBox
        deckMode = .blackBox
        monitorState.deckMode = .blackBox
    }

    private func openVerifiedStandaloneReplay(fingerprint: DelegationActionFingerprint) {
        // R2 P1-4: Flip local deck mode strictly inside `onVerifiedOpen` after async playability verification succeeds!
        _ = sessionStore.openStandaloneDelegationReplay(for: fingerprint) {
            hoveredFilter = nil
            hoverBox.observable.endHover()
            deck.mode = .blackBox
            deckMode = .blackBox
            monitorState.deckMode = .blackBox
        }
    }

    private func dispatchDeck(_ event: SessionDeckEvent) {
        let effects = SessionDeckMachine.reduce(&deck, event: event)
        if deck.expandedDetailKey != nil && expandedOrphanKey != nil {
            expandedOrphanKey = nil
        }
        for effect in effects {
            switch effect {
            case .jumpToSession(let sid):
                sessionStore.jump(legacySessionId: sid)
            case .jumpToSessionKey(let sk):
                handleRootTapOrActivate(sk)
            case .openBlackBox(let preferred):
                sessionStore.openBlackBox(preferredMissionId: preferred)
            case .openBlackBoxForDelegation(let fingerprint):
                openVerifiedDelegationReplay(fingerprint: fingerprint)
            case .focusDelegationParent(let fingerprint):
                _ = sessionStore.jumpToVerifiedDelegationParent(for: fingerprint)
            case .revealRow(let rowKey):
                guard !isStaticRender else { break }
                let target = rowKey
                let gen = deck.scrollTargetGeneration
                DispatchQueue.main.async {
                    // R2 P1-3: Verify generation, mode, pending target & live visibility BEFORE calling scrollTo!
                    guard deck.scrollTargetGeneration == gen,
                          deck.mode == .live,
                          deck.pendingScrollTarget == target,
                          cachedProjection.orderedRowKeys.contains(target) else {
                        _ = SessionDeckMachine.reduce(&deck, event: .consumeScrollTarget(generation: gen))
                        return
                    }
                    onRequestScrollToRow?(target)
                    _ = SessionDeckMachine.reduce(&deck, event: .consumeScrollTarget(generation: gen))
                }
            case .copyDelegationCommand(let fingerprint, let action):
                performVerifiedDelegationCopy(fingerprint: fingerprint, rowKey: .delegation(fingerprint.key), action: action)
            case .copyCompactCommand(let sk):
                // P1-2: Re-verify canCopyCompactHint right before writing to user pasteboard!
                guard previewSnapshot != nil || sessionStore.canCopyCompactHint(for: sk) else {
                    sessionStore.showTransientHint("taskUpdated")
                    copyFeedbackBox.observable.record(rowKey: .root(sk), action: .compact, outcome: .taskUpdated, staticRender: isStaticRender)
                    break
                }
                let ok = writePasteboardVerified("/compact")
                copyFeedbackBox.observable.record(rowKey: .root(sk), action: .compact, outcome: ok ? .copied : .failed, staticRender: isStaticRender)
                if ok {
                    CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled && !isStaticRender)
                    announceVoiceOver(String(format: loc("voiceOverCopiedFmt"), "/compact"))
                } else {
                    announceVoiceOver(loc("voiceOverCopyFailed"))
                }
            case .scheduleCopyFeedbackClear:
                break
            }
        }

        switch event {
        case .setMode(.blackBox), .openBlackBox:
            hoverBox.observable.endHover()
        case .selectFilterProjected(_, let proj):
            var effectiveProj = proj
            if let ek = expandedOrphanKey, !proj.visibleRootKeys.contains(ek) {
                expandedOrphanKey = nil
                effectiveProj = computeCurrentProjection()
            }
            if cachedProjection != effectiveProj { cachedProjection = effectiveProj }
            let validRows = Set(effectiveProj.orderedRowKeys)
            hoverBox.observable.reconcile(interactiveKeys: effectiveProj.radarInteractiveKeys, nodeToVisibleRow: effectiveProj.radarNodeToVisibleRow)
            hoverBox.observable.pruneRowStates(keeping: validRows)
            copyFeedbackBox.observable.reconcile(validRows: validRows)
            onLayoutSignatureChange?(effectiveProj.layoutSignature, hasTransientHeight)
        case .syncProjection(let proj):
            var effectiveProj = proj
            if let ek = expandedOrphanKey,
               activeSnapshot.resolution.orphanBySessionKey[ek] == nil || !proj.visibleRootKeys.contains(ek) {
                expandedOrphanKey = nil
                effectiveProj = computeCurrentProjection()
            }
            if cachedProjection != effectiveProj { cachedProjection = effectiveProj }
            let validRows = Set(effectiveProj.orderedRowKeys)
            hoverBox.observable.reconcile(interactiveKeys: effectiveProj.radarInteractiveKeys, nodeToVisibleRow: effectiveProj.radarNodeToVisibleRow)
            hoverBox.observable.pruneRowStates(keeping: validRows)
            copyFeedbackBox.observable.reconcile(validRows: validRows)
        case .expandMore, .collapseMore, .revealDelegation, .toggleDetail, .expandSelectionRow, .collapseSelectionRow, .activateSelectedRow, .activateRow:
            let nextProj = refreshCachedProjection()
            hoverBox.observable.reconcile(interactiveKeys: nextProj.radarInteractiveKeys, nodeToVisibleRow: nextProj.radarNodeToVisibleRow)
            onLayoutSignatureChange?(nextProj.layoutSignature, hasTransientHeight)
        default:
            break
        }
    }

    private func switchDeckMode(_ target: SessionDeckMode) {
        guard activeDeckMode != target else { return }
        CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled && !isStaticRender)
        if target == .blackBox { hoveredFilter = nil }
        deckMode = target
        monitorState.deckMode = target
        sessionStore.deckMode = target
        if deck.mode != target { dispatchDeck(.setMode(target)) }
        else if target == .blackBox { sessionStore.openBlackBox(preferredMissionId: nil) }
    }

    private func openSessionReplay(_ session: SessionInfo) {
        CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled && !isStaticRender)
        hoveredFilter = nil
        deckMode = .blackBox
        monitorState.deckMode = .blackBox
        sessionStore.deckMode = .blackBox
        dispatchDeck(.openBlackBox(preferredMissionId: session.sessionKey.replayMissionId))
    }

    private func handleDelegationReveal(_ reveal: PendingLiveReveal) {
        // R2 P1-3: Consume strictly by ID after state publication and guard against duplicate delivery.
        guard reveal.id != lastHandledRevealId else {
            sessionStore.consumePendingLiveReveal(id: reveal.id)
            return
        }
        lastHandledRevealId = reveal.id
        sessionStore.consumePendingLiveReveal(id: reveal.id)
        // P0-08: Verify current ownership & round again right before mutating filter/expansion.
        let snap = activeSnapshot
        guard let current = snap.resolution.itemByKey[reveal.delegationKey],
              current.parentSessionKey == reveal.ownerSessionKey,
              current.round == reveal.delegationKey.round,
              snap.resolution.sessions.contains(where: { $0.sessionKey == reveal.ownerSessionKey }) else {
            sessionStore.showTransientHint("taskUpdated")
            return
        }
        let proj = refreshCachedProjection(for: snap)
        let isVis = proj.visibleDelegationKeys.contains(reveal.delegationKey)
        if activeDeckMode != .live {
            deckMode = .live
            monitorState.deckMode = .live
            sessionStore.deckMode = .live
        }
        dispatchDeck(.revealDelegation(reveal.delegationKey, parentKey: reveal.ownerSessionKey, isCurrentlyVisible: isVis))
    }

    private func handleRadarDelegationSelect(_ dk: DelegationKey, parentKey: SessionKey?) {
        let proj = cachedProjection
        let isVis = proj.visibleDelegationKeys.contains(dk)
        dispatchDeck(.revealDelegation(dk, parentKey: parentKey, isCurrentlyVisible: isVis))
    }

    var body: some View {
        let snap = activeSnapshot
        let mode = activeDeckMode
        let proj = (isStaticRender || previewSnapshot != nil) ? computeCurrentProjection(for: snap) : cachedProjection
        let showSourceIcons = showSourceBadges || proj.hasAnyDelegation
        let hintKey = activeJumpHint

        VStack(spacing: 0) {
            filterStrip(projection: proj, mode: mode)
            HairlineRule(showCrosshairs: true)

            if mode == .blackBox {
                SessionReplayDeckView(
                    sessionStore: sessionStore,
                    isActiveMode: mode == .blackBox && isActiveTab,
                    keyboardTrigger: replayKeyTrigger
                )
            } else if proj.totalTopLevelCount == 0 {
                TelemetryStateBox(
                    icon: "bubble.left.and.bubble.right",
                    tint: theme.inkMuted,
                    text: loc(showSourceIcons ? "sessionEmptyMulti" : "sessionEmpty"),
                    height: 130
                )
                HairlineRule(showCrosshairs: false)
                SpecimenColophon(note: loc("navKeyHint"), figure: "FIG. 04", plate: "Plate IV", isNoteMonospaced: true)
            } else {
                if visualMode == .instrument {
                    AgentTelemetryRadarView(
                        snapshot: snap,
                        projection: proj,
                        sessionStore: sessionStore,
                        selectedRowKey: deck.selectedRowKey,
                        showSourceIcons: showSourceIcons,
                        hoverObservable: hoverBox.observable,
                        onSelectRoot: { handleRootTapOrActivate($0.sessionKey) },
                        onSelectDelegation: { dk, pk in handleRadarDelegationSelect(dk, parentKey: pk) }
                    )
                    .equatable()
                    HairlineRule(showCrosshairs: true)
                }

                if let hintKey {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.system(size: 9.5)).foregroundColor(theme.accent)
                        monoText(loc(hintKey), 9, color: theme.inkPrimary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(theme.accent.opacity(theme.isDark ? 0.10 : 0.06))
                    .overlay(alignment: .leading) { Rectangle().fill(theme.accent).frame(width: 1.5) }
                    .transition(.opacity)
                    HairlineRule(showCrosshairs: false)
                }

                if !proj.attentionGroups.isEmpty {
                    needsAttentionSection(groups: proj.attentionGroups, snapshot: snap, projection: proj, showSourceIcons: showSourceIcons)
                    if !proj.workspaceSections.isEmpty { HairlineRule(showCrosshairs: true) }
                }

                ForEach(Array(proj.workspaceSections.enumerated()), id: \.element.id) { idx, section in
                    workspaceSectionView(section, snapshot: snap, projection: proj, showSourceIcons: showSourceIcons)
                    if idx < proj.workspaceSections.count - 1 { HairlineRule(showCrosshairs: true) }
                }

                if proj.orderedRowKeys.isEmpty {
                    monoText("—", 11, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 22)
                }

                HairlineRule(showCrosshairs: false)
                SpecimenColophon(
                    note: loc(proj.hasAnyDelegation ? "navKeyHintLive" : "navKeyHint"),
                    figure: "FIG. 04",
                    plate: "Plate IV",
                    isNoteMonospaced: true
                )
            }
        }
        .modifier(LiveTabLifecycleModifier(
            isStaticRender: isStaticRender,
            sessionStore: sessionStore,
            isActiveTab: isActiveTab,
            isPanelVisible: isPanelVisible,
            reduceMotion: reduceMotion,
            jumpHint: hintKey,
            availableListHeightPt: availableListHeightPt,
            usesLargeTypeForChildren: usesLargeTypeForChildren,
            layoutSignature: proj.layoutSignature,
            monitorState: monitorState,
            onSnapshot: { nextSnap in
                snapshot = nextSnap
                let updated = buildProjection(
                    for: nextSnap,
                    filter: deck.filter,
                    expandedMoreParents: deck.expandedMoreParents,
                    expandedDetailKey: deck.expandedDetailKey,
                    expandedOrphanKey: expandedOrphanKey,
                    selectedRowKey: deck.selectedRowKey,
                    revealedDelegationKey: deck.pendingScrollTarget?.delegationKey
                )
                dispatchDeck(.syncProjection(updated))
                onLayoutSignatureChange?(cachedProjection.layoutSignature, hasTransientHeight)
            },
            onDeckMode: { nextMode in
                deckMode = nextMode
                monitorState.deckMode = nextMode
                if nextMode == .blackBox {
                    hoveredFilter = nil
                    hoverBox.observable.endHover()
                }
                if deck.mode != nextMode { _ = SessionDeckMachine.reduce(&deck, event: .setMode(nextMode)) }
            },
            onJumpHint: { nextHint in
                jumpHint = nextHint
                onLayoutSignatureChange?(cachedProjection.layoutSignature, nextHint != nil || expandedOrphanKey != nil)
            },
            onPendingReveal: { reveal in
                handleDelegationReveal(reveal)
            },
            onStandaloneProbeRev: { rev in
                // R2 P1-4: Only trigger view refresh when a detail drawer displaying the standalone Replay chip is open.
                if deck.expandedDetailKey != nil || expandedOrphanKey != nil {
                    standaloneReplayProbeRev = rev
                }
            },
            onLayoutInputsChanged: {
                let updated = refreshCachedProjection()
                onLayoutSignatureChange?(updated.layoutSignature, hasTransientHeight)
            },
            onLayoutSignature: { sig in
                onLayoutSignatureChange?(sig, hasTransientHeight)
            },
            onPanelVisibleChanged: { visible in
                if visible { refreshCodexHandler() }
                monitorState.isPanelVisible = visible
                if !visible {
                    hoveredFilter = nil
                    hoveredMode = nil
                    hoverBox.observable.endHover()
                }
            },
            onActiveTabChanged: { active in
                monitorState.isActiveTab = active
            },
            onAppearLive: {
                if isPanelVisible { refreshCodexHandler() }
                snapshot = sessionStore.liveSnapshot
                deckMode = sessionStore.deckMode
                jumpHint = sessionStore.jumpHint
                monitorState.isPanelVisible = isPanelVisible
                monitorState.isActiveTab = isActiveTab
                monitorState.deckMode = sessionStore.deckMode
                monitorState.onKeyAction = { action in handleRoutedKeyAction(action) }
                if deck.mode != sessionStore.deckMode { _ = SessionDeckMachine.reduce(&deck, event: .setMode(sessionStore.deckMode)) }
                let initialProj = refreshCachedProjection(for: sessionStore.liveSnapshot)
                dispatchDeck(.syncProjection(initialProj))
                onLayoutSignatureChange?(initialProj.layoutSignature, hasTransientHeight)
                installKeyMonitor()
                if let pending = sessionStore.pendingLiveReveal {
                    handleDelegationReveal(pending)
                }
            },
            onDisappearLive: {
                if let m = keyMonitor {
                    NSEvent.removeMonitor(m)
                    keyMonitor = nil
                }
                copyFeedbackBox.observable.cancelTimers()
                monitorState.window = nil
                monitorState.onKeyAction = nil
                monitorState.focusedActionTokens.removeAll()
                hoverBox.observable.endHover()
            }
        ))
    }

    private func handleRoutedKeyAction(_ action: SessionKeyAction) -> Bool {
        let proj = cachedProjection
        switch action {
        case .moveSelection(let delta):
            dispatchDeck(.moveSelectionRow(delta: delta, projection: proj))
            return true
        case .expandSelection:
            dispatchDeck(.expandSelectionRow(projection: proj))
            return true
        case .collapseSelection:
            dispatchDeck(.collapseSelectionRow(projection: proj))
            return true
        case .activateSelected:
            guard !proj.orderedRowKeys.isEmpty else { return false }
            dispatchDeck(.activateSelectedRow(projection: proj))
            return true
        case .replayTogglePlay, .replayStepPrev, .replayStepNext:
            guard sessionStore.activeReplay != nil else { return false }
            let cmd: ReplayKeyboardCommand = action == .replayTogglePlay ? .togglePlay : (action == .replayStepPrev ? .stepPrev : .stepNext)
            replayKeyTrigger = ReplayKeyboardTrigger(id: (replayKeyTrigger?.id ?? 0) &+ 1, command: cmd)
            return true
        case .ignore:
            return false
        }
    }

    // MARK: Filter Index Strip & Mode Toggle (Fixed 20pt Content Height)

    private func filterStrip(projection: LiveProjection, mode: SessionDeckMode) -> some View {
        let counts = projection.filterCounts
        let chips: [(kind: SessionStatusFilter, label: String, count: Int, tint: Color?)] = [
            (.all, loc("filterAll"), counts.all, nil),
            (.running, loc("filterRunning"), counts.running, theme.accent),
            (.waiting, loc("filterWaiting"), counts.waiting, theme.signalAmber),
            (.done, loc("filterDone"), counts.done, theme.signalGreen),
        ]

        return HStack(spacing: 3) {
            if mode == .live {
                if projection.totalTopLevelCount == 0 {
                    HStack(spacing: 5) {
                        Rectangle().fill(theme.inkMuted.opacity(0.45)).frame(width: 4, height: 4)
                        monoText(String(format: loc("liveTagFmt"), 0), 8.5, color: theme.inkMuted, tracking: 0.65, tabular: true).lineLimit(1)
                    }
                } else {
                    ForEach(chips, id: \.kind) { item in
                        let selected = (deck.filter == item.kind), hovered = (!isStaticRender && hoveredFilter == item.kind)
                        let chipBody = HStack(spacing: 4) {
                            if selected {
                                Rectangle().fill(item.tint ?? theme.accent).frame(width: 4, height: 4).rotationEffect(item.kind == .waiting ? .degrees(45) : .zero)
                            } else if let tint = item.tint {
                                Rectangle().fill(tint.opacity(item.count > 0 ? 0.72 : 0.25)).frame(width: 3.5, height: 3.5).rotationEffect(item.kind == .waiting ? .degrees(45) : .zero)
                            }
                            monoText(item.label, 8.5, weight: selected ? .semibold : .regular,
                                     color: selected ? theme.inkPrimary : (hovered ? theme.inkPrimary.opacity(0.85) : theme.inkSecondary), tracking: 0.55).lineLimit(1)
                            monoText("\(item.count)", 8.5, weight: selected ? .medium : .regular,
                                     color: selected ? (item.kind == .waiting ? theme.signalAmber : theme.accent) : theme.inkMuted, tabular: true).lineLimit(1)
                        }
                        .padding(.horizontal, 6).frame(height: 20)
                        .background(ZStack(alignment: .bottom) {
                            if selected {
                                Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.55))
                                Rectangle().fill(theme.accent).frame(height: 1.5)
                            } else if hovered { Rectangle().fill(theme.surfaceRaised.opacity(0.32)) }
                        })
                        if isStaticRender {
                            chipBody
                        } else {
                            chipBody
                                .contentShape(Rectangle())
                                .onHover { hoveredFilter = $0 ? item.kind : (hoveredFilter == item.kind ? nil : hoveredFilter) }
                                .onTapGesture {
                                    let nextProj = buildProjection(
                                        for: activeSnapshot,
                                        filter: item.kind,
                                        expandedMoreParents: deck.expandedMoreParents,
                                        expandedDetailKey: deck.expandedDetailKey,
                                        expandedOrphanKey: expandedOrphanKey,
                                        selectedRowKey: deck.selectedRowKey
                                    )
                                    // R2 P1-5: dispatchDeck(.selectFilterProjected) reports unified (layoutSignature, hasTransientHeight).
                                    dispatchDeck(.selectFilterProjected(item.kind, projection: nextProj))
                                }
                                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                                .accessibilityLabel("\(item.label) \(item.count)")
                        }
                    }
                }
            } else {
                HStack(spacing: 5) {
                    Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                    monoText(loc("replayDeckHeaderTag"), 8.5, weight: .semibold, color: theme.inkPrimary, tracking: 0.8).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            deckModeToggle(mode: mode).fixedSize()
        }
        .frame(height: 20).padding(.horizontal, 14).padding(.vertical, 5)
    }

    private func deckModeToggle(mode: SessionDeckMode) -> some View {
        let items: [(mode: SessionDeckMode, label: String)] = [(.live, loc("sessionModeLive")), (.blackBox, loc("sessionModeBlackBox"))]
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let selected = (mode == item.mode), hovered = (!isStaticRender && hoveredMode == item.mode)
                let labelView = HStack(spacing: 3.5) {
                    if item.mode == .blackBox { Rectangle().fill(selected ? theme.accent : theme.inkMuted.opacity(0.5)).frame(width: 3.5, height: 3.5) }
                    monoText(item.label, 7.5, weight: selected ? .semibold : .regular,
                             color: selected ? theme.accent : (hovered ? theme.inkPrimary : theme.inkSecondary), tracking: 0.55).lineLimit(1)
                }
                .padding(.horizontal, 6.5).frame(height: 17)
                .background(selected ? theme.accent.opacity(theme.isDark ? 0.18 : 0.11) : (hovered ? theme.surfaceRaised.opacity(0.55) : Color.clear))

                if isStaticRender {
                    labelView
                } else {
                    labelView
                        .contentShape(Rectangle())
                        .pointingCursor("session-deck-mode-\(idx)") { hoveredMode = $0 ? item.mode : (hoveredMode == item.mode ? nil : hoveredMode) }
                        .onTapGesture { switchDeckMode(item.mode) }
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityLabel(item.label)
                }
                if idx == 0 { Rectangle().fill(theme.hairlineStrong.opacity(0.75)).frame(width: 0.75, height: 12) }
            }
        }
        .background(theme.surface.opacity(theme.isDark ? 0.65 : 0.75))
        .overlay(Rectangle().stroke(theme.hairlineStrong.opacity(0.80), lineWidth: 0.75))
    }

    // MARK: Sections & Group Rendering

    private func needsAttentionSection(
        groups: [LiveRootGroupProjection],
        snapshot: LiveSessionSnapshot,
        projection: LiveProjection,
        showSourceIcons: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Rectangle().fill(theme.signalAmber).frame(width: 4, height: 4).rotationEffect(.degrees(45))
                monoText("04.2", 8, weight: .semibold, color: theme.signalAmber.opacity(0.92))
                monoText(loc("needsAttention"), 8, weight: .medium, color: theme.signalAmber, tracking: 0.95)
                Spacer(minLength: 4)
                monoText(String(format: "%02d", groups.count), 8, color: theme.signalAmber.opacity(0.9), tabular: true)
            }
            groupList(
                groups,
                snapshot: snapshot,
                projection: projection,
                dividerColor: theme.signalAmber.opacity(theme.isDark ? 0.16 : 0.14),
                showWorkspace: true,
                showSourceIcons: showSourceIcons
            )
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(theme.signalAmber.opacity(theme.isDark ? 0.055 : 0.045))
        .overlay(alignment: .leading) { Rectangle().fill(theme.signalAmber).frame(width: 1.5) }
    }

    private func workspaceSectionView(
        _ section: LiveWorkspaceSection,
        snapshot: LiveSessionSnapshot,
        projection: LiveProjection,
        showSourceIcons: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let header = HStack(spacing: 5) {
                monoText("+", 8.5, weight: .semibold, color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(0.9))
                monoText(section.label.uppercased(), 8, weight: .medium, color: theme.inkSecondary, tracking: 0.95).lineLimit(1)
                Spacer(minLength: 4)
                monoText(String(format: "%02d", section.groups.count), 8, color: theme.inkMuted, tabular: true)
            }
            if isStaticRender { header } else { header.help(section.cwd) }
            groupList(
                section.groups,
                snapshot: snapshot,
                projection: projection,
                dividerColor: theme.hairline.opacity(0.45),
                showWorkspace: false,
                showSourceIcons: showSourceIcons
            )
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func refreshCodexHandler() {
        guard previewSnapshot == nil, !isStaticRender, let probe = URL(string: "codex://threads/probe") else { return }
        codexHandlerAvailable = NSWorkspace.shared.urlForApplication(toOpen: probe) != nil
    }

    private func copyAction(_ action: LiveCopyAction, item: DelegationItem, row: LiveRowKey) {
        let command = SessionLogic.resolvedCopyCommand(for: item, action: action)
        performVerifiedDelegationCopy(fingerprint: item.actionFingerprint(expectedCommand: command), rowKey: row, action: action)
    }

    private func detailDrawer(
        _ item: DelegationItem, row: LiveRowKey, snapshot: LiveSessionSnapshot,
        cwd: String, continueRail: Bool, canFocus: Bool, canReplay: Bool
    ) -> some View {
        let fp = DelegationActionFingerprint(item: item, sourceAuthEpoch: snapshot.sourceAuthEpoch)
        let authorized = snapshot.enabledSources.contains(item.childSource)
        return DelegationDetailDrawer(
            item: item, continueVerticalRail: continueRail, showTreeRail: row.delegationKey != nil,
            parentWorkspaceCwd: cwd, canFocusInteractiveChild: canFocus, canOpenStandaloneReplay: canReplay,
            copyFeedbackState: copyFeedbackBox.observable.rowState(for: row), monitorState: monitorState,
            sessionStore: sessionStore, epoch: snapshot.sourceAuthEpoch,
            observeStream: authorized && isActiveTab && isPanelVisible && deckMode == .live && previewSnapshot == nil,
            canOpenCodex: authorized && codexHandlerAvailable && item.codexThreadURL != nil,
            onCodex: { sessionStore.openDelegationInCodexApp(key: item.key, fingerprint: fp) },
            onCopy: { copyAction($0, item: item, row: row) },
            onJumpParent: { _ = sessionStore.jumpToVerifiedDelegationParent(for: fp) },
            onFocusTerminal: { _ = sessionStore.focusInteractiveChild(for: fp) },
            onReplayCombined: { openVerifiedDelegationReplay(fingerprint: fp) },
            onReplayStandalone: { openVerifiedStandaloneReplay(fingerprint: fp) }
        )
    }

    private func groupList(
        _ groups: [LiveRootGroupProjection],
        snapshot: LiveSessionSnapshot,
        projection: LiveProjection,
        dividerColor: Color,
        showWorkspace: Bool,
        showSourceIcons: Bool
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { idx, group in
                let sk = group.session.sessionKey
                let rootRowKey = LiveRowKey.root(sk)
                let ctx = snapshot.contextSnapshotsByKey[sk]
                let canCompact: Bool = {
                    if previewSnapshot != nil {
                        return ctx?.needsCompactHint == true
                            && group.session.kind != "delegated"
                            && !SessionLogic.isSyntheticTemporarySessionId(group.session.sessionId)
                            && SessionSurfaceBadge.from(entrypoint: group.session.entrypoint, surface: group.session.surface) != nil
                    }
                    return sessionStore.canCopyCompactHint(for: sk)
                }()
                let canFocusRoot = canFocusRootSession(sk, in: snapshot)

                ParentSessionRow(
                    group: group,
                    rowIndex: idx + 1,
                    workspacePrefix: showWorkspace ? group.workspaceLabel : nil,
                    titleText: resolvedTitle(for: group.session, snapshot: snapshot),
                    instructionText: snapshot.instructionsByKey[sk],
                    contextSnapshot: ctx,
                    canCopyCompact: canCompact,
                    canFocusRoot: canFocusRoot,
                    showSourceIcon: showSourceIcons,
                    isKeyboardSelected: deck.selectedRowKey == rootRowKey || expandedOrphanKey == sk,
                    rowHover: hoverBox.observable.rowState(for: rootRowKey),
                    copyFeedbackState: copyFeedbackBox.observable.rowState(for: rootRowKey),
                    monitorState: monitorState,
                    onJump: { handleRootTapOrActivate(sk) },
                    onCopyCompact: { dispatchDeck(.requestCopyCompact(sk, projection: projection)) },
                    onCollapseMore: { dispatchDeck(.collapseMore(parentKey: sk, projection: projection)) },
                    onOpenReplay: {
                        if let orphan = group.orphanDelegation {
                            if orphan.rootSessionKey != nil || orphan.parentSessionKey != nil {
                                openVerifiedDelegationReplay(fingerprint: orphan.actionFingerprint)
                            } else if orphan.verifiedThreadId != nil,
                                      !SessionLogic.isSyntheticTemporarySessionId(orphan.verifiedThreadId!),
                                      snapshot.enabledSources.contains(orphan.childSource) {
                                openVerifiedStandaloneReplay(fingerprint: orphan.actionFingerprint)
                            } else {
                                openVerifiedDelegationReplay(fingerprint: orphan.actionFingerprint)
                            }
                        } else {
                            openSessionReplay(group.session)
                        }
                    },
                    onCopyDelegationFromMenu: { fingerprint, action in
                        // R2 P0-3: Verify target is STILL visible in current projection AND matches immutable fingerprint!
                        guard cachedProjection.visibleDelegationKeys.contains(fingerprint.key) else {
                            sessionStore.showTransientHint("taskUpdated")
                            copyFeedbackBox.observable.record(
                                rowKey: .delegation(fingerprint.key),
                                action: action,
                                outcome: .taskUpdated,
                                staticRender: isStaticRender
                            )
                            return
                        }
                        performVerifiedDelegationCopy(
                            fingerprint: fingerprint,
                            rowKey: .delegation(fingerprint.key),
                            action: action
                        )
                    },
                    onNewDesktopSession: { sessionStore.createNewDesktopSession() }
                )
                .id(rootRowKey)

                // P0-07: Non-interactive orphan delegation roots expand inline detail drawer on click/Enter.
                if expandedOrphanKey == sk, let orphan = group.orphanDelegation {
                    let _ = standaloneReplayProbeRev
                    let canSoloReplay: Bool = {
                        if previewSnapshot != nil {
                            return snapshot.enabledSources.contains(orphan.childSource) && orphan.verifiedThreadId != nil
                        }
                        return sessionStore.canOpenStandaloneDelegationReplay(for: orphan)
                    }()
                    detailDrawer(orphan, row: rootRowKey, snapshot: snapshot, cwd: group.session.cwd,
                                 continueRail: false, canFocus: false, canReplay: canSoloReplay)
                }

                let totalChildSlots = group.visibleChildren.count + (group.hiddenOrdinaryCount > 0 ? 1 : 0)
                ForEach(Array(group.visibleChildren.enumerated()), id: \.element.key) { childIdx, child in
                    let cRowKey = LiveRowKey.delegation(child.key)
                    let isLastSlot = (childIdx == totalChildSlots - 1)
                    let isDetailOpen = (deck.expandedDetailKey == child.key)
                    let primary = child.rowAction(codexAvailable: codexHandlerAvailable && snapshot.enabledSources.contains(.codex))
                    let childBaseFp = DelegationActionFingerprint(item: child, sourceAuthEpoch: snapshot.sourceAuthEpoch)

                    DelegationChildRow(
                        item: child,
                        primary: primary,
                        isLastSibling: isLastSlot,
                        isDetailExpanded: isDetailOpen,
                        isKeyboardSelected: deck.selectedRowKey == cRowKey,
                        rowHover: hoverBox.observable.rowState(for: cRowKey),
                        copyFeedbackState: copyFeedbackBox.observable.rowState(for: cRowKey),
                        monitorState: monitorState,
                        onToggleDetail: {
                            dispatchDeck(.toggleDetail(child.key, projection: projection))
                        },
                        onPrimaryAction: {
                            switch primary {
                            case .parent: _ = sessionStore.jumpToVerifiedDelegationParent(for: childBaseFp)
                            case .codex: sessionStore.openDelegationInCodexApp(key: child.key, fingerprint: childBaseFp)
                            case .copy(let action): copyAction(action, item: child, row: cRowKey)
                            case .starting, .none: break
                            }
                        },
                        onReplay: {
                            openVerifiedDelegationReplay(fingerprint: childBaseFp)
                        }
                    )
                    .id(cRowKey)

                    if isDetailOpen {
                        let _ = standaloneReplayProbeRev
                        let canFocusTerm: Bool = {
                            if previewSnapshot != nil {
                                guard child.kind == .matchedLive, let ck = child.childSessionKey, let t = snapshot.targetsByKey[ck] else { return false }
                                return SessionLogic.devTTY(t.tty) != nil || t.appPid != nil
                            }
                            return sessionStore.canFocusInteractiveChild(for: child)
                        }()
                        let canSoloReplay: Bool = {
                            if previewSnapshot != nil {
                                return snapshot.enabledSources.contains(child.childSource) && child.verifiedThreadId != nil
                            }
                            return sessionStore.canOpenStandaloneDelegationReplay(for: child)
                        }()
                        detailDrawer(child, row: cRowKey, snapshot: snapshot, cwd: group.session.cwd,
                                     continueRail: !isLastSlot, canFocus: canFocusTerm, canReplay: canSoloReplay)
                    }
                }

                if group.hiddenOrdinaryCount > 0 {
                    let moreRowKey = LiveRowKey.more(parentKey: sk)
                    DelegationMoreRow(
                        parentKey: sk,
                        hiddenCount: group.hiddenOrdinaryCount,
                        isKeyboardSelected: deck.selectedRowKey == moreRowKey,
                        monitorState: monitorState,
                        onExpand: { dispatchDeck(.expandMore(parentKey: sk, projection: projection)) }
                    )
                    .id(moreRowKey)
                }

                if idx < groups.count - 1 {
                    Rectangle().fill(dividerColor).frame(height: 0.5).padding(.leading, 22)
                }
            }
        }
    }

    private func resolvedTitle(for session: SessionInfo, snapshot: LiveSessionSnapshot) -> String {
        if let t = snapshot.titlesByKey[session.sessionKey], !t.isEmpty { return t }
        if let t = session.title, !t.isEmpty { return t }
        let base = SessionLogic.basename(session.cwd)
        return base.isEmpty ? loc("sessionUntitled") : base
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        let state = monitorState
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let hw = state.window, event.window === hw else { return event }
            let raw = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            var mods = SessionKeyModifiers()
            for (flag, mod): (NSEvent.ModifierFlags, SessionKeyModifiers) in [
                (.command, .command), (.option, .option), (.control, .control), (.shift, .shift), (.numericPad, .numericPad), (.function, .function),
            ] where raw.contains(flag) { mods.insert(mod) }

            let routed = SessionKeyRouter.route(
                keyCode: event.keyCode,
                modifiers: mods,
                isPanelVisible: state.isPanelVisible,
                isSessionTabActive: state.isActiveTab,
                mode: state.deckMode
            )
            guard routed != .ignore else { return event }
            // P0-06: Yield Return/Enter to any keyboard-focused individual action control!
            if routed == .activateSelected {
                let yieldsToFocusedAction = MainActor.assumeIsolated { state.hasFocusedActionControl }
                if yieldsToFocusedAction { return event }
            }
            let consumed = MainActor.assumeIsolated { state.onKeyAction?(routed) ?? false }
            return consumed ? nil : event
        }
    }
}

// MARK: - Static-Render-Safe Lifecycle & Subscriptions

private struct LiveTabLifecycleModifier: ViewModifier {
    let isStaticRender: Bool
    let sessionStore: SessionStore
    let isActiveTab: Bool
    let isPanelVisible: Bool
    let reduceMotion: Bool
    let jumpHint: String?
    let availableListHeightPt: Double?
    let usesLargeTypeForChildren: Bool
    let layoutSignature: LiveLayoutSignature
    let monitorState: SessionMonitorState
    let onSnapshot: (LiveSessionSnapshot) -> Void
    let onDeckMode: (SessionDeckMode) -> Void
    let onJumpHint: (String?) -> Void
    let onPendingReveal: (PendingLiveReveal) -> Void
    let onStandaloneProbeRev: (UInt64) -> Void
    let onLayoutInputsChanged: () -> Void
    let onLayoutSignature: (LiveLayoutSignature) -> Void
    let onPanelVisibleChanged: (Bool) -> Void
    let onActiveTabChanged: (Bool) -> Void
    let onAppearLive: () -> Void
    let onDisappearLive: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStaticRender {
            content
        } else {
            content
                .background {
                    HostWindowProbe { if monitorState.window !== $0 { monitorState.window = $0 } }
                        .frame(width: 0, height: 0)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: jumpHint)
                .onReceive(sessionStore.$liveSnapshot.removeDuplicates()) { onSnapshot($0) }
                .onReceive(sessionStore.$deckMode.removeDuplicates()) { onDeckMode($0) }
                .onReceive(sessionStore.$jumpHint.removeDuplicates()) { onJumpHint($0) }
                // R2 P1-3: Deliver reveal strictly after `@Published` state mutation completes on main queue.
                .onReceive(sessionStore.$pendingLiveReveal.compactMap { $0 }.removeDuplicates().receive(on: DispatchQueue.main)) { onPendingReveal($0) }
                .onReceive(sessionStore.$standaloneReplayProbeRevision.removeDuplicates()) { onStandaloneProbeRev($0) }
                .onChange(of: availableListHeightPt) { _ in onLayoutInputsChanged() }
                .onChange(of: usesLargeTypeForChildren) { _ in onLayoutInputsChanged() }
                .onChange(of: layoutSignature) { onLayoutSignature($0) }
                .onChange(of: isActiveTab) { onActiveTabChanged($0) }
                .onChange(of: isPanelVisible) { onPanelVisibleChanged($0) }
                .onAppear(perform: onAppearLive)
                .onDisappear(perform: onDisappearLive)
        }
    }
}

// MARK: - Parent Session Row (382pt Net Width, Mutually-Exclusive Compact & Replay Targets)

private struct ParentSessionRow: View {
    let group: LiveRootGroupProjection
    let rowIndex: Int
    let workspacePrefix: String?
    let titleText: String
    let instructionText: String?
    let contextSnapshot: SessionContextSnapshot?
    let canCopyCompact: Bool
    let canFocusRoot: Bool
    let showSourceIcon: Bool
    let isKeyboardSelected: Bool
    @ObservedObject var rowHover: LiveRowHoverState
    @ObservedObject var copyFeedbackState: LiveRowCopyFeedbackState
    let monitorState: SessionMonitorState
    let onJump: () -> Void
    let onCopyCompact: () -> Void
    let onCollapseMore: () -> Void
    let onOpenReplay: () -> Void
    let onCopyDelegationFromMenu: (DelegationActionFingerprint, LiveCopyAction) -> Void
    let onNewDesktopSession: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @State private var hoveringBody = false
    @State private var hoveringCompact = false
    @State private var hoveringCollapse = false
    @State private var hoveringReplay = false

    private var session: SessionInfo { group.session }
    private var orig: OriginalParentState { group.originalParentState }
    private var rowKey: LiveRowKey { .root(session.sessionKey) }
    private var hasDisplayedChildren: Bool { !group.visibleChildren.isEmpty || group.hiddenOrdinaryCount > 0 }
    private var compactFeedback: LiveCopyFeedback? {
        guard let fb = copyFeedbackState.feedback, fb.action == .compact else { return nil }
        return fb
    }

    private var ownDotKind: SessionLogic.SessionDotKind {
        SessionLogic.dotKind(status: orig.status, doneUnseen: group.isDoneUnseen)
    }

    private var surfaceBadge: SessionSurfaceBadge? {
        SessionSurfaceBadge.from(entrypoint: session.entrypoint, surface: session.surface)
    }

    private var surfaceCode: String? {
        switch surfaceBadge {
        case .cli: return "CLI"
        case .desktop: return "DESK"
        case .ide: return "IDE"
        case nil: return nil
        }
    }

    private var ownStatusLabel: String {
        if orig.hasError { return orig.faultReason ?? "Error" }
        if orig.isStalled { return "Stalled" }
        if ownDotKind == .doneUnseen { return loc("sessionFinishedUnread") }
        switch orig.status {
        case .busy:         return loc("sessionWorking")
        case .waiting:      return loc(orig.waitReason == .needsConfirmation ? "sessionNeedsConfirm" : "sessionWaitingInput")
        case .idle, .shell: return loc("sessionIdle")
        case .unknown:      return loc("sessionRunning")
        }
    }

    var body: some View {
        let isSelected = isKeyboardSelected || (!isStaticRender && rowHover.isRadarHovered)
        let ownWaiting = (orig.status == .waiting)
        let ownError = orig.hasError
        let ownStalled = orig.isStalled
        let active = (!isStaticRender && hoveringBody) || isSelected
        let focusTint = ownError ? theme.signalRed : ((ownWaiting || ownStalled) ? theme.signalAmber : theme.accent)

        // Parent row ALWAYS displays parent's OWN live activity & wait reason (never clobbered by delegated child summary).
        let fallbackSubtitle = (instructionText?.isEmpty == false ? instructionText! : loc("sessionNoPrompt"))
        let subtitleBody: String = {
            if orig.status == .busy, let act = orig.liveActivity, !act.isEmpty {
                return orig.isStalled ? "STALLED · \(act)" : act
            }
            if orig.isStalled { return "STALLED · \(fallbackSubtitle)" }
            if !hasDisplayedChildren, let child = session.delegatedChildSummary {
                return child.inlineSubtitle
            }
            return fallbackSubtitle
        }()
        let subtitleColor: Color = {
            if ownError { return theme.signalRed.opacity(0.92) }
            if ownStalled { return theme.signalAmber.opacity(0.92) }
            return theme.inkSecondary.opacity(0.86)
        }()

        let rowVisual = HStack(spacing: 6) {
            // Sibling 1: Left identity & dot column (jump target)
            HStack(spacing: 6) {
                if showSourceIcon {
                    let iconView = AgentSourceIcon(
                        source: session.source,
                        size: 14,
                        color: active ? theme.inkPrimary : theme.inkSecondary
                    )
                    .equatable()
                    .frame(width: 14, height: 14)
                    if isStaticRender { iconView } else { iconView.help(session.source.displayName) }
                } else {
                    monoText(String(format: "%02d", rowIndex), 7.5, color: active ? focusTint : theme.inkMuted.opacity(0.72), tabular: true)
                        .frame(width: 14, alignment: .leading)
                }

                Group {
                    if ownError {
                        Circle().fill(theme.signalRed).frame(width: 5.5, height: 5.5).frame(width: 12, height: 12)
                    } else if ownWaiting || ownStalled {
                        RadarStatusDot(kind: .waiting)
                    } else {
                        RadarStatusDot(kind: ownDotKind)
                    }
                }
                .accessibilityLabel(ownStatusLabel)
            }
            .frame(minHeight: 30)
            .modifier(LiveRowTapModifier(
                isStaticRender: isStaticRender,
                cursorToken: "session-row-left-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)",
                a11yLabel: "\(titleText), \(ownStatusLabel)",
                onHover: { hoveringBody = $0 },
                onTap: onJump
            ))

            // Sibling 2: Main 2-line content column (jumpable parts strictly sibling to COMPACT & Collapse controls)
            VStack(alignment: .leading, spacing: 2.5) {
                // Line 1: Title + surface + swarm + own status tag (+ optional sibling Collapse toggle)
                HStack(spacing: 5) {
                    HStack(spacing: 5) {
                        Text(titleText)
                            .font(.system(size: 11, weight: (ownWaiting || ownStalled || ownError) ? .medium : .regular))
                            .foregroundColor(active || ownWaiting || ownStalled || ownError ? theme.inkPrimary : theme.inkPrimary.opacity(0.90))
                            .lineLimit(1).truncationMode(.tail)
                            .layoutPriority(2)
                        if let code = surfaceCode {
                            monoText(code, 7, color: theme.inkMuted, tracking: 0.55)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(theme.surfaceRaised.opacity(theme.isDark ? 0.25 : 0.42))
                                .overlay(Rectangle().stroke(theme.hairline.opacity(0.80), lineWidth: 0.55))
                                .fixedSize()
                        }
                        if session.swarmWorkerCount > 0 {
                            let swarmTint = orig.status == .busy ? theme.accent : theme.inkSecondary
                            monoText("SWARM · \(session.swarmWorkerCount)W", 7, weight: .semibold, color: swarmTint, tracking: 0.45, tabular: true)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(swarmTint.opacity(theme.isDark ? 0.14 : 0.09))
                                .overlay(Rectangle().stroke(swarmTint.opacity(0.45), lineWidth: 0.55))
                                .fixedSize()
                        }
                        Spacer(minLength: 4)
                        ownRightStatusTag(ownWaiting: ownWaiting, ownError: ownError, ownStalled: ownStalled)
                    }
                    .modifier(LiveRowTapModifier(
                        isStaticRender: isStaticRender,
                        cursorToken: "session-row-top-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)",
                        a11yLabel: titleText,
                        onHover: { hoveringBody = $0 },
                        onTap: onJump
                    ))

                    if group.canCollapseMore {
                        collapseMoreChip
                    }
                }

                // Line 2: Parent's own subtitle (+ optional sibling clickable COMPACT chip + context meter)
                HStack(spacing: 5) {
                    HStack(spacing: 4) {
                        Text(workspacePrefix.map { "\($0) · \(subtitleBody)" } ?? subtitleBody)
                            .font(.system(size: 9.5))
                            .foregroundColor(subtitleColor)
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if let ctx = contextSnapshot, let thermalText = ctx.cacheThermal.badgeText {
                            let thermalColor: Color = {
                                if case .cooling = ctx.cacheThermal { return theme.signalAmber }
                                return theme.signalRed
                            }()
                            DiamondTagBadge(text: thermalText, color: thermalColor, fontSize: 7, showDiamond: false, tracking: 0.25)
                                .fixedSize()
                        }
                    }
                    .modifier(LiveRowTapModifier(
                        isStaticRender: isStaticRender,
                        cursorToken: "session-row-sub-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)",
                        a11yLabel: subtitleBody,
                        onHover: { hoveringBody = $0 },
                        onTap: onJump
                    ))

                    if let ctx = contextSnapshot, ctx.needsCompactHint {
                        compactHintChip
                    }

                    if let ctx = contextSnapshot {
                        contextBarAndPercent(ctx)
                            .fixedSize()
                            .modifier(LiveRowTapModifier(
                                isStaticRender: isStaticRender,
                                cursorToken: "session-row-ctx-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)",
                                a11yLabel: "\(loc("contextRemainingShort")) \(ctx.remainingPercent)%",
                                onHover: { hoveringBody = $0 },
                                onTap: onJump
                            ))
                    }
                }
            }

            // Sibling 3: Always-visible Replay hit target (24×24, strictly non-bubbling)
            replayButton(active: active)
        }
        .padding(.vertical, 6).padding(.horizontal, 5)
        .background(active ? focusTint.opacity(theme.isDark ? 0.11 : 0.06) : Color.clear)
        .overlay(alignment: .leading) { if isSelected { Rectangle().fill(focusTint).frame(width: 1.5) } }

        let visibleCopyable: [(child: DelegationItem, fp: DelegationActionFingerprint, action: LiveCopyAction)] = group.visibleChildren.compactMap { child in
            guard let cmd = child.actionCapability.copyableCommand,
                  let act = liveCopyAction(for: child.actionCapability) else { return nil }
            return (child, child.actionFingerprint(expectedCommand: cmd), act)
        }
        let showNewDesktopMenu = (session.source == .antigravity && surfaceBadge == .desktop)
        let hasAnyContextMenu = canCopyCompact || !visibleCopyable.isEmpty || showNewDesktopMenu

        if isStaticRender || !hasAnyContextMenu {
            rowVisual
        } else {
            rowVisual
                .contextMenu {
                    if canCopyCompact {
                        Button(loc("contextMenuCopyCompact")) { onCopyCompact() }
                    }
                    if !visibleCopyable.isEmpty {
                        if canCopyCompact { Divider() }
                        ForEach(visibleCopyable, id: \.child.key) { entry in
                            let taskLabel = shortDelegationLabel(entry.child, maxLen: 26)
                            Button(String(format: loc("delegationContextCopyItemFmt"), entry.child.round, taskLabel)) {
                                onCopyDelegationFromMenu(entry.fp, entry.action)
                            }
                        }
                    }
                    if showNewDesktopMenu {
                        if canCopyCompact || !visibleCopyable.isEmpty { Divider() }
                        Button(loc("contextMenuNewDesktopSession")) { onNewDesktopSession() }
                    }
                }
        }
    }

    @ViewBuilder
    private func ownRightStatusTag(ownWaiting: Bool, ownError: Bool, ownStalled: Bool) -> some View {
        let arrowSuffix = canFocusRoot ? " ↗" : ""
        if ownWaiting {
            if let tool = orig.waitingToolName {
                let badge = DiamondTagBadge(
                    text: "WAIT · \(LiveWaitingToolGate.abbreviateToolName(tool))\(arrowSuffix)",
                    color: theme.signalAmber, showDiamond: false
                ).fixedSize()
                if isStaticRender { badge } else { badge.help(tool) }
            } else {
                DiamondTagBadge(
                    text: "\(loc(orig.waitReason == .needsConfirmation ? "badgeConfirm" : "badgeInput"))\(arrowSuffix)",
                    color: theme.signalAmber, showDiamond: false
                ).fixedSize()
            }
        } else if ownError {
            let badge = DiamondTagBadge(text: "ERR", color: theme.signalRed, showDiamond: false).fixedSize()
            if isStaticRender { badge } else { badge.help(orig.faultReason ?? "Error") }
        } else if ownStalled {
            DiamondTagBadge(text: "STALLED\(arrowSuffix)", color: theme.signalAmber, showDiamond: false).fixedSize()
        } else if ownDotKind == .doneUnseen {
            DiamondTagBadge(text: loc("badgeDone"), color: theme.signalGreen, showDiamond: false).fixedSize()
        } else if let updated = session.updatedAt {
            monoText(timeAgo(Date(timeIntervalSince1970: updated / 1000), loc), 8, color: theme.inkMuted, tabular: true).fixedSize()
        }
    }

    private var collapseMoreChip: some View {
        let hovered = !isStaticRender && hoveringCollapse
        let chip = HStack(spacing: 2) {
            Image(systemName: "chevron.up").font(.system(size: 6.5, weight: .bold))
            monoText(loc("delegationCollapseRunning"), 7, weight: .medium, color: hovered ? theme.accent : theme.inkMuted, tracking: 0.3)
        }
        .padding(.horizontal, 4.5).frame(height: 16)
        .background(hovered ? theme.accent.opacity(theme.isDark ? 0.16 : 0.10) : theme.surfaceRaised.opacity(theme.isDark ? 0.25 : 0.45))
        .overlay(Rectangle().stroke(hovered ? theme.accent.opacity(0.60) : theme.hairline.opacity(0.80), lineWidth: 0.55))
        .fixedSize()

        return Group {
            if isStaticRender {
                chip
            } else {
                chip
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .pointingCursor("session-collapse-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)") { hoveringCollapse = $0 }
                    .onTapGesture(perform: onCollapseMore)
                    .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onCollapseMore))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc("delegationCollapseRunning"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onCollapseMore() }
            }
        }
    }

    private var compactHintChip: some View {
        let fbOutcome = compactFeedback?.outcome
        let text: String = {
            switch fbOutcome {
            case .copied:      return loc("compactCopiedPill")
            case .failed:      return loc("compactCopyFailedPill")
            case .taskUpdated: return loc("delegationActionUpdatedShort")
            case nil:          return loc("contextCompactHint")
            }
        }()
        let tint: Color = {
            switch fbOutcome {
            case .copied:      return theme.signalGreen
            case .failed:      return theme.signalRed
            case .taskUpdated: return theme.signalAmber
            case nil:          return theme.signalRed
            }
        }()
        let hovered = !isStaticRender && canCopyCompact && hoveringCompact
        let visual = HStack(spacing: 2.5) {
            if canCopyCompact && fbOutcome == nil {
                Image(systemName: "doc.on.doc").font(.system(size: 6.5, weight: .semibold)).foregroundColor(tint)
            }
            monoText(text, 7, weight: .semibold, color: tint, tracking: 0.25).lineLimit(1)
        }
        .padding(.horizontal, 4.5).frame(minHeight: 16)
        .background(tint.opacity(hovered ? (theme.isDark ? 0.24 : 0.16) : (theme.isDark ? 0.13 : 0.09)))
        .overlay(Rectangle().strokeBorder(tint.opacity(hovered ? 0.85 : 0.58), lineWidth: 0.7))
        .fixedSize()

        return Group {
            if isStaticRender {
                visual
            } else if canCopyCompact {
                visual
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                    .help(loc("compactCopyTooltip"))
                    .pointingCursor("session-compact-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)") { hoveringCompact = $0 }
                    .onTapGesture(perform: onCopyCompact)
                    .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onCopyCompact))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc("compactCopyA11y"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onCopyCompact() }
            } else {
                visual.help(loc("compactUnverifiedTooltip"))
            }
        }
    }

    private func contextBarAndPercent(_ ctx: SessionContextSnapshot) -> some View {
        let col: (Color) -> Color = { nom in
            ctx.pressureLevel == .critical ? theme.signalRed : (ctx.pressureLevel == .warning ? theme.signalAmber : nom)
        }
        let used = Self.formatCompactTokens(ctx.usedTokens), win = Self.formatCompactTokens(ctx.windowTokens)
        let baseTip = ctx.cacheHitRatio.map { String(format: loc("contextRemainingHelpCacheFmt"), used, win, ctx.remainingPercent, Int(($0 * 100).rounded())) }
            ?? String(format: loc("contextRemainingHelpFmt"), used, win, ctx.remainingPercent)
        var tipParts = [baseTip]
        if ctx.cacheThermal != .inactive { tipParts.append(loc("kvEstimateHelp")) }
        switch ctx.cacheThermal {
        case .hot(let rem): tipParts.append("KV HOT · TTL \(rem)s")
        case .cooling(let rem): tipParts.append("KV COOLING · \(ctx.cacheThermal.badgeText ?? "TTL \(rem)s")")
        case .cold(let idle): tipParts.append("KV COLD · idle \(idle / 60)m")
        case .inactive: break
        }
        if ctx.compactionCount > 0 { tipParts.append("\(ctx.compactionCount)× CHECKPOINT") }
        let tip = tipParts.joined(separator: " · ")

        let meter = HStack(spacing: 4) {
            Canvas { c, sz in
                guard sz.width > 1, sz.height > 0.5 else { return }
                c.fillRect(CGRect(origin: .zero, size: sz), color: theme.hairline.opacity(theme.isDark ? 0.88 : 0.72))
                let ratio = CGFloat(min(1, max(0, ctx.remainingRatio)))
                if ratio > 0 { c.fillRect(CGRect(x: 0, y: 0, width: min(sz.width, max(1.5, sz.width * ratio)), height: sz.height), color: col(theme.accentSecondary)) }
                var notches = Path()
                for idx in 1...3 {
                    let x = (sz.width * CGFloat(idx) / 4.0).rounded(.toNearestOrAwayFromZero)
                    notches.addSegment(CGPoint(x: x, y: 0), CGPoint(x: x, y: sz.height))
                }
                c.stroke(notches, with: .color(theme.canvas.opacity(theme.isDark ? 0.85 : 0.92)), lineWidth: 0.65)
            }
            .frame(width: 24, height: 3.5)
            monoText("\(loc("contextRemainingShort")) \(ctx.remainingPercent)%", 7.5,
                     weight: ctx.pressureLevel == .nominal ? .regular : .semibold, color: col(theme.inkSecondary), tracking: 0.25, tabular: true)
        }
        return Group {
            if isStaticRender { meter } else { meter.help(tip) }
        }
    }

    private func replayButton(active: Bool) -> some View {
        let hovered = !isStaticRender && hoveringReplay
        let visual = Image(systemName: "clock.arrow.circlepath")
            .font(.system(size: 9.5, weight: .medium))
            .foregroundColor(hovered ? theme.accent : (active ? theme.inkPrimary : theme.inkSecondary))
            .frame(width: 24, height: 24)
            .background(hovered ? theme.accent.opacity(theme.isDark ? 0.18 : 0.11) : Color.clear)
            .overlay(Rectangle().stroke(hovered ? theme.accent.opacity(0.65) : theme.hairline.opacity(active ? 0.70 : 0.40), lineWidth: 0.65))

        return Group {
            if isStaticRender {
                visual
            } else {
                visual
                    .contentShape(Rectangle())
                    .help(loc("replaySessionHelp"))
                    .pointingCursor("session-row-replay-\(session.sessionKey.source.rawValue)-\(session.sessionKey.rawId)") { hoveringReplay = $0 }
                    .onTapGesture(perform: onOpenReplay)
                    .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onOpenReplay))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc("replaySessionHelp"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onOpenReplay() }
            }
        }
    }

    private static func formatCompactTokens(_ count: Int) -> String {
        let c = max(0, count), posix = Locale(identifier: "en_US_POSIX")
        if c >= 1_000_000 {
            let m = Double(c) / 1_000_000.0
            return abs(m - m.rounded()) < 0.05 ? "\(Int(m.rounded()))M" : String(format: "%.1fM", locale: posix, m)
        }
        if c >= 1_000 {
            let k = Double(c) / 1_000.0
            return (c >= 100_000 || abs(k - k.rounded()) < 0.05) ? "\(Int(k.rounded()))K" : String(format: "%.1fK", locale: posix, k)
        }
        return "\(c)"
    }
}

private func codexLinkHelp(_ item: DelegationItem, _ loc: Localizer) -> String {
    guard item.state == .running else { return loc("delegationCodexHelp") }
    if case .copyTakeover = item.actionCapability { return loc("delegationCodexRisk") }
    return loc("delegationCodexViewOnly")
}

// MARK: - Tree-Nested Delegation Child Row (382pt Net Width, 32pt Compact Height)

private struct DelegationChildRow: View {
    let item: DelegationItem
    let primary: DelegationRowAction
    let isLastSibling: Bool
    let isDetailExpanded: Bool
    let isKeyboardSelected: Bool
    @ObservedObject var rowHover: LiveRowHoverState
    @ObservedObject var copyFeedbackState: LiveRowCopyFeedbackState
    let monitorState: SessionMonitorState
    let onToggleDetail: () -> Void
    let onPrimaryAction: () -> Void
    let onReplay: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.sizeCategory) private var sizeCategory
    @State private var hoveringBody = false
    @State private var hoveringPrimary = false
    @State private var hoveringReplay = false

    private var rowKey: LiveRowKey { .delegation(item.key) }
    private var isLiveWaiting: Bool { item.liveStatus == .waiting || item.urgency == .waiting }
    private var useTwoLineLayout: Bool { sizeCategory.isAccessibilityCategory || sizeCategory >= .extraLarge || item.round >= 100 }
    private var rowHeight: CGFloat { useTwoLineLayout ? 44 : 32 }

    private var focusTint: Color {
        if item.urgency == .error { return theme.signalRed }
        if item.urgency == .stalled || isLiveWaiting { return theme.signalAmber }
        return theme.accent
    }

    private var dotKind: SessionLogic.SessionDotKind {
        if isLiveWaiting || item.urgency == .stalled { return .waiting }
        if item.liveStatus == .busy || item.state.isActive { return .busy }
        return .grey
    }

    private var inlineText: String {
        let maxLen = useTwoLineLayout ? 56 : ((urgentBadgeInfo != nil) ? 26 : 36)
        if item.kind == .needParentInput || item.state.needsParentInput {
            if let act = item.liveActivity, !act.isEmpty {
                return "R\(item.round) · \(middleTruncatePreservingFilenameExtension(act, maxChars: maxLen))"
            }
            if let title = item.title, !title.isEmpty {
                return "R\(item.round) · \(middleTruncatePreservingFilenameExtension(title, maxChars: maxLen))"
            }
            return String(format: loc("delegationWaitingParentFmt"), item.round)
        }
        if item.urgency == .error, let err = item.errorSummary, !err.isEmpty {
            return "R\(item.round) · \(middleTruncatePreservingFilenameExtension(err, maxChars: maxLen))"
        }
        if let cue = item.phaseCue {
            let text = item.waitingToolName ?? item.liveActivity ?? item.title ?? item.childSource.displayName
            return "R\(item.round) · \(cue) · \(middleTruncatePreservingFilenameExtension(text, maxChars: maxLen - cue.count - 3))"
        }
        if item.liveStatus == .waiting, let tool = item.waitingToolName, !tool.isEmpty {
            let abbr = LiveWaitingToolGate.abbreviateToolName(tool)
            if let act = item.liveActivity, !act.isEmpty {
                return "R\(item.round) · \(abbr) · \(middleTruncatePreservingFilenameExtension(act, maxChars: max(12, maxLen - abbr.count - 3)))"
            }
            if let title = item.title, !title.isEmpty {
                return "R\(item.round) · \(abbr) · \(middleTruncatePreservingFilenameExtension(title, maxChars: max(12, maxLen - abbr.count - 3)))"
            }
            return "R\(item.round) · WAIT · \(abbr)"
        }
        if let act = item.liveActivity, !act.isEmpty {
            return "R\(item.round) · \(middleTruncatePreservingFilenameExtension(act, maxChars: maxLen))"
        }
        if let title = item.title, !title.isEmpty {
            return "R\(item.round) · \(middleTruncatePreservingFilenameExtension(title, maxChars: maxLen))"
        }
        return "R\(item.round) · \(item.childSource.displayName)"
    }

    private var urgentBadgeInfo: (text: String, color: Color, help: String?)? {
        if item.urgency == .error {
            return ("ERR", theme.signalRed, item.errorSummary)
        }
        if item.urgency == .stalled {
            return ("STALLED", theme.signalAmber, nil)
        }
        if item.kind == .needParentInput || item.state.needsParentInput {
            return (loc("badgeInput"), theme.signalAmber, nil)
        }
        if isLiveWaiting {
            let label = item.waitReason == .needsConfirmation ? loc("badgeConfirm") : loc("delegationStateWaiting")
            return (label, theme.signalAmber, item.waitingToolName)
        }
        return nil
    }

    var body: some View {
        let isSelected = isKeyboardSelected || (!isStaticRender && rowHover.isRadarHovered) || isDetailExpanded
        let active = (!isStaticRender && hoveringBody) || isSelected
        let primaryFeedback: LiveCopyFeedback? = {
            guard let fb = copyFeedbackState.feedback, fb.rowKey == rowKey else { return nil }
            return primary == .copy(fb.action) ? fb : nil
        }()

        // Exact 382pt horizontal budget (inner 392pt - 5pt×2):
        // Rail(16) + [4 + Icon(14) + 4 + Dot(12) + 6 + Text(228 normal / 178 urgent) + Urgent?(4+46)] + 6 + Primary(64) + 4 + Replay(24) = 382pt
        // Falls back to 44pt 2-line layout under large text / accessibility sizeCategory or >= 3-digit rounds (P1-3).
        HStack(spacing: 0) {
            // Drawn tree connector rail (non-hit-testing, pure Canvas — NEVER ASCII tree characters)
            DelegationTreeRailCanvas(
                continueDown: !isLastSibling || isDetailExpanded,
                drawHorizontalBranch: true,
                color: active ? focusTint.opacity(0.68) : theme.hairlineStrong.opacity(0.75)
            )
            .frame(width: 16, height: rowHeight)
            .allowsHitTesting(false)

            // Sibling 1: Row body tap target (toggles single inline detail drawer)
            HStack(spacing: 0) {
                Spacer().frame(width: 4)
                AgentSourceIcon(
                    source: item.childSource,
                    size: 14,
                    color: active ? theme.inkPrimary : theme.inkSecondary
                )
                .equatable()
                .frame(width: 14, height: 14)

                Spacer().frame(width: 4)
                Group {
                    if item.urgency == .error {
                        Circle().fill(theme.signalRed).frame(width: 5.5, height: 5.5).frame(width: 12, height: 12)
                    } else {
                        RadarStatusDot(kind: dotKind)
                    }
                }
                .frame(width: 12, height: 12)

                Spacer().frame(width: 6)
                Text(inlineText)
                    .font(.mono(9.2, weight: (item.urgency != .none || isLiveWaiting || active) ? .medium : .regular, tabular: true))
                    .foregroundColor(item.urgency == .error ? theme.signalRed : (active ? theme.inkPrimary : theme.inkSecondary))
                    .lineLimit(useTwoLineLayout ? 2 : 1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let badge = urgentBadgeInfo {
                    Spacer().frame(width: 4)
                    let badgeView = monoText(badge.text, 6.8, weight: .bold, color: badge.color, tracking: 0.3)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: 46)
                        .frame(height: 15)
                        .background(badge.color.opacity(theme.isDark ? 0.14 : 0.09))
                        .overlay(Rectangle().strokeBorder(badge.color.opacity(0.55), lineWidth: 0.65))
                        .fixedSize()
                    if !isStaticRender, let helpTip = badge.help, !helpTip.isEmpty {
                        badgeView.help(helpTip)
                    } else {
                        badgeView
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
            .modifier(LiveRowTapModifier(
                isStaticRender: isStaticRender,
                cursorToken: "delegation-body-\(item.key.jobId)-\(item.key.round)",
                a11yLabel: String(format: loc("delegationDetailExpandA11yFmt"), item.round, shortDelegationLabel(item, maxLen: 28)),
                onHover: { hoveringBody = $0 },
                onTap: onToggleDetail
            ))

            Spacer().frame(width: 6)

            // Sibling 2: Always-visible Primary Action Button (64×24pt hit target, NEVER hover-only!)
            primaryActionControl(feedback: primaryFeedback)

            Spacer().frame(width: 4)

            // Sibling 3: Always-visible Replay Button (24×24pt hit target, NEVER hover-only!)
            childReplayControl
        }
        .padding(.horizontal, 5)
        .frame(height: rowHeight)
        .background(active ? focusTint.opacity(theme.isDark ? 0.10 : 0.055) : Color.clear)
        .overlay(alignment: .leading) { if isSelected { Rectangle().fill(focusTint).frame(width: 1.5) } }
    }

    @ViewBuilder
    private func primaryActionControl(feedback: LiveCopyFeedback?) -> some View {
        let hovered = !isStaticRender && hoveringPrimary
        switch primary {
        case .copy(let action):
            let baseLabel: String = {
                switch action {
                case .watch: return loc("delegationCopyWatch")
                case .takeover: return loc("delegationActionCopyTakeover")
                case .resume: return loc("delegationActionCopyResume")
                case .handoffOnly: return loc("delegationActionCopyHandoff")
                default: return ""
                }
            }()
            let (label, tint, showCopyIcon): (String, Color, Bool) = {
                switch feedback?.outcome {
                case .copied:      return (loc("delegationActionCopied"), theme.signalGreen, false)
                case .failed:      return (loc("delegationActionCopyFailed"), theme.signalRed, false)
                case .taskUpdated: return (loc("delegationActionUpdatedShort"), theme.signalAmber, false)
                case nil:          return (baseLabel, hovered ? theme.accent : theme.inkPrimary, true)
                }
            }()
            let btn = HStack(spacing: 2.5) {
                if showCopyIcon {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundColor(hovered ? theme.accent : theme.inkSecondary)
                }
                monoText(label, 7.6, weight: .semibold, color: tint, tracking: 0.2)
                    .lineLimit(1).minimumScaleFactor(0.84)
            }
            .padding(.horizontal, 4)
            .frame(width: 64, height: 24)
            .background(
                feedback?.outcome == .copied
                    ? theme.signalGreen.opacity(theme.isDark ? 0.18 : 0.12)
                    : (feedback?.outcome == .failed
                       ? theme.signalRed.opacity(theme.isDark ? 0.18 : 0.12)
                       : (hovered ? theme.accent.opacity(theme.isDark ? 0.18 : 0.11) : theme.surfaceRaised.opacity(theme.isDark ? 0.42 : 0.72)))
            )
            .overlay(Rectangle().stroke(
                feedback?.outcome == .copied
                    ? theme.signalGreen.opacity(0.65)
                    : (feedback?.outcome == .failed
                       ? theme.signalRed.opacity(0.65)
                       : (hovered ? theme.accent.opacity(0.75) : theme.hairlineStrong.opacity(0.75))),
                lineWidth: 0.7
            ))

            if isStaticRender {
                btn
            } else {
                let a11y = action == .watch ? loc("delegationCopyWatch") : copyActionA11yLabel(capability: item.actionCapability, round: item.round, loc: loc)
                btn
                    .contentShape(Rectangle())
                    .help(a11y)
                    .pointingCursor("delegation-primary-\(item.key.jobId)-\(item.key.round)") { hoveringPrimary = $0 }
                    .onTapGesture(perform: onPrimaryAction)
                    .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onPrimaryAction))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(a11y)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onPrimaryAction() }
            }

        case .parent, .codex:
            let tint = primary == .parent ? theme.signalAmber : theme.accent
            let help = primary == .parent ? loc("delegationDetailJumpParent")
                : codexLinkHelp(item, loc)
            let btn = monoText(loc(primary == .parent ? "delegationActionJumpParent" : "delegationCodex"), 7.6, weight: .semibold, color: hovered ? theme.invertedInk : tint, tracking: 0.2)
                .lineLimit(1).minimumScaleFactor(0.84)
                .padding(.horizontal, 4)
                .frame(width: 64, height: 24)
                .background(hovered ? tint : tint.opacity(theme.isDark ? 0.15 : 0.10))
                .overlay(Rectangle().stroke(tint.opacity(hovered ? 1.0 : 0.65), lineWidth: 0.75))

            if isStaticRender {
                btn
            } else {
                btn
                    .contentShape(Rectangle())
                    .help(help)
                    .pointingCursor("delegation-parent-\(item.key.jobId)-\(item.key.round)") { hoveringPrimary = $0 }
                    .onTapGesture(perform: onPrimaryAction)
                    .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onPrimaryAction))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(help)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onPrimaryAction() }
            }

        case .starting:
            monoText(loc("delegationActionStarting"), 7.3, weight: .medium, color: theme.inkMuted, tracking: 0.2)
                .lineLimit(1).minimumScaleFactor(0.84)
                .padding(.horizontal, 4)
                .frame(width: 64, height: 24)
                .background(theme.surface.opacity(theme.isDark ? 0.55 : 0.60))
                .overlay(Rectangle().stroke(theme.hairline.opacity(0.75), lineWidth: 0.65))
                .accessibilityLabel(loc("delegationActionStarting"))

        case .none:
            Color.clear.frame(width: 64, height: 24)
        }
    }

    private var childReplayControl: some View {
        let hovered = !isStaticRender && hoveringReplay
        let a11y = String(format: loc("delegationDetailReplayA11yFmt"), item.childSource.displayName, item.round)
        let visual = Image(systemName: "clock.arrow.circlepath")
            .font(.system(size: 9.5, weight: .medium))
            .foregroundColor(hovered ? theme.accent : theme.inkSecondary)
            .frame(width: 24, height: 24)
            .background(hovered ? theme.accent.opacity(theme.isDark ? 0.18 : 0.11) : theme.surfaceRaised.opacity(theme.isDark ? 0.28 : 0.50))
            .overlay(Rectangle().stroke(hovered ? theme.accent.opacity(0.70) : theme.hairline.opacity(0.72), lineWidth: 0.65))

        return Group {
            if isStaticRender {
                visual
            } else {
                visual
                    .contentShape(Rectangle())
                    .help(a11y)
                    .pointingCursor("delegation-replay-\(item.key.jobId)-\(item.key.round)") { hoveringReplay = $0 }
                    .onTapGesture(perform: onReplay)
                    .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onReplay))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(a11y)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onReplay() }
            }
        }
    }
}

// MARK: - Single Inline Delegation Detail Drawer (Fixed-Rhythm, ImageRenderer-Safe)

private struct DelegationDetailDrawer: View {
    let item: DelegationItem
    let continueVerticalRail: Bool
    var showTreeRail: Bool = true
    let parentWorkspaceCwd: String
    let canFocusInteractiveChild: Bool
    let canOpenStandaloneReplay: Bool
    @ObservedObject var copyFeedbackState: LiveRowCopyFeedbackState
    let monitorState: SessionMonitorState
    let sessionStore: SessionStore
    let epoch: UInt64
    let observeStream: Bool
    let canOpenCodex: Bool
    let onCodex: () -> Void
    let onCopy: (LiveCopyAction) -> Void
    @State private var previewAction: LiveCopyAction?
    let onJumpParent: () -> Void
    let onFocusTerminal: () -> Void
    let onReplayCombined: () -> Void
    let onReplayStandalone: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender

    private var copyFeedback: LiveCopyFeedback? { copyFeedbackState.feedback }

    private var accentColor: Color {
        if item.urgency == .error { return theme.signalRed }
        if item.urgency == .stalled || item.urgency == .waiting || item.liveStatus == .waiting { return theme.signalAmber }
        return theme.accent
    }

    private var stateBadgeText: String {
        if item.urgency == .error { return loc("delegationStateError") }
        if item.urgency == .stalled { return loc("delegationStateStalled") }
        if item.kind == .needParentInput || item.state.needsParentInput { return loc("delegationStateNeedInput") }
        if item.liveStatus == .waiting || item.urgency == .waiting {
            if let tool = item.waitingToolName, !tool.isEmpty {
                return "WAIT · \(LiveWaitingToolGate.abbreviateToolName(tool))"
            }
            if item.waitReason == .needsConfirmation { return loc("badgeConfirm") }
            return loc("delegationStateWaiting")
        }
        if item.state == .starting { return loc("delegationStateStarting") }
        return loc("delegationStateRunning")
    }

    // Preserve the chip position when hovering between commands with different risks.
    private var hideCommandRisk: Bool {
        !canOpenCodex && (previewAction == .watch || previewAction == .steer)
    }

    private var riskNoteText: String? {
        if canOpenCodex && item.state == .running { return codexLinkHelp(item, loc) }
        switch item.actionCapability {
        case .copyTakeover:    return loc("delegationRiskTakeover")
        case .copyHandoffOnly: return loc("delegationRiskHandoffOnly")
        case .copyResume:      return loc("delegationRiskResume")
        case .jumpParent:      return loc("delegationRiskJumpParent")
        case .awaitingThread:
            return item.handoffOnlyCommand != nil ? loc("delegationRiskHandoffOnly") : nil
        case .none:
            return nil
        }
    }

    private var primaryCommandPreview: String? {
        previewAction.flatMap { SessionLogic.resolvedCopyCommand(for: item, action: $0) }
            ?? item.actionCapability.copyableCommand ?? item.handoffOnlyCommand ?? item.watchCommand
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if showTreeRail {
                DelegationTreeRailCanvas(
                    continueDown: continueVerticalRail,
                    drawHorizontalBranch: false,
                    color: theme.hairlineStrong.opacity(0.65)
                )
                .frame(width: 16)
                .allowsHitTesting(false)
            } else {
                Spacer().frame(width: 16)
            }

            VStack(alignment: .leading, spacing: 5) {
                // Header: State chip + Round + Title + Model/Effort (capped at 110pt so title/round never clip)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    DiamondTagBadge(text: stateBadgeText, color: accentColor, fontSize: 6.8, showDiamond: false, tracking: 0.35)
                        .fixedSize()
                    monoText("R\(item.round)", 7.8, weight: .semibold, color: theme.inkSecondary, tabular: true)
                        .fixedSize()
                    Text(item.title ?? item.childSource.displayName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(theme.inkPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                    Spacer(minLength: 4)
                    if let meta = modelEffortTag {
                        monoText(meta, 7.2, color: theme.inkMuted, tracking: 0.25)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 110, alignment: .trailing)
                    }
                }

                // Redacted activity or error summary
                if let err = item.errorSummary, !err.isEmpty {
                    Text(err)
                        .font(.mono(8.2))
                        .foregroundColor(theme.signalRed)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let act = item.liveActivity, !act.isEmpty {
                    Text(act)
                        .font(.mono(8.2))
                        .foregroundColor(theme.inkSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if item.backend == "app-server" || item.isWorktree || item.managedWorktree
                    || (item.workDir != nil && item.workDir != parentWorkspaceCwd) {
                    HStack(spacing: 4) {
                        if item.backend == "app-server" {
                            DiamondTagBadge(text: loc("delegationServerTag"), color: theme.accent, fontSize: 6.6, showDiamond: false)
                        }
                        if item.isWorktree || item.managedWorktree {
                            DiamondTagBadge(text: loc("delegationDetailWorktreeTag"), color: theme.accentSecondary, fontSize: 6.6, showDiamond: false)
                        }
                        if let start = item.timings?.spawnedAt, let ready = item.timings?.turnStartedAt, ready >= start {
                            monoText(String(format: loc("delegationStartupFmt"), ready.timeIntervalSince(start)), 7.4, color: theme.inkMuted)
                                .fixedSize()
                        }
                        if let dir = item.workDir {
                            monoText(compactPathHint(dir), 7.4, color: theme.inkMuted)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                }

                if observeStream && !isStaticRender && item.manifestDir != nil {
                    DelegationStreamBox(store: sessionStore, key: item.key, epoch: epoch,
                                        showEmpty: item.backend == "app-server" && item.state == .running)
                        .id(item.key).id(epoch)
                }

                // Normalized command preview + explicit risk note
                if let cmd = primaryCommandPreview {
                    Text(cmd)
                        .font(.mono(7.5))
                        .foregroundColor(theme.inkPrimary.opacity(0.92))
                        .lineLimit(2, reservesSpace: item.watchCommand != nil)
                        .truncationMode(.middle)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.canvas.opacity(theme.isDark ? 0.72 : 0.85))
                        .overlay(Rectangle().stroke(theme.hairline.opacity(0.85), lineWidth: 0.6))
                }
                if let risk = riskNoteText {
                    Text(risk)
                        .font(.system(size: 8.2))
                        .foregroundColor(item.actionCapability == .jumpParent ? theme.signalAmber : theme.inkMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(hideCommandRisk ? 0 : 1)
                        .accessibilityHidden(hideCommandRisk)
                }

                navigationRow
                if item.watchCommand != nil || primaryCommandPreview != nil {
                    HStack(spacing: 5) {
                        if item.watchCommand != nil { copyChip(.watch, "delegationCopyWatch") }
                        if item.steerCommand != nil { copyChip(.steer, "delegationCopySteer") }
                        switch item.actionCapability {
                        case .copyTakeover: copyChip(.takeover, "delegationCopyTakeover")
                        case .copyResume: copyChip(.resume, "delegationCopyResume")
                        case .copyHandoffOnly, .awaitingThread:
                            if item.handoffOnlyCommand != nil { copyChip(.handoffOnly, "delegationCopyHandoff") }
                        default: EmptyView()
                        }
                    }
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.surface.opacity(theme.isDark ? 0.84 : 0.78))
            .overlay(Rectangle().stroke(theme.hairline.opacity(0.85), lineWidth: 0.65).allowsHitTesting(false))
            .overlay(alignment: .leading) {
                Rectangle().fill(accentColor).frame(width: 1.5).allowsHitTesting(false)
            }
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 5)
    }

    private var modelEffortTag: String? {
        let parts = [item.model, item.effort].compactMap { s -> String? in
            guard let s, !s.isEmpty else { return nil }
            return s
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var navigationRow: some View {
        HStack(spacing: 4) {
            if canOpenCodex {
                navChip("delegationCodex", help: codexLinkHelp(item, loc),
                        tint: theme.accent, action: onCodex)
            }
            if item.parentSessionKey != nil {
                navChip("delegationActionJumpParent", help: loc("delegationDetailJumpParent"),
                        tint: item.state.needsParentInput ? theme.signalAmber : nil, action: onJumpParent)
            }
            navChip("delegationReplayShort", help: String(format: loc("delegationDetailReplayA11yFmt"),
                                                          item.childSource.displayName, item.round), action: onReplayCombined)
            if canFocusInteractiveChild {
                navChip("delegationFocusShort", help: loc("delegationDetailFocusTerminal"), action: onFocusTerminal)
            }
            if canOpenStandaloneReplay { navChip("replayStandaloneChildAction", action: onReplayStandalone) }
        }
    }

    private func navChip(_ key: String, help: String? = nil, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        DrawerActionChip(token: "drawer-\(key)-\(item.key.jobId)-\(item.round)", icon: nil, label: loc(key),
                         a11yLabel: help ?? loc(key), tint: tint ?? theme.inkPrimary, emphasized: tint != nil,
                         monitorState: monitorState, action: action)
    }

    private func copyChip(_ action: LiveCopyAction, _ key: String) -> some View {
        let outcome = copyFeedback?.action == action ? copyFeedback?.outcome : nil
        let command = SessionLogic.resolvedCopyCommand(for: item, action: action) ?? ""
        return DrawerActionChip(
            token: "drawer-\(key)-\(item.key.jobId)-\(item.round)", icon: outcome == nil ? "doc.on.doc" : nil,
            label: feedbackLabel(defaultLabel: loc(key), outcome: outcome), a11yLabel: loc(key) + " · " + command,
            tint: feedbackTint(defaultTint: theme.inkPrimary, outcome: outcome), emphasized: outcome == .copied,
            monitorState: monitorState, action: { onCopy(action) },
            onHoverAction: { active in
                if active { previewAction = action } else if previewAction == action { previewAction = nil }
            }
        )
    }

    private func feedbackLabel(defaultLabel: String, outcome: LiveCopyOutcome?) -> String {
        switch outcome {
        case .copied:      return loc("delegationActionCopied")
        case .failed:      return loc("delegationActionCopyFailed")
        case .taskUpdated: return loc("delegationActionUpdatedShort")
        case nil:          return defaultLabel
        }
    }

    private func feedbackTint(defaultTint: Color, outcome: LiveCopyOutcome?) -> Color {
        switch outcome {
        case .copied:      return theme.signalGreen
        case .failed:      return theme.signalRed
        case .taskUpdated: return theme.signalAmber
        case nil:          return defaultTint
        }
    }

    private func compactPathHint(_ raw: String) -> String {
        let home = NSHomeDirectory()
        if raw.hasPrefix(home) {
            return "~" + raw.dropFirst(home.count)
        }
        return raw
    }
}

private struct DelegationStreamBox: View {
    let store: SessionStore
    let key: DelegationKey
    let epoch: UInt64
    let showEmpty: Bool
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @State private var entries: [DelegationStreamPreviewEntry] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if showEmpty || !entries.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    if entries.isEmpty {
                        monoText(loc("delegationStreamEmpty"), 8, color: theme.inkMuted)
                    }
                    ForEach(entries) { entry in
                        HStack(spacing: 5) {
                            monoText(entry.kind.rawValue, 7, weight: .semibold, color: theme.accent)
                                .frame(width: 30, alignment: .leading)
                            Text(verbatim: entry.summary).font(.mono(8)).foregroundColor(theme.inkSecondary)
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                }
                .padding(5).frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.surfaceRaised.opacity(0.66))
                .overlay(Rectangle().stroke(theme.hairline, lineWidth: 0.6))
            }
        }
        .task {
            await store.observeDelegationStream(key: key, epoch: epoch) { next in
                if next != entries { entries = next }
            }
        }
    }
}

private struct DrawerActionChip: View {
    let token: String
    let icon: String?
    let label: String
    let a11yLabel: String
    let tint: Color
    let emphasized: Bool
    let monitorState: SessionMonitorState
    let action: () -> Void
    var onHoverAction: ((Bool) -> Void)? = nil

    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @State private var hovering = false

    var body: some View {
        let hov = !isStaticRender && hovering
        let visual = HStack(spacing: 3) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundColor(hov ? theme.accent : tint)
            }
            monoText(label, 7.6, weight: emphasized ? .semibold : .medium, color: hov ? theme.accent : tint, tracking: 0.2)
                .lineLimit(1)
        }
        .padding(.horizontal, 6.5)
        .frame(height: 24)
        .background(
            emphasized
                ? tint.opacity(hov ? (theme.isDark ? 0.22 : 0.14) : (theme.isDark ? 0.14 : 0.09))
                : (hov ? theme.surfaceRaised.opacity(theme.isDark ? 0.72 : 0.92) : theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.65))
        )
        .overlay(Rectangle().stroke(
            hov ? theme.accent.opacity(0.75) : (emphasized ? tint.opacity(0.58) : theme.hairlineStrong.opacity(0.72)),
            lineWidth: 0.65
        ))
        .fixedSize()

        if isStaticRender {
            visual
        } else {
            visual
                .contentShape(Rectangle())
                .help(a11yLabel)
                .pointingCursor(token) { active in
                    hovering = active
                    onHoverAction?(active)
                }
                .onTapGesture(perform: action)
                .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: action))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(a11yLabel)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { action() }
        }
    }
}

// MARK: - ".more" Expand Row (382pt Net Width, 28pt Compact Height)

private struct DelegationMoreRow: View {
    let parentKey: SessionKey
    let hiddenCount: Int
    let isKeyboardSelected: Bool
    let monitorState: SessionMonitorState
    let onExpand: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @State private var hovering = false

    var body: some View {
        let active = (!isStaticRender && hovering) || isKeyboardSelected
        let label = String(format: loc("delegationMoreExpandFmt"), hiddenCount)
        let visual = HStack(spacing: 0) {
            DelegationTreeRailCanvas(
                continueDown: false,
                drawHorizontalBranch: true,
                color: active ? theme.accent.opacity(0.70) : theme.hairlineStrong.opacity(0.65)
            )
            .frame(width: 16, height: 28)
            .allowsHitTesting(false)

            HStack(spacing: 5) {
                Spacer().frame(width: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundColor(active ? theme.accent : theme.inkMuted)
                monoText(label, 8.2, weight: active ? .semibold : .medium, color: active ? theme.accent : theme.inkSecondary, tracking: 0.25)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        }
        .padding(.horizontal, 5)
        .frame(height: 28)
        .background(active ? theme.accent.opacity(theme.isDark ? 0.10 : 0.06) : Color.clear)
        .overlay(alignment: .leading) { if isKeyboardSelected { Rectangle().fill(theme.accent).frame(width: 1.5) } }

        if isStaticRender {
            visual
        } else {
            visual
                .contentShape(Rectangle())
                .pointingCursor("delegation-more-\(parentKey.source.rawValue)-\(parentKey.rawId)") { hovering = $0 }
                .onTapGesture(perform: onExpand)
                .modifier(LiveFocusableActionModifier(isStaticRender: isStaticRender, monitorState: monitorState, action: onExpand))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onExpand() }
        }
    }
}

/// Makes individual action buttons keyboard-focusable on macOS 14+ and signals `SessionMonitorState`
/// so the local Return/Enter monitor yields to the focused control instead of jumping a row (P0-06).
private struct LiveFocusableActionModifier: ViewModifier {
    let isStaticRender: Bool
    let monitorState: SessionMonitorState
    let action: () -> Void

    @Environment(\.agyTheme) private var theme
    @FocusState private var isFocused: Bool
    @State private var focusToken = UUID()

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStaticRender {
            content
        } else if #available(macOS 14.0, *) {
            content
                .focusable(true)
                .focusEffectDisabled(true)
                .focused($isFocused)
                .overlay {
                    if isFocused {
                        Rectangle().stroke(theme.accent.opacity(0.75), lineWidth: 0.9).allowsHitTesting(false)
                    }
                }
                .onChange(of: isFocused) { focused in
                    monitorState.setActionFocused(focusToken, focused: focused)
                }
                .onDisappear {
                    monitorState.setActionFocused(focusToken, focused: false)
                }
                .onKeyPress(keys: [.return, .space]) { _ in
                    action()
                    return .handled
                }
        } else {
            content
        }
    }
}

private func liveCopyAction(for capability: DelegationActionCapability) -> LiveCopyAction? {
    switch capability {
    case .copyTakeover:    return .takeover
    case .copyResume:      return .resume
    case .copyHandoffOnly: return .handoffOnly
    case .jumpParent, .awaitingThread, .none: return nil
    }
}

private func copyActionA11yLabel(capability: DelegationActionCapability, round: Int, loc: Localizer) -> String {
    switch capability {
    case .copyTakeover:
        return String(format: loc("delegationA11yCopyTakeoverFmt"), round)
    case .copyResume:
        return String(format: loc("delegationA11yCopyResumeFmt"), round)
    case .copyHandoffOnly:
        return String(format: loc("delegationA11yCopyHandoffFmt"), round)
    case .jumpParent:
        return loc("delegationDetailJumpParent")
    case .awaitingThread:
        return loc("delegationActionStarting")
    case .none:
        return ""
    }
}

// MARK: - Pure SwiftUI Canvas Tree Connector Rail & Helpers

private struct DelegationTreeRailCanvas: View {
    let continueDown: Bool
    let drawHorizontalBranch: Bool
    let color: Color

    var body: some View {
        Canvas { ctx, sz in
            guard sz.width > 2, sz.height > 1 else { return }
            let x = (sz.width * 0.44).rounded() + 0.5
            let midY = (sz.height * 0.5).rounded() + 0.5
            var path = Path()
            if drawHorizontalBranch {
                path.addSegment(CGPoint(x: x, y: 0), CGPoint(x: x, y: continueDown ? sz.height : midY))
                path.addSegment(CGPoint(x: x, y: midY), CGPoint(x: sz.width - 1, y: midY))
            } else if continueDown {
                path.addSegment(CGPoint(x: x, y: 0), CGPoint(x: x, y: sz.height))
            }
            ctx.strokeIfNonEmpty(path, color: color, lineWidth: 1.0)
        }
        .allowsHitTesting(false)
    }
}

private struct LiveRowTapModifier: ViewModifier {
    let isStaticRender: Bool
    let cursorToken: String
    let a11yLabel: String
    let onHover: (Bool) -> Void
    let onTap: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStaticRender {
            content
        } else {
            content
                .contentShape(Rectangle())
                .pointingCursor(cursorToken, onHoverChanged: onHover)
                .onTapGesture(perform: onTap)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(a11yLabel)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onTap() }
        }
    }
}

private func shortDelegationLabel(_ item: DelegationItem, maxLen: Int) -> String {
    let raw = item.title ?? item.liveActivity ?? item.childSource.displayName
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > maxLen, maxLen >= 6 else { return trimmed }
    return String(trimmed.prefix(maxLen - 1)) + "…"
}

/// Preserves file extensions when middle-truncating long filenames inside child activity lines
/// (e.g. `Edit Views_InstrumentSession.swift` -> `Edit Views_Inst…ssion.swift`).
/// Non-filename prose is left intact for native SwiftUI single-ellipsis truncation.
private func middleTruncatePreservingFilenameExtension(_ raw: String, maxChars: Int) -> String {
    let collapsed = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    guard collapsed.count > maxChars, maxChars >= 12 else { return collapsed }
    let tokens = collapsed.split(separator: " ").map(String.init)
    if tokens.count >= 2, let last = tokens.last, let dot = last.lastIndex(of: "."),
       dot != last.startIndex, last.distance(from: dot, to: last.endIndex) <= 8 {
        let prefixText = tokens.dropLast().joined(separator: " ") + " "
        let ext = String(last[dot...])
        let stem = String(last[..<dot])
        let availForStem = maxChars - prefixText.count - ext.count - 1
        if availForStem >= 6 && stem.count > availForStem {
            let head = (availForStem + 1) / 2
            let tail = availForStem - head
            let truncated = String(stem.prefix(head)) + "…" + String(stem.suffix(tail)) + ext
            return prefixText + truncated
        }
    }
    if let dot = collapsed.lastIndex(of: "."), dot != collapsed.startIndex,
       collapsed.distance(from: dot, to: collapsed.endIndex) <= 8,
       !collapsed[dot...].contains(" ") {
        let ext = String(collapsed[dot...])
        let body = String(collapsed[..<dot])
        let avail = maxChars - ext.count - 1
        if avail >= 6 && body.count > avail {
            let head = (avail + 1) / 2
            let tail = avail - head
            return String(body.prefix(head)) + "…" + String(body.suffix(tail)) + ext
        }
    }
    return collapsed
}
