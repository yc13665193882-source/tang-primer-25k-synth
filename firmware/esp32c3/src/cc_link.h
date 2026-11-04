#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "cc_proto.h"

/* UART1 <-> WebSocket bridge, flow control, sequencing and link accounting.
 *
 * U1 §3 rules implemented here:
 *  - the ESP32 is the ONLY allocator of the ESP -> FPGA UART TX SEQ space. Its
 *    own HELLO and every proxied App request draw from one counter.
 *  - a proxied request keeps a mapping (App session id, App SEQ) <-> UART SEQ,
 *    so an FPGA ACK or semantic response is routed back to the originating App
 *    request with the App's own SEQ restored. The FPGA's send SEQ is never
 *    passed off as the App's request SEQ.
 *  - a retry of an already allocated request reuses the same UART SEQ, payload
 *    and CRC and is never re-executed.
 *  - at most one control/query transaction is outstanding; further App requests
 *    queue in a bounded pending list.
 *  - ACK retry timing starts when the frame has actually finished transmitting,
 *    and time paused by CTS backpressure does not count.
 *  - the link is reported up only after a HELLO_ACK matching our own HELLO.
 */

typedef struct {
    uint32_t rx_bytes;
    uint32_t rx_frames;
    uint32_t rx_crc_errors;
    uint32_t rx_bad_header;
    uint32_t rx_resync_bytes;
    uint32_t rx_overflows;
    uint32_t rx_incomplete_timeouts;
    uint32_t tx_bytes;
    uint32_t tx_frames;
    uint32_t tx_dropped_queued; /* frames refused because the queue was full */
    uint32_t tx_flow_stalls;    /* times CTS held us off */
    uint32_t seq_gaps;
    uint32_t seq_duplicates;
    uint32_t seq_stale;
    uint32_t seq_dropped;
    uint32_t link_ups;
    uint32_t uptime_ms;
    /* proxy / transaction counters (U1 §3) */
    uint32_t app_frames_in;      /* frames offered by App clients */
    uint32_t app_local_answers;  /* answered from ESP state, never sent on */
    uint32_t app_replays;        /* duplicate requests answered from cache */
    uint32_t app_bad_payload;    /* same SEQ, different payload */
    uint32_t app_stale;          /* outside the forward window, not cached */
    uint32_t app_unsupported;    /* frame type the ESP will never proxy */
    uint32_t app_busy;           /* no free transaction slot */
    uint32_t app_link_down;      /* control frame while the link is down */
    uint32_t tx_retries;         /* UART retransmissions of the same SEQ */
    uint32_t tx_ack_timeouts;    /* transactions that ran out of retries */
    uint32_t tx_ack_ok;          /* transactions confirmed by the peer */
} cc_link_stats_t;

/* App session id used to route a response back; 0 = no client. */
typedef uint8_t cc_app_id_t;

/* Frames that arrived from the FPGA and belong to every App client (audio,
 * status, statistics). Exactly one message per frame, byte-for-byte. */
typedef void (*cc_link_sink_t)(const uint8_t *raw, size_t len, void *ctx);
/* Frames that answer one App request; the App's own SEQ is restored. */
typedef void (*cc_link_app_sink_t)(const uint8_t *raw, size_t len, cc_app_id_t app_id,
                                   void *ctx);

void cc_link_init(void);
void cc_link_set_sink(cc_link_sink_t sink, void *ctx);
void cc_link_set_app_sink(cc_link_app_sink_t sink, void *ctx);

typedef struct {
    uint16_t last_seq; /* last accepted App SEQ in the current session (U1 §3) */
    bool have;         /* session open and at least one frame accepted */
    /* App session generation. Assigned by cc_link_app_session_open() and
     * carried into every receive-cache entry, so two App clients - and the
     * same client after a reconnect - can never replay each other's
     * transactions (U1 §1 "clears that link's dedup state" / U1 §3). */
    uint16_t gen;
} cc_app_session_t;

/* Feed one WS/BLE frame from an App client. `session` holds that client's
 * forward window across calls; call cc_link_app_session_open() when a client
 * connects. Every interesting outcome reaches the App as a frame emitted
 * through the app sink (ACK, NACK or a query response). */
void cc_link_on_app_frame(cc_app_id_t app_id, cc_app_session_t *session,
                          const uint8_t *raw, size_t len);

/* Reset one client's App SEQ window. Zero-initialize session before first use.
 * Reopening detaches old in-flight results even when the app_id is reused. */
void cc_link_app_session_open(cc_app_session_t *session);

/* Network reports live Wi-Fi consumers after releasing its own mutex. Once
 * the last client is gone, stop orphaned FPGA capture through the normal queue. */
void cc_link_recording_consumers(bool available);

/* Encode a locally generated response for an App request. Returns frame bytes
 * written to `out` (0 when the request needs no response). */
size_t cc_link_build_response(const cc_frame_t *req, uint8_t status, const uint8_t *value,
                              size_t value_len, bool *ok_out, uint8_t *out, size_t out_max);

const cc_link_stats_t *cc_link_stats(void);

/* True only after a HELLO_ACK matched our HELLO. */
bool cc_link_up(void);
uint32_t cc_link_baud(void);
const char *cc_link_pin_note(void);

/* Called from the UART RX task; drives the handshake, retries and CTS. */
void cc_link_poll(void);
