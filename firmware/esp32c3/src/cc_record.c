#include "cc_record.h"

#include <string.h>

#include "esp_heap_caps.h"
#include "esp_log.h"

static const char *TAG = "cc_rec";

static int16_t *s_pcm;
static size_t s_capacity; /* samples */
static uint32_t s_crc_running = 0xFFFFFFFFu;

static cc_rec_stats_t s_stats;

void cc_rec_init(void)
{
    if (!s_pcm) {
        s_pcm = heap_caps_malloc(CC_REC_MAX_SAMPLES * sizeof(int16_t), MALLOC_CAP_8BIT);
        s_capacity = s_pcm ? CC_REC_MAX_SAMPLES : 0;
        if (s_pcm) {
            ESP_LOGI(TAG, "HTTP record cache %u samples (%u ms); full recording streams to App",
                     (unsigned)s_capacity, (unsigned)(s_capacity * 1000u / CC_REC_RATE_HZ));
        } else {
            ESP_LOGE(TAG, "HTTP record cache unavailable; live App streaming remains enabled");
        }
    }
    cc_rec_reset();
}

void cc_rec_reset(void)
{
    memset(&s_stats, 0, sizeof(s_stats));
    s_stats.rate_hz = CC_REC_RATE_HZ;
    s_crc_running = 0xFFFFFFFFu;
}

void cc_rec_start(uint32_t rate_hz)
{
    cc_rec_reset();
    s_stats.active = true;
    s_stats.rate_hz = rate_hz ? rate_hz : CC_REC_RATE_HZ;
}

void cc_rec_stop(void) { s_stats.active = false; }

/* U1 §4: STOP must flush. The WAV header is generated on demand from
 * s_stats.samples, so the only thing a flush has to guarantee is that the
 * length is frozen on the unique-sample count and that the reported CRC covers
 * exactly those bytes. No sample is ever added here. */
void cc_rec_flush(void)
{
    s_stats.active = false;
    s_stats.data_crc32 = s_crc_running ^ 0xFFFFFFFFu;
    ESP_LOGI(TAG, "recording flushed: %u unique samples (%u bytes), %u dropped, %u gaps",
             (unsigned)s_stats.samples, (unsigned)cc_rec_pcm_bytes(),
             (unsigned)s_stats.dropped, (unsigned)s_stats.gaps);
}

void cc_rec_note_gap(uint32_t first_missing, uint32_t count)
{
    if (!count) {
        return;
    }
    if (s_stats.gaps == 0 || s_stats.dropped == 0) {
        s_stats.first_dropped_index = first_missing;
    }
    s_stats.gaps++;
    s_stats.dropped += count;
    s_stats.last_dropped_index = first_missing + count - 1;
}

/* CRC-32/IEEE (reflected, poly 0xEDB88320), no final xor here. */
static uint32_t crc32_update(uint32_t crc, const void *data, size_t n)
{
    const uint8_t *p = (const uint8_t *)data;
    for (size_t i = 0; i < n; i++) {
        crc ^= p[i];
        for (int b = 0; b < 8; b++) {
            crc = (crc >> 1) ^ (0xEDB88320u & (uint32_t)(-(int32_t)(crc & 1u)));
        }
    }
    return crc;
}

uint32_t cc_rec_push(uint32_t first_index, const int16_t *samples, size_t count)
{
    if (!samples || !count) {
        return 0;
    }
    if (s_stats.have_index && first_index != s_stats.next_index) {
        if ((int32_t)(first_index - s_stats.next_index) > 0) {
            cc_rec_note_gap(s_stats.next_index, first_index - s_stats.next_index);
        }
    }
    s_stats.have_index = true;
    s_stats.frames++;

    size_t room = (s_capacity > s_stats.samples) ? (s_capacity - s_stats.samples) : 0;
    size_t take = count;
    uint32_t dropped = 0;
    if (take > room) {
        take = room;
        dropped = (uint32_t)(count - take);
        s_stats.overflows++;
    }
    if (take) {
        memcpy(&s_pcm[s_stats.samples], samples, take * sizeof(int16_t));
        s_crc_running = crc32_update(s_crc_running, &s_pcm[s_stats.samples],
                                     take * sizeof(int16_t));
        s_stats.samples += (uint32_t)take;
    }
    if (dropped) {
        cc_rec_note_gap(first_index + (uint32_t)take, dropped);
    }
    s_stats.next_index = first_index + (uint32_t)count;
    return dropped;
}

const cc_rec_stats_t *cc_rec_stats(void)
{
    s_stats.data_crc32 = s_crc_running ^ 0xFFFFFFFFu;
    return &s_stats;
}

bool cc_rec_active(void) { return s_stats.active; }

size_t cc_rec_pcm_bytes(void) { return (size_t)s_stats.samples * sizeof(int16_t); }
size_t cc_rec_capacity_samples(void) { return s_capacity; }

size_t cc_rec_read(size_t offset, uint8_t *dst, size_t max)
{
    size_t total = cc_rec_pcm_bytes();
    if (offset >= total) {
        return 0;
    }
    size_t n = total - offset;
    if (n > max) {
        n = max;
    }
    memcpy(dst, (const uint8_t *)s_pcm + offset, n);
    return n;
}

static void put_u32le(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)((v >> 8) & 0xFF);
    p[2] = (uint8_t)((v >> 16) & 0xFF);
    p[3] = (uint8_t)((v >> 24) & 0xFF);
}

static void put_u16le(uint8_t *p, uint16_t v)
{
    p[0] = (uint8_t)(v & 0xFF);
    p[1] = (uint8_t)(v >> 8);
}

size_t cc_rec_wav_header(uint8_t *dst)
{
    uint32_t data_bytes = (uint32_t)cc_rec_pcm_bytes();
    uint32_t rate = s_stats.rate_hz ? s_stats.rate_hz : CC_REC_RATE_HZ;
    uint32_t byte_rate = rate * CC_REC_CHANNELS * (CC_REC_BITS / 8);
    memcpy(dst, "RIFF", 4);
    put_u32le(dst + 4, 36 + data_bytes);
    memcpy(dst + 8, "WAVE", 4);
    memcpy(dst + 12, "fmt ", 4);
    put_u32le(dst + 16, 16);
    put_u16le(dst + 20, 1); /* PCM */
    put_u16le(dst + 22, CC_REC_CHANNELS);
    put_u32le(dst + 24, rate);
    put_u32le(dst + 28, byte_rate);
    put_u16le(dst + 32, (uint16_t)(CC_REC_CHANNELS * (CC_REC_BITS / 8)));
    put_u16le(dst + 34, CC_REC_BITS);
    memcpy(dst + 36, "data", 4);
    put_u32le(dst + 40, data_bytes);
    return 44;
}
