import Foundation

// MARK: - Pure Read-Only External Credential & Quota Decoders (AGYCore, Foundation-only)

public enum CredentialLocator {
    public static let baseService = "Claude Code-credentials"

    public static func candidateConfigDirs(envConfigDir: String?, home: String) -> [String] {
        var dirs: [String] = []
        if let env = CoreKit.nonEmpty(envConfigDir) {
            dirs.append((env as NSString).expandingTildeInPath)
        }
        dirs.append(AGYLocator.claudeRoot(home: home))
        return dirs.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public static func candidateCredentialFiles(envConfigDir: String?, home: String) -> [String] {
        candidateConfigDirs(envConfigDir: envConfigDir, home: home)
            .map { ($0 as NSString).appendingPathComponent(".credentials.json") }
    }

    public static func suffixedService(configDir: String, sha256Hex: (String) -> String) -> String {
        let hash = sha256Hex(configDir.precomposedStringWithCanonicalMapping)
        return "\(baseService)-\(hash.prefix(8))"
    }

    public static func candidateServices(envConfigDir: String?, home: String, sha256Hex: (String) -> String) -> [String] {
        let dirs = candidateConfigDirs(envConfigDir: envConfigDir, home: home)
        var services: [String] = []
        if let env = CoreKit.nonEmpty(envConfigDir) {
            services.append(suffixedService(configDir: (env as NSString).expandingTildeInPath, sha256Hex: sha256Hex))
        }
        services.append(baseService)
        services += dirs.map { suffixedService(configDir: $0, sha256Hex: sha256Hex) }
        return services.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public static func parseModDate(_ attributes: String) -> String? {
        for line in attributes.split(separator: "\n") where line.contains("\"mdat\"<timedate>=") {
            guard let r = line.range(of: #"\"[0-9]{14}Z"#, options: .regularExpression) else { return nil }
            return String(line[r].dropFirst())
        }
        return nil
    }

    public static func pickNewest(_ found: [(service: String, modDate: String?)]) -> String? {
        var best: (service: String, modDate: String)?
        for item in found {
            let date = item.modDate ?? ""
            if best == nil || date > best!.modDate { best = (item.service, date) }
        }
        return best?.service
    }
}

public enum KeychainCodec {
    public static func decodeSecurityValue(_ text: String) -> String? {
        let trimmed = CoreKit.trim(text)
        if trimmed.isEmpty { return nil }
        if let d = trimmed.data(using: .utf8), (try? JSONSerialization.jsonObject(with: d)) != nil {
            return trimmed
        }
        var hex = trimmed
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex = String(hex.dropFirst(2)) }
        guard hex.count % 2 == 0,
              hex.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil else {
            return trimmed
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return trimmed }
            bytes.append(b)
            i = j
        }
        return String(data: Data(bytes), encoding: .utf8)
    }
}

// MARK: - Codex Read-Only Local Quota Models & Parser

public struct CodexRateLimitWindow: Equatable, Sendable {
    public static let maxValidEpochSeconds: Double = 253_402_300_799.0 // 9999-12-31T23:59:59Z
    public static let maxWindowMinutes: Int = 525_600 * 10 // 10 years

    public let usedPercent: Double
    public let windowMinutes: Int
    public let resetsAtEpoch: Double?

    public var remainingPercent: Double { CoreKit.clamp(100.0 - usedPercent, 0.0, 100.0) }

    public static func sanitizeEpochSeconds(_ raw: Double?) -> Double? {
        guard let v = raw, v.isFinite, v > 0, v <= maxValidEpochSeconds else { return nil }
        return v
    }

    public init(usedPercent: Double, windowMinutes: Int, resetsAtEpoch: Double?) {
        self.usedPercent = CoreKit.clamp(usedPercent, 0.0, 100.0)
        self.windowMinutes = min(max(0, windowMinutes), Self.maxWindowMinutes)
        self.resetsAtEpoch = Self.sanitizeEpochSeconds(resetsAtEpoch)
    }
}

public struct CodexRateLimitEntry: Equatable, Sendable {
    public let limitId: String
    public let limitName: String?
    public let planType: String?
    public let primary: CodexRateLimitWindow?
    public let secondary: CodexRateLimitWindow?
    public let hasCredits: Bool
    public let unlimitedCredits: Bool
    public let creditBalance: Decimal?
    public let limitReasons: [CodexLimitReason]
    public let eventTimestamp: Double?
    public let isFallbackTimestamp: Bool

    public static let unnamedLimitIdPrefix = "__unnamed__"

    public static func canonicalLimitId(_ rawId: String?, limitName: String? = nil) -> String {
        if let explicit = CoreKit.nonEmpty(rawId)?.lowercased() {
            return explicit
        }
        if let name = CoreKit.nonEmpty(limitName) {
            let slug = name.lowercased()
                .split { !$0.isLetter && !$0.isNumber }
                .map(String.init)
                .joined(separator: "_")
            if !slug.isEmpty { return "\(unnamedLimitIdPrefix):\(slug)" }
        }
        return unnamedLimitIdPrefix
    }

    public init(
        limitId: String?,
        limitName: String? = nil,
        planType: String? = nil,
        primary: CodexRateLimitWindow? = nil,
        secondary: CodexRateLimitWindow? = nil,
        hasCredits: Bool = false,
        unlimitedCredits: Bool = false,
        creditBalance: Decimal? = nil,
        limitReasons: [CodexLimitReason] = [],
        eventTimestamp: Double? = nil,
        isFallbackTimestamp: Bool = false
    ) {
        let cleanName = CoreKit.nonEmpty(limitName)
        self.limitId = Self.canonicalLimitId(limitId, limitName: cleanName)
        self.limitName = cleanName
        self.planType = CoreKit.nonEmpty(planType)
        self.primary = primary
        self.secondary = secondary
        self.hasCredits = hasCredits
        self.unlimitedCredits = unlimitedCredits
        self.creditBalance = creditBalance.flatMap { $0.isFinite ? $0 : nil }
        self.limitReasons = limitReasons
        let cleanTs = CodexRateLimitWindow.sanitizeEpochSeconds(eventTimestamp)
        self.eventTimestamp = cleanTs
        self.isFallbackTimestamp = (cleanTs != nil) && isFallbackTimestamp
    }
}

public enum CodexLimitReason: Equatable, Sendable {
    case rateLimit(String)
    case spendControl
    case individual
}

public enum CodexQuotaParser {
    private static let tokenCountNeedle = Array("\"token_count\"".utf8)
    private static let rateLimitsNeedle = Array("\"rate_limits\"".utf8)

    public static func formatPlanTier(_ raw: String?) -> String? {
        guard let trimmed = CoreKit.nonEmpty(raw) else { return nil }
        let norm = trimmed.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        switch norm {
        case "plus", "chatgpt_plus":             return "ChatGPT Plus"
        case "pro", "chatgpt_pro":               return "ChatGPT Pro"
        case "team", "chatgpt_team":             return "ChatGPT Team"
        case "business", "chatgpt_business":     return "ChatGPT Business"
        case "enterprise", "chatgpt_enterprise": return "ChatGPT Enterprise"
        case "edu", "chatgpt_edu":               return "ChatGPT Edu"
        case "free", "chatgpt_free":             return "ChatGPT Free"
        case "go", "chatgpt_go":                 return "ChatGPT Go"
        default:
            if trimmed.lowercased().hasPrefix("chatgpt ") { return trimmed }
            let words = norm.split(separator: "_").filter { $0 != "chatgpt" }.map {
                $0.prefix(1).uppercased() + $0.dropFirst().lowercased()
            }
            return words.isEmpty ? trimmed : "ChatGPT " + words.joined(separator: " ")
        }
    }

    /// Parses `~/.codex/auth.json` strictly read-only, inspecting only JWT payload claims
    /// (`chatgpt_plan_type` & `email`) without retaining or logging any raw token string.
    public static func parseAuthJSON(_ data: Data) -> (planTier: String?, email: String?, hasAuth: Bool) {
        guard let root = CoreKit.jsonDict(data) else { return (nil, nil, false) }
        if let mode = CoreKit.nonEmptyStr(root, "auth_mode", "authMode")?.lowercased(),
           mode == "apikey" || mode == "api_key" || mode == "api-key" {
            return (nil, nil, false)
        }
        guard let tokens = CoreKit.dict(root, "tokens") else { return (nil, nil, false) }
        let idPayload = CoreKit.nonEmptyStr(tokens, "id_token").flatMap(decodeJWTPayload)
        let accessPayload = CoreKit.nonEmptyStr(tokens, "access_token").flatMap(decodeJWTPayload)
        let hasOAuthToken = CoreKit.nonEmptyStr(tokens, "id_token") != nil
            || CoreKit.nonEmptyStr(tokens, "access_token") != nil
        guard hasOAuthToken else { return (nil, nil, false) }

        let rawPlan = extractPlanType(fromJWTPayload: idPayload)
            ?? extractPlanType(fromJWTPayload: accessPayload)
        let email = extractEmail(fromJWTPayload: idPayload)
            ?? extractEmail(fromJWTPayload: accessPayload)
        return (planTier: formatPlanTier(rawPlan), email: email, hasAuth: true)
    }

    /// Scans a JSONL chunk for `event_msg` (`payload.type == "token_count"`) `payload.rate_limits` entries,
    /// returning the latest entry per normalized `limit_id`.
    public static func extractLatestRateLimits(fromJSONLChunk data: Data) -> [String: CodexRateLimitEntry] {
        guard !data.isEmpty else { return [:] }
        var latestById: [String: CodexRateLimitEntry] = [:]
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let n = raw.count
            var start = 0
            while start < n {
                var end = n
                if let nl = memchr(base.advanced(by: start), 0x0A, n &- start) {
                    end = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
                }
                var s = start, e = end
                start = end &+ 1
                while s < e && base[s] <= 0x20 { s &+= 1 }
                while e > s && base[e &- 1] <= 0x20 { e &-= 1 }
                guard e &- s >= 32, base[s] == 0x7B, base[e &- 1] == 0x7D else { continue }
                let slice = UnsafeBufferPointer(start: base.advanced(by: s), count: e &- s)
                guard containsBytes(slice, tokenCountNeedle), containsBytes(slice, rateLimitsNeedle) else { continue }
                let lineData = Data(bytes: base.advanced(by: s), count: e &- s)
                guard let entry = parseRateLimitLine(lineData) else { continue }
                if let prev = latestById[entry.limitId] {
                    if shouldReplace(existing: prev, with: entry) {
                        latestById[entry.limitId] = entry
                    }
                } else {
                    latestById[entry.limitId] = entry
                }
            }
        }
        return latestById
    }

    /// Merges two rate-limit maps by `limit_id`, always preferring the newer event timestamp.
    public static func mergeRateLimits(
        _ base: [String: CodexRateLimitEntry],
        with incoming: [String: CodexRateLimitEntry],
        incomingFallbackTimestamp: Double? = nil
    ) -> [String: CodexRateLimitEntry] {
        var out = base
        for (k, raw) in incoming {
            let entry: CodexRateLimitEntry = (raw.eventTimestamp != nil || incomingFallbackTimestamp == nil)
                ? raw
                : CodexRateLimitEntry(
                    limitId: raw.limitId, limitName: raw.limitName, planType: raw.planType,
                    primary: raw.primary, secondary: raw.secondary,
                    hasCredits: raw.hasCredits, unlimitedCredits: raw.unlimitedCredits,
                    creditBalance: raw.creditBalance, limitReasons: raw.limitReasons,
                    eventTimestamp: incomingFallbackTimestamp, isFallbackTimestamp: true
                )
            if let prev = out[k] {
                if shouldReplace(existing: prev, with: entry) { out[k] = entry }
            } else {
                out[k] = entry
            }
        }
        return out
    }

    /// Keep each limit's event intact. Never splice an older 5h reading into a weekly-only event.
    /// Only exact canonical `limit_id == "codex"` qualifies as `isMain`; prefixed scoped IDs (e.g. `codex_premium`) stay scoped.
    public static func buildCodexQuotaUsage(
        rateLimits: [String: CodexRateLimitEntry],
        authPlanTier: String? = nil,
        authEmail: String? = nil,
        hasAuth: Bool = false,
        now: Date = Date()
    ) -> CodexQuotaUsage? {
        guard !rateLimits.isEmpty || hasAuth else { return nil }
        let entries = rateLimits.values.sorted {
            if $0.eventTimestamp != $1.eventTimestamp { return ($0.eventTimestamp ?? 0) > ($1.eventTimestamp ?? 0) }
            return $0.limitId < $1.limitId
        }
        let main = rateLimits["codex"]
        let ordered = [main].compactMap { $0 } + entries.filter { $0.limitId != main?.limitId }
        var windows: [CodexQuotaUsage.Window] = []
        var reasons: [CodexLimitReason] = []
        for entry in ordered {
            let isMain = (entry.limitId == "codex")
            let name = isMain ? "Codex" : (entry.limitName ?? humanizeLimitId(entry.limitId))
            let sample = entry.eventTimestamp.map(Date.init(timeIntervalSince1970:))
            for (index, raw) in [entry.primary, entry.secondary].enumerated() {
                guard let raw, raw.windowMinutes > 0 else { continue }
                let reset = raw.resetsAtEpoch.map(Date.init(timeIntervalSince1970:))
                windows.append(.init(
                    limitId: entry.limitId, slot: index, displayName: name, isMain: isMain,
                    usedPercent: raw.usedPercent, windowMinutes: raw.windowMinutes,
                    resetAt: reset, sampledAt: sample, observation: .window(resetAt: reset, now: now),
                    isFallbackTimestamp: entry.isFallbackTimestamp
                ))
            }
            for reason in entry.limitReasons where !reasons.contains(reason) { reasons.append(reason) }
        }
        let credits = ordered.first { $0.unlimitedCredits || $0.hasCredits }
        let newestRealEntry = entries.first { $0.eventTimestamp != nil && !$0.isFallbackTimestamp }
        let newestSampledEntry = newestRealEntry ?? entries.first { $0.eventTimestamp != nil }
        let preferredSampleEntry: CodexRateLimitEntry? = {
            if let m = main, m.eventTimestamp != nil, !m.isFallbackTimestamp { return m }
            if let real = newestRealEntry { return real }
            if let m = main, m.eventTimestamp != nil { return m }
            return newestSampledEntry
        }()
        return CodexQuotaUsage(
            windows: windows,
            sampledAt: preferredSampleEntry?.eventTimestamp.map(Date.init(timeIntervalSince1970:)),
            planTier: formatPlanTier(main?.planType ?? entries.first?.planType),
            authPlanTier: CoreKit.nonEmpty(authPlanTier), accountEmail: CoreKit.nonEmpty(authEmail),
            credits: credits.map { $0.unlimitedCredits ? .unlimited : .metered($0.creditBalance) },
            limitReasons: reasons,
            isFallbackTimestamp: preferredSampleEntry?.isFallbackTimestamp ?? false
        )
    }

    // MARK: - Private Helpers

    private static func shouldReplace(existing: CodexRateLimitEntry, with incoming: CodexRateLimitEntry) -> Bool {
        // Prefer real event timestamps over file-mtime fallbacks regardless of newer file mtime (R2 P1-2).
        let existingIsReal = existing.eventTimestamp != nil && !existing.isFallbackTimestamp
        let incomingIsReal = incoming.eventTimestamp != nil && !incoming.isFallbackTimestamp
        if existingIsReal && !incomingIsReal { return false }
        if incomingIsReal && !existingIsReal { return true }
        switch (existing.eventTimestamp, incoming.eventTimestamp) {
        case let (e?, i?): return i >= e
        case (nil, _?):    return true
        case (_?, nil):    return false
        case (nil, nil):   return true
        }
    }

    private static func parseRateLimitLine(_ data: Data) -> CodexRateLimitEntry? {
        guard let root = CoreKit.jsonDict(data),
              CoreKit.str(root, "type") == "event_msg",
              let payload = CoreKit.dict(root, "payload"),
              CoreKit.str(payload, "type") == "token_count",
              let rl = CoreKit.dict(payload, "rate_limits") else { return nil }

        let primary = parseWindow(CoreKit.dict(rl, "primary"))
        let secondary = parseWindow(CoreKit.dict(rl, "secondary"))
        let credits = CoreKit.dict(rl, "credits")
        let hasCredits = CoreKit.flag(credits, "has_credits", "hasCredits") ?? false
        let unlimitedCredits = CoreKit.flag(credits, "unlimited") ?? false
        let balance = (CoreKit.nonEmptyStr(credits, "balance")
            ?? CoreKit.number(credits, "balance").map { String($0) }).flatMap { value -> Decimal? in
                guard let number = Double(value), number.isFinite else { return nil }
                return Decimal(string: value, locale: Locale(identifier: "en_US_POSIX"))
            }
        var reasons: [CodexLimitReason] = []
        if let type = triggeredValue(rl["rate_limit_reached_type"]) { reasons.append(.rateLimit(type)) }
        if triggeredValue(rl["spend_control_reached"]) != nil { reasons.append(.spendControl) }
        if triggeredValue(rl["individual_limit"]) != nil { reasons.append(.individual) }
        guard primary != nil || secondary != nil || hasCredits || unlimitedCredits || !reasons.isEmpty else { return nil }

        let eventTs: Double? = CoreKit.nonEmptyStr(root, "timestamp").flatMap { AppDate.parseISO8601($0)?.timeIntervalSince1970 }
            ?? CoreKit.number(root, "timestamp").flatMap(Self.parseNumericEpochSeconds)

        return CodexRateLimitEntry(
            limitId: CoreKit.nonEmptyStr(rl, "limit_id", "limitId"),
            limitName: CoreKit.nonEmptyStr(rl, "limit_name", "limitName"),
            planType: CoreKit.nonEmptyStr(rl, "plan_type", "planType"),
            primary: primary,
            secondary: secondary,
            hasCredits: hasCredits,
            unlimitedCredits: unlimitedCredits,
            creditBalance: balance,
            limitReasons: reasons,
            eventTimestamp: eventTs
        )
    }

    // A configured threshold or a nonempty dictionary is not evidence it was reached.
    private static func triggeredValue(_ value: Any?) -> String? {
        if let object = value as? [String: Any] {
            return triggeredValue(object["reached"] ?? object["limit_reached"] ?? object["is_reached"])
        }
        if let flag = value as? NSNumber { return flag.boolValue ? "true" : nil }
        guard let text = CoreKit.nonEmpty(value as? String) else { return nil }
        switch text.lowercased() {
        case "false", "off", "no", "none", "null", "nil", "not_reached", "[]", "{}": return nil
        default: return Double(text) == 0 ? nil : text
        }
    }

    private static func parseNumericEpochSeconds(_ num: Double) -> Double? {
        guard num.isFinite, num > 0 else { return nil }
        let seconds = num > 10_000_000_000 ? (num / 1000.0) : num
        return CodexRateLimitWindow.sanitizeEpochSeconds(seconds)
    }

    private static func parseWindow(_ dict: [String: Any]?) -> CodexRateLimitWindow? {
        guard let d = dict,
              let used = CoreKit.number(d, "used_percent", "usedPercent"),
              let wmRaw = CoreKit.number(d, "window_minutes", "windowMinutes") else { return nil }
        guard let wm = Int(exactly: wmRaw), wm > 0, wm <= CodexRateLimitWindow.maxWindowMinutes else { return nil }
        let resetEpoch: Double? = {
            if let num = CoreKit.number(d, "resets_at", "resetsAt") {
                return parseNumericEpochSeconds(num)
            }
            if let str = CoreKit.nonEmptyStr(d, "resets_at", "resetsAt") {
                return CodexRateLimitWindow.sanitizeEpochSeconds(AppDate.parseISO8601(str)?.timeIntervalSince1970)
            }
            return nil
        }()
        return CodexRateLimitWindow(usedPercent: used, windowMinutes: wm, resetsAtEpoch: resetEpoch)
    }

    private static func decodeJWTPayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem == 1 { return nil }
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: b64) else { return nil }
        return CoreKit.jsonDict(data)
    }

    private static func extractPlanType(fromJWTPayload payload: [String: Any]?) -> String? {
        guard let payload else { return nil }
        let authObj = CoreKit.dict(payload, "https://api.openai.com/auth")
        return CoreKit.nonEmptyStr(authObj, "chatgpt_plan_type", "plan_type")
            ?? CoreKit.nonEmptyStr(payload, "chatgpt_plan_type", "plan_type")
    }

    private static func extractEmail(fromJWTPayload payload: [String: Any]?) -> String? {
        guard let payload else { return nil }
        let profileObj = CoreKit.dict(payload, "https://api.openai.com/profile")
        let cand = CoreKit.nonEmptyStr(payload, "email")
            ?? CoreKit.nonEmptyStr(profileObj, "email")
        guard let e = cand, e.count >= 5, e.count <= 254, !e.contains(" "), !e.contains("\n"), !e.contains("/") else {
            return nil
        }
        let parts = e.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix(".") else {
            return nil
        }
        return e
    }

    private static func humanizeLimitId(_ rawId: String) -> String {
        let stripped: String
        if rawId == CodexRateLimitEntry.unnamedLimitIdPrefix {
            return "Limit"
        } else if rawId.hasPrefix("\(CodexRateLimitEntry.unnamedLimitIdPrefix):") {
            stripped = String(rawId.dropFirst(CodexRateLimitEntry.unnamedLimitIdPrefix.count + 1))
        } else {
            stripped = rawId
        }
        let tokens = stripped.lowercased().split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " }).map(String.init)
        let filtered = tokens.count > 1 && tokens.first == "codex" ? Array(tokens.dropFirst()) : tokens
        let words = filtered.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.isEmpty ? "Limit" : words.joined(separator: " ")
    }

    private static func containsBytes(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        let n = haystack.count, m = needle.count
        guard m > 0, n >= m else { return false }
        let first = needle[0]
        let limit = n &- m
        var i = 0
        while i <= limit {
            if haystack[i] == first {
                var j = 1
                while j < m && haystack[i &+ j] == needle[j] { j &+= 1 }
                if j == m { return true }
            }
            i &+= 1
        }
        return false
    }
}

// MARK: - Claude Code Read-Only Credential & Anthropic OAuth Usage Parser

public struct ClaudeParsedExtraUsage: Equatable, Sendable {
    public let enabled: Bool
    public let usedCredits: Double?
    public let monthlyLimit: Double?

    public init(enabled: Bool, usedCredits: Double?, monthlyLimit: Double?) {
        self.enabled = enabled
        self.usedCredits = usedCredits
        self.monthlyLimit = monthlyLimit
    }
}

public struct ClaudeParsedScopedLimit: Equatable, Sendable {
    public let id: String
    public let name: String
    public let percent: Double
    public let resetsAt: String?
    public let durationSeconds: TimeInterval?
    public let durationTag: String?

    public init(
        id: String,
        name: String,
        percent: Double,
        resetsAt: String?,
        durationSeconds: TimeInterval? = nil,
        durationTag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.percent = CoreKit.clamp(percent, 0.0, 100.0)
        self.resetsAt = CoreKit.nonEmpty(resetsAt)
        self.durationSeconds = durationSeconds
        self.durationTag = CoreKit.nonEmpty(durationTag)
    }
}

public struct ClaudeParsedQuotaUsage: Equatable, Sendable {
    public let fiveHour: (utilization: Double, resetsAt: String?)?
    public let sevenDay: (utilization: Double, resetsAt: String?)?
    public let sonnet7d: (utilization: Double, resetsAt: String?)?
    public let scopedLimits: [ClaudeParsedScopedLimit]
    public let extraUsage: ClaudeParsedExtraUsage?
    public let planTier: String?

    public static func == (lhs: ClaudeParsedQuotaUsage, rhs: ClaudeParsedQuotaUsage) -> Bool {
        lhs.fiveHour?.utilization == rhs.fiveHour?.utilization
            && lhs.fiveHour?.resetsAt == rhs.fiveHour?.resetsAt
            && lhs.sevenDay?.utilization == rhs.sevenDay?.utilization
            && lhs.sevenDay?.resetsAt == rhs.sevenDay?.resetsAt
            && lhs.sonnet7d?.utilization == rhs.sonnet7d?.utilization
            && lhs.sonnet7d?.resetsAt == rhs.sonnet7d?.resetsAt
            && lhs.scopedLimits == rhs.scopedLimits
            && lhs.extraUsage == rhs.extraUsage
            && lhs.planTier == rhs.planTier
    }
}

public enum ClaudeQuotaParser {
    public static func formatSubscriptionTier(_ raw: String?) -> String? {
        guard let trimmed = CoreKit.nonEmpty(raw) else { return nil }
        let norm = trimmed.lowercased().replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
        switch norm {
        case "max", "claude_max", "max_5x", "max_20x": return "Claude Max"
        case "pro", "claude_pro":                      return "Claude Pro"
        case "team", "claude_team":                    return "Claude Team"
        case "enterprise", "claude_enterprise":        return "Claude Enterprise"
        case "free", "claude_free":                    return "Claude Free"
        default:
            if trimmed.lowercased().hasPrefix("claude ") { return trimmed }
            let words = norm.split(separator: "_").filter { $0 != "claude" }.map {
                $0.prefix(1).uppercased() + $0.dropFirst().lowercased()
            }
            return words.isEmpty ? trimmed : "Claude " + words.joined(separator: " ")
        }
    }

    public static func parseCredentialsJSON(_ data: Data) -> (accessToken: String, expiresAtMs: Double?, subscriptionType: String?)? {
        guard let root = CoreKit.jsonDict(data),
              let oauth = CoreKit.dict(root, "claudeAiOauth"),
              let token = CoreKit.nonEmptyStr(oauth, "accessToken", "access_token") else { return nil }
        let rawExp = CoreKit.number(oauth, "expiresAt", "expires_at")
        let expiresAtMs: Double? = rawExp.flatMap { v -> Double? in
            guard v.isFinite, v > 0 else { return nil }
            let ms = v < 10_000_000_000 ? v * 1000.0 : v
            guard ms <= CodexRateLimitWindow.maxValidEpochSeconds * 1000.0 else { return nil }
            return ms
        }
        let subType = CoreKit.nonEmptyStr(oauth, "subscriptionType", "subscription_type")
        return (accessToken: token, expiresAtMs: expiresAtMs, subscriptionType: subType)
    }

    /// Strictly parses Anthropic `/api/oauth/usage` preserving explicit missing vs observed 0% semantics.
    public static func parseAnthropicUsage(
        _ data: Data,
        planTier: String? = nil
    ) -> ClaudeParsedQuotaUsage? {
        guard let root = CoreKit.jsonDict(data) else { return nil }

        func parseWindow(_ dict: [String: Any]?) -> (utilization: Double, resetsAt: String?)? {
            guard let d = dict, let u = CoreKit.number(d, "utilization", "percent") else { return nil }
            return (CoreKit.clamp(u, 0.0, 100.0), CoreKit.nonEmptyStr(d, "resets_at", "resetsAt"))
        }

        func scopedDuration(kind: String, group: String) -> (TimeInterval, String)? {
            if group == "weekly" || kind == "weekly_scoped" || kind == "weekly" || kind == "weekly_all" {
                return (QuotaPaceLogic.sevenDayWindowSeconds, "7D")
            }
            if group == "session" || kind == "session" || kind == "five_hour" {
                return (QuotaPaceLogic.fiveHourWindowSeconds, "5H")
            }
            return nil
        }

        var fiveHour = parseWindow(CoreKit.dict(root, "five_hour"))
        var sevenDay = parseWindow(CoreKit.dict(root, "seven_day"))
        let sonnet7d = parseWindow(CoreKit.dict(root, "seven_day_sonnet"))

        var scopedLimits: [ClaudeParsedScopedLimit] = []
        var seenIds = Set<String>()

        if let rawLimits = root["limits"] as? [Any] {
            for elem in rawLimits {
                guard let item = elem as? [String: Any] else { continue }
                let kind = CoreKit.nonEmptyStr(item, "kind")?.lowercased() ?? ""
                let group = CoreKit.nonEmptyStr(item, "group")?.lowercased() ?? ""
                let pct = CoreKit.number(item, "percent", "utilization")
                let resetsAt = CoreKit.nonEmptyStr(item, "resets_at", "resetsAt")

                if fiveHour == nil && CoreKit.dict(item, "scope") == nil && (kind == "session" || group == "session"), let pct {
                    fiveHour = (CoreKit.clamp(pct, 0.0, 100.0), resetsAt)
                }
                if sevenDay == nil && kind == "weekly_all" && CoreKit.dict(item, "scope") == nil, let pct {
                    sevenDay = (CoreKit.clamp(pct, 0.0, 100.0), resetsAt)
                }

                guard let scope = CoreKit.dict(item, "scope"),
                      let model = CoreKit.dict(scope, "model"),
                      let dispName = CoreKit.nonEmptyStr(model, "display_name", "displayName"),
                      let pct else { continue }
                let rawId = CoreKit.nonEmptyStr(model, "id") ?? sanitizeScopedId(dispName)
                guard !rawId.isEmpty, seenIds.insert(rawId).inserted else { continue }
                let dur = scopedDuration(kind: kind, group: group)
                scopedLimits.append(ClaudeParsedScopedLimit(
                    id: rawId,
                    name: dispName,
                    percent: pct,
                    resetsAt: resetsAt,
                    durationSeconds: dur?.0,
                    durationTag: dur?.1
                ))
            }
        }

        if let opus7d = parseWindow(CoreKit.dict(root, "seven_day_opus")),
           !scopedLimits.contains(where: { $0.id == "claude_opus_weekly" || $0.name.caseInsensitiveCompare("Opus") == .orderedSame }) {
            let id = "claude_opus_weekly"
            if seenIds.insert(id).inserted {
                scopedLimits.append(ClaudeParsedScopedLimit(
                    id: id,
                    name: "Opus",
                    percent: opus7d.utilization,
                    resetsAt: opus7d.resetsAt,
                    durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds,
                    durationTag: "7D"
                ))
            }
        }

        let extraUsage: ClaudeParsedExtraUsage? = CoreKit.dict(root, "extra_usage").map { ex in
            let enabled = CoreKit.flag(ex, "is_enabled", "enabled") ?? false
            let used = CoreKit.number(ex, "used_credits", "usedCredits").map(CoreKit.nonNeg)
            let limit = CoreKit.number(ex, "monthly_limit", "monthlyLimit").map(CoreKit.nonNeg)
            return ClaudeParsedExtraUsage(enabled: enabled, usedCredits: used, monthlyLimit: limit)
        }

        guard fiveHour != nil || sevenDay != nil || sonnet7d != nil || !scopedLimits.isEmpty || extraUsage != nil else {
            return nil
        }

        scopedLimits.sort { a, b in
            a.name != b.name ? a.name < b.name : a.id < b.id
        }

        return ClaudeParsedQuotaUsage(
            fiveHour: fiveHour,
            sevenDay: sevenDay,
            sonnet7d: sonnet7d,
            scopedLimits: scopedLimits,
            extraUsage: extraUsage,
            planTier: CoreKit.nonEmpty(planTier)
        )
    }

    public static func parseAnthropicUsageJSON(
        _ data: Data,
        planTier: String? = nil
    ) -> (
        fiveHour: (utilization: Double, resetsAt: String?),
        sevenDay: (utilization: Double, resetsAt: String?),
        sonnet7d: (utilization: Double, resetsAt: String?)?,
        scopedLimits: [(id: String, name: String, percent: Double, resetsAt: String?)],
        extraUsage: (enabled: Bool, usedCredits: Double?, monthlyLimit: Double?)?
    )? {
        guard let parsed = parseAnthropicUsage(data, planTier: planTier),
              let fh = parsed.fiveHour ?? parsed.sevenDay.map({ _ in (0.0, String?.none) }) else { return nil }
        let sd = parsed.sevenDay ?? (0.0, nil)
        return (
            fiveHour: fh,
            sevenDay: sd,
            sonnet7d: parsed.sonnet7d,
            scopedLimits: parsed.scopedLimits.map { ($0.id, $0.name, $0.percent, $0.resetsAt) },
            extraUsage: parsed.extraUsage.map { ($0.enabled, $0.usedCredits, $0.monthlyLimit) }
        )
    }

    private static func sanitizeScopedId(_ name: String) -> String {
        var out = ""
        var prevSep = false
        for sc in CoreKit.trim(name).lowercased().unicodeScalars {
            let v = sc.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.append(Character(sc))
                prevSep = false
            } else if !prevSep && !out.isEmpty {
                out.append("_")
                prevSep = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out
    }
}
