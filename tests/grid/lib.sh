#!/bin/bash
# =============================================================================
# Shared harness for the v1.5.0 Distributed Grid integration suites.
# All long-lived processes run inside Docker with the project label. Host
# processes are short-lived clients (curl/python) only.
# =============================================================================
set -euo pipefail

GRID_IMAGE="${GRID_IMAGE:-la-roca-pubsub:1.5.0-test}"
GRID_NET="${GRID_NET:-laroca-grid-test}"
GRID_LABEL="project=laroca-test"
GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'

grid_cleanup() {
    docker rm -f $(docker ps -aq --filter "label=$GRID_LABEL") 2>/dev/null || true
    docker network rm "$GRID_NET" >/dev/null 2>&1 || true
}

grid_build() {
    if [ "${GRID_SKIP_BUILD:-0}" = "1" ] \
        && docker image inspect "$GRID_IMAGE" >/dev/null 2>&1; then
        return 0
    fi
    docker build -q -t "$GRID_IMAGE" . >/dev/null
}

grid_net() {
    docker network rm "$GRID_NET" >/dev/null 2>&1 || true
    if [ $# -ge 1 ]; then
        docker network create --subnet "$1" "$GRID_NET" >/dev/null
    else
        docker network create "$GRID_NET" >/dev/null
    fi
}

grid_start_node() {
    local name=$1; shift
    docker run -d --rm --label "$GRID_LABEL" --network "$GRID_NET" \
        --name "$name" -p 127.0.0.1:0:8080 -p 127.0.0.1:0:8081/udp \
        "$@" "$GRID_IMAGE" >/dev/null
}

grid_tcp_port() {
    docker port "$1" 8080/tcp | head -1 | awk -F: '{print $NF}'
}

grid_udp_port() {
    docker port "$1" 8081/udp | head -1 | awk -F: '{print $NF}'
}

grid_node_ip() {
    docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$1"
}

grid_wait_tcp() {
    local name=$1 port i
    port=$(grid_tcp_port "$name")
    for i in $(seq 1 60); do
        if curl -fsS -o /dev/null "http://127.0.0.1:$port/live" 2>/dev/null; then
            return 0
        fi
        sleep 0.1
    done
    echo -e "${RED}[FAIL]${NC} node $name did not become ready"
    docker logs "$name" 2>&1 | tail -20 || true
    return 1
}

grid_meta() {
    curl -fsS "http://127.0.0.1:$(grid_tcp_port "$1")/meta"
}

grid_assert_contains() {
    local haystack=$1 needle=$2 label=$3
    if [[ "$haystack" == *"$needle"* ]]; then
        echo -e "${GREEN}[PASS]${NC} $label"
    else
        echo -e "${RED}[FAIL]${NC} $label"
        echo "       expected substring: $needle"
        echo "       got: $haystack"
        exit 1
    fi
}

grid_assert_eq() {
    local actual=$1 expected=$2 label=$3
    if [ "$actual" = "$expected" ]; then
        echo -e "${GREEN}[PASS]${NC} $label"
    else
        echo -e "${RED}[FAIL]${NC} $label (expected '$expected', got '$actual')"
        exit 1
    fi
}
