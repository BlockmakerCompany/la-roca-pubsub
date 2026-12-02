#!/usr/bin/env python3
"""T1.7.3 - A pod name without a trailing ordinal falls back to the default."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

DEFAULT_NODE_ID = 1


def main():
    g.cleanup()
    g.build()
    g.network()
    g.start("lr-identity-bad", env={"ROCK_POD_NAME": "no-ordinal-here"})
    port = g.wait_tcp("lr-identity-bad")

    doc = g.json_meta(port)
    node_ids = [node["id"] for node in doc.get("nodes", [])]
    assert DEFAULT_NODE_ID in node_ids, f"default identity missing: {doc}"
    print("[PASS] engine fell back to the default node_id=1 without crashing")

    logs = g.sh(["docker", "logs", "lr-identity-bad"], check=False).stdout
    assert "node_identity" in logs, "warning about the invalid suffix missing"
    print("[PASS] warning logged for the nameless ordinal")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.7.3")
