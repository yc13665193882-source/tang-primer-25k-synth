#include "cc_wifi_config.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
int main(void){
 char ssid[33],pass[65],json[193];
 assert(cc_wifi_decode("wifi2=e790b4e688bf2c2241:7061737331323334",ssid,pass));
 assert(strcmp(ssid,"琴房,\"A")==0&&strcmp(pass,"pass1234")==0);
 cc_json_escape(json,sizeof(json),ssid);assert(strcmp(json,"琴房,\\\"A")==0);
 assert(cc_wifi_decode("wifi2=726f6f6d:",ssid,pass)&&!pass[0]);
 assert(!cc_wifi_decode("wifi2=00:3132333435363738",ssid,pass));
 assert(!cc_wifi_decode("wifi2=:3132333435363738",ssid,pass));
 assert(!cc_wifi_decode("wifi2=7:3132333435363738",ssid,pass));
 assert(!cc_wifi_decode("wifi2=726f6f6d:313233",ssid,pass));
 assert(!cc_wifi_decode("wifi2=726f6f6d:xx",ssid,pass));
 cc_json_escape(json,sizeof(json),"a\n\\\"");assert(strcmp(json,"a\\u000a\\\\\\\"")==0);
 puts("WIFI_CONFIG_RESULT: PASS UTF-8/quote/comma, open network, credential limits, JSON escaping");
}
