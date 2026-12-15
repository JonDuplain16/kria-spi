/*
 * fwsim.c -- host implementation of the BSP / lwIP subset in shim/fwsim.h:
 * time from the performance counter, UDP over a real (localhost) socket, malloc'ed pbufs.
 */
#include <winsock2.h>
#include <windows.h>
#include <stdlib.h>
#include "fwsim.h"

const ip_addr_t fwsim_ip_any = { 0 };

/* ---------------------------------------------------------------- time */
void XTime_GetTime(XTime *t)
{
    static LARGE_INTEGER f, t0;
    LARGE_INTEGER c;
    if (!f.QuadPart) { QueryPerformanceFrequency(&f); QueryPerformanceCounter(&t0); }
    QueryPerformanceCounter(&c);
    uint64_t d = (uint64_t)(c.QuadPart - t0.QuadPart);
    *t = d / (uint64_t)f.QuadPart * COUNTS_PER_SECOND + d % (uint64_t)f.QuadPart * COUNTS_PER_SECOND / (uint64_t)f.QuadPart;
}

/* ---------------------------------------------------------------- cache calls (counted) */
uint64_t fwsim_flush_calls, fwsim_inval_calls;
void Xil_DCacheFlushRange(INTPTR adr, INTPTR len)      { (void)adr; (void)len; fwsim_flush_calls++; }
void Xil_DCacheInvalidateRange(INTPTR adr, INTPTR len) { (void)adr; (void)len; fwsim_inval_calls++; }

/* ---------------------------------------------------------------- addresses */
int ipaddr_aton(const char *cp, ip_addr_t *addr)
{
    unsigned a, b, c, d;
    if (sscanf(cp, "%u.%u.%u.%u", &a, &b, &c, &d) != 4) return 0;
    addr->addr = htonl(a << 24 | b << 16 | c << 8 | d);
    return 1;
}
char *ipaddr_ntoa(const ip_addr_t *addr)
{
    static char s[20];
    uint32_t h = ntohl(addr->addr);
    snprintf(s, sizeof(s), "%u.%u.%u.%u", h >> 24, h >> 16 & 255, h >> 8 & 255, h & 255);
    return s;
}

/* ---------------------------------------------------------------- pbufs */
struct pbuf *pbuf_alloc(pbuf_layer l, u16_t length, pbuf_type type)
{
    (void)l; (void)type;
    /* payload at an odd offset, like a real frame (14 + 20 + 8 header bytes before it) */
    struct pbuf *p = malloc(sizeof(*p) + 64 + length);
    if (!p) return NULL;
    p->next = NULL; p->payload = (uint8_t *)(p + 1) + 42; p->tot_len = p->len = length; p->ref = 1;
    return p;
}
u8_t pbuf_free(struct pbuf *p)
{
    if (p && --p->ref == 0) { free(p); return 1; }
    return 0;
}
u16_t pbuf_copy_partial(const struct pbuf *p, void *dataptr, u16_t len, u16_t offset)
{
    if (offset >= p->len) return 0;
    if (len > p->len - offset) len = (u16_t)(p->len - offset);
    memcpy(dataptr, (const uint8_t *)p->payload + offset, len);
    return len;
}

/* ---------------------------------------------------------------- UDP */
static SOCKET sock = INVALID_SOCKET;
static udp_recv_fn rx_fn;
static void *rx_arg;
static struct udp_pcb the_pcb;

void lwip_init(void)
{
    WSADATA w;
    WSAStartup(MAKEWORD(2, 2), &w);
    setvbuf(stdout, NULL, _IONBF, 0);
}
struct udp_pcb *udp_new(void) { return &the_pcb; }
err_t udp_bind(struct udp_pcb *pcb, const ip_addr_t *ipaddr, u16_t port)
{
    (void)pcb; (void)ipaddr;
    sock = socket(AF_INET, SOCK_DGRAM, 0);
    if (sock == INVALID_SOCKET) return ERR_MEM;
    int sz = 64 << 20;
    setsockopt(sock, SOL_SOCKET, SO_RCVBUF, (const char *)&sz, sizeof(sz));
    setsockopt(sock, SOL_SOCKET, SO_SNDBUF, (const char *)&sz, sizeof(sz));
    struct sockaddr_in a = { 0 };
    a.sin_family = AF_INET; a.sin_port = htons(port); a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(sock, (struct sockaddr *)&a, sizeof(a))) return ERR_MEM;
    u_long nb = 1;
    ioctlsocket(sock, FIONBIO, &nb);
    return ERR_OK;
}
void udp_recv(struct udp_pcb *pcb, udp_recv_fn recv, void *recv_arg) { (void)pcb; rx_fn = recv; rx_arg = recv_arg; }
err_t udp_sendto(struct udp_pcb *pcb, struct pbuf *p, const ip_addr_t *dst_ip, u16_t dst_port)
{
    (void)pcb;
    struct sockaddr_in a = { 0 };
    a.sin_family = AF_INET; a.sin_port = htons(dst_port); a.sin_addr.s_addr = dst_ip->addr;
    int r = sendto(sock, p->payload, p->len, 0, (struct sockaddr *)&a, sizeof(a));
    return r == p->len ? ERR_OK : ERR_MEM;
}
struct netif *xemac_add(struct netif *netif, ip_addr_t *ipaddr, ip_addr_t *netmask, ip_addr_t *gw,
                        unsigned char *mac, UINTPTR mac_baseaddr)
{
    (void)netmask; (void)gw; (void)mac; (void)mac_baseaddr;
    netif->ip_addr = *ipaddr;
    return netif;
}
int xemacif_input(struct netif *netif)
{
    (void)netif;
    static char buf[65536];
    struct sockaddr_in a;
    int alen = sizeof(a);
    if (sock == INVALID_SOCKET) return 0;
    int n = recvfrom(sock, buf, sizeof(buf), 0, (struct sockaddr *)&a, &alen);
    if (n < 0) return 0;
    struct pbuf *p = pbuf_alloc(PBUF_TRANSPORT, (u16_t)n, PBUF_POOL);
    if (!p) return 0;
    memcpy(p->payload, buf, (size_t)n);
    ip_addr_t ip = { a.sin_addr.s_addr };
    if (rx_fn) rx_fn(rx_arg, &the_pcb, p, &ip, ntohs(a.sin_port));
    else pbuf_free(p);
    return 1;
}

/* the carrier's PHY reset controller does not exist here */
int board_eth_phy_release(void) { return 0; }
