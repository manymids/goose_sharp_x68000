// Sylvia: ネイティブスプライト ($EB7000-$EB7FFF)。arcl_windows_x68k の native_sprite_io.c と
// native_sprite.c を移したもの。ゲームは RAM の RGB565 の絵をスロット (256 個、最大 512x512) に
// 写し、位置・拡大率・回転・反転・α・合成方法を付けて描画キューに積む。キューはフレームの末に
// Z 順で画面へ重ねる (Olivia の 3D のあと、最前面)。
//
// レジスタ (ビッグエンディアン、オフセット):
//   000 CONTROL  書いたビットの処理をして、そのビットを消す
//        01 作成 (DATA_WIDTH x DATA_HEIGHT、1-512。既にあれば大きさの変更)  02 削除
//        04 RAM (DATA_ADDR) から絵を写す。大きさが違えば作り直す  08 描画キューに積む (FLAGS bit2 が要る)
//        10 全部消す  20 キューを描く  40 ここまでを 1 フレーム分として確定 (以後は確定分を描き続ける)
//   002 SPRITE_ID  004 X  006 Y (符号付き)  008 SCALE_X  00A SCALE_Y (8.8、0 は等倍)
//   00C ANGLE (0-65535 で 1 周)  00E CENTER_X  010 CENTER_Y  012 FLAGS (bit0 左右反転, bit1 上下反転, bit2 描く)
//   014 ALPHA (0-255)  016 COLOR_MOD (使わない)  018 DATA_ADDR (24 bit)  01C DATA_WIDTH  01E DATA_HEIGHT
//   020 TRANSPARENT (この色は描かない)  024 Z_ORDER (大きいほど手前)  028 LAYER_PRI  02A BLEND (0 通常, 1 加算, 2 減算, 3 乗算)
//   02C STATUS (読み出し専用。bit0: 最後の作成が成功し、そのスロットがある)
//
// arcl との違い: ゲームが CONTROL に書いた 20 (キューを描く) は、その時点のキューを覚えておき、
// フレームの末にまとめて描く。px68k は書いた時点で画面に描くが、残るかどうかはその後の
// 走査線の描き直し次第で決まらない。フレームバッファは ARGB なので、RGB565 との間はビットを
// 繰り返して広げ、上位ビットを取って縮める (arcl の PNG と同じ値になる)。

import std;
import math;
import .x68k_ram;
namespace syl;

let SYL_BASE: u32 = 0xEB7000;
let SYL_SIZE: i64 = 4096;
let ::SYL_SLOTS: i32 = 256;
let SYL_PENDING: i32 = 1024;
let SYL_MAX_DIM: i32 = 512;

let REG_CONTROL: i64 = 0x000;
let REG_SPRITE_ID: i64 = 0x002;
let REG_X: i64 = 0x004;
let REG_Y: i64 = 0x006;
let REG_SCALE_X: i64 = 0x008;
let REG_SCALE_Y: i64 = 0x00A;
let REG_ANGLE: i64 = 0x00C;
let REG_CENTER_X: i64 = 0x00E;
let REG_CENTER_Y: i64 = 0x010;
let REG_FLAGS: i64 = 0x012;
let REG_ALPHA: i64 = 0x014;
let REG_COLOR_MOD: i64 = 0x016;
let REG_DATA_ADDR: i64 = 0x018;
let REG_WIDTH: i64 = 0x01C;
let REG_HEIGHT: i64 = 0x01E;
let REG_TRANSPARENT: i64 = 0x020;
let REG_Z_ORDER: i64 = 0x024;
let REG_LAYER_PRI: i64 = 0x028;
let REG_BLEND: i64 = 0x02A;
let REG_STATUS: i64 = 0x02C;

let CTRL_CREATE: u8 = 0x01;
let CTRL_DESTROY: u8 = 0x02;
let CTRL_UPDATE: u8 = 0x04;
let CTRL_DRAW: u8 = 0x08;
let CTRL_CLEAR_ALL: u8 = 0x10;
let CTRL_FLUSH: u8 = 0x20;
let CTRL_PRESENT: u8 = 0x40;

struct Params {
    x: i32 = 0,
    y: i32 = 0,
    scale_x: f32 = 1.0,
    scale_y: f32 = 1.0,
    angle: f32 = 0.0,
    center_x: i32 = 0,
    center_y: i32 = 0,
    flip_x: bool = false,
    flip_y: bool = false,
    color_mod: i32 = 0,
    alpha: i32 = 255,
    z_order: i32 = 0,
    layer_priority: i32 = 0,
    blend_mode: i32 = 0,
}

struct Item {
    sprite_id: i32 = 0,
    z_order: i32 = 0,
    params: Params = Params {},
}

// スロット。画素は g_syl_pix の [off, off + w*h)。cap はその場所に入る画素数。
struct Slot {
    used: bool = false,
    w: i32 = 0,
    h: i32 = 0,
    transparent: u16 = 0,
    off: i64 = 0,
    cap: i64 = 0,
}

struct Device {
    regs: u8[SYL_SIZE] = [0; SYL_SIZE],
    slots: Slot[SYL_SLOTS] = [Slot {}; SYL_SLOTS],
    active: i32 = -1,
    queue: Item[SYL_SLOTS] = [Item {}; SYL_SLOTS],
    queue_count: i32 = 0,
    present: Item[SYL_SLOTS] = [Item {}; SYL_SLOTS],
    present_count: i32 = 0,
    uses_present: bool = false,
    pending: Item[SYL_PENDING] = [Item {}; SYL_PENDING],  // ゲームが書いた「キューを描く」の分
    pending_count: i32 = 0,
    pix_used: i64 = 0,       // g_syl_pix のうち使っている長さ (捨てた場所を含む)
    pix_garbage: i64 = 0,    // そのうち捨てた場所
}

var ::g_syl = syl::Device {};
var ::g_syl_pix: u16[>..] = [];

// 描いた数 (arcl の SpriteStats)。状態ではない。
var g_draw_calls: i64 = 0;
var g_pixels_drawn: i64 = 0;

// arr[at..at + src.len] に src を置く。足りなければ伸ばす。縮めることはしない (使っている長さは
// 呼ぶ側が持つ)。グローバルの配列を縮めると、そのあいだに生きている参照を壊しうるため。
fn put_at<T>(arr: T[>..]&, at: i64, src: const T[:]) {
    var k: i64 = 0;
    while k < src.len && at + k < arr.len {
        arr[at + k] = src[k];
        k += 1;
    }
    if k < src.len { arr.append(src[k..]); }
}

fn reset() {
    g_syl = Device {};   // pix_used = 0。画素の配列は縮めない
}

// スプライトのスロットか、描画キューにまだ何かある
fn in_use() -> bool {
    if g_syl.queue_count > 0 || g_syl.present_count > 0 || g_syl.pending_count > 0 { return true; }
    for s in g_syl.slots { if s.used { return true; } }
    return false;
}

fn reg16(at: i64) -> i32 {
    return ((g_syl.regs[at] as i32) << 8) | (g_syl.regs[at + 1]);
}

fn read(a: u32) -> u8 {
    let off: i64 = (a - SYL_BASE);
    if off < 0 || off >= SYL_SIZE { return 0xFF; }
    if off == REG_STATUS {
        let id = g_syl.active;
        if id >= 0 && id < SYL_SLOTS && g_syl.slots[id].used { return 1; }
        return 0;
    }
    return g_syl.regs[off];
}

// 捨てた場所が多くなったら、使っている画素を前へ詰める
fn compact() {
    var fresh: u16[>..] = [];
    for i in SYL_SLOTS {
        let s .= g_syl.slots[i];
        if s.used {
            let n = (s.w as i64) * (s.h);
            let at = fresh.len;
            fresh.append(g_syl_pix[s.off..s.off + n]);
            s.off = at;
            s.cap = n;
        }
    }
    put_at(g_syl_pix, 0, fresh[..]);
    g_syl.pix_used = fresh.len;
    g_syl.pix_garbage = 0;
}

fn release(id: i32) {
    let s .= g_syl.slots[id];
    if s.used { g_syl.pix_garbage += s.cap; }
    g_syl.slots[id] = Slot {};
}

// スロットを w x h にする。同じ大きさなら何もしない。新しくしたときは画素を 0、透明色を 0 にする。
fn reshape(id: i32, w: i32, h: i32) {
    let old = g_syl.slots[id];
    if old.used && old.w == w && old.h == h { return; }
    let n = (w as i64) * (h);
    var off: i64 = 0;
    var cap: i64 = 0;
    if old.used && old.cap >= n {
        off = old.off;
        cap = old.cap;
    } else {
        release(id);
        if g_syl.pix_garbage > 0 && g_syl.pix_garbage * 2 > g_syl.pix_used { compact(); }
        off = g_syl.pix_used;
        cap = n;
        if off + n > g_syl_pix.len {
            var zeros: u16[>..] = [];
            zeros.resize(off + n - g_syl_pix.len, 0);
            g_syl_pix.append(zeros[..]);
        }
        g_syl.pix_used = off + n;
    }
    fill(g_syl_pix[off..off + n], 0);
    g_syl.slots[id] = Slot { used: true, w: w, h: h, transparent: 0, off: off, cap: cap };
}

// 描画のパラメータをレジスタから読む
fn params_from_regs() -> Params {
    var p = Params {};
    p.x = (reg16(REG_X) as u16 as! i16);
    p.y = (reg16(REG_Y) as u16 as! i16);
    p.scale_x = (reg16(REG_SCALE_X)) / 256.0;
    p.scale_y = (reg16(REG_SCALE_Y)) / 256.0;
    p.angle = ((reg16(REG_ANGLE)) / 65535.0) * 6.28318;
    p.center_x = reg16(REG_CENTER_X);
    p.center_y = reg16(REG_CENTER_Y);
    let flags = g_syl.regs[REG_FLAGS];
    p.flip_x = (flags & 1) != 0;
    p.flip_y = (flags & 2) != 0;
    p.alpha = g_syl.regs[REG_ALPHA];
    p.color_mod = reg16(REG_COLOR_MOD);
    p.z_order = reg16(REG_Z_ORDER);
    p.layer_priority = g_syl.regs[REG_LAYER_PRI];
    p.blend_mode = g_syl.regs[REG_BLEND];
    return p;
}

// Z 順に並べる (同じ値は積んだ順。arcl と同じ泡立ち並べ)
fn sort_items(q: Item[:], n: i32) {
    var i: i32 = 0;
    while i < n - 1 {
        var swapped = false;
        var j: i32 = 0;
        while j < n - 1 - i {
            if q[j].z_order > q[j + 1].z_order {
                let t = q[j];
                q[j] = q[j + 1];
                q[j + 1] = t;
                swapped = true;
            }
            j += 1;
        }
        if !swapped { break; }
        i += 1;
    }
}

fn add_pending(q: const Item[:], n: i32) {
    for i in n {
        if g_syl.pending_count >= SYL_PENDING { return; }
        g_syl.pending[g_syl.pending_count] = q[i];
        g_syl.pending_count += 1;
    }
}

fn write(a: u32, val: u8) {
    let off: i64 = (a - SYL_BASE);
    if off < 0 || off >= SYL_SIZE { return; }
    g_syl.regs[off] = val;
    if off != REG_CONTROL { return; }
    let id: i32 = g_syl.regs[REG_SPRITE_ID];

    if (val & CTRL_CREATE) != 0 {
        let w = reg16(REG_WIDTH);
        let h = reg16(REG_HEIGHT);
        g_syl.active = -1;
        if w > 0 && w <= SYL_MAX_DIM && h > 0 && h <= SYL_MAX_DIM {
            reshape(id, w, h);
            g_syl.active = id;
            g_syl.slots[id].transparent = reg16(REG_TRANSPARENT) as u16;
        }
        g_syl.regs[REG_CONTROL] &= ~CTRL_CREATE;
    }
    if (val & CTRL_DESTROY) != 0 {
        if g_syl.slots[id].used {
            release(id);
            if g_syl.active == id { g_syl.active = -1; }
        }
        g_syl.regs[REG_CONTROL] &= ~CTRL_DESTROY;
    }
    if (val & CTRL_UPDATE) != 0 {
        if g_syl.slots[id].used {
            let addr: i64 = ((g_syl.regs[REG_DATA_ADDR] as i64) << 16) | ((g_syl.regs[REG_DATA_ADDR + 1] as i64) << 8) |
                (g_syl.regs[REG_DATA_ADDR + 2]);
            let rw = reg16(REG_WIDTH);
            let rh = reg16(REG_HEIGHT);
            let cur = g_syl.slots[id];
            if rw > 0 && rw <= SYL_MAX_DIM && rh > 0 && rh <= SYL_MAX_DIM && (rw != cur.w || rh != cur.h) {
                reshape(id, rw, rh);
                g_syl.slots[id].transparent = cur.transparent;
            }
            let s = g_syl.slots[id];
            let n = (s.w as i64) * (s.h);
            // RAM (12 MB) に収まり、偶数番地のときだけ写す (arcl と同じ)
            if (addr & 1) == 0 && addr < 0xC00000 && n * 2 <= 0xC00000 - addr {
                for k in n {
                    let o = addr + k * 2;
                    g_syl_pix[s.off + k] = ((g_x68k_ram[o] as u16) << 8) | (g_x68k_ram[o + 1]);
                }
            }
        }
        g_syl.regs[REG_CONTROL] &= ~CTRL_UPDATE;
    }
    if (val & CTRL_DRAW) != 0 {
        if g_syl.slots[id].used && g_syl.queue_count < SYL_SLOTS {
            let p = params_from_regs();
            if (g_syl.regs[REG_FLAGS] & 4) != 0 {
                g_syl.queue[g_syl.queue_count] = Item { sprite_id: id, z_order: p.z_order, params: p };
                g_syl.queue_count += 1;
            }
        }
        g_syl.regs[REG_CONTROL] &= ~CTRL_DRAW;
    }
    if (val & CTRL_PRESENT) != 0 {
        g_syl.uses_present = true;
        let n = g_syl.queue_count;
        for i in n { g_syl.present[i] = g_syl.queue[i]; }
        g_syl.present_count = n;
        sort_items(g_syl.present[..], n);
        g_syl.queue_count = 0;
        g_syl.regs[REG_CONTROL] &= ~CTRL_PRESENT;
    }
    if (val & CTRL_FLUSH) != 0 {
        if g_syl.uses_present {
            add_pending(g_syl.present[..], g_syl.present_count);
        } else {
            let n = g_syl.queue_count;
            sort_items(g_syl.queue[..], n);
            add_pending(g_syl.queue[..], n);
            g_syl.queue_count = 0;
        }
        g_syl.regs[REG_CONTROL] &= ~CTRL_FLUSH;
    }
    if (val & CTRL_CLEAR_ALL) != 0 {
        reset();
    }
}

// ---------------------------------------------------------------
// 描画 (native_sprite.c)
// ---------------------------------------------------------------

inline fn to_argb(p: u16) -> u32 {
    let r: u32 = ((p >> 11) & 31);
    let g: u32 = ((p >> 5) & 63);
    let b: u32 = (p & 31);
    return 0xFF000000 | (((r << 3) | (r >> 2)) << 16) | (((g << 2) | (g >> 4)) << 8) | ((b << 3) | (b >> 2));
}

inline fn to_565(c: u32) -> u16 {
    return ((((c >> 19) & 31) << 11) | (((c >> 10) & 63) << 5) | ((c >> 3) & 31)) as u16;
}

fn blend_alpha(src: u16, dst: u16, alpha: i32) -> u16 {
    if alpha >= 255 { return src; }
    if alpha <= 0 { return dst; }
    let sr = ((src >> 11) & 31) as i32;
    let sg = ((src >> 5) & 63) as i32;
    let sb = (src & 31) as i32;
    let dr = ((dst >> 11) & 31) as i32;
    let dg = ((dst >> 5) & 63) as i32;
    let db = (dst & 31) as i32;
    let r = (sr * alpha + dr * (255 - alpha)) / 255;
    let g = (sg * alpha + dg * (255 - alpha)) / 255;
    let b = (sb * alpha + db * (255 - alpha)) / 255;
    return ((r << 11) | (g << 5) | b) as u16;
}

fn blend_mode(src: u16, dst: u16, alpha: i32, mode: i32) -> u16 {
    if alpha <= 0 { return dst; }
    if mode < 1 || mode > 3 { return blend_alpha(src, dst, alpha); }
    let sr = ((src >> 11) & 31) as i32;
    let sg = ((src >> 5) & 63) as i32;
    let sb = (src & 31) as i32;
    let dr = ((dst >> 11) & 31) as i32;
    let dg = ((dst >> 5) & 63) as i32;
    let db = (dst & 31) as i32;
    var r: i32 = 0;
    var g: i32 = 0;
    var b: i32 = 0;
    if mode == 1 {
        r = min(sr + dr, 31);
        g = min(sg + dg, 63);
        b = min(sb + db, 31);
    } else if mode == 2 {
        r = max(dr - sr, 0);
        g = max(dg - sg, 0);
        b = max(db - sb, 0);
    } else {
        r = (sr * dr) / 31;
        g = (sg * dg) / 63;
        b = (sb * db) / 31;
    }
    r = (r * alpha + dr * (255 - alpha)) / 255;
    g = (g * alpha + dg * (255 - alpha)) / 255;
    b = (b * alpha + db * (255 - alpha)) / 255;
    return ((r << 11) | (g << 5) | b) as u16;
}

// 描き先。fb は幅 w の行を h 行並べたもの。
struct Target {
    w: i32 = 0,
    h: i32 = 0,
}

fn draw_fast(fb: u32[:], t: Target, s: Slot, x: i32, y: i32) {
    var sx: i32 = 0;
    var sy: i32 = 0;
    var dx = x;
    var dy = y;
    var w = s.w;
    var h = s.h;
    if dx < 0 { sx = -dx; w -= sx; dx = 0; }
    if dy < 0 { sy = -dy; h -= sy; dy = 0; }
    if dx + w > t.w { w = t.w - dx; }
    if dy + h > t.h { h = t.h - dy; }
    if w <= 0 || h <= 0 { return; }
    for yy: i32 in h {
        let drow = ((dy + yy) as i64) * (t.w) + (dx);
        let srow = s.off + ((sy + yy) as i64) * (s.w) + (sx);
        for xx: i32 in w {
            let p = g_syl_pix[srow + xx];
            if p != s.transparent { fb[drow + xx] = to_argb(p); }
        }
    }
    g_draw_calls += 1;
    g_pixels_drawn += (w as i64) * (h);
}

fn draw_scaled(fb: u32[:], t: Target, s: Slot, x0: i32, y0: i32, scale_x: f32, scale_y: f32) {
    if scale_x <= 0.0 || scale_y <= 0.0 { return; }
    let dw = ((s.w) * scale_x) as! i32;
    let dh = ((s.h) * scale_y) as! i32;
    if dw <= 0 || dh <= 0 { return; }
    var x = x0;
    var y = y0;
    var cx: i32 = 0;
    var cy: i32 = 0;
    var cw = dw;
    var ch = dh;
    if x < 0 { cx = -x; cw -= cx; x = 0; }
    if y < 0 { cy = -y; ch -= cy; y = 0; }
    if x + cw > t.w { cw = t.w - x; }
    if y + ch > t.h { ch = t.h - y; }
    if cw <= 0 || ch <= 0 { return; }
    // C の int の計算と同じ桁あふれ (i32 の 2 の補数) にする
    let step_x = ((s.w << 16) / dw);
    let step_y = ((s.h << 16) / dh);
    var src_y: i32 = (cy * step_y);
    for dy: i32 in ch {
        var syi = src_y >> 16;
        if syi >= s.h { syi = s.h - 1; }
        let srow = s.off + (syi as i64) * (s.w);
        let drow = ((y + dy) as i64) * (t.w) + (x);
        var src_x: i32 = cx * step_x;
        for dx: i32 in cw {
            var sxi = src_x >> 16;
            if sxi >= s.w { sxi = s.w - 1; }
            let p = g_syl_pix[srow + sxi];
            if p != s.transparent { fb[drow + dx] = to_argb(p); }
            src_x += step_x;
        }
        src_y += step_y;
    }
    g_draw_calls += 1;
    g_pixels_drawn += (cw as i64) * (ch);
}

fn draw_full(fb: u32[:], t: Target, s: Slot, p: Params) {
    let x = p.x;
    let y = p.y;
    let scale_x: f32 = if p.scale_x > 0.0 { p.scale_x } else { 1.0 };
    let scale_y: f32 = if p.scale_y > 0.0 { p.scale_y } else { 1.0 };
    let alpha = if p.alpha >= 0 && p.alpha <= 255 { p.alpha } else { 255 };
    let mode = if p.blend_mode >= 0 && p.blend_mode <= 3 { p.blend_mode } else { 0 };
    if alpha <= 0 { return; }
    let center_x = p.center_x;
    let center_y = p.center_y;

    let simple = p.angle == 0.0 && !p.flip_x && !p.flip_y && alpha == 255 && mode == 0;
    if simple {
        let fast_x = x + center_x - ((center_x) * scale_x) as! i32;
        let fast_y = y + center_y - ((center_y) * scale_y) as! i32;
        if scale_x == 1.0 && scale_y == 1.0 {
            draw_fast(fb, t, s, fast_x, fast_y);
        } else {
            draw_scaled(fb, t, s, fast_x, fast_y, scale_x, scale_y);
        }
        return;
    }

    let cos_a = cos(p.angle);
    let sin_a = sin(p.angle);
    let fsx: f32 = scale_x * (if p.flip_x { -1.0 } else { 1.0 });
    let fsy: f32 = scale_y * (if p.flip_y { -1.0 } else { 1.0 });
    let m00: f32 = cos_a * fsx;
    let m01: f32 = -sin_a * fsy;
    let m10: f32 = sin_a * fsx;
    let m11: f32 = cos_a * fsy;

    // 4 隅を変換して描く範囲を決める (外側へ丸める)
    var fx0: f32 = 0.0;
    var fy0: f32 = 0.0;
    var fx1: f32 = 0.0;
    var fy1: f32 = 0.0;
    for i: i32 in 4 {
        let px = ((if (i & 1) != 0 { s.w } else { 0 }) - center_x) as f32;
        let py = ((if (i & 2) != 0 { s.h } else { 0 }) - center_y) as f32;
        let cx = px * m00 + py * m01;
        let cy = px * m10 + py * m11;
        if i == 0 || cx < fx0 { fx0 = cx; }
        if i == 0 || cx > fx1 { fx1 = cx; }
        if i == 0 || cy < fy0 { fy0 = cy; }
        if i == 0 || cy > fy1 { fy1 = cy; }
    }
    var min_x = (floor(fx0) as! i32) + center_x + x;
    var max_x = (ceil(fx1) as! i32) + center_x + x;
    var min_y = (floor(fy0) as! i32) + center_y + y;
    var max_y = (ceil(fy1) as! i32) + center_y + y;
    if min_x < 0 { min_x = 0; }
    if min_y < 0 { min_y = 0; }
    if max_x >= t.w { max_x = t.w - 1; }
    if max_y >= t.h { max_y = t.h - 1; }
    if min_x > max_x || min_y > max_y { return; }

    let det: f32 = m00 * m11 - m01 * m10;
    if det == 0.0 || !is_finite(det) { return; }
    let i00: f32 = m11 / det;
    let i01: f32 = -m01 / det;
    let i10: f32 = -m10 / det;
    let i11: f32 = m00 / det;
    let blend = alpha < 255 || mode != 0;

    var dy = min_y;
    while dy <= max_y {
        let drow = (dy as i64) * (t.w);
        let py = (dy - y - center_y) as f32;
        var dx = min_x;
        while dx <= max_x {
            let px = (dx - x - center_x) as f32;
            let sxi = floor(px * i00 + py * i01 + (center_x)) as! i32;
            let syi = floor(px * i10 + py * i11 + (center_y)) as! i32;
            if sxi >= 0 && sxi < s.w && syi >= 0 && syi < s.h {
                var pix = g_syl_pix[s.off + (syi as i64) * (s.w) + (sxi)];
                if pix != s.transparent {
                    if blend { pix = blend_mode(pix, to_565(fb[drow + dx]), alpha, mode); }
                    fb[drow + dx] = to_argb(pix);
                }
            }
            dx += 1;
        }
        dy += 1;
    }
    g_draw_calls += 1;
    g_pixels_drawn += ((max_x - min_x + 1) as i64) * ((max_y - min_y + 1));
}

fn draw_items(fb: u32[:], t: Target, q: const Item[:], n: i32) {
    for i in n {
        let id = q[i].sprite_id;
        if id >= 0 && id < SYL_SLOTS && g_syl.slots[id].used {
            draw_full(fb, t, g_syl.slots[id], q[i].params);
        }
    }
}

// フレームの末: ゲームが頼んだ分、そのあとキュー (確定を使うなら確定分) を描く。
// fb は幅 w、高さ h の画面。
fn flush(fb: u32[:], w: i32, h: i32) {
    let t = Target { w: w, h: h };
    if w < 1 || h < 1 || (w as i64) * (h) > fb.len { return; }
    if g_syl.pending_count > 0 {
        draw_items(fb, t, g_syl.pending[..], g_syl.pending_count);
        g_syl.pending_count = 0;
    }
    if g_syl.uses_present {
        draw_items(fb, t, g_syl.present[..], g_syl.present_count);
    } else {
        let n = g_syl.queue_count;
        sort_items(g_syl.queue[..], n);
        draw_items(fb, t, g_syl.queue[..], n);
        g_syl.queue_count = 0;
    }
}

// ---------------------------------------------------------------
// ステートの保存と復元。2 つの直列化イメージを続けて書く: Device 1 件と、詰めた画素。
// ---------------------------------------------------------------

fn save_into(out: u8[>..]&) {
    if g_syl.pix_garbage > 0 { compact(); }
    var dev: Device[>..] = [];
    dev.push(g_syl);
    to_bytes(dev, out);
    var pix: u16[>..] = [];
    pix.append(g_syl_pix[..g_syl.pix_used]);
    to_bytes(pix, out);
}

fn image_end(data: const u8[:], at: i64) -> i64, bool {
    if at >= data.len { return at, false; }
    let payload, prefix = parse_uleb(data[at..]);
    if prefix == 0 || payload < 0 || payload > data.len - at - prefix { return at, false; }
    return at + prefix + payload, true;
}

fn items_ok(q: const Item[:], n: i32, cap: i32) -> bool {
    if n < 0 || n > cap { return false; }
    for i in n { if q[i].sprite_id < 0 || q[i].sprite_id >= SYL_SLOTS { return false; } }
    return true;
}

// data を読んで中身が正しければ、apply のとき状態を置き換える。正しくなければ false で何も変えない。
fn load_from(data: const u8[:], apply: bool) -> bool {
    let end1, ok1 = image_end(data, 0);
    guard ok1 else { return false; }
    let end2, ok2 = image_end(data, end1);
    guard ok2 && end2 == data.len else { return false; }
    var dev, dev_ok = from_bytes<Device[>..]>(data[..end1]);
    if !dev_ok || dev.len != 1 { return false; }
    var pix, pix_ok = from_bytes<u16[>..]>(data[end1..end2]);
    guard pix_ok else { return false; }
    let d .= dev[0];
    if d.pix_used != pix.len || d.pix_garbage != 0 { return false; }
    if d.active < -1 || d.active >= SYL_SLOTS { return false; }
    for s in d.slots {
        if s.used {
            if s.w < 1 || s.w > SYL_MAX_DIM || s.h < 1 || s.h > SYL_MAX_DIM { return false; }
            if s.off < 0 || s.cap < (s.w as i64) * (s.h) || s.off + s.cap > pix.len { return false; }
        }
    }
    guard items_ok(d.queue[..], d.queue_count, SYL_SLOTS) && items_ok(d.present[..], d.present_count, SYL_SLOTS) &&
        items_ok(d.pending[..], d.pending_count, SYL_PENDING) else { return false; }
    if apply {
        g_syl = d;
        put_at(g_syl_pix, 0, pix[..]);
    }
    return true;
}
