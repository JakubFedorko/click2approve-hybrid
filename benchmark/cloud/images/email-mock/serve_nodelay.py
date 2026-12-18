"""Cloud entry point for the benchmark e-mail mock: server.py's handler, unchanged, with TCP_NODELAY.

server.py answers with two sends (headers, then body). On a keep-alive connection the body then waits
for the client's delayed ACK (Nagle's algorithm): about 40 ms for the Linux clients of the local
benchmark, where it applied to both architectures alike. In Azure the API runs on Linux but the
Functions run on Windows, whose delayed-ACK timer is 200 ms, so the stall would lengthen (and bill)
only the hybrid's e-mail sends. With TCP_NODELAY the body leaves at once for every client, as with a
real provider. The receive stamp of a send is taken before its response is written.
"""
from http.server import ThreadingHTTPServer

import server

server.Handler.disable_nagle_algorithm = True

if __name__ == "__main__":
    httpd = ThreadingHTTPServer(("0.0.0.0", 8080), server.Handler)
    httpd.daemon_threads = True
    print(f"email-mock listening on :8080 (delay_ms={server.config['delay_ms']}, TCP_NODELAY)", flush=True)
    httpd.serve_forever()
