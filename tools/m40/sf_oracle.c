/* SoftFloat (arcl_windows_x68k の Musashi のもの) の照合用: 1 行に 1 つの計算。op mode a b を 16 進の 32 ビット語で読む。 */
#include <stdio.h>
#include <stdint.h>
typedef struct { uint16_t high; uint64_t low; } floatx80;
extern int8_t float_rounding_mode;
floatx80 floatx80_add(floatx80,floatx80); floatx80 floatx80_sub(floatx80,floatx80);
floatx80 floatx80_mul(floatx80,floatx80); floatx80 floatx80_div(floatx80,floatx80);
floatx80 floatx80_rem(floatx80,floatx80); floatx80 floatx80_sqrt(floatx80);
floatx80 int32_to_floatx80(int32_t); int32_t floatx80_to_int32(floatx80); int32_t floatx80_to_int32_round_to_zero(floatx80);
floatx80 float32_to_floatx80(uint32_t); floatx80 float64_to_floatx80(uint64_t);
uint32_t floatx80_to_float32(floatx80); uint64_t floatx80_to_float64(floatx80);
int floatx80_is_nan(floatx80);
/* line: op mode ahi ah al bhi bh bl  (hex u32). out: hex u32 words */
static void ox(floatx80 r){printf("%x %x %x\n",r.high,(unsigned)(r.low>>32),(unsigned)r.low);}
int main(){ unsigned op,m,w[6];
 while(scanf("%x %x %x %x %x %x %x %x",&op,&m,&w[0],&w[1],&w[2],&w[3],&w[4],&w[5])==8){ float_rounding_mode=m;
  floatx80 a={w[0],((uint64_t)w[1]<<32)|w[2]}, b={w[3],((uint64_t)w[4]<<32)|w[5]};
  uint64_t a64=((uint64_t)w[1]<<32)|w[2];
  switch(op){
  case 0: ox(floatx80_add(a,b)); break; case 1: ox(floatx80_sub(a,b)); break;
  case 2: ox(floatx80_mul(a,b)); break; case 3: ox(floatx80_div(a,b)); break;
  case 4: ox(floatx80_rem(a,b)); break; case 5: ox(floatx80_sqrt(a)); break;
  case 6: ox(int32_to_floatx80((int32_t)w[2])); break;
  case 7: printf("%x\n",(uint32_t)floatx80_to_int32(a)); break;
  case 8: printf("%x\n",(uint32_t)floatx80_to_int32_round_to_zero(a)); break;
  case 9: ox(float32_to_floatx80(w[2])); break;
  case 10: ox(float64_to_floatx80(a64)); break;
  case 11: printf("%x\n",floatx80_to_float32(a)); break;
  case 12: {uint64_t r=floatx80_to_float64(a); printf("%x %x\n",(unsigned)(r>>32),(unsigned)r);} break;
  case 13: printf("%x\n",floatx80_is_nan(a)?1:0); break;
  default: printf("?\n");
 }} return 0; }
