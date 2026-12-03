import Foundation

// MARK: - Pure Read-Only Codex & Claude Code Parsers & Multi-Source Combiners (AGYCore, Foundation-only)

public struct ExternalSourceScanReport: Equatable, Sendable {
    public let source: AgentSource
    public let period: PeriodUsage
    public let allDays: [DailyUsage]
    public let time: TimeData
    public let hasAnyLocalData: Bool

    public init(
        source: AgentSource,
        period: PeriodUsage,
        allDays: [DailyUsage],
        time: TimeData,
        hasAnyLocalData: Bool
    ) {
        self.source = source
        self.period = period
        self.allDays = allDays
        self.time = time
        self.hasAnyLocalData = hasAnyLocalData
    }

    public func dailyBreakdown(forYearMonth yearMonth: String) -> [DailyUsage]? {
        guard AppDate.isValidMonthKey(yearMonth) else { return nil }
        let prefix = yearMonth + "-"
        let filtered = allDays.filter { $0.dateString.hasPrefix(prefix) }.sorted { $0.day < $1.day }
        return filtered.isEmpty ? nil : filtered
    }
}

public enum ExternalParsersLogic {
    public static let cacheMagic: [UInt8] = Array("AGYX".utf8)
    public static let cacheFormatVersion: UInt32 = 1

    public static func combinePeriodUsages(_ items: [PeriodUsage]) -> PeriodUsage {
        guard !items.isEmpty else { return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0) }
        if items.count == 1 { return items[0] }
        let totalCost = items.reduce(0.0) { $0 + CoreKit.nonNeg($1.cost) }
        let totalMsgs = items.reduce(0) { $0 + max(0, $1.totalMessages) }
        let totalToks = items.reduce(0) { $0 + max(0, $1.totalTokens) }
        let cliffs = items.reduce(0) { $0 + max(0, $1.cacheCliffs) }
        let cliffCost = items.reduce(0.0) { $0 + CoreKit.nonNeg($1.cacheCliffCost) }
        var modelMap: [String: ModelUsage] = [:]
        var modelOrder: [String] = []
        for p in items {
            for m in p.models {
                if let prev = modelMap[m.id] {
                    modelMap[m.id] = ModelUsage(
                        id: m.id, name: prev.name, cost: prev.cost + m.cost,
                        messages: prev.messages + m.messages, inputTokens: prev.inputTokens + m.inputTokens,
                        outputTokens: prev.outputTokens + m.outputTokens, cacheRead: prev.cacheRead + m.cacheRead,
                        cacheWrite: prev.cacheWrite + m.cacheWrite
                    )
                } else {
                    modelMap[m.id] = m
                    modelOrder.append(m.id)
                }
            }
        }
        var wsMap: [String: WorkspaceUsage] = [:]
        for p in items {
            for w in p.workspaces where !w.name.isEmpty {
                if let prev = wsMap[w.name] {
                    wsMap[w.name] = WorkspaceUsage(name: w.name, cost: prev.cost + w.cost, tokens: prev.tokens + w.tokens, sessions: prev.sessions + w.sessions)
                } else {
                    wsMap[w.name] = w
                }
            }
        }
        let sortedWS = Array(wsMap.values.sorted {
            if $0.cost != $1.cost { return $0.cost > $1.cost }
            if $0.tokens != $1.tokens { return $0.tokens > $1.tokens }
            return $0.name < $1.name
        }.prefix(5))
        return PeriodUsage(
            cost: totalCost,
            models: modelOrder.compactMap { modelMap[$0] },
            totalMessages: totalMsgs,
            totalTokens: totalToks,
            cacheCliffs: cliffs,
            cacheCliffCost: cliffCost,
            workspaces: sortedWS
        )
    }

    public static func combineDailyBreakdowns(_ lists: [[DailyUsage]]) -> [DailyUsage]? {
        let flat = lists.flatMap { $0 }
        guard !flat.isEmpty else { return nil }
        var byDate: [String: [DailyUsage]] = [:]
        for d in flat { byDate[d.dateString, default: []].append(d) }
        let out = byDate.keys.sorted().compactMap { key -> DailyUsage? in
            guard let group = byDate[key], let first = group.first else { return nil }
            if group.count == 1 { return first }
            let merged = combinePeriodUsages(group.map {
                PeriodUsage(cost: $0.cost, models: $0.models, totalMessages: 0, totalTokens: $0.totalTokens, cacheCliffs: $0.cacheCliffs, cacheCliffCost: $0.cacheCliffCost, workspaces: $0.workspaces)
            })
            return DailyUsage(
                dateString: key, day: first.day, cost: merged.cost, totalTokens: merged.totalTokens,
                models: merged.models, cacheCliffs: merged.cacheCliffs, cacheCliffCost: merged.cacheCliffCost, workspaces: merged.workspaces
            )
        }
        return out.isEmpty ? nil : out
    }

    public static func unionDayIntervals(_ intervals: [ActiveInterval]) -> DayTimeUsage {
        let valid = intervals.filter { $0.startSec >= 0 && $0.startSec <= $0.endSec && $0.endSec <= 86_400 }
            .sorted { $0.startSec != $1.startSec ? $0.startSec < $1.startSec : $0.endSec < $1.endSec }
        guard !valid.isEmpty else { return DayTimeUsage(intervals: [], totalSeconds: 0) }
        var merged: [ActiveInterval] = []
        for iv in valid {
            if let last = merged.last, iv.startSec <= last.endSec {
                if iv.endSec > last.endSec {
                    merged[merged.count - 1] = ActiveInterval(startSec: last.startSec, endSec: iv.endSec, model: last.model ?? iv.model)
                }
            } else {
                merged.append(iv)
            }
        }
        let secs = min(86_400, merged.reduce(0) { $0 + max(0, $1.endSec - $1.startSec) })
        return DayTimeUsage(intervals: merged, totalSeconds: secs)
    }

    public static func combineTimeData(_ items: [TimeData], gapMinutes: Int = 10) -> TimeData? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 { return items[0] }
        var allKeys = Set<String>()
        for t in items { allKeys.formUnion(t.days.keys) }
        var out: [String: DayTimeUsage] = [:]
        for key in allKeys {
            let group = items.compactMap { $0.days[key] }
            if group.count == 1 {
                out[key] = group[0]
            } else {
                let allIvs = group.flatMap(\.intervals)
                if !allIvs.isEmpty {
                    out[key] = unionDayIntervals(allIvs)
                } else {
                    out[key] = DayTimeUsage(intervals: [], totalSeconds: min(86_400, group.map(\.totalSeconds).max() ?? 0))
                }
            }
        }
        return TimeData(gapMinutes: gapMinutes, days: out)
    }

    public static func combineYearTimeDays(_ dicts: [[String: Int]]) -> [String: Int] {
        guard !dicts.isEmpty else { return [:] }
        if dicts.count == 1 { return dicts[0] }
        var out: [String: Int] = [:]
        for d in dicts {
            for (k, v) in d where v > 0 {
                out[k] = min(86_400, (out[k] ?? 0) + v)
            }
        }
        return out
    }
}
