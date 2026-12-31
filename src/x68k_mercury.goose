// Mercury Unit (PCM + MU4 control + YMF288 FM/SSG) at $ECC000-$ECDFFF.
//
// Goose implementation rewritten from the Mercury Unit / MU4
// hardware register specification and paired with the rewritten YMF288 (GPL-2.0-or-later).

import std;
import .x68k_ymf288;

namespace mcry;

let BUF_SIZE = 96000;
let MCR_VOL: i32 = 13;
let IRQ_LEVEL: i32 = 4;

struct Device {
    vec: u8 = 0,
    lr_toggle: u8 = 0,
    mu4_cmd: u8 = 0,
    stereo: bool = false,
    rate_hz: i32 = 44100,
    phase: i32 = 0,
    pending_hi: u8 = 0,
    pending_r: i16 = 0,
    wait_l: bool = false,
    ring_r: i16[BUF_SIZE] = [0; BUF_SIZE],
    ring_l: i16[BUF_SIZE] = [0; BUF_SIZE],
    wr: i32 = 0,
    rd: i32 = 0,
    count: i32 = 0,
    held_r: i16 = 0,
    held_l: i16 = 0,
    fm: y288::Ymf288 = y288::Ymf288 {},
}

var g_on: bool = false;
var g_mcry = Device {};

fn set_enabled(on: bool) { g_on = on; }
fn enabled() -> bool { return g_on; }

fn clear_buf() {
    g_mcry.wr = 0;
    g_mcry.rd = 0;
    g_mcry.count = 0;
    g_mcry.phase = 0;
    g_mcry.wait_l = false;
}

fn power_on() {
    g_mcry = Device {};
    y288::power_on(g_mcry.fm, true, MCR_VOL);
}

fn apply_mu4_cmd(val: u8) {
    g_mcry.mu4_cmd = val;
    // Bit 1 = stereo (0 = mono, 1 = stereo); bits 3..2 = rate selector
    g_mcry.stereo = (val & 0x02) != 0;
    let rsel = (val >> 2) & 3;
    if rsel == 0 { g_mcry.rate_hz = 44100; }
    else if rsel == 1 { g_mcry.rate_hz = 48000; }
    else if rsel == 2 { g_mcry.rate_hz = 32000; }
    else { g_mcry.rate_hz = 22050; }
}

fn push_stereo(r: i16, l: i16) {
    let cap: i32 = 96000;
    if g_mcry.count >= cap {
        g_mcry.rd = (g_mcry.rd + 1) % cap;
        g_mcry.count -= 1;
    }
    g_mcry.ring_r[g_mcry.wr] = r;
    g_mcry.ring_l[g_mcry.wr] = l;
    g_mcry.wr = (g_mcry.wr + 1) % cap;
    g_mcry.count += 1;
}

fn enqueue_frame(r: i16, l: i16) {
    let rate = if g_mcry.rate_hz > 0 { g_mcry.rate_hz } else { 44100 };
    g_mcry.phase += 44100;
    while g_mcry.phase >= rate {
        g_mcry.phase -= rate;
        push_stereo(r, l);
    }
}

fn write(addr: u32, val: u8) {
    if !g_on { return; }
    if addr >= 0xECC080 && addr <= 0xECC08F {
        if (addr & 1) == 0 {
            g_mcry.pending_hi = val;
        } else {
            let word: i16 = ((((g_mcry.pending_hi as u16) << 8) | (val as u16)) as! i16);
            if g_mcry.stereo {
                if !g_mcry.wait_l {
                    g_mcry.pending_r = word;
                    g_mcry.wait_l = true;
                } else {
                    g_mcry.wait_l = false;
                    enqueue_frame(g_mcry.pending_r, word);
                }
            } else {
                enqueue_frame(word, word);
            }
        }
        return;
    }
    if addr == 0xECC091 {
        apply_mu4_cmd(val);
        return;
    }
    if addr == 0xECC0B1 {
        g_mcry.vec = val;
        return;
    }
    if addr >= 0xECC0C0 && addr <= 0xECC0C7 && (addr & 1) != 0 {
        y288::write_io(g_mcry.fm, (addr >> 1) & 3, val);
    }
}

fn read(addr: u32) -> u8 {
    if !g_on { return 0xFF; }
    if addr == 0xECC090 {
        g_mcry.lr_toggle ^= 0x08;
        return g_mcry.lr_toggle;
    }
    if addr == 0xECC091 {
        return g_mcry.mu4_cmd;
    }
    if addr == 0xECC0A1 {
        return 0x0F;
    }
    if addr == 0xECC0B1 {
        return g_mcry.vec;
    }
    if addr >= 0xECC0C0 && addr <= 0xECC0C7 && (addr & 1) != 0 {
        return y288::read_io(g_mcry.fm, (addr >> 1) & 3);
    }
    return 0xFF;
}

fn timer(clock: u32) {
    if !g_on { return; }
    y288::count2(g_mcry.fm, clock);
}

fn irq_pending() -> bool {
    return g_on && g_mcry.fm.irq;
}

fn ack_irq() -> i32 {
    g_mcry.fm.irq = false;
    return g_mcry.vec as i32;
}

fn pcm_empty() -> bool {
    return g_mcry.count <= 0;
}

fn pending_count() -> i32 {
    return g_mcry.count;
}

fn mix_fm(buf: i16[:]) {
    if !g_on { return; }
    y288::mix(g_mcry.fm, buf);
}

inline fn clamp_i16(v: i32) -> i16 {
    if v < -32768 { return -32768; }
    if v > 32767 { return 32767; }
    return v as! i16;
}

fn pcm_add(buf: i16[:], i: i64) {
    if !g_on { return; }
    if g_mcry.count > 0 {
        g_mcry.held_r = g_mcry.ring_r[g_mcry.rd];
        g_mcry.held_l = g_mcry.ring_l[g_mcry.rd];
        g_mcry.rd = (g_mcry.rd + 1) % 96000;
        g_mcry.count -= 1;
    }
    let idx = i * 2;
    if idx + 1 < buf.len {
        let sr = ((g_mcry.held_r as i32) * 19483) >> 15;
        let sl = ((g_mcry.held_l as i32) * 19483) >> 15;
        buf[idx] = clamp_i16((buf[idx] as i32) + sr);
        buf[idx + 1] = clamp_i16((buf[idx + 1] as i32) + sl);
    }
}

struct Saved {
    on: bool = false,
    dev: Device = Device {},
}

fn save_into(out: u8[>..]&) {
    var arr: Saved[>..] = [];
    arr.push(Saved { on: g_on, dev: g_mcry });
    to_bytes(arr, out);
}

fn load_from(data: const u8[:], apply: bool) -> bool {
    let arr, ok = from_bytes<Saved[>..]>(data);
    if !ok || arr.len != 1 { return false; }
    if arr[0].on != g_on { return false; }
    if apply {
        g_on = arr[0].on;
        g_mcry = arr[0].dev;
    }
    return true;
}
