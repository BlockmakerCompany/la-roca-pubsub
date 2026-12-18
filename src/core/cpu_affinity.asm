; ==============================================================================
; FILE: cpu_affinity.asm
; MODULE: Worker CPU Pinning
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Pins the calling thread to ROCK_CPU_CORE (0..1023) via
;   sched_setaffinity when configured; a no-op when the env is unset.
;
; INPUTS:
;   - None (reads the cpu_core global hydrated by config_loader).
; OUTPUTS & FLAGS:
;   - RAX: 1 on success (or unset), 0 when the core is invalid or rejected.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: 128-byte cpu_set_t on the stack; no external CALL.
;   - Externs: cpu_core (globals.asm).
; ==============================================================================
%include "config.inc"

extern cpu_core

section .data
    msg_cpu_invalid db "ERROR: ROCK_CPU_CORE must be 0..1023 and accepted by the kernel", 10
    msg_cpu_invalid_l equ $ - msg_cpu_invalid

section .text
    global apply_cpu_affinity

; -----------------------------------------------------------------------------
; apply_cpu_affinity: zero 128 B, set bit K, sched_setaffinity(0, 128, set).
; -----------------------------------------------------------------------------
apply_cpu_affinity:
    push rbp
    mov rbp, rsp

    mov r8, [cpu_core]
    cmp r8, -1
    je .ok                     ; Unset: no pinning requested
    cmp r8, 1023
    ja .bad

    sub rsp, CPU_SET_SIZE
    mov rdi, rsp
    xor eax, eax
    mov rcx, CPU_SET_SIZE / 8
    cld
    rep stosq                  ; Zero the cpu_set_t bitmap
    bts qword [rsp], r8        ; Bit K of the full 1024-bit string

    mov rax, SYS_SCHED_SETAFFINITY
    xor rdi, rdi               ; pid 0 = calling thread
    mov rsi, CPU_SET_SIZE
    mov rdx, rsp
    syscall
    add rsp, CPU_SET_SIZE
    test rax, rax
    js .bad

.ok:
    mov rax, 1
    jmp .exit
.bad:
    DO_SYS_WRITE 2, msg_cpu_invalid, msg_cpu_invalid_l
    xor eax, eax
.exit:
    pop rbp
    ret
