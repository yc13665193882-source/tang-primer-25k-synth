#include <stdio.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdatomic.h>
#include <string.h>
#include <stdlib.h>
typedef int esp_event_base_t;
typedef int esp_err_t;
typedef int wifi_mode_t;
enum { WIFI_MODE_AP=2, WIFI_MODE_APSTA=3 };
static wifi_mode_t mode=WIFI_MODE_APSTA;
static int esp_wifi_get_mode(wifi_mode_t *result){*result=mode;return 0;}
static int esp_wifi_set_mode(wifi_mode_t value){mode=value;return 0;}
enum { WIFI_EVENT=1,IP_EVENT=2,WIFI_EVENT_STA_START=10,WIFI_EVENT_STA_DISCONNECTED=11,
       IP_EVENT_STA_GOT_IP=12,WIFI_EVENT_AP_STACONNECTED=13,WIFI_EVENT_AP_STADISCONNECTED=14,ESP_OK=0 };
typedef struct { unsigned reason,aid; } wifi_event_sta_disconnected_t;
typedef struct { unsigned aid; } wifi_event_ap_staconnected_t;
typedef struct { unsigned reason,aid; } wifi_event_ap_stadisconnected_t;
typedef struct { struct { unsigned ip; } ip_info; } ip_event_got_ip_t;
typedef struct { int rssi; } wifi_ap_record_t;
static struct { bool sta_connected;char sta_ip[16];int rssi; } s_status;
static char s_sta_ssid[33]="saved-network",s_wifi_error[32];
static int s_sta_retry=1,connects,disconnects,failures,checks;
static atomic_uint s_ap_aids;
static bool timer;
#define ESP_LOGW(...) ((void)0)
#define ESP_LOGI(...) ((void)0)
#define IPSTR "%u"
#define IP2STR(ip) 1u
static int esp_wifi_connect(void){connects++;return 0;}
static int esp_wifi_disconnect(void){disconnects++;return 0;}
static int esp_timer_stop(int id){timer=false;return 0;}
static int esp_timer_start_once(int id,unsigned delay){timer=true;return 0;}
static int esp_wifi_sta_get_ap_info(wifi_ap_record_t *ap){ap->rssi=-50;return 0;}
#include "production_wifi_retry.h"
static void check(bool ok,const char *why){checks++;if(!ok){printf("FAIL: %s\n",why);failures++;}}
int main(void){
    wifi_event_ap_staconnected_t join={.aid=1},join2={.aid=2};
    wifi_event_ap_stadisconnected_t leave={.aid=1,.reason=3},leave2={.aid=2,.reason=3};
    wifi_event_sta_disconnected_t lost={.reason=201};
    ip_event_got_ip_t ip={0};
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_STA_START,NULL);
    check(connects==1,"saved router is attempted while hotspot is unused");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_AP_STACONNECTED,&join);
    check(disconnects==1,"hotspot arrival cancels a competing STA connection attempt");
    check(mode==WIFI_MODE_APSTA,"hotspot priority keeps the established network interfaces");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_STA_DISCONNECTED,&lost);
    check(!timer,"missing router must not schedule retries during hotspot use");
    wifi_retry(NULL);
    check(connects==1,"already queued timer callback cannot scan during hotspot use");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_AP_STACONNECTED,&join2);
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_AP_STADISCONNECTED,&leave);
    check(!timer,"one departing hotspot client cannot restart STA for another client");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_AP_STADISCONNECTED,&leave2);
    check(mode==WIFI_MODE_APSTA,"last hotspot departure restores station capability");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_STA_DISCONNECTED,&lost);
    check(timer,"an unused hotspot resumes saved-router retry");
    wifi_retry(NULL);check(connects==2,"router retry actually resumes");
    wifi_event_handler(NULL,IP_EVENT,IP_EVENT_STA_GOT_IP,&ip);
    int before=disconnects;
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_AP_STACONNECTED,&join);
    check(disconnects==before,"a working STA/LAN connection stays connected");
    check(mode==WIFI_MODE_APSTA,"a working LAN keeps both Wi-Fi interfaces");
    wifi_retry(NULL);check(connects==2,"connected STA is not restarted");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_STA_DISCONNECTED,&lost);
    check(!timer,"loss of LAN while using hotspot defers retry");
    check(strcmp(s_sta_ssid,"saved-network")==0,"saved network identity is retained");
    wifi_event_handler(NULL,WIFI_EVENT,WIFI_EVENT_AP_STADISCONNECTED,&leave);
    s_sta_ssid[0]=0;int previous=connects;wifi_retry(NULL);
    check(connects==previous,"no configured network means no retry");
    printf("WIFI_RETRY_RESULT: %s checks=%d failures=%d\n",failures?"FAIL":"PASS",checks,failures);
    return failures?1:0;
}
