; ==============================================================================
; FILE: crc32.asm
; MODULE: CRC32C Engine
; MODULE TYPE: Pure
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Castagnoli CRC32C with hardware dispatch (SSE4.2) and a branchless scalar
;   fallback, plus the Slot v2 checksum helper.
;
; INPUTS:
;   - crc32_update: RDI = raw CRC seed, RSI = buffer, RDX = length.
;   - crc32_compute: RDI = buffer, RSI = length.
;   - crc32_slot: RDI = slot, RSI = key_size, RDX = payload_len.
;
; OUTPUTS & FLAGS:
;   - crc32_update: EAX = raw CRC state (no final xor).
;   - crc32_compute / crc32_slot: EAX = finalized CRC32C.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: sse42_supported (globals.asm).
; ==============================================================================
%include "config.inc"

extern sse42_supported

section .text
    global crc32_update
    global crc32_compute
    global crc32_slot

%define CRC32C_POLY 0x82F63B78
%define CRC32C_SEED 0xFFFFFFFF

; -----------------------------------------------------------------------------
; crc32_update: Raw (unfinalized) CRC state over a buffer.
; Input:  RDI = raw CRC, RSI = buffer, RDX = length
; Output: EAX = raw CRC
; -----------------------------------------------------------------------------
crc32_update:
    mov eax, edi
    mov r8, rsi
    mov rcx, rdx
    cmp byte [sse42_supported], 1
    jne .scalar

.hw_qword:
    cmp rcx, 8
    jb .hw_tail
    crc32 rax, qword [r8]
    add r8, 8
    sub rcx, 8
    jmp .hw_qword
.hw_tail:
    test rcx, rcx
    jz .done
.hw_byte:
    crc32 eax, byte [r8]
    inc r8
    dec rcx
    jnz .hw_byte
    jmp .done

    ; Branchless Castagnoli bit loop (no data-dependent jumps).
.scalar:
    test rcx, rcx
    jz .done
.scalar_byte:
    movzx r9d, byte [r8]
    xor eax, r9d
    mov r10d, 8
.scalar_bit:
    mov r11d, eax
    and r11d, 1
    neg r11d                    ; 0 or 0xFFFFFFFF mask
    shr eax, 1
    and r11d, CRC32C_POLY
    xor eax, r11d
    dec r10d
    jnz .scalar_bit
    inc r8
    dec rcx
    jnz .scalar_byte
.done:
    mov eax, eax                ; zero-extend the 32-bit result
    ret

; -----------------------------------------------------------------------------
; crc32_compute: One-shot finalized CRC32C.
; Input:  RDI = buffer, RSI = length
; Output: EAX = CRC32C (seed 0xFFFFFFFF, final not)
; -----------------------------------------------------------------------------
crc32_compute:
    sub rsp, 8
    mov rdx, rsi
    mov rsi, rdi
    mov edi, CRC32C_SEED
    call crc32_update
    add rsp, 8
    not eax
    ret

; -----------------------------------------------------------------------------
; crc32_slot: Slot v2 checksum.
; Input:  RDI = slot, RSI = key_size, RDX = payload_len
; Output: EAX = CRC32C over [Seq..PayloadLen] + Key + Payload
; -----------------------------------------------------------------------------
crc32_slot:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14

    mov rbx, rdi                ; slot
    mov r12, rsi                ; key_size
    mov r13, rdx                ; payload_len
    lea r14, [r12 + r13]         ; key + payload bytes

    mov edi, CRC32C_SEED
    lea rsi, [rbx + SLOT_SEQ_OFF]
    mov edx, SLOT_CRC32C_OFF - SLOT_SEQ_OFF
    call crc32_update

    mov edi, eax
    lea rsi, [rbx + SLOT_PREAMBLE_SIZE]
    mov rdx, r14
    call crc32_update

    not eax
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
