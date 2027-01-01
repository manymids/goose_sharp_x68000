// IEEE 754 80-bit extended-precision floating-point arithmetic
// for the MC68040 FPU (rewritten from the IEEE 754-1985 and MC68040 specifications).
//
// Format of Fx80:
//   hi: bit 15 = sign, bits 14..0 = 15-bit biased exponent (bias = 0x3FFF)
//   lo: 64-bit significand with explicit integer bit at bit 63
//
// Rounding modes (MC68040 FPCR bits 5..4):
//   0 = Round to Nearest Even (RN)
//   1 = Round toward Zero (RZ)
//   2 = Round toward -Infinity (RM)
//   3 = Round toward +Infinity (RP)
//
// The 68060 (060turbo) parts, used only while g_nan68k is set (round_pack_68k, overflow_68k, the 68K NaN
// and the flag handling), are derivative work: they follow the SOFTFLOAT_68K code of the SoftFloat in
// windows_x68k_mcp's fpu060_helper (QEMU / Hatari SoftFloat, derived from SoftFloat Release 2a by
// John R. Hauser; GPL-2.0-or-later with SoftFloat-2a parts), rewritten in Goose. Notice for those parts:
//
//   This work is derived from the SoftFloat IEC/IEEE Floating-point Arithmetic Package, Release 2a,
//   written by John R. Hauser.
//   THIS SOFTWARE IS DISTRIBUTED AS IS, FOR FREE. Although reasonable effort has been made to avoid it,
//   THIS SOFTWARE MAY CONTAIN FAULTS THAT WILL AT TIMES RESULT IN INCORRECT BEHAVIOR. USE OF THIS
//   SOFTWARE IS RESTRICTED TO PERSONS AND ORGANIZATIONS WHO CAN AND WILL TAKE FULL RESPONSIBILITY FOR
//   ANY AND ALL LOSSES, COSTS, OR OTHER PROBLEMS ARISING FROM ITS USE.
//   Derivative works are acceptable, even for commercial purposes, so long as (1) they include
//   prominent notice that the work is derivative, and (2) they include prominent notice akin to these
//   four paragraphs for those parts of this code that are retained.
//
// The 68040 arithmetic is not affected and contains no SoftFloat code.

namespace sf;

struct Fx80 {
    hi: u32 = 0,
    lo: u64 = 0,
}

type ::Fx80 = sf::Fx80;

var g_round: i32 = 0;
// 68060 の FPU だけが使う: 丸めの精度 (80、64、32 ビットの仮数) と例外のフラグ。68040 は精度 80 のまま
// で、フラグは読まない (Musashi の 68040 は FPSR の例外のバイトを変えない)。
var g_prec: i32 = 80;
var g_flags: u32 = 0;
// true の間は 68060 (fpu060_helper の SOFTFLOAT_68K) の NaN の作り方: 静かなビット (bit 62) だけを立てる
var g_nan68k: bool = false;
// true の間は仮数だけを単精度に丸め、指数は拡張精度のまま (FSGLMUL / FSGLDIV の roundSigAndPackFloatx80)
var g_sig_only: bool = false;
let FL_INEX: u32 = 1;
let FL_UNFL: u32 = 2;
let FL_OVFL: u32 = 4;
let FL_DZ: u32 = 8;
let FL_INV: u32 = 16;
let FL_SNAN: u32 = 32;

let ROUND_RN: i32 = 0;
let ROUND_RZ: i32 = 1;
let ROUND_RM: i32 = 2;
let ROUND_RP: i32 = 3;

let QNAN_HI: u32 = 0x7FFF;
let QNAN_LO: u64 = 0xFFFFFFFFFFFFFFFF;
let INT_BIT: u64 = 0x8000000000000000;

fn fx(hi: u32, lo: u64) -> Fx80 {
    return Fx80 { hi: hi & 0xFFFF, lo: lo };
}

inline fn fx_sign(a: Fx80) -> u32 { return (a.hi >> 15) & 1; }
inline fn fx_exp(a: Fx80) -> i32 { return (a.hi & 0x7FFF) as i32; }
inline fn fx_pack(sign: u32, exp: i32, sig: u64) -> Fx80 {
    return Fx80 { hi: ((sign & 1) << 15) | ((exp as! u32) & 0x7FFF), lo: sig };
}
inline fn fx_zero(sign: u32) -> Fx80 { return fx_pack(sign, 0, 0); }
inline fn fx_inf(sign: u32) -> Fx80 { return fx_pack(sign, 0x7FFF, INT_BIT); }
inline fn fx_qnan() -> Fx80 { return Fx80 { hi: QNAN_HI, lo: QNAN_LO }; }

fn is_nan(a: Fx80) -> bool {
    return (a.hi & 0x7FFF) == 0x7FFF && (a.lo << 1) != 0;
}

inline fn is_inf(a: Fx80) -> bool {
    return (a.hi & 0x7FFF) == 0x7FFF && (a.lo << 1) == 0;
}

inline fn is_zero(a: Fx80) -> bool {
    return (a.hi & 0x7FFF) == 0 && a.lo == 0;
}

// Count leading zeros of a non-zero u64.
fn clz64(x: u64) -> i32 {
    if x == 0 { return 64; }
    var v = x;
    var n: i32 = 0;
    if (v >> 32) == 0 { n += 32; v <<= 32; }
    if (v >> 48) == 0 { n += 16; v <<= 16; }
    if (v >> 56) == 0 { n += 8; v <<= 8; }
    if (v >> 60) == 0 { n += 4; v <<= 4; }
    if (v >> 62) == 0 { n += 2; v <<= 2; }
    if (v >> 63) == 0 { n += 1; }
    return n;
}

// Shift right with sticky bit folded into bit 0 (returns shifted value and sticky in low bit).
fn rshift_sticky(v: u64, shift: i32) -> u64 {
    if shift <= 0 { return v; }
    if shift >= 64 { return if v != 0 { 1 } else { 0 }; }
    let s = shift as u64;
    let lost = v << (64 - s);
    return (v >> s) | (if lost != 0 { 1 } else { 0 });
}

// Normalize a finite non-zero (exp, sig) pair so bit 63 of sig is 1.
// For subnormal exp==0, effective exponent starts at 1.
fn normalize(exp: i32, sig: u64) -> i32, u64 {
    if sig == 0 { return 0, 0; }
    // 68060 (g_nan68k) では指数 0 の数の位取りが 1 つ小さい (SOFTFLOAT_68K の normalizeFloatx80Subnormal)
    var e = if exp == 0 { if g_nan68k { 0 } else { 1 } } else { exp };
    let lz = clz64(sig);
    return e - lz, sig << (lz as u64);
}

// Decide whether to increment magnitude given sign, LSB of result, and 64-bit round/sticky word.
fn should_round_up(sign: u32, lsb: u64, extra: u64, mode: i32) -> bool {
    if extra == 0 { return false; }
    if mode == ROUND_RN {
        if extra > INT_BIT { return true; }
        if extra < INT_BIT { return false; }
        return (lsb & 1) != 0;
    }
    if mode == ROUND_RZ { return false; }
    if mode == ROUND_RM { return sign != 0; }
    // ROUND_RP
    return sign == 0;
}

// Round and pack an extended-precision (sign, exp, sig, extra) where sig has bit 63 = 1 (or sig == 0).
fn is_snan(a: Fx80) -> bool { return is_nan(a) && (a.lo & 0x4000000000000000) == 0; }

fn round_pack_ext(sign: u32, exp_in: i32, sig_in: u64, extra_in: u64) -> Fx80 {
    if g_nan68k { return round_pack_68k(sign, exp_in, sig_in, extra_in); }
    var exp = exp_in;
    var sig = sig_in;
    var extra = extra_in;

    if sig == 0 && extra == 0 {
        return fx_zero(sign);
    }

    // Subnormal handling when exp <= 0
    if exp <= 0 {
        let shift = 1 - exp;
        if shift > 64 {
            extra = if sig != 0 || extra != 0 { 1 } else { 0 };
            sig = 0;
        } else if shift == 64 {
            extra = sig | (if extra != 0 { 1 } else { 0 });
            sig = 0;
        } else {
            let s = shift as u64;
            let new_extra = (sig << (64 - s)) | (if extra != 0 { 1 } else { 0 });
            sig = sig >> s;
            extra = new_extra;
        }
        exp = 0;
        if extra != 0 { g_flags |= FL_INEX | FL_UNFL; }
        if should_round_up(sign, sig & 1, extra, g_round) {
            sig += 1;
            if sig == 0 {
                return fx_pack(sign, 1, INT_BIT);
            }
            if (sig & INT_BIT) != 0 {
                exp = 1;
            }
        }
        return fx_pack(sign, exp, sig);
    }

    // Normal rounding
    if extra != 0 { g_flags |= FL_INEX; }
    if should_round_up(sign, sig & 1, extra, g_round) {
        sig += 1;
        if sig == 0 {
            sig = INT_BIT;
            exp += 1;
        }
    }

    // Overflow check
    if exp >= 0x7FFF {
        g_flags |= FL_OVFL | FL_INEX;
        if g_round == ROUND_RZ || (g_round == ROUND_RM && sign == 0) || (g_round == ROUND_RP && sign != 0) {
            return fx_pack(sign, 0x7FFE, 0xFFFFFFFFFFFFFFFF);
        }
        return fx_inf(sign);
    }

    return fx_pack(sign, exp, sig);
}

// 仮数を 24 か 53 ビットで丸める (68060 の FPCR の精度と FSxxx / FDxxx)。指数の範囲は拡張精度のまま。
// 68060 のための丸め (fpu060_helper の SOFTFLOAT_68K 版 roundAndPackFloatx80 を写したもの)。
// 68K 版は指数 0 も正規の位取りとして扱い、指数が負になったときだけ非正規化する。
// 単精度と倍精度では、その形式の指数の範囲を超えると OVFL、下回ると最小の指数に寄せて UNFL。
fn jam64(a: u64, count: i32) -> u64 {
    if count == 0 { return a; }
    if count < 64 { return (a >> (count as u64)) | (if (a << ((64 - count) as u64)) != 0 { 1 } else { 0 }); }
    return if a != 0 { 1 } else { 0 };
}

fn round_pack_68k(sign: u32, exp_in: i32, sig0_in: u64, sig1_in: u64) -> Fx80 {
    var zexp = exp_in;
    var z0 = sig0_in;
    var z1 = sig1_in;
    let rne = g_round == ROUND_RN;
    if g_sig_only {
        var rinc: u64 = 0x8000000000;
        var rmask: u64 = 0xFFFFFFFFFF;
        if z1 != 0 { z0 |= 1; }
        if g_round == ROUND_RZ { rinc = 0; }
        else if g_round == ROUND_RP { rinc = if sign != 0 { 0 } else { rmask }; }
        else if g_round == ROUND_RM { rinc = if sign != 0 { rmask } else { 0 }; }
        var rbits = z0 & rmask;
        if zexp >= 0x7FFE || zexp < 0 {
            if zexp > 0x7FFE || (zexp == 0x7FFE && z0 + rinc < z0) {
                g_flags |= FL_OVFL;
                if (z0 & rmask) != 0 { g_flags |= FL_INEX; }
                if g_round == ROUND_RZ || (sign != 0 && g_round == ROUND_RP) || (sign == 0 && g_round == ROUND_RM) {
                    return fx_pack(sign, 0x7FFE, 0xFFFFFFFFFFFFFFFF);
                }
                return fx_pack(sign, 0x7FFF, 0);
            }
            if zexp < 0 {
                g_flags |= FL_UNFL;
                z0 = jam64(z0, -zexp);
                zexp = 0;
                rbits = z0 & rmask;
                if rbits != 0 { g_flags |= FL_INEX; }
                z0 += rinc;
                if rne && rbits == rinc { rmask |= rinc << 1; }
                z0 &= ~rmask;
                return fx_pack(sign, zexp, z0);
            }
        }
        if rbits != 0 { g_flags |= FL_INEX; }
        z0 += rinc;
        if z0 < rinc { zexp += 1; z0 = INT_BIT; }
        let ri = rmask + 1;
        if rne && (rbits << 1) == ri { rmask |= ri; }
        z0 &= ~rmask;
        if z0 == 0 { zexp = 0; }
        return fx_pack(sign, zexp, z0);
    }
    if g_prec == 32 || g_prec == 64 {
        var rinc: u64 = if g_prec == 64 { 0x400 } else { 0x8000000000 };
        var rmask: u64 = if g_prec == 64 { 0x7FF } else { 0xFFFFFFFFFF };
        let off: i32 = if g_prec == 64 { 0x3C00 } else { 0x3F80 };
        if z1 != 0 { z0 |= 1; }
        if g_round == ROUND_RZ { rinc = 0; }
        else if g_round == ROUND_RP { rinc = if sign != 0 { 0 } else { rmask }; }
        else if g_round == ROUND_RM { rinc = if sign != 0 { rmask } else { 0 }; }
        var rbits = z0 & rmask;
        if (0x7FFE - off) < zexp || (zexp == 0x7FFE - off && z0 + rinc < z0) {
            g_flags |= FL_OVFL;
            if (z0 & rmask) != 0 { g_flags |= FL_INEX; }
            if g_round == ROUND_RZ || (sign != 0 && g_round == ROUND_RP) || (sign == 0 && g_round == ROUND_RM) {
                return fx_pack(sign, 0x7FFE - off, ~rmask);
            }
            return fx_pack(sign, 0x7FFF, 0);
        }
        if zexp < off + 1 {
            // その形式の最小の指数に寄せ、仮数は右へずらしたまま (正規化しない)
            g_flags |= FL_UNFL;
            z0 = jam64(z0, off + 1 - zexp);
            zexp = off + 1;
            rbits = z0 & rmask;
            if rbits != 0 { g_flags |= FL_INEX; }
            z0 += rinc;
            let ri = rmask + 1;
            if rne && (rbits << 1) == ri { rmask |= ri; }
            z0 &= ~rmask;
            return fx_pack(sign, zexp, z0);
        }
        if rbits != 0 { g_flags |= FL_INEX; }
        z0 += rinc;
        if z0 < rinc { zexp += 1; z0 = INT_BIT; }
        let ri = rmask + 1;
        if rne && (rbits << 1) == ri { rmask |= ri; }
        z0 &= ~rmask;
        if z0 == 0 { zexp = 0; }
        return fx_pack(sign, zexp, z0);
    }
    var inc = false;
    if rne { inc = (z1 & INT_BIT) != 0; }
    else if g_round == ROUND_RP { inc = sign == 0 && z1 != 0; }
    else if g_round == ROUND_RM { inc = sign != 0 && z1 != 0; }
    if zexp >= 0x7FFE || zexp < 0 {
        if zexp > 0x7FFE || (zexp == 0x7FFE && z0 == 0xFFFFFFFFFFFFFFFF && inc) {
            return overflow_68k(sign, zexp, z0, z1, 0);
        }
        if zexp < 0 {
            g_flags |= FL_UNFL;
            let c = -zexp;
            if c < 64 {
                z1 = (z0 << ((64 - c) as u64)) | (if z1 != 0 { 1 } else { 0 });
                z0 = z0 >> (c as u64);
            } else if c == 64 {
                z1 = z0 | (if z1 != 0 { 1 } else { 0 });
                z0 = 0;
            } else {
                z1 = if (z0 | z1) != 0 { 1 } else { 0 };
                z0 = 0;
            }
            zexp = 0;
            if z1 != 0 { g_flags |= FL_INEX; }
            inc = false;
            if rne { inc = (z1 & INT_BIT) != 0; }
            else if g_round == ROUND_RP { inc = sign == 0 && z1 != 0; }
            else if g_round == ROUND_RM { inc = sign != 0 && z1 != 0; }
            if inc {
                z0 += 1;
                if (z1 << 1) == 0 && rne { z0 &= ~(1 as u64); }
            }
            return fx_pack(sign, zexp, z0);
        }
    }
    if z1 != 0 { g_flags |= FL_INEX; }
    if inc {
        z0 += 1;
        if z0 == 0 { zexp += 1; z0 = INT_BIT; }
        else if (z1 << 1) == 0 && rne { z0 &= ~(1 as u64); }
    } else if z0 == 0 { zexp = 0; }
    return fx_pack(sign, zexp, z0);
}

fn overflow_68k(sign: u32, zexp: i32, z0: u64, z1: u64, rmask: u64) -> Fx80 {
    g_flags |= FL_OVFL;
    if (z0 & rmask) != 0 || z1 != 0 { g_flags |= FL_INEX; }
    if g_round == ROUND_RZ || (sign != 0 && g_round == ROUND_RP) || (sign == 0 && g_round == ROUND_RM) {
        return fx_pack(sign, 0x7FFE, ~rmask);
    }
    return fx_pack(sign, 0x7FFF, 0);
}

// Propagate NaN (quietening signaling NaNs).
fn propagate_nan(a: Fx80, b: Fx80) -> Fx80 {
    if is_snan(a) || is_snan(b) { g_flags |= FL_SNAN; }
    let q: u64 = if g_nan68k { 0x4000000000000000 } else { 0xC000000000000000 };
    if is_nan(a) {
        return Fx80 { hi: a.hi, lo: a.lo | q };
    }
    if is_nan(b) {
        return Fx80 { hi: b.hi, lo: b.lo | q };
    }
    g_flags |= FL_INV; return fx_qnan();
}

// Unsigned 64x64 -> 128-bit product (hi, lo).
fn mul64x64(a: u64, b: u64) -> u64, u64 {
    let a0 = a & 0xFFFFFFFF;
    let a1 = a >> 32;
    let b0 = b & 0xFFFFFFFF;
    let b1 = b >> 32;

    let p00 = a0 * b0;
    let p01 = a0 * b1;
    let p10 = a1 * b0;
    let p11 = a1 * b1;

    let mid1 = p01 + (p00 >> 32);
    let mid2 = mid1 + p10;
    let carry_mid: u64 = if mid2 < mid1 { 0x100000000 } else { 0 };
    let lo = (p00 & 0xFFFFFFFF) | (mid2 << 32);
    let hi = p11 + (mid2 >> 32) + carry_mid;
    return hi, lo;
}

// ---- Conversions ----

fn from_i32(v: i32) -> Fx80 {
    if v == 0 { return fx_zero(0); }
    let sign: u32 = if v < 0 { 1 } else { 0 };
    let mag: u64 = if v < 0 { (-(v as i64)) as! u64 } else { v as u64 };
    let lz = clz64(mag);
    let sig = mag << (lz as u64);
    let exp = 0x3FFF + (63 - lz);
    return fx_pack(sign, exp, sig);
}

fn from_f32(bits: u32) -> Fx80 {
    let sign = (bits >> 31) & 1;
    let exp = ((bits >> 23) & 0xFF) as i32;
    let frac = (bits & 0x7FFFFF) as u64;
    if exp == 0xFF {
        if frac == 0 { return fx_inf(sign); }
        return fx_pack(sign, 0x7FFF, INT_BIT | 0x4000000000000000 | (frac << 40));
    }
    if exp == 0 {
        if frac == 0 { return fx_zero(sign); }
        let lz = clz64(frac);
        let sig = frac << (lz as u64);
        // frac has bit 22 at position 22, so shift = lz - 40
        let e = 0x3FFF - 126 - (lz - 40);
        return fx_pack(sign, e, sig);
    }
    return fx_pack(sign, exp + (0x3FFF - 127), INT_BIT | (frac << 40));
}

fn from_f64(bits: u64) -> Fx80 {
    let sign = ((bits >> 63) & 1) as! u32;
    let exp = ((bits >> 52) & 0x7FF) as i32;
    let frac = bits & 0x000FFFFFFFFFFFFF;
    if exp == 0x7FF {
        if frac == 0 { return fx_inf(sign); }
        return fx_pack(sign, 0x7FFF, INT_BIT | 0x4000000000000000 | (frac << 11));
    }
    if exp == 0 {
        if frac == 0 { return fx_zero(sign); }
        let lz = clz64(frac);
        let sig = frac << (lz as u64);
        let e = 0x3FFF - 1022 - (lz - 11);
        return fx_pack(sign, e, sig);
    }
    return fx_pack(sign, exp + (0x3FFF - 1023), INT_BIT | (frac << 11));
}

fn to_i32_with_mode(a: Fx80, mode: i32) -> i32 {
    let sign = fx_sign(a);
    let exp = fx_exp(a);
    let sig = a.lo;
    if exp == 0x7FFF {
        return if sign != 0 && !is_nan(a) { -2147483648 } else { 2147483647 };
    }
    if sig == 0 { return 0; }
    let e, nsig = normalize(exp, sig);
    let unb = e - 0x3FFF;
    if unb >= 31 {
        if sign != 0 && unb == 31 && nsig == INT_BIT {
            return -2147483648;
        }
        return if sign != 0 { -2147483648 } else { 2147483647 };
    }
    var int_part: u64 = 0;
    var extra: u64 = 0;
    if unb < 0 {
        let sh = -1 - unb;
        extra = if sh >= 64 { 1 } else if sh == 0 { nsig } else { rshift_sticky(nsig, sh) };
        int_part = 0;
    } else {
        let sh = 63 - unb;
        int_part = nsig >> (sh as u64);
        extra = if sh == 0 { 0 } else { nsig << ((64 - sh) as u64) };
    }
    if should_round_up(sign, int_part & 1, extra, mode) {
        int_part += 1;
    }
    if sign != 0 {
        if int_part >= 0x80000000 { return -2147483648; }
        return (-(int_part as i64)) as! i32;
    }
    if int_part >= 0x7FFFFFFF { return 2147483647; }
    return int_part as! i32;
}

fn to_i32(a: Fx80) -> i32 {
    return to_i32_with_mode(a, g_round);
}

fn to_i32_round_to_zero(a: Fx80) -> i32 {
    return to_i32_with_mode(a, ROUND_RZ);
}

fn to_f32(a: Fx80) -> u32 {
    let sign = fx_sign(a);
    let exp = fx_exp(a);
    let sig = a.lo;
    if exp == 0x7FFF {
        if (sig << 1) != 0 {
            if (sig & 0x4000000000000000) == 0 { g_flags |= FL_SNAN; }
            let payload = ((sig >> 40) as! u32) & 0x7FFFFF;
            return (sign << 31) | 0x7FC00000 | payload;
        }
        return (sign << 31) | 0x7F800000;
    }
    if sig == 0 { return sign << 31; }
    let e, nsig = normalize(exp, sig);
    var fexp = e - 0x3FFF + 127;

    if fexp <= 0 {
        let shift = 1 - fexp;
        let shifted = rshift_sticky(nsig, shift);
        let mant = (shifted >> 40) as! u32;
        let extra = shifted << 24;
        if extra != 0 { g_flags |= FL_INEX | FL_UNFL; }
        var res = mant;
        if should_round_up(sign, (res & 1), extra, g_round) {
            res += 1;
        }
        return (sign << 31) | res;
    }

    var mant = ((nsig >> 40) as! u32) & 0x7FFFFF;
    let extra = nsig << 24;
    if extra != 0 { g_flags |= FL_INEX; }
    if should_round_up(sign, (mant & 1), extra, g_round) {
        mant += 1;
        if mant >= 0x800000 {
            mant = 0;
            fexp += 1;
        }
    }
    if fexp >= 0xFF {
        g_flags |= FL_OVFL | FL_INEX;
        if g_round == ROUND_RZ || (g_round == ROUND_RM && sign == 0) || (g_round == ROUND_RP && sign != 0) {
            return (sign << 31) | 0x7F7FFFFF;
        }
        return (sign << 31) | 0x7F800000;
    }
    return (sign << 31) | ((fexp as! u32) << 23) | mant;
}

fn to_f64(a: Fx80) -> u64 {
    let sign = fx_sign(a) as u64;
    let exp = fx_exp(a);
    let sig = a.lo;
    if exp == 0x7FFF {
        if (sig << 1) != 0 {
            if (sig & 0x4000000000000000) == 0 { g_flags |= FL_SNAN; }
            let payload = (sig >> 11) & 0x000FFFFFFFFFFFFF;
            return (sign << 63) | 0x7FF8000000000000 | payload;
        }
        return (sign << 63) | 0x7FF0000000000000;
    }
    if sig == 0 { return sign << 63; }
    let e, nsig = normalize(exp, sig);
    var dexp = e - 0x3FFF + 1023;

    if dexp <= 0 {
        let shift = 1 - dexp;
        let shifted = rshift_sticky(nsig, shift);
        var mant = shifted >> 11;
        let extra = shifted << 53;
        if extra != 0 { g_flags |= FL_INEX | FL_UNFL; }
        if should_round_up(sign as! u32, mant & 1, extra, g_round) {
            mant += 1;
        }
        return (sign << 63) | mant;
    }

    var mant = (nsig >> 11) & 0x000FFFFFFFFFFFFF;
    let extra = nsig << 53;
    if extra != 0 { g_flags |= FL_INEX; }
    if should_round_up(sign as! u32, mant & 1, extra, g_round) {
        mant += 1;
        if mant >= 0x0010000000000000 {
            mant = 0;
            dexp += 1;
        }
    }
    if dexp >= 0x7FF {
        g_flags |= FL_OVFL | FL_INEX;
        if g_round == ROUND_RZ || (g_round == ROUND_RM && sign == 0) || (g_round == ROUND_RP && sign != 0) {
            return (sign << 63) | 0x7FEFFFFFFFFFFFFF;
        }
        return (sign << 63) | 0x7FF0000000000000;
    }
    return (sign << 63) | ((dexp as! u64) << 52) | mant;
}

// ---- Addition & Subtraction ----

fn add_mags(sign: u32, ea_in: i32, sa_in: u64, eb_in: i32, sb_in: u64) -> Fx80 {
    var ea = ea_in;
    var sa = sa_in;
    var eb = eb_in;
    var sb = sb_in;
    if ea < eb {
        let te = ea; ea = eb; eb = te;
        let ts = sa; sa = sb; sb = ts;
    }
    let diff = ea - eb;
    var sb_hi: u64 = 0;
    var sb_lo: u64 = 0;
    if diff == 0 {
        sb_hi = sb;
    } else if diff < 64 {
        let d = diff as u64;
        sb_hi = sb >> d;
        sb_lo = sb << (64 - d);
    } else if diff == 64 {
        sb_lo = sb;
    } else {
        sb_lo = if sb != 0 { 1 } else { 0 };
    }

    let sum = sa + sb_hi;
    if sum < sa {
        // Carry out of bit 63 -> shift right by 1
        let extra = (sum << 63) | (sb_lo >> 1) | (sb_lo & 1);
        let sig = INT_BIT | (sum >> 1);
        return round_pack_ext(sign, ea + 1, sig, extra);
    }
    return round_pack_ext(sign, ea, sum, sb_lo);
}

fn sub_mags(sign_a: u32, ea_in: i32, sa_in: u64, eb_in: i32, sb_in: u64) -> Fx80 {
    var sign = sign_a;
    var ea = ea_in;
    var sa = sa_in;
    var eb = eb_in;
    var sb = sb_in;

    if ea < eb || (ea == eb && sa < sb) {
        sign ^= 1;
        let te = ea; ea = eb; eb = te;
        let ts = sa; sa = sb; sb = ts;
    }
    if ea == eb && sa == sb {
        return fx_zero(if g_round == ROUND_RM { 1 } else { 0 });
    }

    let diff = ea - eb;
    var sb_hi: u64 = 0;
    var sb_lo: u64 = 0;
    if diff == 0 {
        sb_hi = sb;
    } else if diff < 64 {
        let d = diff as u64;
        sb_hi = sb >> d;
        sb_lo = sb << (64 - d);
    } else if diff == 64 {
        sb_lo = sb;
    } else {
        sb_lo = if sb != 0 { 1 } else { 0 };
    }

    var res_lo: u64 = 0;
    var borrow: u64 = 0;
    if sb_lo != 0 {
        res_lo = 0 - sb_lo;
        borrow = 1;
    }
    var res_hi = sa - sb_hi - borrow;
    var exp = ea;

    // Normalize (res_hi, res_lo)
    if res_hi == 0 {
        if res_lo == 0 {
            return fx_zero(if g_round == ROUND_RM { 1 } else { 0 });
        }
        let lz = clz64(res_lo);
        res_hi = res_lo << (lz as u64);
        res_lo = 0;
        exp -= 64 + lz;
    } else {
        let lz = clz64(res_hi);
        if lz > 0 {
            let s = lz as u64;
            res_hi = (res_hi << s) | (res_lo >> (64 - s));
            res_lo = res_lo << s;
            exp -= lz;
        }
    }
    return round_pack_ext(sign, exp, res_hi, res_lo);
}

fn add_signed(a: Fx80, b: Fx80, flip_b: u32) -> Fx80 {
    if is_nan(a) || is_nan(b) { return propagate_nan(a, b); }
    let sa = fx_sign(a);
    let sb = fx_sign(b) ^ flip_b;

    if is_inf(a) {
        if is_inf(b) && sa != sb { g_flags |= FL_INV; return fx_qnan(); }
        return fx_inf(sa);
    }
    if is_inf(b) { return fx_inf(sb); }

    let za = a.lo == 0;
    let zb = b.lo == 0;
    if za && zb {
        let zsign: u32 = if sa == sb { sa } else if g_round == ROUND_RM { 1 } else { 0 };
        return fx_zero(zsign);
    }
    if g_nan68k {
        // 68060: 0 を足しても、もう一方は丸めの精度で丸め直す
        if za { let e, m = normalize(fx_exp(b), b.lo); return round_pack_ext(sb, e, m, 0); }
        if zb { let e, m = normalize(fx_exp(a), a.lo); return round_pack_ext(sa, e, m, 0); }
    }
    if za { return fx_pack(sb, fx_exp(b), b.lo); }
    if zb { return a; }

    let ea, ma = normalize(fx_exp(a), a.lo);
    let eb, mb = normalize(fx_exp(b), b.lo);
    if sa == sb {
        return add_mags(sa, ea, ma, eb, mb);
    }
    return sub_mags(sa, ea, ma, eb, mb);
}

fn add(a: Fx80, b: Fx80) -> Fx80 { return add_signed(a, b, 0); }
fn sub(a: Fx80, b: Fx80) -> Fx80 { return add_signed(a, b, 1); }

// ---- Multiplication ----

fn mul(a: Fx80, b: Fx80) -> Fx80 {
    if is_nan(a) || is_nan(b) { return propagate_nan(a, b); }
    let sign = fx_sign(a) ^ fx_sign(b);

    if is_inf(a) || is_inf(b) {
        // 68060 の無限大は仮数が 0 なので、0 かどうかは指数でも見る
        let za = a.lo == 0 && !(g_nan68k && is_inf(a));
        let zb = b.lo == 0 && !(g_nan68k && is_inf(b));
        if za || zb { g_flags |= FL_INV; return fx_qnan(); }
        return fx_inf(sign);
    }
    if a.lo == 0 || b.lo == 0 {
        return fx_zero(sign);
    }

    let ea, ma = normalize(fx_exp(a), a.lo);
    let eb, mb = normalize(fx_exp(b), b.lo);
    var exp = ea + eb - 0x3FFF;
    var hi, lo = mul64x64(ma, mb);
    // Product of two [1, 2) values is in [1, 4): bit 63 of hi is 1 if >= 2, else bit 62 is 1
    if (hi & INT_BIT) != 0 {
        exp += 1;
    } else {
        hi = (hi << 1) | (lo >> 63);
        lo <<= 1;
    }
    return round_pack_ext(sign, exp, hi, lo);
}

// ---- Division ----

fn div(a: Fx80, b: Fx80) -> Fx80 {
    if is_nan(a) || is_nan(b) { return propagate_nan(a, b); }
    let sign = fx_sign(a) ^ fx_sign(b);

    if is_inf(a) {
        if is_inf(b) { g_flags |= FL_INV; return fx_qnan(); }
        return fx_inf(sign);
    }
    if is_inf(b) {
        return fx_zero(sign);
    }
    if b.lo == 0 {
        if a.lo == 0 { g_flags |= FL_INV; return fx_qnan(); }
        g_flags |= FL_DZ;
        return fx_inf(sign);
    }
    if a.lo == 0 {
        return fx_zero(sign);
    }

    let ea, ma = normalize(fx_exp(a), a.lo);
    let eb, mb = normalize(fx_exp(b), b.lo);
    var exp = ea - eb + 0x3FFF;

    // 128-by-64 binary long division for 65 quotient bits (64 sig + 1 round bit) + sticky.
    // Ensure initial rem < mb so first quotient bit aligns cleanly.
    var rem_hi: u64 = 0;
    var rem_lo: u64 = ma;
    if ma >= mb {
        rem_lo = ma - mb;
    } else {
        exp -= 1;
        rem_hi = ma >> 63;
        rem_lo = ma << 1;
        // Now (rem_hi, rem_lo) >= mb since 2*ma >= 2^64 > mb
        let under = rem_lo < mb;
        rem_lo -= mb;
        if under { rem_hi -= 1; }
    }

    var q: u64 = INT_BIT; // Bit 63 is 1
    var bit: u64 = INT_BIT >> 1;
    for _ in 63 {
        rem_hi = (rem_hi << 1) | (rem_lo >> 63);
        rem_lo <<= 1;
        if rem_hi > 0 || rem_lo >= mb {
            let under = rem_lo < mb;
            rem_lo -= mb;
            if under { rem_hi -= 1; }
            q |= bit;
        }
        bit >>= 1;
    }

    // One more bit for round bit (bit 63 of extra), plus sticky if remainder != 0
    rem_hi = (rem_hi << 1) | (rem_lo >> 63);
    rem_lo <<= 1;
    var extra: u64 = 0;
    if rem_hi > 0 || rem_lo >= mb {
        let under = rem_lo < mb;
        rem_lo -= mb;
        if under { rem_hi -= 1; }
        extra = INT_BIT;
    }
    if rem_hi != 0 || rem_lo != 0 {
        extra |= 1;
    }
    return round_pack_ext(sign, exp, q, extra);
}

// ---- IEEE 754 Remainder (FREM) ----

fn rem(a: Fx80, b: Fx80) -> Fx80 {
    if is_nan(a) || is_nan(b) { return propagate_nan(a, b); }
    if is_inf(a) || b.lo == 0 { g_flags |= FL_INV; return fx_qnan(); }
    if is_inf(b) || a.lo == 0 { return a; }

    var sign = fx_sign(a);
    let ea, ma = normalize(fx_exp(a), a.lo);
    let eb, mb = normalize(fx_exp(b), b.lo);

    var r_hi: u64 = 0;
    var r_lo: u64 = ma;
    var q_even: u64 = 0;

    let diff = ea - eb;
    if diff >= 0 {
        if r_lo >= mb {
            r_lo -= mb;
            q_even = 1;
        }
        var steps = diff;
        while steps > 0 {
            steps -= 1;
            r_hi = (r_hi << 1) | (r_lo >> 63);
            r_lo <<= 1;
            if r_hi > 0 || r_lo >= mb {
                let under = r_lo < mb;
                r_lo -= mb;
                if under { r_hi -= 1; }
                q_even = 1;
            } else {
                q_even = 0;
            }
        }
    }

    // Now 0 <= r < mb, with exponent eb (if diff >= 0) or ea (if diff < 0).
    let cur_exp = if diff >= 0 { eb } else { ea };
    if r_lo == 0 {
        return fx_zero(sign);
    }

    // Compare 2*r against mb (at scale eb) for nearest-even quotient adjustment
    var need_sub = false;
    if diff >= -1 {
        // If diff == -1, r is at eb - 1, so 2*r at eb is simply r_lo vs mb
        if diff == -1 {
            if r_lo > mb || (r_lo == mb && (q_even & 1) != 0) {
                // Actually for diff == -1, q_even is 0, so tie stays at r_lo
                if r_lo > mb { need_sub = true; }
            }
        } else {
            let two_hi = r_lo >> 63;
            let two_lo = r_lo << 1;
            if two_hi > 0 || two_lo > mb || (two_lo == mb && (q_even & 1) != 0) {
                need_sub = true;
            }
        }
    }

    if need_sub {
        sign ^= 1;
        if diff == -1 {
            // result = mb - (r_lo / 2)
            let half = r_lo >> 1;
            let sticky_lo = (r_lo & 1) << 63;
            var res_hi = mb - half - (if sticky_lo != 0 { 1 } else { 0 });
            var res_lo = 0 - sticky_lo;
            var e = eb;
            let lz = clz64(res_hi);
            if lz > 0 {
                let s = lz as u64;
                res_hi = (res_hi << s) | (res_lo >> (64 - s));
                res_lo <<= s;
                e -= lz;
            }
            return round_pack_ext(sign, e, res_hi, res_lo);
        }
        r_lo = mb - r_lo;
    }

    let lz = clz64(r_lo);
    return round_pack_ext(sign, cur_exp - lz, r_lo << (lz as u64), 0);
}

// ---- Square Root (FSQRT) ----

fn sqrt(a: Fx80) -> Fx80 {
    if is_nan(a) { return propagate_nan(a, a); }
    let sign = fx_sign(a);
    if a.lo == 0 { return a; } // +0 -> +0, -0 -> -0
    if sign != 0 { g_flags |= FL_INV; return fx_qnan(); }
    if is_inf(a) { return a; }

    let ea, ma = normalize(fx_exp(a), a.lo);
    let unb = ea - 0x3FFF;
    let odd = (unb & 1) != 0;
    let res_exp = ((unb - (if odd { 1 } else { 0 })) / 2) + 0x3FFF;

    // Represent radicand as 128-bit (r_hi, r_lo) in [1, 4) * 2^126:
    //   even exponent -> ma in [1, 2) -> shift right by 1 so bit 62 is the integer 1-bit
    //   odd exponent  -> 2*ma in [2, 4) -> keep bit 63 as the 2-bit
    var in_hi: u64 = 0;
    var in_lo: u64 = 0;
    if odd {
        in_hi = ma;
        in_lo = 0;
    } else {
        in_hi = ma >> 1;
        in_lo = ma << 63;
    }

    // Binary digit-by-digit square root producing 65 bits (64 sig + 1 round bit)
    var rem_hi: u64 = 0;
    var rem_lo: u64 = 0;
    var root_hi: u64 = 0;
    var root_lo: u64 = 0;

    for i in 65 {
        // Bring down next 2 bits from (in_hi, in_lo)
        let top2 = in_hi >> 62;
        in_hi = (in_hi << 2) | (in_lo >> 62);
        in_lo <<= 2;

        rem_hi = (rem_hi << 2) | (rem_lo >> 62);
        rem_lo = (rem_lo << 2) | top2;

        // Trial = (root << 2) | 1
        let trial_hi = (root_hi << 2) | (root_lo >> 62);
        let trial_lo = (root_lo << 2) | 1;

        root_hi = (root_hi << 1) | (root_lo >> 63);
        root_lo <<= 1;

        if rem_hi > trial_hi || (rem_hi == trial_hi && rem_lo >= trial_lo) {
            let under = rem_lo < trial_lo;
            rem_lo -= trial_lo;
            rem_hi -= trial_hi + (if under { 1 } else { 0 });
            root_lo |= 1;
        }
    }

    // 65-bit root is in (root_hi bit 0, root_lo bits 63..0)
    // sig = top 64 bits, round_bit = root_lo bit 0, sticky = (rem != 0)
    let sig = (root_hi << 63) | (root_lo >> 1);
    var extra: u64 = (root_lo & 1) << 63;
    if rem_hi != 0 || rem_lo != 0 {
        extra |= 1;
    }
    return round_pack_ext(0, res_exp, sig, extra);
}
