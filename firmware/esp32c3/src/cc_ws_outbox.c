#include "cc_ws_outbox.h"
#include <string.h>
static cc_ws_message_t s_messages[CC_WS_POOL_CAPACITY];
static uint32_t s_used;
size_t cc_ws_outbox_storage_bytes(void){return sizeof(s_messages)+sizeof(s_used);}
void cc_ws_outbox_reset(cc_ws_outbox_t *box)
{
    while(box->count){
        s_used &= ~(UINT32_C(1)<<box->slots[box->head]);
        box->head=(box->head+1)%CC_WS_DEPTH;box->count--;
    }
    box->head=0;box->failed=false;
}
bool cc_ws_outbox_put(cc_ws_outbox_t *box,uint8_t type,const void *data,size_t len)
{
    if(box->failed)return false;
    if(!data || !len || len>CC_MAX_FRAME || box->count==CC_WS_DEPTH){box->failed=true;return false;}
    unsigned slot;
    for(slot=0;slot<CC_WS_POOL_CAPACITY;slot++)if(!(s_used&(UINT32_C(1)<<slot)))break;
    if(slot==CC_WS_POOL_CAPACITY){box->failed=true;return false;}
    s_used |= UINT32_C(1)<<slot;
    box->slots[(box->head+box->count)%CC_WS_DEPTH]=(uint8_t)slot;
    cc_ws_message_t *m=&s_messages[slot];
    m->type=type;m->len=(uint16_t)len;memcpy(m->data,data,len);box->count++;return true;
}
size_t cc_ws_outbox_next_size(const cc_ws_outbox_t *box)
{
    if(box->failed || !box->count)return 0;
    return s_messages[box->slots[box->head]].len;
}
bool cc_ws_outbox_take(cc_ws_outbox_t *box,cc_ws_message_t *message)
{
    if(box->failed || !box->count)return false;
    unsigned slot=box->slots[box->head];
    *message=s_messages[slot];s_used &= ~(UINT32_C(1)<<slot);
    box->head=(box->head+1)%CC_WS_DEPTH;box->count--;return true;
}
