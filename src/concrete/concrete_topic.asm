; ==============================================================================
; FILE: concrete_topic.asm
; MODULE: Concrete Ingress Topic Resolver
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Resolves ROCK_CONCRETE_INGRESS_TOPIC into a mapped topic: validates the
;   name (max 16, no path separators), then finds it in the registry or
;   provisions it on disk. Stores the mmap base in concrete_ingress_mmap.
;
; INPUTS:
;   - RDI = envp array.
;
; OUTPUTS & FLAGS:
;   - RAX = 0 not configured (idle), 1 resolved, -1 invalid name/IO error.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: get_env, registry_find, create_new_topic, concrete_enabled,
;     concrete_ingress_mmap (globals.asm).
; ==============================================================================
%include "config.inc"

extern get_env
extern registry_find
extern create_new_topic
extern concrete_enabled
extern concrete_ingress_mmap

%define TOPIC_NAME_MAX 16

section .data
    env_ingress_topic db "ROCK_CONCRETE_INGRESS_TOPIC", 0
    msg_topic_bad     db "ERROR: invalid ROCK_CONCRETE_INGRESS_TOPIC", 10
    msg_topic_bad_l   equ $ - msg_topic_bad

section .bss
    ingress_topic_name resb TOPIC_NAME_MAX

section .text
    global concrete_resolve_topic

; -----------------------------------------------------------------------------
; concrete_resolve_topic: env name -> registry entry (or new topic).
; -----------------------------------------------------------------------------
concrete_resolve_topic:
    push rbp
    mov rbp, rsp
    push r12
    sub rsp, 8                  ; Keep RSP 16-byte aligned before calls

    mov r12, rdi                ; R12 = envp
    cmp byte [rel concrete_enabled], 0
    je .idle

    lea rdi, [rel env_ingress_topic]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .idle
    mov rsi, rax
    lea rdi, [rel ingress_topic_name]
    xor ecx, ecx
.copy_name:
    movzx eax, byte [rsi]
    test al, al
    jz .name_copied
    cmp ecx, TOPIC_NAME_MAX
    jae .error                  ; Longer than any legal topic name
    cmp al, '/'
    je .error                   ; Never allow path traversal out of topics/
    cmp al, '.'
    je .error
    cmp al, 0x20
    jb .error                   ; Control characters / space
    cmp al, 0x7E
    ja .error
    mov [rdi], al
    inc rdi
    inc rsi
    inc ecx
    jmp .copy_name
.name_copied:
    test ecx, ecx
    jz .idle                    ; Empty value: ingress disabled
    mov byte [rdi], 0

    lea rdi, [rel ingress_topic_name]
    call registry_find
    test rax, rax
    jnz .resolved
    lea rdi, [rel ingress_topic_name]
    call create_new_topic
    test rax, rax
    jz .error
.resolved:
    mov [rel concrete_ingress_mmap], rax
    mov rax, 1
    jmp .exit
.idle:
    xor eax, eax
    jmp .exit
.error:
    DO_SYS_WRITE 2, msg_topic_bad, msg_topic_bad_l
    mov rax, -1
.exit:
    add rsp, 8
    pop r12
    pop rbp
    ret
