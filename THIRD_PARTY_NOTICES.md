# ライセンスおよび第三者コードの表示

本プロジェクト（`goose_sharp_x68000`）は **GNU General Public License Version 2（GPLv2）** のもとで配布されます。全文は [LICENSE](LICENSE) に収録しています。

GPLv2 と非互換であった第三者部品（けろぴー / px68k 由来デバイス群、FMGEN、および SoftFloat Release 2b）は、すべてハードウェアデータシート・公開仕様書に基づくクリーンルーム実装または GPLv2 互換実装へ置き換えています。

## クリーンルーム再実装済みモジュール（GPLv2）

- **YMF288 (OPN3-L)**: `src/x68k_ymf288.goose` — 共有 FM テーブル（`src/x68k_opm.goose` の ymfm 由来の表、BSD-3-Clause）上に 6ch FM + 3ch SSG をクリーンルーム実装。FMGEN コード・テーブルは一切含みません。
- **68040 FPU 拡張倍精度浮動小数点**: `src/m40_softfloat.goose` — IEEE 754-1985 および MC68040 仕様書から 128-bit 整数演算でクリーンルーム実装。SoftFloat Release 2b コードは含みません。
- **X68000 周辺デバイス・映像・音源（けろぴー / px68k 非商用条項の完全除去）**:
  - `src/x68k_adpcm.goose`（OKI MSM6258V データシートよりクリーンルーム実装）
  - `src/x68k_scc.goose`（Zilog Z8530 SCC データシート・X68000 マウス仕様よりクリーンルーム実装）
  - `src/x68k_mfp.goose`（Motorola MC68901 MFP データシートよりクリーンルーム実装）
  - `src/x68k_dmac.goose` / `src/x68k_dma_bus.goose`（Hitachi HD63450 DMAC データシートよりクリーンルーム実装）
  - `src/x68k_fdc.goose`（NEC uPD72065 FDC データシートよりクリーンルーム実装）
  - `src/x68k_sasi.goose`（SASI ハードウェア仕様よりクリーンルーム実装）
  - `src/x68k_mercury.goose`（Mercury Unit / MU4 ハードウェア仕様よりクリーンルーム実装）
  - `src/x68k_ppu.goose`（X68000 CRTC / VICON / Cynthia 仕様よりクリーンルーム実装）

## 同梱・由来する GPLv2 互換の第三者コード

- **ymfm / ymfm_oxide（BSD-3-Clause）**: Copyright (c) 2021, Aaron Giles / Copyright (c) 2026 neetan developer team。**YM2151 (OPM)** の `src/x68k_opm.goose` は、neetan（https://github.com/neetandev/neetan 、`crates/ymfm_oxide`、コミット `078abd94022763fdee54ddc63547dc1724bbbd2d`）の YM2151 部分（Aaron Giles の ymfm の Rust 版）を、x68k_native_runtime の `crates/ymfm-opm` を経て Goose へ移したものです。FMGEN のコード・テーブルは含みません。本文は [COPYING.ymfm](COPYING.ymfm)（neetan の LICENSE そのまま）に収録しています。
- **Musashi（MIT）**: Copyright Karl Stenerud。arcl_windows_x68k が X68030 / 68040 に使う Musashi（MAME 版）の命令・例外・サイクル数を `src/m30_cpu.goose`、`src/m30_ops.goose`、`src/m30_tables.goose` に、FPU の命令を `src/m40_fpu.goose` に書き直しています。本文は [COPYING.musashi](COPYING.musashi) に収録。
- **MAME（BSD-3-Clause）**: 次の部分は MAME のファイルに由来します。著作権者と条件の本文は [COPYING.mame](COPYING.mame) に収録しています。
  - `src/m30_mmu.goose` — `m68kmmu.h`（R. Belmont、Hans Ostermeyer、Sven Schnelle）
  - `src/m40_fpu.goose` — `m68kfpu.cpp`（Karl Stenerud、R. Belmont）
  - `src/x68k_spc030.goose` — `mb87030.cpp`（Sven Schnelle）の動き。arcl_windows_x68k の `x68k/spc030.c` を経由
- **ARCL Windows X68000 拡張（GPLv2）**: `src/x68k_sylvia.goose`（ネイティブスプライト）、`src/x68k_olivia.goose`（ネイティブ 3D）等、`arcl_windows_x68k` で新規作成された GPLv2 機能。
- **X68030 の機械（arcl_windows_x68k、GPLv2）**: arcl_windows_x68k の `x68k/mem_wrap.c`・`sysport.c`・`sasi.c`・`fdc.c` の X68030 の部分、`libretro.c` の ROM30 の読み方と IPL ROM への書き込み、`windows/cpu_dispatch.c` のリセットのベクタの選び方を、`src/m30_bus.goose`、`src/x68k_emu.goose` に Goose で書き直しています。内蔵 SCSI は上記の `src/x68k_spc030.goose` です。
- **Goose コンパイラ**: 本エミュレータをビルドする別のツールチェーン（Apache License 2.0）であり、生成物である本エミュレータの GPLv2 条件を置き換えるものではありません。

## 動きを合わせた参照先

- **XEiJ（X68000 Emulator in Java、Makoto Kamada）**: 68000 の命令ごとのサイクル数とバスのウェイト、RTC、CRTC のフレームの長さ、ARCL の数値の読み方などで、XEiJ の動きに合わせています（各ソースの「XEiJ」の注記）。XEiJ の条件（XEiJ License）は https://www.stdkmd.net/xeij/license.htm にあります。
- **px68k / けろぴー**: 走査線ごとの進め方、ディスクの種類の判定などで px68k の動きに合わせています（各ソースの「px68k」の注記）。検証の正本（オラクル）としても使っています（[COMPAT_REPORT.md](COMPAT_REPORT.md)）。

BIOS・CG-ROM・OS・ゲーム・ディスクイメージは、上記ソースコードとは別の権利を持つデータです。本プロジェクトの配布用ソースには含めません。
