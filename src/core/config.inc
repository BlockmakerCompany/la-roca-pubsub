; -----------------------------------------------------------------------------
; Module: src/core/config.inc
; Project: La Roca Micro-PubSub
; Responsibility: System-wide macros, syscall definitions, and constants.
; -----------------------------------------------------------------------------
;
; ⚡ REGISTER TOPOLOGY MAP (The Sacred ABI)
;   In a zero-libc kernel, losing register state across a syscall or `call`
;   means a segfault. These pins are ENFORCED engine-wide:
;
;   PINNED (callee-saved, never used for temp math):
;     R12 = mmap base pointer of the active topic (or loop bookkeeping).
;     R13 = global sequence counter address / loop bookkeeping.
;     RBP / RSP = stack frame. Before a `call`, RSP MUST be 16-byte aligned.
;
;   VOLATILE (assume destroyed after any syscall):
;     RAX, RCX, RDX, RSI, RDI, R8-R11.
;     RCX and R11 are ALWAYS clobbered by the kernel (RIP/RFLAGS save slots).
;     Push/pop any of these around a syscall if the /mpub loop still needs them.
;
;   CALLEE-SAVED (preserved across `call` per System V AMD64 ABI):
;     RBX, RBP, R12-R15. Subroutines that use them MUST push/pop them.
;
;   Full rationale: docs/REGISTER_TOPOLOGY.md
; -----------------------------------------------------------------------------

; Logger Levels
%define LOG_INFO  0
%define LOG_WARN  1
%define LOG_ERROR 2

; Epoll Constants
%define EPOLLIN 1
%define EPOLL_CTL_ADD 1

; HTTP Route Codes (parse_http_request return values)
%define ROUTE_NOT_HANDLED 0
%define ROUTE_LIVE        1
%define ROUTE_STATS       2
%define ROUTE_SUB         3
%define ROUTE_BATCH       4
%define ROUTE_PUB         5
%define ROUTE_MPUB        6
%define ROUTE_BAD_TOPIC   7
%define ROUTE_META        8

; Common Syscalls (x86_64)
%define SYS_READ      0
%define SYS_WRITE     1
%define SYS_OPEN      2
%define SYS_CLOSE     3
%define SYS_LSEEK     8
%define SYS_MMAP      9
%define SYS_MREMAP    25
%define SYS_MSYNC     26
%define SYS_SENDFILE  40
%define SYS_SOCKET    41
%define SYS_ACCEPT    43
%define SYS_SENDTO    44
%define SYS_RECVFROM  45
%define SYS_BIND      49
%define SYS_LISTEN    50
%define SYS_SETSOCKOPT 54
%define SYS_EXIT      60
%define SYS_FTRUNCATE 77
%define SYS_MKDIR     83
%define SYS_TIME      201
%define SYS_CLOCK_GETTIME 228

%define SYS_EPOLL_WAIT  232
%define SYS_EPOLL_CTL   233
%define SYS_EPOLL_CREATE1 291

; Network constants shared by the TCP and UDP planes
%define AF_INET       2
%define SOCK_DGRAM    2
%define SOCK_NONBLOCK 0x800
%define IPPROTO_UDP   17
%define SOL_SOCKET    1

; Distributed Grid constants (heartbeat, Raft-Lite, /meta geometry)
%include "cluster.inc"

; =============================================================================
; MACRO: TRACE
; Zero-side-effect logging tool for debugging.
; Preserves all volatile registers modified by syscalls.
; Note: NASM syntax requires no leading spaces before %macro.
; =============================================================================
%macro TRACE 1
    section .data
        %%msg db "[TRACE] ", %1, 10, 0
        %%len equ $ - %%msg
    section .text
        push rax
        push rdi
        push rsi
        push rdx
        push rcx
        push r11
        mov rax, SYS_WRITE  ; syscall: sys_write
        mov rdi, 1          ; file descriptor: STDOUT
        lea rsi, [%%msg]
        mov rdx, %%len
        syscall
        pop r11
        pop rcx
        pop rdx
        pop rsi
        pop rdi
        pop rax
%endmacro

; -----------------------------------------------------------------------------
; Zero-cost System V AMD64 ABI syscall macros (DO_SYS_WRITE, SYSCALL, ...).
; Included here so every module that pulls in config.inc gets them transitively.
; -----------------------------------------------------------------------------
%include "syscalls.inc"