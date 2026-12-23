"""Exercise the installed http extension against a loopback HTTP server."""

import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer


class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/probe":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("X-Ivory-Test", "matched")
        self.end_headers()
        self.wfile.write(b"loopback ok")


def main(psql):
    sql = """
        BEGIN;
        CREATE EXTENSION http;
        SELECT http_set_curlopt('CURLOPT_PROXY', '') AS proxy_disabled \\gset
        SELECT status = 200 AND content = 'loopback ok' AND EXISTS (
            SELECT FROM unnest(headers) WHERE lower(field) = 'x-ivory-test'
            AND btrim(value, E' \\r\\n') = 'matched'
        ) FROM http_get(:'endpoint');
        ROLLBACK;
    """
    with HTTPServer(("127.0.0.1", 0), Fixture) as server:
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            endpoint = f"http://127.0.0.1:{server.server_port}/probe"
            result = subprocess.run(
                [psql, "-XqAtw", "-v", "ON_ERROR_STOP=1", "-v",
                 f"endpoint={endpoint}", "-f", "-"], input=sql,
                stdout=subprocess.PIPE, text=True, check=True, timeout=30)
            if result.stdout.strip() != "t":
                raise RuntimeError("Unexpected HTTP response")
        finally:
            server.shutdown()
            worker.join()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} path-to-psql")
    main(sys.argv[1])
