#!/bin/sh
# 68030 コアの照合用ハーネス (t30) を作る。src の m30_*.goose と harness/ を一時フォルダに集めてビルドする。
# 使い方: sh tools/m30/build_harness.sh [--debug]
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/../../src
OUT=$HERE/out
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cp "$SRC"/m30_cpu.goose "$SRC"/m30_ops.goose "$SRC"/m30_tables.goose "$SRC"/m30_mmu.goose "$SRC"/m40_fpu.goose "$SRC"/m40_softfloat.goose "$SRC"/m40_decimal.goose "$SRC"/m60_ops.goose "$SRC"/m60_tables.goose "$SRC"/m60_fpu.goose "$SRC"/m60_mmu.goose "$TMP"/
cp "$HERE"/harness/t30.goose "$HERE"/harness/m30_bus.goose "$TMP"/
mkdir -p "$OUT"
if [ "$1" = "--debug" ]; then
  goose build --debug "$TMP/t30.goose" -o "$OUT/t30_dbg"
else
  goose build "$TMP/t30.goose" -o "$OUT/t30"
fi
