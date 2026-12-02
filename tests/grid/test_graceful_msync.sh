#!/bin/bash
# T1.10.2 - msync(MS_SYNC) on the topic mmap and cluster.idx precedes exit_group(0).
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

echo -e "${YELLOW}🧪 T1.10.2 - Mandatory msync Flush Verification${NC}"
cleanup_all
docker build -q -f tests/grid/Dockerfile.strace -t "$STRACE_IMAGE" . >/dev/null
grid_net

docker run -d --rm --label "$GRID_LABEL" --network "$GRID_NET" \
    --name lr-msync -p 127.0.0.1:0:8080 \
    -v "$TRACE_DIR:/trace" -e ROCK_NODE_ID=1 \
    "$STRACE_IMAGE" sh -c \
    'strace -e trace=msync,exit_group -o /trace/sig.trace /app/micro-pubsub' >/dev/null
grid_wait_tcp lr-msync
PORT=$(grid_tcp_port lr-msync)

# Dirty at least one topic mmap before shutdown so its flush is observable.
curl -fsS -X POST -d 'flushme' "http://127.0.0.1:$PORT/pub/orders" >/dev/null

docker exec lr-msync sh -c 'kill -TERM $(pidof micro-pubsub)' >/dev/null
for _ in $(seq 1 100); do
    RUNNING=$(docker inspect -f '{{.State.Running}}' lr-msync 2>/dev/null || echo false)
    [ "$RUNNING" = "false" ] && break
    sleep 0.05
done
sleep 0.2

TRACE="$TRACE_DIR/sig.trace"
[ -s "$TRACE" ] || { echo -e "${RED}[FAIL]${NC} strace produced no trace"; exit 1; }
cat "$TRACE"

MSYNCS=$(grep -cE 'msync\(.*MS_SYNC\)[[:space:]]*= 0' "$TRACE" || true)
[ "$MSYNCS" -ge 2 ] || {
    echo -e "${RED}[FAIL]${NC} expected >= 2 successful MS_SYNC flushes, got $MSYNCS"
    exit 1
}
echo -e "${GREEN}[PASS]${NC} $MSYNCS successful msync(MS_SYNC) flushes traced"

LAST_MSYNC=$(grep -nE 'msync\(.*MS_SYNC\)' "$TRACE" | tail -1 | cut -d: -f1)
EXIT_LINE=$(grep -nE 'exit_group\(0\)' "$TRACE" | tail -1 | cut -d: -f1)
[ -n "$EXIT_LINE" ] || { echo -e "${RED}[FAIL]${NC} no exit_group(0) traced"; exit 1; }
[ "$LAST_MSYNC" -lt "$EXIT_LINE" ] || {
    echo -e "${RED}[FAIL]${NC} msync must strictly precede exit_group(0)"
    exit 1
}
echo -e "${GREEN}[PASS]${NC} flushes happen strictly before exit_group(0)"

echo -e "${GREEN}✅ T1.10.2 PASSED${NC}"
