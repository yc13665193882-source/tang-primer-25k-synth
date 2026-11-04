/* Host stub-test harness implementation for cc_link.c.
 *
 * See host_stub.h for the contract. Implementation notes:
 *  - the two firmware tasks run as Win32 fibers, so a task can be parked in the
 *    middle of vTaskDelay()/uart_read_bytes()/lock() and resumed later without
 *    any real thread and without any real sleeping; the whole scenario is a
 *    deterministic function of the virtual clock,
 *  - the firmware's recursive mutex is a genuine fiber-blocking lock, so "the TX
 *    path held the RX lock" is observable as "the RX task stopped reading".
 */

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "host_stub.h"

#include "driver/gpio.h"
#include "driver/uart.h"
#include "esp_err.h"
#include "esp_heap_caps.h"
#include "esp_log.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/semphr.h"
#include "freertos/task.h"

/* ------------------------------------------------------------------ state */

#define STUB_MAX_TASKS 8
#define STUB_GPIO_MAX 64
#define STUB_LOG_CAP (256 * 1024)
#define STUB_HOSTERR_CAP (64 * 1024)

typedef struct {
    TaskFunction_t fn;
    const char *name;
    LPVOID fiber;
    int state; /* 0 = ready, 1 = sleeping until wake_at, 2 = finished */
    uint32_t wake_at;
} stub_task_t;

static stub_task_t s_task[STUB_MAX_TASKS];
static int s_ntasks;
static int s_cur = -1; /* index of the running task, -1 = harness/scheduler */
static LPVOID s_sched_fiber;
static uint32_t s_tick; /* virtual milliseconds */

typedef struct {
    int owner; /* task index, -1 = free */
    int depth;
} stub_mutex_t;
static stub_mutex_t s_mutex;

static uint8_t s_rx[8192];
static size_t s_rx_rd;
static size_t s_rx_len;

static uint8_t *s_wire;
static size_t s_wire_len;
static size_t s_wire_cap;
static size_t s_wire_rd;
static uint32_t s_wire_frames;
static uint32_t s_wire_garbage;

static int s_level[STUB_GPIO_MAX];
static int s_mode[STUB_GPIO_MAX];

static uint32_t s_read_calls;
static uint32_t s_write_calls;
static uint32_t s_tx_wait_calls;

static bool s_write_ok = true;
static int s_tx_wait_stall_ms;
static bool s_tx_wait_time_out;
static int s_tx_wait_times; /* < 0 = forever */

static char *s_hosterr;
static size_t s_hosterr_len;

static char s_log[STUB_LOG_CAP];
static size_t s_log_len;

static uint64_t s_watchdog_t0;

static void run_ready_tasks(void);
static void stub_pump(uint32_t ms);

/* ------------------------------------------------------------------ errors */

static void hosterr_append(const char *s)
{
    if (!s_hosterr) {
        s_hosterr = (char *)malloc(STUB_HOSTERR_CAP);
        if (!s_hosterr) {
            return;
        }
        s_hosterr[0] = '\0';
    }
    size_t n = strlen(s);
    if (s_hosterr_len + n + 1 >= STUB_HOSTERR_CAP) {
        return;
    }
    memcpy(s_hosterr + s_hosterr_len, s, n);
    s_hosterr_len += n;
    s_hosterr[s_hosterr_len] = '\0';
}

void stub_fatal(const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    hosterr_append(buf);
    hosterr_append("\n");
    fprintf(stderr, "HOST STUB FATAL: %s\n", buf);
    fflush(stdout);
    fflush(stderr);
    exit(3);
}

void host_stub_check_failed(const char *expr, int rc, const char *file, int line)
{
    char buf[512];
    snprintf(buf, sizeof(buf), "ESP_ERROR_CHECK(%s) failed rc=%d at %s:%d", expr, rc, file,
             line);
    hosterr_append(buf);
    hosterr_append("\n");
    fprintf(stderr, "HOST STUB FATAL: %s\n", buf);
    fflush(stdout);
    fflush(stderr);
    exit(3);
}

uint64_t stub_real_ms(void)
{
    return (uint64_t)GetTickCount64();
}

/* -------------------------------------------------------------------- log */

void host_stub_log(const char *level, const char *tag, const char *fmt, ...)
{
    char buf[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);

    int n = printf("[%7u] %s %s: %s\n", (unsigned)s_tick, level, tag ? tag : "?", buf);
    (void)n;
    if (s_log_len < STUB_LOG_CAP - 1) {
        size_t room = STUB_LOG_CAP - 1 - s_log_len;
        int w = snprintf(s_log + s_log_len, room, "[%7u] %s %s: %s\n", (unsigned)s_tick,
                         level, tag ? tag : "?", buf);
        if (w > 0) {
            s_log_len += ((size_t)w < room) ? (size_t)w : room - 1;
        }
    }
}

const char *stub_log_text(void) { return s_log; }

void stub_log_clear(void)
{
    s_log_len = 0;
    if (s_log) {
        s_log[0] = '\0';
    }
}

/* ---------------------------------------------------------------- fibers */

static void CALLBACK fiber_entry(void *arg)
{
    int idx = (int)(intptr_t)arg;
    s_task[idx].fn(NULL);
    s_task[idx].state = 2;
    SwitchToFiber(s_sched_fiber); /* never returns */
}

static void run_task(int i)
{
    s_cur = i;
    s_task[i].state = 0;
    SwitchToFiber(s_task[i].fiber);
    s_cur = -1;
}

static void fiber_block_until(uint32_t wake_at)
{
    int me = s_cur;
    if (me < 0) {
        stub_fatal("fiber_block_until() called from the harness thread");
    }
    s_task[me].state = 1;
    s_task[me].wake_at = wake_at;
    s_cur = -1;
    SwitchToFiber(s_sched_fiber);
}

static void run_ready_tasks(void)
{
    for (int guard = 0; guard < 2000000; guard++) {
        bool switched = false;
        for (int i = 0; i < s_ntasks; i++) {
            stub_task_t *t = &s_task[i];
            if (t->state == 2) {
                continue;
            }
            if (t->state == 1 && t->wake_at > s_tick) {
                continue;
            }
            run_task(i);
            switched = true;
        }
        if (!switched) {
            return;
        }
    }
    stub_fatal("task scheduler did not quiesce (a task never blocks?)");
}

void stub_advance(uint32_t ms, uint32_t step_ms)
{
    if (step_ms == 0) {
        step_ms = 1;
    }
    uint32_t target = s_tick + ms;
    while (s_tick < target) {
        if (stub_real_ms() - s_watchdog_t0 > 60000u) {
            stub_fatal("harness watchdog: a scenario ran for more than 60 s of wall clock "
                       "(virtual tick %u) - the firmware is not converging",
                       (unsigned)s_tick);
        }
        uint32_t next = s_tick + step_ms;
        if (next > target) {
            next = target;
        }
        s_tick = next;
        run_ready_tasks();
    }
}

static void stub_pump(uint32_t ms)
{
    if (ms == 0) {
        ms = 1;
    }
    uint32_t target = s_tick + ms;
    while (s_tick < target) {
        s_tick++;
        run_ready_tasks();
    }
}

uint32_t stub_now_ms(void) { return s_tick; }
uint32_t stub_real_ms32(void) { return (uint32_t)GetTickCount64(); }
int stub_task_count(void) { return s_ntasks; }

/* --------------------------------------------------------------- FreeRTOS */

BaseType_t xTaskCreate(TaskFunction_t fn, const char *name, uint32_t stack_depth, void *arg,
                       UBaseType_t priority, void **out_handle)
{
    (void)stack_depth;
    (void)priority;
    if (out_handle) {
        *out_handle = NULL;
    }
    if (s_ntasks >= STUB_MAX_TASKS) {
        stub_fatal("more than %d firmware tasks created", STUB_MAX_TASKS);
    }
    if (!s_sched_fiber) {
        s_sched_fiber = ConvertThreadToFiber(NULL);
        if (!s_sched_fiber) {
            stub_fatal("ConvertThreadToFiber failed");
        }
    }
    int idx = s_ntasks++;
    s_task[idx].fn = fn;
    s_task[idx].name = name;
    s_task[idx].state = 0;
    s_task[idx].wake_at = 0;
    s_task[idx].fiber = CreateFiber(256 * 1024, fiber_entry, (void *)(intptr_t)idx);
    if (!s_task[idx].fiber) {
        stub_fatal("CreateFiber failed");
    }
    return pdPASS;
}

void vTaskDelay(TickType_t ticks)
{
    if (s_cur < 0) {
        stub_pump(ticks ? (uint32_t)ticks : 1u);
        return;
    }
    uint32_t t = ticks ? (uint32_t)ticks : 1u;
    fiber_block_until(s_tick + t);
}

TickType_t xTaskGetTickCount(void) { return (TickType_t)s_tick; }

void vTaskDelete(void *handle)
{
    (void)handle;
}

SemaphoreHandle_t xSemaphoreCreateRecursiveMutex(void)
{
    s_mutex.owner = -1;
    s_mutex.depth = 0;
    return (SemaphoreHandle_t)&s_mutex;
}

BaseType_t xSemaphoreTakeRecursive(SemaphoreHandle_t sem, TickType_t ticks_to_wait)
{
    stub_mutex_t *m = (stub_mutex_t *)sem;
    int me = s_cur;
    uint32_t waited = 0;
    if (!m) {
        return pdFALSE;
    }
    for (;;) {
        if (m->depth == 0) {
            m->owner = me;
            m->depth = 1;
            return pdTRUE;
        }
        if (me >= 0 && m->owner == me) {
            m->depth++;
            return pdTRUE;
        }
        if (me < 0) {
            /* The harness thread wants the link lock while a firmware task holds
             * it: keep the virtual machine running until it is released. */
            stub_pump(1);
            if (++waited > 2000000u) {
                stub_fatal("harness thread could not take the link lock");
            }
        } else {
            if (ticks_to_wait != portMAX_DELAY && waited >= (uint32_t)ticks_to_wait) {
                return pdFALSE;
            }
            fiber_block_until(s_tick + 1u);
            waited++;
        }
    }
}

BaseType_t xSemaphoreGiveRecursive(SemaphoreHandle_t sem)
{
    stub_mutex_t *m = (stub_mutex_t *)sem;
    if (!m || m->depth <= 0) {
        stub_fatal("xSemaphoreGiveRecursive on a free mutex");
    }
    if (s_cur >= 0 && m->owner != s_cur) {
        stub_fatal("task %d released a mutex owned by %d", s_cur, m->owner);
    }
    if (--m->depth == 0) {
        m->owner = -1;
    }
    return pdTRUE;
}

/* ------------------------------------------------------------------- GPIO */

esp_err_t gpio_config(const gpio_config_t *cfg)
{
    if (!cfg) {
        return ESP_ERR_INVALID_ARG;
    }
    for (int pin = 0; pin < STUB_GPIO_MAX; pin++) {
        if (cfg->pin_bit_mask & (1ULL << pin)) {
            s_mode[pin] = (int)cfg->mode;
        }
    }
    return ESP_OK;
}

esp_err_t gpio_set_level(gpio_num_t pin, uint32_t level)
{
    if (pin < 0 || pin >= STUB_GPIO_MAX) {
        return ESP_ERR_INVALID_ARG;
    }
    s_level[pin] = level ? 1 : 0;
    return ESP_OK;
}

int gpio_get_level(gpio_num_t pin)
{
    if (pin < 0 || pin >= STUB_GPIO_MAX) {
        return 0;
    }
    return s_level[pin];
}

void stub_gpio_force_level(int pin, int level)
{
    if (pin < 0 || pin >= STUB_GPIO_MAX) {
        stub_fatal("stub_gpio_force_level: pin %d out of range", pin);
    }
    s_level[pin] = level ? 1 : 0;
}

int stub_gpio_level(int pin)
{
    if (pin < 0 || pin >= STUB_GPIO_MAX) {
        return -1;
    }
    return s_level[pin];
}

int stub_gpio_mode(int pin)
{
    if (pin < 0 || pin >= STUB_GPIO_MAX) {
        return -1;
    }
    return s_mode[pin];
}

/* ------------------------------------------------------------------- UART */

static void wire_append(const void *src, size_t n)
{
    if (s_wire_len + n > s_wire_cap) {
        size_t cap = s_wire_cap ? s_wire_cap * 2 : 8192;
        while (cap < s_wire_len + n) {
            cap *= 2;
        }
        uint8_t *p = (uint8_t *)realloc(s_wire, cap);
        if (!p) {
            stub_fatal("out of memory growing the wire log");
        }
        s_wire = p;
        s_wire_cap = cap;
    }
    memcpy(s_wire + s_wire_len, src, n);
    s_wire_len += n;
}

void stub_uart_inject(const uint8_t *data, size_t len)
{
    if (!data || !len) {
        return;
    }
    if (s_rx_len + len > sizeof(s_rx)) {
        stub_fatal("RX FIFO stub overflow (%u + %u bytes)", (unsigned)s_rx_len,
                   (unsigned)len);
    }
    if (s_rx_rd > 0 && s_rx_rd + s_rx_len + len > sizeof(s_rx)) {
        memmove(s_rx, s_rx + s_rx_rd, s_rx_len);
        s_rx_rd = 0;
    }
    memcpy(s_rx + s_rx_rd + s_rx_len, data, len);
    s_rx_len += len;
}

void stub_uart_set_write_ok(bool ok) { s_write_ok = ok; }

void stub_uart_set_tx_wait(int stall_ms, bool time_out, int times)
{
    s_tx_wait_stall_ms = stall_ms;
    s_tx_wait_time_out = time_out;
    s_tx_wait_times = times;
}

void stub_uart_clear_tx_wait(void)
{
    s_tx_wait_stall_ms = 0;
    s_tx_wait_time_out = false;
    s_tx_wait_times = 0;
}

uint32_t stub_uart_read_calls(void) { return s_read_calls; }
uint32_t stub_uart_write_calls(void) { return s_write_calls; }
uint32_t stub_uart_tx_wait_calls(void) { return s_tx_wait_calls; }

esp_err_t uart_driver_install(uart_port_t uart_num, int rx_buffer_size, int tx_buffer_size,
                              int queue_size, QueueHandle_t *uart_queue, int intr_alloc_flags)
{
    (void)uart_num;
    (void)rx_buffer_size;
    (void)tx_buffer_size;
    (void)queue_size;
    (void)intr_alloc_flags;
    if (uart_queue) {
        *uart_queue = NULL;
    }
    return ESP_OK;
}

esp_err_t uart_param_config(uart_port_t uart_num, const uart_config_t *cfg)
{
    (void)uart_num;
    (void)cfg;
    return ESP_OK;
}

esp_err_t uart_set_pin(uart_port_t uart_num, int tx_io_num, int rx_io_num, int rts_io_num,
                       int cts_io_num, int dtr_io_num, int dsr_io_num)
{
    (void)uart_num;
    (void)tx_io_num;
    (void)rx_io_num;
    (void)rts_io_num;
    (void)cts_io_num;
    (void)dtr_io_num;
    (void)dsr_io_num;
    return ESP_OK;
}

esp_err_t uart_set_hw_flow_ctrl(uart_port_t uart_num, uart_hw_flowcontrol_t flow_ctrl,
                                uint8_t rx_thresh)
{
    (void)uart_num;
    (void)flow_ctrl;
    (void)rx_thresh;
    return ESP_OK;
}

int uart_write_bytes(uart_port_t uart_num, const void *src, size_t size)
{
    (void)uart_num;
    s_write_calls++;
    if (!s_write_ok) {
        return -1;
    }
    wire_append(src, size);
    return (int)size;
}

int uart_read_bytes(uart_port_t uart_num, void *buf, uint32_t length, uint32_t ticks_to_wait)
{
    (void)uart_num;
    s_read_calls++;
    if (s_cur < 0) {
        /* Harness thread: only ever used to observe, never to consume. */
        return 0;
    }
    /* The stub returns as soon as the FIFO is empty rather than blocking for the
     * whole requested timeout: the firmware's RX task then runs its poll loop
     * (~1 ms cadence) instead of once per 20 ms. That only tightens timing
     * resolution - every delay the firmware asks for is still honoured - and it
     * is what makes the flow-control timing cases deterministic. */
    (void)ticks_to_wait;
    if (s_rx_len == 0) {
        fiber_block_until(s_tick + 1u);
        if (s_rx_len == 0) {
            return 0;
        }
    }
    size_t n = (s_rx_len < (size_t)length) ? s_rx_len : (size_t)length;
    memcpy(buf, s_rx + s_rx_rd, n);
    s_rx_rd += n;
    s_rx_len -= n;
    if (s_rx_len == 0) {
        s_rx_rd = 0;
    }
    return (int)n;
}

esp_err_t uart_wait_tx_done(uart_port_t uart_num, uint32_t ticks_to_wait)
{
    (void)uart_num;
    (void)ticks_to_wait;
    s_tx_wait_calls++;
    int stall = 0;
    bool time_out = false;
    if (s_tx_wait_times != 0) {
        stall = s_tx_wait_stall_ms;
        time_out = s_tx_wait_time_out;
        if (s_tx_wait_times > 0) {
            s_tx_wait_times--;
        }
    }
    if (stall > 0) {
        if (s_cur < 0) {
            stub_pump((uint32_t)stall);
        } else {
            fiber_block_until(s_tick + (uint32_t)stall);
        }
    }
    return time_out ? ESP_ERR_TIMEOUT : ESP_OK;
}

esp_err_t uart_flush_input(uart_port_t uart_num)
{
    (void)uart_num;
    s_rx_rd = 0;
    s_rx_len = 0;
    return ESP_OK;
}

esp_err_t uart_get_buffered_data_len(uart_port_t uart_num, size_t *size)
{
    (void)uart_num;
    if (size) {
        *size = s_rx_len;
    }
    return ESP_OK;
}

/* -------------------------------------------------------- the wire parser */

/* Deliberately independent of cc_proto.c: it re-derives CRC-16/CCITT-FALSE so a
 * bug in the firmware's own encoder cannot hide behind the firmware's decoder. */
static uint16_t wire_crc16(const uint8_t *d, size_t n)
{
    uint16_t crc = 0xFFFFu;
    for (size_t i = 0; i < n; i++) {
        crc ^= (uint16_t)((uint16_t)d[i] << 8);
        for (int b = 0; b < 8; b++) {
            crc = (crc & 0x8000u) ? (uint16_t)((uint16_t)(crc << 1) ^ 0x1021u)
                                  : (uint16_t)(crc << 1);
        }
    }
    return crc;
}

void stub_wire_reset(void)
{
    s_wire_len = 0;
    s_wire_rd = 0;
    s_wire_frames = 0;
    s_wire_garbage = 0;
}

size_t stub_wire_bytes(void) { return s_wire_len; }
uint32_t stub_wire_frames(void) { return s_wire_frames; }
uint32_t stub_wire_garbage_bytes(void) { return s_wire_garbage; }

const uint8_t *stub_wire_raw(size_t *len)
{
    if (len) {
        *len = s_wire_len;
    }
    return s_wire;
}

bool stub_wire_pop(uint8_t *type, uint16_t *seq, uint8_t *payload, uint16_t *len)
{
    while (s_wire_rd + 10u <= s_wire_len) {
        if (s_wire[s_wire_rd] != 0xA5u || s_wire[s_wire_rd + 1] != 0x5Au) {
            s_wire_rd++;
            s_wire_garbage++;
            continue;
        }
        uint8_t ver = s_wire[s_wire_rd + 2];
        uint16_t ln = (uint16_t)(s_wire[s_wire_rd + 6] | ((uint16_t)s_wire[s_wire_rd + 7] << 8));
        if (ln > 512u || ver != 0x01u) {
            s_wire_rd += 2u;
            s_wire_garbage += 2u;
            continue;
        }
        size_t total = 8u + (size_t)ln + 2u;
        if (s_wire_rd + total > s_wire_len) {
            return false; /* frame still being written */
        }
        uint16_t got = (uint16_t)(s_wire[s_wire_rd + 8u + ln] |
                                  ((uint16_t)s_wire[s_wire_rd + 9u + ln] << 8));
        uint16_t calc = wire_crc16(s_wire + s_wire_rd + 2u, 6u + (size_t)ln);
        if (got != calc) {
            s_wire_rd += 2u;
            s_wire_garbage += 2u;
            continue;
        }
        if (type) {
            *type = s_wire[s_wire_rd + 3];
        }
        if (seq) {
            *seq = (uint16_t)(s_wire[s_wire_rd + 4] | ((uint16_t)s_wire[s_wire_rd + 5] << 8));
        }
        if (len) {
            *len = ln;
        }
        if (payload && ln) {
            memcpy(payload, s_wire + s_wire_rd + 8u, ln);
        }
        s_wire_rd += total;
        s_wire_frames++;
        return true;
    }
    return false;
}

/* ------------------------------------------------------------------- misc */

void *heap_caps_malloc(size_t size, int caps)
{
    (void)caps;
    return malloc(size);
}

void heap_caps_free(void *ptr) { free(ptr); }

int64_t esp_timer_get_time(void) { return (int64_t)s_tick * 1000; }

void stub_reset(void)
{
    s_tick = 0;
    s_watchdog_t0 = stub_real_ms();
    s_ntasks = 0;
    s_cur = -1;
    memset(s_task, 0, sizeof(s_task));
    s_mutex.owner = -1;
    s_mutex.depth = 0;
    s_rx_rd = 0;
    s_rx_len = 0;
    memset(s_level, 0, sizeof(s_level));
    memset(s_mode, 0xff, sizeof(s_mode)); /* -1: never configured */
    s_read_calls = 0;
    s_write_calls = 0;
    s_tx_wait_calls = 0;
    s_write_ok = true;
    s_tx_wait_stall_ms = 0;
    s_tx_wait_time_out = false;
    s_tx_wait_times = 0;
    stub_wire_reset();
    stub_log_clear();
    if (s_hosterr) {
        s_hosterr[0] = '\0';
    }
    s_hosterr_len = 0;
}
