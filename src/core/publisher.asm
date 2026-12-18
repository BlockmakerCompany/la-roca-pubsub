; ==============================================================================
; FILE: publisher.asm
; MODULE: Ring Publisher
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Claims a ring slot only while capacity remains, writes a Slot v2 record
;   ([Status][Seq][HasTrace][Traceparent][PayloadLen][CRC32C][Key][Payload])
;   using the active topic's Header v2 geometry, then advances committed_tail.
;
; INPUTS:
;   - RDI = mmap base, RSI = key ptr, RDX = key len,
;     RCX = payload ptr, R8 = payload len.
;
; OUTPUTS & FLAGS:
;   - RAX = assigned sequence, -2 ring full, -3 invalid geometry.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL crc32_slot.
;   - Externs: crc32_slot (crc32_guard.asm).
; ==============================================================================
%include "config.inc"

extern crc32_slot
extern write_trace_meta

section .text
    global publish_message

; -----------------------------------------------------------------------------
; publish_message: Injects a message and its routing key into the ring.
; -----------------------------------------------------------------------------
publish_message:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r15, rdi        ; R15 = mmap base
    mov r12, rsi        ; R12 = key pointer
    mov rbx, rdx        ; RBX = provided key size
    mov r14, rcx        ; R14 = payload pointer
    mov r13, r8         ; R13 = payload size

    ; Geometry + maximum payload from the topic header (disk authority).
    mov r9, [r15 + HDR_MAX_MSGS]
    test r9, r9
    jz .err_invalid_geometry
    mov rax, [r15 + HDR_MSG_SIZE]
    sub rax, SLOT_PREAMBLE_SIZE
    sub rax, [r15 + HDR_KEY_SIZE]
    js .err_invalid_geometry

    ; =========================================================================
    ; LOCK-FREE SEQUENCE CLAIM (only while capacity remains)
    ; A rejected publish must not leave HDR_CLAIM_SEQ permanently advanced.
    ; =========================================================================
.claim:
    mov rax, [r15 + HDR_CLAIM_SEQ]
    mov rcx, rax
    sub rcx, [r15 + HDR_CONSUMER_HEAD]
    cmp rcx, r9
    jae .err_buffer_full
    lea rdx, [rax + 1]
    lock cmpxchg [r15 + HDR_CLAIM_SEQ], rdx
    jne .claim
    mov r11, rax                ; R11 = our unique sequence id

    ; =========================================================================
    ; O(1) OFFSET: ring uses seq % max; grow uses linear append-only seq.
    ; =========================================================================
    mov rax, r11
    test dword [r15 + HDR_FLAGS], FLAG_RETENTION_GROW
    jnz .grow_slot
    xor edx, edx
    div r9                      ; RDX = seq % max
    mov rax, rdx
    jmp .slot_scaled
.grow_slot:
    cmp rax, r9                 ; Linear: never wrap past the mapping
    jae .err_buffer_full
.slot_scaled:
    mul qword [r15 + HDR_MSG_SIZE]
    add rax, TOPIC_HEADER_SIZE
    lea r10, [r15 + rax]         ; R10 = absolute slot address

    ; =========================================================================
    ; SLOT v2 PREAMBLE
    ; =========================================================================
    mov byte [r10 + SLOT_STATUS_OFF], 1
    mov qword [r10 + SLOT_SEQ_OFF], r11
    ; Story 2.2: persist the captured traceparent (covered by CRC32C below).
    lea rdi, [r10 + SLOT_HAS_TRACE_OFF]
    push r11                    ; keep seq across the call and align RSP
    call write_trace_meta
    pop r11

    ; Zero-padded fixed-width key region.
    lea rdi, [r10 + SLOT_PREAMBLE_SIZE]
    mov rcx, [r15 + HDR_KEY_SIZE]
    xor eax, eax
    rep stosb

    lea rdi, [r10 + SLOT_PREAMBLE_SIZE]   ; RDI advanced past the zeroed region
    mov rsi, r12
    mov rcx, rbx
    mov rax, [r15 + HDR_KEY_SIZE]
    cmp rcx, rax
    cmovg rcx, rax
    test rsi, rsi
    jz .skip_key
    test rcx, rcx
    jz .skip_key
    rep movsb
.skip_key:

    ; Payload at +73+key_size, clamped to the remaining slot space.
    mov rax, [r15 + HDR_KEY_SIZE]
    lea rdi, [r10 + SLOT_PREAMBLE_SIZE + rax]
    mov rsi, r14
    mov rcx, r13
    mov rax, [r15 + HDR_MSG_SIZE]
    sub rax, SLOT_PREAMBLE_SIZE
    sub rax, [r15 + HDR_KEY_SIZE]
    cmp rcx, rax
    cmovg rcx, rax
    mov r13, rcx
    test rsi, rsi
    jz .zero_payload
    test rcx, rcx
    jz .zero_payload
    cld
    rep movsb
    jmp .checksum
.zero_payload:
    xor r13d, r13d
.checksum:
    mov dword [r10 + SLOT_PAYLOAD_LEN_OFF], r13d

    ; CRC32C covers [Seq..PayloadLen] + Key + Payload (not Status/CRC field).
    mov rbx, r10
    mov rdi, rbx
    mov rsi, [r15 + HDR_KEY_SIZE]
    mov rdx, r13
    push r11                    ; keep seq across the call and align RSP
    call crc32_slot
    pop r11
    mov dword [rbx + SLOT_CRC32C_OFF], eax

    sfence                      ; Slot bytes visible before the ready flag
    mov byte [rbx + SLOT_STATUS_OFF], 2

    ; committed_tail = monotonic max(committed_tail, seq + 1)
    lea rdx, [r11 + 1]
.commit_tail:
    mov rax, [r15 + HDR_COMMITTED_TAIL]
    cmp rdx, rax
    jbe .commit_done
    lock cmpxchg [r15 + HDR_COMMITTED_TAIL], rdx
    jne .commit_tail
.commit_done:
    mov rax, r11
    jmp .exit

.err_buffer_full:
    mov rax, -2
    jmp .exit

.err_invalid_geometry:
    mov rax, -3

.exit:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
