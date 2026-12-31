// NEC uPD72065 Floppy Disk Controller (FDC) for X68000.
//
// Goose implementation rewritten from the NEC uPD72065 datasheet
// and X68000 hardware specifications (GPL-2.0-or-later).

import .x68k_disk;

namespace fdc;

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

let ::FDC_ST0_IC: u8 = 0x80;
let ::FDC_ST0_AT: u8 = 0x40;
let ::FDC_ST0_SE: u8 = 0x20;
let ::FDC_ST0_EC: u8 = 0x10;
let ::FDC_ST0_NR: u8 = 0x08;
let ::FDC_ST1_ND: u8 = 0x04;
let ::FDC_ST3_T0: u8 = 0x10;
let ::FDC_ST3_RY: u8 = 0x20;
let ::FDC_MSR_RQM: u8 = 0x80;
let ::FDC_MSR_DIO: u8 = 0x40;
let ::FDC_MSR_CB: u8 = 0x10;
let ::FDC_US_HD: u8 = 0x04;
let ::FDC_US_MT: u8 = 0x80;

fn cmd_prm_len(cmd: i32) -> i32 {
    let c = cmd & 0x1F;
    if c == FDC_READ_DATA || c == FDC_READ_DELETED || c == FDC_WRITE_DATA || c == FDC_WRITE_DELETED || c == FDC_READ_DIAGNOSTIC || c == FDC_SCAN_EQUAL || c == FDC_SCAN_LOW_OR_EQUAL || c == FDC_SCAN_HIGH_OR_EQUAL {
        return 8;
    }
    if c == FDC_WRITE_ID { return 5; }
    if c == FDC_SPECIFY || c == FDC_SEEK { return 2; }
    if c == FDC_SENSE_DEVICE || c == FDC_RECALIBRATE || c == FDC_READ_ID { return 1; }
    return 0;
}

fn cmd_rsp_len(cmd: i32) -> i32 {
    let c = cmd & 0x1F;
    if c == FDC_READ_DATA || c == FDC_READ_DELETED || c == FDC_WRITE_DATA || c == FDC_WRITE_DELETED || c == FDC_READ_DIAGNOSTIC || c == FDC_READ_ID || c == FDC_WRITE_ID || c == FDC_SCAN_EQUAL || c == FDC_SCAN_LOW_OR_EQUAL || c == FDC_SCAN_HIGH_OR_EQUAL {
        return 7;
    }
    if c == FDC_SENSE_INT { return 2; }
    if c == FDC_SENSE_DEVICE { return 1; }
    return 0;
}

enum FdcPhase {
    Idle,
    Command { left: i32 },
    Exec { len: i32, writing: bool },
    Result { left: i32 },
}

struct X68kFDC {
    phase: FdcPhase = FdcPhase.Idle,
    cmd: u8 = 0,
    prm: u8[10] = [0; 10],
    prm_pos: i32 = 0,
    rsp: u8[10] = [0; 10],
    rsp_pos: i32 = 0,
    rsp_len: i32 = 0,
    cyl: u8[4] = [0; 4],
    st0: u8 = 0,
    st1: u8 = 0,
    st2: u8 = 0,
    cur_c: u8 = 0,
    cur_h: u8 = 0,
    cur_r: u8 = 1,
    cur_n: u8 = 3,
    eot: u8 = 8,
    drive: i32 = 0,
    ctrl: u8 = 0,
    drv: i32 = 0,
    head: i32 = 0,
    int_pending: bool = false,
    force_ready: bool = false,
    data_buf: u8[16384] = [0; 16384],
    data_pos: i32 = 0,
}

type ::X68kFDC = fdc::X68kFDC;

fn init(fdc: X68kFDC&) {
    fdc = X68kFDC {};
}

fn ready(fdc: X68kFDC&) -> bool {
    return fdc.force_ready || disk::fd_loaded(fdc.drv);
}

fn exec_len(fdc: X68kFDC&) -> i32 {
    match fdc.phase {
        Exec e => { return e.len; },
        _ => { return 0; },
    }
}

fn is_writing(fdc: X68kFDC&) -> bool {
    match fdc.phase {
        Exec e => { return e.writing; },
        _ => { return false; },
    }
}

fn sector_bytes(n: u8) -> i32 {
    let shift = if n > 6 { 6 } else { n };
    return 128 << (shift as i32);
}

fn fill_result7(fdc: X68kFDC&) {
    fdc.rsp[0] = fdc.st0;
    fdc.rsp[1] = fdc.st1;
    fdc.rsp[2] = fdc.st2;
    fdc.rsp[3] = fdc.cur_c;
    fdc.rsp[4] = fdc.cur_h;
    fdc.rsp[5] = fdc.cur_r;
    fdc.rsp[6] = fdc.cur_n;
    // Result-phase commands report ST0 in rsp[0]; Sense Interrupt Status must
    // return Invalid Command (0x80) unless a Seek/Recalibrate interrupt occurred.
    fdc.st0 = FDC_ST0_IC;
    fdc.rsp_pos = 0;
    fdc.rsp_len = 7;
    fdc.phase = FdcPhase.Result { left: 7 };
    fdc.int_pending = true;
}

fn ephase_end(fdc: X68kFDC&) {
    if disk::fd_loaded(fdc.drv) {
        let ok, ic, ih, ir, in_ = disk::fd_current_id(fdc.drv);
        if ok {
            fdc.cur_c = ic;
            fdc.cur_h = ih;
            fdc.cur_r = ir;
            fdc.cur_n = in_;
        }
    }
    fill_result7(fdc);
}

fn next_track(fdc: X68kFDC&) {
    let mt = (fdc.cmd & FDC_US_MT) != 0;
    var done = false;
    if fdc.cur_r < fdc.eot {
        fdc.cur_r = (fdc.cur_r + 1) as! u8;
    } else if mt && fdc.cur_h == 0 {
        fdc.cur_h = 1;
        fdc.head = 1;
        fdc.cur_r = 1;
    } else {
        fdc.cur_c = (fdc.cur_c + 1) as! u8;
        if mt { fdc.cur_h = 0; fdc.head = 0; }
        fdc.cur_r = 1;
        done = true;
    }
    let drv = fdc.drv;
    let us = (fdc.drive & 3) as! u8 | ((fdc.head as! u8) << 2);
    if done {
        fdc.st0 = us;
        fdc.st1 = 0;
        fdc.st2 = 0;
        ephase_end(fdc);
        return;
    }
    if drv < 0 || drv >= 2 {
        fdc.st0 = FDC_ST0_AT | FDC_ST0_NR | us;
        fdc.st1 = 0;
        fdc.st2 = 0;
        fill_result7(fdc);
        return;
    }
    let trk = (fdc.cyl[drv] as i32) * 2 + fdc.head;
    let bytes = sector_bytes(fdc.cur_n);
    let c = fdc.cmd & 0x1F;
    if c == FDC_READ_DATA || c == FDC_READ_DELETED || c == FDC_READ_DIAGNOSTIC {
        if disk::fd_read(drv, trk, fdc.cur_c as i32, fdc.cur_h as i32, fdc.cur_r as i32, fdc.cur_n as i32, fdc.data_buf[..bytes]) {
            fdc.data_pos = 0;
            fdc.phase = FdcPhase.Exec { len: bytes, writing: false };
            return;
        }
    } else if c == FDC_WRITE_DATA || c == FDC_WRITE_DELETED {
        fdc.data_pos = 0;
        fdc.phase = FdcPhase.Exec { len: bytes, writing: true };
        return;
    }
    fdc.st0 = us;
    fdc.st1 = 0;
    fdc.st2 = 0;
    ephase_end(fdc);
}

fn write_buffer(fdc: X68kFDC&, last: bool) {
    let drv = fdc.drv;
    let us = (fdc.drive & 3) as! u8 | ((fdc.head as! u8) << 2);
    if drv < 0 || drv >= 2 {
        fdc.st0 = FDC_ST0_AT | FDC_ST0_NR | us;
        fdc.st1 = 0;
        fdc.st2 = 0;
        fill_result7(fdc);
        return;
    }
    let trk = (fdc.cyl[drv] as i32) * 2 + fdc.head;
    let bytes = sector_bytes(fdc.cur_n);
    let ok = disk::fd_write(drv, trk, fdc.cur_c as i32, fdc.cur_h as i32, fdc.cur_r as i32, fdc.cur_n as i32, fdc.data_buf[..bytes]);
    if !ok {
        fdc.st0 = FDC_ST0_AT | us;
        fdc.st1 = FDC_ST1_ND;
        fdc.st2 = 0;
        fill_result7(fdc);
        return;
    }
    if last {
        fdc.st0 = us;
        fdc.st1 = 0;
        fdc.st2 = 0;
        ephase_end(fdc);
    } else {
        next_track(fdc);
    }
}

fn exec_cmd(fdc: X68kFDC&) {
    let c = (fdc.cmd & 0x1F) as i32;
    if c == FDC_SPECIFY {
        fdc.phase = FdcPhase.Idle;
        return;
    }

    if c == FDC_SENSE_INT {
        if fdc.st0 == FDC_ST0_IC {
            fdc.rsp[0] = FDC_ST0_IC;
            fdc.rsp_pos = 0;
            fdc.rsp_len = 1;
            fdc.int_pending = false;
            fdc.phase = FdcPhase.Result { left: 1 };
            return;
        }
        fdc.rsp[0] = fdc.st0;
        fdc.rsp[1] = fdc.cyl[fdc.drive & 3];
        fdc.st0 = FDC_ST0_IC;
        fdc.rsp_pos = 0;
        fdc.rsp_len = 2;
        fdc.int_pending = false;
        fdc.phase = FdcPhase.Result { left: 2 };
        return;
    }

    let us = fdc.prm[0];
    let unit: i32 = (us & 3) as i32;
    let hd: i32 = if (us & FDC_US_HD) != 0 { 1 } else { 0 };
    fdc.drive = unit;
    fdc.head = hd;
    let drv = fdc.drv;
    let us_bits: u8 = us & 7;

    if c == FDC_SENSE_DEVICE {
        var st3: u8 = us_bits;
        if drv >= 0 && drv < 2 && fdc.cyl[drv] == 0 { st3 |= FDC_ST3_T0; }
        if ready(fdc) { st3 |= FDC_ST3_RY; }
        fdc.rsp[0] = st3;
        fdc.rsp_pos = 0;
        fdc.rsp_len = 1;
        fdc.phase = FdcPhase.Result { left: 1 };
        return;
    }

    if c == FDC_RECALIBRATE {
        if !ready(fdc) {
            fdc.st0 = FDC_ST0_AT | FDC_ST0_NR | us_bits;
        } else if drv < 0 || drv >= 2 {
            fdc.st0 = FDC_ST0_AT | FDC_ST0_EC | us_bits;
        } else {
            fdc.cyl[drv] = 0;
            disk::fd_seek(drv, 0);
            fdc.st0 = FDC_ST0_SE | us_bits;
        }
        fdc.int_pending = true;
        fdc.phase = FdcPhase.Idle;
        return;
    }

    if c == FDC_SEEK {
        let ncn = fdc.prm[1];
        if !disk::fd_loaded(drv) {
            fdc.st0 = FDC_ST0_AT | FDC_ST0_NR | us_bits;
        } else if drv < 0 || drv >= 2 {
            fdc.st0 = FDC_ST0_AT | FDC_ST0_EC | us_bits;
        } else {
            fdc.cyl[drv] = ncn;
            disk::fd_seek(drv, (ncn as i32) * 2 + hd);
            fdc.st0 = FDC_ST0_SE | us_bits;
        }
        fdc.int_pending = true;
        fdc.phase = FdcPhase.Idle;
        return;
    }

    if c == FDC_READ_ID {
        if !ready(fdc) {
            fdc.st0 = FDC_ST0_AT | FDC_ST0_NR | us_bits;
            fdc.st1 = 0;
            fdc.st2 = 0;
            fdc.cur_c = 0;
            fdc.cur_h = 0;
            fdc.cur_r = 0;
            fdc.cur_n = 0;
            fill_result7(fdc);
            return;
        }
        if !disk::fd_loaded(drv) {
            fdc.st0 = FDC_ST0_AT | us_bits;
            fdc.st1 = FDC_ST1_ND;
            fdc.st2 = 0;
            fdc.cur_c = 0;
            fdc.cur_h = 0;
            fdc.cur_r = 0;
            fdc.cur_n = 0;
            fill_result7(fdc);
            return;
        }
        let trk = (fdc.cyl[drv] as i32) * 2 + hd;
        disk::fd_seek(drv, trk);
        let ok, ic, ih, ir, in_ = disk::fd_current_id(drv);
        if ok {
            fdc.st0 = us_bits;
            fdc.st1 = 0;
            fdc.st2 = 0;
            fdc.cur_c = ic;
            fdc.cur_h = ih;
            fdc.cur_r = ir;
            fdc.cur_n = in_;
        } else {
            fdc.st0 = FDC_ST0_AT | us_bits;
            fdc.st1 = FDC_ST1_ND;
            fdc.st2 = 0;
        }
        fill_result7(fdc);
        return;
    }

    if c == FDC_READ_DATA || c == FDC_READ_DELETED || c == FDC_READ_DIAGNOSTIC || c == FDC_WRITE_DATA || c == FDC_WRITE_DELETED {
        fdc.cur_c = fdc.prm[1];
        fdc.cur_h = fdc.prm[2];
        fdc.cur_r = fdc.prm[3];
        fdc.cur_n = fdc.prm[4];
        fdc.eot = fdc.prm[5];
        if !ready(fdc) {
            fdc.st0 = FDC_ST0_AT | FDC_ST0_NR | us_bits;
            fdc.st1 = 0;
            fdc.st2 = 0;
            fill_result7(fdc);
            return;
        }
        if !disk::fd_loaded(drv) {
            fdc.st0 = FDC_ST0_AT | us_bits;
            fdc.st1 = FDC_ST1_ND;
            fdc.st2 = 0;
            fill_result7(fdc);
            return;
        }
        let trk = (fdc.cyl[drv] as i32) * 2 + hd;
        let bytes = sector_bytes(fdc.cur_n);
        if c == FDC_WRITE_DATA || c == FDC_WRITE_DELETED {
            if !disk::fd_seek(drv, trk) {
                fdc.st0 = FDC_ST0_AT | us_bits;
                fdc.st1 = FDC_ST1_ND;
                fdc.st2 = 0;
                fill_result7(fdc);
                return;
            }
            fdc.data_pos = 0;
            fdc.st0 = us_bits;
            fdc.st1 = 0;
            fdc.st2 = 0;
            fdc.phase = FdcPhase.Exec { len: bytes, writing: true };
            return;
        }
        if disk::fd_read(drv, trk, fdc.cur_c as i32, fdc.cur_h as i32, fdc.cur_r as i32, fdc.cur_n as i32, fdc.data_buf[..bytes]) {
            fdc.data_pos = 0;
            fdc.st0 = us_bits;
            fdc.st1 = 0;
            fdc.st2 = 0;
            fdc.phase = FdcPhase.Exec { len: bytes, writing: false };
            return;
        }
        fdc.st0 = FDC_ST0_AT | us_bits;
        fdc.st1 = FDC_ST1_ND;
        fdc.st2 = 0;
        fill_result7(fdc);
        return;
    }

    if c == FDC_WRITE_ID {
        fdc.cur_n = fdc.prm[1];
        fdc.st0 = us_bits;
        fdc.st1 = 0;
        fdc.st2 = 0;
        fill_result7(fdc);
        return;
    }

    // Invalid command
    fdc.st0 = FDC_ST0_IC;
    fdc.rsp[0] = FDC_ST0_IC;
    fdc.rsp_pos = 0;
    fdc.rsp_len = 1;
    fdc.phase = FdcPhase.Result { left: 1 };
}

fn peek(fdc: X68kFDC&, reg: i32) -> u8 {
    let r = reg & 7;
    if r == 1 {
        // Main Status Register
        match fdc.phase {
            Idle => { return FDC_MSR_RQM; },
            Command _ => { return FDC_MSR_RQM | FDC_MSR_CB; },
            Exec e => {
                return FDC_MSR_RQM | FDC_MSR_CB | (if e.writing { 0 } else { FDC_MSR_DIO });
            },
            Result _ => { return FDC_MSR_RQM | FDC_MSR_DIO | FDC_MSR_CB; },
        }
    }
    if r == 3 {
        match fdc.phase {
            Result _ => {
                return if fdc.rsp_pos < fdc.rsp_len { fdc.rsp[fdc.rsp_pos] } else { 0 };
            },
            Exec e => {
                if !e.writing && fdc.data_pos < e.len { return fdc.data_buf[fdc.data_pos]; }
                return 0;
            },
            _ => { return 0; },
        }
    }
    if r == 5 {
        // X68000 FDD status port ($E94005): bit 7 = media inserted on any selected drive in ctrl
        var ret: u8 = 0;
        if (fdc.ctrl & 1) != 0 && disk::fd_loaded(0) { ret |= 0x80; }
        if (fdc.ctrl & 2) != 0 && disk::fd_loaded(1) { ret |= 0x80; }
        return ret;
    }
    return 0;
}

fn read(fdc: X68kFDC&, reg: i32) -> u8 {
    let r = reg & 7;
    if r == 1 || r == 5 { return peek(fdc, r); }
    if r == 3 {
        match fdc.phase {
            Result res => {
                let v = if fdc.rsp_pos < fdc.rsp_len { fdc.rsp[fdc.rsp_pos] } else { 0 };
                fdc.rsp_pos += 1;
                let rem = res.left - 1;
                if rem <= 0 {
                    fdc.phase = FdcPhase.Idle;
                    fdc.int_pending = false;
                } else {
                    fdc.phase = FdcPhase.Result { left: rem };
                }
                return v;
            },
            Exec e => {
                if !e.writing && fdc.data_pos < e.len {
                    let v = fdc.data_buf[fdc.data_pos];
                    fdc.data_pos += 1;
                    if fdc.data_pos >= e.len { ephase_end(fdc); }
                    return v;
                }
                return 0;
            },
            _ => { return 0; },
        }
    }
    return 0;
}

fn write(fdc: X68kFDC&, reg: i32, val: u8) {
    let r = reg & 7;
    if r == 5 {
        // X68000 FDD drive control ($E94005): bits 3..0 = drive mask
        fdc.ctrl = val;
        return;
    }
    if r == 7 {
        // X68000 FDD drive select ($E94007): bit 7 = enable, bits 1..0 = drive
        if (val & 0x80) != 0 {
            fdc.drv = (val & 3) as i32;
        } else {
            fdc.drv = -1;
        }
        return;
    }
    if r != 3 { return; }
    match fdc.phase {
        Idle => {
            fdc.cmd = val;
            fdc.prm_pos = 0;
            let need = cmd_prm_len(val as i32);
            if need == 0 {
                exec_cmd(fdc);
            } else {
                fdc.phase = FdcPhase.Command { left: need };
            }
        },
        Result _ => {
            fdc.cmd = val;
            fdc.prm_pos = 0;
            let need = cmd_prm_len(val as i32);
            if need == 0 {
                exec_cmd(fdc);
            } else {
                fdc.phase = FdcPhase.Command { left: need };
            }
        },
        Command cmd => {
            if fdc.prm_pos < 10 {
                fdc.prm[fdc.prm_pos] = val;
                fdc.prm_pos += 1;
            }
            let rem = cmd.left - 1;
            if rem <= 0 {
                exec_cmd(fdc);
            } else {
                fdc.phase = FdcPhase.Command { left: rem };
            }
        },
        Exec e => {
            if e.writing && fdc.data_pos < e.len {
                fdc.data_buf[fdc.data_pos] = val;
                fdc.data_pos += 1;
                if fdc.data_pos >= e.len { write_buffer(fdc, true); }
            }
        },
    }
}
