; ==============================================================================
; FILE: handle_meta.asm
; MODULE: GET /meta Handler
; SUBSYSTEM: handlers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Serves the live Distributed Grid topology. Builds the JSON in fixed .bss
;   memory, injects the exact Content-Length into a zero-padded placeholder and
;   closes the connection immediately after the write.
;
; INPUT REGISTERS / STACK:
;   - RDI: Client socket file descriptor.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 0 (the handler owns the close; the reactor must not close again).
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: 16-byte aligned before calls.
;
; DEPENDENCIES / EXTERNS:
;   build_meta_json, u32_itoa_fixed4, meta_body_buf.
; ==============================================================================
%include "config.inc"

extern build_meta_json
extern u32_itoa_fixed4
extern meta_body_buf

section .data
    res_meta_head:
        db "HTTP/1.1 200 OK", 13, 10
        db "Content-Type: application/json", 13, 10
        db "Content-Length: "
    res_meta_len_pos:
        db "0000"
        db 13, 10, 13, 10
    res_meta_head_l equ $ - res_meta_head
    META_LEN_OFFSET equ res_meta_len_pos - res_meta_head

section .bss
    meta_http_buf   resb HTTP_TX_SIZE

section .text
    global handle_meta

; -----------------------------------------------------------------------------
; handle_meta: Zero-allocation topology response.
; -----------------------------------------------------------------------------
handle_meta:
    push rbp
    mov rbp, rsp
    push r12
    push r13

    mov r12, rdi                ; client socket FD

    call build_meta_json
    mov r13, rax                ; exact JSON body length

    ; Copy the complete static header (placeholder included).
    lea rdi, [meta_http_buf]
    lea rsi, [res_meta_head]
    mov rcx, res_meta_head_l
    cld
    rep movsb

    ; Overwrite the four-space/zero placeholder in place.
    lea rdi, [meta_http_buf + META_LEN_OFFSET]
    mov eax, r13d
    call u32_itoa_fixed4

    ; Append the generated body after the header.
    lea rdi, [meta_http_buf + res_meta_head_l]
    lea rsi, [meta_body_buf]
    mov rcx, r13
    rep movsb

    ; Transmit and close: topology clients are intentionally short-lived.
    mov rax, SYS_WRITE
    mov rdi, r12
    lea rsi, [meta_http_buf]
    mov rdx, res_meta_head_l
    add rdx, r13
    syscall

    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall

    xor rax, rax                ; signal "already closed"
    pop r13
    pop r12
    pop rbp
    ret
