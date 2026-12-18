# Architecture Decision Record: Production Readiness & Boundaries

**Project:** La Roca Micro-PubSub (x86_64 Linux Assembly)  
**Status:** Active (Baseline v1.4.0 → v1.5.0+)  
**Core Invariants:** Zero `libc`, zero heap allocations, flat p99.9 latency, sub-20 KB static ELF binary.

This document establishes the engineering boundaries for Production Readiness (Day-2 operations, observability, resilience, security, and distribution). Every requirement is explicitly classified into one of three categories: **Native Roadmap**, **Delegated to Infrastructure**, or **Explicit Non-Goals**.

---

## 1. Native Roadmap (Implemented in x86_64 Assembly)

Capabilities that protect data integrity, prevent process crashes, or enable deterministic Day-2 operations without polluting the L1 hot path.

| Capability | Assembly Implementation Strategy | Target |
| :--- | :--- | :---: |
| **Graceful Shutdown** | Register `sys_signalfd` (`SIGTERM`, `SIGINT`) in the master `epoll` loop. Stop `accept()`, drain in-flight sockets, execute `sys_msync` on `mmap` regions, and exit cleanly. | v1.5.0 |
| **Differentiated Health Checks** | Keep `/live` (process liveness) and `/stats`; add `/ready` returning `200 OK` only after `mmap` files and `cluster.idx` are initialized and synced. | v1.5.0 |
| **Explicit Backpressure & Timeouts** | Return pre-allocated `.rodata` `503 Service Unavailable` / `429 Too Many Requests` when internal rings saturate. Enforce `SO_RCVTIMEO`, `SO_SNDTIMEO`, `TCP_NODELAY`, idle keep-alive timeouts, and strict header/body byte ceilings against Slowloris attacks. | v1.5.0 |
| **Binary Hardening & Contracts** | Strict bounds checking across HTTP/payload parsers, continuous TCP fuzzing in CI, formal OpenAPI 3.0 spec (`/v1/...`), signed release binaries, and published SHA-256 checksums. | v1.5.0 |
| **Chaos & Regression Suite** | Automated CI gates running `bench.go` for throughput/latency regressions alongside `SIGKILL` and network partition chaos tests. | v1.5.0 |
| **Verifiable Crash Recovery** | Hardware-accelerated `crc32` (x86_64 SSE4.2) block checksums in `mmap` storage with deterministic validation and tail-truncation recovery on boot after `SIGKILL` or power loss. | v1.6.0 |
| **Multi-Core Scaling** | Support `SO_REUSEPORT` to run independent single-threaded La Roca worker processes sharing port `:8080`, delegating connection distribution to the Linux kernel with zero user-space locks. | v1.6.0 |
| **W3C Trace Context** | Passive extraction of the fixed 55-byte `traceparent` HTTP header on `/pub` and zero-allocation propagation as metadata on `/sub` (no tracing SDK). | v1.6.0 |

---

## 2. Delegated by Architecture (Gateway / Sidecar / Infra)

Mandatory Enterprise capabilities that belong to the perimeter or control plane rather than the core Pub/Sub data plane.

* **TLS 1.3, mTLS & Perimeter Auth:** Delegated to a dedicated Gateway or Sidecar (e.g., Nginx, Caddy, Envoy, or a separate La Roca Gateway). Implementing cryptographic handshakes and X.509 validation from scratch in pure Assembly introduces unacceptable CVE risk and breaks the binary size invariant.
* **OpenTelemetry (OTLP / gRPC) Metrics:** La Roca exposes atomic `.bss` counters (RED metrics, queue depth, open FDs) via a plain-text `/metrics` endpoint (Prometheus exposition format). An external OpenTelemetry Collector handles scraping and OTLP conversion.
* **Structured Log Shipping:** The broker emits minimal lifecycle and critical error events to `stdout`/`stderr` (strictly off the hot path). JSON enrichment, buffering, and shipping are delegated to external agents (e.g., Vector, FluentBit).
* **Hot Snapshots & Storage Maintenance:** Delegated to filesystem-level atomic snapshots (ZFS/LVM) or a standalone offline CLI utility, keeping compaction I/O isolated from the real-time network loop.

---

## 3. Explicit Non-Goals (Design Decisions)

Capabilities intentionally excluded because they violate the mechanical sympathy and design philosophy of La Roca.

* **High-Level Runtimes or `libc` (C / Go / Rust):** Permanently excluded. Zero dependencies, deterministic register topology (`R12`/`R13`), and direct Linux syscall ABI are non-negotiable core invariants.
* **In-Process Hot-Reload (`SIGHUP`):** Avoided by design. Because a 15.4 KB static binary boots in microseconds and scales via `SO_REUSEPORT`, zero-downtime rolling restarts (spawn new instance → drain old instance) are simpler, safer, and eliminate mutable runtime configuration state.
* **ARM64 (AArch64) Support in This Repository:** In pure Assembly, cross-architecture support is not a compiler flag—it requires a 100% rewrite of registers, ABI conventions, and SIMD instructions (NEON instead of AVX2). If pursued, ARM64 will live as a separate sibling codebase.
* **Native gRPC / Protobuf Serialization:** Excluded due to framing/parsing overhead and dependency weight that would degrade flat p99.9 latency.

---

## 4. Optional Ecosystem Integration: Concrete (Shared-Memory First Bridge)

**Status:** Approved for v1.6.0  
**Scope:** Optional, zero-copy interoperability between **La Roca Micro-PubSub** (sequential event stream) and **Concrete** (distributed shared-memory state).

La Roca Micro-PubSub and Concrete remain strictly independent binaries with zero mutual runtime dependencies. All existing HTTP/REST interfaces (`/pub`, `/mpub`, `/sub`, `/meta`, `/live`, `/ready`) and the v1.5.0 Distributed Grid remain unchanged. Concrete integration is strictly **opt-in at boot** and operates exclusively through **POSIX Shared Memory (`/dev/shm/concrete.data`)** plus Concrete's 1-byte loopback wake-up trigger—never coupling La Roca to Concrete's inter-node UDP Wire Protocol v2.

### 4.1. Zero-Cost Opt-In Invariant & Port Isolation
* **Disabled by Default:** If `ROCK_CONCRETE_ENABLED` is unset or `0` at startup, La Roca opens no additional sockets, creates no `/dev/shm` mappings, and schedules no background scans. A single branch-predicted 1-byte `.bss` flag (`concrete_enabled`) gates all bridge logic with near-zero CPU overhead.
* **Port Non-Collision Contract:** Because La Roca v1.5.0 binds TCP `:8080` (Data Plane) and UDP `:8081` (Control Plane Gossip), co-located Concrete sidecars MUST configure a non-overlapping base port (standard contract: `CONCRETE_PORT=9090`, placing Concrete's mesh socket on `0.0.0.0:9090` and its local IPC wake-up socket on `127.0.0.1:9091`).

### 4.2. Shared-Memory Boundary & Block 0 Reservation
* **Application Plane (`mmap` Only):** Co-located services interact with Concrete strictly via the 4096-byte `/dev/shm/concrete.data` slab (`64` blocks × `64` bytes, cache-line aligned). Concrete's 80-byte Wire Protocol v2 (`"CONC"`) remains strictly internal to Concrete-to-Concrete mesh replication.
* **Block 0 Guillotine (`1..63` Only):** Concrete reserves bytes `0x0000..0x000F` inside Block 0 for engine coordination metadata (`OFFSET_DIRTY = 8`, the 64-bit active dirty-block bitmap). La Roca strictly enforces **`1 <= block_id <= 63`** across all HTTP headers and routes, immediately rejecting `block_id == 0` or `> 63` with `400 Bad Request` so `OFFSET_DIRTY` is never corrupted.

### 4.3. Bidirectional Data Flows

| Direction | Use Case | Mechanism & Concurrency Guarantees |
| :--- | :--- | :--- |
| **Egress** (REST → Concrete SHM) | External HTTP producer materializes state for internal SHM consumers and remote Concrete mesh peers. | On `POST /pub` or `/mpub` with `X-Concrete-Block: <1-63>`, La Roca persists to topic `mmap` as usual, copies 64 zero-padded payload bytes into `[concrete_shm_base + (block_id << 6)]` (and into its local `.bss` shadow slab), executes `sfence`, atomically marks the dirty bitmap via `lock bts qword [concrete_shm_base + 8], rcx`, and fires a non-blocking 1-byte UDP wake-up datagram (`MSG_DONTWAIT`) to `127.0.0.1:(CONCRETE_PORT + 1)`. Concrete autonomously drains the bitmap, stamps its monotonic HLC sequence, and replicates across the mesh. |
| **Ingress: Direct State** (Concrete SHM → REST) | External HTTP client reads latest internal SHM state on demand. | `GET /state/<1-63>` reads 64 bytes from `[concrete_shm_base + (block_id << 6)]` in $O(1)$ using an **AVX2 stabilized double-read loop** (two 64-byte `YMM` loads separated by `lfence`, verified via `vpcmpeqb` + `vpmovmskb`, bounded to 3 retries) to mitigate torn reads against concurrent `rep movsb` writes without requiring an in-SHM lock. |
| **Ingress: State-to-Stream** (Concrete SHM → `/sub`) | Internal or remote Concrete block mutations feed external `GET /sub` stream consumers. | When `ROCK_CONCRETE_INGRESS_TOPIC` is configured, an `epoll`-registered `timerfd` triggers a ~40ns L1-cached AVX2 scan comparing blocks `1..63` in `/dev/shm/concrete.data` against a 4096-byte `.bss` shadow buffer (`concrete_shadow_slab`). Stabilized diffs update the shadow slot and append the 64-byte snapshot to the target topic `mmap` (advancing [topic_mmap + 0]). |

### 4.4. Deterministic Anti-Echo Guard (Zero Wire Flags)
Because Egress writes the outgoing 64-byte payload simultaneously into both `/dev/shm/concrete.data` and La Roca's private `concrete_shadow_slab` in `.bss`, subsequent `timerfd` AVX2 ingress scans observe zero byte divergence (`vpcmpeqb` mask `== 0xFFFFFFFF`) and emit no duplicate stream event. If a remote Concrete node overwrites the block microseconds later with a newer state, the bytes diverge from `concrete_shadow_slab` and La Roca deterministically captures the genuine external transition.

### 4.5. Integration Non-Goals
* **No Mandatory Coupling:** Concrete will never be required to boot, run, or scale La Roca PubSub or its v1.5.0 Distributed Grid.
* **No Wire Protocol v2 Coupling:** La Roca will never craft, parse, or relay 80-byte `"CONC"` UDP frames, nor mix its `R13` message counters with Concrete's `CLOCK_MONOTONIC` nanosecond HLC domain.
* **No Synchronous IPC / Blocking ACKs:** `EAGAIN` or an offline Concrete sidecar on the 1-byte UDP wake-up socket never blocks or fails an HTTP `200 OK` publish response.



### 4.6. Concrete-Accelerated Grid Coordination (Opt-In Control Plane, v2.0.0)
When `ROCK_CONCRETE_ENABLED=1` and `ROCK_CONCRETE_GRID=1` are active, La Roca partitions `/dev/shm/concrete.data` to accelerate cluster telemetry, load-aware routing, and Kubernetes peer discovery without coupling standalone deployments:
* **Slab Partitioning:** Block `0` remains reserved for Concrete's `OFFSET_DIRTY`. Blocks `1..47` (`ROCK_CONCRETE_APP_MAX_BLOCK = 47`) serve application data (`X-Concrete-Block`, `GET /state/<1-47>`, and `concrete_ingress.asm` AVX2 scans). Blocks `48..63` are reserved for up to 16 Grid nodes (`block_id = 48 + node_id`, where `0 <= node_id <= 15`).
* **Single-Writer Owner-Block Invariant:** Only `ROCK_WORKER_ID=0` on node `N` writes to block `48 + N`. Because each control block has a single global writer across the entire mesh, Concrete's monotonic HLC (`seq_clock` + `seq_guard`) propagates updates free of cross-host clock-skew LWW races. Sibling `SO_REUSEPORT` workers and remote nodes read blocks `48..63` directly from L1-cached SHM (`PROT_READ`).
* **Fast-Drain & Pressure Routing:** On `SIGTERM` or ring saturation (`>= 90%` capacity / `507`), `Worker 0` immediately stamps `NODE_FLAG_DRAINING` or `NODE_FLAG_PRESSURE` into its owner block and pokes `127.0.0.1:(CONCRETE_PORT+1)`, allowing peers to halt `307 Temporary Redirect` routing in microseconds rather than waiting for UDP gossip timeouts.

---

## 5. Core Engine Invariants & Storage v2 Constraints (v1.5.0 Preflight Audit)

**Status:** Approved (Supersedes prior draft register and storage assumptions)  
**Scope:** Architectural guardrails verified against the `v1.5.0` x86_64 NASM source tree (`LAROCA_V16_PREFLIGHT_AUDIT.md`) governing the Concrete Bridge (v1.6.0) and Storage Engine v2 / Multi-Core Hardening.

### 5.1. Retraction of "Global Register Topology" (`R12`, `R13`, `R14`)
Prior roadmap drafts assumed engine-wide pinned registers (`R12` = topic `mmap` base, `R13` = sequence counter, `R14` = `cluster.idx`). Code audit confirms that **no callee-saved registers are globally pinned across modules**:
* `R12`–`R15` are strictly **per-call locals** saved and restored in each subroutine's prologue/epilogue (e.g., `publisher.asm` holds `mmap` base in `R15` and payload size in `R13`; `subscriber.asm` holds `mmap` base in `R12` and sequence in `R13`; `reactor.asm` uses `R14` for the active event FD).
* **Authoritative Durable State:** The per-topic sequence counter lives at `[topic_mmap + 0]` (claimed atomically via `lock xadd`), and `cluster.idx` is referenced via the `.bss` global `[cluster_idx_ptr]`.
* **Rule:** All future specifications, ADRs, and TDD assertions MUST reference shared `mmap` header fields and `.bss` globals—never cross-module register pins.

### 5.2. Storage Format v2 (Breaking On-Disk & `/sub` Contract)
Introducing per-slot `PayloadLen`, `CRC32C`, and `traceparent` metadata requires a formal **Storage Format v2** because v1 topic files carry no format version and no payload length:
* **Header v2 (256 Bytes):** Utilize the 224 unused bytes at header offsets `32..255` to store an explicit format magic/version (`"LRC2"`, `version = 2`), `map_size`, `committed_tail`, and per-topic geometry mirrors (`msg_size`, `max_messages`, `key_size`).
* **No Silent Auto-Detection:** On boot, v1 files lacking the v2 header magic MUST be explicitly rejected with a diagnostic error (or migrated offline via a dedicated tool)—never silently reinterpreted.
* **Per-Topic Geometry Authority:** Process-wide `.data` geometry singletons (`rt_msg_size`, `rt_max_messages`, `rt_key_size`, currently overwritten by the last `*.log` scanned at boot) MUST be replaced by per-topic header/struct reads so heterogeneous topics never corrupt one another.
* **Honest Sequence & Backpressure Model:** Separate `[topic_mmap + 0]` (`claim_seq`, incremented before write) from `committed_tail` and a real consumer head (remediating the v1.5.0 bug where backpressure subtracted `[topic_mmap + 8]` = `MsgSize`). Crash recovery resets shared header counters with all workers quiesced.
* **`/sub` Response Length Change:** Once `PayloadLen` is authoritative in slot v2, `GET /sub` (and `/batch`) returns exact message byte lengths rather than the v1 fixed padded size (`msg_size - 9 - key_size`). This eliminates stale-padding leakage and MUST be documented as a client-visible API change.
* **Alignment Note:** With default `key_size = 16`, adding a 64-byte preamble after `[Status:1][Seq:8]` places payloads at offset `89` (`89 mod 64 = 25`), not on a 64-byte cache-line boundary. Specs MUST NOT claim 64-byte payload alignment unless the slot layout explicitly pads to 64B.

### 5.3. L1-Fitted Topic Registry (`32 B` Hot Entry + Parallel Arrays)
* **Immutable Hot Stride:** `topic_registry` (`1024 × 32 B = 32 KiB`) fits exactly inside L1D cache on the binary-search hot path (`search_engine.asm`). Widening entries to 48 bytes (`48 KiB`) spills L1 and degrades every lookup.
* **Extension Pattern:** Keep the hot entry strictly at `32 B` (`[name:16][mmap_ptr:8][fd:8]`) and store cold per-topic metadata (`idx_base`, `map_size`, geometry cache) in **parallel `.bss` arrays** indexed by the same sorted slot position.
* **Single Source of Truth:** Centralize duplicated constants (`ENTRY_SIZE = 32`, `HEADER_SIZE = 256`, `MAX_TOPICS = 1024`) into a single shared `.inc` file.

### 5.4. Multi-Core `SO_REUSEPORT` vs. Dynamic `sys_mremap` Safety Rule
* **Worker Plane Separation:** `SO_REUSEPORT` (socket option `15`) applies **strictly to TCP `:8080`**. Only Worker 0 binds the UDP `:8081` Control Plane gossip socket; sibling workers map `cluster.idx` read-only (`PROT_READ`, `MAP_SHARED`) to serve `/meta` and `307 Redirect` without duplicating Raft-Lite heartbeats.
* **Ring Modulus Immutability:** Slot addressing uses `seq % max_messages`. Dynamically increasing `max_messages` via `sys_mremap` silently relocates every existing message's slot index—causing data corruption.
* **Multi-Process VMA Hazard:** Executing `sys_mremap(MREMAP_MAYMOVE)` in one worker does not resize peer workers' virtual memory areas, causing immediate `SIGSEGV` when peers write past the old boundary.
* **Mandatory Constraint:** Dynamic growth (`ROCK_RETENTION_MODE=grow`) MUST either:
  1. Be **mutually exclusive with multi-worker `SO_REUSEPORT`** at boot (hard fail-fast check) and use an immutable power-of-two slot modulus / append-only addressing; OR
  2. Reserve the maximum VA range at boot (`PROT_NONE`, `ROCK_MAX_TOPIC_BYTES`) and grow via `MREMAP_FIXED` coordinated through a shared header `map_size` QWORD checked before every write.

### 5.5. Reactor, L7 Router, CPU Features & Shutdown Guardrails
* **L1 Prefix Disambiguation (`GET /state` vs. `GET /stats`):** Both routes share the identical 8-byte prefix `GET /sta` (`0x6174732F20544547` LE). The L1 fast path MUST discriminate at byte 8 (`'t'` → `/stats`, `'e'` → `/state`), mirroring `/ready`.
* **Header Capture Hook Location:** `parse_http_request.asm` is a pure route classifier with no request context. `X-Concrete-Block`, `X-Roca-Group`, and `traceparent` capture MUST run in the `handle_pub` / `handle_mpub` / `handle_sub` preambles (prior to the `/mpub` AVX2 newline loop), keeping the SIMD loop branch-free.
* **Reactor `timerfd` & Drain Exclusion:** `reactor.asm` dispatches by explicit FD comparisons (`gossip_fd`, `server_fd`, `signal_fd`). Any `timerfd` added for Concrete shadow scanning MUST be checked before the TCP client fallthrough and **explicitly skipped** in `signal_shutdown.asm`'s drain loop.
* **Explicit Shutdown Flush & `munmap`:** Fix `signal_shutdown.asm`'s `TOPIC_HEADER_SIZE` bug (`32 → 256` bytes) so Header v2 fields are flushed by `sys_msync(MS_SYNC)`. Define `SYS_MUNMAP` in `config.inc` and explicitly flush/unmap `<topic>.idx` (`4096 B`) and `/dev/shm/concrete.data` (`4096 B`) on `SIGTERM`.
* **Independent SSE4.2 Detection:** `cpu_features.asm` currently checks AVX2 (`avx2_supported`) but NOT SSE4.2. Hardware `crc32` MUST gate on a separate `sse42_supported` flag (`cpuid` leaf `1`, `ECX` bit `20`, no `XGETBV` dependency).

