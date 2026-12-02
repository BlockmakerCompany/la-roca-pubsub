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
    global MAX_TOPICS
    global boot_time
    global avx2_supported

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

    ; Default Geometry & Engine Limits
    rt_msg_size         dq 256
    rt_max_messages     dq 262143
    rt_key_size         dq 16
    MAX_TOPICS          dq 8
    boot_time           dq 0
    avx2_supported      db 0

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
