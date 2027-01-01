// Sharp X68000 エミュレータの入口 (GUI、ヘッドレス、ARCL MCP)

import std;
import os;
import .x68k_bridge;
import .x68k_mfp;
import .x68k_fdc;
import .x68k_emu;
import .mcp_server;
import .x68k_session;
import .x68k_input;
import .x68k_config;
import .launch_args;
import .x68k_disk;
import .x68k_output;
import .x68k_ahead;
import .x68k_mercury;
import .m30_bus;

fn launch_error(message: const u8[:]) {
    write_stderr(message);
    exit(1);
}

fn print_help() {
    write_stderr(str(
        "Goose Sharp X68000\n",
        "Usage: arcl_windows_x68k_goose[.exe] [options] [disk-image]\n",
        "  --system-dir PATH    BIOS directory (default: keropi in the working directory)\n",
        "  --clock MHZ          10,16,25,33,50,66,75,100,150,200,250 (default: 10)\n",
        "  --scale 1|2          Initial GUI window scale\n",
        "  --mode 512|768       Initial display width (guest CRTC may change it)\n",
        "  --run-ahead N        Show the window N frames ahead (0-4) to cut input lag\n",
        "  --no-disk            Ignore all remembered GUI media; start empty\n",
        "  --mcp                ARCL MCP over stdio; ignores GUI preferences\n",
        "  --mcp-layers LIST    l0,l1,l2,l3,l4 or all (default: l0,l1)\n",
        "  --arcl-state-dir DIR Folder of the ARCL named save slots (default: arcl-state beside the executable)\n",
        "  --arcl-allow-root DIR  Folder that ARCL path arguments may use; repeatable, up to 8 (default: the working\n",
        "                       directory)\n",
        "  --no-window          Headless; ignores GUI preferences\n",
        "  --frames N           Stop after N frames (non-MCP)\n",
        "  --dump-frame PATH    Write a BMP screenshot (non-MCP)\n",
        "  --dump-after-frames N  Screenshot frame (default: 1200)\n",
        "  --ram N              Main RAM in MB, 1-12 (default: 12)\n",
        "  --mercury            Attach a Mercury Unit at $ECC000 (PCM, YMF288)\n",
        "  --cpu 68000|68030|68040|68060|060turbo  Machine: X68000 (default) or X68030 (iplrom30.dat, rom30.dat,\n",
        "                       sram030.dat; default clock 25). 68040: the X68030 with a 68040 and its FPU.\n",
        "                       68060: the X68030 with a 68060 (no FPU, MMU off; experimental)\n",
        "                       060turbo: a 68060 board with its FPU, MMU and local memory (iplrom60.dat; experimental)\n",
        "  --local-mem MB       060turbo only: local memory at $10000000, 16, 32, 64 or 128 (default: 16)\n",
        "  --ext-mem            X68030 / 68040 / 68060 only: 16 MB expansion RAM at $01000000 (TS-6BE16)\n",
        "  --help               Show this help\n",
        "No default disk. GUI preferences: arcl_windows_x68k_goose.ini in the working directory\n"));
}

fn write_dump(emu: X68kEmulator&, path: const u8[:]) {
    if !output::save_image(path, emu.ppu.fb[..], emu.ppu.screen_w, emu.ppu.screen_h) {
        write_stderr("dump-frame: FAILED to write\n");
    } else {
        write_stderr("dump-frame: wrote\n");
    }
}

fn print_banner(content_path: const u8[:], sys_dir: const u8[:]) {
    print("=================================================");
    print("  Goose Sharp X68000 Native Emulator            ");
    print("=================================================");
    print("CPU, devices and sound in Goose; host (Win32 or SDL2) in C");
    print("Content Disk : ", content_path);
    print("System ROMs  : ", sys_dir);
    if g_turbo060 { print("Machine      : X68030 (060turbo, ", g_m30_local_mem.len / 1048576, " MB local memory)"); }
    else { print("Machine      : ", if g_machine030 { if g_mpu060 { if g_m30_ext_on { "X68030 (68060, 16 MB expansion RAM)" } else { "X68030 (68060)" } } else if g_mpu040 { if g_m30_ext_on { "X68030 (68040, 16 MB expansion RAM)" } else { "X68030 (68040)" } } else if g_m30_ext_on { "X68030 (68030, 16 MB expansion RAM)" } else { "X68030 (68030)" } } else { "X68000 (68000)" }); }
    print("Clock / RAM  : ", c_get_cpu_mhz(), " MHz / ", x68k_ram_limit() / 1048576, " MB");
    print("Floppy Loaded: ", if disk::fd_loaded(0) { "Yes" } else { "No" });
    print("-------------------------------------------------");
}

fn open_window(screen_w: i32, screen_h: i32, scale: i32) -> bool {
    c_set_screen_mode(screen_w, screen_h);
    return win32_ui_init("Sharp X68000 Emulator - Goose Native", screen_w, screen_h, scale);
}

// ホストのキー入力をリングへ積むだけ。CPU への割り込みはフレーム内の Keyboard_Int が出す。
fn pump_host_keys(emu: X68kEmulator&) {
    var sc = win32_ui_get_key_scancode();
    while sc >= 0 {
        input::host_scancode(emu, sc as u8);
        sc = win32_ui_get_key_scancode();
    }
}

let UI_COMMAND_RESET = 3; // メニュー / F5
let UI_COMMAND_PAUSE = 4; // メニュー / Pause キー: 一時停止と再開
let UI_COMMAND_SHOT = 5;  // メニュー / PrintScreen キー (Linux): 画面を PNG で保存

// ウィンドウのメニューが出すディスクの出し入れ (c_gui_take_media_request の戻り値)
let MEDIA_FD0_INSERT = 1;
let MEDIA_FD0_EJECT = 2;
let MEDIA_FD1_INSERT = 3;
let MEDIA_FD1_EJECT = 4;
let MEDIA_HDD_INSERT = 5;
let MEDIA_HDD_EJECT = 6;

// メニューで選ばれた出し入れを行う。新しいディスクから起動し直すべきなら true。
fn apply_menu_media() -> bool {
    var path: u8[HOST_PATH_BYTES] = [0; HOST_PATH_BYTES];
    var len: i32 = 0;
    let request = c_gui_take_media_request(path[0], HOST_PATH_BYTES, len);
    if request == MEDIA_FD0_INSERT { return disk::fd_load(0, path[..len]); }
    if request == MEDIA_FD0_EJECT { disk::fd_eject(0); }
    if request == MEDIA_FD1_INSERT { disk::fd_load(1, path[..len]); }
    if request == MEDIA_FD1_EJECT { disk::fd_eject(1); }
    if request == MEDIA_HDD_INSERT && disk::hdd_load(path[..len]) {
        // IPL は SASI より先にフロッピーから起動するので、フロッピーは抜いておく。
        disk::fd_eject(0);
        disk::fd_eject(1);
        return true;
    }
    if request == MEDIA_HDD_EJECT { disk::hdd_eject(); }
    return false;
}

// 保存してある前回のディスク (x68k_config) を入れ直す。
fn mount_saved(key: i32, value: const u8[:]) {
    if value.len == 0 { return; }
    let ok = if key == GUI_HDD { disk::hdd_load(value) } else { disk::fd_load(key - GUI_FD0, value) };
    if !ok { write_stderr(str("warning: saved disk could not be loaded: ", value, "\n")); }
}

// 前回の終了時に入っていたディスクを、空のドライブへ入れ直す。
// 読めなかったものは設定からも消え、次回は試さない。
fn mount_saved_media() {
    var fd0: u8[>..] = [];
    var fd1: u8[>..] = [];
    var hdd: u8[>..] = [];
    fd0.append(config::path(GUI_FD0));
    fd1.append(config::path(GUI_FD1));
    hdd.append(config::path(GUI_HDD));
    disk::power_on();
    mount_saved(GUI_FD0, fd0);
    mount_saved(GUI_FD1, fd1);
    mount_saved(GUI_HDD, hdd);
}

// ウィンドウで捕まえているマウスの動きとボタンを、機械のマウス (SCC) へ渡す。
fn pump_host_mouse(emu: X68kEmulator&) {
    var dx: i32 = 0;
    var dy: i32 = 0;
    var buttons: i32 = 0;
    let captured = c_host_mouse(dx, dy, buttons);
    if !captured { emu.mmu.scc.set_buttons(false, false); return; }
    emu.mmu.scc.move(dx, dy);
    emu.mmu.scc.set_buttons((buttons & 1) != 0, (buttons & 2) != 0);
}

// State メニュー: 11〜13 はスロット 1〜3 へ保存、21〜23 はスロット 1〜3 から読み込み。
// スロットは作業ディレクトリのファイル state1.x68s〜state3.x68s で、終了しても残る。
let UI_COMMAND_SAVE_SLOT = 11;
let UI_COMMAND_LOAD_SLOT = 21;
let UI_STATE_SLOTS = 3;

fn slot_path(out: u8[>..]&, slot: i32) {
    format(out, "state", slot, ".x68s");
}

// ステートの保存と読み込みのメニューを行う。うまくいかなければ理由を出す。
// session の保存と読み込みは機械を止める (MCP はそれを待って次の指示を出す)。ウィンドウではすぐ再開する。
fn apply_state_command(emu: X68kEmulator&, command: i32) {
    if command == UI_COMMAND_PAUSE {
        if emu.is_paused { session::resume(emu, win32_ui_get_ticks_ms()); } else { session::pause(emu, win32_ui_get_ticks_ms()); }
        write_stderr(if emu.is_paused { "paused\n" } else { "resumed\n" });
        return;
    }
    if command == UI_COMMAND_SHOT {
        // 作業ディレクトリに、フレーム番号の付いた名前で書く
        let shot = str("x68k_", emu.total_frames, ".png");
        if output::save_image(shot, emu.ppu.fb[..], emu.ppu.screen_w, emu.ppu.screen_h) {
            write_stderr(str("screenshot: ", shot, "\n"));
        } else {
            c_ui_warning(str("Could not write ", shot, "."));
        }
        return;
    }
    let was_paused = emu.is_paused;
    var path: u8[>..] = [];
    if command >= UI_COMMAND_SAVE_SLOT && command < UI_COMMAND_SAVE_SLOT + UI_STATE_SLOTS {
        let slot = command - UI_COMMAND_SAVE_SLOT + 1;
        slot_path(path, slot);
        if !session::save_file(emu, slot, path) {
            c_ui_warning(str("Could not save the state to ", path, "."));
        }
    } else if command >= UI_COMMAND_LOAD_SLOT && command < UI_COMMAND_LOAD_SLOT + UI_STATE_SLOTS {
        let slot = command - UI_COMMAND_LOAD_SLOT + 1;
        slot_path(path, slot);
        let e = session::load_file(emu, slot, path);
        if e == state::StateFileError.WrongVersion {
            var why: u8[>..] = [];
            state::version_error_text(why);
            c_ui_warning(str("Could not load ", path, ": ", why, "."));
        } else if e != state::StateFileError.None {
            c_ui_warning(str("Could not load ", path, ": ", state::file_error_text(e), "."));
        }
    } else {
        return;
    }
    if !was_paused { session::resume(emu, win32_ui_get_ticks_ms()); }
}

// CPU メニューの番号: 0 = 68000 (X68000)、1 = 68030、2 = 68040、3 = 68060、4 = 060turbo (1-4 は X68030)。
fn cpu_choice() -> i32 {
    return if !g_machine030 { 0 } else if g_turbo060 { 4 } else if g_mpu060 { 3 } else if g_mpu040 { 2 } else { 1 };
}

// INI の cpu の値 (060turbo は 60060)。
fn cpu_choice_mhz(choice: i32) -> i32 {
    return if choice == 0 { 68000 } else if choice == 1 { 68030 } else if choice == 2 { 68040 } else if choice == 3 { 68060 } else { 60060 };
}

var ::g_local_mb: i32 = 16;   // 060turbo のローカルメモリ (--local-mem)

// 060turbo のボードを載せるか外す: ローカルメモリと iplrom60.dat (ROM30 を読んだあとに呼ぶ)。
fn setup_turbo(sys_dir: const u8[:], on: bool) -> const u8[:] {
    m30_local_setup(if on { g_local_mb } else { 0 });
    if !on { return ""; }
    return m30::load_iplrom60(sys_dir);
}

var ::g_ext_mem_wanted: bool = false; // --ext-mem。X68030 にしたときだけ載せる
var ::g_cpu_sys_dir: u8[>..] = [];    // CPU を切り替えるときに IPL ROM と ROM30 を読むフォルダ

// ウィンドウの CPU メニューで選ばれた機械へ切り替える。電源を入れ直すのと同じで、
// 今の機械の SRAM を書き戻し、IPL ROM、SRAM、ROM30 を選んだ機械のものに替えてからリセットする。
// クロックは --cpu と同じ既定 (X68000 は 10 MHz、X68030 は 25 MHz) にする。切り替えたら true。
fn switch_cpu(emu: X68kEmulator&, choice: i32) -> bool {
    guard choice >= 0 && choice <= 4 && choice != cpu_choice() else { return false; }
    let on030 = choice != 0;
    guard !on030 || m30::rom30_files_ok(g_cpu_sys_dir[..]) else {
        c_ui_warning("X68030 needs iplrom30.dat and rom30.dat in the BIOS folder.");
        return false;
    }
    guard choice != 4 || m30::iplrom60_ok(g_cpu_sys_dir[..]) else {
        c_ui_warning("060turbo needs iplrom60.dat in the BIOS folder.");
        return false;
    }
    if c_mem_switch_machine(if on030 { 1 } else { 0 }) == 0 {
        c_ui_warning("Could not load the IPL ROM for the selected machine.");
        return false;
    }
    g_machine030 = on030;
    g_mpu040 = choice >= 2;
    g_mpu060 = choice >= 3;
    g_turbo060 = choice == 4;
    g_m30_ext_on = on030 && g_ext_mem_wanted && !g_turbo060;
    g_hdd_limit = if on030 { HDD_MAX_SCSI_BYTES } else { HDD_MAX_BYTES };
    // SASI (X68000) は 40 MB まで。それより大きい SCSI のイメージは外す。
    if !on030 && disk::hdd_loaded() && disk::hdd_bytes() > HDD_MAX_BYTES {
        disk::hdd_eject();
        c_ui_warning("The hard disk image is larger than 40 MB, which the X68000 (SASI) cannot use, so it was ejected.");
    }
    if on030 {
        let note = m30::load_rom30(g_cpu_sys_dir[..]);
        if note.len > 0 && !(choice == 4 && m30::iplrom60_full(g_cpu_sys_dir[..])) { write_stderr(note); }
    }
    let turbo_note = setup_turbo(g_cpu_sys_dir[..], g_turbo060);
    if turbo_note.len > 0 { write_stderr(turbo_note); }
    m30::select_model(cpu_model());
    c_set_cpu_mhz(if on030 { 25 } else { 10 });
    config::set_int(GUI_CPU, cpu_choice_mhz(choice));
    config::store();
    session::reset(emu);
    c_set_cpu_choice(choice, 1, 1);
    write_stderr(str("CPU: switched to ", if choice == 0 { "X68000 (68000)" } else if choice == 1 { "X68030 (68030)" } else if choice == 2 { "X68030 (68040)" } else if choice == 3 { "X68030 (68060)" } else { "X68030 (060turbo)" }, "\n"));
    return true;
}

// 拡張メニューで Mercury Unit を付け外しする。電源を入れ直すのと同じで、リセットして再開する。
// 付け外ししたら true。
fn switch_mercury(emu: X68kEmulator&, request: i32) -> bool {
    guard request >= 0 && (request != 0) != mcry::enabled() else { return false; }
    mcry::set_enabled(request != 0);
    mcry::power_on();
    config::set_int(GUI_MERCURY, request);
    config::store();
    session::reset(emu);
    c_set_mercury_menu(request, 1);
    write_stderr(str("Mercury Unit: ", if request != 0 { "attached" } else { "removed" }, "\n"));
    return true;
}

// リセットの操作 (メニュー / F5) か、起動し直しの要るディスクの出し入れがあったか。
// emu を渡すと (ウィンドウで遊ぶとき)、State メニューもここで行う。
fn reset_requested(emu: X68kEmulator&, with_state: bool) -> bool {
    let command = win32_ui_get_command();
    if with_state || command == UI_COMMAND_PAUSE || command == UI_COMMAND_SHOT { apply_state_command(emu, command); }
    return apply_menu_media() || command == UI_COMMAND_RESET;
}

// ARCL MCP を標準入出力で受ける。C 版と同じく resume まで止めておき、stdin は待たずに見る。
fn run_mcp(emu: X68kEmulator&, want_window: bool, screen_w: i32, screen_h: i32, scale: i32) {
    emu.is_paused = true;
    if c_audio_init() == 0 {
        write_stderr("warning: no audio output device available; running silently\n");
    }

    var window_ok = false;
    if want_window {
        window_ok = open_window(screen_w, screen_h, scale);
        if !window_ok {
            write_stderr("warning: failed to open window; continuing MCP without one\n");
        } else {
            c_set_cpu_choice(cpu_choice(), 0, 0); // ARCL が動かしている間は切り替えない
        }
    }

    var io_buf: u8[65536] = [0; 65536];
    var is_running = true;
    // arcl_resume は実時間相当で走る (ARCL 共通仕様の連続実行)。1 フレームは CRTC の設定の長さで、
    // 次のフレームの時刻まで MCP の入力を待ちながら眠る。3 フレーム以上遅れたら追いかけない。
    var was_paused = true;
    var target_us: u64 = 0;
    while is_running {
        if window_ok && win32_ui_is_open() {
            win32_ui_poll();
            pump_host_keys(emu);
            if reset_requested(emu, false) { mcp::reset(emu); }
        }

        var wait_ms: i32 = 20;
        if !emu.is_paused {
            let now_us = win32_ui_get_time_us();
            if was_paused { target_us = now_us; was_paused = false; }
            wait_ms = if target_us > now_us { ((target_us - now_us + 999) / 1000) as i32 } else { 0 };
        } else {
            was_paused = true;
        }
        let read_len = c_io_poll_line(io_buf[0], 65536, wait_ms);
        if read_len < 0 { break; }
        if read_len > 0 { mcp::dispatch(emu, io_buf[..read_len], is_running); continue; }

        if !emu.is_paused && !was_paused {
            let now_us = win32_ui_get_time_us();
            if now_us < target_us { continue; }
            session::follow_host_clock(emu);
            // 仕様 12.3: 自由実行中のブレークポイント・watchpoint の命中で止める
            session::run_free_frame(emu);
            if window_ok && win32_ui_is_open() { win32_ui_render_fb(); }
            let frame_period_us: u64 = (emu::frame_cycles10(emu.mmu) / 10) as u64;
            target_us += frame_period_us;
            if now_us > target_us + frame_period_us * 3 { target_us = now_us; }
        }
    }

}

// ウィンドウ (Windows は Win32、Linux は SDL2) で実時間に合わせて動かす。max_frames > 0 ならその数で終わる。
fn run_gui(emu: X68kEmulator&, screen_w: i32, screen_h: i32, scale: i32, max_frames: i64, dump_path: const u8[:], dump_after: i64) {
    if !open_window(screen_w, screen_h, scale) {
        print("ERROR: Failed to create the window!");
        return;
    }
    print("Window opened (", screen_w, "x", screen_h, "). Close window or press ESC to exit.");

    c_set_cpu_choice(cpu_choice(), if m30::rom30_files_ok(g_cpu_sys_dir[..]) { 1 } else { 0 }, 1);
    c_set_mercury_menu(if mcry::enabled() { 1 } else { 0 }, 1);
    var dumped = false;
    var pace = AheadPace { frames: c_get_run_ahead(), .. };
    var target_time_us: u64 = win32_ui_get_time_us();
    while win32_ui_is_open() {
        let keys = win32_ui_poll();
        if (keys & (1 << 8)) != 0 { break; } // ESC

        pump_host_keys(emu);
        emu.mmu.joy1 = c_host_joy_byte() as u8;
        pump_host_mouse(emu);
        config::sync_from_host();

        if switch_cpu(emu, c_take_cpu_request()) || switch_mercury(emu, c_take_mercury_request()) {
            win32_ui_render_fb();
            session::resume(emu, win32_ui_get_ticks_ms());
            target_time_us = win32_ui_get_time_us();
        } else if reset_requested(emu, true) {
            session::reset(emu);
            win32_ui_render_fb();
            session::resume(emu, win32_ui_get_ticks_ms()); // GUI は再開する。MCP は止めたまま。
            target_time_us = win32_ui_get_time_us();
        }

        let work_start_us = win32_ui_get_time_us();
        if !emu.is_paused {
            session::follow_host_clock(emu);
            session::run_frame(emu);
        }

        if max_frames > 0 && emu.total_frames >= max_frames { break; }
        if dump_path.len > 0 && !dumped && emu.total_frames >= dump_after {
            write_dump(emu, dump_path);
            dumped = true;
        }

        // 先読みを使うなら、本当のフレームの代わりに run_ahead フレーム先の画面を出す (x68k_ahead)。
        // メニューの値は上限。実時間に間に合う数まで pace が下げる (高いクロックでは減る)。
        let run_ahead = pace.frames;
        var shown = false;
        if !emu.is_paused {
            shown = ahead::peek(emu, run_ahead) {
                c_set_screen_mode(emu.ppu.screen_w, emu.ppu.screen_h);
                win32_ui_render_fb();
            };
        }
        if !shown { win32_ui_render_fb(); }

        // CRTC の設定から決まる 1 フレーム (768x512 31 kHz で約 18031 us、55.46 Hz)。
        let frame_period_us: u64 = (emu::frame_cycles10(emu.mmu) / 10) as u64;
        if !emu.is_paused {
            let before = pace.frames;
            ahead::pace(pace, c_get_run_ahead(), win32_ui_get_time_us() - work_start_us, frame_period_us);
            if pace.frames != before { write_stderr(str("run-ahead: ", pace.frames, " frames\n")); }
        } else {
            pace.frames = min(pace.frames, c_get_run_ahead());
        }
        target_time_us += frame_period_us;
        let now_us = win32_ui_get_time_us();
        if target_time_us > now_us {
            win32_ui_wait_until_us(target_time_us);
        } else if (now_us - target_time_us) > (frame_period_us * 3) {
            // 3 フレーム以上遅れたら追いかけない。
            target_time_us = now_us;
        }
    }

    config::store();
}

// ウィンドウなしで frames フレームだけ進める。
// run_ahead > 0 なら毎フレーム先読みして戻す (見せる画面はないが、戻したあとが同じかを確かめられる)。
fn run_headless(emu: X68kEmulator&, frames: i64, dump_path: const u8[:], run_ahead: i32) {
    for _ in frames {
        session::follow_host_clock(emu);
        session::run_frame(emu);
        ahead::peek(emu, run_ahead) {};
    }
    if dump_path.len > 0 { write_dump(emu, dump_path); }
    write_stderr(str("frames: ", emu.total_frames, "\n"));
}

fn main() {
    var opt = LaunchOptions {};
    // 引数 0 はプログラム名。読むだけなので const のスライスの並びに写す
    // (u8[:] の並びは、そのままでは const u8[:] の並びとして渡せない)。
    let raw_args = args();
    var cmd_args: const u8[:][>..] = [];
    for arg in raw_args[1..] { cmd_args.push(arg); }
    let problem = launch::parse(cmd_args, opt);
    if problem.len > 0 { launch_error(problem); }
    if opt.help { print_help(); return; }
    if opt.layers >= 0 { mcp::set_layers(opt.layers); }
    if opt.state_dir.len > 0 { mcp::set_state_dir(opt.state_dir[..]); }
    for root in opt.allow_roots {
        if !mcp::add_allow_root(root[..]) { launch_error(str("--arcl-allow-root: no such folder: ", root, "\n")); }
    }

    let mcp_mode = opt.mcp_mode;
    let no_window = opt.no_window;
    let content_path = opt.content_path[..];
    var sys_dir: u8[>..] = [];
    sys_dir.append(opt.sys_dir);
    var clock_mhz = opt.clock_mhz;
    var screen_w = opt.screen_w;
    let screen_h = opt.screen_h;
    var scale = opt.scale;
    let gui_preferences = !mcp_mode && !no_window;
    config::open(gui_preferences);
    // ARCL とヘッドレス実行は毎回同じ SRAM から始める。終了時に sram.dat を書き戻すのは GUI だけ。
    c_sram_set_persist(if gui_preferences { 1 } else { 0 });
    if !opt.sys_set { sys_dir.clear(); sys_dir.append(config::path(GUI_BIOS)); }
    // ウィンドウで遊ぶときは、--cpu がなければ前回 CPU メニューで選んだ機械にする (INI の cpu)。
    // X68030 の ROM がなくなっていれば X68000 で起動する。
    var cpu_from_ini = false;
    if gui_preferences && !opt.cpu_set && sys_dir.len > 0 {
        let saved = config::int_value(GUI_CPU);
        if saved != 68000 {
            if m30::rom30_files_ok(sys_dir[..]) {
                opt.machine030 = true;
                opt.mpu040 = saved == 68040 || saved == 68060 || saved == 60060;
                opt.mpu060 = saved == 68060 || saved == 60060;
                opt.turbo060 = saved == 60060 && m30::iplrom60_ok(sys_dir[..]);
                if saved == 60060 && !opt.turbo060 { write_stderr("note: the saved CPU is 060turbo, but iplrom60.dat is missing; starting the X68030 with a 68060\n"); }
                cpu_from_ini = true;
            } else {
                write_stderr("note: the saved CPU is X68030, but iplrom30.dat / rom30.dat are missing; starting the X68000\n");
            }
        }
    }
    // --cpu 68030 / 68040 の既定は 25 MHz。INI から機械を決めたときは INI のクロックを使う。
    if !opt.clock_set { clock_mhz = if opt.machine030 && !cpu_from_ini { 25 } else { config::int_value(GUI_CLOCK) }; }
    if !opt.mode_set { screen_w = config::int_value(GUI_WIDTH); }
    if !opt.scale_set { scale = config::int_value(GUI_SCALE); }
    let run_ahead = if opt.ahead_set { opt.run_ahead } else { config::int_value(GUI_AHEAD) };
    config::set_int(GUI_AHEAD, run_ahead);
    c_set_run_ahead(run_ahead); // メニューの印。ウィンドウでは毎フレームここから読む
    config::set_int(GUI_WIDTH, screen_w);
    if sys_dir.len == 0 { launch_error("BIOS directory is empty; use --system-dir PATH\n"); }

    if c_set_cpu_mhz(clock_mhz) == 0 {
        launch_error("--clock must be 10, 16, 25, 33, 50, 66, 75, 100, 150, 200, or 250\n");
    }
    // ウィンドウで遊ぶときは、--mercury がなくても拡張メニューで付けていれば付ける (INI の mercury)。
    mcry::set_enabled(opt.mercury || (gui_preferences && config::int_value(GUI_MERCURY) == 1));
    g_machine030 = opt.machine030;
    g_mpu040 = opt.machine030 && opt.mpu040;
    g_mpu060 = opt.machine030 && opt.mpu060;
    g_turbo060 = opt.machine030 && opt.turbo060;
    g_local_mb = opt.local_mb;
    g_m30_ext_on = opt.machine030 && opt.ext_mem && !opt.turbo060;
    g_ext_mem_wanted = opt.ext_mem;
    g_cpu_sys_dir.append(sys_dir[..]);
    c_set_machine030(if opt.machine030 { 1 } else { 0 }); // IPL ROM と SRAM のファイル名
    if opt.machine030 { g_hdd_limit = HDD_MAX_SCSI_BYTES; } // HDD は内蔵 SCSI の 512 バイトのセクタ
    if c_mem_set_ram_mb(opt.ram_mb) == 0 {
        write_stderr("failed to set RAM size\n");
        return;
    }

    // ハードウェアメモリ (RAM 1-12 MB, ROM, VRAM) の初期化
    let mem_ok = x68k_mem_init(sys_dir[..]);
    if mem_ok != 0 { config::set_path(GUI_BIOS, sys_dir[..]); } // 保存するときに書く BIOS のフォルダ
    if mem_ok == 0 {
        write_stderr(str("Could not initialize BIOS/memory from: ", sys_dir, " (", if opt.machine030 { "iplrom30.dat or iplrom.dat" } else { "iplrom.dat" }, " 128 KiB, cgrom.dat 768 KiB required)\n"));
        if !mcp_mode && !no_window { c_startup_error(); }
        exit(1);
    }
    if gui_preferences && !opt.content_set {
        mount_saved_media();
    } else {
        disk::power_on();
        if content_path.len > 0 {
            let loaded = if disk::path_is_hdd(content_path) { disk::hdd_load(content_path) } else { disk::fd_load(0, content_path) };
            if !loaded {
                x68k_mem_destroy();
                launch_error("disk image could not be loaded\n");
            }
        }
    }

    if opt.machine030 {
        let note = m30::load_rom30(sys_dir[..]);
        if note.len > 0 && !mcp_mode && !(g_turbo060 && m30::iplrom60_full(sys_dir[..])) { write_stderr(note); }
    }
    if g_turbo060 {
        let note = setup_turbo(sys_dir[..], true);
        if note.len > 0 {
            x68k_mem_destroy();
            launch_error(note);
        }
    }

    // Goose ネイティブ X68000 エミュレータ本体の初期化
    var emu = X68kEmulator {};
    emu.init();
    // GUI の時計はホストに合わせる。ARCL とヘッドレスは XEiJ と同じ 2026-01-01 固定から始め、
    // 毎回同じように再生できるようにする。
    if !mcp_mode && !no_window { emu.mmu.rtc.init(c_host_local_seconds()); }

    if mcp_mode {
        run_mcp(emu, !no_window, screen_w, screen_h, scale);
    } else if !no_window {
        print_banner(content_path, sys_dir);
        run_gui(emu, screen_w, screen_h, scale, opt.max_frames, opt.dump_path[..], opt.dump_after);
    } else {
        print_banner(content_path, sys_dir);
        // --frames がなければ、前の検査で --dump-frame があることが分かっている。
        run_headless(emu, if opt.frames_set { opt.max_frames } else { opt.dump_after }, opt.dump_path[..], run_ahead);
    }
    // 終了処理はどの起動の形でも同じ。win32_ui_destroy は開いているものだけを閉じる
    // (ウィンドウ、音声、タイマー)。x68k_mem_destroy は SRAM を書き戻し (GUI のみ)、メモリを放す。
    win32_ui_destroy();
    x68k_mem_destroy();
}
