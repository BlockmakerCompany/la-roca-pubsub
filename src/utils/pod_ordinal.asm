; ==============================================================================
; FILE: pod_ordinal.asm
; MODULE: Pod Ordinal Parser (Pure)
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Extracts the trailing decimal run of a StatefulSet pod name
;   (la-roca-engine-7 -> 7) with bounded, allocation-free arithmetic.
;   Zero syscalls, zero globals: the module is linkable into a C unit test.
;
; INPUTS:
;   - RDI: NUL-terminated pod name.
;
; OUTPUTS & FLAGS:
;   - RAX: trailing ordinal (u32, zero-extended, < MAX_NODES) or -1 when the
;     name is empty, does not end on a digit, or the value exceeds MAX_NODES.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, R8, R9.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, RSI, RDI, R10-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: No CALLs inside; leaf routine.
;   - Externs: None.
; ==============================================================================
%include "config.inc"

section .text
    global parse_pod_ordinal

; -----------------------------------------------------------------------------
; parse_pod_ordinal: Right-to-left decimal run extraction. Leaf, no syscalls.
; -----------------------------------------------------------------------------
parse_pod_ordinal:
    ; Locate the NUL terminator.
    xor rcx, rcx
.find_end:
    cmp byte [rdi + rcx], 0
    je .found_end
    inc rcx
    jmp .find_end

.found_end:
    test rcx, rcx
    jz .invalid
    lea rdx, [rdi + rcx - 1]    ; RDX = last character

    ; The name must END on a digit, otherwise the ordinal is undefined.
    movzx eax, byte [rdx]
    cmp al, '0'
    jb .invalid
    cmp al, '9'
    ja .invalid

    ; Walk left to the first byte of the trailing decimal run.
    mov r8, rdx
.walk_run:
    cmp r8, rdi
    jbe .walk_done
    movzx eax, byte [r8 - 1]
    cmp al, '0'
    jb .walk_done
    cmp al, '9'
    ja .walk_done
    dec r8
    jmp .walk_run

.walk_done:
    ; Bounded left-to-right accumulation of [R8 .. RDX].
    xor eax, eax
    mov rcx, r8
.parse_run:
    cmp rcx, rdx
    ja .parsed
    movzx r9d, byte [rcx]
    sub r9d, '0'
    imul rax, rax, 10
    add rax, r9
    cmp rax, MAX_NODES          ; grows monotonically: early-out past MAX_NODES
    jae .invalid
    inc rcx
    jmp .parse_run

.parsed:
    ret                         ; RAX = zero-extended ordinal (< MAX_NODES)

.invalid:
    mov rax, -1
    ret
