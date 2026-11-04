#pragma once
#include "cc_proto.h"

/* FULL02 binary ATT framing. Pure C, also compiled by the host regression. */
typedef struct {
    uint8_t bytes[CC_MAX_FRAME];
    uint16_t used,mtu;
    uint8_t next,total;
    uint32_t last_ms;
} cc_ble_rx_t;
bool cc_wire_valid(const uint8_t *data,size_t length);
void cc_ble_rx_reset(cc_ble_rx_t *rx);
/* -1 malformed/expired, 0 incomplete, 1 complete (bytes/used valid until next call). */
int cc_ble_rx_accept(cc_ble_rx_t *rx,const uint8_t *part,size_t length,uint16_t mtu,uint32_t now_ms);
size_t cc_ble_fragment(const uint8_t *frame,size_t length,uint16_t mtu,uint8_t index,uint8_t *out);
