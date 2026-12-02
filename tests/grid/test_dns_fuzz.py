#!/usr/bin/env python3
"""T1.6.3 - Malformed resolver responses never crash or corrupt the engine."""
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.92.0/24"
MOCK_IP = "172.31.92.53"
NODE_IP = "172.31.92.101"


def start_mock():
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dnsmock.py")
    g.sh([
        "docker", "run", "-d", "--rm", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-dnsmock3", "--ip", MOCK_IP, "-v", f"{script}:/dnsmock.py:ro",
        "-e", "MOCK_MODE=fuzz", "python:3-alpine", "python", "/dnsmock.py",
    ])
    time.sleep(0.5)


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    start_mock()

    g.start("lr-fuzz", env={
        "ROCK_NODE_ID": "1", "ROCK_DNS_NAME": "la-roca-headless.test",
        "ROCK_DNS_SERVER": MOCK_IP,
    }, ip=NODE_IP)
    port = g.wait_tcp("lr-fuzz")

    # The engine ate truncation, absurd ANCOUNT, oversized RDLENGTH and
    # garbage without crashing; no bogus peer was hydrated.
    time.sleep(2.0)
    status, _, _ = g.get("/live", port)
    assert status.startswith(b"HTTP/1.1 200"), status
    doc = g.json_meta(port)
    ids = {node["id"] for node in doc.get("nodes", [])}
    assert ids == {1}, f"discovery must not hydrate peers from fuzz: {doc}"
    print("[PASS] engine survived malformed resolver responses")

    state = g.sh(["docker", "inspect", "-f", "{{.State.Running}}", "lr-fuzz"]).stdout.strip()
    assert state == "true", "engine process died under fuzzing"
    print("[PASS] engine process still healthy after the fuzz cycle")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.6.3")
