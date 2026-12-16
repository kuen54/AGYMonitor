import Foundation

private func clampedQuotaPercent(_ value: Double?) -> Int {
    guard let v = value, v.isFinite else { return 0 }
    return Int(min(100.0, max(0.0, v)).rounded())
}

struct OAuthUsageWindow: Codable, Equatable {
    var utilization: Double
    var resets_at: String? = nil
    var label: String? = nil
    var displayPercent: Int { clampedQuotaPercent(utilization) }
    var remainingPercent: Int { max(0, min(100, 100 - displayPercent)) }
    var resetDate: Date? { OAuthUsage.parseISO(resets_at) }
}

struct OAuthExtraUsage: Codable, Equatable {
    var is_enabled: Bool
    var used_credits: Double? = nil
    var monthly_limit: Double? = nil
}

struct OAuthUsageLimit: Codable, Equatable {
    var kind: String? = nil
    var group: String? = nil
    var percent: Double? = nil
    var resets_at: String? = nil
    var scope: OAuthLimitScope? = nil
    var is_active: Bool? = nil
    var displayPercent: Int { clampedQuotaPercent(percent) }
    var remainingPercent: Int { max(0, min(100, 100 - displayPercent)) }
    var resetDate: Date? { OAuthUsage.parseISO(resets_at) }
    var modelDisplayName: String? { scope?.model?.display_name }
}

struct OAuthLimitScope: Codable, Equatable {
    var model: OAuthLimitModel? = nil
}

struct OAuthLimitModel: Codable, Equatable {
    var id: String? = nil
    var display_name: String? = nil
}

struct OAuthLimitList: Equatable {
    let items: [OAuthUsageLimit]

    private struct Failable: Decodable {
        let value: OAuthUsageLimit?
        init(from decoder: Decoder) throws { value = try? OAuthUsageLimit(from: decoder) }
    }
}

extension OAuthLimitList: Codable {
    init(from decoder: Decoder) throws {
        guard var c = try? decoder.unkeyedContainer() else {
            items = []
            return
        }
        var out: [OAuthUsageLimit] = []
        while !c.isAtEnd {
            if let v = try c.decode(Failable.self).value { out.append(v) }
        }
        items = out
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(contentsOf: items)
    }
}

struct OAuthUsage: Equatable {
    // Local Codex snapshots stay in memory and never use the legacy OAuth wire windows.
    var codex: CodexQuotaUsage? = nil
    var five_hour: OAuthUsageWindow
    var seven_day: OAuthUsageWindow = OAuthUsageWindow(utilization: 0)
    var extra_usage: OAuthExtraUsage? = nil
    var seven_day_sonnet: OAuthUsageWindow? = nil
    var limits: OAuthLimitList? = nil
    var accountEmail: String? = nil
    var planTier: String? = nil
    var promptCredits: Int? = nil
    var flowCredits: Int? = nil
    var flexCredits: Int? = nil
    var isOfflineCached: Bool = false
    /// Typed Core plan snapshot preserving explicit missing vs observed 0% windows and in-memory account fingerprint.
    var planSnapshot: PlanQuotaSnapshot? = nil

    var fiveHourResetDate: Date? { Self.parseISO(five_hour.resets_at) }
    var sevenDayResetDate: Date? { Self.parseISO(seven_day.resets_at) }
    var sevenDaySonnetResetDate: Date? { Self.parseISO(seven_day_sonnet?.resets_at) }
    var hasCredits: Bool { promptCredits != nil || flowCredits != nil || flexCredits != nil }

    var scopedModelLimits: [OAuthUsageLimit] {
        (limits?.items ?? [])
            .filter { !($0.modelDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
            .sorted { ($0.modelDisplayName ?? "") < ($1.modelDisplayName ?? "") }
    }

    private static let isoLock = NSLock()
    private static func makeISO(_ opts: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter()
        f.formatOptions = opts
        return f
    }
    private static let isoPlain = makeISO([.withInternetDateTime])
    private static let isoFrac = makeISO([.withInternetDateTime, .withFractionalSeconds])

    static func parseISO(_ s: String?) -> Date? {
        if let d = AppDate.parseISO8601(s) { return d }
        guard let s = s, !AppDate.isSentinelTimestamp(s) else { return nil }
        return isoLock.withLock { isoFrac.date(from: s) ?? isoPlain.date(from: s) }
    }

    static func formatISO(_ date: Date?) -> String? {
        date.map { d in isoLock.withLock { isoPlain.string(from: d) } }
    }
}

extension OAuthUsage: Codable {
    enum CodingKeys: String, CodingKey {
        case five_hour, seven_day, extra_usage, seven_day_sonnet, limits
        case accountEmail, planTier, promptCredits, flowCredits, flexCredits, isOfflineCached
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        five_hour = try c.decode(OAuthUsageWindow.self, forKey: .five_hour)
        seven_day = (try? c.decodeIfPresent(OAuthUsageWindow.self, forKey: .seven_day)) ?? OAuthUsageWindow(utilization: 0)
        extra_usage = try? c.decodeIfPresent(OAuthExtraUsage.self, forKey: .extra_usage)
        seven_day_sonnet = try? c.decodeIfPresent(OAuthUsageWindow.self, forKey: .seven_day_sonnet)
        limits = try? c.decodeIfPresent(OAuthLimitList.self, forKey: .limits)
        accountEmail = try? c.decodeIfPresent(String.self, forKey: .accountEmail)
        planTier = try? c.decodeIfPresent(String.self, forKey: .planTier)
        promptCredits = try? c.decodeIfPresent(Int.self, forKey: .promptCredits)
        flowCredits = try? c.decodeIfPresent(Int.self, forKey: .flowCredits)
        flexCredits = try? c.decodeIfPresent(Int.self, forKey: .flexCredits)
        isOfflineCached = (try? c.decodeIfPresent(Bool.self, forKey: .isOfflineCached)) ?? false
    }
}

enum DisplayTab: Int, CaseIterable {
    case cost = 0, tokens = 1, subscription = 2, time = 3, session = 4
    func label(_ loc: Localizer) -> String {
        loc(["cost", "tokens", "subTab", "timeTab", "sessionTab"][rawValue])
    }
}

enum TimeRange: Int, CaseIterable {
    case week = 0, month = 1, year = 2
    func label(_ loc: Localizer) -> String { loc(["timeWeek", "timeMonth", "timeYear"][rawValue]) }
}

enum DisplayMode: String, CaseIterable {
    case menubar, notch
    func label(_ loc: Localizer) -> String { loc(self == .menubar ? "displayModeMenubar" : "displayModeNotch") }
}

extension MenuBarMetricPreference {
    func label(_ loc: Localizer) -> String {
        switch self {
        case .followTab:    return loc("metricFollowTab")
        case .todayCost:    return loc("metricTodayCost")
        case .quota5h:      return loc("metricQuota5h")
        case .liveSessions: return loc("metricLiveSessions")
        case .costAndQuota: return loc("metricCostAndQuota")
        }
    }
}

extension TelemetryThemePreset {
    func label(_ loc: Localizer) -> String {
        switch self {
        case .monolith:  return loc("themeMonolith")
        case .google:    return loc("themeGoogle")
        case .blueprint: return loc("themeBlueprint")
        case .risograph: return loc("themeRisograph")
        case .amber:     return loc("themeAmber")
        case .racing:    return loc("themeRacing")
        case .volt:      return loc("themeVolt")
        }
    }
}

extension TelemetryVisualMode {
    func label(_ loc: Localizer) -> String { loc(self == .instrument ? "visualModeInstrument" : "visualModeClassic") }
}
