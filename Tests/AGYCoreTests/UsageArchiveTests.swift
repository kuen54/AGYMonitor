import Foundation
import Testing
@testable import AGYCore

@Suite("Core_UsageArchive")
struct UsageArchiveTests {

    @Test("Monotonic mergeDay never lowers archived tokens or costs after transcript cleanup")
    func monotonicTokenMerge() {
        var archive = UsageArchiveData()

        let fullDay = DailyUsage(
            dateString: "2026-11-10",
            day: 10,
            cost: 12.5,
            totalTokens: 50_000,
            models: [
                ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 8, inputTokens: 10_000, outputTokens: 2_000, cacheRead: 28_000),
                ModelUsage(id: "claude", name: "Claude", cost: 2.5, messages: 2, inputTokens: 4_000, outputTokens: 1_000, cacheRead: 5_000),
            ]
        )
        let changed1 = UsageArchiveLogic.mergeDaily([fullDay], into: &archive)
        #expect(changed1 == ["2026-11-10"])

        // Simulate partial post-cleanup scan with fewer tokens: MUST NOT regress!
        let partialDay = DailyUsage(
            dateString: "2026-11-10",
            day: 10,
            cost: 3.0,
            totalTokens: 8_000,
            models: [
                ModelUsage(id: "carbon", name: "Carbon", cost: 3.0, messages: 2, inputTokens: 3_000, outputTokens: 500, cacheRead: 4_500),
            ]
        )
        let changed2 = UsageArchiveLogic.mergeDaily([partialDay], into: &archive)
        #expect(changed2.isEmpty)

        let reconstructed = UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "2026-11")
        #expect(reconstructed.count == 1)
        #expect(reconstructed[0].totalTokens == 50_000)
        #expect(abs(reconstructed[0].cost - 12.5) < 1e-6)
        #expect(reconstructed[0].models.map(\.id) == ["carbon", "claude"])
    }

    @Test("Active time and year-seconds merges are monotonic and preserve interval detail")
    func monotonicTimeMerge() {
        var archive = UsageArchiveData()

        let td = TimeData(gapMinutes: 10, days: [
            "2026-11-16": DayTimeUsage(
                intervals: [ActiveInterval(startSec: 3600, endSec: 7200, model: "carbon")],
                totalSeconds: 3600
            ),
            "0001-01-01": DayTimeUsage(intervals: [], totalSeconds: 500),
        ])
        let changedTime = UsageArchiveLogic.mergeTime(td, into: &archive)
        #expect(changedTime == ["2026-11-16"])
        #expect(archive.days["0001-01-01"] == nil)

        // Smaller year-seconds does not lower stored seconds; larger bumps seconds while keeping intervals
        let unchanged = UsageArchiveLogic.mergeYearSeconds(["2026-11-16": 1200], into: &archive)
        #expect(unchanged.isEmpty)

        let bumped = UsageArchiveLogic.mergeYearSeconds(["2026-11-16": 5400, "2026-11-15": 1800], into: &archive)
        #expect(bumped == ["2026-11-16", "2026-11-15"])

        let timeOverlay = UsageArchiveLogic.timeDays(archive, yearMonth: "2026-11")
        #expect(timeOverlay["2026-11-16"]?.totalSeconds == 5400)
        #expect(timeOverlay["2026-11-16"]?.intervals.count == 1)
        #expect(timeOverlay["2026-11-15"]?.totalSeconds == 1800)
        #expect(timeOverlay["2026-11-15"]?.intervals.isEmpty == true)

        let yearSecs = UsageArchiveLogic.yearSeconds(archive, year: 2026)
        #expect(yearSecs == ["2026-11-16": 5400, "2026-11-15": 1800])
    }

    @Test("UsageArchiveLogic rejects 'unknown' and malformed day keys on merge and read")
    func rejectsMalformedDayKeys() {
        var archive = UsageArchiveData()

        let bogusModel = ModelUsage(id: "carbon", name: "Carbon", cost: 1.0, messages: 1, inputTokens: 100, outputTokens: 20)
        let bogusDays = [
            DailyUsage(dateString: "unknown", day: 1, cost: 1.0, totalTokens: 120, models: [bogusModel]),
            DailyUsage(dateString: "../2026-11", day: 1, cost: 1.0, totalTokens: 120, models: [bogusModel]),
            DailyUsage(dateString: "2026-02-30", day: 30, cost: 1.0, totalTokens: 120, models: [bogusModel]),
            DailyUsage(dateString: "2026-11-05", day: 5, cost: 1.0, totalTokens: 120, models: [bogusModel]),
        ]
        let changed = UsageArchiveLogic.mergeDaily(bogusDays, into: &archive)
        #expect(changed == ["2026-11-05"])
        #expect(Array(archive.days.keys) == ["2026-11-05"])

        let td = TimeData(gapMinutes: 10, days: [
            "unknown": DayTimeUsage(intervals: [], totalSeconds: 120),
            "2026-11-31": DayTimeUsage(intervals: [], totalSeconds: 120),
            "2026-11-05": DayTimeUsage(intervals: [], totalSeconds: 120),
        ])
        #expect(UsageArchiveLogic.mergeTime(td, into: &archive) == ["2026-11-05"])
        #expect(UsageArchiveLogic.mergeYearSeconds(["unknown": 500, "9999-01-01": 500], into: &archive).isEmpty)

        // Even if corrupted keys were injected directly into UsageArchiveData, reads filter them out
        archive.days["unknown"] = ArchivedDay(models: ["carbon": ArchivedModel(inputTokens: 10, outputTokens: 10, cacheRead: 0, cacheWrite: 0, messages: 1, cost: 0.1)], timeSeconds: 300)
        archive.days["2026-11-xx"] = ArchivedDay(models: ["carbon": ArchivedModel(inputTokens: 10, outputTokens: 10, cacheRead: 0, cacheWrite: 0, messages: 1, cost: 0.1)], timeSeconds: 300)
        #expect(UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "2026-11").map(\.dateString) == ["2026-11-05"])
        #expect(UsageArchiveLogic.dailyBreakdown(archive, yearMonth: "unknown").isEmpty)
        #expect(Array(UsageArchiveLogic.timeDays(archive, yearMonth: "2026-11").keys) == ["2026-11-05"])
        #expect(UsageArchiveLogic.yearSeconds(archive, year: 2026) == ["2026-11-05": 120])
        #expect(UsageArchiveLogic.yearSeconds(archive, year: 9999).isEmpty)
    }

    @Test("ArchivedDay preserves cacheCliffs/cacheCliffCost monotonically and decodes legacy shards losslessly")
    func archiveCacheCliffsMonotonicAndLegacyDecode() throws {
        // 1. Legacy v3 archive JSON without cacheCliffs / cacheCliffCost fields decodes with 0 / 0.0 defaults
        let legacyJSON = """
        {
          "schemaVersion": 3,
          "days": {
            "2026-11-10": {
              "models": {
                "carbon": {
                  "inputTokens": 1000, "outputTokens": 200, "cacheRead": 5000, "cacheWrite": 0, "messages": 2, "cost": 1.5
                }
              },
              "timeSeconds": 900
            }
          }
        }
        """
        var archive = try JSONDecoder().decode(UsageArchiveData.self, from: Data(legacyJSON.utf8))
        #expect(archive.schemaVersion == UsageArchiveData.currentSchema)
        #expect(archive.days["2026-11-10"]?.cacheCliffs == 0)
        #expect(archive.days["2026-11-10"]?.cacheCliffCost == 0.0)

        // 2. Merging a day with cache cliffs updates archive monotonically
        let cliffDay = DailyUsage(
            dateString: "2026-11-10", day: 10, cost: 4.0, totalTokens: 200_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 4.0, messages: 5, inputTokens: 100_000, outputTokens: 2_000, cacheRead: 98_000)],
            cacheCliffs: 3, cacheCliffCost: 1.75
        )
        #expect(UsageArchiveLogic.mergeDaily([cliffDay], into: &archive) == ["2026-11-10"])

        // 3. Post-cleanup partial scan with 0 cliffs MUST NOT regress stored cliff stats
        let lowerDay = DailyUsage(
            dateString: "2026-11-10", day: 10, cost: 1.0, totalTokens: 5_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 1.0, messages: 1, inputTokens: 2_000, outputTokens: 500, cacheRead: 2_500)],
            cacheCliffs: 0, cacheCliffCost: 0.0
        )
        #expect(UsageArchiveLogic.mergeDaily([lowerDay], into: &archive).isEmpty)

        // 4. Reconstructed dailyBreakdown preserves cacheCliffs & cacheCliffCost across Codable round-trip
        let roundTripped = try JSONDecoder().decode(UsageArchiveData.self, from: try JSONEncoder().encode(archive))
        let days = UsageArchiveLogic.dailyBreakdown(roundTripped, yearMonth: "2026-11")
        #expect(days.count == 1)
        #expect(days[0].cacheCliffs == 3)
        #expect(abs(days[0].cacheCliffCost - 1.75) < 1e-6)
    }

    @Test("Schema v6 losslessly migrates v2, v3, and v4 shards and merges workspaces monotonically")
    func schemaV6MigrationAndMonotonicWorkspaces() throws {
        // 1. Legacy v2 flat shard migrates losslessly to Schema v6
        let legacyV2JSON = """
        {
          "schemaVersion": 2,
          "days": {
            "2026-10-01": {
              "models": {
                "flash": {"inputTokens": 500, "outputTokens": 100, "cacheRead": 0, "cacheWrite": 0, "messages": 1, "cost": 0.05}
              },
              "timeSeconds": 600
            }
          }
        }
        """
        let fromV2 = try JSONDecoder().decode(UsageArchiveData.self, from: Data(legacyV2JSON.utf8))
        #expect(fromV2.schemaVersion == UsageArchiveData.currentSchema)
        #expect(fromV2.days(for: .antigravity)["2026-10-01"]?.totalTokens == 600)
        #expect(fromV2.days(for: .antigravity)["2026-10-01"]?.workspaces == nil)

        // 2. Schema v4 multi-source shard migrates losslessly to Schema v6 preserving all sources
        let legacyV4JSON = """
        {
          "schemaVersion": 4,
          "sources": {
            "antigravity": {
              "2026-11-12": {
                "models": {
                  "carbon": {"inputTokens": 1000, "outputTokens": 500, "cacheRead": 2000, "cacheWrite": 0, "messages": 3, "cost": 1.2}
                },
                "timeSeconds": 1800,
                "timeIntervals": [[36000, 37800, "carbon"]],
                "cacheCliffs": 1,
                "cacheCliffCost": 0.3
              }
            },
            "codex": {
              "2026-11-12": {
                "models": {
                  "gpt_sol": {"inputTokens": 800, "outputTokens": 200, "cacheRead": 1000, "cacheWrite": 0, "messages": 2, "cost": 0.9}
                },
                "timeSeconds": 900,
                "timeIntervals": [[37200, 38100, "gpt_sol"]]
              }
            }
          }
        }
        """
        var archive = try JSONDecoder().decode(UsageArchiveData.self, from: Data(legacyV4JSON.utf8))
        #expect(archive.schemaVersion == UsageArchiveData.currentSchema)
        #expect(archive.days(for: .antigravity)["2026-11-12"]?.totalCost == 1.2)
        #expect(archive.days(for: .codex)["2026-11-12"]?.totalCost == 0.9)
        #expect(archive.days(for: .antigravity)["2026-11-12"]?.workspaces == nil)

        // 3. Monotonic workspace merge & sorted reconstruction (cost desc, tokens desc, sessions desc, name asc)
        let richDay = DailyUsage(
            dateString: "2026-11-12", day: 12, cost: 5.0, totalTokens: 50_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 5.0, messages: 5, inputTokens: 10_000, outputTokens: 2_000, cacheRead: 38_000)],
            workspaces: [
                WorkspaceUsage(name: "Beta", cost: 1.5, tokens: 15_000, sessions: 2),
                WorkspaceUsage(name: "Alpha", cost: 3.5, tokens: 35_000, sessions: 4),
            ]
        )
        #expect(UsageArchiveLogic.mergeDaily([richDay], into: &archive, for: .antigravity) == ["2026-11-12"])

        // Partial scan with smaller workspace numbers must NOT regress archived workspaces
        let shrunkenDay = DailyUsage(
            dateString: "2026-11-12", day: 12, cost: 1.0, totalTokens: 10_000,
            models: [ModelUsage(id: "carbon", name: "Carbon", cost: 1.0, messages: 1, inputTokens: 2_000, outputTokens: 500, cacheRead: 7_500)],
            workspaces: [
                WorkspaceUsage(name: "Alpha", cost: 0.5, tokens: 5_000, sessions: 1),
            ]
        )
        #expect(UsageArchiveLogic.mergeDaily([shrunkenDay], into: &archive, for: .antigravity).isEmpty)

        // Codable round-trip preserves workspaces sorted by cost desc
        let encoded = try JSONEncoder().encode(archive)
        let decoded = try JSONDecoder().decode(UsageArchiveData.self, from: encoded)
        #expect(decoded.schemaVersion == UsageArchiveData.currentSchema)
        let agyDays = UsageArchiveLogic.dailyBreakdown(decoded, yearMonth: "2026-11", sources: [.antigravity])
        #expect(agyDays.count == 1)
        #expect(agyDays[0].workspaces.map(\.name) == ["Alpha", "Beta"])
        #expect(abs(agyDays[0].workspaces[0].cost - 3.5) < 1e-6)
        #expect(agyDays[0].workspaces[0].tokens == 35_000)
        #expect(agyDays[0].workspaces[0].sessions == 4)
    }

    @Test("v5 migration preserves mixed revision days, reclassifies TER/LUN and corrects same-device costs once")
    func rebuildPricingWithoutDoubleCounting() throws {
        let legacy = """
        {"schemaVersion":5,"sources":{"codex":{
          "2026-12-01":{"models":{"gpt_sol":{"inputTokens":100,"outputTokens":0,"cacheRead":0,"cacheWrite":0,"messages":2,"cost":12}},
          "timeSeconds":100,"timeIntervals":[[100,200,"gpt_sol"]],"cacheCliffs":1,"cacheCliffCost":3,
          "workspaces":{"App":{"cost":12,"sessions":1,"tokens":100}}},
          "2026-12-02":{"models":{"gpt_sol":{"inputTokens":20,"outputTokens":0,"cacheRead":0,"cacheWrite":0,"messages":1,"cost":4}}}
        }}}
        """
        let old = try JSONDecoder().decode(UsageArchiveData.self, from: Data(legacy.utf8))
        #expect(old.schemaVersion == UsageArchiveData.currentSchema)
        let key = "2026-12-01"
        #expect(old.earliestRebuildDay(for: .codex) == key)
        var archive = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(old))
        #expect(archive == old)
        let previous = try #require(archive.sources[.codex]?[key])
        #expect(previous.pricingRevision == 0 && previous.workspaces?["App"]?.cost == 12)
        let terra = ModelUsage(id: "gpt-5.6-terra", name: "Terra", cost: 2, messages: 1, inputTokens: 60, outputTokens: 0)
        let luna = ModelUsage(id: "gpt-5.6-luna", name: "Luna", cost: 1, messages: 1, inputTokens: 40, outputTokens: 0)
        let partial = DailyUsage(dateString: key, day: 1, cost: 2, totalTokens: 60, models: [terra])
        #expect(!UsageArchiveLogic.mergeDay(partial, into: &archive, for: .codex))
        #expect(archive == old)
        let full = DailyUsage(dateString: key, day: 1, cost: 3, totalTokens: 100, models: [terra, luna],
                              cacheCliffs: 1, cacheCliffCost: 0.5,
                              workspaces: [WorkspaceUsage(name: "App", cost: 3, tokens: 100, sessions: 1)])
        #expect(UsageArchiveLogic.mergeDay(full, into: &archive, for: .codex))
        #expect(!UsageArchiveLogic.mergeDay(full, into: &archive, for: .codex))
        #expect(archive.earliestRebuildDay(for: .codex) == "2026-12-02")
        let rebuilt = try #require(archive.sources[.codex]?[key])
        #expect(rebuilt.pricingRevision == UsageArchiveData.currentPricingRevision)
        #expect(Set(rebuilt.models.keys) == ["gpt_terra", "gpt_luna"])
        #expect(rebuilt.totalCost == 3 && rebuilt.totalTokens == 100)
        #expect(rebuilt.workspaces?["App"]?.cost == 3 && rebuilt.cacheCliffCost == 0.5)
        #expect(rebuilt.timeIntervals == previous.timeIntervals && rebuilt.timeSeconds == 100)
        #expect(archive.sources[.codex]?["2026-12-02"] == old.sources[.codex]?["2026-12-02"])
        let policy = SyncExportPolicy(enabledSources: [.antigravity, .codex])
        let merged = policy.mergeSameDeviceMonth(existing: old, incoming: archive, month: "2026-12")
        #expect(merged == archive)
        #expect(policy.mergeSameDeviceMonth(existing: merged, incoming: old, month: "2026-12") == archive)
        let peers = ["peer": old]
        let totals = MultiDeviceArchiveLogic.dailyBreakdown(local: merged, remoteDevices: peers, yearMonth: "2026-12", sources: [.codex])
        #expect(totals.first?.totalTokens == 200 && totals.first?.cost == 15)
        let times = MultiDeviceArchiveLogic.timeDays(local: merged, remoteDevices: peers, yearMonth: "2026-12", sources: [.codex])
        #expect(times[key]?.totalSeconds == 100)
    }

    @Test("MultiDeviceArchiveLogic sums cross-device usage/workspaces, unions overlapping time, and is symmetric across devices")
    func multiDeviceSumUnionAndSymmetry() {
        // Device A: Mac Studio (AGY + Codex)
        var devA = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            // Cross-month week Monday: Nov 30
            DailyUsage(
                dateString: "2026-11-30", day: 30, cost: 2.0, totalTokens: 20_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 2.0, messages: 3, inputTokens: 5_000, outputTokens: 1_000, cacheRead: 14_000)],
                cacheCliffs: 1, cacheCliffCost: 0.2,
                workspaces: [WorkspaceUsage(name: "SharedRepo", cost: 2.0, tokens: 20_000, sessions: 1)]
            ),
            // Current month day: Dec 02 (same day as Device B!)
            DailyUsage(
                dateString: "2026-12-02", day: 2, cost: 10.0, totalTokens: 100_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 10.0, messages: 6, inputTokens: 20_000, outputTokens: 5_000, cacheRead: 75_000)],
                cacheCliffs: 1, cacheCliffCost: 0.5,
                workspaces: [
                    WorkspaceUsage(name: "SharedRepo", cost: 7.0, tokens: 70_000, sessions: 2),
                    WorkspaceUsage(name: "StudioOnly", cost: 3.0, tokens: 30_000, sessions: 1),
                ]
            ),
        ], into: &devA, for: .antigravity)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-11-30": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 39_600, model: "carbon")], totalSeconds: 3600),
            "2026-12-02": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 39_600, model: "carbon")], totalSeconds: 3600),
        ]), into: &devA, for: .antigravity)
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-02", day: 2, cost: 4.0, totalTokens: 50_000,
                models: [ModelUsage(id: "gpt_sol", name: "GPT Sol", cost: 4.0, messages: 3, inputTokens: 10_000, outputTokens: 2_000, cacheRead: 38_000)],
                workspaces: [WorkspaceUsage(name: "SharedRepo", cost: 4.0, tokens: 50_000, sessions: 1)]
            ),
        ], into: &devA, for: .codex)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-02": DayTimeUsage(intervals: [ActiveInterval(startSec: 37_800, endSec: 41_400, model: "gpt_sol")], totalSeconds: 3600),
        ]), into: &devA, for: .codex)

        // Device B: MacBook Pro (AGY + Claude Code)
        var devB = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            // Cross-month week Monday: Nov 30 (SAME day as Device A!)
            DailyUsage(
                dateString: "2026-11-30", day: 30, cost: 3.0, totalTokens: 30_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 3.0, messages: 4, inputTokens: 8_000, outputTokens: 2_000, cacheRead: 20_000)],
                cacheCliffs: 2, cacheCliffCost: 0.4,
                workspaces: [WorkspaceUsage(name: "SharedRepo", cost: 3.0, tokens: 30_000, sessions: 2)]
            ),
            // Current month day: Dec 02 (smaller than Device A -> must SUM, never MAX!)
            DailyUsage(
                dateString: "2026-12-02", day: 2, cost: 6.0, totalTokens: 60_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 6.0, messages: 4, inputTokens: 12_000, outputTokens: 3_000, cacheRead: 45_000)],
                cacheCliffs: 2, cacheCliffCost: 1.0,
                workspaces: [
                    WorkspaceUsage(name: "SharedRepo", cost: 4.0, tokens: 40_000, sessions: 1),
                    WorkspaceUsage(name: "LaptopOnly", cost: 2.0, tokens: 20_000, sessions: 1),
                ]
            ),
        ], into: &devB, for: .antigravity)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            // Overlaps Device A on Nov 30 (10:30-11:30 overlaps 10:00-11:00 -> 5400s union!)
            "2026-11-30": DayTimeUsage(intervals: [ActiveInterval(startSec: 37_800, endSec: 41_400, model: "carbon")], totalSeconds: 3600),
            // Overlaps Device A on Dec 02 (10:15-11:15 inside 10:00-11:30 -> adds 0s!)
            "2026-12-02": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_900, endSec: 40_500, model: "carbon")], totalSeconds: 3600),
        ]), into: &devB, for: .antigravity)
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-12-02", day: 2, cost: 5.0, totalTokens: 40_000,
                models: [ModelUsage(id: "claude_opus", name: "Claude Opus", cost: 5.0, messages: 2, inputTokens: 8_000, outputTokens: 2_000, cacheRead: 30_000)],
                workspaces: [WorkspaceUsage(name: "LaptopOnly", cost: 5.0, tokens: 40_000, sessions: 2)]
            ),
        ], into: &devB, for: .claudeCode)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            // Disjoint 12:00-12:30 -> +1800s on Dec 02!
            "2026-12-02": DayTimeUsage(intervals: [ActiveInterval(startSec: 43_200, endSec: 45_000, model: "claude_opus")], totalSeconds: 1800),
        ]), into: &devB, for: .claudeCode)

        let allSources: Set<AgentSource> = [.antigravity, .codex, .claudeCode]

        // 1. Historical / Archive unified queries from Device A's perspective vs Device B's perspective MUST BE IDENTICAL!
        let dailyFromA = MultiDeviceArchiveLogic.dailyBreakdown(local: devA, remoteDevices: ["dev-b": devB], yearMonth: "2026-12", sources: allSources)
        let dailyFromB = MultiDeviceArchiveLogic.dailyBreakdown(local: devB, remoteDevices: ["dev-a": devA], yearMonth: "2026-12", sources: allSources)
        #expect(dailyFromA == dailyFromB)
        #expect(dailyFromA.count == 1)
        // Cost summed: 10 + 4 + 6 + 5 = 25.0; Tokens summed: 100k + 50k + 60k + 40k = 250k
        #expect(abs(dailyFromA[0].cost - 25.0) < 1e-6)
        #expect(dailyFromA[0].totalTokens == 250_000)
        #expect(dailyFromA[0].cacheCliffs == 3)
        #expect(abs(dailyFromA[0].cacheCliffCost - 1.5) < 1e-6)
        // Workspaces summed: SharedRepo = 7+4+4 = 15 (160k, 4 sess), LaptopOnly = 2+5 = 7 (60k, 3 sess), StudioOnly = 3 (30k, 1 sess)
        #expect(dailyFromA[0].workspaces.map(\.name) == ["SharedRepo", "LaptopOnly", "StudioOnly"])
        #expect(abs(dailyFromA[0].workspaces[0].cost - 15.0) < 1e-6)
        #expect(dailyFromA[0].workspaces[0].tokens == 160_000)
        #expect(dailyFromA[0].workspaces[0].sessions == 4)
        #expect(abs(dailyFromA[0].workspaces[1].cost - 7.0) < 1e-6)
        #expect(dailyFromA[0].workspaces[1].sessions == 3)

        // 2. Time union: Dec 02 intervals union [36000..41400] (5400s) + [43200..45000] (1800s) = 7200s (NOT 12600s!)
        let timeFromA = MultiDeviceArchiveLogic.timeDays(local: devA, remoteDevices: ["dev-b": devB], yearMonth: "2026-12", sources: allSources)
        let timeFromB = MultiDeviceArchiveLogic.timeDays(local: devB, remoteDevices: ["dev-a": devA], yearMonth: "2026-12", sources: allSources)
        #expect(timeFromA["2026-12-02"]?.totalSeconds == 7200)
        #expect(timeFromB["2026-12-02"]?.totalSeconds == 7200)

        // 3. Year seconds: Nov 30 = 5400s (union!), Dec 02 = 7200s (union!), identical on both devices
        let yearFromA = MultiDeviceArchiveLogic.yearSeconds(local: devA, remoteDevices: ["dev-b": devB], year: 2026, sources: allSources)
        let yearFromB = MultiDeviceArchiveLogic.yearSeconds(local: devB, remoteDevices: ["dev-a": devA], year: 2026, sources: allSources)
        #expect(yearFromA == ["2026-11-30": 5400, "2026-12-02": 7200])
        #expect(yearFromB == yearFromA)

        // 4. Current-month overlay including CROSS-MONTH WEEK (2026-11-30 ... 2026-12-06)
        let localADailyDec = UsageArchiveLogic.dailyBreakdown(devA, yearMonth: "2026-12", sources: allSources)
        let localATimeDecAndWeek = TimeData(
            gapMinutes: 10,
            days: UsageArchiveLogic.timeDays(devA, yearMonth: "2026-11", sources: allSources)
                .merging(UsageArchiveLogic.timeDays(devA, yearMonth: "2026-12", sources: allSources)) { _, r in r }
        )
        let localAToday = UsageParser.mergeDailyUsages(localADailyDec.filter { $0.dateString == "2026-12-02" })
        let localAWeek = UsageParser.mergeDailyUsages(
            UsageArchiveLogic.dailyBreakdown(devA, yearMonth: "2026-11", sources: allSources) + localADailyDec
        )
        let localAMonth = UsageParser.mergeDailyUsages(localADailyDec)

        let localBDailyDec = UsageArchiveLogic.dailyBreakdown(devB, yearMonth: "2026-12", sources: allSources)
        let localBTimeDecAndWeek = TimeData(
            gapMinutes: 10,
            days: UsageArchiveLogic.timeDays(devB, yearMonth: "2026-11", sources: allSources)
                .merging(UsageArchiveLogic.timeDays(devB, yearMonth: "2026-12", sources: allSources)) { _, r in r }
        )
        let localBToday = UsageParser.mergeDailyUsages(localBDailyDec.filter { $0.dateString == "2026-12-02" })
        let localBWeek = UsageParser.mergeDailyUsages(
            UsageArchiveLogic.dailyBreakdown(devB, yearMonth: "2026-11", sources: allSources) + localBDailyDec
        )
        let localBMonth = UsageParser.mergeDailyUsages(localBDailyDec)

        let bundleA = MultiDeviceArchiveLogic.overlayCurrentMonth(
            localDaily: localADailyDec, localTime: localATimeDecAndWeek,
            localToday: localAToday, localWeek: localAWeek, localMonth: localAMonth,
            remoteDevices: ["dev-a": devA, "dev-b": devB], // includes self -> excluded via excludingDeviceIds!
            yearMonth: "2026-12", todayKey: "2026-12-02",
            weekStartKey: "2026-11-30", weekEndKey: "2026-12-06",
            usageSources: allSources, timeSources: allSources,
            excludingDeviceIds: ["dev-a"]
        )
        let bundleB = MultiDeviceArchiveLogic.overlayCurrentMonth(
            localDaily: localBDailyDec, localTime: localBTimeDecAndWeek,
            localToday: localBToday, localWeek: localBWeek, localMonth: localBMonth,
            remoteDevices: ["dev-a": devA, "dev-b": devB],
            yearMonth: "2026-12", todayKey: "2026-12-02",
            weekStartKey: "2026-11-30", weekEndKey: "2026-12-06",
            usageSources: allSources, timeSources: allSources,
            excludingDeviceIds: ["dev-b"]
        )

        // Exact symmetry between Device A and Device B across Today, Week (cross-month!), Month, Daily, and Time!
        #expect(bundleA.today == bundleB.today)
        #expect(bundleA.week == bundleB.week)
        #expect(bundleA.month == bundleB.month)
        #expect(bundleA.dailyBreakdown == bundleB.dailyBreakdown)
        #expect(bundleA.time?.days["2026-11-30"]?.totalSeconds == 5400)
        #expect(bundleB.time?.days["2026-11-30"]?.totalSeconds == 5400)
        #expect(bundleA.time?.days["2026-12-02"]?.totalSeconds == 7200)
        #expect(bundleB.time?.days["2026-12-02"]?.totalSeconds == 7200)

        // Verify cross-month week totals: Nov 30 ($2+$3=$5, 50k) + Dec 02 ($25, 250k) = $30, 300k tokens
        #expect(abs(bundleA.week.cost - 30.0) < 1e-6)
        #expect(bundleA.week.totalTokens == 300_000)
        #expect(bundleA.week.cacheCliffs == 6)
        // SharedRepo across week: Nov 30 ($2+$3=$5) + Dec 02 ($15) = $20, 210k tokens, 7 sessions
        #expect(bundleA.week.workspaces.first?.name == "SharedRepo")
        #expect(abs((bundleA.week.workspaces.first?.cost ?? 0) - 20.0) < 1e-6)
        #expect(bundleA.week.workspaces.first?.tokens == 210_000)
        #expect(bundleA.week.workspaces.first?.sessions == 7)

        // 5. Source filtering isolation: selecting only .claudeCode must show ONLY Device B's Claude Code ($5), zero AGY/Codex bleed
        let claudeOnly = MultiDeviceArchiveLogic.overlayCurrentMonth(
            localDaily: nil, localTime: localATimeDecAndWeek,
            localToday: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
            localWeek: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
            localMonth: PeriodUsage(cost: 0, models: [], totalMessages: 0, totalTokens: 0),
            remoteDevices: ["dev-b": devB],
            yearMonth: "2026-12", todayKey: "2026-12-02",
            weekStartKey: "2026-11-30", weekEndKey: "2026-12-06",
            usageSources: [.claudeCode], timeSources: allSources
        )
        #expect(abs(claudeOnly.today.cost - 5.0) < 1e-6)
        #expect(claudeOnly.today.totalTokens == 40_000)
        #expect(claudeOnly.today.models.map(\.id) == ["claude_opus"])
        #expect(claudeOnly.today.workspaces.map(\.name) == ["LaptopOnly"])
        // Time uses timeSources (allSources) -> still 7200s!
        #expect(claudeOnly.time?.days["2026-12-02"]?.totalSeconds == 7200)
    }

    @Test("MultiDeviceArchiveLogic caps combined time at 86,400s/day and handles interval-less remote days")
    func multiDeviceTimeCapAndIntervalLessDays() {
        var devA = UsageArchiveData()
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-05": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 50_000, model: "carbon")], totalSeconds: 50_000),
            "2026-12-06": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 39_600, model: "carbon")], totalSeconds: 3600),
        ]), into: &devA, for: .antigravity)

        var devB = UsageArchiveData()
        // Interval-less legacy seconds on both days
        UsageArchiveLogic.mergeYearSeconds(["2026-12-05": 50_000, "2026-12-06": 1800], into: &devB, for: .antigravity)

        // 50_000 + 50_000 = 100_000 -> capped at 86_400; 3600 + 1800 = 5400
        let yearSecs = MultiDeviceArchiveLogic.yearSeconds(local: devA, remoteDevices: ["dev-b": devB], year: 2026, sources: [.antigravity])
        #expect(yearSecs["2026-12-05"] == 86_400)
        #expect(yearSecs["2026-12-06"] == 5400)

        // Local live scan days (when archiveHistoryLocally is OFF) also union & cap cleanly
        let localDays: [String: DayTimeUsage] = [
            "2026-12-05": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 50_000, model: "carbon")], totalSeconds: 50_000),
            "2026-12-06": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 39_600, model: "carbon")], totalSeconds: 3600),
        ]
        let combinedYear = MultiDeviceArchiveLogic.combineLocalAndRemoteYearSeconds(
            localDays: localDays,
            remoteDevices: ["dev-b": devB],
            year: 2026,
            sources: [.antigravity]
        )
        #expect(combinedYear == ["2026-12-05": 86_400, "2026-12-06": 5400])
    }

    @Test("Stage 3 Archive + Remote per-source attribution conserves against MultiDeviceArchiveLogic Hero across cross-month weeks and flags legacy time estimates")
    func stage3ArchiveRemoteAttributionConservationAndLegacyEstimate() {
        var devLocal = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-11-30", day: 30, cost: 3.125, totalTokens: 31_250,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 3.125, messages: 2, inputTokens: 20_000, outputTokens: 1_250, cacheRead: 10_000)],
                workspaces: [WorkspaceUsage(name: "CoreApp", cost: 3.125, tokens: 31_250, sessions: 1)]
            ),
            DailyUsage(
                dateString: "2026-12-01", day: 1, cost: 5.5, totalTokens: 55_000,
                models: [ModelUsage(id: "carbon", name: "Carbon", cost: 5.5, messages: 4, inputTokens: 30_000, outputTokens: 5_000, cacheRead: 20_000)],
                workspaces: [WorkspaceUsage(name: "CoreApp", cost: 5.5, tokens: 55_000, sessions: 2)]
            ),
        ], into: &devLocal, for: .antigravity)
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 36_000, endSec: 37_800, model: "carbon")], totalSeconds: 1800)
        ]), into: &devLocal, for: .antigravity)

        var devRemote = UsageArchiveData()
        UsageArchiveLogic.mergeDaily([
            DailyUsage(
                dateString: "2026-11-30", day: 30, cost: 1.875, totalTokens: 18_750,
                models: [ModelUsage(id: "gpt_sol", name: "GPT Sol", cost: 1.875, messages: 2, inputTokens: 10_000, outputTokens: 750, cacheRead: 8_000)],
                workspaces: [WorkspaceUsage(name: "CoreApp", cost: 1.875, tokens: 18_750, sessions: 1)]
            ),
            DailyUsage(
                dateString: "2026-12-01", day: 1, cost: 4.25, totalTokens: 42_500,
                models: [ModelUsage(id: "claude_opus", name: "Claude Opus", cost: 4.25, messages: 3, inputTokens: 20_000, outputTokens: 2_500, cacheRead: 20_000)],
                workspaces: [WorkspaceUsage(name: "RemoteRepo", cost: 4.25, tokens: 42_500, sessions: 1)]
            ),
        ], into: &devRemote, for: .codex)
        // Legacy interval-less remote day on 2026-12-01
        UsageArchiveLogic.mergeYearSeconds(["2026-12-01": 2400], into: &devRemote, for: .codex)

        let remotes = ["dev-remote": devRemote]
        let allSources: Set<AgentSource> = [.antigravity, .codex]

        // Cross-month week (2026-11-30 .. 2026-12-06): per-source combined local+remote inputs
        let agyWeekLocal = ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(
            UsageArchiveLogic.dailyBreakdown(devLocal, yearMonth: "2026-11", sources: [.antigravity])
                + UsageArchiveLogic.dailyBreakdown(devLocal, yearMonth: "2026-12", sources: [.antigravity])
        )
        let agyWeekRemote = MultiDeviceArchiveLogic.remoteDailyInRange(remoteDevices: remotes, startDayKey: "2026-11-30", endDayKey: "2026-12-06", sources: [.antigravity])
        let cdxWeekRemote = MultiDeviceArchiveLogic.remoteDailyInRange(remoteDevices: remotes, startDayKey: "2026-11-30", endDayKey: "2026-12-06", sources: [.codex])

        let (weekHero, weekBreakdown) = ExternalParsersLogic.combineAttributedPeriodUsages([
            .init(source: .antigravity, period: agyWeekLocal, isAvailable: true, hasRemoteData: !agyWeekRemote.isEmpty),
            .init(source: .codex, period: ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(cdxWeekRemote), isAvailable: true, hasRemoteData: !cdxWeekRemote.isEmpty),
        ])

        // Reconcile against MultiDeviceArchiveLogic.overlayCurrentMonth Hero!
        let unifiedBundle = MultiDeviceArchiveLogic.overlayCurrentMonth(
            localDaily: UsageArchiveLogic.dailyBreakdown(devLocal, yearMonth: "2026-12", sources: allSources),
            localTime: TimeData(gapMinutes: 10, days: UsageArchiveLogic.timeDays(devLocal, yearMonth: "2026-12", sources: allSources)),
            localToday: ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(UsageArchiveLogic.dailyBreakdown(devLocal, yearMonth: "2026-12", sources: allSources)),
            localWeek: agyWeekLocal,
            localMonth: ExternalParsersLogic.periodUsageFromDailyPreservingWorkspaces(UsageArchiveLogic.dailyBreakdown(devLocal, yearMonth: "2026-12", sources: allSources)),
            remoteDevices: remotes,
            yearMonth: "2026-12",
            todayKey: "2026-12-01",
            weekStartKey: "2026-11-30",
            weekEndKey: "2026-12-06",
            usageSources: allSources,
            timeSources: allSources
        )

        #expect(weekBreakdown.isConserved(against: weekHero))
        #expect(weekBreakdown.isConserved(against: unifiedBundle.week))
        #expect(weekBreakdown.hasRemoteData == true)
        #expect(abs((weekBreakdown.entry(for: .antigravity)?.costUSD ?? 0) - 8.625) <= 1e-9)
        #expect(abs((weekBreakdown.entry(for: .codex)?.costUSD ?? 0) - 6.125) <= 1e-9)
        #expect(weekBreakdown.orderedKnownSources(forWorkspaceName: "CoreApp") == [.antigravity, .codex])
        #expect(weekBreakdown.orderedKnownSources(forWorkspaceName: "RemoteRepo") == [.codex])

        // Legacy interval-less remote day combined with local interval day marks hasEstimatedDuration == true
        let yearEntry = YearTimeCachedYear(
            key: YearTimeCacheKey(year: 2026, enabledSourcesMask: 3, timeZoneId: "UTC|0|0", archiveRemoteRev: 1),
            perSourceDays: [
                .antigravity: UsageArchiveLogic.timeDays(devLocal, yearMonth: "2026-12", sources: [.antigravity]),
                .codex: [:],
            ],
            sourceAvailability: [.antigravity: .available, .codex: .available],
            remoteDaysBySource: [
                .codex: [[
                    "2026-12-01": DayTimeUsage(intervals: [], totalSeconds: 2400)
                ]]
            ]
        )
        let yearProj = YearTimeIntervalCache.project(entry: yearEntry, effectiveSources: allSources, consumer: .foreground)
        #expect(yearProj.days["2026-12-01"] == 4200)
        #expect(yearProj.hasEstimatedDuration == true)
        #expect(yearProj.hasRemoteData == true)
    }

    @Test("Stage 3 P0-06: archive mergeTime preserves pruned morning intervals & timeDaysInRange matches yearTimeDays across cross-month week")
    func stage3MonotonicArchiveTimeAndCrossMonthRangeConsistency() {
        var archive = UsageArchiveData()
        // Initial scan had morning session 09:00–10:00 on Nov 30 and Dec 1
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-11-30": DayTimeUsage(intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 10 * 3600, model: "carbon")], totalSeconds: 3600),
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 10 * 3600, model: "carbon")], totalSeconds: 3600),
        ]), into: &archive, for: .antigravity)

        // Morning log gets pruned; later live scan only sees afternoon 14:00–15:00 on Dec 1!
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 14 * 3600, endSec: 15 * 3600, model: "carbon")], totalSeconds: 3600),
        ]), into: &archive, for: .antigravity)

        let weekRange = UsageArchiveLogic.timeDaysInRange(archive, startDayKey: "2026-11-30", endDayKey: "2026-12-06", source: .antigravity)
        let yearDays = UsageArchiveLogic.yearTimeDays(archive, year: 2026, source: .antigravity)

        // Both cross-month week range and year archive MUST agree to the exact second and preserve morning + afternoon!
        #expect(weekRange["2026-11-30"]?.totalSeconds == 3600)
        #expect(weekRange["2026-12-01"]?.totalSeconds == 7200)
        #expect(weekRange["2026-12-01"]?.intervals.count == 2)
        #expect(yearDays["2026-11-30"] == weekRange["2026-11-30"])
        #expect(yearDays["2026-12-01"] == weekRange["2026-12-01"])
    }

    @Test("Stage 3 R2 M3: Archive v6->v7 lossless migration, same-TZ union, cross-TZ clean rebuild & un-rescanable legacy estimated retention")
    func stage3R2ArchiveV7MigrationAndTimezoneSafeTimeMerge() throws {
        let v6JSON = """
        {"schemaVersion":6,"sources":{"antigravity":{
          "2026-11-15":{"models":{"carbon":{"inputTokens":1000,"outputTokens":200,"cacheRead":0,"cacheWrite":0,"messages":2,"cost":1.5}},
            "timeSeconds":3600,"timeIntervals":[[32400,36000,"carbon"]],"pricingRevision":2},
          "2026-12-01":{"models":{"carbon":{"inputTokens":2000,"outputTokens":400,"cacheRead":0,"cacheWrite":0,"messages":4,"cost":3.0}},
            "timeSeconds":1800,"timeIntervals":[[36000,37800,"carbon"]],"pricingRevision":2}
        }}}
        """
        var archive = try JSONDecoder().decode(UsageArchiveData.self, from: Data(v6JSON.utf8))
        #expect(archive.schemaVersion == UsageArchiveData.currentSchema)
        #expect(UsageArchiveData.currentSchema == 7)
        #expect(archive.sources[.antigravity]?["2026-11-15"]?.timeZoneId == nil)
        #expect(archive.sources[.antigravity]?["2026-11-15"]?.totalCost == 1.5)

        // 1. Same-TZ (UTC) merge upgrades legacy nil-TZ cleanly then unions morning + afternoon within UTC!
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon")], totalSeconds: 1800)
        ]), into: &archive, for: .antigravity, timeZoneId: utcId)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeZoneId == utcId)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeSeconds == 1800)

        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 14 * 3600, endSec: 14 * 3600 + 1800, model: "carbon")], totalSeconds: 1800)
        ]), into: &archive, for: .antigravity, timeZoneId: utcId)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeSeconds == 3600)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeIntervals?.count == 2)

        // 2. Timezone switch UTC -> Asia/Shanghai with rescanned event (18:00–18:30 local = 10:00–10:30 UTC):
        // UTC-timeline re-bucketing deduplicates 10:00–10:30 UTC against 18:00–18:30 Shanghai (NEVER 5400s!)
        // AND preserves the pruned 14:00–14:30 UTC session migrated to 22:00–22:30 Shanghai (= 3600s, 2 intervals)!
        let shanghaiRescan: [String: DayTimeUsage] = [
            "2026-12-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon")], totalSeconds: 1800)
        ]
        let preMergeDetailed = UsageArchiveLogic.yearTimeDaysDetailed(archive, year: 2026, source: .antigravity)
        let selected = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: shanghaiRescan,
            archived: preMergeDetailed,
            currentTimeZoneId: shanghaiId
        )
        #expect(selected.days["2026-12-01"]?.totalSeconds == 3600)
        #expect(selected.days["2026-12-01"]?.intervals == [
            ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon"),
            ActiveInterval(startSec: 22 * 3600, endSec: 22 * 3600 + 1800, model: "carbon"),
        ])
        #expect(!selected.estimatedDayKeys.contains("2026-12-01"))
        // Un-rescanable pruned legacy nil-TZ day retains duration ONLY as estimated (intervals: [])!
        #expect(selected.days["2026-11-15"]?.totalSeconds == 3600)
        #expect(selected.days["2026-11-15"]?.intervals.isEmpty == true)
        #expect(selected.estimatedDayKeys.contains("2026-11-15"))

        // Persisting the Shanghai rescan migrates the UTC intervals cleanly onto the Shanghai timeline (3600s, 2 intervals, NEVER 5400s)!
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: shanghaiRescan), into: &archive, for: .antigravity, timeZoneId: shanghaiId)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeZoneId == shanghaiId)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeSeconds == 3600)
        #expect(archive.sources[.antigravity]?["2026-12-01"]?.timeIntervals == [
            ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 1800, model: "carbon"),
            ActiveInterval(startSec: 22 * 3600, endSec: 22 * 3600 + 1800, model: "carbon"),
        ])
    }

    @Test("Stage 3 R3 P0-01: Cross-midnight & cross-year UTC-timeline TZ migration + v6 unknown-TZ partial/shrinking scan protection")
    func stage3R3CrossMidnightAndCrossYearTimezoneMigrationAndV6PartialProtection() throws {
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"

        // 1. Cross-midnight: 2026-12-10 20:00–20:30 UTC -> 2026-12-11 04:00–04:30 Shanghai (1800s total, Dec 10 = 0s!)
        var crossDayArchive = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &crossDayArchive,
            for: .antigravity,
            timeZoneId: utcId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-15")
        )
        let shanghaiCrossDay: [String: DayTimeUsage] = [
            "2026-12-11": DayTimeUsage(intervals: [ActiveInterval(startSec: 4 * 3600, endSec: 4 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
        ]
        // Read-time padded re-bucketing BEFORE persistence:
        let paddedRead = UsageArchiveLogic.timeDaysDetailedPadded(crossDayArchive, startDayKey: "2026-12-01", endDayKey: "2026-12-15", source: .antigravity)
        let selRead = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: shanghaiCrossDay,
            archived: paddedRead,
            currentTimeZoneId: shanghaiId,
            scanStatus: .complete,
            dayFilter: { $0 >= "2026-12-01" && $0 <= "2026-12-15" }
        )
        #expect(selRead.days["2026-12-10"] == nil)
        #expect(selRead.days["2026-12-11"]?.totalSeconds == 1800)
        #expect(selRead.days.values.reduce(0) { $0 + $1.totalSeconds } == 1800)
        // Write-time migration clears old Dec 10 time and persists migrated Dec 11 in Shanghai TZ!
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: shanghaiCrossDay),
            into: &crossDayArchive,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-15")
        )
        #expect((crossDayArchive.sources[.antigravity]?["2026-12-10"]?.timeSeconds ?? 0) == 0)
        #expect(crossDayArchive.sources[.antigravity]?["2026-12-11"]?.timeSeconds == 1800)
        #expect(crossDayArchive.sources[.antigravity]?["2026-12-11"]?.timeZoneId == shanghaiId)

        // 2. Cross-year: 2026-12-31 20:00–20:30 UTC -> 2027-01-01 04:00–04:30 Shanghai (2026 = 0s, 2027 = 1800s!)
        var crossYearArchive = UsageArchiveData()
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &crossYearArchive,
            for: .antigravity,
            timeZoneId: utcId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-31")
        )
        let pad2026 = UsageArchiveLogic.yearTimeDaysDetailedPadded(crossYearArchive, year: 2026, source: .antigravity)
        let pad2027 = UsageArchiveLogic.yearTimeDaysDetailedPadded(crossYearArchive, year: 2027, source: .antigravity)
        let sel2026 = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: nil, archived: pad2026, currentTimeZoneId: shanghaiId, dayFilter: { $0.hasPrefix("2026-") }
        )
        let sel2027 = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: ["2027-01-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 4 * 3600, endSec: 4 * 3600 + 1800, model: "carbon")], totalSeconds: 1800)],
            archived: pad2027,
            currentTimeZoneId: shanghaiId,
            dayFilter: { $0.hasPrefix("2027-") }
        )
        #expect(sel2026.days.isEmpty)
        #expect(sel2027.days["2027-01-01"]?.totalSeconds == 1800)

        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2027-01-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 4 * 3600, endSec: 4 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &crossYearArchive,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2027-01-01", "2027-01-31")
        )
        #expect((crossYearArchive.sources[.antigravity]?["2026-12-31"]?.timeSeconds ?? 0) == 0)
        #expect(crossYearArchive.sources[.antigravity]?["2027-01-01"]?.timeSeconds == 1800)
        #expect(crossYearArchive.sources[.antigravity]?["2027-01-01"]?.timeZoneId == shanghaiId)

        // 3. v6 unknown-TZ 3600s + partial 600s MUST preserve 3600s, original intervals, and timeIsEstimated == true!
        let v6JSON = """
        {"schemaVersion":6,"sources":{"antigravity":{
          "2026-12-05":{"models":{"carbon":{"inputTokens":1000,"outputTokens":200,"cacheRead":0,"cacheWrite":0,"messages":2,"cost":1.5}},
            "timeSeconds":3600,"timeIntervals":[[32400,36000,"carbon"]],"pricingRevision":2}
        }}}
        """
        var v6Arch = try JSONDecoder().decode(UsageArchiveData.self, from: Data(v6JSON.utf8))
        let partial600 = TimeData(gapMinutes: 10, days: [
            "2026-12-05": DayTimeUsage(intervals: [ActiveInterval(startSec: 36000, endSec: 36600, model: "carbon")], totalSeconds: 600),
        ])
        UsageArchiveLogic.mergeTime(partial600, into: &v6Arch, for: .antigravity, timeZoneId: shanghaiId, scanStatus: .partial, coveredRange: ("2026-12-01", "2026-12-15"))
        #expect(v6Arch.sources[.antigravity]?["2026-12-05"]?.timeSeconds == 3600)
        #expect(v6Arch.sources[.antigravity]?["2026-12-05"]?.timeIntervals == [ActiveInterval(startSec: 32400, endSec: 36000, model: "carbon")])
        #expect(v6Arch.sources[.antigravity]?["2026-12-05"]?.timeZoneId == nil)
        #expect(v6Arch.sources[.antigravity]?["2026-12-05"]?.timeIsEstimated == true)

        let selPartial = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: partial600.days,
            archived: UsageArchiveLogic.yearTimeDaysDetailedPadded(v6Arch, year: 2026, source: .antigravity),
            currentTimeZoneId: shanghaiId,
            scanStatus: .partial,
            dayFilter: { $0 == "2026-12-05" }
        )
        #expect(selPartial.days["2026-12-05"]?.totalSeconds == 3600)
        #expect(selPartial.estimatedDayKeys.contains("2026-12-05"))
    }

    @Test("Stage 3 R4 M1: Exact DST offset-segment bijection on spring-forward (23h) and ambiguity protection on fall-back (25h)")
    func stage3R4DSTExactOffsetBijectionAndAmbiguityProtection() {
        let nyId = "America/New_York|-18000|1"
        let utcId = "UTC|0|0"

        // 1. Spring-forward day (2026-03-08 in America/New_York: 02:00 jumps to 03:00, EDT = UTC-4 after transition!).
        // 23:00–23:30 EDT == 2026-03-09 03:00–03:30 UTC (NOT 04:00 UTC!).
        // 10:00–10:30 EDT == 2026-03-08 14:00–14:30 UTC (NOT 15:00 UTC!).
        let springEntries: [String: ArchivedDayTimeEntry] = [
            "2026-03-08": ArchivedDayTimeEntry(
                usage: DayTimeUsage(
                    intervals: [
                        ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon"),
                        ActiveInterval(startSec: 23 * 3600, endSec: 23 * 3600 + 1800, model: "carbon"),
                    ],
                    totalSeconds: 3600
                ),
                timeZoneId: nyId,
                isEstimated: false
            ),
        ]
        let toUTC = ExternalParsersLogic.rebucketTimeEntries(springEntries, intoTimeZoneId: utcId)
        #expect(toUTC.unconvertibleDayKeys.isEmpty)
        #expect(toUTC.estimatedDayKeys.isEmpty)
        #expect(toUTC.days["2026-03-08"]?.totalSeconds == 1800)
        #expect(toUTC.days["2026-03-08"]?.intervals == [ActiveInterval(startSec: 14 * 3600, endSec: 14 * 3600 + 1800, model: "carbon")])
        #expect(toUTC.days["2026-03-09"]?.totalSeconds == 1800)
        #expect(toUTC.days["2026-03-09"]?.intervals == [ActiveInterval(startSec: 3 * 3600, endSec: 3 * 3600 + 1800, model: "carbon")])

        // Reverse round-trip UTC -> America/New_York recovers the EXACT original NY intervals with 0s drift!
        let backToNYInput: [String: ArchivedDayTimeEntry] = toUTC.days.mapValues {
            ArchivedDayTimeEntry(usage: $0, timeZoneId: utcId, isEstimated: false)
        }
        let backToNY = ExternalParsersLogic.rebucketTimeEntries(backToNYInput, intoTimeZoneId: nyId)
        #expect(backToNY.unconvertibleDayKeys.isEmpty)
        #expect(backToNY.days["2026-03-08"]?.totalSeconds == 3600)
        #expect(backToNY.days["2026-03-08"]?.intervals == [
            ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1800, model: "carbon"),
            ActiveInterval(startSec: 23 * 3600, endSec: 23 * 3600 + 1800, model: "carbon"),
        ])

        // 2. Fall-back day (2026-11-01 in America/New_York: 01:00–02:00 occurs twice — EDT then EST!).
        // Wall-clock 01:00–01:30 is inherently ambiguous -> MUST be preserved intact as unconvertible + estimated (never guessed!).
        let fallBackAmbig: [String: ArchivedDayTimeEntry] = [
            "2026-11-01": ArchivedDayTimeEntry(
                usage: DayTimeUsage(
                    intervals: [ActiveInterval(startSec: 1 * 3600, endSec: 1 * 3600 + 1800, model: "carbon")],
                    totalSeconds: 1800
                ),
                timeZoneId: nyId,
                isEstimated: false
            ),
        ]
        let fallBackRes = ExternalParsersLogic.rebucketTimeEntries(fallBackAmbig, intoTimeZoneId: utcId)
        #expect(fallBackRes.unconvertibleDayKeys.contains("2026-11-01"))
        #expect(fallBackRes.estimatedDayKeys.contains("2026-11-01"))
        #expect(fallBackRes.days["2026-11-01"]?.totalSeconds == 1800)

        // 3. Nonexistent spring-forward gap (02:15–02:45 on 2026-03-08 NY) -> preserved as unconvertible + estimated (never dropped!).
        let gapEntry: [String: ArchivedDayTimeEntry] = [
            "2026-03-08": ArchivedDayTimeEntry(
                usage: DayTimeUsage(
                    intervals: [ActiveInterval(startSec: 2 * 3600 + 900, endSec: 2 * 3600 + 2700, model: "carbon")],
                    totalSeconds: 1800
                ),
                timeZoneId: nyId,
                isEstimated: false
            ),
        ]
        let gapRes = ExternalParsersLogic.rebucketTimeEntries(gapEntry, intoTimeZoneId: utcId)
        #expect(gapRes.unconvertibleDayKeys.contains("2026-03-08"))
        #expect(gapRes.estimatedDayKeys.contains("2026-03-08"))
        #expect(gapRes.days["2026-03-08"]?.totalSeconds == 1800)
    }

    @Test("Stage 3 R4 M2 & S1 & S2: Archive never-shrink across shortfall/collision/partialDayKeys, ±2-day date-line padding, and same-TZ measured coverage")
    func stage3R4ArchiveNeverShrinkDateLineAndMeasuredCoverage() throws {
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"

        // M2 Branch A: Old UTC day with 3600s total but only 600s of intervals (shortfall) + complete Shanghai 600s scan -> NEVER shrink to 600s!
        var shortfallArch = UsageArchiveData()
        shortfallArch.sources[.antigravity] = [
            "2026-12-05": ArchivedDay(
                models: [:],
                timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 32400, endSec: 33000, model: "carbon")],
                timeZoneId: utcId,
                timeIsEstimated: true
            ),
        ]
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-05": DayTimeUsage(intervals: [ActiveInterval(startSec: 36000, endSec: 36600, model: "carbon")], totalSeconds: 600),
            ]),
            into: &shortfallArch,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-15")
        )
        #expect(shortfallArch.sources[.antigravity]?["2026-12-05"]?.timeSeconds == 3600)
        #expect(shortfallArch.sources[.antigravity]?["2026-12-05"]?.timeZoneId == utcId)
        #expect(shortfallArch.sources[.antigravity]?["2026-12-05"]?.timeIsEstimated == true)

        // M2 Branch B: Migrating UTC Dec 10 20:00–20:10 (600s -> Dec 11 Shanghai) collides with existing v6 unknown-TZ Dec 11 (3600s) -> NEVER clobber Dec 11!
        var collideArch = UsageArchiveData()
        collideArch.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(
                models: [:],
                timeSeconds: 600,
                timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 600, model: "carbon")],
                timeZoneId: utcId
            ),
            "2026-12-11": ArchivedDay(
                models: [:],
                timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 32400, endSec: 36000, model: "carbon")],
                timeZoneId: nil
            ),
        ]
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-12": DayTimeUsage(intervals: [ActiveInterval(startSec: 36000, endSec: 36600, model: "carbon")], totalSeconds: 600),
            ]),
            into: &collideArch,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-15")
        )
        #expect(collideArch.sources[.antigravity]?["2026-12-11"]?.timeSeconds == 3600)
        #expect(collideArch.sources[.antigravity]?["2026-12-11"]?.timeZoneId == nil)
        #expect(collideArch.sources[.antigravity]?["2026-12-10"]?.timeSeconds == 600)
        #expect(collideArch.sources[.antigravity]?["2026-12-10"]?.timeZoneId == utcId)

        // M2 Branch C: Per-day `partialDayKeys` protects archived neighbor day (`2026-03-31`) when current-month scan is `.complete`!
        var partialNeighborArch = UsageArchiveData()
        partialNeighborArch.sources[.antigravity] = [
            "2026-03-31": ArchivedDay(
                models: [:],
                timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 32400, endSec: 36000, model: "carbon")],
                timeZoneId: nil
            ),
        ]
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-03-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 32400, endSec: 33000, model: "carbon")], totalSeconds: 600),
                "2026-04-01": DayTimeUsage(intervals: [ActiveInterval(startSec: 36000, endSec: 37800, model: "carbon")], totalSeconds: 1800),
            ]),
            into: &partialNeighborArch,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2026-04-01", "2026-04-02"),
            partialDayKeys: ["2026-03-30", "2026-03-31"]
        )
        #expect(partialNeighborArch.sources[.antigravity]?["2026-03-31"]?.timeSeconds == 3600)
        #expect(partialNeighborArch.sources[.antigravity]?["2026-03-31"]?.timeZoneId == nil)
        #expect(partialNeighborArch.sources[.antigravity]?["2026-03-31"]?.timeIsEstimated == true)
        #expect(partialNeighborArch.sources[.antigravity]?["2026-04-01"]?.timeSeconds == 1800)
        #expect(partialNeighborArch.sources[.antigravity]?["2026-04-01"]?.timeZoneId == shanghaiId)

        // S1: ±2-day date-line boundary (Pacific/Pago_Pago UTC-11 2026-12-30 23:30–24:00 == Pacific/Kiritimati UTC+14 2027-01-01 00:30–01:00)!
        let pagoId = "Pacific/Pago_Pago|-39600|0"
        let kiritimatiId = "Pacific/Kiritimati|50400|0"
        var dateLineArch = UsageArchiveData()
        dateLineArch.sources[.antigravity] = [
            "2026-12-30": ArchivedDay(
                models: [:],
                timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 23 * 3600 + 1800, endSec: 24 * 3600, model: "carbon")],
                timeZoneId: pagoId
            ),
        ]
        let pad2027 = UsageArchiveLogic.yearTimeDaysDetailedPadded(dateLineArch, year: 2027, source: .antigravity)
        #expect(pad2027["2026-12-30"] != nil)
        let selKiri = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: nil, archived: pad2027, currentTimeZoneId: kiritimatiId, dayFilter: { $0.hasPrefix("2027-") }
        )
        #expect(selKiri.days["2027-01-01"]?.totalSeconds == 1800)
        #expect(selKiri.days["2027-01-01"]?.intervals == [ActiveInterval(startSec: 1800, endSec: 3600, model: "carbon")])

        // S2: Same-TZ v7 archived 09:00–10:00 (timeIsEstimated = true):
        // (a) subset complete scan 09:00–09:10 (600s) -> keeps timeIsEstimated = true!
        // (b) disjoint complete scan 11:00–11:10 (600s) -> total grows to 4200s AND keeps timeIsEstimated = true!
        // (c) full covering scan 09:00–10:00 (3600s) -> clears timeIsEstimated = false!
        var estArch = UsageArchiveData()
        estArch.sources[.antigravity] = [
            "2026-12-08": ArchivedDay(
                models: [:],
                timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 9 * 3600, endSec: 10 * 3600, model: "carbon")],
                timeZoneId: shanghaiId,
                timeIsEstimated: true
            ),
        ]
        // (a) Subset scan
        let subsetScan = ["2026-12-08": DayTimeUsage(intervals: [ActiveInterval(startSec: 9 * 3600, endSec: 9 * 3600 + 600, model: "carbon")], totalSeconds: 600)]
        let selSub = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: subsetScan,
            archived: UsageArchiveLogic.timeDaysDetailedPadded(estArch, startDayKey: "2026-12-08", endDayKey: "2026-12-08", source: .antigravity),
            currentTimeZoneId: shanghaiId,
            scanStatus: .complete,
            dayFilter: { $0 == "2026-12-08" }
        )
        #expect(selSub.days["2026-12-08"]?.totalSeconds == 3600)
        #expect(selSub.estimatedDayKeys.contains("2026-12-08"))

        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: subsetScan), into: &estArch, for: .antigravity, timeZoneId: shanghaiId, scanStatus: .complete)
        #expect(estArch.sources[.antigravity]?["2026-12-08"]?.timeSeconds == 3600)
        #expect(estArch.sources[.antigravity]?["2026-12-08"]?.timeIsEstimated == true)

        // (b) Disjoint scan (archive 09:00–10:00 est + scan 11:00–11:10 -> 4200s still estimated!)
        let disjointScan = ["2026-12-08": DayTimeUsage(intervals: [ActiveInterval(startSec: 11 * 3600, endSec: 11 * 3600 + 600, model: "carbon")], totalSeconds: 600)]
        let selDisjoint = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: disjointScan,
            archived: UsageArchiveLogic.timeDaysDetailedPadded(estArch, startDayKey: "2026-12-08", endDayKey: "2026-12-08", source: .antigravity),
            currentTimeZoneId: shanghaiId,
            scanStatus: .complete,
            dayFilter: { $0 == "2026-12-08" }
        )
        #expect(selDisjoint.days["2026-12-08"]?.totalSeconds == 4200)
        #expect(selDisjoint.estimatedDayKeys.contains("2026-12-08"))

        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: disjointScan), into: &estArch, for: .antigravity, timeZoneId: shanghaiId, scanStatus: .complete)
        #expect(estArch.sources[.antigravity]?["2026-12-08"]?.timeSeconds == 4200)
        #expect(estArch.sources[.antigravity]?["2026-12-08"]?.timeIsEstimated == true)

        // (c) Full covering scan (09:00–10:00 + 11:00–11:10) clears timeIsEstimated!
        let fullCoverScan = ["2026-12-08": DayTimeUsage(intervals: [
            ActiveInterval(startSec: 9 * 3600, endSec: 10 * 3600, model: "carbon"),
            ActiveInterval(startSec: 11 * 3600, endSec: 11 * 3600 + 600, model: "carbon"),
        ], totalSeconds: 4200)]
        let selFull = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: fullCoverScan,
            archived: UsageArchiveLogic.timeDaysDetailedPadded(estArch, startDayKey: "2026-12-08", endDayKey: "2026-12-08", source: .antigravity),
            currentTimeZoneId: shanghaiId,
            scanStatus: .complete,
            dayFilter: { $0 == "2026-12-08" }
        )
        #expect(selFull.days["2026-12-08"]?.totalSeconds == 4200)
        #expect(!selFull.estimatedDayKeys.contains("2026-12-08"))

        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: fullCoverScan), into: &estArch, for: .antigravity, timeZoneId: shanghaiId, scanStatus: .complete)
        #expect(estArch.sources[.antigravity]?["2026-12-08"]?.timeSeconds == 4200)
        #expect(estArch.sources[.antigravity]?["2026-12-08"]?.timeIsEstimated != true)
    }

    @Test("Stage 3 R5 P0-01 & P0-02: Absolute UTC union across NY fall-back repeated hours, lossless DST migration gate & blocked-migration disjoint same-key preservation")
    func stage3R5UTCEpochFallBackUnionAndBlockedMigrationDisjointSameKey() throws {
        let nyId = "America/New_York|-18000|1"
        let utcId = "UTC|0|0"
        let gmtMinus6Id = "Etc/GMT+6|-21600|0"
        let shanghaiId = "Asia/Shanghai|28800|0"

        // 1. P0-01 Multi-Device Fall-Back (NY 2026-11-01):
        // Device A: 05:00–05:30 UTC (01:00–01:30 EDT); Device B: 06:00–06:30 UTC (01:00–01:30 EST) -> 3600s, NOT overlapped, NOT estimated!
        let devA: [String: ArchivedDayTimeEntry] = [
            "2026-11-01": ArchivedDayTimeEntry(
                usage: DayTimeUsage(intervals: [ActiveInterval(startSec: 5 * 3600, endSec: 5 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
                timeZoneId: utcId
            ),
        ]
        let devB: [String: ArchivedDayTimeEntry] = [
            "2026-11-01": ArchivedDayTimeEntry(
                usage: DayTimeUsage(intervals: [ActiveInterval(startSec: 6 * 3600, endSec: 6 * 3600 + 1800, model: "carbon")], totalSeconds: 1800),
                timeZoneId: utcId
            ),
        ]
        let rebA = ExternalParsersLogic.rebucketTimeEntries(devA, intoTimeZoneId: nyId)
        let rebB = ExternalParsersLogic.rebucketTimeEntries(devB, intoTimeZoneId: nyId)
        let combinedDisjoint = ExternalParsersLogic.combineAttributedTimeDays([rebA.days, rebB.days])
        #expect(combinedDisjoint.days["2026-11-01"]?.totalSeconds == 3600)
        #expect(!combinedDisjoint.overlappedDayKeys.contains("2026-11-01"))
        #expect(!combinedDisjoint.estimatedDayKeys.contains("2026-11-01"))

        // Same UTC half-hour on both devices (05:00–05:30 UTC + 05:00–05:30 UTC) -> 1800s, overlapped!
        let combinedSame = ExternalParsersLogic.combineAttributedTimeDays([rebA.days, rebA.days])
        #expect(combinedSame.days["2026-11-01"]?.totalSeconds == 1800)
        #expect(combinedSame.overlappedDayKeys.contains("2026-11-01"))

        // 2. P0-01 Same-Device Multi-Day Archive Migration (Etc/GMT+6 Oct 31 23:00–23:30 + Nov 1 00:00–00:30 -> NY Nov 1):
        // Both land on NY 2026-11-01 01:00–01:30 (EDT + EST) -> wall-clock cannot represent 3600s losslessly!
        // `migrateKnownTimeZoneDays` MUST abort lossy collapse and retain BOTH original Etc/GMT+6 days!
        var fallBackArchive = UsageArchiveData()
        fallBackArchive.sources[.antigravity] = [
            "2026-10-31": ArchivedDay(
                models: [:], timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 23 * 3600, endSec: 23 * 3600 + 1800, model: "carbon")],
                timeZoneId: gmtMinus6Id
            ),
            "2026-11-01": ArchivedDay(
                models: [:], timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 0, endSec: 1800, model: "carbon")],
                timeZoneId: gmtMinus6Id
            ),
        ]
        UsageArchiveLogic.migrateKnownTimeZoneDays(in: &fallBackArchive, for: .antigravity, toTimeZoneId: nyId)
        #expect(fallBackArchive.sources[.antigravity]?["2026-10-31"]?.timeZoneId == gmtMinus6Id)
        #expect(fallBackArchive.sources[.antigravity]?["2026-10-31"]?.timeSeconds == 1800)
        #expect(fallBackArchive.sources[.antigravity]?["2026-11-01"]?.timeZoneId == gmtMinus6Id)
        #expect(fallBackArchive.sources[.antigravity]?["2026-11-01"]?.timeSeconds == 1800)
        // Narrow sweep window starting at 2026-11-01 (excluding 2026-10-31!) STILL refuses to migrate 06:00–06:30 UTC into ambiguous NY 01:00–01:30!
        UsageArchiveLogic.migrateKnownTimeZoneDays(
            in: &fallBackArchive,
            for: .antigravity,
            toTimeZoneId: nyId,
            withinPaddedRange: ("2026-11-01", "2026-11-07")
        )
        #expect(fallBackArchive.sources[.antigravity]?["2026-11-01"]?.timeZoneId == gmtMinus6Id)
        #expect(fallBackArchive.sources[.antigravity]?["2026-11-01"]?.timeSeconds == 1800)
        let projectedNY = ExternalParsersLogic.rebucketTimeEntries(
            UsageArchiveLogic.archivedDayTimeEntries(fallBackArchive, source: .antigravity),
            intoTimeZoneId: nyId
        )
        #expect(projectedNY.days["2026-11-01"]?.totalSeconds == 3600)
        #expect(!projectedNY.estimatedDayKeys.contains("2026-11-01"))

        // Non-ambiguous interval on fall-back day (2026-11-01 15:00–16:00 UTC -> NY 10:00–11:00 EST) STILL migrates cleanly!
        var clearFallBackArchive = UsageArchiveData()
        clearFallBackArchive.sources[.antigravity] = [
            "2026-11-01": ArchivedDay(
                models: [:], timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 15 * 3600, endSec: 16 * 3600, model: "carbon")],
                timeZoneId: utcId
            ),
        ]
        UsageArchiveLogic.migrateKnownTimeZoneDays(in: &clearFallBackArchive, for: .antigravity, toTimeZoneId: nyId)
        #expect(clearFallBackArchive.sources[.antigravity]?["2026-11-01"]?.timeZoneId == nyId)
        #expect(clearFallBackArchive.sources[.antigravity]?["2026-11-01"]?.timeIntervals == [ActiveInterval(startSec: 10 * 3600, endSec: 11 * 3600, model: "carbon")])

        // 3. P0-02 Blocked Migration + Disjoint Same-Key Complete Scan (equal length 600s & longer 1200s):
        // Dec 10 20:00 UTC (600s -> Shanghai Dec 11 04:00) blocked by Dec 11 v6 (3600s).
        // Complete Shanghai scan adds Dec 10 10:00 (600s, then 1200s) — 18h apart in UTC!
        var blockedArch = UsageArchiveData()
        blockedArch.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(
                models: [:], timeSeconds: 600,
                timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 600, model: "carbon")],
                timeZoneId: utcId
            ),
            "2026-12-11": ArchivedDay(
                models: [:], timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 32400, endSec: 36000, model: "carbon")],
                timeZoneId: nil
            ),
        ]
        // (a) Equal-length disjoint 600s on Dec 10 10:00 Shanghai
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")], totalSeconds: 600),
            ]),
            into: &blockedArch,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-15")
        )
        #expect(blockedArch.sources[.antigravity]?["2026-12-10"]?.timeZoneId == utcId)
        #expect(blockedArch.sources[.antigravity]?["2026-12-10"]?.timeIntervals == [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 600, model: "carbon")])
        #expect(blockedArch.sources[.antigravity]?["2026-12-11"]?.timeSeconds == 3600)
        // Projecting to Shanghai sees Dec 10 == 600s (new) AND Dec 11 == 3600s (v6 est); UTC sees Dec 10 == 1200s (both disjoint)!
        let shProjEqual = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(blockedArch, source: .antigravity), intoTimeZoneId: shanghaiId)
        #expect(shProjEqual.days["2026-12-10"]?.totalSeconds == 600)
        #expect(shProjEqual.days["2026-12-11"]?.totalSeconds == 3600)
        let utcProjEqual = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(blockedArch, source: .antigravity), intoTimeZoneId: utcId)
        #expect(utcProjEqual.days["2026-12-10"]?.totalSeconds == 1200)

        // (b) Longer disjoint 1200s on Dec 10 10:00–10:20 Shanghai -> STILL preserves old 20:00 UTC interval!
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: [
                "2026-12-10": DayTimeUsage(intervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 1200, model: "carbon")], totalSeconds: 1200),
            ]),
            into: &blockedArch,
            for: .antigravity,
            timeZoneId: shanghaiId,
            scanStatus: .complete,
            coveredRange: ("2026-12-01", "2026-12-15")
        )
        #expect(blockedArch.sources[.antigravity]?["2026-12-10"]?.timeZoneId == utcId)
        #expect(blockedArch.sources[.antigravity]?["2026-12-10"]?.timeIntervals == [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 600, model: "carbon")])
        let shProjLonger = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(blockedArch, source: .antigravity), intoTimeZoneId: shanghaiId)
        #expect(shProjLonger.days["2026-12-10"]?.totalSeconds == 1200)
        let utcProjLonger = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(blockedArch, source: .antigravity), intoTimeZoneId: utcId)
        #expect(utcProjLonger.days["2026-12-10"]?.totalSeconds == 1800)

        // Codable round-trip preserves `extraTimeLayers` losslessly!
        let rtArch = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(blockedArch))
        #expect(rtArch == blockedArch)
    }

    @Test("Stage 3 R6 M1–M3: Persisted utcIntervals across NY fall-back, staged multi-layer 3-TZ migration & uninvertible known-TZ extra layer preservation")
    func stage3R6PersistedUTCStagedMigrationAndUninvertibleExtraLayers() throws {
        let ny = TimeZone(identifier: "America/New_York")!
        let nyId = NativeScannerLogic.timeZoneStamp(for: ny)
        let utcId = "UTC|0|0"
        let shanghaiId = "Asia/Shanghai|28800|0"
        let laId = "America/Los_Angeles|-28800|-25200"

        // --- M1 (1): Local NY fall-back 05:00–05:30 UTC written to archive + remote 06:00–06:30 UTC ---
        let ep0500 = 1_793_509_200 // 2026-11-01T05:00:00Z (01:00 EDT in NY)
        let ep0530 = ep0500 + 1800
        let ep0600 = 1_793_512_800 // 2026-11-01T06:00:00Z (01:00 EST in NY)
        let ep0630 = ep0600 + 1800

        // Build via ExternalParsersLogic.buildTimeDays AND NativeScannerLogic.aggregate!
        let extLocalDays = ExternalParsersLogic.buildTimeDays(
            [NativeTimeIntervalTriple(startEpoch: ep0500, endEpoch: ep0530, modelCounts: ["carbon": 1])],
            startDayKey: "2026-11-01",
            endExclusiveDayKey: "2026-11-02",
            gapMinutes: 10,
            timeZone: ny
        )
        let extRemoteDays = ExternalParsersLogic.buildTimeDays(
            [NativeTimeIntervalTriple(startEpoch: ep0600, endEpoch: ep0630, modelCounts: ["carbon": 1])],
            startDayKey: "2026-11-01",
            endExclusiveDayKey: "2026-11-02",
            gapMinutes: 10,
            timeZone: ny
        )
        let nativeReport = NativeScannerLogic.aggregate(
            entries: [(
                file: NativeDiscoveredFile(
                    path: "/tmp/s1.pb", convId: "c1", surface: "cli", project: "App", dbPath: nil,
                    inode: 1, mtimeNs: Int64(ep0530) * 1_000_000_000, size: 10, dbSig: .zero
                ),
                entry: NativeParsedFileEntry(
                    convId: "c1",
                    time: [NativeTimeIntervalTriple(startEpoch: ep0500, endEpoch: ep0530, modelCounts: ["carbon": 1])]
                )
            )],
            startDayKey: "2026-11-01",
            endExclusiveDayKey: "2026-11-02",
            pricing: NativePricingCatalog.fallback,
            homeDir: "/tmp",
            gapMinutes: 10,
            timeZone: ny
        )

        for localDays in [extLocalDays, nativeReport.time.days] {
            var arch = UsageArchiveData()
            UsageArchiveLogic.mergeTime(
                TimeData(gapMinutes: 10, days: localDays),
                into: &arch,
                for: .antigravity,
                timeZoneId: nyId,
                scanStatus: .complete,
                coveredRange: ("2026-11-01", "2026-11-02")
            )
            // JSON round-trip simulates restart!
            let rt = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(arch))
            #expect(rt.sources[.antigravity]?["2026-11-01"]?.utcIntervals == [UTCEpochInterval(startEpoch: ep0500, endEpoch: ep0530, model: "carbon")])

            let entries = UsageArchiveLogic.archivedDayTimeEntries(rt, source: .antigravity)
            let selLocal = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                scanned: localDays,
                archived: entries,
                currentTimeZoneId: nyId,
                scanStatus: .complete
            )
            #expect(selLocal.days["2026-11-01"]?.utcIntervals.count == 1)
            #expect(selLocal.days["2026-11-01"]?.totalSeconds == 1800)
            #expect(!selLocal.estimatedDayKeys.contains("2026-11-01"))

            let combined = ExternalParsersLogic.combineAttributedTimeDays([selLocal.days, extRemoteDays])
            #expect(combined.days["2026-11-01"]?.totalSeconds == 3600)
            #expect(!combined.overlappedDayKeys.contains("2026-11-01"))
            #expect(!combined.estimatedDayKeys.contains("2026-11-01"))

            // Also archive-only (logs pruned after restart) + remote -> STILL 3600s, non-overlapped, non-estimated!
            let selArchOnly = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
                scanned: nil,
                archived: entries,
                currentTimeZoneId: nyId,
                scanStatus: .complete
            )
            let combinedArchOnly = ExternalParsersLogic.combineAttributedTimeDays([selArchOnly.days, extRemoteDays])
            #expect(combinedArchOnly.days["2026-11-01"]?.totalSeconds == 3600)
            #expect(!combinedArchOnly.overlappedDayKeys.contains("2026-11-01"))
            #expect(!combinedArchOnly.estimatedDayKeys.contains("2026-11-01"))
        }

        // --- M1 (2): Local-only 2-segment NY fall-back day (05:00–05:30 + 06:00–06:30 UTC) -> 3600s NOT estimated! ---
        let twoSegLocal = ExternalParsersLogic.buildTimeDays(
            [
                NativeTimeIntervalTriple(startEpoch: ep0500, endEpoch: ep0530, modelCounts: ["carbon": 1]),
                NativeTimeIntervalTriple(startEpoch: ep0600, endEpoch: ep0630, modelCounts: ["carbon": 1]),
            ],
            startDayKey: "2026-11-01",
            endExclusiveDayKey: "2026-11-02",
            gapMinutes: 10,
            timeZone: ny
        )
        let selTwoSeg = ExternalParsersLogic.selectAuthoritativeLocalTimeDaysDetailed(
            scanned: twoSegLocal,
            archived: nil,
            currentTimeZoneId: nyId,
            scanStatus: .complete
        )
        #expect(selTwoSeg.days["2026-11-01"]?.totalSeconds == 3600)
        #expect(!selTwoSeg.estimatedDayKeys.contains("2026-11-01"))

        var twoSegArch = UsageArchiveData()
        UsageArchiveLogic.mergeTime(TimeData(gapMinutes: 10, days: twoSegLocal), into: &twoSegArch, for: .antigravity, timeZoneId: nyId, scanStatus: .complete)
        let twoSegRT = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(twoSegArch))
        let twoSegUTCView = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(twoSegRT, source: .antigravity), intoTimeZoneId: utcId)
        #expect(twoSegUTCView.days["2026-11-01"]?.totalSeconds == 3600)
        #expect(!twoSegUTCView.estimatedDayKeys.contains("2026-11-01"))

        // --- M1 (3): UTC 05:00 primary + NY second 01:00 (06:00 UTC) extra layer -> JSON round-trip -> NY 3600s! ---
        var utcPriArch = UsageArchiveData()
        utcPriArch.sources[.antigravity] = [
            "2026-11-01": ArchivedDay(
                models: [:], timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 5 * 3600, endSec: 5 * 3600 + 1800, model: "carbon")],
                timeZoneId: utcId
            ),
        ]
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: extRemoteDays),
            into: &utcPriArch,
            for: .antigravity,
            timeZoneId: nyId,
            scanStatus: .complete,
            coveredRange: ("2026-11-01", "2026-11-02")
        )
        let utcPriRT = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(utcPriArch))
        let nyBothView = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(utcPriRT, source: .antigravity), intoTimeZoneId: nyId)
        #expect(nyBothView.days["2026-11-01"]?.totalSeconds == 3600)
        #expect(!nyBothView.estimatedDayKeys.contains("2026-11-01"))

        // --- M1 (4): UTC 05:00 primary replaced by complete NY first 01:00 (05:00 UTC) -> JSON round-trip -> switch back to UTC stays exact 1800s NOT estimated! ---
        var utcCoverArch = UsageArchiveData()
        utcCoverArch.sources[.antigravity] = [
            "2026-11-01": ArchivedDay(
                models: [:], timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 5 * 3600, endSec: 5 * 3600 + 1800, model: "carbon")],
                timeZoneId: utcId
            ),
        ]
        UsageArchiveLogic.mergeTime(
            TimeData(gapMinutes: 10, days: extLocalDays),
            into: &utcCoverArch,
            for: .antigravity,
            timeZoneId: nyId,
            scanStatus: .complete,
            coveredRange: ("2026-11-01", "2026-11-02")
        )
        let utcCoverRT = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(utcCoverArch))
        let backToUTC = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(utcCoverRT, source: .antigravity), intoTimeZoneId: utcId)
        #expect(backToUTC.days["2026-11-01"]?.totalSeconds == 1800)
        #expect(backToUTC.days["2026-11-01"]?.intervals == [ActiveInterval(startSec: 5 * 3600, endSec: 5 * 3600 + 1800, model: "carbon")])
        #expect(!backToUTC.estimatedDayKeys.contains("2026-11-01"))

        // --- M2: Staged multi-layer 3-TZ migration (UTC -> Shanghai blocked by Dec 11 v6 -> Los Angeles clean scan!) ---
        var m2Arch = UsageArchiveData()
        m2Arch.sources[.antigravity] = [
            "2026-12-10": ArchivedDay(
                models: [:], timeSeconds: 600,
                timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 600, model: "carbon")],
                timeZoneId: utcId,
                extraTimeLayers: [
                    ArchivedTimeLayer(
                        timeSeconds: 600,
                        timeIntervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")],
                        timeZoneId: shanghaiId
                    ),
                ]
            ),
            "2026-12-11": ArchivedDay(
                models: [:], timeSeconds: 3600,
                timeIntervals: [ActiveInterval(startSec: 32400, endSec: 36000, model: "carbon")],
                timeZoneId: nil
            ),
        ]
        // Switch to Los Angeles with clean empty scan (no new logs!)
        UsageArchiveLogic.mergeTime(
            nil,
            into: &m2Arch,
            for: .antigravity,
            timeZoneId: laId,
            scanStatus: .complete,
            coveredRange: ("2026-12-10", "2026-12-11")
        )
        #expect(m2Arch.sources[.antigravity]?["2026-12-09"]?.timeSeconds == 600)
        #expect(m2Arch.sources[.antigravity]?["2026-12-09"]?.timeZoneId == laId)
        #expect(m2Arch.sources[.antigravity]?["2026-12-09"]?.timeIntervals == [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 600, model: "carbon")])
        #expect(m2Arch.sources[.antigravity]?["2026-12-10"]?.timeSeconds == 600)
        #expect(m2Arch.sources[.antigravity]?["2026-12-10"]?.timeZoneId == laId)
        #expect(m2Arch.sources[.antigravity]?["2026-12-10"]?.timeIntervals == [ActiveInterval(startSec: 12 * 3600, endSec: 12 * 3600 + 600, model: "carbon")])
        #expect(m2Arch.sources[.antigravity]?["2026-12-11"]?.timeSeconds == 3600)

        // Single-month cloud collision (Dec 31 UTC primary + Shanghai extra layer) -> switch to Los Angeles preserves Dec 30 & Dec 31!
        var m2Cloud = UsageArchiveData()
        m2Cloud.sources[.antigravity] = [
            "2026-12-31": ArchivedDay(
                models: [:], timeSeconds: 1800,
                timeIntervals: [ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 1800, model: "carbon")],
                timeZoneId: utcId,
                extraTimeLayers: [
                    ArchivedTimeLayer(
                        timeSeconds: 600,
                        timeIntervals: [ActiveInterval(startSec: 10 * 3600, endSec: 10 * 3600 + 600, model: "carbon")],
                        timeZoneId: shanghaiId
                    ),
                ]
            ),
        ]
        UsageArchiveLogic.mergeTime(nil, into: &m2Cloud, for: .antigravity, timeZoneId: laId, scanStatus: .complete, coveredRange: ("2026-12-30", "2026-12-31"))
        #expect(m2Cloud.sources[.antigravity]?["2026-12-30"]?.timeSeconds == 600)
        #expect(m2Cloud.sources[.antigravity]?["2026-12-30"]?.timeIntervals == [ActiveInterval(startSec: 18 * 3600, endSec: 18 * 3600 + 600, model: "carbon")])
        #expect(m2Cloud.sources[.antigravity]?["2026-12-31"]?.timeSeconds == 1800)
        #expect(m2Cloud.sources[.antigravity]?["2026-12-31"]?.timeIntervals == [ActiveInterval(startSec: 12 * 3600, endSec: 12 * 3600 + 1800, model: "carbon")])

        // --- M3: Uninvertible known-TZ old days (fall-back ambiguity, shortfall, interval-less) preserve new locatable UTC layer! ---
        let new1200UTC = ActiveInterval(startSec: 12 * 3600, endSec: 12 * 3600 + 600, model: "carbon")
        let ep1200 = 1_793_534_400 // 2026-11-01T12:00:00Z
        let new1200DTU = DayTimeUsage(
            intervals: [new1200UTC],
            totalSeconds: 600,
            utcIntervals: [UTCEpochInterval(startEpoch: ep1200, endEpoch: ep1200 + 600, model: "carbon")]
        )
        let uninvertibleCases: [(String, ArchivedDay)] = [
            ("fallBackAmbiguous", ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 3600, endSec: 5400, model: "carbon")], timeZoneId: nyId)),
            ("shortfall", ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: [ActiveInterval(startSec: 9 * 3600, endSec: 9 * 3600 + 600, model: "carbon")], timeZoneId: nyId)),
            ("intervalLess", ArchivedDay(models: [:], timeSeconds: 1800, timeIntervals: nil, timeZoneId: nyId)),
        ]
        let policy = SyncExportPolicy(enabledSources: [.antigravity])
        for (_, oldDay) in uninvertibleCases {
            // (a) Local `mergeTime`
            var loc = UsageArchiveData(sources: [.antigravity: ["2026-11-01": oldDay]])
            UsageArchiveLogic.mergeTime(
                TimeData(gapMinutes: 10, days: ["2026-11-01": new1200DTU]),
                into: &loc,
                for: .antigravity,
                timeZoneId: utcId,
                scanStatus: .complete,
                coveredRange: ("2026-11-01", "2026-11-02")
            )
            let locRT = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(loc))
            let locDay = locRT.sources[.antigravity]?["2026-11-01"]
            #expect(locDay?.timeIsEstimated == true)
            #expect(locDay?.extraTimeLayers?.count == 1)
            #expect(locDay?.extraTimeLayers?.first?.timeIntervals == [new1200UTC])
            #expect(locDay?.extraTimeLayers?.first?.timeZoneId == utcId)
            let locUTCView = ExternalParsersLogic.rebucketTimeEntries(UsageArchiveLogic.archivedDayTimeEntries(locRT, source: .antigravity), intoTimeZoneId: utcId)
            #expect(locUTCView.days["2026-11-01"]?.intervals == [new1200UTC])
            #expect(locUTCView.days["2026-11-01"]?.totalSeconds == 1800)
            #expect(locUTCView.estimatedDayKeys.contains("2026-11-01"))

            // (b) Cloud `mergeSameDeviceMonth`
            let cloudOld = UsageArchiveData(sources: [.antigravity: ["2026-11-01": oldDay]])
            let cloudIn = UsageArchiveData(sources: [.antigravity: [
                "2026-11-01": ArchivedDay(models: [:], timeSeconds: 600, timeIntervals: [new1200UTC], utcIntervals: new1200DTU.utcIntervals, timeZoneId: utcId),
            ]])
            let cloudMerged = policy.mergeSameDeviceMonth(existing: cloudOld, incoming: cloudIn, month: "2026-11")
            let cloudRT = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(cloudMerged))
            let cloudDay = cloudRT.sources[.antigravity]?["2026-11-01"]
            #expect(cloudDay?.timeIsEstimated == true)
            #expect(cloudDay?.extraTimeLayers?.first?.timeIntervals == [new1200UTC])
        }

        // --- R7 P0-1: SAME-TZ (NY -> NY) uninvertible legacy days (fall-back, shortfall, interval-less) + exact-UTC NY 07:00–07:10 (12:00–12:10 UTC) ---
        let new0700NY = ActiveInterval(startSec: 7 * 3600, endSec: 7 * 3600 + 600, model: "carbon")
        let new0700NYDTU = DayTimeUsage(
            intervals: [new0700NY],
            totalSeconds: 600,
            utcIntervals: [UTCEpochInterval(startEpoch: ep1200, endEpoch: ep1200 + 600, model: "carbon")]
        )
        let expected2000SH = ActiveInterval(startSec: 20 * 3600, endSec: 20 * 3600 + 600, model: "carbon")
        for (label, oldDay) in uninvertibleCases {
            // (a) Local `mergeTime` (same TZ = NY)
            var locSame = UsageArchiveData(sources: [.antigravity: ["2026-11-01": oldDay]])
            UsageArchiveLogic.mergeTime(
                TimeData(gapMinutes: 10, days: ["2026-11-01": new0700NYDTU]),
                into: &locSame,
                for: .antigravity,
                timeZoneId: nyId,
                scanStatus: .complete,
                coveredRange: ("2026-11-01", "2026-11-02")
            )
            let locOnce = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(locSame))
            // Repeat write MUST be 100% idempotent!
            var locRepeat = locOnce
            let changedRepeat = UsageArchiveLogic.mergeTime(
                TimeData(gapMinutes: 10, days: ["2026-11-01": new0700NYDTU]),
                into: &locRepeat,
                for: .antigravity,
                timeZoneId: nyId,
                scanStatus: .complete,
                coveredRange: ("2026-11-01", "2026-11-02")
            )
            #expect(changedRepeat.isEmpty)
            #expect(locRepeat == locOnce)

            let locDay = locOnce.sources[.antigravity]?["2026-11-01"]
            #expect(locDay?.timeIsEstimated == true)
            #expect(locDay?.extraTimeLayers?.count == 1)
            #expect(locDay?.extraTimeLayers?.first?.timeZoneId == nyId)
            #expect(locDay?.extraTimeLayers?.first?.timeIntervals == [new0700NY])
            #expect(locDay?.extraTimeLayers?.first?.utcIntervals == new0700NYDTU.utcIntervals)

            let locEntries = UsageArchiveLogic.archivedDayTimeEntries(locOnce, source: .antigravity)
            let projNY = ExternalParsersLogic.rebucketTimeEntries(locEntries, intoTimeZoneId: nyId)
            #expect(projNY.estimatedDayKeys.contains("2026-11-01"))
            #expect(projNY.days["2026-11-01"]?.totalSeconds == (label == "fallBackAmbiguous" ? 2400 : 1800))
            let projUTC = ExternalParsersLogic.rebucketTimeEntries(locEntries, intoTimeZoneId: utcId)
            #expect(projUTC.days["2026-11-01"]?.intervals == [new1200UTC])
            #expect(projUTC.days["2026-11-01"]?.utcIntervals == new0700NYDTU.utcIntervals)
            #expect(projUTC.days["2026-11-01"]?.totalSeconds == 1800)
            #expect(projUTC.estimatedDayKeys.contains("2026-11-01"))
            let projSH = ExternalParsersLogic.rebucketTimeEntries(locEntries, intoTimeZoneId: shanghaiId)
            #expect(projSH.days["2026-11-01"]?.intervals == [expected2000SH])
            #expect(projSH.days["2026-11-01"]?.utcIntervals == new0700NYDTU.utcIntervals)
            #expect(projSH.days["2026-11-01"]?.totalSeconds == 1800)
            #expect(projSH.estimatedDayKeys.contains("2026-11-01"))

            // (b) Cloud `mergeSameDeviceMonth` (same TZ = NY) + repeat merge + re-importing shard with extraTimeLayers!
            let cloudOld = UsageArchiveData(sources: [.antigravity: ["2026-11-01": oldDay]])
            let cloudIn = UsageArchiveData(sources: [.antigravity: [
                "2026-11-01": ArchivedDay(models: [:], timeSeconds: 600, timeIntervals: [new0700NY], utcIntervals: new0700NYDTU.utcIntervals, timeZoneId: nyId),
            ]])
            let c1 = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(
                policy.mergeSameDeviceMonth(existing: cloudOld, incoming: cloudIn, month: "2026-11")
            ))
            let c2 = policy.mergeSameDeviceMonth(existing: c1, incoming: cloudIn, month: "2026-11")
            let cSelf = policy.mergeSameDeviceMonth(existing: c1, incoming: c1, month: "2026-11")
            #expect(c2 == c1)
            #expect(cSelf == c1)
            let cEntries = UsageArchiveLogic.archivedDayTimeEntries(c1, source: .antigravity)
            let cProjUTC = ExternalParsersLogic.rebucketTimeEntries(cEntries, intoTimeZoneId: utcId)
            #expect(cProjUTC.days["2026-11-01"]?.intervals == [new1200UTC])
            #expect(cProjUTC.days["2026-11-01"]?.utcIntervals == new0700NYDTU.utcIntervals)
            #expect(cProjUTC.estimatedDayKeys.contains("2026-11-01"))
            let cProjSH = ExternalParsersLogic.rebucketTimeEntries(cEntries, intoTimeZoneId: shanghaiId)
            #expect(cProjSH.days["2026-11-01"]?.intervals == [expected2000SH])
            #expect(cProjSH.estimatedDayKeys.contains("2026-11-01"))
        }

        // --- R8 P0-1 REVERSE SYMMETRY: Existing exact-UTC NY 07:00–07:10 (12:00–12:10 UTC) + incoming uninvertible same-TZ NY legacy record (alone & with 13:00–13:10 UTC extra layer)! ---
        let ep1300 = ep1200 + 3600 // 2026-11-01T13:00:00Z (08:00 EST in NY, 21:00 in Shanghai)
        let new0800NY = ActiveInterval(startSec: 8 * 3600, endSec: 8 * 3600 + 600, model: "carbon")
        let new1300UTC = ActiveInterval(startSec: 13 * 3600, endSec: 13 * 3600 + 600, model: "carbon")
        let expected2100SH = ActiveInterval(startSec: 21 * 3600, endSec: 21 * 3600 + 600, model: "carbon")
        let extra1300Layer = ArchivedTimeLayer(
            timeSeconds: 600,
            timeIntervals: [new0800NY],
            utcIntervals: [UTCEpochInterval(startEpoch: ep1300, endEpoch: ep1300 + 600, model: "carbon")],
            timeZoneId: nyId
        )
        let existingExactNYDay = ArchivedDay(
            models: [:],
            timeSeconds: 600,
            timeIntervals: [new0700NY],
            utcIntervals: new0700NYDTU.utcIntervals,
            timeZoneId: nyId
        )

        for (label, oldDay) in uninvertibleCases {
            // (1) Local `mergeTime` reverse: existing exact NY 07:00 + incoming uninvertible legacy NY!
            var revLocal = UsageArchiveData(sources: [.antigravity: ["2026-11-01": existingExactNYDay]])
            let legacyDTU = DayTimeUsage(intervals: oldDay.timeIntervals ?? [], totalSeconds: oldDay.timeSeconds)
            UsageArchiveLogic.mergeTime(
                TimeData(gapMinutes: 10, days: ["2026-11-01": legacyDTU]),
                into: &revLocal,
                for: .antigravity,
                timeZoneId: nyId,
                scanStatus: .complete,
                coveredRange: ("2026-11-01", "2026-11-02")
            )
            let revLocalRT = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(revLocal))
            var revLocalRepeat = revLocalRT
            let revChanged = UsageArchiveLogic.mergeTime(
                TimeData(gapMinutes: 10, days: ["2026-11-01": legacyDTU]),
                into: &revLocalRepeat,
                for: .antigravity,
                timeZoneId: nyId,
                scanStatus: .complete,
                coveredRange: ("2026-11-01", "2026-11-02")
            )
            #expect(revChanged.isEmpty)
            #expect(revLocalRepeat == revLocalRT)
            let revEntries = UsageArchiveLogic.archivedDayTimeEntries(revLocalRT, source: .antigravity)
            let revUTC = ExternalParsersLogic.rebucketTimeEntries(revEntries, intoTimeZoneId: utcId)
            #expect(revUTC.days["2026-11-01"]?.intervals == [new1200UTC])
            #expect(revUTC.days["2026-11-01"]?.utcIntervals == new0700NYDTU.utcIntervals)
            #expect(revUTC.days["2026-11-01"]?.totalSeconds == 1800)
            #expect(revUTC.estimatedDayKeys.contains("2026-11-01"))
            let revSH = ExternalParsersLogic.rebucketTimeEntries(revEntries, intoTimeZoneId: shanghaiId)
            #expect(revSH.days["2026-11-01"]?.intervals == [expected2000SH])
            #expect(revSH.estimatedDayKeys.contains("2026-11-01"))

            // (2) Cloud `mergeSameDeviceMonth` reverse: alone AND with incoming 13:00–13:10 UTC extra layer!
            for includeExtra1300 in [false, true] {
                var incomingDay = oldDay
                if includeExtra1300 {
                    incomingDay.extraTimeLayers = [extra1300Layer]
                }
                let cloudExisting = UsageArchiveData(sources: [.antigravity: ["2026-11-01": existingExactNYDay]])
                let cloudIncoming = UsageArchiveData(sources: [.antigravity: ["2026-11-01": incomingDay]])
                let r1 = try JSONDecoder().decode(UsageArchiveData.self, from: JSONEncoder().encode(
                    policy.mergeSameDeviceMonth(existing: cloudExisting, incoming: cloudIncoming, month: "2026-11")
                ))
                let r2 = policy.mergeSameDeviceMonth(existing: r1, incoming: cloudIncoming, month: "2026-11")
                #expect(r2 == r1)

                let rEntries = UsageArchiveLogic.archivedDayTimeEntries(r1, source: .antigravity)
                let expectedUTCIvs = includeExtra1300 ? [new1200UTC, new1300UTC] : [new1200UTC]
                let expectedUTCEpochs = includeExtra1300
                    ? [UTCEpochInterval(startEpoch: ep1200, endEpoch: ep1200 + 600, model: "carbon"), UTCEpochInterval(startEpoch: ep1300, endEpoch: ep1300 + 600, model: "carbon")]
                    : new0700NYDTU.utcIntervals
                let expectedSHIvs = includeExtra1300 ? [expected2000SH, expected2100SH] : [expected2000SH]

                let rProjUTC = ExternalParsersLogic.rebucketTimeEntries(rEntries, intoTimeZoneId: utcId)
                #expect(rProjUTC.days["2026-11-01"]?.intervals == expectedUTCIvs)
                #expect(rProjUTC.days["2026-11-01"]?.utcIntervals == expectedUTCEpochs)
                #expect(rProjUTC.days["2026-11-01"]?.totalSeconds == 1800)
                #expect(rProjUTC.estimatedDayKeys.contains("2026-11-01"))

                let rProjSH = ExternalParsersLogic.rebucketTimeEntries(rEntries, intoTimeZoneId: shanghaiId)
                #expect(rProjSH.days["2026-11-01"]?.intervals == expectedSHIvs)
                #expect(rProjSH.days["2026-11-01"]?.totalSeconds == 1800)
                #expect(rProjSH.estimatedDayKeys.contains("2026-11-01"))

                let rProjNY = ExternalParsersLogic.rebucketTimeEntries(rEntries, intoTimeZoneId: nyId)
                let expectedNYTotal = (label == "fallBackAmbiguous") ? (includeExtra1300 ? 3000 : 2400) : 1800
                #expect(rProjNY.days["2026-11-01"]?.totalSeconds == expectedNYTotal)
                #expect(rProjNY.estimatedDayKeys.contains("2026-11-01"))
            }
        }
    }
}
