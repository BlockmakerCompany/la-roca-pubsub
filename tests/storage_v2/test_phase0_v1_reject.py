#!/usr/bin/env python3
"""T2.0.2 - Strict v1 file rejection & truncation guard.

Places a legacy v1.5.0 ``.log`` (zeros at offset +32), a truncated 128 B
``.log``, a wrong-version header and a header whose map_size exceeds the file
in the data directory, then boots La Roca. The engine must exit non-zero with
a clear stderr diagnostic and must not mutate any file.
"""

import struct
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import v2lib  # noqa: E402

MAGIC = 0x3243524C  # "LRC2" little-endian
TOPIC_HEADER_SIZE = 256


def legacy_v1_log():
    buf = bytearray(4096)
    struct.pack_into("<Q", buf, 0, 3)     # claim_seq
    struct.pack_into("<Q", buf, 8, 256)   # msg_size
    struct.pack_into("<Q", buf, 16, 10)   # max_messages
    struct.pack_into("<Q", buf, 24, 16)   # key_size
    return bytes(buf)  # offset +32 stays zero: no v2 magic/version


def truncated_log():
    return b"\x00" * 128


def wrong_version_log():
    buf = bytearray(4096)
    struct.pack_into("<Q", buf, 8, 256)
    struct.pack_into("<Q", buf, 16, 10)
    struct.pack_into("<Q", buf, 24, 16)
    struct.pack_into("<I", buf, 32, MAGIC)
    struct.pack_into("<I", buf, 36, 1)    # v1 version, not 2
    struct.pack_into("<Q", buf, 40, 4096)
    return bytes(buf)


def oversized_map_log():
    buf = bytearray(4096)
    struct.pack_into("<Q", buf, 8, 256)
    struct.pack_into("<Q", buf, 16, 10)
    struct.pack_into("<Q", buf, 24, 16)
    struct.pack_into("<I", buf, 32, MAGIC)
    struct.pack_into("<I", buf, 36, 2)
    struct.pack_into("<Q", buf, 40, 8192)  # claims more bytes than the file has
    return bytes(buf)


CASES = [
    ("legacy_v1", legacy_v1_log()),
    ("empty", b""),
    ("truncated", truncated_log()),
    ("wrong_version", wrong_version_log()),
    ("oversized_map", oversized_map_log()),
]


def main():
    v2lib.sweep()
    try:
        for name, content in CASES:
            topics = Path(tempfile.mkdtemp(prefix=f"laroca_v2_{name}_"))
            topic_file = topics / f"{name}.log"
            topic_file.write_bytes(content)
            before = v2lib.sha256(topic_file)

            env = v2lib.compose_env(topics)
            rc = v2lib.up_and_wait_exit(env)
            logs = v2lib.compose_logs(env)
            v2lib.down()

            if rc == 0:
                raise AssertionError(f"{name}: engine accepted an invalid topic file")
            if "v1/corrupt topic file rejected" not in logs:
                raise AssertionError(f"{name}: missing rejection diagnostic\n{logs}")
            if v2lib.sha256(topic_file) != before:
                raise AssertionError(f"{name}: engine mutated the rejected file")

            print(f"[PASS] T2.0.2 {name}: rejected (exit {rc}) and left intact")
    finally:
        v2lib.sweep()

    print("[PASS] T2.0.2 strict v1/corrupt rejection & truncation guard")
    return 0


if __name__ == "__main__":
    sys.exit(main())
