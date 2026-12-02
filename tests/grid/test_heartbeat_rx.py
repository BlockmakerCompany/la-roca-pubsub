#!/usr/bin/env python3
"""T1.3.2 - A 16-byte UDP heartbeat lands at NodeID * 16 in cluster.idx."""
import os
import socket
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gridlib as g


def main():
    g.cleanup()
    g.build()
    g.network()
    g.start("lr-heartbeat", env={"ROCK_NODE_ID": "1"})
    g.wait_tcp("lr-heartbeat")
    udp = g.udp_of("lr-heartbeat")

    packet = struct.pack("<IIII", 5, 9999, 1, 2)  # NodeID, Epoch, ALIVE, Partitions
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.sendto(packet, ("127.0.0.1", udp))
    sock.close()
    time.sleep(0.25)

    data = g.cluster_idx("lr-heartbeat")
    assert len(data) == 4096, len(data)
    assert data[80:96] == packet, (data[80:96].hex(), packet.hex())
    print("[PASS] heartbeat committed at O(1) offset 80 (NodeID 5 * 16)")


if __name__ == "__main__":
    try:
        main()
    finally:
        g.cleanup()
    print("[PASS] T1.3.2")
