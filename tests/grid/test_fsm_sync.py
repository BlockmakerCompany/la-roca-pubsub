#!/usr/bin/env python3
"""T1.4.3 - A follower accepts an authoritative leader packet in O(1)."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.77.0/24"
IP1, IP2 = "172.31.77.21", "172.31.77.22"
ALIVE, LEADER, AUTHORITATIVE = 1, 2, 4


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)

    g.start("lr-sync1", env={"ROCK_NODE_ID": "1", "ROCK_PEERS": IP2}, ip=IP1)
    g.start("lr-sync2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": IP1}, ip=IP2)
    g.wait_tcp("lr-sync1")
    g.wait_tcp("lr-sync2")
    g.wait_leader("lr-sync1", 2, timeout=8.0)
    print("[PASS] Node 1 is following Node 2")

    forged = g.heartbeat(3, 9999, ALIVE | LEADER | AUTHORITATIVE, 1)
    g.send_udp(g.udp_of("lr-sync1"), forged)
    time.sleep(0.2)

    raw = g.cluster_idx("lr-sync1")
    assert raw[3 * 16:4 * 16] == forged, raw[3 * 16:4 * 16].hex()
    print("[PASS] Authoritative slot committed at NodeID 3 * 16")

    g.wait_meta(
        "lr-sync1",
        lambda doc: [n for n in doc["nodes"] if n["id"] == 3 and n["part"] == 1],
        timeout=3.0,
        label="forged Node 3 partition visible in /meta",
    )
    print("[PASS] /meta reflects the leader-assigned partition 1 -> Node 3")

    # The periodic leader heartbeat must not erase the authoritative claim.
    time.sleep(0.4)
    doc = g.json_meta(g.port_of("lr-sync1"))
    assert [n for n in doc["nodes"] if n["id"] == 3 and n["part"] == 1], doc
    print("[PASS] Assignment survived subsequent leader heartbeats")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.4.3")
