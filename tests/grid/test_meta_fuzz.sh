#!/bin/bash
# T1.5.3 - Maximum cluster cardinality: the /meta buffer must never overflow.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.5.3 - Zero-Allocation & Bound Checks${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-fuzz -e ROCK_NODE_ID=1
grid_wait_tcp lr-fuzz

python3 - "$(grid_tcp_port lr-fuzz)" "$(grid_udp_port lr-fuzz)" <<'PY'
import json, socket, struct, sys, time
tcp_port, udp_port = int(sys.argv[1]), int(sys.argv[2])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for node in range(256):
    s.sendto(struct.pack("<IIII", node, 1, 5, 0), ("127.0.0.1", udp_port))
s.close()
time.sleep(0.8)

req = b"GET /meta HTTP/1.1\r\nHost: test\r\nConnection: close\r\n\r\n"
c = socket.create_connection(("127.0.0.1", tcp_port), timeout=5)
c.sendall(req)
data = b""
while True:
    chunk = c.recv(8192)
    if not chunk:
        break
    data += chunk
c.close()
head, _, body = data.partition(b"\r\n\r\n")
assert head.split(b"\r\n")[0] == b"HTTP/1.1 200 OK", head
length = int([l for l in head.split(b"\r\n") if l.lower().startswith(b"content-length:")][0].split(b":")[1])
assert length == len(body), (length, len(body))
doc = json.loads(body)
assert doc["cluster_size"] == len(doc["nodes"]), (doc["cluster_size"], len(doc["nodes"]))
assert len(doc["nodes"]) >= 200, len(doc["nodes"])
print(f"[PASS] /meta formatted {len(doc['nodes'])} nodes without overflow")
PY

curl -fsS -o /dev/null "http://127.0.0.1:$(grid_tcp_port lr-fuzz)/live"
echo -e "${GREEN}[PASS]${NC} engine survived the 256-node topology"
echo -e "${GREEN}✅ T1.5.3 PASSED${NC}"
