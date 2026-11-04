#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "cc_proto.h"
#define CC_WS_SLOTS 4
#define CC_WS_POOL_CAPACITY 32
/* One foreground phone can borrow idle slots without growing the old 4x8
 * message budget. A single client leaves six shared slots for other clients;
 * these are not a guaranteed reservation for any particular client. */
#define CC_WS_DEPTH (CC_WS_POOL_CAPACITY - 2*(CC_WS_SLOTS-1))
typedef struct { uint16_t len; uint8_t type; uint8_t data[CC_MAX_FRAME]; } cc_ws_message_t;
typedef struct {
    uint8_t slots[CC_WS_DEPTH];
    uint8_t head,count;
    bool failed;
} cc_ws_outbox_t;
/* Caller serializes access. Fixed storage; overflow fails the session rather
 * than silently losing audio/control frames or allocating unbounded memory. */
void cc_ws_outbox_reset(cc_ws_outbox_t *box);
bool cc_ws_outbox_put(cc_ws_outbox_t *box,uint8_t type,const void *data,size_t len);
bool cc_ws_outbox_take(cc_ws_outbox_t *box,cc_ws_message_t *message);
/* Caller holds the same lock as put/take. Zero denotes no readable message. */
size_t cc_ws_outbox_next_size(const cc_ws_outbox_t *box);
size_t cc_ws_outbox_storage_bytes(void);
