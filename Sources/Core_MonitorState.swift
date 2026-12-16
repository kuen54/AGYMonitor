import Foundation

// Poll cadence, SessionMonitor & BrainWatcher lifecycles, MenuBar anchor/panel, GPU logo & live session status.
public enum SessionPollCadence {
    public static func interval(started: Bool, fsHealthy: Bool, isActive: Bool, liveCount: Int, anyBusy: Bool = false) -> TimeInterval? {
        guard started else { return nil }
        if anyBusy { return 2.0 }
        if liveCount > 0 { return isActive ? 2.0 : 6.0 }
        return isActive ? 6.0 : (fsHealthy ? 15.0 : 6.0)
    }
    public static func shouldRetryFSWatcher(started: Bool, fsHealthy: Bool, now: Date, lastAttemptAt: Date?, retryInterval: TimeInterval = 30.0) -> Bool {
        guard started, !fsHealthy else { return false }
        return lastAttemptAt.map { now.timeIntervalSince($0) >= retryInterval } ?? true
    }
}

public struct SessionMonitorLifecycleState: Equatable, Sendable {
    public var isStarted, isActive, fsHealthy: Bool
    public var lastFSAttemptAt: Date?
    public var pollInterval: TimeInterval?
    public var lastLiveCount: Int
    public var lastAnyBusy: Bool
    public var runGeneration: Int
    public fileprivate(set) var watchedDirs, lastAttemptedDirs: [String]

    public init(
        isStarted: Bool = false, isActive: Bool = false, fsHealthy: Bool = false, lastFSAttemptAt: Date? = nil,
        pollInterval: TimeInterval? = nil, lastLiveCount: Int = 0, lastAnyBusy: Bool = false, runGeneration: Int = 0,
        watchedDirs: [String] = [], lastAttemptedDirs: [String] = []
    ) {
        (self.isStarted, self.isActive, self.fsHealthy, self.lastFSAttemptAt, self.pollInterval, self.lastLiveCount, self.lastAnyBusy, self.runGeneration) =
            (isStarted, isActive, fsHealthy, lastFSAttemptAt, pollInterval, lastLiveCount, lastAnyBusy, runGeneration)
        (self.watchedDirs, self.lastAttemptedDirs) = (CoreKit.uniqueSorted(watchedDirs), CoreKit.uniqueSorted(lastAttemptedDirs))
    }
}

public enum SessionMonitorLifecycleEvent: Equatable, Sendable {
    case start(now: Date), stop, setActive(Bool, now: Date)
    case fsWatcherAttempted(healthy: Bool, watchedDirs: [String], at: Date), reconcileWatchedDirs([String])
    case fsEventReceived, fsCoalesceFired(now: Date), pollTimerFired(now: Date), scanCompleted(liveCount: Int, anyBusy: Bool = false)
}
public enum SessionMonitorLifecycleEffect: Equatable, Sendable {
    case startFSWatcher, restartFSEvents(dirs: [String]), stopFSWatcher, scheduleFSCoalesce, cancelFSCoalesce, runScan, setPollTimer(TimeInterval?)
}

public enum SessionMonitorLifecycleMachine {
    @discardableResult
    public static func reduce(_ state: inout SessionMonitorLifecycleState, event: SessionMonitorLifecycleEvent) -> [SessionMonitorLifecycleEffect] {
        switch event {
        case .start(let now):
            guard !state.isStarted else { return [] }
            (state.isStarted, state.lastFSAttemptAt) = (true, now)
            return [.startFSWatcher, .runScan]
        case .stop:
            guard state.isStarted else { return [] }
            (state.isStarted, state.fsHealthy, state.pollInterval, state.lastLiveCount, state.lastAnyBusy) = (false, false, nil, 0, false)
            (state.watchedDirs, state.lastAttemptedDirs) = ([], [])
            state.runGeneration += 1
            return [.cancelFSCoalesce, .setPollTimer(nil), .stopFSWatcher]
        case .setActive(let active, let now):
            guard state.isActive != active else { return [] }
            state.isActive = active
            guard state.isStarted else { return [] }
            return active ? retryFSAndScan(&state, now: now) : reconcilePollEffects(&state)
        case .fsWatcherAttempted(let healthy, let dirs, let at):
            state.lastFSAttemptAt = at
            let norm = CoreKit.uniqueSorted(dirs)
            (state.fsHealthy, state.watchedDirs, state.lastAttemptedDirs) = (state.isStarted && healthy) ? (true, norm, norm) : (false, [], state.isStarted ? norm : [])
            return reconcilePollEffects(&state)
        case .reconcileWatchedDirs(let dirs):
            guard state.isStarted else { return [] }
            let norm = CoreKit.uniqueSorted(dirs)
            guard !norm.isEmpty else {
                guard state.fsHealthy || !state.watchedDirs.isEmpty else { return [] }
                (state.fsHealthy, state.watchedDirs, state.lastAttemptedDirs) = (false, [], [])
                return [.stopFSWatcher] + reconcilePollEffects(&state)
            }
            guard norm != (state.fsHealthy ? state.watchedDirs : state.lastAttemptedDirs) else { return [] }
            state.lastAttemptedDirs = norm
            return [.restartFSEvents(dirs: norm)]
        case .fsEventReceived: return state.isStarted ? [.scheduleFSCoalesce] : []
        case .fsCoalesceFired(let now), .pollTimerFired(let now): return state.isStarted ? retryFSAndScan(&state, now: now) : []
        case .scanCompleted(let liveCount, let anyBusy):
            guard state.isStarted else { return [] }
            (state.lastLiveCount, state.lastAnyBusy) = (max(0, liveCount), anyBusy)
            return reconcilePollEffects(&state)
        }
    }
    private static func retryFSAndScan(_ state: inout SessionMonitorLifecycleState, now: Date) -> [SessionMonitorLifecycleEffect] {
        let retry = SessionPollCadence.shouldRetryFSWatcher(started: state.isStarted, fsHealthy: state.fsHealthy, now: now, lastAttemptAt: state.lastFSAttemptAt)
        if retry { state.lastFSAttemptAt = now }
        return (retry ? [.startFSWatcher] : []) + [.runScan]
    }
    private static func reconcilePollEffects(_ state: inout SessionMonitorLifecycleState) -> [SessionMonitorLifecycleEffect] {
        let desired = SessionPollCadence.interval(started: state.isStarted, fsHealthy: state.fsHealthy, isActive: state.isActive, liveCount: state.lastLiveCount, anyBusy: state.lastAnyBusy)
        guard state.pollInterval != desired else { return [] }
        state.pollInterval = desired
        return [.setPollTimer(desired)]
    }
}

public struct FSEventsThrottleState: Equatable, Sendable {
    public let debounceSeconds, minGapSeconds: TimeInterval
    public private(set) var lastRefreshTriggeredAt: Date?
    public init(debounceSeconds: TimeInterval = 3.0, minGapSeconds: TimeInterval = 120.0, lastRefreshTriggeredAt: Date? = nil) {
        (self.debounceSeconds, self.minGapSeconds, self.lastRefreshTriggeredAt) = (debounceSeconds, minGapSeconds, lastRefreshTriggeredAt)
    }
    public mutating func noteRefreshTriggered(at date: Date) { lastRefreshTriggeredAt = date }
    public func delayForFSEvent(at now: Date) -> TimeInterval {
        lastRefreshTriggeredAt.map { max(debounceSeconds, $0.addingTimeInterval(minGapSeconds).timeIntervalSince(now)) } ?? debounceSeconds
    }
}

public struct BrainWatcherLifecycleState: Equatable, Sendable {
    public var isStarted: Bool
    public var watchedPaths: [String]
    public var lastWatchAttemptAt: Date?
    public var debounceGeneration, wakeGeneration: Int
    public var throttle: FSEventsThrottleState
    public var isWatcherHealthy: Bool { !watchedPaths.isEmpty }
    public init(isStarted: Bool = false, watchedPaths: [String] = [], lastWatchAttemptAt: Date? = nil, debounceGeneration: Int = 0, wakeGeneration: Int = 0, throttle: FSEventsThrottleState = FSEventsThrottleState()) {
        (self.isStarted, self.watchedPaths, self.lastWatchAttemptAt, self.debounceGeneration, self.wakeGeneration, self.throttle) =
            (isStarted, watchedPaths, lastWatchAttemptAt, debounceGeneration, wakeGeneration, throttle)
    }
}

public enum BrainWatcherLifecycleEvent: Equatable, Sendable {
    case start(candidatePaths: [String], now: Date), fsWatcherResult(watchedPaths: [String], at: Date)
    case reconcileWatchPaths(candidatePaths: [String], now: Date), fsEventReceived(now: Date), debounceFired(generation: Int)
    case refreshTriggered(at: Date), periodicTimerFired(candidatePaths: [String], now: Date), wakeReceived
    case wakeTimerFired(generation: Int, candidatePaths: [String], now: Date), terminate
}
public enum BrainWatcherLifecycleEffect: Equatable, Sendable {
    case startPeriodicTimer, stopPeriodicTimer, startFSWatcher(paths: [String]), stopFSWatcher
    case scheduleDebounce(generation: Int, delay: TimeInterval), cancelDebounce
    case scheduleWakeRefresh(generation: Int, delay: TimeInterval), cancelWakeRefresh, triggerRefresh
}

public enum BrainWatcherLifecycleMachine {
    @discardableResult
    public static func reduce(_ state: inout BrainWatcherLifecycleState, event: BrainWatcherLifecycleEvent) -> [BrainWatcherLifecycleEffect] {
        switch event {
        case .start(let paths, let now):
            guard !state.isStarted else { return [] }
            (state.isStarted, state.lastWatchAttemptAt) = (true, now)
            let norm = CoreKit.uniqueSorted(paths)
            return [.startPeriodicTimer] + (norm.isEmpty ? [] : [.startFSWatcher(paths: norm)])
        case .fsWatcherResult(let watched, let at):
            (state.lastWatchAttemptAt, state.watchedPaths) = (at, state.isStarted ? CoreKit.uniqueSorted(watched) : [])
            return []
        case .reconcileWatchPaths(let paths, let now):
            return state.isStarted ? reconcilePaths(&state, candidatePaths: paths, now: now) : []
        case .fsEventReceived(let now):
            guard state.isStarted else { return [] }
            state.debounceGeneration += 1
            return [.scheduleDebounce(generation: state.debounceGeneration, delay: state.throttle.delayForFSEvent(at: now))]
        case .debounceFired(let gen):
            guard state.isStarted, gen > 0, gen == state.debounceGeneration else { return [] }
            state.debounceGeneration += 1
            return [.triggerRefresh]
        case .refreshTriggered(let at):
            state.throttle.noteRefreshTriggered(at: at)
            guard state.isStarted else { return [] }
            state.debounceGeneration += 1
            return [.cancelDebounce]
        case .periodicTimerFired(let paths, let now):
            guard state.isStarted else { return [] }
            return reconcilePaths(&state, candidatePaths: paths, now: now) + [.triggerRefresh]
        case .wakeReceived:
            guard state.isStarted else { return [] }
            state.wakeGeneration += 1
            return [.scheduleWakeRefresh(generation: state.wakeGeneration, delay: 5.0)]
        case .wakeTimerFired(let gen, let paths, let now):
            guard state.isStarted, gen > 0, gen == state.wakeGeneration else { return [] }
            state.wakeGeneration += 1
            return reconcilePaths(&state, candidatePaths: paths, now: now) + [.triggerRefresh]
        case .terminate:
            guard state.isStarted else { return [] }
            (state.isStarted, state.watchedPaths) = (false, [])
            state.debounceGeneration += 1
            state.wakeGeneration += 1
            return [.cancelDebounce, .cancelWakeRefresh, .stopPeriodicTimer, .stopFSWatcher]
        }
    }
    private static func reconcilePaths(_ state: inout BrainWatcherLifecycleState, candidatePaths: [String], now: Date) -> [BrainWatcherLifecycleEffect] {
        let norm = CoreKit.uniqueSorted(candidatePaths)
        guard !norm.isEmpty, norm != state.watchedPaths,
              !state.watchedPaths.isEmpty || SessionPollCadence.shouldRetryFSWatcher(started: true, fsHealthy: false, now: now, lastAttemptAt: state.lastWatchAttemptAt) else { return [] }
        state.lastWatchAttemptAt = now
        return [.startFSWatcher(paths: norm)]
    }
}

public struct DoneUnseenState: Equatable, Sendable {
    public private(set) var prevStatuses: [String: SessionStatus] = [:]
    public private(set) var doneUnseen: [String: Double] = [:]
    public init() {}
    public var ids: Set<String> { Set(doneUnseen.keys) }
    public var anyUnseen: Bool { !doneUnseen.isEmpty }
    public mutating func step(sessions: [SessionInfo], now: Double) {
        (prevStatuses, doneUnseen) = SessionLogic.stepDoneUnseen(prev: prevStatuses, current: sessions, doneUnseen: doneUnseen, seenAll: false, now: now)
    }
    @discardableResult
    public mutating func markSeen(_ sessionId: String) -> Bool { doneUnseen.removeValue(forKey: sessionId) != nil }
    public mutating func reset() {
        prevStatuses.removeAll()
        doneUnseen.removeAll()
    }
}

public struct MenuBarAnchorState: Equatable, Sendable {
    public private(set) var latestText, displayedText: String
    public private(set) var measuredWidth, appliedWidth: Double
    public private(set) var isPopoverShown, isMenuBarVisible: Bool
    public private(set) var hasPublishedValue: Bool

    public init(initialText: String = "…", initialWidth: Double = 40.0, isMenuBarVisible: Bool = true) {
        let w = max(20.0, initialWidth)
        (latestText, displayedText, measuredWidth, appliedWidth, isPopoverShown, self.isMenuBarVisible, hasPublishedValue) = (initialText, initialText, w, w, false, isMenuBarVisible, false)
    }
    public mutating func updateValue(_ text: String) {
        latestText = text
        hasPublishedValue = true
        if !isPopoverShown { displayedText = text }
    }
    public mutating func updateMeasuredWidth(_ width: Double) {
        let w = max(20.0, width)
        measuredWidth = w
        if isMenuBarVisible && !isPopoverShown { appliedWidth = w }
    }
    public mutating func popoverOpened() { isPopoverShown = true }
    public mutating func popoverClosed() {
        (isPopoverShown, displayedText) = (false, latestText)
        if isMenuBarVisible { appliedWidth = measuredWidth }
    }
    public mutating func setMenuBarVisible(_ visible: Bool) {
        isMenuBarVisible = visible
        if visible && !isPopoverShown { (displayedText, appliedWidth) = (latestText, measuredWidth) }
    }
    public static func shouldPublishMenuBarValue(
        tabRawValue: Int,
        hasCurrentMonthData: Bool,
        hasSubscriptionQuota: Bool,
        isExternalPlanSource: Bool = false,
        hasPreviouslyPublished: Bool = false
    ) -> Bool {
        if hasPreviouslyPublished { return true }
        switch tabRawValue {
        case 4: return true
        case 2: return isExternalPlanSource || hasSubscriptionQuota || hasCurrentMonthData
        default: return hasCurrentMonthData
        }
    }
    public static func shouldPublishMenuBarValue(
        metric: MenuBarMetricPreference,
        tabRawValue: Int,
        hasTodayData: Bool,
        hasCurrentMonthData: Bool,
        hasSubscriptionQuota: Bool,
        isExternalPlanSource: Bool = false,
        hasPreviouslyPublished: Bool = false
    ) -> Bool {
        if hasPreviouslyPublished { return true }
        switch metric {
        case .followTab:
            return shouldPublishMenuBarValue(
                tabRawValue: tabRawValue,
                hasCurrentMonthData: hasCurrentMonthData,
                hasSubscriptionQuota: hasSubscriptionQuota,
                isExternalPlanSource: isExternalPlanSource,
                hasPreviouslyPublished: false
            )
        case .todayCost: return hasTodayData || hasCurrentMonthData
        case .quota5h: return hasSubscriptionQuota
        case .liveSessions: return true
        case .costAndQuota: return hasTodayData || hasCurrentMonthData || hasSubscriptionQuota
        }
    }
}

public enum MenuBarMetricPreference: String, CaseIterable, Codable, Sendable { case followTab, todayCost, quota5h, liveSessions, costAndQuota }

public struct ScreenRect: Equatable, Sendable {
    public let x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
    public var isFinite: Bool { x.isFinite && y.isFinite && width.isFinite && height.isFinite }
    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }
    public var area: Double { max(0, width) * max(0, height) }
    public func contains(x px: Double, y py: Double) -> Bool {
        isFinite && px.isFinite && py.isFinite && width > 0 && height > 0 && px >= minX && px <= maxX && py >= minY && py <= maxY
    }
    public func intersection(_ other: ScreenRect) -> ScreenRect? {
        guard isFinite, other.isFinite, width > 0, height > 0, other.width > 0, other.height > 0 else { return nil }
        let (x1, y1, x2, y2) = (max(minX, other.minX), max(minY, other.minY), min(maxX, other.maxX), min(maxY, other.maxY))
        return (x2 > x1 && y2 > y1) ? ScreenRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1) : nil
    }
}

public struct MenuBarDisplayDescriptor: Equatable, Sendable {
    public let displayId: UInt32
    public let frame, visibleFrame: ScreenRect
    public let auxiliaryTopLeftArea, auxiliaryTopRightArea: ScreenRect?
    public let safeAreaTop: Double
    public let isBuiltin, isMain, isFullscreen: Bool

    public init(
        displayId: UInt32, frame: ScreenRect, visibleFrame: ScreenRect,
        auxiliaryTopLeftArea: ScreenRect? = nil, auxiliaryTopRightArea: ScreenRect? = nil,
        safeAreaTop: Double = 0, isBuiltin: Bool = false, isMain: Bool = false, isFullscreen: Bool = false
    ) {
        (self.displayId, self.frame, self.visibleFrame, self.auxiliaryTopLeftArea, self.auxiliaryTopRightArea, self.safeAreaTop, self.isBuiltin, self.isMain, self.isFullscreen) =
            (displayId, frame, visibleFrame, auxiliaryTopLeftArea, auxiliaryTopRightArea, safeAreaTop, isBuiltin, isMain, isFullscreen)
    }
    public var hasEphemeralMenuBar: Bool { isFullscreen || (frame.maxY - visibleFrame.maxY) <= 1.0 }
    public var hasNotch: Bool {
        guard safeAreaTop.isFinite, safeAreaTop > 0, let l = auxiliaryTopLeftArea, let r = auxiliaryTopRightArea else { return false }
        return l.isFinite && l.width > 0 && l.height > 0 && r.isFinite && r.width > 0 && r.height > 0
    }
    public var notchCutoutRect: ScreenRect? {
        guard safeAreaTop > 0, let l = auxiliaryTopLeftArea, let r = auxiliaryTopRightArea, r.minX > l.maxX else { return nil }
        return ScreenRect(x: l.maxX, y: frame.maxY - safeAreaTop, width: r.minX - l.maxX, height: safeAreaTop)
    }
}

public struct StatusItemAnchorSnapshot: Equatable, Sendable {
    public let statusItemVisible, hasWindow, windowVisible: Bool
    public let windowAlpha: Double
    public let buttonScreenRect: ScreenRect?
    public let windowScreenDisplayId: UInt32?
    public init(statusItemVisible: Bool, hasWindow: Bool, windowVisible: Bool, windowAlpha: Double, buttonScreenRect: ScreenRect?, windowScreenDisplayId: UInt32?) {
        (self.statusItemVisible, self.hasWindow, self.windowVisible, self.windowAlpha, self.buttonScreenRect, self.windowScreenDisplayId) =
            (statusItemVisible, hasWindow, windowVisible, windowAlpha, buttonScreenRect, windowScreenDisplayId)
    }
}

public enum AnchorFallbackReason: Equatable, Sendable {
    case statusItemHidden, missingWindow, windowNotVisible, degenerateRect, offScreen, notchOccluded, outsideMenuBarBand, ephemeralMenuBar
}
public enum PopoverAnchorDecision: Equatable, Sendable {
    case statusItem(displayId: UInt32, buttonRect: ScreenRect)
    case fallbackMenuBar(displayId: UInt32, anchorRect: ScreenRect, reason: AnchorFallbackReason)
    case unavailable
}
public enum PopoverAnchorSessionMode: Equatable, Sendable {
    case none, statusItem(displayId: UInt32, anchorRect: ScreenRect), fallback(displayId: UInt32, anchorRect: ScreenRect)
    public init(decision: PopoverAnchorDecision) {
        switch decision {
        case .statusItem(let id, let r): self = .statusItem(displayId: id, anchorRect: r)
        case .fallbackMenuBar(let id, let r, _): self = .fallback(displayId: id, anchorRect: r)
        case .unavailable: self = .none
        }
    }
    public var displayId: UInt32? {
        switch self {
        case .none: nil
        case .statusItem(let id, _), .fallback(let id, _): id
        }
    }
    public var anchorRect: ScreenRect? {
        switch self {
        case .none: nil
        case .statusItem(_, let r), .fallback(_, let r): r
        }
    }
    public var isFallback: Bool {
        if case .fallback = self { return true }
        return false
    }
}

public enum MenuBarPanelPhase: Equatable, Sendable {
    case closed, opening(token: UInt64), open, closing(token: UInt64)
    public var isVisibleOrOpening: Bool {
        switch self {
        case .opening, .open: true
        case .closed, .closing: false
        }
    }
}

public struct MenuBarPanelState: Equatable, Sendable {
    public static let minHeight = 180.0
    public static let defaultHeight = 560.0
    public var phase: MenuBarPanelPhase
    public var animationTokenCounter: UInt64
    public var anchorMode: PopoverAnchorSessionMode
    public var measuredHeight: Double
    public var activeMenuTrackingDepth: Int
    public var suppressedStatusItemClickUntil: Date?
    /// One-shot suppression for `.appDeactivated` caused by a deliberate Live secondary focus action (`Parent ↗` / `Focus`) (P0-05).
    public var suppressNextAppDeactivationDismiss: Bool
    public var isVisibleOrOpening: Bool { phase.isVisibleOrOpening }
    public var isMenuTrackingActive: Bool { activeMenuTrackingDepth > 0 }

    public init(
        phase: MenuBarPanelPhase = .closed, animationTokenCounter: UInt64 = 0, anchorMode: PopoverAnchorSessionMode = .none,
        measuredHeight: Double = MenuBarPanelState.defaultHeight, activeMenuTrackingDepth: Int = 0, suppressedStatusItemClickUntil: Date? = nil,
        suppressNextAppDeactivationDismiss: Bool = false
    ) {
        (self.phase, self.animationTokenCounter, self.anchorMode, self.activeMenuTrackingDepth, self.suppressedStatusItemClickUntil) =
            (phase, animationTokenCounter, anchorMode, max(0, activeMenuTrackingDepth), suppressedStatusItemClickUntil)
        self.suppressNextAppDeactivationDismiss = suppressNextAppDeactivationDismiss
        self.measuredHeight = (measuredHeight.isFinite && measuredHeight > 1) ? max(Self.minHeight, ceil(measuredHeight)) : Self.defaultHeight
    }
    public mutating func consumeSuppressedStatusItemClick(at now: Date) -> Bool {
        defer { suppressedStatusItemClickUntil = nil }
        return suppressedStatusItemClickUntil.map { now <= $0 } ?? false
    }
}

public enum MenuBarPanelEvent: Equatable, Sendable {
    case openRequested(anchorMode: PopoverAnchorSessionMode, height: Double, animated: Bool), openAnimationFinished(token: UInt64)
    case closeRequested(animated: Bool, suppressStatusItemClickUntil: Date?), closeAnimationFinished(token: UInt64), heightMeasured(Double)
    case menuTrackingBegan, menuTrackingEnded, beginTransientSecondaryFocus, endTransientSecondaryFocus
    case appDeactivated, outsideClick, escapePressed, terminate
}
public enum MenuBarPanelEffect: Equatable, Sendable {
    case presentPanel(animated: Bool, token: UInt64), dismissPanel(animated: Bool, token: UInt64)
    case orderOutPanel, attachDismissMonitors, detachDismissMonitors, updatePanelHeight(Double), syncAppPresentationShown, syncAppPresentationClosed
}

public enum MenuBarPanelMachine {
    @discardableResult
    public static func reduce(_ state: inout MenuBarPanelState, event: MenuBarPanelEvent) -> [MenuBarPanelEffect] {
        switch event {
        case .openRequested(let anchorMode, let height, let animated):
            guard anchorMode != .none else { return [] }
            let wasVis = state.phase.isVisibleOrOpening
            if height.isFinite && height > 1 { state.measuredHeight = max(MenuBarPanelState.minHeight, ceil(height)) }
            (state.anchorMode, state.suppressedStatusItemClickUntil, state.suppressNextAppDeactivationDismiss) = (anchorMode, nil, false)
            state.animationTokenCounter &+= 1
            let tok = state.animationTokenCounter
            state.phase = animated ? .opening(token: tok) : .open
            return (wasVis ? [.detachDismissMonitors] : []) + [.presentPanel(animated: animated, token: tok)] + (wasVis ? [] : [.syncAppPresentationShown]) + [.attachDismissMonitors]
        case .openAnimationFinished(let tok):
            guard case .opening(let active) = state.phase, active == tok else { return [] }
            state.phase = .open
            return []
        case .closeRequested(let animated, let until):
            return performClose(&state, animated: animated, suppressUntil: until)
        case .closeAnimationFinished(let tok):
            guard case .closing(let active) = state.phase, active == tok else { return [] }
            state.phase = .closed
            return [.orderOutPanel]
        case .heightMeasured(let raw):
            guard raw.isFinite, raw > 1 else { return [] }
            let clamped = max(MenuBarPanelState.minHeight, ceil(raw))
            guard abs(clamped - state.measuredHeight) > 0.5 else { return [] }
            state.measuredHeight = clamped
            return state.phase.isVisibleOrOpening ? [.updatePanelHeight(clamped)] : []
        case .menuTrackingBegan:
            state.activeMenuTrackingDepth += 1
            return []
        case .menuTrackingEnded:
            state.activeMenuTrackingDepth = max(0, state.activeMenuTrackingDepth - 1)
            return []
        case .beginTransientSecondaryFocus:
            if state.phase.isVisibleOrOpening {
                state.suppressNextAppDeactivationDismiss = true
            }
            return []
        case .endTransientSecondaryFocus:
            state.suppressNextAppDeactivationDismiss = false
            return []
        case .appDeactivated:
            guard state.phase.isVisibleOrOpening, state.activeMenuTrackingDepth == 0 else { return [] }
            if state.suppressNextAppDeactivationDismiss {
                state.suppressNextAppDeactivationDismiss = false
                return []
            }
            return performClose(&state, animated: true, suppressUntil: nil)
        case .outsideClick, .escapePressed:
            state.suppressNextAppDeactivationDismiss = false
            guard state.phase.isVisibleOrOpening, state.activeMenuTrackingDepth == 0 else { return [] }
            return performClose(&state, animated: true, suppressUntil: nil)
        case .terminate:
            (state.activeMenuTrackingDepth, state.suppressedStatusItemClickUntil, state.anchorMode, state.suppressNextAppDeactivationDismiss) = (0, nil, .none, false)
            guard state.phase != .closed else { return [] }
            let wasVis = state.phase.isVisibleOrOpening
            state.animationTokenCounter &+= 1
            state.phase = .closed
            return [.detachDismissMonitors] + (wasVis ? [.syncAppPresentationClosed] : []) + [.dismissPanel(animated: false, token: state.animationTokenCounter)]
        }
    }
    private static func performClose(_ state: inout MenuBarPanelState, animated: Bool, suppressUntil: Date?) -> [MenuBarPanelEffect] {
        state.suppressNextAppDeactivationDismiss = false
        switch state.phase {
        case .closed: return []
        case .closing:
            guard !animated else { return [] }
            if let until = suppressUntil { state.suppressedStatusItemClickUntil = until }
            state.anchorMode = .none
            state.animationTokenCounter &+= 1
            state.phase = .closed
            return [.dismissPanel(animated: false, token: state.animationTokenCounter)]
        case .opening, .open:
            if let until = suppressUntil { state.suppressedStatusItemClickUntil = until }
            state.anchorMode = .none
            state.animationTokenCounter &+= 1
            let tok = state.animationTokenCounter
            state.phase = animated ? .closing(token: tok) : .closed
            return [.detachDismissMonitors, .syncAppPresentationClosed, .dismissPanel(animated: animated, token: tok)]
        }
    }
}

public enum MenuBarAnchorResolver {
    public static func resolve(snapshot: StatusItemAnchorSnapshot, displays: [MenuBarDisplayDescriptor], mouseDisplayId: UInt32? = nil, panelWidth: Double = 420.0) -> PopoverAnchorDecision {
        guard !displays.isEmpty else { return .unavailable }
        func fallback(_ reason: AnchorFallbackReason) -> PopoverAnchorDecision {
            guard let target = selectFallbackDisplay(displays: displays, mouseDisplayId: mouseDisplayId) else { return .unavailable }
            return .fallbackMenuBar(displayId: target.displayId, anchorRect: fallbackAnchorRect(on: target, panelWidth: panelWidth), reason: reason)
        }
        guard snapshot.statusItemVisible else { return fallback(.statusItemHidden) }
        guard snapshot.hasWindow else { return fallback(.missingWindow) }
        guard snapshot.windowVisible, snapshot.windowAlpha.isFinite, snapshot.windowAlpha > 0.01 else { return fallback(.windowNotVisible) }
        guard let rect = snapshot.buttonScreenRect, rect.isFinite, rect.width >= 1, rect.height >= 1 else { return fallback(.degenerateRect) }

        func coversHalf(_ zone: ScreenRect) -> Double? {
            guard let hit = rect.intersection(zone), (hit.area / rect.area) >= 0.5, zone.contains(x: rect.midX, y: rect.midY) else { return nil }
            return hit.area
        }
        func topBand(_ f: ScreenRect, height h: Double) -> ScreenRect { ScreenRect(x: f.minX, y: f.maxY - h, width: f.width, height: h) }

        var (valid, sawNotch, sawOutside) = ([(displayId: UInt32, area: Double)](), false, false)
        for d in displays where rect.intersection(d.frame) != nil {
            if d.hasNotch, let tl = d.auxiliaryTopLeftArea, let tr = d.auxiliaryTopRightArea {
                if let area = [tl, tr].compactMap(coversHalf).max() { valid.append((d.displayId, area)) }
                else if let notch = d.notchCutoutRect, rect.intersection(notch) != nil || notch.contains(x: rect.midX, y: rect.midY) { sawNotch = true }
                else if d.isFullscreen, let area = coversHalf(topBand(d.frame, height: min(d.frame.height, d.safeAreaTop + max(rect.height, 24) + 16))) { valid.append((d.displayId, area)) }
                else if coversHalf(d.frame) != nil { sawOutside = true }
            } else {
                let bandH = min(d.frame.height, max(max(0, d.frame.maxY - d.visibleFrame.maxY), max(rect.height, 24) + 16))
                if let area = coversHalf(topBand(d.frame, height: bandH)) { valid.append((d.displayId, area)) }
                else if coversHalf(d.frame) != nil { sawOutside = true }
            }
        }
        if !valid.isEmpty {
            let chosenId = snapshot.windowScreenDisplayId.flatMap({ id in valid.contains(where: { $0.displayId == id }) ? id : nil })
                ?? valid.min { abs($0.area - $1.area) > 0.5 ? $0.area > $1.area : $0.displayId < $1.displayId }!.displayId
            if displays.first(where: { $0.displayId == chosenId })?.hasEphemeralMenuBar == true {
                return .fallbackMenuBar(displayId: chosenId, anchorRect: pinnedAnchorRect(for: rect), reason: .ephemeralMenuBar)
            }
            return .statusItem(displayId: chosenId, buttonRect: rect)
        }
        return fallback(sawNotch ? .notchOccluded : (sawOutside ? .outsideMenuBarBand : .offScreen))
    }

    public static func selectFallbackDisplay(displays: [MenuBarDisplayDescriptor], mouseDisplayId: UInt32?) -> MenuBarDisplayDescriptor? {
        if let mid = mouseDisplayId, let match = displays.first(where: { $0.displayId == mid }) { return match }
        return displays.filter(\.isMain).min { $0.displayId < $1.displayId }
            ?? displays.filter(\.isBuiltin).min { $0.displayId < $1.displayId }
            ?? displays.min { $0.displayId < $1.displayId }
    }
    public static func fallbackAnchorRect(on display: MenuBarDisplayDescriptor, panelWidth: Double = 420.0) -> ScreenRect {
        let bottomY: Double = (display.frame.maxY - display.visibleFrame.maxY) > 0.5 ? display.visibleFrame.maxY
            : (display.safeAreaTop > 0 ? display.frame.maxY - display.safeAreaTop : display.frame.maxY - 24.0)
        let usable = (display.hasNotch ? display.auxiliaryTopRightArea.flatMap { $0.width > 0 ? $0 : nil } : nil) ?? display.frame
        let anchorX = usable.width <= 32 ? usable.midX : min(max(usable.maxX - panelWidth * 0.5 - 12, usable.minX + 16), usable.maxX - 16)
        return ScreenRect(x: anchorX - 1, y: bottomY, width: 2, height: 2)
    }
    public static func pinnedAnchorRect(for buttonRect: ScreenRect) -> ScreenRect { ScreenRect(x: buttonRect.midX - 1, y: buttonRect.minY, width: 2, height: 2) }
    public static func panelFrame(anchorRect: ScreenRect, hostDisplay: MenuBarDisplayDescriptor, panelWidth: Double = 420.0, panelHeight: Double, topGap: Double = 6.0, edgeMargin: Double = 8.0) -> ScreenRect {
        let (safeW, safeH) = (max(1, CoreKit.finiteOr(panelWidth, 420)), max(1, CoreKit.finiteOr(panelHeight, 460)))
        let (gap, margin) = (max(0, CoreKit.finiteOr(topGap, 6)), max(0, CoreKit.finiteOr(edgeMargin, 8)))
        let bounds = hostDisplay.visibleFrame.width >= safeW + margin * 2 ? hostDisplay.visibleFrame : hostDisplay.frame
        let (minX, maxX) = (bounds.minX + margin, bounds.maxX - margin - safeW)
        let x = maxX >= minX ? min(max(anchorRect.midX - safeW * 0.5, minX), maxX) : bounds.minX
        var ceiling = hostDisplay.frame.maxY
        if (hostDisplay.frame.maxY - hostDisplay.visibleFrame.maxY) > 0.5 { ceiling = min(ceiling, hostDisplay.visibleFrame.maxY) }
        if hostDisplay.safeAreaTop.isFinite && hostDisplay.safeAreaTop > 0 { ceiling = min(ceiling, hostDisplay.frame.maxY - hostDisplay.safeAreaTop) }
        let topY = min(anchorRect.minY, ceiling) - gap
        let h = min(safeH, max(120, topY - (hostDisplay.visibleFrame.minY + margin)))
        return ScreenRect(x: x, y: topY - h, width: safeW, height: h)
    }
    public static func resizedPanelFrame(currentFrame: ScreenRect, newHeight: Double, hostDisplay: MenuBarDisplayDescriptor?, edgeMargin: Double = 8.0) -> ScreenRect {
        let safeH = max(1, CoreKit.finiteOr(newHeight, currentFrame.height))
        let topY = currentFrame.maxY
        let h = hostDisplay.map { min(safeH, max(120, topY - ($0.visibleFrame.minY + max(0, CoreKit.finiteOr(edgeMargin, 8))))) } ?? safeH
        return ScreenRect(x: currentFrame.minX, y: topY - h, width: currentFrame.width, height: h)
    }
}

public enum LogoAnimationMode: Equatable, Sendable { case idle, levitate, breatheOpacity }
public enum LogoAttentionDot: Equatable, Sendable { case none, waitingAmber, doneUnseenGreen }

public struct LogoVisualState: Equatable, Sendable {
    public let animation: LogoAnimationMode
    public let dot: LogoAttentionDot
    public init(animation: LogoAnimationMode, dot: LogoAttentionDot) { (self.animation, self.dot) = (animation, dot) }
    public static func resolve(anyBusy: Bool, anyWaiting: Bool, anyDoneUnseen: Bool, reduceMotion: Bool) -> LogoVisualState {
        LogoVisualState(animation: !anyBusy ? .idle : (reduceMotion ? .breatheOpacity : .levitate), dot: anyWaiting ? .waitingAmber : (anyDoneUnseen ? .doneUnseenGreen : .none))
    }
}

public enum SessionSurfaceBadge: String, Equatable, Sendable {
    case cli = "CLI", desktop = "Desktop", ide = "IDE"
    public static func from(entrypoint: String?, surface: String? = nil) -> SessionSurfaceBadge? {
        switch (surface ?? entrypoint).map({ CoreKit.trim($0).lowercased() }) {
        case "antigravity-ide", "ide": .ide
        case "antigravity", "desktop": .desktop
        case "antigravity-cli", "cli", "agy": .cli
        default: nil
        }
    }
}

public struct LiveSessionResolution: Equatable, Sendable {
    public let status: SessionStatus
    public let waitingFor: String?
    public let waitingToolName: String?
    public let hasError: Bool
    public let faultReason: String?

    public init(
        status: SessionStatus,
        waitingFor: String? = nil,
        waitingToolName: String? = nil,
        hasError: Bool = false,
        faultReason: String? = nil
    ) {
        self.status = status
        self.waitingFor = waitingFor
        self.waitingToolName = waitingToolName.flatMap(CoreKit.nonEmpty)
        self.hasError = hasError
        self.faultReason = faultReason.flatMap(CoreKit.nonEmpty)
    }
}

extension SessionLogic {
    public static func resolveLiveSessionStatus(
        swarmWorkerBusy: Bool, rawStatus: String?, notFullyIdle: Bool, transcriptSummary: TranscriptSummary?,
        transcriptFileMtime: TimeInterval?, now: TimeInterval, waitingRecencySeconds: TimeInterval = 3600, busyRecencySeconds: TimeInterval = 180,
        waitingToolGate: LiveWaitingToolGate? = nil, trailingFault: LiveStepFault? = nil
    ) -> (status: SessionStatus, waitingFor: String?) {
        if let gate = waitingToolGate {
            return (.waiting, gate.isInputQuestion ? "input needed" : "tool confirmation")
        }
        if swarmWorkerBusy { return (.busy, nil) }
        let pending = transcriptSummary?.pendingToolNames ?? []
        let pendingNonSwarm = pending.filter { $0 != "swarm_wait" }
        let onlySwarmWait = !pending.isEmpty && pendingNonSwarm.isEmpty
        let waitingRecent = notFullyIdle || transcriptFileMtime.map { (now - $0) < waitingRecencySeconds } ?? true
        if transcriptSummary?.isWaitingForQuestion == true && waitingRecent { return (.waiting, "input needed") }
        if let raw = CoreKit.nonEmpty(rawStatus)?.uppercased() {
            let needsConfirm = raw.contains("CONFIRM") || raw.contains("PERMISSION") || raw.contains("APPROVAL")
            if needsConfirm || raw.contains("WAITING") { return (.waiting, needsConfirm ? "permission prompt" : "input needed") }
            if raw.contains("RUNNING") || raw.contains("BUSY") || raw.contains("EXECUTING") { return (.busy, nil) }
        }
        if notFullyIdle { return (.busy, nil) }
        if trailingFault != nil || transcriptSummary?.lastStepHadError == true { return (.idle, nil) }
        let busyRecent = transcriptFileMtime.map { (now - $0) < busyRecencySeconds }
            ?? transcriptSummary?.lastStepAt.map { (now - $0.timeIntervalSince1970) < busyRecencySeconds } ?? true
        if let ts = transcriptSummary {
            if (ts.lastStepStatus == .running || !pendingNonSwarm.isEmpty) && busyRecent { return (.busy, nil) }
            if onlySwarmWait { return (.idle, nil) }
            if (ts.lastStepType == .userInput || ts.lastStepType == .generic) && !ts.lastStepHadError && busyRecent { return (.busy, nil) }
        }
        return (.idle, nil)
    }

    public static func resolveLiveSessionDetail(
        swarmWorkerBusy: Bool,
        rawStatus: String?,
        notFullyIdle: Bool,
        transcriptSummary: TranscriptSummary?,
        transcriptFileMtime: TimeInterval?,
        dbTelemetry: ConversationDBTelemetry?,
        now: TimeInterval,
        waitingRecencySeconds: TimeInterval = 3600,
        busyRecencySeconds: TimeInterval = 180
    ) -> LiveSessionResolution {
        let gate = dbTelemetry?.activeWaitingToolGate
        let fault = dbTelemetry?.trailingFault
        var (status, waitFor) = resolveLiveSessionStatus(
            swarmWorkerBusy: swarmWorkerBusy,
            rawStatus: rawStatus,
            notFullyIdle: notFullyIdle,
            transcriptSummary: transcriptSummary,
            transcriptFileMtime: transcriptFileMtime,
            now: now,
            waitingRecencySeconds: waitingRecencySeconds,
            busyRecencySeconds: busyRecencySeconds,
            waitingToolGate: gate,
            trailingFault: fault
        )
        let dbAct = dbTelemetry?.lastObservedActivityAt
        let freshGen = dbTelemetry?.activeGeneratingStep != nil
            && dbAct.map { $0.isFinite && $0 > 946_684_800.0 && (now - $0) >= -5.0 && (now - $0) <= 120.0 } == true
        if status == .idle && freshGen {
            status = .busy
            waitFor = nil
        }

        let waitingToolName: String? = (status == .waiting) ? gate?.toolName : nil
        let hasError: Bool
        let faultReason: String?
        if status == .busy || status == .waiting {
            hasError = false
            faultReason = nil
        } else if let f = fault {
            hasError = true
            faultReason = f.shortReason
        } else if let dbMax = dbTelemetry?.latestStepIndex, let txMax = transcriptSummary?.lastStepIndex, dbMax > txMax {
            // DB is strictly newer than transcript and has no trailing fault
            hasError = false
            faultReason = nil
        } else if transcriptSummary?.lastStepHadError == true {
            hasError = true
            faultReason = transcriptSummary?.lastStepStatus == .invalid ? "INVALID STEP" : "STEP ERROR"
        } else {
            hasError = false
            faultReason = nil
        }

        return LiveSessionResolution(
            status: status,
            waitingFor: waitFor,
            waitingToolName: waitingToolName,
            hasError: hasError,
            faultReason: faultReason
        )
    }
}
