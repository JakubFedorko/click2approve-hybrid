# click2approve-hybrid

Source code and benchmark of the diploma thesis *Design Guidelines for Serverless Applications* (Unicorn University, 2026).

The thesis proposes a five-step framework for deciding which components of an application suit a serverless (FaaS) implementation and which design patterns support them. This repository contains its case study. The open-source document approval application [click2approve](https://github.com/luarvic/click2approve) by Rostislav Semenov was migrated to a hybrid architecture on Azure. Notifications and workflow reactions run in Azure Functions behind Service Bus queues, scheduled jobs in timer-triggered functions, and files in Blob storage, while the API, authentication, and database stay in conventional hosting. Both versions were then compared in a repeatable experiment, locally and in Azure.

## Branches

| Branch | Content |
|---|---|
| `main` | This README and the benchmark in `benchmark/`, including the raw results used in the thesis |
| `original` | The original application (React UI, ASP.NET Core API, MySQL), commit `22b477c` of the published repository with two small fixes. The database server version is detected once per process instead of on every request, and Windows line endings are stripped from `wait-for-it.sh` |
| `jakubf-1` | The first hybrid iteration with Azure Functions (`functions/`), the Service Bus publisher and Blob storage in the API, Bicep templates (`infra/`), and Docker Compose files |
| `reliability-patterns` | The final hybrid version. It contains both iterations and switches between them with the settings `Reliability:Outbox:Enabled` (Transactional Outbox) and `Reliability:RetryBackoff:Enabled` (Retry with Back-off), and it includes the fix of the version detection |
| `serverless-solution` | The early scaffolding of the migration from April 2026 |

## Reproducing the local experiment

The experiment needs Docker Desktop (14 CPUs and 10 GB of memory assigned to it are recommended), Git, PowerShell, and Python 3 with its standard library only. k6 runs in a container. The two `git worktree` commands check out the code of both variants next to the clone, `run.ps1` builds and measures all variants, and `analyze.py` produces the statistics, tables, and figures, with its second call comparing the two hybrid iterations.

```powershell
git clone https://github.com/JakubFedorko/click2approve-hybrid.git
cd click2approve-hybrid\benchmark
git worktree add ..\..\c2a-original original
git worktree add ..\..\c2a-hybrid reliability-patterns
.\run.ps1 -Preset thorough -Suite all -OutDir results\rerun
python analyze.py results\rerun
python analyze.py results\rerun --compare hybrid,hybridrp
```

The full run takes about 13 hours and resumes when started again with the same `-OutDir`. `-Preset quick -Suite all` runs every experiment once in about an hour. The details of all experiments are in [benchmark/README.md](benchmark/README.md).

## Evaluation in Azure

The evaluation in Azure deploys the container images built by a local run into a dedicated resource group, so it **creates paid Azure resources**. The first command creates the resources (about 25 minutes), the second runs the trials and deletes the resource group at the end (about 3 hours), and the third produces the report. It needs the Azure CLI, signed in with `az login`, and the ID of your subscription in place of `<id>`. The run keeps its state in `results\<RunId>` and resumes from it, so a new run needs a new `-RunId`.

```powershell
cd benchmark\cloud
.\run-cloud.ps1 -Subscription <id> -RunId cloud-rerun -Step preflight,guard,registry,images,infra,functions,mock
.\run-cloud.ps1 -Subscription <id> -RunId cloud-rerun -Step legs,probes,collect,teardown
python analyze_cloud.py ..\results\cloud-rerun
```

Details are in [benchmark/cloud/README.md](benchmark/cloud/README.md).

## Results used in the thesis

| Folder | Content |
|---|---|
| `benchmark/results/thesis-final` | The local experiment (Sections 5.9.3 and 5.9.4 of the thesis) |
| `benchmark/results/cloud-final` | The evaluation in Azure (Section 5.9.5) |
| `benchmark/results/cloud-final-prefix` | The first Azure run, discarded because of the version-detection defect (see its `README.txt`) |

Before publication, the Azure subscription and tenant IDs in the raw cloud results were replaced by zeros, and the account e-mail by `<redacted>`. Nothing else in the results was changed.

The commits were also rewritten before publication, to replace the author's e-mail address by the GitHub noreply address. Their content and dates are unchanged, but their hashes differ from those recorded in the raw results (`meta.json`, `report.md`). For example, the local experiment ran on `reliability-patterns@710b2a2`, which is `5ad87a6` here.

| Recorded hash | Hash in this repository | Commit |
|---|---|---|
| `e187bbd` | `bc798f9` | Original click2approve application |
| `f81e4c2` | `1ce5f03` | Azure hybrid serverless migration tutorial and scaffolding |
| `fc71a8e` | `ac1d452` | Remove Functions obj artifacts |
| `7db2dc2` | `59340ad` | Stop tracking local.settings.json |
| `8ea5df6` | `08c75b9` | API publishes notifications and workflow events to Service Bus |
| `40bebbe` | `346a370` | Functions for notifications, workflow, reminders, and cleanup |
| `ab1792e` | `9ecc7d4` | Bicep template for the hybrid deployment |
| `7cd742c` | `fad8f91` | Compose healthcheck, Azure demo override, README (`jakubf-1`) |
| `14f3651` | `b922101` | Transactional outbox |
| `710b2a2` | `5ad87a6` | Retry with exponential back-off |
| `b3ec6d2` | `2dfc76e` | Version detection once per process (`reliability-patterns`) |
| `153f782` | `403ce6d` | Version detection once per process (`original`) |
| `e6cd49a` | `67aa587` | Line endings of `wait-for-it.sh` (`original`) |

## License

The application code on the branches `original`, `jakubf-1`, `reliability-patterns`, and `serverless-solution` is based on [click2approve](https://github.com/luarvic/click2approve) by Rostislav Semenov and is distributed under the MIT License, see `LICENSE` on those branches. Running the hybrid stack locally starts Microsoft's Service Bus emulator and SQL Server images, whose licence terms are accepted with `ACCEPT_EULA=Y`.
