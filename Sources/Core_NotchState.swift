import Foundation

// Notch hover, fullscreen edge-reveal, modal-lock, split geometry & multi-display coordinator.
public enum NotchTiming {
    public static let openDwell: TimeInterval = 0.18
    public static let closeGrace: TimeInterval = 0.12
    public static let rebuildDebounce: TimeInterval = 0.30
    public static let panelShrinkDelay: TimeInterval = 0.42
}

public enum NotchPanelBackingMode: Equatable, Sendable { case compact, expanded }
public enum NotchModalLock: Hashable, Sendable { case languageMenu, optionsMenu, clearArchiveAlert, custom(String) }
public enum NotchPhase: Equatable, Sendable { case hidden, closedPill, openingDwell, open, closingGrace }

public struct NotchPointerSample: Equatable, Sendable {
    public let onScreen, inHoverBand, inContentRect, inRevealEdge, inRevealBand, inClickableWing: Bool
    public static let outside = NotchPointerSample(onScreen: false, inHoverBand: false, inContentRect: false, inRevealEdge: false, inRevealBand: false, inClickableWing: false)

    public init(onScreen: Bool, inHoverBand: Bool, inContentRect: Bool, inRevealEdge: Bool, inRevealBand: Bool, inClickableWing: Bool = false) {
        (self.onScreen, self.inHoverBand, self.inContentRect, self.inRevealEdge, self.inRevealBand, self.inClickableWing) =
            (onScreen, inHoverBand, inContentRect, inRevealEdge, inRevealBand, inClickableWing)
    }
}

public struct NotchState: Equatable, Sendable {
    public var phase: NotchPhase
    public var isFullscreen, revealArmed, awaitingPointerEntry: Bool
    public var modalLocks: Set<NotchModalLock>
    public var lastPointerSample: NotchPointerSample?
    public var isOpen: Bool { phase == .open || phase == .closingGrace }
    public var isPinnedOpen: Bool { !modalLocks.isEmpty }
    public var hoverCanOpen: Bool { !isFullscreen || revealArmed }

    public init(
        phase: NotchPhase = .closedPill, isFullscreen: Bool = false, revealArmed: Bool = false,
        modalLocks: Set<NotchModalLock> = [], awaitingPointerEntry: Bool = false, lastPointerSample: NotchPointerSample? = nil
    ) {
        (self.phase, self.isFullscreen, self.revealArmed, self.modalLocks, self.awaitingPointerEntry, self.lastPointerSample) =
            (phase, isFullscreen, revealArmed, modalLocks, awaitingPointerEntry, lastPointerSample)
    }
}

public enum NotchEvent: Equatable, Sendable {
    case pointerMoved(NotchPointerSample), openDwellFired(NotchPointerSample), closeGraceFired(NotchPointerSample)
    case fullscreenChanged(Bool), modalLockAcquired(NotchModalLock), modalLockReleased(NotchModalLock, pointer: NotchPointerSample)
    case explicitReveal, explicitClose, explicitToggle, outsideClick, escapePressed, invalidatePointerSample
}

public enum NotchEffect: Equatable, Sendable {
    case scheduleOpenDwell, cancelOpenDwell, scheduleCloseGrace, cancelCloseGrace
    case setInteractive(Bool), focusPanel, resignKeyIfNeeded, syncSessionMonitor(active: Bool), refreshUsage, applyPanelPresentation
}

public struct NotchPanelPresentation: Equatable, Sendable {
    public let visible, ignoresMouseEvents: Bool
    public init(visible: Bool, ignoresMouseEvents: Bool) { (self.visible, self.ignoresMouseEvents) = (visible, ignoresMouseEvents) }
}

public enum NotchMachine {
    private static func restingClosedPhase(for s: NotchState) -> NotchPhase { (s.isFullscreen && !s.revealArmed) ? .hidden : .closedPill }
    private static func closePanelEffects(_ s: inout NotchState) -> [NotchEffect] {
        (s.phase, s.awaitingPointerEntry) = (restingClosedPhase(for: s), false)
        return [.cancelOpenDwell, .cancelCloseGrace, .setInteractive(false), .resignKeyIfNeeded, .syncSessionMonitor(active: false), .applyPanelPresentation]
    }

    @discardableResult
    public static func reduce(_ state: inout NotchState, event: NotchEvent) -> [NotchEffect] {
        switch event {
        case .pointerMoved(let s):
            if s == state.lastPointerSample { return [] }
            state.lastPointerSample = s
            if !state.isFullscreen { state.revealArmed = false }
            else if s.inRevealEdge { state.revealArmed = true }
            else if !state.isOpen && s.onScreen && !s.inRevealBand { state.revealArmed = false }

            var effects: [NotchEffect] = []
            if state.isOpen {
                let inside = s.onScreen && s.inContentRect
                if inside { state.awaitingPointerEntry = false }
                if state.isPinnedOpen || inside {
                    if state.phase == .closingGrace {
                        state.phase = .open
                        effects.append(.cancelCloseGrace)
                    }
                } else if !(state.phase == .open && state.awaitingPointerEntry) && state.phase != .closingGrace {
                    (state.phase, state.awaitingPointerEntry) = (.closingGrace, false)
                    effects.append(.scheduleCloseGrace)
                }
            } else {
                state.awaitingPointerEntry = false
                if s.onScreen && s.inHoverBand && state.hoverCanOpen {
                    if state.phase != .openingDwell {
                        state.phase = .openingDwell
                        effects.append(.scheduleOpenDwell)
                    }
                } else {
                    if state.phase == .openingDwell { effects.append(.cancelOpenDwell) }
                    state.phase = restingClosedPhase(for: state)
                }
            }
            return effects + [.applyPanelPresentation]

        case .openDwellFired(let s):
            guard state.phase == .openingDwell else { return [] }
            (state.lastPointerSample, state.awaitingPointerEntry) = (nil, false)
            guard s.onScreen && s.inHoverBand && state.hoverCanOpen else {
                state.phase = restingClosedPhase(for: state)
                return [.applyPanelPresentation]
            }
            state.phase = .open
            return [.cancelOpenDwell, .cancelCloseGrace, .setInteractive(true), .syncSessionMonitor(active: true), .refreshUsage, .applyPanelPresentation]

        case .closeGraceFired(let s):
            // Never let a stale grace timer close an explicitly revealed notch awaiting pointer entry.
            guard state.phase == .closingGrace || (state.phase == .open && !state.awaitingPointerEntry) else { return [] }
            state.lastPointerSample = nil
            if state.isPinnedOpen || (s.onScreen && s.inContentRect) {
                state.phase = .open
                if s.onScreen && s.inContentRect { state.awaitingPointerEntry = false }
                return [.cancelCloseGrace, .applyPanelPresentation]
            }
            return closePanelEffects(&state)

        case .fullscreenChanged(let isFS):
            if state.isFullscreen != isFS { state.revealArmed = false }
            (state.isFullscreen, state.lastPointerSample, state.awaitingPointerEntry) = (isFS, nil, false)
            var effects: [NotchEffect] = []
            if !state.isOpen {
                if state.phase == .openingDwell && !state.hoverCanOpen {
                    effects.append(.cancelOpenDwell)
                    state.phase = restingClosedPhase(for: state)
                } else if state.phase != .openingDwell {
                    state.phase = restingClosedPhase(for: state)
                }
            }
            return effects + [.applyPanelPresentation]

        case .modalLockAcquired(let lock):
            state.modalLocks.insert(lock)
            state.lastPointerSample = nil
            if !state.isOpen {
                let wasDwell = state.phase == .openingDwell
                state.phase = .open
                return (wasDwell ? [.cancelOpenDwell] : []) + [.cancelCloseGrace, .setInteractive(true), .syncSessionMonitor(active: true), .applyPanelPresentation]
            }
            if state.phase == .closingGrace {
                state.phase = .open
                return [.cancelCloseGrace, .applyPanelPresentation]
            }
            return [.cancelCloseGrace]

        case .modalLockReleased(let lock, let ptr):
            state.modalLocks.remove(lock)
            state.lastPointerSample = nil
            guard state.modalLocks.isEmpty, state.isOpen else { return [] }
            state.awaitingPointerEntry = false
            if !ptr.onScreen || !ptr.inContentRect {
                state.phase = .closingGrace
                return [.scheduleCloseGrace, .applyPanelPresentation]
            }
            if state.phase == .closingGrace {
                state.phase = .open
                return [.cancelCloseGrace, .applyPanelPresentation]
            }
            return [.applyPanelPresentation]

        case .explicitReveal:
            (state.lastPointerSample, state.awaitingPointerEntry) = (nil, true)
            let wasOpen = state.isOpen
            state.phase = .open
            return [.cancelOpenDwell, .cancelCloseGrace] + (wasOpen ? [] : [.setInteractive(true), .syncSessionMonitor(active: true), .refreshUsage]) + [.applyPanelPresentation, .focusPanel]

        case .explicitClose, .outsideClick, .escapePressed:
            guard !state.isPinnedOpen else { return [] }
            (state.awaitingPointerEntry, state.lastPointerSample) = (false, nil)
            if state.isOpen { return closePanelEffects(&state) }
            if state.phase == .openingDwell {
                state.phase = restingClosedPhase(for: state)
                return [.cancelOpenDwell, .applyPanelPresentation]
            }
            return []

        case .explicitToggle:
            return reduce(&state, event: state.isOpen ? .explicitClose : .explicitReveal)

        case .invalidatePointerSample:
            state.lastPointerSample = nil
            return []
        }
    }

    public static func panelPresentation(for state: NotchState, pointer: NotchPointerSample) -> NotchPanelPresentation {
        let visible = !state.isFullscreen || state.isOpen || (state.revealArmed && pointer.inRevealBand)
        guard visible else { return NotchPanelPresentation(visible: false, ignoresMouseEvents: true) }
        return NotchPanelPresentation(visible: true, ignoresMouseEvents: !(state.isOpen ? pointer.inContentRect : (pointer.inHoverBand || pointer.inClickableWing)))
    }
}

public struct NotchGeometryState: Equatable, Sendable {
    public var closedWidth, closedHeight, openWidth, openHeight, leftWingWidth, rightWingWidth: Double
    public var compactGapOffset: Double { (rightWingWidth - leftWingWidth) / 2.0 }

    public init(closedWidth: Double = 0, closedHeight: Double = 0, openWidth: Double = 0, openHeight: Double = 0, leftWingWidth: Double = 39, rightWingWidth: Double = 56) {
        (self.closedWidth, self.closedHeight, self.openWidth, self.openHeight, self.leftWingWidth, self.rightWingWidth) =
            (closedWidth, closedHeight, openWidth, openHeight, leftWingWidth, rightWingWidth)
    }
    @discardableResult
    public mutating func updateContentSize(width: Double, height: Double, isOpen: Bool) -> Bool {
        guard width > 1, height > 1 else { return false }
        let (curW, curH) = contentSize(isOpen: isOpen)
        guard abs(width - curW) > 0.5 || abs(height - curH) > 0.5 else { return false }
        if isOpen { (openWidth, openHeight) = (width, height) } else { (closedWidth, closedHeight) = (width, height) }
        return true
    }
    @discardableResult
    public mutating func updateWingWidths(left: Double? = nil, right: Double? = nil) -> Bool {
        var changed = false
        if let l = left, l > 0, abs(l - leftWingWidth) > 0.5 {
            leftWingWidth = l
            changed = true
        }
        if let r = right, r > 0, abs(r - rightWingWidth) > 0.5 {
            rightWingWidth = r
            changed = true
        }
        return changed
    }
    public func contentSize(isOpen: Bool) -> (width: Double, height: Double) { isOpen ? (openWidth, openHeight) : (closedWidth, closedHeight) }
    public static func compactWindowSize(maxWidth: Double, closedNotchWidth: Double, closedNotchHeight: Double, leftWingWidth: Double, rightWingWidth: Double, hasActiveWing: Bool) -> (width: Double, height: Double) {
        let nw = max(0, closedNotchWidth)
        let halfSpan = nw / 2.0 + max(max(0, leftWingWidth), max(0, rightWingWidth)) + (hasActiveWing ? 96.0 : 48.0)
        return (min(max(1.0, maxWidth), max(nw + 260.0, ceil(halfSpan * 2.0))), max(max(0, closedNotchHeight) + 24.0, 60.0))
    }
}

public struct NotchDisplayDescriptor: Equatable, Sendable {
    public let displayId: UInt32
    public let isBuiltin, isMain, isFullscreen: Bool
    public init(displayId: UInt32, isBuiltin: Bool, isMain: Bool, isFullscreen: Bool) {
        (self.displayId, self.isBuiltin, self.isMain, self.isFullscreen) = (displayId, isBuiltin, isMain, isFullscreen)
    }
}

public struct NotchCoordinatorState: Equatable, Sendable {
    public var isStarted = false
    public var displays: [UInt32: NotchState] = [:]
    public var appliedVisibility: [UInt32: Bool] = [:]
    public var rebuildGeneration = 0
    public init() {}
    public var anyOpen: Bool { displays.values.contains(where: \.isOpen) }
}

public struct NotchScreenReconcilePlan: Equatable, Sendable {
    public let removed, kept: [UInt32]
    public let added: [NotchDisplayDescriptor]
    public let keptEffects: [UInt32: [NotchEffect]]
    public init(removed: [UInt32], kept: [UInt32], added: [NotchDisplayDescriptor], keptEffects: [UInt32: [NotchEffect]] = [:]) {
        (self.removed, self.kept, self.added, self.keptEffects) = (removed, kept, added, keptEffects)
    }
}

public enum NotchCoordinatorMachine {
    @discardableResult
    public static func start(_ state: inout NotchCoordinatorState) -> Bool {
        guard !state.isStarted else { return false }
        state.isStarted = true
        state.rebuildGeneration += 1
        return true
    }
    @discardableResult
    public static func stop(_ state: inout NotchCoordinatorState) -> [UInt32] {
        guard state.isStarted || !state.displays.isEmpty else { return [] }
        let removed = state.displays.keys.sorted()
        state.isStarted = false
        state.displays.removeAll()
        state.appliedVisibility.removeAll()
        state.rebuildGeneration += 1
        return removed
    }
    public static func scheduleRebuild(_ state: inout NotchCoordinatorState) -> Int? {
        guard state.isStarted else { return nil }
        state.rebuildGeneration += 1
        return state.rebuildGeneration
    }
    public static func isCurrentRebuild(_ state: NotchCoordinatorState, generation: Int) -> Bool {
        state.isStarted && state.rebuildGeneration == generation
    }
    public static func reconcileScreens(_ state: inout NotchCoordinatorState, descriptors: [NotchDisplayDescriptor]) -> NotchScreenReconcilePlan {
        let removed = Set(state.displays.keys).subtracting(descriptors.map(\.displayId)).sorted()
        for id in removed {
            state.displays.removeValue(forKey: id)
            state.appliedVisibility.removeValue(forKey: id)
        }
        var (kept, added, keptEffects) = ([UInt32](), [NotchDisplayDescriptor](), [UInt32: [NotchEffect]]())
        for d in descriptors {
            if var existing = state.displays[d.displayId] {
                let eff = NotchMachine.reduce(&existing, event: d.isFullscreen != existing.isFullscreen ? .fullscreenChanged(d.isFullscreen) : .invalidatePointerSample)
                if !eff.isEmpty { keptEffects[d.displayId] = eff }
                state.displays[d.displayId] = existing
                kept.append(d.displayId)
            } else {
                state.displays[d.displayId] = NotchState(phase: d.isFullscreen ? .hidden : .closedPill, isFullscreen: d.isFullscreen)
                added.append(d)
            }
        }
        return NotchScreenReconcilePlan(removed: removed, kept: kept, added: added, keptEffects: keptEffects)
    }
    public static func invalidatePointerSample(_ state: inout NotchCoordinatorState, displayId: UInt32) {
        guard var ds = state.displays[displayId] else { return }
        _ = NotchMachine.reduce(&ds, event: .invalidatePointerSample)
        state.displays[displayId] = ds
    }
    public static func displaysToCloseForExclusivity(_ state: NotchCoordinatorState, openingDisplayId: UInt32) -> [UInt32] {
        state.displays.filter { $0.key != openingDisplayId && $0.value.isOpen && !$0.value.isPinnedOpen }.map(\.key).sorted()
    }
    public static func selectPrimaryDisplay(descriptors: [NotchDisplayDescriptor], mouseDisplayId: UInt32?) -> UInt32? {
        if let mid = mouseDisplayId, descriptors.contains(where: { $0.displayId == mid }) { return mid }
        return (descriptors.filter(\.isBuiltin).min { $0.displayId < $1.displayId }
            ?? descriptors.filter(\.isMain).min { $0.displayId < $1.displayId }
            ?? descriptors.min { $0.displayId < $1.displayId })?.displayId
    }
    public static func updateVisibility(_ state: inout NotchCoordinatorState, displayId: UInt32, visible: Bool) -> (changed: Bool, shouldAnimate: Bool) {
        if let prev = state.appliedVisibility[displayId] {
            guard prev != visible else { return (false, false) }
            state.appliedVisibility[displayId] = visible
            return (true, true)
        }
        state.appliedVisibility[displayId] = visible
        return (true, false)
    }
}
