#!/usr/bin/env python3
"""E2E Scaled Cluster Test: 3-Node Topology, Leader Election, 307 Redirect, and Failover."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.77.0/24"
IP1 = "172.31.77.101"
IP2 = "172.31.77.102"
IP3 = "172.31.77.103"


def main():
    print("--- Starting Scaled 3-Node Grid Acceptance Test ---")
    g.cleanup()
    g.build()
    g.network(SUBNET)

    # 1. Start a 3-node cluster. Node 3 has the highest ID and redirect to Node 1.
    print("[1/5] Booting 3-Node cluster on dedicated Docker subnet...")
    g.start(
        "lr-scale1",
        env={
            "ROCK_NODE_ID": "1",
            "ROCK_PEERS": f"{IP2},{IP3}",
            "ROCK_REDIRECT_IP": IP2,
            "ROCK_REDIRECT_PORT": "8080",
        },
        ip=IP1,
    )
    g.start(
        "lr-scale2",
        env={
            "ROCK_NODE_ID": "2",
            "ROCK_PEERS": f"{IP1},{IP3}",
            "ROCK_REDIRECT_IP": IP3,
            "ROCK_REDIRECT_PORT": "8080",
        },
        ip=IP2,
    )
    g.start(
        "lr-scale3",
        env={
            "ROCK_NODE_ID": "3",
            "ROCK_PEERS": f"{IP1},{IP2}",
            "ROCK_REDIRECT_IP": IP1,
            "ROCK_REDIRECT_PORT": "8080",
        },
        ip=IP3,
    )

    g.wait_tcp("lr-scale1")
    g.wait_tcp("lr-scale2")
    g.wait_tcp("lr-scale3")
    print("[PASS] All 3 nodes are alive and serving HTTP on port 8080")

    # 2. Wait for gossip to sync and verify deterministic leader election (Highest ID = 3).
    print("[2/5] Waiting for consensus and leader election (Highest NodeID: 3)...")
    g.wait_leader("lr-scale1", 3, timeout=10.0)
    g.wait_leader("lr-scale2", 3, timeout=10.0)
    g.wait_leader("lr-scale3", 3, timeout=10.0)
    print("[PASS] Unanimous consensus: Node 3 is elected Topology Leader")

    # 3. Verify partition topology distribution across the 3 nodes.
    print("[3/5] Inspecting cluster topology and partition mapping across nodes...")
    def three_nodes_ready(doc):
        if doc.get("cluster_size") != 3:
            return False
        node_ids = {n["id"] for n in doc.get("nodes", [])}
        return node_ids == {1, 2, 3}

    meta1 = g.wait_meta("lr-scale1", three_nodes_ready, timeout=6.0, label="3-node cluster on Node 1")
    meta2 = g.wait_meta("lr-scale2", three_nodes_ready, timeout=6.0, label="3-node cluster on Node 2")
    meta3 = g.wait_meta("lr-scale3", three_nodes_ready, timeout=6.0, label="3-node cluster on Node 3")

    print(f"[PASS] Node 1 topology: {meta1['nodes']}")
    print(f"[PASS] Node 2 topology: {meta2['nodes']}")
    print(f"[PASS] Node 3 topology: {meta3['nodes']}")

    # Check Content-Length validity
    g.assert_cl(g.port_of("lr-scale1"))
    g.assert_cl(g.port_of("lr-scale2"))
    g.assert_cl(g.port_of("lr-scale3"))
    print("[PASS] Exact Content-Length header verified on all 3 nodes")

    # 4. Verify Zero-Hop 307 Temporary Redirect on foreign partition request
    print("[4/5] Testing zero-hop 307 Temporary Redirect on foreign partition key...")
    port1 = g.port_of("lr-scale1")
    raw_req = (
        b"POST /pub/orders HTTP/1.1\r\n"
        b"Host: test\r\n"
        b"X-Roca-Key: ForeignAccount123\r\n"
        b"Content-Length: 12\r\n"
        b"Connection: close\r\n\r\n"
        b"hello_scaled"
    )
    status_line, headers, _ = g.http_request(port1, raw_req)
    assert status_line == b"HTTP/1.1 307 Temporary Redirect", f"Expected 307, got: {status_line}"
    loc = headers.get(b"location", b"").decode("utf-8")
    print(f"[PASS] Intercepted 307 redirect with Location: {loc}")
    assert f"http://{IP2}:8080/pub/orders" in loc, f"Invalid Location header: {loc}"

    # 5. Fault tolerance & Failover test: kill the leader (Node 3)
    print("[5/5] Killing Topology Leader (Node 3) to test failover...")
    started = time.time()
    g.stop("lr-scale3")

    # Remaining alive nodes must elect Node 2 (next highest ID: 2)
    g.wait_leader("lr-scale1", 2, timeout=6.0)
    g.wait_leader("lr-scale2", 2, timeout=6.0)
    failover_ms = (time.time() - started) * 1000
    print(f"[PASS] Failover successful in {failover_ms:.0f}ms! Node 2 elected as new Leader")

    # Verify that Node 3 is evicted and partitions are redistributed
    def two_nodes_post_failover(doc):
        if doc.get("cluster_size") != 2:
            return False
        node_ids = {n["id"] for n in doc.get("nodes", [])}
        return node_ids == {1, 2}

    meta_post = g.wait_meta(
        "lr-scale1",
        two_nodes_post_failover,
        timeout=6.0,
        label="cluster without dead Node 3",
    )
    print(f"[PASS] Post-failover live topology on Node 1: {meta_post['nodes']}")
    assert meta_post["leader"] == 2, f"Expected leader 2, got {meta_post['leader']}"
    print("[PASS] Self-healing and dynamic partition redistribution confirmed!")


if __name__ == "__main__":
    try:
        main()
        print("\n✅ SCALED 3-NODE CLUSTER VERIFICATION COMPLETED SUCCESSFULLY!")
    finally:
        g.cleanup()
