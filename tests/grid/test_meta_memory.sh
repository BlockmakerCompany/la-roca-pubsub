#!/bin/bash
# T1.1.3 - Zero-allocation /meta: 1,000 requests must not call brk or mmap.
source "$(dirname "$0")/lib.sh"

STRACE_IMAGE="la-roca-pubsub:1.5.0-strace"
TRACE_DIR=$(mktemp -d)
cleanup_all() {
    docker rm -f $(docker ps -aq --filter "label=$GRID_LABEL") 2>/dev/null || true
    docker network rm "$GRID_NET" >/dev/null 2>&1 || true
}
finish() {
    cleanup_all
    # The trace file is root-owned (container); unlink works because the
    # host directory itself is writable by this user.
    rm -rf "$TRACE_DIR" 2>/dev/null || true
}
trap finish EXIT

echo -e "${YELLOW}🧪 T1.1.3 - Zero-Allocation Memory Integrity${NC}"
cleanup_all
docker build -q -f tests/grid/Dockerfile.strace -t "$STRACE_IMAGE" . >/dev/null
grid_net

# Profile only brk/mmap. The binary itself is static and libc-free, so any
# allocation during request handling would show up here immediately.
docker run -d --rm --label "$GRID_LABEL" --network "$GRID_NET" \
    --name lr-mem -p 127.0.0.1:0:8080 \
    -v "$TRACE_DIR:/trace" -e ROCK_NODE_ID=1 \
    "$STRACE_IMAGE" sh -c \
    'strace -f -e trace=brk,mmap,mmap2 -o /trace/meta.trace /app/micro-pubsub' >/dev/null
grid_wait_tcp lr-mem
PORT=$(grid_tcp_port lr-mem)

python3 - "$PORT" <<'PY'
import socket, sys
port = int(sys.argv[1])
req = b"GET /meta HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n"
for i in range(1000):
    s = socket.create_connection(("127.0.0.1", port), timeout=5)
    s.sendall(req)
    data = b""
    while True:
        chunk = s.recv(8192)
        if not chunk:
            break
        data += chunk
    s.close()
    assert data.startswith(b"HTTP/1.1 200 OK"), (i, data[:40])
print("[PASS] 1000 /meta requests completed")
PY

# Stop the engine (not strace) so the tracee exits normally and strace flushes.
docker exec lr-mem sh -c 'kill -TERM $(pidof micro-pubsub)' >/dev/null 2>&1 || true
for _ in $(seq 1 100); do
    RUNNING=$(docker inspect -f '{{.State.Running}}' lr-mem 2>/dev/null || echo false)
    [ "$RUNNING" = "false" ] && break
    sleep 0.05
done
sleep 0.2

TRACE="$TRACE_DIR/meta.trace"
[ -s "$TRACE" ] || { echo -e "${RED}[FAIL]${NC} strace produced no trace"; exit 1; }

MMAPS=$(grep -cE '(^|[^a-z])mmap2?\(' "$TRACE" || true)
BRKS=$(grep -cE '(^|[^a-z])brk\(' "$TRACE" || true)
echo "       traced mmap calls: $MMAPS | brk calls: $BRKS"

# The only legitimate mapping is the 4KB cluster.idx bootstrap mmap. If a /meta
# request had allocated, the count would be > 1 and the test would fail.
grid_assert_eq "$MMAPS" "1" "only the cluster.idx bootstrap mmap occurred"
grid_assert_eq "$BRKS" "0" "zero brk calls across 1,000 /meta requests"

echo -e "${GREEN}✅ T1.1.3 PASSED${NC}"
