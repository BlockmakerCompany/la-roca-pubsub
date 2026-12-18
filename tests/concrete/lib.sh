#!/bin/bash
# =============================================================================
# Shared harness for the Concrete Bridge integration tests.
#
# Sourced by test_concrete_*.sh. Every engine process runs inside Docker
# Compose under the deterministic project name `laroca-test`; host processes
# are short-lived drivers only. /dev/shm is bind-mounted from a host work
# directory so slabs can be prepared/inspected without a shell in the image.
# =============================================================================

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
COMPOSE=(docker compose -p laroca-test -f "$ROOT/tests/concrete/docker-compose.test.yml")
IMAGE="${ENGINE_IMAGE:-la-roca-pubsub:2.1.0-test}"
STRACE_IMAGE="${ENGINE_STRACE_IMAGE:-la-roca-pubsub:2.1.0-strace}"
CONTAINER="laroca-concrete-engine"
SLAB_SIZE=4096

WORK=""
cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
    if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
    WORK=""
}
trap cleanup EXIT

fail() {
    echo "[FAIL] $1"
    "${COMPOSE[@]}" logs --no-color engine 2>&1 | tail -20 || true
    exit 1
}

new_workdir() {
    cleanup
    WORK=$(mktemp -d /tmp/laroca_concrete_XXXXXX)
    mkdir -p "$WORK/topics" "$WORK/trace" "$WORK/shm"
}

compose_up_detached() { # $1 = image, $2 = enabled, $3 = engine command
    env ENGINE_IMAGE="$1" ROCK_CONCRETE_ENABLED="$2" ENGINE_CMD="$3" \
        CONCRETE_PORT="${CONCRETE_PORT:-9090}" \
        ROCK_CONCRETE_INGRESS_TOPIC="${ROCK_CONCRETE_INGRESS_TOPIC:-}" \
        TOPICS_DIR="$WORK/topics" TRACE_DIR="$WORK/trace" SHM_DIR="$WORK/shm" \
        HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
        "${COMPOSE[@]}" up -d engine
}

compose_up_foreground() { # $1 = image, $2 = enabled
    env ENGINE_IMAGE="$1" ROCK_CONCRETE_ENABLED="$2" \
        CONCRETE_PORT="${CONCRETE_PORT:-9090}" \
        ROCK_CONCRETE_INGRESS_TOPIC="${ROCK_CONCRETE_INGRESS_TOPIC:-}" \
        TOPICS_DIR="$WORK/topics" TRACE_DIR="$WORK/trace" SHM_DIR="$WORK/shm" \
        HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
        "${COMPOSE[@]}" up --abort-on-container-exit --exit-code-from engine engine 2>&1
}

engine_port() {
    "${COMPOSE[@]}" port engine 8080 | awk -F: '{print $NF}'
}

wait_live() {
    local port
    port=$(engine_port)
    for _ in $(seq 1 100); do
        if curl -fsS -o /dev/null "http://127.0.0.1:$port/live" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

stop_engine() {
    # Images with a shell can target the engine PID (important under strace);
    # the scratch production image has none, so signal PID 1 directly.
    if ! docker exec "$CONTAINER" sh -c 'kill -TERM $(pidof micro-pubsub)' \
        >/dev/null 2>&1; then
        docker kill --signal=TERM "$CONTAINER" >/dev/null 2>&1 || true
    fi
    local running=true
    for _ in $(seq 1 200); do
        running=$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || echo false)
        [ "$running" = "false" ] && return 0
        sleep 0.05
    done
    return 1
}

http_status() { # $1 = method, $2 = path, $3 = extra curl args...
    local method=$1 path=$2
    shift 2
    curl -s -o /dev/null -w '%{http_code}' -X "$method" "$@" \
        "http://127.0.0.1:$(engine_port)$path"
}
