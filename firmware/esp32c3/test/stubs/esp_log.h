/* Host stub of ESP-IDF's <esp_log.h>: logs go to the captured host log so the
 * harness can grep firmware decisions (HELLO/ACK/backpressure reasons) out of
 * the raw run log. Part of the cc_link.c host stub-test harness. */
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

void host_stub_log(const char *level, const char *tag, const char *fmt, ...);

#define ESP_LOGE(tag, fmt, ...) host_stub_log("E", tag, fmt, ##__VA_ARGS__)
#define ESP_LOGW(tag, fmt, ...) host_stub_log("W", tag, fmt, ##__VA_ARGS__)
#define ESP_LOGI(tag, fmt, ...) host_stub_log("I", tag, fmt, ##__VA_ARGS__)
#define ESP_LOGD(tag, fmt, ...) host_stub_log("D", tag, fmt, ##__VA_ARGS__)
#define ESP_LOGV(tag, fmt, ...) host_stub_log("V", tag, fmt, ##__VA_ARGS__)

#ifdef __cplusplus
}
#endif
