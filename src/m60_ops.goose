// MC68060 (--cpu 68060) の、68030 / 68040 と違うところ。命令表の差分は m60_tables.goose。
//
// 68040 のコア (m30_*.goose) に、68060 で違う命令と例外を足したもの。動きは windows_x68k_mcp の
// Musashi の 68060 の拡張 (m68k060.h、m68k060_fpu.h、m68kops.c / m68kcpu.h の 68060 の分岐) に合わせ、
// tools/m30 の照合道具で 1 命令ずつ比べた。その拡張は Hatari (newcpu_common.c、fpp.c) と MC68060 User's
// Manual (MC68060UM) と照らし合わせて書かれたもので、GPL-2.0-or-later。
//
// 今の範囲は「普通の 68060」: FPU を持たない (PCR の DFP が立つ) か FPU を切った状態で、MMU は使わない
// (TC の E を立てても番地を変換しない)。未実装の整数命令 (MOVEP、CAS2、CHK2 / CMP2、64 ビットの
// MULx.L / DIVx.L、境界をまたぐ CAS) は例外 61 へ行き、OS のソフトウェア (ISP、060turbo.sys など) が
// 代わりに実行する。FPU の命令は FPU なしの例外 (フォーマット 4、ベクタ 11) になる。

import std;
import .m30_bus;
import .m30_cpu;
import .m30_mmu;
import .m60_mmu;
import .m30_ops;
namespace m30;

let PCR_RESET: u32 = 0x04310102;   // FPU なしの 68060 (0x0431)、版 1、DFP (FPU なし)
let PCR_TURBO: u32 = 0x04300100;   // FPU ありの 68060 (060turbo)

// 68060 だけが持つ状態。Cpu30 の形 (保存した状態のファイルの形) を変えないように、別に持つ。
// 保存した状態には x68k_state.goose の native の 4 つ目の記録として入る (68060 のときだけ)。
struct State60 {
    pcr: u32 = 0x04310102,   // PCR_RESET
    buscr: u32 = 0,
    exc_pend: i32 = 0,       // 例外の直後: 1 は入ったところ、2 は処理の最初の命令を実行中 (その間は割り込みを受けない)
    trace: bool = false,     // T1 のトレース: この命令が終わったらトレース例外
    xc: i32 = 0,             // この命令で実行してから分かったサイクル数 (MC68060UM の表の注)。保存しない
    exc_v: i32 = -1,         // この命令で例外を起こしたときのベクタ。保存しない
}
var g_s60 = State60 {};

let STATE60_MAGIC: u32 = 0x36303630;   // "6060"

// 保存した状態に入れる 68060 のレジスタ (16 バイト)。
fn save60(out: u8[>..]&) {
    // 3 語目: ビット 0-1 は保留の例外、ビット 2 はトレース、ビット 3 は 060turbo (FPU と MMU あり) の記録
    for v in [STATE60_MAGIC, g_s60.pcr, g_s60.buscr, ((g_s60.exc_pend & 3) as! u32) | (if g_s60.trace { 4 } else { 0 }) | (if g_mmu60 { 8 } else { 0 })] {
        out.push((v >> 24) as! u8); out.push((v >> 16) as! u8); out.push((v >> 8) as! u8); out.push(v as! u8);
    }
    // FPU (060turbo) の状態。FPU なしの 68060 でも同じ長さで書く
    let f = g_f60;
    for v in [f.frame as! u32, f.pend as! u32, if f.pend_dt { 1 } else { 0 }, f.fs0, f.fs1, f.fs2, f.latch] {
        out.push((v >> 24) as! u8); out.push((v >> 16) as! u8); out.push((v >> 8) as! u8); out.push(v as! u8);
    }
}

fn word60(d: const u8[:], k: i64) -> u32 {
    var v: u32 = 0;
    for i in 4 { v = (v << 8) | d[4 * k + i]; }
    return v;
}

// 正しい記録なら true。apply のときだけ g_s60 を置き換える。
fn load60(d: const u8[:], apply: bool) -> bool {
    // 16 バイトは FPU の状態を持たない古い記録 (FPU は NULL に戻す)、44 バイトは FPU の状態つき
    if (d.len != 16 && d.len != 44) || word60(d, 0) != STATE60_MAGIC || (word60(d, 3) & ~15) != 0 { return false; }
    if ((word60(d, 3) & 8) != 0) != g_mmu60 { return false; }   // 060turbo と普通の 68060 の記録は取り違えない
    if d.len == 44 && (word60(d, 4) > 2 || word60(d, 6) > 1 || word60(d, 10) > 7 || word60(d, 5) > 255) { return false; }
    if apply {
        g_s60.pcr = word60(d, 1);
        g_s60.buscr = word60(d, 2);
        g_s60.exc_pend = (word60(d, 3) & 3) as! i32;
        g_s60.trace = (word60(d, 3) & 4) != 0;
        g_f60 = Fpu60 {};
        g_atc60 = Atc60 {};   // ATC は記録しない (読み込んだら空から)
        if d.len == 44 {
            g_f60.frame = word60(d, 4) as! i32;
            g_f60.pend = word60(d, 5) as! i32;
            g_f60.pend_dt = word60(d, 6) != 0;
            g_f60.fs0 = word60(d, 7);
            g_f60.fs1 = word60(d, 8);
            g_f60.fs2 = word60(d, 9);
            g_f60.latch = word60(d, 10);
        }
    }
    return true;
}

// 1 命令 (68060)。step と同じ流れに、例外の直後の割り込み待ちと T1 のトレースを足したもの。
fn step60(c: Cpu30&, m: M68kMMU&) -> i32 {
    c.ppc = c.pc;
    c.cyc = 0;
    c.fault_seen = false;
    for i in 8 { c.save_d[i] = c.d[i]; c.save_a[i] = c.a[i]; }
    c.save_sr = c.sr;
    for i in 3 { c.save_sp[i] = c.sp[i]; }
    if g_s60.exc_pend != 0 { g_s60.exc_pend = 2; }
    g_s60.trace = (c.sr & 0x8000) != 0;
    g_s60.xc = 0;
    g_s60.exc_v = -1;
    bus_begin(m, is_super(c));
    if (c.pc & 1) != 0 {
        let r = address_error(c, m);
        if bus_fault(m) { return bus_fault_exception(c, m); }   // 060turbo: フレームを積む書き込みが MMU で失敗した
        return r;
    }
    let op: i32 = fetch16(c, m) as! i32;
    if !bus_fault(m) { c.ir = op; }
    if g_mmu60 { g_rmw60 = g_rmwtab60[op] as i32; }
    dispatch60(c, m, op);
    if bus_fault(m) { return bus_fault_exception(c, m); }
    // サイクル数は MC68060UM の表から (tools/m30/gen_m60_cycles.py と下の flow60)。Musashi の c.cyc は使わない。
    var used = if g_s60.exc_v >= 0 { exc_cycles(g_s60.exc_v) } else { op_cycles(op) + g_s60.xc + flow60(c, op) };
    if g_s60.exc_pend == 2 { g_s60.exc_pend = 0; }
    if g_s60.trace {
        used += trace60(c, m);
        if bus_fault(m) { return bus_fault_exception(c, m); }   // 060turbo: トレースのフレームが MMU で失敗した
    }
    return used;
}

// 実行してから分かる分岐のサイクル数 (MC68060UM 表 10-17、分岐キャッシュの予測なしの列)。
//   Bcc: 表の値は不成立の 1。成立は前方 7、後方 3。DBcc: 表の値は 0。分岐 3、抜けると 8 (DBF は 7)。
// 実機は分岐キャッシュが当たると 0-2 になる (ループの 2 回目から) ので、ここは多めに出る。
fn flow60(c: Cpu30&, op: i32) -> i32 {
    if (op & 0xF000) == 0x6000 && (op & 0x0E00) != 0 {
        let d8 = op & 0xFF;
        let len: u32 = if d8 == 0 { 4 } else if d8 == 0xFF { 6 } else { 2 };
        if c.pc == c.ppc + len { return 0; }
        return if c.pc < c.ppc + 2 { 2 } else { 6 };
    }
    if (op & 0xF0F8) == 0x50C8 {
        if c.pc != c.ppc + 4 { return 3; }
        return if (op & 0x0F00) == 0x0100 { 7 } else { 8 };
    }
    return 0;
}

// 例外の処理のサイクル数 (MC68060UM 表 10-26)。例外を起こした命令の時間も含む。
fn exc60_cycles(v: i32) -> i32 {
    if v <= 1 { return 45; }
    if v == EXC_ZERO_DIVIDE || v == EXC_CHK { return 20; }
    if v == EXC_FORMAT_ERROR { return 23; }
    if v >= 24 && v < 32 { return 23; }   // 割り込み (オートベクタ、スプリアス)
    if v == 48 { return 21; }             // FP の BSUN
    if v >= 64 { return 23; }             // 割り込み (ベクタ番号をもらう)
    return 19;
}

// 割り込みを受け付けられるか (68060 は例外の処理の最初の命令が終わるまで待つ)。
inline fn irq_ok60() -> bool { return g_s60.exc_pend == 0; }

// T1 のトレース例外 (フォーマット 2)。ベクタを読んでからフレームを積む。STOP も解く。
fn trace60(c: Cpu30&, m: M68kMMU&) -> i32 {
    let sr = init_exception(c);
    let target = rd32(c, m, ((EXC_TRACE as! u32) << 2) + c.vbr);
    frame2(c, m, sr, EXC_TRACE);
    c.pc = target;
    c.stopped = false;
    return exc_cycles(EXC_TRACE);
}

// リセットのときの 68060 のレジスタ。
fn reset60(c: Cpu30&) {
    g_s60 = State60 {};
    if g_m60fpu { g_s60.pcr = PCR_TURBO; }   // FPU あり: 68060 (0x0430)、版 1、DFP = 0
    g_f60 = Fpu60 {};
    c.cacr = 0;
    c.caar = 0;
    c.sfc = 0;
    c.dfc = 0;
    c.fpcr = 0;
    c.fpsr = 0;
    c.fpiar = 0;
    let p .= g_pm;
    p.tc = 0; p.urp = 0; p.srp40 = 0; p.itt0 = 0; p.itt1 = 0; p.dtt0 = 0; p.dtt1 = 0;
    p.enabled = false;
    g_atc60 = Atc60 {};
}

// 未実装の整数命令 (ベクタ 61、フォーマット 0、命令の先頭の PC)。読んだオペランドはそのまま、
// 実効アドレスで動かしたアドレスレジスタは命令の前に戻す (MC68060UM C.2.2)。
fn unimpl_int(c: Cpu30&, m: M68kMMU&) {
    for i in 8 { c.a[i] = c.save_a[i]; }
    let sr = init_exception(c);
    frame0(c, m, c.ppc, sr, EXC_UNIMP_INTEGER);
    jump_vector(c, m, EXC_UNIMP_INTEGER);
    charge_exception(c, EXC_UNIMP_INTEGER);
}

fn x_unimpl60(c: Cpu30&, m: M68kMMU&, op: i32) { unimpl_int(c, m); }

// HALT (4AC8): デバッグ用の命令。スーパーバイザなら止まる。PULSE (4ACC) は何もしない (端子はつながっていない)。
fn x_halt60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    c.halted = true;
}
fn x_pulse60(c: Cpu30&, m: M68kMMU&, op: i32) {}

// CHK: 68060 は N だけを決め、Z、V、C は変えない。
fn x_chk60(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size: i32 = if (op & 0x80) != 0 { 2 } else { 4 };
    let src: i64 = if size == 2 { sext(c.d[rx(op)], 2) as! i32 } else { c.d[rx(op)] as! i32 };
    let bv = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let bound: i64 = if size == 2 { sext(bv, 2) as! i32 } else { bv as! i32 };
    c.sr &= ~M30_SR_N;
    if src >= 0 && src <= bound { return; }
    put(c, M30_SR_N, src < 0);
    exception_trap(c, m, EXC_CHK);
}

// CAS: 境界をまたぐワード / ロングは未実装 (読んだあとで例外)。比べて違ったときも読んだ値を書き戻す。
fn x_cas60(c: Cpu30&, m: M68kMMU&, op: i32) {
    let s = (op >> 9) & 3;
    let size: i32 = if s == 1 { 1 } else if s == 2 { 2 } else { 4 };
    let w = fetch16(c, m);
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), size);
    let dest = rd(c, m, ea, size);
    if (size == 2 && (ea & 1) != 0) || (size == 4 && (ea & 3) != 0) { unimpl_int(c, m); return; }
    let dc: i32 = (w & 7) as! i32;
    let cmpv = c.d[dc] & msk(size);
    flags_sub(c, size, cmpv, dest, dest - cmpv, false);
    if (c.sr & M30_SR_Z) == 0 {
        wr(c, m, ea, size, dest);
        dput(c, dc, size, dest);
    } else {
        c.cyc += 3;
        wr(c, m, ea, size, c.d[(w >> 6) & 7]);
    }
}

// STOP: 新しい SR の S が落ちていれば特権違反 (即値を読んだあと)。
fn x_stop60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let nsr = fetch16(c, m);
    if (nsr & M30_SR_S) == 0 { privilege(c, m); return; }
    c.stopped = true;
    set_sr(c, nsr);
}

// RTE: 68060 のフレームはフォーマット 0 (8 バイト)、2 と 3 (12)、4 (16)。1 は読み飛ばして次のフレームへ。
// ほかはフォーマットエラー。戻り先の PC が奇数ならアドレスエラー (フォーマット 2、スタックは動かさない)。
fn x_rte60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    while true {
        let nsr = rd16(c, m, c.a[7]);
        let npc = rd32(c, m, c.a[7] + 2);
        let fmt = rd16(c, m, c.a[7] + 6) >> 12;
        var size: u32 = 0;
        if fmt == 0 { size = 8; }
        else if fmt == 1 { c.a[7] += 8; set_sr(c, nsr); continue; }
        else if fmt == 2 || fmt == 3 { size = 12; }
        else if fmt == 4 { size = 16; }
        else {
            let sr = init_exception(c);
            frame0(c, m, c.ppc, sr, EXC_FORMAT_ERROR);
            jump_vector(c, m, EXC_FORMAT_ERROR);
            charge_exception(c, EXC_FORMAT_ERROR);
            return;
        }
        if (npc & 1) != 0 {
            let sr = init_exception(c);
            push32(c, m, npc & ~1);
            push16(c, m, 0x2000 | ((EXC_ADDRESS_ERROR as! u32) << 2));
            push32(c, m, c.ppc);
            push16(c, m, sr);
            jump_vector(c, m, EXC_ADDRESS_ERROR);
            charge_exception(c, EXC_ADDRESS_ERROR);
            return;
        }
        c.a[7] += size;
        c.pc = npc;
        set_sr(c, nsr);
        return;
    }
}

// MOVEC (68060): SFC DFC CACR TC ITT0 ITT1 DTT0 DTT1 BUSCR USP VBR URP SRP PCR。番号を先に確かめ
// (ほかは不当命令)、次に特権を確かめる。TC と URP / SRP、TTx は持つだけで、番地の変換には使わない。
fn movec60_ok(n: u32) -> bool {
    return n <= 8 || n == 0x800 || n == 0x801 || n == 0x806 || n == 0x807 || n == 0x808;
}

fn x_movec60_cr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    let n = w & 0xFFF;
    if !movec60_ok(n) { illegal(c, m); return; }
    if !is_super(c) { privilege(c, m); return; }
    g_s60.xc += movec60_cyc(n);   // MC68060UM 表 10-24: 11 か 14
    let r: i32 = ((w >> 12) & 15) as! i32;
    let p .= g_pm;
    var v: u32 = 0;
    match n {
        0x000 => { v = c.sfc; },
        0x001 => { v = c.dfc; },
        0x002 => { v = c.cacr & 0xF880E000; },
        0x003 => { v = p.tc; },
        0x004 => { v = p.itt0; },
        0x005 => { v = p.itt1; },
        0x006 => { v = p.dtt0; },
        0x007 => { v = p.dtt1; },
        0x008 => { v = g_s60.buscr; },
        0x800 => { v = c.sp[0]; },
        0x801 => { v = c.vbr; },
        0x806 => { v = p.urp; },
        0x807 => { v = p.srp40; },
        _ => { v = g_s60.pcr; },
    }
    wda(c, r, v);
}

fn x_movec60_rc(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    let n = w & 0xFFF;
    if !movec60_ok(n) { illegal(c, m); return; }
    if !is_super(c) { privilege(c, m); return; }
    g_s60.xc += 1 + movec60_cyc(n);   // MC68060UM 表 10-24: 12 か 15
    let v = rda(c, ((w >> 12) & 15) as! i32);
    let p .= g_pm;
    match n {
        0x000 => { c.sfc = v & 7; },
        0x001 => { c.dfc = v & 7; },
        0x002 => { c.cacr = v & 0xF8E0E000; },
        0x003 => { p.tc = v & 0xFFFE; atc60_flush_all(true); },   // TC を書くと ATC は全部消える
        0x004 => { p.itt0 = v & 0xFFFFE364; },
        0x005 => { p.itt1 = v & 0xFFFFE364; },
        0x006 => { p.dtt0 = v & 0xFFFFE364; },
        0x007 => { p.dtt1 = v & 0xFFFFE364; },
        0x008 => { g_s60.buscr = (g_s60.buscr & 0x50000000) | (v & 0xA0000000); },
        0x800 => { c.sp[0] = v; },
        0x801 => { c.vbr = v; },
        0x806 => { p.urp = v & 0xFFFFFE00; },
        0x807 => { p.srp40 = v & 0xFFFFFE00; },
        _ => { g_s60.pcr = pcr_write(g_s60.pcr, v); },
    }
}

// PCR に書けるのは EDEBUG (bit 7 以外の下位: ESS bit 0、DFP bit 1、bit 6)。FPU がない (bit 16) と DFP は 1 のまま。
fn pcr_write(old: u32, v: u32) -> u32 {
    return (old & ~0x43) | (v & 0x43) | (if (old & 0x10000) != 0 { 2 } else { 0 });
}

// MOVEM レジスタ→メモリ (-(An))。68060 はリストに An そのものがあると、最初の番地からサイズを引いた値を書く。
fn x_movem_re60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if ea_mode(op) != 4 { x_movem_re(c, m, op); return; }
    let size: i32 = if (op & 0x40) != 0 { 4 } else { 2 };
    let list = fetch16(c, m);
    let reg = ea_reg(op);
    let first = c.a[reg];
    var count: i32 = 0;
    var ea = first;
    for i in 16 {
        if (list & ((1 as! u32) << i)) != 0 {
            ea -= size as! u32;
            let r: i32 = (15 - i) as! i32;
            let v = if r == 8 + reg { first - (size as! u32) } else { rda(c, r) };
            if size == 4 { wr32_pd(c, m, ea, v); } else { wr16(c, m, ea, v); }
            count += 1;
        }
    }
    c.a[reg] = ea;
    c.cyc += count << 2;
    g_s60.xc += count;   // MC68060UM 表 10-20
}

// MULx.L: 64 ビットの積は未実装 (オペランドを読んだあとで例外)。32 ビットの積は 68030 と同じ。
fn x_mull60(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), 4);
    if (w & 0x400) != 0 { unimpl_int(c, m); return; }
    let dl: i32 = ((w >> 12) & 7) as! i32;
    let dst = c.d[dl];
    c.sr &= ~M30_SR_C;
    if (w & 0x800) != 0 {
        let res = ((src as! i32 as! i64) * (dst as! i32)) as! u64;
        let lo = res as! u32;
        put(c, M30_SR_Z, lo == 0);
        put(c, M30_SR_N, (lo & 0x80000000) != 0);
        put(c, M30_SR_V, (res as! i64) != (lo as! i32));
        c.d[dl] = lo;
        return;
    }
    let res = (src as u64) * (dst);
    let lo = res as! u32;
    put(c, M30_SR_Z, lo == 0);
    put(c, M30_SR_N, (lo & 0x80000000) != 0);
    put(c, M30_SR_V, res > 0xFFFFFFFF);
    c.d[dl] = lo;
}

// DIVx.L: 64 ビットの被除数は未実装。0 で割ると C を落としてから例外。符号付きの $80000000 / -1 は
// V を立て C を落とし、レジスタと N、Z は変えない (Hatari の newcpu_common.c と同じ)。
fn x_divl60(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    let divisor = ea_read(c, m, ea_mode(op), ea_reg(op), 4);
    if (w & 0x400) != 0 { unimpl_int(c, m); return; }
    let dq: i32 = ((w >> 12) & 7) as! i32;
    let dr: i32 = (w & 7) as! i32;
    if divisor == 0 {
        c.sr &= ~M30_SR_C;
        exception_trap(c, m, EXC_ZERO_DIVIDE);
        return;
    }
    if (w & 0x800) != 0 && divisor == 0xFFFFFFFF && c.d[dq] == 0x80000000 {
        c.sr = (c.sr | M30_SR_V) & ~M30_SR_C;
        return;
    }
    let dividend = c.d[dq];
    var q: u64 = 0;
    var r: u64 = 0;
    if (w & 0x800) != 0 {
        let a: i64 = dividend as! i32;
        let b: i64 = divisor as! i32;
        q = (a / b) as! u64;
        r = rem(a, b) as! u64;
    } else {
        q = (dividend / divisor);
        r = (dividend % divisor);
    }
    c.d[dr] = r as! u32;
    c.d[dq] = q as! u32;
    set_nz(c, 4, q as! u32);
}

// CINV / CPUSH (68060): キャッシュの選びが「なし」でも例外にしない。キャッシュはないので何もしない。
fn x_cinv_cpush60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    // MC68060UM 表 10-24 の最大値 (キャッシュの中身で変わる)。表の値は 17。
    let scope = (op >> 3) & 3;
    var t: i32 = 17;
    if (op & 0x20) == 0 { t = if scope == 1 { 18 } else if scope == 2 { 274 } else { 17 }; }
    else { t = if scope == 1 { 26 } else if scope == 2 { 2838 } else { 5394 }; }
    g_s60.xc += t - 17;
}

// MOVEC の制御レジスタで違う分 (MC68060UM 表 10-24)。SFC DFC USP VBR PCR は 0、ほかは 3。
fn movec60_cyc(n: u32) -> i32 {
    return if n == 0 || n == 1 || n == 0x800 || n == 0x801 || n == 0x808 { 0 } else { 3 };
}

// MOVE16 (68060)。どの形も 16 バイトの境界にそろえ、4 ロングを読んでから書く。
//   F600+n (Ay)+,xxx.L  F608+n xxx.L,(Ay)+  F610+n (Ay),xxx.L  F618+n xxx.L,(Ay)  F620+n (Ax)+,(Ay)+
fn x_move16_060(c: Cpu30&, m: M68kMMU&, op: i32) {
    let reg = op & 7;
    let form = op & 0x38;
    var other: i32 = 0;
    var src: u32 = 0;
    var dst: u32 = 0;
    if form == 0x20 {
        other = ((fetch16(c, m) >> 12) & 7) as! i32;
        src = c.a[reg];
        dst = c.a[other];
    } else {
        let abs = fetch32(c, m);
        src = if (form & 8) != 0 { abs } else { c.a[reg] };
        dst = if (form & 8) != 0 { c.a[reg] } else { abs };
    }
    src &= ~15;
    dst &= ~15;
    var words: u32[4] = [0; 4];
    for k in 4 { words[k] = rd32(c, m, src + ((4 * k) as! u32)); }
    for k in 4 { wr32(c, m, dst + ((4 * k) as! u32), words[k]); }
    if form == 0x20 {
        if reg != other { c.a[reg] += 16; }
        c.a[other] += 16;
    } else if form < 0x10 {
        c.a[reg] += 16;
    }
}

// ---- FPU なし / FPU を切った状態の FPU の命令 (MC68060UM 8.2.4) ----
//
// 命令の形を見て、FPU なしの例外 (ベクタ 11、フォーマット 4: 次の PC、実効アドレス、命令の先頭) か、
// 形そのものが 68060 にない F ライン例外 (フォーマット 0) か、予約の opmode の不当命令かに分ける。
// 実効アドレスは計算するだけで、(An)+ / -(An) の An は動かさない。

let FP_SIZES: u32[8] = [4, 4, 12, 12, 2, 8, 1, 0];

// 実効アドレス。計算できない形 (Dn、An、即値など) なら -1。
fn fpu60_ea(c: Cpu30&, m: M68kMMU&, op: i32, dec: u32) -> i64 {
    let reg = op & 7;
    match (op >> 3) & 7 {
        2 => { return c.a[reg]; },
        3 => { return c.a[reg]; },
        4 => { return c.a[reg] - dec; },
        5 => { let base = c.a[reg]; return base + sext(fetch16(c, m), 2); },
        6 => { return ea_index(c, m, c.a[reg]); },
        7 => {
            match reg {
                0 => { return sext(fetch16(c, m), 2); },
                1 => { return fetch32(c, m); },
                2 => { let base = c.pc; return base + sext(fetch16(c, m), 2); },
                3 => { return ea_index(c, m, c.pc); },
                _ => { return -1; },
            }
        },
        _ => { return -1; },
    }
}

// opmode の分類: 0 は 68060 にある、11 は F ライン、4 は予約 (不当命令)。Hatari の fault_if_nonexisting_opmode。
fn fpu60_opmode(x: u32) -> i32 {
    if x >= 0x78 { return 4; }
    match x {
        0x05 => { return 11; }, 0x07 => { return 11; }, 0x0B => { return 11; }, 0x13 => { return 11; },
        0x17 => { return 11; }, 0x1B => { return 11; },
        0x29 => { return 11; }, 0x2A => { return 11; }, 0x2B => { return 11; }, 0x2C => { return 11; },
        0x2D => { return 11; }, 0x2E => { return 11; }, 0x2F => { return 11; },
        0x39 => { return 11; }, 0x3B => { return 11; }, 0x3C => { return 11; }, 0x3D => { return 11; },
        0x3E => { return 11; }, 0x3F => { return 11; },
        0x42 => { return 11; }, 0x43 => { return 11; }, 0x46 => { return 11; }, 0x47 => { return 11; },
        0x59 => { return 11; }, 0x5B => { return 11; }, 0x5D => { return 11; }, 0x5F => { return 11; },
        0x61 => { return 11; }, 0x65 => { return 11; }, 0x69 => { return 11; }, 0x6A => { return 11; },
        0x6B => { return 11; }, 0x6D => { return 11; }, 0x6E => { return 11; }, 0x6F => { return 11; },
        _ => {},
    }
    if x >= 0x48 && x <= 0x57 { return 11; }
    if x >= 0x70 && x <= 0x77 { return 11; }
    return 0;
}

// FPU なしの例外 (フォーマット 4)。
fn fpu60_frame(c: Cpu30&, m: M68kMMU&, ea: u32) {
    let sr = init_exception(c);
    c.fpiar = c.ppc;
    push32(c, m, c.ppc);
    push32(c, m, ea);
    push16(c, m, 0x4000 | ((EXC_1111 as! u32) << 2));
    push32(c, m, c.pc);
    push16(c, m, sr);
    jump_vector(c, m, EXC_1111);
    charge_exception(c, EXC_1111);
}

// 形を見て分ける。戻り値: 0 以上は FPU なしの例外の実効アドレス、-1 は F ライン、-2 は処理済み。
fn fpu60_decode(c: Cpu30&, m: M68kMMU&, op: i32) -> i64 {
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    if (op & 0xFF80) == 0xF300 {   // FSAVE / FRESTORE: 特権を先に確かめる
        if !is_super(c) { privilege(c, m); return -2; }
        return fpu60_ea(c, m, op, 0);
    }
    if (op & 0xFF80) == 0xF280 {   // FBcc
        if (op & 0x40) != 0 { fetch32(c, m); } else { fetch16(c, m); }
        return 0;
    }
    let extra = fetch16(c, m);
    if (op & 0xFFF8) == 0xF248 {   // FDBcc: 条件と変位をそのまま
        return (extra << 16) | fetch16(c, m);
    }
    if op >= 0xF27A && op <= 0xF27C {   // FTRAPcc
        if op == 0xF27A { fetch16(c, m); } else if op == 0xF27B { fetch32(c, m); }
        return 0;
    }
    if (op & 0xFFC0) == 0xF240 {   // FScc
        if mode == 0 { return 0; }
        return fpu60_ea(c, m, op, if reg == 7 { 2 } else { 1 });
    }
    let cls = extra >> 13;
    let size: i32 = ((extra >> 10) & 7) as! i32;
    if cls == 1 { return -1; }
    if cls == 0 || cls == 2 {
        if (extra & 0xFC00) == 0x5C00 { return 0; }   // FMOVECR
        let inv = fpu60_opmode(extra & 0x7F);
        if inv == 4 {
            // 予約の opmode $78-$7F: 不当命令 (拡張ワードのあとの PC を積む。Hatari と同じ)
            let sr = init_exception(c);
            frame0(c, m, c.pc, sr, EXC_ILLEGAL);
            jump_vector(c, m, EXC_ILLEGAL);
            charge_exception(c, EXC_ILLEGAL);
            return -2;
        }
        if inv != 0 { return -1; }
        if (extra & 0x4000) == 0 { return 0; }   // FP レジスタから
        if mode == 0 { return if size == 3 { -1 } else { 0 }; }
        if mode == 1 { return 0; }
        if mode == 7 && reg == 4 {
            // 即値は読み飛ばす
            var count = FP_SIZES[size];
            if count == 1 { count = 2; }
            while count > 0 { fetch16(c, m); count -= 2; }
            return 0;
        }
    } else if cls == 3 {   // FP レジスタ → データ
        if mode == 0 {
            if size == 0 || size == 1 || size == 4 || size == 6 { return 0; }
            return -1;
        }
        if mode == 1 || (mode == 7 && reg >= 2) { return -1; }
    } else if cls == 4 || cls == 5 {   // FP の制御レジスタ
        if mode <= 1 { return 0; }
        if mode == 7 && reg == 4 {
            if cls == 5 { return -1; }
            var count = ((extra >> 12) & 1) + ((extra >> 11) & 1) + ((extra >> 10) & 1);
            if count == 0 { count = 1; }
            while count > 0 { fetch32(c, m); count -= 1; }
            return 0;
        }
        return fpu60_ea(c, m, op, 0);
    } else {   // FMOVEM (FP レジスタのリスト)
        return fpu60_ea(c, m, op, 0);
    }
    // 算術のメモリのオペランド。An は動かさない。拡張 / パックは Hatari の fpp.c と同じ番地の補正。
    var count = FP_SIZES[size];
    if reg == 7 && count == 1 { count = 2; }
    if FP_SIZES[size] == 12 || (cls == 3 && size == 7) { count -= 8; }
    return fpu60_ea(c, m, op, count);
}

fn x_fpu60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if g_m60fpu { fpu60_on(c, m, op); return; }   // 060turbo (m60_fpu.goose)
    let r = fpu60_decode(c, m, op);
    if r == -2 { return; }
    if r == -1 { line1111(c, m); return; }
    fpu60_frame(c, m, r as! u32);
}
