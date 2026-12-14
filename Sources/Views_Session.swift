import SwiftUI
import AppKit

// Sessions tab (04 — Live Antigravity CLI / Desktop / IDE command deck + Black Box Replay switcher).

private struct HostWindowProbe: NSViewRepresentable {
    var onWindow: (NSWindow?) -> Void
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ nsView: NSView, context: Context) { DispatchQueue.main.async { onWindow(nsView.window) } }
}

private final class SessionMonitorState {
    var isPanelVisible = true
    var isActiveTab = true
    weak var window: NSWindow?
}

struct SessionTabView: View {
    @ObservedObject var sessionStore: SessionStore
    var visualMode: TelemetryVisualMode = .instrument
    var isActiveTab: Bool = true
    var showSourceBadges: Bool = false
    var onClose: (() -> Void)? = nil
    var onFilterChange: ((SessionStatusFilter) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled

    @State private var deck: SessionDeckState
    @StateObject private var hoverBox = SessionHoverBox()
    @State private var hoveredFilter: SessionStatusFilter?
    @State private var hoveredMode: SessionDeckMode?
    @State private var monitorState = SessionMonitorState()
    @State private var keyMonitor: Any?
    @State private var replayKeyTrigger: ReplayKeyboardTrigger?

    init(
        sessionStore: SessionStore, visualMode: TelemetryVisualMode = .instrument,
        isActiveTab: Bool = true, showSourceBadges: Bool = false,
        onClose: (() -> Void)? = nil, onFilterChange: ((SessionStatusFilter) -> Void)? = nil
    ) {
        self.sessionStore = sessionStore
        self.visualMode = visualMode
        self.isActiveTab = isActiveTab
        self.showSourceBadges = showSourceBadges
        self.onClose = onClose
        self.onFilterChange = onFilterChange
        _deck = State(initialValue: SessionDeckState(mode: sessionStore.deckMode))
    }

    private var deckMode: SessionDeckMode { sessionStore.deckMode }
    private var allSessions: [SessionInfo] { sessionStore.sessions }
    private var waitingSessions: [SessionInfo] { allSessions.filter { $0.status == .waiting } }

    private func matchesFilter(_ s: SessionInfo, filter: SessionStatusFilter) -> Bool {
        switch filter {
        case .all:     return true
        case .running: return s.status == .busy
        case .waiting: return s.status == .waiting
        case .done:    return sessionStore.doneUnseen.contains(s.sessionId)
        }
    }

    private var filteredGroups: [SessionGroup] {
        let base = deck.filter == .all ? SessionFilterLogic.nonWaitingGroups(from: sessionStore.groups) : sessionStore.groups
        return base.compactMap { g in
            let matches = g.sessions.filter { matchesFilter($0, filter: deck.filter) }
            return matches.isEmpty ? nil : SessionGroup(cwd: g.cwd, label: g.label, sessions: matches)
        }
    }

    private func visibleSessionIds(for filter: SessionStatusFilter) -> [String] {
        var ids: [String] = []
        if (filter == .all || filter == .waiting) && !waitingSessions.isEmpty { ids.append(contentsOf: waitingSessions.map(\.sessionId)) }
        if filter != .waiting {
            let base = filter == .all ? SessionFilterLogic.nonWaitingGroups(from: sessionStore.groups) : sessionStore.groups
            for group in base {
                for s in group.sessions where matchesFilter(s, filter: filter) && !ids.contains(s.sessionId) { ids.append(s.sessionId) }
            }
        }
        return ids
    }

    private var orderedVisibleSessionIds: [String] { visibleSessionIds(for: deck.filter) }

    private func dispatchDeck(_ event: SessionDeckEvent) {
        for effect in SessionDeckMachine.reduce(&deck, event: event) {
            switch effect {
            case .jumpToSession(let sid):
                if let match = sessionStore.sessions.first(where: { $0.sessionId == sid }) { sessionStore.jump(match) }
            case .openBlackBox(let preferred):
                sessionStore.openBlackBox(preferredMissionId: preferred)
            }
        }
        switch event {
        case .setMode(.blackBox), .openBlackBox:
            hoverBox.observable.endHover()
        case .selectFilter(_, let visibleIds), .reconcileVisibleIds(let visibleIds):
            hoverBox.observable.reconcile(visibleIds: Set(visibleIds))
        default:
            break
        }
    }

    private func switchDeckMode(_ target: SessionDeckMode) {
        guard sessionStore.deckMode != target else { return }
        CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled)
        if target == .blackBox { hoveredFilter = nil }
        sessionStore.deckMode = target
        if deck.mode != target { dispatchDeck(.setMode(target)) }
        else if target == .blackBox { sessionStore.openBlackBox(preferredMissionId: nil) }
    }

    private func openSessionReplay(_ sessionId: String) {
        CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled)
        hoveredFilter = nil
        sessionStore.deckMode = .blackBox
        dispatchDeck(.openBlackBox(preferredMissionId: sessionId))
    }

    var body: some View {
        VStack(spacing: 0) {
            filterStrip
            HairlineRule(showCrosshairs: true)

            if deckMode == .blackBox {
                SessionReplayDeckView(
                    sessionStore: sessionStore,
                    isActiveMode: sessionStore.deckMode == .blackBox && isActiveTab,
                    keyboardTrigger: replayKeyTrigger
                )
            } else if allSessions.isEmpty {
                TelemetryStateBox(icon: "bubble.left.and.bubble.right", tint: theme.inkMuted, text: loc(showSourceBadges ? "sessionEmptyMulti" : "sessionEmpty"), height: 130)
                HairlineRule(showCrosshairs: false)
                SpecimenColophon(note: loc("navKeyHint"), figure: "FIG. 04", plate: "Plate IV", isNoteMonospaced: true)
            } else {
                if visualMode == .instrument {
                    AgentTelemetryRadarView(
                        sessions: allSessions,
                        sessionStore: sessionStore,
                        visibleSessionIds: Set(orderedVisibleSessionIds),
                        selectedSessionId: deck.selectedSessionId,
                        showSourceBadges: showSourceBadges,
                        hoverObservable: hoverBox.observable
                    )
                    .equatable()
                    HairlineRule(showCrosshairs: true)
                }

                if let jumpHint = sessionStore.jumpHint {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle").font(.system(size: 9.5)).foregroundColor(theme.accent)
                        monoText(loc(jumpHint), 9, color: theme.inkPrimary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(theme.accent.opacity(theme.isDark ? 0.10 : 0.06))
                    .overlay(alignment: .leading) { Rectangle().fill(theme.accent).frame(width: 1.5) }
                    .transition(.opacity)
                    HairlineRule(showCrosshairs: false)
                }

                if (deck.filter == .all || deck.filter == .waiting) && !waitingSessions.isEmpty {
                    needsAttentionSection
                    HairlineRule(showCrosshairs: true)
                }

                if deck.filter != .waiting {
                    ForEach(Array(filteredGroups.enumerated()), id: \.element.id) { idx, group in
                        sessionGroupSection(group)
                        if idx < filteredGroups.count - 1 { HairlineRule(showCrosshairs: true) }
                    }
                }

                if orderedVisibleSessionIds.isEmpty {
                    monoText("—", 11, color: theme.inkMuted).frame(maxWidth: .infinity).padding(.vertical, 22)
                }

                HairlineRule(showCrosshairs: false)
                SpecimenColophon(note: loc("navKeyHint"), figure: "FIG. 04", plate: "Plate IV", isNoteMonospaced: true)
            }
        }
        .background {
            if !isStaticRender { HostWindowProbe { if monitorState.window !== $0 { monitorState.window = $0 } }.frame(width: 0, height: 0) }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: sessionStore.jumpHint)
        .onChange(of: orderedVisibleSessionIds) { dispatchDeck(.reconcileVisibleIds($0)) }
        .onChange(of: deck.filter) { onFilterChange?($0) }
        .onChange(of: sessionStore.deckMode) { nextMode in
            if nextMode == .blackBox {
                hoveredFilter = nil
                hoverBox.observable.endHover()
            }
            if deck.mode != nextMode { _ = SessionDeckMachine.reduce(&deck, event: .setMode(nextMode)) }
        }
        .onChange(of: isActiveTab) { monitorState.isActiveTab = $0 }
        .onChange(of: isPanelVisible) { visible in
            monitorState.isPanelVisible = visible
            if !visible {
                hoveredFilter = nil
                hoveredMode = nil
                hoverBox.observable.endHover()
            }
        }
        .onAppear {
            monitorState.isPanelVisible = isPanelVisible
            monitorState.isActiveTab = isActiveTab
            if deck.mode != sessionStore.deckMode { _ = SessionDeckMachine.reduce(&deck, event: .setMode(sessionStore.deckMode)) }
            onFilterChange?(deck.filter)
            if !isStaticRender { installKeyMonitor() }
        }
        .onDisappear {
            if let m = keyMonitor {
                NSEvent.removeMonitor(m)
                keyMonitor = nil
            }
            monitorState.window = nil
            hoverBox.observable.endHover()
        }
    }

    // MARK: Filter Index Strip & Mode Toggle (Fixed 20pt Content Height)

    private var filterStrip: some View {
        let chips: [(kind: SessionStatusFilter, label: String, count: Int, tint: Color?)] = [
            (.all, loc("filterAll"), allSessions.count, nil),
            (.running, loc("filterRunning"), allSessions.filter { $0.status == .busy }.count, theme.accent),
            (.waiting, loc("filterWaiting"), waitingSessions.count, theme.signalAmber),
            (.done, loc("filterDone"), sessionStore.doneUnseen.count, theme.signalGreen),
        ]

        return HStack(spacing: 3) {
            if deckMode == .live {
                if allSessions.isEmpty {
                    HStack(spacing: 5) {
                        Rectangle().fill(theme.inkMuted.opacity(0.45)).frame(width: 4, height: 4)
                        monoText(String(format: loc("liveTagFmt"), 0), 8.5, color: theme.inkMuted, tracking: 0.65, tabular: true).lineLimit(1)
                    }
                } else {
                    ForEach(chips, id: \.kind) { item in
                        let selected = (deck.filter == item.kind), hovered = (hoveredFilter == item.kind)
                        HStack(spacing: 4) {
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
                        .contentShape(Rectangle())
                        .onHover { hoveredFilter = $0 ? item.kind : (hoveredFilter == item.kind ? nil : hoveredFilter) }
                        .onTapGesture { dispatchDeck(.selectFilter(item.kind, visibleIds: visibleSessionIds(for: item.kind))) }
                        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityLabel("\(item.label) \(item.count)")
                    }
                }
            } else {
                HStack(spacing: 5) {
                    Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                    monoText(loc("replayDeckHeaderTag"), 8.5, weight: .semibold, color: theme.inkPrimary, tracking: 0.8).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            deckModeToggle.fixedSize()
        }
        .frame(height: 20).padding(.horizontal, 14).padding(.vertical, 5)
    }

    private var deckModeToggle: some View {
        let items: [(mode: SessionDeckMode, label: String)] = [(.live, loc("sessionModeLive")), (.blackBox, loc("sessionModeBlackBox"))]
        return HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let selected = (deckMode == item.mode), hovered = (hoveredMode == item.mode)
                HStack(spacing: 3.5) {
                    if item.mode == .blackBox { Rectangle().fill(selected ? theme.accent : theme.inkMuted.opacity(0.5)).frame(width: 3.5, height: 3.5) }
                    monoText(item.label, 7.5, weight: selected ? .semibold : .regular,
                             color: selected ? theme.accent : (hovered ? theme.inkPrimary : theme.inkSecondary), tracking: 0.55).lineLimit(1)
                }
                .padding(.horizontal, 6.5).frame(height: 17)
                .background(selected ? theme.accent.opacity(theme.isDark ? 0.18 : 0.11) : (hovered ? theme.surfaceRaised.opacity(0.55) : Color.clear))
                .contentShape(Rectangle())
                .pointingCursor("session-deck-mode-\(idx)") { hoveredMode = $0 ? item.mode : (hoveredMode == item.mode ? nil : hoveredMode) }
                .onTapGesture { switchDeckMode(item.mode) }
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton).accessibilityLabel(item.label)
                if idx == 0 { Rectangle().fill(theme.hairlineStrong.opacity(0.75)).frame(width: 0.75, height: 12) }
            }
        }
        .background(theme.surface.opacity(theme.isDark ? 0.65 : 0.75))
        .overlay(Rectangle().stroke(theme.hairlineStrong.opacity(0.80), lineWidth: 0.75))
    }

    private var needsAttentionSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Rectangle().fill(theme.signalAmber).frame(width: 4, height: 4).rotationEffect(.degrees(45))
                monoText("04.2", 8, weight: .semibold, color: theme.signalAmber.opacity(0.92))
                monoText(loc("needsAttention"), 8, weight: .medium, color: theme.signalAmber, tracking: 0.95)
                Spacer(minLength: 4)
                monoText(String(format: "%02d", waitingSessions.count), 8, color: theme.signalAmber.opacity(0.9), tabular: true)
            }
            sessionList(waitingSessions, dividerColor: theme.signalAmber.opacity(theme.isDark ? 0.16 : 0.14), showWorkspace: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(theme.signalAmber.opacity(theme.isDark ? 0.055 : 0.045))
        .overlay(alignment: .leading) { Rectangle().fill(theme.signalAmber).frame(width: 1.5) }
    }

    private func sessionGroupSection(_ group: SessionGroup) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                monoText("+", 8.5, weight: .semibold, color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(0.9))
                monoText(group.label.uppercased(), 8, weight: .medium, color: theme.inkSecondary, tracking: 0.95).lineLimit(1)
                Spacer(minLength: 4)
                monoText(String(format: "%02d", group.sessions.count), 8, color: theme.inkMuted, tabular: true)
            }
            .help(group.cwd)
            sessionList(group.sessions, dividerColor: theme.hairline.opacity(0.45), showWorkspace: false)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func sessionList(_ sessions: [SessionInfo], dividerColor: Color, showWorkspace: Bool) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { idx, session in
                SessionRow(
                    session: session,
                    sessionStore: sessionStore,
                    rowIndex: idx + 1,
                    workspacePrefix: showWorkspace ? (sessionStore.labels[session.cwd] ?? SessionLogic.basename(session.cwd)) : nil,
                    isKeyboardSelected: deck.selectedSessionId == session.sessionId,
                    hoverObservable: hoverBox.observable,
                    showSourceBadge: showSourceBadges,
                    onOpenReplay: openSessionReplay
                )
                if idx < sessions.count - 1 { Rectangle().fill(dividerColor).frame(height: 0.5).padding(.leading, 22) }
            }
        }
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

            switch SessionKeyRouter.route(keyCode: event.keyCode, modifiers: mods, isPanelVisible: state.isPanelVisible,
                                          isSessionTabActive: state.isActiveTab, mode: sessionStore.deckMode) {
            case .moveSelection(let delta):
                dispatchDeck(.moveKeyboardSelection(delta: delta, visibleIds: orderedVisibleSessionIds))
                return nil
            case .activateSelected:
                let ids = orderedVisibleSessionIds
                guard !ids.isEmpty else { return event }
                dispatchDeck(.activateSelected(visibleIds: ids))
                return nil
            case .replayTogglePlay, .replayStepPrev, .replayStepNext:
                guard sessionStore.activeReplay != nil else { return event }
                let cmd: ReplayKeyboardCommand = event.keyCode == 49 ? .togglePlay : (event.keyCode == 123 ? .stepPrev : .stepNext)
                replayKeyTrigger = ReplayKeyboardTrigger(id: (replayKeyTrigger?.id ?? 0) &+ 1, command: cmd)
                return nil
            case .ignore: return event
            }
        }
    }
}

// MARK: - Session Ledger Row

private struct SessionRow: View {
    let session: SessionInfo
    @ObservedObject var sessionStore: SessionStore
    var rowIndex: Int? = nil
    var workspacePrefix: String? = nil
    var isKeyboardSelected: Bool = false
    let hoverObservable: SessionHoverObservable
    var showSourceBadge: Bool = false
    var onOpenReplay: ((String) -> Void)? = nil

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @State private var hovering = false
    @State private var hoveringReplay = false
    @State private var isRadarHovered = false

    private var dotKind: SessionLogic.SessionDotKind {
        SessionLogic.dotKind(status: session.status, doneUnseen: sessionStore.doneUnseen.contains(session.sessionId))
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

    private var statusLabel: String {
        if session.hasError { return session.faultReason ?? "Error" }
        if dotKind == .doneUnseen { return loc("sessionFinishedUnread") }
        switch session.status {
        case .busy:         return loc("sessionWorking")
        case .waiting:      return loc(session.waitReason == .needsConfirmation ? "sessionNeedsConfirm" : "sessionWaitingInput")
        case .idle, .shell: return loc("sessionIdle")
        case .unknown:      return loc("sessionRunning")
        }
    }

    var body: some View {
        let isSelected = isKeyboardSelected || (!isStaticRender && isRadarHovered)
        let isWaiting = (dotKind == .waiting), active = hovering || isSelected
        let focusTint = isWaiting ? theme.signalAmber : (session.hasError ? theme.signalRed : theme.accent)
        let rawTitle = sessionStore.titles[session.sessionId], baseName = SessionLogic.basename(session.cwd)
        let titleText = (rawTitle?.isEmpty == false ? rawTitle! : (baseName.isEmpty ? loc("sessionUntitled") : baseName))
        let rawSub = sessionStore.instructions[session.sessionId]
        let subtitleText = (rawSub?.isEmpty == false ? rawSub! : loc("sessionNoPrompt"))

        HStack(spacing: 7) {
            if let rowIndex {
                monoText(String(format: "%02d", rowIndex), 7.5, color: active ? focusTint : theme.inkMuted.opacity(0.72), tabular: true)
                    .frame(width: 14, alignment: .leading)
            }
            if session.hasError {
                Circle().fill(theme.signalRed).frame(width: 5.5, height: 5.5).frame(width: 12, height: 12)
                    .accessibilityLabel(statusLabel)
            } else {
                RadarStatusDot(kind: dotKind).accessibilityLabel(statusLabel)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5.5) {
                    if showSourceBadge {
                        AgentSourceMicroBadge(source: session.source, fontSize: 6.8).fixedSize()
                    }
                    Text(titleText).font(.system(size: 11, weight: isWaiting ? .medium : .regular))
                        .foregroundColor(active || isWaiting ? theme.inkPrimary : theme.inkPrimary.opacity(0.90))
                        .lineLimit(1).truncationMode(.tail)
                    if let code = surfaceCode {
                        monoText(code, 7, color: theme.inkMuted, tracking: 0.55)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(theme.surfaceRaised.opacity(theme.isDark ? 0.25 : 0.42))
                            .overlay(Rectangle().stroke(theme.hairline.opacity(0.80), lineWidth: 0.55)).fixedSize()
                    }
                    if session.swarmWorkerCount > 0 {
                        let swarmTint = session.status == .busy ? theme.accent : theme.inkSecondary
                        monoText("SWARM · \(session.swarmWorkerCount)W", 7, weight: .semibold, color: swarmTint, tracking: 0.45, tabular: true)
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(swarmTint.opacity(theme.isDark ? 0.14 : 0.09))
                            .overlay(Rectangle().stroke(swarmTint.opacity(0.45), lineWidth: 0.55)).fixedSize()
                    }
                    Spacer(minLength: 6)
                    if isWaiting {
                        if let tool = session.waitingToolName {
                            DiamondTagBadge(text: "WAIT · \(LiveWaitingToolGate.abbreviateToolName(tool)) ↗",
                                            color: theme.signalAmber, showDiamond: false).fixedSize().help(tool)
                        } else {
                            DiamondTagBadge(text: "\(loc(session.waitReason == .needsConfirmation ? "badgeConfirm" : "badgeInput")) ↗",
                                            color: theme.signalAmber, showDiamond: false).fixedSize()
                        }
                    } else if session.hasError {
                        DiamondTagBadge(text: "ERR", color: theme.signalRed, showDiamond: false)
                            .fixedSize().help(session.faultReason ?? "Error")
                    } else if dotKind == .doneUnseen {
                        DiamondTagBadge(text: loc("badgeDone"), color: theme.signalGreen, showDiamond: false).fixedSize()
                    } else if let updated = session.updatedAt {
                        monoText(timeAgo(Date(timeIntervalSince1970: updated / 1000), loc), 8, color: theme.inkMuted, tabular: true).fixedSize()
                    }
                }
                HStack(spacing: 6) {
                    Text(workspacePrefix.map { "\($0) · \(subtitleText)" } ?? subtitleText)
                        .font(.system(size: 9.5)).foregroundColor(theme.inkSecondary.opacity(0.86)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 6)
                    if let ctx = sessionStore.contextSnapshots[session.sessionId] { contextMicroMeter(ctx).fixedSize() }
                }
            }

            if let onOpenReplay {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 8.5, weight: .medium))
                    .foregroundColor(hoveringReplay ? theme.accent : (active ? theme.inkSecondary : theme.inkMuted.opacity(0.32)))
                    .frame(width: 16, height: 16)
                    .background(hoveringReplay ? theme.accent.opacity(theme.isDark ? 0.18 : 0.11) : Color.clear)
                    .overlay(Rectangle().stroke(hoveringReplay ? theme.accent.opacity(0.65) : Color.clear, lineWidth: 0.65))
                    .contentShape(Rectangle()).help(loc("replaySessionHelp"))
                    .pointingCursor("session-row-replay-\(session.sessionId)") { hoveringReplay = $0 }
                    .highPriorityGesture(TapGesture().onEnded { onOpenReplay(session.sessionId) })
            }
            monoText(active ? "↵" : "", 9, weight: .medium, color: focusTint).frame(width: 11)
        }
        .padding(.vertical, 6.5).padding(.horizontal, 5).contentShape(Rectangle())
        .background(active ? focusTint.opacity(theme.isDark ? 0.11 : 0.06) : Color.clear)
        .overlay(alignment: .leading) { if isSelected { Rectangle().fill(focusTint).frame(width: 1.5) } }
        .pointingCursor("session-row-\(session.sessionId)") { hovering = $0 }
        .onAppear {
            guard !isStaticRender else { return }
            let next = (hoverObservable.hoveredSessionId == session.sessionId)
            if isRadarHovered != next { isRadarHovered = next }
        }
        .onReceive(hoverObservable.$hoveredSessionId) { nextId in
            guard !isStaticRender else { return }
            let next = (nextId == session.sessionId)
            if isRadarHovered != next { isRadarHovered = next }
        }
        .onTapGesture { sessionStore.jump(session) }
        .contextMenu {
            Button(loc("contextMenuCopyCompact")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("/compact", forType: .string)
            }
            if session.source == .antigravity && surfaceBadge == .desktop {
                Button(loc("contextMenuNewDesktopSession")) {
                    sessionStore.createNewDesktopSession()
                }
            }
        }
    }

    private func contextMicroMeter(_ ctx: SessionContextSnapshot) -> some View {
        let col: (Color) -> Color = { nom in
            ctx.pressureLevel == .critical ? theme.signalRed : (ctx.pressureLevel == .warning ? theme.signalAmber : nom)
        }
        let used = Self.formatCompactTokens(ctx.usedTokens), win = Self.formatCompactTokens(ctx.windowTokens)
        let baseTip = ctx.cacheHitRatio.map { String(format: loc("contextRemainingHelpCacheFmt"), used, win, ctx.remainingPercent, Int(($0 * 100).rounded())) }
            ?? String(format: loc("contextRemainingHelpFmt"), used, win, ctx.remainingPercent)
        var tipParts = [baseTip]
        switch ctx.cacheThermal {
        case .hot(let rem): tipParts.append("KV HOT · TTL \(rem)s")
        case .cooling(let rem): tipParts.append("KV COOLING · \(ctx.cacheThermal.badgeText ?? "TTL \(rem)s")")
        case .cold(let idle): tipParts.append("KV COLD · idle \(idle / 60)m")
        case .inactive: break
        }
        if ctx.compactionCount > 0 { tipParts.append("\(ctx.compactionCount)× CHECKPOINT") }
        let tip = tipParts.joined(separator: " · ")

        return HStack(spacing: 4.5) {
            if let thermalText = ctx.cacheThermal.badgeText {
                let thermalColor: Color = {
                    if case .cooling = ctx.cacheThermal { return theme.signalAmber }
                    return theme.signalRed
                }()
                DiamondTagBadge(text: thermalText, color: thermalColor, fontSize: 7, showDiamond: false, tracking: 0.25)
            }
            if ctx.needsCompactHint {
                DiamondTagBadge(text: loc("contextCompactHint"), color: theme.signalRed, fontSize: 7, showDiamond: false, tracking: 0.25)
            }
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
            .frame(width: 28, height: 3.5)
            monoText("\(loc("contextRemainingShort")) \(ctx.remainingPercent)%", 7.5,
                     weight: ctx.pressureLevel == .nominal ? .regular : .semibold, color: col(theme.inkSecondary), tracking: 0.3, tabular: true)
        }
        .help(tip)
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
