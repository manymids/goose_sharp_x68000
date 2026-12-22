# 68030 コアの照合道具

`src/m30_*.goose`（MC68030 の整数部と PMMU）を、arcl_windows_x68k が X68030 に使う Musashi と 1 命令ずつ比べるための道具です。エミュレータの実行には要りません。

## 中身

- `oracle/`: Musashi を 68030 に設定して 1 命令だけ動かす C のプログラムと、命令表を取り出すプログラム。arcl_windows_x68k のソースを参照してビルドします（ソースは含めていません）。
- `harness/`: 同じ入力を Goose のコアに与えて、同じ形で結果を書く Goose のプログラム。試験用のバス（`m30_bus.goose`）は 4 GB の番地空間を種から作る値で埋めます。
- `t_m30.py`: 乱数で状態と命令を作り、両方に流して、レジスタ・サイクル数・書き込みを比べます。
- `gen_m30_tables.py`: Musashi から取り出した表から `src/m30_tables.goose` を作ります。

## 使い方

```sh
ARCL=/path/to/arcl_windows_x68k sh tools/m30/oracle/build.sh   # tools/m30/oracle/out/ に m30, opmap.txt, cyc030.bin
sh tools/m30/build_harness.sh            # tools/m30/out/t30
sh tools/m30/build_harness.sh --debug    # tools/m30/out/t30_dbg（あふれの検査つき）
python3 tools/m30/t_m30.py 100000 1      # 試験数 種 [命令のマスク 一致させる値]
```

環境変数: `MMU`（PMMU を有効にする割合）、`IRQ`（割り込みを入れる割合）、`ODD`（PC を奇数にする割合）、`FAULT`（アドレスレジスタを失敗の窓に向ける割合）、`FAULTPC`（PC を失敗の窓に置く割合）、`MODE=rte`（RTE の試験）、`V=1`（差を表示）、`G30`・`ORACLE`・`OPMAP`（実行ファイルと表の場所）。

失敗の窓: 物理番地 `$BEEFxxxx` はバスエラー、`$BEEDxxxx` はアドレスエラーになります。照合プログラムは arcl のメモリ層と同じ関数（`px68k_cpu_pulse_bus_error_from_mem_mode` など）で Musashi に知らせます。Musashi はダブルバスフォルトのあと止まらずに同じ命令を回り続けるので、1つの試験で4回を超えて失敗したら、その試験は捨てます（`skip`）。

表を作り直すとき:

```sh
python3 tools/m30/gen_m30_tables.py tools/m30/oracle/out/opmap.txt tools/m30/oracle/out/cyc030.bin > src/m30_tables.goose
```

## 結果（2026-12-22）

乱数の試験で約 400 万命令、PMMU・割り込み・奇数 PC・RTE を混ぜた試験とデバッグビルドでの試験、失敗の窓を使った約 10 万命令の試験で、差は次の 4 件だけでした。

- 割り込みのあとの `BRA *`（自分への分岐）で、Musashi が残りサイクルを使い切る処理（USE_ALL_CYCLES）によるサイクル数の差（3 件）。照合プログラムの作り（1 命令ずつ動かす）によるもので、エミュレータの動きには関係しません。
- PMMU を有効にした状態でレベル 7 の割り込みと不正命令が重なった場面でのサイクル数の差（1 件）。状態と書き込みは一致しています。

Musashi に合わせた主な点と、Musashi と違う点:

- 68030 ではトレースを扱いません（Musashi の 68030 と同じ）。
- 奇数番地へのデータの読み書きは、実機と同じくバイトに分けて行います。arcl のメモリ層は奇数番地の 16/32 ビットの読み出しに 0 を返すので、そこは違います。
- 命令の途中でバスが失敗したとき（arcl のメモリ層が知らせるバスエラーとアドレスエラー）は、Musashi と同じくそこで命令を打ち切った状態（PC、SR、レジスタ）で例外のフレームを積みます。バスエラーは D0-A7 を命令の前に戻してフォーマット A、アドレスエラーはそのままフォーマット B です。
- PMMU は Musashi の表引き（ATC なし、最大 3 段）と同じ範囲です。PFLUSH、PLOAD、PTEST、PVALID は何もしません。不正な記述子では例外にせず PMMU を止めます。
- FPU（68881/68882）はまだありません。F ライン（cpid 1）は arcl の `px68k_m68030_fline.c` と同じく吸収します。
