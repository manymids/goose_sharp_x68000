// X68030 のバス: 68030 の整数部 (m30_cpu) の読み書きを、X68000 の機器 (m68k_mmu) へつなぐ。
//
// arcl_windows_x68k の X68030 (px68k の mem_wrap.c、Musashi の 68030) と同じ振る舞いにしてある:
//   - 番地は 24 ビットで見る。--ext-mem のときだけ、$01000000 から 16 MB の拡張 RAM (TS-6BE16) を
//     32 ビットの番地で見て、それ以外の番地は 24 ビットに折り返す。
//   - バスエラーになるのは、メイン RAM の大きさを超えた $C00000 未満の番地だけ。応答しない機器は 0 を返す。
//   - TVRAM は CRTC R21 ($E8002B) の bit 4-7 が立つまで閉じている。閉じている間の読み書きは捨て、
//     IPL の初期化の途中 ($FF1740-$FF1750、または $000CBC が $10) ならアドレスエラーにする。
//   - $FC0000-$FDFFFF は ROM30 (内蔵 SCSI の ROM)、$FA0000-$FAFFFF は IPL ROM の $FF0000 の写し。
//     外付け SCSI の ROM ($EA0000) はない。ROM への書き込みは捨てる (arcl は ROM の中身を書き換える)。
//   - $E96000-$E9601F の SASI はない。$E96020-$E9603F は内蔵 SCSI (SPC) だが、まだ「何もつながっていない」
//     と答えるだけ。
//   - 16 / 32 ビットの読み書きはバイトに分けて機器へ届ける。途中で失敗したら残りは捨てる。
//
// バスの失敗は記録しておき、m30_cpu が命令の終わりで例外にする。失敗のあとの読み書きは捨てる。

import std;
import os;
import .m68k_mmu;
import .x68k_ram;
import .x68k_rom;
import .x68k_break;
namespace m30;

let ::M30_EXT_BASE: u32 = 0x01000000;
let ::M30_EXT_BYTES = 16777216;   // TS-6BE16 の 16 MB
let ::ROM30_BYTES = 131072;       // $FC0000-$FDFFFF

var ::g_m30_ext_mem: u8[M30_EXT_BYTES] = [0; M30_EXT_BYTES];
var ::g_m30_ext_on: bool = false;
var ::g_rom30: u8[ROM30_BYTES] = [0; ROM30_BYTES];

// 命令の途中で起きたバスの失敗。0 なし、1 バスエラー、2 アドレスエラー。
struct BusFault30 {
    kind: i32 = 0,
    addr: u32 = 0,
    write: bool = false,
}
var g_bus_fault: BusFault30 = BusFault30 {};

fn raise30(kind: i32, a: u32, write: bool) {
    if g_bus_fault.kind != 0 { return; }
    g_bus_fault = BusFault30 { kind: kind, addr: a & 0xFFFFFF, write: write };
}

fn bus_fault(m: M68kMMU&) -> bool { return g_bus_fault.kind != 0; }
fn bus_fault_aerr(m: M68kMMU&) -> bool { return g_bus_fault.kind == 2; }
fn bus_fault_addr(m: M68kMMU&) -> u32 { return g_bus_fault.addr; }
fn bus_fault_write(m: M68kMMU&) -> bool { return g_bus_fault.write; }
fn bus_clear_fault(m: M68kMMU&) { g_bus_fault = BusFault30 {}; }
fn bus_begin(m: M68kMMU&, sup: bool) {}
fn bus_set_fc(m: M68kMMU&, fc: u32) {}
// RESET 命令: arcl の Musashi はリセットの出力をどこにもつないでいない (機器は変わらない)。
fn bus_reset_devices(m: M68kMMU&) {}

inline fn ext_hit(a: u32) -> bool {
    return g_m30_ext_on && a >= M30_EXT_BASE && a - M30_EXT_BASE < M30_EXT_BYTES;
}

// TVRAM が CPU から閉じているか (X68030 は CRTC R21 の上位 4 ビットでテキストのプレーンを開く)。
fn tvram_closed(m: M68kMMU&) -> bool {
    return (m.crtc_regs[CRTC_R21_LO] & 0xF0) == 0;
}

// 閉じた TVRAM への読み書きをアドレスエラーにするか (IPL のテキストの初期化の途中だけ)。
fn tvram_gate_aerr(m: M68kMMU&) -> bool {
    let pc = m.inst_pc & 0xFFFFFF;
    if pc >= 0xFF1740 && pc <= 0xFF1750 { return true; }
    return x68k_ram_read(0xCBC) == 0x10;
}

// 1 バイトの読み書きの前の検査。届けてはいけないとき true。
fn blocked(m: M68kMMU&, x: u32, write: bool) -> bool {
    if g_bus_fault.kind != 0 { return true; }
    if x < 0xC00000 {
        if x >= (x68k_ram_limit() as! u32) { raise30(1, x, write); return true; }
        return false;
    }
    if x >= 0xE00000 && x < 0xE80000 && tvram_closed(m) {
        if tvram_gate_aerr(m) { raise30(2, x, write); }
        return true;
    }
    return false;
}

// 内蔵 SCSI (SPC、$E96020-$E9603F) に何もつながっていないときの読み出し。
fn scsi_absent_read(x: u32) -> u32 {
    let reg = (x - 0xE96020) & 31;
    if reg == 0x01 { return 0x80; } // BDID
    if reg == 0x0B || reg == 0x0D { return 0; } // PSNS、SSTS
    return 0xFF;
}

fn rd_byte(m: M68kMMU&, a: u32) -> u32 {
    if ext_hit(a) { return g_m30_ext_mem[(a - M30_EXT_BASE) as i64]; }
    let x = a & 0xFFFFFF;
    if blocked(m, x, false) { return 0; }
    if x < 0xC00000 { return x68k_ram_read(x as! i32); }
    if x >= 0xFE0000 { return x68k_ipl_read((x - 0xFE0000) as! i32); }
    if x >= 0xE96000 && x < 0xE96040 {
        if x >= 0xE96020 { return scsi_absent_read(x); }
        return if (x & 2) != 0 { 0xFF } else { 0 }; // SASI はない
    }
    if x >= 0xEA0000 && x < 0xEA2000 { return 0xFF; }
    if x >= 0xFA0000 && x < 0xFB0000 { return x68k_ipl_read((x - 0xFA0000 + 0x10000) as! i32); }
    if x >= 0xFC0000 && x < 0xFE0000 { return g_rom30[(x - 0xFC0000) as i64]; }
    return m.read8_bus(x);
}

fn wr_byte(m: M68kMMU&, a: u32, v: u32) {
    if ext_hit(a) { g_m30_ext_mem[(a - M30_EXT_BASE) as i64] = (v & 0xFF) as! u8; return; }
    let x = a & 0xFFFFFF;
    if blocked(m, x, true) { return; }
    if x < 0xC00000 { x68k_ram_write(x as! i32, (v & 0xFF) as! u8); return; }
    if x >= 0xE96000 && x < 0xE96040 { return; }
    if x >= 0xFA0000 { return; } // ROM
    m.write8_bus(x, (v & 0xFF) as! u8);
}

// メイン RAM の中に収まる読み書きは、バイトに分けずに済ませる。
inline fn in_ram(a: u32, n: u32) -> bool {
    return a < 0xC00000 && a + n <= (x68k_ram_limit() as! u32);
}

fn bus_r8(m: M68kMMU&, a: u32) -> u32 {
    let v = rd_byte(m, a);
    if g_break_watch_on { brk::note(a, 1, v, false, m.inst_pc); }
    return v;
}

fn bus_r16(m: M68kMMU&, a: u32) -> u32 {
    var v: u32 = 0;
    if g_bus_fault.kind == 0 && in_ram(a, 2) {
        v = x68k_ram_read16(a as! i32);
    } else {
        v = rd_byte(m, a) << 8;
        v |= rd_byte(m, a + 1);
    }
    if g_break_watch_on { brk::note(a, 2, v, false, m.inst_pc); }
    return v;
}

fn bus_r32(m: M68kMMU&, a: u32) -> u32 {
    var v: u32 = 0;
    if g_bus_fault.kind == 0 && in_ram(a, 4) {
        v = x68k_ram_read32(a as! i32);
    } else {
        v = rd_byte(m, a) << 24;
        v |= rd_byte(m, a + 1) << 16;
        v |= rd_byte(m, a + 2) << 8;
        v |= rd_byte(m, a + 3);
    }
    if g_break_watch_on { brk::note(a, 4, v, false, m.inst_pc); }
    return v;
}

fn bus_w8(m: M68kMMU&, a: u32, v: u32) {
    if g_break_watch_on { brk::note(a, 1, v & 0xFF, true, m.inst_pc); }
    wr_byte(m, a, v);
}

fn bus_w16(m: M68kMMU&, a: u32, v: u32) {
    if g_break_watch_on { brk::note(a, 2, v & 0xFFFF, true, m.inst_pc); }
    if g_bus_fault.kind == 0 && in_ram(a, 2) { x68k_ram_write16(a as! i32, (v & 0xFFFF) as! u16); return; }
    wr_byte(m, a, v >> 8);
    wr_byte(m, a + 1, v);
}

fn bus_w32(m: M68kMMU&, a: u32, v: u32) {
    if g_break_watch_on { brk::note(a, 4, v, true, m.inst_pc); }
    if g_bus_fault.kind == 0 && in_ram(a, 4) { x68k_ram_write32(a as! i32, v); return; }
    wr_byte(m, a, v >> 24);
    wr_byte(m, a + 1, v >> 16);
    wr_byte(m, a + 2, v >> 8);
    wr_byte(m, a + 3, v);
}

// 命令の読み込み (ウォッチポイントは見ない)。
fn bus_fetch16(m: M68kMMU&, a: u32) -> u32 {
    if g_bus_fault.kind == 0 && in_ram(a, 2) { return x68k_ram_read16(a as! i32); }
    return (rd_byte(m, a) << 8) | rd_byte(m, a + 1);
}

fn bus_fetch32(m: M68kMMU&, a: u32) -> u32 {
    return (bus_fetch16(m, a) << 16) | bus_fetch16(m, a + 2);
}

// デバッガ用の読み出し (失敗を記録せず、状態の変わる機器は進めない)。
fn peek8(m: M68kMMU&, a: u32) -> u8 {
    if ext_hit(a) { return g_m30_ext_mem[(a - M30_EXT_BASE) as i64]; }
    let x = a & 0xFFFFFF;
    if x < 0xC00000 { return x68k_ram_read(x as! i32); }
    if x >= 0xFA0000 && x < 0xFB0000 { return x68k_ipl_read((x - 0xFA0000 + 0x10000) as! i32); }
    if x >= 0xFC0000 && x < 0xFE0000 { return g_rom30[(x - 0xFC0000) as i64]; }
    return m.peek8(x);
}

fn poke8(m: M68kMMU&, a: u32, v: u8) {
    if ext_hit(a) { g_m30_ext_mem[(a - M30_EXT_BASE) as i64] = v; return; }
    m.write8(a & 0xFFFFFF, v);
}

// ---- ROM30 ($FC0000-$FDFFFF) ----
//
// arcl と同じ読み方: rom30.dat (128 KB。先頭 8 KB は内蔵 SCSI の ROM) を読み、内蔵 SCSI の ROM が
// 入っていなければ scsiinrom.dat (8 KB) を先頭に重ねる。どちらもなければ IPL ROM の写しを置く
// (写しは IPL ROM を読んだあと、リセットのときに作る)。8 KB 以下の rom30.dat と、XM6 の仮の
// イメージ ($FCE000 が 00 FC 00 70 など) は使わない。

var g_rom30_mirror_ipl: bool = false;

fn read_sys_in(dir: const u8[:], sub: const u8[:], name: const u8[:], out: u8[>..]&) -> bool {
    var path: u8[>..] = [];
    path.append(dir);
    path.append(sub);
    path.append("/");
    path.append(name);
    out.clear();
    return read_file(path[..], out);
}

// BIOS のフォルダか、その下の keropi から読む (C の load_rom_file と同じ探し方)。
fn read_sys(sys_dir: const u8[:], name: const u8[:], out: u8[>..]&) -> bool {
    return read_sys_in(sys_dir, "", name, out) || read_sys_in(sys_dir, "/keropi", name, out);
}

// 内蔵 SCSI の ROM ("SCSIIN" と、$FFFF でも $0000 でもない版の番号) が先頭にあるか。
fn has_scsiinrom(d: const u8[:]) -> bool {
    if d.len < 0x2000 { return false; }
    if d[0x24..0x2A] != "SCSIIN" { return false; }
    let rev = ((d[0x2A] as u32) << 8) | d[0x2B];
    return rev != 0xFFFF && rev != 0;
}

fn dummy_rom30(d: const u8[:]) -> bool {
    if d.len < 4 || has_scsiinrom(d) { return false; }
    if d[0] == 0 && d[1] == 0xFC && d[2] == 0 && (d[3] == 0x70 || d[3] == 0xA2) { return true; }
    let f = 0xE000;
    if d.len >= f + 4 && d[f] == 0 && d[f + 1] == 0xFC && d[f + 2] == 0 && (d[f + 3] == 0x70 || d[f + 3] == 0xA2) { return true; }
    if d.len >= f + 8 {
        for i in 8 { if d[f + i] != 0 { return false; } }
        return true;
    }
    return false;
}

// 読めたものを返す説明 (警告がなければ空)。
fn load_rom30(sys_dir: const u8[:]) -> const u8[:] {
    for i in ROM30_BYTES { g_rom30[i] = 0xFF; }
    var data: u8[>..] = [];
    var rom30_len: i64 = 0;
    if read_sys(sys_dir, "rom30.dat", data) || read_sys(sys_dir, "ROM30.DAT", data) {
        if data.len > 0x2000 && !dummy_rom30(data[..]) {
            rom30_len = min(data.len, ROM30_BYTES);
            for i in rom30_len { g_rom30[i] = data[i]; }
        }
    }
    var scsiin = rom30_len >= 0x2000 && has_scsiinrom(g_rom30[..]);
    if !scsiin && (read_sys(sys_dir, "scsiinrom.dat", data) || read_sys(sys_dir, "SCSIINROM.DAT", data)) && data.len > 0 {
        let n = min(data.len, 0x2000);
        for i in n { g_rom30[i] = data[i]; }
        for i in 0x2000 - n { g_rom30[n + i] = 0xFF; }
        scsiin = true;
    }
    g_rom30_mirror_ipl = !scsiin && rom30_len < ROM30_BYTES;
    if g_rom30_mirror_ipl { return "X68030: rom30.dat / scsiinrom.dat not found; $FC0000 mirrors the IPL ROM (no internal SCSI)\n"; }
    return "";
}

// リセットのとき: ROM30 がなければ IPL ROM の写しを置く。
fn rom30_on_reset() {
    if !g_rom30_mirror_ipl { return; }
    for i in ROM30_BYTES { g_rom30[i] = x68k_ipl_read(i as! i32); }
}
