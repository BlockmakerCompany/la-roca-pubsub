# Subsystem: `/tests/concrete_grid`

## 1. Boundaries & Shared Definitions
- **Owns:** Epic 5 acceptance tests for the Concrete Grid control plane
  (slab partitioning, owner telemetry, fast drain, pressure routing, zero-DNS
  discovery, stale eviction).
- **Anti-Scope:** No engine process runs on the host. No mock services are
  programmed: nodes are real engine containers sharing a real
  `/dev/shm/concrete.data` file, and host drivers only speak HTTP or inspect
  the slab.

## 2. Harness
- `docker-compose.test.yml`: `node0..node3` plus `node_bad`, each with its own
  `topics/` and a shared `SHM_DIR`; ports are kernel-assigned.
- `gridlib.py` / `lib.sh`: short-lived host drivers (compose up/down, HTTP,
  slot unpacking, stale-wait helpers).
- `run_concrete_grid_tests.sh`: builds the engine image once and runs the six
  T-numbers sequentially.

## 3. Test Registry
| Test | T-number | Exact Behavior |
|------|----------|----------------|
| `test_slab_partition_guard.py` | T5.1.1 | App ceiling `47`, Grid blocks `400` over HTTP and isolated from ingress, `ROCK_NODE_ID=16` rejected. |
| `test_owner_block_telemetry.py` | T5.1.2 | Block `48+node` is `"LRG2"` with node id, total claim and utilization. |
| `test_fast_drain_sigterm.sh` | T5.2.1 | Peer observes `draining` quickly and stops receiving `307`s. |
| `test_pressure_routing.py` | T5.2.2 | `PRESSURE` at 95% and redirect prefers the low-util peer. |
| `test_zero_dns_autodiscovery.sh` | T5.3.1 | Peers appear from SHM only; a late node joins automatically. |
| `test_hard_crash_stale_eviction.py` | T5.3.2 | `SIGKILL` peer evicted after the stale window, then re-admitted. |
