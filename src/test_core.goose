// コアの単体テスト。BIOS もディスクイメージも要らない。
//   goose build src/test_core.goose -o test_core.exe && ./test_core.exe
// 失敗があれば内容を出して終了コード 1 で終わる。

import std;
import .m68k_types;
import .m68k_cpu;
import .m68k_mmu;
import .m68k_exec;
import .m68k_disasm;
import .x68k_ram;
import .x68k_input;
import .x68k_fdc;
import .x68k_dmac;
import .x68k_rtc;
import .x68k_state;
import .x68k_disk;
import .mcp_args;
import .launch_args;
import .x68k_adpcm;
import .x68k_opm;
import .x68k_output;
import .x68k_config;
import .x68k_ahead;
import .x68k_scc;
import .x68k_bridge;
import .x68k_break;
import .x68k_sylvia;
import .x68k_olivia;
import .x68k_mercury;
import .x68k_dma_bus;
import .m30_bus;
import .m60_ops;
import .m60_tables;
import .x68k_spc030;
import .x68k_ppu;

var g_checks = 0;
var g_failures = 0;
var g_cpu = M68kCPU {};
var g_mmu = M68kMMU {};

fn check(name: const u8[:], ok: bool) {
    g_checks++;
    if !ok {
        g_failures++;
        print("FAIL: ", name);
    }
}

fn check_eq(name: const u8[:], got: u32, want: u32) {
    g_checks++;
    if got != want {
        g_failures++;
        var line: u8[>..] = [];
        format(line, "FAIL: ", name, ": got 0x");
        format_uint(line, got, 16, 8, '0');
        format(line, ", want 0x");
        format_uint(line, want, 16, 8, '0');
        print(line);
    }
}

// CCR の 5 ビットを "XNZVC" の順の 0/1 で比べる。
fn check_ccr(name: const u8[:], want: u16) {
    check_eq(name, g_cpu.sr & 0x1F, want);
}

// ---------------------------------------------------------------- CPU を RAM 上のプログラムで動かす

let CODE = 0x1000;

fn fresh() {
    g_cpu = M68kCPU {};
    g_mmu.init();
    g_mmu.reset_overlay = false;
    g_cpu.a[REG_A7] = 0x8000;
    g_cpu.ssp = 0x8000;
    g_cpu.pc = CODE;
}

fn poke(addr: u32, words: u16[:]) {
    for i in words.len {
        x68k_ram_write16((addr + (i as u32) * 2) as i32, words[i]);
    }
}

// CODE にプログラムを置き、steps 命令だけ実行する。
fn run(words: u16[:], steps: i32) {
    fresh();
    poke(CODE, words);
    for _ in steps { m68k::step(g_cpu, g_mmu); }
}

fn test_flag_helpers() {
    var cpu = M68kCPU {};
    cpu.sr = 0;
    cpu.flags_add(1, 0x01, 0x7F, 0x80);
    check_eq("add8 0x7F+1 sets N V", cpu.sr & 0x1F, SR_N | SR_V);
    cpu.flags_add(2, 0x0001, 0xFFFF, 0x10000);
    check_eq("add16 0xFFFF+1 sets X Z C", cpu.sr & 0x1F, SR_X | SR_Z | SR_C);
    cpu.flags_add(4, 0x80000000, 0x80000000, 0);
    check_eq("add32 overflow sets X Z V C", cpu.sr & 0x1F, SR_X | SR_Z | SR_V | SR_C);

    cpu.sr = SR_X;
    cpu.flags_sub(1, 0x01, 0x00, 0xFF, false);
    check_eq("cmp8 0-1 keeps X, sets N C", cpu.sr & 0x1F, SR_X | SR_N | SR_C);
    cpu.sr = SR_X;
    cpu.flags_sub(4, 5, 5, 0, true);
    check_eq("sub32 equal clears X, sets Z", cpu.sr & 0x1F, SR_Z);
    cpu.flags_sub(2, 0x0001, 0x8000, 0x7FFF, true);
    check_eq("sub16 0x8000-1 sets V", cpu.sr & 0x1F, SR_V);

    cpu.sr = SR_Z;
    cpu.flags_addx(4, 0, 0, 0);
    check_eq("addx zero result keeps Z", cpu.sr & 0x1F, SR_Z);
    cpu.flags_addx(4, 0, 1, 1);
    check_eq("addx non-zero result clears Z", cpu.sr & 0x1F, 0);
    cpu.sr = 0;
    cpu.flags_subx(1, 1, 0, 0xFF);
    check_eq("subx8 borrow sets X N C", cpu.sr & 0x1F, SR_X | SR_N | SR_C);

    cpu.sr = SR_C | SR_X;
    cpu.set_nz(2, 0x8000);
    check_eq("set_nz clears C, keeps X", cpu.sr & 0x1F, SR_X | SR_N);
    cpu.sr = SR_C;
    cpu.set_nz_only(1, 0x100);
    check_eq("set_nz_only looks at the low byte, keeps C", cpu.sr & 0x1F, SR_Z | SR_C);
}

fn test_conditions() {
    var cpu = M68kCPU {};
    cpu.sr = 0;
    check("HI with C=0 Z=0", cpu.check_condition(2));
    check("GE with N=V=0", cpu.check_condition(12));
    check("GT with N=V=0 Z=0", cpu.check_condition(14));
    cpu.sr = SR_Z;
    check("EQ with Z", cpu.check_condition(7));
    check("LS with Z", cpu.check_condition(3));
    check("LE with Z", cpu.check_condition(15));
    check("not GT with Z", !cpu.check_condition(14));
    cpu.sr = SR_N;
    check("LT with N!=V", cpu.check_condition(13));
    check("MI with N", cpu.check_condition(11));
    cpu.sr = SR_N | SR_V;
    check("GE with N=V=1", cpu.check_condition(12));
    cpu.sr = SR_C;
    check("CS with C", cpu.check_condition(5));
    check("not HI with C", !cpu.check_condition(2));
    check("T", cpu.check_condition(0));
    check("F", !cpu.check_condition(1));
}

fn test_arithmetic() {
    // MOVEQ #-1,D0 / MOVEQ #1,D1 / ADD.L D1,D0
    run([0x70FF, 0x7201, 0xD081], 1);
    check_eq("MOVEQ #-1", g_cpu.d[0], 0xFFFFFFFF);
    check_ccr("MOVEQ #-1 sets N", SR_N);
    run([0x70FF, 0x7201, 0xD081], 3);
    check_eq("ADD.L wraps to 0", g_cpu.d[0], 0);
    check_ccr("ADD.L carry out", SR_X | SR_Z | SR_C);

    // MOVE.L #$1234567F,D0 / MOVEQ #1,D1 / ADD.B D1,D0
    run([0x203C, 0x1234, 0x567F, 0x7201, 0xD001], 3);
    check_eq("ADD.B changes the low byte only", g_cpu.d[0], 0x12345680);
    check_ccr("ADD.B 0x7F+1", SR_N | SR_V);

    // MOVE.L #$00010000,D0 / MOVEQ #1,D1 / SUB.W D1,D0
    run([0x203C, 0x0001, 0x0000, 0x7201, 0x9041], 3);
    check_eq("SUB.W borrows within the low word", g_cpu.d[0], 0x0001FFFF);
    check_ccr("SUB.W 0-1", SR_X | SR_N | SR_C);

    // MOVEQ #5,D0 / MOVEQ #5,D1 / CMP.L D1,D0 / BEQ.S +2 / MOVEQ #1,D2 / NOP
    run([0x7005, 0x7205, 0xB081, 0x6702, 0x7401, 0x4E71], 5);
    check_ccr("CMP.L equal", SR_Z);
    check_eq("BEQ skips the next instruction", g_cpu.d[2], 0);
    check_eq("BEQ target", g_cpu.pc, CODE + 12);

    // X を立ててから ADDX.L D1,D0: 0 + 0 + X
    // MOVEQ #-1,D0 / MOVEQ #1,D1 / ADD.L D1,D0 / MOVEQ #0,D0 / MOVEQ #0,D1 / ADDX.L D1,D0
    run([0x70FF, 0x7201, 0xD081, 0x7000, 0x7200, 0xD181], 6);
    check_eq("ADDX adds X", g_cpu.d[0], 1);
    check_ccr("ADDX non-zero clears Z", 0);
    // MOVEQ #0,D0 / MOVEQ #0,D1 / ADDX.L D1,D0 (X = 0): Z は MOVEQ が立てたまま
    run([0x7000, 0x7200, 0xD181], 3);
    check_ccr("ADDX zero keeps Z", SR_Z);

    // MOVE.L #$0000FFFF,D0 / MOVE.L #$0000FFFF,D1 / MULU D1,D0
    run([0x203C, 0x0000, 0xFFFF, 0x223C, 0x0000, 0xFFFF, 0xC0C1], 3);
    check_eq("MULU 0xFFFF*0xFFFF", g_cpu.d[0], 0xFFFE0001);
    // MOVE.L #100000,D0 / MOVEQ #7,D1 / DIVU D1,D0
    run([0x203C, 0x0001, 0x86A0, 0x7207, 0x80C1], 3);
    check_eq("DIVU remainder:quotient", g_cpu.d[0], 0x000537CD);

    // MOVEQ #$19,D0 / MOVEQ #$28,D1 / ABCD D1,D0
    run([0x7019, 0x7228, 0xC101], 3);
    check_eq("ABCD 19+28", g_cpu.d[0] & 0xFF, 0x47);
}

fn test_shifts_and_unary() {
    // MOVE.L #$80000001,D0 / LSL.L #1,D0
    run([0x203C, 0x8000, 0x0001, 0xE388], 2);
    check_eq("LSL.L #1", g_cpu.d[0], 0x00000002);
    check_ccr("LSL.L shifts out into X and C", SR_X | SR_C);
    // MOVE.W #$8001,D0 / ASR.W #1,D0
    run([0x303C, 0x8001, 0xE240], 2);
    check_eq("ASR.W keeps the sign", g_cpu.d[0] & 0xFFFF, 0xC000);
    check_ccr("ASR.W", SR_X | SR_N | SR_C);
    // MOVE.W #$0081,D0 / ROL.B #1,D0
    run([0x303C, 0x0081, 0xE318], 2);
    check_eq("ROL.B", g_cpu.d[0] & 0xFF, 0x03);
    check_ccr("ROL.B sets C, leaves X", SR_C);

    // MOVE.L #$12345678,D0 / SWAP D0
    run([0x203C, 0x1234, 0x5678, 0x4840], 2);
    check_eq("SWAP", g_cpu.d[0], 0x56781234);
    // MOVE.W #$00FF,D0 / EXT.W D0
    run([0x303C, 0x00FF, 0x4880], 2);
    check_eq("EXT.W", g_cpu.d[0] & 0xFFFF, 0xFFFF);
    // MOVEQ #1,D0 / NEG.L D0
    run([0x7001, 0x4480], 2);
    check_eq("NEG.L", g_cpu.d[0], 0xFFFFFFFF);
    check_ccr("NEG.L of non-zero", SR_X | SR_N | SR_C);
    // MOVEQ #$0F,D0 / NOT.B D0
    run([0x700F, 0x4600], 2);
    check_eq("NOT.B", g_cpu.d[0], 0x000000F0);
    // MOVEQ #-1,D0 / CLR.W D0
    run([0x70FF, 0x4240], 2);
    check_eq("CLR.W", g_cpu.d[0], 0xFFFF0000);
    check_ccr("CLR sets Z", SR_Z);
}

// 8 ビットの変位で分岐すると、先読みの読み直しで 1 回ぶんのリフレッシュのウェイト (1/8 サイクル) が増える。
// XEiJ と同じく BRA.S 自身へのループは 8 回で 80 + 2 サイクル (命令語 1 回 + 読み直し 1 回)、BRA.W も 82。
fn test_short_branch_refresh() {
    fresh();
    poke(CODE, [0x60FE]);
    var cyc: i32 = 0;
    for _ in 8 { cyc += m68k::step(g_cpu, g_mmu); }
    check_eq("BRA.S to itself: 8 runs take 82 cycles", cyc as u32, 82);
    fresh();
    poke(CODE, [0x6000, 0xFFFE]);
    cyc = 0;
    for _ in 8 { cyc += m68k::step(g_cpu, g_mmu); }
    check_eq("BRA.W to itself: 8 runs take 82 cycles", cyc as u32, 82);
}

// ADPCM の DMA が 1 バイト運ぶと、CPU は 12.1 サイクル待つ。1 命令に 2 サイクルまでずつ払う。
fn test_adpcm_dma_steal() {
    fresh();
    let c .= g_mmu.dmac.ch[3];
    c.csr = DMA_CSR_ACT;
    c.ccr = 0;
    c.mtc = 4;
    c.mar = 0x2000;
    c.dar = 0xE92003;
    g_mmu.dma_steal40 = 0;
    dmabus::exec_adpcm(g_mmu);
    check_eq("ADPCM DMA: one byte steals 12.1 cycles", g_mmu.dma_steal40 as u32, 484);
    check_eq("ADPCM DMA: the byte went", c.mtc as u32, 3);
    let w = g_mmu.wait40;
    mmu::pay_dma_steal(g_mmu);
    check_eq("DMA steal: 2 cycles at most an instruction", (g_mmu.wait40 - w) as u32, 80);
    check_eq("DMA steal: the rest is owed", g_mmu.dma_steal40 as u32, 404);
    // 68030 は 1 バイトに 24.2 サイクル。1 命令に 4 サイクルまでずつ。
    g_mmu.dma_steal40 = 484;
    g_mmu.dma_steal30_rem = 0;
    var paid = 0;
    for _ in 7 { paid += mmu::take_dma_steal030(g_mmu); }
    check_eq("DMA steal on the 68030: 4 cycles at most an instruction", paid as u32, 24);
    check_eq("DMA steal on the 68030: the part of a cycle stays", g_mmu.dma_steal30_rem as u32, 8);
    g_mmu.dma_steal40 = 0;
    g_mmu.dma_steal30_rem = 0;
}

fn test_control_and_memory() {
    // MOVEQ #3,D0 / MOVEQ #0,D1 / loop: ADDQ.L #1,D1 / DBRA D0,loop
    run([0x7003, 0x7200, 0x5281, 0x51C8, 0xFFFC], 10);
    check_eq("DBRA runs count+1 times", g_cpu.d[1], 4);
    check_eq("DBRA leaves -1 in the low word", g_cpu.d[0] & 0xFFFF, 0xFFFF);
    check_eq("DBRA falls through", g_cpu.pc, CODE + 10);

    // MOVEA.L #$2000,A0 / MOVE.L #$12345678,D0 / MOVE.L D0,(A0) / MOVE.L (A0),D1 / LEA $10(A0),A1
    run([0x207C, 0x0000, 0x2000, 0x203C, 0x1234, 0x5678, 0x2080, 0x2210, 0x43E8, 0x0010], 5);
    check_eq("memory is big-endian", x68k_ram_read(0x2000), 0x12);
    check_eq("memory low byte", x68k_ram_read(0x2003), 0x78);
    check_eq("MOVE.L (A0),D1", g_cpu.d[1], 0x12345678);
    check_eq("LEA d16(A0)", g_cpu.a[1], 0x2010);

    // アドレス計算は 32 bit で折り返す。上位ビットの立ったベースとインデックスでも桁あふれにしない。
    // MOVEA.L #$68000000,A0 / MOVE.L #$20080000,D0 / LEA (0,A0,D0.L),A1 / LEA -2(A0),A2
    run([0x207C, 0x6800, 0x0000, 0x203C, 0x2008, 0x0000, 0x43F0, 0x0800, 0x45E8, 0xFFFE], 4);
    check_eq("indexed address wraps in 32 bits", g_cpu.a[1], 0x88080000);
    check_eq("negative displacement", g_cpu.a[2], 0x67FFFFFE);

    // JSR $3000.L / NOP        $3000: MOVEQ #7,D3 / RTS
    fresh();
    poke(CODE, [0x4EB9, 0x0000, 0x3000, 0x4E71]);
    poke(0x3000, [0x7607, 0x4E75]);
    m68k::step(g_cpu, g_mmu);
    check_eq("JSR target", g_cpu.pc, 0x3000);
    check_eq("JSR pushes 4 bytes", g_cpu.a[REG_A7], 0x7FFC);
    check_eq("JSR pushes the return address", x68k_ram_read32(0x7FFC), CODE + 6);
    m68k::step(g_cpu, g_mmu);
    m68k::step(g_cpu, g_mmu);
    check_eq("RTS returns", g_cpu.pc, CODE + 6);
    check_eq("RTS restores SP", g_cpu.a[REG_A7], 0x8000);
    check_eq("subroutine ran", g_cpu.d[3], 7);
}

fn test_exceptions() {
    // TRAP #0 はベクタ 32。次の命令のアドレスと SR を積む。
    fresh();
    x68k_ram_write32(0x80, 0x6000);
    poke(CODE, [0x4E40]);
    m68k::step(g_cpu, g_mmu);
    check_eq("TRAP #0 vector", g_cpu.pc, 0x6000);
    check_eq("TRAP frame is 6 bytes", g_cpu.a[REG_A7], 0x7FFA);
    check_eq("TRAP stacks the next PC", x68k_ram_read32(0x7FFC), CODE + 2);
    check_eq("TRAP stacks SR", x68k_ram_read16(0x7FFA), 0x2700);

    // ゼロ除算はベクタ 5。 MOVEQ #1,D0 / MOVEQ #0,D1 / DIVU D1,D0
    fresh();
    x68k_ram_write32(0x14, 0x4000);
    poke(CODE, [0x7001, 0x7200, 0x80C1]);
    for _ in 3 { m68k::step(g_cpu, g_mmu); }
    check_eq("divide by zero vector", g_cpu.pc, 0x4000);

    // 奇数アドレスのワードアクセスはアドレスエラー (ベクタ 3、14 バイトのフレーム)。
    // MOVEA.L #1,A0 / MOVE.W (A0),D0
    fresh();
    x68k_ram_write32(0x0C, 0x5000);
    poke(CODE, [0x207C, 0x0000, 0x0001, 0x3010]);
    m68k::step(g_cpu, g_mmu);
    m68k::step(g_cpu, g_mmu);
    check_eq("address error vector", g_cpu.pc, 0x5000);
    check_eq("address error frame is 14 bytes", g_cpu.a[REG_A7], 0x8000 - 14);
    check_eq("address error stacks the fault address", x68k_ram_read32(0x8000 - 12), 1);
    check_eq("address error stacks the opcode", x68k_ram_read16(0x8000 - 8), 0x3010);
    check_eq("address error stacks the instruction address", x68k_ram_read32(0x8000 - 4), CODE + 6);

    // ILLEGAL はベクタ 4。その命令自身のアドレスを積む。
    fresh();
    x68k_ram_write32(0x10, 0x6200);
    poke(CODE, [0x4AFC]);
    m68k::step(g_cpu, g_mmu);
    check_eq("illegal instruction vector", g_cpu.pc, 0x6200);
    check_eq("illegal instruction stacks its own address", x68k_ram_read32(0x7FFC), CODE);

    // 特権命令をユーザモードで実行するとベクタ 8。どの命令でもその命令自身のアドレスを積む。
    // RESET / STOP #$2000 / MOVE A0,USP / RTE / MOVE #$2700,SR
    let privileged: u16[5] = [0x4E70, 0x4E72, 0x4E60, 0x4E73, 0x46FC];
    for i in privileged.len {
        fresh();
        g_cpu.usp = 0x7000;
        g_cpu.set_sr(0x0000);
        x68k_ram_write32(0x20, 0x6400);
        // ユーザモードは $2000 未満 (スーパーバイザ領域) を読めないので、その上に置く。
        poke(0x4800, [privileged[i], 0x2700]);
        g_cpu.pc = 0x4800;
        m68k::step(g_cpu, g_mmu);
        check_eq("privilege violation vector", g_cpu.pc, 0x6400);
        check_eq("privilege violation stacks the instruction address", x68k_ram_read32(0x7FFC), 0x4800);
        check_eq("privilege violation stacks the user SR", x68k_ram_read16(0x7FFA), 0x0000);
        check("privilege violation enters supervisor mode", g_cpu.is_supervisor());
    }

    // トレース: T が立っていると 1 命令ごとにベクタ 9。次の命令のアドレスと T 付きの SR を積む。
    // MOVEQ #1,D0 / MOVEQ #2,D1
    fresh();
    g_cpu.sr = 0xA700;
    x68k_ram_write32(0x24, 0x6600);
    poke(CODE, [0x7001, 0x7202]);
    m68k::step(g_cpu, g_mmu);
    check_eq("traced instruction still runs", g_cpu.d[0], 1);
    check_eq("trace vector", g_cpu.pc, 0x6600);
    check_eq("trace stacks the next instruction", x68k_ram_read32(0x7FFC), CODE + 2);
    check_eq("trace stacks SR with T set", x68k_ram_read16(0x7FFA), 0xA700);
    check_eq("trace handler runs with T clear", g_cpu.sr & SR_T, 0);
    check_eq("second instruction has not run", g_cpu.d[1], 0);

    // 命令が自分で例外に入ったときはトレースを重ねない。 TRAP #0
    fresh();
    g_cpu.sr = 0xA700;
    x68k_ram_write32(0x80, 0x6000);
    x68k_ram_write32(0x24, 0x6600);
    poke(CODE, [0x4E40]);
    m68k::step(g_cpu, g_mmu);
    check_eq("TRAP under trace goes to the TRAP handler", g_cpu.pc, 0x6000);
    check_eq("TRAP under trace builds one frame", g_cpu.a[REG_A7], 0x7FFA);

    // ユーザモードから割り込みを受けると SSP に切り替わる。
    fresh();
    g_cpu.usp = 0x7000;
    g_cpu.set_sr(0x0000);
    check_eq("user mode uses USP", g_cpu.a[REG_A7], 0x7000);
    x68k_ram_write32(0x100, 0x6800);
    m68k::interrupt(g_cpu, g_mmu, 6, 0x40);
    check_eq("interrupt vector", g_cpu.pc, 0x6800);
    check_eq("interrupt uses SSP", g_cpu.a[REG_A7], 0x8000 - 6);
    check_eq("interrupt sets S and the level", g_cpu.sr & 0x2700, 0x2600);
    check_eq("USP is kept", g_cpu.usp, 0x7000);
}

fn test_input() {
    var missing: u8[>..] = [];
    for ch: i32 in 0x20..0x7F {
        let code, shift, ok = input::type_scancode(ch as u8);
        if !ok || code < 1 || code > 0x7F { missing.push(ch as u8); }
    }
    check("every printable ASCII character has a key", missing.len == 0);
    if missing.len > 0 { print("  no key for: ", missing); }

    let colon, colon_shift, colon_ok = input::type_scancode(':');
    check("':' is key 0x28", colon_ok && colon == 0x28 && !colon_shift);
    let star, star_shift, star_ok = input::type_scancode('*');
    check("'*' is SHIFT + 0x28", star_ok && star == 0x28 && star_shift);
    let big, big_shift, big_ok = input::type_scancode('A');
    check("'A' is SHIFT + 'a'", big_ok && big == 0x1E && big_shift);
    check("control characters have no key", !input::type_has_key(0x01));
    check("key name return", input::key_code("return") == 0x1D);
    check("key name a", input::key_code("a") == 0x1E);
    check("unknown key name", input::key_code("nosuchkey") == KEY_UNKNOWN);
    check("function keys", input::key_code("f1") == 0x63 && input::key_code("f2") == 0x64 && input::key_code("f10") == 0x6C);
    check("F11 does not exist, F12 is blocked", input::key_code("f11") == KEY_UNKNOWN && input::key_code("f12") == KEY_BLOCKED);
    check("XF keys", input::key_code("xf1") == 0x55 && input::key_code("xf5") == 0x59 && input::key_code("xf6") == KEY_UNKNOWN);
    check("modifier keys", input::key_code("ctrl") == 0x71 && input::key_code("opt1") == 0x72 && input::key_code("opt2") == 0x73);
    check("editing keys", input::key_code("del") == 0x37 && input::key_code("ins") == 0x5E && input::key_code("undo") == 0x3A);
    check("a bare 'f' is the letter", input::key_code("f") == 0x21);
    check("symbol keys", input::key_code("minus") == 0x0C && input::key_code("caret") == 0x0D && input::key_code("backslash") == 0x0E
        && input::key_code("at") == 0x1B && input::key_code("leftbracket") == 0x1C && input::key_code("semicolon") == 0x27
        && input::key_code("colon") == 0x28 && input::key_code("rightbracket") == 0x29 && input::key_code("comma") == 0x31
        && input::key_code("period") == 0x32 && input::key_code("slash") == 0x33 && input::key_code("underscore") == 0x34);
    check("equal is the ^ key", input::key_code("equal") == 0x0D && input::key_code("yen") == 0x0E);
    check("joypad up", input::joy_mask("up") == 0x01);
    check("joypad trg2", input::joy_mask("b") == 0x40);
}

// 結果相で残っているバイト数。結果相でなければ -1。
fn result_left(fdc: X68kFDC&) -> i32 {
    match fdc.phase {
        Result r => r.left,
        _ => -1,
    }
}

fn test_fdc_tables() {
    check("ReadData takes 8 parameter bytes", fdc::cmd_prm_len(FDC_READ_DATA) == 8);
    check("ReadData returns 7 result bytes", fdc::cmd_rsp_len(FDC_READ_DATA) == 7);
    check("Seek takes 2 parameter bytes", fdc::cmd_prm_len(FDC_SEEK) == 2);
    check("Seek has no result phase", fdc::cmd_rsp_len(FDC_SEEK) == 0);
    check("SenseIntStatus takes none", fdc::cmd_prm_len(FDC_SENSE_INT) == 0);
    check("SenseIntStatus returns 2", fdc::cmd_rsp_len(FDC_SENSE_INT) == 2);
    check("WriteID takes 5", fdc::cmd_prm_len(FDC_WRITE_ID) == 5);
    check("invalid command", fdc::cmd_prm_len(0) == 0 && fdc::cmd_rsp_len(0) == 0);

    // ドライブを選んでいない Seek は「ドライブなし」で終わり、SenseIntStatus で読める。
    var fdc = X68kFDC {};
    fdc.write(7, 0x00);
    check("idle: ready, not busy", fdc.read(1) == 0x80 && fdc.phase == fdc::FdcPhase.Idle);
    fdc.write(3, 0x0F);
    check("command phase: busy, waiting for the CPU", fdc.read(1) == 0x90);
    fdc.write(3, 0x00);
    check("still in the command phase", fdc.read(1) == 0x90);
    fdc.write(3, 0x05);
    check("Seek has no result phase", fdc.phase == fdc::FdcPhase.Idle);
    check("Seek raises the interrupt", fdc.int_pending);
    fdc.write(3, 0x08);
    check("result phase: data for the CPU", result_left(fdc) == 2 && fdc.read(1) == 0xD0);
    check("peeking the result does not consume it", fdc.peek(3) == 0x48 && fdc.peek(3) == 0x48);
    check("SenseIntStatus: ST0 abnormal, not ready", fdc.read(3) == 0x48);
    check("reading moves on to the cylinder byte", fdc.peek(3) == 0x00 && result_left(fdc) == 1);
    fdc.read(3);
    check("the last result byte returns to idle", fdc.phase == fdc::FdcPhase.Idle);
    // 結果を読み残していても、次のコマンドを受け付ける
    fdc.write(3, 0x08);
    fdc.write(3, 0x0F);
    check("a new command may interrupt the result phase", fdc.read(1) == 0x90 && result_left(fdc) == -1);

    // X68030 の強制レディ: ディスクがなくてもレディと答え、読み出しはデータなしで終わる
    var f2 = X68kFDC {};
    f2.write(3, 0x04); f2.write(3, 0x00);
    check("SenseDeviceStatus: no disk, not ready", (f2.read(3) & FDC_ST3_RY) == 0);
    f2.force_ready = true;
    f2.write(3, 0x04); f2.write(3, 0x00);
    check("SenseDeviceStatus: forced ready", (f2.read(3) & FDC_ST3_RY) != 0);
    for b in [0x46 as u8, 0, 0, 0, 1, 3, 1, 0x1B, 0xFF] { f2.write(3, b); }
    let st0 = f2.read(3);
    let st1 = f2.read(3);
    check("ReadData: forced ready, no disk finds no data", (st0 & 0xC8) == 0x40 && (st1 & FDC_ST1_ND) != 0);
}

// デバッガ用の読み出しは、読むと状態が変わるレジスタを進めない。
fn test_peek() {
    fresh();
    g_mmu.mfp.last_key = 0x41;
    g_mmu.mfp.key_int_flag = true;
    check("peek of MFP UDR returns the key", g_mmu.peek8(0xE8802F) == 0x41);
    check("peek of MFP UDR keeps the receive flag", g_mmu.mfp.key_int_flag);
    check("read of MFP UDR returns the key", g_mmu.read8(0xE8802F) == 0x41);
    check("read of MFP UDR clears the receive flag", !g_mmu.mfp.key_int_flag);

    x68k_ram_write(0x2000, 0x5A);
    check("peek of RAM is an ordinary read", g_mmu.peek8(0x2000) == 0x5A);
}

fn test_dmac() {
    var dmac = X68kDMAC {};
    dmac.write(0xE8400D, 0x12);
    dmac.write(0xE8400E, 0x34);
    dmac.write(0xE8400F, 0x56);
    check_eq("MAR is 24 bits wide", dmac.ch[0].mar, 0x123456);
    check("MAR reads back", dmac.read(0xE8400D) == 0x12 && dmac.read(0xE8400F) == 0x56);
    dmac.write(0xE8404A, 0x04);
    dmac.write(0xE8404B, 0x00);
    check_eq("channel 1 MTC", dmac.ch[1].mtc, 0x0400);
    check("channel 0 MTC untouched", dmac.ch[0].mtc == 0);

    dmac.ch[2].csr = 0xF8;
    dmac.write(0xE84080, 0xF0);
    check_eq("writing 1s to CSR clears them, ACT stays", dmac.ch[2].csr, 0x08);

    dmac.write(0xE84007, 0x80);
    check_eq("CCR STR sets ACT", dmac.ch[0].csr & 0x08, 0x08);
    dmac.write(0xE84007, 0x10);
    check_eq("software abort sets ERR and clears ACT", dmac.ch[0].csr & 0x18, 0x10);
    check_eq("software abort error code", dmac.ch[0].cer, 0x11);

    check("no interrupt pending", dmac.peek_irq() == -1);
    dmac.ch[1].niv = 0x6C;
    dmac.ch[1].eiv = 0x6D;
    dmac.ch[1].csr = 0x80;
    dmac.int_ch = 2;
    dmac.int_pending = true;
    check("normal completion uses NIV", dmac.peek_irq() == 0x6C);
    dmac.ch[1].csr = 0x10;
    check("an error uses EIV", dmac.peek_irq() == 0x6D);
    dmac.ack_irq();
    check("acknowledge clears the request", !dmac.int_pending && dmac.peek_irq() == -1);
}

fn test_rtc() {
    check("1970-01-01 is day 0", rtc::days_from_civil(1970, 1, 1) == 0);
    check("2026-01-01", rtc::days_from_civil(2026, 1, 1) * 86400 == RTC_EPOCH_2026);
    check("month 13 rolls into the next year", rtc::days_from_civil(2025, 13, 1) == rtc::days_from_civil(2026, 1, 1));
    var ok = true;
    for day in -800..40000 {
        let y, m, d = rtc::civil_from_days(day);
        if rtc::days_from_civil(y, m, d) != day || m < 1 || m > 12 || d < 1 || d > 31 { ok = false; }
    }
    check("civil date round trip", ok);

    // 既定の時計は 2026-01-01 00:00:00 (木曜)。年は 1980 起点の 2 桁。
    var rtc = X68kRTC {};
    check("year digits", rtc.digit(12) == 4 && rtc.digit(11) == 6);
    check("month digits", rtc.digit(10) == 0 && rtc.digit(9) == 1);
    check("day digits", rtc.digit(8) == 0 && rtc.digit(7) == 1);
    check("weekday is Thursday", rtc.digit(6) == 4);
    check("leap counter", rtc.read(0x1B) == 0x08);
    rtc.now = 3661 * RTC_UNITS_PER_SEC;
    check("clock runs with emulated time", rtc.digit(4) == 1 && rtc.digit(2) == 1 && rtc.digit(0) == 1);
    rtc.write(0x0D, 0x03);
    check("writing the weekday changes only the weekday", rtc.digit(6) == 3 && rtc.digit(7) == 1);
    rtc.write(0x13, 0x02);
    check("writing the month re-dates the clock", rtc.digit(9) == 2 && rtc.digit(4) == 1);
    rtc.write(0x15, 0x01);
    check("writing the month's tens digit", rtc.digit(10) == 1 && rtc.digit(9) == 2);
    rtc.write(0x17, 0x07);
    check("writing the year's ones digit", rtc.digit(11) == 7 && rtc.digit(12) == 4 && rtc.digit(10) == 1);
    rtc.write(0x19, 0x02);
    check("writing the year's tens digit", rtc.digit(12) == 2 && rtc.digit(11) == 7 && rtc.digit(9) == 2);
    rtc.write(0x0F, 0x02);
    check("writing the day's ones digit", rtc.digit(7) == 2 && rtc.digit(9) == 2);
}

// CODE に words を置いて 1 命令を逆アセンブルし、文字列と長さを確かめる。
fn check_dis(words: u16[:], want: const u8[:], want_len: i32) {
    fresh();
    poke(CODE, words);
    var text: u8[>..] = [];
    let length = m68k_disasm(g_mmu, CODE, text);
    g_checks++;
    if text != want || length != want_len {
        g_failures++;
        print("FAIL: disasm: got \"", text, "\" (", length, " bytes), want \"", want, "\" (", want_len, " bytes)");
    }
}

fn test_disasm() {
    check_dis([0x4E71], "NOP", 2);
    check_dis([0x4E75], "RTS", 2);
    check_dis([0x4E73], "RTE", 2);
    check_dis([0x4E72, 0x2000], "STOP #$2000", 4);
    check_dis([0x4E40], "TRAP #0", 2);
    check_dis([0x4E4F], "TRAP #15", 2);
    check_dis([0x4AFC], "ILLEGAL", 2);
    check_dis([0x70FF], "MOVEQ #-$1,D0", 2);
    check_dis([0x7C7F], "MOVEQ #$7f,D6", 2);
    check_dis([0x203C, 0x1234, 0x5678], "MOVE.L #$12345678,D0", 6);
    check_dis([0x303C, 0x8001], "MOVE.W #$8001,D0", 4);
    check_dis([0x103C, 0x00FF], "MOVE.B #$ff,D0", 4);
    check_dis([0x207C, 0x0000, 0x2000], "MOVEA.L #$00002000,A0", 6);
    check_dis([0x2080], "MOVE.L D0,(A0)", 2);
    check_dis([0x2210], "MOVE.L (A0),D1", 2);
    check_dis([0x12D8], "MOVE.B (A0)+,(A1)+", 2);
    check_dis([0x3F00], "MOVE.W D0,-(A7)", 2);
    check_dis([0x3028, 0x0010], "MOVE.W $10(A0),D0", 4);
    check_dis([0x3028, 0xFFFE], "MOVE.W -$2(A0),D0", 4);
    check_dis([0x3030, 0x0800], "MOVE.W $0(A0,D0.L),D0", 4);
    check_dis([0x3030, 0x90FC], "MOVE.W -$4(A0,A1.W),D0", 4);
    check_dis([0x3038, 0x0400], "MOVE.W ($000400).W,D0", 4);
    check_dis([0x33C0, 0x00E8, 0x0028], "MOVE.W D0,($00e80028).L", 6);
    check_dis([0x303A, 0x0010], "MOVE.W $001012(PC),D0", 4);
    check_dis([0x43E8, 0x0010], "LEA $10(A0),A1", 4);
    check_dis([0x4EB9, 0x0000, 0x3000], "JSR ($00003000).L", 6);
    check_dis([0x4ED0], "JMP (A0)", 2);
    check_dis([0x4879, 0x0001, 0x0000], "PEA ($00010000).L", 6);
    check_dis([0x4E56, 0xFFF8], "LINK A6,#-$8", 4);
    check_dis([0x4E5E], "UNLK A6", 2);
    check_dis([0x4E60], "MOVE A0,USP", 2);
    check_dis([0x46FC, 0x2700], "MOVE #$2700,SR", 4);
    check_dis([0x40C0], "MOVE SR,D0", 2);
    check_dis([0x4840], "SWAP D0", 2);
    check_dis([0x4880], "EXT.W D0", 2);
    check_dis([0x48C1], "EXT.L D1", 2);
    check_dis([0x4480], "NEG.L D0", 2);
    check_dis([0x4600], "NOT.B D0", 2);
    check_dis([0x4240], "CLR.W D0", 2);
    check_dis([0x4A80], "TST.L D0", 2);
    check_dis([0x48E7, 0xFFFE], "MOVEM.L D0-D7/A0-A6,-(A7)", 4);
    check_dis([0x4CDF, 0x7FFF], "MOVEM.L (A7)+,D0-D7/A0-A6", 4);
    check_dis([0x48E7, 0xC080], "MOVEM.L D0-D1/A0,-(A7)", 4);
    check_dis([0xD081], "ADD.L D1,D0", 2);
    check_dis([0xD001], "ADD.B D1,D0", 2);
    check_dis([0x9041], "SUB.W D1,D0", 2);
    check_dis([0xD150], "ADD.W D0,(A0)", 2);
    check_dis([0xD181], "ADDX.L D1,D0", 2);
    check_dis([0x9308], "SUBX.B -(A0),-(A1)", 2);
    check_dis([0xD1C0], "ADDA.L D0,A0", 2);
    check_dis([0x90FC, 0x0010], "SUBA.W #$0010,A0", 4);
    check_dis([0xB081], "CMP.L D1,D0", 2);
    check_dis([0xB1C1], "CMPA.L D1,A0", 2);
    check_dis([0xB308], "CMPM.B (A0)+,(A1)+", 2);
    check_dis([0xB380], "EOR.L D1,D0", 2);
    check_dis([0xC0C1], "MULU D1,D0", 2);
    check_dis([0xC1C1], "MULS D1,D0", 2);
    check_dis([0x80C1], "DIVU D1,D0", 2);
    check_dis([0x81FC, 0x0007], "DIVS #$0007,D0", 4);
    check_dis([0xC101], "ABCD D1,D0", 2);
    check_dis([0xC141], "EXG D0,D1", 2);
    check_dis([0xC189], "EXG D0,A1", 2);
    check_dis([0xC081], "AND.L D1,D0", 2);
    check_dis([0x8081], "OR.L D1,D0", 2);
    check_dis([0x0640, 0x0010], "ADDI.W #$0010,D0", 4);
    check_dis([0x0C80, 0x0000, 0x0005], "CMPI.L #$00000005,D0", 6);
    check_dis([0x0200, 0x000F], "ANDI.B #$0f,D0", 4);
    check_dis([0x007C, 0x0700], "ORI #$0700,SR", 4);
    check_dis([0x023C, 0x00FE], "ANDI #$fe,CCR", 4);
    check_dis([0x0800, 0x0007], "BTST #$7,D0", 4);
    check_dis([0x08D0, 0x0003], "BSET #$3,(A0)", 4);
    check_dis([0x0300], "BTST D1,D0", 2);
    check_dis([0x0188, 0x0004], "MOVEP.W D0,$4(A0)", 4);
    check_dis([0x5281], "ADDQ.L #1,D1", 2);
    check_dis([0x5148], "SUBQ.W #8,A0", 2);
    check_dis([0x51C8, 0xFFFC], "DBRA D0,$000ffe", 4);
    check_dis([0x56C8, 0x0006], "DBNE D0,$001008", 4);
    check_dis([0x57C0], "SEQ D0", 2);
    check_dis([0x6702], "BEQ.S $001004", 2);
    check_dis([0x66FE], "BNE.S $001000", 2);
    check_dis([0x6000, 0x0100], "BRA.W $001102", 4);
    check_dis([0x6100, 0xFF00], "BSR.W $000f02", 4);
    check_dis([0xE388], "LSL.L #1,D0", 2);
    check_dis([0xE240], "ASR.W #1,D0", 2);
    check_dis([0xE318], "ROL.B #1,D0", 2);
    check_dis([0xE0A8], "LSR.L D0,D0", 2);
    check_dis([0xE1D0], "ASL.W (A0)", 2);
    check_dis([0xE4D8], "ROXR.W (A0)+", 2);
    // 68000 に無い形、ライン A / ライン F はデータとして出す
    check_dis([0xFF09], "DC.W $ff09", 2);
    check_dis([0xA000], "DC.W $a000", 2);
    check_dis([0x4E7A, 0x0002], "DC.W $4e7a", 2);
}

// ステートファイルの読み込みは、スロットへ入れる前に形式を確かめて弾く。
fn test_state_file() {
    var empty: u8[>..] = [];
    check("empty data is not a state file", state::import_image(STATE_SLOT, 0, empty[..]) == state::StateFileError.NotAStateFile);
    var text: u8[>..] = [];
    text.append("this is not a state file");
    check("text is not a state file", state::import_image(STATE_SLOT, 0, text[..]) == state::StateFileError.NotAStateFile);

    // 正しいヘッダだけがあって続きが無いもの
    var header: StateFileHeader[>..] = [];
    header.push(StateFileHeader { magic: STATE_FILE_MAGIC, version: STATE_VERSION });
    var image: u8[>..] = [];
    to_bytes(header, image);
    check("a header alone is damaged", state::import_image(STATE_SLOT, 0, image[..]) == state::StateFileError.Corrupt);

    var old: StateFileHeader[>..] = [];
    old.push(StateFileHeader { magic: STATE_FILE_MAGIC, version: STATE_VERSION - 1 });
    var old_image: u8[>..] = [];
    to_bytes(old, old_image);
    check("another version is refused", state::import_image(STATE_SLOT, 0, old_image[..]) == state::StateFileError.WrongVersion);
    var why: u8[>..] = [];
    state::version_error_text(why);
    var expect: u8[>..] = [];
    format(expect, "the state file is version ", STATE_VERSION - 1, "; this build reads version ", STATE_VERSION);
    check("the refusal names both versions", why[..] == expect[..]);
    check("a slot outside the bank is refused", state::import_image(STATE_SLOT, 99, image[..]) == state::StateFileError.Rejected);

    var h: u64 = state::checksum(STATE_HASH_SEED, "a");
    check("FNV-1a of \"a\"", h == 0xAF63DC4C8601EC8C);
}

// ディスクモジュール。イメージはその場で作り、ファイルは使わない。
fn mount_fd0(kind: disk::FdKind, image: u8[:]) {
    var none: u8[>..] = [];
    var s = DiskState {};
    s.fd[0] = disk::FdDrive { kind: kind, len: image.len as i32, .. };
    disk::restore(s, image, none[..], none[..]);
}

fn test_disk_paths() {
    check("d88 by extension", disk::kind_of("a.D88") == disk::FdKind.D88);
    check("88d by extension", disk::kind_of("dir.x/a.88d") == disk::FdKind.D88);
    check("dim by extension", disk::kind_of("a.dim") == disk::FdKind.Dim);
    check("2hd is a flat image", disk::kind_of("a.2HD") == disk::FdKind.Xdf);
    check("no extension is a flat image", disk::kind_of("image") == disk::FdKind.Xdf);
    check("hdf is a hard disk", disk::path_is_hdd("X.HDF") && disk::path_is_hdd("x.hds"));
    check("other names are floppies", !disk::path_is_hdd("x.xdf") && !disk::path_is_hdd("x.hdfx") && !disk::path_is_hdd("hdf"));
}

fn test_disk_xdf() {
    var image: u8[>..] = [];
    image.resize(FDD_XDF_BYTES, 0);
    image[(3 * 8 + 1) * 1024] = 0xA5; // トラック 3 (シリンダ 1、ヘッド 1) のセクタ 2
    mount_fd0(disk::FdKind.Xdf, image[..]);
    var buf: u8[8192] = [0; 8192];
    check("xdf: read a sector", disk::fd_read(0, 3, 1, 1, 2, 3, buf[..]) && buf[0] == 0xA5);
    let ok, c, h, r, n = disk::fd_current_id(0);
    check("xdf: READ ID gives the next sector", ok && c == 1 && h == 1 && r == 3 && n == 3);
    check("xdf: the ID must match the track", !disk::fd_read(0, 3, 2, 1, 2, 3, buf[..]));
    check("xdf: there is no sector 9", !disk::fd_read(0, 3, 1, 1, 9, 3, buf[..]));
    check("xdf: there is no track 154", !disk::fd_seek(0, 154));
    buf[0] = 0x5A;
    check("xdf: write a sector", disk::fd_write(0, 3, 1, 1, 2, 3, buf[..]));
    buf[0] = 0;
    check("xdf: the write is read back", disk::fd_read(0, 3, 1, 1, 2, 3, buf[..]) && buf[0] == 0x5A);
    check("an empty drive does not seek", !disk::fd_seek(1, 0) && !disk::fd_loaded(1));
}

fn test_disk_dim() {
    // 2HS: 1024 バイト * 9 セクタ。トラック 0〜2 だけがあるイメージ。
    var image: u8[>..] = [];
    image.resize(256 + 9 * 1024 * 3, 0);
    image[0] = 1;
    for trk in 3 { image[1 + trk] = 1; }
    image[256 + 9 * 1024 + 1024] = 0xC3; // トラック 1 の 2 番目のセクタ。2HS の ID では R = 11
    mount_fd0(disk::FdKind.Dim, image[..]);
    var buf: u8[8192] = [0; 8192];
    check("dim: read a 2HS sector", disk::fd_read(0, 1, 0, 1, 11, 3, buf[..]) && buf[0] == 0xC3);
    let ok, c, h, r, n = disk::fd_current_id(0);
    check("dim: READ ID gives the next 2HS sector", ok && c == 0 && h == 1 && r == 12 && n == 3);
    check("dim: a 512-byte ID does not match", !disk::fd_read(0, 1, 0, 1, 11, 2, buf[..]));
    check("dim: a track the header leaves out", !disk::fd_seek(0, 3));
    check("dim: a sector past the image", disk::fd_seek(0, 2) && disk::fd_read(0, 2, 1, 0, 9, 3, buf[..]) && !disk::fd_seek(0, 200));
}

fn test_disk_d88() {
    // トラック 0 に 256 バイトのセクタが 2 つあるイメージ。
    let top = 0x2B0;
    var image: u8[>..] = [];
    image.resize(top + 2 * (16 + 256), 0);
    image[28] = (image.len & 0xFF) as u8;
    image[29] = (image.len >> 8) as u8;
    image[32] = 0xB0;
    image[33] = 0x02;
    for s in 2 {
        let at = top + s * (16 + 256);
        image[at + 2] = (s + 1) as u8; // R
        image[at + 3] = 1;             // N
        image[at + 4] = 2;             // このトラックのセクタ数
        image[at + 15] = 1;            // データ長 256
    }
    image[top + (16 + 256) + 16] = 0x77;
    mount_fd0(disk::FdKind.D88, image[..]);
    var buf: u8[8192] = [0; 8192];
    check("d88: read the last sector", disk::fd_read(0, 0, 0, 0, 2, 1, buf[..]) && buf[0] == 0x77);
    let ok, _, _, r, n = disk::fd_current_id(0);
    check("d88: READ ID wraps to the first sector", ok && r == 1 && n == 1);
    check("d88: read the first sector", disk::fd_read(0, 0, 0, 0, 1, 1, buf[..]) && buf[0] == 0);
    let ok2, _, _, r2, _ = disk::fd_current_id(0);
    check("d88: READ ID moves to the second sector", ok2 && r2 == 2);
    check("d88: no such sector", !disk::fd_read(0, 0, 0, 0, 3, 1, buf[..]));
    check("d88: a track with no data", !disk::fd_seek(0, 1));
    buf[0] = 0x33;
    check("d88: write a sector", disk::fd_write(0, 0, 0, 0, 2, 1, buf[..]));
    buf[0] = 0;
    check("d88: the write is read back", disk::fd_read(0, 0, 0, 0, 2, 1, buf[..]) && buf[0] == 0x33);
}

fn test_disk_hdd_and_media() {
    var none: u8[>..] = [];
    var hdd: u8[>..] = [];
    hdd.resize(1024, 0);
    hdd[2 * 256] = 0x42;
    var s = DiskState {};
    disk::restore(s, none[..], none[..], hdd[..]);
    var sector: u8[256] = [0xFF; 256];
    check("hdd: read a sector", disk::hdd_read(2, sector) == 1 && sector[0] == 0x42 && sector[1] == 0);
    sector[5] = 0x99;
    check("hdd: write a sector", disk::hdd_write(3, sector) == 1 && disk::hdd_read(3, sector) == 1 && sector[5] == 0x99);
    check("hdd: a sector past the image", disk::hdd_read(4, sector) == 0 && sector[5] == 0);

    // 先読みの間の書き込みは取り消し帳で戻る。同じセクタへ 2 度書いても最初の中身へ戻る
    disk::undo_begin();
    sector[5] = 0x11;
    disk::hdd_write(3, sector);
    sector[5] = 0x22;
    disk::hdd_write(3, sector);
    disk::hdd_write(0, sector);
    disk::undo_rollback();
    disk::hdd_read(3, sector);
    let back3 = sector[5];
    disk::hdd_read(0, sector);
    check("hdd: writes during run-ahead are undone", back3 == 0x99 && sector[5] == 0);
    sector[5] = 0x33;
    disk::hdd_write(1, sector);
    disk::undo_rollback();
    disk::hdd_read(1, sector);
    check("hdd: without undo_begin a write stays", sector[5] == 0x33);
    disk::hdd_eject();
    check("hdd: no image", disk::hdd_read(0, sector) == -1 && !disk::hdd_unit_ok());
    check("hdd: ejecting asks SASI to reset, once", disk::take_sasi_reset() && !disk::take_sasi_reset());

    // 挿入の通知は 3 フレーム後、排出は入っていたときすぐ
    var image: u8[>..] = [];
    image.resize(FDD_XDF_BYTES, 0);
    mount_fd0(disk::FdKind.Xdf, image[..]);
    g_disk.fd[0].delay = 2;
    disk::media_tick(true);
    check("media: not yet", !g_disk.media_pending);
    disk::media_tick(true);
    check("media: the insertion is reported", g_disk.media_pending);
    disk::machine_reset();
    check("media: a reset withdraws the request and keeps the disk", !g_disk.media_pending && disk::fd_loaded(0));
    disk::fd_eject(0);
    check("media: masked, nothing is reported", !g_disk.media_pending && !disk::fd_loaded(0));
    mount_fd0(disk::FdKind.Xdf, image[..]);
    disk::media_tick(true);
    disk::fd_eject(0);
    check("media: an ejection is reported at once", g_disk.media_pending);

    // 保存してあった状態の検査
    var good = DiskState {};
    good.fd[0] = disk::FdDrive { kind: disk::FdKind.Xdf, len: 1000, trk: 5, .. };
    check("state: a short XDF padded to full size", disk::state_ok(good, [FDD_XDF_BYTES, 0, 0]));
    check("state: an XDF of another size", !disk::state_ok(good, [1000, 0, 0]));
    check("state: bytes for an empty drive", !disk::state_ok(good, [FDD_XDF_BYTES, 16, 0]));
    check("state: a hard disk over 40 MB", !disk::state_ok(good, [FDD_XDF_BYTES, 0, HDD_MAX_BYTES + 1]));
    good.fd[0].delay = 9;
    check("state: an impossible delay", !disk::state_ok(good, [FDD_XDF_BYTES, 0, 0]));
    disk::power_on();
    check("power on empties every drive", !disk::fd_loaded(0) && !disk::hdd_loaded() && !g_disk.media_pending);
}

// 空の SRAM を IPL が埋めるとき、RAM の大きさは設定した大きさになる (XEiJ と同じ)。
fn test_sram_ram_size() {
    g_mmu.init();
    x68k_sram_set_write_enable(1);
    let ram = x68k_ram_limit() as! u32;
    g_mmu.inst_pc = 0xFF0100;
    g_mmu.write8(0xED0008, 0x00); g_mmu.write8(0xED0009, 0x10); g_mmu.write8(0xED000A, 0x00); g_mmu.write8(0xED000B, 0x00);
    let got = ((x68k_sram_read(8) as u32) << 24) | ((x68k_sram_read(9) as u32) << 16) | ((x68k_sram_read(10) as u32) << 8) | x68k_sram_read(11);
    check_eq("sram: the IPL's RAM size becomes the configured size", got, ram);
    g_mmu.inst_pc = 0x010000;
    g_mmu.write8(0xED0009, 0x20);
    check_eq("sram: a program's write of the RAM size stays", x68k_sram_read(9), 0x20);
    g_mmu.write8(0xED0009, (ram >> 16) as! u8);
    x68k_sram_set_write_enable(0);
}

// 8255 ポート C と OPM の控え。どちらも MMU が持ち、チェックポイントに入る。
fn test_crtc_mirror_bus_error() {
    g_mmu.init();
    check("crtc: $E80400-$E8047F is a bus error (XEiJ)", g_mmu.bus_error8(0xE80400, false) && g_mmu.bus_error8(0xE81F71, true));
    check("crtc: the registers and the action port answer", !g_mmu.bus_error8(0xE80029, false) && !g_mmu.bus_error8(0xE80481, true) && !g_mmu.bus_error8(0xE80881, false));
}

fn test_io_latches() {
    g_mmu.init();
    check_eq("pia: port C after reset", g_mmu.read8(0xE9A005), 0x0B);
    g_mmu.write8(0xE9A005, 0x35);
    check_eq("pia: port C reads back", g_mmu.read8(0xE9A005), 0x35);
    g_mmu.write8(0xE9A007, 0x03); // bit 1 を 1 に
    check_eq("pia: bit set", g_mmu.read8(0xE9A005), 0x37);
    g_mmu.write8(0xE9A007, 0x08); // bit 4 を 0 に
    check_eq("pia: bit reset", g_mmu.read8(0xE9A005), 0x27);
    g_mmu.write8(0xE9A007, 0x81); // bit 7 が立っていればモード設定で、ポート C は変わらない
    check_eq("pia: a mode word leaves port C", g_mmu.read8(0xE9A005), 0x27);

    g_mmu.write8(0xE90001, 0x18);
    g_mmu.write8(0xE90003, 0xC4);
    check_eq("opm: register value is kept", g_mmu.opm.regs[0x18], 0xC4);
    g_mmu.write8(0xE90001, 0x08);
    g_mmu.write8(0xE90003, 0x7B); // チャンネル 3、スロット 4 つともキーオン
    check_eq("opm: key-on slots of the channel", g_mmu.opm.key_on[3], 0x0F);
    g_mmu.write8(0xE90003, 0x03); // 同じチャンネルをキーオフ
    check_eq("opm: key off", g_mmu.opm.key_on[3], 0);
    check_eq("opm: other channels untouched", g_mmu.opm.key_on[2], 0);

    g_mmu.init();
    check("a reset clears the latches", g_mmu.pia_c == 0x0B && g_mmu.opm.regs[0x18] == 0 && g_mmu.opm.addr == 0);
}

// MCP の引数の取り出し (mcp_args)。
fn check_addr(name: const u8[:], obj: const u8[:], want: u32, want_present: bool, want_valid: bool) {
    let v, present, valid = json_addr_parse(obj, "a");
    check(name, present == want_present && valid == want_valid && (!valid || !present || v == want));
}

fn test_mcp_args() {
    let req = "{\"jsonrpc\":\"2.0\", \"id\" :  17 ,\"method\":\"tools/call\",\"params\":{\"name\":\"arcl_run\",\"arguments\":{ \"frames\": 3, \"name\":\"inner\" }}}";
    let id, has_id = json_member(req, "id");
    check("member: a number, without the spaces around it", has_id && id == "17");
    let params, has_params = json_member(req, "params");
    check("member: an object", has_params && params.len > 0 && params[0] == '{');
    var name: u8[>..] = [];
    check("str: the tool name is the one in params, not the one in its arguments",
        extract_json_str(params, "name", name) && name == "arcl_run");
    let args, _ = json_member(params, "arguments");
    check("int: a member of the arguments", extract_json_int(args, "frames", -1) == 3);
    check("has: present and absent keys", json_has(args, "frames") && !json_has(args, "method") && !json_has(req, "frames"));

    var text: u8[>..] = [];
    check("str: escapes are decoded", extract_json_str("{\"p\":\"a\\n\\\"b\\u3042\"}", "p", text) && text == "a\n\"bあ");
    text.clear();
    check("str: a number is not a string", !extract_json_str("{\"p\":5}", "p", text));
    check("str: the first of two equal keys", extract_json_str("{\"p\":\"x\",\"p\":\"y\"}", "p", text) && text == "x");

    check("int: negative", extract_json_int("{\"n\":-12}", "n", 0) == -12);
    check("int: a string falls back", extract_json_int("{\"n\":\"5\"}", "n", 7) == 7);
    check("int: a fraction falls back", extract_json_int("{\"n\":1.5}", "n", 7) == 7);
    check("int: an exponent that is whole", extract_json_int("{\"n\":1e3}", "n", 7) == 1000);
    check("int: too large for 32 bits falls back", extract_json_int("{\"n\":99999999999}", "n", 7) == 7);
    check("int: absent falls back", extract_json_int("{}", "n", 7) == 7);

    check_addr("addr: a number", "{\"a\":4096}", 4096, true, true);
    check_addr("addr: a negative number wraps to 32 bits", "{\"a\":-1}", 0xFFFFFFFF, true, true);
    check_addr("addr: 0x prefix", "{\"a\":\"0x00FF0010\"}", 0xFF0010, true, true);
    check_addr("addr: $ prefix", "{\"a\":\"$e8a000\"}", 0xE8A000, true, true);
    check_addr("addr: h suffix", "{\"a\":\"1000h\"}", 0x1000, true, true);
    check_addr("addr: 0X and H forms", "{\"a\":\"0XfF\"}", 0xFF, true, true);
    check_addr("addr: H suffix in capitals", "{\"a\":\"2000H\"}", 0x2000, true, true);
    // ARCL 12.4: 接頭辞も接尾辞も無い文字列は、10 進とも 16 進とも読まない
    check_addr("addr: bare hex digits are refused", "{\"a\":\"ff\"}", 0, true, false);
    check_addr("addr: a bare decimal string is refused", "{\"a\":\" 255 \"}", 0, true, false);
    check_addr("addr: a prefix with no digits", "{\"a\":\"0x\"}", 0, true, false);
    check_addr("addr: more than 32 bits", "{\"a\":\"0x100000000\"}", 0, true, false);
    check_addr("addr: not a number", "{\"a\":\"zz\"}", 0, true, false);
    check_addr("addr: a boolean", "{\"a\":true}", 0, true, false);
    check_addr("addr: a fraction", "{\"a\":1.5}", 0, true, false);
    check_addr("addr: absent is not an error", "{\"b\":1}", 0, false, true);

    // ARCL 12.1: 型の違う引数 (-32602 にするもの)
    var bad: u8[>..] = [];
    check("types: correct types pass", !arg_type_error("{\"frames\":3,\"key\":\"a\",\"until_break\":false,\"slot\":\"x\",\"address\":\"0x10\"}", bad));
    check("types: an integer slot is still accepted", !arg_type_error("{\"slot\":3}", bad));
    check("types: frames as a string", arg_type_error("{\"frames\":\"3\"}", bad) && bad == "argument 'frames' must be an integer");
    bad.clear();
    check("types: a fraction is not an integer", arg_type_error("{\"frames\":1.5}", bad));
    bad.clear();
    check("types: until_break as a number", arg_type_error("{\"until_break\":1}", bad));
    bad.clear();
    check("types: key as a number", arg_type_error("{\"key\":65}", bad));
    bad.clear();
    check("types: address as a boolean", arg_type_error("{\"address\":true}", bad));
    bad.clear();
    check("types: unknown names are not checked", !arg_type_error("{\"steps\":[1],\"whatever\":true}", bad));

    // 壊れた入力は、キーが無いものとして扱う
    check("broken: text that is not JSON", !json_has("not json", "a") && !json_has("", "a"));
    check("broken: an object cut short", !json_has("{\"a\":1,\"b\":", "a"));

    var steps: const u8[:][>..] = [];
    check("elements: objects and other values, as written",
        json_elements("[ {\"op\":\"run\"}, 5 ,\"x\" ]", steps) && steps.len == 3
        && steps[0] == "{\"op\":\"run\"}" && steps[1] == "5" && steps[2] == "\"x\"");
    var none: const u8[:][>..] = [];
    check("elements: not an array", !json_elements("{\"a\":1}", none) && !json_elements("", none));
    check("elements: an empty array", json_elements("[]", none) && none.len == 0);
}

// 起動引数の解釈 (launch_args)。
fn test_launch_args() {
    var none: const u8[:][>..] = [];
    var o = LaunchOptions {};
    check("args: nothing gives the defaults", launch::parse(none, o) == "" && o.clock_mhz == 10 && o.screen_w == 768
        && o.scale == 1 && !o.mcp_mode && !o.no_window && !o.content_set && o.max_frames == -1 && o.layers == -1 && !o.cpu_set);

    o = LaunchOptions {};
    check("args: a typical MCP launch", launch::parse(["--mcp", "--no-window", "--mcp-layers", "all", "--system-dir", "keropi", "GAME.XDF"], o) == ""
        && o.mcp_mode && o.no_window && o.layers == MCP_LAYER_ALL && o.sys_set && o.sys_dir == "keropi"
        && o.content_set && o.content_path == "GAME.XDF");

    o = LaunchOptions {};
    check("args: numbers", launch::parse(["--clock", "25", "--scale", "2", "--frames", "600", "--dump-after-frames", "30", "--mode", "512x512"], o) == ""
        && o.clock_mhz == 25 && o.clock_set && o.scale == 2 && o.scale_set && o.max_frames == 600 && o.frames_set
        && o.dump_after == 30 && o.screen_w == 512 && o.mode_set);

    o = LaunchOptions {};
    check("args: --no-disk counts as naming the disk", launch::parse(["a.xdf", "--no-disk"], o) == "" && o.content_set && o.content_path.len == 0);
    o = LaunchOptions {};
    check("args: the last disk wins", launch::parse(["a.xdf", "b.xdf"], o) == "" && o.content_path == "b.xdf");
    o = LaunchOptions {};
    check("args: after --, a leading dash is a file name", launch::parse(["--", "-odd.xdf"], o) == "" && o.content_path == "-odd.xdf");
    o = LaunchOptions {};
    check("args: -512 is a short form of --mode", launch::parse(["-512"], o) == "" && o.screen_w == 512 && o.mode_set);
    o = LaunchOptions {};
    check("args: --ram picks the RAM size", launch::parse(["--ram", "2"], o) == "" && o.ram_mb == 2);
    o = LaunchOptions {};
    check("args: --ram defaults to 12", launch::parse(["--ram", "12"], o) == "" && o.ram_mb == 12);
    o = LaunchOptions {};
    check("args: --mercury attaches the Mercury Unit", launch::parse(["--mercury"], o) == "" && o.mercury);
    o = LaunchOptions {};
    check("args: --cpu 68030 picks the X68030", launch::parse(["--cpu", "68030", "--ext-mem"], o) == "" && o.machine030 && o.ext_mem);
    o = LaunchOptions {};
    check("args: --cpu 68000 is the default machine", launch::parse(["--cpu", "68000"], o) == "" && !o.machine030 && o.cpu_set);
    o = LaunchOptions {};
    check("args: --cpu 68040 is the X68030 with a 68040", launch::parse(["--cpu", "68040", "--ext-mem"], o) == "" && o.machine030 && o.mpu040 && o.ext_mem);
    o = LaunchOptions {};
    check("args: --cpu 68030 after 68040 drops the 68040", launch::parse(["--cpu", "68040", "--cpu", "68030"], o) == "" && o.machine030 && !o.mpu040);
    o = LaunchOptions {};
    check("args: --cpu 68060 is the X68030 with a 68060", launch::parse(["--cpu", "68060", "--ext-mem"], o) == "" && o.machine030 && o.mpu040 && o.mpu060 && o.ext_mem);
    o = LaunchOptions {};
    check("args: --cpu 68040 after 68060 drops the 68060", launch::parse(["--cpu", "68060", "--cpu", "68040"], o) == "" && o.machine030 && o.mpu040 && !o.mpu060);
    o = LaunchOptions {};
    check("args: --cpu rejects other CPUs", launch::parse(["--cpu", "68020"], o) == "--cpu must be 68000, 68030, 68040, 68060 or 060turbo\n");
    o = LaunchOptions {};
    check("args: --cpu 060turbo is a 68060 with the board, 16 MB local memory", launch::parse(["--cpu", "060turbo"], o) == ""
        && o.machine030 && o.mpu040 && o.mpu060 && o.turbo060 && o.local_mb == 16);
    o = LaunchOptions {};
    check("args: --local-mem 64 with 060turbo", launch::parse(["--cpu", "060turbo", "--local-mem", "64"], o) == "" && o.local_mb == 64);
    o = LaunchOptions {};
    check("args: --local-mem takes 16, 32, 64 or 128", launch::parse(["--cpu", "060turbo", "--local-mem", "48"], o) == "--local-mem must be 16, 32, 64 or 128\n");
    o = LaunchOptions {};
    check("args: --local-mem needs 060turbo", launch::parse(["--cpu", "68060", "--local-mem", "32"], o) == "--local-mem needs --cpu 060turbo\n");
    o = LaunchOptions {};
    check("args: --ext-mem is not for 060turbo", launch::parse(["--cpu", "060turbo", "--ext-mem"], o) == "--ext-mem cannot be used with --cpu 060turbo (the board has its own local memory)\n");
    o = LaunchOptions {};
    check("args: --cpu 68060 after 060turbo drops the board", launch::parse(["--cpu", "060turbo", "--cpu", "68060"], o) == "" && o.mpu060 && !o.turbo060);
    o = LaunchOptions {};
    check("args: --ext-mem needs the X68030", launch::parse(["--ext-mem"], o) == "--ext-mem needs --cpu 68030, 68040 or 68060\n");
    o = LaunchOptions {};
    check("args: --ram out of range", launch::parse(["--ram", "13"], o) == "--ram must be 1 to 12\n");
    o = LaunchOptions {};
    check("args: --run-ahead", launch::parse(["--run-ahead", "2"], o) == "" && o.run_ahead == 2 && o.ahead_set);
    o = LaunchOptions {};
    check("args: --run-ahead out of range", launch::parse(["--run-ahead", "5"], o) == "--run-ahead must be 0 to 4\n");
    o = LaunchOptions {};
    check("args: --arcl-state-dir", launch::parse(["--mcp", "--arcl-state-dir", "states"], o) == "" && o.state_dir == "states");
    o = LaunchOptions {};
    check("args: --arcl-state-dir must not be empty", launch::parse(["--arcl-state-dir", ""], o) == "--arcl-state-dir: the path is empty\n");
    o = LaunchOptions {};
    check("args: --arcl-allow-root can be repeated", launch::parse(["--mcp", "--arcl-allow-root", "a", "--arcl-allow-root", "b"], o) == "" && o.allow_roots.len == 2 && o.allow_roots[1] == "b");
    o = LaunchOptions {};
    check("args: --arcl-allow-root must not be empty", launch::parse(["--arcl-allow-root", ""], o) == "--arcl-allow-root: the path is empty\n");
    // 既定では作業フォルダの中だけ
    var in_root: u8[>..] = [];
    var root_err: u8[>..] = [];
    check("paths: a relative path stays in the working directory", mcp::resolve_path("shot.png", in_root, root_err) && in_root.len > 8 && root_err.len == 0);
    in_root.clear();
    check("paths: .. cannot leave it", !mcp::resolve_path("../shot.png", in_root, root_err) && in_root.len == 0 && mcp::path_code(root_err) == "path_denied");
    root_err.clear();
    check("paths: nor can an absolute path", !mcp::resolve_path("/shot.png", in_root, root_err) && mcp::path_code(root_err) == "path_denied");
    check("paths: a missing folder is no root", !mcp::add_allow_root("no-such-folder-for-arcl"));
    o = LaunchOptions {};
    check("args: --help skips the other checks", launch::parse(["--no-window", "--help"], o) == "" && o.help);

    o = LaunchOptions {};
    check("args: an unknown option", launch::parse(["--bogus"], o) == "unknown option or missing option value (use --help)\n");
    o = LaunchOptions {};
    check("args: an option with its value missing", launch::parse(["--clock"], o) == "unknown option or missing option value (use --help)\n");
    o = LaunchOptions {};
    check("args: a clock out of range", launch::parse(["--clock", "999"], o) == "invalid --clock value\n");
    o = LaunchOptions {};
    check("args: a scale out of range", launch::parse(["--scale", "3"], o) == "--scale must be 1 or 2\n");
    o = LaunchOptions {};
    check("args: frames must be positive", launch::parse(["--frames", "0"], o) == "--frames must be a positive integer\n");
    o = LaunchOptions {};
    check("args: a bad mode", launch::parse(["--mode", "640"], o) == "--mode must be 512 or 768\n");
    o = LaunchOptions {};
    check("args: bad layers", launch::parse(["--mcp-layers", "l9"], o) == "--mcp-layers: expected l0,l1,l2,l3,l4 or all\n");
    o = LaunchOptions {};
    check("args: --no-window alone has nothing to do", launch::parse(["--no-window"], o) == "--no-window requires --frames N or --dump-frame PATH\n");
    o = LaunchOptions {};
    check("args: --no-window with a dump is fine", launch::parse(["--no-window", "--dump-frame", "x.png"], o) == "" && o.dump_path == "x.png");

    var long: u8[>..] = [];
    long.resize(HOST_PATH_BYTES + 1, 'a');
    var list: const u8[:][>..] = [];
    list.push(long[..]);
    o = LaunchOptions {};
    check("args: a path that does not fit is refused", launch::parse(list, o) == "the disk image path is too long\n");
}

// ADPCM (MSM6258) のデコーダ。
var g_adpcm = X68kADPCM {};

fn test_adpcm() {
    // 4 ビットのデータ 1 個の変化量: 符号と、ステップ幅の 1 + 1/2 + 1/4 + 1/8 倍
    check("adpcm: the smallest step", adpcm::delta(0, 0) == 2 && adpcm::delta(0, 8) == -2);
    check("adpcm: every bit at the first step", adpcm::delta(0, 7) == 30 && adpcm::delta(0, 15) == -30);
    check("adpcm: every bit at the last step", adpcm::delta(48, 7) == 2910);
    check("adpcm: small data lowers the step, not below 0", adpcm::next_step(0, 3) == 0 && adpcm::next_step(5, 1) == 4);
    check("adpcm: large data raises the step, not above 48", adpcm::next_step(10, 7) == 18 && adpcm::next_step(45, 15) == 48);

    g_adpcm = X68kADPCM {};
    check("adpcm: idle status", g_adpcm.read(0xE92001) == 0x40);
    g_adpcm.write(0xE92003, 0x77);
    check("adpcm: data while stopped is ignored", g_adpcm.empty() && g_adpcm.level == 0);
    g_adpcm.write(0xE92001, 2);
    check("adpcm: playing status", g_adpcm.read(0xE92001) == 0xC0 && g_adpcm.playing);
    g_adpcm.write(0xE92003, 0x77);
    // 下位 4 ビットが先: 7 で +30、ステップ 0 → 8 (幅 34)。次の 7 で +34 * 15 / 8 = +63、ステップ 16
    check("adpcm: two nibbles move the level up", g_adpcm.level == 30 + 63 && g_adpcm.step == 16);
    check("adpcm: samples reach the ring", !g_adpcm.empty());

    // 出力側: たまっているぶんを読み終えたら、最後の値から 0 へ 1 ずつ戻る
    var guard_count = 0;
    while !g_adpcm.empty() && guard_count < 100000 { g_adpcm.next_sample(); guard_count += 1; }
    let held = g_adpcm.held_r;
    g_adpcm.next_sample();
    check("adpcm: with no data the output decays toward 0", g_adpcm.held_r == held - 1 || held == 0);

    // パン: bit 0 で右、bit 1 で左を切る。bit 2-3 が変わるとサンプリングの速さが変わる
    g_adpcm = X68kADPCM {};
    g_adpcm.set_pan(0x0B);
    check("adpcm: the reset pan keeps the default rate", g_adpcm.clock_rate == 187500);
    g_adpcm.set_pan(0x01);
    check("adpcm: pan bits 2-3 choose the divider", g_adpcm.clock_rate == 93750);
    g_adpcm.set_clock(4);
    check("adpcm: the OPM CT1 bit halves the clock", g_adpcm.clock_rate == 46875);
    g_adpcm.write(0xE92001, 2);
    g_adpcm.write(0xE92003, 0x07);
    let wr = g_adpcm.wr;
    check("adpcm: right muted, left kept", wr > 0 && g_adpcm.right[wr - 1] == 0 && g_adpcm.left[wr - 1] != 0);

    // DMA の要求: たまっている量が尽きる頃合いの回数だけ返す
    g_adpcm = X68kADPCM {};
    check("adpcm: a short time asks for nothing", g_adpcm.pre_update(10) == 0);
    check("adpcm: an empty buffer asks once per unit of time", g_adpcm.pre_update(2000) > 0);

    // 補間サンプルが prev..cur の範囲から逆方向へはみ出さないこと (全クロック比)
    g_adpcm = X68kADPCM {};
    g_adpcm.set_pan(0x00); // 1/1024 + 両側出力
    g_adpcm.set_clock(4);  // 4 MHz (3.9 kHz 相当)
    g_adpcm.write(0xE92001, 2);
    g_adpcm.write(0xE92003, 0x07); // low nibble +30, high nibble +4 -> level 0..34 (pcm 0..442)
    var mono_ok = true;
    var prev_s: i32 = -1;
    while !g_adpcm.empty() {
        let r, _ = g_adpcm.next_sample();
        let ri = r as i32;
        if ri < 0 || ri > 460 || ri < prev_s { mono_ok = false; }
        prev_s = ri;
    }
    check("adpcm: linear interpolation is monotone without overshoot", mono_ok);

    // DMAC Ch3 完了割り込み (adpcm_raise) が 1 回だけ上がること (二重発火しない)
    var d_adpcm = X68kDMAC {};
    d_adpcm.ch[3].ccr = DMA_CCR_INT;
    d_adpcm.ch[3].niv = 0x6A;
    d_adpcm.adpcm_raise();
    let v1 = d_adpcm.peek_irq();
    d_adpcm.ack_irq();
    let v2 = d_adpcm.peek_irq();
    check("adpcm: ch3 raises exactly one interrupt", v1 == 0x6A && v2 == -1 && d_adpcm.adpcm_vec == -1);
}

// YM2151 (x68k_opm)。fmgen と出力が一致することは別の突き合わせで確かめてあるので、
// ここでは表と、レジスタから見える振る舞いを見る。
var g_fm = X68kOPM {};

fn fm_write(reg: u8, val: u8) {
    g_fm.write_io(0, reg);
    g_fm.write_io(1, val);
}

fn test_opm() {
    g_fm.power_on();
    g_fm.machine_reset();
    // 表: ymfm 由来 (BSD-3-Clause) の対数正弦波テーブルと 2^(-x/256) べき乗テーブル
    check("opm: power table starts near 2^13", opm::POWER_TABLE[0] == 0x1FE8 && opm::POWER_TABLE[255] == 0x1000);
    check("opm: sine table", opm::SIN_TABLE[0] == 0x0859 && opm::SIN_TABLE[255] == 0x0000);
    // 16384 * 10^(-16 / 40)。fmgen の音量は 0.5 dB 単位で、-16 が px68k の既定の -8 dB
    check("opm: the default volume is -8 dB", g_fm.fmvolume == 6522);
    check("opm: idle status", g_fm.read_status() == 0 && !g_fm.irq);

    // 何も鳴っていなければ、渡したサンプルはそのまま
    var buf: i16[512] = [100; 512];
    g_fm.mix(buf[..]);
    check("opm: silence leaves the samples alone", buf[0] == 100 && buf[511] == 100);

    // チャンネル 0 に、OP4 だけを出すアルゴリズム 7 の音を作ってキーオンする
    fm_write(0x20, 0xC7);       // 左右とも、FB 0、アルゴリズム 7
    fm_write(0x28, 0x4A);       // KC: オクターブ 4、A
    fm_write(0x78, 0x00);       // OP4 (C2) の TL = 0 (最大)
    fm_write(0x98, 0x1F);       // AR 最大
    fm_write(0xF8, 0x0F);       // D1L 0、RR 最大
    fm_write(0x08, 0x40);       // チャンネル 0 の C2 をキーオン
    buf = [0; 512];
    g_fm.mix(buf[..]);
    var peak: i32 = 0;
    for v in buf { peak = max(peak, abs(v as i32)); }
    check("opm: a keyed-on voice makes sound", peak > 1000);
    check("opm: both sides get it", buf[100] == buf[101]);
    fm_write(0x20, 0x47);       // 右だけ (bit 6)
    buf = [0; 512];
    g_fm.mix(buf[..]);
    check("opm: pan to one side", buf[100] != 0 && buf[101] == 0);

    // タイマー A: 周期 1024 - 1023 = 1 単位。動かして、割り込みを許すと要求が立つ
    fm_write(0x10, 0xFF);
    fm_write(0x11, 0x03);
    fm_write(0x14, 0x05);       // タイマー A を動かし、満了でステータスを立てる
    g_fm.count2(1000);
    check("opm: timer A sets its status bit and raises the interrupt", (g_fm.read_status() & 1) != 0 && g_fm.irq);
    fm_write(0x14, 0x15);       // bit 4 でステータスを落とす
    check("opm: the status bit is cleared by register 0x14", (g_fm.read_status() & 1) == 0);

    g_fm.machine_reset();
    buf = [0; 512];
    g_fm.mix(buf[..]);
    check("opm: a reset silences every voice", buf[100] == 0 && g_fm.read_status() == 0);

    // ノイズチャンネル (ch7 OP4) はキーオフ減衰後に完全無音へ落ちること
    fm_write(0x0F, 0x9F);       // noise enable, max freq
    fm_write(0x27, 0xC7);       // ch7 both sides, alg 7
    fm_write(0x7F, 0x00);       // ch7 OP4 TL = 0
    fm_write(0x9F, 0x1F);       // AR max
    fm_write(0xFF, 0xFF);       // D1L 15, RR 15 (fastest release)
    fm_write(0x08, 0x47);       // key-on ch7 OP4
    buf = [0; 512];
    g_fm.mix(buf[..]);
    var n_peak: i32 = 0;
    for v in buf { n_peak = max(n_peak, abs(v as i32)); }
    check("opm: noise channel makes sound when keyed on", n_peak > 500);
    fm_write(0x08, 0x07);       // key-off ch7
    for _ in 20 {
        buf = [0; 512];
        g_fm.mix(buf[..]);
    }
    var tail_peak: i32 = 0;
    for v in buf { tail_peak = max(tail_peak, abs(v as i32)); }
    check("opm: noise channel decays to silence after key-off", tail_peak == 0);
}

// ファイルの書き出し (x68k_output)。値は各形式の仕様と、元の C の実装が書いたファイルで確かめた。
fn le32(b: u8[>..]&, at: i64) -> u32 {
    let lo: u32 = b[at];
    let b1: u32 = b[at + 1];
    let b2: u32 = b[at + 2];
    let b3: u32 = b[at + 3];
    return lo | (b1 << 8) | (b2 << 16) | (b3 << 24);
}

fn test_output() {
    // CRC-32 の標準の検査値と、PNG の IEND の CRC
    check("output: CRC-32 of 123456789", ~output::crc_update(0xFFFFFFFF, "123456789") == 0xCBF43926);
    check("output: CRC-32 of IEND", ~output::crc_update(0xFFFFFFFF, "IEND") == 0xAE426082);

    let px: u32[6] = [0xFF102030, 0xFF405060, 0xFF708090, 0xFFA0B0C0, 0xFFD0E0F0, 0xFF000000];
    var bmp: u8[>..] = [];
    output::bmp_bytes(px[..], 3, 2, bmp);
    check("output: BMP size and header", bmp.len == 54 + 24 && bmp[0] == 'B' && bmp[1] == 'M' && le32(bmp, 2) == 78 && le32(bmp, 10) == 54);
    check("output: BMP width and height", le32(bmp, 18) == 3 && le32(bmp, 22) == 2);
    // 下の行が先。画素は B, G, R, A の順
    check("output: BMP rows bottom up", bmp[54] == 0xC0 && bmp[55] == 0xB0 && bmp[56] == 0xA0 && bmp[54 + 12] == 0x30);

    var png: u8[>..] = [];
    output::png_bytes(px[..], 3, 2, png);
    check("output: PNG signature", png.len > 33 && png[0] == 137 && png[1] == 'P' && png[2] == 'N' && png[3] == 'G');
    check("output: PNG IHDR", png[12] == 'I' && png[15] == 'R' && png[19] == 3 && png[23] == 2 && png[24] == 8 && png[25] == 2);
    check("output: PNG ends with IEND", png[png.len - 8] == 'I' && png[png.len - 5] == 'D' && png[png.len - 1] == 0x82);

    let samples: i16[4] = [1, -1, 32767, -32768];
    var wav: u8[>..] = [];
    output::wav_bytes(samples[..], wav);
    check("output: WAV header", wav.len == 44 + 8 && wav[0] == 'R' && wav[8] == 'W' && le32(wav, 4) == 36 + 8 && le32(wav, 24) == 44100 && le32(wav, 40) == 8);
    check("output: WAV samples little endian", wav[44] == 1 && wav[45] == 0 && wav[46] == 0xFF && wav[47] == 0xFF && wav[50] == 0x00 && wav[51] == 0x80);

    output::capture_start();
    output::capture_push(samples[..]);
    output::capture_push(samples[..2]);
    let st = output::capture_status();
    check("output: capture counts stereo frames", st.active && st.frames == 3 && !st.truncated);
    let ok, frames, trunc, peak, silent = output::capture_stop("");
    check("output: stop without a path reports the take", ok && frames == 3 && !trunc && peak == 32768 && !silent);
    // 始め直すとサンプル数は 0 に戻る。1 サンプルも無ければ、元の C と同じくファイルを作らずに失敗する
    output::capture_start();
    let ok2, frames2, _, _, _ = output::capture_stop("never_written.wav");
    check("output: a path with no samples fails, as before", !ok2 && frames2 == 0);
}

// ウィンドウの設定 (x68k_config)。ファイルは読み書きせず、中身の解析と書き出しだけを見る。
fn test_config() {
    config::open(false);
    check("config: defaults", config::int_value(GUI_CLOCK) == 10 && config::int_value(GUI_SCALE) == 1 && config::int_value(GUI_WIDTH) == 768);
    let bios = config::path(GUI_BIOS);
    // Windows は C:\...\keropi、Linux は /.../keropi
    check("config: the default BIOS folder is absolute", bios.len > 7 && (bios[0] == '/' || bios[1] == ':')
        && bios[bios.len - 6..] == "keropi" && (bios[bios.len - 7] == '\\' || bios[bios.len - 7] == '/'));

    // 値の読み方は C の strtol と同じ
    check("config: a plain number", config::read_int("a=25\r\n", "a", 1) == 25);
    check("config: spaces before and after", config::read_int("a= +25 \t\r\n", "a", 1) == 25);
    check("config: junk after the number", config::read_int("a=25x\r\n", "a", 1) == 1);
    check("config: out of range", config::read_int("a=100001\r\n", "a", 1) == 1 && config::read_int("a=-1\r\n", "a", 1) == 1);
    check("config: blank means 0, empty means absent", config::read_int("a= \r\n", "a", 1) == 0 && config::read_int("a=\r\n", "a", 1) == 1);
    check("config: a key must be followed by =", config::read_int("ab=5\r\na=6\r\n", "a", 1) == 6);
    let v, found = config::ini_value("x=1\r\n\r\nfd0=C:\\a b\\c.xdf\n", "fd0");
    check("config: a path value runs to the end of the line", found && v == "C:\\a b\\c.xdf");

    // 範囲外の値は入らず、前の値が残る
    config::parse("[gui]\r\nversion=1\r\nclock_mhz=50\r\nscale=3\r\nscreen_width=512\r\nrun_ahead=2\r\nfd1=C:\\x\\y.d88\r\n");
    check("config: values in range are taken", config::int_value(GUI_CLOCK) == 50 && config::int_value(GUI_WIDTH) == 512
        && config::int_value(GUI_AHEAD) == 2);
    check("config: run_ahead stops at 4", config::set_int(GUI_AHEAD, 4) && !config::set_int(GUI_AHEAD, 5) && config::int_value(GUI_AHEAD) == 4);
    check("config: a scale of 3 is refused", config::int_value(GUI_SCALE) == 1);
    check("config: the CPU is 68000 until the menu picks another", config::int_value(GUI_CPU) == 68000);
    check("config: the CPU is 68000, 68030 or 68040", config::set_int(GUI_CPU, 68040) && !config::set_int(GUI_CPU, 68020) && config::int_value(GUI_CPU) == 68040);
    config::parse("[gui]\r\nversion=1\r\ncpu=68030\r\n");
    check("config: the CPU is read back", config::int_value(GUI_CPU) == 68030);
    check("config: the Mercury Unit is off until the menu attaches it", config::int_value(GUI_MERCURY) == 0 && !config::set_int(GUI_MERCURY, 2));
    config::parse("[gui]\r\nversion=1\r\nmercury=1\r\n");
    check("config: the Mercury Unit is read back", config::int_value(GUI_MERCURY) == 1);
    check("config: without iplrom30.dat the X68030 cannot be picked", !m30::rom30_files_ok("no-such-folder-for-rom30"));
    // 入れたパスはその絶対パスで持つ (Windows ではそのまま、Linux では作業フォルダの下の名前になる)
    var fd1_full: u8[781] = [0; 781];
    let fd1_len = c_full_path("C:\\x\\y.d88", fd1_full[0], 781);
    check("config: a path is kept", fd1_len > 0 && config::path(GUI_FD1) == fd1_full[..fd1_len]);
    config::parse("[gui]\r\nversion=2\r\nclock_mhz=16\r\n");
    check("config: another version is ignored", config::int_value(GUI_CLOCK) == 50);

    check("config: an empty path clears a drive, but not the BIOS folder", config::set_path(GUI_FD1, "") && config::path(GUI_FD1).len == 0 && !config::set_path(GUI_BIOS, ""));
    check("config: a path with a line break is refused", !config::set_path(GUI_FD0, "C:\\a\nb"));

    // UTF-8 として正しくないものだけを旧形式 (ANSI) とみなす
    check("config: valid UTF-8", config::utf8_valid("C:\\日本語\\x.xdf") && config::utf8_valid("abc"));
    let ansi: u8[4] = [0x93, 0xFA, 0x96, 0x7B];   // cp932 の「日本」
    check("config: ANSI bytes are not UTF-8", !config::utf8_valid(ansi[..]));
    let overlong: u8[2] = [0xC0, 0xAF];
    let surrogate: u8[3] = [0xED, 0xA0, 0x80];
    check("config: overlong forms and surrogates are not UTF-8", !config::utf8_valid(overlong[..]) && !config::utf8_valid(surrogate[..]));

    var text: u8[>..] = [];
    config::render(text);
    let clock_text, has_clock = config::ini_value(text, "clock_mhz");
    let fd1_text, has_fd1 = config::ini_value(text, "fd1");
    check("config: the file layout", text[..20] == "[gui]\r\nversion=1\r\ncl" && has_clock && clock_text == "50" && has_fd1 && fd1_text.len == 0);
    config::open(false);
}

// 先読みのフレーム数の自動調整 (x68k_ahead)。1 フレームは 18000 us とする。
// マウスの SCC: RTS を上げると 3 バイト (ボタン、X、Y) が来て、受信割り込みのベクタが出る。
fn test_scc_mouse() {
    var scc = X68kSCC {};
    // ポート B: WR3 受信可、WR1 受信ごとに割り込み。ポート A から WR2 ベクタ $50、WR9 MIE
    scc.write(0xE98001, 3); scc.write(0xE98001, 1);
    scc.write(0xE98001, 1); scc.write(0xE98001, 0x10);
    scc.write(0xE98005, 2); scc.write(0xE98005, 0x50);
    scc.write(0xE98005, 9); scc.write(0xE98005, 0x08);
    scc.move(5, -3);
    scc.set_buttons(true, false);
    check("no data before RTS", (scc.read(0xE98001) & 1) == 0);
    scc.write(0xE98001, 5); scc.write(0xE98001, 0x02);
    check("data after RTS rises", (scc.read(0xE98001) & 1) != 0);
    scc.int_check();
    check("receive interrupt requested", scc.irq);
    check("vector is WR2", scc.ack() == 0x50 && !scc.irq);
    check("first byte is the buttons", scc.read(0xE98003) == 1);
    check("then X", scc.read(0xE98003) == 5);
    check("then Y (two's complement)", scc.read(0xE98003) == 0xFD);
    check("all bytes read", (scc.read(0xE98001) & 1) == 0);
    // 大きく動いたら切り詰めて、はみ出しの印を立てる
    scc.write(0xE98001, 5); scc.write(0xE98001, 0x00);
    scc.move(300, -300);
    scc.write(0xE98001, 5); scc.write(0xE98001, 0x02);
    check("overflow flags", scc.read(0xE98003) == (1 | 0x10 | 0x80));
    check("X clamps to 127", scc.read(0xE98003) == 127);
    check("Y clamps to -128", scc.read(0xE98003) == 0x80);
}

fn test_ahead_pace() {
    let period: u64 = 18000;
    var p = AheadPace { frames: 4, .. };
    check("pace: in time keeps the menu value", ahead::pace(p, 4, 10000, period) == 4);
    check("pace: over 90% drops one at once", ahead::pace(p, 4, 17000, period) == 3 && ahead::pace(p, 4, 17000, period) == 2);
    check("pace: never below 0", ahead::pace(p, 0, 30000, period) == 0 && ahead::pace(p, 4, 30000, period) == 0);
    // 1 回 2000 us なら、0 → 1 は 4000 us で 7 割に収まる。60 フレーム続いてから増える
    var n: i32 = 0;
    for _ in 59 { n = ahead::pace(p, 4, 2000, period); }
    check("pace: does not climb at once", n == 0);
    check("pace: climbs after a calm second", ahead::pace(p, 4, 2000, period) == 1);
    // 1 回 4000 us: 2 回で 8000 (仕事)、3 回だと 12000 で 7 割 (12600) に収まる。4 回は 16000 で収まらない
    var q = AheadPace { frames: 1, .. };
    for _ in 60 { n = ahead::pace(q, 4, 8000, period); }
    check("pace: climbs while one more still fits", n == 2);
    for _ in 200 { n = ahead::pace(q, 4, 12000, period); }
    check("pace: stops where one more would not fit", n == 2);
    check("pace: a lower menu value caps it", ahead::pace(q, 1, 1000, period) == 1);
    var r = AheadPace { frames: 0, .. };
    for _ in 30 { ahead::pace(r, 4, 2000, period); }
    ahead::pace(r, 4, 9000, period);   // 増やすと間に合わない 1 フレームで数え直し
    for _ in 59 { n = ahead::pace(r, 4, 2000, period); }
    check("pace: a slow frame restarts the wait", n == 0);
}

// ブレークポイントとウォッチポイントの表 (x68k_break) と、MMU からの知らせ。
fn test_breakpoints() {
    fresh();
    brk::clear();
    g_break_hit = BreakHit {};
    let a = brk::add(BREAK_WRITE, 0x3002, 2);
    let b = brk::add(BREAK_READ, 0x3010, 1);
    check("break: ids count up from where they were", a > 0 && b == a + 1);
    check("break: a watchpoint turns the memory hook on", g_break_watch_on && !g_break_exec_on);
    g_mmu.write32(0x3000, 0x11223344);
    check("break: a long write over the range hits on its first byte", g_break_hit.pending && g_break_hit.id == a
        && g_break_hit.address == 0x3002 && g_break_hit.value == 0x33 && g_break_hit.is_write);
    check("break: the whole access is kept for the ARCL report", g_break_hit.access_address == 0x3000
        && g_break_hit.access_size == 4 && g_break_hit.access_value == 0x11223344);
    g_break_hit = BreakHit {};
    g_mmu.read32(0x3000);
    check("break: a read does not trip a write watchpoint", !g_break_hit.pending);
    g_mmu.read8(0x3010);
    check("break: a read watchpoint", g_break_hit.pending && g_break_hit.id == b && !g_break_hit.is_write);
    g_break_hit = BreakHit {};
    g_break_fetching = true;
    g_mmu.read16(0x3010);
    g_break_fetching = false;
    check("break: instruction fetches are not counted", !g_break_hit.pending);
    check("break: remove takes the id", brk::remove(a) && !brk::remove(a));
    let c = brk::add(BREAK_EXEC, 0x4000, 4);
    check("break: an exec range", brk::exec_hit(0x4002) && g_break_hit.id == c && !brk::exec_hit(0x4004));
    brk::clear();
    check("break: clear turns both hooks off", !g_break_watch_on && !g_break_exec_on);
    for _ in BREAK_MAX { brk::add(BREAK_EXEC, 0, 1); }
    check("break: the table holds eight", brk::add(BREAK_EXEC, 0, 1) < 0);
    brk::clear();
    g_break_hit = BreakHit {};
}

// Olivia: 画面座標の三角形と線、Z バッファ、点の変換、ステートの往復
fn test_olivia() {
    fresh();
    n3d::reset();
    var fb: u32[4096] = [0xFF000000; 4096];          // 64 x 64
    n3d::flush(fb[..], 64, 64);                      // 画面の大きさを覚えさせる (描画矩形は全面)
    // プリミティブ 2 つ: 手前 (深度 0x8000) の赤い三角形と、奥 (0x4000) の青い四角形
    let prims: u16[24] = [0x0003, 0xF800, 0x00FF, 0x8000, 10, 50, 10, 0, 10, 10, 50, 0,
                          0x0004, 0x001F, 0x00FF, 0x4000, 0, 63, 63, 0, 0, 0, 63, 63];
    for i in 24 { g_mmu.write16(0x6000 + (i as u32) * 2, prims[i]); }
    g_mmu.write32(0xEB5004, 0x6000);
    g_mmu.write16(0xEB5008, 2);
    g_mmu.write16(0xEB503E, 0x07E0);                  // 消去色 (緑)
    g_mmu.write8(0xEB5000, 0x40);                     // CLEAR
    g_mmu.write8(0xEB5000, 0x32);                     // DRAW_PRIMS
    check("olivia: commands report OK", g_mmu.read16(0xEB5002) == 1);
    check("olivia: the command register reads back as NOP", g_mmu.read8(0xEB5000) == 0);
    n3d::flush(fb[..], 64, 64);
    check_eq("olivia: the near triangle wins the depth test", fb[20 * 64 + 20], 0xFFFF0000);
    check_eq("olivia: the far quad fills elsewhere", fb[60 * 64 + 60], 0xFF0000FF);
    check("olivia: poly count after the flush", g_mmu.read32(0xEB5044) == 2 && g_mmu.read32(0xEB5048) > 0);
    // 点の変換: 単位行列、投影中心 (128,128)、焦点 1.0、near 1.0 で (64, 0, 2) は x = 128 + 32
    g_mmu.write32(0x6100, 64 << 16);
    g_mmu.write32(0x6104, 0);
    g_mmu.write32(0x6108, 2 << 16);
    g_mmu.write32(0xEB5004, 0x6100);
    g_mmu.write32(0xEB5058, 0x6200);
    g_mmu.write16(0xEB5008, 1);
    g_mmu.write8(0xEB5000, 0x20);
    check("olivia: XFORM_POINTS projects through the view matrix", g_mmu.read16(0x6200) == 160 && g_mmu.read16(0x6202) == 128
        && g_mmu.read16(0x6204) != 0);
    g_mmu.write8(0xEB5000, 0x77);
    check("olivia: an unknown command is a bad argument", g_mmu.read16(0xEB5002) == 4);
    // 時刻: CLOCK で TIME_US に写す。読み出し専用は書けない
    n3d::tick(16000000);
    g_mmu.write8(0xEB5000, 0x43);
    check("olivia: CLOCK latches the emulated time", g_mmu.read32(0xEB505C) == 16000);
    g_mmu.write32(0xEB505C, 0);
    check("olivia: TIME_US is read only", g_mmu.read32(0xEB505C) == 16000);
    var saved: u8[>..] = [];
    n3d::save_into(saved);
    n3d::reset();
    check("olivia: reset forgets the time", g_mmu.read32(0xEB505C) == 0);
    check("olivia: a damaged state is refused", !n3d::load_from(saved[..saved.len - 1], false));
    check("olivia: the state loads back", n3d::load_from(saved[..], true) && g_mmu.read32(0xEB505C) == 16000);
    n3d::reset();
}

// Sylvia: CPU のバス経由で作成・転送・描画し、フレーム末の描画とステートの往復を確かめる
fn test_sylvia() {
    fresh();
    syl::reset();
    // 4x2 の絵: 赤、透明 (0x0001)、緑、青 / 白 x4
    let pix: u16[8] = [0xF800, 0x0001, 0x07E0, 0x001F, 0xFFFF, 0xFFFF, 0xFFFF, 0xFFFF];
    for i in 8 { g_mmu.write16(0x5000 + (i as u32) * 2, pix[i]); }
    g_mmu.write8(0xEB7002, 9);                       // SPRITE_ID
    g_mmu.write32(0xEB701C, 0x00040002);              // 4 x 2
    g_mmu.write16(0xEB7020, 0x0001);                  // 透明色
    g_mmu.write8(0xEB7000, 0x01);
    check("sylvia: create sets STATUS bit0", g_mmu.read8(0xEB702C) == 1);
    check("sylvia: control bits clear themselves", g_mmu.read8(0xEB7000) == 0);
    g_mmu.write32(0xEB7018, 0x00500000);              // DATA_ADDR は 24 bit ($005000)
    g_mmu.write8(0xEB7000, 0x04);
    g_mmu.write32(0xEB7004, 0x00030001);              // x 3, y 1
    g_mmu.write8(0xEB7012, 0x04);                     // 描く
    g_mmu.write8(0xEB7014, 0xFF);
    g_mmu.write8(0xEB7000, 0x08);
    var fb: u32[64] = [0xFF000000; 64];               // 8 x 8
    syl::flush(fb[..], 8, 8);
    check_eq("sylvia: red widens to full red", fb[1 * 8 + 3], 0xFFFF0000);
    check_eq("sylvia: green widens to full green", fb[1 * 8 + 5], 0xFF00FF00);
    check_eq("sylvia: blue widens to full blue", fb[1 * 8 + 6], 0xFF0000FF);
    check_eq("sylvia: white on the second row", fb[2 * 8 + 3], 0xFFFFFFFF);
    check("sylvia: the transparent key is skipped", fb[1 * 8 + 4] == 0xFF000000);
    fb = [0xFF000000; 64];
    syl::flush(fb[..], 8, 8);
    check("sylvia: without PRESENT the queue empties at the flush", fb[1 * 8 + 3] == 0xFF000000);
    // 加算合成、半透明
    g_mmu.write8(0xEB7014, 0x80);
    g_mmu.write8(0xEB702A, 1);
    g_mmu.write8(0xEB7000, 0x08);
    g_mmu.write8(0xEB7000, 0x40);                     // 確定
    fb = [0xFF102030; 64];
    syl::flush(fb[..], 8, 8);
    let once = fb[1 * 8 + 3];
    check("sylvia: additive blend at half alpha", once != 0xFF102030 && once != 0xFFFF0000);
    fb = [0xFF102030; 64];
    syl::flush(fb[..], 8, 8);
    check("sylvia: the presented frame is drawn again", fb[1 * 8 + 3] == once);
    var saved: u8[>..] = [];
    syl::save_into(saved);
    g_mmu.write8(0xEB7000, 0x10);
    check("sylvia: clear all drops the slot", g_mmu.read8(0xEB702C) == 0 && !syl::in_use());
    check("sylvia: a damaged state is refused", !syl::load_from(saved[..saved.len - 1], false));
    check("sylvia: the state loads back", syl::load_from(saved[..], true));
    fb = [0xFF102030; 64];
    syl::flush(fb[..], 8, 8);
    check("sylvia: the loaded state draws the same", fb[1 * 8 + 3] == once);
    syl::reset();
}

// ch2 で RAM の $5000 から $ECC080 へワードを count 個送る (OCR の要求は 2 = 外部の要求)
fn mercury_dma(count: u16) {
    g_mmu.dmac.write(0xE84084, 0x08);    // DCR: 16 ビットのポート
    g_mmu.dmac.write(0xE84085, 0x12);    // OCR: メモリから機器へ、ワード、外部の要求
    g_mmu.dmac.write(0xE84086, 0x04);    // SCR: MAR だけ進める
    g_mmu.dmac.write(0xE8408A, ((count >> 8) & 0xFF) as u8);
    g_mmu.dmac.write(0xE8408B, (count & 0xFF) as u8);
    g_mmu.dmac.write(0xE8408D, 0x00);
    g_mmu.dmac.write(0xE8408E, 0x50);
    g_mmu.dmac.write(0xE8408F, 0x00);
    g_mmu.dmac.write(0xE84095, 0xEC);
    g_mmu.dmac.write(0xE84096, 0xC0);
    g_mmu.dmac.write(0xE84097, 0x80);
    g_mmu.dmac.write(0xE84087, 0x80);    // CCR: 開始
}

fn mercury_fm(reg: u8, val: u8) {
    g_mmu.write8(0xECC0C1, reg);
    g_mmu.write8(0xECC0C3, val);
}

// X68030 のバス (m30_bus): バスエラー、拡張 RAM、閉じた TVRAM、ROM の写し、SASI / SCSI の空き。
// ---- X68030 の内蔵 SCSI (SPC) ----

fn spc_wr(s: Spc030&, reg: i32, v: u8) { spc::write(s, (0xE96021 + 2 * reg) as! u32, v); }
fn spc_rd(s: Spc030&, reg: i32) -> u8 { return spc::read(s, (0xE96021 + 2 * reg) as! u32); }

// 選んでからプログラム転送で CDB を送る。
fn spc_command(s: Spc030&, cdb: const u8[:]) {
    spc_wr(s, 11, 0x01);                          // TEMP: ID 0
    spc_wr(s, 12, 0); spc_wr(s, 13, 2); spc_wr(s, 14, 0x58);
    spc_wr(s, 2, 0x20);                           // Select
    spc_wr(s, 4, 0xFF);
    spc_wr(s, 8, 2);                              // 相: コマンド
    spc_wr(s, 12, 0); spc_wr(s, 13, 0); spc_wr(s, 14, cdb.len as! u8);
    spc_wr(s, 2, 0x84);                           // Transfer (プログラム転送)
    for b in cdb { spc_wr(s, 10, b); }
    spc_wr(s, 4, 0xFF);
}

fn spc_xfer(s: Spc030&, phase: u8, n: u32) {
    spc_wr(s, 8, phase);
    spc_wr(s, 12, (n >> 16) as! u8); spc_wr(s, 13, (n >> 8) as! u8); spc_wr(s, 14, n as! u8);
    spc_wr(s, 2, 0x84);
}

// 状態とメッセージを受け取る。状態を返す。
fn spc_finish(s: Spc030&) -> u8 {
    spc_wr(s, 4, 0xFF);
    spc_xfer(s, 3, 1);
    let st = spc_rd(s, 10);
    spc_wr(s, 4, 0xFF);
    spc_xfer(s, 7, 1);
    spc_rd(s, 10);
    spc_wr(s, 4, 0xFF);
    return st;
}

fn test_spc030() {
    var none: u8[>..] = [];
    var hdd: u8[>..] = [];
    hdd.resize(4 * 512, 0);
    for i in 512 { hdd[512 + i] = ((i * 7 + 3) & 255) as! u8; }
    var ds = DiskState {};
    disk::restore(ds, none[..], none[..], hdd[..]);
    var s = Spc030 {};
    spc_wr(s, 0, 7);                              // BDID
    spc_wr(s, 1, 0x01);                           // 割り込みを許す

    // いない ID を選ぶと TIMEOUT と割り込み
    spc_wr(s, 11, 0x04);
    spc_wr(s, 2, 0x20);
    check("spc: selecting a missing target times out", (spc_rd(s, 4) & 0x04) != 0 && s.irq_pending);
    s.irq_pending = false;
    spc_wr(s, 4, 0xFF);
    check("spc: clearing INTS drops the line", !s.irq_line && (spc_rd(s, 6) & 0x80) == 0);

    // ID 0 を選ぶと Command Complete
    spc_wr(s, 11, 0x01);
    spc_wr(s, 2, 0x20);
    check("spc: selecting the disk completes", spc_rd(s, 4) == 0x10 && s.irq_pending && (spc_rd(s, 5) & 0x08) != 0);
    spc_wr(s, 2, 0x00);                           // Bus Release
    spc_wr(s, 4, 0xFF);

    // READ(6) LBA 1
    spc_command(s, [0x08 as u8, 0, 0, 1, 1, 0]);
    check("spc: READ(6) goes to data in", (spc_rd(s, 5) & 0x07) == 1);
    spc_xfer(s, 1, 512);
    var same = true;
    for i in 512 { if spc_rd(s, 10) != ((i * 7 + 3) & 255) as! u8 { same = false; } }
    check("spc: READ(6) reads the sector", same && (spc_rd(s, 4) & 0x10) != 0);
    check("spc: READ(6) status good", spc_finish(s) == 0 && (spc_rd(s, 5) & 0x08) == 0);

    // WRITE(10) LBA 2 をプログラム転送で
    spc_command(s, [0x2A as u8, 0, 0, 0, 0, 2, 0, 0, 1, 0]);
    spc_xfer(s, 0, 512);
    for i in 512 { spc_wr(s, 10, (255 - (i & 255)) as! u8); }
    check("spc: WRITE(10) status good", spc_finish(s) == 0);
    check("spc: WRITE(10) reaches the image", disk::hdd_byte(1024) == 255 && disk::hdd_byte(1024 + 511) == 0 && disk::hdd_byte(1536) == 0);

    // READ CAPACITY: 最後のブロックは 3
    spc_command(s, [0x25 as u8, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    spc_xfer(s, 1, 8);
    var cap: u8[8] = [0; 8];
    for i in 8 { cap[i] = spc_rd(s, 10); }
    check("spc: READ CAPACITY", cap[3] == 3 && cap[6] == 2 && spc_finish(s) == 0);

    // 知らないコマンドは CHECK CONDITION、REQUEST SENSE で ILLEGAL REQUEST
    spc_command(s, [0x3F as u8, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
    check("spc: an unknown command checks", spc_finish(s) == 2);
    spc_command(s, [0x03 as u8, 0, 0, 0, 18, 0]);
    spc_xfer(s, 1, 18);
    var sense: u8[18] = [0; 18];
    for i in 18 { sense[i] = spc_rd(s, 10); }
    check("spc: sense says illegal request", sense[0] == 0x70 && sense[2] == 0x05 && sense[12] == 0x20 && spc_finish(s) == 0);

    // DMA 転送: DMAC が運べる間は dma_ready
    spc_command(s, [0x08 as u8, 0, 0, 1, 1, 0]);
    spc_wr(s, 8, 1);
    spc_wr(s, 12, 0); spc_wr(s, 13, 2); spc_wr(s, 14, 0);
    check("spc: not ready before the transfer", !spc::dma_ready(s));
    spc_wr(s, 2, 0x80);                           // Transfer (DMA)
    check("spc: ready during a DMA transfer", spc::dma_ready(s));
    for i in 512 { spc_rd(s, 10); }
    check("spc: not ready after the last byte", !spc::dma_ready(s) && (spc_rd(s, 4) & 0x10) != 0);
    check("spc: DMA read status good", spc_finish(s) == 0);

    // SCTL のリセット
    spc_wr(s, 1, 0x80);
    check("spc: reset clears INTS", spc_rd(s, 4) == 0 && (spc_rd(s, 5) & 0x08) == 0);
    disk::hdd_eject();
}

fn test_m30_bus() {
    fresh();
    let m .= g_mmu;
    m30::bus_clear_fault(m);
    let limit = x68k_ram_limit() as! u32;
    check("m30 bus: RAM reads back", { m30::bus_w32(m, 0x1000, 0x11223344); m30::bus_r32(m, 0x1000) == 0x11223344 });
    m30::bus_r8(m, limit);
    check("m30 bus: past the RAM size is a bus error", m30::bus_fault(m) && !m30::bus_fault_aerr(m) && m30::bus_fault_addr(m) == limit);
    check_eq("m30 bus: after a failure, reads give 0", m30::bus_r32(m, 0x1000), 0);
    m30::bus_clear_fault(m);
    m30::bus_r8(m, 0xE9C001);
    check("m30 bus: an I/O port is no bus error", !m30::bus_fault(m));

    g_m30_ext_on = false;
    m30::bus_w32(m, 0x01001000, 0x55667788);
    check_eq("m30 bus: without --ext-mem, $01001000 is RAM $001000", m30::bus_r32(m, 0x1000), 0x55667788);
    g_m30_ext_on = true;
    m30::bus_w32(m, 0x01001000, 0x99AABBCC);
    check("m30 bus: --ext-mem has its own RAM at $01000000", m30::bus_r32(m, 0x01001000) == 0x99AABBCC && m30::bus_r32(m, 0x1000) == 0x55667788);
    g_m30_ext_on = false;

    // 060turbo のローカルメモリ ($10000000、29 ビットの番地で見る)
    m30_local_setup(16);
    m30::bus_w32(m, 0x10000100, 0xCAFEF00D);
    m30::bus_w16(m, 0x10FFFFFE, 0x4E71);
    m30::bus_w8(m, 0x10000105, 0x5A);
    check("060turbo: local memory reads back at $10000000", m30::bus_r32(m, 0x10000100) == 0xCAFEF00D
        && m30::bus_r16(m, 0x10FFFFFE) == 0x4E71 && m30::bus_r8(m, 0x10000105) == 0x5A && !m30::bus_fault(m));
    check("060turbo: $30000100 is the same local memory (29-bit address)", m30::bus_r32(m, 0x30000100) == 0xCAFEF00D);
    check("060turbo: a long word that straddles the end of local memory goes byte by byte",
        { m30::bus_w16(m, 0x10FFFFFE, 0x1234); m30::bus_r16(m, 0x10FFFFFE) == 0x1234 });
    check("060turbo: local memory does not touch main RAM", m30::bus_r32(m, 0x100) != 0xCAFEF00D);
    m30_local_setup(32);
    check("060turbo: 32 MB of local memory reaches $11FFFFFC and starts cleared",
        { m30::bus_w32(m, 0x11FFFFFC, 0x01020304); m30::bus_r32(m, 0x11FFFFFC) == 0x01020304 && m30::bus_r32(m, 0x10000100) == 0 });
    m30_local_setup(0);
    check("060turbo: without the board $10000100 is not local memory", !g_m30_local_on && g_m30_local_mem.len == 0);
    m30::bus_clear_fault(m);

    m.crtc_regs[CRTC_R21_LO] = 0;
    m30::bus_w16(m, 0xE00000, 0x1234);
    check("m30 bus: closed TVRAM drops the write without a fault", !m30::bus_fault(m) && m.tvram[0] == 0 && m30::bus_r16(m, 0xE00000) == 0);
    m.crtc_regs[CRTC_R21_LO] = 0xF0;
    m30::bus_w16(m, 0xE00000, 0x1234);
    check_eq("m30 bus: open TVRAM takes the write", m30::bus_r16(m, 0xE00000), 0x1234);
    m.crtc_regs[CRTC_R21_LO] = 0;
    m30::bus_w8(m, 0xCBC, 0x10);
    m30::bus_r8(m, 0xE00000);
    check("m30 bus: closed TVRAM during the IPL text setup is an address error", m30::bus_fault_aerr(m) && m30::bus_fault_addr(m) == 0xE00000);
    m30::bus_clear_fault(m);
    m30::bus_w8(m, 0xCBC, 0);

    var mirror_ok = true;
    for k: u32 in 64 { if m30::bus_r8(m, 0xFA0000 + k) != x68k_ipl_read(0x10000 + (k as! i32)) { mirror_ok = false; } }
    check("m30 bus: $FA0000 mirrors the IPL ROM at $FF0000", mirror_ok);
    m.machine030 = true;
    check("m30 bus: no SASI at $E96000", m30::bus_r8(m, 0xE96001) == 0 && m30::bus_r8(m, 0xE96003) == 0xFF);
    check("m30 bus: the SCSI controller answers at $E96021", m30::bus_r8(m, 0xE96021) == 0x80 && m30::bus_r8(m, 0xE9602B) == 0 && !m30::bus_fault(m));
    m30::bus_r8(m, 0xE96020);
    check("m30 bus: the even byte of an I/O port is a bus error", m30::bus_fault(m) && m30::bus_fault_addr(m) == 0xE96020);
    m30::bus_clear_fault(m);
    check("m30 bus: a word read of an I/O port reaches the odd byte only", m30::bus_r16(m, 0xE96020) == 0xFF80 && !m30::bus_fault(m));
    m.machine030 = false;
    m30::bus_r8(m, 0xEA0044);
    check("m30 bus: no external SCSI ROM (a bus error)", m30::bus_fault(m) && !m30::bus_fault_aerr(m) && m30::bus_fault_addr(m) == 0xEA0044);
    m30::bus_clear_fault(m);
    m30::bus_r8(m, 0xEAFA09);
    check("m30 bus: no MIDI board at $EAFA00 (a bus error, like XEiJ)", m30::bus_fault(m) && m30::bus_fault_addr(m) == 0xEAFA09);
    m30::bus_clear_fault(m);
    m30::bus_w8(m, 0xEC0000, 0);
    check("m30 bus: a write to an empty I/O address is a bus error", m30::bus_fault(m) && m30::bus_fault_write(m));
    m30::bus_clear_fault(m);
    m30::bus_r8(m, 0xEAFF81);
    check("m30 bus: the area set port is no bus error", !m30::bus_fault(m));
    m30::bus_clear_fault(m);
    check("m30 bus: the CPU type port reads $DC", { m.sysport_cputype = 0xDC; m30::bus_r8(m, 0xE8E00B) == 0xDC });
    m.sysport_cputype = 0xFF;
}

// 68040 (--cpu 68040) の FPU: Musashi の FPU と同じ動き。細かな照合は tools/m30 の照合プログラムで行う。
fn test_m40_fpu() {
    fresh();
    let m .= g_mmu;
    m30::bus_clear_fault(m);
    m30::select_cpu(true);
    var c = Cpu30 {};
    c.sr = 0x2700;
    c.a[7] = 0x8000;
    c.pc = 0x2000;
    c.a[0] = 0x3000;
    // FMOVECR #$32 (1.0),FP0 / FADD.X FP0,FP0 / FMOVE.L FP0,D0 / FSQRT.X FP0,FP1 / FMOVE.P FP0,(A0){#2} / FBEQ.W
    let code: u32[] = [0xF200, 0x5C32, 0xF200, 0x0022, 0xF200, 0x6000, 0xF200, 0x0084, 0xF210, 0x6C02, 0xF281, 0x0010];
    for i in code.len { m30::bus_w16(m, 0x2000 + 2 * (i as! u32), code[i]); }
    for i in 3 { m30::step(c, m); }
    check_eq("m40 fpu: 1.0 + 1.0 stored as a long is 2", c.d[0], 2);
    m30::step(c, m);
    check("m40 fpu: FSQRT of 2.0 is the extended sqrt(2)", c.fp_hi[1] == 0x3FFF && c.fp_lo[1] == 0xB504F333F9DE6484);
    m30::step(c, m);
    check("m40 fpu: FMOVE.P writes 2.E+00 as packed decimal",
        m30::bus_r32(m, 0x3000) == 0x00000002 && m30::bus_r32(m, 0x3004) == 0 && m30::bus_r32(m, 0x3008) == 0);
    let pc = c.pc;
    m30::step(c, m);
    check_eq("m40 fpu: FBEQ is not taken for a nonzero result", c.pc, pc + 4);
    c.pc = 0x2000;
    m30::bus_w16(m, 0x2000, 0xF000);   // 68040 に PMOVE はない: F ライン例外
    m30::bus_w32(m, 0x2C, 0x4000);
    m30::step(c, m);
    check_eq("m40 fpu: an unhandled coprocessor op takes the F-line vector", c.pc, 0x4000);
    m30::select_cpu(false);
}

// 68060 (--cpu 68060、FPU なし、MMU なし)。細かい動きは tools/m30 の照合道具で windows_x68k_mcp の
// Musashi の 68060 と比べてある。ここでは主な違いだけを確かめる。
fn m60_run(c: Cpu30&, words: u32[:]) {
    let m .= g_mmu;
    for i in words.len { m30::bus_w16(m, 0x2000 + 2 * (i as! u32), words[i]); }
    c.pc = 0x2000;
    c.a[7] = 0x8000;
    c.sr = 0x2700;
    m30::step(c, m);
}

fn test_m60() {
    fresh();
    let m .= g_mmu;
    m30::bus_clear_fault(m);
    m30::select_model(2);
    var c = Cpu30 {};
    m30::reset60(c);
    m30::bus_w32(m, 0x2C, 0x4000);        // F ライン
    m30::bus_w32(m, 0x18, 0x4100);        // CHK
    m30::bus_w32(m, 0xF4, 0x4200);        // 61: 未実装の整数命令
    m30::bus_w32(m, 0x10, 0x4300);        // 不当命令
    m60_run(c, [0x4E7A, 0x0808]);          // MOVEC PCR,D0
    check_eq("m60: MOVEC reads PCR (68060, revision 1, no FPU)", c.d[0], 0x04310102);
    m60_run(c, [0x4E7A, 0x0803]);          // MOVEC MSP,D0
    check_eq("m60: there is no MSP (illegal instruction)", c.pc, 0x4300);
    c.a[1] = 0x3000;
    m60_run(c, [0x0349, 0x0010]);          // MOVEP.L $10(A1),D1
    check("m60: MOVEP is an unimplemented integer instruction (vector 61, format 0)",
        c.pc == 0x4200 && c.a[7] == 0x8000 - 8 && m30::bus_r16(m, 0x8000 - 2) == 0x00F4 && m30::bus_r32(m, 0x8000 - 6) == 0x2000);
    m60_run(c, [0x4C01, 0x0401]);          // MULU.L D1,D1:D0 (64 ビットの積)
    check_eq("m60: MULU.L with a 64-bit product is unimplemented", c.pc, 0x4200);
    c.d[1] = 7; c.d[0] = 3;
    m60_run(c, [0x4C01, 0x0000]);          // MULU.L D1,D0
    check_eq("m60: MULU.L with a 32-bit product runs", c.d[0], 21);
    m60_run(c, [0xF280, 0x0000]);          // FNOP
    check("m60: an FPU op without an FPU takes vector 11 with a format 4 frame",
        c.pc == 0x4000 && c.a[7] == 0x8000 - 16 && m30::bus_r16(m, 0x8000 - 10) == 0x402C && c.fpiar == 0x2000);
    c.d[2] = 100; c.d[3] = 50;
    m60_run(c, [0x4583]);                  // CHK.W D3,D2 (範囲の外)
    check_eq("m60: CHK out of range takes vector 6", c.pc, 0x4100);
    c.d[2] = 5;
    m30::bus_w16(m, 0x2000, 0x4583);
    c.pc = 0x2000; c.a[7] = 0x8000; c.sr = 0x270F;   // N Z V C が立っている
    m30::step(c, m);
    check_eq("m60: CHK in range clears N and leaves Z, V, C", c.sr & 0x0F, 0x07);
    // 保存した状態には 68060 の記録が入り、ほかの CPU の機械には戻せない
    g_mpu060 = true;
    m30::g_s60.pcr = m30::pcr_write(m30::PCR_RESET, 1);
    var nat: u8[>..] = [];
    state::native_save(nat);
    m30::g_s60.pcr = 0;
    check("m60: the state keeps PCR", state::native_load(nat[..], true) && m30::g_s60.pcr == 0x04310103);
    g_mpu060 = false;
    check("m60: a 68060 state does not load on another CPU", !state::native_load(nat[..], false));
    m30::select_model(0);
}

// 68060 のサイクル数は MC68060 User's Manual (M68060UM/AD Rev. 1) の第 10 章の表の値 (命令 1 つずつ、
// キャッシュは当たる、分岐キャッシュの予測なし)。
fn m60_cyc(c: Cpu30&, sr: u32, words: u32[:]) -> u32 {
    let m .= g_mmu;
    for i in words.len { m30::bus_w16(m, 0x2000 + 2 * (i as! u32), words[i]); }
    c.pc = 0x2000;
    c.a[7] = 0x8000;
    c.sr = sr;
    return m30::step(c, m) as! u32;
}

// 060turbo の FPU (m60_fpu.goose)。演算は Musashi060 の fpu060_helper (SOFTFLOAT_68K) と合わせてある。
fn test_m60_fpu() {
    fresh();
    let m .= g_mmu;
    m30::bus_clear_fault(m);
    m30::select_model(3);
    var c = Cpu30 {};
    m30::reset60(c);
    for v in 64 { m30::bus_w32(m, (v as! u32) * 4, 0x4000); }
    m30::bus_w32(m, 55 * 4, 0x4400);      // 未対応のデータ型
    m60_run(c, [0x4E7A, 0x0808]);          // MOVEC PCR,D0
    check_eq("m60 fpu: PCR reads 68060 revision 0 with the FPU on", c.d[0], 0x04300100);
    m60_run(c, [0xF23C, 0x4000, 0x0000, 0x0003]);   // FMOVE.L #3,FP0
    m60_run(c, [0xF23C, 0x4080, 0x0000, 0x0002]);   // FMOVE.L #2,FP1
    check("m60 fpu: FMOVE.L #3,FP0 loads 3.0", c.fp_hi[0] == 0x4000 && c.fp_lo[0] == 0xC000000000000000);
    let cyc_add = m60_cyc(c, 0x2700, [0xF200, 0x0422]);   // FADD.X FP1,FP0
    check("m60 fpu: FADD.X FP1,FP0 gives 5.0", c.fp_hi[0] == 0x4001 && c.fp_lo[0] == 0xA000000000000000);
    check_eq("m60 fpu: FADD FPn is 3 cycles (table 10-25)", cyc_add, 3);
    m60_run(c, [0xF201, 0x6000]);          // FMOVE.L FP0,D1
    check_eq("m60 fpu: FMOVE.L FP0,D1 stores 5", c.d[1], 5);
    m60_run(c, [0xF23C, 0x4100, 0x0000, 0x0000]);   // FMOVE.L #0,FP2
    let cyc_div = m60_cyc(c, 0x2700, [0xF200, 0x0820]);   // FDIV.X FP2,FP0
    check("m60 fpu: 5 / 0 is +infinity with a zero mantissa and DZ set",
        c.fp_hi[0] == 0x7FFF && c.fp_lo[0] == 0 && (c.fpsr & 0x0400) != 0 && (c.fpsr & 0x02000000) != 0);
    check_eq("m60 fpu: FDIV FPn is 37 cycles (table 10-25)", cyc_div, 37);
    m60_run(c, [0xF23C, 0x4100, 0x0000, 0x0010]);   // FMOVE.L #16,FP2
    let cyc_sqrt = m60_cyc(c, 0x2700, [0xF200, 0x0904]);   // FSQRT.X FP2,FP2
    check("m60 fpu: FSQRT 16 is 4", c.fp_hi[2] == 0x4001 && c.fp_lo[2] == 0x8000000000000000);
    check_eq("m60 fpu: FSQRT FPn is 68 cycles (table 10-25)", cyc_sqrt, 68);
    m60_run(c, [0xF23C, 0x4580, 0x0000, 0x0001]);   // FMOVE.S #(denormal),FP3
    check_eq("m60 fpu: a denormal single operand takes vector 55", c.pc, 0x4400);
    // 状態の記録に FPU の状態 (FSAVE のフレームの種類) が入り、戻せる
    var d: u8[>..] = [];
    m30::save60(d);
    check_eq("m60 fpu: the 68060 record is 44 bytes with the FPU state", d.len as! u32, 44);
    let frame = m30::g_f60.frame;
    m30::g_f60.frame = 0;
    check("m60 fpu: the record loads back", m30::load60(d[..], true) && m30::g_f60.frame == frame && frame != 0);
    // 060turbo の MMU: $00xxxxxx は透過変換、$40000000 は表で $3000 へ、$40001000 は書き込み禁止
    m30::reset60(c);
    let p .= m30::g_pm;
    p.itt0 = 0x0000C000; p.dtt0 = 0x0000C000;
    p.urp = 0x10000; p.srp40 = 0x10000;
    m30::bus_w32(m, 0x10000 + 0x20 * 4, 0x10200 | 2);
    m30::bus_w32(m, 0x10200, 0x10400 | 2);
    m30::bus_w32(m, 0x10400, 0x3000 | 1);
    m30::bus_w32(m, 0x10404, 0x4000 | 1 | 4);
    m30::bus_w32(m, 0x3000, 0x12345678);
    m30::bus_w32(m, 0x08, 0x4500);        // アクセスエラー
    p.tc = 0x8000;
    m30::atc60_flush_all(true);
    m60_run(c, [0x2239, 0x4000, 0x0000]);          // MOVE.L $40000000,D1
    check_eq("m60 mmu: a read through the page tables finds the physical page", c.d[1], 0x12345678);
    check("m60 mmu: the page descriptor gets its used bit", (m30::bus_r32(m, 0x10400) & 8) != 0);
    m60_run(c, [0x23C1, 0x4000, 0x1000]);          // MOVE.L D1,$40001000
    check("m60 mmu: a write to a write-protected page takes vector 2 with a format 4 frame",
        c.pc == 0x4500 && c.a[7] == 0x8000 - 16 && m30::bus_r16(m, 0x8000 - 10) == 0x4008 && m30::bus_r32(m, 0x8000 - 8) == 0x40001000
        && (m30::bus_r32(m, 0x8000 - 4) & 0x00800080) == 0x00800080 && m30::bus_r32(m, 0x8000 - 14) == 0x2000);
    m60_run(c, [0xF5C9]);                          // PLPAR (A1)
    c.a[1] = 0x40000010;
    m60_run(c, [0xF5C9]);
    check_eq("m60 mmu: PLPAR gives the physical address", c.a[1], 0x3010);
    p.tc = 0;
    m30::atc60_flush_all(true);
    m30::select_model(0);
}

fn test_m60_cycles() {
    fresh();
    let m .= g_mmu;
    m30::bus_clear_fault(m);
    m30::select_model(2);
    var c = Cpu30 {};
    m30::reset60(c);
    for v in 64 { m30::bus_w32(m, (v as! u32) * 4, 0x4000); }
    c.a[0] = 0x3000; c.a[1] = 0x3100; c.d[1] = 3;
    check_eq("m60 cycles: NOP is 9 (table 10-24)", m60_cyc(c, 0x2700, [0x4E71]), 9);
    check_eq("m60 cycles: MOVE.L D0,D1 is 1 (table 10-7)", m60_cyc(c, 0x2700, [0x2200]), 1);
    c.a[0] = 0x3000; c.a[1] = 0x3100;
    check_eq("m60 cycles: MOVE.L (A0),(A1) is 2", m60_cyc(c, 0x2700, [0x2290]), 2);
    check_eq("m60 cycles: MOVE.L #imm,(d16,A1) is 2", m60_cyc(c, 0x2700, [0x237C, 0, 1, 8]), 2);
    check_eq("m60 cycles: ADD.L D0,D1 is 1 (table 10-9)", m60_cyc(c, 0x2700, [0xD280]), 1);
    check_eq("m60 cycles: MULU.W D0,D1 is 2", m60_cyc(c, 0x2700, [0xC2C0]), 2);
    c.d[0] = 100; c.d[1] = 7;
    check_eq("m60 cycles: DIVU.L D1,D0 is 38", m60_cyc(c, 0x2700, [0x4C41, 0x0000]), 38);
    check_eq("m60 cycles: BNE.S not taken is 1 (table 10-17)", m60_cyc(c, 0x2704, [0x6604]), 1);
    check_eq("m60 cycles: BNE.S forward taken is 7", m60_cyc(c, 0x2700, [0x6604]), 7);
    check_eq("m60 cycles: BNE.S backward taken is 3", m60_cyc(c, 0x2700, [0x66FC]), 3);
    c.d[0] = 2;
    check_eq("m60 cycles: DBF looping is 3", m60_cyc(c, 0x2700, [0x51C8, 0xFFFE]), 3);
    c.d[0] = 0;
    check_eq("m60 cycles: DBF falling through is 7", m60_cyc(c, 0x2700, [0x51C8, 0xFFFE]), 7);
    c.a[0] = 0x3000;
    check_eq("m60 cycles: MOVEM.L (A0)+,D0-D3 is n = 4 (table 10-20)", m60_cyc(c, 0x2700, [0x4CD8, 0x000F]), 4);
    c.a[0] = 0x3000;
    check_eq("m60 cycles: MOVEM.L D0-D3,(d8,A0,D0.W) is 1 + n", m60_cyc(c, 0x2700, [0x48F0, 0x000F, 0x0000]), 5);
    check_eq("m60 cycles: MOVEC D0,VBR is 12 (table 10-24)", m60_cyc(c, 0x2700, [0x4E7B, 0x0801]), 12);
    check_eq("m60 cycles: MOVEC CACR,D0 is 14", m60_cyc(c, 0x2700, [0x4E7A, 0x0002]), 14);
    m30::bus_w32(m, 0x8000, 0x2100);
    check_eq("m60 cycles: RTS is 7 (table 10-19)", m60_cyc(c, 0x2700, [0x4E75]), 7);
    c.a[0] = 0x3000; c.d[0] = 0;
    check_eq("m60 cycles: LEA (d8,A0,D0.W),A1 is 1 (table 10-20)", m60_cyc(c, 0x2700, [0x43F0, 0x0000]), 1);
    check_eq("m60 cycles: a full-format index adds 1 (table 10-5)", m60_cyc(c, 0x2700, [0x43F0, 0x0110]), 2);
    check_eq("m60 cycles: memory indirect adds 3", m60_cyc(c, 0x2700, [0x43F0, 0x0111]), 4);
    check_eq("m60 cycles: JSR (A0) is 5 (table 10-18)", m60_cyc(c, 0x2700, [0x4E90]), 5);
    check_eq("m60 cycles: JMP (xxx).W is 3", m60_cyc(c, 0x2700, [0x4EF8, 0x2100]), 3);
    check_eq("m60 cycles: ORI #x,SR is 5 (table 10-22)", m60_cyc(c, 0x2700, [0x007C, 0x0700]), 5);
    check_eq("m60 cycles: MOVE #x,SR is 12", m60_cyc(c, 0x2700, [0x46FC, 0x2700]), 12);
    check_eq("m60 cycles: BFEXTU D0{0:8},D1 is 6 (table 10-16)", m60_cyc(c, 0x2700, [0xE9C0, 0x1008]), 6);
    c.a[0] = 0x3000;
    check_eq("m60 cycles: BFEXTU over 5 bytes is 8", m60_cyc(c, 0x2700, [0xE9D0, 0x1100]), 8);
    check_eq("m60 cycles: ILLEGAL takes 19 (table 10-26)", m60_cyc(c, 0x2700, [0x4AFC]), 19);
    check_eq("m60 cycles: TRAP #0 takes 19", m60_cyc(c, 0x2700, [0x4E40]), 19);
    c.a[1] = 0x3000;
    check_eq("m60 cycles: an unimplemented integer instruction takes 19", m60_cyc(c, 0x2700, [0x0349, 0x0010]), 19);
    c.d[2] = 100; c.d[3] = 50;
    check_eq("m60 cycles: CHK out of range takes 20", m60_cyc(c, 0x2700, [0x4583]), 20);
    check_eq("m60 cycles: RESET is 520 (table 10-24)", m60_cyc(c, 0x2700, [0x4E70]), 520);
    m30::select_model(0);
}

// X68030 の 68030 は MC68EC030 で FPU なし (XEiJ の -copro0=0 と同じ): FPU とほかのコプロセッサの命令は
// F ライン例外、PMOVE で MMU のレジスタに書いても変わらず、読むと 0。
fn test_m30_ec030() {
    fresh();
    let m .= g_mmu;
    m30::bus_clear_fault(m);
    m30::select_cpu(false);
    var c = Cpu30 {};
    c.sr = 0x2700;
    c.a[7] = 0x8000;
    c.a[0] = 0x3000;
    m30::bus_w32(m, 0x2C, 0x4000);
    c.pc = 0x2000;
    m30::bus_w16(m, 0x2000, 0xF280); m30::bus_w16(m, 0x2002, 0x0000);   // FNOP
    m30::step(c, m);
    check_eq("m30 ec030: an FPU op takes the F-line vector (no FPU)", c.pc, 0x4000);
    c.pc = 0x2000; c.a[7] = 0x8000;
    m30::bus_w16(m, 0x2000, 0xF600); m30::bus_w16(m, 0x2002, 0x0000);   // コプロセッサ ID 3
    m30::step(c, m);
    check_eq("m30 ec030: coprocessor ID 3 takes the F-line vector", c.pc, 0x4000);
    c.pc = 0x2000; c.a[7] = 0x8000;
    m30::bus_w32(m, 0x3000, 0x82C07760);
    m30::bus_w16(m, 0x2000, 0xF010); m30::bus_w16(m, 0x2002, 0x4000);   // PMOVE (A0),TC
    m30::bus_w16(m, 0x2004, 0xF010); m30::bus_w16(m, 0x2006, 0x4200);   // PMOVE TC,(A0)
    m30::step(c, m);
    check("m30 ec030: PMOVE to TC turns on no translation", c.pc == 0x2004 && !m30::mmu_on());
    m30::step(c, m);
    check("m30 ec030: PMOVE from TC reads 0", c.pc == 0x2008 && m30::bus_r32(m, 0x3000) == 0);
}

fn test_mercury() {
    fresh();
    mcry::set_enabled(false);
    mcry::power_on();
    check("mercury: absent by default ($ECC0A1 is a bus error)", g_mmu.bus_error8(0xECC0A1, false));
    mercury_dma(2);
    dmabus::exec_ch2(g_mmu);
    check_eq("mercury: absent, ch2 waits for the request", g_mmu.dmac.ch[2].mtc, 2);

    fresh();
    mcry::set_enabled(true);
    mcry::power_on();
    check("mercury: present, $ECC000-$ECDFFF answers", !g_mmu.bus_error8(0xECC0A1, false) && !g_mmu.bus_error8(0xECDFFF, true)
        && g_mmu.bus_error8(0xECE000, false));
    check_eq("mercury: the status port looks idle", g_mmu.read8(0xECC0A1), 0x0F);
    g_mmu.write8(0xECC0B1, 0x40);
    check_eq("mercury: the vector reads back", g_mmu.read8(0xECC0B1), 0x40);
    check_eq("mercury: YMF288 status starts clear", g_mmu.read8(0xECC0C1), 0);
    g_mmu.write8(0xECC0C1, 0xFF);
    check_eq("mercury: YMF288 reports OPNA mode before $20", g_mmu.read8(0xECC0C3), 1);
    let a = g_mmu.read8(0xECC090);
    let b = g_mmu.read8(0xECC090);
    check("mercury: $ECC090 alternates the left / right bit", (a ^ b) == 0x08);
    let c0 = g_mmu.dmac.read(0xE84080) & 1;
    let c1 = g_mmu.dmac.read(0xE84080) & 1;
    check("mercury: ch2 CSR bit0 toggles while idle", c0 != c1);

    // $ECC091 の周波数: PCM8PP.X が各周波数で書く値
    g_mmu.write8(0xECC091, 0xAF);
    g_mmu.write16(0xECC080, 0x1000);
    g_mmu.write16(0xECC080, 0x1000);
    check_eq("mercury: $AF is 44.1 kHz stereo, one frame is one sample", mcry::pending_count() as u32, 1);
    var drain: i16[2] = [0; 2];
    mcry::pcm_add(drain[..], 0);
    g_mmu.write8(0xECC091, 0x2F);
    for _ in 2 { g_mmu.write16(0xECC080, 0x1000); }
    check_eq("mercury: $2F is 22.05 kHz stereo, one frame is two samples", mcry::pending_count() as u32, 2);
    for _ in 2 { mcry::pcm_add(drain[..], 0); }

    // モノラル、22.05 kHz: 1 語で 44.1 kHz の 2 サンプルになる
    g_mmu.write8(0xECC091, 0x2D);
    g_mmu.write16(0xECC080, 0x4000);
    var buf: i16[8] = [0; 8];
    for i in 4 { mcry::pcm_add(buf[..], i); }
    check("mercury: a mono word plays twice at the default volume", buf[0] == 9741 && buf[1] == 9741 && buf[2] == 9741 && buf[3] == 9741);
    check("mercury: the last value holds after the data runs out", buf[4] == 9741 && buf[7] == 9741);

    // DMA ch2 (外部の要求): Mercury Unit があれば残りを一度に送る
    x68k_ram_write16(0x5000, 0xD120);
    x68k_ram_write16(0x5002, 0xD120);
    x68k_ram_write16(0x5004, 0x1000);
    mercury_dma(3);
    dmabus::exec_ch2(g_mmu);
    check("mercury: ch2 sends nothing before the unit has played", g_mmu.dmac.ch[2].mtc == 3 && (g_mmu.dmac.ch[2].csr & 0x08) != 0);
    for _ in 3 {
        mcry::dma_clock(454); // 22.05 kHz モノラルの 1 語ぶん
        dmabus::exec_ch2(g_mmu);
    }
    check("mercury: ch2 sends the block at the rate of the unit", g_mmu.dmac.ch[2].mtc == 0 && (g_mmu.dmac.ch[2].csr & 0x80) != 0);
    check_eq("mercury: three words queue six samples", mcry::pending_count() as u32, 6);
    var saved: u8[>..] = [];
    mcry::save_into(saved);
    buf = [0; 8];
    for i in 4 { mcry::pcm_add(buf[..], i); }
    check("mercury: a negative word", buf[0] == -7135 && buf[3] == -7135);
    check("mercury: the state loads back", mcry::load_from(saved[..], true) && mcry::pending_count() == 6);
    buf = [0; 8];
    for i in 4 { mcry::pcm_add(buf[..], i); }
    check("mercury: the loaded queue plays the same", buf[0] == -7135);
    mcry::set_enabled(false);
    check("mercury: a state with the unit does not load without it", !mcry::load_from(saved[..], false));
    mcry::set_enabled(true);

    // 終わったチャネルに次のブロックを予約すると、タイミングエラーになる
    g_mmu.dmac.ack_irq();
    g_mmu.dmac.write(0xE840A7, 0x69);
    g_mmu.dmac.write(0xE84080, 0xFF);
    g_mmu.dmac.write(0xE84087, 0x48);
    check("dmac: CNT on a channel that has ended is a timing error",
        g_mmu.dmac.read(0xE84081) == 0x02 && (g_mmu.dmac.ch[2].csr & 0x98) == 0x90 && (g_mmu.dmac.ch[2].ccr & 0x40) == 0);
    check("dmac: the timing error asks with the error vector", g_mmu.dmac.peek_irq() == 0x69);
    g_mmu.dmac.ack_irq();
    g_mmu.dmac.write(0xE84080, 0xFF);
    mercury_dma(3);
    g_mmu.dmac.write(0xE84087, 0x48);
    check("dmac: CNT on a running channel books the next block",
        (g_mmu.dmac.ch[2].ccr & 0x40) != 0 && (g_mmu.dmac.ch[2].csr & 0x10) == 0);
    g_mmu.dmac.write(0xE84087, 0x10);
    g_mmu.dmac.write(0xE84080, 0xFF);
    g_mmu.dmac.ack_irq();

    // YMF288 のタイマ A で割り込み (レベル 4)
    mercury_fm(0x24, 0xFF);
    mercury_fm(0x25, 0x03);
    mercury_fm(0x27, 0x05);
    check("mercury: no interrupt before the timer runs out", !mcry::irq_pending());
    for _ in 4 { mcry::timer(635); }
    check("mercury: timer A raises the interrupt", mcry::irq_pending());
    check_eq("mercury: the interrupt uses the written vector", mcry::ack_irq() as u32, 0x40);
    check_eq("mercury: the timer A flag shows in the status", g_mmu.read8(0xECC0C1), 1);
    mcry::set_enabled(false);
    mcry::power_on();
}

// 画面の合成 (x68k_ppu) の高速化が前と同じ結果になるか。テキスト面の 1 ライン、
// パレットの変換の控え、重ね合わせの順を、前の書き方 (ここに写した) と比べる。
var g_ppu = X68kPPU {};
var g_rng: u32 = 12345;

// xorshift32: the planes of TVRAM lie 0x20000 apart, where a plain LCG repeats its low bits.
fn ppu_rand() -> u32 {
    g_rng ^= g_rng << 13;
    g_rng ^= g_rng >> 17;
    g_rng ^= g_rng << 5;
    return g_rng;
}

// 前の render_text_line の 1 ドットずつの書き方。
fn ref_text_dot(mmu: M68kMMU&, sx: i32, row_off: i64, x: i32, pal: u32[16]&) -> u32 {
    let tx = (sx + x) & 1023;
    let byte_off = row_off + ((tx >> 3));
    let bit_shift = (7 - (tx & 7)) as u8;
    let p0 = (mmu.tvram[byte_off] >> bit_shift) & 1;
    let p1 = (mmu.tvram[byte_off + 0x20000] >> bit_shift) & 1;
    let p2 = (mmu.tvram[byte_off + 0x40000] >> bit_shift) & 1;
    let p3 = (mmu.tvram[byte_off + 0x60000] >> bit_shift) & 1;
    let idx = (p0 | (p1 << 1) | (p2 << 2) | (p3 << 3)) as i64;
    return if idx != 0 { pal[idx] } else { 0 };
}

fn test_ppu_line() {
    g_mmu.init();
    var bad_text = 0;
    var bad_pal = 0;
    var bad_fb = 0;
    for round in 60 {
        // 乱数の VRAM (ところどころ 0 の並び)、パレット、スクロール、幅、優先順位、コントラスト。
        for i in 0x80000 {
            let r = ppu_rand();
            g_mmu.tvram[i] = if (r & 0x300) == 0 { 0 } else { (r & 0xFF) as u8 };
            let q = ppu_rand();
            g_mmu.gvram[i] = if (q & 0x300) == 0 { 0 } else { (q & 0xFF) as u8 };
        }
        let changes = if round == 0 { 1024 } else { (ppu_rand() % 40) as i32 };
        for _ in changes {
            g_mmu.pal[(ppu_rand() % 1024) as i64] = (ppu_rand() & 0xFF) as u8;
        }
        g_mmu.sysport_contrast = if (round % 7) == 3 { (ppu_rand() % 16) as u8 } else { 15 };
        let sx = (ppu_rand() % 1024) as i32;
        g_mmu.crtc_regs[0x14] = ((sx >> 8) & 3) as u8;
        g_mmu.crtc_regs[0x15] = (sx & 0xFF) as u8;
        let sy_scroll = (ppu_rand() % 1024) as i32;
        g_mmu.crtc_regs[0x16] = ((sy_scroll >> 8) & 3) as u8;
        g_mmu.crtc_regs[0x17] = (sy_scroll & 0xFF) as u8;
        g_mmu.vcreg[0x100] = (ppu_rand() & 0x3F) as u8;            // GR/TX/SP の優先順位 (同じ値もある)
        g_mmu.vcreg[0x201] = 0x20 | (ppu_rand() & 0x1F) as u8;     // テキストは出す、グラフィックは乱数
        g_mmu.vcreg[1] = (ppu_rand() & 3) as u8;
        let widths: i32[4] = [768, 512, 256, 259];
        g_ppu.screen_w = widths[round % 4];
        g_ppu.screen_h = 512;
        let width = g_ppu.screen_w;
        let contrast = g_mmu.sysport_contrast & 15;
        for line in 4 {
            let sy = ((ppu_rand() % 512) as i32);
            g_ppu.draw_line(g_mmu, sy);
            // パレット: 控えがいまのパレットとコントラストの変換と同じか
            for i in 512 {
                let raw = ((g_mmu.pal[i * 2] as u16) << 8) | (g_mmu.pal[i * 2 + 1]);
                if g_ppu.pal_argb[i] != ppu::x68k_color_to_argb(raw, contrast) { bad_pal++; }
            }
            // テキスト面: 前の 1 ドットずつの書き方と同じか
            var tpal: u32[16] = [0; 16];
            for k in 16 {
                let raw = ((g_mmu.pal[0x200 + k * 2] as u16) << 8) | (g_mmu.pal[0x200 + k * 2 + 1]);
                tpal[k] = ppu::x68k_color_to_argb(raw, contrast);
            }
            let ty = (sy + sy_scroll) & 1023;
            for x in width {
                if g_ppu.txt_line[x] != ref_text_dot(g_mmu, sx, (ty as i64) * 128, x, tpal) { bad_text++; }
            }
            // 重ね合わせ: 前の「優先順位 3 から 0、同じ順位なら GR, TX, SP」の書き方と同じか
            let pri_reg = g_mmu.vcreg[0x100];
            let p_sp = ((pri_reg >> 4) & 3) as i32;
            let p_tx = ((pri_reg >> 2) & 3) as i32;
            let p_gr = (pri_reg & 3) as i32;
            let raw_bg = ((g_mmu.pal[0x200] as u16) << 8) | (g_mmu.pal[0x201]);
            let bg_color = ppu::x68k_color_to_argb(raw_bg, contrast) | 0xFF000000;
            for x in width {
                var pix: u32 = bg_color;
                var pr: i32 = 3;
                while pr >= 0 {
                    if p_gr == pr && g_ppu.grp_line[x] != 0 { pix = g_ppu.grp_line[x]; }
                    if p_tx == pr && g_ppu.txt_line[x] != 0 { pix = g_ppu.txt_line[x]; }
                    if p_sp == pr && g_ppu.sp_line[x] != 0 { pix = g_ppu.sp_line[x]; }
                    pr -= 1;
                }
                if g_ppu.fb[(sy as i64) * (width) + x] != pix { bad_fb++; }
            }
        }
    }
    check_eq("ppu: palette cache equals the conversion", bad_pal as u32, 0);
    check_eq("ppu: text line equals dot by dot", bad_text as u32, 0);
    check_eq("ppu: layer order equals the old loop", bad_fb as u32, 0);
    g_mmu.init();
}

fn main() {
    test_flag_helpers();
    test_conditions();
    test_arithmetic();
    test_shifts_and_unary();
    test_control_and_memory();
    test_short_branch_refresh();
    test_adpcm_dma_steal();
    test_exceptions();
    test_input();
    test_fdc_tables();
    test_peek();
    test_dmac();
    test_rtc();
    test_scc_mouse();
    test_disasm();
    test_state_file();
    test_disk_paths();
    test_disk_xdf();
    test_disk_dim();
    test_disk_d88();
    test_disk_hdd_and_media();
    test_io_latches();
    test_sram_ram_size();
    test_crtc_mirror_bus_error();
    test_mcp_args();
    test_launch_args();
    test_adpcm();
    test_opm();
    test_output();
    test_config();
    test_ahead_pace();
    test_breakpoints();
    test_sylvia();
    test_olivia();
    test_mercury();
    test_m30_bus();
    test_m40_fpu();
    test_m60();
    test_m60_cycles();
    test_m60_fpu();
    test_m30_ec030();
    test_spc030();
    test_ppu_line();
    print(g_checks - g_failures, " / ", g_checks, " checks passed");
    if g_failures > 0 { exit(1); }
}
