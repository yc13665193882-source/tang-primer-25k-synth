#include "cc_param.h"

#include "cc_proto.h"
#include "cc_record.h"

/* U1 §5, verbatim: publishing an id does not implement it.
 *
 * has_default is true only where U1 §5 prints a default. Rows marked false are
 * published with their range but no default: the source document does not give
 * one, and inventing a number would misrepresent the contract in GET /api/param
 * exactly the way a fake OK would. */
static const cc_param_row_t s_table[] = {
    /* id, name, owner, kind, implemented, writable, min, max, default, has_default */
    {CC_P_DEBOUNCE_MS, "debounce_ms", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 1, 3, 3, true},
    {CC_P_KEYMAP_REV, "keymap_rev", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, false, 0, 255, 0, false},
    {CC_P_EXPR_MIN_GAIN_Q15, "pressure_floor_q15", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 0, 16384, 2048, true},
    {CC_P_EXPR_DEADZONE, "pressure_deadzone", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 0, 512, 32, true},
    {CC_P_TIMBRE, "timbre", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 0, 6, 0, true},
    {CC_P_MASTER_GAIN_Q15, "master_gain_q15", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 0, 32768, 32768, true},
    {CC_P_BLE_NAME, "ble_name", CC_PARAM_OWNER_ESP, CC_PARAM_STRING, false, false, 0, 0, 0, false},
    {CC_P_WIFI_SSID, "wifi_ssid", CC_PARAM_OWNER_ESP, CC_PARAM_STRING, false, false, 0, 0, 0, false},
    {CC_P_RECORD_RATE_HZ, "record_rate_hz", CC_PARAM_OWNER_ESP, CC_PARAM_INT32, true, false, CC_REC_RATE_HZ, CC_REC_RATE_HZ, CC_REC_RATE_HZ, true},
    {CC_P_RECORD_BITS, "record_bits", CC_PARAM_OWNER_ESP, CC_PARAM_INT32, true, false, CC_REC_BITS, CC_REC_BITS, CC_REC_BITS, true},
    {CC_P_RECORD_CHANNELS, "record_channels", CC_PARAM_OWNER_ESP, CC_PARAM_INT32, true, false, CC_REC_CHANNELS, CC_REC_CHANNELS, CC_REC_CHANNELS, true},
    {CC_P_SCORE_TEMPO_SCALE, "score_tempo_scale_q8", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 128, 512, 256, true},
    {CC_P_LED_BRIGHTNESS, "led_brightness", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 255, 32, true},
    {CC_P_BEND_CENTS_Q8, "bend_cents_q8", CC_PARAM_OWNER_FPGA_A, CC_PARAM_INT32, false, true, -51200, 51200, 0, false},
    {CC_P_VIBRATO_DEPTH_CENTS_Q8, "vibrato_depth_cents_q8", CC_PARAM_OWNER_FPGA_A, CC_PARAM_INT32, false, true, 0, 12800, 0, false},
    {CC_P_VIBRATO_RATE_MILLIHZ, "vibrato_rate_millihz", CC_PARAM_OWNER_FPGA_A, CC_PARAM_INT32, false, true, 0, 10000, 5000, true},
    {CC_P_FX_MODE, "fx_mode", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 3, 0, false},
    {CC_P_WET_Q15, "wet_q15", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 32768, 0, false},
    {CC_P_FEEDBACK_Q15, "feedback_q15", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 31129, 0, false},
    {CC_P_DELAY_SAMPLES, "delay_samples", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 1, (int32_t)CC_MAX_DELAY_SAMPLES, 0, false},
    {CC_P_CHORUS_DEPTH_Q8, "chorus_depth_q8", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 8192, 0, false},
    {CC_P_CHORUS_RATE_MILLIHZ, "chorus_rate_millihz", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 5000, 0, false},
    {CC_P_REVERB_PRESET, "reverb_preset", CC_PARAM_OWNER_FPGA_B, CC_PARAM_INT32, false, true, 0, 3, 0, false},
    {CC_P_SCENE_ID, "scene_id", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 0, 4, 255, true},
    {CC_P_CONFIGURATION_REVISION, "configuration_revision", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, false, 0, 65535, 0, true},
    {CC_P_SCENE_STATUS, "scene_status", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, false, 0, 131071, 255, true},
    {CC_P_KEY_HOLD, "key_hold", CC_PARAM_OWNER_FPGA, CC_PARAM_INT32, false, true, 0, 1, 0, true},
};

const cc_param_row_t *cc_param_table(size_t *count)
{
    if (count) {
        *count = sizeof(s_table) / sizeof(s_table[0]);
    }
    return s_table;
}

const cc_param_row_t *cc_param_find(uint8_t id)
{
    for (size_t i = 0; i < sizeof(s_table) / sizeof(s_table[0]); i++) {
        if (s_table[i].id == id) {
            return &s_table[i];
        }
    }
    return NULL;
}

const char *cc_param_owner_name(cc_param_owner_t owner)
{
    switch (owner) {
    case CC_PARAM_OWNER_ESP: return "esp";
    case CC_PARAM_OWNER_FPGA: return "fpga";
    case CC_PARAM_OWNER_FPGA_A: return "fpga-a";
    case CC_PARAM_OWNER_FPGA_B: return "fpga-b";
    default: return "unknown";
    }
}

bool cc_param_local_get(uint8_t id, int32_t *value)
{
    switch (id) {
    case CC_P_RECORD_RATE_HZ:
        if (value) {
            *value = CC_REC_RATE_HZ;
        }
        return true;
    case CC_P_RECORD_BITS:
        if (value) {
            *value = CC_REC_BITS;
        }
        return true;
    case CC_P_RECORD_CHANNELS:
        if (value) {
            *value = CC_REC_CHANNELS;
        }
        return true;
    default:
        return false;
    }
}

cc_param_get_t cc_param_query(uint8_t id, int32_t *value)
{
    if (cc_param_local_get(id, value)) {
        return CC_PARAM_GET_LOCAL;
    }
    /* Declared but not wired - this includes 07/08 (strings handled by the ESP
     * local provisioning interface, never a uint32 PARAM_GET) and every
     * FPGA-owned id while the RTL side has no parameter service. U1 §5: the
     * answer is PENDING, and PENDING is not success. */
    (void)cc_param_find(id);
    return CC_PARAM_GET_PENDING;
}

cc_param_act_t cc_param_apply(uint8_t id, int32_t value)
{
    const cc_param_row_t *row = cc_param_find(id);
    if (!row) {
        /* Unlisted ids stay reserved/UNSUPPORTED (U1 §5). */
        return CC_PARAM_ACT_UNSUPPORTED;
    }
    if (row->kind == CC_PARAM_STRING) {
        /* 07/08 must go through the ESP local provisioning interface; a uint32
         * PARAM_SET is the wrong channel and is refused rather than stored. */
        return CC_PARAM_ACT_UNSUPPORTED;
    }
    if (cc_param_local_get(id, NULL)) {
        return row->writable ? CC_PARAM_ACT_OK : CC_PARAM_ACT_READ_ONLY;
    }
    if (value < row->min || value > row->max) {
        return CC_PARAM_ACT_RANGE;
    }
    if (row->implemented) {
        return row->writable ? CC_PARAM_ACT_OK : CC_PARAM_ACT_READ_ONLY;
    }
    /* FPGA-owned and not wired: PENDING. Never OK, and never a silent drop -
     * the caller still answers the App with status 5. */
    return CC_PARAM_ACT_PENDING;
}
