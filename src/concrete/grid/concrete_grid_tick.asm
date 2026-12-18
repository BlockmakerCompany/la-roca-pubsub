; ==============================================================================
; FILE: concrete_grid_tick.asm
; MODULE: Concrete Grid Reactor Tick
; MODULE TYPE: Orchestration
; SUBSYSTEM: concrete/grid
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Runs the Grid control plane exactly once per cluster: Worker 0 publishes
;   owner telemetry and hydrates peers from Concrete SHM; siblings do nothing.
;
; INPUTS:
;   - None.
; OUTPUTS & FLAGS:
;   - None (void).
; CLOBBERS:
;   RAX, RCX, RDX, RSI, RDI, R8-R11.
; PRESERVED:
;   RBX, RBP, R12-R15.
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before every CALL.
;   - Externs: concrete_grid_publish, concrete_grid_sync_peers.
; ==============================================================================
%include "config.inc"

extern concrete_enabled
extern concrete_grid_enabled
extern concrete_grid_publish
extern concrete_grid_sync_peers
extern worker_id

section .text
    global concrete_grid_tick

; -----------------------------------------------------------------------------
; concrete_grid_tick: Worker-0 telemetry publication + peer discovery.
; -----------------------------------------------------------------------------
concrete_grid_tick:
    cmp byte [rel concrete_grid_enabled], 0
    je .done
    cmp byte [rel concrete_enabled], 0
    je .done
    cmp qword [worker_id], 0
    jne .done
    sub rsp, 8                 ; Keep RSP 16-byte aligned for the calls
    call concrete_grid_publish
    call concrete_grid_sync_peers
    add rsp, 8
.done:
    ret
