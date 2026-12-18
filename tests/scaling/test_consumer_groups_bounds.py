#!/usr/bin/env python3
"""T4.1.2 - Multi-group isolation, explicit seek & bounds guard.

Each group owns an independent 8-byte slot in ``<topic>.idx``; an explicit
``/sub/<topic>/<seq>`` with a group commits ``seq + 1``; out-of-range or
missing group headers answer 400.
"""

import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import scalinglib as lib  # noqa: E402

TOPIC = "orders"
MESSAGES = [b"P0", b"P1", b"P2", b"P3"]


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_scaling_groups_"))
    lib.sweep()
    try:
        env = lib.compose_env(topics, ROCK_MAX_MSGS=1000)
        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)
        for message in MESSAGES:
            lib.publish(port, TOPIC, message)

        # Group 0 drains all four messages.
        for expected in MESSAGES:
            status, _, body = lib.sub(port, TOPIC, group=0)
            assert status == 200 and body == expected, (status, body)
        # Group 0 is the ring backpressure authority.
        assert lib.read_header(topics / f"{TOPIC}.log")["consumer_head"] == 4

        # Group 511 has its own cursor: starts at 0.
        status, _, body = lib.sub(port, TOPIC, group=511)
        assert status == 200 and body == MESSAGES[0], (status, body)

        # Explicit seek for group 0 back to seq 2 commits 3.
        status, _, body = lib.sub(port, TOPIC, group=0, seq=2)
        assert status == 200 and body == MESSAGES[2], (status, body)
        assert lib.read_idx(topics, TOPIC, 0) == 3

        status, _, body = lib.sub(port, TOPIC, group=511)
        assert status == 200 and body == MESSAGES[1], (status, body)

        status, _, body = lib.sub(port, TOPIC, group=0)
        assert status == 200 and body == MESSAGES[3], (status, body)

        # Bounds guard: > 511, negative and headerless group-only form.
        for bad_group in (512, -1):
            status, _, _ = lib.sub(port, TOPIC, group=bad_group)
            assert status == 400, (bad_group, status)
        status, _, _ = lib.sub(port, TOPIC)
        assert status == 400, status
        lib.down()
    finally:
        lib.sweep()

    print("[PASS] T4.1.2 multi-group isolation, explicit seek and bounds guard")
    return 0


if __name__ == "__main__":
    sys.exit(main())
