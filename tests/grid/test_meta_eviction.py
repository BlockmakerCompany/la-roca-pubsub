#!/usr/bin/env python3
"""T1.5.2 - A dead node is evicted from /meta and its partitions reassigned."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.77.0/24"
IP1, IP2 = "172.31.77.41", "172.31.77.42"


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)

    g.start("lr-evict1", env={"ROCK_NODE_ID": "1", "ROCK_PEERS": IP2}, ip=IP1)
    g.start("lr-evict2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": IP1}, ip=IP2)
    g.wait_tcp("lr-evict1")
    g.wait_tcp("lr-evict2")
    g.wait_leader("lr-evict1", 2, timeout=8.0)

    g.wait_meta(
        "lr-evict1",
        lambda doc: doc["cluster_size"] == 2,
        timeout=5.0,
        label="initial two-node topology",
    )
    print("[PASS] Cluster starts with two live nodes")

    g.stop("lr-evict2")

    g.wait_leader("lr-evict1", 1, timeout=5.0)
    doc = g.wait_meta(
        "lr-evict1",
        lambda d: d["cluster_size"] == 1
        and [n for n in d["nodes"] if n["id"] == 1 and n["part"] == 7],
        timeout=5.0,
        label="dead node eviction",
    )
    assert [n for n in doc["nodes"] if n["id"] == 2] == [], doc
    print("[PASS] Node 2 evicted; Node 1 owns all 3 partitions")

    # A second poll proves eviction is stable, not a transient FSM tick.
    doc = g.json_meta(g.port_of("lr-evict1"))
    assert doc["cluster_size"] == 1 and doc["leader"] == 1, doc
    print("[PASS] /meta remains consistent after eviction")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.5.2")
