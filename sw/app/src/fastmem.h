/*
 * fastmem.h -- copies, cache maintenance and cycle timing.
 *
 * fast_memcpy(): NEON copy for the Cortex-A53 (64-byte blocks = one cache line, prefetch,
 *                cache-line aligned stores). Use it for anything over a few hundred bytes.
 * dma_flush():   make CPU writes visible to the PL DMA (clean + invalidate D-cache range).
 * dma_invalidate(): discard cached lines before reading data the PL DMA wrote.
 * now_ticks(): 64-bit ARM generic timer (COUNTS_PER_SECOND, ~100 MHz = 10 ns resolution).
 */
#ifndef FASTMEM_H
#define FASTMEM_H
#include <stddef.h>
#include <stdint.h>
#include "xil_cache.h"
#include "xtime_l.h"

void *fast_memcpy(void *dst, const void *src, size_t n);

static inline void dma_flush(const void *p, size_t n)      { if (n) Xil_DCacheFlushRange((INTPTR)p, (INTPTR)n); }
static inline void dma_invalidate(const void *p, size_t n) { if (n) Xil_DCacheInvalidateRange((INTPTR)p, (INTPTR)n); }

static inline uint64_t now_ticks(void)
{
    XTime t;
    XTime_GetTime(&t);
    return (uint64_t)t;
}
/* exact conversions (the timer frequency is not a whole number of MHz); no overflow for
 * any uptime */
static inline uint64_t ticks_to_us(uint64_t t)
{
    return (t / COUNTS_PER_SECOND) * 1000000u + (t % COUNTS_PER_SECOND) * 1000000u / COUNTS_PER_SECOND;
}
static inline uint64_t ticks_to_ns(uint64_t t)
{
    return (t / COUNTS_PER_SECOND) * 1000000000u + (t % COUNTS_PER_SECOND) * 1000000000u / COUNTS_PER_SECOND;
}
static inline uint64_t us_to_ticks(uint64_t us) { return us * COUNTS_PER_SECOND / 1000000u; }   /* us < 5 hours */
static inline uint32_t now_ms(void)             { return (uint32_t)(ticks_to_us(now_ticks()) / 1000u); }

#endif
