/* Production policy + GAP callbacks; radio calls are asynchronous test doubles.
 * This checks pause/recovery, not wireless throughput or malloc behavior. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <stdatomic.h>

#define BLE_HS_CONN_HANDLE_NONE 65535
#define BLE_HS_EALREADY 2
#define BLE_HS_ENOTCONN 3
#define BLE_ERR_REM_USER_CONN_TERM 19
#define BLE_HS_ADV_F_DISC_GEN 2
#define BLE_HS_ADV_F_BREDR_UNSUP 4
#define BLE_GAP_CONN_MODE_UND 1
#define BLE_GAP_DISC_MODE_GEN 1
#define BLE_HS_FOREVER -1
#define BLE_GAP_EVENT_CONNECT 1
#define BLE_GAP_EVENT_DISCONNECT 2
#define BLE_GAP_EVENT_SUBSCRIBE 3
#define BLE_GAP_EVENT_NOTIFY_TX 4
#define BLE_GAP_EVENT_ADV_COMPLETE 5
#define ESP_LOGI(...) ((void)0)
#define ESP_LOGW(...) ((void)0)
#define ESP_LOGE(...) ((void)0)

struct ble_hs_adv_fields {int flags;uint8_t *name;uint8_t name_len;int name_is_complete;};
struct ble_gap_adv_params {int conn_mode,disc_mode;};
struct ble_gap_event {
    int type;
    struct{int status;uint16_t conn_handle;}connect;
    struct{int reason;}disconnect;
    struct{uint16_t conn_handle,attr_handle;bool cur_notify;}subscribe;
    struct{uint16_t conn_handle,attr_handle;int status;}notify_tx;
};
static atomic_bool s_ble_recording_requested,s_ws_consumers,s_ble_subscribed,s_ble_tx_failed;
static atomic_bool s_ble_live=true,s_ble_running=true;
static atomic_uint s_ap_aids;
static bool s_ble_lifecycle_failed,gate_held;
static uint32_t s_ble_idle_since,clock_ms;
static unsigned host_stops,host_releases,event_releases,host_starts,bad_shutdown_order;
static int s_ble_gate,s_ble_tx_event,host_stop_error;
#define portMAX_DELAY 0
#define MALLOC_CAP_8BIT 0
static void xSemaphoreTake(int a,int b){(void)a;(void)b;gate_held=true;}
static void xSemaphoreGive(int a){(void)a;gate_held=false;}
static unsigned heap_caps_get_free_size(int caps){(void)caps;return 100000;}
static int64_t esp_timer_get_time(void){return (int64_t)clock_ms*1000;}
static int nimble_port_stop(void){host_stops++;if(gate_held||atomic_load(&s_ble_live))bad_shutdown_order++;return host_stop_error;}
static void ble_npl_event_deinit(int *event){(void)event;event_releases++;}
static int nimble_port_deinit(void){host_releases++;return 0;}
static void ble_start(void){host_starts++;atomic_store(&s_ble_running,true);atomic_store(&s_ble_live,true);}
static bool s_ble_synced,s_ble_radio_quiet,s_ble_sending,s_ble_wait_notify;
static uint16_t s_ble_conn=BLE_HS_CONN_HANDLE_NONE,s_ble_frame_handle=7;
static uint8_t ble_addr_type;
static int s_ble_rx,s_ble_out;
static struct{bool ble_active;unsigned ble_conns;}s_status;
static bool recording,link_up=true,advertising=true;
static unsigned work,stop_calls,start_calls,terminate_calls,epoch_calls;
static int stop_error;
static bool cc_rec_active(void){return recording;}
static bool cc_link_up(void){return link_up;}
static void ble_schedule_tx(void){work++;}
static void ble_new_epoch(void){epoch_calls++;atomic_store(&s_ble_subscribed,false);}
static void cc_ble_rx_reset(int *rx){(void)rx;}
static void xQueueReset(int q){(void)q;}
static int ble_hs_util_ensure_addr(int v){(void)v;return 0;}
static void ble_hs_id_infer_auto(int v,uint8_t*t){(void)v;*t=0;}
static const char *ble_svc_gap_device_name(void){return "FPGA-Instr";}
static int ble_gap_adv_set_fields(struct ble_hs_adv_fields*f){(void)f;return 0;}
static int ble_gap_adv_active(void){return advertising;}
static int ble_gap_adv_stop(void){stop_calls++;if(stop_error)return stop_error;advertising=false;return 0;}
static int ble_gap_adv_start(uint8_t t,void*a,int d,struct ble_gap_adv_params*p,
                             int(*callback)(struct ble_gap_event*,void*),void*arg){
    (void)t;(void)a;(void)d;(void)p;(void)callback;(void)arg;
    start_calls++;advertising=true;return 0;
}
static int ble_gap_terminate(uint16_t c,int r){(void)c;(void)r;terminate_calls++;return 0;}
static int ble_gap_event(struct ble_gap_event*,void*);
static void ble_recording_radio_update(void);
#include "production_ble_recording.h"

static unsigned checks,failed;
#define CHECK(x) do{checks++;if(!(x)){failed++;printf("FAIL line %d: %s\n",__LINE__,#x);}}while(0)
static void event(int type){struct ble_gap_event e={.type=type};ble_gap_event(&e,NULL);}
static void apply(void){ble_recording_radio_update();}
int main(void){
    s_ble_synced=true;s_status.ble_active=true;atomic_store(&s_ws_consumers,true);
    cc_net_recording_update();CHECK(work==0 && advertising);
    recording=true;cc_net_recording_update();
    CHECK(atomic_load(&s_ble_recording_requested));
    CHECK(work==1 && stop_calls==0 && advertising); /* UART never runs GAP inline. */
    apply();CHECK(!advertising && s_ble_radio_quiet && !s_status.ble_active);
    CHECK(stop_calls==1 && terminate_calls==0);
    for(unsigned i=0;i<20;i++){cc_net_recording_update();apply();}
    CHECK(work==1 && stop_calls==1);
    event(BLE_GAP_EVENT_ADV_COMPLETE);CHECK(!advertising && start_calls==0);

    /* A connection completes after the pause request: terminate it on the
     * host, and do not let its disconnect callback restart advertising. */
    struct ble_gap_event e={.type=BLE_GAP_EVENT_CONNECT};e.connect.conn_handle=42;
    ble_gap_event(&e,NULL);CHECK(s_ble_conn==42 && terminate_calls==1);
    CHECK(!atomic_load(&s_ble_subscribed) && !s_ble_radio_quiet);
    e.type=BLE_GAP_EVENT_SUBSCRIBE;e.subscribe.conn_handle=42;
    e.subscribe.attr_handle=7;e.subscribe.cur_notify=true;
    ble_gap_event(&e,NULL);CHECK(!atomic_load(&s_ble_subscribed));
    event(BLE_GAP_EVENT_DISCONNECT);
    CHECK(s_ble_conn==BLE_HS_CONN_HANDLE_NONE && !advertising && s_ble_radio_quiet);
    CHECK(s_status.ble_conns==0 && epoch_calls==2);
    recording=false;cc_net_recording_update();apply();
    CHECK(advertising && s_status.ble_active && !s_ble_radio_quiet && start_calls==1);
    event(BLE_GAP_EVENT_ADV_COMPLETE);CHECK(start_calls==1); /* No duplicate start. */

    /* Failed start leaves confirmed recording idle, so BLE is untouched. */
    unsigned stops=stop_calls;cc_net_recording_update();apply();CHECK(stop_calls==stops);
    recording=true;cc_net_recording_update();apply();CHECK(!advertising);
    atomic_store(&s_ws_consumers,false);cc_net_recording_update();apply();
    CHECK(advertising && !atomic_load(&s_ble_recording_requested));
    atomic_store(&s_ws_consumers,true);cc_net_recording_update();apply();CHECK(!advertising);
    link_up=false;cc_net_recording_update();apply();CHECK(advertising);
    link_up=true;cc_net_recording_update();apply();CHECK(!advertising);

    /* START/STOP before the host dequeues work must apply the latest intent. */
    recording=false;cc_net_recording_update();apply();stops=stop_calls;
    recording=true;cc_net_recording_update();recording=false;cc_net_recording_update();apply();
    CHECK(advertising && stop_calls==stops);

    /* Failed HCI stop cannot claim quiet; the existing host tick retries it. */
    recording=true;cc_net_recording_update();stop_error=9;apply();
    CHECK(advertising && !s_ble_radio_quiet);
    stop_error=0;apply();CHECK(!advertising && s_ble_radio_quiet);
    ble_on_reset(8);CHECK(!s_ble_synced && !s_status.ble_active);
    unsigned starts=start_calls;apply();CHECK(start_calls==starts);
    ble_on_sync();CHECK(s_ble_synced && !advertising && s_ble_radio_quiet);
    recording=false;cc_net_recording_update();apply();CHECK(advertising && start_calls==starts+1);

    /* Actual lifecycle policy: AP presence or a LAN WebSocket owns Wi-Fi;
     * only the main poll may stop/deinit, and restore waits for idle. */
    atomic_store(&s_ws_consumers,false);atomic_store(&s_ap_aids,2);clock_ms=1000;
    CHECK(!cc_net_recording_ready());cc_net_poll();
    CHECK(host_stops==1 && host_releases==1 && event_releases==1 && bad_shutdown_order==0);
    CHECK(cc_net_recording_ready() && !atomic_load(&s_ble_live));
    advertising=false;ble_on_sync();event(BLE_GAP_EVENT_ADV_COMPLETE);CHECK(!advertising);
    clock_ms=9000;cc_net_poll();CHECK(host_starts==0 && host_stops==1);
    atomic_store(&s_ap_aids,0);clock_ms=13999;cc_net_poll();CHECK(host_starts==0);
    clock_ms=14000;cc_net_poll();CHECK(host_starts==1 && !cc_net_recording_ready());
    atomic_store(&s_ws_consumers,true);clock_ms=14100;cc_net_poll();CHECK(host_stops==2 && cc_net_recording_ready());
    clock_ms=24000;cc_net_poll();CHECK(host_starts==1);
    atomic_store(&s_ws_consumers,false);clock_ms=29000;cc_net_poll();CHECK(host_starts==2);
    atomic_store(&s_ap_aids,4);host_stop_error=9;cc_net_poll();
    CHECK(s_ble_lifecycle_failed && !cc_net_recording_ready() && host_releases==2);
    cc_net_poll();CHECK(host_stops==3);
    printf("BLE_RECORDING_RESULT: %s %u checks, %u failed\n",failed?"FAIL":"PASS",checks,failed);
    return failed ? 1 : 0;
}
