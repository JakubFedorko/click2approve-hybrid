import http from 'k6/http';
import { fail } from 'k6';

export const BASE_URL = __ENV.BASE_URL || 'http://api:5555';
export const USER_COUNT = Number(__ENV.USER_COUNT || 20);
export const APPROVERS = Number(__ENV.APPROVERS || 3);
export const PASSWORD = 'Test1234!';
export const JSON_HEADERS = { 'Content-Type': 'application/json' };

export function userEmail(index) {
  return `bench_user_${index}@example.com`;
}

// Registration happens once per fresh stack (seed.js); measured scripts only log in during setup(),
// and setup traffic never reaches the custom metrics that the analysis reads.
export function loginAll() {
  const tokens = [];
  for (let i = 0; i < USER_COUNT; i++) {
    const res = http.post(
      `${BASE_URL}/api/account/login`,
      JSON.stringify({ email: userEmail(i), password: PASSWORD }),
      { headers: JSON_HEADERS, tags: { name: 'setup' } },
    );
    if (res.status !== 200) {
      fail(`login ${userEmail(i)} -> ${res.status} ${res.body}`);
    }
    tokens.push(res.json('accessToken'));
  }
  return tokens;
}

export function trendStats(metric) {
  if (!metric) return null;
  const v = metric.values;
  return {
    count: v.count, avg: v.avg, min: v.min, med: v.med,
    p90: v['p(90)'], p95: v['p(95)'], p99: v['p(99)'], max: v.max,
  };
}

export function counterValue(metric) {
  return metric ? metric.values.count : 0;
}
