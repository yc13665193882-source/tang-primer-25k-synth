/* Real-hardware UART1 loopback self-test for the ESP32-C3 board - OPT-IN.
 *
 * Enable with the `esp32c3-loopback` PlatformIO environment
 * (`-DCC_HW_LOOPBACK=1`). It needs a physical jumper between the two pins the
 * FPGA link will use:
 *
 *     GPIO5 (UART1 TX)  ----  GPIO4 (UART1 RX)
 *
 * What it proves, on real silicon, with no FPGA and no simulator in the path:
 *   - UART1 really runs at the configured baud on these exact GPIOs;
 *   - the transmit path and the receive path both carry whole frames intact;
 *   - what the wire actually sustains, measured, not assumed.
 *
 * Hardware flow control is deliberately NOT enabled here: with nothing driving
 * CTS the peripheral would be told "you may not send", so the test would stall
 * and prove nothing about the wire.
 *
 * The driver is uninstalled again at the end so the normal C-COMM start-up can
 * claim UART1 afterwards.
 */

#include "sdkconfig.h"

#ifdef CC_HW_LOOPBACK

#include <stdbool.h>
#include <stdio.h>
#include <string.h>

#include "driver/uart.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

#include "cc_proto.h"

#define HW_UART        UART_NUM_1
#define HW_TX_GPIO     5
#define HW_RX_GPIO     4
#define HW_BAUD        921600
#define HW_FRAMES      200                  /* correctness phase */
#define HW_BURST_MS    2000                 /* throughput phase */
#define HW_RX_BUF      8192
#define HW_TX_BUF      8192
#define HW_FRAME_BYTES (CC_HEADER_LEN + 500 + CC_CRC_LEN)   /* 510 B, audio-sized */

/* No ESP_LOG here on purpose: this test prints machine-readable lines that the
 * host greps for, so it uses printf and keeps no TAG variable (-Wunused). */

static volatile bool s_counting = false;
static volatile uint32_t s_rx_bytes = 0;

/* Drain the port for as long as the throughput phase lasts. Without this the RX
 * FIFO would overflow and the measured rate would be the FIFO's, not the wire's. */
static void hw_rx_counter(void *arg)
{
    (void)arg;
    static uint8_t buf[1024];
    while (1) {
        int n = uart_read_bytes(HW_UART, buf, sizeof(buf), pdMS_TO_TICKS(50));
        if (n > 0 && s_counting) {
            s_rx_bytes += (uint32_t)n;
        }
    }
}

/* Read exactly `want` bytes, or give up after `timeout_ms`. */
static int read_exact(uint8_t *dst, int want, int timeout_ms)
{
    int got = 0;
    int64_t deadline = esp_timer_get_time() + (int64_t)timeout_ms * 1000;
    while (got < want) {
        int64_t left_us = deadline - esp_timer_get_time();
        if (left_us <= 0) {
            break;
        }
        int n = uart_read_bytes(HW_UART, dst + got, want - got,
                                pdMS_TO_TICKS(left_us / 1000 + 1));
        if (n > 0) {
            got += n;
        }
    }
    return got;
}

void cc_hwtest_loopback(void)
{
    const uart_config_t cfg = {
        .baud_rate = HW_BAUD,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };

    esp_err_t err = uart_driver_install(HW_UART, HW_RX_BUF, HW_TX_BUF, 0, NULL, 0);
    if (err != ESP_OK) {
        printf("CC_HW_LOOPBACK: FAIL (uart_driver_install: %s)\n", esp_err_to_name(err));
        return;
    }
    ESP_ERROR_CHECK(uart_param_config(HW_UART, &cfg));
    ESP_ERROR_CHECK(uart_set_pin(HW_UART, HW_TX_GPIO, HW_RX_GPIO,
                                 UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE));
    uart_flush_input(HW_UART);

    printf("CC_HW_LOOPBACK: UART1 @ %d 8N1, TX=GPIO%d -> RX=GPIO%d (jumper required)\n",
           HW_BAUD, HW_TX_GPIO, HW_RX_GPIO);

    /* ---- phase A: whole frames must come back byte-identical ---- */
    static uint8_t tx[HW_FRAME_BYTES];
    static uint8_t rx[HW_FRAME_BYTES];
    int sent = 0, ok = 0, first_bad = -1, first_bad_got = 0;

    for (int i = 0; i < HW_FRAMES; i++) {
        uint8_t payload[500];
        for (size_t k = 0; k < sizeof(payload); k++) {
            payload[k] = (uint8_t)(k + i);
        }
        size_t len = cc_build(tx, CC_T_PING, (uint16_t)(i + 1), payload, sizeof(payload), false);
        if (len == 0 || len > sizeof(tx)) {
            printf("CC_HW_LOOPBACK: FAIL (cc_build produced %u B for frame %d)\n",
                   (unsigned)len, i);
            goto cleanup;
        }
        uart_write_bytes(HW_UART, tx, len);
        uart_wait_tx_done(HW_UART, pdMS_TO_TICKS(1000));
        sent++;

        int got = read_exact(rx, len, 300);
        if (got == len && memcmp(rx, tx, (size_t)len) == 0) {
            ok++;
        } else if (first_bad < 0) {
            first_bad = i;
            first_bad_got = got;
        }
    }

    if (ok != sent) {
        printf("CC_HW_LOOPBACK: FAIL (%d/%d frames identical; first mismatch frame %d, "
               "expected %d B got %d B)\n",
               ok, sent, first_bad, HW_FRAME_BYTES, first_bad_got);
        printf("  check the jumper GPIO%d(TX) -> GPIO%d(RX)\n", HW_TX_GPIO, HW_RX_GPIO);
        goto cleanup;
    }

    /* ---- phase B: what the wire sustains, measured ---- */
    s_rx_bytes = 0;
    s_counting = true;
    TaskHandle_t counter = NULL;
    xTaskCreate(hw_rx_counter, "hw_rx", 3072, NULL, 6, &counter);

    int64_t t0 = esp_timer_get_time();
    int64_t t_end = t0 + (int64_t)HW_BURST_MS * 1000;
    uint32_t tx_bytes = 0;
    int bursts = 0;
    while (esp_timer_get_time() < t_end) {
        uart_write_bytes(HW_UART, tx, HW_FRAME_BYTES);
        tx_bytes += HW_FRAME_BYTES;
        bursts++;
        /* do not wait for TX here: this phase measures sustained rate */
    }
    uart_wait_tx_done(HW_UART, pdMS_TO_TICKS(2000));
    vTaskDelay(pdMS_TO_TICKS(100));          /* let the reader catch the tail */
    s_counting = false;
    double seconds = (double)(esp_timer_get_time() - t0) / 1e6;

    uint32_t rx_bytes = s_rx_bytes;
    if (counter) {
        vTaskDelete(counter);
    }

    double wire_bps = (double)rx_bytes / seconds;
    double payload_bps = wire_bps * 500.0 / (double)HW_FRAME_BYTES;

    if (rx_bytes == 0) {
        printf("CC_HW_LOOPBACK: FAIL (frames were identical in phase A but the "
               "sustained phase received 0 B - jumper or buffer problem)\n");
        goto cleanup;
    }

    printf("CC_HW_LOOPBACK: PASS (%d/%d frames byte-identical; sustained %.0f B/s wire, "
           "%.0f B/s payload over %.2fs, sent %u B in %d bursts)\n",
           ok, sent, wire_bps, payload_bps, seconds, (unsigned)tx_bytes, bursts);

cleanup:
    uart_wait_tx_done(HW_UART, pdMS_TO_TICKS(1000));
    uart_driver_delete(HW_UART);   /* let C-COMM claim UART1 afterwards */
}

#endif /* CC_HW_LOOPBACK */
