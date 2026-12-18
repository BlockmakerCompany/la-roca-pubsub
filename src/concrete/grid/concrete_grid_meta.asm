; ==============================================================================
; FILE: concrete_grid_meta.asm
; MODULE: SHM-Enriched /meta Fields
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Appends ,"state":"...","lag":N,"util":N to one /meta node object by reading
;   the node's stabilized 64-byte "LRG2" block. Emits nothing when the Grid is
;   disabled or the block is not initialized, keeping v1.5.0 JSON intact.
;
; INPUTS:
;   - RDI = JSON output cursor, ESI = node id.
; OUTPUTS & FLAGS:
;   - RAX = advanced JSON cursor.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES: 16-byte aligned RSP before CALL.
; ==============================================================================
%include "config.inc"

extern concrete_grid_enabled
extern concrete_read_block
extern u32_itoa

section .data
    meta_state_pre  db ',"state":"'
    meta_state_pre_l equ $ - meta_state_pre
    meta_online     db 'online"'
    meta_draining   db 'draining"'
    meta_pressure   db 'pressure"'
    meta_lag_pre    db ',"lag":'
    meta_lag_pre_l  equ $ - meta_lag_pre
    meta_util_pre   db ',"util":'
    meta_util_pre_l equ $ - meta_util_pre

section .text
    global concrete_grid_meta_fields

; -----------------------------------------------------------------------------
; concrete_grid_meta_fields: cursor-in, cursor-out JSON fragment.
; -----------------------------------------------------------------------------
concrete_grid_meta_fields:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    sub rsp, 64                ; stabilized block snapshot

    mov rbx, rdi               ; cursor
    mov r12d, esi              ; node id

    cmp byte [rel concrete_grid_enabled], 0
    je .empty
    cmp r12d, GRID_MAX_NODE
    ja .empty
    lea rdi, [rsp]
    lea rsi, [r12 + GRID_SLOT_BASE]
    call concrete_read_block
    test rax, rax
    jz .empty
    cmp dword [rsp + GRID_MAGIC_OFF], GRID_MAGIC
    jne .empty

    mov rdi, rbx               ; concrete_read_block clobbered the cursor
    cld
    lea rsi, [meta_state_pre]
    mov rcx, meta_state_pre_l
    rep movsb
    movzx eax, byte [rsp + GRID_STATE_FLAGS_OFF]
    test eax, GRID_FLAG_DRAINING
    jz .not_draining
    lea rsi, [meta_draining]
    mov rcx, 9
    jmp .state_copy
.not_draining:
    test eax, GRID_FLAG_PRESSURE
    jz .is_online
    lea rsi, [meta_pressure]
    mov rcx, 9
    jmp .state_copy
.is_online:
    lea rsi, [meta_online]
    mov rcx, 7
.state_copy:
    rep movsb

    lea rsi, [meta_lag_pre]
    mov rcx, meta_lag_pre_l
    rep movsb
    mov eax, dword [rsp + GRID_MAX_LAG_OFF]
    call u32_itoa

    lea rsi, [meta_util_pre]
    mov rcx, meta_util_pre_l
    rep movsb
    movzx eax, word [rsp + GRID_MAX_UTIL_OFF]
    call u32_itoa
    jmp .done

.empty:
    mov rdi, rbx
.done:
    mov rax, rdi
    add rsp, 64
    pop r12
    pop rbx
    pop rbp
    ret
