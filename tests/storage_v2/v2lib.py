"""Shared Docker Compose harness for Storage Engine v2 integration tests.

Every engine process runs inside Docker under the deterministic compose
project ``laroca-test``; this module only provides short-lived host clients
(HTTP requests, file hashing) and compose orchestration helpers.
"""

import hashlib
import http.client
import os
import struct
import subprocess
import time
import urllib.request
from pathlib import Path

TOPIC_HEADER_SIZE = 256
SLOT_PREAMBLE_SIZE = 73
SLOT_PAYLOAD_LEN_OFF = 65
SLOT_CRC32C_OFF = 69
CRC32C_POLY = 0x82F63B78

ROOT = Path(__file__).resolve().parents[2]
COMPOSE_FILE = ROOT / "tests" / "storage_v2" / "docker-compose.test.yml"
PROJECT = "laroca-test"
CONTAINER = "laroca-storage-v2-engine"
IMAGE = os.environ.get("ENGINE_IMAGE", "la-roca-pubsub:2.0.0-test")
STRACE_IMAGE = os.environ.get("ENGINE_STRACE_IMAGE", "la-roca-pubsub:2.0.0-strace")


def compose_cmd():
    return ["docker", "compose", "-p", PROJECT, "-f", str(COMPOSE_FILE)]


def compose_env(topics_dir, trace_dir=None, **overrides):
    env = os.environ.copy()
    env["ENGINE_IMAGE"] = IMAGE
    env["TOPICS_DIR"] = str(topics_dir)
    env["TRACE_DIR"] = str(trace_dir if trace_dir is not None else topics_dir)
    env["HOST_UID"] = str(os.getuid())
    env["HOST_GID"] = str(os.getgid())
    for key, value in overrides.items():
        env[key] = str(value)
    return env


def sweep():
    """Preventive/terminal cleanup: no containers, networks or volumes leak."""
    subprocess.run(compose_cmd() + ["down", "-v", "--remove-orphans"],
                   capture_output=True, text=True)


def up_detached(env):
    result = subprocess.run(compose_cmd() + ["up", "-d", "engine"],
                            env=env, capture_output=True, text=True)
    if result.returncode != 0:
        raise RuntimeError(f"docker compose up failed:\n{result.stderr}\n{result.stdout}")


def up_and_wait_exit(env, timeout=90):
    """Runs the engine in the foreground and returns its exit code."""
    result = subprocess.run(
        compose_cmd() + ["up", "--abort-on-container-exit",
                         "--exit-code-from", "engine", "engine"],
        env=env, capture_output=True, text=True, timeout=timeout)
    return result.returncode


def compose_logs(env):
    result = subprocess.run(compose_cmd() + ["logs", "--no-color", "engine"],
                            env=env, capture_output=True, text=True)
    return result.stdout + result.stderr


def down():
    subprocess.run(compose_cmd() + ["down", "--remove-orphans"],
                   capture_output=True, text=True)


def port():
    out = subprocess.check_output(compose_cmd() + ["port", "engine", "8080"],
                                  text=True).strip()
    return int(out.rsplit(":", 1)[1])


def wait_live(port_num, timeout=20):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(
                    f"http://127.0.0.1:{port_num}/live", timeout=1) as response:
                if response.status == 200:
                    return
        except Exception:
            pass
        time.sleep(0.1)
    logs = subprocess.run(compose_cmd() + ["logs", "--no-color", "engine"],
                          capture_output=True, text=True)
    raise TimeoutError(f"engine did not become live on port {port_num}\n"
                       f"{logs.stdout}\n{logs.stderr}")


def wait_ready(port_num, timeout=20):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            status, _, _ = request(port_num, "GET", "/ready", timeout=1)
            if status == 200:
                return
        except Exception:
            pass
        time.sleep(0.1)
    raise TimeoutError(f"engine did not become ready on port {port_num}")


def read_header(path):
    data = Path(path).read_bytes()[:64]
    (claim, msg_size, max_msgs, key_size, magic, version,
     map_size, committed, consumer) = struct.unpack("<QQQQIIQQQ", data)
    return {
        "claim_seq": claim, "msg_size": msg_size, "max_msgs": max_msgs,
        "key_size": key_size, "magic": magic, "version": version,
        "map_size": map_size, "committed_tail": committed,
        "consumer_head": consumer,
    }


def slot_offset(seq, header):
    return (TOPIC_HEADER_SIZE
            + (seq % header["max_msgs"]) * header["msg_size"])


def read_slot(path, seq, header):
    offset = slot_offset(seq, header)
    with open(path, "rb") as handle:
        handle.seek(offset)
        return handle.read(header["msg_size"])


def crc32c(data):
    crc = 0xFFFFFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            mask = -(crc & 1) & 0xFFFFFFFF
            crc = (crc >> 1) ^ (CRC32C_POLY & mask)
    return (~crc) & 0xFFFFFFFF


def slot_payload_len(slot):
    return struct.unpack_from("<I", slot, SLOT_PAYLOAD_LEN_OFF)[0]


def slot_payload(slot, key_size):
    length = slot_payload_len(slot)
    start = SLOT_PREAMBLE_SIZE + key_size
    return slot[start:start + length]


def slot_crc_ok(slot, key_size):
    """CRC32C over [Seq..PayloadLen] + Key + Payload matches the stored field."""
    length = slot_payload_len(slot)
    stored = struct.unpack_from("<I", slot, SLOT_CRC32C_OFF)[0]
    covered = (slot[1:SLOT_CRC32C_OFF]
               + slot[SLOT_PREAMBLE_SIZE:SLOT_PREAMBLE_SIZE + key_size + length])
    return crc32c(covered) == stored


def request(port_num, method, path, body=None, headers=None, timeout=10):
    conn = http.client.HTTPConnection("127.0.0.1", port_num, timeout=timeout)
    try:
        conn.request(method, path, body=body, headers=headers or {})
        response = conn.getresponse()
        data = response.read()
        return response.status, dict(response.getheaders()), data
    finally:
        conn.close()


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()
