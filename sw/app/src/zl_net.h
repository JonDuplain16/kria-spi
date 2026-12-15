/*
 * zl_net.h -- UDP message transport: lwIP bring-up, chunk reassembly, dispatch, replies.
 *
 * A received message is passed to its command handler as a zl_msg_t:
 *     msg->data / msg->len   the complete payload (contiguous)
 *     msg->cmd, msg->flags   from the header
 * The handler returns a ZL_* status. Send-and-forget is the default: the transport replies
 * (status only) just when the sender set ZL_F_ACK_REQ. Without it nothing is sent back and
 * a failure is only counted (g_stats.unacked_errors). A handler that returns data calls
 * zl_reply(), which always sends.
 *
 * Asynchronous handlers (e.g. data still being clocked out by the SPI DMA) return
 * ZL_ASYNC: the message (and its buffer) stays valid until the handler calls
 * zl_finish(msg, status, reply_data, reply_len) later from the main loop.
 *
 * Buffers: multi-chunk messages are reassembled in a "slot" (APP_SLOT_SIZE bytes,
 * 4 KB aligned, already flushed from the D-cache so the PL DMA can read it as is).
 * Single-datagram messages are delivered zero-copy from the network buffer
 * (msg->in_slot == false; data is not 8-byte aligned and not flushed).
 */
#ifndef ZL_NET_H
#define ZL_NET_H
#include <stdint.h>
#include <stdbool.h>
#include "lwip/ip_addr.h"
#include "zl_proto.h"

#define ZL_ASYNC  0xFFFF

typedef struct zl_msg {
    uint16_t cmd;
    uint8_t  flags;
    uint32_t msg_id;
    uint8_t *data;
    uint32_t len;
    bool     in_slot;        /* data lives in a reassembly slot (aligned, cache-clean) */
    int      slot;           /* slot index or -1 */
    struct pbuf *p;          /* zero-copy network buffer or NULL */
    ip_addr_t src_ip;
    uint16_t src_port;
    bool     replied;
    uint64_t t_first;        /* timer ticks: first chunk arrived */
    uint64_t t_done;         /* complete */
} zl_msg_t;

typedef int (*zl_handler_t)(zl_msg_t *msg);
typedef struct { uint16_t cmd; zl_handler_t fn; const char *name; } zl_cmd_t;

int  zl_net_init(void);          /* netif + UDP socket */
void zl_net_poll(void);          /* main loop: RX processing + timers */

/* reply to msg (chunked automatically). May be called once per message. */
int  zl_reply(zl_msg_t *msg, uint16_t status, const void *data, uint32_t len);
/* complete an asynchronous message: reply (if needed) and release its buffers */
void zl_finish(zl_msg_t *msg, uint16_t status, const void *data, uint32_t len);

/* move a zero-copy message into a slot (aligned + flushed), e.g. before a DMA */
int  zl_msg_to_slot(zl_msg_t *msg);
/* scratch slots for handlers that need a big aligned buffer (-1 if none free) */
int      zl_slot_alloc(void);
uint8_t *zl_slot_ptr(int slot);
void     zl_slot_free(int slot);

/* send an unsolicited message to the last host that talked to the board */
int  zl_send_event(uint16_t cmd, const void *data, uint32_t len);

typedef struct __attribute__((packed)) {
    uint32_t rx_datagrams, rx_bytes, rx_msgs, rx_bad, rx_dup, rx_filtered;
    uint32_t rx_no_slot, rx_timeout, rx_too_big;
    uint32_t tx_datagrams, tx_retry, tx_fail;
    uint32_t spi_jobs, spi_bytes, spi_errors, spi_busy;
    uint32_t lwip_mem_err;
    uint32_t lwip_drop;              /* frames the GEM could not store (no RX buffer / overrun) */
    uint32_t last_msg_us;            /* first chunk -> handler, last message */
    uint32_t last_spi_cycles;
    uint32_t loop_max_us;            /* longest main-loop iteration */
    uint32_t lwip_drop_sw;           /* frames dropped inside lwIP (link + IP + UDP) */
    uint32_t rx_resets;              /* RX-path resets by the lock-up watchdog */
    uint32_t spi_sync_err;           /* lockstep misalignment cycles (FPGA counter) */
    uint32_t unacked_errors;         /* commands sent without ZL_F_ACK_REQ that failed (nobody was told) */
} zl_stats_t;
extern zl_stats_t g_stats;

#endif
