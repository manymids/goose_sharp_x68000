// X68000 DMA channel transfer pumps (Ch1 SASI, Ch2 Mercury/general, Ch3 ADPCM).
//
// Goose implementation rewritten from the Hitachi HD63450 datasheet
// and X68000 hardware specifications (GPL-2.0-or-later).

import .m68k_mmu;
import .x68k_dmac;
import .x68k_mercury;
import .x68k_ram;

namespace dmabus;

fn bump(addr: u32&, scr: u8, plus_mask: u8, minus_mask: u8, step: u32) {
    if (scr & plus_mask) != 0 {
        addr = (addr + step) & 0x00FFFFFF;
    } else if (scr & minus_mask) != 0 {
        addr = (addr - step) & 0x00FFFFFF;
    }
}

// Channel 1: SASI HDD block transfer.
fn pump_sasi(mmu: M68kMMU&) {
    let c .= mmu.dmac.ch[1];
    if !dmac::running(c) { return; }
    if c.mtc == 0 { return; }

    let mem_to_dev = (c.ocr & 0x80) == 0;
    let step: u32 = if (c.ocr & 0x30) == 0x10 { 2 } else { 1 };
    var left = c.mtc as i32;
    while left > 0 && dmac::running(c) {
        if step == 2 {
            if mem_to_dev {
                let v = mmu.read16(c.mar);
                mmu.write16(c.dar, v);
            } else {
                let v = mmu.read16(c.dar);
                mmu.write16(c.mar, v);
            }
        } else {
            if mem_to_dev {
                let v = mmu.read8(c.mar);
                mmu.write8(c.dar, v);
            } else {
                let v = mmu.read8(c.dar);
                mmu.write8(c.mar, v);
            }
        }
        bump(c.mar, c.scr, 0x04, 0x08, step);
        bump(c.dar, c.scr, 0x01, 0x02, step);
        left -= 1;
        c.mtc = left as! u16;
    }

    if c.mtc == 0 {
        if (c.ccr & DMA_CCR_CNT) != 0 {
            c.mar = c.bar;
            c.mtc = c.btc;
            c.ccr &= ~DMA_CCR_CNT;
            c.csr |= DMA_CSR_BTC;
            if (c.ccr & DMA_CCR_INT) != 0 {
                mmu.dmac.int_ch = 2;
                mmu.dmac.int_pending = true;
            }
        } else {
            dmac::finish(c);
            if (c.ccr & DMA_CCR_INT) != 0 {
                mmu.dmac.int_ch = 2;
                mmu.dmac.int_pending = true;
            }
        }
    }
}

// Channel 2: Mercury Unit PCM / general device transfer.
fn ch2_raise(mmu: M68kMMU&) {
    if (mmu.dmac.ch[2].ccr & DMA_CCR_INT) != 0 {
        mmu.dmac.int_ch = 3;
        mmu.dmac.int_pending = true;
    }
}

fn ch2_fail(mmu: M68kMMU&, err: u8) {
    let c .= mmu.dmac.ch[2];
    c.csr = (c.csr & ~DMA_CSR_ACT) | DMA_CSR_ERR;
    c.cer = err;
    c.ccr &= ~DMA_CCR_STR;
    ch2_raise(mmu);
}

fn ch2_on_zero(mmu: M68kMMU&) {
    let c .= mmu.dmac.ch[2];
    let chain = (c.ocr >> 2) & 3;
    if chain == 2 {
        // Array chain
        if c.btc > 0 {
            if !dmac::in_ram(c.bar, 6) {
                ch2_fail(mmu, 0x0A);
                return;
            }
            c.mar = dmac::readmem24_dword(c.bar) & 0x00FFFFFF;
            c.mtc = dmac::readmem24_word(c.bar + 4);
            c.bar = (c.bar + 6) & 0x00FFFFFF;
            c.btc -= 1;
            if c.mtc == 0 {
                dmac::finish(c);
                ch2_raise(mmu);
            }
            return;
        }
    } else if chain == 3 {
        // Linked array chain
        if c.bar != 0 {
            if !dmac::in_ram(c.bar, 10) {
                ch2_fail(mmu, 0x0A);
                return;
            }
            c.mar = dmac::readmem24_dword(c.bar) & 0x00FFFFFF;
            c.mtc = dmac::readmem24_word(c.bar + 4);
            c.bar = dmac::readmem24_dword(c.bar + 6) & 0x00FFFFFF;
            if c.mtc == 0 {
                dmac::finish(c);
                ch2_raise(mmu);
            }
            return;
        }
    } else if (c.ccr & DMA_CCR_CNT) != 0 {
        // Continue mode
        c.mar = c.bar;
        c.mtc = c.btc;
        c.ccr &= ~DMA_CCR_CNT;
        c.csr |= DMA_CSR_BTC;
        ch2_raise(mmu);
        return;
    }
    dmac::finish(c);
    ch2_raise(mmu);
}

fn exec_ch2(mmu: M68kMMU&) {
    let c .= mmu.dmac.ch[2];
    if !dmac::running(c) { return; }
    // External request mode on ch2 requires Mercury Unit to be present
    if (c.ocr & 3) == 2 && !mcry::enabled() { return; }
    if c.mtc == 0 {
        ch2_on_zero(mmu);
        if !dmac::running(c) || c.mtc == 0 { return; }
    }

    let mem_to_dev = (c.ocr & 0x80) == 0;
    let size = (c.ocr >> 4) & 3;
    let step: u32 = if size == 1 { 2 } else if size == 2 { 4 } else { 1 };
    let burst = (c.ocr & 3) == 2; // an external request may send more than one; auto-request steps 1 per CPU instruction
    // PCM goes at the rate the Mercury Unit plays it. A driver books the next
    // block while this one still runs.
    let paced = burst && mem_to_dev && (c.dar & 0x00FFFFF0) == 0x00ECC080;

    while c.mtc > 0 && dmac::running(c) {
        if paced && !mcry::take_dma_word() { break; }
        if step == 4 {
            if mem_to_dev {
                let v = mmu.read32(c.mar);
                mmu.write32(c.dar, v);
            } else {
                let v = mmu.read32(c.dar);
                mmu.write32(c.mar, v);
            }
        } else if step == 2 {
            if mem_to_dev {
                let v = mmu.read16(c.mar);
                mmu.write16(c.dar, v);
            } else {
                let v = mmu.read16(c.dar);
                mmu.write16(c.mar, v);
            }
        } else {
            if mem_to_dev {
                let v = mmu.read8(c.mar);
                mmu.write8(c.dar, v);
            } else {
                let v = mmu.read8(c.dar);
                mmu.write8(c.mar, v);
            }
        }

        bump(c.mar, c.scr, 0x04, 0x08, step);
        bump(c.dar, c.scr, 0x01, 0x02, step);
        c.mtc -= 1;
        if !burst { break; }
    }
    if c.mtc == 0 {
        ch2_on_zero(mmu);
    }
}

// Channel 3: ADPCM playback transfer.
fn adpcm_next_block(mmu: M68kMMU&) -> bool {
    let c .= mmu.dmac.ch[3];
    let chain = (c.ocr >> 2) & 3;
    if chain == 2 {
        if c.btc > 0 && dmac::in_ram(c.bar, 6) {
            c.mar = dmac::readmem24_dword(c.bar) & 0x00FFFFFF;
            c.mtc = dmac::readmem24_word(c.bar + 4);
            c.bar = (c.bar + 6) & 0x00FFFFFF;
            c.btc -= 1;
            return c.mtc > 0;
        }
    } else if chain == 3 {
        if c.bar != 0 && dmac::in_ram(c.bar, 10) {
            c.mar = dmac::readmem24_dword(c.bar) & 0x00FFFFFF;
            c.mtc = dmac::readmem24_word(c.bar + 4);
            c.bar = dmac::readmem24_dword(c.bar + 6) & 0x00FFFFFF;
            return c.mtc > 0;
        }
    } else if (c.ccr & DMA_CCR_CNT) != 0 {
        c.mar = c.bar;
        c.mtc = c.btc;
        c.ccr &= ~DMA_CCR_CNT;
        c.csr |= DMA_CSR_BTC;
        dmac::adpcm_raise(mmu.dmac);
        return c.mtc > 0;
    }
    return false;
}

// ADPCM の 1 バイトの転送で CPU が待つ時間 (68000 の 1/40 サイクル単位)。XEiJ 0.26.10.08 の 10 MHz で、
// 15.6 kHz と 7.8 kHz の再生中に RAM のループの回数が減った分から測った値 (1 バイトに 12.1 サイクル)。
// 68030 では mmu::take_dma_steal030 が 25 MHz のサイクルに直して払う。
let ADPCM_STEAL40: i32 = 484;

fn exec_adpcm(mmu: M68kMMU&) {
    let c .= mmu.dmac.ch[3];
    if !dmac::running(c) { return; }
    if c.mtc == 0 {
        if !adpcm_next_block(mmu) {
            dmac::finish(c);
            dmac::adpcm_raise(mmu.dmac);
            return;
        }
    }
    let val = mmu.read8(c.mar);
    mmu.adpcm.write(c.dar, val);
    mmu.dma_steal40 += ADPCM_STEAL40;
    bump(c.mar, c.scr, 0x04, 0x08, 1);
    bump(c.dar, c.scr, 0x01, 0x02, 1);
    c.mtc -= 1;
    if c.mtc == 0 {
        if !adpcm_next_block(mmu) {
            dmac::finish(c);
            dmac::adpcm_raise(mmu.dmac);
        }
    }
}
