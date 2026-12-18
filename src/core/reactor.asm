; ==============================================================================
; FILE: reactor.asm
; MODULE: Epoll Reactor
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Runs the single-threaded event loop. Per cycle it samples the monotonic
;   clock once, ticks the Raft-Lite FSM, then dispatches TCP clients and the
;   bounded UDP gossip drain without giving the control plane priority over
;   the data plane.
;
; INPUT REGISTERS / STACK:
;   None.
;
; OUTPUT REGISTERS & FLAGS:
;   Never returns.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15 (pushed once; the loop is non-returning).
;
; STACK REQUIREMENTS:
;   - Alignment: 16-byte aligned before calls.
;
; DEPENDENCIES / EXTERNS:
;   monotonic_now_ms, raft_fsm, gossip_rx, route_api.
; ==============================================================================
%include "config.inc"

extern monotonic_now_ms
extern control_plane_tick
extern concrete_grid_tick
extern gossip_rx
extern route_api
extern handle_signal_shutdown
extern concrete_ingress_scan

extern server_fd
extern epoll_fd
extern gossip_fd
extern signal_fd
extern http_buffer
extern epoll_events
extern ep_event
extern mono_now_ms
extern concrete_timer_fd

%define MAX_EVENTS 1024
%define EPOLL_TIMEOUT_MS 50
%define EPOLL_EVENT_SIZE 12         ; packed struct epoll_event on x86_64

section .text
    global reactor_run

; -----------------------------------------------------------------------------
; reactor_run: Main event loop (blocking with a 50ms FSM tick).
; -----------------------------------------------------------------------------
reactor_run:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

.event_loop:
    call monotonic_now_ms
    mov qword [mono_now_ms], rax
    call control_plane_tick    ; Worker 0 only: FSM + peer reconcile
    call concrete_grid_tick    ; Worker 0 only: Grid telemetry + peer sync

    DO_SYS_EPOLL_WAIT [epoll_fd], epoll_events, MAX_EVENTS, EPOLL_TIMEOUT_MS
    test rax, rax
    js .event_loop

    mov r12, rax                ; triggered events
    xor r13, r13                ; event index

.process_events:
    cmp r13, r12
    jge .event_loop

    mov rax, r13
    imul rax, rax, EPOLL_EVENT_SIZE
    lea rbx, [epoll_events + rax]
    mov r14, qword [rbx + 4]    ; data.fd

    cmp r14, qword [gossip_fd]
    je .handle_gossip
    cmp r14, qword [concrete_timer_fd]
    je .handle_concrete_timer
    cmp r14, qword [server_fd]
    je .handle_accept
    cmp r14, qword [signal_fd]
    je .handle_signal

    ; --- TCP client request ---
    DO_SYS_READ r14, http_buffer, 4096
    cmp rax, 0
    jle .close_client

    mov rdi, r14
    lea rsi, [http_buffer]
    mov rdx, rax
    call route_api
    test rax, rax
    jz .next_event              ; handler already closed the FD

.close_client:
    DO_SYS_CLOSE r14
    jmp .next_event

.handle_accept:
    mov rax, SYS_ACCEPT
    mov rdi, [server_fd]
    xor rsi, rsi
    xor rdx, rdx
    syscall
    test rax, rax
    js .next_event
    mov r15, rax

    mov dword [ep_event], EPOLLIN
    mov qword [ep_event + 4], r15
    mov rax, SYS_EPOLL_CTL
    mov rdi, [epoll_fd]
    mov rsi, EPOLL_CTL_ADD
    mov rdx, r15
    lea r10, [ep_event]
    syscall
    jmp .next_event

.handle_gossip:
    call gossip_rx
    jmp .next_event

.handle_concrete_timer:
    call concrete_ingress_scan
    jmp .next_event

.handle_signal:
    call handle_signal_shutdown ; never returns: drains, flushes, exit_group(0)

.next_event:
    inc r13
    jmp .process_events
