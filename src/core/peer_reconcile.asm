; ==============================================================================
; FILE: peer_reconcile.asm
; MODULE: Dynamic Peer Reconciliation
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Re-issues the DNS A query on a slow cadence (PEER_RECONCILE_MS) and
;   reconciles peer_addrs with the current pod set: keeps still-resolving
;   peers, appends newly-seen IPs, drops vanished IPs, never gossips to our
;   own address, and publishes the table only after validation so heartbeat
;   TX never observes a torn sockaddr_in.
;
; INPUTS:
;   - None (reactor idle tick). Requires a prior DNS discovery cycle
;     (dns_peer_source == 1).
;
; OUTPUTS & FLAGS:
;   - None (void). Mutates peer_addrs/peer_count only on a real diff.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL.
;   - Externs: dns_refresh_answers, dns_answer_count, dns_ips, self_ip,
;     peer_addrs, peer_count, gossip_port, mono_now_ms.
; ==============================================================================
%include "config.inc"

extern dns_refresh_answers
extern dns_answer_count
extern dns_peer_source
extern dns_ips
extern self_ip
extern peer_addrs
extern peer_count
extern gossip_port
extern mono_now_ms

section .bss
    last_reconcile_ms   resq 1
    reconcile_buf       resb MAX_PEERS * PEER_ADDR_SIZE

section .text
    global peer_reconcile

; -----------------------------------------------------------------------------
; peer_reconcile: Scheduled re-resolve + add/drop diff (wait-free for TX).
; -----------------------------------------------------------------------------
peer_reconcile:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                  ; 16-byte call alignment

    cmp byte [dns_peer_source], 1
    jne .exit

    ; One attempt per tick: the stamp advances before the slow DNS call.
    mov rax, [mono_now_ms]
    mov rcx, [last_reconcile_ms]
    sub rax, rcx
    cmp rax, PEER_RECONCILE_MS
    jb .exit
    mov rax, [mono_now_ms]
    mov [last_reconcile_ms], rax

    call dns_refresh_answers
    test rax, rax
    jz .exit
    mov r15, rax                ; R15 = candidate count in dns_ips

    ; --- KEEP: existing peers whose IP still resolves ---
    xor r12, r12                ; existing peer index
    mov r14, reconcile_buf      ; R14 = scratch write cursor
    mov r13, [peer_count]
.keep_loop:
    cmp r12, r13
    jae .keep_done
    mov rax, r12
    shl rax, 4
    lea rbx, [peer_addrs + rax]
    mov edx, dword [rbx + 4]    ; existing IPv4 (network order)
    xor r8, r8                  ; candidate index
.keep_scan:
    cmp r8, r15
    jae .keep_next              ; vanished peer: dropped
    mov rax, r8
    shl rax, 2
    cmp dword [dns_ips + rax], edx
    je .keep_copy
    inc r8
    jmp .keep_scan
.keep_copy:
    mov rax, qword [rbx + 0]
    mov qword [r14 + 0], rax
    mov rax, qword [rbx + 8]
    mov qword [r14 + 8], rax
    add r14, PEER_ADDR_SIZE
.keep_next:
    inc r12
    jmp .keep_loop
.keep_done:

    ; --- ADD: newly-seen candidates (self excluded) ---
    xor r12, r12
.add_loop:
    cmp r12, r15
    jae .add_done
    mov rax, r12
    shl rax, 2
    mov edx, dword [dns_ips + rax]
    call scratch_lookup         ; ZF=1 when absent and not self
    jnz .add_next
    mov rcx, r14
    sub rcx, reconcile_buf
    shr rcx, 4
    cmp rcx, MAX_PEERS
    jae .add_done
    mov word [r14 + 0], AF_INET
    mov ax, word [gossip_port]
    rol ax, 8
    mov word [r14 + 2], ax
    mov dword [r14 + 4], edx
    mov qword [r14 + 8], 0
    add r14, PEER_ADDR_SIZE
.add_next:
    inc r12
    jmp .add_loop
.add_done:

    ; --- Publish: rewrite only on a real diff; peer_count goes last ---
    mov rax, r14
    sub rax, reconcile_buf
    shr rax, 4
    mov rbx, rax                ; RBX = new row count
    cmp rbx, [peer_count]
    jne .publish
    xor r12, r12
.same_check:
    cmp r12, rbx
    jae .exit                   ; identical set: no-op, election state intact
    mov rax, r12
    shl rax, 4
    mov rsi, qword [reconcile_buf + rax + 4]
    cmp rsi, qword [peer_addrs + rax + 4]
    jne .publish
    inc r12
    jmp .same_check

.publish:
    xor r12, r12
.copy_loop:
    cmp r12, rbx
    jae .copy_done
    mov rax, r12
    shl rax, 4
    mov rsi, qword [reconcile_buf + rax + 0]
    mov qword [peer_addrs + rax + 0], rsi
    mov rsi, qword [reconcile_buf + rax + 8]
    mov qword [peer_addrs + rax + 8], rsi
    inc r12
    jmp .copy_loop
.copy_done:
    mov [peer_count], rbx       ; published last: TX sees old or new, never torn

.exit:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; scratch_lookup: ZF=1 when RDX (IPv4) is neither in the scratch rows built
; so far nor our own address.
; -----------------------------------------------------------------------------
scratch_lookup:
    cmp edx, dword [self_ip]
    je .present
    mov rcx, r14
    sub rcx, reconcile_buf
    shr rcx, 4
    test rcx, rcx
    jz .absent
    xor r8, r8
.scan:
    cmp r8, rcx
    jae .absent
    mov r9, r8
    shl r9, 4
    cmp edx, dword [reconcile_buf + r9 + 4]
    je .present
    inc r8
    jmp .scan
.absent:
    xor eax, eax
    test eax, eax
    ret
.present:
    mov eax, 1
    test eax, eax
    ret
