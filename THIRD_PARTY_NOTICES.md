# 移植元と第三者コードの表示

このファイルは既存コードの由来と本文の所在をまとめたもので、新たにライセンスを設定・変更するものではありません。

- **ARCL Windows X68000 / px68k-libretro**: 本移植の参照元。移植元 `arcl_windows_x68k/README.md` は、同コアとそれをリンクするフロントエンドにGPLv2の条件を案内しています。参照元に同梱されていた本文を [COPYING.px68k](COPYING.px68k) に、そのまま収録しています。各ソースの既存表示も維持しています。
- **FM Sound Generator（FMGEN）**: Copyright (C) cisc 1998, 2001, 2003。FMGEN の OPM（`fmgen.cpp`、`fmgeninl.h`、`opm.cpp`、`fmtimer.cpp`）を Goose に書き直したものが `src/x68k_opm.goose`、OPNA と PSG（`fmgen.cpp`、`fmgeninl.h`、`opna.cpp`、`psg.cpp`、`fmtimer.cpp`）のうち YMF288 に使う部分を書き直したものが `src/x68k_ymf288.goose` です。元のソースは含めていません。改変内容（クラスを構造体と関数にしたこと、OPM が使わない機能を除いたこと、初期化されていなかったメンバを 0 から始めること、LFO のノイズを状態を持つ乱数にしたこと、符号付きのあふれを明示的な折り返しにしたことなど）は同ファイルの冒頭に記しています。FMGEN の条件（由来の明記、フリーソフトとしての配布、改変内容の明示、説明・条件の原文の添付）に従います。説明・条件の原文を [src/sound/fmgen-readme.txt](src/sound/fmgen-readme.txt) にバイト列を変更せず収録しています。原文は日本語の旧来の文字コードです。
- **ADPCM（MSM6258）**: px68k の `adpcm.c` を Goose に書き直して `src/x68k_adpcm.goose` に、DMA チャンネル 3 の転送を `src/x68k_dmac.goose` に移しています。参照元の条件（上記の GPLv2）がそのまま及びます。
- **Sylvia・Olivia（ネイティブスプライト・ネイティブ3D）**: arcl_windows_x68k の `x68k/native_sprite_io.c`・`libretro/native_sprite.c` を `src/x68k_sylvia.goose` に、`x68k/native_3d_io.c`・`libretro/native_3d.c` を `src/x68k_olivia.goose` に Goose で書き直しています。参照元の条件（上記の GPLv2）がそのまま及びます。
- **Mercury Unit**: arcl_windows_x68k の `x68k/mercury.c` と、`fmgen/fmg_wrap.cpp` の YMF288 の部分を `src/x68k_mercury.goose` と `src/x68k_ymf288.goose` に書き直しています。参照元の条件（上記の GPLv2）がそのまま及びます。PCM の処理の本体は px68k の `mercury.c` に由来します。MU4 のコマンドの解釈は arcl の `x68k/mercury_mu4.c`（px68k の Mercury Unit の拡張）から移しています。そのうちレジスタのビット配置は XEiJ（X68000 Emulator in Java、Makoto Kamada）のレジスタ表を参照したものです。XEiJ の条件（XEiJ License）は https://www.stdkmd.net/xeij/license.htm にあります。
- **X68030 の機械**: arcl_windows_x68k の `x68k/mem_wrap.c`・`sysport.c`・`sasi.c`・`fdc.c` の X68030 の部分、内蔵SCSI の `x68k/spc030.c`（MAME の mb87030 の動きを元にしたもの）、`libretro.c` の ROM30 の読み方と IPL ROM への書き込み、`windows/cpu_dispatch.c` のリセットのベクタの選び方を `src/m30_bus.goose`、`src/x68k_emu.goose`、`src/x68k_spc030.goose` に Goose で書き直しています。参照元の条件（上記の GPLv2）がそのまま及びます。
- **Musashi（MC680x0 エミュレーションエンジン）**: Copyright Karl Stenerud。arcl_windows_x68k が X68030 に使う Musashi（MAME 版、68030 設定）の命令ごとの動き・例外・PMMU（`m68kmmu.h`）を Goose に書き直したものが `src/m30_cpu.goose`、`src/m30_ops.goose`、`src/m30_mmu.goose` です。`src/m30_tables.goose` の命令ごとのサイクル数は Musashi の 68030 の表から取り出したものです（`tools/m30/gen_m30_tables.py`）。元のソースは含めていません。Musashi の条件（MIT 形式）の本文を [COPYING.musashi](COPYING.musashi) に収録しています。
- **PMMU と MB89352 SPC（MAME 由来）**: R. Belmont、Nicola Salmoria と MAME Team（BSD-3-Clause / GPL-2.0+）。arcl_windows_x68k がこの名義で挙げている `m68000/musashi/m68kmmu.h` と `x68k/spc030.c` を、それぞれ `src/m30_mmu.goose` と `src/x68k_spc030.goose` に Goose で書き直しています。
- **移植側の変更**: Goose・現在のCビルドとの接続、YM2151/ADPCMとDMACの接続、機械状態の保存・復元、繰り返しリセット、ホスト資源の管理などに変更を加えています。FMGEN由来の著作権表示は `src/x68k_opm.goose` に残しています。
- **Gooseコンパイラ**: 本エミュレータをビルドする別のプログラムです。Gooseコンパイラ側のライセンス本文にあるApache License 2.0本文は、エミュレータに含まれる第三者コードの条件を置き換えるものではありません。

BIOS・CG-ROM・OS・ゲーム・ディスクイメージは、上記ソースコードとは別の権利を持つデータです。このプロジェクトの配布用ソースには含めません。
