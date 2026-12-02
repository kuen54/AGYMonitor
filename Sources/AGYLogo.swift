import AppKit
import SwiftUI

/// Official Google Antigravity vector mark (viewBox 0 0 113 113, top-down SVG).
/// Standalone so `build.sh` can compile it together with `generate_icon.swift`.
enum AGYLogo {
    enum Command {
        case move(CGFloat, CGFloat)
        case line(CGFloat, CGFloat)
        case curve(CGFloat, CGFloat, c1x: CGFloat, c1y: CGFloat, c2x: CGFloat, c2y: CGFloat)
        case close
    }

    static let viewBoxSize: CGFloat = 113.0
    static let normalizedBox = CGRect(x: 9.8659, y: 10.89, width: 92.0, height: 92.0)

    static let commands: [Command] = [
        .move(89.6992, 93.695),
        .curve(94.9492, 88.445, c1x: 94.3659, c1y: 97.195, c2x: 101.366, c2y: 94.8617),
        .curve(55.8659, 18.445, c1x: 75.6992, c1y: 69.7783, c2x: 79.7825, c2y: 18.445),
        .curve(16.7825, 88.445, c1x: 31.9492, c1y: 18.445, c2x: 36.0325, c2y: 69.7783),
        .curve(22.0325, 93.695, c1x: 9.78251, c1y: 95.445, c2x: 17.3658, c2y: 97.195),
        .curve(55.8659, 59.8617, c1x: 40.1159, c1y: 81.445, c2x: 38.9492, c2y: 59.8617),
        .curve(89.6992, 93.695, c1x: 72.7825, c1y: 59.8617, c2x: 71.6159, c2y: 81.445),
        .close,
    ]

    private static func fitTransform(in rect: CGRect, flipY: Bool) -> ((CGFloat, CGFloat) -> CGPoint)? {
        let box = normalizedBox
        guard box.width > 0, box.height > 0, rect.width > 0, rect.height > 0 else { return nil }
        let scale = min(rect.width / box.width, rect.height / box.height)
        let ox = rect.minX + (rect.width - box.width * scale) * 0.5
        let oy = rect.minY + (rect.height - box.height * scale) * 0.5
        return { x, y in
            CGPoint(
                x: ox + (x - box.minX) * scale,
                y: oy + (flipY ? (box.maxY - y) : (y - box.minY)) * scale
            )
        }
    }

    static func nsBezierPath(transform: (CGFloat, CGFloat) -> NSPoint) -> NSBezierPath {
        let path = NSBezierPath()
        for cmd in commands {
            switch cmd {
            case let .move(x, y): path.move(to: transform(x, y))
            case let .line(x, y): path.line(to: transform(x, y))
            case let .curve(x, y, c1x, c1y, c2x, c2y):
                path.curve(to: transform(x, y), controlPoint1: transform(c1x, c1y), controlPoint2: transform(c2x, c2y))
            case .close: path.close()
            }
        }
        return path
    }

    static func nsBezierPath(in rect: NSRect) -> NSBezierPath {
        guard let pt = fitTransform(in: rect, flipY: true) else { return NSBezierPath() }
        return nsBezierPath { pt($0, $1) }
    }

    static func cgPath(in rect: CGRect, flippedForCoreAnimation: Bool = false) -> CGPath {
        guard let pt = fitTransform(in: rect, flipY: flippedForCoreAnimation) else { return CGMutablePath() }
        return buildCGPath(transform: pt)
    }

    private static func buildCGPath(transform pt: (CGFloat, CGFloat) -> CGPoint) -> CGPath {
        let path = CGMutablePath()
        for cmd in commands {
            switch cmd {
            case let .move(x, y): path.move(to: pt(x, y))
            case let .line(x, y): path.addLine(to: pt(x, y))
            case let .curve(x, y, c1x, c1y, c2x, c2y):
                path.addCurve(to: pt(x, y), control1: pt(c1x, c1y), control2: pt(c2x, c2y))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func swiftUIPath(scale s: CGFloat) -> SwiftUI.Path {
        SwiftUI.Path(buildCGPath { CGPoint(x: $0 * s, y: $1 * s) })
    }

    static func swiftUIPath(in rect: CGRect) -> SwiftUI.Path {
        SwiftUI.Path(cgPath(in: rect, flippedForCoreAnimation: false))
    }
}
