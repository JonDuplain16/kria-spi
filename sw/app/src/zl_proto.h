/*
 * zl_proto.h -- the "ZL" UDP protocol (also implemented by host/zlink.py).
 *
 * Every datagram = 28-byte header + payload chunk, little-endian.
 * A message of total_len bytes is cut into chunk_cnt chunks (any sizes; the host uses
 * 1408 bytes). Chunk k carries bytes [offset, offset+len) and may arrive in any order;
 * duplicates are ignored. The board hands the complete message to the command handler.
 * Replies use the same format with ZL_F_REPLY set, the same msg_id and cmd, and a status.
 */
#ifndef ZL_PROTO_H
#define ZL_PROTO_H
#include <stdint.h>

#define ZL_MAGIC        0x4C5Au      /* bytes 'Z' 'L' on the wire */
#define ZL_VERSION      1

/* flags */
#define ZL_F_ACK_REQ    0x01u        /* sender wants a confirmation (status reply). Without it the
                                        board sends nothing back unless the command returns data. */
#define ZL_F_REPLY      0x02u        /* set by the board on replies */

typedef struct __attribute__((packed)) {
    uint16_t magic;
    uint8_t  version;
    uint8_t  flags;
    uint16_t cmd;
    uint16_t status;        /* replies: ZL_OK or an error code */
    uint32_t msg_id;
    uint32_t total_len;     /* payload bytes of the whole message */
    uint32_t offset;        /* where this chunk goes */
    uint32_t chunk_idx;
    uint32_t chunk_cnt;
} zl_hdr_t;
#define ZL_HDR_LEN      28

/* status codes */
#define ZL_OK           0
#define ZL_E_UNKNOWN    1            /* no handler for cmd */
#define ZL_E_ARG        2            /* bad payload / length */
#define ZL_E_BUSY       3            /* no free buffer / queue full */
#define ZL_E_TOOBIG     4            /* message larger than a slot */
#define ZL_E_HW         5            /* DMA / AXI error */

/* ---------------------------------------------------------------- built-in commands */
#define ZL_CMD_PING        0x0001    /* -> zl_info_t */
#define ZL_CMD_STATS       0x0002    /* -> zl_stats_t                                  */
#define ZL_CMD_STATS_CLEAR 0x0003
#define ZL_CMD_BENCH       0x0004    /* run on-board benchmarks -> zl_bench_t */

#define ZL_CMD_SPI_WRITE   0x0010    /* payload split in N equal parts, one per lane     */
#define ZL_CMD_SPI_XFER    0x0011    /* same, and the reply carries the MISO bytes        */
#define ZL_CMD_SPI_READ    0x0012    /* zl_spi_read_t -> N * bytes_per_lane MISO bytes    */
#define ZL_CMD_SPI_CFG     0x0013    /* zl_spi_cfg_t                                     */
#define ZL_CMD_SPI_INFO    0x0014    /* -> zl_spi_cfg_t per lane                          */
#define ZL_CMD_SPI_SYNC    0x0015    /* zl_spi_sync_t (optional) -> zl_spi_sync_reply_t   */

#define ZL_CMD_GPIO_WRITE  0x0020    /* zl_gpio_t: bits under mask := value               */
#define ZL_CMD_GPIO_READ   0x0021    /* zl_gpio_t{port} -> uint32 pin levels               */
#define ZL_CMD_GPIO_DIR    0x0022    /* zl_gpio_t: mask = bits to set, value 1 = output    */

#define ZL_CMD_REG_WRITE   0x0030    /* zl_reg_t (PL AXI address space only)               */
#define ZL_CMD_REG_READ    0x0031    /* zl_reg_t{addr} -> uint32                           */

#define ZL_CMD_USER_FIRST  0x1000    /* 0x1000..0x7FFF: your commands (app_main.c)          */

typedef struct __attribute__((packed)) {
    uint32_t fw_version;
    uint32_t hw_id_dma;         /* stripe DMA ID register */
    uint8_t  num_lanes;
    uint8_t  num_gpio_ports;
    uint16_t reply_chunk;
    uint32_t slot_size;
    uint32_t num_slots;
    uint64_t uptime_us;
} zl_info_t;

typedef struct __attribute__((packed)) {
    uint32_t lane_mask;         /* lanes to configure (bit i = lane i) */
    uint8_t  sclk_div;          /* SCLK = 100 MHz / (2*div) */
    uint8_t  mode;              /* CPOL<<1 | CPHA */
    uint8_t  lsb_first;
    uint8_t  cs_active_high;
    uint8_t  loopback;          /* internal MOSI->MISO, for self-test */
    uint8_t  cs_setup, cs_hold, cs_idle;   /* aclk cycles */
    uint8_t  miso_delay;        /* 0 = automatic (div + 2) */
    uint8_t  pad;
    uint16_t frame_bytes;       /* 0 = CS spans the lane's chunk */
} zl_spi_cfg_t;

/* lockstep control. An empty payload only queries. */
typedef struct __attribute__((packed)) {
    uint8_t  enable;            /* 0 = lanes free-running, 1 = lockstep, 0xFF = leave as is */
    uint8_t  clear_err;         /* 1 = clear the misalignment counter */
    uint8_t  pad[2];
} zl_spi_sync_t;

typedef struct __attribute__((packed)) {
    uint32_t enabled;
    uint32_t sync_err;          /* 10 ns cycles with differing SCLK/CS between lanes (before the clear) */
} zl_spi_sync_reply_t;

typedef struct __attribute__((packed)) {
    uint32_t bytes_per_lane;
    uint8_t  fill;              /* MOSI byte sent while reading */
    uint8_t  pad[3];
} zl_spi_read_t;

typedef struct __attribute__((packed)) {
    uint8_t  port;              /* 0 = LEDs + fan (out), 1 = spare Pi header pins, 2..5 = Pmod 1..4 */
    uint8_t  pad[3];
    uint32_t mask;
    uint32_t value;
} zl_gpio_t;

typedef struct __attribute__((packed)) {
    uint32_t addr;
    uint32_t value;
} zl_reg_t;

#endif
