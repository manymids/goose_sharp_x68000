# ライセンスおよび第三者コードの表示

本プロジェクト（`goose_sharp_x68000`）は **GNU General Public License Version 2（GPLv2）** のもとで配布されます。全文は [LICENSE](LICENSE) に収録しています。

GPLv2 と非互換であった第三者部品（けろぴー / px68k 由来デバイス群、FMGEN、および SoftFloat Release 2b）は、すべてハードウェアデータシート・公開仕様書に基づくクリーンルーム実装または GPLv2 互換実装へ置き換えています。

## クリーンルーム再実装済みモジュール（GPLv2）

- **YM2151 (OPM)**: `src/x68k_opm.goose` — `ymfm`（Aaron Giles、BSD-3-Clause）の設計・テーブルを Goose へ移植（[COPYING.ymfm](COPYING.ymfm)）。FMGEN コード・テーブルは一切含みません。
- **YMF288 (OPN3-L)**: `src/x68k_ymf288.goose` — 共有 FM テーブル（BSD-3-Clause）上に 6ch FM + 3ch SSG をクリーンルーム実装。FMGEN コード・テーブルは一切含みません。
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

- **ymfm / ymfm-opm（BSD-3-Clause）**: Copyright (c) 2021, Aaron Giles / Copyright (c) 2026 neetan developer team。本文は [COPYING.ymfm](COPYING.ymfm) に収録。
- **Musashi（MIT）**: Copyright Karl Stenerud。`src/m30_cpu.goose`、`src/m30_ops.goose`、`src/m30_mmu.goose`、`src/m30_tables.goose`、`src/m40_fpu.goose` に由来。本文は [COPYING.musashi](COPYING.musashi) に収録。
- **MAME PMMU / MB89352 SPC（BSD-3-Clause / GPL-2.0+）**: R. Belmont、Nicola Salmoria と MAME Team。`src/m30_mmu.goose`、`src/x68k_spc030.goose` に由来。
- **ARCL Windows X68000 拡張（GPLv2）**: `src/x68k_sylvia.goose`（ネイティブスプライト）、`src/x68k_olivia.goose`（ネイティブ 3D）等、`arcl_windows_x68k` で新規作成された GPLv2 機能。
- **Goose コンパイラ**: 本エミュレータをビルドする別のツールチェーン（Apache License 2.0）であり、生成物である本エミュレータの GPLv2 条件を置き換えるものではありません。

BIOS・CG-ROM・OS・ゲーム・ディスクイメージは、上記ソースコードとは別の権利を持つデータです。本プロジェクトの配布用ソースには含めません。
