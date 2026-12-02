#!/bin/bash
# T1.7.2 - Explicit ROCK_NODE_ID wins over ROCK_POD_NAME.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.7.2 - Override Precedence${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-override \
    -e ROCK_NODE_ID=1 -e ROCK_POD_NAME=la-roca-engine-9
grid_wait_tcp lr-override

BODY=$(grid_meta lr-override)
grid_assert_contains "$BODY" '"id":1' "explicit override wins: node_id=1"

# The pod ordinal must not have hydrated slot 9.
TMP=$(mktemp)
docker cp lr-override:/app/topics/cluster.idx "$TMP" >/dev/null
BYTE=$(python3 -c "
import struct
data = open('$TMP', 'rb').read()
print(struct.unpack_from('<I', data, 9 * 16)[0])
")
rm -f "$TMP"
grid_assert_eq "$BYTE" "0" "no heartbeat ever landed at slot 9 * 16"

echo -e "${GREEN}✅ T1.7.2 PASSED${NC}"
