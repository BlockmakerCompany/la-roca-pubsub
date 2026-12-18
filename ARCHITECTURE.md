# Architecture of La Roca Micro-PubSub: The Zero-Abstraction Broker

La Roca Micro-PubSub is an exercise in uncompromising efficiency and mechanical sympathy. In an ecosystem dominated by heavy JVM message brokers, Garbage Collection pauses, and bloated distributed consensus protocols, this document explores the low-level mechanics—from `lock xadd` atomics to $O(1)$ memory mapping—that allow a ~14KB (stripped) x86_64 Assembly engine to route, batch, and stream over **2,750,000 Messages Per Second** with zero dynamic allocations.

---

## 1. The Geometry of Memory: O(1) Ring Buffers & Disk Authority

Traditional brokers parse files and maintain complex indexing trees in the heap to locate messages. **La Roca** discards the heap entirely. It relies on **Deterministic Byte Geometry** and OS-level memory-mapped files (`mmap`), transforming file I/O into instantaneous RAM pointer arithmetic.

### 1.1 The Hardware-Aligned Slot

Dynamic memory allocation is the enemy of deterministic latency. Topics in La Roca are pre-allocated contiguous memory blocks mapped directly to NVMe storage. Every message lives inside a mathematically rigid slot.

* **Zero Parsing Overhead:** No JSON metadata, no variable-length framing on the read path.
* **The Structural Contract:** `[Status (1B)] [Sequence (8B)] [Routing Key (KB)] [Payload (NB)]`
* **SIMD Key Alignment:** The Routing Key (`X-Roca-Key`) defaults to 16 bytes. This is not arbitrary; it ensures 128-bit SIMD alignment, allowing the hardware to extract or filter stream topologies in a single CPU clock cycle without cache boundary penalties.

```mermaid
graph LR
    subgraph "The Mmap Ring Buffer (e.g., 64MB Contiguous RAM)"
        direction LR
        H[Header<br/>256b] --- S0[Slot 0<br/>MsgSize] --- S1[Slot 1<br/>MsgSize] --- S2[Slot 2<br/>MsgSize] --- S3[Slot N<br/>...]
    end
    
    subgraph "Data Slot Anatomy"
        S1 -.-> Anatomy
        Anatomy[0x02: READY<br/>--- 8b Seq ---<br/>16b X-Roca-Key<br/>--- Payload ---]
    end

    style H fill:#212529,stroke:#adb5bd,stroke-width:2px,color:#fff
    style S0 fill:#d1e7dd,stroke:#0f5132,stroke-width:2px
    style S1 fill:#d1e7dd,stroke:#0f5132,stroke-width:2px
    style S2 fill:#cfe2ff,stroke:#084298,stroke-width:2px
    style S3 fill:#f8d7da,stroke:#842029,stroke-width:2px
    style Anatomy fill:#fff3cd,stroke:#856404,stroke-dasharray: 5 5
```

### 1.2 The $O(1)$ Addressing Formula

Because messages are fixed-size, the subscriber engine never parses or scans the file. It resolves the exact physical memory address for any sequence in pure $O(1)$ time using modulo arithmetic. This mathematical certainty is why consuming message sequence `5,000,000` takes the exact same number of nanoseconds as reading sequence `1`.

$$Address(sequence) = BaseAddress + 256 + ((sequence \pmod{MaxMessages}) \times MessageSize)$$

### 1.3 Disk Authority & Immutability

To protect this $O(1)$ geometry from deployment misconfigurations (e.g., poisoned environment variables during a Kubernetes pod restart), La Roca enforces **Disk Authority**. The engine tattoos the exact `MsgSize`, `MaxMsgs`, and `KeySize` into the first 24 bytes of the binary file header. Upon boot, the C/ASM boundaries read the disk first, guaranteeing offset math remains permanently pristine.

---

## 2. Lock-Free Concurrency & Hardware Routing

### 2.1 The `lock xadd` Atomic Engine

High-throughput systems are usually bottlenecked by OS-level Mutexes or Semaphores when multiple threads or processes attempt to publish simultaneously. La Roca operates entirely lock-free.

* **Hardware Arbitration:** Instead of putting processes to sleep, La Roca delegates concurrency control directly to the CPU's memory controller using the `lock xadd` instruction.
* **Zero-Wait Injection:** Multiple publishers hit the `mmap` header simultaneously. The CPU atomic guarantees that each publisher receives a unique, monotonically increasing Sequence ID in a fraction of a nanosecond, instantly reserving their exclusive memory slot.
* **Memory Barriers:** To prevent modern out-of-order execution CPUs from reordering memory writes, the engine utilizes `sfence` (Store Fence) after writing the payload, ensuring the `READY` status byte is only visible to subscribers once the payload is fully committed to RAM.

```mermaid
graph TD
    subgraph "Lock-Free Injection Pipeline"
        P1[Publisher A] -->|lock xadd| Tail[Global Tail: Seq 42]
        P2[Publisher B] -->|lock xadd| Tail
        
        Tail -.->|Yields 42| SlotA[Write Slot 42]
        Tail -.->|Yields 43| SlotB[Write Slot 43]
        
        SlotA -->|sfence| R1[Status = READY]
        SlotB -->|sfence| R2[Status = READY]
    end
    
    style Tail fill:#f96,stroke:#333,stroke-width:2px
    style SlotA fill:#d1e7dd,stroke:#0f5132
    style SlotB fill:#cfe2ff,stroke:#084298
    style R1 fill:#198754,color:#fff
    style R2 fill:#198754,color:#fff
```

### 2.2 The $O(\log N)$ Topic Resolution

Dynamic topic routing typically implies heavy hash maps. La Roca uses an L1-cache aligned, contiguous array of 24-byte entries (16 bytes for the name, 8 bytes for the mmap pointer). Topics are kept strictly alphabetized via right-shifting memory blocks during auto-provisioning. This allows the router to locate any topic in memory via **Binary Search**, keeping pointer chasing strictly within the processor's fastest cache.

---

## 3. The Syscall Router: Life without Libc

Most modern brokers are shackled to the heavy abstractions of the C Standard Library (`libc`) or bulky language runtimes. **La Roca** severs this dependency. By executing raw `syscall` instructions directly against the Linux kernel, we achieve a statically pure, "Zero-Libc" architecture.

### 3.1 Strict L7 Routing & Endianness Bitmasking

Parsing HTTP headers string-by-string is slow. La Roca's router (`route_api.asm`) leverages 64-bit register bitmasking and Little-Endian comparative math to route Layer 7 traffic in a single CPU cycle.

* Instead of comparing strings, it loads the first 4 bytes of the socket buffer into the `EAX` register and compares them as a raw hexadecimal integer: `cmp eax, 0x20544547` (which translates perfectly to `"GET "`).
* Illegal verbs (e.g., `DELETE`, `PUT`) instantly trigger an elegant HTTP `400 Bad Request` fallback, dropping the payload while preserving HTTP/1.1 keep-alive compliance without allocating error objects.

In v1.4.0, the pure parsing logic was extracted into `parse_http_request.asm` (no syscalls, no handlers, no side effects) so it can be fuzzed independently of the engine. Delivery on `/sub` also switched from `sys_write` to zero-copy `sys_sendfile`: the topic FD is now kept open in the registry, and `locate_message` returns the payload's file offset + length without copying it into user space.

### 3.2 The Hot Loop (Batching & MPUB)

To bypass the physical limits of the TCP loopback interface, La Roca introduces batched endpoints (`/mpub` and `/batch`).
When ingesting a multi-publish payload separated by `\n`, the engine establishes an Assembly "Hot Loop". On AVX2-capable CPUs it scans the raw socket buffer with a SIMD path — broadcasting the delimiter with `vpbroadcastb`, comparing 32 bytes at once with `vpcmpeqb`, and extracting the match offset with `vpmovmskb` + `tzcnt`; on CPUs without AVX2 it falls back to a scalar byte-by-byte scan. The path is chosen at boot by `src/core/cpu_features.asm` (`cpuid`/`xgetbv`). This reduces network syscalls by 99%.

```mermaid
graph LR
    subgraph "Zero-Libc Network Stack"
        Kernel[Linux Kernel<br/>Epoll TCP Stream] -.->|sys_read| Buffer[Pre-Allocated RAM]
        Buffer -->|Little-Endian Mask| Router{O(1) HTTP Router}
        Router -->|Illegal Verb| Drop[HTTP 400 Fallback]
        
        Router -->|POST /mpub| MPUB[Hot Loop Ingestion]
        MPUB -->|Extract X-Roca-Key| Ring[Ring Buffer mmap]
    end
    
    style Drop fill:#f8d7da,stroke:#842029,stroke-width:2px
    style Ring fill:#d1e7dd,stroke:#0f5132,stroke-width:2px
    style Kernel fill:#cfe2ff,stroke:#084298
```

---

## 4. The Distributed Grid (v1.5.0)

v1.5.0 adds horizontal topology management without a proxy, an external
consensus store, or a single dynamic allocation. Both planes share the same
single-threaded `epoll` reactor.

### 4.1 The Control Plane: 16-Byte Heartbeats & `cluster.idx`

Each node opens a non-blocking UDP socket bound to `ROCK_GOSSIP_PORT` (default
`8081`) and registers it in the master epoll tree. Peers come either from
`ROCK_PEERS` (static numeric IPv4 list, Docker Compose deployments) or from
zero-libc DNS discovery of the headless Kubernetes service (see §4.5). Every
`HEARTBEAT_INTERVAL_MS` (100ms) the node unicasts a fixed 16-byte frame:

```text
[NodeID u32][Epoch u32][Flags u32][Partitions u32]
                              │           └─ 32-bit ownership bitmask
                              ├─ ALIVE | LEADER | AUTHORITATIVE
                              └─ monotonic sender sequence
```

`topics/cluster.idx` is a 4KB `MAP_SHARED` file. Because `NodeID ∈ [0,255]`,
the receive path commits a heartbeat with one unaligned 16-byte store
(`movdqu`) at `NodeID * 16`. There is no JSON, no hash map, and no lock on the
UDP path. Liveness timestamps are kept in a separate 256-entry array so the raw
wire frame remains byte-for-byte intact for tests and debugging.

The reactor drains at most `GOSSIP_DRAIN_MAX` datagrams per epoll notification
before returning to TCP, preventing a UDP flood from starving the data plane.

Every accepted heartbeat is also a **source-address capture**: `recvfrom` fills
a `sockaddr_in` scratch and the sender's IPv4 is committed into
`node_addrs[NodeID]` (an address registry indexed by `node_id`, with the
data-plane port baked in). Authoritative topology frames are excluded from the
capture because they carry a foreign slot id — only plain beacons prove where a
node lives.

### 4.2 Raft-Lite: Deterministic Election & Failover

The FSM (`raft_fsm.asm`) runs once per epoll cycle after a single
`CLOCK_MONOTONIC` sample. Its policy is intentionally simpler than full Raft:

1. **Election:** if no leader heartbeat arrives within `ELECTION_TIMEOUT_MS`
   (500ms), the node scans `cluster.idx` and the highest recent `NodeID`
   becomes `LEADER`. Ties cannot happen because IDs are unique.
2. **Supremacy:** a leader steps down if a higher `NodeID` is alive and recent,
   so a late-booting high-ID node wins without an election storm.
3. **Failover:** the leader marks any peer with no heartbeat for
   `FAILOVER_TIMEOUT_MS` (1000ms) as dead, immediately evacuates its partition
   bits to the next alive node, then runs a deterministic rebalance
   (`partition P -> P-th alive NodeID`) and broadcasts authoritative frames.
4. **Follower duty:** any `LEADER` frame resets the election timer and forces
   `FOLLOWER`; `AUTHORITATIVE` frames overwrite the local `cluster.idx` slot
   in O(1).

### 4.3 The Data Plane: `/meta` and 307 Redirects

`GET /meta` is intercepted by a 64-bit L1 comparison in `parse_http_request` and
never reaches the topic parser. `meta_json.asm` scans the map twice: once to
count live nodes, once to serialize them with a custom `uint32 -> ASCII`
routine into a fixed `.bss` buffer (`META_BODY_SIZE`). The HTTP header contains
a four-digit zero-padded `Content-Length` placeholder that is overwritten in
place, so no string shifting or heap allocation is needed. Each node entry also
carries the IP captured into `node_addrs` by the gossip receive path, so a
Smart Client can route directly after one topology fetch:

```json
{"cluster_size":2,"leader":2,"nodes":[{"id":1,"part":5,"ip":"172.31.0.11"},{"id":2,"part":2,"ip":"172.31.0.12"}]}
```

When a `pub`/`sub` key begins with `F` (the Story 1.2 foreign-partition
simulation), `route_api.asm` delegates to `handle_redirect.asm`. The handler
first resolves the **live partition owner** with `find_foreign_owner` — the
lowest ALIVE node (not self) owning a partition bit the local node does not
own — and formats its registry IP for the `Location: http://<owner>:8080<uri>`
header, assembling the response in a bounded 4KB scratchpad with `rep movsb`.
When no foreign owner exists (single node, or the node owns every partition)
the redirect falls back to the static `ROCK_REDIRECT_IP:ROCK_REDIRECT_PORT`.
URIs beyond `REDIRECT_MAX_URI` are rejected with `414 URI Too Long` before any
overflow. The handler always closes the socket, preserving file-descriptor
hygiene.

```mermaid
graph LR
    C[Smart Client] -->|GET /meta| N1[Node 1]
    C -->|hash key -> direct TCP| N2[Node 2]
    C -.->|wrong node| N1
    N1 -.->|307 Location| C
    N1 <-->|UDP heartbeat :8081| N2
    N1 --- M1[(cluster.idx 4KB)]
    N2 --- M2[(cluster.idx 4KB)]
```

### 4.4 Multi-Node Testing & Scaled Grid Orchestration

To validate the scaled service under real conditions without polluting the host,
La Roca uses two Docker-native facilities (`AGENTS.md` compliant):

1. **`docker-compose.grid.yaml`:** Orchestrates a deterministic 3-node cluster
   (`172.31.77.101`–`103`) with gossiping, isolated subnets, and mapped debug ports.
2. **`test_scaled_cluster_e2e.py`:** An automated 5-phase test suite verifying
   unanimous highest-ID leader election, dynamic partition redistribution, 307
   zero-hop redirects, and sub-second leader failover upon node eviction.

### 4.5 Kubernetes-Native Scaling: DNS, Pod Identity & Reconciliation

The grid needs no static topology. Three zero-allocation mechanisms make the
binary StatefulSet-native:

1. **Zero-libc DNS discovery (`dns_resolve.asm` + `dns_wire.asm` + `dns_conf.asm`).**
   When `ROCK_PEERS` is empty and `ROCK_DNS_NAME` is set, the engine builds a
   raw DNS `A` query (12-byte header, `RD=1`, `QDCOUNT=1`, length-prefixed
   labels) in a fixed `.bss` buffer and exchanges it over UDP with a bounded
   cycle: `SO_RCVTIMEO` 2s, two attempts with a 250ms backoff. The bounded
   answer parser extracts up to `MAX_PEERS` IPv4 records, skipping CNAME/AAAA
   records and compression pointers; malformed responses are dropped without
   ever over-reading. The resolver address comes from `ROCK_DNS_SERVER` or the
   first `nameserver` in `/etc/resolv.conf`. The same socket cycle also
   captures the node's own source IP via `connect` + `getsockname` (used to
   keep `self` out of the peer table).

2. **Pod-ordinal identity (`node_identity.asm` + `pod_ordinal.asm`).** The
   chart injects `ROCK_POD_NAME` through the Downward API; a pure right-to-left
   decimal-run parser extracts the trailing ordinal (`la-roca-engine-7` -> 7)
   so each replica boots with a stable `node_id` (and therefore a stable
   `cluster.idx` slot at `NodeID * 16`). Explicit `ROCK_NODE_ID` keeps
   precedence for Docker Compose grids; invalid names warn and fall back to
   `DEFAULT_NODE_ID`.

3. **Dynamic peer reconciliation (`peer_reconcile.asm`).** Every
   `PEER_RECONCILE_MS` (5000ms) the reactor idle path re-issues the DNS query
   into a scratch table and diffs it against `peer_addrs`: keeps
   still-resolving peers, appends newly-seen IPs, drops vanished ones, always
   excluding self. A no-op diff rewrites nothing (election state stays
   untouched); on a real diff the validated table is copied and `peer_count`
   is published last, so heartbeat TX only ever observes a complete
   `sockaddr_in`.

### 4.6 Lifecycle: `signalfd` Shutdown & Readiness Gating

Day-2 operations are synchronous by design — no POSIX signal handlers, which
are unsafe in pure Assembly:

* **Graceful shutdown (`signal_shutdown.asm`).** At boot the engine blocks
  `SIGTERM`/`SIGINT` with `rt_sigprocmask` and converts them into a readable
  file descriptor via `signalfd4` registered in the master epoll tree. When the
  event fires, the handler clears `engine_ready_flag`, closes the TCP listener,
  and keeps pumping client sockets until the epoll goes idle or a 2s deadline
  expires. Then it flushes every topic `mmap` plus `cluster.idx` with
  `msync(MS_SYNC)` and terminates via `exit_group(0)` — no 30s `SIGKILL`
  timeout, no torn headers.
* **Readiness probe (`handle_ready.asm`).** `GET /ready` is intercepted in L1
  (the same 64-bit-mask technique as the router) and answers from two static
  `.data` strings: `200 OK` while `engine_ready_flag == 1`, `503 Service
  Unavailable` while booting or draining. Kubernetes can therefore route
  traffic only to fully initialized pods and cut endpoints the instant
  draining starts, while `/live` keeps reporting bare event-loop liveness.

---

## 4.7 Storage Engine v2, Worker Plane & Dynamic Growth (v2.0.0)

### Header v2 (256 bytes, disk authority)
Every `<topic>.log` starts with a versioned header: `claim_seq` (+0),
`msg_size` (+8), `max_messages` (+16), `key_size` (+24), magic `"LRC2"` (+32),
version `2` (+36), `map_size` (+40), `committed_tail` (+48),
`consumer_head` (+56) and `flags` (+64, bit 0 = append-only grow). Geometry is
read per topic from this header, never from process-wide defaults, and v1 or
corrupt files are rejected instead of reinterpreted.

### Slot v2 and crash recovery
Each slot carries a 73-byte preamble before the fixed-width key:
`[Status:1][Seq:8][HasTrace:1][Traceparent:55][PayloadLen:4][CRC32C:4]`.
The CRC32C (hardware SSE4.2 when available, scalar otherwise) covers
`Seq..PayloadLen + Key + Payload`. Boot recovery scans `committed_tail` up to
`claim_seq` with all workers quiesced, zeroing the first torn slot and
reconciling both counters. `/sub` and `/batch` return the exact `PayloadLen`,
and `traceparent` is echoed when the publisher supplied one.

### Consumer groups (`<topic>.idx`)
A companion 4KB file holds 512 groups x 8 bytes: the next unread sequence per
group. `GET /sub/<topic>` (no sequence) with `X-Roca-Group: <0-511>` resumes a
group; `GET /sub/<topic>/<seq>` with the header commits `seq + 1`. The offset
advances only after a complete `sendfile` (at-least-once), and group 0 drives
`consumer_head` backpressure.

### Worker plane (`SO_REUSEPORT`)
Several single-threaded processes can share TCP `:8080`; the kernel distributes
connections. Worker 0 (`ROCK_WORKER_ID=0`) alone binds UDP `:8081` and runs the
Raft-Lite FSM; siblings map `cluster.idx` read-only, skip boot recovery, and
discover topics lazily on registry misses. `ROCK_CPU_CORE=<0-1023>` pins a
worker with `sched_setaffinity`.

### Dynamic growth (`ROCK_RETENTION_MODE=grow`)
Grow topics use linear append-only addressing (`slot = 256 + seq * msg_size`),
so changing the slot count never relocates historical messages. At 90% use,
`hot_resize` runs `ftruncate` + `mremap(MREMAP_MAYMOVE)`, republishes the header
geometry and resyncs the registry; past `ROCK_MAX_TOPIC_BYTES` publishes answer
`507 Insufficient Storage`. Grow mode is strictly single-worker because
`mremap` invalidates sibling VMAs.

## 5. Engineering with an "Alien" Junior (The AI Methodology)

Building a production-ready HTTP Router and Lock-Free Ring Buffer in pure x86_64 Assembly in 2026 is often dismissed as a "lost art." **La Roca** resurrected this discipline through a symbiotic methodology: pairing a Senior Systems Architect with a high-reasoning AI agent. The AI was treated strictly as an "Alien Junior"—a high-speed instruction synthesizer operating under uncompromising architectural constraints.

### 5.1 System V ABI Strictness & Stack Shields

To eliminate the "algorithmic drift" common in LLM-generated code, we enforced rigid register topology. However, Assembly is unforgiving. During the v1.3.0 Stream Processing upgrade, a critical System V AMD64 ABI violation occurred: the 5th parameter (`r8` - Dest Key Buffer) clobbered the `mmap` base pointer.

This was solved through strict **Tactical Stack Shielding**, re-pinning base pointers to non-volatile registers (`r12`) and manually auditing every `push`/`pop` balance to ensure the execution state survived nested subroutine jumps.

A second ABI bug surfaced under concurrency stress: in the `/mpub` epilogue, the stack-pointer fix-up (`add rsp, 32`) was emitted *before* the `pop` sequence, so the callee-saved registers (`r12`–`r15`, `rbx`) were restored from the wrong offsets. The engine hung — the event loop stayed alive but stopped answering. The fix moved the `add rsp, 32` *after* the pops, matching the convention of every other handler. The canonical pins for each register across `syscall`/`call` boundaries are documented in `docs/REGISTER_TOPOLOGY.md`.

### 5.2 Security Hardening & Fuzzing

In the absence of a high-level compiler’s safety nets, we relied on a brutal **Test-Driven Assembly** workflow to catch memory violations before they reached the disk.

* **Header Overflows:** Giant routing keys (e.g., 1000 bytes) are instantly intercepted and safely truncated to `ROCK_KEY_SIZE` via the `cmovg` instruction, preventing buffer overflows into adjacent slots.
* **Delimiter Flooding:** The `/mpub` endpoint is shielded against "Empty Message Bombs" (consecutive `\n` flooding) via hardware-level zero-length guards (`test r8, r8 / jz .skip`), ensuring the Ring Buffer sequences are never wasted by malicious or malformed payloads.
* **Parser Fuzzing (v1.4.0):** `parse_http_request` is extracted as a pure, side-effect-free parser and fuzzed via an AFL++ harness (`make fuzz`), with a local no-crash smoke test (`tests/test_fuzz_smoke.sh`) for CI.

---

## 6. Future Horizons: The BlockMaker Roadmap

La Roca is designed to be the circulatory system of a high-performance microservices architecture. Our roadmap focuses on expanding hardware-level capabilities while maintaining our strictly minimal footprint:

* **⚡ JIT Stream Processor:** Integrating eBPF/Wasm runtimes directly into the mmap consumer path for on-the-fly payload transformations.
* **📡 io_uring Migration:** Transitioning from standard synchronous syscalls (`epoll`) to Linux `io_uring` for true asynchronous, zero-copy I/O.
* **🌍 Aarch64 Porting:** Bringing La Roca’s ~14KB (stripped) efficiency to ARM64 architectures, targeting high-density AWS Graviton instances.

---

## 🛡️ Engineered by BlockMaker

**La Roca Micro-PubSub** is a statement against software bloat and a return to deterministic, instruction-level engineering.

* **Design & Architecture:** Fernando Ezequiel Mancuso
* **Organization:** [BlockmakerCompany](https://github.com/BlockmakerCompany)
* **Release:** November 2026 | v1.5.0 (Distributed Grid)
* **Inquiries:** For industrial integration or low-level consulting, reach out via [GitHub Issues](https://github.com/BlockmakerCompany/la-roca-pubsub/issues).

> *"The best way to understand how a computer works is to stop asking the operating system for permission and start giving it orders."*
> — **The BlockMaker Manifesto**

---

## 🛡️ Lead Architect

**Fernando Ezequiel Mancuso**
*Systems Architect & Low-Level Specialist*
[LinkedIn Profile](https://www.linkedin.com/in/fernando-ezequiel-mancuso-54a2737/)

> "The distance between the metal and the code is where true efficiency lives."
> — **BlockMaker Philosophy**