; ==============================================================================
; FILE: subscriber.asm
; MODULE: Ring Subscriber
; MODULE TYPE: Pure
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Wait-free consumption/location of a ring slot using the active topic's
;   Header v2 geometry (msg_size, max_messages, key_size) instead of globals.
;
; INPUTS:
;   - consume_message: RDI base, RSI seq, RDX payload dst, RCX dst cap,
;     R8 key dst (may be NULL).
;   - locate_message: RDI base, RSI seq.
;
; OUTPUTS & FLAGS:
;   - consume_message: RAX = bytes copied (0 = not ready).
;   - locate_message: RAX = payload file offset (0 = not ready), RDX = length.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: no external call; RSP stays 16-byte aligned.
;   - Externs: None.
; ==============================================================================
%include "config.inc"

section .text
    global consume_message
    global locate_message

; -----------------------------------------------------------------------------
; consume_message: Copies key + payload for an expected sequence.
; -----------------------------------------------------------------------------
consume_message:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15
    push rbx

    mov r12, rdi        ; base
    mov r13, rsi        ; expected sequence
    mov r14, rdx        ; payload destination
    mov r15, rcx        ; payload capacity
    mov rbx, r8         ; key destination (or NULL)

    ; 1. Tail check (claim sequence).
    mov rax, qword [r12 + HDR_CLAIM_SEQ]
    cmp r13, rax
    jge .not_ready

    ; 2. O(1) slot offset from the topic's own geometry.
    mov rcx, [r12 + HDR_MAX_MSGS]
    test rcx, rcx
    jz .not_ready
    mov rax, r13
    test dword [r12 + HDR_FLAGS], FLAG_RETENTION_GROW
    jnz .consume_linear
    xor edx, edx
    div rcx
    mov rax, rdx
.consume_linear:
    mul qword [r12 + HDR_MSG_SIZE]
    add rax, TOPIC_HEADER_SIZE
    lea r9, [r12 + rax]

    ; 3. Status + sequence validation (torn-read guard).
    cmp byte [r9], 2
    jne .not_ready
    lfence
    mov rcx, qword [r9 + 1]
    cmp rcx, r13
    jne .not_ready

    ; 4. Key extraction at +73.
    test rbx, rbx
    jz .extract_payload
    lea rsi, [r9 + SLOT_PREAMBLE_SIZE]
    mov rdi, rbx
    mov rcx, [r12 + HDR_KEY_SIZE]
    test rcx, rcx
    jz .extract_payload
    cld
    rep movsb

    ; 5. Payload extraction at +73+key_size, exact PayloadLen.
.extract_payload:
    mov rax, [r12 + HDR_KEY_SIZE]
    lea rsi, [r9 + SLOT_PREAMBLE_SIZE + rax]

    mov edx, dword [r9 + SLOT_PAYLOAD_LEN_OFF]
    mov rax, [r12 + HDR_MSG_SIZE]
    sub rax, SLOT_PREAMBLE_SIZE
    sub rax, [r12 + HDR_KEY_SIZE]
    js .not_ready
    cmp rdx, rax
    ja .not_ready               ; Never serve a length past the slot

    mov rdi, r14
    mov rcx, r15
    cmp rcx, rdx
    cmova rcx, rdx              ; min(dest capacity, PayloadLen)
    mov r11, rcx
    cld
    rep movsb
    mov rax, r11
    jmp .exit

.not_ready:
    xor eax, eax
.exit:
    pop rbx
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

; -----------------------------------------------------------------------------
; locate_message: Validates a slot without copying (zero-copy sendfile path).
; Output: RAX = payload file offset, RDX = payload length (both 0 if not ready).
; -----------------------------------------------------------------------------
locate_message:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push rbx

    mov r12, rdi        ; base
    mov r13, rsi        ; expected sequence

    ; 1. Tail check.
    mov rax, qword [r12 + HDR_CLAIM_SEQ]
    cmp r13, rax
    jge .not_ready

    ; 2. O(1) slot offset from the topic's own geometry.
    mov rcx, [r12 + HDR_MAX_MSGS]
    test rcx, rcx
    jz .not_ready
    mov rax, r13
    test dword [r12 + HDR_FLAGS], FLAG_RETENTION_GROW
    jnz .locate_linear
    xor edx, edx
    div rcx
    mov rax, rdx
.locate_linear:
    mul qword [r12 + HDR_MSG_SIZE]
    add rax, TOPIC_HEADER_SIZE
    lea rbx, [r12 + rax]

    ; 3. Status + sequence validation.
    cmp byte [rbx], 2
    jne .not_ready
    lfence
    mov rcx, qword [rbx + 1]
    cmp rcx, r13
    jne .not_ready
    cmp byte [rbx], 2
    jne .not_ready

    ; 4. Payload offset and exact length.
    mov r8, [r12 + HDR_MSG_SIZE]
    sub r8, SLOT_PREAMBLE_SIZE
    sub r8, [r12 + HDR_KEY_SIZE]
    js .not_ready

    mov edx, dword [rbx + SLOT_PAYLOAD_LEN_OFF]
    cmp rdx, r8
    ja .not_ready               ; Never serve a length past the slot

    add rax, SLOT_PREAMBLE_SIZE
    add rax, [r12 + HDR_KEY_SIZE]
    jmp .exit

.not_ready:
    xor eax, eax
    xor edx, edx
.exit:
    pop rbx
    pop r13
    pop r12
    pop rbp
    ret
