#!/usr/bin/env python3
"""T5.1.1 - Slab partitioning: HTTP ceiling, ingress isolation, node guard."""

import os
import time

import gridlib as g


def test_slab_partition_guard():
    g.new_workdir()
    g.extra_env(ROCK_CONCRETE_INGRESS_TOPIC="state_feed")
    g.up("node2")
    g.wait_live("node2")

    status = g.request("node2", "POST", "/pub/app", {"X-Concrete-Block": "47"},
                    b"app")[0]
    assert status == 200, "X-Concrete-Block: 47 answered %s" % status
    for bad in (48, 63, 0, 64):
        status = g.request("node2", "POST", "/pub/app",
                        {"X-Concrete-Block": str(bad)}, b"x")[0]
        assert status == 400, "X-Concrete-Block: %d answered %s" % (bad, status)

    # Node 2 owns block 50; external mutations of Grid blocks must never be
    # streamed into the ingress topic.
    g.wait_for(lambda: g.slot_fields(50)["magic"] == 0x3247524C,
               what="node 2 Grid slot")
    g.write_slot(50, b"REMOTE-GRID-STATE")
    time.sleep(0.3)
    log = os.path.join(g.WORK["env"]["NODE2_TOPICS"], "state_feed.log")
    assert g.claim_seq(log) == 0, "Grid block leaked into ingress (claim %d)" % g.claim_seq(log)

    assert g.bad_node_exit_code(16) != 0, "ROCK_NODE_ID=16 booted successfully"
    print("[PASS] T5.1.1 app ceiling 47, Grid blocks isolated, node 16 rejected")


if __name__ == "__main__":
    try:
        test_slab_partition_guard()
    finally:
        g.down()
