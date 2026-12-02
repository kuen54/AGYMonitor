import Foundation

// Telemetry math, quota pace, Notch Live Wing state machine, session nav & tabular currency.
public enum UsagePeriodScope: String, CaseIterable, Codable, Sendable { case today, week, month }

public enum UsageTelemetryLogic {
    public static func cacheHitPercent(input: Int, cacheRead: Int) -> Double? {
        guard input >= 0, cacheRead >= 0 else { return nil }
        let denom = Double(input) + Double(cacheRead)
        return denom > 0 ? (Double(cacheRead) / denom) * 100.0 : nil
    }
    public static func costDeltaPercent(todayCost: Double, daily: [DailyUsage], todayDay: Int) -> Double? {
        let prior = daily.filter { $0.day < todayDay && $0.cost > 0 }.sorted { $0.day < $1.day }.suffix(7)
        guard !prior.isEmpty else { return nil }
        let avg = prior.reduce(0.0) { $0 + $1.cost } / Double(prior.count)
        return avg > 0.01 ? ((todayCost - avg) / avg) * 100.0 : nil
    }
    public static func dailyAverage(daily: [DailyUsage], modeIsCost: Bool) -> Double {
        let vals = daily.map { modeIsCost ? $0.cost : Double($0.totalTokens) }.filter { $0 > 0 }
        return vals.isEmpty ? 0 : vals.reduce(0.0, +) / Double(vals.count)
    }
}

public struct QuotaPaceSnapshot: Equatable, Sendable {
    public let elapsedFraction, expectedRemainingFraction, actualRemainingFraction: Double
    public let paceDeltaPercent: Int
    public let isOverPaceWarning: Bool
    public init(elapsedFraction: Double, expectedRemainingFraction: Double, actualRemainingFraction: Double, paceDeltaPercent: Int, isOverPaceWarning: Bool) {
        (self.elapsedFraction, self.expectedRemainingFraction, self.actualRemainingFraction, self.paceDeltaPercent, self.isOverPaceWarning) =
            (elapsedFraction, expectedRemainingFraction, actualRemainingFraction, paceDeltaPercent, isOverPaceWarning)
    }
}

public enum QuotaPaceLogic {
    public static let fiveHourWindowSeconds: TimeInterval = 5 * 3600
    public static let sevenDayWindowSeconds: TimeInterval = 7 * 86400

    public static func compute(usedPercent: Int, resetAt: Date?, windowDurationSeconds: TimeInterval, now: Date) -> QuotaPaceSnapshot? {
        guard let resetAt, windowDurationSeconds > 0 else { return nil }
        let rem = resetAt.timeIntervalSince(now)
        guard rem > 0 else { return nil }
        let elapsed = CoreKit.clamp01(1.0 - min(max(rem, 0), windowDurationSeconds) / windowDurationSeconds)
        let used = Double(max(0, min(100, usedPercent))) / 100.0
        let actualRem = CoreKit.clamp01(1.0 - used)
        let delta = Int(((used - elapsed) * 100.0).rounded())
        return QuotaPaceSnapshot(elapsedFraction: elapsed, expectedRemainingFraction: CoreKit.clamp01(1.0 - elapsed), actualRemainingFraction: actualRem, paceDeltaPercent: delta, isOverPaceWarning: delta >= 12 && actualRem < 0.70)
    }
}

public struct NotchWingSessionSnapshot: Equatable, Sendable {
    public let sessionId, workspace: String
    public let surface: String?
    public let isWaiting, needsConfirm, isDoneUnseen: Bool
    public init(sessionId: String, workspace: String, surface: String?, isWaiting: Bool, needsConfirm: Bool, isDoneUnseen: Bool) {
        (self.sessionId, self.workspace, self.surface, self.isWaiting, self.needsConfirm, self.isDoneUnseen) =
            (sessionId, workspace, surface, isWaiting, needsConfirm, isDoneUnseen)
    }
}

public enum NotchWingKind: Equatable, Sendable {
    case waiting(sessionId: String, workspace: String, surface: String?, needsConfirm: Bool)
    case done(sessionId: String, workspace: String, surface: String?)
    public var sessionId: String { switch self { case .waiting(let id, _, _, _), .done(let id, _, _): id } }
    public var workspace: String { switch self { case .waiting(_, let ws, _, _), .done(_, let ws, _): ws } }
    public var surface: String? { switch self { case .waiting(_, _, let s, _), .done(_, _, let s): s } }
    public var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}

public struct NotchLiveWingState: Equatable, Sendable {
    public var activeWing: NotchWingKind?
    public var doneBannerExpiresAt: Date?
    public var announcedDoneIds, dismissedWaitingIds: Set<String>
    public init(activeWing: NotchWingKind? = nil, doneBannerExpiresAt: Date? = nil, announcedDoneIds: Set<String> = [], dismissedWaitingIds: Set<String> = []) {
        (self.activeWing, self.doneBannerExpiresAt, self.announcedDoneIds, self.dismissedWaitingIds) =
            (activeWing, doneBannerExpiresAt, announcedDoneIds, dismissedWaitingIds)
    }
}

public enum NotchLiveWingEvent: Equatable, Sendable {
    case sessionsUpdated([NotchWingSessionSnapshot], now: Date), doneTimerFired(now: Date), dismissed(sessionId: String)
}
public enum NotchLiveWingEffect: Equatable, Sendable { case scheduleDoneRetract(after: TimeInterval), cancelDoneRetract }

public enum NotchLiveWingMachine {
    public static let doneHoldDuration: TimeInterval = 5.0

    @discardableResult
    public static func reduce(_ state: inout NotchLiveWingState, event: NotchLiveWingEvent) -> [NotchLiveWingEffect] {
        switch event {
        case .sessionsUpdated(let snaps, let now):
            state.dismissedWaitingIds.formIntersection(snaps.lazy.filter(\.isWaiting).map(\.sessionId))
            state.announcedDoneIds.formIntersection(snaps.lazy.filter(\.isDoneUnseen).map(\.sessionId))
            let eligible = snaps.filter { $0.isWaiting && !state.dismissedWaitingIds.contains($0.sessionId) }
            if let w = eligible.first(where: \.needsConfirm) ?? eligible.first {
                let hadTimer = state.doneBannerExpiresAt != nil
                (state.activeWing, state.doneBannerExpiresAt) = (.waiting(sessionId: w.sessionId, workspace: w.workspace, surface: w.surface, needsConfirm: w.needsConfirm), nil)
                return hadTimer ? [.cancelDoneRetract] : []
            }
            if case .waiting = state.activeWing { state.activeWing = nil }
            var clearedDone = false
            if case .done(let activeId, _, _) = state.activeWing {
                let expired = state.doneBannerExpiresAt.map { now >= $0 } ?? true
                if !expired, let u = snaps.first(where: { $0.sessionId == activeId && $0.isDoneUnseen }) {
                    state.activeWing = .done(sessionId: u.sessionId, workspace: u.workspace, surface: u.surface)
                    return []
                }
                (state.activeWing, state.doneBannerExpiresAt, clearedDone) = (nil, nil, true)
            }
            if let fresh = snaps.first(where: { $0.isDoneUnseen && !state.announcedDoneIds.contains($0.sessionId) }) {
                state.announcedDoneIds.insert(fresh.sessionId)
                state.activeWing = .done(sessionId: fresh.sessionId, workspace: fresh.workspace, surface: fresh.surface)
                state.doneBannerExpiresAt = now.addingTimeInterval(doneHoldDuration)
                return [.scheduleDoneRetract(after: doneHoldDuration)]
            }
            return clearedDone ? [.cancelDoneRetract] : []

        case .doneTimerFired(let now):
            guard case .done = state.activeWing else {
                state.doneBannerExpiresAt = nil
                return []
            }
            if let exp = state.doneBannerExpiresAt, now < exp { return [] }
            (state.activeWing, state.doneBannerExpiresAt) = (nil, nil)
            return [.cancelDoneRetract]

        case .dismissed(let sid):
            switch state.activeWing {
            case .waiting(let activeId, _, _, _) where activeId == sid:
                state.dismissedWaitingIds.insert(sid)
                let hadTimer = state.doneBannerExpiresAt != nil
                (state.activeWing, state.doneBannerExpiresAt) = (nil, nil)
                return hadTimer ? [.cancelDoneRetract] : []
            case .done(let activeId, _, _) where activeId == sid:
                (state.activeWing, state.doneBannerExpiresAt) = (nil, nil)
                return [.cancelDoneRetract]
            default:
                if state.doneBannerExpiresAt != nil && state.activeWing == nil {
                    state.doneBannerExpiresAt = nil
                    return [.cancelDoneRetract]
                }
                return []
            }
        }
    }
}

public enum SessionStatusFilter: String, CaseIterable, Sendable { case all, running, waiting, done }

public enum SessionNavLogic {
    public static func moveSelection(currentId: String?, orderedIds: [String], delta: Int) -> String? {
        guard !orderedIds.isEmpty else { return nil }
        guard let currentId, let idx = orderedIds.firstIndex(of: currentId) else { return delta >= 0 ? orderedIds.first : orderedIds.last }
        let n = orderedIds.count
        return orderedIds[((idx + delta) % n + n) % n]
    }
}

public enum SessionFilterLogic {
    public static func nonWaitingGroups(from groups: [SessionGroup]) -> [SessionGroup] {
        groups.compactMap { g in
            let rem = g.sessions.filter { $0.status != .waiting }
            return rem.isEmpty ? nil : SessionGroup(cwd: g.cwd, label: g.label, sessions: rem)
        }
    }
}

public enum TelemetryThemePreset: String, CaseIterable, Codable, Sendable {
    case monolith, google, blueprint, risograph, amber, racing, volt
    public var next: TelemetryThemePreset {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
    public var usesMonochromeStrata: Bool { self == .monolith }
}

public enum TelemetryVisualMode: String, CaseIterable, Codable, Sendable {
    case instrument, classic
    public var toggled: TelemetryVisualMode { self == .instrument ? .classic : .instrument }
}

public struct CurrencyParts: Equatable, Sendable {
    public let prefix, whole, fraction: String
    public var formatted: String { prefix + whole + fraction }
    public init(prefix: String, whole: String, fraction: String) { (self.prefix, self.whole, self.fraction) = (prefix, whole, fraction) }
}

public enum CurrencyFormatting {
    public static func tabularParts(for value: Double) -> CurrencyParts {
        let v = value.isFinite ? value : 0
        let (neg, mag) = (v < 0, abs(v))
        let scaled = (mag * 100.0).rounded()
        if scaled.isFinite && scaled < 9e15 {
            let cents = Int64(scaled)
            return CurrencyParts(prefix: (neg && cents > 0) ? "-$" : "$", whole: groupDigits(String(cents / 100)), fraction: String(format: ".%02lld", cents % 100))
        }
        let prefix = neg ? "-$" : "$"
        let raw = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), mag)
        if let dot = raw.lastIndex(of: ".") {
            return CurrencyParts(prefix: prefix, whole: groupDigits(String(raw[..<dot])), fraction: String(raw[dot...]))
        }
        return CurrencyParts(prefix: prefix, whole: groupDigits(raw), fraction: ".00")
    }
    public static func formatTabular(_ value: Double) -> String { tabularParts(for: value).formatted }
    private static func groupDigits(_ digits: String) -> String {
        let n = digits.count
        guard n > 3 else { return digits }
        var out = ""
        out.reserveCapacity(n + (n - 1) / 3)
        for (i, ch) in digits.enumerated() {
            if i > 0 && (n - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return out
    }
}
