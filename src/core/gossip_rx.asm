; ==============================================================================
; FILE: gossip_rx.asm
; MODULE: O(1) Heartbeat Receiver
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Drains a bounded number of 16-byte UDP heartbeats and writes each one
;   directly into cluster.idx at the NodeID * 16 offset. Bounding the drain
;   prevents a UDP flood from starving the TCP data plane.
;
; INPUT REGISTERS / STACK:
;   None (event loop calls it after an EPOLLIN on the gossip fd).
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: Number of datagrams processed.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: No external calls.
;
; DEPENDENCIES / EXTERNS:
;   gossip_fd, cluster_idx_ptr, node_last_seen, mono_now_ms.
; ==============================================================================
%include "config.inc"

extern gossip_fd
extern cluster_idx_ptr
extern node_last_seen
extern mono_now_ms
extern node_id
extern leader_id
extern leader_last_seen_ms
extern raft_state
extern self_partitions
extern node_addrs

section .bss
    gossip_rx_buf resb 32
    gossip_src_sa resb 16            ; recvfrom source sockaddr_in
    gossip_src_len resd 1

section .text
    global gossip_rx

; -----------------------------------------------------------------------------
; gossip_rx: Reads at most GOSSIP_DRAIN_MAX datagrams per epoll notification.
; -----------------------------------------------------------------------------
gossip_rx:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, qword [mono_now_ms]
    xor r13, r13

.drain_loop:
    cmp r13, GOSSIP_DRAIN_MAX
    jae .done

    mov rax, SYS_RECVFROM
    mov rdi, [gossip_fd]
    lea rsi, [gossip_rx_buf]
    mov rdx, HEARTBEAT_SIZE
    xor r10, r10
    lea r8, [gossip_src_sa]
    lea r9, [gossip_src_len]
    mov dword [gossip_src_len], 16
    syscall

    cmp rax, HEARTBEAT_SIZE
    jne .done                   ; EAGAIN, short frame or fatal error

    mov eax, dword [gossip_rx_buf + HB_NODE_ID]
    cmp eax, MAX_NODES - 1
    ja .next                    ; illegal NodeID: drop

    ; O(1) 16-byte register-to-memory commit
    mov rcx, rax
    shl rcx, 4
    add rcx, qword [cluster_idx_ptr]
    movdqu xmm0, [gossip_rx_buf]
    movdqu [rcx], xmm0

    ; Story 1.9: capture the sender's IP into node_addrs[id] (data-plane port).
    ; Registry row: AF_INET + htons(8080) + IPv4 + zero padding.
    ; Authoritative topology frames carry a foreign slot id, so their source
    ; address would poison the registry: only plain beacons capture.
    lea rcx, [node_addrs]
    test dword [gossip_rx_buf + HB_FLAGS], FLAG_AUTHORITATIVE
    jnz .addr_skip
    shl eax, 4
    mov r10d, dword [gossip_src_sa + 4]
    mov word [rcx + rax], AF_INET
    mov word [rcx + rax + 2], DATA_PLANE_PORT_BE
    mov dword [rcx + rax + 4], r10d
    mov qword [rcx + rax + 8], 0
    shr eax, 4
.addr_skip:

    ; Refresh the local liveness clock for this node
    lea rdx, [node_last_seen]
    mov qword [rdx + rax * 8], r12

    ; An authoritative packet addressed to this node updates its local claim,
    ; otherwise the next FSM tick would overwrite the leader's assignment.
    cmp eax, dword [node_id]
    jne .not_self_slot
    mov edx, dword [gossip_rx_buf + HB_PARTITIONS]
    mov dword [self_partitions], edx
.not_self_slot:

    ; Leader heartbeat: reset election timer and follow the highest authority
    mov edx, dword [gossip_rx_buf + HB_FLAGS]
    test edx, FLAG_LEADER
    jz .next
    cmp eax, dword [node_id]
    je .next
    mov dword [leader_id], eax
    mov qword [leader_last_seen_ms], r12
    cmp byte [raft_state], RAFT_LEADER
    je .next
    mov byte [raft_state], RAFT_FOLLOWER

.next:
    inc r13
    jmp .drain_loop

.done:
    mov rax, r13
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
