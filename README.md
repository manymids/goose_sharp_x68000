# Goose Sharp X68000

*[English README](README.en.md)*

Goose 言語で CPU・メモリ・周辺機器・描画を実装した、Windows と Linux で動く Sharp X68000 エミュレータです。ウィンドウ（Windows は Win32、Linux は SDL2）と、stdio 経由で外部ツールから操作する ARCL MCP に対応します。`arcl_windows_x68k` からの移植を基に開発しています。

互換性は開発中です。超連射68KとフロッピーなしのX68000版Doomで起動・保存復帰を検証していますが、すべてのソフトや実機の動作を保証するものではありません。BIOS・CG-ROM・OS・ゲーム・ディスクイメージは同梱しません。

## 配布構成

このフォルダはソース配布用の構成です。ビルド済みexe、BIOS、媒体イメージ、開発用テスト・計測ツールは含まれていません。

```text
goose_sharp_x68000/
  README.md
  THIRD_PARTY_NOTICES.md
  .gitignore
  src/
    main.goose           起動・GUI・ARCLの入口
    main.build           CソースとOSごとのライブラリの指定
    m68k_*.goose          CPU・MMU・逆アセンブラ
    mcp_server.goose      ARCL MCP
    mcp_args.goose        MCPの引数の取り出し
    launch_args.goose     起動引数の解釈
    x68k_ahead.goose      先読み（機械の写しを別スレッドで進める / 画面だけ先へ進めて見せる）
    x68k_config.goose     GUI設定（INI）の読込・保存
    x68k_output.goose     画面と音のファイルへの書き出し
    x68k_*.goose          機器・描画・保存・共有サービス
    test_core.goose/.build コアの単体テスト
    x68k_bridge.c/.h      OS共通のC部分（ARCLの行バッファ、BIOS・RAM、ディスクの要求、キー入力）
    x68k_bridge_win32.c   Windows: Win32のウィンドウ・メニュー・入力・音声出力・ファイル
    x68k_bridge_sdl.c     Linux: SDL2のウィンドウ・入力・音声出力、POSIXのファイル
    x68k_bridge_host.h    上の3つで共有する宣言
    x68k_config.h         CPUクロックの一覧（C側のメニュー用）
    x68k_path.h           パスのUTF-8とWin32のワイド文字の変換（Linuxはそのまま）
```

以下の起動例は、プロジェクトのルートにexeをビルドし、このルートをカレントディレクトリにする前提です。`src` はソースの配置先であり、通常の実行用ディレクトリにはしません。

## 最初の起動

Windows の x64 環境を前提に説明します（Linux は「Linux でのビルドと起動」を参照）。まず後述の手順で `src/main.goose` をビルドし、プロジェクトのルートに `arcl_windows_x68k_goose.exe` を作成してください。別途配布されたexeがある場合も、同じ配置で使用できます。

起動時の**カレントディレクトリ**に `keropi` フォルダを用意します。exe の場所とカレントディレクトリが異なる場合も、この基準は変わりません。

```text
goose_sharp_x68000/
  src/                         配布済みのソース
  arcl_windows_x68k_goose.exe   ビルド後に作成
  arcl_windows_x68k_goose.ini   GUI実行時に作成
  keropi/
    iplrom.dat     必須: 131,072 bytes（128 KiB）
    cgrom.dat      必須: 786,432 bytes（768 KiB）
    sram.dat       任意: 16,384 bytes（16 KiB）
```

ROM はご自身で使用権限を確認して用意してください。`sram.dat` は未配置でも起動でき、正常終了時に BIOS ディレクトリへ保存します。RAM は既定で12MBで、`--ram` で1〜12MBにできます。SRAM内のRAM容量情報もこれに合わせます。

PowerShell でこのフォルダへ移動して起動します。

```powershell
Set-Location C:\work\goose_sharp_x68000
.\arcl_windows_x68k_goose.exe
```

初回は **FD0・FD1・HDDとも未指定**です。特定のゲームや隣のプロジェクトを探索して自動挿入することはありません。GUIのディスクメニューからイメージを選択してください。初期設定は10MHz、表示倍率1倍、初期表示幅768です。

別の BIOS ディレクトリや、起動用ディスクを直接指定することもできます。

```powershell
.\arcl_windows_x68k_goose.exe --system-dir C:\MyROMs\keropi C:\Disks\boot.xdf
.\arcl_windows_x68k_goose.exe --clock 16 C:\Disks\system.hdf
```

## GUIの操作

| メニュー・キー | 操作 |
|---|---|
| File → Reset / F5 | 機械をリセットし、GUIでは実行を再開 |
| File → Pause / Resume / Pause キー | 一時停止と再開（ARCL でウィンドウを開いているときも） |
| File → Save Screenshot | 画面を作業ディレクトリの `x68k_フレーム番号.png` に保存 |
| FD0 → Open / Eject | 起動側フロッピーを挿入・取り出し。挿入成功時はリセット |
| FD1 → Open / Eject | 2台目のフロッピーを挿入・取り出し |
| HDD → Open / Eject | SASI HDDを挿入・取り出し。挿入成功時はFDを両方取り出してリセット |
| View → 1x / 2x Scale | ウィンドウの表示倍率 |
| View → Initial Screen | 初期表示サイズ768×512 / 512×512の設定 |
| Clock | CPUクロックを変更 |
| Expansion → Mercury Unit (PCM, FM) | Mercury Unit の付け外し（初期値は外す）。切り替えるとリセットして再開し、INI に保存する |
| CPU → 68000 / 68030 / 68040 / 68060 / 060turbo | 機械を X68000（68000）、X68030（68030）、X68030 の機械に 68040 と FPU、X68030 の機械に 68060（試験的）、060turbo（68060 と FPU、MMU、ローカルメモリ。試験的）から選ぶ。切り替えると電源を入れ直したのと同じで、リセットして再開する（[CPU メニュー](#cpu-メニューwindows)） |
| Esc / Alt+F4 | GUIを終了 |

画面の実際の解像度は、ゲスト側のCRTC設定により起動後も変化します。Initial Screen は初期表示の設定であり、ゲストの映像モードを固定する機能ではありません。

キーボード入力に加え、方向キーと `Z` / `X`、Space / Enter を1ポート目のジョイパッド入力に対応させています。

マウスは、ウィンドウの中を中クリックするか、メニューの Mouse → Capture Mouse で捕まえると、X68000 のマウス（SCC）になります。捕まえている間はカーソルが消え、左右のボタンも機械に届きます。もう一度中クリックするか、ウィンドウからフォーカスが外れると放します。速さは Mouse メニューで Slow（1/4）、Normal（1/2、初期値）、Fast（1/1）から選べます。SCC はマウスだけで、RS-232C は未対応です。

### CPU メニュー（Windows）

CPU メニューで、`--cpu` と同じ5つの機械を選べます。BIOS フォルダに `iplrom30.dat`（128KB）と `rom30.dat` がなければ、68030、68040、68060、060turbo はグレーで選べません。060turbo は `iplrom60.dat` もいり、ないときは選ぶと警告して切り替えません。ARCL（`--mcp`）でウィンドウを開いているときは、5つともグレーです。

切り替えると、電源を入れ直したのと同じに扱います。

- 今の機械の SRAM を書き戻し、選んだ機械の IPL ROM と SRAM（X68000 は `sram.dat`、X68030 は `sram030.dat`）と ROM30 を読み込んで、リセットしてから再開します。実行中のプログラムは続きません。
- クロックは `--cpu` と同じ既定に戻ります（X68000 は 10MHz、X68030 は 25MHz）。そのあと Clock メニューで変えられます。
- フロッピーと HDD は入れたままです。ただし X68000 の SASI は 40MB までなので、それより大きい HDD のイメージは X68000 へ切り替えるときに取り出し、警告を出します。
- `--ext-mem` を付けて起動したときは、X68030 にしている間だけ拡張RAMが付きます。
- 選んだ CPU は INI の `cpu` に保存し、次に `--cpu` なしでウィンドウを開いたときはその機械で起動します。そのとき X68030 の ROM がなくなっていれば、X68000 で起動します。

## ステートの保存（State メニュー）

State メニューの Save Slot 1〜3 で、その時点の機械の状態を、カレントディレクトリの `state1.x68s`〜`state3.x68s` に保存します。Load Slot 1〜3 で読み込みます。ファイルなので、終了しても残ります。別の版のエミュレータで保存したファイルは読み込めず、ファイルの版とこのビルドの版を示す警告が出ます。

## GUI設定の保存と優先順位

通常GUIは、カレントディレクトリの `arcl_windows_x68k_goose.ini` を読み込みます。クロック・表示・ディスクをメニューで変更したときと、正常終了時に設定を保存します。

保存するのは BIOSディレクトリ、FD0・FD1・HDDの選択、クロック、倍率、初期表示幅、先読みのフレーム数、CPU メニューで選んだ機械、Mercury Unit の有無です。ディスクの取り出しも保存されます。ディスクが移動・削除されて読み込めない場合は、警告してその媒体なしで起動します。

通常GUIの優先順位は、**明示した起動引数 → 保存済みGUI設定 → 初期値**です。

- ディスクを引数で指定すると、保存済み媒体をすべて無視し、そのディスクだけで起動します。
- `--no-disk` は保存済み媒体をすべて無視して空の状態で起動します。
- `--clock` / `--system-dir` / `--scale` / `--mode` / `--run-ahead` / `--cpu` は、それぞれ保存済みの値より優先します。`--cpu` を付けて起動しても、INI の `cpu` は書き換えません。
- 通常GUIで使った最終設定は、次回GUI起動用に保存されます。
- **ARCL（`--mcp`）とヘッドレス（`--no-window`）はGUI設定を読み書きしません。** 起動引数とARCL操作が優先され、GUIで最後に使ったクロックやディスクに影響されません。

設定例です。ファイルはUTF-8で、自動保存されるパスは絶対パスです（以前の版が書いたANSIのファイルは、読み込み時に変換します）。手動編集した相対パスは、起動時のカレントディレクトリを基準に解決します。BIOSの場所はこの項目か `--system-dir` で変更できます。

```ini
[gui]
version=1
clock_mhz=10
scale=1
screen_width=768
run_ahead=0
cpu=68000
bios_dir=.\keropi
fd0=
fd1=
hdd=
```

初期化したい場合は、アプリを終了してからINIを別名へ退避してください。設定保存は一時ファイルへの書き込み後に置換し、書き込みに失敗した場合は既存設定を残します。書き込み権限のあるカレントディレクトリを使用してください。

## 対応内容

| 項目 | 実装・範囲 |
|---|---|
| CPU / RAM | Motorola 68000（`--cpu 68030` で X68030 の 68030、`--cpu 68040` で X68030 の機械に 68040 と FPU、`--cpu 68060` で X68030 の機械に 68060、`--cpu 060turbo` で 68060 と FPU、MMU、ローカルメモリ）、RAM 1〜12MB（既定12MB）。X68030 は `--ext-mem` で拡張RAM 16MB |
| クロック | 10 / 16 / 25 / 33 / 50 / 66 / 75 / 100 / 150 / 200 / 250 MHz |
| 映像 | TVRAM/GVRAM、CRTC、パレット、スプライト、BG、面の合成 |
| 周辺機器 | MFP、FDC、DMAC、SASI、RTC（RP5C15）の実装 |
| フロッピー | FD0・FD1、raw `.2HD` / `.xdf`、DIM、D88。rawイメージとして `.img` / `.bin` も選択可能 |
| HDD | SASI、`.hdf` / `.hds`、最大40MiB。GUIのHDDメニューでは `.img` も選択可能。X68030 では内蔵SCSIのID 0、最大1GiB |
| 音声 | YM2151 / ADPCMの合成、Mercury Unit（`--mercury` のとき）、Win32 waveOut（Windows）/ SDL2（Linux）出力 |
| 画面保存 | BMP / PNG出力 |
| 保存状態 | 同一プロセス内の通常スロット・名前付きsnapshot・rewind |
| 拡張（arcl_windows_x68k 互換） | Sylvia（ネイティブスプライト、`$EB7000`）、Olivia（ネイティブ3D、`$EB5000`）、Mercury Unit（PCMとYMF288、`$ECC000`。`--mercury` のとき） |

コマンドラインのディスク引数では `.hdf` / `.hds` をHDDとして、それ以外をフロッピーとして扱います。ディスクへのゲスト書き込みはメモリ上で保持し、元のイメージファイルへ書き戻しません。GUI設定が記憶するのは媒体の選択であり、次回起動時はファイルから読み直します。SRAM（`sram.dat`）を終了時に書き戻すのはGUI起動のときだけで、ARCL（`--mcp`）と `--no-window` では書き戻しません。

## Sylvia と Olivia（ネイティブスプライトとネイティブ3D）

arcl_windows_x68k の拡張機器を2つ同じ番地に載せています。仕様は arcl_windows_x68k の `Sylvia_Sprite_Engine_Spec.md` と `Olivia_Polygon_Engine_Spec.md` です。どちらもフレームの末に画面へ重ね、Olivia の3Dを先（奥）、Sylvia のスプライトをその上に描きます。状態はステートの保存・復元と先読みに含みます。

### Sylvia（ネイティブスプライト）

arcl_windows_x68k の `$EB7000`〜`$EB7FFF` にあるネイティブスプライトと同じものです。ゲームはRAMに置いたRGB565の絵をスロット（256個、1枚は最大512×512）に写し、位置・拡大率（8.8）・回転・反転・α・合成方法（通常・加算・減算・乗算）を付けて描画キューに積みます。キューはフレームの末にZ順で画面の最前面に重ねます。CONTROLの `$40`（PRESENT）を一度使うと、以後は確定したフレームを描き続けます。レジスタの配置と意味は [src/x68k_sylvia.goose](src/x68k_sylvia.goose) の先頭にまとめています。スロットの絵とキューはステートの保存・復元に含みます。

arcl_windows_x68k のC実装と同じ手順を与え、画面を画素単位で比べて一致を確かめています（回転・拡縮・反転・半透明・合成、PRESENT、STATUSの読み出しを含む）。違いは1点だけです。ゲームがCONTROLに書いた `$20`（キューを描く）は、その時点のキューを覚えておき、フレームの末にまとめて描きます。そのため、同じフレームのうちにあとから絵を差し替えたり消したりすると、描かれる絵が変わります。arcl（px68k）は書いた時点で画面に描きますが、それが残るかどうかは走査線の描き直し次第です。

### Olivia（ネイティブ3D、N3D）

`$EB5000`〜`$EB5FFF` のポリゴンエンジンです。ゲームはRAMからモデル（頂点と面）を取り込み、16個の行列（Q16.16）・投影・光・霧を設定して、モデル、描画アイテムの列、画面座標のポリゴンと線を描画キューに積みます。キューはフレームの末に、24bitのZバッファ付きで描きます。点の変換（`$20`）はRAMに結果を書きます。L3の `x68k_n3d` で、最後に描いたフレームのポリゴン数・画素数、描画矩形、投影、光、霧、ビュー行列、読み込んだモデルを見られます。

arcl_windows_x68k のC実装と同じ手順（モデル・行列・投影・光・霧・プリミティブ・描画アイテム・点の変換・PRESENT など）を260場面与え、画面とレジスタ・RAMの結果が一致することを確かめています。違いは次の3点です。

- ゲームがCMDに書いた `$42`（描く）は、Sylvia と同じくフレームの末にまとめて描きます。そのため、POLY_COUNT と PIXEL_COUNT が変わるのもフレームの末です。
- TIME_US（`$43` で読む時刻）は、フレームごとにそのフレームの実際の長さだけ進めます。arcl は表示モードごとの固定のフレームレートで進めます。
- 範囲外の行列番号（16以上）で描いたり書き出したりすると、arcl は初期化していない行列を使います。こちらは0の行列を使います。

## Mercury Unit

`--mercury` を付けるか、ウィンドウの Expansion メニューで選ぶと、arcl_windows_x68k と同じ Mercury Unit を `$ECC000`〜`$ECDFFF` に付けます。arcl は常に付いていますが、こちらは既定では付けず、従来どおりその番地はバスエラーです。付けたときの中身は次のとおりです。

- **PCM:** `$ECC080`（`$ECC000`）へ書いた16ビットの値を鳴らします。モノラルとステレオ、左右の消音、周波数（16〜48kHz）は `$ECC091` の設定か MU4 のコマンド（`$ECC090`）で決まり、44.1kHz に合わせて間引くか繰り返します。音量は arcl の既定（13）です。
- **FM音源:** YMF288（FM 6音、SSG 3音）を `$ECC0C1`〜`$ECC0C7` に置きます。タイマの割り込みはレベル4で、ベクタは `$ECC0B1` に書いた値です。リズム音源は鳴らしません。arcl もリズムの音色ファイルを読めず、鳴りません。
- **DMA:** ch2 の外部の要求（OCR の下位2ビットが2）に、arcl と同じくいつでも応じ、残りを一度に送ります。ch2 の CSR の bit0 は、arcl と同じく読むたびに変わります。
- **保存:** 状態はステートの保存・復元と先読みに含みます。Mercury Unit の有無が違うステートは読み込みません。

arcl のC実装（fmgen の YMF288 と `mercury.c`）に同じ書き込み、時間の進み、音の合成を3000場面与え、出す音（左右のサンプル）、レジスタの読み出し、割り込みとベクタが一致することを確かめています。違いは次の4点です。

- キーオンのあとに SSG型エンベロープの形 8 を指定すると、arcl は表の外を読むことがあります（値は決まりません）。こちらは表の先頭を使います。
- MU4 の EXPCL / EXREQ の時刻表は移していません。arcl でもその結果は外から読めないので、出る音と読める値は変わりません。
- FM音源のタイマは、YM2151 と同じく走査線ごとに進めます。arcl はおよそ200サイクルごとなので、割り込みが最大1ライン（約64µs）遅れることがあります。
- 機械のリセットで電源を入れ直した状態に戻します。arcl はプログラムの起動時に一度だけ初期化します。

## X68030（`--cpu 68030`）

`--cpu 68030` を付けると X68030 として起動します。CPU は 68030 の整数部で、実機と同じく MC68EC030（PMMU なし）です。arcl_windows_x68k が X68030 に使う Musashi（MAME 版、68030 の設定）と1命令ずつ比べて合わせています（照合の道具は [tools/m30/](tools/m30/README.md)）。

- **ROM:** IPL ROM は `iplrom30.dat`（なければ `iplrom.dat`）。`$FC0000`〜`$FDFFFF` には `rom30.dat`（先頭8KBは内蔵SCSIのROM）を置き、内蔵SCSIのROMが入っていなければ `scsiinrom.dat` を重ねます。どちらもなければ IPL ROM の写しを置きます。`$FA0000`〜`$FAFFFF` は `$FF0000` からの IPL ROM の写しです。arcl と同じく、読み込んだ IPL ROM の `$FFFFFF` に機種の `$DC` を書き込みます。arcl は `$FF09F8` にメインRAMの大きさも書きますが、そこは空の SRAM に写す既定値の「SRAM 起動アドレス」なので、XEiJ と同じく書きません。SRAM は `sram030.dat` です。
- **クロック:** `--cpu 68030` で起動したとき、クロックの指定がなければ 25MHz です（INI の `cpu` から X68030 で起動したときは、INI のクロック）。arcl の既定は10MHzなので、同じ条件で比べるときは `--clock 10` を付けます。
- **拡張RAM:** `--ext-mem` で `$01000000` から16MB（TS-6BE16）を付けます。付けたときだけ番地を32ビットで見て、拡張RAMの外は24ビットに折り返します。
- **バス:** バスエラーになるのは、メインRAMの大きさを超えた `$C00000` 未満の番地と、`$E80000`〜`$EFFFFF` の応答しない I/O の番地（68000 と同じ表。8ビットのポートの偶数番地のバイト、外付けSCSIのROMの `$EA0000`、MIDIボードの `$EAFA00` など）です。XEiJ と同じで、arcl とは違います（arcl はどれも0を返すので、ボードをバスエラーで探すソフトがボードありと思って止まります）。8ビットのポートへの偶数番地のワードは、68000 と同じく奇数番地のバイトだけに届きます。TVRAM は CRTC R21 の bit4〜7 が立つまで閉じていて、読むと0、書いても捨てます。IPL のテキストの初期化の途中だけはアドレスエラーにします。`$E8E00B` は `$DC` を返します。
- **内蔵SCSI:** `$E96020`〜`$E9603F` の SPC（MB89352）を arcl の `spc030.c` から移しています。HDD のイメージは SCSI ID 0 の 512 バイトセクタのディスクで、ほかの ID は選択が時間切れになります。割り込みはレベル1、ベクタ `$6C`、DMA は DMAC の ch1 です。`$E96000`〜`$E9601F` の SASI はありません。
- **FDC:** arcl と同じく、リセットのあとはディスクがなくてもドライブがレディと答えます（OPM のレジスタ `$1B` の bit 6 で切り替わります）。
- **FPU と MMU:** どちらもありません（XEiJ の `-copro0=0` と同じ）。FPU（cpid 1）とそのほかのコプロセッサの命令は F ライン例外になり、IPL は `$000CBD` に FPU なしと書きます。PMOVE で MMU のレジスタに書いても変わらず、読むと0で、番地は変換しません（`$000CBE` は MMU なし）。arcl は FPU の命令を飛ばし、PMMU を持つので、ここは arcl と違います。
- **保存:** 68030 と PMMU の状態、拡張RAMはステートの保存・復元と先読みに含みます。機械（68000 / X68030）や拡張RAMの有無が違うステートは読み込みません。
- **デバッガ:** `arcl_registers` などは 68000 と同じ形で見せます（SSP は今使っている ISP か MSP）。逆アセンブラは 68000 のものです。

arcl との違いは次のとおりです（`--cpu 68040` でも同じです）。

- 奇数番地へのワードとロングの読み書きは、実機と同じくバイトに分けて行います。arcl は読み出しに0を返し、書き込みを捨てます。
- ROM への書き込みは捨てます。arcl は ROM の中身を書き換えます。
- MFP の割り込みのベクタの先がまだ使えないときに割り込みを遅らせる arcl の工夫は入れていません。
- SCSI の書き込みは 512 バイト届くごとにイメージへ書きます。arcl は全部届いてからまとめて書くので、途中で打ち切られた書き込みだけは結果が違います。イメージの外への書き込みは書き込みエラーにします（arcl はイメージのファイルを伸ばします）。
- SCSI の HDD は ID 0 の1台です。arcl は ID 0〜7 にイメージを置けます。

### 68040（`--cpu 68040`）

`--cpu 68040` は、arcl と同じく X68030 の機械の CPU を 68040 に替えたものです。ROM、機器、システムポート（`$E8E00B` は `$DC` のまま）、クロックの既定（25MHz）、`--ext-mem` は X68030 と同じです。CPU は arcl の Musashi（68040 の設定）と1命令ずつ比べて合わせています。

- **整数部:** 命令は 68030 と同じ表で、68040 の MOVE16、CINV、CPUSH、PFLUSH を足し、PMOVE は F ライン例外になります。MOVEC は 68040 のレジスタ（TC、ITT0/1、DTT0/1、URP、SRP、MMUSR）を読み書きし、CAAR は不正命令です。サイクル数は Musashi の 68040 の表です。
- **MMU:** Musashi と同じく、TC の bit 15 か ITT/DTT の有効ビットが立っていれば番地を変換します（4K/8K ページの3段の表、ATC なし）。表が引けないときは例外にせず番地をそのまま使います。
- **例外:** バスエラーは Musashi と同じ 7 ワードのフレーム（68000 と同じ形）、アドレスエラーはフォーマット A です。
- **FPU:** Musashi の FPU（68881/68882 の一部）を移しています。FMOVE（整数、単精度、倍精度、拡張、パック10進）、FINT、FINTRZ、FSQRT、FABS、FNEG、FGETEXP、FADD、FSUB、FMUL、FDIV、FSMUL、FSDIV（どちらも拡張精度のまま）、FREM、FCMP、FTST、FMOVECR、FMOVE/FMOVEM の制御レジスタ、FMOVEM（Musashi が扱うモードだけ）、FScc（Dn と (d16,An)）、FBcc、FSAVE と FRESTORE（IDLE のフレーム）です。それ以外の命令と実効アドレスは、Musashi と同じく F ライン例外になります。計算は IEEE 754 と MC68040 の仕様をもとに書き直したもの（`src/m40_softfloat.goose`）で、精度は常に 80 ビットです。丸めの向きは FPCR を FMOVE で書いたときだけ変わり、FPSR は条件コードだけ変わります。パック10進数は Musashi と同じく倍精度（17桁）を通して変換します。
- **保存:** FPU と 68040 の MMU のレジスタもステートに含みます（ステートの版は16）。68030 と 68040 のステートは互いに読み込みません。

68040 で arcl と違う点:

- 指数が0でなく整数ビットが0の数（unnormal）を FDIV や FSQRT に渡すと、arcl（Musashi の SoftFloat）は計算が終わらないことがあります。こちらは正規化してから決まった回数で計算するので、止まりません。
- パック10進数で、数字の欄に10〜15が入っているとき、および k が負で指数が大きいときは、arcl では値が決まりません（C の文字列の外を読みます）。こちらは文字列の外を0として読みます。

### 68060（`--cpu 68060`、`--cpu 060turbo`、試験的）

68060 は2通りあります。どちらも X68030 の機械（ROM、機器、システムポート `$E8E00B` は `$DC` のまま、クロックの既定 25MHz）の CPU を 68060 に替えたもので、68040 のコアに 68060 との違いを足しています。照合の相手は、Musashi 4.60 を 68060 へ広げた px68k 系エミュレータ windows_x68k_mcp（GPL-2.0-or-later）の 68060 で、乱数の試験で1命令ずつ比べて合わせています（[tools/m30/](tools/m30/README.md)）。

| | `--cpu 68060` | `--cpu 060turbo` |
|---|---|---|
| FPU | なし（FPU を持たない 68060。PCR `$04310102`） | あり（PCR `$04300100`） |
| MMU | なし（TC を書いても変換しない） | あり |
| メモリ | X68030 と同じ。`--ext-mem` を使える | ボードのローカルメモリ（`$10000000` から、`--local-mem 16\|32\|64\|128`、既定 16MB）。`--ext-mem` は使えない |
| IPL ROM | `iplrom30.dat` | `iplrom60.dat`（ないと起動しない。`iplrom30.dat` には戻らない） |

- **整数部:** 68060 にない命令（MOVEP、CAS2、CHK2/CMP2、64 ビットの MULx.L と DIVx.L、番地が揃っていない CAS）は、未実装整数命令の例外（ベクタ 61）になります。ISP（`060turbo.sys` などのソフトウェアパッケージ）が受けて代わりに実行する前提です。MOVEC は 68060 のレジスタ（SFC、DFC、CACR、TC、ITT0/1、DTT0/1、BUSCR、USP、VBR、URP、SRP、PCR）を扱い、MSP、CAAR、MMUSR は不正命令です。SR に M と T0 はなく（MSP はありません）、トレースは T1 だけです。HALT と PULSE があります。
- **FPU（060turbo）:** 68060 が持つ命令（FMOVE、FMOVEM、算術、FSQRT、FINT/FINTRZ、FCMP、FTST、FBcc、FSAVE/FRESTORE など）を実行します。68060 が持たない命令（FSIN などの超越関数、FMOVECR、パック 10 進数、FScc/FDBcc/FTRAPcc）は未実装 FP 命令の例外、非正規化数などの扱わないデータは未対応データ型の例外（ベクタ 55）になり、FPSP が受ける前提です。計算は照合相手の SoftFloat（68K の設定）と同じ丸め、NaN、例外フラグにしています。普通の 68060 では FPU の命令はベクタ 11、フォーマット 4 です。
- **MMU（060turbo）:** 照合相手の 68060 の MMU（表を引く、ATC は命令とデータに 16 組 × 4 本、透過変換、PFLUSH、PLPAR/PLPAW）を移したものです。失敗はフォーマット 4 のアクセスエラー（ベクタ 2、FSLW つき）で、命令の先頭からやり直します。
- **ローカルメモリ（060turbo）:** 番地を 29 ビットにして見ます（`$30000000` も同じメモリ）。DMA からは見えません。中身はリセットでは消えません。`iplrom60.dat` は 256KB なら `$FC0000` から（前半が ROM30 の場所）、128KB なら `$FE0000` に置きます（ROM30 は `rom30.dat`）。
- **サイクル数:** MC68060 User's Manual（M68060UM/AD Rev.1、1994）の 10 章の表から取っています。表の前提（1命令ずつ発行、キャッシュと ATC に当たる、番地が揃っている）と同じで、2命令を同時に進めるスーパースカラーと分岐キャッシュは入れていません。そのため、実機より遅めに出ることが多く、目安です。
- **例外:** アドレスエラーはフォーマット 2 です。普通の 68060 のバスエラーは比べる相手と同じく 68040 と同じ形で、060turbo ではフォーマット 4 のアクセスエラーです。
- **保存:** 68060 のレジスタ（PCR、BUSCR）と FPU の見えない状態はステートに4つ目の記録として入り、060turbo のローカルメモリは拡張 RAM の区画に入ります（ステートの版は16のまま。ATC は保存せず、読み込むと空から）。68060 と 060turbo のステートは互いに、またほかの CPU では読み込みません。
- **INI とメニュー:** Windows の CPU メニューに 060turbo があります（`iplrom60.dat` がないと選んだときに警告して切り替えません）。INI では `cpu=60060` が 060turbo です。

X68030 の ROM で、市販ソフトのディスク 2 枚（68030 で動くもの）が `--cpu 68060` で動くところまで確かめています。060turbo は、本物の `iplrom60.dat` がないため、X68030 の ROM を `iplrom60.dat` の名前にした試験用の組み合わせで、同じ 2 枚が動くことと、ローカルメモリの保存と復帰を確かめただけです。本物の `iplrom60.dat`、`060turbo.sys`、Human68k では試していません。

## ARCL MCP

stdio対応のMCPクライアントから、次のように起動します。初期状態は一時停止です。`arcl_run` で指定フレーム数を実行するか、`arcl_resume` で継続実行します。

```powershell
.\arcl_windows_x68k_goose.exe --mcp --no-window --system-dir C:\work\goose_sharp_x68000\keropi
```

クライアント登録の例です。`command` と `--system-dir` を使用環境の絶対パスへ変更してください。媒体の指定は任意です。

```json
{
  "mcpServers": {
    "x68000": {
      "command": "C:\\work\\goose_sharp_x68000\\arcl_windows_x68k_goose.exe",
      "args": ["--mcp", "--no-window", "--system-dir", "C:\\work\\goose_sharp_x68000\\keropi"]
    }
  }
}
```

標準入力・標準出力には改行区切りのJSON-RPCを使用し、診断は標準エラーへ出力します。`--no-window` を外すと、ARCL接続と画面表示を併用できます。その場合もGUI設定ファイルは使用しません。

既定で公開するレイヤーは L0 と L1 です。デバッグ・機器観測・snapshot等を使う場合は `--mcp-layers all`、または `l0,l1,l2` のように指定します。実行制御・通常保存の基本ツールはレイヤー指定によらず利用できます。

| 分類 | 主なツール |
|---|---|
| 実行制御 | `arcl_status`、`arcl_run`、`arcl_pause`、`arcl_resume`、`arcl_reset` |
| 入力・画面（L0） | `arcl_key`、`arcl_type`、`arcl_joypad`、`arcl_mouse`、`arcl_clear_input`、`arcl_input_state`、`arcl_input_macro`、`arcl_screenshot` |
| コンソール（L1） | `arcl_console_read`、`arcl_command`、`arcl_mount` |
| デバッグ（L2） | `arcl_registers`、`arcl_read_mem`、`arcl_write_mem`、`arcl_step`、`arcl_breakpoint`、`arcl_disasm`、`x68k_run_ahead` |
| 機器観測（L3） | `arcl_video`、`arcl_irq`、`arcl_dma`、`arcl_vram`、`x68k_opm`、`x68k_n3d` |
| 保存 | `arcl_save_state`、`arcl_load_state`（名前付きスロットをファイルに残す。`path` も可）、`arcl_snapshot` / `arcl_rewind`（L4、メモリ上） |

### ARCL 共通仕様 v0.6（統合型）

`arcl_common_spec.md`（v0.6）の 12 章に合わせています。`arcl_status` は `arcl_spec: "0.6"` を返します。要点は次のとおりです。

- **応答。** 成功は `content` に画像ブロック（あれば）とペイロードの JSON のテキスト 1 つ、`structuredContent` に同じペイロード。ツールの失敗は `isError: true` と `{"error": {"code", "message"}, ...}`。code は `bad_argument` `unknown_key` `layer_disabled` `limit_exceeded` `unsupported` `not_found` `path_denied` `busy` `internal`。エラーも含めてすべての応答に `machine`（`"x68k"`）`frame` `state` `running` が付きます。
- **プロトコルの誤り。** 知らないツール、レイヤーを有効にしていないツール、型の違う引数（`"frames": "3"` など）は JSON-RPC の `-32602`。JSON として読めない行には `id: null` の `-32700` を返し、次の行からまた普通に答えます。
- **番地。** JSON の整数か、`0x` / `$` / 末尾 `h` の付いた 16 進の文字列（`"0x2000"`、`"$2000"`、`"2000h"`）。`"2000"` のような何も付かない文字列は `bad_argument` です（以前は 10 進、a〜f を含めば 16 進と読んでいました）。出力は `"0x"` と小文字の 16 進。バイト列は `arcl_read_mem` も `arcl_write_mem` も `data`（小文字の 16 進。書き込みでは `data_hex` も可）。レジスタの値（`arcl_registers`、`arcl_step`、`arcl_stack`、`x68k_run_ahead` の `results`）も同じ `"0x…"` の小文字 16 進の文字列で、`arcl_write_registers` には番地と同じく整数か 16 進の文字列を渡します。
- **保存。** `slot` は名前（`[A-Za-z0-9_-]`、1〜64 文字）で、ステートのフォルダ（`--arcl-state-dir DIR`。既定は実行ファイルの隣の `arcl-state`）に `<slot>.x68s` として残り、終了後も使えます。同じ名前は上書きします。`slot` の代わりに `path`（`--arcl-allow-root` のフォルダの中）も渡せます。応答は `slot` と `path`。以前の整数のスロット 0〜9 は名前 `"0"`〜`"9"` として受け（これもファイルになります）、引数が無ければ名前は `"0"` です。ロードすると、保存した時点で押していたキー、ジョイパッド、マウスのボタンに戻ります（`arcl_snapshot` と `arcl_rewind` も同じ）。
- **上限。** `frames` が上限（`arcl_run` 36000、`tap`・`arcl_type`・`arcl_audio_record`・`x68k_run_ahead` 3600）を超えると `limit_exceeded`、1 未満は `bad_argument` です。
- **ホストのファイル。** `path` を受けるツール（`arcl_screenshot`、`arcl_audio_record`、`arcl_save_state` / `arcl_load_state`、`arcl_mount`、`arcl_host_dir`、`x68k_run_ahead`）が触れるのは `--arcl-allow-root DIR`（繰り返し指定可）のフォルダの中だけで、外は `path_denied` です。指定しなければ作業フォルダだけです。相対パスは最初のフォルダから数え、応答の `path` は絶対パスになります。
- **入力。** キーとボタンの名前は大文字小文字を区別せず、応答は小文字です（`enter` → `return`、`esc` → `escape`、`del` → `delete`、`ins` → `insert`、`bs` → `backspace`）。`arcl_key`・`arcl_joypad`・`arcl_mouse` の `tap` は `frames` ちょうど進めます。`arcl_mouse` に `action: tap` があり、`arcl_type` は `typed` と `dropped` を返します（キーの無い文字は飛ばします）。
- **`arcl_input_macro`。** ステップは `{"tool": "arcl_key", "args": {...}}`（以前の `{"op": "key", ...}` も使えます）。先に全ステップを調べてから実行し、応答は `steps_completed`、`frames_used`、`results`（各ステップの応答）、失敗したときは `failed_step` と `error`。
- **名前の変更。** `arcl_run_ahead` は共通の verb ではないので、一覧では `x68k_run_ahead` です。古い名前でも呼べます。

ステートファイルは約 16 MB に、挿入中のFD/HDDイメージの大きさを足したサイズになります（40 MB のHDDなら約 56 MB）。メディアの内容も含むので、読み込みにはディスクイメージが要りません。書いたのと同じビルドでだけ読めます。壊れたファイルや別の版のファイルは理由を返して拒否し、機械の状態は変えません。

### `arcl_screenshot`

画像は MCP の画像ブロック（`{"type":"image","mimeType":"image/png","data":...}`）で返します。`arcl_load_state` の直後でも撮れます（VRAM から描き直します）。

| 引数 | 内容 |
|---|---|
| `x` `y` `w` `h` | 切り出す範囲。4つそろえて指定し、省くと画面全体 |
| `scale` | 整数倍の拡大（1〜16）。最近傍だけなので色は作りません。拡大後は 480,000 画素まで |
| `grid` | 元の画面の `grid` ドットごとにマゼンタの線を引く（`scale` 2 以上）。`true` は 8 ドット |
| `path` | ファイルに書く。`.png` で終わればPNG、それ以外はBMP |
| `inline` | PNG を画像ブロックで返す。既定 `true`。`false` なら画像を付けない |

ペイロードは `source_width` / `source_height`（元の画面）、`x` `y` `w` `h` `scale`、`width` / `height`（出力の大きさ）、`path` です。v0.5 の `image_png_base64` は無くなりました（画像ブロックに替わりました）。`path` を省くとファイルは書きません。`arcl_input_macro` の `arcl_screenshot` のステップは、画像ブロックをマクロの応答に入れます。

### `arcl_run` と `arcl_breakpoint`

`arcl_run` は `frames`（既定1）のほかに、`arcl_windows_x68k` と同じ `until_break`（L2）と `text_match`（L1）を受け付けます。`until_break: true` ならブレークポイントに当たったところで、`text_match` なら呼んだ後にその文字列がコンソールに新しく出たところで止まり（呼ぶ前から画面にある文字は数えません）、`stop_reason` が `breakpoint` または `text_match`（その行を `matched_line` に）になります。`breakpoint` のときは当たったものを `break` に入れます（`id` `type` `pc` `address` `size` `value` `is_write` と一文の `description`。読み書きでは `address` / `size` / `value` はアクセス全体、`hit_address` は監視範囲に入った最初のバイト。同じものを以前の名前 `breakpoint` にも入れます）。`until_break` がなければ `arcl_run` はブレークポイントでは止まりません。`arcl_resume` の自由実行は、ブレークポイントやウォッチポイントに当たるとデバッガと同じく止まり（`state` は `"paused"`）、次に時間を進めるまで `arcl_status` と `arcl_pause` の応答に同じ形の `break` が入ります。MCP を使わない GUI の実行はブレークポイントでは止まりません。

`arcl_breakpoint` は最大8個のブレークポイントとウォッチポイントを持ちます。

| `action` | 内容 |
|---|---|
| `add` | `type`（`exec` / `read` / `write` / `access`）、`address`、`length`（既定1）。番号 `id` を返す |
| `remove` | `id` に `add` が返した番号（`bp_id` も可） |
| `clear` / `list` | すべて消す / 一覧 |

`exec` は範囲の番地の命令を実行する前に、`read` / `write` / `access` はその範囲に CPU か DMA が触れた命令の後に止まります（命令の読み込みは数えません）。`break` の `pc` は、読み書きではアクセスした命令の先頭の番地、`exec` では止めた番地（その命令はまだ実行していません）です。1 回の実行で記録するのは最初に当たった 1 件だけです。`arcl_windows_x68k` はフレーム単位でしか止まれませんが、こちらは命令単位で止まり、フレームの途中で止まったときは次の `arcl_run` がその続きから進めます。`action` を省くと、この版の元の形として `address`（省けば PC）に `exec` を足します。`x68k_run_ahead` の写しは `until_break` なしでもブレークポイントで止まります。表はステートの保存・復元では変わりません。

### `arcl_mouse`・`arcl_input_state`・`arcl_audio_record`

- `arcl_mouse` は `action` が `move` なら `dx` `dy`（時間は進めません）、`press` / `release` なら `button` に `left` か `right`、`tap` なら押して `frames` 進めて離します。`action` を省くと、この版の元の形（`dx` `dy` と、`left` / `right` に 0 か 1）です。
- `arcl_input_state` は押しているキーをすべて `arcl_key` の名前で返し、マウスのボタンとまだ届いていない動きも返します。`arcl_clear_input` はマウスのボタンも離し、届いていない動きを捨てます。
- `arcl_audio_record` は `frames`（1〜3600）だけ進めながら録音し、`frames_used` `peak` `rms` `silent` `first_sound_sample`（無音なら `null`）`rate` `samples`、`path` を渡せば WAV に書いてその `path` を返します。以前の `action`（`start` / `stop` / `status`）の形も残してあり、その `stop` は `seconds` と `rms` も返し、`inline: true` で WAV を base64 の `audio_wav_base64` に入れます（2 MB、約12秒まで。長いときは `inline_omitted` を返すので `path` を使ってください）。

### `arcl_key` で使えるキー名

| 種類 | 名前 |
|---|---|
| 英数字 | `a`〜`z`、`0`〜`9` |
| 基本 | `space`、`return`（`enter`）、`tab`、`backspace`（`bs`）、`escape`（`esc`） |
| カーソル | `up`、`down`、`left`、`right` |
| 修飾 | `shift`（`lshift`）、`ctrl`、`opt1`、`opt2` |
| ファンクション | `f1`〜`f10`、`xf1`〜`xf5` |
| 編集 | `home`、`delete`（`del`）、`insert`（`ins`）、`rollup`、`rolldown`、`undo`、`clr` |
| モード | `caps`、`kana`、`romaji`、`code`、`hiragana`、`zenkaku` |
| その他 | `help`、`break`、`copy` |
| 記号 | `minus`、`caret`（`equal`）、`backslash`（`yen`）、`at`、`leftbracket`、`rightbracket`、`semicolon`、`colon`、`comma`、`period`、`slash`、`underscore` |

名前は大文字小文字を区別しません。応答と `arcl_input_state` は各行の最初の名前を使います。`f12` と `scrolllock` はエミュレータ側の機能に割り当てているので、送らずにエラーを返します。X68000 に `=` のキーは無いので、`equal` は `-` の右の `^` のキーです。文字としての入力は `arcl_type` でできます（印字可能な ASCII はすべて対応）。

### `x68k_run_ahead`

（v0.5 までの名前は `arcl_run_ahead`。その名前でも呼べますが、一覧には出しません。）機械の写しを別スレッドで先へ進め、結果だけを返します。本体の機械（レジスタ、メモリ、画面、音、フレーム番号）は変わりません。`variants` を渡すと、押しっぱなしにする入力の違う写しを並行して走らせます。

| 引数 | 内容 |
|---|---|
| `frames` | 進めるフレーム数（1〜3600、必須） |
| `keys` | 押しっぱなしにするキー名の配列（`arcl_key` と同じ名前、8 個まで） |
| `buttons` | 押しっぱなしにするジョイパッド 1 のボタン名の配列（`up` `down` `left` `right` `a` `b`） |
| `path` | 進めたあとの画面の保存先。`.png` なら PNG、それ以外は BMP |
| `variants` | 上の `keys` / `buttons` / `path` を持つオブジェクトの配列（1〜8 本）。渡すと、それぞれを別スレッドで同時に進める |

応答の `results` は写しごとの、進めたあとのフレーム番号、PC・SR・データレジスタ・アドレスレジスタ、画面の大きさ、本体が今表示している画面と違う画素の数（`changed_pixels`。大きさが違えば `null`）、進めた間の音の最大振幅（`audio_peak`）、保存した画面の場所です。ブレークポイントに当たった写しはそこで止まり、`hit_break` が `true` になります。

```json
{"frames":240,"variants":[{"path":"stay.png"},{"buttons":["a"],"path":"fire.png"},{"keys":["space"],"path":"space.png"}]}
```

写しを作るたびに、機械の状態（約 3 MB）と RAM（既定 12 MB）、挿入中のディスクイメージが写されます（1 本あたり数 ms〜十数 ms）。

### `arcl_disasm`

68000 の命令をモトローラ形式で逆アセンブルします。

| 引数 | 内容 |
|---|---|
| `address` | 開始番地。省略すると現在の PC |
| `count` | 命令数（1〜256、既定 8） |

応答の `address` / `opcode` / `text` / `length` は先頭の命令、`instructions` は各命令の番地・バイト列・文字列・長さの配列です。

```json
{"address":"0x00ff0010","opcode":"0x46fc","text":"MOVE #$2700,SR","length":4,
 "instructions":[{"address":"0x00ff0010","bytes":"46fc2700","text":"MOVE #$2700,SR"},
                 {"address":"0x00ff0014","bytes":"4ff900002000","text":"LEA ($00002000).L,A7"}]}
```

- 相対分岐と PC 相対は、飛び先の絶対番地で出します。
- 68000 に無い形と、ライン A / ライン F（IOCS / DOS コール）は `DC.W $ff09` のように出します。コール名には変換しません。
- 読み出しに副作用はありません。I/O レジスタの番地を指定しても機器の状態は変わりません（`arcl_read_mem` も同じです）。

正確な公開ツールと引数は接続先の `tools/list` で確認できます。`arcl_save_state` はファイル（名前付きスロットか `path`）に書くので、終了後も続きから再開できます。名前付き snapshot（`arcl_snapshot`、最大32件。`action` は `save` / `load` / `delete` / `list` と `name`。以前の `create` / `restore` / `snapshot_name` も使えます）と rewind（8件）はメモリ上だけの保存です。

成功した復元は一時停止し、古いホスト入力と再生待ち音声を捨てます。保存済みMFPキューとジョイパッド値は機械状態として復元します。復元の直後の `arcl_screenshot` は、戻した VRAM から画面を描き直します。ステートはフレームの境目から続けるので、ブレークポイントでフレームの途中に止まっているときに保存したものは、復元するとそのフレームの頭から進みます。

## コマンドライン

```text
arcl_windows_x68k_goose.exe [options] [disk-image]
```

| オプション | 意味 |
|---|---|
| `--system-dir PATH` | BIOSディレクトリ。初期値は `カレント\keropi` |
| `--clock MHZ` | CPUクロック。初期値10 |
| `--scale 1\|2` | 初期ウィンドウ倍率 |
| `--mode 512\|768` | 初期表示幅。`512x512` / `768x512` も指定可能 |
| `--run-ahead N` | ウィンドウにNフレーム先（0〜4）の画面を出し、入力から画面までの遅れを縮める。初期値0（使わない）。メニューの Run-Ahead でも切り替えられる。値は上限で、実時間に間に合わないとき（高いクロックなど）は自動で減らす |
| `--no-disk` | 保存済み媒体を無視して空で起動 |
| `--mcp` | ARCL MCPを有効化。GUI設定は不使用 |
| `--mcp-layers LIST` | 公開するレイヤー。例: `all`、`l0,l1,l2` |
| `--arcl-state-dir DIR` | ARCL の名前付きスロットのフォルダ。初期値は実行ファイルの隣の `arcl-state` |
| `--arcl-allow-root DIR` | ARCL の `path` で読み書きしてよいフォルダ。繰り返し指定できる（8 個まで）。初期値は作業フォルダ |
| `--no-window` | ウィンドウを開かない。GUI設定は不使用 |
| `--frames N` | 通常実行をNフレームで終了。ARCLでは使用しない |
| `--dump-frame PATH` | 通常実行のBMP保存先。拡張子は `.bmp` を推奨 |
| `--dump-after-frames N` | 画面保存するフレーム。初期値1200 |
| `--ram N` | メインRAMのMB数（1〜12）。初期値12。`arcl_windows_x68k` の既定は2なので、同じ条件で比べるときは `--ram 2` |
| `--mercury` | Mercury Unit（PCMとYMF288、`$ECC000`）を付ける。`arcl_windows_x68k` は常に付いているので、同じ条件で比べるときは付ける |
| `--cpu 68000\|68030\|68040\|68060\|060turbo` | 機械。初期値68000。68030 は X68030、68040 は X68030 の機械に 68040 と FPU、68060 は X68030 の機械に 68060（試験的）、060turbo は 68060 と FPU、MMU、ローカルメモリ（試験的、`iplrom60.dat` がいる）（[X68030](#x68030--cpu-68030) と [68060](#68060--cpu-68060--cpu-060turbo試験的) を参照） |
| `--local-mem 16\|32\|64\|128` | 060turbo のローカルメモリの MB（`$10000000` から、初期値16） |
| `--ext-mem` | X68030（68030・68040・68060）の拡張RAM（`$01000000` から16MB）を付ける。060turbo には使えない |
| `--help` / `-h` | ヘルプを表示して終了 |

ヘッドレスで一定フレームを実行し、画面を保存する例です。ARCL以外で `--no-window` を使う場合は、`--frames` または `--dump-frame` が必要です。

```powershell
.\arcl_windows_x68k_goose.exe --no-window --system-dir .\keropi `
  --frames 1200 --dump-frame screen.bmp .\Disks\boot.xdf
```

## ソースからのビルド

Gooseコンパイラ・標準ライブラリと、MSVCのC/C++ビルド環境・Windows SDKが必要です。Gooseコンパイラはこのソース配布に含まれていません。MSVCのコマンドが利用できる開発用PowerShell等で、**プロジェクトのルート**から実行します。

```powershell
Set-Location C:\work\goose_sharp_x68000
goose build .\src\main.goose -o .\arcl_windows_x68k_goose.exe
```

デバッグビルドは別名にします。

```powershell
goose build .\src\main.goose --debug -o .\arcl_windows_x68k_goose_debug.exe
```

Gooseがソースと同じフォルダの [src/main.build](src/main.build) を使用します。`c_sources` と `c_include` の相対パスはこの配置を前提としているため、`src` 内のファイルはまとめて維持してください。C部分は、OS共通の `src/x68k_bridge.c` と、Windows では `src/x68k_bridge_win32.c`（Win32）、Linux では `src/x68k_bridge_sdl.c`（SDL2とPOSIX）で、ウィンドウ、入力、音声の再生、ファイル選択、ディレクトリ一覧、パスの変換を受け持ちます。機械（CPU・周辺機器・音源）、画面・音のファイルへの書き出し、GUI設定（INI）はGooseです。

`-o` でexeをプロジェクトのルートへ出力することで、実行時の `keropi` とINIの場所も分かりやすくなります。`src` 内にexeを置いた場合でも、BIOSやINIの基準はexeの場所ではなく、起動時のカレントディレクトリです。

この公開用構成には、元の開発ツリー用 `tools/architecture/build.ps1` は含まれていません。ここでは上記のGooseコマンドを使用してください。

## Linux でのビルドと起動

Linux x64（glibc 2.35以降。Ubuntu 22.04・Debian 12以降）でもビルドできます。Ubuntu 24.04で確認しています。Gooseコンパイラ（Linux版のリリース、`brew install goose-lang`、またはソースからのビルド）、gccかclang、SDL2の開発用パッケージが必要です。

```sh
sudo apt install build-essential libsdl2-dev
cd ~/work/goose_sharp_x68000
goose build src/main.goose -o ./arcl_windows_x68k_goose
./arcl_windows_x68k_goose
```

実行ファイルの名前は Windows 版から `.exe` を除いたものです。BIOS の置き場所（作業フォルダの `keropi`、または `--system-dir`）、INI、起動引数、ARCL MCP は Windows 版と同じです。MCP クライアントへの登録では、`command` を Linux の実行ファイルの絶対パスにします。

Linux のウィンドウ（SDL2）にはメニューがありません。当面は次のキーとファイルのドロップで代わりにします。

| キー / 操作 | 動作 |
|---|---|
| F5 | リセット |
| F11 | 表示倍率の1倍 / 2倍の切り替え |
| Pause | 一時停止と再開 |
| PrintScreen | 画面を作業ディレクトリの `x68k_フレーム番号.png` に保存 |
| F12 / 中クリック | マウスの捕捉と解除 |
| Esc / ウィンドウを閉じる | 終了 |
| ウィンドウへディスクイメージをドロップ | FD0へ挿入してリセット（`.hdf` / `.hds` はHDD） |

FD1、クロック、CPU、初期画面、先読み、ステートのスロット、マウスの速さは、Linux のウィンドウからは変えられません。起動引数（`--clock`、`--cpu`、`--mode`、`--run-ahead` など）か INI（CPU は `cpu=68030` など）で指定してください。キーは日本語配列のキーの位置で X68000 のキーに対応させています。

ウィンドウを開かない（ARCL と `--no-window` だけの）ビルドなら SDL2 は不要です。`src/main.build` の `c_libs_linux = ["SDL2"];` の行を `c_defines_linux = ["X68K_NO_SDL"];` に替えてビルドします。単体テストはこの形でビルドされるので、SDL2 なしで動きます。

```sh
goose build src/test_core.goose -o ./test_core
./test_core
```

## 実装と検証の範囲

| 配置 | 担当 |
|---|---|
| [src/main.goose](src/main.goose) / [src/launch_args.goose](src/launch_args.goose) | 起動・GUI/ARCLのイベントループ / 起動引数の解釈 |
| `src/m68k_*` | CPU命令・MMU |
| `src/m30_*` | 68030・68040の整数部とMMU、X68030のバス（[tools/m30/](tools/m30/README.md) で Musashi と照合） |
| `src/m60_*` | 68060 の 68040 との違い（命令の表、未実装命令の例外、MOVEC、RTE、トレース、サイクル数）と、060turbo の FPU（`m60_fpu.goose`）と MMU（`m60_mmu.goose`） |
| `src/m40_*` | 68040のFPU、IEEE 754 拡張倍精度の計算（仕様をもとに書き直し）、パック10進数の変換 |
| `src/x68k_mfp/fdc/dmac/sasi/rtc.goose` | 周辺機器 |
| [src/x68k_dma_bus.goose](src/x68k_dma_bus.goose) | DMACのch1〜3の転送（MMUの読み書きを通る。ch0のFDC転送はMMUの側） |
| [src/x68k_adpcm.goose](src/x68k_adpcm.goose) / [src/x68k_opm.goose](src/x68k_opm.goose) | ADPCM（MSM6258） / FM音源（YM2151。ymfm BSD-3-Clause 由来） |
| [src/x68k_disk.goose](src/x68k_disk.goose) | FD（XDF・D88・DIM）とHDDのイメージ |
| [src/x68k_ppu.goose](src/x68k_ppu.goose) | 走査線・描画合成 |
| [src/x68k_emu.goose](src/x68k_emu.goose) | フレーム進行と共通リセット |
| [src/x68k_state.goose](src/x68k_state.goose) | 通常保存・snapshot・rewindの共通保存（RAM・ディスクイメージの写しを含む） |
| [src/x68k_session.goose](src/x68k_session.goose) / [src/x68k_input.goose](src/x68k_input.goose) | フロントエンド共通の実行制御と入力 |
| [src/x68k_break.goose](src/x68k_break.goose) | ブレークポイントとウォッチポイントの表 |
| [src/x68k_sylvia.goose](src/x68k_sylvia.goose) / [src/x68k_olivia.goose](src/x68k_olivia.goose) | Sylvia（ネイティブスプライト、`$EB7000`） / Olivia（ネイティブ3D、`$EB5000`） |
| [src/x68k_mercury.goose](src/x68k_mercury.goose) / [src/x68k_ymf288.goose](src/x68k_ymf288.goose) | Mercury Unit（PCMとMU4、`$ECC000`） / その FM音源（YMF288。ymfm 由来の表の上に書き直し） |
| [src/mcp_server.goose](src/mcp_server.goose) / [src/mcp_args.goose](src/mcp_args.goose) | JSON-RPCの解析・公開ツール・応答 / 引数の取り出し |
| [src/x68k_config.goose](src/x68k_config.goose) | GUI用INI。機械の保存状態とは独立 |
| [src/x68k_ahead.goose](src/x68k_ahead.goose) | 先読み（別スレッドの写し / ウィンドウに見せる先の画面） |
| [src/x68k_output.goose](src/x68k_output.goose) | 画面（BMP・PNG）と音（WAV）の書き出し、録音 |
| `src/x68k_bridge.c` / `src/x68k_bridge_win32.c` / `src/x68k_bridge_sdl.c` | OS共通の部分 / Win32 / SDL2とPOSIX（ウィンドウ・入力・音声デバイス・ファイル選択） |

元の開発ツリーではrelease/debugのCPU・機器・保存・寿命管理・設定のテストと、超連射68K・Doomの起動および保存復帰を確認しています。設定については、ARCLとの分離、CLIの優先、初回空起動、書き込み失敗時の既存INI維持も検証しています。

**この公開用構成には `test_*.goose`、対応するテスト用 `.build`、`tools/architecture/`、開発用 `ARCHITECTURE_*.md` は含まれていません。** 記載した検証は元の開発ツリーで実施した結果で、このフォルダだけで同じ自動テストを再実行できるという意味ではありません。

BIOSもディスクイメージも使わないコアの単体テストとして [src/test_core.goose](src/test_core.goose) を同梱しています。CPUのフラグ計算と命令実行、例外、キー入力の対応表、FDCのコマンド表、DMACのレジスタ、RTCの暦計算、逆アセンブラの出力、GUI設定の解析と書き出し、先読みの間のディスク書き込みの取り消し、ブレークポイント、Sylvia・Oliviaの描画とステートの往復、Mercury Unit のPCM・DMA・割り込み、X68030 のバスと内蔵SCSI、68040 の FPU、68060 の例外と MOVEC とサイクル数、060turbo の FPU、MMU、ローカルメモリを確認します。

```powershell
goose build .\src\test_core.goose -o .\test_core.exe
.\test_core.exe
```

すべて通ると `567 / 567 checks passed` と表示し、失敗があれば内容を出して終了コード1で終わります。`--debug` を付けてビルドすると、桁あふれと範囲の検査も有効になります。

## 困ったとき・既知の制限

- BIOSが見つからない場合は、カレントディレクトリと `keropi` の位置、ファイル名・サイズを確認してください。`--system-dir` の絶対パス指定でも切り分けできます。別プロジェクトやexeの隣のROMへ自動でフォールバックしません。
- 意図しないディスクでGUIが起動する場合は、`--no-disk` で起動するか、終了後にINIを退避してください。ARCLではINIは読みません。
- 音声デバイスが使用できない場合は警告して無音で実行します。
- パスはUTF-8で扱うので日本語を含んでいても開けますが、長さにはWin32の `MAX_PATH`（260文字）の制約があります（Linuxでも同じ上限です）。
- `arcl_screenshot` の `path` は、`.png` で終わっていればPNG、それ以外はBMPで書きます（`arcl_windows_x68k` は常にPNG）。
- `arcl_console_read` が読めるのは半角文字だけで、漢字やかなは `?` になります。
- 単一の登録中機械を前提としています。複数インスタンスのコア共有、RS-232C、すべてのVRAMモード・ソフトの完全互換は未対応または未保証です。
- CPUのトレース（SRのTビット）は、1命令ごとにトレース例外へ入ります。TRAPなど命令自身が例外に入った場合は、実機と違ってトレース例外を重ねません。

不具合報告には、ビルド種別、OSと環境、起動引数、イメージ形式、再現操作、ログや画面を添えてください。BIOSやゲーム本体を添付する必要はありません。

## ライセンス・権利情報

本プロジェクトは **GNU General Public License Version 2 またはそれ以降の版（GPL-2.0-or-later）**（第 2 版の全文は [LICENSE](LICENSE)）のもとで配布されます。第三者コードの由来と条件は [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)（および [COPYING.ymfm](COPYING.ymfm)・[COPYING.musashi](COPYING.musashi)・[COPYING.mame](COPYING.mame)）を参照してください。けろぴー（px68k）由来デバイス群・FMGEN・SoftFloat Release 2b に由来するコードは、すべて仕様をもとに書き直したコード、または GPL と両立する条件のコードへ置き換えています。Gooseコンパイラ自体のライセンス（Apache-2.0）と、エミュレータのライセンス（GPL-2.0-or-later）は区別してください。

BIOS・CG-ROM・OS・ゲーム・ディスクイメージの権利は各権利者に帰属します。ソースコードの配布物にはこれらの実データや個人のSRAM・設定を含めません。
