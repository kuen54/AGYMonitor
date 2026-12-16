import Cocoa
import Combine
import CoreServices
import Darwin
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var menuBarPanel: MenuBarPanel?
    private var menuBarHostingView: FirstMouseHostingView<MenuBarPanelRootView>?
    private var store = UsageStore()
    private var refreshTimer: Timer?
    private var cancellables: [AnyCancellable] = []

    private var brainWatcher = BrainWatcherLifecycleState()
    private let fsWatcher = FSWatcher()
    private var fsRefreshDebounce, wakeRefreshWork, idleCacheTrimWork: DispatchWorkItem?

    private let menuBarModel = MenuBarModel(text: "…")
    private var menuBarAnchor = MenuBarAnchorState(initialText: "…", initialWidth: 40, isMenuBarVisible: true)
    private var presentation = AppPresentationState()
    private var notchController: NotchController?
    private let hotKeyManager = GlobalHotKeyManager()

    private let popoverHostMetrics = PopoverHostMetrics()
    private var panelState = MenuBarPanelState()
    private var activePanelActivity: NSObjectProtocol?
    private var globalMouseMonitor: Any?
    private var panelDismissObservers: [NSObjectProtocol] = [], appObservers: [NSObjectProtocol] = []
    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    deinit { endMenuBarPanelActivity() }

    private struct PanelOpenContext {
        let hostDisplay: MenuBarDisplayDescriptor
        let anchorRect: ScreenRect
        let shouldHighlightButton: Bool
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        presentation = AppPresentationState(surface: store.displayMode == .notch ? .notch : .menubar, hotkeyEnabled: store.globalHotkeyEnabled)
        menuBarModel.isVisible = presentation.isMenuBarLogoActive

        statusItem = NSStatusBar.system.statusItem(withLength: CGFloat(menuBarAnchor.appliedWidth))
        statusItem.autosaveName = AGYLocator.appName
        statusItem.isVisible = presentation.isStatusItemVisible
        menuBarAnchor.setMenuBarVisible(presentation.isStatusItemVisible)
        store.onRefreshTriggered = { [weak self] in self?.dispatchBrainWatcher(.refreshTriggered(at: $0)) }

        if let button = statusItem.button {
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.action = #selector(handleStatusItemClick)
            button.target = self
            let hosting = PassthroughStatusHostingView(rootView: MenuBarContentView(
                sessionStore: store.sessionStore, model: menuBarModel, onWidth: { [weak self] in self?.updateMenuBarWidth($0) }
            ))
            hosting.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: button.leadingAnchor), hosting.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: button.topAnchor), hosting.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            ])
        }

        installObserversAndBindings()
        store.loadCacheForCurrentMonth()
        store.refresh()
        store.startSessionMonitoring()
        store.startUpdateChecking()
        store.startCloudSyncIfEnabled()
        dispatchBrainWatcher(.start(candidatePaths: candidateBrainWatchPaths(), now: Date()))
        scheduleIdleMemoryTrim(after: 4.0)
    }

    @discardableResult
    private func ensureMenuBarPanel() -> (MenuBarPanel, FirstMouseHostingView<MenuBarPanelRootView>) {
        if let panel = menuBarPanel, let hostingView = menuBarHostingView {
            return (panel, hostingView)
        }
        let hostingView = FirstMouseHostingView(rootView: MenuBarPanelRootView(
            hostMetrics: popoverHostMetrics, store: store, onQuit: { NSApplication.shared.terminate(nil) },
            onClose: { [weak self] in self?.closeMenuBarPanel(animated: true) }, onHeightChange: { [weak self] in self?.updateMenuBarPanelHeight($0) }
        ))
        hostingView.sizingOptions = []
        hostingView.autoresizingMask = [.width, .height]
        menuBarHostingView = hostingView

        let panel = MenuBarPanel(contentRect: NSRect(x: 0, y: 0, width: AGYTheme.panelWidth, height: CGFloat(panelState.measuredHeight)))
        panel.contentView = hostingView
        panel.onCancelOperation = { [weak self] in
            guard let self = self else { return }
            if !self.store.dismissActiveDrillDownIfNeeded() { self.dispatchPanel(.escapePressed) }
        }
        menuBarPanel = panel
        return (panel, hostingView)
    }

    private func scheduleIdleMemoryTrim(after delay: TimeInterval) {
        idleCacheTrimWork.schedule(after: delay) { [weak self] in
            guard let self = self, self.panelState.phase == .closed, !self.presentation.isPanelVisible else { return }
            self.idleCacheTrimWork = nil
            MainActor.assumeIsolated { TelemetryArtworkCache.shared.trim(to: 4) }
            self.store.trimIdleMemory()
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private var secondaryFocusResetWork: DispatchWorkItem?

    private func installObserversAndBindings() {
        store.sessionStore.onSecondaryFocusWillActivate = { [weak self] in
            guard let self = self else { return }
            self.secondaryFocusResetWork.cancelAndClear()
            self.dispatchPanel(.beginTransientSecondaryFocus)
            // R2 P1-1: Bounded safety ceiling so an interrupted external activation can never leak the exemption.
            self.secondaryFocusResetWork.schedule(after: 3.0) { [weak self] in
                self?.dispatchPanel(.endTransientSecondaryFocus)
            }
        }
        store.sessionStore.onSecondaryFocusDidFinish = { [weak self] didActivate in
            guard let self = self else { return }
            self.secondaryFocusResetWork.cancelAndClear()
            if !didActivate {
                self.dispatchPanel(.endTransientSecondaryFocus)
            } else {
                self.secondaryFocusResetWork.schedule(after: 0.45) { [weak self] in
                    self?.dispatchPanel(.endTransientSecondaryFocus)
                }
            }
        }
        let nc = NotificationCenter.default
        appObservers = [
            nc.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self = self, self.panelState.isVisibleOrOpening, NSApp.keyWindow == nil || NSApp.keyWindow === self.menuBarPanel else { return }
                self.dispatchPanel(.menuTrackingBegan)
            },
            nc.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.panelState.isMenuTrackingActive else { return }
                    self.dispatchPanel(.menuTrackingEnded)
                    guard self.panelState.isVisibleOrOpening, !self.panelState.isMenuTrackingActive,
                          NSApp.modalWindow == nil, !(self.menuBarPanel?.isKeyWindow ?? false) else { return }
                    if !NSApp.isActive || NSApp.keyWindow != nil { self.dispatchPanel(.appDeactivated) } else { self.menuBarPanel?.makeKey() }
                }
            },
            nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.reconcileMenuBarPanelForScreenChange() },
            nc.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in self?.store.handleCalendarDayChanged() },
        ]
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(onWake), name: NSWorkspace.didWakeNotification, object: nil)
        let fallbackID = AGYLocator.bundleIdentifier
        for id in Set([Bundle.main.bundleIdentifier ?? fallbackID, fallbackID]) {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(onShowRequest), name: NSNotification.Name("\(id).show"), object: nil)
        }

        let liveTPS = store.sessionStore.$liveTPS.map { $0.shouldShowInMenuBar ? LiveTPSTracker.formatCompactTPS($0.currentTPS) : nil }.removeDuplicates()
        let sessionSig = store.sessionStore.$sessions
            .map { sessions -> String in
                let top = SessionLogic.topLevelSessions(sessions)
                return "\(top.count)|\(top.contains { $0.status == .busy })|\(top.contains(where: \.needsAttention))"
            }
            .removeDuplicates().combineLatest(liveTPS)

        let planSig = Publishers.CombineLatest4(
            store.$dataSources.map { ($0.selectedPlanSource, $0.enabledSourcesMask) }.removeDuplicates { $0 == $1 },
            store.$sourceQuotaStates.removeDuplicates(),
            store.$subscriptionQuota.removeDuplicates(),
            store.$quotaClockRevision.removeDuplicates()
        )

        cancellables = [
            Publishers.CombineLatest4(store.$currentMonthData, store.$selectedTab, store.$language, planSig)
                .combineLatest(store.$today, store.$menuBarMetric, store.$timeTodaySeconds).combineLatest(sessionSig).receive(on: RunLoop.main)
                .sink { [weak self] _, pair in
                    guard let self = self else { return }
                    let published = self.menuBarAnchor.hasPublishedValue
                    guard self.store.canDisplayMenuBarValue(hasPreviouslyPublished: published) else { return }
                    let base = self.store.menuBarValue(hasPreviouslyPublished: published)
                    self.menuBarAnchor.updateValue(pair.1.map { "\(base) · \($0)" } ?? base)
                    if self.menuBarModel.text != self.menuBarAnchor.displayedText { self.menuBarModel.text = self.menuBarAnchor.displayedText }
                },
            store.sessionStore.$acousticSnapshot.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] snap in
                guard let self = self else { return }
                let enabled = self.store.craftPreferences.acousticChimesEnabled
                MainActor.assumeIsolated {
                    if let snap = snap { CraftEngine.shared.handleSessionTransition(waitingIds: snap.waitingIds, doneUnseenIds: snap.doneUnseenIds, hasCompletedInitialScan: true, enabled: enabled) }
                    else { CraftEngine.shared.resetAcousticBaseline() }
                }
            },
            store.$displayMode.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] in self?.dispatchPresentation(.displaySurfaceChanged($0 == .notch ? .notch : .menubar)) },
            store.$globalHotkeyEnabled.removeDuplicates().receive(on: RunLoop.main).sink { [weak self] in self?.dispatchPresentation(.hotkeyPreferenceChanged($0)) },
            store.$dataSources.map(\.enabledSourcesMask).removeDuplicates().dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
                guard let self = self else { return }
                self.dispatchBrainWatcher(.reconcileWatchPaths(candidatePaths: self.candidateBrainWatchPaths(), now: Date()))
            },
            Publishers.CombineLatest(
                store.$isPanelVisible.removeDuplicates(),
                store.$syncState.map(\.shouldAutoPromptMigration).removeDuplicates()
            )
            .receive(on: RunLoop.main)
            .sink { [weak self] visible, shouldPrompt in
                guard let self = self, visible, shouldPrompt else { return }
                self.presentHardwareMigrationAlertIfNeeded()
            },
        ]
    }

    private func presentHardwareMigrationAlertIfNeeded() {
        guard store.isPanelVisible, NSApp.modalWindow == nil,
              let migration = store.consumeAutoMigrationPromptIfNeeded() else { return }
        let loc = Localizer(language: store.language)
        let dismissPanel: () -> Void = { [weak self] in
            guard let self = self else { return }
            if self.panelState.isVisibleOrOpening {
                self.closeMenuBarPanel(animated: false)
            } else if self.presentation.surface == .notch, self.presentation.notchOpen {
                self.notchController?.toggle()
            }
        }
        CloudSyncAlertPresenter.presentHardwareMigration(
            migration: migration,
            store: store,
            loc: loc,
            dismissPanel: dismissPanel
        )
    }

    // MARK: - Presentation & Floating Panel

    private func dispatchPresentation(_ event: AppPresentationEvent) {
        for effect in AppPresentationMachine.reduce(&presentation, event: event) {
            switch effect {
            case .startNotchController:
                if notchController == nil {
                    let ctrl = NotchController(store: store, onQuit: { NSApplication.shared.terminate(nil) }) { [weak self] in self?.dispatchPresentation(.notchOpenChanged($0)) }
                    notchController = ctrl
                    ctrl.start()
                }
            case .stopNotchController:
                notchController?.stop()
                notchController = nil
            case .setStatusItemVisible(let v):
                menuBarAnchor.setMenuBarVisible(v)
                if v {
                    menuBarModel.text = menuBarAnchor.displayedText
                    statusItem.length = CGFloat(menuBarAnchor.appliedWidth)
                }
                statusItem.isVisible = v
            case .setMenuBarLogoActive(let a): if menuBarModel.isVisible != a { menuBarModel.isVisible = a }
            case .openPopover:                 if !panelState.isVisibleOrOpening || menuBarPanel?.isVisible != true { openMenuBarPanel(animated: true) }
            case .closePopover:                closeMenuBarPanel(animated: presentation.surface == .menubar)
            case .showStatusContextMenu:       showStatusContextMenu()
            case .revealNotch:                 notchController?.reveal()
            case .toggleNotch:                 notchController?.toggle()
            case .syncPanelVisibility(let visible):
                if visible { dispatchBrainWatcher(.reconcileWatchPaths(candidatePaths: candidateBrainWatchPaths(), now: Date())) }
                else { MainActor.assumeIsolated { PointingCursorCoordinator.shared.releaseAll() } }
                store.setSessionMonitorActive(visible)
            case .registerHotkey:
                if !hotKeyManager.register(onTrigger: { [weak self] in self?.dispatchPresentation(.globalHotkeyTriggered) }) { dispatchPresentation(.hotkeyRegistrationFailed) }
            case .unregisterHotkey:            hotKeyManager.unregister()
            }
        }
    }

    private func updateMenuBarWidth(_ w: CGFloat) {
        menuBarAnchor.updateMeasuredWidth(Double(w))
        guard presentation.isStatusItemVisible, !menuBarAnchor.isPopoverShown, !presentation.popoverOpen, !panelState.isVisibleOrOpening else { return }
        statusItem.length = CGFloat(menuBarAnchor.appliedWidth)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        dispatchPresentation(.reopenRequested)
        return false
    }

    @objc private func onShowRequest(_ note: Notification) { DispatchQueue.main.async { [weak self] in self?.dispatchPresentation(.reopenRequested) } }

    private func currentDisplayDescriptors() -> ([MenuBarDisplayDescriptor], [UInt32: NSScreen], UInt32?) {
        let mainId = NSScreen.main?.displayID, mouse = NSEvent.mouseLocation
        var descs: [MenuBarDisplayDescriptor] = [], byId: [UInt32: NSScreen] = [:], mouseId: UInt32?
        for s in NSScreen.screens {
            guard let id = s.displayID else { continue }
            byId[id] = s
            if NSMouseInRect(mouse, s.frame, false) { mouseId = id }
            descs.append(MenuBarDisplayDescriptor(
                displayId: id, frame: ScreenRect(nsRect: s.frame), visibleFrame: ScreenRect(nsRect: s.visibleFrame),
                auxiliaryTopLeftArea: s.auxiliaryTopLeftArea.map(ScreenRect.init(nsRect:)),
                auxiliaryTopRightArea: s.auxiliaryTopRightArea.map(ScreenRect.init(nsRect:)),
                safeAreaTop: Double(s.safeAreaInsets.top), isBuiltin: s.isBuiltin, isMain: id == mainId,
                isFullscreen: s.displayUUID.map(FullscreenDetector.shared.isFullscreen(displayUUID:)) ?? false
            ))
        }
        return (descs, byId, mouseId)
    }

    private func statusItemAnchorSnapshot() -> StatusItemAnchorSnapshot {
        guard let b = statusItem.button, let w = b.window else {
            return StatusItemAnchorSnapshot(statusItemVisible: statusItem.isVisible, hasWindow: false, windowVisible: false, windowAlpha: 0, buttonScreenRect: nil, windowScreenDisplayId: nil)
        }
        return StatusItemAnchorSnapshot(
            statusItemVisible: statusItem.isVisible, hasWindow: true, windowVisible: w.isVisible,
            windowAlpha: Double(w.alphaValue), buttonScreenRect: ScreenRect(nsRect: w.convertToScreen(b.convert(b.bounds, to: nil))),
            windowScreenDisplayId: w.screen?.displayID
        )
    }

    private func placePanel(anchor: ScreenRect, host: MenuBarDisplayDescriptor) {
        guard let panel = menuBarPanel else { return }
        panel.setFrame(MenuBarAnchorResolver.panelFrame(anchorRect: anchor, hostDisplay: host, panelWidth: Double(AGYTheme.panelWidth), panelHeight: panelState.measuredHeight).nsRect, display: true, animate: false)
        panel.invalidateShadow()
    }

    private func fadePanel(to alpha: CGFloat, duration: TimeInterval, timing: CAMediaTimingFunctionName, onDone: @escaping () -> Void) {
        guard let panel = menuBarPanel else { DispatchQueue.main.async(execute: onDone); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(name: timing)
            panel.animator().alphaValue = alpha
        }, completionHandler: { DispatchQueue.main.async(execute: onDone) })
    }

    private func orderOutPanelImmediate() {
        menuBarPanel?.orderOut(nil)
        menuBarPanel?.alphaValue = 1
    }

    private func syncMenuBarPanelActivity() {
        if panelState.isVisibleOrOpening {
            if activePanelActivity == nil {
                activePanelActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                    reason: "AGYMonitor MenuBar panel active"
                )
            }
        } else if panelState.phase == .closed {
            endMenuBarPanelActivity()
        }
    }

    private func endMenuBarPanelActivity() {
        if let token = activePanelActivity {
            ProcessInfo.processInfo.endActivity(token)
            activePanelActivity = nil
        }
    }

    private func dispatchPanel(_ event: MenuBarPanelEvent, openContext: PanelOpenContext? = nil) {
        let prevPhase = panelState.phase
        let effects = MenuBarPanelMachine.reduce(&panelState, event: event)
        syncMenuBarPanelActivity()
        if panelState.isVisibleOrOpening { idleCacheTrimWork.cancelAndClear() }
        else if prevPhase != .closed && panelState.phase == .closed {
            if case .terminate = event { idleCacheTrimWork.cancelAndClear() }
            else { scheduleIdleMemoryTrim(after: 15.0) }
        }

        for effect in effects {
            switch effect {
            case .presentPanel(let animated, let token):
                let (panel, _) = ensureMenuBarPanel()
                if let ctx = openContext {
                    placePanel(anchor: ctx.anchorRect, host: ctx.hostDisplay)
                    statusItem.button?.highlight(ctx.shouldHighlightButton)
                }
                if animated && !reduceMotion {
                    panel.alphaValue = 0
                    panel.makeKeyAndOrderFront(nil)
                    fadePanel(to: 1, duration: 0.12, timing: .easeOut) { [weak self] in self?.dispatchPanel(.openAnimationFinished(token: token)) }
                } else {
                    panel.alphaValue = 1
                    panel.makeKeyAndOrderFront(nil)
                    if case .opening = panelState.phase { dispatchPanel(.openAnimationFinished(token: token)) }
                }
            case .dismissPanel(let animated, let token):
                statusItem.button?.highlight(false)
                if animated && menuBarPanel?.isVisible == true && !reduceMotion {
                    fadePanel(to: 0, duration: 0.10, timing: .easeIn) { [weak self] in self?.dispatchPanel(.closeAnimationFinished(token: token)) }
                } else {
                    orderOutPanelImmediate()
                    if case .closing = panelState.phase { dispatchPanel(.closeAnimationFinished(token: token)) }
                }
            case .orderOutPanel: orderOutPanelImmediate()
            case .attachDismissMonitors:
                let tok = panelState.animationTokenCounter
                DispatchQueue.main.async { [weak self] in
                    if let self = self, self.panelState.animationTokenCounter == tok, self.panelState.isVisibleOrOpening { self.attachPanelDismissMonitors() }
                }
            case .detachDismissMonitors:    detachPanelDismissMonitors()
            case .updatePanelHeight(let h): applyPanelHeightSync(h)
            case .syncAppPresentationShown:
                dispatchPresentation(.popoverShown)
                store.refresh()
            case .syncAppPresentationClosed:
                statusItem.button?.highlight(false)
                menuBarAnchor.popoverClosed()
                menuBarModel.text = menuBarAnchor.displayedText
                if presentation.isStatusItemVisible { statusItem.length = CGFloat(menuBarAnchor.appliedWidth) }
                if presentation.popoverOpen { dispatchPresentation(.popoverClosed) }
            }
        }
    }

    private func openMenuBarPanel(animated: Bool) {
        let (descs, byId, mouseId) = currentDisplayDescriptors()
        let mode = PopoverAnchorSessionMode(decision: MenuBarAnchorResolver.resolve(snapshot: statusItemAnchorSnapshot(), displays: descs, mouseDisplayId: mouseId, panelWidth: Double(AGYTheme.panelWidth)))
        guard mode != .none, let hostId = mode.displayId, let anchorRect = mode.anchorRect, let host = descs.first(where: { $0.displayId == hostId }) else { return }
        let (_, hostingView) = ensureMenuBarPanel()
        popoverHostMetrics.screenVisibleHeight = byId[hostId]?.visibleFrame.height ?? CGFloat(host.visibleFrame.height)
        menuBarAnchor.popoverOpened()
        hostingView.layoutSubtreeIfNeeded()
        dispatchPanel(
            .openRequested(anchorMode: mode, height: ceil(Double(hostingView.fittingSize.height)), animated: animated && !reduceMotion),
            openContext: PanelOpenContext(hostDisplay: host, anchorRect: anchorRect, shouldHighlightButton: !mode.isFallback)
        )
    }

    private func closeMenuBarPanel(animated: Bool) {
        if panelState.phase == .closed {
            statusItem.button?.highlight(false)
            if menuBarPanel?.isVisible == true { orderOutPanelImmediate() }
            if presentation.popoverOpen { dispatchPresentation(.popoverClosed) }
            return
        }
        dispatchPanel(.closeRequested(animated: animated && !reduceMotion, suppressStatusItemClickUntil: nil))
    }

    private func applyPanelHeightSync(_ height: Double) {
        guard panelState.isVisibleOrOpening, let panel = menuBarPanel, panel.isVisible else { return }
        let host = panelState.anchorMode.displayId.flatMap { id in currentDisplayDescriptors().0.first { $0.displayId == id } }
        panel.setFrame(MenuBarAnchorResolver.resizedPanelFrame(currentFrame: ScreenRect(nsRect: panel.frame), newHeight: height, hostDisplay: host).nsRect, display: true, animate: false)
        panel.invalidateShadow()
    }

    private func updateMenuBarPanelHeight(_ rawHeight: CGFloat) {
        let prev = panelState.measuredHeight
        dispatchPanel(.heightMeasured(Double(rawHeight)))
        if abs(prev - panelState.measuredHeight) <= 0.5, panelState.isVisibleOrOpening, let panel = menuBarPanel, panel.isVisible,
           abs(Double(panel.frame.height) - panelState.measuredHeight) > 0.5 { applyPanelHeightSync(panelState.measuredHeight) }
    }

    private func reconcileMenuBarPanelForScreenChange() {
        guard panelState.isVisibleOrOpening, menuBarPanel?.isVisible == true else { return }
        let (descs, byId, _) = currentDisplayDescriptors()
        guard let hostId = panelState.anchorMode.displayId, let host = descs.first(where: { $0.displayId == hostId }) else {
            closeMenuBarPanel(animated: false)
            return
        }
        popoverHostMetrics.screenVisibleHeight = byId[hostId]?.visibleFrame.height ?? CGFloat(host.visibleFrame.height)
        if let anchor = panelState.anchorMode.anchorRect { placePanel(anchor: anchor, host: host) }
    }

    private func attachPanelDismissMonitors() {
        detachPanelDismissMonitors()
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            if let self = self, self.panelState.isVisibleOrOpening, NSApp.modalWindow == nil { self.dispatchPanel(.outsideClick) }
        }
        panelDismissObservers = [
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: menuBarPanel, queue: .main) { [weak self] _ in
                guard let self = self, self.panelState.isVisibleOrOpening, !self.panelState.isMenuTrackingActive, NSApp.modalWindow == nil else { return }
                let m = NSEvent.mouseLocation
                if NSApp.currentEvent?.type == .leftMouseDown,
                   self.statusItemAnchorSnapshot().buttonScreenRect?.contains(x: Double(m.x), y: Double(m.y)) == true {
                    self.dispatchPanel(.closeRequested(animated: !self.reduceMotion, suppressStatusItemClickUntil: Date().addingTimeInterval(0.35)))
                    return
                }
                self.dispatchPanel(.appDeactivated)
            },
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                if self?.panelState.isVisibleOrOpening == true { self?.closeMenuBarPanel(animated: false) }
            },
        ]
    }

    private func detachPanelDismissMonitors() {
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        globalMouseMonitor = nil
        for tok in panelDismissObservers {
            NotificationCenter.default.removeObserver(tok)
            NSWorkspace.shared.notificationCenter.removeObserver(tok)
        }
        panelDismissObservers.removeAll()
    }

    // MARK: - Brain FSEvents Watcher & Lifecycle

    private func candidateBrainWatchPaths() -> [String] {
        let home = NSHomeDirectory()
        var paths = AGYLocator.brainDirs(home: home).compactMap { brain -> String? in
            if AppFS.isDir(brain) { return brain }
            let surf = (brain as NSString).deletingLastPathComponent
            return AppFS.isDir(surf) ? surf : nil
        }
        if paths.isEmpty, AppFS.isDir(AGYLocator.geminiRoot(home: home)) { paths.append(AGYLocator.geminiRoot(home: home)) }
        if store.dataSources.isEnabled(.codex) {
            let envCodex = ProcessInfo.processInfo.environment["CODEX_HOME"]
            let sessDir = AGYLocator.codexSessionsDir(home: home, envCodexHome: envCodex)
            let archDir = AGYLocator.codexArchivedSessionsDir(home: home, envCodexHome: envCodex)
            let codexRoot = AGYLocator.codexRoot(home: home, envCodexHome: envCodex)
            if AppFS.isDir(sessDir) { paths.append(sessDir) }
            else if AppFS.isDir(codexRoot) { paths.append(codexRoot) }
            if AppFS.isDir(archDir) { paths.append(archDir) }
        }
        if store.dataSources.isEnabled(.claudeCode) {
            let envClaude = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            let projDir = AGYLocator.claudeProjectsDir(home: home, envConfigDir: envClaude)
            let claudeRoot = AGYLocator.claudeRoot(home: home, envConfigDir: envClaude)
            if AppFS.isDir(projDir) { paths.append(projDir) }
            else if AppFS.isDir(claudeRoot) { paths.append(claudeRoot) }
        }
        return Array(Set(paths)).sorted()
    }

    private func dispatchBrainWatcher(_ event: BrainWatcherLifecycleEvent) {
        for effect in BrainWatcherLifecycleMachine.reduce(&brainWatcher, event: event) {
            switch effect {
            case .startPeriodicTimer:
                refreshTimer?.invalidate()
                refreshTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
                    if let self = self { self.dispatchBrainWatcher(.periodicTimerFired(candidatePaths: self.candidateBrainWatchPaths(), now: Date())) }
                }
            case .stopPeriodicTimer:
                refreshTimer?.invalidate()
                refreshTimer = nil
            case .startFSWatcher(let paths):
                let ok = fsWatcher.start(paths: paths, latency: 5.0, flags: FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone), queue: .main) { [weak self] in
                    self?.dispatchBrainWatcher(.fsEventReceived(now: Date()))
                }
                if !ok && !paths.isEmpty { NSLog("AGYMonitor: FSEventStreamStart failed; falling back to timer-only refresh") }
                dispatchBrainWatcher(.fsWatcherResult(watchedPaths: ok ? paths : [], at: Date()))
            case .stopFSWatcher: fsWatcher.stop()
            case .scheduleDebounce(let gen, let delay):
                fsRefreshDebounce.schedule(after: delay) { [weak self] in self?.dispatchBrainWatcher(.debounceFired(generation: gen)) }
            case .cancelDebounce: fsRefreshDebounce.cancelAndClear()
            case .scheduleWakeRefresh(let gen, let delay):
                wakeRefreshWork.schedule(after: delay) { [weak self] in
                    if let self = self { self.dispatchBrainWatcher(.wakeTimerFired(generation: gen, candidatePaths: self.candidateBrainWatchPaths(), now: Date())) }
                }
            case .cancelWakeRefresh: wakeRefreshWork.cancelAndClear()
            case .triggerRefresh:    store.refresh()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        secondaryFocusResetWork.cancelAndClear()
        idleCacheTrimWork.cancelAndClear()
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()
        dispatchPanel(.terminate)
        endMenuBarPanelActivity()
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }
        appObservers.removeAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        dispatchPresentation(.appWillTerminate)
        dispatchBrainWatcher(.terminate)
        store.stopCloudSync()
        store.stopUpdateChecking()
        store.stopSessionMonitoring()
        MainActor.assumeIsolated { CraftEngine.shared.shutdown() }
    }

    @objc private func onWake(_ note: Notification) {
        dispatchBrainWatcher(.wakeReceived)
        store.handleSystemWakeForUpdates()
        store.handleSystemWakeForCloudSync()
        store.handleSystemWakeForQuota()
    }

    @objc private func handleStatusItemClick() {
        let ev = NSApp.currentEvent
        let isRight = ev?.type == .rightMouseUp || (ev?.type == .leftMouseUp && ev?.modifierFlags.contains(.control) == true)
        if !isRight, panelState.consumeSuppressedStatusItemClick(at: Date()) { return }
        dispatchPresentation(isRight ? .statusItemRightClicked : .statusItemLeftClicked)
    }

    // MARK: - Right-Click Context Menu

    private func showStatusContextMenu() {
        let (descs, _, mouseId) = currentDisplayDescriptors()
        let decision = MenuBarAnchorResolver.resolve(snapshot: statusItemAnchorSnapshot(), displays: descs, mouseDisplayId: mouseId, panelWidth: Double(AGYTheme.panelWidth))
        guard decision != .unavailable else { return }

        let loc = Localizer(language: store.language), menu = NSMenu()
        @discardableResult
        func addItem(to target: NSMenu = menu, _ title: String, key: String = "", on: Bool = false, enabled: Bool = true, action: (() -> Void)? = nil) -> NSMenuItem {
            let active = enabled && action != nil
            let m = NSMenuItem(title: title, action: active ? #selector(MenuActionTarget.invoke(_:)) : nil, keyEquivalent: key)
            m.target = active ? MenuActionTarget.shared : nil
            m.representedObject = action
            m.state = on ? .on : .off
            m.isEnabled = enabled
            target.addItem(m)
            return m
        }
        func addSub<T: CaseIterable & Equatable>(_ title: String, current: T, label: (T) -> String, pick: @escaping (T) -> Void) {
            let parent = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sub = NSMenu()
            for opt in T.allCases { addItem(to: sub, label(opt), on: opt == current) { pick(opt) } }
            parent.submenu = sub
            menu.addItem(parent)
        }

        let liveSnap = store.sessionStore.liveSnapshot
        let waiting = liveSnap.topLevelSessions.filter(\.needsAttention)
        if !waiting.isEmpty {
            for s in waiting {
                let title = liveSnap.titlesByKey[s.sessionKey] ?? liveSnap.labels[s.cwd] ?? SessionLogic.basename(s.cwd)
                addItem("▲ \(String(format: loc("jumpWaitingPrefix"), title))") { [weak self] in
                    self?.store.sessionStore.jump(sessionKey: s.sessionKey)
                }
            }
            menu.addItem(.separator())
        }
        addItem(loc("displayModeHeader"), enabled: false)
        for mode in DisplayMode.allCases { addItem(mode.label(loc), on: store.displayMode == mode) { [weak self] in self?.store.setDisplayMode(mode) } }
        menu.addItem(.separator())
        addSub(loc("themeHeader"), current: store.themePreset, label: { $0.label(loc) }) { [weak self] in self?.store.setThemePreset($0) }
        addSub(loc("visualModeHeader"), current: store.visualMode, label: { $0.label(loc) }) { [weak self] in self?.store.setVisualMode($0) }
        addSub(loc("metricHeader"), current: store.menuBarMetric, label: { $0.label(loc) }) { [weak self] in self?.store.setMenuBarMetric($0) }
        menu.addItem(.separator())
        addItem(loc("menuExportSpecimen"), key: "e") { [weak self] in
            if let s = self?.store { MainActor.assumeIsolated { SpecimenWindowController.shared.present(store: s) } }
        }.keyEquivalentModifierMask = [.command]
        menu.addItem(.separator())
        addItem(loc("hotkeyToggle"), on: store.globalHotkeyEnabled) { [weak self] in
            if let s = self?.store { s.setGlobalHotkeyEnabled(!s.globalHotkeyEnabled) }
        }
        if let avail = store.updateService.state.availableUpdate {
            addItem(String(format: loc("updateMenuAvailableFmt"), avail.version.displayTag)) { [weak self] in self?.store.updateService.openReleasePage() }
        }
        let checking = store.updateService.state.isManualChecking
        addItem(loc(checking ? "updateMenuChecking" : "updateMenuCheck"), enabled: !checking) { [weak self] in
            self?.dispatchPresentation(.reopenRequested)
            self?.store.checkForUpdatesManually()
        }
        addItem(loc("refresh")) { [weak self] in self?.store.refresh(force: true) }
        addItem(loc("quit")) { NSApplication.shared.terminate(nil) }

        switch decision {
        case .statusItem: if let b = statusItem.button { menu.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b) }
        case .fallbackMenuBar(_, let r, _): menu.popUp(positioning: nil, at: NSPoint(x: r.midX, y: r.minY), in: nil)
        case .unavailable: break
        }
    }
}

// MARK: - Popover Host Metrics, MenuBarPanel & Status Item Views

private extension ScreenRect {
    init(nsRect: NSRect) { self.init(x: Double(nsRect.origin.x), y: Double(nsRect.origin.y), width: Double(nsRect.size.width), height: Double(nsRect.size.height)) }
    var nsRect: NSRect { NSRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height)) }
}

private final class MenuBarPanel: FloatingOverlayPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        hidesOnDeactivate = false
        hasShadow = true
        animationBehavior = .none
        level = .statusBar
        collectionBehavior = [.transient, .ignoresCycle, .canJoinAllSpaces, .fullScreenAuxiliary]
    }
    override var canBecomeKey: Bool { true }
}

final class PopoverHostMetrics: ObservableObject { @Published var screenVisibleHeight: CGFloat? }

private struct MenuBarPanelRootView: View {
    @ObservedObject var hostMetrics: PopoverHostMetrics
    @ObservedObject var store: UsageStore
    let onQuit, onClose: () -> Void
    let onHeightChange: (CGFloat) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = AGYTheme(preset: store.themePreset, colorScheme: colorScheme, isNotch: false).isDark
        PopoverView(store: store, onQuit: onQuit, onClose: onClose)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(dark ? .white.opacity(0.14) : .black.opacity(0.12), lineWidth: 1))
            .background(GeometryReader { geo in Color.clear.onAppear { onHeightChange(geo.size.height) }.onChange(of: geo.size.height) { onHeightChange($0) } })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.popoverHostScreenHeight, hostMetrics.screenVisibleHeight)
    }
}

final class MenuBarModel: ObservableObject {
    @Published var text: String
    @Published var isVisible: Bool
    init(text: String, isVisible: Bool = true) {
        self.text = text
        self.isVisible = isVisible
    }
}

private struct MenuBarWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let n = nextValue()
        if n > 0 { value = n }
    }
}

struct MenuBarContentView: View {
    @ObservedObject var sessionStore: SessionStore
    @ObservedObject var model: MenuBarModel
    var onWidth: (CGFloat) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var body: some View {
        let brand = colorScheme == .dark ? Color(red: 0x4F / 255.0, green: 0x7C / 255.0, blue: 1.0) : Color(red: 0x26 / 255.0, green: 0x48 / 255.0, blue: 1.0)
        HStack(spacing: 5) {
            SessionAwareLogo(sessionStore: sessionStore, size: 15, color: brand, dotSize: 5, isActive: model.isVisible)
            Text(model.text).font(.system(size: 12, weight: .medium, design: .monospaced)).monospacedDigit()
                .foregroundColor(sessionStore.anyWaiting ? .agyStatusWaiting : .primary).fixedSize()
        }
        .environment(\.telemetryReduceMotion, reduceMotion)
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        .padding(.horizontal, 6).fixedSize()
        .background(GeometryReader { geo in Color.clear.preference(key: MenuBarWidthKey.self, value: geo.size.width) })
        .onPreferenceChange(MenuBarWidthKey.self) { onWidth($0) }
    }
}

final class PassthroughStatusHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
