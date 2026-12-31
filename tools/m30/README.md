# 68030 / 68040 コアの照合道具

`src/m30_*.goose`（MC68030 と MC68040 の整数部と MMU）と `src/m40_fpu.goose`（68040 の FPU）を、arcl_windows_x68k が X68030 に使う Musashi と 1 命令ずつ比べるための道具です。エミュレータの実行には要りません。

## 中身

- `oracle/`: Musashi を 68030（`m30`）か 68040（`m40`）に設定して 1 命令だけ動かす C のプログラムと、命令表を取り出すプログラム。arcl_windows_x68k のソースを参照してビルドします（ソースは含めていません）。
- `harness/`: 同じ入力を Goose のコアに与えて、同じ形で結果を書く Goose のプログラム。試験用のバス（`m30_bus.goose`）は 4 GB の番地空間を種から作る値で埋めます。
- `t_m30.py`: 乱数で状態と命令を作り、両方に流して、レジスタ・サイクル数・書き込みを比べます。`M40=1` で 68040（MMU と FPU のレジスタも比べる）。
- `t_m40_fpu.py`: 68040 の FPU の命令を意味のある拡張ワードで作って比べます。
- `gen_m30_tables.py`: Musashi から取り出した表から `src/m30_tables.goose` を作ります。

## 使い方

```sh
ARCL=/path/to/arcl_windows_x68k sh tools/m30/oracle/build.sh   # tools/m30/oracle/out/ に m30, m40, opmap.txt, cyc030.bin, cyc040.bin
sh tools/m30/build_harness.sh            # tools/m30/out/t30
sh tools/m30/build_harness.sh --debug    # tools/m30/out/t30_dbg（あふれの検査つき）
python3 tools/m30/t_m30.py 100000 1      # 試験数 種 [命令のマスク 一致させる値]
M40=1 ORACLE=tools/m30/oracle/out/m40 python3 tools/m30/t_m30.py 100000 1   # 68040
python3 tools/m30/t_m40_fpu.py 8000 1    # 68040 の FPU
```

環境変数: `MMU`（PMMU を有効にする割合）、`IRQ`（割り込みを入れる割合）、`ODD`（PC を奇数にする割合）、`FAULT`（アドレスレジスタを失敗の窓に向ける割合）、`FAULTPC`（PC を失敗の窓に置く割合）、`MODE=rte`（RTE の試験）、`M40=1`（68040）、`FPU=1`（`M40=1` のとき FPU の命令も乱数で混ぜる。Musashi が終わらない試験があるので `t_m40_fpu.py` を勧めます）、`V=1`（差を表示）、`G30`・`ORACLE`・`OPMAP`（実行ファイルと表の場所）。

失敗の窓: 物理番地 `$BEEFxxxx` はバスエラー、`$BEEDxxxx` はアドレスエラー、`$BEEBxxxx` は書き込みだけバスエラーになります（読んでから書く命令で、書くときだけ失敗させる）。照合プログラムは arcl のメモリ層と同じ関数（`px68k_cpu_pulse_bus_error_from_mem_mode` など）で Musashi に知らせます。Musashi はダブルバスフォルトのあと止まらずに同じ命令を回り続けるので、1つの試験で4回を超えて失敗したら、その試験は捨てます（`skip`）。

表を作り直すとき:

```sh
python3 tools/m30/gen_m30_tables.py tools/m30/oracle/out/opmap.txt tools/m30/oracle/out/cyc030.bin tools/m30/oracle/out/cyc040.bin > src/m30_tables.goose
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
- 68030 に FPU（68881/68882）はありません。F ライン（cpid 1）は arcl の `px68k_m68030_fline.c` と同じく吸収します。
- 読んでから書く命令で書き込みだけが失敗したとき、例外のフレームに積む SR は Musashi と同じく命令ごとに違います（AND、ADD、SUB、NEG、ビット操作、ビットフィールドなどは書く前にフラグを変え、OR、EOR、NOT、シフトなどは書いてから変える）。

## 68040（2026-12-22）

- 整数部と MMU: 乱数の試験で約 50 万命令（MMU・割り込み・失敗の窓・RTE を混ぜたものとデバッグビルドを含む）、差 0。
- FPU: `t_m40_fpu.py` で約 5 万命令、差 0。Musashi 自身が終わらない試験（unnormal の割り算・平方根）は数十件あり、外しています。
- 照合プログラムの softfloat の丸めの向きは大域の変数で試験をまたいで残るので、両方とも試験ごとに FPCR から決めています。
- 書き込みだけ失敗する窓（`$BEEB`）を足したところ、68030 と 68040 の両方で SR の順の違いが見つかり、直しました（68030 で約 18 万命令、68040 で約 10 万命令、差 0）。

## XEiJ に合わせて arcl と違えた所（2026-12-31）

X68030 の正本を XEiJ にしたので、次の点は arcl の Musashi と合いません。`t_m30.py` は 1 と 2 を「known difference」として数え、不一致には入れません。

1. **FPU なし:** FPU（cpid 1）とほかのコプロセッサ（cpid 2-7）の命令は F ライン例外です（Musashi と arcl は FPU の命令を読み飛ばします）。上の「F ライン（cpid 1）は … 吸収します」は今は当てはまりません。
2. **MC68EC030:** PMOVE で MMU のレジスタに書いても変わらず、読むと 0 です。番地は変換しません（Musashi は PMMU を持ちます）。`MMU` の環境変数で PMMU を有効にした試験は、goose では変換が起きません。
3. **I/O のバスエラー:** エミュレータ本体のバス（`src/m30_bus.goose`）は、応答しない I/O の番地をバスエラーにします（ブランチ fix/m30-io-bus-error）。照合プログラムの試験用のバスは別のもので、この違いは試験に出ません。
