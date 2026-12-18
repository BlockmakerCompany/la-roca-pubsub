#!/usr/bin/env python3
"""T4.1.3 - Aborted sendfile at-least-once rollback.

A client requests a 160-byte payload over a tiny-RCVBUF socket and RSTs it
before reading. The group offset must not skip unread sequences: it stays at
0 (redelivery) or advances to 1 only when the kernel had buffered the whole
payload before the reset.
"""

import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import scalinglib as lib  # noqa: E402

TOPIC = "orders"
GROUP = 3
PAYLOAD = b"A" * 160


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_scaling_partial_"))
    lib.sweep()
    try:
        env = lib.compose_env(topics, ROCK_MAX_MSGS=1000)
        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)
        lib.publish(port, TOPIC, PAYLOAD)

        lib.raw_aborted_sub(port, TOPIC, GROUP, PAYLOAD)
        time.sleep(1.0)  # let the engine observe the RST

        offset = lib.read_idx(topics, TOPIC, GROUP)
        assert offset in (0, 1), f"offset skipped unread sequences: {offset}"

        status, _, body = lib.sub(port, TOPIC, group=GROUP)
        if offset == 0:
            assert status == 200 and body == PAYLOAD, (status, body[:16])
        else:
            # The kernel buffered the full payload before the RST: the read
            # was effectively delivered, so the next read is empty.
            assert status == 404, status
        lib.down()
        branch = "redelivered" if offset == 0 else "buffered-then-committed"
    finally:
        lib.sweep()

    print(f"[PASS] T4.1.3 aborted sendfile keeps at-least-once ({branch})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
