/*
 * pl_model.c -- register-level model of the PL as the firmware sees it over AXI-Lite:
 * axi_stripe_dma (v1.10, with lockstep), N x axis_spi_master, the AXI GPIOs. Written from the
 * register descriptions in the RTL headers. A transfer is executed on the firmware's own
 * memory at START and reports DONE after the time the real hardware would need, so the
 * host's rate measurements are meaningful.
 *
 * Any access to an address that the real block design does not decode is reported and
 * aborts the simulation (on the board it would hang the CPU with a bus error).
 */
#include <stdlib.h>
#include "fwsim.h"
#include "platform_map.h"

#define NL_MAX 16
static unsigned NL = 4;

static struct {
    uint32_t tx_en, rx_en, irq_en, sync;
    uint32_t tx_addr, tx_stride, rx_addr, rx_stride, chunk, mask, fill;
    uint32_t busy, done, err, sbusy, cycles_last, sync_err;
    uint64_t t_done;
} dma;
static struct { uint32_t ctrl, div, cs, frame, delay, bytes, frames; } spi[NL_MAX];
static struct { uint32_t data, tri; int has_tri; uint32_t width; } gpio[2 + PL_NUM_GPIO_PMODS];
static int inited;

static void die(const char *what, UINTPTR addr)
{
    printf("FWSIM ERROR: %s at 0x%08x\n", what, (unsigned)addr);
    exit(3);
}

static void init(void)
{
    const char *e = getenv("FWSIM_LANES");
    if (e) NL = (unsigned)atoi(e);
    if (NL < 1 || NL > NL_MAX) NL = 4;
    dma.tx_en = 1; dma.sync = 1; dma.mask = (1u << NL) - 1;
    for (unsigned i = 0; i < NL; i++) { spi[i].div = 2; spi[i].cs = 0x040402; spi[i].delay = 4; }
    gpio[0].width = 3;                       /* LEDs + fan, output only */
    gpio[1].width = 12; gpio[1].has_tri = 1; /* header */
    for (int k = 2; k < 2 + PL_NUM_GPIO_PMODS; k++) { gpio[k].width = 8; gpio[k].has_tri = 1; }
    for (int k = 1; k < 2 + PL_NUM_GPIO_PMODS; k++) gpio[k].tri = 0xFFFFFFFFu;
    inited = 1;
}

static void dma_poll(void)
{
    XTime t;
    if (!dma.busy) return;
    XTime_GetTime(&t);
    if (t >= dma.t_done) { dma.busy = 0; dma.done = 1; }
}

static void dma_start(void)
{
    uint32_t mask = dma.mask & ((1u << NL) - 1);
    uint64_t cyc = 6 + NL;
    int first = -1, mismatch = 0;
    for (unsigned i = 0; i < NL; i++) {
        if (!(mask >> i & 1) || !dma.chunk) continue;
        uint32_t div = spi[i].div & 0xFF ? spi[i].div & 0xFF : 1;
        uint32_t setup = spi[i].cs & 0xFF, hold = spi[i].cs >> 8 & 0xFF, idle = spi[i].cs >> 16 & 0xFF;
        uint32_t frame = spi[i].frame & 0xFFFF, dly = spi[i].delay & 0xF;
        uint32_t nfr = frame ? (dma.chunk + frame - 1) / frame : 1;
        uint64_t c = 14 + (uint64_t)dma.chunk * 16 * div + (uint64_t)nfr * (setup + 3 + (hold > dly ? hold : dly) + idle);
        if (c > cyc) cyc = c;
        if (first < 0) first = (int)i;
        else if ((spi[i].ctrl & 0x9) != (spi[first].ctrl & 0x9) || spi[i].div != spi[first].div ||
                 spi[i].cs != spi[first].cs || spi[i].frame != spi[first].frame ||
                 (hold <= dly && spi[i].delay != spi[first].delay)) mismatch = 1;
        uint8_t *tx = (uint8_t *)(uintptr_t)(dma.tx_addr + i * dma.tx_stride);
        uint8_t *rx = (uint8_t *)(uintptr_t)(dma.rx_addr + i * dma.rx_stride);
        int loop = spi[i].ctrl >> 4 & 1;
        for (uint32_t b = 0; b < dma.chunk; b++) {
            uint8_t mosi = dma.tx_en ? tx[b] : (uint8_t)dma.fill;
            uint8_t miso = loop ? mosi : 0xFF;           /* MISO pin: pull-up, nothing attached */
            if (dma.rx_en) rx[b] = miso;
        }
        spi[i].bytes += dma.chunk;
        spi[i].frames += nfr;
    }
    if (dma.sync && mismatch && dma.sync_err < 0xFFFFFFFFu - cyc) dma.sync_err += (uint32_t)cyc;
    dma.cycles_last = (uint32_t)cyc;
    dma.busy = 1; dma.done = 0;
    XTime t; XTime_GetTime(&t);
    dma.t_done = t + cyc * COUNTS_PER_SECOND / PL_CLK_HZ;
}

static int in(UINTPTR a, UINTPTR base, UINTPTR size) { return a >= base && a - base < size; }

uint32_t Xil_In32(UINTPTR a)
{
    if (!inited) init();
    if (a & 3) die("unaligned read", a);
    if (in(a, PL_STRIPE_DMA_BASE, 0x1000)) {
        dma_poll();
        switch (a - PL_STRIPE_DMA_BASE) {
        case 0x00: return dma.sync << 4 | dma.irq_en << 3 | dma.rx_en << 2 | dma.tx_en << 1;
        case 0x04: return dma.sbusy << 3 | dma.err << 2 | dma.done << 1 | dma.busy;
        case 0x08: return dma.tx_addr;   case 0x0C: return dma.tx_stride;
        case 0x10: return dma.rx_addr;   case 0x14: return dma.rx_stride;
        case 0x18: return dma.chunk;     case 0x1C: return dma.mask;
        case 0x20: return dma.fill;      case 0x24: return 9u << 24 | 9u << 16 | 2u << 8 | NL;
        case 0x28: return dma.cycles_last;
        case 0x2C: return 0x53440110u;   case 0x30: return dma.sync_err;
        default:   return 0;
        }
    }
    if (in(a, PL_SPI_BASE(0), NL * 0x1000u)) {
        unsigned i = (unsigned)((a - PL_SPI_BASE(0)) >> 12);
        switch (a & 0xFFF) {
        case 0x00: return spi[i].ctrl;   case 0x04: return spi[i].div;
        case 0x08: return spi[i].cs;     case 0x0C: return spi[i].frame;
        case 0x10: return spi[i].delay;  case 0x14: dma_poll(); return dma.busy;
        case 0x18: return spi[i].bytes;  case 0x1C: return spi[i].frames;
        case 0x20: return 0x53500110u;
        default:   return 0;
        }
    }
    static const UINTPTR gbase[] = { PL_GPIO_BOARD_BASE, PL_GPIO_HDR_BASE, PL_GPIO_PMOD_BASE(0), PL_GPIO_PMOD_BASE(1),
                                     PL_GPIO_PMOD_BASE(2), PL_GPIO_PMOD_BASE(3) };
    for (int k = 0; k < 2 + PL_NUM_GPIO_PMODS; k++)
        if (in(a, gbase[k], 0x10000)) {
            uint32_t m = (1u << gpio[k].width) - 1;
            /* pins: driven ones read back their level; undriven inputs float (read 0 here) */
            if ((a & 0xFFFF) == 0) return gpio[k].data & ~gpio[k].tri & m;
            if ((a & 0xFFFF) == 4) return gpio[k].tri & m;
            return 0;
        }
    if (a >= 0x80000000u && a < 0xC0000000u) die("read of an unmapped PL address", a);
    return 0;                                   /* PS peripheral (GEM statistics ...) */
}

void Xil_Out32(UINTPTR a, uint32_t v)
{
    if (!inited) init();
    if (a & 3) die("unaligned write", a);
    if (in(a, PL_STRIPE_DMA_BASE, 0x1000)) {
        dma_poll();
        switch (a - PL_STRIPE_DMA_BASE) {
        case 0x00:
            dma.tx_en = v >> 1 & 1; dma.rx_en = v >> 2 & 1; dma.irq_en = v >> 3 & 1; dma.sync = v >> 4 & 1;
            if (v & 1) { if (dma.busy) dma.sbusy = 1; else dma_start(); }
            break;
        case 0x04: if (v & 2) dma.done = 0; if (v & 4) dma.err = 0; if (v & 8) dma.sbusy = 0; break;
        case 0x08: dma.tx_addr = v & ~7u;   break;  case 0x0C: dma.tx_stride = v & ~7u; break;
        case 0x10: dma.rx_addr = v & ~7u;   break;  case 0x14: dma.rx_stride = v & ~7u; break;
        case 0x18: dma.chunk = v;           break;  case 0x1C: dma.mask = v & ((1u << NL) - 1); break;
        case 0x20: dma.fill = v & 0xFF;     break;  case 0x30: dma.sync_err = 0; break;
        default: break;
        }
        return;
    }
    if (in(a, PL_SPI_BASE(0), NL * 0x1000u)) {
        unsigned i = (unsigned)((a - PL_SPI_BASE(0)) >> 12);
        dma_poll();
        if (dma.busy && (a & 0xFFF) <= 0x10) die("SPI lane reconfigured during a transfer", a);
        switch (a & 0xFFF) {
        case 0x00: spi[i].ctrl = v & 0x1F;       break;  case 0x04: spi[i].div = v & 0xFF;     break;
        case 0x08: spi[i].cs = v & 0xFFFFFF;     break;  case 0x0C: spi[i].frame = v & 0xFFFF; break;
        case 0x10: spi[i].delay = v & 0xF;       break;
        case 0x18: case 0x1C: spi[i].bytes = spi[i].frames = 0; break;
        default: break;
        }
        return;
    }
    static const UINTPTR gbase[] = { PL_GPIO_BOARD_BASE, PL_GPIO_HDR_BASE, PL_GPIO_PMOD_BASE(0), PL_GPIO_PMOD_BASE(1),
                                     PL_GPIO_PMOD_BASE(2), PL_GPIO_PMOD_BASE(3) };
    for (int k = 0; k < 2 + PL_NUM_GPIO_PMODS; k++)
        if (in(a, gbase[k], 0x10000)) {
            if ((a & 0xFFFF) == 0) gpio[k].data = v;
            else if ((a & 0xFFFF) == 4 && gpio[k].has_tri) gpio[k].tri = v;
            return;
        }
    if (a >= 0x80000000u && a < 0xC0000000u) die("write to an unmapped PL address", a);
}
