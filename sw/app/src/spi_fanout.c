#include <string.h>
#include "spi_fanout.h"
#include "platform_map.h"
#include "app_config.h"
#include "fastmem.h"
#include "xil_io.h"

/* stripe DMA registers */
#define DMA_CTRL      0x00
#define DMA_STATUS    0x04
#define DMA_TX_ADDR   0x08
#define DMA_TX_STRIDE 0x0C
#define DMA_RX_ADDR   0x10
#define DMA_RX_STRIDE 0x14
#define DMA_CHUNK     0x18
#define DMA_MASK      0x1C
#define DMA_FILL      0x20
#define DMA_INFO      0x24
#define DMA_CYCLES    0x28
#define DMA_ID        0x2C
#define DMA_SYNC_ERR  0x30
#define CTRL_START    0x1u
#define CTRL_TX_EN    0x2u
#define CTRL_RX_EN    0x4u
#define CTRL_SYNC     0x10u
#define ST_BUSY       0x1u
#define ST_DONE       0x2u
#define ST_ERR        0x4u
/* SPI lane registers */
#define SPI_CTRL      0x00
#define SPI_DIV       0x04
#define SPI_CS_TIMING 0x08
#define SPI_FRAME     0x0C
#define SPI_MISO_DLY  0x10
#define SPI_ID        0x20

#define DMA_ID_VALUE  0x53440110u
#define SPI_ID_VALUE  0x53500110u

#define DMA_WR(o, v)  Xil_Out32(PL_STRIPE_DMA_BASE + (o), (v))
#define DMA_RD(o)     Xil_In32(PL_STRIPE_DMA_BASE + (o))
#define SPI_WR(i, o, v) Xil_Out32(PL_SPI_BASE(i) + (o), (v))
#define SPI_RD(i, o)  Xil_In32(PL_SPI_BASE(i) + (o))

#define QLEN 16
static spi_job_t q[QLEN];
static unsigned  q_head, q_tail, q_count;
static bool      running;
static spi_job_t cur;
static unsigned  n_lanes;
static uint32_t  last_cycles;
static spi_lane_cfg_t lane_cfg[PL_MAX_LANES];
static bool      sync_on = APP_SPI_LOCKSTEP;

/* staging for the blocking helpers when the caller's layout is not DMA-aligned */
static uint8_t staging[APP_SLOT_SIZE] __attribute__((aligned(4096), section(".bigbuf")));

unsigned spi_lanes(void)        { return n_lanes; }
uint32_t spi_last_cycles(void)  { return last_cycles; }
uint32_t spi_dma_id(void)       { return DMA_RD(DMA_ID); }
void     spi_set_sync(bool on)  { sync_on = on; }
bool     spi_get_sync(void)     { return sync_on; }
uint32_t spi_sync_err(void)     { return n_lanes ? DMA_RD(DMA_SYNC_ERR) : 0; }
void     spi_sync_err_clear(void) { if (n_lanes) DMA_WR(DMA_SYNC_ERR, 0); }

int spi_set_cfg(unsigned lane, const spi_lane_cfg_t *c)
{
    if (lane >= n_lanes || c->sclk_div == 0) return ZL_E_ARG;
    uint32_t dly = c->miso_delay ? c->miso_delay : (uint32_t)c->sclk_div + 2u;
    if (dly > 15) dly = 15;
    SPI_WR(lane, SPI_CTRL, (c->mode >> 1 & 1u) | (c->mode & 1u) << 1 | (c->lsb_first & 1u) << 2 |
                           (c->cs_active_high & 1u) << 3 | (c->loopback & 1u) << 4);
    SPI_WR(lane, SPI_DIV, c->sclk_div);
    SPI_WR(lane, SPI_CS_TIMING, c->cs_setup | (uint32_t)c->cs_hold << 8 | (uint32_t)c->cs_idle << 16);
    SPI_WR(lane, SPI_FRAME, c->frame_bytes);
    SPI_WR(lane, SPI_MISO_DLY, dly);
    lane_cfg[lane] = *c;
    lane_cfg[lane].miso_delay = (uint8_t)dly;
    return ZL_OK;
}

void spi_get_cfg(unsigned lane, spi_lane_cfg_t *c)
{
    if (lane < n_lanes) *c = lane_cfg[lane];
    else memset(c, 0, sizeof(*c));
}

int spi_init(void)
{
    if (DMA_RD(DMA_ID) != DMA_ID_VALUE) return ZL_E_HW;
    n_lanes = DMA_RD(DMA_INFO) & 0xFFu;
    if (n_lanes == 0 || n_lanes > PL_MAX_LANES) return ZL_E_HW;
    for (unsigned i = 0; i < n_lanes; i++)
        if (SPI_RD(i, SPI_ID) != SPI_ID_VALUE) return ZL_E_HW;
    DMA_WR(DMA_STATUS, ST_DONE | ST_ERR | 0x8u);
    DMA_WR(DMA_SYNC_ERR, 0);
    spi_lane_cfg_t c = { .sclk_div = APP_SPI_SCLK_DIV, .mode = APP_SPI_MODE, .lsb_first = APP_SPI_LSB_FIRST,
                         .cs_active_high = 0, .loopback = 0, .cs_setup = 2, .cs_hold = 4, .cs_idle = 4,
                         .miso_delay = 0, .frame_bytes = APP_SPI_FRAME_BYTES };
    for (unsigned i = 0; i < n_lanes; i++) spi_set_cfg(i, &c);
    q_head = q_tail = q_count = 0;
    running = false;
    return ZL_OK;
}

static inline uint32_t span(uint32_t chunk, uint32_t stride) { return (n_lanes - 1) * stride + chunk; }

static void start(const spi_job_t *j)
{
    uint32_t ctrl = CTRL_START | (sync_on ? CTRL_SYNC : 0);
    if (j->tx) {
        if (!j->tx_clean) dma_flush(j->tx, span(j->chunk, j->tx_stride));
        ctrl |= CTRL_TX_EN;
        DMA_WR(DMA_TX_ADDR, (uint32_t)(uintptr_t)j->tx);
        DMA_WR(DMA_TX_STRIDE, j->tx_stride);
    }
    if (j->rx) {
        /* no dirty line may be evicted over the DMA's data later */
        if (j->rx != j->tx) dma_flush(j->rx, span(j->chunk, j->rx_stride));
        ctrl |= CTRL_RX_EN;
        DMA_WR(DMA_RX_ADDR, (uint32_t)(uintptr_t)j->rx);
        DMA_WR(DMA_RX_STRIDE, j->rx_stride);
    }
    DMA_WR(DMA_CHUNK, j->chunk);
    DMA_WR(DMA_MASK, j->lane_mask ? j->lane_mask : (1u << n_lanes) - 1u);
    DMA_WR(DMA_FILL, j->fill);
    cur = *j;
    running = true;
    DMA_WR(DMA_CTRL, ctrl);
}

int spi_submit(const spi_job_t *j)
{
    if (!n_lanes) return ZL_E_HW;
    if (((uintptr_t)j->tx | (uintptr_t)j->rx | j->tx_stride | j->rx_stride) & 7u) return ZL_E_ARG;
    /* the DMA has 32-bit addresses: the whole span of both buffers must sit below 4 GB */
    if (j->tx && (uint64_t)(uintptr_t)j->tx + (uint64_t)(n_lanes - 1) * j->tx_stride + j->chunk > 0x100000000ull) return ZL_E_ARG;
    if (j->rx && (uint64_t)(uintptr_t)j->rx + (uint64_t)(n_lanes - 1) * j->rx_stride + j->chunk > 0x100000000ull) return ZL_E_ARG;
    if (j->tx && j->tx_stride < j->chunk && n_lanes > 1) return ZL_E_ARG;
    if (j->rx && j->rx_stride < j->chunk && n_lanes > 1) return ZL_E_ARG;
    if (!running && q_count == 0) { start(j); return ZL_OK; }
    if (q_count == QLEN) return ZL_E_BUSY;
    q[q_tail] = *j;
    q_tail = (q_tail + 1) % QLEN;
    q_count++;
    return ZL_OK;
}

void spi_service(void)
{
    if (!running) return;
    uint32_t st = DMA_RD(DMA_STATUS);
    if (st & ST_BUSY) return;
    if (!(st & ST_DONE)) return;
    last_cycles = DMA_RD(DMA_CYCLES);
    DMA_WR(DMA_STATUS, ST_DONE | ST_ERR);
    running = false;
    spi_job_t done = cur;
    if (done.rx) dma_invalidate(done.rx, span(done.chunk, done.rx_stride));
    if (q_count) {                         /* keep the hardware busy before running callbacks */
        start(&q[q_head]);
        q_head = (q_head + 1) % QLEN;
        q_count--;
    }
    if (done.cb) done.cb(done.ctx, (st & ST_ERR) ? ZL_E_HW : ZL_OK, last_cycles);
}

bool spi_idle(void) { return !running && q_count == 0; }
void spi_wait_idle(void) { while (!spi_idle()) spi_service(); }

/* ------------------------------------------------------------------ blocking helpers */
static volatile int blk_status;
static void blk_cb(void *ctx, int status, uint32_t cycles) { (void)ctx; (void)cycles; blk_status = status; }

static int run_blocking(spi_job_t *j)
{
    spi_wait_idle();
    blk_status = -1;
    j->cb = blk_cb;
    int r = spi_submit(j);
    if (r) return r;
    while (blk_status < 0) spi_service();
    return blk_status;
}

int spi_xfer(const void *tx, void *rx, uint32_t len)
{
    if (!n_lanes || len % n_lanes) return ZL_E_ARG;
    uint32_t chunk = len / n_lanes;
    uint32_t stride = (chunk + 7u) & ~7u;
    if (stride * n_lanes > sizeof(staging)) return ZL_E_TOOBIG;
    spi_job_t j = { .chunk = chunk };
    bool direct = !(((uintptr_t)tx | (uintptr_t)rx | chunk) & 7u);
    if (direct) {
        j.tx = tx; j.rx = rx; j.tx_stride = j.rx_stride = chunk;
        return run_blocking(&j);
    }
    spi_wait_idle();
    for (unsigned i = 0; i < n_lanes; i++)
        if (tx) fast_memcpy(staging + i * stride, (const uint8_t *)tx + i * chunk, chunk);
    j.tx = tx ? staging : NULL;
    j.rx = rx ? staging : NULL;
    j.tx_stride = j.rx_stride = stride;
    int r = run_blocking(&j);
    if (rx && r == ZL_OK)
        for (unsigned i = 0; i < n_lanes; i++)
            fast_memcpy((uint8_t *)rx + i * chunk, staging + i * stride, chunk);
    return r;
}

int spi_write(const void *buf, uint32_t len) { return spi_xfer(buf, NULL, len); }

int spi_read(void *rx, uint32_t bytes_per_lane, uint8_t fill)
{
    if (!n_lanes) return ZL_E_ARG;
    uint32_t chunk = bytes_per_lane;
    spi_job_t j = { .chunk = chunk, .fill = fill };
    if (!(((uintptr_t)rx | chunk) & 7u)) {
        j.rx = rx; j.rx_stride = chunk;
        return run_blocking(&j);
    }
    uint32_t stride = (chunk + 7u) & ~7u;
    if (stride * n_lanes > sizeof(staging)) return ZL_E_TOOBIG;
    spi_wait_idle();
    j.rx = staging; j.rx_stride = stride;
    int r = run_blocking(&j);
    if (r == ZL_OK)
        for (unsigned i = 0; i < n_lanes; i++)
            fast_memcpy((uint8_t *)rx + i * chunk, staging + i * stride, chunk);
    return r;
}
