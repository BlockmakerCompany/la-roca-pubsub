#!/bin/bash
# =============================================================================
# Shared harness for the Concrete Grid shell tests.
#
# Every engine process runs inside Docker Compose (project `laroca-test`);
# host processes are short-lived drivers only. Nodes share one concrete.data
# slab and keep independent topics directories.
# =============================================================================

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
COMPOSE=(docker compose -p laroca-test -f "$ROOT/tests/concrete_grid/docker-compose.test.yml")
export ENGINE_IMAGE="${ENGINE_IMAGE:-la-roca-pubsub:2.1.0-test}"
export HOST_UID="$(id -u)"
export HOST_GID="$(id -g)"

WORK=""
cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
    [ -n "$WORK" ] && rm -rf "$WORK"
    WORK=""
}
trap cleanup EXIT

fail() {
    echo "[FAIL] $1"
    "${COMPOSE[@]}" logs --no-color 2>&1 | tail -20 || true
    exit 1
}

new_workdir() {
    cleanup
    WORK=$(mktemp -d /tmp/laroca_grid_XXXXXX)
    mkdir -p "$WORK/shm" "$WORK/data_bad"
    truncate -s 4096 "$WORK/shm/concrete.data"
    export SHM_DIR="$WORK/shm" BAD_TOPICS="$WORK/data_bad"
    local i
    for i in 0 1 2 3; do
        mkdir -p "$WORK/data$i"
        export "NODE${i}_TOPICS=$WORK/data$i"
    done
}

up() { "${COMPOSE[@]}" up -d --no-build "$@"; }

node_port() { "${COMPOSE[@]}" port "$1" 8080 | awk -F: '{print $NF}'; }

wait_live() { # $1 = service
    local port
    port=$(node_port "$1")
    for _ in $(seq 1 150); do
        curl -fsS -o /dev/null "http://127.0.0.1:$port/live" 2>/dev/null && return 0
        sleep 0.1
    done
    return 1
}

meta() { curl -s "http://127.0.0.1:$(node_port "$1")/meta"; }

kill_node() { "${COMPOSE[@]}" kill -s "$2" "$1" >/dev/null 2>&1 || true; }
