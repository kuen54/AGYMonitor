import SwiftUI
import AppKit
import QuartzCore

// MARK: - Typography, Model & Numeric Helpers

let shortMonthNames = ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]

extension Font {
    static func mono(_ size: CGFloat, weight: Weight = .regular, tabular: Bool = false) -> Font {
        let base = Font.system(size: size, weight: weight, design: .monospaced)
        return tabular ? base.monospacedDigit() : base
    }
}

func monoText(_ string: String, _ size: CGFloat, weight: Font.Weight = .regular, color: Color, tracking: CGFloat = 0, tabular: Bool = false) -> Text {
    let base = Text(string).font(.mono(size, weight: weight, tabular: tabular)).foregroundColor(color)
    return tracking == 0 ? base : base.tracking(tracking)
}

extension ModelUsage {
    var externalBucket: ExternalModelBucket? { ExternalModelBucket(rawValue: id.lowercased()) }
    var modelClass: ModelClass {
        if let bucket = externalBucket { return bucket.fallbackModelClass }
        return ModelClass(rawValue: id.lowercased()) ?? ModelClass.classify(id)
    }
    var shortCode: String {
        if let bucket = externalBucket { return bucket.shortCode }
        return modelClass.shortCode
    }
}

func formatPlanTierBadge(_ raw: String?) -> String? {
    guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
    let map = ["G1_PRO_TIER": "GOOGLE AI PRO", "G1_PRO_LITE_TIER": "GOOGLE AI PRO",
               "G1_ULTRA_TIER": "GOOGLE AI ULTRA", "G1_ULTRA_LITE_TIER": "GOOGLE AI ULTRA",
               "FREE_TIER": "FREE TIER", "ENTERPRISE_AGENT_TIER": "ENTERPRISE"]
    return map[t.uppercased()] ?? t.uppercased()
}

func splitCurrencyParts(_ value: Double) -> (prefix: String, whole: String, frac: String) {
    let p = CurrencyFormatting.tabularParts(for: value)
    return (p.prefix, p.whole, p.fraction)
}

func splitTokenParts(_ count: Int) -> (number: String, unit: String) {
    let raw = formatTokensShort(count).uppercased()
    return (raw.last?.isLetter == true) ? (String(raw.dropLast()), String(raw.last!)) : (raw, "")
}

func shortMonthDay(_ dayKey: String) -> String {
    guard let date = TimeLogic.date(fromDayKey: dayKey) else { return dayKey }
    let cal = AppDate.gregorian
    return "\(cal.component(.month, from: date))/\(cal.component(.day, from: date))"
}

@inline(__always)
func safeRoundedInt(_ value: Double, min minVal: Int = -1_000_000_000_000_000, max maxVal: Int = 1_000_000_000_000_000) -> Int {
    guard value.isFinite else { return 0 }
    let r = value.rounded()
    return r <= Double(minVal) ? minVal : (r >= Double(maxVal) ? maxVal : Int(r))
}

@inline(__always)
func stippleHash(_ a: Int, _ b: Int, _ salt: Int = 0) -> UInt32 {
    var h = UInt32(truncatingIfNeeded: a &* 374761393 &+ b &* 668265263 ^ salt &* 83492791)
    h = (h ^ (h >> 13)) &* 1274126177
    return h ^ (h >> 16)
}

@inline(__always)
func fnvMix(_ acc: inout UInt64, _ value: Int) { acc = (acc ^ UInt64(bitPattern: Int64(value))) &* 1099511628211 }

@inline(__always)
func fnvMix(_ acc: inout UInt64, _ value: UInt64) { acc = (acc ^ value) &* 1099511628211 }

@inline(__always)
func fnvMix(_ acc: inout UInt64, _ string: String) { for b in string.utf8 { acc = (acc ^ UInt64(b)) &* 1099511628211 } }

func sampleRidgeCrestNormY(outerPoints: [Point2D], at nx: Double) -> Double {
    guard outerPoints.count >= 2 else { return 0 }
    if nx <= outerPoints[0].x { return outerPoints[0].y }
    if nx >= outerPoints[outerPoints.count - 1].x { return outerPoints[outerPoints.count - 1].y }
    var lo = 0, hi = outerPoints.count - 1
    while hi - lo > 1 {
        let mid = (lo + hi) >> 1
        if outerPoints[mid].x <= nx { lo = mid } else { hi = mid }
    }
    let p0 = outerPoints[lo], p1 = outerPoints[hi], dx = p1.x - p0.x
    return dx > 1e-9 ? p0.y + (p1.y - p0.y) * ((nx - p0.x) / dx) : p0.y
}

// MARK: - Thread-Safe Bounded LRU & Environment Keys

final class ThreadSafeLRU<Key: Hashable, Value> {
    private let lock = NSLock()
    private var lru: BoundedLRUState<Key, Value>
    init(maxEntries: Int) { self.lru = BoundedLRUState(maxEntries: maxEntries) }

    func getOrBuild(_ key: Key, build: () -> Value) -> Value {
        lock.lock()
        if let hit = lru.get(key) {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let built = build()
        lock.lock()
        lru.set(built, for: key)
        lock.unlock()
        return built
    }
}

private struct LocalizerKey: EnvironmentKey { static let defaultValue = Localizer(language: AppLanguage.fromSystem()) }
private struct TelemetryReduceMotionKey: EnvironmentKey { static let defaultValue = false }
private struct PopoverHostScreenHeightKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }

extension EnvironmentValues {
    var localizer: Localizer { get { self[LocalizerKey.self] } set { self[LocalizerKey.self] = newValue } }
    var telemetryReduceMotion: Bool { get { self[TelemetryReduceMotionKey.self] } set { self[TelemetryReduceMotionKey.self] = newValue } }
    var popoverHostScreenHeight: CGFloat? { get { self[PopoverHostScreenHeightKey.self] } set { self[PopoverHostScreenHeightKey.self] = newValue } }
}

// MARK: - Antigravity Logo & Pure-GPU Core Animation Renderer (BUG-033 Safe)

struct LogoShape: Shape {
    func path(in rect: CGRect) -> SwiftUI.Path { AGYLogo.swiftUIPath(in: rect) }
}

struct SessionAwareLogo: View {
    @ObservedObject var sessionStore: SessionStore
    var size: CGFloat = 16, color: Color = .agyBrand, dotSize: CGFloat = 5, isActive: Bool = true
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Environment(\.telemetryStaticRender) private var isStaticRender
    fileprivate static let levitatePeriod: Double = 1.8, breathePeriod: Double = 2.6

    var body: some View {
        let state = LogoVisualState.resolve(
            anyBusy: sessionStore.anyBusy && !isStaticRender && isActive, anyWaiting: sessionStore.anyWaiting,
            anyDoneUnseen: sessionStore.anyDoneUnseen, reduceMotion: reduceMotion || isStaticRender || !isActive
        )
        let dotColor: Color? = state.dot == .waitingAmber ? .agyStatusWaiting : (state.dot == .doneUnseenGreen ? .green : nil)
        Group {
            if isStaticRender || state.animation == .idle { LogoShape().fill(color) }
            else { CoreAnimationLogoView(mode: state.animation, size: size, color: color) }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .topTrailing) {
            if let c = dotColor {
                Circle().fill(c).frame(width: dotSize, height: dotSize)
                    .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 0.7))
                    .offset(x: dotSize * 0.3, y: -dotSize * 0.3)
            }
        }
    }
}

private struct CoreAnimationLogoView: NSViewRepresentable {
    let mode: LogoAnimationMode, size: CGFloat, color: Color
    func makeNSView(context: Context) -> CoreAnimationLogoNSView {
        let v = CoreAnimationLogoNSView(size: size)
        v.configure(mode: mode, size: size, color: color)
        return v
    }
    func updateNSView(_ nsView: CoreAnimationLogoNSView, context: Context) { nsView.configure(mode: mode, size: size, color: color) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CoreAnimationLogoNSView, context: Context) -> CGSize? { CGSize(width: size, height: size) }
    static func dismantleNSView(_ nsView: CoreAnimationLogoNSView, coordinator: ()) { nsView.stopAllAnimations() }
}

private final class CoreAnimationLogoNSView: NSView {
    private static let sheenColors: [CGColor] = [
        (1, 1, 1, 0.0), (0.45, 0.88, 1, 0.85), (1, 1, 1, 0.95), (0.45, 0.88, 1, 0.85), (1, 1, 1, 0.0),
    ].map { NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: $0.3).cgColor }

    private let shadowLayer = CAShapeLayer(), containerLayer = CALayer(), baseLayer = CAShapeLayer()
    private let sheenHost = CALayer(), sheenMask = CAShapeLayer(), sheenGrad = CAGradientLayer()
    private var logoSize: CGFloat, appliedMode: LogoAnimationMode = .idle, appliedSize: CGFloat = 0
    private var appliedColor: Color?, appliedCGColor: CGColor?, animationsInstalled = false

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: logoSize, height: logoSize) }
    private var allLayers: [CALayer] { [shadowLayer, containerLayer, baseLayer, sheenHost, sheenMask, sheenGrad] }

    init(size: CGFloat) {
        self.logoSize = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setupLayers()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    deinit { stopAllAnimations() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func removeFromSuperview() {
        stopAllAnimations()
        super.removeFromSuperview()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopAllAnimations() }
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncScale()
        if appliedMode != .idle && !animationsInstalled { applyAnimations(for: appliedMode, size: appliedSize) }
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncScale()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if let c = appliedColor { applyFill(resolvedCGColor(for: c)) }
    }

    func configure(mode: LogoAnimationMode, size: CGFloat, color: Color) {
        let resolved = resolvedCGColor(for: color), modeChanged = (mode != appliedMode), sizeChanged = abs(size - appliedSize) > 0.01
        appliedColor = color
        if !modeChanged && !sizeChanged {
            applyFill(resolved)
            if mode != .idle && !animationsInstalled && window != nil { applyAnimations(for: mode, size: size) }
            return
        }
        if abs(size - logoSize) > 0.01 {
            logoSize = size
            invalidateIntrinsicContentSize()
        }
        appliedMode = mode
        appliedSize = size
        appliedCGColor = resolved
        caWithoutActions {
            if sizeChanged { updateGeometry(for: size) }
            shadowLayer.fillColor = resolved
            baseLayer.fillColor = resolved
            shadowLayer.isHidden = (mode != .levitate)
            sheenHost.isHidden = (mode != .levitate)
            shadowLayer.opacity = 0.75
            baseLayer.opacity = (mode == .levitate) ? 0.84 : 1.0
            if mode == .idle { stopAllAnimations() } else { applyAnimations(for: mode, size: size) }
        }
    }

    func stopAllAnimations() {
        for l in [shadowLayer, containerLayer, baseLayer, sheenGrad] { l.removeAllAnimations() }
        animationsInstalled = false
    }

    private func applyFill(_ resolved: CGColor) {
        if let prev = appliedCGColor, let ca = resolved.components, let cb = prev.components,
           ca.count == cb.count, !zip(ca, cb).contains(where: { abs($0 - $1) > 0.001 }) { return }
        appliedCGColor = resolved
        caWithoutActions {
            shadowLayer.fillColor = resolved
            baseLayer.fillColor = resolved
        }
    }

    private func setupLayers() {
        guard let root = self.layer else { return }
        root.masksToBounds = false
        root.actions = caNoActions
        for l in allLayers { l.actions = caNoActions }
        for l in [shadowLayer, containerLayer, sheenGrad] { l.anchorPoint = CGPoint(x: 0.5, y: 0.5) }
        containerLayer.masksToBounds = false
        sheenHost.masksToBounds = false
        sheenMask.fillColor = NSColor.white.cgColor
        sheenHost.mask = sheenMask
        sheenGrad.colors = Self.sheenColors
        sheenGrad.locations = [0.0, 0.35, 0.50, 0.65, 1.0]
        sheenGrad.startPoint = CGPoint(x: 0.5, y: 1.0)
        sheenGrad.endPoint = CGPoint(x: 0.5, y: 0.0)
        sheenHost.addSublayer(sheenGrad)
        containerLayer.addSublayer(baseLayer)
        containerLayer.addSublayer(sheenHost)
        root.addSublayer(shadowLayer)
        root.addSublayer(containerLayer)
        syncScale()
    }

    private func updateGeometry(for size: CGFloat) {
        let full = CGRect(x: 0, y: 0, width: size, height: size), path = AGYLogo.cgPath(in: full, flippedForCoreAnimation: false)
        let capH = max(1.3, size * 0.085), capR = CGRect(x: 0, y: 0, width: size * 0.28, height: capH)
        shadowLayer.bounds = capR
        shadowLayer.position = CGPoint(x: size * 0.5, y: size * 0.78)
        shadowLayer.path = CGPath(roundedRect: capR, cornerWidth: capH * 0.5, cornerHeight: capH * 0.5, transform: nil)
        containerLayer.bounds = full
        containerLayer.position = CGPoint(x: size * 0.5, y: size * 0.5)
        for l in [baseLayer, sheenMask] {
            l.frame = full
            l.path = path
        }
        sheenHost.frame = full
        sheenGrad.bounds = CGRect(x: 0, y: 0, width: size, height: size * 0.76)
        sheenGrad.position = CGPoint(x: size * 0.5, y: size * 1.35)
    }

    private func applyAnimations(for mode: LogoAnimationMode, size: CGFloat) {
        stopAllAnimations()
        guard size > 0 else { return }
        let linear = CAMediaTimingFunction(name: .linear)
        func basic(_ k: String, _ from: Any, _ to: Any) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: k)
            a.fromValue = from
            a.toValue = to
            return a
        }
        func install(_ anim: CAAnimation, on l: CALayer, key: String, dur: Double, timing: CAMediaTimingFunction, rev: Bool = false) {
            anim.duration = dur
            anim.repeatCount = .infinity
            anim.timingFunction = timing
            anim.autoreverses = rev
            anim.isRemovedOnCompletion = false
            l.add(anim, forKey: key)
        }
        switch mode {
        case .levitate:
            let p = SessionAwareLogo.levitatePeriod, sh = CAAnimationGroup()
            sh.animations = [basic("transform.scale.x", 1.0, 0.65), basic("transform.translation.y", 0.0, size * 0.16), basic("opacity", 0.75, 0.0)]
            install(sh, on: shadowLayer, key: "agy.logo.shadow", dur: p, timing: linear)
            let kt = (0...16).map { NSNumber(value: Double($0) / 16.0) }, wv = (0...16).map { sin(2.0 * .pi * Double($0) / 16.0) }
            let fy = CAKeyframeAnimation(keyPath: "transform.translation.y"), fs = CAKeyframeAnimation(keyPath: "transform.scale"), lg = CAAnimationGroup()
            fy.values = wv.map { NSNumber(value: Double(-size * 0.08) * $0) }
            fy.keyTimes = kt
            fs.values = wv.map { NSNumber(value: 1.0 + 0.04 * $0) }
            fs.keyTimes = kt
            lg.animations = [fy, fs]
            install(lg, on: containerLayer, key: "agy.logo.levitate", dur: p, timing: linear)
            install(basic("position.y", size * 1.35, -size * 0.35), on: sheenGrad, key: "agy.logo.sheen", dur: p, timing: linear)
            animationsInstalled = true
        case .breatheOpacity:
            install(basic("opacity", 0.55, 1.0), on: baseLayer, key: "agy.logo.breathe",
                    dur: SessionAwareLogo.breathePeriod * 0.5, timing: CAMediaTimingFunction(name: .easeInEaseOut), rev: true)
            animationsInstalled = true
        case .idle: break
        }
    }

    private func syncScale() {
        let s = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.contentsScale = s
        for l in allLayers { l.contentsScale = s }
    }

    private func resolvedCGColor(for c: Color) -> CGColor {
        let ns = NSColor(c)
        var out = ns.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { out = ns.usingColorSpace(.sRGB)?.cgColor ?? ns.cgColor }
        return out
    }
}

// MARK: - Shared Canvas Geometry & GraphicsContext Helpers

extension CGRect {
    static func centered(at p: CGPoint, radius r: CGFloat) -> CGRect { CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2) }
    static func centered(at p: CGPoint, size: CGFloat) -> CGRect { CGRect(x: p.x - size * 0.5, y: p.y - size * 0.5, width: size, height: size) }
}

extension Path {
    mutating func addSegment(_ a: CGPoint, _ b: CGPoint) {
        move(to: a)
        addLine(to: b)
    }
    mutating func addPolyline(_ points: [CGPoint]) {
        guard let first = points.first else { return }
        move(to: first)
        for pt in points.dropFirst() { addLine(to: pt) }
    }
    mutating func addAreaUnderCurve(_ points: [CGPoint], baseY: CGFloat) {
        guard let first = points.first, let last = points.last else { return }
        move(to: CGPoint(x: first.x, y: baseY))
        for pt in points { addLine(to: pt) }
        addLine(to: CGPoint(x: last.x, y: baseY))
        closeSubpath()
    }
    mutating func addRadialSegment(center c: CGPoint, angle: Double, r0: CGFloat, r1: CGFloat) {
        let ca = CGFloat(cos(angle)), sa = CGFloat(sin(angle))
        addSegment(CGPoint(x: c.x + ca * r0, y: c.y + sa * r0), CGPoint(x: c.x + ca * r1, y: c.y + sa * r1))
    }
    mutating func addArcSegment(center c: CGPoint, radius r: CGFloat, start: Double, end: Double) {
        move(to: CGPoint(x: c.x + CGFloat(cos(start)) * r, y: c.y + CGFloat(sin(start)) * r))
        addArc(center: c, radius: r, startAngle: .radians(start), endAngle: .radians(end), clockwise: false)
    }
    mutating func addCross(at p: CGPoint, arm: CGFloat) {
        addSegment(CGPoint(x: p.x - arm, y: p.y), CGPoint(x: p.x + arm, y: p.y))
        addSegment(CGPoint(x: p.x, y: p.y - arm), CGPoint(x: p.x, y: p.y + arm))
    }
    mutating func addCrosshair(at p: CGPoint, inner: CGFloat, outer: CGFloat, in bounds: CGRect) {
        addSegment(CGPoint(x: max(bounds.minX, p.x - outer), y: p.y), CGPoint(x: p.x - inner, y: p.y))
        addSegment(CGPoint(x: p.x + inner, y: p.y), CGPoint(x: min(bounds.maxX, p.x + outer), y: p.y))
        addSegment(CGPoint(x: p.x, y: max(bounds.minY, p.y - outer)), CGPoint(x: p.x, y: p.y - inner))
        addSegment(CGPoint(x: p.x, y: p.y + inner), CGPoint(x: p.x, y: min(bounds.maxY, p.y + outer)))
    }
    mutating func addDiamond(at p: CGPoint, radius r: CGFloat) {
        addPolyline([CGPoint(x: p.x, y: p.y - r), CGPoint(x: p.x + r, y: p.y), CGPoint(x: p.x, y: p.y + r), CGPoint(x: p.x - r, y: p.y)])
        closeSubpath()
    }
    mutating func addCornerBrackets(rect: CGRect, arm: CGFloat) {
        let a = min(arm, min(rect.width * 0.45, rect.height * 0.45))
        guard a > 0.5 else { return }
        let (x0, x1, y0, y1) = (rect.minX, rect.maxX, rect.minY, rect.maxY)
        addPolyline([CGPoint(x: x0, y: y0 + a), CGPoint(x: x0, y: y0), CGPoint(x: x0 + a, y: y0)])
        addPolyline([CGPoint(x: x1 - a, y: y0), CGPoint(x: x1, y: y0), CGPoint(x: x1, y: y0 + a)])
        addPolyline([CGPoint(x: x0, y: y1 - a), CGPoint(x: x0, y: y1), CGPoint(x: x0 + a, y: y1)])
        addPolyline([CGPoint(x: x1 - a, y: y1), CGPoint(x: x1, y: y1), CGPoint(x: x1, y: y1 - a)])
    }
    mutating func addCornerReticle(center c: CGPoint, radius r: CGFloat, arm: CGFloat) { addCornerBrackets(rect: .centered(at: c, radius: r), arm: arm) }
    mutating func addDiagonalHatch(in rect: CGRect, step: CGFloat = 5.2) {
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        var hx = rect.minX - rect.height
        while hx < rect.maxX {
            let x0 = max(rect.minX, hx), x1 = min(rect.maxX, hx + rect.height)
            if x1 > x0 { addSegment(CGPoint(x: x0, y: rect.maxY - max(0, rect.minX - hx)), CGPoint(x: x1, y: rect.minY + max(0, (hx + rect.height) - rect.maxX))) }
            hx += step
        }
    }
    mutating func addDotGrid(in rect: CGRect, spacing: CGFloat, dotSize: CGFloat = 1.0) {
        var y = rect.minY + spacing * 0.5
        while y < rect.maxY {
            var x = rect.minX + spacing * 0.5
            while x < rect.maxX {
                addRect(CGRect(x: x, y: y, width: dotSize, height: dotSize))
                x += spacing
            }
            y += spacing
        }
    }
}

extension GraphicsContext {
    func drawMono(_ text: String, size: CGFloat, weight: Font.Weight = .regular, color: Color, at point: CGPoint, anchor: UnitPoint = .center, tracking: CGFloat = 0) {
        draw(monoText(text, size, weight: weight, color: color, tracking: tracking), at: point, anchor: anchor)
    }
    func fillRect(_ rect: CGRect, color: Color) { fill(Path(rect), with: .color(color)) }
    func strokeRect(_ rect: CGRect, color: Color, lineWidth: CGFloat = 1) { stroke(Path(rect), with: .color(color), lineWidth: lineWidth) }
    func fillCircle(at p: CGPoint, radius: CGFloat, color: Color) { fill(Path(ellipseIn: .centered(at: p, radius: radius)), with: .color(color)) }
    func strokeCircle(at p: CGPoint, radius: CGFloat, color: Color, lineWidth: CGFloat = 1) { stroke(Path(ellipseIn: .centered(at: p, radius: radius)), with: .color(color), lineWidth: lineWidth) }
    func strokeLine(_ a: CGPoint, _ b: CGPoint, color: Color, lineWidth: CGFloat = 1, dash: [CGFloat] = []) {
        var p = Path()
        p.addSegment(a, b)
        strokeIfNonEmpty(p, color: color, lineWidth: lineWidth, dash: dash)
    }
    func strokeRadial(center: CGPoint, angle: Double, r0: CGFloat, r1: CGFloat, color: Color, lineWidth: CGFloat = 1, dash: [CGFloat] = []) {
        var p = Path()
        p.addRadialSegment(center: center, angle: angle, r0: r0, r1: r1)
        strokeIfNonEmpty(p, color: color, lineWidth: lineWidth, dash: dash)
    }
    func strokeReticle(at p: CGPoint, radius: CGFloat, arm: CGFloat, color: Color, lineWidth: CGFloat = 1) {
        var r = Path()
        r.addCornerReticle(center: p, radius: radius, arm: arm)
        stroke(r, with: .color(color), lineWidth: lineWidth)
    }
    func fillDiamond(at p: CGPoint, radius: CGFloat, color: Color) {
        var d = Path()
        d.addDiamond(at: p, radius: radius)
        fill(d, with: .color(color))
    }
    func fillTriangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, color: Color) {
        var t = Path()
        t.addPolyline([a, b, c])
        t.closeSubpath()
        fill(t, with: .color(color))
    }
    func fillIfNonEmpty(_ path: Path, color: Color) { if !path.isEmpty { fill(path, with: .color(color)) } }
    func strokeIfNonEmpty(_ path: Path, color: Color, lineWidth: CGFloat = 1, dash: [CGFloat] = []) {
        guard !path.isEmpty else { return }
        if dash.isEmpty { stroke(path, with: .color(color), lineWidth: lineWidth) }
        else { stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, dash: dash)) }
    }
    func drawDepthRuler(
        x: CGFloat, height: CGFloat, tickMajor: CGFloat, tickMinor: CGFloat, labelOffset: CGFloat,
        fontSize: CGFloat, labelWeight: Font.Weight, labelColor: Color, minorColor: Color, majorColor: Color
    ) {
        var major = Path(), minor = Path()
        let innerH = max(1, height - 1.0)
        for step in 0...4 {
            let ty = 0.5 + innerH * CGFloat(step) / 4.0
            if step % 2 == 0 {
                major.addSegment(CGPoint(x: x - tickMajor, y: ty), CGPoint(x: x, y: ty))
                drawMono(String(format: "%02d", step * 25), size: fontSize, weight: labelWeight, color: labelColor,
                         at: CGPoint(x: x - labelOffset, y: step == 0 ? ty + 3.5 : (step == 4 ? ty - 3.5 : ty)), anchor: .trailing)
            } else { minor.addSegment(CGPoint(x: x - tickMinor, y: ty), CGPoint(x: x, y: ty)) }
        }
        stroke(minor, with: .color(minorColor), lineWidth: 0.65)
        stroke(major, with: .color(majorColor), lineWidth: 0.75)
    }
    func drawVernierTicksAndPace(
        size: CGSize, fraction: CGFloat, ticks: Int, topPad: CGFloat, barBottom: CGFloat,
        litColor: Color, dimColor: Color, paceMarkerFraction: CGFloat?, paceColor: Color, caliperStyle: Bool
    ) {
        let clamped = max(0, min(1, fraction)), usableH = max(4, barBottom - topPad), count = max(2, ticks)
        var lit = Path(), dim = Path()
        if caliperStyle {
            let tickW: CGFloat = 0.9, usableW = max(1, size.width - tickW)
            for i in 0..<count {
                let f = CGFloat(i) / CGFloat(count - 1), th = usableH * ((i == 0 || i == count - 1 || i % 12 == 0) ? 1.0 : ((i % 4 == 0) ? 0.68 : 0.42))
                let r = CGRect(x: f * usableW, y: barBottom - th, width: tickW, height: th)
                if clamped > 0 && f <= clamped + 0.002 { lit.addRect(r) } else { dim.addRect(r) }
            }
        } else {
            let step = size.width / CGFloat(count), tickW = max(1.0, step * 0.46), filled = clamped > 0 ? max(1, Int((clamped * CGFloat(count)).rounded(.up))) : 0
            for i in 0..<count {
                let h = usableH * ((i % 15 == 0 || i == count - 1) ? 1.0 : 0.66)
                let r = CGRect(x: CGFloat(i) * step + (step - tickW) * 0.5, y: barBottom - h, width: tickW, height: h)
                if i < filled { lit.addRect(r) } else { dim.addRect(r) }
            }
        }
        fillIfNonEmpty(dim, color: dimColor)
        fillIfNonEmpty(lit, color: litColor)
        if let pace = paceMarkerFraction {
            let px = size.width * max(caliperStyle ? 0.015 : 0.02, min(caliperStyle ? 0.985 : 0.98, pace)), hw: CGFloat = caliperStyle ? 2.7 : 3.0
            fillTriangle(CGPoint(x: px - hw, y: 0), CGPoint(x: px + hw, y: 0), CGPoint(x: px, y: caliperStyle ? 3.4 : 3.5), color: paceColor)
            fillRect(CGRect(x: px - (caliperStyle ? 0.55 : 0.6), y: caliperStyle ? 3.1 : 3.0, width: caliperStyle ? 1.1 : 1.2, height: barBottom - (caliperStyle ? 2.5 : 2.0)), color: paceColor)
        }
    }
}

// MARK: - Shared Radar Backdrop, Label Placement & Sparkline

struct RadarLabelPlacement { let rect: CGRect, alignRight: Bool, overlapArea: CGFloat }

func placeRadarLabelBox(
    near np: CGPoint, awayFrom origin: CGPoint, boxSize: CGSize, reticleGap: CGFloat,
    bounds: CGSize, occupied: [CGRect], padY: CGFloat = 5
) -> RadarLabelPlacement {
    let padX: CGFloat = 8, (w, h) = (boxSize.width, boxSize.height), (outX, outY) = (np.x - origin.x, np.y - origin.y)
    let candidates: [(CGFloat, CGFloat, Bool, CGFloat, CGFloat)] = [
        (np.x + reticleGap, np.y - h - 2, false, 1, -1), (np.x - reticleGap - w, np.y - h - 2, true, -1, -1),
        (np.x + reticleGap, np.y + 2, false, 1, 1), (np.x - reticleGap - w, np.y + 2, true, -1, 1),
        (np.x + reticleGap + 2, np.y - h * 0.5, false, 1, 0), (np.x - reticleGap - w - 2, np.y - h * 0.5, true, -1, 0),
        (np.x - w * 0.5, np.y - reticleGap - h, false, 0, -1), (np.x - w * 0.5, np.y + reticleGap, false, 0, 1),
    ]
    var best: RadarLabelPlacement?, bestScore = CGFloat.greatestFiniteMagnitude
    for (x, y, right, dx, dy) in candidates {
        let cx = min(max(x, padX), max(padX, bounds.width - padX - w)), cy = min(max(y, padY), max(padY, bounds.height - padY - h))
        let rect = CGRect(x: cx, y: cy, width: w, height: h)
        let overlap = occupied.reduce(CGFloat(0)) { acc, occ in
            let i = rect.intersection(occ)
            return (!i.isNull && !i.isEmpty) ? acc + i.width * i.height : acc
        }
        let score = overlap * 42.0 + (abs(cx - x) + abs(cy - y)) * 1.7 + ((dx * outX + dy * outY) > 0 ? -5.5 : 2.2)
        if score < bestScore {
            bestScore = score
            best = RadarLabelPlacement(rect: rect, alignRight: right, overlapArea: overlap)
        }
    }
    return best ?? RadarLabelPlacement(rect: CGRect(x: padX, y: padY, width: w, height: h), alignRight: false, overlapArea: 0)
}

func drawRadarLeaderLine(
    in context: inout GraphicsContext, from np: CGPoint, to rect: CGRect,
    reticleRadius: CGFloat, color: Color, lineWidth: CGFloat, allowVerticalAnchor: Bool = true
) {
    if allowVerticalAnchor && np.x >= rect.minX - 4 && np.x <= rect.maxX + 4 {
        let tx = min(max(rect.minX + 10, np.x), rect.maxX - 10), ty = (rect.midY < np.y) ? (rect.maxY + 1.5) : (rect.minY - 1.5)
        let dist = hypot(tx - np.x, ty - np.y)
        guard dist > reticleRadius + 2 else { return }
        context.strokeLine(CGPoint(x: np.x + (tx - np.x) / dist * reticleRadius, y: np.y + (ty - np.y) / dist * reticleRadius), CGPoint(x: tx, y: ty), color: color, lineWidth: lineWidth)
        return
    }
    let boxRight = rect.midX >= np.x, tx = boxRight ? rect.minX - 1.5 : rect.maxX + 1.5, ty = rect.minY + 6.0, dist = hypot(tx - np.x, ty - np.y)
    guard dist > reticleRadius + 2 else { return }
    let sx = np.x + (tx - np.x) / dist * reticleRadius, sy = np.y + (ty - np.y) / dist * reticleRadius
    let elbow = min(5.0, max(0.0, abs(tx - sx) * 0.45))
    var p = Path()
    p.addPolyline([CGPoint(x: sx, y: sy), CGPoint(x: tx + (boxRight ? -elbow : elbow), y: ty), CGPoint(x: tx, y: ty)])
    context.stroke(p, with: .color(color), lineWidth: lineWidth)
}

@discardableResult
func drawRadarBackdrop(
    in context: inout GraphicsContext, size: CGSize, ringRadii: [CGFloat],
    theme: AGYTheme, includeMistAndShimmer: Bool, compassFourColor: Bool
) -> [CGRect] {
    let (cw, ch) = (size.width, size.height), center = CGPoint(x: cw * 0.5, y: ch * 0.5)
    let lensR = includeMistAndShimmer ? min(cw, ch) * 0.62 : (ringRadii.last ?? 60) * 1.45
    context.fill(Path(CGRect(origin: .zero, size: size)),
                 with: .radialGradient(Gradient(colors: [theme.accent.opacity(theme.isDark ? 0.065 : 0.026), .clear]), center: center, startRadius: 4, endRadius: lensR))
    if theme.isDark {
        var scan = Path(), shimmer = Path(), sy: CGFloat = 3.5, row = 0
        while sy < ch - 2 {
            scan.addSegment(CGPoint(x: 4, y: sy), CGPoint(x: cw - 4, y: sy))
            if includeMistAndShimmer && abs(sy - center.y) <= ch * 0.24 && (row % 2 == 0) {
                var sx: CGFloat = 8 + CGFloat((row * 11) % 24)
                while sx < cw - 12 {
                    shimmer.addSegment(CGPoint(x: sx, y: sy), CGPoint(x: min(cw - 8, sx + 14), y: sy))
                    sx += 34
                }
            }
            sy += 4.0
            row += 1
        }
        context.stroke(scan, with: .color(theme.inkPrimary.opacity(0.03)), lineWidth: 0.5)
        context.strokeIfNonEmpty(shimmer, color: theme.accent.opacity(0.065), lineWidth: 0.5)
    }

    var dots = Path(), minorTicks = Path(), majorTicks = Path(), ty: CGFloat = 10, tIdx = 0
    dots.addDotGrid(in: CGRect(origin: .zero, size: size), spacing: 14)
    context.fill(dots, with: .color(theme.hairline.opacity(0.45)))
    while ty <= ch - 10 {
        let isMaj = (tIdx % 4 == 0), len: CGFloat = isMaj ? 5.2 : 2.8
        for (a, b) in [(CGPoint(x: 0, y: ty), CGPoint(x: len, y: ty)), (CGPoint(x: cw - len, y: ty), CGPoint(x: cw, y: ty))] {
            if isMaj { majorTicks.addSegment(a, b) } else { minorTicks.addSegment(a, b) }
        }
        ty += 6.5
        tIdx += 1
    }
    for frac in [0.25, 0.5, 0.75] as [CGFloat] {
        majorTicks.addSegment(CGPoint(x: cw * frac, y: 0), CGPoint(x: cw * frac, y: 3.5))
        majorTicks.addSegment(CGPoint(x: cw * frac, y: ch - 3.5), CGPoint(x: cw * frac, y: ch))
    }
    context.stroke(minorTicks, with: .color(theme.hairline.opacity(0.75)), lineWidth: 0.65)
    context.stroke(majorTicks, with: .color(theme.hairlineStrong.opacity(0.70)), lineWidth: 0.7)

    var circles = Path(), mistCore = Path(), mistHalo = Path(), azimuth = Path()
    for (rIdx, radius) in ringRadii.enumerated() {
        circles.addEllipse(in: .centered(at: center, radius: radius))
        if includeMistAndShimmer {
            let samples = Int(radius * 3.4), band = 3.6 + Double(rIdx) * 1.1
            for i in 0..<samples {
                let h = stippleHash(rIdx * 1009 + i, Int(radius))
                let rj = (Double(h & 0xFF) / 255.0 + Double((h >> 8) & 0xFF) / 255.0 - 1.0) * band
                let ang = (Double(i) / Double(samples)) * .pi * 2.0 + (Double((h >> 16) & 0x3F) / 63.0 - 0.5) * 0.055
                let dx = center.x + CGFloat(cos(ang)) * (radius + CGFloat(rj)), dy = center.y + CGFloat(sin(ang)) * (radius + CGFloat(rj))
                guard dx >= 7, dx <= cw - 7, dy >= 5, dy <= ch - 5,
                      Double((h >> 22) & 0xFF) / 255.0 < 0.72 * (1.0 - abs(rj) / max(0.5, band) * 0.62) else { continue }
                if abs(rj) < 1.55 { mistCore.addRect(CGRect(x: dx, y: dy, width: 0.95, height: 0.95)) }
                else { mistHalo.addRect(CGRect(x: dx, y: dy, width: 0.75, height: 0.75)) }
            }
        }
        if rIdx >= 1 {
            let half = (rIdx == 1 ? 2.1 : 2.7) * 0.5
            for deg in stride(from: 0, to: 360, by: 30) where deg % 90 != 0 {
                let rad = Double(deg) * .pi / 180.0
                let x0 = center.x + CGFloat(cos(rad)) * (radius - half), y0 = center.y + CGFloat(sin(rad)) * (radius - half)
                if x0 >= 6 && x0 <= cw - 6 && y0 >= 4 && y0 <= ch - 4 { azimuth.addRadialSegment(center: center, angle: rad, r0: radius - half, r1: radius + half) }
            }
        }
    }
    let ringColor = theme.isMultiColorSpectrum ? theme.accent : theme.accentSecondary
    let tickColor = theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary
    context.fillIfNonEmpty(mistHalo, color: ringColor.opacity(theme.isDark ? 0.12 : 0.09))
    context.fillIfNonEmpty(mistCore, color: ringColor.opacity(theme.isDark ? 0.20 : 0.15))
    context.strokeIfNonEmpty(circles, color: ringColor.opacity(theme.isDark ? 0.28 : 0.24), lineWidth: 0.65, dash: [2.2, 3.0])
    context.strokeIfNonEmpty(azimuth, color: tickColor.opacity(theme.isDark ? 0.45 : 0.37), lineWidth: 0.6)
    context.strokeLine(CGPoint(x: 6, y: center.y), CGPoint(x: cw - 6, y: center.y), color: theme.hairline.opacity(0.41), lineWidth: 0.6)
    context.strokeLine(CGPoint(x: center.x, y: 4), CGPoint(x: center.x, y: ch - 4), color: theme.hairline.opacity(0.41), lineWidth: 0.6)
    if includeMistAndShimmer {
        var cross = Path()
        cross.addCross(at: center, arm: 3.5)
        context.stroke(cross, with: .color((theme.isMultiColorSpectrum ? theme.accent : theme.reticle).opacity(0.50)), lineWidth: 0.75)
    }

    let cAlpha = theme.isDark ? 0.72 : 0.68, spec = compassFourColor && theme.isMultiColorSpectrum
    let muted = compassFourColor ? theme.accentSecondary.opacity(theme.isDark ? 0.62 : 0.58) : theme.inkMuted.opacity(theme.isDark ? 0.82 : 0.78)
    for (lbl, pos, anc, col) in [
        ("000°", CGPoint(x: center.x, y: 8.5), UnitPoint.center, spec ? theme.accent.opacity(cAlpha) : muted),
        ("180°", CGPoint(x: center.x, y: ch - 8.5), .center, spec ? theme.accentTertiary.opacity(cAlpha) : muted),
        ("090°", CGPoint(x: cw - 8.5, y: center.y - 5.5), .trailing, spec ? theme.accentSecondary.opacity(cAlpha) : muted),
        ("270°", CGPoint(x: 8.5, y: center.y - 5.5), .leading, spec ? theme.accentQuaternary.opacity(cAlpha) : muted),
    ] { context.drawMono(lbl, size: 6.1, weight: .medium, color: col, at: pos, anchor: anc, tracking: 0.3) }
    return [CGRect(x: center.x - 16, y: 3, width: 32, height: 12), CGRect(x: center.x - 16, y: ch - 15, width: 32, height: 12),
            CGRect(x: cw - 33, y: center.y - 11, width: 24, height: 12), CGRect(x: 8.5, y: center.y - 11, width: 24, height: 12)]
}

struct TPSSparklineCanvas: View, Equatable {
    let samples: [Double]
    var peak: Double = 0
    let accent: Color
    var baselineColor: Color? = nil, isDark: Bool = true, lineWidth: CGFloat = 1.0

    var body: some View {
        Canvas { ctx, size in
            guard size.width > 4, size.height > 4 else { return }
            let leftX: CGFloat = 1.5, rightX = size.width - 1.8, topY: CGFloat = 1.8, baseY = size.height - 1.5
            let plotW = max(1, rightX - leftX), plotH = max(1, baseY - topY)
            if let baseCol = baselineColor {
                ctx.strokeLine(CGPoint(x: leftX, y: baseY), CGPoint(x: rightX, y: baseY), color: baseCol, lineWidth: 0.5)
                guard !samples.isEmpty else { return }
            }
            let clean = samples.map { $0.isFinite ? max(0.0, $0) : 0.0 }, scaleMax = max(peak.isFinite ? peak : 0.0, clean.max() ?? 0.0, 1.0)
            let points: [CGPoint] = clean.count >= 2
                ? clean.enumerated().map { CGPoint(x: leftX + (CGFloat($0.offset) / CGFloat(clean.count - 1)) * plotW, y: baseY - CGFloat(min(1.0, $0.element / scaleMax)) * plotH) }
                : (clean.first.map { v in
                    let y = baseY - CGFloat(min(1.0, v / scaleMax)) * plotH
                    return [CGPoint(x: baselineColor == nil ? leftX : leftX + plotW * 0.5, y: baselineColor == nil ? baseY - plotH * 0.15 : y), CGPoint(x: rightX, y: y)]
                } ?? [CGPoint(x: leftX, y: baseY), CGPoint(x: rightX, y: topY + plotH * 0.4)])
            guard let last = points.last else { return }
            var line = Path(), fill = Path()
            line.addPolyline(points)
            fill.addAreaUnderCurve(points, baseY: baseY)
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [accent.opacity(isDark ? 0.26 : 0.16), accent.opacity(0.01)]), startPoint: CGPoint(x: 0, y: topY), endPoint: CGPoint(x: 0, y: baseY)))
            ctx.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            ctx.fillCircle(at: last, radius: 2.3, color: accent.opacity(isDark ? 0.30 : 0.20))
            ctx.fillCircle(at: last, radius: 1.25, color: accent)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Precision Drafting Primitives, Cursor & Inspection

struct DividedRow<Item, Cell: View>: View {
    let items: [Item]
    var dividerOpacity: Double = 1.0
    @ViewBuilder let cell: (Int, Item) -> Cell
    @Environment(\.agyTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                cell(idx, item)
                if idx < items.count - 1 { Rectangle().fill(theme.hairline.opacity(dividerOpacity)).frame(width: 1) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct CornerReticleOverlay: View {
    let color: Color
    var length: CGFloat = 5, lineWidth: CGFloat = 1
    var body: some View {
        GeometryReader { geo in
            let inset = lineWidth * 0.5
            let rect = CGRect(x: inset, y: inset, width: max(0, geo.size.width - lineWidth), height: max(0, geo.size.height - lineWidth))
            Path { $0.addCornerBrackets(rect: rect, arm: min(length, min(geo.size.width, geo.size.height) / 3)) }
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .square, lineJoin: .miter))
        }
        .allowsHitTesting(false)
    }
}

struct HairlineRule: View {
    var showCrosshairs: Bool = true
    @Environment(\.agyTheme) private var theme
    var body: some View {
        Rectangle().fill(theme.hairline).frame(height: 1).overlay {
            if showCrosshairs {
                Canvas { ctx, sz in
                    let a = theme.isDark ? 0.50 : 0.44, lw: CGFloat = theme.isMultiColorSpectrum ? 0.9 : 0.85
                    ctx.strokeLine(CGPoint(x: 14, y: 0), CGPoint(x: 14, y: sz.height), color: (theme.isMultiColorSpectrum ? theme.accentQuaternary : theme.accentSecondary).opacity(a), lineWidth: lw)
                    ctx.strokeLine(CGPoint(x: sz.width - 14, y: 0), CGPoint(x: sz.width - 14, y: sz.height), color: (theme.isMultiColorSpectrum ? theme.accentTertiary : theme.accentSecondary).opacity(a), lineWidth: lw)
                }
                .frame(height: 5).allowsHitTesting(false)
            }
        }
    }
}

struct ArchivalGrainOverlay: View {
    @Environment(\.agyTheme) private var theme
    private static func makeTile(darkMode: Bool) -> NSImage? {
        let side = 128
        var rgba = [UInt8](repeating: 0, count: side * side * 4), seed: UInt64 = 0x9E3779B97F4A7C15
        for i in 0..<(side * side) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let r1 = Int((seed >> 33) & 0xFF)
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let n = (r1 + Int((seed >> 33) & 0xFF)) >> 1, base = i * 4
            if darkMode {
                let a = UInt8(min(11, max(0, (n * 11) / 255)))
                for c in 0..<4 { rgba[base + c] = a }
            } else { rgba[base + 3] = UInt8(min(12, max(0, ((255 - n) * 12) / 255))) }
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }
    private static let lightTile = makeTile(darkMode: false), darkTile = makeTile(darkMode: true)
    var body: some View {
        if !theme.isNotch, let img = theme.isDark ? Self.darkTile : Self.lightTile {
            Image(nsImage: img).resizable(resizingMode: .tile).allowsHitTesting(false)
        }
    }
}

@MainActor
final class PointingCursorCoordinator {
    static let shared = PointingCursorCoordinator()
    private var state = CursorStackState()
    func setPointing(_ active: Bool, token: String) {
        switch state.setActive(active, token: token) {
        case .none: break
        case .pushPointingHand: NSCursor.pointingHand.push()
        case .popPointingHand:  NSCursor.pop()
        }
    }
    func releaseAll() { if state.releaseAll() == .popPointingHand { NSCursor.pop() } }
}

private struct PointingCursorModifier: ViewModifier {
    let token: String, enabled: Bool, onHoverChanged: ((Bool) -> Void)?
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryStaticRender) private var isStaticRender
    private func setActive(_ active: Bool) {
        onHoverChanged?(active)
        PointingCursorCoordinator.shared.setPointing(active, token: token)
    }
    @ViewBuilder
    func body(content: Content) -> some View {
        if isStaticRender {
            content
        } else {
            content
                .onHover { setActive($0 && enabled) }
                .onChange(of: enabled) { if !$0 { setActive(false) } }
                .onChange(of: isPanelVisible) { if !$0 { setActive(false) } }
                .onDisappear { setActive(false) }
        }
    }
}

/// Strictly separates pure static render trees (ZERO hover, cursor, tap, focusable, or SwiftUI Button)
/// from interactive controls whose tap gesture, explicit VoiceOver `.accessibilityAction`, and macOS 14+
/// Return/Space keyboard activation all route through the exact same `onActivate` closure.
struct TelemetryStaticSafeActionModifier: ViewModifier {
    let isStaticRender: Bool
    let cursorToken: String?
    let enabled: Bool
    let helpText: String
    let a11yLabel: String
    let isSelected: Bool
    let onHoverChanged: ((Bool) -> Void)?
    let onActivate: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStaticRender {
            content
        } else {
            content
                .contentShape(Rectangle())
                .modifier(OptionalCursor(token: cursorToken, enabled: enabled, onHoverChanged: onHoverChanged))
                .onTapGesture {
                    guard enabled else { return }
                    onActivate()
                }
                .modifier(OptionalHelp(text: helpText))
                .modifier(KeyboardActivate(enabled: enabled, onActivate: onActivate))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(a11yLabel)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction {
                    guard enabled else { return }
                    onActivate()
                }
        }
    }

    private struct OptionalCursor: ViewModifier {
        let token: String?, enabled: Bool, onHoverChanged: ((Bool) -> Void)?
        @ViewBuilder
        func body(content: Content) -> some View {
            if let token {
                content.pointingCursor(token, enabled: enabled, onHoverChanged: onHoverChanged)
            } else if let onHoverChanged {
                content.onHover { onHoverChanged($0 && enabled) }
            } else {
                content
            }
        }
    }

    private struct OptionalHelp: ViewModifier {
        let text: String
        @ViewBuilder
        func body(content: Content) -> some View {
            if text.isEmpty { content } else { content.help(text) }
        }
    }

    private struct KeyboardActivate: ViewModifier {
        let enabled: Bool, onActivate: () -> Void
        @ViewBuilder
        func body(content: Content) -> some View {
            if #available(macOS 14.0, *) {
                content
                    .focusable(enabled)
                    .focusEffectDisabled(true)
                    .onKeyPress(keys: [.return, .space]) { _ in
                        guard enabled else { return .ignored }
                        onActivate()
                        return .handled
                    }
            } else {
                content.background(LegacyKeyboardActionView(enabled: enabled, onActivate: onActivate))
            }
        }
    }

    /// macOS 13 keyboard focus + Return/Enter/Space activation fallback (interactive branch only;
    /// never instantiated under `telemetryStaticRender == true`).
    private struct LegacyKeyboardActionView: NSViewRepresentable {
        let enabled: Bool
        let onActivate: () -> Void

        func makeNSView(context: Context) -> LegacyKeyboardActionNSView {
            let v = LegacyKeyboardActionNSView()
            v.focusRingType = .none
            v.isActionEnabled = enabled
            v.onActivate = onActivate
            return v
        }

        func updateNSView(_ nsView: LegacyKeyboardActionNSView, context: Context) {
            nsView.isActionEnabled = enabled
            nsView.onActivate = onActivate
        }
    }

    private final class LegacyKeyboardActionNSView: NSView {
        var isActionEnabled: Bool = true
        var onActivate: (() -> Void)?

        override var acceptsFirstResponder: Bool { isActionEnabled }
        override var canBecomeKeyView: Bool { isActionEnabled }
        override var focusRingMaskBounds: NSRect { bounds }

        override func drawFocusRingMask() {}

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func keyDown(with event: NSEvent) {
            guard isActionEnabled else {
                super.keyDown(with: event)
                return
            }
            // Return (36), Numpad Enter (76), Space (49)
            switch event.keyCode {
            case 36, 76, 49:
                onActivate?()
            default:
                super.keyDown(with: event)
            }
        }
    }
}

extension View {
    func pointingCursor(_ token: String, enabled: Bool = true, onHoverChanged: ((Bool) -> Void)? = nil) -> some View {
        modifier(PointingCursorModifier(token: token, enabled: enabled, onHoverChanged: onHoverChanged))
    }
    func syncInspection<Scope: Equatable, Target: Equatable>(
        _ state: Binding<ChartInspectionState<Scope, Target>>, scope: Scope, panelVisible: Bool, cursorToken: String? = nil
    ) -> some View {
        self
            .onAppear { state.wrappedValue.syncScope(scope) }
            .onChange(of: scope) { next in
                if state.wrappedValue.syncScope(next), let tok = cursorToken { PointingCursorCoordinator.shared.setPointing(false, token: tok) }
            }
            .onChange(of: panelVisible) { visible in
                if !visible {
                    state.wrappedValue.reset()
                    if let tok = cursorToken { PointingCursorCoordinator.shared.setPointing(false, token: tok) }
                }
            }
            .onDisappear {
                state.wrappedValue.reset()
                if let tok = cursorToken { PointingCursorCoordinator.shared.setPointing(false, token: tok) }
            }
    }
}

struct DotGraticuleBackground: View {
    var spacing: CGFloat = 10
    @Environment(\.agyTheme) private var theme
    var body: some View {
        Canvas { ctx, sz in
            var dots = Path()
            dots.addDotGrid(in: CGRect(origin: .zero, size: sz), spacing: spacing)
            ctx.fillIfNonEmpty(dots, color: theme.hairline.opacity(0.65))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Vector Strata, Vernier, Editorial Plates & Shared Controls

func drawStrataRect(in context: inout GraphicsContext, rect: CGRect, color: Color, pattern: StrataPattern) {
    guard rect.width > 0.2, rect.height > 0.2 else { return }
    func drawClipped(_ bgOpacity: Double, _ draw: (inout GraphicsContext) -> Void) {
        context.fillRect(rect, color: color.opacity(bgOpacity))
        context.drawLayer { layer in
            var l = layer
            l.clip(to: Path(rect))
            draw(&l)
        }
    }
    switch pattern {
    case .solid: context.fillRect(rect, color: color)
    case .dense: context.fillRect(rect, color: color.opacity(0.88))
    case .muted: context.fillRect(rect, color: color.opacity(0.42))
    case .diagonalHatch:
        drawClipped(0.16) { l in
            var p = Path()
            p.addDiagonalHatch(in: rect, step: 3.2)
            l.stroke(p, with: .color(color), lineWidth: 1)
        }
    case .horizontalHatch:
        drawClipped(0.14) { l in
            var p = Path(), y = rect.minY + 1
            while y < rect.maxY {
                p.addSegment(CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y))
                y += 2.6
            }
            l.stroke(p, with: .color(color), lineWidth: 1)
        }
    case .stipple:
        drawClipped(0.14) { l in
            var dots = Path(), row = 0, y = rect.minY + 0.5
            while y < rect.maxY {
                var x = rect.minX + (row % 2 == 0 ? 0.5 : 2.0)
                while x < rect.maxX {
                    dots.addRect(CGRect(x: x, y: y, width: 1.2, height: 1.2))
                    x += 3.0
                }
                row += 1
                y += 2.55
            }
            l.fillIfNonEmpty(dots, color: color)
        }
    case .outline:
        context.fillRect(rect, color: color.opacity(0.10))
        context.strokeRect(rect.insetBy(dx: 0.5, dy: 0.5), color: color)
    }
}

struct StrataSwatch: View {
    let color: Color, pattern: StrataPattern
    var size: CGFloat = 7
    var body: some View {
        Canvas { ctx, s in
            var c = ctx
            drawStrataRect(in: &c, rect: CGRect(origin: .zero, size: s), color: color, pattern: pattern)
        }
        .frame(width: size, height: size)
    }
}

struct StrataSegment: Identifiable { let id: String, color: Color, pattern: StrataPattern, fraction: Double }

struct StrataBarView: View {
    let segments: [StrataSegment]
    var focusedId: String? = nil
    var focusedTarget: ModelFocusTarget? = nil
    var height: CGFloat = 5
    @Environment(\.agyTheme) private var theme
    var body: some View {
        Canvas { context, size in
            context.fillRect(CGRect(origin: .zero, size: size), color: theme.hairline)
            let layouts = InstrumentMath.allocateSplitBarSegments(
                values: segments.map(\.fraction),
                totalWidth: Double(size.width),
                gap: 1.5,
                minSegmentWidth: 2.0
            )
            guard !layouts.isEmpty else { return }
            let anyFocused = (focusedTarget != nil) || (focusedId != nil)
            for item in layouts {
                let seg = segments[item.index]
                var ctx = context
                let isFocused: Bool = {
                    if let target = focusedTarget {
                        return target.memberIds.contains(seg.id.lowercased())
                    }
                    return focusedId == seg.id
                }()
                let c = anyFocused ? (isFocused ? theme.accent : theme.inkMuted.opacity(theme.isDark ? 0.28 : 0.22)) : seg.color
                drawStrataRect(in: &ctx, rect: CGRect(x: CGFloat(item.x), y: 0, width: CGFloat(item.width), height: size.height), color: c, pattern: seg.pattern)
            }
        }
        .frame(height: height)
    }
}

struct VernierScaleBar: View {
    let fraction: CGFloat, fillColor: Color
    var paceMarkerFraction: CGFloat? = nil, paceWarning: Bool = false, ticks: Int = 60
    @Environment(\.agyTheme) private var theme
    var body: some View {
        Canvas { ctx, size in
            ctx.drawVernierTicksAndPace(size: size, fraction: fraction, ticks: ticks, topPad: 4, barBottom: size.height, litColor: fillColor,
                                        dimColor: theme.hairlineStrong.opacity(theme.isDark ? 0.55 : 0.48),
                                        paceMarkerFraction: paceMarkerFraction, paceColor: paceWarning ? theme.signalAmber : theme.inkPrimary, caliperStyle: false)
        }
        .frame(height: 17)
    }
}

struct PrecisionHeroNumber: View {
    var prefix: String? = nil
    let whole: String
    var fraction: String? = nil, suffix: String? = nil, size: CGFloat = 34, weight: Font.Weight = .light, accentPrimary: Color? = nil
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion

    var body: some View {
        let tr: ContentTransition = (isStaticRender || reduceMotion) ? .identity : .numericText()
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if let p = prefix, !p.isEmpty { monoText(p, size * 0.44, weight: .light, color: theme.inkMuted).padding(.trailing, 2.5) }
            monoText(whole, size, weight: weight, color: accentPrimary ?? theme.inkPrimary, tabular: true).contentTransition(tr)
            if let f = fraction, !f.isEmpty { monoText(f, size * 0.50, weight: .light, color: accentPrimary?.opacity(0.8) ?? theme.inkSecondary, tabular: true).contentTransition(tr) }
            if let s = suffix, !s.isEmpty { monoText(s, size * 0.40, weight: .medium, color: theme.inkSecondary).padding(.leading, 3) }
        }
        .lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
}

struct RadarStatusDot: View {
    let kind: SessionLogic.SessionDotKind
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch kind {
            case .busy:
                if TelemetryAnimationGate.shouldAnimate(panelVisible: isPanelVisible, reduceMotion: reduceMotion, staticRender: isStaticRender) {
                    TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { ctx in
                        let raw = (ctx.date.timeIntervalSinceReferenceDate / 1.6).truncatingRemainder(dividingBy: 1.0), t = raw < 0 ? raw + 1.0 : raw
                        ZStack {
                            Circle().stroke(theme.accent.opacity(0.65 * (1 - t)), lineWidth: 1).frame(width: 6 + 8 * t, height: 6 + 8 * t)
                            Circle().fill(theme.accent).frame(width: 5.5, height: 5.5)
                        }
                    }
                } else {
                    ZStack {
                        Circle().stroke(theme.accent.opacity(0.45), lineWidth: 1).frame(width: 11, height: 11)
                        Circle().fill(theme.accent).frame(width: 5.5, height: 5.5)
                    }
                }
            case .waiting:    Rectangle().fill(theme.signalAmber).frame(width: 6, height: 6).rotationEffect(.degrees(45))
            case .doneUnseen: Circle().fill(theme.signalGreen).frame(width: 6, height: 6)
            case .grey:       Circle().fill(theme.inkMuted).frame(width: 5, height: 5)
            }
        }
        .frame(width: 12, height: 12)
    }
}

struct TelemetrySkeleton: View {
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion

    var body: some View {
        if TelemetryAnimationGate.shouldAnimate(panelVisible: isPanelVisible, reduceMotion: reduceMotion, staticRender: isStaticRender) {
            TimelineView(.animation(minimumInterval: 1.0 / 12.0)) { content(opacity: 0.45 + 0.45 * ((sin($0.date.timeIntervalSinceReferenceDate * 3.5) + 1) * 0.5)) }
        } else { content(opacity: 0.85) }
    }

    private func content(opacity: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    monoText(loc("loadingTelemetry"), 10, weight: .semibold, color: theme.accent, tracking: 0.8)
                    Spacer()
                    Rectangle().fill(theme.hairlineStrong).frame(width: 52, height: 8)
                }
                Rectangle().fill(theme.hairlineStrong).frame(width: 148, height: 28)
                Rectangle().fill(theme.hairline).frame(height: 5)
            }
            .padding(12).opacity(opacity)
            HairlineRule(showCrosshairs: true)
            VStack(spacing: 8) {
                ForEach(0..<4, id: \.self) { i in
                    HStack {
                        Rectangle().fill(theme.hairlineStrong).frame(width: CGFloat(86 - i * 10), height: 8)
                        Spacer()
                        Rectangle().fill(theme.hairline).frame(width: 96, height: 8)
                    }
                }
            }
            .padding(12).opacity(opacity)
        }
    }
}

struct SpecimenColophon: View {
    let note: String, figure: String
    var plate: String? = nil, isNoteMonospaced: Bool = false
    @Environment(\.agyTheme) private var theme
    var body: some View {
        HStack(spacing: 5) {
            Text(note).font(isNoteMonospaced ? .mono(7.5) : .system(size: 8.4, design: .serif))
                .tracking(isNoteMonospaced ? 0.45 : 0).italic(!isNoteMonospaced).foregroundColor(theme.inkMuted).lineLimit(1)
            Spacer(minLength: 4)
            if let plate {
                Text(plate).font(.system(size: 8.5, design: .serif)).italic().foregroundColor(theme.inkMuted.opacity(0.75))
                monoText("·", 7.5, color: theme.inkMuted.opacity(0.45))
            }
            monoText(figure, 7.5, color: theme.inkMuted.opacity(0.76), tracking: 0.8)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
    }
}

struct TelemetryStateBox: View {
    let icon: String, tint: Color, text: String
    var height: CGFloat = 120, invertedRetry: Bool = false, retryAction: (() -> Void)? = nil
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 17, weight: .light)).foregroundColor(tint)
            monoText(text, 10, color: theme.inkSecondary).multilineTextAlignment(.center)
            if let retry = retryAction {
                monoText(loc("retry").uppercased(), invertedRetry ? 10 : 9, weight: invertedRetry ? .bold : .medium,
                         color: invertedRetry ? theme.invertedInk : theme.accent, tracking: invertedRetry ? 0 : 0.8)
                    .padding(.horizontal, invertedRetry ? 8 : 10).padding(.vertical, invertedRetry ? 3 : 4)
                    .background(invertedRetry ? theme.invertedBg : theme.surfaceRaised.opacity(theme.isDark ? 0.35 : 0.55))
                    .overlay(Rectangle().stroke(invertedRetry ? Color.clear : theme.accent.opacity(0.6), lineWidth: 0.75))
                    .contentShape(Rectangle()).onTapGesture(perform: retry)
            }
        }
        .padding(.horizontal, 14).frame(maxWidth: .infinity).frame(height: height)
    }
}

struct DiamondTagBadge: View {
    let text: String, color: Color
    var fontSize: CGFloat = 7.5, showDiamond: Bool = true, tracking: CGFloat = 0.45
    @Environment(\.agyTheme) private var theme
    var body: some View {
        HStack(spacing: 3.5) {
            if showDiamond { Rectangle().fill(color).frame(width: 4.5, height: 4.5).rotationEffect(.degrees(45)) }
            monoText(text, fontSize, weight: .medium, color: color, tracking: tracking, tabular: true).lineLimit(1)
        }
        .padding(.horizontal, 5).padding(.vertical, 1.5).background(color.opacity(theme.isDark ? 0.11 : 0.08))
        .overlay(Rectangle().strokeBorder(color.opacity(0.52), lineWidth: 0.75))
    }
}

struct AgentSourceIcon: View, Equatable {
    let source: AgentSource
    var size: CGFloat = 14
    var color: Color? = nil
    @Environment(\.agyTheme) private var theme

    static func == (lhs: AgentSourceIcon, rhs: AgentSourceIcon) -> Bool {
        lhs.source == rhs.source && lhs.size == rhs.size && lhs.color == rhs.color
    }

    var body: some View {
        let safeSize: CGFloat = (size.isFinite && size > 0) ? size : 0
        let eoFill = (AgentSourceGlyph.fillRule(for: source) == .evenOdd)
        Group {
            if safeSize > 0 {
                AgentSourceGlyphShape(source: source)
                    .fill(color ?? theme.inkPrimary, style: FillStyle(eoFill: eoFill, antialiased: true))
            } else {
                Color.clear
            }
        }
        .frame(width: safeSize, height: safeSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.displayName)
    }
}

struct AgentSourceMicroBadge: View {
    let source: AgentSource
    var fontSize: CGFloat = 7.5
    @Environment(\.agyTheme) private var theme

    private var badgeColor: Color {
        theme.inkSecondary
    }

    var body: some View {
        let tint = badgeColor
        monoText(source.badgeCode, fontSize, weight: .semibold, color: tint, tracking: 0.4)
            .padding(.horizontal, 3.5)
            .padding(.vertical, 1)
            .background(tint.opacity(theme.isDark ? 0.14 : 0.09))
            .overlay(Rectangle().strokeBorder(tint.opacity(0.52), lineWidth: 0.65))
            .fixedSize()
    }
}

struct PlateHeaderRow<Trailing: View>: View {
    let index: String, title: String
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.agyTheme) private var theme
    var body: some View {
        HStack(spacing: 5) {
            monoText(index, 8, weight: .semibold, color: theme.accent.opacity(0.92)).fixedSize()
            monoText(title, 8, color: theme.inkSecondary, tracking: 0.8).lineLimit(1)
            Spacer(minLength: 4)
            trailing()
        }
    }
}

struct CalibratedDayAxis: View, Equatable {
    let daysInMonth: Int, labelDays: [Int], todayDay: Int?
    var showTicks: Bool = true
    @Environment(\.agyTheme) private var theme

    static func == (lhs: CalibratedDayAxis, rhs: CalibratedDayAxis) -> Bool {
        lhs.daysInMonth == rhs.daysInMonth
            && lhs.labelDays == rhs.labelDays
            && lhs.todayDay == rhs.todayDay
            && lhs.showTicks == rhs.showTicks
    }

    var body: some View {
        let labelSet = Set(labelDays), total = max(1, daysInMonth)
        VStack(spacing: showTicks ? 3 : 0) {
            if showTicks {
                Canvas { ctx, size in
                    var minor = Path(), major = Path(), today = Path()
                    for day in 1...total {
                        let cx = CGFloat(InstrumentMath.normalizedDayX(day: day, daysInMonth: total)) * size.width, isMaj = labelSet.contains(day)
                        let rect = CGRect(x: min(max(0, cx - 0.4), max(0, size.width - 0.8)), y: 0, width: 0.8, height: isMaj ? 4.0 : 2.0)
                        if day == todayDay { today.addRect(rect) } else if isMaj { major.addRect(rect) } else { minor.addRect(rect) }
                    }
                    ctx.fill(minor, with: .color(theme.hairline))
                    ctx.fill(major, with: .color(theme.hairlineStrong))
                    ctx.fillIfNonEmpty(today, color: theme.accent)
                }
                .frame(height: 4)
            }
            Canvas { ctx, size in
                for day in labelDays {
                    let x: CGFloat = total <= 1 ? size.width * 0.5 : (day == 1 ? 0 : (day == total ? size.width : CGFloat(InstrumentMath.normalizedDayX(day: day, daysInMonth: total)) * size.width))
                    let anchor: UnitPoint = total <= 1 ? .center : (day == 1 ? .leading : (day == total ? .trailing : .center))
                    ctx.drawMono(String(format: "%02d", day), size: showTicks ? 7.5 : 8.0, color: day == todayDay ? theme.accent : theme.inkMuted, at: CGPoint(x: x, y: 4.5), anchor: anchor)
                }
                if let today = todayDay, (1...total).contains(today) {
                    let lw = ctx.resolve(Text(String(format: "%02d", today)).font(.mono(7.5))).measure(in: size).width
                    let cx = CGFloat(InstrumentMath.normalizedDayX(day: today, daysInMonth: total)) * size.width
                    let rawX: CGFloat = total <= 1 ? cx : (today == 1 ? lw * 0.5 : (today == total ? size.width - lw * 0.5 : cx))
                    ctx.fillRect(CGRect(x: min(max(1.5, rawX), max(1.5, size.width - 1.5)) - 1.5, y: 9.0, width: 3, height: 3), color: theme.accent)
                }
            }
            .frame(height: 12)
        }
    }
}

struct ToolbarIconButton: View {
    let systemName: String, helpText: String
    var isSpinning: Bool = false
    let action: () -> Void
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryPanelVisible) private var isPanelVisible
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Group {
            if isSpinning && TelemetryAnimationGate.shouldAnimate(active: true, panelVisible: isPanelVisible, reduceMotion: reduceMotion, staticRender: isStaticRender) {
                CoreAnimationSpinnerView(systemName: systemName, pointSize: 10.5, weight: .medium, color: theme.accent)
            } else {
                Image(systemName: systemName).font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(hovering ? theme.inkPrimary : (isSpinning ? theme.accent : theme.inkSecondary))
            }
        }
        .frame(width: 24, height: 22)
        .background(RoundedRectangle(cornerRadius: AGYTheme.controlRadius, style: .continuous).fill(hovering ? theme.surfaceRaised : .clear))
        .contentShape(Rectangle()).help(helpText)
        .accessibilityElement(children: .ignore).accessibilityLabel(helpText).accessibilityAddTraits(.isButton)
        .onHover { hovering = $0 }.onTapGesture(perform: action)
    }
}

enum TelemetryMotion {
    static let tabIndicator        = Animation.spring(response: 0.26, dampingFraction: 0.84, blendDuration: 0)
    static let popoverTabIndicator = Animation.spring(response: 0.22, dampingFraction: 0.96, blendDuration: 0)
    static let tabContent          = Animation.spring(response: 0.28, dampingFraction: 0.88, blendDuration: 0)
    static let popoverTabContent   = Animation.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.18)
    static let panelHeight         = Animation.spring(response: 0.28, dampingFraction: 0.90, blendDuration: 0)
    static let reduced             = Animation.easeOut(duration: 0.14)

    static func tabContentTransition(direction: SlideDirection, isNotch: Bool = true, reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        let dx: CGFloat = (direction == .forward ? 1 : -1) * (isNotch ? 18 : 10)
        if !isNotch { return .asymmetric(insertion: .opacity.combined(with: .offset(x: dx)), removal: .opacity) }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(x: dx)).combined(with: .scale(scale: 0.992, anchor: .top)),
            removal: .opacity.combined(with: .scale(scale: 0.992, anchor: .top))
        )
    }
    static func headerAccessoryTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 3)), removal: .opacity.combined(with: .offset(y: -3)))
    }
}

extension DisplayTab {
    func shortLabel(_ loc: Localizer) -> String {
        switch self {
        case .cost: return loc("tabCostShort")
        case .tokens: return loc("tabTokensShort")
        case .time: return loc("tabTimeShort")
        case .session: return loc("tabSessionShort")
        case .subscription: return loc("tabPlanShort")
        }
    }
    func accessibilityTitle(_ loc: Localizer) -> String {
        switch self {
        case .cost: return loc("cost")
        case .tokens: return loc("tokens")
        case .time: return loc("timeTab")
        case .session: return loc("sessionTab")
        case .subscription: return loc("subTab")
        }
    }
}

private struct HairlineSelectionStrip<Value: Hashable, Cell: View>: View {
    let items: [Value]
    @Binding var selection: Value
    let height: CGFloat, platePrefix: String, ruleColor: (Int) -> Color, accessibilityTitle: (Value) -> String
    @ViewBuilder let cell: (Int, Value, Bool, Bool) -> Cell
    @Environment(\.agyTheme) private var theme
    @Environment(\.telemetryStaticRender) private var isStaticRender
    @Environment(\.telemetryReduceMotion) private var reduceMotion
    @Namespace private var ns
    @State private var hovered: Value?

    var body: some View {
        let anim: Animation? = isStaticRender ? nil : (reduceMotion ? TelemetryMotion.reduced : (theme.isNotch ? TelemetryMotion.tabIndicator : TelemetryMotion.popoverTabIndicator))
        DividedRow(items: items, dividerOpacity: 0.75) { idx, item in
            let selected = (item == selection), isHovered = (item == hovered)
            cell(idx, item, selected, isHovered)
                .frame(maxWidth: .infinity).frame(height: height)
                .background(ZStack(alignment: .bottom) {
                    if selected {
                        Rectangle().fill(theme.surfaceRaised.opacity(theme.isDark ? 0.48 : 0.70)).matchedGeometryEffect(id: "\(platePrefix)Plate", in: ns)
                        Rectangle().fill(ruleColor(idx)).frame(height: 1.5).matchedGeometryEffect(id: "\(platePrefix)Rule", in: ns)
                    } else if isHovered { Rectangle().fill(theme.surfaceRaised.opacity(0.42)) }
                })
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore).accessibilityLabel(accessibilityTitle(item))
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
                .onTapGesture { if selection != item { selection = item } }
        }
        .animation(anim, value: selection)
    }
}

struct TelemetryTabBar: View {
    let items: [DisplayTab]
    @Binding var selection: DisplayTab
    @ObservedObject var sessionStore: SessionStore
    let loc: Localizer
    @Environment(\.agyTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(theme.hairline).frame(height: 1)
            HairlineSelectionStrip(items: items, selection: $selection, height: 25, platePrefix: "tab",
                                   ruleColor: { theme.tabAccent(index: $0) }, accessibilityTitle: { $0.accessibilityTitle(loc) }) { index, tab, sel, hov in
                let ruleCol = theme.tabAccent(index: index)
                let inactiveIdx = theme.isMultiColorSpectrum ? ruleCol.opacity(theme.isDark ? 0.78 : 0.72) : theme.accentSecondary.opacity(theme.isDark ? 0.55 : 0.50)
                HStack(spacing: 3.5) {
                    monoText(String(format: "%02d", index + 1), 8, weight: sel ? .semibold : .regular, color: sel ? ruleCol : inactiveIdx)
                    monoText(tab.shortLabel(loc), 9.5, weight: sel ? .semibold : .regular,
                             color: sel ? theme.inkPrimary : (hov ? theme.inkPrimary.opacity(0.85) : theme.inkSecondary), tracking: 0.4)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    if tab == .session, sessionStore.anyWaiting || sessionStore.liveCount > 0 {
                        let dotCol: Color = sessionStore.anyWaiting ? theme.signalAmber : (sessionStore.anyBusy ? theme.accent : (sessionStore.anyDoneUnseen ? theme.signalGreen : theme.inkMuted))
                        let txtCol: Color = sessionStore.anyWaiting ? theme.signalAmber : (sel ? theme.inkPrimary : (dotCol == theme.inkMuted ? theme.inkSecondary : dotCol))
                        HStack(spacing: 2) {
                            Circle().fill(dotCol).frame(width: sessionStore.anyWaiting ? 4 : 3.5, height: sessionStore.anyWaiting ? 4 : 3.5)
                            monoText("\(sessionStore.liveCount)", 8, weight: sessionStore.anyWaiting ? .semibold : .medium, color: txtCol)
                        }
                    }
                }
            }
            Rectangle().fill(theme.hairline).frame(height: 1)
        }
    }
}

struct TelemetrySegmentedStrip<Value: Hashable>: View {
    let items: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @Environment(\.agyTheme) private var theme
    var body: some View {
        VStack(spacing: 0) {
            HairlineSelectionStrip(items: items, selection: $selection, height: 24, platePrefix: "sub",
                                   ruleColor: { _ in theme.accent }, accessibilityTitle: label) { _, item, sel, hov in
                monoText(label(item).uppercased(), 9.5, weight: sel ? .semibold : .regular,
                         color: sel ? theme.inkPrimary : (hov ? theme.inkPrimary.opacity(0.85) : theme.inkSecondary), tracking: 0.8)
            }
            HairlineRule(showCrosshairs: true)
        }
    }
}

struct TokenTypeBar: View {
    let usage: PeriodUsage
    @Environment(\.localizer) private var loc
    @Environment(\.agyTheme) private var theme
    var body: some View {
        let entries: [(id: String, key: String, color: Color, pattern: StrataPattern, value: Int)] = [
            ("cr", "tkCR", theme.accent, .solid, usage.totalCacheRead), ("in", "tkIn", theme.inkPrimary.opacity(0.68), .dense, usage.totalInput),
            ("ot", "tkOut", theme.inkSecondary.opacity(0.70), .diagonalHatch, usage.totalOutput), ("cw", "tkCW", theme.inkMuted.opacity(0.45), .outline, usage.totalCacheWrite),
        ]
        VStack(alignment: .leading, spacing: 5) {
            StrataBarView(segments: entries.map { StrataSegment(id: $0.id, color: $0.color, pattern: $0.pattern, fraction: usage.totalTokens > 0 ? Double($0.value) / Double(usage.totalTokens) : 0) }, height: 5)
            HStack(spacing: 10) {
                ForEach(entries, id: \.id) { item in
                    HStack(spacing: 4) {
                        StrataSwatch(color: item.color, pattern: item.pattern, size: 6)
                        monoText(loc(item.key).uppercased(), 8.5, weight: .semibold, color: theme.inkSecondary)
                        monoText(formatTokensShort(item.value).uppercased(), 8.5, weight: .medium, color: theme.inkPrimary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
