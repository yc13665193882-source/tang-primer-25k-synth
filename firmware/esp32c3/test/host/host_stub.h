/* Host stub-test harness control surface for cc_link.c.
 *
 * This is NOT device code. It is a Windows-host test rig: cc_link.c is compiled
 * and linked unmodified against fake FreeRTOS/UART/GPIO/timer headers, and this
 * API lets a plain C test program drive that firmware deterministically:
 *
 *   - time is virtual (one tick = 1 ms) and only advances when the test asks,
 *   - the two firmware tasks run as Win32 fibers under that clock,
 *   - the virtual UART can complete or time out the "TX FIFO drained" wait,
 *   - every byte the firmware writes is kept as the wire log the FPGA would
 *     see, and the test can inject bytes back as if the FPGA had sent them,
 *   - CTS (FPGA -> us) and RTS (us -> FPGA) are two independent line levels.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* ------------------------------------------------------------------ setup */

/* Reset clock, tasks, UART, GPIO, wire log and counters to a clean state.
 * cc_link_init() must be called again afterwards. */
void stub_reset(void);

/* Virtual milliseconds since the last stub_reset(). */
uint32_t stub_now_ms(void);

/* Wall-clock milliseconds, only used by the harness's hang guard. */
uint64_t stub_real_ms(void);

/* Advance the virtual clock in `step_ms` steps and let the firmware tasks run
 * at every step. Nothing sleeps for real: the whole run is deterministic. */
void stub_advance(uint32_t ms, uint32_t step_ms);

/* Number of tasks the firmware created (expected: 2 - RX and TX). */
int stub_task_count(void);

/* ------------------------------------------------------------------- UART */

/* Bytes offered to the firmware as if they had arrived on UART1 RX. */
void stub_uart_inject(const uint8_t *data, size_t len);

/* When false, uart_write_bytes() reports an error (-1) and puts nothing on the
 * wire. Default: true. */
void stub_uart_set_write_ok(bool ok);

/* Make the next `times` calls to uart_wait_tx_done() stall `stall_ms` of virtual
 * time and then return either ESP_OK (time_out = false) or ESP_ERR_TIMEOUT
 * (time_out = true). `times` < 0 means "every call from now on". The harness
 * uses this to prove that a timed-out TX wait must not be counted as sent.
 * Default: 0 ms, ESP_OK, forever. */
void stub_uart_set_tx_wait(int stall_ms, bool time_out, int times);

/* Clear that fault injection back to "always OK, no stall". */
void stub_uart_clear_tx_wait(void);

uint32_t stub_uart_read_calls(void);
uint32_t stub_uart_write_calls(void);
uint32_t stub_uart_tx_wait_calls(void);

/* --------------------------------------------------- the wire (TX to FPGA) */

void stub_wire_reset(void);

/* Total bytes the firmware has written onto the wire. */
size_t stub_wire_bytes(void);

/* Raw wire bytes (for byte-exact comparisons). */
const uint8_t *stub_wire_raw(size_t *len);

/* Pop the next complete, CRC-valid C-COMM/1 frame the FPGA would have received
 * from the wire log. Returns false when no further complete frame is available
 * (a half-written frame at the tail is left for the next call). */
bool stub_wire_pop(uint8_t *type, uint16_t *seq, uint8_t *payload, uint16_t *len);

/* Valid frames popped so far. */
uint32_t stub_wire_frames(void);

/* Bytes on the wire that never formed a valid frame (must stay 0). */
uint32_t stub_wire_garbage_bytes(void);

/* --------------------------------------------------------------- GPIO pins */

/* Force the level the firmware will read on a pin (simulates the far end on an
 * input, or the peripheral driving one of our outputs). */
void stub_gpio_force_level(int pin, int level);

/* Level the firmware currently reads / last drove. */
int stub_gpio_level(int pin);

/* What the firmware configured the pin as (GPIO_MODE_INPUT/OUTPUT), -1 = never
 * configured. */
int stub_gpio_mode(int pin);

/* -------------------------------------------------------------- host clock */

uint32_t stub_real_ms32(void);

/* Fatal harness error: prints and exits non-zero (never a silent pass). */
void stub_fatal(const char *fmt, ...);

/* Last N bytes of captured firmware log (for grepping a decision out of it). */
const char *stub_log_text(void);
void stub_log_clear(void);
