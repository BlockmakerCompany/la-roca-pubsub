#!/usr/bin/env python3
"""T1.4.2 - Deterministic election: highest NodeID leads, survivor takes over."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.77.0/24"
IP1, IP2 = "172.31.77.11", "172.31.77.12"


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)

    g.start("lr-elect1", env={"ROCK_NODE_ID": "1", "ROCK_PEERS": IP2}, ip=IP1)
    g.start("lr-elect2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": IP1}, ip=IP2)
    g.wait_tcp("lr-elect1")
    g.wait_tcp("lr-elect2")

    g.wait_leader("lr-elect1", 2, timeout=8.0)
    g.wait_leader("lr-elect2", 2, timeout=8.0)
    print("[PASS] Node 2 (highest ID) became the Topology Leader")

    g.stop("lr-elect2")
    started = time.time()
    g.wait_leader("lr-elect1", 1, timeout=4.0)
    elapsed = time.time() - started
    print(f"[PASS] Node 1 elected itself {elapsed * 1000:.0f}ms after Node 2 died")

    g.wait_meta(
        "lr-elect1",
        lambda doc: doc["cluster_size"] == 1
        and [n for n in doc["nodes"] if n["id"] == 1 and n["part"] == 7],
        timeout=4.0,
        label="Node 1 sole owner of all partitions",
    )
    print("[PASS] Node 1 owns all 3 partitions after failover")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.4.2")
