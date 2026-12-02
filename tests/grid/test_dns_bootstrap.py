#!/usr/bin/env python3
"""T1.6.1 - Bootstrap: ROCK_DNS_NAME hydrates peer_addrs without ROCK_PEERS."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.90.0/24"
IP1 = "172.31.90.101"
IP2 = "172.31.90.102"
MOCK_IP = "172.31.90.53"
DNS_NAME = "la-roca-headless.test"


def start_mock():
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dnsmock.py")
    g.sh([
        "docker", "run", "-d", "--rm", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-dnsmock", "--ip", MOCK_IP, "-v", f"{script}:/dnsmock.py:ro",
        "-e", f"DNS_ANSWERS={IP1},{IP2}", "-e", "MOCK_MODE=answer",
        "python:3-alpine", "python", "/dnsmock.py",
    ])
    time.sleep(0.5)


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    start_mock()

    # Two nodes with NO ROCK_PEERS: identity comes from DNS discovery only.
    g.start("lr-dns1", env={
        "ROCK_NODE_ID": "1", "ROCK_DNS_NAME": DNS_NAME,
        "ROCK_DNS_SERVER": MOCK_IP,
    }, ip=IP1)
    g.start("lr-dns2", env={
        "ROCK_NODE_ID": "2", "ROCK_DNS_NAME": DNS_NAME,
        "ROCK_DNS_SERVER": MOCK_IP,
    }, ip=IP2)
    port1 = g.wait_tcp("lr-dns1")
    g.wait_tcp("lr-dns2")

    # Peer hydration must be observable through cross-node gossip: node 1
    # learned node 2's address from the A records and gossiped to it.
    g.wait_leader("lr-dns1", 2)
    print("[PASS] node 1 gossiped to the DNS-discovered peer and elected node 2")

    doc = g.json_meta(port1)
    ids = {node["id"] for node in doc.get("nodes", [])}
    assert ids == {1, 2}, f"unexpected topology: {doc}"
    print("[PASS] discovered peers form a live two-node topology")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.6.1")
