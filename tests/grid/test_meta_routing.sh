#!/bin/bash
# T1.1.1 - GET /meta is intercepted by the L7 router and returns live JSON.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.1.1 - L1 Cache Route Matching${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-meta -e ROCK_NODE_ID=1
grid_wait_tcp lr-meta

BODY=$(grid_meta lr-meta)
grid_assert_contains "$BODY" '"cluster_size":1' "meta reports a single-node cluster"
grid_assert_contains "$BODY" '"nodes":[' "meta exposes the nodes array"
grid_assert_contains "$BODY" '"id":1' "meta lists NodeID 1"

python3 - "$(grid_tcp_port lr-meta)" <<'PY'
import socket, sys
port = int(sys.argv[1])
req = b"GET /meta HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n"
s = socket.create_connection(("127.0.0.1", port), timeout=3)
s.sendall(req)
data = b""
while True:
    chunk = s.recv(4096)
    if not chunk:
        break
    data += chunk
s.close()
head, _, body = data.partition(b"\r\n\r\n")
lines = head.split(b"\r\n")
assert lines[0] == b"HTTP/1.1 200 OK", lines[0]
length = None
for line in lines[1:]:
    if line.lower().startswith(b"content-length:"):
        length = int(line.split(b":", 1)[1].strip())
assert length == len(body), (length, len(body))
assert body.startswith(b"{") and body.endswith(b"}"), body
print("[PASS] Content-Length matches the JSON body exactly")
PY

echo -e "${GREEN}✅ T1.1.1 PASSED${NC}"
