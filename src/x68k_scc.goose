// Zilog Z8530 SCC (mouse interface on Channel B) for X68000.
//
// Goose implementation rewritten from the Zilog Z8530 datasheet
// and X68000 MSCTRL / mouse serial packet specification (GPL-2.0-or-later).

namespace scc;

let ::SCC_IRQ_LEVEL = 5;

struct X68kSCC {
    irq: bool = false,
    move_x: i32 = 0,
    move_y: i32 = 0,
    buttons: u8 = 0,

    // Channel A & B register pointer and key write registers
    reg_a: u8 = 0,
    reg_b: u8 = 0,
    wr1_b: u8 = 0,
    wr2: u8 = 0,
    wr3_b: u8 = 0,
    wr5_b: u8 = 0,
    wr9: u8 = 0,

    // 3-byte mouse packet receive FIFO on Channel B
    rx_buf: u8[3] = [0; 3],
    rx_pos: i32 = 0,
    rx_len: i32 = 0,
    rts_prev: bool = false,
    int_pending: bool = false,
    scan_acc: i32 = 0,
}

type ::X68kSCC = scc::X68kSCC;

fn move(scc: X68kSCC&, dx: i32, dy: i32) {
    scc.move_x += dx;
    scc.move_y += dy;
}

fn set_buttons(scc: X68kSCC&, left: bool, right: bool) {
    var b: u8 = 0;
    if left { b |= 1; }
    if right { b |= 2; }
    scc.buttons = b;
}

fn clamp_axis(v: i32, status: u8&, over_bit: u8, under_bit: u8) -> u8 {
    if v > 127 {
        status |= over_bit;
        return 127;
    }
    if v < -128 {
        status |= under_bit;
        return 0x80;
    }
    return (v as! i8) as! u8;
}

fn latch_mouse_packet(scc: X68kSCC&) {
    var st = scc.buttons & 3;
    let x = clamp_axis(scc.move_x, st, 0x10, 0x20);
    let y = clamp_axis(scc.move_y, st, 0x40, 0x80);
    scc.move_x = 0;
    scc.move_y = 0;
    scc.rx_buf[0] = st;
    scc.rx_buf[1] = x;
    scc.rx_buf[2] = y;
    scc.rx_pos = 0;
    scc.rx_len = 3;
    scc.int_pending = true;
}

fn int_check(scc: X68kSCC&) {
    let mie = (scc.wr9 & 0x08) != 0;
    let rx_en = (scc.wr3_b & 0x01) != 0;
    let rx_int = (scc.wr1_b & 0x18) != 0;
    if mie && rx_en && rx_int && scc.rx_pos < scc.rx_len && scc.int_pending {
        scc.irq = true;
    }
}

fn write(scc: X68kSCC&, a: u32, data: u8) {
    let port = a & 7;
    if port == 1 {
        // Channel B control
        let r = scc.reg_b;
        scc.reg_b = 0;
        if r == 0 {
            let cmd = (data >> 3) & 7;
            if cmd == 0 || cmd == 1 {
                scc.reg_b = data & 15;
            } else if cmd == 7 {
                // Reset Highest IUS
                scc.irq = false;
            }
        } else if r == 1 {
            scc.wr1_b = data;
        } else if r == 2 {
            scc.wr2 = data;
        } else if r == 3 {
            scc.wr3_b = data;
        } else if r == 5 {
            scc.wr5_b = data;
            let rts = (data & 0x02) != 0;
            if rts && !scc.rts_prev {
                latch_mouse_packet(scc);
            }
            scc.rts_prev = rts;
        } else if r == 9 {
            scc.wr9 = data;
            if (data & 0xC0) != 0 {
                scc.rx_pos = 0;
                scc.rx_len = 0;
                scc.irq = false;
                scc.int_pending = false;
            }
        }
    } else if port == 5 {
        // Channel A control (shared WR2 / WR9)
        let r = scc.reg_a;
        scc.reg_a = 0;
        if r == 0 {
            let cmd = (data >> 3) & 7;
            if cmd == 0 || cmd == 1 {
                scc.reg_a = data & 15;
            } else if cmd == 7 {
                scc.irq = false;
            }
        } else if r == 2 {
            scc.wr2 = data;
        } else if r == 9 {
            scc.wr9 = data;
            if (data & 0xC0) != 0 {
                scc.rx_pos = 0;
                scc.rx_len = 0;
                scc.irq = false;
                scc.int_pending = false;
            }
        }
    }
}

fn read(scc: X68kSCC&, a: u32) -> u8 {
    let port = a & 7;
    if port == 1 {
        // Channel B status
        let r = scc.reg_b;
        scc.reg_b = 0;
        if r == 0 {
            // Bit 0 = Rx Char Available, Bit 2 = Tx Buffer Empty
            var rr0: u8 = 0x04;
            if scc.rx_pos < scc.rx_len { rr0 |= 0x01; }
            return rr0;
        }
        if r == 2 { return scc.wr2; }
        return 0;
    }
    if port == 3 {
        // Channel B data
        if scc.rx_pos < scc.rx_len {
            let v = scc.rx_buf[scc.rx_pos];
            scc.rx_pos += 1;
            if scc.rx_pos < scc.rx_len {
                scc.int_pending = true;
            } else {
                scc.int_pending = false;
                scc.irq = false;
            }
            return v;
        }
        return 0;
    }
    if port == 5 {
        // Channel A status
        let r = scc.reg_a;
        scc.reg_a = 0;
        if r == 0 { return 0x04; }
        if r == 2 { return scc.wr2; }
        if r == 3 { return if scc.rx_pos < scc.rx_len { 0x04 } else { 0 }; }
        return 0;
    }
    return 0;
}

fn scanline(scc: X68kSCC&, vline_total: i32) {
    let _ = vline_total;
    int_check(scc);
}

fn ack(scc: X68kSCC&) -> i32 {
    scc.irq = false;
    scc.int_pending = false;
    return scc.wr2 as i32;
}
