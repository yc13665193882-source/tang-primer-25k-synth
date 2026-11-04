/* Real receive handlers against the installed IDF's whole-frame receive contract.
 * In particular max_len < frame.len returns INVALID_SIZE without consuming any
 * payload; treating recv_frame as a streaming drain corrupts the next frame. */
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include "cc_proto.h"
#include "cc_ble_frames.h"
#define ESP_OK 0
#define ESP_FAIL -1
#define ESP_ERR_INVALID_SIZE -2
#define ESP_ERR_NO_MEM -3
#define HTTP_GET 0
#define HTTPD_WS_TYPE_BINARY 2
#define CC_WS_MAX_FRAME 522
#define ESP_LOGW(...) ((void)0)
typedef int esp_err_t;
typedef int cc_app_id_t;
typedef int cc_app_session_t;
typedef struct {int method,handle;} httpd_req_t;
typedef struct {int type;bool final;size_t len;uint8_t *payload;} httpd_ws_frame_t;
static unsigned payload_reads,forwarded,dropped,greetings,overrides;
static bool recording_ready=true,wire_rec_start;
static unsigned busy_replies;
static bool cc_net_recording_ready(void){return recording_ready;}
static void cc_net_send_to_app(int fd,const uint8_t *b,size_t n){
 (void)fd;if(cc_wire_valid(b,n) && b[3]==CC_T_NACK && b[10]==CC_ACK_BUSY)busy_replies++;
}
static size_t wire_length,left;
static bool final_fragment=true,registered=true,refuse_add,read_error;
static int wire_type=HTTPD_WS_TYPE_BINARY;
static cc_app_session_t session;
static struct{unsigned ws_msgs_in,ws_rx_bytes;}s_status;
static int httpd_req_to_sockfd(httpd_req_t *r){(void)r;return 7;}
static bool ws_has_client(int fd){(void)fd;return registered;}
static int ws_add_client(int fd){(void)fd;if(refuse_add)return -1;registered=true;return 0;}
static void ws_drop_client(int fd){(void)fd;registered=false;dropped++;}
static cc_app_session_t *ws_session_of_fd(int fd){(void)fd;return registered ? &session : NULL;}
static void ws_send_hello(int fd){(void)fd;greetings++;}
static int ws_send_bounded(int h,int fd,const char*b,size_t n,int flags){(void)h;(void)fd;(void)b;(void)flags;return (int)n;}
static int httpd_sess_set_send_override(int h,int fd,void *send_fn){(void)h;(void)fd;(void)send_fn;overrides++;return ESP_OK;}
static int httpd_ws_recv_frame(httpd_req_t*r,httpd_ws_frame_t*f,size_t max){
 (void)r;if(!max){f->len=wire_length;f->type=wire_type;f->final=final_fragment;return ESP_OK;}
 payload_reads++;
 if(f->len>max)return ESP_ERR_INVALID_SIZE;
 if(read_error)return ESP_FAIL;
 memset(f->payload,0,f->len);
 if(wire_rec_start){uint8_t start=1;cc_build(f->payload,CC_T_REC_CTRL,27,&start,1,true);}
 left=0;return ESP_OK;
}
static void cc_link_on_app_frame(cc_app_id_t id,cc_app_session_t*s,const uint8_t*b,size_t n){
 (void)id;(void)b;(void)n;if(s)forwarded++;
}
#include "production_ws_receive.h"
static unsigned checks,failed;
#define CHECK(x) do{checks++;if(!(x)){failed++;printf("FAIL line %d: %s\n",__LINE__,#x);}}while(0)
static void reset(size_t len){payload_reads=forwarded=dropped=greetings=overrides=0;wire_length=left=len;registered=true;refuse_add=read_error=false;final_fragment=true;wire_type=HTTPD_WS_TYPE_BINARY;}
int main(void){
 httpd_req_t request={.method=1,.handle=1};
 reset(CC_WS_MAX_FRAME+1);
 CHECK(ws_handler(&request)!=ESP_OK);
 CHECK(dropped==1 && !registered && forwarded==0);
 CHECK(payload_reads==0 && left==CC_WS_MAX_FRAME+1);
 reset(CC_WS_MAX_FRAME);CHECK(ws_handler(&request)==ESP_OK);CHECK(forwarded==1 && left==0);
 reset(10);read_error=true;CHECK(ws_handler(&request)!=ESP_OK);CHECK(dropped==1 && forwarded==0);
 reset(10);final_fragment=false;CHECK(ws_handler(&request)!=ESP_OK);CHECK(forwarded==0 && dropped==1);
 reset(10);wire_type=1;CHECK(ws_handler(&request)!=ESP_OK);CHECK(forwarded==0);
 reset(10);registered=false;CHECK(ws_handler(&request)==ESP_OK);CHECK(forwarded==1 && overrides==1);
 reset(10);registered=false;refuse_add=true;CHECK(ws_on_handshake_done(&request)!=ESP_OK);CHECK(greetings==0 && overrides==0);
 reset(11);recording_ready=false;wire_rec_start=true;CHECK(ws_handler(&request)==ESP_OK);CHECK(forwarded==0 && busy_replies==1);
 reset(11);recording_ready=true;CHECK(ws_handler(&request)==ESP_OK);CHECK(forwarded==1 && busy_replies==1);
 printf("WS_RECEIVE_RESULT: %s %u checks, %u failed\n",failed ? "FAIL" : "PASS",checks,failed);
 return failed ? 1 : 0;
}
