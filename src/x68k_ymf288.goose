// YMF288 (OPN3-L)。Mercury Unit の FM 音源。FM Sound Generator (fmgen) の Y288 / OPNABase / OPNBase /
// PSG を Goose に書き直したもの。
//
//   FM Sound Generator with OPN/OPM interface
//   Copyright (C) by cisc 1998, 2003.
//
// 元のコード (fmgen.cpp / fmgeninl.h / fmtimer.cpp / opna.cpp / psg.cpp) の条件は
// src/sound/fmgen-readme.txt にあり、その本文を改変せずに添えています。
//
// 書き直しで変えた点:
//   - C++ のクラスを構造体と関数にした。表は x68k_opm.goose と共有する (OPM と同じ fmgen の表)。
//   - OPN 型のオペレータ (SSG 型エンベロープを含む) だけを持つ。ADPCM-B は Y288 にないので除いた。
//   - リズム音源は除いた。arcl_windows_x68k (px68k) はリズムの WAV を「システムのフォルダ名 + 2608_BD.WAV」
//     のように区切りなしでつないだ名前で探すので見つからず、リズムは鳴らない。それと同じにした。
//   - 初期化されていなかったメンバ (fnum2、PSG の数え など) は 0 から始まる。
//   - YMF288 は 1 個だけ持つ。arcl は 2 個作るが、2 個目には書き込む番地がないので鳴らない。
//   - C で符号付き整数があふれていた式は、MSVC と同じ 2 の補数の折り返しを明示して計算する。
// 計算の結果は元のコードと同じになるよう、式の順序と型を合わせてある。

import std;
import math;
import .x68k_opm;
namespace y288;

let LFO_ENTS = 256;
let EG_BOTTOM = 955;
let EG_COUNT_RESET = 786048;   // (2047 * 3) << FM_RATIOBITS

let PH_NEXT = 0;
let PH_ATTACK = 1;
let PH_DECAY = 2;
let PH_SUSTAIN = 3;
let PH_RELEASE = 4;
let PH_OFF = 5;

// Operator::ssgenvtable[8][2][3][2] を平らにしたもの
let SSG_ENV_TABLE: i32[96] = [
    1, 1, 1, 1, 1, 1,   0, 1, 1, 1, 1, 1,
    0, 1, 2, 0, 2, 0,   0, 1, 2, 0, 2, 0,
    1, -1, 0, 1, 1, -1,   0, 1, 1, -1, 0, 1,
    1, -1, 0, 0, 0, 0,   0, 1, 0, 0, 0, 0,
    2, -1, 2, -1, 2, -1,   1, -1, 2, -1, 2, -1,
    1, -1, 0, 0, 0, 0,   1, -1, 0, 0, 0, 0,
    0, 1, 1, -1, 0, 1,   1, -1, 0, 1, 1, -1,
    0, 1, 2, 0, 2, 0,   1, -1, 2, 0, 2, 0,
];

// OPNABase の LFO の波形と、OPNBase の LFO の速さ
var g_lfo_am: i32[256] = [0; 256];
var g_lfo_pm: i32[256] = [0; 256];
var g_built = false;

fn build_tables() {
    opm::build_tables();
    if g_built { return; }
    g_built = true;
    for c: i32 in 256 {
        g_lfo_pm[c] = c;
        let v = if c < 0x80 { 0xFF - c * 2 } else { (c - 0x80) * 2 };
        g_lfo_am[c] = v & ~3;
    }
}

// ---------------------------------------------------------------
// チップ全体で共有する値 (fmgen の Chip)
// ---------------------------------------------------------------

struct Chip {
    ratio: u32 = 0,
    aml: u32 = 0,
    pml: u32 = 0,
    pmv: i32 = 0,
    multable: u32[64] = [0; 64],
}

fn set_ratio(chip: Chip&, ratio: u32) {
    if chip.ratio == ratio { return; }
    chip.ratio = ratio;
    let dt2lv: f32[4] = [1.0, 1.414, 1.581, 1.732];
    for h in 4 {
        let rr: f64 = (dt2lv[h] as f64) * ratio;
        for l in 16 {
            let mul: i32 = if l != 0 { (l * 2) as i32 } else { 1 };
            chip.multable[h * 16 + l] = (mul * rr) as! u32;
        }
    }
}

// ---------------------------------------------------------------
// オペレータ (fmgen の Operator、OPN 型)
// ---------------------------------------------------------------

struct Op {
    out: i32 = 0,
    out2: i32 = 0,
    dp: u32 = 0,
    detune: u32 = 0,
    detune2: u32 = 0,
    multiple: u32 = 0,
    pg_count: u32 = 0,
    pg_diff: u32 = 0,
    pg_diff_lfo: i32 = 0,
    bn: u32 = 0,
    eg_level: i32 = 0,
    eg_next: i32 = 0,
    eg_count: i32 = 0,
    eg_count_diff: i32 = 0,
    eg_out: i32 = 0,
    tl_out: i32 = 0,
    eg_rate: i32 = 0,
    eg_curve_count: i32 = 0,
    ssg_offset: i32 = 0,
    ssg_vector: i32 = 0,
    ssg_phase: i32 = 0,
    ksr: u32 = 0,
    eg_phase: i32 = 0,
    ams_row: i32 = 0,
    ms: u32 = 0,
    tl: i32 = 0,
    tl_latch: i32 = 0,
    ar: u32 = 0,
    dr: u32 = 0,
    sr: u32 = 0,
    sl: i32 = 0,
    rr: u32 = 0,
    ks: u32 = 0,
    ssg_type: u32 = 0,
    keyon: bool = false,
    amon: bool = false,
    param_changed: bool = false,
    mute: bool = false,
}

fn rate_limit(base: u32, ksr: u32) -> u32 { return min(63, base + ksr); }

// ssgenvtable[type & 7][m][ssg_phase] を平らな表で引く。KeyOn の直後は ssg_phase が -1 のまま
// Prepare から引かれることがあり、元のコードはひとつ前の行の終わりを読む。平らな表でも同じ値になる。
fn set_ssg_table(op: Op&) {
    let m: i32 = if op.ar >= (if op.ssg_type == 8 || op.ssg_type == 12 { 56 } else { 60 }) { 1 } else { 0 };
    let at = max(0, (((op.ssg_type & 7) as i32) * 2 + m) * 6 + op.ssg_phase * 2);
    op.ssg_offset = SSG_ENV_TABLE[at] * 0x200;
    op.ssg_vector = SSG_ENV_TABLE[at + 1];
}

fn eg_update(op: Op&) {
    if op.ssg_type == 0 {
        op.eg_out = min(op.tl_out + op.eg_level, 0x3FF) * 8;
    } else {
        op.eg_out = min(op.tl_out + op.eg_level * op.ssg_vector + op.ssg_offset, 0x3FF) * 8;
    }
}

fn set_eg_rate(op: Op&, chip: Chip&, rate: u32) {
    op.eg_rate = rate as i32;
    op.eg_count_diff = ((opm::DECAY_TABLE2[(rate / 4) & 15] as! u32) * chip.ratio) as! i32;
}

fn shift_phase(op: Op&, chip: Chip&, next: i32) {
    var phase = next;
    if phase == PH_ATTACK {
        op.tl = op.tl_latch;
        if op.ssg_type != 0 {
            op.ssg_phase += 1;
            if op.ssg_phase > 2 { op.ssg_phase = 1; }
            set_ssg_table(op);
        }
        if op.ar + op.ksr < 62 {
            set_eg_rate(op, chip, if op.ar != 0 { rate_limit(op.ar, op.ksr) } else { 0 });
            op.eg_phase = PH_ATTACK;
            return;
        }
        phase = PH_DECAY;
    }
    if phase == PH_DECAY {
        if op.sl != 0 {
            op.eg_level = 0;
            op.eg_next = if op.ssg_type != 0 { min(op.sl * 8, 0x200) } else { op.sl * 8 };
            set_eg_rate(op, chip, if op.dr != 0 { rate_limit(op.dr, op.ksr) } else { 0 });
            op.eg_phase = PH_DECAY;
            return;
        }
        phase = PH_SUSTAIN;
    }
    if phase == PH_SUSTAIN {
        op.eg_level = op.sl * 8;
        op.eg_next = if op.ssg_type != 0 { 0x200 } else { 0x400 };
        set_eg_rate(op, chip, if op.sr != 0 { rate_limit(op.sr, op.ksr) } else { 0 });
        op.eg_phase = PH_SUSTAIN;
        return;
    }
    if phase == PH_RELEASE {
        if op.ssg_type != 0 {
            op.eg_level = op.eg_level * op.ssg_vector + op.ssg_offset;
            op.ssg_vector = 1;
            op.ssg_offset = 0;
        }
        if op.eg_phase == PH_ATTACK || op.eg_level < EG_BOTTOM {
            op.eg_next = 0x400;
            set_eg_rate(op, chip, rate_limit(op.rr, op.ksr));
            op.eg_phase = PH_RELEASE;
            return;
        }
    }
    op.eg_level = EG_BOTTOM;
    op.eg_next = EG_BOTTOM;
    eg_update(op);
    set_eg_rate(op, chip, 0);
    op.eg_phase = PH_OFF;
}

fn op_reset(op: Op&, chip: Chip&) {
    op.tl = 127;
    op.tl_latch = 127;
    shift_phase(op, chip, PH_OFF);
    op.eg_count = 0;
    op.eg_curve_count = 0;
    op.ssg_phase = 0;
    op.pg_count = 0;
    op.out = 0;
    op.out2 = 0;
    op.param_changed = true;
}

fn op_prepare(op: Op&, chip: Chip&) {
    guard op.param_changed else { return; }
    op.param_changed = false;
    op.pg_diff = (op.dp + (opm::DT_TABLE[(op.detune + op.bn) & 255] as! u32)) * chip.multable[(op.detune2 * 16 + op.multiple) & 63];
    op.pg_diff_lfo = (op.pg_diff >> 11) as i32;
    op.ksr = op.bn >> (3 - op.ks);
    op.tl_out = if op.mute { 0x3FF } else { op.tl * 8 };
    if op.eg_phase == PH_ATTACK {
        set_eg_rate(op, chip, if op.ar != 0 { rate_limit(op.ar, op.ksr) } else { 0 });
    } else if op.eg_phase == PH_DECAY {
        set_eg_rate(op, chip, if op.dr != 0 { rate_limit(op.dr, op.ksr) } else { 0 });
        op.eg_next = op.sl * 8;
    } else if op.eg_phase == PH_SUSTAIN {
        set_eg_rate(op, chip, if op.sr != 0 { rate_limit(op.sr, op.ksr) } else { 0 });
    } else if op.eg_phase == PH_RELEASE {
        set_eg_rate(op, chip, rate_limit(op.rr, op.ksr));
    }
    if op.ssg_type != 0 && op.eg_phase != PH_RELEASE { set_ssg_table(op); }
    op.ams_row = if op.amon { ((op.ms >> 4) & 3) as i32 } else { 0 };
    eg_update(op);
}

fn key_on(op: Op&, chip: Chip&) {
    if op.keyon { return; }
    op.keyon = true;
    if op.eg_phase == PH_OFF || op.eg_phase == PH_RELEASE {
        op.ssg_phase = -1;
        shift_phase(op, chip, PH_ATTACK);
        eg_update(op);
        op.out = 0;
        op.out2 = 0;
        op.pg_count = 0;
    }
}

fn key_off(op: Op&, chip: Chip&) {
    guard op.keyon else { return; }
    op.keyon = false;
    shift_phase(op, chip, PH_RELEASE);
}

fn eg_calc(op: Op&, chip: Chip&) {
    op.eg_count = EG_COUNT_RESET;
    let at = (op.eg_rate & 63) * 8 + (op.eg_curve_count & 7);
    if op.eg_phase == PH_ATTACK {
        let c: i32 = opm::ATTACK_TABLE[at];
        if c >= 0 {
            op.eg_level -= 1 + (op.eg_level >> c);
            if op.eg_level <= 0 { shift_phase(op, chip, PH_DECAY); }
        }
        eg_update(op);
    } else if op.ssg_type == 0 {
        op.eg_level += opm::DECAY_TABLE1[at];
        if op.eg_level >= op.eg_next { shift_phase(op, chip, op.eg_phase + 1); }
        eg_update(op);
    } else {
        op.eg_level += 4 * (opm::DECAY_TABLE1[at] as i32);
        if op.eg_level >= op.eg_next {
            eg_update(op);
            if op.eg_phase == PH_DECAY {
                shift_phase(op, chip, PH_SUSTAIN);
            } else if op.eg_phase == PH_SUSTAIN {
                shift_phase(op, chip, PH_ATTACK);
            } else if op.eg_phase == PH_RELEASE {
                shift_phase(op, chip, PH_OFF);
            }
        }
    }
    op.eg_curve_count = (op.eg_curve_count + 1) & 7;
}

inline fn eg_step(op: Op&, chip: Chip&) {
    op.eg_count -= op.eg_count_diff;
    if op.eg_count <= 0 { eg_calc(op, chip); }
}

inline fn sine(s: i32) -> u32 { return opm::g_sine[s & 1023]; }
inline fn log_to_lin(a: u32) -> i32 { return if a < 8192 { opm::g_cl[a] } else { 0 }; }

inline fn pg_calc(op: Op&) -> u32 {
    let ret = op.pg_count;
    op.pg_count += op.pg_diff;
    return ret;
}

inline fn pg_calc_l(op: Op&, chip: Chip&) -> u32 {
    let ret = op.pg_count;
    let wobble: i32 = (((op.pg_diff_lfo as i64) * chip.pmv) as! i32) >> 5;
    op.pg_count += op.pg_diff + (wobble as! u32);
    return ret;
}

fn feedback(input: i32, fb: u32) -> i32 {
    return ((((input as! u32) << 17) as! i32) >> fb) >> 19;
}

inline fn am_of(op: Op&, chip: Chip&) -> u32 {
    return opm::g_am[(op.ams_row * LFO_ENTS + chip.aml as i32) & (4 * LFO_ENTS - 1)];
}

fn op_calc(op: Op&, chip: Chip&, input: i32) -> i32 {
    eg_step(op, chip);
    op.out2 = op.out;
    let pgin = ((pg_calc(op) >> 19) as i32) + (input >> 1);
    op.out = log_to_lin((op.eg_out as! u32) + sine(pgin));
    return op.out;
}

fn op_calc_l(op: Op&, chip: Chip&, input: i32) -> i32 {
    eg_step(op, chip);
    let pgin = ((pg_calc_l(op, chip) >> 19) as i32) + (input >> 1);
    op.out = log_to_lin((op.eg_out as! u32) + sine(pgin) + am_of(op, chip));
    return op.out;
}

fn op_calc_fb(op: Op&, chip: Chip&, fb: u32) -> i32 {
    eg_step(op, chip);
    let input = op.out + op.out2;
    op.out2 = op.out;
    var pgin = (pg_calc(op) >> 19) as i32;
    if fb < 31 { pgin += feedback(input, fb); }
    op.out = log_to_lin((op.eg_out as! u32) + sine(pgin));
    return op.out2;
}

fn op_calc_fbl(op: Op&, chip: Chip&, fb: u32) -> i32 {
    eg_step(op, chip);
    let input = op.out + op.out2;
    op.out2 = op.out;
    var pgin = (pg_calc_l(op, chip) >> 19) as i32;
    if fb < 31 { pgin += feedback(input, fb); }
    op.out = log_to_lin((op.eg_out as! u32) + sine(pgin) + am_of(op, chip));
    return op.out;
}

fn op_set_fnum(op: Op&, f: u32) {
    op.dp = (f & 2047) << ((f >> 11) & 7);
    op.bn = opm::NOTE_TABLE[(f >> 7) & 127];
    op.param_changed = true;
}

// ---------------------------------------------------------------
// チャンネル (fmgen の Channel4)
// ---------------------------------------------------------------

struct Channel {
    fb: u32 = 31,
    algo: i32 = 0,
    pms_row: i32 = 0,
    op: Op[4] = [Op {}; 4],
}

fn ch_set_algorithm(c: Channel&, algo: u32) {
    c.op[0].out = 0;
    c.op[0].out2 = 0;
    c.algo = (algo & 7) as i32;
}

fn ch_prepare(c: Channel&, chip: Chip&) -> u32 {
    for i in 4 { op_prepare(c.op[i], chip); }
    c.pms_row = (c.op[0].ms & 7) as i32;
    var key: u32 = 0;
    var any_am = false;
    for i in 4 {
        if c.op[i].eg_phase != PH_OFF { key = 1; }
        if c.op[i].amon { any_am = true; }
    }
    let mask: u32 = if any_am { 0x37 } else { 7 };
    return key | (if (c.op[0].ms & mask) != 0 { 2 } else { 0 });
}

fn ch_key_control(c: Channel&, chip: Chip&, key: u32) {
    for i in 4 {
        if (key & (1 << i)) != 0 { key_on(c.op[i], chip); } else { key_off(c.op[i], chip); }
    }
}

fn ch_calc(c: Channel&, chip: Chip&) -> i32 {
    var r: i32 = 0;
    let fb = c.fb;
    match c.algo {
        0 => {
            op_calc(c.op[2], chip, c.op[1].out);
            op_calc(c.op[1], chip, c.op[0].out);
            r = op_calc(c.op[3], chip, c.op[2].out);
            op_calc_fb(c.op[0], chip, fb);
        },
        1 => {
            op_calc(c.op[2], chip, c.op[0].out + c.op[1].out);
            op_calc(c.op[1], chip, 0);
            r = op_calc(c.op[3], chip, c.op[2].out);
            op_calc_fb(c.op[0], chip, fb);
        },
        2 => {
            op_calc(c.op[2], chip, c.op[1].out);
            op_calc(c.op[1], chip, 0);
            r = op_calc(c.op[3], chip, c.op[0].out + c.op[2].out);
            op_calc_fb(c.op[0], chip, fb);
        },
        3 => {
            op_calc(c.op[2], chip, 0);
            op_calc(c.op[1], chip, c.op[0].out);
            r = op_calc(c.op[3], chip, c.op[1].out + c.op[2].out);
            op_calc_fb(c.op[0], chip, fb);
        },
        4 => {
            op_calc(c.op[2], chip, 0);
            r = op_calc(c.op[1], chip, c.op[0].out);
            r += op_calc(c.op[3], chip, c.op[2].out);
            op_calc_fb(c.op[0], chip, fb);
        },
        5 => {
            r = op_calc(c.op[2], chip, c.op[0].out);
            r += op_calc(c.op[1], chip, c.op[0].out);
            r += op_calc(c.op[3], chip, c.op[0].out);
            op_calc_fb(c.op[0], chip, fb);
        },
        6 => {
            r = op_calc(c.op[2], chip, 0);
            r += op_calc(c.op[1], chip, c.op[0].out);
            r += op_calc(c.op[3], chip, 0);
            op_calc_fb(c.op[0], chip, fb);
        },
        _ => {
            r = op_calc(c.op[2], chip, 0);
            r += op_calc(c.op[1], chip, 0);
            r += op_calc(c.op[3], chip, 0);
            r += op_calc_fb(c.op[0], chip, fb);
        },
    }
    return r;
}

fn ch_calc_l(c: Channel&, chip: Chip&) -> i32 {
    chip.pmv = opm::g_pm[(c.pms_row * LFO_ENTS + chip.pml as i32) & (8 * LFO_ENTS - 1)];
    var r: i32 = 0;
    let fb = c.fb;
    match c.algo {
        0 => {
            op_calc_l(c.op[2], chip, c.op[1].out);
            op_calc_l(c.op[1], chip, c.op[0].out);
            r = op_calc_l(c.op[3], chip, c.op[2].out);
            op_calc_fbl(c.op[0], chip, fb);
        },
        1 => {
            op_calc_l(c.op[2], chip, c.op[0].out + c.op[1].out);
            op_calc_l(c.op[1], chip, 0);
            r = op_calc_l(c.op[3], chip, c.op[2].out);
            op_calc_fbl(c.op[0], chip, fb);
        },
        2 => {
            op_calc_l(c.op[2], chip, c.op[1].out);
            op_calc_l(c.op[1], chip, 0);
            r = op_calc_l(c.op[3], chip, c.op[0].out + c.op[2].out);
            op_calc_fbl(c.op[0], chip, fb);
        },
        3 => {
            op_calc_l(c.op[2], chip, 0);
            op_calc_l(c.op[1], chip, c.op[0].out);
            r = op_calc_l(c.op[3], chip, c.op[1].out + c.op[2].out);
            op_calc_fbl(c.op[0], chip, fb);
        },
        4 => {
            op_calc_l(c.op[2], chip, 0);
            r = op_calc_l(c.op[1], chip, c.op[0].out);
            r += op_calc_l(c.op[3], chip, c.op[2].out);
            op_calc_fbl(c.op[0], chip, fb);
        },
        5 => {
            r = op_calc_l(c.op[2], chip, c.op[0].out);
            r += op_calc_l(c.op[1], chip, c.op[0].out);
            r += op_calc_l(c.op[3], chip, c.op[0].out);
            op_calc_fbl(c.op[0], chip, fb);
        },
        6 => {
            r = op_calc_l(c.op[2], chip, 0);
            r += op_calc_l(c.op[1], chip, c.op[0].out);
            r += op_calc_l(c.op[3], chip, 0);
            op_calc_fbl(c.op[0], chip, fb);
        },
        _ => {
            r = op_calc_l(c.op[2], chip, 0);
            r += op_calc_l(c.op[1], chip, 0);
            r += op_calc_l(c.op[3], chip, 0);
            r += op_calc_fbl(c.op[0], chip, fb);
        },
    }
    return r;
}

// ---------------------------------------------------------------
// SSG (fmgen の PSG)
// ---------------------------------------------------------------

let PSG_TONE_SHIFT = 24;
let PSG_ENV_SHIFT = 22;
let PSG_NOISE_SHIFT = 14;
let PSG_OVERSAMPLING = 2;
let PSG_NOISE_ENTS = 2048;

var g_noise: u32[2048] = [0; 2048];
var g_noise_built = false;

fn build_noise() {
    if g_noise_built { return; }
    g_noise_built = true;
    // 元のコードは int で計算し、左シフトがあふれる。下位 17 ビットしか残さないので u32 で同じ値になる
    var noise: u32 = 14321;
    for i in PSG_NOISE_ENTS {
        var n: u32 = 0;
        for _ in 32 {
            n = n * 2 + (noise & 1);
            noise = (noise >> 1) | (((noise << 14) ^ (noise << 16)) & 0x10000);
        }
        g_noise[i] = n;
    }
}

struct Psg {
    reg: u8[16] = [0; 16],
    env_row: i32 = 0,                 // envelop が指す行 (形 0-15)
    olevel: u32[3] = [0; 3],
    scount: u32[3] = [0; 3],
    speriod: u32[3] = [0; 3],
    ecount: u32 = 0,
    eperiod: u32 = 0,
    ncount: u32 = 0,
    nperiod: u32 = 0,
    tperiodbase: u32 = 0,
    eperiodbase: u32 = 0,
    nperiodbase: u32 = 0,
    mask: i32 = 0x3F,
    emit: i32[32] = [0; 32],          // EmitTable (音量の表)
    envtable: u32[1024] = [0; 1024],  // enveloptable[16][64]
}

fn psg_tone_period(p: Psg&, ch: i64) -> u32 {
    let tmp: u32 = ((p.reg[ch * 2]) + (p.reg[ch * 2 + 1] as u32) * 256) & 0xFFF;
    return if tmp != 0 { p.tperiodbase / tmp } else { p.tperiodbase };
}

fn psg_set_clock(p: Psg&, clock: i32, rate: i32) {
    p.tperiodbase = ((16777216.0 / 4.0) * (clock) / (rate)) as! u32;
    p.eperiodbase = ((4194304.0 / 4.0) * (clock) / (rate)) as! u32;
    p.nperiodbase = ((16384.0 / 4.0) * (clock) / (rate)) as! u32;
    for ch in 3 { p.speriod[ch] = psg_tone_period(p, ch); }
    let n: u32 = p.reg[6] & 0x1F;
    p.nperiod = if n != 0 { p.nperiodbase / n / 2 } else { p.nperiodbase / 2 };
    let e: u32 = ((p.reg[11]) + (p.reg[12] as u32) * 256) & 0xFFFF;
    p.eperiod = if e != 0 { p.eperiodbase / e } else { p.eperiodbase * 2 };
}

fn psg_set_channel_mask(p: Psg&, c: i32) {
    p.mask = ~c;
    for i in 3 {
        p.olevel[i] = if (p.mask & (1 << i)) != 0 { p.emit[((p.reg[8 + i] & 15) * 2 + 1) as i64] as! u32 } else { 0 };
    }
}

fn psg_make_envelope_table(p: Psg&) {
    let table1: u8[32] = [2, 0, 2, 0, 2, 0, 2, 0, 1, 0, 1, 0, 1, 0, 1, 0,
                          2, 2, 2, 0, 2, 1, 2, 3, 1, 1, 1, 3, 1, 2, 1, 0];
    let table2: u8[4] = [0, 0, 31, 31];
    let table3: u8[4] = [0, 1, 255, 0];
    var at: i64 = 0;
    for i in 32 {
        var v: u8 = table2[table1[i]];
        for _ in 32 {
            p.envtable[at] = p.emit[v & 31] as! u32;
            at += 1;
            v = v + table3[table1[i]];
        }
    }
}

fn psg_set_volume(p: Psg&, volume: i32) {
    var base: f64 = 16384.0 / 3.0 * pow(10.0, (volume) / 40.0);
    var i = 31;
    while i >= 2 {
        p.emit[i] = base as! i32;
        base /= 1.189207115;
        i -= 1;
    }
    p.emit[1] = 0;
    p.emit[0] = 0;
    psg_make_envelope_table(p);
    psg_set_channel_mask(p, ~p.mask);
}

fn psg_set_reg(p: Psg&, regnum: u32, data_in: u8) {
    if regnum >= 0x10 { return; }
    var data = data_in;
    p.reg[regnum] = data;
    match regnum {
        0, 1 => { p.speriod[0] = psg_tone_period(p, 0); },
        2, 3 => { p.speriod[1] = psg_tone_period(p, 1); },
        4, 5 => { p.speriod[2] = psg_tone_period(p, 2); },
        6 => {
            data &= 0x1F;
            p.nperiod = if data != 0 { p.nperiodbase / data } else { p.nperiodbase };
        },
        8 => { p.olevel[0] = if (p.mask & 1) != 0 { p.emit[((data & 15) * 2 + 1) as i64] as! u32 } else { 0 }; },
        9 => { p.olevel[1] = if (p.mask & 2) != 0 { p.emit[((data & 15) * 2 + 1) as i64] as! u32 } else { 0 }; },
        10 => { p.olevel[2] = if (p.mask & 4) != 0 { p.emit[((data & 15) * 2 + 1) as i64] as! u32 } else { 0 }; },
        11, 12 => {
            let e: u32 = ((p.reg[11]) + (p.reg[12] as u32) * 256) & 0xFFFF;
            p.eperiod = if e != 0 { p.eperiodbase / e } else { p.eperiodbase * 2 };
        },
        13 => {
            p.ecount = 0;
            p.env_row = (data & 15);
        },
        _ => {},
    }
}

fn psg_reset(p: Psg&) {
    for i: u32 in 14 { psg_set_reg(p, i, 0); }
    psg_set_reg(p, 7, 0xFF);
    psg_set_reg(p, 14, 0xFF);
    psg_set_reg(p, 15, 0xFF);
}

inline fn store(dest: i16&, v: i32) {
    dest = clamp((dest) + v, -0x8000, 0x7FFF) as! i16;
}

// olevel / env に符号 (x は 0 か -1) を付けて足す: (v + x) ^ x
inline fn signed_level(v: u32, x: i32) -> i32 {
    return ((v + (x as! u32)) ^ (x as! u32)) as! i32;
}

fn psg_noise(p: Psg&) -> u32 {
    let n = g_noise[((p.ncount >> (PSG_NOISE_SHIFT + PSG_OVERSAMPLING + 6)) & (PSG_NOISE_ENTS - 1)) as i64]
        >> ((p.ncount >> (PSG_NOISE_SHIFT + PSG_OVERSAMPLING + 1)) & 31);
    p.ncount += p.nperiod;
    return n;
}

fn psg_mix(p: Psg&, dest: i16[:]) {
    let r7: u8 = ~p.reg[7];
    if ((r7 & 0x3F) | ((p.reg[8] | p.reg[9] | p.reg[10]) & 0x1F)) == 0 { return; }
    let one: u32 = 1 << PSG_TONE_SHIFT;
    var chen: u32[3] = [0; 3];
    var nen: u32[3] = [0; 3];
    for i in 3 {
        chen[i] = if (r7 & (1 << i)) != 0 && p.speriod[i] <= one { 1 } else { 0 };
        nen[i] = ((r7 >> (3 + i)) & 1);
    }
    let use_env: bool[3] = [(p.mask & 1) != 0 && (p.reg[8] & 0x10) != 0, (p.mask & 2) != 0 && (p.reg[9] & 0x10) != 0,
        (p.mask & 4) != 0 && (p.reg[10] & 0x10) != 0];
    let sc_shift = PSG_TONE_SHIFT + PSG_OVERSAMPLING;
    let nsamples = dest.len / 2;
    if !use_env[0] && !use_env[1] && !use_env[2] {
        if (r7 & 0x38) == 0 {
            for i in nsamples {
                var sample: i32 = 0;
                for _ in 1 << PSG_OVERSAMPLING {
                    for ch in 3 {
                        let x: i32 = (((p.scount[ch] >> sc_shift) & chen[ch]) as i32) - 1;
                        sample = (sample as i64 + signed_level(p.olevel[ch], x)) as! i32;
                        p.scount[ch] += p.speriod[ch];
                    }
                }
                sample /= 1 << PSG_OVERSAMPLING;
                store(dest[i * 2], sample);
                store(dest[i * 2 + 1], sample);
            }
        } else {
            for i in nsamples {
                var sample: i32 = 0;
                for _ in 1 << PSG_OVERSAMPLING {
                    let noise = psg_noise(p);
                    for ch in 3 {
                        let x: i32 = ((((p.scount[ch] >> sc_shift) & chen[ch]) | (nen[ch] & noise)) as i32) - 1;
                        sample = (sample as i64 + signed_level(p.olevel[ch], x)) as! i32;
                        p.scount[ch] += p.speriod[ch];
                    }
                }
                sample /= 1 << PSG_OVERSAMPLING;
                store(dest[i * 2], sample);
                store(dest[i * 2 + 1], sample);
            }
        }
        // エンベロープは使っていないが、数えだけ進める (元のコードと同じ)
        var ec: u32 = (p.ecount >> 8) + (p.eperiod >> (8 - PSG_OVERSAMPLING)) * (nsamples as! u32);
        if ec >= (1 << (PSG_ENV_SHIFT + 6 + PSG_OVERSAMPLING - 8)) {
            if (p.reg[13] & 0x0B) != 0x0A { ec |= 1 << (PSG_ENV_SHIFT + 5 + PSG_OVERSAMPLING - 8); }
            ec &= (1 << (PSG_ENV_SHIFT + 6 + PSG_OVERSAMPLING - 8)) - 1;
        }
        p.ecount = ec << 8;
    } else {
        let row = (p.env_row as i64) * 64;
        for i in nsamples {
            var sample: i32 = 0;
            for _ in 1 << PSG_OVERSAMPLING {
                let env = p.envtable[row + ((p.ecount >> (PSG_ENV_SHIFT + PSG_OVERSAMPLING)) & 63)];
                p.ecount += p.eperiod;
                if p.ecount >= (1 << (PSG_ENV_SHIFT + 6 + PSG_OVERSAMPLING)) {
                    if (p.reg[13] & 0x0B) != 0x0A { p.ecount |= 1 << (PSG_ENV_SHIFT + 5 + PSG_OVERSAMPLING); }
                    p.ecount &= (1 << (PSG_ENV_SHIFT + 6 + PSG_OVERSAMPLING)) - 1;
                }
                let noise = psg_noise(p);
                for ch in 3 {
                    let x: i32 = ((((p.scount[ch] >> sc_shift) & chen[ch]) | (nen[ch] & noise)) as i32) - 1;
                    let lv = if use_env[ch] { env } else { p.olevel[ch] };
                    sample = (sample as i64 + signed_level(lv, x)) as! i32;
                    p.scount[ch] += p.speriod[ch];
                }
            }
            sample /= 1 << PSG_OVERSAMPLING;
            store(dest[i * 2], sample);
            store(dest[i * 2 + 1], sample);
        }
    }
}

// ---------------------------------------------------------------
// チップ (Y288 = OPNABase + OPNBase + Timer)
// ---------------------------------------------------------------

struct Ymf288 {
    chip: Chip = Chip {},
    ch: Channel[6] = [Channel {}; 6],
    psg: Psg = Psg {},
    // OPNBase
    fmvolume: i32 = 0,
    clock: u32 = 0,
    rate: u32 = 0,
    psgrate: u32 = 0,
    status: u32 = 0,
    prescale: i32 = 0,
    lfotable: u32[8] = [0; 8],
    // Timer
    regtc: u32 = 0,
    regta: u32[2] = [0; 2],
    timera: i32 = 0,
    timera_count: i32 = 0,
    timerb: i32 = 0,
    timerb_count: i32 = 0,
    timer_step: i32 = 0,
    cur_count: u32 = 0,     // YMF288::Count2 の端数 (0.1 us)
    // OPNABase
    pan: u8[6] = [0; 6],
    fnum2: u8[9] = [0; 9],
    reg22: u32 = 0,
    reg29: u32 = 0,
    stmask: u32 = 0,
    statusnext: u32 = 0,
    lfocount: u32 = 0,
    lfodcount: u32 = 0,
    fnum: u32[6] = [0; 6],
    fnum3: u32[3] = [0; 3],
    ibuf0: i32 = 0,         // Mix6 の ibuf[0] (捨てる側。読まれないが値は残る)
    // Y288
    mode288: bool = false,
    cur_reg: u32[2] = [0; 2],
    int_enabled: bool = false,
    irq: bool = false,      // 割り込みの要求 (Mercury が拾って消す)
}

fn update_status(o: Ymf288&) {
    if (o.status & o.stmask & o.reg29) != 0 && o.int_enabled { o.irq = true; }
}

fn set_status(o: Ymf288&, bits: u32) {
    if (o.status & bits) == 0 {
        o.status |= bits & o.stmask;
        update_status(o);
    }
}

fn reset_status(o: Ymf288&, bits: u32) {
    o.status &= ~bits;
    update_status(o);
}

fn set_timer_control(o: Ymf288&, data: u32) {
    let tmp = o.regtc ^ data;
    o.regtc = data & 0xFF;
    if (data & 0x10) != 0 { reset_status(o, 1); }
    if (data & 0x20) != 0 { reset_status(o, 2); }
    if (tmp & 1) != 0 { o.timera_count = if (data & 1) != 0 { o.timera } else { 0 }; }
    if (tmp & 2) != 0 { o.timerb_count = if (data & 2) != 0 { o.timerb } else { 0 }; }
}

fn set_timer_a(o: Ymf288&, addr: u32, data: u32) {
    o.regta[(addr & 1) as i64] = data & 0xFF;
    let tmp = (o.regta[0] << 2) + (o.regta[1] & 3);
    o.timera = ((1024 - tmp) as i32) * o.timer_step;
}

fn set_timer_b(o: Ymf288&, data: u32) {
    o.timerb = ((256 - data) as! i32) * o.timer_step;
}

// CSM は Y288 では使えない (0x27 の bit7 を落とす) ので、タイマ A は状態を立てるだけ
fn timer_count(o: Ymf288&, us: i32) {
    if o.timera_count != 0 {
        o.timera_count -= us << 16;
        if o.timera_count <= 0 {
            while o.timera_count <= 0 { o.timera_count += o.timera; }
            if (o.regtc & 4) != 0 { set_status(o, 1); }
        }
    }
    if o.timerb_count != 0 {
        o.timerb_count -= us << 12;
        if o.timerb_count <= 0 {
            while o.timerb_count <= 0 { o.timerb_count += o.timerb; }
            if (o.regtc & 8) != 0 { set_status(o, 2); }
        }
    }
}

// YMF288::Count2: clock は 0.1 us 単位
fn count2(o: Ymf288&, clock: u32) {
    o.cur_count += clock;
    timer_count(o, (o.cur_count / 10) as i32);
    o.cur_count %= 10;
}

fn set_prescaler(o: Ymf288&, p: i32) {
    let table: i32[6] = [6, 4, 3, 2, 2, 1];
    let table2: u32[8] = [108, 77, 71, 67, 62, 44, 8, 5];
    if o.prescale == p { return; }
    o.prescale = p;
    let fmclock: u32 = o.clock / (table[p * 2] as u32) / 12;
    o.rate = o.psgrate;
    let ratio: u32 = ((fmclock << 7) + o.rate / 2) / o.rate;
    o.timer_step = (1000000.0 * 65536.0 / (fmclock)) as! i32;
    set_ratio(o.chip, ratio);
    psg_set_clock(o.psg, (o.clock / (table[p * 2 + 1] as u32)) as i32, o.psgrate as i32);
    for i in 8 { o.lfotable[i] = (ratio << (2 + 14 - 7)) / table2[i]; }
}

fn rebuild_time_table(o: Ymf288&) {
    let p = o.prescale;
    o.prescale = 255;
    set_prescaler(o, p);
}

fn set_volume_fm(o: Ymf288&, db_in: i32) {
    let db = min(db_in, 20);
    let base: f32 = 16384.0;
    let ten: f32 = 10.0;
    let forty: f32 = 40.0;
    o.fmvolume = if db > -192 { (base * pow(ten, (db) / forty)) as! i32 } else { 0 };
}

// OPNBase::SetParameter
fn set_parameter(o: Ymf288&, c: i64, addr: u32, data: u32) {
    if (addr & 3) >= 3 { return; }
    let slot = opm::SLOT_TABLE[((addr >> 2) & 3) as i64];
    let op .= o.ch[c].op[slot];
    match (addr >> 4) & 15 {
        3 => {
            op.detune = ((data >> 4) & 7) * 0x20;
            op.multiple = data & 15;
            op.param_changed = true;
        },
        4 => {
            // CSM のチャンネル (2) の TL は CSM のあいだは保留 (Y288 では CSM にならない)
            let csm = (o.regtc & 0x80) != 0 && c == 2;
            if !csm {
                op.tl = (data & 0x7F) as i32;
                op.param_changed = true;
            }
            op.tl_latch = (data & 0x7F) as i32;
        },
        5 => {
            op.ks = (data >> 6) & 3;
            op.ar = (data & 0x1F) * 2;
            op.param_changed = true;
        },
        6 => {
            op.dr = (data & 0x1F) * 2;
            op.amon = (data & 0x80) != 0;
            op.param_changed = true;
        },
        7 => {
            op.sr = (data & 0x1F) * 2;
            op.param_changed = true;
        },
        8 => {
            op.sl = opm::SL_TABLE[((data >> 4) & 15) as i64];
            op.rr = (data & 15) * 4 + 2;
            op.param_changed = true;
        },
        9 => { op.ssg_type = if (data & 8) != 0 { data & 15 } else { 0 }; },
        _ => {},
    }
}

fn ch_set_ms(c: Channel&, ms: u32) {
    for i in 4 {
        c.op[i].ms = ms;
        c.op[i].param_changed = true;
    }
}

fn ch_set_fnum(c: Channel&, f: u32) {
    for i in 4 { op_set_fnum(c.op[i], f); }
}

// OPNABase::SetReg
fn base_set_reg(o: Ymf288&, addr: u32, data: u32) {
    var c: i64 = (addr & 3);
    match addr {
        0x24, 0x25 => { set_timer_a(o, addr, data); },
        0x26 => { set_timer_b(o, data); },
        0x27 => { set_timer_control(o, data); },
        0x28 => {
            if (data & 3) < 3 {
                let k = ((data & 3) + (if (data & 4) != 0 { 3 } else { 0 })) as i64;
                ch_key_control(o.ch[k], o.chip, data >> 4);
            }
        },
        0x29 => { o.reg29 = data; },
        0x2D, 0x2E, 0x2F => { set_prescaler(o, (addr - 0x2D) as i32); },
        0xA0, 0xA1, 0xA2, 0x1A0, 0x1A1, 0x1A2 => {
            if (addr & 0x100) != 0 { c += 3; }
            o.fnum[c] = data + (o.fnum2[c] as u32) * 0x100;
            ch_set_fnum(o.ch[c], o.fnum[c]);
        },
        0xA4, 0xA5, 0xA6, 0x1A4, 0x1A5, 0x1A6 => {
            if (addr & 0x100) != 0 { c += 3; }
            o.fnum2[c] = (data & 0xFF) as u8;
        },
        0xA8, 0xA9, 0xAA => { o.fnum3[c] = data + (o.fnum2[c + 6] as u32) * 0x100; },
        0xAC, 0xAD, 0xAE => { o.fnum2[c + 6] = (data & 0xFF) as u8; },
        0xB0, 0xB1, 0xB2, 0x1B0, 0x1B1, 0x1B2 => {
            if (addr & 0x100) != 0 { c += 3; }
            o.ch[c].fb = opm::FB_TABLE[((data >> 3) & 7) as i64];
            ch_set_algorithm(o.ch[c], data & 7);
        },
        0xB4, 0xB5, 0xB6, 0x1B4, 0x1B5, 0x1B6 => {
            if (addr & 0x100) != 0 { c += 3; }
            o.pan[c] = ((data >> 6) & 3) as u8;
            ch_set_ms(o.ch[c], data);
        },
        0x22 => {
            let modified = o.reg22 ^ data;
            o.reg22 = data;
            if (modified & 8) != 0 { o.lfocount = 0; }
            o.lfodcount = if (o.reg22 & 8) != 0 { o.lfotable[(o.reg22 & 7) as i64] } else { 0 };
        },
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 => { psg_set_reg(o.psg, addr, (data & 0xFF) as u8); },
        _ => {
            if c < 3 {
                if (addr & 0x100) != 0 { c += 3; }
                set_parameter(o, c, addr, data);
            }
        },
    }
}

// Y288::SetReg
fn set_reg(o: Ymf288&, addr_in: u32, data: u32) {
    let addr = addr_in & 0x1FF;
    match addr {
        0x10, 0x11, 0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D => {},   // リズム (鳴らさない)
        0x20 => { o.mode288 = (data & 2) != 0; },
        0x27 => { base_set_reg(o, addr, data & 0x7F); },        // CSM は無効
        0x29 => { o.reg29 = data; },
        0x2D, 0x2E, 0x2F => {},
        _ => { base_set_reg(o, addr, data); },
    }
}

fn get_reg(o: Ymf288&, addr: u32) -> u32 {
    if addr < 0x10 { return o.psg.reg[addr]; }
    if addr == 0xFF { return if o.mode288 { 2 } else { 1 }; }
    return 0;
}

// OPNABase::Reset (SetReg は OPNABase のもの)
fn base_reset(o: Ymf288&) {
    o.status = 0;
    set_prescaler(o, 0);
    o.timera_count = 0;
    o.timerb_count = 0;
    psg_reset(o.psg);
    for i: u32 in 0x20..0x28 { base_set_reg(o, i, 0); }
    for i: u32 in 0x30..0xC0 { base_set_reg(o, i, 0); }
    for i: u32 in 0x130..0x1C0 { base_set_reg(o, i, 0); }
    for i: u32 in 0x100..0x110 { base_set_reg(o, i, 0); }
    for i: u32 in 0x10..0x20 { base_set_reg(o, i, 0); }
    for i in 6 {
        o.pan[i] = 3;
        for k in 4 { op_reset(o.ch[i].op[k], o.chip); }
    }
    o.stmask = ~0x1C;
    o.statusnext = 0;
    o.lfocount = 0;
    o.status = 0;
    update_status(o);
}

// 電源を入れたときの状態 (YMF288 の生成から M288_Init、M288_SetVolume まで)。vol は px68k の MCR_VOL。
fn power_on(o: Ymf288&, int_enabled: bool, vol: i32) {
    build_tables();
    build_noise();
    o = Ymf288 {};
    psg_set_volume(o.psg, 0);
    psg_reset(o.psg);
    o.psg.mask = 0x3F;
    // Y288::Init (8 MHz, 44.1 kHz): SetRate、OPNABase::Init、Reset
    o.clock = 4000000;
    o.psgrate = 44100;
    rebuild_time_table(o);
    rebuild_time_table(o);
    base_reset(o);
    set_volume_fm(o, 0);
    psg_set_volume(o.psg, 0);
    psg_set_channel_mask(o.psg, 0);
    o.reg29 = 0x1F;
    base_reset(o);
    o.int_enabled = int_enabled;
    // M288_SetVolume
    let v1 = if vol != 0 { (16 - vol) * 4 - 24 } else { 192 };
    let v2 = if vol != 0 { (16 - vol) * 4 } else { 192 };
    set_volume_fm(o, -v1);
    psg_set_volume(o.psg, -v2);
}

// YMF288::WriteIO / ReadIO (port 0-3)
fn write_io(o: Ymf288&, port: u32, data: u8) {
    if (port & 1) != 0 {
        set_reg(o, if (port & 2) != 0 { o.cur_reg[1] + 0x100 } else { o.cur_reg[0] }, data);
    } else {
        o.cur_reg[((port >> 1) & 1) as i64] = data;
    }
}

fn read_io(o: Ymf288&, port: u32) -> u8 {
    if (port & 1) != 0 {
        return (get_reg(o, if (port & 2) != 0 { o.cur_reg[1] + 0x100 } else { o.cur_reg[0] }) & 0xFF) as u8;
    }
    if port != 0 {
        // ReadStatusEx
        let r = ((o.status | 8) & o.stmask);
        o.status |= o.statusnext;
        o.statusnext = 0;
        return (r & 0xFF) as u8;
    }
    return (o.status & 3) as u8;
}

fn lfo(o: Ymf288&) {
    let at = ((o.lfocount >> 15) & 0xFF) as i64;
    o.chip.pml = (g_lfo_pm[at] as u32) & 255;
    o.chip.aml = (g_lfo_am[at] as u32) & 255;
    o.lfocount += o.lfodcount;
}

inline fn to_sample(o: Ymf288&, s: i32) -> i32 {
    return (clamp(s, -0x8000, 0x7FFF) * o.fmvolume) >> 14;
}

fn fm_mix(o: Ymf288&, buf: i16[:]) {
    if o.fmvolume <= 0 { return; }
    // CSM でなければ 3 チャンネル目は普通の FNUM (Y288 では効果音モードにならない)
    if (o.regtc & 0xC0) == 0 {
        ch_set_fnum(o.ch[2], o.fnum[2]);
    } else {
        op_set_fnum(o.ch[2].op[0], o.fnum3[1]);
        op_set_fnum(o.ch[2].op[1], o.fnum3[2]);
        op_set_fnum(o.ch[2].op[2], o.fnum3[0]);
        op_set_fnum(o.ch[2].op[3], o.fnum[2]);
    }
    var act: u32 = (((ch_prepare(o.ch[2], o.chip) << 2) | ch_prepare(o.ch[1], o.chip)) << 2) | ch_prepare(o.ch[0], o.chip);
    if (o.reg29 & 0x80) != 0 {
        act |= (ch_prepare(o.ch[3], o.chip) | ((ch_prepare(o.ch[4], o.chip) | (ch_prepare(o.ch[5], o.chip) << 2)) << 2)) << 6;
    }
    if (o.reg22 & 8) == 0 { act &= 0x555; }
    if (act & 0x555) == 0 { return; }
    // Mix6
    var ibuf: i32[4] = [o.ibuf0, 0, 0, 0];
    let with_lfo = (act & 0xAAA) != 0;
    for i in buf.len / 2 {
        ibuf[1] = 0;
        ibuf[2] = 0;
        ibuf[3] = 0;
        if with_lfo { lfo(o); }
        for k in 6 {
            if (act & (1 << (k * 2))) == 0 { continue; }
            let v = if with_lfo { ch_calc_l(o.ch[k], o.chip) } else { ch_calc(o.ch[k], o.chip) };
            let to = o.pan[k] as i64;
            // ch0 だけは足さずに置く (元のコードの = と +=)
            ibuf[to] = if k == 0 { v } else { w32((ibuf[to] as i64) + v) };
        }
        store(buf[i * 2], to_sample(o, w32((ibuf[2] as i64) + ibuf[3])));
        store(buf[i * 2 + 1], to_sample(o, w32((ibuf[1] as i64) + ibuf[3])));
    }
    o.ibuf0 = ibuf[0];
}

inline fn w32(v: i64) -> i32 { return v as! i32; }

// Y288::Mix: FM、SSG の順に buf (左右交互) へ足す
fn mix(o: Ymf288&, buf: i16[:]) {
    fm_mix(o, buf);
    psg_mix(o.psg, buf);
}
