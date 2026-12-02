# Subsystem: `/tests/grid`

## 1. Domain & Boundaries
- **In-Scope Responsibilities:** Acceptance tests for the v1.5.0 Distributed
  Grid (Stories 1.1 - 1.11). Every engine process runs in Docker; the host only
  runs short-lived `curl`/Python clients.
- **Out-of-Scope (Strict Anti-Scope):** Pure parser/crypto unit drivers (host
  `bin/*_driver`) and legacy v1.4.0 suites in `/tests`.

## 2. Shared Harness
| File | Purpose |
|------|---------|
| `lib.sh` | Bash Docker helpers: build, network, start, ports, `/meta`, assertions |
| `gridlib.py` | Python helpers: `start(ip=...)`, `wait_leader`, `wait_meta`, `cluster_idx`, `heartbeat` |
| `secondary_server.py` | Minimal 200 OK target used by the `curl -L` test |
| `Dockerfile.strace` | Alpine image with `strace` for the zero-allocation assertion |
| `run_grid_tests.sh` | Story 1.1 - 1.5 orchestrator with summary |

## 3. Test Registry
| Script | Story | Responsibility |
|--------|-------|----------------|
| `test_meta_routing.sh` | T1.1.1 | `/meta` route interception + exact `Content-Length` |
| `test_meta_fd_leak.py` | T1.1.2 | 10,000 requests under a low FD ceiling |
| `test_meta_memory.sh` | T1.1.3 | `strace` proves zero `brk`/`mmap` during requests |
| `test_307_assembly.py` | T1.2.1 | 307 `Location` assembly |
| `test_curl_redirect.sh` | T1.2.2 | Transparent POST redirect via `curl -L` |
| `test_307_overflow.py` | T1.2.3 | 414 URI Too Long guard |
| `test_gossip_init.sh` | T1.3.1 | TCP/UDP ports + 4KB `cluster.idx` |
| `test_heartbeat_rx.py` | T1.3.2 | O(1) commit at `NodeID * 16` |
| `test_gossip_flood.sh` | T1.3.3 | Bounded UDP drain under flood |
| `test_fsm_bootstrap.sh` | T1.4.1 | Instant single-node leader |
| `test_fsm_election.py` | T1.4.2 | Highest-ID leader + failover |
| `test_fsm_sync.py` | T1.4.3 | Authoritative follower overwrite |
| `test_meta_dynamic.py` | T1.5.1 | Live two-node topology + `5`/`2` split |
| `test_meta_eviction.py` | T1.5.2 | Dead-node eviction + survivor owns `7` |
| `test_meta_fuzz.sh` | T1.5.3 | 256-node JSON bound check |
| `test_dns_bootstrap.py` | T1.6.1 | `ROCK_DNS_NAME` hydrates peers + cross-gossip |
| `test_dns_wire.py` | T1.6.2 | Captured query: `RD=1`, `QDCOUNT=1`, labels |
| `test_dns_fuzz.py` | T1.6.3 | Malformed resolver responses never crash |
| `test_reconcile_scale.py` | T1.8.1/2 | Scale-up/down absorbed without restart |
| `test_reconcile_consistency.py` | T1.8.3 | No torn `sockaddr_in` under reconciles |
| `test_node_identity.py` | T1.7.1 | `ROCK_POD_NAME` ordinal -> `node_id` + slot 672 |
| `test_node_identity_override.sh` | T1.7.2 | `ROCK_NODE_ID` wins over the pod ordinal |
| `test_node_identity_invalid.py` | T1.7.3 | No-ordinal name falls back with a warning |
| `test_node_addrs.py` | T1.9.1 | Gossip RX captures peer IPs into the registry |
| `test_redirect_dynamic.py` | T1.9.2 | 307 `Location` built from the live owner |
| `test_redirect_failover.py` | T1.9.3 | `Location` follows the post-failover owner |
| `test_redirect_fallback.py` | T1.9.4 | Owner unknown -> static `ROCK_REDIRECT_*` |
| `test_graceful_sigterm.sh` | T1.10.1 | SIGTERM exits with code 0 in deadline |
| `test_graceful_msync.sh` | T1.10.2 | `msync(MS_SYNC)` flushes before `exit_group(0)` |
| `test_graceful_drain.py` | T1.10.3 | In-flight request drains; new conns refused |
| `test_ready_ok.sh` | T1.11.1 | `/ready` 200 OK / `OK` / exact `Content-Length: 2` |
| `test_ready_503.py` | T1.11.2 | `engine_ready_flag` gates with 503 during drain |
| `test_ready_memory.sh` | T1.11.3 | Zero-allocation + FD leak guard on `/ready` |
| `test_scaled_cluster_e2e.py` | E2E Scale | 3-node cluster consensus, 307 redirect, failover & partition split |

## 4. Dependency Tree
- Depends on: `bin/micro-pubsub` (built inside Docker), Docker Engine.
- Depended on by: `/tests/run_all_tests.sh` (`SKIP_GRID=1` opts out).
