# ライセンス確認（2026-12-30）

対象: `main`（e10458e）と `port-arcl-features`（971ddb2「GPLv2 clean-room replacement …」）。この記録と表記の修正は `chore/license-audit`（971ddb2 から分岐）にあります。

## 1. 分かったこと

| # | 何が | 根拠 | 重さ |
|---|---|---|---|
| 1 | `main` にはライセンスの宣言がない。`THIRD_PARTY_NOTICES.md` は「新たにライセンスを設定・変更するものではありません」と書き、GitHub でも No license と表示される。中身には FMGEN と けろぴー（px68k）由来のコードがある | `main` の `THIRD_PARTY_NOTICES.md`、`src/sound/fmgen-readme.txt` | 高 |
| 2 | けろぴーの条件は「商利用しない限りにおいて…自由」、FMGEN は「商用ソフトへの組み込みは事前に作者の合意」「配布はフリーソフト」。どちらも GPLv2 第 6 条（追加の制限の禁止）と両立しない。971ddb2 が置き換えた理由は正しい | arcl_windows_x68k の `px68k-libretro/doc/kero_src.txt` 4 章、`main` の `src/sound/fmgen-readme.txt` | 高（971ddb2 で対処済み、`main` は未対処） |
| 3 | 971ddb2 は `main` に入っていない。公開の既定のブランチは 1 のまま | `git ls-remote`: main=e10458e、port-arcl-features=971ddb2 | 高 |
| 4 | 971ddb2 の表記で OPM が「クリーンルーム再実装」の欄にあるが、`src/x68k_opm.goose` の先頭は「ymfm を ymfm-opm 経由で移した」と書いている。実際は neetan の `ymfm_oxide`（BSD-3-Clause）を x68k_native_runtime の `crates/ymfm-opm` 経由で移したもの | `src/x68k_opm.goose` 1-5 行、x68k_native_runtime の `crates/ymfm-opm/src/lib.rs`・`third_party/manifest.toml` | 中（直した） |
| 5 | MAME 由来の部分の著作権者が違い、BSD-3-Clause の本文もない。表記は「R. Belmont、Nicola Salmoria と MAME Team」だが、今の MAME では `m68kmmu.h` が R. Belmont, Hans Ostermeyer, Sven Schnelle、`m68kfpu.cpp` が Karl Stenerud, R. Belmont、`mb87030.cpp` が Sven Schnelle。BSD-3-Clause はソースの再配布に著作権表示と条件の本文を残すことを求める。`src/m40_fpu.goose`（m68kfpu 由来）は MAME の欄に挙がっていなかった | mamedev/mame の各ファイルの先頭 2 行 | 中（直した） |
| 6 | 971ddb2 で「X68030 の機械」の項が消えたが、`src/m30_bus.goose`・`src/x68k_emu.goose` は 971ddb2 で変わっておらず、先頭に arcl（px68k の mem_wrap.c）と同じ振る舞いと書いてある | `git show 971ddb2 --stat`、`src/m30_bus.goose` 3 行 | 中（項を戻した） |
| 7 | XEiJ の名前を挙げた計算が `src/m68k_exec.goose`（MULS・DIVU・DIVS のサイクル数など、XEiJ の関数名つき）、`m68k_mmu`、`x68k_rtc`、`x68k_emu` にある。XEiJ License は派生物を無償で配布することを求めるので、コードの派生物なら GPLv2 と両立しない。どれも短い、ハードウェアの動きを表す式で、危険は低いと見る | 各ソースの「XEiJ」の注記、https://www.stdkmd.net/xeij/license.htm | 低（参照先として表記した。判断は 3 章） |
| 8 | 「クリーンルーム」は、元のコードを見ていない人が仕様だけから書いたという手順の主張。今回の書き直しは、同じリポジトリに元の派生コードがあり、px68k を正本にして突き合わせている。手順としてのクリーンルームを示す記録はない | 971ddb2 の差分、`COMPAT_REPORT.md` | 中（判断は 3 章） |
| 9 | README の 68040 の節に、書き直し前の記述が残っている（「計算は Musashi の SoftFloat を書き直したもの」「arcl もこちらも同じ計算なので、どちらも止まります」）。`src/m40_softfloat.goose` の先頭の記述と食い違う | `README.md` 227・232 行、`README.en.md` 228・233 行 | 低（判断は 3 章） |
| 10 | git の履歴には、FMGEN の元のソース（初期コミットの `src/sound/*.cpp`）と けろぴー由来のコードが残っている。当時の配布は FMGEN・けろぴーの条件（無償、条件の本文を添付）を満たしているので、それ自体は違反ではない | `git log --all -- src/sound/fmgen.cpp` | 低 |

問題が見つからなかったもの: Musashi（MIT、`COPYING.musashi`）、ymfm / neetan（BSD-3-Clause、`COPYING.ymfm` は neetan の LICENSE と同じ）、Sylvia・Olivia（arcl で足された機能）、BIOS・ROM・ディスクイメージ（リポジトリにも履歴にもない。`.gitignore` で除外）、Goose コンパイラ（Apache-2.0、別のプログラム）。

確かめていないこと: 971ddb2 の各ファイルが元のコードから独立しているかを 1 行ずつ比べてはいない（コメントと空行を除いた行の一致は 6〜36%）。`m68k_*`・`x68k_disk`・`x68k_rtc`・`x68k_bridge*` など、971ddb2 が触れていないファイルの書き方の由来も、注記を読んだ範囲です。

## 2. このブランチで直したこと

- `COPYING.mame` を足した（MAME の 3 ファイルの著作権者と BSD-3-Clause の本文）。
- `src/m30_mmu.goose`・`src/m40_fpu.goose`・`src/x68k_spc030.goose` の先頭に、元の MAME のファイルの著作権者と `COPYING.mame` を書いた。
- `THIRD_PARTY_NOTICES.md`: OPM を ymfm / neetan の項へ移し、上流の URL とコミットを書いた。MAME の著作権者をファイルごとに直した。「X68030 の機械」の項を戻した。XEiJ と px68k を「動きを合わせた参照先」として書いた。
- `README.md`・`README.en.md` の権利の節から `COPYING.mame` を指した。

コードの振る舞いは変えていません。

## 3. 判断が要ること

1. GPL-2.0-only か GPL-2.0-or-later か（今の表記は「GPLv2」で、版の後の扱いを書いていない）。
2. 「クリーンルーム」という言い方を残すか、「仕様をもとに書き直した」に変えるか。
3. `port-arcl-features`（と このブランチ）を `main` に入れるか。
4. XEiJ の名前を挙げた計算をそのままにするか、公開の 68000 の資料から書き直すか。
5. README の 68040 の節の古い記述（1 章の 9）を直すか。

## 4. 決まったこと（2026-12-31、Kato）

1. ライセンスは GPL-2.0-or-later。README と `THIRD_PARTY_NOTICES.md` に書いた。`LICENSE` は第 2 版の全文のまま。arcl_windows_x68k で足した部分（Sylvia・Olivia・X68030 の機械）も、作者がこのプロジェクトでは GPL-2.0-or-later とした。
2. 「クリーンルーム」は使わず「仕様をもとに書き直した」と書く。表記、README、各ソースの先頭、`COMPAT_REPORT.md`、`tools/*.py` の説明を直した。
3. `port-arcl-features` と このブランチを `main` に入れる。
4. XEiJ の名前を挙げた計算はそのまま残す（「動きを合わせた参照先」として表示）。
5. README の 68040 の節を直した。`src/m40_softfloat.goose` の割り算と平方根は、unnormal を正規化してから決まった回数で計算するので止まらない（1/0.5 と sqrt(0.5) を unnormal の入力で計算し、終わることと値を確かめた）。
