; ==============================================================================
; FILE: dns_wire.asm
; MODULE: DNS Wire Format (Pure)
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Builds a minimal DNS A query (header + QNAME + QTYPE/QCLASS) and parses
;   bounded IPv4 answers from a response, skipping CNAME/AAAA records and
;   compression pointers. Zero syscalls, zero allocations: fully unit-testable.
;
; INPUTS:
;   - dns_build_query: RDI = dst buffer, RSI = dotted name, RDX = 16-bit ID.
;   - dns_parse_answers: RDI = response, RSI = response length,
;     RDX = out array (4 bytes per IPv4), RCX = max addresses.
;
; OUTPUTS & FLAGS:
;   - dns_build_query: RAX = query byte length, or 0 on oversized labels/name.
;   - dns_parse_answers: RAX = number of A records copied (<= RCX).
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

section .text
    global dns_build_query
    global dns_parse_answers

; -----------------------------------------------------------------------------
; dns_build_query: Craft "RD=1, QDCOUNT=1" A query for a dotted name.
; -----------------------------------------------------------------------------
dns_build_query:
    push rbp
    mov rbp, rsp
    push r12
    push r13

    mov r12, rdi                ; R12 = write cursor
    mov r13, rsi                ; R13 = name cursor

    ; --- 12-byte header: ID, RD=1, QDCOUNT=1, rest zero ---
    mov [r12 + 0], dx           ; transaction ID (byte order is not semantic)
    mov byte [r12 + 2], (DNS_FLAG_RD >> 8) & 0xFF
    mov byte [r12 + 3], DNS_FLAG_RD & 0xFF
    mov byte [r12 + 4], 0
    mov byte [r12 + 5], 1       ; QDCOUNT = 1
    xor eax, eax
    mov dword [r12 + 6], eax    ; ANCOUNT + NSCOUNT = 0
    mov word [r12 + 10], ax     ; ARCOUNT = 0
    add r12, DNS_HEADER_SIZE

    ; --- QNAME: length-prefixed labels, NUL terminated ---
.label_loop:
    xor rcx, rcx                ; label length
.count_label:
    movzx eax, byte [r13 + rcx]
    test al, al
    jz .label_done
    cmp al, '.'
    je .label_done
    inc rcx
    cmp rcx, DNS_NAME_LABEL_MAX + 1
    jb .count_label
    jmp .fail

.label_done:
    test rcx, rcx
    jz .name_end                ; empty label: end of name
    mov [r12], cl               ; length byte
    inc r12
    mov rax, rcx
    mov r10, r12
.copy_label:
    mov dl, byte [r13]
    mov [r10], dl
    inc r13
    inc r10
    dec rax
    jnz .copy_label
    mov r12, r10
    cmp byte [r13], '.'
    jne .check_name_end
    inc r13
.check_name_end:
    cmp byte [r13], 0
    jne .label_loop
    mov byte [r12], 0           ; root label
    inc r12
    jmp .query_tail

.name_end:
    mov byte [r12], 0           ; NUL label terminated the walk
    inc r12

.query_tail:
    ; QTYPE = A, QCLASS = IN (both big-endian)
    mov byte [r12 + 0], 0
    mov byte [r12 + 1], DNS_TYPE_A
    mov byte [r12 + 2], 0
    mov byte [r12 + 3], 1
    add r12, 4

    ; Size guard: bounded to DNS_QUERY_MAX bytes.
    mov rax, r12
    sub rax, rdi
    cmp rax, DNS_QUERY_MAX
    ja .fail
    jmp .exit

.fail:
    xor eax, eax
.exit:
    pop r13
    pop r12
    pop rbp
    ret

; -----------------------------------------------------------------------------
; dns_parse_answers: Extract up to RCX IPv4 A records from a DNS response.
; -----------------------------------------------------------------------------
dns_parse_answers:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                ; response base
    mov r13, rsi                ; response length
    mov r14, rdx                ; output cursor
    mov r15, rcx                ; remaining capacity

    cmp r13, DNS_HEADER_SIZE
    jb .done
    mov r8, DNS_HEADER_SIZE

    ; Skip the single question (QNAME + QTYPE + QCLASS).
    call skip_name_internal
    add r8, 4
    cmp r8, r13
    jae .done

    movzx eax, byte [r12 + 7]   ; ANCOUNT low byte (BE16 at +6)
    test eax, eax
    jz .done

.answer_loop:
    test r15, r15
    jz .done
    call skip_name_internal
    ; Fixed RR part must fit: TYPE/CLASS/TTL/RDLENGTH + RDATA.
    lea r9, [r8 + DNS_RR_FIXED]
    cmp r9, r13
    jae .done
    movzx eax, byte [r12 + r8 + 1]  ; TYPE low byte (BE16): A == 1
    movzx ecx, byte [r12 + r8 + 9]  ; RDLENGTH low byte
    add r9, rcx                     ; end of RDATA (0-length RRs fall through)
    cmp r9, r13
    ja .done
    cmp eax, DNS_TYPE_A
    jne .next_rr
    cmp cx, 4
    jne .next_rr
    mov eax, dword [r12 + r8 + DNS_RR_FIXED]
    mov [r14], eax
    add r14, 4
    dec r15
.next_rr:
    movzx ecx, byte [r12 + r8 + 9]
    add r8, DNS_RR_FIXED
    add r8, rcx
    test r15, r15
    jnz .answer_loop
.done:
    mov rax, r14
    sub rax, rdx
    shr rax, 2                  ; bytes -> record count
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret

; -----------------------------------------------------------------------------
; skip_name_internal: Advances R8 past a (possibly compressed) RR name.
; -----------------------------------------------------------------------------
skip_name_internal:
.name_loop:
    cmp r8, r13
    jae .name_done              ; truncated: caller re-checks bounds
    movzx eax, byte [r12 + r8]
    test al, al
    jz .name_root
    test al, 0xC0
    jz .name_plain
    add r8, 2                   ; compression pointer: name ends here
    ret
.name_plain:
    add r8, rax
    inc r8
    jmp .name_loop
.name_root:
    inc r8
.name_done:
    ret
