# Changelog

All notable changes to this project are documented in this file.
The format follows Keep a Changelog and this project uses semantic versioning.

## [Unreleased]

## [v1.5.0] - 2026-12-02

### Added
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

### Changed
- **chart:** drop misplaced chart manifests
- `topic_manager` now registers only `*.log` files, ignoring `cluster.idx`.
- Reactor owns the single `CLOCK_MONOTONIC` sample per epoll cycle and bounds
  UDP draining to protect TCP throughput.
- Static `/meta` moved to `src/handlers/` and `handle_meta.asm` now reads live
  cluster state instead of a fixed `.rodata` document.
- `/stats` endpoint bumped to report version `1.5.0`.

### Fixed
- address PR #5 review feedback (TOCTOU, sendfile, FD leak, CPUID)
- **grid:** stack-frame imbalance in `dns_exchange` epilogue and missing
  16-byte call alignment in the new DNS/reconcile routines (ret-to-0 segfault)
- **grid:** dotted-quad emitter dropped the tens digit of 3-digit octets
  (`172.31.77.102` rendered as `172.31.77.12`)

### Docs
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
