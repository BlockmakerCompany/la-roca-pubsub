; ==============================================================================
; FILE: cluster_config.asm
; MODULE: Grid Environment Provisioning
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Reads the v1.5.0 control-plane environment variables and hydrates the
;   globals consumed by the gossip socket, the Raft-Lite FSM and /meta.
;
; INPUT REGISTERS / STACK:
;   - RSI: envp array pointer (from the Linux process stack).
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 1 on completion.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: Aligns to 16 bytes before external calls.
;
; DEPENDENCIES / EXTERNS:
;   get_env, atoi, parse_peer_list.
; ==============================================================================
%include "config.inc"

extern get_env
extern atoi
extern parse_peer_list
extern derive_pod_identity
extern dns_discover_peers

extern node_id
extern gossip_port
extern partition_count
extern self_partitions
extern redirect_ip
extern redirect_port
extern redirect_ip_len
extern redirect_port_len
extern peer_count

; Defined in globals.asm (same module family, kept explicit for the linker).
extern default_redirect_ip
extern default_redirect_port

section .data
    env_node_id       db "ROCK_NODE_ID", 0
    env_gossip_port   db "ROCK_GOSSIP_PORT", 0
    env_partitions    db "ROCK_PARTITIONS", 0
    env_redirect_ip   db "ROCK_REDIRECT_IP", 0
    env_redirect_port db "ROCK_REDIRECT_PORT", 0
    env_peers         db "ROCK_PEERS", 0

section .text
    global load_cluster_config

; -----------------------------------------------------------------------------
; load_cluster_config: Applies environment overrides to the grid globals.
; -----------------------------------------------------------------------------
load_cluster_config:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov r15, rsi

    ; Defaults for the redirect target live in .data; copy them to .bss.
    lea rdi, [redirect_ip]
    lea rsi, [default_redirect_ip]
    mov rdx, 64
    call copy_string
    mov [redirect_ip_len], rax

    lea rdi, [redirect_port]
    lea rsi, [default_redirect_port]
    mov rdx, 16
    call copy_string
    mov [redirect_port_len], rax

    ; --- ROCK_NODE_ID (explicit override wins over the pod ordinal) ---
    lea rdi, [env_node_id]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .derive_pod_ordinal
    mov rdi, rax
    call atoi
    cmp rax, MAX_NODES
    jb .node_store
    mov rax, DEFAULT_NODE_ID
.node_store:
    mov [node_id], rax
    jmp .node_done

.derive_pod_ordinal:
    ; Story 1.7: StatefulSet identity (ROCK_POD_NAME trailing ordinal).
    mov rdi, r15
    call derive_pod_identity
.node_done:

    ; --- ROCK_GOSSIP_PORT ---
    lea rdi, [env_gossip_port]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .port_done
    mov rdi, rax
    call atoi
    test rax, rax
    jz .port_done
    mov [gossip_port], rax
.port_done:

    ; --- ROCK_PARTITIONS (1..32) ---
    lea rdi, [env_partitions]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .parts_done
    mov rdi, rax
    call atoi
    test rax, rax
    jz .parts_done
    cmp rax, MAX_PARTITIONS
    jbe .parts_store
    mov rax, MAX_PARTITIONS
.parts_store:
    mov [partition_count], rax
.parts_done:

    ; --- ROCK_REDIRECT_IP ---
    lea rdi, [env_redirect_ip]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .redir_ip_done
    mov rsi, rax
    lea rdi, [redirect_ip]
    mov rdx, 64
    call copy_string
    mov [redirect_ip_len], rax
.redir_ip_done:

    ; --- ROCK_REDIRECT_PORT ---
    lea rdi, [env_redirect_port]
    mov rsi, r15
    call get_env
    test rax, rax
    jz .redir_port_done
    mov rsi, rax
    lea rdi, [redirect_port]
    mov rdx, 16
    call copy_string
    mov [redirect_port_len], rax
.redir_port_done:

    ; --- Bootstrap partition ownership: one bit per node index ---
    mov rax, [partition_count]
    cmp rax, 1
    jbe .single_partition
    mov rax, [node_id]
    dec rax
    xor edx, edx
    div qword [partition_count]
    mov ecx, edx
    mov eax, 1
    shl eax, cl
    mov [self_partitions], eax
    jmp .peers

.single_partition:
    mov dword [self_partitions], 1

.peers:
    lea rdi, [env_peers]
    mov rsi, r15
    call get_env
    test rax, rax
    jnz .static_peers
    ; Story 1.6: no static topology -> Kubernetes-native DNS discovery.
    mov rdi, r15
    call dns_discover_peers
    jmp .done
.static_peers:
    mov rsi, rax
    call parse_peer_list

.done:
    mov rax, 1
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; -----------------------------------------------------------------------------
; copy_string: Bounded null-terminated copy.
; Input: RDI=dest, RSI=src, RDX=capacity. Output: RAX=bytes copied.
; -----------------------------------------------------------------------------
copy_string:
    xor rax, rax
.copy_loop:
    lea rcx, [rax + 1]
    cmp rcx, rdx
    jae .terminate
    mov cl, byte [rsi + rax]
    test cl, cl
    jz .terminate
    mov byte [rdi + rax], cl
    inc rax
    jmp .copy_loop
.terminate:
    mov byte [rdi + rax], 0
    ret
