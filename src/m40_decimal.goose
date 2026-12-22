// 68040 の FPU の BCD (パック 10 進数) の読み書きが使う、倍精度と 10 進の文字列の変換。
//
// arcl_windows_x68k の Musashi は BCD を文字列にして C の sscanf("%le") で倍精度に直し、書くときは
// sprintf("%.16e") の文字列から BCD を作る。ここではその 2 つを、ホストに頼らず同じ結果になるよう
// 多倍長の整数で正確に計算する (どちらも最近接偶数への丸め。glibc と同じ)。

import std;
namespace sf;

// ---- 多倍長の整数 (32 ビットの桁を下から並べる) ----

fn bn_trim(a: u32[>..]&) { while a.len > 0 && a[a.len - 1] == 0 { a.pop(); } }

fn bn_set(a: u32[>..]&, v: u64) {
    a.clear();
    a.push(v as! u32);
    a.push((v >> 32) as! u32);
    bn_trim(a);
}

fn bn_mul_small(a: u32[>..]&, k: u32) {
    var carry: u64 = 0;
    for i in a.len {
        let t = (a[i] as u64) * k + carry;
        a[i] = t as! u32;
        carry = t >> 32;
    }
    if carry != 0 { a.push(carry as! u32); }
}

fn bn_mul_pow10(a: u32[>..]&, n: i64) {
    var left = n;
    while left >= 9 { bn_mul_small(a, 1000000000); left -= 9; }
    var k: u32 = 1;
    while left > 0 { k *= 10; left -= 1; }
    if k != 1 { bn_mul_small(a, k); }
}

fn bn_bitlen(a: u32[>..]&) -> i64 {
    if a.len == 0 { return 0; }
    let top: u64 = a[a.len - 1];
    return (a.len - 1) * 32 + (64 - clz(top));
}

fn bn_shl(a: u32[>..]&, n: i64) {
    if a.len == 0 || n <= 0 { return; }
    let words = n >> 5;
    let bits = n & 31;
    var r: u32[>..] = [];
    for i in words { r.push(0); }
    var carry: u32 = 0;
    for i in a.len {
        let v = a[i];
        if bits == 0 { r.push(v); }
        else { r.push((v << bits) | carry); carry = v >> (32 - bits); }
    }
    if carry != 0 { r.push(carry); }
    a.clear();
    for x in r { a.push(x); }
}

fn bn_shr1(a: u32[>..]&) {
    for i in a.len {
        let hi: u32 = if i + 1 < a.len { a[i + 1] & 1 } else { 0 };
        a[i] = (a[i] >> 1) | (hi << 31);
    }
    bn_trim(a);
}

fn bn_cmp(a: u32[>..]&, b: u32[>..]&) -> i32 {
    if a.len != b.len { return if a.len < b.len { -1 } else { 1 }; }
    var i = a.len;
    while i > 0 {
        i -= 1;
        if a[i] != b[i] { return if a[i] < b[i] { -1 } else { 1 }; }
    }
    return 0;
}

// a -= b (a >= b)
fn bn_sub(a: u32[>..]&, b: u32[>..]&) {
    var borrow: u64 = 0;
    for i in a.len {
        let bv: u64 = if i < b.len { b[i] } else { 0 };
        let av: u64 = a[i];
        let t = av - bv - borrow;
        a[i] = t as! u32;
        borrow = if av < bv + borrow { 1 } else { 0 };
    }
    bn_trim(a);
}

fn bn_copy(dst: u32[>..]&, src: u32[>..]&) { dst.clear(); for x in src { dst.push(x); } }

// num / den の商の下位 nbits ビット (商は 2^nbits 未満であること)。num は余りになる。
fn bn_div_small_quot(num: u32[>..]&, den: u32[>..]&, nbits: i64) -> u64 {
    var d: u32[>..] = [];
    bn_copy(d, den);
    bn_shl(d, nbits - 1);
    var q: u64 = 0;
    var i = nbits - 1;
    while i >= 0 {
        if bn_cmp(num, d) >= 0 { bn_sub(num, d); q |= (1 as u64) << i; }
        bn_shr1(d);
        i -= 1;
    }
    return q;
}

// ---- 10 進の文字列 → 倍精度 (strtod と同じく読める所まで読む) ----

fn is_digit(ch: i32) -> bool { return ch >= 48 && ch <= 57; }

// 戻り値は倍精度のビット列。数として読めなければ 0 (Musashi では未定義の値になる場合)。
fn dec_to_f64(s: const u8[:]) -> u64 {
    var p: i64 = 0;
    let n = s.len;
    var neg = false;
    if p < n && s[p] == 45 { neg = true; p += 1; } else if p < n && s[p] == 43 { p += 1; }
    var mant: u32[>..] = [];
    var digits = 0;
    var frac = 0;
    var any = false;
    while p < n && is_digit(s[p]) { bn_mul_small(mant, 10); bn_add_small(mant, s[p] - 48); p += 1; digits += 1; any = true; }
    if p < n && s[p] == 46 {
        p += 1;
        while p < n && is_digit(s[p]) { bn_mul_small(mant, 10); bn_add_small(mant, s[p] - 48); p += 1; frac += 1; any = true; }
    }
    if !any { return 0; }
    var e10: i64 = 0;
    if p < n && (s[p] == 69 || s[p] == 101) {
        var q = p + 1;
        var eneg = false;
        if q < n && (s[q] == 45 || s[q] == 43) { eneg = s[q] == 45; q += 1; }
        if q < n && is_digit(s[q]) {
            var ev: i64 = 0;
            while q < n && is_digit(s[q]) { if ev < 100000 { ev = ev * 10 + (s[q] - 48); } q += 1; }
            e10 = if eneg { -ev } else { ev };
        }
    }
    e10 -= frac;
    let sign: u64 = if neg { (1 as u64) << 63 } else { 0 };
    bn_trim(mant);
    if mant.len == 0 { return sign; }
    // 桁は高々 17 なので、10^-343 より小さければ 0、10^309 以上なら無限大
    let mag = e10 + (digits + frac);   // 値は 10^(mag-1) 以上 10^mag 未満くらい
    if mag < -330 { return sign; }
    if mag > 320 { return sign | 0x7FF0000000000000; }
    var num: u32[>..] = [];
    var den: u32[>..] = [];
    bn_copy(num, mant);
    bn_set(den, 1);
    if e10 >= 0 { bn_mul_pow10(num, e10); } else { bn_mul_pow10(den, -e10); }
    // num * 2^s / den が [2^63, 2^64) に入る s を選ぶ
    var s = 63 - (bn_bitlen(num) - bn_bitlen(den));
    var tn: u32[>..] = [];
    var td: u32[>..] = [];
    bn_copy(tn, num); bn_copy(td, den);
    if s >= 0 { bn_shl(tn, s); } else { bn_shl(td, -s); }
    var t63: u32[>..] = [];
    bn_copy(t63, td);
    bn_shl(t63, 63);
    if bn_cmp(tn, t63) < 0 {
        s += 1;
        bn_copy(tn, num); bn_copy(td, den);
        if s >= 0 { bn_shl(tn, s); } else { bn_shl(td, -s); }
    }
    let q = bn_div_small_quot(tn, td, 64);
    let sticky = tn.len != 0;
    let biased = 1086 - s;                 // 値は 1.xxx * 2^(biased - 1023)
    if biased >= 2047 { return sign | 0x7FF0000000000000; }
    let shift = if biased >= 1 { 11 } else { 12 - biased };
    var mnt: u64 = 0;
    if shift < 64 {
        mnt = q >> shift;
        let rest = q & (((1 as u64) << shift) - 1);
        let half = (1 as u64) << (shift - 1);
        if rest > half || (rest == half && (sticky || (mnt & 1) != 0)) { mnt += 1; }
    } else if shift == 64 {
        if q > 0x8000000000000000 || (q == 0x8000000000000000 && sticky) { mnt = 1; }
    }
    if biased >= 1 {
        return sign | ((((biased as! u64) << 52) + mnt) - ((1 as u64) << 52));
    }
    return sign | mnt;
}

fn bn_add_small(a: u32[>..]&, k: u32) {
    var carry: u64 = k;
    for i in a.len {
        if carry == 0 { return; }
        let t = carry + a[i];
        a[i] = t as! u32;
        carry = t >> 32;
    }
    if carry != 0 { a.push(carry as! u32); }
}

// ---- 倍精度 → "%.16e" の文字列 (glibc と同じ形) ----

fn push_str(out: u8[>..]&, s: const u8[:]) { for ch in s { out.push(ch); } }

fn f64_to_e16(v: u64, out: u8[>..]&) {
    let neg = (v >> 63) != 0;
    let ex: i64 = ((v >> 52) & 0x7FF) as! i64;
    let fr = v & 0x000FFFFFFFFFFFFF;
    if neg { out.push(45); }
    if ex == 0x7FF {
        if fr != 0 { push_str(out, "nan"); } else { push_str(out, "inf"); }
        return;
    }
    if ex == 0 && fr == 0 { push_str(out, "0.0000000000000000e+00"); return; }
    var mm = fr;
    var e2: i64 = ex - 1075;
    if ex != 0 { mm |= (1 as u64) << 52; } else { e2 = -1074; }
    // 10 進の指数の見当: floor(log10(値))
    let lb = (64 - clz(mm)) - 1 + e2;   // 値は 2^lb 以上
    let t = lb * 78913;
    var e10 = if t >= 0 { t / 262144 } else { -((-t + 262143) / 262144) };
    var q: u64 = 0;
    var round_up = false;
    for tries in 4 {
        var num: u32[>..] = [];
        var den: u32[>..] = [];
        bn_set(num, mm);
        bn_set(den, 1);
        if e2 >= 0 { bn_shl(num, e2); } else { bn_shl(den, -e2); }
        let p = e10 - 16;
        if p >= 0 { bn_mul_pow10(den, p); } else { bn_mul_pow10(num, -p); }
        // 商が 2^60 を超えるなら見当が小さすぎる
        var lim: u32[>..] = [];
        bn_copy(lim, den);
        bn_shl(lim, 60);
        if bn_cmp(num, lim) >= 0 { e10 += 1; continue; }
        q = bn_div_small_quot(num, den, 60);
        if q >= 100000000000000000 { e10 += 1; continue; }
        if q < 10000000000000000 { e10 -= 1; continue; }
        // 余り num と den/2 を比べて最近接偶数に丸める
        bn_shl(num, 1);
        let c = bn_cmp(num, den);
        round_up = c > 0 || (c == 0 && (q & 1) != 0);
        break;
    }
    if round_up {
        q += 1;
        if q == 100000000000000000 { q = 10000000000000000; e10 += 1; }
    }
    var digs: u8[17] = [0; 17];
    var x = q;
    var i = 17;
    while i > 0 { i -= 1; digs[i] = (48 + (x % 10)) as! u8; x /= 10; }
    out.push(digs[0]);
    out.push(46);
    for k in 16 { out.push(digs[k + 1]); }
    out.push(101);
    var ee = e10;
    if ee < 0 { out.push(45); ee = -ee; } else { out.push(43); }
    if ee >= 100 { out.push((48 + ee / 100) as! u8); }
    out.push((48 + (ee / 10) % 10) as! u8);
    out.push((48 + ee % 10) as! u8);
}
