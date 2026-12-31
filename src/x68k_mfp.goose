// Motorola MC68901 Multi-Function Peripheral (MFP) for X68000.
//
// Goose implementation rewritten from the Motorola MC68901 datasheet
// and X68000 hardware specifications (GPL-2.0-or-later).

namespace mfp;

// Register indices (mapped to odd bytes $E88001..$E8802F)
let ::MFP_GPIP = 0;
let ::MFP_AER = 1;
let ::MFP_DDR = 2;
let ::MFP_IERA = 3;
let ::MFP_IERB = 4;
let ::MFP_IPRA = 5;
let ::MFP_IPRB = 6;
let ::MFP_ISRA = 7;
let ::MFP_ISRB = 8;
let ::MFP_IMRA = 9;
let ::MFP_IMRB = 10;
let ::MFP_VR = 11;
let ::MFP_TACR = 12;
let ::MFP_TBCR = 13;
let ::MFP_TCDCR = 14;
let ::MFP_TADR = 15;
let ::MFP_TBDR = 16;
let ::MFP_TCDR = 17;
let ::MFP_TDDR = 18;
let ::MFP_SCR = 19;
let ::MFP_UCR = 20;
let ::MFP_RSR = 21;
let ::MFP_TSR = 22;
let ::MFP_UDR = 23;

// Interrupt channel priorities (0 = highest = vector offset 15, 15 = lowest = vector offset 0)
let ::MFP_IRQ_HSYNC = 0;    // GPIP7
let ::MFP_IRQ_RASTER = 1;   // GPIP6
let ::MFP_IRQ_TIMER_A = 2;
let ::MFP_IRQ_KEY = 3;      // USART Rx Buffer Full
let ::MFP_IRQ_TIMER_B = 7;
let ::MFP_IRQ_VDISP = 9;    // GPIP4
let ::MFP_IRQ_TIMER_C = 10;
let ::MFP_IRQ_TIMER_D = 11;
let ::MFP_IRQ_OPM = 12;     // GPIP3

// Bit definitions
let ::MFP_GPIP_FIXED: u8 = 0x23;
let ::MFP_GPIP_VDISP: u8 = 0x10;
let ::MFP_GPIP_RASTER: u8 = 0x40;
let ::MFP_GPIP_HSYNC: u8 = 0x80;

let ::MFP_AER_VDISP: u8 = 0x10;
let ::MFP_VR_S: u8 = 0x08;
let ::MFP_VR_BASE: u8 = 0xF0;
let ::MFP_RSR_BF: u8 = 0x80;
let ::MFP_TSR_BE: u8 = 0x80;
let ::MFP_TCR_EVENT: i32 = 8;
let ::MFP_TCR_DELAY: i32 = 7;

let PRESCALERS: i32[8] = [0, 4, 10, 16, 50, 64, 100, 200];

// X68000 MFP timer input clock is 4 MHz; CPU base clock is 10 MHz (ratio 2/5).
// Timer counter ticks in units of (prescaler * 5) against (cycles * 2).
struct X68kMFP {
    regs: u8[24] = [0; 24],
    // Timer reload values (0 means 256)
    tadr_reload: u8 = 0,
    tbdr_reload: u8 = 0,
    tcdr_reload: u8 = 0,
    tddr_reload: u8 = 0,
    // Fractional cycle accumulators for timers A, B, C, D
    acc_a: i32 = 0,
    acc_b: i32 = 0,
    acc_c: i32 = 0,
    acc_d: i32 = 0,

    // Video timing state updated by emulator loop
    in_vdisp: bool = false,
    cur_vline: i32 = 0,
    crtc_intline: i32 = 0,
    line_cycles: i32 = 0,
    hsync_clk: i32 = 0,
    hsync_start: i32 = 0,
    hsync_end: i32 = 0,

    // Keyboard receive FIFO
    key_buf: u8[32] = [0; 32],
    key_head: i32 = 0,
    key_tail: i32 = 0,
    key_count: i32 = 0,
    last_key: u8 = 0,
    key_int_flag: bool = false,
    key_line_acc: i32 = 0,
}

type ::X68kMFP = mfp::X68kMFP;

fn get_prescaler(mode: i32) -> i32 {
    return PRESCALERS[mode & 7];
}

fn init(mfp: X68kMFP&) {
    for i in 24 { mfp.regs[i] = 0; }
    mfp.regs[MFP_GPIP] = MFP_GPIP_FIXED;
    mfp.regs[MFP_RSR] = MFP_RSR_BF;
    mfp.regs[MFP_TSR] = MFP_TSR_BE;
    mfp.tadr_reload = 0;
    mfp.tbdr_reload = 0;
    mfp.tcdr_reload = 0;
    mfp.tddr_reload = 0;
    mfp.acc_a = 0;
    mfp.acc_b = 0;
    mfp.acc_c = 0;
    mfp.acc_d = 0;
    mfp.in_vdisp = false;
    mfp.cur_vline = 0;
    mfp.crtc_intline = 0;
    mfp.line_cycles = 0;
    mfp.hsync_clk = 0;
    mfp.hsync_start = 0;
    mfp.hsync_end = 0;
    mfp.key_head = 0;
    mfp.key_tail = 0;
    mfp.key_count = 0;
    mfp.last_key = 0;
    mfp.key_int_flag = false;
    mfp.key_line_acc = 0;
}

fn read(mfp: X68kMFP&, reg_idx: i32) -> u8 {
    if reg_idx < 0 || reg_idx >= 24 { return 0; }
    if reg_idx == MFP_GPIP {
        var v: u8 = MFP_GPIP_FIXED;
        if mfp.in_vdisp { v |= MFP_GPIP_VDISP; }
        if mfp.cur_vline != mfp.crtc_intline { v |= MFP_GPIP_RASTER; }
        if mfp.line_cycles < mfp.hsync_start || mfp.line_cycles >= mfp.hsync_end {
            v |= MFP_GPIP_HSYNC;
        }
        return v;
    }
    if reg_idx == MFP_RSR {
        return if mfp.key_count > 0 { 0 } else { MFP_RSR_BF };
    }
    if reg_idx == MFP_TSR {
        return MFP_TSR_BE;
    }
    if reg_idx == MFP_UDR {
        mfp.key_int_flag = false;
        if mfp.key_count > 0 {
            let k = mfp.key_buf[mfp.key_head];
            mfp.key_head = (mfp.key_head + 1) & 31;
            mfp.key_count -= 1;
            mfp.last_key = k;
            mfp.regs[MFP_UDR] = k;
            return k;
        }
        return mfp.last_key;
    }
    return mfp.regs[reg_idx];
}

fn write(mfp: X68kMFP&, reg_idx: i32, val: u8) {
    if reg_idx < 0 || reg_idx >= 24 { return; }
    if reg_idx == MFP_IERA {
        mfp.regs[MFP_IERA] = val;
        mfp.regs[MFP_IPRA] &= val;
    } else if reg_idx == MFP_IERB {
        mfp.regs[MFP_IERB] = val;
        mfp.regs[MFP_IPRB] &= val;
    } else if reg_idx == MFP_IPRA || reg_idx == MFP_IPRB || reg_idx == MFP_ISRA || reg_idx == MFP_ISRB {
        // Writing 0 clears bits, writing 1 leaves unchanged
        mfp.regs[reg_idx] &= val;
    } else if reg_idx == MFP_VR {
        mfp.regs[MFP_VR] = val;
        if (val & MFP_VR_S) == 0 {
            // Automatic EOI clears all ISR bits
            mfp.regs[MFP_ISRA] = 0;
            mfp.regs[MFP_ISRB] = 0;
        }
    } else if reg_idx == MFP_TADR {
        mfp.tadr_reload = val;
        if (mfp.regs[MFP_TACR] & 15) == 0 { mfp.regs[MFP_TADR] = val; }
    } else if reg_idx == MFP_TBDR {
        mfp.tbdr_reload = val;
        if (mfp.regs[MFP_TBCR] & 15) == 0 { mfp.regs[MFP_TBDR] = val; }
    } else if reg_idx == MFP_TCDR {
        mfp.tcdr_reload = val;
        if ((mfp.regs[MFP_TCDCR] >> 4) & 7) == 0 { mfp.regs[MFP_TCDR] = val; }
    } else if reg_idx == MFP_TDDR {
        mfp.tddr_reload = val;
        if (mfp.regs[MFP_TCDCR] & 7) == 0 { mfp.regs[MFP_TDDR] = val; }
    } else if reg_idx == MFP_TACR {
        if (val & 16) != 0 { mfp.regs[MFP_TADR] = mfp.tadr_reload; mfp.acc_a = 0; }
        mfp.regs[MFP_TACR] = val & 15;
    } else if reg_idx == MFP_TBCR {
        if (val & 16) != 0 { mfp.regs[MFP_TBDR] = mfp.tbdr_reload; mfp.acc_b = 0; }
        mfp.regs[MFP_TBCR] = val & 15;
    } else if reg_idx == MFP_TCDCR {
        mfp.regs[MFP_TCDCR] = val & 0x77;
    } else {
        mfp.regs[reg_idx] = val;
    }
}

fn trigger_int(mfp: X68kMFP&, irq: i32) {
    if irq < 0 || irq >= 16 { return; }
    if irq < 8 {
        let mask: u8 = ((0x80 as u32) >> (irq as u32)) as! u8;
        if (mfp.regs[MFP_IERA] & mask) != 0 {
            mfp.regs[MFP_IPRA] |= mask;
        }
    } else {
        let mask: u8 = ((0x80 as u32) >> ((irq - 8) as u32)) as! u8;
        if (mfp.regs[MFP_IERB] & mask) != 0 {
            mfp.regs[MFP_IPRB] |= mask;
        }
    }
}

fn has_pending_int(mfp: X68kMFP&) -> bool {
    let pa = mfp.regs[MFP_IPRA] & mfp.regs[MFP_IMRA];
    let pb = mfp.regs[MFP_IPRB] & mfp.regs[MFP_IMRB];
    if pa == 0 && pb == 0 { return false; }
    let pend: u32 = ((pa as u32) << 8) | (pb as u32);
    let in_svc: u32 = ((mfp.regs[MFP_ISRA] as u32) << 8) | (mfp.regs[MFP_ISRB] as u32);
    for i in 16 {
        let bit: u32 = (0x8000 as u32) >> (i as u32);
        if (in_svc & bit) != 0 { return false; }
        if (pend & bit) != 0 { return true; }
    }
    return false;
}

fn ack_interrupt(mfp: X68kMFP&) -> i32 {
    let pa = mfp.regs[MFP_IPRA] & mfp.regs[MFP_IMRA];
    let pb = mfp.regs[MFP_IPRB] & mfp.regs[MFP_IMRB];
    let pend: u32 = ((pa as u32) << 8) | (pb as u32);
    let in_svc: u32 = ((mfp.regs[MFP_ISRA] as u32) << 8) | (mfp.regs[MFP_ISRB] as u32);
    for i in 16 {
        let bit: u32 = (0x8000 as u32) >> (i as u32);
        if (in_svc & bit) != 0 { return -1; }
        if (pend & bit) != 0 {
            if i < 8 {
                let m = ((0x80 as u32) >> (i as u32)) as! u8;
                mfp.regs[MFP_IPRA] &= ~m;
                if (mfp.regs[MFP_VR] & MFP_VR_S) != 0 { mfp.regs[MFP_ISRA] |= m; }
            } else {
                let m = ((0x80 as u32) >> ((i - 8) as u32)) as! u8;
                mfp.regs[MFP_IPRB] &= ~m;
                if (mfp.regs[MFP_VR] & MFP_VR_S) != 0 { mfp.regs[MFP_ISRB] |= m; }
            }
            let base = (mfp.regs[MFP_VR] & MFP_VR_BASE) as i32;
            return base | (15 - (i as i32));
        }
    }
    return -1;
}

fn decrement_timer(cur: u8&, reload: u8) -> bool {
    if cur == 1 {
        cur = reload;
        return true;
    }
    cur = (cur - 1) as! u8;
    return false;
}

fn timer_a(mfp: X68kMFP&, vline: i32, vstart: i32, vend: i32, vline_total: i32) {
    let _ = vline_total;
    if (mfp.regs[MFP_TACR] & 15) != MFP_TCR_EVENT { return; }
    let edge_line = if (mfp.regs[MFP_AER] & MFP_AER_VDISP) != 0 { vstart } else { vend };
    if vline == edge_line {
        if decrement_timer(mfp.regs[MFP_TADR], mfp.tadr_reload) {
            trigger_int(mfp, MFP_IRQ_TIMER_A);
        }
    }
}

fn timer_b_hsync(mfp: X68kMFP&) {
    if (mfp.regs[MFP_TBCR] & 15) != MFP_TCR_EVENT { return; }
    if decrement_timer(mfp.regs[MFP_TBDR], mfp.tbdr_reload) {
        trigger_int(mfp, MFP_IRQ_TIMER_B);
    }
}

fn step_delay_timer(mode: i32, acc: i32&, cur: u8&, reload: u8, cycles: i32) -> bool {
    if mode < 1 || mode > MFP_TCR_DELAY { return false; }
    let pre = PRESCALERS[mode];
    let step = pre * 5;
    acc += cycles * 2;
    var fired = false;
    while acc >= step {
        acc -= step;
        if decrement_timer(cur, reload) { fired = true; }
    }
    return fired;
}

fn step_timers(mfp: X68kMFP&, cycles: i32) {
    if cycles <= 0 { return; }
    if step_delay_timer((mfp.regs[MFP_TACR] & 15) as i32, mfp.acc_a, mfp.regs[MFP_TADR], mfp.tadr_reload, cycles) {
        trigger_int(mfp, MFP_IRQ_TIMER_A);
    }
    if step_delay_timer((mfp.regs[MFP_TBCR] & 15) as i32, mfp.acc_b, mfp.regs[MFP_TBDR], mfp.tbdr_reload, cycles) {
        trigger_int(mfp, MFP_IRQ_TIMER_B);
    }
    if step_delay_timer(((mfp.regs[MFP_TCDCR] >> 4) & 7) as i32, mfp.acc_c, mfp.regs[MFP_TCDR], mfp.tcdr_reload, cycles) {
        trigger_int(mfp, MFP_IRQ_TIMER_C);
    }
    if step_delay_timer((mfp.regs[MFP_TCDCR] & 7) as i32, mfp.acc_d, mfp.regs[MFP_TDDR], mfp.tddr_reload, cycles) {
        trigger_int(mfp, MFP_IRQ_TIMER_D);
    }
}

fn send_key(mfp: X68kMFP&, scan_code: u8) {
    if mfp.key_count < 32 {
        mfp.key_buf[mfp.key_tail] = scan_code;
        mfp.key_tail = (mfp.key_tail + 1) & 31;
        mfp.key_count += 1;
    }
}

fn keyboard_int(mfp: X68kMFP&) {
    if mfp.key_count > 0 && !mfp.key_int_flag {
        mfp.key_int_flag = true;
        trigger_int(mfp, MFP_IRQ_KEY);
    }
}

fn key_scanline(mfp: X68kMFP&, vline_total: i32) {
    let _ = vline_total;
    if mfp.key_count > 0 {
        mfp.key_line_acc += 1;
        if mfp.key_line_acc >= 16 {
            mfp.key_line_acc = 0;
            keyboard_int(mfp);
        }
    } else {
        mfp.key_line_acc = 0;
    }
}
