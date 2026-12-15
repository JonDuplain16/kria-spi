/*
 * app_main.c -- YOUR CODE GOES HERE.
 *
 * A packet arrives -> the transport reassembles it -> the handler registered for its
 * command number runs with the whole message (msg->data, msg->len).
 *
 * To add a command:
 *   1. write   static int my_cmd(zl_msg_t *msg) { ...; return ZL_OK; }
 *   2. add     { 0x1001, my_cmd, "my_cmd" },   to app_commands[] below
 *   3. host:   zl.request(0x1001, payload)     (host/zlink.py)
 *
 * Inside a handler you can:
 *   - reply with data:   return zl_reply(msg, ZL_OK, buf, len);   (any size, chunked for you)
 *   - just succeed:      return ZL_OK;      (an ACK is sent only if the host asked for one)
 *   - fail:              return ZL_E_ARG;   (the host gets the status if it asked; else it is
 *                                            counted in the unacked_errors statistic)
 *   - drive pins:        gpio_set(GPIO_PORT_HDR, 1u << 2);      (one bus write, ~tens of ns)
 *   - send to the SPI lanes (blocking, N equal parts):   spi_write(buf, len);
 *   - send without waiting: fill a spi_job_t, spi_submit(&job), finish in its callback,
 *     and return ZL_ASYNC (see cmd_spi_write in commands.c for the full pattern).
 *
 * Fast paths:
 *   - msg->data of a multi-chunk message is in a 4 KB aligned slot that is already flushed
 *     from the cache, so spi_submit() can use it directly with .tx_clean = true.
 *   - process data in place; use fast_memcpy() when you must copy.
 */
#include <string.h>
#include "app.h"
#include "app_config.h"
#include "spi_fanout.h"
#include "fast_gpio.h"
#include "fastmem.h"
#include "xil_printf.h"

/* ---------------------------------------------------------------- example commands */

/* 0x1000 ECHO: reply with the payload unchanged */
static int cmd_echo(zl_msg_t *msg)
{
    return zl_reply(msg, ZL_OK, msg->data, msg->len);
}

/* 0x1001 XOR_SPI: example of "process, then hand to the FPGA":
 * XOR every byte with payload[0] (in place), then clock the rest out on the SPI lanes.
 * Payload: [key][data...], data length a multiple of the lane count. */
static int cmd_xor_spi(zl_msg_t *msg)
{
    if (msg->len < 2) return ZL_E_ARG;
    uint8_t key = msg->data[0];
    uint8_t *d = msg->data + 1;
    uint32_t n = msg->len - 1;
    for (uint32_t i = 0; i < n; i++) d[i] ^= key;
    return spi_write(d, n);          /* blocking; handles alignment for you */
}

/* 0x1002 PULSE: pulse header GPIO bit 2 (J21 pin 7) high for ~N microseconds */
static int cmd_pulse(zl_msg_t *msg)
{
    uint32_t us = 1;
    if (msg->len >= 4) memcpy(&us, msg->data, 4);
    if (us > 10000000u) return ZL_E_ARG;
    gpio_dir_output(GPIO_PORT_HDR, 1u << 2);
    uint64_t t_end = now_ticks() + us_to_ticks(us);
    gpio_set(GPIO_PORT_HDR, 1u << 2);
    while (now_ticks() < t_end) { }
    gpio_clear(GPIO_PORT_HDR, 1u << 2);
    return ZL_OK;
}

const zl_cmd_t app_commands[] = {
    { 0x1000, cmd_echo,    "echo" },
    { 0x1001, cmd_xor_spi, "xor_spi" },
    { 0x1002, cmd_pulse,   "pulse" },
    /* add yours here */
    { 0, NULL, NULL }
};

/* ---------------------------------------------------------------- hooks */

void app_init(void)
{
    /* e.g. gpio_dir_output(GPIO_PORT_PMOD1, 0xFF); spi_set_cfg(...) for a special device */
    gpio_write(GPIO_PORT_BOARD_OUT, BOARD_LEDS, BOARD_LED0);     /* user LED 0 = firmware running */
}

void app_poll(void)
{
    /* heartbeat on user LED 0 at 1 Hz; replace with your own background work */
    static uint32_t last;
    uint32_t ms = now_ms();
    if (ms - last >= 500) { last = ms; gpio_toggle(GPIO_PORT_BOARD_OUT, BOARD_LED0); }
}

int app_on_message(zl_msg_t *msg)
{
    /* commands nobody registered end up here */
    (void)msg;
    return ZL_E_UNKNOWN;
}
