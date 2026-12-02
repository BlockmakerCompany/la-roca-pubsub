#!/bin/bash
# T1.11.1 - /ready returns 200 OK / body OK / exact Content-Length: 2.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.11.1 - Ready State Verification${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-ready -e ROCK_NODE_ID=1
grid_wait_tcp lr-ready
PORT=$(grid_tcp_port lr-ready)

HEADERS=$(curl -is "http://127.0.0.1:$PORT/ready" | tr -d '\r')
grid_assert_contains "$HEADERS" "HTTP/1.1 200 OK" "probe reports 200 OK"
grid_assert_contains "$HEADERS" "Content-Length: 2" "exact Content-Length: 2"
BODY=$(curl -fsS "http://127.0.0.1:$PORT/ready")
grid_assert_eq "$BODY" "OK" "probe body is exactly OK"

# The liveness plane is unaffected by the readiness gate.
grid_assert_eq "$(curl -fsS "http://127.0.0.1:$PORT/live")" "OK" "/live still answers"

echo -e "${GREEN}✅ T1.11.1 PASSED${NC}"
