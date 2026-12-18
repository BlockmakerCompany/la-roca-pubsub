; -----------------------------------------------------------------------------
; Module: src/core/config.inc
; Project: La Roca Micro-PubSub
; Responsibility: System-wide macros, syscall definitions, and constants.
; -----------------------------------------------------------------------------
;
; ⚡ REGISTER TOPOLOGY MAP (The Sacred ABI)
;   In a zero-libc kernel, losing register state across a syscall or `call`
;   means a segfault. These pins are ENFORCED engine-wide:
;
;   PINNED (callee-saved, never used for temp math):
;     R12 = mmap base pointer of the active topic (or loop bookkeeping).
;     R13 = global sequence counter address / loop bookkeeping.
;     RBP / RSP = stack frame. Before a `call`, RSP MUST be 16-byte aligned.
;
;   VOLATILE (assume destroyed after any syscall):
;     RAX, RCX, RDX, RSI, RDI, R8-R11.
;     RCX and R11 are ALWAYS clobbered by the kernel (RIP/RFLAGS save slots).
;     Push/pop any of these around a syscall if the /mpub loop still needs them.
;
;   CALLEE-SAVED (preserved across `call` per System V AMD64 ABI):
;     RBX, RBP, R12-R15. Subroutines that use them MUST push/pop them.
;
;   Full rationale: docs/REGISTER_TOPOLOGY.md
; -----------------------------------------------------------------------------

; Logger Levels
%define LOG_INFO  0
%define LOG_WARN  1
%define LOG_ERROR 2

; Epoll Constants
%define EPOLLIN 1
%define EPOLL_CTL_ADD 1

; HTTP Route Codes (parse_http_request return values)
%define ROUTE_NOT_HANDLED 0
%define ROUTE_LIVE        1
%define ROUTE_STATS       2
%define ROUTE_SUB         3
%define ROUTE_BATCH       4
%define ROUTE_PUB         5
%define ROUTE_MPUB        6
%define ROUTE_BAD_TOPIC   7
%define ROUTE_META        8
%define ROUTE_STATE       9

; Common Syscalls (x86_64)
%define SYS_READ      0
%define SYS_WRITE     1
%define SYS_OPEN      2
%define SYS_CLOSE     3
%define SYS_LSEEK     8
%define SYS_MMAP      9
%define SYS_MUNMAP    11
%define SYS_MREMAP    25
%define SYS_MSYNC     26
%define SYS_SENDFILE  40
%define SYS_SOCKET    41
%define SYS_ACCEPT    43
%define SYS_SENDTO    44
%define SYS_RECVFROM  45
%define SYS_BIND      49
%define SYS_LISTEN    50
%define SYS_SETSOCKOPT 54
%define SYS_EXIT      60
%define SYS_FTRUNCATE 77
%define SYS_MKDIR     83
%define SYS_TIME      201
%define SYS_CLOCK_GETTIME 228

%define SYS_EPOLL_WAIT  232
%define SYS_EPOLL_CTL   233
%define SYS_TIMERFD_CREATE 283
%define SYS_TIMERFD_SETTIME 286
%define SYS_EPOLL_CREATE1 291

; Network constants shared by the TCP and UDP planes
%define AF_INET       2
%define SOCK_DGRAM    2
%define SOCK_NONBLOCK 0x800
%define IPPROTO_UDP   17
%define SOL_SOCKET    1
%define SO_REUSEPORT  15
%define SYS_SCHED_SETAFFINITY 203
%define CPU_SET_SIZE  128        ; 1024 CPUs / 8 bits

; -----------------------------------------------------------------------------
; Topic storage geometry - single source of truth.
; The hot topic_registry entry stays exactly 32 B (L1D-fitted); any additional
; per-topic metadata lives in parallel .bss arrays indexed by the same slot.
; -----------------------------------------------------------------------------
%define TOPIC_HEADER_SIZE    256
%define TOPIC_ENTRY_SIZE     32
%define TOPIC_NAME_SIZE      16
%define TOPIC_ENTRY_MMAP_OFF 16
%define TOPIC_ENTRY_FD_OFF   24
%define MAX_TOPICS           1024

; Topic Header v2 field offsets inside the 256-byte mmap preamble.
%define HDR_CLAIM_SEQ       0
%define HDR_MSG_SIZE        8
%define HDR_MAX_MSGS        16
%define HDR_KEY_SIZE        24
%define HDR_MAGIC           32
%define HDR_VERSION         36
%define HDR_MAP_SIZE        40
%define HDR_COMMITTED_TAIL  48
%define HDR_CONSUMER_HEAD   56
%define HDR_FLAGS           64

%define TOPIC_MAGIC_V2      0x3243524C  ; "LRC2" little-endian
%define TOPIC_VERSION_V2    2
%define FLAG_RETENTION_GROW 1          ; bit 0 of HDR_FLAGS: append-only grow
%define MREMAP_MAYMOVE      1

; -----------------------------------------------------------------------------
; Consumer offset index (Story 4.1): <topic>.idx = 512 groups x 8 B = 4096 B.
; -----------------------------------------------------------------------------
%define IDX_MAP_SIZE        4096
%define IDX_SLOT_SIZE       8
%define GROUP_MAX           511
%define O_RDWR_CREAT        66     ; O_RDWR | O_CREAT

; -----------------------------------------------------------------------------
; Concrete Bridge (optional, Epic 3) - shared-memory slab geometry.
; /dev/shm/concrete.data is 64 blocks x 64 B; Block 0 is reserved by Concrete
; for engine metadata (OFFSET_DIRTY at +8), so only blocks 1..63 are usable.
; -----------------------------------------------------------------------------
%define CONCRETE_SHM_SIZE     4096
%define CONCRETE_BLOCK_SIZE   64
%define CONCRETE_MAX_BLOCK    63
%define CONCRETE_DIRTY_OFF    8
%define DEFAULT_CONCRETE_PORT 9090

; -----------------------------------------------------------------------------
; Concrete Grid control plane (Epic 5): blocks 48..63 hold 64 B node slots.
; Application blocks stay 1..47 so HTTP egress and the ingress scanner can
; never touch Grid telemetry.
; -----------------------------------------------------------------------------
%define GRID_SLOT_BASE         48
%define GRID_SLOT_MAX          63
%define GRID_APP_MAX_BLOCK     47
%define GRID_MAX_NODE          15

; 64-byte Grid node slot layout (natural x86_64 atomic boundaries).
%define GRID_MAGIC_OFF         0
%define GRID_NODE_ID_OFF       4
%define GRID_STATE_FLAGS_OFF   5
%define GRID_HTTP_PORT_OFF     6
%define GRID_IPV4_OFF          8
%define GRID_GOSSIP_PORT_OFF   12
%define GRID_TOPIC_COUNT_OFF   14
%define GRID_EPOCH_OFF         16
%define GRID_TOTAL_CLAIM_OFF   24
%define GRID_MAX_LAG_OFF       32
%define GRID_MAX_UTIL_OFF      40
%define GRID_WORKER_COUNT_OFF  42
%define GRID_RESERVED_OFF      44
%define GRID_RESERVED_SIZE     20

%define GRID_MAGIC             0x3247524C  ; "LRG2" little-endian
%define GRID_FLAG_ONLINE       1
%define GRID_FLAG_DRAINING     2
%define GRID_FLAG_PRESSURE     4
%define GRID_FLAG_LEADER       8

%define GRID_DEFAULT_MS        50
%define GRID_STALE_MS_DEFAULT  5000
%define GRID_PRESSURE_PERMILLE 900
%define GRID_RELEASE_PERMILLE  800
%define IPV4_LOOPBACK_BE       0x0100007F  ; 127.0.0.1 in network order

; Slot v2 layout (Story 2.1): 73-byte preamble before the fixed-width Key.
; [Status:1][Seq:8][HasTrace:1][Traceparent:55][PayloadLen:4][CRC32C:4][Key][Payload]
%define SLOT_STATUS_OFF      0
%define SLOT_SEQ_OFF         1
%define SLOT_HAS_TRACE_OFF   9
%define SLOT_TRACEPARENT_OFF 10
%define SLOT_PAYLOAD_LEN_OFF 65
%define SLOT_CRC32C_OFF      69
%define SLOT_PREAMBLE_SIZE   73
%define TRACEPARENT_SIZE     55

; Distributed Grid constants (heartbeat, Raft-Lite, /meta geometry)
%include "cluster.inc"

; =============================================================================
; MACRO: TRACE
; Zero-side-effect logging tool for debugging.
; Preserves all volatile registers modified by syscalls.
; Note: NASM syntax requires no leading spaces before %macro.
; =============================================================================
%macro TRACE 1
    section .data
        %%msg db "[TRACE] ", %1, 10, 0
        %%len equ $ - %%msg
    section .text
        push rax
        push rdi
        push rsi
        push rdx
        push rcx
        push r11
        mov rax, SYS_WRITE  ; syscall: sys_write
        mov rdi, 1          ; file descriptor: STDOUT
        lea rsi, [%%msg]
        mov rdx, %%len
        syscall
        pop r11
        pop rcx
        pop rdx
        pop rsi
        pop rdi
        pop rax
%endmacro

; -----------------------------------------------------------------------------
; Zero-cost System V AMD64 ABI syscall macros (DO_SYS_WRITE, SYSCALL, ...).
; Included here so every module that pulls in config.inc gets them transitively.
; -----------------------------------------------------------------------------
%include "syscalls.inc"