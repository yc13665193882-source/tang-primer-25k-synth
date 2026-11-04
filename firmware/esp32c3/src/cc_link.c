#include "cc_link.h"
#include "cc_ble_frames.h"

#include <string.h>

#include "cc_param.h"
#include "cc_record.h"
#include "driver/gpio.h"
#include "driver/uart.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

static const char *TAG = "cc_link";

#define CC_UART ((uart_port_t)CCOMM_UART_NUM)
/* TX admits one <=522-byte frame and waits for wire completion before the
 * next; queued transactions retain their payloads in s_txn, not in this ring.
 * 2 KiB covers the frame plus ring overhead without starving Wi-Fi of 22 KiB. */
#define CC_TX_BUF_BYTES 2048
#define CC_RX_BUF_BYTES 4096
#define CC_UART_RX_THRESH 100

/* U1 §1: HELLO timeout 50 ms, up to 3 transmissions of the same SEQ; after a
 * failure the link stays DOWN and a new HELLO is attempted about once a second.
 * The optimistic-open fallback that used to mark the link up after 1.5 s is
 * gone: a link with no FPGA must never be reported connected. */
#define CC_HELLO_RETRY_MS 50u
#define CC_HELLO_MAX_TRIES 3u
#define CC_HELLO_REINIT_MS 1000u
/* U1 §3: same 50 ms window as the HELLO, but a proxied App request gets 3
 * retransmissions - 1 initial transmission + 3 retransmissions = 4 frames on
 * the wire before the transaction is reported PENDING. */
#define CC_TX_ACK_RETRY_MS 50u
#define CC_TX_MAX_TRIES 4u
/* How long to wait for the TX FIFO to drain before admitting the frame was not
 * transmitted. A timeout must never start the ACK timer (U1 §3). */
#define CC_TX_DONE_WAIT_MS 500u

#define CC_TXN_SLOTS 8u /* >= 1 in flight + bounded queue */
#define CC_TXQ_CAP 8u

/* Queue entry kinds. The kind is explicit on purpose: slot 0 is a perfectly
 * legal transaction slot, so "txn == 0" must never mean "this is the HELLO". */
typedef enum { CC_TXQ_HELLO = 0, CC_TXQ_TXN } cc_txq_kind_t;

typedef enum { CC_TXN_FREE = 0, CC_TXN_QUEUED, CC_TXN_INFLIGHT, CC_TXN_DONE } cc_txn_state_t;

typedef struct {
    bool used;
    cc_txn_state_t state;
    cc_app_id_t app_id;
    uint16_t app_seq;
    /* App session generation this transaction belongs to: the receive cache and
     * the routing both key on it, so two Apps - and a reconnect - never share
     * an entry (U1 §3). */
    uint16_t owner;
    uint8_t req_type;
    uint16_t hash;
    uint16_t uart_seq;      /* UART SEQ allocated by the ESP (U1 §3) */
    uint16_t req_len;
    uint8_t req[CC_MAX_PAYLOAD];
    bool res_valid;
    uint8_t res_type;       /* response type that carried the original result */
    uint16_t res_len;       /* original result, replayed on retry */
    uint8_t res[CC_RX_RESULT_MAX];
    uint8_t status;
    uint8_t tries;          /* transmissions that really finished on the wire */
    uint8_t wire_fails;     /* attempts whose uart_wait_tx_done timed out */
    uint32_t sent_eff_ms;   /* TX-completion instant on the CTS-pause-free clock */
    uint32_t attempt_eff_ms;/* last attempt instant on the CTS-pause-free clock */
    bool awaiting;          /* ACK timer running from a completed transmission */
    bool tx_busy;           /* a byte stream is with the UART right now */
    bool retry_requested;
    bool hello_acked;
    uint16_t hello_ack_seq;
    uint16_t hello_dev_seq;
} cc_txn_t;

typedef struct {
    bool used;
    bool is_retry;
    cc_txq_kind_t kind;
    uint8_t txn;            /* only meaningful for CC_TXQ_TXN */
} cc_txq_item_t;

typedef struct {
    uint16_t seq;
    uint16_t len;
    uint8_t type;
    bool ack;
    uint8_t payload[CC_MAX_PAYLOAD];
} cc_tx_out_t;

/* HS_IDLE first, then one HELLO in flight (s_tx_out), then HS_DONE or failed. */
typedef enum { HS_IDLE = 0, HS_INFLIGHT, HS_DONE } cc_hs_state_t;

static cc_parser_t s_parser;    /* FPGA -> ESP */
static cc_parser_t s_parser_app; /* App  -> ESP proxy input */
static cc_rx_dedup_t s_dedup;    /* receive-side transaction cache (U1 §3) */
static cc_link_stats_t s_stats;
static cc_link_sink_t s_sink;
static void *s_sink_ctx;
static cc_link_app_sink_t s_app_sink;
static void *s_app_sink_ctx;
static SemaphoreHandle_t s_lock;
static volatile bool s_link_up;
static cc_txn_t s_txn[CC_TXN_SLOTS];
static cc_txq_item_t s_txq[CC_TXQ_CAP];
static uint8_t s_txq_head;
static uint8_t s_txq_count;
static uint16_t s_uart_seq;      /* the ONE ESP -> FPGA TX SEQ counter (U1 §3) */
static bool s_tx_active;         /* one byte stream at a time (never under lock) */
static uint16_t s_app_gen;       /* App session generation allocator (U1 §3) */
/* TX-side flow clock: CTS HIGH pauses us, and the paused interval must not be
 * charged to any ACK / HELLO timer (U1 §3). Deliberately separate from the RX
 * side, which follows our own RTS output. */
static uint32_t s_tx_paused_ms;
static TickType_t s_tx_pause_at;
static bool s_tx_pause_active;
static cc_hs_state_t s_hs;
static cc_tx_out_t s_tx_out;     /* handshake HELLO */
static uint8_t s_hs_tries;       /* HELLO transmissions that really finished */
static uint32_t s_hs_eff_ms;     /* when the in-flight HELLO finished transmitting */
static TickType_t s_hs_reinit_tick;
static bool s_hs_busy;           /* HELLO bytes are with the UART right now */
/* U1 §1: the two independent facts that must BOTH hold before the link is up.
 * (a) the ACK payload's acked_seq matched this HELLO's UART SEQ with status OK,
 * (b) a legal HELLO_ACK carrying the >= 6 byte device info arrived. The order is
 * free, and each new HELLO clears both so a previous round cannot lift it. */
static bool s_hs_acked;
static bool s_hs_dev_seen;
static uint8_t s_hs_dev[6];
static TickType_t s_boot_tick;
/* FPGA -> ESP sequence policy (U1 §3 half window). */
static uint16_t s_last_fpga_seq;
static bool s_record_consumers_known,s_record_consumers;
static uint32_t s_orphan_stop_at;
static bool s_have_fpga_seq;
static void cc_link_deliver_fpga_frame(const cc_frame_t *f);

static uint32_t now_ms(void)
{
    return (uint32_t)((xTaskGetTickCount() - s_boot_tick) * portTICK_PERIOD_MS);
}

static bool elapsed(TickType_t start, uint32_t ms)
{
    return (uint32_t)((xTaskGetTickCount() - start) * portTICK_PERIOD_MS) >= ms;
}

/* CTS (FPGA comm_rx_ready_n_o) is an INPUT: LOW = we may send, HIGH = pause
 * (U1 §1/§7). It drives the TX side only. */
static bool cts_paused(void) { return gpio_get_level((gpio_num_t)CCOMM_PIN_CTS) != 0; }

/* RTS (ESP comm_tx_ready_n_i) is OUR OUTPUT towards the FPGA: relative to this
 * device it is the local receive-side backpressure. The incomplete-frame timer
 * follows this line, never the CTS input (U1 §2/§1). */
static bool rts_backpressure(void) { return gpio_get_level((gpio_num_t)CCOMM_PIN_RTS) != 0; }

/* CTS-pause-free millisecond clock for everything that times a transmission.
 * Sampling here (the RX poll and the TX loop both do) makes the accumulator
 * exact to the task period even across a multi-second CTS pause. */
static uint32_t tx_eff_now_ms(void)
{
    TickType_t now = xTaskGetTickCount();
    if (cts_paused()) {
        if (!s_tx_pause_active) {
            s_tx_pause_active = true;
            s_tx_pause_at = now;
        }
    } else if (s_tx_pause_active) {
        s_tx_pause_active = false;
        s_tx_paused_ms += (uint32_t)((now - s_tx_pause_at) * portTICK_PERIOD_MS);
    }
    return now_ms() - s_tx_paused_ms;
}

static bool tx_eff_elapsed(uint32_t start_eff_ms, uint32_t ms)
{
    uint32_t now = tx_eff_now_ms();
    return now >= start_eff_ms && (now - start_eff_ms) >= ms;
}

static void lock(void)
{
    if (s_lock) {
        xSemaphoreTakeRecursive(s_lock, portMAX_DELAY);
    }
}

static void unlock(void)
{
    if (s_lock) {
        xSemaphoreGiveRecursive(s_lock);
    }
}

static void emit_app(const uint8_t *raw, size_t len, cc_app_id_t app_id, const char *what)
{
    if (!s_app_sink || app_id==0) {
        return;
    }
    s_app_sink(raw, len, app_id, s_app_sink_ctx);
    if (what) {
        ESP_LOGD(TAG, "%s -> App %u (%u bytes)", what, (unsigned)app_id, (unsigned)len);
    }
}

static void txn_clear(cc_txn_t *t) { memset(t, 0, sizeof(*t)); }

static int txn_find_inflight(void)
{
    for (int i = 0; i < (int)CC_TXN_SLOTS; i++) {
        if (s_txn[i].used && s_txn[i].state == CC_TXN_INFLIGHT) {
            return i;
        }
    }
    return -1;
}

static int txn_find_by_uart_seq(uint16_t uart_seq)
{
    for (int i = 0; i < (int)CC_TXN_SLOTS; i++) {
        if (s_txn[i].used && s_txn[i].uart_seq == uart_seq) {
            return i;
        }
    }
    return -1;
}

/* Oldest DONE slot, so a live request is never evicted for a finished one. */
static int txn_oldest_done(void)
{
    int best = -1;
    for (int i = 0; i < (int)CC_TXN_SLOTS; i++) {
        if (!s_txn[i].used || s_txn[i].state != CC_TXN_DONE || s_txn[i].tx_busy) {
            continue;
        }
        if (best < 0 || s_txn[i].sent_eff_ms < s_txn[best].sent_eff_ms) {
            best = i;
        }
    }
    return best;
}

static int txn_free_slot(void)
{
    for (int i = 0; i < (int)CC_TXN_SLOTS; i++) {
        if (!s_txn[i].used) {
            return i;
        }
    }
    int done = txn_oldest_done();
    if (done >= 0) {
        txn_clear(&s_txn[done]);
        return done;
    }
    return -1;
}

/* The queued item carries an explicit kind, so transaction slot 0 is a normal
 * slot and can never be mistaken for the HELLO sentinel. */
static void txq_push_kind(cc_txq_kind_t kind, uint8_t txn, bool is_retry)
{
    if (s_txq_count >= CC_TXQ_CAP) {
        s_stats.tx_dropped_queued++;
        return;
    }
    uint8_t i = (uint8_t)((s_txq_head + s_txq_count) % CC_TXQ_CAP);
    s_txq[i].used = true;
    s_txq[i].kind = kind;
    s_txq[i].txn = txn;
    s_txq[i].is_retry = is_retry;
    s_txq_count++;
}

static void txq_push_hello(bool is_retry) { txq_push_kind(CC_TXQ_HELLO, 0, is_retry); }
static void txq_push_txn(uint8_t slot, bool is_retry)
{
    txq_push_kind(CC_TXQ_TXN, slot, is_retry);
}

static bool txq_pop(cc_txq_item_t *out)
{
    if (!s_txq_count) {
        return false;
    }
    *out = s_txq[s_txq_head];
    s_txq[s_txq_head].used = false;
    s_txq_head = (uint8_t)((s_txq_head + 1) % CC_TXQ_CAP);
    s_txq_count--;
    return true;
}

/* Build the wire bytes of a transaction: same UART SEQ, same payload, same CRC
 * on every transmission (U1 §3). */
static size_t txn_wire(const cc_txn_t *t, uint8_t *raw)
{
    return cc_build(raw, t->req_type, t->uart_seq, t->req, t->req_len,
                    cc_ack_required(t->req_type));
}

/* Send one transaction now. The link lock is released around the blocking UART
 * write, because the RX task needs that same lock to parse incoming bytes: a
 * 500 ms CTS pause must never hold up parsing (U1 §3).
 *
 * Only a transmission that really finished starts the 50 ms ACK timer. If
 * uart_wait_tx_done() times out the frame is still in the FIFO, so it is NOT
 * counted as sent and no timer starts - otherwise the ACK window would be
 * charged from an instant at which nothing had reached the peer yet. */
static bool txn_transmit(int idx, bool is_retry)
{
    cc_txn_t *t = &s_txn[idx];
    uint8_t raw[CC_MAX_FRAME];
    size_t n = txn_wire(t, raw);
    t->tx_busy = true;
    unlock();
    int wr = uart_write_bytes(CC_UART, raw, n);
    esp_err_t done = (wr < 0) ? ESP_FAIL
                              : uart_wait_tx_done(CC_UART, pdMS_TO_TICKS(CC_TX_DONE_WAIT_MS));
    lock();
    t->tx_busy = false;
    if (wr < 0) {
        t->wire_fails++;
        t->attempt_eff_ms = tx_eff_now_ms();
        return false;
    }
    if (done != ESP_OK) {
        s_stats.tx_flow_stalls++;
        t->wire_fails++;
        t->awaiting = false;
        t->attempt_eff_ms = tx_eff_now_ms();
        ESP_LOGW(TAG, "UART seq %u: TX not finished (uart_wait_tx_done timeout), "
                      "not counted as sent and no ACK timer started",
                 (unsigned)t->uart_seq);
        return false;
    }
    t->tries++;
    t->sent_eff_ms = tx_eff_now_ms();
    t->attempt_eff_ms = t->sent_eff_ms;
    t->awaiting = t->state == CC_TXN_INFLIGHT;
    s_stats.tx_bytes += (uint32_t)n;
    s_stats.tx_frames++;
    if (is_retry) {
        s_stats.tx_retries++;
        ESP_LOGW(TAG, "UART seq %u retransmit %u/%u (same SEQ, payload and CRC)",
                 (unsigned)t->uart_seq, (unsigned)t->tries, (unsigned)CC_TX_MAX_TRIES);
    } else {
        ESP_LOGI(TAG, "UART seq %u <- App %u seq %u %s", (unsigned)t->uart_seq,
                 (unsigned)t->app_id, (unsigned)t->app_seq, cc_type_name(t->req_type));
    }
    return true;
}

/* ------------------------------------------------------------ link control */

static void cc_link_open(void)
{
    if (s_link_up) {
        return;
    }
    s_link_up = true;
    s_stats.link_ups++;
    /* U1 §1: only now, after a matching handshake response, hand the pins to
     * the UART and enable hardware CTS/RTS. */
    ESP_ERROR_CHECK(uart_set_pin(CC_UART, CCOMM_PIN_TX, CCOMM_PIN_RX, CCOMM_PIN_RTS,
                                 CCOMM_PIN_CTS, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE));
    ESP_ERROR_CHECK(uart_set_hw_flow_ctrl(CC_UART, UART_HW_FLOWCTRL_CTS_RTS,
                                          CC_UART_RX_THRESH));
    ESP_LOGI(TAG, "FPGA link up: matched HELLO_ACK, hardware CTS/RTS enabled "
                  "(RX threshold %u)",
             (unsigned)CC_UART_RX_THRESH);
}

/* The transaction stopped without a peer answer (link down, ACK timeout). Report
 * PENDING - never a fake success - and cache that same answer so a later retry
 * replays it instead of re-executing (U1 §3/§5). */
static void report_pending(cc_txn_t *t, const char *what)
{
    bool ok = false;
    uint8_t out[CC_MAX_FRAME];
    cc_frame_t req = {.type = t->req_type, .seq = t->app_seq, .len = t->req_len,
                      .ack_requested = cc_ack_required(t->req_type)};
    memcpy(req.payload, t->req, t->req_len);
    size_t n = cc_link_build_response(&req, CC_ACK_PENDING, NULL, 0, &ok, out, sizeof(out));
    if (!n) {
        return;
    }
    if (n >= 3) {
        cc_rx_dedup_record(&s_dedup, t->owner, t->req_type, t->app_seq, t->hash,
                           CC_ACK_PENDING);
        /* out[3] is the frame TYPE field (SOF2 + VER + TYPE) (U1 §2). */
        cc_rx_dedup_set_result(&s_dedup, t->owner, t->req_type, t->app_seq, out[3],
                               out + CC_HEADER_LEN,
                               (uint16_t)(n - CC_HEADER_LEN - CC_CRC_LEN));
    }
    emit_app(out, n, t->app_id, what);
}

/* U1 §1: a link that never matched must not be reported connected, and what the
 * ESP already allocated stays allocated (no SEQ re-use). */
static void cc_link_fail(const char *why)
{
    if (s_link_up) {
        ESP_LOGW(TAG, "FPGA link down: %s", why);
    }
    s_link_up = false;
    int idx = txn_find_inflight();
    if (idx >= 0) {
        cc_txn_t *t = &s_txn[idx];
        t->state = CC_TXN_DONE;
        t->awaiting = false;
        t->status = CC_ACK_PENDING;
        report_pending(t, "PENDING (link down)");
    }
}

static void handshake_begin(void)
{
    /* New HELLO, new SEQ from the same counter - never a second SEQ space. */
    uint8_t payload[6] = {0x02, CC_VER, 1, 0, 0x07, 0x00};
    s_tx_out.type = CC_T_HELLO;
    s_tx_out.seq = s_uart_seq++;
    s_tx_out.len = sizeof(payload);
    s_tx_out.ack = true;
    memcpy(s_tx_out.payload, payload, sizeof(payload));
    s_hs_tries = 0;
    s_hs_eff_ms = tx_eff_now_ms();
    s_hs = HS_INFLIGHT;
    /* U1 §1: this round's two confirmation flags start clean, so a response to
     * the previous HELLO can never lift this one. */
    s_hs_acked = false;
    s_hs_dev_seen = false;
    memset(s_hs_dev, 0, sizeof(s_hs_dev));
    txq_push_hello(false);
    ESP_LOGI(TAG, "HELLO seq %u queued (RX buffer ready, RTS low)", (unsigned)s_tx_out.seq);
}

static void handshake_fail(void)
{
    s_hs = HS_IDLE;
    s_hs_acked = false;
    s_hs_dev_seen = false;
    s_hs_reinit_tick = xTaskGetTickCount();
    cc_link_fail("HELLO unanswered after 3 transmissions");
    ESP_LOGW(TAG, "handshake failed; link stays DOWN, retrying with a new HELLO in %u ms",
             (unsigned)CC_HELLO_REINIT_MS);
}

/* U1 §1: both confirmations, in either order, finish the handshake. */
static void handshake_check_up(void)
{
    if (s_hs == HS_INFLIGHT && s_hs_acked && s_hs_dev_seen) {
        s_hs = HS_DONE;
        cc_link_open();
    }
}

/* The link lock is released around the blocking UART write for the same reason
 * as in txn_transmit(). A HELLO whose TX did not finish is not counted as one
 * of the 3 allowed transmissions and does not start the 50 ms retry timer, so
 * two HELLOs can never overlap on the wire (U1 §1/§3). */
static bool handshake_transmit(bool is_retry)
{
    uint8_t raw[CC_MAX_FRAME];
    size_t n = cc_build(raw, s_tx_out.type, s_tx_out.seq, s_tx_out.payload, s_tx_out.len,
                        s_tx_out.ack);
    s_hs_busy = true;
    unlock();
    int wr = uart_write_bytes(CC_UART, raw, n);
    esp_err_t done = (wr < 0) ? ESP_FAIL
                              : uart_wait_tx_done(CC_UART, pdMS_TO_TICKS(CC_TX_DONE_WAIT_MS));
    lock();
    s_hs_busy = false;
    if (wr < 0 || done != ESP_OK) {
        s_stats.tx_flow_stalls++;
        ESP_LOGW(TAG, "HELLO seq %u: TX not finished, not counted as transmitted "
                      "(try stays %u/%u)",
                 (unsigned)s_tx_out.seq, (unsigned)s_hs_tries, (unsigned)CC_HELLO_MAX_TRIES);
        return false;
    }
    s_stats.tx_bytes += (uint32_t)n;
    s_stats.tx_frames++;
    s_hs_tries++;
    /* U1 §3: the 50 ms HELLO retry timer starts when the frame has actually
     * finished transmitting, and CTS-paused time is excluded. */
    s_hs_eff_ms = tx_eff_now_ms();
    ESP_LOGD(TAG, "HELLO seq %u transmitted (try %u/3)", (unsigned)s_tx_out.seq,
             (unsigned)s_hs_tries);
    if (is_retry) {
        s_stats.tx_retries++;
    }
    return true;
}

static void drain_tx(void)
{
    /* U1 §1/§3: CTS HIGH pauses every ESP -> FPGA transmission, and the paused
     * interval must not be charged to the HELLO or ACK timers. Sampling the
     * flow clock on every pass keeps that bookkeeping exact. */
    if (cts_paused()) {
        (void)tx_eff_now_ms();
        return;
    }
    if (s_tx_active) {
        return; /* the previous frame is still with the UART */
    }
    int active = txn_find_inflight();
    if (active >= 0) {
        cc_txn_t *t = &s_txn[active];
        if (t->retry_requested) {
            t->retry_requested = false;
            s_tx_active = true;
            txn_transmit(active, true);
            s_tx_active = false;
        }
        return; /* queued requests wait for this transaction's actual result */
    }
    /* Handshake first (U1 §1): RX is up and RTS is already low. */
    if (s_hs == HS_IDLE && !s_link_up) {
        if (!s_hs_reinit_tick || elapsed(s_hs_reinit_tick, CC_HELLO_REINIT_MS)) {
            handshake_begin();
        }
    }
    cc_txq_item_t item;
    if (!txq_pop(&item)) {
        return;
    }
    if (item.kind == CC_TXQ_HELLO) {
        s_tx_active = true;
        handshake_transmit(item.is_retry);
        s_tx_active = false;
        return;
    }
    if (!s_link_up) {
        /* U1 §1: do not push App traffic into a peer that has not handshaken. */
        cc_txn_t *t = &s_txn[item.txn];
        t->state = CC_TXN_DONE;
        t->awaiting = false;
        t->status = CC_ACK_PENDING;
        s_stats.app_link_down++;
        report_pending(t, "PENDING (link down)");
        return;
    }
    s_txn[item.txn].state = CC_TXN_INFLIGHT;
    s_tx_active = true;
    txn_transmit(item.txn, item.is_retry);
    s_tx_active = false;
}

/* ------------------------------------------------------------- link poll */

void cc_link_poll(void)
{
    lock();
    s_stats.uptime_ms = now_ms();
    /* Sample the TX-side flow clock once per pass (also from drain_tx). */
    (void)tx_eff_now_ms();
    bool tx_paused = cts_paused();

    /* U1 §2: an incomplete candidate frame is abandoned after 100 ms while we
     * are not backpressuring; the timer pauses while we hold the peer off with
     * our OWN RTS output. CTS is the FPGA's line towards us and has nothing to
     * do with the receive-side timer - the two flow-control directions are
     * deliberately separate. */
    bool backpressuring = rts_backpressure();
    if (cc_parser_poll_timeout(&s_parser, s_stats.uptime_ms, backpressuring)) {
        ESP_LOGW(TAG, "incomplete frame > %u ms: dropped the stuck prefix and rescanning",
                 (unsigned)CC_INCOMPLETE_FRAME_MS);
        cc_frame_t recovered;
        while (cc_parser_next(&s_parser, &recovered)) {
            cc_link_deliver_fpga_frame(&recovered);
        }
    }
    s_stats.rx_crc_errors = s_parser.crc_error;
    s_stats.rx_bad_header = s_parser.bad_header;
    s_stats.rx_resync_bytes = s_parser.resync_bytes;
    s_stats.rx_overflows = s_parser.overflow_drops;
    s_stats.rx_incomplete_timeouts = s_parser.incomplete_timeouts;

    /* Handshake retry / re-initiation (U1 §1). The 50 ms window counts from the
     * moment the HELLO really left the wire, CTS-paused time excluded. */
    if (s_hs == HS_INFLIGHT && !s_hs_busy && !s_tx_active) {
        if (s_txq_count == 0 && tx_eff_elapsed(s_hs_eff_ms, CC_HELLO_RETRY_MS)) {
            if (s_hs_tries >= CC_HELLO_MAX_TRIES) {
                handshake_fail();
            } else {
                txq_push_hello(true);
            }
        }
    }

    /* ACK retry / timeout for the outstanding transaction (U1 §3). CTS-paused
     * time does not count, and the window only runs from a transmission that
     * actually completed. */
    int idx = txn_find_inflight();
    if (idx >= 0 && !s_txn[idx].tx_busy && !s_tx_active &&
        !tx_paused) {
        cc_txn_t *t = &s_txn[idx];
        if (t->awaiting) {
            if (tx_eff_elapsed(t->sent_eff_ms, CC_TX_ACK_RETRY_MS)) {
                if (t->tries >= CC_TX_MAX_TRIES) {
                    t->awaiting = false;
                    t->state = CC_TXN_DONE;
                    t->status = CC_ACK_PENDING;
                    s_stats.tx_ack_timeouts++;
                    ESP_LOGW(TAG, "UART seq %u: no ACK after %u transmissions, "
                                  "reporting PENDING",
                             (unsigned)t->uart_seq, (unsigned)t->tries);
                    report_pending(t, "PENDING (ACK timeout)");
                } else {
                    t->retry_requested = true;
                }
            }
        } else if (t->wire_fails >= CC_TX_MAX_TRIES) {
            /* Nothing ever reached the wire: report PENDING honestly. */
            t->state = CC_TXN_DONE;
            t->status = CC_ACK_PENDING;
            s_stats.tx_ack_timeouts++;
            report_pending(t, "PENDING (TX never completed)");
        } else if (tx_eff_elapsed(t->attempt_eff_ms, CC_TX_ACK_RETRY_MS)) {
            t->retry_requested = true;
        }
    }
    /* A closed phone must not leave the FPGA sending an orphaned recording.
     * Reuse the same bounded transaction queue, UART SEQ allocator and retries;
     * no socket callback writes UART or pretends the recorder has stopped. */
    if(s_record_consumers_known && !s_record_consumers && s_link_up && cc_rec_active() &&
       (!s_orphan_stop_at || now_ms()-s_orphan_stop_at>=1000u)) {
        bool stopping=false;
        for(unsigned i=0;i<CC_TXN_SLOTS;i++)if(s_txn[i].used &&
            (s_txn[i].state==CC_TXN_QUEUED || s_txn[i].state==CC_TXN_INFLIGHT) &&
            s_txn[i].req_type==CC_T_REC_CTRL && s_txn[i].req_len==1 && s_txn[i].req[0]==0)stopping=true;
        int slot=stopping ? -1 : txn_free_slot();
        if(slot>=0) {
            cc_txn_t *t=&s_txn[slot];txn_clear(t);t->used=true;t->state=CC_TXN_QUEUED;
            t->req_type=CC_T_REC_CTRL;t->req_len=1;t->req[0]=0;
            t->uart_seq=s_uart_seq++;t->app_seq=t->uart_seq;
            t->hash=cc_frame_hash(t->req_type,t->req,t->req_len);
            txq_push_txn((uint8_t)slot,false);s_orphan_stop_at=now_ms();
            ESP_LOGI(TAG,"last recording client disconnected; queued FPGA STOP");
        }
    }
    /* Only the TX task may drain the UART. Releasing the mutex alone does not
     * help when the RX task itself enters a blocking uart_wait_tx_done(). */
    unlock();
}

/* ---------------------------------------------------------- observe / route */

/* Passive observer for FPGA-originated traffic. Only a genuinely new frame
 * reaches this point: cc_link_on_fpga_frame() skips it for duplicate/stale
 * frames, so a retransmitted AUDIO_DATA is never recorded twice. */
static void cc_link_observe(const cc_frame_t *f)
{
    switch (f->type) {
    case CC_T_AUDIO_DATA: {
        if (f->len < 8) {
            break;
        }
        uint32_t first = cc_rd_u32(f->payload + 4);
        size_t count = (f->len - 8) / 2;
        /* ESP can reboot while the FPGA is still recording. Valid live audio
         * is evidence of that capture even if its original START was earlier. */
        if(count && !cc_rec_active())cc_rec_start(CC_REC_RATE_HZ);
        cc_rec_push(first, (const int16_t *)(f->payload + 8), count);
        break;
    }
    case CC_T_AUDIO_GAP:
        if (f->len >= 8) {
            cc_rec_note_gap(cc_rd_u32(f->payload), cc_rd_u32(f->payload + 4));
        }
        break;
    case CC_T_REC_STATUS:
        /* REC_CTRL is App->FPGA; the FPGA confirms with a 16-byte REC_STATUS,
         * never an echoed control. Only confirmed transitions change the local
         * auxiliary cache: repeated running queries must not erase samples.
         * State 3 is still capturing but has reported a source overflow. */
        if (f->len == 16) {
            uint8_t state=f->payload[0];
            if ((state==1 || state==3) && !cc_rec_active()) cc_rec_start(CC_REC_RATE_HZ);
            else if (state==2 && cc_rec_active()) cc_rec_flush();
            else if (state==0) cc_rec_reset();
        }
        break;
    default:
        break;
    }
}

/* Type families that answer one App query (U1 §4/§3 "query responses match by
 * response type and parameter number"). */
static bool response_family(uint8_t req_type, uint8_t resp_type)
{
    switch (req_type & 0x7Fu) {
    case CC_T_PING:
        return (resp_type & 0x7Fu) == CC_T_PONG;
    case CC_T_KEYMAP_GET:
        return (resp_type & 0x7Fu) == CC_T_KEYMAP_RSP;
    case CC_T_PARAM_GET:
        /* PARAM_RESULT belongs to a preceding SET and contains no value.
         * It must not consume the GET that verifies that write. */
        return (resp_type & 0x7Fu) == CC_T_PARAM_RSP;
    case CC_T_SCORE_BEGIN:
    case CC_T_SCORE_CHUNK:
    case CC_T_SCORE_END:
        return (resp_type & 0x7Fu) == CC_T_SCORE_STATUS;
    case CC_T_STATUS_REQ:
        /* Proxied while the link is up so the App sees the FPGA's own TLVs
         * (fpga_fw, keymap_rev, score_loaded) instead of an ESP guess. */
        return (resp_type & 0x7Fu) == CC_T_STATUS;
    case CC_T_REC_CTRL:
        return (resp_type & 0x7Fu) == CC_T_REC_STATUS;
    case CC_T_STATS_REQ:
        return (resp_type & 0x7Fu) == CC_T_STATS_RSP;
    case CC_T_CHALLENGE_GET:
        return (resp_type & 0x7Fu) == CC_T_CHALLENGE_RSP;
    default:
        return false;
    }
}

/* Same query identity: for PARAM_GET the parameter id must also match. */
static bool response_matches(const cc_txn_t *t, const cc_frame_t *f)
{
    if ((f->type & 0x7Fu) == CC_T_CHALLENGE_RSP) {
        /* FPGA responses use its independent TX sequence space. Match the
         * only active query by page/token; reject replayed FPGA frames below. */
        return t->req_len == 4 && f->len == 16 && f->payload[0] <= CC_ACK_INTERNAL &&
               t->req[1] == f->payload[1] &&
               (f->payload[0] != CC_ACK_OK || t->req[0] == 0 ||
                cc_rd_u16(t->req + 2) == cc_rd_u16(f->payload + 2));
    }
    if ((f->type & 0x7Fu) == CC_T_PARAM_RSP || (f->type & 0x7Fu) == CC_T_PARAM_RESULT) {
        return t->req_len >= 1 && f->len >= 1 && t->req[0] == f->payload[0];
    }
    return true;
}

/* Remember the original result against the transaction so a retry can replay it
 * instead of re-executing (U1 §3). */
static void txn_store_result(cc_txn_t *t, const cc_frame_t *f)
{
    uint16_t n = f->len;
    if (n > CC_RX_RESULT_MAX) {
        n = CC_RX_RESULT_MAX;
    }
    if (n) {
        memcpy(t->res, f->payload, n);
    }
    t->res_type = (uint8_t)(f->type & 0x7Fu);
    t->res_len = n;
    t->res_valid = true;
    cc_rx_dedup_set_result(&s_dedup, t->owner, t->req_type, t->app_seq, f->type,
                           f->payload, n);
}

/* Emit an FPGA frame that answers an App request, with the App's own SEQ
 * restored and the response type restored to what the App expects. The answer
 * is cached against the App's original (SEQ, payload) so a retry replays it
 * instead of re-executing the request (U1 §3). */
static void reply_to_app(const cc_txn_t *t, const cc_frame_t *f)
{
    uint8_t out[CC_MAX_FRAME];
    uint8_t payload[CC_MAX_PAYLOAD];
    memcpy(payload, f->payload, f->len);
    if (((f->type & 0x7Fu) == CC_T_ACK || (f->type & 0x7Fu) == CC_T_NACK) && f->len >= 3) {
        /* The App matches the ACK body, not just the frame header. */
        cc_wr_u16(payload, t->app_seq);
    }
    size_t n = cc_build(out, f->type, t->app_seq, payload, f->len, false);
    uint8_t result_status = CC_ACK_OK;
    if ((f->type & 0x7Fu) == CC_T_CHALLENGE_RSP && f->len == 16) {
        result_status = f->payload[0];
    }
    if (((f->type & 0x7Fu) == CC_T_ACK || (f->type & 0x7Fu) == CC_T_NACK) && f->len >= 3) {
        result_status = f->payload[2];
    }
    cc_rx_dedup_record(&s_dedup, t->owner, t->req_type, t->app_seq, t->hash, result_status);
    cc_rx_dedup_set_result(&s_dedup, t->owner, t->req_type, t->app_seq, f->type,
                           out + CC_HEADER_LEN,
                           (uint16_t)(n - CC_HEADER_LEN - CC_CRC_LEN));
    emit_app(out, n, t->app_id, cc_type_name(f->type));
    s_stats.tx_ack_ok++;
}

/* A proxied HELLO is complete only after its matching ACK and real capability
 * body, in either order. FPGA reconfiguration restarts its independent TX SEQ;
 * only this confirmed exchange may establish the new receive window. */
static void complete_app_hello(cc_txn_t *t)
{
    if (!t->hello_acked || !t->res_valid || t->res_type != CC_T_HELLO_ACK ||
        t->res_len != 6) return;
    memcpy(s_hs_dev,t->res,6);
    uint16_t delta=(uint16_t)(t->hello_dev_seq-t->hello_ack_seq);
    s_last_fpga_seq=delta<32768u ? t->hello_dev_seq : t->hello_ack_seq;
    s_have_fpga_seq=true;
    t->state=CC_TXN_DONE;t->awaiting=false;t->status=CC_ACK_OK;
    /* Keep this RX-task stack small: metadata is only six bytes, so do not
     * nest two full 512-byte response/frame buffers just for this exchange. */
    uint8_t ack[3],out[CC_HEADER_LEN+6+CC_CRC_LEN];
    cc_rx_dedup_record(&s_dedup,t->owner,t->req_type,t->app_seq,t->hash,CC_ACK_OK);
    cc_rx_dedup_set_result(&s_dedup,t->owner,t->req_type,t->app_seq,
                          CC_T_HELLO_ACK,t->res,6);
    size_t n=cc_build(out,CC_T_HELLO_ACK,t->app_seq,t->res,6,false);
    emit_app(out,n,t->app_id,"HELLO_ACK");s_stats.tx_ack_ok++;
    cc_wr_u16(ack,t->app_seq);ack[2]=CC_ACK_OK;
    n=cc_build(out,CC_T_ACK,t->app_seq,ack,sizeof(ack),false);
    emit_app(out,n,t->app_id,"HELLO confirmed");
}

/* FPGA -> ESP routing. The FPGA's send SEQ is never passed off as the App's
 * request SEQ (U1 §3). */
static void cc_link_on_fpga_frame(const cc_frame_t *f, const uint8_t *raw, size_t raw_len)
{
    s_stats.rx_frames++;

    const char *verdict = cc_seq_window(&s_last_fpga_seq, &s_have_fpga_seq, f->seq,
                                        &s_stats.seq_dropped);
    bool duplicate = strcmp(verdict, "duplicate") == 0;
    bool stale = strcmp(verdict, "stale") == 0;
    if (strcmp(verdict, "gap") == 0) {
        s_stats.seq_gaps++;
    } else if (duplicate) {
        s_stats.seq_duplicates++;
    } else if (stale) {
        s_stats.seq_stale++;
    }

    /* U1 §3: a duplicate/stale AUDIO_DATA or AUDIO_GAP must not be observed
     * again - no second recording write, no state change, nothing beyond the
     * counters above. Handshake and ACK routing below still run, because a
     * retransmitted HELLO_ACK or ACK carries no recordable state and must be
     * allowed to complete its transaction. */
    if (!duplicate && !stale) {
        cc_link_observe(f);
    }

    /* U1 §1: a legal HELLO_ACK carries >= 6 bytes of device info:
     * device_id(0) proto_ver(1) fw_major(2) fw_minor(3) caps_lo(4) caps_hi(5),
     * caps being a little-endian u16 at offset 4. The HELLO_ACK header SEQ is
     * allocated in the FPGA's OWN TX space and is NEVER compared with our HELLO
     * SEQ - it is a different sequence space by contract. */
    if ((f->type & 0x7Fu) == CC_T_HELLO_ACK) {
        if (f->len == 6 && f->payload[0] == 1 && f->payload[1] == CC_VER) {
            if (s_hs != HS_INFLIGHT) {
                int active=txn_find_inflight();
                if(active>=0 && s_txn[active].req_type==CC_T_HELLO) {
                    cc_txn_t *t=&s_txn[active];
                    memcpy(t->res,f->payload,6);t->res_len=6;
                    t->res_type=CC_T_HELLO_ACK;t->res_valid=true;t->hello_dev_seq=f->seq;
                    complete_app_hello(t);
                    return;
                }
                /* App HELLO follows the internal handshake. Its valid metadata
                 * lets the phone display the FPGA's actual capabilities. */
                if (s_hs == HS_DONE && !duplicate && !stale && s_sink) {
                    s_sink(raw, raw_len, s_sink_ctx);
                }
                return;
            }
            memcpy(s_hs_dev, f->payload, 6);
            s_hs_dev_seen = true;
            ESP_LOGI(TAG, "HELLO_ACK seq %u: device %u proto %u fw %u.%u caps 0x%04X",
                     (unsigned)f->seq, (unsigned)f->payload[0], (unsigned)f->payload[1],
                     (unsigned)f->payload[2], (unsigned)f->payload[3],
                     (unsigned)((uint16_t)f->payload[4] |
                                ((uint16_t)f->payload[5] << 8)));
        } else {
            ESP_LOGW(TAG, "HELLO_ACK seq %u without 6 byte device info (len %u)",
                     (unsigned)f->seq, (unsigned)f->len);
        }
        handshake_check_up();
        return;
    }

    /* Route ACK/NACK back to the originating App request. */
    if ((f->type & 0x7Fu) == CC_T_ACK || (f->type & 0x7Fu) == CC_T_NACK) {
        if (f->len >= 3) {
            uint16_t acked = cc_rd_u16(f->payload);
            uint8_t status = f->payload[2];
            /* U1 §1: the handshake is confirmed by the ACK PAYLOAD's acked_seq
             * hitting this HELLO's UART SEQ with status OK. A NACK, a non-OK
             * status, or an answer to the previous HELLO must not lift it. */
            if (s_hs == HS_INFLIGHT && acked == s_tx_out.seq) {
                if ((f->type & 0x7Fu) == CC_T_ACK && status == CC_ACK_OK) {
                    s_hs_acked = true;
                    handshake_check_up();
                }
                return; /* UART HELLO confirmation is internal, never an App ACK */
            }
            int idx = txn_find_by_uart_seq(acked);
            if (idx >= 0 && s_txn[idx].state == CC_TXN_INFLIGHT &&
                (cc_ack_required(s_txn[idx].req_type) || status != CC_ACK_OK)) {
                cc_txn_t *t = &s_txn[idx];
                if(t->req_type==CC_T_HELLO && (f->type&0x7f)==CC_T_ACK && status==CC_ACK_OK) {
                    t->hello_acked=true;t->hello_ack_seq=f->seq;
                    complete_app_hello(t);
                    return;
                }
                t->state = CC_TXN_DONE;
                t->awaiting = false;
                t->status = status;
                txn_store_result(t, f);
                reply_to_app(t, f);
                return;
            }
        }
        ESP_LOGD(TAG, "%s for a foreign/non-confirming SEQ, ignored",
                 cc_type_name(f->type));
        return;
    }

    /* Route a semantic response to the one outstanding query. */
    if ((f->type & 0x7Fu) == CC_T_CHALLENGE_RSP && (duplicate || stale)) return;
    int idx = txn_find_inflight();
    if (idx >= 0 && !cc_ack_required(s_txn[idx].req_type) &&
        response_family(s_txn[idx].req_type, f->type) &&
        response_matches(&s_txn[idx], f)) {
        cc_txn_t *t = &s_txn[idx];
        t->state = CC_TXN_DONE;
        t->awaiting = false;
        t->status = (f->type & 0x7Fu) == CC_T_CHALLENGE_RSP ? f->payload[0] : CC_ACK_OK;
        txn_store_result(t, f);
        reply_to_app(t, f);
        return;
    }

    /* A challenge page only belongs to its originating outstanding query. A
     * delayed/mismatched page must not be broadcast into another App snapshot. */
    if ((f->type & 0x7Fu) == CC_T_CHALLENGE_RSP) return;
    if (s_sink) {
        s_sink(raw, raw_len, s_sink_ctx);
    }
}

/* --------------------------------------------------------------- App input */

static bool force_no_ack(uint8_t type)
{
    switch (type & 0x7Fu) {
    case CC_T_ACK:
    case CC_T_NACK:
    case CC_T_HELLO_ACK:
    case CC_T_PONG:
    case CC_T_STATUS:
    case CC_T_KEYMAP_RSP:
    case CC_T_PARAM_RSP:
    case CC_T_PARAM_RESULT:
    case CC_T_SCORE_STATUS:
    case CC_T_CHALLENGE_RSP:
    case CC_T_REC_STATUS:
    case CC_T_AUDIO_DATA:
    case CC_T_AUDIO_GAP:
    case CC_T_WAV_INFO:
    case CC_T_LOOPBACK_DATA:
    case CC_T_STATS_RSP:
        return true;
    default:
        return false;
    }
}

static void respond_local(cc_app_id_t app_id, const cc_frame_t *req, uint8_t status,
                          const uint8_t *value, size_t value_len, const char *what)
{
    uint8_t out[CC_MAX_FRAME];
    bool ok = false;
    size_t n = cc_link_build_response(req, status, value, value_len, &ok, out, sizeof(out));
    if (!n) {
        return;
    }
    emit_app(out, n, app_id, what);
    (void)ok;
}

static void handle_param(cc_app_id_t app_id, cc_app_session_t *session,
                         const cc_frame_t *f, uint16_t hash, bool record)
{
    uint8_t id = f->payload[0];
    uint32_t raw_value = (f->len >= 5) ? cc_rd_u32(f->payload + 1) : 0;
    uint8_t status;
    /* U1 §4 PARAM_RSP: id uint8 + status uint8 + value uint32 (6 B). */
    uint8_t value[6] = {id, CC_ACK_PENDING, 0, 0, 0, 0};
    if ((f->type & 0x7Fu) == CC_T_PARAM_GET) {
        int32_t v = 0;
        cc_param_get_t g = cc_param_query(id, &v);
        if (g == CC_PARAM_GET_LOCAL) {
            cc_wr_u32(value + 2, (uint32_t)v);
            status = CC_ACK_OK;
        } else {
            /* Declared but not wired: PENDING, never OK (U1 §5). */
            status = CC_ACK_PENDING;
        }
    } else {
        cc_param_act_t act = cc_param_apply(id, (int32_t)raw_value);
        switch (act) {
        case CC_PARAM_ACT_OK:
            status = CC_ACK_OK;
            cc_wr_u32(value + 2, raw_value);
            break;
        case CC_PARAM_ACT_READ_ONLY:
        case CC_PARAM_ACT_UNSUPPORTED:
            status = CC_ACK_UNSUPPORTED;
            break;
        case CC_PARAM_ACT_RANGE:
            status = CC_ACK_BAD_PAYLOAD;
            break;
        case CC_PARAM_ACT_FORWARD:
        case CC_PARAM_ACT_PENDING:
        default:
            status = CC_ACK_PENDING;
            break;
        }
    }
    value[1] = status;
    if (record) {
        /* Store the original result so a retry replays it instead of re-deciding. */
        uint16_t owner = session ? session->gen : 0u;
        cc_rx_dedup_record(&s_dedup, owner, f->type, f->seq, hash, status);
        cc_rx_dedup_set_result(&s_dedup, owner, f->type, f->seq, CC_T_PARAM_RSP, value,
                               sizeof(value));
    }
    uint8_t out[CC_MAX_FRAME];
    size_t n = cc_build(out, CC_T_PARAM_RSP, f->seq, value, sizeof(value), false);
    emit_app(out, n, app_id, "PARAM_RSP");
    s_stats.app_local_answers++;
}

static void replay_cached(cc_app_id_t app_id, const cc_frame_t *f, uint8_t status,
                          uint8_t res_type, const uint8_t *res, uint16_t res_len)
{
    uint8_t type = (uint8_t)(f->type & 0x7Fu);
    if (res && res_len) {
        uint8_t out[CC_MAX_FRAME];
        size_t n = 0;
        if (res_type) {
            /* Restore the ORIGINAL answer type: an FPGA ACK is not the same
             * answer as a semantic SCORE_STATUS / REC_STATUS / KEYMAP_RSP, and
             * re-wrapping a semantic body in an ACK would change its meaning
             * (U1 §3 "original processed result"). */
            n = cc_build(out, res_type, f->seq, res, res_len, false);
        } else if (type == CC_T_PARAM_GET || type == CC_T_PARAM_SET) {
            /* Stored PARAM_RSP body: id + status + value (U1 §4). */
            n = cc_build(out, CC_T_PARAM_RSP, f->seq, res, res_len, false);
        } else if (type == CC_T_STATUS_REQ) {
            n = cc_build(out, CC_T_STATUS, f->seq, res, res_len, false);
        } else {
            /* Command with a stored ACK/NACK payload: resend the same answer. */
            n = cc_build(out, (status == CC_ACK_OK) ? CC_T_ACK : CC_T_NACK, f->seq, res,
                         res_len, false);
        }
        emit_app(out, n, app_id, "replayed");
        if(type==CC_T_HELLO && res_type==CC_T_HELLO_ACK && res_len==6 && status==CC_ACK_OK) {
            uint8_t ack[3];cc_wr_u16(ack,f->seq);ack[2]=CC_ACK_OK;
            n=cc_build(out,CC_T_ACK,f->seq,ack,sizeof(ack),false);
            emit_app(out,n,app_id,"HELLO replay confirmed");
        }
        return;
    }
    /* Still unresolved or never executed: repeat the PENDING answer instead of
     * inventing a success (U1 §5) and without re-executing the request. */
    respond_local(app_id, f, status, NULL, 0, "replayed");
}

/* Build the U1 §4 STATUS TLVs. This body answers only when the UART link is
 * down, so it carries just what the ESP itself can attest: link_up=0, the ESP's
 * own record state, its CRC-error count and the UART baud, plus the capacity
 * tags 8..11 that the App needs before it will upload a score. The FPGA-owned
 * tags 2 (fpga_fw), 3 (keymap_rev) and 4 (score_loaded) are deliberately absent:
 * the ESP does not know them, and asserting score_loaded=0 while unable to ask
 * would be exactly the kind of false report U1 §5 forbids. A receiver skips
 * tags it does not know.
 * NOTE: the ESP's STATUS_REQ answer is only a link-down fallback; while the link
 * is up the request is proxied so the App gets the FPGA's real TLVs. */
static size_t build_status_tlvs(uint8_t *body, size_t body_max)
{
    if (body_max < 40) {
        return 0;
    }
    size_t n = 0;
    n += cc_tlv_u8(body + n, CC_TLV_LINK_UP, s_link_up ? 1u : 0u);
    n += cc_tlv_u8(body + n, CC_TLV_REC_STATE, cc_rec_active() ? 1u : 0u);
    n += cc_tlv_u32(body + n, CC_TLV_RX_DROPPED, s_parser.crc_error);
    n += cc_tlv_u32(body + n, CC_TLV_UART_BAUD, (uint32_t)CCOMM_UART_BAUD);
    n += cc_tlv_u32(body + n, CC_TLV_MAX_SCORE_BYTES, CC_MAX_SCORE_BYTES);
    n += cc_tlv_u16(body + n, CC_TLV_MAX_SCORE_EVENTS, (uint16_t)CC_MAX_SCORE_EVENTS);
    n += cc_tlv_u16(body + n, CC_TLV_MAX_DELAY_SAMPLES, (uint16_t)CC_MAX_DELAY_SAMPLES);
    n += cc_tlv_u16(body + n, CC_TLV_SUPPORTED_TIMBRES, (uint16_t)CC_SUPPORTED_TIMBRES);
    return n;
}

/* U1 §4: the ESP owns the capacity declaration, so a STATUS_REQ that cannot be
 * proxied (no link) is still answered - with the honest subset above. */
static void handle_status_req(cc_app_id_t app_id, cc_app_session_t *session,
                              const cc_frame_t *f, uint16_t hash, bool record)
{
    uint8_t body[40];
    size_t n = build_status_tlvs(body, sizeof(body));
    uint8_t out[CC_MAX_FRAME];
    size_t flen = cc_build(out, CC_T_STATUS, f->seq, body, (uint16_t)n, false);
    emit_app(out, flen, app_id, "STATUS");
    s_stats.app_local_answers++;
    if (record) {
        uint16_t owner = session ? session->gen : 0u;
        cc_rx_dedup_record(&s_dedup, owner, CC_T_STATUS_REQ, f->seq, hash, CC_ACK_OK);
        cc_rx_dedup_set_result(&s_dedup, owner, CC_T_STATUS_REQ, f->seq, CC_T_STATUS, body,
                               (uint16_t)n);
    }
}

/* Returns true when the App frame was consumed (answered or rejected). */
static bool app_frame_consumed(cc_app_id_t app_id, cc_app_session_t *session,
                               const cc_frame_t *f)
{
    uint8_t type = (uint8_t)(f->type & 0x7Fu);
    uint16_t hash = cc_frame_hash(type, f->payload, f->len);
    /* U1 §3: the receive cache is keyed by the App SESSION, not only by
     * (type, SEQ). Two Apps that both start at SEQ 1 must not collide, and a
     * reconnect must not replay the previous connection's transactions. */
    uint16_t owner = session ? session->gen : 0u;
    int verdict = cc_rx_dedup_check(&s_dedup, owner, type, f->seq, hash);
    if (verdict == CC_RXC_REPLAY) {
        /* A phone's retry may arrive before UART completion, especially over
         * Wi-Fi. Keep waiting for the original transaction; an empty cache is
         * not a terminal PENDING result and must not unlock/report failure. */
        for(unsigned i=0;i<CC_TXN_SLOTS;i++) {
            const cc_txn_t *t=&s_txn[i];
            if(t->used && t->owner==owner && t->app_seq==f->seq &&
               t->req_type==type && t->hash==hash &&
               (t->state==CC_TXN_QUEUED || t->state==CC_TXN_INFLIGHT)) {
                s_stats.app_replays++;
                return true;
            }
        }
        /* Same SEQ + same payload: never re-execute, replay the stored result. */
        uint8_t status = CC_ACK_OK;
        uint8_t res_type = 0;
        const uint8_t *res = NULL;
        uint16_t res_len = 0;
        if (cc_rx_dedup_get(&s_dedup, owner, type, f->seq, hash, &status, &res_type, &res,
                            &res_len)) {
            s_stats.app_replays++;
            replay_cached(app_id, f, status, res_type, res, res_len);
            return true;
        }
    } else if (verdict == CC_RXC_BAD_PAYLOAD) {
        /* Same SEQ + different payload -> BAD_PAYLOAD (status 3). */
        s_stats.app_bad_payload++;
        respond_local(app_id, f, CC_ACK_BAD_PAYLOAD, NULL, 0, "BAD_PAYLOAD");
        return true;
    }

    /* New request: the forward (half window) check comes after the cache, and
     * only a control/query frame that is not a valid cached transaction can be
     * rejected as STALE_SEQ. Audio and the FPGA's own push frames are relayed
     * without borrowing the App request window. */
    cc_app_session_t *sess = session;
    if (cc_ack_required(type) || type == CC_T_PARAM_GET || type == CC_T_PARAM_SET || type == CC_T_CHALLENGE_GET) {
        if (sess) {
            const char *win = cc_seq_window(&sess->last_seq, &sess->have, f->seq,
                                            &s_stats.seq_dropped);
            if (strcmp(win, "stale") == 0) {
                s_stats.app_stale++;
                respond_local(app_id, f, CC_ACK_STALE_SEQ, NULL, 0, "STALE_SEQ");
                return true;
            }
        }
    }

    /* A command that failed validation was never executed: it gets no cache
     * entry, so a corrected retry with a fresh SEQ is judged on its merits. */
    if (type == CC_T_STATUS_REQ) {
        /* While the FPGA is answering, the request is proxied: only the FPGA
         * knows score_loaded / keymap_rev / its firmware revision. The ESP's
         * local subset is the link-down fallback (U1 §4/§5). */
        if (!s_link_up) {
            s_stats.app_link_down++;
            handle_status_req(app_id, session, f, hash, true);
            return true;
        }
    }

    if (type == CC_T_CHALLENGE_GET &&
        (f->len != 4 || f->payload[0] > 1 || f->payload[1] > 15 ||
         (f->payload[0] == 0 && (f->payload[1] || f->payload[2] || f->payload[3])))) {
        s_stats.app_bad_payload++;
        respond_local(app_id, f, CC_ACK_BAD_PAYLOAD, NULL, 0, "BAD_PAYLOAD");
        return true;
    }
    if (type == CC_T_PARAM_SET || type == CC_T_PARAM_GET) {
        if (!f->len || (type == CC_T_PARAM_SET && f->len < 5)) {
            s_stats.app_bad_payload++;
            respond_local(app_id, f, CC_ACK_BAD_PAYLOAD, NULL, 0, "BAD_PAYLOAD");
            return true;
        }
        const cc_param_row_t *row = cc_param_find(f->payload[0]);
        if (!row || row->owner == CC_PARAM_OWNER_ESP) {
            handle_param(app_id, session, f, hash, true);
            return true;
        }
        /* FPGA/A/B values belong to the live device, not the ESP's local
         * implementation table. Use the existing UART transaction, ACK and
         * readback path; the FPGA decides support, bounds and read-only status.
         * A disconnected FPGA falls through to the honest PENDING response. */
    }

    if (force_no_ack(type)) {
        s_stats.app_unsupported++;
        respond_local(app_id, f, CC_ACK_UNSUPPORTED, NULL, 0, "UNSUPPORTED");
        return true;
    }

    /* No link, no proxy: the FPGA cannot have executed anything, so answering
     * now is both faster and more honest than queueing a frame that no peer will
     * read and then reporting a timeout 150 ms later (U1 §1). */
    if (!s_link_up) {
        s_stats.app_link_down++;
        respond_local(app_id, f, CC_ACK_PENDING, NULL, 0, "PENDING (link down)");
        return true;
    }

    /* Allocate the UART SEQ now: a retry of this request must reuse it. */
    /* Telemetry owns no backlog: recording and already queued controls take
     * priority, and at most the current 16-byte challenge answer is awaited. */
    if (type == CC_T_CHALLENGE_GET &&
        (cc_rec_active() || txn_find_inflight() >= 0 || s_txq_count != 0)) {
        s_stats.app_busy++;
        respond_local(app_id, f, CC_ACK_BUSY, NULL, 0, "BUSY (telemetry deferred)");
        return true;
    }
    int slot = txn_free_slot();
    if (slot < 0) {
        s_stats.app_busy++;
        respond_local(app_id, f, CC_ACK_BUSY, NULL, 0, "BUSY");
        return true;
    }
    cc_txn_t *t = &s_txn[slot];
    txn_clear(t);
    t->used = true;
    t->state = CC_TXN_QUEUED;
    t->app_id = app_id;
    t->app_seq = f->seq;
    t->owner = owner;
    t->req_type = type;
    t->hash = hash;
    t->req_len = f->len;
    if (f->len) {
        memcpy(t->req, f->payload, f->len);
    }
    t->uart_seq = s_uart_seq++;
    /* Cache the accepted identity now, so a retry that arrives while the request
     * is still in flight is answered without a second execution (U1 §3). The
     * stored result stays empty (=> PENDING) until the FPGA answers. */
    cc_rx_dedup_record(&s_dedup, owner, type, f->seq, hash, CC_ACK_PENDING);
    txq_push_txn((uint8_t)slot, false);
    return true;
}

void cc_link_app_session_open(cc_app_session_t *session)
{
    if (!session) {
        return;
    }
    /* Capture the generation this struct carried from the previous connection
     * before it is cleared. */
    lock();
    uint16_t old_gen = session->gen;
    memset(session, 0, sizeof(*session));
    if (old_gen) {
        /* U1 §1: a reconnecting client starts a new session, so everything the
         * previous connection cached for it must be unreachable immediately. */
        cc_rx_dedup_drop_owner(&s_dedup, old_gen);
        /* A UART request may already be transmitting while the lock is
         * released. Let it finish, but detach its closed recipient. Reusing a
         * socket/BLE app_id must never deliver that old response to a new UI. */
        for(unsigned i=0;i<CC_TXN_SLOTS;i++)
            if(s_txn[i].used && s_txn[i].owner==old_gen)s_txn[i].app_id=0;
    }
    if (++s_app_gen == 0) {
        /* 16 bit wrap: no generation is ever reused while an old entry lives. */
        cc_rx_dedup_reset(&s_dedup);
        s_app_gen = 1;
    }
    session->gen = s_app_gen;
    unlock();
    ESP_LOGI(TAG, "App session opened: generation %u (receive cache is per session)",
             (unsigned)session->gen);
}

void cc_link_recording_consumers(bool available)
{
    lock();s_record_consumers_known=true;s_record_consumers=available;
    if(available)s_orphan_stop_at=0;
    unlock();
}

void cc_link_on_app_frame(cc_app_id_t app_id, cc_app_session_t *session, const uint8_t *raw,
                          size_t len)
{
    if (!cc_wire_valid(raw,len)) {
        return;
    }
    lock();
    s_stats.app_frames_in++;
    // Every WS message / reassembled BLE value is one complete frame. Do not
    // retain one client's partial prefix for a different client's next call.
    cc_parser_init(&s_parser_app);
    cc_parser_feed(&s_parser_app, raw, len);
    cc_frame_t f;
    while (cc_parser_next(&s_parser_app, &f)) {
        /* The forward window lives in the per-client session handed in by the
         * caller (cc_net.c), so two Apps cannot corrupt each other's SEQ state. */
        bool consumed = app_frame_consumed(app_id, session, &f);
        if (!consumed) {
            ESP_LOGW(TAG, "App frame %s was not consumed", cc_type_name(f.type));
        }
    }
    unlock();
}

/* ------------------------------------------------------------- RX / TX task */

static void cc_link_deliver_fpga_frame(const cc_frame_t *f)
{
    uint8_t raw[CC_MAX_FRAME];
    size_t raw_len = cc_build(raw, f->type, f->seq, f->payload, f->len, f->ack_requested);
    cc_link_on_fpga_frame(f, raw, raw_len);
}

static void cc_link_rx_task(void *arg)
{
    uint8_t buf[512];
    cc_frame_t f;
    for (;;) {
        int n = uart_read_bytes(CC_UART, buf, sizeof(buf), pdMS_TO_TICKS(20));
        if (n > 0) {
            lock();
            s_stats.rx_bytes += (uint32_t)n;
            cc_parser_feed(&s_parser, buf, (size_t)n);
            while (cc_parser_next(&s_parser, &f)) {
                cc_link_deliver_fpga_frame(&f);
            }
            unlock();
        }
        cc_link_poll();
    }
}

/* All UART TX happens here. drain_tx() releases the link lock around the
 * blocking UART write, so a long CTS pause never holds up the RX task. */
static void cc_link_tx_task(void *arg)
{
    for (;;) {
        lock();
        drain_tx();
        unlock();
        vTaskDelay(pdMS_TO_TICKS(2));
    }
}

void cc_link_set_sink(cc_link_sink_t sink, void *ctx)
{
    s_sink = sink;
    s_sink_ctx = ctx;
}

void cc_link_set_app_sink(cc_link_app_sink_t sink, void *ctx)
{
    s_app_sink = sink;
    s_app_sink_ctx = ctx;
}

const cc_link_stats_t *cc_link_stats(void) { return &s_stats; }

bool cc_link_up(void) { return s_link_up; }

uint32_t cc_link_baud(void) { return CCOMM_UART_BAUD; }

const char *cc_link_pin_note(void)
{
    return "RX=4<-FPGA K2 (J3-1), TX=5->FPGA K1 (J3-2), CTS=6<-FPGA L1 (J3-3) low=allow "
           "send/high=pause, RTS=7->FPGA L2 (J3-4) low=we can receive";
}

/* Response builder used by the link for locally generated answers. */
size_t cc_link_build_response(const cc_frame_t *req, uint8_t status, const uint8_t *value,
                              size_t value_len, bool *ok_out, uint8_t *out, size_t out_max)
{
    uint8_t type = (uint8_t)(req->type & 0x7Fu);
    bool query = (type == CC_T_PARAM_GET || type == CC_T_KEYMAP_GET ||
                  type == CC_T_STATS_REQ || type == CC_T_CHALLENGE_GET);
    size_t n;
    if (query) {
        /* "the response type the current request expects"; PARAM results carry
         * id/status/value (6 B) exactly as U1 §4 defines. */
        uint8_t payload[16] = {0};
        size_t plen = 0;
        if (type == CC_T_CHALLENGE_GET) {
            payload[0] = status;
            payload[1] = req->len >= 2 ? req->payload[1] : 0;
            if (req->len == 4) memcpy(payload + 2, req->payload + 2, 2);
            plen = 16;
        } else if (type == CC_T_PARAM_GET) {
            payload[0] = req->len ? req->payload[0] : 0;
            payload[1] = status;
            for (size_t i = 0; i < 4; i++) {
                payload[2 + i] = (value && i < value_len) ? value[i] : 0;
            }
            plen = 6;
        } else if (type == CC_T_KEYMAP_GET) {
            payload[0] = status;
            plen = 1 + (value_len > 7 ? 7 : value_len);
            if (value) {
                memcpy(payload + 1, value, plen - 1);
            }
        } else {
            payload[0] = status;
            plen = 1 + (value_len > 7 ? 7 : value_len);
            if (value) {
                memcpy(payload + 1, value, plen - 1);
            }
        }
        uint8_t resp_type = CC_T_PARAM_RSP;
        if (type == CC_T_KEYMAP_GET) {
            resp_type = CC_T_KEYMAP_RSP;
        } else if (type == CC_T_STATS_REQ) {
            resp_type = CC_T_STATS_RSP;
        } else if (type == CC_T_CHALLENGE_GET) {
            resp_type = CC_T_CHALLENGE_RSP;
        }
        n = cc_build(out, resp_type, req->seq, payload, (uint16_t)plen, false);
    } else {
        /* Command: the answer is an ACK (or NACK) naming the request SEQ. */
        uint8_t payload[3] = {(uint8_t)(req->seq & 0xFF), (uint8_t)(req->seq >> 8), status};
        uint8_t resp_type = (status == CC_ACK_OK) ? CC_T_ACK : CC_T_NACK;
        n = cc_build(out, resp_type, req->seq, payload, sizeof(payload), false);
    }
    if (n > out_max) {
        if (ok_out) {
            *ok_out = false;
        }
        return 0;
    }
    if (ok_out) {
        *ok_out = true;
    }
    return n;
}

void cc_link_init(void)
{
    cc_parser_init(&s_parser);
    cc_parser_init(&s_parser_app);
    cc_rx_dedup_reset(&s_dedup);
    memset(&s_stats, 0, sizeof(s_stats));
    memset(s_txn, 0, sizeof(s_txn));
    memset(s_txq, 0, sizeof(s_txq));
    s_txq_head = 0;
    s_txq_count = 0;
    s_link_up = false;
    memset(&s_tx_out, 0, sizeof(s_tx_out));
    s_hs = HS_IDLE;
    s_hs_tries = 0;
    s_hs_acked = false;
    s_hs_dev_seen = false;
    s_hs_busy = false;
    s_tx_active = false;
    s_app_gen = 0;
    s_tx_paused_ms = 0;
    s_tx_pause_active = false;
    s_uart_seq = 0;
    s_have_fpga_seq = false;
    s_last_fpga_seq = 0;
    s_record_consumers_known=false;s_record_consumers=false;s_orphan_stop_at=0;
    s_boot_tick = xTaskGetTickCount();
    s_hs_reinit_tick = s_boot_tick;
    s_lock = xSemaphoreCreateRecursiveMutex();
    ESP_ERROR_CHECK(s_lock ? ESP_OK : ESP_ERR_NO_MEM);

    const uart_config_t cfg = {
        .baud_rate = CCOMM_UART_BAUD,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE, /* enabled only after the handshake */
        .rx_flow_ctrl_thresh = CC_UART_RX_THRESH,
        .source_clk = UART_SCLK_DEFAULT,
    };
    ESP_ERROR_CHECK(uart_driver_install(CC_UART, CC_RX_BUF_BYTES, CC_TX_BUF_BYTES, 0, NULL,
                                        0));
    ESP_ERROR_CHECK(uart_param_config(CC_UART, &cfg));
    /* Pins are attached here only to arm RX/TX; RTS/CTS stay with the GPIO
     * matrix until the handshake matches (hardware flow control is enabled in
     * cc_link_open()). */
    ESP_ERROR_CHECK(uart_set_pin(CC_UART, CCOMM_PIN_TX, CCOMM_PIN_RX, UART_PIN_NO_CHANGE,
                                 UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE));

    /* RTS low = "we can receive" (U1 §1). Asserted here, after the RX buffer
     * exists and before the first HELLO; the UART peripheral takes the pins over
     * in cc_link_open() once the handshake matches. */
    gpio_config_t rts_cfg = {
        .pin_bit_mask = 1ULL << CCOMM_PIN_RTS,
        .mode = GPIO_MODE_OUTPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&rts_cfg));
    ESP_ERROR_CHECK(gpio_set_level((gpio_num_t)CCOMM_PIN_RTS, 0));
    /* CTS (FPGA ready_n) is only sampled, never driven. */
    gpio_config_t cts_cfg = {
        .pin_bit_mask = 1ULL << CCOMM_PIN_CTS,
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_DISABLE,
        .pull_down_en = GPIO_PULLDOWN_DISABLE,
        .intr_type = GPIO_INTR_DISABLE,
    };
    ESP_ERROR_CHECK(gpio_config(&cts_cfg));

    xTaskCreate(cc_link_rx_task, "cc_link_rx", 4096, NULL, 12, NULL);
    xTaskCreate(cc_link_tx_task, "cc_link_tx", 4096, NULL, 11, NULL);

    /* U1 §1: ESP sends HELLO first, it never waits for an FPGA frame. */
    lock();
    handshake_begin();
    unlock();

    ESP_LOGI(TAG, "UART%d %u 8N1, RX ready and RTS low: %s", (int)CC_UART,
             (unsigned)cc_link_baud(), cc_link_pin_note());
}
