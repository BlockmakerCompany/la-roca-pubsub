; ==============================================================================
; FILE: peer_parse.asm
; MODULE: Peer List Parser
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Parses ROCK_PEERS ("ip[:port],ip[:port],...") into a fixed array of
;   sockaddr_in structures. No heap, no DNS, no libc.
;
; INPUT REGISTERS / STACK:
;   - RSI: Pointer to the ROCK_PEERS string (or NULL/empty).
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: Number of parsed peers.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: Std frame; no external calls.
;
; DEPENDENCIES / EXTERNS:
;   peer_addrs, peer_count, gossip_port.
; ==============================================================================
%include "config.inc"

extern peer_addrs
extern peer_count
extern gossip_port

section .text
    global parse_peer_list

; -----------------------------------------------------------------------------
; parse_peer_list: Tokenizes the peer string into sockaddr_in records.
; -----------------------------------------------------------------------------
parse_peer_list:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rsi                ; cursor
    xor r13, r13                ; peer index

.next_peer:
    cmp r13, MAX_PEERS
    jae .store_count
    cmp byte [r12], 0
    je .store_count

    mov r14, r12                ; token start
    xor r15, r15                ; colon pointer

.find_sep:
    mov al, byte [r12]
    test al, al
    jz .end_token
    cmp al, ','
    je .end_token
    cmp al, ':'
    je .found_colon
    inc r12
    jmp .find_sep

.found_colon:
    mov r15, r12
    inc r12
    jmp .find_sep

.end_token:
    mov rsi, r14                ; IP start
    mov rdi, r12                ; IP end (whole token by default)
    test r15, r15
    jz .parse_ip
    mov rdi, r15                ; IP ends at ':'
.parse_ip:
    call parse_ipv4
    mov ebx, eax                ; EBX = network-order address bytes

    mov eax, dword [rel gossip_port]
    test r15, r15
    jz .port_ready
    lea rsi, [r15 + 1]
    mov rdi, r12
    call parse_port
.port_ready:
    mov r8d, eax                ; R8D = host-order port

    mov rax, r13
    shl rax, 4
    lea rdi, [peer_addrs + rax]
    mov word [rdi], AF_INET
    mov eax, r8d
    rol ax, 8                   ; host -> network byte order
    mov word [rdi + 2], ax
    mov dword [rdi + 4], ebx
    mov dword [rdi + 8], 0

    inc r13
    cmp byte [r12], ','
    jne .store_count
    inc r12
    jmp .next_peer

.store_count:
    mov qword [rel peer_count], r13
    mov rax, r13
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; parse_ipv4: Parses dotted-decimal IPv4 into little-endian memory order.
; Input: RSI=start, RDI=end. Output: EAX = address bytes (a | b<<8 | c<<16...).
; -----------------------------------------------------------------------------
parse_ipv4:
    xor eax, eax                ; accumulated address
    xor r8d, r8d                ; shift (0,8,16,24)
    xor ecx, ecx                ; current octet
.loop:
    cmp rsi, rdi
    jae .finish
    movzx edx, byte [rsi]
    inc rsi
    cmp dl, '.'
    je .push_octet
    cmp dl, '0'
    jb .loop
    cmp dl, '9'
    ja .loop
    sub dl, '0'
    imul ecx, ecx, 10
    movzx edx, dl
    add ecx, edx
    jmp .loop
.push_octet:
    mov r9d, ecx
    mov ecx, r8d
    shl r9d, cl
    or eax, r9d
    add r8d, 8
    xor ecx, ecx
    jmp .loop
.finish:
    mov r9d, ecx
    mov ecx, r8d
    shl r9d, cl
    or eax, r9d
    ret

; -----------------------------------------------------------------------------
; parse_port: Parses a decimal port. Input: RSI=start, RDI=end. Output: EAX.
; -----------------------------------------------------------------------------
parse_port:
    xor eax, eax
.loop:
    cmp rsi, rdi
    jae .done
    movzx edx, byte [rsi]
    inc rsi
    cmp dl, '0'
    jb .done
    cmp dl, '9'
    ja .done
    sub dl, '0'
    imul eax, eax, 10
    movzx edx, dl
    add eax, edx
    jmp .loop
.done:
    ret
