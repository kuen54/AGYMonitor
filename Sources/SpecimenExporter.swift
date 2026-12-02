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
private final class SpecimenExporterModel: ObservableObject {
    @Published private(set) var state = SpecimenExporterState()
    weak var hostWindow: NSWindow?
    private var feedbackClearWork: DispatchWorkItem?
    private var pendingSave: (snapshot: SpecimenCardSnapshot, haptics: Bool)?
    static let cursorTokens = ["specimen-aspect", "specimen-appearance", "specimen-copy", "specimen-save", "specimen-close"]

    func releaseCursorTokens() { Self.cursorTokens.forEach { PointingCursorCoordinator.shared.setPointing(false, token: $0) } }

    func dispatch(_ event: SpecimenExporterEvent) {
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
    }

    func copyPNG(snapshot: SpecimenCardSnapshot, hapticsEnabled: Bool) {
        guard let rendered = SpecimenPNGExporter.render(snapshot: snapshot, aspect: state.aspect) else {
            dispatch(.copyFailed)
            return
        }
        let pb = NSPasteboard.general, item = NSPasteboardItem()
        pb.clearContents()
        item.setData(rendered.pngData, forType: .png)
        if let tiff = rendered.image.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        if pb.writeObjects([item]) {
            CraftEngine.shared.tickDetent(enabled: hapticsEnabled)
            dispatch(.copySucceeded)
        } else { dispatch(.copyFailed) }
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = String(format: "AGY-Specimen-%04d-%02d.png", snapshot.year, snapshot.month)
        PointingCursorCoordinator.shared.setPointing(false, token: "specimen-save")

        let pngData = rendered.pngData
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

    func present(store: UsageStore) {
        let storeChanged = (observedStore !== store)
        observedStore = store
        if store.viewingTimeYear != store.viewingYear || store.yearTimeDays == nil { store.loadYearTime(store.viewingYear) }
        model.dispatch(.present)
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
        model.releaseCursorTokens()
    }
}

private struct SpecimenExporterHostView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var model: SpecimenExporterModel
    let onClose: () -> Void
    @Environment(\.colorScheme) private var systemScheme

    private var loc: Localizer { Localizer(language: store.language) }
    private var aspect: SpecimenAspect { model.state.aspect }
    private var isDark: Bool { model.state.appearance.resolvedIsDark(systemIsDark: systemScheme == .dark) }
    private var haptics: Bool { store.visualMode == .instrument && store.craftPreferences.hapticsEnabled }
    private var theme: AGYTheme { AGYTheme(preset: store.themePreset, colorScheme: isDark ? .dark : .light, isNotch: false) }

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
        model.dispatch(event)
        CraftEngine.shared.tickDetent(enabled: haptics)
    }

    var body: some View {
        let loadingYear = (store.yearTimeDays == nil || store.viewingTimeYear != store.viewingYear) && store.yearLoadPhase.isLoading
        let snapshot: SpecimenCardSnapshot? = loadingYear ? nil : SpecimenCardSnapshot.from(store: store, isDark: isDark)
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
                    } else {
                        mono(snapshot.map { "\($0.periodLabel) · \($0.archetype.kind.localizedTitle(loc))" } ?? loc("timeLoadingYear"), size: 8.0, weight: .regular, tracking: 0, color: theme.inkMuted)
                    }
                }
                Spacer(minLength: 8)
                actionBtn(model.state.feedbackKind == .copied ? loc("specimenCopied") : loc("specimenCopyPng"), primary: false, enabled: snapshot != nil, token: "specimen-copy", action: doCopy)
                actionBtn(loc("specimenSavePng"), primary: true, enabled: model.state.exportPhase != .saving && snapshot != nil, token: "specimen-save", action: doSave)
            }
            .padding(.horizontal, 18).padding(.vertical, 12).background(theme.canvas)
        }
        .frame(width: 560, height: 690).background(theme.canvas)
        .onChange(of: model.state.exportPhase) { if $0 == .saving { PointingCursorCoordinator.shared.setPointing(false, token: "specimen-save") } }
        .onChange(of: store.viewingYear) { y in
            if model.state.isPresented && (store.viewingTimeYear != y || store.yearTimeDays == nil) { store.loadYearTime(y) }
        }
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
