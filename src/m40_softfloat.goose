// 拡張倍精度 (80 ビット) の浮動小数点の計算。68040 の FPU (m40_fpu.goose) が使う。
//
// This file is a derivative work of the SoftFloat IEC/IEEE Floating-point Arithmetic Package,
// Release 2b (the copy in MAME's Musashi that arcl_windows_x68k uses), translated to Goose.
// Only the functions the 68040 FPU calls are kept. The SoftFloat notice follows:
//
// Written by John R. Hauser.  This work was made possible in part by the
// International Computer Science Institute, located at Suite 600, 1947 Center
// Street, Berkeley, California 94704.  Funding was partially provided by the
// National Science Foundation under grant MIP-9311980.  The original version
// of this code was written as part of a project to build a fixed-point vector
// processor in collaboration with the University of California at Berkeley,
// overseen by Profs. Nelson Morgan and John Wawrzynek.  More information
// is available through the Web page `http://www.cs.berkeley.edu/~jhauser/
// arithmetic/SoftFloat.html'.
//
// THIS SOFTWARE IS DISTRIBUTED AS IS, FOR FREE.  Although reasonable effort has
// been made to avoid it, THIS SOFTWARE MAY CONTAIN FAULTS THAT WILL AT TIMES
// RESULT IN INCORRECT BEHAVIOR.  USE OF THIS SOFTWARE IS RESTRICTED TO PERSONS
// AND ORGANIZATIONS WHO CAN AND WILL TAKE FULL RESPONSIBILITY FOR ALL LOSSES,
// COSTS, OR OTHER PROBLEMS THEY INCUR DUE TO THE SOFTWARE, AND WHO FURTHERMORE
// EFFECTIVELY INDEMNIFY JOHN HAUSER AND THE INTERNATIONAL COMPUTER SCIENCE
// INSTITUTE (possibly via similar legal warning) AGAINST ALL LOSSES, COSTS, OR
// OTHER PROBLEMS INCURRED BY THEIR CUSTOMERS AND CLIENTS DUE TO THE SOFTWARE.
//
// Derivative works are acceptable, even for commercial purposes, so long as
// (1) the source code for the derivative work includes prominent notice that
// the work is derivative, and (2) the source code includes prominent notice with
// these four paragraphs for those parts of this code that are retained.
//
// 丸めの精度は 80 ビットだけ (Musashi は変えない)。丸めの向きは g_round (SoftFloat の
// float_rounding_mode と同じ値: 0 最近接偶数、1 0 へ、2 -∞ へ、3 +∞ へ)。例外のフラグは Musashi の FPU が
// 見ないので持たない。

import std;
namespace sf;

struct Fx80 {
    hi: u32 = 0,   // 符号 (bit 15) と指数 (bit 0-14)。上の 16 ビットは 0
    lo: u64 = 0,   // 仮数 (明示的な整数ビットを含む 64 ビット)
}
type ::Fx80 = sf::Fx80;

var g_round: i32 = 0;

let ROUND_NEAREST_EVEN = 0;
let ROUND_TO_ZERO = 1;
let ROUND_DOWN = 2;
let ROUND_UP = 3;

fn fx(hi: u32, lo: u64) -> Fx80 { return Fx80 { hi: hi & 0xFFFF, lo: lo }; }
fn default_nan() -> Fx80 { return fx(0xFFFF, 0xFFFFFFFFFFFFFFFF); }

// ---- softfloat-macros ----

fn shift32_right_jamming(a: u32, count: i32) -> u32 {
    if count == 0 { return a; }
    if count < 32 { return (a >> count) | (if (a << ((-count) & 31)) != 0 { 1 } else { 0 }); }
    return if a != 0 { 1 } else { 0 };
}

fn shift64_right_jamming(a: u64, count: i32) -> u64 {
    if count == 0 { return a; }
    if count < 64 { return (a >> count) | (if (a << ((-count) & 63)) != 0 { 1 } else { 0 }); }
    return if a != 0 { 1 } else { 0 };
}

fn shift64_extra_right_jamming(a0: u64, a1: u64, count: i32) -> u64, u64 {
    if count == 0 { return a0, a1; }
    if count < 64 {
        let neg = (-count) & 63;
        return a0 >> count, (a0 << neg) | (if a1 != 0 { 1 } else { 0 });
    }
    if count == 64 { return 0, a0 | (if a1 != 0 { 1 } else { 0 }); }
    return 0, if (a0 | a1) != 0 { 1 } else { 0 };
}

fn shift128_right(a0: u64, a1: u64, count: i32) -> u64, u64 {
    if count == 0 { return a0, a1; }
    if count < 64 {
        let neg = (-count) & 63;
        return a0 >> count, (a0 << neg) | (a1 >> count);
    }
    return 0, 0;
}

fn shift128_right_jamming(a0: u64, a1: u64, count: i32) -> u64, u64 {
    if count == 0 { return a0, a1; }
    let neg = (-count) & 63;
    if count < 64 {
        return a0 >> count, (a0 << neg) | (a1 >> count) | (if (a1 << neg) != 0 { 1 } else { 0 });
    }
    if count == 64 { return 0, a0 | (if a1 != 0 { 1 } else { 0 }); }
    if count < 128 { return 0, (a0 >> (count & 63)) | (if ((a0 << neg) | a1) != 0 { 1 } else { 0 }); }
    return 0, if (a0 | a1) != 0 { 1 } else { 0 };
}

fn short_shift128_left(a0: u64, a1: u64, count: i32) -> u64, u64 {
    if count == 0 { return a0, a1; }
    return (a0 << count) | (a1 >> ((-count) & 63)), a1 << count;
}

fn add128(a0: u64, a1: u64, b0: u64, b1: u64) -> u64, u64 {
    let z1 = a1 + b1;
    return a0 + b0 + (if z1 < a1 { 1 } else { 0 }), z1;
}

fn sub128(a0: u64, a1: u64, b0: u64, b1: u64) -> u64, u64 {
    return a0 - b0 - (if a1 < b1 { 1 } else { 0 }), a1 - b1;
}

fn add192(a0: u64, a1: u64, a2: u64, b0: u64, b1: u64, b2: u64) -> u64, u64, u64 {
    let z2 = a2 + b2;
    let carry1: u64 = if z2 < a2 { 1 } else { 0 };
    var z1 = a1 + b1;
    let carry0: u64 = if z1 < a1 { 1 } else { 0 };
    var z0 = a0 + b0;
    z1 += carry1;
    z0 += if z1 < carry1 { 1 } else { 0 };
    z0 += carry0;
    return z0, z1, z2;
}

fn sub192(a0: u64, a1: u64, a2: u64, b0: u64, b1: u64, b2: u64) -> u64, u64, u64 {
    let z2 = a2 - b2;
    let borrow1: u64 = if a2 < b2 { 1 } else { 0 };
    var z1 = a1 - b1;
    let borrow0: u64 = if a1 < b1 { 1 } else { 0 };
    var z0 = a0 - b0;
    z0 -= if z1 < borrow1 { 1 } else { 0 };
    z1 -= borrow1;
    z0 -= borrow0;
    return z0, z1, z2;
}

fn mul64_to128(a: u64, b: u64) -> u64, u64 {
    let a_lo = a & 0xFFFFFFFF;
    let a_hi = a >> 32;
    let b_lo = b & 0xFFFFFFFF;
    let b_hi = b >> 32;
    var z1 = a_lo * b_lo;
    var mid_a = a_lo * b_hi;
    let mid_b = a_hi * b_lo;
    var z0 = a_hi * b_hi;
    mid_a += mid_b;
    z0 += ((if mid_a < mid_b { 1 } else { 0 }) << 32) + (mid_a >> 32);
    mid_a <<= 32;
    z1 += mid_a;
    z0 += if z1 < mid_a { 1 } else { 0 };
    return z0, z1;
}

fn estimate_div128_to64(a0: u64, a1: u64, b: u64) -> u64 {
    if b <= a0 { return 0xFFFFFFFFFFFFFFFF; }
    let b0 = b >> 32;
    var z: u64 = if (b0 << 32) <= a0 { 0xFFFFFFFF00000000 } else { (a0 / b0) << 32 };
    let t0, t1 = mul64_to128(b, z);
    var rem0, rem1 = sub128(a0, a1, t0, t1);
    while (rem0 as! i64) < 0 {
        z -= 0x100000000;
        let b1 = b << 32;
        rem0, rem1 = add128(rem0, rem1, b0, b1);
    }
    rem0 = (rem0 << 32) | (rem1 >> 32);
    z |= if (b0 << 32) <= rem0 { 0xFFFFFFFF } else { rem0 / b0 };
    return z;
}

let SQRT_ODD: u32[16] = [0x0004, 0x0022, 0x005D, 0x00B1, 0x011D, 0x019F, 0x0236, 0x02E0,
                         0x039C, 0x0468, 0x0545, 0x0631, 0x072B, 0x0832, 0x0946, 0x0A67];
let SQRT_EVEN: u32[16] = [0x0A2D, 0x08AF, 0x075A, 0x0629, 0x051A, 0x0429, 0x0356, 0x029E,
                          0x0200, 0x0179, 0x0109, 0x00AF, 0x0068, 0x0034, 0x0012, 0x0002];

fn estimate_sqrt32(a_exp: i32, a_in: u32) -> u32 {
    var a = a_in;
    let index: i64 = (a >> 27) & 15;
    var z: u32 = 0;
    if (a_exp & 1) != 0 {
        z = 0x4000 + (a >> 17) - SQRT_ODD[index];
        z = ((a / z) << 14) + (z << 15);
        a >>= 1;
    } else {
        z = 0x8000 + (a >> 17) - SQRT_EVEN[index];
        z = a / z + z;
        z = if 0x20000 <= z { 0xFFFF8000 } else { z << 15 };
        if z <= a { return ((a as! i32) >> 1) as! u32; }
    }
    return ((((a as u64) << 31) / z) as! u32) + (z >> 1);
}

fn clz32(a: u32) -> i32 {
    if a == 0 { return 32; }
    return (clz(a) - 32) as! i32;
}

fn clz64(a: u64) -> i32 {
    if a == 0 { return 64; }
    return clz(a) as! i32;
}

fn le128(a0: u64, a1: u64, b0: u64, b1: u64) -> bool { return a0 < b0 || (a0 == b0 && a1 <= b1); }
fn lt128(a0: u64, a1: u64, b0: u64, b1: u64) -> bool { return a0 < b0 || (a0 == b0 && a1 < b1); }
fn eq128(a0: u64, a1: u64, b0: u64, b1: u64) -> bool { return a0 == b0 && a1 == b1; }

// ---- NaN (softfloat-specialize) ----

fn f32_is_signaling_nan(a: u32) -> bool { return ((a >> 22) & 0x1FF) == 0x1FE && (a & 0x003FFFFF) != 0; }
fn f64_is_signaling_nan(a: u64) -> bool { return ((a >> 51) & 0xFFF) == 0xFFE && (a & 0x0007FFFFFFFFFFFF) != 0; }

fn is_nan(a: Fx80) -> bool { return (a.hi & 0x7FFF) == 0x7FFF && (a.lo << 1) != 0; }

fn is_signaling_nan(a: Fx80) -> bool {
    let low = a.lo & ~0x4000000000000000;
    return (a.hi & 0x7FFF) == 0x7FFF && (low << 1) != 0 && a.lo == low;
}

// 共通の NaN (符号と上位の仮数) を介した変換。
fn nan_from_f32(a: u32) -> Fx80 {
    let high = (a as u64) << 41;
    return fx(((a >> 31) << 15) | 0x7FFF, 0xC000000000000000 | (high >> 1));
}

fn nan_from_f64(a: u64) -> Fx80 {
    let high = a << 12;
    return fx((((a >> 63) as! u32) << 15) | 0x7FFF, 0xC000000000000000 | (high >> 1));
}

fn nan_to_f32(a: Fx80) -> u32 {
    let high = a.lo << 1;
    return (((a.hi >> 15) & 1) << 31) | 0x7FC00000 | ((high >> 41) as! u32);
}

fn nan_to_f64(a: Fx80) -> u64 {
    let high = a.lo << 1;
    return (((a.hi >> 15) & 1) as u64 << 63) | 0x7FF8000000000000 | (high >> 12);
}

fn propagate_nan(a_in: Fx80, b_in: Fx80) -> Fx80 {
    let a_nan = is_nan(a_in);
    let a_snan = is_signaling_nan(a_in);
    let b_nan = is_nan(b_in);
    var a = a_in;
    var b = b_in;
    a.lo |= 0xC000000000000000;
    b.lo |= 0xC000000000000000;
    if a_nan { return if a_snan && b_nan { b } else { a }; }
    return b;
}

// ---- 組み立てと丸め ----

fn pack(sign: bool, exp: i32, sig: u64) -> Fx80 {
    let s: u32 = if sign { 0x8000 } else { 0 };
    return fx(s + (exp as! u32), sig);
}

inline fn sign_of(a: Fx80) -> bool { return (a.hi & 0x8000) != 0; }
inline fn exp_of(a: Fx80) -> i32 { return (a.hi & 0x7FFF) as! i32; }

fn normalize_subnormal(sig: u64) -> i32, u64 {
    let sc = clz64(sig);
    return 1 - sc, sig << sc;
}

// roundAndPackFloatx80 (丸めの精度は 80 ビット)。
fn round_and_pack(sign: bool, exp_in: i32, sig0_in: u64, sig1_in: u64) -> Fx80 {
    let mode = g_round;
    let nearest = mode == ROUND_NEAREST_EVEN;
    var exp = exp_in;
    var sig0 = sig0_in;
    var sig1 = sig1_in;
    var increment = (sig1 as! i64) < 0;
    if !nearest {
        if mode == ROUND_TO_ZERO { increment = false; }
        else if sign { increment = mode == ROUND_DOWN && sig1 != 0; }
        else { increment = mode == ROUND_UP && sig1 != 0; }
    }
    if 0x7FFD <= ((exp - 1) as! u32) {
        if 0x7FFE < exp || (exp == 0x7FFE && sig0 == 0xFFFFFFFFFFFFFFFF && increment) {
            if mode == ROUND_TO_ZERO || (sign && mode == ROUND_UP) || (!sign && mode == ROUND_DOWN) {
                return pack(sign, 0x7FFE, 0xFFFFFFFFFFFFFFFF);
            }
            return pack(sign, 0x7FFF, 0x8000000000000000);
        }
        if exp <= 0 {
            sig0, sig1 = shift64_extra_right_jamming(sig0, sig1, 1 - exp);
            exp = 0;
            if nearest { increment = (sig1 as! i64) < 0; }
            else if sign { increment = mode == ROUND_DOWN && sig1 != 0; }
            else { increment = mode == ROUND_UP && sig1 != 0; }
            if increment {
                sig0 += 1;
                if (sig1 << 1) == 0 && nearest { sig0 &= ~1; }
                if (sig0 as! i64) < 0 { exp = 1; }
            }
            return pack(sign, exp, sig0);
        }
    }
    if increment {
        sig0 += 1;
        if sig0 == 0 {
            exp += 1;
            sig0 = 0x8000000000000000;
        } else if (sig1 << 1) == 0 && nearest {
            sig0 &= ~1;
        }
    } else if sig0 == 0 {
        exp = 0;
    }
    return pack(sign, exp, sig0);
}

fn normalize_round_and_pack(sign: bool, exp_in: i32, sig0_in: u64, sig1_in: u64) -> Fx80 {
    var exp = exp_in;
    var sig0 = sig0_in;
    var sig1 = sig1_in;
    if sig0 == 0 {
        sig0 = sig1;
        sig1 = 0;
        exp -= 64;
    }
    let sc = clz64(sig0);
    sig0, sig1 = short_shift128_left(sig0, sig1, sc);
    exp -= sc;
    return round_and_pack(sign, exp, sig0, sig1);
}

// ---- 整数、単精度、倍精度との変換 ----

fn from_i32(a: i32) -> Fx80 {
    if a == 0 { return pack(false, 0, 0); }
    let sign = a < 0;
    let abs_a: u32 = if sign { 0 - (a as! u32) } else { a as! u32 };
    let sc = clz32(abs_a) + 32;
    return pack(sign, 0x403E - sc, (abs_a as u64) << sc);
}

fn round_and_pack_i32(sign: bool, abs_in: u64) -> i32 {
    let mode = g_round;
    let nearest = mode == ROUND_NEAREST_EVEN;
    var inc: u64 = 0x40;
    if !nearest {
        if mode == ROUND_TO_ZERO { inc = 0; }
        else {
            inc = 0x7F;
            if sign { if mode == ROUND_UP { inc = 0; } }
            else { if mode == ROUND_DOWN { inc = 0; } }
        }
    }
    let round_bits = abs_in & 0x7F;
    var abs_z = (abs_in + inc) >> 7;
    if (round_bits ^ 0x40) == 0 && nearest { abs_z &= ~1; }
    var z = abs_z as! u32;
    if sign { z = 0 - z; }
    let zi = z as! i32;
    if (abs_z >> 32) != 0 || (zi != 0 && ((zi < 0) != sign)) {
        return if sign { -2147483647 - 1 } else { 2147483647 };
    }
    return zi;
}

fn to_i32(a: Fx80) -> i32 {
    var sig = a.lo;
    let exp = exp_of(a);
    var sign = sign_of(a);
    if exp == 0x7FFF && (sig << 1) != 0 { sign = false; }
    var sc = 0x4037 - exp;
    if sc <= 0 { sc = 1; }
    sig = shift64_right_jamming(sig, sc);
    return round_and_pack_i32(sign, sig);
}

fn to_i32_round_to_zero(a: Fx80) -> i32 {
    var sig = a.lo;
    let exp = exp_of(a);
    var sign = sign_of(a);
    if 0x401E < exp {
        if exp == 0x7FFF && (sig << 1) != 0 { sign = false; }
        return if sign { -2147483647 - 1 } else { 2147483647 };
    } else if exp < 0x3FFF {
        return 0;
    }
    let sc = 0x403E - exp;
    sig >>= sc;
    var z = sig as! u32;
    if sign { z = 0 - z; }
    let zi = z as! i32;
    if (zi < 0) != sign { return if sign { -2147483647 - 1 } else { 2147483647 }; }
    return zi;
}

fn from_f32(a: u32) -> Fx80 {
    var sig = a & 0x007FFFFF;
    var exp: i32 = ((a >> 23) & 0xFF) as! i32;
    let sign = (a >> 31) != 0;
    if exp == 0xFF {
        if sig != 0 { return nan_from_f32(a); }
        return pack(sign, 0x7FFF, 0x8000000000000000);
    }
    if exp == 0 {
        if sig == 0 { return pack(sign, 0, 0); }
        let sc = clz32(sig) - 8;
        sig <<= sc;
        exp = 1 - sc;
    }
    sig |= 0x00800000;
    return pack(sign, exp + 0x3F80, (sig as u64) << 40);
}

fn from_f64(a: u64) -> Fx80 {
    var sig = a & 0x000FFFFFFFFFFFFF;
    var exp: i32 = ((a >> 52) & 0x7FF) as! i32;
    let sign = (a >> 63) != 0;
    if exp == 0x7FF {
        if sig != 0 { return nan_from_f64(a); }
        return pack(sign, 0x7FFF, 0x8000000000000000);
    }
    if exp == 0 {
        if sig == 0 { return pack(sign, 0, 0); }
        let sc = clz64(sig) - 11;
        sig <<= sc;
        exp = 1 - sc;
    }
    return pack(sign, exp + 0x3C00, (sig | 0x0010000000000000) << 11);
}

fn pack_f32(sign: bool, exp: i32, sig: u32) -> u32 {
    return ((if sign { 1 } else { 0 }) << 31) + ((exp as! u32) << 23) + sig;
}

// roundAndPackFloat32 (指数は int16、仮数は bits32 で受け取る)。
fn round_and_pack_f32(sign: bool, exp_in: i32, sig_in: u32) -> u32 {
    let mode = g_round;
    let nearest = mode == ROUND_NEAREST_EVEN;
    var inc: u32 = 0x40;
    if !nearest {
        if mode == ROUND_TO_ZERO { inc = 0; }
        else {
            inc = 0x7F;
            if sign { if mode == ROUND_UP { inc = 0; } }
            else { if mode == ROUND_DOWN { inc = 0; } }
        }
    }
    var exp = exp_in;
    var sig = sig_in;
    var round_bits = sig & 0x7F;
    if 0xFD <= ((exp as! u32) & 0xFFFF) {
        if 0xFD < exp || (exp == 0xFD && ((sig + inc) as! i32) < 0) {
            return pack_f32(sign, 0xFF, 0) - (if inc == 0 { 1 } else { 0 });
        }
        if exp < 0 {
            sig = shift32_right_jamming(sig, -exp);
            exp = 0;
            round_bits = sig & 0x7F;
        }
    }
    sig = (sig + inc) >> 7;
    if (round_bits ^ 0x40) == 0 && nearest { sig &= ~1; }
    if sig == 0 { exp = 0; }
    return pack_f32(sign, exp, sig);
}

fn pack_f64(sign: bool, exp: i32, sig: u64) -> u64 {
    return ((if sign { 1 } else { 0 }) << 63) + ((exp as! u64) << 52) + sig;
}

fn round_and_pack_f64(sign: bool, exp_in: i32, sig_in: u64) -> u64 {
    let mode = g_round;
    let nearest = mode == ROUND_NEAREST_EVEN;
    var inc: u64 = 0x200;
    if !nearest {
        if mode == ROUND_TO_ZERO { inc = 0; }
        else {
            inc = 0x3FF;
            if sign { if mode == ROUND_UP { inc = 0; } }
            else { if mode == ROUND_DOWN { inc = 0; } }
        }
    }
    var exp = exp_in;
    var sig = sig_in;
    var round_bits = sig & 0x3FF;
    if 0x7FD <= ((exp as! u32) & 0xFFFF) {
        if 0x7FD < exp || (exp == 0x7FD && ((sig + inc) as! i64) < 0) {
            return pack_f64(sign, 0x7FF, 0) - (if inc == 0 { 1 } else { 0 });
        }
        if exp < 0 {
            sig = shift64_right_jamming(sig, -exp);
            exp = 0;
            round_bits = sig & 0x3FF;
        }
    }
    sig = (sig + inc) >> 10;
    if (round_bits ^ 0x200) == 0 && nearest { sig &= ~1; }
    if sig == 0 { exp = 0; }
    return pack_f64(sign, exp, sig);
}

fn to_f32(a: Fx80) -> u32 {
    var sig = a.lo;
    var exp = exp_of(a);
    let sign = sign_of(a);
    if exp == 0x7FFF {
        if (sig << 1) != 0 { return nan_to_f32(a); }
        return pack_f32(sign, 0xFF, 0);
    }
    sig = shift64_right_jamming(sig, 33);
    if exp != 0 || sig != 0 { exp -= 0x3F81; }
    return round_and_pack_f32(sign, exp, sig as! u32);
}

fn to_f64(a: Fx80) -> u64 {
    let sig = a.lo;
    var exp = exp_of(a);
    let sign = sign_of(a);
    if exp == 0x7FFF {
        if (sig << 1) != 0 { return nan_to_f64(a); }
        return pack_f64(sign, 0x7FF, 0);
    }
    let zsig = shift64_right_jamming(sig, 1);
    if exp != 0 || sig != 0 { exp -= 0x3C01; }
    return round_and_pack_f64(sign, exp, zsig);
}

// ---- 四則、剰余、平方根 ----

fn add_sigs(a: Fx80, b: Fx80, sign: bool) -> Fx80 {
    var a_sig = a.lo;
    let a_exp = exp_of(a);
    var b_sig = b.lo;
    let b_exp = exp_of(b);
    var diff = a_exp - b_exp;
    var z_exp: i32 = 0;
    var z0: u64 = 0;
    var z1: u64 = 0;
    if 0 < diff {
        if a_exp == 0x7FFF {
            if (a_sig << 1) != 0 { return propagate_nan(a, b); }
            return a;
        }
        if b_exp == 0 { diff -= 1; }
        b_sig, z1 = shift64_extra_right_jamming(b_sig, 0, diff);
        z_exp = a_exp;
    } else if diff < 0 {
        if b_exp == 0x7FFF {
            if (b_sig << 1) != 0 { return propagate_nan(a, b); }
            return pack(sign, 0x7FFF, 0x8000000000000000);
        }
        if a_exp == 0 { diff += 1; }
        a_sig, z1 = shift64_extra_right_jamming(a_sig, 0, -diff);
        z_exp = b_exp;
    } else {
        if a_exp == 0x7FFF {
            if ((a_sig | b_sig) << 1) != 0 { return propagate_nan(a, b); }
            return a;
        }
        z1 = 0;
        z0 = a_sig + b_sig;
        if a_exp == 0 {
            z_exp, z0 = normalize_subnormal(z0);
            return round_and_pack(sign, z_exp, z0, z1);
        }
        z_exp = a_exp;
        z0, z1 = shift64_extra_right_jamming(z0, z1, 1);
        z0 |= 0x8000000000000000;
        z_exp += 1;
        return round_and_pack(sign, z_exp, z0, z1);
    }
    z0 = a_sig + b_sig;
    if (z0 as! i64) >= 0 {
        z0, z1 = shift64_extra_right_jamming(z0, z1, 1);
        z0 |= 0x8000000000000000;
        z_exp += 1;
    }
    return round_and_pack(sign, z_exp, z0, z1);
}

fn sub_sigs(a: Fx80, b: Fx80, sign_in: bool) -> Fx80 {
    var a_sig = a.lo;
    var a_exp = exp_of(a);
    var b_sig = b.lo;
    var b_exp = exp_of(b);
    var diff = a_exp - b_exp;
    var sign = sign_in;
    var z0: u64 = 0;
    var z1: u64 = 0;
    var z_exp: i32 = 0;
    if diff == 0 {
        if a_exp == 0x7FFF {
            if ((a_sig | b_sig) << 1) != 0 { return propagate_nan(a, b); }
            return default_nan();
        }
        if a_exp == 0 { a_exp = 1; b_exp = 1; }
        z1 = 0;
        if b_sig < a_sig {
            z0, z1 = sub128(a_sig, 0, b_sig, z1);
            return normalize_round_and_pack(sign, a_exp, z0, z1);
        }
        if a_sig < b_sig {
            z0, z1 = sub128(b_sig, 0, a_sig, z1);
            return normalize_round_and_pack(!sign, b_exp, z0, z1);
        }
        return pack(g_round == ROUND_DOWN, 0, 0);
    }
    if diff < 0 {
        if b_exp == 0x7FFF {
            if (b_sig << 1) != 0 { return propagate_nan(a, b); }
            return pack(!sign, 0x7FFF, 0x8000000000000000);
        }
        if a_exp == 0 { diff += 1; }
        a_sig, z1 = shift128_right_jamming(a_sig, 0, -diff);
        z0, z1 = sub128(b_sig, 0, a_sig, z1);
        z_exp = b_exp;
        sign = !sign;
        return normalize_round_and_pack(sign, z_exp, z0, z1);
    }
    if a_exp == 0x7FFF {
        if (a_sig << 1) != 0 { return propagate_nan(a, b); }
        return a;
    }
    if b_exp == 0 { diff -= 1; }
    b_sig, z1 = shift128_right_jamming(b_sig, 0, diff);
    z0, z1 = sub128(a_sig, 0, b_sig, z1);
    return normalize_round_and_pack(sign, a_exp, z0, z1);
}

fn add(a: Fx80, b: Fx80) -> Fx80 {
    let a_sign = sign_of(a);
    if a_sign == sign_of(b) { return add_sigs(a, b, a_sign); }
    return sub_sigs(a, b, a_sign);
}

fn sub(a: Fx80, b: Fx80) -> Fx80 {
    let a_sign = sign_of(a);
    if a_sign == sign_of(b) { return sub_sigs(a, b, a_sign); }
    return add_sigs(a, b, a_sign);
}

fn mul(a: Fx80, b: Fx80) -> Fx80 {
    var a_sig = a.lo;
    var a_exp = exp_of(a);
    var b_sig = b.lo;
    var b_exp = exp_of(b);
    let sign = sign_of(a) != sign_of(b);
    if a_exp == 0x7FFF {
        if (a_sig << 1) != 0 || (b_exp == 0x7FFF && (b_sig << 1) != 0) { return propagate_nan(a, b); }
        if b_exp == 0 && b_sig == 0 { return default_nan(); }
        return pack(sign, 0x7FFF, 0x8000000000000000);
    }
    if b_exp == 0x7FFF {
        if (b_sig << 1) != 0 { return propagate_nan(a, b); }
        if a_exp == 0 && a_sig == 0 { return default_nan(); }
        return pack(sign, 0x7FFF, 0x8000000000000000);
    }
    if a_exp == 0 {
        if a_sig == 0 { return pack(sign, 0, 0); }
        a_exp, a_sig = normalize_subnormal(a_sig);
    }
    if b_exp == 0 {
        if b_sig == 0 { return pack(sign, 0, 0); }
        b_exp, b_sig = normalize_subnormal(b_sig);
    }
    var z_exp = a_exp + b_exp - 0x3FFE;
    var z0, z1 = mul64_to128(a_sig, b_sig);
    if (z0 as! i64) > 0 {
        z0, z1 = short_shift128_left(z0, z1, 1);
        z_exp -= 1;
    }
    return round_and_pack(sign, z_exp, z0, z1);
}

fn div(a: Fx80, b: Fx80) -> Fx80 {
    var a_sig = a.lo;
    var a_exp = exp_of(a);
    var b_sig = b.lo;
    var b_exp = exp_of(b);
    let sign = sign_of(a) != sign_of(b);
    if a_exp == 0x7FFF {
        if (a_sig << 1) != 0 { return propagate_nan(a, b); }
        if b_exp == 0x7FFF {
            if (b_sig << 1) != 0 { return propagate_nan(a, b); }
            return default_nan();
        }
        return pack(sign, 0x7FFF, 0x8000000000000000);
    }
    if b_exp == 0x7FFF {
        if (b_sig << 1) != 0 { return propagate_nan(a, b); }
        return pack(sign, 0, 0);
    }
    if b_exp == 0 {
        if b_sig == 0 {
            if a_exp == 0 && a_sig == 0 { return default_nan(); }
            return pack(sign, 0x7FFF, 0x8000000000000000);
        }
        b_exp, b_sig = normalize_subnormal(b_sig);
    }
    if a_exp == 0 {
        if a_sig == 0 { return pack(sign, 0, 0); }
        a_exp, a_sig = normalize_subnormal(a_sig);
    }
    var z_exp = a_exp - b_exp + 0x3FFE;
    var rem1: u64 = 0;
    if b_sig <= a_sig {
        a_sig, rem1 = shift128_right(a_sig, 0, 1);
        z_exp += 1;
    }
    var z0 = estimate_div128_to64(a_sig, rem1, b_sig);
    var t0, t1 = mul64_to128(b_sig, z0);
    var rem0: u64 = 0;
    rem0, rem1 = sub128(a_sig, rem1, t0, t1);
    while (rem0 as! i64) < 0 {
        z0 -= 1;
        rem0, rem1 = add128(rem0, rem1, 0, b_sig);
    }
    var z1 = estimate_div128_to64(rem1, 0, b_sig);
    if (z1 << 1) <= 8 {
        var t2: u64 = 0;
        t1, t2 = mul64_to128(b_sig, z1);
        var rem2: u64 = 0;
        rem1, rem2 = sub128(rem1, 0, t1, t2);
        while (rem1 as! i64) < 0 {
            z1 -= 1;
            rem1, rem2 = add128(rem1, rem2, 0, b_sig);
        }
        if (rem1 | rem2) != 0 { z1 |= 1; }
    }
    return round_and_pack(sign, z_exp, z0, z1);
}

fn rem(a: Fx80, b: Fx80) -> Fx80 {
    var a_sig0 = a.lo;
    var a_exp = exp_of(a);
    var sign = sign_of(a);
    var b_sig = b.lo;
    var b_exp = exp_of(b);
    if a_exp == 0x7FFF {
        if (a_sig0 << 1) != 0 || (b_exp == 0x7FFF && (b_sig << 1) != 0) { return propagate_nan(a, b); }
        return default_nan();
    }
    if b_exp == 0x7FFF {
        if (b_sig << 1) != 0 { return propagate_nan(a, b); }
        return a;
    }
    if b_exp == 0 {
        if b_sig == 0 { return default_nan(); }
        b_exp, b_sig = normalize_subnormal(b_sig);
    }
    if a_exp == 0 {
        if (a_sig0 << 1) == 0 { return a; }
        a_exp, a_sig0 = normalize_subnormal(a_sig0);
    }
    b_sig |= 0x8000000000000000;
    var diff = a_exp - b_exp;
    var a_sig1: u64 = 0;
    if diff < 0 {
        if diff < -1 { return a; }
        a_sig0, a_sig1 = shift128_right(a_sig0, 0, 1);
        diff = 0;
    }
    var q: u64 = if b_sig <= a_sig0 { 1 } else { 0 };
    if q != 0 { a_sig0 -= b_sig; }
    diff -= 64;
    var t0: u64 = 0;
    var t1: u64 = 0;
    while 0 < diff {
        q = estimate_div128_to64(a_sig0, a_sig1, b_sig);
        q = if 2 < q { q - 2 } else { 0 };
        t0, t1 = mul64_to128(b_sig, q);
        a_sig0, a_sig1 = sub128(a_sig0, a_sig1, t0, t1);
        a_sig0, a_sig1 = short_shift128_left(a_sig0, a_sig1, 62);
        diff -= 62;
    }
    diff += 64;
    if 0 < diff {
        q = estimate_div128_to64(a_sig0, a_sig1, b_sig);
        q = if 2 < q { q - 2 } else { 0 };
        q >>= 64 - diff;
        t0, t1 = mul64_to128(b_sig, q << (64 - diff));
        a_sig0, a_sig1 = sub128(a_sig0, a_sig1, t0, t1);
        t0, t1 = short_shift128_left(0, b_sig, 64 - diff);
        while le128(t0, t1, a_sig0, a_sig1) {
            q += 1;
            a_sig0, a_sig1 = sub128(a_sig0, a_sig1, t0, t1);
        }
    } else {
        t1 = 0;
        t0 = b_sig;
    }
    let alt0, alt1 = sub128(t0, t1, a_sig0, a_sig1);
    if lt128(alt0, alt1, a_sig0, a_sig1) || (eq128(alt0, alt1, a_sig0, a_sig1) && (q & 1) != 0) {
        a_sig0 = alt0;
        a_sig1 = alt1;
        sign = !sign;
    }
    return normalize_round_and_pack(sign, b_exp + diff, a_sig0, a_sig1);
}

fn sqrt(a: Fx80) -> Fx80 {
    var a_sig0 = a.lo;
    var a_exp = exp_of(a);
    let sign = sign_of(a);
    if a_exp == 0x7FFF {
        if (a_sig0 << 1) != 0 { return propagate_nan(a, a); }
        if !sign { return a; }
        return default_nan();
    }
    if sign {
        if a_exp == 0 && a_sig0 == 0 { return a; }
        return default_nan();
    }
    if a_exp == 0 {
        if a_sig0 == 0 { return pack(false, 0, 0); }
        a_exp, a_sig0 = normalize_subnormal(a_sig0);
    }
    let z_exp = ((a_exp - 0x3FFF) >> 1) + 0x3FFF;
    var z0: u64 = estimate_sqrt32(a_exp, (a_sig0 >> 32) as! u32);
    var a_sig1: u64 = 0;
    a_sig0, a_sig1 = shift128_right(a_sig0, 0, 2 + (a_exp & 1));
    z0 = estimate_div128_to64(a_sig0, a_sig1, z0 << 32) + (z0 << 30);
    var dz0 = z0 << 1;
    var t0, t1 = mul64_to128(z0, z0);
    var rem0, rem1 = sub128(a_sig0, a_sig1, t0, t1);
    while (rem0 as! i64) < 0 {
        z0 -= 1;
        dz0 -= 2;
        rem0, rem1 = add128(rem0, rem1, z0 >> 63, dz0 | 1);
    }
    var z1 = estimate_div128_to64(rem1, 0, dz0);
    if (z1 & 0x3FFFFFFFFFFFFFFF) <= 5 {
        if z1 == 0 { z1 = 1; }
        var t2: u64 = 0;
        var t3: u64 = 0;
        t1, t2 = mul64_to128(dz0, z1);
        var rem2: u64 = 0;
        var rem3: u64 = 0;
        rem1, rem2 = sub128(rem1, 0, t1, t2);
        t2, t3 = mul64_to128(z1, z1);
        rem1, rem2, rem3 = sub192(rem1, rem2, 0, 0, t2, t3);
        while (rem1 as! i64) < 0 {
            z1 -= 1;
            t2, t3 = short_shift128_left(0, z1, 1);
            t3 |= 1;
            t2 |= dz0;
            rem1, rem2, rem3 = add192(rem1, rem2, rem3, 0, t2, t3);
        }
        if (rem1 | rem2 | rem3) != 0 { z1 |= 1; }
    }
    z0, z1 = short_shift128_left(0, z1, 1);
    z0 |= dz0;
    return round_and_pack(false, z_exp, z0, z1);
}
