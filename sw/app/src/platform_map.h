/*
 * platform_map.h -- PL register map. Must match hw/scripts/bd_system.tcl.
 * The number of SPI lanes is read from the stripe DMA at boot, so changing NSPI in the
 * hardware build needs no software change.
 */
#ifndef PLATFORM_MAP_H
#define PLATFORM_MAP_H

/* M_AXI_HPM0_FPD window (0xA000_0000) */
#define PL_STRIPE_DMA_BASE   0xA0000000u
#define PL_SPI_BASE(i)       (0xA0010000u + (uint32_t)(i) * 0x1000u)
#define PL_GPIO_BOARD_BASE   0xA0020000u
#define PL_GPIO_HDR_BASE     0xA0030000u
#define PL_GPIO_PMOD_BASE(k) (0xA0040000u + (uint32_t)(k) * 0x10000u)   /* k = 0..3 = Pmod 1..4 */
#define PL_NUM_GPIO_PMODS    4
#define PL_MAX_LANES         16
#define PL_CLK_HZ            100000000u  /* pl_clk0: the DMA cycle counter and SPI dividers count this */

/* GIC interrupt ID of pl_ps_irq0[0] */
#define PL_IRQ_STRIPE_DMA    121

/* GPIO "ports" as used by the GPIO commands and fast_gpio.h */
#define GPIO_PORT_BOARD_OUT  0   /* [0] user user LED 0, [1] user user LED 1, [2] fan_en_b (0 = fan on) */
#define GPIO_PORT_HDR        1   /* spare Raspberry Pi header pins, bit 0.. = J21 pins
                                    3 5 7 8 10 13 18 22 26 27 28 37 (with the default 4 SPI domains) */
#define GPIO_PORT_PMOD1      2   /* Pmod 1..4: bits 0-7 = board-file pins 1-8 */
#define GPIO_PORT_PMOD2      3
#define GPIO_PORT_PMOD3      4
#define GPIO_PORT_PMOD4      5
#define GPIO_NUM_PORTS       (2 + PL_NUM_GPIO_PMODS)

#define BOARD_LED0           (1u << 0)
#define BOARD_LED1           (1u << 1)
#define BOARD_LEDS           (BOARD_LED0 | BOARD_LED1)
#define BOARD_FAN_OFF        (1u << 2)   /* fan_en_b: leave 0 unless you know the thermal load */

#endif
