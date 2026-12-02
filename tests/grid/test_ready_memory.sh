#!/bin/bash
# T1.11.3 - /ready is zero-allocation and does not leak file descriptors.
source "$(dirname "$0")/lib.sh"

STRACE_IMAGE="la-roca-pubsub:1.5.0-strace"
TRACE_DIR=$(mktemp -d)
cleanup_all() {
    docker rm -f $(docker ps -aq --filter "label=$GRID_LABEL") 2>/dev/null || true
    docker network rm "$GRID_NET" >/dev/null 2>&1 || true
}
finish() {
    cleanup_all
    rm -rf "$TRACE_DIR" 2>/dev/null || true
}
trap finish EXIT

echo -e "${YELLOW}🧪 T1.11.3 - Zero-Allocation & FD Leak Guard${NC}"
cleanup_all
docker build -q -f tests/grid/Dockerfile.strace -t "$STRACE_IMAGE" . >/dev/null
grid_net

docker run -d --rm --label "$GRID_LABEL" --network "$GRID_NET" \
    --name lr-rmem -p 127.0.0.1:0:8080 \
    -v "$TRACE_DIR:/trace" --ulimit nofile=256:256 -e ROCK_NODE_ID=1 \
    "$STRACE_IMAGE" sh -c \
    'strace -f -e trace=brk,mmap,mmap2 -o /trace/ready.trace /app/micro-pubsub' >/dev/null
grid_wait_tcp lr-rmem
PORT=$(grid_tcp_port lr-rmem)

python3 - "$PORT" <<'PY'
import socket, sys
port = int(sys.argv[1])
req = b"GET /ready HTTP/1.1\r\nHost: t\r\nConnection: close\r\n\r\n"
for i in range(5000):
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
print("[PASS] 5000 /ready probes completed")
PY

docker exec lr-rmem sh -c 'kill -TERM $(pidof micro-pubsub)' >/dev/null 2>&1 || true
for _ in $(seq 1 100); do
    RUNNING=$(docker inspect -f '{{.State.Running}}' lr-rmem 2>/dev/null || echo false)
    [ "$RUNNING" = "false" ] && break
    sleep 0.05
done
sleep 0.2

TRACE="$TRACE_DIR/ready.trace"
[ -s "$TRACE" ] || { echo -e "${RED}[FAIL]${NC} strace produced no trace"; exit 1; }

MMAPS=$(grep -cE '(^|[^a-z])mmap2?\(' "$TRACE" || true)
BRKS=$(grep -cE '(^|[^a-z])brk\(' "$TRACE" || true)
echo "       traced mmap calls: $MMAPS | brk calls: $BRKS"
grid_assert_eq "$MMAPS" "1" "only the cluster.idx bootstrap mmap occurred"
grid_assert_eq "$BRKS" "0" "zero brk calls across 5,000 /ready probes"

echo -e "${GREEN}✅ T1.11.3 PASSED${NC}"
