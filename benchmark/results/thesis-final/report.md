# Benchmark report: Original vs. Hybrid

Started 2026-12-13T01:00:43.5322803+01:00 · preset thorough · Docker 28.5.1, 16 CPUs, 11.5 GB · hybrid repo reliability-patterns@710b2a2
Host: LENOVO 83JC, AMD Ryzen 7 7435HS, 23.7 GB RAM, power mode Best performance, AC power

Values are medians across runs with the interquartile range in brackets. Δ = hybrid vs. original. p = two-sided exact Mann-Whitney U. δ = Cliff's delta (hybrid vs. original; |δ| ≥ 0.474 is a large effect).

Image sizes (compressed, as pulled from a registry): api-original 101 MB, api-hybrid 102 MB, functions 516 MB

## Realistic mode (side effects performed)

| Metric | Original | Hybrid | Δ | p | δ |
|---|---|---|---|---|---|
| API time-to-ready (s) | 2.83 [2.82–2.84] | 2.91 [2.87–3.08] | +3 % | 0.003 | +0.76 |
| Functions host time-to-ready (s) | – | 2.83 [2.58–2.88] | – | – | – |
| API memory, idle (MB) | 86.9 [86.8–87.0] | 89.3 [89.3–89.3] | +3 % | < 0.001 | +1.00 |
| API threads, idle | 38 [38–38] | 38 [37–38] | +0 % | 0.634 | -0.14 |
| Functions memory, idle (MB) | – | 81.8 [81.5–81.9] | – | – | – |
| Submit latency p50 (unloaded) (ms) | 22.1 [22.0–22.4] | 52.3 [51.9–53.2] | +137 % | < 0.001 | +1.00 |
| Submit latency p95 (unloaded) (ms) | 27.1 [26.7–27.7] | 61.0 [59.7–63.0] | +125 % | < 0.001 | +1.00 |
| Submit latency p99 (unloaded) (ms) | 30.5 [29.4–37.5] | 68.0 [65.2–72.1] | +123 % | < 0.001 | +1.00 |
| Notification delay p50 (unloaded) (ms) | 173 [173–173] | 190 [189–190] | +10 % | < 0.001 | +1.00 |
| Notification delay p95 (unloaded) (ms) | 178 [178–179] | 202 [201–203] | +13 % | < 0.001 | +1.00 |
| Notifications delivered across restart (%) | 51.3 [51.1–51.4] | 100 [100–100] | +95 % | < 0.001 | +1.00 |
| Duplicate notifications across restart | 0 [0–0] | 0 [0–0] | – | 1.000 | +0.00 |
| API CPU at highest sustained load step (% core) | 19.1 [19.0–19.2] | 18.1 [18.0–18.4] | -5 % | < 0.001 | -0.86 |
| Functions CPU at highest sustained load step (% core) | – | 38.3 [38.1–39.0] | – | – | – |
| API memory during capacity test, mean (MB) | 169 [168–170] | 130 [130–131] | -23 % | < 0.001 | -1.00 |
| API memory during capacity test, peak (MB) | 181 [180–182] | 140 [139–140] | -23 % | < 0.001 | -1.00 |
| Functions memory during capacity test, peak (MB) | – | 167 [167–169] | – | – | – |
| Notifications delivered within drain window (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |
| Notification delay p95 under load (ms) | 176 [176–178] | 203 [203–204] | +15 % | < 0.001 | +1.00 |
| Notification backlog drain after load (s) | 0.17 [0.17–0.17] | 0.19 [0.10–0.20] | +13 % | 0.184 | +0.36 |

| Offered (req/s) | Arch | Achieved (req/s) | p50 (ms) | p95 (ms) | p99 (ms) | Errors (%) |
|---|---|---|---|---|---|---|
| 2 | hybrid | 2.03 | 53.1 | 61.4 | 69.3 | 0 |
| 4 | hybrid | 4.03 | 52.1 | 59.4 | 64.7 | 0 |
| 6 | hybrid | 6.03 | 52.8 | 61.6 | 69.5 | 0 |
| 8 | hybrid | 8.03 | 52.3 | 61.4 | 69.2 | 0 |
| 10 | hybrid | 10.0 | 55.1 | 70.0 | 77.0 | 0 |
| 2 | original | 2.03 | 22.0 | 26.5 | 28.8 | 0 |
| 4 | original | 4.03 | 21.1 | 25.4 | 27.6 | 0 |
| 6 | original | 6.03 | 20.8 | 24.9 | 28.3 | 0 |
| 8 | original | 8.03 | 20.7 | 24.9 | 27.5 | 0 |
| 10 | original | 10.0 | 20.7 | 24.4 | 26.7 | 0 |

## Stubbed mode (control: side effects disabled)

| Metric | Original | Hybrid | Δ | p | δ |
|---|---|---|---|---|---|
| API time-to-ready (s) | 2.79 [2.65–2.81] | 2.83 [2.81–2.85] | +2 % | 0.019 | +0.62 |
| API memory, idle (MB) | 80.4 [80.3–80.5] | 81.2 [81.0–81.3] | +1 % | < 0.001 | +0.86 |
| API threads, idle | 37 [37–37.8] | 37 [37–37] | +0 % | 0.870 | -0.04 |
| Submit latency p50 (unloaded) (ms) | 21.6 [21.1–21.7] | 21.2 [20.9–21.6] | -2 % | 0.218 | -0.34 |
| Submit latency p95 (unloaded) (ms) | 25.9 [25.5–26.3] | 25.4 [25.1–26.4] | -2 % | 0.315 | -0.28 |
| Submit latency p99 (unloaded) (ms) | 29.0 [28.3–30.8] | 28.8 [28.4–29.4] | -1 % | 0.436 | -0.22 |
| Max sustainable load (p95 < 500 ms, errors < 1 %) (req/s) | 200 [200–200] | 200 [200–200] | +0 % | 1.000 | -0.10 |
| API CPU time per request (marginal) (ms) | 9.93 [9.91–10.00] | 10.0 [9.98–10.0] | +1 % | 0.063 | +0.50 |
| API CPU at highest sustained load step (% core) | 197.9 [196.6–198.9] | 198.8 [196.6–199.2] | +0 % | 0.631 | +0.14 |
| API memory during capacity test, mean (MB) | 168 [167–172] | 172 [171–175] | +2 % | 0.089 | +0.46 |
| API memory during capacity test, peak (MB) | 450 [440–452] | 460 [450–475] | +2 % | 0.063 | +0.50 |

| Offered (req/s) | Arch | Achieved (req/s) | p50 (ms) | p95 (ms) | p99 (ms) | Errors (%) |
|---|---|---|---|---|---|---|
| 10 | hybrid | 10.0 | 20.5 | 24.4 | 26.8 | 0 |
| 25 | hybrid | 25.0 | 20.3 | 24.1 | 26.9 | 0 |
| 50 | hybrid | 50.0 | 19.8 | 23.8 | 26.9 | 0 |
| 75 | hybrid | 75.0 | 20.2 | 24.7 | 29.7 | 0 |
| 100 | hybrid | 100 | 22.6 | 28.0 | 33.7 | 0 |
| 125 | hybrid | 125 | 25.2 | 32.1 | 37.2 | 0 |
| 150 | hybrid | 150 | 29.0 | 35.9 | 41.8 | 0 |
| 175 | hybrid | 175 | 31.1 | 41.0 | 51.8 | 0 |
| 200 | hybrid | 200 | 35.5 | 66.6 | 117 | 0 |
| 250 | hybrid | 226 | 2,179 | 3,866 | 4,000 | 0 |
| 300 | hybrid | 206 | 4,765 | 5,091 | 5,185 | 0 |
| 10 | original | 10.0 | 20.3 | 24.1 | 26.5 | 0 |
| 25 | original | 25.0 | 20.2 | 24.2 | 26.7 | 0 |
| 50 | original | 50.0 | 19.8 | 24.0 | 27.5 | 0 |
| 75 | original | 75.0 | 20.2 | 24.1 | 28.3 | 0 |
| 100 | original | 100 | 22.6 | 28.3 | 73.2 | 0 |
| 125 | original | 125 | 25.1 | 31.7 | 36.4 | 0 |
| 150 | original | 150 | 28.9 | 34.9 | 39.8 | 0 |
| 175 | original | 175 | 30.7 | 40.6 | 51.2 | 0 |
| 200 | original | 200 | 34.8 | 58.8 | 84.4 | 0 |
| 250 | original | 226 | 2,041 | 3,817 | 3,937 | 0 |
| 300 | original | 203 | 4,790 | 5,093 | 5,196 | 0 |

## Fan-out: approvers per request

| Metric | Original | Hybrid | Δ | p | δ |
|---|---|---|---|---|---|
| Submit latency added per extra approver (p50) (ms) | 0.29 [0.27–0.46] | 7.42 [7.41–7.59] | +2479 % | 0.100 | +1.00 |
| Submit latency p50 at the largest fan-out (ms) | 24.1 [24.0–24.5] | 103 [103–104] | +327 % | 0.100 | +1.00 |
| Notification delay p95 at the largest fan-out (ms) | 181 [180–182] | 249 [249–250] | +38 % | 0.100 | +1.00 |

| Approvers | Arch | Submit p50 (ms) | Submit p95 (ms) | Notification delay p95 (ms) |
|---|---|---|---|---|
| 1 | hybrid | 34.9 | 39.3 | 185 |
| 3 | hybrid | 51.6 | 56.9 | 201 |
| 5 | hybrid | 65.7 | 71.0 | 213 |
| 10 | hybrid | 103 | 114 | 249 |
| 1 | original | 20.7 | 24.3 | 175 |
| 3 | original | 22.8 | 27.0 | 179 |
| 5 | original | 23.8 | 27.7 | 179 |
| 10 | original | 24.1 | 29.7 | 181 |

## Email provider outage

| Metric | Original | Hybrid | Δ | p | δ |
|---|---|---|---|---|---|
| Delivered after provider recovery (no intervention) (%) | 100 [100–100] | 78.9 [78.9–78.9] | -21 % | 0.008 | -1.00 |
| Last delivery after provider recovery (s) | 60.3 [60.2–74.7] | 3.49 [3.24–3.55] | -94 % | 0.008 | -1.00 |
| Dead-lettered (%) | – | 21.1 [21.1–21.1] | – | – | – |
| Delivered after dead-letter replay (%) | – | 100 [100–100] | – | – | – |
| Failed provider calls per notification | 0.77 [0.77–0.78] | 5.92 [5.91–5.94] | +666 % | 0.008 | +1.00 |
| Duplicate notifications | 0 [0–0] | 0 [0–0] | – | 1.000 | +0.00 |

## Soak: sustained moderate load

| Metric | Original | Hybrid | Δ | p | δ |
|---|---|---|---|---|---|
| API memory growth during soak (MB/min) | 11.2 [11.1–11.3] | 0.51 [0.38–0.66] | -95 % | 0.100 | -1.00 |
| API memory at end of soak (MB) | 267 [267–273] | 131 [130–132] | -51 % | 0.100 | -1.00 |
| Functions memory growth during soak (MB/min) | – | -0.89 [-0.94–-0.69] | – | – | – |
| Functions memory at end of soak (MB) | – | 173 [173–174] | – | – | – |
| Submit latency p95, first minute (ms) | 24.7 [24.5–24.7] | 61.1 [60.6–65.8] | +148 % | 0.100 | +1.00 |
| Submit latency p95, last minute (ms) | 24.5 [24.3–24.6] | 61.4 [61.2–63.2] | +151 % | 0.100 | +1.00 |
| API CPU during soak, mean (% core) | 15.8 [15.8–15.8] | 14.8 [14.8–14.9] | -6 % | 0.100 | -1.00 |
| Functions CPU during soak, mean (% core) | – | 30.3 [30.1–30.3] | – | – | – |
| Notification delay p95 during soak (ms) | 176 [176–177] | 206 [204–208] | +17 % | 0.100 | +1.00 |
| Notifications delivered (%) | 100 [100–100] | 100 [100–100] | +0 % | 1.000 | +0.00 |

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
