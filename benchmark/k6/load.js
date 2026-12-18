// Open-model load against POST /api/request (submit approval request).
//
// STEPS is a comma-separated list of arrival rates (requests/s); each rate runs as its own
// constant-arrival-rate scenario for STEP_SECONDS, back to back. One script covers every test:
//   warm-up      STEPS=10           STEP_SECONDS=20   (summary discarded)
//   latency      STEPS=2            STEP_SECONDS=60   (unloaded latency)
//   capacity     STEPS=10,25,...    STEP_SECONDS=20   (latency/throughput curve, saturation point)
//   durability   STEPS=20           STEP_SECONDS=10   (burst that builds a notification backlog)
//
// Open model: requests are started on schedule regardless of how slow earlier ones are, so a
// saturated system shows up as rising latency and dropped iterations instead of silently
// lowering the offered load (coordinated omission in the old closed-model test).
import http from 'k6/http';
import exec from 'k6/execution';
import { Trend, Counter } from 'k6/metrics';
import { BASE_URL, APPROVERS, JSON_HEADERS, loginAll, trendStats, counterValue } from './common.js';

const RATES = (__ENV.STEPS || '10').split(',').map((s) => Number(s.trim()));
const STEP_SECONDS = Number(__ENV.STEP_SECONDS || 20);
// STEP_REPEAT > 1 runs every rate several times back to back (e.g. a 10-minute soak as 10 one-minute
// steps), so latency can be reported per interval instead of as one aggregate.
const STEP_REPEAT = Number(__ENV.STEP_REPEAT || 1);
const TEST_NAME = __ENV.TEST_NAME || 'load';

const submitMs = new Trend('submit_ms', true);
const submitOk = new Counter('submit_ok');
const submitFail = new Counter('submit_fail');

const stepName = (rate, repeat) => `s${String(rate).padStart(4, '0')}`
  + (STEP_REPEAT > 1 ? `_r${String(repeat).padStart(2, '0')}` : '');
const STEPS = RATES.flatMap((rate) => Array.from({ length: STEP_REPEAT }, (_, r) => ({ rate, name: stepName(rate, r + 1) })));

const scenarios = {};
const thresholds = {};
STEPS.forEach(({ rate, name }, i) => {
  scenarios[name] = {
    executor: 'constant-arrival-rate',
    rate,
    timeUnit: '1s',
    duration: `${STEP_SECONDS}s`,
    startTime: `${i * STEP_SECONDS}s`,
    // Enough pre-allocated VUs to absorb ~0.5 s latency without allocating VUs mid-step; otherwise
    // k6 itself drops iterations and the load generator, not the API, looks like the bottleneck.
    preAllocatedVUs: Math.ceil(rate * 0.5) + 10,
    maxVUs: Math.min(rate * 4 + 20, 1000),
    gracefulStop: '5s',
    exec: 'submit',
  };
  // Thresholds that always pass; they only make k6 export per-step sub-metrics.
  thresholds[`submit_ms{step:${name}}`] = ['p(95)>=0'];
  thresholds[`submit_ok{step:${name}}`] = ['count>=0'];
  thresholds[`submit_fail{step:${name}}`] = ['count>=0'];
  thresholds[`dropped_iterations{scenario:${name}}`] = ['count>=0'];
});

export const options = {
  scenarios,
  thresholds,
  summaryTrendStats: ['count', 'avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  setupTimeout: '120s',
};

export function setup() {
  const tokens = loginAll();
  return { tokens, startMs: Date.now() };
}

export function submit(data) {
  const step = exec.scenario.name;
  const iteration = exec.scenario.iterationInTest;
  // Each approver address encodes the send time; the email mock turns it into end-to-end delay.
  const now = Date.now();
  const emails = [];
  for (let a = 0; a < APPROVERS; a++) {
    emails.push(`n${now}a${a}${step}v${exec.vu.idInTest}i${iteration}@example.com`);
  }
  const token = data.tokens[iteration % data.tokens.length];
  const res = http.post(
    `${BASE_URL}/api/request`,
    JSON.stringify({ userFileIds: [], emails, comment: 'benchmark' }),
    { headers: { ...JSON_HEADERS, Authorization: `Bearer ${token}` }, tags: { name: 'submit' }, timeout: '10s' },
  );
  const tags = { step };
  if (res.status === 200) {
    submitOk.add(1, tags);
    submitMs.add(res.timings.duration, tags);
  } else {
    submitFail.add(1, tags);
  }
}

export function handleSummary(data) {
  const m = data.metrics;
  const startMs = data.setup_data ? data.setup_data.startMs : null;
  const steps = STEPS.map(({ rate, name }, i) => {
    return {
      step: name,
      target_rps: rate,
      window_start_ms: startMs === null ? null : startMs + i * STEP_SECONDS * 1000,
      window_end_ms: startMs === null ? null : startMs + (i + 1) * STEP_SECONDS * 1000,
      ok: counterValue(m[`submit_ok{step:${name}}`]),
      failed: counterValue(m[`submit_fail{step:${name}}`]),
      dropped: counterValue(m[`dropped_iterations{scenario:${name}}`]),
      latency_ms: trendStats(m[`submit_ms{step:${name}}`]),
    };
  });
  const out = { test: TEST_NAME, step_seconds: STEP_SECONDS, approvers: APPROVERS, start_ms: startMs, steps };

  const lines = steps.map((s) => {
    const l = s.latency_ms || {};
    const fmt = (x) => (x === undefined || x === null ? '-' : x.toFixed(1));
    return `  ${s.step}: ok=${s.ok} fail=${s.failed} dropped=${s.dropped} achieved=${(s.ok / STEP_SECONDS).toFixed(1)}/s `
      + `p50=${fmt(l.med)} p95=${fmt(l.p95)} p99=${fmt(l.p99)} ms`;
  });
  const result = { stdout: `[${TEST_NAME}]\n${lines.join('\n')}\n` };
  if (__ENV.SUMMARY_PATH) {
    result[__ENV.SUMMARY_PATH] = JSON.stringify(out, null, 1);
  }
  return result;
}
