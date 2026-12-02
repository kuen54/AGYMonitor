import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders annual Marching-Squares blueprint wallpapers, prunes old images, and applies them across spaces.
enum WallpaperGenerator {
    private static let maxLongEdge: CGFloat = 3456, maxShortEdge: CGFloat = 2234
    private static let maxRetainedFiles = 5

    static func wallpaperDirectoryURL(home: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: (AGYLocator.appSupportDir(home: home) as NSString).appendingPathComponent("wallpapers"), isDirectory: true)
    }

    static func fileExists(atPath path: String) -> Bool {
        let t = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && AppFS.stat(t) != nil
    }

    static func capturePreviousWallpaperPathIfNeeded(existingSavedPath: String?, home: String = NSHomeDirectory()) -> String? {
        let dirPath = wallpaperDirectoryURL(home: home).standardizedFileURL.path
        if let saved = existingSavedPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty, !BlueprintWallpaperPath.isManagedPath(saved, directoryPath: dirPath), fileExists(atPath: saved) { return saved }
        guard let screen = NSScreen.main ?? NSScreen.screens.first,
              let url = NSWorkspace.shared.desktopImageURL(for: screen),
              !BlueprintWallpaperPath.isManagedPath(url.standardizedFileURL.path, directoryPath: dirPath),
              fileExists(atPath: url.path) else { return nil }
        return url.path
    }

    static func targetPixelSize(maxPixelWidth: Int = 3456) -> (width: Int, height: Int) {
        let id = CGMainDisplayID(), mode = CGDisplayCopyDisplayMode(id)
        let pw = (mode?.pixelWidth ?? 0) > 0 ? mode!.pixelWidth : CGDisplayPixelsWide(id)
        let ph = (mode?.pixelHeight ?? 0) > 0 ? mode!.pixelHeight : CGDisplayPixelsHigh(id)
        let w0 = max(1280, pw > 0 ? CGFloat(pw) : 3024), h0 = max(720, ph > 0 ? CGFloat(ph) : 1964)
        let longCap = CGFloat(max(1280, min(maxPixelWidth, Int(maxLongEdge))))
        let f = min(1.0, min(longCap / max(w0, h0), min(maxShortEdge, longCap) / min(w0, h0)))
        return (max(1280, Int(min(max(1280, (w0 * f).rounded()), maxLongEdge)) & ~1),
                max(720, Int(min(max(720, (h0 * f).rounded()), maxShortEdge)) & ~1))
    }

    static func renderBlueprintPNG(
        days: [String: Int], year: Int, style: BlueprintWallpaperStyle,
        dateKey: String, maxPixelWidth: Int = 3456, home: String = NSHomeDirectory()
    ) -> URL? {
        let (width, height) = targetPixelSize(maxPixelWidth: maxPixelWidth)
        let prefix = String(format: "%04d-", year), trimmed = dateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = trimmed.isEmpty ? AppDate.dayKey(Date()) : trimmed
        let totalSecs = days.reduce(0) { $1.key.hasPrefix(prefix) ? $0 + max(0, $1.value) : $0 }
        let hrs = (Double(totalSecs) / 3600.0).rounded()
        let totalHours = hrs.isFinite ? Int(min(max(0.0, hrs), Double(Int.max / 2))) : 0

        let field = InstrumentMath.buildYearContourField(days: days, year: year, levelCount: 12, cutoffDayKey: effectiveKey.hasPrefix(prefix) ? effectiveKey : nil)
        guard let cg = renderWallpaperCGImage(width: width, height: height, field: field, year: year, dayOfYear: dayOfYear(for: effectiveKey), totalHours: totalHours, style: style) else { return nil }

        let pngData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(pngData as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }

        let dirURL = wallpaperDirectoryURL(home: home)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let msRaw = (Date().timeIntervalSince1970 * 1000.0).rounded()
        let ms: Int64 = msRaw.isFinite ? Int64(min(max(0.0, msRaw), Double(Int64.max / 2))) : 0
        let fileURL = dirURL.appendingPathComponent("agy-blueprint-\(effectiveKey)-\(style.rawValue)-\(ms)-\(UUID().uuidString.prefix(8).lowercased()).png")
        guard (try? (pngData as Data).write(to: fileURL, options: .atomic)) != nil else { return nil }
        pruneOldWallpapers(in: dirURL, keepingURL: fileURL)
        return fileURL
    }

    @discardableResult
    static func applyDesktopImage(at url: URL) -> Bool {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }
        let opts: [NSWorkspace.DesktopImageOptionKey: Any] = [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, .allowClipping: true]
        return screens.reduce(false) { ((try? NSWorkspace.shared.setDesktopImageURL(url, for: $1, options: opts)) != nil) || $0 }
    }

    private static func dayOfYear(for dateKey: String) -> Int {
        let p = dateKey.split(separator: "-")
        if p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]),
           let date = AppDate.gregorian.date(from: DateComponents(year: y, month: m, day: d)),
           let ord = AppDate.gregorian.ordinality(of: .day, in: .year, for: date) { return ord }
        return AppDate.gregorian.ordinality(of: .day, in: .year, for: Date()) ?? 1
    }

    private static func pruneOldWallpapers(in dirURL: URL, keepingURL: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        let dirPath = dirURL.standardizedFileURL.path
        let managed = items.filter { BlueprintWallpaperPath.isManagedPath($0.standardizedFileURL.path, directoryPath: dirPath) && $0.pathExtension.lowercased() == "png" }
            .map { ($0, AppFS.stat($0.path)?.mtime ?? 0) }
        guard managed.count > maxRetainedFiles else { return }
        let keepPath = keepingURL.standardizedFileURL.path
        var kept = 0
        for (url, _) in managed.sorted(by: { $0.1 > $1.1 }) {
            if url.standardizedFileURL.path == keepPath || kept < maxRetainedFiles { kept += 1 } else { try? fm.removeItem(at: url) }
        }
    }

    // MARK: - CoreGraphics Architectural Renderer

    private typealias RGB = (r: CGFloat, g: CGFloat, b: CGFloat)
    private static func hex(_ v: Int) -> RGB { (CGFloat((v >> 16) & 0xFF) / 255.0, CGFloat((v >> 8) & 0xFF) / 255.0, CGFloat(v & 0xFF) / 255.0) }
    private static func cgColor(_ cs: CGColorSpace, _ rgb: RGB, _ a: CGFloat) -> CGColor { CGColor(colorSpace: cs, components: [rgb.r, rgb.g, rgb.b, a])! }

    private static func agyLogoCGPath(in rect: CGRect) -> CGPath {
        let box = AGYLogo.normalizedBox
        guard box.width > 0, box.height > 0, rect.width > 0, rect.height > 0 else { return CGMutablePath() }
        let s = min(rect.width / box.width, rect.height / box.height)
        let ox = rect.minX + (rect.width - box.width * s) * 0.5, oy = rect.minY + (rect.height - box.height * s) * 0.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + (x - box.minX) * s, y: oy + (box.maxY - y) * s) }
        let path = CGMutablePath()
        for cmd in AGYLogo.commands {
            switch cmd {
            case let .move(x, y): path.move(to: pt(x, y))
            case let .line(x, y): path.addLine(to: pt(x, y))
            case let .curve(x, y, c1x, c1y, c2x, c2y): path.addCurve(to: pt(x, y), control1: pt(c1x, c1y), control2: pt(c2x, c2y))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    private static func renderWallpaperCGImage(
        width: Int, height: Int, field: ContourFieldResult,
        year: Int, dayOfYear: Int, totalHours: Int, style: BlueprintWallpaperStyle
    ) -> CGImage? {
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        let w = CGFloat(width), h = CGFloat(height), scale = w / 2560.0, dark = (style == .darkMonolith)
        let ink: RGB = dark ? (1, 1, 1) : (0.08, 0.09, 0.12), low = hex(dark ? 0x8AA4D6 : 0x4B5E88), peak = hex(dark ? 0x5381FF : 0x2446FF)
        let bg = cgColor(cs, hex(dark ? 0x080A0E : 0xF3F2EE), 1)
        let vignette = cgColor(cs, hex(dark ? 0x040508 : 0xE8E6E0), dark ? 0.85 : 0.65)
        let crosshair = cgColor(cs, low, dark ? 0.14 : 0.18)

        func withGState(_ body: () -> Void) {
            ctx.saveGState()
            body()
            ctx.restoreGState()
        }
        func addLine(_ a: CGPoint, _ b: CGPoint) {
            ctx.move(to: a)
            ctx.addLine(to: b)
        }
        func stroke(_ color: CGColor, width lw: CGFloat, _ draw: () -> Void) {
            ctx.setStrokeColor(color)
            ctx.setLineWidth(lw)
            draw()
            ctx.strokePath()
        }

        // 1. Archival canvas + radial vignette
        ctx.setFillColor(bg)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        if let grad = CGGradient(colorsSpace: cs, colors: [bg, vignette] as CFArray, locations: [0.35, 1.0]) {
            let c = CGPoint(x: w * 0.5, y: h * 0.52)
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: min(w, h) * 0.18, endCenter: c, endRadius: max(w, h) * 0.78, options: [.drawsAfterEndLocation])
        }

        // 2. Drafting grid & crosshairs
        let majorStep = max(16.0, (128.0 * scale).rounded())
        let originX = w.truncatingRemainder(dividingBy: majorStep) * 0.5, originY = h.truncatingRemainder(dividingBy: majorStep) * 0.5
        withGState {
            for (step, alpha) in [(majorStep * 0.25, dark ? 0.028 : 0.032), (majorStep, dark ? 0.055 : 0.062)] {
                stroke(cgColor(cs, ink, alpha), width: max(1.0, scale)) {
                    for x in stride(from: originX, to: w, by: step) { addLine(CGPoint(x: x, y: 0), CGPoint(x: x, y: h)) }
                    for y in stride(from: originY, to: h, by: step) { addLine(CGPoint(x: 0, y: y), CGPoint(x: w, y: y)) }
                }
            }
            let arm = 4.5 * scale
            stroke(crosshair, width: max(1.0, 1.15 * scale)) {
                for gx in stride(from: originX, to: w, by: majorStep) {
                    for gy in stride(from: originY, to: h, by: majorStep) {
                        addLine(CGPoint(x: gx - arm, y: gy), CGPoint(x: gx + arm, y: gy))
                        addLine(CGPoint(x: gx, y: gy - arm), CGPoint(x: gx, y: gy + arm))
                    }
                }
            }
        }

        // 3. Topographic plate, meridians & corner brackets
        let plate = CGRect(x: w * 0.13, y: h * 0.295, width: w * 0.74, height: h * 0.44)
        withGState {
            stroke(cgColor(cs, ink, dark ? 0.095 : 0.12), width: max(1.0, scale)) {
                ctx.addRect(plate)
                for col in TimeLogic.monthLabelColumns(year: year).map(\.col) where col > 0 {
                    let mx = plate.minX + plate.width * CGFloat(col) / 53.0
                    addLine(CGPoint(x: mx, y: plate.minY), CGPoint(x: mx, y: plate.maxY))
                }
            }
            let bArm = 14.0 * scale
            stroke(crosshair, width: max(1.2, 1.4 * scale)) {
                for (pt, sx, sy) in [
                    (CGPoint(x: plate.minX, y: plate.minY), CGFloat(1), CGFloat(1)), (CGPoint(x: plate.maxX, y: plate.minY), -1, 1),
                    (CGPoint(x: plate.minX, y: plate.maxY), 1, -1), (CGPoint(x: plate.maxX, y: plate.maxY), -1, -1),
                ] {
                    ctx.move(to: CGPoint(x: pt.x, y: pt.y + sy * bArm))
                    ctx.addLine(to: pt)
                    ctx.addLine(to: CGPoint(x: pt.x + sx * bArm, y: pt.y))
                }
            }
        }

        // 4. Marching Squares contours & peak rings
        let padY = plate.height * 0.08, innerH = max(40, plate.height - padY * 2)
        let cutoffX = field.cutoffNormX.map { plate.minX + CGFloat($0) * plate.width } ?? plate.maxX
        func mapPt(_ p: Point2D) -> CGPoint { CGPoint(x: plate.minX + CGFloat(p.x) * plate.width, y: plate.maxY - padY - CGFloat(p.y) * innerH) }
        func strokeContour(_ path: CGPath, _ rgb: RGB, _ alpha: CGFloat, _ lw: CGFloat, round: Bool = false) {
            withGState {
                if round { ctx.setLineCap(.round) }
                stroke(cgColor(cs, rgb, alpha), width: lw * scale) { ctx.addPath(path) }
            }
        }

        if !field.levels.isEmpty {
            withGState {
                ctx.clip(to: CGRect(x: plate.minX, y: plate.minY, width: max(0, cutoffX - plate.minX), height: plate.height))
                let total = field.levels.count, summitSegs = field.levels[min(total - 1, max(0, (total * 7) / 12))].segments
                if !summitSegs.isEmpty {
                    ctx.setFillColor(cgColor(cs, peak, dark ? 0.22 : 0.16))
                    let dot = max(1.4, 2.0 * scale)
                    for (i, seg) in summitSegs.enumerated() where i % 2 == 0 {
                        let a = mapPt(seg.a), b = mapPt(seg.b)
                        ctx.fill(CGRect(x: (a.x + b.x - dot) * 0.5, y: (a.y + b.y - dot) * 0.5, width: dot, height: dot))
                    }
                }
                for lvl in field.levels where !lvl.segments.isEmpty {
                    let path = CGMutablePath()
                    for seg in lvl.segments {
                        path.move(to: mapPt(seg.a))
                        path.addLine(to: mapPt(seg.b))
                    }
                    let norm = total > 1 ? CGFloat(lvl.level) / CGFloat(total - 1) : 1.0
                    if lvl.level == total - 1 {
                        if dark { strokeContour(path, peak, 0.22, 8.0, round: true) }
                        strokeContour(path, peak, dark ? 0.92 : 0.85, 2.2)
                    } else if lvl.level == total - 2 && total >= 2 {
                        if dark { strokeContour(path, peak, 0.12, 5.0) }
                        strokeContour(path, peak, dark ? 0.62 : 0.56, 1.65)
                    } else if norm >= 0.55 {
                        let t = (norm - 0.55) / 0.45
                        strokeContour(path, peak, (dark ? 0.18 : 0.16) + t * (dark ? 0.28 : 0.24), 1.15 + t * 0.35)
                    } else {
                        let t = norm / 0.55
                        strokeContour(path, low, (dark ? 0.09 : 0.08) + t * 0.16, 0.95 + t * 0.28)
                    }
                }
                for (idx, p) in field.peaks.enumerated() {
                    let pt = mapPt(Point2D(x: p.x, y: p.y)), r = (idx == 0 ? 7.5 : 5.5) * scale, dr = 1.8 * scale
                    let col = cgColor(cs, peak, idx == 0 ? 0.78 : 0.46)
                    stroke(col, width: 1.3 * scale) { ctx.addEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)) }
                    ctx.setFillColor(col)
                    ctx.fillEllipse(in: CGRect(x: pt.x - dr, y: pt.y - dr, width: dr * 2, height: dr * 2))
                }
            }
        }

        // 5. NOW datum & future hatch
        if field.cutoffNormX != nil && cutoffX < plate.maxX - 2.0 {
            let fut = CGRect(x: cutoffX, y: plate.minY, width: plate.maxX - cutoffX, height: plate.height)
            withGState {
                ctx.clip(to: fut)
                stroke(cgColor(cs, ink, 0.055), width: max(1.0, scale)) {
                    for hx in stride(from: fut.minX - fut.height, to: fut.maxX, by: max(4.0, 16.0 * scale)) {
                        addLine(CGPoint(x: hx, y: fut.minY), CGPoint(x: hx + fut.height, y: fut.maxY))
                    }
                }
            }
            withGState {
                ctx.setLineDash(phase: 0, lengths: [6.0 * scale, 5.0 * scale])
                stroke(cgColor(cs, low, dark ? 0.34 : 0.36), width: max(1.1, 1.25 * scale)) {
                    addLine(CGPoint(x: cutoffX, y: plate.minY), CGPoint(x: cutoffX, y: plate.maxY))
                }
            }
        }

        // 6. Archival bottom-right stamp & AGY logo
        let stamp = String(format: "AGY // %04d TOPOGRAPHY · DAY %03d · %d HRS", year, dayOfYear, totalHours)
        let fontSize = max(12.0, 14.5 * scale)
        let font = CTFontCreateUIFontForLanguage(.userFixedPitch, fontSize, nil) ?? CTFontCreateWithName("Menlo-Regular" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: cgColor(cs, dark ? (0.92, 0.94, 0.98) : (0.09, 0.10, 0.13), 0.56),
            kCTKernAttributeName: NSNumber(value: Double(1.6 * scale)),
        ]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(kCFAllocatorDefault, stamp as CFString, attrs as CFDictionary)!)
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let textW = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
        let marginR = 72.0 * scale, marginB = 92.0 * scale, textX = w - marginR - textW

        withGState {
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: textX, y: marginB + desc)
            CTLineDraw(line, ctx)
            let logoSize = fontSize * 1.15
            let logoRect = CGRect(x: textX - logoSize - 10.0 * scale, y: marginB + (asc + desc - logoSize) * 0.5, width: logoSize, height: logoSize)
            ctx.setFillColor(cgColor(cs, peak, dark ? 0.72 : 0.68))
            ctx.addPath(agyLogoCGPath(in: logoRect))
            ctx.fillPath()
            stroke(cgColor(cs, dark ? (0.58, 0.63, 0.74) : (0.34, 0.37, 0.44), dark ? 0.42 : 0.45), width: max(1.0, scale)) {
                addLine(CGPoint(x: logoRect.minX, y: marginB - 7.0 * scale), CGPoint(x: w - marginR, y: marginB - 7.0 * scale))
            }
        }
        return ctx.makeImage()
    }
}
