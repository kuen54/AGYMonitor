import Foundation

// Antigravity quota, plan & credits decoders: state.vscdb protobufs, Cloud Code PA JSON, Keychain & CLI logs.
public struct AGYModelQuotaBucket: Codable, Equatable, Sendable {
    public let id, title: String
    public let remainingFraction: Double
    public let resetAt: Date?
    public let modelClasses: [ModelClass]
    public var remainingPercent: Int { max(0, min(100, Int((remainingFraction * 100.0).rounded()))) }
    public var usedPercent: Int { max(0, min(100, 100 - remainingPercent)) }

    public init(id: String, title: String, remainingFraction: Double, resetAt: Date?, modelClasses: [ModelClass]) {
        (self.id, self.title, self.remainingFraction, self.resetAt, self.modelClasses) =
            (id, title, CoreKit.clamp01(remainingFraction), resetAt, modelClasses)
    }
}

public struct AGYDecodedUserStatus: Codable, Equatable, Sendable {
    public let email, planName: String?
    public let promptCredits, flowCredits, flexCredits: Int?
    public let buckets: [AGYModelQuotaBucket]

    public init(email: String? = nil, planName: String? = nil, promptCredits: Int? = nil, flowCredits: Int? = nil, flexCredits: Int? = nil, buckets: [AGYModelQuotaBucket] = []) {
        (self.email, self.planName, self.promptCredits, self.flowCredits, self.flexCredits, self.buckets) =
            (email, planName, promptCredits, flowCredits, flexCredits, buckets)
    }
}

public struct AGYCLIUsagePayload: Equatable, Sendable {
    public let buckets: [AGYModelQuotaBucket]
    public let accountEmail: String?
    public let planTier: String?

    public init(buckets: [AGYModelQuotaBucket] = [], accountEmail: String? = nil, planTier: String? = nil) {
        self.buckets = buckets
        self.accountEmail = CoreKit.nonEmpty(accountEmail)
        self.planTier = CoreKit.nonEmpty(planTier)
    }
}

public enum ProtobufWire {
    public enum Value: Equatable, Sendable { case varint(UInt64), fixed64(UInt64), lengthDelimited(Data), fixed32(UInt32) }
    public struct Field: Equatable, Sendable {
        public let number: Int
        public let value: Value
        public init(number: Int, value: Value) { (self.number, self.value) = (number, value) }
    }

    public struct Message: Equatable, Sendable {
        public let fields: [Field]
        public init(fields: [Field]) { self.fields = fields }

        public func varint(_ n: Int) -> UInt64? {
            for f in fields where f.number == n { if case .varint(let v) = f.value { return v } }
            return nil
        }
        public func float32(_ n: Int) -> Float? {
            for f in fields where f.number == n {
                if case .fixed32(let b) = f.value {
                    let v = Float(bitPattern: b)
                    if v.isFinite { return v }
                }
            }
            return nil
        }
        public func float64(_ n: Int) -> Double? {
            for f in fields where f.number == n {
                if case .fixed64(let b) = f.value {
                    let v = Double(bitPattern: b)
                    if v.isFinite { return v }
                }
            }
            return nil
        }
        public func floatingPoint(_ n: Int) -> Double? {
            float32(n).map { (Double($0) * 1_000_000.0).rounded() / 1_000_000.0 } ?? float64(n)
        }
        public func dataValues(_ n: Int) -> [Data] {
            fields.compactMap { f in
                guard f.number == n, case .lengthDelimited(let d) = f.value else { return nil }
                return d
            }
        }
        public func data(_ n: Int) -> Data? { dataValues(n).first }
        public func string(_ n: Int) -> String? { dataValues(n).lazy.compactMap(ProtobufWire.utf8PrintableString).first }
        public func submessage(_ n: Int) -> Message? { data(n).flatMap(ProtobufWire.parse) }
        public func submessages(_ n: Int) -> [Message] { dataValues(n).compactMap(ProtobufWire.parse) }
    }

    public static func parse(_ data: Data) -> Message? {
        data.withUnsafeBytes { raw -> Message? in
            let n = raw.count
            var (i, fields) = (0, [Field]())
            func readVarint() -> UInt64? {
                var (res, shift): (UInt64, UInt64) = (0, 0)
                while i < n && shift < 64 {
                    let b = raw[i]
                    i += 1
                    if shift == 63 && (b & 0xFE) != 0 { return nil }
                    res |= UInt64(b & 0x7F) << shift
                    if (b & 0x80) == 0 { return res }
                    shift += 7
                }
                return nil
            }
            func readLE(_ count: Int) -> UInt64? {
                guard i + count <= n else { return nil }
                var v: UInt64 = 0
                for k in 0..<count { v |= UInt64(raw[i + k]) << (k * 8) }
                i += count
                return v
            }
            while i < n {
                guard let tag = readVarint() else { return nil }
                let num = Int(tag >> 3)
                guard num >= 1 else { return nil }
                switch Int(tag & 0x07) {
                case 0:
                    guard let v = readVarint() else { return nil }
                    fields.append(Field(number: num, value: .varint(v)))
                case 1:
                    guard let v = readLE(8) else { return nil }
                    fields.append(Field(number: num, value: .fixed64(v)))
                case 2:
                    guard let rawLen = readVarint(), rawLen <= UInt64(n - i) else { return nil }
                    let len = Int(rawLen)
                    fields.append(Field(number: num, value: .lengthDelimited(len == 0 ? Data() : Data(bytes: raw.baseAddress!.advanced(by: i), count: len))))
                    i += len
                case 5:
                    guard let v = readLE(4) else { return nil }
                    fields.append(Field(number: num, value: .fixed32(UInt32(v))))
                default: return nil
                }
            }
            return Message(fields: fields)
        }
    }

    public static func utf8PrintableString(_ data: Data) -> String? {
        guard let s = String(data: data, encoding: .utf8),
              s.unicodeScalars.allSatisfy({
                  let v = $0.value
                  return !((v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D) || v == 0x7F)
              }) else { return nil }
        return s
    }

    public static func encodeVarint(_ value: UInt64) -> Data {
        var (v, out) = (value, Data())
        while v >= 0x80 {
            out.append(UInt8((v & 0x7F) | 0x80))
            v >>= 7
        }
        out.append(UInt8(v))
        return out
    }
    public static func encodeTag(fieldNumber: Int, wireType: Int) -> Data { encodeVarint(UInt64((fieldNumber << 3) | (wireType & 0x07))) }
    public static func encodeVarintField(_ fieldNumber: Int, _ value: UInt64) -> Data { encodeTag(fieldNumber: fieldNumber, wireType: 0) + encodeVarint(value) }
    public static func encodeFloat32Field(_ fieldNumber: Int, _ value: Float) -> Data { encodeFixed(fieldNumber, 5, UInt64(value.bitPattern), 4) }
    public static func encodeFloat64Field(_ fieldNumber: Int, _ value: Double) -> Data { encodeFixed(fieldNumber, 1, value.bitPattern, 8) }
    public static func encodeBytesField(_ fieldNumber: Int, _ bytes: Data) -> Data { encodeTag(fieldNumber: fieldNumber, wireType: 2) + encodeVarint(UInt64(bytes.count)) + bytes }
    public static func encodeStringField(_ fieldNumber: Int, _ text: String) -> Data { encodeBytesField(fieldNumber, Data(text.utf8)) }
    private static func encodeFixed(_ fieldNumber: Int, _ wireType: Int, _ bits: UInt64, _ byteCount: Int) -> Data {
        var out = encodeTag(fieldNumber: fieldNumber, wireType: wireType)
        for k in 0..<byteCount { out.append(UInt8((bits >> (k * 8)) & 0xFF)) }
        return out
    }
}

public enum AGYQuotaParser {
    private static let standardGemini5hIds: Set<String> = ["", "gemini", "gemini_5h", "1p", "1p_5h"]
    private static let standardGeminiWeeklyIds: Set<String> = ["gemini_weekly", "gemini_7d", "1p_weekly", "1p_7d"]
    private static let standardGeminiIds: Set<String> = standardGemini5hIds.union(standardGeminiWeeklyIds)
    private static let standardPartner5hIds: Set<String> = [
        "", "claude", "claude_5h", "claude_partner", "claude_partner_5h", "partner", "partner_5h", "3p", "3p_5h",
    ]
    private static let standardPartnerWeeklyIds: Set<String> = [
        "claude_weekly", "claude_7d", "claude_partner_weekly", "claude_partner_7d", "partner_weekly", "partner_7d", "3p_weekly", "3p_7d",
    ]
    private static let standardPartnerIds: Set<String> = standardPartner5hIds.union(standardPartnerWeeklyIds)

    private static func quotaPeriodTokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func nonStandardQuotaPeriodTag(_ text: String) -> String? {
        let tokens = quotaPeriodTokens(text)
        for (i, tok) in tokens.enumerated() {
            let next = (i + 1 < tokens.count) ? tokens[i + 1] : nil
            switch tok {
            case "biweekly", "fortnightly", "monthly", "daily", "hourly", "quarterly", "yearly", "annual",
                 "1d", "2d", "3d", "14d", "28d", "30d", "1h", "2h", "3h", "4h", "6h", "8h", "12h", "24h", "48h", "2w", "2wk", "4w", "4wk":
                return tok
            case "2" where next == "w" || next == "wk" || next == "week" || next == "weeks":
                return "2w"
            case "14" where next == "d" || next == "day" || next == "days":
                return "14d"
            case "30" where next == "d" || next == "day" || next == "days":
                return "30d"
            case "24" where next == "h" || next == "hr" || next == "hrs" || next == "hour" || next == "hours":
                return "24h"
            default:
                if let n = Int(tok), n > 0, let next {
                    if (next == "w" || next == "wk" || next == "week" || next == "weeks") && n != 1 { return "\(n)w" }
                    if (next == "d" || next == "day" || next == "days") && n != 7 { return "\(n)d" }
                    if (next == "h" || next == "hr" || next == "hrs" || next == "hour" || next == "hours") && n != 5 { return "\(n)h" }
                    if next == "mo" || next == "month" || next == "months" { return "\(n)mo" }
                }
            }
        }
        return nil
    }

    private static func isFiveHourQuotaPeriod(_ text: String) -> Bool {
        let tokens = quotaPeriodTokens(text)
        guard !tokens.isEmpty else { return false }
        for (i, tok) in tokens.enumerated() {
            let next = (i + 1 < tokens.count) ? tokens[i + 1] : nil
            if tok == "5h" || tok == "5hr" || tok == "5hrs" || tok == "session"
                || ((tok == "5" || tok == "five") && (next == "h" || next == "hr" || next == "hrs" || next == "hour" || next == "hours")) {
                return true
            }
        }
        return false
    }

    private static func hasExplicitNonStandardQuotaPeriod(_ text: String) -> Bool {
        nonStandardQuotaPeriodTag(text) != nil
    }

    /// Ensures a bucket with an explicit non-standard period (e.g. `bucketId="gemini", window="biweekly"`)
    /// never reuses a built-in 5H/7D canonical ID (R3 P0-1).
    private static func scopedBucketIdForNonStandardPeriod(sanId: String, periodTag: String, fallbackTitle: String) -> String {
        let base = sanId.isEmpty ? sanitizeBucketId(fallbackTitle) : sanId
        if base.isEmpty { return periodTag }
        if standardGeminiIds.contains(base) || standardPartnerIds.contains(base) {
            return "\(base)_\(periodTag)"
        }
        return base
    }

    private static func isWeeklyQuotaPeriod(_ text: String) -> Bool {
        let tokens = quotaPeriodTokens(text)
        guard !tokens.isEmpty else { return false }
        var sawWeekly = false
        var sawFiveHour = false
        for (i, tok) in tokens.enumerated() {
            let next = (i + 1 < tokens.count) ? tokens[i + 1] : nil
            if tok == "5h" || tok == "5hr" || tok == "5hrs"
                || ((tok == "5" || tok == "five") && (next == "h" || next == "hr" || next == "hrs" || next == "hour" || next == "hours")) {
                sawFiveHour = true
            } else if tok == "weekly" || tok == "week" || tok == "7d"
                || ((tok == "7" || tok == "seven") && (next == "d" || next == "day" || next == "days"))
                || (tok == "1" && (next == "w" || next == "wk" || next == "week")) {
                sawWeekly = true
            }
        }
        return sawWeekly && !sawFiveHour
    }

    public static func parseUserStatusValue(_ base64Wrapper: String) -> AGYDecodedUserStatus? {
        guard let u = unwrapUnifiedStateSync(base64Wrapper, expectedSentinel: "userStatusSentinelKey") else { return nil }
        if u.payload.isEmpty { return u.foundSentinel ? AGYDecodedUserStatus() : nil }
        guard let msg = ProtobufWire.parse(u.payload) else { return nil }
        let email = extractEmail(from: msg)
        let (planFromStatus, prompt, flow, flex) = extractPlanStatus(from: msg)
        let planName = formatPlanTier(extractUserTierName(from: msg) ?? planFromStatus)
        let buckets = aggregateModelQuotaSamples(extractModelQuotaSamples(from: msg))
        guard u.foundSentinel || email != nil || planName != nil || prompt != nil || flow != nil || flex != nil || !buckets.isEmpty else { return nil }
        return AGYDecodedUserStatus(email: email, planName: planName, promptCredits: prompt, flowCredits: flow, flexCredits: flex, buckets: buckets)
    }

    public static func parseModelCreditsValue(_ base64Wrapper: String) -> Int? {
        let trimmed = stripQuotes(CoreKit.trim(base64Wrapper))
        guard !trimmed.isEmpty else { return nil }
        if let n = Int(trimmed), n >= 0 { return n }
        guard let u = unwrapUnifiedStateSync(trimmed, expectedSentinel: "minimumCreditAmountForUsageKey") else { return nil }
        if u.payload.isEmpty { return u.foundSentinel ? 0 : nil }
        if let s = ProtobufWire.utf8PrintableString(u.payload).map(CoreKit.trim), let n = Int(s), n >= 0 { return n }
        guard let msg = ProtobufWire.parse(u.payload) else { return nil }
        if let v1 = msg.varint(1) { return Int(clamping: v1) }
        for f in msg.fields { if case .varint(let v) = f.value { return Int(clamping: v) } }
        for f in msg.fields {
            if case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d) {
                for sf in sub.fields { if case .varint(let v) = sf.value { return Int(clamping: v) } }
            }
        }
        return u.foundSentinel ? 0 : nil
    }

    public static func parseAvailableModelsJSON(_ data: Data) -> [AGYModelQuotaBucket] {
        guard let root = CoreKit.jsonDict(data) else { return [] }
        let explicit = parseQuotaSummaryBuckets(root)
        if !explicit.isEmpty { return explicit }
        var samples: [ModelQuotaSample] = []
        if let dict = root["models"] as? [String: Any] {
            for k in dict.keys.sorted() {
                if let e = dict[k] as? [String: Any], let s = parseJSONModelEntry(defaultId: k, entry: e) { samples.append(s) }
            }
        } else if let arr = root["models"] as? [[String: Any]] {
            samples = arr.compactMap { parseJSONModelEntry(defaultId: CoreKit.str($0, "name", "modelId", "id") ?? "", entry: $0) }
        }
        return aggregateModelQuotaSamples(samples)
    }

    public static func parseCLIUsagePayload(_ data: Data) -> AGYCLIUsagePayload {
        guard let root = CoreKit.jsonDict(data) else { return AGYCLIUsagePayload() }
        if let st = root["status"], (st as? String).map({ CoreKit.trim($0).uppercased() }) != "SUCCESS" {
            return AGYCLIUsagePayload()
        }
        let target: [String: Any]
        var metaDicts: [[String: Any]] = [root]
        if let cmdAny = root["command"] {
            guard let cmd = cmdAny as? [String: Any],
                  cmd["name"] == nil || (cmd["name"] as? String).map({ CoreKit.trim($0).lowercased() }) == "usage",
                  let cmdData = cmd["data"] as? [String: Any] else {
                return AGYCLIUsagePayload()
            }
            target = cmdData
            metaDicts = [cmdData, cmd, root]
        } else {
            target = root
        }

        // Expand nested account/user subdicts if present inside the current /usage output.
        var searchDicts: [[String: Any]] = []
        for d in metaDicts {
            searchDicts.append(d)
            for subKey in ["account", "user", "identity", "profile", "metadata"] {
                if let sub = d[subKey] as? [String: Any] { searchDicts.append(sub) }
            }
        }

        let email: String? = searchDicts.lazy.compactMap { d -> String? in
            for k in ["accountEmail", "account_email", "userEmail", "user_email", "email"] {
                if let s = CoreKit.nonEmpty(d[k] as? String), looksLikeEmail(s) { return s }
            }
            return nil
        }.first

        let tier: String? = searchDicts.lazy.compactMap { d -> String? in
            for k in ["planTier", "plan_tier", "planName", "plan_name", "paidTier", "currentTier", "userTier", "user_tier", "tier"] {
                if let t = extractTierString(d[k]).flatMap(formatPlanTier) { return t }
            }
            return nil
        }.first

        return AGYCLIUsagePayload(
            buckets: parseQuotaSummaryBuckets(target),
            accountEmail: email,
            planTier: tier
        )
    }

    public static func parseCLIUsageJSON(_ data: Data) -> [AGYModelQuotaBucket] {
        parseCLIUsagePayload(data).buckets
    }

    public static func hasGeminiWeeklyBucket(_ buckets: [AGYModelQuotaBucket]) -> Bool { buckets.contains { $0.id == "gemini_weekly" } }

    public static func mergeLiveQuotaBuckets(
        availableModelsData: Data?, quotaSummaryData: Data?, aicodeQuotaData: Data? = nil, cliUsageData: Data? = nil
    ) -> [AGYModelQuotaBucket] {
        let modelBuckets = availableModelsData.map(parseAvailableModelsJSON) ?? []
        let summaryBuckets = quotaSummaryData.map(parseAvailableModelsJSON) ?? []
        let cliBuckets = cliUsageData.map(parseCLIUsageJSON) ?? []
        var aicodeBuckets = aicodeQuotaData.map(parseAvailableModelsJSON) ?? []
        if (modelBuckets + summaryBuckets + cliBuckets).contains(where: { $0.id == "gemini" && $0.remainingFraction < 0.999 })
            && aicodeBuckets.contains(where: { $0.id == "gemini" && $0.remainingFraction >= 0.999 }) {
            aicodeBuckets.removeAll { ($0.id == "gemini" || $0.id == "gemini_weekly") && $0.remainingFraction >= 0.999 }
        }
        var merged: [String: (bucket: AGYModelQuotaBucket, rank: Int)] = [:]
        for (src, rank) in [(modelBuckets, 0), (aicodeBuckets, 1), (summaryBuckets, 2), (cliBuckets, 2)] {
            for b in src { mergeBucket(b, rank: rank, into: &merged) }
        }
        return merged.values.map(\.bucket).sorted(by: bucketSortOrder)
    }

    public static func parseGoKeyringAuthPayload(_ raw: String) -> (accessToken: String?, expiry: Date?, email: String?)? {
        guard var text = CoreKit.nonEmpty(raw) else { return nil }
        if let hex = decodeHexUTF8IfNeeded(text) { text = CoreKit.trim(hex) }
        let jsonData: Data? = text.hasPrefix("go-keyring-base64:") ? decodeBase64Strict(String(text.dropFirst(18))) : text.data(using: .utf8)
        guard let data = jsonData, let dict = CoreKit.jsonDict(data) else { return nil }
        let tok = dict["token"] as? [String: Any]
        let accessToken = CoreKit.nonEmptyStr(tok, "access_token", "accessToken") ?? CoreKit.nonEmptyStr(dict, "access_token", "accessToken")
        let expiry = (CoreKit.str(tok, "expiry") ?? CoreKit.str(dict, "expiry")).flatMap { AppDate.parseISO8601($0) }
        let email = CoreKit.nonEmptyStr(dict, "id_token_email", "email")
        return (accessToken != nil || email != nil) ? (accessToken, expiry, email) : nil
    }

    public static func isDesktopAuthTokenFresh(fileModifiedAt: Date?, now: Date = Date(), maxAgeSeconds: TimeInterval = 3300) -> Bool {
        guard let m = fileModifiedAt, maxAgeSeconds.isFinite, maxAgeSeconds > 0 else { return false }
        let age = now.timeIntervalSince(m)
        return age >= -300 && age <= maxAgeSeconds
    }

    public static func extractDesktopOAuthAccessToken(from rawJSON: String, fileModifiedAt: Date?, now: Date = Date(), maxAgeSeconds: TimeInterval = 3300) -> String? {
        guard let obj = CoreKit.jsonDict(rawJSON),
              let token = ["accessToken", "access_token", "apiKey", "oauthToken"].compactMap({ CoreKit.nonEmpty(obj[$0] as? String) }).first(where: { $0.hasPrefix("ya29.") }) else { return nil }
        for key in ["expiry", "expiryDate", "expiry_date", "expiresAt", "expires_at"] {
            if let s = obj[key] as? String, let d = AppDate.parseISO8601(s) { return d > now.addingTimeInterval(30) ? token : nil }
            if let v = CoreKit.number(obj, key), v > 0 {
                return Date(timeIntervalSince1970: v > 10_000_000_000 ? v / 1000.0 : v) > now.addingTimeInterval(30) ? token : nil
            }
        }
        return isDesktopAuthTokenFresh(fileModifiedAt: fileModifiedAt, now: now, maxAgeSeconds: maxAgeSeconds) ? token : nil
    }

    public static func extractUnifiedStateSyncAccessToken(
        _ rawValue: String,
        fileModifiedAt: Date? = nil,
        now: Date? = nil,
        maxAgeSeconds: TimeInterval = 3300
    ) -> String? {
        guard let trimmed = CoreKit.nonEmpty(rawValue),
              let outerData = decodeBase64Strict(trimmed),
              let outerMsg = ProtobufWire.parse(outerData) else { return nil }

        var payloads: [Data] = []
        if let hit = findSentinel(in: outerMsg, sentinel: "oauthTokenInfoSentinelKey", depth: 2), !hit.isEmpty {
            payloads.append(hit)
        }
        collectUnifiedSyncValuePayloads(in: outerMsg, depth: 2, into: &payloads)
        if payloads.isEmpty {
            payloads.append(outerData)
        }

        for payload in payloads {
            if let tok = extractOAuthAccessToken(fromPayload: payload, fileModifiedAt: fileModifiedAt, now: now, maxAgeSeconds: maxAgeSeconds) {
                return tok
            }
        }
        return nil
    }

    private static func isValidGoogleAccessToken(_ raw: String?) -> Bool {
        guard let s = CoreKit.nonEmpty(raw), s.hasPrefix("ya29."), s.count >= 12 else { return false }
        return s.unicodeScalars.allSatisfy { v in v.value > 0x20 && v.value < 0x7F }
    }

    private static func collectUnifiedSyncValuePayloads(in msg: ProtobufWire.Message, depth: Int, into out: inout [Data]) {
        if let f1 = msg.string(1), f1.lowercased().contains("key"),
           let p = extractValuePayload(from: msg), !p.isEmpty {
            out.append(p)
        }
        guard depth > 0 else { return }
        for f in msg.fields {
            if case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d) {
                collectUnifiedSyncValuePayloads(in: sub, depth: depth - 1, into: &out)
            }
        }
    }

    private static func extractOAuthAccessToken(
        fromPayload payload: Data,
        fileModifiedAt: Date?,
        now: Date?,
        maxAgeSeconds: TimeInterval
    ) -> String? {
        if let msg = ProtobufWire.parse(payload) {
            let candidate: String? = {
                if let f1 = CoreKit.nonEmpty(msg.string(1)), isValidGoogleAccessToken(f1) { return f1 }
                for f in msg.fields {
                    if case .lengthDelimited(let d) = f.value,
                       let s = CoreKit.nonEmpty(ProtobufWire.utf8PrintableString(d)),
                       isValidGoogleAccessToken(s) {
                        return s
                    }
                }
                return nil
            }()
            if let token = candidate {
                guard let now else { return token }
                let expiry = msg.data(4).flatMap(decodeProtoTimestamp)
                    ?? msg.fields.lazy.compactMap { f -> Date? in
                        guard f.number >= 2, case .lengthDelimited(let d) = f.value else { return nil }
                        return decodeProtoTimestamp(d)
                    }.first
                if let exp = expiry {
                    return exp > now.addingTimeInterval(30) ? token : nil
                }
                return isDesktopAuthTokenFresh(fileModifiedAt: fileModifiedAt, now: now, maxAgeSeconds: maxAgeSeconds) ? token : nil
            }
        }

        if let str = CoreKit.nonEmpty(ProtobufWire.utf8PrintableString(payload)) {
            if isValidGoogleAccessToken(str) {
                guard let now else { return str }
                return isDesktopAuthTokenFresh(fileModifiedAt: fileModifiedAt, now: now, maxAgeSeconds: maxAgeSeconds) ? str : nil
            }
            if str.hasPrefix("{") {
                if let now {
                    return extractDesktopOAuthAccessToken(from: str, fileModifiedAt: fileModifiedAt, now: now, maxAgeSeconds: maxAgeSeconds)
                }
                if let obj = CoreKit.jsonDict(str),
                   let token = ["accessToken", "access_token", "apiKey", "oauthToken"]
                       .compactMap({ CoreKit.nonEmpty(obj[$0] as? String) })
                       .first(where: { isValidGoogleAccessToken($0) }) {
                    return token
                }
            }
        }
        return nil
    }

    public static func parseCLILogAccountInfo(_ logText: String) -> (email: String?, tier: String?) {
        var (email, tier) = (String?.none, String?.none)
        for sub in logText.split(separator: "\n") {
            let line = String(sub)
            if let e = extractEmailFromLogLine(line) {
                if let prev = email, prev.caseInsensitiveCompare(e) != .orderedSame {
                    tier = nil
                }
                email = e
            }
            if let t = extractTierFromLogLine(line) { tier = formatPlanTier(t) }
        }
        return (email, tier)
    }

    public static func parseLoadCodeAssistJSON(_ data: Data) -> (tier: String?, projectId: String?) {
        guard let root = CoreKit.jsonDict(data) else { return (nil, nil) }
        let rawTier = extractTierString(root["paidTier"]) ?? extractTierString(root["currentTier"]) ?? (root["userTier"] as? String)
        let project = CoreKit.nonEmptyStr(root, "cloudaicompanionProject") ?? CoreKit.nonEmptyStr(root["cloudaicompanionProject"] as? [String: Any], "id")
        return (formatPlanTier(rawTier), project)
    }

    public static func parseAGYModelsOutput(_ output: String) -> [(id: String, displayName: String, modelClass: ModelClass)] {
        output.split(separator: "\n").compactMap { sub in
            let line = CoreKit.trim(String(sub))
            guard !line.isEmpty else { return nil }
            let parts = line.split(separator: "\t", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            let id = parts[0]
            guard !id.isEmpty, !id.contains(" ") else { return nil }
            let display = (parts.count > 1 && !parts[1].isEmpty) ? parts[1] : id
            return (id, display, ModelClass.classify("\(id) \(display)"))
        }
    }

    public static func formatPlanTier(_ raw: String?) -> String? {
        guard let trimmed = CoreKit.nonEmpty(raw) else { return nil }
        let norm = trimmed.uppercased().replacingOccurrences(of: "-", with: "_")
        switch norm {
        case "G1_PRO_TIER", "G1_PRO_LITE_TIER", "GOOGLE_ONE_AI_PRO", "GOOGLE_AI_PRO": return "Google AI Pro"
        case "G1_ULTRA_TIER", "G1_ULTRA_LITE_TIER", "GOOGLE_ONE_AI_ULTRA", "GOOGLE_AI_ULTRA": return "Google AI Ultra"
        case "FREE_TIER", "STANDARD_TIER_FREE", "TEAMS_TIER_FREE", "FREE": return "Free"
        case "ENTERPRISE_AGENT_TIER", "ENTERPRISE_TIER", "TEAMS_TIER_ENTERPRISE", "ENTERPRISE": return "Enterprise"
        case "TEAMS_TIER_PRO", "PRO_TIER": return "Pro"
        case "TEAMS_TIER_TEAMS", "TEAMS_TIER": return "Teams"
        default:
            if trimmed == trimmed.uppercased() && norm.contains("_") {
                let words = norm.split(separator: "_").filter { $0 != "TIER" && $0 != "TEAMS" }.map {
                    $0 == "G1" ? "Google AI" : ($0 == "AI" ? "AI" : $0.prefix(1).uppercased() + $0.dropFirst().lowercased())
                }
                let joined = words.joined(separator: " ")
                return joined.isEmpty ? trimmed : joined
            }
            return trimmed
        }
    }

    private static func decodeHexUTF8IfNeeded(_ raw: String) -> String? {
        guard !raw.hasPrefix("{"), !raw.hasPrefix("go-keyring-base64:"), raw.count >= 4, raw.count % 2 == 0 else { return nil }
        let b = Array(raw.utf8)
        func nib(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: c - 48
            case 65...70: c - 55
            case 97...102: c - 87
            default: nil
            }
        }
        var out = Data(capacity: b.count / 2)
        for i in stride(from: 0, to: b.count, by: 2) {
            guard let hi = nib(b[i]), let lo = nib(b[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
        }
        return String(data: out, encoding: .utf8)
    }
    private static func stripQuotes(_ s: String) -> String { (s.count >= 2 && s.first == "\"" && s.last == "\"") ? String(s.dropFirst().dropLast()) : s }
    private static func decodeBase64Strict(_ raw: String) -> Data? {
        let stripped = stripQuotes(raw).components(separatedBy: .whitespacesAndNewlines).joined()
        guard !stripped.isEmpty else { return nil }
        var std = stripped.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard std.unicodeScalars.allSatisfy({
            let v = $0.value
            return (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || (v >= 48 && v <= 57) || v == 43 || v == 47 || v == 61
        }) else { return nil }
        let rem = std.count % 4
        if rem == 1 { return nil }
        if rem > 0 { std += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: std)
    }

    private static func unwrapUnifiedStateSync(_ wrapper: String, expectedSentinel: String) -> (foundSentinel: Bool, payload: Data)? {
        guard let outerData = decodeBase64Strict(wrapper), let outerMsg = ProtobufWire.parse(outerData) else { return nil }
        if let hit = findSentinel(in: outerMsg, sentinel: expectedSentinel, depth: 2) { return (true, hit) }
        if let f1 = outerMsg.string(1), f1.lowercased().contains("key"), let p = extractValuePayload(from: outerMsg) { return (true, p) }
        return (false, outerData)
    }
    private static func findSentinel(in msg: ProtobufWire.Message, sentinel: String, depth: Int) -> Data? {
        let hasSentinel = msg.fields.contains {
            guard case .lengthDelimited(let d) = $0.value else { return false }
            return ProtobufWire.utf8PrintableString(d) == sentinel
        }
        if hasSentinel { return extractValuePayload(from: msg) ?? Data() }
        guard depth > 0 else { return nil }
        for f in msg.fields {
            if case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d),
               let hit = findSentinel(in: sub, sentinel: sentinel, depth: depth - 1) { return hit }
        }
        return nil
    }
    private static func extractValuePayload(from entryMsg: ProtobufWire.Message) -> Data? {
        for d in entryMsg.dataValues(2) {
            if d.isEmpty { return Data() }
            if let vm = ProtobufWire.parse(d) {
                if vm.fields.isEmpty { return Data() }
                if let b64 = vm.string(1) {
                    if b64.isEmpty { return Data() }
                    if let dec = decodeBase64Strict(b64) { return dec }
                }
                for vf in vm.fields {
                    if case .lengthDelimited(let vd) = vf.value, let s = ProtobufWire.utf8PrintableString(vd), let dec = decodeBase64Strict(s), !dec.isEmpty { return dec }
                }
                return d
            }
            if let s = ProtobufWire.utf8PrintableString(d), let dec = decodeBase64Strict(s) { return dec }
            return d
        }
        return nil
    }

    private static func looksLikeEmail(_ s: String) -> Bool {
        let t = CoreKit.trim(s)
        guard t.count >= 5, t.count <= 254, !t.contains(" "), !t.contains("/"), !t.contains("\n") else { return false }
        let p = t.split(separator: "@", omittingEmptySubsequences: false)
        return p.count == 2 && !p[0].isEmpty && p[1].contains(".") && !p[1].hasPrefix(".") && !p[1].hasSuffix(".")
    }
    private static func extractEmail(from m: ProtobufWire.Message) -> String? {
        if let f7 = m.string(7), looksLikeEmail(f7) { return CoreKit.trim(f7) }
        for f in m.fields {
            if case .lengthDelimited(let d) = f.value, let s = ProtobufWire.utf8PrintableString(d), looksLikeEmail(s) { return CoreKit.trim(s) }
        }
        return nil
    }
    private static func parseResetTime(_ raw: String?) -> Date? {
        AppDate.parseISO8601(raw).flatMap { $0.timeIntervalSince1970 > 86_400 ? $0 : nil }
    }
    private static func decodeProtoTimestamp(_ data: Data) -> Date? {
        if let str = ProtobufWire.utf8PrintableString(data), let iso = parseResetTime(str) { return iso }
        guard let msg = ProtobufWire.parse(data), !msg.fields.isEmpty, msg.fields.allSatisfy({ $0.number <= 2 }),
              let sec = msg.varint(1), (1_577_836_800...4_102_444_800).contains(sec) else { return nil }
        let nanos = msg.varint(2) ?? 0
        return nanos < 1_000_000_000 ? Date(timeIntervalSince1970: Double(sec) + Double(nanos) / 1_000_000_000.0) : nil
    }

    private static func extractPlanStatus(from m: ProtobufWire.Message) -> (String?, Int?, Int?, Int?) {
        var cands: [ProtobufWire.Message] = m.submessage(8).map { [$0] } ?? []
        for f in m.fields where f.number != 8 && f.number != 33 {
            if case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d), sub.submessages(1).count <= 1,
               [2, 3, 5].contains(where: { sub.data($0).flatMap(decodeProtoTimestamp) != nil }) { cands.append(sub) }
        }
        for p in cands {
            let name = p.submessage(1).flatMap { $0.string(2) ?? $0.string(1) ?? $0.string(3) }
            let alt = p.varint(2) != nil || (p.varint(3) != nil && p.data(2) == nil)
            let (prompt, flow) = (p.varint(alt ? 2 : 4).map { Int(clamping: $0) }, p.varint(alt ? 3 : 5).map { Int(clamping: $0) })
            let flex = (alt ? p.varint(4) : (p.varint(6) ?? p.varint(7))).map { Int(clamping: $0) }
            if name != nil || prompt != nil || flow != nil || flex != nil { return (name, prompt, flow, flex) }
        }
        return (nil, nil, nil, nil)
    }

    private static func extractUserTierName(from m: ProtobufWire.Message) -> String? {
        for f in m.fields where f.number >= 10 && f.number != 33 {
            guard case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d), let id = sub.string(1).map(CoreKit.trim) else { continue }
            let low = id.lowercased()
            if low.contains("tier") || low.hasPrefix("g1-") || low.contains("ultra") || low.contains("pro") {
                if let disp = CoreKit.nonEmpty(sub.string(2)), disp.count <= 48, !looksLikeEmail(disp) { return disp }
                return id
            }
        }
        return nil
    }

    private struct ModelQuotaSample {
        let modelIdentifier: String
        let explicitBucketId, explicitBucketTitle: String?
        let remainingFraction: Double
        let resetAt: Date?
    }

    private static func extractModelQuotaSamples(from m: ProtobufWire.Message) -> [ModelQuotaSample] {
        var cfgs = m.submessage(33)?.submessages(1) ?? []
        if cfgs.isEmpty {
            for f in m.fields where f.number != 8 {
                guard case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d) else { continue }
                let nested = sub.submessages(1)
                if nested.contains(where: { extractSingleModelConfig($0) != nil }) { cfgs += nested }
                else if extractSingleModelConfig(sub) != nil { cfgs.append(sub) }
            }
        }
        return cfgs.compactMap(extractSingleModelConfig)
    }

    private static func extractSingleModelConfig(_ cfg: ProtobufWire.Message) -> ModelQuotaSample? {
        let names = [cfg.string(1), cfg.submessage(2)?.string(1) ?? cfg.string(2)].compactMap { ($0?.isEmpty == false) ? $0 : nil }
        guard !names.isEmpty else { return nil }
        let combined = names.joined(separator: " ")
        if let q15 = cfg.submessage(15), let dec = decodeQuotaInfo(q15, strict: false) {
            return ModelQuotaSample(modelIdentifier: combined, explicitBucketId: dec.bucketName, explicitBucketTitle: nil, remainingFraction: dec.remaining, resetAt: dec.resetAt)
        }
        for f in cfg.fields where f.number >= 3 && f.number != 15 {
            guard case .lengthDelimited(let d) = f.value, let sub = ProtobufWire.parse(d), let dec = decodeQuotaInfo(sub, strict: true) else { continue }
            return ModelQuotaSample(modelIdentifier: combined, explicitBucketId: dec.bucketName, explicitBucketTitle: nil, remainingFraction: dec.remaining, resetAt: dec.resetAt)
        }
        return nil
    }

    private static func decodeQuotaInfo(_ q: ProtobufWire.Message, strict: Bool) -> (remaining: Double, resetAt: Date?, bucketName: String?)? {
        if strict && q.fields.contains(where: { $0.number > 4 }) { return nil }
        let rawRem = q.floatingPoint(1)
        if let r = rawRem, r < -0.001 || r > 1.001 { return nil }
        let resetAt = q.data(2).flatMap(decodeProtoTimestamp)
        if strict && q.data(2) != nil && resetAt == nil { return nil }
        let bucket = q.string(3)
        if let r = rawRem {
            if strict && resetAt == nil {
                let valid = q.fields.allSatisfy { f in
                    if f.number == 1 {
                        if case .fixed32 = f.value { return true }
                        if case .fixed64 = f.value { return true }
                        return false
                    }
                    return f.number == 3
                }
                guard valid else { return nil }
            }
            return (CoreKit.clamp01(r), resetAt, bucket)
        }
        if let resetAt {
            if strict && !q.fields.allSatisfy({ $0.number == 2 || $0.number == 3 }) { return nil }
            return (0, resetAt, bucket)
        }
        return nil
    }

    private static func parseJSONModelEntry(defaultId: String, entry: [String: Any]) -> ModelQuotaSample? {
        let low = CoreKit.trim(defaultId).lowercased()
        guard !low.hasPrefix("chat_"), !low.hasPrefix("tab_") else { return nil }
        let ident = "\(defaultId) \(CoreKit.str(entry, "displayName", "display_name", "label") ?? "")".trimmingCharacters(in: .whitespaces)
        guard !ident.isEmpty, let qInfo = CoreKit.dict(entry, "quotaInfo", "quota_info") else { return nil }
        let rawRem = CoreKit.number(qInfo, "remainingFraction", "remaining_fraction")
        let resetAt = parseResetTime(CoreKit.str(qInfo, "resetTime", "reset_time"))
        guard rawRem != nil || resetAt != nil else { return nil }
        return ModelQuotaSample(modelIdentifier: ident, explicitBucketId: CoreKit.str(entry, "quotaBucketName", "quota_bucket_name") ?? CoreKit.str(qInfo, "bucketName"), explicitBucketTitle: nil, remainingFraction: CoreKit.clamp01(rawRem ?? 0), resetAt: resetAt)
    }

    private static func humanizeSubTierBucketId(_ sanitizedId: String, isWeekly: Bool) -> String {
        var (base, suffix) = ([String](), isWeekly ? "Weekly" : String?.none)
        for tok in sanitizedId.split(separator: "_").map(String.init) {
            if tok == "weekly" || tok == "week" { suffix = "Weekly" }
            else if tok == "5h" || tok == "5hr" { suffix = "5h" }
            else { base.append(["wtu", "ai", "gpt", "oss", "api"].contains(tok) ? tok.uppercased() : tok.prefix(1).uppercased() + tok.dropFirst()) }
        }
        let joined = base.joined(separator: " ")
        return joined.isEmpty ? sanitizedId : (suffix.map { "\(joined) · \($0)" } ?? joined)
    }

    private static func sanitizeBucketId(_ rawId: String) -> String {
        var (out, lastSep) = ("", false)
        for sc in CoreKit.trim(rawId).lowercased().unicodeScalars {
            let v = sc.value
            if (v >= 97 && v <= 122) || (v >= 48 && v <= 57) {
                out.append(Character(sc))
                lastSep = false
            } else if !lastSep && !out.isEmpty {
                out.append("_")
                lastSep = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out
    }

    /// Strict total-order merge key (authoritative summary tier -> permille-quantized remaining -> unused rank -> earliest reset -> rank -> exact remaining) eliminates cycles and prevents heuristic per-model buckets from clobbering authoritative summary buckets.
    private static func bucketPreferenceKey(_ b: AGYModelQuotaBucket, rank: Int) -> (Int, Int, Int, Double, Int, Double) {
        let authoritative = rank >= 2 ? 0 : 1
        let rem = CoreKit.clamp01(b.remainingFraction)
        let q = Int((rem * 1000.0).rounded())
        let resetSec = b.resetAt.map(\.timeIntervalSince1970).flatMap { $0.isFinite ? $0 : nil } ?? .infinity
        return (authoritative, q, q >= 999 ? -rank : 0, resetSec, -rank, rem)
    }

    private static func mergeBucket(_ candidate: AGYModelQuotaBucket, rank: Int, into merged: inout [String: (bucket: AGYModelQuotaBucket, rank: Int)]) {
        guard let existing = merged[candidate.id] else {
            merged[candidate.id] = (candidate, rank)
            return
        }
        let cWins = bucketPreferenceKey(candidate, rank: rank) < bucketPreferenceKey(existing.bucket, rank: existing.rank)
        let (winner, loser, winRank) = cWins ? (candidate, existing.bucket, rank) : (existing.bucket, candidate, existing.rank)
        let combined = (winner.remainingFraction < 0.999 && winner.resetAt == nil && loser.resetAt != nil)
            ? AGYModelQuotaBucket(id: winner.id, title: winner.title, remainingFraction: winner.remainingFraction, resetAt: loser.resetAt, modelClasses: winner.modelClasses)
            : winner
        merged[candidate.id] = (combined, winRank)
    }

    private static func parseQuotaSummaryBuckets(_ root: [String: Any]) -> [AGYModelQuotaBucket] {
        let sRoot = CoreKit.dict(root, "quotaSummary", "quota_summary") ?? root
        var entries: [(groupTitle: String, groupDesc: String, bucket: [String: Any])] = []
        for g in (sRoot["groups"] as? [[String: Any]]) ?? [] {
            let (t, d) = (CoreKit.str(g, "displayName", "display_name", "name") ?? "", (g["description"] as? String) ?? "")
            for b in (g["buckets"] as? [[String: Any]]) ?? [] { entries.append((t, d, b)) }
        }
        if entries.isEmpty {
            for b in (sRoot["buckets"] as? [[String: Any]]) ?? []
            where CoreKit.str(b, "bucketId", "bucket_id", "window", "refreshWindowLabel", "refresh_window_label") != nil || (b["id"] is String && b["model"] == nil) {
                entries.append(("", "", b))
            }
        }
        guard !entries.isEmpty else { return [] }

        var merged: [String: (bucket: AGYModelQuotaBucket, rank: Int)] = [:]
        for entry in entries {
            let b = entry.bucket
            if (b["disabled"] as? Bool) == true { continue }
            let rawId = CoreKit.trim(CoreKit.str(b, "bucketId", "bucket_id", "id") ?? "")
            let rawTitle = CoreKit.trim(CoreKit.str(b, "displayName", "display_name", "name", "title") ?? "")
            guard !rawId.isEmpty || !rawTitle.isEmpty else { continue }
            let rawRem = CoreKit.number(b, "remainingFraction", "remaining_fraction")
            let resetAt = parseResetTime(CoreKit.str(b, "resetTime", "reset_time"))
            guard rawRem != nil || resetAt != nil else { continue }

            let win = (CoreKit.str(b, "window", "refreshWindowLabel", "refresh_window_label") ?? "").lowercased()
            let (lowId, sanId, lowTitle) = (rawId.lowercased(), sanitizeBucketId(rawId), rawTitle.lowercased())
            let periodProbe = "\(win) \(rawId) \(rawTitle)"
            let explicitUnknownWinTag: String? = {
                guard !win.isEmpty, !isFiveHourQuotaPeriod(win), !isWeeklyQuotaPeriod(win) else { return nil }
                let sanWin = sanitizeBucketId(win)
                return sanWin.isEmpty ? nil : sanWin
            }()
            let nonStandardTag = nonStandardQuotaPeriodTag(periodProbe) ?? explicitUnknownWinTag
            let nonStandardPeriod = nonStandardTag != nil
            let isWeekly = !nonStandardPeriod && isWeeklyQuotaPeriod(periodProbe)
            let probe = "\(entry.groupTitle) \(entry.groupDesc) \(rawId) \(rawTitle)".lowercased()
            let isGemini = probe.contains("gemini") || lowId.hasPrefix("1p")
            let isClaudeOrGPT = ["claude", "gpt", "partner", "anthropic"].contains(where: probe.contains) || lowId.hasPrefix("3p")

            let (cid, ctitle, classes): (String, String, [ModelClass])
            if isGemini && !isClaudeOrGPT {
                if standardGeminiIds.contains(sanId) && !nonStandardPeriod {
                    (cid, ctitle, classes) = (isWeekly ? "gemini_weekly" : "gemini", isWeekly ? "Gemini · Weekly" : "Gemini Models", ModelClass.allCases.filter(\.isGeminiFamily))
                } else {
                    let gLow = CoreKit.trim(entry.groupTitle).lowercased()
                    let genericG = gLow.isEmpty || gLow == "gemini" || gLow == "gemini models" || gLow == "1p"
                    let genericT = lowTitle.isEmpty || lowTitle == "weekly" || lowTitle == "5h" || lowTitle.contains("limit remaining") || lowTitle == "weekly limit" || lowTitle == "five hour limit"
                    let outId = nonStandardTag.map { scopedBucketIdForNonStandardPeriod(sanId: sanId, periodTag: $0, fallbackTitle: rawTitle) }
                        ?? (sanId.isEmpty ? sanitizeBucketId(rawTitle) : sanId)
                    let baseTitle = (!genericG ? CoreKit.nonEmpty(entry.groupTitle) : nil) ?? (!genericT ? CoreKit.nonEmpty(rawTitle) : nil) ?? humanizeSubTierBucketId(outId, isWeekly: isWeekly)
                    let title = (nonStandardTag != nil && !baseTitle.lowercased().contains(nonStandardTag!))
                        ? "\(baseTitle) · \(nonStandardTag!.prefix(1).uppercased() + nonStandardTag!.dropFirst())"
                        : baseTitle
                    let bCls = ModelClass.classify("\(rawId) \(rawTitle)")
                    let inf = bCls.isGeminiFamily ? bCls : ModelClass.classify(probe)
                    (cid, ctitle, classes) = (outId, title, inf.isGeminiFamily ? [inf] : ModelClass.allCases.filter(\.isGeminiFamily))
                }
            } else if isClaudeOrGPT {
                if standardPartnerIds.contains(sanId) && !nonStandardPeriod {
                    (cid, ctitle, classes) = (isWeekly ? "claude_partner_weekly" : "claude_partner", isWeekly ? "Claude & GPT · Weekly" : "Claude & GPT · 5h", [.claude, .other])
                } else {
                    let gLow = CoreKit.trim(entry.groupTitle).lowercased()
                    let genericG = gLow.isEmpty || gLow == "claude" || gLow == "claude and gpt models" || gLow == "3p"
                    let genericT = lowTitle.isEmpty || lowTitle == "weekly" || lowTitle == "5h" || lowTitle.contains("limit remaining")
                    let outId = nonStandardTag.map { scopedBucketIdForNonStandardPeriod(sanId: sanId, periodTag: $0, fallbackTitle: rawTitle) }
                        ?? (sanId.isEmpty ? sanitizeBucketId(rawTitle) : sanId)
                    let baseTitle = (!genericG ? CoreKit.nonEmpty(entry.groupTitle) : nil) ?? (!genericT ? CoreKit.nonEmpty(rawTitle) : nil) ?? humanizeSubTierBucketId(outId, isWeekly: isWeekly)
                    let title = (nonStandardTag != nil && !baseTitle.lowercased().contains(nonStandardTag!))
                        ? "\(baseTitle) · \(nonStandardTag!.prefix(1).uppercased() + nonStandardTag!.dropFirst())"
                        : baseTitle
                    (cid, ctitle, classes) = (outId, title, [.claude, .other])
                }
            } else {
                let fb = canonicalBucketMetadata(rawId: rawId, rawTitle: rawTitle, classes: [])
                let outId = nonStandardTag.map { scopedBucketIdForNonStandardPeriod(sanId: fb.id, periodTag: $0, fallbackTitle: fb.title) } ?? fb.id
                (cid, ctitle, classes) = (outId, fb.title, fb.defaultClasses)
            }
            mergeBucket(AGYModelQuotaBucket(id: cid, title: ctitle, remainingFraction: CoreKit.clamp01(rawRem ?? 0), resetAt: resetAt, modelClasses: classes), rank: 1, into: &merged)
        }
        return merged.values.map(\.bucket).sorted(by: bucketSortOrder)
    }

    private static func isExplicitPartnerModelIdentifier(_ lowerIdentifier: String) -> Bool {
        ["claude", "opus", "sonnet", "haiku", "anthropic", "gpt", "openai", "partner"].contains(where: lowerIdentifier.contains)
    }

    private static func aggregateModelQuotaSamples(_ samples: [ModelQuotaSample]) -> [AGYModelQuotaBucket] {
        guard !samples.isEmpty else { return [] }
        struct Accum {
            var rawId: String
            var rawTitle: String?
            var minRem: Double
            var earliest: Date?
            var classes: Set<ModelClass>
        }
        var groups: [String: Accum] = [:]
        for s in samples {
            let cls = ModelClass.classify(s.modelIdentifier)
            let lowIdent = s.modelIdentifier.lowercased()
            let key: String? = {
                if let exp = CoreKit.nonEmpty(s.explicitBucketId)?.lowercased() {
                    let san = sanitizeBucketId(exp)
                    let periodProbe = "\(exp) \(s.explicitBucketTitle ?? "")"
                    if let nonStd = nonStandardQuotaPeriodTag(periodProbe) {
                        return scopedBucketIdForNonStandardPeriod(sanId: san, periodTag: nonStd, fallbackTitle: s.explicitBucketTitle ?? exp)
                    }
                    let titleIsWeekly = s.explicitBucketTitle.map(isWeeklyQuotaPeriod) == true
                    if standardGeminiWeeklyIds.contains(san) { return "gemini_weekly" }
                    if standardGemini5hIds.contains(san) { return titleIsWeekly ? "gemini_weekly" : "gemini" }
                    if standardPartnerWeeklyIds.contains(san) { return "claude_partner_weekly" }
                    if standardPartner5hIds.contains(san) { return titleIsWeekly ? "claude_partner_weekly" : "claude_partner" }
                    return san.isEmpty ? exp : san
                }
                if cls.isGeminiFamily || lowIdent.contains("gemini") { return "gemini" }
                if cls == .claude || isExplicitPartnerModelIdentifier(lowIdent) { return "claude_partner" }
                return nil
            }()
            guard let key else { continue }
            let recordClass = ((key == "gemini" || key == "gemini_weekly") && cls == .other) ? nil : cls
            if var g = groups[key] {
                g.minRem = min(g.minRem, s.remainingFraction)
                if let r = s.resetAt { g.earliest = g.earliest.map { min($0, r) } ?? r }
                if let rc = recordClass { g.classes.insert(rc) }
                groups[key] = g
            } else {
                groups[key] = Accum(rawId: key, rawTitle: s.explicitBucketTitle, minRem: s.remainingFraction, earliest: s.resetAt, classes: recordClass.map { [$0] } ?? [])
            }
        }
        return groups.values.map { g in
            let ordered = ModelClass.allCases.filter(g.classes.contains)
            let meta = canonicalBucketMetadata(rawId: g.rawId, rawTitle: g.rawTitle ?? "", classes: ordered)
            return AGYModelQuotaBucket(id: meta.id, title: meta.title, remainingFraction: g.minRem, resetAt: g.earliest, modelClasses: ordered.isEmpty ? meta.defaultClasses : ordered)
        }.sorted(by: bucketSortOrder)
    }

    private static func canonicalBucketMetadata(rawId: String, rawTitle: String, classes: [ModelClass]) -> (id: String, title: String, defaultClasses: [ModelClass]) {
        let sanId = sanitizeBucketId(rawId)
        let probe = "\(rawId) \(rawTitle)".lowercased()
        if let nonStd = nonStandardQuotaPeriodTag(probe) {
            let outId = scopedBucketIdForNonStandardPeriod(sanId: sanId, periodTag: nonStd, fallbackTitle: rawTitle)
            return (outId, rawTitle.isEmpty ? rawId : rawTitle, classes)
        }
        if standardGeminiWeeklyIds.contains(sanId) {
            return ("gemini_weekly", rawTitle.isEmpty ? "Gemini · Weekly" : rawTitle, ModelClass.allCases.filter(\.isGeminiFamily))
        }
        if standardPartnerWeeklyIds.contains(sanId) {
            return ("claude_partner_weekly", rawTitle.isEmpty ? "Claude & GPT · Weekly" : rawTitle, [.claude, .other])
        }
        if standardGemini5hIds.contains(sanId) && (sanId != "" || probe.contains("gemini") || (!classes.isEmpty && classes.allSatisfy(\.isGeminiFamily))) {
            return ("gemini", rawTitle.isEmpty ? "Gemini Models" : rawTitle, ModelClass.allCases.filter(\.isGeminiFamily))
        }
        if standardPartner5hIds.contains(sanId) && (sanId != "" || probe.contains("claude") || probe.contains("partner") || probe.contains("anthropic") || (!classes.isEmpty && classes.allSatisfy { !$0.isGeminiFamily })) {
            return ("claude_partner", rawTitle.isEmpty ? "Claude & Partner" : rawTitle, [.claude, .other])
        }
        let id = rawId.isEmpty ? sanitizeBucketId(rawTitle) : (sanId.isEmpty ? rawId : sanId)
        // Do NOT default unknown scoped buckets (e.g., veo_custom) to [.other] (R2 P0-2).
        return (id, rawTitle.isEmpty ? rawId : rawTitle, classes)
    }

    private static func bucketSortOrder(_ a: AGYModelQuotaBucket, _ b: AGYModelQuotaBucket) -> Bool {
        let order = ["gemini": 0, "gemini_weekly": 1, "claude_partner": 2, "claude_partner_weekly": 3]
        let (ra, rb) = (order[a.id] ?? 4, order[b.id] ?? 4)
        return ra != rb ? ra < rb : a.id < b.id
    }

    private static func extractTierString(_ any: Any?) -> String? {
        if let s = any as? String, !s.isEmpty { return s }
        return CoreKit.str(any as? [String: Any], "name", "id", "tierId")
    }
    private static let emailRegex = try? NSRegularExpression(pattern: #"(?:email|account|user_email)\s*(?:=|:|"\s*:\s*")\s*"?([A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,})"?"#, options: [.caseInsensitive])
    private static let tierKeyValueRegex = try? NSRegularExpression(pattern: #"(?:currentTier|userTier|user_tier|paidTier|planTier)\s*(?:=|:|"\s*:\s*")\s*"?([A-Za-z0-9_\- ]{2,40})"?"#)
    private static let knownTierTokenRegex = try? NSRegularExpression(pattern: #"\b(G1_PRO_TIER|G1_ULTRA_TIER|FREE_TIER|ENTERPRISE_AGENT_TIER|GOOGLE_ONE_AI_PRO|GOOGLE_ONE_AI_ULTRA)\b"#, options: [.caseInsensitive])

    private static func firstGroup(_ regex: NSRegularExpression?, in line: String) -> String? {
        let ns = line as NSString
        guard let m = regex?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
    private static func extractEmailFromLogLine(_ line: String) -> String? {
        guard line.contains("@"), let c = firstGroup(emailRegex, in: line), looksLikeEmail(c) else { return nil }
        return c
    }
    private static func extractTierFromLogLine(_ line: String) -> String? {
        if let c = firstGroup(tierKeyValueRegex, in: line).map(CoreKit.trim), !c.isEmpty, c.lowercased() != "null", c.lowercased() != "nil" { return c }
        return firstGroup(knownTierTokenRegex, in: line)
    }
}
