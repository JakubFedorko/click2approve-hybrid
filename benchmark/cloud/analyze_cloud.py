"""Analysis of the cloud test (run-cloud.ps1): original vs. hybrid (vs. hybridrp) on identical Azure resources.

Usage:  python analyze_cloud.py <results/cloud-run-folder>

Reads   <run>/<leg>/rep<N>/      k6 summaries (warmup/latency/capacity/coldprobe .json), e-mail mock samples
                                 (*-email.json), clock offsets (clock-before/after.json), trial-meta.json
        <run>/probe/probe<N>/    extra cold-start probes
        <run>/azure/             Azure Monitor metrics and Function logs collected before deletion
Writes  <run>/report.md, cloud_summary.csv, cloud_capacity.csv, cloud_coldstart.csv, cloud_resources.csv

Notification delay = arrival at the mock (mock clock) - send time written into the address by k6 (k6 clock).
k6 and the mock run on different hosts in Azure, so every delay is corrected by the measured clock offset
(mock - k6, mean of the measurements before and after the trial; its error bound is reported).
Standard library only.
"""

import csv
import json
import math
import statistics
import sys
from datetime import datetime, timezone
from pathlib import Path

LEGS = ["original", "hybrid", "hybridrp"]
LABEL = {"original": "original", "hybrid": "hybrid (1st iteration)", "hybridrp": "hybrid + patterns (2nd iteration)", "probe": "hybrid (probe)"}

# List prices, EUR, Sweden Central, pay-as-you-go (Azure Retail Prices API, December 2026).
PRICE = {
    "plan_p1v3_hour": 0.1623,
    "mysql_vcore_hour": 0.0820,
    "mysql_storage_gb_month": 0.1249,
    "servicebus_standard_hour": 0.0123,
    "functions_gb_s": 0.000014,          # Consumption execution time, after 400,000 GB-s free per month
    "functions_per_million": 0.169,      # Consumption executions, after 1 M free per month
    "aci_vcpu_hour": 0.0425,
    "aci_gb_hour": 0.0047,
    "acr_basic_day": 0.155,
    "log_gb": 2.6,
}
HOURS_PER_MONTH = 730


# ── helpers ────────────────────────────────────────────────────────────────────────────────────
def load(path):
    try:
        with open(path, encoding="utf-8-sig") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def pct(values, p):
    if not values:
        return None
    s = sorted(values)
    k = (len(s) - 1) * p / 100.0
    lo, hi = int(math.floor(k)), int(math.ceil(k))
    return s[lo] + (s[hi] - s[lo]) * (k - lo)


def mean(values):
    values = [v for v in values if v is not None]
    return statistics.fmean(values) if values else None


def sd(values):
    values = [v for v in values if v is not None]
    return statistics.stdev(values) if len(values) > 1 else None


def fmt(x, digits=1):
    if x is None:
        return "–"
    if isinstance(x, float) and (math.isnan(x) or math.isinf(x)):
        return "–"
    return f"{x:.{digits}f}"


def fmt_pm(values, digits=1):
    m, s = mean(values), sd(values)
    if m is None:
        return "–"
    return f"{m:.{digits}f}" + (f" ± {s:.{digits}f}" if s is not None else "")


def parse_time(text):
    if not text:
        return None
    text = text.replace("Z", "+00:00")
    try:
        return datetime.fromisoformat(text)
    except ValueError:
        return None


def ms_to_dt(ms):
    return datetime.fromtimestamp(ms / 1000.0, tz=timezone.utc)


# ── one trial ──────────────────────────────────────────────────────────────────────────────────
def clock_offset(trial_dir):
    """Mock clock minus k6 clock (ms) and its error bound, from clock-before/after.json."""
    offsets, bounds = [], []
    for name in ("clock-before.json", "clock-after.json"):
        c = load(trial_dir / name)
        if c and c.get("offset_ms") is not None:
            offsets.append(float(c["offset_ms"]))
            bounds.append(float(c.get("bound_ms") or 0.0))
    if not offsets:
        return 0.0, None, False
    return statistics.fmean(offsets), max(bounds) if bounds else None, True


def email_delays(email, offset):
    """Corrected (send_ms_k6, delay_ms) pairs from a mock /stats?raw=1 dump."""
    if not email:
        return []
    out = []
    for receive_ms, delay_ms in email.get("samples") or []:
        sent_k6 = receive_ms - delay_ms               # exactly the timestamp k6 wrote into the address
        out.append((sent_k6, delay_ms - offset))
    return out


def step_stats(step, seconds):
    lat = step.get("latency_ms") or {}
    return {
        "target_rps": step.get("target_rps"),
        "achieved_rps": (step.get("ok") or 0) / seconds if seconds else None,
        "ok": step.get("ok") or 0,
        "failed": step.get("failed") or 0,
        "dropped": step.get("dropped") or 0,
        "p50": lat.get("med"),
        "p95": lat.get("p95"),
        "p99": lat.get("p99"),
        "window_start_ms": step.get("window_start_ms"),
        "window_end_ms": step.get("window_end_ms"),
    }


def analyse_trial(leg, trial_dir):
    status = load(trial_dir / "status.json") or {}
    meta = load(trial_dir / "trial-meta.json") or {}
    offset, bound, measured = clock_offset(trial_dir)
    t = {"leg": leg, "trial": trial_dir.name, "status": status.get("status", "missing"), "offset_ms": offset,
         "offset_bound_ms": bound, "offset_measured": measured, "meta": meta}

    lat = load(trial_dir / "latency.json")
    if lat and lat.get("steps"):
        s = step_stats(lat["steps"][0], lat.get("step_seconds") or 0)
        t["latency"] = s
        email = load(trial_dir / "latency-email.json")
        delays = [d for _, d in email_delays(email, offset)]
        t["latency_email"] = {
            "expected": (email or {}).get("expected"),
            "delivered": (email or {}).get("unique_recipients"),
            "duplicates": (email or {}).get("duplicates"),
            "p50": pct(delays, 50), "p95": pct(delays, 95), "p99": pct(delays, 99), "max": max(delays) if delays else None,
        }

    cap = load(trial_dir / "capacity.json")
    if cap and cap.get("steps"):
        seconds = cap.get("step_seconds") or 0
        steps = [step_stats(s, seconds) for s in cap["steps"]]
        email = load(trial_dir / "capacity-email.json")
        pairs = email_delays(email, offset)
        # The steps are back-to-back k6 scenarios. Each sends its last request exactly at its window end,
        # the same instant as the next step's first request, so the two cannot be told apart by send time
        # and a step's count can differ from 3 x ok by one request. Each step therefore runs until the
        # next one starts and the last one until the end, so the steps add up to the phase total.
        for i, s in enumerate(steps):
            lo = s["window_start_ms"]
            if lo is None:
                continue
            nxt = steps[i + 1]["window_start_ms"] if i + 1 < len(steps) else None
            hi = nxt if nxt is not None else float("inf")
            d = [delay for sent, delay in pairs if lo <= sent < hi]
            s["email_count"] = len(d)
            s["email_expected"] = s["ok"] * ((cap.get("approvers") or 3))
            s["email_p50"], s["email_p95"], s["email_max"] = pct(d, 50), pct(d, 95), (max(d) if d else None)
        load_end = steps[-1]["window_end_ms"] if steps else None
        last_mock = (email or {}).get("last_ms")
        t["capacity"] = steps
        t["capacity_email"] = {
            "expected": (email or {}).get("expected"),
            "delivered": (email or {}).get("unique_recipients"),
            "duplicates": (email or {}).get("duplicates"),
            # Last notification after the end of the load, both on the k6 clock.
            "drain_after_load_s": ((last_mock - offset - load_end) / 1000.0) if (last_mock and load_end) else None,
            # When rep.sh stopped waiting for the drain (k6 clock): the end of the trial's Functions work.
            "saved_ms": (email or {}).get("saved_ms"),
        }

    probe = load(trial_dir / "coldprobe.json")
    if probe and probe.get("steps"):
        email = load(trial_dir / "coldprobe-email.json")
        delays = sorted(d for _, d in email_delays(email, offset))
        t["coldprobe"] = {
            "submit_ms": (probe["steps"][0].get("latency_ms") or {}).get("med"),
            "expected": (email or {}).get("expected"),
            "delivered": (email or {}).get("unique_recipients"),
            "first_ms": delays[0] if delays else None,
            "last_ms": delays[-1] if delays else None,
            "idle_min": meta.get("functions_idle_min"),
        }
    return t


# ── Azure Monitor / logs ───────────────────────────────────────────────────────────────────────
def load_metrics(azure_dir):
    """{resource-name: {metric: [(datetime, {aggregation: value})]}} from metrics-<name>.json."""
    out = {}
    for path in azure_dir.glob("metrics-*.json"):
        if path.name.endswith("-per-queue.json"):
            continue
        name = path.stem[len("metrics-"):]
        series = load(path) or []
        metrics = {}
        for m in series:
            metric = (m.get("name") or {}).get("value")
            points = []
            for ts in m.get("timeseries") or []:
                for d in ts.get("data") or []:
                    when = parse_time(d.get("timeStamp"))
                    if when:
                        points.append((when, {k: d.get(k) for k in ("average", "maximum", "total", "count") if d.get(k) is not None}))
            metrics[metric] = sorted(points, key=lambda p: p[0])
        out[name] = metrics
    return out


def window_values(points, start, end, aggregation):
    return [v[aggregation] for when, v in points if start <= when < end and aggregation in v]


def find_resource(metrics, prefix):
    for name in metrics:
        if name.startswith(prefix):
            return metrics[name]
    return {}


def log_table(azure_dir, name):
    data = load(azure_dir / f"logs-{name}.json")
    if not data or not data.get("tables"):
        return []
    table = data["tables"][0]
    cols = [c["name"] for c in table["columns"]]
    return [dict(zip(cols, row)) for row in table["rows"]]


def trial_window(t):
    """Measured window of a trial (UTC datetimes): from the first latency step to the end of the
    notification drain after the capacity phase (a hybrid backlog can outlast the load by minutes)."""
    starts, ends = [], []
    for key in ("latency",):
        s = t.get(key)
        if s and s.get("window_start_ms"):
            starts.append(s["window_start_ms"]); ends.append(s["window_end_ms"])
    for s in t.get("capacity") or []:
        if s.get("window_start_ms"):
            starts.append(s["window_start_ms"]); ends.append(s["window_end_ms"])
    if not starts:
        return None
    drained = (t.get("capacity_email") or {}).get("saved_ms") or 0
    return ms_to_dt(min(starts)), ms_to_dt(max(max(ends), drained) + 60_000)


def resources_for_trial(t, metrics, executions):
    w = trial_window(t)
    if not w:
        return {}
    cap = t.get("capacity") or []
    cap_w = (ms_to_dt(cap[0]["window_start_ms"]), ms_to_dt(cap[-1]["window_end_ms"])) if cap and cap[0].get("window_start_ms") else w
    plan = find_resource(metrics, "asp-c2a-api")
    mysql = find_resource(metrics, "mysql-c2a")
    func = find_resource(metrics, "func-c2a")
    r = {
        "plan_cpu_avg_capacity": mean(window_values(plan.get("CpuPercentage", []), *cap_w, "average")),
        "plan_cpu_max_capacity": max(window_values(plan.get("CpuPercentage", []), *cap_w, "maximum") or [None], key=lambda x: x or 0),
        "plan_mem_max": max(window_values(plan.get("MemoryPercentage", []), *w, "maximum") or [None], key=lambda x: x or 0),
        "mysql_cpu_max_capacity": max(window_values(mysql.get("cpu_percent", []), *cap_w, "maximum") or [None], key=lambda x: x or 0),
        "func_executions": sum(window_values(func.get("FunctionExecutionCount", []), *w, "total")) if func else None,
        # FunctionExecutionUnits are MB-milliseconds; billing uses GB-seconds.
        "func_gb_s": (sum(window_values(func.get("FunctionExecutionUnits", []), *w, "total")) / 1024 / 1000) if func else None,
    }
    rows = [x for x in executions if w[0] <= (parse_time(x.get("minute")) or w[0]) < w[1]]
    r["func_instances_max"] = max((x.get("instances") or 0 for x in rows), default=None) if rows else None
    return r


# ── report ─────────────────────────────────────────────────────────────────────────────────────
def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    run = Path(sys.argv[1])
    state = load(run / "state.json") or {}
    azure_dir = run / "azure"
    metrics = load_metrics(azure_dir) if azure_dir.exists() else {}
    executions = log_table(azure_dir, "executions-per-minute")
    # Executions per minute arrive per function; instances per minute = max over functions.
    per_minute = {}
    for row in executions:
        key = row.get("minute")
        cur = per_minute.setdefault(key, {"minute": key, "executions": 0, "instances": 0})
        cur["executions"] += row.get("executions") or 0
        cur["instances"] = max(cur["instances"], row.get("instances") or 0)
    executions = list(per_minute.values())

    trials = []
    for leg in LEGS + ["probe"]:
        leg_dir = run / leg
        if not leg_dir.exists():
            continue
        for trial_dir in sorted(p for p in leg_dir.iterdir() if p.is_dir()):
            t = analyse_trial(leg, trial_dir)
            t["resources"] = resources_for_trial(t, metrics, executions)
            trials.append(t)
    ok = [t for t in trials if t["status"] == "ok"]

    lines = [f"# Cloud test — {run.name}", ""]
    lines += [f"Resource group `{state.get('resource_group', '?')}` in {state.get('location', '?')}, created {state.get('created_utc', '?')}, "
              f"deleted {state.get('deleted_utc', 'not yet')}. Trials: {len(ok)} ok of {len(trials)}.", ""]
    bounds = [t["offset_bound_ms"] for t in ok if t.get("offset_bound_ms") is not None]
    offsets = [t["offset_ms"] for t in ok if t.get("offset_measured")]
    if offsets:
        lines += [f"Clock offset mock − k6: {fmt(min(offsets), 2)} … {fmt(max(offsets), 2)} ms (error bound ≤ {fmt(max(bounds or [0]), 2)} ms); "
                  "every notification delay below is corrected by it.", ""]

    # Summary per architecture.
    summary_rows = []
    lines += ["## Unloaded latency (2 req/s) and notification delay", "",
              "| Architecture | reps | submit p50 [ms] | submit p95 [ms] | submit p99 [ms] | notification p50 [ms] | notification p95 [ms] | notification p99 [ms] | delivered |",
              "|---|---|---|---|---|---|---|---|---|"]
    for leg in LEGS:
        ts = [t for t in ok if t["leg"] == leg and t.get("latency")]
        if not ts:
            continue
        g = lambda f: [f(t) for t in ts]
        delivered = sum((t.get("latency_email") or {}).get("delivered") or 0 for t in ts)
        expected = sum((t.get("latency_email") or {}).get("expected") or 0 for t in ts)
        row = {
            "architecture": leg, "reps": len(ts),
            "submit_p50": mean(g(lambda t: t["latency"]["p50"])), "submit_p95": mean(g(lambda t: t["latency"]["p95"])),
            "submit_p99": mean(g(lambda t: t["latency"]["p99"])),
            "notify_p50": mean(g(lambda t: t["latency_email"]["p50"])), "notify_p95": mean(g(lambda t: t["latency_email"]["p95"])),
            "notify_p99": mean(g(lambda t: t["latency_email"]["p99"])),
            "delivered": delivered, "expected": expected,
        }
        summary_rows.append(row)
        lines.append(f"| {LABEL[leg]} | {len(ts)} | {fmt_pm(g(lambda t: t['latency']['p50']))} | {fmt_pm(g(lambda t: t['latency']['p95']))} | "
                     f"{fmt_pm(g(lambda t: t['latency']['p99']))} | {fmt_pm(g(lambda t: t['latency_email']['p50']))} | "
                     f"{fmt_pm(g(lambda t: t['latency_email']['p95']))} | {fmt_pm(g(lambda t: t['latency_email']['p99']))} | {delivered}/{expected} |")
    lines += ["", "Mean ± standard deviation over repetitions of each repetition's percentile.", ""]

    # Capacity.
    cap_rows = []
    lines += ["## Capacity steps (side effects on)", "",
              "| Architecture | target [req/s] | achieved [req/s] | submit p95 [ms] | failed | dropped | notification p50 [ms] | notification p95 [ms] | notifications |",
              "|---|---|---|---|---|---|---|---|---|"]
    for leg in LEGS:
        ts = [t for t in ok if t["leg"] == leg and t.get("capacity")]
        if not ts:
            continue
        for i, step in enumerate(ts[0]["capacity"]):
            group = [t["capacity"][i] for t in ts if len(t["capacity"]) > i]
            row = {
                "architecture": leg, "target_rps": step["target_rps"],
                "achieved_rps": mean([s["achieved_rps"] for s in group]), "submit_p95": mean([s["p95"] for s in group]),
                "failed": sum(s["failed"] for s in group), "dropped": sum(s["dropped"] for s in group),
                "notify_p50": mean([s.get("email_p50") for s in group]), "notify_p95": mean([s.get("email_p95") for s in group]),
                "notify_count": sum(s.get("email_count") or 0 for s in group), "notify_expected": sum(s.get("email_expected") or 0 for s in group),
            }
            cap_rows.append(row)
            lines.append(f"| {LABEL[leg]} | {step['target_rps']} | {fmt(row['achieved_rps'])} | {fmt(row['submit_p95'])} | {row['failed']} | "
                         f"{row['dropped']} | {fmt(row['notify_p50'], 0)} | {fmt(row['notify_p95'], 0)} | {row['notify_count']} |")
    lines += ["", "Notifications are assigned to the step in which k6 sent the request (send time written into the address). "
              "A step's last request and the next step's first are sent at the same instant, so a step's count can "
              "differ from 3 × ok by one request (3 notifications); completeness is given for the whole phase below.", ""]
    lines += ["| Architecture | last notification after the end of the load [s] | delivered / expected | duplicates |", "|---|---|---|---|"]
    for leg in LEGS:
        ts = [t for t in ok if t["leg"] == leg and t.get("capacity_email")]
        if ts:
            e = [t["capacity_email"] for t in ts]
            lines.append(f"| {LABEL[leg]} | {fmt_pm([x['drain_after_load_s'] for x in e])} | {sum(x['delivered'] or 0 for x in e)}/"
                         f"{sum(x['expected'] or 0 for x in e)} | {sum(x['duplicates'] or 0 for x in e)} |")
    lines.append("")

    # Cold starts.
    cold_rows = []
    lines += ["## Cold starts of the Consumption-plan Functions", "",
              "| Trial | Functions idle before [min] | submit [ms] | first notification [ms] | last notification [ms] | delivered |",
              "|---|---|---|---|---|---|"]
    for t in trials:
        c = t.get("coldprobe")
        if not c:
            continue
        cold_rows.append({"leg": t["leg"], "trial": t["trial"], **{k: c[k] for k in ("idle_min", "submit_ms", "first_ms", "last_ms", "delivered", "expected")}})
        lines.append(f"| {t['leg']} {t['trial']} | {fmt(c['idle_min'])} | {fmt(c['submit_ms'])} | {fmt(c['first_ms'], 0)} | {fmt(c['last_ms'], 0)} | "
                     f"{c['delivered']}/{c['expected']} |")
    warm = [r["notify_p50"] for r in summary_rows if r["architecture"] == "hybrid"]
    if warm and warm[0] is not None:
        lines += ["", f"For comparison, the warm hybrid at 2 req/s: notification p50 {fmt(warm[0], 0)} ms."]
    starts = log_table(azure_dir, "host-starts")
    if starts:
        lines += ["", f"Function host start-ups logged: {len(starts)} (see azure/logs-host-starts.json)."]
    lines.append("")

    # Resources.
    res_rows = []
    lines += ["## Resource use (Azure Monitor, 1-minute grain)", "",
              "| Trial | plan CPU avg / max during capacity [%] | plan memory max [%] | MySQL CPU max [%] | Function executions | Function GB-s | Function instances (max per minute) |",
              "|---|---|---|---|---|---|---|"]
    for t in ok:
        r = t.get("resources") or {}
        if not r:
            continue
        res_rows.append({"leg": t["leg"], "trial": t["trial"], **r})
        lines.append(f"| {t['leg']} {t['trial']} | {fmt(r.get('plan_cpu_avg_capacity'))} / {fmt(r.get('plan_cpu_max_capacity'))} | {fmt(r.get('plan_mem_max'))} | "
                     f"{fmt(r.get('mysql_cpu_max_capacity'))} | {fmt(r.get('func_executions'), 0)} | {fmt(r.get('func_gb_s'), 1)} | {r.get('func_instances_max') or '–'} |")
    lines.append("")

    # Cost.
    lines += ["## Cost", ""]
    created, deleted = parse_time(state.get("created_utc")), parse_time(state.get("deleted_utc") or state.get("collected_utc"))
    if created and deleted:
        hours = (deleted - created).total_seconds() / 3600
        loadgen_h = float(state.get("loadgen_hours") or 0)
        test_cost = hours * (PRICE["plan_p1v3_hour"] + 2 * PRICE["mysql_vcore_hour"] + 64 * PRICE["mysql_storage_gb_month"] / HOURS_PER_MONTH
                             + PRICE["servicebus_standard_hour"] + PRICE["aci_vcpu_hour"] + PRICE["aci_gb_hour"] + PRICE["acr_basic_day"] / 24) \
            + loadgen_h * (2 * PRICE["aci_vcpu_hour"] + 4 * PRICE["aci_gb_hour"])
        lines += [f"Test: {hours:.2f} h from creation to deletion; estimated {test_cost:.2f} EUR at list prices "
                  "(Functions within the free grant, logs below the free 5 GB). The actual cost appears in Cost Management after 8–24 h.", ""]
    base = HOURS_PER_MONTH * (PRICE["plan_p1v3_hour"] + 2 * PRICE["mysql_vcore_hour"]) + 64 * PRICE["mysql_storage_gb_month"]
    sb = HOURS_PER_MONTH * PRICE["servicebus_standard_hour"]
    lines += ["Monthly cost of the always-on part at list prices (same for both): App Service P1v3 + MySQL GP 2 vCores + 64 GB = "
              f"{base:.0f} EUR. The hybrid adds Service Bus Standard ({sb:.0f} EUR base, 13 M operations included) and pay-per-use Functions:", ""]
    hybrid_res = [t["resources"] for t in ok if t["leg"] in ("hybrid", "hybridrp") and (t.get("resources") or {}).get("func_executions")]
    hybrid_req = [sum(s["ok"] for s in t["capacity"]) + (t.get("latency") or {}).get("ok", 0) for t in ok
                  if t["leg"] in ("hybrid", "hybridrp") and (t.get("resources") or {}).get("func_executions") and t.get("capacity")]
    if hybrid_res and hybrid_req:
        gb_s_per_req = sum(r["func_gb_s"] or 0 for r in hybrid_res) / max(1, sum(hybrid_req))
        exec_per_req = sum(r["func_executions"] or 0 for r in hybrid_res) / max(1, sum(hybrid_req))
        lines += ["| approval requests per month | executions | GB-s | Functions cost [EUR] |", "|---|---|---|---|"]
        for n in (10_000, 100_000, 1_000_000, 10_000_000):
            ex, gbs = n * exec_per_req, n * gb_s_per_req
            cost = max(0.0, ex - 1_000_000) / 1e6 * PRICE["functions_per_million"] + max(0.0, gbs - 400_000) * PRICE["functions_gb_s"]
            lines.append(f"| {n:,} | {ex:,.0f} | {gbs:,.0f} | {cost:.2f} |")
        lines += ["", f"Measured: {exec_per_req:.2f} executions and {gb_s_per_req:.3f} GB-s per approval request "
                  "(warm-up and seeding excluded; includes the workflow-event function)."]
    lines.append("")

    (run / "report.md").write_text("\n".join(lines), encoding="utf-8")
    write_csv(run / "cloud_summary.csv", summary_rows)
    write_csv(run / "cloud_capacity.csv", cap_rows)
    write_csv(run / "cloud_coldstart.csv", cold_rows)
    write_csv(run / "cloud_resources.csv", res_rows)
    print("\n".join(lines))


def write_csv(path, rows):
    if not rows:
        return
    keys = list(rows[0].keys())
    for r in rows[1:]:
        keys += [k for k in r if k not in keys]
    with open(path, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=keys)
        w.writeheader()
        w.writerows(rows)


if __name__ == "__main__":
    main()
