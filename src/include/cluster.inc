; ==============================================================================
; FILE: cluster.inc
; MODULE: Distributed Grid Constants
; SUBSYSTEM: include
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Single source of truth for the v1.5.0 control plane: heartbeat layout,
;   Raft-Lite states, partition geometry and /meta fixed-buffer limits.
;
; NOTES:
;   A heartbeat is exactly 16 bytes and maps 1:1 into cluster.idx at the
;   O(1) offset NodeID * 16:
;     [NodeID u32][Epoch u32][Flags u32][Partitions u32]
; ==============================================================================

%define CLUSTER_MAP_SIZE        4096
%define HEARTBEAT_SIZE          16
%define MAX_NODES               256

; 16-byte heartbeat field offsets
%define HB_NODE_ID              0
%define HB_EPOCH                4
%define HB_FLAGS                8
%define HB_PARTITIONS           12

; Flags (bitfield at HB_FLAGS)
%define FLAG_ALIVE              1
%define FLAG_LEADER             2
%define FLAG_AUTHORITATIVE      4

; Raft-Lite FSM states
%define RAFT_FOLLOWER           0
%define RAFT_CANDIDATE          1
%define RAFT_LEADER             2

; Timing policy (milliseconds, CLOCK_MONOTONIC)
%define HEARTBEAT_INTERVAL_MS   100
%define ELECTION_TIMEOUT_MS     500
%define FAILOVER_TIMEOUT_MS     1000

; Cluster defaults / hard limits
%define DEFAULT_NODE_ID         1
%define DEFAULT_GOSSIP_PORT     8081
%define DEFAULT_PARTITION_COUNT 3
%define MAX_PARTITIONS          32
%define MAX_PEERS               16
%define PEER_ADDR_SIZE          16

; Bootstrap retry / epoll drain bounds
%define GOSSIP_DRAIN_MAX        8
%define DATA_PLANE_PORT         8080
%define DATA_PLANE_PORT_BE      0x901F   ; htons(8080)
%define DATA_PLANE_PORT_STR_L   4        ; ASCII "8080"

; Zero-allocation HTTP buffers
%define META_BODY_SIZE          8192
%define HTTP_TX_SIZE            16384
%define REDIRECT_MAX_URI        3500
%define REDIRECT_TX_SIZE        4096

; Graceful shutdown (signal_shutdown.asm)
%define SYS_RT_SIGPROCMASK      14
%define SYS_SIGNALFD4           289
%define SYS_EXIT_GROUP          231
%define SIG_BLOCK               0
%define SIG_SHUTDOWN_MASK       0x4002   ; SIGINT (bit 1) | SIGTERM (bit 14)
%define SFD_NONBLOCK            0x800
%define SFD_CLOEXEC             0x80000
%define MS_SYNC                 4
%define SIGNALFD_SIGINFO_SIZE   128
%define SHUTDOWN_DRAIN_MS       2000
%define SHUTDOWN_POLL_MS        10

; Zero-libc DNS discovery (dns_resolve.asm / dns_wire.asm)
%define DNS_HEADER_SIZE         12
%define DNS_TYPE_A              1
%define DNS_FLAG_RD             0x0100
%define DNS_RR_FIXED            10      ; TYPE(2) CLASS(2) TTL(4) RDLENGTH(2)
%define DNS_QUERY_MAX           260     ; 12 header + 255 name + 4 tail
%define DNS_NAME_LABEL_MAX      63
%define DNS_PORT_DEFAULT        53
%define DNS_TIMEOUT_SEC         2
%define DNS_RETRIES             2
%define DNS_BUF_SIZE            512
%define SO_RCVTIMEO             20
%define O_RDONLY                0
%define SYS_CONNECT             42
%define SYS_GETSOCKNAME         51
%define SYS_NANOSLEEP           35
%define DNS_RETRY_DELAY_NS      250000000
%define RESOLV_CONF_MAX         1024

; Dynamic peer reconciliation (peer_reconcile.asm)
%define PEER_RECONCILE_MS       5000

; Linux CLOCK_MONOTONIC
%define CLOCK_MONOTONIC         1
