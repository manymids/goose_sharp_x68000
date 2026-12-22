/* 倍精度と 10 進の文字列の変換の照合用 (glibc): "P 文字列" は sscanf("%le")、"F ビット列" は sprintf("%.16e")。 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
int main(){ char line[256];
 while(fgets(line,sizeof line,stdin)){ line[strcspn(line,"\n")]=0;
  if(line[0]=='P'){ double d=0; uint64_t b; if(sscanf(line+2,"%le",&d)!=1) d=0; memcpy(&b,&d,8); printf("%llx\n",(unsigned long long)b); }
  else { uint64_t b=strtoull(line+2,0,16); double d; memcpy(&d,&b,8); printf("%.16e\n",d); }
 } return 0; }
