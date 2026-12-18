; ==============================================================================
; FILE: cluster_sibling.asm
; MODULE: Read-Only Cluster Map for Sibling Workers
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Maps topics/cluster.idx PROT_READ / MAP_SHARED for workers that do not own
;   the control plane. Waits (bounded) for Worker 0 to finish recovery and
;   create the file, so a sibling never races the destructive boot path.
;
; INPUTS:
;   - None.
; OUTPUTS & FLAGS:
;   - RAX: 1 on success, 0 on failure.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP on entry (no external CALL).
;   - Externs: cluster_idx_ptr (globals.asm).
; ==============================================================================
%include "config.inc"

extern cluster_idx_ptr

section .data
    cluster_map_path  db "topics/cluster.idx", 0
    ENOENT            equ 2
    PROT_READ         equ 1
    MAP_SHARED_FLAG   equ 1
    CLUSTER_OPEN_RETRIES equ 1000     ; 1000 x 10 ms = 10 s
    retry_ts          dq 0, 10000000  ; nanosleep 10 ms

section .text
    global init_cluster_sibling

; -----------------------------------------------------------------------------
; init_cluster_sibling: open (retry on ENOENT) -> RO mmap -> close.
; -----------------------------------------------------------------------------
init_cluster_sibling:
    push rbp
    mov rbp, rsp
    push r12
    push r13

    mov r13, CLUSTER_OPEN_RETRIES
.retry:
    mov rax, SYS_OPEN
    lea rdi, [rel cluster_map_path]
    mov rsi, O_RDONLY
    xor edx, edx
    syscall
    test rax, rax
    jns .map
    cmp rax, -ENOENT
    jne .fail
    mov rax, SYS_NANOSLEEP
    lea rdi, [rel retry_ts]
    xor esi, esi
    syscall
    dec r13
    jnz .retry
    jmp .fail

.map:
    mov r12, rax
    mov rax, SYS_MMAP
    xor rdi, rdi
    mov rsi, CLUSTER_MAP_SIZE
    mov rdx, PROT_READ
    mov r10, MAP_SHARED_FLAG
    mov r8, r12
    xor r9, r9
    syscall
    cmp rax, -1
    je .close_fail
    mov [cluster_idx_ptr], rax
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
    mov rax, 1
    jmp .exit

.close_fail:
    mov rax, SYS_CLOSE
    mov rdi, r12
    syscall
.fail:
    xor eax, eax
.exit:
    pop r13
    pop r12
    pop rbp
    ret
