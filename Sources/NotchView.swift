import SwiftUI
import AppKit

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

    func path(in rect: CGRect) -> Path {
        let (tr, br) = (topCornerRadius, bottomCornerRadius)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr, y: rect.minY + tr), control: CGPoint(x: rect.minX + tr, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        p.addQuadCurve(to: CGPoint(x: rect.minX + tr + br, y: rect.maxY), control: CGPoint(x: rect.minX + tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br), control: CGPoint(x: rect.maxX - tr, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - tr, y: rect.minY))
        p.closeSubpath()
        return p
    }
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
    @Published var waitingToolName: String? = nil
    @Published var screenVisibleHeight: CGFloat? = nil

    var geometry = NotchGeometryState()
    var onGeometryChanged: (() -> Void)?
    var onAcquireModalLock: ((NotchModalLock) -> Void)?
    var onReleaseModalLock: ((NotchModalLock) -> Void)?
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

    private var loc: Localizer { Localizer(language: store.language) }
    private var darkTheme: AGYTheme { AGYTheme(preset: store.themePreset, colorScheme: .dark, isNotch: true) }

    private var rightMode: NotchCompactRightMode {
        NotchLiveTelemetryWingResolver.resolve(
            activeWing: vm.activeWing,
            waitingToolName: vm.waitingToolName,
            liveTPS: sessionStore.liveTPS
        )
    }

    var body: some View {
        let mode = rightMode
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
    private func rightBlock(mode: NotchCompactRightMode) -> some View {
        switch mode {
        case .waiting(let sessionId, _, let surface, let needsConfirm, let toolTag):
            let srcPrefix = externalSourcePrefix(for: sessionId)
            let prefix = toolTag.map { "▲ \(srcPrefix)WAIT · \($0)" } ?? "▲ \(srcPrefix)\(needsConfirm ? loc("badgeConfirm") : loc("badgeInput"))"
            let surf = surface.map { " · \($0.uppercased())" } ?? ""
            monoText(prefix + surf + " ↗", 9, weight: .bold, color: .black)
                .lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2)
                .background(darkTheme.signalAmber)
                .fixedSize().contentShape(Rectangle())
                .onTapGesture { vm.onTapWing?(sessionId) }
        case .streaming(let currentTPS):
            let tps = sessionStore.liveTPS
            HStack(spacing: 5) {
                TPSSparklineCanvas(samples: tps.sparkline, peak: tps.peakTPS, accent: darkTheme.accent, lineWidth: 1.25)
                    .equatable().frame(width: 24, height: 11)
                monoText(LiveTPSTracker.formatCompactTPS(currentTPS), 10.5, weight: .semibold,
                         color: sessionStore.anyWaiting ? darkTheme.signalAmber : darkTheme.inkPrimary, tabular: true)
                    .lineLimit(1).frame(minWidth: 44, alignment: .trailing).fixedSize()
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
        case .done(let sessionId, _, let surface):
            let srcPrefix = externalSourcePrefix(for: sessionId)
            let surf = surface.map { " · \($0.uppercased())" } ?? ""
            monoText("● \(srcPrefix)\(loc("badgeDone"))" + surf + " ↗", 9, weight: .bold, color: .black)
                .lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2)
                .background(darkTheme.signalGreen)
                .fixedSize().contentShape(Rectangle())
                .onTapGesture { vm.onTapWing?(sessionId) }
        case .fallbackValue:
            monoText(store.menuBarValue, 11.5, weight: .semibold,
                     color: sessionStore.anyWaiting ? darkTheme.signalAmber : darkTheme.inkPrimary, tabular: true)
                .lineLimit(1).fixedSize()
        }
    }

    private func externalSourcePrefix(for sessionId: String) -> String {
        guard store.dataSources.hasMultipleSources,
              let src = sessionStore.sessions.first(where: { $0.sessionId == sessionId })?.source,
              src != .antigravity else { return "" }
        return "\(src.badgeCode) · "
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
            Color.black
            GeometryReader { Color.clear.preference(key: NotchContentSizeKey.self, value: $0.size) }
        })
        .overlay(currentShape.stroke(Color.white.opacity(vm.isOpen ? 0.14 : (vm.activeWing != nil ? 0.18 : 0.10)), lineWidth: 1).allowsHitTesting(false))
        .clipShape(currentShape)
        .offset(x: vm.isOpen ? 0 : (rightWidth - leftWidth) / 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? NotchAnimations.reduced : (vm.isOpen ? NotchAnimations.open : NotchAnimations.close), value: vm.isOpen)
        .animation(reduceMotion ? NotchAnimations.reduced : NotchAnimations.open, value: vm.activeWing)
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
