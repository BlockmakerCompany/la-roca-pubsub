; ==============================================================================
; FILE: itoa.asm
; MODULE: Zero-Allocation Integer Formatting
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Converts unsigned 32-bit integers to ASCII directly into a caller-owned
;   buffer. No heap, no libc, no temporary allocations.
;
; INPUT REGISTERS / STACK:
;   - EAX: Value to format (uint32).
;   - RDI: Destination buffer pointer.
;
; OUTPUT REGISTERS & FLAGS:
;   - RDI: Advanced past the last written byte.
;   - FLAGS: Standard arithmetic flags.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, R8, R9, R10.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: No external calls; internal 32-byte scratch frame.
;
; DEPENDENCIES / EXTERNS:
;   None.
; ==============================================================================

section .text
    global u32_itoa
    global u32_itoa_fixed4

; -----------------------------------------------------------------------------
; u32_itoa: Writes the minimal decimal representation of EAX at [RDI].
; -----------------------------------------------------------------------------
u32_itoa:
    push rbx
    push rbp
    mov rbp, rsp
    sub rsp, 32                 ; scratch digits, built backwards

    mov rbx, 10
    lea r9, [rbp - 1]
.digit_loop:
    xor edx, edx
    div rbx
    add dl, '0'
    dec r9
    mov byte [r9], dl
    test rax, rax
    jnz .digit_loop

    lea r10, [rbp - 1]
.copy_loop:
    cmp r9, r10
    jae .done
    mov al, byte [r9]
    mov byte [rdi], al
    inc r9
    inc rdi
    jmp .copy_loop
.done:
    add rsp, 32
    pop rbp
    pop rbx
    ret

; -----------------------------------------------------------------------------
; u32_itoa_fixed4: Writes exactly four zero-padded decimal digits.
; Input value is clamped to 9999 so the /meta Content-Length placeholder can
; be overwritten in place without shifting the header.
; -----------------------------------------------------------------------------
u32_itoa_fixed4:
    cmp eax, 9999
    jbe .value_ok
    mov eax, 9999
.value_ok:
    mov r8d, eax
    mov r9d, 1000
.digit_loop:
    mov eax, r8d
    xor edx, edx
    div r9d
    add al, '0'
    mov byte [rdi], al
    inc rdi
    mov r8d, edx

    mov eax, r9d
    xor edx, edx
    mov ecx, 10
    div ecx
    mov r9d, eax
    test r9d, r9d
    jnz .digit_loop
    ret
