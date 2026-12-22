#!/bin/sh
# arcl_windows_x68k の Musashi (68030 設定) で照合用の実行ファイルと表を作る。
# 使い方: ARCL=/path/to/arcl_windows_x68k sh build.sh [出力先]
set -e
: "${ARCL:?ARCL に arcl_windows_x68k の場所を入れてください}"
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$HERE/out}
mkdir -p "$OUT"
cd "$OUT"
M=$ARCL/px68k-libretro/m68000/musashi
CF="-O1 -w -no-pie -DHAVE_MUSASHI -DPX68K_DUAL_CPU -I$M -I$ARCL/windows -I$ARCL/px68k-libretro/libretro -I$ARCL/px68k-libretro/libretro-common/include -I$ARCL/px68k-libretro/x68k -I$ARCL/px68k-libretro/m68000"
gcc $CF -c "$M/m68kcpu.c" -o m68kcpu.o
gcc $CF -c "$M/m68kops.c" -o m68kops.o
gcc $CF -c "$M/softfloat/softfloat.c" -o softfloat.o
gcc $CF -c "$ARCL/windows/px68k_m68030_fline.c" -o fline.o
for p in harness dumpjt dumpcyc; do
  gcc $CF -c "$HERE/$p.c" -o $p.o
  gcc -no-pie -o $p $p.o m68kcpu.o m68kops.o softfloat.o fline.o -lm
done
mv harness m30
# 68040 (--cpu 68040) の照合用
gcc $CF -DM40 -c "$HERE/harness.c" -o harness40.o
gcc -no-pie -o m40 harness40.o m68kcpu.o m68kops.o softfloat.o fline.o -lm
./dumpcyc > /dev/null
./dumpjt > jt.txt
nm dumpjt | grep ' m68k_op_' > syms.txt
python3 "$HERE/opmap.py" jt.txt syms.txt > opmap.txt
echo "作成: $OUT/m30 $OUT/m40 $OUT/opmap.txt $OUT/cyc030.bin $OUT/cyc040.bin"
