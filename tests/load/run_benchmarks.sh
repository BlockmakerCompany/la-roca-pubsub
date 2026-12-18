#!/bin/bash
# =============================================================================
# Load / benchmark suite for La Roca Micro-PubSub.
#
# Runs reproducible throughput + latency scenarios against the engine inside
# Docker (project name `laroca-bench`) and, when the scenario asks for it, the
# real Concrete sidecar sharing the same /dev/shm slab.
#
#   ./tests/load/run_benchmarks.sh                 # full suite, 3 runs each
#   BENCH_REPEAT=1 BENCH_DURATION=5 ./tests/load/run_benchmarks.sh
#   BENCH_SCENARIOS=standalone-pub,concrete-pub ./tests/load/run_benchmarks.sh
#
# Results (JSON + logs + hardware fingerprint) land in
# tests/load/results/<UTC timestamp>/ and a Markdown summary is generated.
# =============================================================================
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
cd "$ROOT"

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; NC='\033[0m'

COMPOSE=(docker compose -p laroca-bench -f tests/load/docker-compose.bench.yml)
ENGINE_IMAGE=${ENGINE_IMAGE:-la-roca-pubsub:bench}
WORKERS_IMAGE=${WORKERS_IMAGE:-la-roca-pubsub:bench-workers}
CONCRETE_IMAGE=${CONCRETE_IMAGE:-blockmaker/concrete:v2.0.0}

DURATION=${BENCH_DURATION:-5}
WARMUP=${BENCH_WARMUP:-1}
CONNS=${BENCH_CONNS:-100}
REPEAT=${BENCH_REPEAT:-3}
PAYLOAD=${BENCH_PAYLOAD:-64}
BATCH=${BENCH_BATCH:-64}
PRELOAD=${BENCH_PRELOAD:-100000}
INGRESS_RATE=${BENCH_INGRESS_RATE:-2000}
INGRESS_RATES=${BENCH_INGRESS_RATES:-2000 20000}
INGRESS_SECONDS=${BENCH_INGRESS_SECONDS:-5}
# Five-second windows per run: sustained one-shot connection load degrades on
# shared hosts (client-side netpoll/ephemeral-port limits, see BENCHMARK.md).
# The ring is sized so three repeats fit without draining between runs.
BURST_SLOTS=${BENCH_BURST_SLOTS:-2097152}
MPUB_BATCH=${BENCH_MPUB_BATCH:-32}
# container = short-lived client sharing the engine's netns (loopback only,
# no host DNAT/conntrack); host = client on the host against the published port.
CLIENT_MODE=${BENCH_CLIENT_MODE:-container}
CLIENT_IMAGE=${BENCH_CLIENT_IMAGE:-alpine:latest}
SCENARIOS=${BENCH_SCENARIOS:-all}

RESULTS=${RESULTS_DIR:-$ROOT/tests/load/results/$(date -u +%Y%m%dT%H%M%SZ)}
# Ring buffers live on tmpfs: the benchmark measures CPU/engine work, not the
# host disk writeback that a bind-mounted data dir would inject.
WORK=$(mktemp -d /dev/shm/laroca-bench.XXXXXX)
LOADGEN=${LOADGEN_BIN:-/tmp/opencode/laroca-loadgen}

PASSED=0
FAILED=0
FAILED_NAMES=()

mkdir -p "$RESULTS"

cleanup() {
    "${COMPOSE[@]}" down -v --remove-orphans >/dev/null 2>&1 || true
}
trap 'cleanup; rm -rf "$WORK"' EXIT
# Preventive sweep against leftovers from an interrupted shell.
cleanup

# -----------------------------------------------------------------------------
# Helpers
# -----------------------------------------------------------------------------
should_run() {
    [ "$SCENARIOS" = "all" ] && return 0
    [[ ",$SCENARIOS," == *",$1,"* ]]
}

run_scenario() {
    local name=$1
    shift
    if ! should_run "$name"; then
        return 0
    fi
    echo -e "\n${BOLD}${BLUE}=== ${name} ===${NC}"
    cleanup
    if "$@"; then
        PASSED=$((PASSED + 1))
    else
        FAILED=$((FAILED + 1))
        FAILED_NAMES+=("$name")
        echo -e "${RED}  scenario ${name} FAILED${NC}"
    fi
    cleanup
}

fresh_dirs() {
    rm -rf "$WORK/topics" "$WORK/shm"
    mkdir -p "$WORK/topics" "$WORK/shm"
    chmod 777 "$WORK/shm"
}

precreate_slab() {
    truncate -s 4096 "$WORK/shm/concrete.data"
    chmod 666 "$WORK/shm/concrete.data"
}

compose_up() { # service names...
    env ENGINE_IMAGE="$ENGINE_IMAGE" WORKERS_IMAGE="$WORKERS_IMAGE" \
        CONCRETE_IMAGE="$CONCRETE_IMAGE" \
        TOPICS_DIR="$WORK/topics" SHM_DIR="$WORK/shm" \
        HOST_UID="$(id -u)" HOST_GID="$(id -g)" \
        "${COMPOSE[@]}" up -d "$@" >/dev/null
}

service_port() { # service name
    "${COMPOSE[@]}" port "$1" 8080 | awk -F: '{print $NF}'
}

service_container() { # service name -> container name (for shared netns clients)
    case "$1" in
        engine)         echo "laroca-bench-engine" ;;
        engine-workers) echo "laroca-bench-engine-workers" ;;
        *)              echo "$1" ;;
    esac
}

wait_ready() { # service name
    local svc=$1 port
    port=$(service_port "$svc")
    for _ in $(seq 1 200); do
        if curl -fsS -o /dev/null "http://127.0.0.1:$port/ready" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    echo -e "${RED}  ${svc} did not become ready${NC}"
    "${COMPOSE[@]}" logs --no-color "$svc" 2>&1 | tail -20
    return 1
}

concrete_alive() {
    [ "$(docker inspect -f '{{.State.Running}}' laroca-bench-concrete 2>/dev/null)" = "true" ]
}

run_client() { # service label json-file loadgen flags...
    local svc=$1 label=$2 json=$3
    shift 3
    local json_path=""
    [ -n "$json" ] && json_path="$RESULTS/$json"
    if [ "$CLIENT_MODE" = "container" ]; then
        # Short-lived client sharing the engine's netns: loopback only, so no
        # host DNAT/conntrack and no ephemeral-port ceiling.
        [ -n "$json" ] && json_path="/results/$json"
        docker run --rm --network "container:$(service_container "$svc")" \
            --user "$(id -u):$(id -g)" \
            -v "$LOADGEN:/loadgen:ro" -v "$RESULTS:/results" \
            "$CLIENT_IMAGE" /loadgen -label "$label" -addr 127.0.0.1:8080 \
            ${json:+-json "$json_path"} "$@"
    else
        local port
        port=$(service_port "$svc")
        "$LOADGEN" -label "$label" -addr "127.0.0.1:$port" \
            ${json:+-json "$json_path"} "$@"
    fi
}

run_load() { # label service loadgen flags...
    local label=$1 svc=$2
    shift 2
    echo -e "${YELLOW}  ▶ ${label}${NC}"
    run_client "$svc" "$label" "$label.json" \
        -duration "${DURATION}s" -warmup "${WARMUP}s" -conns "$CONNS" "$@" \
        | tee "$RESULTS/$label.log"
}

repeat_load() { # base-label service loadgen flags...
    local base=$1 svc=$2 r
    shift 2
    for r in $(seq 1 "$REPEAT"); do
        run_load "${base}-r${r}" "$svc" "$@" || true
    done
}

# -----------------------------------------------------------------------------
# Build
# -----------------------------------------------------------------------------
echo -e "${BOLD}Building engine and load generator...${NC}"
if [ "${SKIP_BUILD:-0}" != "1" ]; then
    docker build -q -t "$ENGINE_IMAGE" . >/dev/null || exit 1
    docker build -q --build-arg ENGINE_IMAGE="$ENGINE_IMAGE" \
        -f tests/scaling/Dockerfile.workers -t "$WORKERS_IMAGE" . >/dev/null || exit 1
fi
# The container client runs on Alpine: force a fully static binary.
CGO_ENABLED=0 go build -trimpath -o "$LOADGEN" tests/load/loadgen.go || exit 1

# -----------------------------------------------------------------------------
# Environment fingerprint (feeds the Hardware / Toolchain sections of BENCHMARK.md)
# -----------------------------------------------------------------------------
{
    echo "# Hardware fingerprint"
    echo
    echo '## lscpu'
    lscpu
    echo
    echo '## Memory'
    free -h
    echo
    echo '## Kernel'
    uname -a
    echo
    echo '## CPU governor'
    for p in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -r "$p" ] && echo "$p: $(cat "$p")"
    done | sort -u
} >"$RESULTS/hardware.txt"

{
    echo "# Toolchain fingerprint"
    echo
    echo "date_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "git_commit: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
    echo "git_dirty: $(git status --porcelain 2>/dev/null | wc -l) modified paths"
    echo "go: $(go version)"
    echo "nasm: $(nasm -v 2>/dev/null || echo unavailable)"
    echo "docker_client: $(docker version --format '{{.Client.Version}}' 2>/dev/null)"
    echo "docker_server: $(docker version --format '{{.Server.Version}}' 2>/dev/null)"
    echo "engine_image: $ENGINE_IMAGE"
    docker image inspect "$ENGINE_IMAGE" \
        --format 'engine_image_id: {{.Id}}{{println}}engine_image_created: {{.Created}}{{println}}engine_image_bytes: {{.Size}}' 2>/dev/null
    echo "workers_image: $WORKERS_IMAGE"
    echo "concrete_image: $CONCRETE_IMAGE"
    docker image inspect "$CONCRETE_IMAGE" --format 'concrete_image_id: {{.Id}}' 2>/dev/null
    echo "loadgen_sha256: $(sha256sum "$LOADGEN" | awk '{print $1}')"
} >"$RESULTS/toolchain.txt"

# -----------------------------------------------------------------------------
# Scenarios
# -----------------------------------------------------------------------------
scenario_standalone_pub() {
    fresh_dirs
    ROCK_MAX_MSGS=$BURST_SLOTS compose_up engine || return 1
    wait_ready engine || return 1
    repeat_load standalone-pub engine -mode pub -topic bench -payload "$PAYLOAD" \
       
}

scenario_standalone_mpub() {
    fresh_dirs
    ROCK_MAX_MSGS=$BURST_SLOTS compose_up engine || return 1
    wait_ready engine || return 1
    repeat_load standalone-mpub engine -mode mpub -topic bench \
        -payload "$PAYLOAD" -batch "$MPUB_BATCH"
}

scenario_standalone_batch() {
    fresh_dirs
    compose_up engine || return 1
    wait_ready engine || return 1
    run_client engine preload preload.json -mode preload -topic bench \
        -count "$PRELOAD" -batch "$BATCH" -payload "$PAYLOAD" \
        | tee "$RESULTS/preload.log" || return 1
    repeat_load standalone-batch engine -mode batch -topic bench \
        -batch "$BATCH" -seq-span "$((PRELOAD - BATCH))" -duration 5s
}

scenario_workers4_pub() {
    fresh_dirs
    ROCK_MAX_MSGS=$BURST_SLOTS compose_up engine-workers || return 1
    wait_ready engine-workers || return 1
    repeat_load workers4-pub engine-workers -mode pub -topic bench -payload "$PAYLOAD" \
       
}

scenario_concrete_pub() {
    fresh_dirs
    precreate_slab
    ROCK_MAX_MSGS=$BURST_SLOTS ROCK_CONCRETE_ENABLED=1 \
        compose_up engine concrete || return 1
    wait_ready engine || return 1
    concrete_alive || return 1
    repeat_load concrete-pub engine -mode pub -topic bench -payload "$PAYLOAD" \
        -block-min 1 -block-max 63
}

scenario_concrete_state() {
    fresh_dirs
    precreate_slab
    ROCK_CONCRETE_ENABLED=1 compose_up engine concrete || return 1
    wait_ready engine || return 1
    concrete_alive || return 1
    repeat_load concrete-state engine -mode state -block-min 1 -block-max 63 \
        -duration 5s
}

scenario_concrete_grid() {
    fresh_dirs
    precreate_slab
    ROCK_MAX_MSGS=$BURST_SLOTS ROCK_CONCRETE_ENABLED=1 ROCK_CONCRETE_GRID=1 \
        ROCK_NODE_ID=0 compose_up engine concrete || return 1
    wait_ready engine || return 1
    concrete_alive || return 1
    repeat_load concrete-grid-pub engine -mode pub -topic bench \
        -payload "$PAYLOAD" -block-min 1 -block-max 47
    repeat_load concrete-grid-meta engine -mode meta -duration 5s
}

scenario_concrete_ingress() {
    fresh_dirs
    precreate_slab
    ROCK_CONCRETE_ENABLED=1 ROCK_CONCRETE_INGRESS_TOPIC=state_feed \
        compose_up engine concrete || return 1
    wait_ready engine || return 1
    concrete_alive || return 1
    local port
    port=$(service_port engine)

    local topic_file=$WORK/topics/state_feed.log
    for _ in $(seq 1 100); do
        [ -f "$topic_file" ] && break
        sleep 0.1
    done
    if [ ! -f "$topic_file" ]; then
        echo -e "${RED}  ingress topic was not created${NC}"
        return 1
    fi

    local rate before after captured writes
    for rate in $INGRESS_RATES; do
        before=$(od -An -tu8 -N8 "$topic_file" | tr -d ' \n')
        "$LOADGEN" -label "concrete-ingress-writer-$rate" -mode slab \
            -slab "$WORK/shm/concrete.data" -block-min 1 -block-max 47 \
            -rate "$rate" -duration "${INGRESS_SECONDS}s" \
            -json "$RESULTS/concrete-ingress-writer-$rate.json" \
            | tee "$RESULTS/concrete-ingress-writer-$rate.log" || return 1
        sleep 1
        after=$(od -An -tu8 -N8 "$topic_file" | tr -d ' \n')
        captured=$((after - before))
        writes=$(python3 -c "import json;print(json.load(open('$RESULTS/concrete-ingress-writer-$rate.json'))['writes'])")

        python3 - "$RESULTS/concrete-ingress-$rate.json" "$rate" "$writes" \
            "$captured" "$INGRESS_SECONDS" <<'PY'
import json, sys
path, rate, writes, captured, secs = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), float(sys.argv[5])
ratio = (captured / writes) if writes else 0.0
json.dump({
    "label": f"concrete-ingress-{rate}",
    "mode": "slab-ingress",
    "target_rate": rate,
    "writes": writes,
    "captured": captured,
    "capture_ratio": round(ratio, 4),
    "duration_s": secs,
    "messages_per_s": round(captured / secs, 1),
}, open(path, "w"), indent=2)
print(f"ingress@{rate}/s: {captured}/{writes} external writes captured ({ratio*100:.1f}%)")
PY
    done

    # One ingress message must be a full 64-byte snapshot.
    curl -s "http://127.0.0.1:$port/sub/state_feed/0" | wc -c \
        >"$RESULTS/concrete-ingress-sample.txt"
}

# -----------------------------------------------------------------------------
# Run all selected scenarios
# -----------------------------------------------------------------------------
run_scenario standalone-pub    scenario_standalone_pub
run_scenario standalone-mpub   scenario_standalone_mpub
run_scenario standalone-batch  scenario_standalone_batch
run_scenario workers4-pub      scenario_workers4_pub
run_scenario concrete-pub      scenario_concrete_pub
run_scenario concrete-state    scenario_concrete_state
run_scenario concrete-grid     scenario_concrete_grid
run_scenario concrete-ingress  scenario_concrete_ingress

# -----------------------------------------------------------------------------
# Summary
# -----------------------------------------------------------------------------
python3 tests/load/summarize.py "$RESULTS" >"$RESULTS/summary.md" 2>/dev/null || true

echo -e "\n${BOLD}====================================================${NC}"
echo -e "${GREEN}  PASSED: $PASSED${NC}   ${RED}FAILED: $FAILED${NC}"
if [ "$FAILED" -ne 0 ]; then
    echo -e "${RED}  Failed: ${FAILED_NAMES[*]}${NC}"
fi
echo -e "  Results: $RESULTS"
echo -e "${BOLD}====================================================${NC}"
[ "$FAILED" -eq 0 ]
