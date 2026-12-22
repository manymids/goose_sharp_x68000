#!/usr/bin/env python3
"""dumpjt の出力 (命令ワード と 処理のアドレス) と nm の結果から、命令ワードごとの処理名の表を作る。"""
import sys
names = {}
for line in open(sys.argv[2]):
    addr, _, sym = line.split()
    names[int(addr, 16)] = sym[len('m68k_op_'):]
for line in open(sys.argv[1]):
    op, addr = line.split()
    print(op, names.get(int(addr, 16), '?'))
