/* Host stub of FreeRTOS's semphr.h. The recursive mutex is a real fiber-blocking
 * lock: while one task owns it another task that calls lock() is parked and
 * cannot make progress. That is what makes the R4 "TX must not hold the RX lock"
 * case observable on the host. */
#pragma once

#include "freertos/FreeRTOS.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef void *SemaphoreHandle_t;

SemaphoreHandle_t xSemaphoreCreateRecursiveMutex(void);
BaseType_t xSemaphoreTakeRecursive(SemaphoreHandle_t sem, TickType_t ticks_to_wait);
BaseType_t xSemaphoreGiveRecursive(SemaphoreHandle_t sem);

#ifdef __cplusplus
}
#endif
