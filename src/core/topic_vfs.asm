; ==============================================================================
; FILE: topic_vfs.asm
; MODULE: Topic Virtual File System
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Maps topic files and enforces Header v2 disk authority. New files are
;   provisioned from the rt_* creation defaults; existing files are validated
;   strictly and rejected (never reinterpreted) when they carry v1 bytes.
;
; INPUTS:
;   - create_new_topic: RDI = 16-byte null-padded topic name.
;
; OUTPUTS & FLAGS:
;   - create_new_topic: RAX = mmap base (0 on failure), RDX = topic fd.
;   - flush_topic: RDI = mmap base.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: rt_msg_size, rt_max_messages, rt_key_size, registry_insert.
; ==============================================================================
%include "config.inc"

extern rt_msg_size
extern rt_max_messages
extern rt_key_size
extern registry_insert
extern crc32_guard_recover
extern offset_idx_open
extern offset_idx_flush
extern topic_idx_base
extern worker_id
extern open_provisioned_topic
extern retention_grow

section .data
    dir_topics      db "topics", 0
    topics_slash    db "topics/", 0
    topic_ext       db ".log", 0
    DIR_MODE          equ 0755o
    O_RDWR            equ 2
    O_RDWR_CREAT_EXCL equ 70       ; O_RDWR | O_CREAT | O_EXCL
    ENOENT            equ 2
    EEXIST            equ 17
    reject_msg      db "ERROR: v1/corrupt topic file rejected", 10
    reject_msg_len  equ $ - reject_msg

section .bss
    topic_path_buf  resb 128

section .text
    global vfs_init
    global create_new_topic
    global flush_topic
    global build_path_from_name

; -----------------------------------------------------------------------------
; vfs_init: Ensures the data directory exists.
; -----------------------------------------------------------------------------
vfs_init:
    push rbp
    mov rbp, rsp
    mov rax, SYS_MKDIR
    lea rdi, [rel dir_topics]
    mov rsi, DIR_MODE
    syscall
    pop rbp
    ret

; -----------------------------------------------------------------------------
; build_path_from_name: Constructs "topics/[name].log" from R12.
; -----------------------------------------------------------------------------
build_path_from_name:
    lea rdi, [topic_path_buf]
    lea rsi, [topics_slash]
    mov rcx, 7
    cld
    rep movsb

    mov rsi, r12
    mov rcx, 16
.l1:
    lodsb
    test al, al
    jz .l2
    stosb
    loop .l1
.l2:
    lea rsi, [topic_ext]
    mov rcx, 5
    rep movsb
    ret

; -----------------------------------------------------------------------------
; create_new_topic: Maps a topic file and enforces Header v2 disk authority.
; Input:  RDI = Pointer to 16-byte null-padded topic name
; Output: RAX = Mmap Base Pointer (0 on failure)
;         RDX = Topic File Descriptor (0 on failure, kept open for sendfile)
; -----------------------------------------------------------------------------
create_new_topic:
    push rbp
    mov rbp, rsp
    push r12
    push r13
    push r14
    push r15
    push rbx
    sub rsp, 8                 ; [rsp] = mapping length (keeps RSP aligned)

    mov r13, -1                 ; Sentinel: no FD opened yet
    mov r12, rdi
    call build_path_from_name

    ; 1. OPEN an existing file first. Only a truly nonexistent path is
    ;    created, so a zero-length/corrupt legacy file is rejected instead of
    ;    being silently re-provisioned as v2.
    mov rax, SYS_OPEN
    lea rdi, [topic_path_buf]
    mov rsi, O_RDWR
    mov rdx, 0644o
    syscall
    test rax, rax
    jns .opened_existing
    cmp rax, -ENOENT
    jne .fail

    mov rax, SYS_OPEN
    lea rdi, [topic_path_buf]
    mov rsi, O_RDWR_CREAT_EXCL
    mov rdx, 0644o
    syscall
    test rax, rax
    jns .created
    cmp rax, -EEXIST
    jne .fail
    ; Lost the creation race against a sibling worker: wait for the winner's
    ; complete Header v2 and reopen it (never re-truncate an "LRC2" topic).
    lea rdi, [topic_path_buf]
    call open_provisioned_topic
    test rax, rax
    js .fail
    jmp .opened_existing
.created:
    mov r13, rax
    jmp .provision

.opened_existing:
    mov r13, rax

    ; 2. File size via SEEK_END.
    mov rax, SYS_LSEEK
    mov rdi, r13
    xor rsi, rsi
    mov rdx, 2
    syscall
    test rax, rax
    js .fail
    test rax, rax
    jz .reject_unmapped         ; 0-byte file: corrupt, never reinterpret
    mov [rsp], rax               ; Mapping length for an existing file
    xor r14, r14                 ; Flag: existing file
    jmp .do_mmap

    ; 3. New file: provision from rt_* creation defaults.
.provision:
    mov rax, [rt_max_messages]
    mov rbx, [rt_msg_size]
    mul rbx
    add rax, TOPIC_HEADER_SIZE
    mov [rsp], rax

    mov rax, SYS_FTRUNCATE
    mov rdi, r13
    mov rsi, [rsp]
    syscall
    test rax, rax
    js .fail
    mov r14, 1                   ; Flag: new file

    ; 4. MEMORY MAPPING
.do_mmap:
    mov rax, SYS_MMAP
    xor rdi, rdi
    mov rsi, [rsp]
    mov rdx, 3                  ; PROT_READ | PROT_WRITE
    mov r10, 1                  ; MAP_SHARED
    mov r8, r13
    xor r9, r9
    syscall
    cmp rax, -1
    je .fail
    mov r15, rax                ; R15 = mmap base

    test r14, r14
    jz .validate_existing

    ; --- Header v2 tattoo (bytes 64..255 stay zero from ftruncate) ---
    mov qword [r15 + HDR_CLAIM_SEQ], 0
    mov rbx, [rt_msg_size]
    mov [r15 + HDR_MSG_SIZE], rbx
    mov rbx, [rt_max_messages]
    mov [r15 + HDR_MAX_MSGS], rbx
    mov rbx, [rt_key_size]
    mov [r15 + HDR_KEY_SIZE], rbx
    mov dword [r15 + HDR_MAGIC], TOPIC_MAGIC_V2
    mov dword [r15 + HDR_VERSION], TOPIC_VERSION_V2
    mov rax, [rsp]
    mov [r15 + HDR_MAP_SIZE], rax
    mov qword [r15 + HDR_COMMITTED_TAIL], 0
    mov qword [r15 + HDR_CONSUMER_HEAD], 0
    ; Story 4.3: disk authority for ring vs. append-only grow across restarts.
    cmp qword [retention_grow], 0
    je .no_grow_flag
    mov dword [r15 + HDR_FLAGS], FLAG_RETENTION_GROW
.no_grow_flag:
    jmp .register

    ; --- Strict v1/corrupt rejection (no silent reinterpretation) ---
.validate_existing:
    mov rbx, [rsp]
    cmp rbx, TOPIC_HEADER_SIZE
    jb .reject
    cmp dword [r15 + HDR_MAGIC], TOPIC_MAGIC_V2
    jne .reject
    cmp dword [r15 + HDR_VERSION], TOPIC_VERSION_V2
    jne .reject
    mov rax, [r15 + HDR_MAP_SIZE]
    cmp rax, TOPIC_HEADER_SIZE
    jb .reject
    cmp rbx, rax
    jb .reject

    ; Quiesced boot recovery before any worker can touch the topic.
    ; Sibling workers wait for Worker 0: only it runs the destructive repair.
    cmp qword [worker_id], 0
    jne .register
    mov rdi, r15
    call crc32_guard_recover

.register:
    ; Companion consumer-offset index first: a failure here must not leave a
    ; half-registered topic behind (the registry has no removal path).
    mov rdi, r12
    call offset_idx_open
    test rax, rax
    jz .idx_fail
    mov rbx, rax                ; RBX = idx base (preserved by registry_insert)

    ; Keep the FD open for zero-copy sendfile delivery.
    mov rdi, r12
    mov rsi, r15
    mov rdx, r13
    mov rcx, [rsp]
    call registry_insert
    test rax, rax
    jz .register_fail

    ; Parallel metadata for the exact sorted slot (RDX from registry_insert).
    mov [topic_idx_base + rdx*8], rbx

    mov rax, r15                ; RAX = Mmap Base (Success)
    mov rdx, r13                ; RDX = Topic FD
    jmp .exit

.register_fail:
    ; A full registry must not leak an unreachable mapping.
    mov rdi, rbx
    call offset_idx_flush
    mov rax, SYS_MUNMAP
    mov rdi, r15
    mov rsi, [rsp]
    syscall
    jmp .fail

.idx_fail:
    ; No idx mapping was created: release the topic mapping and its FD.
    mov rax, SYS_MUNMAP
    mov rdi, r15
    mov rsi, [rsp]
    syscall
    jmp .fail

.reject_unmapped:
    xor r15, r15                ; Nothing mapped yet
.reject:
    mov rax, SYS_WRITE
    mov rdi, 2                  ; stderr
    lea rsi, [rel reject_msg]
    mov rdx, reject_msg_len
    syscall
    test r15, r15
    jz .reject_close
    mov rax, SYS_MUNMAP
    mov rdi, r15
    mov rsi, [rsp]
    syscall
.reject_close:
    mov rax, SYS_CLOSE
    mov rdi, r13
    syscall
    mov rax, SYS_EXIT_GROUP
    mov rdi, 1
    syscall

.fail:
    cmp r13, -1
    je .fail_no_fd
    mov rax, SYS_CLOSE
    mov rdi, r13
    syscall
.fail_no_fd:
    xor rax, rax
    xor rdx, rdx
.exit:
    add rsp, 8
    pop rbx
    pop r15
    pop r14
    pop r13
    pop r12
    leave
    ret

; -----------------------------------------------------------------------------
; flush_topic: MSYNC the full mapping using the Header v2 map_size.
; -----------------------------------------------------------------------------
flush_topic:
    mov rsi, [rdi + HDR_MAP_SIZE]
    mov rax, SYS_MSYNC
    mov rdx, MS_SYNC
    syscall
    ret
