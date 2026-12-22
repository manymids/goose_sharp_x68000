// Mercury Unit を $ECC000-$ECDFFF に置く。arcl_windows_x68k (px68k-libretro) の
// x68k/mercury.c と x68k/mercury_mu4.c を Goose に書き直したもの。
//
// PCM の本体は px68k の mercury.c に由来する。mercury_mu4.c は arcl で px68k を拡張した部分で、
// そのうち MU4 のコマンドからモードとサンプリング周波数を決める部分 (mu4_apply) だけを移している。
// MU4 のレジスタのビット配置は XEiJ (X68000 Emulator in Java、Makoto Kamada) のレジスタ表を参照したもの。
//
// 中身は 3 つ:
//   - PCM: $ECC080 などへ書かれた 16 ビットの値を、出力のサンプリング周波数 (44.1 kHz) に合わせて
//     リングバッファへためる。音を作るとき (mix) に 1 サンプルずつ取り出して足す。
//   - YMF288: $ECC0C1-$ECC0C7 の FM 音源 (x68k_ymf288.goose)。割り込みはレベル 4 で、ベクタは $ECC0B1。
//   - MU4 のコマンド ($ECC090 / $ECC091): モードとサンプリング周波数を決める。
//
// arcl と違うところ:
//   - 既定では付いていない (--mercury で付ける)。arcl は常に付いている。
//   - MU4 の EXPCL / EXREQ の時刻表 (mercury_mu4.c の ticker) は移していない。arcl でもその結果は
//     $ECC091 の読み出しの下位 8 ビットに出ず、ほかからも読まれないので、外から見える値は変わらない。
//   - 機械のリセットで電源を入れ直した状態に戻す。arcl はプロセスの起動時に一度だけ初期化する。

import std;
import math;
import .x68k_ymf288;
namespace mcry;

let BUF_SIZE = 96000;        // Mcry_BufSize (48000 * 2)。arcl と同じ長さにして、あふれ方も同じにする
let MCR_VOL = 13;            // px68k の既定の Mercury の音量
let IRQ_LEVEL = 4;

let MU4_U_RESERVED: u32 = 7 << 13;
let MU4_U12_TERR: u32 = 1 << 12;
let MU4_U11_EXPCL: u32 = 1 << 11;
let MU4_U10_EXREQ: u32 = 1 << 10;
let MU4_U9_M256: u32 = 1 << 9;
let MU4_U8_ACKIG: u32 = 1 << 8;
let MU4_U7_CLKRATE: u32 = 1 << 7;
let MU4_U6_INSEL: u32 = 1 << 6;
let MU4_U54_CLKSEL: u32 = 3 << 4;
let MU4_U54_32K: u32 = 1 << 4;
let MU4_U54_48K: u32 = 3 << 4;
let MU4_C3_RG: u32 = 1 << 3;
let MU4_C2_LG: u32 = 1 << 2;
let MU4_C1_STEREO: u32 = 1 << 1;
let MU4_C0_OUT: u32 = 1;
let MU4_MODE_M256 = 0;
let MU4_MODE_OUT = 1;
let MU4_MODE_IN = 2;

struct Device {
    // PCM (mercury.c)
    wr: i32 = 0,
    rd: i32 = 0,
    sample_rate: i32 = 44100,
    clock_rate: i32 = 44100,
    count: i32 = 0,
    status: u8 = 0,
    lr_timing: u8 = 0,
    out_l: i16 = 0,
    out_r: i16 = 0,
    old_l: i16 = 0,
    old_r: i16 = 0,
    vector: u8 = 255,
    // DMAC ch2 の CSR を読んだときに bit0 を交互に変える (dmac.c の dma_ch2_csr_idle_toggle)
    csr_toggle: u8 = 0,
    // MU4 (mercury_mu4.c)
    port_upper: u32 = 0,
    port_command: u32 = 0,
    reg_hi: u8 = 0,
    reg_lo: u8 = 0,
    saw_hi_write: bool = false,
    mode: i32 = MU4_MODE_M256,
    data_frequency: i32 = 0,
    data_cycles: i32 = 768,
    data_rate_hz: i32 = 0,
    data_channels: i32 = 1,
    // FM 音源
    fm: y288::Ymf288 = y288::Ymf288 {},
}

var g_on = false;                 // --mercury。機械の状態ではなく構成
var g_mcry: Device = Device {};
var g_buf_l: i16[>..] = [];
var g_buf_r: i16[>..] = [];
var g_volume_shift: f64 = 65536.0;

fn set_enabled(on: bool) { g_on = on; }
fn enabled() -> bool { return g_on; }

fn set_clock() {
    let d .= g_mcry;
    var newrate: i32 = 0;
    var got = false;
    if d.saw_hi_write && d.data_rate_hz > 0 {
        newrate = d.data_rate_hz;
        got = true;
    }
    if !got {
        let clocks: i32[4] = [22050, 16000, 22050, 24000];
        newrate = clocks[((d.status >> 4) & 3) as i64];
        if (d.status & 0x80) != 0 { newrate *= 2; }
    }
    if newrate != d.clock_rate {
        d.clock_rate = newrate;
        d.count = 0;
    }
}

// mu4_apply_packed
fn mu4_apply(v: u32) {
    let d .= g_mcry;
    let prev_upper = d.port_upper;
    let prev_cmd = d.port_command;
    d.port_upper = (d.port_upper & (MU4_U_RESERVED | MU4_U12_TERR | MU4_U11_EXPCL | MU4_U10_EXREQ))
        | (v & (MU4_U9_M256 | MU4_U8_ACKIG | MU4_U7_CLKRATE | MU4_U6_INSEL | MU4_U54_CLKSEL));
    d.port_command = v & (MU4_C3_RG | MU4_C2_LG | MU4_C1_STEREO | MU4_C0_OUT);
    if (((d.port_upper | d.port_command) ^ (prev_upper | prev_cmd)) & 0xFF) == 0 { return; }
    if (d.port_upper & MU4_U9_M256) == 0 {
        d.mode = MU4_MODE_M256;
    } else if (d.port_command & MU4_C0_OUT) != 0 {
        d.mode = MU4_MODE_OUT;
    } else {
        d.mode = MU4_MODE_IN;
    }
    let clk = d.port_upper & MU4_U54_CLKSEL;
    d.data_frequency = if clk == MU4_U54_32K { 12288000 } else if clk != MU4_U54_48K { 16934400 } else { 18432000 };
    d.data_cycles = if (d.port_upper & MU4_U7_CLKRATE) == 0 { 768 } else { 384 };
    d.data_rate_hz = d.data_frequency / d.data_cycles;
    d.data_channels = if (d.port_command & MU4_C1_STEREO) == 0 { 1 } else { 2 };
    // ここから先 (モードや周波数が変わったときに OUT の時刻表を組み直す) は外から見えないので移していない
}

fn mu4_reset() {
    let d .= g_mcry;
    let r: u32 = MU4_U_RESERVED | MU4_U12_TERR | MU4_U11_EXPCL | MU4_U10_EXREQ | MU4_U6_INSEL;
    d.reg_hi = ((r >> 8) & 0xFF) as u8;
    d.reg_lo = (r & 0xFF) as u8;
    d.saw_hi_write = false;
    mu4_apply(r);
}

// 電源を入れたとき (Mcry_Init と Mcry_SetVolume)。付いていないときは何もしない。
// リングバッファは付いているときだけ確保する。縮めることはしない。
fn clear_buf() {
    if g_buf_l.len < BUF_SIZE {
        g_buf_l.resize(BUF_SIZE, 0);
        g_buf_r.resize(BUF_SIZE, 0);
    }
    for i in BUF_SIZE {
        g_buf_l[i] = 0;
        g_buf_r[i] = 0;
    }
}

fn power_on() {
    g_mcry = Device {};
    if !g_on { return; }
    clear_buf();
    y288::power_on(g_mcry.fm, true, MCR_VOL);
    mu4_reset();
    set_clock();
    g_volume_shift = pow(1.189207115, (16 - MCR_VOL) as f64);
}

// Mcry_WriteOne: 今の値を、出力の周波数に合わせて何サンプルぶんか置く
fn write_one() {
    let d .= g_mcry;
    while d.count < d.sample_rate {
        g_buf_l[d.wr] = ((d.out_l) / g_volume_shift) as! i16;
        g_buf_r[d.wr] = ((d.out_r) / g_volume_shift) as! i16;
        d.count += d.clock_rate;
        d.wr += 1;
        if d.wr >= BUF_SIZE { d.wr = 0; }
    }
    d.count -= d.sample_rate;
}

inline fn hi(v: i16, data: u8) -> i16 { return (((v as! u16) & 0x00FF) | ((data as u16) << 8)) as! i16; }
inline fn lo(v: i16, data: u8) -> i16 { return (((v as! u16) & 0xFF00) | (data)) as! i16; }

fn write(addr: u32, val: u8) {
    guard g_on else { return; }
    let d .= g_mcry;
    var data = val;
    if addr == 0xECC080 || addr == 0xECC081 || addr == 0xECC000 || addr == 0xECC001 {
        if (d.status & 2) != 0 {
            // ステレオ: 左、右の順に交互に来る
            if d.lr_timing != 0 {
                if (d.status & 8) == 0 { data = 0; }
                if (addr & 1) != 0 {
                    d.out_r = lo(d.out_r, data);
                    d.lr_timing ^= 1;
                    write_one();
                } else {
                    d.out_r = hi(d.out_r, data);
                }
            } else {
                if (d.status & 4) == 0 { data = 0; }
                if (addr & 1) != 0 {
                    d.out_l = lo(d.out_l, data);
                    d.lr_timing ^= 1;
                } else {
                    d.out_l = hi(d.out_l, data);
                }
            }
        } else if (addr & 1) != 0 {
            d.out_r = if (d.status & 8) != 0 { lo(d.out_r, data) } else { 0 };
            d.out_l = if (d.status & 4) != 0 { lo(d.out_l, data) } else { 0 };
            d.lr_timing ^= 1;
            write_one();
        } else {
            d.out_r = if (d.status & 8) != 0 { hi(d.out_r, data) } else { 0 };
            d.out_l = if (d.status & 4) != 0 { hi(d.out_l, data) } else { 0 };
        }
    } else if addr == 0xECC090 || addr == 0xECC010 {
        d.saw_hi_write = true;
        d.reg_hi = data;
        mu4_apply(((d.reg_hi as u32) << 8) | (d.reg_lo));
        set_clock();
    } else if addr == 0xECC091 || addr == 0xECC011 {
        d.reg_lo = data;
        mu4_apply(((d.reg_hi as u32) << 8) | (d.reg_lo));
        d.status = data;
        set_clock();
    } else if addr == 0xECC0B1 {
        d.vector = data;
    } else if addr >= 0xECC0C0 && addr <= 0xECC0C7 && (addr & 1) != 0 {
        y288::write_io(d.fm, (addr >> 1) & 3, data);
    }
}

fn read(addr: u32) -> u8 {
    guard g_on else { return 0xFF; }
    let d .= g_mcry;
    if addr == 0xECC080 || addr == 0xECC081 || addr == 0xECC000 || addr == 0xECC001 { return 0xFF; }
    if addr == 0xECC0A1 || addr == 0xECC021 { return (d.status & 0xF0) | 0x0F; }
    if addr == 0xECC091 || addr == 0xECC011 {
        return if d.saw_hi_write { ((d.port_upper | d.port_command) & 0xFF) as u8 } else { 0 };
    }
    if addr == 0xECC090 || addr == 0xECC010 {
        let r = d.lr_timing << 3;
        d.lr_timing ^= 1;
        return r;
    }
    if addr == 0xECC0B1 { return d.vector; }
    if addr >= 0xECC0C0 && addr <= 0xECC0C7 && (addr & 1) != 0 { return y288::read_io(d.fm, (addr >> 1) & 3); }
    return 0xFF;
}

// DMAC ch2 の CSR の読み出し。bit0 を、動作中は LR のタイミング、止まっているときは読むたびに交互にする。
fn ch2_csr(csr: u8) -> u8 {
    guard g_on else { return csr; }
    let d .= g_mcry;
    if (csr & 0x08) != 0 { return (csr & 0xFE) | (d.lr_timing & 1); }
    d.csr_toggle ^= 1;
    return (csr & 0xFE) | (d.csr_toggle & 1);
}

// FM 音源のタイマを進める。clock は 0.1 us 単位。
fn timer(clock: u32) {
    guard g_on else { return; }
    y288::count2(g_mcry.fm, clock);
}

fn irq_pending() -> bool { return g_on && g_mcry.fm.irq; }

// 割り込みを受け付けた。ベクタを返す。
fn ack_irq() -> i32 {
    g_mcry.fm.irq = false;
    return g_mcry.vector;
}

fn pcm_empty() -> bool { return g_mcry.wr == g_mcry.rd; }

// buf (左右交互) に FM 音源を足す。PCM は pcm_add で 1 サンプルずつ足す。
fn mix_fm(buf: i16[:]) {
    guard g_on else { return; }
    y288::mix(g_mcry.fm, buf);
}

fn pcm_add(buf: i16[:], i: i64) {
    let d .= g_mcry;
    if d.wr != d.rd {
        d.old_l = g_buf_l[d.rd];
        d.old_r = g_buf_r[d.rd];
        d.rd += 1;
        if d.rd >= BUF_SIZE { d.rd = 0; }
    }
    buf[i * 2] = clamp((buf[i * 2] as i32) + d.old_l, -32768, 32767) as! i16;
    buf[i * 2 + 1] = clamp((buf[i * 2 + 1] as i32) + d.old_r, -32768, 32767) as! i16;
}

// ---------------------------------------------------------------
// 状態の保存。リングバッファは、まだ鳴らしていない部分 (rd から wr まで) だけを書く。
// ---------------------------------------------------------------

fn pending_count() -> i32 {
    let d .= g_mcry;
    return if d.wr >= d.rd { d.wr - d.rd } else { d.wr + BUF_SIZE - d.rd };
}

fn save_into(out: u8[>..]&) {
    var head: Device[1] = [g_mcry];
    var pend: i16[>..] = [];
    if g_on {
        let n = pending_count();
        pend.resize(n * 2, 0);
        var at = g_mcry.rd;
        for i in n {
            pend[i * 2] = g_buf_l[at];
            pend[i * 2 + 1] = g_buf_r[at];
            at += 1;
            if at >= BUF_SIZE { at = 0; }
        }
    }
    var on: bool[1] = [g_on];
    to_bytes(on[..], out);
    to_bytes(head[..], out);
    to_bytes(pend, out);
}

// data を読む。apply が false なら確かめるだけ。付いているかどうかが今の構成と違えば断る。
fn load_from(data: const u8[:], apply: bool) -> bool {
    let e1, k1 = image_end(data, 0);
    guard k1 else { return false; }
    let on, ok1 = from_bytes<bool[>..]>(data[..e1]);
    guard ok1 && on.len == 1 && on[0] == g_on else { return false; }
    let e2, k2 = image_end(data, e1);
    guard k2 else { return false; }
    let head, ok2 = from_bytes<Device[>..]>(data[e1..e2]);
    guard ok2 && head.len == 1 else { return false; }
    let e3, k3 = image_end(data, e2);
    guard k3 && e3 == data.len else { return false; }
    let pend, ok3 = from_bytes<i16[>..]>(data[e2..e3]);
    guard ok3 && (pend.len & 1) == 0 && pend.len / 2 < BUF_SIZE else { return false; }
    let h = head[0];
    guard h.wr >= 0 && h.wr < BUF_SIZE && h.rd >= 0 && h.rd < BUF_SIZE else { return false; }
    if !g_on { guard pend.len == 0 else { return false; } }
    if !apply { return true; }
    g_mcry = h;
    if g_on {
        // 読み出し位置を 0 に寄せて置き直す
        clear_buf();
        let n = pend.len / 2;
        for i in n {
            g_buf_l[i] = pend[i * 2];
            g_buf_r[i] = pend[i * 2 + 1];
        }
        g_mcry.rd = 0;
        g_mcry.wr = n as i32;
    }
    return true;
}

// uleb の長さを前に置いた to_bytes の像の終わり (syl::image_end と同じ)
fn image_end(data: const u8[:], at: i64) -> i64, bool {
    if at >= data.len { return at, false; }
    let payload, prefix = parse_uleb(data[at..]);
    if prefix == 0 || payload < 0 || payload > data.len - at - prefix { return at, false; }
    return at + prefix + payload, true;
}
