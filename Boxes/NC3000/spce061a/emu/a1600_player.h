/* a1600_player.h - A1600 (.a16) player module for the CubeMX/Keil project.
 *
 * The module is deliberately self-contained so it can be dropped into any
 * STM32 project that has an I2S (or SPI-in-I2S-mode) TX DMA and one UART:
 *
 *   #include "a1600_player.h"
 *   ... MX_I2S2_Init(); MX_USART1_UART_Init(); MX_USART2_UART_Init(); ...
 *   a1600_player_init();          // loads the built-in clip and starts DMA
 *   while (1) a1600_player_service();
 *
 * The I2S handle is configured for 8 kHz / 16 bit / Philips / master TX; the
 * module drives it with a two-frame ping-pong buffer, so the DMA must be
 * circular (or, with DMA_NORMAL, the module restarts it after each transfer).
 */
#ifndef A1600_PLAYER_H
#define A1600_PLAYER_H

#include <stdint.h>

/* Bring the player up: initialise the decoder, load the built-in clip and start
 * the I2S DMA.  Returns 0 on success, negative if the clip was rejected. */
int  a1600_player_init(void);

/* Call from the main loop as often as possible.  Handles the debug console
 * (USART1, polled RX) and the stream input (USART2, interrupt driven). */
void a1600_player_service(void);

/* Optional: play a clip held in flash/RAM (same format as the built-in one). */
int  a1600_player_play_buffer(const uint8_t *data, uint32_t size);

/* Stop playback. */
void a1600_player_stop(void);

/* Peripheral handles this module drives.  CubeMX generates them in main.c when
 * I2S2 (8 kHz / 16 bit / master TX) and USART1 + USART2 are enabled. */
extern struct __I2S_HandleTypeDef  hi2s2;
extern struct __UART_HandleTypeDef huart1;   /* debug console  */
extern struct __UART_HandleTypeDef huart2;   /* stream input   */

#endif /* A1600_PLAYER_H */
