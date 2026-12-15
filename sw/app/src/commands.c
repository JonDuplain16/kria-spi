/*
 * commands.c -- built-in commands and the dispatcher. Your own commands go in app_main.c.
 */
#include <string.h>
#include "zl_net.h"
#include "spi_fanout.h"
#include "fast_gpio.h"
#include "fastmem.h"
#include "platform_map.h"
#include "app_config.h"
#include "app.h"
#include "xil_io.h"
#include "lwip/pbuf.h"

/* ------------------------------------------------------------------ SPI */
typedef struct { zl_msg_t *m; uint32_t chunk, stride; bool reply_data; } spi_ctx_t;
static spi_ctx_t spi_ctx[16];

static spi_ctx_t *ctx_get(void)
{
    for (unsigned i = 0; i < 16; i++) if (!spi_ctx[i].m) return &spi_ctx[i];
    return NULL;
}

static void spi_cmd_done(void *arg, int status, uint32_t cycles)
{
    spi_ctx_t *c = (spi_ctx_t *)arg;
    zl_msg_t *m = c->m;
    unsigned n = spi_lanes();
    g_stats.last_spi_cycles = cycles;
    if (status) g_stats.spi_errors++;
    if (c->reply_data && status == ZL_OK) {
        /* lanes sit at i*stride; pack them so the reply is the N parts back to back */
        if (c->stride != c->chunk)
            for (unsigned i = 1; i < n; i++) memmove(m->data + i * c->chunk, m->data + i * c->stride, c->chunk);
        zl_finish(m, ZL_OK, m->data, c->chunk * n);
    } else if (m->flags & ZL_F_ACK_REQ) {
        zl_finish(m, (uint16_t)status, &cycles, sizeof(cycles));     /* confirmation: DMA cycle count */
    } else {
        zl_finish(m, (uint16_t)status, NULL, 0);                     /* send-and-forget: nothing goes back */
    }
    c->m = NULL;
}

/* SPI_WRITE / SPI_XFER: split the payload into N equal lane chunks */
static int cmd_spi_write(zl_msg_t *m)
{
    unsigned n = spi_lanes();
    if (m->len == 0 || m->len % n) return ZL_E_ARG;
    uint32_t chunk = m->len / n;
    uint32_t stride = chunk;
    bool aligned = m->in_slot && !(chunk & 7u);
    if (!aligned) {
        /* repack into a slot with 8-byte aligned lane starts */
        stride = (chunk + 7u) & ~7u;
        if (stride * n > APP_SLOT_SIZE) return ZL_E_TOOBIG;
        int s = zl_slot_alloc();
        if (s < 0) { g_stats.spi_busy++; return ZL_E_BUSY; }
        uint8_t *dst = zl_slot_ptr(s);
        for (unsigned i = 0; i < n; i++) fast_memcpy(dst + i * stride, m->data + i * chunk, chunk);
        dma_flush(dst, stride * n);
        if (m->p) { pbuf_free(m->p); m->p = NULL; }
        if (m->slot >= 0) zl_slot_free(m->slot);
        m->slot = s; m->data = dst; m->in_slot = true;
    }
    spi_ctx_t *c = ctx_get();
    if (!c) { g_stats.spi_busy++; return ZL_E_BUSY; }
    c->m = m; c->chunk = chunk; c->stride = stride; c->reply_data = (m->cmd == ZL_CMD_SPI_XFER);
    spi_job_t j = { .tx = m->data, .chunk = chunk, .tx_stride = stride, .tx_clean = true,
                    .cb = spi_cmd_done, .ctx = c };
    if (c->reply_data) { j.rx = m->data; j.rx_stride = stride; }      /* in-place readback */
    int r = spi_submit(&j);
    if (r) { c->m = NULL; g_stats.spi_busy++; return r; }
    g_stats.spi_jobs++;
    g_stats.spi_bytes += m->len;
    return ZL_ASYNC;
}

static int cmd_spi_read(zl_msg_t *m)
{
    zl_spi_read_t a;
    if (m->len < sizeof(a)) return ZL_E_ARG;
    memcpy(&a, m->data, sizeof(a));
    unsigned n = spi_lanes();
    uint32_t stride = (a.bytes_per_lane + 7u) & ~7u;
    if (a.bytes_per_lane == 0 || stride * n > APP_SLOT_SIZE) return ZL_E_ARG;
    int s = zl_slot_alloc();
    if (s < 0) { g_stats.spi_busy++; return ZL_E_BUSY; }
    if (m->p) { pbuf_free(m->p); m->p = NULL; }
    if (m->slot >= 0) zl_slot_free(m->slot);
    m->slot = s; m->data = zl_slot_ptr(s); m->in_slot = true;
    spi_ctx_t *c = ctx_get();
    if (!c) { g_stats.spi_busy++; return ZL_E_BUSY; }
    c->m = m; c->chunk = a.bytes_per_lane; c->stride = stride; c->reply_data = true;
    spi_job_t j = { .rx = m->data, .chunk = a.bytes_per_lane, .rx_stride = stride, .fill = a.fill,
                    .cb = spi_cmd_done, .ctx = c };
    int r = spi_submit(&j);
    if (r) { c->m = NULL; return r; }
    g_stats.spi_jobs++;
    g_stats.spi_bytes += a.bytes_per_lane * n;
    return ZL_ASYNC;
}

static int cmd_spi_cfg(zl_msg_t *m)
{
    zl_spi_cfg_t a;
    if (m->len < sizeof(a)) return ZL_E_ARG;
    memcpy(&a, m->data, sizeof(a));
    spi_wait_idle();                       /* never reconfigure a lane mid-transfer */
    spi_lane_cfg_t c = { a.sclk_div, a.mode, a.lsb_first, a.cs_active_high, a.loopback,
                         a.cs_setup, a.cs_hold, a.cs_idle, a.miso_delay, a.frame_bytes };
    for (unsigned i = 0; i < spi_lanes(); i++)
        if (a.lane_mask & (1u << i)) { int r = spi_set_cfg(i, &c); if (r) return r; }
    return ZL_OK;
}

static int cmd_spi_sync(zl_msg_t *m)
{
    zl_spi_sync_t a = { 0xFF, 0, { 0, 0 } };
    memcpy(&a, m->data, m->len < sizeof(a) ? m->len : sizeof(a));
    spi_wait_idle();
    zl_spi_sync_reply_t r;
    r.sync_err = spi_sync_err();
    if (a.enable != 0xFF) spi_set_sync(a.enable != 0);
    if (a.clear_err) spi_sync_err_clear();
    r.enabled = spi_get_sync();
    return zl_reply(m, ZL_OK, &r, sizeof(r));
}

static int cmd_spi_info(zl_msg_t *m)
{
    zl_spi_cfg_t out[PL_MAX_LANES];
    unsigned n = spi_lanes();
    for (unsigned i = 0; i < n; i++) {
        spi_lane_cfg_t c;
        spi_get_cfg(i, &c);
        out[i] = (zl_spi_cfg_t){ 1u << i, c.sclk_div, c.mode, c.lsb_first, c.cs_active_high, c.loopback,
                                 c.cs_setup, c.cs_hold, c.cs_idle, c.miso_delay, 0, c.frame_bytes };
    }
    return zl_reply(m, ZL_OK, out, n * sizeof(zl_spi_cfg_t));
}

/* ------------------------------------------------------------------ GPIO / registers */
static int cmd_gpio(zl_msg_t *m)
{
    zl_gpio_t a;
    if (m->len < 1) return ZL_E_ARG;
    memset(&a, 0, sizeof(a));
    memcpy(&a, m->data, m->len < sizeof(a) ? m->len : sizeof(a));
    if (a.port >= GPIO_NUM_PORTS) return ZL_E_ARG;
    switch (m->cmd) {
    case ZL_CMD_GPIO_WRITE: gpio_write(a.port, a.mask, a.value); return ZL_OK;
    case ZL_CMD_GPIO_DIR:   gpio_dir(a.port, a.mask, a.value);   return ZL_OK;
    default: { uint32_t v = gpio_read(a.port); return zl_reply(m, ZL_OK, &v, sizeof(v)); }
    }
}

/* only addresses inside these windows may be peeked/poked (an unmapped PL address would
 * abort the CPU). Add your own blocks here. */
static const struct { uint32_t base, size; } reg_windows[] = {
    { PL_STRIPE_DMA_BASE, 0x1000 },
    { PL_SPI_BASE(0), PL_MAX_LANES * 0x1000 },
    { PL_GPIO_BOARD_BASE, 0x10000 },
    { PL_GPIO_HDR_BASE, 0x10000 },
    { PL_GPIO_PMOD_BASE(0), PL_NUM_GPIO_PMODS * 0x10000 },
};

static int cmd_reg(zl_msg_t *m)
{
    zl_reg_t a;
    if (m->len < 4) return ZL_E_ARG;
    memset(&a, 0, sizeof(a));
    memcpy(&a, m->data, m->len < sizeof(a) ? m->len : sizeof(a));
    bool ok = false;
    for (unsigned i = 0; i < sizeof(reg_windows) / sizeof(reg_windows[0]); i++)
        if (a.addr >= reg_windows[i].base && a.addr - reg_windows[i].base < reg_windows[i].size) ok = true;
    if (!ok || (a.addr & 3u)) return ZL_E_ARG;
    if (a.addr >= PL_SPI_BASE(spi_lanes()) && a.addr < PL_SPI_BASE(PL_MAX_LANES)) return ZL_E_ARG;
    /* only the first 0x40 bytes of each 4K DMA / SPI window are decoded; AXI GPIO decodes 0x200 */
    if (m->cmd == ZL_CMD_REG_WRITE) { Xil_Out32((UINTPTR)a.addr, a.value); return ZL_OK; }
    uint32_t v = Xil_In32((UINTPTR)a.addr);
    return zl_reply(m, ZL_OK, &v, sizeof(v));
}

/* ------------------------------------------------------------------ info */
static int cmd_ping(zl_msg_t *m)
{
    zl_info_t i = { APP_FW_VERSION, spi_dma_id(), (uint8_t)spi_lanes(), GPIO_NUM_PORTS, APP_REPLY_CHUNK,
                    APP_SLOT_SIZE, APP_NUM_SLOTS, ticks_to_us(now_ticks()) };
    return zl_reply(m, ZL_OK, &i, sizeof(i));
}
static int cmd_stats(zl_msg_t *m)       { g_stats.spi_sync_err = spi_sync_err(); return zl_reply(m, ZL_OK, &g_stats, sizeof(g_stats)); }
static int cmd_stats_clear(zl_msg_t *m) { (void)m; memset(&g_stats, 0, sizeof(g_stats)); return ZL_OK; }
int cmd_bench(zl_msg_t *m);             /* bench.c */

static const zl_cmd_t builtin[] = {
    { ZL_CMD_PING,        cmd_ping,        "ping" },
    { ZL_CMD_STATS,       cmd_stats,       "stats" },
    { ZL_CMD_STATS_CLEAR, cmd_stats_clear, "stats_clear" },
    { ZL_CMD_BENCH,       cmd_bench,       "bench" },
    { ZL_CMD_SPI_WRITE,   cmd_spi_write,   "spi_write" },
    { ZL_CMD_SPI_XFER,    cmd_spi_write,   "spi_xfer" },
    { ZL_CMD_SPI_READ,    cmd_spi_read,    "spi_read" },
    { ZL_CMD_SPI_CFG,     cmd_spi_cfg,     "spi_cfg" },
    { ZL_CMD_SPI_INFO,    cmd_spi_info,    "spi_info" },
    { ZL_CMD_SPI_SYNC,    cmd_spi_sync,    "spi_sync" },
    { ZL_CMD_GPIO_WRITE,  cmd_gpio,        "gpio_write" },
    { ZL_CMD_GPIO_READ,   cmd_gpio,        "gpio_read" },
    { ZL_CMD_GPIO_DIR,    cmd_gpio,        "gpio_dir" },
    { ZL_CMD_REG_WRITE,   cmd_reg,         "reg_write" },
    { ZL_CMD_REG_READ,    cmd_reg,         "reg_read" },
};

int zl_dispatch(zl_msg_t *m)
{
    for (const zl_cmd_t *c = app_commands; c->fn; c++)          /* user commands first */
        if (c->cmd == m->cmd) return c->fn(m);
    for (unsigned i = 0; i < sizeof(builtin) / sizeof(builtin[0]); i++)
        if (builtin[i].cmd == m->cmd) return builtin[i].fn(m);
    return app_on_message(m);
}
