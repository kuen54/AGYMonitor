import SwiftUI
import AppKit
import CoreText
import QuartzCore

// MARK: - Shared sRGB Color Space, Color Resolution & Artwork Key

let agySRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
private let agyDarkAppearance: NSAppearance? = NSAppearance(named: .darkAqua)
private let agyLightAppearance: NSAppearance? = NSAppearance(named: .aqua)

struct TelemetryArtKey: Hashable {
    let tag: String, tokens: [Int], strings: [String], theme: AGYTheme.CacheKey
    init(_ tag: String, ints: [Int] = [], strings: [String] = [], theme: AGYTheme.CacheKey) {
        self.tag = tag
        self.tokens = ints
        self.strings = strings
        self.theme = theme
    }
}

func resolveCGColor(_ color: Color, isDark: Bool) -> CGColor {
    let ns = NSColor(color)
    var out: CGColor?
    if let app = isDark ? agyDarkAppearance : agyLightAppearance {
        app.performAsCurrentDrawingAppearance {
            out = ns.usingColorSpace(.sRGB)?.cgColor ?? ns.cgColor
        }
    }
    return out ?? ns.usingColorSpace(.sRGB)?.cgColor ?? ns.cgColor
}

@inline(__always)
func cgColorWithAlphaScale(_ color: CGColor, _ factor: CGFloat) -> CGColor {
    color.copy(alpha: color.alpha * factor) ?? color
}

// MARK: - CoreGraphics Artwork & Placed Layer Image Rasterizers

func renderCGArtworkNSImage(
    size: CGSize,
    scale: CGFloat = 2.0,
    draw: (CGContext, CGSize) -> Void
) -> NSImage? {
    guard size.width.isFinite, size.height.isFinite,
          size.width >= 2, size.height >= 2,
          size.width <= 8192, size.height <= 8192,
          scale.isFinite, scale > 0 else { return nil }
    let wPx = Int((size.width * scale).rounded())
    let hPx = Int((size.height * scale).rounded())
    guard wPx >= 2, hPx >= 2, wPx <= 16_384, hPx <= 16_384 else { return nil }
    guard let ctx = CGContext(
        data: nil,
        width: wPx,
        height: hPx,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: agySRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSubpixelPositioning(true)
    ctx.setShouldSubpixelPositionFonts(true)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx, size)
    guard let cg = ctx.makeImage() else { return nil }
    return NSImage(cgImage: cg, size: size)
}

/// Pre-rasterized layer content snapped to the device pixel grid (`frame` in flipped view point space).
struct CGPlacedImage {
    let image: CGImage
    let frame: CGRect
}

/// Rasterizes top-left-origin CoreGraphics drawing covering `rect` into an RGBA8 sRGB `CGImage`
/// with pixel-snapped origin and size so placing `layer.frame = placed.frame` aligns 1:1 on the device grid.
func renderCGPlacedImage(
    rect: CGRect,
    scale: CGFloat,
    draw: (CGContext) -> Void
) -> CGPlacedImage? {
    guard rect.minX.isFinite, rect.minY.isFinite, rect.width.isFinite, rect.height.isFinite,
          rect.width > 0, rect.height > 0, rect.width <= 4096, rect.height <= 4096,
          scale.isFinite, scale > 0, scale <= 8 else { return nil }
    let px0 = floor(rect.minX * scale)
    let py0 = floor(rect.minY * scale)
    let px1 = ceil(rect.maxX * scale)
    let py1 = ceil(rect.maxY * scale)
    let wPx = Int(px1 - px0)
    let hPx = Int(py1 - py0)
    guard wPx >= 1, hPx >= 1, wPx <= 16_384, hPx <= 16_384,
          let ctx = CGContext(
              data: nil,
              width: wPx,
              height: hPx,
              bitsPerComponent: 8,
              bytesPerRow: 0,
              space: agySRGBColorSpace,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          ) else { return nil }
    let origin = CGPoint(x: px0 / scale, y: py0 / scale)
    let size = CGSize(width: CGFloat(wPx) / scale, height: CGFloat(hPx) / scale)
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSubpixelPositioning(true)
    ctx.setShouldSubpixelPositionFonts(true)
    ctx.scaleBy(x: scale, y: scale)
    ctx.translateBy(x: 0, y: size.height)
    ctx.scaleBy(x: 1, y: -1)
    ctx.translateBy(x: -origin.x, y: -origin.y)
    draw(ctx)
    guard let image = ctx.makeImage() else { return nil }
    return CGPlacedImage(image: image, frame: CGRect(origin: origin, size: size))
}

// MARK: - CoreGraphics Cached Mono Text & Strata Rendering

struct CachedCGTextLine {
    let line: CTLine
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
    let leading: CGFloat

    var lineHeight: CGFloat { ascent + descent }
    var typographicSize: CGSize { CGSize(width: width, height: ascent + descent + leading) }
}

/// Thread-safe bounded LRU store of color-independent `CTLine` measurements & glyphs
/// (rendered via `kCTForegroundColorFromContextAttributeName`, so one cached line serves all colors/themes).
final class CachedCGTextLineStore {
    static let shared = CachedCGTextLineStore(maxEntries: 512)

    private struct Key: Hashable {
        let text: String
        let sizeHundredths: Int
        let weightThousandths: Int
        let trackingHundredths: Int
        let tabular: Bool
    }

    private let lock = NSLock()
    private var lru: BoundedLRUState<Key, CachedCGTextLine>

    init(maxEntries: Int = 512) {
        self.lru = BoundedLRUState(maxEntries: max(1, maxEntries))
    }

    func font(size: CGFloat, weight: NSFont.Weight = .regular, tabular: Bool = false) -> NSFont {
        cachedCGMonoFont(size: size, weight: weight, tabular: tabular)
    }

    func line(
        for text: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        tracking: CGFloat = 0,
        tabular: Bool = false
    ) -> CachedCGTextLine? {
        guard !text.isEmpty, size.isFinite, size > 0 else { return nil }
        let safeTracking: CGFloat = tracking.isFinite ? tracking : 0
        let key = Key(
            text: text,
            sizeHundredths: Int((size * 100.0).rounded()),
            weightThousandths: Int((weight.rawValue * 1000.0).rounded()),
            trackingHundredths: Int((safeTracking * 100.0).rounded()),
            tabular: tabular
        )
        lock.lock()
        if let hit = lru.get(key) {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let resolvedFont = cachedCGMonoFont(size: size, weight: weight, tabular: tabular)
        let attrs: [NSAttributedString.Key: Any] = safeTracking == 0
            ? [
                NSAttributedString.Key(kCTFontAttributeName as String): resolvedFont,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ]
            : [
                NSAttributedString.Key(kCTFontAttributeName as String): resolvedFont,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
                NSAttributedString.Key(kCTKernAttributeName as String): safeTracking,
            ]
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
        guard width.isFinite, ascent.isFinite, descent.isFinite, leading.isFinite else { return nil }
        let entry = CachedCGTextLine(
            line: ctLine,
            width: max(0, width),
            ascent: max(0, ascent),
            descent: max(0, descent),
            leading: max(0, leading)
        )
        lock.lock()
        lru.set(entry, for: key)
        lock.unlock()
        return entry
    }

    func measure(
        _ text: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        tracking: CGFloat = 0,
        tabular: Bool = false
    ) -> CGSize {
        line(for: text, size: size, weight: weight, tracking: tracking, tabular: tabular)?.typographicSize ?? .zero
    }

    func draw(
        in ctx: CGContext,
        text: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        color: CGColor,
        at point: CGPoint,
        anchor: UnitPoint = .center,
        tracking: CGFloat = 0,
        tabular: Bool = false
    ) {
        guard let cached = line(for: text, size: size, weight: weight, tracking: tracking, tabular: tabular) else { return }
        let drawX = point.x - cached.width * anchor.x
        let baselineY = point.y - cached.lineHeight * anchor.y + cached.ascent
        ctx.saveGState()
        ctx.setFillColor(color)
        ctx.translateBy(x: drawX, y: baselineY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        ctx.textPosition = .zero
        CTLineDraw(cached.line, ctx)
        ctx.restoreGState()
    }

    func removeAll() {
        lock.lock()
        lru.removeAll()
        lock.unlock()
    }
}

func measureCGMonoText(
    _ text: String,
    size: CGFloat,
    weight: NSFont.Weight = .regular,
    tracking: CGFloat = 0,
    tabular: Bool = false
) -> CGSize {
    CachedCGTextLineStore.shared.measure(text, size: size, weight: weight, tracking: tracking, tabular: tabular)
}

func drawCGMonoText(
    in ctx: CGContext,
    text: String,
    size: CGFloat,
    weight: NSFont.Weight = .regular,
    color: CGColor,
    at point: CGPoint,
    anchor: UnitPoint = .center,
    tracking: CGFloat = 0
) {
    CachedCGTextLineStore.shared.draw(
        in: ctx,
        text: text,
        size: size,
        weight: weight,
        color: color,
        at: point,
        anchor: anchor,
        tracking: tracking
    )
}

func drawCGStrataRect(in ctx: CGContext, rect: CGRect, color: Color, pattern: StrataPattern, isDark: Bool) {
    guard rect.width > 0.2, rect.height > 0.2 else { return }
    let base = resolveCGColor(color, isDark: isDark)
    ctx.saveGState()
    defer { ctx.restoreGState() }
    switch pattern {
    case .solid:
        ctx.setFillColor(base)
        ctx.fill(rect)
    case .dense:
        ctx.setFillColor(cgColorWithAlphaScale(base, 0.88))
        ctx.fill(rect)
    case .muted:
        ctx.setFillColor(cgColorWithAlphaScale(base, 0.42))
        ctx.fill(rect)
    case .diagonalHatch:
        ctx.setFillColor(cgColorWithAlphaScale(base, 0.16))
        ctx.fill(rect)
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        ctx.clip(to: rect)
        ctx.beginPath()
        var hx = rect.minX - rect.height
        while hx < rect.maxX {
            let x0 = max(rect.minX, hx), x1 = min(rect.maxX, hx + rect.height)
            if x1 > x0 {
                ctx.move(to: CGPoint(x: x0, y: rect.maxY - max(0, rect.minX - hx)))
                ctx.addLine(to: CGPoint(x: x1, y: rect.minY + max(0, (hx + rect.height) - rect.maxX)))
            }
            hx += 3.2
        }
        ctx.setStrokeColor(base)
        ctx.setLineWidth(1)
        ctx.strokePath()
    case .horizontalHatch:
        ctx.setFillColor(cgColorWithAlphaScale(base, 0.14))
        ctx.fill(rect)
        ctx.clip(to: rect)
        ctx.beginPath()
        var y = rect.minY + 1
        while y < rect.maxY {
            ctx.move(to: CGPoint(x: rect.minX, y: y))
            ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
            y += 2.6
        }
        ctx.setStrokeColor(base)
        ctx.setLineWidth(1)
        ctx.strokePath()
    case .stipple:
        ctx.setFillColor(cgColorWithAlphaScale(base, 0.14))
        ctx.fill(rect)
        ctx.clip(to: rect)
        ctx.setFillColor(base)
        var rects: [CGRect] = []
        var row = 0, y = rect.minY + 0.5
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0.5 : 2.0)
            while x < rect.maxX {
                rects.append(CGRect(x: x, y: y, width: 1.2, height: 1.2))
                x += 3.0
            }
            row += 1
            y += 2.55
        }
        if !rects.isEmpty { ctx.fill(rects) }
    case .outline:
        ctx.setFillColor(cgColorWithAlphaScale(base, 0.10))
        ctx.fill(rect)
        let inset = rect.insetBy(dx: 0.5, dy: 0.5)
        if !inset.isNull && inset.width >= 0 && inset.height >= 0 {
            ctx.setStrokeColor(base)
            ctx.setLineWidth(1)
            ctx.stroke(inset)
        }
    }
}

// MARK: - Pure-GPU CoreAnimation Layer Helpers & Pre-Rasterized CGImage Badges

let caNoActions: [String: CAAction] = Dictionary(
    uniqueKeysWithValues: [
        "bounds", "position", "transform", "opacity", "hidden", "contents",
        "contentsScale", "contentsGravity", "backgroundColor", "fillColor",
        "strokeColor", "path", "lineWidth", "sublayers", "frame",
        "lineDashPattern", "lineDashPhase", "borderColor", "borderWidth",
        "cornerRadius", "mask", "anchorPoint",
    ].map { ($0, NSNull()) }
)

func makeNoActionLayer(scale: CGFloat = 2.0) -> CALayer {
    let layer = CALayer()
    layer.actions = caNoActions
    layer.contentsScale = scale
    return layer
}

func makeNoActionShapeLayer(scale: CGFloat = 2.0) -> CAShapeLayer {
    let layer = CAShapeLayer()
    layer.actions = caNoActions
    layer.contentsScale = scale
    return layer
}

@inline(__always)
func caWithoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
}

struct CGBadgeTextRun {
    let text: String
    let size: CGFloat
    let weight: NSFont.Weight
    let color: CGColor
    let tabular: Bool

    init(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: CGColor, tabular: Bool = true) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
        self.tabular = tabular
    }
}

struct CGRasterizedBadge {
    let image: CGImage
    let size: CGSize // in points (width, height)
}

private struct CGMonoFontCacheKey: Hashable {
    let sizeHundredths: Int
    let weightThousandths: Int
    let tabular: Bool
}

private final class CGMonoFontCache {
    static let shared = CGMonoFontCache()
    private let lock = NSLock()
    private var cache: [CGMonoFontCacheKey: NSFont] = [:]

    func font(size: CGFloat, weight: NSFont.Weight, tabular: Bool) -> NSFont {
        let safeSize = (size.isFinite && size > 0) ? size : 10.0
        let key = CGMonoFontCacheKey(
            sizeHundredths: Int((safeSize * 100.0).rounded()),
            weightThousandths: Int((weight.rawValue * 1000.0).rounded()),
            tabular: tabular
        )
        lock.lock()
        if let hit = cache[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let base = NSFont.monospacedSystemFont(ofSize: safeSize, weight: weight)
        let resolved: NSFont
        if tabular {
            let feature: [NSFontDescriptor.FeatureKey: Any] = [
                .typeIdentifier: kNumberSpacingType,
                .selectorIdentifier: kMonospacedNumbersSelector,
            ]
            let desc = base.fontDescriptor.addingAttributes([.featureSettings: [feature]])
            resolved = NSFont(descriptor: desc, size: safeSize) ?? base
        } else {
            resolved = base
        }

        lock.lock()
        if cache.count >= 64 { cache.removeAll(keepingCapacity: true) }
        cache[key] = resolved
        lock.unlock()
        return resolved
    }
}

func cachedCGMonoFont(size: CGFloat, weight: NSFont.Weight = .regular, tabular: Bool = true) -> NSFont {
    CGMonoFontCache.shared.font(size: size, weight: weight, tabular: tabular)
}

private struct MeasuredCTBadgeRun {
    let line: CTLine
    let width: CGFloat
    let ascent: CGFloat
    let descent: CGFloat
}

private func measureCGBadgeRun(_ run: CGBadgeTextRun) -> MeasuredCTBadgeRun? {
    guard !run.text.isEmpty, run.size.isFinite, run.size > 0 else { return nil }
    let font = CGMonoFontCache.shared.font(size: run.size, weight: run.weight, tabular: run.tabular)
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): run.color,
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: run.text, attributes: attrs))
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    guard width.isFinite, ascent.isFinite, descent.isFinite else { return nil }
    return MeasuredCTBadgeRun(line: line, width: max(0, width), ascent: max(0, ascent), descent: max(0, descent))
}

private func makeCGBadgeContext(widthPx: Int, heightPx: Int, scale: CGFloat) -> CGContext? {
    guard widthPx >= 2, heightPx >= 2, widthPx <= 8192, heightPx <= 2048 else { return nil }
    guard let ctx = CGContext(
        data: nil,
        width: widthPx,
        height: heightPx,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: agySRGBColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSmoothing(false)
    ctx.setShouldSmoothFonts(false)
    ctx.setAllowsFontSubpixelPositioning(false)
    ctx.setShouldSubpixelPositionFonts(false)
    ctx.scaleBy(x: scale, y: scale)
    ctx.textMatrix = .identity
    return ctx
}

/// Renders a single horizontal row of mono text runs into a crisp @2x CGImage (for header readouts).
func rasterizeCGMonoLineBadge(
    runs: [CGBadgeTextRun],
    spacing: CGFloat = 3.0,
    height: CGFloat = 12.0,
    scale: CGFloat = 2.0
) -> CGRasterizedBadge? {
    guard scale.isFinite, scale > 0, height.isFinite, height > 0 else { return nil }
    let measured = runs.compactMap(measureCGBadgeRun)
    guard !measured.isEmpty else { return nil }

    let spacingPt = spacing.isFinite ? max(0, spacing) : 0
    let rawWidth = measured.reduce(CGFloat(0)) { $0 + $1.width } + spacingPt * CGFloat(max(0, measured.count - 1))
    let maxAscent = measured.map(\.ascent).max() ?? 0
    let maxDescent = measured.map(\.descent).max() ?? 0
    let lineH = maxAscent + maxDescent
    let padX = 1.0 / scale
    let wPx = max(2, Int(ceil((rawWidth + padX * 2.0) * scale)))
    let hPx = max(2, Int(ceil(max(height, lineH) * scale)))
    guard let ctx = makeCGBadgeContext(widthPx: wPx, heightPx: hPx, scale: scale) else { return nil }

    let pointW = CGFloat(wPx) / scale
    let pointH = CGFloat(hPx) / scale
    let baselineY = (((pointH - lineH) * 0.5 + maxDescent) * scale).rounded() / scale

    var cursorX = padX
    for item in measured {
        ctx.textPosition = CGPoint(x: (cursorX * scale).rounded() / scale, y: baselineY)
        CTLineDraw(item.line, ctx)
        cursorX += item.width + spacingPt
    }
    guard let cg = ctx.makeImage() else { return nil }
    return CGRasterizedBadge(image: cg, size: CGSize(width: pointW, height: pointH))
}

/// Renders a 2-line stacked HUD badge (optional translucent backdrop) into a crisp @2x CGImage (for chart hover HUDs).
func rasterizeCGTwoLineHUDBadge(
    line1: CGBadgeTextRun,
    line2: CGBadgeTextRun,
    lineSpacing: CGFloat = 1.5,
    alignRight: Bool,
    backdropColor: CGColor? = nil,
    paddingX: CGFloat = 3.0,
    paddingY: CGFloat = 1.5,
    scale: CGFloat = 2.0
) -> CGRasterizedBadge? {
    guard scale.isFinite, scale > 0 else { return nil }
    let m1 = measureCGBadgeRun(line1)
    let m2 = measureCGBadgeRun(line2)
    guard m1 != nil || m2 != nil else { return nil }

    let h1 = m1.map { $0.ascent + $0.descent } ?? 0
    let h2 = m2.map { $0.ascent + $0.descent } ?? 0
    let gap = (m1 != nil && m2 != nil) ? (lineSpacing.isFinite ? max(0, lineSpacing) : 0) : 0
    let padX = paddingX.isFinite ? max(0, paddingX) : 0
    let padY = paddingY.isFinite ? max(0, paddingY) : 0
    let contentW = max(m1?.width ?? 0, m2?.width ?? 0)
    let contentH = h1 + gap + h2
    let wPx = max(2, Int(ceil((contentW + padX * 2.0) * scale)))
    let hPx = max(2, Int(ceil((contentH + padY * 2.0) * scale)))
    guard let ctx = makeCGBadgeContext(widthPx: wPx, heightPx: hPx, scale: scale) else { return nil }

    let pointW = CGFloat(wPx) / scale
    let pointH = CGFloat(hPx) / scale
    if let bg = backdropColor {
        ctx.setFillColor(bg)
        ctx.fill(CGRect(x: 0, y: 0, width: pointW, height: pointH))
    }

    let vMargin = (pointH - contentH) * 0.5
    if let m1 {
        let rawX = alignRight ? (pointW - padX - m1.width) : padX
        let rawY = pointH - vMargin - m1.ascent
        ctx.textPosition = CGPoint(x: (rawX * scale).rounded() / scale, y: (rawY * scale).rounded() / scale)
        CTLineDraw(m1.line, ctx)
    }
    if let m2 {
        let rawX = alignRight ? (pointW - padX - m2.width) : padX
        let rawY = vMargin + m2.descent
        ctx.textPosition = CGPoint(x: (rawX * scale).rounded() / scale, y: (rawY * scale).rounded() / scale)
        CTLineDraw(m2.line, ctx)
    }
    guard let cg = ctx.makeImage() else { return nil }
    return CGRasterizedBadge(image: cg, size: CGSize(width: pointW, height: pointH))
}

@MainActor
final class DirectHeaderBadgeChannel {
    fileprivate weak var hostView: DirectHeaderBadgeNSView?
    private var pendingHoverBadge: CGRasterizedBadge?
    private var restingBadge: CGRasterizedBadge?

    init() {}

    func setRestingBadge(_ badge: CGRasterizedBadge?) {
        restingBadge = badge
        hostView?.applyBadge(pendingHoverBadge ?? restingBadge)
    }

    /// Called directly from chart `NSView.mouseMoved` — swaps CALayer.contents synchronously with ZERO SwiftUI invalidation!
    func setHoverBadge(_ badge: CGRasterizedBadge?) {
        pendingHoverBadge = badge
        hostView?.applyBadge(pendingHoverBadge ?? restingBadge)
    }

    fileprivate func attach(_ view: DirectHeaderBadgeNSView) {
        hostView = view
        view.applyBadge(pendingHoverBadge ?? restingBadge)
    }

    fileprivate func detach(_ view: DirectHeaderBadgeNSView) {
        if hostView === view { hostView = nil }
    }
}

fileprivate final class DirectHeaderBadgeNSView: NSView {
    private let badgeLayer: CALayer = makeNoActionLayer(scale: 2.0)
    private var activeBadge: CGRasterizedBadge?
    private var slotHeight: CGFloat
    private var horizontalAlignment: HorizontalAlignment
    private var lastPropBadgeImage: CGImage?
    weak var attachedChannel: DirectHeaderBadgeChannel?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: slotHeight) }

    init(height: CGFloat, alignment: HorizontalAlignment) {
        self.slotHeight = height
        self.horizontalAlignment = alignment
        super.init(frame: NSRect(x: 0, y: 0, width: 1, height: height))
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setupLayers()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncScaleAndLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncScaleAndLayout()
    }

    override func layout() {
        super.layout()
        guard let activeBadge else { return }
        caWithoutActions { positionBadgeLayer(for: activeBadge) }
    }

    func configure(channel: DirectHeaderBadgeChannel, restingBadge: CGRasterizedBadge?, height: CGFloat, alignment: HorizontalAlignment) {
        let channelChanged = attachedChannel !== channel
        if channelChanged {
            attachedChannel?.detach(self)
            attachedChannel = channel
            lastPropBadgeImage = nil
        }

        let geometryChanged = abs(slotHeight - height) > 0.01 || horizontalAlignment != alignment
        if geometryChanged {
            slotHeight = height
            horizontalAlignment = alignment
            invalidateIntrinsicContentSize()
        }

        if let restingBadge {
            if restingBadge.image !== lastPropBadgeImage || channelChanged {
                lastPropBadgeImage = restingBadge.image
                channel.setRestingBadge(restingBadge)
            }
        } else if lastPropBadgeImage != nil {
            lastPropBadgeImage = nil
            channel.setRestingBadge(nil)
        }

        if channelChanged {
            channel.attach(self)
        } else if geometryChanged, let activeBadge {
            caWithoutActions { positionBadgeLayer(for: activeBadge) }
        }
    }

    func detachFromChannel() {
        attachedChannel?.detach(self)
        attachedChannel = nil
    }

    func applyBadge(_ badge: CGRasterizedBadge?) {
        if activeBadge?.image === badge?.image && activeBadge?.size == badge?.size { return }
        activeBadge = badge
        caWithoutActions {
            if let badge {
                badgeLayer.contents = badge.image
                badgeLayer.isHidden = false
                positionBadgeLayer(for: badge)
            } else {
                badgeLayer.contents = nil
                badgeLayer.isHidden = true
            }
        }
    }

    private func setupLayers() {
        guard let root = self.layer else { return }
        root.masksToBounds = false
        root.actions = caNoActions
        badgeLayer.contentsGravity = .resize
        badgeLayer.isHidden = true
        root.addSublayer(badgeLayer)
        syncScaleAndLayout()
    }

    private func currentScale() -> CGFloat {
        max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
    }

    private func syncScaleAndLayout() {
        let s = currentScale()
        caWithoutActions {
            layer?.contentsScale = s
            badgeLayer.contentsScale = s
            if let activeBadge { positionBadgeLayer(for: activeBadge) }
        }
    }

    private func positionBadgeLayer(for badge: CGRasterizedBadge) {
        let s = currentScale()
        let rawX: CGFloat
        switch horizontalAlignment {
        case .leading: rawX = 0
        case .center:  rawX = (bounds.width - badge.size.width) * 0.5
        default:       rawX = bounds.width - badge.size.width
        }
        let rawY = (bounds.height - badge.size.height) * 0.5
        let x = (rawX * s).rounded() / s
        let y = (rawY * s).rounded() / s
        badgeLayer.frame = CGRect(x: x, y: y, width: badge.size.width, height: badge.size.height)
    }
}

private struct DirectHeaderBadgeRepresentable: NSViewRepresentable {
    let channel: DirectHeaderBadgeChannel
    let restingBadge: CGRasterizedBadge?
    let height: CGFloat
    let alignment: HorizontalAlignment

    func makeNSView(context: Context) -> DirectHeaderBadgeNSView {
        let view = DirectHeaderBadgeNSView(height: height, alignment: alignment)
        view.configure(channel: channel, restingBadge: restingBadge, height: height, alignment: alignment)
        return view
    }

    func updateNSView(_ nsView: DirectHeaderBadgeNSView, context: Context) {
        nsView.configure(channel: channel, restingBadge: restingBadge, height: height, alignment: alignment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DirectHeaderBadgeNSView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? max(1, restingBadge?.size.width ?? 1), height: height)
    }

    static func dismantleNSView(_ nsView: DirectHeaderBadgeNSView, coordinator: ()) {
        nsView.detachFromChannel()
    }
}

/// Trailing header slot that displays `restingBadge` normally and swaps to `hoverBadge`
/// via direct CALayer.contents mutation (< 5 us, 0 SwiftUI body evals, locked `.frame(height: 12)`).
/// Falls back to SwiftUI `staticFallback` when `telemetryStaticRender == true` (SpecimenExporter safe!).
struct DirectHeaderBadgeView<StaticFallback: View>: View {
    let channel: DirectHeaderBadgeChannel
    let restingBadge: CGRasterizedBadge?
    var height: CGFloat = 12
    var alignment: HorizontalAlignment = .trailing
    @ViewBuilder let staticFallback: () -> StaticFallback

    @Environment(\.telemetryStaticRender) private var isStaticRender

    init(
        channel: DirectHeaderBadgeChannel,
        restingBadge: CGRasterizedBadge?,
        height: CGFloat = 12,
        alignment: HorizontalAlignment = .trailing,
        @ViewBuilder staticFallback: @escaping () -> StaticFallback
    ) {
        self.channel = channel
        self.restingBadge = restingBadge
        self.height = height
        self.alignment = alignment
        self.staticFallback = staticFallback
    }

    private var frameAlignment: Alignment {
        switch alignment {
        case .leading: return .leading
        case .center:  return .center
        default:       return .trailing
        }
    }

    var body: some View {
        if isStaticRender {
            staticFallback()
                .frame(height: height, alignment: frameAlignment)
        } else {
            DirectHeaderBadgeRepresentable(
                channel: channel,
                restingBadge: restingBadge,
                height: height,
                alignment: alignment
            )
            .frame(maxWidth: .infinity, alignment: frameAlignment)
            .frame(height: height)
            .layoutPriority(-1)
        }
    }
}

// MARK: - 120Hz ProMotion Hardware-Locked Display Driver & Pointer Wake Bus

@MainActor
final class PointerWakeBus {
    static let shared = PointerWakeBus()

    private var entries: [(id: ObjectIdentifier, onWake: () -> Void)] = []

    init() {}

    func register(id: ObjectIdentifier, onWake: @escaping () -> Void) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].onWake = onWake
        } else {
            entries.append((id: id, onWake: onWake))
        }
    }

    func unregister(id: ObjectIdentifier) {
        entries.removeAll { $0.id == id }
    }

    @inline(__always)
    func notifyPointerMoved() {
        let count = entries.count
        if count == 0 { return }
        if count == 1 {
            entries[0].onWake()
            return
        }
        let snapshot = entries
        for entry in snapshot {
            entry.onWake()
        }
    }
}

private struct UncheckedSendableRef<T>: @unchecked Sendable {
    let value: T
}

@available(macOS 14.0, *)
private final class HighRefreshDisplayLinkProxy: NSObject {
    weak var owner: HighRefreshDisplayDriver?

    init(owner: HighRefreshDisplayDriver) {
        self.owner = owner
        super.init()
    }

    @objc func step(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let owner else {
                link.invalidate()
                return
            }
            owner.handleDisplayLinkTick(sourceLink: link)
        }
    }
}

@MainActor
final class HighRefreshDisplayDriver: NSObject {
    private weak var boundWindow: NSWindow?
    private var displayLinkBox: AnyObject?
    private var fallbackTimer: DispatchSourceTimer?
    private var fallbackPaused = false
    private var onFrame: ((CFTimeInterval) -> Bool)?
    private var idlePauseSeconds: CFTimeInterval = 0.12
    private var lastActiveTimestamp: CFTimeInterval = 0
    private var linkGeneration: UInt64 = 0
    private var callbackGeneration: UInt64 = 0

    override init() {
        super.init()
    }

    deinit {
        if #available(macOS 14.0, *), let link = displayLinkBox as? CADisplayLink {
            if Thread.isMainThread {
                link.invalidate()
            } else {
                let boxed = UncheckedSendableRef(value: link)
                DispatchQueue.main.async { boxed.value.invalidate() }
            }
        }
        if let timer = fallbackTimer {
            timer.setEventHandler {}
            timer.cancel()
        }
    }

    var isEngaged: Bool {
        boundWindow != nil && (displayLinkBox != nil || fallbackTimer != nil)
    }

    var isPaused: Bool {
        guard isEngaged else { return true }
        if #available(macOS 14.0, *), let link = displayLinkBox as? CADisplayLink {
            return link.isPaused
        }
        return fallbackPaused
    }

    /// Starts (or updates) a 120Hz VSync loop tied to `window`.
    /// `onFrame` returns `true` when pointer/visuals moved (resets idle countdown),
    /// or `false` when stationary (auto-pauses after `idlePauseSeconds` -> 0% CPU!).
    func engage(in window: NSWindow, idlePauseSeconds: CFTimeInterval = 0.12, onFrame: @escaping (CFTimeInterval) -> Bool) {
        let clampedIdle = (idlePauseSeconds.isFinite && idlePauseSeconds > 0) ? idlePauseSeconds : 0.12
        if boundWindow === window, (displayLinkBox != nil || fallbackTimer != nil) {
            self.callbackGeneration &+= 1
            self.idlePauseSeconds = clampedIdle
            self.onFrame = onFrame
            wake()
            return
        }

        disengage()
        self.linkGeneration &+= 1
        self.callbackGeneration &+= 1
        let linkGen = self.linkGeneration
        self.boundWindow = window
        self.idlePauseSeconds = clampedIdle
        self.onFrame = onFrame
        self.lastActiveTimestamp = CACurrentMediaTime()

        if #available(macOS 14.0, *) {
            let proxy = HighRefreshDisplayLinkProxy(owner: self)
            let link = window.displayLink(target: proxy, selector: #selector(HighRefreshDisplayLinkProxy.step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.isPaused = false
            link.add(to: .main, forMode: .common)
            self.displayLinkBox = link
        } else {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.linkGeneration == linkGen else { return }
                    self.handleDisplayLinkTick(sourceLink: nil)
                }
            }
            self.fallbackPaused = false
            self.fallbackTimer = timer
            timer.resume()
        }
    }

    /// Wakes a paused display link instantaneously on the next VSync (< 1 us).
    func wake() {
        guard boundWindow != nil else {
            if displayLinkBox != nil || fallbackTimer != nil { disengage() }
            return
        }
        guard displayLinkBox != nil || fallbackTimer != nil else { return }
        lastActiveTimestamp = CACurrentMediaTime()
        if isPaused {
            setPaused(false)
        }
    }

    /// Stops and invalidates the display link completely (0% CPU, zero retain cycles).
    func disengage() {
        linkGeneration &+= 1
        callbackGeneration &+= 1
        if #available(macOS 14.0, *), let link = displayLinkBox as? CADisplayLink {
            link.invalidate()
        }
        displayLinkBox = nil
        if let timer = fallbackTimer {
            timer.setEventHandler {}
            timer.cancel()
        }
        fallbackTimer = nil
        fallbackPaused = false
        boundWindow = nil
        onFrame = nil
    }

    fileprivate func handleDisplayLinkTick(sourceLink: AnyObject?) {
        if let sourceLink, displayLinkBox !== sourceLink {
            if #available(macOS 14.0, *), let stale = sourceLink as? CADisplayLink {
                stale.invalidate()
            }
            return
        }
        guard boundWindow != nil, let onFrame else {
            disengage()
            return
        }
        let gen = callbackGeneration
        let now = CACurrentMediaTime()
        let moved = onFrame(now)
        guard isEngaged, callbackGeneration == gen else { return }
        if let sourceLink, displayLinkBox !== sourceLink { return }
        if moved {
            lastActiveTimestamp = now
        } else if (now - lastActiveTimestamp) >= idlePauseSeconds {
            setPaused(true)
        }
    }

    private func setPaused(_ paused: Bool) {
        if #available(macOS 14.0, *), let link = displayLinkBox as? CADisplayLink {
            if link.isPaused != paused {
                link.isPaused = paused
            }
            return
        }
        if let timer = fallbackTimer, fallbackPaused != paused {
            fallbackPaused = paused
            if paused {
                timer.schedule(deadline: .distantFuture, repeating: .never)
            } else {
                timer.schedule(deadline: .now(), repeating: 1.0 / 120.0, leeway: .milliseconds(1))
            }
        }
    }
}

// MARK: - Unified Pure-AppKit / CoreAnimation Chart Tracking Overlay Base

/// Unified base `NSView` for pure-GPU CoreAnimation chart hover & click overlays.
///
/// Centralizes flipped layer-backed setup, local `NSTrackingArea` management, `visibleRect`-clipped
/// hit testing, cross-window reparenting cleanup, backing-scale propagation, balanced pointing-cursor
/// ownership, and 6pt drag-cancelled click detection (`mouseDown` -> `mouseUp`).
class ChartTrackingOverlayNSView: NSView {
    private var hoverTrackingArea: NSTrackingArea?
    private var mouseDownPoint: CGPoint?
    private var activeCursorToken: String?
    private var lastAppliedBackingScale: CGFloat = 0

    /// When `false`, `hitTest(_:)` returns `nil` so clicks and scroll wheels pass straight through
    /// while `NSTrackingArea` still delivers hover events. Defaults to `true`.
    var enableHitTesting: Bool = true

    /// Mirrors `@Environment(\.telemetryPanelVisible)`. Setting to `false` immediately triggers
    /// `handleHoverExit()`, clears pending clicks, and releases any active pointing cursor.
    var isPanelVisible: Bool = true {
        didSet {
            if oldValue != isPanelVisible, !isPanelVisible {
                performHoverExit()
            }
        }
    }

    /// Optional edge insets applied to `bounds` by the default `interactiveRect` implementation.
    var trackingInsets: NSEdgeInsets = NSEdgeInsetsZero

    /// Interactive sub-region in flipped local coordinates. Subclasses may override directly
    /// (e.g. `bounds.insetBy(dx: 9, dy: 0)`) or configure `trackingInsets`.
    var interactiveRect: CGRect {
        let b = bounds
        if trackingInsets.left == 0 && trackingInsets.right == 0
            && trackingInsets.top == 0 && trackingInsets.bottom == 0 {
            return b
        }
        let w = max(0, b.width - trackingInsets.left - trackingInsets.right)
        let h = max(0, b.height - trackingInsets.top - trackingInsets.bottom)
        return CGRect(x: b.minX + trackingInsets.left, y: b.minY + trackingInsets.top, width: w, height: h)
    }

    /// Clip-safe active hit/hover region (`interactiveRect` intersected with `visibleRect`).
    var activeHitRect: CGRect {
        interactiveRect.intersection(visibleRect)
    }

    /// Current display backing scale factor (falls back to main screen / 2.0 before window attachment).
    var currentBackingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    override var isFlipped: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        if let root = layer {
            root.masksToBounds = false
            root.actions = caNoActions
            installLayers(into: root)
        }
        syncSublayerContentsScale()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let token = activeCursorToken {
            activeCursorToken = nil
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    PointingCursorCoordinator.shared.setPointing(false, token: token)
                }
            } else {
                DispatchQueue.main.async {
                    PointingCursorCoordinator.shared.setPointing(false, token: token)
                }
            }
        }
    }

    // MARK: - Subclass Hooks

    /// Called once from `init(frame:)` after `root` is configured with `masksToBounds = false` and `caNoActions`.
    func installLayers(into root: CALayer) {}

    /// Called when view bounds size changes, backing scale changes, or the view attaches to a window.
    func handleBoundsOrScaleChanged() {}

    /// Called on `mouseEntered` / `mouseMoved` when `isPanelVisible` is `true` and `localPoint` lies in `activeHitRect`.
    func handlePointerMove(event: NSEvent, localPoint: CGPoint) {}

    /// Called on `mouseExited`, pointer moving outside `activeHitRect`, panel becoming hidden,
    /// superview removal, or window detach/reparenting. Must be idempotent; subclasses overriding
    /// should call `super.handleHoverExit()`.
    func handleHoverExit() {
        mouseDownPoint = nil
        releasePointingCursor()
    }

    /// Return `true` to accept clicks at `point` (flipped local coordinates). Default `false`.
    func canAcceptClick(at point: CGPoint) -> Bool { false }

    /// Called on `mouseUp` only when `isPanelVisible`, `mouseDown` started inside `activeHitRect`,
    /// `mouseUp` ends inside `activeHitRect`, `canAcceptClick(at:)` is `true`, and travel <= 6pt.
    func handleClickRelease(at point: CGPoint) {}

    // MARK: - Interaction & Cursor Helpers

    /// Convenience alias matching `TimeChartTrackingNSView.setInteractionEnabled(_:)`.
    func setInteractionEnabled(_ enabled: Bool) {
        isPanelVisible = enabled
    }

    /// Cancels any in-flight `mouseDown` -> `mouseUp` click without clearing hover state.
    func cancelPendingClick() {
        mouseDownPoint = nil
    }

    /// Balanced pointing-hand cursor management. Automatically releases on token change,
    /// `handleHoverExit()`, and `deinit`.
    func setPointingCursor(_ active: Bool, token: String?) {
        if active, let token, !token.isEmpty {
            if activeCursorToken == token { return }
            if let prev = activeCursorToken {
                PointingCursorCoordinator.shared.setPointing(false, token: prev)
            }
            activeCursorToken = token
            PointingCursorCoordinator.shared.setPointing(true, token: token)
        } else {
            releasePointingCursor()
        }
    }

    private func releasePointingCursor() {
        guard let token = activeCursorToken else { return }
        activeCursorToken = nil
        PointingCursorCoordinator.shared.setPointing(false, token: token)
    }

    private func performHoverExit() {
        mouseDownPoint = nil
        releasePointingCursor()
        handleHoverExit()
    }

    // MARK: - AppKit Lifecycle & Tracking

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enableHitTesting, !isHidden, isPanelVisible, let sv = superview else { return nil }
        return activeHitRect.contains(convert(point, from: sv)) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            handleBoundsOrScaleChanged()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncSublayerContentsScale()
        handleBoundsOrScaleChanged()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil || (window != nil && newWindow !== window) {
            performHoverExit()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        syncSublayerContentsScale()
        handleBoundsOrScaleChanged()
    }

    override func removeFromSuperview() {
        performHoverExit()
        super.removeFromSuperview()
    }

    // MARK: - Pointer & Click Routing

    override func mouseEntered(with event: NSEvent) {
        routePointerMove(event)
    }

    override func mouseMoved(with event: NSEvent) {
        routePointerMove(event)
    }

    override func mouseExited(with event: NSEvent) {
        performHoverExit()
    }

    @inline(__always)
    private func routePointerMove(_ event: NSEvent) {
        guard isPanelVisible else { return }
        let localPoint = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(localPoint) else {
            performHoverExit()
            return
        }
        handlePointerMove(event: event, localPoint: localPoint)
    }

    override func mouseDown(with event: NSEvent) {
        guard isPanelVisible else {
            mouseDownPoint = nil
            super.mouseDown(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(pt), canAcceptClick(at: pt) else {
            mouseDownPoint = nil
            super.mouseDown(with: event)
            return
        }
        mouseDownPoint = pt
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil }
        guard let down = mouseDownPoint else {
            super.mouseUp(with: event)
            return
        }
        guard isPanelVisible else { return }
        let upPt = convert(event.locationInWindow, from: nil)
        guard activeHitRect.contains(upPt),
              canAcceptClick(at: upPt),
              hypot(upPt.x - down.x, upPt.y - down.y) <= 6 else { return }
        handleClickRelease(at: upPt)
    }

    @discardableResult
    private func syncSublayerContentsScale() -> Bool {
        let scale = currentBackingScale
        let changed = lastAppliedBackingScale > 0 && abs(scale - lastAppliedBackingScale) > 0.01
        lastAppliedBackingScale = scale
        if let root = layer {
            caWithoutActions {
                Self.applyContentsScale(scale, to: root)
            }
        }
        return changed
    }

    private static func applyContentsScale(_ scale: CGFloat, to layer: CALayer) {
        if layer.contentsScale != scale {
            layer.contentsScale = scale
        }
        if let sublayers = layer.sublayers {
            for sub in sublayers {
                applyContentsScale(scale, to: sub)
            }
        }
    }
}

// MARK: - Telemetry Artwork Cache & Cached Views

@MainActor
final class TelemetryArtworkCache {
    static let shared = TelemetryArtworkCache()
    private var lru: BoundedLRUState<AnyHashable, NSImage>
    private var activeKeysOrder: [AnyHashable] = []
    private let activeProtectionLimit: Int
    private let memoryPressureSource: DispatchSourceMemoryPressure?

    init(maxEntries: Int = 32, observeMemoryPressure: Bool = true) {
        let cap = max(1, maxEntries)
        self.lru = BoundedLRUState(maxEntries: cap)
        self.activeProtectionLimit = min(6, cap)
        guard observeMemoryPressure else {
            self.memoryPressureSource = nil
            return
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        self.memoryPressureSource = source
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if source.data.contains(.critical) {
                    self.clear()
                } else if source.data.contains(.warning) {
                    self.trim(to: 4, preserveActive: false)
                }
            }
        }
        source.resume()
    }
    deinit { memoryPressureSource?.cancel() }

    func markActive<K: Hashable>(_ key: K) {
        markActiveBox(AnyHashable(key))
    }

    private func markActiveBox(_ box: AnyHashable) {
        if let idx = activeKeysOrder.firstIndex(of: box) {
            if idx == activeKeysOrder.count - 1 { return }
            activeKeysOrder.remove(at: idx)
        }
        activeKeysOrder.append(box)
        while activeKeysOrder.count > activeProtectionLimit {
            activeKeysOrder.removeFirst()
        }
    }

    func trim(to maxCount: Int, preserveActive: Bool = true) {
        guard maxCount > 0 else {
            clear()
            return
        }
        if preserveActive && !activeKeysOrder.isEmpty {
            lru.trim(to: maxCount, keeping: Set(activeKeysOrder))
        } else {
            lru.trim(to: maxCount)
        }
        let live = Set(lru.keysInLRUOrder)
        activeKeysOrder.removeAll { !live.contains($0) }
    }

    func clear() {
        lru.removeAll()
        activeKeysOrder.removeAll()
    }

    func image<K: Hashable, V: View>(for key: K, size: CGSize, @ViewBuilder content: () -> V) -> NSImage? {
        guard size.width >= 2, size.height >= 2 else { return nil }
        let box = AnyHashable(key)
        if let hit = lru.get(box) {
            markActiveBox(box)
            return hit
        }
        let renderer = ImageRenderer(content: content().frame(width: size.width, height: size.height).environment(\.telemetryStaticRender, true))
        renderer.scale = 2.0
        guard let img = renderer.nsImage else { return nil }
        lru.set(img, for: box)
        markActiveBox(box)
        return img
    }

    func cgImage<K: Hashable>(
        for key: K,
        size: CGSize,
        scale: CGFloat = 2.0,
        draw: (CGContext, CGSize) -> Void
    ) -> NSImage? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 2, size.height >= 2 else { return nil }
        let box = AnyHashable(key)
        if let hit = lru.get(box) {
            markActiveBox(box)
            return hit
        }
        guard let img = renderCGArtworkNSImage(size: size, scale: scale, draw: draw) else { return nil }
        lru.set(img, for: box)
        markActiveBox(box)
        return img
    }
}

struct CachedTelemetryArtwork<Key: Hashable, Content: View>: View {
    let key: Key, width: CGFloat, height: CGFloat
    var cache: TelemetryArtworkCache? = nil
    @ViewBuilder let content: () -> Content
    @Environment(\.telemetryStaticRender) private var isStaticRender
    private struct SizedKey: Hashable { let key: Key, wPx: Int, hPx: Int }

    var body: some View {
        let valid = width.isFinite && height.isFinite && width >= 2 && height >= 2 && width <= 8192 && height <= 8192
        if isStaticRender || !valid {
            content().frame(width: width.isFinite ? max(0, width) : 0, height: height.isFinite ? max(0, height) : 0)
        } else if let img = (cache ?? TelemetryArtworkCache.shared).image(
            for: SizedKey(key: key, wPx: Int((width * 2).rounded()), hPx: Int((height * 2).rounded())),
            size: CGSize(width: width, height: height), content: content
        ) {
            Image(nsImage: img).resizable().frame(width: width, height: height)
        } else { content().frame(width: width, height: height) }
    }
}

struct CachedCGTelemetryArtwork<Key: Hashable>: View {
    let key: Key
    let width: CGFloat
    let height: CGFloat
    var cache: TelemetryArtworkCache? = nil
    let draw: (CGContext, CGSize) -> Void
    @Environment(\.telemetryStaticRender) private var isStaticRender
    private struct SizedKey: Hashable { let key: Key, wPx: Int, hPx: Int }

    var body: some View {
        let valid = width.isFinite && height.isFinite && width >= 2 && height >= 2 && width <= 8192 && height <= 8192
        if !valid {
            Color.clear.frame(width: width.isFinite ? max(0, width) : 0, height: height.isFinite ? max(0, height) : 0)
        } else if isStaticRender {
            if let img = renderCGArtworkNSImage(size: CGSize(width: width, height: height), scale: 2.0, draw: draw) {
                Image(nsImage: img).resizable().frame(width: width, height: height)
            } else {
                Color.clear.frame(width: width, height: height)
            }
        } else if let img = (cache ?? TelemetryArtworkCache.shared).cgImage(
            for: SizedKey(key: key, wPx: Int((width * 2).rounded()), hPx: Int((height * 2).rounded())),
            size: CGSize(width: width, height: height),
            scale: 2.0,
            draw: draw
        ) {
            Image(nsImage: img).resizable().frame(width: width, height: height)
        } else {
            Color.clear.frame(width: width, height: height)
        }
    }
}

// MARK: - Pure-GPU CoreAnimation Toolbar Spinner

struct CoreAnimationSpinnerView: NSViewRepresentable {
    let systemName: String
    let pointSize: CGFloat
    let weight: NSFont.Weight
    let color: Color

    func makeNSView(context: Context) -> CoreAnimationSpinnerNSView {
        let view = CoreAnimationSpinnerNSView()
        view.configure(systemName: systemName, pointSize: pointSize, weight: weight, color: color)
        return view
    }

    func updateNSView(_ nsView: CoreAnimationSpinnerNSView, context: Context) {
        nsView.configure(systemName: systemName, pointSize: pointSize, weight: weight, color: color)
    }

    static func dismantleNSView(_ nsView: CoreAnimationSpinnerNSView, coordinator: ()) {
        nsView.stopAnimation()
    }
}

final class CoreAnimationSpinnerNSView: NSView {
    private static let spinKey = "agy.toolbar.spin"

    private let iconLayer = CALayer()
    private var appliedSymbol: String = ""
    private var appliedPointSize: CGFloat = 0
    private var appliedWeight: NSFont.Weight = .regular
    private var appliedColor: Color?
    private var appliedCGColor: CGColor?
    private var appliedScale: CGFloat = 0
    private var animationInstalled = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setupLayer()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    deinit { stopAnimation() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func removeFromSuperview() {
        stopAnimation()
        super.removeFromSuperview()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopAnimation() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        refreshContentsIfNeeded(force: false)
        startAnimationIfNeeded()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshContentsIfNeeded(force: false)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshContentsIfNeeded(force: true)
    }

    override func layout() {
        super.layout()
        caWithoutActions {
            iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    func configure(systemName: String, pointSize: CGFloat, weight: NSFont.Weight, color: Color) {
        let specChanged = systemName != appliedSymbol || abs(pointSize - appliedPointSize) > 0.01 || weight != appliedWeight
        appliedSymbol = systemName
        appliedPointSize = pointSize
        appliedWeight = weight
        appliedColor = color
        refreshContentsIfNeeded(force: specChanged)
        if window != nil { startAnimationIfNeeded() }
    }

    func stopAnimation() {
        iconLayer.removeAnimation(forKey: Self.spinKey)
        animationInstalled = false
    }

    private func setupLayer() {
        guard let root = self.layer else { return }
        root.masksToBounds = false
        root.actions = caNoActions
        iconLayer.actions = caNoActions
        iconLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        iconLayer.contentsGravity = .center
        root.addSublayer(iconLayer)
    }

    private func currentScale() -> CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private func resolvedCGColor(for c: Color) -> CGColor {
        let ns = NSColor(c)
        var out = ns.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { out = ns.usingColorSpace(.sRGB)?.cgColor ?? ns.cgColor }
        return out
    }

    private func colorsEqual(_ a: CGColor?, _ b: CGColor) -> Bool {
        guard let a, let ca = a.components, let cb = b.components, ca.count == cb.count else { return false }
        return !zip(ca, cb).contains(where: { abs($0 - $1) > 0.001 })
    }

    private func refreshContentsIfNeeded(force: Bool) {
        guard let color = appliedColor, !appliedSymbol.isEmpty, appliedPointSize > 0 else { return }
        let scale = currentScale()
        let resolved = resolvedCGColor(for: color)
        let scaleChanged = abs(scale - appliedScale) > 0.01
        let colorChanged = !colorsEqual(appliedCGColor, resolved)
        guard force || scaleChanged || colorChanged || iconLayer.contents == nil else { return }
        appliedScale = scale
        appliedCGColor = resolved
        layer?.contentsScale = scale
        iconLayer.contentsScale = scale

        let cfg = NSImage.SymbolConfiguration(pointSize: appliedPointSize, weight: appliedWeight)
        guard let sym = NSImage(systemSymbolName: appliedSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else { return }
        let symSize = sym.size
        guard symSize.width > 0, symSize.height > 0 else { return }
        let wPx = max(2, Int((symSize.width * scale).rounded(.up)))
        let hPx = max(2, Int((symSize.height * scale).rounded(.up)))
        guard let ctx = CGContext(
            data: nil, width: wPx, height: hPx, bitsPerComponent: 8, bytesPerRow: 0,
            space: agySRGBColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }
        let canvasW = CGFloat(wPx) / scale
        let canvasH = CGFloat(hPx) / scale
        ctx.scaleBy(x: scale, y: scale)
        let drawRect = CGRect(
            x: (canvasW - symSize.width) * 0.5,
            y: (canvasH - symSize.height) * 0.5,
            width: symSize.width,
            height: symSize.height
        )
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        sym.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        ctx.setBlendMode(.sourceIn)
        ctx.setFillColor(resolved)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))
        guard let cg = ctx.makeImage() else { return }

        caWithoutActions {
            iconLayer.bounds = CGRect(x: 0, y: 0, width: canvasW, height: canvasH)
            iconLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            iconLayer.contents = cg
        }
    }

    private func startAnimationIfNeeded() {
        guard !animationInstalled else { return }
        let anim = CABasicAnimation(keyPath: "transform.rotation.z")
        anim.fromValue = 0.0
        anim.toValue = -Double.pi * 2.0
        anim.duration = 1.0
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .linear)
        anim.isRemovedOnCompletion = false
        iconLayer.add(anim, forKey: Self.spinKey)
        animationInstalled = true
    }
}
