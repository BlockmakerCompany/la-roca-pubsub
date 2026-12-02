"""Docker-only integration helpers for the La Roca v1.5.0 grid tests."""
import json
import os
import socket
import subprocess
import tempfile
import time
import struct

IMAGE = os.environ.get("GRID_IMAGE", "la-roca-pubsub:1.5.0-test")
NET = os.environ.get("GRID_NET", "laroca-grid-test")
LABEL = "project=laroca-test"


def sh(cmd, check=True):
    return subprocess.run(cmd, check=check, capture_output=True, text=True)


def cleanup():
    ps = sh(["docker", "ps", "-aq", "--filter", f"label={LABEL}"], check=False)
    ids = ps.stdout.split()
    if ids:
        sh(["docker", "rm", "-f", *ids], check=False)
    sh(["docker", "network", "rm", NET], check=False)


def build():
    if os.environ.get("GRID_SKIP_BUILD") == "1":
        if sh(["docker", "image", "inspect", IMAGE], check=False).returncode == 0:
            return
    sh(["docker", "build", "-q", "-t", IMAGE, "."])


def network(subnet=None):
    sh(["docker", "network", "rm", NET], check=False)
    cmd = ["docker", "network", "create"]
    if subnet:
        cmd += ["--subnet", subnet]
    cmd.append(NET)
    sh(cmd)


def start(name, env=None, args=None, command=None, image=None, ulimit=None, ip=None):
    cmd = [
        "docker", "run", "-d", "--rm", "--label", LABEL, "--network", NET,
        "--name", name, "-p", "127.0.0.1:0:8080", "-p", "127.0.0.1:0:8081/udp",
    ]
    if ip:
        cmd += ["--ip", ip]
    if ulimit:
        cmd += ["--ulimit", ulimit]
    if args:
        cmd += args
    for key, value in (env or {}).items():
        cmd += ["-e", f"{key}={value}"]
    cmd.append(image or IMAGE)
    if command:
        cmd += command
    sh(cmd)


def port(name, kind="8080/tcp"):
    out = sh(["docker", "port", name, kind]).stdout.strip().splitlines()
    return int(out[0].rsplit(":", 1)[1])


def node_ip(name):
    out = sh([
        "docker", "inspect", "-f",
        "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", name,
    ]).stdout.strip()
    return out


def http_request(port, raw, timeout=5.0):
    s = socket.create_connection(("127.0.0.1", port), timeout=timeout)
    s.sendall(raw)
    data = b""
    while True:
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    s.close()
    head, _, body = data.partition(b"\r\n\r\n")
    lines = head.split(b"\r\n")
    headers = {}
    for line in lines[1:]:
        if b":" in line:
            key, value = line.split(b":", 1)
            headers[key.strip().lower()] = value.strip()
    return lines[0], headers, body


def get(path, port):
    return http_request(port, f"GET {path} HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n".encode())


def meta(port):
    status, headers, body = get("/meta", port)
    assert status == b"HTTP/1.1 200 OK", status
    return headers, body


def wait_tcp(name, timeout=8.0):
    port = port_of(name)
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            status, _, _ = get("/live", port)
            if status.startswith(b"HTTP/1.1 200"):
                return port
        except OSError:
            pass
        time.sleep(0.1)
    raise RuntimeError(f"node {name} did not become ready")


def port_of(name):
    return port(name, "8080/tcp")


def udp_of(name):
    return port(name, "8081/udp")


def cluster_idx(name):
    fd, path = tempfile.mkstemp(prefix="cluster-", suffix=".idx")
    os.close(fd)
    try:
        sh(["docker", "cp", f"{name}:/app/topics/cluster.idx", path])
        with open(path, "rb") as handle:
            return handle.read()
    finally:
        try:
            os.unlink(path)
        except OSError:
            pass


def json_meta(port):
    headers, body = meta(port)
    length = int(headers[b"content-length"])
    assert length == len(body), (length, len(body))
    return json.loads(body)


def stop(name):
    sh(["docker", "kill", name], check=False)


def wait_for(predicate, timeout=6.0, interval=0.05, label="condition"):
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        try:
            last = predicate()
            if last:
                return last
        except (OSError, AssertionError, ValueError, KeyError):
            pass
        time.sleep(interval)
    raise AssertionError(f"timed out waiting for {label} (last={last!r})")


def wait_leader(name, expected, timeout=6.0):
    port = port_of(name)
    return wait_for(
        lambda: json_meta(port).get("leader") == expected,
        timeout=timeout,
        label=f"{name} leader={expected}",
    )


def wait_meta(name, predicate, timeout=6.0, label="meta state"):
    port = port_of(name)

    def check():
        doc = json_meta(port)
        return doc if predicate(doc) else None

    return wait_for(check, timeout=timeout, label=label)


def send_udp(port, packet):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.sendto(packet, ("127.0.0.1", port))
    finally:
        sock.close()


def heartbeat(node_id, epoch, flags, partitions):
    return struct.pack("<IIII", node_id, epoch, flags, partitions)


def assert_cl(port):
    headers, body = meta(port)
    length = int(headers[b"content-length"])
    assert length == len(body), (length, len(body))
    return body
