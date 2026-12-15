/*
 * main.c -- bare-metal entry: platform, network, SPI fan-out, GPIO, then a polling loop.
 * Your logic belongs in app_main.c; this file should rarely need changes.
 */
#include "xparameters.h"
#include "xil_cache.h"
#include "xil_exception.h"
#include "xscugic.h"
#include "xil_printf.h"
#include "zl_net.h"
#include "spi_fanout.h"
#include "fast_gpio.h"
#include "fastmem.h"
#include "board.h"
#include "app.h"
#include "app_config.h"

static void platform_init(void)
{
    Xil_ICacheEnable();
    Xil_DCacheEnable();
    /* GIC: the lwIP GEM adapter registers its handlers on it */
    Xil_ExceptionInit();
    XScuGic_DeviceInitialize(XPAR_SCUGIC_SINGLE_DEVICE_ID);
    Xil_ExceptionRegisterHandler(XIL_EXCEPTION_ID_IRQ_INT,
                                 (Xil_ExceptionHandler)XScuGic_DeviceInterruptHandler,
                                 (void *)XPAR_SCUGIC_SINGLE_DEVICE_ID);
}

int main(void)
{
    platform_init();
    xil_printf("\r\n== kria-net-spi (KR260) fw %d.%d.%d ==\r\n", APP_FW_VERSION >> 16, (APP_FW_VERSION >> 8) & 0xFF,
               APP_FW_VERSION & 0xFF);
    gpio_init();
    int r = spi_init();
    if (r) xil_printf("SPI fan-out not found (err %d) -- check the bitstream\r\n", r);
    else   xil_printf("SPI fan-out: %d lanes, DMA id %08x, lockstep %s\r\n", spi_lanes(), spi_dma_id(),
                      spi_get_sync() ? "on" : "off");
    r = board_eth_phy_release();
    if (r) xil_printf("Ethernet PHY reset controller (I2C1 0x11) not responding (err %d)\r\n", r);
    if (zl_net_init()) {
        xil_printf("network init failed\r\n");
        gpio_write(GPIO_PORT_BOARD_OUT, BOARD_LEDS, BOARD_LED1);   /* user LED 1 alone = no network */
        for (;;) { }
    }
    Xil_ExceptionEnableMask(XIL_EXCEPTION_IRQ);
    app_init();
    xil_printf("ready\r\n");

    uint64_t t_prev = now_ticks();
#if APP_PRINT_STATS_S
    uint32_t t_print = now_ms();
#endif
    for (;;) {
        zl_net_poll();
        spi_service();
        app_poll();
        uint64_t t = now_ticks();
        uint32_t us = (uint32_t)ticks_to_us(t - t_prev);
        if (us > g_stats.loop_max_us) g_stats.loop_max_us = us;
        t_prev = t;
#if APP_PRINT_STATS_S
        if (now_ms() - t_print >= APP_PRINT_STATS_S * 1000u) {
            t_print = now_ms();
            xil_printf("rx %d dgrams %d msgs, bad %d dup %d noslot %d, spi %d jobs\r\n", g_stats.rx_datagrams,
                       g_stats.rx_msgs, g_stats.rx_bad, g_stats.rx_dup, g_stats.rx_no_slot, g_stats.spi_jobs);
        }
#endif
    }
}
