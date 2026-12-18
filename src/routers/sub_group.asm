; ==============================================================================
; FILE: sub_group.asm
; MODULE: X-Roca-Group Header Capture
; MODULE TYPE: Pure
; SUBSYSTEM: routers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Scans a bounded HTTP request preamble for `X-Roca-Group: <G>` and returns
;   the consumer group id. Pure: no syscalls, no global state.
;
; INPUTS:
;   - RDI: Request buffer pointer.
;   - RSI: Maximum bytes that may be read from the buffer.
;
; OUTPUTS & FLAGS:
;   - RAX: 0..511 (GROUP_MAX) when valid, -1 when the header is absent,
;          -2 when it is present but malformed or out of range.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: No external CALL, stack alignment not required.
;   - Externs: None.
; ==============================================================================
%include "config.inc"

%define GROUP_HDR_LEN 13        ; strlen("x-roca-group:")

section .text
    global capture_roca_group

; -----------------------------------------------------------------------------
; capture_roca_group: bounded, case-insensitive group header parser.
; -----------------------------------------------------------------------------
capture_roca_group:
    push rbx
    push r12
    push r13
    mov r12, rdi                ; R12 = request buffer
    mov r13, rsi                ; R13 = scan bound
    xor rbx, rbx                ; RBX = current byte offset

.scan:
    mov rax, r13
    sub rax, rbx
    cmp rax, GROUP_HDR_LEN
    jb .absent                  ; Not enough bytes left for a full header
    lea r8, [r12 + rbx]
    cmp dword [r8], 0x0A0D0A0D   ; End of preamble: no group header
    je .absent
    xor rcx, rcx
    lea r9, [rel group_prefix]
.compare:
    mov al, [r8 + rcx]
    mov dl, [r9 + rcx]
    or al, 0x20                 ; ASCII case fold: 'X' == 'x'
    cmp al, dl
    jne .next
    inc rcx
    cmp rcx, GROUP_HDR_LEN
    jb .compare
    lea rsi, [rbx + GROUP_HDR_LEN]
    call .parse_value
    jmp .done

.next:
    inc rbx
    jmp .scan

.absent:
    mov rax, -1
    jmp .done

; -----------------------------------------------------------------------------
; .parse_value: parses the decimal group id after the colon.
; Input: RSI = offset of the first value byte. Output: RAX = group | -2.
; -----------------------------------------------------------------------------
.parse_value:
.skip_ws:
    mov rax, r13
    sub rax, rsi
    cmp rax, 1
    jb .bad
    movzx eax, byte [r12 + rsi]
    cmp al, ' '
    je .advance
    cmp al, 9
    jne .digits
.advance:
    inc rsi
    jmp .skip_ws
.digits:
    xor eax, eax                ; accumulator
    xor edx, edx                ; digit count
.digit_loop:
    mov r8, r13
    sub r8, rsi
    cmp r8, 1
    jb .bad
    movzx ecx, byte [r12 + rsi]
    cmp cl, '0'
    jb .end_digits
    cmp cl, '9'
    ja .end_digits
    imul eax, eax, 10
    sub ecx, '0'
    add eax, ecx
    cmp eax, GROUP_MAX
    ja .bad
    inc rsi
    inc rdx
    jmp .digit_loop
.end_digits:
    test rdx, rdx
    jz .bad                    ; No digits at all
    cmp cl, 13
    je .valid
    cmp cl, 10
    je .valid
    cmp cl, ' '
    je .valid
.bad:
    mov rax, -2
    ret
.valid:
    ret                        ; RAX already holds the group id

.done:
    pop r13
    pop r12
    pop rbx
    ret

section .data
    group_prefix db "x-roca-group:"
