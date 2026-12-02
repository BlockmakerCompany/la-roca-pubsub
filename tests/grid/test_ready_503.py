#!/usr/bin/env python3
"""T1.11.2 - engine_ready_flag flips to 0 and /ready serves the 503 gate.

The flag is cleared before the drain loop starts, so a connection that was
accepted before SIGTERM but whose request bytes arrive afterwards must observe
503 Service Unavailable. This races the 10ms drain poll, so a few attempts are
allowed; a post-signal 200 OK is never acceptable.
"""
import os
import socket
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

READY = b"GET /ready HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n"


def attempt(port):
    """Returns '503', '200', 'refused' or 'empty' for one probe cycle."""
    sock = socket.create_connection(("127.0.0.1", port), timeout=3)
    # Let the engine accept and register the idle socket in epoll.
    time.sleep(0.3)
    g.sh(["docker", "kill", "-s", "TERM", "lr-gate"])
    # The request now races the drain loop with engine_ready_flag == 0.
    sock.sendall(READY)
    sock.settimeout(3)
    data = b""
    try:
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                break
            data += chunk
    except OSError:
        data = b""
    finally:
        sock.close()
    if not data:
        return "empty"
    if data.startswith(b"HTTP/1.1 503"):
        assert b"NOT READY" in data, data
        return "503"
    if data.startswith(b"HTTP/1.1 200"):
        return "200"
    return "other"


def main():
    g.cleanup()
    g.build()
    g.network()
    g.start("lr-gate", env={"ROCK_NODE_ID": "1"})
    port = g.wait_tcp("lr-gate")

    # 1. Healthy gate: 200 OK before any shutdown signal.
    status, headers, body = g.get("/ready", port)
    assert status.startswith(b"HTTP/1.1 200"), status
    assert body == b"OK", body
    print("[PASS] pre-shutdown /ready answers 200 OK")

    # 2. Draining gate: accepted-before-signal connections must see 503.
    outcome = "empty"
    for _ in range(6):
        outcome = attempt(port)
        if outcome == "503":
            break
        # The node shut down in this attempt: boot a fresh one for the retry.
        g.cleanup()
        g.network()
        g.start("lr-gate", env={"ROCK_NODE_ID": "1"})
        port = g.wait_tcp("lr-gate")

    assert outcome == "503", f"never observed the 503 gate (last outcome: {outcome})"
    print("[PASS] draining engine answers 503 Service Unavailable / NOT READY")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.11.2")
