// Olivia: ネイティブ 3D (N3D、$EB5000-$EB5FFF)。arcl_windows_x68k の native_3d_io.c と native_3d.c を
// 移したもの。ゲームはモデル (頂点と面) を RAM から取り込み、行列 (Q16.16) とカメラを設定して、
// モデルや画面座標のポリゴン・線を描画キューに積む。キューはフレームの末に、Z バッファ付きで
// 走査線ごとに塗る (Sylvia のスプライトより先、つまり奥)。
//
// レジスタの配置とコマンドは arcl の Olivia_Polygon_Engine_Spec.md と同じ。主なもの:
//   000 CMD (書くと実行)  002 STATUS (1 OK, 2 あふれ, 4 引数が悪い)  004 ARG_ADDR  008 ARG_COUNT
//   00A MODEL_ID  00C MAT_DST  00D MAT_SRC  00E-012 角度 X/Y/Z  014-01C 平行移動 (Q16.16)  020 SCALE (Q8.8)
//   022 投影中心 X  024 Y  026 焦点距離 (Q8.8)  028 描画矩形の幅  02A 高さ  02C NEAR  030 FAR
//   034-03A 光の向き (Q1.14) と環境光  03C 霧の色  03E 消去色  040 FLAGS (bit1 Z バッファ, bit3 線だけ)
//   042 全体の α  043 合成 (1 加算)  044 POLY_COUNT  048 PIXEL_COUNT  04C 描画矩形の X  04E Y
//   050 色の置き換え (FFFF はモデルの色)  054 FOG_NEAR  058 ARG_ADDR2  05C TIME_US  060 DEBUG
//   コマンド: 01 モデル取り込み 02 モデル解放 10-16 行列 17 投影 18 光 19 霧 20 点の変換
//             30 モデル 1 体 31 描画アイテムの列 32 画面座標のプリミティブ列 40 消去 41 確定 42 描く 43 時刻
//
// arcl との違い:
// - ゲームが書いた 42 (描く) は、その時点のフレームを覚えておき、フレームの末にまとめて描く。
// - 時刻 (TIME_US) はフレームごとに、そのフレームの実際の長さだけ進める (arcl は表示モードごとの
//   固定のフレームレート)。
// フレームバッファは ARGB なので、RGB565 との間は Sylvia と同じく変換する。

import std;
import math;
import os;
import .x68k_ram;
import .x68k_sylvia;
namespace n3d;

let N3D_BASE: u32 = 0xEB5000;
let N3D_SIZE: i64 = 4096;

let ::N3D_MAX_MODELS: i32 = 128;
let N3D_MAT_SLOTS: i32 = 16;
let MAX_POLY_VERTS: i32 = 8;
let MAX_MODEL_VERTS: i32 = 1024;
let MAX_MODEL_FACES: i32 = 1024;
let MAX_POLYS: i32 = 2048;
let MAX_PENDING: i32 = 4;
let POINT_MAX: i32 = 2048;
let ZBUF_W: i32 = 800;
let ZBUF_H: i32 = 600;
let ZMAX: u32 = 0xFFFFFF;
let SCREEN_LIMIT: i64 = 1048576;
let XFORM_CLAMP: i32 = 16000;
let FX_ONE: i32 = 65536;

let PF_ADD: u8 = 0x02;
let PF_WIRE: u8 = 0x04;
let PF_NOZTEST: u8 = 0x10;
let PF_NOZWRITE: u8 = 0x20;
let FF_EMISSIVE: u8 = 0x01;
let FF_ADD: u8 = 0x02;
let FF_WIRE: u8 = 0x04;
let DEBUG_WIRE: i32 = 1;
let DEBUG_BOUNDS: i32 = 2;

let REG_CMD: i64 = 0x000;
let REG_STATUS: i64 = 0x002;
let REG_ARG_ADDR: i64 = 0x004;
let REG_ARG_COUNT: i64 = 0x008;
let REG_MODEL_ID: i64 = 0x00A;
let REG_MAT_DST: i64 = 0x00C;
let REG_MAT_SRC: i64 = 0x00D;
let REG_ANGLE_X: i64 = 0x00E;
let REG_ANGLE_Y: i64 = 0x010;
let REG_ANGLE_Z: i64 = 0x012;
let REG_TX: i64 = 0x014;
let REG_TY: i64 = 0x018;
let REG_TZ: i64 = 0x01C;
let REG_SCALE: i64 = 0x020;
let REG_VP_CX: i64 = 0x022;
let REG_VP_CY: i64 = 0x024;
let REG_VP_DIST: i64 = 0x026;
let REG_VP_W: i64 = 0x028;
let REG_VP_H: i64 = 0x02A;
let REG_NEAR: i64 = 0x02C;
let REG_FAR: i64 = 0x030;
let REG_LIGHT_X: i64 = 0x034;
let REG_LIGHT_Y: i64 = 0x036;
let REG_LIGHT_Z: i64 = 0x038;
let REG_LIGHT_AMB: i64 = 0x03A;
let REG_FOG_COLOR: i64 = 0x03C;
let REG_CLEAR_COLOR: i64 = 0x03E;
let REG_FLAGS: i64 = 0x040;
let REG_GLOBAL_ALPHA: i64 = 0x042;
let REG_BLEND_MODE: i64 = 0x043;
let REG_POLY_COUNT: i64 = 0x044;
let REG_PIXEL_COUNT: i64 = 0x048;
let REG_VP_X: i64 = 0x04C;
let REG_VP_Y: i64 = 0x04E;
let REG_COLOR_MOD: i64 = 0x050;
let REG_FOG_NEAR: i64 = 0x054;
let REG_ARG_ADDR2: i64 = 0x058;
let REG_TIME_US: i64 = 0x05C;
let REG_DEBUG: i64 = 0x060;

let ST_OK: u16 = 0x0001;
let ST_OVERFLOW: u16 = 0x0002;
let ST_BADARG: u16 = 0x0004;

let PRIM_STRIDE: u32 = 24;
let PRIM_TYPE_LINE: u8 = 1;
let MODEL_MAGIC: u32 = 0x4E33444D; // 'N3DM'
let MODEL_HDR_SIZE: u32 = 16;
let MODEL_VERT_STRIDE: u32 = 6;
let MODEL_FACE_STRIDE: u32 = 18;
let ITEM_STRIDE: u32 = 28;
let POINT_IN_STRIDE: u32 = 12;
let POINT_OUT_STRIDE: u32 = 6;

struct Vertex {
    x: i32 = 0,
    y: i32 = 0,
    z: u32 = 0,
}

struct Poly {
    nv: i32 = 0,
    v: Vertex[MAX_POLY_VERTS] = [Vertex {}; MAX_POLY_VERTS],
    color: u16 = 0,
    flags: u8 = 0,
    alpha: u8 = 0,
}

struct Frame {
    vp_x: i32 = 0,
    vp_y: i32 = 0,
    vp_w: i32 = 0,
    vp_h: i32 = 0,
    do_clear: bool = false,
    z_enable: bool = true,
    clear_color: u16 = 0,
    count: i32 = 0,
}

struct Mat {
    m: i32[12] = [0; 12],
}

struct ModelVert {
    x: i16 = 0,
    y: i16 = 0,
    z: i16 = 0,
}

struct Face {
    nv: u8 = 0,
    fflags: u8 = 0,
    color: u16 = 0,
    nx: i16 = 0,
    ny: i16 = 0,
    nz: i16 = 0,
    idx: u16[4] = [0; 4],
}

// モデルのスロット。頂点は g_n3d_mverts の [vert_off, +nverts)、面は g_n3d_mfaces の [face_off, +nfaces)。
struct Model {
    used: bool = false,
    nverts: i32 = 0,
    nfaces: i32 = 0,
    radius: i16 = 0,
    flags: u16 = 0,
    vert_off: i64 = 0,
    face_off: i64 = 0,
}

// 機械の状態 (ステートに入る)。描くポリゴンの列とモデルの中身は別の配列に置く。
struct Device {
    regs: u8[N3D_SIZE] = [0; N3D_SIZE],
    queue_hdr: Frame = Frame {},
    present_hdr: Frame = Frame {},
    uses_present: bool = false,
    time_ns: u64 = 0,
    present_seq: u64 = 0,
    flushed_seq: u64 = 0,
    submitted: u64 = 0,
    displayed: u64 = 0,
    superseded: u64 = 0,
    mats: Mat[N3D_MAT_SLOTS] = [Mat {}; N3D_MAT_SLOTS],
    view_slot: i32 = 0,
    proj_cx: i32 = 128,
    proj_cy: i32 = 128,
    proj_dist: i32 = 256,
    proj_near: i32 = 65536,
    light: f64[3] = [0.0, 0.0, -1.0],
    ambient: i32 = 80,
    fog_color: u16 = 0,
    fog_near: i32 = 0,
    fog_far: i32 = 0,
    z_enable: bool = true,
    vp_x0: i32 = 0,
    vp_y0: i32 = 0,
    vp_x1: i32 = 0,
    vp_y1: i32 = 0,
    fb_w: i32 = 0,           // 最後に描いた画面の大きさ
    fb_h: i32 = 0,
    poly_count: u32 = 0,
    pixel_count: u32 = 0,
    models: Model[N3D_MAX_MODELS] = [Model {}; N3D_MAX_MODELS],
    mverts_used: i64 = 0,
    mfaces_used: i64 = 0,
    mverts_garbage: i64 = 0,
    mfaces_garbage: i64 = 0,
    pending_count: i32 = 0,  // ゲームが書いた「描く」の分 (フレームの末に描く)
}

var ::g_n3d = n3d::Device {};
var g_queue: Poly[MAX_POLYS] = [Poly {}; MAX_POLYS];
var g_present: Poly[MAX_POLYS] = [Poly {}; MAX_POLYS];
var g_pend_hdr: Frame[MAX_PENDING] = [Frame {}; MAX_PENDING];
var g_pend_polys: Poly[>..] = [];
var g_mverts: ModelVert[>..] = [];
var g_mfaces: Face[>..] = [];

// 状態ではないもの: Z バッファ、作業用の配列、時間の計測
var g_zbuf: u32[480000] = [0; 480000];
var g_sin: i32[4096] = [0; 4096];
var g_sin_ready = false;

struct XVert {
    cx: i32 = 0,
    cy: i32 = 0,
    cz: i32 = 0,
    sx: i32 = 0,
    sy: i32 = 0,
    iz: u32 = 0,
    visible: bool = false,
}
var g_xv: XVert[MAX_MODEL_VERTS] = [XVert {}; MAX_MODEL_VERTS];

struct CVert {
    x: i32 = 0,
    y: i32 = 0,
    z: i32 = 0,
}

// ホストの時計で測るもの (arcl の N3DPerfState の後半)。ステートには入れない。
struct Perf {
    update_fps: f64 = 0.0,
    emulated_fps: f64 = 0.0,
    last_interval_ms: f64 = 0.0,
    max_interval_ms: f64 = 0.0,
    raster_ms: f64 = 0.0,
    max_raster_ms: f64 = 0.0,
    window_us: u64 = 0,
    window_emu: u64 = 0,
    window_count: u64 = 0,
    last_update_us: u64 = 0,
}
var ::g_n3d_perf = n3d::Perf {};

// ---------------------------------------------------------------
// 整数の計算 (C の int32 と同じく 2 の補数で桁あふれさせる)
// ---------------------------------------------------------------

inline fn w32(v: i64) -> i32 { return v as! i32; }

inline fn fx_mul(a: i32, b: i32) -> i32 {
    return w32(((a as i64) * (b)) >> 16);
}

fn sin_init() {
    if g_sin_ready { return; }
    for i: i32 in 4096 {
        g_sin[i] = (sin(2.0 * 3.14159265358979323846 * (i) / 4096.0) * 65536.0) as! i32;
    }
    g_sin_ready = true;
}

inline fn fx_sin(a: u16) -> i32 { return g_sin[((a >> 4) & 4095) as i64]; }
inline fn fx_cos(a: u16) -> i32 { return fx_sin(a + 0x4000); }

inline fn fx_floor64(v: i64) -> i64 {
    return if v >= 0 { v >> 16 } else { -((-v + 0xFFFF) >> 16) };
}
inline fn fx_ceil64(v: i64) -> i64 { return -fx_floor64(-v); }

inline fn sat_screen(v: i64) -> i32 {
    if v < -SCREEN_LIMIT { return -SCREEN_LIMIT as i32; }
    if v > SCREEN_LIMIT { return SCREEN_LIMIT as i32; }
    return v as i32;
}

inline fn depth16_to_key(d: u16) -> u32 {
    let v: u32 = d;
    return (v << 8) | (v >> 8);
}

// ---------------------------------------------------------------
// レジスタとゲストの RAM
// ---------------------------------------------------------------

fn reg16(at: i64) -> u16 {
    return ((g_n3d.regs[at] as u16) << 8) | (g_n3d.regs[at + 1]);
}

fn reg32(at: i64) -> u32 {
    return ((g_n3d.regs[at] as u32) << 24) | ((g_n3d.regs[at + 1] as u32) << 16) | ((g_n3d.regs[at + 2] as u32) << 8) |
        (g_n3d.regs[at + 3]);
}

fn set_reg16(at: i64, v: u16) {
    g_n3d.regs[at] = (v >> 8) as u8;
    g_n3d.regs[at + 1] = (v & 0xFF) as u8;
}

fn set_reg32(at: i64, v: u32) {
    g_n3d.regs[at] = (v >> 24) as u8;
    g_n3d.regs[at + 1] = ((v >> 16) & 0xFF) as u8;
    g_n3d.regs[at + 2] = ((v >> 8) & 0xFF) as u8;
    g_n3d.regs[at + 3] = (v & 0xFF) as u8;
}

// 12 MB の RAM の中で、偶数番地から len バイト
fn guest_range_ok(addr: u32, len: i64) -> bool {
    if (addr & 1) != 0 || addr >= 0xC00000 { return false; }
    return (addr) + len <= 0xC00000;
}

inline fn rd8(a: u32) -> u8 { return g_x68k_ram[(a & 0xFFFFFF) as i64 % 12582912]; }
fn rd16(a: u32) -> u16 { return ((rd8(a) as u16) << 8) | (rd8(a + 1)); }
fn rd32(a: u32) -> u32 { return ((rd16(a) as u32) << 16) | (rd16(a + 2)); }
fn wr16(a: u32, v: u16) {
    let o = (a & 0xFFFFFF) as i64;
    if o + 1 >= 12582912 { return; }
    g_x68k_ram[o] = (v >> 8) as u8;
    g_x68k_ram[o + 1] = (v & 0xFF) as u8;
}

// ---------------------------------------------------------------
// 初期化
// ---------------------------------------------------------------

fn mat_ident(dst: i32) {
    if dst < 0 || dst >= N3D_MAT_SLOTS { return; }
    var m = Mat {};
    m.m[0] = FX_ONE;
    m.m[5] = FX_ONE;
    m.m[10] = FX_ONE;
    g_n3d.mats[dst] = m;
}

fn set_viewport(x0: i32, y0: i32, w: i32, h: i32) {
    var x = x0;
    var y = y0;
    var x1 = w32((x0 as i64) + (w));
    var y1 = w32((y0 as i64) + (h));
    if x < 0 { x = 0; }
    if y < 0 { y = 0; }
    if x1 > g_n3d.fb_w { x1 = g_n3d.fb_w; }
    if y1 > g_n3d.fb_h { y1 = g_n3d.fb_h; }
    g_n3d.vp_x0 = x;
    g_n3d.vp_y0 = y;
    g_n3d.vp_x1 = if x1 > x { x1 } else { x };
    g_n3d.vp_y1 = if y1 > y { y1 } else { y };
}

fn vec_norm(v: f64[3]&) {
    var l = sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]);
    if l < 1e-9 { l = 1.0; }
    v[0] /= l;
    v[1] /= l;
    v[2] /= l;
}

fn set_light(x: i16, y: i16, z: i16, ambient: u8) {
    var v: f64[3] = [(x) / 16384.0, (y) / 16384.0, (z) / 16384.0];
    if v[0] == 0.0 && v[1] == 0.0 && v[2] == 0.0 { v[2] = -1.0; }
    vec_norm(v);
    g_n3d.light = v;
    g_n3d.ambient = ambient;
}

fn set_projection(cx: i32, cy: i32, dist_q8: u16, near_q16: i32) {
    g_n3d.proj_cx = cx;
    g_n3d.proj_cy = cy;
    g_n3d.proj_dist = if dist_q8 != 0 { dist_q8 } else { 256 };
    g_n3d.proj_near = if near_q16 > 0 { near_q16 } else { 1 };
}

// 電源投入とリセット (arcl の Native3DIO_Init)。画面の大きさだけは引き継ぐ。
fn reset() {
    let fw = g_n3d.fb_w;
    let fh = g_n3d.fb_h;
    g_n3d = Device {};
    g_n3d.fb_w = fw;
    g_n3d.fb_h = fh;   // 使っている長さは 0 になる。配列は縮めない (syl::put_at)
    g_n3d_perf = Perf {};
    set_reg16(REG_VP_W, 256);
    set_reg16(REG_VP_H, 256);
    set_reg16(REG_COLOR_MOD, 0xFFFF);
    set_reg16(REG_FLAGS, 0x02);
    sin_init();
    for i in N3D_MAT_SLOTS { mat_ident(i); }
    set_light(0, -11585, -11585, 80);
    if fw > 0 && fh > 0 { set_viewport(0, 0, fw, fh); }
}

// フレームの頭: N3D の時刻を 1 フレーム分 (ns) 進める
fn tick(frame_ns: u64) {
    g_n3d.time_ns += frame_ns;
}

// ---------------------------------------------------------------
// モデル
// ---------------------------------------------------------------

fn model_exists(id: i32) -> bool {
    return id >= 0 && id < N3D_MAX_MODELS && g_n3d.models[id].used;
}

fn model_free(id: i32) {
    if id < 0 || id >= N3D_MAX_MODELS { return; }
    let m .= g_n3d.models[id];
    if m.used {
        g_n3d.mverts_garbage += m.nverts;
        g_n3d.mfaces_garbage += m.nfaces;
    }
    g_n3d.models[id] = Model {};
}

fn compact_models() {
    var verts: ModelVert[>..] = [];
    var faces: Face[>..] = [];
    for i in N3D_MAX_MODELS {
        let m .= g_n3d.models[i];
        if m.used {
            let vo = verts.len;
            let fo = faces.len;
            verts.append(g_mverts[m.vert_off..m.vert_off + m.nverts]);
            faces.append(g_mfaces[m.face_off..m.face_off + m.nfaces]);
            m.vert_off = vo;
            m.face_off = fo;
        }
    }
    syl::put_at(g_mverts, 0, verts[..]);
    syl::put_at(g_mfaces, 0, faces[..]);
    g_n3d.mverts_used = verts.len;
    g_n3d.mfaces_used = faces.len;
    g_n3d.mverts_garbage = 0;
    g_n3d.mfaces_garbage = 0;
}

// 頂点番号が範囲外の面、3-4 角形でない面があれば 0
fn model_set(id: i32, verts: const ModelVert[:], faces: const Face[:], radius: i16, flags: u16) -> bool {
    if id < 0 || id >= N3D_MAX_MODELS || verts.len <= 0 || faces.len <= 0 { return false; }
    if verts.len > MAX_MODEL_VERTS || faces.len > MAX_MODEL_FACES { return false; }
    for f in faces {
        if f.nv < 3 || f.nv > 4 { return false; }
        for j in f.nv { if f.idx[j] >= verts.len { return false; } }
    }
    model_free(id);
    if (g_n3d.mverts_garbage > 0 && g_n3d.mverts_garbage * 2 > g_n3d.mverts_used) ||
        (g_n3d.mfaces_garbage > 0 && g_n3d.mfaces_garbage * 2 > g_n3d.mfaces_used) {
        compact_models();
    }
    let vo = g_n3d.mverts_used;
    let fo = g_n3d.mfaces_used;
    syl::put_at(g_mverts, vo, verts);
    syl::put_at(g_mfaces, fo, faces);
    g_n3d.mverts_used = vo + verts.len;
    g_n3d.mfaces_used = fo + faces.len;
    g_n3d.models[id] = Model { used: true, nverts: verts.len as i32, nfaces: faces.len as i32, radius: radius,
        flags: flags, vert_off: vo, face_off: fo };
    return true;
}

// ---------------------------------------------------------------
// 行列
// ---------------------------------------------------------------

fn mat_ok(i: i32) -> bool { return i >= 0 && i < N3D_MAT_SLOTS; }

// a ∘ b (b を先に適用)
fn mat_compose(a: const i32[:], b: const i32[:]) -> Mat {
    var r = Mat {};
    for i: i64 in 3 {
        let a0 = a[i * 4];
        let a1 = a[i * 4 + 1];
        let a2 = a[i * 4 + 2];
        r.m[i * 4] = w32((fx_mul(a0, b[0]) as i64) + fx_mul(a1, b[4]) + fx_mul(a2, b[8]));
        r.m[i * 4 + 1] = w32((fx_mul(a0, b[1]) as i64) + fx_mul(a1, b[5]) + fx_mul(a2, b[9]));
        r.m[i * 4 + 2] = w32((fx_mul(a0, b[2]) as i64) + fx_mul(a1, b[6]) + fx_mul(a2, b[10]));
        r.m[i * 4 + 3] = w32((fx_mul(a0, b[3]) as i64) + fx_mul(a1, b[7]) + fx_mul(a2, b[11]) + a[i * 4 + 3]);
    }
    return r;
}

fn make_trs(rx: u16, ry: u16, rz: u16, tx: i32, ty: i32, tz: i32, scale_q8: u16) -> Mat {
    sin_init();
    let sx = fx_sin(rx);
    let cx = fx_cos(rx);
    let sy = fx_sin(ry);
    let cy = fx_cos(ry);
    let sz = fx_sin(rz);
    let cz = fx_cos(rz);
    let s: i32 = (if scale_q8 != 0 { scale_q8 as i32 } else { 256 }) << 8;
    var d = Mat {};
    d.m[0] = fx_mul(cz, cy);
    d.m[1] = w32((fx_mul(fx_mul(cz, sy), sx) as i64) - fx_mul(sz, cx));
    d.m[2] = w32((fx_mul(fx_mul(cz, sy), cx) as i64) + fx_mul(sz, sx));
    d.m[3] = tx;
    d.m[4] = fx_mul(sz, cy);
    d.m[5] = w32((fx_mul(fx_mul(sz, sy), sx) as i64) + fx_mul(cz, cx));
    d.m[6] = w32((fx_mul(fx_mul(sz, sy), cx) as i64) - fx_mul(cz, sx));
    d.m[7] = ty;
    d.m[8] = w32(-(sy as i64));
    d.m[9] = fx_mul(cy, sx);
    d.m[10] = fx_mul(cy, cx);
    d.m[11] = tz;
    if s != FX_ONE {
        for i: i64 in 3 {
            for j: i64 in 3 { d.m[i * 4 + j] = fx_mul(d.m[i * 4 + j], s); }
        }
    }
    return d;
}

fn mat_lookat(dst: i32, v: const i32[:]) {
    if !mat_ok(dst) { return; }
    var eye: f64[3] = [0.0; 3];
    var at: f64[3] = [0.0; 3];
    var up: f64[3] = [0.0; 3];
    for i: i64 in 3 {
        eye[i] = (v[i]) / 65536.0;
        at[i] = (v[3 + i]) / 65536.0;
        up[i] = (v[6 + i]) / 65536.0;
    }
    var f: f64[3] = [at[0] - eye[0], at[1] - eye[1], at[2] - eye[2]];
    vec_norm(f);
    var r: f64[3] = [up[1] * f[2] - up[2] * f[1], up[2] * f[0] - up[0] * f[2], up[0] * f[1] - up[1] * f[0]];
    vec_norm(r);
    let u: f64[3] = [f[1] * r[2] - f[2] * r[1], f[2] * r[0] - f[0] * r[2], f[0] * r[1] - f[1] * r[0]];
    let d .= g_n3d.mats[dst];
    d.m[0] = (r[0] * 65536.0) as! i32;
    d.m[1] = (r[1] * 65536.0) as! i32;
    d.m[2] = (r[2] * 65536.0) as! i32;
    d.m[3] = (-(r[0] * eye[0] + r[1] * eye[1] + r[2] * eye[2]) * 65536.0) as! i32;
    d.m[4] = (u[0] * 65536.0) as! i32;
    d.m[5] = (u[1] * 65536.0) as! i32;
    d.m[6] = (u[2] * 65536.0) as! i32;
    d.m[7] = (-(u[0] * eye[0] + u[1] * eye[1] + u[2] * eye[2]) * 65536.0) as! i32;
    d.m[8] = (f[0] * 65536.0) as! i32;
    d.m[9] = (f[1] * 65536.0) as! i32;
    d.m[10] = (f[2] * 65536.0) as! i32;
    d.m[11] = (-(f[0] * eye[0] + f[1] * eye[1] + f[2] * eye[2]) * 65536.0) as! i32;
}

// ---------------------------------------------------------------
// 変換と投影
// ---------------------------------------------------------------

fn xform_axis(r: const i32[:], at: i64, vx: i32, vy: i32, vz: i32) -> i32 {
    var v: i64 = (r[at] as i64) * vx + (r[at + 1] as i64) * vy + (r[at + 2] as i64) * vz;
    v += r[at + 3];
    if v > 2147483647 { v = 2147483647; }
    if v < -2147483647 { v = -2147483647; }
    return v as i32;
}

fn depth_key(cz: i32) -> u32 {
    if cz <= g_n3d.proj_near { return ZMAX; }
    var k: i64 = ((ZMAX as i64) * (g_n3d.proj_near)) / (cz);
    if k < 1 { k = 1; }
    return k as! u32;
}

fn project(cx: i32, cy: i32, cz: i32) -> i32, i32 {
    let den = (cz as i64) * 256;
    let sx = sat_screen((g_n3d.proj_cx) + ((cx as i64) * (g_n3d.proj_dist)) / den);
    let sy = sat_screen((g_n3d.proj_cy) + ((cy as i64) * (g_n3d.proj_dist)) / den);
    return sx, sy;
}

fn shade_color(c: u16, lum: i32) -> u16 {
    let r = (((c >> 11) & 31)) * lum / 255;
    let g = (((c >> 5) & 63)) * lum / 255;
    let b = ((c & 31)) * lum / 255;
    return ((r << 11) | (g << 5) | b) as u16;
}

fn fog_mix(c: u16, f: i32) -> u16 {
    let fc = g_n3d.fog_color;
    let r = ((((c >> 11) & 31)) * (255 - f) + (((fc >> 11) & 31)) * f) / 255;
    let g = ((((c >> 5) & 63)) * (255 - f) + (((fc >> 5) & 63)) * f) / 255;
    let b = (((c & 31)) * (255 - f) + ((fc & 31)) * f) / 255;
    return ((r << 11) | (g << 5) | b) as u16;
}

fn clip_near(src: const CVert[:], n: i32, out: CVert[:]) -> i32 {
    let near = g_n3d.proj_near;
    var m: i32 = 0;
    for i: i32 in n {
        let a = src[i];
        let b = src[(i + 1) % n];
        let ain = a.z >= near;
        let bin = b.z >= near;
        if ain {
            out[m] = a;
            m += 1;
        }
        if ain != bin {
            let dz = (b.z as i64) - a.z;
            if dz == 0 { continue; }
            let t = (((near as i64) - a.z) << 16) / dz;
            out[m] = CVert { x: w32((a.x) + ((((b.x as i64) - a.x) * t) >> 16)),
                y: w32((a.y) + ((((b.y as i64) - a.y) * t) >> 16)), z: near };
            m += 1;
        }
        if m >= MAX_POLY_VERTS { break; }
    }
    return m;
}

fn view_point(view: const i32[:], wx: i32, wy: i32, wz: i32) -> CVert {
    return CVert {
        x: w32((fx_mul(view[0], wx) as i64) + fx_mul(view[1], wy) + fx_mul(view[2], wz) + view[3]),
        y: w32((fx_mul(view[4], wx) as i64) + fx_mul(view[5], wy) + fx_mul(view[6], wz) + view[7]),
        z: w32((fx_mul(view[8], wx) as i64) + fx_mul(view[9], wy) + fx_mul(view[10], wz) + view[11]),
    };
}

// モデルを包む箱の 12 辺を線にする (DEBUG bit1)
fn build_bounds(id: i32, mm: const i32[:], out: Poly[:], at: i32, cap: i32) -> i32 {
    if !model_exists(id) || cap <= 0 { return 0; }
    let s = g_n3d.models[id];
    let view = g_n3d.mats[g_n3d.view_slot].m;
    let near = g_n3d.proj_near;
    let v0 = g_mverts[s.vert_off];
    var lo: i32[3] = [v0.x, v0.y, v0.z];
    var hi: i32[3] = [v0.x, v0.y, v0.z];
    for i in 1..s.nverts as i64 {
        let mv = g_mverts[s.vert_off + i];
        let v: i32[3] = [mv.x, mv.y, mv.z];
        for j in 3 {
            if v[j] < lo[j] { lo[j] = v[j]; }
            if v[j] > hi[j] { hi[j] = v[j]; }
        }
    }
    var corners: CVert[8] = [CVert {}; 8];
    for i: i32 in 8 {
        let x = if (i & 1) != 0 { hi[0] } else { lo[0] };
        let y = if (i & 2) != 0 { hi[1] } else { lo[1] };
        let z = if (i & 4) != 0 { hi[2] } else { lo[2] };
        let wx = xform_axis(mm, 0, x, y, z);
        let wy = xform_axis(mm, 4, x, y, z);
        let wz = xform_axis(mm, 8, x, y, z);
        corners[i] = view_point(view[..], wx, wy, wz);
    }
    var n: i32 = 0;
    for i: i32 in 8 {
        var axis: i32 = 1;
        while axis <= 4 {
            if (i & axis) == 0 && n < cap {
                var a = corners[i];
                var b = corners[i | axis];
                if !(a.z < near && b.z < near) {
                    if a.z < near || b.z < near {
                        let a_near = a.z < near;
                        let nr = if a_near { a } else { b };
                        let fr = if a_near { b } else { a };
                        let t = ((near as f64) - (nr.z)) / ((fr.z as f64) - (nr.z));
                        var c = nr;
                        c.x = w32((c.x as i64) + ((((fr.x as f64) - (nr.x)) * t) as! i32));
                        c.y = w32((c.y as i64) + ((((fr.y as f64) - (nr.y)) * t) as! i32));
                        c.z = near;
                        if a_near { a = c; } else { b = c; }
                    }
                    var p = Poly { nv: 2, color: 0x07FF, alpha: 255, flags: PF_WIRE | PF_NOZTEST | PF_NOZWRITE, .. };
                    let ax, ay = project(a.x, a.y, a.z);
                    let bx, by = project(b.x, b.y, b.z);
                    p.v[0].x = ax;
                    p.v[0].y = ay;
                    p.v[1].x = bx;
                    p.v[1].y = by;
                    out[at + n] = p;
                    n += 1;
                }
            }
            axis <<= 1;
        }
    }
    return n;
}

// モデル 1 体をポリゴンにして out[at..] に置く。置いた数を返す。
fn build_model_polys(id: i32, mm: const i32[:], color_mod: u16, alpha: u8, flags: u8, out: Poly[:], at: i32, out_max: i32) -> i32 {
    if !model_exists(id) || out_max <= 0 { return 0; }
    let s = g_n3d.models[id];
    let mv = mat_compose(g_n3d.mats[g_n3d.view_slot].m[..], mm);
    let near = g_n3d.proj_near;
    for i in s.nverts as i64 {
        let v = g_mverts[s.vert_off + i];
        let x .= g_xv[i];
        x.cx = xform_axis(mv.m[..], 0, v.x, v.y, v.z);
        x.cy = xform_axis(mv.m[..], 4, v.x, v.y, v.z);
        x.cz = xform_axis(mv.m[..], 8, v.x, v.y, v.z);
        if x.cz < near {
            x.visible = false;
            x.sx = 0;
            x.sy = 0;
            x.iz = 0;
            continue;
        }
        x.visible = true;
        let sx, sy = project(x.cx, x.cy, x.cz);
        x.sx = sx;
        x.sy = sy;
        x.iz = depth_key(x.cz);
    }
    var n: i32 = 0;
    var cv: CVert[MAX_POLY_VERTS] = [CVert {}; MAX_POLY_VERTS];
    var src: CVert[MAX_POLY_VERTS] = [CVert {}; MAX_POLY_VERTS];
    var fi: i64 = 0;
    while fi < s.nfaces && n < out_max {
        let f = g_mfaces[s.face_off + fi];
        fi += 1;
        let fnv: i32 = f.nv;
        var nvis: i32 = 0;
        for k in fnv { if g_xv[f.idx[k]].visible { nvis += 1; } }
        if nvis == 0 { continue; }
        var nv: i32 = 0;
        if nvis == fnv {
            nv = fnv;
            for k in nv {
                let x = g_xv[f.idx[k]];
                cv[k] = CVert { x: x.cx, y: x.cy, z: x.cz };
            }
        } else {
            for k in fnv {
                let x = g_xv[f.idx[k]];
                src[k] = CVert { x: x.cx, y: x.cy, z: x.cz };
            }
            nv = clip_near(src[..], fnv, cv[..]);
            if nv < 3 { continue; }
        }
        if nv > MAX_POLY_VERTS { nv = MAX_POLY_VERTS; }
        var p = Poly { nv: nv, .. };
        var zsum: i32 = 0;
        for k in nv {
            let px, py = project(cv[k].x, cv[k].y, cv[k].z);
            p.v[k].x = px;
            p.v[k].y = py;
            p.v[k].z = depth_key(cv[k].z);
            zsum = w32((zsum as i64) + (cv[k].z >> 8));
        }
        var area2: i64 = 0;
        for k in nv {
            let a = p.v[k];
            let b = p.v[(k + 1) % (nv as i64)];
            area2 += (a.x as i64) * (b.y) - (b.x as i64) * (a.y);
        }
        if area2 == 0 { continue; }
        if (flags & PF_WIRE) == 0 && (s.flags & 1) == 0 && area2 > 0 { continue; }
        var lum: i32 = 0;
        if (f.fflags & FF_EMISSIVE) != 0 {
            lum = 255;
        } else {
            var nx: f64 = 0.0;
            var ny: f64 = 0.0;
            var nz: f64 = 0.0;
            for kk in nv {
                let a = cv[kk];
                let b = cv[(kk + 1) % (nv as i64)];
                nx += ((a.y as f64) - (b.y)) * ((a.z as f64) + (b.z));
                ny += ((a.z as f64) - (b.z)) * ((a.x as f64) + (b.x));
                nz += ((a.x as f64) - (b.x)) * ((a.y as f64) + (b.y));
            }
            let nl = sqrt(nx * nx + ny * ny + nz * nz);
            if nl < 1e-9 {
                lum = g_n3d.ambient;
            } else {
                nx /= nl;
                ny /= nl;
                nz /= nl;
                if nx * (cv[0].x) + ny * (cv[0].y) + nz * (cv[0].z) > 0.0 {
                    nx = -nx;
                    ny = -ny;
                    nz = -nz;
                }
                var d = -(nx * g_n3d.light[0] + ny * g_n3d.light[1] + nz * g_n3d.light[2]);
                if d < 0.0 { d = 0.0; }
                lum = g_n3d.ambient + (((255 - g_n3d.ambient)) * d) as! i32;
                if lum > 255 { lum = 255; }
            }
        }
        var col: u16 = if color_mod == 0xFFFF { f.color } else { color_mod };
        if lum != 255 { col = shade_color(col, lum); }
        if g_n3d.fog_far > g_n3d.fog_near {
            let zavg: i32 = if nv > 0 { w32(((zsum / nv) as i64) * 256) } else { 0 };
            if zavg > g_n3d.fog_near {
                var t: i64 = ((w32((zavg as i64) - g_n3d.fog_near) as i64) * 255) / (w32((g_n3d.fog_far as i64) - g_n3d.fog_near));
                if t > 255 { t = 255; }
                if t > 0 { col = fog_mix(col, t as i32); }
            }
        }
        p.color = col;
        p.alpha = alpha;
        p.flags = flags | (if (f.fflags & FF_ADD) != 0 { PF_ADD } else { 0 }) | (if (f.fflags & FF_WIRE) != 0 { PF_WIRE } else { 0 });
        if (p.flags & PF_ADD) != 0 || alpha < 255 { p.flags |= PF_NOZWRITE; }
        out[at + n] = p;
        n += 1;
    }
    return n;
}

// ---------------------------------------------------------------
// ラスタライズ (native_3d.c)
// ---------------------------------------------------------------

fn blend(src: u16, dst: u16, alpha: i32, add: bool) -> u16 {
    if !add && alpha >= 255 { return src; }
    if alpha <= 0 { return dst; }
    let sr = ((src >> 11) & 31) as i32;
    let sg = ((src >> 5) & 63) as i32;
    let sb = (src & 31) as i32;
    let dr = ((dst >> 11) & 31) as i32;
    let dg = ((dst >> 5) & 63) as i32;
    let db = (dst & 31) as i32;
    var r: i32 = 0;
    var g: i32 = 0;
    var b: i32 = 0;
    if add {
        r = min(dr + sr * alpha / 255, 31);
        g = min(dg + sg * alpha / 255, 63);
        b = min(db + sb * alpha / 255, 31);
    } else {
        r = (sr * alpha + dr * (255 - alpha)) / 255;
        g = (sg * alpha + dg * (255 - alpha)) / 255;
        b = (sb * alpha + db * (255 - alpha)) / 255;
    }
    return ((r << 11) | (g << 5) | b) as u16;
}

struct Target {
    w: i32 = 0,
    h: i32 = 0,
}

fn clear_z() {
    if g_n3d.vp_x0 >= ZBUF_W { return; }
    var w = g_n3d.vp_x1 - g_n3d.vp_x0;
    if g_n3d.vp_x0 + w > ZBUF_W { w = ZBUF_W - g_n3d.vp_x0; }
    if w <= 0 { return; }
    var y = g_n3d.vp_y0;
    while y < g_n3d.vp_y1 && y < ZBUF_H {
        let at = (y as i64) * (ZBUF_W) + (g_n3d.vp_x0);
        fill(g_zbuf[at..at + w], 0);
        y += 1;
    }
}

fn clear_rect(fb: u32[:], t: Target, color: u16) {
    let c = syl::to_argb(color);
    for y in g_n3d.vp_y0..g_n3d.vp_y1 {
        let row = (y as i64) * (t.w);
        fill(fb[row + g_n3d.vp_x0..row + g_n3d.vp_x1], c);
    }
    if g_n3d.z_enable { clear_z(); }
}

fn fill_span(fb: u32[:], t: Target, y: i32, xl_fx: i64, xr_fx: i64, izl: u32, izr: u32, color: u16, alpha: i32, add: bool, flags: u8) {
    let dx_fx = xr_fx - xl_fx;
    if dx_fx <= 0 { return; }
    var x0 = fx_ceil64(xl_fx - 0x8000);
    var x1 = fx_ceil64(xr_fx - 0x8000);
    if x0 < g_n3d.vp_x0 { x0 = g_n3d.vp_x0; }
    if x1 > g_n3d.vp_x1 { x1 = g_n3d.vp_x1; }
    if x0 >= x1 { return; }
    let diz: i64 = (izr as i64) - (izl);
    let off_fx = (x0 << 16) + 0x8000 - xl_fx;
    let num = diz * off_fx;
    var iz_fx: i64 = ((izl as i64) << 16) + (num / dx_fx) * 65536 + ((num % dx_fx) * 65536) / dx_fx;
    let diz_fx: i64 = (diz * 4294967296) / dx_fx;
    let ztest = g_n3d.z_enable && (flags & PF_NOZTEST) == 0 && y < ZBUF_H;
    let zwrite = ztest && (flags & PF_NOZWRITE) == 0;
    let row = (y as i64) * (t.w);
    let n = x1 - x0;
    g_n3d.pixel_count = g_n3d.pixel_count + (n as! u32);
    let solid = !add && alpha >= 255;
    let argb = syl::to_argb(color);
    if !ztest {
        if solid {
            fill(fb[row + x0..row + x1], argb);
        } else {
            for x in x0..x1 { fb[row + x] = syl::to_argb(blend(color, syl::to_565(fb[row + x]), alpha, add)); }
        }
        return;
    }
    let zrow = (y as i64) * (ZBUF_W);
    for x in x0..x1 {
        let v = iz_fx >> 16;
        let iz: u32 = if v < 0 { 0 } else if v > (ZMAX) { ZMAX } else { v as u32 };
        if iz > g_zbuf[zrow + x] {
            fb[row + x] = if solid { argb } else { syl::to_argb(blend(color, syl::to_565(fb[row + x]), alpha, add)) };
            if zwrite { g_zbuf[zrow + x] = iz; }
        }
        iz_fx += diz_fx;
    }
}

fn draw_line(fb: u32[:], t: Target, x0_in: i32, y0_in: i32, x1_in: i32, y1_in: i32, color: u16, alpha: u8, flags: u8) {
    let add = (flags & PF_ADD) != 0;
    let vx0 = g_n3d.vp_x0;
    let vy0 = g_n3d.vp_y0;
    let vx1 = g_n3d.vp_x1;
    let vy1 = g_n3d.vp_y1;
    if vx1 <= vx0 || vy1 <= vy0 { return; }
    let ax = x0_in as f64;
    let ay = y0_in as f64;
    let vx = (x1_in as f64) - (x0_in);
    let vy = (y1_in as f64) - (y0_in);
    let pp: f64[4] = [-vx, vx, -vy, vy];
    let qq: f64[4] = [ax - (vx0), ((vx1 - 1)) - ax, ay - (vy0), ((vy1 - 1)) - ay];
    var t0: f64 = 0.0;
    var t1: f64 = 1.0;
    for k in 4 {
        if pp[k] == 0.0 {
            if qq[k] < 0.0 { return; }
        } else {
            let tt = qq[k] / pp[k];
            if pp[k] < 0.0 {
                if tt > t0 { t0 = tt; }
            } else if tt < t1 {
                t1 = tt;
            }
            if t0 > t1 { return; }
        }
    }
    var x0 = (ax + t0 * vx) as! i32;
    var y0 = (ay + t0 * vy) as! i32;
    let x1 = (ax + t1 * vx) as! i32;
    let y1 = (ay + t1 * vy) as! i32;
    let dx = abs(x1 - x0);
    let dy = -abs(y1 - y0);
    let sx: i32 = if x0 < x1 { 1 } else { -1 };
    let sy: i32 = if y0 < y1 { 1 } else { -1 };
    var err = dx + dy;
    loop {
        if x0 >= vx0 && x0 < vx1 && y0 >= vy0 && y0 < vy1 {
            let at = (y0 as i64) * (t.w) + (x0);
            fb[at] = syl::to_argb(blend(color, syl::to_565(fb[at]), alpha, add));
            g_n3d.pixel_count = g_n3d.pixel_count + 1;
        }
        if x0 == x1 && y0 == y1 { break; }
        let e2 = err * 2;
        if e2 >= dy {
            err += dy;
            x0 += sx;
        }
        if e2 <= dx {
            err += dx;
            y0 += sy;
        }
    }
}

fn draw_poly(fb: u32[:], t: Target, p: Poly) {
    if p.nv < 2 || p.nv > MAX_POLY_VERTS { return; }
    let add = (p.flags & PF_ADD) != 0;
    let alpha: i32 = p.alpha;
    if alpha <= 0 { return; }
    if (p.flags & PF_WIRE) != 0 {
        for i in p.nv {
            let a = p.v[i];
            let b = p.v[(i + 1) % (p.nv as i64)];
            draw_line(fb, t, a.x, a.y, b.x, b.y, p.color, p.alpha, p.flags);
        }
        g_n3d.poly_count = g_n3d.poly_count + 1;
        return;
    }
    if p.nv < 3 { return; }
    var vx: i32[MAX_POLY_VERTS] = [0; MAX_POLY_VERTS];
    var vy: i32[MAX_POLY_VERTS] = [0; MAX_POLY_VERTS];
    var vz: u32[MAX_POLY_VERTS] = [0; MAX_POLY_VERTS];
    let nv = p.nv as i64;
    for i in nv {
        vx[i] = sat_screen(p.v[i].x);
        vy[i] = sat_screen(p.v[i].y);
        vz[i] = if p.v[i].z > ZMAX { ZMAX } else { p.v[i].z };
    }
    var ymin = vy[0];
    var ymax = vy[0];
    for i in 1..nv {
        if vy[i] < ymin { ymin = vy[i]; }
        if vy[i] > ymax { ymax = vy[i]; }
    }
    if ymin < g_n3d.vp_y0 { ymin = g_n3d.vp_y0; }
    if ymax > g_n3d.vp_y1 { ymax = g_n3d.vp_y1; }
    if ymin >= ymax { return; }
    for y in ymin..ymax {
        var xl: i64 = 9223372036854775807;
        var xr: i64 = -9223372036854775807 - 1;
        var izl: u32 = 0;
        var izr: u32 = 0;
        for i in nv {
            let j = (i + 1) % nv;
            if vy[i] == vy[j] { continue; }
            let ta = if vy[i] < vy[j] { i } else { j };
            let tb = if vy[i] < vy[j] { j } else { i };
            if y < vy[ta] || y >= vy[tb] { continue; }
            let num2: i64 = 2 * ((y as i64) - vy[ta]) + 1;
            let den2: i64 = 2 * ((vy[tb] as i64) - vy[ta]);
            let x: i64 = ((vx[ta] as i64) << 16) + (((vx[tb] as i64) - vx[ta]) * num2 * 65536) / den2;
            let iz = ((vz[ta]) + (((vz[tb] as i64) - (vz[ta])) * num2) / den2) as! u32;
            if x < xl {
                xl = x;
                izl = iz;
            }
            if x > xr {
                xr = x;
                izr = iz;
            }
        }
        if xl == 9223372036854775807 { continue; }
        fill_span(fb, t, y, xl, xr, izl, izr, p.color, alpha, add, p.flags);
    }
    g_n3d.poly_count = g_n3d.poly_count + 1;
}

fn draw_frame(fb: u32[:], t: Target, f: Frame, polys: const Poly[:]) {
    if !f.do_clear && f.count == 0 { return; }
    if f.vp_w > 0 && f.vp_h > 0 { set_viewport(f.vp_x, f.vp_y, f.vp_w, f.vp_h); }
    g_n3d.z_enable = f.z_enable;
    g_n3d.poly_count = 0;
    g_n3d.pixel_count = 0;
    if f.do_clear {
        clear_rect(fb, t, f.clear_color);
    } else if f.z_enable {
        clear_z();
    }
    for i in f.count {
        if (polys[i].flags & PF_NOZWRITE) == 0 || polys[i].nv != 2 { draw_poly(fb, t, polys[i]); }
    }
    // 箱の線はあとから描くモデルに隠れないように最後に
    for i in f.count {
        if (polys[i].flags & PF_NOZWRITE) != 0 && polys[i].nv == 2 { draw_poly(fb, t, polys[i]); }
    }
    set_reg32(REG_POLY_COUNT, g_n3d.poly_count);
    set_reg32(REG_PIXEL_COUNT, g_n3d.pixel_count);
}

// ---------------------------------------------------------------
// コマンド
// ---------------------------------------------------------------

fn queue_room() -> i32 { return MAX_POLYS - g_n3d.queue_hdr.count; }

fn cmd_draw_prims() {
    let addr = reg32(REG_ARG_ADDR);
    let count: u32 = reg16(REG_ARG_COUNT);
    if count == 0 { return; }
    if addr >= 0xC00000 || (addr & 1) != 0 || (addr) + (count as i64) * (PRIM_STRIDE) > 0xC00000 {
        set_reg16(REG_STATUS, ST_BADARG);
        return;
    }
    for i in count {
        let base = addr + (i) * PRIM_STRIDE;
        if g_n3d.queue_hdr.count >= MAX_POLYS {
            set_reg16(REG_STATUS, ST_OVERFLOW);
            return;
        }
        let ty = rd8(base);
        let nv = rd8(base + 1);
        var flags = rd8(base + 4);
        let alpha = rd8(base + 5);
        if nv < 2 || nv > 4 { continue; }
        if ty == PRIM_TYPE_LINE { flags |= PF_WIRE; }
        var p = Poly { nv: nv, color: rd16(base + 2), flags: flags, alpha: alpha, .. };
        let depth = rd16(base + 6);
        if depth == 0 { p.flags |= PF_NOZTEST; }
        for k: u32 in nv {
            p.v[k].x = (rd16(base + 8 + k * 2) as! i16);
            p.v[k].y = (rd16(base + 16 + k * 2) as! i16);
            p.v[k].z = depth16_to_key(depth);
        }
        g_queue[g_n3d.queue_hdr.count] = p;
        g_n3d.queue_hdr.count += 1;
    }
    set_reg16(REG_STATUS, ST_OK);
}

fn cmd_model_upload() {
    let addr = reg32(REG_ARG_ADDR);
    let id: i32 = g_n3d.regs[REG_MODEL_ID];
    if !guest_range_ok(addr, MODEL_HDR_SIZE) || rd32(addr) != MODEL_MAGIC {
        set_reg16(REG_STATUS, ST_BADARG);
        return;
    }
    let nverts: i32 = rd16(addr + 4);
    let nfaces: i32 = rd16(addr + 6);
    let radius = rd16(addr + 8) as! i16;
    let flags = rd16(addr + 10);
    if nverts <= 0 || nverts > MAX_MODEL_VERTS || nfaces <= 0 || nfaces > MAX_MODEL_FACES {
        set_reg16(REG_STATUS, ST_BADARG);
        return;
    }
    let vbase = addr + MODEL_HDR_SIZE;
    let fbase = vbase + (nverts as u32) * MODEL_VERT_STRIDE;
    if !guest_range_ok(addr, (MODEL_HDR_SIZE) + (nverts as i64) * (MODEL_VERT_STRIDE) +
        (nfaces as i64) * (MODEL_FACE_STRIDE)) {
        set_reg16(REG_STATUS, ST_BADARG);
        return;
    }
    var verts: ModelVert[>..] = [];
    for i: u32 in nverts as u32 {
        let o = vbase + i * MODEL_VERT_STRIDE;
        verts.push(ModelVert { x: rd16(o) as! i16, y: rd16(o + 2) as! i16, z: rd16(o + 4) as! i16 });
    }
    var faces: Face[>..] = [];
    for i: u32 in nfaces as u32 {
        let o = fbase + i * MODEL_FACE_STRIDE;
        var f = Face { nv: rd8(o), fflags: rd8(o + 1), color: rd16(o + 2), nx: rd16(o + 4) as! i16,
            ny: rd16(o + 6) as! i16, nz: rd16(o + 8) as! i16, .. };
        for k: u32 in 4 { f.idx[k] = rd16(o + 10 + k * 2); }
        faces.push(f);
    }
    set_reg16(REG_STATUS, if model_set(id, verts[..], faces[..], radius, flags) { ST_OK } else { ST_BADARG });
}

fn read_fx_array(addr: u32, out: i32[:], n: i32) -> bool {
    if !guest_range_ok(addr, (n as i64) * 4) { return false; }
    for i: u32 in n as u32 { out[i] = rd32(addr + i * 4) as! i32; }
    return true;
}

fn draw_common() -> u16, u8, u8 {
    let f = reg16(REG_FLAGS);
    let color_mod = reg16(REG_COLOR_MOD);
    let alpha: u8 = if g_n3d.regs[REG_GLOBAL_ALPHA] != 0 { g_n3d.regs[REG_GLOBAL_ALPHA] } else { 255 };
    var flags: u8 = 0;
    if g_n3d.regs[REG_BLEND_MODE] == 1 { flags |= PF_ADD; }
    if (f & 0x08) != 0 { flags |= PF_WIRE; }
    return color_mod, alpha, flags;
}

fn build_model(id: i32, mm: const i32[:], color: u16, alpha: u8, flags0: u8) -> i32 {
    var flags = flags0;
    let dbg: i32 = reg16(REG_DEBUG);
    if (dbg & DEBUG_WIRE) != 0 { flags |= PF_WIRE; }
    let at = g_n3d.queue_hdr.count;
    var count = build_model_polys(id, mm, color, alpha, flags, g_queue[..], at, queue_room());
    if (dbg & DEBUG_BOUNDS) != 0 {
        count += build_bounds(id, mm, g_queue[..], at + count, queue_room() - count);
    }
    return count;
}

fn cmd_draw_model() {
    if queue_room() <= 0 {
        set_reg16(REG_STATUS, ST_OVERFLOW);
        return;
    }
    let color_mod, alpha, flags = draw_common();
    let dst: i32 = g_n3d.regs[REG_MAT_DST];
    var mm = Mat {};
    if mat_ok(dst) { mm = g_n3d.mats[dst]; }
    let n = build_model(g_n3d.regs[REG_MODEL_ID], mm.m[..], color_mod, alpha, flags);
    g_n3d.queue_hdr.count += n;
    set_reg16(REG_STATUS, ST_OK);
}

fn cmd_draw_list() {
    let addr = reg32(REG_ARG_ADDR);
    let count: u32 = reg16(REG_ARG_COUNT);
    if count == 0 { return; }
    if !guest_range_ok(addr, (count as i64) * (ITEM_STRIDE)) {
        set_reg16(REG_STATUS, ST_BADARG);
        return;
    }
    let _cmod, g_alpha, g_flags = draw_common();
    for i in count {
        let o = addr + (i) * ITEM_STRIDE;
        let model_id: i32 = rd16(o);
        let iflags = rd16(o + 2);
        if (iflags & 1) == 0 { continue; }
        if queue_room() <= 0 {
            set_reg16(REG_STATUS, ST_OVERFLOW);
            return;
        }
        let mm = make_trs(rd16(o + 4), rd16(o + 6), rd16(o + 8), rd32(o + 12) as! i32, rd32(o + 16) as! i32,
            rd32(o + 20) as! i32, rd16(o + 10));
        let cmod = rd16(o + 24);
        var alpha = rd8(o + 26);
        if alpha == 0 { alpha = g_alpha; }
        var flags = g_flags;
        if (iflags & 0x08) != 0 { flags |= PF_WIRE; }
        if (iflags & 0x04) != 0 { flags |= PF_ADD; }
        let n = build_model(model_id, mm.m[..], cmod, alpha, flags);
        g_n3d.queue_hdr.count += n;
    }
    set_reg16(REG_STATUS, ST_OK);
}

fn cmd_xform_points() {
    let src = reg32(REG_ARG_ADDR);
    let dst = reg32(REG_ARG_ADDR2);
    let count: i32 = reg16(REG_ARG_COUNT);
    if count == 0 { return; }
    if count > POINT_MAX || !guest_range_ok(src, (count as i64) * (POINT_IN_STRIDE)) ||
        !guest_range_ok(dst, (count as i64) * (POINT_OUT_STRIDE)) {
        set_reg16(REG_STATUS, ST_BADARG);
        return;
    }
    // 全部読んでから書く (入力と出力が重なっていても arcl と同じ結果になる)
    var pts: CVert[>..] = [];
    for i: u32 in count as u32 {
        let o = src + i * POINT_IN_STRIDE;
        pts.push(CVert { x: rd32(o) as! i32, y: rd32(o + 4) as! i32, z: rd32(o + 8) as! i32 });
    }
    let m = g_n3d.mats[g_n3d.view_slot].m;
    for i in count {
        let p = pts[i];
        var x: i64 = ((m[0] as i64) * p.x + (m[1] as i64) * p.y + (m[2] as i64) * p.z) >> 16;
        var y: i64 = ((m[4] as i64) * p.x + (m[5] as i64) * p.y + (m[6] as i64) * p.z) >> 16;
        var z: i64 = ((m[8] as i64) * p.x + (m[9] as i64) * p.y + (m[10] as i64) * p.z) >> 16;
        x += m[3];
        y += m[7];
        z += m[11];
        let cz = z as! i32;
        let o = dst + (i as u32) * POINT_OUT_STRIDE;
        if cz < g_n3d.proj_near {
            wr16(o, 0);
            wr16(o + 2, 0);
            wr16(o + 4, 0);
            continue;
        }
        var sx, sy = project(x as! i32, y as! i32, cz);
        sx = clamp(sx, -XFORM_CLAMP, XFORM_CLAMP);
        sy = clamp(sy, -XFORM_CLAMP, XFORM_CLAMP);
        var depth = (depth_key(cz) >> 8) as! u16;
        if depth == 0 { depth = 1; }
        wr16(o, sx as! u16);
        wr16(o + 2, sy as! u16);
        wr16(o + 4, depth);
    }
    set_reg16(REG_STATUS, ST_OK);
}

fn cmd_clear() {
    var f = Frame {};
    f.vp_x = reg16(REG_VP_X);
    f.vp_y = reg16(REG_VP_Y);
    f.vp_w = reg16(REG_VP_W);
    f.vp_h = reg16(REG_VP_H);
    f.z_enable = (reg16(REG_FLAGS) & 0x02) != 0;
    f.do_clear = true;
    f.clear_color = reg16(REG_CLEAR_COLOR);
    g_n3d.queue_hdr = f;
    set_reg16(REG_STATUS, ST_OK);
}

fn cmd_present() {
    if g_n3d.present_seq != g_n3d.flushed_seq { g_n3d.superseded += 1; }
    g_n3d.present_seq += 1;
    g_n3d.submitted += 1;
    g_n3d.uses_present = true;
    let n = g_n3d.queue_hdr.count;
    for i in n { g_present[i] = g_queue[i]; }
    g_n3d.present_hdr = g_n3d.queue_hdr;
    g_n3d.queue_hdr.count = 0;
    g_n3d.queue_hdr.do_clear = false;
    set_reg16(REG_STATUS, ST_OK);
}

fn host_us() -> u64 { return (clock_ns() / 1000) as u64; }

// 描いたフレームを数え、更新の速さを測る (arcl の cmd_flush の後半)
fn note_flush(start: u64) {
    let fresh = g_n3d.uses_present && g_n3d.present_seq != g_n3d.flushed_seq;
    if !fresh { return; }
    let pf .= g_n3d_perf;
    let emu = g_n3d.time_ns / 1000;
    g_n3d.flushed_seq = g_n3d.present_seq;
    g_n3d.displayed += 1;
    if pf.last_update_us != 0 {
        pf.last_interval_ms = ((start - pf.last_update_us)) / 1000.0;
        if pf.last_interval_ms > pf.max_interval_ms { pf.max_interval_ms = pf.last_interval_ms; }
    }
    pf.last_update_us = start;
    if pf.window_us == 0 {
        pf.window_us = start;
        pf.window_emu = emu;
        pf.window_count = g_n3d.displayed;
    } else if start - pf.window_us >= 500000 {
        let count = g_n3d.displayed - pf.window_count;
        pf.update_fps = (count) * 1000000.0 / ((start - pf.window_us));
        pf.emulated_fps = if emu > pf.window_emu { (count) * 1000000.0 / ((emu - pf.window_emu)) } else { 0.0 };
        pf.window_us = start;
        pf.window_emu = emu;
        pf.window_count = g_n3d.displayed;
    }
}

// ゲームが書いた「描く」: 今のフレームを覚えておき、フレームの末に描く
fn cmd_flush_from_game() {
    let start = host_us();
    if g_n3d.pending_count < MAX_PENDING {
        let use_present = g_n3d.uses_present;
        let hdr = if use_present { g_n3d.present_hdr } else { g_n3d.queue_hdr };
        g_pend_hdr[g_n3d.pending_count] = hdr;
        syl::put_at(g_pend_polys, pending_polys(), if use_present { g_present[..hdr.count] } else { g_queue[..hdr.count] });
        g_n3d.pending_count += 1;
    }
    if !g_n3d.uses_present {
        g_n3d.queue_hdr.count = 0;
        g_n3d.queue_hdr.do_clear = false;
    }
    note_flush(start);
}

fn read(a: u32) -> u8 {
    let off: i64 = (a - N3D_BASE);
    if off < 0 || off >= N3D_SIZE { return 0xFF; }
    return g_n3d.regs[off];
}

fn write(a: u32, val: u8) {
    let off: i64 = (a - N3D_BASE);
    if off < 0 || off >= N3D_SIZE { return; }
    if (off >= REG_STATUS && off < REG_STATUS + 2) || (off >= REG_POLY_COUNT && off < REG_PIXEL_COUNT + 4) ||
        (off >= REG_TIME_US && off < REG_TIME_US + 4) {
        return;
    }
    g_n3d.regs[off] = val;
    if off != REG_CMD { return; }
    match val {
        0x43 => { set_reg32(REG_TIME_US, (g_n3d.time_ns / 1000) as! u32); },
        0x00 => {},
        0x01 => { cmd_model_upload(); },
        0x02 => { model_free(g_n3d.regs[REG_MODEL_ID]); },
        0x10 => { mat_ident(g_n3d.regs[REG_MAT_DST]); },
        0x11 => {
            var m = Mat {};
            if read_fx_array(reg32(REG_ARG_ADDR), m.m[..], 12) {
                let dst: i32 = g_n3d.regs[REG_MAT_DST];
                if mat_ok(dst) { g_n3d.mats[dst] = m; }
                set_reg16(REG_STATUS, ST_OK);
            } else {
                set_reg16(REG_STATUS, ST_BADARG);
            }
        },
        0x12 => {
            let addr = reg32(REG_ARG_ADDR);
            if !guest_range_ok(addr, 48) {
                set_reg16(REG_STATUS, ST_BADARG);
            } else {
                let dst: i32 = g_n3d.regs[REG_MAT_DST];
                // arcl は範囲外の番号だと未初期化の行列を書く。ここでは 0 を書く。
                let m = if mat_ok(dst) { g_n3d.mats[dst] } else { Mat {} };
                for i: u32 in 12 {
                    let v = m.m[i] as! u32;
                    wr16(addr + i * 4, (v >> 16) as u16);
                    wr16(addr + i * 4 + 2, (v & 0xFFFF) as u16);
                }
                set_reg16(REG_STATUS, ST_OK);
            }
        },
        0x13 => {
            let dst: i32 = g_n3d.regs[REG_MAT_DST];
            let src: i32 = g_n3d.regs[REG_MAT_SRC];
            if mat_ok(dst) && mat_ok(src) {
                let b = g_n3d.mats[src];
                g_n3d.mats[dst] = mat_compose(g_n3d.mats[dst].m[..], b.m[..]);
            }
        },
        0x14 => {
            let dst: i32 = g_n3d.regs[REG_MAT_DST];
            if mat_ok(dst) {
                g_n3d.mats[dst] = make_trs(reg16(REG_ANGLE_X), reg16(REG_ANGLE_Y), reg16(REG_ANGLE_Z), reg32(REG_TX) as! i32,
                    reg32(REG_TY) as! i32, reg32(REG_TZ) as! i32, reg16(REG_SCALE));
            }
            set_reg16(REG_STATUS, ST_OK);
        },
        0x15 => {
            var v: i32[9] = [0; 9];
            if read_fx_array(reg32(REG_ARG_ADDR), v[..], 9) {
                mat_lookat(g_n3d.regs[REG_MAT_DST], v[..]);
                set_reg16(REG_STATUS, ST_OK);
            } else {
                set_reg16(REG_STATUS, ST_BADARG);
            }
        },
        0x16 => {
            let slot: i32 = g_n3d.regs[REG_MAT_DST];
            if mat_ok(slot) { g_n3d.view_slot = slot; }
        },
        0x17 => {
            set_projection(reg16(REG_VP_CX), reg16(REG_VP_CY), reg16(REG_VP_DIST), reg32(REG_NEAR) as! i32);
            set_reg16(REG_STATUS, ST_OK);
        },
        0x18 => {
            set_light(reg16(REG_LIGHT_X) as! i16, reg16(REG_LIGHT_Y) as! i16, reg16(REG_LIGHT_Z) as! i16, g_n3d.regs[REG_LIGHT_AMB]);
            set_reg16(REG_STATUS, ST_OK);
        },
        0x19 => {
            g_n3d.fog_color = reg16(REG_FOG_COLOR);
            g_n3d.fog_near = reg32(REG_FOG_NEAR) as! i32;
            g_n3d.fog_far = reg32(REG_FAR) as! i32;
            set_reg16(REG_STATUS, ST_OK);
        },
        0x20 => { cmd_xform_points(); },
        0x30 => { cmd_draw_model(); },
        0x31 => { cmd_draw_list(); },
        0x32 => { cmd_draw_prims(); },
        0x40 => { cmd_clear(); },
        0x41 => { cmd_present(); },
        0x42 => { cmd_flush_from_game(); },
        _ => { set_reg16(REG_STATUS, ST_BADARG); },
    }
    g_n3d.regs[REG_CMD] = 0;
}

// 画面の大きさが変わったとき: 描画矩形が空か、はみ出すなら全面にする (arcl の SetFrameBuffer)
fn set_framebuffer(w: i32, h: i32) {
    if w == g_n3d.fb_w && h == g_n3d.fb_h { return; }
    g_n3d.fb_w = w;
    g_n3d.fb_h = h;
    if g_n3d.vp_x1 <= g_n3d.vp_x0 || g_n3d.vp_y1 <= g_n3d.vp_y0 || g_n3d.vp_x1 > w || g_n3d.vp_y1 > h {
        set_viewport(0, 0, w, h);
    }
}

// フレームの末: ゲームが頼んだ分、そのあと確定分 (確定を使わないならキュー) を描く。
fn flush(fb: u32[:], w: i32, h: i32) {
    if w < 1 || h < 1 || w > ZBUF_W || h > ZBUF_H || (w as i64) * (h) > fb.len { return; }
    set_framebuffer(w, h);
    let t = Target { w: w, h: h };
    let start = host_us();
    if g_n3d.pending_count > 0 {
        var at: i64 = 0;
        for i in g_n3d.pending_count {
            let hdr = g_pend_hdr[i];
            draw_frame(fb, t, hdr, g_pend_polys[at..at + hdr.count]);
            at += hdr.count;
        }
        g_n3d.pending_count = 0;
    }
    if g_n3d.uses_present {
        draw_frame(fb, t, g_n3d.present_hdr, g_present[..g_n3d.present_hdr.count]);
    } else {
        draw_frame(fb, t, g_n3d.queue_hdr, g_queue[..g_n3d.queue_hdr.count]);
        g_n3d.queue_hdr.count = 0;
        g_n3d.queue_hdr.do_clear = false;
    }
    let pf .= g_n3d_perf;
    pf.raster_ms = ((host_us() - start)) / 1000.0;
    if pf.raster_ms > pf.max_raster_ms { pf.max_raster_ms = pf.raster_ms; }
    note_flush(start);
}

// ---------------------------------------------------------------
// ステートの保存と復元
// ---------------------------------------------------------------

fn save_into(out: u8[>..]&) {
    if g_n3d.mverts_garbage > 0 || g_n3d.mfaces_garbage > 0 { compact_models(); }
    var dev: Device[>..] = [];
    dev.push(g_n3d);
    to_bytes(dev, out);
    var q: Poly[>..] = [];
    q.append(g_queue[..g_n3d.queue_hdr.count]);
    to_bytes(q, out);
    var p: Poly[>..] = [];
    p.append(g_present[..g_n3d.present_hdr.count]);
    to_bytes(p, out);
    var ph: Frame[>..] = [];
    ph.append(g_pend_hdr[..g_n3d.pending_count]);
    to_bytes(ph, out);
    var pp: Poly[>..] = [];
    pp.append(g_pend_polys[..pending_polys()]);
    to_bytes(pp, out);
    var mv: ModelVert[>..] = [];
    mv.append(g_mverts[..g_n3d.mverts_used]);
    to_bytes(mv, out);
    var mf: Face[>..] = [];
    mf.append(g_mfaces[..g_n3d.mfaces_used]);
    to_bytes(mf, out);
}

// 覚えているゲストの「描く」のポリゴンの数
fn pending_polys() -> i64 {
    var n: i64 = 0;
    for i in g_n3d.pending_count { n += g_pend_hdr[i].count; }
    return n;
}

fn frame_ok(f: Frame) -> bool { return f.count >= 0 && f.count <= MAX_POLYS; }

fn load_from(data: const u8[:], apply: bool) -> bool {
    var ends: i64[7] = [0; 7];
    var at: i64 = 0;
    for k in 7 {
        let e, ok = syl::image_end(data, at);
        guard ok else { return false; }
        ends[k] = e;
        at = e;
    }
    guard at == data.len else { return false; }
    var dev, ok0 = from_bytes<Device[>..]>(data[..ends[0]]);
    var q, ok1 = from_bytes<Poly[>..]>(data[ends[0]..ends[1]]);
    var p, ok2 = from_bytes<Poly[>..]>(data[ends[1]..ends[2]]);
    var ph, ok3 = from_bytes<Frame[>..]>(data[ends[2]..ends[3]]);
    var pp, ok4 = from_bytes<Poly[>..]>(data[ends[3]..ends[4]]);
    var mv, ok5 = from_bytes<ModelVert[>..]>(data[ends[4]..ends[5]]);
    var mf, ok6 = from_bytes<Face[>..]>(data[ends[5]..ends[6]]);
    guard ok0 && ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && dev.len == 1 else { return false; }
    let d .= dev[0];
    guard frame_ok(d.queue_hdr) && frame_ok(d.present_hdr) && q.len == d.queue_hdr.count && p.len == d.present_hdr.count
        else { return false; }
    guard d.pending_count >= 0 && d.pending_count <= MAX_PENDING && ph.len == d.pending_count else { return false; }
    var pend_total: i64 = 0;
    for f in ph {
        guard frame_ok(f) else { return false; }
        pend_total += f.count;
    }
    guard pend_total == pp.len else { return false; }
    guard d.view_slot >= 0 && d.view_slot < N3D_MAT_SLOTS && d.ambient >= 0 && d.ambient <= 255 && d.proj_near > 0 else { return false; }
    guard d.mverts_used == mv.len && d.mfaces_used == mf.len && d.mverts_garbage == 0 && d.mfaces_garbage == 0 else { return false; }
    guard d.vp_x0 >= 0 && d.vp_y0 >= 0 && d.vp_x1 >= d.vp_x0 && d.vp_y1 >= d.vp_y0 && d.vp_x1 <= ZBUF_W && d.vp_y1 <= ZBUF_H
        else { return false; }
    for m in d.models {
        if m.used {
            guard m.nverts >= 1 && m.nverts <= MAX_MODEL_VERTS && m.nfaces >= 1 && m.nfaces <= MAX_MODEL_FACES else { return false; }
            guard m.vert_off >= 0 && m.vert_off + m.nverts <= mv.len && m.face_off >= 0 && m.face_off + m.nfaces <= mf.len
                else { return false; }
            for f in mf[m.face_off..m.face_off + m.nfaces] {
                guard f.nv >= 3 && f.nv <= 4 else { return false; }
                for j in f.nv { guard (f.idx[j]) < m.nverts else { return false; } }
            }
        }
    }
    for poly in q { guard poly.nv >= 0 && poly.nv <= MAX_POLY_VERTS else { return false; } }
    for poly in p { guard poly.nv >= 0 && poly.nv <= MAX_POLY_VERTS else { return false; } }
    for poly in pp { guard poly.nv >= 0 && poly.nv <= MAX_POLY_VERTS else { return false; } }
    if apply {
        let fw = g_n3d.fb_w;
        let fh = g_n3d.fb_h;
        g_n3d = d;
        // 画面の大きさは機械の状態ではない。今の大きさのまま、描画矩形だけ収まるようにする
        g_n3d.fb_w = fw;
        g_n3d.fb_h = fh;
        if fw > 0 && fh > 0 && (g_n3d.vp_x1 > fw || g_n3d.vp_y1 > fh) { set_viewport(g_n3d.vp_x0, g_n3d.vp_y0,
            g_n3d.vp_x1 - g_n3d.vp_x0, g_n3d.vp_y1 - g_n3d.vp_y0); }
        for i in q.len { g_queue[i] = q[i]; }
        for i in p.len { g_present[i] = p[i]; }
        for i in ph.len { g_pend_hdr[i] = ph[i]; }
        syl::put_at(g_pend_polys, 0, pp[..]);
        syl::put_at(g_mverts, 0, mv[..]);
        syl::put_at(g_mfaces, 0, mf[..]);
        g_n3d_perf = Perf {};
    }
    return true;
}

// 何か描くものや覚えているものがある (使っていないなら先読みの保存を省ける)
fn in_use() -> bool {
    if g_n3d.queue_hdr.count > 0 || g_n3d.present_hdr.count > 0 || g_n3d.pending_count > 0 || g_n3d.uses_present { return true; }
    for m in g_n3d.models { if m.used { return true; } }
    return false;
}
