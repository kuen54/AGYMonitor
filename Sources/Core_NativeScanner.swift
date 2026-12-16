import Foundation

// MARK: - Pure Zero-Python Native Usage Scanner Contracts & Reducers (AGYCore, Foundation-only)

public enum NativePricingSource: String, Codable, Equatable, Sendable {
    case fallback = "fallback"
    case litellm = "litellm"
}

public struct NativeTokenRates: Codable, Equatable, Hashable, Sendable {
    public let inputPerM: Double
    public let outputPerM: Double
    public let cacheWritePerM: Double
    public let cacheReadPerM: Double

    public init(inputPerM: Double, outputPerM: Double, cacheWritePerM: Double, cacheReadPerM: Double) {
        self.inputPerM = inputPerM
        self.outputPerM = outputPerM
        self.cacheWritePerM = cacheWritePerM
        self.cacheReadPerM = cacheReadPerM
    }

    @inline(__always)
    public func costUSD(input: Int, output: Int, cacheWrite: Int, cacheRead: Int) -> Double {
        Double(input) * (inputPerM * 1e-6)
            + Double(output) * (outputPerM * 1e-6)
            + Double(cacheWrite) * (cacheWritePerM * 1e-6)
            + Double(cacheRead) * (cacheReadPerM * 1e-6)
    }
}

public struct NativePricingCatalog: Equatable, Sendable {
    public static let cacheTTLSeconds: Double = 86_400
    public static let backoffTTLSeconds: Double = 3_600
    public static let litellmURLString = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"

    public static let fallbackClassPricing: [ModelClass: NativeTokenRates] = [
        .carbon:   NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20),
        .argon:    NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20),
        .neon:     NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.15),
        .hydrogen: NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.075),
        .flash:    NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.15),
        .claude:   NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.30),
        .other:    NativeTokenRates(inputPerM: 0.15, outputPerM: 0.60,  cacheWritePerM: 0.1875, cacheReadPerM: 0.0375),
    ]

    /// Ordered family wildcard patterns matching `reference_scanner.py` `FALLBACK_FAMILY_PRICING` (25 entries).
    public static let fallbackFamilyPricing: [(pattern: String, rates: NativeTokenRates)] = [
        ("gemini-4-hydrogen*",              NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.075)),
        ("gemini-flash-worker-agy*",        NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.075)),
        ("gemini-pro-orchestrator-neon*",   NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.15)),
        ("gemini-4-neon*",                  NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.15)),
        ("gemini-pro-orchestrator-argon*",  NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20)),
        ("gemini-4-argon*",                 NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20)),
        ("gemini-4-carbon*",                NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20)),
        ("gemini-pro-orchestrator*",        NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20)),
        ("gemini-3.8-flash-lite*",          NativeTokenRates(inputPerM: 0.50, outputPerM: 3.00,  cacheWritePerM: 0.625,  cacheReadPerM: 0.05)),
        ("gemini-3.8-flash*",               NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875,  cacheReadPerM: 0.15)),
        ("gemini-3.5-flash-lite*",          NativeTokenRates(inputPerM: 0.30, outputPerM: 2.50,  cacheWritePerM: 0.375,  cacheReadPerM: 0.03)),
        ("gemini-3.5-flash*",               NativeTokenRates(inputPerM: 1.50, outputPerM: 9.00,  cacheWritePerM: 1.875,  cacheReadPerM: 0.15)),
        ("gemini-3*-pro*",                  NativeTokenRates(inputPerM: 2.00, outputPerM: 12.00, cacheWritePerM: 2.50,   cacheReadPerM: 0.20)),
        ("gemini-2.5-pro*",                 NativeTokenRates(inputPerM: 1.25, outputPerM: 10.00, cacheWritePerM: 1.5625, cacheReadPerM: 0.125)),
        ("gemini-2.5-flash-lite*",          NativeTokenRates(inputPerM: 0.10, outputPerM: 0.40,  cacheWritePerM: 0.125,  cacheReadPerM: 0.01)),
        ("gemini-2.5-flash*",               NativeTokenRates(inputPerM: 0.30, outputPerM: 2.50,  cacheWritePerM: 0.375,  cacheReadPerM: 0.03)),
        ("gemini-*-pro*",                   NativeTokenRates(inputPerM: 2.00, outputPerM: 12.00, cacheWritePerM: 2.50,   cacheReadPerM: 0.20)),
        ("gemini-*-ultra*",                 NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20)),
        ("gemini-*-flash-lite*",            NativeTokenRates(inputPerM: 0.30, outputPerM: 1.50,  cacheWritePerM: 0.375,  cacheReadPerM: 0.03)),
        ("gemini-*-flash*",                 NativeTokenRates(inputPerM: 0.75, outputPerM: 3.75,  cacheWritePerM: 0.9375, cacheReadPerM: 0.075)),
        ("claude-opus-5-5*",                NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,   cacheReadPerM: 0.20)),
        ("claude-opus-*",                   NativeTokenRates(inputPerM: 5.00, outputPerM: 25.00, cacheWritePerM: 6.25,   cacheReadPerM: 0.50)),
        ("claude-sonnet-*",                 NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,   cacheReadPerM: 0.30)),
        ("claude-haiku-*",                  NativeTokenRates(inputPerM: 1.00, outputPerM: 5.00,  cacheWritePerM: 1.25,   cacheReadPerM: 0.10)),
        ("gpt-oss-*",                       NativeTokenRates(inputPerM: 0.15, outputPerM: 0.60,  cacheWritePerM: 0.1875, cacheReadPerM: 0.0375)),
    ]

    public static let agyModelAliases: [String: String] = [
        "gemini-flash-worker-agy": "gemini-4-hydrogen",
        "gemini-pro-orchestrator-neon": "gemini-4-neon",
        "gemini-pro-orchestrator-argon": "gemini-4-argon",
        "gemini-pro-orchestrator": "gemini-4-carbon",
    ]

    public static let standardListPriceFloors: [String: NativeTokenRates] = [
        "gemini-4-carbon":   NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,  cacheReadPerM: 0.20),
        "gemini-4-argon":    NativeTokenRates(inputPerM: 4.00, outputPerM: 20.00, cacheWritePerM: 5.00,  cacheReadPerM: 0.20),
        "gemini-4-neon":     NativeTokenRates(inputPerM: 3.00, outputPerM: 15.00, cacheWritePerM: 3.75,  cacheReadPerM: 0.15),
        "gemini-4-hydrogen": NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875, cacheReadPerM: 0.075),
        "gemini-3.8-flash":  NativeTokenRates(inputPerM: 1.50, outputPerM: 7.50,  cacheWritePerM: 1.875, cacheReadPerM: 0.15),
    ]

    private static let providerHeads: Set<String> = [
        "gemini", "google", "vertex_ai", "anthropic", "bedrock",
        "openai", "azure_ai", "openrouter", "together_ai", "groq",
    ]

    private static let lookupPrefixes: [String] = [
        "", "gemini/", "vertex_ai/", "anthropic/", "bedrock/", "openai/",
        "openrouter/", "openrouter/openai/", "groq/openai/", "together_ai/openai/",
    ]

    private static let modifierSuffixes: [String] = [
        "-tiered", "-xhigh", "-high", "-medium", "-low", "-minimal",
    ]

    /// Content signature for process-local replay caches, including provider-specific rates.
    public var replaySignature: Int {
        var hasher = Hasher()
        hasher.combine(source.rawValue)
        hasher.combine(classPricing)
        hasher.combine(litellmEntries)
        return hasher.finalize()
    }
    public let source: NativePricingSource
    public let classPricing: [ModelClass: NativeTokenRates]
    public let litellmEntries: [String: NativeTokenRates]

    public static let fallback = NativePricingCatalog(
        source: .fallback,
        classPricing: fallbackClassPricing,
        litellmEntries: [:]
    )

    public init(source: NativePricingSource, classPricing: [ModelClass: NativeTokenRates], litellmEntries: [String: NativeTokenRates] = [:]) {
        self.source = source
        self.classPricing = classPricing
        self.litellmEntries = litellmEntries
    }

    /// Exact Python `fnmatch.fnmatchcase` matcher supporting `*`, `?`, `[seq]`, and `[!seq]`.
    public static func fnmatchCase(_ name: String, pattern: String) -> Bool {
        let s = Array(name.unicodeScalars)
        let p = Array(pattern.unicodeScalars)
        let sLen = s.count
        let pLen = p.count
        var si = 0
        var pi = 0
        var starPi = -1
        var starSi = 0

        while si < sLen {
            if pi < pLen {
                let pc = p[pi]
                if pc == "*" {
                    starPi = pi
                    starSi = si
                    pi &+= 1
                    continue
                }
                if pc == "?" {
                    si &+= 1
                    pi &+= 1
                    continue
                }
                if pc == "[" {
                    if let (matched, nextPi) = matchBracketClass(s[si], pattern: p, openIndex: pi) {
                        if matched {
                            si &+= 1
                            pi = nextPi
                            continue
                        }
                    } else if s[si] == "[" {
                        si &+= 1
                        pi &+= 1
                        continue
                    }
                } else if pc == s[si] {
                    si &+= 1
                    pi &+= 1
                    continue
                }
            }
            if starPi != -1 {
                pi = starPi &+ 1
                starSi &+= 1
                si = starSi
                continue
            }
            return false
        }
        while pi < pLen && p[pi] == "*" { pi &+= 1 }
        return pi == pLen
    }

    private static func matchBracketClass(_ ch: UnicodeScalar, pattern p: [UnicodeScalar], openIndex: Int) -> (matched: Bool, nextIndex: Int)? {
        let n = p.count
        var j = openIndex &+ 1
        var negate = false
        if j < n && p[j] == "!" {
            negate = true
            j &+= 1
        }
        let contentStart = j
        if j < n && p[j] == "]" { j &+= 1 }
        while j < n && p[j] != "]" { j &+= 1 }
        guard j < n else { return nil } // Unclosed '[' -> match '[' literally
        let closeIdx = j
        var found = false
        var k = contentStart
        while k < closeIdx {
            if k &+ 2 < closeIdx && p[k &+ 1] == "-" {
                let lo = p[k]
                let hi = p[k &+ 2]
                if lo <= hi && ch >= lo && ch <= hi { found = true }
                k &+= 3
            } else {
                if ch == p[k] { found = true }
                k &+= 1
            }
        }
        return (negate ? !found : found, closeIdx &+ 1)
    }

    /// Exact `_candidate_model_names` expansion matching `reference_scanner.py` lines 386-404.
    public static func candidateModelNames(_ modelStr: String) -> [String] {
        let s = modelStr.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return [] }
        var out: [String] = []
        out.reserveCapacity(6)
        @inline(__always) func add(_ v: String) {
            if !v.isEmpty && !out.contains(v) { out.append(v) }
        }
        add(s)

        var bare = stripBracketSuffix(s)
        if let atIdx = bare.firstIndex(of: "@") {
            bare = String(bare[..<atIdx])
        }
        bare = stripVersionSuffix(bare)
        add(bare)

        while let slashIdx = bare.firstIndex(of: "/") {
            let head = bare[..<slashIdx].lowercased()
            if providerHeads.contains(head) {
                bare = String(bare[bare.index(after: slashIdx)...])
            } else {
                break
            }
        }
        add(bare)

        let noMod = stripModifierSuffixes(bare)
        add(noMod)

        if let alias = agyModelAliases[noMod.lowercased()] {
            add(alias)
        }
        if bare.lowercased().contains("claude") {
            add(bare.replacingOccurrences(of: ".", with: "-"))
            add(noMod.replacingOccurrences(of: ".", with: "-"))
        }
        return out
    }

    private static func stripBracketSuffix(_ s: String) -> String {
        guard s.hasSuffix("]") else { return s }
        let scalars = Array(s.unicodeScalars)
        var i = scalars.count - 2
        var wordCount = 0
        while i >= 0 {
            let sc = scalars[i]
            if sc == "[" {
                return wordCount > 0 ? String(String.UnicodeScalarView(scalars[..<i])) : s
            }
            if isRegexWordScalar(sc) {
                wordCount &+= 1
                i &-= 1
            } else {
                return s
            }
        }
        return s
    }

    @inline(__always)
    private static func isRegexWordScalar(_ sc: UnicodeScalar) -> Bool {
        let v = sc.value
        if v < 128 {
            return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122) || v == 95
        }
        return sc.properties.isAlphabetic || sc.properties.numericType != nil || sc.properties.generalCategory == .connectorPunctuation
    }

    private static func stripVersionSuffix(_ s: String) -> String {
        // Matches `-v\d+:\d+$`
        let bytes = Array(s.utf8)
        let n = bytes.count
        var i = n - 1
        var rightDigits = 0
        while i >= 0 && bytes[i] >= 48 && bytes[i] <= 57 { rightDigits &+= 1; i &-= 1 }
        guard rightDigits > 0, i >= 0, bytes[i] == 58 else { return s } // ':'
        i &-= 1
        var leftDigits = 0
        while i >= 0 && bytes[i] >= 48 && bytes[i] <= 57 { leftDigits &+= 1; i &-= 1 }
        guard leftDigits > 0, i >= 1, bytes[i] == 118, bytes[i - 1] == 45 else { return s } // "-v"
        return String(decoding: bytes[..<(i - 1)], as: UTF8.self)
    }

    private static func stripModifierSuffixes(_ s: String) -> String {
        var cur = s
        while true {
            let lower = cur.lowercased()
            var stripped = false
            for suf in modifierSuffixes {
                if lower.hasSuffix(suf) {
                    cur = String(cur.dropLast(suf.count))
                    stripped = true
                    break
                }
            }
            if !stripped { break }
        }
        return cur
    }

    private static func applyStandardListFloor(candidates: [String], rates: NativeTokenRates) -> NativeTokenRates {
        for c in candidates {
            if let floor = standardListPriceFloors[c.lowercased()] {
                return NativeTokenRates(
                    inputPerM: max(rates.inputPerM, floor.inputPerM),
                    outputPerM: max(rates.outputPerM, floor.outputPerM),
                    cacheWritePerM: max(rates.cacheWritePerM, floor.cacheWritePerM),
                    cacheReadPerM: max(rates.cacheReadPerM, floor.cacheReadPerM)
                )
            }
        }
        return rates
    }

    /// Parses `^claude-sonnet-(\d+)(?:-(\d{1,2}))?$` into `(major, minor)`.
    private static func parseSonnetVersion(_ key: String) -> (major: Int, minor: Int)? {
        let prefix = "claude-sonnet-"
        guard key.hasPrefix(prefix) else { return nil }
        return AppDate.withReadOnlyUTF8(key) { buf in
            let n = buf.count
            var i = prefix.utf8.count
            guard i < n else { return nil }
            var major = 0
            var majDigits = 0
            while i < n && buf[i] >= 48 && buf[i] <= 57 {
                let (m, ov1) = major.multipliedReportingOverflow(by: 10)
                let (a, ov2) = m.addingReportingOverflow(Int(buf[i] &- 48))
                if ov1 || ov2 { return nil }
                major = a
                majDigits &+= 1
                i &+= 1
            }
            guard majDigits > 0 else { return nil }
            if i == n { return (major, 0) }
            guard buf[i] == 45 else { return nil } // '-'
            i &+= 1
            let rem = n &- i
            guard rem == 1 || rem == 2 else { return nil }
            var minor = 0
            while i < n {
                let b = buf[i]
                guard b >= 48 && b <= 57 else { return nil }
                minor = minor &* 10 &+ Int(b &- 48)
                i &+= 1
            }
            return (major, minor)
        }
    }

    /// Zero-copy UTF-8 streaming LiteLLM pricing JSON parser with strict dict-root validation,
    /// boolean/non-finite rejection, `newest_sonnet` detection, and `standardListPriceFloors`.
    public static func parseLiteLLMJSON(_ data: Data) -> NativePricingCatalog? {
        guard !data.isEmpty else { return nil }
        return data.withUnsafeBytes { raw -> NativePricingCatalog? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let buf = UnsafeBufferPointer(start: base, count: raw.count)
            return parseLiteLLMBuf(buf)
        }
    }

    private static func parseLiteLLMBuf(_ buf: UnsafeBufferPointer<UInt8>) -> NativePricingCatalog? {
        let end = buf.count
        var i = 0
        NativeJSONScanner.skipWS(buf, &i, end)
        guard i < end, buf[i] == 0x7B else { return nil } // Must be JSON object
        i &+= 1
        NativeJSONScanner.skipWS(buf, &i, end)

        if i < end && buf[i] == 0x7D {
            i &+= 1
            NativeJSONScanner.skipWS(buf, &i, end)
            return i == end ? .fallback : nil
        }

        var entries: [String: NativeTokenRates] = [:]
        entries.reserveCapacity(1024)
        var newestSonnet: (ver: (major: Int, minor: Int), key: String)? = nil
        var topKeyCount = 0

        @inline(__always)
        func isLookupReachableRawKey(_ start: Int, _ end: Int) -> Bool {
            var slashPos = -1
            var p = start
            while p < end {
                if buf[p] == 0x2F { slashPos = p; break }
                p &+= 1
            }
            if slashPos < 0 { return true }
            let prefixLen = (slashPos &- start) &+ 1
            switch prefixLen {
            case 7:
                return NativeJSONScanner.eqASCII(buf, start, slashPos &+ 1, "gemini/")
                    || NativeJSONScanner.eqASCII(buf, start, slashPos &+ 1, "openai/")
            case 8:
                return NativeJSONScanner.eqASCII(buf, start, slashPos &+ 1, "bedrock/")
            case 10:
                return NativeJSONScanner.eqASCII(buf, start, slashPos &+ 1, "vertex_ai/")
                    || NativeJSONScanner.eqASCII(buf, start, slashPos &+ 1, "anthropic/")
            case 11:
                return NativeJSONScanner.eqASCII(buf, start, slashPos &+ 1, "openrouter/")
            case 5 where end &- start >= 12:
                return NativeJSONScanner.eqASCII(buf, start, start &+ 12, "groq/openai/")
            case 12 where end &- start >= 19:
                return NativeJSONScanner.eqASCII(buf, start, start &+ 19, "together_ai/openai/")
            default:
                return false
            }
        }

        while i < end {
            NativeJSONScanner.skipWS(buf, &i, end)
            guard let kRange = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
            let keepKey: Bool = kRange.escaped ? true : isLookupReachableRawKey(kRange.start, kRange.end)
            let keyOpt: String?
            if keepKey {
                guard let decodedKey = NativeJSONScanner.decodeString(buf, kRange) else { return nil }
                keyOpt = decodedKey
            } else {
                var vp = kRange.start
                while vp < kRange.end && buf[vp] < 0x80 { vp &+= 1 }
                if vp < kRange.end {
                    guard String(bytes: UnsafeBufferPointer(rebasing: buf[kRange.start..<kRange.end]), encoding: .utf8) != nil else { return nil }
                }
                keyOpt = nil
            }
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            topKeyCount &+= 1
            if let key = keyOpt, key.hasPrefix("claude-sonnet-"), let ver = parseSonnetVersion(key) {
                if newestSonnet == nil || ver.major > newestSonnet!.ver.major || (ver.major == newestSonnet!.ver.major && ver.minor > newestSonnet!.ver.minor) {
                    newestSonnet = (ver, key)
                }
            }

            if buf[i] == 0x7B {
                guard let parsed = parseLiteLLMEntryObject(buf, &i, end) else { return nil }
                if let key = keyOpt {
                    if let rates = parsed.rates {
                        entries[key] = rates
                    } else {
                        entries.removeValue(forKey: key)
                    }
                }
            } else {
                guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                if let key = keyOpt {
                    entries.removeValue(forKey: key)
                }
            }

            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C {
                i &+= 1
                continue
            }
            if buf[i] == 0x7D {
                i &+= 1
                break
            }
            return nil
        }

        NativeJSONScanner.skipWS(buf, &i, end)
        guard i == end else { return nil }
        guard topKeyCount > 0 else { return .fallback }

        var classPricing = fallbackClassPricing
        if let ns = newestSonnet, let ext = entries[ns.key] {
            classPricing[.claude] = ext
        }
        let codenames: [(ModelClass, String)] = [
            (.carbon, "carbon"), (.argon, "argon"), (.neon, "neon"), (.hydrogen, "hydrogen"),
        ]
        for (cls, codename) in codenames {
            let baseName = "gemini-4-\(codename)"
            for cand in [baseName, "gemini/\(baseName)", "vertex_ai/\(baseName)"] {
                if let ext = entries[cand] {
                    classPricing[cls] = applyStandardListFloor(candidates: [baseName], rates: ext)
                    break
                }
            }
        }
        return NativePricingCatalog(source: .litellm, classPricing: classPricing, litellmEntries: entries)
    }

    private static func parseLiteLLMEntryObject(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (rates: NativeTokenRates?, ok: Bool)? {
        guard i < end, buf[i] == 0x7B else { return nil }
        i &+= 1
        NativeJSONScanner.skipWS(buf, &i, end)
        if i < end && buf[i] == 0x7D { i &+= 1; return (nil, true) }

        var inpOpt: Double? = nil
        var outOpt: Double? = nil
        var cwOpt: Double? = nil
        var crOpt: Double? = nil

        while i < end {
            NativeJSONScanner.skipWS(buf, &i, end)
            guard let k = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            let fieldKind: UInt8
            if !k.escaped {
                switch k.end &- k.start {
                case 20 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "input_cost_per_token"): fieldKind = 1
                case 21 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "output_cost_per_token"): fieldKind = 2
                case 31 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_creation_input_token_cost"): fieldKind = 3
                case 27 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_read_input_token_cost"): fieldKind = 4
                default: fieldKind = 0
                }
            } else if let ks = NativeJSONScanner.decodeString(buf, k) {
                switch ks {
                case "input_cost_per_token": fieldKind = 1
                case "output_cost_per_token": fieldKind = 2
                case "cache_creation_input_token_cost": fieldKind = 3
                case "cache_read_input_token_cost": fieldKind = 4
                default: fieldKind = 0
                }
            } else {
                return nil
            }

            if fieldKind != 0 {
                let res = NativeJSONScanner.parseStrictFiniteNumber(buf, &i, end)
                guard res.ok else { return nil }
                switch fieldKind {
                case 1: inpOpt = res.value
                case 2: outOpt = res.value
                case 3: cwOpt = res.value
                default: crOpt = res.value
                }
            } else {
                guard NativeJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
            }

            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; break }
            return nil
        }

        guard let inp = inpOpt, let out = outOpt, inp >= 0.0, out >= 0.0 else {
            return (nil, true)
        }
        let cwRaw = (cwOpt != nil && cwOpt! >= 0.0) ? cwOpt! : (inp * 1.25)
        let crRaw = (crOpt != nil && crOpt! >= 0.0) ? crOpt! : (inp * 0.1)
        let inpM = inp * 1e6
        let outM = out * 1e6
        let cwM = cwRaw * 1e6
        let crM = crRaw * 1e6
        guard inpM.isFinite && outM.isFinite && cwM.isFinite && crM.isFinite else {
            return (nil, true)
        }
        return (
            NativeTokenRates(
                inputPerM: inpM == 0 ? 0.0 : inpM,
                outputPerM: outM == 0 ? 0.0 : outM,
                cacheWritePerM: cwM == 0 ? 0.0 : cwM,
                cacheReadPerM: crM == 0 ? 0.0 : crM
            ),
            true
        )
    }

    public func lookupLiteLLMPricing(_ modelStr: String) -> NativeTokenRates? {
        guard !litellmEntries.isEmpty, !modelStr.isEmpty else { return nil }
        let cands = Self.candidateModelNames(modelStr)
        guard !cands.isEmpty else { return nil }
        for prefix in Self.lookupPrefixes {
            for c in cands {
                let key = prefix.isEmpty ? c : (prefix + c)
                if let rates = litellmEntries[key] {
                    return Self.applyStandardListFloor(candidates: cands, rates: rates)
                }
            }
        }
        return nil
    }

    public func lookupFallbackPricing(_ modelStr: String) -> NativeTokenRates {
        let m = modelStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !m.isEmpty {
            let bare: String
            if let slashIdx = m.lastIndex(of: "/") {
                bare = String(m[m.index(after: slashIdx)...])
            } else {
                bare = m
            }
            for (pat, rates) in Self.fallbackFamilyPricing {
                if Self.fnmatchCase(bare, pattern: pat) || Self.fnmatchCase(m, pattern: pat) {
                    return rates
                }
            }
        }
        let cls = ModelClass.classify(modelStr)
        return classPricing[cls] ?? Self.fallbackClassPricing[cls] ?? Self.fallbackClassPricing[.other]!
    }

    public func resolvedRates(for modelStr: String) -> NativeTokenRates {
        lookupLiteLLMPricing(modelStr) ?? lookupFallbackPricing(modelStr)
    }

    public func costForMessage(input: Int, output: Int, cacheWrite: Int, cacheRead: Int, model: String) -> Double {
        resolvedRates(for: model).costUSD(input: input, output: output, cacheWrite: cacheWrite, cacheRead: cacheRead)
    }
}

// MARK: - LiteLLM Pricing Refresh & Backoff State Machine (No Shadow Booleans)

public enum PricingRefreshPhase: Equatable, Sendable {
    case fallback
    case cachedFresh(cachedAtEpoch: Double)
    case cachedStale(cachedAtEpoch: Double)
    case fetching(generation: Int, previousCachedAtEpoch: Double?)
    case backoff(untilEpoch: Double)
}

public struct PricingRefreshState: Equatable, Sendable {
    public var phase: PricingRefreshPhase
    public var generation: Int

    public init(phase: PricingRefreshPhase = .fallback, generation: Int = 0) {
        self.phase = phase
        self.generation = generation
    }

    public var isFetching: Bool {
        if case .fetching = phase { return true }
        return false
    }
}

public enum PricingRefreshEvent: Equatable, Sendable {
    case evaluate(offline: Bool, diskCacheMtimeEpoch: Double?, diskCacheValid: Bool, backoffMtimeEpoch: Double?, nowEpoch: Double)
    case fetchSucceeded(generation: Int, nowEpoch: Double)
    case fetchFailed(generation: Int, hadUsableStaleCache: Bool, nowEpoch: Double)
    case reset
}

public enum PricingRefreshEffect: Equatable, Sendable {
    case useDiskCache
    case useFallback
    case startNetworkFetch(generation: Int)
    case writeBackoffMarker(nowEpoch: Double)
    case clearBackoffMarker
    case touchStaleCacheGraceWindow(newMtimeEpoch: Double)
    case removeCorruptCache
}

public enum PricingRefreshMachine {
    @discardableResult
    public static func reduce(_ state: inout PricingRefreshState, event: PricingRefreshEvent) -> [PricingRefreshEffect] {
        let ttl = NativePricingCatalog.cacheTTLSeconds
        let backoffTTL = NativePricingCatalog.backoffTTLSeconds

        switch event {
        case .reset:
            state.generation &+= 1
            state.phase = .fallback
            return []

        case .evaluate(let offline, let rawDiskMtime, let diskCacheValid, let rawBackoffMtime, let rawNow):
            let now = rawNow.isFinite ? rawNow : 0.0
            let diskMtime = rawDiskMtime.flatMap { $0.isFinite ? $0 : nil }
            let backoffMtime = rawBackoffMtime.flatMap { $0.isFinite ? $0 : nil }
            let hasDiskFile = diskMtime != nil
            let hasValidDisk = hasDiskFile && diskCacheValid
            let isCorruptDisk = hasDiskFile && !diskCacheValid

            // Single-flight guard: never spawn a duplicate fetch while one is active.
            if state.isFetching {
                return hasValidDisk ? [.useDiskCache] : [.useFallback]
            }

            let isFreshDisk = hasValidDisk && (now - diskMtime!) < ttl
            if isFreshDisk {
                state.phase = .cachedFresh(cachedAtEpoch: diskMtime!)
                return [.useDiskCache]
            }

            if offline {
                if hasValidDisk {
                    state.phase = .cachedStale(cachedAtEpoch: diskMtime!)
                    return [.useDiskCache]
                }
                state.phase = .fallback
                return [.useFallback]
            }

            var effects: [PricingRefreshEffect] = []
            if isCorruptDisk {
                effects.append(.removeCorruptCache)
            }

            // 1h backoff applies when no valid cache exists on disk (absent or corrupt).
            if !hasValidDisk, let bMtime = backoffMtime, (now - bMtime) < backoffTTL {
                state.phase = .backoff(untilEpoch: bMtime + backoffTTL)
                effects.append(.useFallback)
                return effects
            }

            state.generation &+= 1
            let gen = state.generation
            state.phase = .fetching(generation: gen, previousCachedAtEpoch: hasValidDisk ? diskMtime : nil)
            effects.append(.startNetworkFetch(generation: gen))
            return effects

        case .fetchSucceeded(let generation, let rawNow):
            guard case .fetching(let activeGen, _) = state.phase, activeGen == generation else {
                return []
            }
            let now = rawNow.isFinite ? rawNow : 0.0
            state.phase = .cachedFresh(cachedAtEpoch: now)
            return [.clearBackoffMarker, .useDiskCache]

        case .fetchFailed(let generation, let hadUsableStaleCache, let rawNow):
            guard case .fetching(let activeGen, _) = state.phase, activeGen == generation else {
                return []
            }
            let now = rawNow.isFinite ? rawNow : 0.0
            if hadUsableStaleCache {
                let graceMtime = now - (ttl - backoffTTL)
                state.phase = .cachedStale(cachedAtEpoch: graceMtime)
                return [.touchStaleCacheGraceWindow(newMtimeEpoch: graceMtime), .useDiskCache]
            } else {
                state.phase = .backoff(untilEpoch: now + backoffTTL)
                return [.writeBackoffMarker(nowEpoch: now), .useFallback]
            }
        }
    }
}

// MARK: - Per-File Parsed Structures & Binary Scan Cache Schema (v3)

public struct NativeDBSignature: Codable, Equatable, Sendable {
    public let dbMtimeNs: Int64
    public let dbSize: Int64
    public let walMtimeNs: Int64
    public let walSize: Int64

    public static let zero = NativeDBSignature(dbMtimeNs: 0, dbSize: 0, walMtimeNs: 0, walSize: 0)

    public init(dbMtimeNs: Int64, dbSize: Int64, walMtimeNs: Int64, walSize: Int64) {
        self.dbMtimeNs = dbMtimeNs
        self.dbSize = dbSize
        self.walMtimeNs = walMtimeNs
        self.walSize = walSize
    }
}

public struct NativeStepRecord: Codable, Equatable, Sendable {
    public var dayKey: String
    public var model: String
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWrite: Int
    public var cacheRead: Int
    public var hasNoTimestamp: Bool

    public init(dayKey: String, model: String, inputTokens: Int, outputTokens: Int, cacheWrite: Int, cacheRead: Int, hasNoTimestamp: Bool) {
        self.dayKey = dayKey
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.hasNoTimestamp = hasNoTimestamp
    }
}

public struct NativeModelTokenAccum: Codable, Equatable, Sendable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheWrite: Int
    public var cacheRead: Int
    public var messages: Int

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cacheWrite: Int = 0, cacheRead: Int = 0, messages: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.messages = messages
    }
}

public struct NativeCliffAccum: Codable, Equatable, Sendable {
    public var count: Int
    public var excessTokens: Int

    public init(count: Int = 0, excessTokens: Int = 0) {
        self.count = count
        self.excessTokens = excessTokens
    }
}

public struct NativeTimeIntervalTriple: Codable, Equatable, Sendable {
    public var startEpoch: Int
    public var endEpoch: Int
    public var modelCounts: [String: Int]

    public init(startEpoch: Int, endEpoch: Int, modelCounts: [String: Int]) {
        self.startEpoch = startEpoch
        self.endEpoch = endEpoch
        self.modelCounts = modelCounts
    }
}

public struct NativeDayLineCounters: Codable, Equatable, Sendable {
    public var rawUsage: Int
    public var uniqueMessages: Int
    public var nullMsgId: Int
    public var usageUpgraded: Int

    public static let zero = NativeDayLineCounters()

    public init(rawUsage: Int = 0, uniqueMessages: Int = 0, nullMsgId: Int = 0, usageUpgraded: Int = 0) {
        self.rawUsage = rawUsage
        self.uniqueMessages = uniqueMessages
        self.nullMsgId = nullMsgId
        self.usageUpgraded = usageUpgraded
    }
}

public struct NativeParsedFileEntry: Codable, Equatable, Sendable {
    public var convId: String
    public var inode: UInt64
    public var mtimeNs: Int64
    public var size: Int64
    public var dbSig: NativeDBSignature
    public var peekTs: String?
    public var firstMsg: String
    public var firstTs: String?
    public var agg: [String: [String: NativeModelTokenAccum]]
    public var aggNoTs: [String: [String: NativeModelTokenAccum]]
    public var cliffs: [String: [String: NativeCliffAccum]]
    public var cliffsNoTs: [String: [String: NativeCliffAccum]]
    public var cpSteps: [Int]
    public var cpByDay: [String: Int]
    public var cpNoTs: Int
    public var steps: [Int: NativeStepRecord]
    public var unindexed: [NativeStepRecord]
    public var countersByDay: [String: NativeDayLineCounters]
    public var countersNoTs: NativeDayLineCounters
    public var skippedLines: Int
    public var sentinelTsLines: Int
    public var sqliteSupplementedSteps: Int
    public var prefilteredLines: Int
    public var nullTsLines: Int
    public var time: [NativeTimeIntervalTriple]
    public var timeEventLines: Int

    public init(
        convId: String, inode: UInt64 = 0, mtimeNs: Int64 = 0, size: Int64 = 0, dbSig: NativeDBSignature = .zero,
        peekTs: String? = nil, firstMsg: String = "", firstTs: String? = nil,
        agg: [String: [String: NativeModelTokenAccum]] = [:], aggNoTs: [String: [String: NativeModelTokenAccum]] = [:],
        cliffs: [String: [String: NativeCliffAccum]] = [:], cliffsNoTs: [String: [String: NativeCliffAccum]] = [:],
        cpSteps: [Int] = [], cpByDay: [String: Int] = [:], cpNoTs: Int = 0,
        steps: [Int: NativeStepRecord] = [:], unindexed: [NativeStepRecord] = [],
        countersByDay: [String: NativeDayLineCounters] = [:], countersNoTs: NativeDayLineCounters = .zero,
        skippedLines: Int = 0, sentinelTsLines: Int = 0, sqliteSupplementedSteps: Int = 0,
        prefilteredLines: Int = 0, nullTsLines: Int = 0, time: [NativeTimeIntervalTriple] = [], timeEventLines: Int = 0
    ) {
        self.convId = convId
        self.inode = inode
        self.mtimeNs = mtimeNs
        self.size = size
        self.dbSig = dbSig
        self.peekTs = peekTs
        self.firstMsg = firstMsg
        self.firstTs = firstTs
        self.agg = agg
        self.aggNoTs = aggNoTs
        self.cliffs = cliffs
        self.cliffsNoTs = cliffsNoTs
        self.cpSteps = cpSteps
        self.cpByDay = cpByDay
        self.cpNoTs = cpNoTs
        self.steps = steps
        self.unindexed = unindexed
        self.countersByDay = countersByDay
        self.countersNoTs = countersNoTs
        self.skippedLines = skippedLines
        self.sentinelTsLines = sentinelTsLines
        self.sqliteSupplementedSteps = sqliteSupplementedSteps
        self.prefilteredLines = prefilteredLines
        self.nullTsLines = nullTsLines
        self.time = time
        self.timeEventLines = timeEventLines
    }
}

public struct NativeDiscoveredFile: Equatable, Sendable {
    public let path: String
    public let convId: String
    public let surface: String
    public let project: String
    public let dbPath: String?
    public let inode: UInt64
    public let mtimeNs: Int64
    public let size: Int64
    public let dbSig: NativeDBSignature

    public init(
        path: String, convId: String, surface: String, project: String, dbPath: String?,
        inode: UInt64, mtimeNs: Int64, size: Int64, dbSig: NativeDBSignature
    ) {
        self.path = path
        self.convId = convId
        self.surface = surface
        self.project = project
        self.dbPath = dbPath
        self.inode = inode
        self.mtimeNs = mtimeNs
        self.size = size
        self.dbSig = dbSig
    }
}

public struct NativeScanDiagnostics: Codable, Equatable, Sendable {
    public var rawUsageLines: Int
    public var uniqueMessages: Int
    public var nullMsgIdLines: Int
    public var usageUpgradedLines: Int
    public var skippedLines: Int
    public var sentinelTsLines: Int
    public var skippedEncryptedPB: Int
    public var sqliteSupplementedSteps: Int
    public var filesFailed: Int
    public var nullTsLines: Int
    public var prefilteredLines: Int
    public var cacheHitFiles: Int
    public var cacheMissFiles: Int
    public var cachePrunedFiles: Int
    public var timeEventLines: Int
    public var checkpointSteps: Int

    public var inflationFactor: Double? {
        guard uniqueMessages > 0 else { return nil }
        return ((Double(rawUsageLines) / Double(uniqueMessages)) * 1000.0).rounded() / 1000.0
    }

    public init(
        rawUsageLines: Int = 0, uniqueMessages: Int = 0, nullMsgIdLines: Int = 0, usageUpgradedLines: Int = 0,
        skippedLines: Int = 0, sentinelTsLines: Int = 0, skippedEncryptedPB: Int = 0, sqliteSupplementedSteps: Int = 0,
        filesFailed: Int = 0, nullTsLines: Int = 0, prefilteredLines: Int = 0, cacheHitFiles: Int = 0,
        cacheMissFiles: Int = 0, cachePrunedFiles: Int = 0, timeEventLines: Int = 0, checkpointSteps: Int = 0
    ) {
        self.rawUsageLines = rawUsageLines
        self.uniqueMessages = uniqueMessages
        self.nullMsgIdLines = nullMsgIdLines
        self.usageUpgradedLines = usageUpgradedLines
        self.skippedLines = skippedLines
        self.sentinelTsLines = sentinelTsLines
        self.skippedEncryptedPB = skippedEncryptedPB
        self.sqliteSupplementedSteps = sqliteSupplementedSteps
        self.filesFailed = filesFailed
        self.nullTsLines = nullTsLines
        self.prefilteredLines = prefilteredLines
        self.cacheHitFiles = cacheHitFiles
        self.cacheMissFiles = cacheMissFiles
        self.cachePrunedFiles = cachePrunedFiles
        self.timeEventLines = timeEventLines
        self.checkpointSteps = checkpointSteps
    }
}

public struct NativeSessionReport: Equatable, Sendable {
    public let sessionId: String
    public let surface: String
    public let project: String
    public let firstMessage: String
    public let timestamp: String?
    public let models: [ModelUsage]
    public let totalCost: Double
    public let cacheCliffs: Int
    public let cacheCliffCost: Double

    public init(
        sessionId: String, surface: String, project: String, firstMessage: String, timestamp: String?,
        models: [ModelUsage], totalCost: Double, cacheCliffs: Int, cacheCliffCost: Double
    ) {
        self.sessionId = sessionId
        self.surface = surface
        self.project = project
        self.firstMessage = firstMessage
        self.timestamp = timestamp
        self.models = models
        self.totalCost = totalCost
        self.cacheCliffs = cacheCliffs
        self.cacheCliffCost = cacheCliffCost
    }
}

public struct NativeScanReport: Equatable, Sendable {
    public let scriptVersion: String
    public let pricingSource: NativePricingSource
    public let modelPricing: [ModelClass: NativeTokenRates]
    public let period: PeriodUsage
    public let dailyBreakdown: [DailyUsage]
    public let time: TimeData
    public let sessions: [NativeSessionReport]?
    public let diagnostics: NativeScanDiagnostics
    public let workspaceDistinctPathsByName: [String: Set<String>]
    /// Exact per-day contributing local workspace paths (`dayKey -> workspaceName -> canonicalPaths`) — strictly in-memory, never persisted (M6).
    public let workspacePathsByDay: [String: [String: Set<String>]]

    public var ambiguousWorkspaceNames: Set<String> {
        Set(workspaceDistinctPathsByName.compactMap { $0.value.count > 1 ? $0.key : nil })
    }

    public init(
        scriptVersion: String = NativeScannerLogic.version,
        pricingSource: NativePricingSource = .fallback,
        modelPricing: [ModelClass: NativeTokenRates] = NativePricingCatalog.fallbackClassPricing,
        period: PeriodUsage,
        dailyBreakdown: [DailyUsage],
        time: TimeData,
        sessions: [NativeSessionReport]? = nil,
        diagnostics: NativeScanDiagnostics = NativeScanDiagnostics(),
        workspaceDistinctPathsByName: [String: Set<String>] = [:],
        workspacePathsByDay: [String: [String: Set<String>]] = [:]
    ) {
        self.scriptVersion = scriptVersion
        self.pricingSource = pricingSource
        self.modelPricing = modelPricing
        self.period = period
        self.dailyBreakdown = dailyBreakdown
        self.time = time
        self.sessions = sessions
        self.diagnostics = diagnostics
        self.workspaceDistinctPathsByName = workspaceDistinctPathsByName
        self.workspacePathsByDay = workspacePathsByDay
    }

    /// Returns contributing local workspace paths scoped strictly to days within `[startDayKey...endDayKey]` (M6).
    public func workspacePaths(forDayRange startDayKey: String, endDayKey: String) -> [String: Set<String>] {
        if !workspacePathsByDay.isEmpty {
            var out: [String: Set<String>] = [:]
            for (dk, dayMap) in workspacePathsByDay where AppDate.isValidDayKey(dk) && dk >= startDayKey && dk <= endDayKey {
                for (name, paths) in dayMap where !name.isEmpty && !paths.isEmpty {
                    out[name, default: []].formUnion(paths)
                }
            }
            return out
        }
        guard !workspaceDistinctPathsByName.isEmpty else { return [:] }
        var activeNames = Set<String>()
        for d in dailyBreakdown where AppDate.isValidDayKey(d.dateString) && d.dateString >= startDayKey && d.dateString <= endDayKey {
            for w in d.workspaces where w.cost > 0 || w.tokens > 0 || w.sessions > 0 {
                activeNames.insert(w.name)
            }
        }
        if activeNames.isEmpty { return [:] }
        return workspaceDistinctPathsByName.filter { activeNames.contains($0.key) }
    }

    public func dailyBreakdown(forYearMonth yearMonth: String) -> [DailyUsage]? {
        guard AppDate.isValidMonthKey(yearMonth) else { return nil }
        let prefix = yearMonth + "-"
        let filtered = dailyBreakdown.filter { $0.dateString.hasPrefix(prefix) }
        return filtered.isEmpty ? nil : filtered
    }

    private static func modelsToOracleDict(_ models: [ModelUsage]) -> [String: [String: Any]] {
        var out: [String: [String: Any]] = [:]
        out.reserveCapacity(models.count)
        for m in models {
            out[m.id] = [
                "input_tokens": m.inputTokens,
                "output_tokens": m.outputTokens,
                "cache_write": m.cacheWrite,
                "cache_read": m.cacheRead,
                "messages": m.messages,
                "cost": NativeScannerLogic.safeCost(m.cost),
            ]
        }
        return out
    }

    private static func workspacesToOracleArray(_ workspaces: [WorkspaceUsage]) -> [[String: Any]] {
        workspaces.map { w in
            [
                "name": w.name,
                "cost": NativeScannerLogic.safeCost(w.cost),
                "tokens": w.tokens,
                "sessions": w.sessions,
            ]
        }
    }

    public func toOracleJSONObject(includeSessions: Bool) -> [String: Any] {
        var pricingDict: [String: [String: Double]] = [:]
        pricingDict.reserveCapacity(ModelClass.allCases.count)
        for mc in ModelClass.allCases {
            if let p = modelPricing[mc] {
                pricingDict[mc.rawValue] = [
                    "input": p.inputPerM.isFinite ? p.inputPerM : 0.0,
                    "output": p.outputPerM.isFinite ? p.outputPerM : 0.0,
                    "cache_write": p.cacheWritePerM.isFinite ? p.cacheWritePerM : 0.0,
                    "cache_read": p.cacheReadPerM.isFinite ? p.cacheReadPerM : 0.0,
                ]
            }
        }

        var res: [String: Any] = [
            "script_version": scriptVersion,
            "pricing_source": pricingSource.rawValue,
            "model_pricing": pricingDict,
            "totals_by_model": Self.modelsToOracleDict(period.models),
            "grand_total_cost": NativeScannerLogic.safeCost(period.cost),
            "cache_cliffs": period.cacheCliffs,
            "cache_cliff_cost": NativeScannerLogic.safeCost(period.cacheCliffCost),
            "workspaces": Self.workspacesToOracleArray(period.workspaces),
        ]

        if includeSessions {
            let sList: [[String: Any]] = (sessions ?? []).map { s in
                [
                    "session_id": s.sessionId,
                    "surface": s.surface,
                    "project": s.project,
                    "first_message": s.firstMessage,
                    "timestamp": s.timestamp ?? NSNull(),
                    "models": Self.modelsToOracleDict(s.models),
                    "total_cost": NativeScannerLogic.safeCost(s.totalCost),
                    "cache_cliffs": s.cacheCliffs,
                    "cache_cliff_cost": NativeScannerLogic.safeCost(s.cacheCliffCost),
                ]
            }
            res["sessions"] = sList
        }

        var dailyOut: [String: [String: Any]] = [:]
        dailyOut.reserveCapacity(dailyBreakdown.count)
        for d in dailyBreakdown {
            dailyOut[d.dateString] = [
                "models": Self.modelsToOracleDict(d.models),
                "total_cost": NativeScannerLogic.safeCost(d.cost),
                "cache_cliffs": d.cacheCliffs,
                "cache_cliff_cost": NativeScannerLogic.safeCost(d.cacheCliffCost),
                "workspaces": Self.workspacesToOracleArray(d.workspaces),
            ]
        }
        res["daily_breakdown"] = dailyOut

        var timeDaysOut: [String: [String: Any]] = [:]
        timeDaysOut.reserveCapacity(time.days.count)
        for (dk, dt) in time.days {
            let ivs: [[Any]] = dt.intervals.map { iv in
                [iv.startSec, iv.endSec, iv.model ?? NSNull()]
            }
            timeDaysOut[dk] = [
                "intervals": ivs,
                "total_seconds": dt.totalSeconds,
            ]
        }
        res["time"] = [
            "gap_minutes": time.gapMinutes,
            "days": timeDaysOut,
        ]

        let diagOut: [String: Any] = [
            "raw_usage_lines": diagnostics.rawUsageLines,
            "unique_messages": diagnostics.uniqueMessages,
            "null_msg_id_lines": diagnostics.nullMsgIdLines,
            "usage_upgraded_lines": diagnostics.usageUpgradedLines,
            "skipped_lines": diagnostics.skippedLines,
            "sentinel_ts_lines": diagnostics.sentinelTsLines,
            "skipped_encrypted_pb": diagnostics.skippedEncryptedPB,
            "sqlite_supplemented_steps": diagnostics.sqliteSupplementedSteps,
            "files_failed": diagnostics.filesFailed,
            "null_ts_lines": diagnostics.nullTsLines,
            "prefiltered_lines": diagnostics.prefilteredLines,
            "cache_hit_files": diagnostics.cacheHitFiles,
            "cache_miss_files": diagnostics.cacheMissFiles,
            "cache_pruned_files": diagnostics.cachePrunedFiles,
            "time_event_lines": diagnostics.timeEventLines,
            "checkpoint_steps": diagnostics.checkpointSteps,
            "inflation_factor": (diagnostics.inflationFactor as Any?) ?? NSNull(),
        ]
        res["diagnostics"] = diagOut
        return res
    }
}

public struct NativeResolvedRange: Equatable, Sendable {
    public let startDayKey: String
    public let endExclusiveDayKey: String
    public let startEpoch: Double
    public let endEpoch: Double
    public let endUTCEpoch: Int

    public init(startDayKey: String, endExclusiveDayKey: String, startEpoch: Double, endEpoch: Double, endUTCEpoch: Int) {
        self.startDayKey = startDayKey
        self.endExclusiveDayKey = endExclusiveDayKey
        self.startEpoch = startEpoch
        self.endEpoch = endEpoch
        self.endUTCEpoch = endUTCEpoch
    }
}

// MARK: - Strict Zero-Copy SWAR UTF-8 JSON Scanner (Internal)

private enum NativeJSONScanner {
    struct StrRange {
        let start: Int
        let end: Int
        let escaped: Bool
    }

    @inline(__always)
    static func isJSONWS(_ b: UInt8) -> Bool {
        b <= 0x20 && (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D)
    }

    @inline(__always)
    static func isASCIIStripWS(_ b: UInt8) -> Bool {
        b <= 0x20 && (b == 0x20 || (b >= 0x09 && b <= 0x0D))
    }

    @inline(__always)
    static func skipWS(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) {
        while i < end && isJSONWS(buf[i]) { i &+= 1 }
    }

    @inline(__always)
    static func hexDigit(_ b: UInt8) -> UInt8? {
        if b >= 48 && b <= 57 { return b &- 48 }
        if b >= 65 && b <= 70 { return b &- 55 }
        return (b >= 97 && b <= 102) ? (b &- 87) : nil
    }

    @inline(__always)
    static func eqASCII(_ buf: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, _ lit: StaticString) -> Bool {
        let len = e &- s
        guard len == lit.utf8CodeUnitCount else { return false }
        return lit.withUTF8Buffer { lb in
            for k in 0..<len {
                if buf[s &+ k] != lb[k] { return false }
            }
            return true
        }
    }

    /// Strict 8-byte SWAR JSON string scanner rejecting unescaped control bytes and invalid escapes.
    @inline(__always)
    static func scanString(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> StrRange? {
        guard i < end, buf[i] == 0x22 else { return nil }
        i &+= 1
        let start = i
        var escaped = false

        @inline(__always) func advanceEscape() -> Bool {
            escaped = true
            i &+= 1
            guard i < end else { return false }
            switch buf[i] {
            case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                i &+= 1
                return true
            case 0x75:
                guard i &+ 5 <= end,
                      hexDigit(buf[i &+ 1]) != nil,
                      hexDigit(buf[i &+ 2]) != nil,
                      hexDigit(buf[i &+ 3]) != nil,
                      hexDigit(buf[i &+ 4]) != nil else { return false }
                i &+= 5
                return true
            default:
                return false
            }
        }

        if let base = buf.baseAddress {
            let raw = UnsafeRawPointer(base)
            while i &+ 8 <= end {
                let w = raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)
                let q = w ^ 0x2222_2222_2222_2222
                let bs = w ^ 0x5C5C_5C5C_5C5C_5C5C
                let hit = ((w &- 0x2020_2020_2020_2020) & ~w
                    | (q &- 0x0101_0101_0101_0101) & ~q
                    | (bs &- 0x0101_0101_0101_0101) & ~bs) & 0x8080_8080_8080_8080
                if hit == 0 { i &+= 8; continue }
                i &+= hit.trailingZeroBitCount >> 3
                let b = buf[i]
                if b == 0x22 { let strEnd = i; i &+= 1; return StrRange(start: start, end: strEnd, escaped: escaped) }
                if b == 0x5C { guard advanceEscape() else { return nil }; continue }
                return nil
            }
        }

        while i < end {
            let b = buf[i]
            if b == 0x22 { let strEnd = i; i &+= 1; return StrRange(start: start, end: strEnd, escaped: escaped) }
            if b == 0x5C { guard advanceEscape() else { return nil }; continue }
            if b < 0x20 { return nil }
            i &+= 1
        }
        return nil
    }

    static func decodeString(_ buf: UnsafeBufferPointer<UInt8>, _ r: StrRange) -> String? {
        if !r.escaped {
            return String(decoding: UnsafeBufferPointer(rebasing: buf[r.start..<r.end]), as: UTF8.self)
        }
        var out: [UInt8] = []
        out.reserveCapacity(r.end &- r.start)
        var i = r.start
        @inline(__always) func hex4(_ p: Int) -> UInt16? {
            guard let d0 = hexDigit(buf[p]),
                  let d1 = hexDigit(buf[p &+ 1]),
                  let d2 = hexDigit(buf[p &+ 2]),
                  let d3 = hexDigit(buf[p &+ 3]) else { return nil }
            return (UInt16(d0) << 12) | (UInt16(d1) << 8) | (UInt16(d2) << 4) | UInt16(d3)
        }
        while i < r.end {
            let b = buf[i]
            if b != 0x5C { out.append(b); i &+= 1; continue }
            i &+= 1
            guard i < r.end else { return nil }
            switch buf[i] {
            case 0x22, 0x5C, 0x2F: out.append(buf[i]); i &+= 1
            case 0x62: out.append(0x08); i &+= 1
            case 0x66: out.append(0x0C); i &+= 1
            case 0x6E: out.append(0x0A); i &+= 1
            case 0x72: out.append(0x0D); i &+= 1
            case 0x74: out.append(0x09); i &+= 1
            case 0x75:
                guard i &+ 5 <= r.end, let u1 = hex4(i &+ 1) else { return nil }
                i &+= 5
                var sv = UInt32(u1)
                if (0xD800...0xDBFF).contains(u1), i &+ 6 <= r.end, buf[i] == 0x5C, buf[i &+ 1] == 0x75,
                   let u2 = hex4(i &+ 2), (0xDC00...0xDFFF).contains(u2) {
                    sv = 0x10000 + ((UInt32(u1 - 0xD800) << 10) | UInt32(u2 - 0xDC00))
                    i &+= 6
                }
                if let sc = UnicodeScalar(sv) {
                    for u in sc.utf8 { out.append(u) }
                } else {
                    out.append(contentsOf: [0xEF, 0xBF, 0xBD])
                }
            default: return nil
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    @inline(__always)
    static func matchNonFiniteToken(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> Bool {
        guard i < end else { return false }
        let b = buf[i]
        if b == 0x4E { // NaN
            guard i &+ 3 <= end, buf[i &+ 1] == 0x61, buf[i &+ 2] == 0x4E else { return false }
            i &+= 3; return true
        }
        if b == 0x49 { // Infinity
            guard i &+ 8 <= end, eqASCII(buf, i, i &+ 8, "Infinity") else { return false }
            i &+= 8; return true
        }
        if b == 0x2D && i &+ 9 <= end && buf[i &+ 1] == 0x49 && eqASCII(buf, i &+ 1, i &+ 9, "Infinity") {
            i &+= 9; return true
        }
        return false
    }

    /// Scans a JSON number, returning `(ok, isFloat)` where `isFloat` is true iff `.` or `e`/`E` appeared.
    static func scanJSONNumber(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, isFloat: Bool) {
        var isFloat = false
        if i < end && buf[i] == 0x2D { i &+= 1 }
        guard i < end else { return (false, false) }
        if buf[i] == 0x30 {
            i &+= 1
        } else if buf[i] >= 0x31 && buf[i] <= 0x39 {
            while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }
        } else {
            return (false, false)
        }
        if i < end && buf[i] == 0x2E {
            isFloat = true
            i &+= 1
            let fs = i
            while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }
            if i == fs { return (false, true) }
        }
        if i < end && (buf[i] == 0x65 || buf[i] == 0x45) {
            isFloat = true
            i &+= 1
            if i < end && (buf[i] == 0x2B || buf[i] == 0x2D) { i &+= 1 }
            let es = i
            while i < end && buf[i] >= 0x30 && buf[i] <= 0x39 { i &+= 1 }
            if i == es { return (false, true) }
        }
        return (true, isFloat)
    }

    static func skipValue(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int, depth: Int = 0) -> Bool {
        guard depth <= 128 else { return false }
        skipWS(buf, &i, end)
        guard i < end else { return false }
        switch buf[i] {
        case 0x22:
            return scanString(buf, &i, end) != nil
        case 0x7B, 0x5B:
            let isObj = buf[i] == 0x7B
            let close: UInt8 = isObj ? 0x7D : 0x5D
            i &+= 1
            skipWS(buf, &i, end)
            if i < end && buf[i] == close { i &+= 1; return true }
            while i < end {
                if isObj {
                    skipWS(buf, &i, end)
                    guard scanString(buf, &i, end) != nil else { return false }
                    skipWS(buf, &i, end)
                    guard i < end, buf[i] == 0x3A else { return false }
                    i &+= 1
                }
                guard skipValue(buf, &i, end, depth: depth &+ 1) else { return false }
                skipWS(buf, &i, end)
                guard i < end else { return false }
                if buf[i] == 0x2C { i &+= 1; continue }
                if buf[i] == close { i &+= 1; return true }
                return false
            }
            return false
        case 0x74:
            guard i &+ 4 <= end, buf[i &+ 1] == 0x72, buf[i &+ 2] == 0x75, buf[i &+ 3] == 0x65 else { return false }
            i &+= 4; return true
        case 0x66:
            guard i &+ 5 <= end, buf[i &+ 1] == 0x61, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x73, buf[i &+ 4] == 0x65 else { return false }
            i &+= 5; return true
        case 0x6E:
            guard i &+ 4 <= end, buf[i &+ 1] == 0x75, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x6C else { return false }
            i &+= 4; return true
        case 0x4E, 0x49:
            return matchNonFiniteToken(buf, &i, end)
        case 0x2D:
            if matchNonFiniteToken(buf, &i, end) { return true }
            return scanJSONNumber(buf, &i, end).ok
        case 0x30...0x39:
            return scanJSONNumber(buf, &i, end).ok
        default:
            return false
        }
    }

    /// Strict finite numeric value for LiteLLM pricing entries (rejects bool/string/null/NaN/Inf).
    static func parseStrictFiniteNumber(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, value: Double?) {
        skipWS(buf, &i, end)
        guard i < end else { return (false, nil) }
        let b = buf[i]
        if b == 0x4E || b == 0x49 || (b == 0x2D && i &+ 1 < end && buf[i &+ 1] == 0x49) {
            return (matchNonFiniteToken(buf, &i, end), nil)
        }
        guard b == 0x2D || (b >= 0x30 && b <= 0x39) else {
            return (skipValue(buf, &i, end, depth: 2), nil)
        }
        let start = i
        let scanned = scanJSONNumber(buf, &i, end)
        guard scanned.ok else { return (false, nil) }
        let str = String(decoding: UnsafeBufferPointer(rebasing: buf[start..<i]), as: UTF8.self)
        guard let d = Double(str), d.isFinite else { return (true, nil) }
        return (true, d)
    }

    /// Strict non-negative integer JSON token for `step_index` (rejects bool, float, exponent, string, negative).
    static func parseStrictNonNegInt(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, value: Int?) {
        skipWS(buf, &i, end)
        guard i < end else { return (false, nil) }
        let b = buf[i]
        if b == 0x4E || b == 0x49 || (b == 0x2D && i &+ 1 < end && buf[i &+ 1] == 0x49) {
            return (matchNonFiniteToken(buf, &i, end), nil)
        }
        guard b == 0x2D || (b >= 0x30 && b <= 0x39) else {
            return (skipValue(buf, &i, end, depth: 1), nil)
        }
        let start = i
        let scanned = scanJSONNumber(buf, &i, end)
        guard scanned.ok else { return (false, nil) }
        if scanned.isFloat || buf[start] == 0x2D { return (true, nil) }
        var val = 0
        var p = start
        while p < i {
            let (m, ov1) = val.multipliedReportingOverflow(by: 10)
            let (a, ov2) = m.addingReportingOverflow(Int(buf[p] &- 48))
            if ov1 || ov2 { return (true, nil) }
            val = a
            p &+= 1
        }
        return (true, val)
    }

    /// Exact `_nonneg_int` coercion matching `reference_scanner.py` lines 1055-1063.
    static func parseCoercedNonNegInt(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> (ok: Bool, value: Int) {
        skipWS(buf, &i, end)
        guard i < end else { return (false, 0) }
        let b = buf[i]
        if b == 0x4E || b == 0x49 || (b == 0x2D && i &+ 1 < end && buf[i &+ 1] == 0x49) {
            return (matchNonFiniteToken(buf, &i, end), 0)
        }
        if b == 0x2D || (b >= 0x30 && b <= 0x39) {
            let start = i
            let scanned = scanJSONNumber(buf, &i, end)
            guard scanned.ok else { return (false, 0) }
            if buf[start] == 0x2D { return (true, 0) }
            if !scanned.isFloat {
                var val = 0
                var p = start
                while p < i {
                    let (m, ov1) = val.multipliedReportingOverflow(by: 10)
                    let (a, ov2) = m.addingReportingOverflow(Int(buf[p] &- 48))
                    if ov1 || ov2 { return (true, Int.max) }
                    val = a
                    p &+= 1
                }
                return (true, val > 0 ? val : 0)
            } else {
                let s = String(decoding: UnsafeBufferPointer(rebasing: buf[start..<i]), as: UTF8.self)
                guard let d = Double(s), d.isFinite, d >= 1.0 else { return (true, 0) }
                if d >= Double(Int.max) { return (true, Int.max) }
                return (true, Int(d))
            }
        }
        if b == 0x22 {
            guard let sr = scanString(buf, &i, end), let str = decodeString(buf, sr) else { return (false, 0) }
            return (true, parsePythonIntString(str))
        }
        return (skipValue(buf, &i, end, depth: 2), 0)
    }

    private static func parsePythonIntString(_ raw: String) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        return AppDate.withReadOnlyUTF8(trimmed) { buf in
            let n = buf.count
            var i = 0
            if buf[0] == 45 { return 0 } // negative -> 0
            if buf[0] == 43 { i = 1 }
            guard i < n else { return 0 }
            var val = 0
            while i < n {
                let b = buf[i]
                guard b >= 48 && b <= 57 else { return 0 }
                let (m, ov1) = val.multipliedReportingOverflow(by: 10)
                let (a, ov2) = m.addingReportingOverflow(Int(b &- 48))
                if ov1 || ov2 { val = Int.max } else { val = a }
                i &+= 1
            }
            return val > 0 ? val : 0
        }
    }
}

// MARK: - DST-Exact Local Day Bracket Cache (CE-09a/b)

private struct ScannerTZTable: Sendable {
    static let minEpoch = 0
    static let maxEpoch = 4_102_444_800 // 2100-01-01T00:00:00Z
    let initialOffset: Int
    let lastOffset: Int
    let lastEpoch: Int
    let epochs: [Int]
    let offsets: [Int]

    init(timeZone tz: TimeZone) {
        let initOff = tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(Self.minEpoch)))
        var eps: [Int] = []
        var offs: [Int] = []
        var cursor = Date(timeIntervalSince1970: Double(Self.minEpoch))
        while let next = tz.nextDaylightSavingTimeTransition(after: cursor) {
            let ep = next.timeIntervalSince1970
            if ep >= Double(Self.maxEpoch) || ep <= cursor.timeIntervalSince1970 { break }
            let epInt = Int(floor(ep))
            eps.append(epInt)
            offs.append(tz.secondsFromGMT(for: next))
            cursor = next
        }
        self.initialOffset = initOff
        self.epochs = eps
        self.offsets = offs
        self.lastEpoch = eps.last ?? Self.minEpoch
        self.lastOffset = offs.last ?? initOff
    }

    @inline(__always)
    func offsetSeconds(forEpoch ep: Int, fallback tz: TimeZone) -> Int {
        if ep >= lastEpoch && ep < Self.maxEpoch { return lastOffset }
        if ep >= Self.minEpoch && ep < Self.maxEpoch {
            if epochs.isEmpty || ep < epochs[0] { return initialOffset }
            var lo = 0
            var hi = epochs.count &- 1
            while lo < hi {
                let mid = (lo &+ hi &+ 1) >> 1
                if epochs[mid] <= ep { lo = mid } else { hi = mid &- 1 }
            }
            return offsets[lo]
        }
        return tz.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ep)))
    }
}

private enum ScannerTZTableStore {
    private static let lock = NSLock()
    private static var tables: [String: ScannerTZTable] = [:]

    static func table(for tz: TimeZone) -> ScannerTZTable {
        let key = NativeScannerLogic.timeZoneStamp(for: tz)
        if let hit = lock.withLock({ tables[key] }) { return hit }
        let built = ScannerTZTable(timeZone: tz)
        lock.withLock {
            if tables.count >= 64 { tables.removeAll(keepingCapacity: true) }
            tables[key] = built
        }
        return built
    }
}

private final class LocalDayBracketCache {
    struct Bracket {
        let startUTC: Int
        let endUTC: Int
        let dayKey: String
        let startOffsetSec: Int
        let hasDST: Bool
    }

    let timeZone: TimeZone
    private let tzTable: ScannerTZTable
    private var cache: [Int: Bracket] = [:]

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
        self.tzTable = ScannerTZTableStore.table(for: timeZone)
    }

    @inline(__always)
    func offsetSec(forEpoch ep: Int) -> Int {
        tzTable.offsetSeconds(forEpoch: ep, fallback: timeZone)
    }

    @inline(__always)
    func localCivilDay(forEpoch ep: Int) -> Int {
        let localSec = ep &+ offsetSec(forEpoch: ep)
        var q = localSec / 86_400
        if localSec % 86_400 < 0 { q &-= 1 }
        return q
    }

    private static func bsearchFirst(_ loInit: Int, _ hiInit: Int, _ pred: (Int) -> Bool) -> Int {
        var lo = loInit
        var hi = hiInit
        while hi &- lo > 1 {
            let mid = lo &+ ((hi &- lo) >> 1)
            if pred(mid) { hi = mid } else { lo = mid }
        }
        return hi
    }

    func bracket(forEpoch ep: Int) -> Bracket {
        var bucket = ep / 86_400
        if ep % 86_400 < 0 { bucket &-= 1 }
        if let h = cache[bucket], h.startUTC <= ep && ep < h.endUTC { return h }
        if let h = cache[bucket &- 1], h.startUTC <= ep && ep < h.endUTC { return h }
        if let h = cache[bucket &+ 1], h.startUTC <= ep && ep < h.endUTC { return h }

        let offS = offsetSec(forEpoch: ep)
        let day = localCivilDay(forEpoch: ep)
        let dk = AppDate.formatDayKey(civilDays: day)
        let cs = day &* 86_400 &- offS
        let ce = cs &+ 86_400
        if cs <= ep && ep < ce {
            if localCivilDay(forEpoch: cs) == day
                && localCivilDay(forEpoch: ce &- 1) == day
                && offsetSec(forEpoch: cs) == offS
                && offsetSec(forEpoch: ce &- 1) == offS
                && localCivilDay(forEpoch: ce) != day
                && localCivilDay(forEpoch: cs &- 1) != day {
                let rec = Bracket(startUTC: cs, endUTC: ce, dayKey: dk, startOffsetSec: offS, hasDST: false)
                cache[bucket] = rec
                return rec
            }
        }
        let startUTC = Self.bsearchFirst(ep &- 93_600, ep) { localCivilDay(forEpoch: $0) == day }
        let endUTC = Self.bsearchFirst(ep, ep &+ 93_600) { localCivilDay(forEpoch: $0) != day }
        let sOff = offsetSec(forEpoch: startUTC)
        let eOff = offsetSec(forEpoch: endUTC &- 1)
        let rec = Bracket(startUTC: startUTC, endUTC: endUTC, dayKey: dk, startOffsetSec: sOff, hasDST: (sOff != eOff) || (endUTC &- startUTC != 86_400))
        cache[bucket] = rec
        return rec
    }

    func localMidnightEpoch(civilDay day: Int) -> Int {
        let utcMid = day &* 86_400
        var probe = utcMid &- offsetSec(forEpoch: utcMid)
        var probeDay = localCivilDay(forEpoch: probe)
        var guardSteps = 0
        while probeDay < day && guardSteps < 4 {
            probe &+= 43_200
            probeDay = localCivilDay(forEpoch: probe)
            guardSteps &+= 1
        }
        while probeDay > day && guardSteps < 8 {
            probe &-= 43_200
            probeDay = localCivilDay(forEpoch: probe)
            guardSteps &+= 1
        }
        return bracket(forEpoch: probe).startUTC
    }

    func splitEpochInterval(startEpoch sEp: Int, endEpoch eEp: Int) -> [(dayKey: String, wallStart: Int, wallEnd: Int, duration: Int, utcStart: Int, utcEnd: Int)] {
        var pieces: [(String, Int, Int, Int, Int, Int)] = []
        var cur = sEp
        while true {
            let br = bracket(forEpoch: cur)
            let segE = eEp <= br.endUTC ? eEp : br.endUTC
            if !br.hasDST {
                pieces.append((br.dayKey, cur &- br.startUTC, segE &- br.startUTC, segE &- cur, cur, segE))
            } else {
                let comps = AppDate.parseDayKeyComponents(br.dayKey, minYear: 1970, maxYear: 9999)
                let dayEp = comps.map { AppDate.daysFromCivil(year: $0.year, month: $0.month, day: $0.day) &* 86_400 } ?? (localCivilDay(forEpoch: cur) &* 86_400)
                var sub = cur
                while true {
                    let sOff = offsetSec(forEpoch: sub)
                    let eOff = offsetSec(forEpoch: segE > sub ? (segE &- 1) : sub)
                    let nxt = (eOff == sOff) ? segE : Self.bsearchFirst(sub, segE) { offsetSec(forEpoch: $0) != sOff }
                    let ws = min(max(sub &+ sOff &- dayEp, 0), 86_400)
                    let we = min(max(nxt &+ sOff &- dayEp, 0), 86_400)
                    pieces.append((br.dayKey, ws, we, nxt &- sub, sub, nxt))
                    if nxt >= segE { break }
                    sub = nxt
                }
            }
            if segE >= eEp { break }
            cur = segE
        }
        return pieces
    }
}

// MARK: - Core Pure Scanner Logic

public enum NativeScannerLogic {
    public static let version = "3.4.0"
    public static let scanCacheFormatVersion: UInt32 = 4
    public static let defaultGapMinutes = 10

    private static let timeEpochMin = 0
    private static let timeEpochMax = 253_370_764_800 // 9999-01-01T00:00:00Z
    private static let cliffMinPrevContext = 50_000
    private static let cliffMinCurrInput = 50_000

    private static let modelClassRank: [String: Int] = {
        var r: [String: Int] = [:]
        for (i, c) in ModelClass.allCases.enumerated() { r[c.rawValue] = i }
        return r
    }()

    /// Exact single-rounding IEEE-754 binary64 -> decimal 10^-4 round-half-to-even (matches CPython `round(c, 4)`).
    @inline(__always)
    public static func safeCost(_ c: Double) -> Double {
        guard c.isFinite, c != 0.0 else { return 0.0 }
        let neg = c < 0.0
        let absC = abs(c)
        if absC >= 450_359_962_737.0 { // >= 2^52 / 10_000 -> fallback for astronomical values
            let r = (c * 10_000.0).rounded(.toNearestOrEven) / 10_000.0
            return r == 0.0 ? 0.0 : r
        }
        let sig: UInt64
        let exp: Int
        if absC.floatingPointClass == .positiveSubnormal {
            sig = absC.significandBitPattern
            exp = -1074
        } else {
            sig = (UInt64(1) << 52) | absC.significandBitPattern
            exp = Int(absC.exponent) &- 52
        }
        if exp >= 0 { return c }
        let shift = -exp // >= 13 since absC < 4.5e11 < 2^39
        if shift >= 128 { return 0.0 }

        let (hi, lo) = sig.multipliedFullWidth(by: 10_000)
        var q: UInt64
        let halfBit: UInt64
        let sticky: UInt64
        if shift < 64 {
            q = (hi << (64 &- shift)) | (lo >> shift)
            halfBit = (lo >> (shift &- 1)) & 1
            sticky = shift == 1 ? 0 : (lo & ((UInt64(1) << (shift &- 1)) &- 1))
        } else if shift == 64 {
            q = hi
            halfBit = lo >> 63
            sticky = lo & 0x7FFF_FFFF_FFFF_FFFF
        } else {
            let s2 = shift &- 64 // 1...63
            q = hi >> s2
            halfBit = (hi >> (s2 &- 1)) & 1
            let hiRem = s2 == 1 ? 0 : (hi & ((UInt64(1) << (s2 &- 1)) &- 1))
            sticky = hiRem | lo
        }
        if halfBit == 1 && (sticky != 0 || (q & 1) == 1) {
            q &+= 1
        }
        if q == 0 { return 0.0 }
        let res = Double(q) / 10_000.0
        return neg ? -res : res
    }

    // MARK: - Protobuf Wire Reader & SQLite gen_metadata Supplement (CE-13n)

    @inline(__always)
    private static func readProtoVarint(_ buf: UnsafeBufferPointer<UInt8>, pos: inout Int, end: Int) -> UInt64? {
        guard pos < end else { return nil }
        let b0 = buf[pos]; pos &+= 1
        if b0 < 0x80 { return UInt64(b0) }
        var result: UInt64 = UInt64(b0 & 0x7F)
        var shift: UInt64 = 7
        while pos < end {
            let b = buf[pos]; pos &+= 1
            if shift == 63 && b > 1 { return nil } // CE-13n: reject > 2^64 - 1
            result |= UInt64(b & 0x7F) << shift
            if b < 0x80 { return result }
            shift &+= 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    @inline(__always)
    private static func skipProtoField(_ buf: UnsafeBufferPointer<UInt8>, pos: Int, end: Int, wireType: UInt64) -> Int? {
        var p = pos
        switch wireType {
        case 0:
            guard readProtoVarint(buf, pos: &p, end: end) != nil else { return nil }
            return p
        case 1:
            return end &- p >= 8 ? p &+ 8 : nil
        case 2:
            guard let len = readProtoVarint(buf, pos: &p, end: end), len <= UInt64(end &- p) else { return nil }
            return p &+ Int(len)
        case 5:
            return end &- p >= 4 ? p &+ 4 : nil
        default:
            return nil
        }
    }

    private static func isPythonPrintable(_ s: String) -> Bool {
        for sc in s.unicodeScalars {
            let v = sc.value
            if v < 128 {
                if v < 0x20 || v == 0x7F { return false }
            } else {
                switch sc.properties.generalCategory {
                case .control, .format, .surrogate, .privateUse, .unassigned,
                     .lineSeparator, .paragraphSeparator, .spaceSeparator:
                    return false
                default:
                    break
                }
            }
        }
        return true
    }

    private static func decodePrintableUTF8(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> String {
        guard end > start else { return "" }
        guard let decoded = String(bytes: UnsafeBufferPointer(rebasing: buf[start..<end]), encoding: .utf8) else { return "" }
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        return (!trimmed.isEmpty && isPythonPrintable(trimmed)) ? trimmed : ""
    }

    public static func decodeGenMetadataRow(_ blob: Data) -> (stepIndices: [Int], cacheWrite: Int, model: String) {
        blob.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return ([], 0, "") }
            return decodeGenMetadataRow(UnsafeBufferPointer(start: base, count: raw.count))
        }
    }

    public static func decodeGenMetadataRow(_ buf: UnsafeBufferPointer<UInt8>) -> (stepIndices: [Int], cacheWrite: Int, model: String) {
        let end = buf.count
        guard end > 0 else { return ([], 0, "") }

        var stepIndices: [Int] = []
        var bestCW: UInt64 = 0
        var modelId = ""
        var modelLabel = ""
        var pos = 0

        @inline(__always) func rvi(_ p: inout Int, _ lim: Int) -> UInt64? {
            guard p < lim else { return nil }
            let b0 = buf[p]; p &+= 1
            if b0 < 0x80 { return UInt64(b0) }
            if p < lim && buf[p] < 0x80 {
                let v = UInt64(b0 & 0x7F) | (UInt64(buf[p]) << 7)
                p &+= 1
                return v
            }
            p &-= 1
            return readProtoVarint(buf, pos: &p, end: lim)
        }

        while pos < end {
            guard let tag = rvi(&pos, end), (tag >> 3) > 0 else { return ([], 0, "") }
            let fnum = tag >> 3
            let wtype = tag & 7

            if fnum == 2 && wtype == 2 {
                guard let ln = rvi(&pos, end), ln <= UInt64(end &- pos) else { return ([], 0, "") }
                var sp = pos
                let se = pos &+ Int(ln)
                pos = se
                while sp < se {
                    let sb = buf[sp]
                    if sb < 0x80 {
                        stepIndices.append(Int(sb))
                        sp &+= 1
                    } else if sp &+ 1 < se && buf[sp &+ 1] < 0x80 {
                        stepIndices.append(Int(sb & 0x7F) | (Int(buf[sp &+ 1]) << 7))
                        sp &+= 2
                    } else {
                        let before = sp
                        guard let v = readProtoVarint(buf, pos: &sp, end: se), sp > before else { break }
                        if v <= UInt64(Int.max) { stepIndices.append(Int(v)) }
                    }
                }
            } else if fnum == 2 && wtype == 0 {
                guard let val = rvi(&pos, end) else { return ([], 0, "") }
                if val <= UInt64(Int.max) { stepIndices.append(Int(val)) }
            } else if fnum == 1 && wtype == 2 {
                guard let ln = rvi(&pos, end), ln <= UInt64(end &- pos) else { return ([], 0, "") }
                var cp = pos
                let ce = pos &+ Int(ln)
                pos = ce
                var cCW = bestCW
                var cMid = modelId
                var cMlab = modelLabel
                var cOk = true

                while cp < ce {
                    guard let t2 = rvi(&cp, ce), (t2 >> 3) > 0 else { cOk = false; break }
                    let f2 = t2 >> 3
                    let w2 = t2 & 7
                    if w2 == 2 {
                        guard let l2 = rvi(&cp, ce), l2 <= UInt64(ce &- cp) else { cOk = false; break }
                        let fieldLen = Int(l2)
                        if f2 == 4 {
                            var up = cp
                            let ue = cp &+ fieldLen
                            cp = ue
                            var uCW = cCW
                            var uOk = true
                            while up < ue {
                                var t3: UInt64 = UInt64(buf[up])
                                up &+= 1
                                if t3 >= 0x80 {
                                    up &-= 1
                                    guard let fullT3 = readProtoVarint(buf, pos: &up, end: ue) else { uOk = false; break }
                                    t3 = fullT3
                                }
                                let f3 = t3 >> 3
                                let w3 = t3 & 7
                                if f3 == 0 { uOk = false; break }
                                if w3 == 0 {
                                    if f3 == 4 {
                                        guard let v3 = rvi(&up, ue) else { uOk = false; break }
                                        if v3 > uCW { uCW = v3 }
                                    } else {
                                        let stP = up
                                        while up < ue && buf[up] >= 0x80 { up &+= 1 }
                                        if up >= ue || (up &- stP > 9) || (up &- stP == 9 && buf[up] > 1) {
                                            uOk = false; break
                                        }
                                        up &+= 1
                                    }
                                } else {
                                    guard let unxt = skipProtoField(buf, pos: up, end: ue, wireType: w3) else { uOk = false; break }
                                    up = unxt
                                }
                            }
                            if uOk { cCW = uCW }
                        } else if f2 == 19 && cMid.isEmpty {
                            cMid = decodePrintableUTF8(buf, start: cp, end: cp &+ fieldLen)
                            cp &+= fieldLen
                        } else if f2 == 21 && cMlab.isEmpty {
                            cMlab = decodePrintableUTF8(buf, start: cp, end: cp &+ fieldLen)
                            cp &+= fieldLen
                        } else {
                            cp &+= fieldLen
                        }
                    } else {
                        guard let cnxt = skipProtoField(buf, pos: cp, end: ce, wireType: w2) else { cOk = false; break }
                        cp = cnxt
                    }
                }
                if cOk {
                    bestCW = cCW
                    modelId = cMid
                    modelLabel = cMlab
                }
            } else {
                guard let nxt = skipProtoField(buf, pos: pos, end: end, wireType: wtype) else { return ([], 0, "") }
                pos = nxt
            }
        }
        return (stepIndices, Int(min(bestCW, UInt64(Int.max))), !modelId.isEmpty ? modelId : modelLabel)
    }

    /// Streaming zero-bloat protobuf decoder for multi-megabyte SQLite `gen_metadata.data` rows (up to 60+ MB).
    /// Validates every wire tag/length identically to `decodeGenMetadataRow` while skipping large unrelated
    /// length-delimited payloads inside `field 1` without reading or allocating their overflow pages.
    public static func decodeGenMetadataStream(
        totalBytes: Int,
        readSlice: (_ offset: Int, _ count: Int, _ into: UnsafeMutableBufferPointer<UInt8>) -> Bool
    ) -> (stepIndices: [Int], cacheWrite: Int, model: String) {
        guard totalBytes > 0 else { return ([], 0, "") }

        struct WindowReader {
            let total: Int
            var win: [UInt8]
            var winStart: Int = -1
            var winLen: Int = 0

            init(total: Int) {
                self.total = total
                self.win = [UInt8](repeating: 0, count: min(4096, max(64, total)))
            }

            mutating func byte(
                at pos: Int,
                _ readSlice: (_ offset: Int, _ count: Int, _ into: UnsafeMutableBufferPointer<UInt8>) -> Bool
            ) -> UInt8? {
                guard pos >= 0 && pos < total else { return nil }
                if pos < winStart || pos >= winStart &+ winLen {
                    let req = min(win.count, total &- pos)
                    let ok = win.withUnsafeMutableBufferPointer { buf in
                        readSlice(pos, req, UnsafeMutableBufferPointer(rebasing: buf[0..<req]))
                    }
                    guard ok else { return nil }
                    winStart = pos
                    winLen = req
                }
                return win[pos &- winStart]
            }

            mutating func readVarint(
                _ pos: inout Int,
                _ lim: Int,
                _ readSlice: (_ offset: Int, _ count: Int, _ into: UnsafeMutableBufferPointer<UInt8>) -> Bool
            ) -> UInt64? {
                guard pos < lim, let b0 = byte(at: pos, readSlice) else { return nil }
                pos &+= 1
                if b0 < 0x80 { return UInt64(b0) }
                var result = UInt64(b0 & 0x7F)
                var shift: UInt64 = 7
                while shift < 64 {
                    guard pos < lim, let b = byte(at: pos, readSlice) else { return nil }
                    pos &+= 1
                    if shift == 63 && b > 1 { return nil } // CE-13n >64-bit overflow reject
                    result |= UInt64(b & 0x7F) << shift
                    if b < 0x80 { return result }
                    shift &+= 7
                }
                return nil
            }

            mutating func skipField(
                pos: Int,
                lim: Int,
                wireType: UInt64,
                _ readSlice: (_ offset: Int, _ count: Int, _ into: UnsafeMutableBufferPointer<UInt8>) -> Bool
            ) -> Int? {
                switch wireType {
                case 0:
                    var p = pos
                    guard readVarint(&p, lim, readSlice) != nil else { return nil }
                    return p
                case 1:
                    return pos &+ 8 <= lim ? pos &+ 8 : nil
                case 2:
                    var p = pos
                    guard let ln = readVarint(&p, lim, readSlice), ln <= UInt64(lim &- p) else { return nil }
                    return p &+ Int(ln)
                case 5:
                    return pos &+ 4 <= lim ? pos &+ 4 : nil
                default:
                    return nil
                }
            }

            mutating func readPrintableString(
                start: Int,
                len: Int,
                _ readSlice: (_ offset: Int, _ count: Int, _ into: UnsafeMutableBufferPointer<UInt8>) -> Bool
            ) -> String {
                guard len > 0 && len <= 4096 else { return "" }
                var tmp = [UInt8](repeating: 0, count: len)
                let ok = tmp.withUnsafeMutableBufferPointer { buf in
                    readSlice(start, len, buf)
                }
                guard ok else { return "" }
                return tmp.withUnsafeBufferPointer { buf in
                    NativeScannerLogic.decodePrintableUTF8(buf, start: 0, end: len)
                }
            }
        }

        var reader = WindowReader(total: totalBytes)
        var stepIndices: [Int] = []
        var bestCW: UInt64 = 0
        var modelId = ""
        var modelLabel = ""
        var pos = 0
        let end = totalBytes

        while pos < end {
            guard let tag = reader.readVarint(&pos, end, readSlice), (tag >> 3) > 0 else { return ([], 0, "") }
            let fnum = tag >> 3
            let wtype = tag & 7

            if fnum == 2 && wtype == 2 {
                guard let ln = reader.readVarint(&pos, end, readSlice), ln <= UInt64(end &- pos) else { return ([], 0, "") }
                var sp = pos
                let se = pos &+ Int(ln)
                pos = se
                while sp < se {
                    let before = sp
                    guard let v = reader.readVarint(&sp, se, readSlice), sp > before else { break }
                    if v <= UInt64(Int.max) { stepIndices.append(Int(v)) }
                }
            } else if fnum == 2 && wtype == 0 {
                guard let val = reader.readVarint(&pos, end, readSlice) else { return ([], 0, "") }
                if val <= UInt64(Int.max) { stepIndices.append(Int(val)) }
            } else if fnum == 1 && wtype == 2 {
                guard let ln = reader.readVarint(&pos, end, readSlice), ln <= UInt64(end &- pos) else { return ([], 0, "") }
                var cp = pos
                let ce = pos &+ Int(ln)
                pos = ce
                var cCW = bestCW
                var cMid = modelId
                var cMlab = modelLabel
                var cOk = true

                while cp < ce {
                    guard let t2 = reader.readVarint(&cp, ce, readSlice), (t2 >> 3) > 0 else { cOk = false; break }
                    let f2 = t2 >> 3
                    let w2 = t2 & 7
                    if w2 == 2 {
                        guard let l2 = reader.readVarint(&cp, ce, readSlice), l2 <= UInt64(ce &- cp) else { cOk = false; break }
                        let fieldLen = Int(l2)
                        if f2 == 4 {
                            var up = cp
                            let ue = cp &+ fieldLen
                            cp = ue
                            var uCW = cCW
                            var uOk = true
                            while up < ue {
                                guard let t3 = reader.readVarint(&up, ue, readSlice), (t3 >> 3) > 0 else { uOk = false; break }
                                let f3 = t3 >> 3
                                let w3 = t3 & 7
                                if w3 == 0 {
                                    guard let v3 = reader.readVarint(&up, ue, readSlice) else { uOk = false; break }
                                    if f3 == 4 && v3 > uCW { uCW = v3 }
                                } else {
                                    guard let unxt = reader.skipField(pos: up, lim: ue, wireType: w3, readSlice) else { uOk = false; break }
                                    up = unxt
                                }
                            }
                            if uOk { cCW = uCW }
                        } else if f2 == 19 && cMid.isEmpty {
                            cMid = reader.readPrintableString(start: cp, len: fieldLen, readSlice)
                            cp &+= fieldLen
                        } else if f2 == 21 && cMlab.isEmpty {
                            cMlab = reader.readPrintableString(start: cp, len: fieldLen, readSlice)
                            cp &+= fieldLen
                        } else {
                            cp &+= fieldLen
                        }
                    } else {
                        guard let cnxt = reader.skipField(pos: cp, lim: ce, wireType: w2, readSlice) else { cOk = false; break }
                        cp = cnxt
                    }
                }
                if cOk {
                    bestCW = cCW
                    modelId = cMid
                    modelLabel = cMlab
                }
            } else {
                guard let nxt = reader.skipField(pos: pos, lim: end, wireType: wtype, readSlice) else { return ([], 0, "") }
                pos = nxt
            }
        }
        return (stepIndices, Int(min(bestCW, UInt64(Int.max))), !modelId.isEmpty ? modelId : modelLabel)
    }

    public static func mergeGenMetadataRows(_ rows: [(index: Int, data: Data)]) -> (cacheWritesByStep: [Int: Int], modelsByStep: [Int: String]) {
        var cwMap: [Int: Int] = [:]
        var modelMap: [Int: String] = [:]
        for (idx, data) in rows {
            guard !data.isEmpty else { continue }
            let (f2, cw, mdl) = decodeGenMetadataRow(data)
            let validF2 = f2.filter { $0 >= 0 }
            let targets: [Int] = !validF2.isEmpty ? validF2 : (idx >= 0 ? [idx] : [])
            for s in targets {
                if cw > (cwMap[s] ?? 0) { cwMap[s] = cw }
                if !mdl.isEmpty && modelMap[s] == nil { modelMap[s] = mdl }
            }
        }
        return (cwMap, modelMap)
    }

    // MARK: - Workspace URI Protobuf & Normalization

    public static func decodeSummaryWorkspaceURIs(_ blob: Data) -> [String] {
        guard !blob.isEmpty else { return [] }
        return blob.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return [] }
            let buf = UnsafeBufferPointer(start: base, count: raw.count)
            let end = buf.count
            var out: [String] = []
            var pos = 0
            while pos < end {
                guard let tag = readProtoVarint(buf, pos: &pos, end: end), (tag >> 3) > 0 else { return out }
                let fnum = tag >> 3
                let wtype = tag & 7
                if fnum == 9 && wtype == 2 {
                    guard let ln = readProtoVarint(buf, pos: &pos, end: end), ln <= UInt64(end &- pos) else { return out }
                    let subS = pos
                    let subE = pos &+ Int(ln)
                    pos = subE
                    let direct = decodePrintableUTF8(buf, start: subS, end: subE)
                    if direct.hasPrefix("file://") || direct.hasPrefix("/") {
                        out.append(direct)
                        continue
                    }
                    var sp = subS
                    while sp < subE {
                        guard let t2 = readProtoVarint(buf, pos: &sp, end: subE), (t2 >> 3) > 0 else { break }
                        let w2 = t2 & 7
                        if w2 == 2 {
                            guard let l2 = readProtoVarint(buf, pos: &sp, end: subE), l2 <= UInt64(subE &- sp) else { break }
                            let cand = decodePrintableUTF8(buf, start: sp, end: sp &+ Int(l2))
                            sp &+= Int(l2)
                            if cand.hasPrefix("file://") || cand.hasPrefix("/") {
                                out.append(cand)
                            }
                        } else {
                            guard let nxt2 = skipProtoField(buf, pos: sp, end: subE, wireType: w2) else { break }
                            sp = nxt2
                        }
                    }
                } else {
                    guard let nxt = skipProtoField(buf, pos: pos, end: end, wireType: wtype) else { return out }
                    pos = nxt
                }
            }
            return out
        }
    }

    private static func unquotePercentUTF8(_ s: String) -> String {
        guard s.utf8.contains(0x25) else { return s } // '%'
        return AppDate.withReadOnlyUTF8(s) { buf in
            let n = buf.count
            var out: [UInt8] = []
            out.reserveCapacity(n)
            var i = 0
            while i < n {
                if buf[i] == 0x25, i &+ 2 < n,
                   let hi = NativeJSONScanner.hexDigit(buf[i &+ 1]),
                   let lo = NativeJSONScanner.hexDigit(buf[i &+ 2]) {
                    out.append((hi << 4) | lo)
                    i &+= 3
                } else {
                    out.append(buf[i])
                    i &+= 1
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    @inline(__always)
    private static func rstripSlashes(_ s: String) -> String {
        var end = s.endIndex
        while end > s.startIndex && s[s.index(before: end)] == "/" {
            end = s.index(before: end)
        }
        return String(s[..<end])
    }

    public static func normalizeWorkspaceURI(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var u: String
        if s.hasPrefix("file://") {
            u = String(s.dropFirst(7))
            if u.hasPrefix("localhost/") {
                u = "/" + u.dropFirst(10)
            }
            u = unquotePercentUTF8(u)
        } else {
            u = s
        }
        if u.count > 1 {
            let trimmed = rstripSlashes(u)
            u = trimmed.isEmpty ? "/" : trimmed
        }
        return u.isEmpty ? nil : u
    }

    public static func pickBestWorkspace(_ uris: [String], homeDir: String) -> String? {
        let normed = uris.compactMap(normalizeWorkspaceURI)
        guard !normed.isEmpty else { return nil }
        let homeClean = rstripSlashes(homeDir)
        let nonHome = normed.filter { $0 != homeClean && $0 != "~" }
        let best: String
        if nonHome.isEmpty {
            best = "~"
        } else {
            var bestCand = nonHome[0]
            var bestSlashes = bestCand.utf8.reduce(0) { $0 &+ ($1 == 47 ? 1 : 0) }
            var bestLen = bestCand.unicodeScalars.count
            for p in nonHome.dropFirst() {
                let sc = p.utf8.reduce(0) { $0 &+ ($1 == 47 ? 1 : 0) }
                let ln = p.unicodeScalars.count
                if sc > bestSlashes || (sc == bestSlashes && ln > bestLen) {
                    bestCand = p
                    bestSlashes = sc
                    bestLen = ln
                }
            }
            best = bestCand
        }
        if best == homeClean || best == "~" { return "~" }
        if !homeClean.isEmpty && best.hasPrefix(homeClean + "/") {
            return "~" + best.dropFirst(homeClean.count)
        }
        return best
    }

    public static func workspaceDisplayName(_ project: String, homeDir: String) -> String {
        var p = project.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.count > 1 {
            let trimmed = rstripSlashes(p)
            p = trimmed.isEmpty ? "/" : trimmed
        }
        guard !p.isEmpty else { return "unknown" }
        let hs = rstripSlashes(homeDir)
        if p == hs || p == "~" { return "~" }
        if !hs.isEmpty && p.hasPrefix(hs + "/") {
            p = "~" + p.dropFirst(hs.count)
        }
        if let slashIdx = p.lastIndex(of: "/") {
            let base = String(p[p.index(after: slashIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty { return base }
        }
        return p
    }

    // MARK: - Sentinel, ISO-8601 Timestamp Parsing & Formatting (CE-13l)

    private static func isSentinelTimestampBytes(_ buf: UnsafeBufferPointer<UInt8>, start rawS: Int, end rawE: Int) -> Bool {
        var s = rawS
        var e = rawE
        while s < e && buf[s] <= 0x20 { s &+= 1 }
        while e > s && buf[e &- 1] <= 0x20 { e &-= 1 }
        let len = e &- s
        guard len > 0 else { return false }
        let b0 = buf[s]
        if b0 == 48 { // '0'
            if len >= 10 && NativeJSONScanner.eqASCII(buf, s, s &+ 10, "0001-01-01") { return true }
            if len >= 5 && NativeJSONScanner.eqASCII(buf, s, s &+ 5, "0000-") { return true }
            return len >= 4 && AppDate.asciiInt4(buf, s) >= 0
        }
        if b0 == 49 && len >= 4 { // '1'
            let yr = AppDate.asciiInt4(buf, s)
            return yr >= 0 && yr < 1970
        }
        return false
    }

    public static func isSentinelTimestamp(_ raw: String?) -> Bool {
        guard let raw = raw, !raw.isEmpty else { return false }
        return AppDate.withReadOnlyUTF8(raw) { buf in
            if !buf.isEmpty && (buf[0] >= 128 || buf[buf.count &- 1] >= 128) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return AppDate.withReadOnlyUTF8(t) { isSentinelTimestampBytes($0, start: 0, end: $0.count) }
            }
            return isSentinelTimestampBytes(buf, start: 0, end: buf.count)
        }
    }

    private static func parseISOTimestampBytes(_ buf: UnsafeBufferPointer<UInt8>, start rawS: Int, end rawE: Int) -> (epochSec: Int, microsec: Int, tzOffsetSec: Int)? {
        var s = rawS
        var e = rawE
        while s < e && buf[s] <= 0x20 { s &+= 1 }
        while e > s && buf[e &- 1] <= 0x20 { e &-= 1 }
        let n = e &- s
        guard n >= 20, buf[s] != 48,
              buf[s &+ 4] == 45, buf[s &+ 7] == 45,
              (buf[s &+ 10] == 84 || buf[s &+ 10] == 116 || buf[s &+ 10] == 32),
              buf[s &+ 13] == 58, buf[s &+ 16] == 58 else { return nil }

        let y = AppDate.asciiInt4(buf, s)
        let mo = AppDate.asciiInt2(buf, s &+ 5)
        let d = AppDate.asciiInt2(buf, s &+ 8)
        let hh = AppDate.asciiInt2(buf, s &+ 11)
        let mm = AppDate.asciiInt2(buf, s &+ 14)
        let ss = AppDate.asciiInt2(buf, s &+ 17)
        guard y >= 1970, y <= 9998,
              mo >= 1, mo <= 12,
              d >= 1, d <= AppDate.gregorianDaysInMonth(year: y, month: mo),
              hh >= 0, hh <= 23,
              mm >= 0, mm <= 59,
              ss >= 0, ss <= 60 else { return nil }

        let baseEp = AppDate.daysFromCivil(year: y, month: mo, day: d) &* 86_400 &+ hh &* 3600 &+ mm &* 60 &+ ss

        if n == 20 && (buf[s &+ 19] == 90 || buf[s &+ 19] == 122) {
            return (baseEp >= timeEpochMin && baseEp < timeEpochMax) ? (baseEp, 0, 0) : nil
        }

        var usec = 0
        var tzStart = s &+ 19
        let c19 = buf[s &+ 19]
        if c19 == 46 || c19 == 44 { // '.' or ','
            let lastB = buf[e &- 1]
            if lastB == 90 || lastB == 122 {
                tzStart = e &- 1
            } else {
                var p = s &+ 20
                var foundPlus = -1
                var foundMinus = -1
                while p < e {
                    if buf[p] == 43 && foundPlus == -1 { foundPlus = p; break }
                    if buf[p] == 45 && foundMinus == -1 { foundMinus = p }
                    p &+= 1
                }
                tzStart = foundPlus != -1 ? foundPlus : foundMinus
                guard tzStart != -1 else { return nil }
            }
            let fracStart = s &+ 20
            let fracLen = tzStart &- fracStart
            guard fracLen > 0 else { return nil }
            var acc = 0
            var k = 0
            while k < fracLen {
                let db = buf[fracStart &+ k]
                guard db >= 48 && db <= 57 else { return nil }
                if k < 6 { acc = acc &* 10 &+ Int(db &- 48) }
                k &+= 1
            }
            var pad = fracLen
            while pad < 6 { acc &*= 10; pad &+= 1 }
            usec = acc
        }

        let tzLen = e &- tzStart
        guard tzLen > 0 else { return nil }
        let tzOff: Int
        let tb0 = buf[tzStart]
        if tzLen == 1 && (tb0 == 90 || tb0 == 122) {
            tzOff = 0
        } else if tb0 == 43 || tb0 == 45 {
            let sign = (tb0 == 43) ? 1 : -1
            let remLen = tzLen &- 1
            let tzh: Int
            let tzm: Int
            if remLen == 5 && buf[tzStart &+ 3] == 58 {
                tzh = AppDate.asciiInt2(buf, tzStart &+ 1)
                tzm = AppDate.asciiInt2(buf, tzStart &+ 4)
            } else if remLen == 4 {
                tzh = AppDate.asciiInt2(buf, tzStart &+ 1)
                tzm = AppDate.asciiInt2(buf, tzStart &+ 3)
            } else if remLen == 2 {
                tzh = AppDate.asciiInt2(buf, tzStart &+ 1)
                tzm = 0
            } else {
                return nil
            }
            guard tzh >= 0 && tzh <= 23 && tzm >= 0 && tzm <= 59 else { return nil }
            tzOff = sign &* (tzh &* 3600 &+ tzm &* 60)
        } else {
            return nil
        }

        let ep = baseEp &- tzOff
        guard ep >= timeEpochMin && ep < timeEpochMax else { return nil }
        return (ep, usec, tzOff)
    }

    public static func parseISOTimestamp(_ raw: String) -> (epochSec: Int, microsec: Int, tzOffsetSec: Int)? {
        guard raw.utf8.count >= 20 else { return nil }
        return AppDate.withReadOnlyUTF8(raw) { buf in
            if !buf.isEmpty && (buf[0] >= 128 || buf[buf.count &- 1] >= 128) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return AppDate.withReadOnlyUTF8(t) { parseISOTimestampBytes($0, start: 0, end: $0.count) }
            }
            return parseISOTimestampBytes(buf, start: 0, end: buf.count)
        }
    }

    public static func formatISOFromEpoch(epochSec: Int, microsec: Int, tzOffsetSec: Int) -> String {
        let localSec = epochSec &+ tzOffsetSec
        var days = localSec / 86_400
        var rem = localSec % 86_400
        if rem < 0 { rem &+= 86_400; days &-= 1 }
        let c = AppDate.civilFromDays(days)
        let hh = rem / 3600
        let mm = (rem % 3600) / 60
        let ss = rem % 60
        let clampedUsec = min(max(microsec, 0), 999_999)

        let sign = tzOffsetSec >= 0 ? "+" : "-"
        let absOff = abs(tzOffsetSec)
        let th = absOff / 3600
        let tm = (absOff % 3600) / 60
        let ts = absOff % 60

        let datePart = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", c.year, c.month, c.day, hh, mm, ss)
        let fracPart = clampedUsec > 0 ? String(format: ".%06d", clampedUsec) : ""
        let tzPart = ts == 0 ? String(format: "%@%02d:%02d", sign, th, tm) : String(format: "%@%02d:%02d:%02d", sign, th, tm, ts)
        return datePart + fracPart + tzPart
    }

    // MARK: - Cache Cliff Excess Tokens (Overflow-Free Exact Integer Math)

    public static func cacheCliffExcessTokens(prevInput: Int, prevCacheRead: Int, currInput: Int, currCacheRead: Int) -> (isCliff: Bool, excessTokens: Int) {
        guard prevInput >= 0, prevCacheRead >= 0, currInput >= 0, currCacheRead >= 0 else { return (false, 0) }
        let prevCtxSum = prevInput.addingReportingOverflow(prevCacheRead)
        let prevCtx = prevCtxSum.overflow ? Int.max : prevCtxSum.partialValue
        if prevCtx < cliffMinPrevContext { return (false, 0) }
        // prev_cr * 2 < prev_ctx <=> prev_cr < prev_inp
        if prevCacheRead < prevInput { return (false, 0) }
        if currInput < cliffMinCurrInput { return (false, 0) }
        let currCtxSum = currInput.addingReportingOverflow(currCacheRead)
        let currCtx = currCtxSum.overflow ? Int.max : currCtxSum.partialValue
        // curr_ctx * 2 < prev_ctx (128-bit exact comparison)
        let c2 = UInt64(currCtx).multipliedFullWidth(by: 2)
        if c2.high == 0 && c2.low < UInt64(prevCtx) { return (false, 0) }
        // curr_cr * 20 >= curr_ctx * 3 (128-bit exact comparison)
        let cr20 = UInt64(currCacheRead).multipliedFullWidth(by: 20)
        let ctx3 = UInt64(currCtx).multipliedFullWidth(by: 3)
        if cr20.high > ctx3.high || (cr20.high == ctx3.high && cr20.low >= ctx3.low) { return (false, 0) }
        // (prev_cr * 85) // 100 - curr_cr without overflow
        let floor85 = (prevCacheRead / 100) &* 85 &+ ((prevCacheRead % 100) &* 85) / 100
        if floor85 <= currCacheRead { return (true, 0) }
        let excess = floor85 &- currCacheRead
        return (true, excess > currInput ? currInput : excess)
    }

    private static func computeCacheCliffs(_ records: [NativeStepRecord]) -> (cliffs: [String: [String: NativeCliffAccum]], cliffsNoTs: [String: [String: NativeCliffAccum]]) {
        var cliffs: [String: [String: NativeCliffAccum]] = [:]
        var cliffsNoTs: [String: [String: NativeCliffAccum]] = [:]
        var prevInp = 0
        var prevCR = 0
        var hasPrev = false
        for r in records {
            if hasPrev {
                let (isCliff, excess) = cacheCliffExcessTokens(prevInput: prevInp, prevCacheRead: prevCR, currInput: r.inputTokens, currCacheRead: r.cacheRead)
                if isCliff {
                    if r.hasNoTimestamp {
                        var dayMap = cliffsNoTs[r.dayKey] ?? [:]
                        var cur = dayMap[r.model] ?? NativeCliffAccum()
                        cur.count &+= 1
                        cur.excessTokens &+= excess
                        dayMap[r.model] = cur
                        cliffsNoTs[r.dayKey] = dayMap
                    } else {
                        var dayMap = cliffs[r.dayKey] ?? [:]
                        var cur = dayMap[r.model] ?? NativeCliffAccum()
                        cur.count &+= 1
                        cur.excessTokens &+= excess
                        dayMap[r.model] = cur
                        cliffs[r.dayKey] = dayMap
                    }
                }
            }
            prevInp = r.inputTokens
            prevCR = r.cacheRead
            hasPrev = true
        }
        return (cliffs, cliffsNoTs)
    }

    // MARK: - Range Spec Resolution

    public static func resolveRangeSpec(_ spec: String, now: Date = Date(), timeZone: TimeZone = .current) -> NativeResolvedRange? {
        let nowEp = Int(floor(now.timeIntervalSince1970))
        let tzCache = LocalDayBracketCache(timeZone: timeZone)
        let todayCivil = tzCache.localCivilDay(forEpoch: nowEp)

        let startCivil: Int
        let endCivil: Int

        switch spec {
        case "today":
            startCivil = todayCivil
            endCivil = todayCivil &+ 1
        case "week":
            startCivil = todayCivil &- AppDate.daysFromMonday(civilDays: todayCivil)
            endCivil = todayCivil &+ 1
        case "month":
            let c = AppDate.civilFromDays(todayCivil)
            startCivil = AppDate.daysFromCivil(year: c.year, month: c.month, day: 1)
            endCivil = todayCivil &+ 1
        default:
            if spec.contains(":") {
                let parts = spec.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2,
                      let sc = AppDate.parseDayKeyComponents(String(parts[0])),
                      let ec = AppDate.parseDayKeyComponents(String(parts[1])) else { return nil }
                let sDay = AppDate.daysFromCivil(year: sc.year, month: sc.month, day: sc.day)
                let eDay = AppDate.daysFromCivil(year: ec.year, month: ec.month, day: ec.day)
                guard sDay <= eDay else { return nil }
                startCivil = sDay
                endCivil = eDay &+ 1
            } else {
                guard let dc = AppDate.parseDayKeyComponents(spec) else { return nil }
                let dDay = AppDate.daysFromCivil(year: dc.year, month: dc.month, day: dc.day)
                startCivil = dDay
                endCivil = dDay &+ 1
            }
        }

        let startDayKey = AppDate.formatDayKey(civilDays: startCivil)
        let endExclusiveDayKey = AppDate.formatDayKey(civilDays: endCivil)
        let startUTC = tzCache.localMidnightEpoch(civilDay: startCivil)
        let endUTC = tzCache.localMidnightEpoch(civilDay: endCivil)
        return NativeResolvedRange(
            startDayKey: startDayKey,
            endExclusiveDayKey: endExclusiveDayKey,
            startEpoch: Double(startUTC),
            endEpoch: Double(endUTC),
            endUTCEpoch: endUTC
        )
    }

    // MARK: - High-Speed Zero-Copy SWAR JSONL Transcript Parser

    private enum LineStepType {
        case other
        case userInput
        case plannerResponse
        case checkpoint
    }

    private struct ParsedModelUsage {
        var hasInputTokensCamel = false
        var inputTokensCamel = 0
        var inputTokensSnake = 0
        var hasOutputTokensCamel = false
        var outputTokensCamel = 0
        var outputTokensSnake = 0
        var hasCacheReadCamel = false
        var cacheReadCamel = 0
        var hasCacheReadSnake = false
        var cacheReadSnake = 0
        var cacheReadShort = 0
        var hasCacheWriteCamel = false
        var cacheWriteCamel = 0
        var hasCacheWriteSnake = false
        var cacheWriteSnake = 0
        var cacheWriteShort = 0
        var modelRange: NativeJSONScanner.StrRange? = nil

        var inputTokens: Int { hasInputTokensCamel ? inputTokensCamel : inputTokensSnake }
        var outputTokens: Int { hasOutputTokensCamel ? outputTokensCamel : outputTokensSnake }
        var cacheRead: Int { hasCacheReadCamel ? cacheReadCamel : (hasCacheReadSnake ? cacheReadSnake : cacheReadShort) }
        var cacheWrite: Int { hasCacheWriteCamel ? cacheWriteCamel : (hasCacheWriteSnake ? cacheWriteSnake : cacheWriteShort) }
    }

    private struct ParsedTranscriptLine {
        var createdAtNonNull = false
        var createdAtRange: NativeJSONScanner.StrRange? = nil
        var timestampRange: NativeJSONScanner.StrRange? = nil
        var stepType: LineStepType = .other
        var contentRange: NativeJSONScanner.StrRange? = nil
        var stepIndex: Int? = nil
        var modelRange: NativeJSONScanner.StrRange? = nil
        var inputTokens = 0
        var outputTokens = 0
        var hasCacheReadTokensKey = false
        var cacheReadTokensVal = 0
        var cacheReadFallbackVal = 0
        var hasCacheWriteTokensKey = false
        var cacheWriteTokensVal = 0
        var cacheWriteFallbackVal = 0
        var hasModelUsageCamelKey = false
        var modelUsageCamel: ParsedModelUsage? = nil
        var modelUsageSnake: ParsedModelUsage? = nil
    }

    /// Exact byte matcher for `reference_scanner.py` `_FAST_GENERIC_HEAD_RE` within first 256 bytes.
    private static func matchFastGenericHead(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> (tsStart: Int, tsEnd: Int)? {
        let lim = min(end, start &+ 256)
        var i = start
        @inline(__always) func skipSpace() {
            while i < lim && NativeJSONScanner.isASCIIStripWS(buf[i]) { i &+= 1 }
        }
        @inline(__always) func expectLiteral(_ lit: StaticString) -> Bool {
            let n = lit.utf8CodeUnitCount
            guard i &+ n <= lim else { return false }
            let ok = NativeJSONScanner.eqASCII(buf, i, i &+ n, lit)
            if ok { i &+= n }
            return ok
        }
        @inline(__always) func skipQuotedFieldRest() -> Bool {
            skipSpace()
            guard i < lim, buf[i] == 0x3A else { return false } // ':'
            i &+= 1; skipSpace()
            guard i < lim, buf[i] == 0x22 else { return false } // '"'
            i &+= 1
            while i < lim && buf[i] != 0x22 { i &+= 1 }
            guard i < lim else { return false }
            i &+= 1; skipSpace()
            guard i < lim, buf[i] == 0x2C else { return false } // ','
            i &+= 1; skipSpace()
            return true
        }

        guard i < lim, buf[i] == 0x7B else { return nil } // '{'
        i &+= 1; skipSpace()
        guard expectLiteral("\"step_index\"") else { return nil }
        skipSpace(); guard i < lim, buf[i] == 0x3A else { return nil }; i &+= 1; skipSpace()
        let ds = i
        while i < lim && buf[i] >= 48 && buf[i] <= 57 { i &+= 1 }
        guard i > ds else { return nil }
        skipSpace(); guard i < lim, buf[i] == 0x2C else { return nil }; i &+= 1; skipSpace()

        // Optional `"source" : "..." ,`
        if expectLiteral("\"source\"") {
            guard skipQuotedFieldRest() else { return nil }
        }

        guard expectLiteral("\"type\"") else { return nil }
        skipSpace(); guard i < lim, buf[i] == 0x3A else { return nil }; i &+= 1; skipSpace()
        guard expectLiteral("\"GENERIC\"") || expectLiteral("\"SYSTEM_MESSAGE\"") else { return nil }
        skipSpace(); guard i < lim, buf[i] == 0x2C else { return nil }; i &+= 1; skipSpace()

        // Optional `"status" : "..." ,`
        if expectLiteral("\"status\"") {
            guard skipQuotedFieldRest() else { return nil }
        }

        guard expectLiteral("\"created_at\"") else { return nil }
        skipSpace(); guard i < lim, buf[i] == 0x3A else { return nil }; i &+= 1; skipSpace()
        guard i < lim, buf[i] == 0x22 else { return nil }
        i &+= 1
        let tsStart = i
        while i < lim && buf[i] != 0x22 { i &+= 1 }
        guard i > tsStart, i < lim else { return nil }
        return (tsStart, i)
    }

    private static func scanModelUsageObject(_ buf: UnsafeBufferPointer<UInt8>, _ i: inout Int, _ end: Int) -> ParsedModelUsage? {
        guard i < end, buf[i] == 0x7B else { return nil }
        i &+= 1
        NativeJSONScanner.skipWS(buf, &i, end)
        var mu = ParsedModelUsage()
        if i < end && buf[i] == 0x7D { i &+= 1; return mu }

        while i < end {
            NativeJSONScanner.skipWS(buf, &i, end)
            guard let k = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            let field: UInt8
            if !k.escaped {
                switch k.end &- k.start {
                case 5 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "model"): field = 11
                case 10 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_read"): field = 7
                case 11 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "inputTokens"): field = 1
                case 11 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_write"): field = 10
                case 12 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "input_tokens"): field = 2
                case 12 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "outputTokens"): field = 3
                case 13 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "output_tokens"): field = 4
                case 15 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cacheReadTokens"): field = 5
                case 16 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cacheWriteTokens"): field = 8
                case 17 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_read_tokens"): field = 6
                case 18 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_write_tokens"): field = 9
                default: field = 0
                }
            } else if let ks = NativeJSONScanner.decodeString(buf, k) {
                switch ks {
                case "inputTokens": field = 1
                case "input_tokens": field = 2
                case "outputTokens": field = 3
                case "output_tokens": field = 4
                case "cacheReadTokens": field = 5
                case "cache_read_tokens": field = 6
                case "cache_read": field = 7
                case "cacheWriteTokens": field = 8
                case "cache_write_tokens": field = 9
                case "cache_write": field = 10
                case "model": field = 11
                default: field = 0
                }
            } else {
                return nil
            }

            switch field {
            case 1:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.hasInputTokensCamel = true; mu.inputTokensCamel = r.value
            case 2:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.inputTokensSnake = r.value
            case 3:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.hasOutputTokensCamel = true; mu.outputTokensCamel = r.value
            case 4:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.outputTokensSnake = r.value
            case 5:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.hasCacheReadCamel = true; mu.cacheReadCamel = r.value
            case 6:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.hasCacheReadSnake = true; mu.cacheReadSnake = r.value
            case 7:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.cacheReadShort = r.value
            case 8:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.hasCacheWriteCamel = true; mu.cacheWriteCamel = r.value
            case 9:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.hasCacheWriteSnake = true; mu.cacheWriteSnake = r.value
            case 10:
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end); guard r.ok else { return nil }
                mu.cacheWriteShort = r.value
            case 11:
                if buf[i] == 0x22 {
                    guard let sr = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
                    mu.modelRange = sr
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
                    mu.modelRange = nil
                }
            default:
                guard NativeJSONScanner.skipValue(buf, &i, end, depth: 2) else { return nil }
            }

            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; return mu }
            return nil
        }
        return nil
    }

    private static func scanTranscriptLine(_ buf: UnsafeBufferPointer<UInt8>, start: Int, end: Int) -> ParsedTranscriptLine? {
        var i = start
        guard i < end, buf[i] == 0x7B else { return nil }
        i &+= 1
        NativeJSONScanner.skipWS(buf, &i, end)
        var line = ParsedTranscriptLine()
        if i < end && buf[i] == 0x7D {
            i &+= 1
            NativeJSONScanner.skipWS(buf, &i, end)
            return i == end ? line : nil
        }

        while i < end {
            NativeJSONScanner.skipWS(buf, &i, end)
            guard let k = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end, buf[i] == 0x3A else { return nil }
            i &+= 1
            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }

            let field: UInt8
            if !k.escaped {
                switch k.end &- k.start {
                case 4 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "type"): field = 1
                case 5 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "model"): field = 2
                case 7 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "content"): field = 3
                case 9 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "timestamp"): field = 4
                case 10 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "created_at"): field = 5
                case 10 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "step_index"): field = 6
                case 10 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_read"): field = 7
                case 10 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "modelUsage"): field = 8
                case 11 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_write"): field = 9
                case 11 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "model_usage"): field = 10
                case 12 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "input_tokens"): field = 11
                case 13 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "output_tokens"): field = 12
                case 17 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_read_tokens"): field = 13
                case 18 where NativeJSONScanner.eqASCII(buf, k.start, k.end, "cache_write_tokens"): field = 14
                default: field = 0
                }
            } else if let ks = NativeJSONScanner.decodeString(buf, k) {
                switch ks {
                case "type": field = 1
                case "model": field = 2
                case "content": field = 3
                case "timestamp": field = 4
                case "created_at": field = 5
                case "step_index": field = 6
                case "cache_read": field = 7
                case "modelUsage": field = 8
                case "cache_write": field = 9
                case "model_usage": field = 10
                case "input_tokens": field = 11
                case "output_tokens": field = 12
                case "cache_read_tokens": field = 13
                case "cache_write_tokens": field = 14
                default: field = 0
                }
            } else {
                return nil
            }

            switch field {
            case 1: // type
                if buf[i] == 0x22 {
                    guard let v = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
                    if !v.escaped {
                        let vl = v.end &- v.start
                        if vl == 16 && NativeJSONScanner.eqASCII(buf, v.start, v.end, "PLANNER_RESPONSE") {
                            line.stepType = .plannerResponse
                        } else if vl == 10 && NativeJSONScanner.eqASCII(buf, v.start, v.end, "CHECKPOINT") {
                            line.stepType = .checkpoint
                        } else if vl == 10 && NativeJSONScanner.eqASCII(buf, v.start, v.end, "USER_INPUT") {
                            line.stepType = .userInput
                        } else {
                            line.stepType = .other
                        }
                    } else if let s = NativeJSONScanner.decodeString(buf, v) {
                        switch s {
                        case "PLANNER_RESPONSE": line.stepType = .plannerResponse
                        case "CHECKPOINT": line.stepType = .checkpoint
                        case "USER_INPUT": line.stepType = .userInput
                        default: line.stepType = .other
                        }
                    } else {
                        return nil
                    }
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.stepType = .other
                }

            case 2: // model
                if buf[i] == 0x22 {
                    guard let v = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
                    line.modelRange = v
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.modelRange = nil
                }

            case 3: // content
                if buf[i] == 0x22 {
                    guard let v = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
                    line.contentRange = v
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.contentRange = nil
                }

            case 4: // timestamp
                if buf[i] == 0x22 {
                    guard let v = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
                    line.timestampRange = v
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.timestampRange = nil
                }

            case 5: // created_at
                if buf[i] == 0x22 {
                    guard let v = NativeJSONScanner.scanString(buf, &i, end) else { return nil }
                    line.createdAtNonNull = true
                    line.createdAtRange = v
                } else if buf[i] == 0x6E { // null
                    guard i &+ 4 <= end, buf[i &+ 1] == 0x75, buf[i &+ 2] == 0x6C, buf[i &+ 3] == 0x6C else { return nil }
                    i &+= 4
                    line.createdAtNonNull = false
                    line.createdAtRange = nil
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.createdAtNonNull = true
                    line.createdAtRange = nil
                }

            case 6: // step_index
                let r = NativeJSONScanner.parseStrictNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.stepIndex = r.value

            case 7: // cache_read
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.cacheReadFallbackVal = r.value

            case 8: // modelUsage
                line.hasModelUsageCamelKey = true
                if buf[i] == 0x7B {
                    guard let mu = scanModelUsageObject(buf, &i, end) else { return nil }
                    line.modelUsageCamel = mu
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.modelUsageCamel = nil
                }

            case 9: // cache_write
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.cacheWriteFallbackVal = r.value

            case 10: // model_usage
                if buf[i] == 0x7B {
                    guard let mu = scanModelUsageObject(buf, &i, end) else { return nil }
                    line.modelUsageSnake = mu
                } else {
                    guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
                    line.modelUsageSnake = nil
                }

            case 11: // input_tokens
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.inputTokens = r.value

            case 12: // output_tokens
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.outputTokens = r.value

            case 13: // cache_read_tokens
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.hasCacheReadTokensKey = true
                line.cacheReadTokensVal = r.value

            case 14: // cache_write_tokens
                let r = NativeJSONScanner.parseCoercedNonNegInt(buf, &i, end)
                guard r.ok else { return nil }
                line.hasCacheWriteTokensKey = true
                line.cacheWriteTokensVal = r.value

            default:
                guard NativeJSONScanner.skipValue(buf, &i, end, depth: 1) else { return nil }
            }

            NativeJSONScanner.skipWS(buf, &i, end)
            guard i < end else { return nil }
            if buf[i] == 0x2C { i &+= 1; continue }
            if buf[i] == 0x7D { i &+= 1; break }
            return nil
        }

        NativeJSONScanner.skipWS(buf, &i, end)
        return i == end ? line : nil
    }

    private static func cleanUserSnippet(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        // Case-insensitively strip `<USER_REQUEST>` and `</USER_REQUEST>`
        var cleaned = raw
        let openTag = "<USER_REQUEST>"
        let closeTag = "</USER_REQUEST>"
        while let r = cleaned.range(of: openTag, options: .caseInsensitive) {
            cleaned.removeSubrange(r)
        }
        while let r = cleaned.range(of: closeTag, options: .caseInsensitive) {
            cleaned.removeSubrange(r)
        }
        var outScalars = String.UnicodeScalarView()
        outScalars.reserveCapacity(60)
        var inWS = true
        var count = 0
        for sc in cleaned.unicodeScalars {
            let v = sc.value
            let isWS = v < 128
                ? (v == 32 || (v >= 9 && v <= 13))
                : CharacterSet.whitespacesAndNewlines.contains(sc)
            if isWS {
                inWS = true
            } else {
                if inWS && count > 0 {
                    outScalars.append(" ")
                    count &+= 1
                    if count >= 60 { break }
                }
                inWS = false
                outScalars.append(sc)
                count &+= 1
                if count >= 60 { break }
            }
        }
        return String(outScalars)
    }

    private struct SeenStepAccum {
        var rec: NativeStepRecord
        var sqliteSupp: Bool
        var isCP: Bool
    }

    public static func parseTranscriptBytes(
        _ buf: UnsafeBufferPointer<UInt8>,
        convId: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        dbSig: NativeDBSignature = .zero,
        sqliteCacheWrites: [Int: Int] = [:],
        sqliteModels: [Int: String] = [:],
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> NativeParsedFileEntry {
        let totalLen = buf.count
        guard totalLen > 0 else {
            return NativeParsedFileEntry(convId: convId, inode: inode, mtimeNs: mtimeNs, size: size, dbSig: dbSig)
        }

        let tzCache = LocalDayBracketCache(timeZone: timeZone)
        var events: [Int] = []
        var modelEvents: [(epoch: Int, cls: ModelClass)] = []
        var seenSteps: [Int: SeenStepAccum] = [:]
        var unindexed: [NativeStepRecord] = []
        var cpUnidxRecs: [(dayKey: String, noTs: Bool)] = []
        var countersByDay: [String: NativeDayLineCounters] = [:]
        var countersNoTs = NativeDayLineCounters.zero
        var firstMsg = ""
        var lastKnownModel = ""
        var firstTs: (epochSec: Int, microsec: Int, tzOffsetSec: Int)? = nil
        var peekTs: (epochSec: Int, microsec: Int, tzOffsetSec: Int)? = nil
        var lineNo = 0
        var skipped = 0
        var sentinel = 0
        var prefiltered = 0
        var nullTs = 0
        var timeEv = 0
        var sqliteUnidx = 0

        var ldS = -1
        var ldE = -1
        var ldKey = ""

        @inline(__always) func recordTimestamp(_ ts: (epochSec: Int, microsec: Int, tzOffsetSec: Int)) {
            events.append(ts.epochSec)
            timeEv &+= 1
            if lineNo == 1 { peekTs = ts }
            if let cur = firstTs {
                if ts.epochSec < cur.epochSec || (ts.epochSec == cur.epochSec && ts.microsec < cur.microsec) {
                    firstTs = ts
                    if peekTs == nil { peekTs = ts }
                }
            } else {
                firstTs = ts
                if peekTs == nil { peekTs = ts }
            }
        }

        @inline(__always) func decodeTrimmed(_ r: NativeJSONScanner.StrRange?) -> String {
            guard let r = r, r.end > r.start else { return "" }
            if !r.escaped {
                var a = r.start
                var b = r.end
                while a < b && NativeJSONScanner.isASCIIStripWS(buf[a]) { a &+= 1 }
                while b > a && NativeJSONScanner.isASCIIStripWS(buf[b &- 1]) { b &-= 1 }
                guard a < b else { return "" }
                if buf[a] < 128 && buf[b &- 1] < 128 {
                    return String(decoding: UnsafeBufferPointer(rebasing: buf[a..<b]), as: UTF8.self)
                }
            }
            guard let s = NativeJSONScanner.decodeString(buf, r) else { return "" }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var lineStart = 0
        let base = buf.baseAddress
        while lineStart < totalLen {
            var lineEnd = totalLen
            if let base = base, let nl = memchr(base.advanced(by: lineStart), 0x0A, totalLen &- lineStart) {
                lineEnd = UnsafePointer(nl.assumingMemoryBound(to: UInt8.self)) - base
            }
            let rawStart = lineStart
            let rawEnd = lineEnd
            lineStart = lineEnd &+ 1
            if rawStart == rawEnd { continue }
            lineNo &+= 1

            var s = rawStart
            var e = rawEnd
            if !(buf[s] == 0x7B && buf[e &- 1] == 0x7D) {
                while s < e && NativeJSONScanner.isASCIIStripWS(buf[s]) { s &+= 1 }
                while e > s && NativeJSONScanner.isASCIIStripWS(buf[e &- 1]) { e &-= 1 }
            }
            if s == e { continue }

            // Fast GENERIC / SYSTEM_MESSAGE head pre-filter matching `_FAST_GENERIC_HEAD_RE`
            let slen = e &- s
            if slen >= 64 && buf[e &- 2] == 0x22 && buf[e &- 1] == 0x7D,
               let head = matchFastGenericHead(buf, start: s, end: e) {
                var tsInfo = parseISOTimestampBytes(buf, start: head.tsStart, end: head.tsEnd)
                if tsInfo == nil {
                    // Check ASCII-only view for sentinel matching Python `tb.decode("ascii", errors="ignore")`
                    var asciiBytes: [UInt8] = []
                    asciiBytes.reserveCapacity(head.tsEnd &- head.tsStart)
                    var hasNonASCII = false
                    for k in head.tsStart..<head.tsEnd {
                        let b = buf[k]
                        if b < 128 { asciiBytes.append(b) } else { hasNonASCII = true }
                    }
                    if hasNonASCII {
                        let isSent = asciiBytes.withUnsafeBufferPointer { ab in
                            isSentinelTimestampBytes(ab, start: 0, end: ab.count)
                        }
                        if isSent { sentinel &+= 1; prefiltered &+= 1; continue }
                        tsInfo = asciiBytes.withUnsafeBufferPointer { ab in
                            parseISOTimestampBytes(ab, start: 0, end: ab.count)
                        }
                    } else if isSentinelTimestampBytes(buf, start: head.tsStart, end: head.tsEnd) {
                        sentinel &+= 1; prefiltered &+= 1; continue
                    }
                }
                if let ts = tsInfo {
                    recordTimestamp(ts)
                    prefiltered &+= 1
                    continue
                }
            }

            // Full strict zero-copy JSON object scan
            guard buf[s] == 0x7B && buf[e &- 1] == 0x7D,
                  let parsed = scanTranscriptLine(buf, start: s, end: e) else {
                skipped &+= 1
                continue
            }

            // Timestamp resolution: `created_at` (if present & non-null) else `timestamp`
            let tsRange = parsed.createdAtNonNull ? parsed.createdAtRange : parsed.timestampRange
            var tsInfo: (epochSec: Int, microsec: Int, tzOffsetSec: Int)? = nil
            if let tr = tsRange {
                if !tr.escaped {
                    if isSentinelTimestampBytes(buf, start: tr.start, end: tr.end) {
                        sentinel &+= 1
                        continue
                    }
                    tsInfo = parseISOTimestampBytes(buf, start: tr.start, end: tr.end)
                } else if let rawTsStr = NativeJSONScanner.decodeString(buf, tr) {
                    if isSentinelTimestamp(rawTsStr) {
                        sentinel &+= 1
                        continue
                    }
                    tsInfo = parseISOTimestamp(rawTsStr)
                }
            }

            var tsEv: Int? = nil
            if let ts = tsInfo {
                tsEv = ts.epochSec
                recordTimestamp(ts)
            }

            if firstMsg.isEmpty && parsed.stepType == .userInput,
               let cr = parsed.contentRange,
               let rawContent = NativeJSONScanner.decodeString(buf, cr) {
                firstMsg = cleanUserSnippet(rawContent)
            }

            guard parsed.stepType == .plannerResponse || parsed.stepType == .checkpoint else { continue }
            let isCP = (parsed.stepType == .checkpoint)
            let stepIdx = parsed.stepIndex

            var modelStr = decodeTrimmed(parsed.modelRange)
            if !modelStr.isEmpty && !modelStr.hasPrefix("<") {
                lastKnownModel = modelStr
            } else if let idx = stepIdx, let dbM = sqliteModels[idx] {
                modelStr = dbM
                lastKnownModel = dbM
            } else if !lastKnownModel.isEmpty {
                modelStr = lastKnownModel
            }

            if let ev = tsEv, !modelStr.isEmpty && !modelStr.hasPrefix("<") {
                modelEvents.append((ev, ModelClass.classify(modelStr)))
            }

            var inp = parsed.inputTokens
            var out = parsed.outputTokens
            var cr = parsed.hasCacheReadTokensKey ? parsed.cacheReadTokensVal : parsed.cacheReadFallbackVal
            var cw = parsed.hasCacheWriteTokensKey ? parsed.cacheWriteTokensVal : parsed.cacheWriteFallbackVal

            if inp == 0 && out == 0 && cr == 0 && cw == 0 {
                let mu = parsed.hasModelUsageCamelKey ? parsed.modelUsageCamel : parsed.modelUsageSnake
                if let mu = mu {
                    inp = mu.inputTokens
                    out = mu.outputTokens
                    cr = mu.cacheRead
                    cw = mu.cacheWrite
                    if modelStr.isEmpty {
                        let mm = decodeTrimmed(mu.modelRange)
                        if !mm.isEmpty && !mm.hasPrefix("<") {
                            modelStr = mm
                            lastKnownModel = mm
                        }
                    }
                }
            }

            var sqliteSupp = false
            if let idx = stepIdx, let dbCW = sqliteCacheWrites[idx], dbCW > cw {
                cw = dbCW
                sqliteSupp = true
            }
            if inp == 0 && out == 0 && cr == 0 && cw == 0 { continue }

            let noTs: Bool
            let dayKey: String
            if let ev = tsEv {
                noTs = false
                if !(ldS <= ev && ev < ldE) {
                    let br = tzCache.bracket(forEpoch: ev)
                    ldS = br.startUTC
                    ldE = br.endUTC
                    ldKey = br.dayKey
                }
                dayKey = ldKey
                var c = countersByDay[dayKey] ?? .zero
                c.rawUsage &+= 1
                countersByDay[dayKey] = c
            } else {
                noTs = true
                nullTs &+= 1
                dayKey = firstTs.map { tzCache.bracket(forEpoch: $0.epochSec).dayKey } ?? "unknown"
                countersNoTs.rawUsage &+= 1
            }

            if let idx = stepIdx {
                if var prev = seenSteps[idx] {
                    let ni = max(inp, prev.rec.inputTokens)
                    let no = max(out, prev.rec.outputTokens)
                    let ncw = max(cw, prev.rec.cacheWrite)
                    let ncr = max(cr, prev.rec.cacheRead)
                    if ni != prev.rec.inputTokens || no != prev.rec.outputTokens || ncw != prev.rec.cacheWrite || ncr != prev.rec.cacheRead {
                        prev.rec.inputTokens = ni
                        prev.rec.outputTokens = no
                        prev.rec.cacheWrite = ncw
                        prev.rec.cacheRead = ncr
                        if noTs {
                            countersNoTs.usageUpgraded &+= 1
                        } else {
                            countersByDay[dayKey, default: .zero].usageUpgraded &+= 1
                        }
                    }
                    if prev.rec.model.isEmpty && !modelStr.isEmpty {
                        prev.rec.model = modelStr
                    }
                    if prev.rec.hasNoTimestamp && !noTs {
                        // CE-10 fix: upgrade un-timestamped step when later line carries timestamp
                        prev.rec.dayKey = dayKey
                        prev.rec.hasNoTimestamp = false
                        if countersNoTs.uniqueMessages > 0 { countersNoTs.uniqueMessages &-= 1 }
                        countersByDay[dayKey, default: .zero].uniqueMessages &+= 1
                    }
                    if sqliteSupp { prev.sqliteSupp = true }
                    if isCP { prev.isCP = true }
                    seenSteps[idx] = prev
                    continue
                }
                if noTs {
                    countersNoTs.uniqueMessages &+= 1
                } else {
                    countersByDay[dayKey, default: .zero].uniqueMessages &+= 1
                }
                seenSteps[idx] = SeenStepAccum(
                    rec: NativeStepRecord(
                        dayKey: dayKey, model: modelStr,
                        inputTokens: inp, outputTokens: out, cacheWrite: cw, cacheRead: cr,
                        hasNoTimestamp: noTs
                    ),
                    sqliteSupp: sqliteSupp,
                    isCP: isCP
                )
            } else {
                if noTs {
                    countersNoTs.uniqueMessages &+= 1
                    countersNoTs.nullMsgId &+= 1
                } else {
                    var c = countersByDay[dayKey] ?? .zero
                    c.uniqueMessages &+= 1
                    c.nullMsgId &+= 1
                    countersByDay[dayKey] = c
                }
                unindexed.append(NativeStepRecord(
                    dayKey: dayKey, model: modelStr,
                    inputTokens: inp, outputTokens: out, cacheWrite: cw, cacheRead: cr,
                    hasNoTimestamp: noTs
                ))
                if sqliteSupp { sqliteUnidx &+= 1 }
                if isCP { cpUnidxRecs.append((dayKey, noTs)) }
            }
        }

        // Build final sorted outputs
        var agg: [String: [String: NativeModelTokenAccum]] = [:]
        var aggNoTs: [String: [String: NativeModelTokenAccum]] = [:]
        var stepsOut: [Int: NativeStepRecord] = [:]
        stepsOut.reserveCapacity(seenSteps.count)
        var orderedSteps: [NativeStepRecord] = []
        orderedSteps.reserveCapacity(seenSteps.count &+ unindexed.count)
        var cpSteps: [Int] = []
        var cpByDay: [String: Int] = [:]
        var cpNoTs = 0
        var sqliteTot = sqliteUnidx

        for idxInt in seenSteps.keys.sorted() {
            let entry = seenSteps[idxInt]!
            if entry.sqliteSupp { sqliteTot &+= 1 }
            stepsOut[idxInt] = entry.rec
            orderedSteps.append(entry.rec)
            if entry.isCP {
                cpSteps.append(idxInt)
                if entry.rec.hasNoTimestamp {
                    cpNoTs &+= 1
                } else {
                    cpByDay[entry.rec.dayKey, default: 0] &+= 1
                }
            }
        }
        if !unindexed.isEmpty {
            orderedSteps.append(contentsOf: unindexed)
        }
        for (dkU, noTsU) in cpUnidxRecs {
            if noTsU { cpNoTs &+= 1 } else { cpByDay[dkU, default: 0] &+= 1 }
        }
        for r in orderedSteps {
            if r.hasNoTimestamp {
                var dm = aggNoTs[r.dayKey] ?? [:]
                var acc = dm[r.model] ?? NativeModelTokenAccum()
                acc.inputTokens &+= r.inputTokens
                acc.outputTokens &+= r.outputTokens
                acc.cacheWrite &+= r.cacheWrite
                acc.cacheRead &+= r.cacheRead
                acc.messages &+= 1
                dm[r.model] = acc
                aggNoTs[r.dayKey] = dm
            } else {
                var dm = agg[r.dayKey] ?? [:]
                var acc = dm[r.model] ?? NativeModelTokenAccum()
                acc.inputTokens &+= r.inputTokens
                acc.outputTokens &+= r.outputTokens
                acc.cacheWrite &+= r.cacheWrite
                acc.cacheRead &+= r.cacheRead
                acc.messages &+= 1
                dm[r.model] = acc
                agg[r.dayKey] = dm
            }
        }

        let (cliffs, cliffsNoTs) = computeCacheCliffs(orderedSteps)

        var timeIvs: [NativeTimeIntervalTriple] = []
        if !events.isEmpty {
            events.sort()
            let gapSec = max(0, gapMinutes) &* 60
            var merged: [(start: Int, end: Int)] = []
            merged.reserveCapacity(min(events.count, 32))
            for t in events {
                if !merged.isEmpty && t &- merged[merged.count &- 1].end <= gapSec {
                    if t > merged[merged.count &- 1].end { merged[merged.count &- 1].end = t }
                } else {
                    merged.append((t, t))
                }
            }
            var counts: [[String: Int]] = Array(repeating: [:], count: merged.count)
            modelEvents.sort { $0.epoch < $1.epoch }
            var mi = 0
            for (ep, cls) in modelEvents {
                while mi < merged.count && merged[mi].end < ep { mi &+= 1 }
                if mi < merged.count {
                    counts[mi][cls.rawValue, default: 0] &+= 1
                }
            }
            timeIvs.reserveCapacity(merged.count)
            for (idx, iv) in merged.enumerated() {
                timeIvs.append(NativeTimeIntervalTriple(startEpoch: iv.start, endEpoch: iv.end, modelCounts: counts[idx]))
            }
        }

        return NativeParsedFileEntry(
            convId: convId,
            inode: inode,
            mtimeNs: mtimeNs,
            size: size,
            dbSig: dbSig,
            peekTs: peekTs.map { formatISOFromEpoch(epochSec: $0.epochSec, microsec: $0.microsec, tzOffsetSec: $0.tzOffsetSec) },
            firstMsg: firstMsg,
            firstTs: firstTs.map { formatISOFromEpoch(epochSec: $0.epochSec, microsec: $0.microsec, tzOffsetSec: $0.tzOffsetSec) },
            agg: agg,
            aggNoTs: aggNoTs,
            cliffs: cliffs,
            cliffsNoTs: cliffsNoTs,
            cpSteps: cpSteps,
            cpByDay: cpByDay,
            cpNoTs: cpNoTs,
            steps: stepsOut,
            unindexed: unindexed,
            countersByDay: countersByDay,
            countersNoTs: countersNoTs,
            skippedLines: skipped,
            sentinelTsLines: sentinel,
            sqliteSupplementedSteps: sqliteTot,
            prefilteredLines: prefiltered,
            nullTsLines: nullTs,
            time: timeIvs,
            timeEventLines: timeEv
        )
    }

    public static func parseTranscriptData(
        _ data: Data,
        convId: String,
        inode: UInt64 = 0,
        mtimeNs: Int64 = 0,
        size: Int64 = 0,
        dbSig: NativeDBSignature = .zero,
        sqliteCacheWrites: [Int: Int] = [:],
        sqliteModels: [Int: String] = [:],
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> NativeParsedFileEntry {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return NativeParsedFileEntry(convId: convId, inode: inode, mtimeNs: mtimeNs, size: size, dbSig: dbSig)
            }
            return parseTranscriptBytes(
                UnsafeBufferPointer(start: base, count: raw.count),
                convId: convId, inode: inode, mtimeNs: mtimeNs, size: size, dbSig: dbSig,
                sqliteCacheWrites: sqliteCacheWrites, sqliteModels: sqliteModels,
                gapMinutes: gapMinutes, timeZone: timeZone
            )
        }
    }

    // MARK: - Active Time Merging & Multi-Surface Aggregation (CE-08, CE-09, CE-10)

    private static func mergeTimeTriples(_ triples: [NativeTimeIntervalTriple], gapSeconds: Int, useMax: Bool) -> [NativeTimeIntervalTriple] {
        guard !triples.isEmpty else { return [] }
        let sorted = triples.sorted {
            if $0.startEpoch != $1.startEpoch { return $0.startEpoch < $1.startEpoch }
            return $0.endEpoch < $1.endEpoch
        }
        var merged: [NativeTimeIntervalTriple] = []
        merged.reserveCapacity(sorted.count)
        for t in sorted {
            if !merged.isEmpty && t.startEpoch &- merged[merged.count &- 1].endEpoch <= gapSeconds {
                let lastIdx = merged.count &- 1
                if t.endEpoch > merged[lastIdx].endEpoch { merged[lastIdx].endEpoch = t.endEpoch }
                for (cls, n) in t.modelCounts {
                    let prev = merged[lastIdx].modelCounts[cls] ?? 0
                    merged[lastIdx].modelCounts[cls] = useMax ? max(prev, n) : (prev &+ n)
                }
            } else {
                merged.append(t)
            }
        }
        return merged
    }

    private static func dominantModel(_ counts: [String: Int]) -> String? {
        guard !counts.isEmpty else { return nil }
        var bestKey: String? = nil
        var bestCount = -1
        var bestRank = Int.max
        for (k, v) in counts {
            let rank = modelClassRank[k] ?? Int.max
            if v > bestCount || (v == bestCount && rank < bestRank) {
                bestKey = k
                bestCount = v
                bestRank = rank
            }
        }
        return bestKey
    }

    private static func buildTimeDays(
        _ timeTriples: [NativeTimeIntervalTriple],
        startDayKey: String,
        endExclusiveDayKey: String,
        gapMinutes: Int,
        timeZone: TimeZone
    ) -> [String: DayTimeUsage] {
        guard let sc = AppDate.parseDayKeyComponents(startDayKey, minYear: 1970, maxYear: 9999),
              let ec = AppDate.parseDayKeyComponents(endExclusiveDayKey, minYear: 1970, maxYear: 9999) else {
            return [:]
        }
        let sDay = AppDate.daysFromCivil(year: sc.year, month: sc.month, day: sc.day)
        let eDay = AppDate.daysFromCivil(year: ec.year, month: ec.month, day: ec.day)
        guard sDay < eDay else { return [:] }

        var days: [String: DayTimeUsage] = [:]
        days.reserveCapacity(eDay &- sDay)
        for z in sDay..<eDay {
            days[AppDate.formatDayKey(civilDays: z)] = DayTimeUsage(intervals: [], totalSeconds: 0)
        }
        guard !timeTriples.isEmpty else { return days }

        let tzCache = LocalDayBracketCache(timeZone: timeZone)
        let gapSec = max(0, gapMinutes) &* 60
        let merged = mergeTimeTriples(timeTriples, gapSeconds: gapSec, useMax: false)

        var dayPieces: [String: [(start: Int, end: Int, model: String?)]] = [:]
        var dayUTCPieces: [String: [UTCEpochInterval]] = [:]
        var dayUTCSecs: [String: Int] = [:]
        var curS = -1
        var curE = -1
        var curKey = ""
        var curDST = true

        for triple in merged {
            let sEp = triple.startEpoch
            let eEp = triple.endEpoch
            let mdl = dominantModel(triple.modelCounts)
            if !(!curDST && curS <= sEp && eEp <= curE) {
                let br = tzCache.bracket(forEpoch: sEp)
                curS = br.startUTC
                curE = br.endUTC
                curKey = br.dayKey
                curDST = br.hasDST
            }
            if !curDST && curS <= sEp && eEp <= curE {
                if days[curKey] != nil {
                    dayPieces[curKey, default: []].append((sEp &- curS, eEp &- curS, mdl))
                    dayUTCPieces[curKey, default: []].append(UTCEpochInterval(startEpoch: sEp, endEpoch: eEp, model: mdl))
                    dayUTCSecs[curKey, default: 0] &+= (eEp &- sEp)
                }
                continue
            }
            for piece in tzCache.splitEpochInterval(startEpoch: sEp, endEpoch: eEp) {
                if days[piece.dayKey] != nil {
                    dayPieces[piece.dayKey, default: []].append((piece.wallStart, piece.wallEnd, mdl))
                    dayUTCPieces[piece.dayKey, default: []].append(UTCEpochInterval(startEpoch: piece.utcStart, endEpoch: piece.utcEnd, model: mdl))
                    dayUTCSecs[piece.dayKey, default: 0] &+= piece.duration
                }
            }
        }

        for (dk, rawPieces) in dayPieces {
            let sorted = rawPieces.count > 1
                ? rawPieces.sorted { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }
                : rawPieces
            var union: [ActiveInterval] = []
            union.reserveCapacity(sorted.count)
            for p in sorted {
                if !union.isEmpty && p.start <= union[union.count &- 1].endSec {
                    let prev = union[union.count &- 1]
                    let newEnd = max(prev.endSec, p.end)
                    let newMdl = prev.model ?? p.model
                    union[union.count &- 1] = ActiveInterval(startSec: prev.startSec, endSec: newEnd, model: newMdl)
                } else {
                    union.append(ActiveInterval(startSec: p.start, endSec: p.end, model: p.model))
                }
            }
            let utcMerged = UTCEpochInterval.union(dayUTCPieces[dk] ?? []).intervals
            days[dk] = DayTimeUsage(intervals: union, totalSeconds: dayUTCSecs[dk] ?? 0, utcIntervals: utcMerged)
        }
        return days
    }

    private struct MutableModelUsage {
        var inputTokens = 0
        var outputTokens = 0
        var cacheWrite = 0
        var cacheRead = 0
        var messages = 0
        var cost = 0.0
        var costComp = 0.0

        var totalTokens: Int { inputTokens &+ outputTokens &+ cacheWrite &+ cacheRead }
        var effectiveCost: Double { cost + costComp }

        @inline(__always)
        mutating func addCost(_ x: Double) {
            let t = cost + x
            if abs(cost) >= abs(x) {
                costComp += (cost - t) + x
            } else {
                costComp += (x - t) + cost
            }
            cost = t
        }

        mutating func add(_ other: MutableModelUsage) {
            inputTokens &+= other.inputTokens
            outputTokens &+= other.outputTokens
            cacheWrite &+= other.cacheWrite
            cacheRead &+= other.cacheRead
            messages &+= other.messages
            addCost(other.cost)
            costComp += other.costComp
        }
    }

    private final class MutableSessionAccum {
        let sessionId: String
        let surface: String
        let project: String
        var firstMsg = ""
        var firstTs: (epochSec: Int, microsec: Int, tzOffsetSec: Int)? = nil
        var models: [ModelClass: MutableModelUsage] = [:]
        var dailyModels: [String: [ModelClass: MutableModelUsage]] = [:]
        var cacheCliffs = 0
        var cacheCliffCost = 0.0
        var dailyCliffs: [String: (count: Int, cost: Double)] = [:]

        init(file: NativeDiscoveredFile) {
            self.sessionId = file.convId
            self.surface = file.surface
            self.project = file.project
        }
    }

    private struct MutableWorkspaceAccum {
        var cost = 0.0
        var costComp = 0.0
        var tokens = 0
        var sessions = 0

        @inline(__always)
        mutating func addCost(_ c: Double) {
            let t = cost + c
            if abs(cost) >= abs(c) {
                costComp += (cost - t) + c
            } else {
                costComp += (c - t) + cost
            }
            cost = t
        }

        @inline(__always)
        var effectiveCost: Double { cost + costComp }
    }

    private static func formatModelUsages(_ map: [ModelClass: MutableModelUsage]) -> (models: [ModelUsage], unroundedTotalCost: Double, totalMessages: Int, totalTokens: Int) {
        var out: [ModelUsage] = []
        out.reserveCapacity(map.count)
        var totalCost = 0.0
        var totalComp = 0.0
        var totalMessages = 0
        var totalTokens = 0
        for mc in ModelClass.allCases {
            guard let mu = map[mc] else { continue }
            let mcCost = mu.effectiveCost
            let t = totalCost + mcCost
            if abs(totalCost) >= abs(mcCost) {
                totalComp += (totalCost - t) + mcCost
            } else {
                totalComp += (mcCost - t) + totalCost
            }
            totalCost = t
            totalMessages &+= mu.messages
            totalTokens &+= mu.totalTokens
            out.append(ModelUsage(
                id: mc.rawValue,
                name: mc.displayName,
                cost: safeCost(mcCost),
                messages: mu.messages,
                inputTokens: mu.inputTokens,
                outputTokens: mu.outputTokens,
                cacheRead: mu.cacheRead,
                cacheWrite: mu.cacheWrite
            ))
        }
        return (out, totalCost + totalComp, totalMessages, totalTokens)
    }

    private static func formatTopWorkspaces(_ map: [String: MutableWorkspaceAccum], limit: Int = 5) -> [WorkspaceUsage] {
        let filtered = map.filter { $0.value.sessions > 0 && ($0.value.effectiveCost > 0.0 || $0.value.tokens > 0) }
        guard !filtered.isEmpty else { return [] }
        let ranked = filtered.sorted { a, b in
            let ac = a.value.effectiveCost
            let bc = b.value.effectiveCost
            if ac != bc { return ac > bc }
            if a.value.tokens != b.value.tokens { return a.value.tokens > b.value.tokens }
            if a.value.sessions != b.value.sessions { return a.value.sessions > b.value.sessions }
            return a.key < b.key
        }
        return ranked.prefix(limit).map { (name, acc) in
            WorkspaceUsage(name: name, cost: safeCost(acc.effectiveCost), tokens: acc.tokens, sessions: acc.sessions)
        }
    }

    public static func aggregate(
        entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)],
        startDayKey: String,
        endExclusiveDayKey: String,
        pricing: NativePricingCatalog,
        homeDir: String,
        includeSessions: Bool = false,
        gapMinutes: Int = defaultGapMinutes,
        skippedEncryptedPB: Int = 0,
        cacheHits: Int = 0,
        cacheMisses: Int = 0,
        cachePruned: Int = 0,
        filesFailed: Int = 0,
        cacheActive: Bool = true,
        timeZone: TimeZone = .current
    ) -> NativeScanReport {
        _ = cacheActive
        var diag = NativeScanDiagnostics(
            skippedEncryptedPB: skippedEncryptedPB,
            filesFailed: filesFailed,
            cacheHitFiles: cacheHits,
            cacheMissFiles: cacheMisses,
            cachePrunedFiles: cachePruned
        )

        var convOrder: [String] = []
        var parsedByConv: [String: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)]] = [:]
        parsedByConv.reserveCapacity(entries.count)
        for item in entries {
            let cid = item.file.convId
            if parsedByConv[cid] == nil {
                convOrder.append(cid)
                parsedByConv[cid] = [item]
            } else {
                parsedByConv[cid]!.append(item)
            }
        }

        var rateCache: [String: NativeTokenRates] = [:]
        @inline(__always) func ratesFor(_ modelStr: String) -> NativeTokenRates {
            if let hit = rateCache[modelStr] { return hit }
            let r = pricing.resolvedRates(for: modelStr)
            if rateCache.count < 4096 { rateCache[modelStr] = r }
            return r
        }

        func ingestEntryMeta(_ sdata: MutableSessionAccum, _ entry: NativeParsedFileEntry, addUnique: Bool) -> (raw: Int, nullId: Int, upgraded: Int) {
            if sdata.firstMsg.isEmpty && !entry.firstMsg.isEmpty {
                sdata.firstMsg = entry.firstMsg
            }
            if includeSessions, let ftStr = entry.firstTs, let parsed = parseISOTimestamp(ftStr) {
                if let cur = sdata.firstTs {
                    if parsed.epochSec < cur.epochSec || (parsed.epochSec == cur.epochSec && parsed.microsec < cur.microsec) {
                        sdata.firstTs = parsed
                    }
                } else {
                    sdata.firstTs = parsed
                }
            }
            var rawC = 0, uniqC = 0, nullC = 0, upgC = 0
            for (dk, c) in entry.countersByDay where startDayKey <= dk && dk < endExclusiveDayKey {
                rawC &+= c.rawUsage
                uniqC &+= c.uniqueMessages
                nullC &+= c.nullMsgId
                upgC &+= c.usageUpgraded
            }
            rawC &+= entry.countersNoTs.rawUsage
            uniqC &+= entry.countersNoTs.uniqueMessages
            nullC &+= entry.countersNoTs.nullMsgId
            upgC &+= entry.countersNoTs.usageUpgraded

            diag.skippedLines &+= entry.skippedLines
            diag.sentinelTsLines &+= entry.sentinelTsLines
            diag.sqliteSupplementedSteps &+= entry.sqliteSupplementedSteps
            diag.prefilteredLines &+= entry.prefilteredLines
            diag.nullTsLines &+= entry.nullTsLines
            diag.timeEventLines &+= entry.timeEventLines

            if addUnique {
                diag.rawUsageLines &+= rawC
                diag.uniqueMessages &+= uniqC
                diag.nullMsgIdLines &+= nullC
                diag.usageUpgradedLines &+= upgC
            }
            return (rawC, nullC, upgC)
        }

        func accumulateDayModels(_ sdata: MutableSessionAccum, dayKey: String, models: [String: NativeModelTokenAccum]) {
            var daily = sdata.dailyModels[dayKey] ?? [:]
            for modelStr in models.keys.sorted() {
                let s = models[modelStr]!
                let cls = ModelClass.classify(modelStr)
                let rates = ratesFor(modelStr)
                let cost = rates.costUSD(input: s.inputTokens, output: s.outputTokens, cacheWrite: s.cacheWrite, cacheRead: s.cacheRead)

                var sm = sdata.models[cls] ?? MutableModelUsage()
                sm.inputTokens &+= s.inputTokens
                sm.outputTokens &+= s.outputTokens
                sm.cacheWrite &+= s.cacheWrite
                sm.cacheRead &+= s.cacheRead
                sm.messages &+= s.messages
                sm.addCost(cost)
                sdata.models[cls] = sm

                var dm = daily[cls] ?? MutableModelUsage()
                dm.inputTokens &+= s.inputTokens
                dm.outputTokens &+= s.outputTokens
                dm.cacheWrite &+= s.cacheWrite
                dm.cacheRead &+= s.cacheRead
                dm.messages &+= s.messages
                dm.addCost(cost)
                daily[cls] = dm
            }
            sdata.dailyModels[dayKey] = daily
        }

        func accumulateDayCliffs(_ sdata: MutableSessionAccum, dayKey: String, modelCliffs: [String: NativeCliffAccum]) {
            var dc = sdata.dailyCliffs[dayKey] ?? (0, 0.0)
            for modelStr in modelCliffs.keys.sorted() {
                let rec = modelCliffs[modelStr]!
                guard rec.count > 0 else { continue }
                let rates = ratesFor(modelStr)
                let diff = (rates.inputPerM * 1e-6) - (rates.cacheReadPerM * 1e-6)
                let cost = (rec.excessTokens > 0 && diff > 0.0) ? (Double(rec.excessTokens) * diff) : 0.0
                sdata.cacheCliffs &+= rec.count
                sdata.cacheCliffCost += cost
                dc.count &+= rec.count
                dc.cost += cost
            }
            sdata.dailyCliffs[dayKey] = dc
        }

        var sessionsOrdered: [MutableSessionAccum] = []
        sessionsOrdered.reserveCapacity(convOrder.count)
        var timeTriples: [NativeTimeIntervalTriple] = []
        let gapSec = max(0, gapMinutes) &* 60

        for cid in convOrder {
            guard let items = parsedByConv[cid], !items.isEmpty else { continue }
            if items.count == 1 {
                let (finfo, entry) = items[0]
                let sdata = MutableSessionAccum(file: finfo)
                _ = ingestEntryMeta(sdata, entry, addUnique: true)

                for dk in entry.agg.keys.sorted() where startDayKey <= dk && dk < endExclusiveDayKey {
                    accumulateDayModels(sdata, dayKey: dk, models: entry.agg[dk]!)
                }
                for dk in entry.aggNoTs.keys.sorted() where dk == "unknown" || (startDayKey <= dk && dk < endExclusiveDayKey) {
                    accumulateDayModels(sdata, dayKey: dk, models: entry.aggNoTs[dk]!)
                }
                for dk in entry.cliffs.keys.sorted() where startDayKey <= dk && dk < endExclusiveDayKey {
                    accumulateDayCliffs(sdata, dayKey: dk, modelCliffs: entry.cliffs[dk]!)
                }
                for dk in entry.cliffsNoTs.keys.sorted() where dk == "unknown" || (startDayKey <= dk && dk < endExclusiveDayKey) {
                    accumulateDayCliffs(sdata, dayKey: dk, modelCliffs: entry.cliffsNoTs[dk]!)
                }
                var cpR = entry.cpNoTs
                for (dk, c) in entry.cpByDay where startDayKey <= dk && dk < endExclusiveDayKey {
                    cpR &+= c
                }
                diag.checkpointSteps &+= cpR
                sessionsOrdered.append(sdata)
                timeTriples.append(contentsOf: entry.time)
            } else {
                let sdata = MutableSessionAccum(file: items[0].file)
                var mergedSteps: [Int: NativeStepRecord] = [:]
                var unindexedAll: [NativeStepRecord] = []
                var cpStepSet: Set<Int> = []
                var rawR = 0, nullR = 0, upgR = 0

                for (_, entry) in items {
                    let meta = ingestEntryMeta(sdata, entry, addUnique: false)
                    rawR &+= meta.raw
                    nullR &+= meta.nullId
                    upgR &+= meta.upgraded
                    cpStepSet.formUnion(entry.cpSteps)

                    for (sidx, srec) in entry.steps {
                        if var prev = mergedSteps[sidx] {
                            let ni = max(prev.inputTokens, srec.inputTokens)
                            let no = max(prev.outputTokens, srec.outputTokens)
                            let ncw = max(prev.cacheWrite, srec.cacheWrite)
                            let ncr = max(prev.cacheRead, srec.cacheRead)
                            if ni != prev.inputTokens || no != prev.outputTokens || ncw != prev.cacheWrite || ncr != prev.cacheRead {
                                prev.inputTokens = ni
                                prev.outputTokens = no
                                prev.cacheWrite = ncw
                                prev.cacheRead = ncr
                                if (startDayKey <= prev.dayKey && prev.dayKey < endExclusiveDayKey) || prev.hasNoTimestamp {
                                    upgR &+= 1
                                }
                            }
                            if prev.model.isEmpty && !srec.model.isEmpty { prev.model = srec.model }
                            if prev.hasNoTimestamp && !srec.hasNoTimestamp {
                                prev.dayKey = srec.dayKey
                                prev.hasNoTimestamp = false
                            }
                            mergedSteps[sidx] = prev
                        } else {
                            mergedSteps[sidx] = srec
                        }
                    }
                    unindexedAll.append(contentsOf: entry.unindexed)
                }

                var orderedMerged: [NativeStepRecord] = []
                orderedMerged.reserveCapacity(mergedSteps.count &+ unindexedAll.count)
                for k in mergedSteps.keys.sorted() {
                    orderedMerged.append(mergedSteps[k]!)
                }
                orderedMerged.append(contentsOf: unindexedAll)

                var aggM: [String: [String: NativeModelTokenAccum]] = [:]
                var uniqR = 0
                for r in orderedMerged {
                    guard (startDayKey <= r.dayKey && r.dayKey < endExclusiveDayKey) || (r.hasNoTimestamp && r.dayKey == "unknown") else {
                        continue
                    }
                    uniqR &+= 1
                    var dm = aggM[r.dayKey] ?? [:]
                    var acc = dm[r.model] ?? NativeModelTokenAccum()
                    acc.inputTokens &+= r.inputTokens
                    acc.outputTokens &+= r.outputTokens
                    acc.cacheWrite &+= r.cacheWrite
                    acc.cacheRead &+= r.cacheRead
                    acc.messages &+= 1
                    dm[r.model] = acc
                    aggM[r.dayKey] = dm
                }
                for dk in aggM.keys.sorted() {
                    accumulateDayModels(sdata, dayKey: dk, models: aggM[dk]!)
                }

                let (mCliffs, mCliffsNoTs) = computeCacheCliffs(orderedMerged)
                for dk in mCliffs.keys.sorted() where startDayKey <= dk && dk < endExclusiveDayKey {
                    accumulateDayCliffs(sdata, dayKey: dk, modelCliffs: mCliffs[dk]!)
                }
                for dk in mCliffsNoTs.keys.sorted() where dk == "unknown" || (startDayKey <= dk && dk < endExclusiveDayKey) {
                    accumulateDayCliffs(sdata, dayKey: dk, modelCliffs: mCliffsNoTs[dk]!)
                }

                var cpR = 0
                for idxInt in cpStepSet {
                    if let srec = mergedSteps[idxInt],
                       (startDayKey <= srec.dayKey && srec.dayKey < endExclusiveDayKey) || (srec.hasNoTimestamp && srec.dayKey == "unknown") {
                        cpR &+= 1
                    }
                }
                diag.checkpointSteps &+= cpR
                diag.rawUsageLines &+= rawR
                diag.uniqueMessages &+= uniqR
                diag.nullMsgIdLines &+= nullR
                diag.usageUpgradedLines &+= upgR

                sessionsOrdered.append(sdata)
                let civs = items.flatMap(\.entry.time)
                if !civs.isEmpty {
                    timeTriples.append(contentsOf: mergeTimeTriples(civs, gapSeconds: gapSec, useMax: true))
                }
            }
        }

        // Filter to active sessions (any model has messages > 0)
        let activeSessions = sessionsOrdered.filter { s in s.models.values.contains { $0.messages > 0 } }
        let timeDays = buildTimeDays(timeTriples, startDayKey: startDayKey, endExclusiveDayKey: endExclusiveDayKey, gapMinutes: gapMinutes, timeZone: timeZone)

        var grand: [ModelClass: MutableModelUsage] = [:]
        var daysModels: [String: [ModelClass: MutableModelUsage]] = [:]
        var dayCliffs: [String: (count: Int, cost: Double)] = [:]
        var wsTotals: [String: MutableWorkspaceAccum] = [:]
        var dayWs: [String: [String: MutableWorkspaceAccum]] = [:]
        var wsNameCache: [String: String] = [:]
        var wsNormPathCache: [String: String] = [:]
        var wsDistinctPaths: [String: Set<String>] = [:]
        var wsPathsByDay: [String: [String: Set<String>]] = [:]
        var totalCliffs = 0
        var totalCliffCost = 0.0
        var sessionReports: [NativeSessionReport]? = includeSessions ? [] : nil
        if includeSessions { sessionReports?.reserveCapacity(activeSessions.count) }

        for sd in activeSessions {
            let wsName: String
            if let cached = wsNameCache[sd.project] {
                wsName = cached
            } else {
                let computed = workspaceDisplayName(sd.project, homeDir: homeDir)
                wsNameCache[sd.project] = computed
                wsName = computed
            }

            let resolvedNormPath: String?
            if !wsName.isEmpty && wsName != "unknown" && wsName != "~" {
                if let cachedPath = wsNormPathCache[sd.project] {
                    resolvedNormPath = cachedPath.isEmpty ? nil : cachedPath
                } else {
                    let trimmedProj = CoreKit.trim(sd.project)
                    let computedPath: String
                    if trimmedProj.isEmpty || trimmedProj == "unknown" {
                        computedPath = ""
                    } else if trimmedProj.hasPrefix("/") {
                        computedPath = URL(fileURLWithPath: trimmedProj).standardizedFileURL.path
                    } else if trimmedProj.hasPrefix("~/") && !homeDir.isEmpty {
                        computedPath = URL(fileURLWithPath: homeDir + "/" + trimmedProj.dropFirst(2)).standardizedFileURL.path
                    } else {
                        computedPath = trimmedProj
                    }
                    wsNormPathCache[sd.project] = computedPath
                    resolvedNormPath = computedPath.isEmpty ? nil : computedPath
                }
            } else {
                resolvedNormPath = nil
            }

            for (dk, dm) in sd.dailyModels {
                var dCost = 0.0
                var dTok = 0
                var dayMap = daysModels[dk] ?? [:]
                for mc in ModelClass.allCases {
                    guard let mu = dm[mc] else { continue }
                    var cur = dayMap[mc] ?? MutableModelUsage()
                    cur.add(mu)
                    dayMap[mc] = cur
                    dCost += mu.effectiveCost
                    dTok &+= mu.totalTokens
                }
                daysModels[dk] = dayMap
                if dTok > 0 || dCost > 0.0 {
                    var dwMap = dayWs[dk] ?? [:]
                    var cur = dwMap[wsName] ?? MutableWorkspaceAccum()
                    cur.addCost(dCost)
                    cur.tokens &+= dTok
                    cur.sessions &+= 1
                    dwMap[wsName] = cur
                    dayWs[dk] = dwMap
                    if let normPath = resolvedNormPath, AppDate.isValidDayKey(dk) {
                        wsPathsByDay[dk, default: [:]][wsName, default: []].insert(normPath)
                    }
                }
            }

            for (dk, dc) in sd.dailyCliffs {
                var cur = dayCliffs[dk] ?? (0, 0.0)
                cur.count &+= dc.count
                cur.cost += dc.cost
                dayCliffs[dk] = cur
            }

            var sCostAcc = 0.0
            var sCostComp = 0.0
            var sTokAcc = 0
            for mc in ModelClass.allCases {
                guard let mu = sd.models[mc] else { continue }
                var cur = grand[mc] ?? MutableModelUsage()
                cur.add(mu)
                grand[mc] = cur
                let mcCost = mu.effectiveCost
                let t = sCostAcc + mcCost
                if abs(sCostAcc) >= abs(mcCost) {
                    sCostComp += (sCostAcc - t) + mcCost
                } else {
                    sCostComp += (mcCost - t) + sCostAcc
                }
                sCostAcc = t
                sTokAcc &+= mu.totalTokens
            }
            let sCostTotal = sCostAcc + sCostComp
            if sTokAcc > 0 || sCostTotal > 0.0 {
                var cur = wsTotals[wsName] ?? MutableWorkspaceAccum()
                cur.addCost(sCostTotal)
                cur.tokens &+= sTokAcc
                cur.sessions &+= 1
                wsTotals[wsName] = cur
                if let normPath = resolvedNormPath {
                    wsDistinctPaths[wsName, default: []].insert(normPath)
                }
            }

            totalCliffs &+= sd.cacheCliffs
            totalCliffCost += sd.cacheCliffCost

            if includeSessions {
                let sm = formatModelUsages(sd.models)
                let tsStr = sd.firstTs.map { formatISOFromEpoch(epochSec: $0.epochSec, microsec: $0.microsec, tzOffsetSec: $0.tzOffsetSec) }
                sessionReports?.append(NativeSessionReport(
                    sessionId: sd.sessionId,
                    surface: sd.surface,
                    project: sd.project,
                    firstMessage: sd.firstMsg,
                    timestamp: tsStr,
                    models: sm.models,
                    totalCost: safeCost(sm.unroundedTotalCost),
                    cacheCliffs: sd.cacheCliffs,
                    cacheCliffCost: safeCost(sd.cacheCliffCost)
                ))
            }
        }

        let grandFormatted = formatModelUsages(grand)
        let period = PeriodUsage(
            cost: safeCost(grandFormatted.unroundedTotalCost),
            models: grandFormatted.models,
            totalMessages: grandFormatted.totalMessages,
            totalTokens: grandFormatted.totalTokens,
            cacheCliffs: totalCliffs,
            cacheCliffCost: safeCost(totalCliffCost),
            workspaces: formatTopWorkspaces(wsTotals)
        )

        var dailyBreakdown: [DailyUsage] = []
        dailyBreakdown.reserveCapacity(daysModels.count)
        for dk in daysModels.keys.sorted() {
            let fm = formatModelUsages(daysModels[dk]!)
            let dc = dayCliffs[dk]
            let dayNum = AppDate.parseDayKeyComponents(dk)?.day ?? 0
            dailyBreakdown.append(DailyUsage(
                dateString: dk,
                day: dayNum,
                cost: safeCost(fm.unroundedTotalCost),
                totalTokens: fm.totalTokens,
                models: fm.models,
                cacheCliffs: dc?.count ?? 0,
                cacheCliffCost: safeCost(dc?.cost ?? 0.0),
                workspaces: formatTopWorkspaces(dayWs[dk] ?? [:])
            ))
        }

        return NativeScanReport(
            scriptVersion: version,
            pricingSource: pricing.source,
            modelPricing: pricing.classPricing,
            period: period,
            dailyBreakdown: dailyBreakdown,
            time: TimeData(gapMinutes: gapMinutes, days: timeDays),
            sessions: sessionReports,
            diagnostics: diag,
            workspaceDistinctPathsByName: wsDistinctPaths,
            workspacePathsByDay: wsPathsByDay
        )
    }

    public static func aggregateYearTimeIntervals(
        entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)],
        year: Int,
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: DayTimeUsage] {
        guard (1970...9998).contains(year) else { return [:] }
        var byConv: [String: [NativeParsedFileEntry]] = [:]
        byConv.reserveCapacity(entries.count)
        for item in entries {
            byConv[item.file.convId, default: []].append(item.entry)
        }
        let gapSec = max(0, gapMinutes) &* 60
        var triples: [NativeTimeIntervalTriple] = []
        for group in byConv.values {
            if group.count == 1 {
                triples.append(contentsOf: group[0].time)
            } else {
                let civs = group.flatMap(\.time)
                if !civs.isEmpty {
                    triples.append(contentsOf: mergeTimeTriples(civs, gapSeconds: gapSec, useMax: true))
                }
            }
        }
        let startKey = AppDate.formatDayKey(year: year, month: 1, day: 1)
        let endKey = AppDate.formatDayKey(year: year &+ 1, month: 1, day: 1)
        return buildTimeDays(triples, startDayKey: startKey, endExclusiveDayKey: endKey, gapMinutes: gapMinutes, timeZone: timeZone)
    }

    public static func aggregateYearTime(
        entries: [(file: NativeDiscoveredFile, entry: NativeParsedFileEntry)],
        year: Int,
        gapMinutes: Int = defaultGapMinutes,
        timeZone: TimeZone = .current
    ) -> [String: Int] {
        aggregateYearTimeIntervals(entries: entries, year: year, gapMinutes: gapMinutes, timeZone: timeZone)
            .mapValues(\.totalSeconds)
    }

    public static func timeZoneStamp(for tz: TimeZone) -> String {
        "\(tz.identifier)|\(tz.secondsFromGMT(for: Date(timeIntervalSince1970: 1_767_225_600)))|\(tz.secondsFromGMT(for: Date(timeIntervalSince1970: 1_782_864_000)))"
    }

    // MARK: - Compact Deterministic Binary Scan Cache v4 Codec ("AGY3" + fmtVer=4)

    private static let cacheMagic: (UInt8, UInt8, UInt8, UInt8) = (0x41, 0x47, 0x59, 0x33) // "AGY3"

    private struct StringInternPool {
        var indexByString: [String: Int] = [:]
        var strings: [String] = []

        mutating func intern(_ s: String) -> Int {
            if let id = indexByString[s] { return id }
            let id = strings.count
            strings.append(s)
            indexByString[s] = id
            return id
        }
    }

    private struct BinaryWriter {
        var bytes: [UInt8] = []

        init(capacity: Int = 4096) {
            bytes.reserveCapacity(capacity)
        }

        mutating func writeUInt8(_ v: UInt8) { bytes.append(v) }
        mutating func writeBool(_ b: Bool) { bytes.append(b ? 1 : 0) }

        mutating func writeUInt32LE(_ v: UInt32) {
            bytes.append(UInt8(truncatingIfNeeded: v))
            bytes.append(UInt8(truncatingIfNeeded: v >> 8))
            bytes.append(UInt8(truncatingIfNeeded: v >> 16))
            bytes.append(UInt8(truncatingIfNeeded: v >> 24))
        }

        mutating func writeUInt64LE(_ v: UInt64) {
            bytes.append(UInt8(truncatingIfNeeded: v))
            bytes.append(UInt8(truncatingIfNeeded: v >> 8))
            bytes.append(UInt8(truncatingIfNeeded: v >> 16))
            bytes.append(UInt8(truncatingIfNeeded: v >> 24))
            bytes.append(UInt8(truncatingIfNeeded: v >> 32))
            bytes.append(UInt8(truncatingIfNeeded: v >> 40))
            bytes.append(UInt8(truncatingIfNeeded: v >> 48))
            bytes.append(UInt8(truncatingIfNeeded: v >> 56))
        }

        mutating func writeInt64LE(_ v: Int64) {
            writeUInt64LE(UInt64(bitPattern: v))
        }

        mutating func writeVarint(_ v: UInt64) {
            var x = v
            while true {
                let b = UInt8(x & 0x7F)
                x >>= 7
                if x != 0 {
                    bytes.append(b | 0x80)
                } else {
                    bytes.append(b)
                    break
                }
            }
        }

        mutating func writeNonNegInt(_ v: Int) {
            writeVarint(UInt64(max(0, v)))
        }

        mutating func writeString(_ s: String) {
            let utf8 = s.utf8
            writeVarint(UInt64(utf8.count))
            bytes.append(contentsOf: utf8)
        }

        mutating func writeInterned(_ s: String, pool: inout StringInternPool) {
            writeVarint(UInt64(pool.intern(s)))
        }

        mutating func writeOptionalString(_ s: String?) {
            if let s = s {
                writeUInt8(1)
                writeString(s)
            } else {
                writeUInt8(0)
            }
        }

        mutating func writeStepRecord(_ r: NativeStepRecord, pool: inout StringInternPool) {
            writeInterned(r.dayKey, pool: &pool)
            writeInterned(r.model, pool: &pool)
            writeNonNegInt(r.inputTokens)
            writeNonNegInt(r.outputTokens)
            writeNonNegInt(r.cacheWrite)
            writeNonNegInt(r.cacheRead)
            writeBool(r.hasNoTimestamp)
        }

        mutating func writeAggMap(_ m: [String: [String: NativeModelTokenAccum]], pool: inout StringInternPool) {
            writeVarint(UInt64(m.count))
            for dk in m.keys.sorted() {
                writeInterned(dk, pool: &pool)
                let inner = m[dk]!
                writeVarint(UInt64(inner.count))
                for mk in inner.keys.sorted() {
                    writeInterned(mk, pool: &pool)
                    let a = inner[mk]!
                    writeNonNegInt(a.inputTokens)
                    writeNonNegInt(a.outputTokens)
                    writeNonNegInt(a.cacheWrite)
                    writeNonNegInt(a.cacheRead)
                    writeNonNegInt(a.messages)
                }
            }
        }

        mutating func writeCliffsMap(_ m: [String: [String: NativeCliffAccum]], pool: inout StringInternPool) {
            writeVarint(UInt64(m.count))
            for dk in m.keys.sorted() {
                writeInterned(dk, pool: &pool)
                let inner = m[dk]!
                writeVarint(UInt64(inner.count))
                for mk in inner.keys.sorted() {
                    writeInterned(mk, pool: &pool)
                    let c = inner[mk]!
                    writeNonNegInt(c.count)
                    writeNonNegInt(c.excessTokens)
                }
            }
        }
    }

    private struct BinaryReader {
        let buf: UnsafeBufferPointer<UInt8>
        let end: Int
        var pos: Int = 0

        init(buf: UnsafeBufferPointer<UInt8>, end: Int) {
            self.buf = buf
            self.end = end
        }

        var remaining: Int { end &- pos }

        @inline(__always)
        mutating func readUInt8() -> UInt8? {
            guard pos < end else { return nil }
            let v = buf[pos]; pos &+= 1; return v
        }

        @inline(__always)
        mutating func readBool() -> Bool? {
            guard let b = readUInt8() else { return nil }
            if b == 0 { return false }
            if b == 1 { return true }
            return nil
        }

        @inline(__always)
        mutating func readUInt32LE() -> UInt32? {
            guard remaining >= 4 else { return nil }
            let v = UnsafeRawPointer(buf.baseAddress!.advanced(by: pos)).loadUnaligned(as: UInt32.self).littleEndian
            pos &+= 4
            return v
        }

        @inline(__always)
        mutating func readUInt64LE() -> UInt64? {
            guard remaining >= 8 else { return nil }
            let v = UnsafeRawPointer(buf.baseAddress!.advanced(by: pos)).loadUnaligned(as: UInt64.self).littleEndian
            pos &+= 8
            return v
        }

        @inline(__always)
        mutating func readInt64LE() -> Int64? {
            readUInt64LE().map(Int64.init(bitPattern:))
        }

        @inline(__always)
        mutating func readVarint() -> UInt64? {
            NativeScannerLogic.readProtoVarint(buf, pos: &pos, end: end)
        }

        @inline(__always)
        mutating func readNonNegInt() -> Int? {
            guard let v = readVarint(), v <= UInt64(Int.max) else { return nil }
            return Int(v)
        }

        @inline(__always)
        mutating func readBoundedCount(minBytesPerItem: Int = 1) -> Int? {
            guard let raw = readVarint() else { return nil }
            let maxPossible = remaining / max(1, minBytesPerItem)
            guard raw <= UInt64(maxPossible) else { return nil }
            return Int(raw)
        }

        mutating func readString() -> String? {
            guard let len = readBoundedCount(minBytesPerItem: 1) else { return nil }
            if len == 0 { return "" }
            let s = pos
            pos &+= len
            var isASCII = true
            var i = s
            while i < pos {
                if buf[i] >= 0x80 { isASCII = false; break }
                i &+= 1
            }
            let slice = UnsafeBufferPointer(rebasing: buf[s..<pos])
            if isASCII {
                return String(decoding: slice, as: UTF8.self)
            }
            return String(bytes: slice, encoding: .utf8)
        }

        @inline(__always)
        mutating func readInterned(_ table: [String]) -> String? {
            guard let id = readNonNegInt(), id < table.count else { return nil }
            return table[id]
        }

        mutating func readOptionalString() -> (ok: Bool, value: String?) {
            guard let flag = readUInt8() else { return (false, nil) }
            if flag == 0 { return (true, nil) }
            if flag == 1, let s = readString() { return (true, s) }
            return (false, nil)
        }

        mutating func readStepRecord(_ table: [String]) -> NativeStepRecord? {
            guard let dk = readInterned(table),
                  let model = readInterned(table),
                  let inp = readNonNegInt(),
                  let out = readNonNegInt(),
                  let cw = readNonNegInt(),
                  let cr = readNonNegInt(),
                  let noTs = readBool() else { return nil }
            return NativeStepRecord(dayKey: dk, model: model, inputTokens: inp, outputTokens: out, cacheWrite: cw, cacheRead: cr, hasNoTimestamp: noTs)
        }

        mutating func readAggMap(_ table: [String]) -> [String: [String: NativeModelTokenAccum]]? {
            guard let outerCount = readBoundedCount(minBytesPerItem: 2) else { return nil }
            var out: [String: [String: NativeModelTokenAccum]] = [:]
            out.reserveCapacity(outerCount)
            for _ in 0..<outerCount {
                guard let dk = readInterned(table), let innerCount = readBoundedCount(minBytesPerItem: 6) else { return nil }
                var inner: [String: NativeModelTokenAccum] = [:]
                inner.reserveCapacity(innerCount)
                for _ in 0..<innerCount {
                    guard let mk = readInterned(table),
                          let inp = readNonNegInt(),
                          let outTok = readNonNegInt(),
                          let cw = readNonNegInt(),
                          let cr = readNonNegInt(),
                          let msgs = readNonNegInt() else { return nil }
                    inner[mk] = NativeModelTokenAccum(inputTokens: inp, outputTokens: outTok, cacheWrite: cw, cacheRead: cr, messages: msgs)
                }
                out[dk] = inner
            }
            return out
        }

        mutating func readCliffsMap(_ table: [String]) -> [String: [String: NativeCliffAccum]]? {
            guard let outerCount = readBoundedCount(minBytesPerItem: 2) else { return nil }
            var out: [String: [String: NativeCliffAccum]] = [:]
            out.reserveCapacity(outerCount)
            for _ in 0..<outerCount {
                guard let dk = readInterned(table), let innerCount = readBoundedCount(minBytesPerItem: 3) else { return nil }
                var inner: [String: NativeCliffAccum] = [:]
                inner.reserveCapacity(innerCount)
                for _ in 0..<innerCount {
                    guard let mk = readInterned(table),
                          let cnt = readNonNegInt(),
                          let excess = readNonNegInt() else { return nil }
                    inner[mk] = NativeCliffAccum(count: cnt, excessTokens: excess)
                }
                out[dk] = inner
            }
            return out
        }
    }

    @inline(__always)
    private static func fnv1a32(_ buf: UnsafeBufferPointer<UInt8>, count: Int) -> UInt32 {
        var h: UInt32 = 0x811C_9DC5
        for i in 0..<count {
            h ^= UInt32(buf[i])
            h = h &* 0x0100_0193
        }
        return h
    }

    public static func encodeScanCacheBinary(
        files: [String: NativeParsedFileEntry],
        tzStamp: String,
        gapMinutes: Int = defaultGapMinutes
    ) -> Data {
        var body = BinaryWriter(capacity: max(256, files.count &* 160))
        var pool = StringInternPool()

        for path in files.keys.sorted() {
            let e = files[path]!
            body.writeString(path)
            body.writeString(e.convId)
            body.writeUInt64LE(e.inode)
            body.writeInt64LE(e.mtimeNs)
            body.writeInt64LE(e.size)
            body.writeInt64LE(e.dbSig.dbMtimeNs)
            body.writeInt64LE(e.dbSig.dbSize)
            body.writeInt64LE(e.dbSig.walMtimeNs)
            body.writeInt64LE(e.dbSig.walSize)
            body.writeOptionalString(e.peekTs)
            body.writeString(e.firstMsg)
            body.writeOptionalString(e.firstTs)
            body.writeAggMap(e.agg, pool: &pool)
            body.writeAggMap(e.aggNoTs, pool: &pool)
            body.writeCliffsMap(e.cliffs, pool: &pool)
            body.writeCliffsMap(e.cliffsNoTs, pool: &pool)

            body.writeVarint(UInt64(e.cpSteps.count))
            for s in e.cpSteps { body.writeNonNegInt(s) }
            body.writeVarint(UInt64(e.cpByDay.count))
            for dk in e.cpByDay.keys.sorted() {
                body.writeInterned(dk, pool: &pool)
                body.writeNonNegInt(e.cpByDay[dk]!)
            }
            body.writeNonNegInt(e.cpNoTs)

            body.writeVarint(UInt64(e.steps.count))
            for idx in e.steps.keys.sorted() {
                body.writeNonNegInt(idx)
                body.writeStepRecord(e.steps[idx]!, pool: &pool)
            }

            body.writeVarint(UInt64(e.unindexed.count))
            for u in e.unindexed { body.writeStepRecord(u, pool: &pool) }

            body.writeVarint(UInt64(e.countersByDay.count))
            for dk in e.countersByDay.keys.sorted() {
                body.writeInterned(dk, pool: &pool)
                let c = e.countersByDay[dk]!
                body.writeNonNegInt(c.rawUsage)
                body.writeNonNegInt(c.uniqueMessages)
                body.writeNonNegInt(c.nullMsgId)
                body.writeNonNegInt(c.usageUpgraded)
            }
            body.writeNonNegInt(e.countersNoTs.rawUsage)
            body.writeNonNegInt(e.countersNoTs.uniqueMessages)
            body.writeNonNegInt(e.countersNoTs.nullMsgId)
            body.writeNonNegInt(e.countersNoTs.usageUpgraded)

            body.writeNonNegInt(e.skippedLines)
            body.writeNonNegInt(e.sentinelTsLines)
            body.writeNonNegInt(e.sqliteSupplementedSteps)
            body.writeNonNegInt(e.prefilteredLines)
            body.writeNonNegInt(e.nullTsLines)
            body.writeNonNegInt(e.timeEventLines)

            body.writeVarint(UInt64(e.time.count))
            for iv in e.time {
                body.writeInt64LE(Int64(iv.startEpoch))
                body.writeVarint(UInt64(max(0, iv.endEpoch &- iv.startEpoch)))
                body.writeVarint(UInt64(iv.modelCounts.count))
                for cls in iv.modelCounts.keys.sorted() {
                    body.writeInterned(cls, pool: &pool)
                    body.writeNonNegInt(iv.modelCounts[cls]!)
                }
            }
        }

        var w = BinaryWriter(capacity: body.bytes.count &+ pool.strings.count &* 16 &+ 64)
        w.writeUInt8(cacheMagic.0)
        w.writeUInt8(cacheMagic.1)
        w.writeUInt8(cacheMagic.2)
        w.writeUInt8(cacheMagic.3)
        w.writeUInt32LE(scanCacheFormatVersion)
        w.writeString(version)
        w.writeString(tzStamp)
        w.writeUInt32LE(UInt32(max(0, gapMinutes)))
        w.writeVarint(UInt64(pool.strings.count))
        for s in pool.strings {
            w.writeString(s)
        }
        w.writeVarint(UInt64(files.count))
        w.bytes.append(contentsOf: body.bytes)

        let checksum = w.bytes.withUnsafeBufferPointer { fnv1a32($0, count: $0.count) }
        w.writeUInt32LE(checksum)
        return Data(w.bytes)
    }

    public static func decodeScanCacheBinary(
        _ data: Data,
        expectedTZStamp: String,
        expectedGapMinutes: Int = defaultGapMinutes
    ) -> [String: NativeParsedFileEntry]? {
        guard data.count >= 16 else { return nil }
        return data.withUnsafeBytes { raw -> [String: NativeParsedFileEntry]? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            let fullBuf = UnsafeBufferPointer(start: base, count: raw.count)
            let payloadEnd = fullBuf.count &- 4

            // Verify trailing FNV-1a checksum
            let expectedCRC = UInt32(fullBuf[payloadEnd])
                | (UInt32(fullBuf[payloadEnd &+ 1]) << 8)
                | (UInt32(fullBuf[payloadEnd &+ 2]) << 16)
                | (UInt32(fullBuf[payloadEnd &+ 3]) << 24)
            guard fnv1a32(fullBuf, count: payloadEnd) == expectedCRC else { return nil }

            var r = BinaryReader(buf: fullBuf, end: payloadEnd)
            guard let m0 = r.readUInt8(), let m1 = r.readUInt8(), let m2 = r.readUInt8(), let m3 = r.readUInt8(),
                  m0 == cacheMagic.0, m1 == cacheMagic.1, m2 == cacheMagic.2, m3 == cacheMagic.3 else { return nil }
            guard let fmtVer = r.readUInt32LE(), fmtVer == scanCacheFormatVersion else { return nil }
            guard let ver = r.readString(), ver == version else { return nil }
            guard let tz = r.readString(), tz == expectedTZStamp else { return nil }
            guard let gap = r.readUInt32LE(), Int(gap) == expectedGapMinutes else { return nil }
            guard let internCount = r.readBoundedCount(minBytesPerItem: 1) else { return nil }
            var stringTable: [String] = []
            stringTable.reserveCapacity(internCount)
            var validModelClassTable: [Bool] = []
            validModelClassTable.reserveCapacity(internCount)
            for _ in 0..<internCount {
                guard let s = r.readString() else { return nil }
                stringTable.append(s)
                validModelClassTable.append(modelClassRank[s] != nil)
            }
            guard let fileCount = r.readBoundedCount(minBytesPerItem: 32) else { return nil }

            var files: [String: NativeParsedFileEntry] = [:]
            files.reserveCapacity(fileCount)

            for _ in 0..<fileCount {
                guard let path = r.readString(),
                      let convId = r.readString(), !convId.isEmpty,
                      let inode = r.readUInt64LE(),
                      let mtimeNs = r.readInt64LE(),
                      let size = r.readInt64LE(),
                      let dbMtimeNs = r.readInt64LE(),
                      let dbSize = r.readInt64LE(),
                      let walMtimeNs = r.readInt64LE(),
                      let walSize = r.readInt64LE() else { return nil }
                let peekRes = r.readOptionalString(); guard peekRes.ok else { return nil }
                guard let firstMsg = r.readString() else { return nil }
                let firstTsRes = r.readOptionalString(); guard firstTsRes.ok else { return nil }
                guard let agg = r.readAggMap(stringTable),
                      let aggNoTs = r.readAggMap(stringTable),
                      let cliffs = r.readCliffsMap(stringTable),
                      let cliffsNoTs = r.readCliffsMap(stringTable) else { return nil }

                guard let cpStepsCount = r.readBoundedCount(minBytesPerItem: 1) else { return nil }
                var cpSteps: [Int] = []
                cpSteps.reserveCapacity(cpStepsCount)
                for _ in 0..<cpStepsCount {
                    guard let s = r.readNonNegInt() else { return nil }
                    cpSteps.append(s)
                }

                guard let cpDayCount = r.readBoundedCount(minBytesPerItem: 2) else { return nil }
                var cpByDay: [String: Int] = [:]
                cpByDay.reserveCapacity(cpDayCount)
                for _ in 0..<cpDayCount {
                    guard let dk = r.readInterned(stringTable), let cnt = r.readNonNegInt() else { return nil }
                    cpByDay[dk] = cnt
                }
                guard let cpNoTs = r.readNonNegInt() else { return nil }

                guard let stepsCount = r.readBoundedCount(minBytesPerItem: 7) else { return nil }
                var steps: [Int: NativeStepRecord] = [:]
                steps.reserveCapacity(stepsCount)
                for _ in 0..<stepsCount {
                    guard let idx = r.readNonNegInt(), let rec = r.readStepRecord(stringTable) else { return nil }
                    steps[idx] = rec
                }

                guard let unidxCount = r.readBoundedCount(minBytesPerItem: 6) else { return nil }
                var unindexed: [NativeStepRecord] = []
                unindexed.reserveCapacity(unidxCount)
                for _ in 0..<unidxCount {
                    guard let rec = r.readStepRecord(stringTable) else { return nil }
                    unindexed.append(rec)
                }

                guard let cbdCount = r.readBoundedCount(minBytesPerItem: 5) else { return nil }
                var countersByDay: [String: NativeDayLineCounters] = [:]
                countersByDay.reserveCapacity(cbdCount)
                for _ in 0..<cbdCount {
                    guard let dk = r.readInterned(stringTable),
                          let c0 = r.readNonNegInt(),
                          let c1 = r.readNonNegInt(),
                          let c2 = r.readNonNegInt(),
                          let c3 = r.readNonNegInt() else { return nil }
                    countersByDay[dk] = NativeDayLineCounters(rawUsage: c0, uniqueMessages: c1, nullMsgId: c2, usageUpgraded: c3)
                }
                guard let nt0 = r.readNonNegInt(),
                      let nt1 = r.readNonNegInt(),
                      let nt2 = r.readNonNegInt(),
                      let nt3 = r.readNonNegInt(),
                      let skippedLines = r.readNonNegInt(),
                      let sentinelTsLines = r.readNonNegInt(),
                      let sqliteSupp = r.readNonNegInt(),
                      let prefilteredLines = r.readNonNegInt(),
                      let nullTsLines = r.readNonNegInt(),
                      let timeEventLines = r.readNonNegInt() else { return nil }

                guard let timeCount = r.readBoundedCount(minBytesPerItem: 10) else { return nil }
                var timeIvs: [NativeTimeIntervalTriple] = []
                timeIvs.reserveCapacity(timeCount)
                for _ in 0..<timeCount {
                    guard let startEp64 = r.readInt64LE(),
                          let delta = r.readVarint(),
                          startEp64 >= Int64(timeEpochMin),
                          startEp64 < Int64(timeEpochMax),
                          delta <= UInt64(timeEpochMax),
                          let endEp64 = Int64(exactly: UInt64(startEp64) &+ delta),
                          endEp64 >= startEp64,
                          endEp64 < Int64(timeEpochMax),
                          let mcCount = r.readBoundedCount(minBytesPerItem: 2) else { return nil }
                    var mc: [String: Int] = [:]
                    mc.reserveCapacity(mcCount)
                    for _ in 0..<mcCount {
                        guard let clsId = r.readNonNegInt(),
                              clsId < stringTable.count,
                              validModelClassTable[clsId],
                              let n = r.readNonNegInt(), n >= 1 else { return nil }
                        mc[stringTable[clsId]] = n
                    }
                    timeIvs.append(NativeTimeIntervalTriple(startEpoch: Int(startEp64), endEpoch: Int(endEp64), modelCounts: mc))
                }

                files[path] = NativeParsedFileEntry(
                    convId: convId,
                    inode: inode,
                    mtimeNs: mtimeNs,
                    size: size,
                    dbSig: NativeDBSignature(dbMtimeNs: dbMtimeNs, dbSize: dbSize, walMtimeNs: walMtimeNs, walSize: walSize),
                    peekTs: peekRes.value,
                    firstMsg: firstMsg,
                    firstTs: firstTsRes.value,
                    agg: agg,
                    aggNoTs: aggNoTs,
                    cliffs: cliffs,
                    cliffsNoTs: cliffsNoTs,
                    cpSteps: cpSteps,
                    cpByDay: cpByDay,
                    cpNoTs: cpNoTs,
                    steps: steps,
                    unindexed: unindexed,
                    countersByDay: countersByDay,
                    countersNoTs: NativeDayLineCounters(rawUsage: nt0, uniqueMessages: nt1, nullMsgId: nt2, usageUpgraded: nt3),
                    skippedLines: skippedLines,
                    sentinelTsLines: sentinelTsLines,
                    sqliteSupplementedSteps: sqliteSupp,
                    prefilteredLines: prefilteredLines,
                    nullTsLines: nullTsLines,
                    time: timeIvs,
                    timeEventLines: timeEventLines
                )
            }

            guard r.pos == payloadEnd else { return nil }
            return files
        }
    }
}

// MARK: - External catalog pricing shared by replay and the ledger
// Kept separate from the native AGY fallback tables mirrored by the Golden Oracle.

public struct ExternalTokenRates: Codable, Equatable, Sendable {
    public let inputPerM: Double
    public let outputPerM: Double
    public let cacheWritePerM: Double
    public let cacheWrite1hPerM: Double
    public let cacheReadPerM: Double

    public init(
        inputPerM: Double,
        outputPerM: Double,
        cacheWritePerM: Double,
        cacheWrite1hPerM: Double? = nil,
        cacheReadPerM: Double
    ) {
        self.inputPerM = inputPerM
        self.outputPerM = outputPerM
        self.cacheWritePerM = cacheWritePerM
        self.cacheWrite1hPerM = cacheWrite1hPerM ?? (inputPerM * 2.0)
        self.cacheReadPerM = cacheReadPerM
    }

    public init(from native: NativeTokenRates, cacheWrite1hPerM: Double? = nil) {
        self.inputPerM = native.inputPerM
        self.outputPerM = native.outputPerM
        self.cacheWritePerM = native.cacheWritePerM
        self.cacheWrite1hPerM = cacheWrite1hPerM ?? (native.inputPerM * 2.0)
        self.cacheReadPerM = native.cacheReadPerM
    }

    @inline(__always)
    public func costUSD(input: Int, output: Int, cacheWrite5m: Int, cacheWrite1h: Int, cacheRead: Int) -> Double {
        Double(max(0, input)) * (inputPerM * 1e-6)
            + Double(max(0, output)) * (outputPerM * 1e-6)
            + Double(max(0, cacheWrite5m)) * (cacheWritePerM * 1e-6)
            + Double(max(0, cacheWrite1h)) * (cacheWrite1hPerM * 1e-6)
            + Double(max(0, cacheRead)) * (cacheReadPerM * 1e-6)
    }

    @inline(__always)
    public func costUSD(input: Int, output: Int, cacheWrite: Int, cacheRead: Int) -> Double {
        costUSD(input: input, output: output, cacheWrite5m: cacheWrite, cacheWrite1h: 0, cacheRead: cacheRead)
    }
}

public enum ExternalPricing {
    public static let fallbackBucketPricing: [ExternalModelBucket: ExternalTokenRates] = [
        .gptAstra:      ExternalTokenRates(inputPerM: 8.00,  outputPerM: 40.00, cacheWritePerM: 10.00,  cacheWrite1hPerM: 16.00, cacheReadPerM: 0.40),
        .gptSol:        ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.10),
        // No independently verified offline list price for Terra/Luna. Retain the
        // Codex estimate per family until an exact provider catalog entry is available.
        .gptTerra:      ExternalTokenRates(inputPerM: 1.75, outputPerM: 14, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.5, cacheReadPerM: 0.175),
        .gptLuna:       ExternalTokenRates(inputPerM: 1.75, outputPerM: 14, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.5, cacheReadPerM: 0.175),
        .gptCodex:      ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175),
        .claudeFable:   ExternalTokenRates(inputPerM: 10.00, outputPerM: 50.00, cacheWritePerM: 12.50,  cacheWrite1hPerM: 20.00, cacheReadPerM: 1.00),
        .claudeOpus:    ExternalTokenRates(inputPerM: 5.00,  outputPerM: 25.00, cacheWritePerM: 6.25,   cacheWrite1hPerM: 10.00, cacheReadPerM: 0.50),
        .claudeSonnet:  ExternalTokenRates(inputPerM: 3.00,  outputPerM: 15.00, cacheWritePerM: 3.75,   cacheWrite1hPerM: 6.00,  cacheReadPerM: 0.30),
        .claudeHaiku:   ExternalTokenRates(inputPerM: 1.00,  outputPerM: 5.00,  cacheWritePerM: 1.25,   cacheWrite1hPerM: 2.00,  cacheReadPerM: 0.10),
        .externalOther: ExternalTokenRates(inputPerM: 0.15,  outputPerM: 0.60,  cacheWritePerM: 0.1875, cacheWrite1hPerM: 0.30,  cacheReadPerM: 0.0375),
    ]

    public static let fallbackFamilyPricing: [(pattern: String, rates: ExternalTokenRates)] = [
        ("gpt-6*-terra*", fallbackBucketPricing[.gptTerra]!),
        ("gpt-6*-luna*", fallbackBucketPricing[.gptLuna]!),
        ("gpt-5.6-terra*", fallbackBucketPricing[.gptTerra]!),
        ("gpt-5.6-luna*", fallbackBucketPricing[.gptLuna]!),
        ("gpt-6.2-astra*",      ExternalTokenRates(inputPerM: 8.00,  outputPerM: 40.00, cacheWritePerM: 10.00,  cacheWrite1hPerM: 16.00, cacheReadPerM: 0.40)),
        ("gpt-6*-astra*",       ExternalTokenRates(inputPerM: 10.00, outputPerM: 50.00, cacheWritePerM: 12.50,  cacheWrite1hPerM: 20.00, cacheReadPerM: 1.00)),
        ("gpt-6.2-sol*",        ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.10)),
        ("gpt-6.1-sol*",        ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.10)),
        ("gpt-6*-sol*",         ExternalTokenRates(inputPerM: 2.00,  outputPerM: 10.00, cacheWritePerM: 2.50,   cacheWrite1hPerM: 4.00,  cacheReadPerM: 0.20)),
        ("gpt-5.6-sol*",        ExternalTokenRates(inputPerM: 5.00,  outputPerM: 30.00, cacheWritePerM: 6.25,   cacheWrite1hPerM: 10.00, cacheReadPerM: 0.50)),
        ("gpt-5.4-mini*",       ExternalTokenRates(inputPerM: 0.75,  outputPerM: 4.50,  cacheWritePerM: 0.9375, cacheWrite1hPerM: 1.50,  cacheReadPerM: 0.075)),
        ("gpt-5.4*",            ExternalTokenRates(inputPerM: 2.50,  outputPerM: 15.00, cacheWritePerM: 3.125,  cacheWrite1hPerM: 5.00,  cacheReadPerM: 0.25)),
        ("gpt-5.3*",            ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175)),
        ("gpt-5.2*",            ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175)),
        ("gpt-5.1-codex-mini*", ExternalTokenRates(inputPerM: 0.25,  outputPerM: 2.00,  cacheWritePerM: 0.3125, cacheWrite1hPerM: 0.50,  cacheReadPerM: 0.025)),
        ("gpt-5.1*",            ExternalTokenRates(inputPerM: 1.25,  outputPerM: 10.00, cacheWritePerM: 1.5625, cacheWrite1hPerM: 2.50,  cacheReadPerM: 0.125)),
        ("gpt-5-mini*",         ExternalTokenRates(inputPerM: 0.25,  outputPerM: 2.00,  cacheWritePerM: 0.3125, cacheWrite1hPerM: 0.50,  cacheReadPerM: 0.025)),
        ("gpt-5*",              ExternalTokenRates(inputPerM: 1.25,  outputPerM: 10.00, cacheWritePerM: 1.5625, cacheWrite1hPerM: 2.50,  cacheReadPerM: 0.125)),
        ("codex-mini*",         ExternalTokenRates(inputPerM: 0.25,  outputPerM: 2.00,  cacheWritePerM: 0.3125, cacheWrite1hPerM: 0.50,  cacheReadPerM: 0.025)),
        ("codex*",              ExternalTokenRates(inputPerM: 1.75,  outputPerM: 14.00, cacheWritePerM: 2.1875, cacheWrite1hPerM: 3.50,  cacheReadPerM: 0.175)),
        ("claude-fable-5-2*",   ExternalTokenRates(inputPerM: 8.00,  outputPerM: 40.00, cacheWritePerM: 10.00,  cacheWrite1hPerM: 16.00, cacheReadPerM: 0.20)),
        ("claude-fable*",       ExternalTokenRates(inputPerM: 10.00, outputPerM: 50.00, cacheWritePerM: 12.50,  cacheWrite1hPerM: 20.00, cacheReadPerM: 1.00)),
        ("claude-opus-5-5*",    ExternalTokenRates(inputPerM: 4.00,  outputPerM: 20.00, cacheWritePerM: 5.00,   cacheWrite1hPerM: 8.00,  cacheReadPerM: 0.20)),
        ("claude-opus*",        ExternalTokenRates(inputPerM: 5.00,  outputPerM: 25.00, cacheWritePerM: 6.25,   cacheWrite1hPerM: 10.00, cacheReadPerM: 0.50)),
        ("claude-sonnet*",      ExternalTokenRates(inputPerM: 3.00,  outputPerM: 15.00, cacheWritePerM: 3.75,   cacheWrite1hPerM: 6.00,  cacheReadPerM: 0.30)),
        ("claude-haiku*",       ExternalTokenRates(inputPerM: 1.00,  outputPerM: 5.00,  cacheWritePerM: 1.25,   cacheWrite1hPerM: 2.00,  cacheReadPerM: 0.10)),
    ]

    private static let dotProviderPrefixes: Set<String> = [
        "aws", "anthropic", "bedrock", "vertex_ai", "azure_ai", "perplexity",
        "us", "eu", "au", "apac", "global",
    ]

    private static func stripDotProviderPrefixes(_ raw: String) -> String {
        var cur = raw
        while let dot = cur.firstIndex(of: ".") {
            let head = cur[..<dot].lowercased()
            if dotProviderPrefixes.contains(head) {
                cur = String(cur[cur.index(after: dot)...])
            } else {
                break
            }
        }
        return cur
    }

    public static func lookupRates(
        for modelStr: String,
        source: AgentSource,
        pricing: NativePricingCatalog = .fallback
    ) -> ExternalTokenRates {
        let trimmed = CoreKit.trim(modelStr)
        if !trimmed.isEmpty {
            if let hit = pricing.lookupLiteLLMPricing(trimmed) {
                return ExternalTokenRates(from: hit)
            }
            let dotStripped = stripDotProviderPrefixes(trimmed)
            if dotStripped != trimmed, let hit = pricing.lookupLiteLLMPricing(dotStripped) {
                return ExternalTokenRates(from: hit)
            }
            let lower = trimmed.lowercased()
            let bareSlash = lower.lastIndex(of: "/").map { String(lower[lower.index(after: $0)...]) } ?? lower
            let bare = stripDotProviderPrefixes(bareSlash)
            let bareHyphen = bare.contains("claude") ? bare.replacingOccurrences(of: ".", with: "-") : bare
            for (pat, rates) in fallbackFamilyPricing {
                if NativePricingCatalog.fnmatchCase(bare, pattern: pat)
                    || NativePricingCatalog.fnmatchCase(bareHyphen, pattern: pat)
                    || NativePricingCatalog.fnmatchCase(lower, pattern: pat) {
                    return rates
                }
            }
        }
        let bucket = ExternalModelBucket.classify(trimmed, source: source)
        return fallbackBucketPricing[bucket] ?? fallbackBucketPricing[.externalOther]!
    }
}
