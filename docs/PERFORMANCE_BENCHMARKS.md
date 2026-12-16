# AGYMonitor Performance Benchmarks (`5d4b208` vs `swarm/perf-engine`)

## Executive Summary

Across the 8 core computational, parsing, telemetry, and IPC files owned by `perf-engine`, this pass delivers **>= 100x speedups on three primary bottlenecks** (peaking at **147.9x** on transcript scanning, **136.8x** on warm app-to-script IPC refresh, and **108.2x** on year grid aggregation), **10x–41x speedups** across civil-date formatting, pricing resolution, Marching-Squares contour fields, instruments, and usage JSON parsing, and **2x–6.6x speedups** across Python cold/warm scanning and active-time splitting — while simultaneously cutting total owned code from **6,692 LOC to 3,952 LOC (-40.9%)** and resolving **all 15 `@perf-engine` formal counterexamples + 2 live property-test bugs**.

---

## Test Environment & Synthetic Workload

| Property | Value |
|---|---|
| **Machine / CPU** | Apple M5 Pro (18 logical cores) |
| **Memory** | 48 GB unified memory (`51,539,607,552` bytes) |
| **OS** | macOS 26.4 (`Build 25E246`) |
| **Swift** | Apple Swift 6.3.3 (`swiftlang-6.3.3.1.3`, `-O` release build for benchmarks) |
| **Python** | `/usr/bin/python3` — Python 3.9.6 |
| **Baseline Revision** | `5d4b208` (`v2.0.4`) |
| **Synthetic Dataset** | Deterministic (`scripts/benchmark.py`): **180 sessions**, **21,771 JSONL lines** (**41.8 MB** / `43,861,514` bytes across 3 surfaces), **60 SQLite `gen_metadata` DBs**, **2,000 LiteLLM pricing entries**, **365-day** active-time & year-grid workloads |

---

## Head-to-Head Benchmark Results (`--compare-git 5d4b208`)

Measured in a single head-to-head run via `/usr/bin/python3 scripts/benchmark.py --compare-git 5d4b208` (median wall-clock milliseconds per operation; Swift harnesses compiled with `swiftc -O`).

| Benchmark | `5d4b208` Base (ms) | `swarm/perf-engine` Opt (ms) | Speedup | Digest Parity |
|---|---:|---:|---:|---|
| **`swift_transcript_scan_50x`** | 2,042.790 | **13.815** | **147.9x** | Exact (`1717350`) |
| **`swift_usage_script_client_warm`** | 148.918 | **1.088** | **136.8x** | Exact (`$170.4303`) |
| **`swift_time_year_grid_200x`** | 287.075 | **2.653** | **108.2x** | Exact (`239134000`) |
| **`swift_date_keys_50k`** | 151.346 | **3.684** | **41.1x** | Exact (`2370833`) |
| **`py_pricing_cost_20k`** | 100.469 | **3.940** | **25.5x** | Exact (`546.6062`) |
| **`swift_instruments_year_contour_200x`** | 175.121 | **7.333** | **23.9x** | Exact (`453849.6667`) |
| **`swift_instruments_other_1k`** | 133.842 | **7.919** | **16.9x** | Exact (`164928.8889`) |
| **`swift_usage_parser_200x`** | 424.300 | **38.937** | **10.9x** | Exact (`779056.0`) |
| **`py_build_time_days_365d`** | 26.267 | **3.990** | **6.6x** | Exact (`6566400`) |
| **`swift_live_telemetry_5k`** | 30.992 | **5.962** | **5.2x** | Exact (`386870.8970`) |
| **`swift_date_parse_iso8601_50k`** | 19.104 | **3.808** | **5.0x** | Sub-µs exact* |
| **`py_scan_warm`** | 13.771 | **2.789** | **4.9x** | Exact (`$170.4303`, `345548s`, `180 hits`) |
| **`py_scan_cold`** | 209.888 | **105.708** | **2.0x** | Exact (`$170.4303`, `345548s`, `3870 unique`) |
| **`py_parse_iso_ts_10k`** | 19.731 | **10.505** | **1.9x** | Exact (`1667`) |
| **`py_decode_gen_metadata_10k`** | 72.084 | **41.796** | **1.7x** | Exact (`42785000`) |
| **`py_cli_warm_subprocess`** | 78.502 | **53.592** | **1.5x** | Exact (`$170.4303`) |
| **`py_cli_time_year`** | 68.647 | **51.847** | **1.3x** | Exact (`345548s`) |

\*`swift_date_parse_iso8601_50k`: baseline `ISO8601DateFormatter` rounds 9-digit fractional seconds to milliseconds (`26169257.171790`), whereas the optimized UTF-8 RFC3339 parser retains full fractional precision (`26169257.169803`, mean delta `0.04 µs/timestamp`). All 16 other benchmarks match bit-for-bit.

---

## Code-Diet Summary (`6,692 -> 3,952 LOC`, `-40.9%`)

| File | Baseline (`5d4b208`) | Optimized (`swarm/perf-engine`) | Delta |
|---|---:|---:|---:|
| `Resources/analyze_usage.py` | 2,481 | 1,439 | -1,042 (-42.0%) |
| `Sources/UsageScriptClient.swift` | 95 | 119 | +24 (+25.3%) |
| `Sources/Core_Instruments.swift` | 1,421 | 668 | -753 (-53.0%) |
| `Sources/Core_LiveTelemetry.swift` | 1,169 | 488 | -681 (-58.3%) |
| `Sources/Core_Transcript.swift` | 671 | 621 | -50 (-7.5%) |
| `Sources/Core_DateLogic.swift` | 290 | 281 | -9 (-3.1%) |
| `Sources/Core_UsageParser.swift` | 284 | 199 | -85 (-29.9%) |
| `Sources/Core_TimeLogic.swift` | 281 | 137 | -144 (-51.2%) |
| **Total Owned Production Files** | **6,692** | **3,952** | **-2,740 (-40.9%)** |

---

## Key Engineering Optimizations

1. **`Core_Transcript.swift` (147.9x)**: Replaced per-line `JSONSerialization` + `NSString`/`Dictionary` churn with a zero-copy UTF-8 streaming JSON scanner using `memchr` line splitting, 8-byte SWAR string scanning (`scanJSONString`), lazy model/tool decoding (counting tools in-place and only materializing the final pending `tool_calls` and at most two model strings), and a pure-Swift scalar whitespace normalizer (`cleaned()`).
2. **`UsageScriptClient.swift` + `analyze_usage.py --server` (136.8x)**: Added a persistent NDJSON `--server` worker over `dup`'d POSIX pipes with `Darwin.poll` 120s deadline enforcement (reusable 64 KB buffer, automatic one-shot `Process` fallback). On the Python side, warm server requests perform a single-pass live `os.scandir` + `os.stat` signature verification and serve directly from an in-memory response cache (reusing the exact discovery tuple `_pre` on miss so zero `stat()` calls are wasted).
3. **`Core_TimeLogic.swift` (108.2x) & `Core_DateLogic.swift` (41.1x / 5.0x)**: Replaced `Calendar`, `DateFormatter`, and `ISO8601DateFormatter` in hot loops with Howard Hinnant's O(1) proleptic Gregorian `daysFromCivil`/`civilFromDays`, a lock-free `TZTable`, a 200-byte `digits2` formatting LUT, non-mutating UTF-8 ISO-8601/day-key byte parsers, and stack-allocated `withUnsafeTemporaryAllocation` month-DOY accumulators.
4. **`Core_Instruments.swift` (23.9x contour / 16.9x other)**: Consolidated `[rawGrid | fieldA | fieldB | rowMax]` into a single stack `withUnsafeTemporaryAllocation`, precomputed bilinear interpolation weight tables (`contourX53`/`54`, `contourY27`), used 3-pass separable `[0.25, 0.5, 0.25]` 1D convolutions, and replaced per-level scans with a single-pass multi-level `marchingSquaresMultiLevel` using row-max and cell `[cMin, cMax]` culling.
5. **`Core_UsageParser.swift` (10.9x)**: Added zero-copy typed fast paths (`[String: [String: Double]]`, `[String: [String: Any]]`, `[[Any]]`) to eliminate Swift/ObjC `_dictionaryUpCast`/`_arrayForceCast` bridging copies, zero-box `intVal`/`doubleVal` extractors, integer `YYYYMMDD` sort keys, and stack `ModelSlots`.
6. **`Core_LiveTelemetry.swift` (5.2x)**: Unified per-session telemetry state into a single `sessionStates` dictionary updated in-place via `_modify`, added O(1) count-based stale-key pruning, deduplicated branch logic, and optimized `ConversationDBStepDecoder.decode` with O(1) monotonic append.
7. **`Resources/analyze_usage.py` (25.5x pricing / 6.6x active-time / 4.9x warm scan / 2.0x cold scan / 1.5x one-shot CLI)**:
   - Precomputed civil time tables (`_HM_STR`, `_SEC_STR`, `_HM_BYTES`, `_SEC_BYTES`) and DST-exact cached local-day brackets (`_local_day_bracket`).
   - Memoized per-model pricing rates (`_RATE_CACHE`) with automatic invalidation on `_LITELLM_RAW` updates.
   - Zero-copy `raw.split(b"\n")` + compiled byte-level prefix pre-filter for `GENERIC`/`SYSTEM_MESSAGE` lines before `json._default_decoder.decode`.
   - Inline 1/2-byte varints and wire-0 fast skip in `decode_gen_metadata_row`.
   - Single-stat `_discover_files` (eliminating `Path`/`os.path.join` allocations and redundant directory walks).
   - Lazy stdlib module loading (`__getattr__` for `urllib`, `sqlite3`, `tempfile`, `fnmatch` — preserving mockability) plus a lightweight CLI arg parser avoiding `argparse` on standard flags, cutting one-shot CLI startup latency by ~25 ms.

---

## Formal Counterexamples & Live Bugs Resolved (17 / 17)

Every `@perf-engine` formal counterexample from `swarm/formal-prover` and live property-test bug from `swarm/bug-props` has been fixed and verified:

| ID | File | Fix Summary |
|---|---|---|
| `CE-01` | `Core_TimeLogic.swift`, `Core_Instruments.swift` | Allow `col < 54` (`colsRaw = max(53, ...)`) so Dec 31 of Sunday-start leap years (1984/2012/2040/2068) maps to `(col: 53, row: 0)` and is retained in contour fields. |
| `CE-05` | `Core_Instruments.swift` | Clamp `safeGap <= 0.75 / Double(count - 1)` in `allocateSpans` so `0 <= y0 < y1 <= 1` holds even when `nodeGap * (count - 1) > 0.75`. |
| `CE-06` | `Core_Instruments.swift` | Validate Gregorian day-in-month bounds in `yearMonthlyHours`, rejecting impossible dates (`2026-02-30`, `2026-04-31`) to conserve `TimeLogic.yearSummary`. |
| `CE-07` | `Core_DateLogic.swift`, `Core_UsageParser.swift` | Enforce `isValidDayKey` and `<= sundayStr` upper bound in `AppDate.deriveWeek`; preserve `day.totalTokens` when `day.models` is empty. |
| `CE-08` | `Resources/analyze_usage.py` | Removed cold-scan single-line `peek_ts` skipping when `st_birthtime > end_epoch`, guaranteeing exact cold vs warm scan equivalence. |
| `CE-09a` | `Resources/analyze_usage.py` | Track exact UTC elapsed seconds (`day_utc_secs`) separately from unioned wall-clock display slices so DST fall-back days preserve all 10,800s of 3-hour spans. |
| `CE-09b` | `Resources/analyze_usage.py` | Binary-search DST boundary transitions in `_local_day_bracket` / `_split_epoch_interval_by_local_day` so midnight spring-forward (`America/Havana`) preserves full duration and both local days. |
| `CE-10` | `Resources/analyze_usage.py` | Upgrade `no_ts=1` / `day_key="unknown"` steps when a subsequent line or second surface supplies a valid timestamp, restoring commutativity. |
| `CE-13g` | `Core_Transcript.swift` | Strict JSON integer scanner rejects `true`/`false` booleans instead of bridging `CFBoolean` to `1`/`0`. |
| `CE-13h` | `Core_Transcript.swift` | Compute `isWaitingForQuestion` from remaining `pendingToolNames` rather than sticky per-turn flag after `ask_question` completes. |
| `CE-13j` | `Core_UsageParser.swift` | Enforce `0...86_400` seconds bounds on `parseYearTime` day entries. |
| `CE-13l` | `Resources/analyze_usage.py` | Accept lowercase `'t'`, leap second `:60`, and short `±HH` offsets in `parse_iso_ts` for full cross-language parity with Swift `AppDate.parseISO8601`. |
| `CE-13m` | `Resources/analyze_usage.py` | Use strict `type(x) is int` checks in `_valid_cache_entry` to reject Python `bool` values (`isinstance(True, int) == True`). |
| `CE-13n` | `Resources/analyze_usage.py` | Enforce 64-bit unsigned cap (`shift == 63 and b > 1 -> None`) in `_read_varint` and inline protobuf wire-0 skipper to match Swift `ProtobufWire`. |
| `CE-13q` | `Core_Transcript.swift` | Saturating overflow-safe addition in `TranscriptStep.totalTokens` and `latestContextUsedTokens`, plus `Double` denominator in `latestCacheHitRatio`. |
| `LIVE-BUG-002` | `Core_Instruments.swift` | Sanitize non-finite `minSliceFraction -> 0.06`, filter sub-`1e-12` invisible slices, and divide directly (`value / total`, avoiding `1.0 / total` subnormal overflow) so every emitted `BoreholeSlice` has `yEnd > yStart` and is hit-testable at `midY`. |
| `LIVE-BUG-003` | `Resources/analyze_usage.py` | Reject `--range` dates outside `1970..9998` or with time/offset components (`exit(2)`), preventing `datetime` overflow crashes. |

---

## v3.4.0 Native Engine v4 & 120Hz GPU Telemetry Measurements

Measured on the same Apple M5 Pro (macOS, idle host) against the real local `~/.gemini` corpus (`2026-12-02:2026-12-15`, `cache_miss_files == 0`) with zero bundled Python and `scan-cache-v4.bin` (`formatVersion = 4`, exact `stem` + `memcmp` verification):

| Metric | v3.4.0 Measured | Budget / Target | Notes |
|---|---:|---:|---|
| **Warm Native CLI Scan** (7-run median) | **14.68 ms** (`min 14.21 ms`) | `< 20 ms` | Full process spawn + native Swift scanner (`test_06`) |
| **Warm In-Process Scan** (9-run median) | **1.726 ms** (`min 1.624 ms`) | `< 2 ms` | Native Swift `mmap` + SWAR + `scan-cache-v4.bin` |
| **120Hz Magnetic Ridge Hover** | **0 SwiftUI `body` evals** | `<= 24 µs/frame` | Precomputed `dayAnchorPoints`, pure `CALayer` position moves |
| **Sandboxed `stream.jsonl` Tail** (1.50 MB file) | **15.1 ms** (async, `<= 24 KiB` tail) | Non-blocking | On-demand only while delegation drawer is expanded |
| **Specimen Export Parity** (`1200×1500` & `1600×900`) | **Bit-exact SHA-256** | `Preview == Copy == Save` | Verified across `ALL` (Monolith) & `CDX` (Amber) |

---

## Reproducing Benchmarks & Verification

```bash
# 1. Full test, parity, universal build, and strict codesign verification
bash scripts/check.sh --build

# 2. Reproducible head-to-head benchmark comparing baseline 5d4b208 vs current working tree
/usr/bin/python3 scripts/benchmark.py --compare-git 5d4b208
```
