; ==============================================================================
; FILE: concrete_shm.asm
; MODULE: Concrete Shared-Memory Slab
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: concrete
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Opens or creates /dev/shm/concrete.data, enforces the 4096-byte contract
;   size, and maps it read-write shared into concrete_shm_base.
;
; INPUTS:
;   - None.
;
; OUTPUTS & FLAGS:
;   - RAX = 1 on success (concrete_shm_base set), 0 on guard/mapping error.
;   - FLAGS: undefined / clobbered.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf routine, no CALL; RSP is never modified.
;   - Externs: concrete_shm_base (globals.asm).
; ==============================================================================
%include "config.inc"

extern concrete_shm_base

%define O_RDWR            2
%define O_CREAT          64
%define MODE_0644      0x1A4
%define SEEK_END          2
%define PROT_READ         1
%define PROT_WRITE        2
%define MAP_SHARED        1
%define MMAP_ERR_LIMIT 4095

section .data
    concrete_path    db "/dev/shm/concrete.data", 0
    msg_size_guard   db "ERROR: concrete SHM size mismatch (expected 4096 bytes)", 10
    msg_size_guard_l equ $ - msg_size_guard
    msg_shm_fail     db "ERROR: concrete SHM unavailable (/dev/shm/concrete.data)", 10
    msg_shm_fail_l   equ $ - msg_shm_fail

section .text
    global concrete_shm_init

; -----------------------------------------------------------------------------
; concrete_shm_init: Map the slab behind the size guard.
; -----------------------------------------------------------------------------
concrete_shm_init:
    push rbp
    mov rbp, rsp
    push r12

    mov qword [rel concrete_shm_base], 0
    mov rax, SYS_OPEN
    lea rdi, [rel concrete_path]
    mov rsi, O_RDWR | O_CREAT
    mov rdx, MODE_0644
    syscall
    cmp rax, 0
    jl .shm_fail
    mov r12, rax

    ; A zero-length slab (new or empty file) is extended to the contract size;
    ; any other size is rejected: mapping a shorter file would SIGBUS writes.
    mov rax, SYS_LSEEK
    mov rdi, r12
    xor esi, esi
    mov rdx, SEEK_END
    syscall
    test rax, rax
    jnz .check_size
    mov rax, SYS_FTRUNCATE
    mov rdi, r12
    mov rsi, CONCRETE_SHM_SIZE
    syscall
    test rax, rax
    js .close_fail
    jmp .map

.check_size:
    cmp rax, CONCRETE_SHM_SIZE
    jne .size_guard

.map:
    xor edi, edi
    mov rsi, CONCRETE_SHM_SIZE
    mov rdx, PROT_READ | PROT_WRITE
    mov r10, MAP_SHARED
    mov r8, r12
    xor r9d, r9d
    mov rax, SYS_MMAP
    syscall
    cmp rax, -MMAP_ERR_LIMIT
    jae .close_fail
    mov [rel concrete_shm_base], rax

    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
    mov rax, 1
    jmp .exit

.size_guard:
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
    DO_SYS_WRITE 2, msg_size_guard, msg_size_guard_l
    xor eax, eax
    jmp .exit
.close_fail:
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
.shm_fail:
    DO_SYS_WRITE 2, msg_shm_fail, msg_shm_fail_l
    xor eax, eax
.exit:
    pop r12
    pop rbp
    ret
