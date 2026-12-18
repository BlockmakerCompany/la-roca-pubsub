#!/bin/bash
# =============================================================================
# T5.2.1 - Microsecond SIGTERM fast-drain broadcast.
#
# Node 1 receives SIGTERM while its 2 s TCP drain runs. Node 0 must observe
# `"draining"` in /meta almost immediately (Concrete SHM), long before UDP
# gossip would time out, and must stop issuing 307 redirects to Node 1.
# =============================================================================
set -uo pipefail

source "$(dirname "$0")/lib.sh"

test_fast_drain() {
    new_workdir
    export ROCK_CONCRETE_GRID_MS=10 ROCK_CONCRETE_INGRESS_TOPIC=state_feed
    up node0 node1 || fail "T5.2.1 could not start nodes"
    wait_live node0 || fail "T5.2.1 node0 not live"
    wait_live node1 || fail "T5.2.1 node1 not live"

    for _ in $(seq 1 250); do
        meta node0 | grep -q '"id":1' && break
        sleep 0.02
    done
    meta node0 | grep -q '"id":1' || fail "T5.2.1 node1 never appeared in /meta"

    kill_node node1 TERM
    local start found elapsed
    start=$(date +%s%N)
    found=0
    for _ in $(seq 1 250); do
        if meta node0 | grep -qE '"id":1,[^}]*"draining"'; then
            found=1
            break
        fi
    done
    elapsed=$(( ($(date +%s%N) - start) / 1000000 ))
    [ "$found" = 1 ] || fail "T5.2.1 node1 never reported as draining"
    [ "$elapsed" -lt 250 ] \
        || fail "T5.2.1 convergence took ${elapsed}ms (expected < 250ms)"

    local location
    location=$(curl -s -D - -o /dev/null -X POST -H 'X-Roca-Key: Ftest' \
        --data-binary x "http://127.0.0.1:$(node_port node0)/pub/orders" \
        | tr -d '\r' | awk '/^Location:/{print $2}')
    case "$location" in
        *10.10.0.11*) fail "T5.2.1 node0 still redirects to draining node1" ;;
    esac
    echo "[PASS] T5.2.1 node1 draining observed in ${elapsed}ms; no 307 to node1"
}

test_fast_drain
