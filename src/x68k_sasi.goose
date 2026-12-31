// SASI (Shugart Associates System Interface) Hard Disk Controller for X68000.
//
// Goose implementation rewritten from the SASI / X68000 SASI
// hardware interface specification (GPL-2.0-or-later).

import .x68k_disk;

namespace sasi;

enum SasiPhase { BusFree, Selected, Command, Data, Status, Message, Sense, Specify }
enum SasiDirection { HostToDisk, DiskToHost }

// Status bus bits ($E96003): REQ(0x01), BSY(0x02), IO(0x04), CD(0x08), MSG(0x10)
let BUS_REQ: u8 = 0x01;
let BUS_BSY: u8 = 0x02;
let BUS_IO: u8 = 0x04;
let BUS_CD: u8 = 0x08;
let BUS_MSG: u8 = 0x10;

struct X68kSASI {
    phase: SasiPhase = SasiPhase.BusFree,
    dir: SasiDirection = SasiDirection.DiskToHost,
    device: u8 = 0,
    sel_bits: u8 = 0,
    unit: u8 = 0,
    cmd: u8[6] = [0; 6],
    cmd_pos: i32 = 0,
    buf: u8[HDD_SECTOR_BYTES] = [0; HDD_SECTOR_BYTES],
    buf_pos: i32 = 0,
    sector: u32 = 0,
    blocks: u32 = 0,
    status_byte: u8 = 0,
    sense_code: u8 = 0,
    sense_pos: i32 = 0,
    spec_pos: i32 = 0,
    status_edge: bool = false,
}

type ::X68kSASI = sasi::X68kSASI;

fn reset(sasi: X68kSASI&) {
    sasi = X68kSASI {};
}

fn clear_buf(sasi: X68kSASI&) {
    for i in HDD_SECTOR_BYTES { sasi.buf[i] = 0; }
    sasi.buf_pos = 0;
}

fn unit_ok(sasi: X68kSASI&) -> bool {
    return sasi.device == 0 && sasi.unit == 0 && disk::hdd_unit_ok();
}

fn enter_status(sasi: X68kSASI&, st: u8, err: u8) {
    sasi.status_byte = st;
    sasi.sense_code = err;
    sasi.phase = SasiPhase.Status;
    sasi.status_edge = true;
}

fn read_next_block(sasi: X68kSASI&) -> bool {
    if disk::hdd_read(sasi.sector, sasi.buf) == 0 {
        enter_status(sasi, 0x02, 0x0F);
        return false;
    }
    sasi.buf_pos = 0;
    return true;
}

fn execute_command(sasi: X68kSASI&) {
    let op = sasi.cmd[0];
    sasi.unit = (sasi.cmd[1] >> 5) & 7;
    sasi.sector = (((sasi.cmd[1] & 0x1F) as u32) << 16) | ((sasi.cmd[2] as u32) << 8) | (sasi.cmd[3] as u32);
    let cnt = sasi.cmd[4] as u32;
    sasi.blocks = if cnt == 0 { 256 } else { cnt };

    if op == 0x00 || op == 0x01 || op == 0x0B || op == 0x0E || op == 0x0F {
        // Test Unit Ready / Recalibrate / Seek / Diagnostic
        if !unit_ok(sasi) {
            enter_status(sasi, 0x02, 0x04);
        } else {
            enter_status(sasi, 0x00, 0x00);
        }
        return;
    }

    if op == 0x03 {
        // Request Sense (4 bytes)
        clear_buf(sasi);
        sasi.buf[0] = sasi.sense_code;
        sasi.buf[1] = (sasi.unit << 5) | (((sasi.sector >> 16) & 0x1F) as! u8);
        sasi.buf[2] = ((sasi.sector >> 8) & 0xFF) as! u8;
        sasi.buf[3] = (sasi.sector & 0xFF) as! u8;
        sasi.sense_pos = 0;
        sasi.phase = SasiPhase.Sense;
        return;
    }

    if op == 0x04 || op == 0x06 {
        // Format Unit / Format Track
        enter_status(sasi, 0x00, 0x00);
        return;
    }

    if op == 0x08 {
        // Read (6)
        if !unit_ok(sasi) {
            enter_status(sasi, 0x02, 0x04);
            return;
        }
        sasi.dir = SasiDirection.DiskToHost;
        if read_next_block(sasi) {
            sasi.phase = SasiPhase.Data;
        }
        return;
    }

    if op == 0x0A {
        // Write (6)
        if !unit_ok(sasi) {
            enter_status(sasi, 0x02, 0x04);
            return;
        }
        sasi.dir = SasiDirection.HostToDisk;
        clear_buf(sasi);
        sasi.phase = SasiPhase.Data;
        return;
    }

    if op == 0xC2 {
        // SASI Specify (10 parameter bytes)
        sasi.spec_pos = 0;
        sasi.phase = SasiPhase.Specify;
        return;
    }

    enter_status(sasi, 0x02, 0x20);
}

fn bus_status(sasi: X68kSASI&) -> u8 {
    match sasi.phase {
        BusFree => { return 0; },
        Selected => { return BUS_BSY; },
        Command => { return BUS_REQ | BUS_BSY | BUS_CD; },
        Data => {
            return BUS_REQ | BUS_BSY | (if sasi.dir == SasiDirection.DiskToHost { BUS_IO } else { 0 });
        },
        Sense => { return BUS_REQ | BUS_BSY | BUS_IO; },
        Specify => { return BUS_REQ | BUS_BSY; },
        Status => { return BUS_REQ | BUS_BSY | BUS_IO | BUS_CD; },
        Message => { return BUS_REQ | BUS_BSY | BUS_IO | BUS_CD | BUS_MSG; },
    }
}

fn consume_status_edge(sasi: X68kSASI&) -> bool {
    let e = sasi.status_edge;
    sasi.status_edge = false;
    return e;
}

fn peek(sasi: X68kSASI&, adr: u32) -> u8 {
    let reg = adr & 7;
    if reg == 3 { return bus_status(sasi); }
    if reg == 1 {
        match sasi.phase {
            Status => { return sasi.status_byte; },
            Message => { return 0; },
            Sense => { return if sasi.sense_pos < 4 { sasi.buf[sasi.sense_pos] } else { 0 }; },
            Data => { return if sasi.buf_pos < HDD_SECTOR_BYTES { sasi.buf[sasi.buf_pos] } else { 0 }; },
            _ => { return 0; },
        }
    }
    return 0xFF;
}

fn read(sasi: X68kSASI&, adr: u32) -> u8 {
    if disk::take_sasi_reset() { reset(sasi); }
    let reg = adr & 7;
    if reg == 3 { return bus_status(sasi); }
    if reg != 1 { return 0xFF; }

    match sasi.phase {
        Data => {
            if sasi.dir != SasiDirection.DiskToHost { return 0; }
            let v = sasi.buf[sasi.buf_pos];
            sasi.buf_pos += 1;
            if sasi.buf_pos >= HDD_SECTOR_BYTES {
                sasi.sector += 1;
                sasi.blocks -= 1;
                if sasi.blocks == 0 {
                    enter_status(sasi, 0x00, 0x00);
                } else {
                    read_next_block(sasi);
                }
            }
            return v;
        },
        Sense => {
            let v = sasi.buf[sasi.sense_pos];
            sasi.sense_pos += 1;
            if sasi.sense_pos >= 4 {
                enter_status(sasi, 0x00, 0x00);
            }
            return v;
        },
        Status => {
            sasi.phase = SasiPhase.Message;
            return sasi.status_byte;
        },
        Message => {
            sasi.phase = SasiPhase.BusFree;
            return 0;
        },
        _ => { return 0; },
    }
}

fn write(sasi: X68kSASI&, adr: u32, data: u8) {
    if disk::take_sasi_reset() { reset(sasi); }
    let reg = adr & 7;
    if reg == 3 {
        // Selection deassert -> Command phase
        if sasi.phase == SasiPhase.Selected {
            sasi.cmd_pos = 0;
            sasi.phase = SasiPhase.Command;
        }
        return;
    }
    if reg == 5 {
        // SASI Reset
        reset(sasi);
        return;
    }
    if reg == 7 {
        // Assert SEL: target ID bitmask was written to $E96001 (or passed in data)
        if sasi.phase == SasiPhase.BusFree {
            let bits = if sasi.sel_bits != 0 { sasi.sel_bits } else { data };
            var dev: u8 = 0;
            if bits != 0 {
                dev = 0xFF;
                for i in 8 {
                    if ((bits >> (i as u8)) & 1) != 0 { dev = i as! u8; break; }
                }
            }
            if dev == 0 && disk::hdd_unit_ok() {
                sasi.device = dev;
                sasi.phase = SasiPhase.Selected;
            }
        }
        return;
    }
    if reg != 1 { return; }

    match sasi.phase {
        BusFree => {
            sasi.sel_bits = data;
        },
        Command => {
            sasi.cmd[sasi.cmd_pos] = data;
            sasi.cmd_pos += 1;
            if sasi.cmd_pos >= 6 {
                execute_command(sasi);
            }
        },
        Data => {
            if sasi.dir != SasiDirection.HostToDisk { return; }
            sasi.buf[sasi.buf_pos] = data;
            sasi.buf_pos += 1;
            if sasi.buf_pos >= HDD_SECTOR_BYTES {
                if disk::hdd_write(sasi.sector, sasi.buf) == 0 {
                    enter_status(sasi, 0x02, 0x0F);
                    return;
                }
                sasi.sector += 1;
                sasi.blocks -= 1;
                if sasi.blocks == 0 {
                    enter_status(sasi, 0x00, 0x00);
                } else {
                    clear_buf(sasi);
                }
            }
        },
        Specify => {
            sasi.spec_pos += 1;
            if sasi.spec_pos >= 10 {
                enter_status(sasi, 0x00, 0x00);
            }
        },
        _ => {},
    }
}
