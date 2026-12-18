# Benchmark report: Hybrid vs. Hybrid + patterns

Started 2026-12-13T01:00:43.5322803+01:00 · preset thorough · Docker 28.5.1, 16 CPUs, 11.5 GB · hybrid repo reliability-patterns@710b2a2
Host: LENOVO 83JC, AMD Ryzen 7 7435HS, 23.7 GB RAM, power mode Best performance, AC power

Values are medians across runs with the interquartile range in brackets. Δ = hybrid + patterns vs. hybrid. p = two-sided exact Mann-Whitney U. δ = Cliff's delta (hybrid + patterns vs. hybrid; |δ| ≥ 0.474 is a large effect).

Image sizes (compressed, as pulled from a registry): api-original 101 MB, api-hybrid 102 MB, functions 516 MB

## Realistic mode (side effects performed)

| Metric | Hybrid | Hybrid + patterns | Δ | p | δ |
|---|---|---|---|---|---|
| API time-to-ready (s) | 2.91 [2.87–3.08] | 2.90 [2.88–3.05] | -0 % | 0.811 | +0.07 |
| Functions host time-to-ready (s) | 2.83 [2.58–2.88] | 2.88 [2.82–2.88] | +2 % | 0.470 | +0.20 |
| API memory, idle (MB) | 89.3 [89.3–89.3] | 101 [100–101] | +13 % | < 0.001 | +1.00 |
| API threads, idle | 38 [37–38] | 38 [38–38] | +0 % | 0.087 | +0.30 |
| Functions memory, idle (MB) | 81.8 [81.5–81.9] | 81.3 [81.3–81.6] | -1 % | 0.043 | -0.54 |
| Submit latency p50 (unloaded) (ms) | 52.3 [51.9–53.2] | 19.6 [19.3–19.7] | -62 % | < 0.001 | -1.00 |
| Submit latency p95 (unloaded) (ms) | 61.0 [59.7–63.0] | 25.9 [23.6–28.9] | -57 % | < 0.001 | -1.00 |
| Submit latency p99 (unloaded) (ms) | 68.0 [65.2–72.1] | 29.9 [26.9–35.5] | -56 % | < 0.001 | -1.00 |
| Notification delay p50 (unloaded) (ms) | 190 [189–190] | 186 [185–186] | -2 % | < 0.001 | -0.83 |
| Notification delay p95 (unloaded) (ms) | 202 [201–203] | 194 [190–196] | -4 % | 0.002 | -0.78 |
| Notifications delivered across restart (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |
| Duplicate notifications across restart | 0 [0–0] | 0 [0–0] | – | 1.000 | +0.00 |
| API CPU at highest sustained load step (% core) | 18.1 [18.0–18.4] | 27.9 [27.6–28.4] | +54 % | < 0.001 | +1.00 |
| Functions CPU at highest sustained load step (% core) | 38.3 [38.1–39.0] | 28.3 [28.2–28.9] | -26 % | < 0.001 | -1.00 |
| API memory during capacity test, mean (MB) | 130 [130–131] | 127 [126–128] | -2 % | < 0.001 | -0.92 |
| API memory during capacity test, peak (MB) | 140 [139–140] | 149 [148–151] | +7 % | < 0.001 | +1.00 |
| Functions memory during capacity test, peak (MB) | 167 [167–169] | 172 [169–174] | +3 % | 0.055 | +0.51 |
| Notifications delivered within drain window (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |
| Notification delay p95 under load (ms) | 203 [203–204] | 192 [191–198] | -5 % | < 0.001 | -1.00 |
| Notification backlog drain after load (s) | 0.19 [0.10–0.20] | 0.18 [0.18–0.18] | -5 % | 0.255 | -0.31 |

| Offered (req/s) | Arch | Achieved (req/s) | p50 (ms) | p95 (ms) | p99 (ms) | Errors (%) |
|---|---|---|---|---|---|---|
| 2 | hybrid | 2.03 | 53.1 | 61.4 | 69.3 | 0 |
| 4 | hybrid | 4.03 | 52.1 | 59.4 | 64.7 | 0 |
| 6 | hybrid | 6.03 | 52.8 | 61.6 | 69.5 | 0 |
| 8 | hybrid | 8.03 | 52.3 | 61.4 | 69.2 | 0 |
| 10 | hybrid | 10.0 | 55.1 | 70.0 | 77.0 | 0 |
| 2 | hybridrp | 2.03 | 19.7 | 24.5 | 27.6 | 0 |
| 4 | hybridrp | 4.03 | 19.3 | 22.9 | 25.6 | 0 |
| 6 | hybridrp | 6.03 | 19.0 | 23.2 | 32.1 | 0 |
| 8 | hybridrp | 8.03 | 19.0 | 24.4 | 28.2 | 0 |
| 10 | hybridrp | 10.0 | 19.1 | 23.9 | 29.6 | 0 |

## Fan-out: approvers per request

| Metric | Hybrid | Hybrid + patterns | Δ | p | δ |
|---|---|---|---|---|---|
| Submit latency added per extra approver (p50) (ms) | 7.42 [7.41–7.59] | 0.51 [0.50–0.53] | -93 % | 0.100 | -1.00 |
| Submit latency p50 at the largest fan-out (ms) | 103 [103–104] | 22.8 [22.8–23.0] | -78 % | 0.100 | -1.00 |
| Notification delay p95 at the largest fan-out (ms) | 249 [249–250] | 197 [196–198] | -21 % | 0.100 | -1.00 |

| Approvers | Arch | Submit p50 (ms) | Submit p95 (ms) | Notification delay p95 (ms) |
|---|---|---|---|---|
| 1 | hybrid | 34.9 | 39.3 | 185 |
| 3 | hybrid | 51.6 | 56.9 | 201 |
| 5 | hybrid | 65.7 | 71.0 | 213 |
| 10 | hybrid | 103 | 114 | 249 |
| 1 | hybridrp | 18.0 | 21.7 | 187 |
| 3 | hybridrp | 19.9 | 24.6 | 190 |
| 5 | hybridrp | 20.4 | 24.3 | 192 |
| 10 | hybridrp | 22.8 | 27.9 | 197 |

## Email provider outage

| Metric | Hybrid | Hybrid + patterns | Δ | p | δ |
|---|---|---|---|---|---|
| Delivered after provider recovery (no intervention) (%) | 78.9 [78.9–78.9] | 100 [100–100] | +27 % | 0.008 | +1.00 |
| Last delivery after provider recovery (s) | 3.49 [3.24–3.55] | 140 [140–141] | +3924 % | 0.008 | +1.00 |
| Dead-lettered (%) | 21.1 [21.1–21.1] | 0 [0–0] | -100 % | 0.008 | -1.00 |
| Delivered after dead-letter replay (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |
| Failed provider calls per notification | 5.92 [5.91–5.94] | 2.11 [2.11–2.13] | -64 % | 0.008 | -1.00 |
| Duplicate notifications | 0 [0–0] | 0 [0–0] | – | 1.000 | +0.00 |
