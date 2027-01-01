// 1 行に 1 つの試験: 状態を読み、1 命令だけ実行して、結果を Musashi の照合プログラムと同じ形で書く。
// 引数に --m40 を付けると 68040 として動かし、行には 68040 の MMU と FPU のレジスタも入る。
import std;
import os;
import .m30_bus;
import .m30_cpu;
import .m30_ops;
import .m30_tables;
import .m30_mmu;
import .m60_ops;
import .m60_tables;
import .m60_fpu;
import .m60_mmu;

var g_bus = M68kMMU {};
var g_c = Cpu30 {};

fn hex(v: u32, out: u8[>..]&) {
    if v == 0 { out.push(48); return; }
    var buf: u8[8] = [0; 8];
    var n = 0;
    var x = v;
    while x != 0 { let d: i32 = (x & 15) as! i32; buf[n] = (if d < 10 { 48 + d } else { 87 + d }) as! u8; n += 1; x >>= 4; }
    while n > 0 { n -= 1; out.push(buf[n]); }
}

recursive fn dec(v: i32, out: u8[>..]&) {
    if v < 0 { out.push(45); dec(-v, out); return; }
    if v >= 10 { dec(v / 10, out); }
    out.push((48 + v % 10) as! u8);
}

fn parse_line(line: const u8[:], v: u32[>..]&) {
    var cur: u32 = 0;
    var have = false;
    for ch in line {
        let k: i32 = ch;
        var d = -1;
        if k >= 48 && k <= 57 { d = k - 48; } else if k >= 97 && k <= 102 { d = k - 87; } else if k >= 65 && k <= 70 { d = k - 55; }
        if d >= 0 { cur = (cur << 4) | (d as! u32); have = true; }
        else if have { v.push(cur); cur = 0; have = false; }
    }
    if have { v.push(cur); }
}

fn main() {
    m30::init_tables();
    var m40 = false;
    var m60 = false;
    var m60f = false;
    for a in args() { if a == "--m40" { m40 = true; } if a == "--m60" { m40 = true; m60 = true; } if a == "--m60f" { m40 = true; m60 = true; m60f = true; } }
    m30::select_model(if m60f { 3 } else if m60 { 2 } else if m40 { 1 } else { 0 });
    let X: i64 = if m60 { 36 } else if m40 { 34 } else { 0 };
    var input: u8[>..] = [];
    read_stdin(input);
    var out: u8[>..] = [];
    var start: i64 = 0;
    for i in input.len + 1 {
        if i < input.len && input[i] != 10 { continue; }
        let line = input[start..i];
        start = i + 1;
        var v: u32[>..] = [];
        parse_line(line, v);
        if v.len < 38 + X { continue; }
        let m .= g_bus;
        m.seed = v[0];
        for k in 8192 { m.cu[k] = false; m.wu[k] = false; }
        m.nw = 0;
        m.fault = 0;
        let pc = v[20];
        let irq: i32 = v[26] as! i32;
        let vec: i32 = v[27] as! i32;
        let ncode: i64 = v[37 + X];
        for k in ncode {
            if 38 + X + k >= v.len { break; }
            let a = pc + ((2 * k) as! u32);
            m30::put_code(m, a, v[38 + X + k] >> 8);
            m30::put_code(m, a + 1, v[38 + X + k]);
        }
        let c .= g_c;
        c = Cpu30 {};
        for k in 8 { c.d[k] = v[1 + k]; }
        for k in 7 { c.a[k] = v[9 + k]; }
        m30::set_sr_nosp(c, v[19]);
        m30::set_usp(c, v[16]);
        m30::set_isp(c, v[17]);
        // 68060 に MSP はない。照合プログラム (Musashi) は S と M が立っていると MSP の値を A7 に書く。
        if m60 && (c.sr & 0x3000) == 0x3000 { c.a[7] = v[18]; } else { m30::set_msp(c, v[18]); }
        c.pc = pc;
        let p .= m30::g_pm;
        p.tc = v[28]; p.crp_limit = v[29]; p.crp_aptr = v[30]; p.srp_limit = v[31]; p.srp_aptr = v[32];
        p.tt0 = v[33]; p.tt1 = v[34]; p.mmusr = v[35]; p.enabled = v[36] != 0 && !m60;   // 68060 に 68030 の PMMU はない
        c.vbr = v[21]; c.sfc = v[22] & 7; c.dfc = v[23] & 7; c.cacr = v[24]; c.caar = v[25];
        if m40 {
            p.urp = v[37]; p.srp40 = v[38]; p.itt0 = v[39]; p.itt1 = v[40]; p.dtt0 = v[41]; p.dtt1 = v[42]; p.mmusr40 = v[43];
            c.fpcr = v[44]; c.fpsr = v[45]; c.fpiar = v[46];
            c.fp_round = (c.fpcr >> 4) & 3;   // 試験ごとに FPCR から決める (照合プログラムと同じ)
            for k in 8 {
                c.fp_hi[k] = v[47 + 3 * k] & 0xFFFF;
                c.fp_lo[k] = ((v[48 + 3 * k] as u64) << 32) | v[49 + 3 * k];
            }
        }
        if m60 {
            m30::g_s60 = m30::State60 {};
            m30::g_f60 = m30::Fpu60 {};
            m30::g_atc60 = m30::Atc60 {};
            m30::g_s60.pcr = m30::pcr_write(if m60f { m30::PCR_TURBO } else { m30::PCR_RESET }, v[71]);
            m30::g_s60.buscr = v[72] & 0xA0000000;
        }
        // Musashi の m68k_execute(1) と同じ: 割り込みを見てから、使ったサイクルが 1 を超えるまで命令を続ける。
        // 割り込みは受け付けた時点で取り下げる (試験の照合プログラムの int ack と同じ)。
        var rem: i32 = 1;
        var pending = irq != 0;
        if pending && (irq == 7 || irq > ((c.sr >> 8) & 7) as! i32) {
            rem -= m30::interrupt(c, m, irq, if vec == 0 { 24 + irq } else { vec });
            pending = false;
        }
        while !m60 {
            m30::g_ea_fatal = false;
            rem -= m30::step(c, m);
            // Musashi は命令を打ち切った (longjmp) あと、残りのサイクルに関係なくもう 1 命令進める
            var extra = 0;
            while m30::g_ea_fatal && extra < 8 {
                extra += 1;
                m30::g_ea_fatal = false;
                rem -= m30::step(c, m);
            }
            // SR を書く命令は書いた直後に割り込みを見る
            if pending && irq > ((c.sr >> 8) & 7) as! i32 {
                rem -= m30::interrupt(c, m, irq, if vec == 0 { 24 + irq } else { vec });
                pending = false;
            }
            if rem <= 0 { break; }
        }
        // 68060: 割り込みは命令の前にだけ見る。受け付けたらそれで終わり、バスの失敗のあとも続けない。
        if m60 && !(irq != 0 && !pending) {
            rem -= m30::step(c, m);
        }
        let cyc = 1 - rem;
        for k in 8 { hex(c.d[k], out); out.push(32); }
        for k in 8 { hex(c.a[k], out); out.push(32); }
        hex(m30::usp(c), out); out.push(32);
        hex(m30::isp(c), out); out.push(32);
        hex(if m60 && (c.sr & 0x3000) == 0x3000 { c.a[7] } else { m30::msp(c) }, out); out.push(32);
        hex(c.sr, out); out.push(32);
        hex(c.pc, out); out.push(32);
        hex(c.vbr, out); out.push(32);
        hex(c.sfc, out); out.push(32);
        hex(c.dfc, out); out.push(32);
        hex(c.cacr, out); out.push(32);
        hex(c.caar, out); out.push(32);
        dec(cyc, out); out.push(32);
        dec(m.nw, out);
        let q .= m30::g_pm;
        for x in [q.tc, q.crp_limit, q.crp_aptr, q.srp_limit, q.srp_aptr, q.tt0, q.tt1, q.mmusr & 0xFFFF] { out.push(32); hex(x, out); }
        out.push(32); out.push(if q.enabled { 49 } else { 48 });
        if m40 {
            for x in [q.urp, q.srp40, q.itt0, q.itt1, q.dtt0, q.dtt1, q.mmusr40, c.fpcr, c.fpsr, c.fpiar] { out.push(32); hex(x, out); }
            for k in 8 {
                out.push(32); hex(c.fp_hi[k], out);
                out.push(32); hex((c.fp_lo[k] >> 32) as! u32, out);
                out.push(32); hex((c.fp_lo[k] & 0xFFFFFFFF) as! u32, out);
            }
        }
        if m60 { out.push(32); hex(m30::g_s60.pcr, out); out.push(32); hex(m30::g_s60.buscr, out); }
        // 書いた番地を小さい順に
        var addrs: u32[>..] = [];
        for k in m.nw { addrs.push(m.worder[k]); }
        sort(addrs);
        for a in addrs { out.push(32); hex(a, out); out.push(58); hex(m30::tb_rd(m, a), out); }
        out.push(10);
    }
    write_stdout(out);
}
