#!/usr/bin/env python3
"""T1.7.1 - ROCK_POD_NAME ordinal becomes the node identity (Downward API)."""
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

ORDINAL = 42
OFFSET = ORDINAL * 16  # heartbeat slot geometry: NodeID * 16


def main():
    g.cleanup()
    g.build()
    g.network()
    g.start("lr-identity", env={"ROCK_POD_NAME": "la-roca-engine-42"})
    port = g.wait_tcp("lr-identity")

    doc = g.json_meta(port)
    node_ids = [node["id"] for node in doc.get("nodes", [])]
    assert ORDINAL in node_ids, f"node 42 missing from /meta: {doc}"
    print("[PASS] /meta reports the derived node_id=42")

    g.wait_for(
        lambda: struct.unpack_from(
            "<I", g.cluster_idx("lr-identity"), OFFSET
        )[0] == ORDINAL,
        label="heartbeat at slot 42 * 16",
    )
    print("[PASS] heartbeat commits at O(1) offset 672 (42 * 16)")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.7.1")
