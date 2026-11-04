/* Host stub of ESP-IDF's <esp_err.h>.
 *
 * Part of the cc_link.c host stub-test harness. Only the symbols the firmware
 * sources under test (cc_link.c / cc_proto.c / cc_record.c / cc_param.c)
 * actually reference are provided. Nothing here is used on the device.
 */
#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int esp_err_t;

#define ESP_OK 0
#define ESP_FAIL (-1)
#define ESP_ERR_NO_MEM 0x101
#define ESP_ERR_INVALID_ARG 0x102
#define ESP_ERR_INVALID_STATE 0x103
#define ESP_ERR_INVALID_SIZE 0x104
#define ESP_ERR_NOT_FOUND 0x105
#define ESP_ERR_NOT_SUPPORTED 0x106
#define ESP_ERR_TIMEOUT 0x107

/* Reported by ESP_ERROR_CHECK on the host instead of aborting the process. */
void host_stub_check_failed(const char *expr, int rc, const char *file, int line);

#define ESP_ERROR_CHECK(x)                                                             \
    do {                                                                               \
        esp_err_t err_rc_ = (x);                                                       \
        if (err_rc_ != ESP_OK) {                                                       \
            host_stub_check_failed(#x, (int)err_rc_, __FILE__, __LINE__);              \
        }                                                                              \
    } while (0)

#define ESP_ERROR_CHECK_WITHOUT_ABORT(x) (x)

#ifdef __cplusplus
}
#endif
