#!/usr/bin/env python3
"""Raw-slot + /sub verifier for the T2.1.4 SIGKILL chaos test.

Every sequence below committed_tail must be a committed Slot v2 record with a
matching sequence, a valid PayloadLen, a valid CRC32C, and ``GET /sub`` must
return exactly PayloadLen bytes identical to the stored payload.
"""

import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402


def main():
    topics_dir, topic, port = Path(sys.argv[1]), sys.argv[2], int(sys.argv[3])
    log = topics_dir / f"{topic}.log"
    header = v2lib.read_header(log)
    committed = header["committed_tail"]
    claim = header["claim_seq"]
    assert committed == claim, f"header not reconciled: claim={claim} committed={committed}"
    assert committed > 0, "chaos produced no committed messages"

    max_payload = (header["msg_size"] - v2lib.SLOT_PREAMBLE_SIZE
                   - header["key_size"])
    for seq in range(committed):
        slot = v2lib.read_slot(log, seq, header)
        assert slot[0] == 2, f"seq {seq}: status {slot[0]}"
        assert struct.unpack_from("<Q", slot, 1)[0] == seq, f"seq {seq}: id mismatch"
        payload_len = v2lib.slot_payload_len(slot)
        assert payload_len <= max_payload, f"seq {seq}: payloadLen {payload_len}"
        assert v2lib.slot_crc_ok(slot, header["key_size"]), f"seq {seq}: bad CRC"

        status, headers, body = v2lib.request(port, "GET", f"/sub/{topic}/{seq}")
        assert status == 200, f"seq {seq}: /sub status {status}"
        lowered = {name.lower(): value for name, value in headers.items()}
        assert lowered.get("content-length") == str(payload_len), \
            f"seq {seq}: Content-Length {lowered.get('content-length')} != {payload_len}"
        assert body == v2lib.slot_payload(slot, header["key_size"]), \
            f"seq {seq}: served payload mismatch"

    print(f"[PASS] T2.1.4 verified {committed} committed slots (CRC + exact /sub length)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
