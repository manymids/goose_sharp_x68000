// MC68030 の命令。命令表 (m30_tables.goose) が命令の種類ごとにここの関数を呼ぶ。
// 動きは Musashi (arcl_windows_x68k の 68030) に合わせてある。

import std;
import .m30_bus;
import .m30_cpu;
import .m40_fpu;
namespace m30;

inline fn ea_mode(op: i32) -> i32 { return (op >> 3) & 7; }
inline fn ea_reg(op: i32) -> i32 { return op & 7; }
inline fn rx(op: i32) -> i32 { return (op >> 9) & 7; }
fn sz76(op: i32) -> i32 { let s = (op >> 6) & 3; return if s == 0 { 1 } else if s == 1 { 2 } else { 4 }; }

// ---- 加減算 ----

fn x_add_er(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let dst = c.d[rx(op)] & msk(size);
    let res = src + dst;
    flags_add(c, size, src, dst, res, true);
    dput(c, rx(op), size, res);
}

fn x_add_re(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), size);
    let src = c.d[rx(op)] & msk(size);
    let dst = rd(c, m, ea, size);
    let res = src + dst;
    flags_add(c, size, src, dst, res, true);
    wr(c, m, ea, size, res);
}

fn x_sub_er(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let dst = c.d[rx(op)] & msk(size);
    let res = dst - src;
    flags_sub(c, size, src, dst, res, true);
    dput(c, rx(op), size, res);
}

fn x_sub_re(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), size);
    let src = c.d[rx(op)] & msk(size);
    let dst = rd(c, m, ea, size);
    let res = dst - src;
    flags_sub(c, size, src, dst, res, true);
    wr(c, m, ea, size, res);
}

fn adda_src(c: Cpu30&, m: M68kMMU&, op: i32) -> u32 {
    let size: i32 = if (op & 0x100) != 0 { 4 } else { 2 };
    let v = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    return if size == 2 { sext(v, 2) } else { v };
}

fn x_adda(c: Cpu30&, m: M68kMMU&, op: i32) { let s = adda_src(c, m, op); c.a[rx(op)] += s; }
fn x_suba(c: Cpu30&, m: M68kMMU&, op: i32) { let s = adda_src(c, m, op); c.a[rx(op)] -= s; }

fn x_cmpa(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = adda_src(c, m, op);
    let dst = c.a[rx(op)];
    flags_sub(c, 4, src, dst, dst - src, false);
}

// ADDI / SUBI / ANDI / ORI / EORI / CMPI の行き先。kind: 0 add, 1 sub, 2 and, 3 or, 4 eor, 5 cmp
fn imm_op(c: Cpu30&, m: M68kMMU&, op: i32, kind: i32) {
    let size = sz76(op);
    let src = imm(c, m, size);
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    var ea: u32 = 0;
    var dst: u32 = 0;
    if mode == 0 {
        dst = c.d[reg] & msk(size);
    } else {
        ea = ea_addr(c, m, mode, reg, size);
        dst = rd(c, m, ea, size);
    }
    let old_sr = c.sr;
    var res: u32 = 0;
    match kind {
        0 => { res = dst + src; flags_add(c, size, src, dst, res, true); },
        1 => { res = dst - src; flags_sub(c, size, src, dst, res, true); },
        2 => { res = dst & src; set_nz(c, size, res); },
        3 => { res = dst | src; set_nz(c, size, res); },
        4 => { res = dst ^ src; set_nz(c, size, res); },
        _ => { flags_sub(c, size, src, dst, dst - src, false); return; },
    }
    if mode == 0 { dput(c, reg, size, res); }
    else if kind == 3 || kind == 4 { wr_then_flags(c, m, ea, size, res, old_sr); }   // Musashi は ORI/EORI だけ書いてからフラグ
    else { wr(c, m, ea, size, res); }
}

// 書き込みが失敗したとき例外に積む SR を Musashi に合わせる: フラグを変える前の SR で書く。
// (Musashi は命令によってフラグと書き込みの順が違い、読んだあと書き込みだけ失敗すると積む SR が変わる。)
fn wr_then_flags(c: Cpu30&, m: M68kMMU&, ea: u32, size: i32, res: u32, old_sr: u32) {
    let new_sr = c.sr;
    c.sr = old_sr;
    wr(c, m, ea, size, res);
    c.sr = new_sr;
}

fn x_addi(c: Cpu30&, m: M68kMMU&, op: i32) { imm_op(c, m, op, 0); }
fn x_subi(c: Cpu30&, m: M68kMMU&, op: i32) { imm_op(c, m, op, 1); }
fn x_andi(c: Cpu30&, m: M68kMMU&, op: i32) { imm_op(c, m, op, 2); }
fn x_ori(c: Cpu30&, m: M68kMMU&, op: i32) { imm_op(c, m, op, 3); }
fn x_eori(c: Cpu30&, m: M68kMMU&, op: i32) { imm_op(c, m, op, 4); }

fn x_cmpi(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = imm(c, m, size);
    let dst = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    flags_sub(c, size, src, dst, dst - src, false);
}

fn quick_op(c: Cpu30&, m: M68kMMU&, op: i32, sub: bool) {
    let size = sz76(op);
    let src: u32 = ((((op >> 9) - 1) & 7) + 1) as! u32;
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    if mode == 1 {
        if sub { c.a[reg] -= src; } else { c.a[reg] += src; }
        return;
    }
    var ea: u32 = 0;
    var dst: u32 = 0;
    if mode == 0 { dst = c.d[reg] & msk(size); } else { ea = ea_addr(c, m, mode, reg, size); dst = rd(c, m, ea, size); }
    var res: u32 = 0;
    if sub { res = dst - src; flags_sub(c, size, src, dst, res, true); }
    else { res = dst + src; flags_add(c, size, src, dst, res, true); }
    if mode == 0 { dput(c, reg, size, res); } else { wr(c, m, ea, size, res); }
}

fn x_addq(c: Cpu30&, m: M68kMMU&, op: i32) { quick_op(c, m, op, false); }
fn x_subq(c: Cpu30&, m: M68kMMU&, op: i32) { quick_op(c, m, op, true); }

fn x_addx_rr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = c.d[ea_reg(op)] & msk(size);
    let dst = c.d[rx(op)] & msk(size);
    let res = src + dst + xbit(c);
    flags_addx(c, size, src, dst, res, false);
    dput(c, rx(op), size, res);
}

fn x_subx_rr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = c.d[ea_reg(op)] & msk(size);
    let dst = c.d[rx(op)] & msk(size);
    let res = dst - src - xbit(c);
    flags_addx(c, size, src, dst, res, true);
    dput(c, rx(op), size, res);
}

fn x_addx_mm(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = rd(c, m, ea_addr(c, m, 4, ea_reg(op), size), size);
    let ea = ea_addr(c, m, 4, rx(op), size);
    let dst = rd(c, m, ea, size);
    let res = src + dst + xbit(c);
    flags_addx(c, size, src, dst, res, false);
    wr(c, m, ea, size, res);
}

fn x_subx_mm(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = rd(c, m, ea_addr(c, m, 4, ea_reg(op), size), size);
    let ea = ea_addr(c, m, 4, rx(op), size);
    let dst = rd(c, m, ea, size);
    let res = dst - src - xbit(c);
    flags_addx(c, size, src, dst, res, true);
    wr(c, m, ea, size, res);
}

fn x_cmp(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let dst = c.d[rx(op)] & msk(size);
    flags_sub(c, size, src, dst, dst - src, false);
}

fn x_cmpm(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let src = rd(c, m, ea_addr(c, m, 3, ea_reg(op), size), size);
    let dst = rd(c, m, ea_addr(c, m, 3, rx(op), size), size);
    flags_sub(c, size, src, dst, dst - src, false);
}

// ---- 論理演算 ----

fn logic_er(c: Cpu30&, m: M68kMMU&, op: i32, kind: i32) {
    let size = sz76(op);
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let dst = c.d[rx(op)];
    let res = if kind == 0 { dst & src } else { dst | src };
    dput(c, rx(op), size, res);
    set_nz(c, size, res);
}

fn logic_re(c: Cpu30&, m: M68kMMU&, op: i32, kind: i32) {
    let size = sz76(op);
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    let src = c.d[rx(op)];
    if mode == 0 {
        // EOR Dn,Dn
        let res = c.d[reg] ^ src;
        dput(c, reg, size, res);
        set_nz(c, size, res);
        return;
    }
    let ea = ea_addr(c, m, mode, reg, size);
    let dst = rd(c, m, ea, size);
    let res = if kind == 0 { dst & src } else if kind == 1 { dst | src } else { dst ^ src };
    if kind == 0 { set_nz(c, size, res); wr(c, m, ea, size, res); return; }   // Musashi は AND だけフラグが先
    wr(c, m, ea, size, res);
    set_nz(c, size, res);
}

fn x_and_er(c: Cpu30&, m: M68kMMU&, op: i32) { logic_er(c, m, op, 0); }
fn x_or_er(c: Cpu30&, m: M68kMMU&, op: i32) { logic_er(c, m, op, 1); }
fn x_and_re(c: Cpu30&, m: M68kMMU&, op: i32) { logic_re(c, m, op, 0); }
fn x_or_re(c: Cpu30&, m: M68kMMU&, op: i32) { logic_re(c, m, op, 1); }
fn x_eor(c: Cpu30&, m: M68kMMU&, op: i32) { logic_re(c, m, op, 2); }

fn ccr_of(c: Cpu30&) -> u32 { return c.sr & 0x1F; }

fn x_andi_toc(c: Cpu30&, m: M68kMMU&, op: i32) { let v = imm(c, m, 1); set_ccr(c, ccr_of(c) & v); }
fn x_ori_toc(c: Cpu30&, m: M68kMMU&, op: i32) { let v = imm(c, m, 1); set_ccr(c, ccr_of(c) | v); }
fn x_eori_toc(c: Cpu30&, m: M68kMMU&, op: i32) { let v = imm(c, m, 1); set_ccr(c, ccr_of(c) ^ v); }

fn x_andi_tos(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let v = fetch16(c, m);
    set_sr(c, c.sr & v);
}

fn x_ori_tos(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let v = fetch16(c, m);
    set_sr(c, c.sr | v);
}

fn x_eori_tos(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let v = fetch16(c, m);
    set_sr(c, c.sr ^ v);
}

// ---- 1 オペランド ----

// Dn か メモリのどちらかを読み書きする命令の共通部分。
fn unary(c: Cpu30&, m: M68kMMU&, op: i32, size: i32, kind: i32) {
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    var ea: u32 = 0;
    var dst: u32 = 0;
    if mode == 0 { dst = c.d[reg] & msk(size); } else { ea = ea_addr(c, m, mode, reg, size); dst = rd(c, m, ea, size); }
    let old_sr = c.sr;
    var res: u32 = 0;
    match kind {
        0 => { res = 0 - dst; flags_sub(c, size, dst, 0, res, true); },     // NEG
        1 => { res = 0 - dst - xbit(c); flags_addx(c, size, dst, 0, res, true); },  // NEGX
        _ => { res = ~dst; set_nz(c, size, res); },                        // NOT
    }
    if mode == 0 { dput(c, reg, size, res); }
    else if kind == 2 { wr_then_flags(c, m, ea, size, res, old_sr); }   // Musashi は NOT だけ書いてからフラグ
    else { wr(c, m, ea, size, res); }
}

fn x_neg(c: Cpu30&, m: M68kMMU&, op: i32) { unary(c, m, op, sz76(op), 0); }
fn x_negx(c: Cpu30&, m: M68kMMU&, op: i32) { unary(c, m, op, sz76(op), 1); }
fn x_not(c: Cpu30&, m: M68kMMU&, op: i32) { unary(c, m, op, sz76(op), 2); }

fn x_clr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let mode = ea_mode(op);
    if mode == 0 { dput(c, ea_reg(op), size, 0); }
    else { wr(c, m, ea_addr(c, m, mode, ea_reg(op), size), size, 0); }
    c.sr = (c.sr & ~(M30_SR_N | M30_SR_V | M30_SR_C)) | M30_SR_Z;
}

fn x_tst(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size = sz76(op);
    let v = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    set_nz(c, size, v);
}

fn x_ext(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = ea_reg(op);
    if (op & 0x40) == 0 {
        let v = sext(c.d[r] & 0xFF, 1) & 0xFFFF;
        dput(c, r, 2, v);
        set_nz(c, 2, v);
    } else {
        c.d[r] = sext(c.d[r] & 0xFFFF, 2);
        set_nz(c, 4, c.d[r]);
    }
}

fn x_extb(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = ea_reg(op);
    c.d[r] = sext(c.d[r] & 0xFF, 1);
    set_nz(c, 4, c.d[r]);
}

fn x_swap(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = ea_reg(op);
    c.d[r] = (c.d[r] << 16) | (c.d[r] >> 16);
    set_nz(c, 4, c.d[r]);
}

fn x_exg_dd(c: Cpu30&, m: M68kMMU&, op: i32) { let t = c.d[rx(op)]; c.d[rx(op)] = c.d[ea_reg(op)]; c.d[ea_reg(op)] = t; }
fn x_exg_aa(c: Cpu30&, m: M68kMMU&, op: i32) { let t = c.a[rx(op)]; c.a[rx(op)] = c.a[ea_reg(op)]; c.a[ea_reg(op)] = t; }
fn x_exg_da(c: Cpu30&, m: M68kMMU&, op: i32) { let t = c.d[rx(op)]; c.d[rx(op)] = c.a[ea_reg(op)]; c.a[ea_reg(op)] = t; }

fn x_moveq(c: Cpu30&, m: M68kMMU&, op: i32) {
    let v = sext((op & 0xFF) as! u32, 1);
    c.d[rx(op)] = v;
    set_nz(c, 4, v);
}

fn x_tas(c: Cpu30&, m: M68kMMU&, op: i32) {
    let mode = ea_mode(op);
    if mode == 0 {
        let r = ea_reg(op);
        set_nz(c, 1, c.d[r]);
        c.d[r] |= 0x80;
        return;
    }
    let ea = ea_addr(c, m, mode, ea_reg(op), 1);
    let v = rd8(c, m, ea);
    set_nz(c, 1, v);
    wr8(c, m, ea, v | 0x80);
}

// ---- 転送 ----

fn x_move(c: Cpu30&, m: M68kMMU&, op: i32) {
    let s = (op >> 12) & 3;
    let size: i32 = if s == 1 { 1 } else if s == 3 { 2 } else { 4 };
    let res = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let dmode = (op >> 6) & 7;
    let dreg = rx(op);
    if dmode == 0 {
        dput(c, dreg, size, res);
    } else {
        let ea = ea_addr(c, m, dmode, dreg, size);
        if size == 4 && dmode == 4 { wr32_pd(c, m, ea, res); } else { wr(c, m, ea, size, res); }
    }
    set_nz(c, size, res);
}

fn x_movea(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size: i32 = if ((op >> 12) & 3) == 3 { 2 } else { 4 };
    let v = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    c.a[rx(op)] = if size == 2 { sext(v, 2) } else { v };
}

fn write_word_ea(c: Cpu30&, m: M68kMMU&, op: i32, v: u32) {
    let mode = ea_mode(op);
    if mode == 0 { dput(c, ea_reg(op), 2, v); return; }
    wr16(c, m, ea_addr(c, m, mode, ea_reg(op), 2), v);
}

fn x_move_frc(c: Cpu30&, m: M68kMMU&, op: i32) { write_word_ea(c, m, op, ccr_of(c)); }

fn x_move_frs(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    write_word_ea(c, m, op, c.sr);
}

fn x_move_toc(c: Cpu30&, m: M68kMMU&, op: i32) {
    let v = ea_read(c, m, ea_mode(op), ea_reg(op), 2);
    set_ccr(c, v);
}

fn x_move_tos(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let v = ea_read(c, m, ea_mode(op), ea_reg(op), 2);
    set_sr(c, v);
}

fn x_move_fru(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    c.a[ea_reg(op)] = c.sp[0];
}

fn x_move_tou(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    c.sp[0] = c.a[ea_reg(op)];
}

inline fn rda(c: Cpu30&, r: i32) -> u32 { return if r < 8 { c.d[r] } else { c.a[r - 8] }; }
inline fn wda(c: Cpu30&, r: i32, v: u32) { if r < 8 { c.d[r] = v; } else { c.a[r - 8] = v; } }

fn x_movec_cr(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let w = fetch16(c, m);
    let r: i32 = ((w >> 12) & 15) as! i32;
    match w & 0xFFF {
        0x000 => { wda(c, r, c.sfc); },
        0x001 => { wda(c, r, c.dfc); },
        0x002 => { wda(c, r, c.cacr); },
        0x800 => { wda(c, r, c.sp[0]); },
        0x801 => { wda(c, r, c.vbr); },
        0x802 => { if g_m40 { illegal(c, m); } else { wda(c, r, c.caar); } },  // 68040 に CAAR はない
        0x803 => { wda(c, r, msp(c)); },
        0x804 => { wda(c, r, isp(c)); },
        _ => {
            if !g_m40 { illegal(c, m); return; }
            match w & 0xFFF {
                0x003 => { wda(c, r, g_pm.tc); },
                0x004 => { wda(c, r, g_pm.itt0); },
                0x005 => { wda(c, r, g_pm.itt1); },
                0x006 => { wda(c, r, g_pm.dtt0); },
                0x007 => { wda(c, r, g_pm.dtt1); },
                0x805 => { wda(c, r, g_pm.mmusr40); },
                0x806 => { wda(c, r, g_pm.urp); },
                0x807 => { wda(c, r, g_pm.srp40); },
                _ => { illegal(c, m); },
            }
        },
    }
}

fn x_movec_rc(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let w = fetch16(c, m);
    let r: i32 = ((w >> 12) & 15) as! i32;
    let v = rda(c, r);
    match w & 0xFFF {
        0x000 => { c.sfc = v & 7; },
        0x001 => { c.dfc = v & 7; },
        0x002 => { c.cacr = if g_m40 { v } else { v & 0xFF1F }; },
        0x800 => { c.sp[0] = v; },
        0x801 => { c.vbr = v; },
        0x802 => { if g_m40 { illegal(c, m); } else { c.caar = v; } },
        0x803 => { set_msp(c, v); },
        0x804 => { set_isp(c, v); },
        _ => {
            if !g_m40 { illegal(c, m); return; }
            let p .= g_pm;
            match w & 0xFFF {
                0x003 => { p.tc = v; p.enabled = (v & 0x8000) != 0; },   // 68040 の TC: bit 15 で変換
                0x004 => { p.itt0 = v; },
                0x005 => { p.itt1 = v; },
                0x006 => { p.dtt0 = v; },
                0x007 => { p.dtt1 = v; },
                0x805 => { p.mmusr40 = v; },
                0x806 => { p.urp = v; },
                0x807 => { p.srp40 = v; },
                _ => { illegal(c, m); },
            }
        },
    }
}

fn x_movem_re(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size: i32 = if (op & 0x40) != 0 { 4 } else { 2 };
    let list = fetch16(c, m);
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    var count: i32 = 0;
    if mode == 4 {
        var ea = c.a[reg];
        for i in 16 {
            if (list & ((1 as! u32) << i)) != 0 {
                ea -= size as! u32;
                let v = rda(c, (15 - i) as! i32);
                if size == 4 { wr32_pd(c, m, ea, v); } else { wr16(c, m, ea, v); }
                count += 1;
            }
        }
        c.a[reg] = ea;
    } else {
        var ea = ea_addr(c, m, mode, reg, size);
        for i in 16 {
            if (list & ((1 as! u32) << i)) != 0 {
                wr(c, m, ea, size, rda(c, i as! i32));
                ea += size as! u32;
                count += 1;
            }
        }
    }
    c.cyc += count << 2;
}

fn x_movem_er(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size: i32 = if (op & 0x40) != 0 { 4 } else { 2 };
    let list = fetch16(c, m);
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    var count: i32 = 0;
    var ea = if mode == 3 { c.a[reg] } else { ea_addr(c, m, mode, reg, size) };
    for i in 16 {
        if (list & ((1 as! u32) << i)) != 0 {
            let v = rd(c, m, ea, size);
            wda(c, i as! i32, if size == 2 { sext(v, 2) } else { v });
            ea += size as! u32;
            count += 1;
        }
    }
    if mode == 3 { c.a[reg] = ea; }
    c.cyc += count << 2;
}

fn x_movep_er(c: Cpu30&, m: M68kMMU&, op: i32) {
    let ea = c.a[ea_reg(op)] + sext(fetch16(c, m), 2);
    let r = rx(op);
    if (op & 0x40) != 0 {
        c.d[r] = (rd8(c, m, ea) << 24) + (rd8(c, m, ea + 2) << 16) + (rd8(c, m, ea + 4) << 8) + rd8(c, m, ea + 6);
    } else {
        dput(c, r, 2, (rd8(c, m, ea) << 8) + rd8(c, m, ea + 2));
    }
}

fn x_movep_re(c: Cpu30&, m: M68kMMU&, op: i32) {
    let ea = c.a[ea_reg(op)] + sext(fetch16(c, m), 2);
    let v = c.d[rx(op)];
    if (op & 0x40) != 0 {
        wr8(c, m, ea, v >> 24);
        wr8(c, m, ea + 2, v >> 16);
        wr8(c, m, ea + 4, v >> 8);
        wr8(c, m, ea + 6, v);
    } else {
        wr8(c, m, ea, v >> 8);
        wr8(c, m, ea + 2, v);
    }
}

fn x_moves(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let size = sz76(op);
    let w = fetch16(c, m);
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), size);
    let r: i32 = ((w >> 12) & 15) as! i32;
    if (w & 0x800) != 0 {
        wr_fc(c, m, ea, size, rda(c, r) & msk(size), c.dfc);
        return;
    }
    let v = rd_fc(c, m, ea, size, c.sfc);
    if r >= 8 {
        c.a[r - 8] = sext(v, size);
    } else {
        dput(c, r, size, v);
    }
}

fn x_lea(c: Cpu30&, m: M68kMMU&, op: i32) { c.a[rx(op)] = ea_addr(c, m, ea_mode(op), ea_reg(op), 4); }

fn x_pea(c: Cpu30&, m: M68kMMU&, op: i32) {
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), 4);
    push32(c, m, ea);
}

// ---- 乗除算 ----

fn x_mulu(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), 2);
    let res = src * (c.d[rx(op)] & 0xFFFF);
    c.d[rx(op)] = res;
    set_nz(c, 4, res);
}

fn x_muls(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), 2);
    let res = (sext(src, 2) as! i32 as! i64 * (sext(c.d[rx(op)] & 0xFFFF, 2) as! i32)) as! u32;
    c.d[rx(op)] = res;
    set_nz(c, 4, res);
}

fn x_divu(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), 2);
    if src == 0 { exception_trap(c, m, EXC_ZERO_DIVIDE); return; }
    let r = rx(op);
    let q = c.d[r] / src;
    let rem_ = c.d[r] % src;
    if q < 0x10000 {
        c.d[r] = (q & 0xFFFF) | (rem_ << 16);
        set_nz(c, 2, q);
        return;
    }
    c.sr |= M30_SR_V;
}

fn x_divs(c: Cpu30&, m: M68kMMU&, op: i32) {
    let s16 = ea_read(c, m, ea_mode(op), ea_reg(op), 2);
    let src: i64 = sext(s16, 2) as! i32;
    if src == 0 { exception_trap(c, m, EXC_ZERO_DIVIDE); return; }
    let r = rx(op);
    if c.d[r] == 0x80000000 && src == -1 {
        c.sr = (c.sr & ~(M30_SR_N | M30_SR_V | M30_SR_C)) | M30_SR_Z;
        c.d[r] = 0;
        return;
    }
    let dv: i64 = c.d[r] as! i32;
    let q = dv / src;
    let rm = rem(dv, src);
    if q >= -32768 && q <= 32767 {
        c.d[r] = ((q as! u32) & 0xFFFF) | ((rm as! u32) << 16);
        set_nz(c, 2, q as! u32);
        return;
    }
    c.sr |= M30_SR_V;
}

fn x_mull(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    let src = ea_read(c, m, ea_mode(op), ea_reg(op), 4);
    let dl: i32 = ((w >> 12) & 7) as! i32;
    let dh: i32 = (w & 7) as! i32;
    let dst = c.d[dl];
    c.sr &= ~M30_SR_C;
    var res: u64 = 0;
    if (w & 0x800) != 0 {
        res = ((src as! i32 as! i64) * (dst as! i32)) as! u64;
        if (w & 0x400) == 0 {
            let lo = res as! u32;
            put(c, M30_SR_Z, lo == 0);
            put(c, M30_SR_N, (lo & 0x80000000) != 0);
            put(c, M30_SR_V, (res as! i64) != (lo as! i32));
            c.d[dl] = lo;
            return;
        }
    } else {
        res = (src as u64) * (dst);
        if (w & 0x400) == 0 {
            let lo = res as! u32;
            put(c, M30_SR_Z, lo == 0);
            put(c, M30_SR_N, (lo & 0x80000000) != 0);
            put(c, M30_SR_V, res > 0xFFFFFFFF);
            c.d[dl] = lo;
            return;
        }
    }
    put(c, M30_SR_Z, res == 0);
    put(c, M30_SR_N, (res >> 63) != 0);
    c.sr &= ~M30_SR_V;
    c.d[dh] = (res >> 32) as! u32;
    c.d[dl] = res as! u32;
}

fn x_divl(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    let divisor = ea_read(c, m, ea_mode(op), ea_reg(op), 4);
    if divisor == 0 { exception_trap(c, m, EXC_ZERO_DIVIDE); return; }
    let dq: i32 = ((w >> 12) & 7) as! i32;
    let dr: i32 = (w & 7) as! i32;
    var q: u64 = 0;
    var r: u64 = 0;
    if (w & 0x400) != 0 {
        let dividend: u64 = ((c.d[dr] as u64) << 32) | (c.d[dq]);
        if (w & 0x800) != 0 {
            let a: i64 = dividend as! i64;
            let b: i64 = divisor as! i32;
            if a == -9223372036854775807 - 1 && b == -1 { c.sr |= M30_SR_V; return; }
            let sq = a / b;
            q = sq as! u64;
            r = rem(a, b) as! u64;
            if sq != (sq as! i32) { c.sr |= M30_SR_V; return; }
        } else {
            q = dividend / (divisor);
            if q > 0xFFFFFFFF { c.sr |= M30_SR_V; return; }
            r = dividend % (divisor);
        }
    } else {
        let dividend = c.d[dq];
        if (w & 0x800) != 0 {
            let a: i64 = dividend as! i32;
            let b: i64 = divisor as! i32;
            q = (a / b) as! u64;
            r = rem(a, b) as! u64;
        } else {
            q = (dividend / divisor);
            r = (dividend % divisor);
        }
    }
    c.d[dr] = r as! u32;
    c.d[dq] = q as! u32;
    set_nz(c, 4, q as! u32);
}

// ---- BCD ----

fn abcd(c: Cpu30&, src: u32, dst: u32) -> u32 {
    var res = (src & 0xF) + (dst & 0xF) + xbit(c);
    var v = ~res;
    if res > 9 { res += 6; }
    res += (src & 0xF0) + (dst & 0xF0);
    let cy = res > 0x99;
    if cy { res -= 0xA0; }
    v &= res;
    c.sr = (c.sr & ~(M30_SR_N | M30_SR_V | M30_SR_C | M30_SR_X)) |
        (if cy { M30_SR_C | M30_SR_X } else { 0 }) |
        (if (v & 0x80) != 0 { M30_SR_V } else { 0 }) |
        (if (res & 0x80) != 0 { M30_SR_N } else { 0 });
    res &= 0xFF;
    if res != 0 { c.sr &= ~M30_SR_Z; }
    return res;
}

fn sbcd(c: Cpu30&, src: u32, dst: u32) -> u32 {
    var res = (dst & 0xF) - (src & 0xF) - xbit(c);
    var v = ~res;
    if res > 9 { res -= 6; }
    res += (dst & 0xF0) - (src & 0xF0);
    let cy = res > 0x99;
    if cy { res += 0xA0; }
    res &= 0xFF;
    v &= res;
    c.sr = (c.sr & ~(M30_SR_N | M30_SR_V | M30_SR_C | M30_SR_X)) |
        (if cy { M30_SR_C | M30_SR_X } else { 0 }) |
        (if (v & 0x80) != 0 { M30_SR_V } else { 0 }) |
        (if (res & 0x80) != 0 { M30_SR_N } else { 0 });
    if res != 0 { c.sr &= ~M30_SR_Z; }
    return res;
}

fn x_abcd_rr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = abcd(c, c.d[ea_reg(op)], c.d[rx(op)]);
    dput(c, rx(op), 1, r);
}

fn x_sbcd_rr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = sbcd(c, c.d[ea_reg(op)], c.d[rx(op)]);
    dput(c, rx(op), 1, r);
}

fn x_abcd_mm(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = rd8(c, m, ea_addr(c, m, 4, ea_reg(op), 1));
    let ea = ea_addr(c, m, 4, rx(op), 1);
    let dst = rd8(c, m, ea);
    wr8(c, m, ea, abcd(c, src, dst));
}

fn x_sbcd_mm(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = rd8(c, m, ea_addr(c, m, 4, ea_reg(op), 1));
    let ea = ea_addr(c, m, 4, rx(op), 1);
    let dst = rd8(c, m, ea);
    wr8(c, m, ea, sbcd(c, src, dst));
}

fn x_nbcd(c: Cpu30&, m: M68kMMU&, op: i32) {
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    var ea: u32 = 0;
    var dst: u32 = 0;
    if mode == 0 { dst = c.d[reg]; } else { ea = ea_addr(c, m, mode, reg, 1); dst = rd8(c, m, ea); }
    var res = (0x9A - dst - xbit(c)) & 0xFF;
    if res != 0x9A {
        var v = ~res;
        if (res & 0x0F) == 0x0A { res = (res & 0xF0) + 0x10; }
        res &= 0xFF;
        v &= res;
        // Musashi は V を書く前に、Z、C、X を書いたあとに決める
        c.sr = (c.sr & ~M30_SR_V) | (if (v & 0x80) != 0 { M30_SR_V } else { 0 });
        if mode == 0 { dput(c, reg, 1, res); } else { wr8(c, m, ea, res); }
        if res != 0 { c.sr &= ~M30_SR_Z; }
        c.sr |= M30_SR_C | M30_SR_X;
    } else {
        c.sr &= ~(M30_SR_V | M30_SR_C | M30_SR_X);
    }
    put(c, M30_SR_N, (res & 0x80) != 0);
}

fn x_pack_rr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = c.d[ea_reg(op)] + fetch16(c, m);
    dput(c, rx(op), 1, ((src >> 4) & 0xF0) | (src & 0x0F));
}

fn x_pack_mm(c: Cpu30&, m: M68kMMU&, op: i32) {
    var src = rd8(c, m, ea_addr(c, m, 4, ea_reg(op), 1));
    src = ((src << 8) | rd8(c, m, ea_addr(c, m, 4, ea_reg(op), 1))) + fetch16(c, m);
    wr8(c, m, ea_addr(c, m, 4, rx(op), 1), ((src >> 4) & 0xF0) | (src & 0x0F));
}

fn x_unpk_rr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let src = c.d[ea_reg(op)];
    let v = ((((src << 4) & 0x0F00) | (src & 0x000F)) + fetch16(c, m)) & 0xFFFF;
    dput(c, rx(op), 2, v);
}

fn x_unpk_mm(c: Cpu30&, m: M68kMMU&, op: i32) {
    var src = rd8(c, m, ea_addr(c, m, 4, ea_reg(op), 1));
    src = (((src << 4) & 0x0F00) | (src & 0x000F)) + fetch16(c, m);
    wr8(c, m, ea_addr(c, m, 4, rx(op), 1), (src >> 8) & 0xFF);
    wr8(c, m, ea_addr(c, m, 4, rx(op), 1), src & 0xFF);
}

// ---- ビット操作 ----

// kind: 0 tst, 1 chg, 2 clr, 3 set。bit はビット番号 (Dn なら & 31、メモリなら & 7)。
fn bit_op(c: Cpu30&, m: M68kMMU&, op: i32, bitno: u32, kind: i32, imm_first: bool) {
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    if mode == 0 {
        let mask: u32 = (1 as! u32) << (bitno & 31);
        put(c, M30_SR_Z, (c.d[reg] & mask) == 0);
        if kind == 1 { c.d[reg] ^= mask; } else if kind == 2 { c.d[reg] &= ~mask; } else if kind == 3 { c.d[reg] |= mask; }
        return;
    }
    let mask: u32 = (1 as! u32) << (bitno & 7);
    if kind == 0 {
        let v = ea_read(c, m, mode, reg, 1);
        put(c, M30_SR_Z, (v & mask) == 0);
        return;
    }
    let ea = ea_addr(c, m, mode, reg, 1);
    let v = rd8(c, m, ea);
    put(c, M30_SR_Z, (v & mask) == 0);
    if kind == 1 { wr8(c, m, ea, v ^ mask); } else if kind == 2 { wr8(c, m, ea, v & ~mask); } else { wr8(c, m, ea, v | mask); }
}

fn x_btst_r(c: Cpu30&, m: M68kMMU&, op: i32) { bit_op(c, m, op, c.d[rx(op)], 0, false); }
fn x_bchg_r(c: Cpu30&, m: M68kMMU&, op: i32) { bit_op(c, m, op, c.d[rx(op)], 1, false); }
fn x_bclr_r(c: Cpu30&, m: M68kMMU&, op: i32) { bit_op(c, m, op, c.d[rx(op)], 2, false); }
fn x_bset_r(c: Cpu30&, m: M68kMMU&, op: i32) { bit_op(c, m, op, c.d[rx(op)], 3, false); }
fn x_btst_s(c: Cpu30&, m: M68kMMU&, op: i32) { let b = imm(c, m, 1); bit_op(c, m, op, b, 0, true); }
fn x_bchg_s(c: Cpu30&, m: M68kMMU&, op: i32) { let b = imm(c, m, 1); bit_op(c, m, op, b, 1, true); }
fn x_bclr_s(c: Cpu30&, m: M68kMMU&, op: i32) { let b = imm(c, m, 1); bit_op(c, m, op, b, 2, true); }
fn x_bset_s(c: Cpu30&, m: M68kMMU&, op: i32) { let b = imm(c, m, 1); bit_op(c, m, op, b, 3, true); }

// ---- ビットフィールド ----

fn ror32(v: u32, n: u32) -> u32 { let k = n & 31; return if k == 0 { v } else { (v >> k) | (v << (32 - k)) }; }
fn rol32(v: u32, n: u32) -> u32 { let k = n & 31; return if k == 0 { v } else { (v << k) | (v >> (32 - k)) }; }

// kind: 0 tst, 1 chg, 2 clr, 3 set, 4 extu, 5 exts, 6 ffo, 7 ins
fn bitfield(c: Cpu30&, m: M68kMMU&, op: i32, kind: i32) {
    let w = fetch16(c, m);
    let mode = ea_mode(op);
    let reg = ea_reg(op);
    let dn: i32 = ((w >> 12) & 7) as! i32;
    var width: u32 = w;
    if (w & 0x20) != 0 { width = c.d[w & 7]; }
    if mode == 0 {
        var offset: u32 = (w >> 6) & 31;
        if (w & 0x800) != 0 { offset = c.d[offset & 7]; }
        offset &= 31;
        width = ((width - 1) & 31) + 1;
        let data = c.d[reg];
        if kind >= 4 && kind <= 6 {
            let rot = rol32(data, offset);
            put(c, M30_SR_N, (rot & 0x80000000) != 0);
            var v: u32 = 0;
            if kind == 5 { v = ((rot as! i32) >> (32 - width)) as! u32; }
            else { v = if width == 32 { rot } else { rot >> (32 - width) }; }
            put(c, M30_SR_Z, v == 0);
            c.sr &= ~(M30_SR_V | M30_SR_C);
            if kind == 6 {
                var o = offset;
                var bit: u32 = (1 as! u32) << (width - 1);
                while bit != 0 && (v & bit) == 0 { o += 1; bit >>= 1; }
                c.d[dn] = o;
            } else {
                c.d[dn] = v;
            }
            return;
        }
        let mask = ror32(0xFFFFFFFF << (32 - width), offset);
        if kind == 7 {
            var ins: u32 = c.d[dn] << (32 - width);
            if width == 32 { ins = c.d[dn]; }
            put(c, M30_SR_N, (ins & 0x80000000) != 0);
            put(c, M30_SR_Z, ins == 0);
            c.sr &= ~(M30_SR_V | M30_SR_C);
            c.d[reg] = (data & ~mask) | ror32(ins, offset);
            return;
        }
        put(c, M30_SR_N, ((data << offset) & 0x80000000) != 0);
        put(c, M30_SR_Z, (data & mask) == 0);
        c.sr &= ~(M30_SR_V | M30_SR_C);
        if kind == 1 { c.d[reg] = data ^ mask; } else if kind == 2 { c.d[reg] = data & ~mask; } else if kind == 3 { c.d[reg] = data | mask; }
        return;
    }
    // メモリ: オフセットは符号付き、バイト単位で番地を進める
    var ea = ea_addr(c, m, mode, reg, 1);
    var offset: i32 = ((w >> 6) & 31) as! i32;
    if (w & 0x800) != 0 { offset = c.d[offset & 7] as! i32; }
    let full_offset = offset;
    ea += (offset / 8) as! u32;
    var off = offset - (offset / 8) * 8;
    if off < 0 { off += 8; ea -= 1; }
    width = ((width - 1) & 31) + 1;
    let uoff: u32 = off as! u32;
    if kind >= 4 && kind <= 6 {
        var data = rd32(c, m, ea) << uoff;
        if uoff + width > 32 { data |= (rd8(c, m, ea + 4) << uoff) >> 8; }
        put(c, M30_SR_N, (data & 0x80000000) != 0);
        var v: u32 = 0;
        if kind == 5 { v = ((data as! i32) >> (32 - width)) as! u32; }
        else { v = if width == 32 { data } else { data >> (32 - width) }; }
        put(c, M30_SR_Z, v == 0);
        c.sr &= ~(M30_SR_V | M30_SR_C);
        if kind == 6 {
            var o = full_offset as! u32;
            var bit: u32 = (1 as! u32) << (width - 1);
            while bit != 0 && (v & bit) == 0 { o += 1; bit >>= 1; }
            c.d[dn] = o;
        } else {
            c.d[dn] = v;
        }
        return;
    }
    let mask_base: u32 = 0xFFFFFFFF << (32 - width);
    let mask_long = mask_base >> uoff;
    if kind == 7 {
        var ins: u32 = c.d[dn] << (32 - width);
        if width == 32 { ins = c.d[dn]; }
        // Musashi は N と Z を読む前に決める (読み込みが失敗したときの SR が変わる)
        put(c, M30_SR_N, (ins & 0x80000000) != 0);
        put(c, M30_SR_Z, ins == 0);
        var nz = ins != 0;
        let data_long = rd32(c, m, ea);
        c.sr &= ~(M30_SR_V | M30_SR_C);
        wr32(c, m, ea, (data_long & ~mask_long) | (ins >> uoff));
        if width + uoff > 32 {
            let mb = mask_base & 0xFF;
            let ib = ins & 0xFF;
            let db = rd8(c, m, ea + 4);
            if (db & mb) != 0 { nz = true; }
            wr8(c, m, ea + 4, (db & ~mb) | ib);
        }
        put(c, M30_SR_Z, !nz);
        return;
    }
    let data_long = rd32(c, m, ea);
    put(c, M30_SR_N, ((data_long << uoff) & 0x80000000) != 0);
    var nz = (data_long & mask_long) != 0;
    c.sr &= ~(M30_SR_V | M30_SR_C);
    put(c, M30_SR_Z, !nz);   // Musashi は書く前に最初の 4 バイトぶんの Z を決める
    if kind == 1 { wr32(c, m, ea, data_long ^ mask_long); }
    else if kind == 2 { wr32(c, m, ea, data_long & ~mask_long); }
    else if kind == 3 { wr32(c, m, ea, data_long | mask_long); }
    if width + uoff > 32 {
        let mb = mask_base & 0xFF;
        let db = rd8(c, m, ea + 4);
        if (db & mb) != 0 { nz = true; }
        if kind == 1 { wr8(c, m, ea + 4, db ^ mb); }
        else if kind == 2 { wr8(c, m, ea + 4, db & ~mb); }
        else if kind == 3 { wr8(c, m, ea + 4, db | mb); }
    }
    put(c, M30_SR_Z, !nz);
}

fn x_bftst(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 0); }
fn x_bfchg(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 1); }
fn x_bfclr(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 2); }
fn x_bfset(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 3); }
fn x_bfextu(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 4); }
fn x_bfexts(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 5); }
fn x_bfffo(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 6); }
fn x_bfins(c: Cpu30&, m: M68kMMU&, op: i32) { bitfield(c, m, op, 7); }

// ---- シフトとローテート ----

// kind: 0 as, 1 ls, 2 rox, 3 ro。left: 左。count はシフトする回数 (0-63)。結果を返し、フラグを決める。
fn shift(c: Cpu30&, size: i32, v: u32, count: u32, kind: i32, left: bool) -> u32 {
    let bits: u32 = (size * 8) as! u32;
    let k = msk(size);
    let top = msb(size);
    let src = v & k;
    var res: u32 = 0;
    var s = c.sr & ~(M30_SR_N | M30_SR_Z | M30_SR_V | M30_SR_C);
    if count == 0 {
        res = src;
        if kind == 2 && (c.sr & M30_SR_X) != 0 { s |= M30_SR_C; }
    } else if kind == 3 {
        let r = count % bits;
        res = if r == 0 { src } else if left { ((src << r) | (src >> (bits - r))) & k } else { ((src >> r) | (src << (bits - r))) & k };
        let cy = if left { (res & 1) != 0 } else { (res & top) != 0 };
        if cy { s |= M30_SR_C; }
    } else if kind == 2 {
        let r = count % (bits + 1);
        var x = c.sr & M30_SR_X;
        res = src;
        for _ in r {
            if left {
                let out = (res & top) != 0;
                res = ((res << 1) & k) | (if x != 0 { 1 } else { 0 });
                x = if out { M30_SR_X } else { 0 };
            } else {
                let out = (res & 1) != 0;
                res = (res >> 1) | (if x != 0 { top } else { 0 });
                x = if out { M30_SR_X } else { 0 };
            }
        }
        s = (s & ~M30_SR_X) | x;
        if x != 0 { s |= M30_SR_C; }
    } else if left {
        var cy = false;
        if count < bits {
            res = (src << count) & k;
            cy = ((src >> (bits - count)) & 1) != 0;
        } else {
            res = 0;
            cy = count == bits && (src & 1) != 0;
        }
        if kind == 0 {
            if count < bits {
                // 上から count + 1 ビットが全部同じでなければ V
                let hm = (k >> (bits - count - 1)) << (bits - count - 1);
                let t = src & hm;
                if t != 0 && t != hm { s |= M30_SR_V; }
            } else if src != 0 { s |= M30_SR_V; }
        }
        s = (s & ~M30_SR_X) | (if cy { M30_SR_X | M30_SR_C } else { 0 });
    } else {
        var cy = false;
        let neg = kind == 0 && (src & top) != 0;
        if count < bits {
            res = src >> count;
            if neg { res |= (k << (bits - count)) & k; }
            cy = ((src >> (count - 1)) & 1) != 0;
        } else {
            res = if neg { k } else { 0 };
            cy = if kind == 0 { neg } else { count == bits && (src & top) != 0 };
        }
        s = (s & ~M30_SR_X) | (if cy { M30_SR_X | M30_SR_C } else { 0 });
    }
    if (res & top) != 0 { s |= M30_SR_N; }
    if (res & k) == 0 { s |= M30_SR_Z; }
    c.sr = s;
    return res;
}

// シフト命令の共通部分 (レジスタとメモリ)。kind は上と同じ。
fn shift_op(c: Cpu30&, m: M68kMMU&, op: i32, kind: i32) {
    let left = (op & 0x100) != 0;
    if ((op >> 6) & 3) == 3 {
        let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), 2);
        let v = rd16(c, m, ea);
        let old_sr = c.sr;
        let res = shift(c, 2, v, 1, kind, left);
        // Musashi は書いてからフラグを変える。ROXL/ROXR だけ C と X は書く前に変える。
        let before = if kind == 2 { (old_sr & ~(M30_SR_X | M30_SR_C)) | (c.sr & (M30_SR_X | M30_SR_C)) } else { old_sr };
        wr_then_flags(c, m, ea, 2, res, before);
        return;
    }
    let size = sz76(op);
    var count: u32 = 0;
    if (op & 0x20) != 0 { count = c.d[rx(op)] & 63; } else { count = ((((op >> 9) - 1) & 7) + 1) as! u32; }
    if count != 0 { c.cyc += count as! i32; }
    let r = ea_reg(op);
    let res = shift(c, size, c.d[r], count, kind, left);
    dput(c, r, size, res);
}

fn x_asl(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 0); }
fn x_asr(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 0); }
fn x_lsl(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 1); }
fn x_lsr(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 1); }
fn x_roxl(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 2); }
fn x_roxr(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 2); }
fn x_rol(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 3); }
fn x_ror(c: Cpu30&, m: M68kMMU&, op: i32) { shift_op(c, m, op, 3); }

// ---- 分岐 ----

fn x_bra(c: Cpu30&, m: M68kMMU&, op: i32) {
    let d8 = op & 0xFF;
    if d8 == 0 { let base = c.pc; c.pc = base + sext(fetch16(c, m), 2); return; }
    if d8 == 0xFF { let base = c.pc; c.pc = base + fetch32(c, m); return; }
    c.pc += sext(d8 as! u32, 1);
}

fn x_bsr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let d8 = op & 0xFF;
    if d8 == 0 {
        let base = c.pc;
        let off = sext(fetch16(c, m), 2);
        push32(c, m, c.pc);
        c.pc = base + off;
        return;
    }
    if d8 == 0xFF {
        let base = c.pc;
        let off = fetch32(c, m);
        push32(c, m, c.pc);
        c.pc = base + off;
        return;
    }
    push32(c, m, c.pc);
    c.pc += sext(d8 as! u32, 1);
}

fn x_bcc(c: Cpu30&, m: M68kMMU&, op: i32) {
    let d8 = op & 0xFF;
    let t = cond(c, (op >> 8) & 15);
    if d8 == 0 {
        if t { let base = c.pc; c.pc = base + sext(fetch16(c, m), 2); } else { c.pc += 2; }
        return;
    }
    if d8 == 0xFF {
        if t { let base = c.pc; c.pc = base + fetch32(c, m); } else { c.pc += 4; }
        return;
    }
    if t { c.pc += sext(d8 as! u32, 1); } else { c.cyc -= 2; }
}

fn x_dbcc(c: Cpu30&, m: M68kMMU&, op: i32) {
    if cond(c, (op >> 8) & 15) { c.pc += 2; return; }
    let r = ea_reg(op);
    let res = (c.d[r] - 1) & 0xFFFF;
    dput(c, r, 2, res);
    if res != 0xFFFF {
        let base = c.pc;
        c.pc = base + sext(fetch16(c, m), 2);
        return;
    }
    c.pc += 2;
    c.cyc += 4;
}

fn x_scc(c: Cpu30&, m: M68kMMU&, op: i32) {
    let v: u32 = if cond(c, (op >> 8) & 15) { 0xFF } else { 0 };
    let mode = ea_mode(op);
    if mode == 0 { dput(c, ea_reg(op), 1, v); return; }
    wr8(c, m, ea_addr(c, m, mode, ea_reg(op), 1), v);
}

fn x_trapcc(c: Cpu30&, m: M68kMMU&, op: i32) {
    let k = op & 7;
    if k == 2 { c.pc += 2; } else if k == 3 { c.pc += 4; }
    if cond(c, (op >> 8) & 15) { exception_trap(c, m, EXC_TRAPV); }
}

fn x_trapv(c: Cpu30&, m: M68kMMU&, op: i32) {
    if (c.sr & M30_SR_V) != 0 { exception_trap(c, m, EXC_TRAPV); }
}

fn x_trap(c: Cpu30&, m: M68kMMU&, op: i32) { exception_trap_n(c, m, EXC_TRAP_BASE + (op & 15)); }

fn x_jmp(c: Cpu30&, m: M68kMMU&, op: i32) { c.pc = ea_addr(c, m, ea_mode(op), ea_reg(op), 4); }

fn x_jsr(c: Cpu30&, m: M68kMMU&, op: i32) {
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), 4);
    push32(c, m, c.pc);
    c.pc = ea;
}

fn x_rts(c: Cpu30&, m: M68kMMU&, op: i32) { c.pc = pull32(c, m); }

fn x_rtr(c: Cpu30&, m: M68kMMU&, op: i32) {
    set_ccr(c, pull16(c, m));
    c.pc = pull32(c, m);
}

fn x_rtd(c: Cpu30&, m: M68kMMU&, op: i32) {
    let npc = pull32(c, m);
    c.a[7] += sext(fetch16(c, m), 2);
    c.pc = npc;
}

fn x_rte(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    while true {
        let fmt = rd16(c, m, c.a[7] + 6) >> 12;
        if fmt == 1 {
            let nsr = pull16(c, m);
            c.a[7] += 6;
            set_sr(c, nsr);
            continue;
        }
        if fmt == 0 || fmt == 2 || fmt == 10 || fmt == 11 {
            let nsr = pull16(c, m);
            let npc = pull32(c, m);
            c.a[7] += if fmt == 0 { 2 } else if fmt == 2 { 6 } else if fmt == 10 { 26 } else { 86 };
            c.pc = npc;
            set_sr(c, nsr);
            return;
        }
        format_error(c, m);
        return;
    }
}

fn x_link(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = ea_reg(op);
    let long = (op & 0xFFF8) == 0x4808;
    if r == 7 {
        c.a[7] -= 4;
        wr32(c, m, c.a[7], c.a[7]);
    } else {
        push32(c, m, c.a[r]);
        c.a[r] = c.a[7];
    }
    let d = if long { fetch32(c, m) } else { sext(fetch16(c, m), 2) };
    c.a[7] += d;
}

fn x_unlk(c: Cpu30&, m: M68kMMU&, op: i32) {
    let r = ea_reg(op);
    if r == 7 { c.a[7] = rd32(c, m, c.a[7]); return; }
    c.a[7] = c.a[r];
    c.a[r] = pull32(c, m);
}

// ---- 比較と範囲 ----

fn x_chk(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size: i32 = if (op & 0x80) != 0 { 2 } else { 4 };
    let src: i64 = if size == 2 { sext(c.d[rx(op)], 2) as! i32 } else { c.d[rx(op)] as! i32 };
    let bv = ea_read(c, m, ea_mode(op), ea_reg(op), size);
    let bound: i64 = if size == 2 { sext(bv, 2) as! i32 } else { bv as! i32 };
    put(c, M30_SR_Z, ((src as! u32) & msk(size)) == 0);
    c.sr &= ~(M30_SR_V | M30_SR_C);
    if src >= 0 && src <= bound { return; }
    put(c, M30_SR_N, src < 0);
    exception_trap(c, m, EXC_CHK);
}

fn x_chk2cmp2(c: Cpu30&, m: M68kMMU&, op: i32) {
    let s = (op >> 9) & 3;
    let size: i32 = if s == 0 { 1 } else if s == 1 { 2 } else { 4 };
    let w = fetch16(c, m);
    let r: i32 = ((w >> 12) & 15) as! i32;
    var cmpv: i64 = 0;
    let raw = rda(c, r);
    if size == 4 { cmpv = raw as! i32; }
    else if (w & 0x8000) == 0 { cmpv = sext(raw & msk(size), size) as! i32; }
    else { cmpv = (raw & msk(size)); }
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), size);
    let pcrel = ea_mode(op) == 7 && (ea_reg(op) == 2 || ea_reg(op) == 3);
    let lo_raw = if pcrel { rd_pc(c, m, ea, size) } else { rd(c, m, ea, size) };
    let hi_raw = if pcrel { rd_pc(c, m, ea + (size as! u32), size) } else { rd(c, m, ea + (size as! u32), size) };
    // Musashi はバイトの PC 相対だけ境界を符号拡張しない
    let pcrel_byte = size == 1 && ea_mode(op) == 7 && (ea_reg(op) == 2 || ea_reg(op) == 3);
    let lower: i64 = if pcrel_byte { lo_raw } else { sext(lo_raw, size) as! i32 };
    let upper: i64 = if pcrel_byte { hi_raw } else { sext(hi_raw, size) as! i32 };
    put(c, M30_SR_Z, upper == cmpv || lower == cmpv);
    let out = if lower <= upper { cmpv < lower || cmpv > upper } else { cmpv > upper || cmpv < lower };
    put(c, M30_SR_C, out);
    if out && (w & 0x800) != 0 { exception_trap(c, m, EXC_CHK); }
}

fn x_cas(c: Cpu30&, m: M68kMMU&, op: i32) {
    let s = (op >> 9) & 3;
    let size: i32 = if s == 1 { 1 } else if s == 2 { 2 } else { 4 };
    let w = fetch16(c, m);
    let ea = ea_addr(c, m, ea_mode(op), ea_reg(op), size);
    let dest = rd(c, m, ea, size);
    let dc: i32 = (w & 7) as! i32;
    let cmpv = c.d[dc] & msk(size);
    flags_sub(c, size, cmpv, dest, dest - cmpv, false);
    if (c.sr & M30_SR_Z) == 0 {
        dput(c, dc, size, dest);
    } else {
        c.cyc += 3;
        wr(c, m, ea, size, c.d[(w >> 6) & 7]);
    }
}

fn x_cas2(c: Cpu30&, m: M68kMMU&, op: i32) {
    let size: i32 = if (op & 0x0200) != 0 { 4 } else { 2 };
    let w = fetch32(c, m);
    let c1: i32 = ((w >> 16) & 7) as! i32;
    let ea1 = rda(c, ((w >> 28) & 15) as! i32);
    let dest1 = rd(c, m, ea1, size);
    let c2: i32 = (w & 7) as! i32;
    let ea2 = rda(c, ((w >> 12) & 15) as! i32);
    let dest2 = rd(c, m, ea2, size);
    let cmp1 = c.d[c1] & msk(size);
    flags_sub(c, size, cmp1, dest1, dest1 - cmp1, false);
    if (c.sr & M30_SR_Z) != 0 {
        let cmp2 = c.d[c2] & msk(size);
        flags_sub(c, size, cmp2, dest2, dest2 - cmp2, false);
        if (c.sr & M30_SR_Z) != 0 {
            c.cyc += 3;
            wr(c, m, ea1, size, c.d[(w >> 22) & 7]);
            wr(c, m, ea2, size, c.d[(w >> 6) & 7]);
            return;
        }
    }
    if size == 4 {
        c.d[c1] = dest1;
        c.d[c2] = dest2;
    } else {
        c.d[c1] = if (w & 0x80000000) != 0 { sext(dest1, 2) } else { (c.d[c1] & 0xFFFF0000) | dest1 };
        c.d[c2] = if (w & 0x8000) != 0 { sext(dest2, 2) } else { (c.d[c2] & 0xFFFF0000) | dest2 };
    }
}

// ---- 制御 ----

fn x_nop(c: Cpu30&, m: M68kMMU&, op: i32) {}

fn x_reset(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    bus_reset_devices(m);
    c.cyc += 518;
}

fn x_stop(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    let nsr = fetch16(c, m);
    c.stopped = true;
    set_sr(c, nsr);
}

fn x_illegal(c: Cpu30&, m: M68kMMU&, op: i32) { illegal(c, m); }
fn x_bkpt(c: Cpu30&, m: M68kMMU&, op: i32) { illegal(c, m); }
fn x_callm(c: Cpu30&, m: M68kMMU&, op: i32) { illegal(c, m); }
fn x_rtm(c: Cpu30&, m: M68kMMU&, op: i32) { illegal(c, m); }
fn x_line1010(c: Cpu30&, m: M68kMMU&, op: i32) { exception_ppc(c, m, EXC_1010); }
fn x_line1111(c: Cpu30&, m: M68kMMU&, op: i32) { line1111(c, m); }
// CINV / CPUSH (68040)。キャッシュはないので、選んだキャッシュが「なし」のときの F ライン例外だけ。
fn x_cinv_cpush_40(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !g_m40 { line1111(c, m); return; }
    if !is_super(c) { privilege(c, m); return; }
    if ((op >> 6) & 3) == 0 { line1111(c, m); }
}

// MOVE16 (Ax)+,(Ay)+ (68040)。Musashi と同じく 16 バイトの境界にはそろえない。
fn x_move16(c: Cpu30&, m: M68kMMU&, op: i32) {
    let w = fetch16(c, m);
    if !g_m40 { line1111(c, m); return; }
    let ax = op & 7;
    let ay: i32 = ((w >> 12) & 7) as! i32;
    for k in 4 {
        let off = (4 * k) as! u32;
        let v = rd32(c, m, c.a[ax] + off);
        wr32(c, m, c.a[ay] + off, v);
    }
    c.a[ax] += 16;
    c.a[ay] += 16;
}

// PFLUSH (68040 の F5xx): 何もしない (特権だけ確かめる)。68030 では何もしない。
fn x_pflush(c: Cpu30&, m: M68kMMU&, op: i32) {
    if g_m40 && !is_super(c) { privilege(c, m); }
}

// コプロセッサ命令 (FPU 以外の ID)。予約の ID 6, 7 だけ F ライン例外。
fn cp_reserved(op: i32) -> bool { return ((op >> 9) & 7) >= 6; }
fn x_cpbcc(c: Cpu30&, m: M68kMMU&, op: i32) { if cp_reserved(op) { line1111(c, m); } }
fn x_cpdbcc(c: Cpu30&, m: M68kMMU&, op: i32) { if cp_reserved(op) { line1111(c, m); } }
fn x_cpgen(c: Cpu30&, m: M68kMMU&, op: i32) { if cp_reserved(op) { line1111(c, m); } }
fn x_cpscc(c: Cpu30&, m: M68kMMU&, op: i32) { if cp_reserved(op) { line1111(c, m); } }
fn x_cptrapcc(c: Cpu30&, m: M68kMMU&, op: i32) { if cp_reserved(op) { line1111(c, m); } else { c.pc += 4; } }

// FPU (ID 1) の命令。X68030 に FPU がないとき arcl は命令の長さだけ読み飛ばす (px68k_m68030_fline.c)。
fn skip_ea(c: Cpu30&, m: M68kMMU&, spec: u32) {
    let mode = (spec >> 3) & 7;
    let reg = spec & 7;
    if mode == 5 { fetch16(c, m); return; }
    if mode == 6 {
        let ext = fetch16(c, m);
        if (ext & 0x100) == 0 { return; }
        if (ext & 0x20) != 0 { if (ext & 0x10) != 0 { fetch32(c, m); } else { fetch16(c, m); } }
        if (ext & 7) != 0 && (ext & 2) != 0 { if (ext & 1) != 0 { fetch32(c, m); } else { fetch16(c, m); } }
        return;
    }
    if mode == 7 {
        if reg == 0 || reg == 2 || reg == 4 { fetch16(c, m); }
        else if reg == 1 || reg == 3 { fetch32(c, m); }
    }
}

// 68040 は FPU を持つ (m40_fpu.goose)。68030 は FPU なしで、命令を読み飛ばす (arcl と同じ)。
fn x_040fpu0(c: Cpu30&, m: M68kMMU&, op: i32) { if g_m40 { fpu_op0(c, m); } else { absorb_fpu(c, m, op); } }
fn x_040fpu1(c: Cpu30&, m: M68kMMU&, op: i32) { if g_m40 { fpu_op1(c, m); } else { absorb_fpu(c, m, op); } }

fn absorb_fpu(c: Cpu30&, m: M68kMMU&, op: i32) {
    match (op >> 6) & 3 {
        0 => { let w = fetch16(c, m); skip_ea(c, m, w & 0x3F); },
        1 => { fetch16(c, m); },
        2 => { fetch16(c, m); fetch16(c, m); },
        _ => { fetch16(c, m); fetch32(c, m); },
    }
}

// PMOVE / PFLUSH / PTEST (68030 の MMU)。m30_mmu.goose。
fn x_pmmu(c: Cpu30&, m: M68kMMU&, op: i32) {
    if g_m40 { line1111(c, m); return; }   // 68040 に PMOVE はない
    pmmu_op(c, m, op);
}
