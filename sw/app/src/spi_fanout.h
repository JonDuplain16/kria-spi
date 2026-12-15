/*
 * spi_fanout.h -- driver for axi_stripe_dma + N x axis_spi_master.
 *
 * One transfer = N lanes x `chunk` bytes, all lanes clocked out in parallel.
 * Lane i reads  tx + i*tx_stride  and (optionally) writes its MISO bytes to rx + i*rx_stride.
 * The simplest use: spi_write(buf, len) splits buf into N equal parts.
 *
 * Asynchronous jobs: spi_submit() queues a job and returns at once; spi_service() (called
 * from the main loop) starts queued jobs and calls job->cb when a job is done. The blocking
 * helpers (spi_write / spi_xfer / spi_read) wait for completion.
 *
 * DMA rules (enforced by spi_submit, handled for you by the blocking helpers):
 *   tx, rx, tx_stride, rx_stride must be multiples of 8; buffers below 4 GB (any normal
 *   variable or slot is: the firmware lives in the low 2 GB of DDR).
 *   rx may equal tx (in-place readback: lane i's MISO bytes replace its MOSI bytes).
 */
#ifndef SPI_FANOUT_H
#define SPI_FANOUT_H
#include <stdint.h>
#include <stdbool.h>
#include "zl_proto.h"

typedef void (*spi_done_cb_t)(void *ctx, int status, uint32_t cycles);

typedef struct {
    const void   *tx;          /* NULL = send `fill` (read-only transfer) */
    void         *rx;          /* NULL = no readback */
    uint32_t      chunk;       /* bytes per lane */
    uint32_t      tx_stride;   /* bytes between lane starts (usually = chunk) */
    uint32_t      rx_stride;
    uint32_t      lane_mask;   /* 0 = all lanes */
    uint8_t       fill;
    bool          tx_clean;    /* tx is already flushed from the D-cache (skip the flush) */
    spi_done_cb_t cb;          /* called from spi_service(); may be NULL */
    void         *ctx;
} spi_job_t;

typedef struct {
    uint8_t  sclk_div, mode, lsb_first, cs_active_high, loopback;
    uint8_t  cs_setup, cs_hold, cs_idle, miso_delay;
    uint16_t frame_bytes;
} spi_lane_cfg_t;

int      spi_init(void);                  /* probe hardware, apply app_config.h defaults */
unsigned spi_lanes(void);                 /* N, read from the hardware */
int      spi_set_cfg(unsigned lane, const spi_lane_cfg_t *c);   /* while idle */
void     spi_get_cfg(unsigned lane, spi_lane_cfg_t *c);

int      spi_submit(const spi_job_t *job);       /* ZL_OK / ZL_E_ARG / ZL_E_BUSY (queue full) */
void     spi_service(void);                      /* main-loop poll */
bool     spi_idle(void);                         /* no job running or queued */
void     spi_wait_idle(void);

/* blocking helpers: len must be a multiple of the lane count; any alignment */
int      spi_write(const void *buf, uint32_t len);
int      spi_xfer(const void *tx, void *rx, uint32_t len);       /* rx gets N parts, packed */
int      spi_read(void *rx, uint32_t bytes_per_lane, uint8_t fill);

uint32_t spi_last_cycles(void);                  /* 100 MHz cycles of the last transfer */

/* Lockstep (on by default, APP_SPI_LOCKSTEP): all lanes of a transfer load every byte on the
 * same FPGA clock cycle. With identical lane settings the SCLK and CS waveforms of all
 * lanes are then cycle-identical, so one SCLK (and CS) wire can serve every slave.
 * spi_sync_err() counts the 10 ns cycles in which the lanes' SCLK or CS differed during
 * lockstep transfers since the last clear: it stays 0 unless lanes have different settings. */
void     spi_set_sync(bool on);                  /* takes effect with the next transfer */
bool     spi_get_sync(void);
uint32_t spi_sync_err(void);
void     spi_sync_err_clear(void);
uint32_t spi_dma_id(void);

#endif
