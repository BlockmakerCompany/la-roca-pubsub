#!/usr/bin/env python3
"""T1.8.3 - Heartbeat TX never emits a torn sockaddr_in during reconciles."""
import os
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.94.0/24"
MOCK_IP = "172.31.94.53"
IP1 = "172.31.94.101"
IP2 = "172.31.94.102"
IP3 = "172.31.94.103"


def main():
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dnsmock.py")
    g.cleanup()
    g.build()
    g.network(SUBNET)
    g.sh([
        "docker", "run", "-d", "--rm", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-dnsmock5", "--ip", MOCK_IP, "-v", f"{script}:/dnsmock.py:ro",
        "-e", "MOCK_MODE=answer", "-e", "DNS_ANSWERS_FILE=/tmp/answers.txt",
        "python:3-alpine", "python", "/dnsmock.py",
    ])
    g.sh(["docker", "exec", "lr-dnsmock5", "sh", "-c",
          f"printf '{IP2}' > /tmp/answers.txt"], check=True)

    # Engine under strace: every sendto must be a complete AF_INET sockaddr.
    g.sh(["docker", "build", "-q", "-f", "tests/grid/Dockerfile.strace",
          "-t", "la-roca-pubsub:1.5.0-strace", "."])
    g.sh([
        "docker", "run", "-d", "--rm", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-tear", "--ip", IP1,
        "-p", "127.0.0.1:0:8080", "-p", "127.0.0.1:0:8081/udp",
        "-e", "ROCK_NODE_ID=1", "-e", "ROCK_DNS_NAME=la-roca-headless.test",
        "-e", f"ROCK_DNS_SERVER={MOCK_IP}",
        "la-roca-pubsub:1.5.0-strace", "sh", "-c",
        "strace -f -e trace=sendto -o /tmp/tear.txt /app/micro-pubsub",
    ])
    port = g.wait_tcp("lr-tear")

    # Sustained heartbeats while the answer set flips every ~300ms.
    sets = [f"{IP2}", f"{IP2},{IP3}", f"{IP3}", f"{IP2}", f"{IP2},{IP3}"]
    for answers in sets * 3:
        g.sh(["docker", "exec", "lr-dnsmock5", "sh", "-c",
              f"printf '{answers}' > /tmp/answers.txt"], check=True)
        time.sleep(0.3)

    time.sleep(1.0)
    status, _, _ = g.get("/live", port)
    assert status.startswith(b"HTTP/1.1 200"), status

    fd, trace = tempfile.mkstemp(prefix="tear-", suffix=".txt")
    os.close(fd)
    try:
        subprocess.run(["docker", "cp", "lr-tear:/tmp/tear.txt", trace], check=True)
        bad = 0
        total = 0
        with open(trace) as handle:
            for line in handle:
                if "sendto(" not in line or "htons(53)" in line:
                    continue
                total += 1
                ok = "sa_family=AF_INET" in line and "sin_port=htons(8081)" in line
                if not ok:
                    bad += 1
        assert total > 10, f"no heartbeat sendto traced ({total})"
        assert bad == 0, f"{bad}/{total} malformed sendto sockaddr_in entries"
        print(f"[PASS] {total} sendto calls, all complete AF_INET:8081 frames")
    finally:
        os.unlink(trace)


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.8.3")
