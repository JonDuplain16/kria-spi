/* app.h -- hooks implemented in app_main.c */
#ifndef APP_H
#define APP_H
#include "zl_net.h"

extern const zl_cmd_t app_commands[];   /* your command table, terminated by { 0, NULL, NULL } */
void app_init(void);                    /* once, after network + SPI + GPIO are up */
void app_poll(void);                    /* every main-loop iteration (keep it short) */
int  app_on_message(zl_msg_t *msg);     /* any command no table handles */

#endif
