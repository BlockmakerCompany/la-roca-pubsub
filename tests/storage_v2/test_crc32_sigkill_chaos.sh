#!/bin/bash
# =============================================================================
# T2.1.4 - Chaos SIGKILL under /mpub saturation.
#
# Blasts /mpub with bench.go while SIGKILLing the engine across 10 consecutive
# restart loops. Every restart must recover and serve /ready; afterwards every
# committed Slot v2 record must pass CRC32C and /sub must return its exact
# PayloadLen. All engine processes run via Docker Compose (project laroca-test).
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
COMPOSE=(docker compose -p laroca-test -f tests/storage_v2/docker-compose.test.yml)
CONTAINER="laroca-storage-v2-engine"
TOPIC="bench_topic"
MAX_MSGS=4096
TOPICS=$(mktemp -d /tmp/laroca_v2_chaos_topics_XXXXXX)
TRACE=$(mktemp -d /tmp/laroca_v2_chaos_trace_XXXXXX)
BENCH=$(mktemp /tmp/laroca_bench_XXXXXX)

cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
    rm -rf "$TOPICS" "$TRACE" "$BENCH"
}
trap cleanup EXIT

fail() {
    echo "[FAIL] $1"
    "${COMPOSE[@]}" logs --no-color engine 2>&1 | tail -20 || true
    exit 1
}

"${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true

echo "[INFO] Building bench client..."
go build -o "$BENCH" tests/bench.go || fail "bench build failed"

ENGINE_IMAGE="${ENGINE_IMAGE:-la-roca-pubsub:2.0.0-test}" \
TOPICS_DIR="$TOPICS" TRACE_DIR="$TRACE" \
HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
ROCK_MSG_SIZE=256 ROCK_MAX_MSGS=$MAX_MSGS ROCK_KEY_SIZE=16 \
    "${COMPOSE[@]}" up -d engine >/dev/null || fail "engine start failed"

PORT=$("${COMPOSE[@]}" port engine 8080 | awk -F: '{print $NF}')

wait_ready() {
    for _ in $(seq 1 200); do
        if curl -fsS -o /dev/null "http://127.0.0.1:$PORT/ready" 2>/dev/null; then
            return 0
        fi
        sleep 0.05
    done
    return 1
}

wait_ready || fail "engine never became ready"

for round in $(seq 1 10); do
    echo "[INFO] Chaos round $round/10: /mpub blast then SIGKILL"
    "$BENCH" -addr="127.0.0.1:$PORT" mpub -duration=1 >/dev/null 2>&1 &
    BENCH_PID=$!
    sleep 0.4
    docker kill -s KILL "$CONTAINER" >/dev/null 2>&1 || true
    wait "$BENCH_PID" 2>/dev/null || true
    docker start "$CONTAINER" >/dev/null 2>&1 || fail "round $round: restart failed"
    # Ephemeral host ports are reassigned on every container start.
    PORT=$("${COMPOSE[@]}" port engine 8080 | awk -F: '{print $NF}')
    wait_ready || fail "round $round: unrecoverable boot after SIGKILL"
done

python3 tests/storage_v2/verify_chaos_log.py "$TOPICS" "$TOPIC" "$PORT" \
    || fail "post-chaos slot verification failed"

"${COMPOSE[@]}" down --remove-orphans >/dev/null 2>&1 || true
echo "[PASS] T2.1.4 SIGKILL chaos: 10/10 boots recovered"
