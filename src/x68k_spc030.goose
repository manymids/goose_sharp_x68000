// X68030 の内蔵 SCSI: MB89352 (SPC、$E96020-$E9603F の奇数番地) と、HDD イメージを SCSI ID 0 の
// ハードディスクとして見せる相手 (ターゲット)。
//
// arcl_windows_x68k の x68k/spc030.c を Goose で書き直したもの。レジスタと割り込みの意味は MAME の
// mb87030.cpp に沿い、ターゲットは即座に応えるので、REQ / ACK のやりとりはレジスタを読み書きした
// その場で終わる。割り込みはレベル 1 でベクタは $6C 固定 (IOC の SASI の割り込みとは別)。
//
// arcl はディスクのファイルを読み書きし、転送のたびにバッファを確保する。ここでは HDD イメージ
// (x68k_disk、メモリの上) から 1 バイトずつ渡し、書き込みは 512 バイトそろうたびにイメージへ書く。
// 確保がないので、arcl の「メモリが足りない」場合の応答 (CHECK CONDITION) は起きない。
//
// 元の mb87030.cpp (MAME): Copyright Sven Schnelle。BSD-3-Clause。条件の本文は COPYING.mame にある。

import .x68k_disk;
namespace spc;

let SECTOR = 512;
let MAX_XFER: u32 = 0x1000000; // 1 つのコマンドで転送する上限 (16 MB)

// レジスタの番号 (base からの番地 / 2)
let REG_BDID = 0;
let REG_SCTL = 1;
let REG_SCMD = 2;
let REG_INTS = 4;
let REG_PSNS = 5; // 書くと SDGC
let REG_SSTS = 6;
let REG_SERR = 7;
let REG_PCTL = 8;
let REG_MBC = 9;
let REG_DREG = 10;
let REG_TEMP = 11;
let REG_TCH = 12;
let REG_TCM = 13;
let REG_TCL = 14;

let SCTL_INT_ENABLE: u8 = 0x01;
let SCTL_RESET_AND_DISABLE: u8 = 0x80;

let SCMD_TERM_MODE: u8 = 0x01;
let SCMD_PRG_XFER: u8 = 0x04;
let SCMD_RST_OUT: u8 = 0x10;

let INTS_SPC_TIMEOUT: u8 = 0x04;
let INTS_SERVICE_REQUIRED: u8 = 0x08;
let INTS_COMMAND_COMPLETE: u8 = 0x10;
let INTS_DISCONNECTED: u8 = 0x20;

let PSNS_BSY: u8 = 0x08;
let PSNS_ACK: u8 = 0x40;
let PSNS_REQ: u8 = 0x80;

let SSTS_DREQ_EMPTY: u8 = 0x01;
let SSTS_DREQ_FULL: u8 = 0x02;
let SSTS_TC_ZERO: u8 = 0x04;
let SSTS_XFER_IN_PROGRESS: u8 = 0x10;
let SSTS_SPC_BUSY: u8 = 0x20;
let SSTS_INIT_CONNECTED: u8 = 0x80;

let SERR_XFER_OUT: u8 = 0x20;
let SDGC_XFER_ENABLE: u8 = 0x20;
let PCTL_PHASE_MASK: u8 = 0x07;
let PCTL_BUS_FREE_IE: u8 = 0x80;

// SCSI バスの相 (MSG / CD / IO のビット)
let PHASE_DATA_OUT: u8 = 0;
let PHASE_DATA_IN: u8 = 1;
let PHASE_COMMAND: u8 = 2;
let PHASE_STATUS: u8 = 3;
let PHASE_MSG_OUT: u8 = 6;
let PHASE_MSG_IN: u8 = 7;

// データ相で渡すものの出どころ
enum Data { Small, DiskRead, DiskWrite, Discard }

struct Spc030 {
    // ターゲット (SCSI ID 0 のハードディスク)
    connected: bool = false,
    id: i32 = 0,
    phase: u8 = 0,
    req: bool = false,
    disc_after_ack: bool = false,
    cdb: u8[16] = [0; 16],
    cdb_len: i32 = 0,
    cdb_pos: i32 = 0,
    data: Data = Data.Small,
    small: u8[64] = [0; 64],     // INQUIRY、REQUEST SENSE、MODE SENSE、READ CAPACITY の応答
    buf_len: u32 = 0,
    buf_pos: u32 = 0,
    lba: u32 = 0,                // DiskRead / DiskWrite の始まり
    sect: u8[512] = [0; 512],    // DiskWrite でたまっている 1 セクタ
    write_failed: bool = false,
    status: u8 = 0,
    message: u8 = 0,
    sense: u8[18] = [0; 18],
    // SPC (イニシエータ)
    bdid: u8 = 7,
    sctl: u8 = 0,
    scmd: u8 = 0,
    ints: u8 = 0,
    sdgc: u8 = 0,
    serr: u8 = 0,
    pctl: u8 = 0,
    dreg: u8 = 0,
    temp: u8 = 0,
    tc: u32 = 0,
    xfer_active: bool = false,
    xfer_dma: bool = false,
    ack: bool = false,
    sel_failed: bool = false,    // 選択が時間切れ。CPU が TIMEOUT を消すまでバスにつながったまま
    irq_line: bool = false,
    irq_pending: bool = false,   // 割り込みの線が上がった (CPU が受け付けると落とす)
}
type ::Spc030 = spc::Spc030;

let ::SPC_IRQ_LEVEL = 1;
let ::SPC_IRQ_VECTOR = 0x6C;

fn reset(s: Spc030&) {
    s = Spc030 {};
}

// ---- ディスク ----

fn hd_present(id: i32) -> bool {
    return id == 0 && disk::hdd_bytes() > 0;
}

fn hd_blocks(id: i32) -> u32 {
    if !hd_present(id) { return 0; }
    return (disk::hdd_bytes() / SECTOR) as! u32;
}

// ---- ターゲット ----

fn set_sense(s: Spc030&, key: u8, asc: u8) {
    s.sense = [0; 18];
    s.sense[0] = 0x70; // 現在のエラー、固定形式
    s.sense[2] = key;
    s.sense[7] = 10;
    s.sense[12] = asc;
}

fn check_condition(s: Spc030&, key: u8, asc: u8) {
    s.status = 0x02;
    set_sense(s, key, asc);
}

fn enter_status(s: Spc030&) {
    s.phase = PHASE_STATUS;
    s.temp = s.status;
    s.req = true;
}

fn enter_data(s: Spc030&, phase: u8, kind: Data, len: u32) {
    s.data = kind;
    s.buf_len = len;
    s.buf_pos = 0;
    s.phase = phase;
    s.req = true;
}

fn rw_lba(cdb: u8[16]&) -> u32, u32, bool {
    if cdb[0] == 0x08 || cdb[0] == 0x0A {
        let lba = (((cdb[1] as u32) & 0x1F) << 16) | ((cdb[2] as u32) << 8) | cdb[3];
        let blocks: u32 = if cdb[4] != 0 { cdb[4] } else { 256 };
        return lba, blocks, true;
    }
    let lba = ((cdb[2] as u32) << 24) | ((cdb[3] as u32) << 16) | ((cdb[4] as u32) << 8) | cdb[5];
    let blocks = ((cdb[7] as u32) << 8) | cdb[8];
    return lba, blocks, blocks != 0;
}

fn exec_cmd(s: Spc030&) {
    let op = s.cdb[0];
    let lun = (s.cdb[1] >> 5) & 7;
    s.status = 0;
    s.message = 0;
    s.write_failed = false;
    if lun != 0 && op != 0x12 && op != 0x03 {
        check_condition(s, 0x05, 0x25); // LUN がない
        enter_status(s);
        return;
    }
    match op {
        0x00, 0x01, 0x0B, 0x1B, 0x1E, 0x2F, 0x35 => { enter_status(s); }, // 何もしないコマンド
        0x03 => {
            // REQUEST SENSE
            var n: u32 = s.cdb[4];
            if n == 0 { n = 4; }
            if n > 18 { n = 18; }
            for i in 18 { s.small[i] = s.sense[i]; }
            s.sense = [0; 18];
            enter_data(s, PHASE_DATA_IN, Data.Small, n);
        },
        0x04 => {
            // FORMAT UNIT: パラメータの並びがあれば受け取って捨てる
            let bytes = ((s.cdb[3] as u32) << 8) | s.cdb[4];
            if (s.cdb[1] & 0x10) != 0 && bytes != 0 { enter_data(s, PHASE_DATA_OUT, Data.Discard, bytes); }
            else { enter_status(s); }
        },
        0x08, 0x28 => {
            // READ(6) / READ(10)。イメージの外は 0 を読む (arcl と同じ)。
            let lba, blocks, any = rw_lba(s.cdb);
            if !any { enter_status(s); return; }
            let bytes = blocks * SECTOR;
            if bytes > MAX_XFER { check_condition(s, 0x05, 0x24); enter_status(s); return; }
            s.lba = lba;
            enter_data(s, PHASE_DATA_IN, Data.DiskRead, bytes);
        },
        0x0A, 0x2A => {
            // WRITE(6) / WRITE(10)
            let lba, blocks, any = rw_lba(s.cdb);
            if !any { enter_status(s); return; }
            let bytes = blocks * SECTOR;
            if bytes > MAX_XFER { check_condition(s, 0x05, 0x24); enter_status(s); return; }
            s.lba = lba;
            enter_data(s, PHASE_DATA_OUT, Data.DiskWrite, bytes);
        },
        0x12 => {
            // INQUIRY
            var n: u32 = s.cdb[4];
            if n == 0 { n = 36; }
            if n > 56 { n = 56; }
            s.small = [0; 64];
            s.small[0] = if lun == 0 { 0x00 } else { 0x7F }; // ダイレクトアクセス
            s.small[2] = 0x01;
            s.small[3] = 0x01;
            s.small[4] = 51;
            for i in 28 { s.small[8 + i] = 0x20; }
            let vendor = "PX68K";
            let product = "SCSI HD IMAGE";
            let rev = "1.0";
            for i in vendor.len { s.small[8 + i] = vendor[i]; }
            for i in product.len { s.small[16 + i] = product[i]; }
            for i in rev.len { s.small[32 + i] = rev[i]; }
            enter_data(s, PHASE_DATA_IN, Data.Small, n);
        },
        0x15 => {
            // MODE SELECT(6): パラメータの並びを受け取って捨てる
            let bytes: u32 = s.cdb[4];
            if bytes != 0 { enter_data(s, PHASE_DATA_OUT, Data.Discard, bytes); } else { enter_status(s); }
        },
        0x1A => {
            // MODE SENSE(6)
            var n: u32 = s.cdb[4];
            let total = hd_blocks(s.id);
            s.small = [0; 64];
            var pos: u32 = 4;
            if (s.cdb[1] & 0x08) == 0 {
                s.small[3] = 8;
                for b in [0 as u8, (total >> 16) as! u8, (total >> 8) as! u8, total as! u8, 0, 0, 2, 0] {
                    s.small[pos] = b;
                    pos += 1;
                }
            }
            s.small[0] = (pos - 1) as! u8;
            if n == 0 { n = 4; }
            if n > pos { n = pos; }
            enter_data(s, PHASE_DATA_IN, Data.Small, n);
        },
        0x25 => {
            // READ CAPACITY
            let total = hd_blocks(s.id);
            let last = if total != 0 { total - 1 } else { 0 };
            s.small[0] = (last >> 24) as! u8;
            s.small[1] = (last >> 16) as! u8;
            s.small[2] = (last >> 8) as! u8;
            s.small[3] = last as! u8;
            s.small[4] = 0;
            s.small[5] = 0;
            s.small[6] = 2; // 512 バイト
            s.small[7] = 0;
            enter_data(s, PHASE_DATA_IN, Data.Small, 8);
        },
        _ => {
            check_condition(s, 0x05, 0x20); // コマンドが不正
            enter_status(s);
        },
    }
}

// DiskWrite: 1 セクタぶんたまったらイメージへ書く。
fn flush_sector(s: Spc030&) {
    let sector = s.lba + (s.buf_pos - 1) / SECTOR;
    let at = (sector as i64) * SECTOR;
    if !disk::hdd_write_at(at, s.sect[..]) { s.write_failed = true; }
}

fn finish_data_out(s: Spc030&) {
    if s.data == Data.DiskWrite && s.write_failed { check_condition(s, 0x03, 0x0C); }
    enter_status(s);
}

// イニシエータからの 1 バイト (OUT の相)。ターゲットが受け取れなければ false。
fn target_put_byte(s: Spc030&, data: u8) -> bool {
    if !s.connected || !s.req { return false; }
    match s.phase {
        PHASE_COMMAND => {
            if s.cdb_pos < 16 { s.cdb[s.cdb_pos] = data; s.cdb_pos += 1; }
            if s.cdb_pos == 1 {
                let lens: i32[8] = [6, 10, 10, 6, 16, 12, 6, 6];
                s.cdb_len = lens[(s.cdb[0] >> 5) & 7];
            }
            if s.cdb_pos >= s.cdb_len { exec_cmd(s); }
            return true;
        },
        PHASE_DATA_OUT => {
            if s.buf_pos < s.buf_len {
                if s.data == Data.DiskWrite {
                    s.sect[(s.buf_pos % SECTOR) as i64] = data;
                    s.buf_pos += 1;
                    if (s.buf_pos % SECTOR) == 0 { flush_sector(s); }
                } else {
                    s.buf_pos += 1;
                }
            }
            if s.buf_pos >= s.buf_len { finish_data_out(s); }
            return true;
        },
        PHASE_MSG_OUT => {
            // IDENTIFY など: 受け取ってコマンドの相へ
            s.phase = PHASE_COMMAND;
            s.cdb_pos = 0;
            s.cdb_len = 0;
            return true;
        },
        _ => { return false; },
    }
}

fn data_in_byte(s: Spc030&, pos: u32) -> u8 {
    if s.data == Data.DiskRead { return disk::hdd_byte((s.lba as i64) * SECTOR + pos); }
    return s.small[(pos & 63) as i64];
}

// ターゲットからの 1 バイト (IN の相)。渡せるものがなければ false。
fn target_get_byte(s: Spc030&) -> u8, bool {
    if !s.connected || !s.req { return 0, false; }
    match s.phase {
        PHASE_DATA_IN => {
            if s.buf_pos >= s.buf_len { return 0, false; }
            let b = data_in_byte(s, s.buf_pos);
            s.buf_pos += 1;
            if s.buf_pos >= s.buf_len { enter_status(s); }
            return b, true;
        },
        PHASE_STATUS => {
            s.phase = PHASE_MSG_IN;
            s.temp = s.message;
            s.req = true;
            return s.status, true;
        },
        PHASE_MSG_IN => {
            // メッセージが受け取られたらバスを放す
            s.disc_after_ack = true;
            s.req = false;
            return s.message, true;
        },
        _ => { return 0, false; },
    }
}

fn phase_is_in(phase: u8) -> bool { return (phase & 1) != 0; }

// ---- SPC ----

fn update_irq(s: Spc030&) {
    let line = (s.sctl & SCTL_INT_ENABLE) != 0 && (s.ints != 0 || (s.serr & SERR_XFER_OUT) != 0);
    if line && !s.irq_line { s.irq_pending = true; }
    s.irq_line = line;
}

fn bus_free(s: Spc030&) {
    s.connected = false;
    s.req = false;
    s.disc_after_ack = false;
    s.ack = false;
    s.xfer_active = false;
    s.sel_failed = false;
}

// MAME は INTS に代入するが、arcl と同じく足し合わせる (同じ一歩で出た Command Complete を消さない)。
fn disconnect(s: Spc030&) {
    bus_free(s);
    s.ints |= INTS_DISCONNECTED;
    update_irq(s);
}

fn command_complete(s: Spc030&) {
    s.ints |= INTS_COMMAND_COMPLETE;
    s.xfer_active = false;
    update_irq(s);
}

fn service_required(s: Spc030&) {
    s.ints |= INTS_SERVICE_REQUIRED;
    s.xfer_active = false;
    update_irq(s);
}

// 今の相ですぐ渡せるバイト数。
fn target_avail(s: Spc030&) -> u32 {
    if !s.connected || !s.req { return 0; }
    if s.phase == PHASE_DATA_IN { return s.buf_len - s.buf_pos; }
    if s.phase == PHASE_STATUS || s.phase == PHASE_MSG_IN { return 1; }
    return 0;
}

// 最後の MSG IN のやりとりが終わったらバスを放す。
fn ack_released(s: Spc030&) {
    if !s.disc_after_ack { return; }
    let ie = (s.pctl & PCTL_BUS_FREE_IE) != 0;
    bus_free(s);
    if ie { disconnect(s); } else { update_irq(s); }
}

// Transfer の間に DREG を 1 バイト通した。TC が 0 なら Command Complete、相が PCTL と違えば
// Service Required (MAME と同じ)。
fn xfer_byte_done(s: Spc030&) {
    if s.tc != 0 { s.tc -= 1; }
    if s.tc == 0 {
        command_complete(s);
        ack_released(s);
        return;
    }
    if s.connected && (!s.req || s.phase != (s.pctl & PCTL_PHASE_MASK)) { service_required(s); }
}

fn start_transfer(s: Spc030&) {
    if !s.connected { return; }
    s.xfer_dma = (s.scmd & SCMD_PRG_XFER) == 0;
    s.xfer_active = true;
    if !s.req || s.phase != (s.pctl & PCTL_PHASE_MASK) {
        service_required(s);
        return;
    }
    if s.tc == 0 && (s.scmd & SCMD_TERM_MODE) == 0 { command_complete(s); }
}

// いない相手の選択: TC を 0 にして TIMEOUT を立て、CPU が TIMEOUT を消すまでつながったまま
// (内蔵 SCSI の ROM は SSTS の bit 7 を待ってから INTS を見る)。
fn select_timeout(s: Spc030&) {
    s.tc = 0;
    s.sel_failed = true;
    s.ints |= INTS_SPC_TIMEOUT;
    update_irq(s);
}

fn select(s: Spc030&) {
    let sel = s.temp & ~((1 as u8) << (s.bdid & 7));
    s.sel_failed = false;
    if sel == 0 { select_timeout(s); return; }
    var id: i32 = 0;
    while id < 8 && ((sel >> (id as u8)) & 1) == 0 { id += 1; }
    if id >= 8 || !hd_present(id) { select_timeout(s); return; }
    s.cdb = [0; 16];
    s.connected = true;
    s.id = id;
    s.cdb_pos = 0;
    s.cdb_len = 0;
    s.buf_len = 0;
    s.buf_pos = 0;
    s.disc_after_ack = false;
    s.phase = PHASE_COMMAND;
    s.req = true;
    command_complete(s);
}

// DMAC の ch1 が 1 バイト運べるか。
fn dma_ready(s: Spc030&) -> bool {
    if !s.xfer_active || !s.xfer_dma || s.tc == 0 { return false; }
    if phase_is_in(s.pctl & PCTL_PHASE_MASK) { return target_avail(s) > 0; }
    return s.connected && s.req;
}

fn read_psns(s: Spc030&) -> u8 {
    var v: u8 = 0;
    if s.connected {
        v |= PSNS_BSY | (s.phase & 7);
        if s.req && !s.ack { v |= PSNS_REQ; }
    }
    if s.ack { v |= PSNS_ACK; }
    return v;
}

fn read_ssts(s: Spc030&) -> u8 {
    var v: u8 = 0;
    if s.connected || s.sel_failed { v |= SSTS_INIT_CONNECTED; }
    if s.xfer_active { v |= SSTS_XFER_IN_PROGRESS | SSTS_SPC_BUSY; }
    if s.tc == 0 { v |= SSTS_TC_ZERO; }
    // DREG の FIFO (8 段) はターゲットがすぐ満たすものとする
    if s.xfer_active && phase_is_in(s.pctl & PCTL_PHASE_MASK) {
        let avail = target_avail(s);
        if avail == 0 { v |= SSTS_DREQ_EMPTY; } else if avail >= 8 { v |= SSTS_DREQ_FULL; }
    } else {
        v |= SSTS_DREQ_EMPTY;
    }
    return v;
}

// SERR の XFER_OUT: SDGC の bit 5 で割り込みを使うプログラム転送。
fn update_serr_xfer(s: Spc030&) {
    let ready = s.xfer_active && !s.xfer_dma && (s.sdgc & SDGC_XFER_ENABLE) != 0 && s.tc != 0
        && s.connected && s.req && s.phase == (s.pctl & PCTL_PHASE_MASK);
    if ready { s.serr |= SERR_XFER_OUT; } else { s.serr &= ~SERR_XFER_OUT; }
    update_irq(s);
}

fn reg_of(adr: u32) -> i32 {
    return (((adr - 0xE96020) >> 1) & 15) as! i32;
}

// $E96020-$E9603F の読み出し。レジスタは奇数番地だけ。
fn read(s: Spc030&, adr: u32) -> u8 {
    if (adr & 1) == 0 { return 0; }
    match reg_of(adr) {
        REG_BDID => { return (1 as u8) << (s.bdid & 7); },
        REG_SCTL => { return s.sctl; },
        REG_SCMD => { return s.scmd; },
        REG_INTS => { return s.ints; },
        REG_PSNS => { return read_psns(s); },
        REG_SSTS => { return read_ssts(s); },
        REG_SERR => { return s.serr; },
        REG_PCTL => { return s.pctl; },
        REG_DREG => {
            if s.xfer_active && s.tc != 0 && phase_is_in(s.pctl & PCTL_PHASE_MASK) {
                let b, ok = target_get_byte(s);
                if ok {
                    s.dreg = b;
                    xfer_byte_done(s);
                }
                update_serr_xfer(s);
            }
            return s.dreg;
        },
        REG_TEMP => { return s.temp; },
        REG_TCH => { return (s.tc >> 16) as! u8; },
        REG_TCM => { return (s.tc >> 8) as! u8; },
        REG_TCL => { return s.tc as! u8; },
        _ => { return 0; },
    }
}

// デバッガ用: DREG は状態を進めずに最後の値を返す。
fn peek(s: Spc030&, adr: u32) -> u8 {
    if (adr & 1) == 0 { return 0; }
    if reg_of(adr) == REG_DREG { return s.dreg; }
    return read(s, adr);
}

fn write(s: Spc030&, adr: u32, data: u8) {
    if (adr & 1) == 0 { return; }
    match reg_of(adr) {
        REG_BDID => { s.bdid = data & 7; },
        REG_SCTL => {
            if (data & SCTL_RESET_AND_DISABLE) != 0 {
                // 機器のリセット: レジスタもターゲットも初めに戻す (SCTL は書いた値)
                let pending = s.irq_pending;
                s = Spc030 { sctl: data, irq_pending: pending, .. };
            } else {
                s.sctl = data;
            }
            update_irq(s);
        },
        REG_SCMD => {
            s.scmd = data;
            if (data & SCMD_RST_OUT) != 0 {
                // SCSI バスのリセット: つながりを切り、レジスタは残す
                bus_free(s);
                update_irq(s);
                return;
            }
            match data & 0xE0 {
                0x00 => { bus_free(s); update_irq(s); },    // Bus Release
                0x20 => { select(s); },                     // Select
                0x80 => { start_transfer(s); update_serr_xfer(s); }, // Transfer
                0xC0 => {                                   // Reset ACK/REQ
                    if s.ack {
                        s.ack = false;
                        ack_released(s);
                    }
                },
                0xE0 => {                                   // Set ACK/REQ
                    if s.connected && !s.ack {
                        s.ack = true;
                        if phase_is_in(s.phase) {
                            let old = s.phase;
                            let b, ok = target_get_byte(s);
                            if ok && s.phase == old { s.temp = b; }
                        } else {
                            target_put_byte(s, s.temp);
                        }
                    }
                },
                _ => {}, // Reset ATN / Set ATN / Transfer Pause: 内蔵の相手には要らない
            }
        },
        REG_INTS => {
            // TIMEOUT を消すと、選択の途中なら TC が 0 で終わり、0 でなければ選択をやり直す (MAME と同じ)
            if (data & INTS_SPC_TIMEOUT) != 0 && s.sel_failed {
                s.ints &= ~data;
                if s.tc == 0 { s.sel_failed = false; } else { select(s); }
                update_irq(s);
                return;
            }
            s.ints &= ~data;
            update_irq(s);
        },
        REG_PSNS => { s.sdgc = data; update_serr_xfer(s); }, // SDGC
        REG_PCTL => {
            s.pctl = data;
            // バスが空いているときに Bus Free の割り込みを許すと、すぐに起きる
            if (data & PCTL_BUS_FREE_IE) != 0 && !s.connected { disconnect(s); }
            update_serr_xfer(s);
        },
        REG_DREG => {
            if s.xfer_active && s.tc != 0 && !phase_is_in(s.pctl & PCTL_PHASE_MASK) {
                if target_put_byte(s, data) { xfer_byte_done(s); }
                update_serr_xfer(s);
            }
            s.dreg = data;
        },
        REG_TEMP => { s.temp = data; },
        REG_TCH => { s.tc = (s.tc & 0x00FFFF) | ((data as u32) << 16); },
        REG_TCM => { s.tc = (s.tc & 0xFF00FF) | ((data as u32) << 8); },
        REG_TCL => { s.tc = (s.tc & 0xFFFF00) | data; },
        _ => {},
    }
}
