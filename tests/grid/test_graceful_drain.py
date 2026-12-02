#!/usr/bin/env python3
"""T1.10.3 - In-flight /pub completes during SIGTERM; new connections refused."""
import os
import socket
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

REQUEST = (
    b"POST /pub/orders HTTP/1.1\r\nHost: t\r\nConnection: close\r\n"
    b"Content-Length: 8\r\n\r\ndrainmsg"
)


def topic_has_message(name):
    fd, path = tempfile.mkstemp(prefix="orders-", suffix=".log")
    os.close(fd)
    try:
        g.sh(["docker", "cp", f"{name}:/app/topics/orders.log", path])
        with open(path, "rb") as handle:
            return b"drainmsg" in handle.read()
    except subprocess.CalledProcessError:
        return False
    finally:
        os.unlink(path)


def main():
    g.cleanup()
    g.build()
    g.network()
    # No --rm: the msync flush only happens at process exit, so the topic
    # file must remain inspectable through `docker cp` afterwards.
    cmd = [
        "docker", "run", "-d", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-drain", "-p", "127.0.0.1:0:8080",
        "-e", "ROCK_NODE_ID=1", g.IMAGE,
    ]
    g.sh(cmd)
    port = g.wait_tcp("lr-drain")

    # Socket accepted before the signal: the engine already registered it in
    # epoll, so the request is in flight the instant SIGTERM is delivered.
    sock = socket.create_connection(("127.0.0.1", port), timeout=5)
    sock.sendall(REQUEST)
    g.sh(["docker", "kill", "-s", "TERM", "lr-drain"])

    data = b""
    sock.settimeout(5)
    try:
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                break
            data += chunk
    except OSError:
        pass
    finally:
        sock.close()

    assert data.startswith(b"HTTP/1.1 200 OK"), f"in-flight /pub failed: {data[:60]}"
    print("[PASS] in-flight /pub completed with 200 OK during SIGTERM")

    deadline = time.time() + 10
    while time.time() < deadline and not topic_has_message("lr-drain"):
        time.sleep(0.1)
    assert topic_has_message("lr-drain"), "in-flight message was not persisted"
    print("[PASS] in-flight payload persisted to disk")

    # The listener was closed: every new connection must be rejected.
    refused = False
    for _ in range(40):
        try:
            probe = socket.create_connection(("127.0.0.1", port), timeout=1)
            probe.close()
            time.sleep(0.1)
        except (ConnectionRefusedError, OSError):
            refused = True
            break
    assert refused, "listener kept accepting connections after SIGTERM"
    print("[PASS] new connections are rejected (ECONNREFUSED)")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.10.3")
