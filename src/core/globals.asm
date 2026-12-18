; ==============================================================================
; FILE: globals.asm
; MODULE: Engine State
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Single source of truth for mutable engine state: topic geometry, reactor
;   descriptors and the v1.5.0 Distributed Grid control-plane registers.
;
; INPUT REGISTERS / STACK:
;   None (data/bss definition module).
;
; OUTPUT REGISTERS & FLAGS:
;   None (exports symbols and log_event).
;
; CLOBBERS (Caller-Saved Destroyed):
;   log_event clobbers RAX, RCX, R11 and its syscall argument registers.
;
; PRESERVED (Callee-Saved Maintained):
;   None modified by log_event.
;
; STACK REQUIREMENTS:
;   log_event performs a raw syscall with no stack frame.
;
; DEPENDENCIES / EXTERNS:
;   cluster.inc: heartbeat and timing constants.
; ==============================================================================
%include "config.inc"

section .data
    global rt_msg_size
    global rt_max_messages
    global rt_key_size
    global boot_time
    global avx2_supported
    global sse42_supported

    global node_id
    global gossip_port
    global partition_count
    global self_partitions
    global heartbeat_epoch
    global raft_state
    global leader_id
    global leader_last_seen_ms
    global last_heartbeat_tx_ms
    global mono_now_ms
    global topology_dirty
    global peer_count
    global redirect_ip_len
    global redirect_port_len
    global default_redirect_ip
    global default_redirect_port
    global worker_id
    global worker_count
    global cpu_core
    global retention_grow
    global max_topic_bytes
    global concrete_grid_enabled
    global concrete_app_max_block
    global concrete_grid_ms
    global grid_stale_ms
    global concrete_grid_last_ms
    global concrete_grid_epoch
    global concrete_grid_pressure
    global concrete_self_ipv4

    ; Default Geometry & Engine Limits
    rt_msg_size         dq 256
    rt_max_messages     dq 262143
    rt_key_size         dq 16
    boot_time           dq 0
    avx2_supported      db 0
    sse42_supported     db 0

    ; io_uring global state (Asynchronous DMA)
    global worker_uring_sq_ptr
    global worker_uring_sq_tail
    global worker_uring_fd
    worker_uring_sq_ptr     dq 0
    worker_uring_sq_tail    dq 0
    worker_uring_fd         dq 0

    ; --- v1.5.0 Control Plane Defaults ---
    node_id                 dq DEFAULT_NODE_ID
    gossip_port             dq DEFAULT_GOSSIP_PORT
    partition_count         dq DEFAULT_PARTITION_COUNT
    self_partitions         dd 1
    heartbeat_epoch         dd 0
    raft_state              db RAFT_FOLLOWER
    leader_id               dd DEFAULT_NODE_ID
    leader_last_seen_ms     dq 0
    last_heartbeat_tx_ms    dq 0
    mono_now_ms             dq 0
    topology_dirty          db 0
    peer_count              dq 0
    redirect_ip_len         dq 0
    redirect_port_len       dq 0

    default_redirect_ip     db "127.0.0.1", 0
    default_redirect_port   db "8082", 0

    ; --- Multi-worker scaling (Story 4.2) ---
    worker_id               dq 0     ; ROCK_WORKER_ID: 0 owns the control plane
    worker_count            dq 1     ; ROCK_WORKERS
    cpu_core                dq -1    ; ROCK_CPU_CORE: -1 = no pinning

    ; --- Dynamic growth (Story 4.3) ---
    retention_grow          dq 0     ; ROCK_RETENTION_MODE=grow
    max_topic_bytes         dq 1073741824  ; ROCK_MAX_TOPIC_BYTES (1 GiB)

    ; --- Concrete Grid control plane (Epic 5) ---
    concrete_grid_enabled   db 0     ; ROCK_CONCRETE_GRID=1
    concrete_app_max_block  db CONCRETE_MAX_BLOCK ; clamped to 47 in Grid mode
    concrete_grid_ms        dq GRID_DEFAULT_MS    ; ROCK_CONCRETE_GRID_MS
    grid_stale_ms           dq GRID_STALE_MS_DEFAULT ; ROCK_GRID_STALE_MS
    concrete_grid_last_ms   dq 0     ; last telemetry publication tick
    concrete_grid_epoch     dq 0     ; monotonic heartbeat epoch
    concrete_grid_pressure  db 0     ; latched PRESSURE (hysteresis 900/800)
    concrete_self_ipv4      dd IPV4_LOOPBACK_BE ; ROCK_REDIRECT_IP parsed

section .bss
    global server_fd
    global epoll_fd
    global gossip_fd
    global signal_fd
    global engine_ready_flag
    global cluster_idx_ptr
    global http_buffer
    global epoll_events
    global ep_event
    global peer_addrs
    global node_last_seen
    global redirect_ip
    global redirect_port
    global req_traceparent_ptr
    global concrete_enabled
    global concrete_shm_base
    global concrete_port
    global concrete_wake_fd
    global concrete_wake_addr
    global concrete_shadow_slab
    global concrete_timer_fd
    global concrete_ingress_mmap
    global req_concrete_block

    server_fd           resq 1
    epoll_fd            resq 1
    gossip_fd           resq 1
    signal_fd           resq 1
    cluster_idx_ptr     resq 1
    engine_ready_flag   resb 1

    http_buffer         resb 4096
    epoll_events        resb 1024 * 16
    ep_event            resb 16
    peer_addrs          resb MAX_PEERS * PEER_ADDR_SIZE
    node_last_seen      resq MAX_NODES
    redirect_ip         resb 64
    redirect_port       resb 16
    req_traceparent_ptr resq 1      ; W3C traceparent captured per request (Story 2.2)
    concrete_enabled    resb 1      ; 1 = Concrete bridge opted in (Epic 3)
    concrete_shm_base   resq 1      ; /dev/shm/concrete.data mapping (4096 B)
    concrete_port       resq 1      ; Concrete base port (wake-up uses PORT + 1)
    concrete_wake_fd    resq 1      ; UDP wake-up socket (127.0.0.1:PORT+1)
    concrete_wake_addr  resb 16     ; struct sockaddr_in for the wake-up datagram
    concrete_shadow_slab resb CONCRETE_SHM_SIZE  ; anti-echo mirror of the slab
    concrete_timer_fd   resq 1      ; ingress scan timerfd (-1 when not armed)
    concrete_ingress_mmap resq 1    ; target topic mmap for streamed state diffs
    req_concrete_block  resq 1      ; X-Concrete-Block: 0 none, 1..63 valid, -1 bad
    global grid_peer_watch
    grid_peer_watch     resb (GRID_MAX_NODE + 1) * 16 ; [epoch, last_change_ms] per node

section .text
    global log_event

; -----------------------------------------------------------------------------
; log_event: Fast STDOUT logging utility.
; Input: RSI = Pointer to message buffer, RDX = Message length
; -----------------------------------------------------------------------------
log_event:
    mov rax, SYS_WRITE
    mov rdi, 1
    syscall
    ret
