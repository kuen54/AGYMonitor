import SwiftUI

@main
enum AgentSourceStyleTests {
    static func raster(_ path: CGPath, size: Int, rule: CGPathFillRule) -> [UInt8] {
        var pixels = Array(repeating: UInt8(0), count: size * size)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                    bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
            context.setFillColor(gray: 1, alpha: 1)
            context.addPath(path)
            context.fillPath(using: rule)
        }
        return pixels
    }

    static func checkGlyphs() {
        let unit = CGRect(x: -1, y: -1, width: 2, height: 2)
        for source in AgentSource.allCases {
            for flipped in [false, true] {
                for rect in [unit, unit.insetBy(dx: -2, dy: 0), unit.insetBy(dx: 0, dy: -2)] {
                    let path = AgentSourceGlyph.cgPath(for: source, in: rect, flippedForCoreAnimation: flipped)
                    let bounds = path.boundingBoxOfPath
                    precondition(!path.isEmpty && !bounds.isEmpty && unit.contains(bounds), "\(source) \(bounds)")
                    precondition(unit.contains(path.boundingBox))
                    precondition(bounds.width > 1.5 && bounds.height > 1.5, "\(source) \(bounds)")
                }
            }
            precondition(AgentSourceGlyph.cgPath(for: source, in: .zero).isEmpty)
            precondition(AgentSourceGlyph.cgPath(for: source, in: .infinite).isEmpty)
            for size in [11, 12, 13, 14, 22, 24, 26, 28, 128] {
                let rect = CGRect(x: 0, y: 0, width: size, height: size)
                let down = AgentSourceGlyph.cgPath(for: source, in: rect)
                let up = AgentSourceGlyph.cgPath(for: source, in: rect, flippedForCoreAnimation: true)
                var mirror = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(size))
                let pixels = raster(down, size: size, rule: .winding)
                precondition(pixels.contains { $0 > 128 })
                precondition(pixels == raster(down, size: size, rule: .evenOdd))
                precondition(raster(up, size: size, rule: .winding) == raster(up, size: size, rule: .evenOdd))
                precondition(pixels == raster(up.copy(using: &mirror)!, size: size, rule: .winding))
                if source == .codex && size == 24 {
                    // A 4px clear center and six open channels separated by solid ribbons.
                    for x in 10...13 { precondition(pixels[12 * size + x] == 0) }
                    for k in 0..<6 {
                        let rotation = CGAffineTransform(rotationAngle: CGFloat(k) * .pi / 3)
                        func sample(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
                            let p = CGPoint(x: x, y: y).applying(rotation)
                            return pixels[Int(12 + p.y) * size + Int(12 + p.x)]
                        }
                        precondition(sample(-5.4, 3) < 32)
                        precondition(sample(-3.2, 3) > 223)
                    }
                }
            }
        }
    }

    static func checkPalettes() {
        for preset in TelemetryThemePreset.allCases {
            for (scheme, notch) in [(ColorScheme.light, false), (.dark, false), (.dark, true)] {
                let theme = AGYTheme(preset: preset, colorScheme: scheme, isNotch: notch)
                let signals = [theme.signalRed, theme.signalAmber, theme.signalGreen]
                let tracks = AgentSource.allCases.map { theme.replayHarnessAccent(for: $0) }
                precondition(Set(tracks).count == 3 && Set(tracks).isDisjoint(with: signals))
                precondition(theme.replayHarnessAccent(for: .antigravity) == theme.accent)
                if preset != .google {
                    precondition(theme.replayHarnessAccent(for: .codex) == theme.accentSecondary)
                }
                let colors = ExternalModelBucket.allCases.filter { $0 != .externalOther }
                    .map { theme.bucketColor(id: $0.rawValue) }
                precondition(Set(colors).count == colors.count)
                let astra = ExternalModelBucket.gptAstra.rawValue
                let fable = ExternalModelBucket.claudeFable.rawValue
                let opus = ExternalModelBucket.claudeOpus.rawValue
                if preset != .google {
                    let dark = scheme == .dark
                    precondition(theme.bucketColor(id: fable) == theme.inkPrimary.opacity(dark ? 0.74 : 0.68))
                    precondition(theme.bucketColor(id: opus) == theme.inkPrimary.opacity(dark ? 0.56 : 0.52))
                }
                precondition(theme.bucketColor(id: astra, sources: [.codex]) == theme.accentSecondary)
                precondition(theme.bucketColor(id: astra, singleSourceMode: true) == theme.accent)
                let codex = theme.forUsageFilter(.codex, hasFable: false)
                let claude = theme.forUsageFilter(.claudeCode, hasFable: true)
                let opusOnly = theme.forUsageFilter(.claudeCode, hasFable: false)
                precondition(codex.cacheKey != theme.cacheKey && claude.cacheKey != opusOnly.cacheKey)
                precondition(codex.bucketColor(id: astra) == theme.accent)
                precondition(claude.bucketColor(id: fable) == theme.accent)
                precondition(claude.bucketColor(id: opus) == theme.accentSecondary)
                precondition(opusOnly.bucketColor(id: opus) == theme.accent)
                precondition(opusOnly.bucketColor(id: fable) == theme.accentSecondary)
                precondition(theme.bucketColor(id: fable, singleSourceMode: true) == theme.accent)
                precondition(theme.bucketColor(id: opus, singleSourceMode: true) == theme.accentSecondary)
                let buckets: [ExternalModelBucket] = [.claudeFable, .claudeOpus, .claudeSonnet, .claudeHaiku]
                for (palette, direct) in [(claude, false), (opusOnly, false), (theme, true)] {
                    let swatches = buckets.map { palette.bucketColor(id: $0.rawValue, singleSourceMode: direct) }
                    precondition(Set(swatches).count == buckets.count, "\(preset) \(scheme) notch=\(notch) \(palette.cacheKey)")
                }
            }
        }
    }

    static func main() {
        checkGlyphs()
        checkPalettes()
    }
}
