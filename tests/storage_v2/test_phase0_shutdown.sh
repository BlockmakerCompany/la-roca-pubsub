#!/bin/bash
# =============================================================================
# T2.0.4 - Shutdown msync (256 B Header) + munmap Audit.
#
# Boots La Roca under `strace -e msync,munmap`, creates a default topic
# (67,108,864 B = 256 + 262143 * 256) and sends SIGTERM. The trace must contain
# msync(base, 67108864, MS_SYNC) = 0 followed by munmap(base, 67108864) = 0.
# All engine processes run inside Docker Compose (project: laroca-test).
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
COMPOSE=(docker compose -p laroca-test -f "$ROOT/tests/storage_v2/docker-compose.test.yml")
IMAGE="${ENGINE_STRACE_IMAGE:-la-roca-pubsub:2.0.0-strace}"
CONTAINER="laroca-storage-v2-engine"
EXPECTED_SIZE=67108864

TOPICS=$(mktemp -d /tmp/laroca_v2_shutdown_topics_XXXXXX)
TRACE=$(mktemp -d /tmp/laroca_v2_shutdown_trace_XXXXXX)

cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$TOPICS" "$TRACE"
}
trap cleanup EXIT

fail() {
    echo "[FAIL] $1"
    "${COMPOSE[@]}" logs --no-color engine 2>&1 | tail -20 || true
    if [ -s "$TRACE/trace.txt" ]; then
        echo "--- strace tail ---"
        tail -20 "$TRACE/trace.txt"
    fi
    exit 1
}

"${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true

ENGINE_IMAGE="$IMAGE" TOPICS_DIR="$TOPICS" TRACE_DIR="$TRACE" \
HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
ENGINE_CMD="strace -f -e trace=msync,munmap -o /trace/trace.txt /app/micro-pubsub" \
    "${COMPOSE[@]}" up -d engine || fail "could not start strace engine container"

PORT=$("${COMPOSE[@]}" port engine 8080 | awk -F: '{print $NF}')
READY=0
for _ in $(seq 1 100); do
    if curl -fsS -o /dev/null "http://127.0.0.1:$PORT/live" 2>/dev/null; then
        READY=1
        break
    fi
    sleep 0.1
done
[ "$READY" = 1 ] || fail "engine did not become live on port $PORT"

# Default geometry: 256 B slots x 262143 messages + 256 B header.
curl -fsS -X POST -d 'phase0' "http://127.0.0.1:$PORT/pub/phase0_shutdown" >/dev/null \
    || fail "publish failed"

docker exec "$CONTAINER" sh -c 'kill -TERM $(pidof micro-pubsub)' \
    || fail "could not signal the engine"

for _ in $(seq 1 200); do
    RUNNING=$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || echo false)
    [ "$RUNNING" = "false" ] && break
    sleep 0.05
done
[ "$RUNNING" = "false" ] || fail "engine did not exit after SIGTERM"
sleep 0.2

TRACE_FILE="$TRACE/trace.txt"
[ -s "$TRACE_FILE" ] || fail "strace produced no trace"

# strace aligns return values with variable whitespace ("... )  = 0").
NORM="$TRACE/normalized.txt"
sed -E 's/[[:space:]]+=/ =/g' "$TRACE_FILE" > "$NORM"
TRACE_FILE="$NORM"

MSYNC_MATCH=$(grep -E "msync\(0x[0-9a-f]+, $EXPECTED_SIZE, MS_SYNC\) = 0" "$TRACE_FILE" | head -1 || true)
[ -n "$MSYNC_MATCH" ] || fail "no msync(base, $EXPECTED_SIZE, MS_SYNC) = 0 in trace"
ADDR=$(echo "$MSYNC_MATCH" | grep -oE '0x[0-9a-f]+' | head -1)

MSYNC_LINE=$(grep -nF "msync($ADDR, $EXPECTED_SIZE, MS_SYNC) = 0" "$TRACE_FILE" | head -1 | cut -d: -f1)
MUNMAP_LINE=$(grep -nF "munmap($ADDR, $EXPECTED_SIZE) = 0" "$TRACE_FILE" | head -1 | cut -d: -f1)

[ -n "$MSYNC_LINE" ] || fail "full-length msync for $ADDR not found"
[ -n "$MUNMAP_LINE" ] || fail "munmap($ADDR, $EXPECTED_SIZE) = 0 not found"
[ "$MSYNC_LINE" -lt "$MUNMAP_LINE" ] || fail "munmap must follow msync (msync@$MSYNC_LINE, munmap@$MUNMAP_LINE)"

echo "[PASS] T2.0.4 msync($ADDR, $EXPECTED_SIZE, MS_SYNC) then munmap($ADDR, $EXPECTED_SIZE)"
