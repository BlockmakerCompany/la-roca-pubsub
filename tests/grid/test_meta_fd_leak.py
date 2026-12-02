#!/usr/bin/env python3
"""T1.1.2 - 10,000 /meta requests must not leak file descriptors."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

REQUESTS = 10000


def main():
    g.cleanup()
    g.build()
    g.network()
    # A low FD ceiling makes any leak fail long before the test ends.
    g.start("lr-fdleak", env={"ROCK_NODE_ID": "1"}, ulimit="nofile=256:256")
    port = g.wait_tcp("lr-fdleak")

    for i in range(REQUESTS):
        status, _, body = g.get("/meta", port)
        if not status.startswith(b"HTTP/1.1 200"):
            raise AssertionError(f"request {i} failed: {status}")
    print(f"[PASS] {REQUESTS} sequential /meta requests completed")

    pid = g.sh(["docker", "inspect", "-f", "{{.State.Pid}}", "lr-fdleak"]).stdout.strip()
    fd_dir = f"/proc/{pid}/fd"
    try:
        count = len(os.listdir(fd_dir))
        assert count < 64, f"suspicious FD count: {count}"
        print(f"[PASS] /proc/{pid}/fd remained flat ({count} descriptors)")
    except PermissionError:
        print("[INFO] /proc FD inspection not permitted; ulimit ceiling was the leak guard")
    except FileNotFoundError:
        print("[INFO] container PID namespace not visible from host; ulimit ceiling was the leak guard")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.1.2")
