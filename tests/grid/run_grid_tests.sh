#!/bin/bash
# =============================================================================
# v1.5.0 Distributed Grid - full acceptance suite (Stories 1.1 - 1.11 + E2E).
#
# Every engine process runs inside Docker. The host only executes short-lived
# clients (curl/python), matching AGENTS.md.
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"
source tests/grid/lib.sh

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; BOLD='\033[1m'; NC='\033[0m'
PASSED=0
FAILED=0
FAILED_NAMES=()

# Preventive sweep for leftovers from an interrupted agent shell.
docker rm -f $(docker ps -aq --filter "label=$GRID_LABEL") 2>/dev/null || true
docker network rm "$GRID_NET" >/dev/null 2>&1 || true

echo -e "${BOLD}Building grid test image once...${NC}"
grid_build
export GRID_SKIP_BUILD=1

run_test() {
    local kind=$1 script=$2
    echo -e "\n${YELLOW}▶ ${script}${NC}"
    if [ "$kind" = "py" ]; then
        python3 "tests/grid/$script"
    else
        bash "tests/grid/$script"
    fi
    local status=$?
    if [ $status -eq 0 ]; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        FAILED_NAMES+=("$script")
        echo -e "${RED}✖ ${script} FAILED (exit $status)${NC}"
    fi
    # A failed test can leave containers/network behind; reset deterministically.
    docker rm -f $(docker ps -aq --filter "label=$GRID_LABEL") 2>/dev/null || true
    docker network rm "$GRID_NET" >/dev/null 2>&1 || true
}

echo -e "\n${BOLD}${YELLOW}=== Story 1.1: Cluster Topology Endpoint ===${NC}"
run_test sh test_meta_routing.sh
run_test py test_meta_fd_leak.py
run_test sh test_meta_memory.sh

echo -e "\n${BOLD}${YELLOW}=== Story 1.2: 307 Zero-Hop Redirect ===${NC}"
run_test py test_307_assembly.py
run_test sh test_curl_redirect.sh
run_test py test_307_overflow.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.3: UDP Heartbeat & cluster.idx ===${NC}"
run_test sh test_gossip_init.sh
run_test py test_heartbeat_rx.py
run_test sh test_gossip_flood.sh

echo -e "\n${BOLD}${YELLOW}=== Story 1.4: Raft-Lite FSM ===${NC}"
run_test sh test_fsm_bootstrap.sh
run_test py test_fsm_election.py
run_test py test_fsm_sync.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.5: Dynamic Topology ===${NC}"
run_test py test_meta_dynamic.py
run_test py test_meta_eviction.py
run_test sh test_meta_fuzz.sh

echo -e "\n${BOLD}${YELLOW}=== Story 1.7: Pod-Ordinal Node Identity ===${NC}"
run_test py test_node_identity.py
run_test sh test_node_identity_override.sh
run_test py test_node_identity_invalid.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.6: Zero-libc DNS Peer Discovery ===${NC}"
run_test py test_dns_bootstrap.py
run_test py test_dns_wire.py
run_test py test_dns_fuzz.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.6: Zero-libc DNS Peer Discovery ===${NC}"
run_test py test_dns_bootstrap.py
run_test py test_dns_wire.py
run_test py test_dns_fuzz.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.8: Dynamic Peer Reconciliation ===${NC}"
run_test py test_reconcile_scale.py
run_test py test_reconcile_consistency.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.9: Dynamic 307 from Live Topology ===${NC}"
run_test py test_node_addrs.py
run_test py test_redirect_dynamic.py
run_test py test_redirect_failover.py
run_test py test_redirect_fallback.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.10: Graceful Shutdown ===${NC}"
run_test sh test_graceful_sigterm.sh
run_test sh test_graceful_msync.sh
run_test py test_graceful_drain.py

echo -e "\n${BOLD}${YELLOW}=== Story 1.11: Readiness Probe ===${NC}"
run_test sh test_ready_ok.sh
run_test py test_ready_503.py
run_test sh test_ready_memory.sh

echo -e "\n${BOLD}${YELLOW}=== E2E Scaled Cluster (3-Node Grid) ===${NC}"
run_test py test_scaled_cluster_e2e.py

docker rm -f $(docker ps -aq --filter "label=$GRID_LABEL") 2>/dev/null || true
docker network rm "$GRID_NET" >/dev/null 2>&1 || true

echo -e "\n${BOLD}====================================================${NC}"
echo -e "${GREEN}  PASSED: $PASSED${NC}   ${RED}FAILED: $FAILED${NC}"
if [ $FAILED -ne 0 ]; then
    echo -e "${RED}  Failed: ${FAILED_NAMES[*]}${NC}"
    echo -e "${BOLD}====================================================${NC}"
    exit 1
fi
echo -e "${GREEN}  ✅ v1.5.0 Distributed Grid suite is green${NC}"
echo -e "${BOLD}====================================================${NC}"
