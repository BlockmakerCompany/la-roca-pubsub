# 🪨 La Roca: Micro-PubSub Engine


[![Docker Hub](https://img.shields.io/badge/Docker%20Hub-20KB-blue?logo=docker&logoColor=white)](https://hub.docker.com/r/blockmaker/la-roca-pubsub)
![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)
![Binary Size](https://img.shields.io/badge/Binary%20Size-~14KB%20stripped-blue)
![Language](https://img.shields.io/badge/Language-Assembly%20x86__64-red)
![Platform](https://img.shields.io/badge/Platform-Linux-lightgrey)
![Company](https://img.shields.io/badge/Backed%20By-BlockMaker%20S.R.L.-black)

> An ultra-low latency, zero-allocation, lock-free Publish/Subscribe broker written entirely in **x86_64 Linux Assembly**.

La Roca is designed to be the circulatory system of a high-performance microservices architecture. It bypasses the heavy abstractions of traditional brokers (like Kafka or RabbitMQ) by leveraging OS-level primitives and hardware instructions, achieving hundreds of thousands of messages per second with microsecond latency.

---

### 💡 Why La Roca PubSub? (The "Why" behind the "Metal")

Modern message brokers (Kafka, RabbitMQ, Pulsar) are incredible tools, but they are bloated. They rely on heavy runtimes (JVM/Erlang), garbage collection pauses, and complex network consensus protocols before moving a single byte of telemetry. **La Roca eliminates the "Abstraction Tax."**

* **Zero Context-Switch Reads:** Consumers read directly from the OS page cache via `mmap`.
* **No GC Jitter:** Deterministic microsecond latency. Zero dynamic memory allocation on the hot path.
* **Mechanical Sympathy:** At 3+ million messages per second, it scales your throughput without scaling your cloud bill.

**Perfect for:** High-Frequency Trading (HFT) order books, Multiplayer Gaming Tick-Rate servers, real-time IoT telemetry, and inter-process communication (IPC) sidecars where every millisecond counts.

---

## 📑 Table of Contents

- [💡 Why La Roca PubSub?](#-why-la-roca-pubsub-the-why-behind-the-metal)
- [⚡ Core Engineering Principles](#-core-engineering-principles)
- [📂 Project Structure](#-project-structure)
- [🚀 Quick Start](#-quick-start)
- [📡 API Reference](#-api-reference)
- [🧠 Architecture: The Lock-Free Ring Buffer](#-architecture-the-lock-free-ring-buffer)
- [⚡ Performance & Architecture](#-performance-performance--architecture)
- [🏎️ The "Loopback Saturation" Phenomenon](#️-the-loopback-saturation-phenomenon)
- [🧪 Testing & Validation](#-testing--validation)
- [🛣️ Roadmap](#️-roadmap)
- [🏢 Backed by BlockMaker S.R.L.](#-backed-by-blockmaker-srl)

---

## ⚡ Core Engineering Principles

* **Zero-Allocation:** No Garbage Collector, no `malloc()` on the hot path. All memory is pre-allocated and managed via pointer arithmetic.
* **Zero-Copy (IPC):** Uses memory-mapped files (`mmap`) backed by NVMe storage. Messages are written directly to the OS page cache, meaning consumer processes can read them without kernel context switches.
* **Lock-Free Concurrency:** Replaces expensive Mutexes with hardware-level atomic operations (`lock xadd`) and memory barriers (`sfence`, `lfence`).
* **$O(\log N)$ Topic Resolution:** Maintains an L1-cache aligned, memory-shifted array of strings for lightning-fast topic discovery via Binary Search, bypassing heavy hash maps.
* **Hot-Loop Batching:** A dedicated high-throughput endpoint for consuming multiple messages in a single network round-trip, minimizing syscall overhead.
* **Disk Authority & Auto-Provisioning:** Topics are safely auto-created on the fly. Ring buffer geometries and sequences are persisted in the file headers, surviving container restarts natively.
* **Bare-Metal HTTP 1.1:** Custom, zero-allocation HTTP parser that routes requests by directly comparing 64-bit registers.
* **Hardware Feature Detection:** At boot the engine probes the CPU with `cpuid`/`xgetbv` (`src/core/cpu_features.asm`) and selects the SIMD (AVX2) or scalar hot loop accordingly.

---

### 📂 Project Structure

```text
.
├── src/
│   ├── core/                   # Heart of the engine
│   │   ├── config.inc          # Syscalls, macros, and TRACE tooling
│   │   ├── globals.asm         # Single Source of Truth for engine state & config
│   │   ├── utils.asm           # Low-level string utilities and env parsing (atoi, get_env)
│   │   ├── config_loader.asm   # Dynamic geometry & Environment variable orchestrator
│   │   ├── cpu_features.asm    # CPUID/XGETBV AVX2 probe (SIMD vs scalar path)
│   │   ├── topic_vfs.asm       # Filesystem, mmap, Auto-Provisioning & Disk Authority
│   │   ├── topic_manager.asm   # Topic lifecycle & startup scanning (Disk Authority)
│   │   ├── topic_registry.asm  # O(N) array shifting for sorted insertions
│   │   ├── search_engine.asm   # O(log N) Binary Search for topic names
│   │   ├── publisher.asm       # Lock-free writing and sfence barriers
│   │   ├── subscriber.asm      # O(1) offset calculation and wait-free reading
│   │   ├── dma_worker.asm      # io_uring SQE preparation (staged; not wired yet)
│   │   ├── server_init.asm     # TCP :8080 listener + master epoll bootstrap
│   │   ├── reactor.asm         # Single-clock epoll loop, FSM tick, bounded UDP drain
│   │   ├── gossip_socket.asm   # UDP :8081 control-plane socket
│   │   ├── gossip_rx.asm       # O(1) 16-byte heartbeat commit into cluster.idx
│   │   ├── gossip_tx.asm       # Heartbeat + authoritative topology transmission
│   │   ├── cluster_state.asm   # topics/cluster.idx mmap and local slot seed
│   │   ├── cluster_config.asm  # Grid environment provisioning (node, peers, ports)
│   │   ├── raft_fsm.asm        # Deterministic leader election / failover policy
│   │   ├── topology.asm        # Deterministic partition ownership rebalance
│   │   ├── topology_redistribute.asm # Immediate dead-node partition evacuation
│   │   ├── node_addrs.asm      # Per-node IP registry + foreign-owner lookup
│   │   ├── dns_resolve.asm     # Zero-libc UDP DNS A-query peer discovery
│   │   ├── peer_reconcile.asm  # Scheduled peer add/drop diff (scale events)
│   │   ├── signal_shutdown.asm # signalfd drain + msync flush + exit 0
│   │   └── monotonic.asm       # CLOCK_MONOTONIC -> milliseconds (one per cycle)
│   ├── handlers/               # v1.5.0 grid HTTP handlers
│   │   ├── handle_meta.asm     # Live topology response + in-place Content-Length
│   │   ├── meta_json.asm       # Zero-allocation JSON topology builder (+ node IPs)
│   │   ├── handle_redirect.asm # Bounded 307 from the live partition owner
│   │   └── handle_ready.asm    # Zero-allocation 200/503 readiness probe
│   ├── routers/                # HTTP parsing and routing
│   │   ├── route_api.asm       # Network-facing dispatcher (socket + handlers)
│   │   ├── parse_http_request.asm  # Pure L7 parser (AFL++ fuzz target, no side effects)
│   │   ├── handle_batch.asm    # High-throughput sequential message collector
│   │   ├── handle_mpub.asm     # High-performance Multi-Publish batch ingestion
│   │   └── handle_*.asm        # Specific endpoint handlers (Stats, Live, Pub, Sub)
│   ├── utils/                  # Reusable zero-allocation primitives
│   │   ├── itoa.asm            # uint32 -> ASCII (minimal + fixed-4 digits)
│   │   ├── key_match.asm       # Foreign partition key detection (X-Roca-Key / partition)
│   │   ├── peer_parse.asm      # ROCK_PEERS dotted-quad parser
│   │   ├── dns_wire.asm        # Pure DNS wire builder + bounded answer parser
│   │   ├── dns_conf.asm        # Dotted-quad parser + /etc/resolv.conf reader
│   │   ├── node_identity.asm   # ROCK_POD_NAME -> node_id hydration
│   │   └── pod_ordinal.asm     # Pure trailing-ordinal parser (unit-tested)
│   ├── include/                # Shared constants and syscall macros
│   │   ├── syscalls.inc        # SYSCALL / DO_SYS_* macros
│   │   └── cluster.inc         # Heartbeat layout, Raft states, buffer limits
│   └── main.asm                # Bootstrapper and plane orchestration
├── tests/
│   ├── test_e2e.sh                  # Deterministic E2E Bash test suite
│   ├── test_security.sh             # Fuzzing and Buffer Overflow protections
│   ├── test_config_persistence.sh   # Env poisoning and Disk Authority audits
│   ├── test_stability.sh            # Post-stress healthcheck (concurrent hammer)
│   ├── run_unit_tests.sh            # Foreground C runner for pure modules
│   ├── grid/                        # v1.5.0 Distributed Grid acceptance suite
│   │   ├── run_grid_tests.sh        # Stories 1.1 - 1.11 + Scaled E2E orchestrator
│   │   ├── lib.sh / gridlib.py      # Docker-only harnesses
│   │   ├── dnsmock.py               # Real DNS sidecar for discovery tests
│   │   ├── test_scaled_cluster_e2e.py # 3-Node full cluster lifecycle test
│   │   └── test_*.sh / test_*.py    # T1.1.1 - T1.11.3
│   ├── bench.go                     # High-Frequency TCP concurrency benchmark
│   ├── afl_harness.c                # AFL++ harness for the pure L7 parser
│   ├── test_fuzz_smoke.sh           # No-crash smoke test for the fuzz harness
│   ├── corpus/                      # AFL++ seed inputs (valid + malformed)
│   └── run_all_tests.sh             # Master pipeline orchestrator
├── docs/
│   ├── CONCRETE_INTEGRATION.md # Produce/consume through the Concrete SHM bridge
│   ├── REGISTER_TOPOLOGY.md    # Canonical register pins across syscall/call boundaries
│   ├── TESTING.md              # Host-vs-Docker test boundary and grid recipes
│   └── INTERNAL_ROADMAP.md     # Internal engineering roadmap
├── examples/concrete/          # Docker Compose + Helm integration samples (sidecar)
├── Makefile                    # Toolchain configuration (NASM + LD)
├── docker-compose.yaml         # Single-node ecosystem simulation
├── docker-compose.grid.yaml    # 3-Node Distributed Grid scaled cluster
└── openapi.yaml                # OpenAPI 3.0 specification
```

---

## 🚀 Quick Start

### Prerequisites
* [Docker](https://docs.docker.com/get-docker/) and Docker Compose.
* [Go](https://golang.org/) (Only required for running the High-Frequency Benchmark).

### 1. Build and Run
We use a multi-stage Docker build to compile the assembly code and package it into an ultra-lightweight `scratch` container.

```bash
# Build the engine and start the ecosystem
docker compose up -d --build
```

---

## ⚙️ Dynamic Configuration & Disk Authority

**La Roca** is designed to be fully configurable at runtime without recompiling the Assembly code, making it instantly compatible with modern Cloud Native orchestrators like Kubernetes or Docker Compose.

### 🎛️ Environment Variables
You can define the geometry of your Ring Buffers by passing the following environment variables during the engine's boot phase:

| Variable | Description | Default Value |
| :--- | :--- | :--- |
| `ROCK_MSG_SIZE` | Fixed size in bytes for each message payload. | `256` |
| `ROCK_MAX_MSGS` | Maximum number of messages a topic can hold. | `262143` |
| `ROCK_KEY_SIZE` | Configurable routing key length (in bytes) for stream filtering. | `16` |
| `ROCK_NODE_ID` | Grid identity (`0..255`) used in heartbeats and `cluster.idx`. | `1` |
| `ROCK_GOSSIP_PORT` | UDP control-plane port for heartbeats/topology. | `8081` |
| `ROCK_PARTITIONS` | Number of logical partitions (`1..32`) owned by the grid. | `3` |
| `ROCK_PEERS` | Comma-separated peer `ip[:port]` list (numeric IPv4 only). | empty |
| `ROCK_DNS_NAME` | Headless-service FQDN for zero-libc DNS peer discovery (when `ROCK_PEERS` is empty). | empty |
| `ROCK_DNS_SERVER` | DNS resolver IPv4; falls back to the first `nameserver` in `/etc/resolv.conf`. | resolv.conf |
| `ROCK_DNS_PORT` | DNS resolver port. | `53` |
| `ROCK_POD_NAME` | StatefulSet pod name (Downward API); its trailing ordinal becomes the `node_id` when `ROCK_NODE_ID` is absent. | empty |
| `ROCK_REDIRECT_IP` | Fallback IP injected into `307 Temporary Redirect` when no live owner is known. | `127.0.0.1` |
| `ROCK_REDIRECT_PORT` | Fallback port injected into `307 Temporary Redirect`. | `8082` |

*By default, the engine provisions **~64MB** per topic (256 bytes * 262143 messages + 256 bytes header). The 16-byte default key ensures 128-bit SIMD alignment for hardware-accelerated scanning.*

### 🛡️ The "Disk Authority" Protocol
To prevent catastrophic data corruption caused by accidental misconfigurations in deployment manifests, the engine enforces a strict **Configuration Hierarchy**:
If a pod crashes and is rescheduled, the engine recovers its $O(1)$ mmap offsets natively by reading the tattooed headers from the persistent volume, effectively neutralizing any misconfiguration in the deployment manifest.

1. **Disk Authority (Absolute):** If a topic file (`.log`) already exists on disk, the engine reads the exact `MsgSize`, `MaxMsgs`, and `KeySize` tattooed into its binary header (offsets 8, 16, and 24). **Existing files will completely ignore environment variables**, ensuring $O(1)$ offset math remains pristine.
2. **Environment Variables:** If a topic is being created for the first time (Auto-Provisioning), the engine will scan the OS environment pointers (`envp`) and use `ROCK_MSG_SIZE` and `ROCK_MAX_MSGS`.
3. **Hardcoded Defaults:** If no environment variables are detected, the engine falls back to the default 64MB geometry.

### 🐳 Docker Compose Example
Here is how you can deploy an instance tuned for larger payloads (1KB per message) and higher retention (1 Million messages):

```yaml
services:
  pubsub-engine:
    image: blockmaker/la-roca-pubsub:latest
    ports:
      - "8080:8080"
    environment:
      - ROCK_MSG_SIZE=1024       # 1KB per message
      - ROCK_MAX_MSGS=1000000    # 1 Million msgs (~1GB per topic)
    volumes:
      - ./data/topics:/app/topics
```

> **Engineering Note:** Because topics are completely independent entities, you can have `topics/logs.log` configured with 4KB messages and `topics/ticks.log` configured with 64-byte messages on the same persistent volume. The engine will adapt dynamically to each file's tattooed header.

---

## 🧪 Testing & Validation

The project includes a multi-layered automated testing infrastructure designed to guarantee memory safety, protocol compliance, lock-free consistency, and immutable disk authority.

### 🚀 Master Orchestrator (CI/CD Ready)
You can run the entire validation pipeline sequentially, culminating in the high-frequency Go stress test, using the master script:
```bash
# Run Config, E2E, Security, Stability, and (optionally) long Stress tests
./tests/run_all_tests.sh --stress
```

### 0. Distributed Grid Acceptance (v1.5.0)
Runs all eleven grid stories (T1.1.1 - T1.11.3, 37 tests) with every engine
process inside Docker: `/meta` with live node IPs, 307 redirects driven by the
live partition owner, UDP heartbeats, `cluster.idx`, leader election, failover,
zero-libc DNS discovery, pod-ordinal identity, dynamic peer reconciliation,
graceful shutdown, and the readiness probe. Set `SKIP_GRID=1` to omit it from
the master pipeline.
```bash
./tests/grid/run_grid_tests.sh
```

### 0.1 Pure Module Unit Tests (Foreground)
Pure modules (no syscalls) ship a standalone C test compiled and executed in
the foreground against the NASM object, then cleaned up:
```bash
./tests/run_unit_tests.sh                  # all *_test.c under src/
./tests/run_unit_tests.sh src/utils        # one folder
```
Currently covers `pod_ordinal.asm` (pod-ordinal parser) and `dns_wire.asm`
(DNS wire builder/parser, including malformed-response bounds).

### 1. Functional Integration (E2E)
Verifies the core pub/sub logic: sequence generation, topic auto-provisioning, and $O(1)$ consumption.
```bash
# Execute deterministic end-to-end tests
./tests/test_e2e.sh
```

### 2. Security & Hardening (Protocol Boundary)
Validates the "Iron-Clad" architecture by attempting to break the engine using malformed HTTP requests and buffer flooding (Fuzzing).
```bash
# Execute security and buffer overflow audits
./tests/test_security.sh
```
*Tests: Oversized topic names (400), empty sequence IDs (400), and alphanumeric safety.*

### 3. Disk Authority & Immutable Geometry
Ensures that once a topic is provisioned, its ring-buffer geometry is tattooed to the disk header. This test attempts to reboot the engine with "poisoned" environment variables to verify that the $O(1)$ memory mapping offsets cannot be corrupted by external misconfigurations.
```bash
# Execute environment poisoning and persistence audits
./tests/test_config_persistence.sh
```

### 4. Post-Stress Stability (Concurrent Hammer)
Verifies the engine survives being hammered by 100 concurrent TCP connections and remains responsive afterwards (`/live` and `/stats` still return 200). This catches register-corruption hangs that leave the event loop alive but unresponsive.
```bash
./tests/test_stability.sh
```

### 5. High-Frequency Stress Test (mpub)
To measure the raw power of the **Zero-Copy / No-LibC** architecture, we use direct Linux Kernel syscalls through a custom Go benchmark.
```bash
# Fails (exit 1) if any request errors; --verify adds a post-stress healthcheck
go run tests/bench.go mpub --verify
```

### 6. Parser Fuzzing (AFL++)
The L7 router is extracted into a pure, side-effect-free parser (`parse_http_request`) so it can be fuzzed for memory safety without touching the network or the engine.
```bash
# Smoke test (plain harness, no crash check)
make fuzz
./tests/test_fuzz_smoke.sh

# REAL guided fuzzing: the parser assembly is hand-instrumented with AFL++
# edge calls (see docs/FUZZING.md). No QEMU mode needed.
make fuzz-afl
afl-fuzz -i tests/corpus -o tests/findings -V 300 -- ./bin/fuzz_parser_afl
```

> **Coverage note:** `make fuzz-afl` marks each basic block of the hand-written
> assembly with an `AFL_EDGE` call to `__afl_trace` (neverZero counters). This
> gives `afl-fuzz` real edge coverage over the router **without** QEMU mode
> (`-Q`) or `afl-qemu-trace`. Full methodology and results: `docs/FUZZING.md`.

> **Note:** Because the engine bypasses `libc` and uses a zero-allocation event loop, you will likely saturate your local network loopback interface before maxing out the CPU.

### 7. Load & Benchmark Suite
Reproducible throughput/latency runs for the standalone engine, the 4-worker
`SO_REUSEPORT` node and the Concrete bridge (real sidecar, shared slab):
```bash
./tests/load/run_benchmarks.sh
```
Methodology, hardware fingerprint, results and the comparison with market
tools live in [`BENCHMARK.md`](BENCHMARK.md).

---

## 📡 API Reference

The engine listens on port `8080`. Topics are dynamically created (Auto-Provisioning) upon the first request in `< 1ms`.

| Endpoint | Method | Description |
| :--- | :--- | :--- |
| `/live` | `GET` | Liveness healthcheck. Returns 200 OK while the event loop pumps. |
| `/ready` | `GET` | **Kubernetes readiness:** 200 OK once storage, `cluster.idx`, UDP gossip and initial DNS discovery are up; 503 while booting or draining after `SIGTERM`. |
| `/pub/{topic}` | `POST` | Appends a payload to the Ring Buffer. Returns 200 OK. |
| `/mpub/{topic}` | `POST` | **High-Perf:** Appends multiple `\n` delimited payloads to the Ring Buffer. Returns 200 OK. |
| `/sub/{topic}/{seq}` | `GET` | Reads a specific sequence. Returns 200 OK or 404 if not ready. |
| `/batch/{topic}/{seq}/{n}` | `GET` | **High-Perf:** Consumes up to `n` messages starting from `seq`. |
| `/stats` | `GET` | Returns system metrics and telemetry in JSON. |
| `/meta` | `GET` | Returns the live grid topology: `cluster_size`, `leader`, and per-node partition bitmasks plus the captured node IP when known. |

### Example Usage (cURL)

**Publish a message:**
```bash
curl -X POST -H "X-Roca-Key: user_12345" -d "Trade_Order_BTC_72000" http://localhost:8080/pub/ticker_btc
```

**Publish a multi-publish:**
```bash
curl -X POST -H "X-Roca-Key: batch_trade" -d $'Price: 65000\nPrice: 65100\nPrice: 65050' http://localhost:8080/mpub/ticker_btc
```

**Consume a single sequence:**
```bash
curl http://localhost:8080/sub/ticker_btc/0
```

**Consume a batch of 50 messages (New!):**
```bash
curl --output - http://localhost:8080/batch/ticker_btc/0/50
```

**Discover the live grid topology:**
```bash
curl -s http://localhost:8080/meta
# {"cluster_size":2,"leader":2,"nodes":[{"id":1,"part":5,"ip":"172.31.0.11"},{"id":2,"part":2,"ip":"172.31.0.12"}]}
```

**Readiness probe:**
```bash
curl -i http://localhost:8080/ready
# HTTP/1.1 200 OK          (body: OK)   while serving traffic
# HTTP/1.1 503 Service Unavailable      (body: NOT READY) while booting or draining
```

**Foreign partition fallback (307):**
```bash
curl -i -X POST -H "X-Roca-Key: ForeignKey" -d "payload" \
  http://localhost:8080/pub/ticker_btc
# HTTP/1.1 307 Temporary Redirect
# Location: http://<live-owner-ip>:8080/pub/ticker_btc
# (falls back to ROCK_REDIRECT_IP:ROCK_REDIRECT_PORT when no owner is known)
```

---

## 🧠 Architecture: The Lock-Free Ring Buffer

Each topic is backed by a dynamically created memory-mapped file (`topics/{topic_name}.log`). To eliminate parsing overhead, the engine uses a **fixed-size framing architecture** that guarantees $O(1)$ memory addressing.

### 📂 Database File Internals
The memory map is strictly divided into a metadata header and a cyclic array of slots.

**The Header (256 Bytes)**
| Offset (Hex) | Size | Content | Description |
| :--- | :--- | :--- | :--- |
| `0x00000` | 8 B | **Global Tail** | Atomic `uint64` tracking the next available sequence ID. |
| `0x00008` | 8 B | **Message Size** | Configured `rt_msg_size` (e.g., 256 bytes). |
| `0x00010` | 8 B | **Max Messages** | Configured `rt_max_messages` (e.g., 262143). |
| `0x00018` | 8 B | **Key Size** | Configured `rt_key_size` (e.g., 16 bytes). |
| `0x00020` | 224 B | **Reserved** | Padding for future ring boundaries and checksums. |

**The Data Slot (e.g., 256 Bytes)**
| Offset | Size | Content | Technical Detail |
| :--- | :--- | :--- | :--- |
| `+0` | 1 B | **Status Flag** | `0` = Empty, `1` = Writing (Locked), `2` = Ready. |
| `+1` | 8 B | **Sequence ID** | The exact 64-bit sequence number of the message. |
| `+9` | K B | **Routing Key** | The `X-Roca-Key` value (up to `rt_key_size` bytes). |
| `+9+K` | N B | **Payload** | The raw binary payload (up to `MsgSize - 9 - KeySize`). |

### 🧮 The $O(1)$ Addressing Formula
Because messages are fixed-size, the subscriber engine never parses or scans the file. It resolves the exact byte offset for any sequence in pure $O(1)$ time using modulo arithmetic:

$$Address(sequence) = BaseAddress + 256 + ((sequence \pmod{MaxMessages}) \times MessageSize)$$

This mathematical certainty is why a consumer can jump to message `5,000,000` exactly as fast as it reads message `1`.

### ⚡ The Fast Path
1. **Routing:** The router extracts the topic name and delegates to the handler.
2. **Resolution ($O(\log N)$):** The Search Engine performs a Binary Search on the L1-cached Topic Registry.
3. **Injection ($O(1)$):** Producers use `lock xadd` to claim a sequence ID atomically.
4. **Batching:** The `/batch` handler iterates through the `mmap` region in a single "Hot Loop", concatenating ready messages into a pre-allocated 64KB output buffer to minimize network packets.

---

## 🏗️ Horizontal Scaling (Cluster Mode)

**La Roca** follows a **Shared-Nothing Architecture**. Each instance owns its
RAM and local storage. Starting with **v1.5.0**, the engine also ships a native
**Distributed Grid**: a UDP control plane (`:8081`), a 4KB `topics/cluster.idx`
memory map, a deterministic Raft-Lite FSM, and a client-facing `GET /meta`
topology endpoint. No Envoy, ZooKeeper, or etcd is required for routing.

### 🛰️ Native Distributed Grid (v1.5.0)
The binary now runs two planes inside the same single-threaded epoll reactor:

1. **Control plane:** Nodes exchange 16-byte heartbeats
   `[NodeID][Epoch][Flags][Partitions]`. The highest live `NodeID` becomes the
   Topology Leader, marks failed peers dead after `FAILOVER_TIMEOUT`, and
   broadcasts authoritative partition assignments. Followers commit each
   packet with a single 16-byte store at `NodeID * 16`.
2. **Data plane:** Smart clients call `GET /meta`, hash their key locally, and
   connect directly to the owning node. A request that lands on the wrong node
   receives `307 Temporary Redirect` with the correct `Location`; the payload
   is never proxied.

```bash
# Node 1
docker run -d --name roca-1 -p 8080:8080 -p 8081:8081/udp \
  -e ROCK_NODE_ID=1 -e ROCK_PEERS=172.31.0.12 roca:2.0.0

# Node 2
docker run -d --name roca-2 -p 8082:8080 -p 8083:8081/udp \
  -e ROCK_NODE_ID=2 -e ROCK_PEERS=172.31.0.11 roca:2.0.0

curl -s http://localhost:8080/meta
```

`ROCK_PEERS` accepts numeric IPv4 addresses (`ip` or `ip:port`). For
Kubernetes-native scaling, leave `ROCK_PEERS` empty and set
`ROCK_DNS_NAME=<headless-service-fqdn>`: the engine resolves the current pod
set with a raw zero-libc DNS `A` query at boot and re-reconciles the peer list
every `PEER_RECONCILE_MS` (5s), absorbing scale-up and scale-down events
without restarting any replica. The StatefulSet identity comes from the
Downward API (`ROCK_POD_NAME=la-roca-engine-N` -> `node_id=N`), keeping the
highest-NodeID election stable across reschedules. Partition ownership is a
32-bit bitmask, so `"part":5` means partitions 0 and 2.

#### 🛑 Day-2 Operations (K8s-native)
* **Graceful shutdown:** `SIGTERM`/`SIGINT` are blocked at boot and delivered
  as a synchronous `signalfd` epoll event. The engine stops accepting, drains
  in-flight requests (2s deadline), flushes every `mmap` with `msync(MS_SYNC)`
  and exits with code 0 — StatefulSet scale-down never hits the 30s
  `SIGKILL` timeout.
* **Readiness probe:** point the chart's `readinessProbe` at `GET /ready`.
  It flips to 200 only after the storage and control plane are initialized,
  and back to 503 the instant draining begins, so endpoints are cut cleanly.
* **Liveness probe:** keep it on `GET /live` (event-loop responsiveness).

#### 🧵 Multi-Worker on a Single Host
Run N independent single-threaded processes against the same data directory and
let the kernel distribute TCP connections with `SO_REUSEPORT`:

```bash
ROCK_WORKERS=4 ROCK_WORKER_ID=0 ./micro-pubsub &        # owns UDP :8081 + Raft
ROCK_WORKERS=4 ROCK_WORKER_ID=1 ROCK_CPU_CORE=1 ./micro-pubsub &
```

Worker 0 alone owns the control plane; siblings map `cluster.idx` read-only and
skip boot recovery. They discover topics lazily on registry misses.

#### 📈 Dynamic Growth (`ROCK_RETENTION_MODE=grow`)
Append-only topics expand with `ftruncate` + `mremap` at 90% slot utilization,
up to `ROCK_MAX_TOPIC_BYTES`; past the ceiling publishes answer
`507 Insufficient Storage`. Grow mode is strictly single-worker (mremap
invalidates sibling VMAs).

#### 🚀 Quick Scaled Cluster (Docker Compose)
To start a 3-node scaled grid out of the box with Gossip control plane and zero-hop routing configured:

```bash
docker compose -f docker-compose.grid.yaml up -d
curl -s http://localhost:18081/meta
```

### 🎡 Optional L7 Front-Proxy (Consistent Hashing)
For legacy deployments that prefer a load balancer, each instance can still be
treated as an independent cell. The proxy below is optional; native `/meta`
routing already removes the proxy from the hot path.
Routing is performed by hashing the `topic_name` extracted from the URI. This ensures that all operations for a specific topic (`PUB`, `SUB`, `MPUB`, `BATCH`) **always** land on the same physical node, maintaining sequence integrity without requiring cross-node synchronization.



### 🚀 Docker Compose: 3-Node Cluster Example
This setup deploys a front-proxy (Envoy) and two engine nodes. Envoy is configured to use the `RING_HASH` load-balancing policy.

```yaml
services:
  envoy-proxy:
    image: envoyproxy/envoy:v1.27.0
    volumes:
      - ./envoy.yaml:/etc/envoy/envoy.yaml
    ports:
      - "8080:8080"

  pubsub-node-1:
    image: blockmaker/la-roca-pubsub:latest
    volumes:
      - ./data/node1:/app/topics

  pubsub-node-2:
    image: blockmaker/la-roca-pubsub:latest
    volumes:
      - ./data/node2:/app/topics
```

### ☸️ Kubernetes & Helm (High Availability)
In a Kubernetes environment, **La Roca** uses a **StatefulSet** combined with a **Headless Service** and an **Envoy Front-Proxy** to achieve infinite horizontal scalability without the need for distributed consensus.

```bash
# 1. Validate the chart syntax
helm lint ./charts/la-roca-pubsub

# 2. Deploy the full cluster (e.g., 3 Engine Nodes + 2 Envoy Proxies)
helm install la-roca-cluster ./charts/la-roca-pubsub
```

**Key Helm Architecture:**
* **StatefulSets & PVCs:** Each engine pod (e.g., `laroca-0`, `laroca-1`) is permanently bound to its own Persistent Volume.
* **Disk Authority Synergy:** If a pod crashes or is rescheduled, Kubernetes respawns it attached to the same volume. The engine reads the tattooed `.log` headers upon boot, perfectly recovering its $O(1)$ `mmap` offsets without losing a single message.
* **Envoy Ring Hash:** The Front-Proxy dynamically discovers pod IPs via the Headless Service (`STRICT_DNS`) and routes traffic by hashing the topic name in the URI. This guarantees that all requests for a specific topic always hit the same physical node.
* **Dynamic Geometry:** Buffer geometries (`ROCK_MSG_SIZE`, `ROCK_MAX_MSGS`) are centrally managed via the Helm `values.yaml` and injected into the pods during initialization.

> **Engineering Note:** By using this pattern, you can scale horizontally to hundreds of nodes. The performance overhead of Envoy is negligible compared to the 99% reduction in system complexity achieved by avoiding a distributed consensus protocol (like Raft or Paxos) at the engine level.

### Envoy example configuration

```yaml
static_resources:
  listeners:
  - name: listener_0
    address:
      socket_address: { address: 0.0.0.0, port_value: 8080 }
    filter_chains:
    - filters:
      - name: envoy.filters.network.http_connection_manager
        typed_config:
          "@type": type.googleapis.com/envoy.extensions.filters.network.http_connection_manager.v3.HttpConnectionManager
          stat_prefix: ingress_http
          route_config:
            name: local_route
            virtual_hosts:
            - name: pubsub_service
              domains: ["*"]
              routes:
              - match: { prefix: "/" }
                route:
                  cluster: pubsub_cluster
                  # Hashing based on the path's second segment: /pub/{topic}
                  hash_policy:
                  - header:
                      header_name: ":path"
          http_filters:
          - name: envoy.filters.http.router
            typed_config:
              "@type": type.googleapis.com/envoy.extensions.filters.http.router.v3.Router

  clusters:
  - name: pubsub_cluster
    connect_timeout: 0.25s
    type: STRICT_DNS
    lb_policy: RING_HASH
    load_assignment:
      cluster_name: pubsub_cluster
      endpoints:
      - lb_endpoints:
        - endpoint: { address: { socket_address: { address: pubsub-node-1, port_value: 8080 }}}
        - endpoint: { address: { socket_address: { address: pubsub-node-2, port_value: 8080 }}}
```

---

## ⚡ Performance & Architecture

**La Roca** is designed around the principle of **Hardware Sympathy**. By stripping away OS abstractions, garbage collection, and dynamic memory allocation, it achieves mechanical sympathy with the x86_64 CPU architecture.

### 🚀 Benchmark Highlights
In local stress-testing using raw TCP sockets over loopback (single-threaded, single Docker container):

* **Multi-Publish Ingestion (`/mpub`):** **~ 2,750,000 Messages / sec**
* **Batch Consumption (`/batch`):** **> 700,000 Messages / sec**
* **Error Rate:** **0.00%** (100% Payload Delivery under saturation).
* **Memory Footprint:** **< 10 MB** (Active RAM, mostly L1/L2 cache + mmap pages).
* **Syscalls:** Reduced by 99% during batched operations.

### 🧠 The Secret Sauce (Why is it so fast?)

1. **Zero-Allocation HTTP Routing:** The server never calls `malloc` or relies on a heap. It parses HTTP requests strictly using pointer arithmetic and register offsets. Strings are evaluated in-place.
2. **Lock-Free Concurrency:** Instead of using slow OS-level mutexes or semaphores, the Ring Buffer index is advanced using the `lock xadd` hardware instruction. This guarantees atomic, thread-safe message ordering at the CPU level without blocking.
3. **O(1) Memory-Mapped I/O (`mmap`):** Topics are fixed-size framing files mapped directly into RAM. Reads and writes are straight memory pointer dereferences (`Base_Address + (Sequence * Frame_Size)`). The Linux Kernel handles page flushing asynchronously.
4. **Hardware-Accelerated Scanning:** Batched endpoints (`/mpub`) scan for `\n` delimiters with a SIMD hot loop. On AVX2-capable CPUs the delimiter is broadcast with `vpbroadcastb`, 32 bytes are compared in parallel with `vpcmpeqb`, and the match offset is extracted with `vpmovmskb` + `tzcnt`; on CPUs without AVX2 the loop falls back to a scalar byte-by-byte scan. The path is chosen at boot via CPU feature detection (`cpuid`/`xgetbv`).
5. **L1 Cache Optimization:** The Topic Registry is stored in a contiguous, alphabetically sorted array of 24-byte entries. Lookups fit perfectly inside the CPU's L1 cache, making topic resolution virtually instantaneous.

> **Register Topology:** The canonical map of which registers hold what — and what each instruction boundary may clobber — lives in [`docs/REGISTER_TOPOLOGY.md`](docs/REGISTER_TOPOLOGY.md). Any `.asm` module that violates these pins corrupts the hot loop.

---

## 🏎️ The "Loopback Saturation" Phenomenon

If you attempt to run high-concurrency benchmarks (like our included `bench.go`), you will notice an incredible phenomenon: the CPU usage of **La Roca** stays minimal while it processes **over 3,000,000 messages per second**.

**This is not a bottleneck in the engine; it is a bottleneck in the Linux Kernel.**

Because this engine is built with a **Zero-Allocation, libc-free architecture**, it operates at a speed that exceeds the standard overhead of the OS network stack. In local testing, the performance limit is usually dictated by:

* **TCP/IP Interrupts:** The rate at which the Kernel can process incoming packets on the `lo` (loopback) interface.
* **Context Switching:** The overhead of the Kernel moving from User Space to Kernel Space for thousands of `sys_read` and `sys_write` calls per second.
* **The Performance Paradox:** In most environments, **La Roca** is faster than the infrastructure used to test it. By grouping messages into batches (`/mpub`), we evaporate 99% of network syscalls, allowing the hardware to reach its absolute physical limits.

---

## 🛣️ Roadmap

- [x] Epoll TCP Server & Zero-allocation HTTP Router
- [x] Lock-Free Publisher (`lock xadd`) & O(1) Consumer
- [x] Dynamic Named Topics & $O(\log N)$ Binary Search Registry
- [x] **High-Performance Batch Consumption Endpoint**
- [x] JSON Metrics Endpoint (`/stats`)
- [x] **Multi-Publish (`/mpub`) Batched Ingestion**
- [x] **Stream Processing Readiness (Hardware-Aligned Routing Keys)**
- [x] **Zero-Copy `sys_sendfile` Delivery** (`/sub` bypasses user-space payload copy)
- [x] **Distributed Grid (v1.5.0):** dynamic `/meta` (with live node IPs), 307
      redirects from the live partition owner, UDP heartbeats, `cluster.idx`,
      Raft-Lite election/failover, zero-libc DNS peer discovery, pod-ordinal
      node identity, dynamic peer reconciliation, graceful `signalfd` shutdown
      and the `/ready` readiness probe
- [x] **Storage & Scaling (v2.0.0):** 256 B versioned Topic Header (`LRC2`),
      exact-length CRC32C slots, W3C trace propagation, the Concrete SHM
      bridge, persistent consumer-group offsets (`X-Roca-Group`),
      `SO_REUSEPORT` multi-worker scaling with `ROCK_CPU_CORE` pinning, and
      `mremap` dynamic growth (`ROCK_RETENTION_MODE=grow` + `507` backpressure)
- [ ] **HTTP/1.1 Keep-Alive & Epoll Persistence** (Bypass TCP 3-way handshake & `sys_close` overhead)
- [ ] JIT Stream Processor (Wasm/eBPF integration)
- [ ] Asynchronous DMA Worker via `io_uring`

---

## 🤝 Contact & Collaboration

This project is a testament to the power of low-level engineering and the "Zero-Dependency" philosophy. If you are interested in high-performance systems, operating system internals, or just want to discuss why Assembly is still relevant in the era of Cloud Native, let's connect!

**Fernando E. Mancuso** *Head of Engineering at Blockmaker S.R.L.*

* **LinkedIn**: [Fernando Ezequiel Mancuso](https://www.linkedin.com/in/fernando-ezequiel-mancuso-54a2737/)
* **Email**: [fernando.mancuso@blockmaker.net](mailto:fernando.mancuso@blockmaker.net)
* **GitHub**: [@fermancuso-blockmaker](https://github.com/fermancuso-blockmaker)

> "The best way to understand how a computer works is to stop asking the operating system for permission and start giving it orders."

---

## 🏢 Backed by BlockMaker S.R.L.

**La Roca Micro-PubSub** was engineered from scratch by the engineering team at **BlockMaker S.R.L.** At BlockMaker, we believe in deep tech, zero-dependency architectures, and pushing the absolute limits of hardware efficiency. We are actively encouraging the global engineering community to fork, benchmark, and contribute to this project.

If you love low-level systems engineering and uncompromising performance, feel free to reach out.