// ARCL MCP (Model Context Protocol) のサーバー

import std;
import json;
import base64;
import .mcp_args;
import .x68k_ahead;
import .x68k_output;
import .x68k_bridge;
import .m68k_types;
import .x68k_types;
import .m68k_cpu;
import .m68k_mmu;
import .m68k_disasm;
import .x68k_emu;
import .x68k_rom;
import .x68k_mfp;
import .x68k_state;
import .x68k_input;
import .x68k_session;
import .x68k_break;
import .x68k_olivia;
import os;
namespace mcp;

var ::g_console_cols: i32 = 0;
var ::g_console_rows: i32 = 0;
var ::g_mcp_layers: i32 = MCP_LAYER_DEFAULT;
let SERVER_VERSION = "1.1.0";
// arcl_save_state / arcl_load_state の名前付きスロットを置くフォルダ (--arcl-state-dir)。
// 空なら実行ファイルの隣の arcl-state。
var ::g_state_dir: u8[>..] = [];
// クライアントが渡す path で触れてよいフォルダ (--arcl-allow-root)。空なら作業フォルダだけ。
var ::g_allow_roots: u8[>..] = []; // 1 つずつ、終わりに改行を付けて並べる
fn reset(emu: X68kEmulator&) {
    session::reset(emu);
    g_console_cols = 0; g_console_rows = 0;
}

fn bad_key(args: const u8[:], key: const u8[:], bad: u8[>..]&) -> bool {
    let v, present, valid = json_addr_parse(args, key);
    if valid { return false; }
    bad.append(str("invalid value for '", key, "': give a JSON integer or a hex string with 0x, $ or a trailing h (a bare string such as \"3000\" is refused)"));
    return true;
}

// 引数はすべて mcp::extract_json_addr で読む。おかしな値があれば、呼び出し全体を最初に失敗させる。
fn bad_number(args: const u8[:], bad: u8[>..]&) -> bool {
    return bad_key(args, "address", bad) ||
        bad_key(args, "pc", bad) ||
        bad_key(args, "sr", bad) ||
        bad_key(args, "usp", bad) ||
        bad_key(args, "ssp", bad) ||
        bad_key(args, "isp", bad) ||
        bad_key(args, "sp", bad) ||
        bad_key(args, "d0", bad) ||
        bad_key(args, "d1", bad) ||
        bad_key(args, "d2", bad) ||
        bad_key(args, "d3", bad) ||
        bad_key(args, "d4", bad) ||
        bad_key(args, "d5", bad) ||
        bad_key(args, "d6", bad) ||
        bad_key(args, "d7", bad) ||
        bad_key(args, "a0", bad) ||
        bad_key(args, "a1", bad) ||
        bad_key(args, "a2", bad) ||
        bad_key(args, "a3", bad) ||
        bad_key(args, "a4", bad) ||
        bad_key(args, "a5", bad) ||
        bad_key(args, "a6", bad) ||
        bad_key(args, "a7", bad);
}

// "0x" 付きの 16 進文字列を追記する。
fn hex_u32(val: u32, out: u8[>..]&) {
    out.append("0x");
    format_uint(out, val, 16, 8, '0');
}

fn hex_u16(val: u16, out: u8[>..]&) {
    out.append("0x");
    format_uint(out, val, 16, 4, '0');
}

fn hex_nibble(c: u8) -> i32 {
    if c >= '0' && c <= '9' { return (c - '0'); }
    if c >= 'a' && c <= 'f' { return (c - 'a' + 10); }
    if c >= 'A' && c <= 'F' { return (c - 'A' + 10); }
    return -1;
}

fn push_hex_byte(out: u8[>..]&, v: i32) {
    out.append("\"0x");
    format_uint(out, (v & 255) as u64, 16, 2, '0');
    out.push('"');
}

fn append_palette(out: u8[>..]&, pal: const u8[:], base: i32) {
    out.append("[");
    for i in 256 {
        if i != 0 { out.append(","); }
        let off: i32 = base + (i as i32) * 2;
        let hi: i32 = pal[off];
        let lo: i32 = pal[off + 1];
        let v = (hi << 8) | lo;
        let r5 = (v >> 6) & 31;
        let g5 = (v >> 11) & 31;
        let b5 = (v >> 1) & 31;
        let r = (r5 << 3) | (r5 >> 2);
        let g = (g5 << 3) | (g5 >> 2);
        let b = (b5 << 3) | (b5 >> 2);
        let inten = if (v & 1) != 0 { "true" } else { "false" };
        format(out, "{\"index\":", i, ",\"r\":", r, ",\"g\":", g, ",\"b\":", b, ",\"intensity\":", inten, "}");
    }
    out.append("]");
}

fn json_append_quoted(out: u8[>..]&, text: const u8[:]) {
    json::format_string(out, text);
}

// ---- 応答の包み (仕様 12.1 / 12.2) ----
// 成功は content (画像ブロックと、ペイロードを JSON にしたテキスト 1 つ) と structuredContent に同じペイロード。
// 失敗は isError と {"error": {"code", "message"}, 共通欄}。どちらにも machine / frame / state / running を付ける。
// arcl_input_macro が各ステップを走らせるあいだは、書き出さずに g_cap_* にためる。
var g_capture_on: bool = false;
var g_cap_ok: bool = true;
var g_cap_payload: u8[>..] = [];
var g_cap_code: u8[>..] = [];
var g_cap_message: u8[>..] = [];
var g_cap_images: u8[>..] = [];

fn append_common(out: u8[>..]&, emu: X68kEmulator&) {
    let state = if emu.is_paused { "paused" } else { "running" };
    format(out, "\"machine\":\"x68k\",\"frame\":", emu.total_frames, ",\"state\":\"", state, "\",\"running\":", !emu.is_paused);
}

// obj ("{...}") に共通欄が無ければ、閉じ括弧の前に足して out に入れる。
fn with_common(emu: X68kEmulator&, obj: const u8[:], out: u8[>..]&) {
    if json_has(obj, "machine") && json_has(obj, "running") {
        out.append(obj);
        return;
    }
    var end = obj.len;
    while end > 0 && obj[end - 1] != '}' { end -= 1; }
    guard end > 0 else {
        out.append("{");
        append_common(out, emu);
        out.append("}");
        return;
    }
    var last = end - 2;
    while last >= 0 && (obj[last] == ' ' || obj[last] == 10) { last -= 1; }
    out.append(obj[..end - 1]);
    if last >= 0 && obj[last] != '{' { out.push(','); }
    append_common(out, emu);
    out.push('}');
}

fn write_result(id: const u8[:], payload: const u8[:], images: const u8[:], is_error: bool) {
    var quoted: u8[>..] = [];
    json_append_quoted(quoted, payload);
    var resp: u8[>..] = [];
    format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id, ",\"result\":{\"content\":[");
    if images.len > 0 { format(resp, images, ","); }
    format(resp, "{\"type\":\"text\",\"text\":", quoted, "}],\"structuredContent\":", payload);
    if is_error { resp.append(",\"isError\":true"); }
    resp.append("}}");
    c_io_write_line(resp[0], resp.len as i32);
}

fn write_object_images(emu: X68kEmulator&, id: const u8[:], obj: const u8[:], images: const u8[:]) {
    var payload: u8[>..] = [];
    with_common(emu, obj, payload);
    if g_capture_on {
        g_cap_ok = true;
        g_cap_payload.clear();
        g_cap_payload.append(payload);
        g_cap_images.clear();
        g_cap_images.append(images);
        return;
    }
    write_result(id, payload, images, false);
}

fn write_object(emu: X68kEmulator&, id: const u8[:], obj: const u8[:]) {
    write_object_images(emu, id, obj, "");
}

// ツールの失敗。code は 12.1 の小文字の名前 (bad_argument, unknown_key, layer_disabled, limit_exceeded,
// unsupported, not_found, path_denied, busy, internal)。
fn write_err(emu: X68kEmulator&, id: const u8[:], code: const u8[:], message: const u8[:]) {
    var payload: u8[>..] = [];
    format(payload, "{\"error\":{\"code\":\"", code, "\",\"message\":");
    json_append_quoted(payload, message);
    payload.append("},");
    append_common(payload, emu);
    payload.append("}");
    if g_capture_on {
        g_cap_ok = false;
        g_cap_payload.clear();
        g_cap_payload.append(payload);
        g_cap_code.clear();
        g_cap_code.append(code);
        g_cap_message.clear();
        g_cap_message.append(message);
        g_cap_images.clear();
        return;
    }
    write_result(id, payload, "", true);
}

// JSON-RPC のエラー (プロトコルの誤りだけ: -32700, -32600, -32601, -32602)。
fn write_rpc_error(id: const u8[:], code: i32, message: const u8[:]) {
    var quoted: u8[>..] = [];
    json_append_quoted(quoted, message);
    var resp: u8[>..] = [];
    format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id, ",\"error\":{\"code\":", code, ",\"message\":", quoted, "}}");
    c_io_write_line(resp[0], resp.len as i32);
}

// value / 10^decimals を小数で書く (value は 0 以上)。
fn append_fixed(out: u8[>..]&, value: i64, decimals: i32) {
    var div: i64 = 1;
    for _ in decimals { div *= 10; }
    format(out, value / div, ".");
    format_uint(out, (value % div) as u64, 10, decimals, '0');
}

fn append_machine(out: u8[>..]&, emu: X68kEmulator&, frames_used: i32, with_frames: bool, comma: bool) {
    if comma { out.append(","); }
    append_common(out, emu);
    if with_frames { format(out, ",\"frames_used\":", frames_used); }
}

fn set_layers(mask: i32) {
    g_mcp_layers = mask;
}

fn parse_layers(text: const u8[:]) -> i32 {
    if text.len == 0 { return MCP_LAYER_DEFAULT; }
    if text == "all" { return MCP_LAYER_ALL; }
    var layers: i32 = 0;
    var i = 0;
    while i < text.len {
        var token: u8[>..] = [];
        while i < text.len && text[i] != ',' {
            token.push(text[i]);
            i += 1;
        }
        var bit: i32 = 0;
        if token == "l0" { bit = MCP_LAYER_L0; }
        else if token == "l1" { bit = MCP_LAYER_L1; }
        else if token == "l2" { bit = MCP_LAYER_L2; }
        else if token == "l3" { bit = MCP_LAYER_L3; }
        else if token == "l4" { bit = MCP_LAYER_L4; }
        else { return -1; }
        if (layers & bit) != 0 { return -1; }
        layers |= bit;
        if i < text.len && text[i] == ',' { i += 1; }
    }
    if layers == 0 { return -1; }
    return layers;
}

fn tool_layer(name: const u8[:]) -> i32 {
    if name == "arcl_screenshot" || name == "arcl_joypad" || name == "arcl_mouse" || name == "arcl_key" || name == "arcl_clear_input" || name == "arcl_input_state" || name == "arcl_type" || name == "arcl_input_macro" || name == "arcl_audio_record" { return MCP_LAYER_L0; }
    if name == "arcl_console_read" || name == "arcl_mount" || name == "arcl_command" || name == "arcl_host_dir" { return MCP_LAYER_L1; }
    if name == "arcl_registers" || name == "x68k_run_ahead" || name == "arcl_run_ahead" || name == "arcl_read_mem" || name == "arcl_write_mem" || name == "arcl_write_registers" || name == "arcl_step" || name == "arcl_disasm" || name == "arcl_breakpoint" || name == "arcl_stack" { return MCP_LAYER_L2; }
    if name == "arcl_video" || name == "arcl_palette" || name == "arcl_sprites" || name == "arcl_dma" || name == "arcl_irq" || name == "arcl_vram" || name == "x68k_opm" || name == "x68k_n3d" { return MCP_LAYER_L3; }
    if name == "arcl_snapshot" || name == "arcl_rewind" || name == "arcl_speed" { return MCP_LAYER_L4; }
    return 0;
}

fn layer_allows(name: const u8[:]) -> bool {
    let layer = tool_layer(name);
    if layer == 0 { return true; }
    return (g_mcp_layers & layer) != 0;
}

fn append_named_key(emu: X68kEmulator&, out: u8[>..]&, name: const u8[:], first: bool&) {
    let code = input::key_code(name);
    if code < 0 || code >= 128 { return; }
    if !emu.session.keys[code] { return; }
    if !first { out.append(","); }
    out.append("\"");
    out.append(name);
    out.append("\"");
    first = false;
}

// 範囲を外れた frames の code。上限を超えたものだけ limit_exceeded (仕様 12.1)。
fn frames_code(frames: i32) -> const u8[:] {
    return if frames < 1 { "bad_argument" } else { "limit_exceeded" };
}

fn run_frames_ok(frames: i32) -> bool {
    return frames >= 1 && frames <= 36000;
}

fn live_usp(cpu: M68kCPU&) -> u32 {
    if cpu.is_supervisor() { return cpu.usp; }
    return cpu.a[7];
}

fn live_ssp(cpu: M68kCPU&) -> u32 {
    if cpu.is_supervisor() { return cpu.a[7]; }
    return cpu.ssp;
}

fn tv_ink(tv: const u8[:], x: i32, y: i32) -> bool {
    let row = y & 1023;
    let col_byte = (x & 1023) >> 3;
    let bit = 7 - (x & 7);
    // TVRAM はバスの順に並んでいるので、ラスタの x/8 バイト目はオフセット x/8 にある。
    let addr = (row * 128 + col_byte);
    // 4 枚のプレーンのどれかに点があればインク
    let mask = (1 << bit) as u8;
    return ((tv[addr] | tv[addr + 0x20000] | tv[addr + 0x40000] | tv[addr + 0x60000]) & mask) != 0;
}

fn glyph_eq(code: i32, glyph: u8[>..]&, bold: bool) -> bool {
    let base = 0x3A800 + code * 16;
    for i in 16 {
        let src = x68k_cgrom_read((base + i) as i32);
        let shifted = (src >> 1);
        let want = if bold { (src | shifted) } else { src };
        if glyph[i] != want { return false; }
    }
    return true;
}

fn match_ank(glyph: u8[>..]&) -> i32 {
    var code: i32 = 0x20;
    while code <= 0xDF {
        if code <= 0x7E || code >= 0xA1 {
            if glyph_eq(code, glyph, false) || glyph_eq(code, glyph, true) { return code; }
        }
        code += 1;
    }
    return -1;
}

fn console_decode(emu: X68kEmulator&, text: u8[>..]&) -> i32 {
    var dot_x: i32 = 768;
    var dot_y: i32 = 512;
    let hstart = emu.mmu.crtc_word(CRTC_HSTART);
    let hend = emu.mmu.crtc_word(CRTC_HEND);
    let vstart = emu.mmu.crtc_word(CRTC_VSTART);
    let vend = emu.mmu.crtc_word(CRTC_VEND);
    if hend > hstart { dot_x = (hend - hstart) * 8; }
    if vend > vstart { dot_y = vend - vstart; }
    var cols: i32 = dot_x / 8;
    var rows: i32 = dot_y / 16;
    if cols > 200 { cols = 200; }
    if rows > 80 { rows = 80; }
    if cols < 1 { cols = 1; }
    if rows < 1 { rows = 1; }
    g_console_cols = cols;
    g_console_rows = rows;
    let scroll_x = emu.mmu.crtc_word(CRTC_TEXT_X) & 1023;
    let scroll_y = emu.mmu.crtc_word(CRTC_TEXT_Y) & 1023;
    for r in rows {
        let line_start = text.len;
        for c in cols {
            var glyph: u8[>..] = [];
            var blank = true;
            for gy in 16 {
                var byte: u8 = 0;
                for gx in 8 {
                    let tv_x = ((scroll_x + (c) * 8 + (gx as i32)) & 1023);
                    let tv_y = ((scroll_y + (r) * 16 + (gy as i32)) & 1023);
                    if tv_ink(emu.mmu.tvram[..], tv_x, tv_y) { byte |= ((0x80 >> (gx as i32)) as u8); }
                }
                if byte != 0 { blank = false; }
                glyph.push(byte);
            }
            var code = match_ank(glyph);
            if code < 0 && !blank {
                // Human68k はセル全体を反転してカーソルを描くので、
                // カーソルのセルは下にある文字として読む。
                var inv: u8[>..] = [];
                var inv_blank = true;
                for gy in 16 {
                    let b = glyph[gy] ^ 0xFF;
                    if b != 0 { inv_blank = false; }
                    inv.push(b);
                }
                code = if inv_blank { 0x20 } else { match_ank(inv) };
            }
            if code >= 0x20 && code <= 0x7E {
                text.push(code as u8);
            } else if code == 0xA0 {
                text.push(' ');
            } else if blank {
                text.push(' ');
            } else {
                text.push('?');
            }
        }
        while text.len > line_start && text[text.len - 1] == ' ' { text.pop(); }
        text.push(10);
    }
    return cols;
}

fn video_object(emu: X68kEmulator&, obj: u8[>..]&) {
    let hstart = emu.mmu.crtc_word(CRTC_HSTART);
    let hend = emu.mmu.crtc_word(CRTC_HEND);
    let vstart = emu.mmu.crtc_word(CRTC_VSTART);
    let vend = emu.mmu.crtc_word(CRTC_VEND);
    var dot_x = 768;
    var dot_y = 512;
    if hend > hstart { dot_x = (hend - hstart) * 8; }
    if vend > vstart { dot_y = vend - vstart; }
    let sx = emu.mmu.crtc_word(CRTC_TEXT_X) & 1023;
    let sy = emu.mmu.crtc_word(CRTC_TEXT_Y) & 1023;
    format(obj, "{\"text\":{\"dot_x\":", dot_x, ",\"dot_y\":", dot_y, ",\"scroll_x\":", sx, ",\"scroll_y\":", sy, "},\"graphic\":{\"scroll\":[");
    let xhi: i32[4] = [0x18, 0x1c, 0x20, 0x24];
    let yhi: i32[4] = [0x1a, 0x1e, 0x22, 0x26];
    for page in 4 {
        if page != 0 { obj.append(","); }
        let gx = emu.mmu.crtc_word(xhi[page]);
        let gy = emu.mmu.crtc_word(yhi[page]);
        format(obj, "{\"page\":", page, ",\"x\":", gx, ",\"y\":", gy, "}");
    }
    obj.append("]},\"crtc\":{\"vstart\":");
    format(obj, vstart, ",\"vend\":", vend, ",\"hstart\":", hstart, ",\"hend\":", hend, "}");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
}

fn command_line(emu: X68kEmulator&, out: u8[>..]&) {
    var full: u8[>..] = [];
    console_decode(emu, full);
    var n = 0;
    var i = 0;
    while i < full.len {
        if full[i] == 10 { n += 1; }
        i += 1;
    }
    if n < 2 { return; }
    let target = n - 2;
    var line = 0;
    var start = 0;
    var best_start = 0;
    var best_len = 0;
    var found = false;
    i = 0;
    while i <= full.len {
        if i == full.len || full[i] == 10 {
            if line <= target && (i - start) > 0 {
                best_start = start;
                best_len = i - start;
                found = true;
            }
            line += 1;
            start = i + 1;
        }
        if i == full.len { break; }
        i += 1;
    }
    guard found else { return; }
    for k in best_len {
        out.push(full[best_start + k]);
    }
}

// 見えているコンソールに needle があれば、それを含む行を out に入れて true。
fn console_find(emu: X68kEmulator&, needle: const u8[:], out: u8[>..]&) -> bool {
    var text: u8[>..] = [];
    console_decode(emu, text);
    let at = find(text[..], needle);
    if at < 0 { return false; }
    var start = at;
    while start > 0 && text[start - 1] != 10 { start -= 1; }
    var end = at;
    while end < text.len && text[end] != 10 { end += 1; }
    out.append(text[start..end]);
    return true;
}

// 見えているコンソールの中に needle がいくつあるか。
fn console_count(emu: X68kEmulator&, needle: const u8[:]) -> i32 {
    var text: u8[>..] = [];
    console_decode(emu, text);
    var n: i32 = 0;
    var at: i64 = 0;
    while at <= text.len - needle.len {
        let k = find(text[at..], needle);
        if k < 0 { break; }
        n += 1;
        at += k + needle.len;
    }
    return n;
}

// stop_reason が breakpoint のときの break (仕様 12.10)。obj には "," から書き足す。
// 読み書きでは address / size / value はアクセス全体 (例: 4 バイトの書き込み)、hit_address は監視範囲に入った最初のバイト。
fn append_break(obj: u8[>..]&) {
    let h = g_break_hit;
    let exec = h.kind == BREAK_EXEC;
    let size: u32 = if exec { 0 } else if h.access_size == 0 { 1 } else { h.access_size };
    let at = if exec || h.access_size == 0 { h.address } else { h.access_address };
    let value: u32 = if h.access_size == 0 { h.value } else { h.access_value };
    var pc_s: u8[>..] = []; hex_u32(h.pc, pc_s);
    var ad_s: u8[>..] = []; hex_u32(at, ad_s);
    var hit_s: u8[>..] = []; hex_u32(h.address, hit_s);
    var val_s: u8[>..] = [];
    val_s.append("0x");
    format_uint(val_s, value, 16, (size * 2) as i32, '0');
    let unit = if size == 1 { "byte" } else { "bytes" };
    var desc: u8[>..] = [];
    if exec {
        format(desc, "execution reached ", pc_s, " (breakpoint ", h.id, ")");
    } else if h.is_write {
        format(desc, "write of ", val_s, " (", size, " ", unit, ") to ", ad_s, " by the instruction at ", pc_s, " (watchpoint ", h.id, ")");
    } else {
        format(desc, "read of ", val_s, " (", size, " ", unit, ") from ", ad_s, " by the instruction at ", pc_s, " (watchpoint ", h.id, ")");
    }
    var body: u8[>..] = [];
    format(body, "{\"id\":", h.id, ",\"type\":\"", brk::kind_name(h.kind), "\",\"pc\":\"", pc_s, "\",\"address\":\"", ad_s, "\",\"size\":", size, ",\"value\":");
    if exec { body.append("null"); } else { format(body, "\"", val_s, "\",\"hit_address\":\"", hit_s, "\""); }
    format(body, ",\"is_write\":", h.is_write, ",\"length\":", h.length, ",\"description\":");
    json_append_quoted(body, desc);
    body.append("}");
    // "breakpoint" は v0.5 までの名前 (同じ中身)
    format(obj, ",\"break\":", body, ",\"breakpoint\":", body);
}

// 実機の 1 秒あたりのフレーム数 (CRTC の設定から)。小数 3 桁。
fn machine_fps(emu: X68kEmulator&) -> f64 {
    let cycles = emu::frame_cycles10(emu.mmu);
    if cycles <= 0 { return 0.0; }
    let milli = (10000000000 + cycles / 2) / cycles;
    let m: f64 = milli;
    return m / 1000.0;
}

fn status_object(emu: X68kEmulator&, obj: u8[>..]&) {
    obj.append("{\"arcl_spec\":\"0.6\",\"server\":{\"name\":\"arcl-x68k-goose\",\"version\":\"");
    obj.append(SERVER_VERSION);
    obj.append("\"},\"layers\":[\"control\"");
    if (g_mcp_layers & MCP_LAYER_L0) != 0 { obj.append(",\"l0\""); }
    if (g_mcp_layers & MCP_LAYER_L1) != 0 { obj.append(",\"l1\""); }
    if (g_mcp_layers & MCP_LAYER_L2) != 0 { obj.append(",\"l2\""); }
    if (g_mcp_layers & MCP_LAYER_L3) != 0 { obj.append(",\"l3\""); }
    if (g_mcp_layers & MCP_LAYER_L4) != 0 { obj.append(",\"l4\""); }
    format(obj, "],\"fps\":", machine_fps(emu), ",\"screen\":{\"width\":", emu.ppu.screen_w, ",\"height\":", emu.ppu.screen_h,
        "},\"features\":[\"exact_break\",\"named_states\",\"audio\",\"run_ahead\"],\"cpu\":\"",
        if !emu.mmu.machine030 { "68000" } else if g_turbo060 { "060turbo" } else if g_mpu060 { "68060" } else { "68030" }, "\",\"state_dir\":");   // 68040 も前と同じく 68030
    json_append_quoted(obj, state_dir());
    obj.append(",");
    append_common(obj, emu);
    // 仕様 12.3: 自由実行 (arcl_resume) がブレークで止まったら、次に時間を進めるまで break を返す。
    if g_free_run_break { append_break(obj); }
    obj.append("}");
}

fn control_call(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    if tool_name == "arcl_run" {
        let frames = extract_json_int(args, "frames", 1);
        if !run_frames_ok(frames) {
            write_err(emu, id_buf, frames_code(frames), "frames must be between 1 and 36000");
            return true;
        }
        let until_break = extract_json_bool(args, "until_break", false);
        if until_break && !layer_allows("arcl_breakpoint") {
            write_err(emu, id_buf, "layer_disabled", "until_break needs the L2 layer (--mcp-layers)");
            return true;
        }
        var needle: u8[>..] = [];
        let have_match = extract_json_str(args, "text_match", needle) && needle.len > 0;
        if have_match && !layer_allows("arcl_console_read") {
            write_err(emu, id_buf, "layer_disabled", "text_match needs the L1 layer (--mcp-layers)");
            return true;
        }
        var used: i32 = 0;
        var matched: u8[>..] = [];
        var reason = "frames";
        if have_match {
            // 1 フレームごとにコンソールを読み、呼んだ後に新しく出たとき (前のフレームより数が増えたとき) だけ止める。
            // 呼ぶ前から画面にある文字は数えない (仕様 12.3)。
            g_break_hit = BreakHit {};
            var before = console_count(emu, needle[..]);
            while used < frames {
                used += session::run(emu, 1, until_break);
                if emu.hit_break { reason = "breakpoint"; break; }
                let now = console_count(emu, needle[..]);
                if now > before {
                    console_find(emu, needle[..], matched);
                    reason = "text_match";
                    break;
                }
                before = now;
            }
        } else {
            used = session::run(emu, frames, until_break);
            if emu.hit_break { reason = "breakpoint"; }
        }
        var obj: u8[>..] = [];
        format(obj, "{\"stop_reason\":\"", reason, "\"");
        if reason == "text_match" {
            obj.append(",\"matched_line\":");
            json_append_quoted(obj, matched);
        } else if reason == "breakpoint" {
            append_break(obj);
        }
        append_machine(obj, emu, used, true, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return true;
    }

    if tool_name == "arcl_pause" {
        session::pause(emu, win32_ui_get_ticks_ms());
        var obj: u8[>..] = [];
        obj.append("{\"status\":\"paused\",");
        append_common(obj, emu);
        // 仕様 12.3: 自由実行がブレークで止まっていれば、その命中を break で返す。
        if g_free_run_break { append_break(obj); }
        obj.append("}");
        write_object(emu, id_buf, obj);
        return true;
    }

    if tool_name == "arcl_resume" {
        session::resume(emu, win32_ui_get_ticks_ms());
        var obj: u8[>..] = [];
        obj.append("{\"status\":\"running\",");
        append_common(obj, emu);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return true;
    }

    if tool_name == "arcl_status" {
        var obj: u8[>..] = [];
        status_object(emu, obj);
        write_object(emu, id_buf, obj);
        return true;
    }

    if tool_name == "arcl_reset" {
        reset(emu);
        var obj: u8[>..] = [];
        obj.append("{");
        append_machine(obj, emu, 0, false, false);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return true;
    }

    if tool_name == "arcl_step" {
        g_free_run_break = false;
        let pc_before = emu.cpu.pc;
        let cycles = emu.step();
        var before_str: u8[>..] = []; hex_u32(pc_before, before_str);
        var after_str: u8[>..] = []; hex_u32(emu.cpu.pc, after_str);
        var sr_str: u8[>..] = []; hex_u16(emu.cpu.sr, sr_str);
        var obj: u8[>..] = [];
        // cycles: 命令にかかった CPU のクロック数 (バスウェイトを含む)。フレームは進めない。
        format(obj, "{\"stop_reason\":\"step\",\"pc_before\":\"", before_str, "\",\"pc\":\"", after_str, "\",\"sr\":\"", sr_str, "\",\"cycles\":", cycles);
        append_machine(obj, emu, 0, true, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return true;
    }

    return false;
}

// キーの名前を小文字にし、別名を仕様 12.6 の名前にそろえる。
fn canonical_key(name: const u8[:], out: u8[>..]&) {
    var low: u8[>..] = [];
    for c in name {
        if c >= 'A' && c <= 'Z' { low.push(c + 32); } else { low.push(c); }
    }
    if low == "enter" { out.append("return"); }
    else if low == "esc" { out.append("escape"); }
    else if low == "bs" { out.append("backspace"); }
    else if low == "ins" { out.append("insert"); }
    else if low == "del" { out.append("delete"); }
    else if low == "lshift" { out.append("shift"); }
    else if low == "yen" { out.append("backslash"); }
    else if low == "equal" { out.append("caret"); }
    else { out.append(low); }
}

// ジョイパッドのボタン名 (小文字、trg1 / trg2 は a / b)。
fn canonical_button(name: const u8[:], out: u8[>..]&) {
    var low: u8[>..] = [];
    for c in name {
        if c >= 'A' && c <= 'Z' { low.push(c + 32); } else { low.push(c); }
    }
    if low == "trg1" { out.append("a"); }
    else if low == "trg2" { out.append("b"); }
    else { out.append(low); }
}

fn tool_key(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var raw_name: u8[>..] = [];
    if !extract_json_str(args, "key", raw_name) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'key'");
        return;
    }
    var key_name: u8[>..] = [];
    canonical_key(raw_name, key_name);
    var act_buf: u8[>..] = [];
    if !extract_json_str(args, "action", act_buf) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'action' (press/release/tap)");
        return;
    }
    let code = input::key_code(key_name);
    if code == KEY_BLOCKED {
        write_err(emu, id_buf, "unsupported", "this key is blocked from arcl_key: it triggers a core-internal side effect (F12 opens the built-in menu, ScrollLock toggles MIDI)");
        return;
    }
    if code < 0 {
        write_err(emu, id_buf, "unknown_key", str("unknown key name '", raw_name, "'; see \"Key names for arcl_key\" in the README"));
        return;
    }
    if act_buf == "press" {
        input::key(emu, code, true);
    } else if act_buf == "release" {
        input::key(emu, code, false);
    } else if act_buf == "tap" {
        let frames = extract_json_int(args, "frames", 1);
        if frames < 1 || frames > 3600 {
            write_err(emu, id_buf, frames_code(frames), "frames must be between 1 and 3600");
            return;
        }
        // frames ちょうど押したまま進め、離す (離すためのフレームは足さない)
        session::key_tap(emu, code, frames);
        var obj: u8[>..] = [];
        format(obj, "{\"key\":\"", key_name, "\",\"action\":\"tap\",\"stop_reason\":\"frames\"");
        append_machine(obj, emu, frames, true, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    } else {
        write_err(emu, id_buf, "bad_argument", "action must be press, release, or tap");
        return;
    }
    var obj: u8[>..] = [];
    format(obj, "{\"key\":\"", key_name, "\",\"action\":\"", act_buf, "\"");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// 文字を順に打つ。キーの無い文字は打たずに数え (dropped)、残りを打つ。
fn tool_type(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var text: u8[>..] = [];
    if !extract_json_str(args, "text", text) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'text'");
        return;
    }
    if text.len > 256 {
        write_err(emu, id_buf, "limit_exceeded", "text is longer than 256 bytes");
        return;
    }
    let hold = extract_json_int(args, "frames", 2);
    if hold < 1 || hold > 3600 {
        write_err(emu, id_buf, frames_code(hold), "frames must be between 1 and 3600");
        return;
    }
    var frames_used: i32 = 0;
    var typed: i32 = 0;
    var dropped: i32 = 0;
    for i in text.len {
        if input::type_has_key(text[i]) {
            frames_used += session::type_char(emu, text[i], hold);
            typed += 1;
        } else if (text[i] & 0xC0) != 0x80 {
            dropped += 1; // UTF-8 の続きのバイトは数えない (1 文字で 1)
        }
    }
    var obj: u8[>..] = [];
    // chars_typed は v0.5 までの名前
    format(obj, "{\"typed\":", typed, ",\"dropped\":", dropped, ",\"chars_typed\":", typed);
    if frames_used > 0 { obj.append(",\"stop_reason\":\"frames\""); }
    append_machine(obj, emu, frames_used, true, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_clear_input(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    input::release_held_keys(emu);
    var obj: u8[>..] = [];
    obj.append("{\"cleared\":true");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_input_state(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    obj.append("{\"keys\":[");
    var first = true;
    // 押しているキーをすべて、arcl_key の名前で (同じキーに名前が 2 つあれば最初のもの)
    let names: const u8[:][56] = ["space", "return", "tab", "backspace", "escape", "up", "down", "left", "right",
        "shift", "ctrl", "opt1", "opt2", "home", "delete", "rollup", "rolldown", "undo", "clr", "help", "kana", "romaji",
        "code", "caps", "insert", "hiragana", "zenkaku", "break", "copy", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8",
        "f9", "f10", "xf1", "xf2", "xf3", "xf4", "xf5",
        "minus", "caret", "backslash", "at", "leftbracket", "semicolon", "colon", "rightbracket", "comma", "period", "slash", "underscore"];
    var letter: u8[1] = ['a'];
    for i in 26 {
        letter[0] = 'a' + (i as u8);
        append_named_key(emu, obj, letter[..], first);
    }
    for i in 10 {
        letter[0] = '0' + (i as u8);
        append_named_key(emu, obj, letter[..], first);
    }
    for name in names { append_named_key(emu, obj, name, first); }
    obj.append("],\"joypad\":[");
    var jfirst = true;
    for port in 2 {
        let joy = if port == 1 { emu.mmu.joy2 } else { emu.mmu.joy1 };
        if (joy & 0x01) == 0 { if !jfirst { obj.append(","); } obj.append("{\"port\":"); format(obj, port, ",\"button\":\"up\"}"); jfirst = false; }
        if (joy & 0x02) == 0 { if !jfirst { obj.append(","); } obj.append("{\"port\":"); format(obj, port, ",\"button\":\"down\"}"); jfirst = false; }
        if (joy & 0x04) == 0 { if !jfirst { obj.append(","); } obj.append("{\"port\":"); format(obj, port, ",\"button\":\"left\"}"); jfirst = false; }
        if (joy & 0x08) == 0 { if !jfirst { obj.append(","); } obj.append("{\"port\":"); format(obj, port, ",\"button\":\"right\"}"); jfirst = false; }
        if (joy & 0x20) == 0 { if !jfirst { obj.append(","); } obj.append("{\"port\":"); format(obj, port, ",\"button\":\"a\"}"); jfirst = false; }
        if (joy & 0x40) == 0 { if !jfirst { obj.append(","); } obj.append("{\"port\":"); format(obj, port, ",\"button\":\"b\"}"); jfirst = false; }
    }
    let scc .= emu.mmu.scc;
    format(obj, "],\"mouse\":{\"left\":", (scc.buttons & 1) != 0, ",\"right\":", (scc.buttons & 2) != 0,
        ",\"pending_dx\":", scc.move_x, ",\"pending_dy\":", scc.move_y, "}");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// マウス (SCC)。仕様の形 (action が move なら dx, dy、press / release / tap なら button、tap は frames 進める) と、
// v0.5 までのこの版の形 (action なしで dx, dy と left / right を 0 か 1、省けば今のまま) の両方を受け付ける。
// 動きはソフトが次にマウスを読んだときに届く。obj には閉じ括弧を付けない。frames_used に進めたフレーム数。
fn mouse_apply(emu: X68kEmulator&, args: const u8[:], obj: u8[>..]&, err: u8[>..]&, frames_used: i32&) -> bool {
    let scc .= emu.mmu.scc;
    var act: u8[>..] = [];
    if extract_json_str(args, "action", act) {
        if act == "move" {
            let dx = extract_json_int(args, "dx", 0);
            let dy = extract_json_int(args, "dy", 0);
            guard dx >= -4096 && dx <= 4096 && dy >= -4096 && dy <= 4096 else {
                err.append("dx and dy must be between -4096 and 4096");
                return false;
            }
            scc.move(dx, dy);
            format(obj, "{\"action\":\"move\",\"dx\":", dx, ",\"dy\":", dy);
            return true;
        }
        if act == "press" || act == "release" || act == "tap" {
            var btn: u8[>..] = [];
            if !extract_json_str(args, "button", btn) {
                btn.append("left");
            }
            var low: u8[>..] = [];
            canonical_button(btn, low);
            guard low == "left" || low == "right" else {
                err.append("button must be left or right");
                return false;
            }
            let frames = extract_json_int(args, "frames", 1);
            if act == "tap" && (frames < 1 || frames > 3600) {
                err.append("frames must be between 1 and 3600");
                return false;
            }
            // tap と press は dx, dy の動きも一緒に送る
            let dx = extract_json_int(args, "dx", 0);
            let dy = extract_json_int(args, "dy", 0);
            guard dx >= -4096 && dx <= 4096 && dy >= -4096 && dy <= 4096 else {
                err.append("dx and dy must be between -4096 and 4096");
                return false;
            }
            if dx != 0 || dy != 0 { scc.move(dx, dy); }
            let down = act != "release";
            var l = (scc.buttons & 1) != 0;
            var r = (scc.buttons & 2) != 0;
            if low == "left" { l = down; } else { r = down; }
            scc.set_buttons(l, r);
            if act == "tap" {
                for _ in frames { session::run_frame(emu); }
                frames_used = frames;
                if low == "left" { l = false; } else { r = false; }
                emu.mmu.scc.set_buttons(l, r);
                format(obj, "{\"action\":\"tap\",\"button\":\"", low, "\",\"stop_reason\":\"frames\",\"frames_used\":", frames);
                return true;
            }
            format(obj, "{\"action\":\"", act, "\",\"button\":\"", low, "\"");
            return true;
        }
        err.append("action must be move, press, release, or tap");
        return false;
    }
    let dx = extract_json_int(args, "dx", 0);
    let dy = extract_json_int(args, "dy", 0);
    let left = extract_json_int(args, "left", -1);
    let right = extract_json_int(args, "right", -1);
    guard dx >= -4096 && dx <= 4096 && dy >= -4096 && dy <= 4096 else {
        err.append("dx and dy must be between -4096 and 4096");
        return false;
    }
    guard left >= -1 && left <= 1 && right >= -1 && right <= 1 else {
        err.append("left and right must be 0 or 1");
        return false;
    }
    scc.move(dx, dy);
    let l = if left < 0 { (scc.buttons & 1) != 0 } else { left == 1 };
    let r = if right < 0 { (scc.buttons & 2) != 0 } else { right == 1 };
    scc.set_buttons(l, r);
    format(obj, "{\"pending_dx\":", scc.move_x, ",\"pending_dy\":", scc.move_y, ",\"left\":", l, ",\"right\":", r);
    return true;
}

fn tool_mouse(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    var err: u8[>..] = [];
    var frames_used: i32 = 0;
    if !mouse_apply(emu, args, obj, err, frames_used) {
        let over = find(err[..], "frames must be") >= 0 && extract_json_int(args, "frames", 1) > 3600;
        write_err(emu, id_buf, if over { "limit_exceeded" } else { "bad_argument" }, err);
        return;
    }
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_joypad(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var raw_btn: u8[>..] = [];
    var btn_buf: u8[>..] = [];
    if extract_json_str(args, "button", raw_btn) { canonical_button(raw_btn, btn_buf); }
    if raw_btn.len == 0 {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'button'");
        return;
    }
    var act_buf: u8[>..] = [];
    if !extract_json_str(args, "action", act_buf) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'action' (press/release/tap)");
        return;
    }
    let port = extract_json_int(args, "port", 0);
    if port != 0 && port != 1 {
        write_err(emu, id_buf, "bad_argument", "port must be 0 or 1");
        return;
    }
    let mask = input::joy_mask(btn_buf);
    if mask == 0 {
        write_err(emu, id_buf, "unknown_key", str("unknown joypad button '", raw_btn, "'; use up, down, left, right, a or b"));
        return;
    }
    var frames_used: i32 = 0;
    if act_buf == "press" || act_buf == "release" || act_buf == "tap" {
        if act_buf == "tap" {
            let frames = extract_json_int(args, "frames", 1);
            if frames < 1 || frames > 3600 {
                write_err(emu, id_buf, frames_code(frames), "frames must be between 1 and 3600");
                return;
            }
            frames_used = frames;
        }
        let pressed = act_buf == "press" || act_buf == "tap";
        if act_buf == "tap" {
            session::joy_tap(emu, port, mask, frames_used);
        } else { input::joy(emu, port, mask, pressed); }
    } else {
        write_err(emu, id_buf, "bad_argument", "action must be press, release, or tap");
        return;
    }
    var obj: u8[>..] = [];
    format(obj, "{\"port\":", port, ",\"button\":\"", btn_buf, "\",\"action\":\"", act_buf, "\"");
    append_machine(obj, emu, frames_used, act_buf == "tap", true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_command(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var command: u8[>..] = [];
    if !extract_json_str(args, "command", command) || command.len > 180 {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'command'");
        return;
    }
    for i in command.len {
        if !input::type_has_key(command[i]) {
            write_err(emu, id_buf, "bad_argument", "arcl_type failed while echoing the command");
            return;
        }
    }
    var frames_used: i32 = 0;
    let hold: i32 = 2;
    for i in command.len {
        frames_used += session::type_char(emu, command[i], hold);
    }
    var after: u8[>..] = [];
    command_line(emu, after);
    var prompt: u8[>..] = [];
    var echoed = after.len >= command.len;
    if echoed {
        for j in command.len {
            if after[after.len - command.len + j] != command[j] { echoed = false; }
        }
    }
    if echoed {
        for j2 in after.len - command.len {
            prompt.push(after[j2]);
        }
    } else {
        var before: u8[>..] = [];
        command_line(emu, before);
        prompt.append(before);
    }
    frames_used += session::type_char(emu, '\n', 2);
    var matched = false;
    while frames_used < 6000 {
        for _ in 30 { session::run_frame(emu); }
        frames_used += 30;
        var lineb: u8[>..] = [];
        command_line(emu, lineb);
        var pref = true;
        for p in prompt.len {
            if p >= lineb.len || lineb[p] != prompt[p] { pref = false; }
        }
        if pref && lineb.len <= prompt.len + 1 {
            matched = true;
            break;
        }
    }
    if !matched {
        write_err(emu, id_buf, "limit_exceeded", "timed out waiting for the prompt to return (6000 frames)");
        return;
    }
    var obj: u8[>..] = [];
    obj.append("{\"action\":\"command\"");
    append_machine(obj, emu, frames_used, true, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// arcl_input_macro のステップに使える tool。
fn macro_tool_ok(name: const u8[:]) -> bool {
    return name == "arcl_key" || name == "arcl_type" || name == "arcl_mouse" || name == "arcl_joypad" || name == "arcl_clear_input"
        || name == "arcl_run" || name == "arcl_screenshot" || name == "arcl_console_read" || name == "arcl_input_state";
}

// マクロのステップの tool を呼ぶ (macro_tool_ok のものだけ)。
fn macro_call(emu: X68kEmulator&, name: const u8[:], args: const u8[:], id_buf: const u8[:]) {
    if name == "arcl_key" { tool_key(emu, args, id_buf); }
    else if name == "arcl_type" { tool_type(emu, args, id_buf); }
    else if name == "arcl_mouse" { tool_mouse(emu, args, id_buf); }
    else if name == "arcl_joypad" { tool_joypad(emu, args, id_buf); }
    else if name == "arcl_clear_input" { tool_clear_input(emu, args, id_buf); }
    else if name == "arcl_input_state" { tool_input_state(emu, args, id_buf); }
    else if name == "arcl_screenshot" { tool_screenshot(emu, args, id_buf); }
    else if name == "arcl_console_read" { tool_console_read(emu, args, id_buf); }
    else { control_call(emu, name, args, id_buf); }
}

// ステップ 1 つを tool の名前と引数に分ける。正しい形は {"tool": "arcl_key", "args": {...}}。
// v0.5 までの {"tool": ..., 平らな引数} と {"op": "key", 平らな引数} も受け付ける。
fn macro_parse(step: const u8[:], name: u8[>..]&, err: u8[>..]&) -> const u8[:], bool {
    if step.len == 0 || step[0] != '{' {
        err.append("each step must be a JSON object {\"tool\": ..., \"args\": {...}}");
        return step, false;
    }
    if extract_json_str(step, "tool", name) {
        let inner, has_args = json_member(step, "args");
        if has_args {
            if inner.len == 0 || inner[0] != '{' {
                err.append("'args' must be an object");
                return step, false;
            }
            return inner, true;
        }
        return step, true;
    }
    var op: u8[>..] = [];
    if extract_json_str(step, "op", op) {
        name.append("arcl_");
        name.append(op);
        return step, true;
    }
    err.append("each step needs a string 'tool' field");
    return step, false;
}

// ステップが進めるフレーム数の見込み (上限の検査用)。
fn macro_frames(name: const u8[:], args: const u8[:]) -> i64 {
    if name == "arcl_run" { return extract_json_int(args, "frames", 1); }
    if name == "arcl_type" {
        var text: u8[>..] = [];
        extract_json_str(args, "text", text);
        let per: i64 = extract_json_int(args, "frames", 2);
        return text.len * per;
    }
    var act: u8[>..] = [];
    if extract_json_str(args, "action", act) && act == "tap" { return extract_json_int(args, "frames", 1); }
    return 0;
}

fn write_macro_reply(emu: X68kEmulator&, id_buf: const u8[:], completed: i32, frames_used: i32, results: const u8[:], images: const u8[:],
    failed: i32, code: const u8[:], message: const u8[:]) {
    var obj: u8[>..] = [];
    format(obj, "{\"steps_completed\":", completed, ",\"frames_used\":", frames_used, ",\"results\":[", results, "]");
    if failed >= 0 {
        format(obj, ",\"failed_step\":", failed, ",\"error\":{\"code\":\"", code, "\",\"message\":");
        json_append_quoted(obj, message);
        obj.append("}");
    } else if frames_used > 0 {
        obj.append(",\"stop_reason\":\"frames\"");
    }
    obj.append(",");
    append_common(obj, emu);
    obj.append("}");
    if failed >= 0 {
        write_result(id_buf, obj, images, true);
    } else {
        write_object_images(emu, id_buf, obj, images);
    }
}

// 入力の手順をまとめて実行する (仕様 12.7)。先に全部のステップを調べ、おかしなものがあれば何もせずに
// failed_step を返す。実行中にステップが失敗したら、そこで止めて failed_step と error を返す。
fn tool_input_macro(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let list, found = json_member(args, "steps");
    if !found {
        write_err(emu, id_buf, "bad_argument", "missing required array field 'steps'");
        return;
    }
    var steps: const u8[:][>..] = [];
    if !json_elements(list, steps) {
        write_err(emu, id_buf, "bad_argument", "'steps' must be an array");
        return;
    }
    if steps.len > 16 {
        write_macro_reply(emu, id_buf, 0, 0, "", "", 16, "limit_exceeded", "too many steps; max is 16 per arcl_input_macro call");
        return;
    }
    // 調べる
    var budget: i64 = 0;
    for i in steps.len {
        var name: u8[>..] = [];
        var err: u8[>..] = [];
        let sargs, ok = macro_parse(steps[i], name, err);
        var code = "bad_argument";
        if ok && !macro_tool_ok(name) {
            err.append(str("'", name, "' cannot be a macro step (use arcl_key, arcl_type, arcl_mouse, arcl_joypad, arcl_clear_input, arcl_run, arcl_screenshot, arcl_console_read or arcl_input_state)"));
        } else if ok && !layer_allows(name) {
            code = "layer_disabled";
            err.append(str("'", name, "' is not enabled via --mcp-layers"));
        } else if ok {
            var bad: u8[>..] = [];
            if arg_type_error(sargs, bad) || bad_number(sargs, bad) {
                err.append(bad);
            } else {
                budget += macro_frames(name, sargs);
                if budget > 10000 {
                    code = "limit_exceeded";
                    err.append("macro would exceed the 10000 total-frame budget");
                }
            }
        }
        if err.len > 0 {
            write_macro_reply(emu, id_buf, 0, 0, "", "", i as i32, code, err);
            return;
        }
    }
    // 実行する。各ステップの応答は書き出さずに受け取る。
    var results: u8[>..] = [];
    var images: u8[>..] = [];
    var frames_used: i32 = 0;
    var completed: i32 = 0;
    var failed: i32 = -1;
    var code: u8[>..] = [];
    var message: u8[>..] = [];
    g_capture_on = true;
    for i in steps.len {
        var name: u8[>..] = [];
        var err: u8[>..] = [];
        let sargs, _ = macro_parse(steps[i], name, err);
        g_cap_ok = false;
        g_cap_payload.clear();
        g_cap_images.clear();
        macro_call(emu, name, sargs, id_buf);
        if i != 0 { results.append(","); }
        if g_cap_payload.len > 0 { results.append(g_cap_payload); } else { results.append("null"); }
        frames_used += extract_json_int(g_cap_payload, "frames_used", 0);
        if g_cap_images.len > 0 {
            if images.len > 0 { images.append(","); }
            images.append(g_cap_images);
        }
        if !g_cap_ok {
            failed = i as i32;
            code.append(g_cap_code);
            message.append(g_cap_message);
            break;
        }
        completed += 1;
    }
    g_capture_on = false;
    write_macro_reply(emu, id_buf, completed, frames_used, results, images, failed, code, message);
}

// 入力系のツール (L0 / L1)。1 ツール 1 関数。
fn input_call(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    if tool_name == "arcl_key" {
        tool_key(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_type" {
        tool_type(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_clear_input" {
        tool_clear_input(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_input_state" {
        tool_input_state(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_joypad" {
        tool_joypad(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_mouse" {
        tool_mouse(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_command" {
        tool_command(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_input_macro" {
        tool_input_macro(emu, args, id_buf);
        return true;
    }
    return false;
}

// 触れてよいフォルダを足す。フォルダが無ければ false。
fn add_allow_root(dir: const u8[:]) -> bool {
    var full: u8[HOST_PATH_BYTES] = [0; HOST_PATH_BYTES];
    if c_path_in_root(dir, dir, full[0], HOST_PATH_BYTES) == 0 { return false; }
    let len = c_full_path(dir, full[0], HOST_PATH_BYTES);
    if len <= 0 { return false; }
    g_allow_roots.append(full[..len]);
    g_allow_roots.push('\n');
    return true;
}

// クライアントが渡した path を絶対パスにする。許したフォルダの外なら err に理由を入れて false (仕様 5.4)。
// 相対パスは、最初に許したフォルダ (既定は作業フォルダ) から数える。
fn resolve_path(path: const u8[:], out: u8[>..]&, err: u8[>..]&) -> bool {
    var full: u8[HOST_PATH_BYTES] = [0; HOST_PATH_BYTES];
    let roots: const u8[:] = if g_allow_roots.len > 0 { g_allow_roots[..] } else { ".\n" };
    var start: i64 = 0;
    var unresolved = false;
    for i in roots.len {
        if roots[i] != '\n' { continue; }
        let r = c_path_in_root(path, roots[start..i], full[0], HOST_PATH_BYTES);
        start = i + 1;
        if r == 0 { unresolved = true; }
        if r == 1 {
            var n: i64 = 0;
            while n < HOST_PATH_BYTES && full[n] != 0 { n += 1; }
            out.append(full[..n]);
            return true;
        }
    }
    err.append(if unresolved { "the path could not be resolved (too long, or its folder does not exist)" }
        else { "path is outside the folders this server may use (start it with --arcl-allow-root DIR; the default is its working directory)" });
    return false;
}

// resolve_path の失敗に付ける code
fn path_code(err: const u8[:]) -> const u8[:] {
    return if find(err, "path is outside") >= 0 { "path_denied" } else { "bad_argument" };
}

// 名前付きスロットのフォルダ。--arcl-state-dir が無ければ実行ファイルの隣の arcl-state。
fn state_dir() -> const u8[:] {
    if g_state_dir.len == 0 {
        var base: u8[>..] = [];
        resource_dir(base); // 末尾に区切りが付く。取れなければ作業ディレクトリ
        g_state_dir.append(base);
        g_state_dir.append("arcl-state");
    }
    return g_state_dir[..];
}

fn set_state_dir(dir: const u8[:]) {
    g_state_dir.clear();
    g_state_dir.append(dir);
}

// 仕様 12.9 の名前: [A-Za-z0-9_-]{1,64}
fn slot_name_ok(name: const u8[:]) -> bool {
    if name.len < 1 || name.len > 64 { return false; }
    for c in name {
        let ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
        if !ok { return false; }
    }
    return true;
}

// slot と path から、状態のファイルを決める。slot は名前 (v0.5 までの整数 0-9 は名前 "0".."9" として受ける)。
// どちらも無ければ v0.5 までと同じく slot "0"。両方あるのは、v0.5 の形 (整数の slot と path) だけ受け、path を使う。
// 戻り値: うまくいったか。name に slot の名前 (path だけなら空)、file にファイル、err に理由。
fn state_target(args: const u8[:], name: u8[>..]&, file: u8[>..]&, err: u8[>..]&) -> bool {
    let value, has_slot = json_member(args, "slot");
    var path: u8[>..] = [];
    let has_path = extract_json_str(args, "path", path);
    var slot_is_int = false;
    if has_slot {
        if value[0] == '"' {
            extract_json_str(args, "slot", name);
            if !slot_name_ok(name) {
                err.append("slot must be a name of 1 to 64 letters, digits, '_' or '-'");
                return false;
            }
        } else {
            let n = extract_json_int(args, "slot", -1);
            if n < 0 || n > 9 {
                err.append("an integer slot (the v0.5 form) must be 0 to 9; use a name such as \"title\"");
                return false;
            }
            format(name, n);
            slot_is_int = true;
        }
    }
    if has_path {
        if path.len == 0 {
            err.append("path must not be empty");
            return false;
        }
        if has_slot && !slot_is_int {
            err.append("give either slot (a name) or path, not both");
            return false;
        }
        name.clear();
        return resolve_path(path, file, err);
    }
    if !has_slot { name.append("0"); }
    file.append(state_dir());
    file.push('/');
    file.append(name);
    file.append(".x68s");
    return true;
}

fn state_reply(emu: X68kEmulator&, id_buf: const u8[:], name: const u8[:], file: const u8[:]) {
    var obj: u8[>..] = [];
    obj.append("{");
    if name.len > 0 {
        obj.append("\"slot\":");
        json_append_quoted(obj, name);
        obj.append(",");
    }
    obj.append("\"path\":");
    json_append_quoted(obj, file);
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// 状態をファイルに書く (仕様 12.9)。同じ名前なら上書き。プロセスが終わっても残る。
fn tool_save_state(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var name: u8[>..] = [];
    var file: u8[>..] = [];
    var err: u8[>..] = [];
    if !state_target(args, name, file, err) {
        write_err(emu, id_buf, path_code(err), err);
        return;
    }
    if name.len > 0 && !make_dir(state_dir()) {
        write_err(emu, id_buf, "internal", str("could not create the state folder ", state_dir()));
        return;
    }
    if !session::save(emu, ARCL_FILE_SLOT) {
        write_err(emu, id_buf, "internal", "failed to allocate save-state buffer");
        return;
    }
    let ok = state::save_file(STATE_SLOT, ARCL_FILE_SLOT, file);
    state::drop(STATE_SLOT, ARCL_FILE_SLOT);
    if !ok {
        write_err(emu, id_buf, "internal", str("the state file could not be written: ", file));
        return;
    }
    state_reply(emu, id_buf, name, file);
}

fn tool_load_state(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var name: u8[>..] = [];
    var file: u8[>..] = [];
    var err: u8[>..] = [];
    if !state_target(args, name, file, err) {
        write_err(emu, id_buf, path_code(err), err);
        return;
    }
    let e = session::load_file(emu, ARCL_FILE_SLOT, file);
    state::drop(STATE_SLOT, ARCL_FILE_SLOT);
    if e == state::StateFileError.Unreadable {
        write_err(emu, id_buf, "not_found", str("no saved state at ", file));
        return;
    }
    if e == state::StateFileError.WrongVersion {
        var msg: u8[>..] = [];
        state::version_error_text(msg);
        write_err(emu, id_buf, "bad_argument", msg);
        return;
    }
    if e != state::StateFileError.None {
        write_err(emu, id_buf, "bad_argument", state::file_error_text(e));
        return;
    }
    state_reply(emu, id_buf, name, file);
}

fn tool_rewind(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var act: u8[>..] = [];
    if !extract_json_str(args, "action", act) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'action' (enable/disable/status/rewind)");
        return;
    }
    if act == "enable" {
        let interval = extract_json_int(args, "interval", 60);
        if interval < 10 || interval > 36000 {
            write_err(emu, id_buf, "bad_argument", "interval must be between 10 and 36000");
            return;
        }
        session::rewind_enable(emu, interval);
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"enable\",\"interval\":", interval, ",\"depth\":8");
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act == "disable" {
        session::rewind_disable(emu);
        var obj: u8[>..] = [];
        obj.append("{\"action\":\"disable\"");
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act == "status" {
        let on = if emu.session.rewind_on { "true" } else { "false" };
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"status\",\"enabled\":", on, ",\"interval\":", emu.session.rewind_interval, ",\"depth\":8,\"entries\":", emu.session.rewind_count, ",\"total_bytes\":", state::total(STATE_REWIND));
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act == "rewind" {
        let steps = extract_json_int(args, "steps", 1);
        if steps < 1 || steps > emu.session.rewind_count {
            write_err(emu, id_buf, "not_found", "not enough rewind history for that many steps");
            return;
        }
        if !session::rewind_restore(emu, steps) {
            write_err(emu, id_buf, "internal", "core failed to restore rewind snapshot");
            return;
        }
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"rewind\",\"steps\":", steps);
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    write_err(emu, id_buf, "bad_argument", "action must be enable, disable, status, or rewind");
}

fn tool_speed(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let nom = emu::nominal_fps(emu.mmu);
    let fps, pct, running = session::speed(emu, win32_ui_get_ticks_ms());
    let run = if running { "true" } else { "false" };
    var obj: u8[>..] = [];
    // measuring: arcl_resume のあとの実測中か (running は共通欄にある)
    format(obj, "{\"measuring\":", run, ",\"fps\":", fps, ",\"nominal_fps\":", nom, ",\"speed_percent\":", pct);
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_snapshot(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var act: u8[>..] = [];
    if !extract_json_str(args, "action", act) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'action' (save/load/delete/list)");
        return;
    }
    if act == "list" {
        var obj: u8[>..] = [];
        obj.append("{\"action\":\"list\",\"snapshots\":[");
        var first = true;
        for i: i32 in 32 {
            if state::saved(STATE_SNAPSHOT, i) {
                if !first { obj.append(","); }
                first = false;
                var name: u8[>..] = [];
                session::snapshot_name(emu, i, name);
                var quoted: u8[>..] = [];
                json_append_quoted(quoted, name);
                format(obj, "{\"name\":", quoted, ",\"frame\":", state::frame(STATE_SNAPSHOT, i), ",\"bytes\":", state::bytes(STATE_SNAPSHOT, i), "}");
            }
        }
        format(obj, "],\"total_bytes\":", state::total(STATE_SNAPSHOT));
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    var name: u8[>..] = [];
    // name が正で、slot と snapshot_name は別名。action の create / restore も save / load の別名
    let have_name = extract_json_str(args, "name", name) || extract_json_str(args, "slot", name) || extract_json_str(args, "snapshot_name", name);
    if !have_name || name.len == 0 || name.len > 63 {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'name' (1 to 63 bytes)");
        return;
    }
    if act == "save" || act == "create" {
        let idx = session::snapshot_create(emu, name);
        if idx == SNAPSHOT_FULL {
            write_err(emu, id_buf, "limit_exceeded", "snapshot table is full (max 32) - delete one first");
            return;
        }
        if idx < 0 {
            write_err(emu, id_buf, "internal", "failed to allocate snapshot buffer");
            return;
        }
        var quoted: u8[>..] = [];
        json_append_quoted(quoted, name);
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"", act, "\",\"name\":", quoted, ",\"bytes\":", state::bytes(STATE_SNAPSHOT, idx), ",\"total_bytes\":", state::total(STATE_SNAPSHOT));
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    let idx = session::snapshot_find(emu, name);
    if idx < 0 {
        write_err(emu, id_buf, "not_found", "no snapshot with that name");
        return;
    }
    if act == "load" || act == "restore" {
        if !session::snapshot_restore(emu, name) {
            write_err(emu, id_buf, "internal", "core failed to restore state (incompatible snapshot?)");
            return;
        }
        var quoted: u8[>..] = [];
        json_append_quoted(quoted, name);
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"", act, "\",\"name\":", quoted);
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act == "delete" {
        session::snapshot_delete(emu, name);
        var quoted: u8[>..] = [];
        json_append_quoted(quoted, name);
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"delete\",\"name\":", quoted, ",\"total_bytes\":", state::total(STATE_SNAPSHOT));
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    write_err(emu, id_buf, "bad_argument", "action must be save, load, delete, or list (create and restore are aliases of save and load)");
}

fn checkpoint_call(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    if tool_name == "arcl_save_state" {
        tool_save_state(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_load_state" {
        tool_load_state(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_rewind" {
        tool_rewind(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_speed" {
        tool_speed(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_snapshot" {
        tool_snapshot(emu, args, id_buf);
        return true;
    }
    return false;
}

fn tools_list(id_buf: const u8[:]) {
    // この関数は tools/gen_tools.py で作ったもの。tool を足すときは表を直して作り直す。
    var resp: u8[>..] = [];
    format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"result\":{\"tools\":[");
    var first = true;
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_run\",\"description\":\"Common (arcl). Advance by frames (default 1) and stay paused. Reply: frames_used and stop_reason (frames, breakpoint, text_match). until_break (default false, needs L2) stops when an arcl_breakpoint entry fires: exec before the instruction at its address, read/write/access after the instruction (or DMA) that touched its range; the reply then has break {id,type,pc,address,size,value,is_write,description}. Without until_break a hit does not stop the run. text_match (needs L1) stops when that text newly appears on the console after the call (text already on screen does not match).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":36000},\"until_break\":{\"type\":\"boolean\"},\"text_match\":{\"type\":\"string\"}}}}");
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_pause\",\"description\":\"Common (arcl). Pause continuous emulation (started by arcl_resume).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_resume\",\"description\":\"Common (arcl). Run the machine continuously in real time until arcl_pause, a tool that advances frames, or a breakpoint or watchpoint hit (the machine then stays paused and arcl_status and arcl_pause carry the hit as break).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_status\",\"description\":\"Common (arcl). Machine status: arcl_spec, server, layers, fps (of the real machine), screen {width,height}, features, cpu and state_dir, plus the common fields.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_reset\",\"description\":\"Common (arcl). Reset the X68000 (CPU and devices). The machine stays paused.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_save_state\",\"description\":\"Common (arcl). Save the whole machine. slot is a name ([A-Za-z0-9_-], 1-64 chars) stored as <slot>.x68s in the server state folder (--arcl-state-dir, default arcl-state beside the executable); it survives the process and the same name is overwritten. Or give path (a host file inside an --arcl-allow-root folder) instead of slot. Reply: slot and path. The old integer slots 0-9 are read as the names \\\"0\\\"..\\\"9\\\"; with no argument the name is \\\"0\\\".\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"slot\":{\"type\":\"string\",\"pattern\":\"^[A-Za-z0-9_-]{1,64}$\"},\"path\":{\"type\":\"string\"}}}}");
    if !first { resp.append(","); }
    first = false;
    resp.append("{\"name\":\"arcl_load_state\",\"description\":\"Common (arcl). Restore a state saved by arcl_save_state: slot (a name) or path, as there. Reply: slot and path. A missing slot is not_found.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"slot\":{\"type\":\"string\",\"pattern\":\"^[A-Za-z0-9_-]{1,64}$\"},\"path\":{\"type\":\"string\"}}}}");
    if (g_mcp_layers & MCP_LAYER_L0) != 0 {
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_screenshot\",\"description\":\"Common (arcl). The current frame as an MCP image block (PNG; inline, default true; inline false leaves it out), optionally cropped to x/y/w/h, scaled by an integer factor (nearest neighbour), with magenta gridlines every grid source dots (true = 8; needs scale>=2); path also writes a file inside an --arcl-allow-root folder (PNG if it ends in .png, otherwise BMP). Payload: source_width source_height x y w h scale width height (+path). Works right after arcl_load_state. Does not advance the machine.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"integer\",\"minimum\":0},\"y\":{\"type\":\"integer\",\"minimum\":0},\"w\":{\"type\":\"integer\",\"minimum\":1},\"h\":{\"type\":\"integer\",\"minimum\":1},\"scale\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":16},\"grid\":{\"type\":[\"integer\",\"boolean\"],\"minimum\":0},\"path\":{\"type\":\"string\"},\"inline\":{\"type\":\"boolean\"}}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_key\",\"description\":\"Common (arcl). Press, release or tap one keyboard key. Key names are case-insensitive and replies use lower case: a-z 0-9 return(enter) space escape(esc) backspace(bs) tab shift ctrl up down left right home insert(ins) delete(del) f1-f10 minus caret(equal) backslash(yen) at leftbracket rightbracket semicolon colon comma period slash underscore, and the X68000 keys kana xf1-xf5 undo help rollup rolldown clr opt1 opt2 romaji code caps hiragana zenkaku break copy. tap holds the key for exactly frames frames (default 1), then releases it; frames_used == frames.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"key\":{\"type\":\"string\"},\"action\":{\"type\":\"string\",\"enum\":[\"press\",\"release\",\"tap\"]},\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3600}},\"required\":[\"key\",\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_type\",\"description\":\"Common (arcl). Type text (ASCII) key by key, each held frames frames (default 2). Characters with no key are skipped. Reply: typed, dropped (character counts) and frames_used.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3600}},\"required\":[\"text\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_clear_input\",\"description\":\"Common (arcl). Release every held key, joypad button and mouse button, and drop any undelivered mouse motion. Does not advance the machine.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_joypad\",\"description\":\"Common (arcl). Press, release or tap a joypad button on port 0 or 1 (0-based, default 0). Buttons: up down left right a b (trg1/trg2 are aliases of a/b). tap holds it for exactly frames frames (default 1).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"port\":{\"type\":\"integer\",\"minimum\":0,\"maximum\":1},\"button\":{\"type\":\"string\",\"enum\":[\"up\",\"down\",\"left\",\"right\",\"a\",\"b\"]},\"action\":{\"type\":\"string\",\"enum\":[\"press\",\"release\",\"tap\"]},\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3600}},\"required\":[\"button\",\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_mouse\",\"description\":\"Common (arcl). Mouse. move adds dx, dy (right and down are positive) and does not advance time; press/release holds or releases button (left/right, default left); tap presses, advances frames frames (default 1) and releases. The motion reaches the program the next time it reads the mouse.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"move\",\"press\",\"release\",\"tap\"]},\"dx\":{\"type\":\"integer\"},\"dy\":{\"type\":\"integer\"},\"button\":{\"type\":\"string\",\"enum\":[\"left\",\"right\"]},\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3600}},\"required\":[\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_input_state\",\"description\":\"Common (arcl). Held keys (keys, canonical names), held joypad buttons (joypad, a list of {port, button}) and the mouse buttons and undelivered motion (mouse). Does not advance the machine.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_input_macro\",\"description\":\"Common (arcl). Run up to 16 steps in order, each {\\\"tool\\\": \\\"arcl_key\\\", \\\"args\\\": {...}} with args as the single tool takes them. Step tools: arcl_key arcl_type arcl_mouse arcl_joypad arcl_clear_input arcl_run arcl_screenshot arcl_console_read arcl_input_state. At most 10000 frames in all. Every step is checked before any runs. Reply: steps_completed, frames_used (total), results (each step reply); on failure also failed_step (0-based) and error.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"steps\":{\"type\":\"array\",\"maxItems\":16,\"items\":{\"type\":\"object\",\"properties\":{\"tool\":{\"type\":\"string\"},\"args\":{\"type\":\"object\"}},\"required\":[\"tool\"]}}},\"required\":[\"steps\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_audio_record\",\"description\":\"Common (arcl). Record the sound output (44100 Hz stereo s16) while advancing frames frames (1-3600). Reply: frames_used peak rms silent first_sound_sample (null when silent) rate samples, and path when path is given (WAV, inside an --arcl-allow-root folder).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3600},\"path\":{\"type\":\"string\"}}}}");
    }
    if (g_mcp_layers & MCP_LAYER_L1) != 0 {
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_console_read\",\"description\":\"Common (arcl). Read the visible text screen (TVRAM decoded with the CG ROM font). Reply: lines (one string per row), text (the rows joined by newlines), cols, rows.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_mount\",\"description\":\"Common (arcl). Insert (path, inside an --arcl-allow-root folder) or eject the floppy disk image in the second drive.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"insert\",\"eject\"]},\"path\":{\"type\":\"string\"}},\"required\":[\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_command\",\"description\":\"Common (arcl). Type a command line, press Return and wait (up to 6000 frames) for the Human68k prompt to come back.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"command\":{\"type\":\"string\"}},\"required\":[\"command\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_host_dir\",\"description\":\"Common (arcl). List a host directory inside an --arcl-allow-root folder (default: the working directory; no .. allowed).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}}");
    }
    if (g_mcp_layers & MCP_LAYER_L2) != 0 {
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_registers\",\"description\":\"Common (arcl). Read the CPU registers (d0-d7 a0-a7 pc sr sp usp ssp) as 0x hex strings.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_read_mem\",\"description\":\"Common (arcl). Read length bytes (default 16, max 65536) from address. Reply: address and data (lower-case hex).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"address\":{\"type\":[\"integer\",\"string\"],\"description\":\"JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused\"},\"length\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":65536}},\"required\":[\"address\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_step\",\"description\":\"Common (arcl). Execute one CPU instruction (stop_reason step). Does not count as a frame.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_disasm\",\"description\":\"Common (arcl). Disassemble count (default 8, max 256) instructions from address (default PC). Each entry of instructions has address, bytes, text and length; the first is also given at the top level. Does not advance the machine.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"address\":{\"type\":[\"integer\",\"string\"],\"description\":\"JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused\"},\"count\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":256}}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_breakpoint\",\"description\":\"Common (arcl). add/remove/clear/list up to 8 breakpoints and memory watchpoints. add takes type exec/read/write/access, address and length (default 1) and returns id; remove takes id; list returns breakpoints. They stop only arcl_run with until_break and x68k_run_ahead.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"add\",\"remove\",\"clear\",\"list\"]},\"type\":{\"type\":\"string\",\"enum\":[\"exec\",\"read\",\"write\",\"access\"]},\"address\":{\"type\":[\"integer\",\"string\"],\"description\":\"JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused\"},\"length\":{\"type\":\"integer\",\"minimum\":1},\"id\":{\"type\":\"integer\"}},\"required\":[\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_write_mem\",\"description\":\"Common (arcl). Write data (lower-case hex bytes, e.g. \\\"deadbeef\\\") to memory at address.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"address\":{\"type\":[\"integer\",\"string\"],\"description\":\"JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused\"},\"data\":{\"type\":\"string\"}},\"required\":[\"address\",\"data\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_write_registers\",\"description\":\"Common (arcl). Set CPU registers by name (d0-d7, a0-a7, pc, sr, sp, usp, ssp); values are integers or 0x hex strings.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{},\"additionalProperties\":{\"type\":[\"integer\",\"string\"],\"description\":\"JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused\"}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_stack\",\"description\":\"Common (arcl). Read count (default 16) long words at the stack pointer.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"count\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":256}}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"x68k_run_ahead\",\"description\":\"Machine-specific (x68k). Run copies of the machine ahead on worker threads without changing it; variants run in parallel with different held keys or joypad buttons. Was arcl_run_ahead (that name still works).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"frames\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3600},\"keys\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"buttons\":{\"type\":\"array\",\"items\":{\"type\":\"string\"}},\"path\":{\"type\":\"string\"},\"variants\":{\"type\":\"array\",\"items\":{\"type\":\"object\"}}},\"required\":[\"frames\"]}}");
    }
    if (g_mcp_layers & MCP_LAYER_L3) != 0 {
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_video\",\"description\":\"Common (arcl). Read CRTC and text/graphic scroll geometry.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_palette\",\"description\":\"Common (arcl). Read the graphic and text palettes.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_sprites\",\"description\":\"Common (arcl). Read the sprite and BG registers.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_dma\",\"description\":\"Common (arcl). Read the DMAC channels.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_irq\",\"description\":\"Common (arcl). Read the MFP and IOC interrupt state.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_vram\",\"description\":\"Common (arcl). Read GVRAM or TVRAM bytes (region gvram/tvram, address, length).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"region\":{\"type\":\"string\",\"enum\":[\"gvram\",\"tvram\"]},\"address\":{\"type\":[\"integer\",\"string\"],\"description\":\"JSON integer, or hex string with 0x, $ or a trailing h; a bare string is refused\"},\"length\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":65536}},\"required\":[\"region\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"x68k_opm\",\"description\":\"Machine-specific (x68k). Read the OPM (YM2151) register write shadow.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"x68k_n3d\",\"description\":\"Machine-specific (x68k). The native 3D extension (Olivia, MMIO 0xeb5000): last_frame gives polys_drawn and pixels_drawn for the frame last drawn, after near-plane clipping and backface culling, and overdraw_x100 = pixels_drawn / viewport area x100. Also reports the viewport and z-buffer, projection (center, focal Q8.8, near Q16.16), light, fog, the 3x4 Q16.16 view matrix and every loaded model slot. timing counts PRESENTs consumed by the rasterizer; host metrics reset on load. N3D is in the save state. Does not advance the machine.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{},\"additionalProperties\":false}}");
    }
    if (g_mcp_layers & MCP_LAYER_L4) != 0 {
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_snapshot\",\"description\":\"Common (arcl). Named in-memory snapshots (action save/load/delete/list; create and restore are aliases of save and load; name, with the aliases slot and snapshot_name). They do not survive the process; use arcl_save_state for that.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"save\",\"load\",\"delete\",\"list\",\"create\",\"restore\"]},\"name\":{\"type\":\"string\"},\"slot\":{\"type\":\"string\"},\"snapshot_name\":{\"type\":\"string\"}},\"required\":[\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_rewind\",\"description\":\"Common (arcl). Frame-interval rewind ring (action enable/disable/status/rewind, interval, steps).\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"action\":{\"type\":\"string\",\"enum\":[\"enable\",\"disable\",\"status\",\"rewind\"]},\"interval\":{\"type\":\"integer\",\"minimum\":10,\"maximum\":36000},\"steps\":{\"type\":\"integer\",\"minimum\":1}},\"required\":[\"action\"]}}");
        if !first { resp.append(","); }
        first = false;
        resp.append("{\"name\":\"arcl_speed\",\"description\":\"Common (arcl). Frames per wall-clock second since arcl_resume, and the nominal rate.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{}}}");
    }
    resp.append("]}}");
    c_io_write_line(resp[0], resp.len as i32);
}

// スクリーンショットの本体。arcl_screenshot と arcl_input_macro の screenshot で共有する。
// 切り出し (x/y/w/h)、整数倍の拡大 (scale、最近傍だけなので色は作らない)、grid の線 (マゼンタ、
// 元の画面の grid ドットごと)。path を付けるとファイルに書き (.png なら PNG、それ以外は BMP)、
// inline (既定 true) なら PNG を base64 で image_png_base64 に入れる。obj には閉じ括弧を付けない。
fn screenshot_into(emu: X68kEmulator&, args: const u8[:], obj: u8[>..]&, err: u8[>..]&, images: u8[>..]&) -> bool {
    if !emu.ppu.frame_ready {
        // 状態を戻した直後やリセットの直後は、まだ描いたフレームが無い。いまの VRAM と
        // レジスタから 1 枚描き直す (仕様 12.8: load の直後でも撮れること)。機械は進めない。
        emu.ppu.begin_frame(emu.mmu);
        for sy in emu.ppu.screen_h { emu.ppu.draw_line(emu.mmu, sy); }
    }
    let have_x = json_has(args, "x");
    let have_y = json_has(args, "y");
    let have_w = json_has(args, "w");
    let have_h = json_has(args, "h");
    if (have_x || have_y || have_w || have_h) && !(have_x && have_y && have_w && have_h) {
        err.append("specify all of x,y,w,h together, or none for the full frame");
        return false;
    }
    let sw = emu.ppu.screen_w;
    let sh = emu.ppu.screen_h;
    var x = 0;
    var y = 0;
    var w = sw;
    var h = sh;
    if have_x {
        x = extract_json_int(args, "x", -1);
        y = extract_json_int(args, "y", -1);
        w = extract_json_int(args, "w", 0);
        h = extract_json_int(args, "h", 0);
    }
    if x < 0 || y < 0 || w <= 0 || h <= 0 || x + w > sw || y + h > sh {
        err.append("crop rectangle out of bounds of the current frame");
        return false;
    }
    let scale = extract_json_int(args, "scale", 1);
    if scale < 1 || scale > 16 {
        err.append("scale must be between 1 and 16");
        return false;
    }
    // grid は元の画面のドット数。true は 8、false は線なし
    var grid = if extract_json_bool(args, "grid", false) { 8 } else { extract_json_int(args, "grid", 0) };
    if grid > 0 && scale < 2 {
        err.append("grid requires scale >= 2");
        return false;
    }
    if grid < 0 { grid = 0; }
    let ow = w * scale;
    let oh = h * scale;
    let out_w: i64 = ow;
    if out_w * oh > 480000 {
        err.append("scaled output too large; crop with x/y/w/h or reduce scale");
        return false;
    }
    let want_inline = extract_json_bool(args, "inline", true);
    var path_buf: u8[>..] = [];
    var asked: u8[>..] = [];
    let have_path = extract_json_str(args, "path", asked);
    if have_path && !resolve_path(asked, path_buf, err) { return false; }

    var px: u32[>..] = [];
    for oy in 0..oh {
        let src = (y + oy / scale) * sw + x;
        for ox in 0..ow { px.push(emu.ppu.fb[src + ox / scale]); }
    }
    if grid > 0 {
        var gx = 0;
        while gx <= w && gx * scale < ow {
            for oy in 0..oh { px[oy * ow + gx * scale] = 0xFFFF00FF; }
            gx += grid;
        }
        var gy = 0;
        while gy <= h && gy * scale < oh {
            for ox in 0..ow { px[gy * scale * ow + ox] = 0xFFFF00FF; }
            gy += grid;
        }
    }
    if have_path && !output::save_pixels(path_buf[..], px[..], ow, oh) {
        err.append("failed to write screenshot to path");
        return false;
    }
    format(obj, "{\"source_width\":", sw, ",\"source_height\":", sh, ",\"x\":", x, ",\"y\":", y, ",\"w\":", w, ",\"h\":", h,
        ",\"scale\":", scale, ",\"width\":", ow, ",\"height\":", oh);
    if have_path {
        obj.append(",\"path\":");
        json_append_quoted(obj, path_buf);
    }
    // 画像は MCP の画像ブロックで返す (仕様 12.8)。inline が false なら付けない。
    if want_inline {
        var png: u8[>..] = [];
        output::png_bytes(px[..], ow, oh, png);
        images.append("{\"type\":\"image\",\"mimeType\":\"image/png\",\"data\":\"");
        base64::encode(images, png[..]);
        images.append("\"}");
    }
    return true;
}

fn tool_screenshot(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    var err: u8[>..] = [];
    var images: u8[>..] = [];
    if !screenshot_into(emu, args, obj, err, images) {
        let code = if find(err[..], "too large") >= 0 { "limit_exceeded" } else if find(err[..], "failed to write") >= 0 { "internal" } else { path_code(err) };
        write_err(emu, id_buf, code, err);
        return;
    }
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object_images(emu, id_buf, obj, images);
}

fn tool_console_read(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var txt: u8[>..] = [];
    console_decode(emu, txt);
    var obj: u8[>..] = [];
    var quoted: u8[>..] = [];
    json_append_quoted(quoted, txt);
    format(obj, "{\"cols\":", g_console_cols, ",\"rows\":", g_console_rows, ",\"text\":", quoted, ",\"lines\":[");
    // lines: 1 行ずつ (仕様 12.8)。末尾の改行の後ろは行にしない。
    var start: i64 = 0;
    var first = true;
    for i in txt.len {
        if txt[i] == 10 {
            if !first { obj.append(","); }
            json_append_quoted(obj, txt[start..i]);
            first = false;
            start = i + 1;
        }
    }
    if start < txt.len {
        if !first { obj.append(","); }
        json_append_quoted(obj, txt[start..]);
    }
    obj.append("]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_mount(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var act_buf: u8[>..] = [];
    if !extract_json_str(args, "action", act_buf) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'action' (insert/eject)");
        return;
    }
    if act_buf == "insert" {
        var asked: u8[>..] = [];
        if !extract_json_str(args, "path", asked) {
            write_err(emu, id_buf, "bad_argument", "insert requires a string field 'path'");
            return;
        }
        var path_buf: u8[>..] = [];
        var err: u8[>..] = [];
        if !resolve_path(asked, path_buf, err) {
            write_err(emu, id_buf, path_code(err), err);
            return;
        }
        if !disk::fd_load(1, path_buf[..]) {
            write_err(emu, id_buf, "bad_argument", "the core rejected the disk image (bad path or unsupported format)");
            return;
        }
        var quoted: u8[>..] = [];
        json_append_quoted(quoted, path_buf);
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"insert\",\"path\":", quoted);
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act_buf == "eject" {
        disk::fd_eject(1);
        var obj: u8[>..] = [];
        obj.append("{\"action\":\"eject\"");
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    write_err(emu, id_buf, "bad_argument", "action must be insert or eject");
}

fn tool_host_dir(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var asked: u8[>..] = [];
    if !extract_json_str(args, "path", asked) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'path'");
        return;
    }
    var bad = false;
    var pi = 0;
    while pi + 1 < asked.len {
        if asked[pi] == '.' && asked[pi + 1] == '.' { bad = true; }
        pi += 1;
    }
    if bad {
        write_err(emu, id_buf, "path_denied", "path must not contain '..'");
        return;
    }
    var path_buf: u8[>..] = [];
    var err: u8[>..] = [];
    if !resolve_path(asked, path_buf, err) {
        write_err(emu, id_buf, path_code(err), err);
        return;
    }
    var listed: u8[8192] = [0; 8192];
    if c_host_list_dir(path_buf[..], listed[0], 8192) != 1 {
        write_err(emu, id_buf, "not_found", "failed to open directory (does it exist?)");
        return;
    }
    var body: u8[>..] = [];
    var li = 0;
    while li < 8192 && listed[li] != 0 {
        body.push(listed[li]);
        li += 1;
    }
    var quoted: u8[>..] = [];
    json_append_quoted(quoted, path_buf);
    var obj: u8[>..] = [];
    format(obj, "{\"entries\":", body, ",\"path\":", quoted);
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// frames だけ進めながら録音する (仕様 12.8 の形)。
fn audio_record_frames(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let frames = extract_json_int(args, "frames", 0);
    if frames < 1 || frames > 3600 {
        write_err(emu, id_buf, frames_code(frames), "frames must be between 1 and 3600 (60 seconds of capture)");
        return;
    }
    if output::capture_status().active {
        write_err(emu, id_buf, "busy", "a start/stop recording is running; stop it first");
        return;
    }
    var asked: u8[>..] = [];
    var path_buf: u8[>..] = [];
    var err: u8[>..] = [];
    extract_json_str(args, "path", asked);
    if asked.len > 0 && !resolve_path(asked, path_buf, err) {
        write_err(emu, id_buf, path_code(err), err);
        return;
    }
    output::capture_start();
    let used = session::run(emu, frames, false);
    let ok, samples, trunc, peak, silent = output::capture_stop(path_buf[..]);
    if !ok {
        write_err(emu, id_buf, "internal", "failed to write WAV to path");
        return;
    }
    let first = output::first_sound_sample();
    var obj: u8[>..] = [];
    format(obj, "{\"stop_reason\":\"frames\",\"rate\":44100,\"channels\":2,\"samples\":", samples, ",\"seconds\":");
    append_fixed(obj, (samples * 1000 + 22050) / 44100, 3);
    format(obj, ",\"truncated\":", trunc, ",\"peak\":", peak, ",\"rms\":");
    append_fixed(obj, (output::captured_rms() * 100.0 + 0.5) as! i64, 2);
    format(obj, ",\"silent\":", silent, ",\"first_sound_sample\":");
    if first < 0 { obj.append("null"); } else { format(obj, first); }
    if path_buf.len > 0 {
        obj.append(",\"path\":");
        json_append_quoted(obj, path_buf);
    }
    append_machine(obj, emu, used, true, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// 仕様の形は frames。action (start / stop / status) は v0.5 までのこの版の形で、残してある。
fn tool_audio_record(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var act: u8[>..] = [];
    if !extract_json_str(args, "action", act) {
        audio_record_frames(emu, args, id_buf);
        return;
    }
    if act == "start" {
        output::capture_start();
        var obj: u8[>..] = [];
        obj.append("{\"action\":\"start\",\"sample_rate\":44100,\"cap_seconds\":60");
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act == "status" {
        let st = output::capture_status();
        let on = if st.active { "true" } else { "false" };
        let tr = if st.truncated { "true" } else { "false" };
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"status\",\"active\":", on, ",\"frames\":", st.frames, ",\"seconds\":");
        append_fixed(obj, (st.frames * 1000 + 22050) / 44100, 3);
        format(obj, ",\"truncated\":", tr);
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    if act == "stop" {
        var asked: u8[>..] = [];
        var path_buf: u8[>..] = [];
        var err: u8[>..] = [];
        extract_json_str(args, "path", asked);
        if asked.len > 0 && !resolve_path(asked, path_buf, err) { // 録音は続けたまま。正しい path で止め直せる
            write_err(emu, id_buf, path_code(err), err);
            return;
        }
        // 無ければ空のまま。ファイルは書かずに結果だけ返す
        let ok, frames, trunc, peak, silent = output::capture_stop(path_buf[..]);
        if !ok {
            write_err(emu, id_buf, "internal", "failed to write WAV to path");
            return;
        }
        let tr = if trunc { "true" } else { "false" };
        let sil = if silent { "true" } else { "false" };
        var obj: u8[>..] = [];
        format(obj, "{\"action\":\"stop\",\"frames\":", frames, ",\"seconds\":");
        append_fixed(obj, (frames * 1000 + 22050) / 44100, 3);
        format(obj, ",\"truncated\":", tr, ",\"peak\":", peak, ",\"rms\":");
        append_fixed(obj, (output::captured_rms() * 100.0 + 0.5) as! i64, 2);
        format(obj, ",\"silent\":", sil);
        if path_buf.len > 0 {
            obj.append(",\"path\":");
            json_append_quoted(obj, path_buf);
        }
        // inline の WAV は 2 MB (約 12 秒) まで。長い録音は path に書いて読むこと。
        if extract_json_bool(args, "inline", false) && frames > 0 {
            if frames * 4 + 44 <= 2097152 {
                var wav: u8[>..] = [];
                output::captured_wav(wav);
                obj.append(",\"audio_wav_base64\":\"");
                base64::encode(obj, wav[..]);
                obj.push('"');
            } else {
                obj.append(",\"inline_omitted\":\"longer than 2 MB of WAV; pass path instead\"");
            }
        }
        append_machine(obj, emu, 0, false, true);
        obj.append("}");
        write_object(emu, id_buf, obj);
        return;
    }
    write_err(emu, id_buf, "bad_argument", "action must be start, stop, or status");
}

// 画面・コンソール・媒体・ホスト側のファイル (L0 / L1)
fn host_call(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    if tool_name == "arcl_screenshot" {
        tool_screenshot(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_console_read" {
        tool_console_read(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_mount" {
        tool_mount(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_host_dir" {
        tool_host_dir(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_audio_record" {
        tool_audio_record(emu, args, id_buf);
        return true;
    }
    return false;
}

fn tool_registers(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var d0_str: u8[>..] = []; hex_u32(emu.cpu.d[0], d0_str);
    var d1_str: u8[>..] = []; hex_u32(emu.cpu.d[1], d1_str);
    var d2_str: u8[>..] = []; hex_u32(emu.cpu.d[2], d2_str);
    var d3_str: u8[>..] = []; hex_u32(emu.cpu.d[3], d3_str);
    var d4_str: u8[>..] = []; hex_u32(emu.cpu.d[4], d4_str);
    var d5_str: u8[>..] = []; hex_u32(emu.cpu.d[5], d5_str);
    var d6_str: u8[>..] = []; hex_u32(emu.cpu.d[6], d6_str);
    var d7_str: u8[>..] = []; hex_u32(emu.cpu.d[7], d7_str);
    var a0_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A0], a0_str);
    var a1_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A1], a1_str);
    var a2_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A2], a2_str);
    var a3_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A3], a3_str);
    var a4_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A4], a4_str);
    var a5_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A5], a5_str);
    var a6_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A6], a6_str);
    var a7_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A7], a7_str);
    var pc_str: u8[>..] = []; hex_u32(emu.cpu.pc, pc_str);
    var sr_str: u8[>..] = []; hex_u16(emu.cpu.sr, sr_str);
    var sp_str: u8[>..] = []; hex_u32(emu.cpu.a[REG_A7], sp_str);
    var usp_str: u8[>..] = []; hex_u32(live_usp(emu.cpu), usp_str);
    var ssp_str: u8[>..] = []; hex_u32(live_ssp(emu.cpu), ssp_str);

    var obj: u8[>..] = [];
    format(obj, "{\"d0\":\"", d0_str, "\",\"d1\":\"", d1_str,
        "\",\"d2\":\"", d2_str, "\",\"d3\":\"", d3_str,
        "\",\"d4\":\"", d4_str, "\",\"d5\":\"", d5_str,
        "\",\"d6\":\"", d6_str, "\",\"d7\":\"", d7_str,
        "\",\"a0\":\"", a0_str, "\",\"a1\":\"", a1_str,
        "\",\"a2\":\"", a2_str, "\",\"a3\":\"", a3_str,
        "\",\"a4\":\"", a4_str, "\",\"a5\":\"", a5_str,
        "\",\"a6\":\"", a6_str, "\",\"a7\":\"", a7_str,
        "\",\"pc\":\"", pc_str, "\",\"sr\":\"", sr_str,
        "\",\"sp\":\"", sp_str, "\",\"usp\":\"", usp_str, "\",\"ssp\":\"", ssp_str, "\"");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_read_mem(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    if !json_has(args, "address") {
        write_err(emu, id_buf, "bad_argument", "missing required field 'address' (integer or hex string such as \"0x2000\")");
        return;
    }
    let addr = extract_json_addr(args, "address", 0);
    // count は length の別名
    let len = extract_json_int(args, "length", extract_json_int(args, "count", 16));
    let read_len = if len <= 0 { 1 } else if len > 65536 { 65536 } else { len };
    let hex_chars = "0123456789abcdef";
    var data_hex: u8[>..] = [];
    for i in read_len {
        let b = emu.peek8(addr + (i as u32));
        data_hex.push(hex_chars[((b >> 4) & 0x0F) as i32]);
        data_hex.push(hex_chars[(b & 0x0F) as i32]);
    }
    var addr_hex: u8[>..] = [];
    hex_u32(addr, addr_hex);
    var body: u8[>..] = [];
    format(body, "{\"address\":\"", addr_hex, "\",\"length\":", read_len, ",\"data\":\"", data_hex, "\"");
    append_machine(body, emu, 0, false, true);
    body.append("}");
    write_object(emu, id_buf, body);
}

// address から count 命令 (既定 8、最大 256。arcl_windows_x68k と同じ) を逆アセンブルする。address を省くと現在の PC から。
// 先頭の命令は address / opcode / text / length にも入れる。
fn tool_disasm(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var addr = emu.cpu.pc & ADDR_MASK;
    if json_has(args, "address") {
        addr = extract_json_addr(args, "address", addr) & ADDR_MASK;
    }
    let count = extract_json_int(args, "count", 8);
    if count < 1 || count > 256 {
        write_err(emu, id_buf, "bad_argument", "count must be between 1 and 256");
        return;
    }
    var obj: u8[>..] = [];
    var list: u8[>..] = [];
    var at = addr;
    for i in count {
        var text: u8[>..] = [];
        let length = m68k_disasm(emu.mmu, at, text);
        if i == 0 {
            obj.append("{\"address\":\"");
            hex_u32(at, obj);
            obj.append("\",\"opcode\":\"");
            hex_u16(dis_word(emu.mmu, at), obj);
            obj.append("\",\"text\":");
            json_append_quoted(obj, text);
            format(obj, ",\"length\":", length);
        } else {
            list.push(',');
        }
        list.append("{\"address\":\"");
        hex_u32(at, list);
        list.append("\",\"bytes\":\"");
        for k in length { format_uint(list, emu.mmu.peek8(at + (k as u32)), 16, 2, '0'); }
        list.append("\",\"text\":");
        json_append_quoted(list, text);
        format(list, ",\"length\":", length, "}");
        at = (at + (length as u32)) & ADDR_MASK;
    }
    format(obj, ",\"instructions\":[", list, "]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// arcl_breakpoint: add (type exec/read/write/access、address、length) / remove (id、別名 bp_id) / clear / list。
// action を省くと、この版の元の形として、address (省けば PC) に実行のブレークポイントを足す。
fn tool_breakpoint(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var action: u8[>..] = [];
    let have_action = extract_json_str(args, "action", action);
    var obj: u8[>..] = [];
    if !have_action || action == "add" || action == "set" {
        var kind = BREAK_EXEC;
        var type_s: u8[>..] = [];
        if extract_json_str(args, "type", type_s) {
            kind = brk::kind_of(type_s);
            if kind < 0 {
                write_err(emu, id_buf, "bad_argument", "'type' must be exec, read, write, or access");
                return;
            }
        } else if have_action && action == "add" {
            write_err(emu, id_buf, "bad_argument", "add requires string field 'type' (exec/read/write/access)");
            return;
        }
        let present = json_has(args, "address");
        if have_action && action == "add" && !present {
            write_err(emu, id_buf, "bad_argument", "add requires field 'address' (integer or hex string)");
            return;
        }
        let addr = extract_json_addr(args, "address", emu.cpu.pc) & ADDR_MASK;
        let length = extract_json_int(args, "length", 1);
        if length < 1 || length > 16777216 {
            write_err(emu, id_buf, "bad_argument", "length must be between 1 and 16777216");
            return;
        }
        let id = brk::add(kind, addr, length as u32);
        if id < 0 {
            write_err(emu, id_buf, "limit_exceeded", "breakpoint table is full (max 8 - remove or clear one first)");
            return;
        }
        var ad_s: u8[>..] = []; hex_u32(addr, ad_s);
        format(obj, "{\"action\":\"add\",\"id\":", id, ",\"type\":\"", brk::kind_name(kind), "\",\"address\":\"", ad_s,
            "\",\"length\":", length);
    } else if action == "remove" {
        // id が仕様の名前、bp_id は v0.5 までの別名
        if !json_has(args, "id") && !json_has(args, "bp_id") {
            write_err(emu, id_buf, "bad_argument", "remove requires integer field 'id'");
            return;
        }
        let id = extract_json_int(args, "id", extract_json_int(args, "bp_id", 0));
        if !brk::remove(id) {
            write_err(emu, id_buf, "not_found", "no breakpoint with that id");
            return;
        }
        format(obj, "{\"action\":\"remove\",\"id\":", id);
    } else if action == "clear" {
        brk::clear();
        obj.append("{\"action\":\"clear\"");
    } else if action == "list" {
        obj.append("{\"action\":\"list\",\"breakpoints\":[");
        var first = true;
        for e in g_breaks {
            if e.id == 0 { continue; }
            if !first { obj.push(','); }
            first = false;
            var ad_s: u8[>..] = []; hex_u32(e.address, ad_s);
            format(obj, "{\"id\":", e.id, ",\"type\":\"", brk::kind_name(e.kind), "\",\"address\":\"", ad_s, "\",\"length\":", e.length, "}");
        }
        obj.append("]");
    } else {
        write_err(emu, id_buf, "bad_argument", "action must be add, remove, clear, or list");
        return;
    }
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_write_mem(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    if !json_has(args, "address") {
        write_err(emu, id_buf, "bad_argument", "missing required field 'address' (integer or hex string)");
        return;
    }
    let addr = extract_json_addr(args, "address", 0);
    var hexdata: u8[>..] = [];
    // data_hex は v0.5 までの別名
    if !extract_json_str(args, "data", hexdata) && !extract_json_str(args, "data_hex", hexdata) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'data' (hex bytes, e.g. \"deadbeef\")");
        return;
    }
    if hexdata.len == 0 || (hexdata.len % 2) != 0 || hexdata.len > 16384 {
        write_err(emu, id_buf, "bad_argument", "'data' must be a non-empty even-length hex string");
        return;
    }
    var nbytes: i32 = 0;
    var ok = true;
    while nbytes * 2 < hexdata.len {
        let hi = hex_nibble(hexdata[nbytes * 2]);
        let lo = hex_nibble(hexdata[nbytes * 2 + 1]);
        if hi < 0 || lo < 0 { ok = false; }
        nbytes += 1;
    }
    if !ok {
        write_err(emu, id_buf, "bad_argument", "'data' contains a non-hex-digit character");
        return;
    }
    for i: i32 in nbytes {
        let hi = hex_nibble(hexdata[i * 2]);
        let lo = hex_nibble(hexdata[i * 2 + 1]);
        emu.poke8(addr + (i as u32), ((hi << 4) | lo) as u8);
    }
    var addr_hex: u8[>..] = [];
    hex_u32(addr, addr_hex);
    var obj: u8[>..] = [];
    format(obj, "{\"address\":\"", addr_hex, "\",\"length\":", nbytes);
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_write_registers(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    if json_has(args, "msp") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'msp' register; nothing was written"); return; }
    if json_has(args, "vbr") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'vbr' register; nothing was written"); return; }
    if json_has(args, "sfc") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'sfc' register; nothing was written"); return; }
    if json_has(args, "dfc") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'dfc' register; nothing was written"); return; }
    if json_has(args, "cacr") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'cacr' register; nothing was written"); return; }
    if json_has(args, "caar") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'caar' register; nothing was written"); return; }
    if json_has(args, "pref_addr") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'pref_addr' register; nothing was written"); return; }
    if json_has(args, "pref_data") { write_err(emu, id_buf, "unsupported", "the 68000 has no 'pref_data' register; nothing was written"); return; }
    var wrote = false;
    if json_has(args, "pc") { emu.cpu.pc = extract_json_addr(args, "pc", emu.cpu.pc); wrote = true; }
    if json_has(args, "sr") { emu.cpu.set_sr(extract_json_addr(args, "sr", emu.cpu.sr) as u16); wrote = true; }
    // A7 は今のモードのスタックポインタ。USP と SSP はそれぞれ片方のスタックを指す。
    let sup = emu.cpu.is_supervisor();
    if json_has(args, "usp") {
        let v = extract_json_addr(args, "usp", 0);
        if sup { emu.cpu.usp = v; } else { emu.cpu.a[7] = v; }
        wrote = true;
    }
    if json_has(args, "ssp") || json_has(args, "isp") {
        let v = extract_json_addr(args, "isp", extract_json_addr(args, "ssp", 0));
        if sup { emu.cpu.a[7] = v; } else { emu.cpu.ssp = v; }
        wrote = true;
    }
    if json_has(args, "sp") { emu.cpu.a[7] = extract_json_addr(args, "sp", emu.cpu.a[7]); wrote = true; }
    if json_has(args, "a7") { emu.cpu.a[7] = extract_json_addr(args, "a7", emu.cpu.a[7]); wrote = true; }
    if json_has(args, "d0") { emu.cpu.d[0] = extract_json_addr(args, "d0", emu.cpu.d[0]); wrote = true; }
    if json_has(args, "d1") { emu.cpu.d[1] = extract_json_addr(args, "d1", emu.cpu.d[1]); wrote = true; }
    if json_has(args, "d2") { emu.cpu.d[2] = extract_json_addr(args, "d2", emu.cpu.d[2]); wrote = true; }
    if json_has(args, "d3") { emu.cpu.d[3] = extract_json_addr(args, "d3", emu.cpu.d[3]); wrote = true; }
    if json_has(args, "d4") { emu.cpu.d[4] = extract_json_addr(args, "d4", emu.cpu.d[4]); wrote = true; }
    if json_has(args, "d5") { emu.cpu.d[5] = extract_json_addr(args, "d5", emu.cpu.d[5]); wrote = true; }
    if json_has(args, "d6") { emu.cpu.d[6] = extract_json_addr(args, "d6", emu.cpu.d[6]); wrote = true; }
    if json_has(args, "d7") { emu.cpu.d[7] = extract_json_addr(args, "d7", emu.cpu.d[7]); wrote = true; }
    if json_has(args, "a0") { emu.cpu.a[0] = extract_json_addr(args, "a0", emu.cpu.a[0]); wrote = true; }
    if json_has(args, "a1") { emu.cpu.a[1] = extract_json_addr(args, "a1", emu.cpu.a[1]); wrote = true; }
    if json_has(args, "a2") { emu.cpu.a[2] = extract_json_addr(args, "a2", emu.cpu.a[2]); wrote = true; }
    if json_has(args, "a3") { emu.cpu.a[3] = extract_json_addr(args, "a3", emu.cpu.a[3]); wrote = true; }
    if json_has(args, "a4") { emu.cpu.a[4] = extract_json_addr(args, "a4", emu.cpu.a[4]); wrote = true; }
    if json_has(args, "a5") { emu.cpu.a[5] = extract_json_addr(args, "a5", emu.cpu.a[5]); wrote = true; }
    if json_has(args, "a6") { emu.cpu.a[6] = extract_json_addr(args, "a6", emu.cpu.a[6]); wrote = true; }
    if !wrote {
        write_err(emu, id_buf, "bad_argument", "no recognized register fields in request (e.g. \"pc\", \"d0\", \"a7\")");
        return;
    }
    var obj: u8[>..] = [];
    obj.append("{\"wrote\":true");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_stack(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let count = extract_json_int(args, "count", 16);
    if count < 1 || count > 256 {
        write_err(emu, id_buf, "bad_argument", "count must be between 1 and 256");
        return;
    }
    let sp = emu.cpu.a[7];
    var sp_hex: u8[>..] = [];
    hex_u32(sp, sp_hex);
    var obj: u8[>..] = [];
    format(obj, "{\"sp\":\"", sp_hex, "\",\"words\":[");
    for i in count {
        let a = sp + ((i as u32) * 4);
        let v = emu.mmu.read32(a);
        if i != 0 { obj.append(","); }
        var ah: u8[>..] = []; hex_u32(a, ah);
        var vh: u8[>..] = []; hex_u32(v, vh);
        format(obj, "{\"address\":\"", ah, "\",\"value\":\"", vh, "\"}");
    }
    obj.append("]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// CPU とメモリのデバッグ (L2)
// 先読みの 1 本ぶんの指示を v (オブジェクト) から読む。問題があれば err に書いて false。
fn ahead_job(v: const u8[:], frames: i64, job: AheadJob&, path: u8[>..]&, err: u8[>..]&) -> bool {
    job = AheadJob { frames: frames, .. };
    let keys, have_keys = json_member(v, "keys");
    if have_keys {
        var names: const u8[:][>..] = [];
        if !json_elements(keys, names) || names.len > 8 {
            err.append("'keys' must be an array of at most 8 key names");
            return false;
        }
        for raw in names {
            var name: u8[>..] = [];
            var canon: u8[>..] = [];
            if json_string(raw, name) { canonical_key(name, canon); }
            let code = if canon.len > 0 { input::key_code(canon) } else { -1 };
            if code < 0 {
                err.append(str("unknown key name in 'keys': ", raw));
                return false;
            }
            job.keys[job.key_count] = code;
            job.key_count += 1;
        }
    }
    let buttons, have_buttons = json_member(v, "buttons");
    if have_buttons {
        var names: const u8[:][>..] = [];
        if !json_elements(buttons, names) {
            err.append("'buttons' must be an array of joypad button names");
            return false;
        }
        for raw in names {
            var name: u8[>..] = [];
            var canon: u8[>..] = [];
            if json_string(raw, name) { canonical_button(name, canon); }
            let mask = if canon.len > 0 { input::joy_mask(canon) } else { 0 };
            if mask == 0 {
                err.append(str("unknown joypad button in 'buttons': ", raw));
                return false;
            }
            job.buttons |= mask;
        }
    }
    var asked: u8[>..] = [];
    extract_json_str(v, "path", asked);
    return asked.len == 0 || resolve_path(asked, path, err);
}

// 機械の写しを別スレッドで先へ進め、本体はそのままにして結果を返す。variants を渡すと、
// 入力の違う写しを並行して走らせる。
fn tool_run_ahead(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let frames = extract_json_int(args, "frames", 0);
    if frames < 1 || frames > AHEAD_MAX_FRAMES {
        write_err(emu, id_buf, frames_code(frames), "'frames' must be between 1 and 3600");
        return;
    }
    var objects: const u8[:][>..] = [];
    let list, have_list = json_member(args, "variants");
    if have_list {
        if !json_elements(list, objects) || objects.len == 0 || objects.len > AHEAD_MAX_VARIANTS {
            write_err(emu, id_buf, "bad_argument", "'variants' must be an array of 1 to 8 objects");
            return;
        }
    } else {
        objects.push(args);
    }
    var jobs: AheadJob[>..] = [];
    var paths: u8[..520][>..] = [];
    for v in objects {
        if v.len == 0 || v[0] != '{' {
            write_err(emu, id_buf, "bad_argument", "each variant must be a JSON object");
            return;
        }
        var job = AheadJob {};
        var path: u8[>..] = [];
        var err: u8[>..] = [];
        if !ahead_job(v, frames, job, path, err) {
            write_err(emu, id_buf, path_code(err), err);
            return;
        }
        if path.len > 520 {
            write_err(emu, id_buf, "bad_argument", "'path' is too long");
            return;
        }
        jobs.push(job);
        var p: u8[..520] = [];
        p.append(path);
        paths.push(p);
    }

    let started = clock_ns();
    var results: AheadResult[>..] = [];
    ahead::run(emu, jobs[..], results);
    let elapsed: f64 = clock_ns() - started;

    var obj: u8[>..] = [];
    format(obj, "{\"from_frame\":", emu.total_frames, ",\"frames\":", frames, ",\"elapsed_ms\":", ((elapsed / 100000.0) as! i64) as f64 / 10.0, ",\"results\":[");
    for i in results.len {
        let r .= results[i];
        if i != 0 { obj.append(","); }
        format(obj, "{\"variant\":", i, ",\"frame\":", r.frame, ",\"hit_break\":", if r.hit_break { "true" } else { "false" }, ",\"pc\":\"");
        hex_u32(r.pc, obj);
        obj.append("\",\"sr\":\"");
        hex_u16(r.sr, obj);
        obj.append("\",\"d\":[");
        for k in 8 { if k != 0 { obj.append(","); } obj.append("\""); hex_u32(r.d[k], obj); obj.append("\""); }
        obj.append("],\"a\":[");
        for k in 8 { if k != 0 { obj.append(","); } obj.append("\""); hex_u32(r.a[k], obj); obj.append("\""); }
        let pixels = clamp(r.screen_w * r.screen_h, 0, 393216);
        // 本体が今表示している画面との違い (大きさが同じときだけ数える)
        var changed: i64 = -1;
        if r.screen_w == emu.ppu.screen_w && r.screen_h == emu.ppu.screen_h {
            changed = 0;
            for k in pixels { if r.fb[k] != emu.ppu.fb[k] { changed += 1; } }
        }
        format(obj, "],\"screen\":{\"width\":", r.screen_w, ",\"height\":", r.screen_h, "},\"changed_pixels\":");
        if changed >= 0 { format(obj, changed); } else { obj.append("null"); }
        format(obj, ",\"audio_peak\":", r.audio_peak, ",\"screenshot\":");
        let path = paths[i][..];
        if path.len == 0 {
            obj.append("null");
        } else if !output::save_image(path, r.fb[..pixels], r.screen_w, r.screen_h) {
            write_err(emu, id_buf, "internal", str("failed to write the screenshot for variant ", i));
            return;
        } else {
            json_append_quoted(obj, path);
        }
        obj.append("}");
    }
    obj.append("]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn debug_call(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    // arcl_run_ahead は v0.5 までの名前 (仕様の verb ではないので一覧には出さない)
    if tool_name == "x68k_run_ahead" || tool_name == "arcl_run_ahead" {
        tool_run_ahead(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_registers" {
        tool_registers(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_read_mem" {
        tool_read_mem(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_disasm" {
        tool_disasm(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_breakpoint" {
        tool_breakpoint(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_write_mem" {
        tool_write_mem(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_write_registers" {
        tool_write_registers(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_stack" {
        tool_stack(emu, args, id_buf);
        return true;
    }
    return false;
}

fn tool_video(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    video_object(emu, obj);
    write_object(emu, id_buf, obj);
}

fn tool_vram(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var region: u8[>..] = [];
    if !extract_json_str(args, "region", region) {
        write_err(emu, id_buf, "bad_argument", "missing required string field 'region' (gvram/tvram)");
        return;
    }
    let gv = region == "gvram";
    if !gv && region != "tvram" {
        write_err(emu, id_buf, "bad_argument", "region must be gvram or tvram");
        return;
    }
    let address = extract_json_addr(args, "address", 0);
    let length = extract_json_int(args, "length", 256);
    if length < 1 || length > 65536 {
        write_err(emu, id_buf, "bad_argument", "length must be between 1 and 65536");
        return;
    }
    if address >= 0x80000 || (address + (length as u32)) > 0x80000 {
        write_err(emu, id_buf, "bad_argument", "address/length out of range for this region (0x80000 bytes each)");
        return;
    }
    let hex = "0123456789abcdef";
    var data_hex: u8[>..] = [];
    for i in length {
        let at = (address as i64) + i;
        let b = if gv { emu.mmu.gvram[at] } else { emu.mmu.tvram[at] };
        data_hex.push(hex[((b >> 4) & 0x0F) as i32]);
        data_hex.push(hex[(b & 0x0F) as i32]);
    }
    var ah: u8[>..] = [];
    hex_u32(address, ah);
    var obj: u8[>..] = [];
    format(obj, "{\"region\":\"", region, "\",\"address\":\"", ah, "\",\"length\":", length, ",\"data\":\"", data_hex, "\"");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_irq(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let crtc_line = emu.mmu.crtc_word(CRTC_RASTER) & 1023;
    var obj: u8[>..] = [];
    obj.append("{\"mfp\":{\"gpip\":");
    // CPU が読む今の入力線 (V-DISP、H-SYNC、ラスタ、RTC の ALARM)。
    push_hex_byte(obj, emu.mmu.read8(0xE88001));
    obj.append(",\"aer\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_AER]);
    obj.append(",\"ddr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_DDR]);
    obj.append(",\"iera\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_IERA]);
    obj.append(",\"ierb\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_IERB]);
    obj.append(",\"ipra\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_IPRA]);
    obj.append(",\"iprb\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_IPRB]);
    obj.append(",\"isra\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_ISRA]);
    obj.append(",\"isrb\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_ISRB]);
    obj.append(",\"imra\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_IMRA]);
    obj.append(",\"imrb\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_IMRB]);
    obj.append(",\"vr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_VR]);
    obj.append(",\"tacr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TACR]);
    obj.append(",\"tbcr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TBCR]);
    obj.append(",\"tcdcr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TCDCR]);
    obj.append(",\"tadr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TADR]);
    obj.append(",\"tbdr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TBDR]);
    obj.append(",\"tcdr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TCDR]);
    obj.append(",\"tddr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TDDR]);
    obj.append(",\"scr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_SCR]);
    obj.append(",\"ucr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_UCR]);
    obj.append(",\"rsr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_RSR]);
    obj.append(",\"tsr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_TSR]);
    obj.append(",\"udr\":");
    push_hex_byte(obj, emu.mmu.mfp.regs[MFP_UDR]);
    obj.append("},\"ioc\":{\"int_stat\":");
    push_hex_byte(obj, emu.mmu.ioc_int_stat);
    obj.append(",\"int_vect\":");
    push_hex_byte(obj, emu.mmu.ioc_int_vect);
    format(obj, "},\"crtc_int_line\":", crtc_line);
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_dma(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    obj.append("{\"channels\":[");
    for i in 4 {
        if i != 0 { obj.append(","); }
        let csr = emu.mmu.dmac.ch[i].csr;
        let cer = emu.mmu.dmac.ch[i].cer;
        let ccr = emu.mmu.dmac.ch[i].ccr;
        let mtc = emu.mmu.dmac.ch[i].mtc;
        let mar = emu.mmu.dmac.ch[i].mar;
        let dar = emu.mmu.dmac.ch[i].dar;
        let btc = emu.mmu.dmac.ch[i].btc;
        let bar = emu.mmu.dmac.ch[i].bar;
        format(obj, "{\"ch\":", i, ",\"csr\":");
        push_hex_byte(obj, csr);
        obj.append(",\"cer\":");
        push_hex_byte(obj, cer);
        obj.append(",\"dcr\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].dcr);
        obj.append(",\"ocr\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].ocr);
        obj.append(",\"scr\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].scr);
        obj.append(",\"ccr\":");
        push_hex_byte(obj, ccr);
        format(obj, ",\"mtc\":", mtc, ",\"mar\":\"");
        hex_u32(mar, obj);
        obj.append("\",\"dar\":\"");
        hex_u32(dar, obj);
        format(obj, "\",\"btc\":", btc, ",\"bar\":\"");
        hex_u32(bar, obj);
        obj.append("\",\"niv\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].niv);
        obj.append(",\"eiv\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].eiv);
        obj.append(",\"mfc\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].mfc);
        obj.append(",\"cpr\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].cpr);
        obj.append(",\"dfc\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].dfc);
        obj.append(",\"bfc\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].bfc);
        obj.append(",\"gcr\":");
        push_hex_byte(obj, emu.mmu.dmac.ch[i].gcr);
        obj.append("}");
    }
    obj.append("]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_opm(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    format(obj, "{\"lfo\":{\"freq\":", emu.mmu.opm.regs[0x18], "},\"channels\":[");
    for ch in 8 {
        if ch != 0 { obj.append(","); }
        format(obj, "{\"ch\":", ch, ",\"key_on_mask\":", emu.mmu.opm.key_on[ch], "}");
    }
    obj.append("]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// x68k_n3d: Olivia の状態 (arcl_windows_x68k の handle_n3d と同じ形)
fn tool_n3d(emu: X68kEmulator&, id_buf: const u8[:]) {
    let d .= g_n3d;
    let pf .= g_n3d_perf;
    var obj: u8[>..] = [];
    // 1 秒以上更新がなければ、更新の速さは 0 と見なす
    let now_us = (clock_ns() / 1000) as u64;
    let update_fps = if pf.last_update_us != 0 && now_us - pf.last_update_us > 1000000 { 0.0 } else { pf.update_fps };
    format(obj, "{\"timing\":{\"emulated_us\":", d.time_ns / 1000, ",\"submitted\":", d.submitted, ",\"displayed\":", d.displayed,
        ",\"superseded\":", d.superseded);
    let ms: f64[6] = [update_fps, pf.emulated_fps, pf.last_interval_ms, pf.max_interval_ms, pf.raster_ms, pf.max_raster_ms];
    let names: const u8[:][6] = ["update_fps", "emulated_fps", "last_interval_ms", "max_interval_ms", "raster_ms", "max_raster_ms"];
    for i in 6 {
        format(obj, ",\"", names[i], "\":");
        append_fixed(obj, (ms[i] * 1000.0 + 0.5) as! i64, 3);
    }
    let dbg: u32 = ((d.regs[0x60] as u32) << 8) | (d.regs[0x61]);
    let polys: u32 = ((d.regs[0x44] as u32) << 24) | ((d.regs[0x45] as u32) << 16) | ((d.regs[0x46] as u32) << 8) | (d.regs[0x47]);
    let pixels: u32 = ((d.regs[0x48] as u32) << 24) | ((d.regs[0x49] as u32) << 16) | ((d.regs[0x4A] as u32) << 8) | (d.regs[0x4B]);
    let vp_w = d.vp_x1 - d.vp_x0;
    let vp_h = d.vp_y1 - d.vp_y0;
    let area: i64 = (vp_w as i64) * (vp_h);
    format(obj, "},\"debug_flags\":", dbg, ",\"last_frame\":{\"polys_drawn\":", polys, ",\"pixels_drawn\":", pixels,
        ",\"overdraw_x100\":", if area > 0 { (pixels as i64) * 100 / area } else { 0 },
        ",\"items_presented\":", d.present_hdr.count, ",\"items_queued\":", d.queue_hdr.count,
        ",\"uses_present\":", if d.uses_present { "true" } else { "false" },
        ",\"cleared\":", if d.present_hdr.do_clear { "true" } else { "false" }, ",\"clear_color\":", d.present_hdr.clear_color, "}");
    format(obj, ",\"viewport\":{\"x\":", d.vp_x0, ",\"y\":", d.vp_y0, ",\"w\":", vp_w, ",\"h\":", vp_h, ",\"z_buffer\":",
        if d.z_enable { "true" } else { "false" }, "}");
    format(obj, ",\"projection\":{\"center_x\":", d.proj_cx, ",\"center_y\":", d.proj_cy, ",\"focal_q8\":", d.proj_dist,
        ",\"near_q16\":", d.proj_near, "}");
    format(obj, ",\"light\":{\"x_q14\":", (d.light[0] * 16384.0) as! i32, ",\"y_q14\":", (d.light[1] * 16384.0) as! i32,
        ",\"z_q14\":", (d.light[2] * 16384.0) as! i32, ",\"ambient\":", d.ambient, "}");
    format(obj, ",\"fog\":{\"color\":", d.fog_color, ",\"near_q16\":", d.fog_near, ",\"far_q16\":", d.fog_far, ",\"enabled\":",
        if d.fog_far > d.fog_near { "true" } else { "false" }, "}");
    format(obj, ",\"view_slot\":", d.view_slot, ",\"view_matrix\":[");
    for i in 12 {
        if i != 0 { obj.append(","); }
        format(obj, d.mats[d.view_slot].m[i]);
    }
    obj.append("],\"models\":[");
    var first = true;
    for i in N3D_MAX_MODELS {
        let m .= d.models[i];
        if !m.used { continue; }
        if !first { obj.append(","); }
        first = false;
        format(obj, "{\"slot\":", i, ",\"verts\":", m.nverts, ",\"faces\":", m.nfaces, ",\"radius\":", m.radius, ",\"two_sided\":",
            if (m.flags & 1) != 0 { "true" } else { "false" }, "}");
    }
    obj.append("]");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_palette(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    var obj: u8[>..] = [];
    obj.append("{\"graphic\":");
    append_palette(obj, emu.mmu.pal[..], 0);
    obj.append(",\"text\":");
    append_palette(obj, emu.mmu.pal[..], 0x200);
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

fn tool_sprites(emu: X68kEmulator&, args: const u8[:], id_buf: const u8[:]) {
    let hstart = emu.mmu.crtc_word(CRTC_HSTART);
    let vstart = emu.mmu.crtc_word(CRTC_VSTART);
    let bg .= emu.mmu.bgreg;
    let sp .= emu.mmu.sprite;
    let b0d: i32 = bg[0x0D];
    let b0f: i32 = bg[0x0F];
    let b11: i32 = bg[0x11];
    let hadjust = (b0d - (hstart + 4)) * 8;
    let vdiv = if (b11 & 4) != 0 { 1 } else { 2 };
    let vline = (b0f - vstart) / vdiv;
    var obj: u8[>..] = [];
    obj.append("{\"sprites\":[");
    for i in 128 {
        if i != 0 { obj.append(","); }
        let base: i32 = (i as i32) * 8;
        let posx = sp[base] | ((sp[base + 1] as i32) << 8);
        let posy = sp[base + 2] | ((sp[base + 3] as i32) << 8);
        let ctrl = sp[base + 4] | ((sp[base + 5] as i32) << 8);
        let ply: i32 = sp[base + 6];
        var ctrl_hex: u8[>..] = [];
        hex_u16(ctrl as u16, ctrl_hex);
        format(obj, "{\"index\":", i, ",\"x\":", posx, ",\"y\":", posy, ",\"priority\":", ply & 3, ",\"palette\":", (ctrl >> 4) & 15, ",\"ctrl_raw\":\"", ctrl_hex, "\"}");
    }
    format(obj, "],\"bg_hadjust\":", hadjust, ",\"bg_vline\":", vline, ",\"vlinebg\":0,\"bg_regs\":\"");
    let hex = "0123456789abcdef";
    for i in 32 {
        let b = bg[i];
        obj.push(hex[((b >> 4) & 15) as i32]);
        obj.push(hex[(b & 15) as i32]);
    }
    obj.append("\"");
    append_machine(obj, emu, 0, false, true);
    obj.append("}");
    write_object(emu, id_buf, obj);
}

// ビデオ・割り込み・DMA・音源の状態読み出し (L3)
fn inspect_call(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    if tool_name == "arcl_video" {
        tool_video(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_vram" {
        tool_vram(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_irq" {
        tool_irq(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_dma" {
        tool_dma(emu, args, id_buf);
        return true;
    }
    if tool_name == "x68k_opm" {
        tool_opm(emu, args, id_buf);
        return true;
    }
    if tool_name == "x68k_n3d" {
        tool_n3d(emu, id_buf);
        return true;
    }
    if tool_name == "arcl_palette" {
        tool_palette(emu, args, id_buf);
        return true;
    }
    if tool_name == "arcl_sprites" {
        tool_sprites(emu, args, id_buf);
        return true;
    }
    return false;
}

// tools/call の引数オブジェクト。無ければ空のオブジェクト。
fn tool_arguments(params: const u8[:], tool_name: const u8[:]) -> const u8[:] {
    let args, found = json_member(params, "arguments");
    if !found || args[0] != '{' { return "{}"; }
    // XEiJ はレジスタを {"registers": {...}} の形で受け取る。それと平らなキーの両方を受け付ける。
    let inner, nested = json_member(args, "registers");
    if tool_name == "arcl_write_registers" && nested && inner[0] == '{' { return inner; }
    return args;
}

// tool を名前で呼ぶ。知らない名前なら false (応答は書かない)。
fn run_tool(emu: X68kEmulator&, tool_name: const u8[:], args: const u8[:], id_buf: const u8[:]) -> bool {
    if control_call(emu, tool_name, args, id_buf) { return true; }
    if input_call(emu, tool_name, args, id_buf) { return true; }
    if checkpoint_call(emu, tool_name, args, id_buf) { return true; }
    if host_call(emu, tool_name, args, id_buf) { return true; }
    if debug_call(emu, tool_name, args, id_buf) { return true; }
    if inspect_call(emu, tool_name, args, id_buf) { return true; }
    return false;
}

// 一覧に出す tool か (隠した古い名前は呼べるが一覧には出さない)。
fn known_tool(name: const u8[:]) -> bool {
    return tool_layer(name) != 0 || name == "arcl_run" || name == "arcl_pause" || name == "arcl_resume" || name == "arcl_status"
        || name == "arcl_reset" || name == "arcl_save_state" || name == "arcl_load_state";
}

// initialize で返す protocolVersion。相手のものに対応していればそれ、でなければ一番新しいもの。
fn protocol_version(params: const u8[:]) -> const u8[:] {
    var want: u8[>..] = [];
    extract_json_str(params, "protocolVersion", want);
    if want == "2025-06-18" { return "2025-06-18"; }
    if want == "2025-03-26" { return "2025-03-26"; }
    if want == "2024-11-05" { return "2024-11-05"; }
    return "2025-06-18";
}

fn dispatch(emu: X68kEmulator&, line: const u8[:], is_running: bool&) {
    var blank = true;
    for c in line {
        if c != ' ' && c != '\t' && c != '\r' && c != 10 { blank = false; }
    }
    if blank { return; }

    // 読めない行には -32700 (id は読めないので null) を返し、次の行からまた普通に答える。
    var check = json::reader(line);
    json::skip(check);
    if !json::finish(check) {
        write_rpc_error("null", -32700, "Parse error: the line is not valid JSON");
        return;
    }
    var first: i64 = 0;
    while first < line.len && (line[first] == ' ' || line[first] == '\t') { first += 1; }
    if line[first] != '{' {
        write_rpc_error("null", -32600, "Invalid Request: expected a JSON object");
        return;
    }

    // id は数値でも文字列でもよい。応答には書かれたままの形で返す。
    let id_buf, has_id = json_member(line, "id");

    var method: u8[>..] = [];
    let has_method = extract_json_str(line, "method", method);

    // 通知 (id の無いもの) には答えない。
    if !has_id {
        return;
    }
    if !has_method {
        write_rpc_error(id_buf, -32600, "Invalid Request: 'method' must be a string");
        return;
    }
    if method == "ping" {
        var resp: u8[>..] = [];
        format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"result\":{}}");
        c_io_write_line(resp[0], resp.len as i32);
        return;
    }

    // initialize: サーバーの名前と、ツールを持つことを返す
    if method == "initialize" {
        let params, _ = json_member(line, "params");
        var resp: u8[>..] = [];
        format(resp, "{\"jsonrpc\":\"2.0\",\"id\":", id_buf, ",\"result\":{",
            "\"protocolVersion\":\"", protocol_version(params), "\",",
            "\"capabilities\":{\"tools\":{}},",
            "\"serverInfo\":{\"name\":\"arcl-x68k-goose\",\"version\":\"", SERVER_VERSION, "\"},",
            "\"instructions\":\"ARCL server (spec 0.6) for machine x68k: a Sharp X68000 / X68030 emulator written in Goose. ",
            "Every tool reply carries machine, frame, state and running. The machine stays paused unless arcl_resume is called; ",
            "arcl_run advances it by frames. Common tools are named arcl_*, X68000-only ones x68k_*. ",
            "Layers: control is always on, the others (l0 input/screen/audio, l1 console/disk, l2 CPU/memory, l3 video/devices, l4 snapshots/rewind) follow --mcp-layers.\"",
            "}}");
        c_io_write_line(resp[0], resp.len as i32);
        return;
    }

    // tools/list: 有効にしたレイヤーのツールの一覧
    if method == "tools/list" {
        tools_list(id_buf);
        return;
    }

    // tools/call: ツールを 1 つ実行する
    if method == "tools/call" {
        let params, _ = json_member(line, "params");
        var tool_name: u8[>..] = [];
        if !extract_json_str(params, "name", tool_name) {
            write_rpc_error(id_buf, -32602, "Invalid params: 'name' must be a string");
            return;
        }
        let raw_args, has_args = json_member(params, "arguments");
        if has_args && (raw_args.len == 0 || (raw_args[0] != '{' && raw_args != "null")) {
            write_rpc_error(id_buf, -32602, "Invalid params: 'arguments' must be an object");
            return;
        }
        let args = tool_arguments(params, tool_name);
        // 一覧に無い tool と、有効にしていないレイヤーの tool は -32602 (仕様 12.1)
        if !known_tool(tool_name) || !layer_allows(tool_name) {
            var msg: u8[>..] = [];
            if known_tool(tool_name) {
                format(msg, "Unknown tool: ", tool_name, " is not exposed in this session (its layer was not enabled via --mcp-layers)");
            } else {
                format(msg, "Unknown tool: ", tool_name);
            }
            write_rpc_error(id_buf, -32602, msg);
            return;
        }
        var bad: u8[>..] = [];
        if arg_type_error(args, bad) {
            write_rpc_error(id_buf, -32602, str("Invalid params: ", bad));
            return;
        }
        if bad_number(args, bad) {
            write_err(emu, id_buf, "bad_argument", bad);
            return;
        }
        if run_tool(emu, tool_name, args, id_buf) { return; }
        write_rpc_error(id_buf, -32602, str("Unknown tool: ", tool_name));
        return;
    }

    // 未知メソッド
    write_rpc_error(id_buf, -32601, "Method not found");
}
