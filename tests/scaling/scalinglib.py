"""Shared Docker Compose harness for the scaling (Epic 4) integration tests.

Every engine process runs inside Docker under the deterministic compose
project ``laroca-test``; this module only provides short-lived host clients
(HTTP requests, raw sockets, .idx inspection) and compose orchestration.
"""

import http.client
import os
import socket
import struct
import subprocess
import time
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
COMPOSE_FILE = ROOT / "tests" / "scaling" / "docker-compose.test.yml"
PROJECT = "laroca-test"
CONTAINER = "laroca-scaling-engine"
IMAGE = os.environ.get("ENGINE_IMAGE", "la-roca-pubsub:2.0.0-test")
WORKERS_IMAGE = os.environ.get("WORKERS_IMAGE", "la-roca-pubsub:2.0.0-workers")

IDX_MAP_SIZE = 4096
IDX_SLOT_SIZE = 8


def compose_cmd():
    return ["docker", "compose", "-p", PROJECT, "-f", str(COMPOSE_FILE)]


def compose_env(topics_dir, engine_image=None, **overrides):
    env = os.environ.copy()
    env["ENGINE_IMAGE"] = engine_image or IMAGE
    env["TOPICS_DIR"] = str(topics_dir)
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


def down():
    subprocess.run(compose_cmd() + ["down", "--remove-orphans"],
                   capture_output=True, text=True)


def up_and_wait_exit(env, timeout=90):
    """Runs the engine in the foreground and returns its exit code."""
    result = subprocess.run(
        compose_cmd() + ["up", "--abort-on-container-exit",
                         "--exit-code-from", "engine", "engine"],
        env=env, capture_output=True, text=True, timeout=timeout)
    return result.returncode


def docker_exec(*cmd, timeout=30):
    result = subprocess.run(["docker", "exec", CONTAINER, *cmd],
                            capture_output=True, text=True, timeout=timeout)
    return result.stdout


def logs():
    result = subprocess.run(compose_cmd() + ["logs", "--no-color", "engine"],
                            capture_output=True, text=True)
    return result.stdout + result.stderr


def port():
    out = subprocess.check_output(compose_cmd() + ["port", "engine", "8080"],
                                  text=True).strip()
    return int(out.rsplit(":", 1)[1])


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
    raise TimeoutError(f"engine did not become ready on port {port_num}\n{logs()}")


def stop_engine(sig="SIGTERM", timeout=20):
    """Deliver a signal to the engine and wait for the container to exit."""
    subprocess.run(["docker", "kill", f"--signal={sig}", CONTAINER],
                   capture_output=True, text=True)
    deadline = time.time() + timeout
    while time.time() < deadline:
        state = subprocess.check_output(
            ["docker", "inspect", "-f", "{{.State.Status}}", CONTAINER],
            text=True).strip()
        if state == "exited":
            return
        time.sleep(0.1)
    raise TimeoutError(f"engine did not exit after {sig}\n{logs()}")


def read_idx(topics_dir, topic, group):
    """Reads the committed next-sequence for a group straight from <topic>.idx."""
    path = Path(topics_dir) / f"{topic}.idx"
    with open(path, "rb") as handle:
        handle.seek(group * IDX_SLOT_SIZE)
        return struct.unpack("<Q", handle.read(8))[0]


def read_header(path):
    """Decodes the 256-byte Topic Header v2 (first 64 bytes)."""
    data = Path(path).read_bytes()[:64]
    (claim, msg_size, max_msgs, key_size, magic, version,
     map_size, committed, consumer) = struct.unpack("<QQQQIIQQQ", data)
    return {"claim_seq": claim, "msg_size": msg_size, "max_msgs": max_msgs,
            "key_size": key_size, "magic": magic, "version": version,
            "map_size": map_size, "committed_tail": committed,
            "consumer_head": consumer}


def request(port_num, method, path, body=None, headers=None, timeout=10):
    conn = http.client.HTTPConnection("127.0.0.1", port_num, timeout=timeout)
    try:
        conn.request(method, path, body=body, headers=headers or {})
        response = conn.getresponse()
        data = response.read()
        return response.status, dict(response.getheaders()), data
    finally:
        conn.close()


def publish(port_num, topic, payload):
    status, _, _ = request(port_num, "POST", f"/pub/{topic}", body=payload,
                           headers={"Content-Length": str(len(payload))})
    assert status == 200, f"publish to {topic} failed: {status}"


def publish_raw(port_num, topic, payload, timeout=10):
    """Single-segment publish (header+body in one sendall). Returns the status.

    The reactor handles one TCP read per request, so splitting headers and body
    across segments would truncate the payload. One sendall keeps them together.
    """
    req = (b"POST /pub/" + topic.encode() + b" HTTP/1.1\r\nHost: x\r\n"
           b"Content-Length: " + str(len(payload)).encode() + b"\r\n\r\n" + payload)
    sock = socket.create_connection(("127.0.0.1", port_num), timeout=timeout)
    try:
        sock.sendall(req)
        response = b""
        while True:
            chunk = sock.recv(4096)
            if not chunk:
                break
            response += chunk
    finally:
        sock.close()
    status_line = response.split(b"\r\n", 1)[0].split()
    if len(status_line) < 2:
        raise RuntimeError(f"empty HTTP response: {response[:64]!r}")
    return int(status_line[1])


def sub(port_num, topic, group=None, seq=None, timeout=10):
    path = f"/sub/{topic}" if seq is None else f"/sub/{topic}/{seq}"
    headers = {} if group is None else {"X-Roca-Group": str(group)}
    return request(port_num, "GET", path, headers=headers, timeout=timeout)


def raw_aborted_sub(port_num, topic, group, payload_hint, rcvbuf=1024):
    """Issues a /sub over a tiny-RCVBUF socket and RSTs it before reading."""
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, rcvbuf)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER,
                        struct.pack("ii", 1, 0))  # RST on close
        sock.settimeout(5)
        sock.connect(("127.0.0.1", port_num))
        req = (f"GET /sub/{topic} HTTP/1.1\r\nHost: x\r\n"
               f"X-Roca-Group: {group}\r\n\r\n".encode())
        sock.sendall(req)
        # Do not read: closing with SO_LINGER{1,0} sends RST immediately.
    finally:
        sock.close()
    return payload_hint
