// OKI MSM6258V 4-bit ADPCM decoder and resampler for X68000.
//
// Goose implementation rewritten from the OKI MSM6258V datasheet
// and X68000 hardware specifications (GPL-2.0-or-later).

namespace adpcm;

let ::ADPCM_RING = 96000;

// 49-entry MSM6258V step size table: floor(16 * 1.1^i) for i in 0..49.
let STEP_SIZE: i32[49] = [
    16, 17, 19, 21, 23, 25, 28, 31, 34, 37, 41, 45, 50, 55, 60, 66,
    73, 80, 88, 97, 107, 118, 130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
    337, 371, 408, 449, 494, 544, 598, 658, 724, 796, 876, 963, 1060, 1166, 1282, 1411,
    1552,
];

// Rate units = sample_rate_hz * 12 (for 8 MHz master clock: /1024, /768, /512).
// Halved when OPM CT1 = 1 (4 MHz master clock).
let BASE_RATES: i32[3] = [93750, 125000, 187500];
let HOST_RATE_X12: i64 = 44100 * 12;

struct X68kADPCM {
    playing: bool = false,
    step: i32 = 0,
    level: i32 = 0,
    prev_level: i32 = 0,
    clock_idx: i32 = 2,
    clock_half: bool = false,
    clock_rate: i32 = 187500,
    pan_left: bool = true,
    pan_right: bool = true,
    held_r: i16 = 0,
    held_l: i16 = 0,
    right: i16[ADPCM_RING] = [0; ADPCM_RING],
    left: i16[ADPCM_RING] = [0; ADPCM_RING],
    wr: i32 = 0,
    rd: i32 = 0,
    count: i32 = 0,
    phase: i64 = 0,
    pre_acc: i64 = 0,
}

type ::X68kADPCM = adpcm::X68kADPCM;

fn delta(step: i32, nibble: i32) -> i32 {
    let s = if step < 0 { 0 } else if step > 48 { 48 } else { step };
    let mag = nibble & 7;
    let d = (STEP_SIZE[s] * (2 * mag + 1)) / 8;
    return if (nibble & 8) != 0 { -d } else { d };
}

fn next_step(step: i32, nibble: i32) -> i32 {
    let mag = nibble & 7;
    var ns = if mag <= 3 { step - 1 } else { step + 2 * (mag - 3) };
    if ns < 0 { ns = 0; }
    if ns > 48 { ns = 48; }
    return ns;
}

inline fn clamp_i16(v: i32) -> i16 {
    if v < -32768 { return -32768; }
    if v > 32767 { return 32767; }
    return v as! i16;
}

fn push_sample(a: X68kADPCM&, r: i16, l: i16) {
    if a.count >= (ADPCM_RING as! i32) {
        a.rd = ((a.rd + 1) % (ADPCM_RING as! i32));
        a.count -= 1;
    }
    a.right[a.wr] = r;
    a.left[a.wr] = l;
    a.wr = ((a.wr + 1) % (ADPCM_RING as! i32));
    a.count += 1;
}

fn decode_nibble(a: X68kADPCM&, nibble: i32) {
    let prev = a.level;
    var cur = a.level + delta(a.step, nibble);
    if cur > 2047 { cur = 2047; }
    if cur < -2048 { cur = -2048; }
    a.level = cur;
    a.step = next_step(a.step, nibble);

    let rate = if a.clock_rate > 0 { a.clock_rate as i64 } else { 187500 };
    while a.phase < HOST_RATE_X12 {
        // Monotone linear interpolation from prev (t=0) to cur (t=HOST_RATE_X12)
        let interp = prev + (((cur - prev) as i64) * a.phase / HOST_RATE_X12) as i32;
        let pcm = clamp_i16(interp * 13);
        let r: i16 = if a.pan_right { pcm } else { 0 };
        let l: i16 = if a.pan_left { pcm } else { 0 };
        push_sample(a, r, l);
        a.phase += rate;
    }
    a.phase -= HOST_RATE_X12;
    a.prev_level = cur;
}

fn update_clock_rate(a: X68kADPCM&) {
    let idx = if a.clock_idx < 0 { 0 } else if a.clock_idx > 2 { 2 } else { a.clock_idx };
    let base = BASE_RATES[idx];
    a.clock_rate = if a.clock_half { base / 2 } else { base };
}

fn write(a: X68kADPCM&, addr: u32, data: u8) {
    let reg = addr & 3;
    if reg == 1 {
        if (data & 0x02) != 0 {
            a.playing = true;
            a.step = 0;
            a.level = 0;
            a.prev_level = 0;
            a.phase = 0;
        }
        if (data & 0x01) != 0 {
            a.playing = false;
        }
    } else if reg == 3 {
        if a.playing {
            decode_nibble(a, (data & 0x0F) as i32);
            decode_nibble(a, ((data >> 4) & 0x0F) as i32);
        }
    }
}

fn read(a: X68kADPCM&, addr: u32) -> u8 {
    let _ = addr;
    return if a.playing { 0xC0 } else { 0x40 };
}

fn set_pan(a: X68kADPCM&, n: i32) {
    a.pan_right = (n & 1) == 0;
    a.pan_left = (n & 2) == 0;
    let div = (n >> 2) & 3;
    if div <= 2 {
        a.clock_idx = div;
        update_clock_rate(a);
    }
}

fn set_clock(a: X68kADPCM&, n: i32) {
    // OPM CT1 bit (bit 2 of n) halves the MSM6258V master clock (8 MHz -> 4 MHz)
    a.clock_half = (n & 4) != 0;
    update_clock_rate(a);
}

fn pre_update(a: X68kADPCM&, clock: i32) -> i32 {
    if clock <= 0 { return 0; }
    // Bytes per second = (clock_rate / 12) / 2 = clock_rate / 24.
    // At 10 MHz CPU clock: bytes = clock * clock_rate / (24 * 10_000_000).
    let denom: i64 = 240000000;
    a.pre_acc += (clock as i64) * (a.clock_rate as i64);
    var req: i32 = 0;
    while a.pre_acc >= denom {
        a.pre_acc -= denom;
        req += 1;
    }
    return req;
}

fn empty(a: X68kADPCM&) -> bool {
    return a.count <= 0;
}

inline fn decay_one(v: i16) -> i16 {
    if v > 0 { return (v - 1) as! i16; }
    if v < 0 { return (v + 1) as! i16; }
    return 0;
}

fn next_sample(a: X68kADPCM&) -> i16, i16 {
    if a.count > 0 {
        let r = a.right[a.rd];
        let l = a.left[a.rd];
        a.rd = (a.rd + 1) % (ADPCM_RING as! i32);
        a.count -= 1;
        a.held_r = r;
        a.held_l = l;
        return r, l;
    }
    a.held_r = decay_one(a.held_r);
    a.held_l = decay_one(a.held_l);
    return a.held_r, a.held_l;
}

fn note_backlog(a: X68kADPCM&) {
    // Cap queued backlog at ~0.2 s (8820 samples) to bound latency.
    let cap: i32 = 8820;
    if a.count > cap {
        let drop: i32 = a.count - cap;
        a.rd = (a.rd + drop) % 96000;
        a.count = cap;
    }
}
