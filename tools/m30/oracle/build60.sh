#!/bin/sh
# windows_x68k_mcp の Musashi (68060 の拡張つき、M68K_EMULATE_060) で 68060 の照合用の実行ファイルと表を作る。
# 使い方: MCP=/path/to/windows_x68k_mcp sh build60.sh [出力先]
# 作るもの: m60 (普通の 68060: FPU なし、MMU なし)、m60f (FPU あり、060turbo の設定)、m40 と m30 (同じ Musashi の 68040 と 68030)、
#           opmap30.txt と opmap60.txt (命令ワードごとの処理の名前)、cyc040.bin と cyc060.bin (サイクル数)。
# 表から src/m60_tables.goose を作る: python3 tools/m30/gen_m60_tables.py opmap30.txt opmap60.txt cyc040.bin cyc060.bin
set -e
: "${MCP:?MCP に windows_x68k_mcp の場所を入れてください}"
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:-$HERE/out60}
mkdir -p "$OUT"
cd "$OUT"
P=$MCP/px68k-libretro-master
M=$P/m68000/musashi
CF="-O1 -w -no-pie -DHAVE_MUSASHI -DPX68K_DUAL_CPU -DM68K_EMULATE_060=1 -I$M -I$MCP/windows -I$P/libretro -I$P/libretro-common/include -I$P/x68k -I$P/m68000"
gcc $CF -c "$M/m68kcpu.c" -o m68kcpu.o
gcc $CF -c "$M/m68kops.c" -o m68kops.o
gcc $CF -c "$M/m68k060_mmu.c" -o m060mmu.o
gcc $CF -c "$M/softfloat/softfloat.c" -o softfloat.o
gcc $CF -c "$MCP/windows/px68k_m68030_fline.c" -o fline.o
LIBS="m68kcpu.o m68kops.o m060mmu.o softfloat.o fline.o -lm"
gcc $CF -DM60 -c "$HERE/harness.c" -o h60.o && gcc -no-pie -o m60 h60.o $LIBS
gcc $CF -DM40 -c "$HERE/harness.c" -o h40.o && gcc -no-pie -o m40 h40.o $LIBS
gcc $CF -c "$HERE/harness.c" -o h30.o && gcc -no-pie -o m30 h30.o $LIBS
# m60f: 060turbo の FPU あり (fpu060_helper を一緒にビルドする)
H=$M/fpu060_helper
CFF="$CF -DM68K_EMULATE_060_FPU=1 -I$H"
gcc $CFF -c "$M/m68kcpu.c" -o f_m68kcpu.o
gcc $CFF -c "$M/m68kops.c" -o f_m68kops.o
gcc $CFF -c "$M/m68k060_mmu.c" -o f_m060mmu.o
gcc -O1 -w -std=gnu11 -I$H/arithmetic -c "$H/core.c" -o f_core.o -I$H
for f in softfloat softfloat_decimal softfloat_fpsp; do gcc -O1 -w -std=gnu11 -I$H/arithmetic -c "$H/arithmetic/$f.c" -o f_$f.o; done
gcc $CFF -DM60 -DM60F -c "$HERE/harness.c" -o h60f.o
gcc -no-pie -o m60f h60f.o f_m68kcpu.o f_m68kops.o f_m060mmu.o softfloat.o fline.o f_core.o f_softfloat.o f_softfloat_decimal.o f_softfloat_fpsp.o -lm
for p in dumpjt60 dumpcyc60 dumpcyc; do gcc $CF -include stdlib.h -c "$HERE/$p.c" -o $p.o && gcc -no-pie -o $p $p.o $LIBS; done
./dumpcyc > /dev/null      # cyc030.bin cyc040.bin
./dumpcyc60 > /dev/null    # cyc060.bin
./dumpjt60 > jt30.txt
J60=1 ./dumpjt60 > jt60.txt
nm dumpjt60 | grep ' [tT] m68k_op_\| [tT] m68ki_060' > syms.txt
python3 - <<'PY'
names = {}
for l in open('syms.txt'):
    a, _, s = l.split(); names[int(a, 16)] = s.replace('m68k_op_', '')
for src, dst in (('jt30.txt', 'opmap30.txt'), ('jt60.txt', 'opmap60.txt')):
    with open(dst, 'w') as f:
        for l in open(src):
            op, a = l.split(); f.write('%s %s\n' % (op, names.get(int(a, 16), '?')))
PY
echo "作成: $OUT/m60 $OUT/m40 $OUT/m30 $OUT/opmap30.txt $OUT/opmap60.txt $OUT/cyc040.bin $OUT/cyc060.bin"
