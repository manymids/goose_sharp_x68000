# 68040 の FPU の部品の照合道具

`src/m40_softfloat.goose`（拡張倍精度の計算）と `src/m40_decimal.goose`（パック 10 進数のための倍精度と 10 進の文字列の変換）を、arcl_windows_x68k の Musashi が使う SoftFloat と glibc に比べるための道具です。エミュレータの実行には要りません。FPU の命令そのものは [tools/m30/](../m30/README.md) の `t_m40_fpu.py` で Musashi と比べます。

## 使い方

```sh
ARCL=/path/to/arcl_windows_x68k sh tools/m30/oracle/build.sh   # Musashi の softfloat.o を作る
sh tools/m40/build.sh                    # tools/m40/out/ に sf_oracle, sf_harness, dec_oracle, dec_harness
python3 tools/m40/t_softfloat.py 1 20000 # 種 試験数
python3 tools/m40/t_decimal.py 1 20000
```

- `t_softfloat.py`: 加減乗除、剰余、平方根、整数・単精度・倍精度との変換を、4 つの丸めの向きで比べます。指数が 0 でなく整数ビットが 0 の数（unnormal）は割り算と平方根に渡しません（Musashi の SoftFloat はその計算が終わらないことがあります）。
- `t_decimal.py`: Musashi がパック 10 進数から作る形の文字列の読み取り（`sscanf("%le")`）と、倍精度の `sprintf("%.16e")` を比べます。どちらもちょうど半分の値の丸め（最近接偶数）を含みます。

## 結果（2026-12-22）

- 拡張倍精度の計算: 約 21 万件で差 0（デバッグビルドを含む）。わざと丸めを 1 か所変えると差が出ることも確かめました。
- 10 進の変換: 約 2.3 万件で差 0。丸めを変えると差が出ることも確かめました。
