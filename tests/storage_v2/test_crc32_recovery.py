#!/usr/bin/env python3
"""T2.1.3 - Torn tail recovery & header reconciliation.

Publishes 50 valid messages, stops La Roca and corrupts seq 50 in the raw
``.log`` file (claim_seq = 51, Status = 1). On reboot the engine must boot
cleanly, zero slot 50, reconcile claim_seq and committed_tail to 50, preserve
0..49, and let the next publish land at seq 50. A second scenario corrupts the
payload of a checksummed slot; a third rolls committed_tail back to prove the
recovery scan advances over a fully valid slot.
"""

import struct
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402

TOPIC = "recover"
MAX_MSGS = 1000
MSG_SIZE = 256
KEY_SIZE = 16
COUNT = 50
PAYLOADS = [f"message-{i:03d}".encode() for i in range(COUNT)]


def boot(topics):
    v2lib.sweep()
    env = v2lib.compose_env(topics, ROCK_MSG_SIZE=MSG_SIZE,
                            ROCK_MAX_MSGS=MAX_MSGS, ROCK_KEY_SIZE=KEY_SIZE)
    v2lib.up_detached(env)
    port = v2lib.port()
    v2lib.wait_ready(port)
    return port


def publish(port, payload):
    status, _, _ = v2lib.request(
        port, "POST", f"/pub/{TOPIC}", body=payload,
        headers={"Content-Length": str(len(payload))})
    assert status == 200, f"publish failed: {status}"


def consume(port, seq):
    status, headers, body = v2lib.request(port, "GET", f"/sub/{TOPIC}/{seq}")
    return status, headers, body


def patch_header(path, offset, value):
    with open(path, "r+b") as handle:
        handle.seek(offset)
        handle.write(struct.pack("<Q", value))


def write_slot(path, header, seq, slot):
    with open(path, "r+b") as handle:
        handle.seek(v2lib.slot_offset(seq, header))
        handle.write(bytes(slot[:header["msg_size"]]))


def main():
    topics = Path(tempfile.mkdtemp(prefix="laroca_v2_recover_"))
    log = topics / f"{TOPIC}.log"
    try:
        # --- Seed 50 valid messages ---
        port = boot(topics)
        for payload in PAYLOADS:
            publish(port, payload)
        v2lib.down()

        header = v2lib.read_header(log)
        assert header["claim_seq"] == COUNT, header
        assert header["committed_tail"] == COUNT, header

        # --- Scenario A: torn write (Status = 1) at seq 50 ---
        patch_header(log, 0, COUNT + 1)  # claim_seq = 51
        torn = bytearray(header["msg_size"])
        torn[0] = 1  # Status = writing
        struct.pack_into("<Q", torn, 1, COUNT)
        write_slot(log, header, COUNT, torn)

        port = boot(topics)
        for i, payload in enumerate(PAYLOADS):
            status, _, body = consume(port, i)
            assert status == 200 and body == payload, f"seq {i} lost: {body!r}"
        status, _, _ = consume(port, COUNT)
        assert status == 404, f"torn slot served: {status}"
        publish(port, b"after-a")
        status, headers, body = consume(port, COUNT)
        assert status == 200 and body == b"after-a", (status, body)
        v2lib.down()

        header = v2lib.read_header(log)
        assert header["claim_seq"] == COUNT + 1, header
        assert header["committed_tail"] == COUNT + 1, header

        # --- Scenario B: payload bit flip behind a valid stored CRC ---
        patch_header(log, 0, COUNT + 2)  # claim_seq = 52
        slot = bytearray(header["msg_size"])
        slot[0] = 2                       # Status = ready
        struct.pack_into("<Q", slot, 1, COUNT + 1)
        slot[9] = 0                       # HasTrace
        payload = b"HELLO"
        struct.pack_into("<I", slot, v2lib.SLOT_PAYLOAD_LEN_OFF, len(payload))
        key = b"\x00" * KEY_SIZE
        covered = bytes(slot[1:v2lib.SLOT_CRC32C_OFF]) + key + payload
        struct.pack_into("<I", slot, v2lib.SLOT_CRC32C_OFF,
                         v2lib.crc32c(covered))
        slot[v2lib.SLOT_PREAMBLE_SIZE:
             v2lib.SLOT_PREAMBLE_SIZE + KEY_SIZE] = key
        start = v2lib.SLOT_PREAMBLE_SIZE + KEY_SIZE
        slot[start:start + len(payload)] = payload
        slot[start] ^= 0xFF                # corrupt AFTER the CRC was computed
        write_slot(log, header, COUNT + 1, slot)

        port = boot(topics)
        header = v2lib.read_header(log)
        assert header["claim_seq"] == COUNT + 1, header
        assert header["committed_tail"] == COUNT + 1, header
        status, _, _ = consume(port, COUNT + 1)
        assert status == 404, f"CRC-mismatched slot served: {status}"
        publish(port, b"after-b")
        status, _, body = consume(port, COUNT + 1)
        assert status == 200 and body == b"after-b", (status, body)
        v2lib.down()

        # --- Scenario C: committed_tail lags a fully valid slot ---
        patch_header(log, 48, COUNT + 1)  # committed_tail = 51, claim stays 52
        port = boot(topics)
        header = v2lib.read_header(log)
        assert header["claim_seq"] == COUNT + 2, header
        assert header["committed_tail"] == COUNT + 2, header
        status, _, body = consume(port, COUNT + 1)
        assert status == 200 and body == b"after-b", (status, body)
        v2lib.down()
    finally:
        v2lib.sweep()

    print("[PASS] T2.1.3 torn tail recovery & header reconciliation")
    return 0


if __name__ == "__main__":
    sys.exit(main())
