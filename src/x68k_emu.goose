// エミュレータ本体: 機械の構造体、リセット、フレームの進行

import .x68k_bridge;
import .m68k_types;
import .m68k_cpu;
import .m68k_mmu;
import .m68k_exec;
import .x68k_mfp;
import .x68k_ppu;
import .x68k_fdc;
import .x68k_dmac;
import .x68k_dma_bus;
import .x68k_sasi;
import .x68k_disk;
import .x68k_adpcm;
import .x68k_opm;
import .x68k_output;
import .x68k_ram;
import .x68k_rom;
import .x68k_session_types;
import .x68k_break;
import .x68k_sylvia;
import .x68k_olivia;
import .x68k_mercury;
import .m30_cpu;
import .m30_ops;
import .m30_tables;
import .m30_mmu;
import .m30_bus;
import .m60_ops;
import .m60_tables;
namespace emu;

// X68030 (--cpu 68030): CPU は 68030 (m30_cpu)、ROM と機器は X68030 のもの。
var ::g_machine030: bool = false;
// --cpu 68040: X68030 の機械で CPU を 68040 (FPU 付き) にする。システムポートは X68030 のまま ($DC)。
var ::g_mpu040: bool = false;
// --cpu 68060: X68030 の機械で CPU を 68060 (FPU なし、MMU なし) にする。g_mpu040 も立つ。
var ::g_mpu060: bool = false;
// --cpu 060turbo: 68060 に FPU と MMU を使い、ローカルメモリ ($10000000) と iplrom60.dat を載せる。g_mpu060 も立つ。
var ::g_turbo060: bool = false;

// 今の機械の CPU の種類 (m30::select_model の番号): 0 は 68030 (と 68000 の機械)、1 は 68040、2 は 68060、3 は 060turbo。
fn ::cpu_model() -> i32 {
    return if !g_machine030 { 0 } else if g_turbo060 { 3 } else if g_mpu060 { 2 } else if g_mpu040 { 1 } else { 0 };
}


struct X68kEmulator {
    session: X68kSession = X68kSession {},
    binding_epoch: u64 = 0,
    cpu: M68kCPU = M68kCPU {},   // 68000。X68030 のときは cpu30 の写し (デバッガが見る)
    cpu30: Cpu30 = Cpu30 {},     // X68030 の 68030
    mmu: M68kMMU = M68kMMU {},
    ppu: X68kPPU = X68kPPU {},
    total_frames: i64 = 0,
    total_cycles: i64 = 0,
    is_paused: bool = false,
    clock_mhz: i32 = 10,
    clk_used: i32 = 0,
    // ブレークポイント (表は x68k_break)。break_stop のときだけ止まる (arcl_run の until_break、先読み)。
    break_stop: bool = false,
    hit_break: bool = false,      // 止まった。当たったものは g_break_hit
    break_skip: bool = false,     // 実行のブレークポイントで止まった命令から続けるので、そこでは 1 回だけ見ない
    break_skip_pc: u32 = 0,
    // フレームの途中で止まったときの続き。次の run_frame はここから進める。
    mid_frame: bool = false,
    mf_vline: i32 = 0,
    mf_clk_count: i32 = 0,
    mf_line_started: bool = false,
    mf_clk_total: i32 = 0,
    mf_vline_total: i32 = 0,
    mf_frame_len10: i32 = 0,
    mf_is_31k: bool = false,
    // 直前のフレームで作った音 (右、左の順に交互)。ホストへは session が渡す
    audio: i16[AUDIO_FRAME_MAX * 2] = [0; AUDIO_FRAME_MAX * 2],
    audio_samples: i32 = 0,
}
type ::X68kEmulator = emu::X68kEmulator;

fn bind(emu: X68kEmulator&) -> bool {
    let epoch = c_machine_bind(g_x68k_ram[..], g_iplrom[..], g_cgrom[..], g_sram[..], emu.ppu.fb[..], g_ram_limit);
    if epoch == 0 { return false; }
    emu.binding_epoch = epoch;
    return true;
}

fn active(emu: X68kEmulator&) -> bool {
    return emu.binding_epoch != 0 && emu.binding_epoch == c_machine_epoch();
}

fn init(emu: X68kEmulator&) {
    m30::select_model(cpu_model());
    emu.session = X68kSession {};
    assert(emu.bind());
    emu.mmu.fm.power_on();
    emu.reset();
    emu.is_paused = false;
}

fn reset(emu: X68kEmulator&) {
    assert(emu.active());
    // 機械のリセットは資源を確保せず、ファイルを読み直さず、ビューも結び直さない。
    emu.cpu = M68kCPU {};
    emu.mmu.init();
    syl::reset();
    n3d::reset();
    mcry::power_on();
    x68k_sram_set_write_enable(0);
    c_machine_reset_devices();
    emu.mmu.fm.machine_reset();
    disk::machine_reset();
    emu.ppu.screen_w = 768;
    emu.ppu.screen_h = 512;
    emu.ppu.clear(0xFF000000);
    emu.ppu.frame_ready = false;
    emu.present();

    // リセット時の初期 SSP と PC を IPLROM (0x00FF0000) から取得
    let ssp = emu.mmu.read32(0x00FF0000);
    let pc = emu.mmu.read32(0x00FF0004);

    emu.cpu.ssp = ssp;
    emu.cpu.a[REG_A7] = ssp;
    emu.cpu.pc = pc;
    emu.cpu.sr = 0x2700;
    emu.cpu.halted = false;
    emu.mmu.sasi.reset();
    if g_machine030 { emu.reset030(); }

    emu.total_frames = 0;
    emu.total_cycles = 0;
    emu.clk_used = 0;
    emu.clock_mhz = c_get_cpu_mhz();
    emu.hit_break = false;
    emu.break_skip = false;
    emu.mid_frame = false;
    emu.is_paused = true;
    emu.session.keys = [false; 128];
    emu.session.speed_live = false;
    emu.session.speed_have = false;
}

// X68030 のリセット。arcl と同じく、IPL ROM の $FF0000 のベクタを使い、そこが ROM の外を指していれば
// $FC0000 (ROM30)、$FE0000 の順にベクタを探す。VBR は 0、TVRAM は閉じ、リセット直後の重ね合わせはない。
fn reset030(emu: X68kEmulator&) {
    emu.cpu30 = Cpu30 {};
    m30::g_pm = m30::Pmmu30 {};
    m30::reset60(emu.cpu30);   // 68060 のレジスタ (PCR など)。ほかの CPU では使わない
    m30::bus_clear_fault(emu.mmu);
    emu.mmu.reset_overlay = false;
    emu.mmu.sysport_cputype = 0xDC; // 68030、25 MHz
    emu.mmu.machine030 = true;
    emu.mmu.fdc.force_ready = true; // arcl の X68030 のリセットと同じ
    m30::rom30_on_reset();
    var sp = emu.mmu.read32(0x00FF0000);
    var pc = emu.mmu.read32(0x00FF0004);
    for base in [0x00FC0000 as u32, 0x00FE0000] {
        if (pc & 0xFFFFFF) >= 0xFC0000 { break; }
        let sp2 = m30::bus_r32(emu.mmu, base);
        let pc2 = m30::bus_r32(emu.mmu, base + 4);
        if (pc2 & 0xFFFFFF) >= 0xFC0000 { sp = sp2; pc = pc2; }
    }
    let c .= emu.cpu30;
    c.sr = 0x2700;
    c.a[7] = sp;
    c.pc = pc;
    emu.sync_view();
}

// 68030 のレジスタをデバッガが見る 68000 の形 (emu.cpu) へ写す。
fn sync_view(emu: X68kEmulator&) {
    guard g_machine030 else { return; }
    let c .= emu.cpu30;
    let v .= emu.cpu;
    v.d = c.d;
    v.a = c.a;
    v.pc = c.pc;
    v.sr = (c.sr & 0xFFFF) as! u16;
    v.usp = m30::usp(c);
    v.ssp = if (c.sr & M30_SR_M) != 0 { m30::msp(c) } else { m30::isp(c) };
    v.halted = c.halted || c.stopped;
}

// デバッガが emu.cpu に書いたレジスタを 68030 へ戻す。SR の M と T0 は 68030 の値を残す。
fn commit_view(emu: X68kEmulator&) {
    guard g_machine030 else { return; }
    let c .= emu.cpu30;
    let v .= emu.cpu;
    var ns = (v.sr as u32) & 0xA71F;
    if (ns & M30_SR_S) != 0 { ns |= c.sr & 0x5000; }
    c.d = v.d;
    c.a = v.a;
    c.pc = v.pc;
    c.sr = ns;
    if (ns & M30_SR_S) != 0 { c.sp[0] = v.usp; }
    else { c.sp[if (ns & M30_SR_M) != 0 { 2 } else { 1 }] = v.ssp; }
}

// 今の PC (68030 なら cpu30 のもの)。
fn pc_now(emu: X68kEmulator&) -> u32 {
    return if g_machine030 { emu.cpu30.pc } else { emu.cpu.pc };
}

fn int_mask_now(emu: X68kEmulator&) -> i32 {
    if g_machine030 { return ((emu.cpu30.sr >> 8) & 7) as! i32; }
    return emu.cpu.int_mask();
}

// 割り込みを受け付ける。68030 は例外の処理にかかったサイクルを返す (68000 は 0)。
fn cpu_interrupt(emu: X68kEmulator&, level: i32, vector: i32) -> i32 {
    if g_machine030 { return m30::interrupt(emu.cpu30, emu.mmu, level, vector); }
    m68k::interrupt(emu.cpu, emu.mmu, level, vector);
    return 0;
}

// デバッガ用の読み出し (X68030 では ROM30 と拡張 RAM も見える)。
fn peek8(emu: X68kEmulator&, addr: u32) -> u8 {
    if g_machine030 { return m30::peek8(emu.mmu, addr); }
    return emu.mmu.peek8(addr);
}

// デバッガ用の書き込み (X68030 では拡張 RAM にも書ける)。
fn poke8(emu: X68kEmulator&, addr: u32, val: u8) {
    if g_machine030 { m30::poke8(emu.mmu, addr, val); return; }
    emu.mmu.write8(addr, val);
}

// 1命令ステップ実行
fn step(emu: X68kEmulator&) -> i32 {
    assert(emu.active());
    emu.commit_view();
    let cycles = emu.step_core();
    emu.sync_view();
    return cycles;
}

// 結び付けの確認はフレームのループで 1 回だけ行い、この命令ごとの経路ではしない。
fn step_core(emu: X68kEmulator&) -> i32 {
    // DMA の ch1 (SASI) と ch2 は、動作中 (CSR の ACT) のときだけ進める。どちらも止まっていれば
    // 何もしないので、1 命令ごとの呼び出しを省く。
    if ((emu.mmu.dmac.ch[1].csr | emu.mmu.dmac.ch[2].csr) & 0x08) != 0 {
        dmabus::pump_sasi(emu.mmu);
        dmabus::exec_ch2(emu.mmu);
    }
    var cycles: i32 = 0;
    if g_machine030 {
        let stolen = mmu::take_dma_steal030(emu.mmu);
        emu.mmu.inst_pc = emu.cpu30.pc;
        cycles = m30::step(emu.cpu30, emu.mmu) + stolen;
    } else {
        mmu::pay_dma_steal(emu.mmu);
        cycles = m68k::step(emu.cpu, emu.mmu);
    }
    emu.advance_clock(cycles);
    // 68060 は例外の処理の最初の命令が終わるまで割り込みを受けない (ほかの CPU では常に受けられる)
    if interrupt_waiting(emu) && (!m30::g_m60 || m30::irq_ok60()) {
        let extra = take_interrupt(emu);
        if extra > 0 {
            emu.advance_clock(extra);
            cycles += extra;
        }
    }
    return cycles;
}

// CPU が使ったサイクルだけ時間を進める。
fn advance_clock(emu: X68kEmulator&, cycles: i32) {
    emu.total_cycles += cycles;
    emu.mmu.mfp.line_cycles += cycles;

    // MFP タイマ進行 (CPUクロックに関わらず実時間4MHz基準で進める: px68k WinX68k_Exec 準拠)
    let mhz = if emu.clock_mhz > 0 { emu.clock_mhz } else { 10 };
    emu.clk_used += cycles * 10;
    // The sum is never negative and fits 32 bits: an unsigned 32-bit division
    // gives the same quotient and costs the host less than the 64-bit one that
    // a signed i32 division compiled to (this runs once per instruction).
    let usedclk = if emu.clk_used >= 0 && mhz > 0 { ((emu.clk_used as u32) / (mhz as u32)) as i32 } else { emu.clk_used / mhz };
    emu.clk_used -= usedclk * mhz;
    if usedclk > 0 {
        emu.mmu.mfp.step_timers(usedclk);
        emu.mmu.rtc.now += usedclk; // 0.1 us
        mcry::dma_clock(usedclk);
    }
}

// 割り込みの要求がどこかに出ているか。ほとんどの命令ではどれも出ていないので、
// 下の take_interrupt の個々の判定を省ける。
fn interrupt_waiting(emu: X68kEmulator&) -> bool {
    return emu.mmu.mfp.has_pending_int() || emu.mmu.dmac.int_pending || emu.mmu.dmac.adpcm_vec >= 0
        || (emu.mmu.ioc_int_stat & 0x80) != 0 || emu.mmu.sasi_irq || g_disk.media_pending || emu.mmu.scc.irq
        || mcry::g_mcry.fm.irq // Mercury Unit がないときは立たない
        || emu.mmu.spc.irq_pending; // X68030 の内蔵 SCSI
}

// 要求の出ている割り込みを、CPU のマスクが許せば受け付ける。
fn take_interrupt(emu: X68kEmulator&) -> i32 {
    var used: i32 = 0;
    // MFP 割り込みチェック (Level 6)
    if emu.mmu.mfp.has_pending_int() {
        if emu.int_mask_now() < 6 {
            let vect = emu.mmu.mfp.ack_interrupt();
            if vect >= 0 {
                used += emu.cpu_interrupt(6, vect);
            }
        }
    }

    // SCC (マウス) 割り込み (Level 5)
    if emu.mmu.scc.irq && emu.int_mask_now() < SCC_IRQ_LEVEL {
        let vect = emu.mmu.scc.ack();
        if vect >= 0 { used += emu.cpu_interrupt(SCC_IRQ_LEVEL, vect); }
    }

    // Mercury Unit の FM 音源 (Level 4)。ベクタは $ECC0B1 に書かれた値
    if mcry::irq_pending() && emu.int_mask_now() < mcry::IRQ_LEVEL {
        let vect = mcry::ack_irq();
        used += emu.cpu_interrupt(mcry::IRQ_LEVEL, vect);
    }

    // DMAC 割り込み (Level 3)。ch0–2 が先で、なければ ch3 (ADPCM)。
    var dma_vec = emu.mmu.dmac.peek_irq();
    var goose_dma = dma_vec >= 0;
    if !goose_dma {
        dma_vec = emu.mmu.dmac.adpcm_vec;
    }
    if dma_vec >= 0 {
        if emu.int_mask_now() < 3 {
            if goose_dma { emu.mmu.dmac.ack_irq(); } else { emu.mmu.dmac.adpcm_vec = -1; }
            used += emu.cpu_interrupt(3, dma_vec);
        }
    }

    // IOC 割り込みチェック (Level 1)。FDC は bit7 かつ bit2、ベクタはそのまま。
    var took_level1 = false;
    if (emu.mmu.ioc_int_stat & 0x80) != 0 && (emu.mmu.ioc_int_stat & 0x04) != 0 {
        if emu.int_mask_now() < 1 {
            let vect: i32 = emu.mmu.ioc_int_vect;
            emu.mmu.ioc_int_stat &= 0x7F;
            if vect > 0 {
                used += emu.cpu_interrupt(1, vect);
                took_level1 = true;
            }
        }
    }
    // SASI。px68k はステータス相に入ったアクセスで bit4 を立て、許可 bit3 のときベクタは +2。
    if !took_level1 && emu.mmu.sasi_irq && (emu.mmu.ioc_int_stat & 8) != 0 {
        if emu.int_mask_now() < 1 {
            emu.mmu.sasi_irq = false;
            let vect = (emu.mmu.ioc_int_vect as i32) + 2;
            used += emu.cpu_interrupt(1, vect);
            took_level1 = true;
        }
    }
    // FDD 挿抜。px68k は bit1 が立っているときだけ要求し、ベクタは +1。
    if !took_level1 && g_disk.media_pending {
        if emu.int_mask_now() < 1 {
            g_disk.media_pending = false;
            let vect = (emu.mmu.ioc_int_vect as i32) + 1;
            used += emu.cpu_interrupt(1, vect);
            took_level1 = true;
        }
    }
    // X68030 の内蔵 SCSI (SPC)。レベル 1、ベクタは $6C 固定。
    if !took_level1 && emu.mmu.spc.irq_pending && emu.int_mask_now() < SPC_IRQ_LEVEL {
        emu.mmu.spc.irq_pending = false;
        used += emu.cpu_interrupt(SPC_IRQ_LEVEL, SPC_IRQ_VECTOR);
    }
    return used;
}

// 1 フレームのライン数: R04 + 1。
fn frame_lines(mmu: M68kMMU&) -> i32 {
    let v = (mmu.crtc_word(CRTC_VTOTAL) & 1023) + 1;
    return if v > 1 { v } else { 568 };
}

// CRTC から求めた 1 フレームの長さ (0.1 us = 10 MHz のクロック単位、XEiJ と同じ求め方): HRL ($E8E007 bit 1) と
// R20 (bit 4 は高解像度、bit 1-0 は水平) が選ぶ発振器と分周比に、8 ドット、R00 + 1 桁、
// R04 + 1 ラインを掛ける。
fn frame_cycles10(mmu: M68kMMU&) -> i64 {
    let oscs: i64[3] = [38863632, 69551900, 50349800];
    let osc_of: i32[16] = [0, 0, 0, 0, 1, 1, 1, 2, 0, 0, 0, 0, 1, 1, 1, 2];
    let div_of: i64[16] = [8, 4, 8, 8, 6, 3, 2, 2, 8, 4, 8, 8, 8, 4, 2, 2];
    let r20: i32 = mmu.crtc_regs[CRTC_R20_LO];
    let hrl: i32 = (mmu.sysport_keyctrl >> 1) & 1;
    let k = (hrl << 3) | ((r20 >> 2) & 4) | (r20 & 3);
    let columns = (mmu.crtc_regs[CRTC_R00_LO] as i64) + 1;
    let lines: i64 = frame_lines(mmu);
    if columns < 2 { return if (r20 & 0x10) != 0 { 180310 } else { 162707 }; }
    return 8 * div_of[k] * columns * lines * 10000000 / oscs[osc_of[k]];
}

// CRTC が決める 1 秒あたりのフレーム数 (四捨五入)。768x512 の 31 kHz で 55、15 kHz で 61。
fn nominal_fps(mmu: M68kMMU&) -> i32 {
    let cycles = frame_cycles10(mmu);
    return ((10000000 + cycles / 2) / cycles) as i32;
}

// 走査線の始まり (水平同期の立ち上がり)。この時点の CRTC の設定で割り込みを起こす。
// ゲームはフレームの途中でラスタ割り込みのラインを書き換えるので、px68k と同じく毎ライン読む。
fn line_start(emu: X68kEmulator&, vline: i32, vline_total: i32) {
    let mfp .= emu.mmu.mfp;
    let crtc_vstart = emu.mmu.crtc_word(CRTC_VSTART) & 1023;
    let crtc_vend = emu.mmu.crtc_word(CRTC_VEND) & 1023;
    let crtc_intline = emu.mmu.crtc_word(CRTC_RASTER) & 1023;
    mfp.crtc_intline = crtc_intline;
    mfp.cur_vline = vline;
    mfp.line_cycles = 0;
    mfp.in_vdisp = (vline >= crtc_vstart && vline < crtc_vend);

    // HSYNC 割り込み & Timer B HSYNC イベントカウント
    mfp.trigger_int(MFP_IRQ_HSYNC);
    mfp.timer_b_hsync();

    // CRTC ラスタ割り込み (IERA bit 1 / AER bit 6 == 0)
    if (mfp.regs[MFP_AER] & 0x40) == 0 && vline == crtc_intline {
        mfp.trigger_int(MFP_IRQ_RASTER);
    }

    // V-DISP 割り込み (AER bit 4)。立ち上がりなら表示の始まり、立ち下がりなら表示の終わりで起こす。
    let vdisp_line = if (mfp.regs[MFP_AER] & 0x10) != 0 { crtc_vstart }
        else if crtc_vend >= vline_total { crtc_vend - vline_total }
        else { vline_total - 1 };
    if vline == vdisp_line { mfp.trigger_int(MFP_IRQ_VDISP); }
}

// 表示期間の走査線 1 本を描く。px68k WinDraw_DrawLine と同じく、ラインの終わりのレジスタで描く。
fn draw_scanline(emu: X68kEmulator&, vline: i32, crtc_vstart: i32) {
    let mode29 = emu.mmu.crtc_regs[CRTC_R20_LO];
    let vstep: i32 = if (mode29 & 0x14) == 0x10 { 1 } else if (mode29 & 0x14) == 0x04 { 4 } else { 2 };
    let sy = ((vline - crtc_vstart) * vstep) / 2;
    if vstep == 1 {
        // 走査線 2 本で画面の 1 行
        if (vline & 1) != 0 { emu.ppu.draw_line(emu.mmu, sy); }
    } else if vstep == 4 {
        // 走査線 1 本で画面の 2 行
        emu.ppu.draw_line(emu.mmu, sy);
        emu.ppu.draw_line(emu.mmu, sy + 1);
    } else {
        emu.ppu.draw_line(emu.mmu, sy);
    }
}

// 走査線の終わり。CPU がこのラインで書いた設定を使う。
fn line_end(emu: X68kEmulator&, vline: i32, vline_total: i32, clk_line: i32) {
    let crtc_vstart = emu.mmu.crtc_word(CRTC_VSTART) & 1023;
    let crtc_vend = emu.mmu.crtc_word(CRTC_VEND) & 1023;
    let crtc_intline = emu.mmu.crtc_word(CRTC_RASTER) & 1023;
    emu.mmu.mfp.crtc_intline = crtc_intline;
    emu.mmu.mfp.timer_a(vline, crtc_vstart, crtc_vend, vline_total);
    if (emu.mmu.mfp.regs[MFP_AER] & 0x40) != 0 && vline == crtc_intline {
        emu.mmu.mfp.trigger_int(MFP_IRQ_RASTER);
    }

    // 音源を 1 ライン分進める。ADPCM は、たまっているデータが尽きる頃合いで DMA に次を運ばせる。
    for _ in emu.mmu.adpcm.pre_update(clk_line) { dmabus::exec_adpcm(emu.mmu); }
    emu.mmu.fm.count2(clk_line as u32);
    mcry::timer(clk_line as u32);
    if emu.mmu.fm.irq {
        emu.mmu.fm.irq = false;
        emu.mmu.mfp.trigger_int(MFP_IRQ_OPM);
    }

    if vline >= crtc_vstart && vline < crtc_vend { draw_scanline(emu, vline, crtc_vstart); }
    emu.mmu.mfp.key_scanline(vline_total);
    emu.mmu.scc.scanline(vline_total);
}

// CRTC の高速クリア。指示のあったフレームの終わりに GVRAM を消し、数フレーム後にビットを落とす。
fn fast_clear(emu: X68kEmulator&, is_31k: bool) {
    if (emu.mmu.crtc_mode & 2) == 0 { return; }
    if emu.mmu.crtc_fast_clr > 0 {
        emu.mmu.crtc_fast_clr--;
        if emu.mmu.crtc_fast_clr == 0 {
            emu.mmu.crtc_mode &= 0xFD;
        }
    } else {
        // 確認メモ: ビットが立っているとき 1、落ちているとき 2。入れ替えない。
        emu.mmu.crtc_fast_clr = if is_31k { 1 } else { 2 };
        let sx = (emu.mmu.crtc_word(CRTC_GRP_X) & 511) as u32;
        let sy = (emu.mmu.crtc_word(CRTC_GRP_Y) & 511) as u32;
        emu.mmu.gvram_fast_clear(emu.mmu.crtc_regs[CRTC_R21_LO], emu.mmu.crtc_regs[CRTC_R20_LO], sx, sy);
    }
}

let ::AUDIO_FRAME_MAX = 2048; // 1 フレームに作るサンプル数の上限

// このフレームで合成する音のサンプル数 (44.1 kHz)。31 kHz の画面は 55.46 Hz、15 kHz の画面は 61.46 Hz。
// 端数を持ち越すので、フレームごとに 1 サンプル違うことがある。
fn frame_samples(total_frames: i64, is_31k: bool) -> i32 {
    let rate: i64 = if is_31k { 5546 } else { 6146 };
    return (((total_frames + 1) * 4410000) / rate - (total_frames * 4410000) / rate) as i32;
}

// 1 フレームぶんの音を作って emu.audio に置く。ADPCM を取り出して、その上に OPM を足し込む。
fn mix_audio(emu: X68kEmulator&, samples: i32) {
    emu.audio_samples = 0;
    if samples <= 0 { return; }
    let buf .= emu.audio;
    let count = min(samples, AUDIO_FRAME_MAX);
    for i in count {
        // データが尽きていて、続きのブロックが予約されていなければ、DMA に運ばせる
        if emu.mmu.adpcm.empty() && (emu.mmu.dmac.ch[3].ccr & 0x40) == 0 { dmabus::exec_adpcm(emu.mmu); }
        let r, l = emu.mmu.adpcm.next_sample();
        buf[i * 2] = r;
        buf[i * 2 + 1] = l;
    }
    emu.mmu.adpcm.note_backlog();
    emu.mmu.fm.mix(buf[..count * 2]);
    if mcry::enabled() {
        // Mercury Unit: FM 音源を足し、PCM を 1 サンプルずつ足す。PCM の DMA は CPU の時間で進む
        mcry::mix_fm(buf[..count * 2]);
        for i in count {
            mcry::pcm_add(buf[..count * 2], i);
        }
    }
    emu.audio_samples = count;
}

// 本体の画面と音をホスト (ウィンドウ、音声出力、スクリーンショット) へ渡す。
// run_frame はホストに触らないので、写しの機械を別スレッドで進めても本体に影響しない。
fn present(emu: X68kEmulator&) {
    c_set_screen_mode(emu.ppu.screen_w, emu.ppu.screen_h);
    if emu.audio_samples > 0 {
        let frame = emu.audio[..emu.audio_samples * 2];
        output::capture_push(frame);
        c_audio_output(frame);
    }
    emu.audio_samples = 0;
}

// 1 フレーム分進める (px68k WinX68k_Exec と同じ走査線単位の進め方)。
// ホストの状態には触らない (画面の大きさ、フレームバッファ、音は emu の中に置くだけ)。
// emu.break_stop のときにブレークポイントに当たったら、フレームの途中でも hit_break を立てて戻る。
// そのときは走査線と使ったクロックを emu に残し、次の呼び出しはフレームの続きから進める。
fn run_frame(emu: X68kEmulator&) {
    assert(emu.active());
    emu.commit_view();
    emu.run_frame_core();
    emu.sync_view();
}

fn run_frame_core(emu: X68kEmulator&) {
    emu.hit_break = false;
    if !emu.mid_frame {
        // bit4 が立っているのは 31kHz（px68k VID_MODE = MODE_HIGH）。サイクル予算の数値はそのまま。
        emu.mf_is_31k = (emu.mmu.crtc_regs[CRTC_R20_LO] & 0x10) != 0;
        // 1 フレームの長さ (0.1 us 単位 = 10 MHz のクロック数)
        emu.mf_frame_len10 = frame_cycles10(emu.mmu) as i32;
        let mhz = if emu.clock_mhz > 0 { emu.clock_mhz } else { 10 };
        emu.mf_clk_total = (emu.mf_frame_len10 * mhz) / 10;
        emu.mf_vline_total = frame_lines(emu.mmu);

        let hsync_clk = emu.mf_clk_total / emu.mf_vline_total;
        let htotal = if emu.mmu.crtc_regs[CRTC_R00_LO] > 0 { emu.mmu.crtc_regs[CRTC_R00_LO] as i32 } else { 137 };
        // GPIP7 は水平同期パルスの間だけ high (XEiJ): R00 + 1 桁のうち R01 + 1 桁。
        emu.mmu.mfp.hsync_clk = hsync_clk;
        emu.mmu.mfp.hsync_start = (((emu.mmu.crtc_regs[CRTC_R01_LO] as i32) + 1) * hsync_clk) / (htotal + 1);
        emu.mmu.mfp.hsync_end = hsync_clk;

        // Olivia の時刻をこのフレームの長さ (0.1 us 単位から ns) だけ進める
        n3d::tick((emu.mf_frame_len10 as u64) * 100);
        emu.ppu.begin_frame(emu.mmu);
        emu.mf_vline = 0;
        emu.mf_clk_count = 0;
        emu.mf_line_started = false;
        emu.mid_frame = true;
    }
    let is_31k = emu.mf_is_31k;
    let frame_len10 = emu.mf_frame_len10;
    let clk_total = emu.mf_clk_total;
    let vline_total = emu.mf_vline_total;
    let watch = emu.break_stop;

    var clk_count = emu.mf_clk_count;
    var vline = emu.mf_vline;
    while vline < vline_total {
        if !emu.mf_line_started {
            line_start(emu, vline, vline_total);
            emu.mf_line_started = true;
        }

        // この走査線のぶんだけ CPU を進める
        let clk_next = ((clk_total as i64) * ((vline + 1)) / (vline_total)) as i32;
        if !watch {
            // ふだんの経路。ブレークポイントを見ない
            while clk_count < clk_next { clk_count += emu.step_core(); }
        }
        while clk_count < clk_next {
            if brk::any() {
                let pc = emu.pc_now();
                let skip = emu.break_skip && pc == emu.break_skip_pc;
                if g_break_exec_on && !skip && brk::exec_hit(pc) {
                    emu.hit_break = true;
                    emu.break_skip = true;
                    emu.break_skip_pc = pc;
                    emu.mf_clk_count = clk_count;
                    emu.mf_vline = vline;
                    return;
                }
                emu.break_skip = false;
            }
            clk_count += emu.step_core();
            if g_break_hit.pending {
                emu.hit_break = true;
                emu.mf_clk_count = clk_count;
                emu.mf_vline = vline;
                return;
            }
        }

        line_end(emu, vline, vline_total, frame_len10 / vline_total);
        emu.mf_line_started = false;
        vline += 1;
    }
    emu.mid_frame = false;

    // フレーム末: Olivia の 3D、その上に Sylvia のスプライトを重ねる (描いたときの画面の大きさで)
    n3d::flush(emu.ppu.fb[..], emu.ppu.screen_w, emu.ppu.screen_h);
    syl::flush(emu.ppu.fb[..], emu.ppu.screen_w, emu.ppu.screen_h);

    fast_clear(emu, is_31k);
    // フレーム末の CRTC 設定を画面サイズへ反映
    emu.ppu.apply_screen(emu.mmu);

    mix_audio(emu, frame_samples(emu.total_frames, is_31k));

    disk::media_tick((emu.mmu.ioc_int_stat & 2) != 0);

    emu.total_frames++;
}
