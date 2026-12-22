#!/usr/bin/env python3
"""m30_tables.goose を作る。

arcl_windows_x68k の Musashi を 68030 に設定して取り出した 2 つの表から作る:
  opmap.txt   命令の最初のワード (0000-FFFF) ごとの Musashi の命令処理の名前
  cyc030.bin  命令の最初のワードごとの 68030 のサイクル数 (m68ki_cycles[3])
  cyc040.bin  同じく 68040 のサイクル数 (m68ki_cycles[4])。命令の種類は 68030 と同じ表を使う
使い方: gen_m30_tables.py opmap.txt cyc030.bin cyc040.bin > src/m30_tables.goose
"""
import re, sys

EA = r'(ai|pi|pi7|pd|pd7|di|ix|aw|al|pcdi|pcix|i|a|d)'
CC = r'(t|f|hi|ls|cc|cs|ne|eq|vc|vs|pl|mi|ge|lt|gt|le)'

def family(n):
    if n in ('1010', '1111'): return 'line' + n
    n = re.sub(r'_mm_(ax7|ay7|axy7)$', '_mm', n)
    n = re.sub(r'_(ax7|ay7|axy7|a7)$', '', n)
    n = re.sub(r'_' + EA + r'$', '', n)
    n = re.sub(r'_' + EA + r'$', '', n)
    if re.match(r'b(hi|ls|cc|cs|ne|eq|vc|vs|pl|mi|ge|lt|gt|le)_(8|16|32)$', n): return 'bcc'
    if re.match(r'db' + CC + r'_16$', n): return 'dbcc'
    if re.match(r's' + CC + r'_8$', n): return 'scc'
    if re.match(r'trap' + CC + r'(_16|_32)?$', n): return 'trapcc'
    n = re.sub(r'_(8|16|32)(?=_|$)', '', n)
    m = re.match(r'(asl|asr|lsl|lsr|rol|ror|roxl|roxr)(_.*)?$', n)
    if m: return m.group(1)
    return n

ALPHA = '0123456789abcdefghijklmnopqrstuv'
def b32(v, n):
    s = ''
    for _ in range(n):
        s = ALPHA[v & 31] + s; v >>= 5
    assert v == 0
    return s

def main():
    names = [l.split()[1] for l in open(sys.argv[1])]
    cyc = open(sys.argv[2], 'rb').read()
    cyc40 = open(sys.argv[3], 'rb').read()
    assert len(names) == 65536 and len(cyc) == 65536 and len(cyc40) == 65536
    runs40 = []
    for i in range(65536):
        if cyc[i] == cyc40[i]: continue
        if runs40 and runs40[-1][0] + runs40[-1][1] == i and runs40[-1][2:] == [cyc[i], cyc40[i]]: runs40[-1][1] += 1
        else: runs40.append([i, 1, cyc[i], cyc40[i]])
    fams = [family(n) for n in names]
    order = sorted(set(fams))
    fid = {f: i for i, f in enumerate(order)}
    runs = []
    for i in range(65536):
        k = (fid[fams[i]], cyc[i])
        if runs and runs[-1][0] == k: runs[-1][1] += 1
        else: runs.append([k, 1])
    data = ''.join(b32(f, 2) + b32(c, 2) + b32(n, 4) for (f, c), n in runs)
    out = []
    w = out.append
    w('// 68030 の命令表 (tools/gen_m30_tables.py が作ったもの。手で直さない)。')
    w('//')
    w('// 命令の最初のワードごとに、命令の種類 (m30_ops.goose の x_ で始まる関数) と、Musashi の 68030 の')
    w('// サイクル数を持つ。arcl_windows_x68k の Musashi から取り出した表を連長圧縮した文字列から作る。')
    w('// 1 つの並びは 8 文字: 種類 2 文字、サイクル 2 文字、長さ 4 文字 (どれも 32 進)。')
    w('')
    w('import .m30_bus;')
    w('import .m30_cpu;')
    w('import .m30_ops;')
    w('namespace m30;')
    w('')
    w('var g_fam: u8[>..] = [];')
    w('var g_cyc: u8[>..] = [];')
    w('')
    w('fn b32(s: const u8[:], at: i64, n: i64) -> i32 {')
    w('    var v: i32 = 0;')
    w('    for i in n {')
    w('        let ch: i32 = s[at + i];')
    w("        v = v * 32 + (if ch <= 57 { ch - 48 } else { ch - 87 });")
    w('    }')
    w('    return v;')
    w('}')
    w('')
    w('// 表を作る (最初の 1 回だけ)。')
    w('fn init_tables() {')
    w('    if g_fam.len == 65536 { return; }')
    w('    let s = TABLE;')
    w('    var at: i64 = 0;')
    w('    while at < s.len {')
    w('        let f = b32(s, at, 2);')
    w('        let cy = b32(s, at + 2, 2);')
    w('        let n = b32(s, at + 4, 4);')
    w('        for _ in n {')
    w('            g_fam.push(f as! u8);')
    w('            g_cyc.push(cy as! u8);')
    w('        }')
    w('        at += 8;')
    w('    }')
    w('}')
    w('')
    w('// 68030 と 68040 でサイクル数が違う命令: 先頭、個数、68030、68040 の並び。')
    w('let CYC40: i32[%d] = [%s];' % (4 * len(runs40), ', '.join(str(x) for r in runs40 for x in r)))
    w('')
    w('// 68030 と 68040 を切り替える (g_m40 と命令表のサイクル数)。')
    w('fn select_cpu(m40: bool) {')
    w('    init_tables();')
    w('    g_m40 = m40;')
    w('    var k: i64 = 0;')
    w('    while k < CYC40.len {')
    w('        let cy = if m40 { CYC40[k + 3] } else { CYC40[k + 2] };')
    w('        for i in CYC40[k + 1] { g_cyc[CYC40[k] + i] = cy as! u8; }')
    w('        k += 4;')
    w('    }')
    w('}')
    w('')
    w('inline fn op_cycles(op: i32) -> i32 { return g_cyc[op]; }')
    w('')
    w('fn dispatch(c: Cpu30&, m: M68kMMU&, op: i32) {')
    w('    match g_fam[op] {')
    for f in order:
        w('        %d => { x_%s(c, m, op); },' % (fid[f], f))
    w('        _ => { illegal(c, m); },')
    w('    }')
    w('}')
    w('')
    w('let TABLE: const u8[:] = "' + data[:0] + '"')
    # split long string into concatenated pieces? keep one literal
    out[-1] = 'let TABLE = "' + data + '";'
    print('\r\n'.join(out) + '\r\n', end='')

main()
