/**
 * Unit Test for: src/routers/trace_context.asm
 *
 * capture_traceparent must accept only a well-formed 55-byte W3C value
 * (case-insensitive name, CR/LF terminator before the body, '-' at offsets
 * 2/35/52) and write_trace_meta must stamp it into a Slot v2 preamble.
 */
// ASM: src/routers/trace_context.asm

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* The module reads this global; the engine defines it in globals.asm. */
uint64_t req_traceparent_ptr = 0;

extern void capture_traceparent(const uint8_t *request, const uint8_t *body);
extern void write_trace_meta(uint8_t *has_trace);

static const char VALID[] =
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01";

static void check_capture(const char *request, size_t len, int expect_found,
                          const char *needle)
{
    req_traceparent_ptr = 0xDEAD;
    capture_traceparent((const uint8_t *)request,
                        (const uint8_t *)request + len);
    if (expect_found) {
        assert(req_traceparent_ptr != 0);
        assert(req_traceparent_ptr != 0xDEAD);
        assert(memcmp((const void *)(uintptr_t)req_traceparent_ptr,
                      needle, 55) == 0);
    } else {
        assert(req_traceparent_ptr == 0);
    }
}

int main(void)
{
    char buf[512];
    int n;

    /* Valid header after other headers, canonical name. */
    n = snprintf(buf, sizeof(buf),
                 "POST /pub/x HTTP/1.1\r\nHost: h\r\nTraceparent: %s\r\n\r\nbody",
                 VALID);
    check_capture(buf, (size_t)n, 1, VALID);

    /* Lowercase name plus optional whitespace after the colon. */
    n = snprintf(buf, sizeof(buf),
                 "POST /pub/x HTTP/1.1\r\ntraceparent:   %s\r\n\r\nbody", VALID);
    check_capture(buf, (size_t)n, 1, VALID);

    /* Absent header. */
    n = snprintf(buf, sizeof(buf), "POST /pub/x HTTP/1.1\r\nHost: h\r\n\r\nbody");
    check_capture(buf, (size_t)n, 0, NULL);

    /* Short value. */
    n = snprintf(buf, sizeof(buf),
                 "POST /pub/x HTTP/1.1\r\ntraceparent: 00-short\r\n\r\nbody");
    check_capture(buf, (size_t)n, 0, NULL);

    /* Exactly 55 bytes but no hyphens at 2/35/52. */
    char nodash[56];
    memset(nodash, '0', 55);
    nodash[55] = '\0';
    n = snprintf(buf, sizeof(buf),
                 "POST /pub/x HTTP/1.1\r\ntraceparent: %s\r\n\r\nbody", nodash);
    check_capture(buf, (size_t)n, 0, NULL);

    /* 54 shaped bytes: the CRLF pair starts at offset 54, not 55. */
    char short54[64];
    memcpy(short54, "00-", 3);
    memset(short54 + 3, 'a', 32);
    short54[35] = '-';
    memset(short54 + 36, 'b', 16);
    short54[52] = '-';
    short54[53] = '0';
    short54[54] = '\0';
    n = snprintf(buf, sizeof(buf),
                 "POST /pub/x HTTP/1.1\r\ntraceparent: %s\r\n\r\nbody", short54);
    check_capture(buf, (size_t)n, 0, NULL);

    /* Header truncated right at the end of the block (< 55 bytes left). */
    n = snprintf(buf, sizeof(buf),
                 "POST /pub/x HTTP/1.1\r\nHost: h\r\ntraceparent: 00-abc\r\n\r\nbody");
    check_capture(buf, (size_t)n, 0, NULL);

    /* Slot v2 preamble stamping: HasTrace=1 + exact 55-byte copy. */
    uint8_t slot[128];
    memset(slot, 0xAA, sizeof(slot));
    req_traceparent_ptr = (uint64_t)(uintptr_t)VALID;
    write_trace_meta(slot + 9);
    assert(slot[9] == 1);
    assert(memcmp(slot + 10, VALID, 55) == 0);

    /* No captured trace: HasTrace=0 and a fully zeroed traceparent field. */
    memset(slot, 0xAA, sizeof(slot));
    req_traceparent_ptr = 0;
    write_trace_meta(slot + 9);
    assert(slot[9] == 0);
    for (int i = 0; i < 55; i++) {
        assert(slot[10 + i] == 0);
    }

    printf("[PASS] trace_context capture and Slot v2 stamping\n");
    return 0;
}
