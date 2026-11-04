/*
 * C-COMM/1 parameter table (ESP32-C3 side, U1 §5).
 *
 * The table below is the *published contract*, not a claim of implementation.
 * "Implemented" means the ESP32 itself answers the request from its own state;
 * FPGA-owned rows remain implemented=false here because the ESP cannot apply
 * them locally. cc_link routes those requests to the FPGA; only its response
 * establishes support and success. This local helper never invents success.
 */
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Who owns the value. */
typedef enum {
    CC_PARAM_OWNER_ESP = 0, /* ESP32 state or local provisioning interface */
    CC_PARAM_OWNER_FPGA,    /* FPGA instrument, reached over the UART link */
    CC_PARAM_OWNER_FPGA_A,  /* FPGA -> module A */
    CC_PARAM_OWNER_FPGA_B   /* FPGA -> module B */
} cc_param_owner_t;

typedef enum {
    CC_PARAM_INT32 = 0,
    CC_PARAM_STRING = 1 /* not a uint32 PARAM_SET; ESP local provisioning only */
} cc_param_kind_t;

typedef struct {
    uint8_t id;
    const char *name;
    cc_param_owner_t owner;
    cc_param_kind_t kind;
    bool implemented; /* the ESP can answer this right now */
    bool writable;    /* read-only parameters reject PARAM_SET */
    int32_t min;
    int32_t max;
    int32_t def;
    /* False when U1 §5 publishes a range for the id but no default value, or
     * when the value is a string. Reporting a made-up default would be a
     * truthfulness bug of the same kind as reporting a pending id as OK. */
    bool has_default;
} cc_param_row_t;

/* Full published table, id order. */
const cc_param_row_t *cc_param_table(size_t *count);
const cc_param_row_t *cc_param_find(uint8_t id);

/* Current value of a locally implemented parameter (e.g. 09/0A/0B).
 * Returns false when the ESP does not own or cannot answer it yet. */
bool cc_param_local_get(uint8_t id, int32_t *value);

/* Result of applying an App PARAM_SET that the ESP answers itself. */
typedef enum {
    CC_PARAM_ACT_OK = 0,          /* applied by the ESP */
    CC_PARAM_ACT_PENDING = 1,     /* owner not wired: status 5, never OK */
    CC_PARAM_ACT_UNSUPPORTED = 2, /* unknown id, or a string id sent as uint32 */
    CC_PARAM_ACT_READ_ONLY = 3,   /* implemented but read-only */
    CC_PARAM_ACT_RANGE = 4,       /* outside the published range */
    CC_PARAM_ACT_FORWARD = 5      /* FPGA-owned and pending: proxy it instead */
} cc_param_act_t;

/* Decide what the ESP may do with PARAM_SET(id, value) *without* pretending.
 * CC_PARAM_ACT_FORWARD means the caller should allocate a UART SEQ and proxy. */
cc_param_act_t cc_param_apply(uint8_t id, int32_t value);

/* Verdict for a PARAM_GET. */
typedef enum {
    CC_PARAM_GET_LOCAL = 0,   /* answer from ESP state, value valid */
    CC_PARAM_GET_PENDING = 1, /* declared but not wired, value meaningless */
    CC_PARAM_GET_FORWARD = 2  /* FPGA-owned: proxy the query */
} cc_param_get_t;

cc_param_get_t cc_param_query(uint8_t id, int32_t *value);

/* "owner" string for /api/param. */
const char *cc_param_owner_name(cc_param_owner_t owner);
