; ==============================================================================
; FILE: dns_resolve.asm
; MODULE: Zero-libc DNS Peer Discovery
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Discovers grid peers by resolving ROCK_DNS_NAME over a raw UDP DNS A
;   query (no libc, no heap), then hydrates peer_addrs/peer_count exactly as
;   parse_peer_list does for ROCK_PEERS. dns_refresh_answers re-issues the
;   same bounded query into the dns_ips scratch WITHOUT touching the peer
;   table, so peer_reconcile can diff and swap atomically.
;
; INPUTS:
;   - dns_discover_peers / dns_refresh_answers: RDI = envp (refresh ignores it).
;
; OUTPUTS & FLAGS:
;   - RAX: number of IPv4 answers parsed into dns_ips.
;   - dns_discover_peers also fills peer_addrs/peer_count, raises
;     dns_peer_source and captures self_ip via getsockname.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL.
;   - Externs: get_env, atoi, dns_build_query, dns_parse_answers,
;     parse_ipv4, read_resolv_nameserver, peer_addrs, peer_count, gossip_port.
; ==============================================================================
%include "config.inc"

extern get_env
extern atoi
extern dns_build_query
extern dns_parse_answers
extern parse_ipv4
extern read_resolv_nameserver
extern peer_addrs
extern peer_count
extern gossip_port

section .data
    env_dns_server  db "ROCK_DNS_SERVER", 0
    env_dns_name    db "ROCK_DNS_NAME", 0
    env_dns_port    db "ROCK_DNS_PORT", 0

section .bss
    global dns_name_ptr
    global dns_peer_source
    global dns_answer_count
    global self_ip
    global dns_ips
    resolver_ip     resb 4          ; network-order resolver IPv4
    resolver_sa     resb 16         ; sockaddr_in for the resolver socket
    self_sa         resb 16         ; getsockname result (self address)
    self_ip         resb 4          ; our own IPv4 as the resolver sees us
    dns_name_ptr    resq 1          ; ROCK_DNS_NAME pointer (env memory)
    dns_peer_source resb 1          ; 1 = peers came from DNS (reconcile mode)
    dns_answer_count resq 1         ; answers of the latest refresh
    dns_tx          resb DNS_BUF_SIZE
    dns_rx          resb DNS_BUF_SIZE
    dns_ips         resb MAX_PEERS * 4
    dns_query_id    resw 1

section .text
    global dns_discover_peers
    global dns_refresh_answers

; -----------------------------------------------------------------------------
; dns_discover_peers: ROCK_DNS_NAME -> peer_addrs (bounded, non-blocking).
; -----------------------------------------------------------------------------
dns_discover_peers:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                 ; timeval/socklen scratch, keeps call alignment

    mov r15, rdi                ; envp

    ; The query target is mandatory: no name, no discovery.
    lea rdi, [env_dns_name]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .none
    mov [dns_name_ptr], rax

    ; Resolver address: ROCK_DNS_SERVER override, else /etc/resolv.conf.
    lea rdi, [env_dns_server]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .resolv_conf
    mov rdi, rax
    lea rsi, [resolver_ip]
    call parse_ipv4
    test rax, rax
    jz .none
    jmp .resolver_ok
.resolv_conf:
    lea rdi, [resolver_ip]
    call read_resolv_nameserver
    test rax, rax
    jz .none
.resolver_ok:

    ; Resolver port (default 53) baked into the reusable sockaddr.
    mov r14, DNS_PORT_DEFAULT
    lea rdi, [env_dns_port]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .port_ok
    mov rdi, rax
    call atoi
    test rax, rax
    jz .port_ok
    mov r14, rax
.port_ok:
    mov word [resolver_sa + 0], AF_INET
    mov ax, r14w
    rol ax, 8
    mov word [resolver_sa + 2], ax
    mov eax, dword [resolver_ip]
    mov dword [resolver_sa + 4], eax
    mov qword [resolver_sa + 8], 0

    call dns_exchange           ; RAX = answers parsed into dns_ips
    test rax, rax
    jz .none

    ; Hydrate peer_addrs[i] as sockaddr_in (AF_INET + gossip port).
    mov r14, rax
    xor r12, r12
.fill_loop:
    cmp r12, r14
    jae .fill_done
    mov rax, r12
    shl rax, 4                  ; PEER_ADDR_SIZE = 16
    lea rdi, [peer_addrs + rax]
    mov word [rdi + 0], AF_INET
    mov ax, word [gossip_port]
    rol ax, 8
    mov word [rdi + 2], ax
    mov rax, r12
    shl rax, 2
    mov eax, dword [dns_ips + rax]
    mov dword [rdi + 4], eax
    mov qword [rdi + 8], 0
    inc r12
    jmp .fill_loop
.fill_done:
    mov [peer_count], r14
    mov byte [dns_peer_source], 1
    mov rax, r14

.none:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; dns_refresh_answers: Re-issue the query into dns_ips scratch (no mutation).
; -----------------------------------------------------------------------------
dns_refresh_answers:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                 ; call alignment

    cmp qword [dns_name_ptr], 0
    je .skip
    call dns_exchange
    jmp .store
.skip:
    xor eax, eax
.store:
    mov [dns_answer_count], rax
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; dns_exchange: One bounded socket cycle -> RAX = answers in dns_ips.
; -----------------------------------------------------------------------------
dns_exchange:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 24                 ; timeout + retry timespec, call alignment

    SYSCALL SYS_SOCKET, AF_INET, SOCK_DGRAM, 0
    test rax, rax
    js .socket_fail
    mov r13, rax                ; R13 = resolver socket

    ; Bounded receive window; connect also reveals our own source IP.
    mov dword [rsp + 0], DNS_TIMEOUT_SEC
    mov qword [rsp + 8], 0
    SYSCALL SYS_SETSOCKOPT, r13, SOL_SOCKET, SO_RCVTIMEO, rsp, 16
    SYSCALL SYS_CONNECT, r13, resolver_sa, 16
    mov dword [rsp + 0], 16     ; socklen_t value for getsockname
    SYSCALL SYS_GETSOCKNAME, r13, self_sa, rsp
    mov eax, dword [self_sa + 4]
    mov dword [self_ip], eax

    inc word [dns_query_id]
    movzx edx, word [dns_query_id]
    lea rdi, [dns_tx]
    mov rsi, [dns_name_ptr]
    call dns_build_query
    test rax, rax
    jz .close
    mov r12, rax                ; R12 = query length

    mov r14, DNS_RETRIES
.send_loop:
    DO_SYS_SENDTO r13, dns_tx, r12, 0, resolver_sa, 16
    DO_SYS_RECVFROM r13, dns_rx, DNS_BUF_SIZE, 0, 0, 0
    cmp rax, DNS_HEADER_SIZE
    jg .got_response
    ; Bounded backoff: a boot-time race with the resolver must not burn
    ; every attempt on instant ICMP refusals.
    mov qword [rsp + 0], 0
    mov qword [rsp + 8], DNS_RETRY_DELAY_NS
    SYSCALL SYS_NANOSLEEP, rsp, 0
    dec r14
    jnz .send_loop
    jmp .close

.got_response:
    lea rdi, [dns_rx]
    mov rsi, rax
    lea rdx, [dns_ips]
    mov rcx, MAX_PEERS
    call dns_parse_answers
    mov r12, rax

.close:
    DO_SYS_CLOSE r13
    mov rax, r12
    jmp .exit
.socket_fail:
    xor eax, eax
.exit:
    add rsp, 24
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
