; ==============================================================================
; FILE: handle_state.asm
; MODULE: Concrete Direct State Handler
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: handlers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Serves GET /state/<1..63>: reads one Concrete SHM block and answers 64 raw
;   octets. Block 0 (engine metadata), out-of-range and non-numeric ids are 400;
;   a disabled bridge is 503.
;
; INPUTS:
;   - RDI = client socket file descriptor, RSI = request buffer pointer.
;
; OUTPUTS & FLAGS:
;   - None (void). The response is written; the reactor closes the socket.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: concrete_enabled, concrete_read_block.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_read_block

%define STATE_PATH_OFFSET  11       ; "GET /state/"
%define STATE_PAYLOAD_SIZE 64

section .data
    res_state_400   db "HTTP/1.1 400 Bad Request", 13, 10
                    db "Content-Length: 0", 13, 10, 13, 10
    res_state_400_l equ $ - res_state_400

    res_state_503   db "HTTP/1.1 503 Service Unavailable", 13, 10
                    db "Content-Length: 0", 13, 10, 13, 10
    res_state_503_l equ $ - res_state_503

    res_state_head  db "HTTP/1.1 200 OK", 13, 10
                    db "Content-Type: application/octet-stream", 13, 10
                    db "Content-Length: 64", 13, 10, 13, 10
    res_state_head_l equ $ - res_state_head

section .bss
    state_out resb res_state_head_l + STATE_PAYLOAD_SIZE

section .text
    global handle_state

; -----------------------------------------------------------------------------
; handle_state: GET /state/<block>
; -----------------------------------------------------------------------------
handle_state:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                ; Client socket
    mov r13, rsi                ; Request buffer

    cmp byte [rel concrete_enabled], 0
    je .send_503

    lea rsi, [r13 + STATE_PATH_OFFSET]
    xor r14, r14                ; Block id accumulator
    xor r15d, r15d              ; Digit count
.parse_block:
    movzx eax, byte [rsi]
    cmp al, ' '
    je .end_digits
    cmp al, '0'
    jb .send_400
    cmp al, '9'
    ja .send_400
    sub al, '0'
    imul r14, r14, 10
    movzx eax, al
    add r14, rax
    inc r15
    inc rsi
    jmp .parse_block
.end_digits:
    test r15, r15
    jz .send_400
    cmp r14, 1                  ; Block 0 holds Concrete engine metadata
    jb .send_400
    cmp r14, CONCRETE_MAX_BLOCK
    ja .send_400

    ; Assemble header + stabilized 64-byte block into one write buffer.
    lea rdi, [rel state_out]
    lea rsi, [rel res_state_head]
    mov rcx, res_state_head_l
    cld
    rep movsb
    lea rdi, [rel state_out + res_state_head_l]
    mov rsi, r14
    call concrete_read_block
    test rax, rax
    jz .send_503

    DO_SYS_WRITE r12, state_out, res_state_head_l + STATE_PAYLOAD_SIZE
    jmp .exit

.send_400:
    DO_SYS_WRITE r12, res_state_400, res_state_400_l
    jmp .exit
.send_503:
    DO_SYS_WRITE r12, res_state_503, res_state_503_l
.exit:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
