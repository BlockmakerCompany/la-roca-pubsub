# Concrete Integration Guide

How to **produce into** and **consume from** the Concrete shared-memory bridge
that ships inside La Roca Micro-PubSub v2.0.0 (Epic 3 + Epic 5).

Concrete is expected to run as a co-located sidecar/DSM process. La Roca never
speaks Concrete's wire protocol: both processes simply map the same 4096-byte
file, `/dev/shm/concrete.data`, and exchange 64-byte blocks through it.

---

## 1. Mental Model

```
              HTTP                          /dev/shm/concrete.data
 client ──────────────►  La Roca  ◄──────────────►  Concrete sidecar
              ▲            │  │
              │            │  └── Grid control plane (Epic 5)
              └────────────┘
                 /sub, /meta, /state
```

| Direction | Trigger | Mechanism |
|-----------|---------|-----------|
| **Stream → State** (produce) | `POST /pub` or `POST /mpub` with `X-Concrete-Block: N` | La Roca copies the payload into block `N`, mirrors its anti-echo shadow, sets the dirty bit and wakes Concrete on UDP `CONCRETE_PORT + 1`. |
| **State → Stream** (consume) | `ROCK_CONCRETE_INGRESS_TOPIC=<topic>` | A 1 ms `timerfd` scans the slab, diffs it against the shadow and publishes stabilized 64-byte snapshots into a normal La Roca topic. |
| **State → HTTP** (inspect) | `GET /state/N` | Returns the raw 64-byte block (diagnostics, Grid slots included). |
| **Grid coordination** | `ROCK_CONCRETE_GRID=1` | Blocks `48..63` carry per-node telemetry consumed by `/meta`, `307` routing and peer discovery. |

The bridge is **opt-in**: with `ROCK_CONCRETE_ENABLED` unset or `0` La Roca
performs no Concrete syscall at all.

---

## 2. Shared-Memory Layout

`/dev/shm/concrete.data` must be exactly **4096 bytes**:

```
offset        size    owner
0             64 B    Block 0  - Concrete engine metadata (reserved)
                        +0 .. +7  : engine-defined
                        +8 .. +15 : OFFSET_DIRTY bitmap (bit N = block N)
64            64 B    Block 1  - application / state block
...            ...    ...
64*47         64 B    Block 47 - last application block (Grid mode)
64*48         64 B    Block 48 - Grid node 0 telemetry
...            ...    ...
64*63         64 B    Block 63 - Grid node 15 telemetry
```

* Block `0` is the guillotine: `X-Concrete-Block: 0` and `/state/0` are
  rejected with `400`.
* Standalone bridge (`ROCK_CONCRETE_GRID=0`): application blocks are `1..63`.
* Grid mode (`ROCK_CONCRETE_GRID=1`): application blocks are `1..47`; blocks
  `48..63` belong to the Grid control plane and can never be written through
  HTTP.
* La Roca creates the file (`O_RDWR | O_CREAT`, `0644`) and extends an empty
  file to 4096 bytes. A non-empty file of any other size is rejected at boot
  with a stderr diagnostic and a non-zero exit.

`OFFSET_DIRTY` is a 64-bit bitmap at block 0 offset 8. After writing a block,
the writer executes `sfence` and `lock bts qword [base + 8], block_id`, then
sends a one-byte UDP datagram to `127.0.0.1:(CONCRETE_PORT + 1)`.

---

## 3. Configuration Matrix

### Bridge (Epic 3)

| Variable | Default | Meaning |
|----------|---------|---------|
| `ROCK_CONCRETE_ENABLED` | `0` | `1` enables the bridge. Anything else keeps it fully disabled. |
| `CONCRETE_PORT` | `9090` | Base port. The wake-up datagram goes to `CONCRETE_PORT + 1` (`9091`). Valid range `1..65534`. |
| `ROCK_CONCRETE_INGRESS_TOPIC` | unset | Topic that receives external slab diffs. Empty/unset = ingress idle. |
| `ROCK_RETENTION_MODE` | `ring` | `grow` cannot be combined with the ingress scanner (boot fails when both are set). |

### Grid control plane (Epic 5, requires the bridge)

| Variable | Default | Meaning |
|----------|---------|---------|
| `ROCK_CONCRETE_GRID` | `0` | `1` reserves blocks `48..63` and clamps the app ceiling to `47`. |
| `ROCK_NODE_ID` | pod ordinal / `1` | Must be `0..15` in Grid mode; `16+` fails boot. |
| `ROCK_CONCRETE_APP_MAX_BLOCK` | `47` in Grid mode | Can only lower the ceiling (`1..47`). |
| `ROCK_CONCRETE_GRID_MS` | `50` | Telemetry publication period in ms. |
| `ROCK_GRID_STALE_MS` | `5000` | Epoch silence after which a peer is evicted. |
| `ROCK_REDIRECT_IP` | `127.0.0.1` | IPv4 advertised in this node's Grid slot. |
| `ROCK_WORKER_ID` | `0` | Only Worker 0 publishes Grid telemetry and syncs peers. |
| `ROCK_WORKERS` | `1` | Reported as `worker_count` in the slot. |
| `ROCK_PARTITIONS` | `3` | Drives the deterministic peer partition seed. |

The `/dev/shm` directory (or an explicit bind mount of `concrete.data`) must be
visible to **both** La Roca and Concrete. Containers in the same pod usually
share it through a volume:

```yaml
volumes:
  - concrete-shm:/dev/shm
```

---

## 4. Producing: Stream → State

Add `X-Concrete-Block: <N>` to a normal publish. The message is still appended
to the La Roca topic ring; the block write is an extra side effect.

### 4.1 Single publish

```bash
curl -X POST \
  -H 'X-Concrete-Block: 5' \
  --data-binary 'STATE-5' \
  http://127.0.0.1:8080/pub/orders
```

Result in block 5:

```
"STATE-5" + 57 zero bytes
```

### 4.2 Multi publish

```bash
printf 'L1\nL2\n' | curl -X POST \
  -H 'X-Concrete-Block: 7' \
  --data-binary @- \
  http://127.0.0.1:8080/mpub/orders
```

`/mpub` materializes each line in order; the **last successfully published
line wins** the block (`L2` above).

### 4.3 Rules and error behavior

| Condition | Response |
|-----------|----------|
| `X-Concrete-Block: 1..ceiling` | `200 OK`, block written |
| Header absent | `200 OK`, no block write |
| `0`, `> ceiling`, negative, non-numeric, trailing garbage | `400 Bad Request`, no SHM write |
| Ring full / geometry error | `500` (or `507` in grow mode), no block write |

* Payloads are clamped to **64 bytes** and zero-padded.
* `1..63` standalone; `1..47` in Grid mode (`48..63` are `400`).
* The write happens only after the ring publish succeeds.
* The 64-byte write is followed by `sfence`, the dirty bit and the UDP wake-up;
  a dead Concrete sidecar never blocks or fails the HTTP response.

---

## 5. Consuming: State → Stream

### 5.1 Direct inspection: `GET /state/<block>`

```bash
curl -s http://127.0.0.1:8080/state/5 | xxd
```

* `200 OK`, `Content-Type: application/octet-stream`, `Content-Length: 64`.
* Reads are stabilized on AVX2 (double read + `lfence` + compare, 3 retries).
* `400` for block `0`, `> 63`, non-numeric or trailing garbage.
* `503` when the bridge is disabled.
* Works for Grid blocks too: `/state/50` shows Node 2's raw `"LRG2"` record.

`GET /state/...` is diagnostic only: it never advances a consumer offset.

### 5.2 Streaming: ingress topic

Launch La Roca with a target topic:

```bash
ROCK_CONCRETE_ENABLED=1 \
ROCK_CONCRETE_INGRESS_TOPIC=state_feed \
./bin/micro-pubsub
```

The engine:

1. Creates/opens `state_feed`.
2. Arms a 1 ms `timerfd` in the master epoll set.
3. On every tick scans blocks `1..ceiling` with AVX2 (scalar fallback without
   AVX2), comparing the slab against an in-process shadow.
4. For a stabilized diff, publishes the full 64-byte snapshot as a message
   (`key = none`, `payload = 64 B`).
5. Advances the shadow **only after** the publish succeeds; a full ring retries
   on the next tick (at-least-once, no loss).

External writers (i.e. Concrete) simply update a block:

```bash
python3 - <<'PY'
data = b'REMOTE-9'.ljust(64, b'\0')
with open('/dev/shm/concrete.data', 'r+b') as f:
    f.seek(9 * 64)
    f.write(data)
PY
```

Consume it like any topic:

```bash
curl -s http://127.0.0.1:8080/sub/state_feed/0 > snapshot.bin   # 64 bytes
curl -s 'http://127.0.0.1:8080/sub/state_feed' -H 'X-Roca-Group: 7'
curl -s http://127.0.0.1:8080/batch/state_feed/0
```

Notes:

* **Anti-echo:** writes made by La Roca itself through `X-Concrete-Block` update
  SHM *and* the shadow, so they are never re-emitted as ingress events.
* **Grid isolation:** in Grid mode the scan stops at block `47`; heartbeat
  churn in `48..63` can never pollute the ingress topic.
* Ingress messages are ordinary ring messages: CRC32C, exact length,
  consumer groups and `traceparent` rules apply unchanged.

---

## 6. Grid Control Plane (Epic 5)

Enable it with:

```bash
ROCK_CONCRETE_ENABLED=1 ROCK_CONCRETE_GRID=1 ROCK_NODE_ID=2 \
ROCK_REDIRECT_IP=10.10.0.12 ./bin/micro-pubsub
```

### 6.1 Slot layout (block `48 + node_id`, 64-byte aligned)

| Offset | Size | Field | Semantics |
|:---:|:---:|:---|:---|
| `+0` | 4 | `magic` | `"LRG2"` (`0x3247524C` LE); written last, marks a valid slot |
| `+4` | 1 | `node_id` | `0..15` |
| `+5` | 1 | `state_flags` | bit 0 `ONLINE`, bit 1 `DRAINING`, bit 2 `PRESSURE`, bit 3 `LEADER` |
| `+6` | 2 | `http_port_be` | Data-plane TCP port, network order (`8080`) |
| `+8` | 4 | `ipv4_be` | Advertised IPv4, network order |
| `+12` | 2 | `gossip_port_be` | UDP gossip port, network order |
| `+14` | 2 | `topic_count` | Active registered topics |
| `+16` | 8 | `heartbeat_epoch_ms` | Monotonic epoch, incremented on every publication |
| `+24` | 8 | `total_claim_seq` | Sum of `HDR_CLAIM_SEQ` over local topics |
| `+32` | 8 | `max_topic_lag` | Worst `claim_seq - consumer_head` |
| `+40` | 2 | `max_util_permille` | Peak utilization (`0..1000`) |
| `+42` | 2 | `worker_count` | Configured `SO_REUSEPORT` workers |
| `+44` | 20 | reserved | Zero-filled |

Exactly one process writes a given slot: **Worker 0** of the node that owns it.

### 6.2 Producing Grid state

Only the engine writes blocks `48..63`:

* Every `ROCK_CONCRETE_GRID_MS` the owner recalculates the aggregates and
  rewrites its slot.
* `PRESSURE` latches when `max_util_permille >= 900` and releases below `800`.
* On `SIGTERM`/`SIGINT`, `DRAINING` replaces `ONLINE` **before** the 2-second
  client drain starts, then the slot is marked dirty and Concrete is woken.

There is intentionally **no HTTP write path** for Grid blocks.

### 6.3 Consuming Grid state

**`/meta`** (any worker) appends Grid fields to each live node object:

```json
{"cluster_size":3,"leader":0,"nodes":[
  {"id":0,"part":1,"state":"online","lag":0,"util":0,"ip":"10.10.0.10"},
  {"id":1,"part":2,"state":"pressure","lag":50,"util":950,"ip":"10.10.0.11"},
  {"id":2,"part":4,"state":"online","lag":0,"util":10,"ip":"10.10.0.12"}
]}
```

* `state` is `online`, `pressure` or `draining`.
* `lag` and `util` come straight from the SHM slot.
* Nodes without a valid `"LRG2"` slot keep the v1.5.0 shape (no extra fields).

**`307 Temporary Redirect`** selection (`concrete_grid_select_owner`):

1. Only foreign partition owners that are `ALIVE` are considered.
2. `DRAINING` / non-`ONLINE` peers are excluded immediately.
3. `PRESSURE` peers receive a `+1000` score penalty.
4. The healthy peer with the lowest `max_util_permille` wins.
5. With the Grid disabled it tail-calls `find_foreign_owner` (exact v1.5.0
   behavior).

**Peer discovery** (Worker 0): every valid online slot is upserted into
`cluster.idx` (NodeID, epoch, `ALIVE`, partition seed) and into the address
registry used by `/meta` and redirects. No DNS syscall is made by La Roca.
If a peer's epoch stops advancing for `ROCK_GRID_STALE_MS`, its `ALIVE` bit is
cleared; a new epoch re-admits it immediately.

---

## 7. End-to-End Example (Docker Compose)

Runnable versions of both orchestrators live in
[`examples/concrete/`](../examples/concrete/README.md):
`docker-compose.yaml` (two nodes + sidecars) and `helm/` (StatefulSet with a
shared memory-backed `/dev/shm`). The Compose excerpt below is the minimal
single-pod shape.

```yaml
services:
  concrete:
    image: <concrete-image>
    volumes:
      - concrete-shm:/dev/shm
    environment:
      CONCRETE_PORT: "9090"

  la-roca:
    image: la-roca-pubsub:2.0.0
    ports:
      - "8080:8080"
      - "8081:8081/udp"
    volumes:
      - concrete-shm:/dev/shm
      - topics:/app/topics
    environment:
      ROCK_CONCRETE_ENABLED: "1"
      CONCRETE_PORT: "9090"
      ROCK_CONCRETE_INGRESS_TOPIC: "state_feed"
      ROCK_CONCRETE_GRID: "1"
      ROCK_NODE_ID: "0"
      ROCK_REDIRECT_IP: "10.10.0.10"

volumes:
  concrete-shm:
  topics:
```

Then:

```bash
# Produce into app block 5
curl -X POST -H 'X-Concrete-Block: 5' --data-binary 'HELLO' \
  http://127.0.0.1:8080/pub/orders

# Inspect the raw state
curl -s http://127.0.0.1:8080/state/5 | xxd

# Consume ingress events (external Concrete writes)
curl -s http://127.0.0.1:8080/sub/state_feed/0

# Inspect Grid telemetry
curl -s http://127.0.0.1:8080/meta
```

---

## 8. Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `ERROR: concrete SHM size mismatch (expected 4096 bytes)` | `concrete.data` exists with another size. Delete it or truncate to 4096. |
| `ERROR: concrete SHM unavailable` | `/dev/shm` not writable or not shared with the sidecar. |
| `ERROR: ROCK_NODE_ID must be 0..15 when ROCK_CONCRETE_GRID=1` | Fix `ROCK_NODE_ID` or disable Grid mode. |
| `X-Concrete-Block: 48` returns `400` | Expected in Grid mode (Grid blocks are reserved). |
| `/state/N` returns `503` | Bridge disabled (`ROCK_CONCRETE_ENABLED` not `1`). |
| No ingress messages | Topic not configured, scan ceiling excludes the block, or the block equals the shadow (write changed nothing). |
| Ingress events duplicated | At-least-once by design: a failed ring append leaves the shadow untouched. Use consumer offsets/`X-Roca-Group` for dedup state. |
| `/meta` lacks `state`/`util` | Grid disabled or the slot magic is not `"LRG2"` yet (first tick). |
| Redirects ignore Grid pressure | `ROCK_CONCRETE_GRID` is not `1`, or the request did not target a foreign partition. |

### Inspecting the slab by hand

```bash
# Dirty bitmap
od -An -tx8 -j 8 -N 8 /dev/shm/concrete.data

# Block 50 (Grid node 2)
dd if=/dev/shm/concrete.data bs=64 skip=50 count=1 status=none | xxd
```

---

## 9. Invariants & Security

* No network protocol is exposed by the bridge: only local shared memory and
  a loopback UDP wake-up.
* The slab file is created `0644`; anyone who can write it can forge blocks.
  Run La Roca and Concrete as the same trusted user.
* `X-Concrete-Block` is parsed within the HTTP header block only (bounded by
  `\r\n\r\n`) and can never read past the request.
* Grid slots are single-writer per node; readers use stabilized 64-byte reads
  and tolerate torn snapshots.
* Application ceiling in Grid mode is a hard security boundary: HTTP clients
  cannot spoof control blocks `48..63`.

---

## 10. Quick Reference

| Endpoint | Purpose | Writes SHM? |
|----------|---------|-------------|
| `POST /pub/<topic>` + `X-Concrete-Block: N` | Publish + materialize block | Yes (`1..ceiling`) |
| `POST /mpub/<topic>` + `X-Concrete-Block: N` | Batch publish + last line wins | Yes (`1..ceiling`) |
| `GET /state/N` | Raw 64-byte block | No |
| `GET /sub/...`, `GET /batch/...` | Consume ring messages (ingress included) | No |
| `GET /meta` | Topology + Grid `state`/`lag`/`util` | No |
| `307` on foreign key | Routed to the healthiest owner | No |

Relevant source modules: `src/concrete/` (bridge) and
`src/concrete/grid/` (control plane). Acceptance suites:
`tests/concrete/` and `tests/concrete_grid/`.
