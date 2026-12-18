; ==============================================================================
; FILE: meta_json.asm
; MODULE: Dynamic Topology JSON Builder
; SUBSYSTEM: handlers
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Scans cluster.idx and serializes every ALIVE node into a compact JSON
;   document. The buffer is fixed and overflow-checked; oversized clusters are
;   safely truncated before the closing brackets.
;
; INPUT REGISTERS / STACK:
;   None.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: JSON body length in bytes.
;   - meta_body_buf: Contains the generated document.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: 16-byte aligned before calls.
;
; DEPENDENCIES / EXTERNS:
;   u32_itoa, cluster_idx_ptr, leader_id.
; ==============================================================================
%include "config.inc"

extern u32_itoa
extern cluster_idx_ptr
extern leader_id
extern format_node_ip
extern concrete_grid_meta_fields

section .data
    json_prefix     db '{"cluster_size":'
    json_prefix_l   equ $ - json_prefix
    json_leader     db ',"leader":'
    json_leader_l   equ $ - json_leader
    json_nodes      db ',"nodes":['
    json_nodes_l    equ $ - json_nodes
    json_entry_id   db '{"id":'
    json_entry_id_l equ $ - json_entry_id
    json_entry_part db ',"part":'
    json_entry_part_l equ $ - json_entry_part
    json_entry_ip   db ',"ip":"'
    json_entry_ip_l equ $ - json_entry_ip
    json_comma      db ','
    json_close_obj  db '}'
    json_close_arr  db ']}'

section .bss
    global meta_body_buf
    meta_body_buf   resb META_BODY_SIZE
    meta_ip_scratch resb 16

section .text
    global build_meta_json

; -----------------------------------------------------------------------------
; build_meta_json: Materials the live topology document.
; -----------------------------------------------------------------------------
build_meta_json:
    push rbp
    mov rbp, rsp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8

    ; Pass 1: count ALIVE nodes.
    xor r13, r13
    xor r14, r14
.count_loop:
    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    test dword [rax + HB_FLAGS], FLAG_ALIVE
    jz .count_next
    inc r13
.count_next:
    inc r14
    cmp r14, MAX_NODES
    jb .count_loop

    lea r12, [meta_body_buf]
    mov rdi, r12

    lea rsi, [json_prefix]
    mov rcx, json_prefix_l
    rep movsb
    mov eax, r13d
    call u32_itoa

    lea rsi, [json_leader]
    mov rcx, json_leader_l
    rep movsb
    mov eax, dword [leader_id]
    call u32_itoa

    lea rsi, [json_nodes]
    mov rcx, json_nodes_l
    rep movsb

    ; Pass 2: emit alive entries with a hard buffer ceiling.
    xor r14, r14
    xor r15, r15                ; first-entry flag
.emit_loop:
    cmp r14, MAX_NODES
    jae .close_doc

    mov rax, rdi
    sub rax, r12
    cmp rax, META_BODY_SIZE - 64
    jae .close_doc

    mov rax, r14
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    test dword [rax + HB_FLAGS], FLAG_ALIVE
    jz .emit_next

    test r15, r15
    jz .no_comma
    mov byte [rdi], ','
    inc rdi
.no_comma:
    mov r15, 1

    lea rsi, [json_entry_id]
    mov rcx, json_entry_id_l
    rep movsb
    mov eax, r14d
    call u32_itoa

    lea rsi, [json_entry_part]
    mov rcx, json_entry_part_l
    rep movsb
    mov eax, r14d
    shl rax, 4
    add rax, qword [cluster_idx_ptr]
    mov eax, dword [rax + HB_PARTITIONS]
    call u32_itoa

    ; Epic 5: live Grid state/lag/util straight from Concrete SHM.
    mov esi, r14d
    call concrete_grid_meta_fields
    mov rdi, rax

    ; Story 1.9: expose the live registry address of this node, when known.
    mov rbx, rdi                ; cursor survives the formatter call
    mov rdi, r14
    lea rsi, [meta_ip_scratch]
    call format_node_ip
    test rax, rax
    jz .ip_done
    mov r13, rax                ; ip string length
    mov rdi, rbx
    lea rsi, [json_entry_ip]
    mov rcx, json_entry_ip_l
    rep movsb
    lea rsi, [meta_ip_scratch]
    mov rcx, r13
    rep movsb
    mov byte [rdi], '"'
    inc rdi
    jmp .ip_after
.ip_done:
    mov rdi, rbx
.ip_after:

    mov byte [rdi], '}'
    inc rdi

.emit_next:
    inc r14
    jmp .emit_loop

.close_doc:
    lea rsi, [json_close_arr]
    mov rcx, 2
    rep movsb

    mov rax, rdi
    sub rax, r12
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
