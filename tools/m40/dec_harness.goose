// パック 10 進数の変換の照合用: "P 文字列" は倍精度のビット列に、"F ビット列" は %.16e の文字列にする。
import std;
import os;
import .m40_decimal;
fn main() {
    var input: u8[>..] = [];
    read_stdin(input);
    var out: u8[>..] = [];
    var start: i64 = 0;
    for i in input.len {
        if input[i] != 10 { continue; }
        let line = input[start..i];
        start = i + 1;
        if line[0] == 80 {
            let b = sf::dec_to_f64(line[2..line.len]);
            var hx: u8[16] = [0; 16];
            var n = 0;
            var x = b;
            if x == 0 { out.push(48); }
            while x != 0 { let d: i32 = (x & 15) as! i32; hx[n] = (if d < 10 { 48 + d } else { 87 + d }) as! u8; n += 1; x >>= 4; }
            while n > 0 { n -= 1; out.push(hx[n]); }
            out.push(10);
        } else {
            var v: u64 = 0;
            for ch in line[2..line.len] { let k: i32 = ch; v = (v << 4) | ((if k <= 57 { k - 48 } else { k - 87 }) as! u64); }
            sf::f64_to_e16(v, out);
            out.push(10);
        }
    }
    write_stdout(out);
}
