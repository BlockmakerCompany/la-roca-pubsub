; ==============================================================================
; FILE: topic_open_race.asm
; MODULE: Race-Safe Topic Reopen
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Reopens a topic another worker just won the O_EXCL creation race for.
;   Waits (bounded) until the winner's Header v2 (magic, version, map_size) is
;   visible, so a sibling never rejects a half-provisioned file.
;
; INPUTS:
;   - RDI: Null-terminated topic path.
; OUTPUTS & FLAGS:
;   - RAX: Open file descriptor with a complete Header v2, or -1.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: No external CALL; 16-byte aligned RSP on entry.
;   - Externs: None (HDR_* and TOPIC_* come from config.inc).
; ==============================================================================
%include "config.inc"

section .data
    O_RDWR_OPEN  equ 2
    RACE_RETRIES equ 100       ; 100 x 10 ms = 1 s
    race_ts      dq 0, 10000000

section .bss
    race_probe_buf resb 64

section .text
    global open_provisioned_topic

; -----------------------------------------------------------------------------
; open_provisioned_topic: open -> read header -> retry until fully provisioned.
; -----------------------------------------------------------------------------
open_provisioned_topic:
    push rbp
    mov rbp, rsp
    mov r10, rdi               ; R10 survives syscalls: keep the path
    mov r9, RACE_RETRIES
.retry:
    mov rax, SYS_OPEN
    mov rdi, r10
    mov rsi, O_RDWR_OPEN
    xor edx, edx
    syscall
    test rax, rax
    js .fail
    mov r8, rax                ; R8 = fd

    mov rax, SYS_LSEEK
    mov rdi, r8
    xor rsi, rsi
    xor rdx, rdx
    syscall
    mov rax, SYS_READ
    mov rdi, r8
    lea rsi, [race_probe_buf]
    mov rdx, 64
    syscall
    cmp rax, 64
    jl .retry_close

    lea rax, [race_probe_buf]
    cmp dword [rax + HDR_MAGIC], TOPIC_MAGIC_V2
    jne .retry_close
    cmp dword [rax + HDR_VERSION], TOPIC_VERSION_V2
    jne .retry_close
    mov rcx, [rax + HDR_MAP_SIZE]
    cmp rcx, TOPIC_HEADER_SIZE
    jb .retry_close            ; Winner has not written map_size yet

    mov rax, r8
    jmp .exit

.retry_close:
    mov rax, SYS_CLOSE
    mov rdi, r8
    syscall
    mov rax, SYS_NANOSLEEP
    lea rdi, [race_ts]
    xor esi, esi
    syscall
    dec r9
    jnz .retry
.fail:
    mov rax, -1
.exit:
    pop rbp
    ret
