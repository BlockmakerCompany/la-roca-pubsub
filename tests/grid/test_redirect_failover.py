#!/usr/bin/env python3
"""T1.9.3 - After failover the 307 Location follows the new partition owner."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.98.0/24"
IP1 = "172.31.98.101"
IP2 = "172.31.98.102"
IP3 = "172.31.98.103"
BOGUS = "127.0.0.1"


def foreign_request(port):
    raw = (
        b"POST /pub/orders HTTP/1.1\r\nHost: t\r\n"
        b"X-Roca-Key: ForeignAccount123\r\n"
        b"Content-Length: 4\r\nConnection: close\r\n\r\nabcd"
    )
    status, headers, _ = g.http_request(port, raw)
    assert status == b"HTTP/1.1 307 Temporary Redirect", status
    return headers[b"location"].decode()


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    g.start("lr-fail1", env={
        "ROCK_NODE_ID": "1", "ROCK_PEERS": f"{IP2},{IP3}",
        "ROCK_REDIRECT_IP": BOGUS, "ROCK_REDIRECT_PORT": "9999",
    }, ip=IP1)
    g.start("lr-fail2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": f"{IP1},{IP3}"}, ip=IP2)
    g.start("lr-fail3", env={"ROCK_NODE_ID": "3", "ROCK_PEERS": f"{IP1},{IP2}"}, ip=IP3)
    port1 = g.wait_tcp("lr-fail1")
    g.wait_tcp("lr-fail2")
    g.wait_tcp("lr-fail3")

    # Pre-failover: the lowest foreign owner is Node 2.
    loc = foreign_request(port1)
    assert f"http://{IP2}:8080/" in loc, loc
    print(f"[PASS] pre-failover Location targets the owner: {loc}")

    # The leader must have SEEN the victim before it can evict it: wait for
    # a fully-synced three-node view on the leader (deterministic kill).
    g.wait_meta("lr-fail3",
                lambda doc: {1, 2, 3} == {n["id"] for n in doc["nodes"]}
                and doc["leader"] == 3,
                timeout=15, label="leader syncing the 3-node view")

    # Kill the owner: the cluster rebalances and the survivor takes foreign bits.
    g.stop("lr-fail2")
    g.wait_meta("lr-fail1", lambda doc: 2 not in {n["id"] for n in doc["nodes"]},
                timeout=15, label="node 2 eviction")
    time.sleep(1.5)                     # give topology_redistribute a tick

    def location_points_new_owner():
        try:
            return foreign_request(port1)
        except (OSError, AssertionError):
            return None

    deadline = time.time() + 15
    loc = None
    while time.time() < deadline:
        loc = location_points_new_owner()
        if loc and f"http://{IP3}:8080/" in loc:
            break
        time.sleep(0.5)
    assert loc and f"http://{IP3}:8080/" in loc, \
        f"redirect did not follow failover: {loc}"
    print(f"[PASS] post-failover Location follows the new owner: {loc}")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.9.3")
