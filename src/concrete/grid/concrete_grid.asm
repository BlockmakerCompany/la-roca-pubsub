; ==============================================================================
; FILE: concrete_grid.asm
; MODULE: Concrete Grid Telemetry Publisher
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Worker 0 aggregates local topic pressure and publishes this node's 64-byte
;   "LRG2" record into Concrete block 48 + node_id on a bounded cadence.
;
; INPUTS:
;   - concrete_grid_tick: None (reactor calls it once per epoll cycle).
; OUTPUTS & FLAGS:
;   - None (void). Siblings and non-Grid deployments return immediately.
; CLOBBERS:
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED:
;   RBX, RBP, R12-R15.
; STACK & DEPENDENCIES: 16-byte aligned RSP before CALL.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_grid_enabled
extern concrete_shm_base
extern concrete_grid_ms
extern concrete_grid_last_ms
extern concrete_grid_epoch
extern concrete_grid_pressure
extern concrete_self_ipv4
extern concrete_grid_stats
extern concrete_grid_wake
extern mono_now_ms
extern node_id
extern gossip_port
extern worker_count
extern raft_state

%define U16_MAX 65535

section .text
    global concrete_grid_publish

; -----------------------------------------------------------------------------
; concrete_grid_publish: cadence-gated aggregation and 64-byte slot write.
; -----------------------------------------------------------------------------
concrete_grid_publish:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    mov rax, [rel mono_now_ms]
    mov rcx, rax
    sub rcx, [rel concrete_grid_last_ms]
    cmp rcx, [rel concrete_grid_ms]
    jb .exit
    mov [rel concrete_grid_last_ms], rax

    call concrete_grid_stats
    mov r14, rax               ; total_claim_seq
    mov r15, rdx               ; max_topic_lag
    mov r13, rcx               ; max_util_permille
    mov r12, r8                ; active topics

    ; Pressure hysteresis: latch at 900 permille, release below 800.
    cmp r13d, GRID_PRESSURE_PERMILLE
    jb .check_release
    mov byte [rel concrete_grid_pressure], 1
    jmp .write_slot
.check_release:
    cmp r13d, GRID_RELEASE_PERMILLE
    jae .write_slot
    mov byte [rel concrete_grid_pressure], 0

.write_slot:
    mov r9, [rel concrete_shm_base]
    test r9, r9
    jz .exit
    mov rax, [rel node_id]
    add rax, GRID_SLOT_BASE
    imul rax, rax, CONCRETE_BLOCK_SIZE
    add r9, rax                ; R9 = this node's Grid control slot

    mov rax, [rel node_id]
    mov byte [r9 + GRID_NODE_ID_OFF], al
    xor eax, eax
    or eax, GRID_FLAG_ONLINE
    cmp byte [rel concrete_grid_pressure], 0
    je .no_pressure
    or eax, GRID_FLAG_PRESSURE
.no_pressure:
    cmp byte [raft_state], RAFT_LEADER
    jne .no_leader
    or eax, GRID_FLAG_LEADER
.no_leader:
    mov byte [r9 + GRID_STATE_FLAGS_OFF], al

    mov word [r9 + GRID_HTTP_PORT_OFF], DATA_PLANE_PORT_BE
    mov eax, dword [rel gossip_port]
    rol ax, 8                  ; host -> network byte order
    mov word [r9 + GRID_GOSSIP_PORT_OFF], ax
    mov eax, dword [rel concrete_self_ipv4]
    mov dword [r9 + GRID_IPV4_OFF], eax

    mov rax, r12
    cmp rax, U16_MAX
    jbe .tc_ok
    mov rax, U16_MAX
.tc_ok:
    mov word [r9 + GRID_TOPIC_COUNT_OFF], ax

    mov rax, [rel concrete_grid_epoch]
    inc rax
    mov [rel concrete_grid_epoch], rax
    mov qword [r9 + GRID_EPOCH_OFF], rax

    mov qword [r9 + GRID_TOTAL_CLAIM_OFF], r14
    mov qword [r9 + GRID_MAX_LAG_OFF], r15
    mov word [r9 + GRID_MAX_UTIL_OFF], r13w
    mov rax, [worker_count]
    cmp rax, U16_MAX
    jbe .wc_ok
    mov rax, U16_MAX
.wc_ok:
    mov word [r9 + GRID_WORKER_COUNT_OFF], ax
    mov dword [r9 + GRID_RESERVED_OFF], 0
    mov qword [r9 + GRID_RESERVED_OFF + 4], 0
    mov qword [r9 + GRID_RESERVED_OFF + 12], 0

    mov dword [r9 + GRID_MAGIC_OFF], GRID_MAGIC ; Magic last: slot is complete
    mov rdi, [rel node_id]
    add rdi, GRID_SLOT_BASE
    call concrete_grid_wake

.exit:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
