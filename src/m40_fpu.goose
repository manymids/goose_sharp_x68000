// 68040 の FPU (浮動小数点の命令)。arcl_windows_x68k の Musashi の m68kfpu.c を Goose に書き直したもの。
//
// Musashi の FPU は 68881/68882 の命令の一部だけを扱う。扱わない命令や実効アドレスは F ライン例外に
// する (Musashi の fatalerror と同じ。ea_fatal)。計算は m40_softfloat.goose、パック 10 進数の変換は
// m40_decimal.goose。FPSR は条件コードのバイトだけ変わり、FPIAR は FMOVE で書いたときだけ変わる。
// 丸めの向きは FPCR を FMOVE で書いたときだけ変わる (Musashi と同じ。FRESTORE は変えない)。
//
// 元の m68kfpu (MAME): Copyright Karl Stenerud, R. Belmont。BSD-3-Clause。条件の本文は COPYING.mame にある。

import std;
import .m30_bus;
import .m30_cpu;
import .m30_mmu;
import .m40_softfloat;
import .m40_decimal;
namespace m30;

let FPCC_N: u32 = 0x08000000;
let FPCC_Z: u32 = 0x04000000;
let FPCC_I: u32 = 0x02000000;
let FPCC_NAN: u32 = 0x01000000;

inline fn fp_get(c: Cpu30&, i: i32) -> Fx80 { return Fx80 { hi: c.fp_hi[i], lo: c.fp_lo[i] }; }
inline fn fp_set(c: Cpu30&, i: i32, v: Fx80) { c.fp_hi[i] = v.hi & 0xFFFF; c.fp_lo[i] = v.lo; }

// バスが失敗したら Musashi はそこで命令を打ち切るので、そのあとの FPU の状態は変えない。
inline fn fp_ok(c: Cpu30&, m: M68kMMU&) -> bool { return !c.fault_seen && !bus_fault(m); }

fn fp_fatal(c: Cpu30&, m: M68kMMU&) {
    if !fp_ok(c, m) { return; }
    ea_fatal(c, m);
}

fn set_cc(c: Cpu30&, r: Fx80) {
    c.fpsr &= ~(FPCC_N | FPCC_Z | FPCC_I | FPCC_NAN);
    if (r.hi & 0x8000) != 0 { c.fpsr |= FPCC_N; }
    if (r.hi & 0x7FFF) == 0 && (r.lo << 1) == 0 { c.fpsr |= FPCC_Z; }
    if (r.hi & 0x7FFF) == 0x7FFF && (r.lo << 1) == 0 { c.fpsr |= FPCC_I; }
    if sf::is_nan(r) { c.fpsr |= FPCC_NAN; }
}

fn fp_cond(c: Cpu30&, cond: i32) -> bool {
    let n = (c.fpsr & FPCC_N) != 0;
    let z = (c.fpsr & FPCC_Z) != 0;
    let nan = (c.fpsr & FPCC_NAN) != 0;
    if cond >= 0x20 { return false; }
    match cond & 15 {
        0 => { return false; },
        1 => { return z; },
        2 => { return !(nan || z || n); },
        3 => { return z || !(nan || n); },
        4 => { return n && !(nan || z); },
        5 => { return z || (n && !nan); },
        6 => { return !nan && !z; },
        7 => { return !nan; },
        8 => { return nan; },
        9 => { return nan || z; },
        10 => { return nan || !(n || z); },
        11 => { return nan || z || !n; },
        12 => { return nan || (n && !z); },
        13 => { return nan || z || n; },
        14 => { return !z; },
        _ => { return true; },
    }
}

// ---- 実効アドレス (Musashi の FPU の READ_EA_xx / WRITE_EA_xx。扱うモードがそれぞれ違う) ----
// 戻り値の最後が false なら F ライン例外で打ち切った。

// 絶対ショートの番地は符号拡張しない (Musashi の FPU と同じ)。
fn fp_abs_addr(c: Cpu30&, m: M68kMMU&, reg: i32) -> u32 {
    if reg == 0 { return fetch16(c, m); }
    let d1 = fetch16(c, m);
    let d2 = fetch16(c, m);
    return (d1 << 16) | d2;
}

fn fp_rd_8(c: Cpu30&, m: M68kMMU&, ea: i32) -> u32, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { return c.d[reg] & 0xFF, true; },
        2 => { return rd8(c, m, c.a[reg]), true; },
        5, 6 => { let a = ea_addr(c, m, mode, reg, 1); return rd8(c, m, a), true; },
        7 => {
            if reg == 0 || reg == 1 { let a = fp_abs_addr(c, m, reg); return rd8(c, m, a), true; }
            if reg == 4 { return fetch16(c, m) & 0xFF, true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return 0, false;
}

fn fp_rd_16(c: Cpu30&, m: M68kMMU&, ea: i32) -> u32, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { return c.d[reg] & 0xFFFF, true; },
        2 => { return rd16(c, m, c.a[reg]), true; },
        5, 6 => { let a = ea_addr(c, m, mode, reg, 2); return rd16(c, m, a), true; },
        7 => {
            if reg == 0 || reg == 1 { let a = fp_abs_addr(c, m, reg); return rd16(c, m, a), true; }
            if reg == 4 { return fetch16(c, m), true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return 0, false;
}

fn fp_rd_32(c: Cpu30&, m: M68kMMU&, ea: i32) -> u32, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { return c.d[reg], true; },
        2 => { return rd32(c, m, c.a[reg]), true; },
        3 => { let a = c.a[reg]; c.a[reg] = a + 4; return rd32(c, m, a), true; },
        5, 6 => { let a = ea_addr(c, m, mode, reg, 4); return rd32(c, m, a), true; },
        7 => {
            if reg == 0 || reg == 1 { let a = fp_abs_addr(c, m, reg); return rd32(c, m, a), true; }
            if reg == 2 { let a = ea_addr(c, m, 7, 2, 4); return rd32(c, m, a), true; }
            if reg == 4 { return fetch32(c, m), true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return 0, false;
}

fn fp_rd_64(c: Cpu30&, m: M68kMMU&, ea: i32) -> u64, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    var a: u32 = 0;
    if mode == 2 { a = c.a[reg]; }
    else if mode == 3 { a = c.a[reg]; c.a[reg] += 8; }
    else if mode == 5 { a = ea_addr(c, m, 5, reg, 4); }
    else if mode == 7 && reg == 4 {
        let h1 = fetch32(c, m);
        let h2 = fetch32(c, m);
        return ((h1 as u64) << 32) | h2, true;
    } else if mode == 7 && reg == 2 { a = ea_addr(c, m, 7, 2, 4); }
    else { fp_fatal(c, m); return 0, false; }
    let h1 = rd32(c, m, a);
    let h2 = rd32(c, m, a + 4);
    return ((h1 as u64) << 32) | h2, true;
}

fn load_ext(c: Cpu30&, m: M68kMMU&, a: u32) -> Fx80 {
    let d3 = rd16(c, m, a);
    let d1 = rd32(c, m, a + 4);
    let d2 = rd32(c, m, a + 8);
    return Fx80 { hi: d3, lo: ((d1 as u64) << 32) | d2 };
}

fn store_ext(c: Cpu30&, m: M68kMMU&, a: u32, v: Fx80) {
    wr16(c, m, a, v.hi);
    wr16(c, m, a + 2, 0);
    wr32(c, m, a + 4, (v.lo >> 32) as! u32);
    wr32(c, m, a + 8, v.lo as! u32);
}

fn fp_rd_ext(c: Cpu30&, m: M68kMMU&, mode: i32, reg: i32, di_ea: u32) -> Fx80, bool {
    match mode {
        2 => { return load_ext(c, m, c.a[reg]), true; },
        3 => { let a = c.a[reg]; c.a[reg] = a + 12; return load_ext(c, m, a), true; },
        5 => { return load_ext(c, m, di_ea), true; },
        7 => {
            if reg == 2 || reg == 3 { let a = ea_addr(c, m, 7, reg, 4); return load_ext(c, m, a), true; }
            if reg == 4 { let a = c.pc; let v = load_ext(c, m, a); c.pc += 12; return v, true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return Fx80 {}, false;
}

fn fp_wr_ext(c: Cpu30&, m: M68kMMU&, mode: i32, reg: i32, v: Fx80, di_ea: u32) -> bool {
    match mode {
        2 => { store_ext(c, m, c.a[reg], v); return true; },
        3 => { store_ext(c, m, c.a[reg], v); c.a[reg] += 12; return true; },
        4 => { c.a[reg] -= 12; store_ext(c, m, c.a[reg], v); return true; },
        5 => { store_ext(c, m, di_ea, v); return true; },
        _ => {},
    }
    fp_fatal(c, m);
    return false;
}

fn fp_wr_8(c: Cpu30&, m: M68kMMU&, ea: i32, v: u32) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { c.d[reg] = v & 0xFF; return true; },
        2 => { wr8(c, m, c.a[reg], v); return true; },
        3 => { let a = c.a[reg]; c.a[reg] = a + 1; wr8(c, m, a, v); return true; },
        4 => { c.a[reg] -= 1; wr8(c, m, c.a[reg], v); return true; },
        5, 6 => { let a = ea_addr(c, m, mode, reg, 1); wr8(c, m, a, v); return true; },
        7 => {
            if reg == 1 { let a = fp_abs_addr(c, m, 1); wr8(c, m, a, v); return true; }
            if reg == 2 { let a = ea_addr(c, m, 7, 2, 1); wr8(c, m, a, v); return true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return false;
}

fn fp_wr_16(c: Cpu30&, m: M68kMMU&, ea: i32, v: u32) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { c.d[reg] = v & 0xFFFF; return true; },
        2 => { wr16(c, m, c.a[reg], v); return true; },
        3 => { let a = c.a[reg]; c.a[reg] = a + 2; wr16(c, m, a, v); return true; },
        4 => { c.a[reg] -= 2; wr16(c, m, c.a[reg], v); return true; },
        5, 6 => { let a = ea_addr(c, m, mode, reg, 2); wr16(c, m, a, v); return true; },
        7 => {
            if reg == 1 { let a = fp_abs_addr(c, m, 1); wr16(c, m, a, v); return true; }
            if reg == 2 { let a = ea_addr(c, m, 7, 2, 2); wr16(c, m, a, v); return true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return false;
}

fn fp_wr_32(c: Cpu30&, m: M68kMMU&, ea: i32, v: u32) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { c.d[reg] = v; return true; },
        1 => { c.a[reg] = v; return true; },
        2 => { wr32(c, m, c.a[reg], v); return true; },
        3 => { let a = c.a[reg]; c.a[reg] = a + 4; wr32(c, m, a, v); return true; },
        4 => { c.a[reg] -= 4; wr32(c, m, c.a[reg], v); return true; },
        5, 6 => { let a = ea_addr(c, m, mode, reg, 4); wr32(c, m, a, v); return true; },
        7 => {
            if reg == 1 { let a = fp_abs_addr(c, m, 1); wr32(c, m, a, v); return true; }
            if reg == 2 { let a = ea_addr(c, m, 7, 2, 4); wr32(c, m, a, v); return true; }
        },
        _ => {},
    }
    fp_fatal(c, m);
    return false;
}

fn fp_wr_64(c: Cpu30&, m: M68kMMU&, ea: i32, v: u64) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    var a: u32 = 0;
    if mode == 2 { a = c.a[reg]; }
    else if mode == 4 { c.a[reg] -= 8; a = c.a[reg]; }
    else if mode == 5 { a = ea_addr(c, m, 5, reg, 4); }
    else { fp_fatal(c, m); return false; }
    wr32(c, m, a, (v >> 32) as! u32);
    wr32(c, m, a + 4, v as! u32);
    return true;
}

// ---- パック 10 進数 ----

fn load_pack(c: Cpu30&, m: M68kMMU&, a: u32) -> Fx80 {
    let dw1 = rd32(c, m, a);
    let dw2 = rd32(c, m, a + 4);
    let dw3 = rd32(c, m, a + 8);
    var s: u8[>..] = [];
    if (dw1 & 0x80000000) != 0 { s.push(45); }
    s.push(((dw1 & 15) + 48) as! u8);
    s.push(46);
    var i = 28;
    while i >= 0 { s.push((((dw2 >> i) & 15) + 48) as! u8); i -= 4; }
    i = 28;
    while i >= 0 { s.push((((dw3 >> i) & 15) + 48) as! u8); i -= 4; }
    s.push(69);
    if (dw1 & 0x40000000) != 0 { s.push(45); }
    s.push((((dw1 >> 24) & 15) + 48) as! u8);
    s.push((((dw1 >> 20) & 15) + 48) as! u8);
    s.push((((dw1 >> 16) & 15) + 48) as! u8);
    return sf::from_f64(sf::dec_to_f64(s));
}

let PKMASK2: u32[18] = [
    0xFFFFFFFF, 0, 0xF0000000, 0xFF000000, 0xFFF00000, 0xFFFF0000,
    0xFFFFF000, 0xFFFFFF00, 0xFFFFFFF0, 0xFFFFFFFF,
    0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF,
    0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF];
let PKMASK3: u32[18] = [
    0xFFFFFFFF, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0xF0000000, 0xFF000000, 0xFFF00000, 0xFFFF0000,
    0xFFFFF000, 0xFFFFFF00, 0xFFFFFFF0, 0xFFFFFFFF];

let PK_BASE: i64 = 32;
let PK_LEN: i64 = 96;

inline fn pk_at(buf: u8[96]&, i: i64) -> i32 { return if i >= 0 && i < PK_LEN { buf[i] } else { 0 }; }
inline fn pk_digit(ch: i32) -> bool { return ch >= 48 && ch <= 57; }

// Musashi は sprintf("%.16e") の文字列を 1 文字ずつ読んで BCD を作る。文字列の外を読む場合
// (k が負で指数が大きいとき、無限大や NaN) は Musashi でも値が決まらない。ここでは 0 として読む。
fn store_pack(c: Cpu30&, m: M68kMMU&, a: u32, k_in: i32, v: Fx80) {
    var str: u8[>..] = [];
    sf::f64_to_e16(sf::to_f64(v), str);
    var buf: u8[96] = [0; 96];
    for i in str.len { if PK_BASE + i < PK_LEN - 1 { buf[PK_BASE + i] = str[i]; } }
    var p = PK_BASE;
    var dw1: u32 = 0;
    var dw2: u32 = 0;
    var dw3: u32 = 0;
    var k: i64 = k_in;
    if pk_at(buf, p) == 45 { p += 1; dw1 = 0x80000000; }
    if pk_at(buf, p) == 43 { p += 1; }
    dw1 |= (pk_at(buf, p) - 48) as! u32;
    p += 1;
    if pk_at(buf, p) == 46 { p += 1; }
    if k <= 0 && k >= -13 {
        var ex: i64 = 0;
        for i in 3 {
            let ch = pk_at(buf, p + 18 + i);
            if pk_digit(ch) { ex = (ex << 4) | (ch - 48); }
        }
        if pk_at(buf, p + 17) == 45 { ex = -ex; }
        k = -k;
        k += ex - 1;
        if pk_at(buf, p + k + 1) >= 53 {
            let at = p + k;
            if at >= 0 && at < PK_LEN { buf[at] = ((buf[at] as! i32 + 1) & 0xFF) as! u8; }
        }
        var j = k + 1;
        while j < 16 { let at = p + j; if at >= 0 && at < PK_LEN { buf[at] = 48; } j += 1; }
        k = 0;
    }
    for i in 8 {
        dw2 <<= 4;
        let ch = pk_at(buf, p);
        if pk_digit(ch) { dw2 |= (ch - 48) as! u32; p += 1; }
    }
    for i in 8 {
        dw3 <<= 4;
        let ch = pk_at(buf, p);
        if pk_digit(ch) { dw3 |= (ch - 48) as! u32; p += 1; }
    }
    if k >= 1 {
        let ki = if k <= 17 { k } else { 17 };
        dw2 &= PKMASK2[ki];
        dw3 &= PKMASK3[ki];
    }
    let e = pk_at(buf, p);
    if e == 101 || e == 69 {
        p += 1;
        if pk_at(buf, p) == 45 { p += 1; dw1 |= 0x40000000; }
        if pk_at(buf, p) == 43 { p += 1; }
        var j: u32 = 0;
        for i in 3 {
            let ch = pk_at(buf, p);
            if pk_digit(ch) { j = (j << 4) | ((ch - 48) as! u32); p += 1; }
        }
        dw1 |= j << 16;
    }
    wr32(c, m, a, dw1);
    wr32(c, m, a + 4, dw2);
    wr32(c, m, a + 8, dw3);
}

fn fp_rd_pack(c: Cpu30&, m: M68kMMU&, ea: i32) -> Fx80, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    if mode == 2 { return load_pack(c, m, c.a[reg]), true; }
    if mode == 3 { let a = c.a[reg]; c.a[reg] = a + 12; return load_pack(c, m, a), true; }
    if mode == 7 && reg == 3 { let a = ea_addr(c, m, 7, 3, 4); return load_pack(c, m, a), true; }
    fp_fatal(c, m);
    return Fx80 {}, false;
}

fn fp_wr_pack(c: Cpu30&, m: M68kMMU&, ea: i32, k: i32, v: Fx80) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    if mode == 2 { store_pack(c, m, c.a[reg], k, v); return true; }
    if mode == 3 { store_pack(c, m, c.a[reg], k, v); c.a[reg] += 12; return true; }
    if mode == 4 { c.a[reg] -= 12; store_pack(c, m, c.a[reg], k, v); return true; }
    fp_fatal(c, m);
    return false;
}

// ---- 命令 ----

fn fx_i(v: i32) -> Fx80 { return sf::from_i32(v); }

fn fpgen(c: Cpu30&, m: M68kMMU&, w2: u32) {
    let ea = c.ir & 0x3F;
    let rm = ((w2 >> 14) & 1) != 0;
    let src: i32 = ((w2 >> 10) & 7) as! i32;
    let dst: i32 = ((w2 >> 7) & 7) as! i32;
    let opmode = w2 & 0x7F;
    var source = Fx80 {};
    if rm {
        match src {
            0 => { let d, ok = fp_rd_32(c, m, ea); if !ok { return; } source = fx_i(d as! i32); },
            1 => { let d, ok = fp_rd_32(c, m, ea); if !ok { return; } source = sf::from_f32(d); },
            2 => {
                let imode = (ea >> 3) & 7;
                let reg = ea & 7;
                let di: u32 = if imode == 5 { c.a[reg] + sext(fetch16(c, m), 2) } else { 0 };
                let v, ok = fp_rd_ext(c, m, imode, reg, di);
                if !ok { return; }
                source = v;
            },
            3 => { let v, ok = fp_rd_pack(c, m, ea); if !ok { return; } source = v; },
            4 => { let d, ok = fp_rd_16(c, m, ea); if !ok { return; } source = fx_i(sext(d, 2) as! i32); },
            5 => { let d, ok = fp_rd_64(c, m, ea); if !ok { return; } source = sf::from_f64(d); },
            6 => { let d, ok = fp_rd_8(c, m, ea); if !ok { return; } source = fx_i(sext(d, 1) as! i32); },
            _ => {
                // FMOVECR: 定数の ROM から読む
                match opmode {
                    0x00 => { source = sf::fx(0x4000, 0xC90FDAA22168C235); },
                    0x0B => { source = sf::fx(0x3FFD, 0x9A209A84FBCFF798); },
                    0x0C => { source = sf::fx(0x4000, 0xADF85458A2BB4A9B); },
                    0x0D => { source = sf::fx(0x3FFF, 0xB8AA3B295C17F0BC); },
                    0x0E => { source = sf::fx(0x3FFD, 0xDE5BD8A937287195); },
                    0x0F => { source = fx_i(0); },
                    0x30 => { source = sf::fx(0x3FFE, 0xB17217F7D1CF79AC); },
                    0x31 => { source = sf::fx(0x4000, 0x935D8DDDAAA8AC17); },
                    0x32 => { source = fx_i(1); },
                    0x33 => { source = fx_i(10); },
                    0x34 => { source = fx_i(100); },
                    _ => { fp_fatal(c, m); return; },
                }
                fp_set(c, dst, source);
                set_cc(c, source);
                c.cyc += 4;
                return;
            },
        }
    } else {
        source = fp_get(c, src);
    }
    if !fp_ok(c, m) { return; }
    match opmode {
        0x00 => { fp_set(c, dst, source); c.cyc += 4; },
        0x01 => { fp_set(c, dst, fx_i(sf::to_i32(source))); },
        0x03 => { fp_set(c, dst, fx_i(sf::to_i32_round_to_zero(source))); },
        0x04 => { fp_set(c, dst, sf::sqrt(source)); c.cyc += 109; },
        0x18 => { fp_set(c, dst, Fx80 { hi: source.hi & 0x7FFF, lo: source.lo }); c.cyc += 3; },
        0x1A => { fp_set(c, dst, Fx80 { hi: source.hi ^ 0x8000, lo: source.lo }); c.cyc += 3; },
        0x1E => {
            // Musashi は符号つき 16 ビットで指数からバイアスを引く (符号のビットも含めて)
            let t = ((source.hi & 0xFFFF) - 0x3FFF) & 0xFFFF;
            fp_set(c, dst, fx_i(sext(t, 2) as! i32));
            c.cyc += 6;
        },
        0x20, 0x60 => { fp_set(c, dst, sf::div(fp_get(c, dst), source)); c.cyc += 43; },
        0x22 => { fp_set(c, dst, sf::add(fp_get(c, dst), source)); c.cyc += 9; },
        0x23, 0x63 => { fp_set(c, dst, sf::mul(fp_get(c, dst), source)); c.cyc += 11; },
        0x25 => { fp_set(c, dst, sf::rem(fp_get(c, dst), source)); c.cyc += 43; },
        0x28 => { fp_set(c, dst, sf::sub(fp_get(c, dst), source)); c.cyc += 9; },
        0x38 => { set_cc(c, sf::sub(fp_get(c, dst), source)); c.cyc += 7; return; },
        0x3A => { set_cc(c, source); c.cyc += 7; return; },
        _ => { fp_fatal(c, m); return; },
    }
    set_cc(c, fp_get(c, dst));
}

fn fmove_out(c: Cpu30&, m: M68kMMU&, w2: u32) {
    let ea = c.ir & 0x3F;
    let src: i32 = ((w2 >> 7) & 7) as! i32;
    let dst = (w2 >> 10) & 7;
    let k: i32 = (w2 & 0x7F) as! i32;
    let v = fp_get(c, src);
    var ok = true;
    match dst {
        0 => { ok = fp_wr_32(c, m, ea, sf::to_i32(v) as! u32); },
        1 => { ok = fp_wr_32(c, m, ea, sf::to_f32(v)); },
        2 => {
            let mode = (ea >> 3) & 7;
            let reg = ea & 7;
            let di: u32 = if mode == 5 { c.a[reg] + sext(fetch16(c, m), 2) } else { 0 };
            ok = fp_wr_ext(c, m, mode, reg, v, di);
        },
        3 => { ok = fp_wr_pack(c, m, ea, if (k & 0x40) != 0 { k | -128 } else { k }, v); },
        4 => { ok = fp_wr_16(c, m, ea, (sf::to_i32(v) as! u32) & 0xFFFF); },
        5 => { ok = fp_wr_64(c, m, ea, sf::to_f64(v)); },
        6 => { ok = fp_wr_8(c, m, ea, (sf::to_i32(v) as! u32) & 0xFF); },
        _ => { ok = fp_wr_pack(c, m, ea, c.d[k >> 4] as! i32, v); },
    }
    if !ok { return; }
    c.cyc += 12;
}

fn fmove_ctrl(c: Cpu30&, m: M68kMMU&, w2: u32) {
    let ea = c.ir & 0x3F;
    let reg = (w2 >> 10) & 7;
    if ((w2 >> 13) & 1) != 0 {
        if (reg & 4) != 0 { if !fp_wr_32(c, m, ea, c.fpcr) { return; } }
        if (reg & 2) != 0 { if !fp_wr_32(c, m, ea, c.fpsr) { return; } }
        if (reg & 1) != 0 { if !fp_wr_32(c, m, ea, c.fpiar) { return; } }
    } else {
        if (reg & 4) != 0 {
            let v, ok = fp_rd_32(c, m, ea);
            if !ok || !fp_ok(c, m) { return; }
            c.fpcr = v;
            c.fp_round = (v >> 4) & 3;
            sf::g_round = c.fp_round as! i32;
        }
        if (reg & 2) != 0 { let v, ok = fp_rd_32(c, m, ea); if !ok || !fp_ok(c, m) { return; } c.fpsr = v; }
        if (reg & 1) != 0 { let v, ok = fp_rd_32(c, m, ea); if !ok || !fp_ok(c, m) { return; } c.fpiar = v; }
    }
    c.cyc += 10;
}

fn fmovem(c: Cpu30&, m: M68kMMU&, w2: u32) {
    let ea = c.ir & 0x3F;
    let mode = (w2 >> 11) & 3;
    let list = w2 & 0xFF;
    let imode = (ea >> 3) & 7;
    let reg = ea & 7;
    if ((w2 >> 13) & 1) != 0 {
        if mode != 0 && mode != 2 { fp_fatal(c, m); return; }
        let di_mode = imode == 5;
        var di: u32 = if di_mode { c.a[reg] + sext(fetch16(c, m), 2) } else { 0 };
        for i in 8 {
            if (list & (1 << i)) == 0 { continue; }
            let r: i32 = (if mode == 2 { 7 - i } else { i }) as! i32;
            if !fp_wr_ext(c, m, imode, reg, fp_get(c, r), di) { return; }
            c.cyc += 2;
            if di_mode { di += 12; }
        }
    } else {
        if mode != 2 { fp_fatal(c, m); return; }
        let di_mode = imode == 5;
        var di: u32 = if di_mode { c.a[reg] + sext(fetch16(c, m), 2) } else { 0 };
        for i in 8 {
            if (list & (1 << i)) == 0 { continue; }
            let v, ok = fp_rd_ext(c, m, imode, reg, di);
            if !ok || !fp_ok(c, m) { return; }
            fp_set(c, (7 - i) as! i32, v);
            c.cyc += 2;
            if di_mode { di += 12; }
        }
    }
}

fn fscc(c: Cpu30&, m: M68kMMU&) {
    let cond: i32 = (fetch16(c, m) & 0x3F) as! i32;
    let t = fp_cond(c, cond);
    let v: u32 = if t { 0xFF } else { 0 };
    let mode = (c.ir >> 3) & 7;
    let r = c.ir & 7;
    if mode == 0 {
        c.d[r] = (c.d[r] & 0xFFFFFF00) | v;
    } else if mode == 5 {
        let a = c.a[r] + sext(fetch16(c, m), 2);
        wr8(c, m, a, v);
    } else {
        fp_fatal(c, m);
        return;
    }
    c.cyc += 7;
}

fn fbcc16(c: Cpu30&, m: M68kMMU&) {
    let off = sext(fetch16(c, m), 2);
    if fp_cond(c, c.ir & 0x3F) { c.pc += sext((off - 2) & 0xFFFF, 2); }
    c.cyc += 7;
}

fn fbcc32(c: Cpu30&, m: M68kMMU&) {
    let off = fetch32(c, m);
    if fp_cond(c, c.ir & 0x3F) { c.pc += off - 4; }
    c.cyc += 7;
}

fn fpu_op0(c: Cpu30&, m: M68kMMU&) {
    c.fpu_just_reset = false;
    sf::g_round = c.fp_round as! i32;
    match (c.ir >> 6) & 3 {
        0 => {
            let w2 = fetch16(c, m);
            match (w2 >> 13) & 7 {
                0, 2 => { fpgen(c, m, w2); },
                3 => { fmove_out(c, m, w2); },
                4, 5 => { fmove_ctrl(c, m, w2); },
                6, 7 => { fmovem(c, m, w2); },
                _ => { fp_fatal(c, m); },
            }
        },
        1 => { fscc(c, m); },
        2 => { fbcc16(c, m); },
        _ => { fbcc32(c, m); },
    }
}

fn perform_fsave(c: Cpu30&, m: M68kMMU&, a: u32, inc: bool) {
    if inc {
        wr32(c, m, a, 0x1F180000);
        wr32(c, m, a + 4, 0); wr32(c, m, a + 8, 0); wr32(c, m, a + 12, 0); wr32(c, m, a + 16, 0); wr32(c, m, a + 20, 0);
        wr32(c, m, a + 24, 0x70000000);
    } else {
        wr32(c, m, a, 0x70000000);
        wr32(c, m, a - 4, 0); wr32(c, m, a - 8, 0); wr32(c, m, a - 12, 0); wr32(c, m, a - 16, 0); wr32(c, m, a - 20, 0);
        wr32(c, m, a - 24, 0x1F180000);
    }
}

fn frestore_null(c: Cpu30&) {
    c.fpcr = 0;
    c.fpsr = 0;
    c.fpiar = 0;
    for i in 8 { c.fp_hi[i] = 0x7FFF; c.fp_lo[i] = 0xFFFFFFFFFFFFFFFF; }
    c.fpu_just_reset = true;
}

fn fpu_op1(c: Cpu30&, m: M68kMMU&) {
    let mode = (c.ir >> 3) & 7;
    let reg = c.ir & 7;
    match (c.ir >> 6) & 3 {
        0 => {
            // FSAVE
            if mode == 3 {
                let a = c.a[reg];
                c.a[reg] = a + 4;
                if c.fpu_just_reset { wr32(c, m, a, 0); }
                else { c.a[reg] += 24; perform_fsave(c, m, a, true); }
            } else if mode == 4 {
                c.a[reg] -= 4;
                let a = c.a[reg];
                if c.fpu_just_reset { wr32(c, m, a, 0); }
                else { c.a[reg] -= 24; perform_fsave(c, m, a, false); }
            } else {
                fp_fatal(c, m);
            }
        },
        1 => {
            // FRESTORE
            if mode == 2 || mode == 3 {
                let a = c.a[reg];
                if mode == 3 { c.a[reg] = a + 4; }
                let t = rd32(c, m, a);
                if !fp_ok(c, m) { return; }
                if (t & 0xFF000000) != 0 {
                    c.fpu_just_reset = false;
                    if mode == 3 {
                        let kind = t & 0x00FF0000;
                        if kind == 0x00180000 { c.a[reg] += 24; }
                        else if kind == 0x00380000 { c.a[reg] += 56; }
                        else if kind == 0x00B40000 { c.a[reg] += 180; }
                    }
                } else {
                    frestore_null(c);
                }
            } else {
                fp_fatal(c, m);
            }
        },
        _ => { fp_fatal(c, m); },
    }
}
