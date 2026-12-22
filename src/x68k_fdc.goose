// Sharp X68000 のフロッピーディスクコントローラ (uPD72065 / FDC)

import .x68k_bridge;
import .x68k_disk;
namespace fdc;

// uPD72065 のコマンド番号 (コマンドバイトの下位 5 bit)
let ::FDC_READ_DIAGNOSTIC = 2;
let ::FDC_SPECIFY = 3;
let ::FDC_SENSE_DEVICE = 4;
let ::FDC_WRITE_DATA = 5;
let ::FDC_READ_DATA = 6;
let ::FDC_RECALIBRATE = 7;
let ::FDC_SENSE_INT = 8;
let ::FDC_WRITE_DELETED = 9;
let ::FDC_READ_ID = 10;
let ::FDC_READ_DELETED = 12;
let ::FDC_WRITE_ID = 13;
let ::FDC_SEEK = 15;
let ::FDC_SCAN_EQUAL = 17;
let ::FDC_SCAN_LOW_OR_EQUAL = 25;
let ::FDC_SCAN_HIGH_OR_EQUAL = 29;

// ステータスレジスタのビット (uPD72065)
let ::FDC_ST0_IC: u8 = 0x80;     // 無効なコマンド (割り込みの要因なし)
let ::FDC_ST0_AT: u8 = 0x40;     // 異常終了
let ::FDC_ST0_SE: u8 = 0x20;     // シーク終了
let ::FDC_ST0_EC: u8 = 0x10;     // 装置の異常 (ドライブなし)
let ::FDC_ST0_NR: u8 = 0x08;     // ノットレディ (ディスクなし)
let ::FDC_ST1_ND: u8 = 0x04;     // データなし (セクタが見つからない)
let ::FDC_ST3_T0: u8 = 0x10;     // トラック 0
let ::FDC_ST3_RY: u8 = 0x20;     // レディ
let ::FDC_MSR_RQM: u8 = 0x80;    // データレジスタを読み書きできる
let ::FDC_MSR_DIO: u8 = 0x40;    // 向きが FDC → CPU
let ::FDC_MSR_CB: u8 = 0x10;     // コマンドを処理中
let ::FDC_US_HD: u8 = 0x04;      // US バイトの面 (ヘッド) のビット
let ::FDC_US_MT: u8 = 0x80;      // コマンドバイトのマルチトラック

// コマンドバイトに続くパラメータのバイト数 (px68k CMD_TABLE)。添字はコマンド番号。
fn cmd_prm_len(cmd: i32) -> i32 {
    let table: u8[32] = [
        0, 0, 8, 2, 1, 8, 8, 1, 0, 8, 1, 0, 8, 5, 0, 2,
        0, 8, 0, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 8, 0, 0,
    ];
    return table[cmd & 31];
}

// 結果相のバイト数 (px68k DAT_TABLE)。添字はコマンド番号。
fn cmd_rsp_len(cmd: i32) -> i32 {
    let table: u8[32] = [
        0, 0, 7, 0, 1, 7, 7, 0, 2, 7, 7, 0, 7, 7, 0, 0,
        0, 7, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 7, 0, 0,
    ];
    return table[cmd & 31];
}

// コマンドの進み具合。相ごとに要るデータだけを持つので、「パラメータ待ちなのに結果が残っている」
// のような組み合わせは表せない。
enum FdcPhase {
    Idle,                                // コマンド待ち
    Command { left: i32 },               // パラメータをあと left バイト受け取る
    Exec { len: i32, writing: bool },    // 実行相。data_buf の len バイトを受け渡す。writing なら CPU / DMA → FDC
    Result { left: i32 },                // 結果をあと left バイト読ませる
}

struct X68kFDC {
    cmd: i32 = 0,
    cyl: i32 = 0,
    drv: i32 = 0,
    ctrl: u8 = 0,
    phase: FdcPhase = FdcPhase.Idle,
    read_pos: i32 = 0,  // 読み出し位置。実行相では data_buf、結果相では rsp_buf の中
    write_pos: i32 = 0, // 書き込み位置。コマンド相では prm_buf、実行相では data_buf の中
    st0: u8 = 0,
    st1: u8 = 0,
    st2: u8 = 0,
    rsp_buf: u8[16] = [0; 16],
    prm_buf: u8[16] = [0; 16],
    data_buf: u8[8192] = [0; 8192],
    int_pending: bool = false,
    // X68030 だけ: ディスクがなくてもレディと答える (arcl は X68030 のリセットで立て、OPM の $1B の bit 6 で切り替える)
    force_ready: bool = false,
}
type ::X68kFDC = fdc::X68kFDC;

// 実行相で受け渡すバイト数。実行相でなければ 0。
fn ready(fdc: X68kFDC&) -> bool {
    return disk::fd_loaded(fdc.drv) || fdc.force_ready;
}

// レディと答えたがディスクがない: ID が見つからない (arcl の FDD_Seek の失敗と同じ)
fn no_data(fdc: X68kFDC&) {
    fdc.st0 |= FDC_ST0_AT;
    fdc.st1 |= FDC_ST1_ND;
}

fn exec_len(fdc: X68kFDC&) -> i32 {
    match fdc.phase {
        Exec e => e.len,
        _ => 0,
    }
}

// 実行相で、CPU / DMA からデータを受け取っているところか。
fn is_writing(fdc: X68kFDC&) -> bool {
    match fdc.phase {
        Exec e => e.writing,
        _ => false,
    }
}

// 実行が済んだあとの相。結果のあるコマンドは結果相、無ければコマンド待ち。
fn done_phase(fdc: X68kFDC&) -> FdcPhase {
    let n = cmd_rsp_len(fdc.cmd);
    return if n > 0 { FdcPhase.Result { left: n } } else { FdcPhase.Idle };
}

fn init(fdc: X68kFDC&) {
    fdc = X68kFDC {};
}

fn ephase_end(fdc: X68kFDC&) {
    // レスポンスバッファにステータスとヘッド位置をセット
    fdc.rsp_buf[0] = fdc.st0;
    fdc.rsp_buf[1] = fdc.st1;
    fdc.rsp_buf[2] = fdc.st2;
    // C, H, R, N
    fdc.rsp_buf[3] = fdc.cyl as u8;
    fdc.rsp_buf[4] = fdc.prm_buf[3]; // H
    fdc.rsp_buf[5] = fdc.prm_buf[4]; // R
    fdc.rsp_buf[6] = fdc.prm_buf[5]; // N

    fdc.phase = fdc.done_phase();
    fdc.read_pos = 0;
    fdc.int_pending = true;

    let found, idc, idh, idr, idn = disk::fd_current_id(fdc.drv);
    if found {
        fdc.rsp_buf[3] = idc;
        fdc.rsp_buf[4] = idh;
        fdc.rsp_buf[5] = idr;
        fdc.rsp_buf[6] = idn;
    }
}

fn exec_cmd(fdc: X68kFDC&) {
    let cmd = fdc.cmd;

    match cmd {
        FDC_SPECIFY => {
            // 何もしない
        },
        FDC_SENSE_DEVICE => {
            let us = (fdc.prm_buf[1] & 7);
            fdc.st0 = us;
            var st3: u8 = us;
            if fdc.cyl == 0 { st3 |= FDC_ST3_T0; }
            if fdc.ready() { st3 |= FDC_ST3_RY; }
            fdc.rsp_buf[0] = st3;
        },
        FDC_RECALIBRATE => {
            fdc.st0 = (fdc.prm_buf[1] & 7);
            fdc.cyl = 0;
            if !fdc.ready() {
                fdc.st0 |= FDC_ST0_AT | FDC_ST0_NR; // ディスクなし
            } else if fdc.drv >= 0 && fdc.drv < 2 {
                fdc.st0 |= FDC_ST0_SE; // ディスクとドライブあり
            } else {
                fdc.st0 |= FDC_ST0_AT | FDC_ST0_EC; // ドライブなし
            }
            fdc.int_pending = true;
        },
        FDC_SENSE_INT => {
            fdc.rsp_buf[0] = fdc.st0;
            fdc.rsp_buf[1] = fdc.cyl as u8;
            fdc.st0 = FDC_ST0_IC;
        },
        FDC_SEEK => {
            fdc.st0 = (fdc.prm_buf[1] & 7);
            if disk::fd_loaded(fdc.drv) {
                fdc.cyl = fdc.prm_buf[2];
                fdc.st0 |= FDC_ST0_SE;
            } else {
                fdc.st0 |= FDC_ST0_AT | FDC_ST0_NR;
            }
            fdc.int_pending = true;
        },
        FDC_READ_ID => {
            fdc.st0 = fdc.prm_buf[1] & 7;
            let hd = (fdc.prm_buf[1] >> 2) & 1;
            if disk::fd_loaded(fdc.drv) {
                fdc.rsp_buf[0] = fdc.st0;
                fdc.rsp_buf[1] = fdc.st1;
                fdc.rsp_buf[2] = fdc.st2;
                fdc.rsp_buf[3] = fdc.cyl as u8;
                fdc.rsp_buf[4] = hd;
                fdc.rsp_buf[5] = 1; // セクタ番号は 1 から
                fdc.rsp_buf[6] = 3; // 1024 バイト (2HD)
            } else {
                if fdc.force_ready { fdc.no_data(); } else { fdc.st0 |= FDC_ST0_AT | FDC_ST0_NR; }
                fdc.rsp_buf[0] = fdc.st0;
                fdc.rsp_buf[1] = fdc.st1;
                fdc.rsp_buf[2] = fdc.st2;
                fdc.rsp_buf[3] = 0;
                fdc.rsp_buf[4] = 0;
                fdc.rsp_buf[5] = 0;
                fdc.rsp_buf[6] = 0;
            }
            fdc.int_pending = true;
        },
        FDC_WRITE_DATA, FDC_WRITE_DELETED => {
            fdc.st0 = (fdc.prm_buf[1] & 7);
            if disk::fd_loaded(fdc.drv) {
                let hd = (fdc.prm_buf[1] >> 2) & 1;
                let trk = fdc.cyl * 2 + hd;
                let n: i32 = fdc.prm_buf[5];
                if !disk::fd_seek(fdc.drv, trk) {
                    fdc.st0 |= FDC_ST0_AT;
                    fdc.st1 |= FDC_ST1_ND;
                    fdc.ephase_end();
                } else {
                    let sec_size = if n > 0 { (128 << n) as i32 } else { 1024 };
                    fdc.phase = FdcPhase.Exec { len: sec_size, writing: true };
                    fdc.write_pos = 0;
                }
            } else {
                if fdc.force_ready { fdc.no_data(); } else { fdc.st0 |= FDC_ST0_AT | FDC_ST0_NR; }
                fdc.ephase_end();
            }
        },
        FDC_READ_DATA, FDC_READ_DELETED => {
            fdc.st0 = (fdc.prm_buf[1] & 7);
            if disk::fd_loaded(fdc.drv) {
                let hd = (fdc.prm_buf[1] >> 2) & 1;
                let trk = fdc.cyl * 2 + hd;
                let c: i32 = fdc.prm_buf[2];
                let h: i32 = fdc.prm_buf[3];
                let r: i32 = fdc.prm_buf[4];
                let n: i32 = fdc.prm_buf[5];

                let sec_size = if n > 0 { (128 << n) as i32 } else { 1024 };

                if disk::fd_read(fdc.drv, trk, c, h, r, n, fdc.data_buf[..]) {
                    fdc.phase = FdcPhase.Exec { len: sec_size, writing: false };
                    fdc.read_pos = 0;
                } else {
                    fdc.st0 |= FDC_ST0_AT;
                    fdc.st1 |= FDC_ST1_ND;
                    fdc.ephase_end();
                }
            } else {
                if fdc.force_ready { fdc.no_data(); } else { fdc.st0 |= FDC_ST0_AT | FDC_ST0_NR; }
                fdc.ephase_end();
            }
        },
        _ => {
            // 未サポートコマンド
            fdc.st0 |= FDC_ST0_IC;
        },
    }
}

// px68k FDC_NextTrack。セクタ途中では割り込まず、EOT（と MT の反対面）まで読み切ってから 1 回だけ終了する。
fn next_track(fdc: X68kFDC&) {
    let r = fdc.prm_buf[4];
    let eot = fdc.prm_buf[6];
    if r == eot {
        let us = fdc.prm_buf[1];
        let mt = (us & FDC_US_MT) != 0;
        let hd = (us & FDC_US_HD) != 0;
        let h = fdc.prm_buf[3];
        if mt && !hd && h == 0 {
            fdc.prm_buf[1] = us | FDC_US_HD;
            fdc.prm_buf[3] = 1;
            fdc.prm_buf[4] = 1;
        } else {
            fdc.ephase_end();
            return;
        }
    } else {
        fdc.prm_buf[4] = (r + 1);
    }
    fdc.exec_cmd();
}

// FDC レジスタ読み込み (0x00E94001 .. 0x00E94007)
fn read(fdc: X68kFDC&, reg: i32) -> u8 {
    if reg == 1 { // 0x00E94001: メインステータスレジスタ (MSR)
        // RQM は常に立てる (いつでも受け付ける)
        let to_cpu = FDC_MSR_RQM | FDC_MSR_DIO | FDC_MSR_CB;
        match fdc.phase {
            Idle => { return FDC_MSR_RQM; },
            Command c => { return FDC_MSR_RQM | FDC_MSR_CB; },
            Exec e => {
                // 結果のあるコマンドだけが実行相に入る。読み出し中は DIO も立つ。
                if cmd_rsp_len(fdc.cmd) == 0 { return FDC_MSR_RQM; }
                return if e.writing { FDC_MSR_RQM | FDC_MSR_CB } else { to_cpu };
            },
            Result r => {
                // SenseIntStatus の最後の 1 バイトでは DIO と CB を落とす (px68k)。
                if r.left == 1 && fdc.cmd == FDC_SENSE_INT { return FDC_MSR_RQM; }
                return to_cpu;
            },
        }
    } else if reg == 3 { // 0x00E94003: データレジスタ (FIFO)
        match fdc.phase {
            Exec e => {
                let ret = fdc.data_buf[fdc.read_pos];
                fdc.read_pos++;
                if fdc.read_pos >= e.len {
                    fdc.read_pos = 0;
                    fdc.next_track();
                }
                return ret;
            },
            Result r => {
                let ret = fdc.rsp_buf[fdc.read_pos];
                fdc.read_pos++;
                fdc.phase = if r.left > 1 { FdcPhase.Result { left: r.left - 1 } } else { FdcPhase.Idle };
                return ret;
            },
            Idle => { return 0; },
            Command c => { return 0; },
        }
    } else if reg == 5 { // 0x00E94005: コントロール / ステータス
        var ret: u8 = 0;
        if (fdc.ctrl & 1) != 0 && disk::fd_loaded(0) {
            ret |= 0x80; // ドライブ 0 がレディ
        }
        if (fdc.ctrl & 2) != 0 && disk::fd_loaded(1) {
            ret |= 0x80; // ドライブ 1 がレディ
        }
        return ret;
    }
    return 0;
}

// デバッガ用。データレジスタの次のバイトを、読み位置を進めずに返す。
fn peek(fdc: X68kFDC&, reg: i32) -> u8 {
    if reg != 3 { return fdc.read(reg); }
    match fdc.phase {
        Exec e => fdc.data_buf[fdc.read_pos],
        Result r => fdc.rsp_buf[fdc.read_pos],
        Idle => 0,
        Command c => 0,
    }
}

// data_buf に 1 セクタ分そろったら書き込む。last は DMAC の転送カウンタが尽きたとき (TC)。
// TC なら EOT を待たずに結果相へ進む。CPU が 1 バイトずつ書く経路は last = false。
fn write_buffer(fdc: X68kFDC&, last: bool) {
    if fdc.cmd == FDC_WRITE_DATA || fdc.cmd == FDC_WRITE_DELETED {
        let hd = (fdc.prm_buf[1] >> 2) & 1;
        let trk = fdc.cyl * 2 + hd;
        let c: i32 = fdc.prm_buf[2];
        let h: i32 = fdc.prm_buf[3];
        let r: i32 = fdc.prm_buf[4];
        let n: i32 = fdc.prm_buf[5];
        if !disk::fd_write(fdc.drv, trk, c, h, r, n, fdc.data_buf[..]) {
            fdc.st0 |= FDC_ST0_AT;
            fdc.st1 |= FDC_ST1_ND;
            fdc.ephase_end();
        } else if last {
            fdc.ephase_end();
        } else {
            fdc.next_track();
        }
    } else {
        fdc.ephase_end();
    }
}

// FDC レジスタ書き込み (0x00E94001 .. 0x00E94007)
// パラメータがそろったコマンドを実行する。実行相に入らなければ、結果相かコマンド待ちになる。
fn run_command(fdc: X68kFDC&) {
    fdc.write_pos = 0;
    fdc.st1 = 0;
    fdc.st2 = 0;
    fdc.phase = fdc.done_phase();
    fdc.exec_cmd();
}

fn write(fdc: X68kFDC&, reg: i32, val: u8) {
    if reg == 3 { // 0x00E94003: データレジスタ (FIFO)
        match fdc.phase {
            Exec e => {
                fdc.data_buf[fdc.write_pos] = val;
                fdc.write_pos++;
                if fdc.write_pos >= e.len {
                    fdc.write_buffer(false);
                    fdc.write_pos = 0;
                }
            },
            Command c => {
                fdc.prm_buf[fdc.write_pos] = val;
                fdc.write_pos++;
                if c.left > 1 {
                    fdc.phase = FdcPhase.Command { left: c.left - 1 };
                } else {
                    fdc.run_command();
                }
            },
            // コマンド待ち。結果を読み残していても、次のコマンドを受け付ける。
            Idle, Result => {
                fdc.cmd = (val & 0x1F);
                fdc.read_pos = 0;
                fdc.prm_buf[0] = val;
                fdc.write_pos = 1;
                let n = cmd_prm_len(fdc.cmd);
                if n > 0 {
                    fdc.phase = FdcPhase.Command { left: n };
                } else {
                    fdc.run_command();
                }
            },
        }
    } else if reg == 5 { // 0x00E94005: コントロール
        fdc.ctrl = val;
    } else if reg == 7 { // 0x00E94007: ドライブの選択
        if (val & 0x80) != 0 {
            fdc.drv = (val & 3);
        } else {
            fdc.drv = -1;
        }
    }
}
