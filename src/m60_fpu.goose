// MC68060 の FPU (060turbo の設定: FPU あり)。--cpu 060turbo のときだけ使う。
//
// 命令の受け方、例外 (どのベクタとどのフレームか)、FSAVE / FRESTORE のフレーム、保留した FP 例外は、
// windows_x68k_mcp の Musashi の 68060 の FPU (fpu060_helper の core.c と transfers.inc、Kato さんの
// 拡張、GPL-2.0-or-later) に合わせて Goose で書き直した。68060 が持たない命令 (FSIN、FETOX、FMOVECR、
// パック 10 進数、FScc / FDBcc / FTRAPcc など) と扱わないデータ (非正規化数など) は例外にして、OS の
// ソフトウェア (FPSP、060turbo.sys など) に任せる。
//
// 計算そのものは goose の m40_softfloat.goose (IEEE 754 と MC68040/MC68060 の仕様から書いたもの) を使い、
// 68060 のための丸めの精度 (g_prec) と例外のフラグ (g_flags) を足した。fpu060_helper の計算の部分
// (Hatari の SoftFloat) は取り込んでいない。そのため、まれな数 (非正規化数の扱い、NaN の選び方など) で
// 結果や FPSR の例外のバイトが照合相手と違うことがある (tools/m30/README.md の 68060 の節)。

import std;
import .m30_bus;
import .m30_cpu;
import .m30_mmu;
import .m40_softfloat;
import .m40_fpu;
import .m60_ops;
namespace m30;

var g_m60fpu = false;   // 060turbo: FPU がある (PCR の ID が 0x0430)

// FPU の見えない状態 (FSAVE のフレームのもと)。
struct Fpu60 {
    frame: i32 = 0,       // 0 NULL、1 IDLE、2 EXCP
    pend: i32 = 0,        // 次の FP 命令で起こす FP 例外のベクタ (0 はなし)
    pend_dt: bool = false,   // 次の FP 命令で起こす未対応のデータ型の例外
    fs0: u32 = 0,         // FSAVE の 3 つのロング
    fs1: u32 = 0,
    fs2: u32 = 0,
    latch: u32 = 0,       // EXCP のフレームに入れるベクタの下位 3 ビット
}
var g_f60 = Fpu60 {};

// 例外を起こすときの内容 (fpu060_helper の cpu_exception)。
var g_fx_v: i32 = 0;
var g_fx_fmt: u32 = 0;
var g_fx_pc: u32 = 0;
var g_fx_ea: u32 = 0;

fn fx60(v: i32, fmt: u32, pc: u32, ea: u32) -> bool {
    g_fx_v = v; g_fx_fmt = fmt; g_fx_pc = pc; g_fx_ea = ea;
    return true;
}

inline fn fpu60_off() -> bool { return (g_s60.pcr & 0x10002) != 0; }

// 68060 の命令の種類 (fpu060_helper の op_flags): 1 ある、2 ない (FPSP)、4 予約 (不当命令)、8 存在しない
fn op60_flags(op: u32) -> u32 {
    match op {
        0x00, 0x01, 0x03, 0x04, 0x18, 0x1A, 0x20, 0x22, 0x23, 0x24, 0x27, 0x28, 0x38, 0x3A,
        0x40, 0x41, 0x44, 0x45, 0x58, 0x5A, 0x5C, 0x5E, 0x60, 0x62, 0x63, 0x64, 0x66, 0x67, 0x68, 0x6C => { return 1; },
        _ => {},
    }
    if op >= 0x78 { return 4; }
    match op {
        0x05, 0x07, 0x0B, 0x13, 0x17, 0x1B, 0x29, 0x2A, 0x2B, 0x2C, 0x2D, 0x2E, 0x2F,
        0x39, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x42, 0x43, 0x46, 0x47, 0x48, 0x49, 0x4A, 0x4B,
        0x4C, 0x4D, 0x4E, 0x4F, 0x50, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x59, 0x5B, 0x5D, 0x5F,
        0x61, 0x65, 0x69, 0x6A, 0x6B, 0x6D, 0x6E, 0x6F, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77 => { return 8; },
        _ => { return 2; },
    }
}

// FP 例外のベクタ (FPSR の例外のバイトのうち一番上のもの)。
fn exc_vector60(bits: u32) -> i32 {
    let vs: i32[8] = [49, 49, 50, 51, 53, 52, 54, 48];
    var i: i32 = 7;
    while i >= 0 {
        if (bits & ((0x100 as! u32) << (i as! u32))) != 0 { return vs[i]; }
        i -= 1;
    }
    return 0;
}

// 非正規化数と非正規数 (整数のビットが 0 で、0 でない数)。68060 は扱わない (例外 55)。
fn unsupported60(a: Fx80) -> bool {
    let e = a.hi & 0x7FFF;
    return e < 0x7FFF && (a.lo & 0x8000000000000000) == 0 && a.lo != 0;
}

fn set_round60(fpcr: u32) {
    sf::g_round = ((fpcr >> 4) & 3) as! i32;
    let p = fpcr & 0xC0;
    sf::g_prec = if p == 0 { 80 } else if p == 0x40 { 32 } else { 64 };
}

// 精度で丸め直す (FMOVE、FABS、FNEG などの結果)。
fn round60(b: Fx80) -> Fx80 {
    if sf::is_nan(b) { return sf::propagate_nan(b, b); }
    if sf::is_inf(b) || b.lo == 0 { return b; }
    let e, s = sf::normalize((b.hi & 0x7FFF) as! i32, b.lo);
    return sf::round_pack_ext((b.hi >> 15) & 1, e, s, 0);
}

// 整数への丸め (FINT / FINTRZ)。
fn fint60(b: Fx80, mode: i32) -> Fx80 {
    if sf::is_nan(b) { return sf::propagate_nan(b, b); }
    if sf::is_inf(b) || b.lo == 0 { return b; }
    let sign = (b.hi >> 15) & 1;
    let e, s = sf::normalize((b.hi & 0x7FFF) as! i32, b.lo);
    if e >= 0x3FFF + 63 { return sf::fx_pack(sign, e, s); }
    var ip: u64 = 0;
    var frac: u64 = 0;
    if e < 0x3FFF {
        // 1 より小さい: frac の最上位のビットが 0.5 の位
        ip = 0;
        let sh = 0x3FFF - 1 - e;
        if sh == 0 { frac = s; }
        else if sh >= 64 { frac = 1; }
        else { frac = (s >> (sh as! u64)) | (if (s << ((64 - sh) as! u64)) != 0 { 1 } else { 0 }); }
    } else {
        let sh = (0x3FFF + 63 - e) as! u64;
        ip = s >> sh;
        frac = if sh == 0 { 0 } else { s << (64 - sh) };
    }
    if frac != 0 {
        sf::g_flags |= sf::FL_INEX;
        var up = false;
        let half: u64 = 0x8000000000000000;
        if mode == sf::ROUND_RN { up = frac > half || (frac == half && (ip & 1) != 0); }
        else if mode == sf::ROUND_RM { up = sign != 0; }
        else if mode == sf::ROUND_RP { up = sign == 0; }
        if up { ip += 1; }
    }
    if ip == 0 { return sf::fx_zero(sign); }
    let lz = sf::clz64(ip);
    return sf::fx_pack(sign, 0x3FFF + 63 - lz, ip << (lz as! u64));
}

// FCMP (fpu060_helper の floatx80_cmp)。引き算はせず、大小だけを +1 / -1 / 0 で返す。
// NaN は符号を消してから伝える (cmp_signed_nan は 060 では立たない)。
// 正規化した数の仮数を上位 24 ビットに切る。指数が 0 を下回る (非正規化の) ときは 0 に寄せた形にはせず、
// mul がもう一度正規化するよう、切った仮数を指数 0 のところへ戻す。
fn sgl60(hi: u32, e: i32, s: u64) -> Fx80 {
    let t = s & 0xFFFFFF0000000000;
    if e >= 1 { return Fx80 { hi: (hi & 0x8000) | (e as! u32), lo: t }; }
    return Fx80 { hi: hi & 0x8000, lo: t >> ((0 - e) as! u64) };
}

fn cmp60(a: Fx80, b: Fx80) -> Fx80 {
    if sf::is_nan(a) || sf::is_nan(b) {
        return sf::propagate_nan(Fx80 { hi: a.hi & 0x7FFF, lo: a.lo }, Fx80 { hi: b.hi & 0x7FFF, lo: b.lo });
    }
    let sa = (a.hi >> 15) & 1;
    let sb = (b.hi >> 15) & 1;
    let ea = a.hi & 0x7FFF;
    let eb = b.hi & 0x7FFF;
    let one: u64 = 0x8000000000000000;
    if eb < ea { return sf::fx_pack(sa, 0x3FFF, one); }
    if ea < eb { return sf::fx_pack(sb ^ 1, 0x3FFF, one); }
    if ea == 0x7FFF {
        if sa == sb { return sf::fx_zero(sa); }
        return sf::fx_pack(sa, 0x3FFF, one);
    }
    if b.lo < a.lo { return sf::fx_pack(sa, 0x3FFF, one); }
    if a.lo < b.lo { return sf::fx_pack(sb ^ 1, 0x3FFF, one); }
    if a.lo == 0 { return sf::fx_zero(sa); }
    if sa == sb { return sf::fx_zero(0); }
    return sf::fx_pack(sa, 0x3FFF, one);
}

// 算術の命令 (fpu060_helper の fpu060_eval と execute_arithmetic)。false なら例外 (g_fx_*)。
fn arith60(c: Cpu30&, opmode: u32, dst: i32, source_in: Fx80, ea: u32, ipc: u32) -> bool {
    c.fpsr &= 0x0FFF00F8;
    c.fpiar = ipc;
    if fpu60_off() { return !fx60(11, 4, c.pc, 0); }
    if g_f60.frame == 0 { g_f60.frame = 1; }
    let fl = op60_flags(opmode);
    if (fl & 2) != 0 {
        g_f60.frame = 1;
        g_f60.fs0 = 0; g_f60.fs1 = 0; g_f60.fs2 = 0; g_f60.latch = 0;
        return !fx60(11, 2, c.pc, ea);
    }
    var source = source_in;
    var dest = fp_get(c, dst);
    if (source.hi & 0x7FFF) < 0x7FFF && source.lo == 0 { source.hi &= 0x8000; }
    if (dest.hi & 0x7FFF) < 0x7FFF && dest.lo == 0 { dest.hi &= 0x8000; }
    if unsupported60(source) || (((opmode & 0x30) == 0x20 || opmode == 0x38) && unsupported60(dest)) {
        g_f60.frame = 2; g_f60.latch = 7;
        g_f60.fs0 = (source.hi << 16) | 0xE007; g_f60.fs1 = (source.lo >> 32) as! u32; g_f60.fs2 = source.lo as! u32;
        return !fx60(55, 3, c.pc, ea);
    }
    set_round60(c.fpcr);
    if opmode >= 0x40 { sf::g_prec = if (opmode & 4) != 0 { 64 } else { 32 }; }
    let base = if opmode < 0x40 { opmode } else if opmode == 0x41 || opmode == 0x45 { 4 } else if opmode == 0x40 || opmode == 0x44 { 0 } else { opmode & 0x3B };
    sf::g_flags = 0;
    var z = Fx80 {};
    match base {
        0x00 => { z = round60(source); },
        0x01 => { z = fint60(source, sf::g_round); },
        0x03 => { z = fint60(source, sf::ROUND_RZ); },
        0x04 => {
            // floatx80_sqrt: 整数ビットのない数 (指数 0 と 0x7FFF を除く) と -∞ は OPERR
            let ex = source.hi & 0x7FFF;
            if ((source.lo & 0x8000000000000000) == 0 && ex != 0 && ex != 0x7FFF) || (sf::is_inf(source) && (source.hi & 0x8000) != 0) {
                sf::g_flags |= sf::FL_INV; z = sf::fx_qnan();
            } else { z = sf::sqrt(source); }
        },
        0x18 => { z = if sf::is_nan(source) { round60(source) } else { round60(Fx80 { hi: source.hi & 0x7FFF, lo: source.lo }) }; },
        0x1A => { z = if sf::is_nan(source) { round60(source) } else { round60(Fx80 { hi: source.hi ^ 0x8000, lo: source.lo }) }; },
        0x20 => { z = sf::div(dest, source); },
        0x22 => { z = sf::add(dest, source); },
        0x23 => { z = sf::mul(dest, source); },
        0x24 => { sf::g_sig_only = true; z = sf::div(dest, source); sf::g_sig_only = false; },
        0x27 => {
            // FSGLMUL は掛ける前に両方の仮数を上位 24 ビットに切る
            var a = dest;
            var b = source;
            if (a.hi & 0x7FFF) != 0x7FFF && a.lo != 0 { let e, s = sf::normalize((a.hi & 0x7FFF) as! i32, a.lo); a = sgl60(a.hi, e, s); }
            if (b.hi & 0x7FFF) != 0x7FFF && b.lo != 0 { let e, s = sf::normalize((b.hi & 0x7FFF) as! i32, b.lo); b = sgl60(b.hi, e, s); }
            sf::g_sig_only = true; z = sf::mul(a, b); sf::g_sig_only = false;
        },
        0x28 => { z = sf::sub(dest, source); },
        0x38 => { z = cmp60(dest, source); },
        _ => { z = if sf::is_nan(source) { sf::propagate_nan(source, source) } else { source }; },
    }
    // 060 の無限大は仮数を 0 にする (infinity_clear_intbit)
    if sf::is_inf(z) { z.lo = 0; }
    if (z.hi & 0x7FFF) < 0x7FFF && z.lo == 0 { z.hi &= 0x8000; }
    sf::g_prec = 80;
    let f = sf::g_flags;
    var exc: u32 = 0;
    if (f & sf::FL_SNAN) != 0 { exc |= 0x4000; }
    if (f & sf::FL_INV) != 0 { exc |= 0x2000; }
    if (f & sf::FL_OVFL) != 0 { exc |= 0x1000; }
    if (f & sf::FL_UNFL) != 0 { exc |= 0x0800; }
    if (f & sf::FL_DZ) != 0 { exc |= 0x0400; }
    if (f & sf::FL_INEX) != 0 { exc |= 0x0200; }
    var acc: u32 = 0;
    if (exc & 0xE000) != 0 { acc |= 0x80; }
    if (exc & 0x1000) != 0 { acc |= 0x40; }
    if (exc & 0x0A00) == 0x0A00 { acc |= 0x20; }
    if (exc & 0x0400) != 0 { acc |= 0x10; }
    if (exc & 0x1300) != 0 { acc |= 0x08; }
    var cc: u32 = 0;
    if (z.hi & 0x8000) != 0 { cc |= FPCC_N; }
    if (z.hi & 0x7FFF) < 0x7FFF && z.lo == 0 { cc |= FPCC_Z; }
    if (z.hi & 0x7FFF) == 0x7FFF && (z.lo & 0x7FFFFFFFFFFFFFFF) == 0 { cc |= FPCC_I; }
    if sf::is_nan(z) { cc |= FPCC_NAN; }
    c.fpsr = (c.fpsr & ~(0x0F00FF00 | acc)) | cc | exc | acc;
    if opmode != 0x38 && opmode != 0x3A && (exc & c.fpcr & 0x6400) == 0 && (exc & 0x1800) == 0 {
        fp_set(c, dst, z);
    }
    let enabled = c.fpsr & c.fpcr & 0xFF00;
    let v = exc_vector60(enabled | (c.fpsr & 0x1800));
    if v != 0 {
        g_f60.frame = 2; g_f60.pend = v; g_f60.latch = (v & 7) as! u32;
        g_f60.fs0 = (source.hi << 16) | 0xE000 | ((v & 7) as! u32); g_f60.fs1 = (source.lo >> 32) as! u32; g_f60.fs2 = source.lo as! u32;
        if v != exc_vector60(enabled) {
            g_f60.pend = 0;
            return !fx60(v, 3, c.pc, ea);
        }
    }
    return true;
}

fn deliver60(ipc: u32) -> bool {
    if g_f60.pend != 0 {
        let v = g_f60.pend;
        g_f60.pend = 0;
        return fx60(v, 0, ipc, ipc);
    }
    if g_f60.pend_dt {
        g_f60.pend_dt = false;
        return fx60(55, 0, ipc, ipc);
    }
    return false;
}

// 例外を起こす (ベクタを読んでからフレームを積む)。
// 060turbo の MMU では、ベクタの読み込みやフレームの書き込みが失敗したらそこで止まる (Musashi060 の
// m68060_fpu_execute は mmu060_frame_active を立てて積む。もう 1 つのフレームは作らない)。
fn raise60(c: Cpu30&, m: M68kMMU&) {
    let sr = init_exception(c);
    g_s60.exc_v = g_fx_v;
    let target = rd32(c, m, ((g_fx_v as! u32) << 2) + c.vbr);
    if g_mmu60 && halt60(c, m) { return; }
    if g_fx_fmt == 4 {
        push32(c, m, c.ppc);
        if g_mmu60 && halt60(c, m) { return; }
        push32(c, m, g_fx_ea);
        if g_mmu60 && halt60(c, m) { return; }
    } else if g_fx_fmt == 2 || g_fx_fmt == 3 {
        push32(c, m, g_fx_ea);
        if g_mmu60 && halt60(c, m) { return; }
    }
    push16(c, m, (g_fx_fmt << 12) | ((g_fx_v as! u32) << 2));
    if g_mmu60 && halt60(c, m) { return; }
    push32(c, m, g_fx_pc);
    if g_mmu60 && halt60(c, m) { return; }
    push16(c, m, sr);
    if g_mmu60 && halt60(c, m) { return; }
    c.pc = target;
}

// FPU の命令 (060turbo)。
fn fpu60_on(c: Cpu30&, m: M68kMMU&, op: i32) {
    let ipc = c.ppc;
    c.fpcr &= 0xFFF0;       // 使わないビットは 0 (fpu060_helper の fpu060_set_visible と同じ)
    c.fpsr &= 0x0FFFFFF8;
    var exc = false;
    var w1c: u32 = 0;
    if (op & 0xFF80) == 0xF280 {
        let w1 = fetch16(c, m);
        var w2: u32 = 0;
        if (op & 0x40) != 0 { w2 = fetch16(c, m); }
        exc = !fbcc60(c, m, op, w1, w2, ipc);
    } else if (op & 0xFF80) == 0xF300 {
        exc = !frame60(c, m, op, ipc);
    } else if (op & 0xFFC0) == 0xF200 || (op & 0xFFC0) == 0xF240 {
        let w1 = fetch16(c, m);
        w1c = w1;
        var w2: u32 = 0;
        if (op & 0xFFF8) == 0xF248 { w2 = fetch16(c, m); }
        else if op == 0xF27A || op == 0xF27B { w2 = fetch16(c, m); if op == 0xF27B { fetch16(c, m); } }
        if (op & 0xFFC0) == 0xF240 { exc = !cond60(c, m, op, w1, w2, ipc); }
        else { exc = !general60(c, m, op, w1, ipc); }
    } else {
        line1111(c, m);
        return;
    }
    if bus_fault(m) { return; }
    if exc { raise60(c, m); return; }
    if (op & 0xFFC0) == 0xF200 { g_s60.xc += fpcyc60(op, w1c); }
    else if (op & 0xFF80) == 0xF300 { g_s60.xc += if (op & 0x40) == 0 { 3 } else { 6 }; }   // FSAVE 3、FRESTORE 6
    else if (op & 0xFF80) == 0xF280 { g_s60.xc += 1; }   // FBcc は Bcc と同じ数え方 (表 10-17。飛ぶときは fbcc60 が +6)
}

// FPU の命令の時間 (MC68060UM 表 10-25)。EA の列は FPn | Dn | (An) (An)+ -(An) (d16) | (d8,Xi) | (bd,Xi) | (xxx) | #imm。
// (bd,Xi) は拡張ワードを見ずに (d8,Xi) と同じに数える。メモリの B/W/L は +3、拡張精度は +2、倍精度の即値は +1 (表の注)。
fn fpcyc60(op: i32, w1: u32) -> i32 {
    let cls = w1 >> 13;
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    // 0 FPn/Dn (Dn は別に足す)、1 (An) から (d16)、2 (d8,Xi)、3 (xxx)、4 #imm
    var col: i32 = if mode <= 5 { 1 } else if mode == 6 { 2 } else if reg == 2 { 1 } else if reg == 3 { 2 } else if reg == 4 { 4 } else { 3 };
    let mem = mode >= 2;
    let fmt = (w1 >> 10) & 7;
    var ext: i32 = 0;
    if mem && (cls == 2 || cls == 3) {
        if fmt == 0 || fmt == 4 || fmt == 6 { ext = 3; }
        else if fmt == 2 { ext = 2; }
        else if fmt == 5 && col == 4 { ext = 1; }
    }
    let ea_add: i32 = if mode == 0 { 2 } else if col == 2 || col == 3 { 1 } else if col == 4 { 1 } else { 0 };
    if cls == 0 || cls == 2 {
        let opm = w1 & 0x7F;
        let b = if opm < 0x40 { opm } else if opm == 0x41 || opm == 0x45 { 4 } else if opm == 0x40 || opm == 0x44 { 0 } else { opm & 0x3B };
        var base: i32 = 1;
        var imm_add: i32 = 1;
        if b == 0x20 || b == 0x24 { base = 37; }
        else if b == 0x04 { base = 68; }
        else if b == 0x22 || b == 0x23 || b == 0x27 || b == 0x28 { base = 3; }
        else if b == 0x01 || b == 0x03 {
            // FINT / FINTRZ は表のとおり: Dn 4、(d8,Xi) 3、(bd,Xi) 5、(xxx) 3、#imm 3
            return 3 + (if mode == 0 && cls == 2 { 1 } else { 0 }) + ext;
        }
        if b == 0x00 || b == 0x3A || b == 0x28 { imm_add = 0; }   // FMOVE / FTST / FSUB の #imm は表で +0
        if cls == 0 { return base; }
        return base + (if col == 4 { imm_add } else { ea_add }) + ext;
    }
    if cls == 3 {
        if mode == 0 { return 3; }
        return 1 + ea_add + ext;
    }
    let n: i32 = ((w1 >> 10) & 1) as! i32 + ((w1 >> 11) & 1) as! i32 + ((w1 >> 12) & 1) as! i32;
    if cls == 4 {   // <ea>,FPcr
        if mode <= 1 { return 8; }
        if n > 1 { return 7; }
        return 6 + (if col == 2 || col == 3 || col == 4 { 1 } else { 0 });
    }
    if cls == 5 {   // FPcr,<ea>
        if mode <= 1 { return 4; }
        if n > 1 { return 5; }
        return 2 + (if col == 2 || col == 3 { 1 } else { 0 });
    }
    // FMOVEM のデータレジスタ: 1+3n ((d8,Xi) と (xxx) は 2+3n)
    var k: i32 = 0;
    for i in 8 { if (w1 & ((1 as! u32) << (i as! u32))) != 0 { k += 1; } }
    return (if col == 2 || col == 3 { 2 } else { 1 }) + 3 * k;
}

fn general60(c: Cpu30&, m: M68kMMU&, op: i32, w1: u32, ipc: u32) -> bool {
    let cls = w1 >> 13;
    if g_f60.frame == 0 { g_f60.frame = 1; }
    if cls == 1 {
        if deliver60(ipc) { return false; }
        return !fx60(11, 0, ipc, ipc);
    }
    if cls == 0 {
        if deliver60(ipc) { return false; }
        let fl = op60_flags(w1 & 0x7F);
        if (fl & 4) != 0 { return !fx60(4, 0, c.pc, ipc); }
        if (fl & 8) != 0 { return !fx60(11, 0, ipc, ipc); }
        return arith60(c, w1 & 0x7F, ((w1 >> 7) & 7) as! i32, fp_get(c, ((w1 >> 10) & 7) as! i32), 0, ipc);
    }
    if deliver60(ipc) { return false; }
    if cls == 4 || cls == 5 { return control60(c, m, op, w1, ipc); }
    if cls >= 6 { return movem60(c, m, op, w1, ipc); }
    return operand60(c, m, op, w1, ipc, cls == 3);
}

// 実効アドレス (fpu060_helper の transfer_ea): mode 2-4 は An、5-7 は拡張ワードから。An は変えない。
fn ea60(c: Cpu30&, m: M68kMMU&, mode: i32, reg: i32) -> u32 {
    if mode <= 4 { return c.a[reg]; }
    return ea_addr(c, m, mode, reg, 4);
}

fn control60(c: Cpu30&, m: M68kMMU&, op: i32, w1: u32, ipc: u32) -> bool {
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    var mask = (w1 >> 10) & 7;
    let write = (w1 & 0x2000) != 0;
    if mode < 2 {
        if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, 0); }
        if mode == 0 && mask != 0 && mask != 1 && mask != 2 && mask != 4 { return true; }
        if mode == 1 && mask != 1 {
            if mask != 0 { return true; }
            return !fx60(11, 0, ipc, ipc);
        }
        let i: i32 = if (mask & 4) != 0 { 0 } else if (mask & 2) != 0 { 1 } else { 2 };
        let rr: i32 = (if mode == 1 { 8 } else { 0 }) + reg;
        if write {
            let v = if i == 0 { c.fpcr } else if i == 1 { c.fpsr } else { c.fpiar };
            if rr < 8 { c.d[rr] = v; } else { c.a[rr - 8] = v; }
        } else {
            let v = if rr < 8 { c.d[rr] } else { c.a[rr - 8] };
            set_ctl60(c, i, v);
        }
        return true;
    }
    if mask == 0 { mask = 1; }
    var count: u32 = 0;
    for i in 3 { if (mask & ((4 as! u32) >> (i as! u32))) != 0 { count += 1; } }
    var vals: u32[3] = [0, 0, 0];
    if mode == 7 && reg == 4 {
        if write { return !fx60(11, 0, ipc, ipc); }
        if count > 1 && (g_s60.pcr & 0x10000) == 0 { return !fx60(60, 0, ipc, ipc); }
        for i in 3 { if (mask & ((4 as! u32) >> (i as! u32))) != 0 { vals[i] = fetch32(c, m); } }
        if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, 0); }
        for i in 3 { if (mask & ((4 as! u32) >> (i as! u32))) != 0 { set_ctl60(c, i as! i32, vals[i]); } }
        return true;
    }
    if mode == 7 && reg > 3 { return !fx60(11, 0, ipc, ipc); }
    var address = ea60(c, m, mode, reg);
    if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, address); }
    if write && mode == 7 && reg >= 2 { return !fx60(11, 0, ipc, ipc); }
    if mode == 4 { address -= count * 4; }
    let start = address;
    for i in 3 {
        if (mask & ((4 as! u32) >> (i as! u32))) == 0 { continue; }
        if write {
            let v = if i == 0 { c.fpcr } else if i == 1 { c.fpsr } else { c.fpiar };
            wr32(c, m, address, v);
        } else {
            let v = rd32(c, m, address);
            if bus_fault(m) { return true; }
            set_ctl60(c, i as! i32, v);
        }
        address += 4;
    }
    if mode == 3 { c.a[reg] = address; }
    if mode == 4 { c.a[reg] = start; }
    return true;
}

fn set_ctl60(c: Cpu30&, i: i32, v: u32) {
    if i == 0 { c.fpcr = v & 0xFFF0; }
    else if i == 1 { c.fpsr = v & 0x0FFFFFF8; }
    else { c.fpiar = v; }
}

fn movem60(c: Cpu30&, m: M68kMMU&, op: i32, w1: u32, ipc: u32) -> bool {
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    let write = (w1 & 0x2000) != 0;
    let list = w1 & 0xFF;
    if mode < 2 || (mode == 7 && reg > 3) { return !fx60(11, 0, ipc, ipc); }
    var address = ea60(c, m, mode, reg);
    if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, address); }
    if (write && (mode == 3 || (mode == 7 && reg >= 2))) || (!write && mode == 4) { return !fx60(11, 0, ipc, ipc); }
    if (w1 & 0x800) != 0 { return !fx60(60, 0, ipc, ipc); }
    for i in 8 {
        if (list & ((0x80 as! u32) >> (i as! u32))) == 0 { continue; }
        let fp: i32 = if mode == 4 { 7 - (i as! i32) } else { i as! i32 };
        if mode == 4 { address -= 12; }
        if write {
            wr32(c, m, address, c.fp_hi[fp] << 16);
            wr32(c, m, address + 4, (c.fp_lo[fp] >> 32) as! u32);
            wr32(c, m, address + 8, c.fp_lo[fp] as! u32);
        } else {
            let a0 = rd32(c, m, address);
            let a1 = rd32(c, m, address + 4);
            let a2 = rd32(c, m, address + 8);
            if bus_fault(m) { return true; }
            c.fp_hi[fp] = a0 >> 16;
            c.fp_lo[fp] = ((a1 as u64) << 32) | a2;
        }
        if mode != 4 { address += 12; }
    }
    if mode == 3 || mode == 4 { c.a[reg] = address; }
    return true;
}

fn datatype60(c: Cpu30&, operand: Fx80, ea: u32, packed: bool, ipc: u32) -> bool {
    c.fpiar = ipc;
    g_f60.frame = if packed { 1 } else { 2 };
    g_f60.latch = if packed { 0 } else { 7 };
    g_f60.fs0 = if packed { 0 } else { operand.hi << 16 };
    g_f60.fs1 = if packed { 0 } else { (operand.lo >> 32) as! u32 };
    g_f60.fs2 = if packed { 0 } else { operand.lo as! u32 };
    return !fx60(55, if packed { 2 } else { 3 }, c.pc, ea);
}

let SIZES60: u32[8] = [4, 4, 12, 12, 2, 8, 1, 0];

// FMOVE の読み書きと、メモリのオペランドの算術 (fpu060_helper の execute_operand)。
fn operand60(c: Cpu30&, m: M68kMMU&, op: i32, w1: u32, ipc: u32, write: bool) -> bool {
    let format = (w1 >> 10) & 7;
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    let dst: i32 = ((w1 >> 7) & 7) as! i32;
    let immediate = mode == 7 && reg == 4;
    let update = mode == 3 || mode == 4;
    let opmode = w1 & 0x7F;
    let fl = if (w1 & 0xFC00) == 0x5C00 { 2 } else { op60_flags(opmode) };
    var words: u32[3] = [0, 0, 0];
    var address: u32 = 0;
    var original: u32 = 0;
    let sz = SIZES60[format];
    if !write && (fl & 12) != 0 {
        if (fl & 4) != 0 { return !fx60(4, 0, c.pc, ipc); }
        return !fx60(11, 0, ipc, ipc);
    }
    if !write {
        if (w1 & 0xFC00) != 0x5C00 { c.fpsr &= 0x0FFF00F8; }
        c.fpiar = ipc;
    } else {
        c.fpsr &= 0x0FFF00F8;
    }
    if !write && (w1 & 0xFC00) == 0x5C00 {
        g_f60.fs0 = 0; g_f60.fs1 = 0; g_f60.fs2 = 0; g_f60.latch = 0;
        return !fx60(11, 2, c.pc, 0);
    }
    let operand = fp_get(c, dst);
    if mode == 0 {
        if format != 0 && format != 1 && format != 4 && format != 6 {
            if !write && format != 3 && fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, 0); }
            if format == 3 || (write && format == 7) { return datatype60(c, operand, 0, true, ipc); }
            if !write && (fl & 2) != 0 { return !fx60(11, 2, c.pc, 0); }
            return !fx60(11, 0, ipc, ipc);
        }
        if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, 0); }
        if !write { words[0] = c.d[reg]; }
    } else {
        if mode == 1 && !write && fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, 0); }
        if mode == 1 || (mode == 7 && reg > (if write { 1 } else { 4 })) { return !fx60(11, 0, ipc, ipc); }
        if immediate {
            if (format == 2 || format == 3) && (g_s60.pcr & 0x10000) == 0 { return !fx60(60, 0, ipc, ipc); }
            let n = if sz > 4 { sz / 4 } else { 1 };
            for i in n {
                words[i] = if sz < 4 { fetch16(c, m) } else { fetch32(c, m) };
            }
        } else {
            address = ea60(c, m, mode, reg);
            original = address;
            if mode == 4 { address -= if reg == 7 && sz == 1 { 2 } else { sz }; }
            if mode == 4 && (format == 3 || (write && format == 7) || (fpu60_off() && sz == 12)) { address += 8; }
        }
        if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, address); }
        if !write && (fl & 1) == 0 {
            g_f60.fs0 = 0; g_f60.fs1 = 0; g_f60.fs2 = 0; g_f60.latch = 0;
            return !fx60(11, 2, c.pc, address);
        }
        if update {
            let step = if reg == 7 && sz == 1 { 2 } else { sz };
            c.a[reg] = if mode == 3 { original + step } else { original - step };
        }
        if format == 3 || (write && format == 7) {
            if update { c.a[reg] = original; }
            return datatype60(c, operand, address, true, ipc);
        }
        if format == 7 { return !fx60(11, 0, ipc, ipc); }
        if !write && !immediate {
            let n = if sz > 4 { sz / 4 } else { 1 };
            let width = if sz > 4 { 4 } else { sz };
            for i in n {
                let a = address + 4 * i;
                words[i] = if width == 4 { rd32(c, m, a) } else if width == 2 { rd16(c, m, a) } else { rd8(c, m, a) };
            }
            if bus_fault(m) { return true; }
        }
    }
    set_round60(c.fpcr);
    sf::g_prec = 80;
    if !write {
        var number = Fx80 {};
        match format {
            0 => { number = sf::from_i32(words[0] as! i32); },
            4 => { number = sf::from_i32(sext(words[0], 2) as! i32); },
            6 => { number = sf::from_i32(sext(words[0], 1) as! i32); },
            1 => { number = f32_raw60(words[0]); },
            5 => { number = f64_raw60(((words[0] as u64) << 32) | words[1]); },
            _ => { number = Fx80 { hi: words[0] >> 16, lo: ((words[1] as u64) << 32) | words[2] }; },
        }
        let ok = arith60(c, opmode, dst, number, address, ipc);
        if !ok && update && (g_fx_v == 55 || (g_fx_v == 11 && g_fx_fmt == 2)) { c.a[reg] = original; }
        return ok;
    }
    if unsupported60(operand) {
        if update { c.a[reg] = original; }
        return datatype60(c, operand, address, false, ipc);
    }
    var number = operand;
    if (number.hi & 0x7FFF) < 0x7FFF && number.lo == 0 { number.hi &= 0x8000; }
    sf::g_flags = 0;
    match format {
        0 => { words[0] = to_int60(number, 32); },
        4 => { words[0] = to_int60(number, 16) & 0xFFFF; },
        6 => { words[0] = to_int60(number, 8) & 0xFF; },
        1 => { words[0] = sf::to_f32(number); },
        5 => { let v = sf::to_f64(number); words[0] = (v >> 32) as! u32; words[1] = v as! u32; },
        _ => {
            if sf::is_nan(number) { number = sf::propagate_nan(number, number); }
            else if (number.hi & 0x7FFF) == 0 && number.lo != 0 {
                // 指数 0 の数は丸めの精度で丸め直す (floatx80_to_floatx80)
                set_round60(c.fpcr);
                let e, s = sf::normalize(0, number.lo);
                number = sf::round_pack_ext((number.hi >> 15) & 1, e, s, 0);
                sf::g_prec = 80;
            }
            words[0] = number.hi << 16; words[1] = (number.lo >> 32) as! u32; words[2] = number.lo as! u32;
        },
    }
    if mode == 0 {
        var v = words[0];
        if format == 4 { v = (c.d[reg] & 0xFFFF0000) | (v & 0xFFFF); }
        if format == 6 { v = (c.d[reg] & 0xFFFFFF00) | (v & 0xFF); }
        c.d[reg] = v;
    } else {
        let n = if sz > 4 { sz / 4 } else { 1 };
        let width = if sz > 4 { 4 } else { sz };
        for i in n {
            let a = address + 4 * i;
            if width == 4 { wr32(c, m, a, words[i]); } else if width == 2 { wr16(c, m, a, words[i]); } else { wr8(c, m, a, words[i]); }
        }
        if bus_fault(m) { return true; }
    }
    c.fpiar = ipc;
    let f = sf::g_flags;
    var exc: u32 = 0;
    if (f & sf::FL_SNAN) != 0 { exc |= 0x4000; }
    if (f & sf::FL_INV) != 0 { exc |= 0x2000; }
    if (f & sf::FL_OVFL) != 0 { exc |= 0x1000; }
    if (f & sf::FL_UNFL) != 0 { exc |= 0x0800; }
    if (f & sf::FL_DZ) != 0 { exc |= 0x0400; }
    if (f & sf::FL_INEX) != 0 { exc |= 0x0200; }
    c.fpsr |= exc;
    if (exc & 0xE000) != 0 { c.fpsr |= 0x80; }
    if (exc & 0x1000) != 0 { c.fpsr |= 0x40; }
    if (exc & 0x0A00) == 0x0A00 { c.fpsr |= 0x20; }
    if (exc & 0x0400) != 0 { c.fpsr |= 0x10; }
    if (exc & 0x1300) != 0 { c.fpsr |= 0x08; }
    let v = exc_vector60((exc & c.fpcr) | (exc & 0x1800));
    if v != 0 {
        g_f60.frame = 2; g_f60.latch = (v & 7) as! u32;
        g_f60.fs0 = operand.hi << 16; g_f60.fs1 = (operand.lo >> 32) as! u32; g_f60.fs2 = operand.lo as! u32;
        return !fx60(v, 3, c.pc, address);
    }
    return true;
}

// 単精度 / 倍精度を、非正規化数は非正規数のままで拡張精度にする (68060 はこれを例外 55 にする)。
fn f32_raw60(b: u32) -> Fx80 {
    let e = (b >> 23) & 0xFF;
    let f = (b & 0x7FFFFF) as! u64;
    if e == 0 && f != 0 { return Fx80 { hi: ((b >> 31) << 15) | (0x3FFF - 126), lo: f << 40 }; }
    // NaN と無限大は仮数をそのまま移す (整数ビットは立てない。float32_to_floatx80_allowunnormal)
    if e == 0xFF { return Fx80 { hi: ((b >> 31) << 15) | 0x7FFF, lo: f << 40 }; }
    return sf::from_f32(b);
}

fn f64_raw60(b: u64) -> Fx80 {
    let e = ((b >> 52) & 0x7FF) as! u32;
    let f = b & 0xFFFFFFFFFFFFF;
    let s = ((b >> 63) as! u32) << 15;
    if e == 0 && f != 0 { return Fx80 { hi: s | (0x3FFF - 1022), lo: f << 11 }; }
    if e == 0x7FF { return Fx80 { hi: s | 0x7FFF, lo: f << 11 }; }
    return sf::from_f64(b);
}

// 整数への変換。範囲の外と NaN は OPERR (最大値か最小値)。
fn to_int60(a: Fx80, bits: i32) -> u32 {
    let max: i64 = ((1 as i64) << (bits - 1)) - 1;
    let min: i64 = -max - 1;
    if sf::is_nan(a) {
        // NaN は静かにした仮数の上位をそのまま書く。OPERR は元から静かな NaN のとき (16 ビットは常に)
        let q = a.lo | 0x4000000000000000;
        if q != a.lo { sf::g_flags |= sf::FL_SNAN; }
        if q == a.lo || bits == 16 { sf::g_flags |= sf::FL_INV; }
        return (q >> ((64 - bits) as! u64)) as! u32;
    }
    if sf::is_inf(a) {
        sf::g_flags |= sf::FL_INV;
        return (if (a.hi & 0x8000) != 0 { min } else { max }) as! u32;
    }
    let r = fint60(a, sf::g_round);
    let sign = (r.hi >> 15) & 1;
    let e = (r.hi & 0x7FFF) as! i32;
    var v: i64 = 0;
    var big = false;
    if r.lo != 0 {
        if e > 0x3FFF + 62 { big = true; }
        else { v = (r.lo >> ((0x3FFF + 63 - e) as! u64)) as! i64; }
    }
    if sign != 0 { v = -v; }
    if big || v > max || v < min {
        sf::g_flags &= ~sf::FL_INEX;
        sf::g_flags |= sf::FL_INV;
        return (if sign != 0 { min } else { max }) as! u32;
    }
    return v as! u32;
}

// FBcc (fpu060_helper の execute_conditional の分岐)。
fn fbcc60(c: Cpu30&, m: M68kMMU&, op: i32, w1: u32, w2: u32, ipc: u32) -> bool {
    if g_f60.frame == 0 { g_f60.frame = 1; }
    if deliver60(ipc) { return false; }
    c.fpiar = ipc;
    if fpu60_off() { return !fx60(11, 4, c.pc, 0); }
    let cond = op & 63;
    if (cond & 0x10) != 0 && (c.fpsr & FPCC_NAN) != 0 {
        c.fpsr |= 0x8080;
        if (c.fpcr & 0x8000) != 0 { return !fx60(48, 0, ipc, ipc); }
    }
    if fp_cond(c, cond & 15) {
        let disp = if (op & 0x40) != 0 { (w1 << 16) | w2 } else { sext(w1, 2) };
        c.pc = ipc + 2 + disp;
        g_s60.xc += 6;   // MC68060UM 表 10-17: FBcc は成立 8、不成立 2 (表の値は 2)
    }
    return true;
}

// FScc / FDBcc / FTRAPcc。68060 にないので、オペランドを読まずに例外 11 (フォーマット 2) にする。
fn cond60(c: Cpu30&, m: M68kMMU&, op: i32, w1: u32, w2: u32, ipc: u32) -> bool {
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    let db = (op & 0xFFF8) == 0xF248;
    let trap = op >= 0xF27A && op <= 0xF27C;
    if !db && !trap && mode != 0 {
        if mode == 1 || (mode == 7 && reg > 1) { return !fx60(11, 0, ipc, ipc); }
    }
    if g_f60.frame == 0 { g_f60.frame = 1; }
    if deliver60(ipc) { return false; }
    var raw: u32 = 0;
    if db { raw = (w1 << 16) | w2; }
    else if !trap && mode != 0 {
        var a = ea60(c, m, mode, reg);
        if mode == 4 { a -= if reg == 7 { 2 } else { 1 }; }
        raw = a;
    }
    c.fpiar = ipc;
    if fpu60_off() { return !fx60(11, 4, c.pc, raw); }
    return !fx60(11, 2, c.pc, raw);
}

// FSAVE / FRESTORE (fpu060_helper の execute_frame)。フレームは 3 ロング。
fn frame60(c: Cpu30&, m: M68kMMU&, op: i32, ipc: u32) -> bool {
    let restore = (op & 0x40) != 0;
    let mode = (op >> 3) & 7;
    let reg = op & 7;
    if !is_super(c) { return !fx60(8, 0, ipc, ipc); }
    if mode < 2 || (if restore { mode == 4 } else { mode == 3 }) || (mode == 7 && reg > (if restore { 3 } else { 1 })) {
        return !fx60(11, 0, ipc, ipc);
    }
    var address = ea60(c, m, mode, reg);
    if fpu60_off() { c.fpiar = ipc; return !fx60(11, 4, c.pc, address); }
    if mode == 4 { address -= 12; }
    var words: u32[3] = [0, 0, 0];
    words[0] = (g_f60.fs0 & 0xFFFF0000) | (if g_f60.frame == 2 { 0xE000 | (g_f60.latch & 7) } else if g_f60.frame != 0 { 0x6000 } else { 0 });
    words[1] = g_f60.fs1;
    words[2] = g_f60.fs2;
    var got: u32[3] = [0, 0, 0];
    for i in 3 {
        let a = address + 4 * (i as! u32);
        if restore { got[i] = rd32(c, m, a); } else { wr32(c, m, a, words[i]); }
        if bus_fault(m) { return true; }
    }
    if restore {
        g_f60.fs0 = got[0] & 0xFFFF0000; g_f60.fs1 = got[1]; g_f60.fs2 = got[2];
        g_f60.pend = 0;
        let ff = (got[0] >> 8) & 0xFF;
        let v = got[0] & 7;
        if ff == 0x60 { g_f60.frame = 1; }
        else if ff == 0xE0 {
            g_f60.frame = 2;
            if v == 7 { g_f60.pend_dt = true; } else { g_f60.pend = 48 + (v as! i32); }
        } else if ff != 0 {
            return !fx60(14, 0, c.pc, ipc);
        } else {
            c.fpcr = 0; c.fpsr = 0; c.fpiar = 0;
            for i in 8 { c.fp_hi[i] = 0x7FFF; c.fp_lo[i] = 0xFFFFFFFFFFFFFFFF; }
            g_f60.frame = 0;
        }
    }
    if restore && mode == 3 { c.a[reg] = address + 12; }
    if !restore && mode == 4 { c.a[reg] = address; }
    if !restore { g_f60.frame = if g_f60.frame != 0 { 1 } else { 0 }; g_f60.pend = 0; }
    return true;
}
