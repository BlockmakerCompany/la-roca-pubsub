#!/usr/bin/env python3
"""T2.0.3 - Heterogeneous multi-topic isolation.

Creates Topic A with ``ROCK_MSG_SIZE=256, ROCK_KEY_SIZE=16`` then Topic B with
``ROCK_MSG_SIZE=512, ROCK_KEY_SIZE=32``. Reboots with both files present (and a
poisoned environment) and interleaves ``POST /pub`` + ``GET /sub`` on both.
Every topic must keep its disk-authority geometry and serve intact
key/payload pairs with independent sequences.
"""

import struct
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402

TOPIC_A = "hetero_a"
TOPIC_B = "hetero_b"
KEY_A = "A" * 16
KEY_B = "B" * 32
PAYLOAD_A = b"A" * 120
PAYLOAD_B = b"B" * 400


def boot(topics, **env_overrides):
    v2lib.sweep()
    env = v2lib.compose_env(topics, **env_overrides)
    v2lib.up_detached(env)
    port = v2lib.port()
    v2lib.wait_live(port)
    return env, port


def publish(port, topic, payload, key):
    status, _, _ = v2lib.request(
        port, "POST", f"/pub/{topic}", body=payload,
        headers={"X-Roca-Key": key, "Content-Length": str(len(payload))})
    assert status == 200, f"publish to {topic} failed: {status}"


def consume(port, topic, seq, expected_payload, expected_key):
    status, headers, body = v2lib.request(port, "GET", f"/sub/{topic}/{seq}")
    assert status == 200, f"consume {topic}/{seq} failed: {status}"
    assert body.rstrip(b"\x00") == expected_payload, \
        f"{topic}/{seq} payload corrupted: {body[:32]!r}"
    lowered = {name.lower(): value for name, value in headers.items()}
    assert lowered.get("x-roca-key") == expected_key, \
        f"{topic}/{seq} key corrupted: {lowered.get('x-roca-key')!r}"


def read_header(path):
    data = path.read_bytes()[:64]
    assert data[32:36] == b"LRC2", f"{path.name}: missing v2 magic"
    version = struct.unpack_from("<I", data, 36)[0]
    msg_size, max_msgs, key_size = struct.unpack_from("<QQQ", data, 8)
    map_size = struct.unpack_from("<Q", data, 40)[0]
    claim_seq, committed, consumer = struct.unpack_from("<QQQ", data, 0)
    return {
        "version": version, "msg_size": msg_size, "max_msgs": max_msgs,
        "key_size": key_size, "map_size": map_size, "claim_seq": claim_seq,
        "committed_tail": committed, "consumer_head": consumer,
    }


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_v2_hetero_"))
    try:
        # Topic A: 256 B slots, 16 B keys.
        env, port = boot(topics, ROCK_MSG_SIZE=256, ROCK_MAX_MSGS=1000,
                         ROCK_KEY_SIZE=16)
        publish(port, TOPIC_A, PAYLOAD_A, KEY_A)
        publish(port, TOPIC_A, PAYLOAD_A, KEY_A)
        v2lib.down()

        # Topic B: 512 B slots, 32 B keys (A already exists on disk).
        env, port = boot(topics, ROCK_MSG_SIZE=512, ROCK_MAX_MSGS=1000,
                         ROCK_KEY_SIZE=32)
        publish(port, TOPIC_B, PAYLOAD_B, KEY_B)
        publish(port, TOPIC_B, PAYLOAD_B, KEY_B)
        v2lib.down()

        # Reboot with both files and a poisoned environment: per-topic headers
        # must win over process-wide rt_* values.
        env, port = boot(topics, ROCK_MSG_SIZE=1024, ROCK_MAX_MSGS=50,
                         ROCK_KEY_SIZE=64)
        publish(port, TOPIC_A, PAYLOAD_A, KEY_A)   # A seq 2
        publish(port, TOPIC_B, PAYLOAD_B, KEY_B)   # B seq 2
        consume(port, TOPIC_A, 0, PAYLOAD_A, KEY_A)
        consume(port, TOPIC_B, 0, PAYLOAD_B, KEY_B)
        consume(port, TOPIC_A, 1, PAYLOAD_A, KEY_A)
        consume(port, TOPIC_B, 1, PAYLOAD_B, KEY_B)
        consume(port, TOPIC_A, 2, PAYLOAD_A, KEY_A)
        consume(port, TOPIC_B, 2, PAYLOAD_B, KEY_B)
        v2lib.down()
    finally:
        v2lib.sweep()

    header_a = read_header(topics / f"{TOPIC_A}.log")
    header_b = read_header(topics / f"{TOPIC_B}.log")
    assert header_a["version"] == 2 and header_b["version"] == 2
    assert (header_a["msg_size"], header_a["key_size"]) == (256, 16), header_a
    assert (header_b["msg_size"], header_b["key_size"]) == (512, 32), header_b
    assert header_a["max_msgs"] == 1000 and header_b["max_msgs"] == 1000
    assert header_a["map_size"] == (topics / f"{TOPIC_A}.log").stat().st_size
    assert header_b["map_size"] == (topics / f"{TOPIC_B}.log").stat().st_size
    assert header_a["claim_seq"] == 3 and header_b["claim_seq"] == 3

    print("[PASS] T2.0.3 heterogeneous multi-topic isolation")
    return 0


if __name__ == "__main__":
    sys.exit(main())
