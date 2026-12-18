# Cloud test — cloud-final

Resource group `rg-c2a-cloudtest` in swedencentral, created 2026-12-13T12:50:23Z, deleted 2026-12-13T16:32:40Z. Trials: 11 ok of 11.

Clock offset mock − k6: 4.25 … 14.75 ms (error bound ≤ 2.00 ms); every notification delay below is corrected by it.

## Unloaded latency (2 req/s) and notification delay

| Architecture | reps | submit p50 [ms] | submit p95 [ms] | submit p99 [ms] | notification p50 [ms] | notification p95 [ms] | notification p99 [ms] | delivered |
|---|---|---|---|---|---|---|---|---|
| original | 3 | 43.8 ± 1.3 | 58.2 ± 3.8 | 67.9 ± 0.8 | 192.6 ± 1.0 | 207.6 ± 0.9 | 218.8 ± 2.7 | 2166/2166 |
| hybrid (1st iteration) | 3 | 82.9 ± 2.4 | 108.4 ± 6.3 | 144.3 ± 26.6 | 218.7 ± 1.7 | 245.0 ± 4.3 | 280.4 ± 23.7 | 2166/2166 |
| hybrid + patterns (2nd iteration) | 3 | 38.9 ± 2.5 | 52.5 ± 3.3 | 61.6 ± 3.1 | 210.5 ± 2.9 | 229.5 ± 6.0 | 252.4 ± 16.4 | 2169/2169 |

Mean ± standard deviation over repetitions of each repetition's percentile.

## Capacity steps (side effects on)

| Architecture | target [req/s] | achieved [req/s] | submit p95 [ms] | failed | dropped | notification p50 [ms] | notification p95 [ms] | notifications |
|---|---|---|---|---|---|---|---|---|
| original | 5 | 5.0 | 57.4 | 0 | 0 | 192 | 206 | 2700 |
| original | 10 | 10.0 | 54.4 | 0 | 0 | 188 | 202 | 5409 |
| original | 20 | 20.0 | 55.9 | 0 | 0 | 195 | 213 | 10809 |
| original | 40 | 40.0 | 56.8 | 0 | 0 | 246 | 99005 | 21612 |
| hybrid (1st iteration) | 5 | 5.0 | 110.9 | 0 | 0 | 219 | 245 | 2700 |
| hybrid (1st iteration) | 10 | 10.0 | 115.8 | 0 | 0 | 221 | 253 | 5409 |
| hybrid (1st iteration) | 20 | 20.0 | 481.8 | 0 | 0 | 357 | 622 | 10809 |
| hybrid (1st iteration) | 40 | 40.0 | 585.3 | 0 | 6 | 11382 | 18084 | 21597 |
| hybrid + patterns (2nd iteration) | 5 | 5.0 | 53.7 | 0 | 0 | 209 | 229 | 2700 |
| hybrid + patterns (2nd iteration) | 10 | 10.0 | 54.5 | 0 | 0 | 208 | 231 | 5406 |
| hybrid + patterns (2nd iteration) | 20 | 20.0 | 56.8 | 0 | 0 | 1695 | 3423 | 10809 |
| hybrid + patterns (2nd iteration) | 40 | 40.0 | 55.0 | 0 | 0 | 255 | 373 | 21612 |

Notifications are assigned to the step in which k6 sent the request (send time written into the address). A step's last request and the next step's first are sent at the same instant, so a step's count can differ from 3 × ok by one request (3 notifications); completeness is given for the whole phase below.

| Architecture | last notification after the end of the load [s] | delivered / expected | duplicates |
|---|---|---|---|
| original | 51.1 ± 0.2 | 40530/40530 | 0 |
| hybrid (1st iteration) | 18.9 ± 31.6 | 40515/40515 | 0 |
| hybrid + patterns (2nd iteration) | 0.3 ± 0.1 | 40527/40527 | 0 |

## Cold starts of the Consumption-plan Functions

| Trial | Functions idle before [min] | submit [ms] | first notification [ms] | last notification [ms] | delivered |
|---|---|---|---|---|---|
| hybrid rep1 | 36.2 | 344.9 | 8828 | 9833 | 6/6 |
| probe probe1 | 25.0 | 349.1 | 241 | 1137 | 6/6 |
| probe probe2 | 25.0 | 139.6 | 220 | 328 | 6/6 |

For comparison, the warm hybrid at 2 req/s: notification p50 219 ms.

Function host start-ups logged: 48 (see azure/logs-host-starts.json).

## Resource use (Azure Monitor, 1-minute grain)

| Trial | plan CPU avg / max during capacity [%] | plan memory max [%] | MySQL CPU max [%] | Function executions | Function GB-s | Function instances (max per minute) |
|---|---|---|---|---|---|---|
| original rep1 | 11.8 / 20.0 | 36.0 | 18.6 | 0 | 0.0 | – |
| original rep2 | 13.8 / 23.0 | 36.0 | 8.1 | 0 | 0.0 | – |
| original rep3 | 16.8 / 31.0 | 36.0 | 13.1 | 0 | 0.0 | – |
| hybrid rep1 | 14.2 / 26.0 | 35.0 | 13.9 | 19386 | 512.8 | 1 |
| hybrid rep2 | 18.2 / 33.0 | 35.0 | 13.1 | 20156 | 748.0 | 4 |
| hybrid rep3 | 10.5 / 18.0 | 35.0 | 7.9 | 19801 | 625.8 | 4 |
| hybridrp rep1 | 15.2 / 30.0 | 35.0 | 11.9 | 20110 | 459.2 | 2 |
| hybridrp rep2 | 23.8 / 38.0 | 35.0 | 19.2 | 20181 | 478.5 | 2 |
| hybridrp rep3 | 15.2 / 30.0 | 35.0 | 12.2 | 19910 | 384.7 | 2 |

## Cost

Test: 3.70 h from creation to deletion; estimated 1.70 EUR at list prices (Functions within the free grant, logs below the free 5 GB). The actual cost appears in Cost Management after 8–24 h.

Monthly cost of the always-on part at list prices (same for both): App Service P1v3 + MySQL GP 2 vCores + 64 GB = 246 EUR. The hybrid adds Service Bus Standard (9 EUR base, 13 M operations included) and pay-per-use Functions:

| approval requests per month | executions | GB-s | Functions cost [EUR] |
|---|---|---|---|
| 10,000 | 42,006 | 1,128 | 0.00 |
| 100,000 | 420,057 | 11,276 | 0.00 |
| 1,000,000 | 4,200,569 | 112,760 | 0.54 |
| 10,000,000 | 42,005,692 | 1,127,599 | 17.12 |

Measured: 4.20 executions and 0.113 GB-s per approval request (warm-up and seeding excluded; includes the workflow-event function).
