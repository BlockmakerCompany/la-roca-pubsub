; ==============================================================================
; FILE: offset_idx.asm
; MODULE: Consumer Offset Index
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Owns the companion `<topic>.idx` mapping: 4096 bytes = 512 group slots of
;   8 bytes. Groups persist their next unread sequence across broker restarts
;   (at-least-once: the commit happens only after a full sendfile).
;
; INPUTS:
;   - offset_idx_open: RDI = 16-byte null-padded topic name.
;   - offset_idx_get: RDI = idx base, RSI = group.
;   - offset_idx_commit: RDI = idx base, RSI = group, RDX = next sequence.
;   - offset_idx_flush: RDI = idx base (0 is a no-op).
; OUTPUTS & FLAGS:
;   - offset_idx_open: RAX = mapped idx base (0 on failure).
;   - offset_idx_get: RAX = next unread sequence for the group.
;   - offset_idx_commit / offset_idx_flush: None (void).
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL (no calls made).
;   - Externs: None.
; ==============================================================================
%include "config.inc"

section .data
    idx_prefix  db "topics/"
    idx_ext     db ".idx"

section .bss
    idx_path_buf resb 128

section .text
    global offset_idx_open
    global offset_idx_get
    global offset_idx_commit
    global offset_idx_flush

; -----------------------------------------------------------------------------
; offset_idx_open: open/create, extend and map `<topic>.idx`.
; Input:  RDI = topic name. Output: RAX = idx base (0 on failure).
; -----------------------------------------------------------------------------
offset_idx_open:
    push rbp
    mov rbp, rsp
    push r12
    push r13

    ; Build "topics/<name>.idx".
    mov r12, rdi
    lea rdi, [idx_path_buf]
    lea rsi, [idx_prefix]
    mov rcx, 7
    cld
    rep movsb
    mov rsi, r12
    mov rcx, TOPIC_NAME_SIZE
.copy_name:
    lodsb
    test al, al
    jz .copy_ext
    stosb
    loop .copy_name
.copy_ext:
    lea rsi, [idx_ext]
    mov rcx, 4
    rep movsb

    mov rax, SYS_OPEN          ; Open or create the companion file.
    lea rdi, [idx_path_buf]
    mov rsi, O_RDWR_CREAT
    mov rdx, 0644o
    syscall
    test rax, rax
    js .fail
    mov r13, rax

    mov rax, SYS_FTRUNCATE     ; Deterministic geometry: 512 group slots.
    mov rdi, r13
    mov rsi, IDX_MAP_SIZE
    syscall
    test rax, rax
    js .close_fail

    mov rax, SYS_MMAP
    xor rdi, rdi
    mov rsi, IDX_MAP_SIZE
    mov rdx, 3                ; PROT_READ | PROT_WRITE
    mov r10, 1                ; MAP_SHARED
    mov r8, r13
    xor r9, r9
    syscall
    cmp rax, -1
    je .close_fail
    mov r12, rax

    mov rax, SYS_CLOSE        ; The mapping outlives the descriptor.
    mov rdi, r13
    syscall
    mov rax, r12
    jmp .exit

.close_fail:
    mov rax, SYS_CLOSE
    mov rdi, r13
    syscall
.fail:
    xor eax, eax
.exit:
    pop r13
    pop r12
    leave
    ret

; -----------------------------------------------------------------------------
; offset_idx_get: RDI = idx base, RSI = group -> RAX = next unread sequence.
; -----------------------------------------------------------------------------
offset_idx_get:
    mov rax, [rdi + rsi*8]
    ret

; -----------------------------------------------------------------------------
; offset_idx_commit: RDI = idx base, RSI = group, RDX = next sequence.
; -----------------------------------------------------------------------------
offset_idx_commit:
    mov [rdi + rsi*8], rdx
    sfence                    ; Durable order before the next delivery
    ret

; -----------------------------------------------------------------------------
; offset_idx_flush: RDI = idx base -> msync(MS_SYNC) + munmap(4096).
; -----------------------------------------------------------------------------
offset_idx_flush:
    test rdi, rdi
    jz .done
    mov rax, SYS_MSYNC
    mov rsi, IDX_MAP_SIZE
    mov rdx, MS_SYNC
    syscall
    mov rax, SYS_MUNMAP
    mov rsi, IDX_MAP_SIZE
    syscall
.done:
    ret
