; ==============================================================================
; FILE: gossip_socket.asm
; MODULE: UDP Control Plane Bootstrap
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Creates the non-blocking UDP gossip socket bound to ROCK_GOSSIP_PORT and
;   inserts it into the master epoll tree for EPOLLIN.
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
;   gossip_fd, epoll_fd, ep_event, gossip_port.
; ==============================================================================
%include "config.inc"

extern gossip_fd
extern epoll_fd
extern ep_event
extern gossip_port

section .bss
    gossip_sockaddr resb 16

section .text
    global init_gossip_socket

; -----------------------------------------------------------------------------
; init_gossip_socket: AF_INET/SOCK_DGRAM/NONBLOCK on the gossip port.
; -----------------------------------------------------------------------------
init_gossip_socket:
    push rbp
    mov rbp, rsp
    push r12

    ; socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, IPPROTO_UDP)
    mov rax, SYS_SOCKET
    mov rdi, AF_INET
    mov rsi, SOCK_DGRAM | SOCK_NONBLOCK
    mov rdx, IPPROTO_UDP
    syscall
    test rax, rax
    js .fail
    mov r12, rax
    mov [gossip_fd], rax

    ; SO_REUSEADDR
    sub rsp, 8
    mov dword [rsp], 1
    mov rax, SYS_SETSOCKOPT
    mov rdi, r12
    mov rsi, SOL_SOCKET
    mov rdx, 2
    mov r10, rsp
    mov r8, 4
    syscall
    add rsp, 8

    ; sockaddr_in { AF_INET, htons(gossip_port), INADDR_ANY }
    mov word [gossip_sockaddr], AF_INET
    mov rax, [gossip_port]
    rol ax, 8
    mov word [gossip_sockaddr + 2], ax
    mov dword [gossip_sockaddr + 4], 0
    mov dword [gossip_sockaddr + 8], 0

    mov rax, SYS_BIND
    mov rdi, r12
    lea rsi, [gossip_sockaddr]
    mov rdx, 16
    syscall
    test rax, rax
    js .fail

    ; Register in the master epoll instance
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
