; ==============================================================================
; FILE: trace_context.asm
; MODULE: W3C Trace Context
; MODULE TYPE: Pure
; SUBSYSTEM: routers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Captures a well-formed 55-byte W3C traceparent from an HTTP header block
;   and stamps it into a Slot v2 preamble, keeping /mpub's AVX2 loop untouched.
;
; INPUTS:
;   - capture_traceparent: RDI = request start, RSI = body pointer.
;   - write_trace_meta: RDI = slot + SLOT_HAS_TRACE_OFF.
;
; OUTPUTS & FLAGS:
;   - req_traceparent_ptr = 55-byte value pointer, or 0 when absent/malformed.
;   - FLAGS: undefined / clobbered.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routines, RSP is never modified.
;   - Externs: req_traceparent_ptr (globals.asm).
; ==============================================================================
%include "config.inc"

extern req_traceparent_ptr

; "traceparent:" folded to lowercase is 12 bytes: qword + dword.
%define TRACEPARENT_NAME_SIZE 12
%define CASE_FOLD_MASK       0x2020202020202020
%define CASE_FOLD_MASK32     0x20202020
%define TRACEPARENT_NAME_LO  0x7261706563617274  ; "tracepar"
%define TRACEPARENT_NAME_HI  0x3A746E65          ; "ent:"
%define TRACEPARENT_DASH_A   2
%define TRACEPARENT_DASH_B   35
%define TRACEPARENT_DASH_C   52
%define CHAR_CR              13
%define CHAR_LF              10
%define CHAR_TAB             9

section .text
    global capture_traceparent
    global write_trace_meta

; -----------------------------------------------------------------------------
; capture_traceparent: bounded, case-insensitive traceparent capture.
; The 55-byte value must be terminated by CR/LF before the body pointer and
; carry '-' at offsets 2, 35 and 52 (00-<32hex>-<16hex>-<2hex>). Anything
; malformed is silently ignored: req_traceparent_ptr stays 0.
; -----------------------------------------------------------------------------
capture_traceparent:
    mov qword [rel req_traceparent_ptr], 0

.scan:
    lea r9, [rdi + TRACEPARENT_NAME_SIZE]
    cmp r9, rsi
    ja .done                    ; fewer than 12 header bytes remain

    mov rax, qword [rdi]
    mov r10, CASE_FOLD_MASK
    or rax, r10
    mov r10, TRACEPARENT_NAME_LO
    cmp rax, r10
    jne .next_char
    mov eax, dword [rdi + 8]
    or eax, CASE_FOLD_MASK32
    cmp eax, TRACEPARENT_NAME_HI
    jne .next_char

    lea rdx, [rdi + TRACEPARENT_NAME_SIZE]
.skip_ws:
    cmp rdx, rsi
    jae .next_char
    mov al, byte [rdx]
    cmp al, ' '
    je .advance_ws
    cmp al, CHAR_TAB
    jne .check_bounds
.advance_ws:
    inc rdx
    jmp .skip_ws

.check_bounds:
    lea rax, [rdx + TRACEPARENT_SIZE]
    cmp rax, rsi
    jae .next_char              ; no room for the 55-byte value + terminator

    mov al, byte [rax]
    cmp al, CHAR_CR
    je .check_last_byte
    cmp al, CHAR_LF
    jne .next_char
.check_last_byte:
    mov al, byte [rdx + TRACEPARENT_SIZE - 1]
    cmp al, CHAR_CR
    je .next_char               ; 54-byte value: the CRLF pair starts early
    cmp al, CHAR_LF
    je .next_char

    cmp byte [rdx + TRACEPARENT_DASH_A], '-'
    jne .next_char
    cmp byte [rdx + TRACEPARENT_DASH_B], '-'
    jne .next_char
    cmp byte [rdx + TRACEPARENT_DASH_C], '-'
    jne .next_char

    mov qword [rel req_traceparent_ptr], rdx
    ret

.next_char:
    inc rdi
    jmp .scan

.done:
    ret

; -----------------------------------------------------------------------------
; write_trace_meta: stamps HasTrace/Traceparent into a Slot v2 preamble.
; Input: RDI = slot + SLOT_HAS_TRACE_OFF
; -----------------------------------------------------------------------------
write_trace_meta:
    mov rsi, [rel req_traceparent_ptr]
    test rsi, rsi
    jz .no_trace
    mov byte [rdi], 1
    inc rdi                     ; -> SLOT_TRACEPARENT_OFF
    mov rcx, TRACEPARENT_SIZE
    cld
    rep movsb
    ret
.no_trace:
    mov byte [rdi], 0
    inc rdi
    mov rcx, TRACEPARENT_SIZE
    xor eax, eax
    cld
    rep stosb
    ret
