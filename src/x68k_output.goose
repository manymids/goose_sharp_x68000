// 画面と音のファイルへの書き出し (BMP / PNG / WAV) と、音の録音。
// どれもバイト列を組み立てて標準ライブラリの write_file で書くだけで、ホストの機能は使わない。
// パスは UTF-8 (標準ライブラリが Windows のワイド文字へ変える)。

import std;
import os;
import math;
namespace output;

let ::CAPTURE_RATE = 44100;
let ::CAPTURE_SECONDS = 60;
let CAPTURE_FRAMES = 2646000;   // CAPTURE_RATE * CAPTURE_SECONDS
let SILENCE_PEAK = 256;         // これより小さい音しか無ければ「無音」とみなす

fn put16(out: u8[>..]&, v: u32) {
    out.push((v & 0xFF) as u8);
    out.push(((v >> 8) & 0xFF) as u8);
}

fn put32(out: u8[>..]&, v: u32) {
    put16(out, v & 0xFFFF);
    put16(out, v >> 16);
}

fn put32_be(out: u8[>..]&, v: u32) {
    out.push((v >> 24) as! u8);
    out.push(((v >> 16) & 0xFF) as u8);
    out.push(((v >> 8) & 0xFF) as u8);
    out.push((v & 0xFF) as u8);
}

// ---------------------------------------------------------------
// BMP: 32 ビット、下の行から。画素はメモリ上の 0xAARRGGBB をそのまま (B, G, R, A の順) 書く
// ---------------------------------------------------------------

fn bmp_bytes(px: const u32[:], w: i32, h: i32, out: u8[>..]&) {
    let image: u32 = (w * h * 4) as u32;
    out.append("BM");
    put32(out, 54 + image);
    put32(out, 0);
    put32(out, 54);
    put32(out, 40);                 // BITMAPINFOHEADER
    put32(out, w as u32);
    put32(out, h as u32);
    put16(out, 1);                  // 面の数
    put16(out, 32);                 // 1 画素のビット数
    put32(out, 0);                  // 圧縮なし
    put32(out, image);
    put32(out, 0x0B13);             // 72 dpi
    put32(out, 0x0B13);
    put32(out, 0);
    put32(out, 0);
    for y in 0..h {
        let row = (h - 1 - y) * w;
        for x in w { put32(out, px[row + x]); }
    }
}

// ---------------------------------------------------------------
// deflate (RFC 1951): 固定ハフマン符号の 1 ブロック。LZ77 の一致は 3 バイトのハッシュの鎖で探す。
// 画面はほとんどが同じ色の並びなので、これだけで圧縮しない場合の数十分の一になる。
// ---------------------------------------------------------------

let DEFLATE_WINDOW = 32768;
let DEFLATE_HASH = 65536;
let DEFLATE_CHAIN = 32;     // 1 つの位置で比べる候補の数の上限
let DEFLATE_MAX_MATCH = 258;
let LEN_BASE: i32[29] = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
let LEN_EXTRA: i32[29] = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
let DIST_BASE: i32[30] = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073,
    4097, 6145, 8193, 12289, 16385, 24577];
let DIST_EXTRA: i32[30] = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];

// 下位ビットから詰めていくビット列
struct BitWriter {
    acc: u64 = 0,
    count: u64 = 0,
}

fn put_bits(out: u8[>..]&, b: BitWriter&, value: u32, count: i32) {
    b.acc |= (value as u64) << b.count;
    b.count += count as u64;
    while b.count >= 8 {
        out.push((b.acc & 0xFF) as u8);
        b.acc >>= 8;
        b.count -= 8;
    }
}

// ハフマン符号は上位ビットから送るので、ビットの順を逆にして詰める
fn put_code(out: u8[>..]&, b: BitWriter&, code: u32, len: i32) {
    var r: u32 = 0;
    for i in len { r = (r << 1) | ((code >> (i as u32)) & 1); }
    put_bits(out, b, r, len);
}

// 固定ハフマン符号の文字・長さの記号 (0-287)
fn put_symbol(out: u8[>..]&, b: BitWriter&, sym: i32) {
    if sym < 144 { put_code(out, b, (0x30 + sym) as u32, 8); }
    else if sym < 256 { put_code(out, b, (0x190 + sym - 144) as u32, 9); }
    else if sym < 280 { put_code(out, b, (sym - 256) as u32, 7); }
    else { put_code(out, b, (0xC0 + sym - 280) as u32, 8); }
}

fn put_match(out: u8[>..]&, b: BitWriter&, len: i32, dist: i32) {
    var li: i32 = 28;
    while LEN_BASE[li] > len { li -= 1; }
    put_symbol(out, b, 257 + li);
    if LEN_EXTRA[li] > 0 { put_bits(out, b, (len - LEN_BASE[li]) as u32, LEN_EXTRA[li]); }
    var di: i32 = 29;
    while DIST_BASE[di] > dist { di -= 1; }
    put_code(out, b, di as u32, 5);
    if DIST_EXTRA[di] > 0 { put_bits(out, b, (dist - DIST_BASE[di]) as u32, DIST_EXTRA[di]); }
}

fn hash3(data: const u8[:], at: i64) -> i64 {
    let b0: u32 = data[at];
    let b1: u32 = data[at + 1];
    let b2: u32 = data[at + 2];
    let v: u32 = (b0 << 16) | (b1 << 8) | b2;
    return (v * 2654435761) >> 16;
}

// data を deflate の 1 ブロックにして out に足す。
fn deflate(data: const u8[:], out: u8[>..]&) {
    var head: i32[DEFLATE_HASH] = [-1; DEFLATE_HASH];
    var prev: i32[DEFLATE_WINDOW] = [-1; DEFLATE_WINDOW];
    var b = BitWriter {};
    put_bits(out, b, 1, 1);   // 最後のブロック
    put_bits(out, b, 1, 2);   // 固定ハフマン符号
    let n = data.len;
    var pos: i64 = 0;
    // pos までの位置をハッシュの鎖に入れる
    fn insert(at: i64) {
        if at + 2 < n {
            let h = hash3(data, at);
            prev[at % DEFLATE_WINDOW] = head[h];
            head[h] = at as i32;
        }
    }
    while pos < n {
        var best_len: i64 = 0;
        var best_dist: i64 = 0;
        if pos + 2 < n {
            let limit = min(n - pos, DEFLATE_MAX_MATCH);
            var cand: i64 = head[hash3(data, pos)];
            var tries = 0;
            while cand >= 0 && cand < pos && pos - cand <= DEFLATE_WINDOW && tries < DEFLATE_CHAIN {
                var l: i64 = 0;
                while l < limit && data[cand + l] == data[pos + l] { l += 1; }
                if l > best_len {
                    best_len = l;
                    best_dist = pos - cand;
                    if l == limit { break; }
                }
                let next: i64 = prev[cand % DEFLATE_WINDOW];
                if next >= cand { break; }
                cand = next;
                tries += 1;
            }
        }
        if best_len >= 3 {
            put_match(out, b, best_len as i32, best_dist as i32);
            for k in best_len { insert(pos + k); }
            pos += best_len;
        } else {
            put_symbol(out, b, data[pos]);
            insert(pos);
            pos += 1;
        }
    }
    put_symbol(out, b, 256);
    if b.count > 0 { out.push((b.acc & 0xFF) as u8); }
}

// ---------------------------------------------------------------
// PNG: RGB 8 ビット。zlib の中身は上の deflate
// ---------------------------------------------------------------

fn crc_update(c: u32, data: const u8[:]) -> u32 {
    var crc = c;
    for b in data {
        crc ^= b;
        for _ in 8 { crc = (crc >> 1) ^ (0xEDB88320 & (0 - (crc & 1))); }
    }
    return crc;
}

fn png_chunk(out: u8[>..]&, kind: const u8[:], data: const u8[:]) {
    put32_be(out, data.len as u32);
    out.append(kind);
    out.append(data);
    put32_be(out, ~crc_update(crc_update(0xFFFFFFFF, kind), data));
}

fn png_bytes(px: const u32[:], w: i32, h: i32, out: u8[>..]&) {
    // 各行の先頭にフィルタの種類 (0 = そのまま) を置いた RGB の並び
    var raw: u8[>..] = [];
    for y in 0..h {
        raw.push(0);
        for x in 0..w {
            let p = px[y * w + x];
            raw.push(((p >> 16) & 0xFF) as u8);
            raw.push(((p >> 8) & 0xFF) as u8);
            raw.push((p & 0xFF) as u8);
        }
    }
    var z: u8[>..] = [];
    z.push(0x78);
    z.push(0x01);
    deflate(raw[..], z);
    var s1: u32 = 1;
    var s2: u32 = 0;
    for b in raw {
        s1 = (s1 + b) % 65521;
        s2 = (s2 + s1) % 65521;
    }
    put32_be(z, (s2 << 16) | s1);   // Adler-32

    var ihdr: u8[>..] = [];
    put32_be(ihdr, w as u32);
    put32_be(ihdr, h as u32);
    ihdr.append([8, 2, 0, 0, 0]);   // 8 ビット、RGB、圧縮 0、フィルタ 0、インターレースなし
    out.append([137, 80, 78, 71, 13, 10, 26, 10]);
    png_chunk(out, "IHDR", ihdr);
    png_chunk(out, "IDAT", z);
    png_chunk(out, "IEND", "");
}

fn is_png_path(path: const u8[:]) -> bool {
    if path.len < 4 { return false; }
    var ext: u8[4] = [0; 4];
    for i in 4 {
        let c = path[path.len - 4 + i];
        ext[i] = if c >= 'A' && c <= 'Z' { c + 32 } else { c };
    }
    return ext == ".png";
}

// w x h の画素を path に書く。名前が .png で終わっていれば PNG、それ以外は BMP。
fn save_image(path: const u8[:], px: const u32[:], w: i32, h: i32) -> bool {
    if w > 768 || h > 512 { return false; }
    return save_pixels(path, px, w, h);
}

// save_image と同じだが、大きさの上限がない (拡大したスクリーンショット)。
fn save_pixels(path: const u8[:], px: const u32[:], w: i32, h: i32) -> bool {
    if path.len == 0 || w <= 0 || h <= 0 || w * h > px.len { return false; }
    var bytes: u8[>..] = [];
    if is_png_path(path) { png_bytes(px, w, h, bytes); } else { bmp_bytes(px, w, h, bytes); }
    return write_file(path, bytes);
}

// ---------------------------------------------------------------
// 音の録音と WAV (44.1 kHz、16 ビット、ステレオ)
// ---------------------------------------------------------------

struct Capture {
    active: bool = false,
    frames: i64 = 0,        // たまったサンプル数 (左右で 1)
    truncated: bool = false, // 上限 (60 秒) を超えたぶんを捨てた
}

var g_capture = Capture {};
var g_capture_buf: i16[CAPTURE_FRAMES * 2] = [0; CAPTURE_FRAMES * 2];

fn capture_start() {
    g_capture = Capture { active: true, .. };
}

fn capture_status() -> Capture {
    return g_capture;
}

// 1 フレームぶんの音 (左右交互) を録音に足す
fn capture_push(samples: const i16[:]) {
    guard g_capture.active else { return; }
    let room = CAPTURE_FRAMES - g_capture.frames;
    let frames = samples.len / 2;
    let n = clamp(frames, 0, room);
    if n < frames { g_capture.truncated = true; }
    if n == 0 { return; }
    let at = g_capture.frames * 2;
    copy_from(g_capture_buf[at..at + n * 2], samples[..n * 2]);
    g_capture.frames += n;
}

fn wav_bytes(samples: const i16[:], out: u8[>..]&) {
    let data = (samples.len * 2) as u32;
    out.append("RIFF");
    put32(out, 36 + data);
    out.append("WAVEfmt ");
    put32(out, 16);
    put16(out, 1);                  // PCM
    put16(out, 2);                  // ステレオ
    put32(out, CAPTURE_RATE);
    put32(out, CAPTURE_RATE * 4);   // 1 秒のバイト数
    put16(out, 4);                  // 1 サンプルのバイト数
    put16(out, 16);
    out.append("data");
    put32(out, data);
    for s in samples { put16(out, s as! u16); }
}

// 止めたあとの録音の二乗平均の平方根 (左右の全サンプル)。
fn captured_rms() -> f64 {
    let n = g_capture.frames * 2;
    if n == 0 { return 0.0; }
    var sum: f64 = 0.0;
    for s in g_capture_buf[..n] {
        let v: f64 = s;
        sum += v * v;
    }
    let count: f64 = n;
    return sqrt(sum / count);
}

// 止めたあとの録音を WAV のバイト列にする。
fn captured_wav(out: u8[>..]&) {
    wav_bytes(g_capture_buf[..g_capture.frames * 2], out);
}

// 録音を止める。path が空でなければ WAV に書く。
// 戻り値は、書けたか、サンプル数、捨てたぶんがあるか、最大の振幅、無音だったか。
fn capture_stop(path: const u8[:]) -> bool, i64, bool, i32, bool {
    g_capture.active = false;
    let n = g_capture.frames;
    let recorded = g_capture_buf[..n * 2];
    var peak: i32 = 0;
    for s in recorded { peak = max(peak, abs(s as i32)); }
    var ok = true;
    if path.len > 0 {
        // 1 サンプルも無いときは、元の C の実装と同じくファイルを作らずに失敗とする
        if n == 0 {
            ok = false;
        } else {
            var bytes: u8[>..] = [];
            wav_bytes(recorded, bytes);
            ok = write_file(path, bytes);
        }
    }
    return ok, n, g_capture.truncated, peak, peak < SILENCE_PEAK;
}

// 録音の中で振幅が無音の閾値 (SILENCE_PEAK) を最初に超えたサンプル (左右で 1) の番号。無ければ -1。
fn first_sound_sample() -> i64 {
    let n = g_capture.frames;
    for i in n {
        let l = abs(g_capture_buf[i * 2] as i32);
        let r = abs(g_capture_buf[i * 2 + 1] as i32);
        if l >= SILENCE_PEAK || r >= SILENCE_PEAK { return i; }
    }
    return -1;
}
