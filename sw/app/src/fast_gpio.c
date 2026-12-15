#include "fast_gpio.h"

/* AXI GPIO register offsets */
#define GPIO_DATA   0x0
#define GPIO_TRI    0x4

#define REG(base, off) ((volatile uint32_t *)(uintptr_t)((base) + (off)))

gpio_port_t g_gpio[GPIO_NUM_PORTS];

static void bidir(gpio_port_t *g, uint32_t base)
{
    g->data = REG(base, GPIO_DATA);
    g->tri  = REG(base, GPIO_TRI);
    g->out = 0;
    g->tri_shadow = 0xFFFFFFFFu;          /* all inputs */
    gpio_reg_wr(g->data, 0);
    gpio_reg_wr(g->tri, g->tri_shadow);
}

void gpio_init(void)
{
    /* board: output-only (no TRI register). 0 = LEDs off, fan on. */
    g_gpio[GPIO_PORT_BOARD_OUT] = (gpio_port_t){ REG(PL_GPIO_BOARD_BASE, GPIO_DATA), 0, 0, 0 };
    gpio_reg_wr(g_gpio[GPIO_PORT_BOARD_OUT].data, 0);
    bidir(&g_gpio[GPIO_PORT_HDR], PL_GPIO_HDR_BASE);
    for (unsigned k = 0; k < PL_NUM_GPIO_PMODS; k++) bidir(&g_gpio[GPIO_PORT_PMOD1 + k], PL_GPIO_PMOD_BASE(k));
}
