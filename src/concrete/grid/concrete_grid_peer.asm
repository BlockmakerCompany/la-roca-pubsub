; ==============================================================================
; FILE: concrete_grid_peer.asm
; MODULE: Zero-DNS Grid Peer Synchronization
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Worker 0 scans the 16 "LRG2" slots in Concrete SHM and hydrates
;   cluster.idx / node_addrs from them. A peer whose heartbeat epoch stops
;   advancing for ROCK_GRID_STALE_MS is evicted (hard crash, no DRAINING).
;
; INPUTS: None (reads the Grid globals).
; OUTPUTS & FLAGS: None (void). No-op unless Grid is active on Worker 0.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES: leaf routine, RSP is never modified.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_grid_enabled
extern concrete_shm_base
extern grid_stale_ms
extern grid_peer_watch
extern cluster_idx_ptr
extern node_id
extern partition_count
extern node_last_seen
extern node_addrs
extern mono_now_ms
extern worker_id

section .text
    global concrete_grid_sync_peers

; -----------------------------------------------------------------------------
; concrete_grid_sync_peers: SHM slots -> cluster.idx + address registry.
; -----------------------------------------------------------------------------
concrete_grid_sync_peers:
    push rbx
    push r12
    push r13
    push r14
    push r15

    cmp byte [rel concrete_grid_enabled], 0
    je .done
    cmp byte [rel concrete_enabled], 0
    je .done
    cmp qword [worker_id], 0
    jne .done
    mov r12, [rel concrete_shm_base]
    test r12, r12
    jz .done
    mov r13, [cluster_idx_ptr]
    test r13, r13
    jz .done
    mov r15, [rel mono_now_ms]
    mov r14d, GRID_SLOT_BASE

.loop:
    cmp r14d, GRID_SLOT_MAX
    ja .done
    mov rax, r14
    imul rax, rax, CONCRETE_BLOCK_SIZE
    lea rbx, [r12 + rax]        ; RBX = Grid slot
    cmp dword [rbx + GRID_MAGIC_OFF], GRID_MAGIC
    jne .next
    movzx r8d, byte [rbx + GRID_NODE_ID_OFF]
    cmp r8d, GRID_MAX_NODE
    ja .next
    cmp r8, [rel node_id]
    je .next

    ; Per-peer watch: [last epoch][last epoch change, ms].
    mov r11, r8
    shl r11, 4
    lea rdx, [grid_peer_watch]
    add rdx, r11
    mov rcx, [rbx + GRID_EPOCH_OFF]
    cmp rcx, [rdx]
    je .same_epoch
    mov [rdx], rcx
    mov [rdx + 8], r15
    jmp .check_state
.same_epoch:
    mov rcx, r15
    sub rcx, [rdx + 8]
    cmp rcx, [rel grid_stale_ms]
    jbe .check_state
    lea rcx, [r13 + r11]
    and dword [rcx + HB_FLAGS], ~FLAG_ALIVE ; stale epoch: evict
    jmp .next

.check_state:
    movzx r9d, byte [rbx + GRID_STATE_FLAGS_OFF]
    test r9d, GRID_FLAG_ONLINE
    jz .next                   ; DRAINING/offline peers are not routed to

    lea r10, [r13 + r11]        ; cluster.idx entry
    mov dword [r10 + HB_NODE_ID], r8d
    mov rax, [rbx + GRID_EPOCH_OFF]
    mov dword [r10 + HB_EPOCH], eax
    mov eax, FLAG_ALIVE
    test r9d, GRID_FLAG_LEADER
    jz .no_leader
    or eax, FLAG_LEADER
.no_leader:
    mov dword [r10 + HB_FLAGS], eax

    mov rax, r8
    xor edx, edx
    mov rcx, [partition_count]
    test rcx, rcx
    jz .one_partition
    div rcx
    mov ecx, edx
    mov eax, 1
    shl eax, cl
    jmp .part_store
.one_partition:
    mov eax, 1
.part_store:
    mov dword [r10 + HB_PARTITIONS], eax

    lea rax, [node_last_seen]
    mov qword [rax + r8 * 8], r15

    mov rax, r8
    shl rax, 4
    lea rdx, [node_addrs]
    mov word [rdx + rax], AF_INET
    mov cx, word [rbx + GRID_HTTP_PORT_OFF]
    mov word [rdx + rax + 2], cx
    mov ecx, dword [rbx + GRID_IPV4_OFF]
    mov dword [rdx + rax + 4], ecx
    mov qword [rdx + rax + 8], 0

.next:
    inc r14d
    jmp .loop
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
