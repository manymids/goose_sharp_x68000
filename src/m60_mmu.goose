// 68060 の MMU (060turbo の構成だけ)。Kato さんの Musashi060 の m68k060_mmu.c (表を引く、ATC) と
// m68k060_mmu_access.h (CPU の読み書きを MMU に通す) を Goose に移したもの (GPL-2.0-or-later)。
//
// - 060turbo (select_model(3)) では、CPU の読み書きがすべてここを通る (TC の E が落ちていても。
//   そのときは透過変換と既定の書き込み禁止だけを見る)。普通の 68060 (select_model(2)) は通さない。
// - 失敗はフォーマット 4 のアクセスエラー (ベクタ 2、FSLW つき) で、命令の先頭からやり直す
//   (レジスタと SR は命令の前に戻す。済んだ書き込みは戻さない)。物理のバスエラーも同じフレームになる。
// - ATC は命令用とデータ用に 16 組 × 4 本 (MC68060UM 4.3)。TC を書くと全部消える。
// - PC 相対のオペランドはデータの側で引く (命令の側は命令の読み込みだけ。MC68060UM 4.4)。
// - FSLW の SIZE は読み書きの大きさから、RW と LK は命令ごとの表 (g_rmwtab60、Musashi060 の命令の
//   名前から作ったもの) から入れる。MOVE16 は 4 回に分けて引く (Musashi060 は 1 回)。

import .m30_cpu;
import .m30_bus;
import .m30_mmu;
namespace m30;

struct Atc60Line {
    tag: u32 = 0,
    desc: u32 = 0,
    valid: bool = false,
}

struct Atc60 {
    line: Atc60Line[128] = [Atc60Line {}; 128],   // [命令か][組 16][本 4]
    last_way: u32[2] = [0; 2],
    repl: u32 = 0,
}

var g_atc60: Atc60 = Atc60 {};
var g_mmu60: bool = false;     // 060turbo: 読み書きを MMU に通す
var g_fslw60: u32 = 0;         // 失敗したときの FSLW (bus_fault_mmu)
var g_fsp60: u32[3] = [0; 3];  // 失敗した時点のスタックポインタの控え (USP / ISP / MSP の置き場)
var g_fsr60: u32 = 0;          // 失敗した時点の SR、A7、PC
var g_fa7_60: u32 = 0;
var g_fpc60: u32 = 0;
// 今の命令の読み書きの種類 (gen_m60_tables.py の rmw60): 0 普通、1 RMW、2 ロックした RMW、3 最初の読み込みだけ普通
var g_rmw60: i32 = 0;

struct Req60 {
    logical: u32 = 0,
    sup: bool = false,
    inst: bool = false,
    write: bool = false,
    size: u32 = 0,
    ext: bool = false,
    rmw: bool = false,
    locked: bool = false,
}

struct Res60 {
    phys: u32 = 0,
    fslw: u32 = 0,
    fault: bool = false,
    desc: u32 = 0,
    resident: bool = false,
}

fn fault_meta60(q: Req60) -> u32 {
    var v: u32 = if q.write { 0x00800000 } else { 0x01000000 };
    v |= ((if q.sup { 4 } else { 0 }) | (if q.inst { 2 } else { 1 })) << 16;
    if q.size == 1 { v |= 0x00200000; } else if q.size == 2 { v |= 0x00400000; }
    if q.size == 16 { v |= 0x00680000; }
    if q.inst { v |= 0x8000 | (if q.ext { 0x08000000 } else { 0 }); }
    if q.rmw { v |= 0x01800000; }
    if q.locked { v |= 0x02000000; }
    return v;
}

fn ttr60_match(ttr: u32, addr: u32, sup: bool) -> bool {
    let diff = (addr ^ ttr) >> 24;
    let mask = (ttr >> 16) & 255;
    return (ttr & 0x8000) != 0 && (diff & ~mask) == 0 && ((ttr & 0x4000) != 0 || (((ttr >> 13) & 1) != 0) == sup);
}

// 表を引くときの物理の読み書き。バスが失敗したら false (失敗は消して表の失敗として扱う)。
// 失敗したら -1。
fn walk_rd(m: M68kMMU&, a: u32) -> i64 {
    let v = bus_r32(m, a);
    if bus_fault(m) { bus_clear_fault(m); return -1; }
    return v;
}

fn walk_wr(m: M68kMMU&, a: u32, v: u32) -> bool {
    bus_w32(m, a, v);
    if bus_fault(m) { bus_clear_fault(m); return false; }
    return true;
}

fn fail60(q: Req60, status: u32) -> Res60 {
    return Res60 { phys: 0, fslw: status | fault_meta60(q), fault: true };
}

// m68k060_mmu_walk。
fn walk60(m: M68kMMU&, q: Req60) -> Res60 {
    let p .= g_pm;
    var out = Res60 { phys: q.logical };
    let pmask: u32 = if (p.tc & 0x4000) != 0 { 0x1FFF } else { 0xFFF };
    let t0 = if q.inst { p.itt0 } else { p.dtt0 };
    let t1 = if q.inst { p.itt1 } else { p.dtt1 };
    let wr = q.write || q.rmw;
    for ttr in [t0, t1] {
        if ttr60_match(ttr, q.logical, q.sup) {
            if wr && (ttr & 4) != 0 { return fail60(q, 8); }
            return out;
        }
    }
    if (p.tc & 0x8000) == 0 {
        if wr && (p.tc & 0x20) != 0 { return fail60(q, 8); }
        return out;
    }
    var wp: u32 = 0;
    var at = ((if q.sup { p.srp40 } else { p.urp }) & 0xFFFFFE00) | ((q.logical >> 23) & 0x1FC);
    var r = walk_rd(m, at);
    if r < 0 { return fail60(q, 0x02000040); }
    var desc = r as! u32;
    if (desc & 2) == 0 { return fail60(q, 0x1000); }
    if wr && (desc & 4) != 0 { return fail60(q, 0x80); }
    wp |= desc;
    if (desc & 8) == 0 && !walk_wr(m, at, desc | 8) { return fail60(q, 0x02000040); }
    at = (desc & 0xFFFFFE00) | ((q.logical >> 16) & 0x1FC);
    r = walk_rd(m, at);
    if r < 0 { return fail60(q, 0x02000040); }
    desc = r as! u32;
    if (desc & 2) == 0 { return fail60(q, 0x800); }
    if wr && (desc & 4) != 0 { return fail60(q, 0x80); }
    wp |= desc;
    if (desc & 8) == 0 && !walk_wr(m, at, desc | 8) { return fail60(q, 0x02000040); }
    at = if (p.tc & 0x4000) != 0 { (desc & 0xFFFFFF80) + ((q.logical >> 11) & 0x7C) } else { (desc & 0xFFFFFF00) + ((q.logical >> 10) & 0xFC) };
    r = walk_rd(m, at);
    if r < 0 { return fail60(q, 0x02000040); }
    desc = r as! u32;
    if (desc & 3) == 2 {
        // 間接の記述子
        at = desc & 0xFFFFFFFC;
        r = walk_rd(m, at);
        if r < 0 { return fail60(q, 0x02000040); }
        desc = r as! u32;
    }
    if (desc & 1) == 0 { return fail60(q, if (desc & 3) == 2 { 0x400 } else { 0x200 }); }
    if wr && (desc & 4) != 0 && (q.sup || (desc & 0x80) == 0) { return fail60(q, 0x80); }
    wp |= desc;
    var updated = desc | 8;
    if q.write && (wp & 4) == 0 && ((desc & 0x80) == 0 || q.sup) { updated |= 16; }
    if updated != desc && !walk_wr(m, at, updated) { return fail60(q, 0x02000040); }
    desc = updated | (wp & 4);
    out.desc = desc;
    out.resident = true;
    if !q.sup && (desc & 0x80) != 0 { var f = fail60(q, 0x100); f.desc = desc; f.resident = true; return f; }
    if q.write && (desc & 4) != 0 { var f = fail60(q, 0x80); f.desc = desc; f.resident = true; return f; }
    out.phys = (desc & ~pmask) | (q.logical & pmask);
    return out;
}

inline fn atc_tag60(tc: u32, logical: u32, sup: bool) -> u32 {
    return ((if sup { 0x80000000 } else { 0 }) | (logical >> 1)) & (if (tc & 0x4000) != 0 { 0xFFFF0000 } else { 0xFFFF8000 });
}

inline fn atc_index60(tc: u32, logical: u32) -> u32 {
    return (logical >> (if (tc & 0x4000) != 0 { 13 } else { 12 })) & 15;
}

fn atc60_flush_all(global: bool) {
    for i in 128 {
        if global || (g_atc60.line[i].desc & 0x400) == 0 { g_atc60.line[i].valid = false; }
    }
}

fn atc60_flush_page(logical: u32, sup: bool, global: bool) {
    let tc = g_pm.tc;
    let s = atc_index60(tc, logical);
    let tag = atc_tag60(tc, logical, sup);
    for t in 2 {
        for w in 4 {
            let k = (t * 64 + (s as! i64) * 4 + w) as i64;
            if g_atc60.line[k].tag == tag && (global || (g_atc60.line[k].desc & 0x400) == 0) { g_atc60.line[k].valid = false; }
        }
    }
}

// m68k060_mmu_translate: 透過変換は ATC より先。ATC に当たればそこから、外れたら表を引いて入れる。
fn translate60(m: M68kMMU&, q: Req60) -> Res60 {
    let p .= g_pm;
    let t: u32 = if q.inst { 1 } else { 0 };
    let s = atc_index60(p.tc, q.logical);
    var w = g_atc60.last_way[t];
    var replace: u32 = 4;
    let tag = atc_tag60(p.tc, q.logical, q.sup);
    let mask: u32 = if (p.tc & 0x4000) != 0 { 0x1FFF } else { 0xFFF };
    let t0 = if q.inst { p.itt0 } else { p.dtt0 };
    let t1 = if q.inst { p.itt1 } else { p.dtt1 };
    if (p.tc & 0x8000) == 0 || ttr60_match(t0, q.logical, q.sup) || ttr60_match(t1, q.logical, q.sup) { return walk60(m, q); }
    g_atc60.repl += 1;
    for _ in 4 {
        let k = ((t * 64 + s * 4 + w) as! i64);
        let l = g_atc60.line[k];
        if l.valid {
            if l.tag != tag { replace = w; }
            else {
                var out = Res60 { phys: (l.desc & ~mask) | (q.logical & mask), desc: l.desc, resident: true };
                if !q.sup && (l.desc & 0x80) != 0 { out.fslw |= 0x100; }
                if (q.write || q.rmw) && (l.desc & 4) != 0 { out.fslw |= 0x80; }
                if out.fslw != 0 {
                    out.fslw |= fault_meta60(q); out.fault = true; out.phys = 0;
                    return out;
                }
                if q.write && (l.desc & 16) == 0 { replace = w; break; }
                g_atc60.last_way[t] = w;
                return out;
            }
        }
        w = (w + 1) & 3;
    }
    g_atc60.repl &= 3;
    w = if replace < 4 { replace } else { g_atc60.repl };
    let out = walk60(m, q);
    let k = ((t * 64 + s * 4 + w) as! i64);
    g_atc60.line[k].valid = out.resident;
    if out.resident { g_atc60.line[k].tag = tag; g_atc60.line[k].desc = out.desc; }
    if !out.fault { g_atc60.repl += 1; g_atc60.last_way[t] = w; }
    return out;
}

// CPU の読み書き (m68ki_060_access)。fc は機能コード、fetch は命令の読み込み、moves は MOVES。
fn acc60(c: Cpu30&, m: M68kMMU&, address: u32, fc_in: u32, size: u32, value: u32, write: bool, fetch: bool, moves: bool) -> u32 {
    if bus_fault(m) { return 0; }
    var fc = fc_in;
    let alternate = moves && ((fc & 3) == 0 || (fc & 3) == 3);
    let pmask: u32 = if (g_pm.tc & 0x4000) != 0 { 0x1FFF } else { 0xFFF };
    if moves && (fc & 3) == 2 { fc = (fc & 4) | 1; }
    var q = Req60 { sup: (fc & 4) != 0, inst: fetch && !moves, write: write, size: size, ext: fetch && address != c.ppc };
    if !fetch && !moves && g_rmw60 != 0 {
        if g_rmw60 == 2 { q.locked = true; q.write = true; }
        else if g_rmw60 == 3 && !write { g_rmw60 = 1; }   // ADDX などの元の値の読み込みは普通。次から RMW
        else { q.rmw = true; }
    }
    var chunk = size;
    if (address & pmask) + size > pmask + 1 { chunk = if size == 4 && (address & 1) == 0 { 2 } else { 1 }; }
    var done: u32 = 0;
    var rv: u32 = 0;
    while done < size {
        q.logical = address + done;
        var r = Res60 { phys: q.logical };
        if !alternate { r = translate60(m, q); }
        var status: u32 = 0;
        var part: u32 = 0;
        if !r.fault {
            if write {
                part = value >> ((size - done - chunk) * 8);
                if chunk < 4 { part &= ((1 as! u32) << (chunk * 8)) - 1; }
                if chunk == 1 { bus_w8(m, r.phys, part); } else if chunk == 2 { bus_w16(m, r.phys, part); } else { bus_w32(m, r.phys, part); }
            } else {
                part = if chunk == 1 { bus_r8(m, r.phys) } else if chunk == 2 { bus_r16(m, r.phys) } else { bus_r32(m, r.phys) };
            }
            if bus_fault(m) {
                if bus_fault_aerr(m) { return 0; }   // アドレスエラー (閉じた TVRAM) はそのまま
                bus_clear_fault(m);
                status = if write { 0x10 } else { 0x20 };
            }
        }
        if r.fault || status != 0 {
            var fslw = if r.fault { r.fslw } else { status | fault_meta60(q) };
            if alternate { fslw = (fslw & ~0x00070000) | ((fc & 7) << 16) | 0x00100000; }
            if done != 0 { fslw |= 0x08000000; }
            g_fslw60 = fslw;
            snap60(c);
            if fetch && !moves { g_fpc60 = c.pc + size; }   // Musashi は PC を進めてから命令のワードを読む
            bus_raise_mmu(m, if q.inst { c.ppc } else { address }, write);
            return 0;
        }
        if !write { rv = if chunk == 4 { part } else { (rv << (chunk * 8)) | part }; }
        done += chunk;
    }
    return rv;
}

// アクセスエラーの例外 (m68ki_060_access_raise と m68ki_060_mmu_access_fault)。
// Musashi060 は失敗した読み書きで命令を打ち切り、SR を命令の前の値に戻し (そのときのモードの A7 は
// スタックポインタの置き場へ)、D0-D7/A0-A7 を命令の前に戻してから、命令の先頭の PC でフォーマット 4
// (失敗した番地と FSLW) を積む。ベクタはフレームを積む前に読む。フレームを積む途中でまた失敗したら
// そこで止まる (ダブルバスフォルト。PC と A7 は止まった時点のまま)。
fn access_fault60(c: Cpu30&, m: M68kMMU&) -> i32 {
    let addr = bus_fault_addr(m);
    let fslw = g_fslw60;
    bus_clear_fault(m);
    c.sp = g_fsp60;
    c.sp[sp_index(g_fsr60)] = g_fa7_60;
    c.sr = c.save_sr;
    c.d = c.save_d;
    c.a = c.save_a;
    c.pc = g_fpc60;
    c.stopped = false;
    g_s60.exc_v = EXC_BUS_ERROR;
    let sr = init_exception(c);
    let target = rd32(c, m, c.vbr + ((EXC_BUS_ERROR as! u32) << 2));
    if halt60(c, m) { return 0; }
    push32(c, m, fslw);
    if halt60(c, m) { return 0; }
    push32(c, m, addr);
    if halt60(c, m) { return 0; }
    push16(c, m, 0x4000 | ((EXC_BUS_ERROR as! u32) << 2));
    if halt60(c, m) { return 0; }
    push32(c, m, c.ppc);
    if halt60(c, m) { return 0; }
    push16(c, m, sr);
    if halt60(c, m) { return 0; }
    c.pc = target;
    return exc_cycles(EXC_BUS_ERROR);
}

// 失敗した時点の状態の控え (access_fault60 が使う)。
fn snap60(c: Cpu30&) {
    g_fsp60 = c.sp;
    g_fsr60 = c.sr;
    g_fa7_60 = c.a[7];
    g_fpc60 = c.pc;
}

fn halt60(c: Cpu30&, m: M68kMMU&) -> bool {
    if !bus_fault(m) { return false; }
    bus_clear_fault(m);
    c.halted = true;
    return true;
}

// PFLUSH (ATC を消す) と PLPAR / PLPAW (論理番地を物理番地に変える)。どれも特権命令。
fn pflush60(c: Cpu30&, m: M68kMMU&, op: i32) {
    if !is_super(c) { privilege(c, m); return; }
    if !g_mmu60 { return; }
    if (op & 0xFFE0) == 0xF500 {
        let global = (op & 8) != 0;
        if (op & 16) != 0 { atc60_flush_all(global); }
        else { atc60_flush_page(c.a[op & 7], (c.dfc & 4) != 0, global); }
    }
    if (op & 0xFFB8) == 0xF588 {
        let q = Req60 { logical: c.a[op & 7], sup: (c.dfc & 4) != 0, inst: (c.dfc & 3) == 2, write: (op & 0x40) == 0, size: 2, ext: true };
        let r = translate60(m, q);
        if r.fault {
            g_fslw60 = r.fslw;
            snap60(c);
            bus_raise_mmu(m, if q.inst { c.ppc } else { q.logical }, q.write);
        } else {
            c.a[op & 7] = r.phys;
        }
        mark(c, m);
    }
}

// ビットフィールドのメモリの読み書き (Musashi060 の m68ki_060_bitfield_memory)。060turbo の MMU では
// フィールドにかかるバイトだけを読み書きする (1、2、4 バイトと、5 バイトなら残りの 1 バイト)。
// 書き換える命令 (BFCHG、BFCLR、BFSET、BFINS) は RMW。kind は m30_ops の bitfield と同じ番号。
fn bitfield60(c: Cpu30&, m: M68kMMU&, kind: i32, w: u32, ea0: u32) {
    var offset: i32 = ((w >> 6) & 31) as! i32;
    if (w & 0x800) != 0 { offset = c.d[(w >> 6) & 7] as! i32; }
    var width: u32 = if (w & 0x20) != 0 { c.d[w & 7] } else { w };
    let bit: u32 = (offset as! u32) & 7;
    var delta = offset / 8;
    if offset < 0 && bit != 0 { delta -= 1; }
    let ea = ea0 + (delta as! u32);
    width = ((width - 1) & 31) + 1;
    let bytes = (bit + width + 7) / 8;
    let first: u32 = if bytes == 3 { 2 } else if bytes == 5 { 4 } else { bytes };
    let tail = bytes - first;
    let modifying = kind == 1 || kind == 2 || kind == 3 || kind == 7;
    g_rmw60 = if modifying { 1 } else { 0 };
    let a = if first == 1 { rd8(c, m, ea) } else if first == 2 { rd16(c, m, ea) } else { rd32(c, m, ea) };
    var b: u32 = 0;
    if tail != 0 { b = rd8(c, m, ea + first); }
    var packed: u64 = ((a as u64) << ((tail * 8) as u64)) | (b as u64);
    let shift = (bytes * 8 - bit - width) as u64;
    let mask: u32 = if width == 32 { 0xFFFFFFFF } else { ((1 as! u32) << width) - 1 };
    let field = ((packed >> shift) as! u32) & mask;
    let dn = (w >> 12) & 7;
    let ff = if kind == 7 { c.d[dn] & mask } else { field };
    put(c, M30_SR_N, ((ff >> (width - 1)) & 1) != 0);
    put(c, M30_SR_Z, ff == 0);
    c.sr &= ~(M30_SR_V | M30_SR_C);
    if kind == 4 { c.d[dn] = field; }
    else if kind == 5 { c.d[dn] = if (field & ((1 as! u32) << (width - 1))) != 0 { field | ~mask } else { field }; }
    else if kind == 6 {
        var n: u32 = 0;
        while n < width && (field & ((1 as! u32) << (width - 1 - n))) == 0 { n += 1; }
        c.d[dn] = (offset as! u32) + n;
    }
    if modifying {
        let repl: u32 = if kind == 1 { field ^ mask } else if kind == 2 { 0 } else if kind == 3 { mask } else { c.d[dn] & mask };
        let wm: u64 = (mask as u64) << shift;
        packed = (packed & ~wm) | ((repl as u64) << shift);
        let hi = (packed >> ((tail * 8) as u64)) as! u32;
        if first == 1 { wr8(c, m, ea, hi); } else if first == 2 { wr16(c, m, ea, hi); } else { wr32(c, m, ea, hi); }
        if tail != 0 { wr8(c, m, ea + first, (packed as! u32) & 0xFF); }
    }
    if bytes == 5 && g_m60 { g_s60.xc += if kind == 7 { 0 } else if modifying { 4 } else { 2 }; }   // MC68060UM 表 10-16
    g_rmw60 = 0;
}
