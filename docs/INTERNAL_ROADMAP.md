# 🛠️ La Roca: Hacking & Internal Engineering Guide

This document is intended for systems engineers, low-level contributors, and the core team. It details the internal roadmap, architectural constraints, and exact implementation guidelines required to modify **La Roca Micro-PubSub** without breaking its $O(1)$ deterministic performance.

> **⚠️ Architectural Boundaries & Non-Goals:** Before proposing features or opening a PR, read [`ARCHITECTURE_DECISIONS.md`](./ARCHITECTURE_DECISIONS.md). Capabilities such as native TLS 1.3, ARM64 support, in-process `SIGHUP` hot-reload, gRPC/Protobuf, or `libc`/high-level runtimes are explicitly delegated to infrastructure or excluded by design.

---

# ⚙️ Internal Engineering & DX Roadmap

While the main `README.md` outlines high-level features (like HTTP/1.1 Keep-Alive and `io_uring`), this document tracks the deep internal refactoring, low-level optimizations, and Developer Experience (DX) improvements planned for the core Assembly engine.

---

## 1. Network & I/O Optimization

While La Roca currently saturates network interfaces by eliminating `libc` overhead, the consumer fan-out process and state tracking still have room for extreme low-level optimization. Our goal is to completely bypass user-space memory copying and implement stateless, resilient offset tracking.

### 1.1. True Zero-Copy Payload Delivery (`sys_sendfile`)
> ✅ **Implemented in v1.4.0.** The registry now stores the open topic FD; `handle_sub` sends headers via `sys_write` and the payload via `sys_sendfile` (`locate_message` in `subscriber.asm` returns the file offset + length without copying).

Currently, when a subscriber requests a message, the engine calculates the $O(1)$ `mmap` pointer, loads the payload into the L1 cache, and dispatches it to the socket buffer using `sys_write`. For massive fan-out scenarios (1 publisher to 10,000 subscribers), this pollutes the CPU cache unnecessarily.

**The Goal:** Instruct the Linux Kernel to transfer bytes directly from the page cache (the topic file) to the network socket buffer, ensuring the payload bytes never touch user-space registers.

**Execution Plan:**
1. **Syscall Transition:** Replace `sys_write` (syscall 1) with `sys_sendfile` (syscall 40) in the consumer delivery loop.
2. **File Descriptor Management:** The engine must keep the original file descriptor (`in_fd`) of the topic open, alongside the client socket (`out_fd`).
3. **Register Topology for `sys_sendfile`:**
   * `RAX`: `40` (syscall number for `sendfile`).
   * `RDI`: `out_fd` (The subscriber's `epoll` socket).
   * `RSI`: `in_fd` (The topic file descriptor).
   * `RDX`: Pointer to the absolute byte offset of the message inside the file (calculated using our $O(1)$ geometry: `BaseHeader + (Sequence * SlotSize)`).
   * `R10`: `count` (The exact length of the payload).

```nasm
; Zero-Copy Delivery Draft
mov rax, 40                 ; sys_sendfile
mov rdi, [client_socket]    ; out_fd
mov rsi, [topic_fd]         ; in_fd
lea rdx, [calculated_offset]; offset pointer (must be in memory, not literal)
mov r10, [payload_size]     ; count
syscall
```

4. **Impact:** The CPU strictly acts as an orchestrator, orchestrating DMA (Direct Memory Access) transfers. This practically eliminates CPU utilization during massive subscriber spikes.

### 1.2. Resilient Consumer Offset Tracking
Publisher sequence generation is mathematically flawless thanks to `lock xadd`. However, consumer state (where a subscriber left off) is currently handled purely in-memory by the client. If a subscriber disconnects, it must explicitly request a sequence number upon reconnect, or risk missing messages.

**The Goal:** Persist Consumer Group offsets synchronously without introducing locks, blocking I/O, or colliding with the global Register Topology (`R14` is strictly reserved for the v1.5.0 `cluster.idx` Control Plane map).

**Execution Plan:**
1. **The Offset Map:** Introduce a secondary, micro-`mmap` file per topic (e.g., `topic_name.idx`), storing its base pointer inside the per-topic registry struct in `.bss`.
2. **Memory Layout:** This file is fundamentally an array of 64-bit integers (`QWORD`), where each index represents a unique Consumer Group ID.
   - `Slot 0` = Consumer Group 0 Offset
   - `Slot 1` = Consumer Group 1 Offset
3. **Wait-Free Updates:** Since each Consumer Group is assigned a specific, non-overlapping 8-byte slot in the index file, consumers can update their offsets concurrently without locks.
4. **Implementation Detail:** After a successful `sys_sendfile` or `sys_write` to the consumer, the engine loads the topic's offset map base pointer into a scratch register (`R8`) and executes a direct memory write—leaving pinned registers (`R12`, `R13`, `R14`) completely untouched:

```nasm
; R8  holds the base pointer to topic_name.idx (loaded from topic registry in .bss)
; RCX holds the Consumer Group ID
; R9  holds the next sequence number to fetch
mov [r8 + rcx * 8], r9      ; O(1) persistent offset update
sfence                      ; Ensure memory barrier before next read
```

5. **Impact:** Instant $O(1)$ resume capability. If a Kubernetes pod dies and reconnects presenting its Consumer Group ID, the engine instantly loads the topic's `idx` base pointer into `R8`, fetches `[r8 + group_id * 8]`, and resumes streaming without rescanning.

---

## 2. CPU & Memory Mechanics

La Roca’s core performance relies on keeping the processor in its "hot path" (L1/L2 cache) and treating memory as strict mathematical geometry. The next evolution of the internal engine focuses on maximizing throughput per clock cycle via vectorization and ensuring infinite capacity without downtime.

### 2.0. AVX2 SIMD Delimiter Scanning & Zero-Cost Syscall Macros
> ✅ **Implemented in v1.4.0.** The `/mpub` batch ingestion hot-loop now scans 32 bytes per iteration using AVX2 (`vpcmpeqb` + `vpmovmskb` + `tzcnt`), with dynamic `cpuid` feature detection at boot and transparent scalar fallback. System V ABI calls are encapsulated in compile-time macros (`syscalls.inc`).

Prior to v1.4.0, batch message ingestion scanned incoming network buffers byte-by-byte to locate `\n` delimiters. While fast, scalar scanning wasted CPU cycles on memory-bound loops.

**Implementation Details:**
1. **32-Byte Vectorized Scanning:** The parser loads 32-byte chunks of the RX buffer into `YMM` registers and compares them in parallel against a broadcast `\n` mask (`0x0A`).
2. **$O(1)$ Offset Extraction:** `vpmovmskb` compresses the comparison result into a 32-bit general-purpose bitmask, and `tzcnt` (Count Trailing Zeros) extracts the exact byte offset of the delimiter in a single instruction.
3. **Runtime CPU Dispatch (`cpuid`):** At startup, the engine queries `cpuid` (leaf `7`, subleaf `0`, `EBX` bit 5) to verify AVX2 support. On older CPUs or restricted micro-VMs without AVX2, it transparently dispatches to the scalar fallback path.
4. **Zero-Cost DX (`syscalls.inc`):** All Linux `syscall` invocations are wrapped in compile-time NASM macros, enforcing the strict Register Topology (`R12` pinned to the `mmap` base, `R13` managing atomic sequence generation via `lock xadd`).

```nasm
; AVX2 32-byte Delimiter Scan (Hot Path)
vmovdqu   ymm1, [rsi]       ; Load 32 bytes from RX buffer
vpcmpeqb  ymm2, ymm1, ymm0  ; Compare in parallel against broadcast '\n' (ymm0)
vpmovmskb eax, ymm2         ; Collapse 32-byte comparison into 32-bit mask
test      eax, eax
jz        .next_chunk       ; No delimiter in these 32 bytes, advance RSI by 32
tzcnt     ecx, eax          ; Exact byte offset of '\n' in O(1)
```

**Impact:** Sustained **~2.32M messages/sec** on `/mpub` (batch size 100) on a standard 4-core laptop CPU (Intel i5-1135G7) inside a **15.4 KB** static ELF binary.

### 2.1. Dynamic Hot-Resizing (`sys_mremap`)
Topics currently utilize a pre-allocated `mmap` region with a fixed memory geometry. If a topic reaches maximum capacity, it acts as a Ring Buffer (overwriting old data). For non-volatile stream processing, we need the ability to expand the memory space dynamically on the fly.

**The Goal:** Expand the memory-mapped file without halting the publisher hot-loop or invalidating existing memory offsets.

**Execution Plan:**
1. **Threshold Trapping:** The `lock xadd` publisher sequence logic must trap when the sequence counter exceeds 90% of the maximum capacity.
2. **File Truncation:** Trigger `sys_ftruncate` (syscall 77) to grow the underlying NVMe disk file allocation.
3. **Memory Remapping (`sys_mremap`):** Execute `sys_mremap` to expand the virtual memory mapping.
4. **Implementation Detail & Constraints:** We MUST pass the `MREMAP_MAYMOVE` flag (value `1`). If the kernel cannot grow the memory block in place, it will relocate the entire map to a new virtual address. We must atomically update our pinned `R12` register to the new address returned in `RAX`.

```nasm
; Dynamic Hot-Resize Draft
mov rax, 25                 ; sys_mremap syscall number
mov rdi, r12                ; old_address (our Pinned R12 base pointer)
mov rsi, [old_size]         ; old map size
mov rdx, [new_size]         ; requested new map size
mov r10, 1                  ; flags = MREMAP_MAYMOVE
syscall

; CRITICAL: Update the pinned base pointer immediately
; All subsequent O(1) calculations will natively use the new memory region
mov r12, rax
```

5. **Impact:** Infinite topic retention with zero downtime. Publishers and consumers experience a microsecond jitter during the remap, followed immediately by uninterrupted $O(1)$ memory access.

---

## 3. Security & Continuous Testing

Building a network-facing router in pure x86_64 Assembly removes the memory safety nets provided by compilers like Rust or Go. A single off-by-one error in our L7 HTTP parser could lead to a buffer over-read or a catastrophic segmentation fault. To mitigate this, we rely on mathematically proven boundaries and continuous automated fuzzing.

### 3.1. Continuous Fuzzing Pipeline (AFL++)
> ✅ **Implemented in v1.4.0.** `parse_http_request` extracted to `src/routers/parse_http_request.asm` (pure, no side effects); `tests/afl_harness.c` + `make fuzz` + `tests/test_fuzz_smoke.sh` added. Run `afl-fuzz -i tests/corpus -o tests/findings ./bin/fuzz_parser` for the campaign.

Our custom HTTP router (`route_api.asm`) manually inspects network buffers in the L1 cache. Because we expect highly specific structures (like `cmp eax, 0x20544547` for `"GET "`), an attacker might send malformed bytes to trick our bitmasking logic.

**The Goal:** Prove the absolute memory safety of the L7 Router by bombarding it with mutated payloads using AFL++ (American Fuzzy Lop).

**Execution Plan:**
1. **The C Harness:** We cannot easily fuzz the `epoll` network loop directly. Instead, we write a minimal C harness (`tests/afl_harness.c`) that bypasses the network layer. It reads mutated data from `STDIN` and passes the memory pointer directly to our Assembly routing subroutine.

```c
// tests/afl_harness.c
#include <unistd.h>

// Declare our external Assembly subroutine
extern void parse_http_request(char* buffer, int length);

int main() {
    char buffer[8192];
    // AFL++ feeds mutated payloads via STDIN (fd 0)
    int len = read(0, buffer, sizeof(buffer));
    if (len > 0) {
        // Jump directly into La Roca's L7 router
        parse_http_request(buffer, len);
    }
    return 0;
}
```

2. **Integration (`make fuzz`):**
   * Compile the Assembly router as a statically linked object (`nasm -f elf64 route_api.asm`).
   * Compile the harness with the AFL++ compiler: `afl-gcc tests/afl_harness.c route_api.o -o fuzzer_bin`.
   * Run AFL++ with a starting corpus of valid HTTP requests and massive `X-Roca-Key` payloads.
3. **Validation Criteria:** The router must NEVER crash (SegFault). It must gracefully exhaust its parsing loop and jump to the `400 Bad Request` fallback block regardless of how corrupted the input string is.

### 3.2. ABI Auditing & Test-Driven Assembly
When contributing new logic, developers often accidentally clobber volatile registers (like `RCX` or `R11` during a `syscall`).

**The Goal:** Catch ABI violations before they merge into the `main` branch.

**Execution Plan:**
* **`strace` Fault Injection:** Use `strace -e fault=write` during integration tests to intentionally make `sys_write` fail (simulating a broken pipe). The Assembly engine must catch the negative return value in `RAX`, correctly pop all preserved registers, and jump to the socket cleanup subroutine without leaking memory or leaving zombie file descriptors in the `epoll` instance.
* **GDB Scripting:** Implement automated GDB scripts in GitHub Actions that place breakpoints at the start and end of critical subroutines, asserting that the values of `R12` (mmap base) and `R13` (sequence counter) remain completely unmutated.

---

## 4. Distributed Grid (v1.5.0 — Epic 1)

> ✅ **Implemented in v1.5.0.** All eleven stories of the epic are green in
> `tests/grid/run_grid_tests.sh` (37 acceptance tests). The epic's blueprint
> below is preserved verbatim; the shipped design diverged in two deliberate
> ways, both documented inline: (a) `cluster.idx` and the node address
> registry live in `.bss` pointers instead of a permanently pinned `R14`, and
> (b) peer discovery gained a zero-libc DNS path so Kubernetes headless
> services need no static `ROCK_PEERS` (see §4bis in `ARCHITECTURE.md` §4.5).

To achieve High Availability (HA) and horizontal partitioning without introducing L7 proxies (Envoy/HAProxy) or external consensus databases (ZooKeeper/etcd), La Roca v1.5.0 introduces a **Zero-Hop Native Control Plane**. Routing complexity is pushed to **Smart Clients**, while the broker maintains cluster state in a shared 4 KB `mmap` region (`cluster.idx`) pinned to `R14`.

### 4.1. Dynamic Topology Discovery (`GET /meta`)
Smart Clients bootstrap their local routing tables by querying `GET /meta` on any seed node.

> ✅ **Implemented.** `handle_meta.asm` + `meta_json.asm` scan the live
> `cluster.idx` map and serialize it with an in-place `Content-Length`
> placeholder. Each node entry also carries the IP captured by the gossip
> receive path (`"ip":"..."`), so Smart Clients route directly after one
> topology fetch.

**Execution Plan:**
1. **Live State Scan:** `handle_meta.asm` iterates over the 16-byte slots in `cluster.idx` (base pointer `R14`), filtering for nodes with `STATUS_ALIVE` set.
2. **Zero-Allocation JSON Assembly:** Constructs the JSON array directly in the `.bss` TX scratchpad using `rep movsb` for static tokens and a custom division-free `itoa.asm` subroutine for integer IDs.
3. **In-Place `Content-Length` Injection:** Copies a pre-padded HTTP header template (`Content-Length:     \r\n\r\n`) from `.rodata`, appends the JSON body, calculates the exact byte length, and overwrites the 4-byte placeholder in-place without shifting memory.

### 4.2. Zero-Hop Routing Fallback (`307 Temporary Redirect`)
If a client publishes to the wrong partition (either a dumb client like `curl` or a Smart Client with a stale map), the node never proxies the payload.

> ✅ **Implemented, refined by Story 1.9.** `handle_redirect.asm` assembles the
> 307 in a bounded `.bss` scratchpad (with a 414 guard for oversized URIs). The
> `Location` is now built from the **live topology**: `node_addrs.asm` resolves
> the lowest ALIVE node owning a partition the local node does not own, and
> only falls back to `ROCK_REDIRECT_IP:ROCK_REDIRECT_PORT` when no foreign
> owner exists.

**Execution Plan:**
1. **L1 Partition Check:** On `/pub` or `/mpub`, the router hashes `X-Roca-Key` (FNV-1a) and checks partition ownership against `cluster.idx` (`R14`).
2. **Zero-Allocation Redirect:** On a mismatch, the engine looks up the owner's IP:Port in `cluster.idx`, assembles a `307 Temporary Redirect` with the `Location` header in the `.bss` TX buffer, dispatches it via `DO_SYS_WRITE`, and lets the Smart Client self-heal its local routing table.

### 4.3. Zero-Allocation UDP Control Plane (`cluster.idx`)
Nodes exchange cluster topology via a non-blocking `SOCK_DGRAM` UDP socket multiplexed directly into the master `epoll` loop.

> ✅ **Implemented.** One deliberate deviation from the draft: `cluster.idx`
> lives in `.bss` (`cluster_idx_ptr`) instead of a permanent `R14` pin — every
> grid routine defines its own callee-saved frame, and the O(1)
> `movdqu [map + NodeID*16]` commit is unchanged. The receive path also
> captures the sender's IPv4 into `node_addrs[NodeID]` (Story 1.9).

**Execution Plan:**
1. **16-Byte Heartbeat Layout:** `[NodeID_4B][Epoch_4B][Flags_4B][Partitions_4B]`.
   - `Flags_4B`: Bit 0 = `STATUS_ALIVE`, Bit 1 = `FLAG_IS_LEADER`.
2. **Pinned Memory Map (`R14`):** `cluster.idx` is mapped at boot (`4096` bytes, supporting up to 255 nodes at 16 bytes/slot) and permanently pinned to `R14`.
3. **Vectorized State Updates:** Incoming UDP packets are written directly into `[R14 + NodeID * 16]` using single-instruction SIMD writes (`vmovdqu` / `movdqu`), keeping control-plane overhead strictly $O(1)$.

### 4.4. Deterministic Raft-Lite FSM (Leader Election & Failover)
To avoid multi-round voting storms in Assembly, leadership is resolved deterministically during `epoll` idle ticks.

> ✅ **Implemented.** Plus a hardening fix: authoritative topology frames are
> re-broadcast with the `LEADER` flag stripped, so a dead leader's slot can
> never re-arm the election timer on followers (leadership is learned from the
> current leader's live beacon only). Stories 1.6–1.8 extend the plane with
> zero-libc DNS discovery, pod-ordinal identity and scheduled peer
> reconciliation (`ARCHITECTURE.md` §4.5).

**Execution Plan:**
1. **Single Clock Syscall per Tick:** Execute `sys_clock_gettime(CLOCK_MONOTONIC)` **once** per `epoll_wait` return and cache the timestamp in `.bss`.
2. **Deterministic Tie-Breaker:** If a `FOLLOWER` detects that the Leader's last heartbeat delta exceeds `ELECTION_TIMEOUT` (500ms), it scans `cluster.idx` using branchless `cmov` instructions to find the highest alive `NodeID`. If its own `NodeID` is the highest, it promotes itself to `LEADER`.
3. **Authoritative Failover:** Only the `LEADER` marks timed-out peers (`FAILOVER_TIMEOUT` = 1000ms) as `STATUS_DEAD`, reassigns their partitions via a deterministic Round-Robin bitmask, and broadcasts an authoritative UDP packet (`FLAG_IS_LEADER=1`). Followers immediately overwrite their local `cluster.idx` state.

---

## 5. Day-2 Production Readiness (v1.5.0 / v1.6.0)

This section translates the native Assembly requirements from `ARCHITECTURE_DECISIONS.md` into low-level implementation specs. All capabilities here are designed to protect data integrity and operational stability without adding heap allocations or degrading the L1 hot path.

### 5.1. Graceful Shutdown (`sys_signalfd` + `sys_msync`) — *v1.5.0*
Instead of using asynchronous POSIX signal handlers (which risk re-entrancy bugs and register clobbering), signals are treated as standard file descriptors inside the master `epoll` loop.

> ✅ **Implemented in v1.5.0** (`src/core/signal_shutdown.asm`, tests
> T1.10.1–T1.10.3): bounded idle-exit drain, `msync(MS_SYNC)` on every topic
> `mmap` plus `cluster.idx`, clean `exit_group(0)` — verified by `strace`.

**Execution Plan:**
1. **Signal Masking:** At boot, block `SIGTERM` and `SIGINT` via `sys_rt_sigprocmask` so the kernel does not terminate the process abruptly.
2. **Epoll Integration:** Create a signal descriptor via `sys_signalfd4` (syscall `289`) and register it in the `epoll` instance.
3. **Deterministic Drain:** When `epoll_wait` returns the `signalfd` event:
   - Close the listening TCP socket (`accept` stops immediately).
   - Drain active in-flight sockets until buffers flush or a hard deadline expires.
   - Execute `sys_msync(R12, map_size, MS_SYNC)` on all active `mmap` regions and `cluster.idx` (`R14`).
   - Invoke `sys_exit_group(0)`.

### 5.2. Differentiated Health Checks (`/ready`) — *v1.5.0*
While `/live` confirms the event loop is responsive, orchestrators (Kubernetes) require `/ready` to gate traffic until storage and cluster state are initialized.

> ✅ **Implemented in v1.5.0** (`src/handlers/handle_ready.asm`, tests
> T1.11.1–T1.11.3): the flag also flips to `0` the instant draining begins,
> and the L7 router intercepts `GET /rea` with the same 64-bit mask trick
> before any parsing.

**Execution Plan:**
- Maintain a single atomic state flag in `.bss` (`engine_ready_flag`, initialized to `0`).
- Flip the flag to `1` only after `mmap` topic files are mapped, `cluster.idx` (`R14`) is bound, and the UDP control plane socket is listening.
- `GET /ready` performs a single `cmp byte [rel engine_ready_flag], 1` and dispatches pre-allocated `.rodata` `200 OK` or `503 Service Unavailable` responses.

### 5.3. Explicit Backpressure & Anti-Slowloris Timeouts — *v1.5.0 → carried to the backlog*

> ⏳ **Not implemented in v1.5.0.** The 503 machinery exists (the readiness
> gate reuses static responses) but the TCP-side socket timeouts, header
> ceilings and 429 backpressure are still open work; carried to the backlog
> together with the v1.6.0 items below.
To prevent resource exhaustion under saturation or malicious slow clients, limits are enforced deterministically at the socket and parser layers.

**Execution Plan:**
1. **Static Backpressure:** When internal rings or FD tables hit capacity, immediately write a pre-allocated `.rodata` `503 Service Unavailable` or `429 Too Many Requests` response and close the socket—never queue unboundedly.
2. **Kernel Socket Timeouts:** Apply `SO_RCVTIMEO`, `SO_SNDTIMEO`, and `TCP_NODELAY` via `sys_setsockopt` (syscall `54`) on every accepted client FD.
3. **Hard Byte Ceilings:** Enforce strict upper bounds on HTTP header length and payload size inside `parse_http_request.asm`, jumping immediately to `413 Payload Too Large` or `431 Request Header Fields Too Large` on overflow.

### 5.4. Lock-Free Multi-Core Scaling (`SO_REUSEPORT`) — *v1.6.0*
Rather than introducing user-space mutexes or thread-pool synchronization, La Roca scales across CPU cores using independent worker processes.

**Execution Plan:**
- Set `SO_REUSEPORT` (option `15` on `SOL_SOCKET`) via `sys_setsockopt` before `sys_bind`.
- Spawn $N$ independent single-threaded La Roca instances pinned to distinct CPU cores (`taskset` / `sys_sched_setaffinity`), delegating incoming TCP connection distribution to the Linux kernel's RSS/hash balancer with zero user-space locks.

### 5.5. Hardware-Accelerated Crash Recovery (`crc32`) — *v1.6.0*
To guarantee zero corruption in `mmap` storage after a hard `SIGKILL` or power loss, each written message block is protected by a hardware checksum.

**Execution Plan:**
1. **Write Path:** Compute a 32-bit CRC32C checksum over the payload using the x86_64 SSE4.2 `crc32` instruction (8 bytes per cycle) and store it in the slot header.
2. **Boot Validation:** On startup, scan the tail of the `mmap` file from the last known sequence. If a partial write fails the `crc32` check, deterministically truncate the corrupted tail and reset the `R13` sequence counter to the last valid slot.

```nasm
; Hardware CRC32C Checksum Loop (SSE4.2)
xor   eax, eax              ; Clear accumulator
.crc_loop:
    crc32 rax, qword [rsi]  ; Process 8 bytes in hardware
    add   rsi, 8
    dec   rcx
    jnz   .crc_loop
```

### 5.6. Passive W3C Trace Context Propagation (`traceparent`) — *v1.6.0*
Enables distributed tracing visibility without linking an OpenTelemetry SDK.

**Execution Plan:**
- During `POST /pub`, check for the `traceparent:` header in the RX buffer.
- If present, copy the fixed 55-byte W3C trace string into the message slot's metadata header using unaligned vector moves (`vmovdqu`).
- During `GET /sub`, emit the stored 55 bytes back as a `traceparent` response header alongside the payload.

---

> **Final Note to Contributors:**
> La Roca is an exercise in extreme mechanical sympathy. Every instruction counts. Every byte of memory has a purpose. Do not add abstractions for comfort. Respect the silicon.
