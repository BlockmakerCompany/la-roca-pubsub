#!/usr/bin/env python3
"""T1.9.1 - gossip RX captures every peer's IP into the address registry."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.96.0/24"
IP1 = "172.31.96.101"
IP2 = "172.31.96.102"


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    g.start("lr-reg1", env={"ROCK_NODE_ID": "1", "ROCK_PEERS": IP2}, ip=IP1)
    g.start("lr-reg2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": IP1}, ip=IP2)
    port1 = g.wait_tcp("lr-reg1")
    g.wait_tcp("lr-reg2")

    def peer_ip(doc):
        # Each node captures the OTHER node's beacon; its own row stays
        # empty (a node never gossips to itself with ROCK_PEERS).
        ips = {node.get("ip") for node in doc.get("nodes", [])}
        return IP1 in ips or IP2 in ips

    g.wait_meta("lr-reg1", lambda d: IP2 in {n.get("ip") for n in d["nodes"]},
                timeout=6, label="node 2 IP captured on node 1")
    g.wait_meta("lr-reg2", lambda d: IP1 in {n.get("ip") for n in d["nodes"]},
                timeout=6, label="node 1 IP captured on node 2")
    print("[PASS] /meta exposes each live node's captured IP on both nodes")

    # The capture must be stable, not a one-off race.
    time.sleep(1)
    doc = g.json_meta(port1)
    assert IP2 in {n.get("ip") for n in doc["nodes"]}, doc
    print("[PASS] captured addresses survive further gossip cycles")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.9.1")
