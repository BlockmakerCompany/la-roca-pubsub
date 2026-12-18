#!/usr/bin/env python3
"""T5.1.2 - Worker-0 owner-block telemetry publisher."""

import gridlib as g


def test_owner_block_telemetry():
    g.new_workdir()
    g.extra_env(ROCK_MAX_MSGS=1000)
    g.up("node2")
    g.wait_live("node2")

    status = g.request("node2", "POST", "/mpub/telemetry", body=b"x\n" * 500)[0]
    assert status == 200, "/mpub answered %s" % status

    fields = g.wait_for(
        lambda: (lambda f: f if f["total_claim_seq"] == 500 else None)(
            g.slot_fields(50)),
        what="500 claims in Grid slot 50")
    assert fields["magic"] == 0x3247524C
    assert fields["node_id"] == 2
    assert fields["max_util_permille"] == 500, fields
    assert fields["topic_count"] >= 1
    assert fields["heartbeat_epoch_ms"] > 0
    print("[PASS] T5.1.2 block 50: LRG2 node=2 total=500 util=500")


if __name__ == "__main__":
    try:
        test_owner_block_telemetry()
    finally:
        g.down()
