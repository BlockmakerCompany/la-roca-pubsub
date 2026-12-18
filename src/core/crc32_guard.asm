; ==============================================================================
; FILE: crc32_guard.asm
; MODULE: Crash Recovery Guard
; MODULE TYPE: Orchestration
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Quiesced boot-time tail recovery: scan [committed_tail, claim_seq),
;   validate every Slot v2 record and reconcile both header counters at the
;   first missing/torn/checksum-mismatched slot.
;
; INPUTS:
;   - crc32_guard_recover: RDI = topic mmap base (no workers running yet).
;
; OUTPUTS & FLAGS:
;   - Rewrites HDR_CLAIM_SEQ / HDR_COMMITTED_TAIL and msyncs the header.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: crc32_slot (crc32.asm).
; ==============================================================================
%include "config.inc"

extern crc32_slot

section .text
    global crc32_guard_recover

; -----------------------------------------------------------------------------
; crc32_guard_recover: Scan [committed_tail, claim_seq) and stop at the first
; bad slot S: zero S and set both counters to S. If every slot is valid,
; committed_tail catches up to claim_seq.
; Input: RDI = topic mmap base.
; -----------------------------------------------------------------------------
crc32_guard_recover:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov r12, rdi
    mov r13, [r12 + HDR_COMMITTED_TAIL]
    mov r15, [r12 + HDR_CLAIM_SEQ]

    cmp r13, r15
    jbe .scan
    mov r13, r15                ; committed ahead of claim: clamp
    jmp .commit

.scan:
    cmp r13, r15
    jae .commit
    mov rax, [r12 + HDR_MAX_MSGS]
    test rax, rax
    jz .exit

    mov rax, r13
    xor edx, edx
    div qword [r12 + HDR_MAX_MSGS]
    mov rax, rdx
    mul qword [r12 + HDR_MSG_SIZE]
    add rax, TOPIC_HEADER_SIZE
    lea rbx, [r12 + rax]         ; slot S

    cmp byte [rbx + SLOT_STATUS_OFF], 2
    jne .bad
    mov rax, [rbx + SLOT_SEQ_OFF]
    cmp rax, r13
    jne .bad

    mov r14d, dword [rbx + SLOT_PAYLOAD_LEN_OFF]
    mov rax, [r12 + HDR_MSG_SIZE]
    sub rax, SLOT_PREAMBLE_SIZE
    sub rax, [r12 + HDR_KEY_SIZE]
    js .bad
    cmp r14, rax
    ja .bad

    mov rdi, rbx
    mov rsi, [r12 + HDR_KEY_SIZE]
    mov rdx, r14
    call crc32_slot
    cmp eax, dword [rbx + SLOT_CRC32C_OFF]
    jne .bad

    inc r13
    jmp .scan

.bad:
    ; Zero the torn slot so the next publish cleanly overwrites it.
    mov rdi, rbx
    mov rcx, [r12 + HDR_MSG_SIZE]
    xor eax, eax
    cld
    rep stosb

.commit:
    mov [r12 + HDR_COMMITTED_TAIL], r13
    mov [r12 + HDR_CLAIM_SEQ], r13
    mov rax, SYS_MSYNC
    mov rdi, r12
    mov rsi, [r12 + HDR_MAP_SIZE]
    mov rdx, MS_SYNC
    syscall

.exit:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
