# Goose Sharp X68000（GPLv2 クリーンルーム版）互換検証レポート

- 検証日：2026-12-30
- 対象ビルド：`arcl_windows_x68k_goose.exe` / `test_core.exe`（GPLv2 クリーンルーム置換後）
- 正本（オラクル）：`E:\OSS\goose\arcl_windows_x68k\windows\build\arcl_windows_x68k.exe`（px68k ARCL）
- 検証スクリプト：`tools/compat_suite.py`

## 1. 検出・修正した不具合（本検証および直前修正分）

1. **FDC `SENSE_INT` の `st0` リセット漏れ & `$E94005`/`$E94007` 分離**（`src/x68k_fdc.goose`）
   - `READ_DATA` 等の結果相後に `st0 = 0x80`（Invalid Command）へ戻らず、直後の `SENSE_INT` が結果バッファの `ST1` をシリンダ番号で上書きし、Human68k がライトプロテクト誤検知（エラー `0x700D`）していた不具合を修正。
2. **MFP `GPIP` bit 7（HSYNC）張り付き**（`src/x68k_mfp.goose`）
   - 走査線内現在サイクル `line_cycles` の代わりに走査線長 `hsync_clk` を比較していたため HSYNC が常に High に張り付き、Human68k スクロールおよび `CH68_101.2HD` 起動がハングしていた不具合を修正。
3. **PPU Cynthia BG マップ先頭・タイルサイズ・位置補正・GVRAM 優先順位**（`src/x68k_ppu.goose`）
   - BG Area 0/1 を `$EBC000`/`$EBE000` へ修正、8×8/16×16 判定ビット修正、Cynthia 表示位置補正追加、16色4面/256色2面 GVRAM 優先順位・有効ビット修正（`OH10_5.XDF` のゴミタイル解消）。
4. **X68030 DMAC Ch2 自動リクエスト転送の自己診断エラー `Error $0005`**（`src/x68k_dma_bus.goose`）
   - メモリ間自動リクエスト転送が 0 サイクルで一括完了して MFP Timer C/D 差分 0 → `DIVU #0` 例外になっていた問題を、自動リクエスト時は 1 要素/命令で進行するよう修正（Mercury 外部リクエスト時の一括転送は維持）。
5. **OPM / ADPCM 音声の 3 不具合と正本較正**（`src/x68k_dmac.goose` / `src/x68k_adpcm.goose` / `src/x68k_opm.goose`）
   - `x68k_dmac.goose` (`adpcm_raise`)：ADPCM Ch3 完了時に `adpcm_vec` と `int_pending` の両方を立てて割り込みが 2 回連続発火していた問題を修正（超連射68K の効果音即キャンセル・SION II の ADPCM 欠落を解消）。
   - `x68k_adpcm.goose` (`decode_nibble`)：線形補間係数が負値になり波形が逆方向へオーバーシュートしていた問題を単調補間へ修正し、出力ゲインを `interp * 13` へ較正（正本比 −0.13 dB 一致）。
   - `x68k_opm.goose` (`op_compute_noise_volume` / `mix`)：ch7 ノイズの線形減衰＋`EG_QUIET` 未判定バグを `attenuation_to_volume` へ修正し、ミックスシフトを `>> 14` へ較正（正本比 −0.05 dB 一致）。

## 2. 実ソフト画面・操作比較（正本 vs Goose 版）

| ソフト | 媒体 | 解像度（Goose / 正本） | 進行・目視確認 | 数値メモ |
|---|---|---|---|---|
| Human68k 3.02 (68000) | `HUMAN302.XDF` | 768×512 / 768×512 | `DIR`×2 スクロール・`A>` 正常 | 点灯ピクセル **27,640 / 27,640 完全一致**、MAE 0.09 |
| Space Harrier | `Space Harrier.hdm` | 256×240 / 256×240 | タイトル〜プレイ画面・スプライト・色一致 | 点灯ピクセル **60,325 / 60,325 完全一致**、MAE 1.71 |
| 沙羅曼蛇 | `Salamander.hdm` | 256×256 / 256×256 | タイトル・ロゴ・クレジット投入一致 | MAE 0.90（`PRESS START` 点滅差のみ） |
| SION II | `OH10_5.XDF` | 256×256 / 256×256 | 3D 導入・STAR CHART・タイトル・プレイ一致 | 一致率 87.9〜99.0%、MAE 0.86（プレイ場面） |
| 超連射68K | `CH68_101.2HD` | 256×256 / 256×256 | BGM 読み込み→デモ→Stage 1 プレイ正常 | FDC 高速化により同フレームで Goose が先行 |
| Final Fight | `Final Fight.hdf` | 384×224 / 384×224 | SASI HDD 起動→導入→キャラ選択画面（GUY/CODY/HAGGAR）正常 | 384×224 スプライト/BG 正常描画 |
| DOOM Shareware | `XDOOM.HDF` | 65536色グラフィック | SASI HDD 起動→DOOM タイトル画面正常 | PNG 59,708 B |

※MAE 0.09〜1.71 の微小差は、RGB555I → RGB888 の 1〜2 LSB スケーリング方式の違いによるもので、形状・配色は目視一致。

## 3. 音声オラクル比較（XNR `sound.py` 相当の単体 20 ケース＋実ゲーム発音同期比較）

### 3-1. OPM / ADPCM 単体 20 ケース直接クロスマッチ（`tools/audio_oracle_check.py --cases 20 --seed 1`）

| 種別 | 件数 | 音量差中央値 (Goose − 正本) | スペクトル相関中央値 (`tones`) | 備考 |
|---|---:|---:|---:|---|
| OPM `plain` | 8 | **−0.05 dB** | **0.9859** | `DT2=2` の 2 件は ymfm(500) vs fmgen(505) の既知 8 セント差 |
| OPM `lfo` | 4 | **+0.20 dB** | **0.9726** | 外れ値 0 件 |
| OPM `noise` (ch7) | 4 | **+0.41 dB** | **0.9638** | キーオフ後の減衰無音化を `test_core` で保証 |
| ADPCM (MSM6258V) | 4 | **−0.13 dB** | **0.9987** | 全分周・CT1 半速対応、無音時 DC=0 へ減衰 |

### 3-2. 実ゲーム発音同期比較（無音時 FAIL ゲート付き・DC 除去 AC RMS）

| ソフト | Goose AC RMS (DC) | 正本 AC RMS (DC) | スペクトル相関 | 備考 |
|---|---:|---:|---:|---|
| SION II (`OH10_5.XDF`) | −21.49 dB (+0.0045) | −18.89 dB (−0.3708) | **0.8282** | ΔAC = −2.60 dB（正本は MSM6258 の DC オフセット大） |
| 超連射68K (`CH68_101.2HD`・ショット連射) | −23.30 dB (−0.0004) | −10.19 dB (−0.2286) | **0.9015** | 無音区間 −140.0 dB（完全無音）、Ch3 ADPCM 正常 |

## 4. 68030 / 68040（SoftFloat クリーンルーム置換）・SCSI 起動

| テスト項目 | 結果 | 詳細 |
|---|---|---|
| `HUMAN302.XDF --cpu 68040` | **合格** | Human68k 3.02 + `IOCS.X` → `A>` 到達、`DIR` 正常 |
| `SCSI_HDD.HDS --cpu 68030` | **合格** | DMAC 修正後、X68030 IPLROM 1.6 自己診断突破 → `TwentyOne Ver 1.36c` → `A>` 到達 |
| `SCSI_HDD.HDS --cpu 68040` | **合格** | `TwentyOne Ver 1.36c` → `A>` 到達 |
| `test_core.exe`（68040 FPU / SoftFloat・OPM ノイズ・ADPCM 単調補間・Ch3 単発 IRQ 含む全単体試験） | **合格** | **582 / 582 checks passed** |

## 5. ステート保存・復元決定性（`arcl_save_state` / `arcl_load_state`）

ゲーム途中でスロット 1 に保存→120 フレーム進行（A）→ロード→再度 120 フレーム進行（B）を比較：

| ソフト | ステートサイズ | 画面一致率（A vs B） | 差分ピクセル | 音声 ΔdB / スペクトル相関 |
|---|---:|---:|---:|---|
| Space Harrier (`Space Harrier.hdm`) | 15,927,183 B | **100.00 %** | **0 / 61,440** | 0.00 dB |
| 超連射68K (`CH68_101.2HD`) | 15,927,183 B | **100.00 %** | **0 / 65,536** | **0.00 dB / 1.0000**（Peak 0.3446 一致） |
