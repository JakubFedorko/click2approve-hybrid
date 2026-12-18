# Benchmark report: Original vs. Hybrid + patterns

Started 2026-12-13T01:00:43.5322803+01:00 · preset thorough · Docker 28.5.1, 16 CPUs, 11.5 GB · hybrid repo reliability-patterns@710b2a2
Host: LENOVO 83JC, AMD Ryzen 7 7435HS, 23.7 GB RAM, power mode Best performance, AC power

Values are medians across runs with the interquartile range in brackets. Δ = hybrid + patterns vs. original. p = two-sided exact Mann-Whitney U. δ = Cliff's delta (hybrid + patterns vs. original; |δ| ≥ 0.474 is a large effect).

Image sizes (compressed, as pulled from a registry): api-original 101 MB, api-hybrid 102 MB, functions 516 MB

## Realistic mode (side effects performed)

| Metric | Original | Hybrid + patterns | Δ | p | δ |
|---|---|---|---|---|---|
| API time-to-ready (s) | 2.83 [2.82–2.84] | 2.90 [2.88–3.05] | +3 % | 0.002 | +0.78 |
| Functions host time-to-ready (s) | – | 2.88 [2.82–2.88] | – | – | – |
| API memory, idle (MB) | 86.9 [86.8–87.0] | 101 [100–101] | +16 % | < 0.001 | +1.00 |
| API threads, idle | 38 [38–38] | 38 [38–38] | +0 % | 0.737 | +0.10 |
| Functions memory, idle (MB) | – | 81.3 [81.3–81.6] | – | – | – |
| Submit latency p50 (unloaded) (ms) | 22.1 [22.0–22.4] | 19.6 [19.3–19.7] | -11 % | 0.001 | -0.82 |
| Submit latency p95 (unloaded) (ms) | 27.1 [26.7–27.7] | 25.9 [23.6–28.9] | -4 % | 0.143 | -0.40 |
| Submit latency p99 (unloaded) (ms) | 30.5 [29.4–37.5] | 29.9 [26.9–35.5] | -2 % | 0.631 | -0.14 |
| Notification delay p50 (unloaded) (ms) | 173 [173–173] | 186 [185–186] | +8 % | < 0.001 | +1.00 |
| Notification delay p95 (unloaded) (ms) | 178 [178–179] | 194 [190–196] | +9 % | < 0.001 | +0.92 |
| Notifications delivered across restart (%) | 51.3 [51.1–51.4] | 100 [100–100] | +95 % | < 0.001 | +1.00 |
| Duplicate notifications across restart | 0 [0–0] | 0 [0–0] | – | 1.000 | +0.00 |
| API CPU at highest sustained load step (% core) | 19.1 [19.0–19.2] | 27.9 [27.6–28.4] | +46 % | < 0.001 | +1.00 |
| Functions CPU at highest sustained load step (% core) | – | 28.3 [28.2–28.9] | – | – | – |
| API memory during capacity test, mean (MB) | 169 [168–170] | 127 [126–128] | -25 % | < 0.001 | -1.00 |
| API memory during capacity test, peak (MB) | 181 [180–182] | 149 [148–151] | -17 % | < 0.001 | -1.00 |
| Functions memory during capacity test, peak (MB) | – | 172 [169–174] | – | – | – |
| Notifications delivered within drain window (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |
| Notification delay p95 under load (ms) | 176 [176–178] | 192 [191–198] | +9 % | < 0.001 | +1.00 |
| Notification backlog drain after load (s) | 0.17 [0.17–0.17] | 0.18 [0.18–0.18] | +8 % | 0.008 | +0.68 |

| Offered (req/s) | Arch | Achieved (req/s) | p50 (ms) | p95 (ms) | p99 (ms) | Errors (%) |
|---|---|---|---|---|---|---|
| 2 | hybridrp | 2.03 | 19.7 | 24.5 | 27.6 | 0 |
| 4 | hybridrp | 4.03 | 19.3 | 22.9 | 25.6 | 0 |
| 6 | hybridrp | 6.03 | 19.0 | 23.2 | 32.1 | 0 |
| 8 | hybridrp | 8.03 | 19.0 | 24.4 | 28.2 | 0 |
| 10 | hybridrp | 10.0 | 19.1 | 23.9 | 29.6 | 0 |
| 2 | original | 2.03 | 22.0 | 26.5 | 28.8 | 0 |
| 4 | original | 4.03 | 21.1 | 25.4 | 27.6 | 0 |
| 6 | original | 6.03 | 20.8 | 24.9 | 28.3 | 0 |
| 8 | original | 8.03 | 20.7 | 24.9 | 27.5 | 0 |
| 10 | original | 10.0 | 20.7 | 24.4 | 26.7 | 0 |

## Fan-out: approvers per request

| Metric | Original | Hybrid + patterns | Δ | p | δ |
|---|---|---|---|---|---|
| Submit latency added per extra approver (p50) (ms) | 0.29 [0.27–0.46] | 0.51 [0.50–0.53] | +77 % | 0.700 | +0.33 |
| Submit latency p50 at the largest fan-out (ms) | 24.1 [24.0–24.5] | 22.8 [22.8–23.0] | -5 % | 0.100 | -1.00 |
| Notification delay p95 at the largest fan-out (ms) | 181 [180–182] | 197 [196–198] | +9 % | 0.100 | +1.00 |

| Approvers | Arch | Submit p50 (ms) | Submit p95 (ms) | Notification delay p95 (ms) |
|---|---|---|---|---|
| 1 | hybridrp | 18.0 | 21.7 | 187 |
| 3 | hybridrp | 19.9 | 24.6 | 190 |
| 5 | hybridrp | 20.4 | 24.3 | 192 |
| 10 | hybridrp | 22.8 | 27.9 | 197 |
| 1 | original | 20.7 | 24.3 | 175 |
| 3 | original | 22.8 | 27.0 | 179 |
| 5 | original | 23.8 | 27.7 | 179 |
| 10 | original | 24.1 | 29.7 | 181 |

## Email provider outage

| Metric | Original | Hybrid + patterns | Δ | p | δ |
|---|---|---|---|---|---|
| Delivered after provider recovery (no intervention) (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |
| Last delivery after provider recovery (s) | 60.3 [60.2–74.7] | 140 [140–141] | +133 % | 0.008 | +1.00 |
| Dead-lettered (%) | – | 0 [0–0] | – | – | – |
| Delivered after dead-letter replay (%) | – | 100 [100–100] | – | – | – |
| Failed provider calls per notification | 0.77 [0.77–0.78] | 2.11 [2.11–2.13] | +173 % | 0.008 | +1.00 |
| Duplicate notifications | 0 [0–0] | 0 [0–0] | – | 1.000 | +0.00 |

## Original under high load: cost of in-process notification work

| Metric | Original, side effects off (stubbed) | Original, side effects on | Δ | p |
|---|---|---|---|---|
| Max sustainable load (p95 < 500 ms, errors < 1 %) (req/s) | 200 [200–200] | 200 [200–200] | +0 % | 1.000 |
| API CPU time per request (marginal) (ms) | 9.93 [9.91–10.00] | 10.3 [10.2–10.3] | +3 % | 0.007 |
| API memory during capacity test, peak (MB) | 450 [440–452] | 779 [777–800] | +73 % | 0.007 |
| Notifications delivered within drain window (%) | – | 26.5 [26.5–26.5] | – | – |
| Notification backlog drain after load (s) | – | 121 [121–121] | – | – |

| Offered (req/s) | Arch | Achieved (req/s) | p50 (ms) | p95 (ms) | p99 (ms) | Errors (%) |
|---|---|---|---|---|---|---|
| 10 | original | 10.0 | 20.5 | 24.9 | 28.5 | 0 |
| 25 | original | 25.0 | 20.1 | 24.2 | 26.4 | 0 |
| 50 | original | 50.0 | 20.0 | 24.4 | 29.1 | 0 |
| 75 | original | 75.0 | 20.2 | 24.8 | 30.6 | 0 |
| 100 | original | 100 | 22.8 | 28.8 | 38.5 | 0 |
| 125 | original | 125 | 26.4 | 46.4 | 109 | 0 |
| 150 | original | 150 | 30.0 | 53.1 | 80.2 | 0 |
| 200 | original | 199 | 83.3 | 290 | 552 | 0 |
