# Cloud test: original vs. hybrid on Azure

This test runs on Azure and adds the evidence the local Docker benchmark (`../run.ps1`) cannot give:
- real managed services;
- cold starts and scale-out of the Functions on the Consumption plan;
- what each architecture costs to run.

It reuses the local building blocks unchanged: the API and Functions images that `run.ps1` built, the e-mail mock's handler and the k6 scripts. The one difference in the mock is TCP_NODELAY (see Fairness).

## What runs where

All test resources sit in one resource group, `rg-c2a-cloudtest`, in Sweden Central.

| Part | Azure service | Size | Used by |
|---|---|---|---|
| API (one architecture at a time) | App Service, Linux container | P1v3: 2 vCPU, 8 GB, Always On | both |
| Database (fresh database for every repetition) | Azure Database for MySQL Flexible Server 8.4 | General Purpose, 2 vCores, 64 GB | both |
| Messaging | Service Bus | Standard, the hybrid design's queue settings | hybrid |
| Background work | Function App, Windows | Consumption (serverless), .NET 8 isolated | hybrid |
| E-mail provider stand-in | Container Instances (`email-mock/server.py` via `images/email-mock/serve_nodelay.py`) | 1 vCPU, 1 GB, 150 ms per send | both |
| Load generator (k6 1.7.1, `rep.sh`) | Container Instances, same region | 2 vCPU, 4 GB, runs only during a trial | both |
| Images | Container Registry | Basic | – |
| Function telemetry | Application Insights / Log Analytics | 0.2 GB/day cap | hybrid |
| Stop mechanisms | 2 Logic Apps, an action group, a budget | – | – |

## Fairness

- Both APIs run the same images as the local benchmark, on the same plan and the same database size. The settings mirror `../compose/*.yaml`: log level Warning, no daily request limit, e-mail through the ACS SDK to the mock.
- Each repetition starts the API with a fresh database, as each local trial starts a fresh stack.
- Request ids start at a different offset in every repetition. The hybrid derives Service Bus message ids from them, and duplicate detection would otherwise drop repeated ids.
- `rep.sh` runs the realistic trial of `run.ps1`:
  1. seed and confirm 20 users;
  2. warm-up: 10 req/s for 30 s;
  3. unloaded latency: 2 req/s for 120 s;
  4. capacity steps: 5, 10, 20 and 40 req/s, 60 s each.

  Each phase is followed by waiting for its notifications. The local emulator throttles at ~10–15 req/s; the real Service Bus does not, so the cloud capacity steps go higher than the local realistic ones.
- The mock answers with TCP_NODELAY in Azure. `server.py` writes headers and body in two sends, so on a reused connection the body waits for the client's delayed ACK (Nagle's algorithm). Locally both architectures' senders run on Linux and wait about 40 ms alike. In Azure the API runs on Linux but the Functions run on Windows, whose delayed-ACK timer is 200 ms, so the stall would slow down and bill only the hybrid's sends. `serve_nodelay.py` serves the unchanged handler with TCP_NODELAY, as a real provider would answer. Receive stamps are taken before the response is written, so the measured notification delays do not depend on this.
- k6 and the mock run on different hosts in Azure. `clock.js` measures their clock offset before and after each trial, and `analyze_cloud.py` subtracts it from every notification delay. The error bound is half the best round trip. Every clock sample uses a new connection: on a reused one the Nagle stall above made the return path ~40 ms slower and biased the offset by about −21 ms (local smoke test, one shared clock; fixed to 0 ms).
- Cold starts:
  - The first hybrid repetition starts with one probe request. At that point the Functions have not run since deployment, about 40 minutes.
  - Two more probes follow at the end, each after 25 minutes without Functions activity.
  - All probes use the hybrid configuration, so they measure the same path.

## Cost and stop mechanisms

The expected cost is about 2–3 EUR for 3.5–4 hours.

1. **Script.**
   - No new trial starts after 5.5 h or once the estimate reaches 10 EUR. The estimate is list price × time.
   - A trial that throws (for example, the API does not start) counts as failed. Three failures in a row stop the run.
   - The script deletes the group at the end. With `-Step all`, or whenever the invocation includes `teardown`, it also deletes the group on failure (`-KeepOnFailure` turns this off).
2. **Deadline Logic App (`guard.bicep`).** It deletes the group 8 h after creation. It runs in Azure, so it works with the laptop off. If the deadline Logic App or its role assignment is missing, `guard` stops before anything that costs money is created.
3. **Budget on the group.** At 6 EUR of actual cost it calls a second Logic App that deletes the group. Azure reports costs 8–24 h late, which is why the threshold is well below the 20 EUR limit. Because of that lag the budget is a last resort; if it cannot be created, `guard` warns and continues with the other two stops.

The database password is generated locally and stored in `%LOCALAPPDATA%\c2a-cloudtest`. It is passed only through a deployment parameter file and deleted at teardown. All other secrets (storage, Service Bus and registry keys) are read inside the templates and never leave Azure.

## Running

```powershell
cd benchmark\cloud
.\run-cloud.ps1 -Step preflight,guard,registry,images,infra,functions,mock   # ~25 min
.\run-cloud.ps1 -Step legs,probes,collect,teardown                          # ~3 h
.\run-cloud.ps1 -Step status
python analyze_cloud.py ..\results\cloud-final
```

`preflight` refuses to start while local benchmark containers are running. Every step can be repeated, and finished trials are skipped.

Results land in `../results/cloud-final/`:
- `<leg>/rep<N>/` and `probe/probe<N>/`: k6 summaries, mock samples, clock offsets, `rep.log`, `trial-meta.json`, Service Bus counters.
- `azure/`: Azure Monitor metrics, Function execution and instance logs, the resource list.
- `state.json`, `cloud-run.log`.

## Threats to validity (for the thesis)

- **Shared cloud hardware.** Other tenants' load is uncontrolled. Repetitions and the interleaved start of fresh databases reduce, but do not remove, the noise.
- **Path to the API.** k6 reaches the API through the App Service front end over public HTTPS, a hop the local benchmark does not have. It is the same for both architectures.
- **Single region, single plan size, one day.** Results describe this configuration, not Azure in general.
- **Different Functions host.** The Functions run on the Windows Consumption plan, as in the hybrid design. Locally they ran in a Linux container. Application Insights records Function executions in the cloud only.
- **Cold starts as designed.** The Function App uses the hybrid design's settings, with one addition: the package runs from the zip (`WEBSITE_RUN_FROM_PACKAGE=1`), the recommended deployment. It does not use the .NET isolated placeholder (`WEBSITE_USE_PLACEHOLDER_DOTNETISOLATED`), always-ready instances, or a Premium plan. Each of these would shorten cold starts and is a mitigation to discuss, not part of the measured design.
- **Mock outage scenarios.** These are not repeated in the cloud; the local benchmark covers them.
