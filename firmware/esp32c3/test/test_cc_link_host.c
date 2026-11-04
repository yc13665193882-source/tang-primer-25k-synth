/* Host stub test harness for the C-COMM/1 link layer.
 *
 * firmware/esp32c3/src/cc_link.c is compiled and linked UNCHANGED against the
 * fake FreeRTOS/UART/GPIO/timer headers in firmware/esp32c3/test/stubs/.
 * The firmware's own two tasks (RX poll + TX drain) run as fibers under a
 * virtual clock, so every scenario below is a deterministic replay of what the
 * real firmware would do - not a re-implementation of its logic.
 *
 * Coverage maps 1:1 onto the four P1 defects:
 *   R1  handshake correlation must use the ACK payload's acked_seq, never the
 *       FPGA's independent TX SEQ, and must need BOTH confirmations;
 *   R2  the first App command must really be sent as that command (the HELLO
 *       sentinel must not collide with transaction slot 0);
 *   R3  the receive cache must be isolated per App session generation;
 *   R4  RX/RTS and TX/CTS must be independent, only a completed transmission
 *       starts the ACK timer, CTS-paused time is not charged to it, and the TX
 *       wait must not hold the lock the RX parser needs.
 */

#include <stdarg.h>
#include <stdio.h>
#include <string.h>

#include "cc_link.h"
#include "cc_ble_frames.h"
#include "cc_proto.h"
#include "cc_param.h"
#include "cc_record.h"
#include "host_stub.h"

#ifndef CCOMM_PIN_CTS
#define CCOMM_PIN_CTS 6
#endif
#ifndef CCOMM_PIN_RTS
#define CCOMM_PIN_RTS 7
#endif

/* ------------------------------------------------------------ test plumbing */

static int g_checks;
static int g_fails;
static int g_case_checks;
static int g_case_fails;
static const char *g_case = "?";

static void check(int ok, const char *fmt, ...)
{
    g_checks++;
    g_case_checks++;
    if (ok) {
        return;
    }
    g_fails++;
    g_case_fails++;
    va_list ap;
    va_start(ap, fmt);
    printf("  [FAIL] %s :: ", g_case);
    vprintf(fmt, ap);
    printf("\n");
    va_end(ap);
    fflush(stdout);
}

static void case_begin(const char *name)
{
    g_case = name;
    g_case_checks = 0;
    g_case_fails = 0;
    printf("[CASE] %s\n", name);
    fflush(stdout);
}

static void case_end(void)
{
    printf("  [%s] %s (%d checks)\n", g_case_fails ? "FAIL" : "PASS", g_case, g_case_checks);
    fflush(stdout);
}

/* ------------------------------------------------------------ wire decoding */

typedef struct {
    uint8_t type;
    uint16_t seq;
    uint8_t pl[CC_MAX_PAYLOAD];
    uint16_t len;
} wframe_t;

static int drain_wire(wframe_t *out, int cap)
{
    int n = 0;
    while (n < cap && stub_wire_pop(&out[n].type, &out[n].seq, out[n].pl, &out[n].len)) {
        n++;
    }
    return n;
}

/* ------------------------------------------------------------ firmware sinks */

typedef struct {
    uint8_t type;
    uint16_t seq;
    uint8_t pl[CC_MAX_PAYLOAD];
    uint16_t len;
    cc_app_id_t app;
} amsg_t;

static amsg_t s_app[64];
static int s_app_n;
static int s_bcast_n;
static uint8_t s_bcast_type;
static uint16_t s_bcast_seq;
static uint8_t s_bcast_payload[CC_MAX_PAYLOAD];
static uint16_t s_bcast_len;
static bool s_param_capture;
static bool s_challenge_capture;

static bool decode_raw(const uint8_t *raw, size_t len, uint8_t *type, uint16_t *seq,
                       uint8_t *pl, uint16_t *plen)
{
    if (len < 10 || raw[0] != CC_SOF0 || raw[1] != CC_SOF1) {
        return false;
    }
    uint16_t l = (uint16_t)(raw[6] | ((uint16_t)raw[7] << 8));
    if (len < (size_t)10 + l) {
        return false;
    }
    *type = raw[3];
    *seq = (uint16_t)(raw[4] | ((uint16_t)raw[5] << 8));
    if (pl && l) {
        memcpy(pl, raw + 8, l);
    }
    if (plen) {
        *plen = l;
    }
    return true;
}

static void app_sink(const uint8_t *raw, size_t len, cc_app_id_t app, void *ctx)
{
    (void)ctx;
    if (s_app_n >= (int)(sizeof(s_app) / sizeof(s_app[0]))) {
        return;
    }
    amsg_t *m = &s_app[s_app_n];
    uint8_t type;
    uint16_t seq;
    if (!decode_raw(raw, len, &type, &seq, m->pl, &m->len)) {
        return;
    }
    m->type = type;
    m->seq = seq;
    m->app = app;
    s_app_n++;
    if (s_param_capture) {
        printf("PARAM_BRIDGE_WIRE_HEX ");
        for (size_t i = 0; i < len; i++) printf("%02x", raw[i]);
        printf("\n");
    }
    if (s_challenge_capture && type == CC_T_CHALLENGE_RSP && m->len == 16 && m->pl[0] == CC_ACK_OK) {
        printf("CHALLENGE_BRIDGE_WIRE_HEX ");
        for (size_t i = 0; i < len; i++) printf("%02x", raw[i]);
        printf("\n");
    }
}

static void bcast_sink(const uint8_t *raw, size_t len, void *ctx)
{
    (void)ctx;
    uint8_t type;
    uint16_t seq;
    if (!decode_raw(raw, len, &type, &seq, s_bcast_payload, &s_bcast_len)) {
        return;
    }
    s_bcast_n++;
    s_bcast_type = type;
    s_bcast_seq = seq;
}

/* --------------------------------------------------------- scenario helpers */

static void reset_link(void)
{
    stub_reset();
    s_app_n = 0;
    s_bcast_n = 0;
    s_bcast_type = 0;
    s_bcast_seq = 0;
    cc_link_init();
    check(!cc_link_up(), "initialization starts link DOWN in every scenario");
    cc_link_set_sink(bcast_sink, NULL);
    cc_link_set_app_sink(app_sink, NULL);
}

static bool bring_up(void);
static void fpga_send(uint8_t type, uint16_t seq, const uint8_t *pl, uint16_t len, bool ack);
static void app_req(cc_app_id_t id, cc_app_session_t *s, uint8_t type, uint16_t seq,
                    const uint8_t *pl, uint16_t len);

static void case_queued_query_retry_and_semantic_identity(void)
{
    case_begin("queued queries wait through retry and preserve semantic responses");
    reset_link();check(bring_up(),"handshake");wframe_t w[16];(void)drain_wire(w,16);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    app_req(4,&session,CC_T_KEYMAP_GET,700,NULL,0);
    app_req(4,&session,CC_T_STATS_REQ,701,NULL,0);
    stub_advance(8,1);int n=drain_wire(w,16);
    check(n==1 && (w[0].type & 0x7f)==CC_T_KEYMAP_GET,"one active query before retry");
    if(n==1){
        uint16_t first=w[0].seq;stub_advance(50,1);n=drain_wire(w,16);
        check(n==1 && w[0].seq==first,"retry runs ahead of queued new query");
        uint8_t response[9]={60,62,64,65,67,69,71,72,1};
        fpga_send(CC_T_KEYMAP_RSP,102,response,9,false);stub_advance(6,1);
        check(s_app_n==1 && s_app[0].seq==700 && s_app[0].len==9,"first semantic response owner");
        n=drain_wire(w,16);check(n==1 && (w[0].type & 0x7f)==CC_T_STATS_REQ,"second query after first result only");
        uint8_t stats[20];for(unsigned i=0;i<20;i++) stats[i]=(uint8_t)(i+1);
        fpga_send(CC_T_STATS_RSP,103,stats,20,false);stub_advance(6,1);
        check(s_app_n==2 && s_app[1].seq==701 && s_app[1].len==20,"full 20B stats response routed");
        app_req(4,&session,CC_T_STATS_REQ,701,NULL,0);
        check(s_app_n==3 && s_app[2].len==20 && memcmp(s_app[2].pl,stats,20)==0,"stats retry replays all original bytes");
    }
    case_end();
}

static uint8_t s_txbuf[CC_MAX_FRAME];

/* One frame arriving from the FPGA. */
static void fpga_send(uint8_t type, uint16_t seq, const uint8_t *pl, uint16_t len, bool ack)
{
    size_t n = cc_build(s_txbuf, type, seq, pl, len, ack);
    stub_uart_inject(s_txbuf, n);
}

/* FPGA ACK/NACK: payload is acked_seq u16 + status u8 (U1 §3). */
static void fpga_ack(uint16_t seq, uint16_t acked, uint8_t status, uint8_t type)
{
    uint8_t p[3] = {(uint8_t)(acked & 0xFFu), (uint8_t)(acked >> 8), status};
    fpga_send(type, seq, p, 3, false);
}

/* FPGA HELLO_ACK: device_id, proto_ver, fw_major, fw_minor, caps LE u16 at
 * offset 4 - `len` lets a case send a truncated one on purpose. */
static void fpga_hello_ack(uint16_t seq, uint16_t caps, uint16_t len)
{
    uint8_t p[6] = {0x01, (uint8_t)CC_VER, 1, 7, (uint8_t)(caps & 0xFFu),
                    (uint8_t)(caps >> 8)};
    fpga_send(CC_T_HELLO_ACK, seq, p, len, false);
}

/* One App request, exactly as cc_net.c hands it over. */
static void app_req(cc_app_id_t id, cc_app_session_t *s, uint8_t type, uint16_t seq,
                    const uint8_t *pl, uint16_t len)
{
    uint8_t buf[CC_MAX_FRAME];
    size_t n = cc_build(buf, type, seq, pl, len, true);
    cc_link_on_app_frame(id, s, buf, n);
}

/* The FPGA TX SEQ space is its own: these SEQ numbers are deliberately far from
 * the ESP's, which is exactly what the old code got wrong. */
#define FPGA_ACK_SEQ 100u
#define FPGA_DEV_SEQ 101u

/* Runs the real handshake against an FPGA that allocates its own SEQ numbers. */
static bool bring_up(void)
{
    wframe_t w[8];
    stub_advance(30, 1);
    int n = drain_wire(w, 8);
    if (n < 1 || (w[0].type & 0x7Fu) != CC_T_HELLO) {
        return false;
    }
    uint16_t hs = w[0].seq;
    fpga_ack(FPGA_ACK_SEQ, hs, CC_ACK_OK, CC_T_ACK);
    stub_advance(6, 1);
    fpga_hello_ack(FPGA_DEV_SEQ, 0x003Fu, 6);
    stub_advance(6, 1);
    return cc_link_up();
}

/* ------------------------------------------------------------------- R1 ---- */

static void case_r1_ack_then_device_info(void)
{
    case_begin("R1: legal ACK first, device info second");
    reset_link();
    wframe_t w[8];
    stub_advance(30, 1);
    int n = drain_wire(w, 8);
    check(n >= 1 && (w[0].type & 0x7Fu) == CC_T_HELLO,
          "expected a HELLO on the wire, got %d frame(s)", n);
    if (n < 1) {
        case_end();
        return;
    }
    uint16_t hs = w[0].seq;
    check(stub_gpio_level(CCOMM_PIN_RTS) == 0 && stub_gpio_level(CCOMM_PIN_CTS) == 0,
          "sanity: both flow-control lines idle low before the handshake");

    fpga_ack(FPGA_ACK_SEQ, hs, CC_ACK_OK, CC_T_ACK);
    stub_advance(20, 1);
    check(!cc_link_up(), "a correct ACK alone must NOT raise the link (device info missing)");

    fpga_hello_ack(FPGA_DEV_SEQ, 0x000Fu, 6);
    stub_advance(20, 1);
    check(cc_link_up(), "ACK(acked_seq == HELLO seq) + 6 byte HELLO_ACK must raise the link");
    case_end();
}

static void case_r1_device_info_then_ack(void)
{
    case_begin("R1: device info first, legal ACK second (order must not matter)");
    reset_link();
    wframe_t w[8];
    stub_advance(30, 1);
    int n = drain_wire(w, 8);
    if (n < 1) {
        check(0, "no HELLO on the wire");
        case_end();
        return;
    }
    uint16_t hs = w[0].seq;

    fpga_hello_ack(FPGA_DEV_SEQ, 0x000Fu, 6);
    stub_advance(20, 1);
    check(!cc_link_up(), "a valid HELLO_ACK alone must NOT raise the link (ACK missing)");

    fpga_ack(FPGA_ACK_SEQ, hs, CC_ACK_OK, CC_T_ACK);
    stub_advance(20, 1);
    check(cc_link_up(), "HELLO_ACK + ACK in this order must also raise the link");
    case_end();
}

static void case_r1_rejects_bad_answers(void)
{
    case_begin("R1: NACK / non-OK / short HELLO_ACK / unrelated acked_seq stay DOWN");
    reset_link();
    wframe_t w[8];
    stub_advance(30, 1);
    int n = drain_wire(w, 8);
    if (n < 1) {
        check(0, "no HELLO on the wire");
        case_end();
        return;
    }
    uint16_t hs = w[0].seq;

    /* Each rejection is a separate HELLO transaction. A prior successful ACK
     * must not accidentally satisfy a later, otherwise-invalid scenario. */
    fpga_hello_ack(FPGA_DEV_SEQ, 0x000Fu, 4);
    fpga_ack(102, hs, CC_ACK_OK, CC_T_ACK);
    stub_advance(3, 1);
    check(!cc_link_up(), "a HELLO_ACK shorter than 6 bytes must not count as device info");

    /* A valid HELLO_ACK plus a correct-acked_seq NACK(PENDING). */
    reset_link();stub_advance(30,1);n=drain_wire(w,8);hs=w[0].seq;
    fpga_hello_ack(FPGA_DEV_SEQ, 0x000Fu, 6);
    fpga_ack(103, hs, CC_ACK_PENDING, CC_T_NACK);
    stub_advance(3, 1);
    check(!cc_link_up(), "NACK(PENDING) that acks our HELLO must not raise the link");

    /* A valid HELLO_ACK plus an ACK whose status is not OK. */
    reset_link();stub_advance(30,1);n=drain_wire(w,8);hs=w[0].seq;
    fpga_hello_ack(101,0x000Fu,6);
    fpga_ack(104, hs, CC_ACK_BUSY, CC_T_ACK);
    stub_advance(3, 1);
    check(!cc_link_up(), "ACK with status != OK must not raise the link");

    /* An ACK that acks some other SEQ (the FPGA's own TX space is not our seq). */
    reset_link();stub_advance(30,1);n=drain_wire(w,8);hs=w[0].seq;
    fpga_hello_ack(101,0x000Fu,6);
    fpga_ack(105, (uint16_t)(hs + 7u), CC_ACK_OK, CC_T_ACK);
    stub_advance(3, 1);
    check(!cc_link_up(), "an ACK acking an unrelated SEQ must not raise the link");

    /* Only now the real thing. */
    fpga_ack(106, hs, CC_ACK_OK, CC_T_ACK);
    stub_advance(3, 1);
    check(cc_link_up(), "the correct ACK must still raise the link after all the rejects");
    case_end();
}

static void case_r1_stale_round_cannot_raise_new_round(void)
{
    case_begin("R1: an answer to the PREVIOUS HELLO round must not lift the new one");
    reset_link();
    wframe_t w[16];
    stub_advance(30, 1);
    int n = drain_wire(w, 16);
    if (n < 1) {
        check(0, "no HELLO on the wire");
        case_end();
        return;
    }
    uint16_t hs_old = w[0].seq;

    /* Exhaust the three HELLO transmissions of round 1 (~152 ms) and let the
     * ESP re-initialise after CC_HELLO_REINIT_MS = 1000 ms. */
    stub_advance(200, 1);
    check(!cc_link_up(), "round 1 must end with the link DOWN");
    check(cc_link_stats()->link_ups == 0, "no link_up may be reported for round 1");

    stub_advance(970, 1); /* t ~= 1200: round 2's HELLO is on the wire */
    n = drain_wire(w, 16);
    uint16_t hs_new = hs_old;
    int hellos = 0;
    for (int i = 0; i < n; i++) {
        if ((w[i].type & 0x7Fu) == CC_T_HELLO) {
            hs_new = w[i].seq;
            hellos++;
        }
    }
    check(hellos >= 1, "the ESP must re-initiate the handshake with a new HELLO");
    check(hs_new != hs_old, "round 2 must use a new UART SEQ (%u vs %u)", hs_new, hs_old);

    /* The FPGA's late answers to round 1 arrive now, in both orders. */
    fpga_ack(500, hs_old, CC_ACK_OK, CC_T_ACK);
    stub_advance(3, 1);
    check(!cc_link_up(), "an ACK acking the OLD HELLO SEQ must not raise the new round");

    fpga_hello_ack(501, 0x000Fu, 6);
    stub_advance(3, 1);
    check(!cc_link_up(), "device info + only a stale ACK must not raise the link");

    fpga_ack(502, hs_new, CC_ACK_OK, CC_T_ACK);
    stub_advance(3, 1);
    check(cc_link_up(), "a fresh ACK for the CURRENT HELLO plus device info must raise it");
    check(cc_link_stats()->link_ups == 1, "exactly one link_up for the whole scenario");
    case_end();
}

/* ------------------------------------------------------------------- R2 ---- */

static void case_r2_first_app_command_is_sent(void)
{
    case_begin("R2: the first App command is transmitted as that command, not as HELLO");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    cc_app_session_t sa={0};
    cc_link_app_session_open(&sa);
    uint8_t key = 0x01;
    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(20, 1);

    int n = drain_wire(w, 16);
    check(n == 1, "the first App command must put exactly 1 frame on the wire, got %d", n);
    if (n == 1) {
        check((w[0].type & 0x7Fu) == CC_T_KEYMAP_GET,
              "the frame must be the App's KEYMAP_GET (0x21), got 0x%02X (%s)", w[0].type,
              cc_type_name(w[0].type));
        check(w[0].len == 1 && w[0].pl[0] == 0x01, "the frame must carry the App's payload");
        check(w[0].seq == 1u,
              "the HELLO took SEQ 0, so the first App frame must take UART SEQ 1, got %u",
              w[0].seq);
    }
    check(stub_wire_garbage_bytes() == 0, "the wire must contain no malformed bytes");
    case_end();
}

static void case_r2_all_eight_slots(void)
{
    case_begin("R2: eight queued slots, one wire transaction, ninth BUSY");
    reset_link();check(bring_up(),"handshake");wframe_t w[16];(void)drain_wire(w,16);
    cc_app_session_t sa={0};cc_link_app_session_open(&sa);
    for (int i = 0; i < 8; i++) {
        uint8_t pl[9]={60,62,64,65,67,69,71,72,1};pl[0]=(uint8_t)(60+i);
        app_req(1,&sa,CC_T_KEYMAP_SET,(uint16_t)(i+1),pl,9);
    }
    stub_advance(8,1);int n=drain_wire(w,16);
    check(n==1,"only first of eight requests may be outstanding (got %d)",n);
    uint8_t extra[9]={60,62,64,65,67,69,71,72,1};
    app_req(1,&sa,CC_T_KEYMAP_SET,9,extra,9);
    check(cc_link_stats()->app_busy==1,"ninth accepted request is BUSY");
    for(int i=0;i<8 && n==1;i++) {
        check((w[0].type & 0x7f)==CC_T_KEYMAP_SET && w[0].seq==i+1 && w[0].pl[0]==60+i,
              "FIFO transaction %d preserves identity and payload",i);
        fpga_ack((uint16_t)(200+i),w[0].seq,CC_ACK_OK,CC_T_ACK);
        stub_advance(6,1);n=drain_wire(w,16);
        check(n==(i==7 ? 0 : 1),"one next transaction only after prior ACK");
    }
    case_end();
}

static void case_r2_retry_reuses_the_same_uart_seq(void)
{
    case_begin("R2: a retransmission reuses the same UART SEQ and payload");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    cc_app_session_t sa={0};
    cc_link_app_session_open(&sa);
    uint8_t key = 0x31;
    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(20, 1);
    int n1 = drain_wire(w, 16);
    check(n1 == 1, "expected exactly 1 first transmission, got %d", n1);
    if (n1 != 1) {
        case_end();
        return;
    }
    uint16_t seq0 = w[0].seq;
    uint8_t type0 = w[0].type;
    uint8_t pl0 = w[0].pl[0];

    stub_advance(80, 1); /* no ACK from the FPGA: the 50 ms retry window expires */
    int n2 = drain_wire(w, 16);
    check(n2 >= 1, "the request must be retransmitted when no ACK arrives");
    if (n2 >= 1) {
        check(w[0].seq == seq0, "the retry must reuse UART SEQ %u, got %u", seq0, w[0].seq);
        check(w[0].type == type0 && w[0].len == 1 && w[0].pl[0] == pl0,
              "the retry must be byte-identical (same type and payload)");
    }
    check(cc_link_stats()->tx_retries >= 1, "the retry must be counted (tx_retries=%u)",
          cc_link_stats()->tx_retries);
    case_end();
}

/* ------------------------------------------------------------------- R3 ---- */

static void case_r3_two_apps_same_seq_same_payload(void)
{
    case_begin("R3: two Apps, same SEQ and same payload, must not share one cache entry");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    cc_app_session_t sa={0}, sb={0};
    cc_link_app_session_open(&sa);
    cc_link_app_session_open(&sb);
    uint8_t key = 0x01;

    /* App 1 issues SEQ 1 and gets a real answer, so the cache holds a result. */
    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(6, 1);
    int n = drain_wire(w, 16);
    check(n == 1, "App 1's request must be transmitted, got %d", n);
    if (n != 1) {
        case_end();
        return;
    }
    uint8_t response[9]={60,62,64,65,67,69,71,72,1};
    fpga_send(CC_T_KEYMAP_RSP,300,response,9,false);
    stub_advance(6, 1);
    check(s_app_n == 1 && (s_app[0].type & 0x7Fu) == CC_T_KEYMAP_RSP,
          "App 1 must get the ACK for its own request");
    check(drain_wire(w, 8) == 0, "the ACK is routed to the App, not back onto the FPGA wire");

    /* App 2 starts its own session at SEQ 1 with the identical payload. It is a
     * different session, so it must be transmitted - never replayed from App 1. */
    s_app_n = 0;
    app_req(2, &sb, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(10, 1);
    n = drain_wire(w, 16);
    check(n == 1, "App 2's identical request must be transmitted on its own, got %d frame(s)", n);
    if (n == 1) {
        check((w[0].type & 0x7Fu) == CC_T_KEYMAP_GET, "App 2's frame must be a KEYMAP_GET");
        check(w[0].pl[0] == 0x01, "App 2's frame must carry App 2's payload");
    }
    case_end();
}

static void case_r3_two_apps_same_seq_different_payload(void)
{
    case_begin("R3: two Apps, same SEQ but different payload, must both go through");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    cc_app_session_t sa={0}, sb={0};
    cc_link_app_session_open(&sa);
    cc_link_app_session_open(&sb);
    uint8_t k1 = 0x01, k2 = 0x02;

    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &k1, 1);
    app_req(2, &sb, CC_T_KEYMAP_GET, 1, &k2, 1);
    stub_advance(20, 1);

    int n = drain_wire(w, 16);
    check(n==1,"App 2 waits until App 1 query is answered, got %d",n);
    if(n==1) {
        uint16_t first=w[0].seq;check(w[0].pl[0]==1,"first App payload");
        uint8_t response[9]={60,62,64,65,67,69,71,72,1};
        fpga_send(CC_T_KEYMAP_RSP,102,response,9,false);stub_advance(6,1);
        n=drain_wire(w,16);check(n==1 && w[0].pl[0]==2 && w[0].seq!=first,
                                "second App gets independent queued request");
    }
    check(cc_link_stats()->app_bad_payload == 0,
          "no BAD_PAYLOAD may be raised between two different sessions (app_bad_payload=%u)",
          cc_link_stats()->app_bad_payload);
    case_end();
}

static void case_r3_reconnect_does_not_hit_old_cache(void)
{
    case_begin("R3: after a reconnect the old session's cache must be unreachable");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    cc_app_session_t sc={0};
    cc_link_app_session_open(&sc);
    uint8_t key = 0x01;
    app_req(1, &sc, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(6, 1);
    int n = drain_wire(w, 16);
    check(n == 1, "the first connection must transmit the request, got %d", n);

    uint8_t response[9]={60,62,64,65,67,69,71,72,1};
    fpga_send(CC_T_KEYMAP_RSP,102,response,9,false);stub_advance(6,1);
    /* The client drops and reconnects with the same SEQ and payload. */
    cc_link_app_session_open(&sc);
    s_app_n = 0;
    app_req(1, &sc, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(10, 1);
    n = drain_wire(w, 16);
    check(n == 1, "the reconnected client's request must be transmitted again, got %d", n);
    if (n == 1) {
        check((w[0].type & 0x7Fu) == CC_T_KEYMAP_GET, "the new session's frame must be a KEYMAP_GET");
    }
    check(cc_link_stats()->app_replays == 0,
          "the new session must not be answered from the old cache (app_replays=%u)",
          cc_link_stats()->app_replays);
    case_end();
}

/* ------------------------------------------------------------------- R4 ---- */

static const uint8_t s_dirty_prefix[8] = {0xA5, 0x5A, 0x01, 0x01, 0x00,
                                          0x04, 0x28, 0x00}; /* LEN=40, little endian */

static void case_r4_cts_is_the_tx_direction_only(void)
{
    case_begin("R4: CTS (FPGA -> us) must not pause the RECEIVE-side frame timer");
    reset_link();
    stub_gpio_force_level(CCOMM_PIN_CTS, 1); /* stop transmitting to us */
    stub_gpio_force_level(CCOMM_PIN_RTS, 0); /* we are NOT holding the peer off */

    stub_uart_inject(s_dirty_prefix, sizeof(s_dirty_prefix));
    stub_advance(150, 1);
    check(cc_link_stats()->rx_incomplete_timeouts >= 1,
          "the %u ms incomplete-frame timer must keep running with only CTS high "
          "(rx_incomplete_timeouts=%u)",
          (unsigned)CC_INCOMPLETE_FRAME_MS, cc_link_stats()->rx_incomplete_timeouts);

    uint8_t lp[3] = {0x41, 0x42, 0x43};
    fpga_send(CC_T_LOG, 1, lp, 3, false);
    stub_advance(20, 1);
    check(s_bcast_n == 1,
          "the complete frame sitting behind the abandoned prefix must still be delivered "
          "(%d delivered)", s_bcast_n);
    case_end();
}

static void case_r4_rts_is_the_rx_direction(void)
{
    case_begin("R4: RTS (us -> FPGA) pauses the RECEIVE-side frame timer");
    reset_link();
    stub_gpio_force_level(CCOMM_PIN_RTS, 1); /* we hold the peer off */
    stub_gpio_force_level(CCOMM_PIN_CTS, 0); /* the peer lets us transmit */

    stub_uart_inject(s_dirty_prefix, sizeof(s_dirty_prefix));
    stub_advance(150, 1);
    check(cc_link_stats()->rx_incomplete_timeouts == 0,
          "the incomplete-frame timer must be suspended while we backpressure "
          "(rx_incomplete_timeouts=%u)", cc_link_stats()->rx_incomplete_timeouts);

    uint8_t lp[3] = {0x41, 0x42, 0x43};
    fpga_send(CC_T_LOG, 1, lp, 3, false);
    stub_advance(20, 1);
    check(s_bcast_n == 0, "nothing may be parsed from a stream we are backpressuring");

    stub_gpio_force_level(CCOMM_PIN_RTS, 0);
    stub_advance(150, 1);
    check(cc_link_stats()->rx_incomplete_timeouts >= 1,
          "releasing RTS must restart and then expire the timer");
    check(s_bcast_n == 1,
          "the frame behind the abandoned prefix must be delivered after the pause "
          "(%d delivered)", s_bcast_n);
    case_end();
}

static void case_r4_ack_timer_excludes_cts_pause(void)
{
    case_begin("R4: a CTS pause is not charged to the ACK timer");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    cc_app_session_t sa={0};
    cc_link_app_session_open(&sa);
    uint8_t key = 0x31;
    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(8, 1);
    int n = drain_wire(w, 16);
    check(n == 1, "expected 1 transmission before the pause, got %d", n);
    if (n != 1) {
        case_end();
        return;
    }
    uint16_t seq0 = w[0].seq;

    /* A long pause: 3000 ms of CTS high starting ~5 ms after the transmission. */
    stub_gpio_force_level(CCOMM_PIN_CTS, 1);
    stub_advance(10, 1);
    stub_advance(3000, 1);
    check(drain_wire(w, 16) == 0, "nothing may be transmitted while CTS is high");

    stub_gpio_force_level(CCOMM_PIN_CTS, 0);
    stub_advance(20, 1);
    check(drain_wire(w, 16) == 0,
          "after CTS is released the ACK window must continue with its REMAINING "
          "time, not expire at once");

    stub_advance(60, 1);
    n = drain_wire(w, 16);
    check(n == 1 && w[0].seq == seq0,
          "the retransmission must arrive 50 ms of UNPAUSED time after the original "
          "(got %d frame(s))", n);
    case_end();
}

static void case_r4_tx_wait_timeout_is_not_sent(void)
{
    case_begin("R4: a timed-out uart_wait_tx_done must not count as transmitted");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);

    const uint32_t tx_frames_before = cc_link_stats()->tx_frames;
    cc_app_session_t sa={0};
    cc_link_app_session_open(&sa);
    uint8_t key = 0x41;

    stub_uart_set_tx_wait(100, true, 1); /* the next TX-done wait stalls 100 ms and TIMES OUT */
    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(130, 1);

    int n = drain_wire(w, 16);
    check(n == 1, "the bytes did reach the UART, expected 1 frame, got %d", n);
    check(cc_link_stats()->tx_frames == tx_frames_before,
          "a frame whose TX-done wait timed out must NOT be counted as transmitted "
          "(tx_frames went %u -> %u)", tx_frames_before, cc_link_stats()->tx_frames);
    check(cc_link_stats()->tx_flow_stalls >= 1, "the unfinished TX must be counted as a stall");

    uint16_t seq0 = (n == 1) ? w[0].seq : 0;
    stub_advance(60, 1); /* the retry is only allowed once the ACK window may start */
    n = drain_wire(w, 16);
    check(n == 1, "the request must still be retransmitted after the failed TX, got %d", n);
    if (n == 1 && seq0) {
        check(w[0].seq == seq0, "the retry must reuse UART SEQ %u, got %u", seq0, w[0].seq);
    }
    check(cc_link_stats()->tx_frames == tx_frames_before + 1u,
          "only the transmission that really completed may be counted "
          "(tx_frames=%u, expected %u)", cc_link_stats()->tx_frames,
          tx_frames_before + 1u);
    case_end();
}

static void case_r4_tx_wait_does_not_hold_the_rx_lock(void)
{
    case_begin("R4: the TX wait must not hold the lock the RX parser needs");
    reset_link();
    check(bring_up(), "sanity: the handshake must succeed first");
    wframe_t w[16];
    (void)drain_wire(w, 16);
    const int broadcast_before=s_bcast_n;

    cc_app_session_t sa={0};
    cc_link_app_session_open(&sa);
    uint8_t key = 0x51;

    stub_uart_set_tx_wait(300, false, 1); /* the next TX-done wait blocks 300 ms, then succeeds */
    app_req(1, &sa, CC_T_KEYMAP_GET, 1, &key, 1);
    stub_advance(20, 1); /* drained: the TX task is now inside the 300 ms wait */

    uint32_t before = stub_uart_read_calls();
    stub_advance(200, 1);
    uint32_t during = stub_uart_read_calls() - before;
    check(during >= 50,
          "the RX task must keep reading while the TX waits for the UART "
          "(%u RX reads in 200 ms, expected ~200)", during);

    uint8_t lp[3] = {0x51, 0x52, 0x53};
    fpga_send(CC_T_LOG, 102, lp, 3, false);
    stub_advance(60, 1);
    check(s_bcast_n == broadcast_before+1,
          "an FPGA frame that arrives during the TX wait must be parsed, not stalled "
          "(%d delivered)", s_bcast_n);
    case_end();
}

static void case_ack_payload_restores_app_seq(void)
{
    case_begin("UART ACK payload is mapped back to the App SEQ, including retry");
    reset_link();check(bring_up(),"handshake");
    wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    const uint8_t map[9]={60,62,64,65,67,69,71,72,1};
    app_req(3,&session,CC_T_KEYMAP_SET,60000,map,sizeof(map));
    stub_advance(8,1);int n=drain_wire(w,8);
    check(n==1,"one control frame on UART");
    if(n==1){
        fpga_ack(102,w[0].seq,CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
        check(s_app_n==1 && s_app[0].app==3,"ACK routed to requester only");
        check(s_app_n==1 && s_app[0].seq==60000 && cc_rd_u16(s_app[0].pl)==60000,
              "both frame SEQ and acked_seq payload must be original App SEQ");
        app_req(3,&session,CC_T_KEYMAP_SET,60000,map,sizeof(map));
        check(s_app_n==2 && cc_rd_u16(s_app[1].pl)==60000,"cached ACK preserves mapped App SEQ");
    }
    case_end();
}

static void case_cache_generation_and_full_response(void)
{
    case_begin("cache completion replaces pending; generation and full responses survive");
    cc_rx_dedup_t d;cc_rx_dedup_reset(&d);
    const uint16_t hash=123;
    cc_rx_dedup_record(&d,1,CC_T_KEYMAP_SET,42,hash,CC_ACK_PENDING);
    cc_rx_dedup_record(&d,1,CC_T_KEYMAP_SET,42,hash,CC_ACK_OK);
    uint8_t result[CC_MAX_PAYLOAD];for(unsigned i=0;i<sizeof(result);i++) result[i]=(uint8_t)i;
    cc_rx_dedup_set_result(&d,1,CC_T_KEYMAP_SET,42,CC_T_STATUS,result,sizeof(result));
    uint8_t status,type;const uint8_t *body;uint16_t len;
    bool got=cc_rx_dedup_get(&d,1,CC_T_KEYMAP_SET,42,hash,&status,&type,&body,&len);
    check(got && status==CC_ACK_OK,"completed result replaces pending entry");
    check(got && len==sizeof(result) && memcmp(body,result,sizeof(result))==0,
          "cache must preserve full legal response, not truncate at 16 bytes");
    cc_rx_dedup_reset(&d);d.frames=65535;
    cc_rx_dedup_record(&d,1,CC_T_KEYMAP_SET,2,hash,CC_ACK_OK);
    check(cc_rx_dedup_check(&d,1,CC_T_KEYMAP_SET,2,hash)==CC_RXC_REPLAY,
          "cache generations must not truncate at 65536");
    case_end();
}

/* ------------------------------------------------------------------ main --- */

static void case_app_device_metadata(void)
{
    case_begin("App device metadata after internal handshake");
    reset_link();
    check(bring_up(), "internal handshake succeeds");
    int before = s_bcast_n;
    fpga_hello_ack(102, 0x003f, 6);
    stub_advance(10, 1);
    check(s_bcast_n == before + 1 && (s_bcast_type & 0x7f) == CC_T_HELLO_ACK,
          "subsequent valid HELLO_ACK reaches the App capability display");
    check(s_bcast_len==6 && s_bcast_payload[2]==1 && s_bcast_payload[3]==7 && cc_rd_u16(s_bcast_payload+4)==0x003f,
          "FPGA1.7 and both POST03 capability bits pass through unchanged");
    before = s_bcast_n;
    fpga_hello_ack(103, 0x0008, 5);
    stub_advance(10, 1);
    check(s_bcast_n == before, "short metadata is not forwarded as capabilities");
    case_end();
}


static void case_reconnect_inflight_and_frame_isolation(void)
{
    case_begin("closed generation cannot receive inflight response; client frames isolated");
    reset_link();check(bring_up(),"handshake");wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t a={0},b={0};cc_link_app_session_open(&a);cc_link_app_session_open(&b);
    app_req(246,&a,CC_T_KEYMAP_GET,17,NULL,0);stub_advance(8,1);
    check(drain_wire(w,8)==1,"old BLE query transmitted");
    cc_link_app_session_open(&a);
    const uint8_t map[9]={60,62,64,65,67,69,71,72,2};
    fpga_send(CC_T_KEYMAP_RSP,102,map,9,false);stub_advance(8,1);
    check(s_app_n==0,"old response not routed to reconnected BLE app_id");
    uint8_t raw[CC_MAX_FRAME];size_t n=cc_build(raw,CC_T_KEYMAP_GET,19,NULL,0,false);
    cc_link_on_app_frame(246,&a,raw,5);
    cc_link_on_app_frame(4,&b,raw+5,n-5);
    stub_advance(8,1);check(drain_wire(w,8)==0,"partial frames from different clients never combine");
    app_req(246,&a,CC_T_KEYMAP_GET,17,NULL,0);stub_advance(8,1);
    check(drain_wire(w,8)==1,"same App SEQ in new generation gets a fresh request");
    fpga_send(CC_T_KEYMAP_RSP,103,map,9,false);stub_advance(8,1);
    check(s_app_n==1 && s_app[0].app==246 && s_app[0].seq==17,"new response reaches new generation");
    case_end();
}
static void case_binary_ble_frames(void)
{
    case_begin("actual C BLE fragments all payload lengths and MTUs");
    const uint16_t mtus[]={23,64,247,517};uint8_t payload[512],raw[CC_MAX_FRAME],part[514];
    for(unsigned i=0;i<512;i++)payload[i]=(uint8_t)(i*31+7);
    for(unsigned m=0;m<4;m++)for(unsigned len=0;len<=512;len++){
        size_t n=cc_build(raw,CC_T_SCORE_CHUNK,54321,payload,(uint16_t)len,true);
        cc_ble_rx_t rx;cc_ble_rx_reset(&rx);unsigned cap=mtus[m]-6,total=(unsigned)((n+cap-1)/cap);
        for(unsigned i=0;i<total;i++){
            size_t part_n=cc_ble_fragment(raw,n,mtus[m],(uint8_t)i,part);
            check(part_n>3 && part_n<=mtus[m]-3,"bounded actual ATT part");
            int rc=cc_ble_rx_accept(&rx,part,part_n,mtus[m],i*10);
            check(rc==(i+1==total ? 1 : 0),"complete only after all fragments");
        }
        check(rx.used==n && memcmp(rx.bytes,raw,n)==0,"full byte identity including CRC");
    }
    size_t n=cc_build(raw,CC_T_SCORE_CHUNK,8,payload,512,true);cc_ble_rx_t rx;cc_ble_rx_reset(&rx);
    size_t p0=cc_ble_fragment(raw,n,23,0,part);check(cc_ble_rx_accept(&rx,part,p0,23,0)==0,"first part");
    size_t p1=cc_ble_fragment(raw,n,23,1,part);check(cc_ble_rx_accept(&rx,part,p1,23,1000)==-1,"interfragment timeout");
    cc_ble_fragment(raw,n,23,0,part);cc_ble_rx_accept(&rx,part,p0,23,2000);
    cc_ble_fragment(raw,n,23,2,part);check(cc_ble_rx_accept(&rx,part,p1,23,2001)==-1,"missing fragment");
    cc_ble_fragment(raw,n,23,0,part);cc_ble_rx_accept(&rx,part,p0,23,3000);
    cc_ble_fragment(raw,n,23,1,part);cc_ble_rx_accept(&rx,part,p1,23,3001);
    check(cc_ble_rx_accept(&rx,part,p1,23,3002)==-1,"duplicate intermediate fragment");
    n=cc_build(raw,CC_T_STATUS_REQ,9,NULL,0,false);size_t k=cc_ble_fragment(raw,n,23,0,part);
    part[k-1]^=1;check(cc_ble_rx_accept(&rx,part,k,23,4000)==-1,"bad CRC never reaches business");
    part[k-1]^=1;check(cc_ble_rx_accept(&rx,part,k,23,4001)==1,"valid first fragment recovers");
    case_end();
}

static void case_fpga_parameter_routing(void)
{
    case_begin("FPGA parameter GET unlocks App and SET waits for real ACK/readback");
    reset_link();check(bring_up(),"handshake");
    wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    uint8_t id=CC_P_FX_MODE;
    s_param_capture=true;
    app_req(4,&session,CC_T_PARAM_GET,800,&id,1);
    stub_advance(8,1);int n=drain_wire(w,8);
    check(s_app_n==0,"FPGA effect GET must not be answered locally as PENDING/zero");
    check(n==1 && (w[0].type&127)==CC_T_PARAM_GET && w[0].len==1 && w[0].pl[0]==id,
          "effect GET reaches the real UART transaction path");
    if(n!=1){s_param_capture=false;case_end();return;}
    uint8_t answer[6]={CC_P_FX_MODE,CC_ACK_OK,0,0,0,0};
    fpga_send(CC_T_PARAM_RSP,102,answer,6,false);stub_advance(6,1);
    check(s_app_n==1 && s_app[0].seq==800 && s_app[0].pl[1]==CC_ACK_OK,
          "FPGA readback restores App SEQ and OK, enabling write");
    uint8_t value[5]={CC_P_FX_MODE,1,0,0,0};
    app_req(4,&session,CC_T_PARAM_SET,900,value,5);
    stub_advance(8,1);n=drain_wire(w,8);
    check(s_app_n==1,"SET cannot claim local success before FPGA confirmation");
    check(n==1 && (w[0].type&127)==CC_T_PARAM_SET && (w[0].type&128) &&
          w[0].len==5 && memcmp(w[0].pl,value,5)==0,"effect SET forwards exact payload requesting ACK");
    if(n!=1){s_param_capture=false;case_end();return;}
    fpga_ack(103,w[0].seq,CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
    check(s_app_n==2 && s_app[1].type==CC_T_ACK && s_app[1].seq==900 &&
          cc_rd_u16(s_app[1].pl)==900,"real SET ACK restores App header and payload SEQ");
    app_req(4,&session,CC_T_PARAM_GET,901,&id,1);
    stub_advance(8,1);n=drain_wire(w,8);
    check(n==1 && (w[0].type&127)==CC_T_PARAM_GET,"post-write GET reaches FPGA");
    /* RTL emits SET ACK then PARAM_RESULT. A delayed result must not consume
     * the subsequent GET, which requires the six-byte PARAM_RSP value. */
    uint8_t result[4]={CC_P_FX_MODE,CC_ACK_OK,0,0};
    fpga_send(CC_T_PARAM_RESULT,104,result,4,false);stub_advance(6,1);
    check(s_app_n==2,"delayed SET result cannot satisfy the readback GET");
    answer[2]=1;fpga_send(CC_T_PARAM_RSP,105,answer,6,false);stub_advance(6,1);
    check(s_app_n==3 && s_app[2].seq==901 && s_app[2].pl[2]==1,"actual updated value returned");
    s_param_capture=false;
    int before=s_app_n;app_req(4,&session,CC_T_PARAM_SET,900,value,5);
    stub_advance(8,1);n=drain_wire(w,8);
    check(n==0 && s_app_n==before+1 && s_app[before].type==CC_T_ACK,
          "duplicate SET replays ACK without executing twice");
    case_end();
}

static void case_parameter_owners_and_failures(void)
{
    case_begin("all FPGA parameter owners proxy; ESP reads and failed writes stay truthful");
    reset_link();check(bring_up(),"handshake");
    wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    size_t count;const cc_param_row_t *rows=cc_param_table(&count);
    uint16_t device_seq=102;
    for(size_t i=0;i<count;i++) {
        const cc_param_row_t *r=&rows[i];
        if(r->owner==CC_PARAM_OWNER_ESP)continue;
        int before=s_app_n;uint16_t seq=(uint16_t)(1000+i);
        app_req(4,&session,CC_T_PARAM_GET,seq,&r->id,1);
        stub_advance(8,1);int n=drain_wire(w,8);
        check(n==1 && (w[0].type&127)==CC_T_PARAM_GET && w[0].pl[0]==r->id,
              "parameter %02x owner %d must reach FPGA",r->id,r->owner);
        check(s_app_n==before,"no local fabricated parameter response %02x",r->id);
        if(n==1) {
            uint8_t response[6]={r->id,CC_ACK_OK,0,0,0,0};
            uint32_t value=r->id==CC_P_BEND_CENTS_Q8 ? (uint32_t)-12800 : 1234u;
            cc_wr_u32(response+2,value);
            fpga_send(CC_T_PARAM_RSP,device_seq++,response,6,false);stub_advance(6,1);
            check(s_app_n==before+1 && s_app[before].seq==seq &&
                  memcmp(s_app[before].pl,response,6)==0,"exact FPGA parameter readback %02x",r->id);
        }
    }
    /* HOLD01 is FPGA-owned: forward both legal values and its real result. */
    for(uint8_t hold=0;hold<2;hold++) {
        uint8_t request[5]={CC_P_KEY_HOLD,hold,0,0,0};
        int before=s_app_n;
        app_req(4,&session,CC_T_PARAM_SET,(uint16_t)(1080+hold),request,5);
        stub_advance(8,1);int n=drain_wire(w,8);
        check(n==1 && w[0].pl[0]==CC_P_KEY_HOLD && w[0].pl[1]==hold && s_app_n==before,
              "hold SET %d forwards without local success",hold);
        if(n==1) {
            fpga_ack(device_seq++,w[0].seq,CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
            check(s_app_n==before+1 && s_app[before].type==CC_T_ACK,"hold SET awaits FPGA ACK");
        }
    }
    for(uint8_t id=CC_P_RECORD_RATE_HZ;id<=CC_P_RECORD_CHANNELS;id++) {
        int before=s_app_n;int32_t expected=0;cc_param_local_get(id,&expected);
        app_req(4,&session,CC_T_PARAM_GET,(uint16_t)(1100+id),&id,1);
        stub_advance(8,1);
        check(drain_wire(w,8)==0 && s_app_n==before+1 && s_app[before].pl[1]==CC_ACK_OK &&
              cc_rd_u32(s_app[before].pl+2)==(uint32_t)expected,"ESP recording format %02x remains local",id);
    }
    uint8_t invalid[5]={CC_P_DELAY_SAMPLES,0,32,0,0}; /* 8192 exceeds FPGA1.6 max4095. */
    int before=s_app_n;app_req(4,&session,CC_T_PARAM_SET,1200,invalid,5);
    stub_advance(8,1);int n=drain_wire(w,8);
    check(n==1 && s_app_n==before,"FPGA validates runtime delay limit, not stale ESP table");
    if(n==1){
        fpga_ack(device_seq++,w[0].seq,CC_ACK_BAD_PAYLOAD,CC_T_NACK);stub_advance(6,1);
        check(s_app_n==before+1 && s_app[before].type==CC_T_NACK &&
              cc_rd_u16(s_app[before].pl)==1200 && s_app[before].pl[2]==CC_ACK_BAD_PAYLOAD,
              "FPGA rejection reaches App with original request SEQ");
    }
    uint8_t id=CC_P_DELAY_SAMPLES;
    app_req(4,&session,CC_T_PARAM_GET,1201,&id,1);stub_advance(8,1);n=drain_wire(w,8);
    if(n==1){
        uint8_t response[6]={CC_P_DELAY_SAMPLES,CC_ACK_OK,0x60,9,0,0};
        fpga_send(CC_T_PARAM_RSP,device_seq++,response,6,false);stub_advance(6,1);
        check(cc_rd_u32(s_app[s_app_n-1].pl+2)==2400,"readback after rejected write retains FPGA value");
    }else check(false,"GET after rejection still forwarded");
    reset_link();cc_app_session_t down={0};cc_link_app_session_open(&down);
    id=CC_P_FX_MODE;app_req(4,&down,CC_T_PARAM_GET,1300,&id,1);
    check(s_app_n==1 && s_app[0].type==CC_T_PARAM_RSP && s_app[0].pl[1]==CC_ACK_PENDING,
          "link-down GET stays PENDING and cannot enable writing");
    uint8_t value[5]={CC_P_FX_MODE,1,0,0,0};app_req(4,&down,CC_T_PARAM_SET,1301,value,5);
    check(s_app_n==2 && s_app[1].type==CC_T_NACK && s_app[1].pl[2]==CC_ACK_PENDING,
          "link-down SET cannot claim success");
    case_end();
}

static void case_record_status_lifecycle(void)
{
    case_begin("confirmed REC_STATUS drives real recorder lifecycle across recordings");
    reset_link();check(bring_up(),"handshake");cc_rec_init();
    uint16_t seq=102;uint8_t status[16]={1},audio[14]={0};
    cc_wr_u16(audio+8,123);cc_wr_u16(audio+10,456);cc_wr_u16(audio+12,789);
    fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(cc_rec_active(),"FPGA START confirmation marks ESP recording active");
    fpga_send(CC_T_AUDIO_DATA,seq++,audio,sizeof(audio),false);stub_advance(6,1);
    check(cc_rec_pcm_bytes()==6,"first recording accepts three real samples");
    fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(cc_rec_pcm_bytes()==6,"querying running state never erases cached audio");
    status[0]=2;fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(!cc_rec_active() && cc_rec_pcm_bytes()==6,"STOP confirmation freezes the tail");
    status[0]=1;fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(cc_rec_active() && cc_rec_pcm_bytes()==0,"second START resets previous recording cache");
    cc_wr_u16(audio+8,321);
    fpga_send(CC_T_AUDIO_DATA,seq++,audio,sizeof(audio),false);stub_advance(6,1);
    uint8_t pcm[6]={0};cc_rec_read(0,pcm,sizeof(pcm));
    check(cc_rec_pcm_bytes()==6 && cc_rd_u16(pcm)==321,"second WAV contains only current-session samples");
    status[0]=3;fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(cc_rec_active() && cc_rec_pcm_bytes()==6,"overflow remains an active recording, without reset");
    status[0]=0;fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(!cc_rec_active() && cc_rec_pcm_bytes()==0,"confirmed CLEAR resets cached recording");
    case_end();
}

static void case_record_stream_outlives_http_cache(void)
{
    case_begin("complete PCM forwarding is independent of the small HTTP preview");
    reset_link();check(bring_up(),"handshake");cc_rec_init();cc_rec_reset();
    cc_link_recording_consumers(true);
    uint16_t seq=102;uint32_t total=0;uint8_t status[16]={1};
    fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    /* Four seconds and a short tail, all received through the real UART parser
     * and observer. Cache exhaustion must never truncate or synthesize a gap
     * in the canonical stream delivered to the network sink. */
    for(unsigned packet=0;packet<257;packet++){
        unsigned count=packet==256 ? 17 : 250;uint8_t audio[508]={0};
        cc_wr_u32(audio,total);cc_wr_u32(audio+4,total);
        for(unsigned i=0;i<count;i++)cc_wr_u16(audio+8+2*i,(uint16_t)((total+i)*31u));
        int before=s_bcast_n;uint16_t expected_seq=seq++;
        fpga_send(CC_T_AUDIO_DATA,expected_seq,audio,8+count*2,false);stub_advance(6,1);
        check(s_bcast_n==before+1 && s_bcast_type==CC_T_AUDIO_DATA &&
              s_bcast_seq==expected_seq && s_bcast_len==8+count*2 &&
              !memcmp(s_bcast_payload,audio,s_bcast_len),"packet %u forwarded byte-for-byte",packet);
        total+=count;
    }
    check(total==64017 && cc_rec_stats()->next_index==total,"all source samples observed");
    check(cc_rec_capacity_samples()==CC_REC_MAX_SAMPLES &&
          cc_rec_pcm_bytes()==2*CC_REC_MAX_SAMPLES,"only the auxiliary cache is bounded");
    check(cc_rec_stats()->dropped==total-CC_REC_MAX_SAMPLES,"local cache exhaustion accounted separately");
    status[0]=2;fpga_send(CC_T_REC_STATUS,seq++,status,sizeof(status),false);stub_advance(6,1);
    check(!cc_rec_active(),"normal STOP remains available after a full cache");
    case_end();
}

static void case_challenge_snapshot_proxy(void)
{
    case_begin("POST03 challenge: bounded semantic proxy, exact pages, dedup and recording priority");
    reset_link();check(bring_up(),"handshake");
    cc_rec_init();cc_rec_reset();
    wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    const uint16_t token=0x4a31;
    uint8_t state[32]={3,0,0x34,0x12,0xef,0xbe,0x40,0xe2,1,0,0xb0,0xee,1,0,
                       3,0,2,0,1,0,4,0,2,0,5,0,0x30,0x11,0,10,0,0x15};
    uint8_t meta[12]={9,2,0x23,1,90,0,128,0,24,0,0,0};
    uint8_t pages[16][16]={{0}};
    for(unsigned page=0;page<16;page++) {
        uint8_t *p=pages[page];p[1]=(uint8_t)page;cc_wr_u16(p+2,token);
        if(page==0){p[4]=1;p[5]=16;cc_wr_u16(p+6,0x1234);cc_wr_u32(p+8,0x12345678);cc_wr_u16(p+12,0xbeef);cc_wr_u16(p+14,64);}
        else if(page<=3){unsigned off=(page-1)*12;unsigned len=page==3?8:12;memcpy(p+4,state+off,len);}
        else if(page==4)memcpy(p+4,meta,12);
        else for(unsigned i=0;i<6;i++){unsigned row=(page-5)*6+i;if(row<64)cc_wr_u16(p+4+i*2,(uint16_t)((1u<<(row%8)) | ((row%3==0?1u:0u)<<((row%8)+8))));}
    }
    uint16_t fpga_seq=102;
    s_challenge_capture=true;
    for(unsigned page=0;page<16;page++) {
        uint8_t request[4]={(uint8_t)(page!=0),(uint8_t)page,0,0};
        if(page)cc_wr_u16(request+2,token);
        int before=s_app_n;app_req(4,&session,CC_T_CHALLENGE_GET,(uint16_t)(2000+page),request,4);
        stub_advance(8,1);int n=drain_wire(w,8);
        check(n==1 && w[0].type==CC_T_CHALLENGE_GET && w[0].len==4 && memcmp(w[0].pl,request,4)==0,"page %u exact 4B request without ACK flag",page);
        check(s_app_n==before,"no fabricated challenge success page %u",page);
        if(page==0){
            uint8_t other[4]={1,1,0x31,0x4a};
            cc_app_session_t other_session={0};cc_link_app_session_open(&other_session);
            app_req(5,&other_session,CC_T_CHALLENGE_GET,1,other,4);
            check(s_app_n==before+1 && s_app[before].type==CC_T_CHALLENGE_RSP && s_app[before].pl[0]==CC_ACK_BUSY,"second telemetry request cannot queue");
            before=s_app_n;
            fpga_send(CC_T_CHALLENGE_RSP,fpga_seq++,pages[1],16,true);stub_advance(6,1);
            check(s_app_n==before,"wrong page cannot consume capture");
        }
        fpga_send(CC_T_CHALLENGE_RSP,fpga_seq++,pages[page],16,true);stub_advance(6,1);
        check(s_app_n==before+1 && s_app[before].seq==2000+page && s_app[before].type==CC_T_CHALLENGE_RSP && s_app[before].len==16 && memcmp(s_app[before].pl,pages[page],16)==0,"page %u exact 16B real result mapped to App SEQ",page);
        check(drain_wire(w,8)==0,"response-only 47 emits no ACK");
    }
    s_challenge_capture=false;
    uint8_t request[4]={1,15,0x31,0x4a};int before=s_app_n;
    app_req(4,&session,CC_T_CHALLENGE_GET,2015,request,4);stub_advance(8,1);
    check(drain_wire(w,8)==0 && s_app_n==before+1 && memcmp(s_app[before].pl,pages[15],16)==0,"same App SEQ replays original full challenge result");
    request[1]=14;app_req(4,&session,CC_T_CHALLENGE_GET,2015,request,4);
    check(s_app[s_app_n-1].pl[0]==CC_ACK_BAD_PAYLOAD,"same SEQ changed page rejected");
    request[1]=0;cc_wr_u16(request+2,token);
    before=s_app_n;app_req(4,&session,CC_T_CHALLENGE_GET,2016,request,4);stub_advance(8,1);(void)drain_wire(w,8);
    uint8_t wrong[16];memcpy(wrong,pages[0],16);cc_wr_u16(wrong+2,token+1);
    fpga_send(CC_T_CHALLENGE_RSP,fpga_seq++,wrong,16,false);stub_advance(6,1);
    check(s_app_n==before,"wrong successful token cannot complete query");
    fpga_send(CC_T_CHALLENGE_RSP,(uint16_t)(fpga_seq-1),pages[0],16,false);stub_advance(6,1);
    check(s_app_n==before,"duplicate FPGA sequence cannot complete a newer challenge query");
    wrong[0]=CC_ACK_STALE_SEQ;fpga_send(CC_T_CHALLENGE_RSP,fpga_seq++,wrong,16,false);stub_advance(6,1);
    check(s_app_n==before+1 && memcmp(s_app[before].pl,wrong,16)==0,"real STALE with current device token retained");
    app_req(4,&session,CC_T_CHALLENGE_GET,2016,request,4);
    check(s_app[s_app_n-1].pl[0]==CC_ACK_STALE_SEQ,"STALE semantic result replays unchanged");
    request[0]=0;request[1]=1;request[2]=request[3]=0;
    app_req(4,&session,CC_T_CHALLENGE_GET,2017,request,4);
    check(s_app[s_app_n-1].len==16 && s_app[s_app_n-1].pl[0]==CC_ACK_BAD_PAYLOAD,"malformed capture gets 16B semantic error");
    request[1]=0;cc_rec_start(CC_REC_RATE_HZ);
    app_req(4,&session,CC_T_CHALLENGE_GET,2018,request,4);stub_advance(8,1);
    check(drain_wire(w,8)==0 && s_app[s_app_n-1].pl[0]==CC_ACK_BUSY,"active recording defers challenge with no UART backlog");
    cc_rec_reset();
    reset_link();cc_app_session_t down={0};cc_link_app_session_open(&down);
    app_req(4,&down,CC_T_CHALLENGE_GET,1,request,4);
    check(s_app_n==1 && s_app[0].type==CC_T_CHALLENGE_RSP && s_app[0].len==16 && s_app[0].pl[0]==CC_ACK_PENDING,"offline challenge is honest 16B PENDING");
    case_end();
}

static void case_wifi_reconnect_after_fpga_restart(void)
{
    case_begin("Wi-Fi resync after FPGA restart keeps metadata and waits for both HELLO replies");
    reset_link();check(bring_up(),"internal handshake");
    wframe_t w[8];(void)drain_wire(w,8);
    uint8_t status[3]={1,1,1};
    fpga_send(CC_T_STATUS,2000,status,sizeof(status),false);stub_advance(6,1);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    uint8_t hello[6]={3,1,1,0,0,0};
    app_req(57,&session,CC_T_HELLO,200,hello,sizeof(hello));
    app_req(57,&session,CC_T_STATUS_REQ,201,NULL,0);
    stub_advance(8,1);int n=drain_wire(w,8);
    check(n==1 && (w[0].type&0x7f)==CC_T_HELLO,"HELLO begins before queued status");
    if(n==1){
        uint16_t uart_seq=w[0].seq;
        fpga_ack(100,uart_seq,CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
        check(drain_wire(w,8)==0,"ACK alone cannot advance past missing HELLO metadata");
        int before=s_app_n,bcast=s_bcast_n;
        fpga_hello_ack(101,0x003f,6);stub_advance(6,1);
        bool metadata=s_bcast_n>bcast && (s_bcast_type&0x7f)==CC_T_HELLO_ACK;
        for(int i=before;i<s_app_n;i++)if((s_app[i].type&0x7f)==CC_T_HELLO_ACK && s_app[i].len==6)metadata=true;
        check(metadata,"a confirmed fresh HELLO after FPGA TX SEQ restart reaches App capabilities");
        n=drain_wire(w,8);
        check(n==1 && (w[0].type&0x7f)==CC_T_STATUS_REQ,"status proceeds after the complete handshake");
    }
    case_end();
}

static void case_wifi_retry_while_request_inflight(void)
{
    case_begin("Wi-Fi retry while UART result is still in flight is not a terminal PENDING");
    reset_link();check(bring_up(),"internal handshake");
    wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    uint8_t set[5]={0x27,1,0,0,0};
    app_req(57,&session,CC_T_PARAM_SET,300,set,sizeof(set));stub_advance(8,1);
    int n=drain_wire(w,8),before=s_app_n;
    check(n==1,"one original preset request reached UART");
    app_req(57,&session,CC_T_PARAM_SET,300,set,sizeof(set));
    check(s_app_n==before,"an unresolved retry does not falsely report an unimplemented preset");
    check(drain_wire(w,8)==0,"an unresolved retry does not execute a second UART request");
    if(n==1){
        fpga_ack(102,w[0].seq,CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
        check(s_app_n==before+1 && s_app[before].type==CC_T_ACK && s_app[before].pl[2]==CC_ACK_OK,"original preset completion is delivered normally");
    }
    case_end();
}

static void case_app_hello_pair_replay_and_validation(void)
{
    case_begin("proxied HELLO validates both parts, routes one owner and replays both results");
    reset_link();check(bring_up(),"internal handshake");
    wframe_t w[8];(void)drain_wire(w,8);
    cc_app_session_t session={0};cc_link_app_session_open(&session);
    uint8_t hello[6]={3,1,1,0,0,0};
    app_req(57,&session,CC_T_HELLO,400,hello,sizeof(hello));stub_advance(8,1);
    int n=drain_wire(w,8),before=s_app_n,broadcast=s_bcast_n;
    check(n==1,"one proxied HELLO on wire");
    if(n==1){
        fpga_hello_ack(102,63,5);stub_advance(6,1);
        check(s_app_n==before,"truncated capabilities cannot complete the request");
        fpga_hello_ack(103,63,6);stub_advance(6,1);
        fpga_ack(104,(uint16_t)(w[0].seq+1),CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
        check(s_app_n==before,"metadata and foreign ACK cannot confirm the request");
        app_req(57,&session,CC_T_HELLO,400,hello,sizeof(hello));
        check(s_app_n==before,"retry cannot expose unconfirmed partial metadata");
        fpga_ack(105,w[0].seq,CC_ACK_OK,CC_T_ACK);stub_advance(6,1);
        check(s_app_n==before+2 && s_app[before].app==57 && s_app[before].seq==400 &&
              s_app[before].type==CC_T_HELLO_ACK && s_app[before].len==6 &&
              s_app[before+1].type==CC_T_ACK && cc_rd_u16(s_app[before+1].pl)==400,
              "metadata-before-ACK produces capabilities and mapped confirmation for its owner");
        check(s_bcast_n==broadcast,"one App handshake does not replace other clients' capabilities");
        before=s_app_n;app_req(57,&session,CC_T_HELLO,400,hello,sizeof(hello));
        check(s_app_n==before+2 && s_app[before].type==CC_T_HELLO_ACK && s_app[before+1].type==CC_T_ACK,
              "completed HELLO retry replays metadata and ACK");
        check(drain_wire(w,8)==0,"completed retry does not re-execute FPGA handshake");
    }
    case_end();
}

static void case_orphaned_recording_stops_via_uart(void)
{
    case_begin("last Wi-Fi consumer loss stops real capture through the ordinary UART queue");
    reset_link();check(bring_up(),"handshake");cc_rec_init();
    cc_link_recording_consumers(true);
    wframe_t w[8];(void)drain_wire(w,8);
    uint8_t status[16]={1};fpga_send(CC_T_REC_STATUS,102,status,16,false);stub_advance(6,1);
    check(cc_rec_active(),"real device running state observed");
    stub_advance(20,1);check(drain_wire(w,8)==0,"remaining consumer keeps capture alive");
    cc_link_recording_consumers(false);stub_advance(10,1);
    int n=drain_wire(w,8);
    check(n==1 && (w[0].type&0x7f)==CC_T_REC_CTRL && w[0].len==1 && w[0].pl[0]==0,
          "last consumer loss sends exactly one real STOP");
    check(cc_rec_active(),"queued STOP is not treated as a device confirmation");
    if(n==1){
        fpga_ack(103,w[0].seq,CC_ACK_OK,CC_T_ACK);status[0]=2;
        fpga_send(CC_T_REC_STATUS,104,status,16,false);stub_advance(6,1);
        check(!cc_rec_active(),"actual stopped status ends orphan recording");
        stub_advance(1100,1);check(drain_wire(w,8)==0,"no repeated STOP after confirmation");
    }
    case_end();
}

static void case_esp_restart_during_recording(void)
{
    case_begin("ESP reboot detects existing FPGA audio and stops it without a phone");
    reset_link();check(bring_up(),"handshake");cc_rec_init();
    cc_link_recording_consumers(false);
    wframe_t w[8];(void)drain_wire(w,8);
    uint8_t audio[14]={0};cc_wr_u32(audio+4,4000000);cc_wr_u16(audio+8,123);
    fpga_send(CC_T_AUDIO_DATA,102,audio,sizeof(audio),false);stub_advance(10,1);
    check(cc_rec_active(),"live valid audio proves capture survived ESP restart");
    int n=drain_wire(w,8);
    check(n==1 && (w[0].type&0x7f)==CC_T_REC_CTRL && w[0].pl[0]==0,"boot with orphaned audio queues an actual STOP");
    case_end();
}

int main(void)
{
    printf("cc_link.c host stub harness (C-COMM/1 link layer)\n");
    printf("virtual clock, fiberized firmware tasks, no serial port is touched\n\n");

    check(cc_selftest()==0,"actual boot protocol selftest");
    case_r1_ack_then_device_info();
    case_r1_device_info_then_ack();
    case_r1_rejects_bad_answers();
    case_r1_stale_round_cannot_raise_new_round();
    case_r2_first_app_command_is_sent();
    case_r2_all_eight_slots();
    case_r2_retry_reuses_the_same_uart_seq();
    case_r3_two_apps_same_seq_same_payload();
    case_r3_two_apps_same_seq_different_payload();
    case_r3_reconnect_does_not_hit_old_cache();
    case_r4_cts_is_the_tx_direction_only();
    case_r4_rts_is_the_rx_direction();
    case_r4_ack_timer_excludes_cts_pause();
    case_r4_tx_wait_timeout_is_not_sent();
    case_r4_tx_wait_does_not_hold_the_rx_lock();
    case_ack_payload_restores_app_seq();
    case_cache_generation_and_full_response();
    case_queued_query_retry_and_semantic_identity();
    case_app_device_metadata();
    case_reconnect_inflight_and_frame_isolation();
    case_binary_ble_frames();
    case_fpga_parameter_routing();
    case_parameter_owners_and_failures();
    case_record_status_lifecycle();
    case_record_stream_outlives_http_cache();
    case_challenge_snapshot_proxy();
    case_wifi_reconnect_after_fpga_restart();
    case_wifi_retry_while_request_inflight();
    case_app_hello_pair_replay_and_validation();
    case_orphaned_recording_stops_via_uart();
    case_esp_restart_during_recording();

    printf("\n%d checks, %d failed\n", g_checks, g_fails);
    fflush(stdout);
    if (g_fails) {
        printf("LINK_HOST_TEST_RESULT: FAIL\n");
        return 1;
    }
    printf("LINK_HOST_TEST_RESULT: PASS\n");
    return 0;
}
