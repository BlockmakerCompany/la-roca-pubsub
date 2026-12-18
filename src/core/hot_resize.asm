; ==============================================================================
; FILE: hot_resize.asm
; MODULE: Grow-Mode Hot Resizing
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   At 90% utilization of a FLAG_RETENTION_GROW topic, extends the backing file
;   (ftruncate) and the virtual mapping (mremap MAYMOVE), then publishes the
;   new geometry in the Header v2 and the registry metadata. Linear slot
;   addressing keeps every historical sequence at its original offset.
;
; INPUTS:
;   - RDI: Current topic mmap base.
; OUTPUTS & FLAGS:
;   - RAX: Base to use (the old one unless a resize moved it).
;   - RDX: 0 = no resize, 1 = resized, -1 = growth failed / ceiling reached.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: No external CALL; syscalls only.
;   - Externs: topic_registry, topic_count, topic_map_size, max_topic_bytes.
; ==============================================================================
%include "config.inc"

extern topic_registry
extern topic_count
extern topic_map_size
extern max_topic_bytes

section .text
    global hot_resize

; -----------------------------------------------------------------------------
; hot_resize: 90% threshold expansion with registry resync.
; -----------------------------------------------------------------------------
hot_resize:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15

    mov r12, rdi                  ; R12 = current base
    test dword [r12 + HDR_FLAGS], FLAG_RETENTION_GROW
    jz .no_resize

    ; Expand at 90% utilization: claim >= max - max/10.
    mov r13, [r12 + HDR_MAX_MSGS]
    test r13, r13
    jz .no_resize
    mov rax, r13
    xor edx, edx
    mov rcx, 10
    div rcx
    mov rcx, r13
    sub rcx, rax
    mov rax, [r12 + HDR_CLAIM_SEQ]
    cmp rax, rcx
    jb .no_resize

    ; Double the slot count, clamped to ROCK_MAX_TOPIC_BYTES.
    lea r14, [r13 * 2]
    mov r15, [r12 + HDR_MSG_SIZE]
    mov rax, [max_topic_bytes]
    sub rax, TOPIC_HEADER_SIZE
    xor edx, edx
    div r15
    cmp r14, rax
    jbe .geom_ok
    mov r14, rax
.geom_ok:
    cmp r14, r13
    jbe .ceiling

    mov rax, r14                  ; RBX = new map size
    mul r15
    add rax, TOPIC_HEADER_SIZE
    mov rbx, rax

    ; Locate the registry entry that owns this mapping.
    lea rdi, [topic_registry]
    xor ecx, ecx
.find_entry:
    cmp rcx, [topic_count]
    jae .fail
    cmp qword [rdi + TOPIC_ENTRY_MMAP_OFF], r12
    je .entry_found
    add rdi, TOPIC_ENTRY_SIZE
    inc rcx
    jmp .find_entry

.entry_found:
    push rdi
    push rcx
    mov rax, SYS_FTRUNCATE
    mov rdi, [rdi + TOPIC_ENTRY_FD_OFF]
    mov rsi, rbx
    syscall
    pop rcx
    pop rdi
    test rax, rax
    js .fail

    mov rax, SYS_MREMAP
    push rdi                    ; registry entry survives the syscall
    push rcx                    ; slot index (syscall destroys RCX)
    mov rdi, r12
    mov rsi, [r12 + HDR_MAP_SIZE]
    mov rdx, rbx
    mov r10, MREMAP_MAYMOVE
    xor r8, r8
    syscall
    pop rcx
    pop rdi
    cmp rax, -1
    je .fail

    ; Publish the new geometry and resync the registry metadata.
    mov [rax + HDR_MAX_MSGS], r14
    mov [rax + HDR_MAP_SIZE], rbx
    mov [rdi + TOPIC_ENTRY_MMAP_OFF], rax
    mov [topic_map_size + rcx*8], rbx
    mov rdx, 1
    jmp .exit

.ceiling:
    ; At the ceiling: the next claim past max_messages is a 507.
    mov rax, [r12 + HDR_CLAIM_SEQ]
    cmp rax, r13
    jae .fail
.no_resize:
    mov rax, r12
    xor edx, edx
    jmp .exit
.fail:
    mov rax, r12
    mov rdx, -1
.exit:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
