; ==============================================================================
; FILE: retention_config.asm
; MODULE: Retention Mode Provisioning
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Hydrates ROCK_RETENTION_MODE (ring default, "grow" opt-in) and
;   ROCK_MAX_TOPIC_BYTES for the grow-mode ceiling.
;
; INPUTS:
;   - RDI: envp array pointer.
; OUTPUTS & FLAGS:
;   - RAX: 1 on completion.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: get_env, atoi, retention_grow, max_topic_bytes.
; ==============================================================================
%include "config.inc"

extern get_env
extern atoi
extern retention_grow
extern max_topic_bytes

section .data
    env_retention db "ROCK_RETENTION_MODE", 0
    env_max_bytes db "ROCK_MAX_TOPIC_BYTES", 0
    GROW_LE       equ 0x776F7267   ; "grow" little-endian

section .text
    global load_retention_config

; -----------------------------------------------------------------------------
; load_retention_config: applies the retention env to the globals.
; -----------------------------------------------------------------------------
load_retention_config:
    push rbp
    mov rbp, rsp
    push r12
    sub rsp, 8                 ; Keep RSP 16-byte aligned before get_env/atoi
    mov r12, rdi               ; R12 = envp (survives get_env)

    lea rdi, [rel env_retention]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .max_bytes
    cmp byte [rax], 0
    je .max_bytes
    cmp dword [rax], GROW_LE
    jne .max_bytes
    mov qword [retention_grow], 1

.max_bytes:
    lea rdi, [rel env_max_bytes]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .done
    cmp byte [rax], 0
    je .done
    mov rdi, rax
    call atoi
    test rax, rax
    jz .done                   ; 0/absent keeps the default ceiling
    mov [max_topic_bytes], rax

.done:
    add rsp, 8
    pop r12
    pop rbp
    mov rax, 1
    ret
