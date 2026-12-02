#!/usr/bin/env python3
"""T1.5.1 - GET /meta reflects the live two-node topology byte for byte."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.77.0/24"
IP1, IP2 = "172.31.77.31", "172.31.77.32"


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)

    g.start("lr-dyn1", env={"ROCK_NODE_ID": "1", "ROCK_PEERS": IP2}, ip=IP1)
    g.start("lr-dyn2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": IP1}, ip=IP2)
    g.wait_tcp("lr-dyn1")
    g.wait_tcp("lr-dyn2")
    g.wait_leader("lr-dyn1", 2, timeout=8.0)

    def converged(doc):
        parts = {n["id"]: n["part"] for n in doc["nodes"]}
        return doc["cluster_size"] == 2 and parts == {1: 5, 2: 2}

    doc = g.wait_meta("lr-dyn1", converged, timeout=5.0, label="two-node partition map")
    print("[PASS] Node 1 reports both live nodes:", doc["nodes"])
    print("[PASS] Deterministic split: Node 1 => 5, Node 2 => 2")

    raw_headers, body = g.meta(g.port_of("lr-dyn1"))
    length = int(raw_headers[b"content-length"])
    assert length == len(body), (length, len(body))
    assert doc["leader"] == 2, doc
    print(f"[PASS] Content-Length {length} matches the {len(body)}-byte JSON body")

    g.wait_meta(
        "lr-dyn2",
        lambda d: d["cluster_size"] == 2 and {n["id"] for n in d["nodes"]} == {1, 2},
        timeout=5.0,
        label="Node 2 sees the same cluster",
    )
    print("[PASS] Both nodes expose a consistent topology")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.5.1")
