import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SpecimenPNGExporter {
    @MainActor
    static func render(snapshot: SpecimenCardSnapshot, aspect: SpecimenAspect) -> (pngData: Data, image: NSImage)? {
        let renderer = ImageRenderer(content: ArchivalSpecimenCardView(snapshot: snapshot, aspect: aspect).environment(\.telemetryStaticRender, true))
        renderer.scale = 2.0
        guard let cg = renderer.cgImage,
              let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return nil }
        return (png, NSImage(cgImage: cg, size: NSSize(width: aspect.logicalSize.width, height: aspect.logicalSize.height)))
    }
}

@MainActor
final class SpecimenExporterModel: ObservableObject {
    @Published private(set) var state = SpecimenExporterState()
    @Published private(set) var exportState: SpecimenExportState<SpecimenCardSnapshot> = .idle

    var pinnedSnapshot: SpecimenCardSnapshot? { exportState.pinnedSnapshot }
    var isAwaitingData: Bool { exportState.isAwaiting }
    var activeRequest: SpecimenRequestKey? { exportState.activeRequest }

    weak var hostWindow: NSWindow?
    /// Optional injectable action sinks for end-to-end export verification;
    /// production leaves both `nil` and routes through `NSPasteboard.general` and `NSSavePanel`.
    var copySink: ((_ pngData: Data, _ image: NSImage) -> Bool)? = nil
    var saveSink: ((_ pngData: Data, _ suggestedFilename: String) -> Bool)? = nil
    private var coordinator = SpecimenExportCoordinator<SpecimenCardSnapshot>()
    private var activeYearFetchGeneration: UInt64?
    private var activePresentation: (themePreset: TelemetryThemePreset, language: AppLanguage)?
    private var feedbackClearWork: DispatchWorkItem?
    private var pendingSave: (snapshot: SpecimenCardSnapshot, haptics: Bool)?
    static let cursorTokens = ["specimen-aspect", "specimen-appearance", "specimen-copy", "specimen-save", "specimen-close"]

    func releaseCursorTokens() { Self.cursorTokens.forEach { PointingCursorCoordinator.shared.setPointing(false, token: $0) } }

    /// Starts a new immutable snapshot capture driven strictly by Core's `SpecimenExportCoordinator`
    /// and `UsageStore`'s independent `.specimen` year consumer — ZERO calls to foreground `ensureYearTimeLoaded`
    /// and ZERO mutation of foreground `viewingTimeYear` / `yearLoadPhase` / foreground gates.
    func beginSession(
        for store: UsageStore,
        systemIsDark: Bool,
        preferredRequest: SpecimenRequestKey? = nil
    ) {
        let req: SpecimenRequestKey
        if let preferred = preferredRequest {
            store.updateSpecimenRequest(preferred)
            req = preferred
        } else if let pending = store.pendingSpecimenRequest,
                  pending.matchesUserScope(store.captureSpecimenRequest(year: store.viewingYear, month: store.viewingMonth)) {
            req = pending
        } else {
            req = store.prepareSpecimenExport(year: store.viewingYear, month: store.viewingMonth)
        }
        let yearGen = store.requestSpecimenYearTime(for: req)
        let syncedReq = store.pendingSpecimenRequest ?? req
        let coordGen = coordinator.begin(request: syncedReq)
        exportState = coordinator.state
        activeYearFetchGeneration = yearGen
        activePresentation = (store.themePreset, store.language)
        pendingSave = nil

        tryPinSnapshotIfReady(from: store, expectedGeneration: coordGen, systemIsDark: systemIsDark)
    }

    /// Re-checks store readiness ONLY while `.awaiting(request, generation)`.
    /// Once `.pinned`, background updates NEVER overwrite or unpin the snapshot.
    /// After cancellation (`.idle`), late callbacks are strictly ignored and NEVER turn into `.pinned` or `.missing`.
    func syncAwaitingSnapshotIfNeeded(from store: UsageStore, systemIsDark: Bool) {
        guard state.isPresented else { return }
        guard case .awaiting(let activeReq, let activeGen) = coordinator.state else { return }

        let liveReq = store.captureSpecimenRequest(year: store.viewingYear, month: store.viewingMonth)
        if !activeReq.matchesUserScope(liveReq)
            || activeReq.yearDataRevision != liveReq.yearDataRevision
            || activeReq.deviceScopeRevision != liveReq.deviceScopeRevision
            || activeReq.monthDataRevision != liveReq.monthDataRevision {
            // Re-subscribe through `beginSession` whenever scope, calendar day, or data/device revisions
            // advance while awaiting, keeping `store.pendingSpecimenRequest` and `.specimen` year fetch synced.
            beginSession(for: store, systemIsDark: systemIsDark, preferredRequest: liveReq)
            return
        }
        tryPinSnapshotIfReady(from: store, expectedGeneration: activeGen, systemIsDark: systemIsDark)
    }

    private func tryPinSnapshotIfReady(from store: UsageStore, expectedGeneration: UInt64, systemIsDark: Bool) {
        guard state.isPresented,
              case .awaiting(let activeReq, let activeGen) = coordinator.state,
              activeGen == expectedGeneration else { return }

        // Require exact user scope + calendar day identity match before reading snapshot data.
        let liveReq = store.captureSpecimenRequest(year: activeReq.year, month: activeReq.month)
        guard activeReq.matchesUserScope(liveReq) else { return }
        if activeReq.yearDataRevision != liveReq.yearDataRevision
            || activeReq.deviceScopeRevision != liveReq.deviceScopeRevision
            || activeReq.monthDataRevision != liveReq.monthDataRevision {
            beginSession(for: store, systemIsDark: systemIsDark, preferredRequest: liveReq)
            return
        }

        let data = store.specimenDataSnapshot(for: activeReq)
        guard let producedKey = data.requestKey,
              producedKey.matchesUserScope(activeReq),
              data.year == activeReq.year,
              data.month == activeReq.month,
              data.usageFilter == activeReq.usageFilter,
              data.effectiveSources == activeReq.effectiveSources,
              data.enabledSources == activeReq.enabledSources,
              data.timeZoneId == activeReq.timeZoneId,
              data.syncEnabled == activeReq.syncEnabled else {
            return
        }

        // Wait until BOTH month and independent specimen year consumer exit `.loading`.
        // Non-pinnable restored disk snapshots (`!isPinnableCompletedBatch`) and invalidated year caches
        // report `.loading` here and MUST wait for live completion before pinning.
        guard data.monthCompleteness != .loading,
              data.yearCompleteness != .loading,
              !store.specimenYearPhase.isLoading else {
            return
        }

        // If the produced year/device revision is behind `liveReq`, re-subscribe instead of pinning stale data.
        if producedKey.yearDataRevision != liveReq.yearDataRevision
            || producedKey.deviceScopeRevision != liveReq.deviceScopeRevision {
            beginSession(for: store, systemIsDark: systemIsDark, preferredRequest: liveReq)
            return
        }

        let resolvedDark = state.appearance.resolvedIsDark(systemIsDark: systemIsDark)
        let pres = activePresentation ?? (store.themePreset, store.language)
        let built = SpecimenCardSnapshot.from(
            data: data,
            themePreset: pres.themePreset,
            isDark: resolvedDark,
            language: pres.language
        )
        if producedKey == activeReq {
            if coordinator.pinIfMatching(request: activeReq, generation: activeGen, snapshot: built) {
                exportState = coordinator.state
                activeYearFetchGeneration = nil
            }
        } else {
            // Completed scope-compatible month result carried its actual `producedKey.monthDataRevision`.
            // Align store + coordinator to the exact produced request key before pinning.
            store.updateSpecimenRequest(producedKey)
            let alignedGen = coordinator.begin(request: producedKey)
            if coordinator.pinIfMatching(request: producedKey, generation: alignedGen, snapshot: built) {
                exportState = coordinator.state
                activeYearFetchGeneration = nil
            }
        }
    }

    func updatePinnedAppearance(systemIsDark: Bool) {
        let resolvedDark = state.appearance.resolvedIsDark(systemIsDark: systemIsDark)
        if coordinator.transformPinned({ $0.withAppearance(isDark: resolvedDark) }) {
            exportState = coordinator.state
        }
    }

    func cancelSession(on store: UsageStore?) {
        let yearGen = activeYearFetchGeneration
        coordinator.cancel()
        exportState = coordinator.state
        activeYearFetchGeneration = nil
        activePresentation = nil
        pendingSave = nil
        if let store {
            store.cancelSpecimenYearTime(generation: yearGen)
        }
    }

    func dispatch(_ event: SpecimenExporterEvent, systemIsDark: Bool? = nil) {
        for effect in SpecimenExporterMachine.reduce(&state, event: event) {
            switch effect {
            case .cancelFeedbackDismiss: feedbackClearWork.cancelAndClear()
            case .scheduleFeedbackDismiss(let token, let delay):
                feedbackClearWork.schedule(after: delay) { [weak self] in
                    self?.feedbackClearWork = nil
                    self?.dispatch(.dismissFeedback(token: token))
                }
            case .showSavePanel: presentSavePanel()
            }
        }
        if case .setAppearance = event, let sysDark = systemIsDark {
            updatePinnedAppearance(systemIsDark: sysDark)
        }
    }

    func copyPNG(snapshot: SpecimenCardSnapshot, hapticsEnabled: Bool) {
        guard let rendered = SpecimenPNGExporter.render(snapshot: snapshot, aspect: state.aspect) else {
            dispatch(.copyFailed)
            return
        }
        let wrote: Bool
        if let sink = copySink {
            wrote = sink(rendered.pngData, rendered.image)
        } else {
            let pb = NSPasteboard.general, item = NSPasteboardItem()
            pb.clearContents()
            item.setData(rendered.pngData, forType: .png)
            if let tiff = rendered.image.tiffRepresentation { item.setData(tiff, forType: .tiff) }
            wrote = pb.writeObjects([item])
        }
        if wrote {
            CraftEngine.shared.tickDetent(enabled: hapticsEnabled)
            dispatch(.copySucceeded)
        } else {
            dispatch(.copyFailed)
        }
    }

    func requestSave(snapshot: SpecimenCardSnapshot, hapticsEnabled: Bool) {
        guard state.exportPhase == .idle else { return }
        pendingSave = (snapshot, hapticsEnabled)
        dispatch(.beginSave)
    }

    private func presentSavePanel() {
        guard let (snapshot, haptics) = pendingSave else {
            dispatch(.saveCancelled)
            return
        }
        pendingSave = nil
        guard let rendered = SpecimenPNGExporter.render(snapshot: snapshot, aspect: state.aspect) else {
            dispatch(.saveCompleted(succeeded: false))
            return
        }
        let suggestedFilename = String(format: "AGY-Specimen-%04d-%02d-%@.png", snapshot.year, snapshot.month, snapshot.exportFilenameSlug)
        PointingCursorCoordinator.shared.setPointing(false, token: "specimen-save")

        let pngData = rendered.pngData
        if let sink = saveSink {
            let ok = sink(pngData, suggestedFilename)
            if ok { CraftEngine.shared.tickDetent(enabled: haptics) }
            dispatch(.saveCompleted(succeeded: ok))
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = suggestedFilename
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] resp in
            let url = panel.url
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                guard resp == .OK, let dest = url else {
                    self.dispatch(.saveCancelled)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let ok = (try? pngData.write(to: dest, options: .atomic)) != nil
                    Task { @MainActor [weak self] in
                        if ok { CraftEngine.shared.tickDetent(enabled: haptics) }
                        self?.dispatch(.saveCompleted(succeeded: ok))
                    }
                }
            }
        }
        if let host = hostWindow, host.isVisible {
            panel.beginSheetModal(for: host, completionHandler: done)
        } else {
            panel.level = .modalPanel
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.begin(completionHandler: done)
        }
    }
}

@MainActor
final class SpecimenWindowController: NSObject, NSWindowDelegate {
    static let shared = SpecimenWindowController()
    private let model = SpecimenExporterModel()
    private var window: NSWindow?
    private weak var observedStore: UsageStore?
    private override init() { super.init() }

    private static var currentSystemIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func present(store: UsageStore) {
        let storeChanged = (observedStore !== store)
        observedStore = store
        model.dispatch(.present)
        model.beginSession(for: store, systemIsDark: Self.currentSystemIsDark)
        let makeHost = { NSHostingView(rootView: SpecimenExporterHostView(store: store, model: self.model) { [weak self] in self?.window?.close() }) }

        let win = window ?? {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 690), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            w.backgroundColor = .clear
            w.delegate = self
            w.center()
            window = w
            return w
        }()
        if win.contentView == nil || storeChanged { win.contentView = makeHost() }
        if win.isMiniaturized { win.deminiaturize(nil) }
        model.hostWindow = win
        NSApp.activateCompat()
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.hostWindow = nil
        model.dispatch(.dismiss)
        model.cancelSession(on: observedStore)
        model.releaseCursorTokens()
    }
}

private struct SpecimenWatchToken: Equatable {
    let year: Int
    let month: Int
    let usageFilter: UsageSourceFilter
    let enabledSourcesMask: Int
    let effectiveSourcesMask: Int
    let syncEnabled: Bool
    let hiddenDeviceIds: Set<String>
    let deviceScopeRevision: UInt64
    let monthDataRevision: UInt64
    let yearTimeDataRevision: UInt64
    let specimenYearRevision: UInt64
    let specimenYearPhaseTag: Int
    let specimenProjectionIdentity: YearTimeProjectionIdentity?
    let currentMonthIdentity: MonthProjectionIdentity?
    let historicalMonthIdentity: MonthProjectionIdentity?
    let currentMonthPinnable: Bool
    let historicalMonthPinnable: Bool
    let currentMonthBatchTerminalMask: Int
    let historicalMonthBatchTerminalMask: Int
    let currentMonthBatchAuthEpoch: UInt64
    let historicalMonthBatchAuthEpoch: UInt64
    let currentMonthPhaseTag: Int
    let historicalMonthPhaseTag: Int
    let pendingRequest: SpecimenRequestKey?

    private static func phaseTag<T>(_ phase: LoadPhase<T>) -> Int {
        switch phase {
        case .idle: return 0
        case .loading(cached: nil): return 1
        case .loading(cached: .some): return 2
        case .loaded: return 3
        case .empty: return 4
        case .failed(_, cached: nil): return 5
        case .failed(_, cached: .some): return 6
        }
    }

    @MainActor
    static func capture(from store: UsageStore) -> SpecimenWatchToken {
        SpecimenWatchToken(
            year: store.viewingYear,
            month: store.viewingMonth,
            usageFilter: store.dataSources.usageFilter,
            enabledSourcesMask: store.dataSources.enabledSourcesMask,
            effectiveSourcesMask: store.dataSources.effectiveUsageSourcesMask,
            syncEnabled: store.syncState.isEnabled,
            hiddenDeviceIds: store.syncState.hiddenDeviceIds,
            deviceScopeRevision: store.deviceScopeRevision,
            monthDataRevision: store.monthDataRevision,
            yearTimeDataRevision: store.yearTimeDataRevision,
            specimenYearRevision: store.specimenYearRevision,
            specimenYearPhaseTag: phaseTag(store.specimenYearPhase),
            specimenProjectionIdentity: store.specimenYearProjection?.identity,
            currentMonthIdentity: store.currentMonthResult?.identity,
            historicalMonthIdentity: store.historicalMonthResult?.identity,
            currentMonthPinnable: store.currentMonthResult?.isPinnableCompletedBatch ?? false,
            historicalMonthPinnable: store.historicalMonthResult?.isPinnableCompletedBatch ?? false,
            currentMonthBatchTerminalMask: AGYTheme.sourceMask(store.currentMonthResult?.batchTerminalSources ?? []),
            historicalMonthBatchTerminalMask: AGYTheme.sourceMask(store.historicalMonthResult?.batchTerminalSources ?? []),
            currentMonthBatchAuthEpoch: store.currentMonthResult?.batchScanAuthEpoch ?? 0,
            historicalMonthBatchAuthEpoch: store.historicalMonthResult?.batchScanAuthEpoch ?? 0,
            currentMonthPhaseTag: phaseTag(store.effectiveCurrentMonthPhase),
            historicalMonthPhaseTag: phaseTag(store.effectiveHistoricalMonthPhase),
            pendingRequest: store.pendingSpecimenRequest
        )
    }
}

private struct SpecimenExporterHostView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var model: SpecimenExporterModel
    let onClose: () -> Void
    @Environment(\.colorScheme) private var systemScheme

    private var systemIsDark: Bool { systemScheme == .dark }
    private var loc: Localizer { Localizer(language: model.pinnedSnapshot?.language ?? store.language) }
    private var aspect: SpecimenAspect { model.state.aspect }
    private var isDark: Bool { model.pinnedSnapshot?.isDark ?? model.state.appearance.resolvedIsDark(systemIsDark: systemIsDark) }
    private var haptics: Bool { store.visualMode == .instrument && store.craftPreferences.hapticsEnabled }
    private var theme: AGYTheme { AGYTheme(preset: model.pinnedSnapshot?.themePreset ?? store.themePreset, colorScheme: isDark ? .dark : .light, isNotch: false) }

    /// Independent Specimen readiness token — NEVER reads foreground `viewingTimeYear` or `yearLoadPhase`.
    private var watchToken: SpecimenWatchToken { SpecimenWatchToken.capture(from: store) }

    private var feedback: (text: String, isError: Bool)? {
        switch model.state.feedbackKind {
        case .copied?: return (loc("specimenCopied"), false)
        case .saved?: return (loc("specimenSaved"), false)
        case .renderFailed?: return (loc("specimenRenderFailed"), true)
        case .saveFailed?: return (loc("specimenSaveFailed"), true)
        case nil: return nil
        }
    }

    private func closeSheet() {
        PointingCursorCoordinator.shared.setPointing(false, token: "specimen-close")
        onClose()
    }

    private func pick(_ event: SpecimenExporterEvent) {
        model.dispatch(event, systemIsDark: systemIsDark)
        CraftEngine.shared.tickDetent(enabled: haptics)
    }

    var body: some View {
        let snapshot: SpecimenCardSnapshot? = model.pinnedSnapshot
        let cardSize = aspect.logicalSize, scale = min(512 / cardSize.width, 520 / cardSize.height)
        let scaledW = cardSize.width * scale, scaledH = cardSize.height * scale
        let doCopy = { if let s = snapshot { model.copyPNG(snapshot: s, hapticsEnabled: haptics) } }
        let doSave = { if let s = snapshot { model.requestSave(snapshot: s, hapticsEnabled: haptics) } }

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer().frame(width: 62)
                HStack(spacing: 6) {
                    LogoShape().fill(theme.accent).frame(width: 11, height: 11)
                    mono(loc("specimenWindowTitle"), size: 10, weight: .semibold, tracking: 1.3, color: theme.inkPrimary)
                }
                Spacer(minLength: 8)
                segmented(token: "specimen-aspect", items: SpecimenAspect.allCases.map { opt in
                    (opt.label(loc), aspect == opt, { pick(.setAspect(opt)) })
                }, hPad: 8, size: 8.5, tracking: 0.5)
                segmented(token: "specimen-appearance", items: [
                    (loc("specimenLightMode"), !isDark, { pick(.setAppearance(.light)) }),
                    (loc("specimenDarkMode"), isDark, { pick(.setAppearance(.dark)) }),
                ], hPad: 7, size: 8.2, tracking: 0.4)
            }
            .padding(.horizontal, 16).padding(.top, 11).padding(.bottom, 10).background(theme.canvas)
            Rectangle().fill(theme.hairline).frame(height: 1)

            ZStack {
                theme.surface
                if let snapshot = snapshot {
                    ArchivalSpecimenCardView(snapshot: snapshot, aspect: aspect)
                        .environment(\.telemetryStaticRender, true)
                        .scaleEffect(scale).frame(width: scaledW, height: scaledH)
                        .shadow(color: .black.opacity(isDark ? 0.55 : 0.16), radius: 18, x: 0, y: 8)
                } else {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        HStack(spacing: 6) {
                            Rectangle().fill(theme.accent).frame(width: 4, height: 4)
                            mono(loc("timeLoadingYear"), size: 8.5, weight: .medium, tracking: 0.9, color: theme.inkSecondary)
                        }
                    }
                    .frame(width: scaledW, height: scaledH).background(theme.canvas)
                    .overlay(Rectangle().stroke(theme.hairlineStrong, lineWidth: 0.85))
                    .shadow(color: .black.opacity(isDark ? 0.40 : 0.10), radius: 14, x: 0, y: 6)
                }
            }
            .frame(maxWidth: .infinity).frame(height: 556)
            Rectangle().fill(theme.hairline).frame(height: 1)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    mono(aspect.exportPixelLabel, size: 8.5, weight: .semibold, tracking: 0.7, color: theme.inkSecondary)
                    if let fb = feedback {
                        mono(fb.text, size: 8.5, weight: .bold, tracking: 0.6, color: fb.isError ? theme.signalRed : theme.accent)
                    } else if let snap = snapshot {
                        let base = "\(snap.periodLabel) · \(snap.scopeDisplayLabel(loc))"
                        let line = snap.archetype.map { "\(base) · \($0.kind.localizedTitle(loc))" } ?? base
                        mono(line, size: 8.0, weight: .regular, tracking: 0, color: theme.inkMuted)
                    } else {
                        mono(loc("timeLoadingYear"), size: 8.0, weight: .regular, tracking: 0, color: theme.inkMuted)
                    }
                }
                Spacer(minLength: 8)
                actionBtn(model.state.feedbackKind == .copied ? loc("specimenCopied") : loc("specimenCopyPng"), primary: false, enabled: snapshot != nil, token: "specimen-copy", action: doCopy)
                actionBtn(loc("specimenSavePng"), primary: true, enabled: model.state.exportPhase != .saving && snapshot != nil, token: "specimen-save", action: doSave)
            }
            .padding(.horizontal, 18).padding(.vertical, 12).background(theme.canvas)
        }
        .frame(width: 560, height: 690).background(theme.canvas)
        .onAppear {
            model.syncAwaitingSnapshotIfNeeded(from: store, systemIsDark: systemIsDark)
            model.updatePinnedAppearance(systemIsDark: systemIsDark)
        }
        .onChange(of: systemScheme) { _ in model.updatePinnedAppearance(systemIsDark: systemIsDark) }
        .onChange(of: watchToken) { _ in
            model.syncAwaitingSnapshotIfNeeded(from: store, systemIsDark: systemIsDark)
        }
        .onChange(of: model.state.exportPhase) { if $0 == .saving { PointingCursorCoordinator.shared.setPointing(false, token: "specimen-save") } }
        .onDisappear { model.releaseCursorTokens() }
        .overlay(
            Group {
                shortcut(loc("specimenCopyPng"), "c", .command, action: doCopy)
                shortcut(loc("specimenSavePng"), "s", .command, action: doSave)
                shortcut(loc("specimenClose"), .escape, [], action: closeSheet)
                shortcut(loc("specimenClose"), "w", .command, action: closeSheet)
            }.frame(width: 0, height: 0).opacity(0).allowsHitTesting(false)
        )
    }

    private func mono(_ text: String, size: CGFloat, weight: Font.Weight, tracking: CGFloat, color: Color) -> some View {
        Text(text.uppercased()).font(.system(size: size, weight: weight, design: .monospaced)).tracking(tracking).foregroundColor(color).lineLimit(1)
    }

    private func segmented(token: String, items: [(String, Bool, () -> Void)], hPad: CGFloat, size: CGFloat, tracking: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                mono(item.0, size: size, weight: item.1 ? .bold : .medium, tracking: tracking, color: item.1 ? theme.invertedInk : theme.inkSecondary)
                    .padding(.horizontal, hPad).padding(.vertical, 4).background(item.1 ? theme.invertedBg : Color.clear).contentShape(Rectangle())
                    .accessibilityElement(children: .ignore).accessibilityLabel(item.0)
                    .accessibilityAddTraits(item.1 ? [.isButton, .isSelected] : .isButton)
                    .onTapGesture { if !item.1 { item.2() } }
            }
        }
        .overlay(Rectangle().stroke(theme.hairlineStrong, lineWidth: 0.75))
        .onHover { PointingCursorCoordinator.shared.setPointing($0, token: token) }
    }

    private func actionBtn(_ title: String, primary: Bool, enabled: Bool, token: String, action: @escaping () -> Void) -> some View {
        mono(title, size: 9.2, weight: .bold, tracking: 0.7, color: primary ? theme.invertedInk : theme.inkPrimary)
            .padding(.horizontal, 14).padding(.vertical, 7).background(primary ? theme.accent : theme.surfaceRaised)
            .overlay(Rectangle().stroke(primary ? theme.accent : theme.hairlineStrong, lineWidth: 0.85))
            .opacity(enabled ? 1.0 : 0.55).contentShape(Rectangle())
            .accessibilityElement(children: .ignore).accessibilityLabel(title).accessibilityAddTraits(.isButton)
            .onHover { PointingCursorCoordinator.shared.setPointing($0 && enabled, token: token) }
            .onTapGesture { if enabled { action() } }
    }

    private func shortcut(_ title: String, _ key: KeyEquivalent, _ mods: EventModifiers, action: @escaping () -> Void) -> some View {
        Button(title, action: action).accessibilityLabel(title).accessibilityAddTraits(.isButton).keyboardShortcut(key, modifiers: mods)
    }
}
