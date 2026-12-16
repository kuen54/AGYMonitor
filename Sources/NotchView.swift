import SwiftUI
import AppKit
import QuartzCore

// MARK: - Notch Shape, Animations & View Model

struct NotchShape: Shape {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    static let closed: (top: CGFloat, bottom: CGFloat) = (6, 11)
    static let open: (top: CGFloat, bottom: CGFloat) = (11, 19)

    init(topCornerRadius: CGFloat? = nil, bottomCornerRadius: CGFloat? = nil) {
        self.topCornerRadius = topCornerRadius ?? Self.closed.top
        self.bottomCornerRadius = bottomCornerRadius ?? Self.closed.bottom
    }

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func cgPath(in rect: CGRect, flippedY: Bool = false) -> CGPath {
        let tr = min(max(0, topCornerRadius), max(0, rect.width * 0.25), max(0, rect.height * 0.5))
        let br = min(max(0, bottomCornerRadius), max(0, rect.width * 0.5 - tr), max(0, rect.height - tr))
        let p = CGMutablePath()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr, y: rect.minY + tr), control: CGPoint(x: rect.minX + tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr + br, y: rect.maxY), control: CGPoint(x: rect.minX + tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br), control: CGPoint(x: rect.maxX - tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.closeSubpath()
        if flippedY {
            var flip = CGAffineTransform(scaleX: 1, y: -1)
            return p.copy(using: &flip) ?? p
        }
        return p
    }

    func path(in rect: CGRect) -> Path {
        Path(cgPath(in: rect))
    }
}

@MainActor
protocol NotchMaskHostView: NSView {
    var notchMaskLayer: CAShapeLayer? { get set }
    var onNotchHostLayout: ((_ bounds: CGRect, _ isGeometryFlipped: Bool, _ scale: CGFloat) -> Void)? { get set }
    func syncNotchMaskAttachment()
}

enum NotchAnimations {
    static let open    = Animation.spring(response: 0.40, dampingFraction: 0.82, blendDuration: 0)
    static let close   = Animation.spring(response: 0.44, dampingFraction: 0.98, blendDuration: 0)
    static let reduced = Animation.linear(duration: 0.12)
}

private struct NotchContentSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let n = nextValue()
        if n != .zero { value = n }
    }
}

private struct NotchWingWidthsKey: PreferenceKey {
    static var defaultValue: [Bool: CGFloat] = [:]
    static func reduce(value: inout [Bool: CGFloat], nextValue: () -> [Bool: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

final class NotchViewModel: ObservableObject {
    @Published var isOpen = false
    @Published var isPanelShown = false
    @Published var closedNotchSize: CGSize = .zero
    @Published var isSynthetic = false
    @Published var activeWing: NotchWingKind? = nil
    @Published var activePresentation: NotchWingPresentation? = nil
    @Published var waitingToolName: String? = nil
    @Published var screenVisibleHeight: CGFloat? = nil

    var geometry = NotchGeometryState()
    var onGeometryChanged: (() -> Void)?
    var onAcquireModalLock: ((NotchModalLock) -> Void)?
    var onReleaseModalLock: ((NotchModalLock) -> Void)?
    var onTapWingPresentation: ((NotchWingPresentation) -> Void)?
    var onTapWing: ((String) -> Void)?
    var onRequestClose: (() -> Void)?

    func acquireModalLock(_ lock: NotchModalLock) { onAcquireModalLock?(lock) }
    func releaseModalLock(_ lock: NotchModalLock) { onReleaseModalLock?(lock) }
}

private struct NotchViewModelKey: EnvironmentKey { static let defaultValue: NotchViewModel? = nil }
extension EnvironmentValues {
    var notchViewModel: NotchViewModel? { get { self[NotchViewModelKey.self] } set { self[NotchViewModelKey.self] = newValue } }
}

// MARK: - Compact Notch Pill & Root Notch View

struct CompactNotchView: View {
    @ObservedObject var store: UsageStore
    @ObservedObject var sessionStore: SessionStore
    @ObservedObject var vm: NotchViewModel
    var notchWidth: CGFloat
    var notchHeight: CGFloat

    @Environment(\.telemetryStaticRender) private var isStaticRender

    private var loc: Localizer { Localizer(language: store.language) }
    private var darkTheme: AGYTheme { AGYTheme(preset: store.themePreset, colorScheme: .dark, isNotch: true) }

    private var rightPresentation: NotchCompactWingPresentation {
        NotchLiveTelemetryWingResolver.resolvePresentation(
            activePresentation: vm.activePresentation,
            liveTPS: sessionStore.liveTPS
        )
    }

    var body: some View {
        let mode = rightPresentation
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                SessionAwareLogo(sessionStore: sessionStore, size: 14.5, color: darkTheme.accent, dotSize: 5,
                                 isActive: vm.isPanelShown && !vm.isOpen)
                if let ws = mode.leftWorkspace {
                    monoText(ws, 10, weight: .semibold, color: darkTheme.inkPrimary)
                        .lineLimit(1).frame(maxWidth: 108, alignment: .leading)
                }
            }
            .padding(.leading, 14).padding(.trailing, 10)
            .background(GeometryReader { Color.clear.preference(key: NotchWingWidthsKey.self, value: [true: $0.size.width]) })

            Color.clear.frame(width: max(8, notchWidth))

            rightBlock(mode: mode)
                .padding(.leading, 10).padding(.trailing, 14)
                .background(GeometryReader { Color.clear.preference(key: NotchWingWidthsKey.self, value: [false: $0.size.width]) })
        }
        .frame(height: max(24, notchHeight)).fixedSize()
    }

    @ViewBuilder
    private func rightBlock(mode: NotchCompactWingPresentation) -> some View {
        switch mode {
        case .alert(let p, let abbrTool):
            let isError = p.reason.isError
            let bgColor = isError ? darkTheme.signalRed : darkTheme.signalAmber
            let fgColor: Color = isError ? .white : .black
            let showSourceIcon = p.triggerSource != .antigravity || p.reason.isDelegated || store.dataSources.hasMultipleSources
            let label = alertBadgeText(presentation: p, abbreviatedTool: abbrTool)

            let alertPill = HStack(spacing: 4) {
                if showSourceIcon {
                    AgentSourceIcon(source: p.triggerSource, size: 12, color: fgColor)
                        .equatable()
                        .frame(width: 12, height: 12)
                } else {
                    monoText("▲", 8.5, weight: .bold, color: fgColor)
                }
                monoText(label + " ↗", 9, weight: .bold, color: fgColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(bgColor)
            .fixedSize()

            if isStaticRender {
                alertPill
            } else {
                alertPill
                    .contentShape(Rectangle())
                    .help(p.isDelegatedReveal ? loc("notchDelegatedRevealHelp") : "")
                    .onTapGesture {
                        if let handler = vm.onTapWingPresentation {
                            handler(p)
                        } else {
                            vm.onTapWing?(p.ownerSessionKey.rawId)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(p.triggerSource.displayName) \(label)")
                    .accessibilityAddTraits(.isButton)
            }

        case .streaming(let currentTPS):
            // Aggregate TPS pill NEVER attaches an arbitrary single brand icon.
            let tps = sessionStore.liveTPS
            let tpsLabel = monoText(LiveTPSTracker.formatCompactTPS(currentTPS), 10.5, weight: .semibold,
                                    color: sessionStore.anyWaiting ? darkTheme.signalAmber : darkTheme.inkPrimary, tabular: true)
                .lineLimit(1).frame(minWidth: 44, alignment: .trailing).fixedSize()
            HStack(spacing: 5) {
                TPSSparklineCanvas(samples: tps.sparkline, peak: tps.peakTPS, accent: darkTheme.accent, lineWidth: 1.25)
                    .equatable().frame(width: 24, height: 11)
                if isStaticRender { tpsLabel } else { tpsLabel.help(loc("liveTpsHelp")) }
            }
            .fixedSize()

        case .thinking(let count):
            HStack(spacing: 4) {
                Circle().fill(darkTheme.accent).frame(width: 4.5, height: 4.5)
                monoText(count > 1 ? "THINK ×\(count)" : "THINK", 9.5, weight: .semibold,
                         color: sessionStore.anyWaiting ? darkTheme.signalAmber : darkTheme.accent, tracking: 0.6, tabular: true)
                    .lineLimit(1).fixedSize()
            }
            .fixedSize()

        case .done(let p):
            let showSourceIcon = p.triggerSource != .antigravity || store.dataSources.hasMultipleSources
            let surf = p.surface.map { " · \($0.uppercased())" } ?? ""
            let donePill = HStack(spacing: 4) {
                if showSourceIcon {
                    AgentSourceIcon(source: p.triggerSource, size: 12, color: .black)
                        .equatable()
                        .frame(width: 12, height: 12)
                } else {
                    monoText("●", 8.5, weight: .bold, color: .black)
                }
                monoText(loc("badgeDone") + surf + " ↗", 9, weight: .bold, color: .black)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(darkTheme.signalGreen)
            .fixedSize()

            if isStaticRender {
                donePill
            } else {
                donePill
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let handler = vm.onTapWingPresentation {
                            handler(p)
                        } else {
                            vm.onTapWing?(p.ownerSessionKey.rawId)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(p.triggerSource.displayName) \(loc("badgeDone"))")
                    .accessibilityAddTraits(.isButton)
            }

        case .fallbackValue:
            monoText(store.menuBarValue, 11.5, weight: .semibold,
                     color: sessionStore.anyWaiting ? darkTheme.signalAmber : darkTheme.inkPrimary, tabular: true)
                .lineLimit(1).fixedSize()
        }
    }

    /// Formats concise alert badge text: omits secondary surface before truncating any tool name or delegated reason.
    private func alertBadgeText(presentation p: NotchWingPresentation, abbreviatedTool: String?) -> String {
        let roundPrefix = p.delegationKey.map { "R\($0.round) · " } ?? ""
        switch p.reason {
        case .childError:
            return "\(roundPrefix)ERR"
        case .parentError:
            return "ERR"
        case .childStalled:
            return "\(roundPrefix)STALLED"
        case .parentStalled:
            return "STALLED"
        case .childInput:
            return "\(roundPrefix)\(loc("badgeInput"))"
        case .parentConfirm:
            if let tool = abbreviatedTool, !tool.isEmpty {
                return "WAIT · \(tool)"
            }
            let surf = p.surface.map { " · \($0.uppercased())" } ?? ""
            return loc("badgeConfirm") + surf
        case .parentInput:
            if let tool = abbreviatedTool, !tool.isEmpty {
                return "WAIT · \(tool)"
            }
            let surf = p.surface.map { " · \($0.uppercased())" } ?? ""
            return loc("badgeInput") + surf
        case .done:
            let surf = p.surface.map { " · \($0.uppercased())" } ?? ""
            return loc("badgeDone") + surf
        }
    }
}

struct NotchRootView: View {
    @ObservedObject var store: UsageStore
    let sessionStore: SessionStore
    @ObservedObject var vm: NotchViewModel
    let onQuit: () -> Void

    @State private var reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    @State private var leftWidth: CGFloat = 39
    @State private var rightWidth: CGFloat = 56

    private var currentShape: NotchShape {
        NotchShape(topCornerRadius: vm.isOpen ? NotchShape.open.top : NotchShape.closed.top,
                   bottomCornerRadius: vm.isOpen ? NotchShape.open.bottom : (vm.isSynthetic ? 16 : NotchShape.closed.bottom))
    }

    var body: some View {
        VStack(spacing: 0) {
            if vm.isOpen {
                PopoverView(store: store, onQuit: onQuit, onClose: { vm.onRequestClose?() })
                    .environment(\.notchViewModel, vm)
                    .environment(\.popoverHostScreenHeight, vm.screenVisibleHeight)
                    .fixedSize().padding(.horizontal, 18)
                    .padding(.top, max(8, vm.closedNotchSize.height - 5)).padding(.bottom, 14)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .top).combined(with: .opacity))
            } else {
                CompactNotchView(store: store, sessionStore: sessionStore, vm: vm,
                                 notchWidth: vm.closedNotchSize.width, notchHeight: vm.closedNotchSize.height)
            }
        }
        .background(ZStack(alignment: .top) {
            currentShape.fill(Color.black)
            GeometryReader { Color.clear.preference(key: NotchContentSizeKey.self, value: $0.size) }
            NotchRootMaskBridge(
                topCornerRadius: currentShape.topCornerRadius,
                bottomCornerRadius: currentShape.bottomCornerRadius
            )
            .allowsHitTesting(false)
        })
        .overlay(currentShape.stroke(Color.white.opacity(vm.isOpen ? 0.14 : ((vm.activePresentation != nil || vm.activeWing != nil) ? 0.18 : 0.10)), lineWidth: 1).allowsHitTesting(false))
        .offset(x: vm.isOpen ? 0 : (rightWidth - leftWidth) / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? NotchAnimations.reduced : (vm.isOpen ? NotchAnimations.open : NotchAnimations.close), value: vm.isOpen)
        .animation(reduceMotion ? NotchAnimations.reduced : NotchAnimations.open, value: vm.activePresentation)
        .preferredColorScheme(.dark)
        .onPreferenceChange(NotchContentSizeKey.self) { size in
            guard size != .zero else { return }
            if vm.geometry.updateContentSize(width: Double(size.width), height: Double(size.height), isOpen: vm.isOpen) {
                vm.onGeometryChanged?()
            }
        }
        .onPreferenceChange(NotchWingWidthsKey.self) { map in
            var changed = false
            if let lw = map[true], lw > 0, abs(lw - leftWidth) > 0.5 {
                leftWidth = lw
                changed = vm.geometry.updateWingWidths(left: Double(lw)) || changed
            }
            if let rw = map[false], rw > 0, abs(rw - rightWidth) > 0.5 {
                rightWidth = rw
                changed = vm.geometry.updateWingWidths(right: Double(rw)) || changed
            }
            if changed { vm.onGeometryChanged?() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }
        .environment(\.telemetryReduceMotion, reduceMotion)
    }
}

// MARK: - Single Root CAShapeLayer Mask Bridge (Eliminates 73 SwiftUI MaskLayers -> 1)

private struct NotchRootMaskBridge: View, Animatable {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    var body: some View {
        NotchRootMaskBridgeRepresentable(
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius
        )
    }
}

private struct NotchRootMaskBridgeRepresentable: NSViewRepresentable {
    let topCornerRadius: CGFloat
    let bottomCornerRadius: CGFloat

    func makeNSView(context: Context) -> NotchRootMaskBridgeNSView {
        let view = NotchRootMaskBridgeNSView()
        view.configure(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius)
        return view
    }

    func updateNSView(_ nsView: NotchRootMaskBridgeNSView, context: Context) {
        nsView.configure(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius)
    }

    static func dismantleNSView(_ nsView: NotchRootMaskBridgeNSView, coordinator: ()) {
        nsView.detachMask()
    }
}

private final class NotchRootMaskBridgeNSView: NSView {
    private struct AppliedGeometry {
        let topDownRect: CGRect
        let topCornerRadius: CGFloat
        let bottomCornerRadius: CGFloat
        let layerFlipped: Bool
        let hostHeight: CGFloat
    }

    private let maskLayer: CAShapeLayer = {
        let layer = makeNoActionShapeLayer(scale: 2.0)
        layer.fillColor = CGColor(gray: 1.0, alpha: 1.0)
        layer.anchorPoint = .zero
        layer.position = .zero
        return layer
    }()

    private weak var hostView: NotchMaskHostView?
    private weak var fallbackHostView: NSView?
    private var hostScale: CGFloat = 2.0
    private var maskAttached = false

    private var topCornerRadius: CGFloat = NotchShape.closed.top
    private var bottomCornerRadius: CGFloat = NotchShape.closed.bottom
    private var appliedGeometry: AppliedGeometry?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layerContentsRedrawPolicy = .never
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        detachMask()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        resolveHostIfNeeded()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { detachMask() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        resolveHostIfNeeded()
        applyMaskIfReady()
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        applyMaskIfReady()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyMaskIfReady()
    }

    override func layout() {
        super.layout()
        resolveHostIfNeeded()
        applyMaskIfReady()
    }

    func configure(topCornerRadius: CGFloat, bottomCornerRadius: CGFloat) {
        self.topCornerRadius = topCornerRadius
        self.bottomCornerRadius = bottomCornerRadius
        resolveHostIfNeeded()
        applyMaskIfReady()
    }

    func detachMask() {
        if let host = hostView {
            host.onNotchHostLayout = nil
            if host.notchMaskLayer === maskLayer { host.notchMaskLayer = nil }
        }
        if let fallback = fallbackHostView, fallback.layer?.mask === maskLayer {
            caWithoutActions { fallback.layer?.mask = nil }
        }
        hostView = nil
        fallbackHostView = nil
        maskAttached = false
    }

    private func activeTargetHost() -> NSView? {
        hostView ?? fallbackHostView
    }

    private func resolveHostIfNeeded() {
        if hostView != nil || fallbackHostView != nil { return }
        var cursor = superview
        while let view = cursor {
            if let maskHost = view as? NotchMaskHostView {
                hostView = maskHost
                hostScale = max(1.0, maskHost.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
                maskHost.onNotchHostLayout = { [weak self] _, _, scale in
                    self?.handleHostLayout(scale: scale)
                }
                return
            }
            cursor = view.superview
        }
        if let contentView = window?.contentView {
            contentView.wantsLayer = true
            fallbackHostView = contentView
            hostScale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
        }
    }

    private func handleHostLayout(scale: CGFloat) {
        hostScale = scale
        applyMaskIfReady()
    }

    private func ensureMaskAttached() {
        guard !maskAttached else { return }
        if let host = hostView {
            host.notchMaskLayer = maskLayer
            host.syncNotchMaskAttachment()
            maskAttached = true
        } else if let fallback = fallbackHostView {
            fallback.wantsLayer = true
            if let root = fallback.layer {
                caWithoutActions { root.mask = maskLayer }
                maskAttached = true
            }
        }
    }

    private func applyMaskIfReady() {
        let sz = bounds.size
        guard sz.width > 1, (maskAttached ? sz.height >= 0 : sz.height > 1) else { return }
        resolveHostIfNeeded()
        guard let targetHost = activeTargetHost() else { return }

        let hostRectInView = targetHost.convert(bounds, from: self)
        guard hostRectInView.width.isFinite, hostRectInView.height.isFinite,
              hostRectInView.minX.isFinite, hostRectInView.minY.isFinite,
              hostRectInView.width > 1, (maskAttached ? hostRectInView.height >= 0 : hostRectInView.height > 1) else { return }

        let viewFlipped = targetHost.isFlipped
        let layerFlipped = targetHost.layer?.isGeometryFlipped ?? viewFlipped
        let hostHeight = targetHost.bounds.height
        let rawTopDownRect: CGRect = viewFlipped
            ? hostRectInView
            : CGRect(
                x: hostRectInView.minX,
                y: hostHeight - hostRectInView.maxY,
                width: hostRectInView.width,
                height: hostRectInView.height
            )
        let topDownRect = CGRect(
            x: rawTopDownRect.minX,
            y: max(0, rawTopDownRect.minY),
            width: rawTopDownRect.width,
            height: max(0, rawTopDownRect.height)
        )

        let next = AppliedGeometry(
            topDownRect: topDownRect,
            topCornerRadius: topCornerRadius,
            bottomCornerRadius: bottomCornerRadius,
            layerFlipped: layerFlipped,
            hostHeight: layerFlipped ? 0 : hostHeight
        )

        caWithoutActions {
            maskLayer.contentsScale = hostScale
            if maskLayer.position != .zero { maskLayer.position = .zero }
        }

        if let prev = appliedGeometry,
           abs(prev.topDownRect.minX - next.topDownRect.minX) <= 0.05,
           abs(prev.topDownRect.minY - next.topDownRect.minY) <= 0.05,
           abs(prev.topDownRect.width - next.topDownRect.width) <= 0.05,
           abs(prev.topDownRect.height - next.topDownRect.height) <= 0.05,
           abs(prev.topCornerRadius - next.topCornerRadius) <= 0.05,
           abs(prev.bottomCornerRadius - next.bottomCornerRadius) <= 0.05,
           prev.layerFlipped == next.layerFlipped,
           abs(prev.hostHeight - next.hostHeight) <= 0.05 {
            ensureMaskAttached()
            return
        }

        let shape = NotchShape(topCornerRadius: next.topCornerRadius, bottomCornerRadius: next.bottomCornerRadius)
        let targetPath: CGPath
        if layerFlipped {
            targetPath = shape.cgPath(in: topDownRect)
        } else {
            let raw = shape.cgPath(in: topDownRect)
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: hostHeight)
            targetPath = raw.copy(using: &flip) ?? raw
        }

        appliedGeometry = next
        caWithoutActions {
            maskLayer.path = targetPath
        }
        ensureMaskAttached()
    }
}
