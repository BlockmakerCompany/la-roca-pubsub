; ==============================================================================
; FILE: concrete_egress.asm
; MODULE: Concrete Egress (Stream -> State)
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Materializes a published payload into a Concrete SHM block (and the local
;   anti-echo shadow), marks the dirty bitmap and fires the 1-byte UDP wake-up
;   to 127.0.0.1:(CONCRETE_PORT + 1) without ever blocking the HTTP response.
; INPUTS:
;   - concrete_egress: RDI = payload pointer, RSI = payload length; init: none.
; OUTPUTS & FLAGS:
;   - concrete_egress: None (fast no-op unless enabled and block 1..63).
;   - concrete_egress_init: RAX = 1 on success, 0 when the socket fails.
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RDX, R10, R11. FLAGS.
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15. Also RCX, R8, R9 by convenience so /mpub's loop
;   bookkeeping survives the call.
; STACK & DEPENDENCIES:
;   - Alignment: no nested CALL; RSP balanced before RET.
;   - Externs: concrete_enabled, concrete_shm_base, concrete_shadow_slab,
;     concrete_wake_fd, concrete_wake_addr, concrete_port, req_concrete_block.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_app_max_block
extern concrete_shm_base
extern concrete_shadow_slab
extern concrete_wake_fd
extern concrete_wake_addr
extern concrete_port
extern req_concrete_block

%define AF_INET            2
%define MSG_DONTWAIT_FLAG  0x40
%define BLOCK_SHIFT           6
%define SOCKADDR_IN_SIZE     16
%define LOOPBACK_ADDR 0x0100007F  ; 127.0.0.1 in network order

section .data
    wake_byte      db 1
    msg_wake_fail  db "ERROR: concrete wake-up socket unavailable", 10
    msg_wake_fail_l equ $ - msg_wake_fail

section .text
    global concrete_egress
    global concrete_egress_init

; concrete_egress: copy up to 64 payload bytes into the target block, mirror
; them in the shadow slab, sfence, lock bts the dirty bit and wake Concrete.
concrete_egress:
    push rcx                    ; Always preserve /mpub's loop bookkeeping
    cmp byte [rel concrete_enabled], 0
    je .done
    mov rcx, [rel req_concrete_block]
    movzx edx, byte [rel concrete_app_max_block]
    cmp rcx, rdx               ; unsigned: also rejects the -1 marker
    ja .done
    test rcx, rcx
    jz .done

    push r8
    push r9

    mov r8, [rel concrete_shm_base]
    mov rax, rcx
    shl rax, BLOCK_SHIFT
    lea rdx, [r8 + rax]         ; RDX = SHM block address
    mov r9, rax                ; R9 = block byte offset

    mov r10, rdi               ; R10 = payload source
    mov r11, rsi               ; R11 = payload length
    mov rdi, rdx
    mov rcx, CONCRETE_BLOCK_SIZE
    xor eax, eax
    cld
    rep stosb                  ; zero-pad the whole block

    cmp r11, CONCRETE_BLOCK_SIZE
    jbe .len_ok
    mov r11, CONCRETE_BLOCK_SIZE
.len_ok:
    mov rdi, rdx
    mov rsi, r10
    mov rcx, r11
    rep movsb                  ; clamped payload copy

    ; Mirror into the .bss shadow: the ingress scanner must not re-emit our
    ; own egress as an external state transition (deterministic anti-echo).
    mov rsi, rdx
    lea rdi, [rel concrete_shadow_slab]
    add rdi, r9
    mov rcx, CONCRETE_BLOCK_SIZE
    rep movsb

    sfence
    mov rcx, [rel req_concrete_block]
    lock bts qword [r8 + CONCRETE_DIRTY_OFF], rcx

    ; Non-blocking 1-byte wake-up: a missing Concrete sidecar never fails us.
    mov rax, SYS_SENDTO
    mov rdi, [rel concrete_wake_fd]
    lea rsi, [rel wake_byte]
    mov rdx, 1
    mov r10, MSG_DONTWAIT_FLAG
    lea r8, [rel concrete_wake_addr]
    mov r9, SOCKADDR_IN_SIZE
    syscall

    pop r9
    pop r8
.done:
    pop rcx
    ret

; concrete_egress_init: create the wake-up UDP socket and its sockaddr_in.
concrete_egress_init:
    push rbp
    mov rbp, rsp
    cmp byte [rel concrete_enabled], 0
    je .ok
    mov rax, SYS_SOCKET
    mov rdi, AF_INET
    mov rsi, SOCK_DGRAM
    xor edx, edx
    syscall
    test rax, rax
    js .fail
    mov [rel concrete_wake_fd], rax

    mov word [rel concrete_wake_addr], AF_INET
    mov rax, [rel concrete_port]
    inc rax                    ; wake-up lives at PORT + 1
    rol ax, 8                  ; host -> network byte order (16-bit port)
    mov word [rel concrete_wake_addr + 2], ax
    mov dword [rel concrete_wake_addr + 4], LOOPBACK_ADDR
    mov qword [rel concrete_wake_addr + 8], 0
.ok:
    mov rax, 1
    jmp .exit
.fail:
    DO_SYS_WRITE 2, msg_wake_fail, msg_wake_fail_l
    xor eax, eax
.exit:
    pop rbp
    ret
