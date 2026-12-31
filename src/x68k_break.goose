// ブレークポイントとウォッチポイント (arcl_breakpoint)。最大 8 個で、番号は 1 から振る。
// 表は機械の状態ではないので、ステートの保存・復元では変わらない (arcl_windows_x68k と同じ)。
// 先読みの写しは、作ったときの表の写しを持って走る。
//
// 種類: 実行 (PC がその範囲に来た命令の前で止まる)、読み出し・書き込み・両方 (CPU と DMA の
// アクセスがその範囲に触れた命令の後で止まる。命令の読み込みは数えない)。
// 止まるのは arcl_run の until_break と arcl_run_ahead のときだけ。

namespace brk;

let ::BREAK_MAX: i32 = 8;
let ::BREAK_EXEC: i32 = 0;
let ::BREAK_READ: i32 = 1;
let ::BREAK_WRITE: i32 = 2;
let ::BREAK_ACCESS: i32 = 3;

struct Entry {
    id: i32 = 0,          // 0 は空き
    kind: i32 = 0,
    address: u32 = 0,
    length: u32 = 1,
}

// 最初に当たったもの。arcl_run の応答に入れる。
struct Hit {
    pending: bool = false,
    id: i32 = 0,
    kind: i32 = 0,
    pc: u32 = 0,
    address: u32 = 0,
    value: u8 = 0,
    is_write: bool = false,
    length: u32 = 0,
    // アクセス全体 (ARCL の break の address / size / value)。address と value は範囲に入った最初のバイト。
    access_address: u32 = 0,
    access_size: u32 = 0,
    access_value: u32 = 0,
}

var ::g_breaks: brk::Entry[BREAK_MAX] = [brk::Entry {}; BREAK_MAX];
var g_next_id: i32 = 1;
var ::g_break_exec_on: bool = false;   // 実行のブレークポイントがある
var ::g_break_watch_on: bool = false;  // 読み書きのウォッチポイントがある
var ::g_break_fetching: bool = false;  // CPU が命令を読んでいる (ウォッチポイントでは数えない)
var ::g_break_hit = brk::Hit {};
type ::BreakHit = brk::Hit;

fn kind_name(kind: i32) -> const u8[:] {
    if kind == BREAK_READ { return "read"; }
    if kind == BREAK_WRITE { return "write"; }
    if kind == BREAK_ACCESS { return "access"; }
    return "exec";
}

fn kind_of(name: const u8[:]) -> i32 {
    if name == "exec" { return BREAK_EXEC; }
    if name == "read" { return BREAK_READ; }
    if name == "write" { return BREAK_WRITE; }
    if name == "access" { return BREAK_ACCESS; }
    return -1;
}

fn refresh() {
    g_break_exec_on = false;
    g_break_watch_on = false;
    for e in g_breaks {
        if e.id != 0 {
            if e.kind == BREAK_EXEC { g_break_exec_on = true; } else { g_break_watch_on = true; }
        }
    }
}

// 足した番号を返す。表がいっぱいなら -1。
fn add(kind: i32, address: u32, length: u32) -> i32 {
    for i in BREAK_MAX {
        if g_breaks[i].id == 0 {
            g_breaks[i] = Entry { id: g_next_id, kind: kind, address: address & 0x00FFFFFF, length: if length == 0 { 1 } else { length } };
            g_next_id += 1;
            refresh();
            return g_breaks[i].id;
        }
    }
    return -1;
}

fn remove(id: i32) -> bool {
    for i in BREAK_MAX {
        if id != 0 && g_breaks[i].id == id {
            g_breaks[i] = Entry {};
            refresh();
            return true;
        }
    }
    return false;
}

fn clear() {
    g_breaks = [Entry {}; BREAK_MAX];
    refresh();
}

fn any() -> bool {
    return g_break_exec_on || g_break_watch_on;
}

fn inside(e: Entry&, a: u32) -> bool {
    return a >= e.address && (a - e.address) < e.length;
}

// PC に実行のブレークポイントがあれば、当たったことを記録して true。
fn exec_hit(pc: u32) -> bool {
    let a = pc & 0x00FFFFFF;
    for e in g_breaks {
        if e.id != 0 && e.kind == BREAK_EXEC && inside(e, a) {
            g_break_hit = Hit { pending: true, id: e.id, kind: BREAK_EXEC, pc: a, address: a, value: 0, is_write: false, length: e.length };
            return true;
        }
    }
    return false;
}

// a から size バイトのアクセス (値は big endian で value の下位 size バイト)。
// 最初に当たったものだけを記録する。
fn note(a: u32, size: u32, value: u32, write: bool, pc: u32) {
    if g_break_hit.pending || g_break_fetching { return; }
    for e in g_breaks {
        if e.id == 0 || e.kind == BREAK_EXEC { continue; }
        if e.kind == BREAK_READ && write { continue; }
        if e.kind == BREAK_WRITE && !write { continue; }
        for k in size {
            let at = (a + k) & 0x00FFFFFF;
            if inside(e, at) {
                let shift = ((size - 1 - k) * 8);
                let byte = ((value >> shift) & 0xFF) as u8;
                g_break_hit = Hit { pending: true, id: e.id, kind: e.kind, pc: pc & 0x00FFFFFF, address: at, value: byte,
                    is_write: write, length: e.length, access_address: a & 0x00FFFFFF, access_size: size, access_value: value };
                return;
            }
        }
    }
}
