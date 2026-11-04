/* Host stub of FreeRTOS.h. The harness runs the two firmware tasks as Windows
 * fibers under a virtual millisecond clock: one "tick" is one millisecond and
 * vTaskDelay() never really sleeps, it parks the fiber until the scheduler
 * advances the virtual clock. Part of the cc_link.c host stub-test harness. */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef uint32_t TickType_t;
typedef int BaseType_t;
typedef unsigned int UBaseType_t;

#define pdTRUE ((BaseType_t)1)
#define pdFALSE ((BaseType_t)0)
#define pdPASS ((BaseType_t)1)
#define pdFAIL ((BaseType_t)0)

#define configTICK_RATE_HZ 1000
#define portTICK_PERIOD_MS 1u
#define portMAX_DELAY ((TickType_t)0xFFFFFFFFu)
#define pdMS_TO_TICKS(ms) ((TickType_t)(ms))

#ifdef __cplusplus
}
#endif
