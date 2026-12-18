; -----------------------------------------------------------------------------
; Module: src/routers/handle_sub.asm
; Project: La Roca Micro-PubSub
; Responsibility: Parse HTTP GET, Lazy-Load Topic if missing, extract message
;                 AND its Routing Key, and build the HTTP response.
; -----------------------------------------------------------------------------
%include "config.inc"

extern registry_find
extern registry_find_lower_bound
extern create_new_topic
extern locate_message
extern capture_roca_group
extern offset_idx_get
extern offset_idx_commit
extern topic_idx_base

section .data
    res_400         db "HTTP/1.1 400 Bad Request", 13, 10
                    db "Content-Length: 0", 13, 10, 13, 10
    res_400_len     equ $ - res_400

    res_404         db "HTTP/1.1 404 Not Found", 13, 10
                    db "Content-Length: 0", 13, 10, 13, 10
    res_404_len     equ $ - res_404

    res_500         db "HTTP/1.1 500 Internal Error", 13, 10
                    db "Content-Length: 0", 13, 10, 13, 10
    res_500_len     equ $ - res_500

    res_200_head    db "HTTP/1.1 200 OK", 13, 10
                    db "Content-Type: application/octet-stream", 13, 10
    res_200_head_l  equ $ - res_200_head

    res_key_head    db "X-Roca-Key: "
    res_key_head_l  equ $ - res_key_head

    res_trace_head  db "traceparent: "
    res_trace_head_l equ $ - res_trace_head

    res_crlf        db 13, 10
    res_len_head    db "Content-Length: "
    res_len_head_l  equ $ - res_len_head

section .bss
    sub_payload_buf resb 8192       ; Internal buffer for payload
    sub_key_buf     resb 256        ; Internal buffer for routing key
    http_out_buf    resb 16384      ; Increased buffer for HTTP response
    sendfile_offset resq 1          ; off_t for sys_sendfile zero-copy path
    sub_group_status resq 1        ; X-Roca-Group: -1 absent, -2 invalid, else id
    sub_group_id    resq 1         ; Validated consumer group id
    sub_topic_idx   resq 1         ; Sorted registry slot of the active topic
    sub_idx_base    resq 1         ; <topic>.idx mapping for the active topic
    sub_target_seq  resq 1         ; Sequence being delivered (commit = +1)
    sub_commit      resq 1         ; 1 = commit the offset after a full send

section .text
    global handle_sub

; -----------------------------------------------------------------------------
; handle_sub: Processes /sub/[topic]/[sequence] requests.
; Input: RDI = Client Socket FD, RSI = Request Buffer Pointer
; -----------------------------------------------------------------------------
handle_sub:
    push rbp
    mov rbp, rsp
    sub rsp, 16                 ; Local Stack Buffer: Topic Name

    push r12
    push r13
    push r14
    push r15
    push rbx

    mov r12, rdi                ; Client Socket FD
    mov r13, rsi                ; Request Buffer Pointer

    ; Bounded capture of the consumer-group header (http_buffer is 4096 B).
    mov qword [sub_commit], 0
    mov rdi, r13
    mov rsi, 4096
    call capture_roca_group
    mov [sub_group_status], rax

    ; =========================================================================
    ; 1. EXTRACT TOPIC NAME
    ; =========================================================================
    lea rsi, [r13 + 9]          ; Skip "GET /sub/"
    lea rdi, [rbp - 16]

    xor rax, rax
    mov qword [rdi], rax
    mov qword [rdi + 8], rax

    mov rcx, 16
.extract_name:
    mov al, byte [rsi]
    cmp al, '/'
    je .do_lookup
    cmp al, ' '
    je .do_lookup              ; Group-only form: GET /sub/<topic> HTTP/1.1
    mov [rdi], al
    inc rsi
    inc rdi
    dec rcx
    jnz .extract_name

    cmp byte [rsi], '/'
    jne .send_400

    ; =========================================================================
    ; 2. REGISTRY LOOKUP & LAZY LOAD
    ; =========================================================================
.do_lookup:
    push rsi
    lea rdi, [rbp - 16]
    call registry_find
    pop rsi
    test rax, rax
    jnz .found_it

    push rsi
    lea rdi, [rbp - 16]
    call create_new_topic
    pop rsi
    test rax, rax
    jz .send_400

.found_it:
    mov r14, rax                ; r14 = Topic Mmap Base Pointer
    mov rbx, rdx                ; rbx = Topic File Descriptor (for sendfile)

    ; Sorted slot for the parallel idx_base array (L1 registry stays 32 B).
    push rsi
    lea rdi, [rbp - 16]
    call registry_find_lower_bound
    mov [sub_topic_idx], rax
    pop rsi

    ; =========================================================================
    ; 3. RESOLVE TARGET SEQUENCE (explicit seek or stateful group resume)
    ; =========================================================================
    mov rax, [sub_group_status]
    cmp rax, -2
    je .send_400               ; Malformed / out-of-range X-Roca-Group

    cmp byte [rsi], ' '
    je .group_resume           ; GET /sub/<topic> [space]

    inc rsi                     ; Skip '/'
    mov al, byte [rsi]
    cmp al, ' '
    je .send_400

    xor r15, r15                ; Sequence accumulator

.parse_seq:
    movzx rax, byte [rsi]
    cmp al, ' '
    je .do_consume
    cmp al, '0'
    jb .send_400
    cmp al, '9'
    ja .send_400
    sub al, '0'
    imul r15, 10
    add r15, rax
    inc rsi
    jmp .parse_seq

.group_resume:
    ; Stateful resume requires a valid group header; target = idx[group].
    cmp rax, 0
    jl .send_400
    mov rcx, [sub_topic_idx]
    mov rdi, [topic_idx_base + rcx*8]
    test rdi, rdi
    jz .send_500
    mov rsi, rax
    call offset_idx_get
    mov r15, rax

    ; =========================================================================
    ; 4. WAIT-FREE CONSUMPTION (With Key Extraction)
    ; =========================================================================
.do_consume:
    mov [sub_target_seq], r15

    ; Group context: a valid header arms the post-sendfile commit below.
    mov rax, [sub_group_status]
    test rax, rax
    js .no_group
    mov rcx, [sub_topic_idx]
    mov rdi, [topic_idx_base + rcx*8]
    test rdi, rdi
    jz .send_500
    mov [sub_idx_base], rdi
    mov [sub_group_id], rax
.no_group:

    ; Clean the Key Buffer first
    lea rdi, [sub_key_buf]
    mov rcx, 32                 ; Clear 256 bytes (32 * 8)
    xor rax, rax
    rep stosq

    ; Locate the message slot (zero-copy: no payload copied to user space)
    mov rdi, r14                ; Mmap Base Pointer
    mov rsi, r15                ; Requested Sequence ID
    call locate_message

    test rax, rax
    jz .send_404                ; Not ready / not found

    mov [sendfile_offset], rax  ; off_t payload offset in the topic file
    mov r15, rdx                ; r15 = payload length

    ; Only a found slot may arm the offset commit.
    mov rcx, [sub_group_status]
    test rcx, rcx
    js .no_commit_arm
    mov qword [sub_commit], 1
.no_commit_arm:

    ; Slot offset from the mmap base, shared by key and trace metadata reads.
    mov r9, rax
    sub r9, SLOT_PREAMBLE_SIZE
    sub r9, [r14 + HDR_KEY_SIZE]       ; r9 = slot offset

    ; =========================================================================
    ; 5. EXTRACT ROUTING KEY DIRECTLY FROM MMAP (slot + 73)
    ; =========================================================================
    cmp qword [r14 + HDR_KEY_SIZE], 0
    jle .build_headers          ; No key configured

    lea rsi, [r14 + r9 + SLOT_PREAMBLE_SIZE] ; key source = slot + preamble
    lea rdi, [sub_key_buf]
    mov rcx, [r14 + HDR_KEY_SIZE]
    cld
    rep movsb

    ; =========================================================================
    ; 6. BUILD HTTP HEADERS (payload is sent separately via sendfile)
    ; =========================================================================
.build_headers:
    lea rdi, [http_out_buf]     ; Dest for HTTP Packet

    ; Copy Response Header Start
    lea rsi, [rel res_200_head]
    mov rcx, res_200_head_l
    rep movsb

    ; --- INJECT TRACEPARENT HEADER (only when the slot carries one) ---
    cmp byte [r14 + r9 + SLOT_HAS_TRACE_OFF], 1
    jne .skip_trace_header
    lea rsi, [rel res_trace_head]
    mov rcx, res_trace_head_l
    rep movsb
    lea rsi, [r14 + r9 + SLOT_TRACEPARENT_OFF]
    mov rcx, TRACEPARENT_SIZE
    rep movsb
    mov word [rdi], 0x0A0D
    add rdi, 2
.skip_trace_header:

    ; --- INJECT CUSTOM KEY HEADER (If exists) ---
    cmp qword [r14 + HDR_KEY_SIZE], 0
    jle .skip_key_header        ; No key configured

    cmp byte [sub_key_buf], 0
    je .skip_key_header         ; Key is empty

    ; Copy "X-Roca-Key: "
    lea rsi, [rel res_key_head]
    mov rcx, res_key_head_l
    rep movsb

    ; Copy the actual key (until null-terminator or the topic's key width)
    lea rsi, [sub_key_buf]
    mov rcx, [r14 + HDR_KEY_SIZE]
.copy_key_loop:
    lodsb
    test al, al                 ; Check for null-terminator
    jz .finish_key
    stosb                       ; Write to HTTP packet
    dec rcx
    jnz .copy_key_loop
.finish_key:

    ; Add CRLF after key header
    mov word [rdi], 0x0A0D
    add rdi, 2

.skip_key_header:
    ; --- INJECT CONTENT-LENGTH ---
    lea rsi, [rel res_len_head]
    mov rcx, res_len_head_l
    rep movsb

    ; Convert Content-Length to ASCII
    mov rax, r15
    mov r8, 10
    lea r9, [http_out_buf + 2048]
    mov r10, r9
.itoa_loop:
    xor rdx, rdx
    div r8
    add dl, '0'
    dec r9
    mov byte [r9], dl
    test rax, rax
    jnz .itoa_loop

    ; Copy ASCII length
    mov rsi, r9
    mov rcx, r10
    sub rcx, r9
    rep movsb

    ; Finalize HTTP Headers (Double CRLF: \r\n\r\n)
    mov dword [rdi], 0x0A0D0A0D
    add rdi, 4

    ; =========================================================================
    ; 7. TRANSMISSION: headers via sys_write, payload via zero-copy sys_sendfile
    ; =========================================================================
    ; Send headers
    mov rdx, rdi
    lea rsi, [http_out_buf]
    sub rdx, rsi                ; header bytes count

    mov rax, SYS_WRITE
    mov rdi, r12
    syscall

    ; Zero-copy payload: sendfile(out_fd, in_fd, &offset, count)
    ; Loop to handle short writes: the kernel advances *sendfile_offset by the
    ; number of bytes actually sent, so the next iteration continues where the
    ; previous one stopped. A non-positive return (0 = EOF, <0 = error) ends
    ; the loop instead of hanging the client on a truncated body.
.sendfile_loop:
    mov rax, SYS_SENDFILE
    mov rdi, r12                 ; out_fd = client socket
    mov rsi, rbx                 ; in_fd  = topic file descriptor
    lea rdx, [sendfile_offset]   ; pointer to off_t offset (updated by kernel)
    mov r10, r15                 ; count = remaining payload length
    syscall
    test rax, rax
    jle .exit                    ; 0 = EOF, <0 = error; stop sending
    sub r15, rax                 ; r15 -= bytes sent this round
    jg .sendfile_loop            ; more payload to send
    jmp .exit

.send_400:
    mov rax, SYS_WRITE
    mov rdi, r12
    lea rsi, [rel res_400]
    mov rdx, res_400_len
    syscall
    jmp .exit

.send_404:
    mov rax, SYS_WRITE
    mov rdi, r12
    lea rsi, [rel res_404]
    mov rdx, res_404_len
    syscall
    jmp .exit

.send_500:
    mov rax, SYS_WRITE
    mov rdi, r12
    lea rsi, [rel res_500]
    mov rdx, res_500_len
    syscall

.exit:
    ; =========================================================================
    ; 8. AT-LEAST-ONCE OFFSET COMMIT (only after the full payload was sent)
    ; =========================================================================
    cmp qword [sub_commit], 0
    je .exit_done
    test r15, r15
    jnz .exit_done             ; Short/aborted sendfile: keep offset for retry
    mov rdi, [sub_idx_base]
    mov rsi, [sub_group_id]
    mov rdx, [sub_target_seq]
    inc rdx
    call offset_idx_commit

    ; Group 0 is the ring backpressure authority: monotonic max head.
    cmp qword [sub_group_id], 0
    jne .exit_done
    mov rdx, [sub_target_seq]
    inc rdx
    mov rax, [r14 + HDR_CONSUMER_HEAD]
.cas_retry:
    cmp rax, rdx
    jae .exit_done
    lock cmpxchg [r14 + HDR_CONSUMER_HEAD], rdx
    jne .cas_retry

.exit_done:
    pop rbx
    pop r15
    pop r14
    pop r13
    pop r12
    add rsp, 16                 ; Reclaim local stack
    pop rbp
    ret