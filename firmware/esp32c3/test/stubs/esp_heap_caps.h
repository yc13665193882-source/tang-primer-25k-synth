/* Host stub of ESP-IDF's <esp_heap_caps.h>. cc_record.c allocates its PCM buffer
 * through heap_caps_malloc(). */
#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MALLOC_CAP_8BIT (1 << 2)
#define MALLOC_CAP_DEFAULT (1 << 12)

void *heap_caps_malloc(size_t size, int caps);
void heap_caps_free(void *ptr);

#ifdef __cplusplus
}
#endif
