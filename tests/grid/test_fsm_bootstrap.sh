#!/bin/bash
# T1.4.1 - A single node elects itself leader after the election timeout.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.4.1 - Single Node Boot (Instant Leader)${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-single -e ROCK_NODE_ID=1
grid_wait_tcp lr-single

sleep 0.9
BODY=$(grid_meta lr-single)
grid_assert_contains "$BODY" '"leader":1' "Node 1 promoted itself to Topology Leader"
grid_assert_contains "$BODY" '"part":7' "Leader owns all 3 bootstrap partitions"

echo -e "${GREEN}✅ T1.4.1 PASSED${NC}"
