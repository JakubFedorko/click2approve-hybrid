# click2approve benchmark v2 — original vs. hybrid (vs. hybrid with reliability patterns)

A fair, repeatable comparison of the original (ASP.NET Core + in-process Hangfire) and the hybrid
(ASP.NET Core + Azure Service Bus + Azure Functions) architectures.

Three architectures (`-Architectures`, default all three):

| Name | What runs |
|---|---|
| `original` | the monolith; Hangfire sends notifications in-process |
| `hybrid` | first hybrid iteration: the API publishes to Service Bus inside the request; a failed send is redelivered at once, dead-lettered after 5 deliveries |
| `hybridrp` | second iteration: **the same images** as `hybrid` with `RELIABILITY_PATTERNS=true`, i.e. a transactional outbox in the API (`Reliability:Outbox:Enabled`) and retry with exponential back-off in the Functions (`Reliability:RetryBackoff:Enabled`; 8 retries, 30 s doubling to 10 min, ±20 % jitter) |

`hybridrp` takes part only in the experiments listed in `-PatternsExperiments` (default `realistic`,
`fanout`, `outage`; stubbed mode has no broker, and soak would add ~1.4 h). Both hybrid variants are
built from the working tree of the branch `reliability-patterns`, so `hybrid` is the first iteration *as configured*
(patterns switched off) and the build is identical; `meta.json` records the branch and commit.

## Quick start

```powershell
cd click2approve-hybrid\benchmark                          # in a clone of this repository
git worktree add ..\..\c2a-original original               # once: the code of both variants
git worktree add ..\..\c2a-hybrid reliability-patterns
.\run.ps1 -Preset quick -Suite all                          # smoke test of every experiment   (~1 h)
.\run.ps1 -Preset standard                                  # core suite, 5 runs per mode      (~3 h)
.\run.ps1 -Preset thorough -Suite all -OutDir results\final # everything, 10 core runs         (~13 h)
.\run.ps1 -Preset thorough -Suite all -OutDir results\final # same command again = resume
.\run.ps1 -Preset quick -Suite core,fanout,outage -Mode realistic -Architectures hybrid,hybridrp   # patterns smoke test
```

| Suite | What it measures | Runs (quick / standard / thorough) |
|---|---|---|
| `core` | **realistic** (side effects on) and **stubbed** (control) modes; select with `-Mode` | 1 / 5 / 10 |
| `fanout` | submit latency and notification delay for 1/3/5/10 approvers per request | 1 / 2 / 3 |
| `outage` | email provider down for 90 s during a burst; recovery, failed calls, dead letters, DLQ replay | 1 / 3 / 5 |
| `soak` | 8 req/s for 10 min; memory growth and latency stability | 1 / 2 / 3 |
| `highload` | original only, side effects on, stepped load to saturation (vs. stubbed original) | 1 / 2 / 3 |
| `all` | everything above | |

Pre-flight checks (AC power, Windows power mode, Docker CPUs/memory, foreign containers, disk) run
first and are stored in `meta.json`. Add `-Strict` to abort when one fails. `run.log` is a full
transcript. An interrupted run resumes when started again with the same `-OutDir`.

Requirements: Docker Desktop (≥ 14 CPUs and ≥ 10 GB assigned to it is recommended), Python 3
(standard library only), PowerShell 5.1+. k6 runs from the `grafana/k6` image, so no local k6 is needed.
The code is expected in two worktrees next to the clone, `..\..\c2a-original` (branch `original`) and
`..\..\c2a-hybrid` (branch `reliability-patterns`), created by the two `git worktree` commands above
(`-OriginalRepo` and `-HybridRepo` to change).

Running the realistic hybrid stack starts Microsoft's Service Bus emulator and SQL Server images with
`ACCEPT_EULA=Y`, i.e. you accept their licence terms
([emulator EULA](https://github.com/Azure/azure-service-bus-emulator-installer/blob/main/EMULATOR_EULA.txt)).

Results land in `results/<timestamp>/`, one folder per experiment: `report.html` (charts for the
recording), `report.md`, `summary.csv`, `trials.csv`, `capacity_curve.csv`, `fanout.csv`, and `thesis/`
(LaTeX tables + pgfplots figures). These compare original and hybrid. With `hybridrp`, the same set is
written for the other two pairs into `results/<timestamp>/hybrid-vs-hybridrp/` and
`results/<timestamp>/original-vs-hybridrp/` (LaTeX labels get a `-hybrid-hybridrp` / `-original-hybridrp` suffix).
Re-run the analysis at any time with `python analyze.py results/<timestamp> [--compare A,B]`.

## What is compared

| | Original | Hybrid | Hybrid + patterns (`hybridrp`) |
|---|---|---|---|
| API | ASP.NET Core (.NET 10), MySQL | same code, publishes to Service Bus instead of enqueuing Hangfire jobs (one send per message, inside the request) | messages are written to an `OutboxMessages` table in the request's transaction; a background relay in the API sends them in batches |
| Notifications | Hangfire job in the API process (MemoryStorage) → ACS SDK | Service Bus queue → Azure Functions (isolated worker) → ACS SDK | same; a failed send is rescheduled with exponential back-off instead of being redelivered at once |
| Email provider | mock of the ACS REST API (`email-mock/`), 150 ms per send | same mock | same mock |

**Modes**

- **realistic** — the side effects really happen in both variants. This is the comparison the thesis
  is about: *where* the notification work runs and *whether it survives failures*.
- **stubbed** — side effects disabled in both (`EmailServiceStub`, `ServiceBusPublisherStub`). This is
  the control condition and the fair version of the original benchmark, and it is where API-tier
  saturation is measured.

## Fairness controls

- Fresh stack for every trial (`docker compose down -v` before and after); nothing carries over.
- Identical caps for shared services: API 2 CPU / 1 GB, MySQL 2 CPU / 1 GB. Functions host 2 CPU / 1 GB.
- Interleaved order: run 1 original → hybrid → hybridrp, run 2 the reverse, … (every pair swaps order
  from run to run).
- k6 runs in a container on the stack network (no Windows/WSL port proxy on the measured path).
- Open workload model (`constant-arrival-rate`): no coordinated omission, so saturation shows up as
  latency growth and dropped iterations.
- Setup traffic (registration, login) is excluded. Only `POST /api/request` is measured, via custom k6 metrics.
- Warm-up phase before every measured phase; same log level (Warning) in API and Functions.
- The per-user daily limit is raised via configuration so a fixed user pool suffices (the limit check
  query still runs on every request).

## Phases per trial

| Phase | What | Metrics |
|---|---|---|
| startup | `db` healthy → start API → first HTTP response | API (and Functions host) time-to-ready |
| idle | 20 s no load | memory, CPU, thread count of the API |
| warm-up | 10 req/s, 20 s | discarded |
| latency | 2 req/s, 60 s (unloaded) | submit latency p50/p95/p99; notification delay p50/p95 |
| durability *(realistic)* | burst 15 req/s × 10 s with a slow provider (500 ms), then restart the application tier (original: API; hybrid: API + Functions) 2 s after the burst | notifications delivered / expected, duplicates |
| capacity | stepped arrival rate; stubbed: 10 → 300 req/s, realistic: 2–10 req/s, 20–30 s per step | latency percentiles, achieved throughput, errors, marginal CPU ms per request (API and Functions: slope of cgroup CPU time per second against achieved req/s across unsaturated steps, so background CPU drops out), memory peak/mean, notification backlog drain |

Phases of the other experiments (each on its own fresh stack):

| Experiment | Phases | Metrics |
|---|---|---|
| fanout | startup → warm-up → for N in 1/3/5/10: 2 req/s with N approvers | p50/p95 per N, latency added per approver (slope), notification delay per N |
| outage | startup → warm-up → provider returns 503 for 90 s while 5 req/s × 20 s arrive → provider back → wait up to 6 min (first hybrid: until 45 s without progress) → *(hybrids)* count dead letters, replay them, wait | delivered without intervention, time to last delivery, failed provider calls per notification, dead-lettered, delivered after replay, duplicates |
| soak | startup → idle → warm-up → 8 req/s for 10 × 1 min | memory growth (MB/min, regression after the first minute), memory at end, p95 per minute, CPU, notification delay |
| highload | startup → warm-up → original with side effects on, 10 → 200 req/s | capacity curve and marginal CPU vs. the stubbed original from the core suite |

Image sizes in the report are compressed sizes (what a registry pull transfers), as reported by
Docker's containerd image store.

Notification delay is measured end to end. k6 writes the send time into every approver address
(`n<epoch-ms>a…@example.com`), and the mock subtracts it from the receive time. Both run on the same
Docker VM clock.

## Statistics

Per metric and mode: median and interquartile range across runs; exact two-sided Mann-Whitney U test
per compared pair (B vs. A for `--compare A,B`; default hybrid vs. original); Cliff's δ as the effect size.
The three pairs are separate tests; with three comparisons, read p-values near 0.05 with care. The smallest attainable p-value is 0.008 with
5 runs per side and about 1e-5 with 10, so report p together with δ and the IQR, not alone.

## Threats to validity (put these in the thesis)

1. **Service Bus emulator ≠ Azure Service Bus.** The emulator is documented as intended for
   "sequential testing" and throttles the namespace (error 50002, 10 s back-off) above roughly
   10–15 submits/s sustained (≈ 150 broker operations/s). Realistic-mode load is therefore capped at
   10 req/s, and hybrid scalability under load cannot be measured locally. A cloud run (API + Service Bus +
   Functions in Azure) is required for that.
2. **Single Functions instance.** Locally the Functions host cannot scale out. In Azure (Consumption
   plan) it would, so local notification throughput understates the hybrid.
3. **Broker send latency.** Per-send latency to the emulator approximates, but is not identical to,
   same-region Azure Service Bus.
4. **Mock email provider.** Fixed 150 ms latency, no failures, no rate limits.
5. **Single host.** All containers share one Docker VM. CPU caps bound each service, but memory
   bandwidth and disk are shared.
6. **Durability ≠ serverless.** The original's loss on restart comes from Hangfire **MemoryStorage**.
   A persistent Hangfire store (MySQL/Redis) would also survive restarts. The benefit measured is that
   of a durable external queue, which the serverless design brings along.
7. **Retry policy is part of the design under test.** Hangfire retries with growing delays (minutes);
   the first hybrid redelivers immediately and dead-letters after `maxDeliveryCount` (5); `hybridrp`
   reschedules with exponential back-off (30 s → 10 min, 8 retries). The outage result therefore
   reflects the configured policies, not an inherent property of either architecture, which is why
   `hybridrp` exists: it shows how much of the first hybrid's outage behaviour was policy.
8. **Sample size.** 10 runs per side in the core suite (exact Mann-Whitney U, smallest p ≈ 1e-5);
   3–5 runs in the other experiments, where effects are expected to be large.

## Smoke-test results (`results/quick-smoke`, quick mode, n = 1, illustrative only)

| | Original | Hybrid |
|---|---|---|
| Notifications delivered across an application-tier restart | 61 % (140/228) | 100 % (228/228), 0 duplicates |
| Submit latency p50 / p95, unloaded (realistic) | 30 / 36 ms | 70 / 96 ms |
| Notification delay p95, unloaded | 187 ms | 223 ms |
| CPU at 10 req/s (realistic) | API 26 % of a core | API 23 % + Functions host 38 % |
| API memory peak under load (realistic) | 162 MB | 157 MB (+ Functions host 145 MB) |
| Stubbed: max sustainable load (2 cores) | 100 req/s | 100 req/s |
| Stubbed: marginal API CPU per request | 13.2 ms | 14.1 ms |

Reading:
- **Durability (H2)** is the clear architectural win: pending notifications survive a restart only in the hybrid.
- **Latency (H3):** the hybrid pays ≈ 40 ms per submit for four sequential broker sends on the
  request path (3 notifications + 1 event). Batching the notifications or a transactional outbox
  would remove most of it; this is the dual-write trade-off from the review.
- **Resources (H4):** offloading *relocates* compute rather than reducing it. The hybrid API is
  slightly lighter, but the Functions host (host + isolated worker) costs more CPU than in-process
  Hangfire jobs. In Azure that part is billed per execution and scales independently of the API.
- **API tier (H1):** with side effects stubbed, both variants are equivalent up to saturation, so the
  "scalability regression" in the original thesis benchmark was noise.
- Notifications drain far slower in the original under heavy load, because Hangfire's 10 in-process
  workers share the API's 2 CPUs; see the supplementary experiment below.

Use the full run (≥ 5 runs per mode) for the thesis.

## Supplementary experiment (optional)

The original has no emulator, so its realistic API capacity *can* be measured at high load. This shows
how in-process notification work reduces the API's capacity compared with the stubbed original:

```powershell
.\run.ps1 -Mode realistic -Architectures original -RealisticSteps "10,25,50,75,100,150,200" -Runs 3
```
