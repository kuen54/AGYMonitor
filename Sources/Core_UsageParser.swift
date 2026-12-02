import Foundation

// MARK: - Usage JSON parsing & merging — pure core
public enum UsageParser {
    private struct ModelAccum { var inp = 0, out = 0, cr = 0, cw = 0, msgs = 0, cost = 0.0, present = false }
    private static let allClasses = ModelClass.allCases

    @inline(__always) private static func classIndex(_ cls: ModelClass) -> Int {
        switch cls { case .carbon: return 0; case .argon: return 1; case .neon: return 2; case .hydrogen: return 3; case .flash: return 4; case .claude: return 5; case .other: return 6 }
    }

    @inline(__always) private static func intVal(_ any: Any?) -> Int? {
        guard let any = any else { return nil }
        let t = type(of: any)
        if t == Int.self { return any as? Int }
        if t == Bool.self { return nil }
        if t == Double.self { let d = any as! Double; return d.isFinite ? Int(exactly: d.rounded()) : nil }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { let d = n.doubleValue; return d.isFinite ? Int(exactly: d.rounded()) : nil }
        return nil
    }

    @inline(__always) private static func doubleVal(_ any: Any?) -> Double {
        guard let any = any else { return 0.0 }
        let t = type(of: any)
        if t == Double.self { let d = any as! Double; return d.isFinite ? d : 0.0 }
        if t == Int.self { return Double(any as! Int) }
        if t == Bool.self { return 0.0 }
        if let n = any as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { let d = n.doubleValue; return d.isFinite ? d : 0.0 }
        return 0.0
    }

    @inline(__always) private static func resolveClass(_ rawKey: String) -> ModelClass {
        switch rawKey {
        case "carbon": return .carbon; case "argon": return .argon; case "neon": return .neon
        case "hydrogen": return .hydrogen; case "flash": return .flash; case "claude": return .claude; case "other": return .other
        default: return ModelClass(rawValue: rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) ?? ModelClass.classify(rawKey)
        }
    }

    private struct ModelSlots {
        var s0 = ModelAccum(), s1 = ModelAccum(), s2 = ModelAccum(), s3 = ModelAccum(), s4 = ModelAccum(), s5 = ModelAccum(), s6 = ModelAccum()

        @inline(__always) mutating func add(_ idx: Int, inp: Int, out: Int, cr: Int, cw: Int, msgs: Int, cost: Double) {
            @inline(__always) func acc(_ s: inout ModelAccum) { s.present = true; s.inp &+= inp; s.out &+= out; s.cr &+= cr; s.cw &+= cw; s.msgs &+= msgs; s.cost += cost }
            switch idx { case 0: acc(&s0); case 1: acc(&s1); case 2: acc(&s2); case 3: acc(&s3); case 4: acc(&s4); case 5: acc(&s5); default: acc(&s6) }
        }

        @inline(__always) mutating func addAny(_ key: String, _ data: [String: Any]) {
            var inp = 0, out = 0, cr = 0, cw = 0, msgs = 0, cost = 0.0
            for (fk, fv) in data {
                switch fk.utf8.count {
                case 4 where fk == "cost": cost = UsageParser.doubleVal(fv)
                case 8 where fk == "messages": msgs = UsageParser.intVal(fv) ?? 0
                case 10 where fk == "cache_read": cr = UsageParser.intVal(fv) ?? 0
                case 11 where fk == "cache_write": cw = UsageParser.intVal(fv) ?? 0
                case 12 where fk == "input_tokens": inp = UsageParser.intVal(fv) ?? 0
                case 13 where fk == "output_tokens": out = UsageParser.intVal(fv) ?? 0
                default: break
                }
            }
            add(UsageParser.classIndex(UsageParser.resolveClass(key)), inp: inp, out: out, cr: cr, cw: cw, msgs: msgs, cost: cost)
        }

        @inline(__always) mutating func addDbl(_ key: String, _ data: [String: Double]) {
            var inp = 0, out = 0, cr = 0, cw = 0, msgs = 0, cost = 0.0
            @inline(__always) func toI(_ d: Double) -> Int { d.isFinite ? (Int(exactly: d.rounded()) ?? 0) : 0 }
            for (fk, d) in data {
                switch fk.utf8.count {
                case 4 where fk == "cost": cost = d.isFinite ? d : 0.0
                case 8 where fk == "messages": msgs = toI(d); case 10 where fk == "cache_read": cr = toI(d)
                case 11 where fk == "cache_write": cw = toI(d); case 12 where fk == "input_tokens": inp = toI(d)
                case 13 where fk == "output_tokens": out = toI(d); default: break
                }
            }
            add(UsageParser.classIndex(UsageParser.resolveClass(key)), inp: inp, out: out, cr: cr, cw: cw, msgs: msgs, cost: cost)
        }

        @inline(__always) func emit() -> (models: [ModelUsage], totalMessages: Int, totalTokens: Int) {
            var models: [ModelUsage] = [], totalMessages = 0, totalTokens = 0; models.reserveCapacity(7)
            @inline(__always) func push(_ i: Int, _ a: ModelAccum) {
                guard a.present else { return }
                let cls = UsageParser.allClasses[i]
                let mu = ModelUsage(id: cls.rawValue, name: cls.displayName, cost: a.cost, messages: a.msgs,
                                    inputTokens: a.inp, outputTokens: a.out, cacheRead: a.cr, cacheWrite: a.cw)
                models.append(mu); totalMessages &+= a.msgs; totalTokens &+= mu.totalTokens
            }
            push(0, s0); push(1, s1); push(2, s2); push(3, s3); push(4, s4); push(5, s5); push(6, s6)
            return (models, totalMessages, totalTokens)
        }
    }

    @inline(__always) private static func parseModelsAny(_ raw: Any?) -> (models: [ModelUsage], totalMessages: Int, totalTokens: Int)? {
        guard let raw = raw else { return nil }
        var slots = ModelSlots()
        if let t = raw as? [String: [String: Double]] { for (k, v) in t { slots.addDbl(k, v) }; return slots.emit() }
        if let t = raw as? [String: [String: Any]] { for (k, v) in t { slots.addAny(k, v) }; return slots.emit() }
        if let d = raw as? [String: Any] {
            for (k, v) in d { if let dbl = v as? [String: Double] { slots.addDbl(k, dbl) } else if let m = v as? [String: Any] { slots.addAny(k, m) } }
            return slots.emit()
        }
        return nil
    }

    public static func parsePeriod(_ json: [String: Any]) -> PeriodUsage? {
        let grandTotal = doubleVal(json["grand_total_cost"])
        if let p = parseModelsAny(json["totals_by_model"]) {
            return PeriodUsage(cost: grandTotal, models: p.models, totalMessages: p.totalMessages, totalTokens: p.totalTokens)
        }
        return PeriodUsage(cost: grandTotal, models: [], totalMessages: 0, totalTokens: 0)
    }

    public static func parseDailyBreakdown(_ json: [String: Any], yearMonth: String) -> [DailyUsage]? {
        guard AppDate.isValidMonthKey(yearMonth), let bd = json["daily_breakdown"] as? [String: Any], !bd.isEmpty else { return nil }
        let prefix = yearMonth + "-"
        var res: [DailyUsage] = []; res.reserveCapacity(min(31, bd.count))
        for (k, v) in bd where k.hasPrefix(prefix) {
            guard let c = AppDate.parseDayKeyComponents(k), let d = v as? [String: Any] else { continue }
            res.append(buildDayEntry(k, dayNum: c.day, dayData: d))
        }
        guard !res.isEmpty else { return nil }; res.sort { $0.day < $1.day }; return res
    }

    public static func parseAllDailyBreakdown(_ json: [String: Any]) -> [DailyUsage]? {
        guard let bd = json["daily_breakdown"] as? [String: Any], !bd.isEmpty else { return nil }
        var keyed: [(Int, DailyUsage)] = []; keyed.reserveCapacity(bd.count)
        for (k, v) in bd {
            guard let c = AppDate.parseDayKeyComponents(k), let d = v as? [String: Any] else { continue }
            keyed.append((c.year &* 10_000 &+ c.month &* 100 &+ c.day, buildDayEntry(k, dayNum: c.day, dayData: d)))
        }
        guard !keyed.isEmpty else { return nil }; keyed.sort { $0.0 < $1.0 }; return keyed.map(\.1)
    }

    @inline(__always) private static func buildDayEntry(_ dateStr: String, dayNum: Int, dayData: [String: Any]) -> DailyUsage {
        let parsed = parseModelsAny(dayData["models"])
        return DailyUsage(dateString: dateStr, day: dayNum, cost: doubleVal(dayData["total_cost"]), totalTokens: parsed?.totalTokens ?? 0, models: parsed?.models ?? [])
    }

    public static func mergeDailyUsages(_ days: [DailyUsage]) -> PeriodUsage {
        guard !days.isEmpty else { return PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0) }
        var totalCost = 0.0, unattrTok = 0, slots = ModelSlots()
        for day in days {
            totalCost += day.cost
            if day.models.isEmpty { unattrTok &+= day.totalTokens }
            else { for m in day.models { slots.add(classIndex(resolveClass(m.id)), inp: m.inputTokens, out: m.outputTokens, cr: m.cacheRead, cw: m.cacheWrite, msgs: m.messages, cost: m.cost) } }
        }
        let e = slots.emit()
        return PeriodUsage(cost: totalCost, models: e.models, totalMessages: e.totalMessages, totalTokens: e.totalTokens &+ unattrTok)
    }

    // MARK: Active time ("time" section / --time-year output, CE-13j guarded)

    @inline(__always) private static func parseInterval(_ entry: [Any]) -> ActiveInterval? {
        guard entry.count == 2 || entry.count == 3, let s = intVal(entry[0]), let e = intVal(entry[1]), s >= 0, s <= e, e <= 86_400 else { return nil }
        let model: String?
        if entry.count == 3, let raw = entry[2] as? String, !raw.isEmpty {
            switch raw {
            case "carbon", "argon", "neon", "hydrogen", "flash", "claude", "other": model = raw
            default: let t = raw.trimmingCharacters(in: .whitespacesAndNewlines); model = t.isEmpty ? nil : resolveClass(t).rawValue
            }
        } else { model = nil }
        return ActiveInterval(startSec: s, endSec: e, model: model)
    }

    public static func parseTimeSection(_ json: [String: Any]) -> TimeData? {
        guard let sec = json["time"] as? [String: Any], let gap = intVal(sec["gap_minutes"]), let daysRaw = sec["days"] as? [String: Any] else { return nil }
        var days: [String: DayTimeUsage] = [:]; days.reserveCapacity(daysRaw.count)
        for (k, v) in daysRaw {
            guard AppDate.isValidDayKey(k), let d = v as? [String: Any], let total = intVal(d["total_seconds"]),
                  total >= 0, total <= 86_400, let rawIvs = d["intervals"] else { continue }
            var ivs: [ActiveInterval] = []
            if let typed = rawIvs as? [[Any]] { ivs.reserveCapacity(typed.count); for e in typed { if let iv = parseInterval(e) { ivs.append(iv) } } }
            else if let arr = rawIvs as? [Any] { ivs.reserveCapacity(arr.count); for a in arr { if let e = a as? [Any], let iv = parseInterval(e) { ivs.append(iv) } } }
            else { continue }
            days[k] = DayTimeUsage(intervals: ivs, totalSeconds: total)
        }
        return TimeData(gapMinutes: gap, days: days)
    }

    public static func parseYearTime(_ json: [String: Any]) -> (year: Int, gapMinutes: Int, days: [String: Int])? {
        guard let year = intVal(json["year"]), let gap = intVal(json["gap_minutes"]), let daysRaw = json["days"] as? [String: Any] else { return nil }
        var days: [String: Int] = [:]; days.reserveCapacity(daysRaw.count)
        for (k, v) in daysRaw { if AppDate.isValidDayKey(k), let s = intVal(v), s >= 0, s <= 86_400 { days[k] = s } }
        return (year: year, gapMinutes: gap, days: days)
    }

    public static func mergeTimeData(base: TimeData?, override: TimeData?) -> TimeData? {
        guard var merged = base else { return override }
        guard let ov = override else { return base }
        merged.days.merge(ov.days) { _, o in o }; return merged
    }

    public static func encodeSnapshot(_ snapshot: MonthlySnapshot) -> Data? {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return try? e.encode(snapshot)
    }

    public static func decodeSnapshot(_ data: Data) -> MonthlySnapshot? {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return try? d.decode(MonthlySnapshot.self, from: data)
    }
}
