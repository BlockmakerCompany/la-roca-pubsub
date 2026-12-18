#!/usr/bin/env python3
"""T4.3.1 - Multi-expansion mremap growth & historical data integrity.

Boots a 64-slot grow topic, publishes 1,000 messages (forcing several 2x
expansions) and reads every sequence back: linear addressing means each
historical message stays at its exact original offset, proving there is no
modulus relocation corruption.
"""

import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import scalinglib as lib  # noqa: E402

TOPIC = "grow"
TOTAL = 1000
INITIAL_SLOTS = 64
CEILING = 1048576

MAPS_SCAN = r'''
for p in /proc/[0-9]*; do
    [ -r "$p/comm" ] || continue
    [ "$(cat $p/comm 2>/dev/null)" = "micro-pubsub" ] || continue
    cat $p/maps
done
'''


def mapping_bytes():
    total = 0
    for line in lib.docker_exec("sh", "-c", MAPS_SCAN).splitlines():
        if f"{TOPIC}.log" not in line:
            continue
        span = line.split()[0]
        start, end = (int(part, 16) for part in span.split("-"))
        total = max(total, end - start)
    return total


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_scaling_grow_"))
    lib.sweep()
    try:
        env = lib.compose_env(
            topics, engine_image=lib.WORKERS_IMAGE,
            ROCK_MSG_SIZE=256, ROCK_MAX_MSGS=INITIAL_SLOTS,
            ROCK_MAX_TOPIC_BYTES=CEILING, ROCK_RETENTION_MODE="grow")
        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)

        payloads = [f"GROW-{i:04d}".encode() for i in range(TOTAL)]
        for payload in payloads:
            status = lib.publish_raw(port, TOPIC, payload)
            assert status == 200, status

        header = lib.read_header(topics / f"{TOPIC}.log")
        assert header["claim_seq"] == TOTAL, header
        assert header["max_msgs"] >= 1024, header   # at least 4 doublings
        assert header["map_size"] == 256 + header["max_msgs"] * 256, header

        # The VMA really grew (hot_resize only publishes geometry post-mremap).
        mapped = mapping_bytes()
        assert mapped >= header["map_size"], (mapped, header["map_size"])

        # Every historical sequence is intact at its exact ID.
        for seq, payload in enumerate(payloads):
            status, _, body = lib.sub(port, TOPIC, seq=seq)
            assert status == 200 and body == payload, (seq, status, body)

        lib.down()
    finally:
        lib.sweep()

    print(f"[PASS] T4.3.1 {TOTAL} messages across {header['max_msgs']} slots, "
          "zero relocation")
    return 0


if __name__ == "__main__":
    sys.exit(main())
