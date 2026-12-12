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

    @Test("Schema v5 losslessly migrates v2, v3, and v4 shards and merges workspaces monotonically")
    func schemaV5MigrationAndMonotonicWorkspaces() throws {
        // 1. Legacy v2 flat shard migrates losslessly to Schema v5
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
        #expect(fromV2.schemaVersion == 5)
        #expect(fromV2.days(for: .antigravity)["2026-10-01"]?.totalTokens == 600)
        #expect(fromV2.days(for: .antigravity)["2026-10-01"]?.workspaces == nil)

        // 2. Schema v4 multi-source shard migrates losslessly to Schema v5 preserving all sources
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
        #expect(archive.schemaVersion == 5)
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
        #expect(decoded.schemaVersion == 5)
        let agyDays = UsageArchiveLogic.dailyBreakdown(decoded, yearMonth: "2026-11", sources: [.antigravity])
        #expect(agyDays.count == 1)
        #expect(agyDays[0].workspaces.map(\.name) == ["Alpha", "Beta"])
        #expect(abs(agyDays[0].workspaces[0].cost - 3.5) < 1e-6)
        #expect(agyDays[0].workspaces[0].tokens == 35_000)
        #expect(agyDays[0].workspaces[0].sessions == 4)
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
}
