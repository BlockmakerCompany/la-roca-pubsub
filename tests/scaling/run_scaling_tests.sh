#!/bin/bash
# =============================================================================
# Scaling suite - acceptance tests for Epic 4 (T4.1.1 onward).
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
export WORKERS_IMAGE="${WORKERS_IMAGE:-la-roca-pubsub:2.0.0-workers}"

COMPOSE=(docker compose -p laroca-test -f tests/scaling/docker-compose.test.yml)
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

echo -e "${BOLD}Building engine test image...${NC}"
docker build -q -t "$ENGINE_IMAGE" . >/dev/null || exit 1
docker build -q --build-arg ENGINE_IMAGE="$ENGINE_IMAGE" \
    -f tests/scaling/Dockerfile.workers -t "$WORKERS_IMAGE" . >/dev/null || exit 1

run_test "T4.1.1: group resume across restart" \
    python3 tests/scaling/test_consumer_offsets_resume.py
run_test "T4.1.2: multi-group bounds and seek" \
    python3 tests/scaling/test_consumer_groups_bounds.py
run_test "T4.1.3: aborted sendfile rollback" \
    python3 tests/scaling/test_offset_partial_send.py
run_test "T4.2.1: 4-worker SO_REUSEPORT saturation" \
    python3 tests/scaling/test_reuseport_4workers.py
run_test "T4.2.2: CPU affinity pinning" \
    bash tests/scaling/test_cpu_affinity.sh
run_test "T4.3.1: mremap growth integrity" \
    python3 tests/scaling/test_mremap_grow_integrity.py
run_test "T4.3.2: ceiling 507 and grow guards" \
    python3 tests/scaling/test_mremap_guards.py

echo -e "\n${BOLD}====================================================${NC}"
echo -e "${GREEN}  PASSED: $PASSED${NC}   ${RED}FAILED: $FAILED${NC}"
if [ $FAILED -ne 0 ]; then
    echo -e "${RED}  Failed: ${FAILED_NAMES[*]}${NC}"
    echo -e "${BOLD}====================================================${NC}"
    exit 1
fi
echo -e "${GREEN}  ✅ Scaling suite is green${NC}"
echo -e "${BOLD}====================================================${NC}"
