; ==============================================================================
; FILE: signal_shutdown.asm
; MODULE: Graceful Shutdown
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Converts SIGTERM/SIGINT into a synchronous epoll event via signalfd4,
;   drains in-flight TCP requests within a bounded deadline, flushes every
;   mmap region with msync(MS_SYNC) and exits with code 0.
;
; INPUTS:
;   - init_signal_shutdown: None.
;   - handle_signal_shutdown: None (reactor dispatches on signal_fd EPOLLIN).
;
; OUTPUTS & FLAGS:
;   - init_signal_shutdown: RAX = 1 on success, 0 on failure.
;   - handle_signal_shutdown: Never returns; terminates via exit_group(0).
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15 (pushed/popped inside each routine).
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: monotonic_now_ms, route_api, topic_registry, topic_count,
;     globals (epoll_fd, server_fd, gossip_fd, http_buffer, epoll_events,
;     cluster_idx_ptr, signal_fd, engine_ready_flag).
; ==============================================================================
%include "config.inc"

extern monotonic_now_ms
extern route_api
extern topic_registry
extern topic_count
extern server_fd
extern epoll_fd
extern gossip_fd
extern signal_fd
extern engine_ready_flag
extern cluster_idx_ptr
extern http_buffer
extern epoll_events
extern ep_event

%define EPOLL_EVENT_SIZE 12        ; packed struct epoll_event on x86_64
%define MAX_EVENTS       1024
%define TOPIC_HEADER_SIZE 32       ; [Tail][MsgSize][MaxMsgs][KeySize]
%define TOPIC_MMAP_OFF   16        ; entry offset of the mmap base pointer
%define TOPIC_MSGS_OFF   16        ; mmap offset of true MaxMsgs
%define TOPIC_MSGSZ_OFF  8         ; mmap offset of true MsgSize
%define TOPIC_ENTRY_SIZE 32        ; 16 name + 8 mmap ptr + 8 fd

section .data
    sigset           dq SIG_SHUTDOWN_MASK

section .text
    global init_signal_shutdown
    global handle_signal_shutdown

; -----------------------------------------------------------------------------
; init_signal_shutdown: Block SIGTERM/SIGINT and expose them as a readable FD.
; -----------------------------------------------------------------------------
init_signal_shutdown:
    push rbp
    mov rbp, rsp
    push r12

    ; Block the signals before any handler can interrupt an instruction.
    SYSCALL SYS_RT_SIGPROCMASK, SIG_BLOCK, sigset, 0, 8
    test rax, rax
    js .fail

    ; Non-blocking + CLOEXEC signalfd so epoll owns it like any other plane.
    SYSCALL SYS_SIGNALFD4, -1, sigset, 8, SFD_NONBLOCK | SFD_CLOEXEC
    test rax, rax
    js .fail
    mov r12, rax

    ; Register the descriptor in the master epoll tree for EPOLLIN.
    mov dword [ep_event], EPOLLIN
    mov qword [ep_event + 4], r12
    mov rax, SYS_EPOLL_CTL
    mov rdi, [epoll_fd]
    mov rsi, EPOLL_CTL_ADD
    mov rdx, r12
    lea r10, [ep_event]
    syscall
    test rax, rax
    js .fail

    mov [signal_fd], r12
    mov rax, 1
    jmp .exit
.fail:
    xor eax, eax
.exit:
    pop r12
    pop rbp
    ret

; -----------------------------------------------------------------------------
; handle_signal_shutdown: Drain, flush and exit cleanly with code 0.
; -----------------------------------------------------------------------------
handle_signal_shutdown:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    ; Acknowledge the pending signal (drain the signalfd_siginfo record).
    DO_SYS_READ [signal_fd], sigset, SIGNALFD_SIGINFO_SIZE

    ; Cut readiness immediately so the K8s probe stops routing traffic.
    mov byte [engine_ready_flag], 0

    ; Refuse new connections: close the TCP listener.
    DO_SYS_CLOSE [server_fd]

    ; Compute the hard drain deadline on the shared monotonic clock.
    call monotonic_now_ms
    mov r15, rax
    add r15, SHUTDOWN_DRAIN_MS

.drain_cycle:
    call monotonic_now_ms
    cmp rax, r15
    jae .flush_topics

    DO_SYS_EPOLL_WAIT [epoll_fd], epoll_events, MAX_EVENTS, SHUTDOWN_POLL_MS
    test rax, rax
    jle .flush_topics           ; idle epoll: no in-flight data remains
    mov r12, rax
    xor r13, r13

.drain_events:
    cmp r13, r12
    jge .drain_cycle
    mov rax, r13
    imul rax, rax, EPOLL_EVENT_SIZE
    lea rbx, [epoll_events + rax]
    mov r14, qword [rbx + 4]

    ; Control-plane descriptors are inert during shutdown.
    cmp r14, qword [signal_fd]
    je .drain_next
    cmp r14, qword [gossip_fd]
    je .drain_next

    DO_SYS_READ r14, http_buffer, 4096
    cmp rax, 0
    jle .drain_close

    mov rdi, r14
    lea rsi, [http_buffer]
    mov rdx, rax
    call route_api
    test rax, rax
    jz .drain_next              ; handler already closed the FD

.drain_close:
    DO_SYS_CLOSE r14
.drain_next:
    inc r13
    jmp .drain_events

; --- Persistence flush: msync(MS_SYNC) every topic mmap region ---
.flush_topics:
    xor r12, r12
.topic_loop:
    cmp r12, qword [topic_count]
    jae .flush_cluster
    mov rax, r12
    imul rax, rax, TOPIC_ENTRY_SIZE
    lea rbx, [topic_registry + rax]
    mov rdi, qword [rbx + TOPIC_MMAP_OFF]
    test rdi, rdi
    jz .topic_skip
    ; Length comes from the disk-authority header tattooed on the mmap itself.
    mov rsi, qword [rdi + TOPIC_MSGS_OFF]
    imul rsi, qword [rdi + TOPIC_MSGSZ_OFF]
    add rsi, TOPIC_HEADER_SIZE
    mov rax, SYS_MSYNC
    mov rdx, MS_SYNC
    syscall
.topic_skip:
    inc r12
    jmp .topic_loop

.flush_cluster:
    mov rdi, [cluster_idx_ptr]
    test rdi, rdi
    jz .terminate
    SYSCALL SYS_MSYNC, rdi, CLUSTER_MAP_SIZE, MS_SYNC

.terminate:
    SYSCALL SYS_EXIT_GROUP, 0
