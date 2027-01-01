// Sharp X68000 Video Compositor (CRTC + Video Controller + Cynthia Sprite/BG).
//
// Goose implementation rewritten from the X68000 hardware
// specifications (CRTC, VICON $E82000-$E82600, Cynthia $EB0000-$EBFFFF) (GPL-2.0-or-later).

import .m68k_mmu;

namespace ppu;

let ::LINE_PAD = 16;
let ::LINE_BUF_W = 1040;

let MAX_W: i32 = 768;
let MAX_H: i32 = 512;
let FB_PIXELS = 393216; // 768 * 512

struct X68kPPU {
    // Per-scanline layer buffers (ARGB8888; 0 = transparent)
    grp_line: u32[1024] = [0; 1024],
    grp_sp: u8[1024] = [0; 1024],      // special priority / translucent marker
    txt_line: u32[1024] = [0; 1024],
    sp_line: u32[1024] = [0; 1024],
    fb: u32[FB_PIXELS] = [0; FB_PIXELS],
    // The 512 palette entries ($E82000-$E823FF) as ARGB for pal_contrast, and the
    // raw words they came from. refresh_palette converts only the entries that
    // changed, instead of every entry on every line.
    pal_argb: u32[512] = [0; 512],
    pal_bytes: u8[1024] = [0; 1024],
    pal_contrast: i32 = -1,
    screen_w: i32 = 768,
    screen_h: i32 = 512,
    frame_ready: bool = false,
}

type ::X68kPPU = ppu::X68kPPU;

// ---- Color conversion (X68000 GGGGGRRRRRBBBBBI -> ARGB8888) ----

inline fn read_u16_be(buf: const u8[:], off: i64) -> u16 {
    let hi: u16 = buf[off];
    let lo: u16 = buf[off + 1];
    return (hi << 8) | lo;
}

inline fn x68k_color_to_argb(grbi: u16, contrast: u8) -> u32 {
    if grbi == 0 { return 0; }
    let g5: u32 = ((grbi >> 11) & 31);
    let r5: u32 = ((grbi >> 6) & 31);
    let b5: u32 = ((grbi >> 1) & 31);
    let i1: u32 = (grbi & 1);
    let c: u32 = (contrast & 15);
    let r6 = ((r5 << 1) | i1) * c / 15;
    let g6 = ((g5 << 1) | i1) * c / 15;
    let b6 = ((b5 << 1) | i1) * c / 15;
    let r8 = (r6 << 2) | (r6 >> 4);
    let g8 = (g6 << 2) | (g6 >> 4);
    let b8 = (b6 << 2) | (b6 >> 4);
    return 0xFF000000 | (r8 << 16) | (g8 << 8) | b8;
}

inline fn blend_half(a: u32, b: u32) -> u32 {
    let r = (((a >> 16) & 0xFF) + ((b >> 16) & 0xFF)) >> 1;
    let g = (((a >> 8) & 0xFF) + ((b >> 8) & 0xFF)) >> 1;
    let bl = ((a & 0xFF) + (b & 0xFF)) >> 1;
    return 0xFF000000 | (r << 16) | (g << 8) | bl;
}

inline fn crtc_u16(mmu: M68kMMU&, idx: i64) -> i32 {
    return (((mmu.crtc_regs[idx] as u32) << 8) | (mmu.crtc_regs[idx + 1])) as i32;
}

inline fn bg_u16(mmu: M68kMMU&, off: i64) -> i32 {
    return (((mmu.bgreg[off] as u32) << 8) | (mmu.bgreg[off + 1])) as i32;
}

// Bring pal_argb up to date with the palette RAM and the contrast. Each entry is
// x68k_color_to_argb of its word, as the renderers computed it per line before.
fn refresh_palette(ppu: X68kPPU&, mmu: M68kMMU&, contrast: u8) {
    let c = contrast as i32;
    // Most lines see the palette of the line before: one comparison of the 1 KB.
    if c == ppu.pal_contrast && mmu.pal == ppu.pal_bytes { return; }
    let all = c != ppu.pal_contrast;
    ppu.pal_contrast = c;
    for i in 512 {
        let raw = read_u16_be(mmu.pal[..], i * 2);
        if all || raw != read_u16_be(ppu.pal_bytes[..], i * 2) {
            ppu.pal_argb[i] = x68k_color_to_argb(raw, contrast);
        }
    }
    ppu.pal_bytes = mmu.pal;
}

// ---- Text VRAM scanline renderer ----

fn render_text_line(ppu: X68kPPU&, mmu: M68kMMU&, width: i32, sy: i32, contrast: u8) {
    let sx = crtc_u16(mmu, 0x14) & 1023;
    let ty = (sy + (crtc_u16(mmu, 0x16) & 1023)) & 1023;
    let row_off: i64 = (ty as i64) * 128;

    var pal_argb: u32[16] = [0; 16];
    for p in 16 { pal_argb[p] = ppu.pal_argb[256 + p]; }

    // The four plane bytes are read once for the (up to) 8 dots they hold.
    var x: i32 = 0;
    while x < width {
        let tx = (sx + x) & 1023;
        let byte_off = row_off + ((tx >> 3));
        let b0 = mmu.tvram[byte_off];
        let b1 = mmu.tvram[byte_off + 0x20000];
        let b2 = mmu.tvram[byte_off + 0x40000];
        let b3 = mmu.tvram[byte_off + 0x60000];
        var dots = 8 - (tx & 7);
        if dots > width - x { dots = width - x; }
        if (b0 | b1 | b2 | b3) == 0 {
            for _ in dots { ppu.txt_line[x] = 0; x += 1; }
            continue;
        }
        var bit_shift = (7 - (tx & 7)) as u8;
        for _ in dots {
            let p0 = (b0 >> bit_shift) & 1;
            let p1 = (b1 >> bit_shift) & 1;
            let p2 = (b2 >> bit_shift) & 1;
            let p3 = (b3 >> bit_shift) & 1;
            let idx = (p0 | (p1 << 1) | (p2 << 2) | (p3 << 3)) as i64;
            if idx != 0 {
                ppu.txt_line[x] = pal_argb[idx];
            } else {
                ppu.txt_line[x] = 0;
            }
            x += 1;
            bit_shift -= 1;
        }
    }
}

// ---- Graphic VRAM scanline renderer ----

fn render_graphic_line(ppu: X68kPPU&, mmu: M68kMMU&, width: i32, sy: i32, contrast: u8) {
    for x in width {
        ppu.grp_line[x] = 0;
        ppu.grp_sp[x] = 0;
    }

    let vc0 = mmu.vcreg[1]; // $E82401: bits 1..0 = color depth (0=16, 1=256, 3=65536)
    let vc2_lo = mmu.vcreg[0x201]; // $E82601: bits 0..3 = G0..G3 enable
    let hi_res_1024 = (mmu.crtc_regs[CRTC_R20_HI] & 0x04) != 0;
    let depth = vc0 & 3;

    // 65,536-color direct mode (512x512, 16-bit per pixel across 2 bytes)
    if depth == 3 {
        if (vc2_lo & 0x0F) == 0 { return; }
        let gx0 = crtc_u16(mmu, 0x18) & 511;
        let gy = (sy + (crtc_u16(mmu, 0x1A) & 511)) & 511;
        let row_off: i64 = (gy as i64) * 1024;
        for x in width {
            let gx = (gx0 + (x)) & 511;
            let off = row_off + (gx as i64) * 2;
            let lo = mmu.gvram[off];
            let hi = mmu.gvram[off + 1];
            let grbi: u16 = ((hi as u16) << 8) | (lo);
            if grbi != 0 {
                ppu.grp_line[x] = x68k_color_to_argb(grbi, contrast);
            }
        }
        return;
    }

    // Build 256-entry graphic palette cache
    var gpal: u32[256] = [0; 256];
    for i in 256 { gpal[i] = ppu.pal_argb[i]; }

    // 256-color mode (2 pages: page 0 = low byte, page 1 = high byte)
    if depth == 1 || depth == 2 {
        if (vc2_lo & 0x05) == 0 { return; }
        let pr_reg = mmu.vcreg[0x101]; // $E82501: graphic page priority
        let p0 = (pr_reg & 3) as i32;
        let p2 = ((pr_reg >> 4) & 3) as i32;
        let front: i32 = if p0 > p2 { 1 } else { 0 };
        let back: i32 = 1 - front;
        // Draw back page (slot 2 -> vc2_lo bit 2), then front page (slot 0 -> vc2_lo bit 0)
        for pass in 2 {
            let p_idx: i32 = if pass == 0 { back } else { front };
            let en_bit: u8 = if pass == 0 { 0x04 } else { 0x01 };
            if (vc2_lo & en_bit) == 0 { continue; }
            let sc_off: i64 = 0x18 + (p_idx as i64) * 8;
            let gx0 = crtc_u16(mmu, sc_off) & 511;
            let gy = (sy + (crtc_u16(mmu, sc_off + 2) & 511)) & 511;
            let row_off: i64 = (gy as i64) * 1024;
            for x in width {
                let gx = (gx0 + (x)) & 511;
                let off = row_off + (gx as i64) * 2 + (p_idx);
                let idx = mmu.gvram[off] as i64;
                if idx != 0 {
                    ppu.grp_line[x] = gpal[idx];
                }
            }
        }
        return;
    }

    // 16-color 1024x1024 single-page mode
    if hi_res_1024 {
        if (vc2_lo & 0x10) == 0 { return; }
        let gx0 = crtc_u16(mmu, 0x18) & 1023;
        let gy = (sy + (crtc_u16(mmu, 0x1A) & 1023)) & 1023;
        let qy = (gy >> 9) & 1;
        let row_off: i64 = ((gy & 511) as i64) * 1024;
        for x in width {
            let gx = (gx0 + (x)) & 1023;
            let qx = (gx >> 9) & 1;
            let page = qy * 2 + qx;
            let off = row_off + ((gx & 511) as i64) * 2 + ((page >> 1));
            let b = mmu.gvram[off];
            let idx = (if (page & 1) != 0 { (b >> 4) & 15 } else { b & 15 }) as i64;
            if idx != 0 {
                ppu.grp_line[x] = gpal[idx];
            }
        }
        return;
    }

    // 16-color 512x512 4-page mode: $E82501 holds pages[0..3] (slot 0 = front, slot 3 = back);
    // $E82601 bits 0..3 enable priority slots 0..3.
    if (vc2_lo & 0x0F) == 0 { return; }
    let gp_reg = mmu.vcreg[0x101];
    var pages: i32[4] = [0; 4];
    pages[0] = (gp_reg & 3);
    pages[1] = ((gp_reg >> 2) & 3);
    pages[2] = ((gp_reg >> 4) & 3);
    pages[3] = ((gp_reg >> 6) & 3);

    var place: i32 = 3;
    while place >= 0 {
        if (vc2_lo & ((1 as u8) << (place as u8))) != 0 {
            let page = pages[place];
            let sc_off: i64 = 0x18 + (page as i64) * 4;
            let gx0 = crtc_u16(mmu, sc_off) & 511;
            let gy = (sy + (crtc_u16(mmu, sc_off + 2) & 511)) & 511;
            let row_off: i64 = (gy as i64) * 1024;
            let byte_sel = (page >> 1) as i64;
            let hi_nib = (page & 1) != 0;
            for x in width {
                let gx = (gx0 + (x)) & 511;
                let b = mmu.gvram[row_off + (gx as i64) * 2 + byte_sel];
                let idx = (if hi_nib { (b >> 4) & 15 } else { b & 15 }) as i64;
                if idx != 0 {
                    ppu.grp_line[x] = gpal[idx];
                }
            }
        }
        place -= 1;
    }
}

// ---- Cynthia BG & Sprite scanline renderer ----

fn cynthia_scale(m: u8) -> u32 {
    let base: u32 = if (m & 4) != 0 { 2 } else { 1 };
    let sub: u32 = if (m & 0x10) != 0 { 1 } else { 0 };
    return base - sub;
}

fn cynthia_place(mmu: M68kMMU&, row: i32) -> i32, i32 {
    let bg_mode = mmu.bgreg[0x11];
    let bg_hdisp: i32 = mmu.bgreg[0x0D];
    let bg_vdisp: i32 = mmu.bgreg[0x0F];
    let crtc_mode = mmu.crtc_regs[CRTC_R20_LO];
    let own = cynthia_scale(bg_mode);
    let shown = cynthia_scale(crtc_mode);
    let late = bg_vdisp - (crtc_u16(mmu, 0x0C) & 1023);
    let crtc_v_lo: i32 = mmu.crtc_regs[0x0D];
    let v_adjust = if (bg_mode & 0x10) == 0 {
        (bg_vdisp >> (own as i32)) - (crtc_v_lo >> (shown as i32))
    } else {
        0
    };
    let late_adjust = if (bg_mode & 4) != 0 { late } else { late / 2 };
    let line = ((row << (own as i32)) >> (shown as i32)) - v_adjust - late_adjust;
    let right = (bg_hdisp - ((crtc_u16(mmu, 0x04) & 255) + 4)) * 8;
    return line, right;
}

fn render_bg_plane(ppu: X68kPPU&, mmu: M68kMMU&, plane: i32, width: i32, bg_line: i32, bg_right: i32, sp_pal: u32[256]&) {
    let ctrl = mmu.bgreg[0x09];
    let size16 = (mmu.bgreg[0x11] & 0x03) != 0;
    // Plane 0 enable = bit 0, Plane 1 enable = bit 3 (BG1 is unavailable in 16x16 mode)
    if plane == 0 && (ctrl & 0x01) == 0 { return; }
    if plane == 1 && ((ctrl & 0x08) == 0 || size16) { return; }

    let sc_x = bg_u16(mmu, (plane as i64) * 4) & 1023;
    let sc_y = bg_u16(mmu, (plane as i64) * 4 + 2) & 1023;

    // BG map area in $EB8000..$EBFFFF: Area 0 = $EBC000 (0x4000), Area 1 = $EBE000 (0x6000)
    let map_base: i64 = if plane == 0 {
        if (ctrl & 0x06) != 0 { 0x6000 } else { 0x4000 }
    } else {
        if (ctrl & 0x30) != 0 { 0x6000 } else { 0x4000 }
    };

    let py = bg_line + sc_y;
    if size16 {
        let tile_y = (py >> 4) & 63;
        let fine_y = py & 15;
        let row_base = map_base + (tile_y as i64) * 128;
        for x in width {
            let px = (x) - bg_right + sc_x;
            let tile_x = (px >> 4) & 63;
            let fine_x = px & 15;
            let entry = read_u16_be(mmu.bgram[..], row_base + (tile_x as i64) * 2);
            let code = (entry & 0xFF) as i64;
            let pal_bank = (((entry >> 8) & 15) as i64) * 16;
            let hflip = (entry & 0x4000) != 0;
            let vflip = (entry & 0x8000) != 0;
            let fx = if hflip { 15 - fine_x } else { fine_x };
            let fy = if vflip { 15 - fine_y } else { fine_y };
            let dot = mmu.bg_chr16[code * 256 + (fy as i64) * 16 + (fx)] as i64;
            if dot != 0 {
                ppu.sp_line[x] = sp_pal[pal_bank + dot];
            }
        }
    } else {
        let tile_y = (py >> 3) & 63;
        let fine_y = py & 7;
        let row_base = map_base + (tile_y as i64) * 128;
        for x in width {
            let px = (x) - bg_right + sc_x;
            let tile_x = (px >> 3) & 63;
            let fine_x = px & 7;
            let entry = read_u16_be(mmu.bgram[..], row_base + (tile_x as i64) * 2);
            let code = (entry & 0xFF) as i64;
            let pal_bank = (((entry >> 8) & 15) as i64) * 16;
            let hflip = (entry & 0x4000) != 0;
            let vflip = (entry & 0x8000) != 0;
            let fx = if hflip { 7 - fine_x } else { fine_x };
            let fy = if vflip { 7 - fine_y } else { fine_y };
            let dot = mmu.bg_chr8[code * 64 + (fy as i64) * 8 + (fx)] as i64;
            if dot != 0 {
                ppu.sp_line[x] = sp_pal[pal_bank + dot];
            }
        }
    }
}

fn render_sprites_pri(ppu: X68kPPU&, mmu: M68kMMU&, target_pri: i32, width: i32, bg_line: i32, bg_right: i32, sp_pal: u32[256]&) {
    // Draw from sprite 127 down to 0 so lower-numbered sprites appear in front
    var idx: i64 = 127;
    while idx >= 0 {
        let off = idx * 8;
        let pri = (mmu.sprite[off + 7] & 3) as i32;
        if pri == target_pri {
            let sx = ((read_u16_be(mmu.sprite[..], off) as i32) & 0x3FF) - 16 + bg_right;
            let sp_y = ((read_u16_be(mmu.sprite[..], off + 2) as i32) & 0x3FF) - 16;
            let dy = bg_line - sp_y;
            if dy >= 0 && dy < 16 {
                let attr = read_u16_be(mmu.sprite[..], off + 4);
                let code = (attr & 0xFF) as i64;
                let pal_bank = (((attr >> 8) & 15) as i64) * 16;
                let hflip = (attr & 0x4000) != 0;
                let vflip = (attr & 0x8000) != 0;
                let fy = if vflip { 15 - dy } else { dy };
                let row = code * 256 + (fy as i64) * 16;
                for dx in 16 {
                    let px = sx + (dx as i32);
                    if px >= 0 && px < width {
                        let fx = if hflip { 15 - (dx as i32) } else { dx as i32 };
                        let dot = mmu.bg_chr16[row + (fx)] as i64;
                        if dot != 0 {
                            ppu.sp_line[px] = sp_pal[pal_bank + dot];
                        }
                    }
                }
            }
        }
        idx -= 1;
    }
}

fn render_sprite_bg_line(ppu: X68kPPU&, mmu: M68kMMU&, width: i32, sy: i32, contrast: u8) {
    for x in width { ppu.sp_line[x] = 0; }
    // Cynthia master display enable: $EB0808 bit 1 (word bit 9) == 1 and $EB0811 bit 1 == 0
    if (mmu.bgreg[0x08] & 0x02) == 0 || (mmu.bgreg[0x11] & 0x02) != 0 {
        return;
    }

    var sp_pal: u32[256] = [0; 256];
    for i in 256 { sp_pal[i] = ppu.pal_argb[256 + i]; }

    let bg_line, bg_right = cynthia_place(mmu, sy);
    // Priority order: SP pri 1 -> BG1 -> SP pri 2 -> BG0 -> SP pri 3
    render_sprites_pri(ppu, mmu, 1, width, bg_line, bg_right, sp_pal);
    render_bg_plane(ppu, mmu, 1, width, bg_line, bg_right, sp_pal);
    render_sprites_pri(ppu, mmu, 2, width, bg_line, bg_right, sp_pal);
    render_bg_plane(ppu, mmu, 0, width, bg_line, bg_right, sp_pal);
    render_sprites_pri(ppu, mmu, 3, width, bg_line, bg_right, sp_pal);
}

// ---- Public PPU API ----

fn apply_screen(ppu: X68kPPU&, mmu: M68kMMU&) {
    let h_start = crtc_u16(mmu, 0x04) & 255;
    let h_end = crtc_u16(mmu, 0x06) & 255;
    var w = (h_end - h_start) * 8;
    if w < 256 || w > MAX_W { w = 768; }

    let v_start = crtc_u16(mmu, 0x0C) & 1023;
    let v_end = crtc_u16(mmu, 0x0E) & 1023;
    var h = v_end - v_start;
    let r20 = mmu.crtc_regs[CRTC_R20_LO];
    if (r20 & 0x10) != 0 && (r20 & 0x0C) == 0 {
        h /= 2;
    }
    if h < 128 || h > MAX_H { h = 512; }

    ppu.screen_w = w;
    ppu.screen_h = h;
}

fn begin_frame(ppu: X68kPPU&, mmu: M68kMMU&) {
    apply_screen(ppu, mmu);
    ppu.frame_ready = true;
}

fn clear(ppu: X68kPPU&, argb: u32) {
    let n = (ppu.screen_w as i64) * (ppu.screen_h);
    let lim = if n > FB_PIXELS { FB_PIXELS } else { n };
    for i in lim {
        ppu.fb[i] = argb;
    }
}

fn draw_line(ppu: X68kPPU&, mmu: M68kMMU&, sy: i32) {
    if sy < 0 || sy >= ppu.screen_h { return; }
    let width = ppu.screen_w;
    if width <= 0 || width > MAX_W { return; }

    let contrast = mmu.sysport_contrast & 15;
    let vc2_lo = mmu.vcreg[0x201];
    let text_on = (vc2_lo & 0x20) != 0;
    let sp_on = (vc2_lo & 0x40) != 0;
    let grp_on = (vc2_lo & 0x1F) != 0;
    refresh_palette(ppu, mmu, contrast);

    if grp_on {
        render_graphic_line(ppu, mmu, width, sy, contrast);
    } else {
        for x in width { ppu.grp_line[x] = 0; }
    }
    if text_on {
        render_text_line(ppu, mmu, width, sy, contrast);
    } else {
        for x in width { ppu.txt_line[x] = 0; }
    }
    if sp_on {
        render_sprite_bg_line(ppu, mmu, width, sy, contrast);
    } else {
        for x in width { ppu.sp_line[x] = 0; }
    }

    // Layer priority from $E82500: bits 5..4 = SP, bits 3..2 = TX, bits 1..0 = GR (0 = front, 2 = back)
    let pri_reg = mmu.vcreg[0x100];
    let p_sp = ((pri_reg >> 4) & 3) as i32;
    let p_tx = ((pri_reg >> 2) & 3) as i32;
    let p_gr = (pri_reg & 3) as i32;

    let bg_color = ppu.pal_argb[256] | 0xFF000000;
    let dst_row: i64 = (sy as i64) * (width);

    // Paint back-to-front (priority 3 down to 0; at one priority GR, then TX, then SP).
    // The order is the same on the whole line, so it is worked out once here.
    var order: i32[3] = [0; 3];
    var n: i64 = 0;
    var pr: i32 = 3;
    while pr >= 0 {
        if p_gr == pr { order[n] = 0; n += 1; }
        if p_tx == pr { order[n] = 1; n += 1; }
        if p_sp == pr { order[n] = 2; n += 1; }
        pr -= 1;
    }
    let l0 = order[0] as i64;
    let l1 = order[1] as i64;
    let l2 = order[2] as i64;
    for x in width {
        var layer: u32[3] = [ppu.grp_line[x], ppu.txt_line[x], ppu.sp_line[x]];
        var pix: u32 = bg_color;
        if layer[l0] != 0 { pix = layer[l0]; }
        if layer[l1] != 0 { pix = layer[l1]; }
        if layer[l2] != 0 { pix = layer[l2]; }
        ppu.fb[dst_row + x] = pix;
    }
}
