#!/bin/bash
# =============================================================================
# Story 3.1 - Concrete opt-in bootstrap, SHM guard & SIGTERM teardown.
#
# T3.1.1  Disabled by default: no open()/mmap() of concrete.data at all.
# T3.1.2  Existing slab with size != 4096 is rejected: non-zero exit + stderr.
# T3.1.3  Enabled: slab created/mapped (4096 B, PROT_READ|PROT_WRITE, MAP_SHARED)
#         and SIGTERM performs msync(4096, MS_SYNC) then munmap(4096).
# =============================================================================
set -uo pipefail

source "$(dirname "$0")/lib.sh"

# -----------------------------------------------------------------------------
# T3.1.1 - Disabled bridge is zero-cost.
# -----------------------------------------------------------------------------
test_disabled_zero_cost() {
    new_workdir
    compose_up_detached "$STRACE_IMAGE" 0 \
        "strace -f -e trace=open,openat,mmap -o /trace/trace.txt /app/micro-pubsub" \
        || fail "T3.1.1 could not start engine"
    wait_live || fail "T3.1.1 engine did not become live"
    stop_engine || fail "T3.1.1 engine did not exit after SIGTERM"

    local trace="$WORK/trace/trace.txt"
    [ -s "$trace" ] || fail "T3.1.1 strace produced no trace"
    if grep -q "concrete.data" "$trace"; then
        fail "T3.1.1 disabled bridge opened concrete.data"
    fi
    if [ -e "$WORK/shm/concrete.data" ]; then
        fail "T3.1.1 disabled bridge created concrete.data"
    fi
    echo "[PASS] T3.1.1 disabled bridge is zero-cost (no concrete.data open/mmap)"
}

# -----------------------------------------------------------------------------
# T3.1.2 - Wrong-size slab is rejected by the guard.
# -----------------------------------------------------------------------------
test_shm_guard() {
    new_workdir
    head -c 100 /dev/zero > "$WORK/shm/concrete.data"
    local out rc
    out=$(compose_up_foreground "$IMAGE" 1)
    rc=$?
    [ "$rc" -ne 0 ] || fail "T3.1.2 engine accepted a 100-byte slab"
    echo "$out" | grep -q "concrete SHM size mismatch" \
        || fail "T3.1.2 missing size-mismatch diagnostic on stderr"
    [ "$(stat -c%s "$WORK/shm/concrete.data")" -eq 100 ] \
        || fail "T3.1.2 guard mutated the rejected slab"
    echo "[PASS] T3.1.2 wrong-size slab rejected with diagnostic (exit $rc)"
}

# -----------------------------------------------------------------------------
# T3.1.3 - Enabled boot maps the slab; SIGTERM flushes and unmaps it.
# -----------------------------------------------------------------------------
test_enabled_teardown() {
    new_workdir
    compose_up_detached "$STRACE_IMAGE" 1 \
        "strace -f -e trace=open,openat,mmap,msync,munmap -o /trace/trace.txt /app/micro-pubsub" \
        || fail "T3.1.3 could not start engine"
    wait_live || fail "T3.1.3 engine did not become live"
    stop_engine || fail "T3.1.3 engine did not exit after SIGTERM"

    local trace="$WORK/trace/trace.txt" norm="$WORK/trace/normalized.txt"
    [ -s "$trace" ] || fail "T3.1.3 strace produced no trace"
    sed -E 's/[[:space:]]+=/ =/g' "$trace" > "$norm"

    grep -q "concrete.data" "$norm" \
        || fail "T3.1.3 enabled bridge never opened concrete.data"
    [ -e "$WORK/shm/concrete.data" ] || fail "T3.1.3 concrete.data was not created"
    [ "$(stat -c%s "$WORK/shm/concrete.data")" -eq "$SLAB_SIZE" ] \
        || fail "T3.1.3 slab is not $SLAB_SIZE bytes"

    local shm_fd
    shm_fd=$(grep -E 'open\("/dev/shm/concrete.data"' "$norm" \
        | grep -oE '= [0-9]+$' | grep -oE '[0-9]+' | head -1)
    [ -n "$shm_fd" ] || fail "T3.1.3 no successful open of concrete.data"
    grep -qF "mmap(NULL, $SLAB_SIZE, PROT_READ|PROT_WRITE, MAP_SHARED, $shm_fd, 0)" "$norm" \
        || fail "T3.1.3 no RW shared mmap of the slab (fd $shm_fd)"

    local munmap_line addr msync_line msync_ln munmap_ln
    munmap_line=$(grep -E "munmap\(0x[0-9a-f]+, $SLAB_SIZE\) = 0" "$norm" | head -1 || true)
    [ -n "$munmap_line" ] || fail "T3.1.3 no munmap(addr, $SLAB_SIZE) = 0"
    addr=$(echo "$munmap_line" | grep -oE '0x[0-9a-f]+' | head -1)

    msync_line=$(grep -F "msync($addr, $SLAB_SIZE, MS_SYNC) = 0" "$norm" | head -1 || true)
    [ -n "$msync_line" ] || fail "T3.1.3 no msync($addr, $SLAB_SIZE, MS_SYNC) = 0"
    msync_ln=$(grep -nF "msync($addr, $SLAB_SIZE, MS_SYNC) = 0" "$norm" | head -1 | cut -d: -f1)
    munmap_ln=$(grep -nF "munmap($addr, $SLAB_SIZE) = 0" "$norm" | head -1 | cut -d: -f1)
    [ "$msync_ln" -lt "$munmap_ln" ] \
        || fail "T3.1.3 munmap must follow msync (msync@$msync_ln, munmap@$munmap_ln)"

    echo "[PASS] T3.1.3 slab mapped RW-shared; msync($addr, $SLAB_SIZE) then munmap($addr, $SLAB_SIZE)"
}

test_disabled_zero_cost
test_shm_guard
test_enabled_teardown
