#!/usr/bin/env python3
"""Golden Oracle end-to-end differential parity & performance test suite.

Compiles a cached `-O` native Swift CLI harness around `NativeUsageScanner.shared.runCLIArguments(...)`
and compares its JSON output field-for-field against `Tests/Fixtures/reference_scanner.py`
across synthetic edge cases (multi-surface dedup, SQLite gen_metadata, cache cliffs, CHECKPOINT,
CE-08/CE-09a/CE-09b/CE-10, DST timezones, LiteLLM pricing & floors, v3 binary cache invalidation,
--time-year, --project) and the real local `~/.gemini` corpus when present.
"""
from __future__ import annotations

from datetime import date, datetime, timedelta, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
from typing import Any, Dict, List, Optional, Sequence, Tuple
import unittest

REPO_ROOT = Path(__file__).resolve().parent.parent
ORACLE_SCRIPT = REPO_ROOT / "Tests" / "Fixtures" / "reference_scanner.py"
NATIVE_SCANNER_SWIFT = REPO_ROOT / "Sources" / "NativeUsageScanner.swift"
PROCESS_RUNNER_SWIFT = REPO_ROOT / "Sources" / "ProcessRunner.swift"

# Tiny CLI + in-process warm latency driver compiled against Core_*.swift + NativeUsageScanner.swift.
DRIVER_SWIFT = r'''import Foundation
import Darwin

let appVersion = NativeScannerLogic.version

let rawArgs = Array(CommandLine.arguments.dropFirst())
if rawArgs.first == "--bench-inproc", rawArgs.count >= 3, let iters = Int(rawArgs[1]), iters > 0 {
    let scanArgs = Array(rawArgs.dropFirst(2))
    guard let warm = NativeUsageScanner.shared.runCLIArguments(scanArgs), !warm.isEmpty else {
        exit(2)
    }
    var timesMs: [Double] = []
    timesMs.reserveCapacity(iters)
    var lastBytes = warm.count
    for _ in 0..<iters {
        let t0 = DispatchTime.now().uptimeNanoseconds
        guard let out = NativeUsageScanner.shared.runCLIArguments(scanArgs), !out.isEmpty else {
            exit(2)
        }
        let t1 = DispatchTime.now().uptimeNanoseconds
        lastBytes = out.count
        timesMs.append(Double(t1 - t0) / 1_000_000.0)
    }
    timesMs.sort()
    let payload: [String: Any] = [
        "iters": iters,
        "min_ms": timesMs[0],
        "median_ms": timesMs[timesMs.count / 2],
        "bytes": lastBytes,
    ]
    if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
        FileHandle.standardOutput.write(jsonData)
        FileHandle.standardOutput.write(Data([0x0A]))
        exit(0)
    }
    exit(3)
}

if let data = NativeUsageScanner.shared.runCLIArguments(rawArgs) {
    FileHandle.standardOutput.write(data)
    if data.last != 0x0A {
        FileHandle.standardOutput.write(Data([0x0A]))
    }
    exit(0)
}
exit(2)
'''


# ---------------------------------------------------------------------------
# Protobuf & Fixture Builders
# ---------------------------------------------------------------------------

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
    inp: int = 1000,
    out: int = 200,
    cache_write: int = 4000,
    cache_read: int = 500,
    model_str: bytes = b"gemini-4-carbon",
    f2_steps: Optional[List[int]] = None,
    use_f21_label: bool = False,
) -> bytes:
    usage_stats = (
        _encode_varint_field(2, inp)
        + _encode_varint_field(3, out)
        + _encode_varint_field(4, cache_write)
        + _encode_varint_field(5, cache_read)
    )
    model_field = 21 if use_f21_label else 19
    chat_meta = _encode_len_field(4, usage_stats)
    if model_str:
        chat_meta += _encode_len_field(model_field, model_str)
    blob = _encode_len_field(1, chat_meta)
    if f2_steps:
        packed = b"".join(_encode_varint(s) for s in f2_steps)
        blob += _encode_len_field(2, packed)
    return blob


def _write_transcript(
    gemini_root: Path,
    surface: str,
    conv_id: str,
    lines: Sequence[Any],
) -> Path:
    tpath = gemini_root / surface / "brain" / conv_id / ".system_generated" / "logs" / "transcript.jsonl"
    tpath.parent.mkdir(parents=True, exist_ok=True)
    with open(tpath, "w", encoding="utf-8") as f:
        for item in lines:
            if isinstance(item, str):
                f.write(item + "\n")
            else:
                f.write(json.dumps(item) + "\n")
    return tpath


def _parse_iso_instant(raw: str) -> Tuple[int, int, int]:
    """Parse an ISO-8601 timestamp into (utc_epoch_sec, microsecond, tz_offset_sec)."""
    norm = raw.strip()
    if norm.endswith(("Z", "z")):
        norm = norm[:-1] + "+00:00"
    dt = datetime.fromisoformat(norm)
    off = int((dt.utcoffset() or timedelta(0)).total_seconds())
    utc_dt = dt.astimezone(timezone.utc)
    epoch_sec = int(utc_dt.timestamp())
    return (epoch_sec, utc_dt.microsecond, off)


def _is_native_scanner_stub_source() -> bool:
    src = NATIVE_SCANNER_SWIFT.read_text(encoding="utf-8")
    return re.search(r"func\s+runCLIArguments\([^\n]*\)\s*->\s*Data\?\s*\{\s*nil\s*\}", src) is not None


def _compile_native_cli_binary() -> Path:
    """Compile (or reuse SHA-256 cached) `-O` native CLI harness binary."""
    sources_dir = REPO_ROOT / "Sources"
    scanner_core_names = (
        "Core_AGYLocator.swift",
        "Core_DateLogic.swift",
        "Core_ModelClass.swift",
        "Core_Models.swift",
        "Core_NativeScanner.swift",
        "Core_Replay.swift",
        "Core_TimeLogic.swift",
        "Core_UsageParser.swift",
    )
    core_files = [sources_dir / name for name in scanner_core_names]
    swift_inputs = [NATIVE_SCANNER_SWIFT, *core_files]

    swiftc_ver = subprocess.check_output(
        ["swiftc", "--version"], text=True, stderr=subprocess.STDOUT
    ).strip()
    h = hashlib.sha256()
    h.update(b"dead_strip_v1\0")
    h.update(swiftc_ver.encode("utf-8"))
    h.update(DRIVER_SWIFT.encode("utf-8"))
    for p in swift_inputs:
        h.update(str(p.relative_to(REPO_ROOT)).encode("utf-8"))
        h.update(b"\x00")
        h.update(p.read_bytes())
        h.update(b"\x00")
    digest = h.hexdigest()[:16]

    cache_root = Path(tempfile.gettempdir()) / "agymonitor_oracle_cli_cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    bin_path = cache_root / f"native_scanner_cli_{digest}"
    if bin_path.is_file() and os.access(bin_path, os.X_OK):
        return bin_path

    sdk = subprocess.check_output(["xcrun", "--show-sdk-path", "--sdk", "macosx"], text=True).strip()
    env = dict(os.environ)
    env.setdefault("SDKROOT", sdk)
    if "CLANG_MODULE_CACHE_PATH" not in env and not os.access(str(Path.home() / "Library" / "Caches"), os.W_OK):
        env["CLANG_MODULE_CACHE_PATH"] = f"/tmp/agymonitor-clang-module-cache-{os.getuid()}"

    with tempfile.TemporaryDirectory(prefix="agy_oracle_build_") as build_tmp:
        main_swift = Path(build_tmp) / "main.swift"
        main_swift.write_text(DRIVER_SWIFT, encoding="utf-8")
        tmp_bin = cache_root / f".native_scanner_cli_{digest}.{os.getpid()}.tmp"
        cmd = [
            "swiftc",
            "-O",
            "-whole-module-optimization",
            "-num-threads",
            str(max(2, os.cpu_count() or 4)),
            "-lsqlite3",
            "-Xlinker",
            "-dead_strip",
            "-o",
            str(tmp_bin),
            str(main_swift),
            *[str(p) for p in swift_inputs],
        ]
        try:
            subprocess.run(cmd, check=True, env=env, capture_output=True, text=True)
            subprocess.run(["strip", "-x", str(tmp_bin)], check=False, capture_output=True)
            subprocess.run(["codesign", "--force", "--sign", "-", str(tmp_bin)], check=False, capture_output=True)
            os.replace(tmp_bin, bin_path)
        except subprocess.CalledProcessError as exc:
            tmp_bin.unlink(missing_ok=True)
            raise RuntimeError(
                f"Failed to compile native oracle CLI binary:\nSTDOUT:\n{exc.stdout}\nSTDERR:\n{exc.stderr}"
            ) from exc
        except Exception:
            tmp_bin.unlink(missing_ok=True)
            raise
    return bin_path


def _local_corpus_has_transcripts() -> bool:
    gemini = Path.home() / ".gemini"
    if not gemini.is_dir():
        return False
    for surface in ("antigravity-cli", "antigravity", "antigravity-ide"):
        brain = gemini / surface / "brain"
        if not brain.is_dir():
            continue
        try:
            with os.scandir(brain) as it:
                for entry in it:
                    if entry.is_dir():
                        t = Path(entry.path) / ".system_generated" / "logs" / "transcript.jsonl"
                        if t.is_file() and t.stat().st_size > 0:
                            return True
        except OSError:
            continue
    return False


# ---------------------------------------------------------------------------
# Golden Oracle Differential Test Suite
# ---------------------------------------------------------------------------

class TestNativeOracleParity(unittest.TestCase):
    native_bin: Path
    _is_stub: bool = False

    @classmethod
    def setUpClass(cls) -> None:
        cls.native_bin = _compile_native_cli_binary()
        with tempfile.TemporaryDirectory(prefix="agy_oracle_probe_") as td:
            root = Path(td)
            probe_data = root / "gemini"
            probe_cache = root / "cache"
            _write_transcript(
                probe_data,
                "antigravity-cli",
                "probe-conv",
                [
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T04:00:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 1000,
                        "output_tokens": 200,
                    }
                ],
            )
            probe_args = [
                "--json",
                "--no-sessions",
                "--offline",
                "--data-dir",
                str(probe_data),
                "--cache-dir",
                str(probe_cache),
                "--range",
                "2026-11-15:2026-11-17",
            ]
            proc = subprocess.run(
                [str(cls.native_bin), *probe_args],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode == 2 and not proc.stdout.strip() and _is_native_scanner_stub_source():
                cls._is_stub = True
            elif proc.returncode != 0:
                raise RuntimeError(
                    f"NativeUsageScanner CLI probe failed unexpectedly (rc={proc.returncode}):\n"
                    f"STDOUT: {proc.stdout}\nSTDERR: {proc.stderr}"
                )
            else:
                cls._is_stub = False

    def _require_native_implemented(self) -> None:
        if self._is_stub:
            self.skipTest("NativeUsageScanner stub in isolated worktree; runs full differential oracle after merge")

    def _run_oracle(
        self,
        args: Sequence[str],
        *,
        tz: Optional[str] = None,
    ) -> Dict[str, Any]:
        env = dict(os.environ)
        if tz is not None:
            env["TZ"] = tz
        proc = subprocess.run(
            [sys.executable, str(ORACLE_SCRIPT), *args],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )
        self.assertEqual(
            proc.returncode,
            0,
            msg=f"reference_scanner.py failed (rc={proc.returncode}) for args={list(args)}:\nSTDERR:\n{proc.stderr}",
        )
        return json.loads(proc.stdout)

    def _run_native(
        self,
        args: Sequence[str],
        *,
        tz: Optional[str] = None,
    ) -> Tuple[Dict[str, Any], float]:
        env = dict(os.environ)
        if tz is not None:
            env["TZ"] = tz
        t0 = time.perf_counter()
        proc = subprocess.run(
            [str(self.native_bin), *args],
            capture_output=True,
            text=True,
            env=env,
            check=False,
        )
        elapsed_ms = (time.perf_counter() - t0) * 1000.0
        self.assertEqual(
            proc.returncode,
            0,
            msg=f"native_scanner_cli failed (rc={proc.returncode}) for args={list(args)}:\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}",
        )
        payload = json.loads(proc.stdout)
        # Strict JSON totality (zero NaN/Inf)
        json.dumps(payload, allow_nan=False)
        return payload, elapsed_ms

    def _run_both(
        self,
        common_args: Sequence[str],
        *,
        py_cache: Path,
        native_cache: Path,
        tz: Optional[str] = None,
    ) -> Tuple[Dict[str, Any], Dict[str, Any], float]:
        py_args = [*common_args, "--cache-dir", str(py_cache)]
        sw_args = [*common_args, "--cache-dir", str(native_cache)]
        py_out = self._run_oracle(py_args, tz=tz)
        sw_out, sw_ms = self._run_native(sw_args, tz=tz)
        return py_out, sw_out, sw_ms

    def _assert_model_map_equal(
        self,
        py_models: Dict[str, Any],
        sw_models: Dict[str, Any],
        *,
        ctx: str,
        cost_tol: float,
    ) -> None:
        self.assertEqual(
            set(sw_models.keys()),
            set(py_models.keys()),
            msg=f"{ctx}: model class keys differ: swift={sorted(sw_models)} != oracle={sorted(py_models)}",
        )
        for mc in sorted(py_models.keys()):
            pm, sm = py_models[mc], sw_models[mc]
            for field in ("input_tokens", "output_tokens", "cache_write", "cache_read", "messages"):
                self.assertEqual(
                    sm.get(field),
                    pm.get(field),
                    msg=f"{ctx}.{mc}.{field}: swift={sm.get(field)!r} != oracle={pm.get(field)!r}",
                )
            self.assertAlmostEqual(
                float(sm["cost"]),
                float(pm["cost"]),
                delta=cost_tol,
                msg=f"{ctx}.{mc}.cost: swift={sm['cost']} != oracle={pm['cost']}",
            )

    def _assert_workspaces_equal(
        self,
        py_ws: List[Dict[str, Any]],
        sw_ws: List[Dict[str, Any]],
        *,
        ctx: str,
        cost_tol: float,
    ) -> None:
        self.assertEqual(
            len(sw_ws),
            len(py_ws),
            msg=f"{ctx}: workspace count mismatch: swift={sw_ws} != oracle={py_ws}",
        )
        for idx, (pw, sw) in enumerate(zip(py_ws, sw_ws)):
            self.assertEqual(sw["name"], pw["name"], msg=f"{ctx}[{idx}].name mismatch: swift={sw} oracle={pw}")
            self.assertEqual(sw["tokens"], pw["tokens"], msg=f"{ctx}[{idx}].tokens mismatch: swift={sw} oracle={pw}")
            self.assertEqual(sw["sessions"], pw["sessions"], msg=f"{ctx}[{idx}].sessions mismatch: swift={sw} oracle={pw}")
            self.assertAlmostEqual(
                float(sw["cost"]),
                float(pw["cost"]),
                delta=cost_tol,
                msg=f"{ctx}[{idx}].cost mismatch: swift={sw} oracle={pw}",
            )

    def assertOracleEquivalent(
        self,
        py: Dict[str, Any],
        sw: Dict[str, Any],
        *,
        include_sessions: bool = False,
        check_diagnostics: bool = True,
        check_file_global_diagnostics: bool = True,
        cost_tol: float = 1.001e-4,
        label: str = "oracle",
    ) -> None:
        self.assertEqual(sw.get("script_version"), py.get("script_version"), msg=f"{label}: script_version")
        self.assertEqual(sw.get("pricing_source"), py.get("pricing_source"), msg=f"{label}: pricing_source")

        # model_pricing
        py_mp, sw_mp = py["model_pricing"], sw["model_pricing"]
        self.assertEqual(set(sw_mp.keys()), set(py_mp.keys()), msg=f"{label}: model_pricing keys")
        for mc in py_mp:
            for ch in ("input", "output", "cache_write", "cache_read"):
                self.assertAlmostEqual(
                    float(sw_mp[mc][ch]),
                    float(py_mp[mc][ch]),
                    delta=1e-6,
                    msg=f"{label}.model_pricing.{mc}.{ch}",
                )

        # totals_by_model & grand totals & cache cliffs
        self._assert_model_map_equal(
            py["totals_by_model"], sw["totals_by_model"], ctx=f"{label}.totals_by_model", cost_tol=cost_tol
        )
        self.assertAlmostEqual(
            float(sw["grand_total_cost"]),
            float(py["grand_total_cost"]),
            delta=cost_tol,
            msg=f"{label}.grand_total_cost: swift={sw['grand_total_cost']} != oracle={py['grand_total_cost']}",
        )
        self.assertEqual(sw["cache_cliffs"], py["cache_cliffs"], msg=f"{label}.cache_cliffs")
        self.assertAlmostEqual(
            float(sw["cache_cliff_cost"]),
            float(py["cache_cliff_cost"]),
            delta=cost_tol,
            msg=f"{label}.cache_cliff_cost",
        )

        # Top workspaces
        self._assert_workspaces_equal(py["workspaces"], sw["workspaces"], ctx=f"{label}.workspaces", cost_tol=cost_tol)

        # daily_breakdown
        py_daily, sw_daily = py["daily_breakdown"], sw["daily_breakdown"]
        self.assertEqual(sorted(sw_daily.keys()), sorted(py_daily.keys()), msg=f"{label}.daily_breakdown keys")
        for dk in sorted(py_daily.keys()):
            pd, sd = py_daily[dk], sw_daily[dk]
            self._assert_model_map_equal(
                pd["models"], sd["models"], ctx=f"{label}.daily[{dk}].models", cost_tol=cost_tol
            )
            self.assertAlmostEqual(
                float(sd["total_cost"]),
                float(pd["total_cost"]),
                delta=cost_tol,
                msg=f"{label}.daily[{dk}].total_cost",
            )
            self.assertEqual(sd["cache_cliffs"], pd["cache_cliffs"], msg=f"{label}.daily[{dk}].cache_cliffs")
            self.assertAlmostEqual(
                float(sd["cache_cliff_cost"]),
                float(pd["cache_cliff_cost"]),
                delta=cost_tol,
                msg=f"{label}.daily[{dk}].cache_cliff_cost",
            )
            self._assert_workspaces_equal(
                pd["workspaces"], sd["workspaces"], ctx=f"{label}.daily[{dk}].workspaces", cost_tol=cost_tol
            )

        # Active time
        py_time, sw_time = py["time"], sw["time"]
        self.assertEqual(sw_time["gap_minutes"], py_time["gap_minutes"], msg=f"{label}.time.gap_minutes")
        py_tdays, sw_tdays = py_time["days"], sw_time["days"]
        self.assertEqual(sorted(sw_tdays.keys()), sorted(py_tdays.keys()), msg=f"{label}.time.days keys")
        for dk in sorted(py_tdays.keys()):
            ptd, std = py_tdays[dk], sw_tdays[dk]
            self.assertEqual(
                std["total_seconds"],
                ptd["total_seconds"],
                msg=f"{label}.time.days[{dk}].total_seconds: swift={std['total_seconds']} != oracle={ptd['total_seconds']}",
            )
            self.assertEqual(
                std["intervals"],
                ptd["intervals"],
                msg=f"{label}.time.days[{dk}].intervals: swift={std['intervals']} != oracle={ptd['intervals']}",
            )

        # Sessions
        if not include_sessions:
            self.assertNotIn("sessions", sw, msg=f"{label}: sessions must be omitted with --no-sessions")
        else:
            self.assertIn("sessions", sw, msg=f"{label}: sessions missing without --no-sessions")
            py_sess = {s["session_id"]: s for s in py["sessions"]}
            sw_sess = {s["session_id"]: s for s in sw["sessions"]}
            self.assertEqual(sorted(sw_sess.keys()), sorted(py_sess.keys()), msg=f"{label}.sessions IDs")
            for sid in sorted(py_sess.keys()):
                ps, ss = py_sess[sid], sw_sess[sid]
                self.assertEqual(ss["surface"], ps["surface"], msg=f"{label}.session[{sid}].surface")
                self.assertEqual(ss["project"], ps["project"], msg=f"{label}.session[{sid}].project")
                self.assertEqual(ss["first_message"], ps["first_message"], msg=f"{label}.session[{sid}].first_message")
                if ps["timestamp"] is None:
                    self.assertIsNone(ss["timestamp"], msg=f"{label}.session[{sid}].timestamp")
                else:
                    self.assertIsNotNone(ss["timestamp"], msg=f"{label}.session[{sid}].timestamp")
                    self.assertEqual(
                        _parse_iso_instant(ss["timestamp"]),
                        _parse_iso_instant(ps["timestamp"]),
                        msg=f"{label}.session[{sid}].timestamp: swift={ss['timestamp']!r} != oracle={ps['timestamp']!r}",
                    )
                self._assert_model_map_equal(
                    ps["models"], ss["models"], ctx=f"{label}.session[{sid}].models", cost_tol=cost_tol
                )
                self.assertAlmostEqual(
                    float(ss["total_cost"]),
                    float(ps["total_cost"]),
                    delta=cost_tol,
                    msg=f"{label}.session[{sid}].total_cost",
                )
                self.assertEqual(ss["cache_cliffs"], ps["cache_cliffs"], msg=f"{label}.session[{sid}].cache_cliffs")
                self.assertAlmostEqual(
                    float(ss["cache_cliff_cost"]),
                    float(ps["cache_cliff_cost"]),
                    delta=cost_tol,
                    msg=f"{label}.session[{sid}].cache_cliff_cost",
                )

        # Diagnostics
        if check_diagnostics:
            py_d, sw_d = py["diagnostics"], sw["diagnostics"]
            always_keys = ("unique_messages", "raw_usage_lines", "checkpoint_steps", "files_failed")
            for k in always_keys:
                self.assertEqual(sw_d.get(k), py_d.get(k), msg=f"{label}.diagnostics.{k}")
            if check_file_global_diagnostics:
                global_keys = (
                    "null_msg_id_lines",
                    "usage_upgraded_lines",
                    "skipped_lines",
                    "sentinel_ts_lines",
                    "skipped_encrypted_pb",
                    "sqlite_supplemented_steps",
                    "null_ts_lines",
                    "time_event_lines",
                )
                for k in global_keys:
                    self.assertEqual(sw_d.get(k), py_d.get(k), msg=f"{label}.diagnostics.{k}")
                if py_d["inflation_factor"] is None:
                    self.assertIsNone(sw_d.get("inflation_factor"), msg=f"{label}.diagnostics.inflation_factor")
                else:
                    self.assertIsNotNone(sw_d.get("inflation_factor"), msg=f"{label}.diagnostics.inflation_factor")
                    self.assertAlmostEqual(
                        float(sw_d["inflation_factor"]),
                        float(py_d["inflation_factor"]),
                        delta=1e-3,
                        msg=f"{label}.diagnostics.inflation_factor",
                    )
            self.assertIn("prefiltered_lines", sw_d)
            self.assertIs(type(sw_d["prefiltered_lines"]), int)
            self.assertGreaterEqual(sw_d["prefiltered_lines"], 0)

    # ------------------------------------------------------------------
    # Test 0: Harness smoke (always runs, even in pre-merge stub worktree)
    # ------------------------------------------------------------------
    def test_00_native_harness_compiles_and_oracle_runs(self) -> None:
        self.assertTrue(self.native_bin.is_file() and os.access(self.native_bin, os.X_OK))
        self.assertTrue(ORACLE_SCRIPT.is_file())
        with tempfile.TemporaryDirectory(prefix="agy_oracle_t0_") as td:
            root = Path(td)
            data_dir = root / "gemini"
            cache_dir = root / "cache"
            _write_transcript(
                data_dir,
                "antigravity-cli",
                "smoke-conv",
                [
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T04:00:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 1000,
                        "output_tokens": 200,
                    }
                ],
            )
            out = self._run_oracle(
                [
                    "--json",
                    "--no-sessions",
                    "--offline",
                    "--data-dir",
                    str(data_dir),
                    "--cache-dir",
                    str(cache_dir),
                    "--range",
                    "2026-11-15:2026-11-17",
                ],
                tz="UTC",
            )
            self.assertEqual(out["script_version"], "3.1.1")
            self.assertEqual(out["totals_by_model"]["carbon"]["input_tokens"], 1000)

    # ------------------------------------------------------------------
    # Test 1: Multi-surface dedup, SQLite gen_metadata, .pb & Workspaces
    # ------------------------------------------------------------------
    def test_01_multi_surface_dedup_sqlite_gen_metadata_pb_and_workspaces(self) -> None:
        self._require_native_implemented()
        with tempfile.TemporaryDirectory(prefix="agy_oracle_t1_") as td:
            root = Path(td)
            gemini = root / "gemini"
            py_cache = root / "py_cache"
            sw_cache = root / "sw_cache"
            home = Path.home()

            # Shared multi-surface conversation: CLI + Desktop mirror
            _write_transcript(
                gemini,
                "antigravity-cli",
                "conv-shared",
                [
                    {
                        "step_index": 0,
                        "type": "USER_INPUT",
                        "created_at": "2026-11-16T08:00:00.123456Z",
                        "content": "<USER_REQUEST>\nAudit native scanner parity\n</USER_REQUEST>",
                    },
                    # Streaming rewrite for step 1 (RUNNING -> DONE upgrade)
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "RUNNING",
                        "created_at": "2026-11-16T08:00:10Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 4000,
                        "cache_read_tokens": 12000,
                        "output_tokens": 80,
                    },
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T08:00:25Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 4000,
                        "cache_read_tokens": 12000,
                        "output_tokens": 650,
                    },
                    # Step 2: model omitted in JSONL -> SQLite gen_metadata supplies model + cache_write via packed f2
                    {
                        "step_index": 2,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T08:02:00Z",
                        "input_tokens": 3000,
                        "cache_read_tokens": 15000,
                        "output_tokens": 400,
                    },
                    # Step 3: also covered by packed f2=[2,3] in SQLite gen_metadata
                    {
                        "step_index": 3,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T08:04:00Z",
                        "model": "gemini-pro-orchestrator-neon",
                        "input_tokens": 2500,
                        "cache_read_tokens": 18000,
                        "output_tokens": 300,
                    },
                ],
            )
            # Chunk file inside .system_generated/logs/chunks/ MUST be ignored
            chunk_path = (
                gemini / "antigravity-cli" / "brain" / "conv-shared"
                / ".system_generated" / "logs" / "chunks" / "chunk-001.jsonl"
            )
            chunk_path.parent.mkdir(parents=True, exist_ok=True)
            chunk_path.write_text(
                json.dumps({
                    "step_index": 99,
                    "type": "PLANNER_RESPONSE",
                    "created_at": "2026-11-16T08:05:00Z",
                    "model": "gemini-4-carbon-high",
                    "input_tokens": 999_999,
                    "output_tokens": 999_999,
                }) + "\n",
                encoding="utf-8",
            )

            # Desktop mirror of conv-shared with overlapping steps 1-2 + desktop-only step 4
            _write_transcript(
                gemini,
                "antigravity",
                "conv-shared",
                [
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T08:00:25Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 4000,
                        "cache_read_tokens": 12000,
                        "output_tokens": 500,  # lower than CLI 650 -> max wins
                    },
                    {
                        "step_index": 2,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T08:02:00Z",
                        "input_tokens": 3500,  # higher than CLI 3000 -> upgrades!
                        "cache_read_tokens": 15000,
                        "output_tokens": 400,
                    },
                    {
                        "step_index": 4,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T08:06:00Z",
                        "input_tokens": 1500,
                        "output_tokens": 250,
                    },
                ],
            )

            # SQLite gen_metadata for conv-shared on CLI (packed f2=[2, 3]) and Desktop (fallback idx=4, f21 label)
            cli_conv_dir = gemini / "antigravity-cli" / "conversations"
            cli_conv_dir.mkdir(parents=True, exist_ok=True)
            conn_cli = sqlite3.connect(str(cli_conv_dir / "conv-shared.db"))
            conn_cli.execute("CREATE TABLE gen_metadata (idx INT PRIMARY KEY, data BLOB, size INT)")
            blob_packed = _build_gen_metadata_blob(
                inp=3000, out=400, cache_write=6400, cache_read=15000,
                model_str=b"gemini-pro-orchestrator-neon", f2_steps=[2, 3],
            )
            conn_cli.execute("INSERT INTO gen_metadata VALUES (?, ?, ?)", (0, blob_packed, len(blob_packed)))
            conn_cli.commit()
            conn_cli.close()

            desk_conv_dir = gemini / "antigravity" / "conversations"
            desk_conv_dir.mkdir(parents=True, exist_ok=True)
            conn_desk = sqlite3.connect(str(desk_conv_dir / "conv-shared.db"))
            conn_desk.execute("CREATE TABLE gen_metadata (idx INT PRIMARY KEY, data BLOB, size INT)")
            blob_f21 = _build_gen_metadata_blob(
                inp=1500, out=250, cache_write=1200, cache_read=0,
                model_str=b"Orchestrator (Argon)", f2_steps=None, use_f21_label=True,
            )
            conn_desk.execute("INSERT INTO gen_metadata VALUES (?, ?, ?)", (4, blob_f21, len(blob_f21)))
            conn_desk.commit()
            conn_desk.close()

            # Encrypted .pb files: 2 orphan (counted in skipped_encrypted_pb), 1 matched to conv-shared (NOT counted)
            (cli_conv_dir / "enc-only-1.pb").write_bytes(b"\xde\xad\xbe\xef" * 8)
            (cli_conv_dir / "enc-only-2.pb").write_bytes(b"\xca\xfe\xba\xbe" * 8)
            (cli_conv_dir / "conv-shared.pb").write_bytes(b"\x01\x02\x03\x04" * 4)

            # Additional sessions covering all workspace attribution paths & top-5 cap (6 total workspaces)
            extra_convs = [
                ("conv-proto-nested", "antigravity-cli", "gemini-4-carbon-high", 90_000, 500),
                ("conv-proto-direct", "antigravity", "gemini-4-argon-high", 70_000, 400),
                ("conv-meta-json", "antigravity-cli", "gemini-3.8-flash-high", 60_000, 300),
                ("conv-home-only", "antigravity-ide", "gemini-4-hydrogen-high", 40_000, 200),
                ("conv-6th-tail", "antigravity-ide", "gpt-oss-120b-medium", 5_000, 100),
            ]
            for cid, surf, mdl, inp, outp in extra_convs:
                _write_transcript(
                    gemini,
                    surf,
                    cid,
                    [
                        {
                            "step_index": 1,
                            "type": "PLANNER_RESPONSE",
                            "status": "DONE",
                            "created_at": "2026-11-16T09:00:00Z",
                            "model": mdl,
                            "input_tokens": inp,
                            "output_tokens": outp,
                        }
                    ],
                )

            # 1) antigravity-cli/conversation_summaries.db: JSON workspace_uris + protobuf nested f9->f1
            cli_sum_db = gemini / "antigravity-cli" / "conversation_summaries.db"
            c_sum1 = sqlite3.connect(str(cli_sum_db))
            c_sum1.execute(
                "CREATE TABLE conversation_summaries "
                "(conversation_id TEXT PRIMARY KEY, workspace_uris TEXT NOT NULL DEFAULT '', raw_summary BLOB)"
            )
            c_sum1.execute(
                "INSERT INTO conversation_summaries VALUES (?, ?, NULL)",
                ("conv-shared", json.dumps([f"file://{home}", f"file://{home}/Developer/Oracle%20Alpha"])),
            )
            nested_f9 = _encode_len_field(9, _encode_len_field(1, f"file://{home}/Projects/NestedProto".encode("utf-8")))
            c_sum1.execute("INSERT INTO conversation_summaries VALUES (?, '', ?)", ("conv-proto-nested", nested_f9))
            c_sum1.execute(
                "INSERT INTO conversation_summaries VALUES (?, ?, NULL)",
                ("conv-home-only", json.dumps([f"file://{home}"])),
            )
            c_sum1.execute(
                "INSERT INTO conversation_summaries VALUES (?, ?, NULL)",
                ("conv-6th-tail", json.dumps([f"file://{home}/Projects/SixthTail"])),
            )
            c_sum1.commit()
            c_sum1.close()

            # 2) antigravity/conversations/conversation_summaries.db: direct protobuf f9 string
            desk_sum_db = desk_conv_dir / "conversation_summaries.db"
            c_sum2 = sqlite3.connect(str(desk_sum_db))
            c_sum2.execute("CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, summary BLOB)")
            direct_f9 = _encode_len_field(9, b"file:///opt/work/DirectProto")
            c_sum2.execute("INSERT INTO conversation_summaries VALUES (?, ?)", ("conv-proto-direct", direct_f9))
            c_sum2.commit()
            c_sum2.close()

            # 3) antigravity-cli/cache/conversation_metadata.json fallback
            meta_json = gemini / "antigravity-cli" / "cache" / "conversation_metadata.json"
            meta_json.parent.mkdir(parents=True, exist_ok=True)
            meta_json.write_text(
                json.dumps({
                    "conversations": {
                        "conv-meta-json": {
                            "summary": {
                                "ID": "conv-meta-json",
                                "WorkspaceURIs": [f"file://{home}/Developer/MetaJSONRepo"],
                            }
                        }
                    }
                }),
                encoding="utf-8",
            )

            # Verify BOTH with sessions and --no-sessions
            for include_sessions in (True, False):
                args = [
                    "--json",
                    "--offline",
                    "--data-dir",
                    str(gemini),
                    "--range",
                    "2026-11-16:2026-11-16",
                ]
                if not include_sessions:
                    args.append("--no-sessions")
                py_out, sw_out, _ = self._run_both(
                    args, py_cache=py_cache, native_cache=sw_cache, tz="UTC"
                )
                self.assertOracleEquivalent(
                    py_out,
                    sw_out,
                    include_sessions=include_sessions,
                    label=f"t1_sessions={include_sessions}",
                )
                self.assertEqual(sw_out["diagnostics"]["skipped_encrypted_pb"], 2)
                self.assertEqual(len(sw_out["workspaces"]), 5)
                ws_names = [w["name"] for w in sw_out["workspaces"]]
                self.assertIn("Oracle Alpha", ws_names)
                self.assertIn("NestedProto", ws_names)
                self.assertIn("DirectProto", ws_names)
                self.assertIn("MetaJSONRepo", ws_names)
                self.assertNotIn("SixthTail", ws_names)

    # ------------------------------------------------------------------
    # Test 2: Sequential Cache Cliffs, CHECKPOINT, modelUsage, Sentinels, CE-10
    # ------------------------------------------------------------------
    def test_02_cache_cliffs_checkpoints_model_usage_sentinels_malformed_and_ce10(self) -> None:
        self._require_native_implemented()
        with tempfile.TemporaryDirectory(prefix="agy_oracle_t2_") as td:
            root = Path(td)
            gemini = root / "gemini"
            py_cache = root / "py_cache"
            sw_cache = root / "sw_cache"

            # Conversation A: Sequential Cache Cliffs + CHECKPOINT + modelUsage + cache_read_tokens:0 + sentinels + malformed JSON
            _write_transcript(
                gemini,
                "antigravity-cli",
                "conv-cliffs",
                [
                    # Malformed & non-dict JSON lines -> skipped_lines
                    "{broken json line without closing brace",
                    "[1, 2, 3]",
                    '"bare string"',
                    # Sentinel timestamps -> sentinel_ts_lines (must not enter usage or time)
                    {
                        "step_index": 0,
                        "type": "PLANNER_RESPONSE",
                        "created_at": "0001-01-01T00:00:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 500_000,
                        "output_tokens": 50_000,
                    },
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "created_at": "1969-12-31T23:59:59Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 500_000,
                        "output_tokens": 50_000,
                    },
                    # Turn 1 (step 10): Warm cache (prev_ctx=100k >= 50k, prev_hit=90% >= 50%)
                    {
                        "step_index": 10,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:00:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 10_000,
                        "cache_read_tokens": 90_000,
                        "output_tokens": 500,
                    },
                    # Turn 2 (step 11): TRUE CACHE CLIFF (curr_inp=100k >= 50k, curr_cr=5k -> hit=4.76% < 15%)
                    # Streaming RUNNING + DONE -> must count ONCE!
                    {
                        "step_index": 11,
                        "type": "PLANNER_RESPONSE",
                        "status": "RUNNING",
                        "created_at": "2026-11-16T05:02:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 100_000,
                        "cache_read_tokens": 5_000,
                        "output_tokens": 100,
                    },
                    {
                        "step_index": 11,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:02:05Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 100_000,
                        "cache_read_tokens": 5_000,
                        "output_tokens": 600,
                    },
                    # Turn 3 (step 12): Warm recovery (ctx=120k, hit=83.3%)
                    {
                        "step_index": 12,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:04:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 20_000,
                        "cache_read_tokens": 100_000,
                        "output_tokens": 400,
                    },
                    # Turn 4 (step 13): Exact 15% boundary (15k / 100k == 0.15) -> NOT a cliff
                    {
                        "step_index": 13,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:05:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 85_000,
                        "cache_read_tokens": 15_000,
                        "output_tokens": 300,
                    },
                    # Turn 5 (step 14): Warm again (ctx=200k, hit=90%)
                    {
                        "step_index": 14,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:06:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 20_000,
                        "cache_read_tokens": 180_000,
                        "output_tokens": 200,
                    },
                    # Turn 6 (step 15): cache_read_tokens=0 MUST take precedence over legacy cache_read=150_000!
                    # With cache_read_tokens=0, curr_inp=120k >= 50k, curr_ctx=120k >= 0.5*200k=100k, hit=0% < 15% -> 2nd TRUE CLIFF!
                    {
                        "step_index": 15,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:07:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 120_000,
                        "cache_read_tokens": 0,
                        "cache_read": 150_000,
                        "cache_write_tokens": 0,
                        "cache_write": 9_000,
                        "output_tokens": 250,
                    },
                    # Turn 7 (step 16): CHECKPOINT step inheriting model + streaming upgrade
                    {
                        "step_index": 16,
                        "type": "CHECKPOINT",
                        "status": "RUNNING",
                        "created_at": "2026-11-16T05:08:00Z",
                        "input_tokens": 8_000,
                        "cache_read_tokens": 40_000,
                        "output_tokens": 50,
                    },
                    {
                        "step_index": 16,
                        "type": "CHECKPOINT",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:08:05Z",
                        "input_tokens": 8_000,
                        "cache_read_tokens": 40_000,
                        "output_tokens": 450,
                    },
                    # Turn 8 (step 17): CHECKPOINT with nested camelCase modelUsage
                    {
                        "step_index": 17,
                        "type": "CHECKPOINT",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:09:00Z",
                        "modelUsage": {
                            "inputTokens": 6_000,
                            "outputTokens": 300,
                            "cacheReadTokens": 12_000,
                            "cacheWriteTokens": 1_500,
                        },
                    },
                    # Turn 9 (step 18): PLANNER_RESPONSE with nested snake_case model_usage + nested model
                    {
                        "step_index": 18,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:10:00Z",
                        "model": "",
                        "model_usage": {
                            "model": "gemini-4-neon-high",
                            "input_tokens": 4_000,
                            "output_tokens": 200,
                            "cache_read": 8_000,
                            "cache_write": 500,
                        },
                    },
                    # Unindexed step (no step_index -> null_msg_id_lines)
                    {
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-11-16T05:11:00Z",
                        "model": "gemini-4-hydrogen-high",
                        "input_tokens": 2_000,
                        "output_tokens": 150,
                    },
                ],
            )

            # CE-10 within-file commutativity: null-ts FIRST vs ts FIRST
            line_null = {
                "step_index": 1,
                "type": "PLANNER_RESPONSE",
                "created_at": None,
                "model": "gemini-4-carbon-high",
                "input_tokens": 1_000,
                "output_tokens": 100,
            }
            line_ts = {
                "step_index": 1,
                "type": "PLANNER_RESPONSE",
                "created_at": "2026-11-16T06:00:00Z",
                "model": "gemini-4-carbon-high",
                "input_tokens": 1_000,
                "output_tokens": 500,
            }
            _write_transcript(gemini, "antigravity-cli", "conv-ce10-null-first", [line_null, line_ts])
            _write_transcript(gemini, "antigravity-cli", "conv-ce10-ts-first", [line_ts, line_null])

            # CE-10 cross-surface upgrade: CLI has null timestamp, Desktop has real timestamp
            _write_transcript(
                gemini,
                "antigravity-cli",
                "conv-ce10-cross",
                [
                    {
                        "step_index": 7,
                        "type": "PLANNER_RESPONSE",
                        "created_at": None,
                        "model": "claude-sonnet-4-6",
                        "input_tokens": 3_000,
                        "output_tokens": 200,
                    }
                ],
            )
            _write_transcript(
                gemini,
                "antigravity",
                "conv-ce10-cross",
                [
                    {
                        "step_index": 7,
                        "type": "PLANNER_RESPONSE",
                        "created_at": "2026-11-16T07:00:00Z",
                        "model": "claude-sonnet-4-6",
                        "input_tokens": 3_000,
                        "output_tokens": 450,
                    }
                ],
            )

            args = [
                "--json",
                "--offline",
                "--data-dir",
                str(gemini),
                "--range",
                "2026-11-16:2026-11-16",
            ]
            py_out, sw_out, _ = self._run_both(args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_out, sw_out, include_sessions=True, label="t2_cliffs_ce10")
            self.assertEqual(sw_out["cache_cliffs"], 2)
            self.assertEqual(sw_out["diagnostics"]["checkpoint_steps"], 2)
            self.assertEqual(sw_out["diagnostics"]["sentinel_ts_lines"], 2)
            self.assertEqual(sw_out["diagnostics"]["skipped_lines"], 3)
            self.assertEqual(sw_out["diagnostics"]["null_msg_id_lines"], 1)

            # Confirm CE-10 commutativity between conv-ce10-null-first and conv-ce10-ts-first
            sess_by_id = {s["session_id"]: s for s in sw_out["sessions"]}
            self.assertEqual(
                sess_by_id["conv-ce10-null-first"]["models"],
                sess_by_id["conv-ce10-ts-first"]["models"],
            )
            self.assertEqual(
                sess_by_id["conv-ce10-cross"]["models"]["claude"]["output_tokens"],
                450,
            )

    # ------------------------------------------------------------------
    # Test 3: DST Fall-Back (CE-09a), Midnight Spring-Forward (CE-09b), & TZs
    # ------------------------------------------------------------------
    def test_03_dst_spring_forward_fallback_and_timezones(self) -> None:
        self._require_native_implemented()
        with tempfile.TemporaryDirectory(prefix="agy_oracle_t3_") as td:
            root = Path(td)

            def _make_step_stream(start_utc: datetime, count: int, step_sec: int, model: str) -> List[Dict[str, Any]]:
                out: List[Dict[str, Any]] = []
                for i in range(count):
                    ts = (start_utc + timedelta(seconds=i * step_sec)).strftime("%Y-%m-%dT%H:%M:%SZ")
                    out.append({
                        "step_index": i + 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": ts,
                        "model": model,
                        "input_tokens": 1_000,
                        "output_tokens": 100,
                    })
                return out

            # Isolate each DST scenario in its own data-dir so exact second assertions never cross-contaminate.
            dir_fallback = root / "gemini_fallback"
            dir_havana = root / "gemini_havana"
            dir_ny_spring = root / "gemini_ny_spring"
            dir_midnight = root / "gemini_midnight"

            # CE-09a: 2026-11-01 04:30Z .. 07:30Z (America/New_York 25h fall-back: 00:30 EDT .. 02:30 EST = 10,800s)
            _write_transcript(
                dir_fallback,
                "antigravity-cli",
                "conv-dst-fallback",
                _make_step_stream(datetime(2026, 11, 1, 4, 30, tzinfo=timezone.utc), 37, 300, "gemini-4-carbon-high"),
            )

            # CE-09b: 2026-03-08 04:30Z .. 05:30Z (America/Havana midnight spring-forward: 23:30 CST .. 01:30 CDT = 3,600s)
            _write_transcript(
                dir_havana,
                "antigravity-cli",
                "conv-dst-havana",
                _make_step_stream(datetime(2026, 3, 8, 4, 30, tzinfo=timezone.utc), 13, 300, "gemini-4-neon-high"),
            )

            # US Spring-Forward: 2026-03-08 06:30Z .. 07:30Z (America/New_York 01:30 EST .. 03:30 EDT = 3,600s)
            _write_transcript(
                dir_ny_spring,
                "antigravity-cli",
                "conv-dst-ny-spring",
                _make_step_stream(datetime(2026, 3, 8, 6, 30, tzinfo=timezone.utc), 13, 300, "gemini-4-argon-high"),
            )

            # Cross-UTC+8 midnight conversation: 2026-11-16 15:55Z .. 16:10Z (Asia/Shanghai 23:55 .. 00:10 = 900s)
            _write_transcript(
                dir_midnight,
                "antigravity-cli",
                "conv-shanghai-midnight",
                _make_step_stream(datetime(2026, 11, 16, 15, 55, tzinfo=timezone.utc), 4, 300, "gemini-4-hydrogen-high"),
            )

            cases = [
                (dir_fallback, "America/New_York", "2026-11-01:2026-11-01", {"2026-11-01": 10_800}),
                (dir_havana, "America/Havana", "2026-03-07:2026-03-08", {"2026-03-07": 1_800, "2026-03-08": 1_800}),
                (dir_ny_spring, "America/New_York", "2026-03-08:2026-03-08", {"2026-03-08": 3_600}),
                (dir_midnight, "Asia/Shanghai", "2026-11-16:2026-11-17", {"2026-11-16": 300, "2026-11-17": 600}),
                (dir_midnight, "UTC", "2026-11-16:2026-11-17", {"2026-11-16": 900, "2026-11-17": 0}),
            ]

            for idx, (data_dir, tz_name, rng, expected_secs) in enumerate(cases):
                with self.subTest(tz=tz_name, range=rng):
                    py_cache = root / f"py_cache_{idx}"
                    sw_cache = root / f"sw_cache_{idx}"
                    args = [
                        "--json",
                        "--no-sessions",
                        "--offline",
                        "--data-dir",
                        str(data_dir),
                        "--range",
                        rng,
                    ]
                    py_out, sw_out, _ = self._run_both(args, py_cache=py_cache, native_cache=sw_cache, tz=tz_name)
                    self.assertOracleEquivalent(
                        py_out, sw_out, include_sessions=False, label=f"t3_{tz_name}_{rng}"
                    )
                    for dk, exp_s in expected_secs.items():
                        actual_s = sw_out["time"]["days"][dk]["total_seconds"]
                        self.assertEqual(actual_s, exp_s, msg=f"{tz_name} {dk}: got {actual_s}s != {exp_s}s")

            # Also verify shared-cache TZ invalidation (Asia/Shanghai -> UTC against the same cache_dir)
            shared_py = root / "shared_py_cache"
            shared_sw = root / "shared_sw_cache"
            args_mid = ["--json", "--no-sessions", "--offline", "--data-dir", str(dir_midnight), "--range", "2026-11-16:2026-11-17"]
            py_sh, sw_sh, _ = self._run_both(args_mid, py_cache=shared_py, native_cache=shared_sw, tz="Asia/Shanghai")
            self.assertOracleEquivalent(py_sh, sw_sh, label="t3_shared_shanghai")
            py_utc, sw_utc, _ = self._run_both(args_mid, py_cache=shared_py, native_cache=shared_sw, tz="UTC")
            self.assertOracleEquivalent(py_utc, sw_utc, label="t3_shared_utc_after_tz_switch")
            self.assertEqual(sw_utc["time"]["days"]["2026-11-16"]["total_seconds"], 900)
            self.assertEqual(sw_utc["time"]["days"]["2026-11-17"]["total_seconds"], 0)

    # ------------------------------------------------------------------
    # Test 4: LiteLLM Cached Pricing, Floors, Prefixes, Modifiers & --offline
    # ------------------------------------------------------------------
    def test_04_litellm_pricing_floors_prefixes_modifiers_and_offline(self) -> None:
        self._require_native_implemented()
        with tempfile.TemporaryDirectory(prefix="agy_oracle_t4_") as td:
            root = Path(td)
            gemini = root / "gemini"

            litellm_doc = {
                "claude-sonnet-4-6": {
                    "input_cost_per_token": 3.0e-6,
                    "output_cost_per_token": 1.5e-5,
                    "cache_creation_input_token_cost": 3.75e-6,
                    "cache_read_input_token_cost": 3.0e-7,
                },
                "claude-sonnet-5-5": {
                    "input_cost_per_token": 3.5e-6,
                    "output_cost_per_token": 1.75e-5,
                    "cache_creation_input_token_cost": 4.375e-6,
                    "cache_read_input_token_cost": 3.5e-7,
                },
                # Promotional below-floor entries -> MUST be clamped up to STANDARD_LIST_PRICE_FLOORS!
                "gemini/gemini-4-carbon": {
                    "input_cost_per_token": 2.0e-6,
                    "output_cost_per_token": 1.0e-5,
                    "cache_read_input_token_cost": 1.0e-7,
                },
                "gemini/gemini-4-neon": {
                    "input_cost_per_token": 1.5e-6,
                    "output_cost_per_token": 7.5e-6,
                    "cache_read_input_token_cost": 7.5e-8,
                },
                "vertex_ai/gemini-4-hydrogen": {
                    "input_cost_per_token": 1.0e-6,
                    "output_cost_per_token": 5.0e-6,
                    "cache_read_input_token_cost": 5.0e-8,
                },
                "gemini/gemini-2.5-flash": {
                    "input_cost_per_token": 3.5e-7,
                    "output_cost_per_token": 2.8e-6,
                    "cache_read_input_token_cost": 8.75e-8,
                },
                "openrouter/openai/gpt-oss-120b": {
                    "input_cost_per_token": 2.5e-7,
                    "output_cost_per_token": 1.0e-6,
                },
                "broken-model": {
                    "input_cost_per_token": None,
                    "output_cost_per_token": "not-a-number",
                },
            }

            models_under_test = [
                "claude-sonnet-4-6",
                "claude-sonnet-5-5-high",
                "claude-opus-5-5-thinking",
                "claude-opus-4-6",
                "gemini-4-carbon-high",
                "gemini-pro-orchestrator",
                "gemini-4-neon-xhigh",
                "gemini-pro-orchestrator-neon",
                "gemini-4-hydrogen-tiered-xhigh",
                "gemini-flash-worker-agy",
                "gemini-2.5-flash-high",
                "vertex_ai/gemini-2.5-flash@20260101[1m]",
                "gpt-oss-120b-medium",
                "broken-model",
            ]
            lines = [
                {
                    "step_index": i + 1,
                    "type": "PLANNER_RESPONSE",
                    "status": "DONE",
                    "created_at": f"2026-11-16T10:{i:02d}:00Z",
                    "model": mdl,
                    "input_tokens": 100_000,
                    "output_tokens": 20_000,
                    "cache_read_tokens": 200_000,
                    "cache_write_tokens": 10_000,
                }
                for i, mdl in enumerate(models_under_test)
            ]
            _write_transcript(gemini, "antigravity-cli", "conv-pricing", lines)

            # Mode A: Cached litellm_pricing.json present + --offline -> pricing_source == "litellm"
            py_litellm_cache = root / "py_litellm"
            sw_litellm_cache = root / "sw_litellm"
            for cdir in (py_litellm_cache, sw_litellm_cache):
                cdir.mkdir(parents=True, exist_ok=True)
                (cdir / "litellm_pricing.json").write_text(json.dumps(litellm_doc), encoding="utf-8")

            args = [
                "--json",
                "--offline",
                "--data-dir",
                str(gemini),
                "--range",
                "2026-11-16:2026-11-16",
            ]
            py_l, sw_l, _ = self._run_both(args, py_cache=py_litellm_cache, native_cache=sw_litellm_cache, tz="UTC")
            self.assertOracleEquivalent(py_l, sw_l, include_sessions=True, label="t4_litellm_offline")
            self.assertEqual(sw_l["pricing_source"], "litellm")
            # Newest claude-sonnet-5-5 wins for model_pricing["claude"]
            self.assertAlmostEqual(sw_l["model_pricing"]["claude"]["input"], 3.50, places=4)
            # Floor enforced for gemini-4-carbon ($4.00 / $20.00 / $5.00 / $0.20)
            self.assertAlmostEqual(sw_l["model_pricing"]["carbon"]["input"], 4.00, places=4)
            self.assertAlmostEqual(sw_l["model_pricing"]["carbon"]["output"], 20.00, places=4)

            # Mode B: Empty cache dir + --offline -> pricing_source == "fallback"
            py_fb_cache = root / "py_fallback"
            sw_fb_cache = root / "sw_fallback"
            py_f, sw_f, _ = self._run_both(args, py_cache=py_fb_cache, native_cache=sw_fb_cache, tz="UTC")
            self.assertOracleEquivalent(py_f, sw_f, include_sessions=True, label="t4_fallback_offline")
            self.assertEqual(sw_f["pricing_source"], "fallback")
            self.assertNotAlmostEqual(sw_l["grand_total_cost"], sw_f["grand_total_cost"], places=3)

    # ------------------------------------------------------------------
    # Test 5: Incremental v3 Cache (CE-08), Invalidation (mtime/WAL/delete),
    #         --time-year 2026 & --project Filter Parity
    # ------------------------------------------------------------------
    def test_05_incremental_cache_v3_ce08_invalidation_time_year_and_project_filter(self) -> None:
        self._require_native_implemented()
        with tempfile.TemporaryDirectory(prefix="agy_oracle_t5_") as td:
            root = Path(td)
            gemini = root / "gemini"
            py_cache = root / "py_cache"
            sw_cache = root / "sw_cache"
            home = Path.home()

            # CE-08 out-of-order timestamps: line 1 is Feb 2026, line 2 is Jan 2026
            ce08_path = _write_transcript(
                gemini,
                "antigravity-cli",
                "conv-ce08",
                [
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-02-05T10:00:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 2_000,
                        "output_tokens": 100,
                    },
                    {
                        "step_index": 2,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-01-15T10:00:00Z",
                        "model": "gemini-4-carbon-high",
                        "input_tokens": 4_000,
                        "output_tokens": 1_000,
                    },
                ],
            )
            # Second session for project filter & deletion pruning test
            temp_conv_path = _write_transcript(
                gemini,
                "antigravity-cli",
                "conv-beta",
                [
                    {
                        "step_index": 1,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-01-15T11:00:00Z",
                        "model": "gemini-4-neon-high",
                        "input_tokens": 6_000,
                        "output_tokens": 500,
                    },
                    {
                        "step_index": 2,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": "2026-01-15T11:04:00Z",
                        "model": "gemini-4-neon-high",
                        "input_tokens": 1_000,
                        "output_tokens": 200,
                    },
                ],
            )

            # Workspace attribution for --project filter parity
            sum_db = gemini / "antigravity-cli" / "conversation_summaries.db"
            cs = sqlite3.connect(str(sum_db))
            cs.execute("CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, workspace_uris TEXT)")
            cs.execute("INSERT INTO conversation_summaries VALUES (?, ?)", ("conv-ce08", json.dumps([f"file://{home}/Developer/RepoAlpha"])))
            cs.execute("INSERT INTO conversation_summaries VALUES (?, ?)", ("conv-beta", json.dumps([f"file://{home}/Developer/RepoBeta"])))
            cs.commit()
            cs.close()

            # 1) Cold (--no-cache) Jan scan
            jan_cold_args = ["--json", "--offline", "--no-cache", "--data-dir", str(gemini), "--range", "2026-01-01:2026-01-31"]
            py_cold, sw_cold, _ = self._run_both(jan_cold_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_cold, sw_cold, include_sessions=True, label="t5_ce08_cold")

            # 2) Prime v3 cache with wider Jan-Feb scan
            wide_args = ["--json", "--offline", "--data-dir", str(gemini), "--range", "2026-01-01:2026-02-28"]
            py_wide, sw_wide, _ = self._run_both(wide_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_wide, sw_wide, include_sessions=True, label="t5_ce08_prime")
            v3_cache_file = sw_cache / "scan-cache-v3.bin"
            self.assertTrue(v3_cache_file.is_file() and v3_cache_file.stat().st_size > 0, "scan-cache-v3.bin must be written")

            # 3) Warm cached Jan scan must equal Cold Jan scan AND hit cache!
            jan_warm_args = ["--json", "--offline", "--data-dir", str(gemini), "--range", "2026-01-01:2026-01-31"]
            py_warm, sw_warm, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_warm, sw_warm, include_sessions=True, label="t5_ce08_warm")
            self.assertOracleEquivalent(sw_cold, sw_warm, include_sessions=True, label="t5_cold_vs_warm")
            self.assertGreaterEqual(sw_warm["diagnostics"]["cache_hit_files"], 2)
            self.assertEqual(sw_warm["diagnostics"]["cache_miss_files"], 0)

            # 4) Transcript modification invalidation (mtime_ns + size change)
            with open(ce08_path, "a", encoding="utf-8") as f:
                f.write(json.dumps({
                    "step_index": 3,
                    "type": "PLANNER_RESPONSE",
                    "status": "DONE",
                    "created_at": "2026-01-15T10:05:00Z",
                    "model": "gemini-4-carbon-high",
                    "input_tokens": 9_000,
                    "output_tokens": 700,
                }) + "\n")
            st_now = ce08_path.stat()
            os.utime(ce08_path, ns=(st_now.st_atime_ns, st_now.st_mtime_ns + 2_000_000_000))
            py_mod, sw_mod, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_mod, sw_mod, include_sessions=True, label="t5_mtime_invalidation")
            self.assertGreaterEqual(sw_mod["diagnostics"]["cache_miss_files"], 1)
            self.assertEqual(sw_mod["totals_by_model"]["carbon"]["input_tokens"], 13_000)

            # 5) SQLite .db-wal modification invalidation (keep WAL uncheckpointed via live reader conn)
            conv_dir = gemini / "antigravity-cli" / "conversations"
            conv_dir.mkdir(parents=True, exist_ok=True)
            db_path = conv_dir / "conv-ce08.db"
            wconn = sqlite3.connect(str(db_path))
            wconn.execute("PRAGMA journal_mode=WAL")
            wconn.execute("PRAGMA wal_autocheckpoint=0")
            wconn.execute("CREATE TABLE gen_metadata (idx INT PRIMARY KEY, data BLOB, size INT)")
            b1 = _build_gen_metadata_blob(inp=4_000, out=1_000, cache_write=2_200, model_str=b"gemini-4-carbon-high", f2_steps=[2])
            wconn.execute("INSERT INTO gen_metadata VALUES (?, ?, ?)", (0, b1, len(b1)))
            wconn.commit()
            # Hold a read transaction so SQLite keeps WAL intact on disk
            rconn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
            try:
                rconn.execute("BEGIN")
                rconn.execute("SELECT count(*) FROM gen_metadata").fetchall()
                wconn.close()

                # Cache with initial WAL state
                py_wal1, sw_wal1, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
                self.assertOracleEquivalent(py_wal1, sw_wal1, include_sessions=True, label="t5_wal_v1")
                self.assertEqual(sw_wal1["totals_by_model"]["carbon"]["cache_write"], 2_200)

                # Mutate DB in WAL without checkpointing (updates .db-wal while .db stays unchanged)
                db_st_before = db_path.stat()
                wconn2 = sqlite3.connect(str(db_path))
                wconn2.execute("PRAGMA wal_autocheckpoint=0")
                b2 = _build_gen_metadata_blob(inp=9_000, out=700, cache_write=7_500, model_str=b"gemini-4-carbon-high", f2_steps=[3])
                wconn2.execute("INSERT INTO gen_metadata VALUES (?, ?, ?)", (1, b2, len(b2)))
                wconn2.commit()
                wconn2.close()
                # Preserve base .db mtime to prove WAL signature alone triggers invalidation
                os.utime(db_path, ns=(db_st_before.st_atime_ns, db_st_before.st_mtime_ns))
                wal_path = Path(str(db_path) + "-wal")
                if wal_path.exists():
                    wst = wal_path.stat()
                    os.utime(wal_path, ns=(wst.st_atime_ns, wst.st_mtime_ns + 2_000_000_000))

                py_wal2, sw_wal2, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
                self.assertOracleEquivalent(py_wal2, sw_wal2, include_sessions=True, label="t5_wal_invalidation")
                self.assertGreaterEqual(sw_wal2["diagnostics"]["cache_miss_files"], 1)
                self.assertEqual(sw_wal2["totals_by_model"]["carbon"]["cache_write"], 9_700)
            finally:
                rconn.close()

            # 5b) Atomic inode-changing rewrite (tmp -> os.replace) + >32KB gen_metadata streaming BLOB parity
            old_ino = temp_conv_path.stat().st_ino
            tmp_replace = temp_conv_path.parent / "transcript.jsonl.tmp_atomic"
            tmp_replace.write_text(
                temp_conv_path.read_text(encoding="utf-8")
                + json.dumps({
                    "step_index": 3,
                    "type": "PLANNER_RESPONSE",
                    "status": "DONE",
                    "created_at": "2026-01-15T11:08:00Z",
                    "model": "gemini-4-neon-high",
                    "input_tokens": 2_500,
                    "output_tokens": 300,
                }) + "\n",
                encoding="utf-8",
            )
            os.replace(tmp_replace, temp_conv_path)
            self.assertNotEqual(temp_conv_path.stat().st_ino, old_ino)

            # Also insert a >32 KB (96 KB) gen_metadata row to exercise incremental sqlite3_blob_open streaming
            beta_db_path = conv_dir / "conv-beta.db"
            bconn = sqlite3.connect(str(beta_db_path))
            bconn.execute("CREATE TABLE gen_metadata (idx INT PRIMARY KEY, data BLOB, size INT)")
            inner_big = (
                _encode_len_field(1, b"X" * 98_304)
                + _encode_len_field(4, _encode_varint_field(2, 2_500) + _encode_varint_field(3, 300) + _encode_varint_field(4, 4_100))
                + _encode_len_field(19, b"gemini-4-neon-high")
            )
            big_blob = _encode_len_field(2, _encode_varint(3)) + _encode_len_field(1, inner_big)
            bconn.execute("INSERT INTO gen_metadata VALUES (?, ?, ?)", (0, big_blob, len(big_blob)))
            bconn.commit()
            bconn.close()

            py_rep1, sw_rep1, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_rep1, sw_rep1, include_sessions=True, label="t5_atomic_replace_scan1")
            self.assertEqual(sw_rep1["diagnostics"]["cache_pruned_files"], py_rep1["diagnostics"]["cache_pruned_files"])
            self.assertEqual(sw_rep1["diagnostics"]["cache_pruned_files"], 0)
            self.assertEqual(sw_rep1["totals_by_model"]["neon"]["cache_write"], 4_100)

            # Second warm scan with no FS changes MUST be a 100% cache hit (0 misses, 0 pruned)!
            py_rep2, sw_rep2, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_rep2, sw_rep2, include_sessions=True, label="t5_atomic_replace_scan2")
            self.assertEqual(sw_rep2["diagnostics"]["cache_miss_files"], 0)
            self.assertEqual(sw_rep2["diagnostics"]["cache_pruned_files"], 0)
            self.assertGreaterEqual(sw_rep2["diagnostics"]["cache_hit_files"], 2)

            # 6) --project filter parity (case-insensitive)
            proj_args = [
                "--json",
                "--offline",
                "--data-dir",
                str(gemini),
                "--range",
                "2026-01-01:2026-01-31",
                "--project",
                "repoalpha",
            ]
            py_proj, sw_proj, _ = self._run_both(proj_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_proj, sw_proj, include_sessions=True, label="t5_project_filter")
            self.assertEqual([s["session_id"] for s in sw_proj["sessions"]], ["conv-ce08"])

            # 7) --time-year 2026 parity
            yr_args = ["--time-year", "2026", "--data-dir", str(gemini)]
            py_yr, sw_yr, _ = self._run_both(yr_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertEqual(sw_yr["script_version"], py_yr["script_version"])
            self.assertEqual(sw_yr["year"], 2026)
            self.assertEqual(sw_yr["gap_minutes"], py_yr["gap_minutes"])
            self.assertEqual(sw_yr["days"], py_yr["days"])
            self.assertEqual(len(sw_yr["days"]), 365)
            self.assertEqual(sw_yr["days"]["2026-01-15"], 780)  # 300s (conv-ce08) + 480s (conv-beta 11:00..11:08)

            # 8) Deleted file pruning from scan-cache-v3.bin
            temp_conv_path.unlink()
            py_del, sw_del, _ = self._run_both(jan_warm_args, py_cache=py_cache, native_cache=sw_cache, tz="UTC")
            self.assertOracleEquivalent(py_del, sw_del, include_sessions=True, label="t5_deleted_pruning")
            self.assertGreaterEqual(sw_del["diagnostics"]["cache_pruned_files"], 1)

    # ------------------------------------------------------------------
    # Test 6: Real Local ~/.gemini Corpus Parity & Warm Latency Gate
    # ------------------------------------------------------------------
    def test_06_real_local_corpus_parity_and_warm_latency(self) -> None:
        self._require_native_implemented()
        if not _local_corpus_has_transcripts():
            self.skipTest("No local ~/.gemini corpus on this machine")

        # Use a 14-day window ending yesterday to avoid live-session append races on today's transcripts.
        today = date.today()
        end_day = today - timedelta(days=1)
        start_day = end_day - timedelta(days=13)
        range_spec = f"{start_day.isoformat()}:{end_day.isoformat()}"

        with tempfile.TemporaryDirectory(prefix="agy_oracle_t6_local_") as td:
            root = Path(td)
            py_cache = root / "py_cache"
            sw_cache = root / "sw_cache"

            # 1) 14-day historical range parity (--no-sessions, --offline)
            range_args = ["--json", "--no-sessions", "--offline", "--range", range_spec]
            py_out, sw_out, _ = self._run_both(range_args, py_cache=py_cache, native_cache=sw_cache)
            self.assertOracleEquivalent(
                py_out,
                sw_out,
                include_sessions=False,
                check_diagnostics=True,
                check_file_global_diagnostics=False,
                label=f"t6_local_{range_spec}",
            )

            # 2) Full-year active time parity (--time-year)
            yr_args = ["--time-year", str(today.year)]
            py_yr, sw_yr, _ = self._run_both(yr_args, py_cache=py_cache, native_cache=sw_cache)
            self.assertEqual(sw_yr["script_version"], py_yr["script_version"])
            self.assertEqual(sw_yr["year"], py_yr["year"])
            self.assertEqual(sw_yr["gap_minutes"], py_yr["gap_minutes"])
            # Compare every day strictly before today (today can tick during live runs)
            today_key = today.isoformat()
            for dk, py_sec in py_yr["days"].items():
                if dk < today_key:
                    self.assertEqual(
                        sw_yr["days"].get(dk),
                        py_sec,
                        msg=f"t6_local_year[{dk}]: swift={sw_yr['days'].get(dk)} != oracle={py_sec}",
                    )

            # 3) Warm CLI latency (< 20 ms median after priming & AMFI warmup)
            sw_warm_args = [*range_args, "--cache-dir", str(sw_cache)]
            # Warmup run to ensure dyld/AMFI & cache file are hot
            self._run_native(sw_warm_args)
            cli_times: List[float] = []
            for _ in range(5):
                warm_payload, ms = self._run_native(sw_warm_args)
                self.assertEqual(warm_payload["diagnostics"]["cache_miss_files"], 0)
                cli_times.append(ms)
            cli_times.sort()
            cli_median_ms = cli_times[len(cli_times) // 2]
            self.assertLess(
                cli_median_ms,
                20.0,
                msg=f"Warm CLI scan median latency {cli_median_ms:.2f} ms exceeded 20 ms budget (runs={cli_times})",
            )

            # 4) Warm in-process latency (< 2 ms median via --bench-inproc)
            bench_proc = subprocess.run(
                [str(self.native_bin), "--bench-inproc", "7", *sw_warm_args],
                capture_output=True,
                text=True,
                check=True,
            )
            bench = json.loads(bench_proc.stdout)
            inproc_median_ms = float(bench["median_ms"])
            self.assertLess(
                inproc_median_ms,
                2.0,
                msg=f"Warm in-process scan median latency {inproc_median_ms:.3f} ms exceeded 2 ms budget ({bench})",
            )


if __name__ == "__main__":
    unittest.main()
