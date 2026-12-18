# Testing La Roca

This document is the operational reference for the test boundary and the
v1.5.0 Distributed Grid harness, Storage Engine v2, Concrete Bridge and the
v2.0.0 Scaling suite.

## 1. Host vs. Docker Boundary

| Workload | Where | Why |
| :--- | :--- | :--- |
| Pure module unit tests (`src/**/*_test.c` via `tests/run_unit_tests.sh`) | Host, foreground | Short-lived, no sockets, exits on its own. |
| Engine integration, DNS sidecar, grid | **Docker only** | Agent shells can die at any time; stray listeners on the host are unkillable orphans. |
| Test clients (`curl`, Python sockets) | Host, short-lived | They finish inside the script. |

### Hard rules
- Never use `nc`, `socat`, or a background `python3` as a long-lived mock.
- Never launch the engine with `&` on the host.
- Every test container carries `--label project=laroca-test` and `--rm`.
- Clean with Docker in a `trap`/`finally` block:

```bash
docker rm -f $(docker ps -aq --filter label=project=laroca-test) 2>/dev/null || true
docker network rm laroca-grid-test >/dev/null 2>&1 || true
```

- Prefer random host ports (`-p 127.0.0.1:0:8080`,
  `-p 127.0.0.1:0:8081/udp`) so orphaned containers cannot collide.
- Peer tests use a fixed user-defined subnet (`172.31.77.0/24` and friends)
  because the engine resolves peer addresses as numeric IPv4 (static
  `ROCK_PEERS`) or through the zero-libc DNS sidecar (`ROCK_DNS_NAME`).

## 2. Distributed Grid Suite (v1.5.0)

Run everything:

```bash
./tests/grid/run_grid_tests.sh
```

The suite builds `la-roca-pubsub:1.5.0-test` once, then runs each story in
isolation. It exits non-zero if any test fails and reports a summary.

| Test | Story | Contract |
| :--- | :--- | :--- |
| `test_meta_routing.sh` | T1.1.1 | `GET /meta` is routed and returns valid JSON with exact `Content-Length`. |
| `test_meta_fd_leak.py` | T1.1.2 | 10,000 `/meta` requests with `ulimit -n 256`; descriptors stay flat. |
| `test_meta_memory.sh` | T1.1.3 | `strace -e brk,mmap`: only the startup `cluster.idx` mmap, zero `brk`. |
| `test_307_assembly.py` | T1.2.1 | `Location: http://ip:port/original-uri` assembled without heap. |
| `test_curl_redirect.sh` | T1.2.2 | `curl -L` follows the 307 and delivers the original POST body. |
| `test_307_overflow.py` | T1.2.3 | 8KB URI returns `414 URI Too Long`, engine survives. |
| `test_gossip_init.sh` | T1.3.1 | TCP `:8080` + UDP `:8081`; `cluster.idx` is exactly 4096 bytes. |
| `test_heartbeat_rx.py` | T1.3.2 | A crafted 16-byte frame lands at offset `NodeID * 16`. |
| `test_gossip_flood.sh` | T1.3.3 | 50k UDP datagrams do not starve 1,500 TCP publishes. |
| `test_fsm_bootstrap.sh` | T1.4.1 | A single node becomes leader and owns all partitions. |
| `test_fsm_election.py` | T1.4.2 | Node 2 wins; after SIGKILL, Node 1 takes over. |
| `test_fsm_sync.py` | T1.4.3 | A forged authoritative frame overwrites a follower slot and `/meta`. |
| `test_meta_dynamic.py` | T1.5.1 | Two nodes, deterministic 5/2 split, `Content-Length` matches bytes. |
| `test_meta_eviction.py` | T1.5.2 | Dead node disappears from `/meta`; survivor owns all partitions. |
| `test_meta_fuzz.sh` | T1.5.3 | 256-node topology serializes without overflow or segfault. |
| `test_dns_bootstrap.py` | T1.6.1 | `ROCK_DNS_NAME` hydrates peers; the nodes gossip cross-node without `ROCK_PEERS`. |
| `test_dns_wire.py` | T1.6.2 | Captured query: `RD=1`, `QDCOUNT=1`, length-prefixed labels, `QTYPE=A`. |
| `test_dns_fuzz.py` | T1.6.3 | Truncated/malformed resolver responses never crash the engine. |
| `test_node_identity.py` | T1.7.1 | `ROCK_POD_NAME=...-42` -> `node_id=42`, heartbeats at slot `42 * 16`. |
| `test_node_identity_override.sh` | T1.7.2 | Explicit `ROCK_NODE_ID` wins over the pod ordinal. |
| `test_node_identity_invalid.py` | T1.7.3 | Name without ordinal falls back to the default with a warning. |
| `test_reconcile_scale.py` | T1.8.1/2 | Scale-up and scale-down absorbed without restarting the node. |
| `test_reconcile_consistency.py` | T1.8.3 | Under repeated reconciles every `sendto` is a complete `sockaddr_in`. |
| `test_node_addrs.py` | T1.9.1 | Gossip RX captures each peer's IP into the registry (`/meta` `ip`). |
| `test_redirect_dynamic.py` | T1.9.2 | `Location` built from the live owner, not `ROCK_REDIRECT_IP`. |
| `test_redirect_failover.py` | T1.9.3 | After failover the `Location` follows the new owner. |
| `test_redirect_fallback.py` | T1.9.4 | Owner unknown -> static `ROCK_REDIRECT_IP:ROCK_REDIRECT_PORT`. |
| `test_graceful_sigterm.sh` | T1.10.1 | `SIGTERM` exits with code 0 well inside the deadline. |
| `test_graceful_msync.sh` | T1.10.2 | `msync(MS_SYNC)` on topic mmap + `cluster.idx` before `exit_group(0)`. |
| `test_graceful_drain.py` | T1.10.3 | In-flight `/pub` completes and persists; new connections refused. |
| `test_ready_ok.sh` | T1.11.1 | `/ready` returns 200 OK / `OK` / exact `Content-Length: 2`. |
| `test_ready_503.py` | T1.11.2 | `engine_ready_flag` gates with 503 during the drain. |
| `test_ready_memory.sh` | T1.11.3 | 5,000 probes: zero `brk`/`mmap`, flat descriptor count. |

## 2.5. Storage Engine v2 Suite (Stories 2.0-2.2)

Run everything:

```bash
./tests/storage_v2/run_storage_v2_tests.sh
```

All engine processes run inside Docker Compose under the deterministic
project name `laroca-test` with kernel-assigned host ports; the host only runs
short-lived clients and foreground C unit tests.

| Test | Story | Contract |
| :--- | :--- | :--- |
| `tests/unit/test_phase0_registry.c` | T2.0.1 | 100 out-of-order inserts keep the 32 B hot stride, sorted order and `topic_map_size[idx]`; the 1025th insert fails. |
| `tests/unit/test_phase0_backpressure.c` | 2.0 guard | A full-ring publish is rejected **without** advancing `HDR_CLAIM_SEQ`; advancing `HDR_CONSUMER_HEAD` frees exactly one slot. |
| `tests/storage_v2/test_phase0_v1_reject.py` | T2.0.2 | Legacy v1, truncated, wrong-version and oversized-`map_size` files make the engine exit non-zero with `v1/corrupt topic file rejected`, leaving files untouched. |
| `tests/storage_v2/test_phase0_hetero_topics.py` | T2.0.3 | Topics created with different `ROCK_MSG_SIZE` / `ROCK_KEY_SIZE` keep their disk-authority geometry across reboot and interleaved `/pub` + `/sub`. |
| `tests/storage_v2/test_phase0_shutdown.sh` | T2.0.4 | `strace` proves `msync(base, 67108864, MS_SYNC)` is followed by `munmap(base, 67108864)` on `SIGTERM`. |
| `tests/unit/test_crc32_guard.c` | T2.1.1 | Hardware (when the host has SSE4.2) and scalar CRC32C match the RFC 3720 reference over empty/1/7/8/64/167 B vectors, including chained updates. |
| `tests/storage_v2/test_exact_payload_len.py` | T2.1.2 | `/sub` and `/batch` return exactly `PayloadLen` bytes with an exact `Content-Length` (zero stale padding). |
| `tests/storage_v2/test_crc32_recovery.py` | T2.1.3 | Torn tail, CRC-mismatched payload and lagging `committed_tail` are reconciled at boot; earlier slots survive and the next publish reuses the tail. |
| `tests/storage_v2/test_crc32_sigkill_chaos.sh` | T2.1.4 | 10 SIGKILL/restart rounds under `/mpub` saturation; every committed slot has a valid CRC and `/sub` serves its exact length. |
| `tests/unit/test_trace_context.c` | 2.2 unit | Bounded `traceparent` capture: case-insensitive name, optional whitespace, CR/LF terminator, `-` at 2/35/52; malformed/truncated values leave `req_traceparent_ptr = 0`; slot stamping writes `HasTrace` + 55 bytes. |
| `tests/storage_v2/test_traceparent_e2e.py` | T2.2.1 | `Traceparent` on `POST /pub` and `POST /mpub` is stored per message and echoed exactly by `GET /sub` with exact `Content-Length`. |
| `tests/storage_v2/test_traceparent_malformed.py` | T2.2.2 | Untraced, short, hyphen-less and boundary-truncated `traceparent` values publish `200 OK`, arrive intact and emit no `traceparent` on `/sub`. |

### Pure unit tests (foreground, host)
Pure modules (no syscalls) carry a standalone C test compiled against the NASM
object and executed in the foreground; build artifacts are cleaned up:

```bash
./tests/run_unit_tests.sh                  # every *_test.c under src/
./tests/run_unit_tests.sh src/utils/dns_wire_test.c   # a single module
```

| Test | Module | Contract |
| :--- | :--- | :--- |
| `pod_ordinal_test.c` | `pod_ordinal.asm` | Trailing-decimal-run extraction (`la-roca-engine-42` -> `42`), rejects empty/no-digit/oversized names. |
| `dns_wire_test.c` | `dns_wire.asm` | Bounded `A`-query builder (labels, `RD=1`, `QDCOUNT=1`) and bounded answer parser (skips CNAME/AAAA + compression pointers, survives absurd `ANCOUNT`). |

### Shared harness
- `tests/grid/lib.sh` - Bash helpers (`grid_build`, `grid_net`,
  `grid_start_node`, `grid_meta`, assertions).
- `tests/grid/gridlib.py` - Python Docker harness (`network`, `start(ip=...)`,
  `wait_leader`, `wait_meta`, `cluster_idx`, `heartbeat`).
- `tests/grid/dnsmock.py` - Real UDP DNS sidecar (`python:3-alpine`) used by
  the discovery tests: answers A queries from a runtime answers file
  (`/tmp/answers.txt`, rewritable live for scale events) and fuzzes the
  resolver with malformed payloads.
- `tests/grid/Dockerfile.strace` - Alpine image with `strace` for the
  zero-allocation and `msync` assertions.
- Set `GRID_SKIP_BUILD=1` to reuse an existing `GRID_IMAGE`.

## 2.6. Concrete Bridge Suite (Epic 3)

Run everything:

```bash
./tests/concrete/run_concrete_tests.sh
```

`/dev/shm` is bind-mounted from a host work directory so the driver can
pre-create a wrong-size slab and inspect the 4096-byte slab created by the
engine without needing a shell in the `scratch` production image.

| Test | Story | Contract |
| :--- | :--- | :--- |
| `tests/concrete/test_concrete_bootstrap.sh` (T3.1.1) | 3.1 | `ROCK_CONCRETE_ENABLED` unset/`0`: `strace` shows no `open`/`mmap` of `concrete.data` and no file is created (zero-cost invariant). |
| `tests/concrete/test_concrete_bootstrap.sh` (T3.1.2) | 3.1 | An existing slab with size != 4096 is rejected with a stderr diagnostic and a non-zero exit; the file is not mutated. |
| `tests/concrete/test_concrete_bootstrap.sh` (T3.1.3) | 3.1 | Enabled boot creates/maps the slab (`4096 B`, `PROT_READ|PROT_WRITE`, `MAP_SHARED`) and `SIGTERM` performs `msync(addr, 4096, MS_SYNC)` followed by `munmap(addr, 4096)`. |
| `tests/concrete/test_concrete_egress.sh` (T3.2.1) | 3.2 | `X-Concrete-Block` on `/pub` and `/mpub` materializes the 64 B zero-padded payload, sets the dirty bit and sends the `MSG_DONTWAIT` wake-up to `127.0.0.1:9091`. |
| `tests/concrete/test_concrete_egress.sh` (T3.2.2) | 3.2 | Blocks `0`, `>63`, `-1` and non-numeric answer `400`; block 0 metadata stays intact; headerless publishes are unaffected. |
| `tests/concrete/test_concrete_egress.sh` (T3.2.3) | 3.2 | `CONCRETE_PORT=9190` moves the wake-up datagram to `:9191`. |
| `tests/concrete/test_concrete_egress.sh` (T3.2.4) | 3.2 | Disabled bridge ignores `X-Concrete-Block`: no slab file and no `sendto`. |
| `tests/concrete/test_concrete_state.sh` (T3.3.1) | 3.3 | `GET /state/<block>` returns the exact 64 B slab block with `Content-Length: 64`; `GET /stats` still routes to the JSON handler. |
| `tests/concrete/test_concrete_state.sh` (T3.3.2) | 3.3 | `/state/0`, `/state/64`, `/state/abc` and `/state/5x` answer `400`; an untouched block reads back as 64 zero bytes. |
| `tests/concrete/test_concrete_state.sh` (T3.3.3) | 3.3 | A disabled bridge answers `503 Service Unavailable` on `/state/<block>`. |
| `tests/concrete/test_concrete_ingress.sh` (T3.4.1) | 3.4 | Anti-echo: a `/pub` with `X-Concrete-Block` updates SHM and shadow together, so the scanner emits no stream event. |
| `tests/concrete/test_concrete_ingress.sh` (T3.4.2) | 3.4 | An external write to the mapped slab is streamed exactly once as its 64-byte snapshot; `SIGTERM` with the timer armed exits `0` (drain exclusion). |
| `tests/concrete/test_concrete_ingress.sh` (T3.4.3) | 3.4 | Without `ROCK_CONCRETE_INGRESS_TOPIC` no `timerfd` is armed and no stream topic is created. |

## 2.7. Scaling Suite (Epic 4)

Run everything:

```bash
./tests/scaling/run_scaling_tests.sh
```

The runner builds two images: the `scratch` engine (`la-roca-pubsub:2.0.0-test`)
and an Alpine wrapper with a shell (`la-roca-pubsub:2.0.0-workers`) so tests can
spawn N workers and inspect `/proc`. Every engine process runs in Docker under
the `laroca-test` compose project; the host only runs short-lived clients.

| Test | Story | Contract |
| :--- | :--- | :--- |
| `tests/scaling/test_consumer_offsets_resume.py` (T4.1.1) | 4.1 | Group 7 reads `M0,M1`, engine is SIGTERMed and rebooted, next read is `M2`; `<topic>.idx` is 4096 B and is not mistaken for a topic. |
| `tests/scaling/test_consumer_groups_bounds.py` (T4.1.2) | 4.1 | Groups 0 and 511 are isolated; explicit seek commits `seq + 1`; groups `512`, `-1` and headerless `/sub/<topic>` answer `400`. |
| `tests/scaling/test_offset_partial_send.py` (T4.1.3) | 4.1 | An RST-aborted `sendfile` never skips unread sequences: the offset stays at 0 (redelivery) or advances to 1 only if the payload was fully buffered. |
| `tests/scaling/test_reuseport_4workers.py` (T4.2.1) | 4.2 | 4 workers share `:8080`: 80,000 publishes land on a contiguous `0..79999` sequence with valid CRC32C, every worker accumulates CPU time, exactly Worker 0 owns UDP `:8081`, and `/meta` topology agrees. |
| `tests/scaling/test_cpu_affinity.sh` (T4.2.2) | 4.2 | `ROCK_CPU_CORE=0` pins the live process (`Cpus_allowed_list: 0`); `9999` exits non-zero. |
| `tests/scaling/test_mremap_grow_integrity.py` (T4.3.1) | 4.3 | 1,000 messages force several `2x` `mremap` expansions; every historical sequence is read back at its exact ID with no modulo relocation. |
| `tests/scaling/test_mremap_guards.py` (T4.3.2) | 4.3 | A 128-slot ceiling accepts `0..127` and answers `507` afterwards; a second process cannot bind `:8080`, and `ROCK_WORKER_ID=1` / `ROCK_WORKERS=2` fail fast in grow mode. |

## 2.8. Concrete Grid Suite (Epic 5)

Run everything:

```bash
./tests/concrete_grid/run_concrete_grid_tests.sh
```

Nodes share one host-mounted `concrete.data` slab (the Concrete mesh) but keep
independent `topics/` directories, so peer discovery must come from the Grid
slots. Every engine runs in Docker Compose under `laroca-test`; host processes
are short-lived drivers only.

| Test | Story | Contract |
| :--- | :--- | :--- |
| `tests/concrete_grid/test_slab_partition_guard.py` (T5.1.1) | 5.1 | With `ROCK_CONCRETE_GRID=1`, `X-Concrete-Block: 47` is accepted and `48`, `63`, `0`, `64` answer `400`; writes to Grid block `50` never reach the ingress topic; `ROCK_NODE_ID=16` fails fast at boot. |
| `tests/concrete_grid/test_owner_block_telemetry.py` (T5.1.2) | 5.1 | After 500 publishes on Node 2 (`ROCK_MAX_MSGS=1000`), block `50` is a `"LRG2"` record with `node_id=2`, `total_claim_seq=500` and `max_util_permille=500`. |
| `tests/concrete_grid/test_fast_drain_sigterm.sh` (T5.2.1) | 5.2 | Node 1 receives `SIGTERM`; Node 0 reports it as `"draining"` in `/meta` within the bounded fast window (well below gossip timeout) and stops issuing `307` redirects to it. |
| `tests/concrete_grid/test_pressure_routing.py` (T5.2.2) | 5.2 | Node 1 at 95% ring capacity reports `"pressure"` with `util>=900`, Node 2 stays `"online"`, and a foreign-key `307` prefers Node 2. |
| `tests/concrete_grid/test_zero_dns_autodiscovery.sh` (T5.3.1) | 5.3 | With zero static peer lists, Nodes 1-2 (and later Node 3) are discovered from the shared slab with their advertised IPs in `/meta`. |
| `tests/concrete_grid/test_hard_crash_stale_eviction.py` (T5.3.2) | 5.3 | `SIGKILL` on Node 2 evicts it from `/meta` after `ROCK_GRID_STALE_MS` (~0.5 s, faster than the Raft failover timeout) and a restarted Node 2 is re-admitted. |

## 2.9 Load & Benchmark Suite

```bash
./tests/load/run_benchmarks.sh                    # full suite, 3 runs each
BENCH_REPEAT=1 BENCH_DURATION=3 ./tests/load/run_benchmarks.sh
BENCH_SCENARIOS=concrete-pub,concrete-ingress ./tests/load/run_benchmarks.sh
```

Methodology, hardware fingerprint and measured results live in
[`BENCHMARK.md`](../BENCHMARK.md). The engine always runs in Docker under the
`laroca-bench` compose project with kernel-assigned ports; the host only runs
the short-lived `tests/load/loadgen.go` client. Ring buffers and the Concrete
slab live on `tmpfs` to remove disk writeback noise.

| Scenario | What it measures |
| :--- | :--- |
| `standalone-pub` | Single-worker `POST /pub` burst (fixed 250k messages). |
| `standalone-mpub` | Batched ingestion (`/mpub`, 32 lines per request). |
| `standalone-batch` | `GET /batch` consumption from a 100k preloaded topic. |
| `workers4-pub` | 4 `SO_REUSEPORT` workers sharing one ring. |
| `concrete-pub` | `/pub` with `X-Concrete-Block` against the real Concrete sidecar. |
| `concrete-state` | `GET /state/N` slab reads. |
| `concrete-grid-pub` / `concrete-grid-meta` | Grid control plane enabled: block publishes and `/meta`. |
| `concrete-ingress` | External slab writes captured into `state_feed` at 2k and 20k writes/s. |

Every run writes JSON reports, logs and `hardware.txt` / `toolchain.txt` into
`tests/load/results/<UTC timestamp>/` and a Markdown summary in `summary.md`.

## 3. Debug Recipes

### Inspect a running node
```bash
docker logs <name>
docker cp <name>:/app/topics/cluster.idx /tmp/cluster.idx
xxd -g4 /tmp/cluster.idx | head
```

The 16-byte heartbeat layout is:

```text
offset 0  NodeID       u32
offset 4  Epoch        u32
offset 8  Flags        u32   (ALIVE=1, LEADER=2, AUTHORITATIVE=4)
offset 12 Partitions   u32   (bitmask)
```

### Reproduce a two-node election by hand
```bash
docker network create --subnet 172.31.77.0/24 laroca-grid-test
docker run -d --rm --label project=laroca-test --network laroca-grid-test \
  --ip 172.31.77.11 -p 127.0.0.1:0:8080 -p 127.0.0.1:0:8081/udp \
  -e ROCK_NODE_ID=1 -e ROCK_PEERS=172.31.77.12 la-roca-pubsub:1.5.0-test
# repeat with ROCK_NODE_ID=2 / ROCK_PEERS=172.31.77.11 / --ip .12
curl -s http://127.0.0.1:<published-port>/meta
```

### Trace the zero-allocation path
```bash
docker build -f tests/grid/Dockerfile.strace -t la-roca-pubsub:1.5.0-strace .
docker run --rm -it --label project=laroca-test -p 127.0.0.1:0:8080 \
  la-roca-pubsub:1.5.0-strace \
  strace -e trace=brk,mmap,mmap2 /app/micro-pubsub
```

## 4. Master Pipeline

```bash
./tests/run_all_tests.sh          # includes the grid suite
SKIP_GRID=1 ./tests/run_all_tests.sh
./tests/run_all_tests.sh --stress # adds the Go benchmark
```
