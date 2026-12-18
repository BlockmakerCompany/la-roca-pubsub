/**
 * Story 2.0 scope guard - Backpressure sequence hygiene.
 *
 * A rejected publish on a full ring must NOT leave HDR_CLAIM_SEQ advanced
 * past capacity: the claim is only taken when capacity is available.
 * Advancing HDR_CONSUMER_HEAD releases exactly one slot.
 */
// ASM: src/core/publisher.asm
// DEPS: src/core/crc32.asm src/routers/trace_context.asm

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define HDR_CLAIM_SEQ      0
#define HDR_MSG_SIZE       8
#define HDR_MAX_MSGS       16
#define HDR_KEY_SIZE       24
#define HDR_MAGIC          32
#define HDR_VERSION        36
#define HDR_MAP_SIZE       40
#define HDR_COMMITTED_TAIL 48
#define HDR_CONSUMER_HEAD  56
#define TOPIC_HEADER_SIZE  256
#define MSG_SIZE           256
#define MAX_MSGS           2
#define KEY_SIZE           16

/* Consumed by crc32_guard.asm; no SSE4.2 needed for this ring test. */
uint8_t sse42_supported = 0;

/* Consumed by publisher.asm via trace_context.asm; no trace in this test. */
uint64_t req_traceparent_ptr = 0;

extern int64_t publish_message(void *base, const void *key, uint64_t key_len,
                               const void *payload, uint64_t payload_len);

static void put64(uint8_t *p, uint64_t off, uint64_t v)
{
    memcpy(p + off, &v, 8);
}

static uint64_t get64(uint8_t *p, uint64_t off)
{
    uint64_t v;
    memcpy(&v, p + off, 8);
    return v;
}

int main(void)
{
    static uint8_t ring[TOPIC_HEADER_SIZE + MSG_SIZE * MAX_MSGS];
    memset(ring, 0, sizeof(ring));

    put64(ring, HDR_MSG_SIZE, MSG_SIZE);
    put64(ring, HDR_MAX_MSGS, MAX_MSGS);
    put64(ring, HDR_KEY_SIZE, KEY_SIZE);
    uint32_t magic = 0x3243524C; /* "LRC2" little-endian */
    memcpy(ring + HDR_MAGIC, &magic, 4);
    uint32_t version = 2;
    memcpy(ring + HDR_VERSION, &version, 4);
    put64(ring, HDR_MAP_SIZE, sizeof(ring));

    const char key[KEY_SIZE] = "key";
    const char payload[] = "hello";

    assert(publish_message(ring, key, 3, payload, 5) == 0);
    assert(publish_message(ring, key, 3, payload, 5) == 1);

    /* Ring full: rejected without a permanent claim_seq increment. */
    assert(publish_message(ring, key, 3, payload, 5) == -2);
    assert(get64(ring, HDR_CLAIM_SEQ) == MAX_MSGS);

    /* One consumed message frees exactly one slot. */
    put64(ring, HDR_CONSUMER_HEAD, 1);
    assert(publish_message(ring, key, 3, payload, 5) == 2);
    assert(get64(ring, HDR_CLAIM_SEQ) == MAX_MSGS + 1);

    printf("[PASS] Story 2.0 backpressure claim hygiene\n");
    return 0;
}
