#include "cc_ws_outbox.h"
static void cc_net_recording_update(void){}
#include <stdio.h>
#include <string.h>
#define ESP_OK 0
#define ESP_FAIL -1
#define ESP_LOGD(...) ((void)0)
#define ESP_LOGW(...) ((void)0)
#define HTTPD_WS_TYPE_BINARY 2
#define HTTPD_WS_CLIENT_WEBSOCKET 1
#define CC_BLE_APP_ID 246
#define CC_MAX_WS_CLIENTS 4
#define portMAX_DELAY 0
typedef int cc_app_id_t;
typedef struct{int type;uint8_t *payload;size_t len;}httpd_ws_frame_t;
static int s_server=1,s_ws_mutex,socket_calls,work_calls;
static int s_ws_fds[4]={10,11,12,13};
static bool s_ws_session_ready[4]={true,true,true,true};
static struct{unsigned ws_msgs_out,ws_tx_bytes,ws_clients;}s_status={0,0,4};
static cc_ws_outbox_t s_ws_outbox[4];static bool s_ws_work_queued;static unsigned s_ws_overflows;
static void xSemaphoreTake(int a,int b){(void)a;(void)b;}
static void xSemaphoreGive(int a){(void)a;}
static void ble_queue_response(const uint8_t *d,size_t n){(void)d;(void)n;}
static void ws_drain(void *p){(void)p;}
static void ws_diag_overflow(int slot){(void)slot;}
static void ws_diag_work_failed(int slot,bool first){(void)slot;(void)first;}
static int httpd_queue_work(int s,void(*f)(void*),void*p){(void)s;(void)f;(void)p;work_calls++;return 0;}
static int httpd_ws_get_fd_info(int s,int f){(void)s;(void)f;return 1;}
static int httpd_ws_send_frame_async(int s,int f,httpd_ws_frame_t*m){(void)s;(void)f;(void)m;socket_calls++;return 0;}
#include "production_producers.h"
int main(void){
 uint8_t data[CC_MAX_FRAME]={0};data[3]=CC_T_AUDIO_DATA;
 cc_net_broadcast(data,sizeof(data));cc_net_send_to_app(10,data,16);
 if(socket_calls){printf("FAIL UART producer made %d potentially blocking socket writes\n",socket_calls);return 1;}
 if(work_calls!=1 || s_ws_outbox[0].count!=2 || s_ws_outbox[1].count!=1){printf("FAIL queue fanout/coalescing\n");return 1;}
 for(int i=0;i<10000;i++)cc_net_broadcast(data,sizeof(data));
 if(work_calls!=1 || !s_ws_outbox[0].failed || s_ws_overflows!=4){printf("FAIL unbounded work scheduling\n");return 1;}
 puts("WS_PRODUCER_RESULT: PASS actual producer bodies, zero socket writes, one queued worker");return 0;
}
