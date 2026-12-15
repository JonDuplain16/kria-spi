#include <string.h>
#include "fastmem.h"

/* Copy in three parts: a head that brings dst to a 64-byte (cache line) boundary, a NEON
 * loop of 64-byte blocks with a prefetch 4 lines ahead, and a tail. Below 128 bytes the
 * libc memcpy is faster (no setup). */
void *fast_memcpy(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;
    if (n >= 128) {
        size_t head = (size_t)(-(uintptr_t)d) & 63u;
        if (head) {
            memcpy(d, s, head);
            d += head; s += head; n -= head;
        }
        size_t blocks = n >> 6;             /* >= 1: n - head >= 65 */
#if defined(__aarch64__)
        __asm__ volatile(
            "1:                              \n"
            "prfm    pldl1keep, [%[s], #256] \n"
            "ldp     q0, q1, [%[s]]          \n"
            "ldp     q2, q3, [%[s], #32]     \n"
            "add     %[s], %[s], #64         \n"
            "subs    %[b], %[b], #1          \n"
            "stp     q0, q1, [%[d]]          \n"
            "stp     q2, q3, [%[d], #32]     \n"
            "add     %[d], %[d], #64         \n"
            "b.gt    1b                      \n"
            : [d] "+r"(d), [s] "+r"(s), [b] "+r"(blocks)
            :
            : "v0", "v1", "v2", "v3", "cc", "memory");
#else
        memcpy(d, s, blocks << 6);          /* host build (firmware simulation) */
        d += blocks << 6; s += blocks << 6;
#endif
        n &= 63u;
    }
    if (n) memcpy(d, s, n);
    return dst;
}
