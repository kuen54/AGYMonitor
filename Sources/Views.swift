import SwiftUI
import AppKit

// MARK: - Telemetry Stepper

struct TelemetryStepper: View {
    let label: String, canDecrement: Bool, canIncrement: Bool
    let onDecrement: () -> Void, onIncrement: () -> Void

    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.craftHapticsEnabled) private var hapticsEnabled
    @State private var hoverLeft = false
    @State private var hoverRight = false

    var body: some View {
        HStack(spacing: 2) {
            chevron("chevron.left", enabled: canDecrement, hovering: $hoverLeft, label: loc("stepperPrevious"), action: onDecrement)
            monoText(label, 10.5, weight: .semibold, color: theme.inkPrimary).padding(.horizontal, 2).fixedSize()
            chevron("chevron.right", enabled: canIncrement, hovering: $hoverRight, label: loc("stepperNext"), action: onIncrement)
        }
    }

    private func chevron(_ name: String, enabled: Bool, hovering: Binding<Bool>, label: String, action: @escaping () -> Void) -> some View {
        Image(systemName: name).font(.system(size: 8.5, weight: .bold))
            .foregroundColor(enabled ? (hovering.wrappedValue ? theme.accent : theme.inkSecondary) : theme.inkMuted)
            .frame(width: 18, height: 18).background(hovering.wrappedValue && enabled ? theme.surfaceRaised : .clear)
            .contentShape(Rectangle()).opacity(enabled ? 1 : 0.3)
            .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityAddTraits(.isButton)
            .onHover { hovering.wrappedValue = $0 }
            .onTapGesture {
                guard enabled else { return }
                CraftEngine.shared.perform(.tabDetent, enabled: hapticsEnabled)
                action()
            }
    }
}

// MARK: - Panel Height Key & Shared Memory

struct PanelHeightKey: Hashable, Sendable {
    let tab: DisplayTab, visualMode: TelemetryVisualMode, timeRange: TimeRange?, isCurrentMonth: Bool, periodScope: UsagePeriodScope?
    let contentPhase: Int, sessionDeckMode: SessionDeckMode, replayBucket: Int, monthWeekRows: Int
    let liveLayoutSignature: LiveLayoutSignature?
    let hasLiveJumpHint: Bool
    let hasReplayTargetNotice: Bool
    let hasDrillDown: Bool
    let enabledSourcesMask: Int
    let usageFilterRaw: String
    let planBucket: PlanFlatLayoutBucket?
    let planDisclosureExpanded: Bool

    static func isReplayTransientLoading(_ s: ReplayStoreState) -> Bool {
        s.timelinePhase.isLoading || (s.indexPhase.isLoading && s.missions.isEmpty && s.timelinePhase.timeline == nil)
    }

    static func replayBucket(for s: ReplayStoreState, retaining prev: Int = 0) -> Int {
        if isReplayTransientLoading(s) { return max(prev, 1) }
        if case .loaded(let tl) = s.timelinePhase { return min(max(tl.tracks.count, 1), 6) }
        return s.timelinePhase.isLoading ? max(prev, 1) : 0
    }

    static func defaultLiveLayoutSignature(
        for snapshot: LiveSessionSnapshot,
        availableListHeightPt: Double? = nil,
        usesLargeTypeForChildren: Bool = false
    ) -> LiveLayoutSignature {
        LiveProjection.build(
            resolution: snapshot.resolution,
            labels: snapshot.labels,
            doneUnseenKeys: snapshot.doneUnseenKeys,
            filter: .all,
            availableListHeightPt: availableListHeightPt,
            usesLargeTypeForChildren: usesLargeTypeForChildren
        ).layoutSignature
    }

    static func replayContentPhase(for s: ReplayStoreState) -> Int { (isReplayTransientLoading(s) || s.activeReplay != nil) ? 0 : 1 }
    var shouldPersistToMemory: Bool {
        contentPhase == 0
            && !hasDrillDown
            && !planDisclosureExpanded
            && !(tab == .session && sessionDeckMode == .live && (hasLiveJumpHint || liveLayoutSignature?.shouldPersistSharedHeight == false))
            && !(tab == .session && sessionDeckMode == .blackBox && hasReplayTargetNotice)
    }

    static func make(
        store: UsageStore, tabOverride: DisplayTab? = nil, timeRangeOverride: TimeRange? = nil,
        sessionDeckModeOverride: SessionDeckMode? = nil,
        liveLayoutSignatureOverride: LiveLayoutSignature? = nil,
        liveHasJumpHintOverride: Bool? = nil,
        liveAvailableListHeightPt: Double? = nil,
        liveUsesLargeTypeForChildren: Bool = false,
        replayBucketOverride: Int? = nil, replayContentPhaseOverride: Int? = nil,
        replayHasTargetNoticeOverride: Bool? = nil
    ) -> PanelHeightKey {
        let tab = tabOverride ?? store.selectedTab, range = timeRangeOverride ?? store.timeRange
        let isCurMo = (tab == .cost || tab == .tokens) ? store.isCurrentMonth : (tab == .time ? (range == .year || store.isCurrentMonth) : true)
        let deckMode: SessionDeckMode = tab == .session ? (sessionDeckModeOverride ?? store.sessionStore.deckMode) : .live
        let isLive = (tab == .session && deckMode == .live), isBB = (tab == .session && deckMode == .blackBox)

        let planBucket: PlanFlatLayoutBucket? = (tab == .subscription) ? store.activePlanLayoutBucket : nil

        let phase: Int = {
            switch tab {
            case .cost, .tokens:
                let hasValue = store.isCurrentMonth ? store.effectiveCurrentMonthPhase.value != nil : store.effectiveHistoricalMonthPhase.value != nil
                guard hasValue else { return 1 }
                return store.isSelectedExternalSourceEmpty ? 2 : 0
            case .time:
                if range == .year {
                    switch store.effectiveYearPhase {
                    case .loaded, .loading(cached: .some), .failed(_, cached: .some), .empty: return 0
                    case .idle, .loading(cached: nil), .failed(_, cached: nil): return 1
                    }
                }
                return (store.isCurrentMonth ? store.effectiveCurrentMonthPhase.value?.time != nil : store.effectiveHistoricalMonthPhase.value?.time != nil) ? 0 : 1
            case .subscription: return planBucket?.contentPhase ?? 1
            case .session:      return isBB ? (replayContentPhaseOverride ?? replayContentPhase(for: store.sessionStore.replayState)) : 0
            }
        }()

        let liveSig: LiveLayoutSignature? = isLive
            ? (liveLayoutSignatureOverride ?? defaultLiveLayoutSignature(for: store.sessionStore.liveSnapshot, availableListHeightPt: liveAvailableListHeightPt, usesLargeTypeForChildren: liveUsesLargeTypeForChildren))
            : nil
        let liveHint: Bool = isLive ? (liveHasJumpHintOverride ?? (store.sessionStore.jumpHint != nil)) : false
        let replayNotice: Bool = isBB ? (replayHasTargetNoticeOverride ?? (store.sessionStore.activeReplayTargetNotice != nil)) : false

        return PanelHeightKey(
            tab: tab, visualMode: store.visualMode, timeRange: tab == .time ? range : nil, isCurrentMonth: isCurMo,
            periodScope: (isCurMo && (tab == .cost || tab == .tokens)) ? store.selectedPeriodScope : nil,
            contentPhase: phase, sessionDeckMode: deckMode,
            replayBucket: isBB ? (replayBucketOverride ?? replayBucket(for: store.sessionStore.replayState)) : 0,
            monthWeekRows: (tab == .time && range == .month) ? TimeLogic.weeksOfMonth(year: store.viewingYear, month: store.viewingMonth).count : 0,
            liveLayoutSignature: liveSig,
            hasLiveJumpHint: liveHint,
            hasReplayTargetNotice: replayNotice,
            hasDrillDown: (tab == .cost || tab == .tokens) && store.costDrillDown.isExpanded,
            enabledSourcesMask: store.dataSources.enabledSourcesMask,
            usageFilterRaw: (store.dataSources.hasMultipleSources && (tab == .cost || tab == .tokens || tab == .time)) ? store.dataSources.usageFilter.rawValue : "",
            planBucket: planBucket,
            planDisclosureExpanded: tab == .subscription && store.isPlanAuthDisclosureExpanded
        )
    }
}

struct ContentHeightsKey: PreferenceKey {
    static var defaultValue: [PanelHeightKey: CGFloat] = [:]
    static func reduce(value: inout [PanelHeightKey: CGFloat], nextValue: () -> [PanelHeightKey: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

@MainActor
private enum PopoverHeightMemory {
    private static var byKey: [PanelHeightKey: Double] = [:]
    static func snapshot() -> [PanelHeightKey: Double] { byKey }
    static func height(for key: PanelHeightKey) -> Double? { byKey[key] }
    static func record(_ height: Double, for key: PanelHeightKey) {
        guard height.isFinite, height > 1.0 else { return }
        if byKey[key] == nil && byKey.count >= 128 { byKey.removeAll(keepingCapacity: true) }
        byKey[key] = height
    }
}

private struct ReplayLayoutSignal: Equatable {
    let isTransientLoading: Bool, settledBucket: Int, settledContentPhase: Int, hasTargetNotice: Bool
    init(state: ReplayStoreState) {
        let loading = PanelHeightKey.isReplayTransientLoading(state)
        self.isTransientLoading = loading
        self.hasTargetNotice = (state.targetNotice != nil)
        if loading {
            settledBucket = 0
            settledContentPhase = 0
        } else if let tl = state.activeReplay {
            settledBucket = min(max(tl.tracks.count, 1), 6)
            settledContentPhase = 0
        } else {
            settledBucket = 0
            settledContentPhase = 1
        }
    }
}

// MARK: - Popover Root View

struct PopoverView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject private var updateService: UpdateService
    let onQuit: () -> Void
    var onClose: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.popoverHostScreenHeight) private var popoverHostScreenHeight
    @Environment(\.notchViewModel) private var notchVM
    @State private var heightState: PanelHeightState<PanelHeightKey>
    @State private var tabTransition: TabTransitionState<DisplayTab>
    @State private var sessionDeckMode: SessionDeckMode
    @State private var liveLayoutSignature: LiveLayoutSignature
    @State private var liveHasJumpHint: Bool
    @State private var replayLayoutBucket: Int
    @State private var replayContentPhase: Int
    @State private var replayHasTargetNotice: Bool
    @State private var isReplayLoading: Bool
    @State private var latestContentHeights: [PanelHeightKey: CGFloat] = [:]
    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    @StateObject private var shortcutMonitor = PopoverKeyboardShortcutMonitor()

    private static let canonicalTabOrder: [DisplayTab] = [.cost, .tokens, .time, .session, .subscription]
    private static let maxLocalHeightCacheEntries = 64

    init(store: UsageStore, onQuit: @escaping () -> Void, onClose: (() -> Void)? = nil) {
        self.store = store
        _updateService = ObservedObject(wrappedValue: store.updateService)
        self.onQuit = onQuit
        self.onClose = onClose
        let tab = store.selectedTab, deckMode = store.sessionStore.deckMode
        let liveSig = PanelHeightKey.defaultLiveLayoutSignature(for: store.sessionStore.liveSnapshot)
        let liveHint = (store.sessionStore.jumpHint != nil)
        let replay = store.sessionStore.replayState, rBucket = PanelHeightKey.replayBucket(for: replay), rPhase = PanelHeightKey.replayContentPhase(for: replay)
        let rNotice = (replay.targetNotice != nil)
        let initialKey = PanelHeightKey.make(store: store, tabOverride: tab, sessionDeckModeOverride: deckMode,
                                             liveLayoutSignatureOverride: liveSig, liveHasJumpHintOverride: liveHint,
                                             replayBucketOverride: rBucket, replayContentPhaseOverride: rPhase,
                                             replayHasTargetNoticeOverride: rNotice)
        _heightState = State(initialValue: PanelHeightState(initialKey: initialKey, defaultHeight: 460.0, memory: PopoverHeightMemory.snapshot()))
        _tabTransition = State(initialValue: TabTransitionState(initial: tab))
        _sessionDeckMode = State(initialValue: deckMode)
        _liveLayoutSignature = State(initialValue: liveSig)
        _liveHasJumpHint = State(initialValue: liveHint)
        _replayLayoutBucket = State(initialValue: rBucket)
        _replayContentPhase = State(initialValue: rPhase)
        _replayHasTargetNotice = State(initialValue: rNotice)
        _isReplayLoading = State(initialValue: PanelHeightKey.isReplayTransientLoading(replay))
    }

    private func heightKey(
        tab: DisplayTab? = nil, sessionDeckMode deck: SessionDeckMode? = nil,
        liveLayoutSignature liveSig: LiveLayoutSignature? = nil, liveHasJumpHint liveHint: Bool? = nil,
        replayBucket rBucket: Int? = nil, replayContentPhase rPhase: Int? = nil,
        replayHasTargetNotice rNotice: Bool? = nil
    ) -> PanelHeightKey {
        PanelHeightKey.make(
            store: store, tabOverride: tab ?? tabTransition.activeId, sessionDeckModeOverride: deck ?? sessionDeckMode,
            liveLayoutSignatureOverride: liveSig ?? liveLayoutSignature,
            liveHasJumpHintOverride: liveHint ?? liveHasJumpHint,
            liveAvailableListHeightPt: liveAvailableListHeightPt,
            liveUsesLargeTypeForChildren: usesLargeTypeForChildren,
            replayBucketOverride: rBucket ?? replayLayoutBucket, replayContentPhaseOverride: rPhase ?? replayContentPhase,
            replayHasTargetNoticeOverride: rNotice ?? replayHasTargetNotice
        )
    }

    private var currentHeightKey: PanelHeightKey { heightKey() }
    private var loc: Localizer { Localizer(language: store.language) }
    private var isNotch: Bool { store.displayMode == .notch }
    private var allowsPanelHeightAnimation: Bool { isNotch && !isStaticRender }
    private var instrumentHapticsEnabled: Bool { !isStaticRender && store.visualMode == .instrument && store.craftPreferences.hapticsEnabled }
    private var theme: AGYTheme { AGYTheme(preset: store.themePreset, colorScheme: colorScheme, isNotch: isNotch) }
    private var visibleTabs: [DisplayTab] { store.hasPlanTabSurface ? Self.canonicalTabOrder : [.cost, .tokens, .time, .session] }
    private var tabContentAnimation: Animation? {
        isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : (isNotch ? TelemetryMotion.tabContent : TelemetryMotion.popoverTabContent))
    }
    private var panelHeightAnimation: Animation? { allowsPanelHeightAnimation ? (reduceMotion ? TelemetryMotion.reduced : TelemetryMotion.panelHeight) : nil }
    private var maxContentHeight: CGFloat {
        CGFloat(PanelHeightBudget.maxContentHeight(
            hostAvailableHeight: Double(popoverHostScreenHeight ?? NSScreen.main?.visibleFrame.height ?? 900),
            isNotch: isNotch, notchClosedHeight: Double(notchVM?.closedNotchSize.height ?? 32), hasUpdateBanner: updateService.state.bannerDisplay != .none
        ))
    }
    /// Available Live list viewport height after subtracting fixed filter strip (30pt) and Instrument Radar (190pt) (P1-6).
    private var liveAvailableListHeightPt: Double {
        let chromePt: Double = 30.0 + (store.visualMode == .instrument ? 190.0 : 0.0)
        return max(120.0, Double(maxContentHeight) - chromePt)
    }
    private var usesLargeTypeForChildren: Bool { sizeCategory.isAccessibilityCategory || sizeCategory >= .extraLarge }
    private var headerAccessoryTransitionId: String {
        switch tabTransition.activeId {
        case .cost, .tokens: return "monthStepper"
        case .time:          return store.timeRange == .year ? "yearStepper" : "monthStepper"
        case .session:       return "liveCount"
        case .subscription:  return "planBadge"
        }
    }

    var body: some View {
        let activeTab = tabTransition.activeId, activeKey = currentHeightKey
        let scrollable = !isStaticRender && heightState.currentHeight > Double(maxContentHeight) + 2.0
        let rawH = min(max(CGFloat(heightState.currentHeight), 1), maxContentHeight)

        VStack(spacing: 0) {
            header.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 8)
            TelemetryTabBar(items: visibleTabs, selection: $store.selectedTab, sessionStore: store.sessionStore, loc: loc)

            ZStack(alignment: .top) {
                ScrollViewReader { scrollProxy in
                    ScrollView(showsIndicators: scrollable) {
                        tabContent(for: activeTab, key: activeKey, scrollProxy: scrollProxy)
                            .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
                .id("\(activeTab.rawValue)-\(activeTab == .session ? sessionDeckMode.rawValue : "")")
                .transition(TelemetryMotion.tabContentTransition(direction: tabTransition.direction, isNotch: isNotch, reduceMotion: reduceMotion))
            }
            .frame(maxWidth: .infinity, alignment: .top).animation(tabContentAnimation, value: tabTransition)
            .frame(height: isNotch ? rawH : ceil(rawH), alignment: .top).clipped()
            .onPreferenceChange(ContentHeightsKey.self, perform: handleMeasuredHeights)

            UpdateBannerStrip(updateService: updateService)
            HairlineRule(showCrosshairs: true)
            footer
        }
        .frame(width: AGYTheme.panelWidth)
        .background(ZStack {
            isNotch ? Color.clear : theme.canvas
            ArchivalGrainOverlay()
        })
        .onChange(of: store.selectedTab) { nextTab in
            if store.isPanelVisible { CraftEngine.shared.perform(.tabDetent, enabled: instrumentHapticsEnabled) }
            var next = tabTransition
            next.transition(to: nextTab, in: Self.canonicalTabOrder)
            if nextTab != .session || tabTransition.activeId != .session {
                liveLayoutSignature = PanelHeightKey.defaultLiveLayoutSignature(for: store.sessionStore.liveSnapshot, availableListHeightPt: liveAvailableListHeightPt, usesLargeTypeForChildren: usesLargeTypeForChildren)
                liveHasJumpHint = (store.sessionStore.jumpHint != nil)
            }
            tabTransition = next
            applyPanelHeightSwitch(to: heightKey(tab: nextTab))
        }
        .onChange(of: store.visualMode) { nextMode in
            applyPanelHeightSwitch(to: currentHeightKey)
            if nextMode == .instrument {
                if store.isPanelVisible { CraftEngine.shared.perform(.modeEngage, enabled: !isStaticRender && store.craftPreferences.hapticsEnabled) }
            } else { CraftEngine.shared.cancelPendingHapticCadence() }
        }
        .onChange(of: store.craftPreferences.hapticsEnabled) { if !$0 { CraftEngine.shared.cancelPendingHapticCadence() } }
        .onChange(of: store.themePreset) { _ in if store.isPanelVisible { CraftEngine.shared.perform(.modeEngage, enabled: instrumentHapticsEnabled) } }
        .onChange(of: store.timeRange) { _ in
            applyPanelHeightSwitch(to: currentHeightKey)
            if store.isPanelVisible && store.selectedTab == .time { CraftEngine.shared.perform(.tabDetent, enabled: instrumentHapticsEnabled) }
        }
        .onChange(of: currentHeightKey) { applyPanelHeightSwitch(to: $0) }
        .onReceive(store.sessionStore.$liveSnapshot.removeDuplicates()) { snap in
            // While away from Live tab, pre-seed the default .all signature with current host viewport height.
            if tabTransition.activeId != .session || sessionDeckMode != .live {
                let sig = PanelHeightKey.defaultLiveLayoutSignature(for: snap, availableListHeightPt: liveAvailableListHeightPt, usesLargeTypeForChildren: usesLargeTypeForChildren)
                if liveLayoutSignature != sig { liveLayoutSignature = sig }
            }
        }
        .onReceive(store.sessionStore.$deckMode.removeDuplicates()) { mode in
            sessionDeckMode = mode
            if mode != .live {
                liveLayoutSignature = PanelHeightKey.defaultLiveLayoutSignature(for: store.sessionStore.liveSnapshot, availableListHeightPt: liveAvailableListHeightPt, usesLargeTypeForChildren: usesLargeTypeForChildren)
                liveHasJumpHint = false
            }
            if tabTransition.activeId == .session {
                applyPanelHeightSwitch(to: heightKey(sessionDeckMode: mode))
            }
        }
        .onReceive(store.sessionStore.$replayState.map(ReplayLayoutSignal.init).removeDuplicates()) { s in
            isReplayLoading = s.isTransientLoading
            replayLayoutBucket = s.isTransientLoading ? max(replayLayoutBucket, 1) : s.settledBucket
            replayContentPhase = s.isTransientLoading ? 0 : s.settledContentPhase
            replayHasTargetNotice = s.hasTargetNotice
            if tabTransition.activeId == .session && sessionDeckMode == .blackBox {
                applyPanelHeightSwitch(to: heightKey(replayBucket: replayLayoutBucket, replayContentPhase: replayContentPhase, replayHasTargetNotice: replayHasTargetNotice))
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        .onAppear {
            shortcutMonitor.configure(store: store, onClose: onClose, active: !isStaticRender && store.isPanelVisible)
        }
        .onChange(of: store.isPanelVisible) { visible in
            shortcutMonitor.configure(store: store, onClose: onClose, active: !isStaticRender && visible)
        }
        .onDisappear {
            shortcutMonitor.uninstall()
        }
        .environment(\.localizer, loc).environment(\.agyTheme, theme)
        .environment(\.telemetryPanelVisible, store.isPanelVisible).environment(\.telemetryReduceMotion, reduceMotion)
        .environment(\.craftHapticsEnabled, instrumentHapticsEnabled)
    }

    private func handleMeasuredHeights(_ heights: [PanelHeightKey: CGFloat]) {
        let activeKey = currentHeightKey
        guard !(tabTransition.activeId == .session && sessionDeckMode == .blackBox && isReplayLoading) else { return }
        for (key, h) in heights where h.isFinite && h > 1 {
            if let existing = latestContentHeights[key], abs(existing - h) <= 0.5 { continue }
            if latestContentHeights[key] == nil && latestContentHeights.count >= Self.maxLocalHeightCacheEntries {
                latestContentHeights = latestContentHeights.filter { $0.key == activeKey }
            }
            latestContentHeights[key] = h
        }
        guard let next = heights[activeKey], next.isFinite, next > 1 else { return }
        var nextState = heightState
        if nextState.activeKey != activeKey {
            seedSharedHeight(&nextState, for: activeKey)
            _ = nextState.switchKey(to: activeKey, allowsAnimation: allowsPanelHeightAnimation)
        }
        let update = nextState.recordMeasurement(for: activeKey, height: Double(next), allowsAnimation: allowsPanelHeightAnimation)
        if activeKey.shouldPersistToMemory, let recorded = nextState.memory[activeKey] { PopoverHeightMemory.record(recorded, for: activeKey) }
        guard nextState != heightState else { return }
        if update?.animate == true { withAnimation(panelHeightAnimation) { heightState = nextState } } else { heightState = nextState }
    }

    private func seedSharedHeight(_ state: inout PanelHeightState<PanelHeightKey>, for key: PanelHeightKey) {
        guard state.activeKey != key, state.memory[key] == nil, let remembered = PopoverHeightMemory.height(for: key) else { return }
        _ = state.recordMeasurement(for: key, height: remembered, allowsAnimation: allowsPanelHeightAnimation)
    }

    private func applyPanelHeightSwitch(to nextKey: PanelHeightKey) {
        var nextHeight = heightState
        seedSharedHeight(&nextHeight, for: nextKey)
        let sw = nextHeight.switchKey(to: nextKey, allowsAnimation: allowsPanelHeightAnimation)
        var meas: PanelHeightUpdate?
        if let fresh = latestContentHeights[nextKey], fresh.isFinite, fresh > 1 {
            meas = nextHeight.recordMeasurement(for: nextKey, height: Double(fresh), allowsAnimation: allowsPanelHeightAnimation)
        }
        guard nextHeight != heightState else { return }
        if (meas?.animate ?? false) || (sw?.animate ?? false) { withAnimation(panelHeightAnimation) { heightState = nextHeight } }
        else { heightState = nextHeight }
    }

    @ViewBuilder
    private func tabContent(for tab: DisplayTab, key: PanelHeightKey, scrollProxy: ScrollViewProxy) -> some View {
        Group {
            switch tab {
            case .time: TimeTabView(store: store)
            default:
                Group {
                    switch tab {
                    case .session:
                        SessionTabView(
                            sessionStore: store.sessionStore,
                            visualMode: store.visualMode,
                            isActiveTab: store.selectedTab == .session,
                            showSourceBadges: store.dataSources.hasMultipleSources,
                            availableListHeightPt: liveAvailableListHeightPt,
                            onClose: onClose,
                            onLayoutSignatureChange: { sig, hasHint in
                                guard liveLayoutSignature != sig || liveHasJumpHint != hasHint else { return }
                                liveLayoutSignature = sig
                                liveHasJumpHint = hasHint
                                if tabTransition.activeId == .session && sessionDeckMode == .live {
                                    applyPanelHeightSwitch(to: heightKey(liveLayoutSignature: sig, liveHasJumpHint: hasHint))
                                }
                            },
                            onRequestScrollToRow: { targetRow in
                                guard !isStaticRender else { return }
                                if reduceMotion {
                                    scrollProxy.scrollTo(targetRow, anchor: .center)
                                } else {
                                    withAnimation(.easeOut(duration: 0.16)) {
                                        scrollProxy.scrollTo(targetRow, anchor: .center)
                                    }
                                }
                            }
                        )
                    case .subscription: SubscriptionView(store: store)
                    case .cost, .tokens, .time:
                        UsageOverviewSection(
                            store: store,
                            metricOverride: tab,
                            gitOutcomes: store.activeWorkspaceGitOutcomes,
                            drillDownPhase: store.costDrillDown.phase,
                            onToggleDay: { store.toggleDayDrillDown(day: $0, daily: $1) },
                            onToggleWorkspace: { store.toggleWorkspaceDrillDown($0) },
                            onCollapseDrillDown: { store.collapseDrillDown() },
                            onOpenReplay: { store.openDrillDownReplay(sessionId: $0) }
                        )
                    }
                }
                .background(GeometryReader { Color.clear.preference(key: ContentHeightsKey.self, value: [key: $0.size.height]) })
            }
        }
        .environment(\.telemetryPanelVisible, store.isPanelVisible && store.selectedTab == tab)
    }

    private var header: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                SessionAwareLogo(sessionStore: store.sessionStore, size: 13, color: theme.accent, dotSize: 4.5, isActive: store.isPanelVisible)
                monoText(loc("title").uppercased(), 10.5, weight: .medium, color: theme.inkPrimary, tracking: 1.6).lineLimit(1)
                LiveHeaderTagView(sessionStore: store.sessionStore) {
                    store.sessionStore.deckMode = .live
                    store.selectedTab = .session
                }
            }
            .frame(height: 20, alignment: .leading)
            Spacer(minLength: 4)
            ZStack(alignment: .trailing) {
                contextHeaderAccessory.id(headerAccessoryTransitionId)
                    .transition(TelemetryMotion.headerAccessoryTransition(reduceMotion: reduceMotion))
            }
            .frame(height: 20, alignment: .trailing).clipped().animation(tabContentAnimation, value: headerAccessoryTransitionId)
        }
        .frame(height: 20)
    }

    @ViewBuilder
    private var contextHeaderAccessory: some View {
        switch tabTransition.activeId {
        case .cost, .tokens: monthStepper
        case .time:
            if store.timeRange == .year {
                TelemetryStepper(label: String(store.viewingTimeYear), canDecrement: true,
                                 canIncrement: store.viewingTimeYear < store.currentCalendarYear,
                                 onDecrement: { store.navigateTimeYear(offset: -1) }, onIncrement: { store.navigateTimeYear(offset: 1) })
            } else { monthStepper }
        case .session: LiveHeaderCountView(sessionStore: store.sessionStore)
        case .subscription:
            if !store.dataSources.hasMultipleSources {
                let tier = store.effectiveQuotaPhase(for: .antigravity).snapshot?.planTier ?? store.subscriptionQuota?.planTier
                if let badge = formatPlanTierBadge(tier) {
                    let c = theme.isMultiColorSpectrum ? theme.accent : theme.accentSecondary
                    HStack(spacing: 4) {
                        LogoShape().fill(c).frame(width: 8, height: 8)
                        monoText(badge, 9.5, weight: .bold, color: c).lineLimit(1)
                    }
                }
            }
        }
    }

    private var monthStepper: some View {
        TelemetryStepper(label: store.viewingMonthCompactLabel, canDecrement: true, canIncrement: !store.isCurrentMonth,
                         onDecrement: { store.navigateMonth(offset: -1) }, onIncrement: { store.navigateMonth(offset: 1) })
    }

    private var footer: some View {
        HStack(spacing: 6) {
            statusText.lineLimit(1)
            Spacer()
            HStack(spacing: 4) {
                LanguageSwitcher(store: store)
                Rectangle().fill(theme.hairline).frame(width: 1, height: 11)
                OptionsMenu(store: store, loc: loc, onClose: onClose)
                Rectangle().fill(theme.hairline).frame(width: 1, height: 11)
                ToolbarIconButton(
                    systemName: "arrow.clockwise",
                    helpText: store.dataSources.hasMultipleSources ? loc("refreshAllSources") : loc("refresh"),
                    isSpinning: store.isLoading
                ) { store.refresh(force: true) }
                Rectangle().fill(theme.hairline).frame(width: 1, height: 11)
                ToolbarIconButton(systemName: "power", helpText: loc("quit"), action: onQuit)
            }
        }
        .frame(height: 22).padding(.horizontal, 14).padding(.vertical, 7)
    }

    private var statusText: some View {
        let label: String? = {
            if store.isLoading { return nil }
            if store.selectedTab == .subscription {
                return store.activePlanUpdatedAt.map { String(format: loc("updated"), timeAgo($0, loc)).uppercased() }
            }
            if !store.isCurrentMonth && [.cost, .tokens, .time].contains(store.selectedTab) {
                return loc("cachedData").uppercased()
            }
            return store.lastUpdate.map { String(format: loc("updated"), timeAgo($0, loc)).uppercased() }
        }()
        return HStack(spacing: 6) {
            if store.isLoading {
                Circle().fill(theme.accent).frame(width: 4.5, height: 4.5)
                monoText(loc("syncing"), 9.5, weight: .semibold, color: theme.accent)
            } else if let label {
                monoText(label, 9, weight: .medium, color: theme.inkSecondary)
            }
            monoText((store.isLoading || label != nil) ? "· ⌘R · ⌘T · ⌘I · ⌘E" : "⌘R · ⌘T · ⌘I · ⌘E", 8.5, weight: .medium, color: theme.inkMuted)
        }
    }
}

// MARK: - Zero-Layer Local KeyDown Shortcut Monitor (Replaces 12 Hidden SwiftUI Buttons)

private final class PopoverKeyboardShortcutMonitor: ObservableObject {
    private static let canonicalTabOrder: [DisplayTab] = [.cost, .tokens, .time, .session, .subscription]
    private static let significantModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    private var monitor: Any?
    private weak var store: UsageStore?
    private var onClose: (() -> Void)?

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    func configure(store: UsageStore, onClose: (() -> Void)?, active: Bool) {
        self.store = store
        self.onClose = onClose
        if active {
            installIfNeeded()
        } else {
            uninstall()
        }
    }

    func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func installIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let consumed = MainActor.assumeIsolated { self.handleKeyDown(event) }
            return consumed ? nil : event
        }
    }

    @MainActor
    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let store, store.isPanelVisible else { return false }
        guard NSApp.modalWindow == nil else { return false }
        guard let window = event.window, window is FloatingOverlayPanel else { return false }
        if let text = window.firstResponder as? NSText, text.isEditable { return false }

        let mods = event.modifierFlags.intersection(Self.significantModifiers)

        if mods.isEmpty && event.keyCode == 53 {
            if !store.dismissActiveDrillDownIfNeeded() { onClose?() }
            return true
        }
        guard mods == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch key {
        case "1": selectTab(0, store: store)
        case "2": selectTab(1, store: store)
        case "3": selectTab(2, store: store)
        case "4": selectTab(3, store: store)
        case "5": selectTab(4, store: store)
        case "[": stepContext(-1, store: store)
        case "]": stepContext(1, store: store)
        case "r": store.refresh(force: true)
        case "t": store.cycleThemePreset()
        case "i": store.toggleVisualMode()
        case "e":
            onClose?()
            _ = store.prepareSpecimenExport(year: store.viewingYear, month: store.viewingMonth)
            SpecimenWindowController.shared.present(store: store)
        default:
            return false
        }
        return true
    }

    private func selectTab(_ idx: Int, store: UsageStore) {
        let tabs: [DisplayTab] = store.hasPlanTabSurface ? Self.canonicalTabOrder : [.cost, .tokens, .time, .session]
        if idx < tabs.count { store.selectedTab = tabs[idx] }
    }

    private func stepContext(_ offset: Int, store: UsageStore) {
        if store.selectedTab == .time && store.timeRange == .year { store.navigateTimeYear(offset: offset) }
        else if [.cost, .tokens, .time].contains(store.selectedTab) { store.navigateMonth(offset: offset) }
    }
}

// MARK: - Live Header Session Subviews & In-App Update Strip

private struct LiveHeaderTagView: View {
    @ObservedObject var sessionStore: SessionStore
    let onTap: () -> Void
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme

    var body: some View {
        let topLevel = sessionStore.topLevelSessions
        let waiting = topLevel.filter(\.needsAttention).count
        let busy = topLevel.filter { $0.status == .busy }.count
        if waiting > 0 {
            DiamondTagBadge(text: String(format: loc("waitTagFmt"), waiting), color: theme.signalAmber, fontSize: 8.5, tracking: 0.4)
                .contentShape(Rectangle()).onTapGesture(perform: onTap)
        } else if busy > 0 {
            HStack(spacing: 3.5) {
                Circle().fill(theme.accent).frame(width: 4, height: 4)
                monoText(String(format: loc("runTagFmt"), busy), 8.5, weight: .medium, color: theme.accent).lineLimit(1)
            }
            .contentShape(Rectangle()).onTapGesture(perform: onTap)
        }
    }
}

private struct LiveHeaderCountView: View {
    @ObservedObject var sessionStore: SessionStore
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    var body: some View { monoText(String(format: loc("liveTagFmt"), sessionStore.liveCount), 9.5, weight: .semibold, color: theme.inkSecondary).lineLimit(1) }
}

struct UpdateBannerStrip: View {
    @ObservedObject var updateService: UpdateService
    @Environment(\.agyTheme) private var theme
    @Environment(\.localizer) private var loc
    @State private var hoverView = false
    @State private var hoverSkip = false

    var body: some View {
        switch updateService.state.bannerDisplay {
        case .none: EmptyView()
        case .available(let release):
            VStack(spacing: 0) {
                HairlineRule(showCrosshairs: false)
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Rectangle().fill(theme.accent).frame(width: 5, height: 5).rotationEffect(.degrees(45))
                        monoText(String(format: loc("updateBannerAvailableFmt"), release.version.displayTag), 9.5, weight: .semibold, color: theme.inkPrimary, tracking: 0.4).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    monoText(loc("updateBannerView"), 8.5, weight: .bold, color: hoverView ? theme.invertedInk : theme.accent, tracking: 0.5)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(hoverView ? theme.accent : theme.accent.opacity(theme.isDark ? 0.16 : 0.10))
                        .overlay(Rectangle().strokeBorder(theme.accent.opacity(hoverView ? 1.0 : 0.55), lineWidth: 0.75))
                        .contentShape(Rectangle()).pointingCursor("updateBanner.view") { hoverView = $0 }
                        .onTapGesture { updateService.openReleasePage() }
                        .accessibilityAddTraits(.isButton).accessibilityLabel(loc("updateBannerView"))
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(hoverSkip ? theme.inkPrimary : theme.inkSecondary)
                        .frame(width: 18, height: 18).background(hoverSkip ? theme.surfaceRaised : .clear)
                        .contentShape(Rectangle()).help(loc("updateBannerSkip"))
                        .pointingCursor("updateBanner.skip") { hoverSkip = $0 }
                        .onTapGesture {
                            PointingCursorCoordinator.shared.setPointing(false, token: "updateBanner.skip")
                            updateService.dismissAvailableUpdate()
                        }
                        .accessibilityAddTraits(.isButton).accessibilityLabel(loc("updateBannerSkip"))
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(theme.accent.opacity(theme.isDark ? 0.09 : 0.055))
                .overlay(alignment: .leading) { Rectangle().fill(theme.accent).frame(width: 2) }
            }
        case .checking:        transientRow(dot: theme.accent, text: loc("updateChecking"), color: theme.accent)
        case .upToDate(let v): transientRow(dot: theme.signalGreen, text: String(format: loc("updateUpToDateFmt"), v.displayTag), color: theme.inkSecondary)
        case .failed:          transientRow(dot: theme.signalAmber, text: loc("updateCheckFailed"), color: theme.signalAmber)
        }
    }

    private func transientRow(dot: Color, text: String, color: Color) -> some View {
        VStack(spacing: 0) {
            HairlineRule(showCrosshairs: false)
            HStack(spacing: 6) {
                Circle().fill(dot).frame(width: 4.5, height: 4.5)
                monoText(text, 9, weight: .semibold, color: color, tracking: 0.4).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(theme.surface.opacity(theme.isNotch ? 0.0 : 0.65))
        }
    }
}
