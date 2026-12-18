"""Minimal mock of the Azure Communication Services Email REST API.

Both architectures send email through the ACS SDK (`EmailClient.SendAsync(WaitUntil.Started, ...)`):
the original from an in-process Hangfire job, the hybrid from the queue-triggered Azure Function.
Pointing the ACS connection string at this server (`endpoint=http://email-mock:8080/;accesskey=...`)
lets the benchmark exercise the real side-effect path without sending real email.

Besides answering like ACS, the mock measures end-to-end notification delay: k6 encodes the request
send time into each approver address (`n<epoch-ms>a<i>v<vu>i<iter>@example.com`), and the mock
computes `receive time - encoded time` per recipient. k6 and the mock run in containers on the same
Docker VM, so both read the same clock.

Endpoints
  POST /emails:send?...           ACS send (202 + operation id), after `delay_ms`; 503 in fail mode
  GET  /emails/operations/<id>    ACS operation status (always Succeeded)
  GET  /stats[?raw=1]             counters and delay percentiles (raw samples with raw=1)
  POST /admin/reset               clear counters
  POST /admin/config              JSON {"delay_ms": int, "fail": bool}; returns config + now_ms
  GET  /health                    liveness
"""

import json
import os
import re
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

STAMP = re.compile(r"^n(\d{13})a")

lock = threading.Lock()
config = {"delay_ms": int(os.environ.get("EMAIL_DELAY_MS", "150")), "fail": False}
state = {}


def reset():
    state.update(
        received=0,        # accepted send calls (one per recipient in this application)
        failed=0,          # send calls rejected in fail mode
        unique=set(),      # distinct recipient addresses, to detect duplicate deliveries
        samples=[],        # (receive_ms, delay_ms) for recipients carrying a timestamp
        first_ms=None,
        last_ms=None,
    )


reset()


def percentile(sorted_values, p):
    if not sorted_values:
        return None
    k = (len(sorted_values) - 1) * p / 100.0
    lo, hi = int(k), min(int(k) + 1, len(sorted_values) - 1)
    return sorted_values[lo] + (sorted_values[hi] - sorted_values[lo]) * (k - lo)


def snapshot(raw):
    with lock:
        delays = sorted(d for _, d in state["samples"])
        out = {
            "received": state["received"],
            "unique_recipients": len(state["unique"]),
            "duplicates": state["received"] - len(state["unique"]),
            "failed": state["failed"],
            "first_ms": state["first_ms"],
            "last_ms": state["last_ms"],
            "delay_ms": {
                "count": len(delays),
                "p50": percentile(delays, 50),
                "p90": percentile(delays, 90),
                "p95": percentile(delays, 95),
                "p99": percentile(delays, 99),
                "max": delays[-1] if delays else None,
            },
            "config": dict(config),
            "now_ms": int(time.time() * 1000),
        }
        if raw:
            out["samples"] = list(state["samples"])
        return out


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _json(self, status, body, headers=None):
        payload = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(payload)

    def _body(self):
        length = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(length) if length else b""

    def do_GET(self):
        if self.path.startswith("/health"):
            return self._json(200, {"ok": True})
        if self.path.startswith("/stats"):
            return self._json(200, snapshot("raw=1" in self.path))
        if self.path.startswith("/emails/operations/"):
            op_id = self.path.split("/")[3].split("?")[0]
            return self._json(200, {"id": op_id, "status": "Succeeded"})
        self._json(404, {"error": "not found"})

    def do_POST(self):
        body = self._body()
        if self.path.startswith("/admin/reset"):
            with lock:
                reset()
            return self._json(200, {"ok": True})
        if self.path.startswith("/admin/config"):
            update = json.loads(body or b"{}")
            with lock:
                config.update({k: update[k] for k in ("delay_ms", "fail") if k in update})
                current = dict(config)
            # now_ms lets the caller timestamp the change on the mock's clock (same clock as deliveries).
            return self._json(200, {**current, "now_ms": int(time.time() * 1000)})
        if "emails:send" in self.path:
            return self._send(body)
        self._json(404, {"error": "not found"})

    def _send(self, body):
        with lock:
            delay_ms, fail = config["delay_ms"], config["fail"]
        if delay_ms > 0:
            time.sleep(delay_ms / 1000.0)
        if fail:
            with lock:
                state["failed"] += 1
            return self._json(503, {"error": {"code": "ServiceUnavailable", "message": "mock outage"}})

        now_ms = int(time.time() * 1000)
        try:
            message = json.loads(body or b"{}")
            recipients = [r.get("address", "") for r in message.get("recipients", {}).get("to", [])]
        except ValueError:
            recipients = []
        with lock:
            for address in recipients:
                state["received"] += 1
                state["unique"].add(address.lower())
                match = STAMP.match(address.lower())
                if match:
                    state["samples"].append((now_ms, now_ms - int(match.group(1))))
            state["first_ms"] = state["first_ms"] or now_ms
            state["last_ms"] = now_ms

        op_id = str(uuid.uuid4())
        host = self.headers.get("Host", "email-mock:8080")
        self._json(
            202,
            {"id": op_id, "status": "Running"},
            {
                "Operation-Location": f"http://{host}/emails/operations/{op_id}?api-version=2023-03-31",
                "operation-id": op_id,
                "Retry-After": "1",
            },
        )


if __name__ == "__main__":
    server = ThreadingHTTPServer(("0.0.0.0", 8080), Handler)
    server.daemon_threads = True
    print(f"email-mock listening on :8080 (delay_ms={config['delay_ms']})", flush=True)
    server.serve_forever()
