#include "cc_net.h"

#include <stdio.h>
#include <string.h>
#include <stdatomic.h>

#include "cc_link.h"
#include "cc_ble_frames.h"
#include "cc_param.h"
#include "cc_proto.h"
#include "cc_record.h"
#include "cc_wifi_config.h"
#include "cc_ws_outbox.h"
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include <errno.h>
#include <unistd.h>
#include "esp_event.h"
#include "esp_heap_caps.h"
#include "esp_http_server.h"
#include "esp_log.h"
#include "esp_netif.h"
#include "esp_timer.h"
#include "esp_wifi.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/queue.h"
#include "nvs.h"
#include "nvs_flash.h"

#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "host/ble_hs.h"
#include "host/util/util.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

static const char *TAG = "cc_net";

#define CC_NVS_NS "ccnet"
#define CC_MAX_WS_CLIENTS 4
#define CC_WS_MAX_FRAME CC_MAX_FRAME
#define CC_BLE_APP_ID 246
/* Combine already-queued complete messages without waiting to form a batch. */
#define CC_WS_BACKLOG_BATCH 1
static void ble_queue_response(const uint8_t *data,size_t len);

/* The App assets are generated into C by tools/gen_www_assets.py, which the
 * extra_scripts hook in platformio.ini runs before every build. ESP-IDF's
 * EMBED_FILES cannot be used here: PlatformIO compiles component sources itself
 * through SCons and cannot resolve IDF's generated .S files. */
#include "cc_www_assets.h"

static httpd_handle_t s_server;
static SemaphoreHandle_t s_ws_mutex;
static int s_ws_fds[CC_MAX_WS_CLIENTS];
/* The post-handshake callback runs after ESP-IDF marks the socket upgraded.
 * It sends bridge_hello immediately; the timer may retry an unsuccessful send. */
static bool s_ws_hello_pending[CC_MAX_WS_CLIENTS];
static bool s_ws_session_ready[CC_MAX_WS_CLIENTS];
static uint32_t s_ws_tick;
static cc_ws_outbox_t s_ws_outbox[CC_MAX_WS_CLIENTS];
static bool s_ws_work_queued;
static atomic_bool s_ws_consumers;
static uint32_t s_ws_overflows,s_ws_send_failures;
static void ws_drain(void *arg);
static bool ws_queue_locked(int slot,uint8_t type,const void *data,size_t len);
/* One App forward window (U1 §3) and one dedup window per WS client slot. The
 * ESP, not the App, allocates the UART SEQ space, so each client needs its own
 * session state to keep the mapping unambiguous. */
static cc_app_session_t s_ws_sessions[CC_MAX_WS_CLIENTS];
static cc_net_status_t s_status = {.rssi = 0};
static char s_sta_ssid[33];
static char s_sta_pass[65];
static esp_timer_handle_t s_sta_retry;
/* Association IDs are bounded by the four-client SoftAP configuration. The
 * timer task reads this too; no allocation is needed to track AP users. */
static atomic_uint s_ap_aids;
static char s_wifi_error[32];

/* ------------------------------------------------------------------ helpers */

static void nvs_get_creds(void)
{
    nvs_handle_t h;
    size_t len = sizeof(s_sta_ssid);
    if (nvs_open(CC_NVS_NS, NVS_READONLY, &h) != ESP_OK) {
        return;
    }
    if (nvs_get_str(h, "ssid", s_sta_ssid, &len) != ESP_OK) {
        s_sta_ssid[0] = 0;
    }
    len = sizeof(s_sta_pass);
    if (nvs_get_str(h, "pass", s_sta_pass, &len) != ESP_OK) {
        s_sta_pass[0] = 0;
    }
    nvs_close(h);
}

/* Named nvs_put_str on purpose: nvs_set_str() is the IDF function itself. */
static void nvs_put_str(const char *key, const char *value)
{
    nvs_handle_t h;
    if (nvs_open(CC_NVS_NS, NVS_READWRITE, &h) != ESP_OK) {
        return;
    }
    nvs_set_str(h, key, value);
    nvs_commit(h);
    nvs_close(h);
}

/* --------------------------------------------------------------------- wifi */

static void wifi_retry(void *arg)
{
    (void)arg;
    if (s_sta_ssid[0] && !s_status.sta_connected && !atomic_load(&s_ap_aids)) {
        esp_wifi_connect();
    }
}

static void wifi_schedule_retry(void)
{
    if (!s_sta_retry) return;
    esp_timer_stop(s_sta_retry);
    if (s_sta_ssid[0] && !s_status.sta_connected && !atomic_load(&s_ap_aids)) {
        esp_timer_start_once(s_sta_retry, 3000000);
    }
}

static void wifi_event_handler(void *arg, esp_event_base_t base, int32_t id, void *data)
{
    if (base == WIFI_EVENT && id == WIFI_EVENT_STA_START) {
        wifi_retry(NULL);
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) {
        s_status.sta_connected = false;
        s_status.sta_ip[0] = 0;
        s_status.rssi = 0;
        const wifi_event_sta_disconnected_t *ev = data;
        ESP_LOGW(TAG, "STA disconnected reason=%u, %s", ev ? (unsigned)ev->reason : 0u,
                 atomic_load(&s_ap_aids) ? "retry deferred while hotspot is in use" :
                 (s_sta_ssid[0] ? "retrying in 3 s" : "no saved network"));
        wifi_schedule_retry();
    } else if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
        ip_event_got_ip_t *ev = (ip_event_got_ip_t *)data;
        snprintf(s_status.sta_ip, sizeof(s_status.sta_ip), IPSTR, IP2STR(&ev->ip_info.ip));
        s_status.sta_connected = true;
        s_wifi_error[0]=0;if(s_sta_retry)esp_timer_stop(s_sta_retry);
        wifi_ap_record_t ap;
        if (esp_wifi_sta_get_ap_info(&ap) == ESP_OK) {
            s_status.rssi = ap.rssi;
        }
        ESP_LOGI(TAG, "STA up: %s rssi=%d", s_status.sta_ip, (int)s_status.rssi);
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_AP_STACONNECTED) {
        const wifi_event_ap_staconnected_t *ev = data;
        if (ev->aid < 32) atomic_fetch_or(&s_ap_aids, 1u << ev->aid);
        ESP_LOGI(TAG, "client joined the AP");
        if (!s_status.sta_connected && s_sta_ssid[0]) {
            /* Cancel both the delayed retry and any scan/connect already in
             * progress. Preserve an established LAN connection and credentials.
             * Explicit wifi_apply_sta() may still attempt a newly chosen LAN. */
            if (s_sta_retry) esp_timer_stop(s_sta_retry);
            esp_wifi_disconnect();
            ESP_LOGI(TAG, "STA automatic reconnect paused while hotspot is in use");
        }
    } else if (base == WIFI_EVENT && id == WIFI_EVENT_AP_STADISCONNECTED) {
        const wifi_event_ap_stadisconnected_t *ev = data;
        if (ev->aid < 32) atomic_fetch_and(&s_ap_aids, ~(1u << ev->aid));
        ESP_LOGW(TAG, "AP client disconnected reason=%u", (unsigned)ev->reason);
        wifi_schedule_retry();
    }
}

static void wifi_start(void)
{
    nvs_get_creds();

    ESP_ERROR_CHECK(esp_netif_init());
    ESP_ERROR_CHECK(esp_event_loop_create_default());
    esp_netif_t *ap_netif = esp_netif_create_default_wifi_ap();
    esp_netif_create_default_wifi_sta();

    wifi_init_config_t init_cfg = WIFI_INIT_CONFIG_DEFAULT();
    ESP_ERROR_CHECK(esp_wifi_init(&init_cfg));
    ESP_ERROR_CHECK(esp_event_handler_instance_register(WIFI_EVENT, ESP_EVENT_ANY_ID,
                                                       &wifi_event_handler, NULL, NULL));
    ESP_ERROR_CHECK(esp_event_handler_instance_register(IP_EVENT, IP_EVENT_STA_GOT_IP,
                                                       &wifi_event_handler, NULL, NULL));

    wifi_config_t ap_cfg;
    memset(&ap_cfg, 0, sizeof(ap_cfg));
    strlcpy((char *)ap_cfg.ap.ssid, CCOMM_WIFI_AP_SSID, sizeof(ap_cfg.ap.ssid));
    ap_cfg.ap.ssid_len = (uint8_t)strlen((char *)ap_cfg.ap.ssid);
    ap_cfg.ap.channel = 1;
    ap_cfg.ap.max_connection = CC_MAX_WS_CLIENTS;
    if (strlen(CCOMM_WIFI_AP_PASS) >= 8) {
        ap_cfg.ap.authmode = WIFI_AUTH_WPA2_PSK;
        strlcpy((char *)ap_cfg.ap.password, CCOMM_WIFI_AP_PASS, sizeof(ap_cfg.ap.password));
    } else {
        ap_cfg.ap.authmode = WIFI_AUTH_OPEN;
    }

    wifi_config_t sta_cfg;
    memset(&sta_cfg, 0, sizeof(sta_cfg));
    if (s_sta_ssid[0]) {
        memcpy(sta_cfg.sta.ssid, s_sta_ssid, strlen(s_sta_ssid));
        memcpy(sta_cfg.sta.password, s_sta_pass, strlen(s_sta_pass));
        sta_cfg.sta.threshold.authmode = s_sta_pass[0]?WIFI_AUTH_WPA2_PSK:WIFI_AUTH_OPEN;
    }

    ESP_ERROR_CHECK(esp_wifi_set_mode(WIFI_MODE_APSTA));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_AP, &ap_cfg));
    ESP_ERROR_CHECK(esp_wifi_set_config(WIFI_IF_STA, &sta_cfg));
    /* Use a narrow hotspot channel; recording needs 32 kB/s, not HT40 throughput. */
    ESP_ERROR_CHECK(esp_wifi_set_bandwidth(WIFI_IF_AP, WIFI_BW20));
    ESP_ERROR_CHECK(esp_wifi_start());
    /* Continuous FPGA recording must not wait for the STA modem-sleep beacon
     * schedule while AP/STA and BLE share the radio. */
    ESP_ERROR_CHECK(esp_wifi_set_ps(WIFI_PS_NONE));

    esp_netif_ip_info_t ip;
    memset(&ip, 0, sizeof(ip));
    if (ap_netif && esp_netif_get_ip_info(ap_netif, &ip) == ESP_OK) {
        snprintf(s_status.ap_ip, sizeof(s_status.ap_ip), IPSTR, IP2STR(&ip.ip));
    }
    s_status.ap_active = true;
    s_status.sta_connected = false;
    strlcpy(s_status.sta_ssid, s_sta_ssid, sizeof(s_status.sta_ssid));
    ESP_LOGI(TAG, "AP \"%s\" at %s (STA %s)", CCOMM_WIFI_AP_SSID, s_status.ap_ip,
             s_sta_ssid[0] ? s_sta_ssid : "<unset>");
}

static void wifi_apply_sta(const char *ssid, const char *pass)
{
    strlcpy(s_sta_ssid, ssid, sizeof(s_sta_ssid));
    nvs_put_str("ssid", s_sta_ssid);
    if (pass) {
        strlcpy(s_sta_pass, pass, sizeof(s_sta_pass));
        nvs_put_str("pass", s_sta_pass);
    }
    strlcpy(s_status.sta_ssid, s_sta_ssid, sizeof(s_status.sta_ssid));
    wifi_config_t sta_cfg;
    memset(&sta_cfg, 0, sizeof(sta_cfg));
    sta_cfg.sta.threshold.authmode=s_sta_pass[0]?WIFI_AUTH_WPA2_PSK:WIFI_AUTH_OPEN;
    memcpy(sta_cfg.sta.ssid, s_sta_ssid, strlen(s_sta_ssid));
    memcpy(sta_cfg.sta.password, s_sta_pass, strlen(s_sta_pass));
    /* Explicit provisioning may leave direct-hotspot mode for a chosen LAN. */
    esp_wifi_set_mode(WIFI_MODE_APSTA);
    esp_wifi_set_config(WIFI_IF_STA, &sta_cfg);
    esp_wifi_disconnect();
    esp_wifi_connect();
    ESP_LOGI(TAG, "STA credentials updated for \"%s\"", s_sta_ssid);
}

/* -------------------------------------------------------------- http: status */

static const char *bool_str(bool v) { return v ? "true" : "false"; }

static esp_err_t h_status(httpd_req_t *req)
{
    const cc_link_stats_t *ls = cc_link_stats();
    const cc_rec_stats_t *rs = cc_rec_stats();
    char buf[1024];
    char ssid_json[193];cc_json_escape(ssid_json,sizeof(ssid_json),s_status.sta_ssid);
    int n = snprintf(
        buf, sizeof(buf),
        "{\"protocol\":\"C-COMM/1\",\"ver\":1,\"data_source\":\"esp32-c3\","
        "\"link\":{\"up\":%s,\"baud\":%u,\"rx_bytes\":%u,\"rx_frames\":%u,"
        "\"crc_errors\":%u,\"seq_gaps\":%u,\"tx_frames\":%u,\"flow_stalls\":%u,"
        "\"pins\":\"%s\"},"
        "\"net\":{\"ap_active\":%s,\"ap_ip\":\"%s\",\"sta_connected\":%s,"
        "\"sta_ssid\":\"%s\",\"sta_ip\":\"%s\",\"rssi\":%d,\"ws_clients\":%u},"
        "\"record\":{\"active\":%s,\"rate\":%u,\"samples\":%u,\"dropped\":%u,"
        "\"overflows\":%u,\"gaps\":%u,\"window_ms\":%u},"
        "\"ble\":{\"active\":%s,\"name\":\"%s\",\"conns\":%u}}",
        bool_str(cc_link_up()), (unsigned)cc_link_baud(), (unsigned)ls->rx_bytes,
        (unsigned)ls->rx_frames, (unsigned)ls->rx_crc_errors, (unsigned)ls->seq_gaps,
        (unsigned)ls->tx_frames, (unsigned)ls->tx_flow_stalls, cc_link_pin_note(),
        bool_str(s_status.ap_active), s_status.ap_ip, bool_str(s_status.sta_connected),
        ssid_json, s_status.sta_ip, (int)s_status.rssi, (unsigned)s_status.ws_clients,
        bool_str(rs->active), (unsigned)rs->rate_hz, (unsigned)rs->samples,
        (unsigned)rs->dropped, (unsigned)rs->overflows, (unsigned)rs->gaps,
        (unsigned)(cc_rec_capacity_samples() * 1000u / CC_REC_RATE_HZ), bool_str(s_status.ble_active), s_status.ble_name,
        (unsigned)s_status.ble_conns);
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_send(req, buf, n);
}

static esp_err_t h_stats(httpd_req_t *req)
{
    const cc_link_stats_t *ls = cc_link_stats();
    char buf[640];
    int n = snprintf(buf, sizeof(buf),
                     "{\"uptime_ms\":%u,\"rx_bytes\":%u,\"rx_frames\":%u,"
                     "\"crc_errors\":%u,\"bad_header\":%u,\"resync_bytes\":%u,"
                     "\"rx_overflows\":%u,\"tx_bytes\":%u,\"tx_frames\":%u,"
                     "\"tx_dropped_queued\":%u,\"flow_stalls\":%u,\"seq_gaps\":%u,"
                     "\"seq_duplicates\":%u,\"seq_stale\":%u,\"seq_dropped\":%u,"
                     "\"link_ups\":%u,\"ws_msgs_in\":%u,\"ws_msgs_out\":%u,"
                     "\"ws_rx_bytes\":%u,\"ws_tx_bytes\":%u}",
                     (unsigned)ls->uptime_ms, (unsigned)ls->rx_bytes,
                     (unsigned)ls->rx_frames, (unsigned)ls->rx_crc_errors,
                     (unsigned)ls->rx_bad_header, (unsigned)ls->rx_resync_bytes,
                     (unsigned)ls->rx_overflows, (unsigned)ls->tx_bytes,
                     (unsigned)ls->tx_frames, (unsigned)ls->tx_dropped_queued,
                     (unsigned)ls->tx_flow_stalls, (unsigned)ls->seq_gaps,
                     (unsigned)ls->seq_duplicates, (unsigned)ls->seq_stale,
                     (unsigned)ls->seq_dropped, (unsigned)ls->link_ups,
                     (unsigned)s_status.ws_msgs_in, (unsigned)s_status.ws_msgs_out,
                     (unsigned)s_status.ws_rx_bytes, (unsigned)s_status.ws_tx_bytes);
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_send(req, buf, n);
}

/* --------------------------------------------------------------- http: files */

static esp_err_t serve_asset(httpd_req_t *req, const char *type, const uint8_t *data,
                             size_t len)
{
    httpd_resp_set_type(req, type);
    httpd_resp_set_hdr(req, "Cache-Control", "no-store");
    httpd_resp_set_hdr(req, "Content-Encoding", "gzip");
    esp_err_t result=httpd_resp_send(req, (const char *)data, len);
    return result;
}

static esp_err_t h_index(httpd_req_t *req)
{
    return serve_asset(req, "text/html", cc_www_index_html, cc_www_index_html_len);
}
static esp_err_t h_codec(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_c_comm_js, cc_www_c_comm_js_len);
}
static esp_err_t h_appjs(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_app_js, cc_www_app_js_len);
}
static esp_err_t h_css(httpd_req_t *req)
{
    return serve_asset(req, "text/css", cc_www_style_css, cc_www_style_css_len);
}
static esp_err_t h_score_import(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_score_import_js, cc_www_score_import_js_len);
}

static esp_err_t h_score_document(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_score_document_js, cc_www_score_document_js_len);
}
static esp_err_t h_preset_catalog(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_preset_catalog_js, cc_www_preset_catalog_js_len);
}
static esp_err_t h_challenge(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_challenge_js, cc_www_challenge_js_len);
}
static esp_err_t h_score_catalog(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_score_catalog_js, cc_www_score_catalog_js_len);
}
static esp_err_t h_score_library(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_score_library_js, cc_www_score_library_js_len);
}
static esp_err_t h_recording_library(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_recording_library_js, cc_www_recording_library_js_len);
}
static esp_err_t h_osmd(httpd_req_t *req)
{
    return serve_asset(req, "application/javascript", cc_www_osmd_js, cc_www_osmd_js_len);
}
static esp_err_t h_osmd_license(httpd_req_t *req)
{
    return serve_asset(req, "text/plain", cc_www_osmd_license, cc_www_osmd_license_len);
}

/* ------------------------------------------------------------- http: record */

static esp_err_t h_record_wav(httpd_req_t *req)
{
    uint8_t header[44];
    size_t hlen = cc_rec_wav_header(header);
    httpd_resp_set_type(req, "audio/wav");
    httpd_resp_set_hdr(req, "Content-Disposition",
                       "attachment; filename=\"ccomm-recording.wav\"");
    if (httpd_resp_send_chunk(req, (const char *)header, hlen) != ESP_OK) {
        return ESP_FAIL;
    }
    uint8_t chunk[2048];
    size_t offset = 0;
    size_t total = cc_rec_pcm_bytes();
    while (offset < total) {
        size_t n = cc_rec_read(offset, chunk, sizeof(chunk));
        if (!n) {
            break;
        }
        if (httpd_resp_send_chunk(req, (const char *)chunk, n) != ESP_OK) {
            return ESP_FAIL;
        }
        offset += n;
    }
    return httpd_resp_send_chunk(req, NULL, 0);
}

static esp_err_t h_record_state(httpd_req_t *req)
{
    const cc_rec_stats_t *rs = cc_rec_stats();
    char buf[320];
    int n = snprintf(buf, sizeof(buf),
                     "{\"active\":%s,\"rate\":%u,\"samples\":%u,\"bytes\":%u,\"dropped\":%u,"
                     "\"overflows\":%u,\"gaps\":%u,\"first_dropped\":%u,"
                     "\"last_dropped\":%u,\"data_crc32\":\"%08x\",\"source\":"
                     "\"fpga-audio-data-frames-only\"}",
                     bool_str(rs->active), (unsigned)rs->rate_hz, (unsigned)rs->samples,
                     (unsigned)cc_rec_pcm_bytes(), (unsigned)rs->dropped,
                     (unsigned)rs->overflows, (unsigned)rs->gaps,
                     (unsigned)rs->first_dropped_index, (unsigned)rs->last_dropped_index,
                     (unsigned)rs->data_crc32);
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_send(req, buf, n);
}

/* A C-COMM/1 frame path that the ESP must not serve over plain HTTP: those
 * commands are only meaningful as frames on the FPGA link, where the ESP is the
 * UART SEQ allocator and restores the App's own SEQ on the way back (U1 §3). */
static esp_err_t h_not_on_this_path(httpd_req_t *req)
{
    const char *body =
        "{\"state\":\"pending\",\"owner\":\"app-frame-path\","
        "\"note\":\"send this as a C-COMM/1 frame over /ws; the ESP allocates the "
        "UART SEQ, keeps the App SEQ mapping and answers duplicates from cache\","
        "\"types\":[\"KEYMAP_SET/GET\",\"SCORE_*\",\"REC_CTRL\","
        "\"LOOPBACK_CTRL\",\"STATS_REQ\"],"
        "\"served_locally\":[\"PARAM_GET\",\"PARAM_SET\",\"STATUS_REQ\"]}";
    httpd_resp_set_status(req, "501 Not Implemented");
    httpd_resp_set_type(req, "application/json");
    return httpd_resp_send(req, body, strlen(body));
}

/* The static table describes the ESP-local implementation only. FPGA-owned
 * support and current values must be queried over the live UART bridge. */
static esp_err_t h_param_get(httpd_req_t *req)
{
    /* A row is under 256 bytes. Stream the unchanged JSON instead of keeping
     * its entire document in a permanent 4 KiB buffer on the constrained C3. */
    char body[512];
    int n;
    httpd_resp_set_type(req, "application/json");
    if (httpd_resp_send_chunk(req, "{\"params\":[", 11) != ESP_OK) return ESP_FAIL;
    size_t count = 0;
    const cc_param_row_t *rows = cc_param_table(&count);
    for (size_t i = 0; i < count; i++) {
        const cc_param_row_t *r = &rows[i];
        const char *state = r->implemented ? "implemented" : "pending";
        if (r->owner != CC_PARAM_OWNER_ESP) {
            state = "fpga-query";
        }
        if (r->kind == CC_PARAM_STRING) {
            state = "local-provisioning";
        }
        /* "default": null when U1 §5 prints a range but no default - printing a
         * made-up number would misrepresent the contract (U1 §5). */
        char def[16];
        if (r->has_default) {
            snprintf(def, sizeof(def), "%d", (int)r->def);
        } else {
            snprintf(def, sizeof(def), "null");
        }
        n = snprintf(body, sizeof(body),
                     "%s{\"id\":%u,\"name\":\"%s\",\"owner\":\"%s\",\"kind\":\"%s\","
                     "\"implemented\":%s,\"writable\":%s,\"min\":%d,\"max\":%d,"
                     "\"default\":%s,\"state\":\"%s\"}",
                     i ? "," : "", (unsigned)r->id, r->name,
                     cc_param_owner_name(r->owner),
                     (r->kind == CC_PARAM_STRING) ? "string" : "int32",
                     r->implemented ? "true" : "false", r->writable ? "true" : "false",
                     (int)r->min, (int)r->max, def, state);
        if (n < 0 || (size_t)n >= sizeof(body)) {
            return ESP_FAIL;
        }
        if (httpd_resp_send_chunk(req, body, (size_t)n) != ESP_OK) return ESP_FAIL;
    }
    n = snprintf(body, sizeof(body),
                 "],\"note\":\"implemented describes ESP-local support only; FPGA-owned "
                 "parameters use live UART PARAM_GET/SET and require device confirmation; "
                 "0x07/0x08 are ESP strings set through local provisioning, never a "
                 "uint32 PARAM_SET; 0x06 is the FPGA whole-instrument master_gain_q15 "
                 "and is NOT the App's local monitor volume\"}");
    if (n < 0 || (size_t)n >= sizeof(body)) {
        return ESP_FAIL;
    }
    if (httpd_resp_send_chunk(req, body, (size_t)n) != ESP_OK) return ESP_FAIL;
    return httpd_resp_send_chunk(req, NULL, 0);
}

/* ------------------------------------------------------------------ websocket */

static int ws_add_client(int fd)
{
    /* Full-MSS pbuf reservation makes many unacknowledged 522-byte writes
     * expensive on the C3. Nagle combines them while awaiting ACKs; complete
     * WS headers/payloads stay together and all sample bytes are preserved. */
    int no_delay=0;
    if(setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&no_delay,sizeof(no_delay))<0){
        ESP_LOGW(TAG,"cannot configure WS TCP_NODELAY fd=%d errno=%d",fd,errno);
        return -1;
    }
    xSemaphoreTake(s_ws_mutex, portMAX_DELAY);
    int slot = -1;
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] == fd) {
            slot = i;
            break;
        }
        if (slot < 0 && s_ws_fds[i] < 0) {
            slot = i;
        }
    }
    if (slot >= 0) {
        s_ws_fds[slot] = fd;
        cc_ws_outbox_reset(&s_ws_outbox[slot]);
        s_ws_hello_pending[slot] = true;
        s_ws_session_ready[slot] = false;
    }
    uint8_t count = 0;
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] >= 0) {
            count++;
        }
    }
    s_status.ws_clients = count;
    atomic_store(&s_ws_consumers,count!=0);
    xSemaphoreGive(s_ws_mutex);
    if (slot >= 0) {
        cc_link_app_session_open(&s_ws_sessions[slot]);
        xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
        if(s_ws_fds[slot]==fd)s_ws_session_ready[slot]=true;
        xSemaphoreGive(s_ws_mutex);
        ESP_LOGI(TAG, "App connected (fd %d), %u client(s)", fd, (unsigned)count);
        cc_link_recording_consumers(count != 0);
        cc_net_recording_update();
    } else {
        ESP_LOGW(TAG, "App fd %d refused: %d clients already connected", fd,
                 CC_MAX_WS_CLIENTS);
    }
    return slot;
}

static void ws_drop_client(int fd)
{
    unsigned closed=0;
    xSemaphoreTake(s_ws_mutex, portMAX_DELAY);
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] == fd) {
            s_ws_fds[i] = -1;
            cc_ws_outbox_reset(&s_ws_outbox[i]);
            s_ws_hello_pending[i] = false;
            /* Session over: the App SEQ window restarts (U1 §3). The ESP's own
             * UART SEQ counter is never rewound. */
            s_ws_session_ready[i]=false;closed|=1u<<i;
        }
    }
    uint8_t count = 0;
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] >= 0) {
            count++;
        }
    }
    s_status.ws_clients = count;
    atomic_store(&s_ws_consumers,count!=0);
    xSemaphoreGive(s_ws_mutex);
    // Do not take the link lock while holding the WS mutex.
    for(int i=0;i<CC_MAX_WS_CLIENTS;i++)if(closed & (1u<<i))cc_link_app_session_open(&s_ws_sessions[i]);
    if(closed)cc_link_recording_consumers(count != 0);
    if(closed)cc_net_recording_update();
}

/* All socket writes run on the HTTP task. A producer never holds the UART
 * receive path waiting for a suspended phone, and only ONE drain work item can
 * be outstanding. Clients share a fixed 32-message pool; one phone can use 26
 * slots while leaving room for control traffic from the other clients. */
static bool ws_queue_locked(int slot,uint8_t type,const void *data,size_t len)
{
    bool was_failed=s_ws_outbox[slot].failed;
    bool ok=cc_ws_outbox_put(&s_ws_outbox[slot],type,data,len);
    if(!ok && !was_failed){s_ws_overflows++;ESP_LOGW(TAG,"WS queue full fd=%d count=%u",s_ws_fds[slot],(unsigned)s_ws_outbox[slot].count);}
    if(!s_ws_work_queued){
        s_ws_work_queued=true;
        if(httpd_queue_work(s_server,ws_drain,NULL)!=ESP_OK){
            ESP_LOGW(TAG,"WS work scheduling failed fd=%d",s_ws_fds[slot]);
            s_ws_work_queued=false;s_ws_outbox[slot].failed=true;return false;
        }
    }
    return ok;
}
static void ws_close_socket(httpd_handle_t hd,int fd)
{
    (void)hd;ws_drop_client(fd);close(fd);
}
/* IDF's WS sender checks only negative errors, not positive short writes.
 * Complete each header/payload or fail and close the whole frame/session.
 * Hardware showed >100ms EAGAIN during otherwise healthy recording. A 350ms
 * deadline plus 26 borrowable slots covers 22 incoming 64Hz audio packets and
 * control/stat messages, without increasing the former 32-message storage. */
static int ws_send_bounded(httpd_handle_t hd,int fd,const char *buf,size_t len,int flags)
{
    (void)hd;(void)flags;size_t done=0;
    int64_t started=esp_timer_get_time(),deadline=started+350000;
    while(done<len){
        if(esp_timer_get_time()>=deadline){
            ESP_LOGW(TAG,"WS timeout fd=%d done=%u len=%u errno=%d elapsed_us=%lld",fd,(unsigned)done,(unsigned)len,errno,(long long)(esp_timer_get_time()-started));
            return HTTPD_SOCK_ERR_TIMEOUT;
        }
        int n=send(fd,buf+done,len-done,MSG_DONTWAIT);
        if(n>0){done+=(size_t)n;continue;}
        if(n==0 || (errno!=EAGAIN && errno!=EWOULDBLOCK && errno!=EINTR)){
            ESP_LOGW(TAG,"WS send error fd=%d n=%d done=%u len=%u errno=%d elapsed_us=%lld",fd,n,(unsigned)done,(unsigned)len,errno,(long long)(esp_timer_get_time()-started));
            return HTTPD_SOCK_ERR_FAIL;
        }
        if(esp_timer_get_time()>=deadline){
            ESP_LOGW(TAG,"WS timeout fd=%d done=%u len=%u errno=%d elapsed_us=%lld",fd,(unsigned)done,(unsigned)len,errno,(long long)(esp_timer_get_time()-started));
            return HTTPD_SOCK_ERR_TIMEOUT;
        }
        fd_set writable;FD_ZERO(&writable);FD_SET(fd,&writable);
        struct timeval wait={.tv_sec=0,.tv_usec=1000};
        select(fd+1,NULL,&writable,NULL,&wait);
    }
    return (int)done;
}
/* Keep the RFC6455 header and data in one TCP write. IDF's generic sender uses
 * separate writes: a 4-byte header can provoke Nagle/delayed-ACK waits before
 * the 518-byte recording payload. All writes still run on the HTTP task so a
 * control reply cannot interleave with a partially written binary frame. */
static size_t ws_encode_message(uint8_t *wire,const cc_ws_message_t *message)
{
    size_t hlen=message->len<=125 ? 2 : 4;
    wire[0]=(uint8_t)(0x80u|message->type);
    wire[1]=hlen==2 ? (uint8_t)message->len : 126;
    if(hlen==4){wire[2]=(uint8_t)(message->len>>8);wire[3]=(uint8_t)message->len;}
    memcpy(wire+hlen,message->data,message->len);
    return hlen+message->len;
}
static int ws_send_message(httpd_handle_t hd,int fd,const cc_ws_message_t *message)
{
    uint8_t wire[CC_MAX_FRAME+4];
    size_t bytes=ws_encode_message(wire,message);
    return ws_send_bounded(hd,fd,(const char*)wire,bytes,0);
}
/* Drain a backlog in writes of up to one default TCP MSS. There is no delay
 * waiting to form a batch: an isolated frame is sent immediately. Complete WS
 * frames retain their own headers; the phone still receives the same messages.
 * This reduces per-small-write pbuf/Wi-Fi copies while catching up after a
 * radio pause, without allocating another queue or dropping control/audio. */
static int ws_send_batch(httpd_handle_t hd,int fd,int slot,const cc_ws_message_t *first,
                         unsigned *messages,unsigned *payload_bytes)
{
    *messages=1;*payload_bytes=first->len;
    xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
    bool queued=s_ws_fds[slot]==fd && cc_ws_outbox_next_size(&s_ws_outbox[slot])!=0;
    xSemaphoreGive(s_ws_mutex);
    if(!queued)return ws_send_message(hd,fd,first);
    uint8_t wire[1440];cc_ws_message_t next;
    size_t bytes=ws_encode_message(wire,first);
    for(unsigned n=1;n<CC_WS_DEPTH;n++){
        xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
        size_t len=cc_ws_outbox_next_size(&s_ws_outbox[slot]);
        size_t hlen=len<=125 ? 2 : 4;
        bool have=s_ws_fds[slot]==fd && len && len+hlen<=sizeof(wire)-bytes &&
                  cc_ws_outbox_take(&s_ws_outbox[slot],&next);
        xSemaphoreGive(s_ws_mutex);
        if(!have)break;
        bytes+=ws_encode_message(wire+bytes,&next);
        (*messages)++;*payload_bytes+=next.len;
    }
    return ws_send_bounded(hd,fd,(const char*)wire,bytes,0);
}
static void ws_drain(void *arg)
{
    (void)arg;cc_ws_message_t message;
    // Round-robin, bounded batch: allow HTTP input/close/upgrade events between
    // batches, even during continuous audio streaming.
    for(int round=0;round<CC_WS_DEPTH;round++)for(int i=0;i<CC_MAX_WS_CLIENTS;i++){
        xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
        int fd=s_ws_fds[i];bool failed=s_ws_outbox[i].failed;
        bool have=fd>=0 && !failed && cc_ws_outbox_take(&s_ws_outbox[i],&message);
        xSemaphoreGive(s_ws_mutex);
        if(fd<0)continue;
        if(failed){ESP_LOGW(TAG,"closing failed WS queue fd=%d",fd);ws_drop_client(fd);httpd_sess_trigger_close(s_server,fd);continue;}
        if(!have)continue;
        unsigned messages=0,payload_bytes=0;
        int sent=0;
        bool is_ws=httpd_ws_get_fd_info(s_server,fd)==HTTPD_WS_CLIENT_WEBSOCKET;
        if(is_ws){
            if(CC_WS_BACKLOG_BATCH)sent=ws_send_batch(s_server,fd,i,&message,&messages,&payload_bytes);
            else {messages=1;payload_bytes=message.len;sent=ws_send_message(s_server,fd,&message);}
        }
        if(!is_ws || sent<0){
            s_ws_send_failures++;
            ESP_LOGW(TAG,"WS send failed; closing fd %d (send_failures=%u queue_overflows=%u)",fd,(unsigned)s_ws_send_failures,(unsigned)s_ws_overflows);
            ws_drop_client(fd);httpd_sess_trigger_close(s_server,fd);
        }else{s_status.ws_msgs_out+=messages;s_status.ws_tx_bytes+=payload_bytes;}
    }
    xSemaphoreTake(s_ws_mutex,portMAX_DELAY);s_ws_work_queued=false;
    for(int i=0;i<CC_MAX_WS_CLIENTS;i++)if(s_ws_fds[i]>=0 && (s_ws_outbox[i].count || s_ws_outbox[i].failed)){
        s_ws_work_queued=true;
        if(httpd_queue_work(s_server,ws_drain,NULL)!=ESP_OK)s_ws_work_queued=false;
        break;
    }
    xSemaphoreGive(s_ws_mutex);
}

/* Is this fd already counted as an App? Used by the data path so a socket that
 * sent a frame before any registration is adopted exactly once (re-registering
 * on every frame would bump the session generation and break U1 §3 de-dup). */
static bool ws_has_client(int fd)
{
    bool found = false;
    xSemaphoreTake(s_ws_mutex, portMAX_DELAY);
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] == fd) {
            found = true;
            break;
        }
    }
    xSemaphoreGive(s_ws_mutex);
    return found;
}

static cc_app_session_t *ws_session_of_fd(int fd)
{
    cc_app_session_t *sess = NULL;
    xSemaphoreTake(s_ws_mutex, portMAX_DELAY);
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] == fd) {
            sess = &s_ws_sessions[i];
            break;
        }
    }
    xSemaphoreGive(s_ws_mutex);
    return sess;
}

/* Text-frame helpers (definitions further down, next to the binary broadcaster):
 * the handshake path needs them before their bodies. */
static void ws_send_hello(int fd);
static void ws_push_stats(void);
static void ws_stats_timer(void *arg);

/* ESP-IDF answers a WebSocket upgrade itself and then deliberately skips the URI
 * handler (components/esp_http_server/src/httpd_uri.c:339-365: for is_websocket
 * && ws_handshake_detect && method == HTTP_GET it replies to the handshake and
 * returns without calling uri->handler). Registering the App from the handler's
 * GET branch was therefore dead code on hardware: ws_clients stayed 0, so
 * bridge_hello/stats never reached the phone and the App showed "数据源 未知".
 * This callback runs after ws_handshake_done has been set, i.e. at the first
 * moment the socket really is a WS session, so the greeting can go out at once
 * (the 500 ms timer still retries if the async send is refused). */
static esp_err_t ws_on_handshake_done(httpd_req_t *req)
{
    int fd = httpd_req_to_sockfd(req);
    if (ws_add_client(fd) < 0) return ESP_FAIL;
    httpd_sess_set_send_override(req->handle,fd,ws_send_bounded);
    ws_send_hello(fd);
    return ESP_OK;
}

static esp_err_t ws_handler(httpd_req_t *req)
{
    int fd = httpd_req_to_sockfd(req);
    if (req->method == HTTP_GET) {
        /* Only reached when ESP-IDF did not treat this GET as an upgrade; the
         * normal upgrade path is ws_on_handshake_done() above. ws_has_client
         * guards against a repeat bumping the App session generation, which
         * would invalidate the U1 §3 de-dup cache. */
        if (!ws_has_client(fd)) {
            if (ws_add_client(fd) < 0) return ESP_FAIL;
            httpd_sess_set_send_override(req->handle,fd,ws_send_bounded);
        }
        return ESP_OK;
    }

    httpd_ws_frame_t frame;
    memset(&frame, 0, sizeof(frame));
    frame.type = HTTPD_WS_TYPE_BINARY;
    esp_err_t ret = httpd_ws_recv_frame(req, &frame, 0);
    if (ret != ESP_OK) {
        ws_drop_client(fd);
        return ret;
    }
    if (!frame.len) {
        return ESP_OK;
    }
    if (frame.len > CC_WS_MAX_FRAME || !frame.final || frame.type != HTTPD_WS_TYPE_BINARY) {
        /* C-COMM uses exactly one complete binary frame per WS message.
         * IDF recv_frame rejects max_len < frame.len without reading payload;
         * returning OK after a small-buffer "drain" leaves the stream corrupt.
         * Returning failure asks the HTTP server to close the unread session. */
        ESP_LOGW(TAG, "closing invalid WS frame: %u bytes, type %u, final %u",
                 (unsigned)frame.len,(unsigned)frame.type,(unsigned)frame.final);
        ws_drop_client(fd);
        return ESP_FAIL;
    }

    uint8_t buf[CC_WS_MAX_FRAME];
    frame.payload = buf;
    ret = httpd_ws_recv_frame(req, &frame, frame.len);
    if (ret == ESP_OK) {
        /* Belt and braces: if the upgrade callback never ran for this socket
         * (older IDF, or a client that sent data before being greeted), adopt it
         * now so its greeting and the counters still get there. */
        if (!ws_has_client(fd)) {
            if (ws_add_client(fd) < 0) return ESP_FAIL;
            httpd_sess_set_send_override(req->handle,fd,ws_send_bounded);
            ws_send_hello(fd);
        }
        s_status.ws_msgs_in++;
        s_status.ws_rx_bytes += (uint32_t)frame.len;
        /* Do not start the FPGA stream while the Bluetooth heap is still
         * being released, including clients that bypass the App's button. */
        if(!cc_net_recording_ready() && frame.len==11 && cc_wire_valid(buf,frame.len) &&
           (buf[3]&0x7f)==CC_T_REC_CTRL && buf[8]==1){
            uint8_t payload[3]={buf[4],buf[5],CC_ACK_BUSY},reply[13];
            size_t n=cc_build(reply,CC_T_NACK,cc_rd_u16(buf+4),payload,3,false);
            cc_net_send_to_app(fd,reply,n);
            return ESP_OK;
        }
        /* U1 §3: the ESP is the only allocator of the ESP->FPGA UART TX SEQ
         * space. App bytes go through the proxy/transaction layer, which
         * allocates the UART SEQ, keeps the (App session, App SEQ) <-> UART SEQ
         * mapping and answers duplicates from the receive-side cache. */
        cc_link_on_app_frame((cc_app_id_t)fd, ws_session_of_fd(fd), buf, frame.len);
    } else {
        ws_drop_client(fd);
    }
    return ret;
}

/* ------------------------------------------------------- text frames (App UX)
 *
 * The host bridge announces itself to the App with text frames - a
 * {"type":"bridge_hello"} on connect and {"type":"stats"} periodically - and the
 * App's data-source banner, device field and byte counters are driven by them.
 * The real device has to speak the same shape, otherwise an App talking to
 * silicon is indistinguishable from an App talking to a simulator, which is the
 * one thing this project must never allow (simulated data is always labelled
 * simulated_). Same field names on purpose: one App code path, real or simulated.
 *
 * These are text (not C-COMM/1 binary) frames, so they never enter the FPGA SEQ
 * space.
 */

static void ws_broadcast_text(const char *text,size_t len)
{
    if(!s_server || !len)return;
    xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
    for(int i=0;i<CC_MAX_WS_CLIENTS;i++)if(s_ws_fds[i]>=0)ws_queue_locked(i,HTTPD_WS_TYPE_TEXT,text,len);
    xSemaphoreGive(s_ws_mutex);
}

/* Sent to one client the moment its WebSocket handshake completes. */
static void ws_send_hello(int fd)
{
    if (!s_server) {
        return;
    }
    char buf[288];
    int n = snprintf(buf, sizeof(buf),
                     "{\"type\":\"bridge_hello\",\"protocol\":\"C-COMM/1\","
                     "\"protocol_version\":1,\"data_source\":\"esp32-c3\","
                     "\"device\":\"esp32-c3\",\"transport\":\"uart1\","
                     "\"link_up\":%s,\"recording_ready\":%s,"
                     "\"note\":\"real ESP32-C3 over UART1 - audio exists only when the FPGA sends it\"}",
                     cc_link_up() ? "true" : "false",cc_net_recording_ready() ? "true" : "false");
    if (n <= 0 || (size_t)n>=sizeof(buf)) {
        return;
    }
    xSemaphoreTake(s_ws_mutex, portMAX_DELAY);
    esp_err_t err = ESP_FAIL;
    for(int i=0;i<CC_MAX_WS_CLIENTS;i++)if(s_ws_fds[i]==fd){
        err=ws_queue_locked(i,HTTPD_WS_TYPE_TEXT,buf,(size_t)n) ? ESP_OK : ESP_FAIL;break;
    }
    if (err == ESP_OK) {

        /* Delivered: clear the retry flag so the periodic tick cannot send the
         * banner a second time (it would only inflate the App's byte counters). */
        for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
            if (s_ws_fds[i] == fd) {
                s_ws_hello_pending[i] = false;
                break;
            }
        }
    }
    xSemaphoreGive(s_ws_mutex);
    ESP_LOGI(TAG, "bridge_hello -> fd %d: %s (%u bytes)", fd, esp_err_to_name(err),
             (unsigned)n);
}

/* Periodic counters, in the field names the App already reads from the bridge.
 * Integer-only formatting: this file must not depend on float printf support. */
static void ws_push_stats(void)
{
    const cc_link_stats_t *st = cc_link_stats();
    static uint32_t last_ms, last_rx, last_tx;
    uint32_t now = st->uptime_ms;
    uint32_t dt_ms = (last_ms && now > last_ms) ? (now - last_ms) : 0;
    uint32_t rx_bps = dt_ms ? (uint32_t)((uint64_t)(st->rx_bytes - last_rx) * 1000u / dt_ms) : 0;
    uint32_t tx_bps = dt_ms ? (uint32_t)((uint64_t)(st->tx_bytes - last_tx) * 1000u / dt_ms) : 0;
    last_ms = now;
    last_rx = st->rx_bytes;
    last_tx = st->tx_bytes;

    char buf[352];
    int n = snprintf(buf, sizeof(buf),
                     "{\"type\":\"stats\",\"data_source\":\"esp32-c3\",\"device\":\"esp32-c3\","
                     "\"bridge_rx_bytes\":%u,\"bridge_tx_bytes\":%u,"
                     "\"bridge_rx_kBps\":%u.%u,\"bridge_tx_kBps\":%u.%u,"
                     "\"rx_frames\":%u,\"tx_frames\":%u,\"crc_errors\":%u,"
                     "\"link_up\":%s,\"flow_stalls\":%u,\"ws_clients\":%u,\"recording_ready\":%s}",
                     (unsigned)st->rx_bytes, (unsigned)st->tx_bytes,
                     (unsigned)(rx_bps / 1000u), (unsigned)((rx_bps % 1000u) / 100u),
                     (unsigned)(tx_bps / 1000u), (unsigned)((tx_bps % 1000u) / 100u),
                     (unsigned)st->rx_frames, (unsigned)st->tx_frames,
                     (unsigned)st->rx_crc_errors, cc_link_up() ? "true" : "false",
                     (unsigned)st->tx_flow_stalls, (unsigned)s_status.ws_clients,
                     cc_net_recording_ready() ? "true" : "false");
    if (n > 0 && (size_t)n<sizeof(buf)) {
        ws_broadcast_text(buf, (size_t)n);
    }
}

/* Retry greetings not delivered by the post-handshake callback. */
static void ws_send_pending_hellos(void)
{
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        if (s_ws_fds[i] >= 0 && s_ws_hello_pending[i]) {
            ws_send_hello(s_ws_fds[i]);
        }
    }
}

/* 500 ms tick: greet a fresh client as soon as its upgrade is done, and push
 * counters every 4th tick (2 s), the cadence the host bridge uses and the App's
 * banner expects. */
#define CC_WS_TICK_US       500000
#define CC_WS_STATS_TICKS   4

static void ws_stats_timer(void *arg)
{
    (void)arg;
    ws_send_pending_hellos();
    if (++s_ws_tick >= CC_WS_STATS_TICKS) {
        s_ws_tick = 0;
        ws_push_stats();
    }
}

void cc_net_broadcast(const uint8_t *data,size_t len)
{
    cc_net_recording_update();
    if(len>=10 && (data[3]&0x7f)!=CC_T_AUDIO_DATA && (data[3]&0x7f)!=CC_T_AUDIO_GAP &&
       (data[3]&0x7f)!=CC_T_LOOPBACK_DATA)ble_queue_response(data,len);
    if(!s_server || !len)return;
    xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
    for(int i=0;i<CC_MAX_WS_CLIENTS;i++)if(s_ws_fds[i]>=0 && s_ws_session_ready[i])
        ws_queue_locked(i,HTTPD_WS_TYPE_BINARY,data,len);
    xSemaphoreGive(s_ws_mutex);
}

/* U1 §3: a response to an App request goes back to the App that asked, with the
 * App's own SEQ restored - never broadcast to unrelated clients. */
void cc_net_send_to_app(cc_app_id_t app_id,const uint8_t *data,size_t len)
{
    cc_net_recording_update();
    if(app_id==CC_BLE_APP_ID){ble_queue_response(data,len);return;}
    if(!s_server || !len || app_id<=0)return;
    xSemaphoreTake(s_ws_mutex,portMAX_DELAY);
    for(int i=0;i<CC_MAX_WS_CLIENTS;i++)if(s_ws_fds[i]==(int)app_id && s_ws_session_ready[i]){
        ws_queue_locked(i,HTTPD_WS_TYPE_BINARY,data,len);break;
    }
    xSemaphoreGive(s_ws_mutex);
}

/* ------------------------------------------------------------------ ble */

static uint8_t ble_addr_type;
static uint16_t s_ble_conn = BLE_HS_CONN_HANDLE_NONE;
static uint16_t s_ble_cfg_val_handle;
static char s_ble_cmd[256];
static uint16_t s_ble_frame_handle;
static cc_ble_rx_t s_ble_rx;
static cc_app_session_t s_ble_session;
typedef struct {
    uint32_t epoch;
    uint16_t length;
    uint8_t kind; // 0=binary, 1=new session, 2=legacy configuration
    uint8_t bytes[CC_MAX_FRAME];
} ble_message_t;
static QueueHandle_t s_ble_in,s_ble_out;
static struct ble_npl_event s_ble_tx_event;
static atomic_uint s_ble_epoch,s_ble_open_epoch;
static atomic_bool s_ble_subscribed,s_ble_tx_failed;
static atomic_bool s_ble_recording_requested;
static bool s_ble_synced,s_ble_radio_quiet;
static SemaphoreHandle_t s_ble_gate;
static atomic_bool s_ble_running,s_ble_live;
static bool s_ble_lifecycle_failed;
static uint32_t s_ble_idle_since;
static size_t s_ble_heap_budget=96000;
// The following transmit state is owned exclusively by the NimBLE event loop.
static ble_message_t s_ble_transmit;
static uint8_t s_ble_part;
static uint16_t s_ble_transmit_mtu;
static bool s_ble_sending,s_ble_wait_notify;
static uint32_t s_ble_last_notify_ms;
static void ble_apply_command(const char *cmd);
static void ble_recording_radio_update(void);

static void ble_schedule_tx(void)
{
    if(!s_ble_gate)return;
    xSemaphoreTake(s_ble_gate,portMAX_DELAY);
    if(atomic_load(&s_ble_live))ble_npl_eventq_put(nimble_port_get_dflt_eventq(),&s_ble_tx_event);
    xSemaphoreGive(s_ble_gate);
}
/* The link observer has already accepted the FPGA's REC_STATUS/AUDIO_DATA
 * before calling our sinks. A rejected START therefore never pauses BLE.
 * Only the NimBLE host event below may change advertising/connections. */
void cc_net_recording_update(void)
{
    bool pause=cc_rec_active() && cc_link_up() && atomic_load(&s_ws_consumers);
    if(atomic_exchange(&s_ble_recording_requested,pause)!=pause){
        ble_schedule_tx();
    }
}
static void ble_queue_response(const uint8_t *data,size_t len)
{
    uint32_t epoch=atomic_load(&s_ble_epoch);
    if(!atomic_load(&s_ble_live) || !s_ble_out || atomic_load(&s_ble_recording_requested) || !atomic_load(&s_ble_subscribed) || atomic_load(&s_ble_open_epoch)!=epoch || !cc_wire_valid(data,len))return;
    ble_message_t message={.epoch=epoch,.length=(uint16_t)len,.kind=0};
    memcpy(message.bytes,data,len);
    if(xQueueSend(s_ble_out,&message,0)!=pdTRUE)atomic_store(&s_ble_tx_failed,true);
    ble_schedule_tx();
}
static void ble_new_epoch(void)
{
    uint32_t epoch=atomic_fetch_add(&s_ble_epoch,1)+1;
    atomic_store(&s_ble_open_epoch,0);atomic_store(&s_ble_subscribed,false);
    atomic_store(&s_ble_tx_failed,false);cc_ble_rx_reset(&s_ble_rx);
    s_ble_sending=false;s_ble_wait_notify=false;s_ble_part=0;
    xQueueReset(s_ble_out);
    ble_message_t message={.epoch=epoch,.kind=1};
    if(xQueueSend(s_ble_in,&message,0)!=pdTRUE)atomic_store(&s_ble_tx_failed,true);
}
static void ble_tx_event(struct ble_npl_event *event)
{
    (void)event;
    ble_recording_radio_update();
    if(atomic_load(&s_ble_recording_requested))return;
    uint32_t epoch=atomic_load(&s_ble_epoch),now=(uint32_t)(esp_timer_get_time()/1000);
    if(s_ble_conn==BLE_HS_CONN_HANDLE_NONE)return;
    if(s_ble_wait_notify && (uint32_t)(now-s_ble_last_notify_ms)>=1000)atomic_store(&s_ble_tx_failed,true);
    if(atomic_load(&s_ble_tx_failed)){
        ESP_LOGW(TAG,"BLE bounded transport failed; disconnecting session");
        ble_gap_terminate(s_ble_conn,BLE_ERR_REM_USER_CONN_TERM);return;
    }
    if(!atomic_load(&s_ble_subscribed) || s_ble_wait_notify)return;
    if(!s_ble_sending){
        while(xQueueReceive(s_ble_out,&s_ble_transmit,0)==pdTRUE){
            if(s_ble_transmit.epoch==epoch){s_ble_sending=true;s_ble_part=0;s_ble_transmit_mtu=ble_att_mtu(s_ble_conn);break;}
        }
        if(!s_ble_sending)return;
    }
    if(ble_att_mtu(s_ble_conn)!=s_ble_transmit_mtu){atomic_store(&s_ble_tx_failed,true);ble_schedule_tx();return;}
    uint8_t fragment[514];
    size_t n=cc_ble_fragment(s_ble_transmit.bytes,s_ble_transmit.length,ble_att_mtu(s_ble_conn),s_ble_part,fragment);
    if(!n){atomic_store(&s_ble_tx_failed,true);ble_schedule_tx();return;}
    struct os_mbuf *om=ble_hs_mbuf_from_flat(fragment,(uint16_t)n);
    if(!om){atomic_store(&s_ble_tx_failed,true);ble_schedule_tx();return;}
    // Advance before notify: NimBLE can report completion synchronously.
    s_ble_part++;s_ble_sending=s_ble_part<fragment[2];
    s_ble_wait_notify=true;s_ble_last_notify_ms=now;
    int rc=ble_gatts_notify_custom(s_ble_conn,s_ble_frame_handle,om);
    // NimBLE consumes om on both success and error.
    if(rc){s_ble_wait_notify=false;atomic_store(&s_ble_tx_failed,true);ble_schedule_tx();}
}
static void ble_business_task(void *arg)
{
    (void)arg;ble_message_t message;
    for(;;){
        if(xQueueReceive(s_ble_in,&message,pdMS_TO_TICKS(100))==pdTRUE){
            if(!atomic_load(&s_ble_live))continue;
            if(message.kind==1){
                cc_link_app_session_open(&s_ble_session);
                if(message.epoch==atomic_load(&s_ble_epoch))atomic_store(&s_ble_open_epoch,message.epoch);
            }else if(message.epoch==atomic_load(&s_ble_epoch) && message.epoch==atomic_load(&s_ble_open_epoch)){
                if(message.kind==2){message.bytes[message.length]=0;ble_apply_command((char *)message.bytes);}
                else if((message.bytes[3]&0x7f)==CC_T_REC_CTRL || (message.bytes[3]&0x7f)==CC_T_LOOPBACK_CTRL){
                    // Formal recording/throughput paths use Wi-Fi. Explicit
                    // NACK avoids pretending an unsupported BLE start worked.
                    uint8_t payload[3]={message.bytes[4],message.bytes[5],CC_ACK_UNSUPPORTED},raw[13];
                    size_t n=cc_build(raw,CC_T_NACK,cc_rd_u16(message.bytes+4),payload,3,false);ble_queue_response(raw,n);
                }else cc_link_on_app_frame(CC_BLE_APP_ID,&s_ble_session,message.bytes,message.length);
            }
        }
        ble_schedule_tx();
    }
}

static int ble_binary_access(uint16_t conn,uint16_t attr,struct ble_gatt_access_ctxt *ctxt,void *arg)
{
    (void)attr;(void)arg;
    if(atomic_load(&s_ble_recording_requested) || ctxt->op!=BLE_GATT_ACCESS_OP_WRITE_CHR || conn!=s_ble_conn || !atomic_load(&s_ble_subscribed))return BLE_ATT_ERR_UNLIKELY;
    uint8_t part[514];uint16_t n=OS_MBUF_PKTLEN(ctxt->om);
    if(n>sizeof(part) || ble_hs_mbuf_to_flat(ctxt->om,part,n,NULL)!=0)return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    int rc=cc_ble_rx_accept(&s_ble_rx,part,n,ble_att_mtu(conn),(uint32_t)(esp_timer_get_time()/1000));
    if(rc<0)return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
    if(rc==1){
        ble_message_t message={.epoch=atomic_load(&s_ble_epoch),.length=s_ble_rx.used,.kind=0};
        memcpy(message.bytes,s_ble_rx.bytes,message.length);
        if(xQueueSend(s_ble_in,&message,0)!=pdTRUE)return BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    return 0;
}

static int ble_gap_event(struct ble_gap_event *event, void *arg);

static void ble_advertise(void)
{
    if(!atomic_load(&s_ble_live) || !s_ble_synced || atomic_load(&s_ble_recording_requested) ||
       s_ble_conn!=BLE_HS_CONN_HANDLE_NONE || ble_gap_adv_active())return;
    struct ble_hs_adv_fields fields;
    memset(&fields, 0, sizeof(fields));
    fields.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
    const char *name = ble_svc_gap_device_name();
    fields.name = (uint8_t *)name;
    fields.name_len = (uint8_t)strlen(name);
    fields.name_is_complete = 1;
    if (ble_gap_adv_set_fields(&fields) != 0) {
        ESP_LOGE(TAG, "BLE adv fields rejected");
        return;
    }
    struct ble_gap_adv_params adv;
    memset(&adv, 0, sizeof(adv));
    adv.conn_mode = BLE_GAP_CONN_MODE_UND;
    adv.disc_mode = BLE_GAP_DISC_MODE_GEN;
    int rc = ble_gap_adv_start(ble_addr_type, NULL, BLE_HS_FOREVER, &adv, ble_gap_event, NULL);
    if (rc != 0) {
        ESP_LOGE(TAG, "BLE advertise failed: %d", rc);
    } else {
        s_status.ble_active = true;
    }
}

/* Called only by NimBLE callbacks/events, never by UART/HTTP producer tasks.
 * Keep the controller/host and their memory alive so BLE remains restartable. */
static void ble_recording_radio_update(void)
{
    if(!atomic_load(&s_ble_live) || !s_ble_synced)return;
    if(atomic_load(&s_ble_recording_requested)){
        if(ble_gap_adv_active()){
            int rc=ble_gap_adv_stop();
            if(rc && rc!=BLE_HS_EALREADY)ESP_LOGW(TAG,"BLE advertising stop failed: %d",rc);
        }
        if(s_ble_conn!=BLE_HS_CONN_HANDLE_NONE){
            atomic_store(&s_ble_subscribed,false);
            int rc=ble_gap_terminate(s_ble_conn,BLE_ERR_REM_USER_CONN_TERM);
            if(rc && rc!=BLE_HS_EALREADY && rc!=BLE_HS_ENOTCONN)
                ESP_LOGW(TAG,"BLE recording disconnect failed: %d",rc);
        }
        bool quiet=!ble_gap_adv_active() && s_ble_conn==BLE_HS_CONN_HANDLE_NONE;
        if(quiet && !s_ble_radio_quiet)
            ESP_LOGI(TAG,"BLE radio quiet for Wi-Fi recording");
        s_ble_radio_quiet=quiet;
        s_status.ble_active=!quiet;
    }else{
        bool was_quiet=s_ble_radio_quiet;
        s_ble_radio_quiet=false;
        ble_advertise();
        s_status.ble_active=ble_gap_adv_active() || s_ble_conn!=BLE_HS_CONN_HANDLE_NONE;
        if(was_quiet && s_status.ble_active)
            ESP_LOGI(TAG,"BLE radio restored after recording");
    }
}

static void ble_apply_command(const char *cmd)
{
    char reply[192];
    if(strncmp(cmd,"wifi2=",6)==0){
        char ssid[33],pass[65];
        if(cc_wifi_decode(cmd,ssid,pass)){s_wifi_error[0]=0;wifi_apply_sta(ssid,pass);}
        else strlcpy(s_wifi_error,"invalid_credentials",sizeof(s_wifi_error));
        return;
    }
    if (strncmp(cmd, "ssid=", 5) == 0) {
        snprintf(s_sta_ssid, sizeof(s_sta_ssid), "%s", cmd + 5);
        nvs_put_str("ssid", s_sta_ssid);
        snprintf(reply, sizeof(reply), "{\"ok\":true,\"ssid\":\"%s\"}", s_sta_ssid);
    } else if (strncmp(cmd, "pass=", 5) == 0) {
        snprintf(s_sta_pass, sizeof(s_sta_pass), "%s", cmd + 5);
        nvs_put_str("pass", s_sta_pass);
        snprintf(reply, sizeof(reply), "{\"ok\":true,\"pass\":\"<stored>\"}");
    } else if (strncmp(cmd, "wifi=", 5) == 0) {
        char *sep = strchr(cmd + 5, ',');
        if (sep) {
            *sep = 0;
            wifi_apply_sta(cmd + 5, sep + 1);
            snprintf(reply, sizeof(reply), "{\"ok\":true,\"connecting\":\"%s\"}", cmd + 5);
        } else {
            snprintf(reply, sizeof(reply), "{\"ok\":false,\"err\":\"wifi=ssid,pass\"}");
        }
    } else if (strcmp(cmd, "status") == 0) {
        const cc_link_stats_t *ls = cc_link_stats();
        snprintf(reply, sizeof(reply),
                 "{\"link_up\":%s,\"sta\":\"%s\",\"ip\":\"%s\",\"rx_frames\":%u}",
                 bool_str(cc_link_up()), s_status.sta_ssid, s_status.sta_ip,
                 (unsigned)ls->rx_frames);
    } else {
        /* FPGA-owned settings are not silently accepted. */
        snprintf(reply, sizeof(reply), "{\"ok\":false,\"state\":\"pending\","
                                       "\"note\":\"unknown or FPGA-owned command\"}");
    }
    ESP_LOGI(TAG, "BLE config result: %s", reply);
}

static int ble_gatt_access(uint16_t conn_handle, uint16_t attr_handle,
                           struct ble_gatt_access_ctxt *ctxt, void *arg)
{
    if(atomic_load(&s_ble_recording_requested))return BLE_ATT_ERR_UNLIKELY;
    if (ctxt->op == BLE_GATT_ACCESS_OP_WRITE_CHR) {
        uint16_t len = OS_MBUF_PKTLEN(ctxt->om);
        if (len >= sizeof(s_ble_cmd))return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
        if (ble_hs_mbuf_to_flat(ctxt->om, s_ble_cmd, len, NULL) != 0) {
            return BLE_ATT_ERR_UNLIKELY;
        }
        s_ble_cmd[len] = 0;
        for (uint16_t i = 0; i < len; i++) {
            if (s_ble_cmd[i] == '\r' || s_ble_cmd[i] == '\n') {
                s_ble_cmd[i] = 0;
            }
        }
        ble_message_t message={.epoch=atomic_load(&s_ble_epoch),.length=len,.kind=2};
        memcpy(message.bytes,s_ble_cmd,len);
        if(xQueueSend(s_ble_in,&message,0)!=pdTRUE)return BLE_ATT_ERR_INSUFFICIENT_RES;
        return 0;
    }
    if (ctxt->op == BLE_GATT_ACCESS_OP_READ_CHR) {
        char buf[384],ssid_json[193];cc_json_escape(ssid_json,sizeof(ssid_json),s_status.sta_ssid);
        const cc_link_stats_t *ls = cc_link_stats();
        int n = snprintf(buf, sizeof(buf),
                         "{\"proto\":\"C-COMM/1\",\"link_up\":%s,\"sta\":\"%s\","
                         "\"ip\":\"%s\",\"rx_frames\":%u,\"ws_clients\":%u,\"connected\":%s,\"error\":\"%s\"}",
                         bool_str(cc_link_up()), ssid_json, s_status.sta_ip,
                         (unsigned)ls->rx_frames, (unsigned)s_status.ws_clients,bool_str(s_status.sta_connected),s_wifi_error);
        if(n<0||(size_t)n>=sizeof(buf))return BLE_ATT_ERR_INSUFFICIENT_RES;
        int rc = os_mbuf_append(ctxt->om, buf, (uint16_t)n);
        return rc == 0 ? 0 : BLE_ATT_ERR_INSUFFICIENT_RES;
    }
    return BLE_ATT_ERR_UNLIKELY;
}

static const struct ble_gatt_svc_def ble_svcs[] = {
    {
        .type = BLE_GATT_SVC_TYPE_PRIMARY,
        .uuid = BLE_UUID128_DECLARE(0x10, 0x5d, 0x0b, 0x7f, 0x6a, 0x2e, 0x8d, 0x9c, 0x72,
                                 0x4a, 0x3e, 0x1b, 0x01, 0x00, 0xc0, 0xf5),
        .characteristics =
            (struct ble_gatt_chr_def[]){
                {
                    /* f5c00002-...: config write (ssid=/pass=/wifi=/status) */
                    .uuid = BLE_UUID128_DECLARE(0x10, 0x5d, 0x0b, 0x7f, 0x6a, 0x2e, 0x8d, 0x9c,
                                             0x72, 0x4a, 0x3e, 0x1b, 0x02, 0x00, 0xc0, 0xf5),
                    .access_cb = ble_gatt_access,
                    .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP,
                },
                {
                    /* f5c00003-...: status read */
                    .uuid = BLE_UUID128_DECLARE(0x10, 0x5d, 0x0b, 0x7f, 0x6a, 0x2e, 0x8d, 0x9c,
                                             0x72, 0x4a, 0x3e, 0x1b, 0x03, 0x00, 0xc0, 0xf5),
                    .access_cb = ble_gatt_access,
                    .flags = BLE_GATT_CHR_F_READ,
                    .val_handle = &s_ble_cfg_val_handle,
                },
                {
                    .uuid=BLE_UUID128_DECLARE(0x10,0x5d,0x0b,0x7f,0x6a,0x2e,0x8d,0x9c,
                                             0x72,0x4a,0x3e,0x1b,0x04,0x00,0xc0,0xf5),
                    .access_cb=ble_binary_access,.flags=BLE_GATT_CHR_F_WRITE,
                },
                {
                    .uuid=BLE_UUID128_DECLARE(0x10,0x5d,0x0b,0x7f,0x6a,0x2e,0x8d,0x9c,
                                             0x72,0x4a,0x3e,0x1b,0x05,0x00,0xc0,0xf5),
                    .access_cb=ble_binary_access,.flags=BLE_GATT_CHR_F_NOTIFY,.val_handle=&s_ble_frame_handle,
                },
                {0},
            },
    },
    {0},
};

static int ble_gap_event(struct ble_gap_event *event, void *arg)
{
    switch (event->type) {
    case BLE_GAP_EVENT_CONNECT:
        if (event->connect.status == 0) {
            s_ble_conn = event->connect.conn_handle;
            ble_new_epoch();
            s_status.ble_conns = 1;
            ESP_LOGI(TAG, "BLE client connected");
            ble_recording_radio_update();
        } else {
            ble_recording_radio_update();
        }
        break;
    case BLE_GAP_EVENT_DISCONNECT:
        s_ble_conn = BLE_HS_CONN_HANDLE_NONE;
        ble_new_epoch();
        s_status.ble_conns = 0;
        ESP_LOGI(TAG, "BLE client disconnected: %d", event->disconnect.reason);
        ble_recording_radio_update();
        break;
    case BLE_GAP_EVENT_SUBSCRIBE:
        if(event->subscribe.conn_handle==s_ble_conn && event->subscribe.attr_handle==s_ble_frame_handle){
            atomic_store(&s_ble_subscribed,event->subscribe.cur_notify && !atomic_load(&s_ble_recording_requested));
            if(!event->subscribe.cur_notify){cc_ble_rx_reset(&s_ble_rx);s_ble_sending=false;s_ble_wait_notify=false;xQueueReset(s_ble_out);}
            ble_schedule_tx();
        }
        break;
    case BLE_GAP_EVENT_NOTIFY_TX:
        if(event->notify_tx.conn_handle==s_ble_conn && event->notify_tx.attr_handle==s_ble_frame_handle){
            s_ble_wait_notify=false;
            if(event->notify_tx.status)atomic_store(&s_ble_tx_failed,true);
            ble_schedule_tx();
        }
        break;
    case BLE_GAP_EVENT_ADV_COMPLETE:
        ble_recording_radio_update();
        break;
    default:
        break;
    }
    return 0;
}

static void ble_on_sync(void)
{
    if (ble_hs_util_ensure_addr(0) != 0) {
        ESP_LOGE(TAG, "BLE: no usable address");
        return;
    }
    ble_hs_id_infer_auto(0, &ble_addr_type);
    s_ble_synced=true;
    ble_recording_radio_update();
}

static void ble_on_reset(int reason)
{
    s_ble_synced=false;s_ble_radio_quiet=false;
    s_status.ble_active=false;s_status.ble_conns=0;
    s_ble_conn=BLE_HS_CONN_HANDLE_NONE;ble_new_epoch();
    ESP_LOGW(TAG, "BLE host reset: %d", reason);
}

static void ble_host_task(void *param)
{
    nimble_port_run();
    nimble_port_freertos_deinit();
}

static void ble_start(void)
{
    const char *name = "FPGA-Instr";
    size_t before=heap_caps_get_free_size(MALLOC_CAP_8BIT);
    if(before<s_ble_heap_budget)return;
    atomic_store(&s_ble_running,true);
    ESP_ERROR_CHECK(nimble_port_init());
    /* The business task/queues live for the boot. Only the host/controller
     * are restarted, so a UART response can never touch a deleted queue. */
    if(!s_ble_in){
        s_ble_in=xQueueCreate(4,sizeof(ble_message_t));s_ble_out=xQueueCreate(8,sizeof(ble_message_t));
        configASSERT(s_ble_in && s_ble_out);
        configASSERT(xTaskCreate(ble_business_task,"cc_ble",6144,NULL,4,NULL)==pdPASS);
    }
    xQueueReset(s_ble_in);xQueueReset(s_ble_out);
    s_ble_synced=false;s_ble_radio_quiet=false;s_ble_conn=BLE_HS_CONN_HANDLE_NONE;
    atomic_store(&s_ble_recording_requested,false);
    ble_new_epoch();
    ble_npl_event_init(&s_ble_tx_event,ble_tx_event,NULL);
    strlcpy(s_status.ble_name, name, sizeof(s_status.ble_name));
    ble_svc_gap_device_name_set(name);
    ble_svc_gap_init();
    ble_svc_gatt_init();
    ble_hs_cfg.sync_cb = ble_on_sync;
    ble_hs_cfg.reset_cb = ble_on_reset;
    int rc = ble_gatts_count_cfg(ble_svcs);
    if (rc != 0) {
        ESP_LOGE(TAG, "ble_gatts_count_cfg: %d", rc);
        return;
    }
    rc = ble_gatts_add_svcs(ble_svcs);
    if (rc != 0) {
        ESP_LOGE(TAG, "ble_gatts_add_svcs: %d", rc);
        return;
    }
    xSemaphoreTake(s_ble_gate,portMAX_DELAY);
    atomic_store(&s_ble_live,true);
    xSemaphoreGive(s_ble_gate);
    nimble_port_freertos_init(ble_host_task);
    size_t after=heap_caps_get_free_size(MALLOC_CAP_8BIT);
    if(before>after && before-after+8192>s_ble_heap_budget)s_ble_heap_budget=before-after+8192;
    ESP_LOGI(TAG, "BLE configuration + CCOMM control service up as \"%s\"", name);
}

bool cc_net_recording_ready(void)
{
    return !atomic_load(&s_ble_running) && !s_ble_lifecycle_failed;
}

static void ble_stop_for_wifi(void)
{
    /* Close the event producer gate before destroying NimBLE's event queue.
     * Do not hold this mutex across host shutdown or any callback. */
    xSemaphoreTake(s_ble_gate,portMAX_DELAY);
    atomic_store(&s_ble_live,false);
    xSemaphoreGive(s_ble_gate);
    int rc=nimble_port_stop();
    if(rc){s_ble_lifecycle_failed=true;ESP_LOGE(TAG,"BLE shutdown failed: %d",rc);return;}
    ble_npl_event_deinit(&s_ble_tx_event);
    rc=nimble_port_deinit();
    if(rc){s_ble_lifecycle_failed=true;ESP_LOGE(TAG,"BLE release failed: %d",rc);return;}
    s_ble_synced=false;s_ble_radio_quiet=false;s_ble_conn=BLE_HS_CONN_HANDLE_NONE;
    s_status.ble_active=false;s_status.ble_conns=0;
    atomic_store(&s_ble_subscribed,false);
    atomic_store(&s_ble_running,false);
    ESP_LOGI(TAG,"Wi-Fi ready: BLE host/controller released, heap=%u",
             (unsigned)heap_caps_get_free_size(MALLOC_CAP_8BIT));
}

void cc_net_poll(void)
{
    uint32_t now=(uint32_t)(esp_timer_get_time()/1000);
    if(s_ble_lifecycle_failed)return;
    if(atomic_load(&s_ap_aids) || atomic_load(&s_ws_consumers)){
        s_ble_idle_since=now;
        if(atomic_load(&s_ble_running))ble_stop_for_wifi();
    }else if(!atomic_load(&s_ble_running) && (uint32_t)(now-s_ble_idle_since)>=5000){
        s_ble_idle_since=now;
        ble_start();
    }
}

/* -------------------------------------------------------------- http: server */

static const httpd_uri_t s_uris[] = {
    {.uri = "/", .method = HTTP_GET, .handler = h_index},
    {.uri = "/index.html", .method = HTTP_GET, .handler = h_index},
    {.uri = "/c_comm.js", .method = HTTP_GET, .handler = h_codec},
    {.uri = "/app.js", .method = HTTP_GET, .handler = h_appjs},
    {.uri = "/score_import.js", .method = HTTP_GET, .handler = h_score_import},
    {.uri = "/score_document.js", .method = HTTP_GET, .handler = h_score_document},
    {.uri = "/preset_catalog.js", .method = HTTP_GET, .handler = h_preset_catalog},
    {.uri = "/challenge.js", .method = HTTP_GET, .handler = h_challenge},
    {.uri = "/score_catalog.js", .method = HTTP_GET, .handler = h_score_catalog},
    {.uri = "/score_library.js", .method = HTTP_GET, .handler = h_score_library},
    {.uri = "/recording_library.js", .method = HTTP_GET, .handler = h_recording_library},
    {.uri = "/vendor/osmd-2.2.1.min.js", .method = HTTP_GET, .handler = h_osmd},
    {.uri = "/vendor/osmd-LICENSE.txt", .method = HTTP_GET, .handler = h_osmd_license},
    {.uri = "/style.css", .method = HTTP_GET, .handler = h_css},
    {.uri = "/api/status", .method = HTTP_GET, .handler = h_status},
    {.uri = "/api/stats", .method = HTTP_GET, .handler = h_stats},
    {.uri = "/api/param", .method = HTTP_GET, .handler = h_param_get},
    {.uri = "/api/param", .method = HTTP_POST, .handler = h_not_on_this_path},
    {.uri = "/api/keymap", .method = HTTP_GET, .handler = h_not_on_this_path},
    {.uri = "/api/keymap", .method = HTTP_POST, .handler = h_not_on_this_path},
    {.uri = "/api/score", .method = HTTP_POST, .handler = h_not_on_this_path},
    {.uri = "/api/score/ctrl", .method = HTTP_POST, .handler = h_not_on_this_path},
    {.uri = "/api/record/start", .method = HTTP_POST, .handler = h_not_on_this_path},
    {.uri = "/api/record/stop", .method = HTTP_POST, .handler = h_not_on_this_path},
    {.uri = "/api/record/state", .method = HTTP_GET, .handler = h_record_state},
    {.uri = "/api/record/wav", .method = HTTP_GET, .handler = h_record_wav},
    {.uri = "/ws", .method = HTTP_GET, .handler = ws_handler, .is_websocket = true,
     .ws_post_handshake_cb = ws_on_handshake_done},
};

static void http_start(void)
{
    httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
    cfg.max_uri_handlers = sizeof(s_uris) / sizeof(s_uris[0]) + 2;
    cfg.stack_size = 8192;
    cfg.lru_purge_enable = true;
    cfg.send_wait_timeout = 1;
    cfg.close_fn = ws_close_socket;
    if (httpd_start(&s_server, &cfg) != ESP_OK) {
        ESP_LOGE(TAG, "httpd_start failed");
        s_server = NULL;
        return;
    }
    for (size_t i = 0; i < sizeof(s_uris) / sizeof(s_uris[0]); i++) {
        httpd_register_uri_handler(s_server, &s_uris[i]);
    }
    ESP_LOGI(TAG, "HTTP+WS on port %d (App at http://<ip>/ )", cfg.server_port);
}

void cc_net_init(void)
{
    for (int i = 0; i < CC_MAX_WS_CLIENTS; i++) {
        s_ws_fds[i] = -1;
    }
    s_ws_mutex = xSemaphoreCreateMutex();
    const esp_timer_create_args_t retry_args={.callback=wifi_retry,.name="cc_sta_retry"};
    ESP_ERROR_CHECK(esp_timer_create(&retry_args,&s_sta_retry));
    wifi_start();
    http_start();
    s_ble_gate=xSemaphoreCreateMutex();
    configASSERT(s_ble_gate);
    ble_start();

    /* Push the ESP's own counters to connected Apps every 2 s, and greet a new
     * client on the tick after its handshake completes. */
    esp_timer_handle_t stats_timer;
    const esp_timer_create_args_t args = {
        .callback = ws_stats_timer,
        .name = "cc_ws_stats",
    };
    if (esp_timer_create(&args, &stats_timer) == ESP_OK) {
        esp_timer_start_periodic(stats_timer, CC_WS_TICK_US);
    }
}

const cc_net_status_t *cc_net_status(void) {
    s_status.ws_send_failures=s_ws_send_failures;
    s_status.ws_queue_overflows=s_ws_overflows;
    return &s_status;
}
