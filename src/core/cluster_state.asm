; ==============================================================================
; FILE: cluster_state.asm
; MODULE: Cluster Shared Memory Bootstrap
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Creates/maps the 4KB topics/cluster.idx file and seeds this node's
;   16-byte heartbeat slot. The map is the absolute control-plane truth read
;   by the FSM and by GET /meta. Sibling workers get a read-only mapping
;   through cluster_sibling.asm instead.
;
; INPUT REGISTERS / STACK:
;   None (uses the hydrated grid globals).
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 1 on success, 0 on failure.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
; STACK REQUIREMENTS:
;   - Alignment: 16-byte aligned before calls.
; DEPENDENCIES / EXTERNS:
;   monotonic_now_ms; cluster_idx_ptr, node_id, self_partitions.
; ==============================================================================
%include "config.inc"

extern monotonic_now_ms

extern cluster_idx_ptr
extern node_id
extern self_partitions
extern node_last_seen
extern leader_id
extern leader_last_seen_ms
extern last_heartbeat_tx_ms
extern worker_id
extern init_cluster_sibling

section .data
    cluster_map_path db "topics/cluster.idx", 0
    CLUSTER_OPEN_FLAGS equ 66          ; O_RDWR | O_CREAT
    CLUSTER_FILE_MODE  equ 0644o
    PROT_READ_WRITE    equ 3
    MAP_SHARED_FLAG    equ 1

section .text
    global init_cluster_state

; -----------------------------------------------------------------------------
; init_cluster_state: Maps cluster.idx and seeds the local node slot.
; -----------------------------------------------------------------------------
init_cluster_state:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15

    mov r13, qword [node_id]

    ; Sibling workers never mutate the control plane: read-only mapping only.
    cmp qword [worker_id], 0
    jne .sibling

    ; 1. OPEN/CREATE topics/cluster.idx
    mov rax, SYS_OPEN
    lea rdi, [rel cluster_map_path]
    mov rsi, CLUSTER_OPEN_FLAGS
    mov rdx, CLUSTER_FILE_MODE
    syscall
    test rax, rax
    js .fail
    mov r12, rax

    ; 2. Guarantee the file is exactly 4KB
    mov rax, SYS_FTRUNCATE
    mov rdi, r12
    mov rsi, CLUSTER_MAP_SIZE
    syscall

    ; 3. MAP_SHARED into user space
    mov rax, SYS_MMAP
    xor rdi, rdi
    mov rsi, CLUSTER_MAP_SIZE
    mov rdx, PROT_READ_WRITE
    mov r10, MAP_SHARED_FLAG
    mov r8, r12
    xor r9, r9
    syscall
    cmp rax, -1
    je .fail_close
    mov r14, rax
    mov [cluster_idx_ptr], rax

    ; The mapping survives the descriptor: close it to keep /proc/<pid>/fd flat.
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall

    ; 4. Deterministic zeroed topology (single-node bootstrap)
    mov rdi, r14
    xor eax, eax
    mov ecx, CLUSTER_MAP_SIZE / 8
    cld
    rep stosq

    ; 5. Seed our own slot: [NodeID][Epoch][Flags][Partitions]
    mov rax, r13
    shl rax, 4
    lea r15, [r14 + rax]
    mov dword [r15 + HB_NODE_ID], r13d
    mov dword [r15 + HB_EPOCH], 0
    mov dword [r15 + HB_FLAGS], FLAG_ALIVE
    mov eax, dword [self_partitions]
    mov dword [r15 + HB_PARTITIONS], eax

    ; 6. Hydrate the local liveness clock
    call monotonic_now_ms
    lea rdx, [node_last_seen]
    mov qword [rdx + r13 * 8], rax
    mov qword [leader_last_seen_ms], rax
    mov dword [leader_id], r13d
    mov qword [last_heartbeat_tx_ms], 0

    mov rax, 1
    jmp .exit

.sibling:
    ; Read-only sibling worker: bounded wait for Worker 0, then RO mapping.
    call init_cluster_sibling
    jmp .exit

.fail_close:
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
.fail:
    xor rax, rax

.exit:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
