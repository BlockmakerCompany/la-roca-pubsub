; ==============================================================================
; FILE: topology_redistribute.asm
; MODULE: Dead Node Partition Evacuation
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Immediately moves a just-dead node's partition bits to the next ALIVE node
;   in round-robin order. The periodic deterministic rebalancer then converges
;   the whole map, so this is a fast failover hint, not a second policy.
;
; INPUT: EDI = dead NodeID. OUTPUT: RAX = bits evacuated.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; ==============================================================================
%include "config.inc"

extern cluster_idx_ptr
extern node_id
extern self_partitions
extern topology_dirty

section .text
    global topology_redistribute

topology_redistribute:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov r12, rdi
    shl r12, 4
    add r12, qword [cluster_idx_ptr]
    mov r13d, dword [r12 + HB_PARTITIONS]
    mov dword [r12 + HB_PARTITIONS], 0
    test r13d, r13d
    jz .none

    lea r14d, [edi + 1]
    and r14d, MAX_NODES - 1
    xor ebx, ebx

.bit_loop:
    test r13d, r13d
    jz .done
    bsf ecx, r13d
    btr r13d, ecx

    mov edi, r14d
    call next_alive_node
    cmp eax, 0xFFFFFFFF
    jne .owner_ready
    mov eax, dword [node_id]
.owner_ready:
    mov edx, 1
    shl edx, cl
    mov r8, rax
    shl r8, 4
    add r8, qword [cluster_idx_ptr]
    or dword [r8 + HB_PARTITIONS], edx
    cmp eax, dword [node_id]
    jne .skip_self
    or dword [self_partitions], edx
.skip_self:
    lea r14d, [eax + 1]
    and r14d, MAX_NODES - 1
    inc ebx
    mov byte [topology_dirty], 1
    jmp .bit_loop

.none:
    xor ebx, ebx

.done:
    mov eax, ebx
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; next_alive_node: next ALIVE NodeID at/after EDI (wrapping), or 0xFFFFFFFF.
next_alive_node:
    mov eax, edi
    xor r9d, r9d
.scan:
    mov r8, rax
    shl r8, 4
    add r8, qword [cluster_idx_ptr]
    test dword [r8 + HB_FLAGS], FLAG_ALIVE
    jnz .found
    inc eax
    and eax, MAX_NODES - 1
    inc r9d
    cmp r9d, MAX_NODES
    jb .scan
    mov eax, 0xFFFFFFFF
.found:
    ret
