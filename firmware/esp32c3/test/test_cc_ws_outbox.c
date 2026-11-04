#include "cc_ws_outbox.h"
#include <stdio.h>
#include <string.h>
#define CHECK(x) do{checks++;if(!(x)){printf("FAIL %s line %d\n",#x,__LINE__);return 1;}}while(0)
int main(void){
 int checks=0;cc_ws_outbox_t clients[CC_WS_SLOTS]={0};cc_ws_message_t m;
 uint8_t data[CC_MAX_FRAME];memset(data,0x5a,sizeof(data));
 // A suspended phone fills only its own fixed queue. Other clients keep
 // receiving ordered, byte-exact frames for a long simulated recording.
 for(int t=0;t<10000;t++){
   data[0]=(uint8_t)t;data[1]=(uint8_t)(t>>8);
   cc_ws_outbox_put(&clients[0],2,data,sizeof(data));
   for(int c=1;c<CC_WS_SLOTS;c++){
      CHECK(cc_ws_outbox_put(&clients[c],2,data,sizeof(data)));
      CHECK(cc_ws_outbox_take(&clients[c],&m));
      CHECK(m.type==2 && m.len==sizeof(data) && !memcmp(m.data,data,sizeof(data)));
   }
 }
 CHECK(clients[0].failed && clients[0].count==CC_WS_DEPTH);
 CHECK(!cc_ws_outbox_take(&clients[0],&m));
 cc_ws_outbox_reset(&clients[0]);CHECK(!cc_ws_outbox_take(&clients[0],&m));
 CHECK(cc_ws_outbox_put(&clients[0],1,"new",3));
 CHECK(cc_ws_outbox_next_size(&clients[0])==3 && clients[0].count==1);
 CHECK(cc_ws_outbox_take(&clients[0],&m) && m.type==1 && m.len==3 && !memcmp(m.data,"new",3));
 CHECK(cc_ws_outbox_next_size(&clients[0])==0);
 CHECK(!cc_ws_outbox_put(&clients[0],2,data,CC_MAX_FRAME+1));
 cc_ws_outbox_reset(&clients[0]);
 // Exactly 32 shared message slots; reset must release only its own messages.
 for(int i=0;i<CC_WS_DEPTH;i++)CHECK(cc_ws_outbox_put(&clients[0],2,data,sizeof(data)));
 for(int i=0;i<CC_WS_POOL_CAPACITY-CC_WS_DEPTH;i++){
   data[0]=(uint8_t)i;CHECK(cc_ws_outbox_put(&clients[1],2,data,sizeof(data)));
 }
 CHECK(!cc_ws_outbox_put(&clients[2],2,data,sizeof(data)) && clients[2].failed);
 cc_ws_outbox_reset(&clients[0]);cc_ws_outbox_reset(&clients[2]);
 for(int i=0;i<10;i++)CHECK(cc_ws_outbox_put(&clients[2],1,"new",3));
 for(int i=0;i<CC_WS_POOL_CAPACITY-CC_WS_DEPTH;i++){
   CHECK(cc_ws_outbox_take(&clients[1],&m) && m.data[0]==(uint8_t)i);
 }
 cc_ws_outbox_reset(&clients[2]);
 CHECK(sizeof(clients)+cc_ws_outbox_storage_bytes()<=17000);
 printf("WS_OUTBOX_RESULT: PASS checks=%d fixed_storage=%zu shared_pool=%d borrowable_per_client=%d\n",checks,sizeof(clients)+cc_ws_outbox_storage_bytes(),CC_WS_POOL_CAPACITY,CC_WS_DEPTH);return 0;
}
