#!/usr/bin/env python3
"""T1.6.2 - The engine emits a well-formed DNS A query on the wire."""
import os
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g

SUBNET = "172.31.91.0/24"
MOCK_IP = "172.31.91.53"
NODE_IP = "172.31.91.101"
DNS_NAME = "la-roca-headless.default.svc.cluster.local"


def start_mock():
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "dnsmock.py")
    g.sh([
        "docker", "run", "-d", "--rm", "--label", g.LABEL, "--network", g.NET,
        "--name", "lr-dnsmock2", "--ip", MOCK_IP, "-v", f"{script}:/dnsmock.py:ro",
        "-e", f"DNS_ANSWERS={MOCK_IP}", "-e", "MOCK_MODE=answer",
        "python:3-alpine", "python", "/dnsmock.py",
    ])
    time.sleep(0.5)


def main():
    g.cleanup()
    g.build()
    g.network(SUBNET)
    start_mock()

    g.start("lr-wire", env={
        "ROCK_NODE_ID": "1", "ROCK_DNS_NAME": DNS_NAME,
        "ROCK_DNS_SERVER": MOCK_IP,
    }, ip=NODE_IP)
    g.wait_tcp("lr-wire")
    time.sleep(0.5)

    import subprocess
    import tempfile
    fd, path = tempfile.mkstemp(prefix="query-", suffix=".bin")
    os.close(fd)
    try:
        subprocess.run(
            ["docker", "cp", "lr-dnsmock2:/tmp/last_query.bin", path], check=True
        )
        query = open(path, "rb").read()
    finally:
        os.unlink(path)

    assert len(query) > 12, "no query captured"
    tid, flags, qd, an, ns, ar = struct.unpack_from(">HHHHHH", query, 0)
    assert flags & 0x0100, f"RD bit not set: {flags:#06x}"
    assert qd == 1, f"QDCOUNT must be 1: {qd}"
    assert an == 0 and ns == 0 and ar == 0, (an, ns, ar)

    # QNAME: length-prefixed labels spelling DNS_NAME, then root label.
    labels = []
    off = 12
    while True:
        length = query[off]
        if length == 0:
            off += 1
            break
        assert length & 0xC0 == 0, "labels must not be compressed in a query"
        labels.append(query[off + 1:off + 1 + length].decode())
        off += 1 + length
    assert ".".join(labels) == DNS_NAME, labels

    # QTYPE=A (1), QCLASS=IN (1), big-endian.
    qtype, qclass = struct.unpack_from(">HH", query, off)
    assert qtype == 1 and qclass == 1, (qtype, qclass)
    print("[PASS] captured query: RD=1, QDCOUNT=1, labels + A/IN encoded")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.6.2")
