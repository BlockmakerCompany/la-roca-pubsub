; ==============================================================================
; FILE: concrete_config.asm
; MODULE: Concrete Bridge Configuration
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Zero-cost opt-in gate for the Concrete bridge: parse ROCK_CONCRETE_ENABLED
;   and CONCRETE_PORT, and only when enabled map the shared-memory slab.
;
; INPUTS:
;   - RDI = envp array.
;
; OUTPUTS & FLAGS:
;   - RAX = 1 on success (enabled or disabled), 0 on guard error.
;   - Sets concrete_enabled and concrete_port in .bss.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: get_env, atoi, concrete_shm_init, concrete_enabled,
;     concrete_port (globals.asm).
; ==============================================================================
%include "config.inc"

extern get_env
extern atoi
extern concrete_shm_init
extern load_concrete_grid_config
extern concrete_enabled
extern concrete_port

%define PORT_MIN 1
%define PORT_MAX 65534          ; wake-up socket lives at PORT + 1

section .data
    env_enabled    db "ROCK_CONCRETE_ENABLED", 0
    env_port       db "CONCRETE_PORT", 0
    msg_port_guard db "ERROR: CONCRETE_PORT out of range (1-65534)", 10
    msg_port_guard_l equ $ - msg_port_guard

section .text
    global init_concrete

; -----------------------------------------------------------------------------
; init_concrete: Disabled unless ROCK_CONCRETE_ENABLED is a non-zero value.
; -----------------------------------------------------------------------------
init_concrete:
    push rbp
    mov rbp, rsp
    push r15
    sub rsp, 8                  ; Keep RSP 16-byte aligned before calls

    mov r15, rdi                ; R15 = envp
    mov byte [rel concrete_enabled], 0
    mov qword [rel concrete_port], DEFAULT_CONCRETE_PORT

    lea rdi, [rel env_enabled]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .success                 ; Unset -> bridge disabled
    cmp byte [rax], '0'
    je .success
    cmp byte [rax], 0
    je .success

    lea rdi, [rel env_port]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .map
    mov rdi, rax
    call atoi
    cmp rax, PORT_MIN
    jb .port_guard
    cmp rax, PORT_MAX
    ja .port_guard
    mov [rel concrete_port], rax

.map:
    ; Epic 5: Grid ceiling / node validation (no-op outside Grid mode).
    mov rdi, r15
    call load_concrete_grid_config
    test rax, rax
    jz .fail
    call concrete_shm_init
    test rax, rax
    jz .fail
    mov byte [rel concrete_enabled], 1
.success:
    mov rax, 1
    jmp .exit
.port_guard:
    DO_SYS_WRITE 2, msg_port_guard, msg_port_guard_l
.fail:
    xor eax, eax
.exit:
    add rsp, 8
    pop r15
    pop rbp
    ret
