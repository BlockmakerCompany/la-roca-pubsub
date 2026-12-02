; ==============================================================================
; FILE: raft_fsm.asm
; MODULE: Raft-Lite Topology Finite State Machine
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Deterministic leader election, dead-node detection and authoritative
;   replication scheduling. Runs once per epoll cycle using the reactor's
;   single CLOCK_MONOTONIC sample, never on the message hot path.
;
; INPUT REGISTERS / STACK:
;   None.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: Current Raft-Lite state (RAFT_FOLLOWER|CANDIDATE|LEADER).
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: 16-byte aligned before calls.
;
; DEPENDENCIES / EXTERNS:
;   topology_rebalance, topology_redistribute, gossip_tx_heartbeat,
;   gossip_tx_topology.
; ==============================================================================
%include "config.inc"

extern topology_rebalance
extern topology_redistribute
extern gossip_tx_heartbeat
extern gossip_tx_topology

extern cluster_idx_ptr
extern node_id
extern self_partitions
extern node_last_seen
extern mono_now_ms
extern raft_state
extern leader_id
extern leader_last_seen_ms
extern last_heartbeat_tx_ms
extern topology_dirty

section .text
    global raft_fsm

; -----------------------------------------------------------------------------
; raft_fsm: One deterministic policy tick.
; -----------------------------------------------------------------------------
raft_fsm:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov r12, qword [mono_now_ms]

    ; Self liveness is always fresh: we are executing.
    mov r13, qword [node_id]
    lea rdx, [node_last_seen]
    mov qword [rdx + r13 * 8], r12
    mov rax, r13
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    or dword [rax + HB_FLAGS], FLAG_ALIVE
    mov edx, dword [self_partitions]
    mov dword [rax + HB_PARTITIONS], edx

    cmp byte [raft_state], RAFT_LEADER
    je .leader_duty

    ; --- Follower / Candidate: election timeout ---
    mov rax, r12
    sub rax, qword [leader_last_seen_ms]
    cmp rax, ELECTION_TIMEOUT_MS
    jb .heartbeat_tx

    mov byte [raft_state], RAFT_CANDIDATE
    mov r13d, 0xFFFFFFFF        ; highest recent alive NodeID
    xor r14d, r14d
.scan_peers:
    mov rax, r14
    shl rax, 3
    mov rdx, qword [node_last_seen + rax]
    test rdx, rdx
    jz .scan_next
    mov rcx, r12
    sub rcx, rdx
    cmp rcx, ELECTION_TIMEOUT_MS
    ja .scan_next
    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    test dword [rax + HB_FLAGS], FLAG_ALIVE
    jz .scan_next
    cmp r14d, r13d
    cmova r13d, r14d
.scan_next:
    inc r14
    cmp r14, MAX_NODES
    jb .scan_peers

    mov eax, dword [node_id]
    cmp r13d, eax
    je .become_leader
    cmp r13d, 0xFFFFFFFF
    je .become_leader
    mov byte [raft_state], RAFT_FOLLOWER
    jmp .heartbeat_tx

.become_leader:
    mov byte [raft_state], RAFT_LEADER
    mov eax, dword [node_id]
    mov dword [leader_id], eax
    mov qword [leader_last_seen_ms], r12
    mov byte [topology_dirty], 1
    call topology_rebalance
    jmp .heartbeat_tx

    ; --- Leader duty: mark dead peers and reassign partitions ---
.leader_duty:
    ; Deterministic supremacy: if a higher NodeID is alive and recent, the
    ; current leader yields. This makes "highest ID wins" hold even when a
    ; high-ID node joins after a lower-ID node already elected itself.
    xor r14d, r14d
.higher_scan:
    cmp r14d, dword [node_id]
    jbe .higher_next
    mov rax, r14
    shl rax, 3
    mov rdx, qword [node_last_seen + rax]
    test rdx, rdx
    jz .higher_next
    mov rcx, r12
    sub rcx, rdx
    cmp rcx, ELECTION_TIMEOUT_MS
    ja .higher_next
    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    test dword [rax + HB_FLAGS], FLAG_ALIVE
    jz .higher_next
    mov byte [raft_state], RAFT_FOLLOWER
    mov qword [leader_last_seen_ms], r12
    jmp .heartbeat_tx
.higher_next:
    inc r14
    cmp r14, MAX_NODES
    jb .higher_scan

    mov eax, dword [node_id]
    mov dword [leader_id], eax
    mov qword [leader_last_seen_ms], r12

    xor r14d, r14d
.dead_scan:
    cmp r14d, dword [node_id]
    je .dead_next
    mov rax, r14
    shl rax, 3
    mov rdx, qword [node_last_seen + rax]
    test rdx, rdx
    jz .dead_next
    mov rcx, r12
    sub rcx, rdx
    cmp rcx, FAILOVER_TIMEOUT_MS
    jbe .dead_next

    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    test dword [rax + HB_FLAGS], FLAG_ALIVE
    jz .dead_next
    and dword [rax + HB_FLAGS], ~FLAG_ALIVE
    mov byte [topology_dirty], 1
    mov edi, r14d
    call topology_redistribute
.dead_next:
    inc r14
    cmp r14, MAX_NODES
    jb .dead_scan

    call topology_rebalance
    cmp byte [topology_dirty], 0
    je .heartbeat_tx
    call gossip_tx_topology
    mov byte [topology_dirty], 0

.heartbeat_tx:
    mov rax, r12
    sub rax, qword [last_heartbeat_tx_ms]
    cmp rax, HEARTBEAT_INTERVAL_MS
    jb .done
    call gossip_tx_heartbeat

.done:
    movzx eax, byte [raft_state]
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
