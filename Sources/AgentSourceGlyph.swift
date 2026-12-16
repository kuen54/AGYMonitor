import AppKit
import CoreGraphics
import SwiftUI

/// Pure-vector brand glyph geometry for all supported coding-agent harnesses.
///
/// Design invariants:
/// - `.antigravity` delegates directly to `AGYLogo.cgPath(in:flippedForCoreAnimation:)`
///   (`normalizedBox`, not the full 113pt viewBox) with subtle optical inset parity so its
///   solid arch matches the visual ink weight of its open-geometry siblings.
/// - `.codex` and `.claudeCode` are custom geometric vector marks tuned specifically for
///   12–14pt Retina legibility (≥2.0 physical px stroke/ray width and ≥2.0 physical px inner
///   apertures/channels at 12pt @2x; ≥1.0 px at 12pt @1x; 11pt placements are paired with
///   adjacent source labels) rather than downscaled high-detail marketing SVGs.
/// - All glyphs emit clean solid compound paths whose winding is consistent across both
///   non-zero (`.winding`) and `.evenOdd` fill rules, in both top-down (`SwiftUI`, flipped
///   `NSView`) and bottom-up (`CGContext`, CoreAnimation) coordinate spaces.
enum AgentSourceGlyph {
    /// Optical inset fraction applied to `AGYLogo.normalizedBox` so the dense solid arch
    /// balances visually next to open-aperture `.codex` and radial `.claudeCode` glyphs
    /// (`AGYLogo.normalizedBox` already includes ~8% built-in vertical margin).
    private static let antigravityOpticalInsetRatio: CGFloat = 0.015

    /// Explicit fill rule for every glyph (non-zero winding; outer and hole subpaths carry
    /// opposite orientation so `.winding` and `.evenOdd` agree identically).
    static func fillRule(for source: AgentSource) -> CGPathFillRule {
        switch source {
        case .antigravity, .codex, .claudeCode:
            return .winding
        }
    }

    /// Validates `rect` (finite origin, positive finite size, finite non-collapsed center & bounds)
    /// and returns the largest centered square inside it, or `nil` for invalid/degenerate rects.
    private static func validatedSquare(in rect: CGRect) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.width > 0, rect.size.height > 0,
              rect.maxX.isFinite, rect.maxY.isFinite,
              rect.maxX > rect.minX, rect.maxY > rect.minY else {
            return nil
        }
        let side = min(rect.size.width, rect.size.height)
        let midX = rect.midX
        let midY = rect.midY
        let half = side * 0.5
        let x = midX - half
        let y = midY - half
        let maxX = x + side
        let maxY = y + side
        guard side.isFinite, side > 0,
              midX.isFinite, midY.isFinite,
              half.isFinite, half > 0,
              x.isFinite, y.isFinite,
              maxX.isFinite, maxY.isFinite,
              maxX > x, maxY > y else {
            return nil
        }
        return CGRect(x: x, y: y, width: side, height: side)
    }

    /// Unified `CGPath` fitted inside `rect` (centered square optical box).
    /// Pass `flippedForCoreAnimation: false` for SwiftUI / flipped `NSView` (`+y` down),
    /// and `flippedForCoreAnimation: true` for standard bottom-up `CGContext` / `CALayer` (`+y` up).
    /// Returns an empty path if `rect` has non-finite coordinates/dimensions or non-positive size.
    static func cgPath(
        for source: AgentSource,
        in rect: CGRect,
        flippedForCoreAnimation: Bool = false
    ) -> CGPath {
        guard let square = validatedSquare(in: rect) else { return CGMutablePath() }
        let side = square.width

        switch source {
        case .antigravity:
            let inset = side * antigravityOpticalInsetRatio
            let insetRect = square.insetBy(dx: inset, dy: inset)
            guard insetRect.origin.x.isFinite, insetRect.origin.y.isFinite,
                  insetRect.size.width.isFinite, insetRect.size.height.isFinite,
                  insetRect.size.width > 0, insetRect.size.height > 0 else {
                return CGMutablePath()
            }
            return AGYLogo.cgPath(
                in: insetRect,
                flippedForCoreAnimation: flippedForCoreAnimation
            )

        case .codex:
            return transformUnitPath(codexUnitPath, into: square, flippedForCoreAnimation: flippedForCoreAnimation)

        case .claudeCode:
            return transformUnitPath(claudeCodeUnitPath, into: square, flippedForCoreAnimation: flippedForCoreAnimation)
        }
    }

    /// Unified `SwiftUI.Path` fitted inside `rect` (`+y` down).
    static func swiftUIPath(for source: AgentSource, in rect: CGRect) -> SwiftUI.Path {
        SwiftUI.Path(cgPath(for: source, in: rect, flippedForCoreAnimation: false))
    }

    /// Draws the glyph directly into a CoreGraphics context (`CGContext`) while isolating
    /// and preserving any pre-existing caller path on `context`.
    static func draw(
        source: AgentSource,
        in context: CGContext,
        rect: CGRect,
        color: CGColor,
        flippedForCoreAnimation: Bool = false
    ) {
        let path = cgPath(for: source, in: rect, flippedForCoreAnimation: flippedForCoreAnimation)
        guard !path.isEmpty else { return }
        let savedPath = context.path
        context.saveGState()
        context.beginPath()
        context.addPath(path)
        context.setFillColor(color)
        context.fillPath(using: fillRule(for: source))
        context.restoreGState()
        if let savedPath {
            context.addPath(savedPath)
        }
    }

    /// Draws the glyph directly into a SwiftUI `Canvas` `GraphicsContext`.
    static func draw(
        source: AgentSource,
        in context: inout GraphicsContext,
        rect: CGRect,
        color: Color
    ) {
        let path = swiftUIPath(for: source, in: rect)
        guard !path.isEmpty else { return }
        let eoFill = (fillRule(for: source) == .evenOdd)
        context.fill(path, with: .color(color), style: FillStyle(eoFill: eoFill, antialiased: true))
    }

    // MARK: - Unit-Space Transform Helper

    /// Maps unit-space `[-1, 1] × [-1, 1]` (`+y` up in math space) into `square`.
    /// When `flippedForCoreAnimation == false` (`+y` down for SwiftUI), y is negated so
    /// math `+y` (up) maps to screen top (`minY`); when `true` (bottom-up `CGContext`),
    /// math `+y` maps directly to `maxY`.
    private static func transformUnitPath(
        _ unitPath: CGPath,
        into square: CGRect,
        flippedForCoreAnimation: Bool
    ) -> CGPath {
        let half = square.width * 0.5
        guard half.isFinite, half > 0, square.midX.isFinite, square.midY.isFinite else {
            return CGMutablePath()
        }
        var transform = CGAffineTransform(translationX: square.midX, y: square.midY)
            .scaledBy(x: half, y: flippedForCoreAnimation ? half : -half)
        guard let transformed = unitPath.copy(using: &transform) else {
            return CGMutablePath()
        }
        return transformed
    }

    // MARK: - Cached Unit-Space Vector Geometry (`[-1, 1] × [-1, 1]`, `+y` up)

    /// The six ribbons share edges at their crossings. Trace the union once, then
    /// trace each exposed channel in reverse so winding and even-odd fills agree.
    private static let codexUnitPath: CGPath = {
        // Design in a centered 24 px box (12 pt at 2x), then normalize to unit space.
        let step = CGFloat.pi / 3
        let root3 = sqrt(CGFloat(3))
        let width: CGFloat = 2.01
        let apothem: CGFloat = 2.20
        let inner = apothem + width
        let outer = inner + 2.40
        let edge = outer + width
        let radius: CGFloat = 6.3
        let cap = CGPoint(x: radius - edge, y: 10.7 - radius)
        let path = CGMutablePath()

        // CCW outline between successive intersections of the rotated caps.
        let axis = atan2(cap.y, cap.x)
        let span = 2 * step - acos(hypot(cap.x, cap.y) / (2 * radius))
        for k in 0..<6 {
            let angle = CGFloat(k) * step
            let center = cap.applying(CGAffineTransform(rotationAngle: angle))
            // Bound the cubic control points as well as the actual curve.
            let middle = axis + angle
            for i in -2..<2 {
                path.addArc(center: center, radius: radius,
                            startAngle: middle + CGFloat(i) * span / 2,
                            endAngle: middle + CGFloat(i + 1) * span / 2, clockwise: false)
            }
        }
        path.closeSubpath()

        // CW hexagonal aperture, with a vertical pair of sides.
        for k in 0..<6 {
            let vertex = CGPoint(x: apothem, y: apothem / root3)
                .applying(CGAffineTransform(rotationAngle: -CGFloat(k) * step))
            if k == 0 { path.move(to: vertex) } else { path.addLine(to: vertex) }
        }
        path.closeSubpath()

        // A channel follows the inside of its cap until it meets the next
        // ribbon's tangent (-x + √3 y = 2 edge). Its long straight return
        // crosses behind the adjacent loop, continuing alongside the hexagon.
        let channel = CGMutablePath()
        let r = radius - width
        let distance = edge - (root3 * cap.y - cap.x) / 2
        let end = 2 * step - acos(distance / r)
        channel.move(to: CGPoint(x: -outer, y: (outer - 2 * apothem) / root3))
        channel.addArc(center: cap, radius: r, startAngle: .pi, endAngle: end, clockwise: true)
        let lower = CGPoint(x: -inner, y: (inner - 2 * apothem) / root3)
        channel.addArc(tangent1End: CGPoint(x: -inner, y: (2 * edge - inner) / root3),
                       tangent2End: lower, radius: width / 2)
        channel.addLine(to: lower)
        channel.closeSubpath()
        for k in 0..<6 {
            path.addPath(channel, transform: CGAffineTransform(rotationAngle: CGFloat(k) * step))
        }
        let normalized = CGMutablePath()
        normalized.addPath(path, transform: CGAffineTransform(scaleX: 1 / 12, y: 1 / 12))
        return normalized
    }()

    /// Geometric radial spark/asterisk mark for Claude Code tuned for 12–14pt legibility.
    ///
    /// Construction:
    /// - 8 softly tapered rounded-tip rays radiating from a compact core, rotated off the
    ///   cardinal axes with subtle alternating length cadence so it reads unmistakably as a
    ///   radial spark rather than a status dot, 45° diamond, or compass star.
    /// - Built as a single continuous closed non-self-intersecting contour: narrowest short-ray
    ///   quadratic waist is ~2.14 physical px and narrowest inter-ray channel is ~2.27 physical px
    ///   at 12pt @2x (both cleanly ≥2.0 px).
    private static let claudeCodeUnitPath: CGPath = {
        struct RaySpec {
            let angleDeg: CGFloat
            let length: CGFloat
            let tipHalfWidth: CGFloat
        }

        // 8 collinear-paired rays rotated 15° off-axis with alternating lengths and gently
        // flared rounded tips — reads cleanly at 12–14pt (and at 11pt paired with text)
        // without asterisk/compass stiffness.
        let rays: [RaySpec] = [
            RaySpec(angleDeg:  15.0, length: 0.95, tipHalfWidth: 0.100),
            RaySpec(angleDeg:  60.0, length: 0.82, tipHalfWidth: 0.094),
            RaySpec(angleDeg: 105.0, length: 0.95, tipHalfWidth: 0.100),
            RaySpec(angleDeg: 150.0, length: 0.82, tipHalfWidth: 0.094),
            RaySpec(angleDeg: 195.0, length: 0.95, tipHalfWidth: 0.100),
            RaySpec(angleDeg: 240.0, length: 0.82, tipHalfWidth: 0.094),
            RaySpec(angleDeg: 285.0, length: 0.95, tipHalfWidth: 0.100),
            RaySpec(angleDeg: 330.0, length: 0.82, tipHalfWidth: 0.094),
        ]

        let rootHalfWidth: CGFloat = 0.084
        let valleyRadius: CGFloat = 0.250
        let count = rays.count

        func degToRad(_ deg: CGFloat) -> CGFloat { deg * .pi / 180.0 }

        func valleyAngle(between i: Int, and j: Int) -> CGFloat {
            let a = rays[i].angleDeg
            var b = rays[j].angleDeg
            if b < a { b += 360.0 }
            return degToRad((a + b) * 0.5)
        }

        func valleyPoint(between i: Int, and j: Int) -> CGPoint {
            let ang = valleyAngle(between: i, and: j)
            return CGPoint(x: valleyRadius * cos(ang), y: valleyRadius * sin(ang))
        }

        let path = CGMutablePath()
        let initialValley = valleyPoint(between: count - 1, and: 0)
        path.move(to: initialValley)

        for i in 0..<count {
            let spec = rays[i]
            let theta = degToRad(spec.angleDeg)
            let ux = cos(theta), uy = sin(theta)       // outward unit axis of ray
            let nx = -uy, ny = ux                      // left-hand (+90° CCW) unit normal
            let tipCapR = spec.tipHalfWidth
            let tipCenterDist = spec.length - tipCapR
            let tipCenter = CGPoint(x: ux * tipCenterDist, y: uy * tipCenterDist)

            // Right flank (-normal) shoulder at start of rounded tip cap, and left flank (+normal) shoulder.
            let rightShoulder = CGPoint(
                x: tipCenter.x - nx * tipCapR,
                y: tipCenter.y - ny * tipCapR
            )
            let rightRootCtrl = CGPoint(
                x: ux * (valleyRadius + 0.14) - nx * rootHalfWidth,
                y: uy * (valleyRadius + 0.14) - ny * rootHalfWidth
            )
            let leftRootCtrl = CGPoint(
                x: ux * (valleyRadius + 0.14) + nx * rootHalfWidth,
                y: uy * (valleyRadius + 0.14) + ny * rootHalfWidth
            )
            let nextValley = valleyPoint(between: i, and: (i + 1) % count)

            // Curve gently from previous valley out to the right tip shoulder.
            path.addQuadCurve(to: rightShoulder, control: rightRootCtrl)

            // Rounded semicircular cap around the ray tip (CCW from theta - 90° to theta + 90°).
            path.addArc(
                center: tipCenter,
                radius: tipCapR,
                startAngle: theta - .pi * 0.5,
                endAngle: theta + .pi * 0.5,
                clockwise: false
            )

            // Curve gently from the left tip shoulder back into the next valley.
            path.addQuadCurve(to: nextValley, control: leftRootCtrl)
        }

        path.closeSubpath()
        return path.copy() ?? path
    }()
}

/// Reusable SwiftUI `Shape` backed by `AgentSourceGlyph`.
struct AgentSourceGlyphShape: Shape {
    let source: AgentSource

    func path(in rect: CGRect) -> SwiftUI.Path {
        AgentSourceGlyph.swiftUIPath(for: source, in: rect)
    }
}
