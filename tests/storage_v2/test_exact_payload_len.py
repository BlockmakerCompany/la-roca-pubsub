#!/usr/bin/env python3
"""T2.1.2 - Exact /sub length & zero stale-padding leakage.

Publishes a 100-byte payload to seq 0 and a 5-byte payload to seq 1. Both
``GET /sub`` and ``GET /batch`` must return exactly PayloadLen bytes with an
exact Content-Length, never the v1 padded ``msg_size - preamble - key`` tail.
"""

import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402

TOPIC = "exact_len"
LONG = b"X" * 100
SHORT = b"HELLO"


def publish(port, payload):
    status, _, _ = v2lib.request(
        port, "POST", f"/pub/{TOPIC}", body=payload,
        headers={"Content-Length": str(len(payload))})
    assert status == 200, f"publish failed: {status}"


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_v2_exact_"))
    v2lib.sweep()
    try:
        env = v2lib.compose_env(topics, ROCK_MSG_SIZE=256,
                                ROCK_MAX_MSGS=1000, ROCK_KEY_SIZE=16)
        v2lib.up_detached(env)
        port = v2lib.port()
        v2lib.wait_ready(port)

        publish(port, LONG)
        publish(port, SHORT)

        status, headers, body = v2lib.request(port, "GET", f"/sub/{TOPIC}/0")
        assert status == 200
        assert headers.get("Content-Length") == "100", headers
        assert body == LONG, f"seq 0 leaked {len(body) - 100} extra bytes"

        status, headers, body = v2lib.request(port, "GET", f"/sub/{TOPIC}/1")
        assert status == 200
        assert headers.get("Content-Length") == "5", headers
        assert body == SHORT, f"seq 1 body is {body!r}"

        status, headers, body = v2lib.request(
            port, "GET", f"/batch/{TOPIC}/0/2")
        assert status == 200
        expected = LONG + b"\n" + SHORT + b"\n"
        assert headers.get("Content-Length") == str(len(expected)), headers
        assert body == expected, f"batch body mismatch: {body[:32]!r}..."
        v2lib.down()
    finally:
        v2lib.sweep()

    print("[PASS] T2.1.2 exact /sub and /batch lengths (zero stale padding)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
