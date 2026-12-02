#!/bin/bash
# T1.10.1 - SIGTERM terminates the engine with exit code 0, not 143/137.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.10.1 - Clean SIGTERM Exit${NC}"
grid_cleanup
grid_build
grid_net

# No --rm: the container must stay inspectable for `docker wait`.
docker run -d --label "$GRID_LABEL" --network "$GRID_NET" --name lr-term \
    -p 127.0.0.1:0:8080 -e ROCK_NODE_ID=1 "$GRID_IMAGE" >/dev/null
grid_wait_tcp lr-term

START=$(date +%s%N)
docker kill --signal=TERM lr-term >/dev/null
CODE=$(docker wait lr-term)
ELAPSED=$(( ($(date +%s%N) - START) / 1000000 ))
echo "       SIGTERM -> exit code $CODE in ${ELAPSED}ms"

grid_assert_eq "$CODE" "0" "graceful exit code is 0 (not 143/137)"
[ "$ELAPSED" -le 1000 ] || {
    echo -e "${RED}[FAIL]${NC} shutdown took ${ELAPSED}ms (deadline 1000ms)"
    exit 1
}
echo -e "${GREEN}[PASS]${NC} shutdown finished inside the deadline"

echo -e "${GREEN}✅ T1.10.1 PASSED${NC}"
