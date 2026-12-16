import Foundation
import Testing
@testable import AGYCore

@Suite("v3.1 External Ledger, AGYX Cache & Sharded Archive v4 Tests")
struct ExternalLedgerTests {

    @Test("Codex turn deduplication: token_usage_record supersedes token_count, excludes fork history, and splits uncached/cached/reasoning")
    func codexTurnDeduplicationAndForkExclusion() throws {
        let tz = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let rolloutA = """
        {"timestamp":"2026-12-03T10:00:00.000Z","ordinal":1,"type":"session_meta","payload":{"id":"sess-orig","cwd":"/Users/alice/Developer/Alpha"}}
        {"timestamp":"2026-12-03T10:00:05.000Z","ordinal":2,"type":"turn_context","payload":{"turn_id":"turn-1","model":"gpt-6.1-sol","cwd":"/Users/alice/Developer/Alpha"}}
        {"timestamp":"2026-12-03T10:00:10.000Z","ordinal":3,"type":"token_usage_record","payload":{"thread_id":"sess-orig","turn_id":"turn-1","response_id":"resp-1","usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":500,"reasoning_output_tokens":300,"total_tokens":10500},"thread_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":500,"reasoning_output_tokens":300,"total_tokens":10500}}}
        {"timestamp":"2026-12-03T10:00:11.000Z","ordinal":4,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":500,"reasoning_output_tokens":300,"total_tokens":10500},"total_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":500,"reasoning_output_tokens":300,"total_tokens":10500}}}}
        {"timestamp":"2026-12-03T10:02:00.000Z","ordinal":5,"type":"turn_context","payload":{"turn_id":"turn-2","model":"gpt-6-astra","cwd":"/Users/alice/Developer/Alpha"}}
        {"timestamp":"2026-12-03T10:02:20.000Z","ordinal":6,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":4000,"cached_input_tokens":1000,"cache_write_input_tokens":0,"output_tokens":200,"reasoning_output_tokens":100,"total_tokens":4200},"total_token_usage":{"input_tokens":14000,"cached_input_tokens":9000,"cache_write_input_tokens":0,"output_tokens":700,"reasoning_output_tokens":400,"total_tokens":14700}}}}
        """

        // Forked session copying resp-1 and carrying inherited cumulative total on first event
        let rolloutFork = """
        {"timestamp":"2026-12-03T11:00:00.000Z","ordinal":1,"type":"session_meta","payload":{"id":"sess-fork","cwd":"/Users/alice/Developer/Alpha"}}
        {"timestamp":"2026-12-03T11:00:01.000Z","ordinal":2,"type":"turn_context","payload":{"turn_id":"turn-1","model":"gpt-6.1-sol","cwd":"/Users/alice/Developer/Alpha"}}
        {"timestamp":"2026-12-03T11:00:02.000Z","ordinal":3,"type":"token_usage_record","payload":{"thread_id":"sess-orig","turn_id":"turn-1","response_id":"resp-1","usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":500,"reasoning_output_tokens":300,"total_tokens":10500}}}
        {"timestamp":"2026-12-03T11:01:00.000Z","ordinal":4,"type":"turn_context","payload":{"turn_id":"turn-fork-2","model":"gpt-6.1-sol","cwd":"/Users/alice/Developer/Alpha"}}
        {"timestamp":"2026-12-03T11:01:15.000Z","ordinal":5,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":2000,"cached_input_tokens":1500,"cache_write_input_tokens":0,"output_tokens":100,"reasoning_output_tokens":40,"total_tokens":2100},"total_token_usage":{"input_tokens":52000,"cached_input_tokens":41500,"cache_write_input_tokens":0,"output_tokens":2600,"reasoning_output_tokens":1040,"total_tokens":54600}}}}
        """

        let entryA = ExternalParsersLogic.parseCodexData(Data(rolloutA.utf8), path: "/codex/a.jsonl", homeDir: "/Users/alice")
        let entryF = ExternalParsersLogic.parseCodexData(Data(rolloutFork.utf8), path: "/codex/b.jsonl", homeDir: "/Users/alice")
        let resolved = ExternalParsersLogic.resolveCodexLedger(entries: [entryA, entryF], timeZone: tz)

        // Expect 3 resolved events: resp-1 once (on sess-orig), turn-2 legacy delta, and turn-fork-2 (using last_token_usage, NOT 52k inherited total!)
        #expect(resolved.count == 3)
        #expect(resolved[0].sessionId == "sess-orig")
        #expect(resolved[0].uncachedInputTokens == 2000)
        #expect(resolved[0].cacheReadTokens == 8000)
        #expect(resolved[0].outputTokens == 500) // reasoning_output_tokens NOT double-added

        #expect(resolved[1].model == "gpt-6-astra")
        #expect(resolved[1].uncachedInputTokens == 3000)
        #expect(resolved[1].cacheReadTokens == 1000)
        #expect(resolved[1].outputTokens == 200)

        #expect(resolved[2].sessionId == "sess-fork")
        #expect(resolved[2].uncachedInputTokens == 500)
        #expect(resolved[2].cacheReadTokens == 1500)
        #expect(resolved[2].outputTokens == 100)

        let report = ExternalParsersLogic.aggregate(
            source: .codex,
            entries: [entryA, entryF],
            startDayKey: "2026-12-01",
            endExclusiveDayKey: "2026-12-05",
            pricing: .fallback,
            homeDir: "/Users/alice",
            timeZone: tz
        )
        #expect(report.hasAnyLocalData)
        #expect(report.period.totalMessages == 3)
        #expect(report.period.totalInput == 5500)
        #expect(report.period.totalCacheRead == 10500)
        #expect(report.period.totalOutput == 800)
        #expect(report.period.workspaces.first?.name == "Alpha")
        #expect(report.period.workspaces.first?.sessions == 2)
    }

    @Test("Claude Code streaming message.id max-delta deduplication and 1h vs 5m ephemeral cache pricing")
    func claudeStreamingDedupAnd1hCachePricing() throws {
        let tz = try #require(TimeZone(identifier: "UTC"))
        let jsonl = """
        {"timestamp":"2026-12-03T08:00:00Z","type":"user","cwd":"/Users/bob/Projects/Beta","message":{"role":"user","content":"Implement parser"}}
        {"timestamp":"2026-12-03T08:00:02Z","type":"assistant","cwd":"/Users/bob/Projects/Beta","message":{"id":"msg_01","model":"claude-opus-4-8","usage":{"input_tokens":1000,"output_tokens":1,"cache_creation_input_tokens":10000,"cache_read_input_tokens":20000,"cache_creation":{"ephemeral_5m_input_tokens":2000,"ephemeral_1h_input_tokens":8000}}}}
        {"timestamp":"2026-12-03T08:00:09Z","type":"assistant","cwd":"/Users/bob/Projects/Beta","message":{"id":"msg_01","model":"claude-opus-4-8","usage":{"input_tokens":1000,"output_tokens":400,"cache_creation_input_tokens":10000,"cache_read_input_tokens":20000,"cache_creation":{"ephemeral_5m_input_tokens":2000,"ephemeral_1h_input_tokens":8000}}}}
        {"timestamp":"2026-12-03T08:05:00Z","type":"assistant","requestId":"req_fallback_1","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":2000,"output_tokens":10,"cache_read_input_tokens":5000}}}
        {"timestamp":"2026-12-03T08:05:04Z","type":"assistant","requestId":"req_fallback_1","message":{"model":"claude-sonnet-4-6","usage":{"input_tokens":2000,"output_tokens":260,"cache_read_input_tokens":5000}}}
        """

        let entry = ExternalParsersLogic.parseClaudeData(
            Data(jsonl.utf8),
            path: "/Users/bob/.claude/projects/-Users-bob-Projects-Beta/sess1.jsonl",
            timeZone: tz,
            homeDir: "/Users/bob"
        )
        let report = ExternalParsersLogic.aggregate(
            source: .claudeCode,
            entries: [entry],
            startDayKey: "2026-12-03",
            endExclusiveDayKey: "2026-12-04",
            pricing: .fallback,
            homeDir: "/Users/bob",
            timeZone: tz
        )

        #expect(report.period.totalMessages == 2)
        #expect(report.period.totalInput == 3000)
        #expect(report.period.totalOutput == 660) // 400 + 260 (streaming max, NOT 1+400+10+260)
        #expect(report.period.totalCacheWrite == 10000)
        #expect(report.period.totalCacheRead == 25000)

        // Opus 4.8 fallback: input $5/M (1k -> $0.005), output $25/M (400 -> $0.010),
        // cw_5m $6.25/M (2k -> $0.0125), cw_1h $10/M (8k -> $0.080), cr $0.50/M (20k -> $0.010) => $0.1175
        // Sonnet 4.6 fallback: input $3/M (2k -> $0.006), output $15/M (260 -> $0.0039), cr $0.30/M (5k -> $0.0015) => $0.0114
        let opusModel = try #require(report.period.models.first(where: { $0.id == "claude_opus" }))
        #expect(opusModel.cost == 0.1175)
        let sonnetModel = try #require(report.period.models.first(where: { $0.id == "claude_sonnet" }))
        #expect(sonnetModel.cost == 0.0114)
        #expect(report.period.cost == 0.1289)
        #expect(report.time.days["2026-12-03"]?.totalSeconds == 304)
    }

    @Test("AGYX v1 binary cache round-trip and tamper/version/tz rejection")
    func externalCacheBinaryRoundTripAndValidation() throws {
        let tz = try #require(TimeZone(identifier: "UTC"))
        let codexEntry = ExternalParsersLogic.parseCodexData(
            Data("""
            {"timestamp":"2026-12-03T10:00:00Z","type":"session_meta","payload":{"id":"s1","cwd":"/Users/u/Repo"}}
            {"timestamp":"2026-12-03T10:01:00Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.2-sol","cwd":"/Users/u/Repo"}}
            {"timestamp":"2026-12-03T10:01:10Z","type":"token_usage_record","payload":{"thread_id":"s1","turn_id":"t1","response_id":"r1","usage":{"input_tokens":5000,"cached_input_tokens":4000,"output_tokens":300,"reasoning_output_tokens":100,"total_tokens":5300}}}
            """.utf8),
            path: "/u/.codex/sessions/r1.jsonl",
            inode: 42,
            mtimeNs: 1_700_000_000_123,
            size: 512,
            homeDir: "/Users/u"
        )
        let claudeEntry = ExternalParsersLogic.parseClaudeData(
            Data("""
            {"timestamp":"2026-12-03T11:00:00Z","type":"assistant","cwd":"/Users/u/Repo","message":{"id":"m1","model":"claude-sonnet-4-6","usage":{"input_tokens":1200,"output_tokens":150,"cache_read_input_tokens":3000}}}
            """.utf8),
            path: "/u/.claude/projects/p/c1.jsonl",
            inode: 99,
            mtimeNs: 1_700_000_099_000,
            size: 256,
            timeZone: tz,
            homeDir: "/Users/u"
        )

        let map: [ExternalCacheKey: ExternalParsedFileEntry] = [
            ExternalCacheKey(source: .codex, path: codexEntry.path): codexEntry,
            ExternalCacheKey(source: .claudeCode, path: claudeEntry.path): claudeEntry,
        ]
        let blob = ExternalParsersLogic.encodeExternalCacheBinary(entries: map, tzStamp: "UTC|0|0", gapMinutes: 10)
        #expect(!blob.isEmpty)

        let decoded = try #require(ExternalParsersLogic.decodeExternalCacheBinary(blob, expectedTZStamp: "UTC|0|0", expectedGapMinutes: 10))
        #expect(decoded == map)

        // TZ mismatch or gap mismatch returns nil cleanly
        #expect(ExternalParsersLogic.decodeExternalCacheBinary(blob, expectedTZStamp: "Asia/Shanghai|28800|0", expectedGapMinutes: 10) == nil)
        #expect(ExternalParsersLogic.decodeExternalCacheBinary(blob, expectedTZStamp: "UTC|0|0", expectedGapMinutes: 15) == nil)

        // Single-byte corruption fails FNV-1a CRC and returns nil
        var corrupted = blob
        corrupted[corrupted.count / 2] ^= 0xFF
        #expect(ExternalParsersLogic.decodeExternalCacheBinary(corrupted, expectedTZStamp: "UTC|0|0", expectedGapMinutes: 10) == nil)
    }

    @Test("Same-bucket price corrections replace prior revisions only on the rescanned source")
    func correctArchivedCostBySource() throws {
        var archive = UsageArchiveData()
        let key = "2026-12-04"
        func sample(_ id: String, _ cost: Double) -> DailyUsage {
            DailyUsage(dateString: key, day: 4, cost: cost, totalTokens: 100,
                       models: [ModelUsage(id: id, name: id, cost: cost, messages: 2, inputTokens: 100, outputTokens: 0)],
                       workspaces: [WorkspaceUsage(name: "Repo", cost: cost, tokens: 100, sessions: 1)])
        }
        UsageArchiveLogic.mergeDay(sample("gpt_sol", 12), into: &archive, for: .codex, pricingRevision: 0)
        UsageArchiveLogic.mergeDay(sample("claude_opus", 6), into: &archive, for: .claudeCode, pricingRevision: 0)
        #expect(UsageArchiveLogic.mergeDay(sample("gpt_sol", 3), into: &archive, for: .codex))
        let roundTrip = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(archive))
        #expect(roundTrip == archive)
        #expect(roundTrip.sources[.codex]?[key]?.workspaces?["Repo"]?.cost == 3)
        #expect(roundTrip.sources[.codex]?[key]?.totalCost == 3)
        #expect(roundTrip.sources[.claudeCode]?[key]?.totalCost == 6)
        #expect(roundTrip.earliestRebuildDay(for: .codex) == nil)
        #expect(roundTrip.earliestRebuildDay(for: .claudeCode) == key)
        #expect(!UsageArchiveLogic.mergeDay(sample("gpt_sol", 12), into: &archive, for: .codex, pricingRevision: 0))
        #expect(!UsageArchiveLogic.mergeDay(sample("gpt_sol", 1), into: &archive, for: .codex))
        #expect(archive == roundTrip)
    }

    @Test("Schema v4 sharded archive: lossless v2/v3 migration and 10x toggle $0.0000 / 0s zero-drift invariant")
    func archiveV4MigrationAnd10xToggleZeroDrift() throws {
        // 1. Legacy v3 flat JSON shard migrates losslessly into .antigravity bucket
        let legacyV3JSON = """
        {
          "schemaVersion": 3,
          "days": {
            "2026-12-01": {
              "models": {
                "neon": {"inputTokens": 10000, "outputTokens": 2000, "cacheRead": 50000, "cacheWrite": 5000, "messages": 12, "cost": 1.425}
              },
              "timeSeconds": 3600,
              "timeIntervals": [[36000, 39600, "neon"]],
              "cacheCliffs": 1,
              "cacheCliffCost": 0.25
            }
          }
        }
        """
        var archive = try JSONDecoder().decode(UsageArchiveData.self, from: Data(legacyV3JSON.utf8))
        #expect(archive.schemaVersion == UsageArchiveData.currentSchema)
        #expect(archive.days(for: .antigravity)["2026-12-01"]?.totalCost == 1.425)
        #expect(archive.days(for: .codex).isEmpty)
        #expect(archive.days(for: .claudeCode).isEmpty)

        // Baseline AGY-only projection before any external source ever touches the archive
        let agyBaselineDaily = UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "2026-12", sources: [.antigravity])
        let agyBaselineTime = UsageArchiveLogic.timeDays(archive, yearMonth: "2026-12", sources: [.antigravity])
        let agyBaselineYear = UsageArchiveLogic.yearSeconds(archive, year: 2026, sources: [.antigravity])
        #expect(agyBaselineDaily.first?.cost == 1.425)
        #expect(agyBaselineTime["2026-12-01"]?.totalSeconds == 3600)
        #expect(agyBaselineYear["2026-12-01"] == 3600)

        // 2. Merge Codex & Claude Code data with OVERLAPPING active-time intervals on 2026-12-01:
        // AGY: [36000, 39600] (10:00 - 11:00 = 3600s)
        // Codex: [37800, 41400] (10:30 - 11:30 = 3600s; union with AGY = 10:00 - 11:30 = 5400s, NOT 7200s!)
        // Claude: [43200, 45000] (12:00 - 12:30 = 1800s; union with AGY+Codex = 7200s)
        let codexDay = DailyUsage(
            dateString: "2026-12-01",
            day: 1,
            cost: 2.3456,
            totalTokens: 120_000,
            models: [ModelUsage(id: "gpt_sol", name: "GPT Sol", cost: 2.3456, messages: 8, inputTokens: 20_000, outputTokens: 5_000, cacheRead: 95_000, cacheWrite: 0)]
        )
        let codexTime = TimeData(gapMinutes: 10, days: [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 37_800, endSec: 41_400, model: "gpt_sol")], totalSeconds: 3600)
        ])
        let claudeDay = DailyUsage(
            dateString: "2026-12-01",
            day: 1,
            cost: 0.8765,
            totalTokens: 45_000,
            models: [ModelUsage(id: "claude_opus", name: "Claude Opus", cost: 0.8765, messages: 4, inputTokens: 5_000, outputTokens: 2_000, cacheRead: 35_000, cacheWrite: 3_000)]
        )
        let claudeTime = TimeData(gapMinutes: 10, days: [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 43_200, endSec: 45_000, model: "claude_opus")], totalSeconds: 1800)
        ])

        var selection = DataSourceSelectionState()
        for cycle in 0..<10 {
            _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(.codex, true))
            _ = UsageArchiveLogic.mergeDaily([codexDay], into: &archive, for: .codex)
            _ = UsageArchiveLogic.mergeTime(codexTime, into: &archive, for: .codex)

            _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(.claudeCode, true))
            _ = UsageArchiveLogic.mergeDaily([claudeDay], into: &archive, for: .claudeCode)
            _ = UsageArchiveLogic.mergeTime(claudeTime, into: &archive, for: .claudeCode)

            let allTime = UsageArchiveLogic.timeDays(archive, yearMonth: "2026-12", sources: selection.enabledSources)
            #expect(allTime["2026-12-01"]?.totalSeconds == 7200, "Cycle \(cycle): interval union must not double-count overlapping hours")

            // Encode & decode v4 JSON shard on disk simulation
            let encoded = try JSONEncoder().encode(archive)
            archive = try JSONDecoder().decode(UsageArchiveData.self, from: encoded)

            // Toggle both OFF -> must match original AGY baseline to $0.0000 and 0 seconds!
            _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(.codex, false))
            _ = DataSourceSelectionMachine.reduce(&selection, event: .setSourceEnabled(.claudeCode, false))
            #expect(selection.enabledSources == [.antigravity])

            let agyAfterDaily = UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "2026-12", sources: selection.enabledSources)
            let agyAfterTime = UsageArchiveLogic.timeDays(archive, yearMonth: "2026-12", sources: selection.enabledSources)
            let agyAfterYear = UsageArchiveLogic.yearSeconds(archive, year: 2026, sources: selection.enabledSources)
            #expect(agyAfterDaily == agyBaselineDaily)
            #expect(agyAfterTime == agyBaselineTime)
            #expect(agyAfterYear == agyBaselineYear)

            let codexOnly = UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "2026-12", sources: [.codex])
            #expect(abs((codexOnly.first?.cost ?? 0) - 2.3456) == 0.0)
            let claudeOnly = UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "2026-12", sources: [.claudeCode])
            #expect(abs((claudeOnly.first?.cost ?? 0) - 0.8765) == 0.0)
        }
    }

    @Test("External Black Box replay step parsing sanitizes /Users/<name> paths and secret CLI flags")
    func externalReplayStepPrivacySanitization() throws {
        let codexJSONL = """
        {"timestamp":"2026-12-03T12:00:00Z","type":"session_meta","payload":{"id":"c-priv","cwd":"/Users/secretuser/Developer/MyApp"}}
        {"timestamp":"2026-12-03T12:00:02Z","type":"event_msg","payload":{"type":"user_message","message":"Fix /Users/secretuser/Developer/MyApp/Sources/Auth.swift"}}
        {"timestamp":"2026-12-03T12:00:05Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.1-sol","cwd":"/Users/secretuser/Developer/MyApp"}}
        {"timestamp":"2026-12-03T12:00:08Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","command":"OPENAI_API_KEY=sk-proj-1234567890abcdef swift test --filter AuthTests","exit_code":0}}}
        {"timestamp":"2026-12-03T12:00:12Z","type":"token_usage_record","payload":{"thread_id":"c-priv","turn_id":"t1","response_id":"r1","usage":{"input_tokens":3000,"cached_input_tokens":2000,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":3200}}}
        """
        let parsed = ExternalParsersLogic.parseCodexReplaySteps(
            data: Data(codexJSONL.utf8),
            workspacePath: "/Users/secretuser/Developer/MyApp",
            homeDir: "/Users/secretuser"
        )
        let tl = try #require(ExternalParsersLogic.buildExternalTimeline(
            source: .codex,
            missionId: "cdx:c-priv",
            title: parsed.title,
            workspacePath: parsed.cwd,
            homeDir: "/Users/secretuser",
            steps: parsed.steps
        ))
        #expect(tl.source == .codex)
        #expect(!tl.title.contains("secretuser"))
        for track in tl.tracks {
            for seg in track.segments {
                if let d = seg.digest {
                    for f in d.editedFiles + d.readFiles {
                        #expect(!f.contains("secretuser"))
                    }
                    for cmd in d.commands {
                        #expect(!cmd.contains("sk-proj-"))
                        #expect(!cmd.contains("OPENAI_API_KEY"))
                    }
                }
            }
        }
    }

    @Test("Cross-source Year Time interval union never double-counts simultaneous AGY + Codex hours and mapped AGYX v2 decodes slices lazily")
    func crossSourceYearTimeUnionAndMappedLazyCache() throws {
        let tz = try #require(TimeZone(identifier: "UTC"))
        // Simultaneous 5-hour window 09:00..14:00 UTC (18,000s) on 2026-05-10 across AGY and Codex
        let agyYearDays: [String: DayTimeUsage] = [
            "2026-05-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 14 * 3600, model: "carbon")], totalSeconds: 18_000)
        ]
        var codexLines: [String] = [
            #"{"timestamp":"2026-05-10T09:00:00Z","type":"session_meta","payload":{"id":"cdx-may","cwd":"/Users/u/Proj"}}"#,
            #"{"timestamp":"2026-05-10T09:00:01Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.2-sol","cwd":"/Users/u/Proj"}}"#,
        ]
        // Emit events every 5 minutes (<= 10m gap) from 09:00 to 14:00 (18,000s continuous active interval)
        for m in stride(from: 0, through: 300, by: 5) {
            let h = 9 + (m / 60)
            let minRem = m % 60
            let ts = String(format: "2026-05-10T%02d:%02d:00Z", h, minRem)
            codexLines.append("""
            {"timestamp":"\(ts)","type":"token_usage_record","payload":{"thread_id":"cdx-may","turn_id":"t-\(m)","response_id":"r-\(m)","usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":50,"total_tokens":1050}}}
            """)
        }
        let codexEntry = ExternalParsersLogic.parseCodexData(Data(codexLines.joined(separator: "\n").utf8), path: "/codex/may.jsonl", homeDir: "/Users/u")
        let codexYearDays = ExternalParsersLogic.aggregateYearTimeIntervals(source: .codex, entries: [codexEntry], year: 2026, timeZone: tz)
        #expect(codexYearDays["2026-05-10"]?.totalSeconds == 18_000)

        let combinedYear = try #require(ExternalParsersLogic.combineTimeData([
            TimeData(gapMinutes: 10, days: agyYearDays),
            TimeData(gapMinutes: 10, days: codexYearDays),
        ]))
        #expect(combinedYear.days["2026-05-10"]?.totalSeconds == 18_000) // NOT 36,000!

        var archive = UsageArchiveData()
        _ = UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: agyYearDays), into: &archive, for: .antigravity)
        _ = UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: codexYearDays), into: &archive, for: .codex)
        let archivedYearBoth = UsageArchiveLogic.yearSeconds(archive, year: 2026, sources: [.antigravity, .codex])
        #expect(archivedYearBoth["2026-05-10"] == 18_000) // NOT 36,000!

        // Verify ExternalMappedCacheIndex header-only & time-only slice decode
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)
        let key = ExternalCacheKey(source: .codex, path: codexEntry.path)
        let bin = ExternalParsersLogic.encodeExternalCacheBinary(entries: [key: codexEntry], tzStamp: tzStamp, gapMinutes: 10)
        let mapped = try #require(ExternalParsersLogic.openMappedCache(bin, expectedTZStamp: tzStamp, expectedGapMinutes: 10))
        #expect(mapped.headers.count == 1)
        #expect(mapped.headers[0].hasForeignCodexThread == false)
        let headerOnly = mapped.decodeHeaderOnly(at: 0)
        #expect(headerOnly.codexEvents.isEmpty)
        #expect(headerOnly.sessionId == "cdx-may")
        let timeOnly = try #require(mapped.decodeTimeOnly(at: 0))
        #expect(timeOnly == codexEntry.time)
        let fullDecoded = try #require(mapped.decodeFullEntry(at: 0))
        #expect(fullDecoded == codexEntry)

        // Verify pure emitChunks produces byte-for-byte identical binary to finalize
        var builder = ExternalCacheBuilder()
        builder.appendEntry(codexEntry)
        var streamed = Data()
        let ok = builder.emitChunks(tzStamp: tzStamp, gapMinutes: 10) { buf in
            streamed.append(buf)
            return true
        }
        #expect(ok == true)
        #expect(streamed == bin)
    }

    @Test("Codex transitive target-slot closure pulls ancestor threads via out-of-window sibling rollout files without touching unrelated sessions")
    func codexMultiFileOutOfWindowSiblingClosure() throws {
        let tz = try #require(TimeZone(identifier: "UTC"))
        let tzStamp = NativeScannerLogic.timeZoneStamp(for: tz)

        // Ancestor session A (Nov)
        let ancestor = ExternalParsersLogic.parseCodexData(Data("""
        {"timestamp":"2026-11-10T10:00:00Z","type":"session_meta","payload":{"id":"sid-ancestor","cwd":"/Users/u/Proj"}}
        {"timestamp":"2026-11-10T10:00:01Z","type":"turn_context","payload":{"turn_id":"ta","model":"gpt-6.2-sol","cwd":"/Users/u/Proj"}}
        {"timestamp":"2026-11-10T10:00:02Z","type":"token_usage_record","payload":{"thread_id":"sid-ancestor","turn_id":"ta","response_id":"resp-shared","usage":{"input_tokens":5000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":5100}}}
        """.utf8), path: "/codex/2026/11/a.jsonl", homeDir: "/Users/u")

        // Unrelated session U (Nov) — must NOT be pulled in
        let unrelated = ExternalParsersLogic.parseCodexData(Data("""
        {"timestamp":"2026-11-15T10:00:00Z","type":"session_meta","payload":{"id":"sid-unrelated","cwd":"/Users/u/Other"}}
        {"timestamp":"2026-11-15T10:00:01Z","type":"turn_context","payload":{"turn_id":"tu","model":"gpt-6.2-sol","cwd":"/Users/u/Other"}}
        {"timestamp":"2026-11-15T10:00:02Z","type":"token_usage_record","payload":{"thread_id":"sid-unrelated","turn_id":"tu","response_id":"resp-u","usage":{"input_tokens":9000,"cached_input_tokens":0,"output_tokens":200,"total_tokens":9200}}}
        """.utf8), path: "/codex/2026/11/u.jsonl", homeDir: "/Users/u")

        // Fork session B split across two files:
        //   b1.jsonl (Nov, out of Dec window) carries copied foreign record from sid-ancestor
        //   b2.jsonl (Dec, in Dec window) has ONLY its own thread_id ("sid-fork", hasForeignCodexThread == false)
        let forkPart1 = ExternalParsersLogic.parseCodexData(Data("""
        {"timestamp":"2026-11-29T23:00:00Z","type":"session_meta","payload":{"id":"sid-fork","cwd":"/Users/u/Proj"}}
        {"timestamp":"2026-11-10T10:00:02Z","type":"token_usage_record","payload":{"thread_id":"sid-ancestor","turn_id":"ta","response_id":"resp-shared","usage":{"input_tokens":5000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":5100}}}
        """.utf8), path: "/codex/2026/11/b1.jsonl", homeDir: "/Users/u")

        let forkPart2 = ExternalParsersLogic.parseCodexData(Data("""
        {"timestamp":"2026-12-02T09:00:00Z","type":"session_meta","payload":{"id":"sid-fork","cwd":"/Users/u/Proj"}}
        {"timestamp":"2026-12-02T09:00:01Z","type":"turn_context","payload":{"turn_id":"tb2","model":"gpt-6.2-sol","cwd":"/Users/u/Proj"}}
        {"timestamp":"2026-12-02T09:00:02Z","type":"token_usage_record","payload":{"thread_id":"sid-fork","turn_id":"tb2","response_id":"resp-b2","usage":{"input_tokens":2000,"cached_input_tokens":0,"output_tokens":50,"total_tokens":2050}}}
        """.utf8), path: "/codex/2026/12/b2.jsonl", homeDir: "/Users/u")

        var map: [ExternalCacheKey: ExternalParsedFileEntry] = [:]
        for e in [ancestor, unrelated, forkPart1, forkPart2] {
            map[ExternalCacheKey(source: .codex, path: e.path)] = e
        }
        let bin = ExternalParsersLogic.encodeExternalCacheBinary(entries: map, tzStamp: tzStamp, gapMinutes: 10)
        let idx = try #require(ExternalParsersLogic.openMappedCache(bin, expectedTZStamp: tzStamp, expectedGapMinutes: 10))

        let allSlots = Array(0..<idx.headers.count)
        let decSlot = try #require(idx.byKey[ExternalCacheKey(source: .codex, path: forkPart2.path)])
        #expect(idx.headers[decSlot].hasForeignCodexThread == false)

        let selected = ExternalParsersLogic.resolveCodexTargetSlots(
            headers: idx.headers,
            allSourceIndices: allSlots,
            matchedIndices: [decSlot],
            hasWindowFilter: true
        )
        let selectedPaths = Set(selected.map { idx.headers[$0].path })
        #expect(selectedPaths == Set([ancestor.path, forkPart1.path, forkPart2.path]))
        #expect(!selectedPaths.contains(unrelated.path))
    }

    @Test("First valid metadata owns the thread, mapped cache preserves ancestry, prices and direct/tree totals")
    func codexTreeReconciliation() throws {
        let tz = try #require(TimeZone(identifier: "UTC"))
        let counts = [30, 7, 23, 8]
        let totals = [1_766_361, 256_712, 1_284_366, 303_162]
        var data: [String: Data] = [:]
        var files: [ExternalParsedFileEntry] = []
        for i in counts.indices {
            let id = "t\(i)"
            let parent = i == 3 ? "t2" : "t0"
            let extra = i == 0 ? "" : #","session_id":"t0","source":{"subagent":{"thread_spawn":{"parent_thread_id":"\#(parent)"}}}"#
            var lines = [
                #"{"timestamp":"2026-12-01T00:00:00Z","type":"session_meta","payload":{"id":"","session_id":"bad"}}"#,
                #"{"timestamp":"2026-12-01T00:00:00Z","type":"session_meta","payload":{"id":"\#(id)","cwd":"/repo"\#(extra)}}"#,
                #"{ "payload":{"id":"t0","cwd":"/wrong"}, "type":"session_meta" }"#,
                #"{"timestamp":"2026-12-01T00:00:01Z","type":"turn_context","payload":{"turn_id":"turn","model":"gpt-6.2-sol"}}"#
            ]
            for n in 0..<counts[i] {
                let value = n == 0 ? totals[i] - counts[i] + 1 : 1
                let cached = i == 0 && n == 0 ? 1_500_000 : 0
                let ts = String(format: "2026-12-01T00:01:%02d.123456Z", n)
                let usage = #"{"input_tokens":\#(value),"cached_input_tokens":\#(cached)}"#
                lines.append(#"{"timestamp":"\#(ts)","type":"token_usage_record","payload":{"response_id":"\#(id)-\#(n)","thread_id":"\#(id)","turn_id":"turn","model":"gpt-6.1-terra","usage":\#(usage)}}"#)
                lines.append(#"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":\#(usage)}}}"#)
            }
            let path = "\(i).jsonl"
            let bytes = Data(lines.joined(separator: "\n").utf8)
            data[path] = bytes
            let entry = ExternalParsersLogic.parseCodexData(bytes, path: path)
            #expect(entry.threadId == id)
            #expect(entry.cwd == "/repo")
            #expect(entry.isSubagent == (i > 0))
            #expect(entry.rootSessionId == "t0")
            #expect(entry.parentSessionId == (i == 0 ? nil : parent))
            #expect(entry.stepCount == counts[i])
            files.append(entry)
        }
        var copy = files[1]
        copy.path = "copy.jsonl"
        files.append(copy)
        data[copy.path] = data["1.jsonl"]
        let map = Dictionary(uniqueKeysWithValues: files.map { (ExternalCacheKey(source: .codex, path: $0.path), $0) })
        let binary = ExternalParsersLogic.encodeExternalCacheBinary(entries: map, tzStamp: "UTC", gapMinutes: 10)
        let index = try #require(ExternalParsersLogic.openMappedCache(binary, expectedTZStamp: "UTC", expectedGapMinutes: 10))
        let slots = Array(index.headers.indices)
        let headers = slots.map { index.decodeHeaderOnly(at: $0) }
        #expect(ExternalParsersLogic.decodeExternalCacheBinary(binary, expectedTZStamp: "UTC", expectedGapMinutes: 10) == map)
        #expect(headers.first { $0.sessionId == "t3" }?.parentSessionId == "t2")
        var mapped: [CodexResolvedEvent] = []
        ExternalParsersLogic.streamCodexLedgerFromMapped(index: index, slots: slots, timeZone: tz) { mapped.append($0) }
        let ledger = ExternalParsersLogic.resolveCodexLedger(entries: files, timeZone: tz)
        #expect(ledger.count == 68)
        #expect(ledger.allSatisfy { !$0.isCacheCliff })
        #expect(ledger.allSatisfy { $0.model == "gpt-6.1-terra" })
        for i in counts.indices {
            let direct = ledger.filter { $0.sessionId == "t\(i)" }
            #expect(direct == mapped.filter { $0.sessionId == "t\(i)" })
            #expect(direct.count == counts[i])
            #expect(direct.reduce(0) { $0 + $1.uncachedInputTokens + $1.cacheReadTokens } == totals[i])
        }
        let missions = ExternalParsersLogic.listRecentMissions(source: .codex, entries: files, liveSessionIds: ["cdx:t3"])
        #expect(missions.count == 1)
        #expect(missions.first?.trackCount == 4)
        #expect(missions.first?.stepCount == 68)
        #expect(missions.first?.isLive == true)
        let top = ExternalParsersLogic.queryTopSessions(source: .codex, entries: files, filter: .day("2026-12-01"), timeZone: tz)
        let fromCache = ExternalParsersLogic.queryTopSessionsFromMappedCache(source: .codex, index: index, targetSlots: slots,
            filter: .day("2026-12-01"), timeZone: tz)
        #expect(top == fromCache)
        #expect(top.count == 1)
        #expect(top.first?.totalTokens == 3_610_601)
        let steps = ExternalParsersLogic.codexReplaySteps(entries: headers) { data[$0.path] }
        let children = CodexThreadIndex(headers).replayChildren(of: "t0", steps: steps)
        let timeline = try #require(ExternalParsersLogic.buildExternalTimeline(source: .codex, missionId: "cdx:t0",
            title: "Tree", workspacePath: "/repo", homeDir: "", steps: steps["t0"] ?? [], children: children))
        #expect(timeline.tracks.count == 4)
        #expect(timeline.tracks.first?.totalTokens == totals[0])
        #expect(timeline.tracks.first { $0.id == "cdx:t3" }?.parentTrackId == "cdx:t2")
        #expect(timeline.totalTokens == 3_610_601)
        #expect(timeline.tracks.reduce(0) { $0 + $1.totalStepCount } == 68)
        #expect(NativeScannerLogic.safeCost(timeline.totalCostUSD) == top.first?.costUSD)
    }

    @Test("Legacy-only, mixed, checkpoint-only and duplicate rollouts use one response ledger")
    func codexLegacyAndMixedUsage() throws {
        let data = Data("""
        {"type":"session_meta","payload":{"id":"child","parent_session_id":"root"}}
        {"timestamp":"2026-12-01T00:00:00Z","type":"turn_context","payload":{"turn_id":"one","model":"gpt-6.2-sol"}}
        {"timestamp":"2026-12-01T00:00:01Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30},"total_token_usage":{"input_tokens":230}}}}
        {"timestamp":"2026-12-01T00:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":240}}}}
        """.utf8)
        let legacy = ExternalParsersLogic.parseCodexReplaySteps(data: data)
        #expect(legacy.steps.map(\.inputTokens) == [30, 10])
        let legacyTimeline = try #require(ExternalParsersLogic.buildExternalTimeline(source: .codex, missionId: "cdx:child",
            title: "", workspacePath: "", homeDir: "", steps: legacy.steps))
        #expect(legacyTimeline.totalTokens == 40)
        #expect(legacyTimeline.totalCostUSD > 0)
        let mixed = data + Data("""

        {"timestamp":"2026-12-01T00:00:03Z","type":"token_usage_record","payload":{"thread_id":"child","turn_id":"one","response_id":"a","usage":{"input_tokens":20},"thread_token_usage":{"input_tokens":260},"model":"gpt-6-luna"}}
        {"timestamp":"2026-12-01T00:00:04Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":20},"total_token_usage":{"input_tokens":260}}}}
        {"timestamp":"2026-12-01T00:00:05Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":20},"total_token_usage":{"input_tokens":280}}}}
        {"timestamp":"2026-12-01T00:00:06Z","type":"token_usage_record","payload":{"thread_id":"child","turn_id":"one","response_id":"b","usage":{"input_tokens":12}}}
        {"timestamp":"2026-12-01T00:00:07Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":300}}}}
        """.utf8)
        let entries = ["a", "b"].map { ExternalParsersLogic.parseCodexData(mixed, path: $0) }
        #expect(entries[0].parentSessionId == "root")
        #expect(entries[0].isSubagent)
        let ledger = ExternalParsersLogic.resolveCodexLedger(entries: entries)
        let steps = try #require(ExternalParsersLogic.codexReplaySteps(entries: entries) { _ in mixed }["child"])
        #expect(steps.map(\.inputTokens) == [30, 10, 20, 20, 12, 8])
        #expect(steps.map(\.inputTokens) == ledger.map(\.uncachedInputTokens))
        #expect(steps[2].model == "gpt-6-luna")
        #expect(steps[3].model == "gpt-6.2-sol")
    }

    @Test("Tool outputs close calls once and keep sanitized child operations distinct from turn failures")
    func codexCallPairingAndPrivacy() throws {
        let bytes = Data("""
        {"timestamp":"2026-12-02T01:00:00Z","type":"response_item","payload":{"type":"function_call","name":"exec","call_id":"a"}}
        {"timestamp":"2026-12-02T01:00:01Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","call_id":"a","command":"swift build","exit_code":1}}}
        {"timestamp":"2026-12-02T01:00:02Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","call_id":"a","command":"swift test","exit_code":0}}}
        {"timestamp":"2026-12-02T01:00:03Z","type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","call_id":"b"}}
        {"timestamp":"2026-12-02T01:00:04Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"FileChange","id":"b","changes":{"Sources/A.swift":{}}}}}
        {"timestamp":"2026-12-02T01:00:05Z","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"b","output":"omit_me"}}
        {"timestamp":"2026-12-02T01:00:06Z","type":"response_item","payload":{"type":"function_call_output","call_id":"a","output":"omit_me"}}
        {"timestamp":"2026-12-02T01:00:07Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"SubAgentActivity","prompt":"omit_me"}}}
        {"timestamp":"2026-12-02T01:00:08Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"ImageView","url":"omit_me"}}}
        {"timestamp":"2026-12-02T01:00:09Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"Extension","data":"omit_me"}}}
        {"timestamp":"2026-12-02T01:00:10Z","type":"response_item","payload":{"type":"reasoning","encrypted_content":"omit_me"}}
        {"timestamp":"2026-12-02T01:00:11Z","type":"world_state","payload":{"text":"omit_me"}}
        {"timestamp":"2026-12-02T01:00:12Z","type":"event_msg","payload":{"type":"turn_failed"}}
        {"timestamp":"2026-12-02T01:00:13Z","type":"response_item","payload":{"type":"function_call","name":"shell","call_id":"pending"}}
        """.utf8)
        let steps = ExternalParsersLogic.parseCodexReplaySteps(data: bytes).steps
        try #require(steps.count == 10)
        #expect(steps[0].status == "DONE" && steps[0].toolSec == 6)
        #expect(steps[0].callKey != nil && steps[0].callKey == steps[1].callKey && steps[1].callKey == steps[2].callKey)
        #expect(steps[1].commandExitCode == 1 && !steps[1].hasErrorDetails)
        #expect(steps[3].callKey == steps[4].callKey && steps[3].toolSec == 2)
        #expect(steps[4].editedFiles == ["Sources/A.swift"])
        #expect(steps[5...7].flatMap(\.toolNames) == ["subagent_activity", "view_image", "extension"])
        #expect(steps.filter(\.hasErrorDetails).count == 1)
        #expect(steps.last?.status == "RUNNING")
        #expect(!String(describing: steps).contains("omit_me"))
    }

    @Test("Initial and final responses survive both old file caps and resolve record models without context")
    func longArchivedRollout() throws {
        let path = AGYLocator.codexArchivedSessionsDir(home: "/synthetic") + "/rollout-old.jsonl"
        var bytes = Data("""
        {"type":"session_meta","payload":{"id":"old"}}
        {"timestamp":"2026-12-01T10:00:01Z","type":"token_usage_record","payload":{"thread_id":"old","model":"gpt-6.3-astra","response_id":"a","usage":{"input_tokens":1000}}}

        """.utf8)
        let ignored = Data(("{\"type\":\"world_state\",\"payload\":{\"data\":\"" + String(repeating: "x", count: 1024 * 1024) + "\"}}\n").utf8)
        for _ in 0..<65 { bytes.append(ignored) }
        bytes.append(Data("""
        {"timestamp":"2026-12-01T11:00:01Z","type":"token_usage_record","payload":{"thread_id":"old","model":"gpt-5.6-terra","response_id":"b","usage":{"input_tokens":5000}}}
        """.utf8))
        let header = ExternalParsedFileEntry(source: .codex, path: path, sessionId: "old")
        let steps = try #require(ExternalParsersLogic.codexReplaySteps(entries: [header]) { _ in bytes }["old"])
        #expect(steps.compactMap(\.model) == ["gpt-6.3-astra", "gpt-5.6-terra"])
        let tl = try #require(ExternalParsersLogic.buildExternalTimeline(source: .codex, missionId: "cdx:old",
            title: "", workspacePath: "", homeDir: "", steps: steps))
        #expect(tl.totalTokens == 6000)
        #expect(tl.tracks.first?.segments.filter { $0.estimatedCostUSD > 0 }.count == 2)
    }

    @Test("Provider-specific prices beat family estimates, repricing invalidates signatures and preserves retry attribution")
    func codexReplayCatalogRefresh() throws {
        let models = ["gpt-6.1-terra", "gpt-6-luna", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-6.3-astra", "gpt-6.2-sol"]
        let buckets: [ExternalModelBucket] = [.gptTerra, .gptLuna, .gptTerra, .gptLuna, .gptAstra, .gptSol]
        var entries: [String: NativeTokenRates] = [:]
        for (i, name) in models.enumerated() {
            #expect(ExternalModelBucket.classify(name, source: .codex) == buckets[i])
            #expect(ExternalParsersLogic.lookupRates(for: name, source: .codex).inputPerM > 0)
            entries["openai/" + name] = NativeTokenRates(inputPerM: Double(i + 1), outputPerM: 10, cacheWritePerM: 2, cacheReadPerM: 0.1)
        }
        let catalog = NativePricingCatalog(source: .litellm, classPricing: [:], litellmEntries: entries)
        for (i, name) in models.enumerated() {
            #expect(ExternalParsersLogic.lookupRates(for: name, source: .codex, pricing: catalog).inputPerM == Double(i + 1))
        }
        entries["openai/" + models[0]] = entries["openai/" + models[2]]
        let refreshed = NativePricingCatalog(source: .litellm, classPricing: [:], litellmEntries: entries)
        #expect(refreshed.replaySignature != catalog.replaySignature)
        let steps = [
            ReplayRawStep(stepIndex: 0, timestamp: 1000, type: "PLANNER_RESPONSE", status: "DONE", model: models[0], inputTokens: 1_000_000),
            ReplayRawStep(stepIndex: 1, timestamp: 1001, type: "ERROR_MESSAGE", status: "ERROR"),
            ReplayRawStep(stepIndex: 2, timestamp: 1002, type: "PLANNER_RESPONSE", status: "DONE", model: models[5], inputTokens: 1_000_000),
            ReplayRawStep(stepIndex: 3, timestamp: 1003, type: "ERROR_MESSAGE", status: "ERROR")
        ]
        for pricing in [catalog, refreshed] {
            let tl = try #require(ExternalParsersLogic.buildExternalTimeline(source: .codex, missionId: "cdx:retry", title: "",
                workspacePath: "", homeDir: "", steps: steps, pricing: pricing))
            #expect(tl.totalCostUSD == (pricing == catalog ? 7 : 9))
            #expect(tl.retryWasteUSD == 6)
            #expect(tl.tracks.first?.segments.map(\.estimatedCostUSD) == [pricing == catalog ? 1 : 3, 6])
            #expect(tl.tracks.first?.totalStepCount == 4)
        }
    }

    @Test("Sibling and parent cache histories are independent even with copied fork records")
    func codexSeparateCacheStreams() throws {
        let context = CodexUsageCounts(inputTokens: 100_000, cachedInputTokens: 95_000, totalTokens: 100_000)
        let cold = CodexUsageCounts(inputTokens: 100_000, totalTokens: 100_000)
        func record(_ ts: Int, _ thread: String, _ id: String, _ usage: CodexUsageCounts) -> CodexRawLedgerEvent {
            CodexRawLedgerEvent(epochSec: ts, kind: .tokenUsageRecord, turnId: "t", responseId: id, threadId: thread, usage: usage)
        }
        let parent = ExternalParsedFileEntry(source: .codex, path: "z", sessionId: "p",
            codexEvents: [record(100, "p", "header", context), record(103, "p", "cold", cold)])
        let child = ExternalParsedFileEntry(source: .codex, path: "a", sessionId: "c", parentSessionId: "p", isSubagent: true,
            codexEvents: [record(100, "p", "header", context), record(101, "c", "new", cold)])
        let sibling = ExternalParsedFileEntry(source: .codex, path: "b", sessionId: "s", parentSessionId: "p", isSubagent: true,
            codexEvents: [record(102, "s", "other", context)])
        let ledger = ExternalParsersLogic.resolveCodexLedger(entries: [child, parent, sibling])
        #expect(ledger.map(\.sessionId) == ["p", "c", "s", "p"])
        #expect(ledger.map(\.isCacheCliff) == [false, false, false, true])
        #expect(ledger.last?.cliffExcessTokens == 80_750)
    }
}

extension ExternalLedgerTests {
    @Test("Codex title survives the live head/tail gap and ignores boilerplate, later prompts and other threads")
    func liveCodexTitleRetention() {
        let metadata = """
        {"type":"session_meta","payload":{"id":"A","context_window":{"max":872000}}}
        {"type":"event_msg","payload":{"type":"task_started","model_context_window":475000}}
        {"type":"event_msg","payload":{"type":"user_message","message":"# AGENTS.md instructions"}}
        """
        let padded = metadata + "\n" + String(repeating: " ", count: 40 * 1024) + "\n"
        let prompt = #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fix the first issue"}]}}"#
        let early = Data((padded + prompt + "\n").utf8)
        let grown = early + Data(repeating: 0x20, count: 1_300_000)
        let head = Data(grown.prefix(32 * 1024))
        let before = SessionLogic.parseCodexLiveSession(headData: head, tailData: early)
        let after = SessionLogic.parseCodexLiveSession(headData: head, tailData: Data(grown.suffix(256 * 1024)))
        let cold = SessionLogic.parseCodexLiveSession(headData: Data(grown.prefix(2 * 1024 * 1024)), tailData: Data())
        #expect(before.title == "Fix the first issue")
        #expect(cold.title == before.title)
        #expect(after.title == nil)
        #expect(after.contextWindowTokens == 475_000)
        var titles = SessionLogic.CodexLiveTitleCache()
        #expect(titles.resolve(sessionId: "A", parsedTitle: "<environment_context>") == nil)
        #expect(titles.resolve(sessionId: "A", parsedTitle: before.title) == before.title)
        #expect(titles.resolve(sessionId: "B", parsedTitle: nil) == nil)
        #expect(titles.resolve(sessionId: "A", parsedTitle: after.title) == before.title)
        #expect(titles.resolve(sessionId: "A", parsedTitle: "Now do something else") == before.title)
    }

    @Test("Codex live occupancy uses per-response usage and a runtime window before model defaults")
    func liveCodexUsageWindow() {
        let totalOnly = """
        {"timestamp":1780000000,"type":"event_msg","payload":{"type":"task_started","model_context_window":700000}}
        {"timestamp":1780000001,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1200000,"output_tokens":30000,"total_tokens":1230000}}}}
        """
        let record = """
        {"timestamp":1780000002,"type":"token_usage_record","payload":{"model":"gpt-6.1-terra","response_id":"r1","usage":{"input_tokens":50000,"cached_input_tokens":20000,"output_tokens":120},"thread_token_usage":{"output_tokens":30120}}}
        """
        let last = """
        {"timestamp":1780000012,"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":800000,"last_token_usage":{"input_tokens":60000,"cached_input_tokens":30000,"output_tokens":100,"total_tokens":60100},"total_token_usage":{"output_tokens":30220}}}}
        """
        func parse(_ lines: [String]) -> SessionLogic.CodexLiveSessionSummary {
            SessionLogic.parseCodexLiveSession(headData: Data(), tailData: Data(lines.joined(separator: "\n").utf8))
        }
        let unknown = parse([totalOnly])
        #expect(unknown.contextUsedTokens == nil)
        #expect(unknown.cacheHitRatio == nil)
        #expect(unknown.lastModelResponseAt == nil)
        #expect(unknown.contextWindowTokens == 700_000)
        let single = parse([totalOnly, record])
        #expect(single.contextUsedTokens == 50_120)
        #expect(single.cacheHitRatio == 0.4)
        #expect(single.model == "gpt-6.1-terra")
        #expect(single.contextWindowTokens == 700_000)
        let mixed = parse([totalOnly, record, last, record])
        #expect(mixed.contextUsedTokens == 60_100)
        #expect(mixed.cacheHitRatio == 0.5)
        #expect(mixed.contextWindowTokens == 800_000)
        #expect(mixed.recentOutputSamples.map(\.outputTokens) == [120, 100])
        #expect(mixed.recentOutputSamples.last?.durationSeconds == 10)
        for (model, expected) in [("gpt-6.3-astra", 258_400), ("gpt-6.2-sol", 475_000),
                                  ("gpt-6.1-terra", 475_000), ("gpt-6-luna", 258_400)] {
            #expect(ContextWindowCatalog.windowTokens(for: model) == expected)
            #expect(ContextWindowCatalog.windowTokens(for: model, runtimeContextLimit: 700_000) == 700_000)
        }
    }

    @Test("Model evidence ages independently of tool activity, duplicate checkpoints, mtime and manifest heartbeats")
    func liveCodexModelResponseEvidence() {
        let now = 1_780_000_240.0
        let tool = """
        {"timestamp":1780000230,"type":"response_item","payload":{"type":"function_call","name":"shell"}}
        {"timestamp":1780000231,"type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","command":"pwd"}}}
        """
        let record = #"{"timestamp":1780000000,"type":"token_usage_record","payload":{"response_id":"r1","usage":{"input_tokens":50000,"output_tokens":40}}}"#
        let paired = #"{"timestamp":1780000001,"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":50000,"output_tokens":40},"total_token_usage":{"output_tokens":7040}}}}"#
        let repeatCount = paired.replacingOccurrences(of: "1780000001", with: "1780000232")
        func parse(_ lines: [String]) -> SessionLogic.CodexLiveSessionSummary {
            SessionLogic.parseCodexLiveSession(headData: Data(), tailData: Data(lines.joined(separator: "\n").utf8), fileMtime: now)
        }
        func phase(_ summary: SessionLogic.CodexLiveSessionSummary) -> CacheThermalPhase {
            SessionContextSnapshot.make(model: "gpt-6-luna", usedTokens: summary.contextUsedTokens ?? 50_000,
                lastPlannerTurnAt: summary.lastModelResponseAt.map(Date.init(timeIntervalSince1970:)),
                now: Date(timeIntervalSince1970: now)).cacheThermal
        }
        let parsed = parse([record, paired, tool, repeatCount])
        #expect(parsed.lastActivityAt == now)
        #expect(parsed.resolvedStatus(fileMtime: now, now: now, isDelegatedLiveProcess: true, manifestLastEventAt: now).status == .busy)
        #expect(parsed.lastModelResponseAt == now - 240)
        #expect(phase(parsed) == .cooling(remainingTTL: 60))
        #expect(parsed.recentOutputSamples.count == 1)
        #expect(parsed.recentOutputSamples.first?.timestamp == now - 240)
        #expect(phase(parse([tool])) == .inactive)
        let undated = parse([record.replacingOccurrences(of: #""timestamp":1780000000,"#, with: ""), tool])
        #expect(undated.contextUsedTokens == 50_040)
        #expect(undated.lastModelResponseAt == nil)
        #expect(undated.recentOutputSamples.isEmpty)
        #expect(phase(undated).badgeText == nil)
        let reply = #"{"timestamp":1780000235,"type":"response_item","payload":{"type":"message","role":"assistant"}}"#
        #expect(phase(parse([record, tool, reply])) == .hot(remainingTTL: 295))
    }

    // MARK: - Stage 3 Conserved Attribution & Time Overlap/Estimation Tests

    @Test("Stage 3 attribution: exact unrounded USD & token conservation, partial/missing source, zero denominator, shared model buckets & top-5 workspace truncation")
    func stage3ConservedAttributionAndTruncationInvariants() {
        let agyPeriod = PeriodUsage(
            cost: 1.2345,
            models: [
                ModelUsage(id: "carbon", name: "Carbon", cost: 1.2345, messages: 4, inputTokens: 10_000, outputTokens: 2_000, cacheRead: 8_000),
            ],
            totalMessages: 4,
            totalTokens: 20_000,
            workspaces: [
                WorkspaceUsage(name: "SharedApp", cost: 0.60, tokens: 10_000, sessions: 2),
                WorkspaceUsage(name: "RepoB", cost: 0.25, tokens: 4_000, sessions: 1),
                WorkspaceUsage(name: "RepoC", cost: 0.15, tokens: 2_500, sessions: 1),
                WorkspaceUsage(name: "RepoD", cost: 0.1345, tokens: 2_000, sessions: 1),
                WorkspaceUsage(name: "RepoE", cost: 0.10, tokens: 1_500, sessions: 1), // hits 5-workspace cap!
            ]
        )
        let codexPeriod = PeriodUsage(
            cost: 2.3456,
            models: [
                ModelUsage(id: "gpt_astra", name: "GPT Astra", cost: 1.8456, messages: 5, inputTokens: 15_000, outputTokens: 3_000, cacheRead: 12_000),
                ModelUsage(id: "claude_opus", name: "Claude Opus", cost: 0.30, messages: 1, inputTokens: 2_000, outputTokens: 500),
                ModelUsage(id: "external_other", name: "Other", cost: 0.20, messages: 1, inputTokens: 1_000, outputTokens: 500),
            ],
            totalMessages: 7,
            totalTokens: 34_000,
            workspaces: [
                WorkspaceUsage(name: "SharedApp", cost: 2.00, tokens: 28_000, sessions: 3),
                WorkspaceUsage(name: "CodexOnly", cost: 0.3456, tokens: 6_000, sessions: 1),
            ]
        )
        let claudePeriod = PeriodUsage(
            cost: 0.9199,
            models: [
                ModelUsage(id: "claude_opus", name: "Claude Opus", cost: 0.7199, messages: 3, inputTokens: 6_000, outputTokens: 1_500, cacheRead: 4_500),
                ModelUsage(id: "external_other", name: "Other", cost: 0.20, messages: 1, inputTokens: 1_500, outputTokens: 500),
            ],
            totalMessages: 4,
            totalTokens: 14_000,
            workspaces: [
                WorkspaceUsage(name: "ClaudeOnly", cost: 0.9199, tokens: 14_000, sessions: 2),
            ]
        )

        let (hero, breakdown) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .claudeCode, period: claudePeriod, isAvailable: true),
            .init(source: .antigravity, period: agyPeriod, isAvailable: true),
            .init(source: .codex, period: codexPeriod, isAvailable: true),
        ])

        // 1. Canonical source order & exact unrounded conservation against Hero USD & tokens
        #expect(breakdown.entries.map(\.source) == [.antigravity, .codex, .claudeCode])
        #expect(breakdown.isComplete)
        #expect(breakdown.missingSources.isEmpty)
        #expect(breakdown.isConserved(against: hero))
        #expect(abs(breakdown.totalCostUSD - 4.5) <= 1e-9)
        #expect(abs(hero.cost - 4.5) <= 1e-9)
        #expect(breakdown.totalTokens == 68_000)
        #expect(hero.totalTokens == 68_000)

        let fAgy = breakdown.costFraction(for: .antigravity) ?? -1
        let fCdx = breakdown.costFraction(for: .codex) ?? -1
        let fCC  = breakdown.costFraction(for: .claudeCode) ?? -1
        #expect(abs((fAgy + fCdx + fCC) - 1.0) <= 1e-12)
        #expect(abs(fAgy - (1.2345 / 4.5)) <= 1e-12)
        let tAgy = breakdown.tokenFraction(for: .antigravity) ?? -1
        let tCdx = breakdown.tokenFraction(for: .codex) ?? -1
        let tCC  = breakdown.tokenFraction(for: .claudeCode) ?? -1
        #expect(abs((tAgy + tCdx + tCC) - 1.0) <= 1e-12)

        // 2. Shared model buckets accurately track all contributing sources
        #expect(breakdown.orderedSources(forModelId: "carbon") == [.antigravity])
        #expect(breakdown.orderedSources(forModelId: "gpt_astra") == [.codex])
        #expect(breakdown.orderedSources(forModelId: "claude_opus") == [.codex, .claudeCode])
        #expect(breakdown.orderedSources(forModelId: "external_other") == [.codex, .claudeCode])

        // 3. Top-5 workspace truncation flag & known-sources attribution
        #expect(breakdown.workspaceAttributionIsTop5Truncated == true)
        #expect(breakdown.orderedKnownSources(forWorkspaceName: "SharedApp") == [.antigravity, .codex])
        #expect(breakdown.orderedKnownSources(forWorkspaceName: "CodexOnly") == [.codex])
        #expect(breakdown.orderedKnownSources(forWorkspaceName: "ClaudeOnly") == [.claudeCode])

        // 4. Untruncated case (< 5 workspaces per source and <= 5 combined, all sources complete)
        let (_, cleanBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .antigravity, period: PeriodUsage(cost: 1.0, models: [], totalMessages: 1, totalTokens: 100, workspaces: [
                WorkspaceUsage(name: "Alpha", cost: 1.0, tokens: 100, sessions: 1)
            ]), isAvailable: true),
            .init(source: .codex, period: PeriodUsage(cost: 2.0, models: [], totalMessages: 1, totalTokens: 200, workspaces: [
                WorkspaceUsage(name: "Beta", cost: 2.0, tokens: 200, sessions: 1)
            ]), isAvailable: true),
        ])
        #expect(cleanBreakdown.workspaceAttributionIsTop5Truncated == false)

        // 5. Partial / missing source -> explicitly marked incomplete, unavailable source has nil share
        let (partialHero, partialBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .antigravity, period: agyPeriod, isAvailable: true),
            .init(source: .codex, period: nil, isAvailable: false),
        ])
        #expect(partialBreakdown.isComplete == false)
        #expect(partialBreakdown.missingSources == [.codex])
        #expect(partialBreakdown.availableSources == [.antigravity])
        #expect(partialBreakdown.costFraction(for: .codex) == nil)
        #expect(partialBreakdown.tokenFraction(for: .codex) == nil)
        #expect(partialBreakdown.workspaceAttributionIsTop5Truncated == true)
        #expect(partialBreakdown.isConserved(against: partialHero))

        // 6. Zero denominator -> nil fractions (never NaN or Inf)
        let zeroPeriod = PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0)
        let (zeroHero, zeroBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .antigravity, period: zeroPeriod, isAvailable: true),
            .init(source: .codex, period: zeroPeriod, isAvailable: true),
        ])
        #expect(zeroBreakdown.isConserved(against: zeroHero))
        #expect(zeroBreakdown.costFraction(for: .antigravity) == nil)
        #expect(zeroBreakdown.tokenFraction(for: .antigravity) == nil)

        // 7. Conservation guard rejects local-only numerator vs remote-inclusive Hero & Replay double-count
        let inflatedRemoteHero = PeriodUsage(cost: hero.cost + 5.0, models: hero.models, totalMessages: hero.totalMessages, totalTokens: hero.totalTokens + 50_000)
        #expect(!breakdown.isConserved(against: inflatedRemoteHero))
        let doubleCountedHero = PeriodUsage(cost: hero.cost + codexPeriod.cost, models: hero.models, totalMessages: hero.totalMessages, totalTokens: hero.totalTokens + codexPeriod.totalTokens)
        #expect(!breakdown.isConserved(against: doubleCountedHero))
    }

    @Test("Stage 3 Time interval union: 10:00–10:30 + 10:15–10:45 = 45m in ALL, 30m single-source, Week/Month/Year consistency & legacy estimation flag")
    func stage3TimeIntervalUnionEstimationAndConsistency() {
        let day = "2026-11-30" // Cross-month week Monday (Nov 30 in Dec week!)
        let agyDays: [String: DayTimeUsage] = [
            day: DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], totalSeconds: 1800)
        ]
        let codexDays: [String: DayTimeUsage] = [
            day: DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600 + 900, endSec: 10 * 3600 + 2700, model: "gpt_astra")], totalSeconds: 1800)
        ]

        // Single-source projections: exact 30m (1800s), zero overlap, zero estimate
        let agyOnly = ExternalParsersLogic.combineAttributedTimeDays([agyDays])
        let codexOnly = ExternalParsersLogic.combineAttributedTimeDays([codexDays])
        #expect(agyOnly.days[day]?.totalSeconds == 1800)
        #expect(!agyOnly.hasMergedOverlaps)
        #expect(!agyOnly.hasEstimatedDuration)
        #expect(codexOnly.days[day]?.totalSeconds == 1800)
        #expect(!codexOnly.hasMergedOverlaps)
        #expect(!codexOnly.hasEstimatedDuration)

        // ALL projection: 10:00–10:30 ∪ 10:15–10:45 = 10:00–10:45 = 45m (2700s)
        let allCombined = ExternalParsersLogic.combineAttributedTimeDays([agyDays, codexDays])
        #expect(allCombined.days[day]?.totalSeconds == 2700)
        #expect(allCombined.days[day]?.intervals.count == 1)
        #expect(allCombined.days[day]?.intervals.first?.startSec == 36_000)
        #expect(allCombined.days[day]?.intervals.first?.endSec == 38_700)
        #expect(allCombined.hasMergedOverlaps == true)
        #expect(allCombined.hasEstimatedDuration == false)

        // Week, Month, and Year projections on the SAME day MUST agree to the exact second!
        let weekTime = ExternalParsersLogic.combineAttributedTimeData([
            TimeData(gapMinutes: 10, days: agyDays),
            TimeData(gapMinutes: 10, days: codexDays),
        ]).time
        let yearCacheEntry = YearTimeCachedYear(
            key: YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1),
            perSourceDays: [.antigravity: agyDays, .codex: codexDays],
            sourceAvailability: [.antigravity: .available, .codex: .available]
        )
        let yearAll = YearTimeIntervalCache.project(entry: yearCacheEntry, effectiveSources: [.antigravity, .codex], consumer: .foreground)
        let yearCodex = YearTimeIntervalCache.project(entry: yearCacheEntry, effectiveSources: [.codex], consumer: .foreground)
        #expect(weekTime?.days[day]?.totalSeconds == 2700)
        #expect(yearAll.days[day] == 2700)
        #expect(yearAll.hasMergedOverlaps == true)
        #expect(yearAll.hasEstimatedDuration == false)
        #expect(yearCodex.days[day] == 1800)
        #expect(yearCodex.hasMergedOverlaps == false)

        // Legacy archive day without intervals falls back to capped sum/max AND flags hasEstimatedDuration = true
        let legacyNoIntervals: [String: DayTimeUsage] = [
            day: DayTimeUsage(intervals: [], totalSeconds: 3600)
        ]
        let mixedLegacy = ExternalParsersLogic.combineAttributedTimeDays([legacyNoIntervals, codexDays])
        #expect(mixedLegacy.days[day]?.totalSeconds == 5400)
        #expect(mixedLegacy.hasEstimatedDuration == true)

        // 86,400s cap when two legacy interval-less sources exceed 24h
        let hugeA: [String: DayTimeUsage] = [day: DayTimeUsage(intervals: [], totalSeconds: 50_000)]
        let hugeB: [String: DayTimeUsage] = [day: DayTimeUsage(intervals: [], totalSeconds: 50_000)]
        let capped = ExternalParsersLogic.combineAttributedTimeDays([hugeA, hugeB])
        #expect(capped.days[day]?.totalSeconds == 86_400)
        #expect(capped.hasEstimatedDuration == true)
    }

    @Test("Stage 3 P1-01/P0-07/P1-03/P1-07/P0-06: strict unrounded conservation, local-only workspace cost, single-record estimation & per-day model sources")
    func stage3DeepConservationWorkspaceEstimationAndDailySources() {
        // 1. P1-01: Single unrounded denominator ($0.00006 + $0.00006 = $0.00012 -> exact 50%/50%, reject $0.0001 rounded Hero!)
        let tinyA = PeriodUsage(
            cost: 0.00006,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 0.00006, messages: 1, inputTokens: 100, outputTokens: 0)],
            totalMessages: 1,
            totalTokens: 100
        )
        let tinyB = PeriodUsage(
            cost: 0.00006,
            models: [ModelUsage(id: "gpt_astra", name: "GPT Astra", cost: 0.00006, messages: 1, inputTokens: 100, outputTokens: 0)],
            totalMessages: 1,
            totalTokens: 100
        )
        let (tinyHero, tinyBd) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .antigravity, period: tinyA, isAvailable: true),
            .init(source: .codex, period: tinyB, isAvailable: true),
        ])
        #expect(abs(tinyHero.cost - 0.00012) <= 1e-12)
        #expect(abs(tinyBd.totalCostUSD - 0.00012) <= 1e-12)
        #expect(tinyBd.isConserved(against: tinyHero))
        #expect(abs((tinyBd.costFraction(for: .antigravity) ?? 0) - 0.5) <= 1e-12)
        #expect(abs((tinyBd.costFraction(for: .codex) ?? 0) - 0.5) <= 1e-12)
        let prematurelyRoundedHero = PeriodUsage(cost: 0.0001, models: tinyHero.models, totalMessages: 2, totalTokens: 200)
        #expect(!tinyBd.isConserved(against: prematurelyRoundedHero))

        // 2. P0-07: Single-source multi-device workspace truncation + unattributed remote cost + localWorkspaceCostByName excludes remote dollars!
        let localOnly = PeriodUsage(
            cost: 10.0,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 2, inputTokens: 10_000, outputTokens: 0)],
            totalMessages: 2,
            totalTokens: 10_000,
            workspaces: [WorkspaceUsage(name: "RepoX", cost: 10.0, tokens: 10_000, sessions: 2)]
        )
        let localPlusRemote = PeriodUsage(
            cost: 18.0,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 18.0, messages: 4, inputTokens: 18_000, outputTokens: 0)],
            totalMessages: 4,
            totalTokens: 18_000,
            workspaces: [
                WorkspaceUsage(name: "RepoX", cost: 15.0, tokens: 15_000, sessions: 3), // $10 local + $5 remote
                WorkspaceUsage(name: "RemoteOnly", cost: 3.0, tokens: 3_000, sessions: 1),
            ]
        )
        let (_, multiDevUnattrBd) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(
                source: .antigravity,
                period: localPlusRemote,
                localPeriod: localOnly,
                isAvailable: true,
                hasRemoteData: true,
                contributingRemoteDeviceIds: ["peer-macbook"],
                contributingDeviceCount: 2,
                isWorkspaceTop5Truncated: false,
                hasUnattributedRemoteWorkspaceCost: true
            )
        ])
        #expect(multiDevUnattrBd.workspaceAttributionIsTop5Truncated == false)
        #expect(multiDevUnattrBd.workspaceSharesAreApproximate == true)
        #expect(multiDevUnattrBd.contributingRemoteDeviceCount == 1)
        #expect(abs((multiDevUnattrBd.localWorkspaceCost(forName: "RepoX") ?? -1) - 10.0) <= 1e-9)
        #expect(multiDevUnattrBd.localWorkspaceCost(forName: "RemoteOnly") == nil)

        // Single-source multi-device WITH top-5 truncation MUST also set workspaceAttributionIsTop5Truncated == true!
        let (_, multiDevTruncBd) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(
                source: .antigravity,
                period: localPlusRemote,
                localPeriod: localOnly,
                isAvailable: true,
                hasRemoteData: true,
                contributingRemoteDeviceIds: ["peer-macbook"],
                contributingDeviceCount: 2,
                isWorkspaceTop5Truncated: true,
                hasUnattributedRemoteWorkspaceCost: false
            )
        ])
        #expect(multiDevTruncBd.workspaceAttributionIsTop5Truncated == true)
        #expect(multiDevTruncBd.workspaceSharesAreApproximate == true)

        // 3. P1-03: Single-record legacy interval-less day + interval-shortfall day -> estimatedDayKeys, scoped strictly by period!
        let dec01Legacy: [String: DayTimeUsage] = [
            "2026-12-01": DayTimeUsage(intervals: [], totalSeconds: 3600),
            "2026-12-22": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 37_800, model: "carbon")], totalSeconds: 1800),
        ]
        let singleRes = ExternalParsersLogic.combineAttributedTimeDays([dec01Legacy])
        #expect(singleRes.hasEstimatedDuration == true)
        #expect(singleRes.estimatedDayKeys == ["2026-12-01"])
        #expect(singleRes.hasEstimates(in: ["2026-12-01", "2026-12-02"]) == true)
        // Dec 21–27 week has ZERO estimated days — Dec 1 legacy day MUST NOT leak into late-December week!
        #expect(singleRes.hasEstimates(in: ["2026-12-21", "2026-12-22", "2026-12-23", "2026-12-24", "2026-12-25", "2026-12-26", "2026-12-27"]) == false)

        // Shortfall single record (intervals union = 1200s < totalSeconds = 3600s) is also marked estimated!
        let shortfall = ExternalParsersLogic.combineAttributedTimeDays([[
            "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 1200)], totalSeconds: 3600)
        ]])
        #expect(shortfall.estimatedDayKeys == ["2026-12-10"])
        #expect(shortfall.hasEstimatedDuration == true)

        // 4. P1-07: Per-day dailyModelSources preserves exact contributing source per (dayKey, modelId)
        let claudeDay1 = DailyUsage(
            dateString: "2026-12-14", day: 14, cost: 2.0, totalTokens: 2_000,
            models: [ModelUsage(id: "external_other", name: "Other", cost: 2.0, messages: 1, inputTokens: 2_000, outputTokens: 0)]
        )
        let codexDay2 = DailyUsage(
            dateString: "2026-12-15", day: 15, cost: 3.0, totalTokens: 3_000,
            models: [ModelUsage(id: "external_other", name: "Other", cost: 3.0, messages: 1, inputTokens: 3_000, outputTokens: 0)]
        )
        let (_, dailyModelSources) = ExternalParsersLogic.combineAttributedDailyBreakdowns([
            (source: .claudeCode, daily: [claudeDay1]),
            (source: .codex, daily: [codexDay2]),
        ])
        #expect(dailyModelSources["2026-12-14"]?["external_other"] == [.claudeCode])
        #expect(dailyModelSources["2026-12-15"]?["external_other"] == [.codex])

        // 5. P0-06: Unified authoritative local day time merges pruned morning archive + live afternoon scan
        let archivedMorning = DayTimeUsage(
            intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 10 * 3600, model: "carbon")],
            totalSeconds: 3600
        )
        let scannedAfternoon = DayTimeUsage(
            intervals: [ActiveInterval(startSec: 14 * 3600, endSec: 15 * 3600, model: "carbon")],
            totalSeconds: 3600
        )
        let auth = ExternalParsersLogic.selectAuthoritativeLocalDayTime(scanned: scannedAfternoon, archived: archivedMorning)
        #expect(auth?.totalSeconds == 7200)
        #expect(auth?.intervals.count == 2)
    }

    @Test("Stage 3 R2 M6: Single-source multi-day Top-5 coverage gap vs final display Top-5 & same-basename ambiguous local repo exclusion")
    func stage3R2SingleSourceMultiDayTop5GapAndAmbiguousLocalRepoExclusion() throws {
        // 1. Single-source multi-day Top-5 drop (Mon X $10; Tue A..E $2 each + dropped X $1 = $11 -> Hero $21, known X $10 != true $11!)
        let mon = DailyUsage(
            dateString: "2026-12-07", day: 7, cost: 10.0, totalTokens: 10_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 1, inputTokens: 10_000, outputTokens: 0)],
            workspaces: [WorkspaceUsage(name: "X", cost: 10.0, tokens: 10_000, sessions: 1)]
        )
        let tue = DailyUsage(
            dateString: "2026-12-08", day: 8, cost: 11.0, totalTokens: 11_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 11.0, messages: 6, inputTokens: 11_000, outputTokens: 0)],
            workspaces: [
                WorkspaceUsage(name: "A", cost: 2.0, tokens: 2_000, sessions: 1),
                WorkspaceUsage(name: "B", cost: 2.0, tokens: 2_000, sessions: 1),
                WorkspaceUsage(name: "C", cost: 2.0, tokens: 2_000, sessions: 1),
                WorkspaceUsage(name: "D", cost: 2.0, tokens: 2_000, sessions: 1),
                WorkspaceUsage(name: "E", cost: 2.0, tokens: 2_000, sessions: 1),
            ]
        )
        #expect(ExternalParsersLogic.dailyListHasWorkspaceCoverageGap([mon, tue]) == true)
        let mergedSingleSource = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces([mon, tue])
        let (heroGap, bdGap) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(
                source: .antigravity,
                period: mergedSingleSource,
                localPeriod: mergedSingleSource,
                isAvailable: true,
                hasRemoteData: false,
                isWorkspaceTop5Truncated: true,
                hasWorkspaceDroppedRowsBeforeMerge: true
            )
        ])
        #expect(abs(heroGap.cost - 21.0) <= 1e-9)
        #expect(bdGap.workspaceAttributionIsTop5Truncated == true)
        #expect(bdGap.workspaceSharesAreApproximate == true)
        #expect(bdGap.localWorkspaceCostIsIncomplete == true)
        #expect(bdGap.localWorkspaceCost(forName: "X") == nil)

        // 2. Single-day Top-5 is "final display Top-5" (NO pre-merge drop) -> exact Hero % & exact local cost for displayed top-5!
        #expect(ExternalParsersLogic.dailyListHasWorkspaceCoverageGap([tue]) == false)
        let singleDayPeriod = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces([tue])
        let (_, bdSingleDay) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(
                source: .antigravity,
                period: singleDayPeriod,
                localPeriod: singleDayPeriod,
                isAvailable: true,
                hasRemoteData: false,
                isWorkspaceTop5Truncated: true,
                hasWorkspaceDroppedRowsBeforeMerge: false
            )
        ])
        #expect(bdSingleDay.workspaceSharesAreApproximate == false)
        #expect(bdSingleDay.localWorkspaceCostIsIncomplete == false)
        #expect(abs((bdSingleDay.localWorkspaceCost(forName: "A") ?? 0) - 2.0) <= 1e-9)

        // 3. Same-basename two distinct local repo paths (/work/App & /personal/App) across single OR multiple sources -> excluded from Git $/commit!
        let agyPeriod = PeriodUsage(
            cost: 15.0,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 15.0, messages: 2, inputTokens: 15_000, outputTokens: 0)],
            totalMessages: 2, totalTokens: 15_000,
            workspaces: [
                WorkspaceUsage(name: "App", cost: 10.0, tokens: 10_000, sessions: 1),
                WorkspaceUsage(name: "CoreLib", cost: 5.0, tokens: 5_000, sessions: 1),
            ]
        )
        let cdxPeriod = PeriodUsage(
            cost: 8.0,
            models: [ModelUsage(id: "gpt_astra", name: "GPT Astra", cost: 8.0, messages: 1, inputTokens: 8_000, outputTokens: 0)],
            totalMessages: 1, totalTokens: 8_000,
            workspaces: [WorkspaceUsage(name: "App", cost: 8.0, tokens: 8_000, sessions: 1)]
        )
        let (_, bdAmbig) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(
                source: .antigravity,
                period: agyPeriod,
                localPeriod: agyPeriod,
                isAvailable: true,
                localWorkspaceDistinctPathsByName: ["App": ["/work/App"], "CoreLib": ["/work/CoreLib"]]
            ),
            .init(
                source: .codex,
                period: cdxPeriod,
                localPeriod: cdxPeriod,
                isAvailable: true,
                localWorkspaceDistinctPathsByName: ["App": ["/personal/App"]]
            ),
        ])
        #expect(bdAmbig.ambiguousLocalWorkspaceNames == ["App"])
        #expect(bdAmbig.localWorkspaceCost(forName: "App") == nil)
        #expect(abs((bdAmbig.localWorkspaceCost(forName: "CoreLib") ?? 0) - 5.0) <= 1e-9)

        // 4. WorkspaceGitOutcome backwards-compatible Codable decode + explicit isAmbiguousRepoName round-trip
        let legacyOutcomeJSON = """
        {"workspaceName":"App","status":"gitRepo","commitCount":4,"insertions":100,"deletions":20,"hasUncommittedChanges":false}
        """
        let decodedLegacy = try JSONDecoder().decode(WorkspaceGitOutcome.self, from: Data(legacyOutcomeJSON.utf8))
        #expect(decodedLegacy.isAmbiguousRepoName == false)
        let ambigOutcome = WorkspaceGitOutcome(
            workspaceName: "App", status: .gitRepo, commitCount: 4, insertions: 100, deletions: 20, hasUncommittedChanges: false, isAmbiguousRepoName: true
        )
        let roundTrip = try JSONDecoder().decode(WorkspaceGitOutcome.self, from: JSONEncoder().encode(ambigOutcome))
        #expect(roundTrip.isAmbiguousRepoName == true)
        #expect(roundTrip.hasVerifiedMatchingRepoRoot == true)
    }

    @Test("Stage 3 R3 P0-07: UsageSourceBreakdown exposes in-memory localWorkspacePathsByName & WorkspaceGitOutcome.hasVerifiedMatchingRepoRoot Codable")
    func stage3R3LocalWorkspacePathsAndVerifiedGitRootCodable() throws {
        let cdxPeriod = PeriodUsage(
            cost: 14.0,
            models: [ModelUsage(id: "gpt_astra", name: "GPT Astra", cost: 14.0, messages: 2, inputTokens: 14_000, outputTokens: 0)],
            totalMessages: 2, totalTokens: 14_000,
            workspaces: [WorkspaceUsage(name: "App", cost: 14.0, tokens: 14_000, sessions: 1)]
        )
        let (_, bdRaw) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(
                source: .codex,
                period: cdxPeriod,
                localPeriod: cdxPeriod,
                isAvailable: true,
                localWorkspaceDistinctPathsByName: ["App": ["/tmp/repoA/App"]]
            ),
        ])
        let bd = bdRaw.withDailyModelSources(["2026-12-15": ["gpt_astra": [.codex]]])
        #expect(bd.localWorkspacePathsByName == ["App": ["/tmp/repoA/App"]])

        let legacyJSON = """
        {"workspaceName":"App","status":"gitRepo","commitCount":7,"insertions":50,"deletions":10,"hasUncommittedChanges":false}
        """
        let legacyDecoded = try JSONDecoder().decode(WorkspaceGitOutcome.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.hasVerifiedMatchingRepoRoot == true)

        let unverified = WorkspaceGitOutcome(
            workspaceName: "App", status: .nonGitDirectory, commitCount: 0, insertions: 0, deletions: 0,
            hasUncommittedChanges: false, isAmbiguousRepoName: false, hasVerifiedMatchingRepoRoot: false
        )
        let decodedUnverified = try JSONDecoder().decode(WorkspaceGitOutcome.self, from: JSONEncoder().encode(unverified))
        #expect(decodedUnverified.hasVerifiedMatchingRepoRoot == false)
    }

    @Test("Stage 3 R4 M6: NativeScanReport and ExternalSourceScanReport isolate per-day workspacePathsByDay across Today/Week/Month ranges")
    func stage3R4PerDayWorkspacePathsIsolation() {
        let day1 = DailyUsage(
            dateString: "2026-04-02", day: 2, cost: 10.0, totalTokens: 10_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 1, inputTokens: 10_000, outputTokens: 0)],
            workspaces: [WorkspaceUsage(name: "App", cost: 10.0, tokens: 10_000, sessions: 1)]
        )
        let day2 = DailyUsage(
            dateString: "2026-04-15", day: 15, cost: 6.0, totalTokens: 6_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 6.0, messages: 1, inputTokens: 6_000, outputTokens: 0)],
            workspaces: [WorkspaceUsage(name: "App", cost: 6.0, tokens: 6_000, sessions: 1)]
        )
        let period = PeriodUsage(
            cost: 16.0,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 16.0, messages: 2, inputTokens: 16_000, outputTokens: 0)],
            totalMessages: 2, totalTokens: 16_000,
            workspaces: [WorkspaceUsage(name: "App", cost: 16.0, tokens: 16_000, sessions: 2)]
        )
        let byDay: [String: [String: Set<String>]] = [
            "2026-04-02": ["App": ["/tmp/repoB/App"]],
            "2026-04-15": ["App": ["/tmp/repoA/App"]],
        ]

        let nativeRep = NativeScanReport(
            period: period,
            dailyBreakdown: [day1, day2],
            time: TimeData(gapMinutes: 10, days: [:]),
            workspaceDistinctPathsByName: ["App": ["/tmp/repoB/App", "/tmp/repoA/App"]],
            workspacePathsByDay: byDay
        )
        // Today (2026-04-15) sees ONLY repoA (NOT repoB from earlier in the month)!
        #expect(nativeRep.workspacePaths(forDayRange: "2026-04-15", endDayKey: "2026-04-15") == ["App": ["/tmp/repoA/App"]])
        // Week (2026-04-13..2026-04-19) sees ONLY repoA!
        #expect(nativeRep.workspacePaths(forDayRange: "2026-04-13", endDayKey: "2026-04-19") == ["App": ["/tmp/repoA/App"]])
        // Full Month (2026-04-01..2026-04-15) sees BOTH repoA and repoB -> ambiguous in Month scope only!
        #expect(nativeRep.workspacePaths(forDayRange: "2026-04-01", endDayKey: "2026-04-15") == ["App": ["/tmp/repoA/App", "/tmp/repoB/App"]])

        let extRep = ExternalSourceScanReport(
            source: .codex,
            period: period,
            allDays: [day1, day2],
            time: TimeData(gapMinutes: 10, days: [:]),
            hasAnyLocalData: true,
            workspaceDistinctPathsByName: ["App": ["/tmp/repoB/App", "/tmp/repoA/App"]],
            workspacePathsByDay: byDay
        )
        #expect(extRep.workspacePaths(forDayRange: "2026-04-15", endDayKey: "2026-04-15") == ["App": ["/tmp/repoA/App"]])
        #expect(extRep.workspacePaths(forDayRange: "2026-04-01", endDayKey: "2026-04-15") == ["App": ["/tmp/repoA/App", "/tmp/repoB/App"]])
    }
}
