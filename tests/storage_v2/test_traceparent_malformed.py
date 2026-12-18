#!/usr/bin/env python3
"""T2.2.2 - Untraced, malformed & boundary-truncated resilience.

Publishes four messages: (a) without ``traceparent``, (b) with a short value,
(c) with 55 bytes lacking the W3C hyphens, and (d) with a 54-byte shaped value
right at the end of the header block. All publishes must return 200, payloads
must arrive intact, and no ``/sub`` response may emit a ``traceparent`` header.
"""

import socket
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402

TOPIC = "orders"


def raw_publish(port, extra_headers, body):
    """Sends a raw POST so case (d) controls the exact header-block boundary."""
    request = (b"POST /pub/" + TOPIC.encode() + b" HTTP/1.1\r\n"
               b"Host: test\r\n" + extra_headers + b"\r\n" + body)
    with socket.create_connection(("127.0.0.1", port), timeout=5) as sock:
        sock.sendall(request)
        data = b""
        while b"\r\n\r\n" not in data:
            chunk = sock.recv(4096)
            if not chunk:
                break
            data += chunk
    assert data.startswith(b"HTTP/1.1 200"), data


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_v2_trace_bad_"))
    v2lib.sweep()
    try:
        env = v2lib.compose_env(topics, ROCK_MSG_SIZE=256,
                                ROCK_MAX_MSGS=1000, ROCK_KEY_SIZE=16)
        v2lib.up_detached(env)
        port = v2lib.port()
        v2lib.wait_ready(port)

        expected = []

        # (a) No traceparent at all.
        payload = b"no-trace"
        status, _, _ = v2lib.request(port, "POST", f"/pub/{TOPIC}", body=payload)
        assert status == 200, status
        expected.append(payload)

        # (b) Too-short value.
        payload = b"short-value"
        status, _, _ = v2lib.request(
            port, "POST", f"/pub/{TOPIC}", body=payload,
            headers={"traceparent": "00-short"})
        assert status == 200, status
        expected.append(payload)

        # (c) Exactly 55 bytes but missing the W3C hyphens.
        payload = b"no-hyphens"
        status, _, _ = v2lib.request(
            port, "POST", f"/pub/{TOPIC}", body=payload,
            headers={"traceparent": "0" * 55})
        assert status == 200, status
        expected.append(payload)

        # (d) 54 shaped bytes right before the end of the header block: the
        # CRLF pair starts at offset 54, so it is not a 55-byte value.
        payload = b"boundary-truncated"
        value54 = ("00-" + "a" * 32 + "-" + "b" * 16 + "-" + "0").encode()
        assert len(value54) == 54
        raw_publish(port, b"Traceparent: " + value54 + b"\r\n", payload)
        expected.append(payload)

        for seq, want in enumerate(expected):
            status, headers, body = v2lib.request(
                port, "GET", f"/sub/{TOPIC}/{seq}")
            headers = {k.lower(): v for k, v in headers.items()}
            assert status == 200, (seq, status)
            assert "traceparent" not in headers, (seq, headers)
            assert body == want, (seq, body)

        v2lib.down()
    finally:
        v2lib.sweep()

    print("[PASS] T2.2.2 malformed and truncated traceparent resilience")
    return 0


if __name__ == "__main__":
    sys.exit(main())
