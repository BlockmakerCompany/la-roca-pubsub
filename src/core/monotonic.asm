; ==============================================================================
; FILE: monotonic.asm
; MODULE: Monotonic Clock
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Reads CLOCK_MONOTONIC once and converts the timespec to milliseconds.
;   The reactor calls this exactly once per epoll cycle to keep the FSM and
;   heartbeat timer deterministic without per-message syscalls.
;
; INPUT REGISTERS / STACK:
;   None.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: Monotonic milliseconds (uint64).
;   - FLAGS: Standard arithmetic flags (undefined after syscall).
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8, R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: Allocates 16 bytes for struct timespec.
;   - Local Frame: 16 bytes (tv_sec QWORD + tv_nsec QWORD).
;
; DEPENDENCIES / EXTERNS:
;   None.
; ==============================================================================
%include "config.inc"

section .text
    global monotonic_now_ms

; -----------------------------------------------------------------------------
; monotonic_now_ms: Returns CLOCK_MONOTONIC in milliseconds.
; -----------------------------------------------------------------------------
monotonic_now_ms:
    push rbp
    mov rbp, rsp
    sub rsp, 16                 ; struct timespec { tv_sec, tv_nsec }

    mov rax, SYS_CLOCK_GETTIME
    mov rdi, CLOCK_MONOTONIC
    mov rsi, rsp
    syscall

    mov rax, qword [rsp]        ; tv_sec
    imul rax, rax, 1000         ; seconds -> milliseconds
    mov r8, rax

    mov rax, qword [rsp + 8]    ; tv_nsec
    xor edx, edx
    mov rcx, 1000000
    div rcx                     ; nanoseconds -> milliseconds
    add rax, r8

    leave
    ret
