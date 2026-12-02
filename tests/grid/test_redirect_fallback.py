#!/usr/bin/env python3
"""T1.9.4 - No foreign owner in the registry: fall back to ROCK_REDIRECT_IP."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g


def main():
    g.cleanup()
    g.build()
    g.network()
    # Single node: it owns every partition, so there is no foreign owner and
    # the static fallback must answer without crashing.
    g.start("lr-fback", env={
        "ROCK_NODE_ID": "1",
        "ROCK_REDIRECT_IP": "127.0.0.1", "ROCK_REDIRECT_PORT": "8082",
    })
    port = g.wait_tcp("lr-fback")

    raw = (
        b"POST /pub/t1 HTTP/1.1\r\nHost: t\r\n"
        b"X-Roca-Key: ForeignNodeKey\r\n"
        b"Content-Length: 7\r\nConnection: close\r\n\r\npayload"
    )
    status, headers, _ = g.http_request(port, raw)
    assert status == b"HTTP/1.1 307 Temporary Redirect", status
    loc = headers[b"location"].decode()
    assert loc == "http://127.0.0.1:8082/pub/t1", loc
    print(f"[PASS] owner-unknown fallback keeps the static Location: {loc}")

    # The engine stays healthy after the fallback path.
    status, _, _ = g.get("/live", port)
    assert status.startswith(b"HTTP/1.1 200"), status
    print("[PASS] engine remains healthy after the fallback redirect")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.9.4")
