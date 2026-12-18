#!/usr/bin/env python3
"""T5.3.2 - Stale-epoch eviction after a hard crash and immediate re-admission."""

import time

import gridlib as g


def test_hard_crash_stale_eviction():
    g.new_workdir()
    g.extra_env(ROCK_GRID_STALE_MS=500)
    g.up("node0", "node1", "node2")
    for service in ("node0", "node1", "node2"):
        g.wait_live(service)
    g.wait_for(lambda: g.node_entry(g.meta("node0"), 2) is not None,
               timeout=5, what="node 2 discovered")

    g.kill("node2", "KILL")
    started = time.time()
    g.wait_for(lambda: g.node_entry(g.meta("node0"), 2) is None,
               timeout=2.0, interval=0.02, what="node 2 eviction")
    evicted_ms = (time.time() - started) * 1000
    assert evicted_ms < 950, "eviction took %.0f ms (Raft timeout would be 1000)" % evicted_ms

    g.up("node2")
    g.wait_live("node2")
    g.wait_for(lambda: g.node_entry(g.meta("node0"), 2) is not None,
               timeout=3.0, what="node 2 re-admission")
    print("[PASS] T5.3.2 node 2 evicted in %.0f ms and re-admitted" % evicted_ms)


if __name__ == "__main__":
    try:
        test_hard_crash_stale_eviction()
    finally:
        g.down()
