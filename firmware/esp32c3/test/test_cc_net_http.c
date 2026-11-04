#include <stdio.h>
#include <string.h>
#include "cc_param.h"
#include "cc_proto.h"
#include "cc_www_assets.h"
#define ESP_OK 0
#define ESP_FAIL -1
typedef int esp_err_t;
typedef int httpd_req_t;
static char response[8192];
static size_t used;
static int writes,finished,fail_at;
static int asset_mode,asset_fail;
static const char *response_type;
static const char *asset_data;
static size_t asset_len;
static int gzip_header,no_store_header;
static int httpd_resp_set_type(httpd_req_t*r,const char*t){(void)r;response_type=t;return 0;}
static int httpd_resp_set_hdr(httpd_req_t*r,const char*k,const char*v){
 (void)r;
 if(strcmp(k,"Content-Encoding")==0 && strcmp(v,"gzip")==0)gzip_header++;
 if(strcmp(k,"Cache-Control")==0 && strcmp(v,"no-store")==0)no_store_header++;
 return 0;
}
static int httpd_resp_send_chunk(httpd_req_t*r,const char*b,size_t n){
 (void)r;writes++;if(fail_at==writes)return ESP_FAIL;
 if(!n){finished++;return ESP_OK;}
 if(n>=sizeof(response)-used)return ESP_FAIL;
 memcpy(response+used,b,n);used+=n;response[used]=0;return ESP_OK;
}
static int httpd_resp_send(httpd_req_t*r,const char*b,size_t n){
 if(asset_mode){asset_data=b;asset_len=n;return asset_fail?ESP_FAIL:ESP_OK;}
 int result=httpd_resp_send_chunk(r,b,n);if(!result)finished++;return result;
}
#include "production_net_http.h"
#define CHECK(x) do{if(!(x)){printf("FAIL line %d: %s\n",__LINE__,#x);return 1;}}while(0)
int main(void){
 httpd_req_t request=0;CHECK(h_param_get(&request)==ESP_OK);
 size_t count=0;const cc_param_row_t*rows=cc_param_table(&count);CHECK(count==26);
 const cc_param_row_t*debounce=cc_param_find(CC_P_DEBOUNCE_MS);
 CHECK(debounce && debounce->min==1 && debounce->max==3);
 CHECK(cc_param_apply(CC_P_DEBOUNCE_MS,1)==CC_PARAM_ACT_PENDING);
 CHECK(cc_param_apply(CC_P_DEBOUNCE_MS,3)==CC_PARAM_ACT_PENDING);
 CHECK(cc_param_apply(CC_P_DEBOUNCE_MS,4)==CC_PARAM_ACT_RANGE);
 CHECK(cc_param_apply(CC_P_DEBOUNCE_MS,5)==CC_PARAM_ACT_RANGE);
 for(size_t i=0;i<count;i++){char name[100];snprintf(name,sizeof(name),"\"name\":\"%s\"",rows[i].name);CHECK(strstr(response,name)!=NULL);}
 CHECK(finished==1 && response[0]=='{' && response[used-1]=='}');
 puts(response);
 int total_writes=writes;
 for(int failure=1;failure<=total_writes;failure++){
  used=0;writes=0;finished=0;fail_at=failure;
  CHECK(h_param_get(&request)!=ESP_OK);CHECK(writes==failure && finished==0);
 }
 asset_mode=1;
 esp_err_t (*handlers[])(httpd_req_t*)={h_index,h_codec,h_appjs,h_score_import,h_score_document,h_preset_catalog,h_challenge,h_css,h_score_catalog,h_score_library,h_recording_library,h_osmd,h_osmd_license};
 const uint8_t *data[]={cc_www_index_html,cc_www_c_comm_js,cc_www_app_js,cc_www_score_import_js,cc_www_score_document_js,cc_www_preset_catalog_js,cc_www_challenge_js,cc_www_style_css,cc_www_score_catalog_js,cc_www_score_library_js,cc_www_recording_library_js,cc_www_osmd_js,cc_www_osmd_license};
 const size_t lengths[]={cc_www_index_html_len,cc_www_c_comm_js_len,cc_www_app_js_len,cc_www_score_import_js_len,cc_www_score_document_js_len,cc_www_preset_catalog_js_len,cc_www_challenge_js_len,cc_www_style_css_len,cc_www_score_catalog_js_len,cc_www_score_library_js_len,cc_www_recording_library_js_len,cc_www_osmd_js_len,cc_www_osmd_license_len};
 for(size_t i=0;i<sizeof(handlers)/sizeof(handlers[0]);i++){
  gzip_header=no_store_header=0;asset_fail=0;CHECK(handlers[i](&request)==ESP_OK);
  CHECK(gzip_header==1 && no_store_header==1 && asset_data==(const char*)data[i] && asset_len==lengths[i]);
  CHECK(asset_len>10 && (unsigned char)asset_data[0]==0x1f && (unsigned char)asset_data[1]==0x8b);
   CHECK(strcmp(response_type,i==0?"text/html":i==7?"text/css":i==12?"text/plain":"application/javascript")==0);
  asset_fail=1;CHECK(handlers[i](&request)==ESP_FAIL);
 }
 puts("NET_HTTP_RESULT: PASS 26 parameter records, 13 gzip flash assets, interrupted responses");return 0;
}
