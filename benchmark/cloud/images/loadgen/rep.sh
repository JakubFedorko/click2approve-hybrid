#!/bin/bash
# One trial of the cloud test, run by the load generator in Azure Container Instances.
#
#   MODE=rep    one measured repetition, like the realistic trial of benchmark/run.ps1:
#               seed users -> [cold-start probe] -> warm-up -> unloaded latency -> capacity steps,
#               each followed by waiting for the notifications to arrive at the e-mail mock.
#               Left out from run.ps1: cgroup sampling and the container restart (Docker-only);
#               resource use comes from Azure Monitor instead.
#   MODE=probe  only [seed] + cold-start probe: one request after the Functions have been idle.
#
# Everything is written to /results/$RUN_ID/$LEG/$TRIAL (an Azure file share); status.json last.
set -uo pipefail

: "${RUN_ID:?}" "${LEG:?}" "${TRIAL:?}" "${BASE_URL:?}" "${MOCK_URL:?}" "${DB_HOST:?}" "${DB_USER:?}" "${DB_NAME:?}"
MODE=${MODE:-rep}
SEED=${SEED:-1}
COLD_PROBE=${COLD_PROBE:-0}
ID_OFFSET=${ID_OFFSET:-0}
USER_COUNT=${USER_COUNT:-20}
APPROVERS=${APPROVERS:-3}
WARMUP_RPS=${WARMUP_RPS:-10}
WARMUP_SECONDS=${WARMUP_SECONDS:-30}
LATENCY_RPS=${LATENCY_RPS:-2}
LATENCY_SECONDS=${LATENCY_SECONDS:-120}
CAPACITY_STEPS=${CAPACITY_STEPS:-5,10,20,40}
CAPACITY_SECONDS=${CAPACITY_SECONDS:-60}
DRAIN_IDLE_SECONDS=${DRAIN_IDLE_SECONDS:-20}
DRAIN_TIMEOUT_SECONDS=${DRAIN_TIMEOUT_SECONDS:-180}
CAPACITY_DRAIN_IDLE_SECONDS=${CAPACITY_DRAIN_IDLE_SECONDS:-45}
CAPACITY_DRAIN_TIMEOUT_SECONDS=${CAPACITY_DRAIN_TIMEOUT_SECONDS:-900}
PROBE_DRAIN_IDLE_SECONDS=${PROBE_DRAIN_IDLE_SECONDS:-150}
PROBE_DRAIN_TIMEOUT_SECONDS=${PROBE_DRAIN_TIMEOUT_SECONDS:-300}
export USER_COUNT APPROVERS

OUT="/results/$RUN_ID/$LEG/$TRIAL"
rm -rf "$OUT"          # a retried trial starts clean
mkdir -p "$OUT"

now_ms() { local t=${EPOCHREALTIME/./}; echo $(( t / 1000 )); }
log() { echo "[$(date -u +%H:%M:%S)] $*" | tee -a "$OUT/rep.log"; }
fail() {
  log "FAILED: $*"
  jq -n --arg msg "$*" --arg leg "$LEG" --arg trial "$TRIAL" --argjson ended "$(now_ms)" \
    '{status: "failed", message: $msg, leg: $leg, trial: $trial, ended_ms: $ended}' > "$OUT/status.json"
  exit 1
}

# ── E-mail mock ──────────────────────────────────────────────────────────────────────────────────
mock_get() { curl -fsS --max-time 15 --retry 3 --retry-delay 1 "$MOCK_URL$1"; }
mock_reset() { curl -fsS --max-time 15 --retry 3 --retry-delay 1 -X POST "$MOCK_URL/admin/reset" > /dev/null || log "  mock reset failed"; }

# Waits until no new e-mail arrived for $1 s (at most $2 s); lets stragglers of a previous phase land.
wait_quiet() {
  local quiet=${1:-3} timeout=${2:-60} start last=-1 since r
  start=$(date +%s); since=$start
  while [ $(( $(date +%s) - start )) -lt "$timeout" ]; do
    r=$(mock_get /stats | jq -r '.received') || r=-2
    if [ "$r" != "$last" ]; then last=$r; since=$(date +%s)
    elif [ $(( $(date +%s) - since )) -ge "$quiet" ]; then return 0; fi
    sleep 0.5
  done
}

# Waits until $1 distinct recipients arrived, or nothing new for $2 s, or $3 s in total (as Wait-Drain).
# Prints the last /stats JSON.
wait_drain() {
  local expected=$1 idle=$2 timeout=$3 start last=-1 since s='{}' s_new u r
  start=$(date +%s); since=$start
  while :; do
    if s_new=$(mock_get /stats); then
      s=$s_new
      u=$(jq -r '.unique_recipients' <<<"$s"); r=$(jq -r '.received' <<<"$s")
      [ "$u" -ge "$expected" ] && break
      if [ "$r" != "$last" ]; then last=$r; since=$(date +%s)
      elif [ $(( $(date +%s) - since )) -ge "$idle" ]; then break; fi
    fi
    [ $(( $(date +%s) - start )) -ge "$timeout" ] && break
    sleep 1
  done
  echo "$s"
}

# Saves the mock's raw samples (receive time, delay) of a phase, with the expected count.
save_email() {
  local name=$1 expected=$2
  mock_get '/stats?raw=1' | jq --argjson expected "$expected" --argjson saved_ms "$(now_ms)" \
    '. + {expected: $expected, saved_ms: $saved_ms}' > "$OUT/$name-email.json" || log "  could not save $name-email.json"
}

describe_email() {  # stats-json expected
  jq -r --argjson e "$2" '"\(.unique_recipients)/\($e) delivered, \(.duplicates) duplicates, delay p50=\(.delay_ms.p50) p95=\(.delay_ms.p95) max=\(.delay_ms.max) ms (before clock correction)"' <<<"$1"
}

# ── k6 ───────────────────────────────────────────────────────────────────────────────────────────
run_k6() {  # script summary-name [k6 args...]
  local script=$1 name=$2 tmp rc warnings
  shift 2
  tmp=$(mktemp)
  local args=(run --quiet --no-color --no-usage-report -e "BASE_URL=$BASE_URL" -e "MOCK_URL=$MOCK_URL"
    -e "USER_COUNT=$USER_COUNT" -e "APPROVERS=$APPROVERS")
  [ -n "$name" ] && args+=(-e "SUMMARY_PATH=$OUT/$name.json")
  k6 "${args[@]}" "$@" "/scripts/$script" > "$tmp" 2>&1
  rc=$?
  cat "$tmp" >> "$OUT/k6.log"
  grep -E '^\[|^ +s[0-9]{4}|level=error' "$tmp" | head -n 40 | sed 's/^/      /'
  warnings=$(grep -c 'level=warning' "$tmp")
  [ "${warnings:-0}" -gt 0 ] && echo "      ($warnings k6 warnings, e.g. request timeouts)"
  rm -f "$tmp"
  return $rc
}

load() {  # name steps seconds [k6 args...]
  local name=$1 steps=$2 secs=$3
  shift 3
  log "  $name: [$steps] req/s x ${secs} s"
  run_k6 load.js "$name" -e "STEPS=$steps" -e "STEP_SECONDS=$secs" -e "TEST_NAME=$name" "$@" || log "  k6 exited with $? ($name)"
  [ -s "$OUT/$name.json" ] || fail "k6 wrote no summary for $name"
}

ok_count() { jq '[.steps[].ok] | add // 0' "$OUT/$1.json"; }

# ── Database (only to prepare a fresh database, as run.ps1 does through docker exec) ───────────────
MYSQL_BIN=$(command -v mariadb || command -v mysql || echo mysql)
sql() {
  "$MYSQL_BIN" --host="$DB_HOST" --user="$DB_USER" --ssl-ca=/etc/ssl/certs/ca-certificates.crt --connect-timeout=20 \
    -N -B "$DB_NAME" -e "$1" 2>> "$OUT/sql.log" \
  || "$MYSQL_BIN" --host="$DB_HOST" --user="$DB_USER" --ssl --skip-ssl-verify-server-cert --connect-timeout=20 \
    -N -B "$DB_NAME" -e "$1" 2>> "$OUT/sql.log" \
  || python3 /scripts/sql.py "$1" 2>> "$OUT/sql.log"
}

# ── API ──────────────────────────────────────────────────────────────────────────────────────────
# Ready = the application itself answers (4xx for an empty login), not the App Service front end.
wait_api() {
  local start code
  start=$(date +%s)
  while [ $(( $(date +%s) - start )) -lt "${1:-900}" ]; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -X POST -H 'Content-Type: application/json' \
      -d '{}' "$BASE_URL/api/account/login" || true)
    case "$code" in
      400|401|404|405|415|422) return 0 ;;
    esac
    sleep 3
  done
  return 1
}

# ── Phases ───────────────────────────────────────────────────────────────────────────────────────
phase_seed() {
  log "  seed: register $USER_COUNT users"
  run_k6 seed.js "" || log "  seed k6 exited with $?"
  # Email:IsEnabled=true turns on RequireConfirmedEmail; confirm the synthetic users directly.
  sql "UPDATE AspNetUsers SET EmailConfirmed=1;" || fail "could not confirm the users in $DB_NAME"
  local confirmed
  confirmed=$(sql "SELECT COUNT(*) FROM AspNetUsers WHERE EmailConfirmed=1;" | tr -d '[:space:]')
  [ "${confirmed:-0}" -ge "$USER_COUNT" ] || fail "only ${confirmed:-0}/$USER_COUNT users registered"
  # Request ids start at a different offset in every trial: the hybrid derives Service Bus message ids
  # from them ("<id>-submitted"), and duplicate detection (10 min) would otherwise drop the events of
  # the next trial. Locally every trial has a fresh emulator, so ids starting at 1 never collide.
  if [ "$ID_OFFSET" -gt 0 ]; then
    sql "ALTER TABLE ApprovalRequests AUTO_INCREMENT = $ID_OFFSET;" || fail "could not set the id offset"
  fi
  wait_quiet 3 60
  mock_reset
}

phase_clock() { run_k6 clock.js "$1" || log "  clock sampling exited with $?"; }

phase_probe() {
  log "  cold-start probe: one request, $APPROVERS notifications"
  wait_quiet 3 60
  mock_reset
  load coldprobe 1 1
  local expected s
  expected=$(( $(ok_count coldprobe) * APPROVERS ))
  s=$(wait_drain "$expected" "$PROBE_DRAIN_IDLE_SECONDS" "$PROBE_DRAIN_TIMEOUT_SECONDS")
  save_email coldprobe "$expected"
  log "  cold-start probe: $(describe_email "$s" "$expected")"
  mock_reset
}

phase_warmup() {
  load warmup "$WARMUP_RPS" "$WARMUP_SECONDS"
  wait_drain $(( $(ok_count warmup) * APPROVERS )) "$DRAIN_IDLE_SECONDS" "$DRAIN_TIMEOUT_SECONDS" > /dev/null
  wait_quiet 3 60
  mock_reset
}

phase_latency() {
  load latency "$LATENCY_RPS" "$LATENCY_SECONDS"
  local expected s
  expected=$(( $(ok_count latency) * APPROVERS ))
  s=$(wait_drain "$expected" "$DRAIN_IDLE_SECONDS" "$DRAIN_TIMEOUT_SECONDS")
  save_email latency "$expected"
  log "  latency notifications: $(describe_email "$s" "$expected")"
  wait_quiet 3 60
  mock_reset
}

phase_capacity() {
  load capacity "$CAPACITY_STEPS" "$CAPACITY_SECONDS"
  local expected s
  expected=$(( $(ok_count capacity) * APPROVERS ))
  s=$(wait_drain "$expected" "$CAPACITY_DRAIN_IDLE_SECONDS" "$CAPACITY_DRAIN_TIMEOUT_SECONDS")
  save_email capacity "$expected"
  log "  capacity notifications: $(describe_email "$s" "$expected")"
  mock_reset
}

# ── Main ─────────────────────────────────────────────────────────────────────────────────────────
STARTED=$(now_ms)
log "trial $LEG/$TRIAL (mode $MODE, seed $SEED, cold probe $COLD_PROBE) against $BASE_URL"
wait_api 900 || fail "API at $BASE_URL not ready after 900 s"
log "  API ready"
[ "$SEED" = 1 ] && phase_seed
phase_clock clock-before
[ "$COLD_PROBE" = 1 ] && phase_probe
if [ "$MODE" = rep ]; then
  phase_warmup
  phase_latency
  phase_capacity
fi
phase_clock clock-after

jq -n --arg leg "$LEG" --arg trial "$TRIAL" --arg mode "$MODE" --argjson started "$STARTED" --argjson ended "$(now_ms)" \
  --arg base_url "$BASE_URL" --arg capacity_steps "$CAPACITY_STEPS" --argjson capacity_seconds "$CAPACITY_SECONDS" \
  --argjson latency_rps "$LATENCY_RPS" --argjson latency_seconds "$LATENCY_SECONDS" --argjson approvers "$APPROVERS" \
  --argjson cold_probe "$COLD_PROBE" --argjson id_offset "$ID_OFFSET" --arg db "$DB_NAME" \
  '{status: "ok", leg: $leg, trial: $trial, mode: $mode, started_ms: $started, ended_ms: $ended, base_url: $base_url,
    config: {capacity_steps: $capacity_steps, capacity_seconds: $capacity_seconds, latency_rps: $latency_rps,
             latency_seconds: $latency_seconds, approvers: $approvers, cold_probe: $cold_probe,
             id_offset: $id_offset, database: $db}}' > "$OUT/status.json"
log "done in $(( ($(now_ms) - STARTED) / 1000 )) s"
