#!/usr/bin/env python3
"""T1.2.1 - The 307 response is assembled with the correct Location header."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g


def main():
    g.cleanup()
    g.build()
    g.network()
    g.start("lr-307", env={"ROCK_NODE_ID": "1"})
    port = g.wait_tcp("lr-307")

    raw = (
        b"POST /pub/t1 HTTP/1.1\r\n"
        b"Host: test\r\n"
        b"X-Roca-Key: ForeignNodeKey\r\n"
        b"Content-Length: 7\r\n\r\n"
        b"payload"
    )
    status, headers, body = g.http_request(port, raw)
    assert status == b"HTTP/1.1 307 Temporary Redirect", status
    assert headers[b"location"] == b"http://127.0.0.1:8082/pub/t1", headers
    assert headers[b"content-length"] == b"0", headers
    assert body == b"", body
    print("[PASS] 307 Location =", headers[b"location"].decode())


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.2.1")
