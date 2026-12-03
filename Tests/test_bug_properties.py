#!/usr/bin/env python3
"""Property-based regression test suite for every historical Python & cross-language bug
in AGYMonitor (v1.0.0 dfe6038 -> v2.0.4 5d4b208).

Uses a deterministic seeded PRNG, rich randomized & adversarial generators, automatic
minimal-counterexample shrinking, and >= 200 trials per fast property (Python 3.9+ stdlib).
See docs/BUG_PROPERTY_CATALOG.md for the full commit -> root-cause -> property matrix.
"""
from __future__ import annotations

from datetime import datetime, timedelta, timezone
import importlib.util
import json
import math
from pathlib import Path
import random
import re
import sqlite3
import subprocess
import sys
import tempfile
from typing import Any, Callable, Dict, Iterable, List, Optional, Sequence, Tuple, TypeVar
import unittest
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
SCRIPT_PATH = REPO_ROOT / "Tests" / "Fixtures" / "reference_scanner.py"
MODEL_CLASS_SWIFT = REPO_ROOT / "Sources" / "Core_ModelClass.swift"

T = TypeVar("T")


def _load_analyze_usage() -> Any:
    spec = importlib.util.spec_from_file_location("analyze_usage_bug_props", str(SCRIPT_PATH))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


au = _load_analyze_usage()


# ---------------------------------------------------------------------------
# Deterministic Property-Based Testing Harness with Automatic Shrinking
# ---------------------------------------------------------------------------

def shrink_int(v: int) -> List[int]:
    if v == 0:
        return []
    out = [0]
    cur = v // 2 if v > 0 else -((-v) // 2)
    while cur != 0 and cur != v:
        out.append(cur)
        cur = cur // 2 if cur > 0 else -((-cur) // 2)
    step = v - 1 if v > 0 else v + 1
    if step != 0 and step not in out:
        out.append(step)
    return out


def shrink_str(s: str) -> List[str]:
    if not s:
        return []
    out = [""]
    if len(s) > 1:
        mid = len(s) // 2
        out.append(s[:mid])
        out.append(s[mid:])
        for i in range(min(len(s), 16)):
            out.append(s[:i] + s[i + 1 :])
    return out


def shrink_list(items: List[T], elem_shrink: Optional[Callable[[T], List[T]]] = None) -> List[List[T]]:
    if not items:
        return []
    out: List[List[T]] = [[]]
    if len(items) > 1:
        mid = len(items) // 2
        out.append(items[:mid])
        out.append(items[mid:])
        for i in range(min(len(items), 16)):
            out.append(items[:i] + items[i + 1 :])
    if elem_shrink is not None:
        for i in range(min(len(items), 8)):
            for cand in elem_shrink(items[i])[:4]:
                copy = list(items)
                copy[i] = cand
                out.append(copy)
    return out


def shrink_bytes(b: bytes) -> List[bytes]:
    if not b:
        return []
    out = [b""]
    if len(b) > 1:
        mid = len(b) // 2
        out.append(b[:mid])
        out.append(b[mid:])
        for i in range(min(len(b), 16)):
            out.append(b[:i] + b[i + 1 :])
    return out


def for_all(
    test_case: unittest.TestCase,
    name: str,
    seed: int,
    gen: Callable[[random.Random], T],
    prop: Callable[[T], Optional[str]],
    trials: int = 250,
    shrink: Optional[Callable[[T], Iterable[T]]] = None,
    max_shrink_steps: int = 300,
) -> None:
    """Run `trials` deterministic randomized inputs and automatically shrink any failure."""
    rng = random.Random(seed)
    for trial in range(trials):
        inp = gen(rng)
        reason = prop(inp)
        if reason is not None:
            minimal = inp
            min_reason = reason
            steps = 0
            if shrink is not None:
                improved = True
                while improved and steps < max_shrink_steps:
                    improved = False
                    for cand in shrink(minimal):
                        steps += 1
                        if steps > max_shrink_steps:
                            break
                        cand_reason = prop(cand)
                        if cand_reason is not None:
                            minimal = cand
                            min_reason = cand_reason
                            improved = True
                            break
            test_case.fail(
                f"Property FAILED: {name}\n"
                f"  seed: 0x{seed:x}\n"
                f"  trial: {trial}/{trials}\n"
                f"  shrink_steps: {steps}\n"
                f"  reason: {min_reason}\n"
                f"  minimal_counterexample: {minimal!r:.500}"
            )


# ---------------------------------------------------------------------------
# Protobuf & Transcript Helpers for Randomized Generators
# ---------------------------------------------------------------------------

def _encode_varint(val: int) -> bytes:
    out = bytearray()
    v = max(0, val)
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
    cache_write: int,
    model_str: bytes,
    f2_steps: Optional[List[int]] = None,
    packed_f2: bool = True,
    use_f21_label: bool = False,
) -> bytes:
    usage_stats = _encode_varint_field(4, cache_write)
    model_fnum = 21 if use_f21_label else 19
    chat_meta = _encode_len_field(4, usage_stats) + _encode_len_field(model_fnum, model_str)
    out = _encode_len_field(1, chat_meta)
    if f2_steps:
        if packed_f2:
            packed = b"".join(_encode_varint(s) for s in f2_steps)
            out += _encode_len_field(2, packed)
        else:
            for s in f2_steps:
                out += _encode_varint_field(2, s)
    return out


def _write_transcript(gemini_root: Path, surface: str, conv_id: str, lines: Sequence[Any]) -> Path:
    tpath = gemini_root / surface / "brain" / conv_id / ".system_generated" / "logs" / "transcript.jsonl"
    tpath.parent.mkdir(parents=True, exist_ok=True)
    with open(tpath, "w", encoding="utf-8") as f:
        for item in lines:
            if isinstance(item, str):
                f.write(item + "\n")
            else:
                f.write(json.dumps(item) + "\n")
    return tpath


_MODEL_CORES = [
    "gemini-4-carbon",
    "gemini-4-argon",
    "gemini-4-neon",
    "gemini-4-hydrogen",
    "gemini-3.8-flash",
    "gemini-2.5-flash-lite",
    "gemini-2.5-pro",
    "gemini-1.5-ultra",
    "gemini-pro-orchestrator",
    "gemini-pro-orchestrator-argon",
    "gemini-pro-orchestrator-neon",
    "gemini-flash-worker-agy",
    "claude-opus-5-5",
    "claude-sonnet-4-6",
    "claude-haiku-4-5",
    "gpt-oss-120b",
    "custom-experimental",
    "Orchestrator (Neon)",
    "Orchestrator (Argon)",
    "Gemini 4 Hydrogen (Orchestrator)",
]
_MODEL_PREFIXES = ["", "gemini/", "vertex_ai/", "anthropic/", "  "]
_MODEL_SUFFIXES = ["", "-low", "-medium", "-high", "-xhigh", "-tiered", "-tiered-xhigh", " "]


def _gen_model_string(rng: random.Random) -> str:
    if rng.random() < 0.18:
        alphabet = "abcdefghijklmnopqrstuvwxyz0123456789-_ /"
        return "".join(rng.choice(alphabet) for _ in range(rng.randint(0, 24)))
    s = rng.choice(_MODEL_PREFIXES) + rng.choice(_MODEL_CORES) + rng.choice(_MODEL_SUFFIXES)
    if rng.random() < 0.3:
        s = s.upper()
    return s


def _reference_swift_classify(raw: str) -> str:
    """Exact mirror of Sources/Core_ModelClass.swift ModelClass.classify(_:)."""
    m = raw.strip().lower()
    if not m:
        return "other"
    if "hydrogen" in m or "flash-worker-agy" in m:
        return "hydrogen"
    if "argon" in m:
        return "argon"
    if "neon" in m:
        return "neon"
    if "carbon" in m or "orchestrator" in m or ("gemini" in m and "pro" in m) or "ultra" in m:
        return "carbon"
    if "flash" in m or "lite" in m:
        return "flash"
    if "claude" in m or "opus" in m or "sonnet" in m or "haiku" in m:
        return "claude"
    return "other"


# ---------------------------------------------------------------------------
# Property-Based Test Suites for Every Historical Python Bug
# ---------------------------------------------------------------------------

class TestHistoricalBugPropertiesPython(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.cache_dir = self.root / "cache"
        au.set_cache_dir(self.cache_dir)
        au.load_pricing(offline=True)
        au._GAP_MINUTES = 10

    def tearDown(self) -> None:
        au.set_cache_dir(au.DEFAULT_CACHE_DIR)
        au._GAP_MINUTES = au.DEFAULT_GAP_MINUTES
        self.tmp.cleanup()

    # BUG-013 & BUG-017 (v1.0.3 & v1.0.4): Classification precedence & Swift lockstep
    def test_prop_bug013_bug017_model_classification_precedence_and_swift_parity(self) -> None:
        # First confirm Swift enum order matches Python MODEL_CLASSES
        swift_src = MODEL_CLASS_SWIFT.read_text(encoding="utf-8")
        enum_body = swift_src.split("public enum ModelClass:", 1)[1].split("public var displayName", 1)[0]
        swift_cases = tuple(re.findall(r'case\s+\w+\s*=\s*"([a-z]+)"', enum_body))
        self.assertEqual(swift_cases, au.MODEL_CLASSES)

        def prop(raw: str) -> Optional[str]:
            actual = au.classify_model(raw)
            expected = _reference_swift_classify(raw)
            if actual != expected:
                return f"classify_model({raw!r}) = {actual!r}, Swift spec expects {expected!r}"
            if actual not in au.MODEL_CLASSES:
                return f"Returned unknown class {actual!r}"
            # Case & whitespace invariance
            if au.classify_model(f"  {raw.upper()}  ") != actual:
                return f"Not case/whitespace invariant for {raw!r}"
            return None

        for_all(
            self,
            "BUG-013/017 model classification precedence & Swift parity",
            seed=0xB0171001,
            gen=_gen_model_string,
            prop=prop,
            trials=500,
            shrink=shrink_str,
        )

    # BUG-015 (v1.0.3 & v1.0.4): Standard list price floor, modifier suffix stripping & cost invariants
    def test_prop_bug015_standard_list_price_floors_and_cost_monotonicity(self) -> None:
        floor_targets = [
            ("gemini-4-carbon", "gemini-4-carbon"),
            ("gemini-pro-orchestrator", "gemini-4-carbon"),
            ("gemini-4-argon", "gemini-4-argon"),
            ("gemini-pro-orchestrator-argon", "gemini-4-argon"),
            ("gemini-4-neon", "gemini-4-neon"),
            ("gemini-pro-orchestrator-neon", "gemini-4-neon"),
            ("gemini-4-hydrogen", "gemini-4-hydrogen"),
            ("gemini-flash-worker-agy", "gemini-4-hydrogen"),
            ("gemini-3.8-flash", "gemini-3.8-flash"),
        ]

        def gen(rng: random.Random) -> Tuple[str, str, str, float, int, int, int, int]:
            alias, canonical = rng.choice(floor_targets)
            # Stack 0..2 modifier suffixes (e.g. -tiered-xhigh)
            mods = "".join(rng.choice(["-tiered", "-xhigh", "-high", "-medium", "-low", "-minimal"]) for _ in range(rng.randint(0, 2)))
            promo_mult = rng.uniform(0.05, 0.95)  # Strictly below list rate
            inp = rng.randint(0, 500_000)
            out = rng.randint(0, 100_000)
            cw = rng.randint(0, 200_000)
            cr = rng.randint(0, 1_000_000)
            return (alias + mods, canonical, rng.choice(["", "gemini/", "vertex_ai/"]), promo_mult, inp, out, cw, cr)

        def prop(item: Tuple[str, str, str, float, int, int, int, int]) -> Optional[str]:
            model_name, canonical, prov, promo_mult, inp, out, cw, cr = item
            floor = au.STANDARD_LIST_PRICE_FLOORS[canonical]
            # Inject promotional LiteLLM rate strictly below the Google standard list floor
            au._LITELLM_RAW = {
                f"{prov}{canonical}": {
                    "input_cost_per_token": (floor["input"] * promo_mult) / 1e6,
                    "output_cost_per_token": (floor["output"] * promo_mult) / 1e6,
                    "cache_creation_input_token_cost": (floor["cache_write"] * promo_mult) / 1e6,
                    "cache_read_input_token_cost": (floor["cache_read"] * promo_mult) / 1e6,
                    "litellm_provider": "gemini",
                }
            }
            pricing = au.lookup_model_pricing(model_name)
            if pricing is None:
                return f"lookup_model_pricing({model_name!r}) returned None for canonical {canonical!r}"
            for k in ("input", "output", "cache_write", "cache_read"):
                if not math.isfinite(pricing[k]) or pricing[k] + 1e-12 < floor[k]:
                    return f"Promo rate bypassed standard floor for {model_name!r}[{k}]: {pricing[k]} < {floor[k]}"

            c1 = au.cost_for_message(
                {"input_tokens": inp, "output_tokens": out, "cache_write": cw, "cache_read": cr},
                model_name,
            )
            c2 = au.cost_for_message(
                {"input_tokens": inp + 1000, "output_tokens": out, "cache_write": cw, "cache_read": cr},
                model_name,
            )
            if not math.isfinite(c1) or c1 < 0.0:
                return f"Invalid cost {c1}"
            if c2 + 1e-12 < c1:
                return f"Cost not monotonic in input_tokens: {c2} < {c1}"
            return None

        try:
            for_all(self, "BUG-015 standard list floors & modifier suffixes", seed=0xB0151001, gen=gen, prop=prop, trials=250)
        finally:
            au.load_pricing(offline=True)

    # BUG-001 (v1.0.0): Sentinel timestamps & nanosecond RFC3339 parsing
    def test_prop_bug001_sentinel_and_rfc3339_nanos_parsing(self) -> None:
        def gen(rng: random.Random) -> Tuple[str, Optional[float]]:
            if rng.random() < 0.25:
                s = rng.choice(["0001-01-01T00:00:00Z", "0001-01-01T00:00:00.000000000Z", "0000-01-01T00:00:00Z", "", "   "])
                return (s, None)
            year = rng.randint(2000, 2050)
            month = rng.randint(1, 12)
            day = rng.randint(1, 28)
            hh = rng.randint(0, 23)
            mm = rng.randint(0, 59)
            ss = rng.randint(0, 59)
            frac_len = rng.randint(0, 9)
            frac_digits = "".join(str(rng.randint(0, 9)) for _ in range(frac_len))
            frac_part = f".{frac_digits}" if frac_digits else ""
            micros = int((frac_digits + "000000")[:6]) if frac_digits else 0
            offset_h = rng.choice([-8, -5, 0, 5, 8])
            tz_str = "Z" if offset_h == 0 else f"{offset_h:+03d}:00"
            iso = f"{year:04d}-{month:02d}-{day:02d}T{hh:02d}:{mm:02d}:{ss:02d}{frac_part}{tz_str}"
            expected_dt = datetime(year, month, day, hh, mm, ss, micros, tzinfo=timezone(timedelta(hours=offset_h)))
            return (iso, expected_dt.timestamp())

        def prop(item: Tuple[str, Optional[float]]) -> Optional[str]:
            raw, expected_ts = item
            parsed = au.parse_iso_ts(raw)
            if expected_ts is None:
                if raw.strip() and not au.is_sentinel_timestamp(raw):
                    return f"is_sentinel_timestamp({raw!r}) returned False"
                if parsed is not None:
                    return f"parse_iso_ts({raw!r}) returned {parsed!r} instead of None"
                return None
            if parsed is None:
                return f"parse_iso_ts({raw!r}) failed to parse valid RFC3339"
            if abs(parsed.timestamp() - expected_ts) > 1e-5:
                return f"Timestamp mismatch for {raw!r}: {parsed.timestamp()} != {expected_ts}"
            return None

        for_all(self, "BUG-001 sentinel & RFC3339 nanos parsing", seed=0xB0011001, gen=gen, prop=prop, trials=300)

    # BUG-002 & BUG-014 (v1.0.0 & v1.0.3): Protobuf totality + f2 packed/unpacked Desktop model recovery
    def test_prop_bug002_bug014_protobuf_totality_and_desktop_sqlite_model_recovery(self) -> None:
        # 1. Totality on arbitrary random/truncated bytes (never raises!)
        def gen_noise(rng: random.Random) -> bytes:
            mode = rng.randint(0, 3)
            if mode == 0:
                return bytes(rng.getrandbits(8) for _ in range(rng.randint(0, 80)))
            if mode == 1:
                return b"\xff" * rng.randint(1, 20)
            if mode == 2:
                return _encode_varint((1 << 3) | 2) + _encode_varint(999_999) + b"\x01\x02"
            return b""

        def prop_noise(blob: bytes) -> Optional[str]:
            steps, cw, model = au.decode_gen_metadata_row(blob)
            if not isinstance(steps, list) or not isinstance(cw, int) or cw < 0 or not isinstance(model, str):
                return f"Invalid return types: {(steps, cw, model)!r}"
            return None

        for_all(self, "BUG-002 protobuf decoder totality", seed=0xB0021001, gen=gen_noise, prop=prop_noise, trials=300, shrink=shrink_bytes)

        # 2. Exact f2 packed & unpacked step indices + model_id (f19) / model_label (f21) + cache_write round-trip
        def gen_valid_blob(rng: random.Random) -> Tuple[List[int], int, str, bool, bool]:
            steps = sorted(rng.sample(range(0, 120), k=rng.randint(1, 6)))
            cw = rng.randint(0, 200_000)
            model = rng.choice(["gemini-pro-orchestrator", "gemini-flash-worker-agy", "gemini-pro-orchestrator-neon", "gemini-4-argon-high", "claude-opus-5-5"])
            return (steps, cw, model, rng.random() < 0.7, rng.random() < 0.3)

        def prop_valid_blob(item: Tuple[List[int], int, str, bool, bool]) -> Optional[str]:
            steps, cw, model, packed, use_f21 = item
            blob = _build_gen_metadata_blob(cw, model.encode("utf-8"), f2_steps=steps, packed_f2=packed, use_f21_label=use_f21)
            dec_steps, dec_cw, dec_model = au.decode_gen_metadata_row(blob)
            if dec_steps != steps or dec_cw != cw or dec_model != model:
                return f"Round-trip mismatch: got {(dec_steps, dec_cw, dec_model)!r}, expected {(steps, cw, model)!r}"
            return None

        for_all(self, "BUG-014 gen_metadata f2 packed/unpacked & model recovery", seed=0xB0141001, gen=gen_valid_blob, prop=prop_valid_blob, trials=250)

        # 3. End-to-end Desktop transcript missing `"model"` recovers exact model via SQLite WAL/RO + f2 steps
        def gen_desktop_case(rng: random.Random) -> Tuple[str, int, int, int]:
            model = rng.choice(["gemini-pro-orchestrator", "gemini-flash-worker-agy", "gemini-pro-orchestrator-neon", "gemini-4-argon-medium"])
            return (model, rng.randint(100, 10000), rng.randint(50, 2000), rng.randint(100, 8000))

        def prop_desktop(item: Tuple[str, int, int, int]) -> Optional[str]:
            model, inp, out_tok, cw = item
            with tempfile.TemporaryDirectory() as td:
                gdir = Path(td) / "gemini"
                cid = "desk-prop"
                _write_transcript(
                    gdir,
                    "antigravity",
                    cid,
                    [
                        {
                            "step_index": 2,
                            "type": "PLANNER_RESPONSE",
                            "status": "DONE",
                            "created_at": "2026-11-17T07:24:08Z",
                            "input_tokens": inp,
                            "output_tokens": out_tok,
                        }
                    ],
                )
                cdir = gdir / "antigravity" / "conversations"
                cdir.mkdir(parents=True, exist_ok=True)
                db_path = cdir / f"{cid}.db"
                conn = sqlite3.connect(str(db_path))
                conn.execute("CREATE TABLE gen_metadata (idx INT PRIMARY KEY, data BLOB, size INT)")
                blob = _build_gen_metadata_blob(cw, model.encode("utf-8"), f2_steps=[1, 2, 3])
                conn.execute("INSERT INTO gen_metadata VALUES (?, ?, ?)", (0, blob, len(blob)))
                conn.commit()
                conn.close()

                local_day = datetime.fromisoformat("2026-11-17T07:24:08+00:00").astimezone().strftime("%Y-%m-%d")
                start_dt, end_dt = au.resolve_range(f"{local_day}:{local_day}")
                sessions, _ = au.scan_sessions(start_dt, end_dt, use_cache=False, data_dirs=[gdir])
                payload = au.build_json_payload(sessions, include_sessions=False)
                expected_cls = au.classify_model(model)
                if expected_cls not in payload["totals_by_model"]:
                    return f"Expected recovered class {expected_cls!r}, got {list(payload['totals_by_model'].keys())}"
                rec = payload["totals_by_model"][expected_cls]
                if rec["input_tokens"] != inp or rec["output_tokens"] != out_tok or rec["cache_write"] != cw:
                    return f"Token mismatch after SQLite recovery: {rec}"
            return None

        for_all(self, "BUG-014 end-to-end Desktop missing-model SQLite recovery", seed=0xB0141002, gen=gen_desktop_case, prop=prop_desktop, trials=40)

    # BUG-004 (v1.0.0): Cross-midnight interval splitting conservation & gap-merge permutation invariance
    def test_prop_bug004_active_time_gap_merge_and_cross_midnight_conservation(self) -> None:
        # 1. _gap_merge permutation-invariance, disjointness, and idempotency
        def gen_events(rng: random.Random) -> Tuple[List[Tuple[int, int]], int]:
            base = 1_781_500_000
            n = rng.randint(1, 25)
            gap = rng.choice([60, 300, 600, 900])
            pairs = []
            for _ in range(n):
                s = base + rng.randint(0, 7200)
                e = s + rng.randint(0, 900)
                pairs.append((s, e))
            return (pairs, gap)

        def prop_gap_merge(item: Tuple[List[Tuple[int, int]], int]) -> Optional[str]:
            pairs, gap = item
            s1 = sorted(pairs)
            s2 = sorted(list(reversed(pairs)))
            m1 = au._gap_merge(s1, gap)
            m2 = au._gap_merge(s2, gap)
            if m1 != m2:
                return f"_gap_merge depended on order: {m1} != {m2}"
            # Idempotency: merging an already-merged list is a fixed point
            if au._gap_merge(m1, gap) != m1:
                return f"_gap_merge is not idempotent: {m1}"
            # Strictly disjoint and separated by > gap
            for i, (a, b) in enumerate(m1):
                if b < a:
                    return f"Inverted interval [{a}, {b}]"
                if i > 0 and a - m1[i - 1][1] <= gap:
                    return f"Adjacent intervals not merged: {m1[i - 1]} and {m1[i]} with gap={gap}"
            return None

        for_all(self, "BUG-004 _gap_merge disjointness, idempotency & order invariance", seed=0xB0041001, gen=gen_events, prop=prop_gap_merge, trials=300)

        # 1b. _dominant_model breaks ties strictly by MODEL_CLASSES tier order
        def gen_counts(rng: random.Random) -> Dict[str, int]:
            chosen = rng.sample(list(au.MODEL_CLASSES), k=rng.randint(1, len(au.MODEL_CLASSES)))
            return {c: rng.randint(1, 4) for c in chosen}

        def prop_dominant(counts: Dict[str, int]) -> Optional[str]:
            got = au._dominant_model(counts)
            max_cnt = max(counts.values())
            expected = next(c for c in au.MODEL_CLASSES if counts.get(c) == max_cnt)
            if got != expected:
                return f"_dominant_model({counts!r}) = {got!r}, expected {expected!r}"
            return None

        for_all(self, "BUG-004 _dominant_model tier tie-breaking", seed=0xB0041003, gen=gen_counts, prop=prop_dominant, trials=250)

        # 2. _split_interval_by_local_day duration conservation across 1..4 midnights (including DST dates)
        def gen_span(rng: random.Random) -> Tuple[int, int]:
            # Pick dates across entire year (including March/Nov DST transitions)
            day_offset = rng.randint(0, 360)
            base_dt = datetime(2026, 1, 1, 0, 0, 0) + timedelta(days=day_offset)
            start_epoch = int(base_dt.astimezone().timestamp()) + rng.randint(0, 86399)
            dur = rng.randint(1, 3 * 86400)
            return (start_epoch, start_epoch + dur)

        def prop_split(item: Tuple[int, int]) -> Optional[str]:
            a, b = item
            dt_a = datetime.fromtimestamp(a, tz=timezone.utc)
            dt_b = datetime.fromtimestamp(b, tz=timezone.utc)
            pieces = au._split_interval_by_local_day(dt_a, dt_b)
            if not pieces:
                return f"Empty pieces for non-empty interval [{a}, {b}]"
            total_piece_dur = 0
            for day_key, s, e in pieces:
                if not (0 <= s <= e <= 86400):
                    return f"Piece out of [0, 86400]: {(day_key, s, e)}"
                total_piece_dur += (e - s)
            off_a = dt_a.astimezone().utcoffset()
            off_b = dt_b.astimezone().utcoffset()
            if off_a == off_b and total_piece_dur != (b - a):
                return f"Duration not conserved across midnight: pieces={total_piece_dur} != expected={b - a}"
            return None

        for_all(self, "BUG-004 cross-midnight interval conservation", seed=0xB0041002, gen=gen_span, prop=prop_split, trials=300)

    # BUG-003 & BUG-009 (v1.0.0): Dedup idempotency, chunks skip, input_tokens non-subtraction & cache cold/warm equivalence
    def test_prop_bug003_bug009_dedup_idempotency_and_cache_equivalence(self) -> None:
        def gen_steps(rng: random.Random) -> List[Tuple[int, str, int, int, int]]:
            n = rng.randint(1, 5)
            out = []
            for idx in range(1, n + 1):
                model = rng.choice(["gemini-4-carbon-high", "gemini-4-neon-high", "gemini-flash-worker-agy", "claude-opus-5-5"])
                inp = rng.randint(100, 20_000)
                cr = rng.randint(0, 40_000)
                out_t = rng.randint(50, 5_000)
                out.append((idx, model, inp, cr, out_t))
            return out

        def prop_dedup_and_cache(steps: List[Tuple[int, str, int, int, int]]) -> Optional[str]:
            with tempfile.TemporaryDirectory() as td:
                root = Path(td)
                gdir = root / "gemini"
                cdir = root / "cache"
                au.set_cache_dir(cdir)

                lines: List[Dict[str, Any]] = []
                for idx, model, inp, cr, out_t in steps:
                    # Emit partial RUNNING line + DONE line + exact duplicate DONE line
                    lines.append({
                        "step_index": idx,
                        "type": "PLANNER_RESPONSE",
                        "status": "RUNNING",
                        "created_at": f"2026-11-16T04:0{idx}:00Z",
                        "model": model,
                        "input_tokens": inp,
                        "cache_read_tokens": cr,
                        "output_tokens": max(1, out_t // 4),
                    })
                    done_rec = {
                        "step_index": idx,
                        "type": "PLANNER_RESPONSE",
                        "status": "DONE",
                        "created_at": f"2026-11-16T04:0{idx}:10Z",
                        "model": model,
                        "input_tokens": inp,
                        "cache_read_tokens": cr,
                        "output_tokens": out_t,
                    }
                    lines.append(done_rec)
                    lines.append(dict(done_rec))  # Exact duplicate

                _write_transcript(gdir, "antigravity-cli", "conv-dup", lines)
                # Mirror same conversation on desktop surface
                _write_transcript(gdir, "antigravity", "conv-dup", lines[: len(lines) // 2 + 1])
                # Write chunk + transcript_full that MUST NOT be counted
                chunks_dir = gdir / "antigravity-cli" / "brain" / "conv-dup" / ".system_generated" / "logs" / "chunks"
                chunks_dir.mkdir(parents=True, exist_ok=True)
                (chunks_dir / "chunk_000.jsonl").write_text(
                    json.dumps({"step_index": 999, "type": "PLANNER_RESPONSE", "created_at": "2026-11-16T04:10:00Z", "model": "gemini-4-carbon-high", "input_tokens": 999999, "output_tokens": 999999}) + "\n",
                    encoding="utf-8",
                )

                local_day = datetime.fromisoformat("2026-11-16T04:01:00+00:00").astimezone().strftime("%Y-%m-%d")
                start_dt, end_dt = au.resolve_range(f"{local_day}:{local_day}")

                s_cold, td_cold = au.scan_sessions(start_dt, end_dt, use_cache=True, data_dirs=[gdir])
                p_cold = au.build_json_payload(s_cold, include_sessions=False, time_days=td_cold)

                s_warm, td_warm = au.scan_sessions(start_dt, end_dt, use_cache=True, data_dirs=[gdir])
                p_warm = au.build_json_payload(s_warm, include_sessions=False, time_days=td_warm)

                s_nc, td_nc = au.scan_sessions(start_dt, end_dt, use_cache=False, data_dirs=[gdir])
                p_nc = au.build_json_payload(s_nc, include_sessions=False, time_days=td_nc)

                for k in ("grand_total_cost", "totals_by_model", "daily_breakdown", "time"):
                    if p_cold[k] != p_warm[k] or p_warm[k] != p_nc[k]:
                        return f"Cache equivalence broken on {k}"

                # Exact token conservation (no double count, no subtraction of cache_read from input_tokens!)
                expected_inp = sum(x[2] for x in steps)
                expected_cr = sum(x[3] for x in steps)
                expected_out = sum(x[4] for x in steps)
                got_inp = sum(v["input_tokens"] for v in p_nc["totals_by_model"].values())
                got_cr = sum(v["cache_read"] for v in p_nc["totals_by_model"].values())
                got_out = sum(v["output_tokens"] for v in p_nc["totals_by_model"].values())
                if (got_inp, got_cr, got_out) != (expected_inp, expected_cr, expected_out):
                    return f"Token conservation violated: got {(got_inp, got_cr, got_out)}, expected {(expected_inp, expected_cr, expected_out)}"
            return None

        try:
            for_all(self, "BUG-003/009 dedup idempotency & cache equivalence", seed=0xB0031001, gen=gen_steps, prop=prop_dedup_and_cache, trials=35)
        finally:
            au.set_cache_dir(self.cache_dir)

    # BUG-032 (v1.5.1): Selective malformed cache entry drop & scoped --data-dir pruning
    def test_prop_bug032_scan_cache_selective_drop_and_scoped_pruning(self) -> None:
        def gen(rng: random.Random) -> Tuple[int, int]:
            return (rng.randint(1, 5), rng.randint(1, 5))

        def prop(item: Tuple[int, int]) -> Optional[str]:
            n_valid, n_corrupt = item
            with tempfile.TemporaryDirectory() as td:
                root = Path(td)
                gdir = root / "gemini"
                cdir = root / "cache"
                au.set_cache_dir(cdir)
                _write_transcript(
                    gdir,
                    "antigravity-cli",
                    "seed-conv",
                    [{"step_index": 1, "type": "PLANNER_RESPONSE", "created_at": "2026-11-16T05:00:00Z", "model": "gemini-4-carbon-high", "input_tokens": 500, "output_tokens": 100}],
                )
                start_dt, end_dt = au.resolve_range("2026-11-01:2026-11-30")
                au.scan_sessions(start_dt, end_dt, use_cache=True, data_dirs=[gdir])

                raw_cache = json.loads(au.SCAN_CACHE_PATH.read_text(encoding="utf-8"))
                sample_valid = next(iter(raw_cache["files"].values()))
                foreign_keys = []
                for i in range(n_valid):
                    fk = f"/Users/foreign_{i}/.gemini/antigravity-cli/brain/c{i}/.system_generated/logs/transcript.jsonl"
                    raw_cache["files"][fk] = dict(sample_valid)
                    foreign_keys.append(fk)
                corrupt_keys = []
                for j in range(n_corrupt):
                    ck = f"/tmp/corrupt_{j}.jsonl"
                    raw_cache["files"][ck] = {"mtime_ns": "not-an-int"}
                    corrupt_keys.append(ck)
                au.SCAN_CACHE_PATH.write_text(json.dumps(raw_cache), encoding="utf-8")

                loaded = au._load_scan_cache()
                for fk in foreign_keys:
                    if fk not in loaded:
                        return f"Malformed entry caused valid foreign entry {fk} to be dropped!"
                for ck in corrupt_keys:
                    if ck in loaded:
                        return f"Malformed entry {ck} survived _load_scan_cache!"

                # Scoped --data-dir scan must preserve all foreign root entries
                au.scan_sessions(start_dt, end_dt, use_cache=True, data_dirs=[gdir])
                after = au._load_scan_cache()
                for fk in foreign_keys:
                    if fk not in after:
                        return f"Scoped --data-dir scan wiped foreign root cache entry {fk}!"
            return None

        try:
            for_all(self, "BUG-032 selective cache drop & scoped pruning", seed=0xB0321001, gen=gen, prop=prop, trials=30)
        finally:
            au.set_cache_dir(self.cache_dir)

    # BUG-044 (v2.0.0): NaN/Inf/bool guards, strict JSON output, --time-year bounds & corrupt pricing cache backoff
    def test_prop_bug044_nan_inf_guards_strict_json_and_year_bounds(self) -> None:
        # 1. _is_num, _nonneg_int, _extract_litellm_entry, _sanitize_json_value on adversarial values
        def gen_adv(rng: random.Random) -> Any:
            return rng.choice([
                float("nan"), float("inf"), float("-inf"),
                True, False, None, "nan", "Infinity", "",
                -1, -10**9, 0, 1, 1.5, 1e308, -1e308,
                {"nested": [float("nan"), float("inf"), -float("inf"), 42.0]},
            ])

        def prop_adv(val: Any) -> Optional[str]:
            sanitized = au._sanitize_json_value({"v": val})
            try:
                json.dumps(sanitized, allow_nan=False)
            except (ValueError, TypeError) as exc:
                return f"_sanitize_json_value left non-strict JSON for {val!r}: {exc}"

            if isinstance(val, bool) or (isinstance(val, float) and not math.isfinite(val)):
                if au._is_num(val):
                    return f"_is_num accepted {val!r}"
                if au._nonneg_int(val) != 0:
                    return f"_nonneg_int({val!r}) != 0"
                # Must reject non-finite/bool input/output cost in LiteLLM entries
                if au._extract_litellm_entry({"input_cost_per_token": val, "output_cost_per_token": 1e-6}) is not None:
                    return f"_extract_litellm_entry accepted bad input_cost {val!r}"
            elif isinstance(val, (int, float)) and not isinstance(val, bool):
                iv = au._nonneg_int(val)
                if iv < 0:
                    return f"_nonneg_int returned negative {iv}"
            return None

        for_all(self, "BUG-044 NaN/Inf/bool guards & strict JSON", seed=0xB0441001, gen=gen_adv, prop=prop_adv, trials=250)

        # 2. Out-of-bounds --time-year values (<1970 or >9998, esp. 9999) exit cleanly with code 2 (zero traceback)
        for bad_year in (-1, 0, 1969, 9999, 10000):
            proc = subprocess.run(
                [sys.executable, str(SCRIPT_PATH), "--time-year", str(bad_year), "--data-dir", str(self.root), "--cache-dir", str(self.cache_dir)],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 2, msg=f"--time-year {bad_year} did not exit 2")
            self.assertNotIn("Traceback", proc.stderr)

        # 3. Corrupt pricing cache strings are deleted and `.backoff` prevents repeated offline network stalls
        corrupt_payloads = ["{broken", "[1,2,3]", "null", "123", '"str"', "\x00\xff"]
        cache_file = self.cache_dir / "litellm_pricing.json"
        backoff_file = self.cache_dir / "litellm_pricing.json.backoff"
        self.cache_dir.mkdir(parents=True, exist_ok=True)
        for payload in corrupt_payloads:
            backoff_file.unlink(missing_ok=True)
            cache_file.write_text(payload, encoding="utf-8")
            with mock.patch.object(au.urllib.request, "urlopen", side_effect=OSError("offline")) as m_open:
                au.load_pricing(offline=False)
                self.assertEqual(m_open.call_count, 1)
                self.assertFalse(cache_file.exists())
                self.assertTrue(backoff_file.exists())
                au.load_pricing(offline=False)
                self.assertEqual(m_open.call_count, 1)

        # 4. Adversarial transcript JSONL fuzzing: literal NaN/Infinity/bool/negative/sentinel/corrupt lines
        #    MUST NEVER raise or emit non-strict JSON (`allow_nan=False`).
        def gen_adv_lines(rng: random.Random) -> List[str]:
            pool = [
                '{"step_index": 1, "type": "PLANNER_RESPONSE", "created_at": "2026-11-16T03:00:00Z", "model": "gemini-4-carbon-high", "input_tokens": NaN, "output_tokens": Infinity, "cache_read_tokens": -Infinity}',
                '{"step_index": true, "type": "PLANNER_RESPONSE", "created_at": "2026-11-16T03:00:05Z", "model": "gemini-4-neon-high", "input_tokens": -500, "output_tokens": true}',
                '{"step_index": 2, "type": "PLANNER_RESPONSE", "created_at": "0001-01-01T00:00:00Z", "model": "gemini-4-argon-high", "input_tokens": 99999, "output_tokens": 99999}',
                '{"step_index": 3, "type": "PLANNER_RESPONSE", "created_at": "2026-11-16T03:01:00Z", "model": "<unknown>", "input_tokens": 1200, "output_tokens": 300}',
                '{"step_index": 4, "type": "PLANNER_RESPONSE", "created_at": "2026-11-16T03:02:00Z", "model": "gemini-4-carbon-high", "input_tokens": 2000, "output_tokens": 400, "cache_read_tokens": 1000}',
                "not valid json {{{",
                "[]",
                "12345",
                "",
            ]
            return [rng.choice(pool) for _ in range(rng.randint(1, 10))]

        def prop_adv_transcript(lines: List[str]) -> Optional[str]:
            with tempfile.TemporaryDirectory() as td:
                gdir = Path(td) / "gemini"
                _write_transcript(gdir, "antigravity-cli", "adv-jsonl", lines)
                local_day = datetime.fromisoformat("2026-11-16T03:00:00+00:00").astimezone().strftime("%Y-%m-%d")
                start_dt, end_dt = au.resolve_range(f"{local_day}:{local_day}")
                sessions, time_days = au.scan_sessions(start_dt, end_dt, use_cache=False, data_dirs=[gdir])
                payload = au.build_json_payload(sessions, include_sessions=True, time_days=time_days)
                try:
                    json.dumps(payload, allow_nan=False)
                except ValueError as exc:
                    return f"Emitted non-strict JSON on adversarial transcript: {exc}"
                if payload["grand_total_cost"] < 0:
                    return f"Negative grand_total_cost: {payload['grand_total_cost']}"
                for mcls, stats in payload["totals_by_model"].items():
                    for fld in ("input_tokens", "output_tokens", "cache_read", "cache_write", "cost"):
                        if stats[fld] < 0:
                            return f"Negative {mcls}.{fld}: {stats[fld]}"
            return None

        for_all(self, "BUG-044 adversarial JSONL parse_file strict JSON", seed=0xB0441002, gen=gen_adv_lines, prop=prop_adv_transcript, trials=40)

        # 5. LIVE-BUG-003 (caught on v2.0.4, now fixed):
        #    resolve_range("9999-12-31") / ("2026-01-01:9999-12-31") must cleanly exit(2)
        #    rather than crashing with OverflowError on `end + timedelta(days=1)`.
        for extreme_spec in ("9999-12-31", "2026-01-01:9999-12-31"):
            with self.assertRaises(SystemExit) as cm:
                au.resolve_range(extreme_spec)
            self.assertEqual(cm.exception.code, 2, msg=f"Expected clean exit(2) for {extreme_spec!r}, got {cm.exception.code}")

    # BUG-009 (v1.0.0): Workspace map `conversations` envelope unwrapping & file:// percent-decoding
    def test_prop_bug009_workspace_map_envelope_and_uri_decoding(self) -> None:
        def gen(rng: random.Random) -> Tuple[str, str, bool]:
            cid = f"conv-{rng.randint(1000, 9999)}"
            seg = rng.choice(["my project", "AGY Monitor", "test%20dir", "sub dir 42", "repo-alpha"])
            under_home = rng.random() < 0.5
            return (cid, seg, under_home)

        def prop(item: Tuple[str, str, bool]) -> Optional[str]:
            cid, seg, under_home = item
            import urllib.parse

            with tempfile.TemporaryDirectory() as td:
                gdir = Path(td) / "gemini"
                meta_path = gdir / "antigravity-cli" / "cache" / "conversation_metadata.json"
                meta_path.parent.mkdir(parents=True, exist_ok=True)
                raw_path = str(Path.home() / "Dev" / seg) if under_home else f"/opt/{seg}"
                uri = "file://" + urllib.parse.quote(raw_path, safe="/")
                meta_doc = {
                    "conversations": {
                        cid: {
                            "summary": {"ID": cid, "WorkspaceURIs": [uri]},
                            "is_internal": False,
                        }
                    }
                }
                meta_path.write_text(json.dumps(meta_doc), encoding="utf-8")
                ws_map = au._load_workspace_map([gdir])
                expected = f"~/Dev/{seg}" if under_home else raw_path
                if ws_map.get(cid) != expected:
                    return f"Workspace map mismatch: got {ws_map.get(cid)!r}, expected {expected!r}"
            return None

        for_all(self, "BUG-009 workspace map envelope & URI percent decoding", seed=0xB0091001, gen=gen, prop=prop, trials=50)

    def test_prop_cache_cliff_bounds_and_summary_protobuf_totality(self) -> None:
        def gen_turns(rng: random.Random) -> Tuple[int, int, int, int, str]:
            return (
                rng.randint(0, 300_000),
                rng.randint(0, 500_000),
                rng.randint(0, 400_000),
                rng.randint(0, 400_000),
                rng.choice(["gemini-4-carbon-high", "gemini-4-neon-xhigh", "claude-opus-5-5-thinking", "gemini-3.8-flash"]),
            )

        def prop_cliff(item: Tuple[int, int, int, int, str]) -> Optional[str]:
            p_in, p_cr, c_in, c_cr, mdl = item
            is_cliff, excess = au._cache_cliff_excess_tokens(p_in, p_cr, c_in, c_cr)
            p_ctx, c_ctx = p_in + p_cr, c_in + c_cr
            expected_trigger = (
                p_ctx >= 50_000
                and p_cr * 2 >= p_ctx
                and c_in >= 50_000
                and c_ctx * 2 >= p_ctx
                and c_cr * 20 < c_ctx * 3
            )
            if is_cliff != expected_trigger:
                return f"Trigger mismatch for {(p_in, p_cr, c_in, c_cr)}: got {is_cliff}, expected {expected_trigger}"
            if excess < 0:
                return f"Negative excess_tokens {excess}"
            if not is_cliff and excess != 0:
                return f"Non-zero excess {excess} when not a cliff"
            if is_cliff and excess > min(c_in, p_cr):
                return f"excess_tokens {excess} exceeded min(curr_inp={c_in}, prev_cr={p_cr})"
            rates = au._resolved_rates(mdl)
            cliff_cost = excess * max(0.0, rates[0] - rates[3])
            turn_input_cost = c_in * rates[0]
            if not math.isfinite(cliff_cost) or cliff_cost < 0.0 or cliff_cost > turn_input_cost + 1e-12:
                return f"cliff_cost {cliff_cost} out of [0, {turn_input_cost}]"
            return None

        for_all(self, "Cache Cliff predicate, excess bounds & cost non-negativity", seed=0xC11FF001, gen=gen_turns, prop=prop_cliff, trials=400)

        def gen_blob(rng: random.Random) -> bytes:
            mode = rng.randint(0, 3)
            if mode == 0:
                return bytes(rng.getrandbits(8) for _ in range(rng.randint(0, 96)))
            if mode == 1:
                return _encode_len_field(9, b"file:///Users/test/repo")
            if mode == 2:
                return _encode_len_field(9, _encode_len_field(1, b"file:///opt/work/app"))
            return _encode_varint((9 << 3) | 2) + _encode_varint(999_999) + b"\x00\xff"

        def prop_blob(blob: bytes) -> Optional[str]:
            uris = au._decode_summary_workspace_uris(blob)
            if not isinstance(uris, list) or not all(isinstance(u, str) for u in uris):
                return f"Bad return value: {uris!r}"
            return None

        for_all(self, "Summary protobuf field 9 decoder totality", seed=0x50AA0001, gen=gen_blob, prop=prop_blob, trials=300, shrink=shrink_bytes)


if __name__ == "__main__":
    unittest.main()
