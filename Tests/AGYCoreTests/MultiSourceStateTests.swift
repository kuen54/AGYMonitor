import Foundation
import Testing
@testable import AGYCore

@Suite("Multi-Source Quota, Live Sessions & Episode Folding Tests")
struct MultiSourceStateTests {

    // MARK: - Helpers

    private static func makeJWT(payload: [String: Any]) -> String {
        func b64url(_ dict: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: dict)
            return data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "\(b64url(["alg": "RS256", "typ": "JWT"])).\(b64url(payload)).sig"
    }

    // MARK: - 1. CodexQuotaParser Tests

    @Test("CodexQuotaParser — dual-window 300m + 10080m parsing & premium scoped limit")
    func codexDualWindowAndPremium() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let reset5h = Int(now.timeIntervalSince1970 + 7200)
        let reset7d = Int(now.timeIntervalSince1970 + 3 * 86400)
        let resetPrem = Int(now.timeIntervalSince1970 + 4 * 86400)

        let jsonl = """
        {"timestamp":"2026-06-01T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":10.0,"window_minutes":300,"resets_at":\(reset5h)},"secondary":{"used_percent":20.0,"window_minutes":10080,"resets_at":\(reset7d)},"credits":{"has_credits":false,"unlimited":false,"balance":"0"}}}}
        {"timestamp":"2026-06-01T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":35.5,"window_minutes":300,"resets_at":\(reset5h)},"secondary":{"used_percent":42.0,"window_minutes":10080,"resets_at":\(reset7d)},"credits":{"has_credits":true,"unlimited":false,"balance":"250"}}}}
        {"timestamp":"2026-06-01T10:04:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"premium","limit_name":"Premium","plan_type":"plus","primary":{"used_percent":18.0,"window_minutes":10080,"resets_at":\(resetPrem)}}}}
        """

        let limits = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(jsonl.utf8))
        #expect(limits.count == 2)
        #expect(limits["codex"]?.primary?.usedPercent == 35.5)
        #expect(limits["premium"]?.primary?.usedPercent == 18.0)

        let usage = CodexQuotaParser.buildCodexQuotaUsage(
            rateLimits: limits,
            authPlanTier: "ChatGPT Plus",
            authEmail: "dev@example.com",
            hasAuth: true,
            now: now
        )
        #expect(usage != nil)
        #expect(usage?.observation(at: now) == .observed)
        #expect(usage?.sampledAt == AppDate.parseISO8601("2026-06-01T10:05:00Z"))
        let primary = usage?.primaryWindow(at: now)
        #expect(primary?.durationTag == "5H")
        #expect(primary?.usedPercent == 35.5)
        #expect(primary?.remainingPercent(at: now) == 64.5)
        #expect(primary?.resetAt?.timeIntervalSince1970 == Double(reset5h))
        #expect(usage?.planTier == "ChatGPT Plus")
        #expect(usage?.accountEmail == "dev@example.com")
        #expect(usage?.credits == .metered(250))
        let weekly = usage?.windows.first { $0.isMain && $0.windowMinutes == 10080 }
        #expect(weekly?.displayName == "Codex")
        #expect(weekly?.usedPercent == 42.0)
        #expect(weekly?.resetAt?.timeIntervalSince1970 == Double(reset7d))
        let prem = usage?.windows.first { $0.limitId == "premium" }
        #expect(prem?.displayName == "Premium")
        #expect(prem?.usedPercent == 18.0)
        #expect(prem?.durationTag == "7D")
        #expect(prem?.sampledAt == AppDate.parseISO8601("2026-06-01T10:04:00Z"))
    }

    @Test("CodexQuotaParser — single-window 10080m-only (Pro weekly) omits 5h label")
    func codexSingleWindowWeeklyOnly() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let reset7d = Int(now.timeIntervalSince1970 + 5 * 86400)
        let jsonl = """
        {"timestamp":"2026-06-01T11:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"pro","primary":{"used_percent":27.0,"window_minutes":10080,"resets_at":\(reset7d)},"secondary":null,"credits":{"has_credits":false,"unlimited":false,"balance":"0"}}}}
        """

        let limits = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(jsonl.utf8))
        let usage = CodexQuotaParser.buildCodexQuotaUsage(rateLimits: limits, now: now)
        #expect(usage != nil)
        #expect(usage?.observation(at: now) == .observed)
        #expect(usage?.planTier == "ChatGPT Pro")
        #expect(usage?.credits == nil)
        #expect(usage?.windows.count == 1)
        #expect(usage?.primaryWindow(at: now)?.durationTag == "7D")
        #expect(usage?.primaryWindow(at: now)?.usedPercent == 27)
    }

    @Test("Expired windows preserve historical samples without claiming a full reset")
    func codexWindowResetGuard() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let past5h = Int(now.timeIntervalSince1970 - 60)
        let exactNow7d = Int(now.timeIntervalSince1970)
        let jsonl = """
        {"timestamp":"2026-06-01T09:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":92.0,"window_minutes":300,"resets_at":\(past5h)},"secondary":{"used_percent":88.0,"window_minutes":10080,"resets_at":\(exactNow7d)}}}}
        """

        let limits = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(jsonl.utf8))
        let usage = CodexQuotaParser.buildCodexQuotaUsage(rateLimits: limits, now: now)
        #expect(usage?.observation(at: now) == .staleExpired)
        #expect(usage?.primaryWindow(at: now) == nil)
        #expect(usage?.windows.map(\.usedPercent) == [92, 88])
        #expect(usage?.windows.first?.resetAt?.timeIntervalSince1970 == Double(past5h))
        #expect(usage?.windows.allSatisfy { $0.remainingPercent(at: now) == nil } == true)
    }

    @Test("Only a fresh event can confirm zero usage after reset, including a change to weekly-only")
    func codexPostResetObservation() throws {
        let now = Date(timeIntervalSince1970: 2000)
        let old = CodexRateLimitEntry(limitId: "codex",
            primary: .init(usedPercent: 0, windowMinutes: 300, resetsAtEpoch: 2000),
            secondary: .init(usedPercent: 99, windowMinutes: 10080, resetsAtEpoch: 2000), eventTimestamp: 1900)
        let stale = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: ["codex": old], now: now))
        #expect(stale.primaryWindow(at: now) == nil)
        #expect(stale.windows[0].remainingPercent(at: now) == nil)
        let next = CodexRateLimitEntry(limitId: "codex",
            primary: .init(usedPercent: 0, windowMinutes: 10080, resetsAtEpoch: 606801), eventTimestamp: 2001)
        let merged = CodexQuotaParser.mergeRateLimits(["codex": old], with: ["codex": next])
        let later = now.addingTimeInterval(1)
        let fresh = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: merged, now: later))
        #expect(fresh.windows.count == 1)
        #expect(fresh.primaryWindow(at: later)?.durationTag == "7D")
        #expect(fresh.primaryWindow(at: later)?.remainingPercent(at: later) == 100)
    }

    @Test("OAuth without telemetry has no window, identity is independent from the log plan")
    func authOnly() throws {
        let usage = try #require(CodexQuotaParser.buildCodexQuotaUsage(
            rateLimits: [:], authPlanTier: "ChatGPT Pro", authEmail: "local@example.org", hasAuth: true))
        #expect(usage.observation(at: Date()) == .unobserved)
        #expect(usage.windows.isEmpty && usage.sampledAt == nil)
        #expect(usage.authPlanTier == "ChatGPT Pro" && usage.planTier == nil)
        #expect(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: [:]) == nil)
        var tracker = QuotaBurnProjector()
        tracker.recordCodex(usage, now: Date())
        #expect(tracker.tracks.isEmpty)
    }

    @Test("Credits retain unlimited, fractional and unknown values and ignore falsy limit signals")
    func codexCreditAndReasonParsing() throws {
        func parse(_ fields: String) throws -> CodexQuotaUsage {
            let line = """
            {"type":"event_msg","payload":{"type":"token_count","rate_limits":{\(fields)}}}
            """
            let raw = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(line.utf8))
            let merged = CodexQuotaParser.mergeRateLimits([:], with: raw, incomingFallbackTimestamp: 123)
            return try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: merged))
        }
        let unlimited = try parse(#""credits":{"unlimited":true,"balance":"0"},"individual_limit":{},"spend_control_reached":false,"rate_limit_reached_type":"""#)
        #expect(unlimited.credits == .unlimited)
        #expect(unlimited.limitReasons.isEmpty)
        #expect(unlimited.sampledAt == Date(timeIntervalSince1970: 123))
        #expect(unlimited.windows.isEmpty)
        let metered = try parse(#""credits":{"has_credits":true,"balance":"0.0012345"},"individual_limit":true,"spend_control_reached":true,"rate_limit_reached_type":"weekly""#)
        #expect(metered.credits == .metered(Decimal(string: "0.0012345")))
        #expect(metered.limitReasons == [.rateLimit("weekly"), .spendControl, .individual])
        for falsy in ["false", "null", "0", "\"0\"", "\"false\"", "\" \"", "{}", "[]", "{\"reached\":false}"] {
            let result = try parse("""
            "credits":{"has_credits":true},"individual_limit":\(falsy),"spend_control_reached":\(falsy),"rate_limit_reached_type":\(falsy)
            """)
            #expect(result.limitReasons.isEmpty)
            #expect(result.credits == .metered(nil))
        }
    }

    @Test("Pace and burn use real durations, event timestamps and independent expiration at render time")
    func codexDailyAndExtraWindows() throws {
        func sample(_ t: Double, used: Double) throws -> CodexQuotaUsage {
            let limits = [
                "codex": CodexRateLimitEntry(limitId: "codex", planType: "plus",
                    primary: .init(usedPercent: used, windowMinutes: 1440, resetsAtEpoch: 44200),
                    secondary: .init(usedPercent: used, windowMinutes: 300, resetsAtEpoch: 1300),
                    eventTimestamp: t),
                "extra": CodexRateLimitEntry(limitId: "extra",
                    primary: .init(usedPercent: used, windowMinutes: 300, resetsAtEpoch: 1300), eventTimestamp: t)
            ]
            return try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: limits, authPlanTier: "ChatGPT Pro",
                hasAuth: true, now: Date(timeIntervalSince1970: t)))
        }
        var tracker = QuotaBurnProjector()
        let now = Date(timeIntervalSince1970: 1000)
        tracker.recordCodex(try sample(940, used: 20), now: now)
        let usage = try sample(1000, used: 30)
        #expect(usage.planTier == "ChatGPT Plus" && usage.authPlanTier == "ChatGPT Pro")
        #expect(usage.windows.map(\.durationTag) == ["1D", "5H", "5H"])
        #expect(usage.windows.map(\.durationSeconds) == [86400, 18000, 18000])
        let day = usage.windows[0]
        let pace = QuotaPaceLogic.compute(usedPercent: 30, resetAt: day.resetAt, windowDurationSeconds: day.durationSeconds, now: now)
        #expect(pace?.elapsedFraction == 0.5)
        tracker.recordCodex(usage, now: now)
        tracker.recordCodex(usage, now: now.addingTimeInterval(60))
        #expect(tracker.tracks.count == 3)
        #expect(tracker.samples(for: day.trackKey).count == 2)
        #expect(tracker.projection(for: day.trackKey, now: now)?.willExhaustBeforeReset == true)
        let five = try #require(usage.primaryWindow(at: now))
        #expect(tracker.projection(for: five.trackKey, now: now)?.willExhaustBeforeReset == false)
        let later = now.addingTimeInterval(300)
        #expect(usage.primaryWindow(at: later) == day)
        #expect(five.remainingPercent(at: later) == nil)
        tracker.recordCodex(usage, now: later)
        #expect(tracker.projection(for: five.trackKey, now: later) == nil)
        #expect(tracker.tracks.count == 1)
        tracker.recordCodex(usage, now: now.addingTimeInterval(43200))
        #expect(tracker.tracks.isEmpty)
    }

    @Test("CodexQuotaParser — parseAuthJSON decodes JWT plan tier & email, rejects API-key-only mode")
    func codexAuthJSONAndAPIKeyRejection() {
        let idToken = Self.makeJWT(payload: [
            "email": "alice@example.org",
            "https://api.openai.com/auth": ["chatgpt_plan_type": "team"],
        ])
        let oauthJSON = """
        {"auth_mode":"chatgpt","OPENAI_API_KEY":null,"tokens":{"id_token":"\(idToken)","access_token":"dummy"}}
        """
        let parsed = CodexQuotaParser.parseAuthJSON(Data(oauthJSON.utf8))
        #expect(parsed.hasAuth == true)
        #expect(parsed.planTier == "ChatGPT Team")
        #expect(parsed.email == "alice@example.org")

        // Fallback to access_token profile.email + enterprise plan
        let accessToken = Self.makeJWT(payload: [
            "https://api.openai.com/auth": ["chatgpt_plan_type": "enterprise"],
            "https://api.openai.com/profile": ["email": "bob@corp.io"],
        ])
        let accessOnlyJSON = """
        {"auth_mode":"chatgpt","tokens":{"access_token":"\(accessToken)"}}
        """
        let parsed2 = CodexQuotaParser.parseAuthJSON(Data(accessOnlyJSON.utf8))
        #expect(parsed2.hasAuth == true)
        #expect(parsed2.planTier == "ChatGPT Enterprise")
        #expect(parsed2.email == "bob@corp.io")

        // API-key-only rejection
        let apiKeyModeJSON = """
        {"auth_mode":"apikey","OPENAI_API_KEY":"sk-proj-fake","tokens":{"id_token":"\(idToken)"}}
        """
        let rejected1 = CodexQuotaParser.parseAuthJSON(Data(apiKeyModeJSON.utf8))
        #expect(rejected1.hasAuth == false)
        #expect(rejected1.planTier == nil)
        #expect(rejected1.email == nil)

        let apiKeyOnlyJSON = """
        {"OPENAI_API_KEY":"sk-proj-fake","tokens":null}
        """
        let rejected2 = CodexQuotaParser.parseAuthJSON(Data(apiKeyOnlyJSON.utf8))
        #expect(rejected2.hasAuth == false)
    }

    // MARK: - 2. ClaudeQuotaParser, CredentialLocator & KeychainCodec Tests

    @Test("CredentialLocator — mdat newest selection & service candidate generation")
    func credentialLocatorNewestAndCandidates() {
        let attrsOld = """
            "acct"<blob>="user"
            "mdat"<timedate>=0x32303236303530313130303030305A00  "20260501100000Z\\000"
        """
        let attrsNew = """
            "acct"<blob>="user"
            "mdat"<timedate>=0x32303236303631353232333030305A00  "20260615223000Z\\000"
        """
        let modOld = CredentialLocator.parseModDate(attrsOld)
        let modNew = CredentialLocator.parseModDate(attrsNew)
        #expect(modOld == "20260501100000Z")
        #expect(modNew == "20260615223000Z")

        let picked = CredentialLocator.pickNewest([
            ("Claude Code-credentials", modOld),
            ("Claude Code-credentials-a1b2c3d4", modNew),
            ("Claude Code-credentials-00000000", nil),
        ])
        #expect(picked == "Claude Code-credentials-a1b2c3d4")

        let services = CredentialLocator.candidateServices(
            envConfigDir: "/custom/claude",
            home: "/Users/test",
            sha256Hex: { s in s.contains("custom") ? "deadbeef12345678" : "cafebabe87654321" }
        )
        #expect(services == [
            "Claude Code-credentials-deadbeef",
            "Claude Code-credentials",
            "Claude Code-credentials-cafebabe",
        ])
    }

    @Test("KeychainCodec — decodes raw JSON, 0x-prefixed hex, and bare hex blobs")
    func keychainCodecHexAndRaw() {
        let raw = #"{"claudeAiOauth":{"accessToken":"tok-abc","expiresAt":1800000000000}}"#
        #expect(KeychainCodec.decodeSecurityValue(raw) == raw)

        let hex = raw.utf8.map { String(format: "%02x", $0) }.joined()
        #expect(KeychainCodec.decodeSecurityValue(hex) == raw)
        #expect(KeychainCodec.decodeSecurityValue("0x" + hex) == raw)
        #expect(KeychainCodec.decodeSecurityValue("   ") == nil)
    }

    @Test("ClaudeQuotaParser — credentials JSON and Anthropic 5h/7d/Sonnet/Scoped/Extra Usage decoding")
    func claudeQuotaParserFullPayload() {
        let credsJSON = """
        {"claudeAiOauth":{"accessToken":"sk-ant-oat01-test","expiresAt":1790000000000,"subscriptionType":"max"}}
        """
        let creds = ClaudeQuotaParser.parseCredentialsJSON(Data(credsJSON.utf8))
        #expect(creds?.accessToken == "sk-ant-oat01-test")
        #expect(creds?.expiresAtMs == 1_790_000_000_000)
        #expect(creds?.subscriptionType == "max")
        #expect(ClaudeQuotaParser.formatSubscriptionTier(creds?.subscriptionType) == "Claude Max")

        // Seconds-precision expiresAt normalized to ms
        let credsSecJSON = #"{"claudeAiOauth":{"accessToken":"tok","expiresAt":1790000000}}"#
        #expect(ClaudeQuotaParser.parseCredentialsJSON(Data(credsSecJSON.utf8))?.expiresAtMs == 1_790_000_000_000)

        let usageJSON = """
        {
          "five_hour": {"utilization": 28.5, "resets_at": "2026-06-01T15:00:00Z"},
          "seven_day": {"utilization": 41.0, "resets_at": "2026-06-07T00:00:00Z"},
          "seven_day_sonnet": {"utilization": 19.0, "resets_at": "2026-06-07T00:00:00Z"},
          "limits": [
            {"kind": "weekly_scoped", "group": "weekly", "percent": 62.5, "resets_at": "2026-06-07T00:00:00Z", "scope": {"model": {"id": "claude-fable", "display_name": "Fable"}}},
            "malformed-entry-must-not-break-decode",
            {"kind": "weekly_scoped", "percent": 15.0, "scope": {"model": {"id": "claude-opus", "display_name": "Opus"}}}
          ],
          "extra_usage": {"is_enabled": true, "used_credits": 12.5, "monthly_limit": 50.0}
        }
        """
        let parsed = ClaudeQuotaParser.parseAnthropicUsageJSON(Data(usageJSON.utf8), planTier: "Claude Max")
        #expect(parsed != nil)
        #expect(parsed?.fiveHour.utilization == 28.5)
        #expect(parsed?.fiveHour.resetsAt == "2026-06-01T15:00:00Z")
        #expect(parsed?.sevenDay.utilization == 41.0)
        #expect(parsed?.sonnet7d?.utilization == 19.0)
        #expect(parsed?.scopedLimits.count == 2)
        #expect(parsed?.scopedLimits[0].id == "claude-fable")
        #expect(parsed?.scopedLimits[0].name == "Fable")
        #expect(parsed?.scopedLimits[0].percent == 62.5)
        #expect(parsed?.scopedLimits[1].id == "claude-opus")
        #expect(parsed?.extraUsage?.enabled == true)
        #expect(parsed?.extraUsage?.usedCredits == 12.5)
        #expect(parsed?.extraUsage?.monthlyLimit == 50.0)

        // Corrupt JSON returns nil
        #expect(ClaudeQuotaParser.parseAnthropicUsageJSON(Data("{\"foo\":1}".utf8)) == nil)
    }

    // MARK: - 3. Black Box Macro-Episode Folding Tests

    @Test("ReplayLogic.foldEpisodes — folds 50+ step trajectory with strict cost, step, error & segment conservation")
    func foldEpisodesLongTrajectoryConservation() {
        var segments: [ReplaySegment] = []
        var cursor = 0.0

        // 1. 6 contiguous explore segments (gap 10s <= 90s) -> 1 EXPLORE episode
        for i in 0..<6 {
            segments.append(ReplaySegment(
                id: "exp-\(i)", kind: .work, startSec: cursor, endSec: cursor + 8,
                stepCount: 3, errorCount: 0, estimatedCostUSD: 0.12,
                digest: ReplayStepDigest(readFiles: ["Sources/File\(i).swift"], toolCounts: [ReplayToolCallCount(name: "read_file", count: 1)])
            ))
            cursor += 18
        }
        // 2. 4 contiguous implement segments editing 3 unique files -> 1 IMPLEMENT episode
        let editedNames = ["Sources/QuotaService.swift", "Sources/SessionMonitor.swift", "Sources/Core_Replay.swift", "Sources/QuotaService.swift"]
        for i in 0..<4 {
            segments.append(ReplaySegment(
                id: "imp-\(i)", kind: .work, startSec: cursor, endSec: cursor + 15,
                stepCount: 4, errorCount: 0, estimatedCostUSD: 0.45,
                digest: ReplayStepDigest(editedFiles: [editedNames[i]], toolCounts: [ReplayToolCallCount(name: "edit_file", count: 1)])
            ))
            cursor += 25
        }
        // 3. 3 contiguous verify/fix segments (work swift test + retryLoop + work error) -> 1 VERIFY & FIX episode
        segments.append(ReplaySegment(
            id: "ver-0", kind: .work, startSec: cursor, endSec: cursor + 12,
            stepCount: 2, errorCount: 0, estimatedCostUSD: 0.20,
            digest: ReplayStepDigest(commands: ["swift test"], toolCounts: [ReplayToolCallCount(name: "run_command", count: 1)])
        ))
        cursor += 20
        segments.append(ReplaySegment(
            id: "ver-1", kind: .retryLoop, startSec: cursor, endSec: cursor + 20,
            stepCount: 5, errorCount: 2, estimatedCostUSD: 0.80,
            isError: true,
            digest: ReplayStepDigest(commands: ["swift test"], errorCategory: "EXIT_ERROR")
        ))
        cursor += 30
        segments.append(ReplaySegment(
            id: "ver-2", kind: .verify, startSec: cursor, endSec: cursor + 10,
            stepCount: 2, errorCount: 0, estimatedCostUSD: 0.15,
            digest: ReplayStepDigest(commands: ["bash scripts/check.sh"])
        ))
        cursor += 15
        // 4. Human wait gate -> 1 WAIT episode
        segments.append(ReplaySegment(
            id: "wait-0", kind: .humanWait, startSec: cursor, endSec: cursor + 45,
            stepCount: 1, errorCount: 0, estimatedCostUSD: 0.0,
            digest: ReplayStepDigest(gateToolName: "run_command")
        ))
        cursor += 50
        // 5. Large gap (> 90s) between two explore segments -> MUST split into 2 separate EXPLORE episodes
        segments.append(ReplaySegment(
            id: "exp-post-1", kind: .work, startSec: cursor, endSec: cursor + 10,
            stepCount: 6, errorCount: 0, estimatedCostUSD: 0.30,
            digest: ReplayStepDigest(readFiles: ["README.md"])
        ))
        cursor += 150 // gap = 140s > 90s!
        segments.append(ReplaySegment(
            id: "exp-post-2", kind: .work, startSec: cursor, endSec: cursor + 10,
            stepCount: 5, errorCount: 0, estimatedCostUSD: 0.25,
            digest: ReplayStepDigest(readFiles: ["AGENTS.md"])
        ))

        let totalSteps = segments.reduce(0) { $0 + $1.stepCount }
        let totalErrors = segments.reduce(0) { $0 + $1.errorCount }
        let totalCost = segments.reduce(0.0) { $0 + $1.estimatedCostUSD }
        #expect(totalSteps >= 50) // 18 + 16 + 9 + 1 + 6 + 5 = 55 steps!

        let episodes = ReplayLogic.foldEpisodes(segments: segments)
        #expect(episodes.count == 6)
        #expect(episodes.map(\.kind) == [.explore, .implement, .verifyFix, .gateWait, .explore, .explore])

        // Exact conservation laws
        #expect(episodes.reduce(0) { $0 + $1.segmentCount } == segments.count)
        #expect(episodes.reduce(0) { $0 + $1.stepCount } == totalSteps)
        #expect(episodes.reduce(0) { $0 + $1.errorCount } == totalErrors)
        #expect(abs(episodes.reduce(0.0) { $0 + $1.estimatedCostUSD } - totalCost) < 1e-9)

        // Concise deterministic labels & deduplicated merged digests
        #expect(episodes[0].summaryLabel == "EXPLORE · 6 reads")
        #expect(episodes[0].digest?.readFiles.count == 6)
        #expect(episodes[1].summaryLabel == "IMPLEMENT · 3 files")
        #expect(episodes[1].digest?.editedFiles == ["Sources/QuotaService.swift", "Sources/SessionMonitor.swift", "Sources/Core_Replay.swift"])
        #expect(episodes[2].summaryLabel == "VERIFY & FIX · swift test")
        #expect(episodes[2].digest?.errorCategory == "EXIT_ERROR")
        #expect(episodes[2].digest?.commands == ["swift test", "bash scripts/check.sh"])
        #expect(episodes[3].summaryLabel == "WAIT · run_command")
        #expect(episodes[3].digest?.gateToolName == "run_command")

        // Monotonic non-overlapping bounds
        for i in 0..<episodes.count {
            #expect(episodes[i].startSec <= episodes[i].endSec)
            if i > 0 { #expect(episodes[i].startSec >= episodes[i - 1].endSec - 1e-9) }
        }
        #expect(ReplayLogic.foldEpisodes(segments: []).isEmpty)
    }

    // MARK: - 4. Live External Session Parsers & Target Classification Tests

    @Test("SessionLogic — Codex live head/tail parsing, approval gates, context snapshot & privacy sanitization")
    func codexLiveSessionParsingAndTargetResolution() {
        let head = """
        {"timestamp":"2026-06-01T10:00:00Z","type":"session_meta","payload":{"id":"codex-sess-01","cwd":"/Users/alice/dev/myrepo","context_window":475000}}
        {"timestamp":"2026-06-01T10:00:01Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>ignored</environment_context>"}]}}
        {"timestamp":"2026-06-01T10:00:02Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fix bug in /Users/alice/dev/myrepo/Sources/App.swift"}]}}
        """
        let tail = """
        {"timestamp":"2026-06-01T10:01:00Z","type":"turn_context","payload":{"model":"gpt-5.4","cwd":"/Users/alice/dev/myrepo"}}
        {"timestamp":"2026-06-01T10:01:10Z","type":"event_msg","payload":{"type":"task_started"}}
        {"timestamp":"2026-06-01T10:01:15Z","type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":475000,"last_token_usage":{"input_tokens":100000,"cached_input_tokens":80000,"output_tokens":400,"total_tokens":100400},"total_token_usage":{"input_tokens":500000,"cached_input_tokens":400000,"output_tokens":1200,"total_tokens":501200}}}}
        {"timestamp":"2026-06-01T10:01:25Z","type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":475000,"last_token_usage":{"input_tokens":120000,"cached_input_tokens":96000,"output_tokens":600,"total_tokens":120600},"total_token_usage":{"input_tokens":620000,"cached_input_tokens":496000,"output_tokens":1800,"total_tokens":621800}}}}
        {"timestamp":"2026-06-01T10:01:26Z","type":"response_item","payload":{"type":"function_call","name":"shell"}}
        """
        let tNow = AppDate.parseISO8601("2026-06-01T10:01:30Z")!.timeIntervalSince1970
        let sum = SessionLogic.parseCodexLiveSession(
            headData: Data(head.utf8),
            tailData: Data(tail.utf8),
            fileMtime: tNow - 2,
            homeDir: "/Users/alice"
        )
        #expect(sum.sessionId == "codex-sess-01")
        #expect(sum.cwd == "/Users/alice/dev/myrepo")
        #expect(sum.model == "gpt-5.4")
        #expect(sum.contextWindowTokens == 475_000)
        #expect(sum.contextUsedTokens == 120_600)
        #expect(abs((sum.cacheHitRatio ?? 0) - 0.8) < 1e-6)
        #expect(sum.title != nil)
        #expect(!(sum.title?.contains("/Users/alice") ?? true))
        #expect(sum.recentOutputSamples.count == 2)
        #expect(sum.recentOutputSamples.last?.outputTokens == 600)
        #expect(sum.recentOutputSamples.last?.durationSeconds == 10.0)

        // Recent -> busy; stale (> 180s) -> idle
        #expect(sum.resolvedStatus(fileMtime: tNow - 2, now: tNow).status == .busy)
        #expect(sum.resolvedStatus(fileMtime: tNow - 200, now: tNow + 200).status == .idle)

        // Approval request -> waiting with waitingToolName
        let waitTail = """
        {"timestamp":"2026-06-01T10:02:00Z","type":"event_msg","payload":{"type":"exec_approval_request"}}
        """
        let waitSum = SessionLogic.parseCodexLiveSession(headData: Data(head.utf8), tailData: Data(waitTail.utf8), fileMtime: tNow, homeDir: "/Users/alice")
        let waitRes = waitSum.resolvedStatus(fileMtime: tNow, now: tNow + 5)
        #expect(waitRes.status == .waiting)
        #expect(waitRes.waitingToolName == "exec")

        // Process & Desktop app classification (including standalone Codex.app GUI exclusion vs embedded CLI)
        #expect(SessionLogic.isCodexProcess(comm: "/opt/homebrew/bin/codex"))
        #expect(SessionLogic.isCodexProcess(comm: "/Applications/ChatGPT.app/Contents/Resources/CodexCLI.app/Contents/MacOS/codex"))
        #expect(SessionLogic.isCodexProcess(comm: "/Applications/Codex.app/Contents/Resources/codex"))
        #expect(!SessionLogic.isCodexProcess(comm: "/Applications/Codex.app/Contents/MacOS/Codex"))
        #expect(SessionLogic.isClaudeProcess(comm: "/usr/local/bin/claude"))
        #expect(SessionLogic.isClaudeProcess(comm: "/Users/alice/.local/share/claude/versions/2.1.83"))
        #expect(!SessionLogic.isClaudeProcess(comm: "/Applications/Claude.app/Contents/MacOS/Claude"))
        #expect(SessionLogic.isCodexDesktopApp(pathOrBundleId: "/Applications/ChatGPT.app"))
        #expect(SessionLogic.isCodexDesktopApp(pathOrBundleId: "com.openai.codex"))

        let table: [Int: SessionLogic.ProcRow] = [
            100: SessionLogic.ProcRow(ppid: 1, tty: "??", comm: "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"),
            200: SessionLogic.ProcRow(ppid: 100, tty: "??", comm: "/Applications/ChatGPT.app/Contents/Resources/CodexCLI.app/Contents/MacOS/codex"),
        ]
        let target = SessionLogic.resolveCodexTarget(table: table, pid: 200)
        #expect(target.isDesktopApp == true)
        #expect(target.procTarget.appPid == 100)
        #expect(target.procTarget.appBundlePath == "/Applications/ChatGPT.app")
    }

    @Test("ReplayStoreMachine.pruneDisabledSources removes disabled external missions/timelines and switches cleanly to enabled mission")
    func replayStorePruneDisabledSources() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let agyMission = ReplayMissionSummary(
            id: "agy-1", title: "AGY Swarm", workspaceLabel: "AGYMonitor", topology: .swarm,
            startedAt: 100, lastActiveAt: 200, durationSec: 100, trackCount: 2, stepCount: 20, isLive: false, source: .antigravity
        )
        let cdxMission = ReplayMissionSummary(
            id: "cdx:sess-1", title: "Codex Rollout", workspaceLabel: "mia", topology: .solo,
            startedAt: 150, lastActiveAt: 250, durationSec: 100, trackCount: 1, stepCount: 12, isLive: false, source: .codex
        )
        let cdxTimeline = ReplayTimeline(
            id: "cdx:sess-1", title: "Codex Rollout", workspaceLabel: "mia", topology: .solo,
            dateLabel: "2026-12-03", totalDurationSec: 100, tracks: [], beams: [],
            totalCostUSD: 1.5, totalTokens: 50_000, retryWasteUSD: 0, retryWastePercent: 0,
            humanWaitSec: 0, humanWaitPercent: 0, totalRetryLoops: 0, source: .codex
        )
        var state = ReplayStoreState(
            indexPhase: .loaded([cdxMission, agyMission], loadedAt: now),
            timelinePhase: .loaded(cdxTimeline),
            selectedMissionId: "cdx:sess-1",
            indexGeneration: 1,
            timelineGeneration: 1
        )

        // Disabling Codex while Black Box is open prunes cdx:sess-1 and loads agy-1 fallback
        let effects = ReplayStoreMachine.reduce(&state, event: .pruneDisabledSources([.antigravity], loadFallbackTimeline: true))
        #expect(state.missions.map(\.id) == ["agy-1"])
        #expect(state.selectedMissionId == "agy-1")
        #expect(state.activeReplay == nil)
        #expect(effects == [.loadTimeline(missionId: "agy-1", generation: 2)])
    }

    // MARK: - 5. Plan Multi-Source Projection, Per-Source Burn Isolation & MenuBar Fallback Tests

    @Test("AGY summary keeps Gemini 80% and Partner Claude 8%/45m strictly isolated per window and flags hidden overflow risk independently")
    func agyNoCrossPoolPairingAndOverflowRisk() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let now = t0.addingTimeInterval(30 * 60) // 30m later
        let reset5h = t0.addingTimeInterval(4 * 3600)
        let reset7d = t0.addingTimeInterval(5 * 86_400)

        var burnStore = MultiSourceQuotaBurnStore()
        // t0: Gemini 5H = 80% left (20% used, flat), Partner 5H = 13.333% left (86.667% used)
        burnStore.record(
            snapshot: PlanQuotaSnapshot(
                fiveHour: PlanQuotaWindowInput(label: "Gemini Models", utilization: 20.0, resetsAt: reset5h),
                sevenDay: PlanQuotaWindowInput(label: "Claude & GPT · 5h", utilization: 86.6667, resetsAt: reset5h),
                accountEmail: "dev@example.com"
            ),
            for: .antigravity,
            at: t0
        )
        // now (+30m): Gemini 5H still 80% left (0%/h burn), Partner 5H dropped to 8% left (~10.67%/h -> ETA 45m!)
        let snapNow = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Gemini Models", utilization: 20.0, resetsAt: reset5h),
            sevenDay: PlanQuotaWindowInput(label: "Claude & GPT · 5h", utilization: 92.0, resetsAt: reset5h),
            agyGeminiWeekly: [
                PlanQuotaWindowInput(id: "gemini_weekly", displayName: "Gemini", utilization: 10.0, resetsAt: reset7d),
            ],
            planTier: "Google AI Ultra",
            accountEmail: "dev@example.com"
        )
        burnStore.record(snapshot: snapNow, for: .antigravity, at: now)

        let summary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: snapNow, source: .live, updatedAt: now, notice: .none),
            burnProjector: burnStore.projector(for: .antigravity),
            now: now
        )

        #expect(summary.status == .ready)
        let slot1 = try #require(summary.slot1)
        let slot2 = try #require(summary.slot2)

        // Slot 1 MUST be Gemini 5H: 80%, normal alert, NO borrowed 45m ETA!
        #expect(slot1.poolKind == .agyGemini5h)
        #expect(slot1.remainingPercent == 80)
        #expect(slot1.durationTag == "5H")
        #expect(slot1.alertLevel == .normal)
        #expect(slot1.willExhaustBeforeReset == false)
        #expect(slot1.secondsToExhaustion == nil)
        #expect(slot1.isUrgentExhaustion == false)

        // Slot 2 MUST be Partner 5H: 8%, critical alert, its own ~45m (2700s) ETA!
        #expect(slot2.poolKind == .agyPartner5h)
        #expect(slot2.remainingPercent == 8)
        #expect(slot2.durationTag == "5H")
        #expect(slot2.alertLevel == .critical)
        #expect(slot2.willExhaustBeforeReset == true)
        #expect(slot2.isUrgentExhaustion == true)
        let etaSec = try #require(slot2.secondsToExhaustion)
        #expect(abs(etaSec - 2700.0) < 30.0)

        // Safe overflow window (Gemini 7D at 90% left) does NOT trigger hasOtherPoolRisk
        #expect(summary.overflowCount == 1)
        #expect(summary.hasOtherPoolRisk == false)

        // Now test urgent hidden overflow pool: both 5H slots safe, hidden Partner 7D at 8% left!
        let snapWithRiskyOverflow = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Gemini Models", utilization: 20.0, resetsAt: reset5h),
            sevenDay: PlanQuotaWindowInput(label: "Claude & GPT · 5h", utilization: 30.0, resetsAt: reset5h),
            agyPartnerWeekly: [
                PlanQuotaWindowInput(id: "claude_partner_weekly", displayName: "Claude", utilization: 92.0, resetsAt: reset7d),
            ]
        )
        let riskSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: snapWithRiskyOverflow, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(riskSummary.slot1?.remainingPercent == 80)
        #expect(riskSummary.slot1?.alertLevel == .normal)
        #expect(riskSummary.slot2?.remainingPercent == 70)
        #expect(riskSummary.slot2?.alertLevel == .normal)
        #expect(riskSummary.overflowCount == 1)
        #expect(riskSummary.hasOtherPoolRisk == true)
        #expect(riskSummary.isOtherPoolRiskCritical == true)
    }

    @Test("AGY weekly-only scoped limit selects its own burn track and AGY Sonnet omits pace when duration is ambiguous")
    func agyWeeklyOnlyTrackAndSonnetDuration() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_100_000)
        let now = t0.addingTimeInterval(2 * 3600)
        let reset7d = now.addingTimeInterval(5 * 86_400)

        var burnStore = MultiSourceQuotaBurnStore()
        // Record fast burn ONLY on claude_partner_weekly via the real AGY raw bucket adapter
        let snapT0 = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [AGYModelQuotaBucket(id: "claude_partner_weekly", title: "Claude", remainingFraction: 0.30, resetAt: reset7d, modelClasses: [.claude])],
            email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: t0
        )
        burnStore.record(snapshot: snapT0, for: .antigravity, at: t0)
        let snapNow = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [AGYModelQuotaBucket(id: "claude_partner_weekly", title: "Claude", remainingFraction: 0.20, resetAt: reset7d, modelClasses: [.claude])],
            email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        burnStore.record(snapshot: snapNow, for: .antigravity, at: now)

        let summary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: snapNow, source: .live, updatedAt: now, notice: .none),
            burnProjector: burnStore.projector(for: .antigravity),
            now: now
        )

        let slot1 = try #require(summary.slot1)
        #expect(slot1.poolKind == .agyPartner7d)
        #expect(slot1.trackKey == QuotaBurnProjector.claudeWeeklyKey)
        #expect(slot1.durationTag == "7D")
        #expect(slot1.remainingPercent == 20)
        // Must pick up claudeWeeklyKey burn (5%/h -> 4h ETA < 5d reset -> urgent!)
        #expect(slot1.willExhaustBeforeReset == true)
        #expect(slot1.isUrgentExhaustion == true)
        #expect(summary.menuBarText == "7d 20%")

        // AGY Sonnet with ambiguous label MUST omit duration & pace (never pass 5H!)
        let ambiguousSonnetSnap = PlanQuotaSnapshot(
            sevenDaySonnet: PlanQuotaWindowInput(label: nil, utilization: 60.0, resetsAt: now.addingTimeInterval(2 * 3600))
        )
        let ambSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: ambiguousSonnetSnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        let ambSonnet = try #require(ambSummary.activeWindows.first { $0.poolKind == .agySonnet })
        #expect(ambSonnet.durationSeconds == nil)
        #expect(ambSonnet.durationTag == nil)
        #expect(ambSonnet.pace == nil)

        // AGY Sonnet with explicit 7D label uses verified 7D duration for pace
        let verifiedSonnetSnap = PlanQuotaSnapshot(
            sevenDaySonnet: PlanQuotaWindowInput(label: "Sonnet · 7d", utilization: 60.0, resetsAt: now.addingTimeInterval(3.5 * 86_400))
        )
        let verSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: verifiedSonnetSnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        let verSonnet = try #require(verSummary.activeWindows.first { $0.poolKind == .agySonnet })
        #expect(verSonnet.durationSeconds == QuotaPaceLogic.sevenDayWindowSeconds)
        #expect(verSonnet.durationTag == "7D")
        #expect(verSonnet.pace != nil)
    }

    @Test("Codex PlanSourceSummary handles 300m+7D, weekly-only, 1D, scoped-only, expired (no false 100%) and OAuth-only unobserved")
    func codexPlanSummaryMatrix() throws {
        let now = Date(timeIntervalSince1970: 1_800_200_000)

        // 1. 300m + 7D + Premium 7D
        let dualLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "plus",
                primary: .init(usedPercent: 35.5, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 + 7200),
                secondary: .init(usedPercent: 42.0, windowMinutes: 10080, resetsAtEpoch: now.timeIntervalSince1970 + 3 * 86400),
                eventTimestamp: now.timeIntervalSince1970 - 120
            ),
            "premium": CodexRateLimitEntry(
                limitId: "premium", limitName: "Premium", planType: "plus",
                primary: .init(usedPercent: 18.0, windowMinutes: 10080, resetsAtEpoch: now.timeIntervalSince1970 + 4 * 86400),
                eventTimestamp: now.timeIntervalSince1970 - 120
            ),
        ]
        let dualCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: dualLimits, now: now))
        let dualSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: dualCodex, planTier: dualCodex.planTier), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(dualSummary.status == .ready)
        #expect(dualSummary.slot1?.durationTag == "5H")
        #expect(dualSummary.slot1?.remainingPercent == 64)
        #expect(dualSummary.slot1?.isEligibleFor5hDial == true)
        #expect(dualSummary.slot2?.durationTag == "7D")
        #expect(dualSummary.slot2?.remainingPercent == 58)
        #expect(dualSummary.slot2?.isEligibleFor5hDial == false)
        #expect(dualSummary.overflowCount == 1)
        #expect(dualSummary.menuBarText == "5H 64%")

        // 2. Weekly-only 10080m (Pro): must NOT use 5H dial!
        let weeklyLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "pro",
                primary: .init(usedPercent: 27.0, windowMinutes: 10080, resetsAtEpoch: now.timeIntervalSince1970 + 5 * 86400),
                eventTimestamp: now.timeIntervalSince1970 - 60
            ),
        ]
        let weeklyCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: weeklyLimits, now: now))
        let weeklySummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: weeklyCodex, planTier: weeklyCodex.planTier), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(weeklySummary.slot1?.durationTag == "7D")
        #expect(weeklySummary.slot1?.remainingPercent == 73)
        #expect(weeklySummary.slot1?.isEligibleFor5hDial == false)
        #expect(weeklySummary.slot2 == nil)
        #expect(weeklySummary.menuBarText == "7D 73%")

        // 3. 1D (1440m) main window: real 1D duration, NOT 5H dial!
        let dailyLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "plus",
                primary: .init(usedPercent: 30.0, windowMinutes: 1440, resetsAtEpoch: now.timeIntervalSince1970 + 43200),
                eventTimestamp: now.timeIntervalSince1970 - 60
            ),
        ]
        let dailyCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: dailyLimits, now: now))
        let dailySummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: dailyCodex, planTier: dailyCodex.planTier), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(dailySummary.slot1?.durationTag == "1D")
        #expect(dailySummary.slot1?.durationSeconds == 86_400)
        #expect(dailySummary.slot1?.isEligibleFor5hDial == false)
        #expect(dailySummary.slot1?.pace?.elapsedFraction == 0.5)

        // 4. Scoped-only window (no main window): shows scoped displayName cleanly
        let scopedOnlyLimits = [
            "premium": CodexRateLimitEntry(
                limitId: "premium", limitName: "Premium", planType: "plus",
                primary: .init(usedPercent: 40.0, windowMinutes: 10080, resetsAtEpoch: now.timeIntervalSince1970 + 2 * 86400),
                eventTimestamp: now.timeIntervalSince1970 - 30
            ),
        ]
        let scopedCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: scopedOnlyLimits, now: now))
        let scopedSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: scopedCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(scopedSummary.slot1?.poolKind == .codexScoped)
        #expect(scopedSummary.slot1?.label == "PREMIUM")
        #expect(scopedSummary.slot1?.remainingPercent == 60)

        // 5. All windows expired: MUST be .staleExpired, NO fake 100%, menuBarText == nil!
        let expiredLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "plus",
                primary: .init(usedPercent: 92.0, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 - 10),
                secondary: .init(usedPercent: 88.0, windowMinutes: 10080, resetsAtEpoch: now.timeIntervalSince1970),
                eventTimestamp: now.timeIntervalSince1970 - 600
            ),
        ]
        let expiredCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: expiredLimits, now: now))
        let expiredSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: expiredCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(expiredSummary.status == .staleExpired)
        #expect(expiredSummary.activeWindows.isEmpty)
        #expect(expiredSummary.expiredWindows.count == 2)
        #expect(expiredSummary.expiredWindows.allSatisfy { $0.remainingPercent == nil })
        #expect(expiredSummary.slot1 == nil)
        #expect(expiredSummary.menuBarText == nil)

        // 6. OAuth-only unobserved: status == .unobserved, updatedAt == nil (no sampledAt), menuBarText == nil
        let authOnly = try #require(CodexQuotaParser.buildCodexQuotaUsage(
            rateLimits: [:], authPlanTier: "ChatGPT Pro", authEmail: "u@example.org", hasAuth: true, now: now
        ))
        let unobservedSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: authOnly), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(unobservedSummary.status == .unobserved)
        #expect(unobservedSummary.updatedAt == nil)
        #expect(unobservedSummary.planTier == nil)
        #expect(unobservedSummary.slot1 == nil)
        #expect(unobservedSummary.menuBarText == nil)
    }

    @Test("MultiSourceQuotaBurnStore isolates projectors per source, namespaces custom buckets, and clears on disable or account switch")
    func perSourceBurnIsolationAndCleanup() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_300_000)
        let t1 = t0.addingTimeInterval(600)
        let reset5h = t0.addingTimeInterval(4 * 3600)

        var store = MultiSourceQuotaBurnStore()

        // Record AGY built-in Gemini 5H AND a custom scoped limit confusingly named "gemini_5h"
        let agySnap0 = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Gemini", utilization: 10.0, resetsAt: reset5h),
            scopedLimits: [
                PlanQuotaWindowInput(id: "gemini_5h", displayName: "Custom Bucket", utilization: 50.0, resetsAt: reset5h),
            ],
            accountEmail: "alice@example.com"
        )
        let agySnap1 = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Gemini", utilization: 20.0, resetsAt: reset5h),
            scopedLimits: [
                PlanQuotaWindowInput(id: "gemini_5h", displayName: "Custom Bucket", utilization: 55.0, resetsAt: reset5h),
            ],
            accountEmail: "alice@example.com"
        )
        store.record(snapshot: agySnap0, for: .antigravity, at: t0)
        store.record(snapshot: agySnap1, for: .antigravity, at: t1)

        // Built-in gemini_5h burned 10% in 10m (60%/h); custom:gemini_5h burned 5% in 10m (30%/h) — NO collision!
        let builtinProj = try #require(store.projection(for: .antigravity, trackKey: QuotaBurnProjector.gemini5hKey, now: t1))
        let customProj = try #require(store.projection(for: .antigravity, trackKey: QuotaBurnProjector.customTrackKey("gemini_5h"), now: t1))
        #expect(abs(builtinProj.burnPctPerHour - 60.0) < 0.1)
        #expect(abs(customProj.burnPctPerHour - 30.0) < 0.1)

        // Record Claude Code 5H burn
        store.record(
            snapshot: PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(label: "Claude · 5h", utilization: 10.0, resetsAt: reset5h)),
            for: .claudeCode,
            at: t0
        )
        store.record(
            snapshot: PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(label: "Claude · 5h", utilization: 30.0, resetsAt: reset5h)),
            for: .claudeCode,
            at: t1
        )
        #expect(store.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)

        // Flood Codex with 20 scoped windows — MUST NOT evict AGY or Claude Code tracks!
        var codexLimits: [String: CodexRateLimitEntry] = [:]
        for i in 0..<20 {
            codexLimits["lim_\(i)"] = CodexRateLimitEntry(
                limitId: "lim_\(i)",
                primary: .init(usedPercent: Double(i + 1), windowMinutes: 300, resetsAtEpoch: reset5h.timeIntervalSince1970),
                eventTimestamp: t1.timeIntervalSince1970
            )
        }
        let floodCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: codexLimits, now: t1))
        store.record(snapshot: PlanQuotaSnapshot(codex: floodCodex), for: .codex, at: t1)
        #expect(store.projector(for: .codex).tracks.count <= QuotaBurnProjector.maxTracks)
        #expect(store.projection(for: .antigravity, trackKey: QuotaBurnProjector.gemini5hKey, now: t1) != nil)
        #expect(store.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)

        // Disabling Codex clears ONLY Codex, leaving AGY and Claude Code intact
        store.pruneDisabledSources([.antigravity, .claudeCode])
        #expect(store.projector(for: .codex).tracks.isEmpty)
        #expect(store.projection(for: .antigravity, trackKey: QuotaBurnProjector.gemini5hKey, now: t1) != nil)
        #expect(store.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)

        // Switching AGY account email wipes ALL AGY tracks (built-in + custom) without touching Claude Code!
        let agyNewAccount = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Gemini", utilization: 5.0, resetsAt: reset5h),
            accountEmail: "bob@example.com"
        )
        store.record(snapshot: agyNewAccount, for: .antigravity, at: t1.addingTimeInterval(60))
        #expect(store.projection(for: .antigravity, trackKey: QuotaBurnProjector.gemini5hKey, now: t1.addingTimeInterval(60)) == nil)
        #expect(store.projector(for: .antigravity).samples(for: QuotaBurnProjector.customTrackKey("gemini_5h")).isEmpty)
        #expect(store.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)
    }

    @Test("MenuBar external Plan fallback returns em-dash instead of AGY quota or monthly cost, and selective tab-entry refresh skips fresh/cooling sources")
    func menuBarExternalFallbackAndSelectiveRefresh() {
        let now = Date(timeIntervalSince1970: 1_800_400_000)

        // Missing Claude Code snapshot MUST return "—" (never AGY quota or "$42.00" monthly cost!)
        let missingCC = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .loading,
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(PlanSummaryBuilder.menuBarValueForPlanTab(
            selectedSource: .claudeCode,
            summary: missingCC,
            currentMonthCostText: "$42.00"
        ) == "—")

        let failedCC = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .failed(error: .rateLimited, retryAt: now.addingTimeInterval(120)),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(PlanSummaryBuilder.menuBarValueForPlanTab(
            selectedSource: .claudeCode,
            summary: failedCC,
            currentMonthCostText: "$42.00"
        ) == "—")

        // Missing/noAccount Codex MUST return "—"
        let noAccountCodex = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .noAccount,
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(PlanSummaryBuilder.menuBarValueForPlanTab(
            selectedSource: .codex,
            summary: noAccountCodex,
            currentMonthCostText: "$42.00"
        ) == "—")

        // Ready Claude Code returns its own formatted 5h window
        let ccSnap = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Claude · 5h", utilization: 28.0, resetsAt: now.addingTimeInterval(3600))
        )
        let readyCC = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: ccSnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(PlanSummaryBuilder.menuBarValueForPlanTab(
            selectedSource: .claudeCode,
            summary: readyCC,
            currentMonthCostText: "$42.00"
        ) == "5h 72%")

        // MenuBar publish gate allows external Plan sources to publish "—" immediately even without month data or AGY quota
        #expect(MenuBarAnchorState.shouldPublishMenuBarValue(
            metric: .followTab,
            tabRawValue: 2,
            hasTodayData: false,
            hasCurrentMonthData: false,
            hasSubscriptionQuota: false,
            isExternalPlanSource: true
        ) == true)

        // Selective tab-entry auto-refresh refreshes ONLY stale non-cooling sources
        let phases: [AgentSource: QuotaPhase<String>] = [
            .antigravity: .ready(snapshot: "fresh", source: .live, updatedAt: now.addingTimeInterval(-10), notice: .none),
            .codex: .ready(snapshot: "stale", source: .live, updatedAt: now.addingTimeInterval(-60), notice: .none),
            .claudeCode: .failed(error: .rateLimited, retryAt: now.addingTimeInterval(180)),
        ]
        let cooldowns: [AgentSource: Date?] = [
            .antigravity: nil,
            .codex: nil,
            .claudeCode: now.addingTimeInterval(180),
        ]
        let toRefresh = QuotaStateReducer.sourcesNeedingAutoRefreshOnTabEntry(
            orderedSources: [.antigravity, .codex, .claudeCode],
            phases: phases,
            cooldowns: cooldowns,
            now: now
        )
        #expect(toRefresh == [.codex])

        // Earliest pending retry picks earliest deadline across all enabled sources
        let retryPhases: [AgentSource: QuotaPhase<String>] = [
            .antigravity: .failed(error: .rateLimited, retryAt: now.addingTimeInterval(300)),
            .codex: .noAccount,
            .claudeCode: .ready(snapshot: "ok", source: .offlineCache, updatedAt: now, notice: .rateLimited(retryAt: now.addingTimeInterval(45))),
        ]
        #expect(PlanSummaryBuilder.earliestPendingRetryAt(
            orderedSources: [.antigravity, .codex, .claudeCode],
            phases: retryPhases
        ) == now.addingTimeInterval(45))
    }

    @Test("Flat Plan keys include all enabled sections in canonical order, independent of menu bar selection")
    func flatPlanLayout() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        let snapshot = PlanQuotaSnapshot(fiveHour: .init(label: "5h", utilization: 20, resetsAt: now.addingTimeInterval(300)))
        typealias Phase = QuotaPhase<PlanQuotaSnapshot>
        let ready = Phase.ready(snapshot: snapshot, source: .live, updatedAt: now, notice: .none)
        func bucket(_ sources: Set<AgentSource>, selected: AgentSource = .antigravity,
                    codex: Phase = .loading, claude: Phase = .noAccount) -> PlanFlatLayoutBucket {
            let selection = DataSourceSelectionState(enabledSources: sources, selectedPlanSource: selected)
            return PlanFlatLayoutBucket(selection: selection) { source in
                let phase = source == .codex ? codex : (source == .claudeCode ? claude : ready)
                let summary = PlanSummaryBuilder.buildSourceSummary(
                    source: source, phase: phase, burnProjector: QuotaBurnProjector(), now: now
                )
                return PlanSummaryBuilder.detailLayoutBucket(for: summary, snapshot: phase.snapshot, visualMode: .instrument)
            }
        }
        let single = bucket([])
        #expect(single.sections.map(\.source) == [.antigravity])
        #expect(single.contentPhase == 0)
        let dual = bucket([.claudeCode], claude: ready)
        #expect(dual.sections.map(\.source) == [.antigravity, .claudeCode])
        #expect(dual.contentPhase == 0)
        #expect(dual == bucket([.claudeCode], selected: .claudeCode, claude: ready))
        #expect(bucket([.codex]).contentPhase != 0)
        #expect(bucket([.claudeCode]).contentPhase != 0)
        let refreshing = Phase.ready(snapshot: snapshot, source: .live, updatedAt: now, notice: .none, isRefreshing: true)
        #expect(bucket([.claudeCode], claude: refreshing).contentPhase != 0)
        let stale = Phase.ready(snapshot: snapshot, source: .live, updatedAt: now, notice: .staleError(.networkFailure))
        #expect(bucket([.claudeCode], claude: stale).contentPhase != 0)
        let failed = Phase.failed(error: .networkFailure, retryAt: nil)
        #expect(bucket([.claudeCode], claude: failed).contentPhase != 0)
        let triple = bucket([.claudeCode, .codex], claude: failed)
        #expect(triple.sections.map(\.source) == [.antigravity, .codex, .claudeCode])
        #expect(triple.sections.map(\.layout.detailPhase) == [0, 2, 3])
        #expect(triple.contentPhase != 0)
        #expect(triple != bucket([.codex, .claudeCode], codex: failed, claude: .loading))
    }

    @Test("Codex Pro weekly dial shares the dual dial height, expires exactly at reset and leaves Classic tracks intact")
    func codexPrimaryDialLayouts() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        let reset = now.addingTimeInterval(3600)
        func window(_ minutes: Int, pool: String = "codex", slot: Int = 0) -> CodexQuotaUsage.Window {
            .init(limitId: pool, slot: slot, displayName: pool, isMain: pool == "codex",
                  usedPercent: 27, windowMinutes: minutes, resetAt: reset, sampledAt: now, observation: .observed)
        }
        func summary(_ windows: [CodexQuotaUsage.Window], at date: Date) -> PlanSourceSummary {
            let snapshot = PlanQuotaSnapshot(codex: CodexQuotaUsage(windows: windows, sampledAt: now,
                planTier: "pro", authPlanTier: nil, accountEmail: nil, credits: nil, limitReasons: []))
            return PlanSummaryBuilder.buildSourceSummary(source: .codex,
                phase: .ready(snapshot: snapshot, source: .live, updatedAt: now, notice: .none),
                burnProjector: QuotaBurnProjector(), now: date)
        }
        func layout(_ summary: PlanSourceSummary, _ mode: TelemetryVisualMode = .instrument) -> PlanDetailLayoutBucket {
            PlanSummaryBuilder.detailLayoutBucket(for: summary, snapshot: nil, visualMode: mode)
        }

        let weekly = window(10080)
        let short = window(300, slot: 1)
        let single = summary([weekly], at: now)
        let one = PlanSummaryBuilder.partitionCodexInstrumentWindows(single.activeWindows)
        #expect(one.primaryDials.map(\.durationTag) == ["7D"])
        #expect(one.secondaryVerniers.isEmpty)
        #expect(single.slot1?.isEligibleFor5hDial == false)
        #expect(single.menuBarText == "7D 73%")
        #expect(layout(single) == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 1, vernierRows: 0, extrasMask: 0))

        let dual = summary([weekly, short], at: now)
        let both = PlanSummaryBuilder.partitionCodexInstrumentWindows(Array(dual.activeWindows.reversed()))
        #expect(both.primaryDials.map(\.durationTag) == ["5H", "7D"])
        #expect(both.secondaryVerniers.isEmpty)
        #expect(dual.menuBarText == "5H 73%")
        #expect(layout(dual) == layout(single))
        #expect(layout(summary([short], at: now)) == layout(single))

        let scoped = [window(300, pool: "premium"), window(10080, pool: "other")]
        let scopedOnly = summary(scoped, at: now)
        #expect(PlanSummaryBuilder.partitionCodexInstrumentWindows(scopedOnly.activeWindows).primaryDials.isEmpty)
        #expect(layout(scopedOnly) == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 0, vernierRows: 1, extrasMask: 0))
        let mixed = summary(scoped + [weekly, short], at: now)
        let groups = PlanSummaryBuilder.partitionCodexInstrumentWindows(mixed.activeWindows)
        #expect((groups.primaryDials + groups.secondaryVerniers).map(\.poolId) == ["codex", "codex", "premium", "other"])
        #expect(layout(mixed, .classic) == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 0, vernierRows: 4, extrasMask: 0))
        #expect(layout(single, .classic).vernierRows == 1)

        let expired = summary([weekly], at: reset)
        #expect(expired.activeWindows.isEmpty)
        #expect(expired.expiredWindows.map(\.durationTag) == ["7D"])
        #expect(layout(expired) == PlanDetailLayoutBucket(detailPhase: 1, dialRows: 0, vernierRows: 0, extrasMask: 8))

        let custom = summary([weekly, short, window(10080, slot: 2), window(1440), window(10082)], at: now)
        let extra = PlanSummaryBuilder.partitionCodexInstrumentWindows(custom.activeWindows)
        #expect(extra.primaryDials.count == 2)
        #expect(extra.secondaryVerniers.map(\.durationTag) == ["1D", "7D", "10082M"])
        #expect(layout(custom).vernierRows == 2)
        for minutes in [10079, 10081] {
            #expect(layout(summary([window(minutes)], at: now)) == layout(single))
        }
    }

    @Test("Codex 10079m uses weekly formatting and the six-hour burn threshold")
    func codexWeeklyLowerBoundary() {
        let duration: TimeInterval = 10079 * 60
        #expect(QuotaPaceLogic.isWeeklyWindowDuration(duration))
        #expect(!QuotaPaceLogic.isWeeklyWindowDuration(duration - 1))
        #expect(!QuotaPaceLogic.isWeeklyWindowDuration(.infinity))
        #expect(!QuotaPaceLogic.isWeeklyWindowDuration(.nan))

        let now = Date(timeIntervalSince1970: 1_800_500_000)
        let window = PlanWindowSummary(
            id: "codex", source: .codex, poolKind: .codexMain, poolId: "codex",
            slot: 0, trackKey: "codex", label: "Codex", durationSeconds: duration,
            durationTag: "10079M", isMain: true, observation: .observed, usedPercent: 70,
            remainingPercent: 30, resetAt: now.addingTimeInterval(duration), sampledAt: now,
            pace: nil, burnProjection: QuotaBurnProjection(
                burnPctPerHour: 5, projectedExhaustionAt: now.addingTimeInterval(21600),
                secondsToExhaustion: 21600, willExhaustBeforeReset: true))
        #expect(window.isUrgentExhaustion)
    }

    @Test("Flat Codex pairs scoped bars, caps row counts and invalidates height at exact 5H expiry")
    func flatCodexRows() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        let reset = now.addingTimeInterval(300)
        func layout(_ count: Int, at date: Date, mode: TelemetryVisualMode = .instrument) -> PlanDetailLayoutBucket {
            let windows = (0...count).map { index in
                CodexQuotaUsage.Window(limitId: index == 0 ? "codex" : "other-\(index)", slot: 0,
                    displayName: "test", isMain: index == 0, usedPercent: 20,
                    windowMinutes: index == 0 ? 300 : 10080, resetAt: index == 0 ? reset : nil,
                    sampledAt: now, observation: .observed)
            }
            let snapshot = PlanQuotaSnapshot(codex: CodexQuotaUsage(windows: windows, sampledAt: now,
                planTier: nil, authPlanTier: nil, accountEmail: nil, credits: .unlimited, limitReasons: []))
            let summary = PlanSummaryBuilder.buildSourceSummary(source: .codex,
                phase: .ready(snapshot: snapshot, source: .live, updatedAt: now, notice: .none),
                burnProjector: QuotaBurnProjector(), now: date)
            return PlanSummaryBuilder.detailLayoutBucket(for: summary, snapshot: snapshot, visualMode: mode)
        }
        #expect(layout(2, at: now) == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 1, vernierRows: 1, extrasMask: 1))
        #expect(layout(2, at: reset) == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 0, vernierRows: 1, extrasMask: 9))
        #expect(layout(0, at: reset).detailPhase != 0)
        #expect(layout(20, at: now).vernierRows == 3)
        #expect(layout(20, at: now, mode: .classic).vernierRows == 4)
    }

    @Test("Claude Code summary separates 5H, 7D, Sonnet 7D & custom scoped limits, backfills missing 7D with Sonnet, and produces finite layout buckets")
    func claudeCodeSummaryAndFiniteLayoutBuckets() throws {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        let r5h = now.addingTimeInterval(3 * 3600)
        let r7d = now.addingTimeInterval(4 * 86_400)

        // Full Claude Code payload: 5H + 7D + Sonnet 7D + extra scoped ("fable")
        let fullSnap = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Claude · 5h", utilization: 25.0, resetsAt: r5h),
            sevenDay: PlanQuotaWindowInput(label: "Claude · 7d", utilization: 40.0, resetsAt: r7d),
            sevenDaySonnet: PlanQuotaWindowInput(label: "Sonnet · 7d", utilization: 15.0, resetsAt: r7d),
            scopedLimits: [
                PlanQuotaWindowInput(id: "claude-fable", displayName: "Fable", utilization: 62.0, resetsAt: r7d, durationSeconds: QuotaPaceLogic.sevenDayWindowSeconds, durationTag: "7D"),
            ],
            planTier: "Claude Max",
            hasExtraUsageEnabled: true
        )
        let fullSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: fullSnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(fullSummary.slot1?.poolKind == .claudeAccount5h)
        #expect(fullSummary.slot1?.remainingPercent == 75)
        #expect(fullSummary.slot2?.poolKind == .claudeAccount7d)
        #expect(fullSummary.slot2?.remainingPercent == 60)
        #expect(fullSummary.overflowCount == 2)
        #expect(fullSummary.activeWindows.map(\.poolKind) == [.claudeAccount5h, .claudeAccount7d, .claudeSonnet7d, .claudeCustomScoped])
        #expect(fullSummary.activeWindows.last?.trackKey == QuotaBurnProjector.customTrackKey("claude-fable"))

        // Missing Account 7D backfills Slot 2 with explicitly labeled Sonnet 7D
        let noWeeklySnap = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(label: "Claude · 5h", utilization: 10.0, resetsAt: r5h),
            sevenDaySonnet: PlanQuotaWindowInput(label: "Sonnet · 7d", utilization: 35.0, resetsAt: r7d)
        )
        let backfillSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: noWeeklySnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(backfillSummary.slot1?.poolKind == .claudeAccount5h)
        #expect(backfillSummary.slot2?.poolKind == .claudeSonnet7d)
        #expect(backfillSummary.slot2?.label == "SONNET")
        #expect(backfillSummary.slot2?.durationTag == "7D")
        #expect(backfillSummary.slot2?.remainingPercent == 65)

        // Finite layout buckets: Instrument vs Classic vs Loading
        let instBucket = PlanSummaryBuilder.detailLayoutBucket(for: fullSummary, snapshot: fullSnap, visualMode: .instrument)
        #expect(instBucket == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 1, vernierRows: 1, extrasMask: 2))
        let classicBucket = PlanSummaryBuilder.detailLayoutBucket(for: fullSummary, snapshot: fullSnap, visualMode: .classic)
        #expect(classicBucket == PlanDetailLayoutBucket(detailPhase: 0, dialRows: 0, vernierRows: 4, extrasMask: 2))
        let loadingSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode, phase: .loading, burnProjector: QuotaBurnProjector(), now: now
        )
        let loadingBucket = PlanSummaryBuilder.detailLayoutBucket(for: loadingSummary, snapshot: nil, visualMode: .instrument)
        #expect(loadingBucket == PlanDetailLayoutBucket(detailPhase: 2, dialRows: 0, vernierRows: 0, extrasMask: 0))
    }

    // MARK: - 6. Stage 1 Review Regression Suite (P0-1..P0-8 & P1-1..P1-4)

    @Test("P0-1: Raw AGY & Claude adapters preserve missing vs real 0% usage without fabricating 100% windows")
    func rawAdapterNoFabricatedWindowsAndRealZeroUsage() throws {
        let now = Date(timeIntervalSince1970: 1_800_600_000)
        let reset5h = now.addingTimeInterval(3 * 3600)
        let reset7d = now.addingTimeInterval(5 * 86_400)
        let iso5h = ISO8601DateFormatter().string(from: reset5h)
        let iso7d = ISO8601DateFormatter().string(from: reset7d)

        // 1. AGY with ONLY claude_partner_weekly (20% left): NO fabricated Gemini 5H or Partner 5H!
        let weeklyOnlySnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [AGYModelQuotaBucket(id: "claude_partner_weekly", title: "Claude", remainingFraction: 0.20, resetAt: reset7d, modelClasses: [.claude])],
            email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        let weeklySummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: weeklyOnlySnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(weeklySummary.activeWindows.count == 1)
        #expect(weeklySummary.slot1?.poolKind == .agyPartner7d)
        #expect(weeklySummary.slot1?.remainingPercent == 20)
        #expect(weeklySummary.slot2 == nil)
        #expect(weeklySummary.overflowCount == 0)
        #expect(weeklySummary.menuBarText == "7d 20%")
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: weeklySummary) == nil)

        // 2. AGY offline fallback with ONLY email & credits (zero buckets): NO fabricated metrics!
        let creditsOnlySnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [],
            email: "dev@example.com", planTier: "Google AI Pro",
            promptCredits: 500, flowCredits: nil, flexCredits: nil, isOfflineCached: true, now: now
        )
        let creditsOnlySummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: creditsOnlySnap, source: .offlineCache, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(creditsOnlySummary.activeWindows.isEmpty)
        #expect(creditsOnlySummary.status == .unobserved)
        #expect(creditsOnlySummary.menuBarText == nil)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: creditsOnlySummary) == nil)

        // 3. AGY real observed 0% used (remainingFraction = 1.0) MUST show 100% remaining
        let realZeroAGY = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [AGYModelQuotaBucket(id: "gemini", title: "Gemini Models", remainingFraction: 1.0, resetAt: reset5h, modelClasses: [.carbon])],
            email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        let realZeroSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: realZeroAGY, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(realZeroSummary.activeWindows.count == 1)
        #expect(realZeroSummary.slot1?.remainingPercent == 100)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: realZeroSummary) == "5h 100%")

        // 4. Claude with ONLY seven_day: NO fabricated 5H!
        let ccOnly7dJSON = Data("""
        {
          "seven_day": { "utilization": 45.0, "resets_at": "\(iso7d)" }
        }
        """.utf8)
        let parsed7d = try #require(ClaudeQuotaParser.parseAnthropicUsage(ccOnly7dJSON, planTier: "Claude Max"))
        let snap7d = PlanSummaryBuilder.buildClaudeQuotaSnapshot(parsed: parsed7d)
        let sum7d = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: snap7d, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(sum7d.activeWindows.count == 1)
        #expect(sum7d.slot1?.poolKind == .claudeAccount7d)
        #expect(sum7d.slot1?.remainingPercent == 55)
        #expect(sum7d.slot2 == nil)

        // 5. Claude with ONLY five_hour (real 0% used) + seven_day_sonnet + scoped item missing percent
        let cc5hSonnetJSON = Data("""
        {
          "five_hour": { "utilization": 0.0, "resets_at": "\(iso5h)" },
          "seven_day_sonnet": { "utilization": 30.0, "resets_at": "\(iso7d)" },
          "limits": [
            { "kind": "weekly_scoped", "group": "weekly", "scope": { "model": { "id": "missing_pct", "display_name": "MissingPct" } } }
          ]
        }
        """.utf8)
        let parsed5hSonnet = try #require(ClaudeQuotaParser.parseAnthropicUsage(cc5hSonnetJSON, planTier: "Claude Pro"))
        #expect(parsed5hSonnet.sevenDay == nil)
        #expect(parsed5hSonnet.scopedLimits.isEmpty) // missing percent skipped, never fabricated as 0%!
        let snap5hSonnet = PlanSummaryBuilder.buildClaudeQuotaSnapshot(parsed: parsed5hSonnet)
        let sum5hSonnet = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: snap5hSonnet, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(sum5hSonnet.activeWindows.count == 2)
        #expect(sum5hSonnet.slot1?.poolKind == .claudeAccount5h)
        #expect(sum5hSonnet.slot1?.remainingPercent == 100)
        #expect(sum5hSonnet.slot2?.poolKind == .claudeSonnet7d)
        #expect(sum5hSonnet.slot2?.remainingPercent == 70)
    }

    @Test("P0-2: Claude custom scoped IDs (cc_sonnet, cc_weekly, claude_partner_weekly) never collide with built-ins, and duplicate AGY weekly disables shared ETA")
    func claudeCustomIdCollisionAndDuplicateAGYWeeklyIsolation() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_650_000)
        let t1 = t0.addingTimeInterval(30 * 60)
        let reset2d = t0.addingTimeInterval(2 * 86_400)
        let iso2d = ISO8601DateFormatter().string(from: reset2d)

        let json0 = Data("""
        {
          "seven_day": { "utilization": 10.0, "resets_at": "\(iso2d)" },
          "seven_day_sonnet": { "utilization": 20.0, "resets_at": "\(iso2d)" },
          "limits": [
            { "kind": "weekly_scoped", "group": "weekly", "percent": 70.0, "resets_at": "\(iso2d)", "scope": { "model": { "id": "cc_sonnet", "display_name": "AliasSonnet" } } },
            { "kind": "weekly_scoped", "group": "weekly", "percent": 50.0, "resets_at": "\(iso2d)", "scope": { "model": { "id": "cc_weekly", "display_name": "AliasWeekly" } } },
            { "kind": "weekly_scoped", "group": "weekly", "percent": 40.0, "resets_at": "\(iso2d)", "scope": { "model": { "id": "claude_partner_weekly", "display_name": "PartnerAlias" } } }
          ]
        }
        """.utf8)
        let json1 = Data("""
        {
          "seven_day": { "utilization": 10.0, "resets_at": "\(iso2d)" },
          "seven_day_sonnet": { "utilization": 20.0, "resets_at": "\(iso2d)" },
          "limits": [
            { "kind": "weekly_scoped", "group": "weekly", "percent": 90.0, "resets_at": "\(iso2d)", "scope": { "model": { "id": "cc_sonnet", "display_name": "AliasSonnet" } } },
            { "kind": "weekly_scoped", "group": "weekly", "percent": 65.0, "resets_at": "\(iso2d)", "scope": { "model": { "id": "cc_weekly", "display_name": "AliasWeekly" } } },
            { "kind": "weekly_scoped", "group": "weekly", "percent": 40.0, "resets_at": "\(iso2d)", "scope": { "model": { "id": "claude_partner_weekly", "display_name": "PartnerAlias" } } }
          ]
        }
        """.utf8)

        let snap0 = PlanSummaryBuilder.buildClaudeQuotaSnapshot(
            parsed: try #require(ClaudeQuotaParser.parseAnthropicUsage(json0)),
            accountFingerprint: "tokA"
        )
        let snap1 = PlanSummaryBuilder.buildClaudeQuotaSnapshot(
            parsed: try #require(ClaudeQuotaParser.parseAnthropicUsage(json1)),
            accountFingerprint: "tokA"
        )
        var burnStore = MultiSourceQuotaBurnStore()
        burnStore.record(snapshot: snap0, for: .claudeCode, at: t0)
        burnStore.record(snapshot: snap1, for: .claudeCode, at: t1)

        let summary = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: snap1, source: .live, updatedAt: t1, notice: .none),
            burnProjector: burnStore.projector(for: .claudeCode),
            now: t1
        )

        // Built-in Sonnet stays 80% remaining, normal alert, NO borrowed 15m ETA!
        let builtinSonnet = try #require(summary.activeWindows.first { $0.poolKind == .claudeSonnet7d })
        #expect(builtinSonnet.trackKey == QuotaBurnProjector.claudeCodeSonnetKey)
        #expect(builtinSonnet.remainingPercent == 80)
        #expect(builtinSonnet.willExhaustBeforeReset == false)
        #expect(builtinSonnet.alertLevel == .normal)

        // Custom alias "cc_sonnet" stays isolated under custom:cc_sonnet, 10% remaining, critical ~15m ETA!
        let customSonnet = try #require(summary.activeWindows.first { $0.poolKind == .claudeCustomScoped && $0.poolId == "cc_sonnet" })
        #expect(customSonnet.trackKey == QuotaBurnProjector.customTrackKey("cc_sonnet"))
        #expect(customSonnet.remainingPercent == 10)
        #expect(customSonnet.willExhaustBeforeReset == true)
        #expect(customSonnet.alertLevel == .critical)
        let eta = try #require(customSonnet.secondsToExhaustion)
        #expect(abs(eta - 900.0) < 30.0)

        // Custom alias "cc_weekly" & "claude_partner_weekly" are both preserved & isolated from built-in weekly!
        let builtinWeekly = try #require(summary.activeWindows.first { $0.poolKind == .claudeAccount7d })
        #expect(builtinWeekly.remainingPercent == 90)
        #expect(builtinWeekly.willExhaustBeforeReset == false)
        let customWeekly = try #require(summary.activeWindows.first { $0.poolKind == .claudeCustomScoped && $0.poolId == "cc_weekly" })
        #expect(customWeekly.trackKey == QuotaBurnProjector.customTrackKey("cc_weekly"))
        #expect(customWeekly.remainingPercent == 35)
        #expect(customWeekly.willExhaustBeforeReset == true)
        let customPartnerAlias = try #require(summary.activeWindows.first { $0.poolKind == .claudeCustomScoped && $0.poolId == "claude_partner_weekly" })
        #expect(customPartnerAlias.trackKey == QuotaBurnProjector.customTrackKey("claude_partner_weekly"))
        #expect(customPartnerAlias.remainingPercent == 60)

        // Defensive AGY duplicate weekly entries: distinct IDs, ambiguous track key disables burn projection
        let dupSnap = PlanQuotaSnapshot(
            agyPartnerWeekly: [
                PlanQuotaWindowInput(id: "claude_partner_weekly", displayName: "Partner A", utilization: 20.0, resetsAt: reset2d),
                PlanQuotaWindowInput(id: "claude_partner_weekly", displayName: "Partner B", utilization: 80.0, resetsAt: reset2d),
            ]
        )
        burnStore.record(snapshot: dupSnap, for: .antigravity, at: t0)
        burnStore.record(snapshot: dupSnap, for: .antigravity, at: t1)
        let dupSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: dupSnap, source: .live, updatedAt: t1, notice: .none),
            burnProjector: burnStore.projector(for: .antigravity),
            now: t1
        )
        let partnerRows = dupSummary.activeWindows.filter { $0.poolKind == .agyPartner7d }
        #expect(partnerRows.count == 2)
        #expect(Set(partnerRows.map(\.id)).count == 2)
        #expect(partnerRows.allSatisfy { $0.burnProjection == nil })
    }

    @Test("P0-3: Account switches (online->offline, known<->nil, Claude token fingerprint) and 401 purge burn tracks and never leak stale ETA")
    func accountBoundaryOfflineAndUnauthorizedBurnIsolation() throws {
        let t0 = Date(timeIntervalSince1970: 1_800_700_000)
        let t1 = t0.addingTimeInterval(30 * 60)
        let t2 = t1.addingTimeInterval(10 * 60)
        let reset5h = t0.addingTimeInterval(4 * 3600)

        var burnStore = MultiSourceQuotaBurnStore()
        // Account A online burn -> urgent ETA
        let a0 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 60, resetsAt: reset5h), accountEmail: "a@example.com")
        let a1 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 85, resetsAt: reset5h), accountEmail: "a@example.com")
        burnStore.record(snapshot: a0, for: .antigravity, at: t0)
        burnStore.record(snapshot: a1, for: .antigravity, at: t1)
        let sumA = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: a1, source: .live, updatedAt: t1, notice: .none),
            burnProjector: burnStore.projector(for: .antigravity),
            now: t1
        )
        #expect(sumA.slot1?.willExhaustBeforeReset == true)

        // Account B offline cache (even with resetsAt == nil): MUST purge A's projector and emit NO burnProjection!
        let bOffline = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(utilization: 85, resetsAt: nil),
            accountEmail: "b@example.com",
            isOfflineCached: true
        )
        burnStore.record(snapshot: bOffline, for: .antigravity, at: t2)
        #expect(burnStore.projector(for: .antigravity).tracks.isEmpty)
        let sumBOffline = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: bOffline, source: .offlineCache, updatedAt: t2, notice: .staleError(.networkFailure)),
            burnProjector: burnStore.projector(for: .antigravity),
            now: t2
        )
        #expect(sumBOffline.slot1?.burnProjection == nil)

        // Known -> nil email clears projector; nil -> known clears projector
        burnStore.record(snapshot: a0, for: .antigravity, at: t0)
        burnStore.record(snapshot: a1, for: .antigravity, at: t1)
        #expect(!burnStore.projector(for: .antigravity).tracks.isEmpty)
        let anonSnap = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 90, resetsAt: reset5h), accountEmail: nil)
        burnStore.record(snapshot: anonSnap, for: .antigravity, at: t2)
        #expect(burnStore.projector(for: .antigravity).samples(for: QuotaBurnProjector.gemini5hKey).count == 1)
        let backToKnown = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 95, resetsAt: reset5h), accountEmail: "a@example.com")
        burnStore.record(snapshot: backToKnown, for: .antigravity, at: t2.addingTimeInterval(60))
        #expect(burnStore.projector(for: .antigravity).samples(for: QuotaBurnProjector.gemini5hKey).count == 1)

        // Claude with accountEmail == nil switching token fingerprint MUST clear burn track!
        let ccA0 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 20, resetsAt: reset5h), accountEmail: nil, accountFingerprint: "fp_login_A")
        let ccA1 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 50, resetsAt: reset5h), accountEmail: nil, accountFingerprint: "fp_login_A")
        burnStore.record(snapshot: ccA0, for: .claudeCode, at: t0)
        burnStore.record(snapshot: ccA1, for: .claudeCode, at: t1)
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)
        let ccB0 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 60, resetsAt: reset5h), accountEmail: nil, accountFingerprint: "fp_login_B")
        burnStore.record(snapshot: ccB0, for: .claudeCode, at: t2)
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t2) == nil)
        #expect(burnStore.projector(for: .claudeCode).samples(for: QuotaBurnProjector.claudeCode5hKey).count == 1)

        // Unauthorized clears track; recovery starts clean without inheriting pre-401 slope
        burnStore.record(snapshot: PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 70, resetsAt: reset5h), accountFingerprint: "fp_login_B"), for: .claudeCode, at: t2.addingTimeInterval(300))
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t2.addingTimeInterval(300)) != nil)
        burnStore.handleUnauthorized(source: .claudeCode)
        #expect(burnStore.projector(for: .claudeCode).tracks.isEmpty)
        burnStore.record(snapshot: PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 75, resetsAt: reset5h), accountFingerprint: "fp_login_B"), for: .claudeCode, at: t2.addingTimeInterval(600))
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t2.addingTimeInterval(600)) == nil)
    }

    @Test("P0-4 & P1-3: QuotaServiceSourceGate isolates epochs across force->disable->enable->force->oldComplete, preserves 429 cooldown, and clears cache on 401")
    func serviceSourceGateEpochIsolationAndCooldownPreservation() {
        let t0 = Date(timeIntervalSince1970: 1_800_750_000)
        var gate = QuotaServiceSourceGate()
        let epoch1 = gate.authorizationEpoch

        // 1. Epoch 1 force refresh starts
        #expect(gate.request(epoch: epoch1, force: true, ttl: 300, now: t0) == .startNetworkFetch(force: true))

        // 2. Disable source -> invalidates epoch & cache
        let epoch2 = gate.invalidateAuthorization()
        #expect(epoch2 > epoch1)
        #expect(!gate.hasValidCacheForCurrentEpoch)

        // 3. Re-enable & force refresh on Epoch 2 -> MUST start its own fetch (NOT coalesce into Epoch 1!)
        #expect(gate.request(epoch: epoch2, force: true, ttl: 300, now: t0.addingTimeInterval(2)) == .startNetworkFetch(force: true))

        // 4. Delayed Epoch 1 response arrives -> MUST drop stale epoch without touching cache or Epoch 2 flight!
        #expect(gate.completeInFlight(epoch: epoch1, outcome: .liveSuccess, now: t0.addingTimeInterval(3)) == .dropStaleEpoch)
        #expect(!gate.hasValidCacheForCurrentEpoch)
        #expect(gate.activeFlightEpoch == epoch2)

        // 5. Epoch 2 response arrives -> delivers and populates Epoch 2 cache
        #expect(gate.completeInFlight(epoch: epoch2, outcome: .liveSuccess, now: t0.addingTimeInterval(4)) == .deliver)
        #expect(gate.hasValidCacheForCurrentEpoch)
        #expect(gate.request(epoch: epoch2, force: false, ttl: 300, now: t0.addingTimeInterval(10)) == .serveCache)

        // 6. Unauthorized (401) clears cache so subsequent re-entry does NOT resurrect old cached success (P1-3)
        #expect(gate.request(epoch: epoch2, force: true, ttl: 300, now: t0.addingTimeInterval(40)) == .startNetworkFetch(force: true))
        #expect(gate.completeInFlight(epoch: epoch2, outcome: .unauthorized, now: t0.addingTimeInterval(41)) == .deliver)
        #expect(!gate.hasValidCacheForCurrentEpoch)
        #expect(gate.request(epoch: epoch2, force: false, ttl: 300, now: t0.addingTimeInterval(42)) == .startNetworkFetch(force: false))

        // 7. Active 429 cooldown is PRESERVED across disable/re-enable (invalidateAuthorization)
        let retryDeadline = t0.addingTimeInterval(180)
        #expect(gate.completeInFlight(epoch: epoch2, outcome: .rateLimited(retryAt: retryDeadline), now: t0.addingTimeInterval(43)) == .deliver)
        let epoch3 = gate.invalidateAuthorization()
        #expect(gate.request(epoch: epoch3, force: true, ttl: 300, now: t0.addingTimeInterval(50)) == .serveCooldown(retryAt: retryDeadline))

        // 8. Per-source tab-entry freshness intervals match TTLs (AGY 60s, Codex 30s, Claude 300s)
        let freshCheckPhases: [AgentSource: QuotaPhase<String>] = [
            .antigravity: .ready(snapshot: "ok", source: .live, updatedAt: t0.addingTimeInterval(-45), notice: .none),
            .codex: .ready(snapshot: "ok", source: .live, updatedAt: t0.addingTimeInterval(-45), notice: .none),
            .claudeCode: .ready(snapshot: "ok", source: .live, updatedAt: t0.addingTimeInterval(-120), notice: .none),
        ]
        let due = QuotaStateReducer.sourcesNeedingAutoRefreshOnTabEntry(
            orderedSources: [.antigravity, .codex, .claudeCode],
            phases: freshCheckPhases,
            cooldowns: [:],
            now: t0
        )
        #expect(due == [.codex])
    }

    @Test("P0-5: Codex prefixed scoped 300m window (codex_premium) is never promoted to main 5H dial alone, alongside main, or after main expires")
    func codexPrefixedScopedNeverPromotedToMain() throws {
        let now = Date(timeIntervalSince1970: 1_800_800_000)

        // 1. Alone
        let aloneLimits = [
            "codex_premium": CodexRateLimitEntry(
                limitId: "codex_premium", limitName: "Premium", planType: "plus",
                primary: .init(usedPercent: 30.0, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 + 7200),
                eventTimestamp: now.timeIntervalSince1970 - 60
            ),
        ]
        let aloneCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: aloneLimits, now: now))
        let aloneSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: aloneCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        let aloneSlot = try #require(aloneSummary.slot1)
        #expect(aloneSlot.isMain == false)
        #expect(aloneSlot.poolKind == .codexScoped)
        #expect(aloneSlot.rawDisplayName == "Premium")
        #expect(aloneSlot.isEligibleFor5hDial == false)

        // 2. Coexisting with exact "codex" main
        let bothLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "plus",
                primary: .init(usedPercent: 15.0, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 + 7200),
                eventTimestamp: now.timeIntervalSince1970 - 60
            ),
            "codex_premium": aloneLimits["codex_premium"]!,
        ]
        let bothCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: bothLimits, now: now))
        let bothSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: bothCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(bothSummary.slot1?.isMain == true)
        #expect(bothSummary.slot1?.isEligibleFor5hDial == true)
        #expect(bothSummary.slot2?.isMain == false)
        #expect(bothSummary.slot2?.rawDisplayName == "Premium")
        #expect(bothSummary.slot2?.isEligibleFor5hDial == false)

        // 3. After exact "codex" main expires, "codex_premium" fills slot 1 as scoped vernier, NEVER promoted to main 5H dial
        let expiredMainLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "plus",
                primary: .init(usedPercent: 80.0, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 - 30),
                eventTimestamp: now.timeIntervalSince1970 - 300
            ),
            "codex_premium": aloneLimits["codex_premium"]!,
        ]
        let expiredMainCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: expiredMainLimits, now: now))
        let expiredMainSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: expiredMainCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(expiredMainSummary.slot1?.isMain == false)
        #expect(expiredMainSummary.slot1?.poolKind == .codexScoped)
        #expect(expiredMainSummary.slot1?.isEligibleFor5hDial == false)
        #expect(expiredMainSummary.expiredWindows.count == 1)
    }

    @Test("P0-7: MenuBar publishes placeholder on metric switch or lost data after first publish, freezes while open, and reads real AGY 5H only")
    func menuBarPublishOnLostDataAndFixedAGY5hOnly() {
        let now = Date(timeIntervalSince1970: 1_800_850_000)

        // Initial launch gating preserved when hasPreviouslyPublished == false
        var anchor = MenuBarAnchorState(initialText: "…")
        #expect(anchor.hasPublishedValue == false)
        #expect(MenuBarAnchorState.shouldPublishMenuBarValue(
            metric: .quota5h, tabRawValue: 2, hasTodayData: false, hasCurrentMonthData: false,
            hasSubscriptionQuota: false, hasPreviouslyPublished: anchor.hasPublishedValue
        ) == false)

        // Publish Codex 64% while following Plan
        anchor.updateValue("5H 64%")
        #expect(anchor.hasPublishedValue == true)
        #expect(anchor.displayedText == "5H 64%")

        // Open popover, then switch metric to fixed .quota5h with NO AGY 5H -> gate allows publishing "—"
        anchor.popoverOpened()
        #expect(MenuBarAnchorState.shouldPublishMenuBarValue(
            metric: .quota5h, tabRawValue: 2, hasTodayData: false, hasCurrentMonthData: false,
            hasSubscriptionQuota: false, hasPreviouslyPublished: anchor.hasPublishedValue
        ) == true)
        let agyMissing = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity, phase: .noAccount, burnProjector: QuotaBurnProjector(), now: now
        )
        let fixedQuotaText = PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: agyMissing) ?? "—"
        #expect(fixedQuotaText == "—")
        anchor.updateValue(fixedQuotaText)
        // Frozen while open, commits atomically on close!
        #expect(anchor.displayedText == "5H 64%")
        anchor.popoverClosed()
        #expect(anchor.displayedText == "—")

        // .costAndQuota degrades to cost when AGY 5H absent, returns nil (-> "—") when both absent
        #expect(PlanSummaryBuilder.fixedCostAndQuotaMenuBarText(costText: "$12.00", agySummary: agyMissing) == "$12.00")
        #expect(PlanSummaryBuilder.fixedCostAndQuotaMenuBarText(costText: nil, agySummary: agyMissing) == nil)
        #expect(PlanSummaryBuilder.menuBarValueForPlanTab(
            selectedSource: .antigravity, summary: agyMissing, currentMonthCostText: nil, hasPreviouslyPublished: true
        ) == "—")
    }

    @Test("P0-8: Extreme finite Codex resets_at (1e30) is rejected at parse time and formatters never overflow")
    func extremeFiniteResetEpochNeverCrashesAndFormatsSafely() throws {
        let now = Date(timeIntervalSince1970: 1_800_900_000)

        // Extreme finite epoch 1e30 in JSONL MUST parse safely with resetsAtEpoch == nil (never Int overflow!)
        let extremeLine = """
        {"timestamp":"2027-01-20T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":20,"window_minutes":300,"resets_at":1e30}}}}
        """
        let parsed = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(extremeLine.utf8))
        let entry = try #require(parsed["codex"])
        #expect(entry.primary?.resetsAtEpoch == nil)
        #expect(entry.primary?.usedPercent == 20)

        // Normal seconds and milliseconds both parse accurately through the wire JSONL parser
        let secLine = """
        {"timestamp":"2027-01-20T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":10,"window_minutes":300,"resets_at":1800907200}}}}
        """
        let msLine = """
        {"timestamp":"2027-01-20T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":10,"window_minutes":300,"resets_at":1800907200000}}}}
        """
        #expect(CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(secLine.utf8))["codex"]?.primary?.resetsAtEpoch == 1_800_907_200)
        #expect(CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(msLine.utf8))["codex"]?.primary?.resetsAtEpoch == 1_800_907_200)
        #expect(CodexRateLimitWindow(usedPercent: 10, windowMinutes: 300, resetsAtEpoch: 1e30).resetsAtEpoch == nil)

        // Formatters handle extreme dates/intervals safely without trapping
        #expect(PlanSummaryBuilder.formatResetDuration(until: Date(timeIntervalSince1970: 1e25), now: now) == "—")
        #expect(PlanSummaryBuilder.formatBurnETADuration(1e25, includeDays: true) == "—")
        #expect(PlanSummaryBuilder.formatBurnETADuration(.infinity, includeDays: true) == "—")
        #expect(PlanSummaryBuilder.formatBurnETADuration(.nan, includeDays: true) == "—")
        #expect(PlanSummaryBuilder.formatCompactAge(since: Date(timeIntervalSince1970: -1e25), now: now) == "—")
    }

    @Test("P1-1: AGY uses family-first slot backfill, never promotes unknown scoped buckets, and enforces strict word-boundary durations")
    func agyFamilyFirstBackfillAndStrictDurationParsing() throws {
        let now = Date(timeIntervalSince1970: 1_800_950_000)
        let r5h = now.addingTimeInterval(3 * 3600)
        let r7d = now.addingTimeInterval(5 * 86_400)

        // Gemini 5H + Gemini 7D + Partner 7D (no Partner 5H) -> Slot 1 = Gemini 5H, Slot 2 = Partner 7D, Overflow = Gemini 7D!
        let snap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [
                AGYModelQuotaBucket(id: "gemini", title: "Gemini Models", remainingFraction: 0.80, resetAt: r5h, modelClasses: [.carbon]),
                AGYModelQuotaBucket(id: "gemini_weekly", title: "Gemini Weekly", remainingFraction: 0.70, resetAt: r7d, modelClasses: [.carbon]),
                AGYModelQuotaBucket(id: "claude_partner_weekly", title: "Claude", remainingFraction: 0.40, resetAt: r7d, modelClasses: [.claude]),
            ],
            email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        let summary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: snap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(summary.slot1?.poolKind == .agyGemini5h)
        #expect(summary.slot2?.poolKind == .agyPartner7d)
        #expect(summary.overflowCount == 1)
        #expect(summary.activeWindows.last?.poolKind == .agyGemini7d)

        // Unknown non-weekly scoped bucket alone: NEVER promoted to Gemini 5H or forced to 7D!
        let unknownScopedSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [
                AGYModelQuotaBucket(id: "veo_custom", title: "Veo Special", remainingFraction: 0.50, resetAt: r5h, modelClasses: []),
                AGYModelQuotaBucket(id: "veo_daily", title: "Veo Daily", remainingFraction: 0.60, resetAt: r5h, modelClasses: []),
            ],
            email: nil, planTier: nil, promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        let unknownSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: unknownScopedSnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(unknownSummary.activeWindows.count == 2)
        #expect(unknownSummary.slot1?.poolKind == .agyCustomScoped)
        #expect(unknownSummary.slot1?.durationSeconds == nil)
        #expect(unknownSummary.slot1?.durationTag == nil)
        #expect(unknownSummary.slot1?.pace == nil)
        #expect(unknownSummary.slot2?.poolKind == .agyCustomScoped)
        #expect(unknownSummary.slot2?.durationTag == "1D")
        #expect(unknownSummary.slot2?.durationSeconds == 86_400)

        // Strict word-boundary duration verification: rejects 15h, 17d, biweekly, conflicting 5h+7d
        #expect(PlanSummaryBuilder.verifiedSonnetWindowDuration(label: "Sonnet 15h") == nil)
        #expect(PlanSummaryBuilder.verifiedSonnetWindowDuration(label: "Sonnet 17d") == nil)
        #expect(PlanSummaryBuilder.verifiedSonnetWindowDuration(label: "Sonnet biweekly") == nil)
        #expect(PlanSummaryBuilder.verifiedSonnetWindowDuration(label: "Sonnet 5h 7d") == nil)
        #expect(PlanSummaryBuilder.verifiedSonnetWindowDuration(label: "Sonnet · 7d")?.tag == "7D")
        #expect(PlanSummaryBuilder.verifiedSonnetWindowDuration(label: "Sonnet 5-hour")?.tag == "5H")

        // Scoped item named "Claude" must NOT suppress independent AGY sevenDaySonnet
        let sonnetWithClaudeScoped = PlanQuotaSnapshot(
            sevenDaySonnet: PlanQuotaWindowInput(label: "Sonnet · 7d", utilization: 25, resetsAt: r7d),
            scopedLimits: [PlanQuotaWindowInput(id: "custom_x", displayName: "Claude", utilization: 10, resetsAt: r7d)]
        )
        let sonnetSum = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: sonnetWithClaudeScoped, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(sonnetSum.activeWindows.contains { $0.poolKind == .agySonnet })
    }

    @Test("P1-2: Codex uses active primary window timestamp, rejects out-of-order & mtime fallback burn, and protects main window across 16+ scoped entries")
    func codexSampleReconciliationFallbackMtimeAndTrackPriority() throws {
        let t0 = Date(timeIntervalSince1970: 1_801_000_000)
        let t1 = t0.addingTimeInterval(600)
        let now = t1.addingTimeInterval(60)

        // 1. Expired main (sampled at t0) + active scoped (sampled at t1): summary.updatedAt MUST be t1!
        let mixedLimits = [
            "codex": CodexRateLimitEntry(
                limitId: "codex", planType: "plus",
                primary: .init(usedPercent: 80, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 - 10),
                eventTimestamp: t0.timeIntervalSince1970
            ),
            "premium": CodexRateLimitEntry(
                limitId: "premium", limitName: "Premium", planType: "plus",
                primary: .init(usedPercent: 25, windowMinutes: 10080, resetsAtEpoch: now.timeIntervalSince1970 + 86400),
                eventTimestamp: t1.timeIntervalSince1970
            ),
        ]
        let mixedCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: mixedLimits, now: now))
        let mixedSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: mixedCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(mixedSummary.updatedAt == t1)

        // 2. File mtime fallback sets isFallbackTimestamp = true and never enters burn projector
        let noTsEntry = CodexRateLimitEntry(
            limitId: "codex", planType: "plus",
            primary: .init(usedPercent: 40, windowMinutes: 300, resetsAtEpoch: now.timeIntervalSince1970 + 7200),
            eventTimestamp: nil
        )
        let mergedFallback = CodexQuotaParser.mergeRateLimits([:], with: ["codex": noTsEntry], incomingFallbackTimestamp: t1.timeIntervalSince1970)
        let fbCodex = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: mergedFallback, now: now))
        #expect(fbCodex.isFallbackTimestamp == true)
        var fbStore = MultiSourceQuotaBurnStore()
        fbStore.record(snapshot: PlanQuotaSnapshot(codex: fbCodex), for: .codex, at: now)
        #expect(fbStore.projector(for: .codex).tracks.isEmpty)
        let fbSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: fbCodex), source: .live, updatedAt: now, notice: .none),
            burnProjector: fbStore.projector(for: .codex),
            now: now
        )
        #expect(fbSummary.isSampleTimestampFallback == true)

        // 3. Main window + 16 same-timestamp lim_* scoped windows scanned twice: main MUST NOT be evicted!
        let fixedMainReset = t0.timeIntervalSince1970 + 7200
        let fixedScopedReset = t0.timeIntervalSince1970 + 86_400
        func makeFlood(usedMain: Double, at ts: Date) throws -> CodexQuotaUsage {
            var map: [String: CodexRateLimitEntry] = [
                "codex": CodexRateLimitEntry(
                    limitId: "codex", planType: "plus",
                    primary: .init(usedPercent: usedMain, windowMinutes: 300, resetsAtEpoch: fixedMainReset),
                    eventTimestamp: ts.timeIntervalSince1970
                ),
            ]
            for i in 0..<16 {
                let id = String(format: "lim_%02d", i)
                map[id] = CodexRateLimitEntry(
                    limitId: id, limitName: "Pool \(i)", planType: "plus",
                    primary: .init(usedPercent: 10, windowMinutes: 10080, resetsAtEpoch: fixedScopedReset),
                    eventTimestamp: ts.timeIntervalSince1970
                )
            }
            return try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: map, now: ts))
        }
        var store = MultiSourceQuotaBurnStore()
        let flood0 = try makeFlood(usedMain: 50, at: t0)
        let flood1 = try makeFlood(usedMain: 70, at: t1)
        store.record(snapshot: PlanQuotaSnapshot(codex: flood0), for: .codex, at: t0)
        store.record(snapshot: PlanQuotaSnapshot(codex: flood1), for: .codex, at: t1)

        let floodSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: flood1), source: .live, updatedAt: t1, notice: .none),
            burnProjector: store.projector(for: .codex),
            now: t1
        )
        #expect(floodSummary.slot1?.isMain == true)
        #expect(floodSummary.slot1?.burnProjection != nil)
        #expect(floodSummary.slot1?.willExhaustBeforeReset == true)

        // 4. Out-of-order older scan (t0) displayed while projector holds newer (t1): MUST omit burn projection!
        let staleOrderSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: flood0), source: .live, updatedAt: now, notice: .none),
            burnProjector: store.projector(for: .codex),
            now: t1
        )
        #expect(staleOrderSummary.slot1?.burnProjection == nil)
    }

    // MARK: - 7. Stage 1 Round 2 Regression Suite (R2 P0-1..P0-6 & R2 P1-1..P1-3)

    @Test("R2 P0-1: Expired AGY desktop offline fallback discards stale buckets instead of fabricating 100%, keeping valid siblings and genuine 0%-used windows")
    func r2P01_expiredAGYDesktopFallbackDoesNotFabricate100Percent() {
        let now = Date(timeIntervalSince1970: 1_801_100_000)
        let yesterday = now.addingTimeInterval(-86_400)
        let future3h = now.addingTimeInterval(3 * 3600)

        let expiredGemini = AGYModelQuotaBucket(
            id: "gemini", title: "Gemini Models", remainingFraction: 0.10, resetAt: yesterday, modelClasses: [.carbon]
        )
        let validPartner = AGYModelQuotaBucket(
            id: "claude_partner", title: "Claude & GPT · 5h", remainingFraction: 0.65, resetAt: future3h, modelClasses: [.claude]
        )
        let genuineUnusedGemini = AGYModelQuotaBucket(
            id: "gemini", title: "Gemini Models", remainingFraction: 1.0, resetAt: future3h, modelClasses: [.carbon]
        )

        // 1. Desktop fallback with ONLY expired Gemini + email/credits: MUST NOT fabricate 100% observed!
        let filteredOnlyExpired = PlanSummaryBuilder.filterActiveOfflineBuckets([expiredGemini], now: now)
        #expect(filteredOnlyExpired.isEmpty)
        let expiredSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [expiredGemini], email: "dev@example.com", planTier: "Google AI Pro",
            promptCredits: 500, flowCredits: nil, flexCredits: nil, isOfflineCached: true, now: now
        )
        let expiredSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: expiredSnap, source: .offlineCache, updatedAt: now, notice: .staleError(.networkFailure)),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(expiredSummary.activeWindows.isEmpty)
        #expect(expiredSummary.status == .unobserved)
        #expect(expiredSummary.menuBarText == nil)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: expiredSummary) == nil)

        // 2. Desktop fallback with expired Gemini + valid future Partner: keeps valid Partner, omits expired Gemini!
        let mixedSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [expiredGemini, validPartner], email: "dev@example.com", planTier: "Google AI Pro",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: true, now: now
        )
        let mixedSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: mixedSnap, source: .offlineCache, updatedAt: now, notice: .staleError(.networkFailure)),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(mixedSummary.activeWindows.count == 1)
        #expect(mixedSummary.slot1?.poolKind == .agyPartner5h)
        #expect(mixedSummary.slot1?.remainingPercent == 65)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: mixedSummary) == nil)

        // 3. Genuine non-expired 0%-used window in offline cache stays 100% remaining (and no burn projection because offline)
        let unusedSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [genuineUnusedGemini], email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: true, now: now
        )
        let unusedSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: unusedSnap, source: .offlineCache, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(unusedSummary.slot1?.poolKind == .agyGemini5h)
        #expect(unusedSummary.slot1?.remainingPercent == 100)
        #expect(unusedSummary.slot1?.burnProjection == nil)
    }

    @Test("R2 P0-2: Raw AGY JSON keeps veo_custom, gemini_special, and biweekly isolated from main 5H/7D tracks")
    func r2P02_rawJSONSpecializedBucketsAndBiweeklyNeverOccupyMainTracks() throws {
        let t0 = Date(timeIntervalSince1970: 1_801_150_000)
        let t1 = t0.addingTimeInterval(30 * 60)
        let reset = t0.addingTimeInterval(4 * 3600)
        let isoReset = ISO8601DateFormatter().string(from: reset)

        // 1. Standalone veo_custom parsed from real quotaSummary JSON must NOT become [.other] -> Partner 5H!
        let veoJSON = Data("""
        {
          "groups": [{
            "displayName": "Video Generation",
            "buckets": [{
              "bucketId": "veo_custom",
              "displayName": "Veo Custom",
              "remainingFraction": 0.45,
              "resetTime": "\(isoReset)"
            }]
          }]
        }
        """.utf8)
        let veoBuckets = AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: nil, quotaSummaryData: veoJSON)
        #expect(veoBuckets.count == 1)
        #expect(veoBuckets[0].id == "veo_custom")
        #expect(veoBuckets[0].modelClasses.isEmpty)
        let veoSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: veoBuckets, email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: t1
        )
        let veoSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: veoSnap, source: .live, updatedAt: t1, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: t1
        )
        #expect(veoSummary.slot1?.poolKind == .agyCustomScoped)
        #expect(veoSummary.slot1?.trackKey == QuotaBurnProjector.customTrackKey("veo_custom"))
        #expect(veoSummary.slot1?.durationSeconds == nil)
        #expect(veoSummary.slot1?.durationTag == nil)

        // 2. Main Gemini 5H at 80% (t0), then standalone gemini_special at 20% (t1, same reset): MUST NOT collide on gemini_5h or compute cross-pool ETA!
        let mainJSON = Data("""
        {
          "groups": [{
            "displayName": "Gemini Models",
            "buckets": [{
              "bucketId": "gemini",
              "displayName": "Gemini Models",
              "remainingFraction": 0.80,
              "resetTime": "\(isoReset)"
            }]
          }]
        }
        """.utf8)
        let specialJSON = Data("""
        {
          "groups": [{
            "displayName": "Gemini Special",
            "buckets": [{
              "bucketId": "gemini_special",
              "displayName": "Gemini Special",
              "remainingFraction": 0.20,
              "resetTime": "\(isoReset)"
            }]
          }]
        }
        """.utf8)
        let mainSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: nil, quotaSummaryData: mainJSON),
            email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: t0
        )
        let specialBuckets = AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: nil, quotaSummaryData: specialJSON)
        #expect(specialBuckets.first?.id == "gemini_special")
        let specialSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: specialBuckets, email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: t1
        )
        var burnStore = MultiSourceQuotaBurnStore()
        burnStore.record(snapshot: mainSnap, for: .antigravity, at: t0)
        burnStore.record(snapshot: specialSnap, for: .antigravity, at: t1)
        let specialSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: specialSnap, source: .live, updatedAt: t1, notice: .none),
            burnProjector: burnStore.projector(for: .antigravity),
            now: t1
        )
        #expect(specialSummary.slot1?.poolKind == .agyCustomScoped)
        #expect(specialSummary.slot1?.trackKey == QuotaBurnProjector.customTrackKey("gemini_special"))
        #expect(specialSummary.slot1?.burnProjection == nil)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: specialSummary) == nil)

        // 3. Biweekly buckets from raw JSON MUST NOT be treated as 7D weekly!
        let biweeklyJSON = Data("""
        {
          "groups": [{
            "displayName": "Claude and GPT models",
            "buckets": [{
              "bucketId": "claude_biweekly",
              "displayName": "Biweekly Limit",
              "window": "biweekly",
              "remainingFraction": 0.55,
              "resetTime": "\(isoReset)"
            }]
          }]
        }
        """.utf8)
        let biBuckets = AGYQuotaParser.mergeLiveQuotaBuckets(availableModelsData: nil, quotaSummaryData: biweeklyJSON)
        #expect(biBuckets.first?.id == "claude_biweekly")
        let biSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: biBuckets, email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: t1
        )
        let biSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: biSnap, source: .live, updatedAt: t1, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: t1
        )
        #expect(biSummary.slot1?.poolKind == .agyCustomScoped)
        #expect(biSummary.slot1?.durationSeconds == nil)
        #expect(biSummary.slot1?.durationTag == nil)
        #expect(biSummary.slot1?.pace == nil)
    }

    @Test("R2 P0-3: AGY auth resolution binds identity to the actual credential used, blocks cross-account CLI merging, and preserves 401 across CLI timeout")
    func r2P03_agyAuthResolutionBindsToActualCredentialAndPreserves401() {
        // Keychain A expired -> falls back to Desktop B token: MUST NOT return A's email!
        let fallbackToB = AGYAuthResolutionLogic.resolve(
            envToken: nil,
            keychainToken: "tokA_expired",
            keychainEmail: "a@example.com",
            keychainExpired: true,
            desktopToken: "tokB_valid",
            desktopEmail: "b@example.com",
            oauthFileToken: nil
        )
        #expect(fallbackToB.origin == .desktop)
        #expect(fallbackToB.token == "tokB_valid")
        #expect(fallbackToB.verifiedEmail == "b@example.com")

        // Desktop B with no email -> verifiedEmail MUST be nil (never A's email!)
        let fallbackToBNoEmail = AGYAuthResolutionLogic.resolve(
            envToken: nil,
            keychainToken: "tokA_expired",
            keychainEmail: "a@example.com",
            keychainExpired: true,
            desktopToken: "tokB_valid",
            desktopEmail: nil,
            oauthFileToken: nil
        )
        #expect(fallbackToBNoEmail.origin == .desktop)
        #expect(fallbackToBNoEmail.verifiedEmail == nil)

        // Cross-account CLI supplement merging blocked when accounts differ or are unverified
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: fallbackToB, cliEmail: "a@example.com") == false)
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: fallbackToB, cliEmail: "b@example.com") == true)
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: fallbackToBNoEmail, cliEmail: "a@example.com") == false)

        // Original .unauthorized failure preserved across CLI timeout
        #expect(AGYAuthResolutionLogic.effectiveErrorAfterCLITimeout(priorError: .unauthorized) == .unauthorized)
        #expect(AGYAuthResolutionLogic.effectiveErrorAfterCLITimeout(priorError: nil) == .networkFailure)
    }

    @Test("R2 P0-4: Claude logout advances authorization epoch and cross-account 429/network failure drops prior account ready snapshot & burn tracks")
    func r2P04_claudeLogoutEpochIsolationAndCrossAccountFailureDropsOldReady() {
        let t0 = Date(timeIntervalSince1970: 1_801_200_000)
        let t1 = t0.addingTimeInterval(600)
        let reset5h = t0.addingTimeInterval(4 * 3600)
        let retryAt = t1.addingTimeInterval(90)

        // 1. Account A force refresh in flight -> confirmed logout invalidates epoch -> Account B starts isolated flight
        var gate = QuotaServiceSourceGate()
        let ep1 = gate.authorizationEpoch
        #expect(gate.request(epoch: ep1, force: true, ttl: 300, now: t0) == .startNetworkFetch(force: true))
        let ep2 = gate.invalidateAuthorization() // confirmed logout
        #expect(gate.request(epoch: ep2, force: true, ttl: 300, now: t0.addingTimeInterval(5)) == .startNetworkFetch(force: true))
        #expect(gate.completeInFlight(epoch: ep1, outcome: .liveSuccess, now: t0.addingTimeInterval(6)) == .dropStaleEpoch)
        #expect(gate.activeFlightEpoch == ep2)

        // 2. Account A ready + burn track -> Account B credential loads and gets 429 -> A's snapshot & ETA dropped, 429 kept!
        var burnStore = MultiSourceQuotaBurnStore()
        let snapA0 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 20, resetsAt: reset5h), accountFingerprint: "fp_A")
        let snapA1 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 50, resetsAt: reset5h), accountFingerprint: "fp_A")
        burnStore.record(snapshot: snapA0, for: .claudeCode, at: t0)
        burnStore.record(snapshot: snapA1, for: .claudeCode, at: t1)
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)

        var phase: QuotaPhase<PlanQuotaSnapshot> = .ready(snapshot: snapA1, source: .live, updatedAt: t1, notice: .none)
        let changed = burnStore.reconcileAccountBoundary(source: .claudeCode, identity: .identified("fp:fp_B"))
        #expect(changed == true)
        #expect(burnStore.projector(for: .claudeCode).tracks.isEmpty)
        phase = QuotaStateReducer.phaseAfterAccountBoundaryChange(phase)
        phase = QuotaStateReducer.reduce(phase, event: .fetchFailed(.rateLimited, retryAt: retryAt, at: t1.addingTimeInterval(30)))
        #expect(phase == .failed(error: .rateLimited, retryAt: retryAt))
    }

    @Test("R2 P0-5: Normal refresh inside TTL coalesces onto in-flight force refresh and never swallows force 401")
    func r2P05_normalRefreshInsideTTLCannotSwallowInFlightForceRefresh() {
        let t0 = Date(timeIntervalSince1970: 1_801_250_000)
        let reset5h = t0.addingTimeInterval(4 * 3600)
        let snap0 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 20, resetsAt: reset5h), accountFingerprint: "fp_A")
        let snap1 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 40, resetsAt: reset5h), accountFingerprint: "fp_A")

        var gate = QuotaServiceSourceGate()
        var uiGen = QuotaFetchGenerationState()
        var burnStore = MultiSourceQuotaBurnStore()
        let ep = gate.authorizationEpoch

        // Seed fresh cached snapshot & burn track at t0
        #expect(gate.request(epoch: ep, force: false, ttl: 300, now: t0) == .startNetworkFetch(force: false))
        #expect(gate.completeInFlight(epoch: ep, outcome: .liveSuccess, now: t0) == .deliver)
        burnStore.record(snapshot: snap0, for: .claudeCode, at: t0.addingTimeInterval(-600))
        burnStore.record(snapshot: snap1, for: .claudeCode, at: t0)
        var phase: QuotaPhase<PlanQuotaSnapshot> = .ready(snapshot: snap1, source: .live, updatedAt: t0, notice: .none)

        // t+10s (inside 300s TTL): force refresh starts
        let forceGen = uiGen.beginFetch(force: true)
        phase = QuotaStateReducer.reduce(phase, event: .beginFetch)
        #expect(gate.request(epoch: ep, force: true, ttl: 300, now: t0.addingTimeInterval(10)) == .startNetworkFetch(force: true))

        // t+11s (popover reopens -> normal refresh inside TTL):
        // Service gate MUST coalesce (NOT serveCache!), and UI MUST NOT bump generation!
        #expect(gate.request(epoch: ep, force: false, ttl: 300, now: t0.addingTimeInterval(11)) == .coalesceIntoInFlight(queueForForcedFollowUp: false))
        #expect(uiGen.shouldCoalesceIntoActiveFetch(force: false, bypassCache: false) == true)

        // t+12s: force refresh returns 401 -> gate clears cache, UI gen1 completes, phase becomes .failed(.unauthorized), burn tracks purged!
        #expect(gate.completeInFlight(epoch: ep, outcome: .unauthorized, now: t0.addingTimeInterval(12)) == .deliver)
        #expect(!gate.hasValidCacheForCurrentEpoch)
        #expect(uiGen.complete(forceGen) == true)
        burnStore.handleUnauthorized(source: .claudeCode)
        phase = QuotaStateReducer.reduce(phase, event: .fetchFailed(.unauthorized, retryAt: nil, at: t0.addingTimeInterval(12)))
        #expect(phase == .failed(error: .unauthorized, retryAt: nil))
        #expect(burnStore.projector(for: .claudeCode).tracks.isEmpty)
    }

    @Test("R2 P0-6: Codex records with missing or empty limit_id never default to main codex or overwrite real main window")
    func r2P06_codexMissingOrEmptyLimitIdNeverDefaultsToMainOrOverwritesCodex() throws {
        let now = Date(timeIntervalSince1970: 1_801_300_000)
        let reset5h = Int(now.timeIntervalSince1970 + 7200)
        let jsonl = """
        {"timestamp":"2027-01-25T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":40.0,"window_minutes":300,"resets_at":\(reset5h)}}}}
        {"timestamp":"2027-01-25T10:05:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_name":"Premium","plan_type":"plus","primary":{"used_percent":20.0,"window_minutes":300,"resets_at":\(reset5h)}}}}
        {"timestamp":"2027-01-25T10:06:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"","plan_type":"plus","primary":{"used_percent":50.0,"window_minutes":300,"resets_at":\(reset5h)},"credits":{"has_credits":true,"balance":"42"},"spend_control_reached":true}}}
        """
        let limits = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(jsonl.utf8))
        #expect(limits.count == 3)
        #expect(limits["codex"]?.primary?.usedPercent == 40.0)

        let usage = try #require(CodexQuotaParser.buildCodexQuotaUsage(rateLimits: limits, now: now))
        #expect(usage.credits == .metered(42))
        #expect(usage.limitReasons == [.spendControl])

        let summary = PlanSummaryBuilder.buildSourceSummary(
            source: .codex,
            phase: .ready(snapshot: PlanQuotaSnapshot(codex: usage), source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        // Real main "codex" stays Slot 1 (60% left, eligible for 5H dial)
        #expect(summary.slot1?.poolKind == .codexMain)
        #expect(summary.slot1?.poolId == "codex")
        #expect(summary.slot1?.remainingPercent == 60)
        #expect(summary.slot1?.isEligibleFor5hDial == true)

        // Missing-ID "Premium" and empty-ID nameless entries stay strictly scoped (never eligible for 5H dial!)
        let scoped = summary.activeWindows.filter { $0.poolKind == .codexScoped }
        #expect(scoped.count == 2)
        #expect(scoped.allSatisfy { !$0.isMain && !$0.isEligibleFor5hDial })
        #expect(scoped.contains { $0.rawDisplayName == "Premium" && $0.remainingPercent == 80 })
        #expect(scoped.contains { $0.rawDisplayName == "Limit" && $0.remainingPercent == 50 })
    }

    @Test("R2 P1-2 & P1-3: Negative sample delta rejected, real Codex event beats newer file mtime, AGY partial 200+429 records cooldown, and TokenPresence invalidates SWR")
    func r2P12_P13_strictReconciliationRealEventPriorityAndPartial429() throws {
        let t0 = Date(timeIntervalSince1970: 1_801_350_000)
        let t1 = t0.addingTimeInterval(600)
        let reset5h = t0.addingTimeInterval(4 * 3600)

        // 1. Strict reconciledProjection: rejects ANY negative delta (-1s, -0.01s) and 0.4% drift
        var proj = QuotaBurnProjector()
        proj.record(trackKey: "codex:codex:0:300", remainingPercent: 80.0, resetsAt: reset5h, at: t0)
        proj.record(trackKey: "codex:codex:0:300", remainingPercent: 60.0, resetsAt: reset5h, at: t1)
        #expect(proj.reconciledProjection(for: "codex:codex:0:300", expectedRemainingPercent: 60.0, expectedResetAt: reset5h, expectedSampledAt: t1, now: t1) != nil)
        #expect(proj.reconciledProjection(for: "codex:codex:0:300", expectedRemainingPercent: 60.0, expectedResetAt: reset5h, expectedSampledAt: t1.addingTimeInterval(10), now: t1.addingTimeInterval(10)) != nil)
        #expect(proj.reconciledProjection(for: "codex:codex:0:300", expectedRemainingPercent: 60.4, expectedResetAt: reset5h, expectedSampledAt: t1.addingTimeInterval(-1.0), now: t1) == nil)
        #expect(proj.reconciledProjection(for: "codex:codex:0:300", expectedRemainingPercent: 60.0, expectedResetAt: reset5h, expectedSampledAt: t1.addingTimeInterval(-0.01), now: t1) == nil)
        #expect(proj.reconciledProjection(for: "codex:codex:0:300", expectedRemainingPercent: 60.4, expectedResetAt: reset5h, expectedSampledAt: t1, now: t1) == nil)

        // 2. Real Codex event timestamp wins over a newer file-mtime fallback entry
        let realEntry = CodexRateLimitEntry(
            limitId: "codex", planType: "plus",
            primary: .init(usedPercent: 35, windowMinutes: 300, resetsAtEpoch: reset5h.timeIntervalSince1970),
            eventTimestamp: t0.timeIntervalSince1970, isFallbackTimestamp: false
        )
        let mtimeOnlyEntry = CodexRateLimitEntry(
            limitId: "codex", planType: "plus",
            primary: .init(usedPercent: 10, windowMinutes: 300, resetsAtEpoch: reset5h.timeIntervalSince1970),
            eventTimestamp: nil
        )
        let merged = CodexQuotaParser.mergeRateLimits(
            ["codex": realEntry],
            with: ["codex": mtimeOnlyEntry],
            incomingFallbackTimestamp: t0.addingTimeInterval(3600).timeIntervalSince1970
        )
        #expect(merged["codex"]?.primary?.usedPercent == 35)
        #expect(merged["codex"]?.isFallbackTimestamp == false)
        #expect(merged["codex"]?.eventTimestamp == t0.timeIntervalSince1970)

        // 3. AGY partial 200 + 429 preserves live outcome AND records 429 cooldown in service gate
        let dl = t1.addingTimeInterval(120)
        let detailed = LiveQuotaHTTPOutcome.classifyLiveHTTPDetailed(hasMergedBuckets: true, statuses: [200, 429], rateLimitDeadline: dl)
        #expect(detailed.outcome == .live)
        #expect(detailed.partialRateLimitDeadline == dl)
        var gate = QuotaServiceSourceGate()
        let ep = gate.authorizationEpoch
        #expect(gate.request(epoch: ep, force: true, ttl: 60, now: t1) == .startNetworkFetch(force: true))
        #expect(gate.completeInFlight(epoch: ep, outcome: .livePartialRateLimited(retryAt: dl), now: t1) == .deliver)
        #expect(gate.hasValidCacheForCurrentEpoch)
        #expect(gate.request(epoch: ep, force: true, ttl: 60, now: t1.addingTimeInterval(10)) == .serveCooldown(retryAt: dl))
        #expect(gate.request(epoch: ep, force: false, ttl: 60, now: t1.addingTimeInterval(10)) == .serveCooldown(retryAt: dl))

        // 4. TokenPresenceProbeState.invalidate() rejects stale queued SWR completions (R2 P1-1)
        var presence = TokenPresenceProbeState(ttl: 60)
        presence.recordResult(true, at: t0)
        #expect(presence.evaluate(now: t0.addingTimeInterval(65)) == .returnCachedAndRevalidate(true))
        let swrGen = presence.generation
        presence.invalidate()
        #expect(presence.recordRevalidatedResult(true, generation: swrGen, at: t0.addingTimeInterval(66)) == false)
        #expect(presence.evaluate(now: t0.addingTimeInterval(66)) == .probeSynchronously)
    }

    @Test("R3 P0-1: AGY non-standard summary periods and weekly model buckets never occupy 5H tracks")
    func r3P01_agyNonStandardPeriodAndWeeklyModelBucketsNeverOccupy5h() {
        let now = Date(timeIntervalSince1970: 1_801_400_000)
        let isoFmt = ISO8601DateFormatter()
        let iso5h = isoFmt.string(from: now.addingTimeInterval(4 * 3600))
        let iso7d = isoFmt.string(from: now.addingTimeInterval(6 * 86_400))

        // 1. Raw summary input: bucketId="gemini", window="biweekly" MUST NOT emit id="gemini" or promote to 5H!
        let biweeklyGeminiJSON = Data("""
        {
          "groups": [{
            "displayName": "Gemini Models",
            "buckets": [{
              "bucketId": "gemini",
              "displayName": "Biweekly Limit",
              "window": "biweekly",
              "remainingFraction": 0.42,
              "resetTime": "\(iso7d)"
            }]
          }]
        }
        """.utf8)
        let biBuckets = AGYQuotaParser.parseAvailableModelsJSON(biweeklyGeminiJSON)
        #expect(biBuckets.count == 1)
        #expect(biBuckets[0].id == "gemini_biweekly")
        let biSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: biBuckets, email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        #expect(biSnap.fiveHour == nil)
        #expect(biSnap.agyGeminiWeekly.isEmpty)
        #expect(biSnap.scopedLimits.count == 1)
        let biSummary = PlanSummaryBuilder.buildSourceSummary(
            source: .antigravity,
            phase: .ready(snapshot: biSnap, source: .live, updatedAt: now, notice: .none),
            burnProjector: QuotaBurnProjector(),
            now: now
        )
        #expect(biSummary.slot1?.poolKind == .agyCustomScoped)
        #expect(biSummary.slot1?.durationTag == nil)
        #expect(biSummary.slot1?.pace == nil)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: biSummary) == nil)

        // 2. Raw fetchAvailableModels input: quotaBucketName="gemini_weekly" & "claude_partner_weekly"
        //    MUST preserve their weekly suffix and NEVER merge into 5H buckets!
        let modelsWithWeeklyJSON = Data("""
        {
          "models": {
            "gemini-2.5-pro": {
              "displayName": "Gemini 2.5 Pro",
              "quotaBucketName": "gemini",
              "quotaInfo": { "remainingFraction": 0.80, "resetTime": "\(iso5h)" }
            },
            "gemini-2.5-pro-weekly": {
              "displayName": "Gemini 2.5 Pro Weekly",
              "quotaBucketName": "gemini_weekly",
              "quotaInfo": { "remainingFraction": 0.25, "resetTime": "\(iso7d)" }
            },
            "claude-sonnet-4": {
              "displayName": "Claude Sonnet 4",
              "quotaBucketName": "claude_partner",
              "quotaInfo": { "remainingFraction": 0.70, "resetTime": "\(iso5h)" }
            },
            "claude-sonnet-4-weekly": {
              "displayName": "Claude Sonnet 4 Weekly",
              "quotaBucketName": "claude_partner_weekly",
              "quotaInfo": { "remainingFraction": 0.15, "resetTime": "\(iso7d)" }
            }
          }
        }
        """.utf8)
        let modelBuckets = AGYQuotaParser.parseAvailableModelsJSON(modelsWithWeeklyJSON)
        #expect(modelBuckets.map(\.id) == ["gemini", "gemini_weekly", "claude_partner", "claude_partner_weekly"])
        #expect(modelBuckets[0].remainingPercent == 80)
        #expect(modelBuckets[1].remainingPercent == 25)
        #expect(modelBuckets[2].remainingPercent == 70)
        #expect(modelBuckets[3].remainingPercent == 15)

        let modelSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: modelBuckets, email: "dev@example.com", planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        #expect(modelSnap.fiveHour?.remainingPercent == 80)
        #expect(modelSnap.sevenDay?.remainingPercent == 70)
        #expect(modelSnap.agyGeminiWeekly.first?.remainingPercent == 25)
        #expect(modelSnap.agyPartnerWeekly.first?.remainingPercent == 15)

        // 3. Direct builder guard: even if an unparsed bucket carries id="gemini" with a Biweekly title,
        //    buildAGYQuotaSnapshot MUST NOT promote it into 5H!
        let directGuardSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [AGYModelQuotaBucket(id: "gemini", title: "Gemini · Biweekly", remainingFraction: 0.35, resetAt: now.addingTimeInterval(10 * 86_400), modelClasses: [.carbon])],
            email: nil, planTier: nil, promptCredits: nil, flowCredits: nil, flexCredits: nil, isOfflineCached: false, now: now
        )
        #expect(directGuardSnap.fiveHour == nil)
        #expect(directGuardSnap.scopedLimits.count == 1)
    }

    @Test("R3 P0-2: AGY blocks Keychain A + CLI B supplement, blocks mismatched Desktop metadata, and isolates dual Desktop DB records")
    func r3P02_agyCrossAccountKeychainAndDualDesktopDBIsolation() {
        // 1. Keychain A + CLI B / unverified CLI / unverified Keychain MUST NOT merge CLI supplements!
        let keychainA = AGYAuthResolutionLogic.resolve(
            envToken: nil,
            keychainToken: "tok_keychain_A",
            keychainEmail: "a@example.com",
            keychainExpired: false,
            desktopToken: "tok_desktop_B",
            desktopEmail: "b@example.com",
            oauthFileToken: nil
        )
        #expect(keychainA.origin == .keychain)
        #expect(keychainA.verifiedEmail == "a@example.com")
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: keychainA, cliEmail: "b@example.com") == false)
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: keychainA, cliEmail: nil) == false)
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: keychainA, cliEmail: "A@EXAMPLE.COM") == true)

        let keychainNoEmail = AGYAuthResolutionLogic.resolve(
            envToken: nil,
            keychainToken: "tok_keychain_anon",
            keychainEmail: nil,
            keychainExpired: false,
            desktopToken: nil,
            desktopEmail: nil,
            oauthFileToken: nil
        )
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: keychainNoEmail, cliEmail: "a@example.com") == false)

        // 2. Desktop credits & tier metadata attachment MUST be blocked on account mismatch or unverified email!
        #expect(AGYAuthResolutionLogic.canAttachDesktopMetadata(auth: keychainA, desktopEmail: "b@example.com") == false)
        #expect(AGYAuthResolutionLogic.canAttachDesktopMetadata(auth: keychainA, desktopEmail: nil) == false)
        #expect(AGYAuthResolutionLogic.canAttachDesktopMetadata(auth: keychainA, desktopEmail: "a@example.com") == true)
        #expect(AGYAuthResolutionLogic.canFallbackToDesktopOffline(auth: keychainA, desktopEmail: "b@example.com") == false)
        #expect(AGYAuthResolutionLogic.canFallbackToDesktopOffline(auth: keychainA, desktopEmail: nil) == false)
        #expect(AGYAuthResolutionLogic.canFallbackToDesktopOffline(auth: keychainA, desktopEmail: "a@example.com") == true)

        let envAuth = AGYAuthResolutionLogic.resolve(
            envToken: "tok_env",
            keychainToken: nil, keychainEmail: nil, keychainExpired: false,
            desktopToken: "tok_desktop_B", desktopEmail: "b@example.com", oauthFileToken: nil
        )
        #expect(AGYAuthResolutionLogic.canAttachDesktopMetadata(auth: envAuth, desktopEmail: "b@example.com") == false)
        #expect(AGYAuthResolutionLogic.canMergeCLISupplement(auth: envAuth, cliEmail: "b@example.com") == false)

        // 3. Dual Desktop state.vscdb isolation: DB #1 has token A only, DB #2 has email B + credits B + buckets B.
        //    Selector MUST pick ONE single DB record without mixing token A with email/credits/buckets from DB #2!
        let db1TokenOnly = AGYDesktopDBRecord(userStatus: nil, modelCredits: nil, accessToken: "ya29.token_A")
        let bucketB = AGYModelQuotaBucket(id: "gemini", title: "Gemini Models", remainingFraction: 0.65, resetAt: nil, modelClasses: [.carbon])
        let db2OtherProfile = AGYDesktopDBRecord(
            userStatus: AGYDecodedUserStatus(email: "b@example.com", planName: "Google AI Ultra", promptCredits: 500, flowCredits: 250, flexCredits: 100, buckets: [bucketB]),
            modelCredits: 500,
            accessToken: nil
        )
        let selected = AGYAuthResolutionLogic.selectDesktopRecord([db1TokenOnly, db2OtherProfile])
        #expect(selected == db1TokenOnly)
        #expect(selected.accessToken == "ya29.token_A")
        #expect(selected.userStatus == nil)
        #expect(selected.modelCredits == nil)

        // When no DB has a live token, newest DB with buckets wins intact (no cross-DB mixing)
        let bucketA = AGYModelQuotaBucket(id: "gemini", title: "Gemini Models", remainingFraction: 0.90, resetAt: nil, modelClasses: [.carbon])
        let db1OfflineA = AGYDesktopDBRecord(
            userStatus: AGYDecodedUserStatus(email: "a@example.com", planName: "Google AI Pro", promptCredits: 120, buckets: [bucketA]),
            modelCredits: nil,
            accessToken: nil
        )
        let selectedOffline = AGYAuthResolutionLogic.selectDesktopRecord([db1OfflineA, db2OtherProfile])
        #expect(selectedOffline == db1OfflineA)
        #expect(selectedOffline.userStatus?.email == "a@example.com")
        #expect(selectedOffline.modelCredits == nil)
    }

    @Test("R3 P0-3: Claude cross-account queued force refresh during 429 drops Account A snapshot & burn tracks while preserving Account B cooldown")
    func r3P03_claudeCrossAccountQueuedForceRefreshDuring429DropsOldReadyAndKeepsCooldown() {
        let t0 = Date(timeIntervalSince1970: 1_801_450_000)
        let t1 = t0.addingTimeInterval(600)
        let t2 = t1.addingTimeInterval(30)
        let reset5h = t0.addingTimeInterval(4 * 3600)
        let retryAt = t2.addingTimeInterval(90)

        var gate = QuotaServiceSourceGate()
        var uiGen = QuotaFetchGenerationState()
        var burnStore = MultiSourceQuotaBurnStore()
        let ep = gate.authorizationEpoch
        let idA: PlanAccountIdentity = .identified("fp:acct_A")
        let idB: PlanAccountIdentity = .identified("fp:acct_B")

        // 1. Account A is .ready with active burn track & ETA
        let snapA0 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 20, resetsAt: reset5h), accountFingerprint: "acct_A")
        let snapA1 = PlanQuotaSnapshot(fiveHour: PlanQuotaWindowInput(utilization: 50, resetsAt: reset5h), accountFingerprint: "acct_A")
        #expect(gate.recordObservedIdentity(idA, epoch: ep) == false)
        #expect(gate.request(epoch: ep, force: false, ttl: 300, now: t1) == .startNetworkFetch(force: false))
        #expect(gate.completeInFlight(epoch: ep, outcome: .liveSuccess, observedIdentity: idA, now: t1) == .deliver)
        burnStore.record(snapshot: snapA0, for: .claudeCode, at: t0)
        burnStore.record(snapshot: snapA1, for: .claudeCode, at: t1)
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t1) != nil)
        var phase: QuotaPhase<PlanQuotaSnapshot> = .ready(snapshot: snapA1, source: .live, updatedAt: t1, notice: .none)

        // 2. Switch to Account B -> normal refresh (gen1) starts in-flight (e.g. bypassCache or expired TTL)
        let gen1 = uiGen.beginFetch(force: false)
        phase = QuotaStateReducer.reduce(phase, event: .beginFetch)
        #expect(gate.request(epoch: ep, force: false, bypassCache: true, ttl: 300, now: t2) == .startNetworkFetch(force: false))
        // Service loads B's token and reconciles identity inside the flight -> clears A's cached snapshot
        #expect(gate.recordObservedIdentity(idB, epoch: ep) == true)
        #expect(!gate.hasValidCacheForCurrentEpoch)

        // 3. While B's normal refresh is in-flight, user presses ⌘R -> gen2 supersedes gen1 and queues forced follow-up!
        #expect(uiGen.shouldCoalesceIntoActiveFetch(force: true, bypassCache: false) == false)
        let gen2 = uiGen.beginFetch(force: true)
        #expect(gate.request(epoch: ep, force: true, ttl: 300, now: t2.addingTimeInterval(1)) == .coalesceIntoInFlight(queueForForcedFollowUp: true))

        // 4. Account B's in-flight request returns HTTP 429!
        let completion = gate.completeInFlight(
            epoch: ep,
            outcome: .rateLimited(retryAt: retryAt),
            observedIdentity: idB,
            now: t2.addingTimeInterval(2)
        )
        #expect(completion == .deliverAndCooldownFollowUp(retryAt: retryAt, observedIdentity: idB))

        // Old callback (gen1) is dropped by UsageStore; queued force callback (gen2) runs WITH idB!
        #expect(uiGen.complete(gen1) == false)
        #expect(uiGen.complete(gen2) == true)

        if case .deliverAndCooldownFollowUp(let dl, let deliveredId) = completion {
            #expect(deliveredId == idB)
            if let obs = deliveredId, burnStore.reconcileAccountBoundary(source: .claudeCode, identity: obs) {
                phase = QuotaStateReducer.phaseAfterAccountBoundaryChange(phase)
            }
            phase = QuotaStateReducer.reduce(phase, event: .fetchFailed(.rateLimited, retryAt: dl, at: t2.addingTimeInterval(2)))
        } else {
            Issue.record("Expected deliverAndCooldownFollowUp with Account B identity")
        }

        // 5. Verify: Account A's snapshot AND burn tracks/ETA are completely purged, while Account B's 429 cooldown remains active!
        #expect(phase == .failed(error: .rateLimited, retryAt: retryAt))
        #expect(phase.snapshot == nil)
        #expect(burnStore.projector(for: .claudeCode).tracks.isEmpty)
        #expect(burnStore.projection(for: .claudeCode, trackKey: QuotaBurnProjector.claudeCode5hKey, now: t2.addingTimeInterval(2)) == nil)
        #expect(gate.activeCooldownDeadline(at: t2.addingTimeInterval(10)) == retryAt)
        #expect(gate.lastObservedIdentity == idB)
        #expect(gate.request(epoch: ep, force: true, ttl: 300, now: t2.addingTimeInterval(10)) == .serveCooldown(retryAt: retryAt))
    }

    @Test("R3 P1-1: Offline cached snapshots exclude expired windows when evaluated after resetAt")
    func r3P11_offlineSnapshotExpiredWindowsExcludedAtSummaryEvaluationTime() {
        let t0 = Date(timeIntervalSince1970: 1_801_500_000)
        let resetShort = t0.addingTimeInterval(60)
        let resetLong = t0.addingTimeInterval(3600)

        // Offline AGY snapshot built at t0 when both resets were still in the future
        let agyOfflineSnap = PlanSummaryBuilder.buildAGYQuotaSnapshot(
            buckets: [
                AGYModelQuotaBucket(id: "gemini", title: "Gemini Models", remainingFraction: 0.40, resetAt: resetShort, modelClasses: [.carbon]),
                AGYModelQuotaBucket(id: "claude_partner", title: "Claude & GPT · 5h", remainingFraction: 0.55, resetAt: resetLong, modelClasses: [.claude]),
            ],
            email: "dev@example.com",
            planTier: "Google AI Ultra",
            promptCredits: nil, flowCredits: nil, flexCredits: nil,
            isOfflineCached: true,
            now: t0
        )
        let phase: QuotaPhase<PlanQuotaSnapshot> = .ready(snapshot: agyOfflineSnap, source: .offlineCache, updatedAt: t0, notice: .staleError(.networkFailure))

        // Before resetShort: both windows active
        let beforeShort = PlanSummaryBuilder.buildSourceSummary(source: .antigravity, phase: phase, burnProjector: QuotaBurnProjector(), now: t0.addingTimeInterval(30))
        #expect(beforeShort.activeWindows.count == 2)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: beforeShort) == "5h 40%")

        // After resetShort, before resetLong: expired Gemini offline window is EXCLUDED (NOT kept as observed with nil reset!)
        let afterShort = PlanSummaryBuilder.buildSourceSummary(source: .antigravity, phase: phase, burnProjector: QuotaBurnProjector(), now: t0.addingTimeInterval(120))
        #expect(afterShort.activeWindows.count == 1)
        #expect(afterShort.activeWindows[0].poolKind == .agyPartner5h)
        #expect(PlanSummaryBuilder.fixedQuota5hMenuBarText(agySummary: afterShort) == nil)

        // After both resets: NO stale balances remain observed; status degrades to .unobserved
        let afterBoth = PlanSummaryBuilder.buildSourceSummary(source: .antigravity, phase: phase, burnProjector: QuotaBurnProjector(), now: t0.addingTimeInterval(4000))
        #expect(afterBoth.activeWindows.isEmpty)
        #expect(afterBoth.status == .unobserved)
        #expect(afterBoth.menuBarText == nil)

        // Claude Code offline snapshot also excludes expired windows once now >= resetsAt
        let ccOfflineSnap = PlanQuotaSnapshot(
            fiveHour: PlanQuotaWindowInput(id: "cc_5h", displayName: "Claude · 5h", utilization: 65, resetsAt: resetShort, durationSeconds: QuotaPaceLogic.fiveHourWindowSeconds, durationTag: "5H"),
            isOfflineCached: true
        )
        let ccAfterShort = PlanSummaryBuilder.buildSourceSummary(
            source: .claudeCode,
            phase: .ready(snapshot: ccOfflineSnap, source: .offlineCache, updatedAt: t0, notice: .staleError(.networkFailure)),
            burnProjector: QuotaBurnProjector(),
            now: t0.addingTimeInterval(120)
        )
        #expect(ccAfterShort.activeWindows.isEmpty)
        #expect(ccAfterShort.status == .unobserved)
    }

    @Test("R3 P1-2: Confirmed logout isolates prior SWR while preserving negative presence cache, distinct from source disable and already-signed-out checks")
    func r3P12_confirmedLogoutPreservesNegativePresenceCacheAndDistinguishesDisable() {
        let t0 = Date(timeIntervalSince1970: 1_801_550_000)

        // 1. Transition classification: confirmed logout vs repeated check while already .noAccount
        let dummySnap = PlanQuotaSnapshot()
        #expect(QuotaStateReducer.isConfirmedLogoutTransition(phase: QuotaPhase<PlanQuotaSnapshot>.ready(snapshot: dummySnap, source: .live, updatedAt: t0, notice: .none), hasActiveFetch: false) == true)
        #expect(QuotaStateReducer.isConfirmedLogoutTransition(phase: QuotaPhase<PlanQuotaSnapshot>.loading, hasActiveFetch: false) == true)
        #expect(QuotaStateReducer.isConfirmedLogoutTransition(phase: QuotaPhase<PlanQuotaSnapshot>.failed(error: .unauthorized, retryAt: nil), hasActiveFetch: false) == true)
        #expect(QuotaStateReducer.isConfirmedLogoutTransition(phase: QuotaPhase<PlanQuotaSnapshot>.noAccount, hasActiveFetch: true) == true)
        #expect(QuotaStateReducer.isConfirmedLogoutTransition(phase: QuotaPhase<PlanQuotaSnapshot>.noAccount, hasActiveFetch: false) == false)

        // 2. Confirmed logout cancels stale queued SWR probe AND preserves negative cache for 60s
        var presence = TokenPresenceProbeState(ttl: 60)
        presence.recordResult(true, at: t0)
        #expect(presence.evaluate(now: t0.addingTimeInterval(65)) == .returnCachedAndRevalidate(true))
        let staleSwrGen = presence.generation

        let tLogout = t0.addingTimeInterval(66)
        presence.applyInvalidation(reason: .confirmedLogout, at: tLogout)
        // Stale SWR completion from prior epoch is rejected
        #expect(presence.recordRevalidatedResult(true, generation: staleSwrGen, at: tLogout.addingTimeInterval(1)) == false)
        // Subsequent panel opens within 60s hit negative cache directly (NO synchronous Keychain / Codex log rescan!)
        #expect(presence.evaluate(now: tLogout.addingTimeInterval(5)) == .returnCached(false))
        #expect(presence.evaluate(now: tLogout.addingTimeInterval(30)) == .returnCached(false))
        // After 60s TTL, asynchronously revalidates in background instead of blocking main thread
        #expect(presence.evaluate(now: tLogout.addingTimeInterval(65)) == .returnCachedAndRevalidate(false))

        // 3. Source disable wipes presence cache so re-enabling probes fresh
        let tDisable = tLogout.addingTimeInterval(70)
        presence.applyInvalidation(reason: .sourceDisabled, at: tDisable)
        #expect(presence.evaluate(now: tDisable.addingTimeInterval(1)) == .probeSynchronously)
    }

    @Test("R4 P0-2a: CLI log selection binds email and planTier to the same account without stitching across logs")
    func r4P02_cliLogAccountSelectionNeverMixesEmailAndTierAcrossLogs() {
        // 1. Newest log has Account A email only; older log has Account B email + Ultra tier -> MUST NOT return (A, Ultra)!
        let log1AOnly = AGYCLILogAccountRecord(email: "a@example.com", tier: nil)
        let log2BUltra = AGYCLILogAccountRecord(email: "b@example.com", tier: "Google AI Ultra")
        let pickedAB = AGYAuthResolutionLogic.selectCLILogAccount([log1AOnly, log2BUltra])
        #expect(pickedAB == AGYCLILogAccountRecord(email: "a@example.com", tier: nil))

        // 2. Older or newer log with unattributed tier (email == nil) MUST NOT attach to Account A!
        let logUnattributed = AGYCLILogAccountRecord(email: nil, tier: "Google AI Ultra")
        #expect(AGYAuthResolutionLogic.selectCLILogAccount([log1AOnly, logUnattributed]) == AGYCLILogAccountRecord(email: "a@example.com", tier: nil))
        #expect(AGYAuthResolutionLogic.selectCLILogAccount([logUnattributed, log1AOnly]) == AGYCLILogAccountRecord(email: "a@example.com", tier: nil))

        // 3. Matching-email older log fills missing tier safely
        let log2APro = AGYCLILogAccountRecord(email: "A@EXAMPLE.COM", tier: "Google AI Pro")
        #expect(AGYAuthResolutionLogic.selectCLILogAccount([log1AOnly, log2APro]) == AGYCLILogAccountRecord(email: "a@example.com", tier: "Google AI Pro"))

        // 4. Conflicting account in between stops tier backfill from older A log (account-switch boundary)
        let log3AOldUltra = AGYCLILogAccountRecord(email: "a@example.com", tier: "Google AI Ultra")
        #expect(AGYAuthResolutionLogic.selectCLILogAccount([log1AOnly, log2BUltra, log3AOldUltra]) == AGYCLILogAccountRecord(email: "a@example.com", tier: nil))

        // 5. Single log switching from Account B (Ultra) to Account A clears B's tier
        let singleLogSwitch = """
        time=2026-12-15T10:00:00Z level=INFO msg="authenticated" email=b@example.com
        time=2026-12-15T10:00:01Z level=INFO msg="LoadCodeAssist" currentTier=G1_ULTRA_TIER
        time=2026-12-15T11:00:00Z level=INFO msg="authenticated" email=a@example.com
        """
        let singleParsed = AGYQuotaParser.parseCLILogAccountInfo(singleLogSwitch)
        #expect(singleParsed.email == "a@example.com")
        #expect(singleParsed.tier == nil)
    }

    @Test("R4 P0-2b: CLI /usage supplement verifies actual run account ownership and ignores stale historical log A when CLI returns B or unverified")
    func r4P02_cliUsageSupplementVerifiesActualPayloadOwnershipIgnoringHistoricalLogs() {
        let now = Date(timeIntervalSince1970: 1_801_600_000)
        let isoFmt = ISO8601DateFormatter()
        let iso5h = isoFmt.string(from: now.addingTimeInterval(4 * 3600))
        let iso7d = isoFmt.string(from: now.addingTimeInterval(6 * 86_400))

        // Keychain live auth is Account A; historical CLI log also says Account A
        let authA = AGYAuthResolutionLogic.resolve(
            envToken: nil,
            keychainToken: "tok_A",
            keychainEmail: "a@example.com",
            keychainExpired: false,
            desktopToken: nil,
            desktopEmail: nil,
            oauthFileToken: nil
        )
        let historicalCLILog = AGYAuthResolutionLogic.selectCLILogAccount([
            AGYCLILogAccountRecord(email: "a@example.com", tier: "Google AI Pro")
        ])
        #expect(historicalCLILog.email == "a@example.com")

        // Live PA response for Account A has 5H only (missing weekly)
        let liveSummaryA = Data("""
        {
          "groups": [{
            "displayName": "Gemini Models",
            "buckets": [{
              "bucketId": "gemini-5h",
              "displayName": "Five Hour Limit Remaining",
              "window": "5h",
              "remainingFraction": 0.80,
              "resetTime": "\(iso5h)"
            }]
          }]
        }
        """.utf8)

        // 1. Current CLI /usage run actually belongs to Account B -> MUST SKIP merging B's weekly into A!
        let cliUsageAccountB = Data("""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "accountEmail": "b@example.com",
              "groups": [{
                "name": "Gemini Models",
                "buckets": [{
                  "id": "gemini-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 0.12,
                  "reset_time": "\(iso7d)"
                }]
              }]
            }
          }
        }
        """.utf8)
        let mergedWithB = AGYAuthResolutionLogic.mergeVerifiedCLISupplement(
            availableModelsData: nil,
            quotaSummaryData: liveSummaryA,
            auth: authA,
            cliUsageData: cliUsageAccountB
        )
        #expect(mergedWithB.map(\.id) == ["gemini"])
        #expect(!AGYQuotaParser.hasGeminiWeeklyBucket(mergedWithB))
        #expect(mergedWithB[0].remainingPercent == 80)

        // 2. Current CLI /usage run omits accountEmail (ownership unverifiable) -> MUST SKIP merging!
        let cliUsageUnverified = Data("""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [{
                "name": "Gemini Models",
                "buckets": [{
                  "id": "gemini-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 0.12,
                  "reset_time": "\(iso7d)"
                }]
              }]
            }
          }
        }
        """.utf8)
        let mergedWithUnverified = AGYAuthResolutionLogic.mergeVerifiedCLISupplement(
            availableModelsData: nil,
            quotaSummaryData: liveSummaryA,
            auth: authA,
            cliUsageData: cliUsageUnverified
        )
        #expect(mergedWithUnverified.map(\.id) == ["gemini"])
        #expect(!AGYQuotaParser.hasGeminiWeeklyBucket(mergedWithUnverified))

        // 3. Current CLI /usage run explicitly confirms Account A -> merges weekly supplement safely!
        let cliUsageAccountA = Data("""
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "account": { "email": "A@EXAMPLE.COM" },
              "groups": [{
                "name": "Gemini Models",
                "buckets": [{
                  "id": "gemini-weekly",
                  "name": "Weekly Limit Remaining",
                  "window": "weekly",
                  "remaining_fraction": 0.65,
                  "reset_time": "\(iso7d)"
                }]
              }]
            }
          }
        }
        """.utf8)
        let mergedWithA = AGYAuthResolutionLogic.mergeVerifiedCLISupplement(
            availableModelsData: nil,
            quotaSummaryData: liveSummaryA,
            auth: authA,
            cliUsageData: cliUsageAccountA
        )
        #expect(mergedWithA.map(\.id) == ["gemini", "gemini_weekly"])
        #expect(mergedWithA[0].remainingPercent == 80)
        #expect(mergedWithA[1].remainingPercent == 65)
    }

    // MARK: - Stage 3 Per-Source Yearly Cache, Projection Identity Gate & Wallpaper Isolation

    @Test("Stage 3 YearTimeIntervalCache: warm ALL -> Codex -> Claude re-projection (zero rescan), bounded <= 6 eviction & disabled-source purge")
    func stage3YearCacheWarmReprojectionEvictionAndPurge() {
        var selection = DataSourceSelectionState(enabledSources: [.antigravity, .codex, .claudeCode])
        #expect(selection.enabledSourcesMask == 7)
        #expect(selection.effectiveUsageSourcesMask == 7)

        let key2026 = YearTimeCacheKey(year: 2026, enabledSourcesMask: selection.enabledSourcesMask, timeZoneId: "UTC|0|0", archiveRemoteRev: 1)
        let entry2026 = YearTimeCachedYear(
            key: key2026,
            perSourceDays: [
                .antigravity: ["2026-06-15": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 37_800, model: "carbon")], totalSeconds: 1800)],
                .codex: ["2026-06-15": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_900, endSec: 38_700, model: "gpt_astra")], totalSeconds: 1800)],
                .claudeCode: ["2026-06-15": DayTimeUsage(intervals: [ActiveInterval(startSec: 43_200, endSec: 45_000, model: "claude_opus")], totalSeconds: 1800)],
            ],
            sourceAvailability: [.antigravity: .available, .codex: .available, .claudeCode: .available]
        )

        var cache = YearTimeIntervalCache(maxYears: 6)
        cache.store(entry2026, protectedYears: [2026])

        // Warm ALL -> Codex -> Claude -> AGY switching hits the EXACT same cache entry with ZERO rescans!
        var gate = YearTimeProjectionGate()
        for (filter, expectedSecs, expectedOverlap) in [
            (UsageSourceFilter.all, 4500, true),          // 45m union (AGY+Codex) + 30m disjoint (Claude) = 75m (4500s)
            (UsageSourceFilter.codex, 1800, false),       // 30m Codex only
            (UsageSourceFilter.claudeCode, 1800, false),  // 30m Claude only
            (UsageSourceFilter.antigravity, 1800, false), // 30m AGY only
            (UsageSourceFilter.all, 4500, true),
        ] {
            _ = DataSourceSelectionMachine.reduce(&selection, event: .selectUsageFilter(filter))
            let hit = cache.entry(for: key2026)
            #expect(hit != nil)
            let identity = YearTimeProjectionIdentity(
                year: 2026,
                effectiveSourcesMask: selection.effectiveUsageSourcesMask,
                timeZoneId: "UTC|0|0",
                archiveRemoteRev: 1,
                consumer: .foreground
            )
            // Warm cache hit -> gate returns nil (ZERO disk rescan!)
            #expect(gate.beginLoad(identity: identity, cacheKey: key2026, force: false, hasCachedValue: true) == nil)
            let proj = YearTimeIntervalCache.project(entry: hit!, effectiveSources: selection.effectiveUsageSources, consumer: .foreground)
            #expect(proj.identity == identity)
            #expect(proj.days["2026-06-15"] == expectedSecs)
            #expect(proj.hasMergedOverlaps == expectedOverlap)
            #expect(proj.isComplete)
        }

        // Wallpaper isolation: while foreground is pinned to .codex (1800s), Wallpaper projects ALL enabled sources (4500s)
        _ = DataSourceSelectionMachine.reduce(&selection, event: .selectUsageFilter(.codex))
        let fgProj = YearTimeIntervalCache.project(entry: entry2026, effectiveSources: selection.effectiveUsageSources, consumer: .foreground)
        let wpProj = YearTimeIntervalCache.project(entry: entry2026, effectiveSources: selection.enabledSources, consumer: .wallpaper)
        #expect(fgProj.identity.consumer == .foreground)
        #expect(fgProj.days["2026-06-15"] == 1800)
        #expect(wpProj.identity.consumer == .wallpaper)
        #expect(wpProj.identity.effectiveSourcesMask == selection.enabledSourcesMask)
        #expect(wpProj.days["2026-06-15"] == 4500)
        #expect(selection.usageFilter == .codex) // Foreground filter untouched!

        // Bounded capacity <= 6 preserves protected years while evicting oldest unprotected years
        for y in 2019...2025 {
            let k = YearTimeCacheKey(year: y, enabledSourcesMask: 7, timeZoneId: "UTC|0|0", archiveRemoteRev: 1)
            cache.store(YearTimeCachedYear(key: k, perSourceDays: [:], sourceAvailability: [.antigravity: .available]), protectedYears: [2026, 2020])
        }
        #expect(cache.entriesByYear.count == 6)
        #expect(cache.entriesByYear[2026] != nil)
        #expect(cache.entriesByYear[2020] != nil)
        #expect(cache.entriesByYear[2019] == nil) // evicted!

        // Disabling a source immediately purges cached entries with old enabledSourcesMask / disabled sources
        _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(.codex, false))
        cache.purgeDisabledSources(enabledSources: selection.enabledSources)
        #expect(cache.entriesByYear.isEmpty)
    }

    @Test("Stage 3 YearTimeProjectionGate: mid-scan filter coalescing, stale callback rejection & honest partial/failed source availability")
    func stage3YearGateCoalescingStaleRejectionAndPartialAvailability() {
        var gate = YearTimeProjectionGate()
        let keyAll = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1)
        let idAll = YearTimeProjectionIdentity(year: 2026, effectiveSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1, consumer: .foreground)
        let idCodex = YearTimeProjectionIdentity(year: 2026, effectiveSourcesMask: 2, timeZoneId: "UTC|0|0", archiveRemoteRev: 1, consumer: .foreground)

        // 1. Cold start for 2026 ALL -> gen 1
        let g1 = gate.beginLoad(identity: idAll, cacheKey: keyAll, force: false, hasCachedValue: false)
        #expect(g1 == 1)

        // 2. Switching ALL -> Codex mid-scan for SAME cacheKey coalesces (nil, zero duplicate scan) and updates activeIdentity!
        let gCoalesced = gate.beginLoad(identity: idCodex, cacheKey: keyAll, force: false, hasCachedValue: false)
        #expect(gCoalesced == nil)
        #expect(gate.activeIdentity == idCodex)
        #expect(gate.isCurrent(generation: 1, cacheKey: keyAll, currentCacheKey: keyAll))

        // 3. Disabling source or bumping archiveRemoteRev or changing timezone rejects stale gen 1 callback!
        let keyAfterRev = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 2)
        let keyAfterTZ = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "Asia/Shanghai|28800|0", archiveRemoteRev: 1)
        let keyAfterDisable = YearTimeCacheKey(year: 2026, enabledSourcesMask: 1, timeZoneId: "UTC|0|0", archiveRemoteRev: 1)
        #expect(!gate.isCurrent(generation: 1, cacheKey: keyAll, currentCacheKey: keyAfterRev))
        #expect(!gate.isCurrent(generation: 1, cacheKey: keyAll, currentCacheKey: keyAfterTZ))
        #expect(!gate.isCurrent(generation: 1, cacheKey: keyAll, currentCacheKey: keyAfterDisable))

        // Switching to a cached year cancels active in-flight load & bumps generation
        let key2025 = YearTimeCacheKey(year: 2025, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1)
        let id2025 = YearTimeProjectionIdentity(year: 2025, effectiveSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1, consumer: .foreground)
        #expect(gate.beginLoad(identity: id2025, cacheKey: key2025, force: false, hasCachedValue: true) == nil)
        #expect(gate.activeIdentity == nil)
        #expect(!gate.isCurrent(generation: 1, cacheKey: keyAll, currentCacheKey: keyAll))

        // 4. Honest failure / partial availability: AGY success NEVER proves Codex succeeded!
        let partialEntry = YearTimeCachedYear(
            key: keyAll,
            perSourceDays: [
                .antigravity: ["2026-04-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 1800)], totalSeconds: 1800)],
                .codex: [:],
            ],
            sourceAvailability: [.antigravity: .available, .codex: .failed]
        )
        let codexOnlyProj = YearTimeIntervalCache.project(entry: partialEntry, effectiveSources: [.codex], consumer: .foreground)
        #expect(codexOnlyProj.isAllFailed == true)
        #expect(codexOnlyProj.isComplete == false)
        #expect(codexOnlyProj.missingSources == [.codex])
        #expect(codexOnlyProj.availableSources.isEmpty)

        let allPartialProj = YearTimeIntervalCache.project(entry: partialEntry, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        #expect(allPartialProj.isAllFailed == false)
        #expect(allPartialProj.isComplete == false)
        #expect(allPartialProj.availableSources == [.antigravity])
        #expect(allPartialProj.missingSources == [.codex])
        #expect(allPartialProj.days["2026-04-01"] == 1800)

        // 5. Honest empty success (Codex succeeded with 0 files -> isComplete == true, isAllFailed == false, days == [:])
        let emptySuccessEntry = YearTimeCachedYear(
            key: keyAll,
            perSourceDays: [.antigravity: [:], .codex: [:]],
            sourceAvailability: [.antigravity: .available, .codex: .available]
        )
        let emptyCodexProj = YearTimeIntervalCache.project(entry: emptySuccessEntry, effectiveSources: [.codex], consumer: .foreground)
        #expect(emptyCodexProj.isComplete == true)
        #expect(emptyCodexProj.isAllFailed == false)
        #expect(emptyCodexProj.days.isEmpty)
    }

    @Test("Stage 3 P0-01/P0-02/P0-03/P0-04/P0-08: MonthProjectionIdentity, ScanCalendarIdentity rollover, YearTimeConsumerCoordinator & SpecimenExportCoordinator")
    func stage3IdentitiesRolloverMultiConsumerCoordinatorAndSpecimenLifecycle() {
        // 1. P0-01: MonthProjectionIdentity strictly rejects mismatches on filter, effectiveSources, excluded devices, timezone, and revisions
        let baseCal = ScanCalendarIdentity(
            localDayKey: "2026-12-15",
            weekStartDayKey: "2026-12-14",
            weekEndDayKey: "2026-12-20",
            year: 2026,
            month: 12,
            timeZoneId: "UTC|0|0"
        )
        let baseId = MonthProjectionIdentity(
            year: 2026,
            month: 12,
            effectiveSources: [.antigravity, .codex],
            enabledSources: [.antigravity, .codex],
            syncEnabled: true,
            excludedDeviceIds: [],
            deviceScopeRevision: 1,
            timeZoneId: "UTC|0|0",
            dataRevision: 1,
            calendarIdentity: baseCal
        )
        #expect(baseId.isScopeCompatible(with: baseId))
        let afterDisable = MonthProjectionIdentity(
            year: 2026, month: 12,
            effectiveSources: [.antigravity], enabledSources: [.antigravity],
            syncEnabled: true, excludedDeviceIds: [],
            deviceScopeRevision: 1, timeZoneId: "UTC|0|0", dataRevision: 1, calendarIdentity: baseCal
        )
        #expect(!baseId.isScopeCompatible(with: afterDisable))
        let afterTz = MonthProjectionIdentity(
            year: 2026, month: 12,
            effectiveSources: [.antigravity, .codex], enabledSources: [.antigravity, .codex],
            syncEnabled: true, excludedDeviceIds: [],
            deviceScopeRevision: 1, timeZoneId: "Asia/Shanghai|28800|0", dataRevision: 1, calendarIdentity: baseCal
        )
        #expect(!baseId.isScopeCompatible(with: afterTz))

        // 2. P0-02: ScanCalendarIdentity across midnight, Monday, June 30 -> July 1, Dec 31 -> Jan 1, and timezone shift
        let utc = TimeZone(secondsFromGMT: 0)!
        let shanghai = TimeZone(identifier: "Asia/Shanghai")!
        // 2026-06-30 23:30:00 UTC == 2026-07-01 07:30:00 Asia/Shanghai
        let jun30LateUTC = Date(timeIntervalSince1970: 1_782_862_200) // 2026-06-30T23:30:00Z
        let calUTC = ScanCalendarIdentity.make(now: jun30LateUTC, timeZone: utc)
        let calCN = ScanCalendarIdentity.make(now: jun30LateUTC, timeZone: shanghai)
        #expect(calUTC.localDayKey == "2026-06-30")
        #expect(calUTC.month == 6)
        #expect(calUTC.weekStartDayKey == "2026-06-29")
        #expect(calUTC.weekEndDayKey == "2026-07-05")
        #expect(calCN.localDayKey == "2026-07-01")
        #expect(calCN.month == 7)
        #expect(calCN != calUTC)
        let calAfterMidnight = ScanCalendarIdentity.make(now: jun30LateUTC.addingTimeInterval(3600), timeZone: utc)
        #expect(calAfterMidnight.localDayKey == "2026-07-01")
        #expect(calAfterMidnight.month == 7)
        // Dec 31 23:30 UTC -> Jan 1 00:30 UTC
        let dec31LateUTC = Date(timeIntervalSince1970: 1_798_759_800) // 2026-12-31T23:30:00Z
        let calDec31 = ScanCalendarIdentity.make(now: dec31LateUTC, timeZone: utc)
        let calJan01 = ScanCalendarIdentity.make(now: dec31LateUTC.addingTimeInterval(3600), timeZone: utc)
        #expect(calDec31.year == 2026 && calDec31.localDayKey == "2026-12-31")
        #expect(calJan01.year == 2027 && calJan01.localDayKey == "2027-01-01")

        // 3. P0-03: Per-year revision isolation & hotPatchLocalDays keeps unrelated years warm
        var rev = YearTimeRevisionTracker()
        #expect(rev.yearDataRevision(for: 2025) == 0)
        #expect(rev.yearDataRevision(for: 2026) == 0)
        rev.bumpYear(2026)
        #expect(rev.yearDataRevision(for: 2026) == 1)
        #expect(rev.yearDataRevision(for: 2025) == 0)

        var cache = YearTimeIntervalCache(maxYears: 6)
        let k2025 = YearTimeCacheKey(year: 2025, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", yearDataRev: 0, deviceScopeRev: 0)
        let k2026v0 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", yearDataRev: 0, deviceScopeRev: 0)
        let k2026v1 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", yearDataRev: 1, deviceScopeRev: 0)
        cache.store(YearTimeCachedYear(key: k2025, perSourceDays: [.antigravity: ["2025-05-01": DayTimeUsage(intervals: [], totalSeconds: 1800)]], sourceAvailability: [.antigravity: .available, .codex: .available]))
        cache.store(YearTimeCachedYear(key: k2026v0, perSourceDays: [.antigravity: ["2026-06-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 1800)], totalSeconds: 1800)]], sourceAvailability: [.antigravity: .available, .codex: .available]))
        let patched = cache.hotPatchLocalDays(
            year: 2026,
            expectedPreviousKey: k2026v0,
            newKey: k2026v1,
            updatedLocalDaysBySource: [.codex: ["2026-06-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 900, endSec: 2700)], totalSeconds: 1800)]]
        )
        #expect(patched != nil)
        #expect(cache.entry(for: k2025) != nil) // 2025 untouched!
        #expect(cache.entry(for: k2026v1) != nil)
        let projPatched = YearTimeIntervalCache.project(entry: cache.entry(for: k2026v1)!, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        #expect(projPatched.days["2026-06-01"] == 2700)

        // 4. P0-03/P0-08: YearTimeConsumerCoordinator coalesces Wallpaper + Specimen onto ONE 2026 flight while Foreground views 2025,
        // and centralized invalidation auto-reissues ONE fresh coalesced flight (never stuck in .loading!)
        var coord = YearTimeConsumerCoordinator()
        let dFg2025 = coord.request(consumer: .foreground, year: 2025, key: k2025, scanAuthEpoch: 1, force: false, hasUsableCache: false)
        guard case .startFlight(let f2025, _, _, _) = dFg2025 else { Issue.record("Expected foreground 2025 flight"); return }

        let dWp2026 = coord.request(consumer: .wallpaper, year: 2026, key: k2026v0, scanAuthEpoch: 1, force: false, hasUsableCache: false)
        guard case .startFlight(let f2026Old, _, _, _) = dWp2026 else { Issue.record("Expected wallpaper 2026 flight"); return }

        let dSpec2026 = coord.request(consumer: .specimen, year: 2026, key: k2026v0, scanAuthEpoch: 1, force: false, hasUsableCache: false)
        guard case .joinedInFlight(let joinedId, _, _) = dSpec2026 else { Issue.record("Expected specimen to coalesce onto wallpaper 2026 flight"); return }
        #expect(joinedId == f2026Old)
        #expect(coord.wait(for: .foreground)?.year == 2025) // Foreground completely isolated!

        // Mid-flight revision bump on 2026 only -> cancels f2026Old, issues ONE new flight shared by Wallpaper + Specimen, leaves f2025 untouched!
        let actions = coord.reconcileAfterInvalidation(
            affectedYears: [2026],
            scanAuthEpoch: 1,
            resolveCurrentKey: { $0 == 2026 ? k2026v1 : k2025 },
            canServeFromCache: { _, _, _ in false }
        )
        #expect(actions.contains(.cancelFlight(flightId: f2026Old)))
        let startedFlights = actions.compactMap { action -> (UInt64, YearTimeCacheKey, Set<YearTimeConsumer>)? in
            if case .startFlight(let fid, let key, let waits) = action {
                return (fid, key, Set(waits.map(\.consumer)))
            }
            return nil
        }
        #expect(startedFlights.count == 1)
        #expect(startedFlights[0].1 == k2026v1)
        #expect(startedFlights[0].2 == [.wallpaper, .specimen])
        #expect(coord.flightsById[f2025] != nil)

        // Late out-of-order completion of f2026Old MUST be rejected without cancelling the fresh 2026 flight!
        let staleDec = coord.completeFlight(
            flightId: f2026Old,
            key: k2026v0,
            scanAuthEpoch: 1,
            currentAuthEpoch: 1,
            resolveCurrentKey: { $0 == 2026 ? k2026v1 : k2025 }
        )
        #expect(staleDec.isAuthorizedForCommit == false)
        #expect(staleDec.staleFlight == true)
        #expect(coord.isWaiting(.wallpaper) && coord.isWaiting(.specimen))

        // Fresh flight completes and delivers to BOTH Wallpaper & Specimen!
        let freshDec = coord.completeFlight(
            flightId: startedFlights[0].0,
            key: k2026v1,
            scanAuthEpoch: 1,
            currentAuthEpoch: 1,
            resolveCurrentKey: { $0 == 2026 ? k2026v1 : k2025 }
        )
        #expect(freshDec.isAuthorizedForCommit == true)
        #expect(Set(freshDec.deliverWaits.map(\.consumer)) == [.wallpaper, .specimen])

        // 5. P0-08/P1-09: SpecimenExportCoordinator strict request pinning & cancel never becomes .pinned
        var specCoord = SpecimenExportCoordinator<String>()
        let reqA = SpecimenRequestKey(
            year: 2026, month: 12, usageFilter: .all,
            effectiveSources: [.antigravity, .codex], enabledSources: [.antigravity, .codex],
            timeZoneId: "UTC|0|0", syncEnabled: false, excludedDeviceIds: [],
            monthDataRevision: 1, yearDataRevision: 1, deviceScopeRevision: 0, calendarDayKey: "2026-12-15"
        )
        let reqB = SpecimenRequestKey(
            year: 2026, month: 12, usageFilter: .all,
            effectiveSources: [.antigravity, .codex], enabledSources: [.antigravity, .codex],
            timeZoneId: "UTC|0|0", syncEnabled: false, excludedDeviceIds: [],
            monthDataRevision: 2, yearDataRevision: 1, deviceScopeRevision: 0, calendarDayKey: "2026-12-15"
        )
        let g1 = specCoord.begin(request: reqA)
        #expect(specCoord.state.isAwaiting)
        let wrongPin = specCoord.pinIfMatching(request: reqB, generation: g1, snapshot: "wrong-rev")
        #expect(!wrongPin)
        let goodPin = specCoord.pinIfMatching(request: reqA, generation: g1, snapshot: "snap-A")
        #expect(goodPin)
        #expect(specCoord.state.pinnedSnapshot == "snap-A")
        // Already pinned -> cannot overwrite with another pin!
        let overwritePin = specCoord.pinIfMatching(request: reqA, generation: g1, snapshot: "overwrite")
        #expect(!overwritePin)
        // Appearance-only transform keeps pinned scope intact
        let transformed = specCoord.transformPinned { $0 + "-dark" }
        #expect(transformed)
        #expect(specCoord.state.pinnedSnapshot == "snap-A-dark")
        // Cancel transitions cleanly to .idle (NEVER .pinned) and rejects late completions
        let g2 = specCoord.begin(request: reqB)
        specCoord.cancel()
        #expect(specCoord.state == .idle)
        let latePin = specCoord.pinIfMatching(request: reqB, generation: g2, snapshot: "late-after-cancel")
        #expect(!latePin)
        #expect(specCoord.state == .idle)
    }

    @Test("Stage 3 R2 M1/M2/M5/S3: Generation-stamped RefreshQueueState, coverage-aware hotPatchLocalDaysInRange, SpecimenRequestKey revision updates & Wallpaper year rollover remap")
    func stage3R2RefreshQueueGenHotPatchRangeSpecimenRevAndWallpaperRollover() throws {
        // 1. M1: Generation-stamped RefreshQueueState never deadlocks after pre-execution cancel & drops stale callbacks
        var q = RefreshQueueState()
        let r1 = q.beginRequest(force: true)
        #expect(r1.shouldStartNow && r1.effectiveForce && q.isInFlight && q.isCurrent(generation: r1.generation))
        // Pre-execution cancel (e.g. disabling Codex before scannerQueue runs r1) resets active flight cleanly
        let afterCancel = q.cancelInFlight(requeueFollowUp: false, force: false)
        #expect(afterCancel == nil && !q.isInFlight && !q.isCurrent(generation: r1.generation))
        // Next request launches immediately (ZERO deadlock!)
        let r2 = q.beginRequest(force: false)
        #expect(r2.shouldStartNow && r2.generation > r1.generation && q.isInFlight)
        // Late callback from cancelled r1 MUST be ignored without clearing r2!
        #expect(q.completeAction(generation: r1.generation) == .ignored)
        #expect(q.isInFlight && q.isCurrent(generation: r2.generation))
        // Queuing follow-up during r2 runs r3 when r2 finishes
        let queued = q.beginRequest(force: true)
        #expect(!queued.shouldStartNow && q.hasPendingFollowUp)
        guard case .runFollowUp(let f3, let g3) = q.completeAction(generation: r2.generation) else {
            Issue.record("Expected follow-up after r2 completion"); return
        }
        #expect(f3 == true && g3 > r2.generation && q.isCurrent(generation: g3))
        #expect(q.completeAction(generation: g3) == .idle)
        #expect(!q.isInFlight)

        // 2. M2: Coverage-aware hotPatchLocalDaysInRange handles shrink, shift, deletion, outside-range preservation, and failed-source rejection
        var cache = YearTimeIntervalCache(maxYears: 6)
        let k0 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", yearDataRev: 0, deviceScopeRev: 0)
        let k1 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", yearDataRev: 1, deviceScopeRev: 0)
        let k2 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", yearDataRev: 2, deviceScopeRev: 0)
        cache.store(YearTimeCachedYear(
            key: k0,
            perSourceDays: [
                .antigravity: [
                    "2026-01-15": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 1800)], totalSeconds: 1800), // outside Dec range
                    "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800)], totalSeconds: 1800), // will shift
                    "2026-12-02": DayTimeUsage(intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 10 * 3600)], totalSeconds: 3600), // will shrink
                    "2026-12-03": DayTimeUsage(intervals: [ActiveInterval(startSec: 12 * 3600, endSec: 12 * 3600 + 1800)], totalSeconds: 1800), // will be deleted
                ],
                .codex: [:],
            ],
            sourceAvailability: [.antigravity: .available, .codex: .available]
        ))
        let patched1 = cache.hotPatchLocalDaysInRange(
            year: 2026,
            expectedPreviousKey: k0,
            newKey: k1,
            source: .antigravity,
            coveredStartDayKey: "2026-12-01",
            coveredEndDayKey: "2026-12-31",
            scanStatus: .complete,
            authoritativeDaysInRange: [
                "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 11 * 3600, endSec: 11 * 3600 + 1800)], totalSeconds: 1800),
                "2026-12-02": DayTimeUsage(intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 9 * 3600 + 1800)], totalSeconds: 1800),
            ]
        )
        #expect(patched1 != nil)
        let proj1 = YearTimeIntervalCache.project(entry: patched1!, effectiveSources: [.antigravity], consumer: .foreground)
        #expect(proj1.days["2026-01-15"] == 1800) // outside range preserved
        #expect(proj1.days["2026-12-01"] == 1800) // shifted cleanly (NEVER 3600s!)
        #expect(proj1.days["2026-12-02"] == 1800) // shrunk cleanly
        #expect(proj1.days["2026-12-03"] == nil)  // deleted cleanly!

        // Failed cached source MUST return nil on range hot-patch (forcing a full-year rescan instead of keeping .failed!)
        cache.store(YearTimeCachedYear(
            key: k1,
            perSourceDays: [.antigravity: [:], .codex: [:]],
            sourceAvailability: [.antigravity: .available, .codex: .failed]
        ))
        let failedRecover = cache.hotPatchLocalDaysInRange(
            year: 2026,
            expectedPreviousKey: k1,
            newKey: k2,
            source: .codex,
            coveredStartDayKey: "2026-12-01",
            coveredEndDayKey: "2026-12-31",
            scanStatus: .complete,
            authoritativeDaysInRange: [
                "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 1800)], totalSeconds: 1800)
            ]
        )
        #expect(failedRecover == nil)

        // 3. M5: MonthlySnapshot legacy decode + SpecimenRequestKey calendarDayKey & withUpdatedRevisions
        let legacySnapJSON = """
        {"year":2026,"month":12,"data":{"cost":5,"models":[],"totalMessages":1,"totalTokens":100},"lastUpdated":1797292800}
        """
        let legacySnap = try JSONDecoder().decode(MonthlySnapshot.self, from: Data(legacySnapJSON.utf8))
        #expect(legacySnap.timeZoneId == nil && legacySnap.snapshotDayKey == nil && legacySnap.scanCompleted == nil)
        let specKey = SpecimenRequestKey(
            year: 2026, month: 12, usageFilter: .all,
            effectiveSources: [.antigravity], enabledSources: [.antigravity],
            timeZoneId: "UTC|0|0", syncEnabled: false, excludedDeviceIds: [],
            monthDataRevision: 1, yearDataRevision: 1, deviceScopeRevision: 0, calendarDayKey: "2026-12-15"
        )
        let nextDayKey = SpecimenRequestKey(
            year: 2026, month: 12, usageFilter: .all,
            effectiveSources: [.antigravity], enabledSources: [.antigravity],
            timeZoneId: "UTC|0|0", syncEnabled: false, excludedDeviceIds: [],
            monthDataRevision: 1, yearDataRevision: 1, deviceScopeRevision: 0, calendarDayKey: "2026-12-16"
        )
        #expect(!specKey.matchesUserScope(nextDayKey))
        let updatedDataOnly = specKey.withUpdatedRevisions(monthDataRevision: 3, yearDataRevision: 4)
        #expect(updatedDataOnly.matchesUserScope(specKey) && updatedDataOnly.monthDataRevision == 3 && updatedDataOnly.yearDataRevision == 4)
        let updatedDevScope = specKey.withUpdatedRevisions(monthDataRevision: 3, yearDataRevision: 4, deviceScopeRevision: 2)
        #expect(!updatedDevScope.matchesUserScope(specKey) && updatedDevScope.deviceScopeRevision == 2)

        // 4. S3: YearTimeConsumerCoordinator remaps .wallpaper across Dec 31 -> Jan 1 year rollover
        var coord = YearTimeConsumerCoordinator()
        let k2025 = YearTimeCacheKey(year: 2025, enabledSourcesMask: 1, timeZoneId: "UTC|0|0", yearDataRev: 0, deviceScopeRev: 0)
        let k2026 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 1, timeZoneId: "UTC|0|0", yearDataRev: 0, deviceScopeRev: 0)
        let k2027 = YearTimeCacheKey(year: 2027, enabledSourcesMask: 1, timeZoneId: "UTC|0|0", yearDataRev: 0, deviceScopeRev: 0)
        guard case .startFlight(let fgFlight, _, _, _) = coord.request(consumer: .foreground, year: 2025, key: k2025, scanAuthEpoch: 1, force: false, hasUsableCache: false),
              case .startFlight(let wp2026Flight, _, _, _) = coord.request(consumer: .wallpaper, year: 2026, key: k2026, scanAuthEpoch: 1, force: false, hasUsableCache: false) else {
            Issue.record("Expected initial flights"); return
        }
        let rolloverActions = coord.reconcileAfterInvalidation(
            affectedYears: [2026, 2027],
            scanAuthEpoch: 1,
            resolveCurrentKey: { $0 == 2027 ? k2027 : ($0 == 2026 ? k2026 : k2025) },
            canServeFromCache: { _, _, _ in false },
            remapConsumerYear: { consumer, year in consumer == .wallpaper ? 2027 : year }
        )
        #expect(rolloverActions.contains(.cancelFlight(flightId: wp2026Flight)))
        #expect(coord.flightsById[fgFlight] != nil)
        #expect(coord.wait(for: .wallpaper)?.year == 2027)
        let started2027 = rolloverActions.compactMap { action -> YearTimeCacheKey? in
            if case .startFlight(_, let key, let waits) = action, waits.contains(where: { $0.consumer == .wallpaper && $0.year == 2027 }) {
                return key
            }
            return nil
        }
        #expect(started2027 == [k2027])
    }

    @Test("Stage 3 R3 P0-03/06/08 & P1-04: Per-source year estimatedDayKeys, partial downgrade with unchanged seconds, batch metadata & MonthlySnapshot coverage")
    func stage3R3YearEstimatedKeysPartialDowngradeBatchMetadataAndSnapshotCoverage() throws {
        // 1. P1-04: Explicit same-TZ perSourceEstimatedDayKeys & remoteEstimatedDayKeysBySource survive cache & filter projection!
        var cache = YearTimeIntervalCache(maxYears: 6)
        let k0 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "Asia/Shanghai|28800|0", yearDataRev: 0, deviceScopeRev: 0)
        let exactLookingDay = DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 37_800, model: "carbon")], totalSeconds: 1800)
        cache.store(YearTimeCachedYear(
            key: k0,
            perSourceDays: [
                .antigravity: ["2026-12-05": exactLookingDay],
                .codex: ["2026-12-06": exactLookingDay],
            ],
            sourceAvailability: [.antigravity: .available, .codex: .available],
            remoteDaysBySource: [.codex: [["2026-12-07": exactLookingDay]]],
            remoteDeviceIdsBySource: [.codex: ["peer-b"]],
            perSourceEstimatedDayKeys: [.antigravity: ["2026-12-05"]],
            remoteEstimatedDayKeysBySource: [.codex: ["2026-12-07"]]
        ))
        let entry0 = try #require(cache.entry(for: k0))
        let projAll = YearTimeIntervalCache.project(entry: entry0, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        let projAgy = YearTimeIntervalCache.project(entry: entry0, effectiveSources: [.antigravity], consumer: .foreground)
        let projCdx = YearTimeIntervalCache.project(entry: entry0, effectiveSources: [.codex], consumer: .foreground)
        #expect(projAll.estimatedDayKeys == ["2026-12-05", "2026-12-07"])
        #expect(projAll.hasEstimatedDuration == true)
        #expect(projAgy.estimatedDayKeys == ["2026-12-05"])
        #expect(projCdx.estimatedDayKeys == ["2026-12-07"])

        // 2. P0-03: Partial hot-patch with UNCHANGED seconds downgrades .available -> .partial (Wallpaper rejects!) & .failed returns nil!
        let k1 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "Asia/Shanghai|28800|0", yearDataRev: 1, deviceScopeRev: 0)
        let downgraded = cache.hotPatchLocalDaysInRange(
            year: 2026,
            expectedPreviousKey: k0,
            newKey: k1,
            source: .antigravity,
            coveredStartDayKey: "2026-12-01",
            coveredEndDayKey: "2026-12-15",
            scanStatus: .partial,
            authoritativeDaysInRange: ["2026-12-05": exactLookingDay],
            authoritativeEstimatedDayKeysInRange: ["2026-12-05"]
        )
        #expect(downgraded != nil)
        #expect(downgraded?.sourceAvailability[.antigravity] == .partial)
        #expect(downgraded?.hasAllRequestedSources([.antigravity, .codex]) == false)
        let projAfterPartial = YearTimeIntervalCache.project(entry: downgraded!, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        #expect(projAfterPartial.isComplete == false)
        #expect(projAfterPartial.estimatedDayKeys.contains("2026-12-05"))

        let k2 = YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "Asia/Shanghai|28800|0", yearDataRev: 2, deviceScopeRev: 0)
        let failedPatch = cache.hotPatchLocalDaysInRange(
            year: 2026,
            expectedPreviousKey: k1,
            newKey: k2,
            source: .codex,
            coveredStartDayKey: "2026-12-01",
            coveredEndDayKey: "2026-12-15",
            scanStatus: .failed,
            authoritativeDaysInRange: [:]
        )
        #expect(failedPatch == nil)

        // 3. P0-08: MonthlySnapshot backwards-compatible legacy decode + new coverage fields round-trip!
        let legacyJSON = """
        {"year":2026,"month":12,"data":{"cost":10,"models":[],"totalMessages":1,"totalTokens":100},"lastUpdated":1797292800}
        """
        let legacySnap = try JSONDecoder().decode(MonthlySnapshot.self, from: Data(legacyJSON.utf8))
        #expect(legacySnap.weekHasDroppedWorkspaceRows == nil)
        #expect(legacySnap.localWorkspaceEvidenceComplete == nil)

        var newSnap = MonthlySnapshot(
            year: 2026, month: 12,
            data: PeriodUsage(cost: 21.0, models: [], totalMessages: 7, totalTokens: 21_000),
            lastUpdated: Date(timeIntervalSince1970: 1_797_292_800),
            weekHasDroppedWorkspaceRows: true,
            localWorkspaceEvidenceComplete: false
        )
        newSnap.weekComplete = true
        let decodedNew = try JSONDecoder().decode(MonthlySnapshot.self, from: JSONEncoder().encode(newSnap))
        #expect(decodedNew.weekHasDroppedWorkspaceRows == true)
        #expect(decodedNew.localWorkspaceEvidenceComplete == false)

        // 4. P0-06: IdentifiedCurrentMonthResult preserves batchCoveredSources / batchTerminalSources / batchScanAuthEpoch / batchDataRevision!
        let id = MonthProjectionIdentity(
            year: 2026, month: 12,
            effectiveSources: [.antigravity, .codex], enabledSources: [.antigravity, .codex],
            syncEnabled: false, excludedDeviceIds: [], deviceScopeRevision: 1,
            timeZoneId: "UTC|0|0", dataRevision: 5, calendarIdentity: nil
        )
        let res = IdentifiedCurrentMonthResult(
            identity: id,
            bundle: CurrentMonthBundle(
                today: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                week: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                month: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
                dailyBreakdown: nil, time: nil
            ),
            attributions: [:],
            completenessByScope: [.month: .partial],
            isPinnableCompletedBatch: false,
            batchCoveredSources: [.antigravity],
            batchTerminalSources: [.antigravity],
            batchScanAuthEpoch: 1,
            batchDataRevision: 2
        )
        #expect(res.batchCoveredSources == [.antigravity])
        #expect(res.batchTerminalSources == [.antigravity])
        #expect(res.batchScanAuthEpoch == 1)
        #expect(res.batchDataRevision == 2)
    }
}
