; ==============================================================================
; FILE: node_identity.asm
; MODULE: Stable Node Identity from Pod Ordinal
; SUBSYSTEM: utils
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Hydrates the grid node_id from the StatefulSet pod name injected through
;   the Kubernetes Downward API (ROCK_POD_NAME=la-roca-engine-7 -> 7), so the
;   highest-NodeID election stays stable across pod reschedules. The explicit
;   ROCK_NODE_ID override is applied by the caller (cluster_config) first.
;
; INPUTS:
;   - RDI: envp array pointer.
;
; OUTPUTS & FLAGS:
;   - RAX: 1 when node_id was hydrated from the pod ordinal; 0 when the
;     caller must keep the default identity (missing/invalid ROCK_POD_NAME).
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
;
; PRESERVED (Callee-Saved Maintained):
;   RBX, RBP, R12-R15.
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: get_env, parse_pod_ordinal, node_id.
; ==============================================================================
%include "config.inc"

extern get_env
extern parse_pod_ordinal
extern node_id

section .data
    env_pod_name      db "ROCK_POD_NAME", 0
    warn_no_ordinal   db "node_identity: ROCK_POD_NAME lacks a valid trailing ordinal; keeping default node_id", 10
    warn_no_ordinal_l equ $ - warn_no_ordinal

section .text
    global derive_pod_identity

; -----------------------------------------------------------------------------
; derive_pod_identity: ROCK_POD_NAME -> node_id (O(1) heartbeat slot kept stable).
; -----------------------------------------------------------------------------
derive_pod_identity:
    push rbp
    mov rbp, rsp
    push r12
    push r13

    mov r12, rdi                ; envp

    lea rdi, [env_pod_name]
    mov rsi, r12
    call get_env
    test rax, rax
    jz .keep_default
    mov rdi, rax
    call parse_pod_ordinal
    cmp rax, -1
    je .warn_invalid

    mov [node_id], rax          ; stable slot: heartbeats commit at NodeID * 16
    mov rax, 1
    jmp .exit

.warn_invalid:
    DO_SYS_WRITE 1, warn_no_ordinal, warn_no_ordinal_l
.keep_default:
    xor eax, eax
.exit:
    pop r13
    pop r12
    pop rbp
    ret
