#!/bin/bash
# T1.2.2 - curl -L follows the 307 and delivers the original POST payload.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.2.2 - Transparent Client Redirection${NC}"
grid_cleanup
grid_build
grid_net

docker run -d --rm --label "$GRID_LABEL" --network "$GRID_NET" \
    --name lr-secondary -p 127.0.0.1:0:8082 \
    -v "$(pwd)/tests/grid/secondary_server.py:/server.py:ro" \
    python:3-alpine python3 /server.py >/dev/null
sleep 0.8
SEC_PORT=$(docker port lr-secondary 8082/tcp | head -1 | awk -F: '{print $NF}')

grid_start_node lr-red -e ROCK_NODE_ID=1 \
    -e ROCK_REDIRECT_IP=127.0.0.1 -e "ROCK_REDIRECT_PORT=$SEC_PORT"
grid_wait_tcp lr-red
NODE_PORT=$(grid_tcp_port lr-red)

BODY=$(curl -fsS -L -X POST -H 'X-Roca-Key: ForeignNodeKey' \
    -d 'payload' "http://127.0.0.1:$NODE_PORT/pub/t1")
grid_assert_eq "$BODY" "GOTIT" "curl followed the 307 and preserved POST"

echo -e "${GREEN}✅ T1.2.2 PASSED${NC}"
