"""Shared host driver for the Concrete Grid suite.

All engine processes run inside Docker Compose (project `laroca-test`); this
module only starts/stops containers, speaks HTTP to their published ports and
inspects the shared /dev/shm/concrete.data slab. No mock services are used.
"""

import http.client
import json
import os
import shutil
import struct
import subprocess
import tempfile
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
COMPOSE_FILE = os.path.join(ROOT, "tests", "concrete_grid", "docker-compose.test.yml")
PROJECT = "laroca-test"
COMPOSE = ["docker", "compose", "-p", PROJECT, "-f", COMPOSE_FILE]
IMAGE = os.environ.get("ENGINE_IMAGE", "la-roca-pubsub:2.1.0-test")

SLOT_FMT = "<IBBHIHHQQQHH"
WORK = None


def _base_env():
    env = dict(os.environ)
    env["ENGINE_IMAGE"] = IMAGE
    env["HOST_UID"] = str(os.getuid())
    env["HOST_GID"] = str(os.getgid())
    if WORK:
        env.update(WORK["env"])
    return env


def run(cmd, check=True, timeout=120):
    return subprocess.run(cmd, cwd=ROOT, env=_base_env(), check=check,
                          timeout=timeout, capture_output=True, text=True)


def new_workdir():
    """Fresh topics dirs + a 4096-byte shared slab; tears the previous one."""
    down()
    global WORK
    if WORK:
        shutil.rmtree(WORK["root"], ignore_errors=True)
    root = tempfile.mkdtemp(prefix="laroca_grid_", dir="/tmp")
    shm = os.path.join(root, "shm")
    os.makedirs(shm)
    with open(os.path.join(shm, "concrete.data"), "wb") as handle:
        handle.truncate(4096)
    env = {"SHM_DIR": shm, "BAD_TOPICS": os.path.join(root, "data_bad")}
    os.makedirs(env["BAD_TOPICS"])
    for index in range(4):
        path = os.path.join(root, "data%d" % index)
        os.makedirs(path)
        env["NODE%d_TOPICS" % index] = path
    WORK = {"root": root, "shm": shm, "env": env}
    return WORK


def extra_env(**values):
    for key, value in values.items():
        WORK["env"][key] = str(value)


def up(*services):
    run(COMPOSE + ["up", "-d", "--no-build"] + list(services))


def down():
    subprocess.run(COMPOSE + ["down", "-v", "--remove-orphans"], cwd=ROOT,
                   env=_base_env(), capture_output=True, text=True)


def bad_node_exit_code(node_id=16):
    extra_env(BAD_NODE_ID=node_id)
    result = run(COMPOSE + ["up", "--abort-on-container-exit",
                            "--exit-code-from", "node_bad", "node_bad"],
                 check=False, timeout=60)
    return result.returncode


def port(service):
    out = run(["docker", "compose", "-p", PROJECT, "-f", COMPOSE_FILE,
               "port", service, "8080"]).stdout.strip()
    return int(out.rsplit(":", 1)[-1])


def request(service, method, path, headers=None, body=b""):
    conn = http.client.HTTPConnection("127.0.0.1", port(service), timeout=10)
    try:
        conn.request(method, path, body=body, headers=headers or {})
        response = conn.getresponse()
        return response.status, dict(response.getheaders()), response.read()
    finally:
        conn.close()


def wait_live(service, timeout=15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if request(service, "GET", "/live")[0] == 200:
                return
        except OSError:
            pass
        time.sleep(0.1)
    raise AssertionError("%s did not become live" % service)


def wait_for(predicate, timeout=3.0, interval=0.02, what="condition"):
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        last = predicate()
        if last:
            return last
        time.sleep(interval)
    raise AssertionError("timed out waiting for %s (last=%r)" % (what, last))


def slot(block):
    with open(os.path.join(WORK["shm"], "concrete.data"), "rb") as handle:
        handle.seek(block * 64)
        return handle.read(64)


def slot_fields(block):
    values = struct.unpack(SLOT_FMT, slot(block)[:struct.calcsize(SLOT_FMT)])
    keys = ("magic", "node_id", "state_flags", "http_port_be", "ipv4_be",
            "gossip_port_be", "topic_count", "heartbeat_epoch_ms",
            "total_claim_seq", "max_topic_lag", "max_util_permille",
            "worker_count")
    return dict(zip(keys, values))


def write_slot(block, payload):
    with open(os.path.join(WORK["shm"], "concrete.data"), "r+b") as handle:
        handle.seek(block * 64)
        handle.write(payload[:64].ljust(64, b"\0"))


def meta(service):
    status, _, body = request(service, "GET", "/meta")
    assert status == 200, "/meta answered %s" % status
    return json.loads(body)


def node_entry(document, node_id):
    for entry in document.get("nodes", []):
        if entry.get("id") == node_id:
            return entry
    return None


def kill(service, signal="TERM"):
    run(["docker", "compose", "-p", PROJECT, "-f", COMPOSE_FILE,
         "kill", "-s", signal, service], check=False)


def claim_seq(path):
    if not os.path.exists(path):
        return 0
    with open(path, "rb") as handle:
        return struct.unpack("<Q", handle.read(8))[0]
