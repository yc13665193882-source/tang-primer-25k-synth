/* Wi-Fi / HTTP / WebSocket / BLE front end for the App.
 *
 * The WebSocket carries exactly the same bytes as the FPGA UART link, one
 * message per frame in both directions. Everything the ESP32 itself knows
 * (IP, RSSI, ESP counters, the WAV window, the App assets) is served over
 * HTTP /api/... so that no ESP-originated frame ever mixes into the FPGA SEQ
 * space.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "cc_link.h" /* cc_app_id_t: the App session a response belongs to */

typedef struct {
    bool ap_active;
    bool sta_connected;
    char sta_ssid[33];
    char sta_ip[16];
    char ap_ip[16];
    int8_t rssi;
    uint8_t ws_clients;
    uint32_t ws_rx_bytes;
    uint32_t ws_tx_bytes;
    uint32_t ws_msgs_in;
    uint32_t ws_msgs_out;
    uint32_t ws_send_failures;
    uint32_t ws_queue_overflows;
    bool ble_active;
    char ble_name[32];
    uint8_t ble_conns;
} cc_net_status_t;

void cc_net_init(void);
const cc_net_status_t *cc_net_status(void);
/* Reconcile confirmed FPGA capture/link state with Wi-Fi consumers. GAP
 * changes are queued to the NimBLE host; this call never waits for the radio. */
void cc_net_recording_update(void);
/* Run from the main task only; never the UART producer or NimBLE callback. */
void cc_net_poll(void);
bool cc_net_recording_ready(void);

/* Send one frame's worth of bytes to every connected App. */
void cc_net_broadcast(const uint8_t *data, size_t len);

/* Send one frame's worth of bytes to ONE App session (U1 §3 response routing).
 * `app_id` is the WebSocket client id (fd) carried through the proxy layer. */
void cc_net_send_to_app(cc_app_id_t app_id, const uint8_t *data, size_t len);
