; ==============================================================================
; FILE: handle_redirect.asm
; MODULE: 307 Temporary Redirect Handler
; SUBSYSTEM: handlers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Builds a zero-allocation 307 redirect for requests whose routing key is
;   owned by a foreign node. The Location header is concatenated in a bounded
;   .bss scratchpad; oversized URIs are rejected with 414 before any overflow.
;
; INPUT REGISTERS / STACK:
;   - RDI: Client socket file descriptor.
;   - RSI: Raw HTTP request buffer.
;   - RDX: Bytes read.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 0 (handler closed the socket).
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: Std frame; all writes are bounded.
;
; DEPENDENCIES / EXTERNS:
;   redirect_ip, redirect_ip_len, redirect_port, redirect_port_len,
;   find_foreign_owner, format_node_ip (Story 1.9 live-topology Location).
; ==============================================================================
%include "config.inc"

extern redirect_ip
extern redirect_ip_len
extern redirect_port
extern redirect_port_len
extern concrete_grid_select_owner
extern format_node_ip
extern str_dp_port

section .data
    res_307_head db "HTTP/1.1 307 Temporary Redirect", 13, 10
                 db "Location: http://"
    res_307_head_l equ $ - res_307_head
    res_307_tail db 13, 10
                 db "Content-Length: 0", 13, 10
                 db "Connection: close", 13, 10, 13, 10
    res_307_tail_l equ $ - res_307_tail
    res_colon    db ":"

    res_414      db "HTTP/1.1 414 URI Too Long", 13, 10
                 db "Content-Length: 0", 13, 10, 13, 10
    res_414_l    equ $ - res_414

    res_400      db "HTTP/1.1 400 Bad Request", 13, 10
                 db "Content-Length: 0", 13, 10, 13, 10
    res_400_l    equ $ - res_400

section .bss
    redirect_tx_buf resb REDIRECT_TX_SIZE
    owner_ip_buf    resb 16              ; dotted quad of the live owner
    loc_ip_ptr      resq 1
    loc_ip_len      resq 1
    loc_port_ptr    resq 1
    loc_port_len    resq 1

section .text
    global handle_redirect

; -----------------------------------------------------------------------------
; handle_redirect: Assembles and transmits the 307 response.
; -----------------------------------------------------------------------------
handle_redirect:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                  ; 16-byte call alignment

    mov r12, rdi                ; client FD
    mov r13, rsi                ; request buffer
    mov r14, rdx                ; bytes read

    ; 1. Locate the URI after the request-line method.
    mov r15, r13
    mov rbx, r14
.find_method_end:
    test rbx, rbx
    jz .bad_request
    cmp byte [r15], ' '
    je .uri_start
    inc r15
    dec rbx
    jmp .find_method_end

.uri_start:
    inc r15                     ; first URI byte
    dec rbx
    mov r14, r15                ; r14 = URI start
    xor r10, r10                ; r10 = URI length
.uri_scan:
    cmp r10, rbx
    jae .uri_ready
    mov al, byte [r15 + r10]
    cmp al, ' '
    je .uri_ready
    cmp al, 13
    je .uri_ready
    cmp al, 10
    je .uri_ready
    inc r10
    jmp .uri_scan

.uri_ready:
    cmp r10, REDIRECT_MAX_URI
    ja .uri_too_long

    ; 2. Resolve the Location target from the live topology (Story 1.9),
    ;    Grid-aware when Epic 5 is active (skips DRAINING/PRESSURE peers).
    call concrete_grid_select_owner
    cmp rax, -1
    je .static_target
    mov rdi, rax
    lea rsi, [owner_ip_buf]
    call format_node_ip
    test rax, rax
    jz .static_target
    lea rcx, [owner_ip_buf]
    mov [loc_ip_ptr], rcx
    mov [loc_ip_len], rax
    lea rcx, [str_dp_port]
    mov [loc_port_ptr], rcx
    mov qword [loc_port_len], DATA_PLANE_PORT_STR_L
    jmp .assemble

.static_target:
    lea rcx, [redirect_ip]
    mov [loc_ip_ptr], rcx
    mov rcx, [redirect_ip_len]
    mov [loc_ip_len], rcx
    lea rcx, [redirect_port]
    mov [loc_port_ptr], rcx
    mov rcx, [redirect_port_len]
    mov [loc_port_len], rcx

.assemble:
    ; 3. Assemble HTTP/1.1 307 + Location + original URI.
    lea rdi, [redirect_tx_buf]

    lea rsi, [res_307_head]
    mov rcx, res_307_head_l
    cld
    rep movsb

    mov rsi, [loc_ip_ptr]
    mov rcx, [loc_ip_len]
    rep movsb

    lea rsi, [res_colon]
    mov rcx, 1
    rep movsb

    mov rsi, [loc_port_ptr]
    mov rcx, [loc_port_len]
    rep movsb

    lea rsi, [r14]
    mov rcx, r10
    rep movsb

    lea rsi, [res_307_tail]
    mov rcx, res_307_tail_l
    rep movsb

    ; 3. Flush and close.
    mov rdx, rdi
    lea rsi, [redirect_tx_buf]
    sub rdx, rsi
    mov rax, SYS_WRITE
    mov rdi, r12
    syscall
    jmp .close_socket

.uri_too_long:
    mov rax, SYS_WRITE
    mov rdi, r12
    lea rsi, [res_414]
    mov rdx, res_414_l
    syscall
    jmp .close_socket

.bad_request:
    mov rax, SYS_WRITE
    mov rdi, r12
    lea rsi, [res_400]
    mov rdx, res_400_l
    syscall

.close_socket:
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
    xor rax, rax
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
