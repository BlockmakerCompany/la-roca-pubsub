; ==============================================================================
; FILE: concrete_grid_wake.asm
; MODULE: Concrete Dirty-Bit + Wake-Up Publication
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Marks one Concrete block in OFFSET_DIRTY with lock bts and sends the
;   non-blocking 1-byte UDP wake-up to 127.0.0.1:(CONCRETE_PORT + 1). A missing
;   sidecar never blocks the caller.
;
; INPUTS:
;   - RDI = block id (1..63).
;
; OUTPUTS & FLAGS:
;   - None (void).
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, RSP is never modified.
;   - Externs: concrete_shm_base, concrete_wake_fd, concrete_wake_addr.
; ==============================================================================
%include "config.inc"

extern concrete_shm_base
extern concrete_wake_fd
extern concrete_wake_addr

%define MSG_DONTWAIT_FLAG 0x40
%define SOCKADDR_IN_SIZE  16

section .data
    grid_wake_byte db 1

section .text
    global concrete_grid_wake

; -----------------------------------------------------------------------------
; concrete_grid_wake: publish the dirty bit then poke the Concrete sidecar.
; -----------------------------------------------------------------------------
concrete_grid_wake:
    mov r8, [rel concrete_shm_base]
    test r8, r8
    jz .done
    sfence                     ; Slot bytes visible before the dirty bit
    lock bts qword [r8 + CONCRETE_DIRTY_OFF], rdi

    mov rax, SYS_SENDTO
    mov rdi, [rel concrete_wake_fd]
    lea rsi, [rel grid_wake_byte]
    mov rdx, 1
    mov r10, MSG_DONTWAIT_FLAG
    lea r8, [rel concrete_wake_addr]
    mov r9d, SOCKADDR_IN_SIZE
    syscall
.done:
    ret
