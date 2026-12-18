# Changelog

All notable changes to this project are documented in this file.
The format follows Keep a Changelog and this project uses semantic versioning.

## [v2.0.0] - 2026-12-17

**Bundled release:** Storage Engine v2 (Epic 2), Concrete Bridge (Epic 3),
Consumer Offsets / Multi-Core / Dynamic Growth (Epic 4) and Concrete Grid
Coordination (Epic 5) ship together as v2.0.0. Nothing in the v2 line was
published before this release.

### Added
- **Consumer group offsets (Story 4.1):** companion `<topic>.idx` mapping
  (`4096 B = 512 groups x 8 B`), `X-Roca-Group: <0-511>` capture, group-only
  `GET /sub/<topic>` resume, explicit-seek commit (`<seq> + 1`) only after the
  full `sendfile`, and `HDR_CONSUMER_HEAD` backpressure advance for group 0.
- **Acceptance suite:** `tests/scaling/` covers T4.1.1-T4.1.3 inside Docker
  Compose (restart resume, multi-group isolation/bounds, aborted-send rollback).
- **Multi-core workers (Story 4.2):** TCP `SO_REUSEPORT`, `ROCK_WORKER_ID`
  role split (Worker 0 owns UDP `:8081` and the Raft-Lite FSM; siblings map
  `cluster.idx` read-only), `ROCK_CPU_CORE` affinity, lazy sibling topic
  discovery and race-safe `LRC2` creation.
- **Acceptance suite:** `tests/scaling/` covers T4.2.1-T4.2.2 (4 workers, 80k
  contiguous publishes with a single UDP `:8081` owner; affinity bounds).
- **Dynamic growth (Story 4.3):** `ROCK_RETENTION_MODE=grow` recorded as a
  Header v2 flag, linear append-only slot addressing, 90% `ftruncate` +
  `mremap` hot expansion with registry resync, `ROCK_MAX_TOPIC_BYTES` ceiling
  and `507 Insufficient Storage`; grow mode is strictly single-worker.
- **Acceptance suite:** `tests/scaling/` covers T4.3.1-T4.3.2 (multi-expansion
  historical integrity; ceiling 507 and multi-worker boot exclusion).
- **Storage Engine v2 Phase 0 (Story 2.0):** 256-byte versioned Topic Header
  (`"LRC2"`, version 2, `map_size`, `committed_tail`, `consumer_head`), strict
  rejection of v1/corrupt topic files, per-topic geometry reads, parallel
  `.bss` registry metadata (`topic_map_size`, `topic_idx_base`), and
  full-length `msync` + `munmap` teardown on shutdown.
- **Acceptance suite:** `tests/storage_v2/` covers T2.0.1-T2.0.4 inside Docker
  Compose plus `tests/unit/` C tests for the registry and backpressure claim.
- **Verifiable crash recovery (Story 2.1):** Slot v2 preamble
  (`HasTrace`/`Traceparent`, exact `PayloadLen`, hardware-or-scalar `CRC32C`),
  `sse42_supported` CPUID detection, zero-padded keys, quiesced boot recovery
  reconciling `claim_seq` with `committed_tail`, and exact-length `/sub` +
  `/batch` delivery via `crc32.asm` / `crc32_guard.asm`.
- **Acceptance suite:** `tests/storage_v2/` now also covers T2.1.1-T2.1.4
  (CRC vectors, exact lengths, torn-tail reconciliation, 10-round SIGKILL
  chaos) and the grid redirect test waits for live topology before asserting.
- **W3C Trace Context propagation (Story 2.2):** passive `traceparent` capture
  on the `/pub` and `/mpub` preambles (`trace_context.asm`, bounded and
  case-insensitive), persisted in the Slot v2 preamble (`HasTrace` + 55 bytes,
  covered by CRC32C) and echoed conditionally as an HTTP response header by
  `/sub`; malformed or truncated values are silently ignored.
- **Acceptance suite:** `tests/storage_v2/` now also covers T2.2.1-T2.2.2 plus
  `tests/unit/test_trace_context.c` for the capture and slot-stamping contract.
- **Concrete Bridge bootstrap (Story 3.1):** opt-in `ROCK_CONCRETE_ENABLED`
  bootstrap (`concrete_config.asm`) mapping the 4096-byte
  `/dev/shm/concrete.data` slab behind a strict size guard, with
  `CONCRETE_PORT` validation and `msync` + `munmap` teardown on `SIGTERM`;
  zero syscalls when disabled.
- **Acceptance suite:** new `tests/concrete/` harness covers T3.1.1-T3.1.3
  inside Docker Compose.
- **Concrete egress (Story 3.2):** `X-Concrete-Block: <1..63>` capture on the
  `/pub` and `/mpub` preambles (`concrete_header.asm`), 64-byte zero-padded
  materialization into `/dev/shm/concrete.data` plus the anti-echo shadow
  slab, `sfence` + `lock bts` dirty bitmap and a non-blocking 1-byte UDP
  wake-up to `127.0.0.1:(CONCRETE_PORT + 1)` (`concrete_egress.asm`); Block 0
  and malformed values answer `400`.
- **Acceptance suite:** `tests/concrete/` now also covers T3.2.1-T3.2.4
  (egress materialization, guillotine, custom port, disabled no-op).
- **Concrete direct state reader (Story 3.3):** `GET /state/<1..63>` served by
  `handle_state.asm` with `/stats` disambiguation in the L1 router; 64-byte
  payloads read through an AVX2 stabilized double-read (`lfence` +
  `vpcmpeqb`, bounded retries) in `concrete_state.asm`; Block 0 and malformed
  ids answer `400`, a disabled bridge answers `503`.
- **Acceptance suite:** `tests/concrete/` now also covers T3.3.1-T3.3.3
  (slab read, `/stats` routing, bounds, disabled 503).
- **Concrete ingress scanner (Story 3.4):** `ROCK_CONCRETE_INGRESS_TOPIC` arms a
  1 ms `timerfd` in the master epoll set; an AVX2 shadow-diff scan
  (`concrete_scan.asm`) streams stabilized 64-byte block snapshots into the
  target topic with deterministic anti-echo, and the shutdown drain explicitly
  skips the timerfd.
- **Acceptance suite:** `tests/concrete/` now also covers T3.4.1-T3.4.3
  (anti-echo, external diff streaming, drain exclusion, idle default).
- **Concrete Grid slab partitioning (Story 5.1):** opt-in
  `ROCK_CONCRETE_GRID=1` reserves Concrete blocks `48..63` for 64-byte
  `"LRG2"` node telemetry while clamping application blocks to `1..47`
  (`ROCK_CONCRETE_APP_MAX_BLOCK`, downward only), validating
  `ROCK_NODE_ID: 0..15`, and isolating Grid blocks from HTTP egress
  (`400` on spoof) and the ingress scanner. Worker 0 publishes
  `topic_count`, `total_claim_seq`, `max_topic_lag` and `max_util_permille`
  every `ROCK_CONCRETE_GRID_MS` (default `50`) with `lock bts` + UDP wake-up.
- **Fast drain and pressure routing (Story 5.2):** `SIGTERM` flips the owner
  slot to `DRAINING` before the 2 s TCP drain; `PRESSURE` latches at 900‰ and
  releases below 800‰; `/meta` gains per-node `state`, `lag` and `util`, and
  `307` selection excludes draining peers and prefers the healthy lowest-util
  peer.
- **Zero-DNS Grid peer discovery (Story 5.3):** Worker 0 hydrates
  `cluster.idx` and the address registry from SHM slots (no DNS syscall),
  evicting peers whose heartbeat epoch stalls beyond `ROCK_GRID_STALE_MS`
  and re-admitting them on the next epoch.
- **Acceptance suite:** new `tests/concrete_grid/` harness covers
  T5.1.1-T5.3.2 inside Docker Compose, including multi-node shared-slab
  discovery, fast-drain convergence, pressure-aware redirects and hard-crash
  eviction.
- **Graceful shutdown (`signal_shutdown.asm`):** SIGTERM/SIGINT blocked at boot
  and converted into a synchronous signalfd EPOLLIN event; bounded idle-exit
  drain of in-flight requests, `msync(MS_SYNC)` flush of every topic mmap plus
  `cluster.idx`, clean `exit_group(0)`.
- **Readiness probe (`handle_ready.asm`):** zero-allocation `GET /ready`
  answering 200 OK / 503 from the 1-byte `engine_ready_flag`, intercepted in
  `route_api` via the `GET /rea` L1 mask.
- **Zero-libc DNS peer discovery (`dns_resolve.asm`, `dns_wire.asm`,
  `dns_conf.asm`):** raw UDP A queries built and parsed without libc or heap;
  bounded retries with backoff; resolver sourced from `ROCK_DNS_SERVER` or
  `/etc/resolv.conf`; peers hydrated from `ROCK_DNS_NAME` when `ROCK_PEERS`
  is empty.
- **Pod-ordinal node identity (`node_identity.asm`, `pod_ordinal.asm`):**
  `ROCK_POD_NAME` trailing ordinal drives `node_id` (Downward API); explicit
  `ROCK_NODE_ID` keeps precedence; invalid names warn and fall back.
- **Dynamic peer reconciliation (`peer_reconcile.asm`):** 5s re-resolve with
  add/drop diff against `peer_addrs`; self-IP excluded (getsockname capture);
  `peer_count` published last so heartbeat TX never sees a torn sockaddr_in.
- **Dynamic 307 redirect (`node_addrs.asm`):** gossip RX captures each peer's
  IP (authoritative frames excluded); `Location` is built from the live
  partition owner with the data-plane port, falling back to
  `ROCK_REDIRECT_IP:ROCK_REDIRECT_PORT`; `/meta` now exposes each live node IP.
- **Acceptance suite:** `tests/grid/` now covers Stories 1.6-1.11 (T1.6.1
  through T1.11.3) with a real DNS sidecar (`dnsmock.py`), plus pure unit
  tests (`pod_ordinal_test.c`, `dns_wire_test.c`) via `tests/run_unit_tests.sh`.
- instrument the parser assembly with AFL++ edges for real coverage
- **chart:** support distributed grid scaling
- **Distributed Grid control plane:** non-blocking UDP gossip socket on `:8081`
  registered in the master epoll tree, plus a 4KB `topics/cluster.idx` mmap.
- **`GET /meta`:** dynamic, zero-allocation JSON topology
  (`cluster_size`, `leader`, and per-node partition bitmasks) with an exact
  in-place `Content-Length`.
- **307 Temporary Redirect fallback:** foreign `X-Roca-Key` / `partition=F*`
  requests are redirected to `ROCK_REDIRECT_IP:ROCK_REDIRECT_PORT`, with a
  414 URI Too Long guard for oversized paths.
- **Raft-Lite FSM:** deterministic highest-NodeID election, leader heartbeat
  authority, dead-node detection and partition failover.
- **16-byte heartbeats:** `[NodeID][Epoch][Flags][Partitions]` committed in
  O(1) at offset `NodeID * 16`; followers accept authoritative leader packets.
- **Acceptance suite:** `tests/grid/` covers the full v1.5.0 epic —
  Stories 1.1 through 1.11 (T1.1.1 through T1.11.3, 37 tests) entirely in
  Docker, plus `test_scaled_cluster_e2e.py` for full 3-node cluster lifecycle
  verification, a real DNS sidecar (`dnsmock.py`) for discovery tests, and
  foreground pure-module unit tests (`tests/run_unit_tests.sh`).
- **Docker Compose Grid:** `docker-compose.grid.yaml` orchestrates a 3-node
  scaled cluster with isolated networking for local deployment and integration tests.
- **Load & benchmark suite:** `tests/load/` ships a reproducible Go load
  generator (`loadgen.go`), a Docker Compose harness for the standalone engine,
  a 4-worker `SO_REUSEPORT` node and the real Concrete sidecar, plus
  `BENCHMARK.md` with methodology, hardware fingerprint and measured results.

### Changed
- **Backpressure sequence hygiene (`publisher.asm`):** sequence claims now use
  a `lock cmpxchg` loop gated on `claim_seq - consumer_head < max_messages`, so
  a rejected publish on a full ring never leaves `HDR_CLAIM_SEQ` permanently
  advanced past capacity.
- **`ROCK_KEY_SIZE`** is now honored by `config_loader.asm` when provisioning
  new topics (it previously existed only as a default).
- **chart:** drop misplaced chart manifests
- `topic_manager` now registers only `*.log` files, ignoring `cluster.idx`.
- Reactor owns the single `CLOCK_MONOTONIC` sample per epoll cycle and bounds
  UDP draining to protect TCP throughput.
- Static `/meta` moved to `src/handlers/` and `handle_meta.asm` now reads live
  cluster state instead of a fixed `.rodata` document.
- `/stats` endpoint reports version `2.0.0`.

### Fixed
- address PR #5 review feedback (TOCTOU, sendfile, FD leak, CPUID)
- **grid:** stack-frame imbalance in `dns_exchange` epilogue and missing
  16-byte call alignment in the new DNS/reconcile routines (ret-to-0 segfault)
- **grid:** dotted-quad emitter dropped the tens digit of 3-digit octets
  (`172.31.77.102` rendered as `172.31.77.12`)
- **mpub:** the last-line path popped `R9` without pushing it, unbalancing the
  stack and crashing the engine (SIGSEGV) after any `/mpub` body without a
  trailing newline.
- **batch:** `consume_message` was called with an uninitialized `R8` key
  destination, crashing multi-message `GET /batch` reads.

### Docs
- **Concrete integration guide:** new `docs/CONCRETE_INTEGRATION.md` covers
  producing (`X-Concrete-Block`), consuming (`/state`, ingress topic), the Grid
  slot schema, `/meta`/`307` behavior, Compose wiring and troubleshooting.
- **Integration examples:** `examples/concrete/` now ships a two-node Docker
  Compose stack (shared `concrete.data` slab, per-node sidecars) and a Helm
  chart (StatefulSet with a Concrete sidecar sharing a memory-backed
  `/dev/shm` `emptyDir`, headless gossip Service and PVC-backed topics).
- **v1.5.0 epic completed:** `ROADMAP.md` carries an implementation-status
  table with all eleven stories marked done and their T-numbers.
- `ARCHITECTURE.md` documents the live address registry, owner-driven 307,
  zero-libc DNS scaling, and the `signalfd`/`/ready` lifecycle (§4.5, §4.6).
- `docs/TESTING.md` extends the grid suite registry to Stories 1.6–1.11 and
  documents the pure-module unit-test runner and the DNS sidecar.
- `openapi.yaml` gains `GET /ready` and the per-node `ip` in `/meta`.
- document afl-clang-fast and QEMU coverage limitation
- add CONTRIBUTING.md and translate repo to English
- **docs:** add K8s-native scaling stories to v1.5.0 epic
- new grid sidecar contracts and `INDEX.md` maps for `src/core`,
  `src/handlers`, `src/routers`, and `src/utils`.
- README, ARCHITECTURE, OpenAPI, and `docs/TESTING.md` describe the
  control/data planes, docker-compose scaled grid, and the Docker-only test harness.
- **docs:** move unpublished v1.5.0 back to Unreleased

## [v1.4.0] - 2026-10-18

### Added
- syscall macros, register topology map, and AVX2 mpub hot loop
- zero-copy sys_sendfile delivery on /sub
- extract pure L7 parser and add AFL++ fuzz harness
- expose engine version in /stats

### Changed
- add post-stress stability suite and make benchmark fail on errors

### Fixed
- align callee-saved register restore in handle_mpub epilogue

### Docs
- sync hot-loop, binary size, and project structure to AVX2 reality
- trim internal roadmap to remaining work
