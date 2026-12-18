; ==============================================================================
; FILE: control_plane_tick.asm
; MODULE: Worker-Aware Control Plane Tick
; MODULE TYPE: Orchestration
; SUBSYSTEM: core
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Runs the Raft-Lite FSM and peer reconciliation exactly once per cluster:
;   Worker 0 owns the control plane; sibling workers only serve the data plane
;   from the read-only cluster.idx mapping.
;
; INPUTS:
;   - None (reactor calls it once per epoll cycle).
; OUTPUTS & FLAGS:
;   - None (void).
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED: RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: Requires 16-byte aligned RSP before the CALL.
;   - Externs: raft_fsm, peer_reconcile, worker_id.
; ==============================================================================
%include "config.inc"

extern raft_fsm
extern peer_reconcile
extern worker_id

section .text
    global control_plane_tick

control_plane_tick:
    cmp qword [worker_id], 0
    jne .done                  ; Siblings never mutate the control plane
    sub rsp, 8                 ; Keep RSP 16-byte aligned for the calls
    call raft_fsm
    call peer_reconcile
    add rsp, 8
.done:
    ret
