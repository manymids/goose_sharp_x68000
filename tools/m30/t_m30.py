#!/usr/bin/env python3
"""t_m30.py N [SEED] [OPMASK OPMATCH]: N 個の 1 命令試験を Musashi (oracle) と Goose (harness) に流して比べる。"""
import random, subprocess, sys, os
N = int(sys.argv[1]); SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
FILT = (int(sys.argv[3], 16), int(sys.argv[4], 16)) if len(sys.argv) > 4 else None
ORACLE = os.environ.get('ORACLE', 'tools/m30/oracle/out/m30')
GOOSE = os.environ.get('G30', 'tools/m30/out/t30')
names = [l.split()[1] for l in open(os.environ.get('OPMAP', os.path.join(os.path.dirname(ORACLE), 'opmap.txt')))]
M60F = os.environ.get('M60F') == '1'   # FPU ありの 68060 (060turbo。照合プログラムは m60f、Goose は --m60f)
M60 = os.environ.get('M60') == '1' or M60F   # 68060 (照合プログラムは windows_x68k_mcp の Musashi を -DM60、Goose は --m60)
M40 = os.environ.get('M40') == '1' or M60   # 68040 (照合プログラムは -DM40、Goose は --m40)
X = 36 if M60 else 34 if M40 else 0
EXCLUDE = set() if os.environ.get('FPU') == '1' or not M40 or M60 else {'040fpu0_32', '040fpu1_32'}
ops = [i for i in range(65536) if names[i] not in EXCLUDE and (FILT is None or (i & FILT[0]) == FILT[1])]
r = random.Random(SEED)
def rv():
    k = r.random()
    if k < 0.15: return r.choice([0, 1, 0xFFFFFFFF, 0x80000000, 0x7FFFFFFF, 0xFFFF, 0x8000, 0x7FFF, 0xFF, 0x80])
    if k < 0.35: return r.randrange(0, 64)
    if k < 0.45: return (-r.randrange(1, 64)) & 0xFFFFFFFF
    return r.getrandbits(32)
def ext():
    k = r.random()
    if k < 0.3: return r.randrange(0, 0x100)
    if k < 0.4: return (r.getrandbits(16) & 0xF000) | r.choice([0x0100, 0x0110, 0x0120, 0x0130, 0x0121, 0x0132, 0x0163, 0x01F7]) | r.getrandbits(3)
    return r.getrandbits(16)
def mmu_state():
    en = r.random() < float(os.environ.get('MMU', '0.2'))
    ps = r.randrange(8, 16); is_ = r.randrange(0, 8)
    left = 32 - ps - is_
    parts = []
    while left > 0 and len(parts) < 4:
        b = r.randrange(1, min(15, left) + 1) if len(parts) < 3 else left
        if b > 15: break
        parts.append(b); left -= b
    parts += [0] * (4 - len(parts))
    tc = (0x80000000 if en else r.getrandbits(1) << 31) | (r.getrandbits(1) << 25) | (ps << 20) | (is_ << 16) | (parts[0] << 12) | (parts[1] << 8) | (parts[2] << 4) | parts[3]
    if not en and r.random() < 0.2: tc = r.getrandbits(32) & 0x7FFFFFFF
    def lim(): return (r.getrandbits(32) & ~3) | r.choice([0, 1, 2, 3, 2, 3])
    def tt(): return r.getrandbits(32) & ~(0 if r.random() < 0.3 else 0x8000)
    if M40:
        tc = (r.getrandbits(32) & ~0x8000) | (0x8000 if en else 0)
    return [tc, lim(), r.getrandbits(32), lim(), r.getrandbits(32), tt(), tt(), r.getrandbits(16), 1 if en else 0]
def tt40():
    v = r.getrandbits(32)
    if r.random() < 0.7: v &= ~0x8000
    return v
def fx80():
    k = r.random()
    if k < 0.1: return [r.choice([0, 0x8000, 0x7FFF, 0xFFFF]), r.choice([0, 0x80000000, 0xC0000000, 0xFFFFFFFF, 0x40000000]), r.choice([0, 0xFFFFFFFF])]
    if k < 0.5:  # 小さな整数・普通の数
        e = 0x3FFF + r.randrange(-40, 40)
        return [e | (r.getrandbits(1) << 15), 0x80000000 | r.getrandbits(31), r.choice([0, r.getrandbits(32)])]
    if k < 0.6: return [r.getrandbits(1) << 15, r.getrandbits(32) & 0x7FFFFFFF, r.getrandbits(32)]   # 非正規化数
    return [r.getrandbits(16), r.getrandbits(32), r.getrandbits(32)]
def m40_state():
    fpcr = r.getrandbits(32) & (0x0000FFF0 if r.random() < 0.5 else 0xFFFFFFFF)
    v = [r.getrandbits(32), r.getrandbits(32), tt40(), tt40(), tt40(), tt40(), r.getrandbits(32), fpcr, r.getrandbits(32), r.getrandbits(32)]
    for _ in range(8): v += fx80()
    if M60: v += [r.getrandbits(32), r.getrandbits(32)]   # PCR, BUSCR
    return v
tests = []
for i in range(N):
    op = r.choice(ops)
    st = [r.getrandbits(32)] + [rv() for _ in range(8)] + [r.getrandbits(32) & ~1 if r.random() < 0.7 else r.getrandbits(32) for _ in range(7)]
    st += [r.getrandbits(32) & ~1 for _ in range(3)]
    sr = r.getrandbits(16) & 0xF71F
    if r.random() < 0.5: sr |= 0x2000
    if M60 and r.random() < float(os.environ.get('TRACE', '0')): sr |= 0x8000   # 68060 は T1 のトレースを扱う
    else: sr &= 0x3FFF  # トレースはどちらも扱わない
    pc = r.getrandbits(32) & ~1
    if r.random() < float(os.environ.get('ODD', '0.01')): pc |= 1
    st += [sr, pc, r.getrandbits(32) & ~3, r.getrandbits(3), r.getrandbits(3), r.getrandbits(32), r.getrandbits(32)]
    code = [op] + [ext() for _ in range(9)]
    if os.environ.get('MODE') == 'rte':
        # スタックをコードの直後に置き、フォーマットを選んだ RTE のフレームを読ませる
        code = [0x4E73] + [r.getrandbits(16) for _ in range(60)]
        fmt = r.choice([0, 0, 1, 2, 3, 4, r.getrandbits(4)] if M60 else [0, 0, 1, 2, 10, 11, r.getrandbits(4)])
        code[1] = r.getrandbits(16) & 0xF71F
        code[4] = (fmt << 12) | (r.getrandbits(12) & 0xFFC)
        if fmt == 1:
            code[1] |= 0x2000
            code[5] = r.getrandbits(16) & 0xF71F | 0x2000
            code[8] = (r.choice([0, 2]) << 12)
        st[-7] = st[-7] | 0x2000
        st[-6] = pc
        for k in (16, 17, 18): st[k] = pc + 2

    # FAULT: アドレスレジスタを失敗の窓 ($BEEFxxxx バスエラー、$BEEDxxxx アドレスエラー、$BEEBxxxx 書き込みだけバスエラー) に向ける
    if r.random() < float(os.environ.get('FAULT', '0')):
        for k in r.sample(range(9, 16), r.randrange(1, 4)):
            st[k] = (r.choice([0xBEEF, 0xBEED, 0xBEEB]) << 16) | (r.getrandbits(16) & ~1)
    if r.random() < float(os.environ.get('FAULTPC', '0')):
        st[-6] = pc = (r.choice([0xBEEF, 0xBEED]) << 16) | (r.getrandbits(16) & ~1)
    irq = r.randrange(1, 8) if r.random() < float(os.environ.get('IRQ', '0')) else 0
    vec = r.choice([0, 0, r.randrange(0, 256)])
    mmu = mmu_state()
    if M40: mmu += m40_state()
    tests.append(' '.join('%x' % v for v in st) + ' %x %x ' % (irq, vec) + ' '.join('%x' % x for x in mmu) + ' %x ' % len(code) + ' '.join('%x' % w for w in code))
def run(binary, lines, args=[]):
    """1 行ずつ結果を返す。500 行ずつ流し、時間内に終わらなければ半分に分けて、止まる行を None にする
    (68040 の Musashi は unnormal の割り算・平方根で終わらないことがある。例外のあとに続けて動かす命令でも起きる)。"""
    out = [None] * len(lines)
    def go(lo, hi):
        if lo >= hi: return
        try:
            res = subprocess.run([binary] + args, input='\n'.join(lines[lo:hi]) + '\n', capture_output=True, text=True,
                                 timeout=max(10, (hi - lo) * 0.05)).stdout.split('\n')
            if len(res) - 1 < hi - lo and hi - lo > 1:
                # 途中で落ちた (照合プログラムの Musashi060 の MMU の試作は、まれに落ちる): 半分に分けて落ちる行を None にする
                mid = (lo + hi) // 2; go(lo, mid); go(mid, hi); return
            for i in range(hi - lo): out[lo + i] = res[i] if i < len(res) and res[i] != '' else None
        except subprocess.TimeoutExpired:
            if hi - lo == 1: return
            mid = (lo + hi) // 2; go(lo, mid); go(mid, hi)
    for s0 in range(0, len(lines), 500): go(s0, min(len(lines), s0 + 500))
    return out
a = run(ORACLE, tests)
keep = [i for i in range(len(tests)) if a[i] is not None]
hang = len(tests) - len(keep)
tests = [tests[i] for i in keep]; a = [a[i] for i in keep]
b = run(GOOSE, tests, ['--m60f'] if M60F else ['--m60'] if M60 else ['--m40'] if M40 else [])
b = [x if x is not None else 'HANG' for x in b]
FIELDS = ['d0','d1','d2','d3','d4','d5','d6','d7','a0','a1','a2','a3','a4','a5','a6','a7','usp','isp','msp','sr','pc','vbr','sfc','dfc','cacr','caar','cyc','nw','tc','crpl','crpa','srpl','srpa','tt0','tt1','mmusr','pmmu']
if M40:
    FIELDS += ['urp','srp','itt0','itt1','dtt0','dtt1','mmusr40','fpcr','fpsr','fpiar'] + ['fp%d%s' % (i, x) for i in range(8) for x in ('e', 'h', 'l')]
if M60:
    FIELDS += ['pcr', 'buscr']
bad = {}
# 既知の違い: X68030 の 68030 は XEiJ に合わせて MC68EC030 (FPU なし、PMMU なし) にしたので、F ラインの命令
# (FPU とほかのコプロセッサは F ライン例外、PMOVE は MMU のレジスタを持たない) は arcl の Musashi と合わない。
known = {}
def known_difference(op):
    if M40 or (op & 0xF000) != 0xF000: return None
    return 'F-line, no FPU (XEiJ)' if ((op >> 9) & 7) != 0 else 'PMOVE, 68EC030 (XEiJ)'
def no_msp(line):
    # 68060 に MSP はない。照合プログラムの MSP は前の試験の残り (Musashi の sp[6]) なので比べない。
    # サイクル数も比べない: Musashi の 68060 は 68040 の表を使い、goose は MC68060UM の表を使う
    # (goose の 68060 のサイクル数は test_core の test_m60_cycles で表の値と比べる)。
    f = line.split()
    if len(f) > 18: f[18] = '-'
    if len(f) > 26: f[26] = '-'
    return ' '.join(f)
if M60:
    a = [x if x in (None, 'skip') else no_msp(x) for x in a]
    b = [no_msp(x) for x in b]
for i, t in enumerate(tests):
    if a[i] == b[i]: continue
    if a[i] == 'skip': continue
    op = int(t.split()[38 + X], 16)
    why = known_difference(op)
    # 060turbo: FPU の命令の読み書きが失敗すると、照合プログラムの Musashi060 は「やり直せない」として PC を命令の
    # 先頭に戻して止まる (試験のバスは RAM と知らせないため。エミュレータの本体では RAM なら普通のアクセスエラー)。
    # goose はアクセスエラーにする。
    if M60F and (op & 0xF000) == 0xF000 and a[i].split()[20] == t.split()[20] and b[i].split()[20] != t.split()[20]: why = 'FPU fault, Musashi060 fail-stop'
    if why:
        known[why] = known.get(why, 0) + 1
        continue
    n = names[op]
    fa, fb = a[i].split(), b[i].split()
    diff = [FIELDS[k] if k < len(FIELDS) else 'mem' for k in range(max(len(fa), len(fb))) if k >= len(fa) or k >= len(fb) or fa[k] != fb[k]]
    bad.setdefault(n, []).append((t, a[i], b[i], diff))
print('tests', len(tests), 'oracle-hang', hang, 'mismatch', sum(len(v) for v in bad.values()), 'handlers', len(bad))
for why, count in sorted(known.items()): print('known difference: %-24s %d' % (why, count))
for n, lst in sorted(bad.items(), key=lambda kv: -len(kv[1]))[:int(os.environ.get('SHOW', '25'))]:
    t, x, y, d = lst[0]
    print('%-22s %4d  diff=%s' % (n, len(lst), ','.join(sorted(set(d), key=d.index))[:60]))
    if os.environ.get('V'):
        print('   in :', t); print('   mus:', x); print('   goo:', y)
