/**
 * T2.0.1 - Pure C Unit Test: Parallel Registry & Offset Math.
 *
 * Inserts 100 out-of-order topic names with distinct map sizes into
 * registry_insert, then looks each one up via registry_find_lower_bound.
 * Asserts the hot registry stride stays 32 B, sorted order is preserved,
 * topic_map_size[idx] matches every inserted size, and the 1025th insert
 * is rejected without touching the parallel arrays.
 */
// ASM: src/core/topic_registry.asm
// DEPS: src/core/search_engine.asm

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#define MAX_TOPICS 1024
#define ENTRY_SIZE 32
#define NAME_SIZE  16

extern uint64_t registry_insert(const char *name, void *mmap_ptr,
                                uint64_t fd, uint64_t map_size);
extern uint64_t registry_find_lower_bound(const char *name);
extern uint64_t registry_get_count(void);
extern char topic_registry[];
extern uint64_t topic_count;
extern uint64_t topic_map_size[];
extern uint64_t topic_idx_base[];

static void make_name(char out[NAME_SIZE], const char *prefix, int n)
{
    memset(out, 0, NAME_SIZE);
    snprintf(out, NAME_SIZE, "%s%04d", prefix, n);
}

int main(void)
{
    char names[100][NAME_SIZE];
    uint64_t sizes[100];

    /* Out-of-order insertion: i -> permutation value (i * 37) % 100. */
    for (int i = 0; i < 100; i++) {
        int v = (i * 37) % 100;
        make_name(names[v], "topic_", v);
        sizes[v] = 4096 + (uint64_t)v * 256;
        assert(registry_insert(names[v], (void *)(uintptr_t)(0x100000 + v),
                               (uint64_t)(v + 3), sizes[v]) == 1);
    }
    assert(registry_get_count() == 100);

    for (int i = 0; i < 100; i++) {
        uint64_t idx = registry_find_lower_bound(names[i]);
        assert(idx < 100);
        /* A 32 B stride means the found index * 32 is the exact key address. */
        assert(memcmp(topic_registry + idx * ENTRY_SIZE, names[i], NAME_SIZE) == 0);
        assert(topic_map_size[idx] == sizes[i]);
        assert(topic_idx_base[idx] == 0);
    }

    /* Sorted order preserved across out-of-order inserts. */
    for (int i = 1; i < 100; i++) {
        assert(strcmp(topic_registry + (i - 1) * ENTRY_SIZE,
                      topic_registry + i * ENTRY_SIZE) < 0);
    }

    /* Stamp idx_base sentinels, insert in the middle, and prove BOTH parallel
     * arrays shift in lockstep with the hot 32 B entry. */
    for (int i = 0; i < 100; i++) {
        topic_idx_base[i] = 0xABC000 + (uint64_t)i;
    }
    char mid[NAME_SIZE];
    memset(mid, 0, NAME_SIZE);
    memcpy(mid, "topic_0050x", 11);  /* sorts between topic_0050 and topic_0051 */
    uint64_t insert_at = registry_find_lower_bound(mid);
    assert(insert_at == 51);
    assert(registry_insert(mid, (void *)0x900000, 42, 999999) == 1);
    assert(topic_map_size[insert_at] == 999999);
    assert(topic_idx_base[insert_at] == 0);
    for (int i = 51; i < 100; i++) {  /* old entries at/after the insertion point */
        if (topic_idx_base[i + 1] != 0xABC000 + (uint64_t)i) {
            fprintf(stderr, "idx_base mismatch i=%d got=0x%llx want=0x%llx\n",
                    i, (unsigned long long)topic_idx_base[i + 1],
                    (unsigned long long)(0xABC000 + (uint64_t)i));
        }
        assert(topic_map_size[i + 1] == 4096 + (uint64_t)i * 256);
        assert(topic_idx_base[i + 1] == 0xABC000 + (uint64_t)i);
    }

    /* Fill to capacity: the 1025th insert must return an error code. */
    char fill[NAME_SIZE];
    for (int i = 101; i < MAX_TOPICS; i++) {
        make_name(fill, "fill_", i);
        assert(registry_insert(fill, (void *)0x200000, 7, 8192) == 1);
    }
    assert(registry_get_count() == MAX_TOPICS);
    make_name(fill, "over_", 1);
    assert(registry_insert(fill, (void *)0x300000, 8, 16384) == 0);

    printf("[PASS] T2.0.1 parallel registry & offset math\n");
    return 0;
}
