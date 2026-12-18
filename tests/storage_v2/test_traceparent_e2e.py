#!/usr/bin/env python3
"""T2.2.1 - End-to-end /pub & /mpub W3C trace propagation.

Publishes one message via ``POST /pub`` and three via ``POST /mpub`` with a
canonical 55-byte ``Traceparent`` header, then consumes all four sequences via
``GET /sub``. Every response must echo the exact ``traceparent`` header and an
exact ``Content-Length`` matching its payload.
"""

import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402

TOPIC = "orders"
TRACE = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_v2_trace_e2e_"))
    v2lib.sweep()
    try:
        env = v2lib.compose_env(topics, ROCK_MSG_SIZE=256,
                                ROCK_MAX_MSGS=1000, ROCK_KEY_SIZE=16)
        v2lib.up_detached(env)
        port = v2lib.port()
        v2lib.wait_ready(port)

        single = b"single-message"
        status, _, _ = v2lib.request(
            port, "POST", f"/pub/{TOPIC}", body=single,
            headers={"Traceparent": TRACE})
        assert status == 200, f"/pub failed: {status}"

        batched = [b"alpha", b"beta", b"gamma"]
        mpub_body = b"\n".join(batched) + b"\n"
        status, _, _ = v2lib.request(
            port, "POST", f"/mpub/{TOPIC}", body=mpub_body,
            headers={"Traceparent": TRACE})
        assert status == 200, f"/mpub failed: {status}"

        expected = [single] + batched
        for seq, payload in enumerate(expected):
            status, headers, body = v2lib.request(
                port, "GET", f"/sub/{TOPIC}/{seq}")
            headers = {k.lower(): v for k, v in headers.items()}
            assert status == 200, (seq, status)
            assert headers.get("traceparent") == TRACE, (seq, headers)
            assert headers.get("content-length") == str(len(payload)), (seq, headers)
            assert body == payload, (seq, body)

        v2lib.down()
    finally:
        v2lib.sweep()

    print("[PASS] T2.2.1 /pub and /mpub traceparent propagation")
    return 0


if __name__ == "__main__":
    sys.exit(main())
