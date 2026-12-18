#!/usr/bin/env python3
"""T1.9.2 - The 307 Location is built from the live owner, not ROCK_REDIRECT_IP."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.97.0/24"
IP1 = "172.31.97.101"
IP2 = "172.31.97.102"
BOGUS = "127.0.0.1"


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    # A deliberately wrong static fallback: the dynamic lookup must win.
    g.start("lr-rdyn1", env={
        "ROCK_NODE_ID": "1", "ROCK_PEERS": IP2,
        "ROCK_REDIRECT_IP": BOGUS, "ROCK_REDIRECT_PORT": "9999",
    }, ip=IP1)
    g.start("lr-rdyn2", env={"ROCK_NODE_ID": "2", "ROCK_PEERS": IP1}, ip=IP2)
    port1 = g.wait_tcp("lr-rdyn1")
    g.wait_tcp("lr-rdyn2")

    # The redirect owner lookup depends on gossip having captured node 2's IP
    # and partition mask. Waiting for /meta removes the startup race.
    g.wait_meta(
        "lr-rdyn1",
        lambda doc: any(n.get("ip") == IP2 and n.get("part", 0)
                        for n in doc["nodes"]),
        timeout=10,
        label="node 2 address + partitions visible on node 1",
    )

    raw = (
        b"POST /pub/orders HTTP/1.1\r\nHost: t\r\n"
        b"X-Roca-Key: ForeignAccount123\r\n"
        b"Content-Length: 4\r\nConnection: close\r\n\r\nabcd"
    )
    status, headers, _ = g.http_request(port1, raw)
    assert status == b"HTTP/1.1 307 Temporary Redirect", status
    loc = headers[b"location"].decode()
    assert f"http://{IP2}:8080/pub/orders" in loc, loc
    assert BOGUS not in loc, f"fell back to the static target: {loc}"
    print(f"[PASS] Location points at the live owner: {loc}")

    # The redirect target must be reachable on the advertised data plane.
    import socket
    host = IP2
    with socket.create_connection((host, 8080), timeout=3):
        pass
    print("[PASS] the advertised owner serves the data plane on :8080")

    # NOTE: naive curl -L would ping-pong between nodes owning disjoint
    # partitions ('F' is a simulated miss marker, not a real hash). Smart
    # Clients solve this with the /meta routing table (Story 1.1/1.5); the
    # transparent-follow path is covered by T1.2.2 against the fallback.


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.9.2")
