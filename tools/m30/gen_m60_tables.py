#!/usr/bin/env python3
"""m60_tables.goose を作る (68060 の命令表の差分)。

goose の 68030 / 68040 の命令表 (m30_tables.goose) はそのまま使い、68060 で命令の種類かサイクル数が
違うところだけを上書きする。windows_x68k_mcp の Musashi を M68K_EMULATE_060 でビルドし、68030 と 68060 に
設定して取り出した表から作る:
  opmap30.txt  68030 の命令処理の名前 (m68ki_instruction_jump_table)
  opmap60.txt  68060 の命令処理の名前 (m68ki_060_instruction_jump_table)
  cyc040.bin   68040 のサイクル数 (m68ki_cycles[4])
  cyc060_um.bin 68060 の基本サイクル数。MC68060 User's Manual の表から gen_m60_cycles.py が作る
               (Musashi の 68060 は 68040 の表を使うので、Musashi の表は使わない)
使い方: gen_m60_tables.py opmap30.txt opmap60.txt cyc040.bin cyc060_um.bin > src/m60_tables.goose
"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'gen_m30_tables.py'), encoding='utf-8').read()
g = {}
exec(compile(src.replace('\nmain()', '\n'), 'gen_m30_tables.py', 'exec'), g)
family = g['family']

# 68060 だけの命令処理の名前 -> goose の関数 (m60_ops.goose)
NEW = {'m68ki_060_fpu_disabled': 'fpu60', 'm68ki_060_unimplemented_integer': 'unimpl60',
       'move16_060': 'move16_060', '060_halt': 'halt60', '060_pulse': 'pulse60'}
# 68030 / 68040 と同じ命令処理を使うが、中で 68060 のときだけ動きが変わるもの -> 060 版の関数
INNER = {'chk': 'chk60', 'cas': 'cas60', 'stop': 'stop60', 'rte': 'rte60', 'movec_cr': 'movec60_cr',
         'movec_rc': 'movec60_rc', 'movem_re': 'movem_re60', 'mull': 'mull60', 'divl': 'divl60',
         'cinv_cpush_40': 'cinv_cpush60'}

def fam60(n):
    if n in NEW: return NEW[n]
    f = family(n)
    return INNER.get(f, f)

# 060turbo の MMU で、読んで書き戻す命令 (Musashi060 の m68ki_rmw_read/write と m68ki_lrmw_read/write を使う処理)。
# 1: 読み書きとも RMW、2: ロックした RMW (TAS、CAS、CAS2)、3: 最初の読み込み (元の値) だけ普通で、残りが RMW (ADDX などの -(Ay),-(Ax))。
MEM_EA = ('_ai', '_pi', '_pd', '_di', '_ix', '_aw', '_al', '_pi7', '_pd7')
def rmw60(n):
    f = n.split('_')[0]
    mem = n.endswith(MEM_EA)
    if f in ('abcd', 'sbcd', 'addx', 'subx'): return 3 if '_mm' in n else 0
    if f in ('add', 'and', 'or', 'sub') and '_re_' in n: return 1
    if f in ('eor', 'addi', 'andi', 'ori', 'subi', 'eori', 'addq', 'subq', 'neg', 'negx', 'not', 'nbcd') and mem: return 1
    if f in ('asl', 'asr', 'lsl', 'lsr', 'rol', 'ror', 'roxl', 'roxr') and mem: return 1
    if f in ('bchg', 'bclr', 'bset') and mem: return 1
    if f == 'cas2' or (f in ('cas', 'tas') and mem): return 2
    return 0

def main():
    n30 = [l.split()[1] for l in open(sys.argv[1])]
    n60 = [l.split()[1] for l in open(sys.argv[2])]
    c40 = open(sys.argv[3], 'rb').read()
    c60 = open(sys.argv[4], 'rb').read()
    assert len(n30) == len(n60) == len(c40) == len(c60) == 65536
    over = [None] * 65536
    for i in range(65536):
        f = fam60(n60[i])
        if f != family(n30[i]): over[i] = f
    names = sorted(set(f for f in over if f))
    fid = {f: k + 1 for k, f in enumerate(names)}
    runs = []
    for i in range(65536):
        if not over[i]: continue
        k = fid[over[i]]
        if runs and runs[-1][0] + runs[-1][1] == i and runs[-1][2] == k: runs[-1][1] += 1
        else: runs.append([i, 1, k])
    rruns = []
    for i in range(65536):
        k = rmw60(n60[i])
        if k == 0: continue
        if rruns and rruns[-1][0] + rruns[-1][1] == i and rruns[-1][2] == k: rruns[-1][1] += 1
        else: rruns.append([i, 1, k])
    cruns = []
    for i in range(65536):
        if c40[i] == c60[i]: continue
        if cruns and cruns[-1][0] + cruns[-1][1] == i and cruns[-1][2] == c60[i]: cruns[-1][1] += 1
        else: cruns.append([i, 1, c60[i]])
    out = []
    w = out.append
    w('// 68060 の命令表の差分 (tools/m30/gen_m60_tables.py が作ったもの。手で直さない)。')
    w('//')
    w('// 68030 / 68040 の表 (m30_tables.goose) のうち、68060 で命令の種類かサイクル数が違うところだけを持つ。')
    w('// 命令の種類は windows_x68k_mcp の Musashi (M68K_EMULATE_060) から、サイクル数は MC68060UM の表から作る。')
    w('')
    w('import .m30_bus;')
    w('import .m30_cpu;')
    w('import .m30_ops;')
    w('import .m30_tables;')
    w('import .m60_ops;')
    w('import .m60_fpu;')
    w('namespace m30;')
    w('')
    w('// 上書きする命令の並び: 先頭、個数、種類 (下の dispatch60 の番号)。')
    w('let FAM60: i32[%d] = [%s];' % (3 * len(runs), ', '.join(str(x) for r in runs for x in r)))
    w('')
    w('// 68040 とサイクル数が違う命令の並び: 先頭、個数、68060 のサイクル数 (MC68060UM 第 10 章、gen_m60_cycles.py)。')
    w('let CYC60: i32[%d] = [%s];' % (3 * len(cruns), ', '.join(str(x) for r in cruns for x in r)))
    w('')
    w('// 060turbo の MMU で読んで書き戻す命令の並び: 先頭、個数、種類 (m60_mmu.goose の g_rmw60)。')
    w('let RMW60: i32[%d] = [%s];' % (3 * len(rruns), ', '.join(str(x) for r in rruns for x in r)))
    w('')
    w('var g_fam60: u8[>..] = [];')
    w('var g_rmwtab60: u8[>..] = [];')
    w('var g_tables60 = false;   // g_cyc を 68060 のサイクル数に書き換えている')
    w('')
    w('// CPU を選ぶ。kind: 0 は 68030、1 は 68040、2 は 68060、3 は FPU ありの 68060 (060turbo)。')
    w('fn select_model(kind: i32) {')
    w('    if g_tables60 {')
    w('        // 68060 で書き換えた表を作り直す')
    w('        g_fam.clear();')
    w('        g_cyc.clear();')
    w('        g_tables60 = false;')
    w('    }')
    w('    select_cpu(kind >= 1);')
    w('    g_m60 = kind >= 2;')
    w('    g_m60fpu = kind == 3;')
    w('    sf::g_nan68k = kind == 3;')
    w('    g_mmu60 = kind == 3;')
    w('    if !g_m60 { return; }')
    w('    if g_fam60.len != 65536 {')
    w('        for _ in 65536 { g_fam60.push(0); }')
    w('        var k: i64 = 0;')
    w('        while k < FAM60.len {')
    w('            for i in FAM60[k + 1] { g_fam60[FAM60[k] + i] = FAM60[k + 2] as! u8; }')
    w('            k += 3;')
    w('        }')
    w('    }')
    w('    if g_rmwtab60.len != 65536 {')
    w('        for _ in 65536 { g_rmwtab60.push(0); }')
    w('        var k: i64 = 0;')
    w('        while k < RMW60.len {')
    w('            for i in RMW60[k + 1] { g_rmwtab60[RMW60[k] + i] = RMW60[k + 2] as! u8; }')
    w('            k += 3;')
    w('        }')
    w('    }')
    w('    var k: i64 = 0;')
    w('    while k < CYC60.len {')
    w('        for i in CYC60[k + 1] { g_cyc[CYC60[k] + i] = CYC60[k + 2] as! u8; }')
    w('        k += 3;')
    w('    }')
    w('    g_tables60 = true;')
    w('}')
    w('')
    w('fn dispatch60(c: Cpu30&, m: M68kMMU&, op: i32) {')
    w('    match g_fam60[op] {')
    w('        0 => { dispatch(c, m, op); },')
    for f in names:
        w('        %d => { x_%s(c, m, op); },' % (fid[f], f))
    w('        _ => { illegal(c, m); },')
    w('    }')
    w('}')
    print('\r\n'.join(out) + '\r\n', end='')
    sys.stderr.write('families: %s\nruns %d, cycle runs %d\n' % (names, len(runs), len(cruns)))

main()
