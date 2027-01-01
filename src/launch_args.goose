// 起動引数の解釈。ここでは値を読み取るだけで、設定ファイルや機械には触らない。
// 何かを実行に移すのは main の役目なので、この部分だけを単体テストで確かめられる。

import std;
import .x68k_bridge;
import .mcp_server;
import .x68k_config;
namespace launch;

let MAX_ALLOW_ROOTS = 8;

struct Options {
    content_path: u8[..HOST_PATH_BYTES] = [], // 起動するディスクイメージ。空ならディスクなし
    sys_dir: u8[..HOST_PATH_BYTES] = [],      // BIOS のフォルダ (--system-dir)
    dump_path: u8[..HOST_PATH_BYTES] = [],    // --dump-frame の出力先。空なら書かない
    state_dir: u8[..HOST_PATH_BYTES] = [],    // --arcl-state-dir。ARCL の名前付きスロットのフォルダ。空なら実行ファイルの隣の arcl-state
    allow_roots: u8[..HOST_PATH_BYTES][..MAX_ALLOW_ROOTS] = [], // --arcl-allow-root。ARCL の path で触れてよいフォルダ。空なら作業フォルダ
    clock_mhz: i32 = 10,
    screen_w: i32 = 768,
    screen_h: i32 = 512,
    scale: i32 = 1,
    max_frames: i64 = -1,   // --frames。-1 は無制限
    dump_after: i64 = 1200, // --dump-after-frames
    run_ahead: i32 = 0,     // --run-ahead。ウィンドウで先読みして見せるフレーム数
    layers: i32 = -1,       // --mcp-layers のビット集合。-1 は指定なし
    mcp_mode: bool = false,
    no_window: bool = false,
    help: bool = false,
    ram_mb: i32 = 12,       // --ram。メイン RAM の MB (1-12)。arcl_windows_x68k の既定は 2
    mercury: bool = false,  // --mercury。Mercury Unit を付ける。arcl_windows_x68k は常に付いている
    machine030: bool = false, // --cpu 68030。X68030 (68030、IPLROM30、ROM30)
    mpu040: bool = false,     // --cpu 68040。X68030 の機械に 68040 (FPU 付き) を載せる (arcl と同じ)
    mpu060: bool = false,     // --cpu 68060。X68030 の機械に 68060 (FPU なし、MMU なし) を載せる。mpu040 も立てる
    turbo060: bool = false,   // --cpu 060turbo。68060 に FPU と MMU、ローカルメモリ、iplrom60.dat (060turbo のボード)
    local_mb: i32 = 16,       // --local-mem。060turbo のローカルメモリの MB (16、32、64、128)
    local_set: bool = false,
    cpu_set: bool = false,    // --cpu を指定した (なければ GUI では INI の cpu を使う)
    ext_mem: bool = false,    // --ext-mem。X68030 の拡張 RAM (TS-6BE16、16 MB)
    // 指定されたかどうか。指定のないものは、GUI では保存してある設定で補う。
    frames_set: bool = false,
    sys_set: bool = false,
    clock_set: bool = false,
    mode_set: bool = false,
    scale_set: bool = false,
    ahead_set: bool = false,
    content_set: bool = false, // ディスクが指定された。--no-disk も含む
}
type ::LaunchOptions = launch::Options;

fn set_path(slot: u8[..HOST_PATH_BYTES]&, path: const u8[:]) -> bool {
    if path.len > HOST_PATH_BYTES { return false; }
    slot.clear();
    slot.append(path);
    return true;
}

// 範囲 lo..hi の整数を読む。
fn number(text: const u8[:], lo: i64, hi: i64) -> i64, bool {
    let n, ok = parse_int(text);
    return n, ok && n >= lo && n <= hi;
}

// 値を取るオプションかどうか。
fn takes_value(arg: const u8[:]) -> bool {
    return arg == "--mode" || arg == "--system-dir" || arg == "--clock" || arg == "--scale" || arg == "--frames"
        || arg == "--dump-frame" || arg == "--dump-after-frames" || arg == "--mcp-layers" || arg == "--ram" || arg == "--run-ahead"
        || arg == "--cpu" || arg == "--machine" || arg == "--arcl-state-dir" || arg == "--arcl-allow-root" || arg == "--local-mem";
}

// 値を取るオプション 1 つを opt に反映する。問題があればその説明を返す。
fn apply_value(opt: Options&, name: const u8[:], value: const u8[:]) -> const u8[:] {
    if name == "--mode" {
        if value == "512" || value == "512x512" { opt.screen_w = 512; }
        else if value == "768" || value == "768x512" { opt.screen_w = 768; }
        else { return "--mode must be 512 or 768\n"; }
        opt.mode_set = true;
    } else if name == "--system-dir" {
        guard set_path(opt.sys_dir, value) else { return "--system-dir: the path is too long\n"; }
        opt.sys_set = true;
    } else if name == "--clock" {
        let n, ok = number(value, 1, 250);
        guard ok else { return "invalid --clock value\n"; }
        opt.clock_mhz = n as i32;
        opt.clock_set = true;
    } else if name == "--scale" {
        let n, ok = number(value, 1, 2);
        guard ok else { return "--scale must be 1 or 2\n"; }
        opt.scale = n as i32;
        opt.scale_set = true;
    } else if name == "--frames" {
        let n, ok = number(value, 1, 0x7FFFFFFFFFFFFFFF);
        guard ok else { return "--frames must be a positive integer\n"; }
        opt.max_frames = n;
        opt.frames_set = true;
    } else if name == "--arcl-state-dir" {
        guard value.len > 0 else { return "--arcl-state-dir: the path is empty\n"; }
        guard set_path(opt.state_dir, value) else { return "--arcl-state-dir: the path is too long\n"; }
    } else if name == "--arcl-allow-root" {
        guard value.len > 0 else { return "--arcl-allow-root: the path is empty\n"; }
        guard opt.allow_roots.len < MAX_ALLOW_ROOTS else { return "--arcl-allow-root: at most 8 folders\n"; }
        var root: u8[..HOST_PATH_BYTES] = [];
        guard set_path(root, value) else { return "--arcl-allow-root: the path is too long\n"; }
        opt.allow_roots.push(root);
    } else if name == "--dump-frame" {
        guard set_path(opt.dump_path, value) else { return "--dump-frame: the path is too long\n"; }
    } else if name == "--dump-after-frames" {
        let n, ok = number(value, 1, 0x7FFFFFFFFFFFFFFF);
        guard ok else { return "--dump-after-frames must be positive\n"; }
        opt.dump_after = n;
    } else if name == "--mcp-layers" {
        let mask = mcp::parse_layers(value);
        if mask < 0 { return "--mcp-layers: expected l0,l1,l2,l3,l4 or all\n"; }
        opt.layers = mask;
    } else if name == "--run-ahead" {
        let n, ok = number(value, 0, AHEAD_SHOW_MAX);
        guard ok else { return "--run-ahead must be 0 to 4\n"; }
        opt.run_ahead = n as i32;
        opt.ahead_set = true;
    } else if name == "--cpu" || name == "--machine" {
        opt.cpu_set = true;
        opt.mpu060 = false;
        opt.turbo060 = false;
        if value == "68000" || value == "000" || value == "x68000" || value == "X68000" { opt.machine030 = false; opt.mpu040 = false; }
        else if value == "68030" || value == "030" || value == "x68030" || value == "X68030" { opt.machine030 = true; opt.mpu040 = false; }
        else if value == "68040" || value == "040" || value == "x68040" || value == "X68040" { opt.machine030 = true; opt.mpu040 = true; }
        else if value == "68060" || value == "060" || value == "x68060" || value == "X68060" { opt.machine030 = true; opt.mpu040 = true; opt.mpu060 = true; }
        else if value == "060turbo" || value == "68060turbo" || value == "turbo060" { opt.machine030 = true; opt.mpu040 = true; opt.mpu060 = true; opt.turbo060 = true; }
        else { return "--cpu must be 68000, 68030, 68040, 68060 or 060turbo\n"; }
    } else if name == "--local-mem" {
        let n, ok = number(value, 16, 128);
        guard ok && (n == 16 || n == 32 || n == 64 || n == 128) else { return "--local-mem must be 16, 32, 64 or 128\n"; }
        opt.local_mb = n as i32;
        opt.local_set = true;
    } else if name == "--ram" {
        let n, ok = number(value, 1, 12);
        guard ok else { return "--ram must be 1 to 12\n"; }
        opt.ram_mb = n as i32;
    }
    return "";
}

// args (プログラム名を除いた引数) を読んで opt に入れる。最初に見つけた問題の説明を返し、
// 問題がなければ空の文字列を返す。
fn parse(args: const u8[:][:], opt: Options&) -> const u8[:] {
    var positional = false; // "--" の後ろは、'-' で始まっていてもディスクイメージの名前
    var i = 0;
    while i < args.len {
        let arg = args[i];
        i += 1;
        if !positional && arg == "--" {
            positional = true;
        } else if !positional && takes_value(arg) && i < args.len {
            let problem = apply_value(opt, arg, args[i]);
            if problem.len > 0 { return problem; }
            i += 1;
        } else if !positional && (arg == "--help" || arg == "-h") {
            opt.help = true;
        } else if !positional && arg == "--mcp" {
            opt.mcp_mode = true;
        } else if !positional && arg == "--no-window" {
            opt.no_window = true;
        } else if !positional && arg == "--mercury" {
            opt.mercury = true;
        } else if !positional && arg == "--ext-mem" {
            opt.ext_mem = true;
        } else if !positional && arg == "--no-ext-mem" {
            opt.ext_mem = false;
        } else if !positional && (arg == "-768" || arg == "--768" || arg == "-512" || arg == "--512") {
            opt.screen_w = if arg == "-512" || arg == "--512" { 512 } else { 768 };
            opt.mode_set = true;
        } else if !positional && arg == "--no-disk" {
            opt.content_path.clear();
            opt.content_set = true;
        } else {
            if !positional && arg.len > 0 && arg[0] == '-' {
                return "unknown option or missing option value (use --help)\n";
            }
            guard set_path(opt.content_path, arg) else { return "the disk image path is too long\n"; }
            opt.content_set = true;
        }
    }
    if opt.help { return ""; }
    if opt.ext_mem && !opt.machine030 { return "--ext-mem needs --cpu 68030, 68040 or 68060\n"; }
    if opt.ext_mem && opt.turbo060 { return "--ext-mem cannot be used with --cpu 060turbo (the board has its own local memory)\n"; }
    if opt.local_set && !opt.turbo060 { return "--local-mem needs --cpu 060turbo\n"; }
    if opt.no_window && !opt.mcp_mode && !opt.frames_set && opt.dump_path.len == 0 {
        return "--no-window requires --frames N or --dump-frame PATH\n";
    }
    return "";
}
