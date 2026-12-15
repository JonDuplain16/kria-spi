/*
 * fwsim.h -- host stand-ins for the Xilinx BSP and lwIP raw API, so the real firmware sources
 * (everything in sw/app/src except board.c) compile and run on a PC. See host/fwsim/README.md.
 * Every shim header in this directory just includes this file.
 */
#ifndef FWSIM_H
#define FWSIM_H
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>

/* ---------------------------------------------------------------- Xilinx types / BSP */
typedef uint8_t u8;  typedef uint16_t u16;  typedef uint32_t u32;  typedef uint64_t u64;
typedef int32_t s32;
typedef uintptr_t UINTPTR;
typedef intptr_t  INTPTR;
typedef uint64_t  XTime;
#define XST_SUCCESS 0
#define XST_FAILURE 1

#define XPAR_SCUGIC_SINGLE_DEVICE_ID 0
#define XPAR_XEMACPS_0_BASEADDR      0xFF0C0000u
#define COUNTS_PER_SECOND            99999001u       /* same odd value as the KR260 BSP */

void XTime_GetTime(XTime *t);
#define xil_printf printf
static inline void usleep(unsigned us) { (void)us; }

uint32_t Xil_In32(UINTPTR addr);                    /* -> pl_model.c */
void     Xil_Out32(UINTPTR addr, uint32_t value);

static inline void Xil_ICacheEnable(void) {}
static inline void Xil_DCacheEnable(void) {}
static inline void Xil_DCacheFlush(void) {}
void Xil_DCacheFlushRange(INTPTR adr, INTPTR len);      /* counted; checked by the PL model */
void Xil_DCacheInvalidateRange(INTPTR adr, INTPTR len);

typedef void (*Xil_ExceptionHandler)(void *);
#define XIL_EXCEPTION_ID_IRQ_INT 0
#define XIL_EXCEPTION_IRQ        0
static inline void Xil_ExceptionInit(void) {}
static inline void Xil_ExceptionRegisterHandler(int id, Xil_ExceptionHandler h, void *d) { (void)id; (void)h; (void)d; }
static inline void Xil_ExceptionEnableMask(int m) { (void)m; }
static inline int  XScuGic_DeviceInitialize(int id) { (void)id; return 0; }
static inline void XScuGic_DeviceInterruptHandler(void *d) { (void)d; }

/* ---------------------------------------------------------------- lwIP raw API subset */
typedef uint8_t u8_t;  typedef uint16_t u16_t;  typedef uint32_t u32_t;
typedef int8_t err_t;
#define ERR_OK   0
#define ERR_MEM  (-1)
#define LWIP_DHCP      0
#define LWIP_STATS     0
#define IP_REASSEMBLY  0

typedef struct { uint32_t addr; } ip_addr_t;        /* network byte order */
extern const ip_addr_t fwsim_ip_any;
#define IP_ADDR_ANY (&fwsim_ip_any)
#define ip_addr_isany(a)      ((a)->addr == 0)
#define ip_addr_cmp(a, b)     ((a)->addr == (b)->addr)
#define ip_addr_copy(d, s)    ((d) = (s))
#define ip_addr_set_zero(a)   ((a)->addr = 0)
#define ip_2_ip4(a)           (a)
int   ipaddr_aton(const char *cp, ip_addr_t *addr);
char *ipaddr_ntoa(const ip_addr_t *addr);

typedef enum { PBUF_TRANSPORT } pbuf_layer;
typedef enum { PBUF_POOL, PBUF_RAM } pbuf_type;
struct pbuf {
    struct pbuf *next;
    void  *payload;
    u16_t  tot_len;
    u16_t  len;
    int    ref;
};
struct pbuf *pbuf_alloc(pbuf_layer l, u16_t length, pbuf_type type);
u8_t  pbuf_free(struct pbuf *p);
u16_t pbuf_copy_partial(const struct pbuf *p, void *dataptr, u16_t len, u16_t offset);

struct netif { ip_addr_t ip_addr; void *state; };
struct udp_pcb { int unused; };
typedef void (*udp_recv_fn)(void *arg, struct udp_pcb *pcb, struct pbuf *p, const ip_addr_t *addr, u16_t port);
void  lwip_init(void);
struct udp_pcb *udp_new(void);
err_t udp_bind(struct udp_pcb *pcb, const ip_addr_t *ipaddr, u16_t port);
void  udp_recv(struct udp_pcb *pcb, udp_recv_fn recv, void *recv_arg);
err_t udp_sendto(struct udp_pcb *pcb, struct pbuf *p, const ip_addr_t *dst_ip, u16_t dst_port);
struct netif *xemac_add(struct netif *netif, ip_addr_t *ipaddr, ip_addr_t *netmask, ip_addr_t *gw,
                        unsigned char *mac, UINTPTR mac_baseaddr);
int   xemacif_input(struct netif *netif);
static inline void netif_set_default(struct netif *n) { (void)n; }
static inline void netif_set_up(struct netif *n) { (void)n; }
static inline void eth_link_detect(struct netif *n) { (void)n; }
static inline void etharp_tmr(void) {}

#endif
