Cloud trials run BEFORE the ServerVersion.AutoDetect fix (2026-12-13, run cloud-final, rg-c2a-cloudtest).
Kept as evidence of the defect; not part of the cloud comparison.

What happened
  Both APIs (original and hybrid) registered EF Core with
      options.UseMySql(connectionString, ServerVersion.AutoDetect(connectionString));
  inside AddDbContext. That options action runs for every DbContext, i.e. for every request, and
  ServerVersion.AutoDetect opens a database connection synchronously (MySqlConnection.Open()).
  Locally the database is on the same host and this costs about a millisecond (the original handled
  200 req/s in the local highload experiment). Against Azure Database for MySQL it means a new TCP
  connection per request from App Service, opened on a thread-pool thread.

Symptoms in Azure (App Service P1v3, MySQL Flexible Server GP D2ads_v5, k6 in Container Instances)
  - Both versions fine at 5 and 10 req/s; at 20 req/s throughput capped at ~14-19 req/s with
    requests hanging until the k6 timeout (10 s); at 40 req/s (almost) every request failed.
  - API host CPU < 25 %, database CPU < 10 %, database IO < 35 %, no row-lock waits.
  - Database connections stayed at 5-8 until the collapse, then jumped to ~104 with aborted attempts.
  - API log: "Connect Timeout expired" with the stack
      POST /api/request -> DbContextOptions -> Program.cs line 24 -> ServerVersion.AutoDetect
      -> MySqlConnection.Open() -> CreateSessionAsync -> OpenTcpSocketAsync
    and "Unexpected end of request content" (request bodies not read before the client gave up),
    i.e. the TCP connect itself hung and blocked threads starved the thread pool.

Trials in this folder
  original\rep1..rep3   complete (rep1 additionally disturbed at start-up)
  hybrid\rep1..rep2     complete (rep1 includes the first cold-start probe)
  hybrid\rep3-aborted   stopped deliberately after the diagnosis
  state-at-stop.json, cloud-run-until-stop.log   snapshots at the moment the run was stopped

Fix (applied identically to both repositories before the re-run): detect the server version once per
process instead of once per request. The cloud comparison in ..\cloud-final uses the fixed images; the
pre-fix images are kept locally as c2a-bench/api-original:pre-autodetect-fix and
c2a-bench/api-hybrid:pre-autodetect-fix (the local results in ..\thesis-final were produced with them).
