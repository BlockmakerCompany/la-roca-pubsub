; ==============================================================================
; FILE: route_api.asm
; MODULE: HTTP Dispatcher
; SUBSYSTEM: routers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Delegates pure L7 parsing to parse_http_request, then dispatches to the
;   topic handlers or to the v1.5.0 grid handlers (/meta and 307 redirects).
;
; INPUT REGISTERS / STACK:
;   - RDI: Client socket file descriptor.
;   - RSI: Raw HTTP request buffer.
;   - RDX: Bytes read.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 1 = reactor still owns the FD; 0 = handler already closed it.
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
;   parse_http_request, is_foreign_key, handle_* and handle_redirect.
; ==============================================================================
%include "config.inc"

extern handle_live
extern handle_stats
extern handle_state
extern handle_pub
extern handle_sub
extern handle_batch
extern handle_mpub
extern handle_meta
extern handle_redirect
extern handle_ready
extern parse_http_request
extern is_foreign_key

; First 8 request bytes little-endian for "GET /rea" (Story 1.11 L1 match).
%define GET_READY_MASK 0x6165722F20544547

section .data
    res_400_bad_topic db "HTTP/1.1 400 Bad Request", 13, 10
                      db "Content-Length: 26", 13, 10, 13, 10
                      db "Error: Topic name too long"
    res_400_len       equ $ - res_400_bad_topic

    res_400_generic   db "HTTP/1.1 400 Bad Request", 13, 10
                      db "Content-Length: 0", 13, 10, 13, 10
    res_400_gen_len   equ $ - res_400_generic

section .text
    global route_api

; -----------------------------------------------------------------------------
; route_api: Main network-facing dispatcher.
; -----------------------------------------------------------------------------
route_api:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    sub rsp, 8

    mov r12, rdi                ; client FD
    mov r13, rsi                ; request buffer
    mov r14, rdx                ; bytes read

    ; --- READY PROBE L1 FAST PATH (Story 1.11) ---
    ; 8-byte compare before the parser: readiness must stay branch-cheap.
    mov r8, qword [r13]
    movabs r9, GET_READY_MASK   ; cmp r64,imm32 truncates: movabs is mandatory
    cmp r8, r9
    jne .full_parse
    cmp byte [r13 + 8], 'd'     ; "/rea" + "d": full "/ready", not "/readx"
    jne .full_parse
    mov rdi, r12
    call handle_ready
    jmp .handled_closed

.full_parse:
    mov rdi, r13
    mov rsi, r14
    call parse_http_request

    cmp rax, ROUTE_META
    je .call_meta
    cmp rax, ROUTE_LIVE
    je .call_live
    cmp rax, ROUTE_STATS
    je .call_stats
    cmp rax, ROUTE_STATE
    je .call_state
    cmp rax, ROUTE_SUB
    je .check_sub
    cmp rax, ROUTE_BATCH
    je .call_batch
    cmp rax, ROUTE_PUB
    je .check_pub
    cmp rax, ROUTE_MPUB
    je .call_mpub
    cmp rax, ROUTE_BAD_TOPIC
    je .send_400_error
    jmp .not_handled

; -----------------------------------------------------------------------------
; 307 FALLBACK: only pub/sub requests may target a foreign partition.
; -----------------------------------------------------------------------------
.check_sub:
    mov rdi, r13
    mov rsi, r14
    call is_foreign_key
    test rax, rax
    jnz .call_redirect
    jmp .call_sub

.check_pub:
    mov rdi, r13
    mov rsi, r14
    call is_foreign_key
    test rax, rax
    jnz .call_redirect
    jmp .call_pub

.call_redirect:
    mov rdi, r12
    mov rsi, r13
    mov rdx, r14
    call handle_redirect
    jmp .handled_closed

; -----------------------------------------------------------------------------
; HANDLERS
; -----------------------------------------------------------------------------
.call_meta:
    mov rdi, r12
    call handle_meta
    jmp .handled_closed

.send_400_error:
    ; A malformed topic can still carry a foreign partition key. Redirecting
    ; before rejecting lets the 414 overflow guard run in handle_redirect.
    mov rdi, r13
    mov rsi, r14
    call is_foreign_key
    test rax, rax
    jnz .call_redirect
    mov rdi, r12
    DO_SYS_WRITE rdi, res_400_bad_topic, res_400_len
    jmp .handled

.call_live:
    mov rdi, r12
    mov rsi, r13
    call handle_live
    jmp .handled
.call_stats:
    mov rdi, r12
    mov rsi, r13
    call handle_stats
    jmp .handled
.call_state:
    mov rdi, r12
    mov rsi, r13
    call handle_state
    jmp .handled
.call_sub:
    mov rdi, r12
    mov rsi, r13
    call handle_sub
    jmp .handled
.call_pub:
    mov rdi, r12
    mov rsi, r13
    call handle_pub
    jmp .handled
.call_batch:
    mov rdi, r12
    mov rsi, r13
    call handle_batch
    jmp .handled
.call_mpub:
    mov rdi, r12
    mov rsi, r13
    call handle_mpub
    jmp .handled

.not_handled:
    mov rdi, r13
    mov rsi, r14
    call is_foreign_key
    test rax, rax
    jnz .call_redirect
    mov rdi, r12
    DO_SYS_WRITE rdi, res_400_generic, res_400_gen_len
    jmp .handled

.handled_closed:
    xor eax, eax
    jmp .exit
.handled:
    mov rax, 1
.exit:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
