import AppKit
import Combine
import QuartzCore
import SwiftUI

extension NSScreen {
    var hasNotch: Bool { safeAreaInsets.top > 0 && auxiliaryTopLeftArea != nil && auxiliaryTopRightArea != nil }
    var menubarHeight: CGFloat { frame.maxY - visibleFrame.maxY }
    var isBuiltin: Bool { displayID.map { CGDisplayIsBuiltin($0) != 0 } ?? false }

    var notchSize: CGSize? {
        guard safeAreaInsets.top > 0, let l = auxiliaryTopLeftArea?.width, let r = auxiliaryTopRightArea?.width else { return nil }
        return CGSize(width: frame.width - l - r, height: safeAreaInsets.top)
    }

    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }

    var displayUUID: String? {
        displayID.flatMap { CGDisplayCreateUUIDFromDisplayID($0)?.takeRetainedValue() }.map { CFUUIDCreateString(nil, $0) as String }
    }
}

struct NotchScreen {
    let screen: NSScreen
    let isSynthetic: Bool
    let closedNotchSize: CGSize
}

final class NotchPanel: FloatingOverlayPanel {
    var isInteractive = false
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow], backing: .buffered, defer: false)
        hasShadow = false
        appearance = NSAppearance(named: .darkAqua)
        level = .screenSaver
        collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces, .ignoresCycle]
    }
    override var canBecomeKey: Bool { isInteractive }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content>, NotchMaskHostView {
    private var managesNotchMask = false
    var notchMaskLayer: CAShapeLayer? {
        didSet {
            if notchMaskLayer != nil { managesNotchMask = true }
            syncNotchMaskAttachment(previousMask: oldValue)
            if notchMaskLayer == nil { managesNotchMask = false }
        }
    }
    var onNotchHostLayout: ((_ bounds: CGRect, _ isGeometryFlipped: Bool, _ scale: CGFloat) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        guard managesNotchMask else { return }
        syncNotchMaskAttachment(previousMask: nil)
        notifyNotchHostLayout()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard managesNotchMask else { return }
        syncNotchMaskAttachment(previousMask: nil)
        notifyNotchHostLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard managesNotchMask else { return }
        notifyNotchHostLayout()
    }

    func syncNotchMaskAttachment() {
        syncNotchMaskAttachment(previousMask: nil)
    }

    private func syncNotchMaskAttachment(previousMask: CAShapeLayer?) {
        guard let root = layer else { return }
        if let mask = notchMaskLayer {
            if root.mask !== mask {
                caWithoutActions { root.mask = mask }
            }
        } else if let prev = previousMask, root.mask === prev {
            caWithoutActions { root.mask = nil }
        }
    }

    private func notifyNotchHostLayout() {
        guard let onNotchHostLayout else { return }
        let flipped = layer?.isGeometryFlipped ?? isFlipped
        let scale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        onNotchHostLayout(bounds, flipped, scale)
    }
}

struct NotchHitRects {
    let screenFrame: NSRect
    let hoverRect: NSRect
    let contentRect: NSRect
    let revealEdgeRect: NSRect
    let revealBandRect: NSRect
    let closedWingRect: NSRect
}

final class NotchInstance {
    let displayId: CGDirectDisplayID
    let vm = NotchViewModel()
    let panel: NotchPanel
    var screen: NotchScreen
    var backingMode: NotchPanelBackingMode
    var cachedHitRects: NotchHitRects?
    var openWork, closeWork, shrinkWork: DispatchWorkItem?

    init(displayId: CGDirectDisplayID, panel: NotchPanel, screen: NotchScreen, backingMode: NotchPanelBackingMode) {
        self.displayId = displayId
        self.panel = panel
        self.screen = screen
        self.backingMode = backingMode
    }
}

final class NotchController: NSObject {
    private let store: UsageStore
    private let onQuit: () -> Void
    private let onOpenStateChanged: ((Bool) -> Void)?
    private let maxWindowSize = CGSize(width: 600, height: CGFloat(PanelHeightBudget.notchMaxWindowHeight))
    private let syntheticWidth: CGFloat = 200, hoverShoulder: CGFloat = 84, revealEdge: CGFloat = 8

    private var coordinator = NotchCoordinatorState()
    private var instances: [CGDirectDisplayID: NotchInstance] = [:]
    private var globalMonitor, localMonitor: Any?
    private var rebuildWork, idleCacheTrimWork, wingTimer: DispatchWorkItem?
    private var wingState = NotchLiveWingState()
    private var sessionWingObserver: AnyCancellable?
    private var activePanelActivity: NSObjectProtocol?

    init(store: UsageStore, onQuit: @escaping () -> Void, onOpenStateChanged: ((Bool) -> Void)? = nil) {
        self.store = store
        self.onQuit = onQuit
        self.onOpenStateChanged = onOpenStateChanged
        super.init()
    }

    deinit {
        stop()
        endPanelActivity()
    }

    func start() {
        guard NotchCoordinatorMachine.start(&coordinator) else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(self, selector: #selector(screenParametersChanged), name: NSWorkspace.didWakeNotification, object: nil)
        ws.addObserver(self, selector: #selector(activeSpaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        installMouseMonitor()
        installSessionWingObserver()
        reconcileScreens()
    }

    func stop() {
        let removedIds = NotchCoordinatorMachine.stop(&coordinator)
        endPanelActivity()
        guard !removedIds.isEmpty || !instances.isEmpty || globalMonitor != nil || localMonitor != nil else { return }
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        rebuildWork.cancelAndClear()
        idleCacheTrimWork.cancelAndClear()
        wingTimer.cancelAndClear()
        wingState = NotchLiveWingState()
        sessionWingObserver?.cancel()
        sessionWingObserver = nil
        removeMouseMonitor()
        instances.values.forEach(teardownInstance)
        instances.removeAll()
        syncSessionMonitorActive()
    }

    @objc private func screenParametersChanged() {
        for inst in instances.values { inst.cachedHitRects = nil }
        guard let gen = NotchCoordinatorMachine.scheduleRebuild(&coordinator) else { return }
        rebuildWork.schedule(after: NotchTiming.rebuildDebounce) { [weak self] in
            if let self = self, NotchCoordinatorMachine.isCurrentRebuild(self.coordinator, generation: gen) { self.reconcileScreens() }
        }
    }

    @objc private func activeSpaceChanged() {
        guard coordinator.isStarted else { return }
        let mouse = NSEvent.mouseLocation
        for inst in instances.values {
            let isFS = inst.screen.screen.displayUUID.map(FullscreenDetector.shared.isFullscreen(displayUUID:)) ?? false
            dispatch(inst, event: .fullscreenChanged(isFS), pointer: pointerSample(for: inst, mouse: mouse))
        }
    }

    private func syncScreenMetrics(_ inst: NotchInstance, _ ns: NotchScreen) {
        inst.screen = ns
        inst.cachedHitRects = nil
        if inst.vm.closedNotchSize != ns.closedNotchSize { inst.vm.closedNotchSize = ns.closedNotchSize }
        if inst.vm.isSynthetic != ns.isSynthetic { inst.vm.isSynthetic = ns.isSynthetic }
        let maxH = expandedPanelFrame(for: ns).height
        if inst.vm.screenVisibleHeight != maxH { inst.vm.screenVisibleHeight = maxH }
    }

    private func reconcileScreens() {
        guard coordinator.isStarted else { return }
        let wasAnyOpen = coordinator.anyOpen, mainId = NSScreen.main?.displayID
        var byId: [CGDirectDisplayID: NotchScreen] = [:], descriptors: [NotchDisplayDescriptor] = []
        for s in NSScreen.screens {
            guard let id = s.displayID else { continue }
            let ns = (s.hasNotch ? s.notchSize : nil).map { NotchScreen(screen: s, isSynthetic: false, closedNotchSize: $0) }
                ?? NotchScreen(screen: s, isSynthetic: true, closedNotchSize: CGSize(width: syntheticWidth, height: max(24, s.menubarHeight)))
            byId[id] = ns
            descriptors.append(NotchDisplayDescriptor(displayId: id, isBuiltin: s.isBuiltin, isMain: id == mainId, isFullscreen: s.displayUUID.map(FullscreenDetector.shared.isFullscreen(displayUUID:)) ?? false))
        }

        let plan = NotchCoordinatorMachine.reconcileScreens(&coordinator, descriptors: descriptors)
        for id in plan.removed { if let inst = instances.removeValue(forKey: id) { teardownInstance(inst) } }

        let mouse = NSEvent.mouseLocation
        for id in plan.kept {
            guard let inst = instances[id], let ns = byId[id] else { continue }
            syncScreenMetrics(inst, ns)
            let cur = coordinator.displays[id], isOpen = cur?.isOpen == true
            if isOpen { inst.shrinkWork.cancelAndClear() }
            ensureBacking(isOpen ? .expanded : inst.backingMode, for: inst, display: true)
            NotchCoordinatorMachine.invalidatePointerSample(&coordinator, displayId: id)
            if let effects = plan.keptEffects[id], !effects.isEmpty {
                if let cur = cur, inst.vm.isOpen != cur.isOpen {
                    inst.vm.isOpen = cur.isOpen
                    if !cur.isOpen { schedulePanelShrink(inst) }
                }
                applyEffects(effects, to: inst, pointer: pointerSample(for: inst, mouse: mouse), mouse: mouse)
            }
        }
        for desc in plan.added { if let ns = byId[desc.displayId] { instances[desc.displayId] = createInstance(displayId: desc.displayId, ns: ns) } }
        if coordinator.anyOpen { idleCacheTrimWork.cancelAndClear() } else if wasAnyOpen { scheduleIdleCacheTrim() }
        syncSessionMonitorActive()
        applyPanelState()
    }

    private func createInstance(displayId: CGDirectDisplayID, ns: NotchScreen) -> NotchInstance {
        let isOpen = coordinator.displays[displayId]?.isOpen ?? false
        let mode: NotchPanelBackingMode = isOpen ? .expanded : .compact
        let hasWing = (wingState.activePresentation != nil || wingState.activeWing != nil)
        let frame = mode == .expanded ? expandedPanelFrame(for: ns) : compactPanelFrame(for: ns, hasActiveWing: hasWing)
        let panel = NotchPanel(contentRect: frame)
        let inst = NotchInstance(displayId: displayId, panel: panel, screen: ns, backingMode: mode)
        syncScreenMetrics(inst, ns)
        inst.vm.isOpen = isOpen
        inst.vm.activeWing = wingState.activeWing
        inst.vm.activePresentation = wingState.activePresentation
        inst.vm.waitingToolName = wingState.activePresentation?.toolTag
        inst.vm.onAcquireModalLock = { [weak self, weak inst] lock in if let i = inst { self?.dispatch(i, event: .modalLockAcquired(lock)) } }
        inst.vm.onReleaseModalLock = { [weak self, weak inst] lock in
            guard let self = self, let i = inst else { return }
            let s = self.pointerSample(for: i)
            self.dispatch(i, event: .modalLockReleased(lock, pointer: s), pointer: s)
        }
        inst.vm.onTapWingPresentation = { [weak self, weak inst] presentation in
            guard let self = self, let i = inst else { return }
            self.handleTapWingPresentation(presentation, on: i)
        }
        inst.vm.onTapWing = { [weak self] in self?.handleTapWing(sessionId: $0) }
        inst.vm.onRequestClose = { [weak self, weak inst] in if let i = inst { self?.dispatch(i, event: .explicitClose) } }
        panel.onCancelOperation = { [weak self, weak inst] in
            guard let self = self, let i = inst else { return }
            if !self.store.dismissActiveDrillDownIfNeeded() { self.dispatch(i, event: .escapePressed) }
        }
        inst.vm.onGeometryChanged = { [weak self, weak inst] in
            guard let self = self, let i = inst else { return }
            i.cachedHitRects = nil
            self.syncCompactFrameIfNeeded(for: i)
            NotchCoordinatorMachine.invalidatePointerSample(&self.coordinator, displayId: i.displayId)
            self.applyPanelState()
        }

        let host = FirstMouseHostingView(rootView: NotchRootView(store: store, sessionStore: store.sessionStore, vm: inst.vm, onQuit: onQuit))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = true
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setFrame(frame, display: true)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        FullscreenSpace.shared.add(panel)
        return inst
    }

    private func teardownInstance(_ inst: NotchInstance) {
        inst.vm.onGeometryChanged = nil
        inst.vm.onAcquireModalLock = nil
        inst.vm.onReleaseModalLock = nil
        inst.vm.onTapWingPresentation = nil
        inst.vm.onTapWing = nil
        inst.vm.onRequestClose = nil
        inst.panel.onCancelOperation = nil
        inst.vm.isOpen = false
        inst.vm.isPanelShown = false
        inst.openWork.cancelAndClear()
        inst.closeWork.cancelAndClear()
        inst.shrinkWork.cancelAndClear()
        FullscreenSpace.shared.remove(inst.panel)
        inst.panel.contentView = nil
        inst.panel.orderOut(nil)
        inst.panel.close()
    }

    // MARK: Geometry & Panel Backing

    private func expandedPanelFrame(for ns: NotchScreen) -> NSRect {
        let f = ns.screen.frame, h = min(maxWindowSize.height, ns.screen.visibleFrame.height - 8), w = min(maxWindowSize.width, f.width)
        return NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h)
    }

    private func compactPanelFrame(for ns: NotchScreen, geometry: NotchGeometryState = NotchGeometryState(), hasActiveWing: Bool) -> NSRect {
        let f = ns.screen.frame
        let c = NotchGeometryState.compactWindowSize(
            maxWidth: Double(min(maxWindowSize.width, f.width)),
            closedNotchWidth: Double(ns.closedNotchSize.width), closedNotchHeight: Double(ns.closedNotchSize.height),
            leftWingWidth: geometry.leftWingWidth, rightWingWidth: geometry.rightWingWidth, hasActiveWing: hasActiveWing
        )
        let w = CGFloat(c.width), h = min(max(60, min(maxWindowSize.height, ns.screen.visibleFrame.height - 8)), CGFloat(c.height))
        return NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h)
    }

    private func ensureBacking(_ mode: NotchPanelBackingMode, for inst: NotchInstance, display: Bool) {
        let hasWing = (inst.vm.activePresentation != nil || inst.vm.activeWing != nil)
        let target = mode == .expanded ? expandedPanelFrame(for: inst.screen)
            : compactPanelFrame(for: inst.screen, geometry: inst.vm.geometry, hasActiveWing: hasWing)
        inst.backingMode = mode
        if inst.panel.frame != target { inst.panel.setFrame(target, display: display) }
    }

    private func schedulePanelShrink(_ inst: NotchInstance) {
        let id = inst.displayId
        inst.shrinkWork.schedule(after: NotchTiming.panelShrinkDelay) { [weak self, weak inst] in
            guard let self = self, let inst = inst, self.coordinator.isStarted, self.coordinator.displays[id]?.isOpen == false else { return }
            inst.shrinkWork = nil
            self.ensureBacking(.compact, for: inst, display: true)
        }
    }

    private func syncCompactFrameIfNeeded(for inst: NotchInstance) {
        guard inst.backingMode == .compact, !inst.vm.isOpen, coordinator.displays[inst.displayId]?.isOpen == false else { return }
        let hasWing = (inst.vm.activePresentation != nil || inst.vm.activeWing != nil)
        let t = compactPanelFrame(for: inst.screen, geometry: inst.vm.geometry, hasActiveWing: hasWing), c = inst.panel.frame
        if t.width > c.width + 0.5 || t.height > c.height + 0.5 || abs(t.midX - c.midX) > 0.5 || abs(t.maxY - c.maxY) > 0.5 {
            inst.shrinkWork.cancelAndClear()
            inst.panel.setFrame(t, display: true)
        } else if t.width < c.width - 1.0 || t.height < c.height - 1.0 { schedulePanelShrink(inst) }
    }

    private func scheduleIdleCacheTrim() {
        idleCacheTrimWork.schedule(after: 15.0) { [weak self] in
            guard let self = self, self.coordinator.isStarted, !self.coordinator.anyOpen else { return }
            self.idleCacheTrimWork = nil
            MainActor.assumeIsolated { TelemetryArtworkCache.shared.trim(to: 6) }
        }
    }

    // MARK: State-Machine Dispatch

    private func state(for inst: NotchInstance) -> NotchState { coordinator.displays[inst.displayId] ?? NotchState() }

    private func hitRects(for inst: NotchInstance) -> NotchHitRects {
        if let cached = inst.cachedHitRects { return cached }
        let f = inst.screen.screen.frame
        let band = max(inst.screen.closedNotchSize.height, 24)
        let base = baseHoverRect(inst.screen, frame: f)
        let wing = closedWingRect(inst, frame: f, base: base)
        let built = NotchHitRects(
            screenFrame: f,
            hoverRect: hoverRect(inst, frame: f, base: base, wing: wing),
            contentRect: contentRect(inst, frame: f, base: base),
            revealEdgeRect: NSRect(x: f.minX, y: f.maxY - revealEdge, width: f.width, height: revealEdge),
            revealBandRect: NSRect(x: f.minX, y: f.maxY - band, width: f.width, height: band),
            closedWingRect: wing
        )
        inst.cachedHitRects = built
        return built
    }

    private func pointerSample(for inst: NotchInstance, rects: NotchHitRects? = nil, mouse: NSPoint = NSEvent.mouseLocation) -> NotchPointerSample {
        let r = rects ?? hitRects(for: inst)
        guard NSMouseInRect(mouse, r.screenFrame, false) else { return .outside }
        return NotchPointerSample(
            onScreen: true,
            inHoverBand: NSMouseInRect(mouse, r.hoverRect, false),
            inContentRect: NSMouseInRect(mouse, r.contentRect, false),
            inRevealEdge: NSMouseInRect(mouse, r.revealEdgeRect, false),
            inRevealBand: NSMouseInRect(mouse, r.revealBandRect, false),
            inClickableWing: !state(for: inst).isOpen && (inst.vm.activePresentation != nil || inst.vm.activeWing != nil) && NSMouseInRect(mouse, r.closedWingRect, false)
        )
    }

    private func dispatch(_ inst: NotchInstance, event: NotchEvent, pointer: NotchPointerSample? = nil, mouse: NSPoint = NSEvent.mouseLocation) {
        guard coordinator.isStarted, var cur = coordinator.displays[inst.displayId] else { return }
        let wasOpen = cur.isOpen
        let effects = NotchMachine.reduce(&cur, event: event)
        coordinator.displays[inst.displayId] = cur
        if wasOpen != cur.isOpen { inst.cachedHitRects = nil }
        guard !effects.isEmpty else { return }

        if cur.isOpen && (!wasOpen || inst.backingMode != .expanded) {
            idleCacheTrimWork.cancelAndClear()
            inst.shrinkWork.cancelAndClear()
            ensureBacking(.expanded, for: inst, display: false)
        }
        if inst.vm.isOpen != cur.isOpen { inst.vm.isOpen = cur.isOpen }
        if wasOpen && !cur.isOpen {
            schedulePanelShrink(inst)
            if !coordinator.anyOpen { scheduleIdleCacheTrim() }
        }
        if !wasOpen && cur.isOpen {
            for otherId in NotchCoordinatorMachine.displaysToCloseForExclusivity(coordinator, openingDisplayId: inst.displayId) {
                if let other = instances[otherId] { dispatch(other, event: .explicitClose, mouse: mouse) }
            }
        }
        applyEffects(effects, to: inst, pointer: pointer, mouse: mouse)
    }

    private func schedulePointerWork(_ kp: ReferenceWritableKeyPath<NotchInstance, DispatchWorkItem?>, on inst: NotchInstance, delay: TimeInterval, event: @escaping (NotchPointerSample) -> NotchEvent) {
        inst[keyPath: kp].schedule(after: delay, onlyIfNil: true) { [weak self, weak inst] in
            guard let self = self, let inst = inst, self.coordinator.isStarted else { return }
            inst[keyPath: kp] = nil
            let s = self.pointerSample(for: inst)
            self.dispatch(inst, event: event(s), pointer: s)
        }
    }

    private func applyEffects(_ effects: [NotchEffect], to inst: NotchInstance, pointer: NotchPointerSample? = nil, mouse: NSPoint = NSEvent.mouseLocation) {
        let sample = pointer ?? pointerSample(for: inst, mouse: mouse)
        for effect in effects {
            switch effect {
            case .scheduleOpenDwell:      schedulePointerWork(\.openWork, on: inst, delay: NotchTiming.openDwell) { .openDwellFired($0) }
            case .cancelOpenDwell:        inst.openWork.cancelAndClear()
            case .scheduleCloseGrace:     schedulePointerWork(\.closeWork, on: inst, delay: NotchTiming.closeGrace) { .closeGraceFired($0) }
            case .cancelCloseGrace:       inst.closeWork.cancelAndClear()
            case .setInteractive(let on): inst.panel.isInteractive = on
            case .focusPanel:             if inst.panel.isInteractive { inst.panel.makeKey() }
            case .resignKeyIfNeeded:      if inst.panel.isKeyWindow { inst.panel.resignKey() }
            case .syncSessionMonitor:     syncSessionMonitorActive()
            case .refreshUsage:           store.refresh()
            case .applyPanelPresentation: applyPresentation(inst, pointer: sample)
            }
        }
    }

    private func syncSessionMonitorActive() {
        let open = coordinator.anyOpen
        syncPanelActivity(open: open)
        if let cb = onOpenStateChanged { cb(open) } else { store.setSessionMonitorActive(open) }
    }

    private func syncPanelActivity(open: Bool) {
        if open {
            if activePanelActivity == nil {
                activePanelActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                    reason: "AGYMonitor Notch panel active"
                )
            }
        } else {
            endPanelActivity()
        }
    }

    private func endPanelActivity() {
        if let token = activePanelActivity {
            ProcessInfo.processInfo.endActivity(token)
            activePanelActivity = nil
        }
    }

    func reveal() { if let i = primaryInstance() { dispatch(i, event: .explicitReveal) } }
    func toggle() { if let i = primaryInstance() { dispatch(i, event: .explicitToggle) } }

    private func primaryInstance() -> NotchInstance? {
        let mouse = NSEvent.mouseLocation, mainId = NSScreen.main?.displayID
        var mouseDisplayId: UInt32?
        let descs = instances.values.map { inst -> NotchDisplayDescriptor in
            if NSMouseInRect(mouse, inst.screen.screen.frame, false) { mouseDisplayId = inst.displayId }
            return NotchDisplayDescriptor(displayId: inst.displayId, isBuiltin: inst.screen.screen.isBuiltin, isMain: inst.displayId == mainId, isFullscreen: state(for: inst).isFullscreen)
        }
        return NotchCoordinatorMachine.selectPrimaryDisplay(descriptors: descs, mouseDisplayId: mouseDisplayId).flatMap { instances[$0] }
    }

    // MARK: Mouse Monitor & Hit Rects

    private func installMouseMonitor() {
        removeMouseMonitor()
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] in self?.handleMouseEvent($0.type) }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
            self?.handleMouseEvent(e.type)
            return e
        }
    }

    private func removeMouseMonitor() {
        if let m = globalMonitor { NSEvent.removeMonitor(m) }
        if let m = localMonitor { NSEvent.removeMonitor(m) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func handleMouseEvent(_ type: NSEvent.EventType) {
        guard coordinator.isStarted else { return }
        let mouse = NSEvent.mouseLocation
        if type == .mouseMoved {
            if coordinator.anyOpen {
                MainActor.assumeIsolated { PointerWakeBus.shared.notifyPointerMoved() }
            }
            for inst in instances.values {
                let r = hitRects(for: inst)
                if let cur = coordinator.displays[inst.displayId] {
                    if cur.phase == .open,
                       !cur.isFullscreen,
                       !cur.revealArmed,
                       !cur.awaitingPointerEntry,
                       inst.backingMode == .expanded,
                       let prev = cur.lastPointerSample,
                       prev.onScreen,
                       prev.inContentRect,
                       NSMouseInRect(mouse, r.screenFrame, false),
                       NSMouseInRect(mouse, r.contentRect, false) {
                        continue
                    }
                    if !cur.isOpen,
                       cur.lastPointerSample == .outside,
                       !NSMouseInRect(mouse, r.screenFrame, false) {
                        continue
                    }
                }
                let s = pointerSample(for: inst, rects: r, mouse: mouse)
                dispatch(inst, event: .pointerMoved(s), pointer: s, mouse: mouse)
            }
        } else if coordinator.anyOpen && NSApp.modalWindow == nil {
            for inst in instances.values where state(for: inst).isOpen {
                let s = pointerSample(for: inst, mouse: mouse)
                if !s.onScreen || !s.inContentRect { dispatch(inst, event: .outsideClick, pointer: s, mouse: mouse) }
            }
        }
    }

    private func baseHoverRect(_ ns: NotchScreen, frame f: NSRect) -> NSRect {
        let w = ns.closedNotchSize.width + 2 * hoverShoulder, h = ns.closedNotchSize.height
        return NSRect(x: f.midX - w / 2, y: f.maxY - h, width: w, height: h)
    }

    private func hoverRect(_ inst: NotchInstance, frame f: NSRect, base: NSRect, wing pill: NSRect) -> NSRect {
        guard !state(for: inst).isOpen else { return base }
        if inst.vm.activePresentation != nil || inst.vm.activeWing != nil {
            let minX = min(base.minX, pill.minX)
            return NSRect(x: minX, y: base.minY, width: max(40, f.midX + inst.screen.closedNotchSize.width / 2 + 8 - minX), height: base.height)
        }
        let minX = max(f.minX, min(base.minX, pill.minX)), maxX = min(f.maxX, max(base.maxX, pill.maxX))
        return NSRect(x: minX, y: base.minY, width: max(base.width, maxX - minX), height: base.height)
    }

    private func closedWingRect(_ inst: NotchInstance, frame f: NSRect, base: NSRect) -> NSRect {
        let m = inst.vm.geometry.contentSize(isOpen: false)
        guard m.width > 1, m.height > 1 else { return base }
        let nw = max(8, inst.screen.closedNotchSize.width), ph = max(24, inst.screen.closedNotchSize.height)
        let lw = CGFloat(inst.vm.geometry.leftWingWidth), rw = CGFloat(inst.vm.geometry.rightWingWidth)
        return NSRect(x: f.midX - nw / 2 - lw, y: f.maxY - ph, width: lw + nw + rw, height: ph)
    }

    private func contentRect(_ inst: NotchInstance, frame f: NSRect, base: NSRect) -> NSRect {
        let sz = inst.vm.geometry.contentSize(isOpen: true)
        guard sz.width > 1, sz.height > 1 else { return base }
        return NSRect(x: f.midX - CGFloat(sz.width) / 2, y: f.maxY - CGFloat(sz.height), width: CGFloat(sz.width), height: CGFloat(sz.height))
    }

    // MARK: Live Wing & Panel Presentation

    private func installSessionWingObserver() {
        sessionWingObserver?.cancel()
        sessionWingObserver = store.sessionStore.$liveSnapshot
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] snapshot in
                guard let self = self, self.coordinator.isStarted else { return }
                let res = snapshot.resolution
                let topLevel = SessionLogic.topLevelSessions(res.sessions)
                let snaps = topLevel.map { s -> NotchWingSessionSnapshot in
                    let sk = s.sessionKey
                    let ws = snapshot.labels[s.cwd] ?? SessionLogic.basename(s.cwd)
                    return NotchWingSessionSnapshot.make(
                        session: s,
                        originalParent: res.originalParentStates[sk],
                        delegations: res.delegationsByParent[sk] ?? [],
                        orphanDelegation: res.orphanBySessionKey[sk],
                        workspace: ws.isEmpty ? "session" : ws,
                        isDoneUnseen: snapshot.doneUnseenKeys.contains(sk)
                    )
                }
                self.applyWingEvent(.sessionsUpdated(snaps, now: Date()))
            }
    }

    private func handleTapWingPresentation(_ presentation: NotchWingPresentation, on inst: NotchInstance) {
        guard coordinator.isStarted else { return }
        switch NotchLiveWingMachine.tapRoute(for: presentation) {
        case .jumpOwner(let ownerKey):
            store.sessionStore.jump(sessionKey: ownerKey)
            applyWingEvent(.dismissedExactPresentation(presentation))
        case .revealDelegation(let ownerKey, let delegationKey):
            // P0-08: Dismiss ONLY if this exact presentation is still active; only switch/reveal if ownership & round still match!
            applyWingEvent(.dismissedExactPresentation(presentation))
            if store.sessionStore.requestRevealDelegation(ownerSessionKey: ownerKey, delegationKey: delegationKey) {
                store.selectedTab = .session
                dispatch(inst, event: .explicitReveal)
            }
        }
    }

    private func handleTapWing(sessionId: String) {
        guard coordinator.isStarted else { return }
        store.sessionStore.jump(legacySessionId: sessionId)
        applyWingEvent(.dismissed(sessionId: sessionId))
    }

    private func applyWingEvent(_ event: NotchLiveWingEvent) {
        for effect in NotchLiveWingMachine.reduce(&wingState, event: event) {
            switch effect {
            case .scheduleDoneRetract(let delay):
                wingTimer.schedule(after: delay) { [weak self] in
                    guard let self = self, self.coordinator.isStarted else { return }
                    self.wingTimer = nil
                    self.applyWingEvent(.doneTimerFired(now: Date()))
                }
            case .cancelDoneRetract: wingTimer.cancelAndClear()
            }
        }
        let toolName = wingState.activePresentation?.toolTag
        var changed = false
        for inst in instances.values where inst.vm.activeWing != wingState.activeWing || inst.vm.activePresentation != wingState.activePresentation || inst.vm.waitingToolName != toolName {
            inst.vm.activeWing = wingState.activeWing
            inst.vm.activePresentation = wingState.activePresentation
            inst.vm.waitingToolName = toolName
            inst.cachedHitRects = nil
            syncCompactFrameIfNeeded(for: inst)
            NotchCoordinatorMachine.invalidatePointerSample(&coordinator, displayId: inst.displayId)
            changed = true
        }
        if changed { applyPanelState() }
    }

    private func applyPanelState() {
        guard coordinator.isStarted else { return }
        let mouse = NSEvent.mouseLocation
        for inst in instances.values { applyPresentation(inst, pointer: pointerSample(for: inst, mouse: mouse)) }
    }

    private func applyPresentation(_ inst: NotchInstance, pointer: NotchPointerSample) {
        let pres = NotchMachine.panelPresentation(for: state(for: inst), pointer: pointer)
        if inst.vm.isPanelShown != pres.visible { inst.vm.isPanelShown = pres.visible }
        let tr = NotchCoordinatorMachine.updateVisibility(&coordinator, displayId: inst.displayId, visible: pres.visible)
        if tr.changed {
            let alpha: CGFloat = pres.visible ? 1 : 0
            if !tr.shouldAnimate || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { inst.panel.alphaValue = alpha }
            else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.15
                    inst.panel.animator().alphaValue = alpha
                }
            }
        }
        if inst.panel.ignoresMouseEvents != pres.ignoresMouseEvents { inst.panel.ignoresMouseEvents = pres.ignoresMouseEvents }
    }
}
