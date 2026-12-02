; ==============================================================================
; FILE: gossip_tx.asm
; MODULE: Heartbeat & Authoritative Topology Transmitter
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Emits the local 16-byte heartbeat and, when the leader's topology changes,
;   authoritative per-node packets that force followers to overwrite their
;   cluster.idx slots in O(1).
;
; INPUT REGISTERS / STACK:
;   None.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: Datagrams attempted (heartbeat) or nodes broadcast (topology).
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: 16-byte aligned before syscalls.
;
; DEPENDENCIES / EXTERNS:
;   gossip_fd, peer_addrs, peer_count, cluster_idx_ptr.
; ==============================================================================
%include "config.inc"

extern gossip_fd
extern peer_addrs
extern peer_count
extern cluster_idx_ptr
extern node_id
extern self_partitions
extern heartbeat_epoch
extern raft_state
extern node_last_seen
extern last_heartbeat_tx_ms
extern mono_now_ms

section .bss
    gossip_tx_buf resb 16

section .text
    global gossip_tx_heartbeat
    global gossip_tx_topology

; -----------------------------------------------------------------------------
; gossip_tx_heartbeat: Unicasts the local slot to every configured peer.
; -----------------------------------------------------------------------------
gossip_tx_heartbeat:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov dword [gossip_tx_buf + HB_NODE_ID], 0
    mov eax, dword [node_id]
    mov dword [gossip_tx_buf + HB_NODE_ID], eax

    inc dword [heartbeat_epoch]
    mov eax, dword [heartbeat_epoch]
    mov dword [gossip_tx_buf + HB_EPOCH], eax

    mov eax, FLAG_ALIVE
    cmp byte [raft_state], RAFT_LEADER
    jne .flags_ready
    or eax, FLAG_LEADER
.flags_ready:
    mov dword [gossip_tx_buf + HB_FLAGS], eax

    mov eax, dword [self_partitions]
    mov dword [gossip_tx_buf + HB_PARTITIONS], eax

    xor r12, r12
    mov r13, qword [peer_count]
.send_loop:
    cmp r12, r13
    jae .sent
    mov rax, SYS_SENDTO
    mov rdi, [gossip_fd]
    lea rsi, [gossip_tx_buf]
    mov rdx, HEARTBEAT_SIZE
    xor r10, r10
    mov r8, r12
    shl r8, 4
    lea r9, [peer_addrs + r8]
    mov r8, r9
    mov r9, PEER_ADDR_SIZE
    syscall
    inc r12
    jmp .send_loop

.sent:
    mov rax, qword [mono_now_ms]
    mov qword [last_heartbeat_tx_ms], rax
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; gossip_tx_topology: Leader-only authoritative sync for every known slot.
; -----------------------------------------------------------------------------
gossip_tx_topology:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    cmp byte [raft_state], RAFT_LEADER
    jne .topo_done

    xor r12, r12                ; node index
.topo_node:
    mov rax, r12
    shl rax, 3
    cmp qword [node_last_seen + rax], 0
    jne .copy_slot
    cmp r12, qword [node_id]
    jne .topo_next
.copy_slot:
    mov rax, r12
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    movdqu xmm0, [rax]
    movdqu [gossip_tx_buf], xmm0
    ; Strip the LEADER flag: followers must learn authority from the live
    ; beacon of the current leader, never from a rebroadcast (possibly dead)
    ; slot, or a dead leader would be resurrected on every follower.
    mov eax, dword [gossip_tx_buf + HB_FLAGS]
    and eax, ~FLAG_LEADER
    or eax, FLAG_AUTHORITATIVE
    mov dword [gossip_tx_buf + HB_FLAGS], eax

    xor r13, r13
    mov r14, qword [peer_count]
.topo_peer:
    cmp r13, r14
    jae .topo_next
    mov rax, SYS_SENDTO
    mov rdi, [gossip_fd]
    lea rsi, [gossip_tx_buf]
    mov rdx, HEARTBEAT_SIZE
    xor r10, r10
    mov r8, r13
    shl r8, 4
    lea r8, [peer_addrs + r8]
    mov r9, PEER_ADDR_SIZE
    syscall
    inc r13
    jmp .topo_peer

.topo_next:
    inc r12
    cmp r12, MAX_NODES
    jb .topo_node

.topo_done:
    mov rax, r12
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
