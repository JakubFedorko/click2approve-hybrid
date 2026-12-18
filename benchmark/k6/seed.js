// Registers the benchmark user pool on a fresh stack. Run once per trial, before any measurement.
import http from 'k6/http';
import { fail } from 'k6';
import { BASE_URL, USER_COUNT, PASSWORD, JSON_HEADERS, userEmail } from './common.js';

export const options = { vus: 1, iterations: 1 };

export default function () {
  for (let i = 0; i < USER_COUNT; i++) {
    const res = http.post(
      `${BASE_URL}/api/account/register`,
      JSON.stringify({ email: userEmail(i), password: PASSWORD }),
      { headers: JSON_HEADERS },
    );
    if (res.status !== 200) {
      fail(`register ${userEmail(i)} -> ${res.status} ${res.body}`);
    }
  }
}
