/* Host stub of ESP-IDF's <esp_timer.h>. cc_link.c includes it; the stub clock
 * is the harness's virtual millisecond clock, which is the only time base the
 * firmware under test is allowed to see. */
#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int64_t esp_timer_get_time(void); /* microseconds on the virtual clock */

#ifdef __cplusplus
}
#endif
