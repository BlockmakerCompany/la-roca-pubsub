#!/usr/bin/env python3
"""T4.1.1 - Crash & reboot stateful resume.

A consumer group reads two messages, the broker is SIGTERMed and rebooted,
and the same group resumes exactly at the next unread sequence thanks to the
persisted ``<topic>.idx`` mapping. The companion file must not be mistaken
for a topic on the second boot.
"""

import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import scalinglib as lib  # noqa: E402

TOPIC = "orders"
GROUP = 7
MESSAGES = [f"M{i}".encode() for i in range(5)]


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_scaling_resume_"))
    lib.sweep()
    try:
        env = lib.compose_env(topics, ROCK_MAX_MSGS=1000)
        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)
        for message in MESSAGES:
            lib.publish(port, TOPIC, message)

        for expected in MESSAGES[:2]:
            status, _, body = lib.sub(port, TOPIC, group=GROUP)
            assert status == 200 and body == expected, (status, body)

        lib.stop_engine("SIGTERM")
        idx = topics / f"{TOPIC}.idx"
        assert idx.exists(), "companion .idx was not created"
        assert idx.stat().st_size == lib.IDX_MAP_SIZE, idx.stat().st_size
        assert lib.read_idx(topics, TOPIC, GROUP) == 2

        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)

        status, _, body = lib.sub(port, TOPIC, group=GROUP)
        assert status == 200 and body == MESSAGES[2], (status, body)

        # Stateless explicit seek still works after the reboot.
        status, _, body = lib.sub(port, TOPIC, seq=0)
        assert status == 200 and body == MESSAGES[0], (status, body)
        lib.down()
    finally:
        lib.sweep()

    print("[PASS] T4.1.1 stateful group resume across broker restart")
    return 0


if __name__ == "__main__":
    sys.exit(main())
