/* Real recorder compiled against a constrained allocator, reproducing the
 * failed 128000-byte allocation observed on ESP32-C3 on 2026-10-22. */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "cc_record.h"

static size_t limit, allocated;
void *heap_caps_malloc(size_t size, int caps)
{
    (void)caps;
    if (size > limit) return NULL;
    void *ptr = malloc(size);
    if (ptr) allocated = size;
    return ptr;
}
void heap_caps_free(void *ptr) { free(ptr); }
void host_stub_log(const char *level, const char *tag, const char *fmt, ...)
{ (void)level; (void)tag; (void)fmt; }
#define REQUIRE(expr) do { if (!(expr)) { printf("FAIL: %s\n", #expr); return 1; } } while (0)

static int run(int fail)
{
    /* The phone stores the complete WS stream. Its unused HTTP preview must
     * leave the live Wi-Fi allocator room for its 1700-byte packet buffers. */
    limit = fail ? 0 : 1024;
    cc_rec_init();
    cc_rec_start(16000);
    int16_t samples[] = {123, -234, 32767};
    uint32_t dropped = cc_rec_push(0, samples, 3);
    if (fail) {
        REQUIRE(cc_rec_capacity_samples() == 0);
        REQUIRE(dropped == 3);
        REQUIRE(cc_rec_pcm_bytes() == 0);
        REQUIRE(cc_rec_stats()->dropped == 3);
        uint8_t byte;
        REQUIRE(cc_rec_read(0, &byte, 1) == 0);
    } else {
        REQUIRE(allocated > 0 && allocated <= 1024);
        REQUIRE(cc_rec_capacity_samples() * 2 == allocated);
        REQUIRE(dropped == 0);
        uint8_t bytes[6];
        REQUIRE(cc_rec_read(0, bytes, sizeof(bytes)) == sizeof(bytes));
        REQUIRE(memcmp(bytes, samples, sizeof(bytes)) == 0);
        size_t capacity = allocated / 2;
        int16_t block[128] = {0};
        for (size_t pos = 3; pos < capacity; ) {
            size_t count = capacity - pos;
            if (count > 128) count = 128;
            REQUIRE(cc_rec_push((uint32_t)pos, block, count) == 0);
            pos += count;
        }
        REQUIRE(cc_rec_push((uint32_t)capacity, samples, 3) == 3);
        REQUIRE(cc_rec_pcm_bytes() == allocated);
        REQUIRE(cc_rec_stats()->overflows == 1);
    }
    cc_rec_flush();
    uint8_t header[44];
    REQUIRE(cc_rec_wav_header(header) == 44);
    uint32_t size = (uint32_t)header[40] | ((uint32_t)header[41] << 8) |
                    ((uint32_t)header[42] << 16) | ((uint32_t)header[43] << 24);
    REQUIRE(size == cc_rec_pcm_bytes());
    REQUIRE(!cc_rec_active());
    puts("RECORD_MEMORY_TEST: PASS");
    return 0;
}
int main(int argc, char **argv)
{
    int fail = argc > 1 && !strcmp(argv[1], "--fail");
    __try { return run(fail); }
    __except(EXCEPTION_EXECUTE_HANDLER) {
        puts("RECORD_MEMORY_TEST: FAIL (invalid memory access after allocation failure)");
        return 1;
    }
}
