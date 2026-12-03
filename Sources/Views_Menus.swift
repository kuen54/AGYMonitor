import SwiftUI
import AppKit

// Closure-backed NSMenu helper eliminating per-action @objc selector boilerplate.

private final class MenuActionBox: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

private func makeToolbarButton(width: CGFloat, target: AnyObject, action: Selector) -> NSButton {
    let btn = NSButton(frame: NSRect(x: 0, y: 0, width: width, height: 22))
    btn.isBordered = false
    btn.target = target
    btn.action = action
    btn.setContentHuggingPriority(.required, for: .horizontal)
    btn.widthAnchor.constraint(equalToConstant: width).isActive = true
    btn.heightAnchor.constraint(equalToConstant: 22).isActive = true
    return btn
}

// MARK: - Language Switcher

struct LanguageSwitcher: NSViewRepresentable {
    @ObservedObject var store: UsageStore

    func makeNSView(context: Context) -> NSButton {
        let btn = makeToolbarButton(width: 26, target: context.coordinator, action: #selector(Coordinator.showMenu(_:)))
        btn.bezelStyle = .inline
        btn.font = .monospacedSystemFont(ofSize: 9.5, weight: .semibold)
        return btn
    }

    func updateNSView(_ btn: NSButton, context: Context) {
        context.coordinator.notchVM = context.environment.notchViewModel
        btn.attributedTitle = NSAttributedString(string: store.language.displayName, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: NSColor(context.environment.agyTheme.inkSecondary),
        ])
        btn.needsDisplay = true
    }

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    class Coordinator: NSObject, NSMenuDelegate {
        let store: UsageStore
        weak var notchVM: NotchViewModel?
        init(store: UsageStore) { self.store = store }

        @objc func showMenu(_ sender: NSButton) {
            let menu = NSMenu()
            menu.delegate = self
            for lang in AppLanguage.allCases {
                let item = NSMenuItem(title: lang.displayName, action: #selector(pick(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = lang
                if lang == store.language { item.state = .on }
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        }

        @objc func pick(_ item: NSMenuItem) {
            if let lang = item.representedObject as? AppLanguage { store.setLanguage(lang) }
        }
        func menuWillOpen(_ menu: NSMenu) { notchVM?.acquireModalLock(.languageMenu) }
        func menuDidClose(_ menu: NSMenu) { notchVM?.releaseModalLock(.languageMenu) }
    }
}

// MARK: - Options Menu ("⋯")

struct OptionsMenu: NSViewRepresentable {
    @ObservedObject var store: UsageStore
    let loc: Localizer
    var onClose: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSButton {
        let btn = makeToolbarButton(width: 24, target: context.coordinator, action: #selector(Coordinator.showMenu(_:)))
        let desc = loc("optionsMenuHelp")
        btn.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: desc)
        btn.setAccessibilityLabel(desc)
        btn.toolTip = desc
        btn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        btn.imageScaling = .scaleProportionallyDown
        return btn
    }

    func updateNSView(_ btn: NSButton, context: Context) {
        context.coordinator.loc = loc
        context.coordinator.notchVM = context.environment.notchViewModel
        context.coordinator.onClose = onClose
        let desc = loc("optionsMenuHelp")
        if btn.toolTip != desc {
            btn.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: desc)
            btn.setAccessibilityLabel(desc)
            btn.toolTip = desc
        }
        btn.contentTintColor = NSColor(context.environment.agyTheme.inkSecondary)
        btn.needsDisplay = true
    }

    func makeCoordinator() -> Coordinator { Coordinator(store: store, loc: loc, onClose: onClose) }

    class Coordinator: NSObject, NSMenuDelegate {
        let store: UsageStore
        var loc: Localizer
        var onClose: (() -> Void)?
        weak var notchVM: NotchViewModel?

        init(store: UsageStore, loc: Localizer, onClose: (() -> Void)? = nil) {
            self.store = store
            self.loc = loc
            self.onClose = onClose
        }

        @objc func invoke(_ item: NSMenuItem) { (item.representedObject as? MenuActionBox)?.run() }
        func menuWillOpen(_ menu: NSMenu) { notchVM?.acquireModalLock(.optionsMenu) }
        func menuDidClose(_ menu: NSMenu) { notchVM?.releaseModalLock(.optionsMenu) }

        @objc func showMenu(_ sender: NSButton) {
            let menu = makeMenu()
            menu.delegate = self
            menu.addItem(makeItem(loc("menuExportSpecimen"), key: "e", mods: .command) { [self] in
                dismissPanelForModal()
                let s = store
                Task { @MainActor in SpecimenWindowController.shared.present(store: s) }
            })
            menu.addItem(.separator())
            menu.addItem(makeSubmenuItem(loc("menuAppearance"), makeAppearanceSubmenu()))
            menu.addItem(makeSubmenuItem(loc("menuCraftAndWallpaper"), makeCraftSubmenu()))
            menu.addItem(makeSubmenuItem(loc("menuDataAndShortcuts"), makeDataSubmenu()))
            menu.addItem(.separator())
            let up = store.updateService.state
            if let av = up.availableUpdate {
                menu.addItem(makeItem(String(format: loc("updateMenuAvailableFmt"), av.version.displayTag)) { [self] in
                    store.updateService.openReleasePage()
                })
            }
            menu.addItem(makeSubmenuItem(String(format: loc("menuUpdatesFmt"), up.currentVersion.displayTag), makeUpdatesSubmenu(up)))
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        }

        private func makeMenu() -> NSMenu {
            let m = NSMenu()
            m.autoenablesItems = false
            return m
        }

        private func makeItem(
            _ title: String, checked: Bool = false, enabled: Bool = true,
            key: String = "", mods: NSEvent.ModifierFlags = [], action: (() -> Void)? = nil
        ) -> NSMenuItem {
            let active = enabled && action != nil
            let item = NSMenuItem(title: title, action: active ? #selector(invoke(_:)) : nil, keyEquivalent: key)
            if !key.isEmpty { item.keyEquivalentModifierMask = mods }
            item.target = active ? self : nil
            item.representedObject = action.map(MenuActionBox.init)
            item.state = checked ? .on : .off
            item.isEnabled = enabled
            return item
        }

        private func makeSubmenuItem(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            return item
        }

        private func makeChoiceSubmenu<T: Equatable>(
            _ cases: [T], current: T, label: (T) -> String, keyFor: ((T) -> String)? = nil, onPick: @escaping (T) -> Void
        ) -> NSMenu {
            let menu = NSMenu()
            for c in cases {
                let key = keyFor?(c) ?? ""
                menu.addItem(makeItem(label(c), checked: c == current, key: key, mods: key.isEmpty ? [] : .command) { onPick(c) })
            }
            return menu
        }

        private func makeAppearanceSubmenu() -> NSMenu {
            let menu = makeMenu()
            menu.addItem(makeItem(loc("displayModeHeader"), enabled: false))
            for mode in DisplayMode.allCases {
                menu.addItem(makeItem(mode.label(loc), checked: store.displayMode == mode) { [self] in store.setDisplayMode(mode) })
            }
            menu.addItem(.separator())
            menu.addItem(makeSubmenuItem(loc("themeHeader"),
                makeChoiceSubmenu(TelemetryThemePreset.allCases, current: store.themePreset, label: { $0.label(loc) }) { [self] in store.setThemePreset($0) }))
            menu.addItem(makeSubmenuItem(loc("visualModeHeader"),
                makeChoiceSubmenu(TelemetryVisualMode.allCases, current: store.visualMode, label: { $0.label(loc) },
                                  keyFor: { $0 == .instrument ? "i" : "" }) { [self] in store.setVisualMode($0) }))
            menu.addItem(makeSubmenuItem(loc("metricHeader"),
                makeChoiceSubmenu(MenuBarMetricPreference.allCases, current: store.menuBarMetric, label: { $0.label(loc) }) { [self] in store.setMenuBarMetric($0) }))
            return menu
        }

        private func makeCraftSubmenu() -> NSMenu {
            let menu = makeMenu()
            let prefs = store.craftPreferences
            menu.addItem(makeItem(loc("craftHapticsToggle"), checked: prefs.hapticsEnabled) { [self] in
                let next = !store.craftPreferences.hapticsEnabled
                store.setHapticsEnabled(next)
                Task { @MainActor in
                    if next && store.visualMode == .instrument { CraftEngine.shared.tickDetent(enabled: true) }
                    else if !next { CraftEngine.shared.cancelPendingHapticCadence() }
                }
            })
            if store.visualMode != .instrument { menu.addItem(makeItem(loc("craftHapticsInstrumentNote"), enabled: false)) }
            menu.addItem(makeItem(loc("craftChimesToggle"), checked: prefs.acousticChimesEnabled) { [self] in
                let next = !store.craftPreferences.acousticChimesEnabled
                store.setAcousticChimesEnabled(next)
                if next { Task { @MainActor in CraftEngine.shared.playCue(.turnDoneChord, enabled: true) } }
            })
            menu.addItem(.separator())
            menu.addItem(makeItem(loc("craftDailyWallpaperToggle"), checked: prefs.dailyWallpaperEnabled) { [self] in
                store.setDailyWallpaperEnabled(!store.craftPreferences.dailyWallpaperEnabled)
            })
            menu.addItem(makeSubmenuItem(loc("craftWallpaperStyleHeader"),
                makeChoiceSubmenu(BlueprintWallpaperStyle.allCases, current: prefs.wallpaperStyle,
                                  label: { $0 == .darkMonolith ? loc("craftWallpaperDark") : loc("craftWallpaperLight") }) { [self] in
                    store.setWallpaperStyle($0)
                }))
            menu.addItem(makeItem(loc("craftWallpaperApplyNow")) { [self] in store.applyBlueprintWallpaperNow() })
            menu.addItem(makeItem(loc("craftWallpaperRestore"), enabled: store.canRestorePreviousWallpaper) { [self] in store.restorePreviousWallpaper() })
            return menu
        }

        private func makeDataSubmenu() -> NSMenu {
            let menu = makeMenu()
            menu.addItem(makeItem(loc("additionalSourcesHeader"), enabled: false))
            menu.addItem(makeItem("Antigravity (~/.gemini)", checked: true, enabled: false))
            menu.addItem(makeItem("Codex (~/.codex)", checked: store.isSourceEnabled(.codex)) { [self] in store.toggleDataSource(.codex) })
            menu.addItem(makeItem("Claude Code (~/.claude)", checked: store.isSourceEnabled(.claudeCode)) { [self] in store.toggleDataSource(.claudeCode) })
            menu.addItem(.separator())
            menu.addItem(makeItem(loc("hotkeyToggle"), checked: store.globalHotkeyEnabled) { [self] in store.setGlobalHotkeyEnabled(!store.globalHotkeyEnabled) })
            menu.addItem(.separator())
            menu.addItem(makeItem(loc("archiveToggle"), checked: store.archiveHistoryLocally) { [self] in store.setArchiveHistoryLocally(!store.archiveHistoryLocally) })
            let count = store.archivedDayCount
            menu.addItem(makeItem(count > 0 ? String(format: loc("archiveCount"), count) : loc("archiveNote"), enabled: false))
            menu.addItem(makeItem(loc("archiveClear")) { [self] in confirmClearArchive() })
            return menu
        }

        private func makeUpdatesSubmenu(_ state: UpdateCheckerState) -> NSMenu {
            let menu = makeMenu()
            menu.addItem(makeItem(state.isManualChecking ? loc("updateMenuChecking") : loc("updateMenuCheck"),
                                  enabled: !state.isManualChecking) { [self] in store.checkForUpdatesManually() })
            menu.addItem(makeItem(loc("updateMenuAutoCheck"), checked: state.autoCheckEnabled) { [self] in
                store.updateService.setAutoCheckEnabled(!store.updateService.state.autoCheckEnabled)
            })
            menu.addItem(.separator())
            menu.addItem(makeItem(String(format: loc("updateMenuVersionFmt"), state.currentVersion.displayTag), enabled: false))
            return menu
        }

        private func dismissPanelForModal() {
            notchVM?.releaseModalLock(.optionsMenu)
            if let onClose { onClose() } else { notchVM?.onRequestClose?() }
        }

        private func confirmClearArchive() {
            dismissPanelForModal()
            let targetStore = store, targetLoc = loc
            DispatchQueue.main.async {
                if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
                let alert = NSAlert()
                alert.messageText = targetLoc("archiveClearTitle")
                alert.informativeText = targetLoc("archiveClearBody")
                alert.alertStyle = .warning
                alert.addButton(withTitle: targetLoc("archiveClearConfirm"))
                alert.addButton(withTitle: targetLoc("archiveClearCancel"))
                alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                if alert.runModal() == .alertFirstButtonReturn { targetStore.clearArchive() }
            }
        }
    }
}
