; ==============================================================================
; FILE: server_init.asm
; MODULE: TCP Data Plane Bootstrap
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Creates the port 8080 TCP listener and the master epoll instance used by
;   the reactor. Keeps _start small and focused on orchestration.
;
; INPUT REGISTERS / STACK:
;   None.
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 1 on success, 0 on failure.
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: 8 bytes reserved for the setsockopt value.
;
; DEPENDENCIES / EXTERNS:
;   server_fd, epoll_fd, ep_event.
; ==============================================================================
%include "config.inc"

extern server_fd
extern epoll_fd
extern ep_event
extern worker_id
extern worker_count
extern retention_grow

section .data
    tcp_sockaddr    dw AF_INET          ; sin_family
                    dw 0x901F           ; sin_port: 8080 network order
                    dd 0                ; INADDR_ANY
                    dq 0
    msg_grow_fail   db "ERROR: ROCK_RETENTION_MODE=grow requires a single worker", 10
    msg_grow_fail_l equ $ - msg_grow_fail

section .text
    global init_server

; -----------------------------------------------------------------------------
; init_server: Binds TCP :8080, creates epoll and registers the listener.
; -----------------------------------------------------------------------------
init_server:
    push rbp
    mov rbp, rsp
    push r12

    ; Story 4.3: mremap invalidates sibling VMAs, so grow mode is single-worker.
    cmp qword [retention_grow], 0
    je .no_grow_guard
    cmp qword [worker_id], 0
    jne .grow_guard_fail
    cmp qword [worker_count], 1
    ja .grow_guard_fail
    jmp .no_grow_guard
.grow_guard_fail:
    DO_SYS_WRITE 2, msg_grow_fail, msg_grow_fail_l
    xor eax, eax
    jmp .exit

.no_grow_guard:
    ; socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    mov rax, SYS_SOCKET
    mov rdi, AF_INET
    mov rsi, 1                  ; SOCK_STREAM
    mov rdx, 6                  ; IPPROTO_TCP
    syscall
    test rax, rax
    js .fail
    mov r12, rax
    mov [server_fd], rax

    ; SO_REUSEADDR + SO_REUSEPORT: fast restarts and kernel-level TCP accept
    ; distribution across every worker process sharing :8080.
    sub rsp, 8
    mov dword [rsp], 1
    mov rax, SYS_SETSOCKOPT
    mov rdi, r12
    mov rsi, SOL_SOCKET
    mov rdx, 2                  ; SO_REUSEADDR
    mov r10, rsp
    mov r8, 4
    syscall
    test rax, rax
    js .reuseaddr_fail

    ; SO_REUSEPORT is omitted in grow mode: a second worker must never attach.
    cmp qword [retention_grow], 0
    jne .skip_reuseport
    mov rax, SYS_SETSOCKOPT
    mov rdi, r12
    mov rsi, SOL_SOCKET
    mov rdx, SO_REUSEPORT
    mov r10, rsp
    mov r8, 4
    syscall
    test rax, rax
    js .reuseport_fail
.skip_reuseport:
    add rsp, 8

    ; bind + listen
    mov rax, SYS_BIND
    mov rdi, r12
    lea rsi, [rel tcp_sockaddr]
    mov rdx, 16
    syscall
    test rax, rax
    js .fail

    mov rax, SYS_LISTEN
    mov rdi, r12
    mov rsi, 4096
    syscall

    ; epoll instance
    mov rax, SYS_EPOLL_CREATE1
    xor rdi, rdi
    syscall
    test rax, rax
    js .fail
    mov [epoll_fd], rax

    ; Register the listener for EPOLLIN
    mov dword [ep_event], EPOLLIN
    mov qword [ep_event + 4], r12
    mov rax, SYS_EPOLL_CTL
    mov rdi, [epoll_fd]
    mov rsi, EPOLL_CTL_ADD
    mov rdx, r12
    lea r10, [ep_event]
    syscall

    mov rax, 1
    jmp .exit
.reuseaddr_fail:
.reuseport_fail:
    add rsp, 8
.fail:
    xor rax, rax
.exit:
    pop r12
    pop rbp
    ret
