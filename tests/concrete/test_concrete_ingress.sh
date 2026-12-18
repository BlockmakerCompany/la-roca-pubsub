#!/bin/bash
# =============================================================================
# Story 3.4 - State-to-Stream L1 AVX2 shadow diff scanner via timerfd.
#
# T3.4.1  Anti-echo: a publish through /pub with X-Concrete-Block writes both
#         SHM and shadow, so the scanner emits NO stream event.
# T3.4.2  An external slab mutation (a "remote Concrete node" writing the
#         mapped file) is streamed exactly once as its 64-byte snapshot, and
#         SIGTERM with the timerfd armed exits 0 (drain exclusion).
# T3.4.3  Without ROCK_CONCRETE_INGRESS_TOPIC no timerfd is armed and no stream
#         topic is created.
# =============================================================================
set -uo pipefail

source "$(dirname "$0")/lib.sh"

INGRESS_TOPIC=state_feed
INGRESS_LOG=""

claim_seq() {
    od -An -tu8 -N 8 "$INGRESS_LOG" | tr -d ' '
}

wait_claim() { # $1 = target claim
    for _ in $(seq 1 100); do
        [ "$(claim_seq)" -ge "$1" ] && return 0
        sleep 0.05
    done
    return 1
}

write_block() { # $1 = block, $2 = ASCII payload (zero-padded to 64 B)
    python3 - "$WORK/shm/concrete.data" "$1" "$2" <<'PY'
import sys
path, block, payload = sys.argv[1], int(sys.argv[2]), sys.argv[3].encode()
data = payload[:64].ljust(64, b"\0")
with open(path, "r+b") as handle:
    handle.seek(block * 64)
    handle.write(data)
PY
}

# -----------------------------------------------------------------------------
# T3.4.1 + T3.4.2 - Anti-echo, external diff streaming, drain exclusion.
# -----------------------------------------------------------------------------
test_shadow_diff() {
    new_workdir
    INGRESS_LOG="$WORK/topics/$INGRESS_TOPIC.log"
    ROCK_CONCRETE_INGRESS_TOPIC=$INGRESS_TOPIC \
        compose_up_detached "$IMAGE" 1 "/app/micro-pubsub" \
        || fail "T3.4.1 could not start engine"
    wait_live || fail "T3.4.1 engine did not become live"
    [ -e "$INGRESS_LOG" ] || fail "T3.4.1 ingress topic was not provisioned"

    # Anti-echo: our own egress updates SHM and shadow together.
    curl -fsS -o /dev/null -X POST -H 'X-Concrete-Block: 5' \
        --data-binary 'EGRESS-5' "http://127.0.0.1:$(engine_port)/pub/orders" \
        || fail "T3.4.1 egress publish failed"
    sleep 0.2
    [ "$(claim_seq)" -eq 0 ] \
        || fail "T3.4.1 anti-echo: own egress was re-emitted (claim $(claim_seq))"
    echo "[PASS] T3.4.1 own egress is not re-emitted as a stream event"

    # External mutation: the mapped file is written by an outside process.
    write_block 9 'REMOTE-9'
    wait_claim 1 || fail "T3.4.2 external block change was not streamed"
    [ "$(claim_seq)" -eq 1 ] \
        || fail "T3.4.2 expected exactly one event, got $(claim_seq)"

    curl -s -o "$WORK/msg0" \
        "http://127.0.0.1:$(engine_port)/sub/$INGRESS_TOPIC/0"
    printf 'REMOTE-9' | dd of="$WORK/expected" bs=64 conv=sync status=none
    cmp "$WORK/expected" "$WORK/msg0" \
        || fail "T3.4.2 streamed snapshot differs from the external state"

    # SIGTERM with the timer armed: drain must skip the timerfd and exit 0.
    stop_engine || fail "T3.4.2 engine did not exit after SIGTERM"
    [ "$(docker inspect -f '{{.State.ExitCode}}' "$CONTAINER" 2>/dev/null)" = "0" ] \
        || fail "T3.4.2 engine did not exit cleanly with the timer armed"
    echo "[PASS] T3.4.2 external diff streamed once; clean SIGTERM with timer armed"
}

# -----------------------------------------------------------------------------
# T3.4.3 - No ingress topic: the scanner stays fully idle.
# -----------------------------------------------------------------------------
test_ingress_idle() {
    new_workdir
    compose_up_detached "$IMAGE" 1 "/app/micro-pubsub" \
        || fail "T3.4.3 could not start engine"
    wait_live || fail "T3.4.3 engine did not become live"
    [ ! -e "$WORK/topics/$INGRESS_TOPIC.log" ] \
        || fail "T3.4.3 stream topic created without configuration"
    write_block 3 'NO-TIMER'
    sleep 0.2
    [ ! -e "$WORK/topics/$INGRESS_TOPIC.log" ] \
        || fail "T3.4.3 scanner ran without a configured topic"
    stop_engine || fail "T3.4.3 engine did not exit after SIGTERM"
    echo "[PASS] T3.4.3 ingress idle without ROCK_CONCRETE_INGRESS_TOPIC"
}

test_shadow_diff
test_ingress_idle
