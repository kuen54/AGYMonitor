import AppKit
import SwiftUI

extension NSColor {
    static let agyBrand = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x4F / 255.0, green: 0x7C / 255.0, blue: 0xFF / 255.0, alpha: 1.0)
            : NSColor(srgbRed: 0x26 / 255.0, green: 0x48 / 255.0, blue: 0xFF / 255.0, alpha: 1.0)
    }
    static let agyStatusWaiting = NSColor(srgbRed: 0.961, green: 0.651, blue: 0.137, alpha: 1.0)
}

extension Color {
    static let agyBrand = Color(nsColor: .agyBrand)
    static let agyStatusWaiting = Color(rgb: 0xF5A623)

    init(rgb: UInt32, alpha: Double = 1.0) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

enum StrataPattern: Equatable {
    case solid, dense, diagonalHatch, stipple, horizontalHatch, outline, muted
}

/// Swiss Precision Telemetry palette supporting 7 studio presets across Light, Dark, and Notch modes.
struct AGYTheme: Equatable {
    struct CacheKey: Hashable {
        let preset: TelemetryThemePreset
        let isDark: Bool
        let isNotch: Bool
    }

    private typealias Palette = (
        c: UInt32, s: UInt32, r: (UInt32, Double), l: (UInt32, Double), ls: (UInt32, Double),
        rt: (UInt32, Double), i1: UInt32, i2: UInt32, i3: UInt32, a1: UInt32, a2: UInt32, ib: UInt32, ii: UInt32
    )

    static let panelWidth: CGFloat = 420
    static let controlRadius: CGFloat = 1.5

    let preset: TelemetryThemePreset
    let isDark: Bool
    let isNotch: Bool
    var cacheKey: CacheKey { CacheKey(preset: preset, isDark: isDark, isNotch: isNotch) }

    let canvas, surface, surfaceRaised: Color
    let hairline, hairlineStrong, reticle: Color
    let inkPrimary, inkSecondary, inkMuted: Color
    let accent, accentSoft, accentSecondary, accentTertiary, accentQuaternary: Color
    let isMultiColorSpectrum: Bool
    let invertedBg, invertedInk, signalAmber, signalRed, signalGreen: Color

    private static func palette(for preset: TelemetryThemePreset, dark: Bool) -> Palette {
        switch (preset, dark) {
        case (.monolith, false):
            return (0xF3F2EE, 0xEDECE7, (0xFBFAF7, 1), (0x000000, 0.105), (0x000000, 0.24),
                    (0x000000, 0.36), 0x131519, 0x575C68, 0x8B8F99, 0x2446FF, 0x4B5E88, 0x131519, 0xF3F2EE)
        case (.monolith, true):
            return (0x060709, 0x0B0D11, (0xFFFFFF, 0.065), (0xFFFFFF, 0.11), (0xFFFFFF, 0.24),
                    (0xFFFFFF, 0.38), 0xEFF1F6, 0x8C94A6, 0x565E6F, 0x5381FF, 0x8AA4D6, 0xEFF1F6, 0x060709)
        case (.google, false):
            return (0xF8F9FA, 0xF1F3F4, (0xFFFFFF, 1), (0x202124, 0.11), (0x202124, 0.24),
                    (0xEA4335, 0.42), 0x202124, 0x5F6368, 0x80868B, 0x1A73E8, 0xEA4335, 0x202124, 0xF8F9FA)
        case (.google, true):
            return (0x111318, 0x181B22, (0x4285F4, 0.105), (0xE8EAED, 0.12), (0xE8EAED, 0.26),
                    (0xFBBC04, 0.52), 0xE8EAED, 0x9AA0A6, 0x5F6368, 0x4285F4, 0xEA4335, 0x4285F4, 0xFFFFFF)
        case (.blueprint, false):
            return (0xE6ECF7, 0xDCE4F4, (0xF3F6FD, 1), (0x131B54, 0.14), (0x131B54, 0.30),
                    (0xD9480F, 0.48), 0x131B54, 0x3B4785, 0x6E7AB2, 0x1D3CF2, 0xD9480F, 0x131B54, 0xF3F6FD)
        case (.blueprint, true):
            return (0x141952, 0x1B2164, (0x7A9BFF, 0.11), (0x7A9BFF, 0.20), (0x7A9BFF, 0.38),
                    (0xFF6B35, 0.55), 0xF1F0E6, 0xA8B5E8, 0x7280BE, 0x7A9BFF, 0xFF6B35, 0xF1F0E6, 0x141952)
        case (.risograph, false):
            return (0xFAF4EC, 0xF2E9DD, (0xFFFBF5, 1), (0x1B1426, 0.13), (0x1B1426, 0.28),
                    (0x1E4BFF, 0.45), 0x1B1426, 0x534668, 0x8A7C9E, 0xDC1C6E, 0x1E4BFF, 0x1B1426, 0xFAF4EC)
        case (.risograph, true):
            return (0x0E0A18, 0x161026, (0xFF338B, 0.10), (0xFAF0F6, 0.14), (0x4D8BFF, 0.34),
                    (0x4D8BFF, 0.55), 0xFAF0F6, 0xB89DB5, 0x78617B, 0xFF338B, 0x4D8BFF, 0xFF338B, 0x0E0A18)
        case (.amber, false):
            return (0xF5F0E6, 0xECE5D8, (0xFCF9F2, 1), (0x1B1611, 0.13), (0x1B1611, 0.28),
                    (0x0E767A, 0.46), 0x1B1611, 0x605346, 0x928476, 0xC85010, 0x0E767A, 0x1B1611, 0xF5F0E6)
        case (.amber, true):
            return (0x0C0A08, 0x15120E, (0xF5A623, 0.10), (0xF5ECDC, 0.13), (0xF5A623, 0.32),
                    (0x2DD4BF, 0.52), 0xF5ECDC, 0xB39C7E, 0x725F48, 0xF5A623, 0x2DD4BF, 0xF5A623, 0x0C0A08)
        case (.racing, false):
            return (0xECF2ED, 0xE1EAE3, (0xF6FAF7, 1), (0x0D241B, 0.13), (0x0D241B, 0.28),
                    (0xB37400, 0.48), 0x0D241B, 0x325747, 0x608474, 0x0C734B, 0xB37400, 0x0D241B, 0xECF2ED)
        case (.racing, true):
            return (0x081711, 0x0E241B, (0x2DD488, 0.095), (0xECF5EE, 0.14), (0xF2B740, 0.34),
                    (0xF2B740, 0.54), 0xECF5EE, 0x8BB39C, 0x4F7560, 0x2DD488, 0xF2B740, 0xF2B740, 0x081711)
        case (.volt, false):
            return (0xF2F4F8, 0xE7EAF2, (0xFAFBFD, 1), (0x13161F, 0.12), (0x13161F, 0.28),
                    (0x6D28D9, 0.46), 0x13161F, 0x474D61, 0x7B8196, 0x3F6E00, 0x6D28D9, 0x13161F, 0xF2F4F8)
        case (.volt, true):
            return (0x08060F, 0x110D1E, (0xB36BFF, 0.11), (0xF3F6EA, 0.13), (0xB36BFF, 0.34),
                    (0xB36BFF, 0.55), 0xF3F6EA, 0xA39EB8, 0x66607B, 0xC8FF00, 0xB36BFF, 0xC8FF00, 0x08060F)
        }
    }

    init(preset: TelemetryThemePreset = .monolith, colorScheme: ColorScheme, isNotch: Bool = false) {
        let dark = isNotch || (colorScheme == .dark)
        let p = Self.palette(for: preset, dark: dark)
        self.preset = preset
        self.isDark = dark
        self.isNotch = isNotch
        self.canvas = isNotch ? .black : Color(rgb: p.c)
        self.surface = isNotch ? .black : Color(rgb: p.s)
        self.surfaceRaised = Color(rgb: p.r.0, alpha: p.r.1)
        self.hairline = Color(rgb: p.l.0, alpha: p.l.1)
        self.hairlineStrong = Color(rgb: p.ls.0, alpha: p.ls.1)
        self.reticle = Color(rgb: p.rt.0, alpha: p.rt.1)
        self.inkPrimary = Color(rgb: p.i1)
        self.inkSecondary = Color(rgb: p.i2)
        self.inkMuted = Color(rgb: p.i3)
        self.accent = Color(rgb: p.a1)
        self.accentSecondary = Color(rgb: p.a2)
        self.invertedBg = Color(rgb: p.ib)
        self.invertedInk = Color(rgb: p.ii)
        self.accentSoft = self.accent.opacity(dark ? 0.16 : 0.10)
        let google = (preset == .google)
        self.isMultiColorSpectrum = google
        self.accentTertiary = google ? Color(rgb: dark ? 0xFBBC04 : 0xEB9E00) : self.accentSecondary
        self.accentQuaternary = google ? Color(rgb: dark ? 0x34A853 : 0x188038) : self.accent
        self.signalAmber = google ? self.accentTertiary : Color(rgb: dark ? 0xF5A623 : 0xDA8505)
        self.signalRed = Color(rgb: google ? (dark ? 0xEA4335 : 0xD93025) : (dark ? 0xFF4D4F : 0xDE3739))
        self.signalGreen = google ? self.accentQuaternary : Color(rgb: dark ? 0x2FD47A : 0x16A357)
    }

    func tabAccent(index: Int) -> Color {
        guard isMultiColorSpectrum else { return accent }
        return [accent, accentSecondary, accentTertiary, accentQuaternary][((index % 4) + 4) % 4]
    }

    func elevationColor(normalized: Double) -> Color {
        guard isMultiColorSpectrum else { return normalized < 0.55 ? accentSecondary : accent }
        return normalized < 0.28 ? accentQuaternary : (normalized < 0.54 ? accentTertiary : (normalized < 0.78 ? accentSecondary : accent))
    }

    func tokenChannelColor(_ channel: TokenChannel) -> Color {
        guard isMultiColorSpectrum else { return accentSecondary }
        switch channel {
        case .cacheRead:  return accentQuaternary
        case .input:      return accentTertiary
        case .output:     return accentSecondary
        case .cacheWrite: return accent
        }
    }

    func modelColor(_ mc: ModelClass, focused: Bool = false, anyFocused: Bool = false) -> Color {
        if anyFocused { return focused ? accent : inkMuted.opacity(isDark ? 0.32 : 0.25) }
        switch (preset, mc) {
        case (_, .carbon):          return accent
        case (.monolith, .argon):   return inkPrimary.opacity(0.82)
        case (.monolith, .claude):  return inkPrimary.opacity(0.72)
        case (.monolith, .neon):    return inkPrimary.opacity(0.62)
        case (.monolith, .hydrogen):return inkPrimary.opacity(0.48)
        case (.monolith, .flash):   return inkPrimary.opacity(0.36)
        case (.monolith, .other):   return inkMuted.opacity(0.48)
        case (.google, .claude):    return accentSecondary
        case (.google, .neon):      return Color(rgb: isDark ? 0xFBBC04 : 0xF29900)
        case (.google, .argon):     return Color(rgb: isDark ? 0x34A853 : 0x188038)
        case (.google, .hydrogen):  return Color(rgb: isDark ? 0x8AB4F8 : 0x4285F4)
        case (.google, .flash):     return Color(rgb: isDark ? 0x81C995 : 0x34A853)
        case (.google, .other):     return inkMuted.opacity(0.68)
        case (_, .argon):           return accent.opacity(0.76)
        case (_, .neon):            return accent.opacity(0.56)
        case (_, .claude):          return accentSecondary
        case (_, .hydrogen):        return accentSecondary.opacity(0.78)
        case (_, .flash):           return accentSecondary.opacity(0.58)
        case (_, .other):           return inkMuted.opacity(0.55)
        }
    }

    func modelColor(_ id: String?, focused: Bool = false, anyFocused: Bool = false) -> Color {
        let mc = id.flatMap { $0.isEmpty ? nil : (ModelClass(rawValue: $0.lowercased()) ?? ModelClass.classify($0)) } ?? .other
        return modelColor(mc, focused: focused, anyFocused: anyFocused)
    }

    func modelPattern(_ mc: ModelClass) -> StrataPattern {
        guard preset.usesMonochromeStrata else { return .solid }
        switch mc {
        case .carbon:   return .solid
        case .argon:    return .dense
        case .neon:     return .diagonalHatch
        case .hydrogen: return .stipple
        case .flash:    return .muted
        case .claude:   return .horizontalHatch
        case .other:    return .outline
        }
    }

    func heatmapColor(level: Int) -> Color {
        guard (1...4).contains(level) else { return hairline.opacity(isDark ? 0.90 : 0.85) }
        let ramp: [UInt32]
        switch (preset, isDark) {
        case (.monolith, false):  ramp = [0xD6E0FF, 0x94B0FF, 0x4775FF, 0x1A3DD1]
        case (.monolith, true):   ramp = [0x14244C, 0x24459E, 0x4075FA, 0x80ADFF]
        case (.google, false):    ramp = [0xCEEAD6, 0xFBBC04, 0xEA4335, 0x1A73E8]
        case (.google, true):     ramp = [0x1B4D2E, 0xB33226, 0x4285F4, 0xFBBC04]
        case (.blueprint, false): ramp = [0xF2C6B0, 0xE57A44, 0x5270FA, 0x162FD4]
        case (.blueprint, true):  ramp = [0x4D2214, 0xC94D20, 0x466AE6, 0x8CAAFF]
        case (.risograph, false): ramp = [0xC4D2FA, 0x5478FA, 0xE84D8E, 0xC4105D]
        case (.risograph, true):  ramp = [0x142652, 0x2E5BD6, 0xC9246E, 0xFF4797]
        case (.amber, false):     ramp = [0xB9DDD9, 0x3B9A9C, 0xDF7633, 0xB54308]
        case (.amber, true):      ramp = [0x0D3834, 0x1D8A7E, 0xC27A14, 0xFFB536]
        case (.racing, false):    ramp = [0xE6D3A3, 0xC99024, 0x2B9468, 0x085C3A]
        case (.racing, true):     ramp = [0x3D2E0E, 0xA87B1E, 0x1A945D, 0x38E094]
        case (.volt, false):      ramp = [0xD7C7FA, 0x8D5BF0, 0x649E12, 0x396300]
        case (.volt, true):       ramp = [0x2D174D, 0x7A3ED6, 0x84B800, 0xC8FF00]
        }
        return Color(rgb: ramp[level - 1])
    }
}

private struct AGYThemeKey: EnvironmentKey {
    static let defaultValue = AGYTheme(preset: .monolith, colorScheme: .light, isNotch: false)
}
private struct TelemetryStaticRenderKey: EnvironmentKey { static let defaultValue = false }
private struct TelemetryPanelVisibleKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    var agyTheme: AGYTheme {
        get { self[AGYThemeKey.self] }
        set { self[AGYThemeKey.self] = newValue }
    }
    var telemetryStaticRender: Bool {
        get { self[TelemetryStaticRenderKey.self] }
        set { self[TelemetryStaticRenderKey.self] = newValue }
    }
    var telemetryPanelVisible: Bool {
        get { self[TelemetryPanelVisibleKey.self] }
        set { self[TelemetryPanelVisibleKey.self] = newValue }
    }
}
