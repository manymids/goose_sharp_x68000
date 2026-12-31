// Hitachi HD63450 4-channel DMA Controller (DMAC) for X68000.
//
// Goose implementation rewritten from the Hitachi HD63450 datasheet
// and X68000 hardware specifications (GPL-2.0-or-later).

import .x68k_ram;

namespace dmac;

struct X68kDMAChannel {
    csr: u8 = 0,
    cer: u8 = 0,
    dcr: u8 = 0,
    ocr: u8 = 0,
    scr: u8 = 0,
    ccr: u8 = 0,
    mtc: u16 = 0,
    mar: u32 = 0,
    dar: u32 = 0,
    btc: u16 = 0,
    bar: u32 = 0,
    niv: u8 = 0,
    eiv: u8 = 0,
    mfc: u8 = 0,
    cpr: u8 = 0,
    dfc: u8 = 0,
    bfc: u8 = 0,
    gcr: u8 = 0,
}

type ::X68kDMAChannel = dmac::X68kDMAChannel;

let ::DMA_CER_TIMING: u8 = 0x02; // Operation timing error
let ::DMA_CSR_COC: u8 = 0x80; // Channel Operation Complete
let ::DMA_CSR_BTC: u8 = 0x40; // Block Transfer Complete
let ::DMA_CSR_ERR: u8 = 0x10; // Error
let ::DMA_CSR_ACT: u8 = 0x08; // Channel Active
let ::DMA_CCR_STR: u8 = 0x80; // Start Operation
let ::DMA_CCR_CNT: u8 = 0x40; // Continue Operation
let ::DMA_CCR_HLT: u8 = 0x20; // Halt Operation
let ::DMA_CCR_SAB: u8 = 0x10; // Software Abort
let ::DMA_CCR_INT: u8 = 0x08; // Interrupt Enable

fn running(c: X68kDMAChannel&) -> bool {
    return (c.csr & DMA_CSR_ACT) != 0 && (c.ccr & DMA_CCR_HLT) == 0;
}

fn halted(c: X68kDMAChannel&) -> bool {
    return (c.ccr & DMA_CCR_HLT) != 0;
}

fn finish(c: X68kDMAChannel&) {
    c.csr = (c.csr & ~DMA_CSR_ACT) | DMA_CSR_COC;
    c.ccr &= ~DMA_CCR_STR;
}

struct X68kDMAC {
    ch: X68kDMAChannel[4] = [X68kDMAChannel {}; 4],
    int_ch: i32 = 0,
    int_pending: bool = false,
    adpcm_vec: i32 = -1,
}

type ::X68kDMAC = dmac::X68kDMAC;

fn init(dmac: X68kDMAC&) {
    for i in 4 { dmac.ch[i] = X68kDMAChannel {}; }
    dmac.int_ch = 0;
    dmac.int_pending = false;
    dmac.adpcm_vec = -1;
}

fn in_ram(addr: u32, nbytes: u32) -> bool {
    let a = (addr & 0x00FFFFFF) as i64;
    return a >= 0 && a + nbytes <= g_x68k_ram.len;
}

fn readmem24_word(addr: u32) -> u16 {
    let a = (addr & 0x00FFFFFF) as i64;
    if a < 0 || a + 2 > g_x68k_ram.len { return 0; }
    let hi: u16 = g_x68k_ram[a];
    let lo: u16 = g_x68k_ram[a + 1];
    return (hi << 8) | lo;
}

fn readmem24_dword(addr: u32) -> u32 {
    let a = (addr & 0x00FFFFFF) as i64;
    if a < 0 || a + 4 > g_x68k_ram.len { return 0; }
    let b0: u32 = g_x68k_ram[a];
    let b1: u32 = g_x68k_ram[a + 1];
    let b2: u32 = g_x68k_ram[a + 2];
    let b3: u32 = g_x68k_ram[a + 3];
    return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3;
}

fn step24(addr: u32, up: bool, down: bool, step: u32) -> u32 {
    if up { return (addr + step) & 0x00FFFFFF; }
    if down { return (addr - step) & 0x00FFFFFF; }
    return addr & 0x00FFFFFF;
}

fn read(dmac: X68kDMAC&, addr: u32) -> u8 {
    let ch_idx = ((addr >> 6) & 3) as i64;
    let reg = addr & 0x3F;
    let c .= dmac.ch[ch_idx];
    if reg == 0x00 {
        if ch_idx == 2 && (c.csr & DMA_CSR_ACT) == 0 {
            c.csr ^= 0x01;
        }
        return c.csr;
    }
    if reg == 0x01 { return c.cer; }
    if reg == 0x04 { return c.dcr; }
    if reg == 0x05 { return c.ocr; }
    if reg == 0x06 { return c.scr; }
    if reg == 0x07 { return c.ccr; }
    if reg == 0x0A { return ((c.mtc >> 8) & 0xFF) as! u8; }
    if reg == 0x0B { return (c.mtc & 0xFF) as! u8; }
    if reg == 0x0C { return 0; }
    if reg == 0x0D { return ((c.mar >> 16) & 0xFF) as! u8; }
    if reg == 0x0E { return ((c.mar >> 8) & 0xFF) as! u8; }
    if reg == 0x0F { return (c.mar & 0xFF) as! u8; }
    if reg == 0x14 { return 0; }
    if reg == 0x15 { return ((c.dar >> 16) & 0xFF) as! u8; }
    if reg == 0x16 { return ((c.dar >> 8) & 0xFF) as! u8; }
    if reg == 0x17 { return (c.dar & 0xFF) as! u8; }
    if reg == 0x1A { return ((c.btc >> 8) & 0xFF) as! u8; }
    if reg == 0x1B { return (c.btc & 0xFF) as! u8; }
    if reg == 0x1C { return 0; }
    if reg == 0x1D { return ((c.bar >> 16) & 0xFF) as! u8; }
    if reg == 0x1E { return ((c.bar >> 8) & 0xFF) as! u8; }
    if reg == 0x1F { return (c.bar & 0xFF) as! u8; }
    if reg == 0x25 { return c.niv; }
    if reg == 0x27 { return c.eiv; }
    if reg == 0x29 { return c.mfc; }
    if reg == 0x2D { return c.cpr; }
    if reg == 0x31 { return c.dfc; }
    if reg == 0x39 { return c.bfc; }
    if reg == 0x3F { return dmac.ch[3].gcr; }
    return 0;
}

fn write_ccr(c: X68kDMAChannel&, data: u8) {
    // Software abort takes precedence
    if (data & DMA_CCR_SAB) != 0 {
        c.csr = (c.csr & ~DMA_CSR_ACT) | DMA_CSR_ERR;
        c.cer = 0x11;
        c.ccr = data & ~(DMA_CCR_STR | DMA_CCR_SAB);
        return;
    }
    let old_str = (c.ccr & DMA_CCR_STR) != 0;
    c.ccr = data & ~DMA_CCR_SAB;
    if (data & DMA_CCR_STR) != 0 && !old_str {
        c.csr |= DMA_CSR_ACT;
        c.cer = 0;
    }
}

// CNT without STR books a next block, which only a running channel whose last one has been seen
// takes. Otherwise the HD63450 ends the channel with an operation timing error.
fn late_continue(c: X68kDMAChannel&, data: u8) -> bool {
    return (data & DMA_CCR_CNT) != 0 && (data & (DMA_CCR_STR | DMA_CCR_SAB)) == 0
        && ((c.csr & DMA_CSR_ACT) == 0 || (c.csr & DMA_CSR_BTC) != 0);
}

fn write(dmac: X68kDMAC&, addr: u32, data: u8) {
    let ch_idx = ((addr >> 6) & 3) as i64;
    let reg = addr & 0x3F;
    let c .= dmac.ch[ch_idx];
    if reg == 0x00 {
        // Writing 1s clears status bits except ACT
        c.csr &= ~(data & 0xF6);
    } else if reg == 0x04 {
        c.dcr = data;
    } else if reg == 0x05 {
        c.ocr = data;
    } else if reg == 0x06 {
        c.scr = data;
    } else if reg == 0x07 {
        // Only channel 2 so far: the other channels are not checked against this rule.
        if ch_idx == 2 && late_continue(c, data) {
            c.csr = (c.csr & ~DMA_CSR_ACT) | DMA_CSR_COC | DMA_CSR_ERR;
            c.cer = DMA_CER_TIMING;
            c.ccr = data & ~DMA_CCR_CNT;
            if (data & DMA_CCR_INT) != 0 {
                dmac.int_ch = 3; // 1-based
                dmac.int_pending = true;
            }
        } else {
            write_ccr(c, data);
        }
    } else if reg == 0x0A {
        c.mtc = (c.mtc & 0x00FF) | ((data as u16) << 8);
    } else if reg == 0x0B {
        c.mtc = (c.mtc & 0xFF00) | (data);
    } else if reg == 0x0D {
        c.mar = (c.mar & 0x0000FFFF) | ((data as u32) << 16);
    } else if reg == 0x0E {
        c.mar = (c.mar & 0x00FF00FF) | ((data as u32) << 8);
    } else if reg == 0x0F {
        c.mar = (c.mar & 0x00FFFF00) | (data);
    } else if reg == 0x15 {
        c.dar = (c.dar & 0x0000FFFF) | ((data as u32) << 16);
    } else if reg == 0x16 {
        c.dar = (c.dar & 0x00FF00FF) | ((data as u32) << 8);
    } else if reg == 0x17 {
        c.dar = (c.dar & 0x00FFFF00) | (data);
    } else if reg == 0x1A {
        c.btc = (c.btc & 0x00FF) | ((data as u16) << 8);
    } else if reg == 0x1B {
        c.btc = (c.btc & 0xFF00) | (data);
    } else if reg == 0x1D {
        c.bar = (c.bar & 0x0000FFFF) | ((data as u32) << 16);
    } else if reg == 0x1E {
        c.bar = (c.bar & 0x00FF00FF) | ((data as u32) << 8);
    } else if reg == 0x1F {
        c.bar = (c.bar & 0x00FFFF00) | (data);
    } else if reg == 0x25 {
        c.niv = data;
    } else if reg == 0x27 {
        c.eiv = data;
    } else if reg == 0x29 {
        c.mfc = data;
    } else if reg == 0x2D {
        c.cpr = data;
    } else if reg == 0x31 {
        c.dfc = data;
    } else if reg == 0x39 {
        c.bfc = data;
    } else if reg == 0x3F {
        dmac.ch[3].gcr = data;
    }
}

fn irq_channel(dmac: X68kDMAC&) -> i32 {
    if !dmac.int_pending { return -1; }
    // int_ch is 1-based channel number (1..4) when set by callers
    if dmac.int_ch >= 1 && dmac.int_ch <= 4 {
        return dmac.int_ch - 1;
    }
    return 0;
}

fn peek_irq(dmac: X68kDMAC&) -> i32 {
    if !dmac.int_pending { return -1; }
    let idx = irq_channel(dmac);
    if idx < 0 || idx >= 4 { return -1; }
    let c .= dmac.ch[idx];
    if (c.csr & DMA_CSR_ERR) != 0 { return c.eiv; }
    return c.niv;
}

fn ack_irq(dmac: X68kDMAC&) {
    dmac.int_pending = false;
    dmac.int_ch = 0;
}

fn adpcm_raise(dmac: X68kDMAC&) {
    let c .= dmac.ch[3];
    if (c.ccr & DMA_CCR_INT) != 0 {
        dmac.adpcm_vec = -1;
        dmac.int_ch = 4;
        dmac.int_pending = true;
    }
}
