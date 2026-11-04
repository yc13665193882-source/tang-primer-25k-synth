#pragma once
#include <stdbool.h>
#include <stddef.h>
bool cc_wifi_decode(const char *command,char ssid[33],char pass[65]);
size_t cc_json_escape(char *out,size_t cap,const char *value);
