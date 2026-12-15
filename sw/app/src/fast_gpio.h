/*
 * fast_gpio.h -- PS -> PL pin control with one bus write per operation.
 *
 * AXI GPIO only has a data register, so a "set one pin" normally costs a read (a full
 * round trip over HPM0, ~150-250 ns) plus a write. Here every port keeps a shadow of its
 * output register: set/clear/toggle/write are a single posted store (the CPU does not
 * wait for it). Reads of pin levels still go to the hardware.
 *
 *   gpio_dir_output(GPIO_PORT_HDR, 1u << 2);       // J21 pin 7 becomes an output
 *   gpio_set(GPIO_PORT_HDR, 1u << 2);              // ... and goes high
 *   gpio_clear(GPIO_PORT_HDR, 1u << 2);
 *   gpio_write(GPIO_PORT_BOARD_OUT, BOARD_LEDS, BOARD_LED1);   // user LED 1 on, LED 0 off
 *   uint32_t pins = gpio_read(GPIO_PORT_PMOD1) & 0xFF;
 *
 * Header and Pmod GPIO pins start as inputs (high-Z): call gpio_dir_output(port, mask) first.
 */
#ifndef FAST_GPIO_H
#define FAST_GPIO_H
#include <stdint.h>
#include <stddef.h>
#include "platform_map.h"

typedef struct {
    volatile uint32_t *data;
    volatile uint32_t *tri;      /* 1 = input */
    uint32_t out;                /* shadow of the data register */
    uint32_t tri_shadow;
} gpio_port_t;

extern gpio_port_t g_gpio[GPIO_NUM_PORTS];

/* register access: a plain posted store / load on the target */
#ifdef FWSIM
#include "xil_io.h"
static inline void     gpio_reg_wr(volatile uint32_t *r, uint32_t v) { Xil_Out32((UINTPTR)r, v); }
static inline uint32_t gpio_reg_rd(volatile uint32_t *r)             { return Xil_In32((UINTPTR)r); }
#else
static inline void     gpio_reg_wr(volatile uint32_t *r, uint32_t v) { *r = v; }
static inline uint32_t gpio_reg_rd(volatile uint32_t *r)             { return *r; }
#endif

void gpio_init(void);

static inline void gpio_write(unsigned port, uint32_t mask, uint32_t value)
{
    gpio_port_t *g = &g_gpio[port];
    g->out = (g->out & ~mask) | (value & mask);
    gpio_reg_wr(g->data, g->out);
}
static inline void gpio_set(unsigned port, uint32_t mask)    { gpio_port_t *g = &g_gpio[port]; g->out |= mask;  gpio_reg_wr(g->data, g->out); }
static inline void gpio_clear(unsigned port, uint32_t mask)  { gpio_port_t *g = &g_gpio[port]; g->out &= ~mask; gpio_reg_wr(g->data, g->out); }
static inline void gpio_toggle(unsigned port, uint32_t mask) { gpio_port_t *g = &g_gpio[port]; g->out ^= mask;  gpio_reg_wr(g->data, g->out); }
static inline uint32_t gpio_read(unsigned port)              { return gpio_reg_rd(g_gpio[port].data); }
static inline uint32_t gpio_get_out(unsigned port)           { return g_gpio[port].out; }

/* 1 bits in mask become outputs (value 1) or inputs (value 0) */
static inline void gpio_dir(unsigned port, uint32_t mask, uint32_t outputs)
{
    gpio_port_t *g = &g_gpio[port];
    if (!g->tri) return;
    g->tri_shadow = (g->tri_shadow & ~mask) | (~outputs & mask);
    gpio_reg_wr(g->tri, g->tri_shadow);
}
static inline void gpio_dir_output(unsigned port, uint32_t mask) { gpio_dir(port, mask, mask); }
static inline void gpio_dir_input(unsigned port, uint32_t mask)  { gpio_dir(port, mask, 0); }

#endif
