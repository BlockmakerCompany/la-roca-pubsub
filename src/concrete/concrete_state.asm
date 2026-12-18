; ==============================================================================
; FILE: concrete_state.asm
; MODULE: Concrete State Reader
; MODULE TYPE: Pure
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   O(1) stabilized read of one 64-byte Concrete block. On AVX2 it double-reads
;   with an lfence and compares both YMM halves (bounded retries) to mitigate
;   torn reads against concurrent rep movsb writers without an in-SHM lock.
;
; INPUTS:
;   - RDI = destination buffer (64 bytes), RSI = block id (1..63).
;
; OUTPUTS & FLAGS:
;   - RAX = 1 on success, 0 when the Concrete bridge is disabled.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11, YMM0-YMM4, FLAGS.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, RSP is never modified.
;   - Externs: concrete_enabled, concrete_shm_base, avx2_supported.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_shm_base
extern avx2_supported

%define BLOCK_SHIFT       6
%define STABILIZE_RETRIES 3

section .text
    global concrete_read_block

; -----------------------------------------------------------------------------
; concrete_read_block: copy a block out of /dev/shm/concrete.data.
; -----------------------------------------------------------------------------
concrete_read_block:
    cmp byte [rel concrete_enabled], 0
    je .disabled
    mov r8, [rel concrete_shm_base]
    shl rsi, BLOCK_SHIFT
    add r8, rsi                ; R8 = source block

    cmp byte [avx2_supported], 1
    jne .scalar

    mov ecx, STABILIZE_RETRIES
.retry:
    vmovdqu ymm0, [r8]
    vmovdqu ymm1, [r8 + 32]
    lfence                     ; Order the first read before the re-read
    vmovdqu ymm2, [r8]
    vmovdqu ymm3, [r8 + 32]
    vpcmpeqb ymm4, ymm0, ymm2
    vpmovmskb eax, ymm4
    cmp eax, -1
    jne .unstable
    vpcmpeqb ymm4, ymm1, ymm3
    vpmovmskb eax, ymm4
    cmp eax, -1
    je .stable
.unstable:
    dec ecx
    jnz .retry
.stable:
    ; Either verified-stable or the last snapshot after the retry budget.
    vmovdqu [rdi], ymm2
    vmovdqu [rdi + 32], ymm3
    vzeroupper
    mov eax, 1
    ret

.scalar:
    ; Non-AVX2 fallback: plain copy (no SIMD stabilization available).
    mov rsi, r8
    mov rcx, CONCRETE_BLOCK_SIZE
    cld
    rep movsb
    mov eax, 1
    ret

.disabled:
    xor eax, eax
    ret
