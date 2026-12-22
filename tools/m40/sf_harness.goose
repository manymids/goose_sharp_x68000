// 拡張倍精度の計算の照合用: 1 行に 1 つの計算。sf_oracle.c と同じ形で読み書きする。
import std;
import os;
import .m40_softfloat;

fn hex(v: u32, out: u8[>..]&) {
    if v == 0 { out.push(48); return; }
    var buf: u8[8] = [0; 8];
    var n = 0;
    var x = v;
    while x != 0 { let d: i32 = (x & 15) as! i32; buf[n] = (if d < 10 { 48 + d } else { 87 + d }) as! u8; n += 1; x >>= 4; }
    while n > 0 { n -= 1; out.push(buf[n]); }
}

fn ox(r: Fx80, out: u8[>..]&) {
    hex(r.hi, out); out.push(32); hex((r.lo >> 32) as! u32, out); out.push(32); hex(r.lo as! u32, out); out.push(10);
}

fn main() {
    var input: u8[>..] = [];
    read_stdin(input);
    var out: u8[>..] = [];
    var v: u32[>..] = [];
    var cur: u32 = 0;
    var have = false;
    for i in input.len + 1 {
        let k: i32 = if i < input.len { input[i] } else { 10 };
        var d = -1;
        if k >= 48 && k <= 57 { d = k - 48; } else if k >= 97 && k <= 102 { d = k - 87; }
        if d >= 0 { cur = (cur << 4) | (d as! u32); have = true; continue; }
        if have { v.push(cur); cur = 0; have = false; }
        if k != 10 { continue; }
        if v.len < 8 { v.clear(); continue; }
        sf::g_round = v[1] as! i32;
        let a = Fx80 { hi: v[2], lo: ((v[3] as u64) << 32) | v[4] };
        let b = Fx80 { hi: v[5], lo: ((v[6] as u64) << 32) | v[7] };
        let op = v[0];
        if op == 0 { ox(sf::add(a, b), out); }
        else if op == 1 { ox(sf::sub(a, b), out); }
        else if op == 2 { ox(sf::mul(a, b), out); }
        else if op == 3 { ox(sf::div(a, b), out); }
        else if op == 4 { ox(sf::rem(a, b), out); }
        else if op == 5 { ox(sf::sqrt(a), out); }
        else if op == 6 { ox(sf::from_i32(v[4] as! i32), out); }
        else if op == 7 { hex(sf::to_i32(a) as! u32, out); out.push(10); }
        else if op == 8 { hex(sf::to_i32_round_to_zero(a) as! u32, out); out.push(10); }
        else if op == 9 { ox(sf::from_f32(v[4]), out); }
        else if op == 10 { ox(sf::from_f64(a.lo), out); }
        else if op == 11 { hex(sf::to_f32(a), out); out.push(10); }
        else if op == 12 { let r = sf::to_f64(a); hex((r >> 32) as! u32, out); out.push(32); hex(r as! u32, out); out.push(10); }
        else if op == 13 { hex(if sf::is_nan(a) { 1 } else { 0 }, out); out.push(10); }
        else { out.push(63); out.push(10); }
        v.clear();
    }
    write_stdout(out);
}
