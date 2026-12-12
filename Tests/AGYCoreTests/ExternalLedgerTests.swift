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
}
