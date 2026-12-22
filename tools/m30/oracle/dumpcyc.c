#include <stdio.h>
#include "m68k.h"
extern unsigned char m68ki_cycles[][0x10000];
extern void (*m68ki_instruction_jump_table[0x10000])(void);
extern const unsigned char m68ki_ea_idx_cycle_table[];
extern const unsigned char m68ki_exception_cycle_table[][256];
int px68k_x68030_has_float_rom = 0;
static unsigned char mem[16];
uint32_t m68k_read_memory_8(uint32_t a) { return 0; }
uint32_t m68k_read_memory_16(uint32_t a) { return 0; }
uint32_t m68k_read_memory_32(uint32_t a) { return 0; }
void m68k_write_memory_8(uint32_t a, uint32_t v) {}
void m68k_write_memory_16(uint32_t a, uint32_t v) {}
void m68k_write_memory_32(uint32_t a, uint32_t v) {}
void m68k_write_memory_32_pd(uint32_t a, uint32_t v) {}
int my_irqh_callback(int level) { return M68K_INT_ACK_AUTOVECTOR; }
int op_illg(int op) { return 0; }
int main(int argc, char **argv) {
    m68k_init();
    m68k_set_cpu_type(M68K_CPU_TYPE_68030);
    void *ill = m68ki_instruction_jump_table[0x4afc];
    FILE *f = fopen("cyc030.bin", "wb");
    fwrite(m68ki_cycles[3], 1, 0x10000, f); fclose(f);
    f = fopen("cyc040.bin", "wb");   /* 68040 (--cpu 68040)。命令の表は 68030 と同じ */
    fwrite(m68ki_cycles[4], 1, 0x10000, f); fclose(f);
    f = fopen("illegal030.bin", "wb");
    for (int i = 0; i < 0x10000; i++) { unsigned char b = m68ki_instruction_jump_table[i] == ill; fwrite(&b,1,1,f); }
    fclose(f);
    for (int i = 0; i < 64; i++) printf("%d,", m68ki_ea_idx_cycle_table[i]); printf("\n");
    for (int i = 0; i < 256; i++) printf("%d,", m68ki_exception_cycle_table[3][i]); printf("\n");
    return 0;
}
