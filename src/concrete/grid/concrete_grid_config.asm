; ==============================================================================
; FILE: concrete_grid_config.asm
; MODULE: Concrete Grid Environment Provisioning
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Hydrates the opt-in Grid control plane (ROCK_CONCRETE_GRID), the dynamic
;   application block ceiling (1..47 in Grid mode) and the telemetry cadence.
;   Parses ROCK_REDIRECT_IP once into the network-order identity published in
;   the 64-byte "LRG2" slot.
;
; INPUTS:
;   - RDI = envp array.
;
; OUTPUTS & FLAGS:
;   - RAX = 1 on success, 0 on guard error (diagnostic already on stderr).
;   - Sets concrete_grid_enabled, concrete_app_max_block, concrete_grid_ms,
;     grid_stale_ms and concrete_self_ipv4.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: get_env, atoi, node_id, redirect_ip and the Grid globals.
; ==============================================================================
%include "config.inc"

extern get_env
extern atoi
extern node_id
extern redirect_ip
extern grid_parse_ipv4
extern concrete_grid_enabled
extern concrete_app_max_block
extern concrete_grid_ms
extern grid_stale_ms
extern concrete_self_ipv4

section .data
    env_grid      db "ROCK_CONCRETE_GRID", 0
    env_app_max   db "ROCK_CONCRETE_APP_MAX_BLOCK", 0
    env_grid_ms   db "ROCK_CONCRETE_GRID_MS", 0
    env_stale_ms  db "ROCK_GRID_STALE_MS", 0
    msg_node_guard db "ERROR: ROCK_NODE_ID must be 0..15 when ROCK_CONCRETE_GRID=1", 10
    msg_node_guard_l equ $ - msg_node_guard

section .text
    global load_concrete_grid_config

; -----------------------------------------------------------------------------
; load_concrete_grid_config: applies the Grid environment to the globals.
; -----------------------------------------------------------------------------
load_concrete_grid_config:
    push rbp
    mov rbp, rsp
    push r12
    sub rsp, 8                  ; Keep RSP 16-byte aligned before calls
    mov r12, rdi                ; R12 = envp

    mov byte [rel concrete_grid_enabled], 0
    mov byte [rel concrete_app_max_block], CONCRETE_MAX_BLOCK
    mov qword [rel concrete_grid_ms], GRID_DEFAULT_MS
    mov qword [rel grid_stale_ms], GRID_STALE_MS_DEFAULT

    ; Identity published in the Grid slot: ROCK_REDIRECT_IP (loopback default).
    lea rdi, [rel redirect_ip]
    call grid_parse_ipv4
    mov dword [rel concrete_self_ipv4], eax

    lea rdi, [rel env_grid]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .ok
    cmp byte [rax], 0
    je .ok
    cmp byte [rax], '0'
    je .ok

    ; Grid requested: node identity must fit the 16 control blocks.
    cmp qword [node_id], GRID_MAX_NODE
    ja .node_guard
    mov byte [rel concrete_grid_enabled], 1
    mov byte [rel concrete_app_max_block], GRID_APP_MAX_BLOCK

    lea rdi, [rel env_app_max]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .grid_ms
    cmp byte [rax], 0
    je .grid_ms
    mov rdi, rax
    call atoi
    cmp rax, 1
    jb .grid_ms
    cmp rax, GRID_APP_MAX_BLOCK
    jbe .app_store
    mov rax, GRID_APP_MAX_BLOCK ; Overridable downward only
.app_store:
    mov byte [rel concrete_app_max_block], al

.grid_ms:
    lea rdi, [rel env_grid_ms]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .stale_ms
    cmp byte [rax], 0
    je .stale_ms
    mov rdi, rax
    call atoi
    test rax, rax
    jz .stale_ms
    mov qword [rel concrete_grid_ms], rax

.stale_ms:
    lea rdi, [rel env_stale_ms]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .ok
    cmp byte [rax], 0
    je .ok
    mov rdi, rax
    call atoi
    test rax, rax
    jz .ok
    mov qword [rel grid_stale_ms], rax

.ok:
    mov rax, 1
    jmp .exit
.node_guard:
    DO_SYS_WRITE 2, msg_node_guard, msg_node_guard_l
    xor eax, eax
.exit:
    add rsp, 8
    pop r12
    pop rbp
    ret
