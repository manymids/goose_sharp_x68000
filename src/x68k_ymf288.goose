// YMF288 (OPN3-L) FM + SSG sound synthesizer for Mercury Unit.
//
// Clean-room Goose implementation built on the shared Yamaha FM hardware tables
// in x68k_opm.goose (ymfm, BSD-3-Clause). Contains no FMGEN code or tables.
// See COPYING.ymfm and THIRD_PARTY_NOTICES.md for license terms.

import .x68k_opm;

namespace y288;

// ---- Constants ----

let EG_ATTACK: u8 = 1;
let EG_DECAY: u8 = 2;
let EG_SUSTAIN: u8 = 3;
let EG_RELEASE: u8 = 4;
let EG_QUIET: u16 = 0x380;

// YMF288 on Mercury Unit: 8 MHz input clock, FM rate = 8,000,000 / 144 = 55,555.56 Hz.
// Represented exactly as 500,000 / 9 Hz vs host 44,100 Hz -> 500,000 vs 396,900.
let Y288_RATE_NUM: u64 = 500000;
let Y288_RATE_DEN: u64 = 396900;

// OPN LFO divider periods (in FM sample ticks) for reg 0x22 bits 2..0.
let OPN_LFO_DIV: u8[8] = [108, 77, 71, 67, 62, 44, 8, 5];

// OPN AM shift table for AMS 0..3.
let OPN_AM_SHIFT: u8[4] = [8, 3, 1, 0];

// OPN PM phase shift table: 8 PMS values * 8 LFO steps (from YM2608/YMF288 spec).
let OPN_PM_TABLE: u8[64] = [
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 1, 1, 1, 1,
    0, 0, 0, 1, 1, 1, 2, 2,
    0, 0, 1, 1, 2, 2, 3, 3,
    0, 0, 1, 2, 2, 2, 3, 4,
    0, 0, 2, 3, 4, 4, 5, 6,
    0, 0, 4, 6, 8, 8, 10, 12,
    0, 0, 8, 12, 16, 16, 20, 24,
];

// 32-step logarithmic SSG amplitude table (0..31 -> 0..4095).
let SSG_VOL_TABLE: i32[32] = [
    0, 0, 28, 35, 42, 50, 60, 72,
    86, 102, 122, 145, 173, 206, 246, 293,
    349, 416, 495, 590, 703, 837, 997, 1188,
    1415, 1685, 2007, 2390, 2847, 3391, 4039, 4095,
];

// ---- Ymf288 state ----

struct Ymf288 {
    irq: bool = false,
    int_enabled: bool = true,
    volume: i32 = 4096,

    // Register latches & 2-bank register file (0x000..0x1FF)
    addr0: u8 = 0,
    addr1: u8 = 0,
    regdata: u8[512] = [0; 512],
    // Latched high frequency bytes for A4..A6 (ch 0..5) and AC..AE (ch3 slots 0..2)
    fnum_hi_latch: u8[6] = [0; 6],
    ch3_hi_latch: u8[3] = [0; 3],
    // Committed block+fnum (14-bit: block[13:11] | fnum[10:0])
    ch_block_fnum: u16[6] = [0; 6],
    ch3_slot_bf: u16[3] = [0; 3],

    // Status & timers (in 10 MHz CPU clocks; Timer A unit = 180, Timer B unit = 2880)
    status: u8 = 0,
    timer_a_running: bool = false,
    timer_b_running: bool = false,
    timer_a_cnt: i32 = 0,
    timer_b_cnt: i32 = 0,

    // LFO
    lfo_div_cnt: u8 = 0,
    lfo_step: u8 = 0,

    // FM engine (6 channels, 24 operators: op index = ch*4 + slot, slot 0=O1, 1=O2, 2=O3, 3=O4)
    env_counter: u32 = 0,
    active_channels: u32 = 0,
    modified: bool = true,
    prepare_count: u32 = 0,

    ch_fb0: i16[6] = [0; 6],
    ch_fb1: i16[6] = [0; 6],
    ch_fb_in: i16[6] = [0; 6],

    op_phase: u32[24] = [0; 24],
    op_env_att: u16[24] = [0x3FF; 24],
    op_env_state: u8[24] = [EG_RELEASE; 24],
    op_ssg_inv: u8[24] = [0; 24],
    op_key_state: u8[24] = [0; 24],
    op_keyon_live: u8[24] = [0; 24],

    // Cached per-operator values
    op_bf: u16[24] = [0; 24],
    op_detune: i32[24] = [0; 24],
    op_multiple: u32[24] = [1; 24],
    op_total_level: u32[24] = [0; 24],
    op_eg_sustain: u32[24] = [0; 24],
    op_eg_ar: u8[24] = [0; 24],
    op_eg_dr: u8[24] = [0; 24],
    op_eg_sr: u8[24] = [0; 24],
    op_eg_rr: u8[24] = [0; 24],

    // SSG (3 tone channels + noise + envelope)
    ssg_sub: u32 = 0,
    ssg_tone_cnt: u16[3] = [0; 3],
    ssg_tone_out: u8[3] = [0; 3],
    ssg_noise_cnt: u8 = 0,
    ssg_noise_lfsr: u32 = 1,
    ssg_env_cnt: u16 = 0,
    ssg_env_step: u8 = 0,
    ssg_env_hold: bool = false,
    ssg_env_dir: i8 = 0,
    ssg_env_vol: u8 = 0,

    // Resampler (55,555.56 Hz -> 44,100 Hz linear interpolation)
    resample_pos: u64 = 0,
    prev_r: i32 = 0,
    prev_l: i32 = 0,
    curr_r: i32 = 0,
    curr_l: i32 = 0,
}

// ---- OPN register index helpers ----

// Map (ch 0..5, logical slot 0=O1, 1=O2, 2=O3, 3=O4) to register offset within bank.
// OPN register slot order: 0->+0 (O1), 1->+8 (O2), 2->+4 (O3), 3->+12 (O4).
inline fn op_reg_base(ch: i64, slot: i64) -> i64 {
    let bank: i64 = if ch >= 3 { 256 } else { 0 };
    let c: i64 = if ch >= 3 { ch - 3 } else { ch };
    let so: i64 = if slot == 0 { 0 } else if slot == 1 { 8 } else if slot == 2 { 4 } else { 12 };
    return bank + so + c;
}

inline fn ch_reg_base(ch: i64) -> i64 {
    return if ch >= 3 { 256 + (ch - 3) } else { ch };
}

// Compute 5-bit OPN keycode from 14-bit block_fnum (block[13:11] | fnum[10:0]).
inline fn opn_keycode(bf: u32) -> u32 {
    let blk = (bf >> 11) & 7;
    let f11 = (bf >> 10) & 1;
    let f10 = (bf >> 9) & 1;
    let f9 = (bf >> 8) & 1;
    let f8 = (bf >> 7) & 1;
    let lsb = (f11 & (f10 | f9 | f8)) | ((f11 ^ 1) & f10 & f9 & f8);
    return (blk << 2) | (f11 << 1) | lsb;
}

fn opn_phase_step(bf: u32, detune: i32, mult: u32, pms: u32, lfo_step: u32) -> u32 {
    let blk = (bf >> 11) & 7;
    var fnum = (bf & 0x7FF) << 1; // 12-bit fnum for PM
    if pms != 0 {
        let step_in_q = lfo_step & 7;
        let idx = if (lfo_step & 8) != 0 { 7 - step_in_q } else { step_in_q };
        let pm_base = OPN_PM_TABLE[(pms * 8 + idx) as i64] as u32;
        var delta: u32 = 0;
        if (fnum & 0x800) != 0 { delta += pm_base; }
        if (fnum & 0x400) != 0 { delta += pm_base >> 1; }
        if (fnum & 0x200) != 0 { delta += pm_base >> 2; }
        if (fnum & 0x100) != 0 { delta += pm_base >> 3; }
        if (fnum & 0x080) != 0 { delta += pm_base >> 4; }
        if (lfo_step & 16) != 0 {
            fnum = (fnum - delta) & 0xFFF;
        } else {
            fnum = (fnum + delta) & 0xFFF;
        }
    }
    var step = (fnum << blk) >> 2;
    step = ((step as i32) + detune) as! u32;
    step &= 0x1FFFF;
    return (step * mult) >> 1;
}

fn cache_op(o: Ymf288&, ch: i64, slot: i64) {
    let op = ch * 4 + slot;
    let rb = op_reg_base(ch, slot);

    var bf: u32 = o.ch_block_fnum[ch] as u32;
    // Ch2 (0-based) special mode (reg 0x27 bits 7..6 != 0)
    if ch == 2 && (o.regdata[0x27] & 0xC0) != 0 {
        if slot == 0 { bf = o.ch3_slot_bf[1] as u32; }      // O1 -> A9/AD
        else if slot == 1 { bf = o.ch3_slot_bf[2] as u32; } // O2 -> AA/AE
        else if slot == 2 { bf = o.ch3_slot_bf[0] as u32; } // O3 -> A8/AC
    }
    o.op_bf[op] = bf as! u16;

    let kc = opn_keycode(bf);
    let dt = ((o.regdata[rb + 0x30] >> 4) & 7) as u32;
    o.op_detune[op] = opm::detune_adjustment(dt, kc);
    var mult = (o.regdata[rb + 0x30] & 15) as u32 * 2;
    if mult == 0 { mult = 1; }
    o.op_multiple[op] = mult;

    o.op_total_level[op] = ((o.regdata[rb + 0x40] & 0x7F) as u32) << 3;
    var sl = ((o.regdata[rb + 0x80] >> 4) & 15) as u32;
    sl |= (sl + 1) & 0x10;
    o.op_eg_sustain[op] = sl << 5;

    let ks_shift = (((o.regdata[rb + 0x50] >> 6) & 3) as u32) ^ 3;
    let ksr = kc >> ks_shift;
    o.op_eg_ar[op] = opm::effective_rate(((o.regdata[rb + 0x50] & 31) as u32) * 2, ksr) as! u8;
    o.op_eg_dr[op] = opm::effective_rate(((o.regdata[rb + 0x60] & 31) as u32) * 2, ksr) as! u8;
    o.op_eg_sr[op] = opm::effective_rate(((o.regdata[rb + 0x70] & 31) as u32) * 2, ksr) as! u8;
    o.op_eg_rr[op] = opm::effective_rate(((o.regdata[rb + 0x80] & 15) as u32) * 4 + 2, ksr) as! u8;
}

fn start_attack(o: Ymf288&, op: i64, rb: i64, is_restart: bool) {
    if o.op_env_state[op] == EG_ATTACK { return; }
    o.op_env_state[op] = EG_ATTACK;
    if !is_restart {
        let ssg = o.regdata[rb + 0x90];
        o.op_ssg_inv[op] = if (ssg & 0x08) != 0 && (ssg & 0x04) != 0 { 1 } else { 0 };
        o.op_phase[op] = 0;
    }
    if o.op_eg_ar[op] >= 62 { o.op_env_att[op] = 0; }
}

fn prepare_op(o: Ymf288&, ch: i64, slot: i64) -> bool {
    let op = ch * 4 + slot;
    let rb = op_reg_base(ch, slot);
    cache_op(o, ch, slot);
    let ks: u8 = if o.op_keyon_live[op] != 0 { 1 } else { 0 };
    if ks != o.op_key_state[op] {
        o.op_key_state[op] = ks;
        if ks != 0 {
            start_attack(o, op, rb, false);
        } else if o.op_env_state[op] < EG_RELEASE {
            o.op_env_state[op] = EG_RELEASE;
            if o.op_ssg_inv[op] != 0 {
                o.op_env_att[op] = ((0x200 - (o.op_env_att[op] as u32)) & 0x3FF) as! u16;
                o.op_ssg_inv[op] = 0;
            }
        }
    }
    o.op_keyon_live[op] &= ~4;
    return o.op_env_state[op] != EG_RELEASE || o.op_env_att[op] < EG_QUIET;
}

fn clock_op(o: Ymf288&, ch: i64, slot: i64, pms: u32) {
    let op = ch * 4 + slot;
    let rb = op_reg_base(ch, slot);
    let ssg = o.regdata[rb + 0x90];
    let ssg_en = (ssg & 0x08) != 0;

    if ssg_en {
        if (o.op_env_att[op] & 0x200) != 0 {
            let mode = ssg & 7;
            if (mode & 1) != 0 {
                o.op_ssg_inv[op] = (((mode >> 2) ^ (mode >> 1)) & 1) as! u8;
                if o.op_env_state[op] != EG_ATTACK {
                    o.op_env_att[op] = if o.op_ssg_inv[op] != 0 { 0x200 } else { 0x3FF };
                }
            } else {
                o.op_ssg_inv[op] ^= ((mode >> 1) & 1) as! u8;
                if o.op_env_state[op] == EG_DECAY || o.op_env_state[op] == EG_SUSTAIN {
                    start_attack(o, op, rb, true);
                }
                if (mode & 2) == 0 { o.op_phase[op] = 0; }
            }
            if o.op_env_state[op] == EG_RELEASE { o.op_env_att[op] = 0x3FF; }
        }
    } else {
        o.op_ssg_inv[op] = 0;
    }

    if (o.env_counter & 3) == 0 {
        let ec = o.env_counter >> 2;
        var st = o.op_env_state[op];
        if st == EG_ATTACK && o.op_env_att[op] == 0 {
            st = EG_DECAY;
            o.op_env_state[op] = st;
        }
        if st == EG_DECAY && (o.op_env_att[op] as u32) >= o.op_eg_sustain[op] {
            st = EG_SUSTAIN;
            o.op_env_state[op] = st;
        }
        var rate: u32 = 0;
        if st == EG_ATTACK { rate = o.op_eg_ar[op] as u32; }
        else if st == EG_DECAY { rate = o.op_eg_dr[op] as u32; }
        else if st == EG_SUSTAIN { rate = o.op_eg_sr[op] as u32; }
        else { rate = o.op_eg_rr[op] as u32; }

        let rate_shift = rate >> 2;
        let shifted = ec << rate_shift;
        if (shifted & 0x7FF) == 0 {
            let bit_pos: u32 = if rate_shift <= 11 { 11 } else { rate_shift };
            let inc = opm::attenuation_increment(rate, (shifted >> bit_pos) & 7);
            if st == EG_ATTACK {
                if rate < 62 {
                    let not_att: u32 = ~(o.op_env_att[op] as u32);
                    o.op_env_att[op] = (o.op_env_att[op] as u32 + ((not_att * inc) >> 4)) as! u16;
                }
            } else {
                var att = o.op_env_att[op] as u32;
                if !ssg_en {
                    att += inc;
                } else if att < 0x200 {
                    att += 4 * inc;
                }
                if att >= 0x400 { att = 0x3FF; }
                o.op_env_att[op] = att as! u16;
            }
        }
    }

    let step = opn_phase_step(o.op_bf[op] as u32, o.op_detune[op], o.op_multiple[op], pms, (o.lfo_step >> 2) as u32);
    o.op_phase[op] = o.op_phase[op] + step;
}

fn op_volume(o: Ymf288&, ch: i64, slot: i64, phase: u32, am_offset: u32) -> i32 {
    let op = ch * 4 + slot;
    if o.op_env_att[op] > EG_QUIET { return 0; }
    let rb = op_reg_base(ch, slot);
    var att = o.op_env_att[op] as u32;
    if o.op_ssg_inv[op] != 0 {
        att = (0x200 - att) & 0x3FF;
    }
    if (o.regdata[rb + 0x60] & 0x80) != 0 {
        att += am_offset;
    }
    att += o.op_total_level[op];
    if att > 0x3FF { att = 0x3FF; }
    let sin_att = opm::abs_sin_attenuation(phase);
    let vol = opm::attenuation_to_volume(sin_att + (att << 2)) as i32;
    return if (phase & 0x200) != 0 { -vol } else { vol };
}

// ---- SSG (3-channel tone + noise + envelope) ----

fn ssg_reset_env(o: Ymf288&) {
    let shape = o.regdata[0x0D] & 15;
    o.ssg_env_cnt = 0;
    o.ssg_env_step = 0;
    o.ssg_env_hold = false;
    if (shape & 4) != 0 {
        o.ssg_env_vol = 0;
        o.ssg_env_dir = 1;
    } else {
        o.ssg_env_vol = 31;
        o.ssg_env_dir = -1;
    }
}

fn ssg_clock_tick(o: Ymf288&) {
    for c in 3 {
        let per = ((o.regdata[c * 2] as u32) | (((o.regdata[c * 2 + 1] & 15) as u32) << 8)) as u16;
        let lim: u16 = if per == 0 { 1 } else { per };
        o.ssg_tone_cnt[c] += 1;
        if o.ssg_tone_cnt[c] >= lim {
            o.ssg_tone_cnt[c] = 0;
            o.ssg_tone_out[c] ^= 1;
        }
    }

    let nper = o.regdata[0x06] & 31;
    let nlim: u8 = if nper == 0 { 1 } else { nper };
    o.ssg_noise_cnt += 1;
    if o.ssg_noise_cnt >= nlim {
        o.ssg_noise_cnt = 0;
        let bit = ((o.ssg_noise_lfsr ^ (o.ssg_noise_lfsr >> 3)) & 1) as u32;
        o.ssg_noise_lfsr = (o.ssg_noise_lfsr >> 1) | (bit << 16);
    }

    if !o.ssg_env_hold {
        let eper = ((o.regdata[0x0B] as u32) | ((o.regdata[0x0C] as u32) << 8)) as u16;
        let elim: u16 = if eper == 0 { 1 } else { eper };
        o.ssg_env_cnt += 1;
        if o.ssg_env_cnt >= elim {
            o.ssg_env_cnt = 0;
            if o.ssg_env_step < 31 {
                o.ssg_env_step += 1;
                o.ssg_env_vol = ((o.ssg_env_vol as i32) + (o.ssg_env_dir as i32)) as! u8;
            } else {
                let shape = o.regdata[0x0D] & 15;
                if (shape & 8) == 0 {
                    // Single cycle then hold 0
                    o.ssg_env_vol = 0;
                    o.ssg_env_hold = true;
                } else if (shape & 1) != 0 {
                    // Hold
                    o.ssg_env_hold = true;
                    let alt = (shape & 2) != 0;
                    let atk = (shape & 4) != 0;
                    o.ssg_env_vol = if alt != atk { 31 } else { 0 };
                } else if (shape & 2) != 0 {
                    // Alternate
                    o.ssg_env_dir = -o.ssg_env_dir;
                    o.ssg_env_step = 0;
                } else {
                    // Repeat
                    o.ssg_env_step = 0;
                    o.ssg_env_vol = if (shape & 4) != 0 { 0 } else { 31 };
                }
            }
        }
    }
}

fn ssg_sample(o: Ymf288&) -> i32 {
    // Clock SSG ~2.25 ticks per FM sample (125,000 / 55,555.56 = 9 / 4)
    o.ssg_sub += 9;
    while o.ssg_sub >= 4 {
        o.ssg_sub -= 4;
        ssg_clock_tick(o);
    }
    let mix = o.regdata[0x07];
    let nout = (o.ssg_noise_lfsr & 1) as u8;
    var sum: i32 = 0;
    for c in 3 {
        let tone_dis = ((mix >> (c as u8)) & 1) != 0;
        let noise_dis = ((mix >> ((c + 3) as u8)) & 1) != 0;
        let out_hi = (tone_dis || o.ssg_tone_out[c] != 0) && (noise_dis || nout != 0);
        let reg = o.regdata[0x08 + c];
        let vidx: i64 = if (reg & 0x10) != 0 { o.ssg_env_vol as i64 } else { ((reg & 15) as i64) * 2 + 1 };
        let amp = SSG_VOL_TABLE[vidx];
        if out_hi { sum += amp; } else { sum -= amp; }
    }
    return sum >> 1;
}

// ---- FM + SSG native sample step ----

fn step_sample(o: Ymf288&) -> i32, i32 {
    if o.modified || o.prepare_count >= 4096 {
        o.active_channels = 0;
        for ch in 6 {
            let p0 = prepare_op(o, ch, 0);
            let p1 = prepare_op(o, ch, 1);
            let p2 = prepare_op(o, ch, 2);
            let p3 = prepare_op(o, ch, 3);
            if p0 || p1 || p2 || p3 {
                o.active_channels |= (1 as u32) << (ch as u32);
            }
        }
        o.modified = false;
        o.prepare_count = 0;
    } else {
        o.prepare_count += 1;
    }

    // EG clock divider = 3
    o.env_counter += 1;
    if (o.env_counter & 3) == 3 {
        o.env_counter += 1;
    }

    // LFO clock
    if (o.regdata[0x22] & 0x08) != 0 {
        let lim = OPN_LFO_DIV[(o.regdata[0x22] & 7) as i64];
        o.lfo_div_cnt += 1;
        if o.lfo_div_cnt >= lim {
            o.lfo_div_cnt = 0;
            o.lfo_step = (o.lfo_step + 1) & 127;
        }
    } else {
        o.lfo_div_cnt = 0;
        o.lfo_step = 0;
    }

    let lfo_am_raw: u32 = if o.lfo_step < 64 { (o.lfo_step as u32) * 2 } else { ((127 - o.lfo_step) as u32) * 2 };

    for ch in 6 {
        let cb = ch_reg_base(ch);
        let pms = if (o.regdata[0x22] & 0x08) != 0 { (o.regdata[cb + 0xB4] & 7) as u32 } else { 0 };
        o.ch_fb0[ch] = o.ch_fb1[ch];
        o.ch_fb1[ch] = o.ch_fb_in[ch];
        clock_op(o, ch, 0, pms);
        clock_op(o, ch, 1, pms);
        clock_op(o, ch, 2, pms);
        clock_op(o, ch, 3, pms);
    }

    var out_r: i32 = 0;
    var out_l: i32 = 0;

    for ch in 6 {
        if (o.active_channels & ((1 as u32) << (ch as u32))) == 0 { continue; }
        let cb = ch_reg_base(ch);
        let pan_ams = o.regdata[cb + 0xB4];
        let fb_alg = o.regdata[cb + 0xB0];
        let ams = ((pan_ams >> 4) & 3) as i64;
        let am_offset: u32 = lfo_am_raw >> (OPN_AM_SHIFT[ams] as u32);

        let fb = ((fb_alg >> 3) & 7) as u32;
        var opmod: i32 = 0;
        if fb != 0 {
            opmod = ((o.ch_fb0[ch] as i32) + (o.ch_fb1[ch] as i32)) >> (10 - fb);
        }
        let op0 = ch * 4;
        let op1val = op_volume(o, ch, 0, (o.op_phase[op0] >> 10) + (opmod as! u32), am_offset);
        o.ch_fb_in[ch] = op1val as! i16;

        if (pan_ams & 0xC0) == 0 { continue; }

        let alg_ops = opm::ALGORITHM_OPS[(fb_alg & 7) as i64];
        var opout: i32[8] = [0; 8];
        opout[1] = op1val;

        opmod = opout[(alg_ops & 1) as i64] >> 1;
        opout[2] = op_volume(o, ch, 1, (o.op_phase[op0 + 1] >> 10) + (opmod as! u32), am_offset);
        opout[5] = opout[1] + opout[2];

        opmod = opout[((alg_ops >> 1) & 7) as i64] >> 1;
        opout[3] = op_volume(o, ch, 2, (o.op_phase[op0 + 2] >> 10) + (opmod as! u32), am_offset);
        opout[6] = opout[1] + opout[3];
        opout[7] = opout[2] + opout[3];

        opmod = opout[((alg_ops >> 4) & 7) as i64] >> 1;
        var res = op_volume(o, ch, 3, (o.op_phase[op0 + 3] >> 10) + (opmod as! u32), am_offset);
        if (alg_ops & (1 << 7)) != 0 { res = opm::clamp_i32(res + opout[1], -32768, 32767); }
        if (alg_ops & (1 << 8)) != 0 { res = opm::clamp_i32(res + opout[2], -32768, 32767); }
        if (alg_ops & (1 << 9)) != 0 { res = opm::clamp_i32(res + opout[3], -32768, 32767); }

        if (pan_ams & 0x40) != 0 { out_r += res; }
        if (pan_ams & 0x80) != 0 { out_l += res; }
    }

    let ssg = ssg_sample(o);
    out_r += ssg;
    out_l += ssg;
    return out_r, out_l;
}

// ---- Register writes & timers ----

fn reload_timer_a(o: Ymf288&) {
    let ta: i32 = ((o.regdata[0x24] as i32) << 2) | ((o.regdata[0x25] & 3) as i32);
    o.timer_a_cnt = (1024 - ta) * 180;
}

fn reload_timer_b(o: Ymf288&) {
    let tb: i32 = o.regdata[0x26] as i32;
    o.timer_b_cnt = (256 - tb) * 2880;
}

fn write_reg(o: Ymf288&, bank: i64, reg: u8, data: u8) {
    let r = reg as i64;
    let idx = bank * 256 + r;
    o.regdata[idx] = data;

    if bank == 0 && reg == 0x0D {
        ssg_reset_env(o);
        return;
    }

    if bank == 0 && reg == 0x27 {
        o.modified = true;
        if (data & 0x10) != 0 { o.status &= ~0x01; }
        if (data & 0x20) != 0 { o.status &= ~0x02; }
        let load_a = (data & 0x01) != 0;
        let load_b = (data & 0x02) != 0;
        if load_a && !o.timer_a_running {
            o.timer_a_running = true;
            reload_timer_a(o);
        } else if !load_a {
            o.timer_a_running = false;
        }
        if load_b && !o.timer_b_running {
            o.timer_b_running = true;
            reload_timer_b(o);
        } else if !load_b {
            o.timer_b_running = false;
        }
        return;
    }

    if bank == 0 && reg == 0x28 {
        o.modified = true;
        let raw_ch = (data & 7) as i64;
        var ch: i64 = -1;
        if raw_ch < 3 { ch = raw_ch; }
        else if raw_ch >= 4 && raw_ch <= 6 { ch = raw_ch - 1; }
        if ch >= 0 {
            let mask = (data >> 4) & 15;
            for s in 4 {
                let op = ch * 4 + s;
                if ((mask >> (s as u8)) & 1) != 0 {
                    o.op_keyon_live[op] |= 1;
                } else {
                    o.op_keyon_live[op] &= ~1;
                }
            }
        }
        return;
    }

    // Frequency latch registers (A4..A6 -> latch, A0..A2 -> commit)
    if r >= 0xA4 && r <= 0xA6 {
        let ch = bank * 3 + (r - 0xA4);
        o.fnum_hi_latch[ch] = data & 0x3F;
        return;
    }
    if r >= 0xA0 && r <= 0xA2 {
        let ch = bank * 3 + (r - 0xA0);
        o.ch_block_fnum[ch] = (((o.fnum_hi_latch[ch] as u16) << 8) | (data as u16));
        o.modified = true;
        return;
    }
    if bank == 0 && r >= 0xAC && r <= 0xAE {
        o.ch3_hi_latch[r - 0xAC] = data & 0x3F;
        return;
    }
    if bank == 0 && r >= 0xA8 && r <= 0xAA {
        let s = r - 0xA8;
        o.ch3_slot_bf[s] = (((o.ch3_hi_latch[s] as u16) << 8) | (data as u16));
        o.modified = true;
        return;
    }

    if r >= 0x20 {
        o.modified = true;
    }
}

// ---- Public y288 API ----

fn power_on(o: Ymf288&, int_enabled: bool, vol: i32) {
    o.int_enabled = int_enabled;
    // vol is 0..16 (Mercury Unit scale); map 16 -> 8192 (~-6 dB)
    o.volume = vol * 512;
    o.irq = false;
    o.addr0 = 0;
    o.addr1 = 0;
    for i in 512 { o.regdata[i] = 0; }
    // Default pan L+R on all 6 channels
    for ch in 6 {
        let cb = ch_reg_base(ch);
        o.regdata[cb + 0xB4] = 0xC0;
        o.fnum_hi_latch[ch] = 0;
        o.ch_block_fnum[ch] = 0;
        o.ch_fb0[ch] = 0;
        o.ch_fb1[ch] = 0;
        o.ch_fb_in[ch] = 0;
    }
    for s in 3 {
        o.ch3_hi_latch[s] = 0;
        o.ch3_slot_bf[s] = 0;
        o.ssg_tone_cnt[s] = 0;
        o.ssg_tone_out[s] = 0;
    }
    o.regdata[0x07] = 0x3F; // SSG all muted
    o.status = 0;
    o.timer_a_running = false;
    o.timer_b_running = false;
    o.timer_a_cnt = 0;
    o.timer_b_cnt = 0;
    o.lfo_div_cnt = 0;
    o.lfo_step = 0;
    o.env_counter = 0;
    o.active_channels = 0;
    o.modified = true;
    o.prepare_count = 0;
    for op in 24 {
        o.op_phase[op] = 0;
        o.op_env_att[op] = 0x3FF;
        o.op_env_state[op] = EG_RELEASE;
        o.op_ssg_inv[op] = 0;
        o.op_key_state[op] = 0;
        o.op_keyon_live[op] = 0;
        o.op_bf[op] = 0;
        o.op_detune[op] = 0;
        o.op_multiple[op] = 1;
        o.op_total_level[op] = 0;
        o.op_eg_sustain[op] = 0;
        o.op_eg_ar[op] = 0;
        o.op_eg_dr[op] = 0;
        o.op_eg_sr[op] = 0;
        o.op_eg_rr[op] = 0;
    }
    o.ssg_sub = 0;
    o.ssg_noise_cnt = 0;
    o.ssg_noise_lfsr = 1;
    o.ssg_env_cnt = 0;
    o.ssg_env_step = 0;
    o.ssg_env_hold = true;
    o.ssg_env_dir = 0;
    o.ssg_env_vol = 0;
    o.resample_pos = 0;
    o.prev_r = 0;
    o.prev_l = 0;
    o.curr_r = 0;
    o.curr_l = 0;
}

fn write_io(o: Ymf288&, port: u32, data: u8) {
    let p = port & 3;
    if p == 0 { o.addr0 = data; }
    else if p == 1 { write_reg(o, 0, o.addr0, data); }
    else if p == 2 { o.addr1 = data; }
    else { write_reg(o, 1, o.addr1, data); }
}

fn read_io(o: Ymf288&, port: u32) -> u8 {
    let p = port & 3;
    if p == 0 || p == 2 {
        return o.status & 0x03;
    }
    if p == 1 {
        if o.addr0 < 0x10 { return o.regdata[o.addr0 as i64]; }
        if o.addr0 == 0xFF { return if (o.regdata[0x20] & 1) != 0 { 0x02 } else { 0x01 }; }
        return 0;
    }
    return 0xFF;
}

fn count2(o: Ymf288&, clock: u32) {
    let clk = clock as i32;
    if o.timer_a_running {
        o.timer_a_cnt -= clk;
        if o.timer_a_cnt <= 0 {
            let ta: i32 = ((o.regdata[0x24] as i32) << 2) | ((o.regdata[0x25] & 3) as i32);
            let period = (1024 - ta) * 180;
            while o.timer_a_cnt <= 0 { o.timer_a_cnt += period; }
            if (o.regdata[0x27] & 0x04) != 0 {
                let prev = o.status;
                o.status |= 0x01;
                if o.int_enabled && (prev & 0x03) == 0 { o.irq = true; }
            }
            // CSM mode on ch 2
            if (o.regdata[0x27] & 0xC0) == 0x80 {
                for s in 4 { o.op_keyon_live[2 * 4 + s] |= 4; }
                o.modified = true;
            }
        }
    }
    if o.timer_b_running {
        o.timer_b_cnt -= clk;
        if o.timer_b_cnt <= 0 {
            let tb: i32 = o.regdata[0x26] as i32;
            let period = (256 - tb) * 2880;
            while o.timer_b_cnt <= 0 { o.timer_b_cnt += period; }
            if (o.regdata[0x27] & 0x08) != 0 {
                let prev = o.status;
                o.status |= 0x02;
                if o.int_enabled && (prev & 0x03) == 0 { o.irq = true; }
            }
        }
    }
}

fn mix(o: Ymf288&, buf: i16[:]) {
    let count = buf.len / 2;
    if count <= 0 || o.volume <= 0 { return; }

    let vol = o.volume;
    for i in count {
        o.resample_pos += Y288_RATE_NUM;
        while o.resample_pos >= Y288_RATE_DEN {
            o.resample_pos -= Y288_RATE_DEN;
            o.prev_r = o.curr_r;
            o.prev_l = o.curr_l;
            let nr, nl = step_sample(o);
            o.curr_r = nr;
            o.curr_l = nl;
        }
        let frac = o.resample_pos as i64;
        let denom = Y288_RATE_DEN as i64;
        let sr = (o.prev_r as i64 + ((o.curr_r - o.prev_r) as i64) * frac / denom) as i32;
        let sl = (o.prev_l as i64 + ((o.curr_l - o.prev_l) as i64) * frac / denom) as i32;
        let mr = (sr * vol) >> 14;
        let ml = (sl * vol) >> 14;
        if mr != 0 { buf[i * 2] = opm::clamp_i16((buf[i * 2] as i32) + mr); }
        if ml != 0 { buf[i * 2 + 1] = opm::clamp_i16((buf[i * 2 + 1] as i32) + ml); }
    }
}
