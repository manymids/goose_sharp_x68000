#!/bin/sh
# 68040 の FPU の部品の照合用プログラムを tools/m40/out/ に作る。
# 先に tools/m30/oracle/build.sh で Musashi の softfloat.o (tools/m30/oracle/out/) を作っておく。
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/../../src
OUT=$HERE/out
SF=$HERE/../m30/oracle/out/softfloat.o
mkdir -p "$OUT"
gcc -O1 -w -no-pie "$HERE/sf_oracle.c" "$SF" -o "$OUT/sf_oracle"
gcc -O1 "$HERE/dec_oracle.c" -o "$OUT/dec_oracle"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cp "$SRC"/m40_softfloat.goose "$SRC"/m40_decimal.goose "$HERE"/sf_harness.goose "$HERE"/dec_harness.goose "$TMP"/
goose build "$TMP/sf_harness.goose" -o "$OUT/sf_harness"
goose build "$TMP/dec_harness.goose" -o "$OUT/dec_harness"
