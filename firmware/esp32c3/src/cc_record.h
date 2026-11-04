/*
 * Recording buffer (ESP32 side).
 *
 * The ESP32 never invents audio. It only stores AUDIO_DATA payloads that
 * arrived from the FPGA (which in turn must be B's real low-pass decimated
 * effect output). Anything the ESP generates itself is a link test and is
 * never written here, so a downloaded WAV cannot silently contain test tones.
 *
 * Overflow policy: when the buffer is full the ESP32 drops samples, counts
 * them and reports an AUDIO_GAP. It never back-pressures I2S and never claims
 * a continuous recording.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define CC_REC_RATE_HZ 16000
#define CC_REC_BITS 16
#define CC_REC_CHANNELS 1
/* Auxiliary HTTP-download cache only: full recordings are assembled from the
 * live WS stream by the App. The C3 must also fit Wi-Fi, BLE, UART and their
 * runtime buffers; reserving 128000 contiguous bytes was not viable on board.
 * A 1 KiB / 32 ms diagnostic preview leaves 7 KiB more heap for the Wi-Fi
 * task. The App does not fetch this preview: it stores the complete,
 * unmodified 16 kHz / 16 bit WS stream independently of this cache. */
#define CC_REC_MAX_SAMPLES 512u

typedef struct {
    bool active;
    uint32_t rate_hz;
    uint32_t samples;        /* samples stored (== bytes/2) */
    uint32_t dropped;        /* samples lost to overflow or link loss */
    uint32_t overflows;      /* times the buffer refused a write */
    uint32_t gaps;           /* AUDIO_GAP reports seen */
    uint32_t frames;         /* AUDIO_DATA frames accepted */
    uint32_t next_index;     /* sample index we expect next */
    bool have_index;
    uint32_t data_crc32;
    uint32_t first_dropped_index;
    uint32_t last_dropped_index;
} cc_rec_stats_t;

void cc_rec_init(void);
void cc_rec_start(uint32_t rate_hz);
void cc_rec_stop(void);
/* STOP flush (U1 §4): freeze the recording at the unique-sample count actually
 * stored. The final AUDIO_DATA packet may carry fewer than the nominal block of
 * samples, and duplicates must never lengthen the WAV - both are already true
 * because s_stats.samples only ever counts samples this module accepted. */
void cc_rec_flush(void);
void cc_rec_reset(void);

/* Append samples that arrived in an AUDIO_DATA frame. Returns dropped count. */
uint32_t cc_rec_push(uint32_t first_index, const int16_t *samples, size_t count);

/* Record a gap reported by the peer (AUDIO_GAP) or detected by index jump. */
void cc_rec_note_gap(uint32_t first_missing, uint32_t count);

const cc_rec_stats_t *cc_rec_stats(void);
bool cc_rec_active(void);

/* Bytes of PCM currently stored. */
size_t cc_rec_pcm_bytes(void);
/* Actual allocated capacity; zero if allocation failed. */
size_t cc_rec_capacity_samples(void);

/* Copy out PCM bytes [offset, offset+max) from the stored recording. */
size_t cc_rec_read(size_t offset, uint8_t *dst, size_t max);

/* Write the 44 byte RIFF/WAVE header for what is stored right now. */
size_t cc_rec_wav_header(uint8_t *dst);
