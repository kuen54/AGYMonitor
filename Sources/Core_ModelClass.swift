import Foundation

// Single source of truth for Antigravity model-class taxonomy (matches `Core_NativeScanner.swift`).
public enum ModelClass: String, Codable, CaseIterable, Sendable {
    case carbon   = "carbon"
    case argon    = "argon"
    case neon     = "neon"
    case hydrogen = "hydrogen"
    case flash    = "flash"
    case claude   = "claude"
    case other    = "other"

    public var displayName: String {
        switch self {
        case .carbon: "Carbon"
        case .argon: "Argon"
        case .neon: "Neon"
        case .hydrogen: "Hydrogen"
        case .flash: "Flash"
        case .claude: "Claude"
        case .other: "Other"
        }
    }
    public var fullDisplayName: String { isGeminiFamily ? "Gemini \(displayName)" : displayName }
    public var shortCode: String {
        switch self {
        case .carbon: "CRB"
        case .argon: "ARG"
        case .neon: "NEO"
        case .hydrogen: "HYD"
        case .flash: "FLS"
        case .claude: "CLD"
        case .other: "OTH"
        }
    }
    public var isGeminiFamily: Bool { self != .claude && self != .other }
    public static func parse(_ key: String) -> ModelClass? { ModelClass(rawValue: CoreKit.trim(key).lowercased()) }

    public static func classify(_ raw: String) -> ModelClass {
        let s = CoreKit.trim(raw).lowercased()
        if s.isEmpty { return .other }
        if s.contains("hydrogen") || s.contains("flash-worker-agy") { return .hydrogen }
        // Check argon & neon BEFORE orchestrator so "Orchestrator (Argon/Neon)" classify accurately.
        if s.contains("argon") { return .argon }
        if s.contains("neon") { return .neon }
        if s.contains("carbon") || s.contains("orchestrator") || (s.contains("gemini") && s.contains("pro")) || s.contains("ultra") { return .carbon }
        if s.contains("flash") || s.contains("lite") { return .flash }
        if s.contains("claude") || s.contains("opus") || s.contains("sonnet") || s.contains("haiku") { return .claude }
        return .other
    }
}
