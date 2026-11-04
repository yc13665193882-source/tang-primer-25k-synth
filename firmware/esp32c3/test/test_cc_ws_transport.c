#include "cc_ws_outbox.h"
#include <stdatomic.h>
static atomic_bool s_ws_consumers;
static void cc_net_recording_update(void){}
#include <errno.h>
#include <stdio.h>
#include <string.h>
#define ESP_OK 0
#define ESP_FAIL -1
#define ESP_LOGD(...) ((void)0)
#define ESP_LOGI(...) ((void)0)
#define ESP_LOGW(...) ((void)0)
#define HTTPD_WS_TYPE_BINARY 2
#define HTTPD_WS_CLIENT_WEBSOCKET 1
#define HTTPD_SOCK_ERR_FAIL -2
#define HTTPD_SOCK_ERR_TIMEOUT -3
#define MSG_DONTWAIT 0
#define IPPROTO_TCP 6
#define TCP_NODELAY 1
#define CC_BLE_APP_ID 246
#define CC_MAX_WS_CLIENTS 4
#define portMAX_DELAY 0
typedef int httpd_handle_t;
typedef int cc_app_id_t;
typedef int fd_set;
struct timeval{int tv_sec,tv_usec;};
#define FD_ZERO(p) (*(p)=0)
#define FD_SET(fd,p) (*(p)=fd)
typedef struct{unsigned generation;}cc_app_session_t;
static int s_server=1,s_ws_mutex,work_calls,closed,slow_fd=10,jitter_fd=-1;
static int64_t jitter_until;
static unsigned no_delay_calls,partial_budget;
static int max_chunk=3,option_fail_fd=-1;
static bool inject_audio;static int64_t next_audio;
void cc_net_broadcast(const uint8_t*,size_t);
static unsigned consumer_notifications;static bool have_consumers;
static void cc_link_recording_consumers(bool have){consumer_notifications++;have_consumers=have;}
static int64_t clock_us;
static unsigned net_bytes[32];
static unsigned send_calls[32];
static uint8_t net_wire[32][65536];
static int s_ws_fds[4]={-1,-1,-1,-1};
static bool s_ws_session_ready[4],s_ws_hello_pending[4];
static cc_app_session_t s_ws_sessions[4];
static struct{unsigned ws_msgs_out,ws_tx_bytes,ws_clients;}s_status;
static cc_ws_outbox_t s_ws_outbox[4];static bool s_ws_work_queued;static unsigned s_ws_overflows,s_ws_send_failures;
static int ws_send_bounded(httpd_handle_t,int,const char*,size_t,int);
static void ws_drain(void*);
static void xSemaphoreTake(int a,int b){(void)a;(void)b;}
static void xSemaphoreGive(int a){(void)a;}
static void cc_link_app_session_open(cc_app_session_t*s){s->generation++;}
static void ble_queue_response(const uint8_t*d,size_t n){(void)d;(void)n;}
static int64_t esp_timer_get_time(void){return clock_us;}
static int setsockopt(int fd,int level,int opt,const int*value,size_t len){
 if(fd==option_fail_fd || level!=IPPROTO_TCP || opt!=TCP_NODELAY || len!=sizeof(int) || *value!=0)return -1;
 no_delay_calls++;return 0;
}
static int send(int fd,const char*b,size_t n,int f){
 (void)f;send_calls[fd]++;
 bool paused=fd==jitter_fd && clock_us<jitter_until;
 if(fd==slow_fd || (paused && !partial_budget)){errno=EAGAIN;return -1;}
 int count=n>(size_t)max_chunk ? max_chunk : (int)n;
 if(paused && (unsigned)count>partial_budget)count=(int)partial_budget;
 if(paused)partial_budget-=(unsigned)count;
 if(net_bytes[fd]+count>sizeof(net_wire[fd])){errno=EIO;return -1;}
 memcpy(net_wire[fd]+net_bytes[fd],b,count);net_bytes[fd]+=count;return count;
}
static int select(int n,void*a,fd_set*b,void*c,struct timeval*t){
 (void)n;(void)a;(void)b;(void)c;clock_us+=t->tv_usec;
 while(inject_audio && clock_us>=next_audio){uint8_t audio[CC_MAX_FRAME]={0};audio[3]=CC_T_AUDIO_DATA;cc_net_broadcast(audio,sizeof(audio));next_audio+=15625;}
 return 0;
}
static int httpd_queue_work(int s,void(*f)(void*),void*p){(void)s;(void)f;(void)p;work_calls++;return 0;}
static int httpd_ws_get_fd_info(int s,int f){(void)s;(void)f;return 1;}
static int httpd_sess_trigger_close(int s,int f){(void)s;(void)f;closed++;return 0;}
#include "production_producers.h"
#include "production_transport.h"
#define CHECK(x) do{if(!(x)){printf("FAIL %s line %d\n",#x,__LINE__);return 1;}}while(0)
int main(void){
 uint8_t data[CC_MAX_FRAME]={0};data[3]=CC_T_AUDIO_DATA;
 for(int i=0;i<4;i++)CHECK(ws_add_client(10+i)==i);
 cc_net_broadcast(data,sizeof(data));CHECK(work_calls==1);
 ws_drain(NULL);
 CHECK(clock_us>0 && clock_us<=400000 && closed==1 && s_status.ws_clients==3);
 CHECK(s_ws_send_failures==1 && s_status.ws_msgs_out==3 && s_status.ws_tx_bytes==3*CC_MAX_FRAME);
 for(int i=11;i<=13;i++)CHECK(net_bytes[i]==CC_MAX_FRAME+4);
 CHECK(!s_ws_work_queued);
 // Reuse the same fd; no queued audio from its previous session survives.
 slow_fd=-1;CHECK(ws_add_client(10)==0);
 CHECK(s_ws_sessions[0].generation==3 && s_ws_outbox[0].count==0);
 cc_net_send_to_app(10,data,16);ws_drain(NULL);
 CHECK(net_bytes[10]==18 && s_status.ws_clients==4);
 // No-drain background case: bounded storage closes that one session.
 for(int i=0;i<10000;i++)ws_queue_locked(0,2,data,sizeof(data));
 CHECK(s_ws_outbox[0].count==CC_WS_DEPTH && s_ws_overflows==1);
 ws_drain(NULL);CHECK(s_status.ws_clients==3 && closed==2);
 // A normal 35ms Wi-Fi pause must not terminate an otherwise healthy recorder.
 CHECK(ws_add_client(10)==0);jitter_fd=10;jitter_until=clock_us+35000;
 unsigned before_failures=s_ws_send_failures;
 cc_net_send_to_app(10,data,16);ws_drain(NULL);
 CHECK(s_status.ws_clients==4 && s_ws_send_failures==before_failures);
 CHECK(net_bytes[10]==36);
 for(int fd=10;fd<=13;fd++)ws_drop_client(fd);
 CHECK(consumer_notifications>0 && !have_consumers);
 // Real UART producer continues at 64 packets/s while Wi-Fi is delayed 70ms.
 CHECK(ws_add_client(10)==0);jitter_until=clock_us+70000;
 next_audio=clock_us+15625;inject_audio=true;
 cc_net_send_to_app(10,data,16);ws_drain(NULL);inject_audio=false;
 CHECK(s_status.ws_clients==1 && !s_ws_outbox[0].failed && !s_ws_outbox[0].count);
 CHECK(s_ws_send_failures==before_failures);
 // Reproduce the real phone: TCP becomes temporarily unwritable while UART
 // continues at 64 audio frames/s. 100ms was proven too short on hardware.
 jitter_until=clock_us+250000;next_audio=clock_us+15625;inject_audio=true;
 unsigned before_bytes=net_bytes[10];
 cc_net_send_to_app(10,data,16);ws_drain(NULL);inject_audio=false;
 CHECK(s_status.ws_clients==1 && s_ws_send_failures==before_failures);
 CHECK(!s_ws_outbox[0].failed && !s_ws_outbox[0].count);
 CHECK(net_bytes[10]-before_bytes==18+16*(CC_MAX_FRAME+4));
 CHECK(no_delay_calls>=4);
 // Match the actual partial-write signature: header+14 payload bytes accepted,
 // then 330ms EAGAIN; new UART packets must remain ordered and complete.
 jitter_until=clock_us+330000;next_audio=clock_us+15625;inject_audio=true;partial_budget=18;
 before_bytes=net_bytes[10];cc_net_send_to_app(10,data,sizeof(data));ws_drain(NULL);inject_audio=false;
 CHECK(s_status.ws_clients==1 && s_ws_send_failures==before_failures);
 CHECK(net_bytes[10]-before_bytes==22*(CC_MAX_FRAME+4));
 for(unsigned i=0;i<22;i++){
   const uint8_t*w=net_wire[10]+before_bytes+i*(CC_MAX_FRAME+4);
   CHECK(w[0]==0x82 && w[1]==126 && w[2]==2 && w[3]==10);
   CHECK(!memcmp(w+4,data,sizeof(data)));
 }
 // Both RFC6455 length forms, byte-exact payloads, and ONE unblocked send call.
 max_chunk=1024;
 const unsigned lengths[]={1,16,125,126,250,CC_MAX_FRAME};
 for(unsigned type=1;type<=2;type++)for(unsigned k=0;k<sizeof(lengths)/sizeof(lengths[0]);k++){
   cc_ws_message_t message={.type=(uint8_t)type,.len=(uint16_t)lengths[k]};
   for(unsigned j=0;j<message.len;j++)message.data[j]=(uint8_t)(j+message.len);
   unsigned hlen=message.len<=125 ? 2 : 4,at=net_bytes[10],calls=send_calls[10];
   CHECK(ws_send_message(1,10,&message)==(int)(hlen+message.len));
   CHECK(send_calls[10]==calls+1);
   const uint8_t*w=net_wire[10]+at;
   CHECK(w[0]==(0x80|type) && !(w[1]&0x80));
   CHECK((hlen==2 && w[1]==message.len) || (hlen==4 && w[1]==126 && ((unsigned)w[2]*256+w[3])==message.len));
   CHECK(!memcmp(w+hlen,message.data,message.len));
 }
 // A recovered backlog should use full-sized TCP writes rather than one
 // tiny write per audio frame. Preserve all RFC6455 boundaries and bytes.
 before_bytes=net_bytes[10];unsigned batch_calls=send_calls[10];
 max_chunk=4096;
 for(unsigned k=0;k<8;k++)cc_net_send_to_app(10,data,sizeof(data));
 ws_drain(NULL);
 CHECK(net_bytes[10]-before_bytes==8*(CC_MAX_FRAME+4));
 for(unsigned k=0;k<8;k++){
   const uint8_t*w=net_wire[10]+before_bytes+k*(CC_MAX_FRAME+4);
   CHECK(w[0]==0x82 && w[1]==126 && w[2]==2 && w[3]==10);
   CHECK(!memcmp(w+4,data,sizeof(data)));
 }
 CHECK(CC_WS_BACKLOG_BATCH ? send_calls[10]-batch_calls<=4 : send_calls[10]-batch_calls==8);
 // Mixed control text and binary frames cross the batching boundary in the
 // same order; neither length form may be merged into another WS message.
 const unsigned mixed_lengths[]={3,125,126,522,522,16,522};
 before_bytes=net_bytes[10];batch_calls=send_calls[10];
 for(unsigned k=0;k<7;k++){
   uint8_t payload[CC_MAX_FRAME];memset(payload,(int)(0x30+k),mixed_lengths[k]);
   ws_queue_locked(0,k%2 ? 1 : 2,payload,mixed_lengths[k]);
 }
 unsigned before_msgs=s_status.ws_msgs_out,before_payload=s_status.ws_tx_bytes;
 ws_drain(NULL);unsigned offset=before_bytes,total_payload=0;
 for(unsigned k=0;k<7;k++){
   unsigned len=mixed_lengths[k],hlen=len<=125 ? 2 : 4;
   const uint8_t*w=net_wire[10]+offset;
   CHECK(w[0]==(k%2 ? 0x81 : 0x82));
   CHECK((hlen==2 && w[1]==len) || (hlen==4 && w[1]==126 && (unsigned)w[2]*256+w[3]==len));
   for(unsigned j=0;j<len;j++)CHECK(w[hlen+j]==(uint8_t)(0x30+k));
   offset+=hlen+len;total_payload+=len;
 }
 CHECK(offset==net_bytes[10]);
 CHECK(CC_WS_BACKLOG_BATCH ? send_calls[10]-batch_calls<7 : send_calls[10]-batch_calls==7);
 CHECK(s_status.ws_msgs_out-before_msgs==7 && s_status.ws_tx_bytes-before_payload==total_payload);
 option_fail_fd=20;CHECK(ws_add_client(20)<0 && s_status.ws_clients==1);
 // A suspended phone still has a finite deadline. UART keeps producing
 // throughout the wait; closing must free the pool for reconnect.
 unsigned before_overflows=s_ws_overflows;
 jitter_until=clock_us+500000;next_audio=clock_us+15625;inject_audio=true;
 cc_net_send_to_app(10,data,sizeof(data));ws_drain(NULL);inject_audio=false;
 CHECK(s_status.ws_clients==0 && !have_consumers);
 CHECK(s_ws_send_failures==before_failures+1 && s_ws_overflows==before_overflows);
 jitter_until=clock_us;CHECK(ws_add_client(10)==0);
 before_bytes=net_bytes[10];cc_net_send_to_app(10,data,sizeof(data));ws_drain(NULL);
 CHECK(net_bytes[10]-before_bytes==CC_MAX_FRAME+4 && !s_ws_outbox[0].count);
 puts("WS_TRANSPORT_RESULT: PASS bounded 350ms wait, 35/70/250/330ms Wi-Fi stalls with live audio, byte-exact short writes, backlog batching, mixed RFC6455 frames and Nagle enabled");return 0;
}
