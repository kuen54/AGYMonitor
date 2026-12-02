import Foundation

// App presentation surface (menu bar vs notch), visibility & global hotkey reducer.
public enum AppDisplaySurface: String, Equatable, CaseIterable, Sendable { case menubar, notch }

public struct AppPresentationState: Equatable, Sendable {
    public var surface: AppDisplaySurface
    public var popoverOpen, notchOpen, isNotchControllerRunning, hotkeyEnabled, isHotkeyRegistered: Bool
    public var isPanelVisible: Bool { surface == .menubar ? popoverOpen : notchOpen }
    public var isStatusItemVisible: Bool { surface == .menubar }
    public var isMenuBarLogoActive: Bool { surface == .menubar }

    public init(
        surface: AppDisplaySurface = .menubar, popoverOpen: Bool = false, notchOpen: Bool = false,
        isNotchControllerRunning: Bool = false, hotkeyEnabled: Bool = true, isHotkeyRegistered: Bool = false
    ) {
        (self.surface, self.popoverOpen, self.notchOpen, self.isNotchControllerRunning, self.hotkeyEnabled, self.isHotkeyRegistered) =
            (surface, popoverOpen, notchOpen, isNotchControllerRunning, hotkeyEnabled, isHotkeyRegistered)
    }
}

public enum AppPresentationEvent: Equatable, Sendable {
    case displaySurfaceChanged(AppDisplaySurface), popoverShown, popoverClosed, notchOpenChanged(Bool)
    case hotkeyPreferenceChanged(Bool), hotkeyRegistrationFailed, reopenRequested, globalHotkeyTriggered
    case statusItemLeftClicked, statusItemRightClicked, appWillTerminate
}

public enum AppPresentationEffect: Equatable, Sendable {
    case startNotchController, stopNotchController, setStatusItemVisible(Bool), setMenuBarLogoActive(Bool)
    case openPopover, closePopover, showStatusContextMenu, revealNotch, toggleNotch
    case syncPanelVisibility(Bool), registerHotkey, unregisterHotkey
}

public enum AppPresentationMachine {
    @discardableResult
    public static func reduce(_ state: inout AppPresentationState, event: AppPresentationEvent) -> [AppPresentationEffect] {
        let prevVisible = state.isPanelVisible
        var effects: [AppPresentationEffect] = []

        switch event {
        case .displaySurfaceChanged(let next):
            state.surface = next
            if next == .menubar {
                if state.isNotchControllerRunning {
                    (state.isNotchControllerRunning, state.notchOpen) = (false, false)
                    effects.append(.stopNotchController)
                }
                effects += [.setMenuBarLogoActive(true), .setStatusItemVisible(true)]
            } else {
                if state.popoverOpen {
                    state.popoverOpen = false
                    effects.append(.closePopover)
                }
                effects += [.setMenuBarLogoActive(false), .setStatusItemVisible(false)]
                if !state.isNotchControllerRunning {
                    state.isNotchControllerRunning = true
                    effects.append(.startNotchController)
                }
            }
        case .popoverShown: state.popoverOpen = true
        case .popoverClosed: state.popoverOpen = false
        case .notchOpenChanged(let open): state.notchOpen = state.isNotchControllerRunning ? open : false
        case .hotkeyPreferenceChanged(let enabled):
            state.hotkeyEnabled = enabled
            if enabled != state.isHotkeyRegistered {
                state.isHotkeyRegistered = enabled
                effects.append(enabled ? .registerHotkey : .unregisterHotkey)
            }
        case .hotkeyRegistrationFailed: state.isHotkeyRegistered = false
        case .reopenRequested:
            if state.surface == .notch { return [.revealNotch] }
            effects = [.setStatusItemVisible(true), .setMenuBarLogoActive(true)] + (state.popoverOpen ? [] : [.openPopover])
        case .globalHotkeyTriggered:
            return state.surface == .notch ? [.toggleNotch] : [state.popoverOpen ? .closePopover : .openPopover]
        case .statusItemLeftClicked:
            return state.surface == .menubar ? [state.popoverOpen ? .closePopover : .openPopover] : []
        case .statusItemRightClicked:
            return state.surface == .menubar ? (state.popoverOpen ? [.closePopover] : []) + [.showStatusContextMenu] : []
        case .appWillTerminate:
            if state.isHotkeyRegistered {
                state.isHotkeyRegistered = false
                effects.append(.unregisterHotkey)
            }
            if state.isNotchControllerRunning {
                (state.isNotchControllerRunning, state.notchOpen) = (false, false)
                effects.append(.stopNotchController)
            }
            state.popoverOpen = false
        }

        if state.isPanelVisible != prevVisible { effects.append(.syncPanelVisibility(state.isPanelVisible)) }
        return effects
    }
}
