/* Dump the opcode handler table: the 68030 one, or with J60 set the 68060 one (m68ki_060_instruction_jump_table). */
#include <stdio.h>
#include <stdint.h>
#include "m68k.h"
#include <stdlib.h>
extern void (*m68ki_instruction_jump_table[0x10000])(void); extern void (*m68ki_060_instruction_jump_table[0x10000])(void);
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
    m68k_init(); m68k_set_cpu_type(M68K_CPU_TYPE_68030);
    for (int i = 0; i < 0x10000; i++) printf("%04x %lx\n", i, (unsigned long)(uintptr_t)(getenv("J60") ? m68ki_060_instruction_jump_table[i] : m68ki_instruction_jump_table[i]));
    return 0;
}
