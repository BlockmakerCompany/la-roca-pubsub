; ==============================================================================
; FILE: concrete_header.asm
; MODULE: Concrete Block Header Capture
; MODULE TYPE: Pure
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Bounded, case-insensitive capture of X-Concrete-Block: <1..63> from an
;   HTTP header block. Block 0 is reserved for Concrete engine metadata
;   (OFFSET_DIRTY), so it is rejected like any out-of-range or malformed value.
;
; INPUTS:
;   - RDI = request buffer start, RSI = body pointer (header block end).
;
; OUTPUTS & FLAGS:
;   - RAX = 0 absent/disabled, 1 valid, -1 invalid (caller answers 400).
;   - req_concrete_block = 0, 1..63, or -1 accordingly.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, RSP is never modified.
;   - Externs: concrete_enabled, req_concrete_block (globals.asm).
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_app_max_block
extern req_concrete_block

%define NAME_SIZE      17      ; "x-concrete-block:"
%define CASE_FOLD_MASK 0x2020202020202020
%define CHAR_CR        13
%define CHAR_LF        10
%define CHAR_TAB       9

section .text
    global capture_concrete_block

; -----------------------------------------------------------------------------
; capture_concrete_block: scan headers within [RDI, RSI).
; -----------------------------------------------------------------------------
capture_concrete_block:
    mov qword [rel req_concrete_block], 0
    cmp byte [rel concrete_enabled], 0
    je .absent

.scan:
    lea r9, [rdi + NAME_SIZE]
    cmp r9, rsi
    ja .absent                 ; fewer than 17 header bytes remain

    mov rax, qword [rdi]
    mov r10, CASE_FOLD_MASK
    or rax, r10
    mov r10, 'x-concre'
    cmp rax, r10
    jne .next_char
    mov rax, qword [rdi + 8]
    mov r10, CASE_FOLD_MASK
    or rax, r10
    mov r10, 'te-block'
    cmp rax, r10
    jne .next_char
    cmp byte [rdi + 16], ':'
    jne .next_char

    lea rdx, [rdi + NAME_SIZE]
.skip_ws:
    cmp rdx, rsi
    jae .invalid
    movzx eax, byte [rdx]
    cmp al, ' '
    je .advance_ws
    cmp al, CHAR_TAB
    jne .parse_digits
.advance_ws:
    inc rdx
    jmp .skip_ws

.parse_digits:
    xor ecx, ecx               ; decimal accumulator
    xor r8d, r8d               ; digit count
.digit_loop:
    cmp rdx, rsi
    jae .invalid
    movzx eax, byte [rdx]
    cmp al, '0'
    jb .end_digits
    cmp al, '9'
    ja .end_digits
    imul rcx, rcx, 10
    sub al, '0'
    movzx eax, al
    add rcx, rax
    inc r8d
    inc rdx
    jmp .digit_loop

.end_digits:
    test r8d, r8d
    jz .invalid                ; "X-Concrete-Block:" without a number
.skip_tail_ws:
    cmp rdx, rsi
    jae .invalid
    movzx eax, byte [rdx]
    cmp al, ' '
    jne .check_terminator
    inc rdx
    jmp .skip_tail_ws
.check_terminator:
    cmp al, CHAR_CR
    je .check_range
    cmp al, CHAR_LF
    jne .invalid               ; trailing garbage after the number
.check_range:
    cmp rcx, 1                 ; Block 0 is the Concrete metadata guillotine
    jb .invalid
    movzx r8d, byte [rel concrete_app_max_block]
    cmp rcx, r8                ; Grid reserves 48..63: never spoofable over HTTP
    ja .invalid
    mov qword [rel req_concrete_block], rcx
    mov rax, 1
    ret

.next_char:
    inc rdi
    jmp .scan

.invalid:
    mov qword [rel req_concrete_block], -1
    mov rax, -1
    ret
.absent:
    xor eax, eax
    ret
