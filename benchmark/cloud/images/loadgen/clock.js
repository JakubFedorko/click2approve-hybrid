// Estimates the offset between this container's clock (which k6 writes into every approver address)
// and the e-mail mock's clock (which stamps the arrival). Locally both share the Docker VM's clock;
// in Azure they run on different hosts, so the analysis subtracts this offset from every delay.
//
// NTP-style: offset = mock_now - (t_send + t_receive) / 2, taken from the fastest round trips; the
// error is at most half the round trip time (reported as bound_ms).
//
// Every sample uses a fresh connection. The mock writes headers and body in two sends; on a reused
// keep-alive connection the body then waits for the client's delayed ACK (Nagle, ~40 ms), so the return
// path is slower than the request path and the offset comes out ~20 ms too low (seen in the local
// smoke test: median RTT 44 ms, offset -21 ms on one shared clock). A new connection is in quick-ACK
// mode, which keeps both paths symmetric.
import http from 'k6/http';

const MOCK_URL = __ENV.MOCK_URL;
const SAMPLES = Number(__ENV.CLOCK_SAMPLES || 40);

export const options = { vus: 1, iterations: 1, setupTimeout: '120s', noConnectionReuse: true };

export function setup() {
  const samples = [];
  for (let i = 0; i < SAMPLES; i++) {
    const t0 = Date.now();
    // An empty update returns the current config together with the mock's clock (now_ms).
    const res = http.post(`${MOCK_URL}/admin/config`, '{}', {
      headers: { 'Content-Type': 'application/json', Connection: 'close' },
      timeout: '5s',
      tags: { name: 'clock' },
    });
    const t1 = Date.now();
    if (res.status === 200) {
      const mockMs = res.json('now_ms');
      samples.push({ rtt: t1 - t0, offset: mockMs - (t0 + t1) / 2 });
    }
  }
  samples.sort((a, b) => a.rtt - b.rtt);
  const fastest = samples.slice(0, Math.max(1, Math.ceil(samples.length / 4)));
  const offsets = fastest.map((s) => s.offset).sort((a, b) => a - b);
  return {
    samples: samples.length,
    taken_ms: Date.now(),
    offset_ms: offsets.length ? offsets[Math.floor(offsets.length / 2)] : null,
    best_rtt_ms: samples.length ? samples[0].rtt : null,
    bound_ms: samples.length ? samples[0].rtt / 2 : null,
    median_rtt_ms: samples.length ? samples[Math.floor(samples.length / 2)].rtt : null,
  };
}

export default function () {}

export function handleSummary(data) {
  const d = data.setup_data || {};
  const result = { stdout: `[clock] offset=${d.offset_ms} ms (+/- ${d.bound_ms} ms), ${d.samples} samples\n` };
  if (__ENV.SUMMARY_PATH) {
    result[__ENV.SUMMARY_PATH] = JSON.stringify(d, null, 1);
  }
  return result;
}
