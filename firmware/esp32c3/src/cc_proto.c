#include "cc_proto.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

uint16_t cc_crc16(const uint8_t *data, size_t n)
{
    uint16_t crc = 0xFFFF;
    for (size_t i = 0; i < n; i++) {
        crc ^= (uint16_t)data[i] << 8;
        for (int b = 0; b < 8; b++) {
            crc = (crc & 0x8000u) ? (uint16_t)((crc << 1) ^ 0x1021) : (uint16_t)(crc << 1);
        }
    }
    return crc;
}

uint16_t cc_rd_u16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

uint32_t cc_rd_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

void cc_wr_u16(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)(v >> 8);
}

void cc_wr_u32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
    p[2] = (uint8_t)((v >> 16) & 0xFF);
    p[3] = (uint8_t)((v >> 24) & 0xFF);
}

/* STATUS TLV writer (U1 §4): the settled record is `u8 tag, u8 len, len bytes
 * little-endian value` (docs/handoff/communication/接口候选.md §4.2, repeated
 * until the payload ends). Returns the number of bytes written. The length byte
 * is what makes U1 §4's "未知 tag 跳过" implementable: a receiver walks len to
 * step over a tag it does not know. The reference
 * (sim/c_comm/c_comm_proto.py pack_tlv/parse_tlvs, frozen as `status_tlv.body`
 * in docs/handoff/communication/vectors_candidate.json), the App
 * (app/c_comm.js parseStatusTlvs) and this firmware all agree on this form as of
 * 2026-10-15. */
size_t cc_tlv_u8(uint8_t *dst, uint8_t tag, uint8_t v)
{
    dst[0] = tag;
    dst[1] = 1;
    dst[2] = v;
    return 3;
}

size_t cc_tlv_u32(uint8_t *dst, uint8_t tag, uint32_t v)
{
    dst[0] = tag;
    dst[1] = 4;
    cc_wr_u32(dst + 2, v);
    return 6;
}

size_t cc_tlv_u16(uint8_t *dst, uint8_t tag, uint16_t v)
{
    dst[0] = tag;
    dst[1] = 2;
    cc_wr_u16(dst + 2, v);
    return 4;
}

/* U1 §6: usable payload per BLE fragment = ATT_MTU - 3 (ATT overhead) - 3
 * (0xB7/index/total header). Clamped to at least 1 byte so a pathologically
 * small negotiated MTU cannot produce a zero-length fragment or a division by
 * zero in cc_ble_frag_count(). */
uint16_t cc_ble_frag_payload(uint16_t att_mtu)
{
    if (att_mtu <= (uint16_t)(CC_BLE_ATT_HDR + CC_BLE_FRAG_HDR)) {
        return 1;
    }
    return (uint16_t)(att_mtu - CC_BLE_ATT_HDR - CC_BLE_FRAG_HDR);
}

uint16_t cc_ble_frag_count(uint16_t att_mtu, uint16_t payload_len)
{
    uint16_t per = cc_ble_frag_payload(att_mtu);
    if (payload_len == 0) {
        return 1; /* one header-only fragment terminates the transfer */
    }
    return (uint16_t)((payload_len + per - 1) / per);
}

/* U1 §3: KEYMAP_SET, PARAM_SET, SCORE_BEGIN/CHUNK/END/CTRL/ABORT, REC_CTRL,
 * LOOPBACK_CTRL and HELLO require an ACK. Everything the FPGA pushes
 * (ACK/NACK/HELLO_ACK/PONG/STATUS/parameter responses/AUDIO_DATA/AUDIO_GAP)
 * must not, so no ACK-of-ACK loop can start. SCORE_CHUNK is newly included in
 * U1 because losing one block would otherwise force a whole re-upload. */
bool cc_ack_required(uint8_t type)
{
    switch (type & 0x7Fu) {
    case CC_T_HELLO:
    case CC_T_KEYMAP_SET:
    case CC_T_PARAM_SET:
    case CC_T_SCORE_BEGIN:
    case CC_T_SCORE_CHUNK:
    case CC_T_SCORE_END:
    case CC_T_SCORE_CTRL:
    case CC_T_SCORE_ABORT:
    case CC_T_REC_CTRL:
    case CC_T_LOOPBACK_CTRL:
        return true;
    default:
        return false;
    }
}

const char *cc_type_name(uint8_t type)
{
    switch (type & 0x7Fu) {
    case CC_T_PING: return "PING";
    case CC_T_PONG: return "PONG";
    case CC_T_ACK: return "ACK";
    case CC_T_NACK: return "NACK";
    case CC_T_HELLO: return "HELLO";
    case CC_T_HELLO_ACK: return "HELLO_ACK";
    case CC_T_STATUS_REQ: return "STATUS_REQ";
    case CC_T_STATUS: return "STATUS";
    case CC_T_LOG: return "LOG";
    case CC_T_ERROR: return "ERROR";
    case CC_T_KEYMAP_SET: return "KEYMAP_SET";
    case CC_T_KEYMAP_GET: return "KEYMAP_GET";
    case CC_T_KEYMAP_RSP: return "KEYMAP_RSP";
    case CC_T_PARAM_SET: return "PARAM_SET";
    case CC_T_PARAM_GET: return "PARAM_GET";
    case CC_T_PARAM_RSP: return "PARAM_RSP";
    case CC_T_PARAM_RESULT: return "PARAM_RESULT";
    case CC_T_SCORE_BEGIN: return "SCORE_BEGIN";
    case CC_T_SCORE_CHUNK: return "SCORE_CHUNK";
    case CC_T_SCORE_END: return "SCORE_END";
    case CC_T_SCORE_CTRL: return "SCORE_CTRL";
    case CC_T_SCORE_STATUS: return "SCORE_STATUS";
    case CC_T_SCORE_ABORT: return "SCORE_ABORT";
    case CC_T_CHALLENGE_GET: return "CHALLENGE_GET";
    case CC_T_CHALLENGE_RSP: return "CHALLENGE_RSP";
    case CC_T_REC_CTRL: return "REC_CTRL";
    case CC_T_REC_STATUS: return "REC_STATUS";
    case CC_T_AUDIO_DATA: return "AUDIO_DATA";
    case CC_T_AUDIO_GAP: return "AUDIO_GAP";
    case CC_T_WAV_INFO: return "WAV_INFO";
    case CC_T_LOOPBACK_CTRL: return "LOOPBACK_CTRL";
    case CC_T_LOOPBACK_DATA: return "LOOPBACK_DATA";
    case CC_T_STATS_REQ: return "STATS_REQ";
    case CC_T_STATS_RSP: return "STATS_RSP";
    default: return "UNKNOWN";
    }
}

size_t cc_build(uint8_t *dst, uint8_t type, uint16_t seq, const uint8_t *payload,
                uint16_t len, bool ack_requested)
{
    /* POST03 challenge responses are response-only, including callers that
     * accidentally pass the request's ACK flag through. */
    if ((type & 0x7Fu) == CC_T_CHALLENGE_RSP) ack_requested = false;
    if (len > CC_MAX_PAYLOAD) {
        len = CC_MAX_PAYLOAD;
    }
    dst[0] = CC_SOF0;
    dst[1] = CC_SOF1;
    dst[2] = CC_VER;
    dst[3] = (uint8_t)((type & 0x7Fu) | (ack_requested ? CC_ACK_FLAG : 0));
    cc_wr_u16(dst + 4, seq);
    cc_wr_u16(dst + 6, len);
    if (len && payload) {
        memcpy(dst + CC_HEADER_LEN, payload, len);
    }
    uint16_t crc = cc_crc16(dst + 2, (size_t)CC_HEADER_LEN - 2 + len);
    cc_wr_u16(dst + CC_HEADER_LEN + len, crc);
    return (size_t)CC_HEADER_LEN + len + CC_CRC_LEN;
}

void cc_parser_init(cc_parser_t *p) { memset(p, 0, sizeof(*p)); }

void cc_parser_feed(cc_parser_t *p, const uint8_t *data, size_t n)
{
    p->bytes_in += (uint32_t)n;
    if (n > sizeof(p->buf) - p->len) {
        /* Keep the newest bytes: a half-received frame older than a full
         * buffer is already unusable. Count the loss instead of hiding it. */
        size_t keep = sizeof(p->buf) / 2;
        if (p->len > keep) {
            memmove(p->buf, p->buf + p->len - keep, keep);
            p->len = keep;
        }
        if (n > sizeof(p->buf) - p->len) {
            p->overflow_drops += (uint32_t)(n - (sizeof(p->buf) - p->len));
            data += n - (sizeof(p->buf) - p->len);
            n = sizeof(p->buf) - p->len;
        }
    }
    memcpy(p->buf + p->len, data, n);
    p->len += n;
    /* New bytes arrived: this is progress, so the incomplete-frame timer
     * restarts even when the buffer still holds a partial candidate. */
    p->progress++;
}

static void cc_parser_compact(cc_parser_t *p, size_t drop)
{
    if (drop >= p->len) {
        p->len = 0;
        return;
    }
    memmove(p->buf, p->buf + drop, p->len - drop);
    p->len -= drop;
}

/* Mark the position of the oldest byte still waiting for a complete frame.
 * The frame layer stays free of RTOS time, so the start instant is not known
 * here: cc_parser_poll_timeout() stamps pend_ms on its first pass. */
static void cc_parser_mark_pending(cc_parser_t *p)
{
    if (!p->pend_armed) {
        p->pend_armed = true;
        p->pend_ms = 0;
        p->pend_poll = p->progress;
    }
}

static void cc_parser_clear_pending(cc_parser_t *p)
{
    p->pend_armed = false;
    p->pend_ms = 0;
}

bool cc_parser_poll_timeout(cc_parser_t *p, uint32_t now_ms, bool backpressuring)
{
    if (!p->pend_armed) {
        return false;
    }
    uint32_t stamp = now_ms ? now_ms : 1u;
    if (backpressuring) {
        /* Local backpressure (our own RTS towards the peer): the peer is
         * allowed to be slow, so the timer is suspended (U1 §2). Restart it
         * from now when the pause ends. */
        p->pend_ms = stamp;
        p->pend_poll = p->progress;
        return false;
    }
    if (p->pend_ms == 0) {
        /* First observation of the stalled candidate: start the 100 ms budget
         * here, not from whenever the candidate happened to be fed. */
        p->pend_ms = stamp;
        p->pend_poll = p->progress;
    }
    /* The frame layer stays free of RTOS time: the deadline is measured in UART
     * RX task passes (CC_POLL_PERIOD_MS each), which the caller drives. */
    uint32_t polls = p->progress - p->pend_poll;
    bool overdue = (now_ms >= p->pend_ms) &&
                   (now_ms - p->pend_ms > CC_INCOMPLETE_FRAME_MS);
    if ((polls * CC_POLL_PERIOD_MS) <= CC_INCOMPLETE_FRAME_MS && !overdue) {
        return false;
    }
    /* U1 §2: give up on the stuck prefix only - drop the failed SOF (two bytes)
     * and rescan from the next SOF so that a complete frame sitting behind it
     * is still delivered. The buffer is never cleared wholesale. */
    p->incomplete_timeouts++;
    p->resync_bytes += (p->len >= 2) ? 2u : (uint32_t)p->len;
    cc_parser_compact(p, (p->len >= 2) ? 2u : p->len);
    cc_parser_clear_pending(p);
    return true;
}

bool cc_parser_next(cc_parser_t *p, cc_frame_t *out)
{
    for (;;) {
        if (p->len < 2) {
            cc_parser_clear_pending(p);
            return false;
        }
        if (p->buf[0] != CC_SOF0 || p->buf[1] != CC_SOF1) {
            /* Resync on the SOF. A trailing 0xA5 may be half of a split SOF. */
            size_t pos = 0;
            for (size_t i = 1; i < p->len; i++) {
                if (p->buf[i] == CC_SOF0 &&
                    (i + 1 < p->len ? p->buf[i + 1] == CC_SOF1 : true)) {
                    pos = i;
                    break;
                }
            }
            if (pos == 0) {
                size_t keep = (p->buf[p->len - 1] == CC_SOF0) ? 1 : 0;
                p->resync_bytes += (uint32_t)(p->len - keep);
                cc_parser_compact(p, p->len - keep);
                cc_parser_clear_pending(p);
                return false;
            }
            p->resync_bytes += (uint32_t)pos;
            cc_parser_compact(p, pos);
            cc_parser_clear_pending(p);
            continue;
        }
        if (p->len < CC_HEADER_LEN) {
            cc_parser_mark_pending(p);
            return false;
        }
        uint8_t ver = p->buf[2];
        uint8_t wire_type = p->buf[3];
        uint16_t seq = cc_rd_u16(p->buf + 4);
        uint16_t plen = cc_rd_u16(p->buf + 6);
        if (ver != CC_VER || plen > CC_MAX_PAYLOAD) {
            p->bad_header++;
            cc_parser_compact(p, 2);
            cc_parser_clear_pending(p);
            continue;
        }
        size_t total = (size_t)CC_HEADER_LEN + plen + CC_CRC_LEN;
        if (p->len < total) {
            cc_parser_mark_pending(p);
            return false;
        }
        uint16_t crc_rx = cc_rd_u16(p->buf + CC_HEADER_LEN + plen);
        if (crc_rx != cc_crc16(p->buf + 2, (size_t)CC_HEADER_LEN - 2 + plen)) {
            /* U1 §2: a CRC failure costs exactly the two SOF bytes, never the
             * good frames that follow. */
            p->crc_error++;
            cc_parser_compact(p, 2);
            cc_parser_clear_pending(p);
            continue;
        }
        out->type = (uint8_t)(wire_type & 0x7Fu);
        out->seq = seq;
        out->len = plen;
        out->ack_requested = (wire_type & CC_ACK_FLAG) != 0;
        if (plen) {
            memcpy(out->payload, p->buf + CC_HEADER_LEN, plen);
        }
        p->frames_ok++;
        cc_parser_compact(p, total);
        cc_parser_clear_pending(p);
        return true;
    }
}

const char *cc_seq_window(uint16_t *last, bool *have, uint16_t seq, uint32_t *dropped)
{
    if (!*have) {
        *last = (uint16_t)(seq - 1);
        *have = true;
    }
    uint16_t expected = (uint16_t)(*last + 1);
    if (seq == expected) {
        *last = seq;
        return "ok";
    }
    if (seq == *last) {
        return "duplicate";
    }
    uint16_t delta = (uint16_t)(seq - expected);
    if (delta < 32768u) {
        if (dropped) {
            *dropped += delta;
        }
        *last = seq;
        return "gap";
    }
    return "stale";
}

uint16_t cc_frame_hash(uint8_t type, const uint8_t *payload, uint16_t len)
{
    uint32_t h = 2166136261u ^ (uint32_t)(type & 0x7Fu);
    for (uint16_t i = 0; i < len; i++) {
        h ^= payload[i];
        h = (h * 16777619u) & 0xFFFFFFFFu;
    }
    h ^= h >> 16;
    return (uint16_t)(h & 0xFFFFu);
}

void cc_rx_dedup_reset(cc_rx_dedup_t *d) { memset(d, 0, sizeof(*d)); }

void cc_rx_dedup_drop_owner(cc_rx_dedup_t *d, uint16_t owner)
{
    for (int i = 0; i < CC_RX_DEDUP_SLOTS; i++) {
        cc_rx_cache_t *e = &d->slot[i];
        if (e->valid && e->owner == owner) {
            e->valid = false;
            e->res_len = 0;
        }
    }
}

int cc_rx_dedup_check(cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                      uint16_t hash)
{
    for (int i = 0; i < CC_RX_DEDUP_SLOTS; i++) {
        cc_rx_cache_t *e = &d->slot[i];
        if (!e->valid || e->owner != owner || e->seq != seq ||
            e->type != (uint8_t)(type & 0x7Fu)) {
            continue;
        }
        /* U1 §3: valid only in the current session and within 32767 newly
         * received frames of the original acceptance, so a 65536 SEQ wrap
         * cannot replay an old command. */
        uint32_t age = d->frames - e->gen;
        if (age > CC_RX_DEDUP_WINDOW) {
            e->valid = false;
            d->expired++;
            continue;
        }
        if (e->hash == hash) {
            d->hits++;
            return CC_RXC_REPLAY;
        }
        d->payload_mismatch++;
        return CC_RXC_BAD_PAYLOAD;
    }
    return CC_RXC_NEW;
}

static cc_rx_cache_t *dedup_find(cc_rx_dedup_t *d, uint16_t owner, uint8_t type,
                                 uint16_t seq, bool fresh_only)
{
    cc_rx_cache_t *best = NULL;
    for (int i = 0; i < CC_RX_DEDUP_SLOTS; i++) {
        cc_rx_cache_t *e = &d->slot[i];
        if (!e->valid || e->owner != owner || e->seq != seq ||
            e->type != (uint8_t)(type & 0x7Fu)) {
            continue;
        }
        if (fresh_only && (d->frames - e->gen) > CC_RX_DEDUP_WINDOW) {
            continue;
        }
        if (!best || e->gen > best->gen) {
            best = e;
        }
    }
    return best;
}

void cc_rx_dedup_record(cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                        uint16_t hash, uint8_t status)
{
    cc_rx_cache_t *existing = dedup_find(d, owner, type, seq, true);
    if (existing && existing->hash == hash) {
        /* Completion updates the accepted transaction, it is not a second
         * request. A second cache slot would leave an older PENDING hit first. */
        existing->status = status;
        return;
    }
    d->frames++;
    int slot = -1;
    for (int i = 0; i < CC_RX_DEDUP_SLOTS; i++) {
        if (!d->slot[i].valid) {
            slot = i;
            break;
        }
    }
    if (slot < 0) {
        slot = (int)(d->next++ % CC_RX_DEDUP_SLOTS);
    }
    cc_rx_cache_t *e = &d->slot[slot];
    e->valid = true;
    e->seq = seq;
    e->type = (uint8_t)(type & 0x7Fu);
    e->owner = owner;
    e->gen = d->frames;
    e->status = status;
    e->hash = hash;
    e->res_type = 0;
    e->res_len = 0;
}

bool cc_rx_dedup_set_result(cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                            uint8_t res_type, const uint8_t *res, uint16_t res_len)
{
    cc_rx_cache_t *e = dedup_find(d, owner, type, seq, true);
    if (!e) {
        return false;
    }
    if (res_len > CC_RX_RESULT_MAX) {
        res_len = CC_RX_RESULT_MAX;
    }
    if (res_len && res) {
        memcpy(e->res, res, res_len);
    }
    e->res_type = (uint8_t)(res_type & 0x7Fu);
    e->res_len = res_len;
    return true;
}

bool cc_rx_dedup_get(const cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                     uint16_t hash, uint8_t *status, uint8_t *res_type,
                     const uint8_t **res, uint16_t *res_len)
{
    for (int i = 0; i < CC_RX_DEDUP_SLOTS; i++) {
        const cc_rx_cache_t *e = &d->slot[i];
        if (!e->valid || e->owner != owner || e->seq != seq ||
            e->type != (uint8_t)(type & 0x7Fu) || e->hash != hash) {
            continue;
        }
        if ((d->frames - e->gen) > CC_RX_DEDUP_WINDOW) {
            continue;
        }
        if (status) {
            *status = e->status;
        }
        if (res_type) {
            *res_type = e->res_type;
        }
        if (res) {
            *res = e->res;
        }
        if (res_len) {
            *res_len = e->res_len;
        }
        return true;
    }
    return false;
}

/* ---------------------------------------------------------------- selftest */

static int selftest_fail;
static int selftest_pass;

static void expect_bytes(const char *what, const uint8_t *got, size_t got_len,
                         const uint8_t *want, size_t want_len)
{
    if (got_len == want_len && memcmp(got, want, want_len) == 0) {
        selftest_pass++;
        return;
    }
    selftest_fail++;
    printf("  FAIL %s: got ", what);
    for (size_t i = 0; i < got_len; i++) {
        printf("%02x", got[i]);
    }
    printf(" want ");
    for (size_t i = 0; i < want_len; i++) {
        printf("%02x", want[i]);
    }
    printf("\n");
}

static size_t hex2bin(const char *hex, uint8_t *out)
{
    size_t n = 0;
    while (hex[0] && hex[1]) {
        unsigned v = 0;
        sscanf(hex, "%2x", &v);
        out[n++] = (uint8_t)v;
        hex += 2;
    }
    return n;
}

static void check(const char *what, bool ok)
{
    if (ok) {
        selftest_pass++;
    } else {
        selftest_fail++;
        printf("  FAIL %s\n", what);
    }
}

int cc_selftest(void)
{
    selftest_fail = 0;
    selftest_pass = 0;

    check("crc16 check value", cc_crc16((const uint8_t *)"123456789", 9) == 0x29B1);

    uint8_t buf[CC_MAX_FRAME];

    /* PING seq=1 payload 44332211 */
    {
        uint8_t payload[4] = {0x44, 0x33, 0x22, 0x11};
        size_t n = cc_build(buf, CC_T_PING, 1, payload, 4, false);
        uint8_t want[64];
        size_t wn = hex2bin("a55a01010100040044332211217e", want);
        expect_bytes("PING", buf, n, want, wn);
    }

    /* KEYMAP_SET seq=258, C major, rev 1 (ack requested) */
    {
        uint8_t payload[9] = {60, 62, 64, 65, 67, 69, 71, 72, 1};
        size_t n = cc_build(buf, CC_T_KEYMAP_SET, 258, payload, 9, true);
        uint8_t want[64];
        size_t wn = hex2bin("a55a01a0020109003c3e404143454748016393", want);
        expect_bytes("KEYMAP_SET", buf, n, want, wn);
    }

    /* ACK seq=259 acking 258 with OK */
    {
        uint8_t payload[3] = {0x02, 0x01, 0x00};
        size_t n = cc_build(buf, CC_T_ACK, 259, payload, 3, false);
        uint8_t want[64];
        size_t wn = hex2bin("a55a0103030103000201008515", want);
        expect_bytes("ACK", buf, n, want, wn);
    }

    /* AUDIO_DATA seq=7, 6 samples, exactly the frozen cross-implementation
     * vector (docs/handoff/communication/vectors_candidate.json: first sample
     * index 96000, not 375 - the CRC only matches the payload that was
     * actually frozen). */
    {
        uint8_t payload[20];
        cc_wr_u32(payload, 7);
        cc_wr_u32(payload + 4, 96000);
        const int16_t samples[6] = {0, 100, -100, 32767, -32768, 0};
        memcpy(payload + 8, samples, sizeof(samples));
        size_t n = cc_build(buf, CC_T_AUDIO_DATA, 7, payload, 20, false);
        uint8_t want[64];
        size_t wn = hex2bin("a55a0162070014000700000000770100000064009cffff7f00800000e227", want);
        expect_bytes("AUDIO_DATA", buf, n, want, wn);
    }

    /* Split delivery: same frame one byte at a time must decode identically. */
    {
        uint8_t payload[9] = {60, 62, 64, 65, 67, 69, 71, 72, 1};
        size_t n = cc_build(buf, CC_T_KEYMAP_SET, 258, payload, 9, true);
        cc_parser_t parser;
        cc_parser_init(&parser);
        cc_frame_t f;
        int got = 0;
        for (size_t i = 0; i < n; i++) {
            cc_parser_feed(&parser, buf + i, 1);
            while (cc_parser_next(&parser, &f)) {
                got++;
                check("split decode content", f.type == CC_T_KEYMAP_SET && f.seq == 258 &&
                                                  f.len == 9 &&
                                                  memcmp(f.payload, payload, 9) == 0 &&
                                                  f.ack_requested);
            }
        }
        check("split decode produced one frame", got == 1);
    }

    /* Corruption: a CRC error must cost exactly the SOF and leave the next
     * valid frame intact (resync, no frame loss beyond the damaged one). */
    {
        uint8_t payload[4] = {0x44, 0x33, 0x22, 0x11};
        size_t n = cc_build(buf, CC_T_PING, 1, payload, 4, false);
        uint8_t stream[128];
        memcpy(stream, buf, n);
        stream[5] ^= 0xFF; /* corrupt the sequence, not the CRC */
        memcpy(stream + n, buf, n);
        cc_parser_t parser;
        cc_parser_init(&parser);
        cc_frame_t f;
        cc_parser_feed(&parser, stream, n * 2);
        int got = 0;
        while (cc_parser_next(&parser, &f)) {
            got++;
        }
        check("CRC resync keeps the next frame", got == 1 && parser.crc_error == 1);
    }

    /* Incomplete frame timeout (U1 §2): a candidate that never completes must
     * be abandoned and the following good frame must still decode. */
    {
        uint8_t payload[4] = {0x44, 0x33, 0x22, 0x11};
        size_t n = cc_build(buf, CC_T_PING, 1, payload, 4, false);
        cc_parser_t parser;
        cc_parser_init(&parser);
        cc_frame_t f;
        cc_parser_feed(&parser, buf, 5); /* SOF + 3 bytes of header only */
        bool decoded_early = cc_parser_next(&parser, &f);
        cc_parser_feed(&parser, buf + n - 2, 2); /* two bytes of the next SOF */
        bool fired = false;
        for (int i = 0; i < 20 && !fired; i++) {
            cc_parser_feed(&parser, buf, 1); /* keep making progress */
            fired = cc_parser_poll_timeout(&parser, (uint32_t)(i + 1) * 50u, false);
        }
        check("incomplete frame timed out", !decoded_early && fired &&
                                              parser.incomplete_timeouts >= 1);
        /* Backpressure suspends the timer (U1 §7): no fire while the local
         * side is not draining, and it fires again once the pause is over. */
        cc_parser_t paused;
        cc_parser_init(&paused);
        cc_parser_feed(&paused, buf, 5);
        (void)cc_parser_next(&paused, &f);
        bool p0 = cc_parser_poll_timeout(&paused, 500, true);
        bool p1 = cc_parser_poll_timeout(&paused, 5000, true);
        bool p2 = cc_parser_poll_timeout(&paused, 5200, false);
        check("incomplete timer paused under backpressure", !p0 && !p1 && p2);
    }

    /* Sticky packets: two frames in one write must both come out. */
    {
        uint8_t stream[128];
        uint8_t payload[4] = {0x44, 0x33, 0x22, 0x11};
        size_t n1 = cc_build(stream, CC_T_PING, 1, payload, 4, false);
        size_t n2 = cc_build(stream + n1, CC_T_PING, 2, payload, 4, false);
        cc_parser_t parser;
        cc_parser_init(&parser);
        cc_frame_t f;
        cc_parser_feed(&parser, stream, n1 + n2);
        int got = 0;
        while (cc_parser_next(&parser, &f)) {
            got++;
        }
        check("sticky packets", got == 2);
    }

    /* Forward window policy */
    {
        uint16_t last = 0;
        bool have = false;
        uint32_t dropped = 0;
        bool ok = strcmp(cc_seq_window(&last, &have, 10, &dropped), "ok") == 0 &&
                  strcmp(cc_seq_window(&last, &have, 11, &dropped), "ok") == 0 &&
                  strcmp(cc_seq_window(&last, &have, 11, &dropped), "duplicate") == 0 &&
                  strcmp(cc_seq_window(&last, &have, 5, &dropped), "stale") == 0 &&
                  strcmp(cc_seq_window(&last, &have, 20, &dropped), "gap") == 0 &&
                  dropped == 8;
        check("sequence window policy", ok);
    }

    /* ACK policy: SCORE_CHUNK is included, ACK/STATUS are not (U1 §3). */
    check("SCORE_CHUNK requires ACK", cc_ack_required(CC_T_SCORE_CHUNK));
    check("HELLO requires ACK", cc_ack_required(CC_T_HELLO));
    check("ACK does not require ACK", !cc_ack_required(CC_T_ACK));
    check("HELLO_ACK does not require ACK", !cc_ack_required(CC_T_HELLO_ACK));
    check("STATUS does not require ACK", !cc_ack_required(CC_T_STATUS));
    check("PARAM_RSP does not require ACK", !cc_ack_required(CC_T_PARAM_RSP));
    check("AUDIO_DATA does not require ACK", !cc_ack_required(CC_T_AUDIO_DATA));
    check("AUDIO_GAP does not require ACK", !cc_ack_required(CC_T_AUDIO_GAP));

    /* Receive-side dedup cache: interleaved retry replays, different payload
     * is BAD_PAYLOAD, and an entry older than 32767 frames no longer matches. */
    {
        /* Full legal response caching makes this >8 KiB. The main task has a
         * 6 KiB stack: allocate one temporary workspace and release it before
         * Wi-Fi/BLE starts, rather than placing two caches on that stack. */
        cc_rx_dedup_t *d = malloc(sizeof(*d));
        check("selftest dedup workspace allocated", d != NULL);
        if (!d) {
            printf("CC_PROTO_SELFTEST: FAIL (workspace allocation)\n");
            return selftest_fail;
        }
        cc_rx_dedup_reset(d);
        uint8_t p1[9] = {60, 62, 64, 65, 67, 69, 71, 72, 1};
        uint8_t p2[9] = {60, 62, 64, 65, 67, 69, 71, 72, 2};
        uint16_t h1 = cc_frame_hash(CC_T_KEYMAP_SET, p1, 9);
        uint16_t h2 = cc_frame_hash(CC_T_KEYMAP_SET, p2, 9);
        cc_rx_dedup_record(d, 1u, CC_T_KEYMAP_SET, 258, h1, CC_ACK_OK);
        /* Interleave unrelated traffic, but stay inside the cache: an entry is
         * only guaranteed to survive while fewer than CC_RX_DEDUP_SLOTS newer
         * transactions have been accepted since. */
        for (int i = 0; i < CC_RX_DEDUP_SLOTS - 1; i++) {
            cc_rx_dedup_record(d, 1u, CC_T_PARAM_SET, (uint16_t)(300 + i), (uint16_t)i, 0);
        }
        bool ok = cc_rx_dedup_check(d, 1u, CC_T_KEYMAP_SET, 258, h1) == CC_RXC_REPLAY;
        ok = ok && cc_rx_dedup_check(d, 1u, CC_T_KEYMAP_SET, 258, h2) == CC_RXC_BAD_PAYLOAD;
        ok = ok && cc_rx_dedup_check(d, 1u, CC_T_KEYMAP_SET, 999, h1) == CC_RXC_NEW;
        check("dedup replays an interleaved retry", ok);
        /* U1 §3: the App session generation is part of the key. A second App
         * that starts at the same SEQ must never see the first App's entry,
         * whether the payload matches or not. */
        ok = cc_rx_dedup_check(d, 2u, CC_T_KEYMAP_SET, 258, h1) == CC_RXC_NEW;
        ok = ok && cc_rx_dedup_check(d, 2u, CC_T_KEYMAP_SET, 258, h2) == CC_RXC_NEW;
        ok = ok && cc_rx_dedup_get(d, 2u, CC_T_KEYMAP_SET, 258, h1, NULL, NULL, NULL,
                                   NULL) == false;
        check("dedup isolates separate App sessions", ok);
        /* A reconnect drops the whole generation, so the previous connection's
         * cache can never answer for it. */
        cc_rx_dedup_drop_owner(d, 1u);
        ok = cc_rx_dedup_check(d, 1u, CC_T_KEYMAP_SET, 258, h1) == CC_RXC_NEW;
        check("dedup drops a closed session generation", ok);
        /* The cached original result is what a retry replays. */
        {
            cc_rx_dedup_t *r = d;
            cc_rx_dedup_reset(r);
            uint8_t res[6] = {0x25, 0x00, 240, 3, 0, 0};
            cc_rx_dedup_record(r, 1u, CC_T_PARAM_GET, 7, h1, CC_ACK_OK);
            cc_rx_dedup_set_result(r, 1u, CC_T_PARAM_GET, 7, CC_T_PARAM_RSP, res,
                                   sizeof(res));
            uint8_t status = 0xFF;
            uint8_t rtype = 0;
            const uint8_t *got = NULL;
            uint16_t got_len = 0;
            bool okr = cc_rx_dedup_get(r, 1u, CC_T_PARAM_GET, 7, h1, &status, &rtype, &got,
                                      &got_len) &&
                       status == CC_ACK_OK && rtype == CC_T_PARAM_RSP &&
                       got_len == sizeof(res) && memcmp(got, res, sizeof(res)) == 0;
            okr = okr && cc_rx_dedup_get(r, 1u, CC_T_PARAM_GET, 7, h2, &status, &rtype, &got,
                                         &got_len) == false;
            check("dedup replays the stored original result", okr);
        }
        /* Push the entry past its generation window: exactly 32767 frames of
         * age no longer matches (the U1 §3 guard against a full 16 bit SEQ
         * wrap resurrecting an old command). One frame over the window. */
        cc_rx_dedup_record(d, 1u, CC_T_KEYMAP_SET, 258, h1, CC_ACK_OK);
        for (int i = 0; i < 32747; i++) {
            cc_rx_dedup_record(d, 1u, CC_T_STATUS, 0, (uint16_t)i, 0);
        }
        ok = cc_rx_dedup_check(d, 1u, CC_T_KEYMAP_SET, 258, h1) == CC_RXC_NEW;
        check("dedup entry expires after SEQ wrap window", ok);
        free(d);
    }

    /* U1 §6: the BLE fragment payload follows the negotiated ATT_MTU. */
    {
        bool ok = cc_ble_frag_payload(23) == 17 && cc_ble_frag_payload(247) == 241;
        /* MTU 8 still leaves 2 usable bytes; only MTU <= 6 is clamped to 1. */
        ok = ok && cc_ble_frag_payload(8) == 2 && cc_ble_frag_payload(6) == 1;
        check("BLE fragment payload = ATT_MTU - 6", ok);
        /* A full CC_MAX_FRAME (522 B) needs 31 fragments at MTU 23 and 3 at
         * MTU 247 - the count is derived, never a fixed 3-fragment scheme. */
        ok = cc_ble_frag_count(23, (uint16_t)CC_MAX_FRAME) == 31 &&
             cc_ble_frag_count(247, (uint16_t)CC_MAX_FRAME) == 3 &&
             cc_ble_frag_count(23, 0) == 1;
        check("BLE fragment count derived from MTU", ok);
    }

    printf("CC_PROTO_SELFTEST: %s (%d checks passed, %d failed)\n",
           selftest_fail == 0 ? "PASS" : "FAIL", selftest_pass, selftest_fail);
    return selftest_fail;
}
