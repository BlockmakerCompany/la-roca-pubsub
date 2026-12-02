; ==============================================================================
; FILE: key_match.asm
; MODULE: Foreign Partition Key Detector
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Detects whether an HTTP request explicitly targets a foreign partition.
;   Story 1.2 simulates a partition miss when the routing key (X-Roca-Key) or
;   the "partition" query parameter starts with 'F' (Foreign).
;
; INPUT REGISTERS / STACK:
;   - RDI: Raw HTTP request buffer.
;   - RSI: Bytes read.
;
; OUTPUT REGISTERS & FLAGS:
;   - RAX: 1 when a foreign key is present, 0 otherwise.
;
; CLOBBERS (Caller-Saved Destroyed):
;   RAX, RCX, RDX, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK REQUIREMENTS:
;   - Alignment: No calls, no stack frame.
;
; DEPENDENCIES / EXTERNS:
;   None.
; ==============================================================================
%include "config.inc"

section .text
    global is_foreign_key

; -----------------------------------------------------------------------------
; is_foreign_key: Scans HTTP headers (never the body) for a foreign key.
; -----------------------------------------------------------------------------
is_foreign_key:
    push rbx

    mov r8, rdi                 ; r8  = header start
    mov r9, rsi                 ; r9  = remaining bytes
    mov r10, rdi                ; r10 = header end pointer

    ; Find the header/body delimiter; anything after it is payload and ignored.
.find_end:
    cmp r9, 4
    jb .no_headers
    cmp dword [r10], 0x0A0D0A0D
    je .headers_found
    inc r10
    dec r9
    jmp .find_end

.no_headers:
    xor rax, rax
    jmp .exit

.headers_found:
    mov r9, r10
    sub r9, r8                  ; r9 = header length
    cmp r9, 11
    jb .scan_partition

    ; --- Pass 1: X-Roca-Key: ---
    mov rcx, r9
    sub rcx, 11                 ; safe dword-window bound
    mov rdi, r8
.scan_key:
    cmp dword [rdi], 0x6F522D58       ; "X-Ro"
    jne .key_next
    cmp dword [rdi + 4], 0x4B2D6163   ; "ca-K"
    jne .key_next
    mov eax, dword [rdi + 8]
    and eax, 0x00FFFFFF
    cmp eax, 0x003A7965               ; "ey:"
    jne .key_next

    lea rdx, [rdi + 11]
    cmp byte [rdx], ' '
    jne .key_value
    inc rdx
.key_value:
    mov al, byte [rdx]
    cmp al, 'F'
    je .foreign
    cmp al, 'f'
    je .foreign
    jmp .scan_partition
.key_next:
    inc rdi
    dec rcx
    jnz .scan_key

.scan_partition:
    ; --- Pass 2: partition=F... query parameter ---
    cmp r9, 10
    jb .not_foreign
    mov rcx, r9
    sub rcx, 10
    mov rdi, r8
.scan_param:
    mov rax, qword [rdi]
    mov r9, 0x6F69746974726170    ; "partitio" (movabs, imm64)
    cmp rax, r9
    jne .param_next
    cmp word [rdi + 8], 0x3D6E    ; "n="
    jne .param_next
    lea rdx, [rdi + 10]
    mov al, byte [rdx]
    cmp al, 'F'
    je .foreign
    cmp al, 'f'
    je .foreign
    jmp .not_foreign
.param_next:
    inc rdi
    dec rcx
    jnz .scan_param

.not_foreign:
    xor rax, rax
    jmp .exit
.foreign:
    mov rax, 1
.exit:
    pop rbx
    ret
