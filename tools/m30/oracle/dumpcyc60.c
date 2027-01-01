/* Write cyc060.bin (the 68060 instruction cycles after m68k_set_cpu_type(68060)) and print its exception cycles. */
#include <stdio.h>
#include "m68k.h"
#include "m68kcpu.h"
int px68k_x68030_has_float_rom = 0;
uint32_t m68k_read_memory_8(uint32_t a) { return 0; }
uint32_t m68k_read_memory_16(uint32_t a) { return 0; }
uint32_t m68k_read_memory_32(uint32_t a) { return 0; }
void m68k_write_memory_8(uint32_t a, uint32_t v) {}
void m68k_write_memory_16(uint32_t a, uint32_t v) {}
void m68k_write_memory_32(uint32_t a, uint32_t v) {}
void m68k_write_memory_32_pd(uint32_t a, uint32_t v) {}
int my_irqh_callback(int level) { return M68K_INT_ACK_AUTOVECTOR; }
int op_illg(int op) { return 0; }
int main(void) {
    m68k_init(); m68k_set_cpu_type(M68K_CPU_TYPE_68060);
    FILE *f = fopen("cyc060.bin", "wb"); fwrite(CYC_INSTRUCTION, 1, 0x10000, f); fclose(f);
    for (int i = 0; i < 256; i++) printf("%d,", CYC_EXCEPTION[i]); printf("\n");
    return 0;
}
