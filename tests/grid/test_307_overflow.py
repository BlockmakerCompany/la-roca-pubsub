#!/usr/bin/env python3
"""T1.2.3 - A maliciously long foreign URI is rejected with 414, no crash."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g


def main():
    g.cleanup()
    g.build()
    g.network()
    g.start("lr-overflow", env={"ROCK_NODE_ID": "1"})
    port = g.wait_tcp("lr-overflow")

    uri = "/pub?pad=" + ("A" * 3800)
    raw = (
        f"POST {uri} HTTP/1.1\r\n"
        "Host: test\r\n"
        "X-Roca-Key: ForeignNodeKey\r\n"
        "Content-Length: 1\r\n\r\nx"
    ).encode()
    status, _, _ = g.http_request(port, raw)
    assert status == b"HTTP/1.1 414 URI Too Long", status
    print("[PASS] oversized URI safely rejected with 414")

    status, _, _ = g.get("/live", port)
    assert status.startswith(b"HTTP/1.1 200"), status
    print("[PASS] engine remained alive after the overflow attempt")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.2.3")
