#include "cc_ble_frames.h"
#include <string.h>

bool cc_wire_valid(const uint8_t *p,size_t n)
{
    return p && n>=10 && n<=CC_MAX_FRAME && p[0]==CC_SOF0 && p[1]==CC_SOF1 && p[2]==CC_VER &&
        cc_rd_u16(p+6)<=CC_MAX_PAYLOAD && (size_t)cc_rd_u16(p+6)+10==n && cc_crc16(p+2,n-4)==cc_rd_u16(p+n-2);
}
void cc_ble_rx_reset(cc_ble_rx_t *rx) { memset(rx,0,sizeof(*rx)); }
int cc_ble_rx_accept(cc_ble_rx_t *r,const uint8_t *p,size_t n,uint16_t mtu,uint32_t now)
{
    if(r->total && (uint32_t)(now-r->last_ms)>=1000)cc_ble_rx_reset(r);
    if(!p || mtu<23 || mtu>517 || n<4 || n>(size_t)mtu-3 || p[0]!=0xb7)goto bad;
    unsigned cap=mtu-6,index=p[1],total=p[2];
    if(!total || total>(CC_MAX_FRAME+cap-1)/cap || index>=total)goto bad;
    if(index==0){cc_ble_rx_reset(r);r->total=(uint8_t)total;r->mtu=mtu;}
    if(total!=r->total || index!=r->next || mtu!=r->mtu ||
       (index+1<total && n!=cap+3) || r->used+n-3>CC_MAX_FRAME)goto bad;
    memcpy(r->bytes+r->used,p+3,n-3);r->used+=(uint16_t)(n-3);r->next++;r->last_ms=now;
    if(r->next!=r->total)return 0;
    if(!cc_wire_valid(r->bytes,r->used))goto bad;
    r->total=0;r->next=0;return 1;
bad:
    cc_ble_rx_reset(r);return -1;
}
size_t cc_ble_fragment(const uint8_t *frame,size_t length,uint16_t mtu,uint8_t index,uint8_t *out)
{
    if(!out || mtu<23 || mtu>517 || !cc_wire_valid(frame,length))return 0;
    size_t cap=mtu-6,total=(length+cap-1)/cap,offset=index*cap;
    if(index>=total)return 0;
    size_t n=length-offset;if(n>cap)n=cap;
    out[0]=0xb7;out[1]=index;out[2]=(uint8_t)total;memcpy(out+3,frame+offset,n);return n+3;
}
