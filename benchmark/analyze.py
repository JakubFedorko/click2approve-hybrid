"""Aggregates a benchmark results folder produced by run.ps1.

Usage:  python analyze.py <results-dir> [--compare A,B]

Each sub-folder of <results-dir> is one experiment (realistic, stubbed, fanout, outage, soak,
highload) holding one folder per trial (run<N>-<arch>).

--compare selects the two architectures that are compared (default: original,hybrid). Architectures:
original, hybrid, hybridrp (the hybrid with the reliability patterns: transactional outbox and retry
with back-off). The default pair writes into <results-dir>; any other pair into <results-dir>/<A>-vs-<B>.

Outputs (written into <results-dir>, or <results-dir>/<A>-vs-<B>):
  trials.csv           one row per trial with every derived metric
  summary.csv          per experiment/metric/architecture: n, median, q1, q3, Mann-Whitney p, Cliff's delta
  capacity_curve.csv   per experiment/architecture/step: medians across runs
  fanout.csv           per architecture/approver count: medians across runs
  report.md            readable summary tables
  report.html          interactive charts + tables (for the recording)
  thesis/tables.tex    LaTeX tables in the thesis' table style
  thesis/figures.tex   pgfplots figures reading thesis/*.dat

Only the Python standard library is used.
"""

import csv
import itertools
import json
import math
import re
import statistics
import sys
from pathlib import Path

SLO_P95_MS = 500.0
DEFAULT_PAIR = ("original", "hybrid")
ARCHS = list(DEFAULT_PAIR)   # the compared pair; set by --compare
LABEL = {"original": "Original", "hybrid": "Hybrid", "hybridrp": "Hybrid + patterns"}
TEX_COLOR = {"original": "c2aoriginal", "hybrid": "c2ahybrid", "hybridrp": "c2aalt"}
TEX_KEY = {"original": "orig", "hybrid": "hyb", "hybridrp": "hybrp"}


def has_functions(arch):
    """Both hybrid variants run the Functions host and the Service Bus emulator."""
    return arch.startswith("hybrid")


EXPERIMENTS = ["realistic", "stubbed", "fanout", "outage", "soak", "highload"]
CORE = ("realistic", "stubbed")
EXPERIMENT_TITLE = {
    "realistic": "Realistic mode (side effects performed)",
    "stubbed": "Stubbed mode (control: side effects disabled)",
    "fanout": "Fan-out: approvers per request",
    "outage": "Email provider outage",
    "soak": "Soak: sustained moderate load",
    "highload": "Original under high load: cost of in-process notification work",
}

# key, label, unit, better, only_arch (None = every architecture; "hybrid" = architectures with Functions), experiments
METRICS = [
    ("startup_s", "API time-to-ready", "s", "lower", None, CORE),
    ("functions_startup_s", "Functions host time-to-ready", "s", "lower", "hybrid", ("realistic",)),
    ("idle_api_mem_mb", "API memory, idle", "MB", "lower", None, CORE),
    ("idle_api_threads", "API threads, idle", "", "lower", None, CORE),
    ("idle_fn_mem_mb", "Functions memory, idle", "MB", "lower", "hybrid", ("realistic",)),
    ("lat_p50", "Submit latency p50 (unloaded)", "ms", "lower", None, CORE),
    ("lat_p95", "Submit latency p95 (unloaded)", "ms", "lower", None, CORE),
    ("lat_p99", "Submit latency p99 (unloaded)", "ms", "lower", None, CORE),
    ("email_delay_p50", "Notification delay p50 (unloaded)", "ms", "lower", None, ("realistic",)),
    ("email_delay_p95", "Notification delay p95 (unloaded)", "ms", "lower", None, ("realistic",)),
    ("durability_delivered_pct", "Notifications delivered across restart", "%", "higher", None, ("realistic",)),
    ("durability_duplicates", "Duplicate notifications across restart", "", "lower", None, ("realistic",)),
    ("max_sustainable_rps", "Max sustainable load (p95 < 500 ms, errors < 1 %)", "req/s", "higher", None, ("stubbed",)),
    ("cap_api_cpu_ms_per_req", "API CPU time per request (marginal)", "ms", "lower", None, ("stubbed",)),
    ("cap_api_cpu_top_pct", "API CPU at highest sustained load step", "% core", "lower", None, CORE),
    ("cap_fn_cpu_top_pct", "Functions CPU at highest sustained load step", "% core", "lower", "hybrid", ("realistic",)),
    ("cap_api_mem_avg_mb", "API memory during capacity test, mean", "MB", "lower", None, CORE),
    ("cap_api_mem_peak_mb", "API memory during capacity test, peak", "MB", "lower", None, CORE),
    ("cap_fn_mem_peak_mb", "Functions memory during capacity test, peak", "MB", "lower", "hybrid", ("realistic",)),
    ("cap_email_delivered_pct", "Notifications delivered within drain window", "%", "higher", None, ("realistic",)),
    ("cap_email_delay_p95", "Notification delay p95 under load", "ms", "lower", None, ("realistic",)),
    ("cap_drain_s", "Notification backlog drain after load", "s", "lower", None, ("realistic",)),
    ("fanout_slope_ms", "Submit latency added per extra approver (p50)", "ms", "lower", None, ("fanout",)),
    ("fanout_p50_max", "Submit latency p50 at the largest fan-out", "ms", "lower", None, ("fanout",)),
    ("fanout_delay_p95_max", "Notification delay p95 at the largest fan-out", "ms", "lower", None, ("fanout",)),
    ("outage_delivered_pct", "Delivered after provider recovery (no intervention)", "%", "higher", None, ("outage",)),
    ("outage_recovery_s", "Last delivery after provider recovery", "s", "lower", None, ("outage",)),
    ("outage_dead_lettered_pct", "Dead-lettered", "%", "lower", "hybrid", ("outage",)),
    ("outage_after_replay_pct", "Delivered after dead-letter replay", "%", "higher", "hybrid", ("outage",)),
    ("outage_failed_calls_per_msg", "Failed provider calls per notification", "", "lower", None, ("outage",)),
    ("outage_duplicates", "Duplicate notifications", "", "lower", None, ("outage",)),
    ("soak_api_mem_growth", "API memory growth during soak", "MB/min", "lower", None, ("soak",)),
    ("soak_api_mem_end", "API memory at end of soak", "MB", "lower", None, ("soak",)),
    ("soak_fn_mem_growth", "Functions memory growth during soak", "MB/min", "lower", "hybrid", ("soak",)),
    ("soak_fn_mem_end", "Functions memory at end of soak", "MB", "lower", "hybrid", ("soak",)),
    ("soak_p95_first", "Submit latency p95, first minute", "ms", "lower", None, ("soak",)),
    ("soak_p95_last", "Submit latency p95, last minute", "ms", "lower", None, ("soak",)),
    ("soak_api_cpu_pct", "API CPU during soak, mean", "% core", "lower", None, ("soak",)),
    ("soak_fn_cpu_pct", "Functions CPU during soak, mean", "% core", "lower", "hybrid", ("soak",)),
    ("soak_delay_p95", "Notification delay p95 during soak", "ms", "lower", None, ("soak",)),
    ("soak_delivered_pct", "Notifications delivered", "%", "higher", None, ("soak",)),
]
METRIC_INFO = {m[0]: m for m in METRICS}
# Highload (original only) is compared with the stubbed original from the core suite.
HIGHLOAD_COMPARE = [
    ("max_sustainable_rps", "Max sustainable load (p95 < 500 ms, errors < 1 %)", "req/s"),
    ("cap_api_cpu_ms_per_req", "API CPU time per request (marginal)", "ms"),
    ("cap_api_mem_peak_mb", "API memory during capacity test, peak", "MB"),
    ("cap_email_delivered_pct", "Notifications delivered within drain window", "%"),
    ("cap_drain_s", "Notification backlog drain after load", "s"),
]


# ── Loading ─────────────────────────────────────────────────────────────────────────────────────
def read_json(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8-sig"))
    except (OSError, ValueError):
        return None


UNITS = {"b": 1, "kib": 1024, "mib": 1024**2, "gib": 1024**3, "kb": 1e3, "mb": 1e6, "gb": 1e9}


def parse_bytes(text):
    m = re.match(r"\s*([\d.]+)\s*([a-zA-Z]+)", text)
    if not m:
        return None
    return float(m.group(1)) * UNITS.get(m.group(2).lower(), 1)


def service_of(name, arch):
    prefix = f"c2a-bench-{arch}-"
    return name[len(prefix):].rsplit("-", 1)[0] if name.startswith(prefix) else None


def read_stats(path, arch):
    """docker stats samples -> {service: [(t_ms, cpu_pct_of_one_core, mem_mb)]}"""
    series = {}
    try:
        lines = Path(path).read_text(encoding="utf-8-sig").splitlines()
    except OSError:
        return series
    for line in lines:
        parts = line.strip().lstrip("﻿").split(";")
        if len(parts) < 4 or not parts[0].isdigit():
            continue
        service = service_of(parts[1], arch)
        mem = parse_bytes(parts[3].split("/")[0])
        try:
            cpu = float(parts[2].rstrip("%"))
        except ValueError:
            continue
        if service and mem is not None:
            series.setdefault(service, []).append((int(parts[0]), cpu, mem / 1024**2))
    for samples in series.values():
        samples.sort()
    return series


def read_cpu(path, arch):
    """cgroup cpu.stat samples -> {service: [(t_ms, cumulative usage_usec)]}"""
    series = {}
    try:
        lines = Path(path).read_text(encoding="utf-8-sig").splitlines()
    except OSError:
        return series
    for line in lines:
        parts = line.strip().lstrip("﻿").split(";")
        if len(parts) != 3 or not parts[0].isdigit() or not parts[2].isdigit():
            continue
        service = service_of(parts[1], arch)
        if service:
            series.setdefault(service, []).append((int(parts[0]), int(parts[2])))
    for samples in series.values():
        samples.sort()
    return series


def mean(values):
    values = [v for v in values if v is not None]
    return sum(values) / len(values) if values else None


def nested(obj, *keys):
    for key in keys:
        if obj is None:
            return None
        obj = obj.get(key) if isinstance(obj, dict) else None
    return obj


def linreg_slope(points):
    points = [(x, y) for x, y in points if x is not None and y is not None]
    if len(points) < 2:
        return None
    mx, my = mean(p[0] for p in points), mean(p[1] for p in points)
    sxx = sum((x - mx) ** 2 for x, _ in points)
    return sum((x - mx) * (y - my) for x, y in points) / sxx if sxx else None


def pct(part, whole):
    """Share in percent, capped at 100: a request that timed out on the client may still have been
    processed (and notified) by the server, while `whole` only counts confirmed requests."""
    if part is None or not whole:
        return None
    return min(100.0, 100.0 * part / whole)


def max_sustainable(steps, step_seconds):
    best = 0
    for s in steps:
        lat = s.get("latency_ms") or {}
        total = s["ok"] + s["failed"]
        err = s["failed"] / total if total else 1.0
        achieved = s["ok"] / step_seconds
        dropped = s["dropped"] / (s["target_rps"] * step_seconds)
        ok = (achieved >= 0.95 * s["target_rps"] and err < 0.01 and dropped < 0.01
              and lat.get("p95") is not None and lat["p95"] < SLO_P95_MS)
        if not ok:
            break
        best = s["target_rps"]
    return best


def usage_at(samples, t):
    """Cumulative CPU usage at time t, linearly interpolated between samples."""
    for (t0, u0), (t1, u1) in zip(samples, samples[1:]):
        if t0 <= t <= t1:
            return u0 if t1 == t0 else u0 + (u1 - u0) * (t - t0) / (t1 - t0)
    return None


def cpu_rate(samples, lo, hi):
    """Mean CPU over [lo, hi] in CPU ms per second."""
    u0, u1 = usage_at(samples, lo), usage_at(samples, hi)
    if u0 is None or u1 is None or hi <= lo:
        return None
    return (u1 - u0) / 1000 / ((hi - lo) / 1000)


def step_cpu_rates(samples, cap):
    """[(achieved req/s, CPU ms per second)] for every unsaturated capacity step, from cgroup samples
    (the first 2 s of each step are skipped so the rate reflects the step, not the transition)."""
    sec = cap["step_seconds"]
    points = []
    for s in cap["steps"]:
        lat = s.get("latency_ms") or {}
        achieved = s["ok"] / sec
        if (s.get("window_start_ms") is None or achieved < 0.95 * s["target_rps"]
                or lat.get("p95") is None or lat["p95"] >= SLO_P95_MS):
            continue
        rate = cpu_rate(samples, s["window_start_ms"] + 2000, s["window_end_ms"] - 500)
        if rate is not None:
            points.append((achieved, rate))
    return points


def marginal_cpu_ms(samples, cap):
    """CPU ms per request = slope of CPU rate (ms/s) against achieved throughput (req/s) across the
    unsaturated capacity steps. The intercept absorbs background CPU (Hangfire polling, AMQP
    heartbeats, GC) that does not scale with requests."""
    return linreg_slope(step_cpu_rates(samples, cap))


def memory_series(samples):
    """docker stats samples -> [(seconds since first sample, MB)]"""
    return [((t - samples[0][0]) / 1000, mem) for t, _, mem in samples] if samples else []


def growth_mb_per_min(series, skip_s=60):
    """Linear memory growth after the first minute (start-up and JIT settle first)."""
    slope = linreg_slope([(t, mb) for t, mb in series if t >= skip_s])
    return None if slope is None else slope * 60


# ── Per-trial metrics ───────────────────────────────────────────────────────────────────────────
def capacity_metrics(trial_dir, trial, m, extra):
    arch = trial["arch"]
    cap = read_json(trial_dir / "capacity.json")
    if not cap:
        return
    sec = cap["step_seconds"]
    for s in cap["steps"]:
        lat = s.get("latency_ms") or {}
        total = s["ok"] + s["failed"]
        extra["steps"].append({
            "target_rps": s["target_rps"], "achieved_rps": s["ok"] / sec,
            "p50": lat.get("med"), "p95": lat.get("p95"), "p99": lat.get("p99"),
            "error_pct": 100.0 * s["failed"] / total if total else None, "dropped": s["dropped"],
        })
    m["max_sustainable_rps"] = max_sustainable(cap["steps"], sec)
    cpu = read_cpu(trial_dir / "cpu-capacity.csv", arch)
    for svc, prefix in (("api", "cap_api"), ("functions", "cap_fn")):
        if svc in cpu:
            m[f"{prefix}_cpu_ms_per_req"] = marginal_cpu_ms(cpu[svc], cap)
            rates = step_cpu_rates(cpu[svc], cap)
            if rates:
                m[f"{prefix}_cpu_top_pct"] = rates[-1][1] / 10   # CPU ms per s -> % of one core
    stats = read_stats(trial_dir / "stats-capacity.csv", arch)
    if "api" in stats:
        m["cap_api_mem_avg_mb"] = mean(s[2] for s in stats["api"])
        m["cap_api_mem_peak_mb"] = max(s[2] for s in stats["api"])
    if "functions" in stats:
        m["cap_fn_mem_peak_mb"] = max(s[2] for s in stats["functions"])
    extra["memory"] = {svc: memory_series(stats[svc]) for svc in ("api", "functions") if svc in stats}
    ce = trial.get("capacity_email")
    if ce and ce.get("expected"):
        m["cap_email_delivered_pct"] = pct(ce["unique_recipients"], ce["expected"])
        m["cap_email_delay_p95"] = nested(ce, "delay_ms", "p95")
        if ce.get("last_ms") and ce.get("load_end_ms"):
            m["cap_drain_s"] = max(0.0, (ce["last_ms"] - ce["load_end_ms"]) / 1000)


def core_metrics(trial_dir, trial, m):
    arch = trial["arch"]
    api = f"c2a-bench-{arch}-api-1"
    idle = read_stats(trial_dir / "stats-idle.csv", arch)
    if "api" in idle:
        m["idle_api_mem_mb"] = mean(s[2] for s in idle["api"])
    m["idle_api_threads"] = nested(trial, "idle", api, "Threads")
    if "functions" in idle:
        m["idle_fn_mem_mb"] = mean(s[2] for s in idle["functions"])
    lat = read_json(trial_dir / "latency.json")
    if lat and lat["steps"] and lat["steps"][0].get("latency_ms"):
        l = lat["steps"][0]["latency_ms"]
        m.update(lat_p50=l["med"], lat_p95=l["p95"], lat_p99=l["p99"], lat_avg=l["avg"], lat_n=l["count"])
    email = trial.get("latency_email")
    if email:
        m["email_delay_p50"] = nested(email, "delay_ms", "p50")
        m["email_delay_p95"] = nested(email, "delay_ms", "p95")
    dur = trial.get("durability")
    if dur and dur.get("expected"):
        m["durability_delivered_pct"] = pct(dur["delivered_unique"], dur["expected"])
        m["durability_duplicates"] = dur.get("duplicates", 0)


def fanout_metrics(trial, m, extra):
    rows = []
    for f in trial.get("fanout") or []:
        lat = f.get("latency_ms") or {}
        rows.append({"approvers": f["approvers"], "p50": lat.get("med"), "p95": lat.get("p95"),
                     "delay_p50": nested(f, "email", "delay_ms", "p50"), "delay_p95": nested(f, "email", "delay_ms", "p95"),
                     "delivered_pct": pct(nested(f, "email", "unique_recipients"), f.get("expected"))})
    extra["fanout"] = rows
    if rows:
        m["fanout_slope_ms"] = linreg_slope([(r["approvers"], r["p50"]) for r in rows])
        top = max(rows, key=lambda r: r["approvers"])
        m["fanout_p50_max"], m["fanout_delay_p95_max"] = top["p50"], top["delay_p95"]


def outage_metrics(trial_dir, trial, m, extra):
    o = trial.get("outage")
    if not o or not o.get("expected"):
        return
    expected = o["expected"]
    m["outage_delivered_pct"] = pct(o.get("delivered_after_recovery"), expected)
    if o.get("delivered_after_recovery") and o.get("last_email_ms") and o.get("restored_ms"):
        m["outage_recovery_s"] = max(0.0, (o["last_email_ms"] - o["restored_ms"]) / 1000)
    if o.get("dead_lettered") is not None:
        m["outage_dead_lettered_pct"] = pct(o["dead_lettered"], expected)
    if has_functions(trial["arch"]):
        after = o.get("delivered_after_replay", o.get("delivered_after_recovery"))
        m["outage_after_replay_pct"] = pct(after, expected)
    m["outage_failed_calls_per_msg"] = (o.get("failed_attempts") or 0) / expected
    m["outage_duplicates"] = o.get("duplicates", 0)
    raw = read_json(trial_dir / "outage-email.json") or {}
    start = o.get("outage_start_ms")
    times = sorted(t for t, _ in raw.get("samples", [])) if start else []
    timeline = [(0.0, 0.0)] + [((t - start) / 1000, pct(i + 1, expected)) for i, t in enumerate(times)]
    extra["outage"] = {
        "timeline": downsample(timeline, 200),
        "restored_s": (o["restored_ms"] - start) / 1000 if start and o.get("restored_ms") else None,
        "replay_s": (o["replay_ms"] - start) / 1000 if start and o.get("replay_ms") else None,
    }


def soak_metrics(trial_dir, trial, m, extra):
    arch = trial["arch"]
    stats = read_stats(trial_dir / "stats-soak.csv", arch)
    memory = {svc: memory_series(stats[svc]) for svc in ("api", "functions") if svc in stats}
    extra["memory"] = memory
    for svc, prefix in (("api", "soak_api"), ("functions", "soak_fn")):
        series = memory.get(svc)
        if not series:
            continue
        m[f"{prefix}_mem_growth"] = growth_mb_per_min(series)
        last = series[-1][0]
        m[f"{prefix}_mem_end"] = mean(mb for t, mb in series if t >= last - 30)
    cpu = read_cpu(trial_dir / "cpu-soak.csv", arch)
    for svc, prefix in (("api", "soak_api"), ("functions", "soak_fn")):
        samples = cpu.get(svc)
        if samples and len(samples) > 1:
            rate = cpu_rate(samples, samples[0][0] + 60000, samples[-1][0])
            if rate is not None:
                m[f"{prefix}_cpu_pct"] = rate / 10
    soak = read_json(trial_dir / "soak.json")
    if soak:
        minutes = [(i + 1, nested(s, "latency_ms", "p95")) for i, s in enumerate(soak["steps"])]
        extra["soak_latency"] = minutes
        if minutes:
            m["soak_p95_first"], m["soak_p95_last"] = minutes[0][1], minutes[-1][1]
    email = trial.get("soak_email")
    if email:
        m["soak_delay_p95"] = nested(email, "delay_ms", "p95")
        m["soak_delivered_pct"] = pct(email.get("unique_recipients"), email.get("expected"))


def trial_metrics(trial_dir, trial):
    experiment = trial.get("experiment") or trial["mode"]
    m = {"experiment": experiment, "arch": trial["arch"], "run": trial["run"], "order": trial.get("order"),
         "status": trial.get("status", "unknown")}
    if trial.get("startup_ms") is not None:
        m["startup_s"] = trial["startup_ms"] / 1000
    if trial.get("functions_startup_ms") is not None:
        m["functions_startup_s"] = trial["functions_startup_ms"] / 1000
    extra = {"steps": []}
    if experiment in CORE:
        core_metrics(trial_dir, trial, m)
    if experiment in CORE or experiment == "highload":
        capacity_metrics(trial_dir, trial, m, extra)
    if experiment == "fanout":
        fanout_metrics(trial, m, extra)
    if experiment == "outage":
        outage_metrics(trial_dir, trial, m, extra)
    if experiment == "soak":
        soak_metrics(trial_dir, trial, m, extra)
    return m, extra


def downsample(points, limit=240):
    if len(points) <= limit:
        return points
    step = len(points) / limit
    return [points[int(i * step)] for i in range(limit)] + [points[-1]]


# ── Statistics ──────────────────────────────────────────────────────────────────────────────────
def quantile(sorted_values, q):
    if not sorted_values:
        return None
    k = (len(sorted_values) - 1) * q
    lo, hi = math.floor(k), math.ceil(k)
    return sorted_values[lo] + (sorted_values[hi] - sorted_values[lo]) * (k - lo)


def describe(values):
    values = sorted(v for v in values if v is not None)
    if not values:
        return None
    return {"n": len(values), "median": quantile(values, 0.5), "q1": quantile(values, 0.25), "q3": quantile(values, 0.75)}


def median_or_none(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def mann_whitney_p(a, b):
    """Two-sided exact permutation p-value for the Mann-Whitney U statistic (handles ties)."""
    a, b = list(a), list(b)
    n1, n2 = len(a), len(b)
    if n1 == 0 or n2 == 0:
        return None
    pooled = a + b

    def u_stat(x, y):
        return sum(1.0 if xi > yi else 0.5 if xi == yi else 0.0 for xi in x for yi in y)

    center = n1 * n2 / 2
    observed = abs(u_stat(a, b) - center)
    if math.comb(n1 + n2, n1) > 200_000:
        # Normal approximation for large samples.
        sigma = math.sqrt(n1 * n2 * (n1 + n2 + 1) / 12)
        return math.erfc(observed / sigma / math.sqrt(2)) if sigma else None
    hits = total = 0
    indices = range(n1 + n2)
    for combo in itertools.combinations(indices, n1):
        chosen = set(combo)
        x = [pooled[i] for i in combo]
        y = [pooled[i] for i in indices if i not in chosen]
        total += 1
        hits += abs(u_stat(x, y) - center) >= observed - 1e-9
    return hits / total


def cliffs_delta(a, b):
    """P(a > b) - P(a < b); +1 means every `a` exceeds every `b`."""
    if not a or not b:
        return None
    gt = sum(1 for x in a for y in b if x > y)
    lt = sum(1 for x in a for y in b if x < y)
    return (gt - lt) / (len(a) * len(b))


def compare(a_values, b_values):
    """Statistics of b relative to a: descriptive stats, Δ of medians in %, Mann-Whitney p, Cliff's δ."""
    row = {"a": {"values": a_values, "stats": describe(a_values)}, "b": {"values": b_values, "stats": describe(b_values)}}
    if a_values and b_values:
        row["p"] = mann_whitney_p(b_values, a_values)
        row["cliff"] = cliffs_delta(b_values, a_values)
        row["delta_pct"] = delta_pct(row["a"]["stats"]["median"], row["b"]["stats"]["median"])
    return row


# ── Formatting ──────────────────────────────────────────────────────────────────────────────────
def fmt(value, unit=""):
    if value is None:
        return "–"
    if float(value).is_integer():
        return f"{int(value):,}"
    if unit in ("%", "% core"):
        return f"{value:.1f}"
    if abs(value) >= 100:
        return f"{value:,.0f}"
    if abs(value) >= 10:
        return f"{value:.1f}"
    return f"{value:.2f}"


def fmt_p(p):
    if p is None:
        return "–"
    return "< 0.001" if p < 0.001 else f"{p:.3f}"


def delta_pct(orig, hyb):
    if orig in (None, 0) or hyb is None:
        return None
    return 100.0 * (hyb - orig) / abs(orig)


def cell(stats, unit):
    if not stats:
        return "–"
    if stats["n"] == 1:
        return fmt(stats["median"], unit)
    return f"{fmt(stats['median'], unit)} [{fmt(stats['q1'], unit)}–{fmt(stats['q3'], unit)}]"


# ── Main ────────────────────────────────────────────────────────────────────────────────────────
def main(root, pair=DEFAULT_PAIR):
    ARCHS[:] = list(pair)
    a_arch, b_arch = ARCHS
    root = Path(root)
    out = root if tuple(pair) == DEFAULT_PAIR else root / f"{a_arch}-vs-{b_arch}"
    out.mkdir(exist_ok=True)
    meta = read_json(root / "meta.json") or {}
    trials, extras = [], []
    for trial_file in sorted(root.glob("*/run*-*/trial.json")):
        trial = read_json(trial_file)
        if not trial or trial.get("arch") not in ARCHS:
            continue
        metrics, extra = trial_metrics(trial_file.parent, trial)
        trials.append(metrics)
        if metrics["status"] == "ok":
            extras.append((metrics, extra))
    if not trials:
        print(f"No trials of {a_arch} or {b_arch} found in {root}")
        return 1

    # An experiment is reported when both architectures ran it (highload runs the original only).
    present = [e for e in EXPERIMENTS
               if any(t["experiment"] == e for t in trials)
               and (e == "highload" or all(any(t["experiment"] == e and t["arch"] == a for t in trials) for a in ARCHS))]
    ok = [t for t in trials if t["status"] == "ok"]

    columns = ["experiment", "arch", "run", "order", "status"]
    columns += sorted({k for t in trials for k in t} - set(columns))
    with open(out / "trials.csv", "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=columns)
        writer.writeheader()
        for t in sorted(trials, key=lambda t: (EXPERIMENTS.index(t["experiment"]), t["run"], t["order"] or 0)):
            writer.writerow({k: t.get(k) for k in columns})

    def values(experiment, arch, key):
        return [t[key] for t in ok if t["experiment"] == experiment and t["arch"] == arch and t.get(key) is not None]

    # B vs. A per experiment (default: hybrid vs. original).
    summary = {}
    for experiment in present:
        for key, label, unit, better, only, scope in METRICS:
            if experiment not in scope:
                continue
            row = {}
            for arch in ARCHS:
                if not only or has_functions(arch):
                    v = values(experiment, arch, key)
                    row[arch] = {"values": v, "stats": describe(v)}
            if not any(r["stats"] for r in row.values()):
                continue
            if all(a in row and row[a]["values"] for a in ARCHS):
                c = compare(row[a_arch]["values"], row[b_arch]["values"])
                row.update(p=c.get("p"), cliff=c.get("cliff"), delta_pct=c.get("delta_pct"))
            summary[(experiment, key)] = row

    # Highload: original with side effects (highload) vs. original stubbed (core).
    highload = {}
    if "highload" in present and "original" in ARCHS:
        for key, label, unit in HIGHLOAD_COMPARE:
            c = compare(values("stubbed", "original", key), values("highload", "original", key))
            if c["a"]["stats"] or c["b"]["stats"]:
                highload[key] = c

    with open(out / "summary.csv", "w", newline="", encoding="utf-8") as f:
        writer = csv.writer(f)
        writer.writerow(["experiment", "metric", "label", "unit", "arch", "n", "median", "q1", "q3",
                         f"delta_pct_{b_arch}_vs_{a_arch}", "mann_whitney_p", "cliffs_delta"])
        for (experiment, key), row in summary.items():
            _, label, unit, *_ = METRIC_INFO[key]
            for arch in ARCHS:
                st = row.get(arch, {}).get("stats")
                if st:
                    writer.writerow([experiment, key, label, unit, arch, st["n"], st["median"], st["q1"], st["q3"],
                                     row.get("delta_pct"), row.get("p"), row.get("cliff")])
        for key, c in highload.items():
            label, unit = next((l, u) for k, l, u in HIGHLOAD_COMPARE if k == key)
            for side, name in (("a", "original-stubbed"), ("b", "original-side-effects")):
                st = c[side]["stats"]
                if st:
                    writer.writerow(["highload", key, label, unit, name, st["n"], st["median"], st["q1"], st["q3"],
                                     c.get("delta_pct"), c.get("p"), c.get("cliff")])

    # Capacity curves (core + highload), medians across runs.
    curves = {}
    for m, extra in extras:
        for s in extra["steps"]:
            curves.setdefault((m["experiment"], m["arch"], s["target_rps"]), []).append(s)
    curve_rows = []
    for (experiment, arch, rps), items in sorted(curves.items(), key=lambda kv: (EXPERIMENTS.index(kv[0][0]), kv[0][1], kv[0][2])):
        curve_rows.append({"experiment": experiment, "arch": arch, "target_rps": rps, "runs": len(items),
                           **{f: median_or_none(i[f] for i in items) for f in ("achieved_rps", "p50", "p95", "p99", "error_pct", "dropped")}})
    write_csv(out / "capacity_curve.csv", curve_rows)

    # Fan-out, medians across runs per approver count.
    fan = {}
    for m, extra in extras:
        for r in extra.get("fanout", []):
            fan.setdefault((m["arch"], r["approvers"]), []).append(r)
    fanout_rows = [{"arch": arch, "approvers": n, "runs": len(items),
                    **{f: median_or_none(i[f] for i in items) for f in ("p50", "p95", "delay_p50", "delay_p95", "delivered_pct")}}
                   for (arch, n), items in sorted(fan.items())]
    write_csv(out / "fanout.csv", fanout_rows)

    series = {
        "capacity": {e: [{"arch": m["arch"], "run": m["run"], "memory": rnd(x.get("memory", {}))}
                         for m, x in extras if m["experiment"] == e] for e in CORE},
        "soak_memory": [{"arch": m["arch"], "run": m["run"], "memory": rnd(x.get("memory", {}))} for m, x in extras if m["experiment"] == "soak"],
        "soak_latency": [{"arch": m["arch"], "run": m["run"], "points": x.get("soak_latency", [])} for m, x in extras if m["experiment"] == "soak"],
        "outage": [{"arch": m["arch"], "run": m["run"], **x["outage"]} for m, x in extras if m["experiment"] == "outage" and x.get("outage")],
    }

    report = {"meta": meta, "experiments": present, "summary": summary, "highload": highload,
              "curves": curve_rows, "fanout": fanout_rows, "series": series, "trials": trials}
    write_markdown(out, report)
    write_latex(out, report)
    write_html(out, report)
    print(f"{LABEL[b_arch]} vs. {LABEL[a_arch]}: wrote trials.csv, summary.csv, capacity_curve.csv, fanout.csv, "
          f"report.md, report.html, thesis/ in {out}")
    failed = [t for t in trials if t["status"] != "ok"]
    if failed:
        print(f"WARNING: {len(failed)} trial(s) failed: " + ", ".join(f"{t['experiment']}/run{t['run']}-{t['arch']}" for t in failed))
    return 0


def write_csv(path, rows):
    with open(path, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0].keys()) if rows else ["empty"])
        writer.writeheader()
        writer.writerows(rows)


def rnd(memory):
    return {svc: [[round(t, 1), round(mb, 1)] for t, mb in downsample(points)] for svc, points in memory.items()}


# ── Markdown ────────────────────────────────────────────────────────────────────────────────────
def header_lines(meta):
    docker, host = meta.get("docker", {}), meta.get("host", {})
    repo = meta.get("hybrid_repo", {})
    lines = [f"Started {meta.get('started', '?')} · preset {nested(meta, 'config', 'Preset') or '?'} · "
             f"Docker {docker.get('version', '?')}, {docker.get('cpus', '?')} CPUs, {docker.get('mem_bytes', 0) / 1024**3:.1f} GB · "
             f"hybrid repo {repo.get('branch')}@{repo.get('commit')}{' (uncommitted changes)' if repo.get('dirty') else ''}"]
    if host:
        lines.append(f"Host: {host.get('model')}, {host.get('cpu')}, {host.get('ram_gb')} GB RAM, "
                     f"power mode {host.get('power_mode_ac')}, {'AC power' if host.get('on_ac_power') else 'BATTERY'}")
    if meta.get("preflight_warnings"):
        lines.append("Pre-flight warnings: " + "; ".join(meta["preflight_warnings"]))
    return lines


def write_markdown(root, report):
    meta = report["meta"]
    a_arch, b_arch = ARCHS
    vs = f"{LABEL[b_arch].lower()} vs. {LABEL[a_arch].lower()}"
    out = [f"# Benchmark report: {LABEL[a_arch]} vs. {LABEL[b_arch]}", ""] + header_lines(meta) + [""]
    out.append(f"Values are medians across runs with the interquartile range in brackets. Δ = {vs}. "
               f"p = two-sided exact Mann-Whitney U. δ = Cliff's delta ({vs}; |δ| ≥ 0.474 is a large effect).")
    images = meta.get("image_bytes", {})
    if images:
        out += ["", "Image sizes (compressed, as pulled from a registry): "
                + ", ".join(f"{k.split('/')[-1].split(':')[0]} {v / 1024**2:,.0f} MB" for k, v in images.items())]
    for experiment in report["experiments"]:
        out += ["", f"## {EXPERIMENT_TITLE[experiment]}", ""]
        if experiment == "highload":
            out += ["| Metric | Original, side effects off (stubbed) | Original, side effects on | Δ | p |", "|---|---|---|---|---|"]
            for key, label, unit in HIGHLOAD_COMPARE:
                c = report["highload"].get(key)
                if c:
                    d = c.get("delta_pct")
                    out.append(f"| {label}{f' ({unit})' if unit else ''} | {cell(c['a']['stats'], unit)} | {cell(c['b']['stats'], unit)} | "
                               f"{'–' if d is None else f'{d:+.0f} %'} | {fmt_p(c.get('p'))} |")
        else:
            out += [f"| Metric | {LABEL[a_arch]} | {LABEL[b_arch]} | Δ | p | δ |", "|---|---|---|---|---|---|"]
            for key, label, unit, *_ in METRICS:
                row = report["summary"].get((experiment, key))
                if not row:
                    continue
                d, cliff = row.get("delta_pct"), row.get("cliff")
                out.append(f"| {label}{f' ({unit})' if unit else ''} | {cell(row.get(a_arch, {}).get('stats'), unit)} | "
                           f"{cell(row.get(b_arch, {}).get('stats'), unit)} | {'–' if d is None else f'{d:+.0f} %'} | "
                           f"{fmt_p(row.get('p'))} | {'–' if cliff is None else f'{cliff:+.2f}'} |")
        rows = [r for r in report["curves"] if r["experiment"] == experiment]
        if rows:
            out += ["", "| Offered (req/s) | Arch | Achieved (req/s) | p50 (ms) | p95 (ms) | p99 (ms) | Errors (%) |", "|---|---|---|---|---|---|---|"]
            out += [f"| {r['target_rps']} | {r['arch']} | {fmt(r['achieved_rps'])} | {fmt(r['p50'])} | {fmt(r['p95'])} | "
                    f"{fmt(r['p99'])} | {fmt(r['error_pct'], '%')} |" for r in rows]
        if experiment == "fanout" and report["fanout"]:
            out += ["", "| Approvers | Arch | Submit p50 (ms) | Submit p95 (ms) | Notification delay p95 (ms) |", "|---|---|---|---|---|"]
            out += [f"| {r['approvers']} | {r['arch']} | {fmt(r['p50'])} | {fmt(r['p95'])} | {fmt(r['delay_p95'])} |" for r in report["fanout"]]
    failed = [t for t in report["trials"] if t["status"] != "ok"]
    if failed:
        out += ["", "## Failed trials", ""] + [f"- {t['experiment']} run {t['run']} {t['arch']}" for t in failed]
    (root / "report.md").write_text("\n".join(out) + "\n", encoding="utf-8")


# ── LaTeX ───────────────────────────────────────────────────────────────────────────────────────
def tex_escape(text):
    return (text.replace("%", r"\%").replace("&", r"\&").replace("_", r"\_").replace("<", r"$<$")
            .replace("≥", r"$\geq$").replace("–", "--").replace("Δ", r"$\Delta$"))


def write_latex(root, report):
    thesis = root / "thesis"
    thesis.mkdir(exist_ok=True)
    a_arch, b_arch = ARCHS
    # Labels of a non-default pair get a suffix, so both sets of tables can be included in one document.
    suffix = "" if tuple(ARCHS) == DEFAULT_PAIR else f"-{a_arch}-{b_arch}"
    tables = ["% Generated by benchmark/analyze.py. Requires \\usepackage{array}.", ""]
    caption_note = "median [IQR] across runs; $p$: two-sided exact Mann-Whitney U"
    for experiment in report["experiments"]:
        tables += [r"\begin{table}[h!]", r"\centering", r"\small"]
        if experiment == "highload":
            tables += [rf"\caption{{Original architecture with and without in-process notification work ({caption_note})}}",
                       rf"\label{{tab:bench-highload{suffix}}}", r"\begin{tabular}{|p{5.2cm}|r|r|r|r|}", r"\hline",
                       r"\textbf{Metric} & \textbf{Side effects off} & \textbf{Side effects on} & \textbf{$\Delta$} & \textbf{$p$} \\", r"\hline"]
            for key, label, unit in HIGHLOAD_COMPARE:
                c = report["highload"].get(key)
                if c:
                    d = c.get("delta_pct")
                    tables += [f"{tex_escape(label + (f' ({unit})' if unit else ''))} & {tex_escape(cell(c['a']['stats'], unit))} & "
                               f"{tex_escape(cell(c['b']['stats'], unit))} & {'--' if d is None else tex_escape(f'{d:+.0f} %')} & "
                               f"{tex_escape(fmt_p(c.get('p')))} \\\\", r"\hline"]
        else:
            tables += [rf"\caption{{{EXPERIMENT_TITLE[experiment]}: {LABEL[a_arch].lower()} vs. {LABEL[b_arch].lower()} ({caption_note})}}",
                       rf"\label{{tab:bench-{experiment}{suffix}}}", r"\begin{tabular}{|p{5.6cm}|r|r|r|r|}", r"\hline",
                       rf"\textbf{{Metric}} & \textbf{{{LABEL[a_arch]}}} & \textbf{{{LABEL[b_arch]}}} & \textbf{{$\Delta$}} & \textbf{{$p$}} \\", r"\hline"]
            for key, label, unit, *_ in METRICS:
                row = report["summary"].get((experiment, key))
                if not row:
                    continue
                d = row.get("delta_pct")
                tables += [f"{tex_escape(label + (f' ({unit})' if unit else ''))} & {tex_escape(cell(row.get(a_arch, {}).get('stats'), unit))} & "
                           f"{tex_escape(cell(row.get(b_arch, {}).get('stats'), unit))} & {'--' if d is None else tex_escape(f'{d:+.0f} %')} & "
                           f"{tex_escape(fmt_p(row.get('p')))} \\\\", r"\hline"]
        tables += [r"\end{tabular}", r"\end{table}", ""]
    (thesis / "tables.tex").write_text("\n".join(tables), encoding="utf-8")

    figures = ["% Generated by benchmark/analyze.py. Requires \\usepackage{pgfplots}, \\pgfplotsset{compat=1.18} and colours:",
               "% \\definecolor{c2aoriginal}{HTML}{2A78D6} \\definecolor{c2ahybrid}{HTML}{EB6834} \\definecolor{c2aalt}{HTML}{1BAF7A}", ""]

    def dat(name, header, rows):
        lines = [header] + [" ".join("nan" if v is None else (f"{v:.3f}" if isinstance(v, float) else str(v)) for v in r) for r in rows]
        (thesis / name).write_text("\n".join(lines) + "\n", encoding="utf-8")

    def figure(axis, axis_opts, plots, caption, label):
        return [r"\begin{figure}[H]", r"\centering", r"\begin{tikzpicture}",
                rf"\begin{{{axis}}}[width=0.85\textwidth, height=6.5cm, {axis_opts},",
                r"  legend pos=north west, grid=major, grid style={line width=0.2pt, draw=gray!25}]"] + plots + \
               [rf"\end{{{axis}}}", r"\end{tikzpicture}", rf"\caption{{{caption}}}", rf"\label{{{label}}}", r"\end{figure}", ""]

    for experiment in ("realistic", "stubbed", "highload"):
        if experiment not in report["experiments"]:
            continue
        rows = {}
        for r in report["curves"]:
            if r["experiment"] in (experiment, "stubbed" if experiment == "highload" else experiment):
                rows.setdefault(r["target_rps"], {})[(r["experiment"], r["arch"])] = r
        if not any((experiment, a) in v for v in rows.values() for a in ARCHS):
            continue
        if experiment == "highload":
            keys = [("stubbed", "original"), ("highload", "original")]
            names = [("off", "Original, side effects off", "c2aoriginal"), ("on", "Original, side effects on", "c2aalt")]
        else:
            keys = [(experiment, a) for a in ARCHS]
            names = [(TEX_KEY[a], LABEL[a], TEX_COLOR[a]) for a in ARCHS]
        dat(f"capacity_{experiment}.dat", "rps " + " ".join(f"{n}_p95 {n}_achieved" for n, _, _ in names),
            [[rps] + [v for k in keys for v in (rows[rps].get(k, {}).get("p95"), rows[rps].get(k, {}).get("achieved_rps"))]
             for rps in sorted(rows)])
        plots = []
        for n, legend, color in names:
            plots += [rf"\addplot[thick, {color}, mark=*, mark size=1.5pt] table[x=rps, y={n}_p95] {{capacity_{experiment}.dat}};",
                      rf"\addlegendentry{{{legend}}}"]
        plots += [rf"\addplot[gray, dashed, domain=0:{max(rows)}] {{{SLO_P95_MS:g}}};", r"\addlegendentry{SLO 500 ms}"]
        figures += figure("semilogyaxis", r"xlabel={Offered load (requests/s)}, ylabel={p95 submit latency (ms)}", plots,
                          f"p95 submit latency versus offered load: {EXPERIMENT_TITLE[experiment].lower()} (median across runs)",
                          f"fig:capacity-{experiment}{suffix}")

    ka, kb = TEX_KEY[a_arch], TEX_KEY[b_arch]
    if "fanout" in report["experiments"] and report["fanout"]:
        ns = sorted({r["approvers"] for r in report["fanout"]})
        by = {(r["arch"], r["approvers"]): r for r in report["fanout"]}
        dat("fanout.dat", f"approvers {ka}_p50 {kb}_p50 {ka}_delay {kb}_delay",
            [[n, by.get((a_arch, n), {}).get("p50"), by.get((b_arch, n), {}).get("p50"),
              by.get((a_arch, n), {}).get("delay_p95"), by.get((b_arch, n), {}).get("delay_p95")] for n in ns])
        figures += figure("axis", r"xlabel={Approvers per request}, ylabel={p50 submit latency (ms)}, ymin=0",
                          [rf"\addplot[thick, {TEX_COLOR[a_arch]}, mark=*] table[x=approvers, y={ka}_p50] {{fanout.dat}};", rf"\addlegendentry{{{LABEL[a_arch]}}}",
                           rf"\addplot[thick, {TEX_COLOR[b_arch]}, mark=square*] table[x=approvers, y={kb}_p50] {{fanout.dat}};", rf"\addlegendentry{{{LABEL[b_arch]}}}"],
                          "Submit latency versus number of approvers per request (median across runs)", f"fig:fanout{suffix}")

    soak = report["series"]["soak_memory"]
    if "soak" in report["experiments"] and soak:
        bins = {}
        for s in soak:
            for t, mb in s["memory"].get("api", []):
                bins.setdefault((s["arch"], int(t // 15) * 15), []).append(mb)
        times = sorted({t for _, t in bins})
        dat("soak_memory.dat", f"t {ka}_mb {kb}_mb",
            [[t, median_or_none(bins.get((a_arch, t), [])), median_or_none(bins.get((b_arch, t), []))] for t in times])
        legend_b = LABEL[b_arch] + (" (API only)" if has_functions(b_arch) and not has_functions(a_arch) else "")
        figures += figure("axis", r"xlabel={Time since soak start (s)}, ylabel={API memory (MB)}, ymin=0",
                          [rf"\addplot[thick, {TEX_COLOR[a_arch]}] table[x=t, y={ka}_mb] {{soak_memory.dat}};", rf"\addlegendentry{{{LABEL[a_arch]}}}",
                           rf"\addplot[thick, {TEX_COLOR[b_arch]}] table[x=t, y={kb}_mb] {{soak_memory.dat}};", rf"\addlegendentry{{{legend_b}}}"],
                          "API container memory during the soak test (median across runs, 15-s bins)", f"fig:soak-memory{suffix}")
    (thesis / "figures.tex").write_text("\n".join(figures), encoding="utf-8")


# ── HTML report ─────────────────────────────────────────────────────────────────────────────────
HTML_TEMPLATE = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Benchmark Report</title>
<style>
:root {
  color-scheme: light;
  --page: #f9f9f7; --surface: #fcfcfb; --ink: #0b0b0b; --ink-2: #52514e; --muted: #898781;
  --grid: #e1e0d9; --axis: #c3c2b7; --border: rgba(11,11,11,0.10);
  --s-original: #2a78d6; --s-hybrid: #eb6834; --s-alt: #1baf7a;
}
@media (prefers-color-scheme: dark) {
  :root:where(:not([data-theme="light"])) {
    color-scheme: dark;
    --page: #0d0d0d; --surface: #1a1a19; --ink: #f0efec; --ink-2: #c3c2b7; --muted: #898781;
    --grid: #2c2c2a; --axis: #383835; --border: rgba(255,255,255,0.10);
    --s-original: #3987e5; --s-hybrid: #d95926; --s-alt: #199e70;
  }
}
:root[data-theme="dark"] {
  color-scheme: dark;
  --page: #0d0d0d; --surface: #1a1a19; --ink: #f0efec; --ink-2: #c3c2b7; --muted: #898781;
  --grid: #2c2c2a; --axis: #383835; --border: rgba(255,255,255,0.10);
  --s-original: #3987e5; --s-hybrid: #d95926; --s-alt: #199e70;
}
* { box-sizing: border-box; }
body { margin: 0; background: var(--page); color: var(--ink); font: 15px/1.5 system-ui, -apple-system, "Segoe UI", sans-serif; }
main { max-width: 1160px; margin: 0 auto; padding: 28px 16px 64px; }
h1 { font-size: 26px; margin: 0 0 4px; font-weight: 650; }
h2 { font-size: 20px; margin: 44px 0 8px; font-weight: 650; }
h3 { font-size: 15px; margin: 0 0 2px; font-weight: 600; }
.meta { color: var(--ink-2); font-size: 13px; }
.note { color: var(--ink-2); font-size: 13px; max-width: 80ch; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(340px, 1fr)); gap: 16px; margin-top: 12px; }
.card { background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 16px; min-width: 0; }
.card .sub { color: var(--ink-2); font-size: 12px; margin-bottom: 8px; }
.legend { display: flex; gap: 16px; font-size: 12px; color: var(--ink-2); margin: 4px 0 6px; flex-wrap: wrap; }
.legend span { display: inline-flex; align-items: center; gap: 6px; }
.key-line { width: 14px; height: 2px; border-radius: 1px; display: inline-block; }
.key-dash { width: 14px; height: 0; border-top: 1px dashed var(--muted); display: inline-block; }
svg { display: block; width: 100%; height: auto; overflow: visible; }
svg text { fill: var(--muted); font-size: 11px; font-variant-numeric: tabular-nums; }
svg .label { fill: var(--ink-2); }
.tip { position: fixed; pointer-events: none; background: var(--surface); color: var(--ink); border: 1px solid var(--border);
       border-radius: 8px; padding: 8px 10px; font-size: 12px; box-shadow: 0 4px 16px rgba(0,0,0,0.12); display: none; z-index: 10; }
.tip .t-head { color: var(--ink-2); margin-bottom: 4px; }
.tip .t-row { display: flex; align-items: center; gap: 8px; }
.tip .t-row strong { font-weight: 650; min-width: 56px; }
.tip .t-row span.name { color: var(--ink-2); }
.table-wrap { overflow-x: auto; }
table { border-collapse: collapse; width: 100%; font-size: 13px; }
th, td { text-align: right; padding: 6px 10px; border-bottom: 1px solid var(--grid); font-variant-numeric: tabular-nums; white-space: nowrap; }
th:first-child, td:first-child { text-align: left; white-space: normal; }
th { color: var(--ink-2); font-weight: 600; }
.bars .row { display: grid; grid-template-columns: 96px 1fr 64px; align-items: center; gap: 8px; margin: 6px 0; font-size: 13px; }
.bars .track { height: 20px; position: relative; }
.bars .bar { height: 20px; border-radius: 0 4px 4px 0; position: absolute; left: 0; top: 0; }
.bars .val { text-align: right; font-variant-numeric: tabular-nums; }
.bars .bar:hover, .bars .bar:focus { filter: brightness(1.12); outline: none; }
</style>
</head>
<body>
<main>
<h1>click2approve: __TITLE__</h1>
<div class="meta" id="meta"></div>
<p class="note">Each trial uses a fresh Docker Compose stack with identical CPU/memory limits; architectures alternate order between runs.
Medians across runs; brackets in tables are interquartile ranges. <em>Realistic</em> experiments perform the side effects
(original: in-process Hangfire jobs; hybrid: Service Bus emulator + Azure Functions container) against a mock email provider.
<em>Stubbed</em> disables them in both and is the control condition.</p>
<div id="content"></div>
</main>
<div class="tip" id="tip" role="status"></div>
<script id="data" type="application/json">__DATA__</script>
<script>
(function () {
  const DATA = JSON.parse(document.getElementById('data').textContent);
  const ARCHS = DATA.archs;
  const LABEL = { original: 'Original', hybrid: 'Hybrid', hybridrp: 'Hybrid + patterns', off: 'Original, side effects off', on: 'Original, side effects on' };
  const COLOR = { original: 'var(--s-original)', hybrid: 'var(--s-hybrid)', hybridrp: 'var(--s-alt)', off: 'var(--s-original)', on: 'var(--s-alt)' };
  const NOTES = {
    realistic: 'Load is capped at moderate rates: the local Service Bus emulator throttles the namespace above ~10-15 submits/s (error 50002), so higher rates would measure the emulator instead of the architecture. API-tier saturation is measured in stubbed mode.',
    stubbed: 'Both variants skip side effects, so this isolates the API tier. It is the fair counterpart of the original benchmark and the place where saturation is measured.',
    fanout: 'Each request notifies N approvers. The hybrid publishes N notification messages plus one workflow event synchronously; the original enqueues N in-memory jobs.',
    outage: 'The mock email provider returns 503 for the outage window while requests keep arriving. Hangfire retries with growing delays (minutes); the hybrid lets Service Bus redeliver immediately and dead-letter after 5 attempts; the hybrid + patterns reschedules failed messages with growing delays (retry with back-off). Dead letters are then replayed.',
    soak: 'Sustained moderate load. Hangfire MemoryStorage keeps finished jobs for 30 minutes, so in-process job state accumulates in the API.',
    highload: 'Original architecture only: the same stepped load with side effects off (stubbed, from the core suite) and on (in-process Hangfire email jobs).'
  };
  const NS = 'http://www.w3.org/2000/svg';
  const tip = document.getElementById('tip');

  const el = (tag, attrs, parent) => {
    const node = tag.startsWith('svg:') ? document.createElementNS(NS, tag.slice(4)) : document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (k === 'text') node.textContent = v; else node.setAttribute(k, v);
    }
    if (parent) parent.appendChild(node);
    return node;
  };
  const fmt = (v, unit) => {
    if (v === null || v === undefined || Number.isNaN(v)) return '–';
    if (Number.isInteger(v)) return v.toLocaleString('en-US');
    if (unit === '%' || unit === '% core') return v.toFixed(1);
    if (Math.abs(v) >= 1000) return Math.round(v).toLocaleString('en-US');
    if (Math.abs(v) >= 100) return v.toFixed(0);
    if (Math.abs(v) >= 10) return v.toFixed(1);
    return v.toFixed(2);
  };
  const compact = (v) => v >= 1000 ? (v / 1000).toFixed(v % 1000 ? 1 : 0) + 'K' : String(+v.toFixed(2));
  const pText = (p) => p === null || p === undefined ? '–' : (p < 0.001 ? '< 0.001' : p.toFixed(3));
  const dText = (d) => d === null || d === undefined ? '–' : (d > 0 ? '+' : '') + d.toFixed(0) + ' %';

  function showTip(evt, head, rows) {
    tip.replaceChildren();
    el('div', { class: 't-head', text: head }, tip);
    for (const r of rows) {
      const row = el('div', { class: 't-row' }, tip);
      el('span', { class: 'key-line', style: `background:${r.color}` }, row);
      el('strong', { text: r.value }, row);
      el('span', { class: 'name', text: r.name }, row);
    }
    tip.style.display = 'block';
    const x = Math.min(evt.clientX + 14, window.innerWidth - tip.offsetWidth - 8);
    const y = Math.min(evt.clientY + 14, window.innerHeight - tip.offsetHeight - 8);
    tip.style.left = x + 'px'; tip.style.top = y + 'px';
  }
  const hideTip = () => { tip.style.display = 'none'; };

  function card(parent, title, sub) {
    const c = el('div', { class: 'card' }, parent);
    el('h3', { text: title }, c);
    if (sub) el('div', { class: 'sub', text: sub }, c);
    return c;
  }
  function legend(parent, keys, dashed) {
    const lg = el('div', { class: 'legend' }, parent);
    for (const a of keys) {
      const s = el('span', {}, lg);
      el('span', { class: 'key-line', style: `background:${COLOR[a]}` }, s);
      s.appendChild(document.createTextNode(LABEL[a]));
    }
    if (dashed) {
      const s = el('span', {}, lg);
      el('span', { class: 'key-dash' }, s);
      s.appendChild(document.createTextNode(dashed));
    }
  }
  function niceStep(raw) {
    const e = 10 ** Math.floor(Math.log10(raw || 1)), f = raw / e;
    return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * e;
  }
  function niceTicks(lo, hi, n) {
    const step = niceStep((hi - lo) / n), out = [];
    for (let v = Math.ceil(lo / step) * step; v <= hi + 1e-9; v += step) out.push(+v.toFixed(6));
    return out;
  }

  // Line chart with crosshair. series: [{key, name, points: [[x, y], ...]}]; vlines: [{x, label}]
  function lineChart(parent, opt) {
    const W = Math.max(280, parent.clientWidth - 32), H = 240, M = { l: 52, r: 16, t: 14, b: 38 };
    const pts = opt.series.flatMap(s => s.points).filter(p => p[1] !== null && (!opt.logY || p[1] > 0));
    if (!pts.length) { el('div', { class: 'sub', text: 'No data.' }, parent); return; }
    const xMin = opt.xMin ?? Math.min(...pts.map(p => p[0])), xMax = Math.max(...pts.map(p => p[0]), ...(opt.vlines || []).map(v => v.x));
    let yMin = opt.logY ? Math.min(...pts.map(p => p[1])) : 0, yMax = Math.max(...pts.map(p => p[1]), opt.refY || 0, opt.yMaxMin || 0);
    if (opt.identity) yMax = Math.max(yMax, xMax);
    let ticks;
    if (opt.logY) {
      const lo = Math.floor(Math.log10(yMin)), hi = Math.ceil(Math.log10(yMax));
      yMin = 10 ** lo; yMax = 10 ** Math.max(hi, lo + 1); ticks = [];
      for (let e = lo; e <= Math.log10(yMax); e++) ticks.push(10 ** e);
    } else {
      const step = niceStep(yMax / 4); yMax = Math.ceil(yMax / step) * step || 1; ticks = [];
      for (let v = 0; v <= yMax + 1e-9; v += step) ticks.push(v);
    }
    const sx = x => M.l + (x - xMin) / ((xMax - xMin) || 1) * (W - M.l - M.r);
    const sy = y => opt.logY
      ? H - M.b - (Math.log10(y) - Math.log10(yMin)) / (Math.log10(yMax) - Math.log10(yMin)) * (H - M.t - M.b)
      : H - M.b - (y - yMin) / ((yMax - yMin) || 1) * (H - M.t - M.b);
    const svg = el('svg:svg', { viewBox: `0 0 ${W} ${H}`, role: 'img', 'aria-label': opt.title }, parent);
    for (const t of ticks) {
      el('svg:line', { x1: M.l, x2: W - M.r, y1: sy(t), y2: sy(t), stroke: 'var(--grid)', 'stroke-width': 1 }, svg);
      el('svg:text', { x: M.l - 6, y: sy(t) + 4, 'text-anchor': 'end', text: compact(t) }, svg);
    }
    el('svg:line', { x1: M.l, x2: W - M.r, y1: H - M.b, y2: H - M.b, stroke: 'var(--axis)', 'stroke-width': 1 }, svg);
    for (const t of (opt.xTicks || niceTicks(xMin, xMax, 6))) el('svg:text', { x: sx(t), y: H - M.b + 16, 'text-anchor': 'middle', text: compact(t) }, svg);
    el('svg:text', { x: (M.l + W - M.r) / 2, y: H - 2, 'text-anchor': 'middle', class: 'label', text: opt.xLabel }, svg);
    el('svg:text', { x: 12, y: M.t + (H - M.t - M.b) / 2, 'text-anchor': 'middle', class: 'label',
                     transform: `rotate(-90 12 ${M.t + (H - M.t - M.b) / 2})`, text: opt.yLabel }, svg);
    if (opt.refY) el('svg:line', { x1: M.l, x2: W - M.r, y1: sy(opt.refY), y2: sy(opt.refY), stroke: 'var(--muted)', 'stroke-width': 1, 'stroke-dasharray': '4 4' }, svg);
    if (opt.identity) el('svg:line', { x1: sx(xMin), y1: sy(Math.max(xMin, 0)), x2: sx(xMax), y2: sy(xMax), stroke: 'var(--muted)', 'stroke-width': 1, 'stroke-dasharray': '4 4' }, svg);
    for (const v of (opt.vlines || [])) {
      el('svg:line', { x1: sx(v.x), x2: sx(v.x), y1: M.t, y2: H - M.b, stroke: 'var(--muted)', 'stroke-width': 1, 'stroke-dasharray': '4 4' }, svg);
      el('svg:text', { x: sx(v.x) + 4, y: M.t + 10, text: v.label }, svg);
    }
    for (const s of opt.series) {
      const valid = s.points.filter(p => p[1] !== null && (!opt.logY || p[1] > 0));
      if (!valid.length) continue;
      el('svg:path', { d: valid.map((p, i) => `${i ? 'L' : 'M'}${sx(p[0]).toFixed(1)},${sy(p[1]).toFixed(1)}`).join(''),
                       fill: 'none', stroke: COLOR[s.key], 'stroke-width': 2, 'stroke-linejoin': 'round', 'stroke-linecap': 'round' }, svg);
      if (opt.markers) for (const p of valid) el('svg:circle', { cx: sx(p[0]), cy: sy(p[1]), r: 4, fill: COLOR[s.key], stroke: 'var(--surface)', 'stroke-width': 2 }, svg);
    }
    const cross = el('svg:line', { y1: M.t, y2: H - M.b, stroke: 'var(--axis)', 'stroke-width': 1, visibility: 'hidden' }, svg);
    const hit = el('svg:rect', { x: M.l, y: M.t, width: W - M.l - M.r, height: H - M.t - M.b, fill: 'transparent', tabindex: 0 }, svg);
    const xs = [...new Set(pts.map(p => p[0]))].sort((a, b) => a - b);
    hit.addEventListener('pointermove', (evt) => {
      const r = svg.getBoundingClientRect();
      const x = xMin + ((evt.clientX - r.left) * W / r.width - M.l) / (W - M.l - M.r) * (xMax - xMin);
      const nx = opt.snap === false ? x : xs.reduce((b, v) => Math.abs(v - x) < Math.abs(b - x) ? v : b, xs[0]);
      cross.setAttribute('x1', sx(nx)); cross.setAttribute('x2', sx(nx)); cross.setAttribute('visibility', 'visible');
      const rows = [];
      for (const s of opt.series) {
        const near = s.points.reduce((b, p) => (b === null || Math.abs(p[0] - nx) < Math.abs(b[0] - nx)) ? p : b, null);
        if (near && near[1] !== null && Math.abs(near[0] - nx) <= (opt.tolerance ?? 1e-9)) rows.push({ color: COLOR[s.key], value: fmt(near[1]) + ' ' + opt.unit, name: s.name });
      }
      showTip(evt, `${opt.xHead}: ${fmt(nx)}`, rows);
    });
    hit.addEventListener('pointerleave', () => { cross.setAttribute('visibility', 'hidden'); hideTip(); });
  }

  // Horizontal bars per architecture (or per condition), value at the tip, tooltip on hover/focus.
  function bars(parent, title, unit, better, entries, footer) {
    entries = entries.filter(e => e.stats);
    if (!entries.length) return;
    const c = card(parent, title, `${unit ? unit + ' · ' : ''}${better} is better · median across runs`);
    const wrap = el('div', { class: 'bars' }, c);
    const max = Math.max(...entries.map(e => Math.abs(e.stats.median)), 1e-9);
    for (const e of entries) {
      const r = el('div', { class: 'row' }, wrap);
      el('span', { text: e.label }, r);
      const track = el('div', { class: 'track' }, r);
      const b = el('div', { class: 'bar', tabindex: 0, style: `width:${Math.max(Math.abs(e.stats.median) / max * 100, 0.5)}%;background:${e.color}` }, track);
      el('span', { class: 'val', text: fmt(e.stats.median, unit) }, r);
      const show = (evt) => showTip(evt, title, [{ color: e.color, value: `${fmt(e.stats.median, unit)} ${unit}`, name: `${e.label} · IQR ${fmt(e.stats.q1, unit)}–${fmt(e.stats.q3, unit)} · n=${e.stats.n}` }]);
      b.addEventListener('pointermove', show);
      b.addEventListener('focus', () => { const rr = b.getBoundingClientRect(); show({ clientX: rr.right, clientY: rr.top }); });
      b.addEventListener('pointerleave', hideTip); b.addEventListener('blur', hideTip);
    }
    if (footer) el('div', { class: 'sub', style: 'margin-top:8px', text: footer }, c);
  }
  function metricBars(parent, experiment, key) {
    const row = (DATA.summary[experiment] || {})[key], m = DATA.metrics[key];
    if (!row || !m) return;
    bars(parent, m.label, m.unit, m.better, ARCHS.map(a => ({ label: LABEL[a], color: COLOR[a], stats: row[a] })),
         row.p === undefined || row.p === null ? null : `Δ ${dText(row.delta_pct)} · Mann-Whitney p = ${pText(row.p)}`);
  }

  function summaryTable(parent, experiment) {
    const c = el('div', { class: 'card table-wrap', style: 'margin-top:16px' }, parent);
    el('h3', { text: 'All metrics' }, c);
    el('div', { class: 'sub', text: `Median [IQR] across runs · Δ ${LABEL[ARCHS[1]].toLowerCase()} vs. ${LABEL[ARCHS[0]].toLowerCase()} · p: two-sided exact Mann-Whitney U · δ: Cliff's delta` }, c);
    const table = el('table', {}, c);
    const hr = el('tr', {}, el('thead', {}, table));
    for (const h of ['Metric', LABEL[ARCHS[0]], LABEL[ARCHS[1]], 'Δ', 'p', 'δ']) el('th', { text: h }, hr);
    const tb = el('tbody', {}, table);
    for (const key of DATA.metric_order) {
      const row = (DATA.summary[experiment] || {})[key]; if (!row) continue;
      const m = DATA.metrics[key], tr = el('tr', {}, tb);
      el('td', { text: m.label + (m.unit ? ` (${m.unit})` : '') }, tr);
      for (const a of ARCHS) {
        const st = row[a];
        el('td', { text: st ? (st.n > 1 ? `${fmt(st.median, m.unit)} [${fmt(st.q1, m.unit)}–${fmt(st.q3, m.unit)}]` : fmt(st.median, m.unit)) : '–' }, tr);
      }
      el('td', { text: dText(row.delta_pct) }, tr);
      el('td', { text: pText(row.p) }, tr);
      el('td', { text: row.cliff === null || row.cliff === undefined ? '–' : (row.cliff > 0 ? '+' : '') + row.cliff.toFixed(2) }, tr);
    }
  }
  function curveTable(parent, rows, keyLabel) {
    const c = el('div', { class: 'card table-wrap', style: 'margin-top:16px' }, parent);
    el('h3', { text: 'Capacity curve' }, c);
    const t = el('table', {}, c);
    const hr = el('tr', {}, el('thead', {}, t));
    for (const h of ['Offered (req/s)', 'Variant', 'Achieved (req/s)', 'p50 (ms)', 'p95 (ms)', 'p99 (ms)', 'Errors (%)', 'Dropped']) el('th', { text: h }, hr);
    const tb = el('tbody', {}, t);
    for (const r of rows) {
      const tr = el('tr', {}, tb);
      for (const v of [String(r.target_rps), keyLabel(r), fmt(r.achieved_rps), fmt(r.p50), fmt(r.p95), fmt(r.p99), fmt(r.error_pct, '%'), fmt(r.dropped)]) el('td', { text: v }, tr);
    }
  }
  function curveCharts(grid, rows, keyOf) {
    const keys = [...new Set(rows.map(keyOf))];
    const xTicks = [...new Set(rows.map(r => r.target_rps))];
    const c1 = card(grid, 'p95 latency vs. offered load', 'Submit request · log scale · median across runs');
    legend(c1, keys, 'SLO 500 ms');
    lineChart(c1, { title: 'p95 latency vs offered load', logY: true, markers: true, refY: 500, xMin: 0, unit: 'ms', xLabel: 'Offered load (req/s)', yLabel: 'p95 latency (ms)', xHead: 'Offered', xTicks,
      series: keys.map(k => ({ key: k, name: LABEL[k], points: rows.filter(r => keyOf(r) === k).map(r => [r.target_rps, r.p95]) })) });
    const c2 = card(grid, 'Achieved vs. offered throughput', 'Successful requests per second · median across runs');
    legend(c2, keys, 'Ideal (achieved = offered)');
    lineChart(c2, { title: 'Achieved vs offered throughput', markers: true, identity: true, xMin: 0, unit: 'req/s', xLabel: 'Offered load (req/s)', yLabel: 'Achieved (req/s)', xHead: 'Offered', xTicks,
      series: keys.map(k => ({ key: k, name: LABEL[k], points: rows.filter(r => keyOf(r) === k).map(r => [r.target_rps, r.achieved_rps]) })) });
  }
  function memoryChart(grid, title, sub, runs, svc) {
    const withData = runs.filter(r => r.memory && r.memory[svc] && r.memory[svc].length);
    if (!withData.length) return;
    const c = card(grid, title, sub);
    legend(c, ARCHS.filter(a => withData.some(r => r.arch === a)));
    lineChart(c, { title, unit: 'MB', xLabel: 'Time (s)', yLabel: 'Memory (MB)', xHead: 'Time (s)', snap: false, tolerance: 5,
      series: withData.map(r => ({ key: r.arch, name: `${LABEL[r.arch]} run ${r.run}`, points: r.memory[svc] })) });
  }

  const meta = DATA.meta, d = meta.docker || {}, h = meta.host || {}, repo = meta.hybrid_repo || {};
  document.getElementById('meta').textContent = `Started ${meta.started || '?'} · preset ${(meta.config || {}).Preset || '?'} · Docker ${d.version || '?'}, ${d.cpus || '?'} CPUs · `
    + `${h.cpu || ''} ${h.power_mode_ac ? '· power mode ' + h.power_mode_ac : ''} · hybrid ${repo.branch || '?'}@${repo.commit || '?'}${repo.dirty ? ' (uncommitted changes)' : ''}`
    + ((meta.preflight_warnings || []).length ? ` · pre-flight warnings: ${meta.preflight_warnings.join('; ')}` : '');

  const content = document.getElementById('content');
  for (const experiment of DATA.experiments) {
    el('h2', { text: DATA.titles[experiment] }, content);
    el('p', { class: 'note', text: NOTES[experiment] }, content);
    const grid = el('div', { class: 'grid' }, content);

    if (experiment === 'realistic' || experiment === 'stubbed') {
      const rows = DATA.curves.filter(r => r.experiment === experiment);
      curveCharts(grid, rows, r => r.arch);
      memoryChart(grid, 'API memory during the capacity test', 'docker stats, MB · one line per run', DATA.series.capacity[experiment] || [], 'api');
      memoryChart(grid, 'Functions host memory during the capacity test', 'Hybrid only · docker stats, MB · one line per run', DATA.series.capacity[experiment] || [], 'functions');
      const bg = el('div', { class: 'grid' }, content);
      for (const key of ['durability_delivered_pct', 'max_sustainable_rps', 'lat_p50', 'lat_p95', 'cap_api_cpu_ms_per_req', 'cap_api_cpu_top_pct', 'cap_fn_cpu_top_pct', 'cap_api_mem_peak_mb', 'idle_api_mem_mb', 'email_delay_p95', 'startup_s'])
        metricBars(bg, experiment, key);
      summaryTable(content, experiment);
      curveTable(content, rows, r => LABEL[r.arch]);
    } else if (experiment === 'fanout') {
      const rows = DATA.fanout, keys = ARCHS.filter(a => rows.some(r => r.arch === a)), xTicks = [...new Set(rows.map(r => r.approvers))];
      const c1 = card(grid, 'Submit latency vs. approvers', 'p50 · median across runs'); legend(c1, keys);
      lineChart(c1, { title: 'Submit latency vs approvers', markers: true, xMin: 0, unit: 'ms', xLabel: 'Approvers per request', yLabel: 'p50 latency (ms)', xHead: 'Approvers', xTicks,
        series: keys.map(a => ({ key: a, name: LABEL[a], points: rows.filter(r => r.arch === a).map(r => [r.approvers, r.p50]) })) });
      const c2 = card(grid, 'Notification delay vs. approvers', 'p95, request to email · median across runs'); legend(c2, keys);
      lineChart(c2, { title: 'Notification delay vs approvers', markers: true, xMin: 0, unit: 'ms', xLabel: 'Approvers per request', yLabel: 'p95 delay (ms)', xHead: 'Approvers', xTicks,
        series: keys.map(a => ({ key: a, name: LABEL[a], points: rows.filter(r => r.arch === a).map(r => [r.approvers, r.delay_p95]) })) });
      const bg = el('div', { class: 'grid' }, content);
      for (const key of ['fanout_slope_ms', 'fanout_p50_max', 'fanout_delay_p95_max']) metricBars(bg, experiment, key);
      summaryTable(content, experiment);
    } else if (experiment === 'outage') {
      const runs = DATA.series.outage, keys = ARCHS.filter(a => runs.some(r => r.arch === a));
      const med = (xs) => { xs = xs.filter(v => v !== null && v !== undefined).sort((a, b) => a - b); return xs.length ? xs[Math.floor(xs.length / 2)] : null; };
      const vlines = [];
      const restored = med(runs.map(r => r.restored_s)); if (restored !== null) vlines.push({ x: restored, label: 'provider back' });
      const replay = med(runs.map(r => r.replay_s)); if (replay !== null) vlines.push({ x: replay, label: 'DLQ replay' });
      const c1 = card(grid, 'Notifications delivered over time', '% of expected, cumulative · one line per run'); legend(c1, keys);
      lineChart(c1, { title: 'Delivered over time', unit: '%', xMin: 0, yMaxMin: 100, xLabel: 'Seconds since outage start', yLabel: 'Delivered (%)', xHead: 'Time (s)', snap: false, tolerance: 15, vlines,
        series: runs.map(r => ({ key: r.arch, name: `${LABEL[r.arch]} run ${r.run}`, points: r.timeline })) });
      const bg = el('div', { class: 'grid' }, content);
      for (const key of ['outage_delivered_pct', 'outage_dead_lettered_pct', 'outage_after_replay_pct', 'outage_recovery_s', 'outage_failed_calls_per_msg', 'outage_duplicates'])
        metricBars(bg, experiment, key);
      summaryTable(content, experiment);
    } else if (experiment === 'soak') {
      memoryChart(grid, 'API memory during the soak', 'docker stats, MB · one line per run', DATA.series.soak_memory, 'api');
      memoryChart(grid, 'Functions host memory during the soak', 'Hybrid only · one line per run', DATA.series.soak_memory, 'functions');
      const lat = DATA.series.soak_latency, keys = ARCHS.filter(a => lat.some(r => r.arch === a));
      const c3 = card(grid, 'Submit latency per minute', 'p95 · one line per run'); legend(c3, keys);
      lineChart(c3, { title: 'Submit latency per minute', markers: true, unit: 'ms', xLabel: 'Minute', yLabel: 'p95 latency (ms)', xHead: 'Minute',
        series: lat.map(r => ({ key: r.arch, name: `${LABEL[r.arch]} run ${r.run}`, points: r.points })) });
      const bg = el('div', { class: 'grid' }, content);
      for (const key of ['soak_api_mem_growth', 'soak_api_mem_end', 'soak_fn_mem_growth', 'soak_api_cpu_pct', 'soak_fn_cpu_pct', 'soak_p95_last', 'soak_delay_p95'])
        metricBars(bg, experiment, key);
      summaryTable(content, experiment);
    } else if (experiment === 'highload') {
      const rows = DATA.curves.filter(r => (r.experiment === 'highload' || r.experiment === 'stubbed') && r.arch === 'original');
      const keyOf = r => r.experiment === 'highload' ? 'on' : 'off';
      curveCharts(grid, rows, keyOf);
      const bg = el('div', { class: 'grid' }, content);
      for (const [key, c] of Object.entries(DATA.highload)) {
        const m = DATA.highload_labels[key];
        bars(bg, m.label, m.unit, m.better, [{ label: 'Effects off', color: COLOR.off, stats: c.a.stats }, { label: 'Effects on', color: COLOR.on, stats: c.b.stats }],
             c.p === undefined || c.p === null ? null : `Δ ${dText(c.delta_pct)} · Mann-Whitney p = ${pText(c.p)}`);
      }
      curveTable(content, rows, r => LABEL[keyOf(r)]);
    }
  }
})();
</script>
</body>
</html>
"""


def write_html(root, report):
    def stats_only(row):
        return {k: (v["stats"] if isinstance(v, dict) and "stats" in v else v) for k, v in row.items()}

    summary = {}
    for (experiment, key), row in report["summary"].items():
        summary.setdefault(experiment, {})[key] = stats_only(row)
    data = {
        "meta": report["meta"],
        "archs": list(ARCHS),
        "experiments": report["experiments"],
        "titles": EXPERIMENT_TITLE,
        "metrics": {k: {"label": l, "unit": u, "better": b} for k, l, u, b, _, _ in METRICS},
        "metric_order": [m[0] for m in METRICS],
        "summary": summary,
        "highload": {k: {"a": {"stats": c["a"]["stats"]}, "b": {"stats": c["b"]["stats"]}, "p": c.get("p"), "delta_pct": c.get("delta_pct")}
                     for k, c in report["highload"].items()},
        "highload_labels": {k: {"label": l, "unit": u, "better": METRIC_INFO.get(k, (k, l, u, "lower"))[3]} for k, l, u in HIGHLOAD_COMPARE},
        "curves": report["curves"],
        "fanout": report["fanout"],
        "series": report["series"],
    }
    payload = json.dumps(data, default=str).replace("</", "<\\/")
    title = f"{LABEL[ARCHS[0]].lower()} vs. {LABEL[ARCHS[1]].lower()}"
    (root / "report.html").write_text(HTML_TEMPLATE.replace("__TITLE__", title).replace("__DATA__", payload), encoding="utf-8")


def parse_args(argv):
    if len(argv) == 2:
        return argv[1], DEFAULT_PAIR
    if len(argv) == 4 and argv[2] == "--compare":
        pair = tuple(a.strip() for a in argv[3].split(","))
        if len(pair) == 2 and pair[0] != pair[1] and all(a in LABEL for a in pair):
            return argv[1], pair
    return None, None


if __name__ == "__main__":
    results_dir, compared = parse_args(sys.argv)
    if results_dir is None:
        print(__doc__)
        sys.exit(2)
    sys.exit(main(results_dir, compared))
