; ==============================================================================
; FILE: concrete_grid_stats.asm
; MODULE: Concrete Grid Local Aggregates
; MODULE TYPE: Pure
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Walks the sorted topic registry and aggregates the local control-plane
;   metrics published in the Grid node slot: active topics, sum of claimed
;   sequences, worst consumer lag and peak ring utilization in permille.
;
; INPUTS:
;   - None (reads topic_registry / topic_count).
;
; OUTPUTS & FLAGS:
;   - RAX = total claim_seq across topics.
;   - RDX = max(claim_seq - consumer_head) across topics.
;   - RCX = max utilization in permille (0..1000).
;   - R8  = active topic count.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, RSP is never modified.
;   - Externs: topic_registry, topic_count.
; ==============================================================================
%include "config.inc"

extern topic_registry
extern topic_count

%define UTIL_SCALE 1000

section .text
    global concrete_grid_stats

; -----------------------------------------------------------------------------
; concrete_grid_stats: registry walk with 64-bit-safe lag/util math.
; -----------------------------------------------------------------------------
concrete_grid_stats:
    push rbx
    push r12
    push r13
    push r14
    push r15

    lea rbx, [topic_registry]
    mov r12, [topic_count]
    xor r13d, r13d             ; registry index
    xor r14, r14              ; total claim
    xor r15, r15              ; max lag
    xor r9d, r9d               ; max util

.loop:
    cmp r13, r12
    jae .done
    mov rax, r13
    shl rax, 5                 ; TOPIC_ENTRY_SIZE = 32
    mov r10, [rbx + rax + TOPIC_ENTRY_MMAP_OFF]
    test r10, r10
    jz .next
    mov rcx, [r10 + HDR_CLAIM_SEQ]
    add r14, rcx
    mov rax, rcx
    sub rax, [r10 + HDR_CONSUMER_HEAD]
    jnc .lag_ok
    xor eax, eax
.lag_ok:
    cmp rax, r15
    jbe .lag_done
    mov r15, rax
.lag_done:
    mov r11, [r10 + HDR_MAX_MSGS]
    test r11, r11
    jz .next
    mov rax, rcx
    imul rax, rax, UTIL_SCALE
    xor edx, edx
    div r11
    cmp rax, UTIL_SCALE
    jbe .util_ok
    mov rax, UTIL_SCALE
.util_ok:
    cmp eax, r9d
    jbe .next
    mov r9d, eax
.next:
    inc r13
    jmp .loop
.done:
    mov rax, r14
    mov rdx, r15
    mov rcx, r9
    mov r8, r12
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
