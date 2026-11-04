/*
 * C-COMM/1 link + App bridge for the FPGA electronic instrument.
 *
 * Role split (see docs/handoff/communication/交付说明.md):
 *   FPGA   plays every sample of the instrument at 48 kHz (signed 24 bit).
 *   ESP32  moves bytes: UART1 <-> Wi-Fi WebSocket, BLE config, WAV wrapping.
 *          It never scans keys, never synthesises, never filters audio and
 *          never invents PCM: the only samples it stores are the ones the FPGA
 *          sent in AUDIO_DATA frames.
 */
#include <stdio.h>
#include <string.h>
#include <stdatomic.h>

#include "cc_link.h"
#include "cc_net.h"
#include "cc_proto.h"
#include "cc_record.h"
#include "cc_www_assets.h"
#include "sdkconfig.h"
#include "esp_heap_caps.h"
#include "esp_timer.h"
#include "esp_log.h"
#include "esp_system.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "nvs_flash.h"

#ifdef CC_HW_LOOPBACK
/* Defined in cc_hwtest.c, which only compiles into the esp32c3-loopback env. */
void cc_hwtest_loopback(void);
#endif

static const char *TAG = "cc_main";

/* Keep the failure hook allocation-free, including when called by Wi-Fi. */
static atomic_uint s_alloc_failures, s_alloc_size, s_alloc_caps;
static void alloc_failed(size_t size, uint32_t caps, const char *name)
{
    atomic_store(&s_alloc_size, (unsigned)size);
    atomic_store(&s_alloc_caps, caps);
    atomic_fetch_add(&s_alloc_failures, 1);
}

/* Every frame that arrives from the FPGA is mirrored to the App verbatim. */
static void on_frame_from_fpga(const uint8_t *raw, size_t len, void *ctx)
{
    (void)ctx;
    cc_net_broadcast(raw, len);
}

/* A response to one App request: the ESP restores the App's own SEQ and sends
 * it back only to the client that asked (U1 §3). */
static void on_frame_to_app(const uint8_t *raw, size_t len, cc_app_id_t app_id, void *ctx)
{
    (void)ctx;
    cc_net_send_to_app(app_id, raw, len);
}

void app_main(void)
{
    ESP_ERROR_CHECK(heap_caps_register_failed_alloc_callback(alloc_failed));
    esp_err_t err = nvs_flash_init();
    if (err == ESP_ERR_NVS_NO_FREE_PAGES || err == ESP_ERR_NVS_NEW_VERSION_FOUND) {
        ESP_ERROR_CHECK(nvs_flash_erase());
        ESP_ERROR_CHECK(nvs_flash_init());
    }

    printf("\n=== C-COMM/1 ESP32-C3 link/App bridge (%s) ===\n",CC_WWW_BUILD_VERSION);
    printf("network memory profile: TCP send=%u MSS=%u WiFi dynamic TX=%u\n",
           (unsigned)CONFIG_LWIP_TCP_SND_BUF_DEFAULT,(unsigned)CONFIG_LWIP_TCP_MSS,
           (unsigned)CONFIG_ESP_WIFI_DYNAMIC_TX_BUFFER_NUM);
    printf("ESP network revision: FIX16-20261031 (WiFi-priority radio lifecycle)\n");
    printf("ESP feature revision: HOLD01-20261101 (key hold parameter bridge, App r33)\n");
    printf("heap: %u bytes free, %u largest block\n",
           (unsigned)heap_caps_get_free_size(MALLOC_CAP_8BIT),
           (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_8BIT));

    /* Prove the frame codec against the frozen golden vectors before touching
     * any hardware: the same bytes the host reference and the App produce. */
    cc_selftest();

#ifdef CC_HW_LOOPBACK
    /* Bring-up only (env esp32c3-loopback): exercises UART1 for real, with a
     * GPIO5 -> GPIO4 jumper and no FPGA. It releases UART1 before returning. */
    cc_hwtest_loopback();
#endif

    cc_rec_init();
    cc_net_init();
    cc_link_set_sink(on_frame_from_fpga, NULL);
    cc_link_set_app_sink(on_frame_to_app, NULL);
    cc_link_init();
    cc_link_recording_consumers(cc_net_status()->ws_clients != 0);

    uint32_t last_log = 0;
    for (;;) {
        vTaskDelay(pdMS_TO_TICKS(100));
        cc_net_poll();
        cc_net_recording_update(); /* Also resume BLE when the FPGA link drops. */
        const cc_link_stats_t *ls = cc_link_stats();
        if (ls->uptime_ms - last_log >= 10000) {
            last_log = ls->uptime_ms;
            const cc_rec_stats_t *rs = cc_rec_stats();
            ESP_LOGI(TAG, "up %us link=%s rx=%u frames=%u crc_err=%u gaps=%u tx=%u "
                          "stalls=%u ws=%u ws_err=%u ws_over=%u rec_active=%u rec=%u samples drop=%u heap=%u "
                          "largest=%u min_heap=%u alloc_fail=%u last_alloc=%u caps=%x",
                     (unsigned)(ls->uptime_ms / 1000), cc_link_up() ? "up" : "down",
                     (unsigned)ls->rx_bytes, (unsigned)ls->rx_frames,
                     (unsigned)ls->rx_crc_errors, (unsigned)ls->seq_gaps,
                     (unsigned)ls->tx_frames, (unsigned)ls->tx_flow_stalls,
                     (unsigned)cc_net_status()->ws_clients,
                     (unsigned)cc_net_status()->ws_send_failures,
                     (unsigned)cc_net_status()->ws_queue_overflows,
                     (unsigned)cc_rec_active(), (unsigned)rs->samples,
                     (unsigned)rs->dropped,
                     (unsigned)heap_caps_get_free_size(MALLOC_CAP_8BIT),
                     (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_8BIT),
                     (unsigned)heap_caps_get_minimum_free_size(MALLOC_CAP_8BIT),
                     atomic_load(&s_alloc_failures), atomic_load(&s_alloc_size), atomic_load(&s_alloc_caps));
        }
    }
}
