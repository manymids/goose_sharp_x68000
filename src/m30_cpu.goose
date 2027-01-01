// MC68030 の整数部 (状態、バス、実効アドレス、例外)。命令は m30_ops.goose、命令表は m30_tables.goose。
//
// arcl_windows_x68k が 68030 に使う Musashi (MAME 版) に合わせて書いた。命令ごとの動き、未定義のフラグ、
// サイクル数 (Musashi の 68030 の表) は Musashi と同じにしてある。違うところは tools/m30/README.md に書いた。
//
// Musashi: Copyright Karl Stenerud. 条件 (MIT 形式) の本文は COPYING.musashi にある。

import std;
import .m30_bus;
import .m30_mmu;
namespace m30;

let ::M30_SR_C: u32 = 0x0001;
let ::M30_SR_V: u32 = 0x0002;
let ::M30_SR_Z: u32 = 0x0004;
let ::M30_SR_N: u32 = 0x0008;
let ::M30_SR_X: u32 = 0x0010;
let ::M30_SR_M: u32 = 0x1000;
let ::M30_SR_S: u32 = 0x2000;
let SR_MASK: u32 = 0xF71F;      // 68030 の SR で意味のあるビット (T1 T0 S M - I2 I1 I0 - - - X N Z V C)

let EXC_BUS_ERROR = 2;
let EXC_ADDRESS_ERROR = 3;
let EXC_ILLEGAL = 4;
let EXC_ZERO_DIVIDE = 5;
let EXC_CHK = 6;
let EXC_TRAPV = 7;
let EXC_PRIVILEGE = 8;
let EXC_1010 = 10;
let EXC_1111 = 11;
let EXC_FORMAT_ERROR = 14;
let EXC_UNINIT_INTERRUPT = 15;
let EXC_SPURIOUS = 24;
let EXC_TRACE = 9;
let EXC_UNIMP_INTEGER = 61;   // 68060 の未実装の整数命令
let EXC_TRAP_BASE = 32;

// 68040 として動かす (X68030 の --cpu 68040)。命令表のサイクル、MOVEC、MMU、FPU、例外のフレームが変わる。
var g_m40 = false;
// 68060 として動かす (--cpu 68060)。g_m40 も立てる (68040 と同じところはそのまま使う)。68060 で違うところは
// m60_ops.goose と m60_tables.goose、ここの g_m60 を見る所。
var g_m60 = false;

struct Cpu30 {
    d: u32[8] = [0; 8],
    a: u32[8] = [0; 8],      // a[7] は今のモードのスタックポインタ
    pc: u32 = 0,
    ppc: u32 = 0,            // 今の命令の先頭
    ir: i32 = 0,             // 今の命令の最初のワード
    sr: u32 = 0x2700,
    sp: u32[3] = [0; 3],     // USP, ISP, MSP の控え (今使っているものは a[7] にある)
    vbr: u32 = 0,
    sfc: u32 = 0,
    dfc: u32 = 0,
    cacr: u32 = 0,
    caar: u32 = 0,
    stopped: bool = false,   // STOP で割り込みを待っている
    halted: bool = false,    // ダブルバスフォルト
    cyc: i32 = 0,            // この命令で表の値に足すサイクル
    save_d: u32[8] = [0; 8], // バスエラーで命令を取り消すときに戻すレジスタ
    save_a: u32[8] = [0; 8],
    save_sr: u32 = 0,
    save_sp: u32[3] = [0; 3],
    // 命令の途中でバスが失敗した時点の状態 (Musashi はそこで命令を打ち切る)
    fault_seen: bool = false,
    fault_pc: u32 = 0,
    fault_sr: u32 = 0,
    fault_cyc: i32 = 0,
    fault_d: u32[8] = [0; 8],
    fault_a: u32[8] = [0; 8],
    // FPU (68040 だけ。m40_fpu.goose)。fp_hi は符号と指数の 16 ビット、fp_lo は仮数の 64 ビット。
    fp_hi: u32[8] = [0; 8],
    fp_lo: u64[8] = [0; 8],
    fpcr: u32 = 0,
    fpsr: u32 = 0,
    fpiar: u32 = 0,
    fp_round: u32 = 0,          // 丸めの向き (Musashi は FPCR を FMOVE で書いたときだけ変える)
    fpu_just_reset: bool = false,
}
type ::Cpu30 = m30::Cpu30;

// ---- フラグ ----

inline fn flag(c: Cpu30&, f: u32) -> bool { return (c.sr & f) != 0; }
inline fn put(c: Cpu30&, f: u32, on: bool) { if on { c.sr |= f; } else { c.sr &= ~f; } }
inline fn xbit(c: Cpu30&) -> u32 { return (c.sr >> 4) & 1; }
inline fn is_super(c: Cpu30&) -> bool { return (c.sr & M30_SR_S) != 0; }

fn msk(size: i32) -> u32 { return if size == 1 { 0xFF } else if size == 2 { 0xFFFF } else { 0xFFFFFFFF }; }
fn msb(size: i32) -> u32 { return if size == 1 { 0x80 } else if size == 2 { 0x8000 } else { 0x80000000 }; }
fn sext(v: u32, size: i32) -> u32 {
    if size == 1 { return ((v as! u8) as! i8) as! u32; }
    if size == 2 { return ((v as! u16) as! i16) as! u32; }
    return v;
}

// N, Z を結果から、V, C を 0 に (MOVE、論理演算など)。
fn set_nz(c: Cpu30&, size: i32, res: u32) {
    var s = c.sr & ~(M30_SR_N | M30_SR_Z | M30_SR_V | M30_SR_C);
    if (res & msb(size)) != 0 { s |= M30_SR_N; }
    if (res & msk(size)) == 0 { s |= M30_SR_Z; }
    c.sr = s;
}

// 加算 res = dst + src (res は size より上の桁も持つ)。X を変えるか選ぶ。
fn flags_add(c: Cpu30&, size: i32, src: u32, dst: u32, res: u32, x: bool) {
    let m = msb(size);
    let cy = ((src & dst) | (~res & (src | dst))) & m;
    var s = c.sr & ~(M30_SR_N | M30_SR_Z | M30_SR_V | M30_SR_C);
    if (res & m) != 0 { s |= M30_SR_N; }
    if (res & msk(size)) == 0 { s |= M30_SR_Z; }
    if ((src ^ res) & (dst ^ res) & m) != 0 { s |= M30_SR_V; }
    if cy != 0 { s |= M30_SR_C; }
    if x { s = (s & ~M30_SR_X) | (if cy != 0 { M30_SR_X } else { 0 }); }
    c.sr = s;
}

// 減算 res = dst - src。
fn flags_sub(c: Cpu30&, size: i32, src: u32, dst: u32, res: u32, x: bool) {
    let m = msb(size);
    let bw = ((src & res) | (~dst & (src | res))) & m;
    var s = c.sr & ~(M30_SR_N | M30_SR_Z | M30_SR_V | M30_SR_C);
    if (res & m) != 0 { s |= M30_SR_N; }
    if (res & msk(size)) == 0 { s |= M30_SR_Z; }
    if ((src ^ dst) & (res ^ dst) & m) != 0 { s |= M30_SR_V; }
    if bw != 0 { s |= M30_SR_C; }
    if x { s = (s & ~M30_SR_X) | (if bw != 0 { M30_SR_X } else { 0 }); }
    c.sr = s;
}

// ADDX / SUBX / NEGX: Z は結果が 0 でないときだけ落とす。
fn flags_addx(c: Cpu30&, size: i32, src: u32, dst: u32, res: u32, sub: bool) {
    let z = c.sr & M30_SR_Z;
    if sub { flags_sub(c, size, src, dst, res, true); } else { flags_add(c, size, src, dst, res, true); }
    c.sr = (c.sr & ~M30_SR_Z) | (if (res & msk(size)) == 0 { z } else { 0 });
}

fn cond(c: Cpu30&, cc: i32) -> bool {
    let s = c.sr;
    let cf = (s & M30_SR_C) != 0;
    let v = (s & M30_SR_V) != 0;
    let z = (s & M30_SR_Z) != 0;
    let n = (s & M30_SR_N) != 0;
    match cc & 15 {
        0 => { return true; },
        1 => { return false; },
        2 => { return !cf && !z; },
        3 => { return cf || z; },
        4 => { return !cf; },
        5 => { return cf; },
        6 => { return !z; },
        7 => { return z; },
        8 => { return !v; },
        9 => { return v; },
        10 => { return !n; },
        11 => { return n; },
        12 => { return n == v; },
        13 => { return n != v; },
        14 => { return !z && n == v; },
        _ => { return z || n != v; },
    }
}

// ---- SR とスタックポインタ ----

// 68060 には MSP がない (M はあるがスタックは 1 つ)。
fn sp_index(sr: u32) -> i32 {
    if (sr & M30_SR_S) == 0 { return 0; }
    return if (sr & M30_SR_M) != 0 && !g_m60 { 2 } else { 1 };
}

// SR で意味のあるビット。68060 には T0 がない。
inline fn sr_mask() -> u32 { return if g_m60 { 0xB71F } else { SR_MASK }; }

// SR を書き、S と M の変化に合わせて A7 を入れ替える (割り込みの確認は呼び出し側)。
fn set_sr(c: Cpu30&, v: u32) {
    let nv = v & sr_mask();
    c.sp[sp_index(c.sr)] = c.a[7];
    c.sr = nv;
    c.a[7] = c.sp[sp_index(nv)];
}

// SR を書くが A7 は入れ替えない (デバッガとテストの状態設定用)。
fn set_sr_nosp(c: Cpu30&, v: u32) { c.sr = v & sr_mask(); }

fn set_ccr(c: Cpu30&, v: u32) { c.sr = (c.sr & 0xFF00) | (v & 0x1F); }

// 今の値としての USP / ISP / MSP (A7 にあるものも含めて)。
fn usp(c: Cpu30&) -> u32 { return if sp_index(c.sr) == 0 { c.a[7] } else { c.sp[0] }; }
fn isp(c: Cpu30&) -> u32 { return if sp_index(c.sr) == 1 { c.a[7] } else { c.sp[1] }; }
fn msp(c: Cpu30&) -> u32 { return if sp_index(c.sr) == 2 { c.a[7] } else { c.sp[2] }; }
fn set_usp(c: Cpu30&, v: u32) { if sp_index(c.sr) == 0 { c.a[7] = v; } else { c.sp[0] = v; } }
fn set_isp(c: Cpu30&, v: u32) { if sp_index(c.sr) == 1 { c.a[7] = v; } else { c.sp[1] = v; } }
fn set_msp(c: Cpu30&, v: u32) { if sp_index(c.sr) == 2 { c.a[7] = v; } else { c.sp[2] = v; } }

// ---- バス ----
//
// PMMU が有効なら番地を変換する (m30_mmu.goose)。機能コードはデータが 1 / 5、命令、即値、PC 相対の
// オペランドが 2 / 6 (スーパーバイザなら 4 を足す)。表を引くときの読み込みは変換しない。

inline fn dfc_of(c: Cpu30&) -> u32 { return if (c.sr & M30_SR_S) != 0 { 5 } else { 1 }; }

inline fn la(c: Cpu30&, m: M68kMMU&, a: u32, read: bool) -> u32 {
    if !mmu_on() { return a; }
    return translate(m, a, dfc_of(c), read);
}

// バスが失敗したら、最初の 1 回だけその時点の PC、SR、レジスタを控える。Musashi は失敗した読み書きの
// 中で命令を打ち切るので、例外のフレームにはこの時点の値を積む。失敗のあとの読み書きはバスが捨てる。
inline fn mark(c: Cpu30&, m: M68kMMU&) {
    if c.fault_seen || !bus_fault(m) { return; }
    c.fault_seen = true;
    c.fault_pc = c.pc;
    c.fault_sr = c.sr;
    c.fault_cyc = c.cyc;
    c.fault_d = c.d;
    c.fault_a = c.a;
}

// 060turbo (g_mmu60) は読み書きを 68060 の MMU に通す (m60_mmu.goose)。
inline fn rd8(c: Cpu30&, m: M68kMMU&, a: u32) -> u32 {
    if g_mmu60 { let v = acc60(c, m, a, dfc_of(c), 1, 0, false, false, false); mark(c, m); return v; }
    let v = bus_r8(m, la(c, m, a, true)); mark(c, m); return v;
}
inline fn rd16(c: Cpu30&, m: M68kMMU&, a: u32) -> u32 {
    if g_mmu60 { let v = acc60(c, m, a, dfc_of(c), 2, 0, false, false, false); mark(c, m); return v; }
    let v = bus_r16(m, la(c, m, a, true)); mark(c, m); return v;
}
inline fn rd32(c: Cpu30&, m: M68kMMU&, a: u32) -> u32 {
    if g_mmu60 { let v = acc60(c, m, a, dfc_of(c), 4, 0, false, false, false); mark(c, m); return v; }
    let v = bus_r32(m, la(c, m, a, true)); mark(c, m); return v;
}
inline fn wr8(c: Cpu30&, m: M68kMMU&, a: u32, v: u32) {
    if g_mmu60 { acc60(c, m, a, dfc_of(c), 1, v & 0xFF, true, false, false); mark(c, m); return; }
    bus_w8(m, la(c, m, a, false), v & 0xFF); mark(c, m);
}
inline fn wr16(c: Cpu30&, m: M68kMMU&, a: u32, v: u32) {
    if g_mmu60 { acc60(c, m, a, dfc_of(c), 2, v & 0xFFFF, true, false, false); mark(c, m); return; }
    bus_w16(m, la(c, m, a, false), v & 0xFFFF); mark(c, m);
}
inline fn wr32(c: Cpu30&, m: M68kMMU&, a: u32, v: u32) {
    if g_mmu60 { acc60(c, m, a, dfc_of(c), 4, v, true, false, false); mark(c, m); return; }
    bus_w32(m, la(c, m, a, false), v); mark(c, m);
}

fn rd(c: Cpu30&, m: M68kMMU&, a: u32, size: i32) -> u32 {
    if size == 1 { return rd8(c, m, a); }
    if size == 2 { return rd16(c, m, a); }
    return rd32(c, m, a);
}

fn wr(c: Cpu30&, m: M68kMMU&, a: u32, size: i32, v: u32) {
    if size == 1 { wr8(c, m, a, v); }
    else if size == 2 { wr16(c, m, a, v); }
    else { wr32(c, m, a, v); }
}

inline fn pfc_of(c: Cpu30&) -> u32 { return if (c.sr & M30_SR_S) != 0 { 6 } else { 2 }; }

// PC 相対のオペランドの読み込み (プログラム空間)。
fn rd_pc(c: Cpu30&, m: M68kMMU&, a: u32, size: i32) -> u32 {
    if g_mmu60 { let v = acc60(c, m, a, pfc_of(c), size as! u32, 0, false, false, false); mark(c, m); return v; }
    let pa = if mmu_on() { translate(m, a, pfc_of(c), true) } else { a };
    let v = phys_rw(m, pa, size);
    mark(c, m);
    return v;
}

fn phys_rw(m: M68kMMU&, a: u32, size: i32) -> u32 {
    if size == 1 { return bus_r8(m, a); }
    if size == 2 { return bus_r16(m, a); }
    return bus_r32(m, a);
}

// 機能コードを指定した読み書き (MOVES)。
fn rd_fc(c: Cpu30&, m: M68kMMU&, a: u32, size: i32, fc: u32) -> u32 {
    if g_mmu60 { let v = acc60(c, m, a, fc, size as! u32, 0, false, false, true); mark(c, m); return v; }
    let pa = if mmu_on() { translate(m, a, fc, true) } else { a };
    let v = phys_rw(m, pa, size);
    mark(c, m);
    return v;
}

fn wr_fc(c: Cpu30&, m: M68kMMU&, a: u32, size: i32, v: u32, fc: u32) {
    if g_mmu60 {
        let w = if size == 1 { v & 0xFF } else if size == 2 { v & 0xFFFF } else { v };
        acc60(c, m, a, fc, size as! u32, w, true, false, true); mark(c, m); return;
    }
    let pa = if mmu_on() { translate(m, a, fc, false) } else { a };
    if size == 1 { bus_w8(m, pa, v & 0xFF); }
    else if size == 2 { bus_w16(m, pa, v & 0xFFFF); }
    else { bus_w32(m, pa, v); }
    mark(c, m);
}

// プリデクリメントのロングの書き込み。Musashi は下位ワードを先に書く。
fn wr32_pd(c: Cpu30&, m: M68kMMU&, a: u32, v: u32) {
    if g_mmu60 { wr32(c, m, a, v); return; }   // 060turbo の MMU では 1 回のロングの書き込み (Musashi060 と同じ)
    wr16(c, m, a + 2, v & 0xFFFF);
    wr16(c, m, a, v >> 16);
}

// Musashi は PC を進めてから読むので、失敗の控えの PC は進めたあとの値。
fn fetch16(c: Cpu30&, m: M68kMMU&) -> u32 {
    if g_mmu60 { let v = acc60(c, m, c.pc, pfc_of(c), 2, 0, false, true, false); c.pc += 2; mark(c, m); return v; }
    let v = bus_fetch16(m, if mmu_on() { translate(m, c.pc, pfc_of(c), true) } else { c.pc });
    c.pc += 2;
    mark(c, m);
    return v;
}

fn fetch32(c: Cpu30&, m: M68kMMU&) -> u32 {
    if g_mmu60 { let v = acc60(c, m, c.pc, pfc_of(c), 4, 0, false, true, false); c.pc += 4; mark(c, m); return v; }
    let v = bus_fetch32(m, if mmu_on() { translate(m, c.pc, pfc_of(c), true) } else { c.pc });
    c.pc += 4;
    mark(c, m);
    return v;
}

// サイズぶんの即値 (バイトはワードを読んで下位 8 ビット)。
fn imm(c: Cpu30&, m: M68kMMU&, size: i32) -> u32 {
    if size == 4 { return fetch32(c, m); }
    let w = fetch16(c, m);
    return if size == 1 { w & 0xFF } else { w };
}

fn push16(c: Cpu30&, m: M68kMMU&, v: u32) { c.a[7] -= 2; wr16(c, m, c.a[7], v); }
fn push32(c: Cpu30&, m: M68kMMU&, v: u32) { c.a[7] -= 4; wr32(c, m, c.a[7], v); }
fn pull16(c: Cpu30&, m: M68kMMU&) -> u32 { c.a[7] += 2; return rd16(c, m, c.a[7] - 2); }
fn pull32(c: Cpu30&, m: M68kMMU&) -> u32 { c.a[7] += 4; return rd32(c, m, c.a[7] - 4); }

// ---- 実効アドレス ----

// (d8, base, Xn) とフルフォーマットの拡張ワード。base は An か、拡張ワードの番地 (PC 相対)。
fn ea_index(c: Cpu30&, m: M68kMMU&, base_in: u32) -> u32 {
    let ext = fetch16(c, m);
    var base = base_in;
    var xn: u32 = 0;
    let r: i32 = ((ext >> 12) & 15) as! i32;
    if (ext & 0x100) == 0 {
        xn = if r < 8 { c.d[r] } else { c.a[r - 8] };
        if (ext & 0x800) == 0 { xn = sext(xn, 2); }
        xn = xn << ((ext >> 9) & 3);
        return base + xn + sext(ext & 0xFF, 1);
    }
    c.cyc += idx_cycles((ext & 0x3F) as! i32);
    if g_m60 { g_s60.xc += if (ext & 7) != 0 { 3 } else { 1 }; }   // MC68060UM 表 10-5: フル形式 +1、メモリ間接 +2 さらに
    if (ext & 0x80) != 0 { base = 0; }
    if (ext & 0x40) == 0 {
        xn = if r < 8 { c.d[r] } else { c.a[r - 8] };
        if (ext & 0x800) == 0 { xn = sext(xn, 2); }
        xn = xn << ((ext >> 9) & 3);
    }
    var bd: u32 = 0;
    if (ext & 0x20) != 0 {
        bd = if (ext & 0x10) != 0 { fetch32(c, m) } else { sext(fetch16(c, m), 2) };
    }
    if (ext & 7) == 0 { return base + bd + xn; }
    var od: u32 = 0;
    if (ext & 2) != 0 {
        od = if (ext & 1) != 0 { fetch32(c, m) } else { sext(fetch16(c, m), 2) };
    }
    if (ext & 4) != 0 { return rd_ind(c, m, base + bd) + xn + od; }
    return rd_ind(c, m, base + bd + xn) + od;
}

// メモリ間接の番地の読み込み。060turbo の MMU では、RMW の命令でもここは普通の読み込み。
fn rd_ind(c: Cpu30&, m: M68kMMU&, a: u32) -> u32 {
    if !g_mmu60 { return rd32(c, m, a); }
    let save = g_rmw60;
    g_rmw60 = 0;
    let v = rd32(c, m, a);
    g_rmw60 = save;
    return v;
}

// フルフォーマットの拡張ワードで足すサイクル (Musashi の m68ki_ea_idx_cycle_table)。
let IDX_CYCLES: i32[64] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                           0, 5, 7, 7, 0, 5, 7, 7, 0, 5, 7, 7, 0, 5, 7, 7,
                           2, 7, 9, 9, 0, 7, 9, 9, 0, 7, 9, 9, 0, 7, 9, 9,
                           6, 11, 13, 13, 0, 11, 13, 13, 0, 11, 13, 13, 0, 11, 13, 13];

inline fn idx_cycles(i: i32) -> i32 { return IDX_CYCLES[i]; }

// mode 2-7 の番地 (即値以外)。(An)+ と -(An) はここで An を動かす。A7 のバイトは 2 ずつ。
fn ea_addr(c: Cpu30&, m: M68kMMU&, mode: i32, reg: i32, size: i32) -> u32 {
    match mode {
        2 => { return c.a[reg]; },
        3 => {
            let a = c.a[reg];
            c.a[reg] = a + (if size == 1 && reg == 7 { 2 } else { size as! u32 });
            return a;
        },
        4 => {
            c.a[reg] -= if size == 1 && reg == 7 { 2 } else { size as! u32 };
            return c.a[reg];
        },
        5 => {
            let base = c.a[reg];
            return base + sext(fetch16(c, m), 2);
        },
        6 => { return ea_index(c, m, c.a[reg]); },
        _ => {},
    }
    match reg {
        0 => { return sext(fetch16(c, m), 2); },
        1 => { return fetch32(c, m); },
        2 => {
            let base = c.pc;
            return base + sext(fetch16(c, m), 2);
        },
        3 => { return ea_index(c, m, c.pc); },
        _ => { return 0; },
    }
}

// オペランドを読む (Dn、An、即値を含む)。
fn ea_read(c: Cpu30&, m: M68kMMU&, mode: i32, reg: i32, size: i32) -> u32 {
    if mode == 0 { return c.d[reg] & msk(size); }
    if mode == 1 { return c.a[reg] & msk(size); }
    if mode == 7 {
        if reg == 4 { return imm(c, m, size); }
        if reg == 2 || reg == 3 { return rd_pc(c, m, ea_addr(c, m, mode, reg, size), size); }
    }
    return rd(c, m, ea_addr(c, m, mode, reg, size), size);
}

// Dn の下位 size バイトだけを書き換える。
fn dput(c: Cpu30&, r: i32, size: i32, v: u32) {
    let k = msk(size);
    c.d[r] = (c.d[r] & ~k) | (v & k);
}

// ---- 例外 ----

let EXC_CYCLES: i32[32] = [4, 4, 50, 50, 20, 38, 40, 20, 34, 25, 20, 20, 4, 4, 4, 30,
                           4, 4, 4, 4, 4, 4, 4, 4, 30, 30, 30, 30, 30, 30, 30, 30];

fn exc_cycles(v: i32) -> i32 {
    if g_m60 { return exc60_cycles(v); }
    if v < 32 { return EXC_CYCLES[v]; }
    return if v < 48 { 20 } else { 4 };
}

// 例外処理の始め: SR を控え、トレースを止めてスーパーバイザへ。
fn init_exception(c: Cpu30&) -> u32 {
    let sr = c.sr;
    if g_m60 {
        // 68060: 例外の処理の最初の命令が終わるまで割り込みを受けない。トレースは取り消す。
        g_s60.exc_pend = 1;
        g_s60.trace = false;
        g_rmw60 = 0;   // 例外のフレームは普通の書き込み (060turbo の MMU)
    }
    let ns = (c.sr & ~0xC000) | M30_SR_S;
    c.sp[sp_index(c.sr)] = c.a[7];
    c.sr = ns;
    c.a[7] = c.sp[sp_index(ns)];
    return sr;
}

fn frame0(c: Cpu30&, m: M68kMMU&, pc: u32, sr: u32, v: i32) {
    push16(c, m, (v as! u32) << 2);
    push32(c, m, pc);
    push16(c, m, sr);
}

fn frame2(c: Cpu30&, m: M68kMMU&, sr: u32, v: i32) {
    push32(c, m, c.ppc);
    push16(c, m, 0x2000 | ((v as! u32) << 2));
    push32(c, m, c.pc);
    push16(c, m, sr);
}

fn jump_vector(c: Cpu30&, m: M68kMMU&, v: i32) {
    c.pc = ((v as! u32) << 2) + c.vbr;
    var npc = rd32(c, m, c.pc);
    // X68030 の IPL はアドレスエラーのベクタを $FF000C に持つ (arcl と同じ読み直し、68030 だけ)。
    if v == EXC_ADDRESS_ERROR && npc < 0x00FC0000 && !g_m40 { npc = rd32(c, m, ((v as! u32) << 2) + 0x00FF0000); }
    c.pc = npc;
}

fn charge_exception(c: Cpu30&, v: i32) {
    if g_m60 { g_s60.exc_v = v; }
    c.cyc += exc_cycles(v) - op_cycles(c.ir);
}

// フォーマット 2 のフレームを積む例外 (CHK、TRAPV、TRAPcc、ゼロ除算)。
fn exception_trap(c: Cpu30&, m: M68kMMU&, v: i32) {
    let sr = init_exception(c);
    frame2(c, m, sr, v);
    jump_vector(c, m, v);
    charge_exception(c, v);
}

fn exception_trap_n(c: Cpu30&, m: M68kMMU&, v: i32) {
    let sr = init_exception(c);
    frame0(c, m, c.pc, sr, v);
    jump_vector(c, m, v);
    charge_exception(c, v);
}

// 命令の先頭を積む例外 (不当命令、A ライン、F ライン、特権違反)。
fn exception_ppc(c: Cpu30&, m: M68kMMU&, v: i32) {
    let sr = init_exception(c);
    frame0(c, m, c.ppc, sr, v);
    jump_vector(c, m, v);
    charge_exception(c, v);
}

fn illegal(c: Cpu30&, m: M68kMMU&) { exception_ppc(c, m, EXC_ILLEGAL); }
fn privilege(c: Cpu30&, m: M68kMMU&) {
    if g_m60 {
        // 68060: ベクタを読んでからフレームを積む (Musashi の 68060 と同じ。読み書きの順だけの違い)
        let sr = init_exception(c);
        let target = rd32(c, m, ((EXC_PRIVILEGE as! u32) << 2) + c.vbr);
        frame0(c, m, c.ppc, sr, EXC_PRIVILEGE);
        c.pc = target;
        charge_exception(c, EXC_PRIVILEGE);
        return;
    }
    exception_ppc(c, m, EXC_PRIVILEGE);
}
fn line1111(c: Cpu30&, m: M68kMMU&) { exception_ppc(c, m, EXC_1111); }

fn format_error(c: Cpu30&, m: M68kMMU&) {
    let sr = init_exception(c);
    frame0(c, m, c.pc, sr, EXC_FORMAT_ERROR);
    jump_vector(c, m, EXC_FORMAT_ERROR);
    charge_exception(c, EXC_FORMAT_ERROR);
}

// フォーマット B (命令の途中のバスエラー)。中身の大半は 0 (Musashi と同じ)。
fn frame_b(c: Cpu30&, m: M68kMMU&, sr: u32, v: i32, pc: u32, addr: u32, ssw: u32) {
    for _ in 9 { push32(c, m, 0); }
    push16(c, m, 0);
    push32(c, m, 0);
    push16(c, m, 0);
    push32(c, m, 0);
    push32(c, m, 0);
    push32(c, m, 0);
    push32(c, m, 0);
    push32(c, m, 0);
    push32(c, m, 0);
    push16(c, m, 0);
    push16(c, m, 0);
    push32(c, m, addr);
    push16(c, m, 0);
    push16(c, m, 0);
    push16(c, m, ssw);
    push16(c, m, 0);
    push16(c, m, 0xB000 | ((v as! u32) << 2));
    push32(c, m, pc);
    push16(c, m, sr);
}

// フォーマット A (命令の境目のバスエラー、アドレスエラー)。
fn frame_a(c: Cpu30&, m: M68kMMU&, sr: u32, v: i32, pc: u32, addr: u32, ssw: u32) {
    push16(c, m, 0);
    push16(c, m, 0);
    push32(c, m, 0);
    push16(c, m, 0);
    push16(c, m, 0);
    push32(c, m, addr);
    push16(c, m, 0);
    push16(c, m, 0);
    push16(c, m, ssw);
    push16(c, m, 0);
    push16(c, m, 0xA000 | ((v as! u32) << 2));
    push32(c, m, pc);
    push16(c, m, sr);
}

// 奇数番地の命令を読もうとしたときのアドレスエラー (Musashi は 68030 でも命令の読み込みだけ確かめる)。
fn address_error(c: Cpu30&, m: M68kMMU&) -> i32 {
    let fc = pfc_of(c);
    let sr = init_exception(c);
    if c.ppc >= 0x00FC0200 && c.ppc <= 0x00FC02FF && !g_m40 {
        // X68030 の IPL の SCSI の入口は、arcl と同じくフォーマット 2 にする (68030 だけ)
        frame2(c, m, sr, EXC_ADDRESS_ERROR);
    } else {
        frame_a(c, m, sr, EXC_ADDRESS_ERROR, c.ppc, c.ppc, 0x0160 | fc);
    }
    jump_vector(c, m, EXC_ADDRESS_ERROR);
    return exc_cycles(EXC_ADDRESS_ERROR);
}

// 割り込み。vector は機器が返した番号 (自動ベクタなら 24 + level)。
fn interrupt(c: Cpu30&, m: M68kMMU&, level: i32, vector: i32) -> i32 {
    c.stopped = false;
    if c.halted { return 0; }
    var v = vector;
    if v > 255 || v < 0 { return 0; }
    if g_mmu60 {
        // 060turbo: フレームを積む書き込みが MMU で失敗したら、割り込みの境目の状態からやり直す
        c.ppc = c.pc;
        c.fault_seen = false;
        c.save_d = c.d; c.save_a = c.a; c.save_sr = c.sr; c.save_sp = c.sp;
    }
    let sr = init_exception(c);
    c.sr = (c.sr & ~0x0700) | (((level & 7) as! u32) << 8);
    var npc = rd32(c, m, ((v as! u32) << 2) + c.vbr);
    npc &= ~1;   // X68k のドライバはベクタに番地 + 1 を書くことがある (arcl と同じ)
    if npc == 0 && !g_m60 { npc = rd32(c, m, ((EXC_UNINIT_INTERRUPT as! u32) << 2) + c.vbr); }
    frame0(c, m, c.pc, sr, v);
    if g_m60 {
        // 68060: スタックは 1 つ。積んだ SR には前の M が残り、M は落とす。
        c.sr &= ~M30_SR_M;
    } else if (c.sr & M30_SR_M) != 0 {
        // マスタースタックからは使い捨てのフレームを割り込みスタックに積む
        let s2 = sr | M30_SR_S;
        c.sp[2] = c.a[7];
        c.sr &= ~M30_SR_M;
        c.a[7] = c.sp[1];
        push16(c, m, 0x1000 | ((v as! u32) << 2));
        push32(c, m, c.pc);
        push16(c, m, s2);
    }
    c.pc = npc;
    if g_mmu60 && bus_fault(m) { return bus_fault_exception(c, m); }
    return exc_cycles(v);
}

// ---- 1 命令 ----

fn reset(c: Cpu30&, m: M68kMMU&) {
    c.stopped = false;
    c.halted = false;
    c.vbr = 0;
    c.sr = 0x2700;
    c.sp[1] = rd32(c, m, 0);
    c.a[7] = c.sp[1];
    c.pc = rd32(c, m, 4);
}

// 1 命令を実行して使ったサイクルを返す。
fn step(c: Cpu30&, m: M68kMMU&) -> i32 {
    if c.halted || c.stopped { return 4; }
    if g_m60 { return step60(c, m); }
    c.ppc = c.pc;
    c.cyc = 0;
    c.fault_seen = false;
    for i in 8 { c.save_d[i] = c.d[i]; c.save_a[i] = c.a[i]; }
    c.save_sr = c.sr;
    for i in 3 { c.save_sp[i] = c.sp[i]; }
    bus_begin(m, is_super(c));
    if (c.pc & 1) != 0 { return address_error(c, m); }
    let op: i32 = fetch16(c, m) as! i32;
    if !bus_fault(m) { c.ir = op; }   // 命令の読み込みが失敗したら IR は前の命令のまま (Musashi と同じ)
    dispatch(c, m, op);
    if bus_fault(m) { return bus_fault_exception(c, m); }
    return c.cyc + op_cycles(op);
}

// 命令の途中でバスが失敗した (arcl のメモリ層が Musashi に知らせる例外と同じ)。
//   バスエラー: D0-D7/A0-A7 を命令の前に戻し、失敗した時点の PC でフォーマット A を積む。
//   アドレスエラー (X68030 の閉じた TVRAM): レジスタは失敗した時点のまま、命令の先頭の PC で
//   フォーマット B (失敗した番地が命令の先頭ならフォーマット A、$FC0200-$FC02FF ならフォーマット 2) を積む。
// どちらも命令のサイクルは数えず、失敗までに足したぶんと例外のサイクルを使う。
fn bus_fault_exception(c: Cpu30&, m: M68kMMU&) -> i32 {
    if bus_fault_mmu(m) { return access_fault60(c, m); }   // 060turbo の MMU のアクセスエラー
    let addr = bus_fault_addr(m);
    let write = bus_fault_write(m);
    let aerr = bus_fault_aerr(m);
    bus_clear_fault(m);
    g_ea_fatal = true; // 試験用の印 (Musashi はここから同じ呼び出しの中でもう 1 命令進める)
    c.pc = c.fault_pc;
    c.sr = c.fault_sr;
    c.stopped = false; // STOP の即値の読み込みで失敗したときも止まらない
    let s_at_fault = (c.fault_sr & M30_SR_S) != 0;
    var fc: u32 = if s_at_fault { 5 } else { 1 };
    let rw: u32 = if write { 0 } else { 0x40 };
    var v: i32 = EXC_BUS_ERROR;
    if aerr {
        v = EXC_ADDRESS_ERROR;
        c.d = c.fault_d;
        c.a = c.fault_a;
        if (c.ppc & 0x00FFFFFF) >= 0x00FF0000 { fc = 6; }
        let sr = init_exception(c);
        if g_m40 {
            frame_a(c, m, sr, v, c.pc, addr, 0x0120 | rw | fc);  // 68040: 失敗した時点の PC でフォーマット A
        } else if c.ppc >= 0x00FC0200 && c.ppc <= 0x00FC02FF {
            frame2(c, m, sr, v);
        } else if addr == c.ppc {
            frame_a(c, m, sr, v, c.ppc, addr, 0x0120 | rw | fc);
        } else {
            frame_b(c, m, sr, v, c.ppc, addr, 0x0120 | rw | fc);
        }
    } else {
        c.d = c.save_d;
        c.a = c.save_a;
        let sr = init_exception(c);
        if g_m40 {
            // 68040: Musashi は 68000 と同じ形の 7 ワードのフレームを積む (フォーマットのワードなし)
            push32(c, m, c.pc);
            push16(c, m, sr);
            push16(c, m, (c.ir as! u32) & 0xFFFF);
            push32(c, m, addr);
            push16(c, m, (if write { 0 } else { 0x10 }) | 0x08 | fc);
        } else {
            frame_a(c, m, sr, v, c.pc, addr, 0x0120 | rw | fc);
        }
    }
    jump_vector(c, m, v);
    if g_mmu60 && bus_fault_mmu(m) { return access_fault60(c, m); }   // 060turbo: フレームを積む書き込みが MMU で失敗した
    if bus_fault(m) {
        // 例外のフレームを積む途中でまた失敗した: ダブルバスフォルトで止まる
        bus_clear_fault(m);
        c.halted = true;
    }
    return (if g_m60 { 0 } else { c.fault_cyc }) + exc_cycles(v);   // 68060 の表 10-26 は命令の時間を含む
}
