; ==============================================================================
; FILE: concrete_grid_route.asm
; MODULE: Grid-Aware Redirect Owner Selection
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Chooses the 307 redirect target among foreign partition owners. With the
;   Grid active, DRAINING peers are excluded, pressure is de-prioritized and
;   the healthy ONLINE peer with the lowest utilization wins. Without the
;   Grid, behavior is exactly find_foreign_owner.
;
; INPUTS: None (reads cluster.idx, self state and the Grid slab).
; OUTPUTS & FLAGS:
;   - RAX = selected node id, or -1 when no foreign owner is routable.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES: 16-byte aligned RSP before CALL.
; ==============================================================================
%include "config.inc"

extern concrete_grid_enabled
extern cluster_idx_ptr
extern node_id
extern self_partitions
extern find_foreign_owner
extern concrete_read_block

%define BEST_UNKNOWN 5000         ; No Grid data: routable but last resort
%define PRESSURE_PENALTY 1000
%define NO_SCORE 0xFFFFFFFF

section .text
    global concrete_grid_select_owner

; -----------------------------------------------------------------------------
; concrete_grid_select_owner: lowest-util healthy foreign owner.
; -----------------------------------------------------------------------------
concrete_grid_select_owner:
    cmp byte [rel concrete_grid_enabled], 0
    jne .grid_scan
    jmp find_foreign_owner     ; Zero behavioral change without the Grid

.grid_scan:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 72                ; 64 B block buffer + best node

    mov qword [rsp + 64], -1
    mov rbx, [rel cluster_idx_ptr]
    mov r13d, dword [rel self_partitions]
    not r13d
    mov r14, [rel node_id]
    xor r12d, r12d
    mov r15d, NO_SCORE

.loop:
    cmp r12, MAX_NODES - 1
    ja .done
    cmp r12, r14
    je .next
    mov rax, r12
    shl rax, 4
    lea rcx, [rbx + rax]
    test dword [rcx + HB_FLAGS], FLAG_ALIVE
    jz .next
    mov eax, dword [rcx + HB_PARTITIONS]
    test eax, r13d
    jz .next                   ; owns nothing foreign

    cmp r12, GRID_MAX_NODE
    ja .unknown
    lea rdi, [rsp]
    lea rsi, [r12 + GRID_SLOT_BASE]
    call concrete_read_block
    test rax, rax
    jz .unknown
    cmp dword [rsp + GRID_MAGIC_OFF], GRID_MAGIC
    jne .unknown
    movzx eax, byte [rsp + GRID_STATE_FLAGS_OFF]
    test eax, GRID_FLAG_DRAINING
    jnz .next                  ; draining peers are immediately excluded
    test eax, GRID_FLAG_ONLINE
    jz .next
    movzx edx, word [rsp + GRID_MAX_UTIL_OFF]
    test eax, GRID_FLAG_PRESSURE
    jz .scored
    add edx, PRESSURE_PENALTY
    jmp .scored
.unknown:
    mov edx, BEST_UNKNOWN
.scored:
    cmp edx, r15d
    jae .next
    mov r15d, edx
    mov [rsp + 64], r12
.next:
    inc r12
    jmp .loop

.done:
    mov rax, [rsp + 64]
    add rsp, 72
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
