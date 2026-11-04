#include "cc_wifi_config.h"
#include <string.h>
static int hex(char c){return c>='0'&&c<='9'?c-'0':c>='a'&&c<='f'?c-'a'+10:c>='A'&&c<='F'?c-'A'+10:-1;}
static bool decode(const char *in,size_t n,char *out,size_t max){
    if(n%2||n/2>max)return false;
    for(size_t i=0;i<n;i+=2){int a=hex(in[i]),b=hex(in[i+1]);if(a<0||b<0||!(a||b))return false;out[i/2]=(char)((a<<4)|b);}
    out[n/2]=0;return true;
}
bool cc_wifi_decode(const char *command,char ssid[33],char pass[65]){
    if(strncmp(command,"wifi2=",6))return false;
    const char *sep=strchr(command+6,':');
    if(!sep)return false;
    if(!decode(command+6,(size_t)(sep-command-6),ssid,32)||!ssid[0]||!decode(sep+1,strlen(sep+1),pass,64))return false;
    size_t n=strlen(pass);if(n&&n<8)return false;if(n==64)for(size_t i=0;i<n;i++)if(hex(pass[i])<0)return false;return true;
}
size_t cc_json_escape(char *out,size_t cap,const char *value){
    size_t n=0;
    for(const unsigned char *p=(const unsigned char*)value;*p;p++){
        const char *digits="0123456789abcdef";
        if(*p<32){if(n+6>=cap)break;out[n++]='\\';out[n++]='u';out[n++]='0';out[n++]='0';out[n++]=digits[*p>>4];out[n++]=digits[*p&15];}
        else{if(n+2>=cap)break;if(*p=='"'||*p=='\\')out[n++]='\\';out[n++]=(char)*p;}
    }
    if(cap)out[n]=0;
    return n;
}
