/* Musashi 68030 / 68040 / 68060 single-step oracle: one test per input line.
 * Built with -DM40 the CPU is a 68040 and each line carries the 040 MMU and FPU registers too.
 * Built with -DM60 (windows_x68k_mcp's Musashi with M68K_EMULATE_060, see build60.sh) the CPU is the
 * (with -DM60F as well, the FPU of the 060turbo profile is enabled: M68K_EMULATE_060_FPU and fpu060_helper)
 * normal 68060 (no FPU, no MMU) and each line also carries PCR and BUSCR after the 040 registers. */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <setjmp.h>
#include "m68k.h"
#include "m68kcpu.h"
extern unsigned char m68ki_cycles[][0x10000];
int px68k_x68030_has_float_rom = 0;
static uint32_t seed;
#define HN 8192
static uint32_t ck[HN], cv[HN]; static int cu[HN];   /* code overlay */
static uint32_t wk[HN], wv[HN]; static int wu[HN];   /* written bytes */
static uint32_t worder[HN]; static int nw;
static int find(uint32_t *k, int *u, uint32_t a) {
    uint32_t h = (a * 2654435761u) & (HN - 1);
    while (u[h] && k[h] != a) h = (h + 1) & (HN - 1);
    return h;
}
static uint32_t fill(uint32_t a) {
    uint32_t x = a * 0x9E3779B1u ^ seed;
    x ^= x >> 15; x *= 0x85EBCA77u; x ^= x >> 13; x *= 0xC2B2AE3Du; x ^= x >> 16;
    return x & 0xFF;
}
/* 照合用の失敗の窓: $BEEFxxxx はバスエラー、$BEEDxxxx はアドレスエラー (arcl のメモリ層と同じ知らせ方)。
 * $BEEBxxxx は書き込みだけバスエラー (読み書きを両方する命令で、読んだあとに失敗させる)。 */
/* Musashi はダブルバスフォルトで止まったあとも同じ命令を回り続けるので、1 つの試験で 4 回を超えて
 * 失敗したらその試験を捨てる (結果の行は skip)。 */
static jmp_buf g_skip; static int g_faults;
static void fault_check(uint32_t a, unsigned mode) {
    int wfault = (a >> 16) == 0xBEEB && mode == MODE_WRITE;
    if (((a >> 16) == 0xBEEF || (a >> 16) == 0xBEED || wfault) && ++g_faults > 4) longjmp(g_skip, 1);
    if ((a >> 16) == 0xBEEF || wfault) px68k_cpu_pulse_bus_error_from_mem_mode(a & 0xffffff, mode);
    if ((a >> 16) == 0xBEED) px68k_cpu_pulse_address_error_from_mem_mode(a & 0xffffff, mode);
}
static uint32_t rd(uint32_t a) {
    fault_check(a, MODE_READ);
    int h = find(wk, wu, a); if (wu[h]) return wv[h];
    h = find(ck, cu, a); if (cu[h]) return cv[h];
    return fill(a);
}
static void wr(uint32_t a, uint32_t v) {
    fault_check(a, MODE_WRITE);
    int h = find(wk, wu, a);
    if (!wu[h]) { wu[h] = 1; wk[h] = a; worder[nw++] = a; }
    wv[h] = v & 0xFF;
}
uint32_t m68k_read_memory_8(uint32_t a) { return rd(a); }
uint32_t m68k_read_memory_16(uint32_t a) { return (rd(a) << 8) | rd(a + 1); }
uint32_t m68k_read_memory_32(uint32_t a) { return (m68k_read_memory_16(a) << 16) | m68k_read_memory_16(a + 2); }
void m68k_write_memory_8(uint32_t a, uint32_t v) { wr(a, v); }
void m68k_write_memory_16(uint32_t a, uint32_t v) { wr(a, v >> 8); wr(a + 1, v); }
void m68k_write_memory_32(uint32_t a, uint32_t v) { m68k_write_memory_16(a, v >> 16); m68k_write_memory_16(a + 2, v); }
void m68k_write_memory_32_pd(uint32_t a, uint32_t v) { m68k_write_memory_32(a, v); }
static uint32_t g_vec;
int my_irqh_callback(int level) { m68k_set_irq(0); return g_vec ? (int)g_vec : M68K_INT_ACK_AUTOVECTOR; }
int op_illg(int op) { return 0; }
void your_reset_handler_function(void) {}
static int cmpu(const void *x, const void *y) { uint32_t a = *(const uint32_t *)x, b = *(const uint32_t *)y; return a < b ? -1 : a > b; }
int main(void) {
    static char line[1 << 16];
    m68k_init();
#ifdef M60
    m68k_set_cpu_type(M68K_CPU_TYPE_68060);
#elif defined(M40)
    m68k_set_cpu_type(M68K_CPU_TYPE_68040);
#else
    m68k_set_cpu_type(M68K_CPU_TYPE_68030);
#endif
    while (fgets(line, sizeof line, stdin)) {
        uint32_t v[256]; int n = 0; char *p = line, *e;
        while (n < 256) { unsigned long x = strtoul(p, &e, 16); if (e == p) break; v[n++] = (uint32_t)x; p = e; }
        if (n < 38) continue;
        memset(cu, 0, sizeof cu); memset(wu, 0, sizeof wu); nw = 0;
        seed = v[0];
#ifdef M60
        const int X = 36;
#elif defined(M40)
        const int X = 34; /* 040: URP SRP ITT0 ITT1 DTT0 DTT1 MMUSR FPCR FPSR FPIAR, FP0-7 (exp hi lo) */
#else
        const int X = 0;
#endif
        uint32_t pc = v[20]; int irq = v[26]; g_vec = v[27]; int ncode = v[37 + X];
        if (n < 38 + X) continue;
        for (int i = 0; i < ncode && 38 + X + i < n; i++) {
            uint32_t a = pc + 2 * i, w = v[38 + X + i];
            int h = find(ck, cu, a); cu[h] = 1; ck[h] = a; cv[h] = w >> 8;
            h = find(ck, cu, a + 1); cu[h] = 1; ck[h] = a + 1; cv[h] = w & 0xFF;
        }
#ifdef M60F
        m68k_set_fpu_enabled(1);   /* 060turbo: FPU あり (PCR の ID が 0x0430、リセットで DFP = 0) */
#endif
        m68k_pulse_reset();
#ifdef M60F
        m68ki_060_mmu_use_host_bus(1);   /* 060turbo: CPU の読み書きを 68060 の MMU に通す (cpu_dispatch.c と同じ) */
#endif
        m68k_execute(1);  /* eat the reset cycles (executes nothing) */
        nw = 0; memset(wu, 0, sizeof wu);
        for (int i = 0; i < 8; i++) m68k_set_reg(M68K_REG_D0 + i, v[1 + i]);
        for (int i = 0; i < 7; i++) m68k_set_reg(M68K_REG_A0 + i, v[9 + i]);
        m68k_set_reg(M68K_REG_SR, v[19]);
        m68k_set_reg(M68K_REG_USP, v[16]);
        m68k_set_reg(M68K_REG_ISP, v[17]);
        m68k_set_reg(M68K_REG_MSP, v[18]);
        m68k_set_reg(M68K_REG_PC, pc);
        m68k_set_reg(M68K_REG_VBR, v[21]);
        m68k_set_reg(M68K_REG_SFC, v[22]);
        m68k_set_reg(M68K_REG_DFC, v[23]);
        m68k_set_reg(M68K_REG_CACR, v[24]);
        m68k_set_reg(M68K_REG_CAAR, v[25]);
        m68ki_cpu.mmu_tc = v[28]; m68ki_cpu.mmu_crp_limit = v[29]; m68ki_cpu.mmu_crp_aptr = v[30];
        m68ki_cpu.mmu_srp_limit = v[31]; m68ki_cpu.mmu_srp_aptr = v[32]; m68ki_cpu.mmu030_tt0 = v[33];
        m68ki_cpu.mmu030_tt1 = v[34]; m68ki_cpu.mmu_sr = v[35]; m68ki_cpu.pmmu_enabled = v[36] != 0;
#ifdef M60
        m68ki_cpu.pmmu_enabled = 0; /* 68060 has no 68030-style PMMU (HAS_PMMU = 0) */
#endif
#if defined(M40) || defined(M60)
        m68ki_cpu.mmu_urp_aptr = v[37]; m68ki_cpu.mmu_srp040_aptr = v[38]; m68ki_cpu.mmu_itt0 = v[39]; m68ki_cpu.mmu_itt1 = v[40];
        m68ki_cpu.mmu_dtt0 = v[41]; m68ki_cpu.mmu_dtt1 = v[42]; m68ki_cpu.mmu_sr_040 = v[43];
        m68ki_cpu.fpcr = v[44]; m68ki_cpu.fpsr = v[45]; m68ki_cpu.fpiar = v[46];
        /* softfloat の丸めの向きは大域の変数。試験ごとに FPCR から決める (Musashi は FMOVE で FPCR を書いたときだけ変える) */
        float_rounding_mode = (v[44] >> 4) & 3;
        for (int i = 0; i < 8; i++) { m68ki_cpu.fpr[i].high = (uint16_t)v[47 + 3 * i]; m68ki_cpu.fpr[i].low = ((uint64_t)v[48 + 3 * i] << 32) | v[49 + 3 * i]; }
#endif
#ifdef M60
        m68k_set_reg(M68K_REG_PCR, v[71]); m68k_set_reg(M68K_REG_BUSCR, v[72]);
#endif
#ifdef M60F
        /* 060turbo の MMU は失敗するとレジスタを命令の前の控えに戻す。割り込みのフレームで失敗したときに
           前の試験の控えを使わないよう、今の値を控えにする (goose は割り込みの境目の値に戻す) */
        for (int i = 0; i < 16; i++) m68ki_cpu.dar_save[i] = m68ki_cpu.dar[i];
        m68ki_cpu.mmu060_sr_save = m68ki_get_sr();
        m68ki_cpu.ppc = pc;
#endif
        m68k_set_irq(irq);
        m68ki_cpu.ir = 0; /* 前の試験の IR を持ち越さない (命令の読み込みが失敗したときのフレームに出る) */
        g_faults = 0;
        if (setjmp(g_skip)) { printf("skip\n"); fflush(stdout); continue; }
        int cyc = m68k_execute(1);
        for (int i = 0; i < 16; i++) printf("%x ", m68k_get_reg(NULL, M68K_REG_D0 + i));
        printf("%x %x %x %x %x %x %x %x %x %x %d %d", m68k_get_reg(NULL, M68K_REG_USP), m68k_get_reg(NULL, M68K_REG_ISP),
               m68k_get_reg(NULL, M68K_REG_MSP), m68k_get_reg(NULL, M68K_REG_SR), m68k_get_reg(NULL, M68K_REG_PC),
               m68k_get_reg(NULL, M68K_REG_VBR), m68k_get_reg(NULL, M68K_REG_SFC), m68k_get_reg(NULL, M68K_REG_DFC),
               m68k_get_reg(NULL, M68K_REG_CACR), m68k_get_reg(NULL, M68K_REG_CAAR), cyc, nw);
        printf(" %x %x %x %x %x %x %x %x %d", m68ki_cpu.mmu_tc, m68ki_cpu.mmu_crp_limit, m68ki_cpu.mmu_crp_aptr, m68ki_cpu.mmu_srp_limit,
               m68ki_cpu.mmu_srp_aptr, m68ki_cpu.mmu030_tt0, m68ki_cpu.mmu030_tt1, m68ki_cpu.mmu_sr & 0xffff, m68ki_cpu.pmmu_enabled ? 1 : 0);
#if defined(M40) || defined(M60)
        printf(" %x %x %x %x %x %x %x %x %x %x", m68ki_cpu.mmu_urp_aptr, m68ki_cpu.mmu_srp040_aptr, m68ki_cpu.mmu_itt0, m68ki_cpu.mmu_itt1,
               m68ki_cpu.mmu_dtt0, m68ki_cpu.mmu_dtt1, m68ki_cpu.mmu_sr_040, m68ki_cpu.fpcr, m68ki_cpu.fpsr, m68ki_cpu.fpiar);
        for (int i = 0; i < 8; i++) printf(" %x %x %x", m68ki_cpu.fpr[i].high & 0xffff, (uint32_t)(m68ki_cpu.fpr[i].low >> 32), (uint32_t)m68ki_cpu.fpr[i].low);
#endif
#ifdef M60
        printf(" %x %x", m68ki_cpu.pcr, m68ki_cpu.buscr);
#endif
        qsort(worder, nw, sizeof worder[0], cmpu);
        for (int i = 0; i < nw; i++) printf(" %x:%x", worder[i], wv[find(wk, wu, worder[i])]);
        printf("\n");
        fflush(stdout);
    }
    return 0;
}
