#!/bin/bash
# T1.3.1 - UDP gossip socket + 4KB cluster.idx memory map bootstrap.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.3.1 - Gossip Bootstrap & Memory Layout${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-gossip -e ROCK_NODE_ID=1
grid_wait_tcp lr-gossip

TCP_PORT=$(grid_tcp_port lr-gossip)
UDP_PORT=$(grid_udp_port lr-gossip)
[ -n "$TCP_PORT" ] && [ -n "$UDP_PORT" ] || { echo "[FAIL] ports not mapped"; exit 1; }
echo -e "${GREEN}[PASS]${NC} TCP :8080 and UDP :8081 are published"

TMP=$(mktemp)
docker cp lr-gossip:/app/topics/cluster.idx "$TMP" >/dev/null
SIZE=$(stat -c '%s' "$TMP")
rm -f "$TMP"
grid_assert_eq "$SIZE" "4096" "cluster.idx is mapped as a 4KB file"

echo -e "${GREEN}✅ T1.3.1 PASSED${NC}"
