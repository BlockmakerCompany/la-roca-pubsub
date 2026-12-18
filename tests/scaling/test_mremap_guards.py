#!/usr/bin/env python3
"""T4.3.2 - Hard ceiling backpressure (507) & multi-worker boot exclusion.

With a 128-slot ceiling the first 128 publishes succeed, the rest answer
507 Insufficient Storage while /sub keeps serving. Grow mode also refuses a
second process on :8080 and any sibling worker (ROCK_WORKER_ID/ROCK_WORKERS).
"""

import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import scalinglib as lib  # noqa: E402

TOPIC = "capped"
SLOTS = 64
CEILING = 33024          # (33024 - 256) / 256 = 128 slots
TOTAL = 140
MAX_SLOTS = 128


def base_env(topics):
    return lib.compose_env(
        topics, engine_image=lib.WORKERS_IMAGE,
        ROCK_MSG_SIZE=256, ROCK_MAX_MSGS=SLOTS,
        ROCK_MAX_TOPIC_BYTES=CEILING, ROCK_RETENTION_MODE="grow")


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_scaling_capped_"))
    lib.sweep()
    try:
        env = base_env(topics)
        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)

        statuses = [lib.publish_raw(port, TOPIC, f"CAP-{i:04d}".encode())
                    for i in range(TOTAL)]
        assert statuses[:MAX_SLOTS] == [200] * MAX_SLOTS, statuses[:MAX_SLOTS + 2]
        assert all(status == 507 for status in statuses[MAX_SLOTS:]), statuses[-5:]

        header = lib.read_header(topics / f"{TOPIC}.log")
        assert header["max_msgs"] == MAX_SLOTS, header
        assert header["claim_seq"] == MAX_SLOTS, header

        # Reads keep working at the ceiling.
        for seq in (0, MAX_SLOTS - 1):
            status, _, body = lib.sub(port, TOPIC, seq=seq)
            assert status == 200 and body, (seq, status, body)

        # A second process cannot attach to :8080 (no SO_REUSEPORT in grow).
        second = subprocess.run(
            ["docker", "exec", lib.CONTAINER, "/app/micro-pubsub"],
            capture_output=True, timeout=30)
        assert second.returncode != 0, "second process attached to :8080"

        # Sibling worker: fails fast at the server guard.
        lib.down()
        env_sibling = base_env(topics)
        env_sibling["ROCK_WORKER_ID"] = "1"
        assert lib.up_and_wait_exit(env_sibling) != 0, "ROCK_WORKER_ID=1 booted"

        # Declared multi-worker count: same hard fail.
        lib.down()
        env_multi = base_env(topics)
        env_multi["ROCK_WORKERS"] = "2"
        assert lib.up_and_wait_exit(env_multi) != 0, "ROCK_WORKERS=2 booted"
        lib.down()
    finally:
        lib.sweep()

    print("[PASS] T4.3.2 ceiling 507 backpressure and grow-mode boot exclusion")
    return 0


if __name__ == "__main__":
    sys.exit(main())
