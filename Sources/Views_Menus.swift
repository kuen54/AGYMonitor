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
            menu.addItem(.separator())
            let syncTitle = store.pendingHardwareMigration != nil ? loc("cloudSyncMenuTitleAction") : loc("cloudSyncMenuTitle")
            menu.addItem(makeSubmenuItem(syncTitle, makeCloudSyncSubmenu()))
            return menu
        }

        private func makeCloudSyncSubmenu() -> NSMenu {
            let menu = makeMenu()
            let syncState = store.syncState
            menu.addItem(makeItem(loc("cloudSyncEnableToggle"), checked: store.isCloudSyncEnabled) { [self] in
                store.setCloudSyncEnabled(!store.isCloudSyncEnabled)
            })
            let statusItem = makeItem(cloudSyncStatusText(syncState), enabled: false)
            if let errMsg = syncState.phase.errorMessage, !errMsg.isEmpty {
                statusItem.toolTip = errMsg
            }
            menu.addItem(statusItem)
            let aggregation = makeItem(loc("cloudSyncAggregation"), enabled: false)
            aggregation.toolTip = loc("cloudSyncSourceScope")
            menu.addItem(aggregation)
            if let migration = store.pendingHardwareMigration {
                menu.addItem(makeItem(loc("cloudSyncResolveMigration")) { [self] in
                    CloudSyncAlertPresenter.presentHardwareMigration(
                        migration: migration,
                        store: store,
                        loc: loc,
                        dismissPanel: { [self] in dismissPanelForModal() }
                    )
                })
            }
            menu.addItem(.separator())
            menu.addItem(makeItem(loc("cloudSyncLocationHeader"), enabled: false))
            let dest = store.syncDestination
            menu.addItem(makeItem(loc("cloudSyncLocationICloud"), checked: dest.isICloudDrive) { [self] in
                store.setCloudSyncDestination(.iCloudDrive)
            })
            let customTitle: String
            if let customPath = dest.customFolderPath {
                customTitle = String(format: loc("cloudSyncLocationCustomActiveFmt"), abbreviatedFolderLabel(customPath))
            } else {
                customTitle = loc("cloudSyncLocationCustom")
            }
            menu.addItem(makeItem(customTitle, checked: !dest.isICloudDrive) { [self] in
                chooseCustomSyncFolder()
            })
            if store.isCloudSyncEnabled, let syncURL = store.syncFolderURL() {
                menu.addItem(makeItem(loc("cloudSyncShowInFinder")) { [self] in
                    dismissPanelForModal()
                    DispatchQueue.main.async {
                        if !NSWorkspace.shared.open(syncURL) {
                            NSWorkspace.shared.activateFileViewerSelecting([syncURL])
                        }
                    }
                })
            }
            menu.addItem(.separator())
            if store.isCloudSyncEnabled {
                let deviceCount = max(1, syncState.totalDeviceCount)
                menu.addItem(makeSubmenuItem(
                    String(format: loc("cloudSyncDevicesMenuFmt"), deviceCount),
                    makeSyncedDevicesSubmenu()
                ))
            } else {
                menu.addItem(makeItem(loc("cloudSyncDevicesMenuDisabled"), enabled: false))
            }
            menu.addItem(.separator())
            menu.addItem(makeItem(
                syncState.isSyncing ? loc("cloudSyncSyncingNow") : loc("cloudSyncSyncNow"),
                enabled: syncState.canSyncNow
            ) { [self] in
                store.triggerCloudSyncNow()
            })
            return menu
        }

        private func makeSyncedDevicesSubmenu() -> NSMenu {
            let menu = makeMenu()
            menu.addItem(makeItem(String(format: loc("cloudSyncThisMacFmt"), store.localSyncDeviceName), enabled: false))
            menu.addItem(.separator())
            let remoteDevices = store.syncedRemoteDevices
            if remoteDevices.isEmpty {
                menu.addItem(makeItem(loc("cloudSyncNoOtherDevices"), enabled: false))
            } else {
                for device in remoteDevices {
                    let title: String
                    if device.lastSyncedAt > 0 {
                        let ago = timeAgo(Date(timeIntervalSince1970: device.lastSyncedAt), loc)
                        title = String(format: loc("cloudSyncRemoteDeviceFmt"), device.deviceName, ago)
                    } else {
                        title = device.deviceName
                    }
                    let deviceMenu = makeMenu()
                    let versionTag = device.appVersion.isEmpty
                        ? ""
                        : (device.appVersion.hasPrefix("v") || device.appVersion.hasPrefix("V") ? device.appVersion : "v\(device.appVersion)")
                    let detailParts = [device.hardwareModel, versionTag].filter { !$0.isEmpty }
                    if !detailParts.isEmpty {
                        deviceMenu.addItem(makeItem(detailParts.joined(separator: " · "), enabled: false))
                        deviceMenu.addItem(.separator())
                    }
                    deviceMenu.addItem(makeItem(loc("cloudSyncRemoveDeviceAction")) { [self] in
                        confirmRemoveSyncedDevice(device)
                    })
                    menu.addItem(makeSubmenuItem(title, deviceMenu))
                }
            }
            return menu
        }

        private func cloudSyncStatusText(_ state: CloudSyncState) -> String {
            switch state.phase {
            case .disabled:
                return loc("cloudSyncStatusDisabled")
            case .idle:
                return state.isResolvingIdentity ? loc("cloudSyncStatusSyncing") : loc("cloudSyncStatusIdle")
            case .syncing:
                return loc("cloudSyncStatusSyncing")
            case .synced(let lastAt):
                let ago = timeAgo(Date(timeIntervalSince1970: lastAt), loc)
                let count = max(1, state.totalDeviceCount)
                if count == 1 {
                    return String(format: loc("cloudSyncStatusSyncedOneFmt"), ago)
                }
                return String(format: loc("cloudSyncStatusSyncedManyFmt"), ago, count)
            case .awaitingMigrationDecision:
                return loc("cloudSyncStatusMigrationNeeded")
            case .error(let kind, _, _):
                switch kind {
                case .iCloudUnavailable: return loc("cloudSyncErrICloudUnavailable")
                case .folderUnavailable: return loc("cloudSyncErrFolderUnavailable")
                case .permissionDenied:  return loc("cloudSyncErrPermissionDenied")
                case .ioFailure:         return loc("cloudSyncErrIOFailure")
                }
            }
        }

        private func abbreviatedFolderLabel(_ path: String) -> String {
            let tilde = (path as NSString).abbreviatingWithTildeInPath
            if tilde.count <= 34 { return tilde }
            let url = URL(fileURLWithPath: path)
            let leaf = url.lastPathComponent
            let parent = url.deletingLastPathComponent().lastPathComponent
            if !parent.isEmpty && parent != "/" && parent != leaf {
                return "…/\(parent)/\(leaf)"
            }
            return leaf.isEmpty ? tilde : leaf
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
                NSApp.activateCompat()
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

        private func chooseCustomSyncFolder() {
            dismissPanelForModal()
            let targetStore = store, targetLoc = loc
            let initialPath = store.syncDestination.customFolderPath
            DispatchQueue.main.async {
                guard NSApp.modalWindow == nil else { return }
                NSApp.activateCompat()
                let panel = NSOpenPanel()
                panel.title = targetLoc("cloudSyncFolderPickerTitle")
                panel.message = targetLoc("cloudSyncFolderPickerMessage")
                panel.prompt = targetLoc("cloudSyncFolderPickerPrompt")
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.allowsMultipleSelection = false
                if let initialPath, FileManager.default.fileExists(atPath: initialPath) {
                    panel.directoryURL = URL(fileURLWithPath: initialPath, isDirectory: true)
                }
                panel.level = .modalPanel
                panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                if panel.runModal() == .OK, let selectedURL = panel.url {
                    targetStore.setCloudSyncDestination(.customFolder(path: selectedURL.path))
                }
            }
        }

        private func confirmRemoveSyncedDevice(_ device: SyncDeviceMeta) {
            dismissPanelForModal()
            let targetStore = store, targetLoc = loc
            DispatchQueue.main.async {
                guard NSApp.modalWindow == nil else { return }
                NSApp.activateCompat()
                let alert = NSAlert()
                alert.messageText = String(format: targetLoc("cloudSyncRemoveDeviceTitleFmt"), device.deviceName)
                alert.informativeText = String(format: targetLoc("cloudSyncRemoveDeviceBodyFmt"), device.deviceName)
                alert.alertStyle = .warning
                let removeBtn = alert.addButton(withTitle: targetLoc("cloudSyncRemoveDeviceConfirm"))
                removeBtn.hasDestructiveAction = true
                let cancelBtn = alert.addButton(withTitle: targetLoc("archiveClearCancel"))
                cancelBtn.keyEquivalent = "\u{1b}"
                alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
                if alert.runModal() == .alertFirstButtonReturn {
                    targetStore.removeSyncedDevice(device.deviceId)
                }
            }
        }
    }
}

// MARK: - Cloud Sync Hardware Migration Prompt

enum CloudSyncAlertPresenter {
    static func presentHardwareMigration(
        migration: PendingHardwareMigration,
        store: UsageStore,
        loc: Localizer,
        dismissPanel: (() -> Void)? = nil
    ) {
        if Thread.isMainThread {
            dismissPanel?()
        } else {
            DispatchQueue.main.async { dismissPanel?() }
        }
        DispatchQueue.main.async {
            guard NSApp.modalWindow == nil,
                  store.pendingHardwareMigration == migration else { return }
            _ = store.consumeAutoMigrationPromptIfNeeded()
            NSApp.activateCompat()
            let alert = NSAlert()
            alert.messageText = loc("cloudSyncMigrationTitle")
            alert.informativeText = String(format: loc("cloudSyncMigrationBodyFmt"), migration.existingDeviceName)
            alert.alertStyle = .informational
            alert.addButton(withTitle: loc("cloudSyncMigrationReplace"))
            alert.addButton(withTitle: loc("cloudSyncMigrationAddNew"))
            let laterBtn = alert.addButton(withTitle: loc("cloudSyncMigrationLater"))
            laterBtn.keyEquivalent = "\u{1b}"
            alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                store.resolveHardwareMigration(.replaceOldDevice)
            case .alertSecondButtonReturn:
                store.resolveHardwareMigration(.addAsNewDevice)
            default:
                store.deferHardwareMigrationPrompt()
            }
        }
    }
}
