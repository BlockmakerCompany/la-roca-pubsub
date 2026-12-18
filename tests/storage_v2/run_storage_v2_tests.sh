#!/bin/bash
# =============================================================================
# Storage Engine v2 - acceptance suite (Stories 2.0-2.2: T2.0.1 - T2.2.2).
#
# Unit tests run in the foreground on the host (pure modules); every engine
# process runs inside Docker Compose under the deterministic project name
# `laroca-test` (see AGENTS.md / docs/TESTING.md).
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; BOLD='\033[1m'; NC='\033[0m'
export ENGINE_IMAGE="${ENGINE_IMAGE:-la-roca-pubsub:2.0.0-test}"
export ENGINE_STRACE_IMAGE="${ENGINE_STRACE_IMAGE:-la-roca-pubsub:2.0.0-strace}"

COMPOSE=(docker compose -p laroca-test -f tests/storage_v2/docker-compose.test.yml)
PASSED=0
FAILED=0
FAILED_NAMES=()

cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Preventive sweep against leftovers from an interrupted agent shell.
cleanup

run_test() {
    local description=$1
    shift
    echo -e "\n${YELLOW}▶ ${description}${NC}"
    "$@"
    local status=$?
    if [ $status -eq 0 ]; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        FAILED_NAMES+=("$description")
        echo -e "${RED}✖ ${description} FAILED (exit $status)${NC}"
    fi
    cleanup
}

echo -e "${BOLD}Building engine test images...${NC}"
docker build -q -t "$ENGINE_IMAGE" . >/dev/null || exit 1
docker build -q -f tests/storage_v2/Dockerfile.strace -t "$ENGINE_STRACE_IMAGE" . >/dev/null || exit 1

run_test "T2.0.1 + backpressure: unit tests" \
    ./tests/run_unit_tests.sh tests/unit
run_test "T2.0.2: v1/corrupt rejection" \
    python3 tests/storage_v2/test_phase0_v1_reject.py
run_test "T2.0.3: heterogeneous topics" \
    python3 tests/storage_v2/test_phase0_hetero_topics.py
run_test "T2.0.4: shutdown msync + munmap" \
    bash tests/storage_v2/test_phase0_shutdown.sh
run_test "T2.1.2: exact payload length" \
    python3 tests/storage_v2/test_exact_payload_len.py
run_test "T2.1.3: CRC32C crash recovery" \
    python3 tests/storage_v2/test_crc32_recovery.py
run_test "T2.1.4: SIGKILL chaos under /mpub" \
    bash tests/storage_v2/test_crc32_sigkill_chaos.sh
run_test "T2.2.1: /pub + /mpub traceparent propagation" \
    python3 tests/storage_v2/test_traceparent_e2e.py
run_test "T2.2.2: malformed traceparent resilience" \
    python3 tests/storage_v2/test_traceparent_malformed.py

echo -e "\n${BOLD}====================================================${NC}"
echo -e "${GREEN}  PASSED: $PASSED${NC}   ${RED}FAILED: $FAILED${NC}"
if [ $FAILED -ne 0 ]; then
    echo -e "${RED}  Failed: ${FAILED_NAMES[*]}${NC}"
    echo -e "${BOLD}====================================================${NC}"
    exit 1
fi
echo -e "${GREEN}  ✅ Storage v2 Phase 0 suite is green${NC}"
echo -e "${BOLD}====================================================${NC}"
