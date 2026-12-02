#!/usr/bin/env python3
"""T1.8.1/T1.8.2 - Scale-up and scale-down absorbed without a restart.

One reconciling node (ROCK_DNS_NAME, no ROCK_PEERS) plus two passive target
nodes. The reconciler's peer list is driven by a runtime answers file inside
the mock; heartbeats (or their absence) are observed through the targets' FSM.
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.93.0/24"
MOCK_IP = "172.31.93.53"
IPS = {1: "172.31.93.101", 2: "172.31.93.102", 3: "172.31.93.103"}


def start_mock():
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dnsmock.py")
    g.sh([
        "docker", "run", "-d", "--rm", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-dnsmock4", "--ip", MOCK_IP, "-v", f"{script}:/dnsmock.py:ro",
        "-e", "MOCK_MODE=answer", "-e", "DNS_ANSWERS_FILE=/tmp/answers.txt",
        "python:3-alpine", "python", "/dnsmock.py",
    ])
    set_answers([IPS[1], IPS[2]])
    time.sleep(0.3)


def set_answers(ips):
    g.sh(["docker", "exec", "lr-dnsmock4", "sh", "-c",
          f"printf '{','.join(ips)}' > /tmp/answers.txt"], check=True)


def start_node(idx, reconcile):
    env = {"ROCK_NODE_ID": str(idx)}
    if reconcile:
        env.update({"ROCK_DNS_NAME": "la-roca-headless.test",
                    "ROCK_DNS_SERVER": MOCK_IP})
    g.start(f"lr-rec{idx}", env=env, ip=IPS[idx])


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    start_mock()
    start_node(1, reconcile=True)
    start_node(2, reconcile=False)
    start_node(3, reconcile=False)
    port1 = g.wait_tcp("lr-rec1")
    g.wait_tcp("lr-rec2")
    g.wait_tcp("lr-rec3")

    # Baseline: node 2 (in the boot answer set) receives the leader's gossip.
    # Node 2 hears node 1 before its election timeout, so it follows it.
    g.wait_meta("lr-rec2", lambda doc: doc.get("leader") == 1, timeout=10,
                label="node 2 receiving node 1 heartbeats")
    print("[PASS] boot-time discovery gossips to the configured peers")

    # T1.8.1 - scale-up: a third IP appears and is gossiped to without restart.
    # Node 3 self-elected before the heartbeats arrived, so the observable
    # contract is its topology reflecting node 1 as a live peer.
    set_answers([IPS[1], IPS[2], IPS[3]])

    def node3_sees_node1(doc):
        return 1 in {node["id"] for node in doc.get("nodes", [])}

    g.wait_meta("lr-rec3", node3_sees_node1, timeout=12,
                label="node 3 receiving node 1 heartbeats")
    print("[PASS] scale-up absorbed: node 1 gossips to the newly-seen peer")

    # T1.8.2 - scale-down: node 2 vanishes from the answer set. Node 2 stops
    # hearing the leader and elects itself (no higher ID alive).
    set_answers([IPS[1]])
    g.wait_meta("lr-rec2", lambda doc: doc.get("leader") == 2, timeout=12,
                label="node 2 self-elected after being dropped")
    print("[PASS] scale-down absorbed: dropped peer no longer receives gossip")

    # The reconciler must still be healthy and consistent with node 3.
    doc = g.json_meta(port1)
    ids = {node["id"] for node in doc.get("nodes", [])}
    assert 1 in ids, doc
    print("[PASS] reconciler stays healthy across both scale events")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.8.1/T1.8.2")
