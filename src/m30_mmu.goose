// MC68030 の PMMU (PMOVE と番地の変換) と、68040 の MMU (MOVEC で書くレジスタと番地の変換)。arcl_windows_x68k の Musashi (m68kmmu.h、030 の表引きを使わない形) と同じ範囲:
//   - PMOVE で TC、SRP、CRP、TT0、TT1、MMUSR を読み書きする。PFLUSH、PLOAD、PTEST、PVALID は何もしない。
//   - TC の E が立っている間、データの読み書きの番地を表 (最大 3 段、ATC なし) で変換する。
//   - 不正な記述子に当たると例外にせず、PMMU を止めて番地をそのまま使う。
//   - PMOVE の実効アドレスは Musashi の FPU の補助関数と同じ範囲だけ受け付け、ほかは F ライン例外。
//
// 元の m68kmmu.h (MAME): Copyright R. Belmont, Hans Ostermeyer, Sven Schnelle。BSD-3-Clause。
// 条件の本文は COPYING.mame にある。

import .m30_bus;
import .m30_cpu;
namespace m30;

struct Pmmu30 {
    enabled: bool = false,
    tc: u32 = 0,
    srp_limit: u32 = 0,
    srp_aptr: u32 = 0,
    crp_limit: u32 = 0,
    crp_aptr: u32 = 0,
    tt0: u32 = 0,
    tt1: u32 = 0,
    mmusr: u32 = 0,
    // 68040 (TC は上の tc を使う。bit 15 で変換、bit 14 で 8K のページ)
    urp: u32 = 0,
    srp40: u32 = 0,
    itt0: u32 = 0,
    itt1: u32 = 0,
    dtt0: u32 = 0,
    dtt1: u32 = 0,
    mmusr40: u32 = 0,
}

var g_pm: Pmmu30 = Pmmu30 {};

// 番地を変換するか。68040 は TC の E が落ちていても透過変換 (TTx) を見る (Musashi と同じ)。
inline fn mmu_on() -> bool {
    return g_pm.enabled || (g_m40 && ((g_pm.itt0 | g_pm.itt1 | g_pm.dtt0 | g_pm.dtt1) & 0x8000) != 0);
}

// リセット: PMMU を止め、68030 では TC と TT0 / TT1 の有効ビットも落とす (ほかのレジスタは残す)。
fn pmmu_reset() {
    g_pm.enabled = false;
    if g_m40 { return; }
    g_pm.tc &= 0x7FFFFFFF;
    g_pm.tt0 &= ~0x8000;
    g_pm.tt1 &= ~0x8000;
}

fn tt_match(tt: u32, addr: u32, fc: u32, read: bool) -> bool {
    let addr_mask = ~(((tt & 0x00FF0000) << 8) | 0x00FFFFFF);
    let fc_mask = ~(tt & 7) & 7;
    if (tt & 0x8000) == 0 || ((addr ^ tt) & addr_mask) != 0 || ((fc ^ (tt >> 4)) & fc_mask) != 0 { return false; }
    return (tt & 0x100) != 0 || (read == ((tt & 0x200) != 0));
}

fn tindex(addr: u32, consumed: u32, bits: u32) -> u32 {
    if bits == 0 || consumed + bits > 32 { return 0; }
    return (addr >> (32 - consumed - bits)) & (((1 as! u32) << bits) - 1);
}

fn keep_low(addr: u32, shift: u32) -> u32 { return if shift >= 32 { 0 } else { (addr << shift) >> shift }; }

// 論理番地を物理番地に変える。表を読むのは物理番地で、変換しない。
fn translate(m: M68kMMU&, addr: u32, fc: u32, read: bool) -> u32 {
    // バスが失敗したあとの読み書きは捨てられる。Musashi はそこで命令を打ち切るので、表も引かない。
    if bus_fault(m) { return addr; }
    if g_m40 { return translate40(m, addr, fc, read); }
    let p .= g_pm;
    if fc == 7 || tt_match(p.tt0, addr, fc, read) || tt_match(p.tt1, addr, fc, read) { return addr; }
    var root_aptr = p.crp_aptr;
    var root_limit = p.crp_limit;
    if (p.tc & 0x02000000) != 0 && (fc & 4) != 0 { root_aptr = p.srp_aptr; root_limit = p.srp_limit; }
    let is = (p.tc >> 16) & 15;
    let abits = (p.tc >> 12) & 15;
    let bbits = (p.tc >> 8) & 15;
    let cbits = (p.tc >> 4) & 15;
    var entry: u32 = 0;
    var mode: u32 = 0;
    var tofs = tindex(addr, is, abits);
    match root_limit & 3 {
        2 => { entry = bus_r32(m, tofs * 4 + (root_aptr & 0xFFFFFFFC)); mode = entry & 3; },
        3 => {
            let e2 = bus_r32(m, tofs * 8 + (root_aptr & 0xFFFFFFFC));
            entry = bus_r32(m, tofs * 8 + (root_aptr & 0xFFFFFFFC) + 4);
            mode = e2 & 3;
        },
        _ => { if !bus_fault(m) { p.enabled = false; } return addr; },
    }
    if bus_fault(m) { return addr; } // 表の読み込みが失敗した: Musashi はここで打ち切る (PMMU は止めない)
    // 2 段目、3 段目
    var consumed = is + abits;
    let level_bits: u32[2] = [bbits, cbits];
    for lv in 2 {
        tofs = tindex(addr, consumed, level_bits[lv]);
        let tptr = entry & 0xFFFFFFF0;
        match mode {
            1 => { return keep_low(addr, consumed) + (entry & 0xFFFFFF00); },
            2 => { entry = bus_r32(m, tofs * 4 + tptr); mode = entry & 3; },
            3 => {
                let e2 = bus_r32(m, tofs * 8 + tptr);
                entry = bus_r32(m, tofs * 8 + tptr + 4);
                mode = e2 & 3;
            },
            _ => { if !bus_fault(m) { p.enabled = false; } return addr; },
        }
        if bus_fault(m) { return addr; }
        consumed += level_bits[lv];
    }
    if mode == 1 { return keep_low(addr, consumed) + (entry & 0xFFFFFF00); }
    if bus_fault(m) { return addr; }
    p.enabled = false;
    return addr;
}

// 68040 の透過変換: 上位 8 ビットを比べ、bit 13-14 で S / U を選ぶ (Musashi の fcmask / fcmatch)。
fn tt40_match(tt: u32, addr: u32, fc: u32) -> bool {
    if (tt & 0x8000) == 0 { return false; }
    let mask = (~((tt >> 16) & 0xFF) & 0xFF) << 24;
    if (addr & mask) != (tt & mask) { return false; }
    let s = (tt >> 13) & 3;
    let fm: u32 = if s < 2 { 4 } else { 0 };
    let fv: u32 = if s == 1 { 4 } else { 0 };
    return (fc & fm) == fv;
}

// 68040 の番地の変換 (Musashi の pmmu_translate_addr_040: MAME から移した 4K / 8K の 3 段の表)。
// 表に当たらないとき、無効な記述子、書き込み禁止に当たったときは例外にせず番地をそのまま使う。
fn translate40(m: M68kMMU&, addr: u32, fc: u32, read: bool) -> u32 {
    let p .= g_pm;
    var tt0: u32 = 0;
    var tt1: u32 = 0;
    if (fc & 1) != 0 { tt0 = p.dtt0; tt1 = p.dtt1; }
    else if (fc & 2) != 0 { tt0 = p.itt0; tt1 = p.itt1; }
    else { return addr; }
    if tt40_match(tt0, addr, fc) || tt40_match(tt1, addr, fc) { return addr; }
    if !p.enabled { return addr; }
    let root_ptr = (if (fc & 4) != 0 { p.srp40 } else { p.urp }) + (((addr >> 25) & 0x7F) << 2);
    var root = bus_r32(m, root_ptr);
    if (root & 2) == 0 { return addr; }
    if (root & 8) == 0 { root |= 8; bus_w32(m, root_ptr, root); }
    let ptr_ptr = (root & ~0x1FF) + (((addr >> 18) & 0x7F) << 2);
    var ptr = bus_r32(m, ptr_ptr);
    if (ptr & 8) == 0 { ptr |= 8; bus_w32(m, ptr_ptr, ptr); }
    if !read && ((root & 4) != 0 || (ptr & 4) != 0) { return addr; }
    if (ptr & 2) == 0 { return addr; }
    let big = (p.tc & 0x4000) != 0;
    var page_idx: u32 = 0;
    var page: u32 = 0;
    if big { page_idx = (addr >> 13) & 0x1F; page = addr & 0x1FFF; ptr &= ~0x7F; }
    else { page_idx = (addr >> 12) & 0x3F; page = addr & 0xFFF; ptr &= ~0xFF; }
    var page_ptr = ptr + (page_idx << 2);
    var pe = bus_r32(m, page_ptr);
    if (pe & 3) == 2 {
        page_ptr = pe & ~3;
        pe = bus_r32(m, page_ptr);
        if (pe & 3) == 2 { pe = 0; }
    }
    if (!read && (pe & 4) != 0) || ((pe & 0x80) != 0 && (fc & 4) == 0) { return addr; }
    if (pe & 3) == 0 { return addr; }
    let pmask: u32 = if big { 0xFFFFE000 } else { 0xFFFFF000 };
    let out = (pe & pmask) | page;
    pe |= 8;
    if !read { pe |= 0x10; }
    bus_w32(m, page_ptr, pe);
    return out;
}

fn tc_valid(tc: u32) -> bool {
    let ps = (tc >> 20) & 15;
    var total = ps + ((tc >> 16) & 15);
    if ps < 8 { return false; }
    for k in 4 {
        let bits = (tc >> ((12 - 4 * k) as! u32)) & 15;
        if bits == 0 { break; }
        total += bits;
    }
    return total == 32;
}

// Musashi の FPU の補助関数で扱えない実効アドレス: F ライン例外で命令を打ち切る。
// (Musashi は命令の残りを飛ばすので、命令の表のサイクルも足さない。)
// g_ea_fatal は試験用の印 (Musashi はこのあと同じ呼び出しの中でもう 1 命令進める)。
var g_ea_fatal = false;

fn ea_fatal(c: Cpu30&, m: M68kMMU&) {
    line1111(c, m);
    c.cyc -= op_cycles(c.ir);
    g_ea_fatal = true;
}

// 戻り値の 2 つ目が false なら打ち切った。
fn read_ea_32(c: Cpu30&, m: M68kMMU&, ea: i32) -> u32, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { return c.d[reg], true; },
        2 => { return rd32(c, m, c.a[reg]), true; },
        3, 5, 6 => { return rd32(c, m, ea_addr(c, m, mode, reg, 4)), true; },
        7 => {
            if reg == 0 { let a = fetch16(c, m); return rd32(c, m, a), true; }
            if reg == 1 { let a = fetch32(c, m); return rd32(c, m, a), true; }
            if reg == 2 { return rd32(c, m, ea_addr(c, m, 7, 2, 4)), true; }
            if reg == 4 { return fetch32(c, m), true; }
        },
        _ => {},
    }
    ea_fatal(c, m);
    return 0, false;
}

fn write_ea_32(c: Cpu30&, m: M68kMMU&, ea: i32, v: u32) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { c.d[reg] = v; return true; },
        1 => { c.a[reg] = v; return true; },
        2 => { wr32(c, m, c.a[reg], v); return true; },
        3, 4, 5, 6 => { let a = ea_addr(c, m, mode, reg, 4); wr32(c, m, a, v); return true; },
        7 => {
            if reg == 1 { let a = fetch32(c, m); wr32(c, m, a, v); return true; }
            if reg == 2 { let a = ea_addr(c, m, 7, 2, 4); wr32(c, m, a, v); return true; }
        },
        _ => {},
    }
    ea_fatal(c, m);
    return false;
}

fn read_ea_16(c: Cpu30&, m: M68kMMU&, ea: i32) -> u32, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { return c.d[reg] & 0xFFFF, true; },
        2 => { return rd16(c, m, c.a[reg]), true; },
        5, 6 => { return rd16(c, m, ea_addr(c, m, mode, reg, 2)), true; },
        7 => {
            if reg == 0 { let a = fetch16(c, m); return rd16(c, m, a), true; }
            if reg == 1 { let a = fetch32(c, m); return rd16(c, m, a), true; }
            if reg == 4 { return fetch16(c, m), true; }
        },
        _ => {},
    }
    ea_fatal(c, m);
    return 0, false;
}

fn write_ea_16(c: Cpu30&, m: M68kMMU&, ea: i32, v: u32) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    match mode {
        0 => { c.d[reg] = v & 0xFFFF; return true; },
        2 => { wr16(c, m, c.a[reg], v); return true; },
        3, 4, 5, 6 => { let a = ea_addr(c, m, mode, reg, 2); wr16(c, m, a, v); return true; },
        7 => {
            if reg == 1 { let a = fetch32(c, m); wr16(c, m, a, v); return true; }
            if reg == 2 { let a = ea_addr(c, m, 7, 2, 2); wr16(c, m, a, v); return true; }
        },
        _ => {},
    }
    ea_fatal(c, m);
    return false;
}

// 64 ビット (SRP、CRP)。上位が限界、下位が表の番地。
fn read_ea_64(c: Cpu30&, m: M68kMMU&, ea: i32) -> u32, u32, bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    var a: u32 = 0;
    if mode == 7 && (reg == 0 || reg == 1) {
        a = if reg == 1 { fetch32(c, m) } else { sext(fetch16(c, m), 2) };
    } else if mode == 2 {
        a = c.a[reg];
    } else if mode == 3 {
        a = c.a[reg];
        c.a[reg] += 8;
    } else if mode == 5 {
        a = ea_addr(c, m, 5, reg, 4);
    } else if mode == 7 && reg == 4 {
        let hi = fetch32(c, m);
        let lo = fetch32(c, m);
        return hi, lo, true;
    } else if mode == 7 && reg == 2 {
        a = ea_addr(c, m, 7, 2, 4);
    } else {
        ea_fatal(c, m);
        return 0, 0, false;
    }
    let hi = rd32(c, m, a);
    let lo = rd32(c, m, a + 4);
    return hi, lo, true;
}

fn write_ea_64(c: Cpu30&, m: M68kMMU&, ea: i32, hi: u32, lo: u32) -> bool {
    let mode = (ea >> 3) & 7;
    let reg = ea & 7;
    var a: u32 = 0;
    if mode == 7 && (reg == 0 || reg == 1) {
        a = if reg == 1 { fetch32(c, m) } else { sext(fetch16(c, m), 2) };
    } else if mode == 2 {
        a = c.a[reg];
    } else if mode == 4 {
        c.a[reg] -= 8;
        a = c.a[reg];
    } else if mode == 5 {
        a = ea_addr(c, m, 5, reg, 4);
    } else {
        ea_fatal(c, m);
        return false;
    }
    wr32(c, m, a, hi);
    wr32(c, m, a + 4, lo);
    return true;
}

// F000-F1FF (コプロセッサ ID 0)。
fn pmmu_op(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    if (op & 0xFFC0) == 0xF0C0 || (op & 0xFFC0) == 0xF080 { return; }
    if ((op >> 9) & 7) != 0 { return; }
    let modes = fetch16(c, m);
    let ea = op & 0x3F;
    if (modes & 0xFDE0) == 0x2000 { return; }          // PLOAD
    if (modes & 0xE200) == 0x2000 { return; }          // PFLUSH
    if modes == 0xA000 || modes == 0x2800 || (modes & 0xFFF8) == 0x2C00 { return; }   // PFLUSHR, PVALID
    if (modes & 0xE000) == 0x8000 { return; }          // PTEST
    let kind = (modes >> 13) & 7;
    let p .= g_pm;
    if kind == 0 {
        // TT0 / TT1
        let which = (modes >> 10) & 7;
        if which != 2 && which != 3 { return; }
        if (modes & 0x200) != 0 {
            write_ea_32(c, m, ea, if which == 2 { p.tt0 } else { p.tt1 });
        } else {
            let v, ok = read_ea_32(c, m, ea);
            if !ok || bus_fault(m) { return; } // 読み込みが失敗したら Musashi はここで打ち切る
            if which == 2 { p.tt0 = v; } else { p.tt1 = v; }
        }
        return;
    }
    if kind == 2 {
        let reg = (modes >> 10) & 7;
        if (modes & 0x200) != 0 {
            if reg == 0 { write_ea_32(c, m, ea, p.tc); }
            else if reg == 2 { write_ea_64(c, m, ea, p.srp_limit, p.srp_aptr); }
            else if reg == 3 { write_ea_64(c, m, ea, p.crp_limit, p.crp_aptr); }
            return;
        }
        if reg == 0 {
            let v, ok = read_ea_32(c, m, ea);
            if !ok || bus_fault(m) { return; } // 読み込みが失敗したら Musashi はここで打ち切る
            p.tc = v;
            if (v & 0x80000000) != 0 {
                if !tc_valid(v) {
                    p.tc = v & 0x7FFFFFFF;
                    p.enabled = false;
                    exception_trap(c, m, 56);
                    return;
                }
                p.enabled = true;
            } else {
                p.enabled = false;
            }
        } else if reg == 2 || reg == 3 {
            let hi, lo, ok = read_ea_64(c, m, ea);
            if !ok || bus_fault(m) { return; } // 読み込みが失敗したら Musashi はここで打ち切る
            if reg == 2 { p.srp_limit = hi; p.srp_aptr = lo; } else { p.crp_limit = hi; p.crp_aptr = lo; }
            if (hi & 3) == 0 { exception_trap(c, m, 56); }
        }
        return;
    }
    if kind == 3 {
        if (modes & 0x200) != 0 { write_ea_16(c, m, ea, p.mmusr); }
        else {
            let v, ok = read_ea_16(c, m, ea);
            if ok && !bus_fault(m) { p.mmusr = v; }
        }
    }
}
