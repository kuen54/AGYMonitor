#!/usr/bin/env python3
"""Reproducible performance benchmark harness for AGYMonitor (Python + Swift -O).

Usage:
    /usr/bin/python3 scripts/benchmark.py --save /tmp/agy_baseline.json
    /usr/bin/python3 scripts/benchmark.py --compare /tmp/agy_baseline.json
    /usr/bin/python3 scripts/benchmark.py --compare-git 5d4b208
"""
from __future__ import annotations

import argparse
from datetime import datetime, timedelta, timezone
import importlib.util
import json
import os
from pathlib import Path
import platform
import random
import shutil
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time
from typing import Any, Dict, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "Tests" / "Fixtures" / "reference_scanner.py"


def _encode_varint(val: int) -> bytes:
    out = bytearray()
    v = val
    while True:
        b = v & 0x7F
        v >>= 7
        if v:
            out.append(b | 0x80)
        else:
            out.append(b)
            break
    return bytes(out)


def _encode_len_field(field_num: int, payload: bytes) -> bytes:
    return _encode_varint((field_num << 3) | 2) + _encode_varint(len(payload)) + payload


def _encode_varint_field(field_num: int, val: int) -> bytes:
    return _encode_varint((field_num << 3) | 0) + _encode_varint(val)


def _build_gen_metadata_blob(
    inp: int,
    out: int,
    cache_write: int,
    cache_read: int,
    model_str: bytes,
    f2_steps: List[int],
    extra_pad: int = 96,
) -> bytes:
    usage_stats = (
        _encode_varint_field(2, inp)
        + _encode_varint_field(3, out)
        + _encode_varint_field(4, cache_write)
        + _encode_varint_field(5, cache_read)
    )
    chat_meta = (
        _encode_len_field(4, usage_stats)
        + _encode_len_field(19, model_str)
        + _encode_len_field(21, b"Display " + model_str)
        + _encode_len_field(30, b"x" * extra_pad)
    )
    packed = b"".join(_encode_varint(s) for s in f2_steps)
    return _encode_len_field(1, chat_meta) + _encode_len_field(2, packed) + _encode_len_field(9, b"z" * 48)


def generate_synthetic_dataset(root: Path, num_sessions: int = 180, seed: int = 20261202) -> Dict[str, Any]:
    """Generate a deterministic, realistic multi-surface Antigravity dataset."""
    rng = random.Random(seed)
    gemini_dir = root / "gemini"
    cache_dir = root / "cache"
    cache_dir.mkdir(parents=True, exist_ok=True)

    surfaces = ("antigravity-cli", "antigravity", "antigravity-ide")
    models = (
        "gemini-4-carbon-high",
        "gemini-4-carbon-medium",
        "gemini-4-argon-high",
        "gemini-pro-orchestrator-argon",
        "gemini-4-neon-xhigh",
        "gemini-pro-orchestrator-neon",
        "gemini-4-hydrogen-tiered-xhigh",
        "gemini-flash-worker-agy",
        "gemini-3.8-flash-medium",
        "claude-opus-5-5-high",
        "claude-sonnet-5-5-medium",
        "gpt-oss-120b-medium",
    )

    # Realistic ~2,000-model litellm_pricing.json (~1.5 MB)
    litellm_doc: Dict[str, Any] = {
        "gemini/gemini-2.5-flash": {
            "input_cost_per_token": 3.0e-7,
            "output_cost_per_token": 2.5e-6,
            "cache_read_input_token_cost": 3.0e-8,
        },
        "claude-sonnet-4-6": {
            "input_cost_per_token": 3.0e-6,
            "output_cost_per_token": 1.5e-5,
            "cache_creation_input_token_cost": 3.75e-6,
            "cache_read_input_token_cost": 3.0e-7,
        },
        "gemini/gemini-4-carbon": {
            "input_cost_per_token": 4.0e-6,
            "output_cost_per_token": 2.0e-5,
            "cache_read_input_token_cost": 2.0e-7,
        },
        "gemini/gemini-4-neon": {
            "input_cost_per_token": 3.0e-6,
            "output_cost_per_token": 1.5e-5,
            "cache_read_input_token_cost": 1.5e-7,
        },
    }
    for i in range(2000):
        litellm_doc[f"provider_{i % 12}/synthetic-model-{i}-v1"] = {
            "input_cost_per_token": 1e-6 + (i % 7) * 2e-7,
            "output_cost_per_token": 4e-6 + (i % 7) * 5e-7,
            "max_tokens": 128000,
            "litellm_provider": f"provider_{i % 12}",
            "mode": "chat",
        }
    (cache_dir / "litellm_pricing.json").write_text(json.dumps(litellm_doc), encoding="utf-8")

    # Anchor dates in 2026-11-01..2026-11-30 local time
    base_day = datetime(2026, 11, 1, 8, 0, 0).astimezone()
    total_lines = 0
    total_bytes = 0
    db_count = 0

    generic_payloads = [
        ("line_" + str(k) + ": " + ("abcdefghij0123456789 " * 120))
        for k in range(8)
    ]

    for sidx in range(num_sessions):
        surface = surfaces[sidx % len(surfaces)]
        conv_id = f"conv-{sidx:04d}-{rng.randint(100000, 999999)}"
        tpath = gemini_dir / surface / "brain" / conv_id / ".system_generated" / "logs" / "transcript.jsonl"
        tpath.parent.mkdir(parents=True, exist_ok=True)

        day_offset = sidx % 30
        start_dt = base_day + timedelta(days=day_offset, minutes=rng.randint(0, 600))
        cur_dt = start_dt
        num_turns = 16 + (sidx % 12)  # ~120-200 lines per session
        model = models[sidx % len(models)]
        omit_model_in_jsonl = (surface == "antigravity" and sidx % 3 == 0)

        lines: List[str] = []
        step_idx = 0
        db_rows: List[Tuple[int, bytes]] = []

        # Initial USER_INPUT
        lines.append(json.dumps({
            "step_index": step_idx,
            "source": "USER_EXPLICIT",
            "type": "USER_INPUT",
            "status": "DONE",
            "created_at": cur_dt.isoformat(),
            "content": f"<USER_REQUEST>\nOptimize AGYMonitor session {sidx} pipeline\n</USER_REQUEST>\n<ADDITIONAL_METADATA>meta</ADDITIONAL_METADATA>",
        }))
        step_idx += 1

        # Occasional sentinel line
        if sidx % 5 == 0:
            lines.append(json.dumps({
                "step_index": step_idx,
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "RUNNING",
                "created_at": "0001-01-01T00:00:00Z",
                "model": model,
                "input_tokens": 0,
            }))
            step_idx += 1

        for turn in range(num_turns):
            cur_dt += timedelta(seconds=rng.randint(8, 140))
            if turn % 7 == 6:
                cur_dt += timedelta(minutes=15)  # gap > 10m to create multiple intervals

            nanos = rng.randint(100000000, 999999999)
            iso_nano = cur_dt.strftime("%Y-%m-%dT%H:%M:%S") + f".{nanos:09d}" + cur_dt.strftime("%z")
            iso_nano = iso_nano[:-2] + ":" + iso_nano[-2:]

            inp = rng.randint(800, 12000)
            cr = rng.randint(4000, 45000)
            out = rng.randint(120, 2400)

            # Streaming RUNNING + DONE rewrite on every 3rd turn
            if turn % 3 == 0:
                rec_run: Dict[str, Any] = {
                    "step_index": step_idx,
                    "source": "MODEL",
                    "type": "PLANNER_RESPONSE",
                    "status": "RUNNING",
                    "created_at": iso_nano,
                    "input_tokens": inp,
                    "cache_read_tokens": cr,
                    "output_tokens": out // 3,
                }
                if not omit_model_in_jsonl:
                    rec_run["model"] = model
                lines.append(json.dumps(rec_run))

            rec_done: Dict[str, Any] = {
                "step_index": step_idx,
                "source": "MODEL",
                "type": "PLANNER_RESPONSE",
                "status": "DONE",
                "created_at": iso_nano,
                "input_tokens": inp,
                "cache_read_tokens": cr,
                "output_tokens": out,
                "tool_calls": [{"name": "read_file", "args": {"path": f"/src/file_{turn}.swift"}}, {"name": "edit_file", "args": {"target": "x" * 200}}],
            }
            if not omit_model_in_jsonl:
                rec_done["model"] = model
            lines.append(json.dumps(rec_done))

            if sidx % 3 == 0:
                blob = _build_gen_metadata_blob(
                    inp=inp,
                    out=out,
                    cache_write=rng.randint(500, 6000),
                    cache_read=cr,
                    model_str=model.encode("ascii"),
                    f2_steps=[step_idx, step_idx + 1, step_idx + 2],
                )
                db_rows.append((turn, blob))
            step_idx += 1

            # 3-4 GENERIC tool-output lines per turn (heavy payload, realistic transcript ratio)
            for g in range(4):
                cur_dt += timedelta(seconds=rng.randint(1, 12))
                lines.append(json.dumps({
                    "step_index": step_idx,
                    "source": "MODEL",
                    "type": "GENERIC",
                    "status": "DONE",
                    "created_at": cur_dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "content": generic_payloads[(turn + g) % len(generic_payloads)],
                }))
                step_idx += 1

            if turn % 5 == 0:
                cur_dt += timedelta(seconds=2)
                lines.append(json.dumps({
                    "step_index": step_idx,
                    "source": "SYSTEM",
                    "type": "SYSTEM_MESSAGE",
                    "status": "DONE",
                    "created_at": cur_dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "content": "<SYSTEM_MESSAGE>ok</SYSTEM_MESSAGE>",
                }))
                step_idx += 1

        content_str = "\n".join(lines) + "\n"
        tpath.write_text(content_str, encoding="utf-8")
        total_lines += len(lines)
        total_bytes += len(content_str.encode("utf-8"))

        # Set mtime inside range so mtime pruning keeps it in-range
        mtime = cur_dt.timestamp()
        os.utime(tpath, (mtime, mtime))

        if db_rows:
            conv_dir = gemini_dir / surface / "conversations"
            conv_dir.mkdir(parents=True, exist_ok=True)
            db_path = conv_dir / f"{conv_id}.db"
            conn = sqlite3.connect(str(db_path))
            conn.execute("CREATE TABLE gen_metadata (idx INT PRIMARY KEY, data BLOB, size INT)")
            conn.executemany(
                "INSERT INTO gen_metadata (idx, data, size) VALUES (?, ?, ?)",
                [(idx, blob, len(blob)) for idx, blob in db_rows],
            )
            conn.commit()
            conn.close()
            db_count += 1

    return {
        "gemini_dir": gemini_dir,
        "cache_dir": cache_dir,
        "num_sessions": num_sessions,
        "total_lines": total_lines,
        "total_bytes": total_bytes,
        "db_count": db_count,
        "range_spec": "2026-11-01:2026-11-30",
    }


def _load_au(script_path: Path) -> Any:
    spec = importlib.util.spec_from_file_location("analyze_usage_bench", str(script_path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _bench_fn(fn, iters: int, warmup: int = 1) -> Dict[str, Any]:
    res = None
    for _ in range(warmup):
        res = fn()
    times_ms: List[float] = []
    for _ in range(iters):
        t0 = time.perf_counter()
        res = fn()
        times_ms.append((time.perf_counter() - t0) * 1000.0)
    times_ms.sort()
    return {
        "median_ms": round(statistics.median(times_ms), 4),
        "min_ms": round(times_ms[0], 4),
        "max_ms": round(times_ms[-1], 4),
        "iters": iters,
        "result": res,
    }


def run_python_benchmarks(repo_root: Path, dataset: Dict[str, Any]) -> Dict[str, Any]:
    script_path = repo_root / "Tests" / "Fixtures" / "reference_scanner.py"
    if not script_path.is_file():
        script_path = repo_root / "Resources" / "analyze_usage.py"
    au = _load_au(script_path)
    gemini_dir: Path = dataset["gemini_dir"]
    cache_dir: Path = dataset["cache_dir"]
    au.set_cache_dir(cache_dir)
    au.load_pricing(offline=True)

    results: Dict[str, Any] = {}

    # 1. ISO-8601 parsing (10,000 calls)
    sample_ts = [
        "2026-11-16T04:00:10.123456789Z",
        "2026-11-16T19:52:50.623324036+08:00",
        "2026-11-16T06:21:04-05:30",
        "2026-11-16T12:34:56Z",
        "2026-02-28T23:59:59.5Z",
        "0001-01-01T00:00:00Z",
    ] * 1667

    def b_iso() -> int:
        cnt = 0
        for s in sample_ts:
            dt = au.parse_iso_ts(s)
            if dt is not None:
                ep = au._ts_to_epoch(dt)
                if ep is not None:
                    cnt += ep & 1
        return cnt

    r = _bench_fn(b_iso, iters=5, warmup=1)
    results["py_parse_iso_ts_10k"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 2. Protobuf decode_gen_metadata_row (10,000 calls)
    blobs = [
        _build_gen_metadata_blob(
            inp=1000 + i * 10,
            out=200 + i,
            cache_write=4000 + i * 5,
            cache_read=8000 + i * 20,
            model_str=b"gemini-pro-orchestrator-neon",
            f2_steps=[i, i + 1, i + 2],
        )
        for i in range(100)
    ]

    def b_proto() -> int:
        tot = 0
        for _ in range(100):
            for bl in blobs:
                steps, cw, mdl = au.decode_gen_metadata_row(bl)
                tot += cw + len(steps) + len(mdl)
        return tot

    r = _bench_fn(b_proto, iters=5, warmup=1)
    results["py_decode_gen_metadata_10k"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 3. Pricing + cost_for_message (20,000 calls with 2,000-entry LiteLLM table)
    model_names = [
        "gemini-4-carbon-high",
        "gemini-pro-orchestrator-neon",
        "gemini-flash-worker-agy",
        "gemini-3.8-flash-medium",
        "claude-opus-5-5-high",
        "claude-sonnet-4-6",
        "gemini-2.5-flash-high",
        "gpt-oss-120b-medium",
    ] * 2500
    sample_usage = {"input_tokens": 5000, "output_tokens": 800, "cache_write": 1000, "cache_read": 20000}

    def b_pricing() -> float:
        tot = 0.0
        for m in model_names:
            tot += au.cost_for_message(sample_usage, m)
        return round(tot, 4)

    r = _bench_fn(b_pricing, iters=5, warmup=1)
    results["py_pricing_cost_20k"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 4. Active-time _build_time_days across full year (3,600 intervals)
    base_ep = int(datetime(2026, 1, 1, 8, 0, 0, tzinfo=timezone.utc).timestamp())
    triples = [
        (base_ep + d * 86400 + k * 3600, base_ep + d * 86400 + k * 3600 + 1800, {"carbon": 3, "neon": 1})
        for d in range(365)
        for k in range(10)
    ]

    def b_time_days() -> int:
        td = au._build_time_days(triples, "2026-01-01", "2027-01-01")
        return sum(v["total_seconds"] for v in td.values())

    r = _bench_fn(b_time_days, iters=5, warmup=1)
    results["py_build_time_days_365d"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 5. Cold scan_sessions (empty cache -> parses all sessions + SQLite + writes cache)
    start_dt, end_dt = au.resolve_range(dataset["range_spec"])
    scan_cache = cache_dir / "scan-cache.json"

    def b_cold() -> Dict[str, Any]:
        scan_cache.unlink(missing_ok=True)
        sessions, td = au.scan_sessions(start_dt, end_dt, use_cache=True, data_dirs=[gemini_dir])
        payload = au.build_json_payload(sessions, include_sessions=False, time_days=td)
        return {
            "cost": payload["grand_total_cost"],
            "time_s": sum(v["total_seconds"] for v in td.values()),
            "unique": payload["diagnostics"]["unique_messages"],
        }

    r = _bench_fn(b_cold, iters=3, warmup=0)
    results["py_scan_cold"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 6. Warm scan_sessions (populated cache)
    def b_warm() -> Dict[str, Any]:
        sessions, td = au.scan_sessions(start_dt, end_dt, use_cache=True, data_dirs=[gemini_dir])
        payload = au.build_json_payload(sessions, include_sessions=False, time_days=td)
        return {
            "cost": payload["grand_total_cost"],
            "time_s": sum(v["total_seconds"] for v in td.values()),
            "hits": payload["diagnostics"]["cache_hit_files"],
        }

    r = _bench_fn(b_warm, iters=5, warmup=1)
    results["py_scan_warm"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 7. CLI subprocess warm --json --no-sessions
    cli_cmd = [
        "/usr/bin/python3",
        str(script_path),
        "--json",
        "--no-sessions",
        "--offline",
        "--data-dir",
        str(gemini_dir),
        "--cache-dir",
        str(cache_dir),
        "--range",
        dataset["range_spec"],
    ]

    def b_cli_warm() -> float:
        p = subprocess.run(cli_cmd, capture_output=True, text=True, check=True)
        d = json.loads(p.stdout)
        return d["grand_total_cost"]

    r = _bench_fn(b_cli_warm, iters=5, warmup=1)
    results["py_cli_warm_subprocess"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    # 8. CLI subprocess warm --time-year 2026
    yr_cmd = [
        "/usr/bin/python3",
        str(script_path),
        "--time-year",
        "2026",
        "--data-dir",
        str(gemini_dir),
        "--cache-dir",
        str(cache_dir),
    ]

    def b_cli_year() -> int:
        p = subprocess.run(yr_cmd, capture_output=True, text=True, check=True)
        d = json.loads(p.stdout)
        return sum(d["days"].values())

    r = _bench_fn(b_cli_year, iters=5, warmup=1)
    results["py_cli_time_year"] = {"median_ms": r["median_ms"], "min_ms": r["min_ms"], "digest": r["result"]}

    return results


SWIFT_BENCH_DRIVER = r'''
import Foundation
import Darwin

let appVersion = NativeScannerLogic.version

func measure(iters: Int, warmup: Int = 1, _ body: () -> Double) -> (medianMs: Double, minMs: Double, digest: Double) {
    var last = 0.0
    for _ in 0..<warmup { last = body() }
    var times: [Double] = []
    times.reserveCapacity(iters)
    for _ in 0..<iters {
        let t0 = DispatchTime.now().uptimeNanoseconds
        last = body()
        let t1 = DispatchTime.now().uptimeNanoseconds
        times.append(Double(t1 - t0) / 1_000_000.0)
    }
    times.sort()
    let med = times[times.count / 2]
    return (med, times[0], last)
}

func encodeVarint(_ value: UInt64) -> Data {
    var v = value
    var out = Data()
    while true {
        var byte = UInt8(v & 0x7F)
        v >>= 7
        if v != 0 { byte |= 0x80; out.append(byte) } else { out.append(byte); break }
    }
    return out
}
func encodeLen(field: UInt64, payload: Data) -> Data {
    var out = encodeVarint((field << 3) | 2)
    out.append(encodeVarint(UInt64(payload.count)))
    out.append(payload)
    return out
}
func encodeVarField(field: UInt64, value: UInt64) -> Data {
    var out = encodeVarint((field << 3) | 0)
    out.append(encodeVarint(value))
    return out
}
func encodeTs(_ sec: Int64, _ nanos: Int32 = 0) -> Data {
    var m = encodeVarField(field: 1, value: UInt64(bitPattern: sec))
    if nanos != 0 { m.append(encodeVarField(field: 2, value: UInt64(bitPattern: Int64(nanos)))) }
    return m
}

let args = CommandLine.arguments
let geminiDir = args.count > 1 ? args[1] : ""
let cacheDir = args.count > 2 ? args[2] : ""
let rangeSpec = args.count > 3 ? args[3] : "2026-11-01:2026-11-30"

var out: [String: [String: Double]] = [:]

// 1. Core_DateLogic: parseISO8601 (50,000 calls)
let isoSamples = [
    "2026-11-16T04:00:10.123456789Z",
    "2026-11-16T19:52:50.623324036+08:00",
    "2026-11-16T06:21:04-05:30",
    "2026-11-16T12:34:56Z",
    "2024-02-29T23:59:59.5Z",
    "0001-01-01T00:00:00Z",
]
let rDateParse = measure(iters: 5, warmup: 1) {
    var acc = 0.0
    for i in 0..<50_000 {
        if let d = AppDate.parseISO8601(isoSamples[i % isoSamples.count]) {
            acc += d.timeIntervalSince1970.truncatingRemainder(dividingBy: 1000.0)
        }
    }
    return acc
}
out["swift_date_parse_iso8601_50k"] = ["median_ms": rDateParse.medianMs, "min_ms": rDateParse.minMs, "digest": rDateParse.digest]

// 2. Core_DateLogic: dayKey + monthKey + daysInMonth + isValidDayKey (50,000 calls)
let baseDate = AppDate.parseISO8601("2026-01-01T12:00:00Z")!
let dates365 = (0..<365).map { baseDate.addingTimeInterval(Double($0) * 86400.0) }
let rDateKeys = measure(iters: 5, warmup: 1) {
    var acc = 0
    for i in 0..<50_000 {
        let d = dates365[i % 365]
        let dk = AppDate.dayKey(d)
        let mk = AppDate.monthKey(d)
        let dim = AppDate.daysInMonth(year: 2024 + (i % 4), month: (i % 12) + 1) ?? 0
        if AppDate.isValidDayKey(dk) { acc += dk.utf8.count + mk.utf8.count + dim }
    }
    return Double(acc)
}
out["swift_date_keys_50k"] = ["median_ms": rDateKeys.medianMs, "min_ms": rDateKeys.minMs, "digest": rDateKeys.digest]

// 3. Core_TimeLogic: yearSummary + monthLabelColumns + 53x7 dayKey sweep (200 iterations)
var yearDays: [String: Int] = [:]
let startMon = TimeLogic.yearGridStartMonday(year: 2026)!
for col in 0..<53 {
    for row in 0..<7 {
        if let k = TimeLogic.dayKey(col: col, row: row, startMonday: startMon), k.hasPrefix("2026-") {
            if (col * 7 + row) % 5 != 0 {
                yearDays[k] = 3600 + ((col * 17 + row * 13) % 24000)
            }
        }
    }
}
let rTimeLogic = measure(iters: 5, warmup: 1) {
    var acc = 0
    for _ in 0..<200 {
        let sum = TimeLogic.yearSummary(days: yearDays, year: 2026)
        let cols = TimeLogic.monthLabelColumns(year: 2026)
        acc += sum.totalSeconds + sum.activeDays + sum.longestStreakDays + cols.count
        for c in 0..<53 {
            for r in 0..<7 {
                if let k = TimeLogic.dayKey(col: c, row: r, startMonday: startMon) {
                    acc += k.utf8.count
                }
            }
        }
    }
    return Double(acc)
}
out["swift_time_year_grid_200x"] = ["median_ms": rTimeLogic.medianMs, "min_ms": rTimeLogic.minMs, "digest": rTimeLogic.digest]

// 4. Core_Instruments: buildYearContourField (200 iterations — full + cutoff)
let rContour = measure(iters: 5, warmup: 1) {
    var acc = 0.0
    for i in 0..<200 {
        let cut = (i % 2 == 0) ? "2026-11-18" : nil
        let res = InstrumentMath.buildYearContourField(days: yearDays, year: 2026, levelCount: 5, cutoffDayKey: cut)
        acc += res.maxHours + Double(res.peaks.count)
        for lvl in res.levels { acc += Double(lvl.segments.count) }
    }
    return acc
}
out["swift_instruments_year_contour_200x"] = ["median_ms": rContour.medianMs, "min_ms": rContour.minMs, "digest": rContour.digest]

// 5. Core_Instruments: Month diurnal + Ridges + TokenFlow + Radar (1,000 iterations)
var monthTimeDays: [String: DayTimeUsage] = [:]
for d in 1...30 {
    let key = String(format: "2026-11-%02d", d)
    monthTimeDays[key] = DayTimeUsage(
        intervals: [
            ActiveInterval(startSec: 32400, endSec: 41400, model: "carbon"),
            ActiveInterval(startSec: 48600, endSec: 59400, model: "neon"),
            ActiveInterval(startSec: 72000, endSec: 79200, model: "hydrogen"),
        ],
        totalSeconds: 27000
    )
}
let dailyVals = (0..<30).map { Double(($0 * 37) % 100) + 5.0 }
let sampleModels = [
    ModelUsage(id: "carbon", name: "Carbon", cost: 120, messages: 150, inputTokens: 800_000, outputTokens: 180_000, cacheRead: 4_000_000, cacheWrite: 120_000),
    ModelUsage(id: "argon", name: "Argon", cost: 45, messages: 60, inputTokens: 300_000, outputTokens: 70_000, cacheRead: 1_500_000, cacheWrite: 50_000),
    ModelUsage(id: "neon", name: "Neon", cost: 65, messages: 90, inputTokens: 500_000, outputTokens: 120_000, cacheRead: 2_500_000, cacheWrite: 80_000),
    ModelUsage(id: "hydrogen", name: "Hydrogen", cost: 22, messages: 80, inputTokens: 400_000, outputTokens: 90_000, cacheRead: 2_000_000, cacheWrite: 0),
    ModelUsage(id: "claude", name: "Claude", cost: 50, messages: 40, inputTokens: 200_000, outputTokens: 50_000, cacheRead: 900_000, cacheWrite: 40_000),
]
let rInstruments = measure(iters: 5, warmup: 1) {
    var acc = 0.0
    for _ in 0..<1000 {
        let prof = InstrumentMath.buildMonthDiurnalProfile(days: monthTimeDays, year: 2026, month: 11)
        let ridge = InstrumentMath.buildTopographicRidges(dailyValues: dailyVals)
        let flow = InstrumentMath.buildTokenFlowLayout(models: sampleModels)
        let mh = InstrumentMath.yearMonthlyHours(days: yearDays, year: 2026)
        acc += prof.maxBinHours + ridge.peakValue + Double(flow.links.count) + mh[5]
    }
    return acc
}
out["swift_instruments_other_1k"] = ["median_ms": rInstruments.medianMs, "min_ms": rInstruments.minMs, "digest": rInstruments.digest]

// 6. Core_Transcript: scan 1.2 MB transcript (50 iterations) + annotation/cleaned (5,000)
var transcriptLines: [String] = []
transcriptLines.append(#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-16T08:00:00Z","content":"<USER_REQUEST>\nRefactor AGYMonitor performance critical hot paths\n</USER_REQUEST>\n<ADDITIONAL_METADATA>tz</ADDITIONAL_METADATA>"}"#)
let bigBlob = String(repeating: "func hotPath(x: Int) -> Int { return x &* 31 }\n", count: 60)
    .replacingOccurrences(of: "\n", with: "\\n")
var stepI = 1
for t in 0..<100 {
    let mm = String(format: "%02d", (t / 2) % 60)
    let ss = String(format: "%02d", (t * 7) % 60)
    transcriptLines.append(#"{"step_index":\#(stepI),"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-16T08:\#(mm):\#(ss).123456Z","model":"gemini-4-carbon-high","input_tokens":\#(2000 + t * 50),"cache_read_tokens":\#(15000 + t * 100),"output_tokens":\#(300 + t * 5),"tool_calls":[{"name":"read_file","args":{"path":"/src/a.swift","body":"\#(bigBlob)"}},{"name":"edit_file","args":{"target":"foo"}}],"content":"\#(bigBlob)"}"#)
    stepI += 1
    for _ in 0..<4 {
        transcriptLines.append(#"{"step_index":\#(stepI),"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-11-16T08:\#(mm):\#(ss).500000Z","content":"\#(bigBlob)"}"#)
        stepI += 1
    }
}
let transcriptData = Data(transcriptLines.joined(separator: "\n").utf8)
let pbtxtSample = #"title: "\344\270\255\346\226\207 Performance Engineering \"Hot Path\"""#
let rTranscript = measure(iters: 5, warmup: 1) {
    var acc = 0
    for _ in 0..<50 {
        let sum = TranscriptParse.scan(transcriptData, fileMtime: 1794819900.0)
        acc += (sum.latestContextUsedTokens ?? 0) + sum.recentOutputSamples.count + (sum.instruction?.count ?? 0)
    }
    for _ in 0..<2000 {
        if let t = TranscriptParse.parseAnnotationTitle(pbtxtSample) { acc += t.utf8.count }
    }
    return Double(acc)
}
out["swift_transcript_scan_50x"] = ["median_ms": rTranscript.medianMs, "min_ms": rTranscript.minMs, "digest": rTranscript.digest]

// 7. Core_UsageParser: 365-day daily breakdown + time section + merge (200 iterations)
var breakdownDict: [String: Any] = [:]
var timeDaysDict: [String: Any] = [:]
for (k, sec) in yearDays {
    breakdownDict[k] = [
        "total_cost": 12.34,
        "models": [
            "carbon": ["input_tokens": 50000, "output_tokens": 8000, "cache_read": 200000, "cache_write": 5000, "messages": 12, "cost": 8.0],
            "neon": ["input_tokens": 20000, "output_tokens": 4000, "cache_read": 80000, "cache_write": 2000, "messages": 6, "cost": 3.0],
            "hydrogen": ["input_tokens": 15000, "output_tokens": 3000, "cache_read": 50000, "cache_write": 0, "messages": 8, "cost": 1.34],
        ]
    ]
    timeDaysDict[k] = [
        "intervals": [[32400, 39600, "carbon"], [50400, 57600, "neon"], [72000, 75600, "hydrogen"]],
        "total_seconds": sec,
    ]
}
let usagePayload: [String: Any] = [
    "grand_total_cost": 3500.0,
    "daily_breakdown": breakdownDict,
    "time": ["gap_minutes": 10, "days": timeDaysDict],
]
let rUsageParser = measure(iters: 5, warmup: 1) {
    var acc = 0.0
    for _ in 0..<200 {
        if let all = UsageParser.parseAllDailyBreakdown(usagePayload) {
            let merged = UsageParser.mergeDailyUsages(all)
            acc += merged.cost + Double(merged.totalTokens % 1000)
        }
        if let td = UsageParser.parseTimeSection(usagePayload) {
            acc += Double(td.days.count)
        }
    }
    return acc
}
out["swift_usage_parser_200x"] = ["median_ms": rUsageParser.medianMs, "min_ms": rUsageParser.minMs, "digest": rUsageParser.digest]

// 8. Core_LiveTelemetry: 10,000 tracker updates (10 sessions) + 5,000 protobuf DB decodes
let baseSec: Int64 = 1_795_000_000
let pbRows: [ConversationDBStepRow] = (1...8).map { idx in
    var usage = encodeVarField(field: 2, value: UInt64(3000 + idx * 100))
    usage.append(encodeVarField(field: 3, value: UInt64(400 + idx * 50)))
    usage.append(encodeVarField(field: 5, value: UInt64(12000)))
    var meta = encodeLen(field: 1, payload: encodeTs(baseSec + Int64(idx * 20)))
    meta.append(encodeLen(field: 6, payload: encodeTs(baseSec + Int64(idx * 20 + 2))))
    meta.append(encodeLen(field: 7, payload: encodeTs(baseSec + Int64(idx * 20 + 12))))
    meta.append(encodeLen(field: 9, payload: usage))
    return ConversationDBStepRow(stepIndex: idx, status: idx == 8 ? 8 : 4, metadata: meta, stepPayload: nil)
}
let busySet = Set((0..<10).map { "sess-\($0)" })
let subSet = Set((1..<10).map { "sess-\($0)" })
var samplesBySess: [String: [OutputTokenSample]] = [:]
for sid in busySet {
    samplesBySess[sid] = (1...8).map { i in
        OutputTokenSample(stepIndex: i, timestamp: 1000.0 + Double(i * 4), outputTokens: 300 + i * 25, durationSeconds: 3.5)
    }
}
let rLive = measure(iters: 5, warmup: 1) {
    var acc = 0.0
    var tracker = LiveTPSTracker(sparklineCapacity: 20, windowSeconds: 30.0)
    for t in 0..<5000 {
        let snap = tracker.update(busySessionIds: busySet, subagentIds: subSet, samplesBySession: samplesBySess, now: 1033.0 + Double(t) * 0.1)
        acc += snap.currentTPS + Double(LiveTPSTracker.formatCompactTPS(snap.currentTPS).utf8.count)
    }
    for _ in 0..<5000 {
        let tel = ConversationDBStepDecoder.decode(rows: pbRows, modelHint: "gemini-4-carbon-high", lastObservedActivityAt: Double(baseSec + 200))
        acc += Double(tel.completedSamples.count)
    }
    return acc
}
out["swift_live_telemetry_5k"] = ["median_ms": rLive.medianMs, "min_ms": rLive.minMs, "digest": rLive.digest]

// 9. NativeUsageScanner end-to-end (cold --no-cache & warm cached scanRange)
if !geminiDir.isEmpty {
    let scanner = NativeUsageScanner.shared
    let rCold = measure(iters: 3, warmup: 0) {
        if let report = scanner.scanRange(
            rangeSpec,
            dataDirs: [geminiDir],
            cacheDir: cacheDir,
            includeSessions: false,
            useCache: false,
            offline: true
        ) {
            return report.period.cost
        }
        return -1.0
    }
    out["swift_native_scanner_cold"] = ["median_ms": rCold.medianMs, "min_ms": rCold.minMs, "digest": rCold.digest]

    // Prime scan-cache-v3.bin once, then benchmark warm cached scans
    let cacheFile = (cacheDir as NSString).appendingPathComponent(NativeUsageScanner.scanCacheFileName)
    try? FileManager.default.removeItem(atPath: cacheFile)
    _ = scanner.scanRange(
        rangeSpec,
        dataDirs: [geminiDir],
        cacheDir: cacheDir,
        includeSessions: false,
        useCache: true,
        offline: true
    )
    let rWarm = measure(iters: 8, warmup: 1) {
        if let report = scanner.scanRange(
            rangeSpec,
            dataDirs: [geminiDir],
            cacheDir: cacheDir,
            includeSessions: false,
            useCache: true,
            offline: true
        ) {
            return report.period.cost
        }
        return -1.0
    }
    out["swift_native_scanner_warm"] = ["median_ms": rWarm.medianMs, "min_ms": rWarm.minMs, "digest": rWarm.digest]
}

let jsonData = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
print(String(decoding: jsonData, as: UTF8.self))
'''


def run_swift_benchmarks(repo_root: Path, dataset: Dict[str, Any]) -> Dict[str, Any]:
    sources_dir = repo_root / "Sources"
    core_files = sorted(str(p) for p in sources_dir.glob("Core_*.swift"))
    native_scanner = str(sources_dir / "NativeUsageScanner.swift")
    process_runner = str(sources_dir / "ProcessRunner.swift")

    with tempfile.TemporaryDirectory(prefix="agy_swift_bench_") as tmp:
        driver_path = Path(tmp) / "main.swift"
        bin_path = Path(tmp) / "agy_bench"
        driver_path.write_text(SWIFT_BENCH_DRIVER, encoding="utf-8")

        sdk = subprocess.check_output(["xcrun", "--show-sdk-path", "--sdk", "macosx"], text=True).strip()
        env = dict(os.environ)
        env["SDKROOT"] = sdk
        compile_cmd = [
            "swiftc",
            "-O",
            "-framework",
            "Cocoa",
            "-framework",
            "CoreServices",
            "-lsqlite3",
            "-o",
            str(bin_path),
            str(driver_path),
            native_scanner,
            process_runner,
            *core_files,
        ]
        subprocess.run(compile_cmd, check=True, env=env)
        proc = subprocess.run(
            [str(bin_path), str(dataset["gemini_dir"]), str(dataset["cache_dir"]), dataset["range_spec"]],
            capture_output=True,
            text=True,
            check=True,
            cwd=str(repo_root),
        )
        return json.loads(proc.stdout)


def get_owned_loc(repo_root: Path) -> Dict[str, int]:
    owned = [
        "Sources/Core_NativeScanner.swift",
        "Sources/NativeUsageScanner.swift",
        "Sources/ProcessRunner.swift",
        "Sources/Core_Instruments.swift",
        "Sources/Core_LiveTelemetry.swift",
        "Sources/Core_Transcript.swift",
        "Sources/Core_DateLogic.swift",
        "Sources/Core_UsageParser.swift",
        "Sources/Core_TimeLogic.swift",
    ]
    loc: Dict[str, int] = {}
    for rel in owned:
        p = repo_root / rel
        loc[rel] = sum(1 for _ in p.open("r", encoding="utf-8")) if p.is_file() else 0
    loc["TOTAL"] = sum(v for k, v in loc.items() if k != "TOTAL")
    return loc


def run_suite(repo_root: Path, num_sessions: int = 180) -> Dict[str, Any]:
    with tempfile.TemporaryDirectory(prefix="agy_bench_data_") as tmp:
        dataset = generate_synthetic_dataset(Path(tmp), num_sessions=num_sessions)
        py_res = run_python_benchmarks(repo_root, dataset)
        sw_res = run_swift_benchmarks(repo_root, dataset)

    cpu = subprocess.check_output(["sysctl", "-n", "machdep.cpu.brand_string"], text=True).strip()
    git_rev = subprocess.check_output(["git", "rev-parse", "--short", "HEAD"], cwd=str(repo_root), text=True).strip()

    return {
        "git_rev": git_rev,
        "cpu": cpu,
        "python": platform.python_version(),
        "dataset": {
            "num_sessions": dataset["num_sessions"],
            "total_lines": dataset["total_lines"],
            "total_bytes": dataset["total_bytes"],
            "db_count": dataset["db_count"],
        },
        "loc": get_owned_loc(repo_root),
        "benchmarks": {**py_res, **sw_res},
    }


def print_comparison(base: Dict[str, Any], cur: Dict[str, Any]) -> None:
    print(f"\nHardware: {cur['cpu']} | Python {cur['python']} | Dataset: {cur['dataset']['num_sessions']} sessions, "
          f"{cur['dataset']['total_lines']:,} lines ({cur['dataset']['total_bytes'] / (1024*1024):.1f} MB), "
          f"{cur['dataset']['db_count']} SQLite DBs")
    print(f"Baseline: {base['git_rev']} (LOC {base['loc']['TOTAL']})  vs  Current: {cur['git_rev']} (LOC {cur['loc']['TOTAL']})\n")
    print(f"{'Benchmark':<38} {'Base (ms)':>11} {'Opt (ms)':>11} {'Speedup':>10}")
    print("-" * 74)
    for name, cval in cur["benchmarks"].items():
        bval = base["benchmarks"].get(name)
        if not bval:
            continue
        bm = bval["median_ms"]
        cm = cval["median_ms"]
        sp = bm / cm if cm > 0 else float("inf")
        print(f"{name:<38} {bm:>11.3f} {cm:>11.3f} {sp:>9.1f}x")


def main() -> int:
    ap = argparse.ArgumentParser(description="AGYMonitor performance benchmark harness")
    ap.add_argument("--sessions", type=int, default=180, help="Synthetic session count (default 180)")
    ap.add_argument("--save", type=Path, default=None, help="Write JSON report to path")
    ap.add_argument("--compare", type=Path, default=None, help="Compare against saved baseline JSON")
    ap.add_argument("--compare-git", type=str, default=None, help="Compare current worktree against a git rev")
    args = ap.parse_args()

    cur = run_suite(REPO_ROOT, num_sessions=args.sessions)
    if args.save:
        args.save.parent.mkdir(parents=True, exist_ok=True)
        args.save.write_text(json.dumps(cur, indent=2), encoding="utf-8")
        print(f"Saved benchmark results to {args.save}")

    if args.compare_git:
        with tempfile.TemporaryDirectory(prefix="agy_git_base_") as tmp:
            subprocess.run(
                ["git", "worktree", "add", "--detach", tmp, args.compare_git],
                cwd=str(REPO_ROOT),
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            try:
                base = run_suite(Path(tmp), num_sessions=args.sessions)
            finally:
                subprocess.run(
                    ["git", "worktree", "remove", "--force", tmp],
                    cwd=str(REPO_ROOT),
                    check=False,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
        print_comparison(base, cur)
    elif args.compare:
        base = json.loads(args.compare.read_text(encoding="utf-8"))
        print_comparison(base, cur)
    else:
        print(json.dumps(cur, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
