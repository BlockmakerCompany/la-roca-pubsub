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
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 1 on success, 0 on failure.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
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

section .data
    tcp_sockaddr    dw AF_INET          ; sin_family
                    dw 0x901F           ; sin_port: 8080 network order
                    dd 0                ; INADDR_ANY
                    dq 0

section .text
    global init_server

; -----------------------------------------------------------------------------
; init_server: Binds TCP :8080, creates epoll and registers the listener.
; -----------------------------------------------------------------------------
init_server:
    push rbp
    mov rbp, rsp
    push r12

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

    ; SO_REUSEADDR
    sub rsp, 8
    mov dword [rsp], 1
    mov rax, SYS_SETSOCKOPT
    mov rdi, r12
    mov rsi, SOL_SOCKET
    mov rdx, 2                  ; SO_REUSEADDR
    mov r10, rsp
    mov r8, 4
    syscall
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
.fail:
    xor rax, rax
.exit:
    pop r12
    pop rbp
    ret
