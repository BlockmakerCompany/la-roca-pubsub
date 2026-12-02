; ==============================================================================
; FILE: topology.asm
; MODULE: Deterministic Partition Map
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Leader-only rebalancer. Assigns partition P to the P-th ALIVE NodeID in
;   ascending order, producing a deterministic, non-overlapping map in O(32*256)
;   bounded work and O(1) reads for /meta.
;
; INPUT: none. OUTPUT: RAX = number of slots whose mask changed.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; ==============================================================================
%include "config.inc"

extern cluster_idx_ptr
extern node_id
extern partition_count
extern self_partitions
extern topology_dirty

section .bss
    topology_masks  resd MAX_NODES
    topology_order  resd MAX_NODES

section .text
    global topology_rebalance

topology_rebalance:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    call all_partition_mask
    mov r12d, eax               ; all_mask (kept for parity/debug)

    ; Build the ascending ALIVE order; count lives in R13.
    xor r13d, r13d
    xor r14d, r14d
.build_order:
    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    test dword [rax + HB_FLAGS], FLAG_ALIVE
    jz .order_next
    mov dword [topology_order + r13 * 4], r14d
    inc r13d
.order_next:
    inc r14
    cmp r14, MAX_NODES
    jb .build_order
    test r13d, r13d
    jz .done

    ; Desired mask table starts empty every tick.
    lea rdi, [topology_masks]
    xor eax, eax
    mov ecx, MAX_NODES
    cld
    rep stosd

    ; partition P -> order[P % alive_count]
    xor r14d, r14d
.assign:
    cmp r14, qword [partition_count]
    jae .apply
    mov eax, r14d
    xor edx, edx
    div r13d
    mov eax, dword [topology_order + rdx * 4]
    mov ecx, r14d
    mov edx, 1
    shl edx, cl
    or dword [topology_masks + rax * 4], edx
    inc r14
    jmp .assign

    ; Commit only changed slots, preserving the authoritative-sync budget.
.apply:
    xor r14d, r14d
    xor ebx, ebx
.apply_loop:
    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    mov edx, dword [topology_masks + r14 * 4]
    cmp dword [rax + HB_PARTITIONS], edx
    je .apply_next
    mov dword [rax + HB_PARTITIONS], edx
    mov byte [topology_dirty], 1
    inc ebx
.apply_next:
    cmp r14d, dword [node_id]
    jne .not_self
    mov dword [self_partitions], edx
.not_self:
    inc r14
    cmp r14, MAX_NODES
    jb .apply_loop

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

; all_partition_mask: (1 << partition_count) - 1 in EAX.
all_partition_mask:
    mov rcx, qword [partition_count]
    cmp rcx, MAX_PARTITIONS
    je .full
    mov eax, 1
    shl eax, cl
    dec eax
    ret
.full:
    mov eax, 0xFFFFFFFF
    ret
