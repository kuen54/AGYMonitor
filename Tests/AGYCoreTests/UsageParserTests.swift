import Foundation
import Testing
@testable import AGYCore

@Suite("Core_UsageParser")
struct UsageParserTests {

    @Test("parsePeriod decodes canonical and raw model keys in ModelClass order")
    func parsePeriodAndNormalizeKeys() throws {
        let json: [String: Any] = [
            "grand_total_cost": 18.00,
            "totals_by_model": [
                "gemini-4-carbon-medium": [
                    "input_tokens": 5_000,
                    "output_tokens": 1_000,
                    "cache_read": 20_000,
                    "cache_write": 0,
                    "messages": 3,
                    "cost": 8.25,
                ],
                "gemini-pro-orchestrator-neon": [
                    "input_tokens": 1_000,
                    "output_tokens": 200,
                    "cache_read": 3_000,
                    "cache_write": 0,
                    "messages": 2,
                    "cost": 3.25,
                ],
                "hydrogen": [
                    "input_tokens": 2_000,
                    "output_tokens": 500,
                    "cache_read": 10_000,
                    "cache_write": 500,
                    "messages": 1,
                    "cost": 4.50,
                ],
                "claude-opus-5-5-high": [
                    "input_tokens": 1_000,
                    "output_tokens": 400,
                    "cache_read": 0,
                    "cache_write": 0,
                    "messages": 2,
                    "cost": 2.00,
                ],
            ]
        ]

        let period = try #require(UsageParser.parsePeriod(json))
        #expect(abs(period.cost - 18.00) < 1e-6)
        #expect(period.totalMessages == 8)
        #expect(period.totalTokens == 44_600)
        #expect(period.models.map(\.id) == ["carbon", "neon", "hydrogen", "claude"])

        // Also verify real JSONSerialization (NSNumber-backed) dictionary round-trip
        let wireData = try JSONSerialization.data(withJSONObject: json)
        let wireDict = try #require(JSONSerialization.jsonObject(with: wireData) as? [String: Any])
        let wirePeriod = try #require(UsageParser.parsePeriod(wireDict))
        #expect(wirePeriod == period)
    }

    @Test("parseDailyBreakdown filters by yearMonth and skips 0001-01-01 sentinel dates")
    func parseDailyBreakdownSkipsSentinels() throws {
        let json: [String: Any] = [
            "daily_breakdown": [
                "0001-01-01": [
                    "total_cost": 99.0,
                    "models": ["carbon": ["input_tokens": 100, "output_tokens": 10, "cache_read": 0, "cache_write": 0, "messages": 1, "cost": 99.0]]
                ],
                "2026-10-31": [
                    "total_cost": 1.0,
                    "models": ["flash": ["input_tokens": 500, "output_tokens": 100, "cache_read": 0, "cache_write": 0, "messages": 1, "cost": 1.0]]
                ],
                "2026-11-16": [
                    "total_cost": 3.5,
                    "models": ["argon": ["input_tokens": 2_000, "output_tokens": 300, "cache_read": 4_000, "cache_write": 0, "messages": 4, "cost": 3.5]]
                ],
            ]
        ]

        let nov = try #require(UsageParser.parseDailyBreakdown(json, yearMonth: "2026-11"))
        #expect(nov.count == 1)
        #expect(nov[0].dateString == "2026-11-16")
        #expect(nov[0].day == 16)
        #expect(nov[0].totalTokens == 6_300)

        let all = try #require(UsageParser.parseAllDailyBreakdown(json))
        #expect(all.map(\.dateString) == ["2026-10-31", "2026-11-16"])

        let merged = UsageParser.mergeDailyUsages(all)
        #expect(abs(merged.cost - 4.5) < 1e-6)
        #expect(merged.totalMessages == 5)
        #expect(merged.models.map(\.id) == ["argon", "flash"])
    }

    @Test("parseTimeSection, parseYearTime, and mergeTimeData handle model normalization and bounds")
    func parseAndMergeTime() throws {
        let baseJSON: [String: Any] = [
            "time": [
                "gap_minutes": 10,
                "days": [
                    "0001-01-01": ["intervals": [[0, 600, "carbon"]], "total_seconds": 600],
                    "2026-11-16": [
                        "intervals": [
                            [3600, 7200, "gemini-pro-orchestrator-argon"],
                            [8000, 8000],
                            [-5, 100, "carbon"], // invalid start < 0 -> skipped
                        ],
                        "total_seconds": 3600,
                    ]
                ]
            ]
        ]

        let base = try #require(UsageParser.parseTimeSection(baseJSON))
        #expect(base.gapMinutes == 10)
        #expect(base.days["0001-01-01"] == nil)
        let day16 = try #require(base.days["2026-11-16"])
        #expect(day16.intervals.count == 2)
        #expect(day16.intervals[0].model == "argon")
        #expect(day16.intervals[1].model == nil)

        let override = TimeData(gapMinutes: 10, days: [
            "2026-11-16": DayTimeUsage(intervals: [ActiveInterval(startSec: 0, endSec: 7200, model: "carbon")], totalSeconds: 7200),
            "2026-10-31": DayTimeUsage(intervals: [ActiveInterval(startSec: 82800, endSec: 86400, model: "carbon")], totalSeconds: 3600),
        ])
        let merged = try #require(UsageParser.mergeTimeData(base: base, override: override))
        #expect(merged.days["2026-11-16"]?.totalSeconds == 7200)
        #expect(merged.days["2026-10-31"]?.totalSeconds == 3600)

        let yearJSON: [String: Any] = [
            "year": 2026,
            "gap_minutes": 10,
            "days": [
                "2026-11-16": 5400,
                "2026-11-17": 1,
                "2026-11-18": 0,
                "2026-11-19": true,
                "0001-01-01": 900,
                "2026-11-15": "invalid",
            ]
        ]
        let yearWire = try JSONSerialization.data(withJSONObject: yearJSON)
        let yearWireDict = try #require(JSONSerialization.jsonObject(with: yearWire) as? [String: Any])
        let yearParsed = try #require(UsageParser.parseYearTime(yearWireDict))
        #expect(yearParsed.year == 2026)
        #expect(yearParsed.gapMinutes == 10)
        #expect(yearParsed.days == ["2026-11-16": 5400, "2026-11-17": 1, "2026-11-18": 0])
    }

    @Test("UsageParser rejects 'unknown' and malformed calendar keys across daily breakdown and time parsers")
    func rejectsUnknownAndMalformedDayKeys() throws {
        let modelPayload: [String: Any] = [
            "carbon": ["input_tokens": 100, "output_tokens": 20, "cache_read": 0, "cache_write": 0, "messages": 1, "cost": 1.0]
        ]
        let json: [String: Any] = [
            "daily_breakdown": [
                "unknown": ["total_cost": 5.0, "models": modelPayload],
                "2026-11-xx": ["total_cost": 5.0, "models": modelPayload],
                "2026-02-30": ["total_cost": 5.0, "models": modelPayload],
                "9999-01-01": ["total_cost": 5.0, "models": modelPayload],
                "2026-11-01": ["total_cost": 2.0, "models": modelPayload],
            ],
            "time": [
                "gap_minutes": 10,
                "days": [
                    "unknown": ["intervals": [[0, 60, "carbon"]], "total_seconds": 60],
                    "2026-11-31": ["intervals": [[0, 60, "carbon"]], "total_seconds": 60],
                    "2026-11-01": ["intervals": [[0, 60, "carbon"]], "total_seconds": 60],
                ]
            ],
        ]

        // Neither unknown nor malformed keys enter daily breakdown or cause duplicate day==1 entries
        let all = try #require(UsageParser.parseAllDailyBreakdown(json))
        #expect(all.map(\.dateString) == ["2026-11-01"])
        #expect(all.map(\.day) == [1])

        let nov = try #require(UsageParser.parseDailyBreakdown(json, yearMonth: "2026-11"))
        #expect(nov.map(\.dateString) == ["2026-11-01"])
        #expect(UsageParser.parseDailyBreakdown(json, yearMonth: "unknown") == nil)

        let time = try #require(UsageParser.parseTimeSection(json))
        #expect(Array(time.days.keys) == ["2026-11-01"])

        let yearJSON: [String: Any] = [
            "year": 2026,
            "gap_minutes": 10,
            "days": [
                "unknown": 120,
                "2026-02-29": 300,
                "2026-11-01": 600,
            ]
        ]
        let yearTime = try #require(UsageParser.parseYearTime(yearJSON))
        #expect(yearTime.days == ["2026-11-01": 600])
    }

    @Test("parsePeriod, parseDailyBreakdown, and mergeDailyUsages decode cache cliffs & top-5 workspaces")
    func parseCacheCliffsAndWorkspaces() throws {
        let json: [String: Any] = [
            "grand_total_cost": 45.0,
            "cache_cliffs": 7,
            "cache_cliff_cost": 3.42,
            "workspaces": [
                ["name": "SmallRepo", "cost": 1.0, "tokens": 10_000, "sessions": 1],
                ["name": "AGYMonitor", "cost": 28.5, "tokens": 200_000, "sessions": 6],
                ["name": "   ", "cost": 99.0, "tokens": 1_000, "sessions": 1], // blank name ignored
                ["name": "~", "cost": 9.0, "tokens": 70_000, "sessions": 3],
                ["name": "RepoC", "cost": 4.0, "tokens": 40_000, "sessions": 2],
                ["name": "RepoD", "cost": 2.0, "tokens": 20_000, "sessions": 1],
                ["name": "RepoE", "cost": 0.5, "tokens": 5_000, "sessions": 1],
            ],
            "totals_by_model": [
                "carbon": ["input_tokens": 100_000, "output_tokens": 10_000, "cache_read": 200_000, "cache_write": 0, "messages": 10, "cost": 45.0],
            ],
            "daily_breakdown": [
                "2026-12-01": [
                    "total_cost": 20.0,
                    "cache_cliffs": 2,
                    "cache_cliff_cost": 1.10,
                    "workspaces": [
                        ["name": "AGYMonitor", "cost": 15.0, "tokens": 100_000, "sessions": 3],
                        ["name": "~", "cost": 5.0, "tokens": 40_000, "sessions": 2],
                    ],
                    "models": ["carbon": ["input_tokens": 50_000, "output_tokens": 5_000, "cache_read": 100_000, "cache_write": 0, "messages": 5, "cost": 20.0]],
                ],
                "2026-12-02": [
                    "total_cost": 25.0,
                    "cache_cliffs": 5,
                    "cache_cliff_cost": 2.32,
                    "workspaces": [
                        ["name": "AGYMonitor", "cost": 13.5, "tokens": 100_000, "sessions": 3],
                        ["name": "RepoC", "cost": 4.0, "tokens": 40_000, "sessions": 2],
                    ],
                    "models": ["carbon": ["input_tokens": 50_000, "output_tokens": 5_000, "cache_read": 100_000, "cache_write": 0, "messages": 5, "cost": 25.0]],
                ],
            ],
        ]

        let wire = try JSONSerialization.data(withJSONObject: json)
        let dict = try #require(JSONSerialization.jsonObject(with: wire) as? [String: Any])

        let period = try #require(UsageParser.parsePeriod(dict))
        #expect(period.cacheCliffs == 7)
        #expect(abs(period.cacheCliffCost - 3.42) < 1e-6)
        #expect(period.workspaces.count == 5)
        #expect(period.workspaces.map(\.name) == ["AGYMonitor", "~", "RepoC", "RepoD", "SmallRepo"])

        let days = try #require(UsageParser.parseDailyBreakdown(dict, yearMonth: "2026-12"))
        #expect(days.count == 2)
        #expect(days[0].cacheCliffs == 2)
        #expect(abs(days[0].cacheCliffCost - 1.10) < 1e-6)
        #expect(days[0].workspaces.first?.name == "AGYMonitor")

        let merged = UsageParser.mergeDailyUsages(days)
        #expect(merged.cacheCliffs == 7)
        #expect(abs(merged.cacheCliffCost - 3.42) < 1e-6)
        #expect(merged.workspaces.map(\.name) == ["AGYMonitor", "~", "RepoC"])
        #expect(abs(merged.workspaces[0].cost - 28.5) < 1e-6)
        #expect(merged.workspaces[0].tokens == 200_000)
        #expect(merged.workspaces[0].sessions == 6)

        // Adversarial booleans & negatives are safely rejected / clamped
        let badJSON: [String: Any] = [
            "grand_total_cost": 1.0,
            "cache_cliffs": true,
            "cache_cliff_cost": -5.0,
            "workspaces": [["name": "OK", "cost": -2.0, "tokens": true, "sessions": -3]],
        ]
        let badWire = try JSONSerialization.data(withJSONObject: badJSON)
        let badDict = try #require(JSONSerialization.jsonObject(with: badWire) as? [String: Any])
        let badPeriod = try #require(UsageParser.parsePeriod(badDict))
        #expect(badPeriod.cacheCliffs == 0)
        #expect(badPeriod.cacheCliffCost == 0.0)
        #expect(badPeriod.workspaces == [WorkspaceUsage(name: "OK", cost: 0.0, tokens: 0, sessions: 0)])
    }
}
