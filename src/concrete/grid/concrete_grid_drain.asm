; ==============================================================================
; FILE: concrete_grid_drain.asm
; MODULE: Concrete Grid Fast-Drain Broadcast
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   On SIGTERM/SIGINT, Worker 0 flips its Grid slot from ONLINE to DRAINING and
;   wakes Concrete immediately, so peers stop routing to this node in
;   microseconds instead of waiting for gossip timeouts.
;
; INPUTS:
;   - None (reads Grid globals).
; OUTPUTS & FLAGS:
;   - None (void). No-op unless the Grid control plane is active on Worker 0.
; CLOBBERS:
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED:
;   RBX, RBP, R12-R15.
; STACK & DEPENDENCIES: 16-byte aligned RSP before CALL.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_grid_enabled
extern concrete_shm_base
extern concrete_grid_wake
extern node_id
extern worker_id

section .text
    global concrete_grid_mark_draining

; -----------------------------------------------------------------------------
; concrete_grid_mark_draining: DRAINING replaces ONLINE in the owner slot.
; -----------------------------------------------------------------------------
concrete_grid_mark_draining:
    cmp byte [rel concrete_grid_enabled], 0
    je .done
    cmp byte [rel concrete_enabled], 0
    je .done
    cmp qword [worker_id], 0
    jne .done

    push rbp
    mov rbp, rsp
    mov r9, [rel concrete_shm_base]
    test r9, r9
    jz .exit

    mov rax, [rel node_id]
    add rax, GRID_SLOT_BASE
    imul rax, rax, CONCRETE_BLOCK_SIZE
    add r9, rax
    mov al, byte [r9 + GRID_STATE_FLAGS_OFF]
    and al, ~GRID_FLAG_ONLINE
    or al, GRID_FLAG_DRAINING
    mov byte [r9 + GRID_STATE_FLAGS_OFF], al

    mov rdi, [rel node_id]
    add rdi, GRID_SLOT_BASE
    call concrete_grid_wake
.exit:
    pop rbp
.done:
    ret
