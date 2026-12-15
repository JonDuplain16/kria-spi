#include <string.h>
#include "zl_net.h"
#include "app_config.h"
#include "fastmem.h"
#include "xparameters.h"
#include "xil_printf.h"
#include "lwip/init.h"
#include "lwip/udp.h"
#include "lwip/pbuf.h"
#include "lwip/etharp.h"
#include "lwip/ip4_frag.h"
#include "lwip/dhcp.h"
#include "lwip/stats.h"
#include "netif/xadapter.h"
#include "xil_io.h"

zl_stats_t g_stats;

int zl_dispatch(zl_msg_t *m);                 /* commands.c */
void xemacpsif_resetrx_on_no_rxdata(struct netif *netif);

static struct netif   netif;
static struct udp_pcb *pcb;
static ip_addr_t      allow_ip;
static ip_addr_t      last_host_ip;
static uint16_t       last_host_port;

/* ------------------------------------------------------------------ slots */
#define BITMAP_WORDS ((APP_SLOT_SIZE / APP_MIN_CHUNK + 31u) / 32u)
#define MAX_CHUNKS   (BITMAP_WORDS * 32u)
enum { SLOT_FREE, SLOT_FILLING, SLOT_BUSY };
typedef struct {
    int       state;
    uint32_t  msg_id;
    ip_addr_t src;
    uint16_t  port;
    uint16_t  cmd;
    uint8_t   flags;
    uint32_t  total, chunk_cnt, got_chunks, got_bytes;
    uint32_t  last_ms;
    uint64_t  t_first;
    uint32_t  bitmap[BITMAP_WORDS];
} slot_t;
static slot_t  slots[APP_NUM_SLOTS];
static uint8_t slot_mem[APP_NUM_SLOTS][APP_SLOT_SIZE] __attribute__((aligned(4096), section(".bigbuf")));

int zl_slot_alloc(void)
{
    for (int i = 0; i < APP_NUM_SLOTS; i++)
        if (slots[i].state == SLOT_FREE) { slots[i].state = SLOT_BUSY; return i; }
    return -1;
}
uint8_t *zl_slot_ptr(int s) { return slot_mem[s]; }
void zl_slot_free(int s)    { if (s >= 0 && s < APP_NUM_SLOTS) slots[s].state = SLOT_FREE; }

/* ------------------------------------------------------------------ message pool */
#define MSG_POOL 16
static zl_msg_t msg_pool[MSG_POOL];
static bool     msg_used[MSG_POOL];

static zl_msg_t *msg_get(void)
{
    for (int i = 0; i < MSG_POOL; i++)
        if (!msg_used[i]) { msg_used[i] = true; memset(&msg_pool[i], 0, sizeof(zl_msg_t)); msg_pool[i].slot = -1; return &msg_pool[i]; }
    return NULL;
}
static void msg_put(zl_msg_t *m)
{
    if (m->p) { pbuf_free(m->p); m->p = NULL; }
    if (m->slot >= 0) { zl_slot_free(m->slot); m->slot = -1; }
    msg_used[m - msg_pool] = false;
}

/* ------------------------------------------------------------------ TX */
static err_t send_dgram(struct pbuf *q, const ip_addr_t *ip, uint16_t port)
{
    err_t e;
    uint64_t t_give_up = now_ticks() + us_to_ticks(200000);
    for (;;) {
        e = udp_sendto(pcb, q, ip, port);
        if (e != ERR_MEM || now_ticks() > t_give_up) break;
        g_stats.tx_retry++;               /* TX ring full: the TX-done interrupt frees it */
    }
    if (e == ERR_OK) g_stats.tx_datagrams++;
    else g_stats.tx_fail++;
    return e;
}

static int send_msg(const ip_addr_t *ip, uint16_t port, uint16_t cmd, uint8_t flags, uint32_t msg_id,
                    uint16_t status, const void *data, uint32_t len)
{
    uint32_t cnt = len ? (len + APP_REPLY_CHUNK - 1) / APP_REPLY_CHUNK : 1;
    const uint8_t *src = (const uint8_t *)data;
    for (uint32_t k = 0; k < cnt; k++) {
        uint32_t off  = k * APP_REPLY_CHUNK;
        uint32_t plen = (len - off < APP_REPLY_CHUNK) ? len - off : APP_REPLY_CHUNK;
        if (!len) plen = 0;
        /* Reply buffers come from PBUF_POOL, never the lwIP heap: the GEM adapter frees sent
         * buffers in its TX-done interrupt, and pool (memp) operations are interrupt-safe
         * (SYS_ARCH_PROTECT), whereas heap operations in a NO_SYS build are not. A heap free
         * racing a heap alloc corrupted a queued reply about once per 10^5 datagrams.
         * Large replies can outrun the TX ring: wait for the TX-done interrupt to release
         * buffers instead of dropping the datagram. */
        struct pbuf *q = NULL;
        uint64_t t_give_up = now_ticks() + us_to_ticks(200000);              /* 200 ms */
        while (!(q = pbuf_alloc(PBUF_TRANSPORT, (u16_t)(ZL_HDR_LEN + plen), PBUF_POOL)) || q->next) {
            if (q) { pbuf_free(q); q = NULL; g_stats.tx_fail++; return ZL_E_ARG; }   /* must be 1 pbuf */
            g_stats.tx_retry++;
            if (now_ticks() > t_give_up) { g_stats.tx_fail++; return ZL_E_BUSY; }
        }
        zl_hdr_t *h = (zl_hdr_t *)q->payload;
        h->magic = ZL_MAGIC; h->version = ZL_VERSION; h->flags = flags;
        h->cmd = cmd; h->status = status; h->msg_id = msg_id;
        h->total_len = len; h->offset = off; h->chunk_idx = k; h->chunk_cnt = cnt;
        if (plen) fast_memcpy((uint8_t *)q->payload + ZL_HDR_LEN, src + off, plen);
        err_t e = send_dgram(q, ip, port);
        pbuf_free(q);
        if (e != ERR_OK) return ZL_E_BUSY;
    }
    return ZL_OK;
}

int zl_reply(zl_msg_t *m, uint16_t status, const void *data, uint32_t len)
{
    if (m->replied) return ZL_OK;
    m->replied = true;
    return send_msg(&m->src_ip, m->src_port, m->cmd, ZL_F_REPLY, m->msg_id, status, data, len);
}

int zl_send_event(uint16_t cmd, const void *data, uint32_t len)
{
    if (!last_host_port) return ZL_E_ARG;
    return send_msg(&last_host_ip, last_host_port, cmd, ZL_F_REPLY, 0, ZL_OK, data, len);
}

void zl_finish(zl_msg_t *m, uint16_t status, const void *data, uint32_t len)
{
    /* Send-and-forget is the default: the board answers only when the sender asked
     * (ZL_F_ACK_REQ) or the command returns data. A failed command nobody asked about is
     * counted, not reported. */
    if (!m->replied) {
        if (len || (m->flags & ZL_F_ACK_REQ)) zl_reply(m, status, data, len);
        else if (status != ZL_OK) g_stats.unacked_errors++;
    }
    msg_put(m);
}

int zl_msg_to_slot(zl_msg_t *m)
{
    if (m->in_slot) return ZL_OK;
    int s = zl_slot_alloc();
    if (s < 0) return ZL_E_BUSY;
    fast_memcpy(slot_mem[s], m->data, m->len);
    dma_flush(slot_mem[s], m->len);
    m->data = slot_mem[s];
    m->slot = s;
    m->in_slot = true;
    if (m->p) { pbuf_free(m->p); m->p = NULL; }
    return ZL_OK;
}

/* ------------------------------------------------------------------ dispatch */
static void deliver(zl_msg_t *m)
{
    m->t_done = now_ticks();
    g_stats.rx_msgs++;
    g_stats.last_msg_us = (uint32_t)ticks_to_us(m->t_done - m->t_first);
    int st = zl_dispatch(m);
    if (st == ZL_ASYNC) return;               /* handler calls zl_finish later */
    zl_finish(m, (uint16_t)st, NULL, 0);
}

/* copy a pbuf chain (skipping `skip` bytes) to dst */
static void copy_chain(uint8_t *dst, const struct pbuf *p, uint32_t skip, uint32_t len)
{
    for (; p && len; p = p->next) {
        if (skip >= p->len) { skip -= p->len; continue; }
        uint32_t n = p->len - skip;
        if (n > len) n = len;
        fast_memcpy(dst, (const uint8_t *)p->payload + skip, n);
        dst += n; len -= n; skip = 0;
    }
}

static void udp_rx(void *arg, struct udp_pcb *upcb, struct pbuf *p, const ip_addr_t *addr, u16_t port)
{
    (void)arg; (void)upcb;
    g_stats.rx_datagrams++;
    g_stats.rx_bytes += p->tot_len;
    if ((!ip_addr_isany(&allow_ip) && !ip_addr_cmp(&allow_ip, addr)) ||
        (APP_ALLOW_SRC_PORT && port != APP_ALLOW_SRC_PORT)) {
        g_stats.rx_filtered++; pbuf_free(p); return;
    }
    zl_hdr_t h;
    if (p->tot_len < ZL_HDR_LEN) goto bad;
    if (p->len >= ZL_HDR_LEN) memcpy(&h, p->payload, ZL_HDR_LEN);
    else pbuf_copy_partial(p, &h, ZL_HDR_LEN, 0);
    uint32_t plen = p->tot_len - ZL_HDR_LEN;
    if (h.magic != ZL_MAGIC || h.version != ZL_VERSION || h.chunk_cnt == 0 || h.chunk_idx >= h.chunk_cnt ||
        h.offset > h.total_len || plen > h.total_len - h.offset) goto bad;
    if (h.total_len > APP_SLOT_SIZE || h.chunk_cnt > MAX_CHUNKS) {
        g_stats.rx_too_big++;
        if (h.flags & ZL_F_ACK_REQ) send_msg(addr, port, h.cmd, ZL_F_REPLY, h.msg_id, ZL_E_TOOBIG, NULL, 0);
        else if (h.chunk_idx == 0) g_stats.unacked_errors++;
        pbuf_free(p); return;
    }
    ip_addr_copy(last_host_ip, *addr);
    last_host_port = port;
    uint64_t t0 = now_ticks();

    if (h.chunk_cnt == 1) {
        if (plen != h.total_len) goto bad;
        zl_msg_t *m = msg_get();
        if (!m) { g_stats.rx_no_slot++; pbuf_free(p); return; }
        m->cmd = h.cmd; m->flags = h.flags; m->msg_id = h.msg_id; m->len = plen;
        ip_addr_copy(m->src_ip, *addr); m->src_port = port; m->t_first = t0;
        if (p->len == p->tot_len) {               /* zero copy */
            m->data = (uint8_t *)p->payload + ZL_HDR_LEN;
            m->p = p;
        } else {                                   /* IP-reassembled datagram: chained pbufs */
            int s = zl_slot_alloc();
            if (s < 0) { g_stats.rx_no_slot++; msg_put(m); pbuf_free(p); return; }
            copy_chain(slot_mem[s], p, ZL_HDR_LEN, plen);
            dma_flush(slot_mem[s], plen);
            pbuf_free(p);
            m->data = slot_mem[s]; m->slot = s; m->in_slot = true;
        }
        deliver(m);
        return;
    }

    /* multi-chunk: find the slot of this message, or open one */
    slot_t *sl = NULL;
    int si = -1;
    for (int i = 0; i < APP_NUM_SLOTS; i++)
        if (slots[i].state == SLOT_FILLING && slots[i].msg_id == h.msg_id && slots[i].port == port &&
            ip_addr_cmp(&slots[i].src, addr)) { sl = &slots[i]; si = i; break; }
    if (!sl) {
        si = zl_slot_alloc();
        if (si < 0) {
            g_stats.rx_no_slot++;
            pbuf_free(p); return;
        }
        sl = &slots[si];
        sl->state = SLOT_FILLING;
        sl->msg_id = h.msg_id; ip_addr_copy(sl->src, *addr); sl->port = port;
        sl->cmd = h.cmd; sl->flags = h.flags; sl->total = h.total_len; sl->chunk_cnt = h.chunk_cnt;
        sl->got_chunks = 0; sl->got_bytes = 0; sl->t_first = t0;
        memset(sl->bitmap, 0, ((h.chunk_cnt + 31u) / 32u) * 4u);
    } else if (h.total_len != sl->total || h.chunk_cnt != sl->chunk_cnt) {
        goto bad;
    }
    uint32_t w = h.chunk_idx >> 5, b = 1u << (h.chunk_idx & 31u);
    if (sl->bitmap[w] & b) { g_stats.rx_dup++; pbuf_free(p); return; }
    sl->bitmap[w] |= b;
    uint8_t *dst = slot_mem[si] + h.offset;
    copy_chain(dst, p, ZL_HDR_LEN, plen);
    pbuf_free(p);
    dma_flush(dst, plen);                         /* keep the slot DMA-ready as it fills */
    sl->got_chunks++;
    sl->got_bytes += plen;
    sl->last_ms = now_ms();
    if (sl->got_chunks == sl->chunk_cnt) {
        zl_msg_t *m = msg_get();
        if (!m || sl->got_bytes != sl->total) {
            if (m) msg_put(m);
            g_stats.rx_bad++;
            sl->state = SLOT_FREE;
            return;
        }
        sl->state = SLOT_BUSY;
        m->cmd = sl->cmd; m->flags = sl->flags; m->msg_id = sl->msg_id;
        m->data = slot_mem[si]; m->len = sl->total; m->in_slot = true; m->slot = si;
        ip_addr_copy(m->src_ip, sl->src); m->src_port = sl->port; m->t_first = sl->t_first;
        deliver(m);
    }
    return;
bad:
    g_stats.rx_bad++;
    pbuf_free(p);
}

/* ------------------------------------------------------------------ RX watchdog
 * GEM RX lock-up workaround (Xilinx AR 692601: under heavy traffic the RX path can stop).
 * The stock xemacpsif_resetrx_on_no_rxdata() toggles RX-enable whenever no frame arrived for
 * two 100 ms polls -- i.e. every ~200 ms on an idle link -- and a frame arriving during the
 * toggle is lost (seen as rare reassembly timeouts at the start of a burst). Here the RX
 * path is reset only when it is really stuck: frames are arriving (resource / overrun error
 * counters move) but none are delivered. The GEM statistics registers clear on read. */
#define GEM_RXCNT     0x158u     /* frames received */
#define GEM_RXRESERR  0x1A0u     /* receive resource errors (no buffer) */
#define GEM_RXOVR     0x1A4u     /* receive overruns */
#define GEM_NWCTRL    0x000u
#define GEM_RXEN      (1u << 2)
static void rx_watchdog(void)
{
    static unsigned stuck;
    UINTPTR base = XPAR_XEMACPS_0_BASEADDR;
    uint32_t good = Xil_In32(base + GEM_RXCNT);
    uint32_t errs = Xil_In32(base + GEM_RXRESERR) + Xil_In32(base + GEM_RXOVR);
    g_stats.lwip_drop += errs;
    if (good == 0 && errs != 0) {
        if (++stuck >= 2) {
            uint32_t c = Xil_In32(base + GEM_NWCTRL);
            Xil_Out32(base + GEM_NWCTRL, c & ~GEM_RXEN);
            Xil_Out32(base + GEM_NWCTRL, c | GEM_RXEN);
            g_stats.rx_resets++;
            stuck = 0;
        }
    } else {
        stuck = 0;
    }
}

/* ------------------------------------------------------------------ init / poll */
int zl_net_init(void)
{
    ip_addr_t ip, mask, gw;
    unsigned char mac[6] = APP_MAC_ADDR;
    lwip_init();
#if APP_USE_DHCP
    ip_addr_set_zero(&ip); ip_addr_set_zero(&mask); ip_addr_set_zero(&gw);
#else
    ipaddr_aton(APP_IP_ADDR, &ip);
    ipaddr_aton(APP_IP_NETMASK, &mask);
    ipaddr_aton(APP_IP_GATEWAY, &gw);
#endif
    ipaddr_aton(APP_ALLOW_SRC_IP, &allow_ip);
    if (!xemac_add(&netif, &ip, &mask, &gw, mac, XPAR_XEMACPS_0_BASEADDR)) {
        xil_printf("zl_net: xemac_add failed\r\n");
        return -1;
    }
    /* xemac_add has probed the PHY (TI DP83867 on GEM1: RGMII delays, autonegotiation, MAC
     * speed + clock). If no cable was plugged in, the link is brought up later by
     * eth_link_detect() from zl_net_poll(). */
    netif_set_default(&netif);
    netif_set_up(&netif);
#if APP_USE_DHCP
    dhcp_start(&netif);
    uint32_t t0 = now_ms();
    while (!dhcp_supplied_address(&netif) && now_ms() - t0 < APP_DHCP_TIMEOUT_MS) zl_net_poll();
    if (!dhcp_supplied_address(&netif)) {
        dhcp_stop(&netif);
        ipaddr_aton(APP_IP_ADDR, &ip); ipaddr_aton(APP_IP_NETMASK, &mask); ipaddr_aton(APP_IP_GATEWAY, &gw);
        netif_set_addr(&netif, ip_2_ip4(&ip), ip_2_ip4(&mask), ip_2_ip4(&gw));
    }
#endif
    pcb = udp_new();
    if (!pcb || udp_bind(pcb, IP_ADDR_ANY, APP_UDP_PORT) != ERR_OK) return -1;
    udp_recv(pcb, udp_rx, NULL);
    xil_printf("zl_net: %s:%d up\r\n", ipaddr_ntoa(&netif.ip_addr), APP_UDP_PORT);
    return 0;
}

void zl_net_poll(void)
{
    static uint32_t t_100ms, t_250ms, t_1s, t_60s;
    while (xemacif_input(&netif) > 0) { }
    uint32_t ms = now_ms();
    if (ms - t_100ms >= 100) {
        t_100ms = ms;
        rx_watchdog();
        for (int i = 0; i < APP_NUM_SLOTS; i++)
            if (slots[i].state == SLOT_FILLING && ms - slots[i].last_ms > APP_REASM_TIMEOUT_MS) {
                slots[i].state = SLOT_FREE;
                g_stats.rx_timeout++;
            }
    }
#if LWIP_DHCP
    if (ms - t_250ms >= 500) { t_250ms = ms; dhcp_fine_tmr(); }
    if (ms - t_60s >= 60000) { t_60s = ms; dhcp_coarse_tmr(); }
#else
    (void)t_250ms; (void)t_60s;
#endif
    if (ms - t_1s >= 1000) {
        t_1s = ms;
        eth_link_detect(&netif);          /* cable unplugged / plugged: renegotiate, set the MAC speed */
        etharp_tmr();
#if IP_REASSEMBLY
        ip_reass_tmr();
#endif
#if LWIP_STATS
        g_stats.lwip_mem_err = lwip_stats.mem.err;
        g_stats.lwip_drop_sw = lwip_stats.link.drop + lwip_stats.ip.drop + lwip_stats.udp.drop;
#endif
    }
}
