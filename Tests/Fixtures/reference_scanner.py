#!/usr/bin/env python3
"""Analyze Google Antigravity (AGY) token usage, API-equivalent costs, and active intervals."""
from __future__ import annotations

from collections import defaultdict
from contextlib import suppress
from datetime import datetime, timedelta, timezone
import json
import math
import os
from pathlib import Path
import re
import stat as _stat
import sys
import time

TYPE_CHECKING = False
if TYPE_CHECKING:
    from typing import Any, Dict, List, Optional, Set, Tuple

__version__ = "3.1.0"
SURFACE_NAMES: Tuple[str, ...] = ("antigravity-cli", "antigravity", "antigravity-ide")
DEFAULT_GEMINI_ROOT = Path.home() / ".gemini"
DEFAULT_CACHE_DIR = Path.home() / "Library" / "Caches" / "AGYMonitor"
PRICING_CACHE_PATH = DEFAULT_CACHE_DIR / "litellm_pricing.json"
SCAN_CACHE_PATH = DEFAULT_CACHE_DIR / "scan-cache.json"
DEFAULT_GAP_MINUTES = 10
_GAP_MINUTES = DEFAULT_GAP_MINUTES
_TIME_EPOCH_MIN, _TIME_EPOCH_MAX = 0, 253370764800  # 9999-01-01T00:00:00Z
SCAN_CACHE_FORMAT_VERSION = 2
_CACHE_ACTIVE = False

MODEL_CLASSES: Tuple[str, ...] = ("carbon", "argon", "neon", "hydrogen", "flash", "claude", "other")
_MODEL_CLASS_SET: Set[str] = set(MODEL_CLASSES)
_MODEL_CLASS_RANK: Dict[str, int] = {m: i for i, m in enumerate(MODEL_CLASSES)}
EMOJI: Dict[str, str] = {
    "carbon": "\U0001f535", "argon": "\U0001f7e2", "neon": "\U0001f534",
    "hydrogen": "\U0001f7e3", "flash": "\u26a1", "claude": "\U0001f7e0", "other": "\u26aa",
}
LITELLM_PRICING_URL = "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json"
PRICING_CACHE_TTL = 86400

def _p(inp: float, out: float, cw: float, cr: float) -> Dict[str, float]:
    return {"input": inp, "output": out, "cache_write": cw, "cache_read": cr}

FALLBACK_PRICING: Dict[str, Dict[str, float]] = {
    "carbon": _p(4.00, 20.00, 5.00, 0.20), "argon": _p(4.00, 20.00, 5.00, 0.20),
    "neon": _p(3.00, 15.00, 3.75, 0.15), "hydrogen": _p(1.50, 7.50, 1.875, 0.075),
    "flash": _p(1.50, 7.50, 1.875, 0.15), "claude": _p(3.00, 15.00, 3.75, 0.30),
    "other": _p(0.15, 0.60, 0.1875, 0.0375),
}
FALLBACK_FAMILY_PRICING: List[Tuple[str, Dict[str, float]]] = [
    (pat, _p(*r)) for pat, r in (
        ("gemini-4-hydrogen*", (1.50, 7.50, 1.875, 0.075)), ("gemini-flash-worker-agy*", (1.50, 7.50, 1.875, 0.075)),
        ("gemini-pro-orchestrator-neon*", (3.00, 15.00, 3.75, 0.15)), ("gemini-4-neon*", (3.00, 15.00, 3.75, 0.15)),
        ("gemini-pro-orchestrator-argon*", (4.00, 20.00, 5.00, 0.20)), ("gemini-4-argon*", (4.00, 20.00, 5.00, 0.20)),
        ("gemini-4-carbon*", (4.00, 20.00, 5.00, 0.20)), ("gemini-pro-orchestrator*", (4.00, 20.00, 5.00, 0.20)),
        ("gemini-3.8-flash-lite*", (0.50, 3.00, 0.625, 0.05)), ("gemini-3.8-flash*", (1.50, 7.50, 1.875, 0.15)),
        ("gemini-3.5-flash-lite*", (0.30, 2.50, 0.375, 0.03)), ("gemini-3.5-flash*", (1.50, 9.00, 1.875, 0.15)),
        ("gemini-3*-pro*", (2.00, 12.00, 2.50, 0.20)), ("gemini-2.5-pro*", (1.25, 10.00, 1.5625, 0.125)),
        ("gemini-2.5-flash-lite*", (0.10, 0.40, 0.125, 0.01)), ("gemini-2.5-flash*", (0.30, 2.50, 0.375, 0.03)),
        ("gemini-*-pro*", (2.00, 12.00, 2.50, 0.20)), ("gemini-*-ultra*", (4.00, 20.00, 5.00, 0.20)),
        ("gemini-*-flash-lite*", (0.30, 1.50, 0.375, 0.03)), ("gemini-*-flash*", (0.75, 3.75, 0.9375, 0.075)),
        ("claude-opus-5-5*", (4.00, 20.00, 5.00, 0.20)),
        ("claude-opus-*", (5.00, 25.00, 6.25, 0.50)), ("claude-sonnet-*", (3.00, 15.00, 3.75, 0.30)),
        ("claude-haiku-*", (1.00, 5.00, 1.25, 0.10)), ("gpt-oss-*", (0.15, 0.60, 0.1875, 0.0375)),
    )
]
AGY_MODEL_ALIASES: Dict[str, str] = {
    "gemini-flash-worker-agy": "gemini-4-hydrogen", "gemini-pro-orchestrator-neon": "gemini-4-neon",
    "gemini-pro-orchestrator-argon": "gemini-4-argon", "gemini-pro-orchestrator": "gemini-4-carbon",
}
STANDARD_LIST_PRICE_FLOORS: Dict[str, Dict[str, float]] = {
    "gemini-4-carbon": _p(4.00, 20.00, 5.00, 0.20), "gemini-4-argon": _p(4.00, 20.00, 5.00, 0.20),
    "gemini-4-neon": _p(3.00, 15.00, 3.75, 0.15), "gemini-4-hydrogen": _p(1.50, 7.50, 1.875, 0.075),
    "gemini-3.8-flash": _p(1.50, 7.50, 1.875, 0.15),
}
MODEL_PRICING: Dict[str, Dict[str, float]] = {k: dict(v) for k, v in FALLBACK_PRICING.items()}
_LITELLM_RAW: Dict[str, Any] = {}
_PRICING_SOURCE = "fallback"
_SCAN_STAT_KEYS = (
    "raw_usage_lines", "unique_messages", "null_msg_id_lines", "usage_upgraded_lines",
    "skipped_lines", "sentinel_ts_lines", "skipped_encrypted_pb", "sqlite_supplemented_steps",
    "files_failed", "null_ts_lines", "prefiltered_lines", "cache_hit_files",
    "cache_miss_files", "cache_pruned_files", "time_event_lines", "checkpoint_steps",
)
_COMMON_STAT_KEYS = ("skipped_lines", "sentinel_ts_lines", "sqlite_supplemented_steps", "prefiltered_lines", "null_ts_lines", "time_event_lines")
_SCAN_STATS: Dict[str, int] = {k: 0 for k in _SCAN_STAT_KEYS}

def __getattr__(name: str) -> Any:
    if name == "urllib":
        import urllib.parse  # noqa: F401
        import urllib.request  # noqa: F401
        import urllib as _u
        globals()["urllib"] = _u
        return _u
    if name in ("sqlite3", "tempfile", "fnmatch"):
        mod = __import__(name)
        globals()[name] = mod
        return mod
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")

def _lazy_mod(name: str) -> Any:
    m = globals().get(name)
    return m if m is not None else __getattr__(name)

# Hot-path caches & precomputed civil time tables
_CLASSIFY_CACHE: Dict[str, str] = {}
_RATE_CACHE: Dict[str, Tuple[float, float, float, float]] = {}
_RATE_CACHE_LEN = -1
_DATE_INFO_CACHE: Dict[str, Tuple[int, int, int, int]] = {}
_DATE_EPOCH_B: Dict[bytes, int] = {}
_TZ_STR_CACHE: Dict[str, Tuple[int, timezone]] = {"Z": (0, timezone.utc), "z": (0, timezone.utc)}
_TZ_OBJ_CACHE: Dict[int, timezone] = {0: timezone.utc}
_HM_STR: Dict[str, Tuple[int, int, int]] = {f"{h:02d}:{m:02d}": (h, m, h * 3600 + m * 60) for h in range(24) for m in range(60)}
_SEC_STR: Dict[str, int] = {f"{s:02d}": s for s in range(61)}
_HM_BYTES: Dict[bytes, int] = {k.encode("ascii"): v[2] for k, v in _HM_STR.items()}
_SEC_BYTES: Dict[bytes, int] = {f"{s:02d}".encode("ascii"): s for s in range(61)}
_LOCAL_DAY_CACHE_TZ: Optional[Tuple[Any, ...]] = None
_LOCAL_DAY_CACHE: Dict[int, Tuple[int, int, str, int, bool]] = {}
_JSON_DECODE = json._default_decoder.decode
_MEM_SCAN_CACHE_KEY: Optional[Tuple[Any, ...]] = None
_MEM_SCAN_CACHE_FILES: Optional[Dict[str, Any]] = None
_MEM_PRICING_KEY: Optional[Tuple[Any, ...]] = None
_MEM_WS_CACHE_KEY: Optional[Tuple[Any, ...]] = None
_MEM_WS_CACHE_MAP: Optional[Dict[str, str]] = None
_SERVER_RESP_CACHE: Dict[Tuple[Any, ...], str] = {}
_CLIFF_MIN_PREV_CONTEXT = 50_000
_CLIFF_MIN_CURR_INPUT = 50_000

_MODIFIER_SUFFIX_RE = re.compile(r"(?:-(?:tiered|xhigh|high|medium|low|minimal))+$", re.IGNORECASE)
_VERSION_SUFFIX_RE = re.compile(r"-v\d+:\d+$")
_BRACKET_SUFFIX_RE = re.compile(r"\[\w+\]$")
_SONNET_PAT = re.compile(r"^claude-sonnet-(\d+)(?:-(\d{1,2}))?$")
_USER_REQ_TAG_RE = re.compile(r"</?USER_REQUEST>", re.IGNORECASE)
_FAST_GENERIC_HEAD_RE = re.compile(
    rb'^\{\s*"step_index"\s*:\s*\d+\s*,\s*(?:"source"\s*:\s*"[^"]*"\s*,\s*)?'
    rb'"type"\s*:\s*"(?:GENERIC|SYSTEM_MESSAGE)"\s*,\s*(?:"status"\s*:\s*"[^"]*"\s*,\s*)?"created_at"\s*:\s*"([^"]+)"'
)
_DAYS_IN_MONTH = (0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)
_PROVIDER_HEADS = frozenset(("gemini", "google", "vertex_ai", "anthropic", "bedrock", "openai", "azure_ai", "openrouter", "together_ai", "groq"))
_LOOKUP_PREFIXES = ("gemini/", "vertex_ai/", "anthropic/", "bedrock/", "openai/", "openrouter/", "openrouter/openai/", "groq/openai/", "together_ai/openai/")

def set_cache_dir(cache_dir: Path) -> None:
    global PRICING_CACHE_PATH, SCAN_CACHE_PATH
    PRICING_CACHE_PATH, SCAN_CACHE_PATH = cache_dir / "litellm_pricing.json", cache_dir / "scan-cache.json"

def _init_cache_dir_from_env_or_arg(arg_cache_dir: Optional[str]) -> None:
    raw = arg_cache_dir or os.environ.get("AGY_CACHE_DIR")
    set_cache_dir(Path(raw).expanduser() if raw else DEFAULT_CACHE_DIR)

# --- Howard Hinnant Gregorian arithmetic & DST-exact local-day cache (CE-09) ---
def _days_in_month(y: int, m: int) -> int:
    return 29 if (m == 2 and ((y % 4 == 0 and y % 100 != 0) or (y % 400 == 0))) else _DAYS_IN_MONTH[m]

def _days_from_civil(y: int, m: int, d: int) -> int:
    y -= 1 if m <= 2 else 0
    era = (y if y >= 0 else y - 399) // 400
    yoe = y - era * 400
    return era * 146097 + (yoe * 365 + yoe // 4 - yoe // 100 + (153 * (m + (-3 if m > 2 else 9)) + 2) // 5 + d - 1) - 719468

def _civil_from_days(z: int) -> Tuple[int, int, int]:
    z += 719468
    era = (z if z >= 0 else z - 146096) // 146097
    doe = z - era * 146097
    yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    mp = (5 * doy + 2) // 153
    m = mp + (3 if mp < 10 else -9)
    return (yoe + era * 400 + (1 if m <= 2 else 0), m, doy - (153 * mp + 2) // 5 + 1)

def _tz_stamp() -> List[Any]:
    return [time.tzname[0], time.tzname[1], time.timezone, time.altzone, time.daylight]

def _sync_local_tz_cache() -> None:
    global _LOCAL_DAY_CACHE_TZ
    tz_key = (time.tzname, time.timezone, time.altzone, time.daylight, os.environ.get("TZ"))
    if tz_key != _LOCAL_DAY_CACHE_TZ:
        _LOCAL_DAY_CACHE.clear()
        _LOCAL_DAY_CACHE_TZ = tz_key

def _local_dt(ep: int) -> datetime:
    return datetime.fromtimestamp(ep, timezone.utc).astimezone()

def _local_off_s(ep: int) -> int:
    return int((_local_dt(ep).utcoffset() or timedelta(0)).total_seconds())

def _bsearch_first(lo: int, hi: int, pred: Any) -> int:
    while hi - lo > 1:
        mid = (lo + hi) // 2
        if pred(mid): hi = mid
        else: lo = mid
    return hi

def _local_day_bracket(ep: int) -> Tuple[int, int, str, int, bool]:
    bucket = ep // 86400
    for b in (bucket, bucket - 1, bucket + 1):
        hit = _LOCAL_DAY_CACHE.get(b)
        if hit is not None and hit[0] <= ep < hit[1]: return hit
    dt = _local_dt(ep); day, off_td = dt.date(), dt.utcoffset() or timedelta(0)
    off_s, dk = int(off_td.total_seconds()), f"{day.year:04d}-{day.month:02d}-{day.day:02d}"
    cs = _days_from_civil(day.year, day.month, day.day) * 86400 - off_s; ce = cs + 86400
    if cs <= ep < ce:
        sd, epd = _local_dt(cs), _local_dt(ce - 1)
        if (sd.date() == day and epd.date() == day and sd.utcoffset() == off_td and epd.utcoffset() == off_td
                and _local_dt(ce).date() != day and _local_dt(cs - 1).date() != day):
            rec = (cs, ce, dk, off_s, False); _LOCAL_DAY_CACHE[bucket] = rec; return rec
    start_utc = _bsearch_first(ep - 93600, ep, lambda m: _local_dt(m).date() == day)
    end_utc = _bsearch_first(ep, ep + 93600, lambda m: _local_dt(m).date() != day)
    s_off, e_off = _local_off_s(start_utc), _local_off_s(end_utc - 1)
    rec = (start_utc, end_utc, dk, s_off, (s_off != e_off) or (end_utc - start_utc != 86400))
    _LOCAL_DAY_CACHE[bucket] = rec; return rec

# --- Incremental scan cache (strict int check — rejects bool per CE-13m) ---
def _atomic_write_json(path: Path, payload: Any) -> bool:
    tmp_path: Optional[Path] = None
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        blob = json.dumps(payload, allow_nan=False, separators=(",", ":"))
        with _lazy_mod("tempfile").NamedTemporaryFile(mode="w", encoding="utf-8", dir=str(path.parent), prefix=f"{path.name}.", suffix=".tmp", delete=False) as f:
            tmp_path = Path(f.name); f.write(blob)
        os.replace(tmp_path, path); return True
    except Exception:
        if tmp_path is not None:
            with suppress(Exception): tmp_path.unlink(missing_ok=True)
        return False

def _is_int_list(x: Any, n: int, nonneg: bool = False) -> bool:
    return type(x) is list and len(x) == n and all(type(v) is int and (not nonneg or v >= 0) for v in x)

def _valid_step_rec(r: Any) -> bool:
    return type(r) is list and len(r) == 7 and type(r[0]) is str and type(r[1]) is str and all(type(v) is int and v >= 0 for v in r[2:])

def _valid_cache_entry(e: Any) -> bool:
    if (type(e) is not dict or type(e.get("mtime_ns")) is not int or type(e.get("size")) is not int
            or not _is_int_list(e.get("db_sig"), 4) or type(e.get("conv_id")) is not str or not e["conv_id"]
            or type(e.get("first_msg")) is not str or any(e.get(k) is not None and type(e.get(k)) is not str for k in ("peek_ts", "first_ts"))):
        return False
    for aggk in ("agg", "agg_no_ts"):
        agg = e.get(aggk)
        if type(agg) is not dict or any(type(d) is not str or type(ms) is not dict or any(type(m) is not str or not _is_int_list(s, 5, True) for m, s in ms.items()) for d, ms in agg.items()):
            return False
    for ck in ("cliffs", "cliffs_no_ts"):
        cl = e.get(ck)
        if type(cl) is not dict or any(type(d) is not str or type(ms) is not dict or any(type(m) is not str or not _is_int_list(v, 2, True) for m, v in ms.items()) for d, ms in cl.items()):
            return False
    cps, cpbd, cpnt = e.get("cp_steps"), e.get("cp_by_day"), e.get("cp_no_ts")
    if (type(cps) is not list or any(type(v) is not int or v < 0 for v in cps)
            or type(cpbd) is not dict or any(type(d) is not str or type(c) is not int or c < 0 for d, c in cpbd.items())
            or type(cpnt) is not int or cpnt < 0):
        return False
    steps, unidx, cbd = e.get("steps"), e.get("unindexed"), e.get("counters_by_day")
    if (type(steps) is not dict or any(type(k) is not str or not _valid_step_rec(v) for k, v in steps.items())
            or type(unidx) is not list or any(not _valid_step_rec(u) for u in unidx)
            or type(cbd) is not dict or not _is_int_list(e.get("counters_no_ts"), 4)
            or any(type(d) is not str or not _is_int_list(c, 4) for d, c in cbd.items())
            or any(type(e.get(k)) is not int for k in _COMMON_STAT_KEYS)):
        return False
    tm = e.get("time")
    return type(tm) is list and all(
        type(iv) is list and len(iv) == 3 and type(iv[0]) is int and type(iv[1]) is int
        and _TIME_EPOCH_MIN <= iv[0] <= iv[1] < _TIME_EPOCH_MAX and type(iv[2]) is dict
        and all(cls in _MODEL_CLASS_SET and type(n) is int and n >= 1 for cls, n in iv[2].items())
        for iv in tm
    )

def _load_scan_cache() -> Dict[str, Any]:
    global _MEM_SCAN_CACHE_KEY, _MEM_SCAN_CACHE_FILES
    try:
        st, tz_t = os.stat(SCAN_CACHE_PATH), tuple(_tz_stamp())
        mk = (str(SCAN_CACHE_PATH), st.st_mtime_ns, st.st_size, _GAP_MINUTES, tz_t)
        if _MEM_SCAN_CACHE_KEY == mk and _MEM_SCAN_CACHE_FILES is not None:
            return _MEM_SCAN_CACHE_FILES
        with open(SCAN_CACHE_PATH, "rb") as f:
            data = _JSON_DECODE(f.read().decode("utf-8"))
        if (type(data) is not dict or data.get("format_version") != SCAN_CACHE_FORMAT_VERSION
                or data.get("script_version") != __version__ or data.get("tz") != list(tz_t)
                or data.get("gap_minutes") != _GAP_MINUTES or type(data.get("files")) is not dict):
            return {}
        valid = {p: ent for p, ent in data["files"].items() if type(p) is str and _valid_cache_entry(ent)}
        _MEM_SCAN_CACHE_KEY, _MEM_SCAN_CACHE_FILES = mk, valid
        return valid
    except Exception:
        return {}

def _write_scan_cache(files: Dict[str, Any]) -> None:
    global _MEM_SCAN_CACHE_KEY, _MEM_SCAN_CACHE_FILES
    tz_list = _tz_stamp()
    doc = {"format_version": SCAN_CACHE_FORMAT_VERSION, "script_version": __version__, "tz": tz_list, "gap_minutes": _GAP_MINUTES, "files": files}
    if _atomic_write_json(SCAN_CACHE_PATH, doc):
        with suppress(OSError):
            st = os.stat(SCAN_CACHE_PATH)
            _MEM_SCAN_CACHE_KEY, _MEM_SCAN_CACHE_FILES = (str(SCAN_CACHE_PATH), st.st_mtime_ns, st.st_size, _GAP_MINUTES, tuple(tz_list)), files

# --- LiteLLM & fallback pricing (memoized O(1) lookup) ---
def _is_num(val: Any) -> bool:
    if isinstance(val, bool) or not isinstance(val, (int, float)): return False
    try: return math.isfinite(val)
    except OverflowError: return False

def _sanitize_json_value(obj: Any) -> Any:
    t = type(obj)
    if t is float: return obj if math.isfinite(obj) else 0.0
    if t is dict: return {k: _sanitize_json_value(v) for k, v in obj.items()}
    return [_sanitize_json_value(v) for v in obj] if (t is list or t is tuple) else obj

def _extract_litellm_entry(entry: Any) -> Optional[Dict[str, float]]:
    if type(entry) is not dict: return None
    inp, out = entry.get("input_cost_per_token"), entry.get("output_cost_per_token")
    if not _is_num(inp) or not _is_num(out) or inp < 0 or out < 0: return None
    cw, cr = entry.get("cache_creation_input_token_cost"), entry.get("cache_read_input_token_cost")
    res = _p(float(inp) * 1e6, float(out) * 1e6, float(cw if (_is_num(cw) and cw >= 0) else inp * 1.25) * 1e6, float(cr if (_is_num(cr) and cr >= 0) else inp * 0.1) * 1e6)
    return res if all(math.isfinite(v) for v in res.values()) else None

def _apply_standard_list_floor(candidates: List[str], pricing: Dict[str, float]) -> Dict[str, float]:
    for c in candidates:
        floor = STANDARD_LIST_PRICE_FLOORS.get(c.lower())
        if floor is not None: return {k: max(pricing[k], floor[k]) for k in floor}
    return pricing

def _fetch_litellm_pricing(offline: bool = False) -> Optional[Dict[str, Any]]:
    cache_corrupt = False
    if PRICING_CACHE_PATH.exists():
        try:
            if (time.time() - PRICING_CACHE_PATH.stat().st_mtime) < PRICING_CACHE_TTL or offline:
                with open(PRICING_CACHE_PATH, "rb") as f:
                    cached = _JSON_DECODE(f.read().decode("utf-8"))
                if isinstance(cached, dict): return cached
                cache_corrupt = True
        except Exception: cache_corrupt = True
    if offline or os.environ.get("AGY_OFFLINE_PRICING") == "1": return None
    backoff = PRICING_CACHE_PATH.with_name(f"{PRICING_CACHE_PATH.name}.backoff")
    if (not PRICING_CACHE_PATH.exists() or cache_corrupt) and backoff.exists():
        with suppress(Exception):
            if (time.time() - backoff.stat().st_mtime) < 3600: return None
    try:
        u_req = _lazy_mod("urllib").request
        with u_req.urlopen(u_req.Request(LITELLM_PRICING_URL, headers={"User-Agent": f"AGYMonitor/{__version__}"}), timeout=5) as resp:
            data = _JSON_DECODE(resp.read(16 * 1024 * 1024).decode("utf-8"))
        if not isinstance(data, dict): return None
    except Exception:
        if PRICING_CACHE_PATH.exists():
            with suppress(Exception):
                with open(PRICING_CACHE_PATH, "rb") as f: stale = _JSON_DECODE(f.read().decode("utf-8"))
                if isinstance(stale, dict):
                    with suppress(Exception): t = time.time() - (PRICING_CACHE_TTL - 3600); os.utime(PRICING_CACHE_PATH, (t, t))
                    return stale
            with suppress(Exception): PRICING_CACHE_PATH.unlink(missing_ok=True)
        with suppress(Exception): backoff.parent.mkdir(parents=True, exist_ok=True); backoff.write_text("1", encoding="utf-8")
        return None
    if _atomic_write_json(PRICING_CACHE_PATH, _sanitize_json_value(data)):
        with suppress(Exception): backoff.unlink(missing_ok=True)
    return data

def load_pricing(offline: bool = False) -> None:
    global MODEL_PRICING, _LITELLM_RAW, _PRICING_SOURCE, _MEM_PRICING_KEY, _RATE_CACHE_LEN
    with suppress(OSError):
        st = os.stat(PRICING_CACHE_PATH)
        if (offline or (time.time() - st.st_mtime) < PRICING_CACHE_TTL) and (str(PRICING_CACHE_PATH), st.st_mtime_ns, st.st_size, offline) == _MEM_PRICING_KEY and _PRICING_SOURCE == "litellm" and _LITELLM_RAW:
            return
    _RATE_CACHE.clear()
    MODEL_PRICING = {k: dict(v) for k, v in FALLBACK_PRICING.items()}
    raw = _fetch_litellm_pricing(offline=offline)
    if not raw:
        _LITELLM_RAW, _PRICING_SOURCE, _MEM_PRICING_KEY, _RATE_CACHE_LEN = {}, "fallback", None, 0; return
    _LITELLM_RAW, _PRICING_SOURCE, _RATE_CACHE_LEN, _MEM_PRICING_KEY = raw, "litellm", len(raw), None
    with suppress(OSError):
        st2 = os.stat(PRICING_CACHE_PATH)
        _MEM_PRICING_KEY = (str(PRICING_CACHE_PATH), st2.st_mtime_ns, st2.st_size, offline)
    newest_sonnet: Optional[Tuple[Tuple[int, int], str]] = None
    for key in raw:
        if key.startswith("claude-sonnet-"):
            m = _SONNET_PAT.match(key)
            if m:
                ver = (int(m.group(1)), int(m.group(2)) if m.group(2) else 0)
                if newest_sonnet is None or ver > newest_sonnet[0]: newest_sonnet = (ver, key)
    if newest_sonnet is not None:
        ext = _extract_litellm_entry(raw[newest_sonnet[1]])
        if ext: MODEL_PRICING["claude"] = ext
    for codename in ("carbon", "argon", "neon", "hydrogen"):
        base_name = f"gemini-4-{codename}"
        for cand in (base_name, f"gemini/{base_name}", f"vertex_ai/{base_name}"):
            ext = _extract_litellm_entry(raw[cand]) if cand in raw else None
            if ext: MODEL_PRICING[codename] = _apply_standard_list_floor([base_name], ext); break

def _candidate_model_names(model_str: str) -> List[str]:
    if not model_str or not isinstance(model_str, str): return []
    s = model_str.strip()
    if not s: return []
    out: List[str] = []
    def _add(v: str) -> None:
        if v and v not in out: out.append(v)
    _add(s)
    bare = _VERSION_SUFFIX_RE.sub("", _BRACKET_SUFFIX_RE.sub("", s).split("@", 1)[0]); _add(bare)
    while "/" in bare:
        head, tail = bare.split("/", 1)
        if head.lower() in _PROVIDER_HEADS: bare = tail
        else: break
    _add(bare)
    no_mod = _MODIFIER_SUFFIX_RE.sub("", bare); _add(no_mod)
    alias = AGY_MODEL_ALIASES.get(no_mod.lower())
    if alias: _add(alias)
    if "claude" in bare.lower(): _add(bare.replace(".", "-")); _add(no_mod.replace(".", "-"))
    return out

def lookup_model_pricing(model_str: str) -> Optional[Dict[str, float]]:
    if not _LITELLM_RAW or not model_str: return None
    cands = _candidate_model_names(model_str)
    for prefix in ("",) + _LOOKUP_PREFIXES:
        for c in cands:
            p = _extract_litellm_entry(_LITELLM_RAW.get(prefix + c))
            if p is not None: return _apply_standard_list_floor(cands, p)
    return None

def lookup_fallback_pricing(model_str: str) -> Dict[str, float]:
    m = (model_str or "").strip().lower()
    if m:
        fnm, bare = _lazy_mod("fnmatch").fnmatchcase, m.rsplit("/", 1)[-1]
        for pat, pricing in FALLBACK_FAMILY_PRICING:
            if fnm(bare, pat) or fnm(m, pat): return pricing
    cls = classify_model(model_str)
    return MODEL_PRICING.get(cls, FALLBACK_PRICING.get(cls, FALLBACK_PRICING["other"]))

def _resolved_rates(model_str: str) -> Tuple[float, float, float, float]:
    global _RATE_CACHE_LEN
    if len(_LITELLM_RAW) != _RATE_CACHE_LEN: _RATE_CACHE.clear(); _RATE_CACHE_LEN = len(_LITELLM_RAW)
    hit = _RATE_CACHE.get(model_str)
    if hit is not None: return hit
    p = lookup_model_pricing(model_str) or lookup_fallback_pricing(model_str)
    rates = (p["input"] * 1e-6, p["output"] * 1e-6, p["cache_write"] * 1e-6, p["cache_read"] * 1e-6)
    if len(_RATE_CACHE) < 4096: _RATE_CACHE[model_str] = rates
    return rates

def cost_for_message(usage: Dict[str, int], model_str: str) -> float:
    rates = _RATE_CACHE.get(model_str)
    if rates is None or len(_LITELLM_RAW) != _RATE_CACHE_LEN: rates = _resolved_rates(model_str)
    try:
        return usage["input_tokens"] * rates[0] + usage["output_tokens"] * rates[1] + usage["cache_write"] * rates[2] + usage["cache_read"] * rates[3]
    except KeyError:
        g = usage.get
        return g("input_tokens", 0) * rates[0] + g("output_tokens", 0) * rates[1] + g("cache_write", 0) * rates[2] + g("cache_read", 0) * rates[3]

# --- Classification, fast RFC3339/ISO-8601 parsing (CE-13l), & active-time splitting ---
def classify_model(raw: str) -> str:
    if not raw or not isinstance(raw, str): return "other"
    cached = _CLASSIFY_CACHE.get(raw)
    if cached is not None: return cached
    m = raw.strip().lower()
    if not m: res = "other"
    elif "hydrogen" in m or "flash-worker-agy" in m: res = "hydrogen"
    elif "argon" in m: res = "argon"
    elif "neon" in m: res = "neon"
    elif "carbon" in m or "orchestrator" in m or ("gemini" in m and "pro" in m) or "ultra" in m: res = "carbon"
    elif "flash" in m or "lite" in m: res = "flash"
    elif "claude" in m or "opus" in m or "sonnet" in m or "haiku" in m: res = "claude"
    else: res = "other"
    if len(_CLASSIFY_CACHE) < 4096: _CLASSIFY_CACHE[raw] = res
    return res

def is_sentinel_timestamp(ts_str: Any) -> bool:
    if type(ts_str) is not str or not ts_str: return False
    s = ts_str.strip() if (ts_str[0] <= " " or ts_str[-1] <= " ") else ts_str
    if not s: return False
    if s[0] == "0": return s.startswith("0001-01-01") or s.startswith("0000-") or (len(s) >= 4 and s[:4].isascii() and s[:4].isdigit())
    return len(s) >= 4 and s[0] == "1" and s[:4].isascii() and s[:4].isdigit() and int(s[:4]) < 1970

def _get_date_info(dk: str) -> Optional[Tuple[int, int, int, int]]:
    info = _DATE_INFO_CACHE.get(dk)
    if info is not None: return info
    if len(dk) != 10 or dk[4] != "-" or dk[7] != "-": return None
    try: y, mo, d = int(dk[0:4]), int(dk[5:7]), int(dk[8:10])
    except ValueError: return None
    if not (1970 <= y <= 9998 and 1 <= mo <= 12 and 1 <= d <= _days_in_month(y, mo)): return None
    ep = _days_from_civil(y, mo, d) * 86400; info = (y, mo, d, ep)
    if len(_DATE_INFO_CACHE) < 4096: _DATE_INFO_CACHE[dk] = info; _DATE_EPOCH_B[dk.encode("ascii")] = ep
    return info

def _get_tz_info(tzs: str) -> Optional[Tuple[int, timezone]]:
    hit = _TZ_STR_CACHE.get(tzs)
    if hit is not None: return hit
    if not tzs or (tzs[0] != "+" and tzs[0] != "-"): return None
    rem, rlen = tzs[1:], len(tzs) - 1
    try:
        if rlen == 5 and rem[2] == ":": tzh, tzm = int(rem[0:2]), int(rem[3:5])
        elif rlen == 4: tzh, tzm = int(rem[0:2]), int(rem[2:4])
        elif rlen == 2: tzh, tzm = int(rem[0:2]), 0
        else: return None
    except ValueError: return None
    if not (0 <= tzh <= 23 and 0 <= tzm <= 59): return None
    off = (tzh * 3600 + tzm * 60) * (1 if tzs[0] == "+" else -1)
    tz_obj = _TZ_OBJ_CACHE.get(off)
    if tz_obj is None: tz_obj = timezone(timedelta(seconds=off)); _TZ_OBJ_CACHE[off] = tz_obj
    res = (off, tz_obj)
    if len(_TZ_STR_CACHE) < 256: _TZ_STR_CACHE[tzs] = res
    return res

def _parse_iso_tail(s: str, n: int, base_ep: int, _tz_cache: Dict[str, Tuple[int, timezone]] = _TZ_STR_CACHE) -> Optional[Tuple[int, int, int, timezone]]:
    usec, tz_start, c19 = 0, 19, s[19]
    if c19 == "." or c19 == ",":
        if s[-1] == "Z" or s[-1] == "z": tz_start = n - 1
        else:
            p = s.find("+", 20); tz_start = p if p != -1 else s.find("-", 20)
            if tz_start == -1: return None
        frac = s[20:tz_start]
        if not frac or not (frac.isascii() and frac.isdigit()): return None
        usec = int(frac[:6]) if len(frac) >= 6 else int(frac.ljust(6, "0"))
    tz_s = s[tz_start:]
    tzinfo = _tz_cache.get(tz_s) or _get_tz_info(tz_s)
    if tzinfo is None: return None
    ep = base_ep - tzinfo[0]
    return (ep, usec, tzinfo[0], tzinfo[1]) if (_TIME_EPOCH_MIN <= ep < _TIME_EPOCH_MAX) else None

def parse_iso_ts(
    ts_str: Any, _dc: Dict[str, Tuple[int, int, int, int]] = _DATE_INFO_CACHE,
    _hmc: Dict[str, Tuple[int, int, int]] = _HM_STR, _sc: Dict[str, int] = _SEC_STR, _dt: Any = datetime,
) -> Optional[datetime]:
    if type(ts_str) is not str or len(ts_str) < 20: return None
    s = ts_str.strip() if (ts_str[0] <= " " or ts_str[-1] <= " ") else ts_str
    n = len(s)
    if n < 20 or s[0] == "0" or s[16] != ":" or s[10] not in ("T", "t", " "): return None
    di = _dc.get(s[:10]) or _get_date_info(s[:10])
    hm, sc = _hmc.get(s[11:16]), _sc.get(s[17:19])
    if di is None or hm is None or sc is None: return None
    if n == 20 and (s[19] == "Z" or s[19] == "z"):
        dt = _dt(di[0], di[1], di[2], hm[0], hm[1], 59 if sc == 60 else sc, 0, timezone.utc)
        return dt + timedelta(seconds=1) if sc == 60 else dt
    tail = _parse_iso_tail(s, n, di[3] + hm[2] + sc)
    if tail is None: return None
    dt = _dt(di[0], di[1], di[2], hm[0], hm[1], 59 if sc == 60 else sc, tail[1], tail[3])
    if sc == 60: dt += timedelta(seconds=1)
    return dt if dt.year >= 1970 else None

def _iso_to_epoch_and_tz(
    ts_str: Any, _dc: Dict[str, Tuple[int, int, int, int]] = _DATE_INFO_CACHE,
    _hmc: Dict[str, Tuple[int, int, int]] = _HM_STR, _sc: Dict[str, int] = _SEC_STR,
) -> Optional[Tuple[int, int, int]]:
    if type(ts_str) is not str or len(ts_str) < 20: return None
    s = ts_str.strip() if (ts_str[0] <= " " or ts_str[-1] <= " ") else ts_str
    n = len(s)
    if n < 20 or s[0] == "0" or s[16] != ":" or s[10] not in ("T", "t", " "): return None
    di = _dc.get(s[:10]) or _get_date_info(s[:10])
    hm, sc = _hmc.get(s[11:16]), _sc.get(s[17:19])
    if di is None or hm is None or sc is None: return None
    base_ep = di[3] + hm[2] + sc
    if n == 20 and (s[19] == "Z" or s[19] == "z"): return (base_ep, 0, 0)
    tail = _parse_iso_tail(s, n, base_ep)
    return (tail[0], tail[1], tail[2]) if tail is not None else None

def _format_iso_from_epoch(ep: int, usec: int, tz_off: int) -> str:
    tz = _TZ_OBJ_CACHE.get(tz_off)
    if tz is None: tz = timezone(timedelta(seconds=tz_off)); _TZ_OBJ_CACHE[tz_off] = tz
    return datetime.fromtimestamp(ep + usec * 1e-6, tz=tz).isoformat()

def _ts_to_epoch(dt: Optional[datetime]) -> Optional[int]:
    if dt is None or dt.tzinfo is None: return None
    ep = int(dt.timestamp())
    return ep if (_TIME_EPOCH_MIN <= ep < _TIME_EPOCH_MAX) else None

def _gap_merge(pairs_sorted: List[Tuple[int, int]], gap: int) -> List[Tuple[int, int]]:
    merged: List[List[int]] = []
    for a, b in pairs_sorted:
        if merged and a - merged[-1][1] <= gap:
            if b > merged[-1][1]: merged[-1][1] = b
        else: merged.append([a, b])
    return [(x[0], x[1]) for x in merged]

def _dominant_model(counts: Dict[str, int]) -> Optional[str]:
    return max(counts.items(), key=lambda kv: (kv[1], -_MODEL_CLASS_RANK[kv[0]]))[0] if counts else None

def _split_epoch_interval_by_local_day(s_ep: int, e_ep: int) -> List[Tuple[str, int, int, int]]:
    pieces: List[Tuple[str, int, int, int]] = []; cur = s_ep
    while True:
        ds, de, dk, _, has_dst = _local_day_bracket(cur)
        seg_e = e_ep if e_ep <= de else de
        if not has_dst:
            pieces.append((dk, cur - ds, seg_e - ds, seg_e - cur))
        else:
            day_ep = _days_from_civil(int(dk[0:4]), int(dk[5:7]), int(dk[8:10])) * 86400; sub = cur
            while True:
                s_off, e_off = _local_off_s(sub), _local_off_s(seg_e - 1 if seg_e > sub else sub)
                nxt = seg_e if e_off == s_off else _bsearch_first(sub, seg_e, lambda m: _local_off_s(m) != s_off)
                pieces.append((dk, min(max(sub + s_off - day_ep, 0), 86400), min(max(nxt + s_off - day_ep, 0), 86400), nxt - sub))
                if nxt >= seg_e: break
                sub = nxt
        if seg_e >= e_ep: break
        cur = seg_e
    return pieces

def _split_interval_by_local_day(start_dt: datetime, end_dt: datetime) -> List[Tuple[str, int, int]]:
    _sync_local_tz_cache()
    return [(d, s, e) for d, s, e, _ in _split_epoch_interval_by_local_day(int(start_dt.timestamp()), int(end_dt.timestamp()))]

def empty_usage() -> Dict[str, Any]:
    return {"input_tokens": 0, "output_tokens": 0, "cache_write": 0, "cache_read": 0, "messages": 0, "cost": 0.0}

def add_usage(target: Dict[str, Any], source: Dict[str, Any]) -> None:
    target["input_tokens"] += source["input_tokens"]; target["output_tokens"] += source["output_tokens"]
    target["cache_write"] += source["cache_write"]; target["cache_read"] += source["cache_read"]
    target["messages"] += source["messages"]; target["cost"] = target.get("cost", 0.0) + source.get("cost", 0.0)

def fmt(n: int) -> str:
    return f"{n / 1_000_000:.1f}m" if n >= 1_000_000 else (f"{n / 1_000:.1f}k" if n >= 1_000 else str(n))

def fmt_full(n: int) -> str:
    return f"{n:,}"

def aggregate_group(model_usages: Dict[str, Dict[str, Any]]) -> Dict[str, Any]:
    agg = empty_usage()
    for mu in model_usages.values(): add_usage(agg, mu)
    agg["total"] = agg["input_tokens"] + agg["output_tokens"] + agg["cache_write"] + agg["cache_read"]
    return agg

# --- Fast Protobuf Wire Reader & SQLite gen_metadata Supplement (CE-13n) ---
def _read_varint(buf: bytes, pos: int, end: int) -> Tuple[Optional[int], int]:
    if pos >= end: return None, end
    b = buf[pos]; pos += 1
    if b < 0x80: return b, pos
    result, shift = b & 0x7F, 7
    while pos < end:
        b = buf[pos]; pos += 1
        if shift == 63 and b > 1: return None, end
        result |= (b & 0x7F) << shift
        if b < 0x80: return result, pos
        shift += 7
        if shift >= 64: return None, end
    return None, end

def _skip_proto_field(buf: bytes, pos: int, end: int, wire_type: int) -> Optional[int]:
    if wire_type == 0:
        val, pos = _read_varint(buf, pos, end)
        return None if val is None else pos
    if wire_type == 1: return pos + 8 if pos + 8 <= end else None
    if wire_type == 2:
        length, pos = _read_varint(buf, pos, end)
        return pos + length if (length is not None and pos + length <= end) else None
    return (pos + 4 if pos + 4 <= end else None) if wire_type == 5 else None

def _decode_printable_utf8(buf: bytes) -> str:
    if not buf: return ""
    try: text = buf.decode("utf-8").strip()
    except UnicodeDecodeError: return ""
    return text if (text and text.isprintable()) else ""

def decode_gen_metadata_row(blob: bytes) -> Tuple[List[int], int, str]:
    """Single-pass protobuf decoder with inline 1/2-byte varint fast paths."""
    end = len(blob)
    if not end: return [], 0, ""
    step_indices: List[int] = []; best_cw, model_id, model_label, pos, read_vi = 0, "", "", 0, _read_varint

    def _rvi(p: int, lim: int) -> Tuple[Optional[int], int]:
        if p >= lim: return None, lim
        b0 = blob[p]; p += 1
        if b0 < 0x80: return b0, p
        if p < lim and blob[p] < 0x80: return (b0 & 0x7F) | (blob[p] << 7), p + 1
        return read_vi(blob, p - 1, lim)

    while pos < end:
        tag, pos = _rvi(pos, end)
        if tag is None or (tag >> 3) <= 0: return [], 0, ""
        fnum, wtype = tag >> 3, tag & 7
        if fnum == 2 and wtype == 2:
            ln, pos = _rvi(pos, end)
            if ln is None or pos + ln > end: return [], 0, ""
            sp, se = pos, pos + ln; pos = se
            while sp < se:
                sb = blob[sp]
                if sb < 0x80: step_indices.append(sb); sp += 1
                elif sp + 1 < se and blob[sp + 1] < 0x80: step_indices.append((sb & 0x7F) | (blob[sp + 1] << 7)); sp += 2
                else:
                    v, np = read_vi(blob, sp, se)
                    if v is None or np <= sp: break
                    step_indices.append(v); sp = np
        elif fnum == 2 and wtype == 0:
            val, pos = _rvi(pos, end)
            if val is None: return [], 0, ""
            step_indices.append(val)
        elif fnum == 1 and wtype == 2:
            ln, pos = _rvi(pos, end)
            if ln is None or pos + ln > end: return [], 0, ""
            cp, ce = pos, pos + ln; pos = ce
            c_cw, c_mid, c_mlab, c_ok = best_cw, model_id, model_label, True
            while cp < ce:
                t2, cp = _rvi(cp, ce)
                if t2 is None or (t2 >> 3) <= 0: c_ok = False; break
                f2, w2 = t2 >> 3, t2 & 7
                if w2 == 2:
                    l2, cp = _rvi(cp, ce)
                    if l2 is None or cp + l2 > ce: c_ok = False; break
                    if f2 == 4:
                        up, ue = cp, cp + l2; cp = ue; u_cw, u_ok = c_cw, True
                        while up < ue:
                            t3 = blob[up]; up += 1
                            if t3 >= 0x80:
                                t3, up = read_vi(blob, up - 1, ue)
                                if t3 is None: u_ok = False; break
                            f3, w3 = t3 >> 3, t3 & 7
                            if f3 <= 0: u_ok = False; break
                            if w3 == 0:
                                if f3 == 4:
                                    v3, up = _rvi(up, ue)
                                    if v3 is None: u_ok = False; break
                                    if v3 > u_cw: u_cw = v3
                                else:
                                    st_p = up
                                    while up < ue and blob[up] >= 0x80: up += 1
                                    if up >= ue or (up - st_p > 9) or (up - st_p == 9 and blob[up] > 1): u_ok = False; break
                                    up += 1
                            else:
                                unxt = _skip_proto_field(blob, up, ue, w3)
                                if unxt is None: u_ok = False; break
                                up = unxt
                        if u_ok: c_cw = u_cw
                    elif f2 == 19 and not c_mid: c_mid = _decode_printable_utf8(blob[cp:cp + l2]); cp += l2
                    elif f2 == 21 and not c_mlab: c_mlab = _decode_printable_utf8(blob[cp:cp + l2]); cp += l2
                    else: cp += l2
                else:
                    cnxt = _skip_proto_field(blob, cp, ce, w2)
                    if cnxt is None: c_ok = False; break
                    cp = cnxt
            if c_ok: best_cw, model_id, model_label = c_cw, c_mid, c_mlab
        else:
            nxt = _skip_proto_field(blob, pos, end, wtype)
            if nxt is None: return [], 0, ""
            pos = nxt
    return step_indices, best_cw, (model_id or model_label)

def decode_gen_metadata_cache_write(blob: bytes) -> int:
    return decode_gen_metadata_row(blob)[1]

def read_sqlite_step_metadata(db_path: Optional[Path]) -> Tuple[Dict[int, int], Dict[int, str]]:
    if db_path is None: return {}, {}
    try:
        with open(db_path, "rb") as f:
            if f.read(16) != b"SQLite format 3\x00": return {}, {}
    except OSError: return {}, {}
    sql, quoted = _lazy_mod("sqlite3"), _lazy_mod("urllib").parse.quote(os.path.realpath(str(db_path)), safe="/:")
    rows: Optional[List[Tuple[Any, Any]]] = None
    for uri in (f"file:{quoted}?mode=ro", f"file:{quoted}?mode=ro&immutable=1"):
        conn = None
        try:
            conn = sql.connect(uri, uri=True, timeout=0.5)
            rows = conn.execute("SELECT idx, data FROM gen_metadata").fetchall()
            conn.close(); conn = None; break
        except sql.Error:
            if conn is not None:
                with suppress(Exception): conn.close()
            rows = None
    if not rows: return {}, {}
    cw_map: Dict[int, int] = {}; model_map: Dict[int, str] = {}
    for idx, data in rows:
        if type(idx) is int and data:
            f2, cw, mdl = decode_gen_metadata_row(data if isinstance(data, bytes) else bytes(data))
            targets = [s for s in f2 if type(s) is int and s >= 0] or ([idx] if idx >= 0 else [])
            for s in targets:
                if cw > cw_map.get(s, 0): cw_map[s] = cw
                if mdl and s not in model_map: model_map[s] = mdl
    return cw_map, model_map

def read_sqlite_cache_writes(db_path: Optional[Path]) -> Dict[int, int]:
    return read_sqlite_step_metadata(db_path)[0]

# --- Diagnostics, range parsing (LIVE-BUG-003), surface & workspace discovery ---
def scan_diagnostics() -> Dict[str, Any]:
    raw, uniq = _SCAN_STATS["raw_usage_lines"], _SCAN_STATS["unique_messages"]
    return {**_SCAN_STATS, "inflation_factor": round(raw / uniq, 3) if uniq else None}

def pricing_source_line() -> str:
    if _PRICING_SOURCE == "litellm":
        age_str = ""
        with suppress(OSError):
            a = time.time() - os.stat(PRICING_CACHE_PATH).st_mtime
            age_str = "just now" if a < 60 else (f"{int(a / 60)}m ago" if a < 3600 else f"{int(a / 3600)}h ago")
        return f"💲 Pricing source: LiteLLM + AGY codename table ({age_str})"
    return "💲 Pricing source: Built-in AGY API-equivalent fallback table"

def diagnostics_line() -> str:
    d = scan_diagnostics()
    if not d["unique_messages"]: return ""
    cseg = f"  cache=hit:{d['cache_hit_files']}/miss:{d['cache_miss_files']}/pruned:{d['cache_pruned_files']}" if _CACHE_ACTIVE else ""
    extra = "".join(f"  {l}={d[k]}" for l, k in (("sentinel_ts", "sentinel_ts_lines"), ("sqlite_cw", "sqlite_supplemented_steps"), ("skipped_lines", "skipped_lines")) if d[k])
    return f"🔬 Scan diagnostics: raw={d['raw_usage_lines']}  unique={d['unique_messages']}  inflation={d['inflation_factor'] or 0}x{extra}{cseg}"

def _parse_range_date(s: str) -> datetime:
    try: d = datetime.fromisoformat(s)
    except ValueError:
        print(f"Error: invalid --range date '{s}' (expected today, week, month, YYYY-MM-DD, or YYYY-MM-DD:YYYY-MM-DD)", file=sys.stderr); sys.exit(2)
    if d.tzinfo is not None or d.time() != datetime.min.time():
        print(f"Error: --range date '{s}' must be a plain date (YYYY-MM-DD), without a time component or UTC offset", file=sys.stderr); sys.exit(2)
    if not (1970 <= d.year <= 9998):
        print(f"Error: --range date '{s}' year must be within 1970-9998", file=sys.stderr); sys.exit(2)
    return d

def resolve_range(spec: str) -> Tuple[datetime, datetime]:
    today = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0)
    if spec == "today": return today, today + timedelta(days=1)
    if spec == "week": return today - timedelta(days=today.weekday()), today + timedelta(days=1)
    if spec == "month": return today.replace(day=1), today + timedelta(days=1)
    if ":" in spec:
        parts = spec.split(":")
        if len(parts) != 2: print(f"Error: invalid --range '{spec}' (expected YYYY-MM-DD:YYYY-MM-DD)", file=sys.stderr); sys.exit(2)
        s, e = _parse_range_date(parts[0]), _parse_range_date(parts[1])
        if s > e: print(f"Error: --range start '{parts[0]}' is after end '{parts[1]}'", file=sys.stderr); sys.exit(2)
        return s, e + timedelta(days=1)
    d = _parse_range_date(spec)
    return d, d + timedelta(days=1)

def resolve_surface_roots(data_dirs: Optional[List[Path]] = None) -> List[Tuple[str, Path, Optional[Path]]]:
    roots: List[Tuple[str, Path, Optional[Path]]] = []
    seen: Set[str] = set()
    def _add(lbl: str, bdir: Path, cdir: Optional[Path]) -> None:
        if not os.path.isdir(bdir): return
        real = os.path.realpath(str(bdir))
        if real not in seen:
            seen.add(real)
            roots.append((lbl, bdir, cdir if (cdir is not None and os.path.isdir(cdir)) else None))
    env_ov = os.environ.get("AGY_DATA_DIR")
    eff = data_dirs or ([Path(p).expanduser() for p in env_ov.split(os.pathsep) if p.strip()] if env_ov else None)
    if not eff:
        for sn in SURFACE_NAMES: _add(sn, DEFAULT_GEMINI_ROOT / sn / "brain", DEFAULT_GEMINI_ROOT / sn / "conversations")
        return roots
    for raw_dir in eff:
        d = raw_dir.expanduser()
        if not os.path.isdir(d): continue
        matched = False
        for sn in SURFACE_NAMES:
            sub = d / sn
            if os.path.isdir(sub / "brain") or os.path.isdir(sub / "conversations"):
                matched = True; _add(sn, sub / "brain", sub / "conversations")
        if not matched:
            if os.path.isdir(d / "brain"): _add(d.name or "custom", d / "brain", d / "conversations")
            else: _add((d.parent.name if d.name == "brain" and d.parent.name else (d.name or "custom")), d, d.parent / "conversations" if d.name == "brain" else None)
    return roots

def _decode_summary_workspace_uris(blob: bytes) -> List[str]:
    """Extract workspace URIs from conversation summary protobuf field 9 (direct string or nested message)."""
    end = len(blob)
    if not end: return []
    out: List[str] = []; pos = 0
    while pos < end:
        tag, pos = _read_varint(blob, pos, end)
        if tag is None or (tag >> 3) <= 0: return out
        fnum, wtype = tag >> 3, tag & 7
        if fnum == 9 and wtype == 2:
            ln, pos = _read_varint(blob, pos, end)
            if ln is None or pos + ln > end: return out
            sub_s, sub_e = pos, pos + ln; pos = sub_e
            direct = _decode_printable_utf8(blob[sub_s:sub_e])
            if direct.startswith("file://") or direct.startswith("/"):
                out.append(direct)
                continue
            sp = sub_s
            while sp < sub_e:
                t2, sp = _read_varint(blob, sp, sub_e)
                if t2 is None or (t2 >> 3) <= 0: break
                w2 = t2 & 7
                if w2 == 2:
                    l2, sp = _read_varint(blob, sp, sub_e)
                    if l2 is None or sp + l2 > sub_e: break
                    cand = _decode_printable_utf8(blob[sp:sp + l2]); sp += l2
                    if cand.startswith("file://") or cand.startswith("/"):
                        out.append(cand)
                else:
                    nxt2 = _skip_proto_field(blob, sp, sub_e, w2)
                    if nxt2 is None: break
                    sp = nxt2
        else:
            nxt = _skip_proto_field(blob, pos, end, wtype)
            if nxt is None: return out
            pos = nxt
    return out

def _normalize_workspace_uri(raw: str) -> Optional[str]:
    s = raw.strip() if isinstance(raw, str) else ""
    if not s: return None
    if s.startswith("file://"):
        u = s[7:]
        if u.startswith("localhost/"): u = "/" + u[10:]
        u = _lazy_mod("urllib").parse.unquote(u)
    else:
        u = s
    if len(u) > 1: u = u.rstrip("/") or "/"
    return u or None

def _pick_best_workspace(uris: List[str], home_s: str) -> Optional[str]:
    normed = [p for p in (_normalize_workspace_uri(u) for u in uris) if p]
    if not normed: return None
    home_clean = home_s.rstrip("/")
    non_home = [p for p in normed if p != home_clean and p != "~"]
    best = max(non_home, key=lambda p: (p.count("/"), len(p))) if non_home else "~"
    if best == home_clean or best == "~": return "~"
    if home_clean and best.startswith(home_clean + "/"): return "~" + best[len(home_clean):]
    return best

def _workspace_display_name(project: str, home_clean: str = "") -> str:
    p = (project or "").strip()
    if len(p) > 1: p = p.rstrip("/") or "/"
    if not p: return "unknown"
    hs = home_clean or str(Path.home()).rstrip("/")
    if p == hs or p == "~": return "~"
    if hs and p.startswith(hs + "/"): p = "~" + p[len(hs):]
    if "/" in p:
        base = p.rsplit("/", 1)[-1].strip()
        if base: return base
    return p

def _read_summaries_db_workspaces(db_path: Path, home_s: str) -> Dict[str, str]:
    try:
        with open(db_path, "rb") as f:
            if f.read(16) != b"SQLite format 3\x00": return {}
    except OSError: return {}
    sql, quoted = _lazy_mod("sqlite3"), _lazy_mod("urllib").parse.quote(os.path.realpath(str(db_path)), safe="/:")
    rows: Optional[List[Tuple[Any, Any, Any]]] = None
    for uri in (f"file:{quoted}?mode=ro", f"file:{quoted}?mode=ro&immutable=1"):
        conn = None
        try:
            conn = sql.connect(uri, uri=True, timeout=0.5)
            cols = {r[1] for r in conn.execute("PRAGMA table_info(conversation_summaries)").fetchall() if len(r) > 1}
            id_col = "conversation_id" if "conversation_id" in cols else ("id" if "id" in cols else None)
            if id_col is None:
                conn.close(); conn = None; return {}
            has_ws = "workspace_uris" in cols
            blob_col = "raw_summary" if "raw_summary" in cols else ("summary" if "summary" in cols else None)
            if has_ws and blob_col:
                sel = f"SELECT {id_col}, workspace_uris, CASE WHEN workspace_uris IS NULL OR workspace_uris = '' OR workspace_uris = '[]' THEN {blob_col} ELSE NULL END FROM conversation_summaries"
            elif has_ws:
                sel = f"SELECT {id_col}, workspace_uris, NULL FROM conversation_summaries"
            elif blob_col:
                sel = f"SELECT {id_col}, '', {blob_col} FROM conversation_summaries"
            else:
                conn.close(); conn = None; return {}
            rows = conn.execute(sel).fetchall()
            conn.close(); conn = None; break
        except sql.Error:
            if conn is not None:
                with suppress(Exception): conn.close()
            rows = None
    if not rows: return {}
    out: Dict[str, str] = {}
    for cid, ws_raw, blob in rows:
        if type(cid) is not str: continue
        cid_s = cid.strip()
        if not cid_s: continue
        uris: List[str] = []
        if type(ws_raw) is str and ws_raw:
            if ws_raw[0] == "[":
                with suppress(Exception):
                    parsed = _JSON_DECODE(ws_raw)
                    if type(parsed) is list: uris = [u for u in parsed if type(u) is str and u]
            elif ws_raw.startswith("file://") or ws_raw.startswith("/"):
                uris = [ws_raw]
        if not uris and blob:
            uris = _decode_summary_workspace_uris(blob if isinstance(blob, bytes) else bytes(blob))
        best = _pick_best_workspace(uris, home_s)
        if best: out[cid_s] = best
    return out

def _load_workspace_map_with_sig(data_dirs: Optional[List[Path]] = None) -> Tuple[Dict[str, str], Tuple[Any, ...]]:
    global _MEM_WS_CACHE_KEY, _MEM_WS_CACHE_MAP
    db_cands: List[Path] = []; json_cands: List[Path] = []
    if data_dirs:
        for d in data_dirs:
            de = d.expanduser()
            for sn in SURFACE_NAMES:
                db_cands.extend([de / sn / "conversation_summaries.db", de / sn / "conversations" / "conversation_summaries.db"])
                json_cands.append(de / sn / "cache" / "conversation_metadata.json")
            db_cands.extend([de / "conversation_summaries.db", de / "conversations" / "conversation_summaries.db"])
            json_cands.append(de / "cache" / "conversation_metadata.json")
            if de.name == "brain":
                db_cands.extend([de.parent / "conversation_summaries.db", de.parent / "conversations" / "conversation_summaries.db"])
                json_cands.append(de.parent / "cache" / "conversation_metadata.json")
    else:
        for sn in SURFACE_NAMES:
            db_cands.extend([DEFAULT_GEMINI_ROOT / sn / "conversation_summaries.db", DEFAULT_GEMINI_ROOT / sn / "conversations" / "conversation_summaries.db"])
            json_cands.append(DEFAULT_GEMINI_ROOT / sn / "cache" / "conversation_metadata.json")

    home_s = str(Path.home())
    seen_real: Set[str] = set()
    active_dbs: List[Path] = []; active_jsons: List[Path] = []; sig_parts: List[Any] = [home_s]
    for dp in db_cands:
        try: st = os.stat(dp)
        except OSError: continue
        if not _stat.S_ISREG(st.st_mode): continue
        real = os.path.realpath(str(dp))
        if real in seen_real: continue
        seen_real.add(real); active_dbs.append(dp)
        wal_m = wal_s = 0
        with suppress(OSError):
            wst = os.stat(str(dp) + "-wal"); wal_m, wal_s = wst.st_mtime_ns, wst.st_size
        sig_parts.append(("db", real, st.st_mtime_ns, st.st_size, wal_m, wal_s))
    for cp in json_cands:
        try: st = os.stat(cp)
        except OSError: continue
        if not _stat.S_ISREG(st.st_mode): continue
        real = os.path.realpath(str(cp))
        if real in seen_real: continue
        seen_real.add(real); active_jsons.append(cp)
        sig_parts.append(("js", real, st.st_mtime_ns, st.st_size))

    sig = tuple(sig_parts)
    if _MEM_WS_CACHE_KEY == sig and _MEM_WS_CACHE_MAP is not None:
        return _MEM_WS_CACHE_MAP, sig

    out: Dict[str, str] = {}
    for dp in active_dbs:
        for cid, ws in _read_summaries_db_workspaces(dp, home_s).items():
            if cid not in out: out[cid] = ws
    for cp in active_jsons:
        with suppress(Exception):
            with open(cp, "rb") as f:
                meta = _JSON_DECODE(f.read().decode("utf-8", errors="replace"))
            if not isinstance(meta, dict): continue
            convs = meta.get("conversations") if isinstance(meta.get("conversations"), dict) else meta
            for cid, rec in convs.items():
                if isinstance(cid, str) and cid not in out and isinstance(rec, dict):
                    s = rec.get("summary") if isinstance(rec.get("summary"), dict) else rec
                    uris = s.get("WorkspaceURIs") or s.get("workspace_uris") or []
                    if isinstance(uris, list) and uris:
                        best = _pick_best_workspace([u for u in uris if isinstance(u, str)], home_s)
                        if best: out[cid] = best
    _MEM_WS_CACHE_KEY, _MEM_WS_CACHE_MAP = sig, out
    return out, sig

def _load_workspace_map(data_dirs: Optional[List[Path]] = None) -> Dict[str, str]:
    return _load_workspace_map_with_sig(data_dirs)[0]

def _cache_cliff_excess_tokens(prev_inp: int, prev_cr: int, curr_inp: int, curr_cr: int) -> Tuple[bool, int]:
    """Detect a Cache Cliff between consecutive turns and compute bounded excess uncached tokens."""
    prev_ctx = prev_inp + prev_cr
    if prev_ctx < _CLIFF_MIN_PREV_CONTEXT or prev_cr * 2 < prev_ctx: return False, 0
    if curr_inp < _CLIFF_MIN_CURR_INPUT: return False, 0
    curr_ctx = curr_inp + curr_cr
    if curr_ctx * 2 < prev_ctx or curr_cr * 20 >= curr_ctx * 3: return False, 0
    excess = (prev_cr * 85) // 100 - curr_cr
    if excess <= 0: return True, 0
    return True, (curr_inp if excess > curr_inp else excess)

def _compute_cache_cliffs(records: List[List[Any]]) -> Tuple[Dict[str, Dict[str, List[int]]], Dict[str, Dict[str, List[int]]]]:
    cliffs: Dict[str, Dict[str, List[int]]] = {}; cliffs_no_ts: Dict[str, Dict[str, List[int]]] = {}
    prev_inp = prev_cr = 0; has_prev = False
    for r in records:
        dk, ms, inp, cr, no_ts = r[0], r[1], r[2], r[5], r[6]
        if has_prev:
            is_cliff, excess = _cache_cliff_excess_tokens(prev_inp, prev_cr, inp, cr)
            if is_cliff:
                b = (cliffs_no_ts if no_ts else cliffs).setdefault(dk, {})
                s = b.get(ms)
                if s is None: b[ms] = [1, excess]
                else: s[0] += 1; s[1] += excess
        prev_inp, prev_cr, has_prev = inp, cr, True
    return cliffs, cliffs_no_ts

def _clean_user_snippet(raw: Any) -> str:
    return " ".join(_USER_REQ_TAG_RE.sub("", raw).strip().split())[:60] if (isinstance(raw, str) and raw) else ""

def _nonneg_int(val: Any) -> int:
    t = type(val)
    if t is int: return val if val > 0 else 0
    if val is None or t is bool: return 0
    if t is float: return int(val) if (math.isfinite(val) and val >= 1.0) else 0
    if t is str:
        with suppress(ValueError):
            iv = int(val); return iv if iv > 0 else 0
    return 0

# --- Core JSONL + SQLite Per-File Parser (zero-copy byte pre-filter + CE-10) ---
def parse_file(path: Path, conv_id: str, db_path: Optional[Path] = None) -> Tuple[Dict[str, Any], bool]:
    _sync_local_tz_cache()
    db_step_cw, db_step_model = read_sqlite_step_metadata(db_path)
    events: List[int] = []; ev_append = events.append
    model_events: List[Tuple[int, str]] = []; seen_steps: Dict[int, List[Any]] = {}; unindexed: List[List[Any]] = []; cp_unidx_recs: List[Tuple[str, int]] = []
    counters_by_day: Dict[str, List[int]] = {}; counters_no_ts = [0, 0, 0, 0]
    first_msg, last_known_model = "", ""
    first_ts_t: Optional[Tuple[int, int, int]] = None
    peek_ts_t: Optional[Tuple[int, int, int]] = None
    line_no = skipped = sentinel = prefiltered = null_ts = time_ev = sqlite_unidx = 0
    ok = True
    json_dec, head_match = _JSON_DECODE, _FAST_GENERIC_HEAD_RE.match
    day_b, hm_b, sec_b = _DATE_EPOCH_B, _HM_BYTES, _SEC_BYTES
    ld_s = ld_e = -1; ld_key = ""

    try:
        with open(path, "rb") as f:
            raw_bytes = f.read()
        for raw_line in raw_bytes.split(b"\n"):
            if not raw_line: continue
            line_no += 1
            stripped = raw_line if (raw_line[0] == 123 and raw_line[-1] == 125) else raw_line.strip()
            if not stripped: continue

            if len(stripped) >= 64 and stripped[-2:] == b'"}':
                m_head = head_match(stripped, 0, 256)
                if m_head is not None:
                    tb = m_head.group(1)
                    ts_info: Optional[Tuple[int, int, int]] = None
                    if len(tb) == 20 and tb[19] == 90 and tb[10] == 84:
                        dep = day_b.get(tb[:10])
                        if dep is None:
                            di = _get_date_info(tb[:10].decode("ascii", errors="ignore"))
                            dep = di[3] if di is not None else None
                        if dep is not None:
                            hmo, sco = hm_b.get(tb[11:16]), sec_b.get(tb[17:19])
                            if hmo is not None and sco is not None: ts_info = (dep + hmo + sco, 0, 0)
                    if ts_info is None:
                        raw_ts_s = tb.decode("ascii", errors="ignore")
                        if is_sentinel_timestamp(raw_ts_s): sentinel += 1; prefiltered += 1; continue
                        ts_info = _iso_to_epoch_and_tz(raw_ts_s)
                    if ts_info is not None:
                        ev_append(ts_info[0]); time_ev += 1; prefiltered += 1
                        if line_no == 1: peek_ts_t = ts_info
                        if first_ts_t is None or (ts_info[0], ts_info[1]) < (first_ts_t[0], first_ts_t[1]):
                            first_ts_t = ts_info
                            if peek_ts_t is None: peek_ts_t = ts_info
                        continue

            try: data = json_dec(stripped.decode("utf-8"))
            except Exception:
                try: data = json_dec(stripped.decode("utf-8", errors="replace"))
                except Exception: skipped += 1; continue
            if type(data) is not dict: skipped += 1; continue

            raw_ts = data.get("created_at") if data.get("created_at") is not None else data.get("timestamp")
            if is_sentinel_timestamp(raw_ts): sentinel += 1; continue
            ts_info = _iso_to_epoch_and_tz(raw_ts) if raw_ts else None
            ts_ev: Optional[int] = None
            if ts_info is not None:
                ts_ev = ts_info[0]; ev_append(ts_ev); time_ev += 1
                if line_no == 1: peek_ts_t = ts_info
                if first_ts_t is None or (ts_ev, ts_info[1]) < (first_ts_t[0], first_ts_t[1]):
                    first_ts_t = ts_info
                    if peek_ts_t is None: peek_ts_t = ts_info

            step_type = data.get("type")
            if not first_msg and step_type == "USER_INPUT": first_msg = _clean_user_snippet(data.get("content"))
            if step_type != "PLANNER_RESPONSE" and step_type != "CHECKPOINT": continue
            is_cp = 1 if step_type == "CHECKPOINT" else 0

            raw_idx = data.get("step_index")
            has_idx = type(raw_idx) is int and raw_idx >= 0
            model_str = str(data.get("model") or "").strip()
            if model_str and not model_str.startswith("<"): last_known_model = model_str
            elif has_idx and raw_idx in db_step_model: model_str = last_known_model = db_step_model[raw_idx]
            elif last_known_model: model_str = last_known_model
            if ts_ev is not None and model_str and not model_str.startswith("<"): model_events.append((ts_ev, classify_model(model_str)))

            inp, out = _nonneg_int(data.get("input_tokens")), _nonneg_int(data.get("output_tokens"))
            cr = _nonneg_int(data["cache_read_tokens"] if "cache_read_tokens" in data else data.get("cache_read"))
            cw = _nonneg_int(data["cache_write_tokens"] if "cache_write_tokens" in data else data.get("cache_write"))
            if not (inp or out or cr or cw):
                mu = data.get("modelUsage") if "modelUsage" in data else data.get("model_usage")
                if type(mu) is dict:
                    inp = _nonneg_int(mu["inputTokens"] if "inputTokens" in mu else mu.get("input_tokens"))
                    out = _nonneg_int(mu["outputTokens"] if "outputTokens" in mu else mu.get("output_tokens"))
                    cr = _nonneg_int(mu["cacheReadTokens"] if "cacheReadTokens" in mu else (mu["cache_read_tokens"] if "cache_read_tokens" in mu else mu.get("cache_read")))
                    cw = _nonneg_int(mu["cacheWriteTokens"] if "cacheWriteTokens" in mu else (mu["cache_write_tokens"] if "cache_write_tokens" in mu else mu.get("cache_write")))
                    if not model_str:
                        mm = str(mu.get("model") or "").strip()
                        if mm and not mm.startswith("<"): model_str = last_known_model = mm
            sqlite_supp = 0
            if has_idx and raw_idx in db_step_cw and db_step_cw[raw_idx] > cw: cw = db_step_cw[raw_idx]; sqlite_supp = 1
            if not (inp or out or cr or cw): continue

            if ts_ev is not None:
                no_ts = 0
                if not (ld_s <= ts_ev < ld_e): ld_s, ld_e, ld_key, _, _ = _local_day_bracket(ts_ev)
                day_key = ld_key
                counters = counters_by_day.get(day_key)
                if counters is None: counters = [0, 0, 0, 0]; counters_by_day[day_key] = counters
            else:
                no_ts = 1; null_ts += 1
                day_key = _local_day_bracket(first_ts_t[0])[2] if first_ts_t is not None else "unknown"
                counters = counters_no_ts
            counters[0] += 1

            if has_idx:
                prev = seen_steps.get(raw_idx)
                if prev is not None:
                    ni, no, ncw, ncr = max(inp, prev[2]), max(out, prev[3]), max(cw, prev[4]), max(cr, prev[5])
                    if ni != prev[2] or no != prev[3] or ncw != prev[4] or ncr != prev[5]:
                        prev[2], prev[3], prev[4], prev[5] = ni, no, ncw, ncr; counters[3] += 1
                    if not prev[1] and model_str: prev[1] = model_str
                    if prev[6] and not no_ts:  # CE-10 fix
                        prev[0], prev[6] = day_key, 0
                        if counters_no_ts[1] > 0: counters_no_ts[1] -= 1
                        counters[1] += 1
                    if sqlite_supp: prev[7] = 1
                    if is_cp: prev[8] = 1
                    continue
                counters[1] += 1; seen_steps[raw_idx] = [day_key, model_str, inp, out, cw, cr, no_ts, sqlite_supp, is_cp]
            else:
                counters[1] += 1; counters[2] += 1; unindexed.append([day_key, model_str, inp, out, cw, cr, no_ts]); sqlite_unidx += sqlite_supp
                if is_cp: cp_unidx_recs.append((day_key, no_ts))
    except OSError:
        ok = False

    agg: Dict[str, Dict[str, List[int]]] = {}; agg_no_ts: Dict[str, Dict[str, List[int]]] = {}; steps_out: Dict[str, List[Any]] = {}
    ordered_steps: List[List[Any]] = []; cp_steps: List[int] = []; cp_by_day: Dict[str, int] = {}; cp_no_ts = 0
    sqlite_tot = sqlite_unidx
    for idx_int in sorted(seen_steps):
        r = seen_steps[idx_int]
        sqlite_tot += r[7]; rec7 = r[:7]; steps_out[str(idx_int)] = rec7; ordered_steps.append(rec7)
        if r[8]:
            cp_steps.append(idx_int)
            if r[6]: cp_no_ts += 1
            else: cp_by_day[r[0]] = cp_by_day.get(r[0], 0) + 1
    if unindexed: ordered_steps.extend(unindexed)
    for dk_u, no_ts_u in cp_unidx_recs:
        if no_ts_u: cp_no_ts += 1
        else: cp_by_day[dk_u] = cp_by_day.get(dk_u, 0) + 1
    for r in ordered_steps:
        b = (agg_no_ts if r[6] else agg).setdefault(r[0], {})
        s = b.get(r[1])
        if s is None: b[r[1]] = [r[2], r[3], r[4], r[5], 1]
        else: s[0] += r[2]; s[1] += r[3]; s[2] += r[4]; s[3] += r[5]; s[4] += 1
    cliffs, cliffs_no_ts = _compute_cache_cliffs(ordered_steps)

    time_ivs: List[List[Any]] = []
    if events:
        events.sort()
        merged = _gap_merge([(t, t) for t in events], _GAP_MINUTES * 60)
        counts: List[Dict[str, int]] = [{} for _ in merged]
        model_events.sort(); mi = 0
        for ep, cls in model_events:
            while merged[mi][1] < ep: mi += 1
            counts[mi][cls] = counts[mi].get(cls, 0) + 1
        time_ivs = [[a, b, counts[i]] for i, (a, b) in enumerate(merged)]

    return {
        "conv_id": conv_id, "peek_ts": _format_iso_from_epoch(*peek_ts_t) if peek_ts_t else None,
        "first_msg": first_msg, "first_ts": _format_iso_from_epoch(*first_ts_t) if first_ts_t else None,
        "agg": agg, "agg_no_ts": agg_no_ts, "cliffs": cliffs, "cliffs_no_ts": cliffs_no_ts,
        "cp_steps": cp_steps, "cp_by_day": cp_by_day, "cp_no_ts": cp_no_ts,
        "steps": steps_out, "unindexed": unindexed,
        "counters_by_day": counters_by_day, "counters_no_ts": counters_no_ts,
        "skipped_lines": skipped, "sentinel_ts_lines": sentinel, "sqlite_supplemented_steps": sqlite_tot,
        "prefiltered_lines": prefiltered, "null_ts_lines": null_ts, "time": time_ivs, "time_event_lines": time_ev,
    }, ok

# --- Merging, active-time builder (CE-09), & scanner (CE-08) ---
def _accumulate_day_models(sdata: Dict[str, Any], day_key: str, models: Dict[str, List[int]]) -> None:
    daily, s_models = sdata["daily_models"][day_key], sdata["models"]
    for model_str, s in models.items():
        cls, rates = classify_model(model_str), _RATE_CACHE.get(model_str)
        if rates is None or len(_LITELLM_RAW) != _RATE_CACHE_LEN: rates = _resolved_rates(model_str)
        cost = s[0] * rates[0] + s[1] * rates[1] + s[2] * rates[2] + s[3] * rates[3]
        for tgt in (s_models[cls], daily[cls]):
            tgt["input_tokens"] += s[0]; tgt["output_tokens"] += s[1]
            tgt["cache_write"] += s[2]; tgt["cache_read"] += s[3]; tgt["messages"] += s[4]; tgt["cost"] += cost

def _merge_time_triples(triples: List[Tuple[int, int, Dict[str, int]]], gap: int, use_max: bool = False) -> List[List[Any]]:
    merged: List[List[Any]] = []
    for a, b, c in sorted(triples, key=lambda t: (t[0], t[1])):
        if merged and a - merged[-1][1] <= gap:
            if b > merged[-1][1]: merged[-1][1] = b
            mc = merged[-1][2]
            for cls, n in c.items(): mc[cls] = max(mc.get(cls, 0), n) if use_max else (mc.get(cls, 0) + n)
        else: merged.append([a, b, dict(c)])
    return merged

def _ingest_entry_meta(sdata: Dict[str, Any], entry: Dict[str, Any], start_str: str, end_str: str, parse_first_ts: bool, add_unique: bool) -> Tuple[int, int, int]:
    if not sdata["first_msg"] and entry["first_msg"]: sdata["first_msg"] = entry["first_msg"]
    if parse_first_ts and entry["first_ts"]:
        etd = parse_iso_ts(entry["first_ts"])
        if etd is not None and (sdata["first_ts"] is None or etd < sdata["first_ts"]): sdata["first_ts"] = etd
    raw_c = null_c = upg_c = uniq_c = 0
    for dk, c in entry["counters_by_day"].items():
        if start_str <= dk < end_str: raw_c += c[0]; uniq_c += c[1]; null_c += c[2]; upg_c += c[3]
    cn = entry["counters_no_ts"]
    raw_c += cn[0]; uniq_c += cn[1]; null_c += cn[2]; upg_c += cn[3]
    for k in _COMMON_STAT_KEYS: _SCAN_STATS[k] += entry[k]
    if add_unique:
        _SCAN_STATS["raw_usage_lines"] += raw_c; _SCAN_STATS["unique_messages"] += uniq_c
        _SCAN_STATS["null_msg_id_lines"] += null_c; _SCAN_STATS["usage_upgraded_lines"] += upg_c
    return raw_c, null_c, upg_c

def _accumulate_day_cliffs(sdata: Dict[str, Any], day_key: str, model_cliffs: Dict[str, List[int]]) -> None:
    dmap = sdata["daily_cliffs"]
    if dmap is None: dmap = {}; sdata["daily_cliffs"] = dmap
    dc = dmap.get(day_key)
    if dc is None: dc = [0, 0.0]; dmap[day_key] = dc
    for model_str, rec in model_cliffs.items():
        cnt, ex_tok = rec[0], rec[1]
        if cnt <= 0: continue
        rates = _RATE_CACHE.get(model_str)
        if rates is None or len(_LITELLM_RAW) != _RATE_CACHE_LEN: rates = _resolved_rates(model_str)
        diff = rates[0] - rates[3]
        cost = (ex_tok * diff) if (ex_tok > 0 and diff > 0.0) else 0.0
        sdata["cache_cliffs"] += cnt; sdata["cache_cliff_cost"] += cost
        dc[0] += cnt; dc[1] += cost

def _new_session(finfo: Dict[str, Any]) -> Dict[str, Any]:
    return {"surface": finfo["surface"], "project": finfo["project"], "first_msg": "", "first_ts": None,
            "models": defaultdict(empty_usage), "daily_models": defaultdict(lambda: defaultdict(empty_usage)),
            "cache_cliffs": 0, "cache_cliff_cost": 0.0, "daily_cliffs": None}

def _merge_single_entry(sessions: Dict[str, Dict[str, Any]], finfo: Dict[str, Any], entry: Dict[str, Any], start_str: str, end_str: str, parse_first_ts: bool = True) -> None:
    sid = finfo["conv_id"]
    sdata = sessions.get(sid)
    if sdata is None: sdata = _new_session(finfo); sessions[sid] = sdata
    _ingest_entry_meta(sdata, entry, start_str, end_str, parse_first_ts, add_unique=True)
    for dk, models in entry["agg"].items():
        if start_str <= dk < end_str: _accumulate_day_models(sdata, dk, models)
    agg_nt = entry["agg_no_ts"]
    if agg_nt:
        for dk, models in agg_nt.items():
            if dk == "unknown" or (start_str <= dk < end_str): _accumulate_day_models(sdata, dk, models)
    cl = entry.get("cliffs")
    if cl:
        for dk, mc in cl.items():
            if start_str <= dk < end_str: _accumulate_day_cliffs(sdata, dk, mc)
    cl_nt = entry.get("cliffs_no_ts")
    if cl_nt:
        for dk, mc in cl_nt.items():
            if dk == "unknown" or (start_str <= dk < end_str): _accumulate_day_cliffs(sdata, dk, mc)
    cp_r = entry.get("cp_no_ts", 0)
    cpbd = entry.get("cp_by_day")
    if cpbd:
        for dk, c in cpbd.items():
            if start_str <= dk < end_str: cp_r += c
    if cp_r: _SCAN_STATS["checkpoint_steps"] += cp_r

def _merge_multi_surface_conv(sessions: Dict[str, Dict[str, Any]], items: List[Tuple[Dict[str, Any], Dict[str, Any]]], start_str: str, end_str: str, parse_first_ts: bool = True) -> None:
    sdata = _new_session(items[0][0]); sessions[items[0][0]["conv_id"]] = sdata
    merged_steps: Dict[str, List[Any]] = {}; unindexed_all: List[List[Any]] = []; cp_step_set: Set[int] = set()
    raw_r = null_r = upg_r = 0
    for _, entry in items:
        rc, nc, uc = _ingest_entry_meta(sdata, entry, start_str, end_str, parse_first_ts, add_unique=False)
        raw_r += rc; null_r += nc; upg_r += uc
        cp_step_set.update(entry.get("cp_steps", ()))
        for sidx, srec in entry["steps"].items():
            prev = merged_steps.get(sidx)
            if prev is None: merged_steps[sidx] = list(srec)
            else:
                nv = [max(prev[2], srec[2]), max(prev[3], srec[3]), max(prev[4], srec[4]), max(prev[5], srec[5])]
                if nv != prev[2:6]:
                    prev[2:6] = nv
                    if start_str <= prev[0] < end_str or prev[6]: upg_r += 1
                if not prev[1] and srec[1]: prev[1] = srec[1]
                if prev[6] and not srec[6]: prev[0], prev[6] = srec[0], 0  # CE-10 fix
        unindexed_all.extend(entry["unindexed"])
    ordered_merged = [merged_steps[k] for k in sorted(merged_steps, key=lambda x: int(x) if x.isdigit() else 1 << 60)] + unindexed_all
    agg_m: Dict[str, Dict[str, List[int]]] = {}; uniq_r = 0
    for dk, ms, inp, out, cw, cr, no_ts in ordered_merged:
        if not ((start_str <= dk < end_str) or (no_ts and dk == "unknown")): continue
        uniq_r += 1
        b = agg_m.setdefault(dk, {}); s = b.get(ms)
        if s is None: b[ms] = [inp, out, cw, cr, 1]
        else: s[0] += inp; s[1] += out; s[2] += cw; s[3] += cr; s[4] += 1
    for dk, models in agg_m.items(): _accumulate_day_models(sdata, dk, models)
    m_cliffs, m_cliffs_no_ts = _compute_cache_cliffs(ordered_merged)
    for dk, mc in m_cliffs.items():
        if start_str <= dk < end_str: _accumulate_day_cliffs(sdata, dk, mc)
    for dk, mc in m_cliffs_no_ts.items():
        if dk == "unknown" or (start_str <= dk < end_str): _accumulate_day_cliffs(sdata, dk, mc)
    cp_r = 0
    for idx_int in cp_step_set:
        srec = merged_steps.get(str(idx_int))
        if srec is not None and ((start_str <= srec[0] < end_str) or (srec[6] and srec[0] == "unknown")): cp_r += 1
    _SCAN_STATS["checkpoint_steps"] += cp_r
    _SCAN_STATS["raw_usage_lines"] += raw_r; _SCAN_STATS["unique_messages"] += uniq_r
    _SCAN_STATS["null_msg_id_lines"] += null_r; _SCAN_STATS["usage_upgraded_lines"] += upg_r

def _build_time_days(time_triples: List[Tuple[int, int, Dict[str, int]]], start_str: str, end_str: str) -> Dict[str, Dict[str, Any]]:
    _sync_local_tz_cache()
    s_day = _days_from_civil(int(start_str[0:4]), int(start_str[5:7]), int(start_str[8:10]))
    e_day = _days_from_civil(int(end_str[0:4]), int(end_str[5:7]), int(end_str[8:10]))
    days: Dict[str, Dict[str, Any]] = {f"{y:04d}-{mo:02d}-{d:02d}": {"intervals": [], "total_seconds": 0} for y, mo, d in (_civil_from_days(z) for z in range(s_day, e_day))}
    if not time_triples: return days
    day_pieces: Dict[str, List[List[Any]]] = {}; day_utc_secs: Dict[str, int] = {}
    cur_s = cur_e = -1; cur_key, cur_dst = "", True
    for s_ep, e_ep, cnt in _merge_time_triples(time_triples, _GAP_MINUTES * 60):
        mdl = _dominant_model(cnt)
        if not (not cur_dst and cur_s <= s_ep and e_ep <= cur_e):
            cur_s, cur_e, cur_key, _, cur_dst = _local_day_bracket(s_ep)
        if not cur_dst and cur_s <= s_ep and e_ep <= cur_e:
            if cur_key in days:
                day_pieces.setdefault(cur_key, []).append([s_ep - cur_s, e_ep - cur_s, mdl])
                day_utc_secs[cur_key] = day_utc_secs.get(cur_key, 0) + (e_ep - s_ep)
            continue
        for dk, ws, we, dur in _split_epoch_interval_by_local_day(s_ep, e_ep):
            if dk in days:
                day_pieces.setdefault(dk, []).append([ws, we, mdl])
                day_utc_secs[dk] = day_utc_secs.get(dk, 0) + dur
    for dk, pieces in day_pieces.items():
        if len(pieces) > 1: pieces.sort(key=lambda p: (p[0], p[1]))
        union: List[List[Any]] = []
        for s, e, mdl in pieces:
            if union and s <= union[-1][1]:
                if e > union[-1][1]: union[-1][1] = e
                if union[-1][2] is None: union[-1][2] = mdl
            else: union.append([s, e, mdl])
        days[dk]["intervals"], days[dk]["total_seconds"] = union, day_utc_secs[dk]
    return days

def _discover_files(
    surfaces: List[Tuple[str, Path, Optional[Path]]], start_epoch: float, end_epoch: float, end_utc_ep: int,
    workspace_map: Dict[str, str], proj_l: str, use_cache: bool, cache_files: Dict[str, Any],
) -> Tuple[List[Dict[str, Any]], Set[str], int, Tuple[Any, ...]]:
    all_files: List[Dict[str, Any]] = []; seen_paths: Set[str] = set(); sig_parts: List[Any] = []; skipped_pb = 0
    is_reg, os_stat, tail = _stat.S_ISREG, os.stat, "/.system_generated/logs/transcript.jsonl"
    for sname, bdir, croot in surfaces:
        t_convs: Set[str] = set(); db_map: Dict[str, Tuple[str, int, int]] = {}; wal_map: Dict[str, Tuple[int, int]] = {}; pb_stems: List[str] = []
        if croot is not None:
            with suppress(OSError):
                with os.scandir(croot) as it:
                    for de in it:
                        nm = de.name
                        if nm.endswith(".db"):
                            with suppress(OSError):
                                if de.is_file(): dst = de.stat(); db_map[nm[:-3]] = (de.path, dst.st_mtime_ns, dst.st_size)
                        elif nm.endswith(".db-wal"):
                            with suppress(OSError): wst = de.stat(); wal_map[nm[:-7]] = (wst.st_mtime_ns, wst.st_size)
                        elif nm.endswith(".pb"): pb_stems.append(nm[:-3])
        try:
            with os.scandir(bdir) as it:
                for cde in it:
                    if not cde.is_dir(): continue
                    cid, pstr = cde.name, cde.path + tail
                    try: st = os_stat(pstr)
                    except OSError: continue
                    if st.st_size == 0 or not is_reg(st.st_mode): continue
                    t_convs.add(cid); seen_paths.add(pstr)
                    proj = workspace_map.get(cid, sname)
                    if proj_l and proj_l not in proj.lower() and proj_l not in sname.lower() and proj_l not in cid.lower(): continue
                    if st.st_mtime < start_epoch: continue
                    dbi = db_map.get(cid)
                    if dbi is not None:
                        wi = wal_map.get(cid)
                        db_p, db_sig = dbi[0], [dbi[1], dbi[2], wi[0], wi[1]] if wi else [dbi[1], dbi[2], 0, 0]
                    else:
                        db_p, db_sig = None, [0, 0, 0, 0]
                    ce = cache_files.get(pstr) if use_cache else None
                    if ce is not None and not (ce["mtime_ns"] == st.st_mtime_ns and ce["size"] == st.st_size and ce["db_sig"] == db_sig):
                        ce = None
                    bt = getattr(st, "st_birthtime", None)
                    if (bt is None or bt > end_epoch) and ce is not None and ce.get("first_ts"):
                        ft = _iso_to_epoch_and_tz(ce["first_ts"])
                        if ft is not None and ft[0] >= end_utc_ep: continue
                    all_files.append({"path_str": pstr, "conv_id": cid, "surface": sname, "project": proj, "db_path_str": db_p,
                                      "db_sig": db_sig, "mtime_ns": st.st_mtime_ns, "size": st.st_size, "cache_entry": ce})
                    sig_parts.append((pstr, st.st_mtime_ns, st.st_size, tuple(db_sig)))
        except OSError:
            continue
        skipped_pb += sum(1 for stem in pb_stems if stem not in t_convs)
    sig_parts.sort(); sig_parts.append(skipped_pb)
    return all_files, seen_paths, skipped_pb, tuple(sig_parts)

def scan_sessions(
    start_dt: datetime, end_dt: datetime, project_filter: Optional[str] = None, use_cache: bool = True,
    data_dirs: Optional[List[Path]] = None, load_workspaces: bool = True, parse_first_ts: bool = True,
    _pre: Optional[Tuple[Any, ...]] = None,
) -> Tuple[Dict[str, Dict[str, Any]], Dict[str, Dict[str, Any]]]:
    global _CACHE_ACTIVE
    _sync_local_tz_cache()
    for k in _SCAN_STATS: _SCAN_STATS[k] = 0
    midnight = datetime.min.time()
    use_cache = use_cache and start_dt.tzinfo is None and end_dt.tzinfo is None and start_dt.time() == midnight and end_dt.time() == midnight
    _CACHE_ACTIVE = use_cache
    start_str, end_str = f"{start_dt.year:04d}-{start_dt.month:02d}-{start_dt.day:02d}", f"{end_dt.year:04d}-{end_dt.month:02d}-{end_dt.day:02d}"

    if _pre is not None:
        cache_files, surfaces, all_files, seen_paths, skipped_pb = _pre
    else:
        cache_files = _load_scan_cache() if use_cache else {}
        surfaces = resolve_surface_roots(data_dirs)
        ws_map = _load_workspace_map(data_dirs) if (load_workspaces or project_filter) else {}
        all_files, seen_paths, skipped_pb, _ = _discover_files(
            surfaces, start_dt.timestamp(), end_dt.timestamp(), int(end_dt.astimezone(timezone.utc).timestamp()),
            ws_map, project_filter.lower() if project_filter else "", use_cache, cache_files,
        )
    _SCAN_STATS["skipped_encrypted_pb"] = skipped_pb

    cache_dirty = False
    parsed_by_conv: Dict[str, List[Tuple[Dict[str, Any], Dict[str, Any]]]] = defaultdict(list)
    for fi in all_files:
        ent = fi["cache_entry"]
        if ent is not None:
            _SCAN_STATS["cache_hit_files"] += 1
        else:
            ent, ok = parse_file(Path(fi["path_str"]), fi["conv_id"], Path(fi["db_path_str"]) if fi["db_path_str"] else None)
            if use_cache: _SCAN_STATS["cache_miss_files"] += 1
            if not ok: _SCAN_STATS["files_failed"] += 1
            elif use_cache:
                ent["mtime_ns"], ent["size"], ent["db_sig"] = fi["mtime_ns"], fi["size"], fi["db_sig"]
                cache_files[fi["path_str"]] = ent; cache_dirty = True
        parsed_by_conv[fi["conv_id"]].append((fi, ent))

    if use_cache:
        scoped = tuple(str(r).rstrip(os.sep) + os.sep for _, b, c in surfaces for r in (b, c) if r is not None) if data_dirs is not None else ()
        stale = [k for k in cache_files if k not in seen_paths and (not scoped or k.startswith(scoped))]
        if stale:
            for k in stale: del cache_files[k]
            _SCAN_STATS["cache_pruned_files"] = len(stale); cache_dirty = True
        if cache_dirty: _write_scan_cache(cache_files)

    sessions: Dict[str, Dict[str, Any]] = {}; time_triples: List[Tuple[int, int, Dict[str, int]]] = []
    for items in parsed_by_conv.values():
        if len(items) == 1:
            _merge_single_entry(sessions, items[0][0], items[0][1], start_str, end_str, parse_first_ts=parse_first_ts)
            time_triples.extend((s, e, c) for s, e, c in items[0][1]["time"])
        else:
            _merge_multi_surface_conv(sessions, items, start_str, end_str, parse_first_ts=parse_first_ts)
            civs = [(s, e, c) for _, ent in items for s, e, c in ent["time"]]
            if civs:
                time_triples.extend((a, b, c) for a, b, c in _merge_time_triples(civs, _GAP_MINUTES * 60, use_max=True))
    return {sid: s for sid, s in sessions.items() if any(u["messages"] > 0 for u in s["models"].values())}, _build_time_days(time_triples, start_str, end_str)

# --- Output formatters ---
def _safe_cost(c: float) -> float:
    return round(c, 4) if math.isfinite(c) else 0.0

def _format_models(mmap: Dict[str, Dict[str, Any]]) -> Tuple[Dict[str, Any], float]:
    out: Dict[str, Any] = {}; tot = 0.0
    for mc in MODEL_CLASSES:
        mu = mmap.get(mc)
        if mu is not None:
            tot += mu["cost"]; out[mc] = {**mu, "cost": _safe_cost(mu["cost"])}
    return out, tot

def _format_top_workspaces(ws_map: Dict[str, List[Any]], limit: int = 5) -> List[Dict[str, Any]]:
    ranked = sorted(
        ((name, rec) for name, rec in ws_map.items() if rec[2] > 0 and (rec[0] > 0.0 or rec[1] > 0)),
        key=lambda kv: (-kv[1][0], -kv[1][1], -kv[1][2], kv[0]),
    )
    return [{"name": name, "cost": _safe_cost(rec[0]), "tokens": rec[1], "sessions": rec[2]} for name, rec in ranked[:limit]]

def build_json_payload(sessions: Dict[str, Dict[str, Any]], include_sessions: bool = True, time_days: Optional[Dict[str, Dict[str, Any]]] = None) -> Dict[str, Any]:
    res: Dict[str, Any] = {
        "script_version": __version__, "pricing_source": _PRICING_SOURCE,
        "model_pricing": {mc: {k: (v if math.isfinite(v) else 0.0) for k, v in p.items()} for mc, p in MODEL_PRICING.items()},
        "totals_by_model": {}, "grand_total_cost": 0.0,
        "cache_cliffs": 0, "cache_cliff_cost": 0.0, "workspaces": [],
    }
    if include_sessions: res["sessions"] = []
    grand: Dict[str, Dict[str, Any]] = defaultdict(empty_usage)
    days: Dict[str, Dict[str, Dict[str, Any]]] = defaultdict(lambda: defaultdict(empty_usage))
    day_cliffs: Dict[str, List[Any]] = {}
    ws_totals: Dict[str, List[Any]] = {}
    day_ws: Dict[str, Dict[str, List[Any]]] = {}
    home_clean = str(Path.home()).rstrip("/")
    ws_name_cache: Dict[str, str] = {}
    total_cliffs = 0; total_cliff_cost = 0.0
    for sid, sd in sessions.items():
        proj_raw = sd.get("project", "")
        ws_name = ws_name_cache.get(proj_raw)
        if ws_name is None:
            ws_name = _workspace_display_name(proj_raw, home_clean)
            ws_name_cache[proj_raw] = ws_name
        s_cost_acc = 0.0; s_tok_acc = 0
        for dk, dm in sd.get("daily_models", {}).items():
            d_cost = 0.0; d_tok = 0
            for mc, mu in dm.items():
                add_usage(days[dk][mc], mu)
                d_cost += mu["cost"]
                d_tok += mu["input_tokens"] + mu["output_tokens"] + mu["cache_write"] + mu["cache_read"]
            if d_tok > 0 or d_cost > 0.0:
                dmap = day_ws.get(dk)
                if dmap is None: day_ws[dk] = {ws_name: [d_cost, d_tok, 1]}
                else:
                    dw = dmap.get(ws_name)
                    if dw is None: dmap[ws_name] = [d_cost, d_tok, 1]
                    else: dw[0] += d_cost; dw[1] += d_tok; dw[2] += 1
        sdc = sd.get("daily_cliffs")
        if sdc:
            for dk, dc in sdc.items():
                cur_dc = day_cliffs.get(dk)
                if cur_dc is None: day_cliffs[dk] = [dc[0], dc[1]]
                else: cur_dc[0] += dc[0]; cur_dc[1] += dc[1]
        for mc, mu in sd["models"].items():
            add_usage(grand[mc], mu)
            s_cost_acc += mu["cost"]
            s_tok_acc += mu["input_tokens"] + mu["output_tokens"] + mu["cache_write"] + mu["cache_read"]
        if s_tok_acc > 0 or s_cost_acc > 0.0:
            wt = ws_totals.get(ws_name)
            if wt is None: ws_totals[ws_name] = [s_cost_acc, s_tok_acc, 1]
            else: wt[0] += s_cost_acc; wt[1] += s_tok_acc; wt[2] += 1
        sc_cnt = sd.get("cache_cliffs", 0); sc_cost = sd.get("cache_cliff_cost", 0.0)
        total_cliffs += sc_cnt; total_cliff_cost += sc_cost
        if include_sessions:
            s_mods, s_cost = _format_models(sd["models"])
            res["sessions"].append({"session_id": sid, "surface": sd.get("surface", ""), "project": sd["project"],
                                    "first_message": sd["first_msg"], "timestamp": sd["first_ts"].isoformat() if sd["first_ts"] else None,
                                    "models": s_mods, "total_cost": _safe_cost(s_cost),
                                    "cache_cliffs": sc_cnt, "cache_cliff_cost": _safe_cost(sc_cost)})
    res["totals_by_model"], total_cost = _format_models(grand)
    res["grand_total_cost"] = _safe_cost(total_cost)
    res["cache_cliffs"] = total_cliffs
    res["cache_cliff_cost"] = _safe_cost(total_cliff_cost)
    res["workspaces"] = _format_top_workspaces(ws_totals)
    daily_out: Dict[str, Any] = {}
    for dk in sorted(days):
        m, c = _format_models(days[dk])
        dc = day_cliffs.get(dk)
        daily_out[dk] = {
            "models": m, "total_cost": _safe_cost(c),
            "cache_cliffs": dc[0] if dc else 0,
            "cache_cliff_cost": _safe_cost(dc[1]) if dc else 0.0,
            "workspaces": _format_top_workspaces(day_ws.get(dk, {})),
        }
    res["daily_breakdown"] = daily_out
    if time_days is not None: res["time"] = {"gap_minutes": _GAP_MINUTES, "days": time_days}
    res["diagnostics"] = scan_diagnostics()
    return res

def print_json(sessions: Dict[str, Dict[str, Any]], include_sessions: bool = True, time_days: Optional[Dict[str, Dict[str, Any]]] = None) -> None:
    print(json.dumps(build_json_payload(sessions, include_sessions=include_sessions, time_days=time_days), ensure_ascii=False, default=str, allow_nan=False, separators=(",", ":")))

def _print_model_rows(model_map: Dict[str, Dict[str, Any]]) -> None:
    for mc in MODEL_CLASSES:
        mu = model_map.get(mc)
        if mu is not None:
            print(f"   {EMOJI[mc]} {mc:<9} steps:{mu['messages']:>4}  in:{fmt(mu['input_tokens']):>8}  out:{fmt(mu['output_tokens']):>8}  cache_r:{fmt(mu['cache_read']):>8}  cache_w:{fmt(mu['cache_write']):>8}  ${mu['cost']:.2f}")

def _print_grouped(groups: Dict[str, Dict[str, Dict[str, Any]]], title: str, icon: str) -> None:
    print(f"{'=' * 100}\n{title}\n{'=' * 100}")
    gc, ga = 0.0, {"input_tokens": 0, "output_tokens": 0, "cache_write": 0, "cache_read": 0, "messages": 0, "total": 0}
    for key in sorted(groups):
        c, agg = sum(u["cost"] for u in groups[key].values()), aggregate_group(groups[key]); gc += c
        for k in ga: ga[k] += agg[k]
        print(f"\n{icon} {key}  💰${c:.2f}\n   steps:{agg['messages']}  in:{fmt(agg['input_tokens'])}  out:{fmt(agg['output_tokens'])}  cache_r:{fmt(agg['cache_read'])}  cache_w:{fmt(agg['cache_write'])}  total:{fmt(agg['total'])}")
        _print_model_rows(groups[key])
    print(f"\n{'=' * 100}\n📋 Total: steps:{fmt_full(ga['messages'])}  in:{fmt(ga['input_tokens'])}  out:{fmt(ga['output_tokens'])}  cache_r:{fmt(ga['cache_read'])}  cache_w:{fmt(ga['cache_write'])}  total:{fmt(ga['total'])}\n💰 API-Equivalent Total: ${gc:.2f}\n{pricing_source_line()}")
    dl = diagnostics_line()
    if dl: print(dl)

def print_detail(sessions: Dict[str, Dict[str, Any]], range_label: str) -> None:
    print(f"{'=' * 115}\n📊 Google Antigravity Token Usage — {range_label}\n{'=' * 115}")
    grand: Dict[str, Dict[str, Any]] = defaultdict(empty_usage)
    for sid, sd in sorted(sessions.items(), key=lambda x: str(x[1].get("first_ts") or "")):
        ds = sd["first_ts"].strftime("%m/%d %H:%M") if sd["first_ts"] else "N/A"
        print(f"\n🔹 {ds}  {sd['project']}/{sid[:8]}  💰${sum(u['cost'] for u in sd['models'].values()):.2f}\n   「{sd['first_msg'] or '-'}」")
        for mc in MODEL_CLASSES:
            if mc in sd["models"]: add_usage(grand[mc], sd["models"][mc])
        _print_model_rows(sd["models"])
    print(f"\n{'=' * 115}\n📋 Totals by Model Class\n{'=' * 115}")
    tot_tok, tot_cost = 0, 0.0
    for mc in MODEL_CLASSES:
        mu = grand.get(mc)
        if mu is None: continue
        c = mu["cost"]; tot_cost += c; p = MODEL_PRICING.get(mc)
        note = f"(Input ${p['input']}/M, Output ${p['output']}/M, CacheR ${p['cache_read']}/M)" if p else "(Per-model API-equivalent rate)"
        tot_tok += mu["input_tokens"] + mu["output_tokens"] + mu["cache_write"] + mu["cache_read"]
        print(f"\n{EMOJI[mc]} {mc.upper()}  {note}\n   Steps:          {fmt_full(mu['messages'])}\n   Input:          {fmt_full(mu['input_tokens'])}\n   Output:         {fmt_full(mu['output_tokens'])}\n   Cache Write:    {fmt_full(mu['cache_write'])}\n   Cache Read:     {fmt_full(mu['cache_read'])}\n   Est. Cost:      ${c:.2f}")
    print(f"\n{'=' * 115}\n🔢 Total Tokens (incl. cache): {fmt_full(tot_tok)}\n💰 API-Equivalent Cost Est.:   ${tot_cost:.2f}\n{'=' * 115}\n{pricing_source_line()}")
    dl = diagnostics_line()
    if dl: print(dl)
    print("⚠️  Costs are API-equivalent estimates; Antigravity plans bill via quota windows & AI Credits.")

def print_by_project(sessions: Dict[str, Dict[str, Any]], range_label: str) -> None:
    projs: Dict[str, Dict[str, Dict[str, Any]]] = defaultdict(lambda: defaultdict(empty_usage))
    for sd in sessions.values():
        for mc, mu in sd["models"].items(): add_usage(projs[sd["project"]][mc], mu)
    _print_grouped(projs, f"📊 Antigravity Usage by Workspace/Surface — {range_label}", "📁")

def print_by_day(sessions: Dict[str, Dict[str, Any]], range_label: str) -> None:
    days: Dict[str, Dict[str, Dict[str, Any]]] = defaultdict(lambda: defaultdict(empty_usage))
    for sd in sessions.values():
        for dk, dm in sd.get("daily_models", {}).items():
            for mc, mu in dm.items(): add_usage(days[dk][mc], mu)
    _print_grouped(days, f"📊 Antigravity Daily Usage — {range_label}", "📅")

# --- Fast CLI argument parser & persistent NDJSON --server ---
class _Args:
    __slots__ = ("range", "data_dir", "cache_dir", "project", "by_project", "by_day", "json", "no_sessions", "no_cache", "offline", "gap_minutes", "time_year", "server")
    def __init__(self) -> None:
        self.range, self.data_dir, self.cache_dir, self.project = "week", None, None, None
        self.by_project = self.by_day = self.json = self.no_sessions = self.no_cache = self.offline = self.server = False
        self.gap_minutes, self.time_year = DEFAULT_GAP_MINUTES, None

_BOOL_FLAGS = {"--json": "json", "--no-sessions": "no_sessions", "--no-cache": "no_cache", "--offline": "offline", "--by-project": "by_project", "--by-day": "by_day", "--server": "server"}

def _parse_cli_args(argv: Optional[List[str]]) -> Any:
    raw = sys.argv[1:] if argv is None else list(argv)
    a, i, n = _Args(), 0, len(raw)
    try:
        while i < n:
            tok = raw[i]
            bf = _BOOL_FLAGS.get(tok)
            if bf is not None: setattr(a, bf, True)
            elif tok in ("--range", "--cache-dir", "--project") and i + 1 < n: i += 1; setattr(a, tok[2:].replace("-", "_"), raw[i])
            elif tok == "--data-dir" and i + 1 < n: i += 1; a.data_dir = (a.data_dir or []) + [raw[i]]
            elif tok == "--gap-minutes" and i + 1 < n: i += 1; a.gap_minutes = int(raw[i])
            elif tok == "--time-year" and i + 1 < n: i += 1; a.time_year = int(raw[i])
            else: raise ValueError("fallback")
            i += 1
        return a
    except ValueError:
        import argparse
        p = argparse.ArgumentParser(description="Analyze Google Antigravity token usage")
        for f, kw in (("--range", {"default": "week"}), ("--data-dir", {"action": "append", "default": None}), ("--cache-dir", {"default": None}),
                      ("--project", {"default": None}), ("--by-project", {"action": "store_true"}), ("--by-day", {"action": "store_true"}),
                      ("--json", {"action": "store_true"}), ("--no-sessions", {"action": "store_true"}), ("--no-cache", {"action": "store_true"}),
                      ("--offline", {"action": "store_true"}), ("--gap-minutes", {"type": int, "default": DEFAULT_GAP_MINUTES}),
                      ("--time-year", {"type": int, "default": None, "metavar": "YYYY"}), ("--server", {"action": "store_true"})):
            p.add_argument(f, **kw)
        return p.parse_args(raw)

def _year_time_payload(year: int, time_days: Dict[str, Dict[str, Any]]) -> Dict[str, Any]:
    return {"script_version": __version__, "year": year, "gap_minutes": _GAP_MINUTES, "days": {d: r["total_seconds"] for d, r in time_days.items()}}

def _handle_server_request(args: Any) -> Optional[str]:
    global _GAP_MINUTES
    if args.gap_minutes < 1: return None
    _GAP_MINUTES = args.gap_minutes; _init_cache_dir_from_env_or_arg(args.cache_dir)
    data_dirs = [Path(p) for p in args.data_dir] if args.data_dir else None
    use_cache = not args.no_cache; _sync_local_tz_cache()
    if args.time_year is not None:
        if not (1970 <= args.time_year <= 9998): return None
        start_dt, end_dt, need_ws, psig = datetime(args.time_year, 1, 1), datetime(args.time_year + 1, 1, 1), False, None
    else:
        load_pricing(offline=args.offline); start_dt, end_dt = resolve_range(args.range)
        need_ws, psig = True, (_PRICING_SOURCE, _MEM_PRICING_KEY, _RATE_CACHE_LEN)
    cache_files = _load_scan_cache() if use_cache else {}
    surfaces = resolve_surface_roots(data_dirs)
    ws_map, ws_sig = _load_workspace_map_with_sig(data_dirs) if (need_ws or args.project) else ({}, ())
    all_files, seen_paths, skipped_pb, fs_sig = _discover_files(
        surfaces, start_dt.timestamp(), end_dt.timestamp(), int(end_dt.astimezone(timezone.utc).timestamp()),
        ws_map, args.project.lower() if args.project else "", use_cache, cache_files,
    )
    rkey = (args.time_year, start_dt.toordinal(), end_dt.toordinal(), args.project, args.no_sessions, use_cache, _GAP_MINUTES, psig, _LOCAL_DAY_CACHE_TZ, tuple(str(p) for p in data_dirs) if data_dirs else None, ws_sig, fs_sig)
    if use_cache and all(f["cache_entry"] is not None for f in all_files):
        hit = _SERVER_RESP_CACHE.get(rkey)
        if hit is not None: return hit
    sessions, td = scan_sessions(start_dt, end_dt, project_filter=args.project, use_cache=use_cache, data_dirs=data_dirs,
                                 load_workspaces=need_ws, parse_first_ts=not args.no_sessions,
                                 _pre=(cache_files, surfaces, all_files, seen_paths, skipped_pb))
    payload = _year_time_payload(args.time_year, td) if args.time_year is not None else build_json_payload(sessions or {}, include_sessions=not args.no_sessions, time_days=td)
    line = json.dumps({"ok": True, "data": payload}, ensure_ascii=False, default=str, allow_nan=False, separators=(",", ":")) + "\n"
    if use_cache:
        if len(_SERVER_RESP_CACHE) > 32: _SERVER_RESP_CACHE.clear()
        _SERVER_RESP_CACHE[rkey] = line
    return line

def _run_server() -> int:
    stdout = sys.stdout
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line: continue
        try:
            req = _JSON_DECODE(line)
            out = _handle_server_request(_parse_cli_args(req)) if (type(req) is list and all(type(x) is str for x in req)) else None
            stdout.write(out if out is not None else '{"ok":false}\n')
        except (SystemExit, Exception): stdout.write('{"ok":false}\n')
        stdout.flush()
    return 0

def main(argv: Optional[List[str]] = None) -> int:
    args = _parse_cli_args(argv)
    if args.server: return _run_server()
    if args.gap_minutes < 1: print(f"Error: --gap-minutes must be >= 1 (got {args.gap_minutes})", file=sys.stderr); sys.exit(2)
    global _GAP_MINUTES
    _GAP_MINUTES = args.gap_minutes; _init_cache_dir_from_env_or_arg(args.cache_dir)
    data_dirs = [Path(p) for p in args.data_dir] if args.data_dir else None
    if args.time_year is not None:
        if not (1970 <= args.time_year <= 9998): print(f"Error: --time-year must be within 1970-9998 (got {args.time_year})", file=sys.stderr); sys.exit(2)
        y = args.time_year
        _, td = scan_sessions(datetime(y, 1, 1), datetime(y + 1, 1, 1), project_filter=args.project, use_cache=not args.no_cache, data_dirs=data_dirs, load_workspaces=False, parse_first_ts=False)
        print(json.dumps(_year_time_payload(y, td), ensure_ascii=False, allow_nan=False, separators=(",", ":"))); return 0
    load_pricing(offline=args.offline); start_dt, end_dt = resolve_range(args.range)
    rlbl = f"{start_dt.strftime('%Y/%m/%d')} ~ {(end_dt - timedelta(days=1)).strftime('%Y/%m/%d')}"
    parse_ts = (not args.json) or (not args.no_sessions)
    sessions, td = scan_sessions(start_dt, end_dt, project_filter=args.project, use_cache=not args.no_cache, data_dirs=data_dirs, load_workspaces=True, parse_first_ts=parse_ts)
    if not sessions:
        if args.json: print_json({}, include_sessions=not args.no_sessions, time_days=td)
        else:
            print(f"No Antigravity sessions found for range: {rlbl}")
            if args.project: print(f"  (with project filter: {args.project})")
        return 0
    if args.json: print_json(sessions, include_sessions=not args.no_sessions, time_days=td)
    elif args.by_project: print_by_project(sessions, rlbl)
    elif args.by_day: print_by_day(sessions, rlbl)
    else: print_detail(sessions, rlbl)
    return 0

if __name__ == "__main__":
    sys.exit(main())
