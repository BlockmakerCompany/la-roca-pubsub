#!/bin/bash
# =============================================================================
# T5.3.1 - Zero-DNS SHM peer auto-discovery.
#
# Three La Roca nodes share only the Concrete slab (no ROCK_PEERS, no mesh DNS
# inside La Roca). Each must discover the others' IP/port in GET /meta, and a
# fourth node started later must join the view automatically.
# =============================================================================
set -uo pipefail

source "$(dirname "$0")/lib.sh"

wait_ids() { # $1 = compact expected grep -E pattern
    local pattern=$1
    for _ in $(seq 1 300); do
        meta node0 | grep -qE "$pattern" && return 0
        sleep 0.02
    done
    return 1
}

test_zero_dns() {
    new_workdir
    export ROCK_CONCRETE_GRID_MS=10
    up node0 node1 node2 || fail "T5.3.1 could not start nodes"
    wait_live node0 || fail "T5.3.1 node0 not live"
    wait_live node1 || fail "T5.3.1 node1 not live"
    wait_live node2 || fail "T5.3.1 node2 not live"

    wait_ids '"id":1,.*"ip":"10.10.0.11".*"id":2,.*"ip":"10.10.0.12"' \
        || fail "T5.3.1 nodes 1 and 2 not discovered from SHM: $(meta node0)"

    up node3 || fail "T5.3.1 could not start node3"
    wait_live node3 || fail "T5.3.1 node3 not live"
    wait_ids '"id":3,.*"ip":"10.10.0.13"' \
        || fail "T5.3.1 node3 did not join automatically: $(meta node0)"

    echo "[PASS] T5.3.1 nodes 1-3 discovered from SHM with zero static peers"
}

test_zero_dns
