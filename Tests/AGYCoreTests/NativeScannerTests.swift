import Foundation
import Testing
@testable import AGYCore

// MARK: - Protobuf Test Helpers

private func pbVarint(_ value: UInt64) -> [UInt8] {
    var out: [UInt8] = []
    var v = value
    while true {
        let b = UInt8(v & 0x7F)
        v >>= 7
        if v != 0 {
            out.append(b | 0x80)
        } else {
            out.append(b)
            break
        }
    }
    return out
}

private func pbVarintField(_ fieldNum: UInt64, _ value: UInt64) -> [UInt8] {
    pbVarint((fieldNum << 3) | 0) + pbVarint(value)
}

private func pbLenField(_ fieldNum: UInt64, _ payload: [UInt8]) -> [UInt8] {
    pbVarint((fieldNum << 3) | 2) + pbVarint(UInt64(payload.count)) + payload
}

private func buildGenMetadataBlob(
    inp: UInt64 = 1000,
    out: UInt64 = 200,
    cacheWrite: UInt64 = 4000,
    cacheRead: UInt64 = 500,
    modelId: String? = "gemini-4-carbon",
    modelLabel: String? = nil,
    f2PackedSteps: [UInt64] = [],
    f2VarintSteps: [UInt64] = []
) -> Data {
    var usageStats: [UInt8] = []
    usageStats += pbVarintField(2, inp)
    usageStats += pbVarintField(3, out)
    usageStats += pbVarintField(4, cacheWrite)
    usageStats += pbVarintField(5, cacheRead)

    var chatMeta = pbLenField(4, usageStats)
    if let modelId { chatMeta += pbLenField(19, Array(modelId.utf8)) }
    if let modelLabel { chatMeta += pbLenField(21, Array(modelLabel.utf8)) }

    var root = pbLenField(1, chatMeta)
    if !f2PackedSteps.isEmpty {
        let packed = f2PackedSteps.flatMap(pbVarint)
        root += pbLenField(2, packed)
    }
    for s in f2VarintSteps {
        root += pbVarintField(2, s)
    }
    return Data(root)
}

// MARK: - Native Scanner Core Test Suite

@Suite("NativeScanner Core — Pricing, Protobuf, SWAR JSONL, DST & Binary Cache v4")
struct NativeScannerTests {

    // MARK: - 1. Pricing Catalog & Wildcards

    @Test("Fallback family table has all 25 ordered patterns with opus-5-5 before opus-*")
    func fallbackFamilyPricingOrderAndParity() {
        let patterns = NativePricingCatalog.fallbackFamilyPricing.map(\.pattern)
        #expect(patterns.count == 25)
        let idxOpus55 = patterns.firstIndex(of: "claude-opus-5-5*")
        let idxOpusGen = patterns.firstIndex(of: "claude-opus-*")
        #expect(idxOpus55 != nil && idxOpusGen != nil && idxOpus55! < idxOpusGen!)

        let cat = NativePricingCatalog.fallback
        let cases: [(String, Double, Double, Double, Double)] = [
            ("gemini-4-hydrogen-xhigh", 1.50, 7.50, 1.875, 0.075),
            ("gemini-flash-worker-agy", 1.50, 7.50, 1.875, 0.075),
            ("gemini-pro-orchestrator-neon", 3.00, 15.00, 3.75, 0.15),
            ("gemini-4-neon-high", 3.00, 15.00, 3.75, 0.15),
            ("gemini-pro-orchestrator-argon", 4.00, 20.00, 5.00, 0.20),
            ("gemini-4-argon-medium", 4.00, 20.00, 5.00, 0.20),
            ("gemini-4-carbon-high", 4.00, 20.00, 5.00, 0.20),
            ("gemini-pro-orchestrator", 4.00, 20.00, 5.00, 0.20),
            ("gemini-3.8-flash-lite-low", 0.50, 3.00, 0.625, 0.05),
            ("gemini-3.8-flash-medium", 1.50, 7.50, 1.875, 0.15),
            ("gemini-3.5-flash-lite", 0.30, 2.50, 0.375, 0.03),
            ("gemini-3.5-flash", 1.50, 9.00, 1.875, 0.15),
            ("vertex_ai/gemini-3.0-pro-preview", 2.00, 12.00, 2.50, 0.20),
            ("gemini-2.5-pro-exp", 1.25, 10.00, 1.5625, 0.125),
            ("gemini-2.5-flash-lite", 0.10, 0.40, 0.125, 0.01),
            ("gemini-2.5-flash", 0.30, 2.50, 0.375, 0.03),
            ("gemini-1.5-pro", 2.00, 12.00, 2.50, 0.20),
            ("gemini-1.5-ultra", 4.00, 20.00, 5.00, 0.20),
            ("gemini-2.0-flash-lite", 0.30, 1.50, 0.375, 0.03),
            ("gemini-2.0-flash", 0.75, 3.75, 0.9375, 0.075),
            ("claude-opus-5-5-thinking", 4.00, 20.00, 5.00, 0.20),
            ("claude-opus-4-6", 5.00, 25.00, 6.25, 0.50),
            ("claude-sonnet-4-6", 3.00, 15.00, 3.75, 0.30),
            ("claude-haiku-4-5", 1.00, 5.00, 1.25, 0.10),
            ("gpt-oss-120b-medium", 0.15, 0.60, 0.1875, 0.0375),
        ]
        for (model, inp, out, cw, cr) in cases {
            let r = cat.lookupFallbackPricing(model)
            #expect(r.inputPerM == inp, "input mismatch for \(model)")
            #expect(r.outputPerM == out, "output mismatch for \(model)")
            #expect(r.cacheWritePerM == cw, "cacheWrite mismatch for \(model)")
            #expect(r.cacheReadPerM == cr, "cacheRead mismatch for \(model)")
        }
    }

    @Test("fnmatchCase supports *, ?, [a-z], [!a-z], literal ] and unclosed [")
    func fnmatchCaseSemantics() {
        #expect(NativePricingCatalog.fnmatchCase("gemini-3-pro", pattern: "gemini-*-pro*"))
        #expect(NativePricingCatalog.fnmatchCase("gemini-3.5-pro-exp", pattern: "gemini-3*-pro*"))
        #expect(!NativePricingCatalog.fnmatchCase("Gemini-3-Pro", pattern: "gemini-*-pro*"))
        #expect(NativePricingCatalog.fnmatchCase("abc", pattern: "a?c"))
        #expect(!NativePricingCatalog.fnmatchCase("ac", pattern: "a?c"))
        #expect(NativePricingCatalog.fnmatchCase("b", pattern: "[a-c]"))
        #expect(!NativePricingCatalog.fnmatchCase("d", pattern: "[a-c]"))
        #expect(NativePricingCatalog.fnmatchCase("d", pattern: "[!a-c]"))
        #expect(!NativePricingCatalog.fnmatchCase("b", pattern: "[!a-c]"))
        #expect(NativePricingCatalog.fnmatchCase("]", pattern: "[]a]"))
        #expect(NativePricingCatalog.fnmatchCase("[abc", pattern: "[abc"))
    }

    @Test("LiteLLM JSON parsing rejects corrupt/non-dict/bool/NaN, computes newest_sonnet & enforces list floors")
    func litellmParsingAndLookup() {
        // Non-dict roots & corrupt JSON rejected
        for bad in ["", "[]", "null", "123", "\"str\"", "{broken", "{\"a\":1,}"] {
            #expect(NativePricingCatalog.parseLiteLLMJSON(Data(bad.utf8)) == nil, "should reject \(bad)")
        }
        // Empty dict returns valid fallback catalog
        let emptyCat = NativePricingCatalog.parseLiteLLMJSON(Data("{}".utf8))
        #expect(emptyCat != nil)
        #expect(emptyCat?.source == .fallback)

        // Rich LiteLLM catalog with promo discounts, newest_sonnet, invalid entries, bool/NaN/overflow guards
        let json = """
        {
          "gemini/gemini-2.5-flash": {
            "input_cost_per_token": 0.00000035,
            "output_cost_per_token": 0.00000280,
            "cache_read_input_token_cost": 0.0000000875
          },
          "gemini/gemini-4-carbon": {
            "input_cost_per_token": 2.0e-06,
            "output_cost_per_token": 1.0e-05,
            "cache_read_input_token_cost": 1.0e-07
          },
          "vertex_ai/gemini-4-neon": {
            "input_cost_per_token": 1.5e-06,
            "output_cost_per_token": 7.5e-06,
            "cache_read_input_token_cost": 7.5e-08
          },
          "gemini-3.8-flash": {
            "input_cost_per_token": 7.5e-07,
            "output_cost_per_token": 3.75e-06,
            "cache_read_input_token_cost": 7.5e-08
          },
          "claude-sonnet-4-6": {
            "input_cost_per_token": 3.0e-06,
            "output_cost_per_token": 1.5e-05,
            "cache_creation_input_token_cost": 3.75e-06,
            "cache_read_input_token_cost": 3.0e-07
          },
          "claude-sonnet-5-12": {
            "input_cost_per_token": 3.5e-06,
            "output_cost_per_token": 1.75e-05,
            "cache_creation_input_token_cost": 4.375e-06,
            "cache_read_input_token_cost": 3.5e-07
          },
          "claude-sonnet-6-20260101": {
            "input_cost_per_token": 9.0e-06,
            "output_cost_per_token": 9.0e-05
          },
          "bool-bad": {
            "input_cost_per_token": true,
            "output_cost_per_token": 1.0e-06
          },
          "nan-bad": {
            "input_cost_per_token": NaN,
            "output_cost_per_token": 1.0e-06
          },
          "overflow-bad": {
            "input_cost_per_token": 1e308,
            "output_cost_per_token": 1.0e-06
          },
          "nan-cache-fallback": {
            "input_cost_per_token": 1.0e-06,
            "output_cost_per_token": 2.0e-06,
            "cache_creation_input_token_cost": Infinity,
            "cache_read_input_token_cost": NaN
          },
          "explicit-zero-cache": {
            "input_cost_per_token": 2.0e-06,
            "output_cost_per_token": 4.0e-06,
            "cache_creation_input_token_cost": 0,
            "cache_read_input_token_cost": 0.0
          }
        }
        """

        guard let cat = NativePricingCatalog.parseLiteLLMJSON(Data(json.utf8)) else {
            Issue.record("Failed to parse valid LiteLLM JSON")
            return
        }
        #expect(cat.source == .litellm)

        // newest_sonnet picks claude-sonnet-5-12 (ignoring 8-digit date suffix claude-sonnet-6-20260101!)
        #expect(abs((cat.classPricing[.claude]?.inputPerM ?? 0) - 3.5) < 1e-9)
        #expect(abs((cat.classPricing[.claude]?.outputPerM ?? 0) - 17.5) < 1e-9)

        // Standard list price floor enforced on classPricing and lookups
        #expect(abs((cat.classPricing[.carbon]?.inputPerM ?? 0) - 4.00) < 1e-9)
        #expect(abs((cat.classPricing[.carbon]?.outputPerM ?? 0) - 20.00) < 1e-9)
        #expect(abs((cat.classPricing[.neon]?.inputPerM ?? 0) - 3.00) < 1e-9)
        #expect(abs((cat.classPricing[.neon]?.cacheReadPerM ?? 0) - 0.15) < 1e-9)

        // Effort/provider/bracket/version/alias/claude-dot candidate resolution
        let pFlash = cat.lookupLiteLLMPricing("vertex_ai/gemini-2.5-flash-TIERED-XHIGH@20260101[1m]")
        #expect(pFlash != nil)
        #expect(abs((pFlash?.inputPerM ?? 0) - 0.35) < 1e-9)
        #expect(abs((pFlash?.cacheWritePerM ?? 0) - 0.4375) < 1e-9) // 0.35 * 1.25

        let pOrch = cat.lookupLiteLLMPricing("gemini-pro-orchestrator-high")
        #expect(abs((pOrch?.inputPerM ?? 0) - 4.00) < 1e-9)
        #expect(abs((pOrch?.cacheReadPerM ?? 0) - 0.20) < 1e-9)

        let pNeon = cat.lookupLiteLLMPricing("gemini-pro-orchestrator-neon")
        #expect(abs((pNeon?.inputPerM ?? 0) - 3.00) < 1e-9)

        let p38 = cat.lookupLiteLLMPricing("gemini-3.8-flash-tiered")
        #expect(abs((p38?.inputPerM ?? 0) - 1.50) < 1e-9)

        let pClaudeDot = cat.lookupLiteLLMPricing("anthropic/claude-sonnet-4.6-v1:0")
        #expect(abs((pClaudeDot?.inputPerM ?? 0) - 3.00) < 1e-9)

        // Rejected invalid entries
        #expect(cat.lookupLiteLLMPricing("bool-bad") == nil)
        #expect(cat.lookupLiteLLMPricing("nan-bad") == nil)
        #expect(cat.lookupLiteLLMPricing("overflow-bad") == nil)

        // Non-finite cache fields fall back to 1.25x / 0.1x; explicit 0 preserved
        let pNanCache = cat.lookupLiteLLMPricing("nan-cache-fallback")
        #expect(abs((pNanCache?.cacheWritePerM ?? 0) - 1.25) < 1e-9)
        #expect(abs((pNanCache?.cacheReadPerM ?? 0) - 0.10) < 1e-9)

        let pZeroCache = cat.lookupLiteLLMPricing("explicit-zero-cache")
        #expect(pZeroCache?.cacheWritePerM == 0.0)
        #expect(pZeroCache?.cacheReadPerM == 0.0)
    }

    // MARK: - 2. PricingRefreshMachine Direct Scenarios

    @Test("PricingRefreshMachine handles corrupt cleanup, backoff, stale grace window & single-flight")
    func pricingRefreshMachineScenarios() {
        let now: Double = 1_750_000_000
        var st = PricingRefreshState()

        // Corrupt cache online -> deletes corrupt cache + fetches
        let e1 = PricingRefreshMachine.reduce(
            &st,
            event: .evaluate(offline: false, diskCacheMtimeEpoch: now - 10, diskCacheValid: false, backoffMtimeEpoch: nil, nowEpoch: now)
        )
        #expect(e1 == [.removeCorruptCache, .startNetworkFetch(generation: 1)])
        #expect(st.isFetching)

        // Second evaluate while fetching does not spawn duplicate fetch
        let eDup = PricingRefreshMachine.reduce(
            &st,
            event: .evaluate(offline: false, diskCacheMtimeEpoch: nil, diskCacheValid: false, backoffMtimeEpoch: nil, nowEpoch: now + 1)
        )
        #expect(eDup == [.useFallback])
        #expect(st.generation == 1)

        // Stale failure ignored; matching failure enters 1h backoff
        #expect(PricingRefreshMachine.reduce(&st, event: .fetchFailed(generation: 99, hadUsableStaleCache: false, nowEpoch: now + 2)).isEmpty)
        let eFail = PricingRefreshMachine.reduce(&st, event: .fetchFailed(generation: 1, hadUsableStaleCache: false, nowEpoch: now + 2))
        #expect(eFail == [.writeBackoffMarker(nowEpoch: now + 2), .useFallback])
        #expect(st.phase == .backoff(untilEpoch: now + 2 + 3_600))

        // Within 1h backoff -> suppresses fetch
        let eSup = PricingRefreshMachine.reduce(
            &st,
            event: .evaluate(offline: false, diskCacheMtimeEpoch: nil, diskCacheValid: false, backoffMtimeEpoch: now + 2, nowEpoch: now + 600)
        )
        #expect(eSup == [.useFallback])

        // Stale valid cache ignores backoff, tries fetch, and on failure touches 1h grace window
        let staleMtime = now - 100_000
        let eStale = PricingRefreshMachine.reduce(
            &st,
            event: .evaluate(offline: false, diskCacheMtimeEpoch: staleMtime, diskCacheValid: true, backoffMtimeEpoch: now + 2, nowEpoch: now + 600)
        )
        #expect(eStale == [.startNetworkFetch(generation: 2)])
        let eGrace = PricingRefreshMachine.reduce(&st, event: .fetchFailed(generation: 2, hadUsableStaleCache: true, nowEpoch: now + 605))
        let expectedGraceMtime = (now + 605) - (86_400 - 3_600)
        #expect(eGrace == [.touchStaleCacheGraceWindow(newMtimeEpoch: expectedGraceMtime), .useDiskCache])
        #expect(st.phase == .cachedStale(cachedAtEpoch: expectedGraceMtime))
    }

    // MARK: - 3. Protobuf & Workspace Normalization

    @Test("Protobuf gen_metadata decoding: packed/varint f2, f19 over f21, CE-13n 70-bit reject, merge fallback")
    func protobufGenMetadataDecoding() {
        let b1 = buildGenMetadataBlob(cacheWrite: 8000, modelId: "gemini-4-carbon", modelLabel: "Fallback Label", f2PackedSteps: [1, 2, 130])
        let d1 = NativeScannerLogic.decodeGenMetadataRow(b1)
        #expect(d1.stepIndices == [1, 2, 130])
        #expect(d1.cacheWrite == 8000)
        #expect(d1.model == "gemini-4-carbon")

        // When f19 missing/empty, falls back to f21 model_label
        let b2 = buildGenMetadataBlob(cacheWrite: 2500, modelId: nil, modelLabel: "claude-opus-5-5", f2VarintSteps: [5])
        let d2 = NativeScannerLogic.decodeGenMetadataRow(b2)
        #expect(d2.stepIndices == [5])
        #expect(d2.cacheWrite == 2500)
        #expect(d2.model == "claude-opus-5-5")

        // Non-printable bytes rejected for model string
        let badStr = pbLenField(1, pbLenField(19, [0x01, 0x02, 0x03]) + pbLenField(21, [0xFF, 0xFE]))
        #expect(NativeScannerLogic.decodeGenMetadataRow(Data(badStr)).model == "")

        // CE-13n: 10-byte varint with 10th byte > 1 (> 2^64 - 1) MUST be rejected
        let over64 = Data([0x08] + Array(repeating: UInt8(0xFF), count: 9) + [0x7F])
        let dOver = NativeScannerLogic.decodeGenMetadataRow(over64)
        #expect(dOver.stepIndices.isEmpty && dOver.cacheWrite == 0 && dOver.model.isEmpty)

        // mergeGenMetadataRows: f2 targets + row index fallback + max cacheWrite + first-seen model
        let bNoF2 = buildGenMetadataBlob(cacheWrite: 12000, modelId: "gemini-4-argon", f2PackedSteps: [])
        let bHigherCW = buildGenMetadataBlob(cacheWrite: 15000, modelId: "gemini-4-neon", f2PackedSteps: [1])
        let merged = NativeScannerLogic.mergeGenMetadataRows([
            (index: 0, data: b1),
            (index: 9, data: bNoF2),
            (index: 2, data: bHigherCW),
        ])
        #expect(merged.cacheWritesByStep[1] == 15000)
        #expect(merged.cacheWritesByStep[2] == 8000)
        #expect(merged.cacheWritesByStep[130] == 8000)
        #expect(merged.cacheWritesByStep[9] == 12000)
        #expect(merged.modelsByStep[1] == "gemini-4-carbon") // first-seen wins
        #expect(merged.modelsByStep[9] == "gemini-4-argon")
    }

    @Test("Summary workspace protobuf, URI normalization, best-workspace selection & display name")
    func workspaceURIParsingAndDisplay() {
        let direct = Data(pbLenField(9, Array("file:///opt/work/DeltaCore".utf8)))
        #expect(NativeScannerLogic.decodeSummaryWorkspaceURIs(direct) == ["file:///opt/work/DeltaCore"])

        let nested = Data(pbLenField(9, pbLenField(1, Array("file:///Users/alice/Projects/Repo%20Beta".utf8)) + pbLenField(2, Array("file:///Users/alice".utf8))))
        #expect(NativeScannerLogic.decodeSummaryWorkspaceURIs(nested) == [
            "file:///Users/alice/Projects/Repo%20Beta",
            "file:///Users/alice",
        ])

        #expect(NativeScannerLogic.normalizeWorkspaceURI("file://localhost/opt/my%20app/") == "/opt/my app")
        #expect(NativeScannerLogic.normalizeWorkspaceURI("file:///opt/literal%ZZname") == "/opt/literal%ZZname")
        #expect(NativeScannerLogic.normalizeWorkspaceURI("file:///") == "/")
        #expect(NativeScannerLogic.normalizeWorkspaceURI("   ") == nil)

        let home = "/Users/alice"
        #expect(NativeScannerLogic.pickBestWorkspace(["file:///Users/alice", "file:///Users/alice/Developer/Repo%20Beta"], homeDir: home) == "~/Developer/Repo Beta")
        #expect(NativeScannerLogic.pickBestWorkspace(["file:///Users/alice"], homeDir: home) == "~")
        #expect(NativeScannerLogic.workspaceDisplayName("~/Developer/AGYMonitor/", homeDir: home) == "AGYMonitor")
        #expect(NativeScannerLogic.workspaceDisplayName("/Users/alice", homeDir: home) == "~")
        #expect(NativeScannerLogic.workspaceDisplayName("", homeDir: home) == "unknown")
    }

    // MARK: - 4. Sentinel, ISO-8601 Timestamps, Cache Cliffs & Range Specs

    @Test("Sentinel timestamps, ISO-8601 parsing (CE-13l), formatting & resolveRangeSpec")
    func timestampAndRangeSpecParity() {
        // isSentinelTimestamp: nil/empty -> false (matches Python)
        #expect(!NativeScannerLogic.isSentinelTimestamp(nil))
        #expect(!NativeScannerLogic.isSentinelTimestamp(""))
        #expect(!NativeScannerLogic.isSentinelTimestamp("   "))
        #expect(NativeScannerLogic.isSentinelTimestamp("0001-01-01T00:00:00Z"))
        #expect(NativeScannerLogic.isSentinelTimestamp("0000-01-01"))
        #expect(NativeScannerLogic.isSentinelTimestamp("0999-12-31T00:00:00Z"))
        #expect(NativeScannerLogic.isSentinelTimestamp("1969-12-31T23:59:59Z"))
        #expect(!NativeScannerLogic.isSentinelTimestamp("1970-01-01T00:00:00Z"))
        #expect(!NativeScannerLogic.isSentinelTimestamp("2026-11-16T04:00:00Z"))

        // ISO-8601 parsing & formatting
        let p1 = NativeScannerLogic.parseISOTimestamp("2026-11-16t04:00:10.123456789Z")
        #expect(p1?.epochSec == 1_794_801_610 && p1?.microsec == 123_456 && p1?.tzOffsetSec == 0)
        #expect(NativeScannerLogic.formatISOFromEpoch(epochSec: p1!.epochSec, microsec: p1!.microsec, tzOffsetSec: p1!.tzOffsetSec) == "2026-11-16T04:00:10.123456+00:00")

        let pComma = NativeScannerLogic.parseISOTimestamp("2026-11-16 10:00:00,5+08")
        #expect(pComma?.microsec == 500_000 && pComma?.tzOffsetSec == 28_800)
        #expect(NativeScannerLogic.formatISOFromEpoch(epochSec: pComma!.epochSec, microsec: pComma!.microsec, tzOffsetSec: pComma!.tzOffsetSec) == "2026-11-16T10:00:00.500000+08:00")

        let pLeap = NativeScannerLogic.parseISOTimestamp("2026-12-31T23:59:60Z")
        #expect(pLeap != nil)
        #expect(NativeScannerLogic.formatISOFromEpoch(epochSec: pLeap!.epochSec, microsec: 0, tzOffsetSec: 0) == "2027-01-01T00:00:00+00:00")

        let pCompactOff = NativeScannerLogic.parseISOTimestamp("2026-11-16T10:00:00-0530")
        #expect(pCompactOff?.tzOffsetSec == -19_800)

        // Rejected invalid timestamps
        #expect(NativeScannerLogic.parseISOTimestamp("1970-01-01T00:00:00+08:00") == nil) // negative epoch
        #expect(NativeScannerLogic.parseISOTimestamp("2026-02-29T00:00:00Z") == nil)      // non-leap year
        #expect(NativeScannerLogic.parseISOTimestamp("2026-11-16T10:00:00") == nil)       // naive
        #expect(NativeScannerLogic.parseISOTimestamp("2026-11-16T10:00:00.Z") == nil)     // empty frac

        // resolveRangeSpec in UTC
        let utc = TimeZone(secondsFromGMT: 0)!
        let wed = Date(timeIntervalSince1970: 1_794_960_000) // 2026-11-18T00:00:00Z (Wednesday)
        let rToday = NativeScannerLogic.resolveRangeSpec("today", now: wed, timeZone: utc)
        #expect(rToday?.startDayKey == "2026-11-18" && rToday?.endExclusiveDayKey == "2026-11-19")
        let rWeek = NativeScannerLogic.resolveRangeSpec("week", now: wed, timeZone: utc)
        #expect(rWeek?.startDayKey == "2026-11-16" && rWeek?.endExclusiveDayKey == "2026-11-19")
        let rMonth = NativeScannerLogic.resolveRangeSpec("month", now: wed, timeZone: utc)
        #expect(rMonth?.startDayKey == "2026-11-01" && rMonth?.endExclusiveDayKey == "2026-11-19")
        let rSpan = NativeScannerLogic.resolveRangeSpec("2026-11-01:2026-11-30", now: wed, timeZone: utc)
        #expect(rSpan?.startDayKey == "2026-11-01" && rSpan?.endExclusiveDayKey == "2026-12-01")
        #expect(NativeScannerLogic.resolveRangeSpec("2026-11-30:2026-11-01", now: wed, timeZone: utc) == nil)
        #expect(NativeScannerLogic.resolveRangeSpec("2026-11-16T00:00:00", now: wed, timeZone: utc) == nil)
        #expect(NativeScannerLogic.resolveRangeSpec("9999-01-01", now: wed, timeZone: utc) == nil)
    }

    @Test("Cache cliff thresholds, exact 15% boundary & Int.max overflow safety")
    func cacheCliffMath() {
        // True cliff: prev (10k in, 90k cr -> 100k ctx, 90% hit) -> curr (100k in, 5k cr -> 4.76% hit)
        // excess = min(100_000, int(90_000 * 0.85) - 5_000) = 71_500
        let c1 = NativeScannerLogic.cacheCliffExcessTokens(prevInput: 10_000, prevCacheRead: 90_000, currInput: 100_000, currCacheRead: 5_000)
        #expect(c1.isCliff && c1.excessTokens == 71_500)

        // Exact 15% boundary -> NOT a cliff
        let c15 = NativeScannerLogic.cacheCliffExcessTokens(prevInput: 20_000, prevCacheRead: 100_000, currInput: 85_000, currCacheRead: 15_000)
        #expect(!c15.isCliff && c15.excessTokens == 0)

        // Fresh small reset (< 50% of prev_ctx) -> NOT a cliff
        let cReset = NativeScannerLogic.cacheCliffExcessTokens(prevInput: 20_000, prevCacheRead: 180_000, currInput: 60_000, currCacheRead: 0)
        #expect(!cReset.isCliff && cReset.excessTokens == 0)

        // Int.max overflow safety (must not trap!)
        let cMax = NativeScannerLogic.cacheCliffExcessTokens(prevInput: 1_000, prevCacheRead: Int.max - 1_000, currInput: Int.max - 1_000, currCacheRead: 0)
        #expect(cMax.isCliff && cMax.excessTokens > 0)
    }

    // MARK: - 5. SWAR JSONL Parser, Prefilter, modelUsage, CE-10 & Cache Cliffs

    @Test("SWAR JSONL parser handles prefilter, USER_INPUT, cache_read_tokens shadowing, modelUsage, CHECKPOINT, NaN, malformed JSON & CE-10")
    func swarTranscriptParserEndToEnd() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let genericLine = #"{"step_index":0,"source":"TOOL","type":"GENERIC","status":"DONE","created_at":"2026-11-16T04:00:00Z","payload":"padding_to_exceed_64_bytes_xxxxxxxx"}"#
        let lines = [
            genericLine,
            #"{"step_index":1,"type":"USER_INPUT","created_at":"2026-11-16T04:00:05Z","content":"  <user_request>Build   AGYMonitor   v3.0   pure native</USER_REQUEST>  "}"#,
            // Sentinel line skipped cleanly
            #"{"step_index":2,"type":"PLANNER_RESPONSE","created_at":"0001-01-01T00:00:00Z","model":"gemini-4-carbon","input_tokens":99999,"output_tokens":99999}"#,
            // cache_read_tokens: 0 shadows legacy cache_read: 99999!
            #"{"step_index":3,"type":"PLANNER_RESPONSE","status":"RUNNING","created_at":"2026-11-16T04:01:00Z","model":"gemini-4-carbon-high","input_tokens":10000,"cache_read_tokens":0,"cache_read":99999,"output_tokens":50}"#,
            // Streaming upgrade for step 3 + SQLite cache_write supplement
            #"{"step_index":3,"type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-16T04:01:05Z","model":"gemini-4-carbon-high","input_tokens":10000,"cache_read_tokens":90000,"output_tokens":500}"#,
            // CHECKPOINT with nested modelUsage + inherits lastKnownModel
            #"{"step_index":4,"type":"CHECKPOINT","status":"DONE","created_at":"2026-11-16T04:02:00Z","modelUsage":{"inputTokens":"100000","cacheReadTokens":5000.9,"outputTokens":200}}"#,
            // Non-finite NaN/Infinity tokens -> 0 (not skipped line, timestamp still counted!)
            #"{"step_index":5,"type":"PLANNER_RESPONSE","created_at":"2026-11-16T04:03:00Z","model":"gemini-4-carbon-high","input_tokens":NaN,"output_tokens":Infinity,"cache_read_tokens":-Infinity}"#,
            // Non-integer step_index (bool) -> unindexed step + timestamp fallback when created_at is null
            #"{"step_index":true,"type":"PLANNER_RESPONSE","created_at":null,"timestamp":"2026-11-16T04:04:00Z","model":"<unknown>","input_tokens":300,"output_tokens":100}"#,
            // Malformed lines -> skippedLines
            #"not valid json {{{"#,
            #"{"bad":"\q"}"#,
            #"[]"#,
        ].joined(separator: "\n") + "\n"

        let entry = NativeScannerLogic.parseTranscriptData(
            Data(lines.utf8),
            convId: "conv-swar",
            sqliteCacheWrites: [3: 12_000],
            sqliteModels: [:],
            gapMinutes: 10,
            timeZone: utc
        )

        #expect(entry.prefilteredLines == 1)
        #expect(entry.sentinelTsLines == 1)
        #expect(entry.skippedLines == 3)
        #expect(entry.firstMsg == "Build AGYMonitor v3.0 pure native")
        #expect(entry.sqliteSupplementedSteps == 1)
        #expect(entry.cpSteps == [4])
        #expect(entry.cpByDay["2026-11-16"] == 1)

        // Step 3 upgraded & supplemented with sqlite cache_write=12_000
        let s3 = entry.steps[3]
        #expect(s3?.inputTokens == 10_000)
        #expect(s3?.cacheRead == 90_000)
        #expect(s3?.outputTokens == 500)
        #expect(s3?.cacheWrite == 12_000)

        // Step 4 CHECKPOINT parsed string "100000" and truncated float 5000.9 -> 5000, triggering a cache cliff!
        let s4 = entry.steps[4]
        #expect(s4?.inputTokens == 100_000)
        #expect(s4?.cacheRead == 5_000)
        #expect(s4?.model == "gemini-4-carbon-high")
        #expect(entry.cliffs["2026-11-16"]?["gemini-4-carbon-high"] == NativeCliffAccum(count: 1, excessTokens: 71_500))

        // Unindexed step (step_index: true) used timestamp fallback and inherited lastKnownModel
        #expect(entry.unindexed.count == 1)
        #expect(entry.unindexed[0].dayKey == "2026-11-16")
        #expect(entry.unindexed[0].model == "gemini-4-carbon-high")
        #expect(entry.countersByDay["2026-11-16"]?.nullMsgId == 1)
        #expect(entry.countersByDay["2026-11-16"]?.usageUpgraded == 1)

        // CE-10 commutativity: null-ts before ts-line == ts-line before null-ts
        let lNull = #"{"type":"PLANNER_RESPONSE","step_index":1,"created_at":null,"model":"gemini-4-carbon","output_tokens":100}"#
        let lTs = #"{"type":"PLANNER_RESPONSE","step_index":1,"created_at":"2026-11-15T10:00:00Z","model":"gemini-4-carbon","output_tokens":500}"#
        let eNullFirst = NativeScannerLogic.parseTranscriptData(Data((lNull + "\n" + lTs + "\n").utf8), convId: "ce10", timeZone: utc)
        let eTsFirst = NativeScannerLogic.parseTranscriptData(Data((lTs + "\n" + lNull + "\n").utf8), convId: "ce10", timeZone: utc)
        #expect(eNullFirst.steps[1]?.dayKey == "2026-11-15")
        #expect(eNullFirst.steps[1]?.hasNoTimestamp == false)
        #expect(eNullFirst.agg == eTsFirst.agg)
        #expect(eNullFirst.aggNoTs.isEmpty)
    }

    // MARK: - 6. DST-Exact Active Time (CE-09a/b), Multi-Surface Aggregation & Oracle JSON

    @Test("CE-09a/b DST fall-back (America/New_York) & midnight spring-forward (America/Havana) preserve exact UTC seconds")
    func dstExactActiveTimeSplitting() {
        // CE-09a: America/New_York 2026-11-01 fall-back (04:30Z..07:30Z = 3h = 10,800s)
        let ny = TimeZone(identifier: "America/New_York")!
        let a1 = NativeScannerLogic.parseISOTimestamp("2026-11-01T04:30:00Z")!.epochSec
        let b1 = NativeScannerLogic.parseISOTimestamp("2026-11-01T07:30:00Z")!.epochSec
        #expect(b1 - a1 == 10_800)

        let nyFile = NativeDiscoveredFile(path: "/ny/t.jsonl", convId: "ny-1", surface: "antigravity-cli", project: "ny", dbPath: nil, inode: 1, mtimeNs: 1, size: 1, dbSig: .zero)
        let nyEntry = NativeParsedFileEntry(convId: "ny-1", time: [NativeTimeIntervalTriple(startEpoch: a1, endEpoch: b1, modelCounts: ["carbon": 1])])
        let nyReport = NativeScannerLogic.aggregate(
            entries: [(nyFile, nyEntry)],
            startDayKey: "2026-11-01",
            endExclusiveDayKey: "2026-11-02",
            pricing: .fallback,
            homeDir: "/Users/test",
            timeZone: ny
        )
        #expect(nyReport.time.days["2026-11-01"]?.totalSeconds == 10_800)

        // CE-09b: America/Havana 2026-03-08 midnight spring-forward (04:30Z..05:30Z = 1h = 3,600s across Mar 7 & Mar 8)
        let hav = TimeZone(identifier: "America/Havana")!
        let a2 = NativeScannerLogic.parseISOTimestamp("2026-03-08T04:30:00Z")!.epochSec
        let b2 = NativeScannerLogic.parseISOTimestamp("2026-03-08T05:30:00Z")!.epochSec
        #expect(b2 - a2 == 3_600)

        let havFile = NativeDiscoveredFile(path: "/hav/t.jsonl", convId: "hav-1", surface: "antigravity-cli", project: "hav", dbPath: nil, inode: 2, mtimeNs: 1, size: 1, dbSig: .zero)
        let havEntry = NativeParsedFileEntry(convId: "hav-1", time: [NativeTimeIntervalTriple(startEpoch: a2, endEpoch: b2, modelCounts: ["carbon": 1])])
        let havReport = NativeScannerLogic.aggregate(
            entries: [(havFile, havEntry)],
            startDayKey: "2026-03-07",
            endExclusiveDayKey: "2026-03-09",
            pricing: .fallback,
            homeDir: "/Users/test",
            timeZone: hav
        )
        let mar7 = havReport.time.days["2026-03-07"]
        let mar8 = havReport.time.days["2026-03-08"]
        #expect((mar7?.totalSeconds ?? 0) == 1_800)
        #expect((mar8?.totalSeconds ?? 0) == 1_800)
        #expect(mar7?.intervals == [ActiveInterval(startSec: 84_600, endSec: 86_400, model: "carbon")])
        #expect(mar8?.intervals == [ActiveInterval(startSec: 3_600, endSec: 5_400, model: "carbon")])
    }

    @Test("Multi-surface dedup, Top-5 workspaces, year time & strict toOracleJSONObject round-trip")
    func multiSurfaceAggregationAndOracleJSON() throws {
        let utc = TimeZone(secondsFromGMT: 0)!
        let home = "/Users/dev"

        let cliLines = [
            #"{"step_index":0,"type":"USER_INPUT","created_at":"2026-11-16T06:00:00Z","content":"Dedup test"}"#,
            #"{"step_index":5,"type":"PLANNER_RESPONSE","created_at":"2026-11-16T06:00:05Z","model":"gemini-4-carbon-high","input_tokens":5000,"cache_read_tokens":10000,"output_tokens":600}"#,
        ].joined(separator: "\n") + "\n"
        let deskLines = [
            #"{"step_index":5,"type":"PLANNER_RESPONSE","created_at":"2026-11-16T06:00:05Z","model":"gemini-4-carbon-high","input_tokens":5000,"cache_read_tokens":10000,"output_tokens":600}"#,
            #"{"step_index":8,"type":"CHECKPOINT","created_at":"2026-11-16T06:01:00Z","model":"gemini-4-carbon-high","input_tokens":2000,"cache_read_tokens":15000,"output_tokens":300}"#,
        ].joined(separator: "\n") + "\n"

        let eCli = NativeScannerLogic.parseTranscriptData(Data(cliLines.utf8), convId: "dup-conv", timeZone: utc)
        let eDesk = NativeScannerLogic.parseTranscriptData(Data(deskLines.utf8), convId: "dup-conv", timeZone: utc)
        let fCli = NativeDiscoveredFile(path: "/cli/dup", convId: "dup-conv", surface: "antigravity-cli", project: "~/Developer/AGYMonitor", dbPath: nil, inode: 10, mtimeNs: 1, size: 1, dbSig: .zero)
        let fDesk = NativeDiscoveredFile(path: "/desk/dup", convId: "dup-conv", surface: "antigravity", project: "~/Developer/AGYMonitor", dbPath: nil, inode: 11, mtimeNs: 1, size: 1, dbSig: .zero)

        let report = NativeScannerLogic.aggregate(
            entries: [(fCli, eCli), (fDesk, eDesk)],
            startDayKey: "2026-11-16",
            endExclusiveDayKey: "2026-11-17",
            pricing: .fallback,
            homeDir: home,
            includeSessions: true,
            gapMinutes: 10,
            skippedEncryptedPB: 2,
            cacheHits: 1,
            cacheMisses: 1,
            timeZone: utc
        )

        #expect(report.period.totalMessages == 2)
        #expect(report.period.totalInput == 7_000)
        #expect(report.period.totalCacheRead == 25_000)
        #expect(report.period.totalOutput == 900)
        #expect(report.diagnostics.uniqueMessages == 2)
        #expect(report.diagnostics.checkpointSteps == 1)
        #expect(report.diagnostics.skippedEncryptedPB == 2)
        #expect(report.period.workspaces == [WorkspaceUsage(name: "AGYMonitor", cost: report.period.cost, tokens: 32_900, sessions: 1)])
        #expect(report.sessions?.count == 1)
        #expect(report.sessions?.first?.firstMessage == "Dedup test")
        #expect(report.time.days["2026-11-16"]?.totalSeconds == 60)

        // Oracle JSON round-trip (with & without sessions)
        let objWith = report.toOracleJSONObject(includeSessions: true)
        #expect(objWith["sessions"] != nil)
        #expect(objWith["script_version"] as? String == "3.4.0")
        #expect(UsageParser.parsePeriod(objWith) == report.period)
        #expect(UsageParser.parseAllDailyBreakdown(objWith) == report.dailyBreakdown)
        #expect(UsageParser.parseTimeSection(objWith) == report.time)

        let dataWith = try JSONSerialization.data(withJSONObject: objWith)
        let decodedWith = try JSONSerialization.jsonObject(with: dataWith) as! [String: Any]
        let rtPeriod = UsageParser.parsePeriod(decodedWith)
        #expect(rtPeriod != nil)
        #expect(abs((rtPeriod?.cost ?? -1) - report.period.cost) < 1e-12)
        #expect(rtPeriod?.totalTokens == report.period.totalTokens)
        #expect(rtPeriod?.totalMessages == report.period.totalMessages)
        #expect(rtPeriod?.workspaces.map(\.name) == report.period.workspaces.map(\.name))
        let rtDaily = UsageParser.parseAllDailyBreakdown(decodedWith)
        #expect(rtDaily?.count == 1)
        #expect(abs((rtDaily?.first?.cost ?? -1) - (report.dailyBreakdown.first?.cost ?? -2)) < 1e-12)
        #expect(rtDaily?.first?.totalTokens == report.dailyBreakdown.first?.totalTokens)
        #expect(UsageParser.parseTimeSection(decodedWith) == report.time)

        let objWithout = report.toOracleJSONObject(includeSessions: false)
        #expect(objWithout["sessions"] == nil)

        // aggregateYearTime covers all 365 days of 2026
        let yrDays = NativeScannerLogic.aggregateYearTime(entries: [(fCli, eCli), (fDesk, eDesk)], year: 2026, gapMinutes: 10, timeZone: utc)
        #expect(yrDays.count == 365)
        #expect(yrDays["2026-11-16"] == 60)
        #expect(yrDays["2026-01-01"] == 0)
        #expect(NativeScannerLogic.aggregateYearTime(entries: [(fCli, eCli)], year: 9999, timeZone: utc).isEmpty)
    }

    // MARK: - 7. Binary Scan Cache v4 Codec ("AGY3" + fmtVer=4)

    @Test("Binary scan cache v4 round-trips deterministically & safely rejects legacy v3/truncation/corruption")
    func binaryScanCacheV4Codec() {
        let entry = NativeParsedFileEntry(
            convId: "conv-bin-1",
            inode: 987_654_321,
            mtimeNs: 1_794_801_600_123_456_789,
            size: 4096,
            dbSig: NativeDBSignature(dbMtimeNs: 111, dbSize: 222, walMtimeNs: 333, walSize: 444),
            peekTs: "2026-11-16T04:00:00+00:00",
            firstMsg: "Hello 世界",
            firstTs: "2026-11-16T04:00:00+00:00",
            agg: ["2026-11-16": ["gemini-4-carbon": NativeModelTokenAccum(inputTokens: 1000, outputTokens: 200, cacheWrite: 300, cacheRead: 4000, messages: 2)]],
            aggNoTs: ["unknown": ["": NativeModelTokenAccum(inputTokens: 10, outputTokens: 5, cacheWrite: 0, cacheRead: 0, messages: 1)]],
            cliffs: ["2026-11-16": ["gemini-4-carbon": NativeCliffAccum(count: 1, excessTokens: 71_500)]],
            cliffsNoTs: [:],
            cpSteps: [4, 9],
            cpByDay: ["2026-11-16": 2],
            cpNoTs: 1,
            steps: [1: NativeStepRecord(dayKey: "2026-11-16", model: "gemini-4-carbon", inputTokens: 1000, outputTokens: 200, cacheWrite: 300, cacheRead: 4000, hasNoTimestamp: false)],
            unindexed: [NativeStepRecord(dayKey: "unknown", model: "", inputTokens: 10, outputTokens: 5, cacheWrite: 0, cacheRead: 0, hasNoTimestamp: true)],
            countersByDay: ["2026-11-16": NativeDayLineCounters(rawUsage: 3, uniqueMessages: 2, nullMsgId: 0, usageUpgraded: 1)],
            countersNoTs: NativeDayLineCounters(rawUsage: 1, uniqueMessages: 1, nullMsgId: 1, usageUpgraded: 0),
            skippedLines: 2,
            sentinelTsLines: 1,
            sqliteSupplementedSteps: 1,
            prefilteredLines: 5,
            nullTsLines: 1,
            time: [NativeTimeIntervalTriple(startEpoch: 1_794_801_600, endEpoch: 1_794_801_900, modelCounts: ["carbon": 2, "flash": 1])],
            timeEventLines: 7
        )

        let tzStamp = NativeScannerLogic.timeZoneStamp(for: TimeZone(secondsFromGMT: 0)!)
        let files = ["/path/a/transcript.jsonl": entry]

        let encoded1 = NativeScannerLogic.encodeScanCacheBinary(files: files, tzStamp: tzStamp, gapMinutes: 10)
        let encoded2 = NativeScannerLogic.encodeScanCacheBinary(files: files, tzStamp: tzStamp, gapMinutes: 10)
        #expect(encoded1 == encoded2) // Byte-for-byte deterministic
        #expect(Array(encoded1.prefix(4)) == [0x41, 0x47, 0x59, 0x33]) // "AGY3"
        #expect(Array(encoded1[4..<8]) == [0x04, 0x00, 0x00, 0x00]) // scanCacheFormatVersion == 4

        // Legacy v3 payload (with valid recomputed FNV-1a32 checksum) must be rejected so poisoned v3 caches rebuild
        var legacyV3 = encoded1
        legacyV3[4] = 0x03
        var fnv: UInt32 = 2_166_136_261
        for byte in legacyV3.dropLast(4) {
            fnv ^= UInt32(byte)
            fnv = fnv &* 16_777_619
        }
        let crcBase = legacyV3.count - 4
        legacyV3[crcBase] = UInt8(truncatingIfNeeded: fnv)
        legacyV3[crcBase + 1] = UInt8(truncatingIfNeeded: fnv >> 8)
        legacyV3[crcBase + 2] = UInt8(truncatingIfNeeded: fnv >> 16)
        legacyV3[crcBase + 3] = UInt8(truncatingIfNeeded: fnv >> 24)
        #expect(NativeScannerLogic.decodeScanCacheBinary(legacyV3, expectedTZStamp: tzStamp, expectedGapMinutes: 10) == nil)

        let decoded = NativeScannerLogic.decodeScanCacheBinary(encoded1, expectedTZStamp: tzStamp, expectedGapMinutes: 10)
        #expect(decoded == files)

        // Mismatched TZ stamp or gapMinutes invalidates cache
        #expect(NativeScannerLogic.decodeScanCacheBinary(encoded1, expectedTZStamp: "Other|0|0", expectedGapMinutes: 10) == nil)
        #expect(NativeScannerLogic.decodeScanCacheBinary(encoded1, expectedTZStamp: tzStamp, expectedGapMinutes: 15) == nil)

        // Every single prefix truncation must safely return nil without crashing
        for len in 0..<encoded1.count {
            #expect(NativeScannerLogic.decodeScanCacheBinary(encoded1.prefix(len), expectedTZStamp: tzStamp, expectedGapMinutes: 10) == nil)
        }

        // Single-bit flips across header, payload, and checksum must be rejected
        for idx in [0, 4, 12, encoded1.count / 2, encoded1.count - 1] {
            var flipped = encoded1
            flipped[idx] ^= 0x01
            #expect(NativeScannerLogic.decodeScanCacheBinary(flipped, expectedTZStamp: tzStamp, expectedGapMinutes: 10) == nil)
        }

        // Trailing garbage rejected
        var withExtra = encoded1
        withExtra.append(0x00)
        #expect(NativeScannerLogic.decodeScanCacheBinary(withExtra, expectedTZStamp: tzStamp, expectedGapMinutes: 10) == nil)
    }

    @Test("Edge parity: Top-5 workspace cap & tie-break, cross-surface CE-10 & cliff dedup, prefilter sentinel, created_at empty vs null, escaped JSON keys")
    func edgeParityTests() {
        let utc = TimeZone(secondsFromGMT: 0)!
        let home = "/Users/dev"

        // 1. Prefilter sentinel + created_at "" vs null + escaped JSON key "\u0074ype"
        let sentinelGeneric = #"{"step_index":0,"type":"GENERIC","created_at":"0001-01-01T00:00:00Z","padding":"012345678901234567890123456789"}"#
        let emptyCreatedAt = #"{"step_index":1,"\u0074ype":"PLANNER_RESPONSE","created_at":"","timestamp":"2026-11-16T05:00:00Z","model":"gemini-4-carbon","input_tokens":1000,"output_tokens":100}"#
        let nullCreatedAt = #"{"step_index":2,"type":"PLANNER_RESPONSE","created_at":null,"timestamp":"2026-11-16T05:00:10Z","model":"gemini-4-carbon","input_tokens":1000,"output_tokens":100}"#
        let eEdge = NativeScannerLogic.parseTranscriptData(
            Data([sentinelGeneric, emptyCreatedAt, nullCreatedAt].joined(separator: "\n").utf8),
            convId: "edge-1",
            timeZone: utc
        )
        #expect(eEdge.prefilteredLines == 1)
        #expect(eEdge.sentinelTsLines == 1)
        // step 1 had created_at: "" (non-null -> does NOT fall back to timestamp!) -> nullTsLines == 1, dayKey == "unknown"
        #expect(eEdge.nullTsLines == 1)
        #expect(eEdge.steps[1]?.hasNoTimestamp == true)
        #expect(eEdge.steps[1]?.dayKey == "unknown")
        // step 2 had created_at: null -> fell back to timestamp -> 2026-11-16
        #expect(eEdge.steps[2]?.hasNoTimestamp == false)
        #expect(eEdge.steps[2]?.dayKey == "2026-11-16")

        // 2. Cross-surface CE-10 upgrade + cache cliff dedup (must NOT double-count cliff!)
        let cliffNullLine = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":null,"model":"gemini-4-carbon-high","input_tokens":10000,"cache_read_tokens":90000,"output_tokens":500}"#
        let cliffStep1Ts = #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-11-16T05:00:00Z","model":"gemini-4-carbon-high","input_tokens":10000,"cache_read_tokens":90000,"output_tokens":500}"#
        let cliffStep2 = #"{"step_index":2,"type":"PLANNER_RESPONSE","created_at":"2026-11-16T05:06:00Z","model":"gemini-4-carbon-high","input_tokens":100000,"cache_read_tokens":5000,"output_tokens":600}"#
        let surfA = NativeScannerLogic.parseTranscriptData(Data([cliffNullLine, cliffStep2].joined(separator: "\n").utf8), convId: "cliff-multi", timeZone: utc)
        let surfB = NativeScannerLogic.parseTranscriptData(Data([cliffStep1Ts, cliffStep2].joined(separator: "\n").utf8), convId: "cliff-multi", timeZone: utc)
        let fA = NativeDiscoveredFile(path: "/a", convId: "cliff-multi", surface: "antigravity-cli", project: "/Users/dev/RepoA", dbPath: nil, inode: 1, mtimeNs: 1, size: 1, dbSig: .zero)
        let fB = NativeDiscoveredFile(path: "/b", convId: "cliff-multi", surface: "antigravity", project: "/Users/dev/RepoA", dbPath: nil, inode: 2, mtimeNs: 1, size: 1, dbSig: .zero)

        let multiReport = NativeScannerLogic.aggregate(
            entries: [(fA, surfA), (fB, surfB)],
            startDayKey: "2026-11-16",
            endExclusiveDayKey: "2026-11-17",
            pricing: .fallback,
            homeDir: home,
            timeZone: utc
        )
        #expect(multiReport.period.cacheCliffs == 1)
        #expect(abs(multiReport.period.cacheCliffCost - 0.2717) < 1e-6)
        #expect(multiReport.dailyBreakdown.count == 1)
        #expect(multiReport.dailyBreakdown[0].dateString == "2026-11-16") // CE-10 upgraded unknown -> 2026-11-16

        // 3. Top-5 workspace cap & tie-breaking (6 workspaces -> 6th dropped, lexicographical tie-break)
        let wsSpecs: [(String, String, Int)] = [
            ("c1", "/Users/dev/Alpha", 100_000),
            ("c2", "/Users/dev/Beta", 80_000),
            ("c3", "/Users/dev/Gamma", 80_000), // ties with Beta -> Beta < Gamma
            ("c4", "/Users/dev", 60_000),       // displays as "~"
            ("c5", "/opt/work/Delta", 40_000),
            ("c6", "/Users/dev/ZetaTail", 5_000),
        ]
        let wsEntries: [(NativeDiscoveredFile, NativeParsedFileEntry)] = wsSpecs.enumerated().map { idx, spec in
            let line = "{\"step_index\":1,\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"2026-11-16T06:00:00Z\",\"model\":\"gemini-4-carbon-high\",\"input_tokens\":\(spec.2),\"output_tokens\":500}\n"
            let ent = NativeScannerLogic.parseTranscriptData(Data(line.utf8), convId: spec.0, timeZone: utc)
            let f = NativeDiscoveredFile(path: "/ws/\(idx)", convId: spec.0, surface: "antigravity-cli", project: spec.1, dbPath: nil, inode: UInt64(idx + 1), mtimeNs: 1, size: 1, dbSig: .zero)
            return (f, ent)
        }
        let wsReport = NativeScannerLogic.aggregate(
            entries: wsEntries,
            startDayKey: "2026-11-16",
            endExclusiveDayKey: "2026-11-17",
            pricing: .fallback,
            homeDir: home,
            timeZone: utc
        )
        #expect(wsReport.period.workspaces.count == 5)
        #expect(wsReport.period.workspaces.map(\.name) == ["Alpha", "Beta", "Gamma", "~", "Delta"])
        #expect(wsReport.dailyBreakdown.first?.workspaces.map(\.name) == ["Alpha", "Beta", "Gamma", "~", "Delta"])

        // 4. Exact single-rounding IEEE-754 -> 10^-4 parity (1-ULP straddle around exact decimal 3.56375)
        let belowHalfway = Double(bitPattern: 0x400c_828f_5c28_f5c2)      // 3.56374999999999975131 < 3.56375 (naive *10000 double-rounds to 3.5638!)
        let belowFromSum = [0.6975, 0.89, 1.1625, 0.81375].reduce(0.0, +) // 0x400c828f5c28f5c2
        let aboveHalfway = Double(bitPattern: 0x400c_828f_5c28_f5c3)      // 3.56375000000000019540 > 3.56375
        #expect(NativeScannerLogic.safeCost(belowHalfway) == 3.5637)
        #expect(NativeScannerLogic.safeCost(belowFromSum) == 3.5637)
        #expect(NativeScannerLogic.safeCost(aboveHalfway) == 3.5638)
        #expect(NativeScannerLogic.safeCost(0.00006) == 0.0001)
        #expect(NativeScannerLogic.safeCost(0.00004) == 0.0)

        // 5. Streaming >32KB gen_metadata decoder skips huge unrelated payloads while matching decodeGenMetadataRow
        let bigUnrelated = pbLenField(1, [UInt8](repeating: 0x5A, count: 120_000))
        let usageMsg = pbVarintField(1, 5000) + pbVarintField(4, 12_345)
        let innerBytes = pbLenField(2, [2, 7])
            + pbLenField(1, bigUnrelated + pbLenField(4, usageMsg) + pbLenField(19, Array("gemini-4-neon-xhigh".utf8)))
        let inner = Data(innerBytes)
        var readBytesTotal = 0
        let streamDecoded = NativeScannerLogic.decodeGenMetadataStream(totalBytes: inner.count) { off, cnt, outBuf in
            guard off >= 0, cnt >= 0, off + cnt <= inner.count else { return false }
            readBytesTotal += cnt
            inner.copyBytes(to: outBuf, from: off..<(off + cnt))
            return true
        }
        let directDecoded = NativeScannerLogic.decodeGenMetadataRow(inner)
        #expect(streamDecoded.stepIndices == directDecoded.stepIndices)
        #expect(streamDecoded.cacheWrite == directDecoded.cacheWrite)
        #expect(streamDecoded.model == directDecoded.model)
        #expect(streamDecoded.cacheWrite == 12_345)
        #expect(readBytesTotal < 12_000) // Never reads the 120 KB skipped payload!
    }
}
