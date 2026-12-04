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
        #expect(usage?.hasFiveHour == true)
        #expect(usage?.fiveHour.label == "Codex · 5h")
        #expect(usage?.fiveHour.utilization == 35.5)
        #expect(usage?.fiveHour.remainingPercent == 64.5)
        #expect(usage?.fiveHour.resetsAtEpoch == Double(reset5h))
        #expect(usage?.planTier == "ChatGPT Plus")
        #expect(usage?.accountEmail == "dev@example.com")
        #expect(usage?.promptCredits == 250)

        let weekly = usage?.scopedLimits.first { $0.id == "codex_weekly" }
        #expect(weekly != nil)
        #expect(weekly?.displayName == "Codex")
        #expect(weekly?.usedPercent == 42.0)
        #expect(weekly?.isWeekly == true)
        #expect(weekly?.resetsAtEpoch == Double(reset7d))

        let prem = usage?.scopedLimits.first { $0.id == "premium" }
        #expect(prem != nil)
        #expect(prem?.displayName == "Premium")
        #expect(prem?.usedPercent == 18.0)
        #expect(prem?.isWeekly == true)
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
        #expect(usage?.hasFiveHour == false)
        #expect(usage?.fiveHour.label == nil)
        #expect(usage?.fiveHour.utilization == 0)
        #expect(usage?.planTier == "ChatGPT Pro")
        #expect(usage?.promptCredits == nil)
        #expect(usage?.scopedLimits.count == 1)
        #expect(usage?.scopedLimits.first?.id == "codex_weekly")
        #expect(usage?.scopedLimits.first?.displayName == "Codex")
        #expect(usage?.scopedLimits.first?.usedPercent == 27.0)
    }

    @Test("CodexQuotaParser — expired resets_at <= now resets used_percent to 0 (100% left) and clears resets_at")
    func codexWindowResetGuard() {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let past5h = Int(now.timeIntervalSince1970 - 60)
        let exactNow7d = Int(now.timeIntervalSince1970)
        let jsonl = """
        {"timestamp":"2026-06-01T09:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":92.0,"window_minutes":300,"resets_at":\(past5h)},"secondary":{"used_percent":88.0,"window_minutes":10080,"resets_at":\(exactNow7d)}}}}
        """

        let limits = CodexQuotaParser.extractLatestRateLimits(fromJSONLChunk: Data(jsonl.utf8))
        let usage = CodexQuotaParser.buildCodexQuotaUsage(rateLimits: limits, now: now)
        #expect(usage?.hasFiveHour == true)
        #expect(usage?.fiveHour.utilization == 0.0)
        #expect(usage?.fiveHour.remainingPercent == 100.0)
        #expect(usage?.fiveHour.resetsAtEpoch == nil)

        let weekly = usage?.scopedLimits.first { $0.id == "codex_weekly" }
        #expect(weekly?.usedPercent == 0.0)
        #expect(weekly?.remainingPercent == 100.0)
        #expect(weekly?.resetsAtEpoch == nil)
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
}
