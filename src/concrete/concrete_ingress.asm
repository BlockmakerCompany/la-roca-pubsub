; ==============================================================================
; FILE: concrete_ingress.asm
; MODULE: Concrete Ingress Bootstrap
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Resolves the ingress topic, arms a 1 ms timerfd in the master epoll set and
;   dispatches each timer tick to the shadow-diff scanner in concrete_scan.asm.
;
; INPUTS:
;   - concrete_ingress_init: RDI = envp array.
;   - concrete_ingress_scan: None (reactor dispatches on timerfd EPOLLIN).
;
; OUTPUTS & FLAGS:
;   - concrete_ingress_init: RAX = 1 on success (armed or idle), 0 on error.
;   - concrete_timer_fd = timerfd, or -1 when the ingress path is idle.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: concrete_resolve_topic, concrete_scan_blocks, epoll_fd,
;     ep_event, concrete_enabled, concrete_timer_fd (globals.asm).
; ==============================================================================
%include "config.inc"

extern concrete_resolve_topic
extern concrete_scan_blocks
extern epoll_fd
extern ep_event
extern concrete_enabled
extern concrete_timer_fd
extern retention_grow

%define CLOCK_MONOTONIC    1
%define TFD_NONBLOCK    0x800
%define TFD_CLOEXEC   0x80000
%define INGRESS_INTERVAL_NS 1000000  ; 1 ms periodic scan

section .data
    ; struct itimerspec: interval {0, 1ms}, initial {0, 1ms}.
    ingress_itimerspec dq 0, INGRESS_INTERVAL_NS, 0, INGRESS_INTERVAL_NS
    msg_timer_fail     db "ERROR: concrete ingress timerfd unavailable", 10
    msg_timer_fail_l   equ $ - msg_timer_fail

section .bss
    ingress_expirations resq 1

section .text
    global concrete_ingress_init
    global concrete_ingress_scan

; -----------------------------------------------------------------------------
; concrete_ingress_init: env topic -> timerfd -> epoll. No-op without a topic.
; -----------------------------------------------------------------------------
concrete_ingress_init:
    push rbp
    mov rbp, rsp
    push r12
    sub rsp, 8                  ; Keep RSP 16-byte aligned before calls

    mov qword [rel concrete_timer_fd], -1
    call concrete_resolve_topic ; RDI is already envp
    test rax, rax
    js .fail
    jz .ok                      ; No ingress topic configured

    ; Grow mode remaps the ingress topic: the cached mmap would go stale.
    cmp qword [rel retention_grow], 0
    jne .fail

    mov rax, SYS_TIMERFD_CREATE
    mov rdi, CLOCK_MONOTONIC
    mov rsi, TFD_NONBLOCK | TFD_CLOEXEC
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    mov rax, SYS_TIMERFD_SETTIME
    mov rdi, r12
    xor esi, esi
    lea rdx, [rel ingress_itimerspec]
    xor r10d, r10d
    syscall
    test rax, rax
    js .fail

    ; Register in the master epoll set (reactor dispatches by fd compare).
    mov dword [rel ep_event], EPOLLIN
    mov qword [rel ep_event + 4], r12
    mov rax, SYS_EPOLL_CTL
    mov rdi, [rel epoll_fd]
    mov rsi, EPOLL_CTL_ADD
    mov rdx, r12
    lea r10, [rel ep_event]
    syscall
    test rax, rax
    js .fail

    mov [rel concrete_timer_fd], r12
.ok:
    mov rax, 1
    jmp .exit
.fail:
    DO_SYS_WRITE 2, msg_timer_fail, msg_timer_fail_l
    xor eax, eax
.exit:
    add rsp, 8
    pop r12
    pop rbp
    ret

; -----------------------------------------------------------------------------
; concrete_ingress_scan: timerfd tick. Drain the counter and run the diff scan.
; -----------------------------------------------------------------------------
concrete_ingress_scan:
    cmp byte [rel concrete_enabled], 0
    je .done
    mov rdi, [rel concrete_timer_fd]
    cmp rdi, 0
    jl .done
    mov rax, SYS_READ
    lea rsi, [rel ingress_expirations]
    mov rdx, 8
    syscall
    cmp rax, 8
    jne .done
    jmp concrete_scan_blocks    ; Tail call: same ABI entry state
.done:
    ret
