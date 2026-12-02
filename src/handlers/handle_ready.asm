; ==============================================================================
; FILE: handle_ready.asm
; MODULE: Kubernetes Readiness Probe
; SUBSYSTEM: handlers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Answers GET /ready with a static zero-allocation 200 OK while the engine
;   serves traffic, and 503 Service Unavailable while booting or draining.
;
; INPUTS:
;   - RDI: Client socket file descriptor.
;
; OUTPUTS & FLAGS:
;   - None (void). The socket is closed before returning (reactor contract 0).
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: engine_ready_flag.
; ==============================================================================
%include "config.inc"

extern engine_ready_flag

section .data
    res_200_ready   db "HTTP/1.1 200 OK", 13, 10
                    db "Content-Length: 2", 13, 10, 13, 10
                    db "OK"
    res_200_len     equ $ - res_200_ready

    res_503_ready   db "HTTP/1.1 503 Service Unavailable", 13, 10
                    db "Content-Length: 9", 13, 10, 13, 10
                    db "NOT READY"
    res_503_len     equ $ - res_503_ready

section .text
    global handle_ready

; -----------------------------------------------------------------------------
; handle_ready: One-byte flag decides the probe verdict. No heap, no parsing.
; -----------------------------------------------------------------------------
handle_ready:
    cmp byte [rel engine_ready_flag], 1
    jne .not_ready
    DO_SYS_WRITE rdi, res_200_ready, res_200_len
    jmp .teardown
.not_ready:
    DO_SYS_WRITE rdi, res_503_ready, res_503_len
.teardown:
    DO_SYS_CLOSE rdi
    ret
