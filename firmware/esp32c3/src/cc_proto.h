/*
 * C-COMM/1 frame layer (ESP32-C3 side).
 *
 * Byte-for-byte compatible with the frozen U1 spec
 * (docs/interfaces/U1/通信协议_CCOMM1_U1.md §2) and with the reference codec in
 * sim/c_comm/c_comm_proto.py (the four golden vectors are replayed by
 * cc_selftest()).
 *
 *  off size field
 *  0   2    SOF = A5 5A
 *  2   1    VER
 *  3   1    TYPE   bit7 = ACK requested, low 7 bits = id
 *  4   2    SEQ    uint16 LE
 *  6   2    LEN    uint16 LE, 0..512
 *  8   LEN  PAYLOAD
 *  8+LEN 2  CRC16  uint16 LE, CRC-16/CCITT-FALSE over [2 .. 8+LEN)
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CC_SOF0 0xA5
#define CC_SOF1 0x5A
#define CC_VER 0x01
#define CC_HEADER_LEN 8
#define CC_CRC_LEN 2
#define CC_MAX_PAYLOAD 512
#define CC_MAX_FRAME (CC_HEADER_LEN + CC_MAX_PAYLOAD + CC_CRC_LEN)
#define CC_ACK_FLAG 0x80
#define CC_MAX_WS_FRAME CC_MAX_FRAME

/* U1 §2: an incomplete candidate frame is abandoned after 100 ms while we are
 * not backpressuring (the timer pauses while we are). */
#define CC_INCOMPLETE_FRAME_MS 100
/* A UART RX task pass; the timeout above is counted in polls, not ticks, so the
 * frame layer stays free of RTOS time. */
#define CC_POLL_PERIOD_MS 20

/* frame type ids (U1 §4) */
enum {
    CC_T_PING = 0x01,
    CC_T_PONG = 0x02,
    CC_T_ACK = 0x03,
    CC_T_NACK = 0x04,
    CC_T_HELLO = 0x05,
    CC_T_HELLO_ACK = 0x06,
    CC_T_STATUS_REQ = 0x10,
    CC_T_STATUS = 0x11,
    CC_T_LOG = 0x12,
    CC_T_ERROR = 0x13,
    CC_T_KEYMAP_SET = 0x20,
    CC_T_KEYMAP_GET = 0x21,
    CC_T_KEYMAP_RSP = 0x22,
    CC_T_PARAM_SET = 0x23,
    CC_T_PARAM_GET = 0x24,
    CC_T_PARAM_RSP = 0x25,
    CC_T_PARAM_RESULT = 0x26,
    CC_T_SCORE_BEGIN = 0x40,
    CC_T_SCORE_CHUNK = 0x41,
    CC_T_SCORE_END = 0x42,
    CC_T_SCORE_CTRL = 0x43,
    CC_T_SCORE_STATUS = 0x44,
    CC_T_SCORE_ABORT = 0x45,
    CC_T_CHALLENGE_GET = 0x46,
    CC_T_CHALLENGE_RSP = 0x47,
    CC_T_REC_CTRL = 0x60,
    CC_T_REC_STATUS = 0x61,
    CC_T_AUDIO_DATA = 0x62,
    CC_T_AUDIO_GAP = 0x63,
    CC_T_WAV_INFO = 0x64,
    CC_T_LOOPBACK_CTRL = 0x70,
    CC_T_LOOPBACK_DATA = 0x71,
    CC_T_STATS_REQ = 0x72,
    CC_T_STATS_RSP = 0x73
};

/* ACK status codes (U1 §3) */
enum {
    CC_ACK_OK = 0x00,
    CC_ACK_STALE_SEQ = 0x01,
    CC_ACK_DUPLICATE = 0x02,
    CC_ACK_BAD_PAYLOAD = 0x03,
    CC_ACK_UNSUPPORTED = 0x04,
    CC_ACK_PENDING = 0x05,
    CC_ACK_BUSY = 0x06,
    CC_ACK_INTERNAL = 0x07
};

/* Parameter ids (U1 §5). Publishing an id does not mean it is implemented:
 * see cc_param_row_t.implemented. */
enum {
    CC_P_DEBOUNCE_MS = 0x01,
    CC_P_KEYMAP_REV = 0x02,
    CC_P_EXPR_MIN_GAIN_Q15 = 0x03,
    CC_P_EXPR_DEADZONE = 0x04,
    CC_P_TIMBRE = 0x05,
    CC_P_MASTER_GAIN_Q15 = 0x06,
    CC_P_BLE_NAME = 0x07,
    CC_P_WIFI_SSID = 0x08,
    CC_P_RECORD_RATE_HZ = 0x09,
    CC_P_RECORD_BITS = 0x0A,
    CC_P_RECORD_CHANNELS = 0x0B,
    CC_P_SCORE_TEMPO_SCALE = 0x0C,
    CC_P_LED_BRIGHTNESS = 0x0D,
    CC_P_BEND_CENTS_Q8 = 0x10,
    CC_P_VIBRATO_DEPTH_CENTS_Q8 = 0x11,
    CC_P_VIBRATO_RATE_MILLIHZ = 0x12,
    CC_P_FX_MODE = 0x20,
    CC_P_WET_Q15 = 0x21,
    CC_P_FEEDBACK_Q15 = 0x22,
    CC_P_DELAY_SAMPLES = 0x23,
    CC_P_CHORUS_DEPTH_Q8 = 0x24,
    CC_P_CHORUS_RATE_MILLIHZ = 0x25,
    CC_P_REVERB_PRESET = 0x26,
    CC_P_SCENE_ID = 0x27,
    CC_P_CONFIGURATION_REVISION = 0x28,
    CC_P_SCENE_STATUS = 0x29,
    CC_P_KEY_HOLD = 0x2A
};

/* Retained firmware constants the App must be able to query without guessing.
 * First firmware round only: the FPGA STATUS TLVs (tags 8..11) are the wire
 * declaration of the same limits. */
#define CC_MAX_SCORE_BYTES 4096u
#define CC_MAX_SCORE_EVENTS 512u
#define CC_MAX_DELAY_SAMPLES 8192u
/* TLV 11 is a *bitmap* of supported timbres (bit N = timbre N), matching the
 * frozen host reference and app/app.js which renders it as "位图"/bitmap. U1 §5
 * publishes timbre 0..6, so the declared bitmap is bits 0..6. */
#define CC_SUPPORTED_TIMBRES 0x007Fu

/* STATUS TLV tags (U1 §4). Tags 1..7 are the frozen candidate set and keep
 * both their numbers and their meanings; the wire form is tag byte + a
 * fixed-width value with no length byte, so the width table is the only way a
 * receiver can walk the body. These names follow the frozen host reference
 * (sim/c_comm/c_comm_proto.py TLV_WIDTHS, and app/app.js renders tag 11 as a
 * bitmap). */
enum {
    CC_TLV_LINK_UP = 1,      /* uint8  */
    CC_TLV_FPGA_FW = 2,      /* uint16 */
    CC_TLV_KEYMAP_REV = 3,   /* uint8  */
    CC_TLV_SCORE_LOADED = 4, /* uint8  - FPGA-owned: the ESP must not invent it */
    CC_TLV_REC_STATE = 5,    /* uint8  */
    CC_TLV_RX_DROPPED = 6,   /* uint32 */
    CC_TLV_UART_BAUD = 7,    /* uint32 */
    CC_TLV_MAX_SCORE_BYTES = 8,   /* uint32 */
    CC_TLV_MAX_SCORE_EVENTS = 9,  /* uint16 */
    CC_TLV_MAX_DELAY_SAMPLES = 10,/* uint16 */
    CC_TLV_SUPPORTED_TIMBRES = 11 /* uint16, bitmap: bit N = timbre N */
};

/* STATUS TLV writers (U1 §4). A receiver skips tags it does not know. */
size_t cc_tlv_u8(uint8_t *dst, uint8_t tag, uint8_t v);
size_t cc_tlv_u16(uint8_t *dst, uint8_t tag, uint16_t v);
size_t cc_tlv_u32(uint8_t *dst, uint8_t tag, uint32_t v);

/* U1 §6 BLE fragmentation. Every fragment carries a 3-byte header
 * (0xB7, fragment index, fragment total); the ATT layer itself spends 3 bytes of
 * the negotiated ATT_MTU on the write opcode and the attribute handle. So the
 * usable payload is ATT_MTU - 3 - 3: 17 bytes at the default MTU 23, 241 bytes
 * at MTU 247. The fragment count follows from the negotiated MTU, never from a
 * hardcoded 3-fragment scheme. */
#define CC_BLE_FRAG_HDR 3u
#define CC_BLE_ATT_HDR 3u
uint16_t cc_ble_frag_payload(uint16_t att_mtu);
uint16_t cc_ble_frag_count(uint16_t att_mtu, uint16_t payload_len);

typedef struct {
    uint8_t type;
    uint16_t seq;
    uint16_t len;
    bool ack_requested;
    uint8_t payload[CC_MAX_PAYLOAD];
} cc_frame_t;

typedef struct {
    uint8_t buf[CC_MAX_FRAME * 2];
    size_t len;
    /* Timestamp and poll counter of the oldest byte still waiting for a
     * complete frame. pend_armed == false means "no candidate in flight"; the
     * real clock only exists once cc_parser_poll_timeout() has stamped
     * pend_ms, so the U1 §2 budget is measured from the first poll that
     * observes the stalled candidate - never from a foreign clock. */
    bool pend_armed;
    uint32_t pend_ms;
    uint32_t pend_poll;
    uint32_t progress;
    uint32_t bytes_in;
    uint32_t frames_ok;
    uint32_t crc_error;
    uint32_t bad_header;
    uint32_t resync_bytes;
    uint32_t overflow_drops;
    uint32_t incomplete_timeouts;
} cc_parser_t;

#define CC_RX_DEDUP_SLOTS 16
/* Mirror of U1 §3: a cached transaction stays replayable for 32767 newly
 * received frames, so a full 16 bit SEQ wrap cannot resurrect an old command. */
#define CC_RX_DEDUP_WINDOW 32767u
/* Preserve the original legal response, including STATUS/20B STATS and unknown
 * STATUS TLVs. Truncating a cached result changes what a retry receives. */
#define CC_RX_RESULT_MAX CC_MAX_PAYLOAD

typedef struct {
    bool valid;
    uint16_t seq;
    uint8_t type;
    uint16_t owner;   /* App session generation the entry belongs to (U1 §3) */
    uint32_t gen;     /* generation: d->frames when the entry was accepted */
    uint8_t status;   /* original processed ACK status */
    uint16_t hash;    /* type + payload fingerprint */
    /* Response type of the original result, so a replay restores what the App
     * first received: an FPGA ACK (3) is not the same answer as a semantic
     * SCORE_STATUS (0x44) or PARAM_RSP (0x25) (U1 §3 "original result"). */
    uint8_t res_type;
    uint16_t res_len; /* stored original semantic result, replayed on retry */
    uint8_t res[CC_RX_RESULT_MAX];
} cc_rx_cache_t;

typedef struct {
    cc_rx_cache_t slot[CC_RX_DEDUP_SLOTS];
    uint16_t next;      /* round robin victim */
    uint32_t frames;    /* frames offered to the cache */
    uint32_t hits;
    uint32_t payload_mismatch;
    uint32_t expired;
} cc_rx_dedup_t;

/* verdict of cc_rx_dedup_check() */
enum {
    CC_RXC_NEW = 0,      /* proceed with the forward-window decision */
    CC_RXC_REPLAY,       /* same SEQ + same payload: replay, do not re-execute */
    CC_RXC_BAD_PAYLOAD   /* same SEQ + different payload: status 3 */
};

/* results returned by cc_link_on_app_frame() */
enum {
    CC_APP_ACCEPTED = 0,   /* proxied to the FPGA with a fresh UART SEQ */
    CC_APP_RETRY = 1,      /* known request: same UART SEQ and bytes resent */
    CC_APP_LOCAL = 2,      /* answered locally (parameter table), not sent */
    CC_APP_BAD_FRAME = 3,  /* not a valid C-COMM/1 frame */
    CC_APP_BUSY = 4        /* no free transaction slot */
};

uint16_t cc_crc16(const uint8_t *data, size_t n);
void cc_parser_init(cc_parser_t *p);
void cc_parser_feed(cc_parser_t *p, const uint8_t *data, size_t n);
bool cc_parser_next(cc_parser_t *p, cc_frame_t *out);
/* Give up on a candidate frame that has been incomplete for too long (U1 §2).
 * Returns true when a candidate was abandoned and scanning restarted. */
bool cc_parser_poll_timeout(cc_parser_t *p, uint32_t now_ms, bool backpressuring);
size_t cc_build(uint8_t *dst, uint8_t type, uint16_t seq, const uint8_t *payload,
                uint16_t len, bool ack_requested);
bool cc_ack_required(uint8_t type);
const char *cc_type_name(uint8_t type);

/* Forward (half window, modulo 65536) progress policy for new frames. */
const char *cc_seq_window(uint16_t *last, bool *have, uint16_t seq, uint32_t *dropped);

/* Receive-side transaction cache for the App -> (ESP) -> FPGA request
 * direction. Keyed by (App session generation, type, SEQ), holding the payload
 * fingerprint and the original processed result so a retry replays instead of
 * re-executing. The session generation is part of the key: two Apps that both
 * start at SEQ 1 must not collide, and a reconnect must not be able to hit an
 * entry left behind by the previous connection (U1 §1/§3). */
uint16_t cc_frame_hash(uint8_t type, const uint8_t *payload, uint16_t len);
void cc_rx_dedup_reset(cc_rx_dedup_t *d);
/* Forget every entry owned by one App session generation (client gone). */
void cc_rx_dedup_drop_owner(cc_rx_dedup_t *d, uint16_t owner);
int cc_rx_dedup_check(cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                      uint16_t hash);
void cc_rx_dedup_record(cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                        uint16_t hash, uint8_t status);
/* Attach the original semantic result to the newest matching entry. res_type is
 * the frame type that carried the result, so a replay rebuilds the same answer
 * instead of guessing ACK-vs-semantic (U1 §3). */
bool cc_rx_dedup_set_result(cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                            uint8_t res_type, const uint8_t *res, uint16_t res_len);
/* Read a cached verdict, including the stored result, without consuming it. */
bool cc_rx_dedup_get(const cc_rx_dedup_t *d, uint16_t owner, uint8_t type, uint16_t seq,
                     uint16_t hash, uint8_t *status, uint8_t *res_type,
                     const uint8_t **res, uint16_t *res_len);

/* payload little-endian scalar helpers */
uint16_t cc_rd_u16(const uint8_t *p);
uint32_t cc_rd_u32(const uint8_t *p);
void cc_wr_u16(uint8_t *p, uint16_t v);
void cc_wr_u32(uint8_t *p, uint32_t v);

/* Runs the golden vectors and the link policy checks without any host tooling.
 * Returns 0 when every check passes. */
int cc_selftest(void);
