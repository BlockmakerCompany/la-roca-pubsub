#!/bin/bash
# =============================================================================
# Story 3.2 - Stream-to-State SHM egress.
#
# T3.2.1  X-Concrete-Block on /pub and /mpub materializes the payload (64 B,
#         zero-padded), mirrors the shadow, sets the dirty bit and sends the
#         MSG_DONTWAIT wake-up to 127.0.0.1:(CONCRETE_PORT + 1).
# T3.2.2  Block 0 guillotine and malformed values answer 400 without touching
#         block 0 metadata; absent header publishes normally.
# T3.2.3  CONCRETE_PORT selects the wake-up destination (PORT + 1).
# T3.2.4  Disabled bridge ignores X-Concrete-Block: no slab, no sendto.
# =============================================================================
set -uo pipefail

source "$(dirname "$0")/lib.sh"

dirty_hex() {
    od -An -tx8 -j 8 -N 8 "$WORK/shm/concrete.data" | tr -d ' '
}

assert_block() { # $1 = block id, $2 = expected ASCII payload
    local block=$1 expect=$2
    dd if="$WORK/shm/concrete.data" bs=64 skip="$block" count=1 status=none \
        of="$WORK/got.bin"
    printf '%s' "$expect" | dd of="$WORK/exp.bin" bs=64 conv=sync status=none
    cmp "$WORK/exp.bin" "$WORK/got.bin" \
        || fail "block $block mismatch: $(od -An -c "$WORK/got.bin" | head -2)"
}

assert_block0_metadata_intact() {
    local first8
    first8=$(od -An -tx8 -N 8 "$WORK/shm/concrete.data" | tr -d ' ')
    [ "$first8" = "0000000000000000" ] \
        || fail "block 0 bytes 0..7 were modified ($first8)"
}

# -----------------------------------------------------------------------------
# T3.2.1 - Egress materialization, dirty bitmap and wake-up datagram.
# -----------------------------------------------------------------------------
test_egress_materialization() {
    new_workdir
    compose_up_detached "$STRACE_IMAGE" 1 \
        "strace -f -e trace=sendto -o /trace/trace.txt /app/micro-pubsub" \
        || fail "T3.2.1 could not start engine"
    wait_live || fail "T3.2.1 engine did not become live"
    local port
    port=$(engine_port)

    curl -fsS -o /dev/null -X POST -H 'X-Concrete-Block: 5' \
        --data-binary 'STATE-5' "http://127.0.0.1:$port/pub/egress" \
        || fail "T3.2.1 /pub with block failed"

    head -c 100 /dev/zero | tr '\0' 'A' > "$WORK/payload100"
    curl -fsS -o /dev/null -X POST -H 'X-Concrete-Block: 6' \
        --data-binary @"$WORK/payload100" "http://127.0.0.1:$port/pub/egress" \
        || fail "T3.2.1 100-byte /pub failed"

    printf 'L1\nL2\n' | curl -fsS -o /dev/null -X POST -H 'X-Concrete-Block: 7' \
        --data-binary @- "http://127.0.0.1:$port/mpub/egress" \
        || fail "T3.2.1 /mpub with block failed"

    assert_block 5 'STATE-5'
    assert_block 6 "$(printf 'A%.0s' $(seq 1 64))"
    assert_block 7 'L2'          # last published line wins the block
    [ "$(dirty_hex)" = "00000000000000e0" ] \
        || fail "dirty bitmap is $(dirty_hex), expected bits 5,6,7"
    assert_block0_metadata_intact

    stop_engine || fail "T3.2.1 engine did not exit after SIGTERM"
    grep -qE 'sendto\(.*MSG_DONTWAIT.*htons\(9091\).*127\.0\.0\.1.*16\)' \
        "$WORK/trace/trace.txt" \
        || fail "T3.2.1 no MSG_DONTWAIT wake-up to 127.0.0.1:9091 in trace"
    echo "[PASS] T3.2.1 egress materialization + dirty bit + wake-up :9091"
}

# -----------------------------------------------------------------------------
# T3.2.2 - Block 0 guillotine and malformed values.
# -----------------------------------------------------------------------------
test_block_guards() {
    new_workdir
    compose_up_detached "$IMAGE" 1 "/app/micro-pubsub" \
        || fail "T3.2.2 could not start engine"
    wait_live || fail "T3.2.2 engine did not become live"

    local code
    for bad in 0 64 abc -1; do
        code=$(http_status POST /pub/guards -H "X-Concrete-Block: $bad" \
            --data-binary 'x')
        [ "$code" = "400" ] || fail "T3.2.2 block '$bad' answered $code, expected 400"
    done
    code=$(http_status POST /pub/guards --data-binary 'no-header')
    [ "$code" = "200" ] || fail "T3.2.2 headerless publish answered $code"
    code=$(http_status POST /pub/guards -H 'X-Concrete-Block: 63' \
        --data-binary 'OK63')
    [ "$code" = "200" ] || fail "T3.2.2 block 63 answered $code"

    assert_block 63 'OK63'
    [ "$(dirty_hex)" = "8000000000000000" ] \
        || fail "dirty bitmap is $(dirty_hex), expected only bit 63"
    assert_block0_metadata_intact
    stop_engine || fail "T3.2.2 engine did not exit after SIGTERM"
    echo "[PASS] T3.2.2 blocks 0/>63/malformed rejected; block 63 materialized"
}

# -----------------------------------------------------------------------------
# T3.2.3 - CONCRETE_PORT drives the wake-up destination.
# -----------------------------------------------------------------------------
test_custom_port() {
    new_workdir
    CONCRETE_PORT=9190 compose_up_detached "$STRACE_IMAGE" 1 \
        "strace -f -e trace=sendto -o /trace/trace.txt /app/micro-pubsub" \
        || fail "T3.2.3 could not start engine"
    wait_live || fail "T3.2.3 engine did not become live"
    local port
    port=$(engine_port)
    curl -fsS -o /dev/null -X POST -H 'X-Concrete-Block: 1' \
        --data-binary 'PORT' "http://127.0.0.1:$port/pub/port" \
        || fail "T3.2.3 publish failed"
    stop_engine || fail "T3.2.3 engine did not exit after SIGTERM"
    grep -qE 'sendto\(.*htons\(9191\).*127\.0\.0\.1.*16\)' \
        "$WORK/trace/trace.txt" \
        || fail "T3.2.3 no wake-up to 127.0.0.1:9191 (CONCRETE_PORT=9190)"
    echo "[PASS] T3.2.3 CONCRETE_PORT=9190 -> wake-up :9191"
}

# -----------------------------------------------------------------------------
# T3.2.4 - Disabled bridge ignores the block header.
# -----------------------------------------------------------------------------
test_disabled_ignores_block() {
    new_workdir
    compose_up_detached "$STRACE_IMAGE" 0 \
        "strace -f -e trace=sendto -o /trace/trace.txt /app/micro-pubsub" \
        || fail "T3.2.4 could not start engine"
    wait_live || fail "T3.2.4 engine did not become live"
    local code
    code=$(http_status POST /pub/ignored -H 'X-Concrete-Block: 5' \
        --data-binary 'state')
    [ "$code" = "200" ] || fail "T3.2.4 disabled publish answered $code"
    [ ! -e "$WORK/shm/concrete.data" ] \
        || fail "T3.2.4 disabled bridge created concrete.data"
    stop_engine || fail "T3.2.4 engine did not exit after SIGTERM"
    if grep -q "sendto" "$WORK/trace/trace.txt"; then
        fail "T3.2.4 disabled bridge sent a wake-up datagram"
    fi
    echo "[PASS] T3.2.4 disabled bridge ignores X-Concrete-Block"
}

test_egress_materialization
test_block_guards
test_custom_port
test_disabled_ignores_block
