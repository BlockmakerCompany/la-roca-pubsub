#!/usr/bin/env python3
"""T4.2.1 - 4-worker SO_REUSEPORT saturation & contiguous sequence integrity.

Four single-threaded workers share TCP :8080 via SO_REUSEPORT while Worker 0
alone owns UDP :8081. 80,000 publishes across 64 concurrent connections must
land on a contiguous 0..79999 sequence with valid CRC32C in every slot, all
workers must accumulate CPU time, and /meta must agree across workers.
"""

import json
import os
import struct
import sys
import tempfile
import threading
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import scalinglib as lib  # noqa: E402

TOPIC = "events"
TOTAL = int(os.environ.get("REUSEPORT_TOTAL", "80000"))
THREADS = 64
WORKERS = 4
PER_THREAD = TOTAL // THREADS

CRC32C_POLY = 0x82F63B78


def _crc_table():
    table = []
    for i in range(256):
        crc = i
        for _ in range(8):
            crc = (crc >> 1) ^ (CRC32C_POLY if crc & 1 else 0)
        table.append(crc)
    return table


CRC_TABLE = _crc_table()


def crc32c(data):
    crc = 0xFFFFFFFF
    for byte in data:
        crc = (crc >> 8) ^ CRC_TABLE[(crc ^ byte) & 0xFF]
    return (~crc) & 0xFFFFFFFF


def blast(port, tid, errors):
    for i in range(PER_THREAD):
        try:
            status = lib.publish_raw(port, TOPIC, f"W{tid}-{i:08d}".encode())
            if status != 200:
                raise RuntimeError(f"status {status}")
        except Exception as exc:  # noqa: BLE001 - surfaced by the main thread
            errors.append(f"thread {tid}: {exc!r}")
            return


PROC_SCAN = r'''
for p in /proc/[0-9]*; do
    [ -r "$p/comm" ] || continue
    [ "$(cat $p/comm 2>/dev/null)" = "micro-pubsub" ] || continue
    W=$(tr "\0" "\n" < $p/environ 2>/dev/null | sed -n "s/^ROCK_WORKER_ID=//p")
    echo "${p#/proc/} ${W:-0}"
done
'''

STAT_SCAN = r'''
for p in /proc/[0-9]*; do
    [ -r "$p/comm" ] || continue
    [ "$(cat $p/comm 2>/dev/null)" = "micro-pubsub" ] || continue
    cat $p/stat
done
'''

FD_SCAN = r'''
INODE=$1
for p in /proc/[0-9]*; do
    [ -r "$p/comm" ] || continue
    [ "$(cat $p/comm 2>/dev/null)" = "micro-pubsub" ] || continue
    W=$(tr "\0" "\n" < $p/environ 2>/dev/null | sed -n "s/^ROCK_WORKER_ID=//p")
    O=0
    ls -l $p/fd 2>/dev/null | grep -q "socket:\[$INODE\]" && O=1
    echo "${W:-0} $O"
done
'''


def worker_pids():
    out = lib.docker_exec("sh", "-c", PROC_SCAN)
    return {int(line.split()[1]): int(line.split()[0]) for line in out.splitlines()
            if len(line.split()) == 2}


def worker_cpu_ticks():
    """Returns {worker_id: utime + stime} read from /proc/<pid>/stat."""
    ticks = {}
    ids = worker_pids()
    pid_to_wid = {pid: wid for wid, pid in ids.items()}
    for line in lib.docker_exec("sh", "-c", STAT_SCAN).splitlines():
        fields = line.split()
        if len(fields) < 15:
            continue
        pid = int(fields[0])
        if pid in pid_to_wid:
            ticks[pid_to_wid[pid]] = int(fields[13]) + int(fields[14])
    return ticks


def udp_8081_inode():
    entries = []
    for line in lib.docker_exec("cat", "/proc/net/udp").splitlines()[1:]:
        fields = line.split()
        if len(fields) > 9 and fields[1].endswith(":1F91"):  # 0x1F91 = 8081
            entries.append(fields[9])
    assert len(entries) == 1, f"expected exactly one UDP :8081 socket, got {entries}"
    return entries[0]


def udp_owner(inode):
    out = lib.docker_exec("sh", "-c", FD_SCAN, "sh", inode)
    owners = [line.split()[0] for line in out.splitlines()
              if len(line.split()) == 2 and line.split()[1] == "1"]
    return owners


def topology(meta):
    doc = json.loads(meta)
    return (doc["cluster_size"], doc["leader"],
            tuple(sorted((node["id"], node["part"]) for node in doc["nodes"])))


def verify_slots(log_path):
    header = lib.read_header(log_path)
    assert header["claim_seq"] == TOTAL, header["claim_seq"]
    raw = Path(log_path).read_bytes()
    key_size = header["key_size"]
    msg_size = header["msg_size"]
    max_msgs = header["max_msgs"]
    seen = set()
    for seq in range(TOTAL):
        off = 256 + (seq % max_msgs) * msg_size
        slot = raw[off:off + msg_size]
        assert slot[0] == 2, f"seq {seq} status {slot[0]}"
        assert struct.unpack_from("<Q", slot, 1)[0] == seq, f"seq {seq} mismatch"
        length = struct.unpack_from("<I", slot, 65)[0]
        stored = struct.unpack_from("<I", slot, 69)[0]
        covered = slot[1:69] + slot[73:73 + key_size + length]
        assert crc32c(covered) == stored, f"seq {seq} CRC32C mismatch"
        seen.add(slot[73 + key_size:73 + key_size + length])
    expected = {f"W{t}-{i:08d}".encode()
                for t in range(THREADS) for i in range(PER_THREAD)}
    assert seen == expected, (len(seen), len(expected))


def main():
    assert TOTAL % THREADS == 0
    topics = Path(tempfile.mkdtemp(prefix="laroca_scaling_reuseport_"))
    lib.sweep()
    try:
        env = lib.compose_env(
            topics, engine_image=lib.WORKERS_IMAGE,
            ROCK_MAX_MSGS=100000, ROCK_WORKERS=WORKERS,
            ENGINE_CMD="/app/run_workers.sh")
        lib.up_detached(env)
        port = lib.port()
        lib.wait_ready(port)

        errors = []
        threads = [threading.Thread(target=blast, args=(port, tid, errors))
                   for tid in range(THREADS)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        assert not errors, errors[:5]

        ticks = worker_cpu_ticks()
        assert sorted(ticks) == list(range(WORKERS)), ticks
        assert all(value > 0 for value in ticks.values()), ticks

        verify_slots(topics / f"{TOPIC}.log")

        owners = udp_owner(udp_8081_inode())
        assert owners == ["0"], f"UDP :8081 owners must be [0], got {owners}"

        metas = [topology(lib.request(port, "GET", "/meta")[2]) for _ in range(8)]
        assert all(meta == metas[0] for meta in metas), metas
        assert metas[0][0] >= 1
        lib.down()
    finally:
        lib.sweep()

    print(f"[PASS] T4.2.1 {WORKERS} workers, {TOTAL} contiguous messages, "
          "single UDP :8081 owner")
    return 0


if __name__ == "__main__":
    sys.exit(main())
