# 68030 / 68040 / 68060 コアの照合道具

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

## 68060（2027-01-02）

`--cpu 68060` のコア（`src/m60_ops.goose`、`src/m60_tables.goose`）は、windows_x68k_mcp（px68k 系）の Musashi 4.60 を 68060 へ広げたもの（`M68K_EMULATE_060=1`）と比べています。比べる相手は普通の 68060（FPU なし、MMU なし）と、060turbo の設定（FPU あり、MMU あり。下の節）です。ローカルメモリは照合の対象外です（`test_core` で確かめます）。

```sh
MCP=/path/to/windows_x68k_mcp sh tools/m30/oracle/build60.sh      # tools/m30/oracle/out60/ に m60, m40, m30, opmap30.txt, opmap60.txt, cyc040.bin, cyc060.bin
python3 tools/m30/gen_m60_tables.py tools/m30/oracle/out60/opmap30.txt tools/m30/oracle/out60/opmap60.txt tools/m30/oracle/out60/cyc040.bin tools/m30/oracle/out60/cyc060.bin > src/m60_tables.goose
sh tools/m30/build_harness.sh
M60=1 ORACLE=tools/m30/oracle/out60/m60 OPMAP=tools/m30/oracle/out60/opmap60.txt python3 tools/m30/t_m30.py 50000 1
```

`M60=1` は 68060（`M40=1` を含み、PCR と BUSCR も比べる）。`TRACE`（T1 を立てる割合、68060 だけ）、`MODE=rte` は 68060 ではフォーマット 0/1/2/3/4 と不正なフォーマットを混ぜます。

結果: 乱数の試験で約 40 万命令（割り込み、失敗の窓、奇数 PC、トレース、RTE を混ぜたもの、命令のマスクで F ライン・MOVEP・CAS/CAS2・CHK2・MOVEM・MOVEC・STOP・CHK・HALT/PULSE を狙ったものを含む）、差 0。トレースと CHK を壊した版では差が千件以上出るので、試験が効いていることも見ています。68030 と 68040 は、この変更の前の Goose のコアと約 20 万命令ずつ比べて差 0 です（windows_x68k_mcp の Musashi は 68030 が arcl 版から少し変わっているので、68030 の照合は従来どおり arcl の Musashi で行います）。

比べない所: 68060 の MSP（Musashi は使わない古い値を返すので、68060 では比べません）。

68060 で Musashi に合わせた主な点:

- 68060 にない命令（MOVEP、CAS2、CHK2/CMP2、64 ビットの MULx.L/DIVx.L、番地が揃っていない CAS）はベクタ 61、フォーマット 0。CAS は読んでから例外です。
- FPU がないので、FPU の命令は実効アドレスを計算してベクタ 11、フォーマット 4（PC、実効アドレス、FPIAR）。
- MOVEC は番号を調べてから特権を調べ、68060 のレジスタごとに書けるビットを絞ります。PCR は ID とリビジョンが変わらず、bit 1 と bit 0 と bit 6 だけ書けます。
- RTE はフォーマット 0/1/2/3/4 を受け、それ以外はフォーマットエラー。奇数の PC はフォーマット 2 のアドレスエラー。
- SR に M と T0 はなく、トレースは T1（ベクタ 9、フォーマット 2）。例外のあと最初の命令を動かすまで割り込みを待たせます。
- サイクル数は比べません。Musashi の 68060 の表は 68040 の表の 0 を 4 にしたものなので、goose は MC68060 User's Manual（M68060UM/AD Rev.1、1994）の 10 章の表から取っています（`gen_m60_cycles.py`、書き写した表は `mc68060um_timing_notes.md`）。1命令ずつ発行する前提で、スーパースカラーと分岐キャッシュは入れていません。`test_core` でマニュアルの値 31 個を確かめています。

### 060turbo の FPU と MMU（`M60F=1`）

`M60F=1` は 060turbo の設定（FPU あり、MMU あり）で、照合プログラムは `build60.sh` の `m60f`（`fpu060_helper` と `m68k060_mmu.c` を一緒にビルドし、MMU は試験用のバスを使う）、Goose の試験プログラムは `--m60f` です。

```sh
M60F=1 MMU=0.5 FAULT=0.3 IRQ=0.2 TRACE=0.3 ORACLE=tools/m30/oracle/out60/m60f OPMAP=tools/m30/oracle/out60/opmap60.txt python3 tools/m30/t_m30.py 10000 4
M60F=1 MMU=0.3 ORACLE=tools/m30/oracle/out60/m60f python3 tools/m30/t_m40_fpu.py 5000 11
```

結果（2027-01-02）: 整数と MMU を混ぜた約 3 万件（`MMU=0.5 FAULT=0.3 IRQ=0.2 TRACE=0.3`、種 4〜6）で差 0、FPU の約 1.5 万件（種 11〜13）で差 0。FPU だけで MMU なし（`MMU=0`）の 4 万件では、単精度の非正規化数を割る FSDIV の 1 件だけ違います（照合側の飛び先の PC が違う。未解決）。普通の 68060 と 68040、68030 は、この変更の前と約 2 万件ずつ比べて差 0 です。

既知の違い（数には入れない）:

- **照合側の止まり方:** Musashi060 の FPU は、試験用のバスのメモリを RAM と見なさないので、やり直せない読み書きで PC を命令の先頭に置いたまま止まります（"unsafe replay"）。goose はアクセスエラーにします。`t_m30.py` は F ラインの命令で照合側の PC が入力のままなら「FPU fault, Musashi060 fail-stop」として数えます。
- **MOVE16:** goose は 4 回に分けて番地を引き、Musashi060 は 1 回です（試験には出ていません）。
- **FSLW:** RW と LK は命令ごとの表（`gen_m60_tables.py` が Musashi060 の命令の名前から作る `g_rmwtab60`）で入れます。メモリ間接の番地を読むときは読み書きの印を落とします。

照合で直した主な点: 奇数 PC のアドレスエラーとその積み込みでの失敗、読み書き（RMW）の表、ビットフィールドの読み書き、PLPA の結果、トレースのフレームでの失敗、割り込みの前の状態の控え、FPU の例外フレームでの二重の失敗（止まる）。照合プログラムの側でも、試験ごとに MMU の控え（`dar_save`、`mmu060_sr_save`、`ppc`）を入れ直すようにしました（前の試験の値が残っていたため）。

