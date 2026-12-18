#!/bin/bash
# =============================================================================
# Story 3.3 - Stabilized zero-copy SHM state reader.
#
# T3.3.1  GET /state/<block> returns the exact 64 B slab block (Content-Length
#         64) while GET /stats still routes to the JSON stats handler.
# T3.3.2  Block 0, > 63, non-numeric and trailing-garbage ids answer 400;
#         an untouched block reads back as 64 zero bytes.
# T3.3.3  Disabled bridge answers 503 without touching the slab.
# =============================================================================
set -uo pipefail

source "$(dirname "$0")/lib.sh"

STATUS=""

get_state() { # $1 = block id (raw path segment)
    curl -s -D "$WORK/hdrs" -o "$WORK/body" \
        "http://127.0.0.1:$(engine_port)/state/$1"
    STATUS=$(head -1 "$WORK/hdrs" | tr -d '\r' | awk '{print $2}')
}

content_length() {
    grep -i '^Content-Length:' "$WORK/hdrs" | tr -d '\r' | awk '{print $2}'
}

# -----------------------------------------------------------------------------
# T3.3.1 - Block read matches the slab; /state vs /stats disambiguation.
# -----------------------------------------------------------------------------
test_state_read_and_stats() {
    new_workdir
    compose_up_detached "$IMAGE" 1 "/app/micro-pubsub" \
        || fail "T3.3.1 could not start engine"
    wait_live || fail "T3.3.1 engine did not become live"

    curl -fsS -o /dev/null -X POST -H 'X-Concrete-Block: 5' \
        --data-binary 'STATE-5' "http://127.0.0.1:$(engine_port)/pub/state" \
        || fail "T3.3.1 egress publish failed"

    get_state 5
    [ "$STATUS" = "200" ] || fail "T3.3.1 /state/5 answered $STATUS"
    [ "$(content_length)" = "64" ] \
        || fail "T3.3.1 Content-Length is '$(content_length)', expected 64"
    [ "$(stat -c%s "$WORK/body")" -eq 64 ] \
        || fail "T3.3.1 body is not 64 bytes"
    dd if="$WORK/shm/concrete.data" bs=64 skip=5 count=1 status=none \
        of="$WORK/block5"
    cmp "$WORK/block5" "$WORK/body" \
        || fail "T3.3.1 /state/5 body differs from the slab block"

    curl -s -o "$WORK/stats" "http://127.0.0.1:$(engine_port)/stats"
    [ "$(head -c1 "$WORK/stats")" = "{" ] \
        || fail "T3.3.1 /stats no longer routes to the JSON handler"
    stop_engine || fail "T3.3.1 engine did not exit after SIGTERM"
    echo "[PASS] T3.3.1 /state/5 matches the slab; /stats stays JSON"
}

# -----------------------------------------------------------------------------
# T3.3.2 - Block bounds, malformed ids and an untouched block.
# -----------------------------------------------------------------------------
test_state_guards() {
    new_workdir
    compose_up_detached "$IMAGE" 1 "/app/micro-pubsub" \
        || fail "T3.3.2 could not start engine"
    wait_live || fail "T3.3.2 engine did not become live"

    local bad
    for bad in 0 64 abc 5x; do
        get_state "$bad"
        [ "$STATUS" = "400" ] \
            || fail "T3.3.2 /state/$bad answered $STATUS, expected 400"
    done

    get_state 63
    [ "$STATUS" = "200" ] || fail "T3.3.2 /state/63 answered $STATUS"
    [ "$(stat -c%s "$WORK/body")" -eq 64 ] \
        || fail "T3.3.2 untouched block is not 64 bytes"
    cmp <(head -c 64 /dev/zero) "$WORK/body" \
        || fail "T3.3.2 untouched block is not zeroed"

    stop_engine || fail "T3.3.2 engine did not exit after SIGTERM"
    echo "[PASS] T3.3.2 blocks 0/>63/malformed rejected; block 63 reads zeros"
}

# -----------------------------------------------------------------------------
# T3.3.3 - Disabled bridge answers 503.
# -----------------------------------------------------------------------------
test_state_disabled() {
    new_workdir
    compose_up_detached "$IMAGE" 0 "/app/micro-pubsub" \
        || fail "T3.3.3 could not start engine"
    wait_live || fail "T3.3.3 engine did not become live"
    get_state 5
    [ "$STATUS" = "503" ] || fail "T3.3.3 disabled /state/5 answered $STATUS"
    stop_engine || fail "T3.3.3 engine did not exit after SIGTERM"
    echo "[PASS] T3.3.3 disabled bridge answers 503"
}

test_state_read_and_stats
test_state_guards
test_state_disabled
