; ==============================================================================
; FILE: main.asm
; MODULE: System Entry Point
; SUBSYSTEM: src
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Boots the engine: hydrates environment configuration, initializes storage,
;   brings up the TCP data plane and UDP control plane, then transfers control
;   to the non-returning epoll reactor.
;
; INPUT REGISTERS / STACK:
;   - RSP: Linux process stack (argc, argv, envp).
;
; OUTPUT REGISTERS & FLAGS:
;   Never returns on success; exits with code 1 on fatal bootstrap errors.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   Process entry point; no caller expectations.
;
; STACK REQUIREMENTS:
;   - Alignment: The kernel enters _start with RSP 16-byte aligned.
;
; DEPENDENCIES / EXTERNS:
;   config_loader, cluster_config, server_init, gossip_socket, cluster_state.
; ==============================================================================
%include "config.inc"

extern vfs_init
extern init_topics
extern boot_time
extern load_engine_config
extern load_cluster_config
extern detect_cpu_features
extern init_server
extern init_gossip_socket
extern init_signal_shutdown
extern init_cluster_state
extern reactor_run
extern engine_ready_flag

section .data
    msg_boot        db "La Roca Micro-PubSub v1.5.0 Grid: TCP :8080 | UDP gossip", 10
    msg_boot_l      equ $ - msg_boot

    msg_err_boot    db "FATAL: Distributed Grid bootstrap failed.", 10
    msg_err_boot_l  equ $ - msg_err_boot

section .text
    global _start

; -----------------------------------------------------------------------------
; _start: Engine genesis.
; -----------------------------------------------------------------------------
_start:
    ; 0. Boot timestamp for /stats uptime.
    SYSCALL SYS_TIME, 0
    mov [boot_time], rax

    ; 1. Environment geometry (envp begins after argv's NULL terminator).
    mov rdi, qword [rsp]
    lea rsi, [rsp + 8 + rdi * 8 + 8]
    call load_engine_config

    mov rdi, qword [rsp]
    lea rsi, [rsp + 8 + rdi * 8 + 8]
    call load_cluster_config

    call detect_cpu_features

    ; 2. Console banner.
    DO_SYS_WRITE 1, msg_boot, msg_boot_l

    ; 3. Storage hydration (Disk Authority).
    call vfs_init
    call init_topics

    ; 4. TCP data plane + epoll master.
    call init_server
    test rax, rax
    jz .fatal_error

    ; 5. UDP control plane registered in the same epoll tree.
    call init_gossip_socket
    test rax, rax
    jz .fatal_error

    ; 6. cluster.idx mmap and local node seed.
    call init_cluster_state
    test rax, rax
    jz .fatal_error

    ; 7. SIGTERM/SIGINT become a synchronous epoll event (no async handlers).
    call init_signal_shutdown
    test rax, rax
    jz .fatal_error

    ; 8. All planes initialized: open the readiness gate (Story 1.11).
    mov byte [engine_ready_flag], 1

    ; 9. Non-returning event reactor.
    call reactor_run

.fatal_error:
    DO_SYS_WRITE 1, msg_err_boot, msg_err_boot_l
    SYSCALL SYS_EXIT, 1
