; ==============================================================================
; FILE: ipv4_parse.asm
; MODULE: Dotted-Quad to Network-Order IPv4
; MODULE TYPE: Pure
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Converts "a.b.c.d" into the little-endian dword whose in-memory bytes are
;   the network-order address. Malformed input falls back to 127.0.0.1.
;
; INPUTS:
;   - RDI = NUL-terminated dotted-quad string.
;
; OUTPUTS & FLAGS:
;   - EAX = network-order IPv4 as a little-endian dword.
;   - FLAGS: undefined / clobbered.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, R8, R9, RDI.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, RSP is never modified.
;   - Externs: None.
; ==============================================================================
%include "config.inc"

section .text
    global grid_parse_ipv4

; -----------------------------------------------------------------------------
; grid_parse_ipv4: dotted quad -> network-order dword.
; -----------------------------------------------------------------------------
grid_parse_ipv4:
    xor r8d, r8d                ; big-endian accumulator
    xor ecx, ecx               ; octet count
    xor edx, edx               ; current octet value
    xor r9d, r9d               ; digits in the current octet
.loop:
    movzx eax, byte [rdi]
    test al, al
    jz .last
    cmp al, '0'
    jb .separator
    cmp al, '9'
    ja .separator
    imul edx, edx, 10
    sub eax, '0'
    add edx, eax
    inc r9d
    inc rdi
    jmp .loop
.separator:
    cmp al, '.'
    jne .bad
    test r9d, r9d
    jz .bad                    ; Empty octet ("10..30.40")
    cmp edx, 255
    ja .bad
    shl r8d, 8
    or r8d, edx
    xor edx, edx
    xor r9d, r9d
    inc ecx
    inc rdi
    cmp ecx, 3
    jbe .loop
    jmp .bad                   ; More than four octets
.last:
    cmp ecx, 3
    jne .bad
    test r9d, r9d
    jz .bad
    cmp edx, 255
    ja .bad
    shl r8d, 8
    or r8d, edx
    bswap r8d                  ; big-endian octets -> little-endian dword
    mov eax, r8d
    ret
.bad:
    mov eax, IPV4_LOOPBACK_BE
    ret
