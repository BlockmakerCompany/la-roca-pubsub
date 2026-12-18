/**
 * T2.1.1 - Pure C Unit Test: Hardware vs. Scalar CRC32C.
 *
 * Hashes empty, 1 B, 7 B, 8 B, 64 B and 167 B vectors through crc32_compute
 * with sse42_supported forced to 0 (scalar) and, when the host CPU really
 * supports SSE4.2, forced to 1 (hardware). Both paths must match a bitwise
 * Castagnoli reference implementation (RFC 3720), including chained updates.
 */
// ASM: src/core/crc32_guard.asm
// DEPS: src/core/crc32.asm

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* The module reads this flag; the engine defines it in globals.asm. */
uint8_t sse42_supported = 0;

extern uint32_t crc32_compute(const uint8_t *ptr, uint64_t len);
extern uint32_t crc32_update(uint32_t crc, const uint8_t *ptr, uint64_t len);

#define CRC32C_POLY 0x82F63B78u
#define CRC32C_SEED 0xFFFFFFFFu

static uint32_t ref_crc32c(const uint8_t *p, size_t n)
{
    uint32_t crc = CRC32C_SEED;
    for (size_t i = 0; i < n; i++) {
        crc ^= p[i];
        for (int bit = 0; bit < 8; bit++) {
            uint32_t mask = (uint32_t)-(int32_t)(crc & 1u);
            crc = (crc >> 1) ^ (CRC32C_POLY & mask);
        }
    }
    return ~crc;
}

static int host_has_sse42(void)
{
#if defined(__x86_64__) && defined(__GNUC__)
    __builtin_cpu_init();
    return __builtin_cpu_supports("sse4.2") ? 1 : 0;
#else
    return 0;
#endif
}

static void check_vector(const char *label, const uint8_t *p, size_t n)
{
    uint32_t expected = ref_crc32c(p, n);

    sse42_supported = 0;
    assert(crc32_compute(p, n) == expected);

    /* Chained updates with an explicit raw seed must agree with one-shot. */
    for (size_t split = 0; split <= n; split++) {
        uint32_t state = crc32_update(CRC32C_SEED, p, split);
        state = crc32_update(state, p + split, n - split);
        assert(~state == expected);
    }

    if (host_has_sse42()) {
        sse42_supported = 1;
        assert(crc32_compute(p, n) == expected);
        sse42_supported = 0;
    }
    printf("[PASS] T2.1.1 %-12s len=%3zu crc=0x%08x\n", label, n, expected);
}

int main(void)
{
    static uint8_t big[167];
    for (size_t i = 0; i < sizeof(big); i++) {
        big[i] = (uint8_t)(i * 31 + 7);
    }

    const uint8_t one = 0x00;
    const uint8_t seven[7] = {'1', '2', '3', '4', '5', '6', '7'};
    const uint8_t eight[8] = {'1', '2', '3', '4', '5', '6', '7', '8'};
    const uint8_t nine[9] = {'1', '2', '3', '4', '5', '6', '7', '8', '9'};

    check_vector("empty", big, 0);
    check_vector("1B", &one, 1);
    check_vector("7B", seven, 7);
    check_vector("8B", eight, 8);
    check_vector("64B", big, 64);
    check_vector("167B", big, 167);

    const uint8_t *nine_ptr = nine;
    assert(ref_crc32c(nine_ptr, 9) == 0xE3069283u);
    sse42_supported = 0;
    assert(crc32_compute(nine_ptr, 9) == 0xE3069283u);
    if (host_has_sse42()) {
        sse42_supported = 1;
        assert(crc32_compute(nine_ptr, 9) == 0xE3069283u);
        sse42_supported = 0;
    }
    printf("[PASS] T2.1.1 %-12s len=%3d crc=0x%08x (RFC 3720)\n",
           "\"123456789\"", 9, 0xE3069283u);
    if (!host_has_sse42()) {
        printf("[SKIP] T2.1.1 hardware path (host CPU lacks SSE4.2)\n");
    }
    return 0;
}
