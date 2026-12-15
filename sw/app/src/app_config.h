/*
 * app_config.h -- everything you are likely to change, in one place.
 */
#ifndef APP_CONFIG_H
#define APP_CONFIG_H

/* ---------------------------------------------------------------- network */
/* Board address. Set APP_USE_DHCP 1 to ask a DHCP server first (falls back to the static
 * address after APP_DHCP_TIMEOUT_MS). */
#define APP_IP_ADDR          "192.168.50.10"
#define APP_IP_NETMASK       "255.255.255.0"
#define APP_IP_GATEWAY       "192.168.50.1"
#define APP_USE_DHCP         0
#define APP_DHCP_TIMEOUT_MS  5000

/* Locally administered MAC. Change the last bytes if several boards share a network. */
#define APP_MAC_ADDR         { 0x02, 0x4B, 0x52, 0x32, 0x36, 0x01 }

/* UDP port the board listens on */
#define APP_UDP_PORT         5001

/* Optional source filter: only accept packets from this host / port.
 * "0.0.0.0" and 0 accept anyone. Replies always go back to the sender. */
#define APP_ALLOW_SRC_IP     "0.0.0.0"
#define APP_ALLOW_SRC_PORT   0

/* ---------------------------------------------------------------- messages */
/* Reassembly slots: each holds one message of up to APP_SLOT_SIZE bytes while it is being
 * received / processed / clocked out. With 4 slots, a new message can arrive while up to
 * three others are still queued for the SPI DMA. 4 x 16 MB of the 4 GB DDR (low 2 GB). */
#define APP_NUM_SLOTS        4
#define APP_SLOT_SIZE        (16u * 1024u * 1024u)
/* smallest chunk the host may use (sizes the per-slot duplicate-detection bitmap) */
#define APP_MIN_CHUNK        256u
/* an incomplete message is dropped after this long without a new chunk */
#define APP_REASM_TIMEOUT_MS 2000
/* UDP payload bytes per reply datagram (fits a 1500-byte MTU with the 28-byte header) */
#define APP_REPLY_CHUNK      1408u

/* ---------------------------------------------------------------- SPI */
/* default SPI settings applied at boot to every lane (the IP parameters are the reset values;
 * these override them, so you can change them without rebuilding the FPGA) */
#define APP_SPI_SCLK_DIV     2      /* 100 MHz / (2*2) = 25 MHz */
#define APP_SPI_MODE         0      /* CPOL<<1 | CPHA */
#define APP_SPI_LSB_FIRST    0
#define APP_SPI_FRAME_BYTES  0      /* 0: CS spans each lane's whole chunk */
/* 1: lockstep. All lanes of a transfer run cycle-identical SCLK/CS (one shared clock wire
 * can serve every slave). 0: every lane starts as soon as its own data is there. Runtime:
 * spi_set_sync() / ZL_CMD_SPI_SYNC. */
#define APP_SPI_LOCKSTEP     1

/* ---------------------------------------------------------------- misc */
#define APP_FW_VERSION       0x00010000u   /* 1.0.0 */
#define APP_PRINT_STATS_S    0             /* print counters on the UART every N s (0 = off) */

#endif
