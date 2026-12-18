; ==============================================================================
; FILE: concrete_scan.asm
; MODULE: Concrete Shadow-Diff Scanner
; MODULE TYPE: Pure
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Scans blocks 1..63 with AVX2, comparing the SHM slab against the anti-echo
;   shadow. Stabilized diffs are appended to the ingress topic as 64-byte
;   stream messages; the shadow advances only after a successful append.
;
; INPUTS:
;   - None.
;
; OUTPUTS & FLAGS:
;   - None. Ring-full diffs are retried on the next timer tick.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11, YMM0-YMM1, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: concrete_shm_base, concrete_shadow_slab,
;     concrete_ingress_mmap, req_traceparent_ptr, concrete_read_block,
;     publish_message.
; ==============================================================================
%include "config.inc"

extern concrete_shm_base
extern concrete_shadow_slab
extern concrete_app_max_block
extern concrete_ingress_mmap
extern req_traceparent_ptr
extern concrete_read_block
extern publish_message

%define BLOCK_SHIFT       6
%define QWORDS_PER_BLOCK (CONCRETE_BLOCK_SIZE / 8)

section .bss
    snapshot_buf resb CONCRETE_BLOCK_SIZE

section .text
    global concrete_scan_blocks

; -----------------------------------------------------------------------------
; concrete_scan_blocks: AVX2 compare SHM vs shadow for every usable block.
; -----------------------------------------------------------------------------
concrete_scan_blocks:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    sub rsp, 8

    mov r12, [rel concrete_shm_base]
    lea r13, [rel concrete_shadow_slab]
    mov r14d, 1

.block_loop:
    mov rax, r14
    shl rax, BLOCK_SHIFT
    lea r8, [r12 + rax]
    lea r9, [r13 + rax]
    vmovdqu ymm0, [r8]
    vmovdqu ymm1, [r8 + 32]
    vpcmpeqb ymm0, ymm0, [r9]
    vpcmpeqb ymm1, ymm1, [r9 + 32]
    vpmovmskb eax, ymm0
    cmp eax, -1
    jne .differ
    vpmovmskb eax, ymm1
    cmp eax, -1
    je .next_block

.differ:
    vzeroupper
    lea rdi, [rel snapshot_buf]
    mov rsi, r14
    call concrete_read_block
    test rax, rax
    jz .done

    ; Re-check the stabilized snapshot against the shadow slot.
    mov rax, r14
    shl rax, BLOCK_SHIFT
    lea rdi, [r13 + rax]
    lea rsi, [rel snapshot_buf]
    mov rcx, QWORDS_PER_BLOCK
    cld
    repe cmpsq
    je .next_block

    ; Stream the snapshot; a full ring leaves the shadow untouched to retry.
    mov qword [rel req_traceparent_ptr], 0
    mov rdi, [rel concrete_ingress_mmap]
    xor esi, esi
    xor edx, edx
    lea rcx, [rel snapshot_buf]
    mov r8d, CONCRETE_BLOCK_SIZE
    call publish_message
    test rax, rax
    js .next_block

    mov rax, r14
    shl rax, BLOCK_SHIFT
    lea rdi, [r13 + rax]
    lea rsi, [rel snapshot_buf]
    mov rcx, CONCRETE_BLOCK_SIZE
    rep movsb

.next_block:
    inc r14
    movzx eax, byte [rel concrete_app_max_block]
    cmp r14, rax               ; Grid blocks 48..63 are never streamed
    jbe .block_loop

.done:
    add rsp, 8
    pop r14
    pop r13
    pop r12
    pop rbp
    ret
