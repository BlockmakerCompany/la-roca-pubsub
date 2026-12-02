#!/bin/bash
# T1.3.3 - UDP flood isolation: the bounded gossip drain must not starve TCP.
source "$(dirname "$0")/lib.sh"
trap grid_cleanup EXIT

echo -e "${YELLOW}🧪 T1.3.3 - Flood Isolation Guard${NC}"
grid_cleanup
grid_build
grid_net
grid_start_node lr-flood -e ROCK_NODE_ID=1
grid_wait_tcp lr-flood

python3 - "$(grid_tcp_port lr-flood)" "$(grid_udp_port lr-flood)" <<'PY'
import socket, struct, sys, threading, time
tcp_port, udp_port = int(sys.argv[1]), int(sys.argv[2])
packet = struct.pack("<IIII", 9, 1, 1, 0)

def udp_flood():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    for i in range(50000):
        packet = struct.pack("<IIII", 9, i, 1, 0)
        try:
            s.sendto(packet, ("127.0.0.1", udp_port))
        except OSError:
            pass
    s.close()

t = threading.Thread(target=udp_flood, daemon=True)
t.start()

ok = 0
req = b"POST /pub/flood HTTP/1.1\r\nHost: x\r\nContent-Length: 1\r\n\r\nx"
for _ in range(1500):
    s = socket.create_connection(("127.0.0.1", tcp_port), timeout=5)
    s.sendall(req)
    data = s.recv(128)
    s.close()
    if data.startswith(b"HTTP/1.1 200"):
        ok += 1

t.join(timeout=10)
assert ok == 1500, f"only {ok}/1500 TCP publishes succeeded under UDP flood"
print("[PASS] 1500/1500 TCP publishes survived a 50k datagram UDP flood")
PY

curl -fsS -o /dev/null "http://127.0.0.1:$(grid_tcp_port lr-flood)/live"
echo -e "${GREEN}[PASS]${NC} engine remained healthy after the flood"
echo -e "${GREEN}✅ T1.3.3 PASSED${NC}"
