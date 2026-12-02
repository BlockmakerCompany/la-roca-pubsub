; ==============================================================================
; FILE: node_addrs.asm
; MODULE: Per-Node Address Registry
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Maintains node_addrs[MAX_NODES] of sockaddr_in indexed by node_id, fed by
;   the gossip RX source-address capture. Provides the foreign-partition owner
;   lookup for the dynamic 307 redirect and dotted-quad formatting of any
;   registry entry for /meta and Location assembly.
;
; INPUTS:
;   - find_foreign_owner: None (reads cluster_idx_ptr + self state).
;   - format_node_ip: RDI = node_id, RSI = output cursor.
;
; OUTPUTS & FLAGS:
;   - find_foreign_owner: RAX = lowest ALIVE foreign owner id, or -1 when
;     every ALIVE partition is locally owned (caller falls back to static).
;   - format_node_ip: RAX = bytes written (0 when the entry was never seen).
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL.
;   - Externs: cluster_idx_ptr, node_id, self_partitions.
; ==============================================================================
%include "config.inc"

extern cluster_idx_ptr
extern node_id
extern self_partitions

section .data
    global str_dp_port
    str_dp_port     db "8080"       ; data-plane port for Location/meta
    str_dp_port_l   equ 4

section .bss
    global node_addrs
    node_addrs      resb MAX_NODES * PEER_ADDR_SIZE

section .text
    global find_foreign_owner
    global format_node_ip

; -----------------------------------------------------------------------------
; find_foreign_owner: Lowest ALIVE node (not self) owning a foreign partition.
; -----------------------------------------------------------------------------
find_foreign_owner:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    mov rbx, [cluster_idx_ptr]
    xor r12, r12                ; candidate id
    mov r13d, dword [self_partitions]
    not r13d                    ; foreign partition mask

.scan:
    cmp r12, MAX_NODES - 1
    ja .none
    cmp r12d, dword [node_id]
    je .next                    ; never redirect to ourselves
    mov rcx, r12
    shl rcx, 4
    mov eax, dword [rbx + rcx + HB_FLAGS]
    test eax, FLAG_ALIVE
    jz .next
    mov eax, dword [rbx + rcx + HB_PARTITIONS]
    test eax, r13d
    jz .next                    ; owns nothing foreign
    mov rax, r12
    jmp .exit
.next:
    inc r12
    jmp .scan
.none:
    mov rax, -1
.exit:
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; format_node_ip: Dotted-quad ASCII of node_addrs[id], written at RSI.
; -----------------------------------------------------------------------------
format_node_ip:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13

    cmp edi, MAX_NODES - 1
    ja .empty
    movzx eax, di
    shl eax, 4
    lea rbx, [node_addrs]
    cmp word [rbx + rax + 0], AF_INET
    jne .empty                  ; never captured: caller uses the fallback
    add rbx, rax                ; RBX = registry row for this node
    mov r12, rsi                ; write cursor
    xor r13, r13                ; octet index

.octet:
    movzx eax, byte [rbx + 4 + r13]
    cmp eax, 100
    jb .two
    xor edx, edx
    mov ecx, 100
    div ecx
    add al, '0'
    mov [r12], al
    inc r12
    mov eax, edx                ; remainder 0..99: tens digit is mandatory
    xor edx, edx
    mov ecx, 10
    div ecx
    add al, '0'
    mov [r12], al
    inc r12
    mov eax, edx
    jmp .one
.two:
    cmp eax, 10
    jb .one
    xor edx, edx
    mov ecx, 10
    div ecx
    add al, '0'
    mov [r12], al
    inc r12
    mov eax, edx
.one:
    add al, '0'
    mov [r12], al
    inc r12
    inc r13
    cmp r13, 3
    ja .dots_done
    mov byte [r12], '.'
    inc r12
    jmp .octet
.dots_done:
    mov rax, r12
    sub rax, rsi
    jmp .exit
.empty:
    xor eax, eax
.exit:
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
