#!/bin/bash
# =============================================================================
# T4.2.2 - CPU affinity pinning (ROCK_CPU_CORE) and out-of-range rejection.
#
# Valid core: the live engine process reports Cpus_allowed_list: 0.
# Invalid core: boot exits non-zero with a stderr diagnostic.
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

GREEN='\033[0;32m'; RED='\033[0;31m'; NC='\033[0m'
export ENGINE_IMAGE="${WORKERS_IMAGE:-la-roca-pubsub:2.0.0-workers}"
COMPOSE=(docker compose -p laroca-test -f tests/scaling/docker-compose.test.yml)
TOPICS=$(mktemp -d "${TMPDIR:-/tmp}/laroca_affinity_XXXXXX")

cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
}
trap 'cleanup; rm -rf "$TOPICS"' EXIT
cleanup

fail() {
    echo -e "${RED}✖ T4.2.2 FAILED: $*${NC}"
    exit 1
}

# --- 1. Valid core: Cpus_allowed_list must be exactly 0 ----------------------
export TOPICS_DIR="$TOPICS" ROCK_CPU_CORE=0
"${COMPOSE[@]}" up -d engine >/dev/null 2>&1 || fail "engine did not start"

PORT=$("${COMPOSE[@]}" port engine 8080 | awk -F: '{print $NF}')
for _ in $(seq 1 100); do
    curl -sf "http://127.0.0.1:${PORT}/ready" >/dev/null 2>&1 && break
    sleep 0.1
done

PID=$(docker exec laroca-scaling-engine sh -c \
    'for p in /proc/[0-9]*; do [ "$(cat $p/comm 2>/dev/null)" = "micro-pubsub" ] && echo ${p#/proc/}; done' \
    | head -1)
[ -n "$PID" ] || fail "engine PID not found"

ALLOWED=$(docker exec laroca-scaling-engine sh -c \
    "sed -n 's/^Cpus_allowed_list:[[:space:]]*//p' /proc/${PID}/status")
[ "$ALLOWED" = "0" ] || fail "expected Cpus_allowed_list=0, got '${ALLOWED}'"

# --- 2. Out-of-range core: boot must fail non-zero ---------------------------
cleanup
unset ROCK_CPU_CORE
ROCK_CPU_CORE=9999 "${COMPOSE[@]}" up --abort-on-container-exit \
    --exit-code-from engine engine >/dev/null 2>&1
RC=$?
[ "$RC" -ne 0 ] || fail "ROCK_CPU_CORE=9999 booted successfully"

echo -e "${GREEN}[PASS] T4.2.2 CPU affinity pinning and bounds rejection${NC}"
