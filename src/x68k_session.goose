// フロントエンドが共有する操作。JSON の解析と応答の組み立ては、受け取る側 (アダプタ) が持つ。
// 機械のチェックポイントは x68k_state にある。
import .x68k_emu;
import .x68k_state;
import .x68k_input;
import .x68k_break;
namespace session;

let ::SNAPSHOT_INVALID = -1;
let ::SNAPSHOT_FULL = -2;
let ::SNAPSHOT_CAPTURE_FAILED = -3;

// 機械のクロックは emu.clock_mhz だけが持つ。ウィンドウのメニュー (C) で選んだ値は、
// フロントエンドがフレームの前にここで取り込む。
fn follow_host_clock(emu: X68kEmulator&) {
    emu.clock_mhz = c_get_cpu_mhz();
}

// 仕様 12.3: 自由実行 (arcl_resume) がブレークポイント・watchpoint で止まった。
// 当たったものは g_break_hit にある。時間を進める操作で消える。
var ::g_free_run_break = false;

fn run_frame(emu: X68kEmulator&) {
    g_free_run_break = false;
    emu.run_frame();
    emu.present();
    let s .= emu.session;
    if !s.rewind_on || s.rewind_interval < 1 || emu.total_frames <= 0 { return; }
    if (emu.total_frames % (s.rewind_interval)) != 0 { return; }
    guard state::capture(emu, STATE_REWIND, s.rewind_next) else { return; }
    s.rewind_next = (s.rewind_next + 1) % REWIND_SLOTS;
    if s.rewind_count < REWIND_SLOTS { s.rewind_count += 1; }
}

// 自由実行の 1 フレーム。ブレークポイント・watchpoint に当たったらデバッガと同じく止める
// (is_paused にし、g_free_run_break を立てる。フレームの残りは次に進めたときに続ける)。
fn run_free_frame(emu: X68kEmulator&) {
    g_break_hit = BreakHit {};
    emu.break_stop = brk::any();
    run_frame(emu);
    emu.break_stop = false;
    if emu.hit_break {
        emu.is_paused = true;
        g_free_run_break = true;
    }
}

// frames フレーム進める。until_break ならブレークポイントに当たったところで止める
// (当たったフレームも数える)。進めたフレーム数を返す。
fn run(emu: X68kEmulator&, frames: i32, until_break: bool) -> i32 {
    if frames < 1 || frames > 36000 { return 0; }
    emu.is_paused = true;
    emu.hit_break = false;
    g_break_hit = BreakHit {};
    emu.break_stop = until_break;
    var used: i32 = 0;
    for _ in frames {
        run_frame(emu);
        used += 1;
        if emu.hit_break { break; }
    }
    emu.break_stop = false;
    return used;
}

// 再開してからの実測 fps と、CRTC が決める公称値に対する百分率。
fn measure(emu: X68kEmulator&, now: u64) -> i32, i32 {
    let s .= emu.session;
    let elapsed = (now - s.speed_start_ms) as i64;
    let frames = emu.total_frames - s.speed_start_frame;
    let fps = if elapsed > 50 { ((frames * 1000) / elapsed) as i32 } else { 0 };
    return fps, (fps * 100) / emu::nominal_fps(emu.mmu);
}

fn pause(emu: X68kEmulator&, now: u64) {
    let s .= emu.session;
    if !emu.is_paused && s.speed_live {
        let fps, pct = measure(emu, now);
        s.speed_fps = fps;
        s.speed_pct = pct;
        s.speed_have = true;
        s.speed_live = false;
    }
    emu.is_paused = true;
}

fn resume(emu: X68kEmulator&, now: u64) {
    g_free_run_break = false;
    if emu.is_paused {
        emu.session.speed_live = true;
        emu.session.speed_start_ms = now;
        emu.session.speed_start_frame = emu.total_frames;
    }
    emu.is_paused = false;
}

// fps、公称比の百分率、実行中かどうか。停止中は最後に測った値を返す。
fn speed(emu: X68kEmulator&, now: u64) -> i32, i32, bool {
    let s .= emu.session;
    if s.speed_live && !emu.is_paused {
        let fps, pct = measure(emu, now);
        return fps, pct, true;
    }
    if s.speed_have { return s.speed_fps, s.speed_pct, false; }
    return 0, 0, false;
}

fn reset(emu: X68kEmulator&) {
    g_free_run_break = false;
    emu.reset();
}

fn save(emu: X68kEmulator&, slot: i32) -> bool {
    guard state::capture(emu, STATE_SLOT, slot) else { return false; }
    emu.is_paused = true;
    return true;
}

fn load(emu: X68kEmulator&, slot: i32) -> bool {
    g_free_run_break = false;
    return state::restore(emu, STATE_SLOT, slot);
}

// いまの状態をスロットへ取り、同じ内容をファイルにも書く。
fn save_file(emu: X68kEmulator&, slot: i32, path: const u8[:]) -> bool {
    return save(emu, slot) && state::save_file(STATE_SLOT, slot, path);
}

// ファイルをスロットへ読み込み、その状態に戻す。
fn load_file(emu: X68kEmulator&, slot: i32, path: const u8[:]) -> state::StateFileError {
    let e = state::load_file(STATE_SLOT, slot, path);
    if e != state::StateFileError.None { return e; }
    return if load(emu, slot) { state::StateFileError.None } else { state::StateFileError.Rejected };
}

fn snapshot_find(emu: X68kEmulator&, name: const u8[:]) -> i32 {
    if name.len == 0 || name.len > SNAPSHOT_NAME_MAX { return -1; }
    for idx: i32 in SNAPSHOT_SLOTS {
        if state::saved(STATE_SNAPSHOT, idx) && emu.session.snapshot_names[idx] == name { return idx; }
    }
    return -1;
}

fn snapshot_name(emu: X68kEmulator&, idx: i32, out: u8[>..]&) {
    guard state::saved(STATE_SNAPSHOT, idx) else { return; }
    out.append(emu.session.snapshot_names[idx]);
}

fn snapshot_create(emu: X68kEmulator&, name: const u8[:]) -> i32 {
    if name.len == 0 || name.len > SNAPSHOT_NAME_MAX { return SNAPSHOT_INVALID; }
    var idx = snapshot_find(emu, name);
    if idx < 0 {
        for i: i32 in SNAPSHOT_SLOTS {
            if !state::saved(STATE_SNAPSHOT, i) {
                idx = i;
                break;
            }
        }
    }
    if idx < 0 { return SNAPSHOT_FULL; }
    guard state::capture(emu, STATE_SNAPSHOT, idx) else { return SNAPSHOT_CAPTURE_FAILED; }
    // 取り込みに成功してから情報を書き込む (上書きに失敗した場合も含む)。
    emu.session.snapshot_names[idx] = name;
    emu.is_paused = true;
    return idx;
}

fn snapshot_restore(emu: X68kEmulator&, name: const u8[:]) -> bool {
    return state::restore(emu, STATE_SNAPSHOT, snapshot_find(emu, name));
}

fn snapshot_delete(emu: X68kEmulator&, name: const u8[:]) -> bool {
    let idx = snapshot_find(emu, name);
    if idx < 0 { return false; }
    state::drop(STATE_SNAPSHOT, idx);
    emu.session.snapshot_names[idx] = "";
    return true;
}

fn rewind_enable(emu: X68kEmulator&, interval: i32) -> bool {
    if interval < 10 || interval > 36000 { return false; }
    emu.session.rewind_on = true;
    emu.session.rewind_interval = interval;
    emu.session.rewind_count = 0;
    emu.session.rewind_next = 0;
    return true;
}

fn rewind_disable(emu: X68kEmulator&) {
    emu.session.rewind_on = false;
    emu.session.rewind_count = 0;
    emu.session.rewind_next = 0;
    for idx: i32 in REWIND_SLOTS { state::drop(STATE_REWIND, idx); }
}

fn rewind_restore(emu: X68kEmulator&, steps: i32) -> bool {
    let s .= emu.session;
    if steps < 1 || steps > s.rewind_count { return false; }
    var idx = s.rewind_next - steps;
    while idx < 0 { idx += REWIND_SLOTS; }
    guard state::restore(emu, STATE_REWIND, idx) else { return false; }
    s.rewind_count -= steps;
    s.rewind_next = idx;
    return true;
}

// 文字の送り出しの予定は、type / exec / macro のアダプタで共有する。
fn type_char(emu: X68kEmulator&, ch: u8, hold: i32) -> i32 {
    let code, shift, ok = input::type_scancode(ch);
    if hold < 1 || hold > 3600 || !ok { return 0; }
    var frames: i32 = 0;
    if shift { input::type_set_key(emu, 0x70, true); run_frame(emu); frames += 1; }
    input::type_set_key(emu, code, true);
    for _ in hold { run_frame(emu); }
    frames += hold;
    input::type_set_key(emu, code, false);
    if shift { input::type_set_key(emu, 0x70, false); }
    run_frame(emu);
    return frames + 1;
}

fn key_tap(emu: X68kEmulator&, code: i32, frames: i32) -> bool {
    if code < 0 || code >= 128 || frames < 1 || frames > 3600 { return false; }
    input::key(emu, code, true);
    for _ in frames { run_frame(emu); }
    input::key(emu, code, false);
    return true;
}

fn joy_tap(emu: X68kEmulator&, port: i32, mask: u8, frames: i32) -> bool {
    if frames < 1 || frames > 3600 { return false; }
    guard input::joy(emu, port, mask, true) else { return false; }
    for _ in frames { run_frame(emu); }
    input::joy(emu, port, mask, false);
    return true;
}
