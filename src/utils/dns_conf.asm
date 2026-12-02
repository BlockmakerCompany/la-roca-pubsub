; ==============================================================================
; FILE: dns_conf.asm
; MODULE: DNS Configuration Sources
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Resolves the DNS resolver address for the zero-libc discovery plane:
;   parses a dotted-quad literal and reads the first `nameserver` entry from
;   /etc/resolv.conf when no ROCK_DNS_SERVER override exists.
;
; INPUTS:
;   - parse_ipv4: RDI = dotted-quad string, RSI = 4-byte output buffer.
;   - read_resolv_nameserver: RDI = 4-byte output buffer.
;
; OUTPUTS & FLAGS:
;   - parse_ipv4: RAX = 1 on success (4 network-order bytes written), 0 on
;     malformed input.
;   - read_resolv_nameserver: RAX = 1 on success, 0 when the file is missing
;     or contains no nameserver directive.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL.
;   - Externs: None.
; ==============================================================================
%include "config.inc"

section .data
    resolv_path     db "/etc/resolv.conf", 0

section .bss
    resolv_buf      resb RESOLV_CONF_MAX

section .text
    global parse_ipv4
    global read_resolv_nameserver

; -----------------------------------------------------------------------------
; parse_ipv4: Dotted-quad -> 4 network-order bytes. Pure string work.
; -----------------------------------------------------------------------------
parse_ipv4:
    xor r8, r8                  ; octet accumulator
    xor r9, r9                  ; octet index
    xor r10, r10                ; digits seen in current octet
.octet_loop:
    movzx eax, byte [rdi]
    cmp al, '0'
    jb .octet_end
    cmp al, '9'
    ja .octet_end
    ; Accumulator bound: an octet can never exceed 255.
    mov rcx, r8
    imul rcx, rcx, 10
    cmp rcx, 2560               ; 256 * 10: next shift would overflow
    jae .fail
    movzx eax, al
    sub eax, '0'
    lea r8, [rcx + rax]
    inc r10
    inc rdi
    cmp r10, 4
    ja .fail
    jmp .octet_loop

.octet_end:
    test r10, r10
    jz .fail                    ; empty octet ("1..2")
    cmp r8, 255
    ja .fail
    mov [rsi + r9], r8b
    inc r9
    xor r8, r8
    xor r10, r10

    cmp r9, 4
    je .check_end
    cmp byte [rdi], '.'
    jne .fail
    inc rdi
    jmp .octet_loop

.check_end:
    cmp byte [rdi], 0
    jne .fail
    mov eax, 1
    ret

.fail:
    xor eax, eax
    ret

; -----------------------------------------------------------------------------
; read_resolv_nameserver: First nameserver of /etc/resolv.conf.
; -----------------------------------------------------------------------------
read_resolv_nameserver:
    push rbp
    mov rbp, rsp
    push r12
    push r13

    mov r12, rdi                ; output buffer
    SYSCALL SYS_OPEN, resolv_path, O_RDONLY, 0
    test rax, rax
    js .fail
    mov r13, rax

    DO_SYS_READ r13, resolv_buf, RESOLV_CONF_MAX - 1
    mov rdx, rax                ; bytes read
    DO_SYS_CLOSE r13
    test rdx, rdx
    jle .fail
    mov byte [resolv_buf + rdx], 0

    ; Scan for the literal "nameserver" followed by whitespace.
    xor rcx, rcx
.scan:
    lea rax, [rcx + 10]
    cmp rax, rdx
    ja .fail
    cmp byte [resolv_buf + rcx], 'n'
    jne .scan_next
    lea rdi, [resolv_buf + rcx]
    lea rsi, [kw_nameserver]
    mov r8, 10
.kw_loop:
    movzx eax, byte [rdi]
    cmp al, byte [rsi]
    jne .scan_next
    inc rdi
    inc rsi
    dec r8
    jnz .kw_loop
    ; Keyword matched: skip whitespace, then parse the address.
.skip_ws:
    movzx eax, byte [rdi]
    cmp al, ' '
    je .ws_next
    cmp al, 9
    je .ws_next
    jmp .got_addr
.ws_next:
    inc rdi
    jmp .skip_ws
.got_addr:
    mov rsi, r12
    call parse_ipv4
    test rax, rax
    jnz .ok
.scan_next:
    inc rcx
    jmp .scan

.ok:
    mov eax, 1
    pop r13
    pop r12
    pop rbp
    ret
.fail:
    xor eax, eax
    pop r13
    pop r12
    pop rbp
    ret

section .data
    kw_nameserver db "nameserver", 0
