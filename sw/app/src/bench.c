/* bench.c -- ZL_CMD_BENCH: measure the primitives on the real hardware. */
#include <string.h>
#include "zl_net.h"
#include "spi_fanout.h"
#include "fast_gpio.h"
#include "fastmem.h"
#include "platform_map.h"
#include "xil_io.h"

typedef struct __attribute__((packed)) {
    uint32_t bytes;                 /* buffer size used */
    uint32_t memcpy_libc_kBps;      /* DDR -> DDR, cold (4 MB > L2) */
    uint32_t memcpy_neon_kBps;
    uint32_t memcpy_libc_hot_kBps;  /* 64 KB, cache resident */
    uint32_t memcpy_neon_hot_kBps;
    uint32_t flush_kBps;            /* Xil_DCacheFlushRange of dirty data */
    uint32_t rxpath_kBps;           /* 1408-byte chunks: copy + flush (what reassembly does) */
    uint32_t gpio_write_ps;         /* per gpio_toggle(), back-to-back */
    uint32_t reg_read_ns;           /* one AXI-Lite read over HPM0 */
    uint32_t spi_cycles;            /* 4 lanes x 64 KB TX-only transfer */
    uint32_t spi_kBps;              /* aggregate SPI payload rate */
    uint32_t spi_lane_kbit;         /* per-lane bit rate */
} zl_bench_t;

static uint32_t kBps(uint64_t bytes, uint64_t ticks) { return ticks ? (uint32_t)(bytes * COUNTS_PER_SECOND / ticks / 1000u) : 0; }

int cmd_bench(zl_msg_t *m)
{
    zl_bench_t b;
    memset(&b, 0, sizeof(b));
    int s1 = zl_slot_alloc(), s2 = zl_slot_alloc();
    if (s1 < 0 || s2 < 0) { zl_slot_free(s1); zl_slot_free(s2); return ZL_E_BUSY; }
    uint8_t *src = zl_slot_ptr(s1), *dst = zl_slot_ptr(s2);
    const uint32_t N = 4u << 20, H = 64u << 10;
    b.bytes = N;
    for (uint32_t i = 0; i < N; i += 4) { uint32_t v = i * 2654435761u; memcpy(src + i, &v, 4); }
    uint64_t t;

    Xil_DCacheFlush();
    t = now_ticks(); memcpy(dst, src, N);      t = now_ticks() - t; b.memcpy_libc_kBps = kBps(N, t);
    Xil_DCacheFlush();
    t = now_ticks(); fast_memcpy(dst, src, N); t = now_ticks() - t; b.memcpy_neon_kBps = kBps(N, t);
    if (memcmp(dst, src, N)) { zl_slot_free(s1); zl_slot_free(s2); return ZL_E_HW; }   /* self-check */
    memcpy(dst, src, H);
    t = now_ticks(); for (int k = 0; k < 16; k++) memcpy(dst, src, H);      t = now_ticks() - t; b.memcpy_libc_hot_kBps = kBps(16ull * H, t);
    t = now_ticks(); for (int k = 0; k < 16; k++) fast_memcpy(dst, src, H); t = now_ticks() - t; b.memcpy_neon_hot_kBps = kBps(16ull * H, t);

    memset(dst, 0x5A, N);                                  /* make the range dirty */
    t = now_ticks(); dma_flush(dst, N); t = now_ticks() - t; b.flush_kBps = kBps(N, t);

    Xil_DCacheFlush();
    t = now_ticks();
    for (uint32_t off = 0; off + 1408 <= N; off += 1408) { fast_memcpy(dst + off, src + off, 1408); dma_flush(dst + off, 1408); }
    t = now_ticks() - t; b.rxpath_kBps = kBps((N / 1408) * 1408ull, t);

    uint32_t save = gpio_get_out(GPIO_PORT_BOARD_OUT);
    t = now_ticks();
    for (int k = 0; k < 100000; k++) gpio_toggle(GPIO_PORT_BOARD_OUT, BOARD_LED1);
    (void)gpio_read(GPIO_PORT_BOARD_OUT);                  /* drain posted writes */
    t = now_ticks() - t;
    b.gpio_write_ps = (uint32_t)(ticks_to_ns(t) * 1000ull / 100000ull);
    gpio_write(GPIO_PORT_BOARD_OUT, 0xFFFFFFFFu, save);

    t = now_ticks();
    for (int k = 0; k < 10000; k++) (void)Xil_In32(PL_STRIPE_DMA_BASE + 0x2C);
    t = now_ticks() - t;
    b.reg_read_ns = (uint32_t)(ticks_to_ns(t) / 10000ull);

    /* SPI: TX-only, N lanes x 64 KB from the slot, whatever SCLK is configured */
    unsigned n = spi_lanes();
    uint32_t chunk = 64u << 10;
    dma_flush(src, chunk * n);
    if (spi_write(src, chunk * n) == ZL_OK) {
        b.spi_cycles = spi_last_cycles();
        b.spi_kBps = b.spi_cycles ? (uint32_t)((uint64_t)chunk * n * (PL_CLK_HZ / 1000u) / b.spi_cycles) : 0;
        b.spi_lane_kbit = b.spi_cycles ? (uint32_t)((uint64_t)chunk * 8u * (PL_CLK_HZ / 1000u) / b.spi_cycles) : 0;
    }
    zl_slot_free(s1); zl_slot_free(s2);
    return zl_reply(m, ZL_OK, &b, sizeof(b));
}
