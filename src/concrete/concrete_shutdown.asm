; ==============================================================================
; FILE: concrete_shutdown.asm
; MODULE: Concrete Bridge Teardown
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Flushes the Concrete shared-memory slab with msync(MS_SYNC) and unmaps it
;   on graceful shutdown. A no-op when the bridge was never enabled.
;
; INPUTS:
;   - None.
;
; OUTPUTS & FLAGS:
;   - None (clears concrete_enabled / concrete_shm_base after teardown).
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, RSP is never modified.
;   - Externs: concrete_enabled, concrete_shm_base, concrete_wake_fd
;     (globals.asm).
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_shm_base
extern concrete_wake_fd
extern concrete_timer_fd

section .text
    global concrete_shutdown

; -----------------------------------------------------------------------------
; concrete_shutdown: Persist and release the slab before process exit.
; -----------------------------------------------------------------------------
concrete_shutdown:
    cmp byte [rel concrete_enabled], 0
    je .done
    mov rdi, [rel concrete_timer_fd]
    cmp rdi, 0
    jl .skip_timer
    mov rax, SYS_CLOSE
    syscall
    mov qword [rel concrete_timer_fd], -1
.skip_timer:
    mov rdi, [rel concrete_wake_fd]
    test rdi, rdi
    jz .skip_wake
    mov rax, SYS_CLOSE
    syscall
    mov qword [rel concrete_wake_fd], 0
.skip_wake:
    mov rdi, [rel concrete_shm_base]
    test rdi, rdi
    jz .done
    mov rax, SYS_MSYNC
    mov rsi, CONCRETE_SHM_SIZE
    mov rdx, MS_SYNC
    syscall
    mov rax, SYS_MUNMAP
    mov rdi, [rel concrete_shm_base]
    mov rsi, CONCRETE_SHM_SIZE
    syscall
    mov qword [rel concrete_shm_base], 0
    mov byte [rel concrete_enabled], 0
.done:
    ret
