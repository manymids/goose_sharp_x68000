#!/usr/bin/env python3
"""t_m40_fpu.py N [SEED]: 68040 の FPU の命令 ($F200-$F3FF) を意味のある拡張ワードで作り、Musashi (oracle の m40) と
Goose (harness の t30 --m40) に流して比べる。パック 10 進数はコードの後ろに正しい BCD を置いて読ませ、Musashi が
文字列の外を読む k の場合は作らない。Musashi 自身が終わらない試験 (unnormal の割り算・平方根) は外して数える。"""
import random, subprocess, sys, os
N = int(sys.argv[1]); SEED = int(sys.argv[2]) if len(sys.argv) > 2 else 1
FILT = (int(sys.argv[3], 16), int(sys.argv[4], 16)) if len(sys.argv) > 4 else None
ORACLE = os.environ.get('ORACLE', 'tools/m30/oracle/out/m40')
GOOSE = os.environ.get('G30', 'tools/m30/out/t30')
names = [l.split()[1] for l in open(os.environ.get('OPMAP', os.path.join(os.path.dirname(ORACLE), 'opmap.txt')))]
M40 = True   # 68040 (照合プログラムは -DM40、Goose は --m40)
M60F = os.environ.get('M60F') == '1'   # FPU ありの 68060 (照合プログラムは m60f、Goose は --m60f)
XX = 36 if M60F else 34
EXCLUDE = set() if os.environ.get('FPU') == '1' or not M40 else {'040fpu0_32', '040fpu1_32'}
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
        # 060turbo: TC の bit 5 (既定の書き込み禁止) を立てると FPU の書き込みが全部失敗し、照合プログラムは
        # 「やり直せない」と止まる (Musashi060 の試験用の止め方)。FPU の照合ではこのビットを落とす
        if M60F: tc &= ~0x20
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
    return v

from fractions import Fraction
def fxval(e, hi, lo):
    sig=(hi<<32)|lo; ex=e&0x7FFF
    if ex==0x7FFF: return None
    v=Fraction(sig, 1)*Fraction(2)**(max(ex,1)-16383-63)
    return -v if e&0x8000 else v
def bcd_ok_k(val, k):
    # k (符号つき) で Musashi の store_pack が文字列の外を読まないか
    if k >= 1 or k < -13: return True
    if val is None: return False
    a=abs(val)
    if a!=0 and (a < Fraction(1,10**290) or a > Fraction(10)**290): return False
    s='%.16e' % float(val)
    mant,ex=s.split('e')
    sign=ex[0]; dig=ex[1:]
    e=0
    for ch in dig[:3]: e=(e<<4)|int(ch)
    if sign=='-': e=-e
    kk=-k+e-1
    return -1 <= kk <= 18
def bcd_words():
    def d(): return r.choice([r.randint(0,9), 0, 9])
    dw1=(r.getrandbits(2)<<30)|(d()<<24)|(d()<<20)|(d()<<16)|d()
    if r.random()<0.4: dw1=(dw1&0xC000000F)|(r.choice([0,0,1,2,3,4])<<16)|(r.randint(0,9)<<20 if r.random()<0.3 else 0)
    dw2=0; dw3=0
    for i in range(8): dw2=(dw2<<4)|d()
    for i in range(8): dw3=(dw3<<4)|d()
    return [dw1>>16, dw1&0xFFFF, dw2>>16, dw2&0xFFFF, dw3>>16, dw3&0xFFFF]
OPM=[0x00,0x01,0x03,0x04,0x18,0x1A,0x1E,0x20,0x22,0x23,0x25,0x28,0x38,0x3A,0x60,0x63]
def ea_any():
    return r.choice([(0,r.randrange(8)),(1,r.randrange(8)),(2,r.randrange(8)),(3,r.randrange(8)),(4,r.randrange(8)),(5,r.randrange(8)),(6,r.randrange(8)),(7,0),(7,1),(7,2),(7,3),(7,4)])
tests=[]
skipped=0
while len(tests) < N:
    st = [r.getrandbits(32)] + [rv() for _ in range(8)] + [r.getrandbits(32) & ~1 if r.random() < 0.7 else r.getrandbits(32) for _ in range(7)]
    st += [r.getrandbits(32) & ~1 for _ in range(3)]
    sr = r.getrandbits(16) & 0xF71F
    if r.random() < 0.5: sr |= 0x2000
    sr &= 0x3FFF
    pc = r.getrandbits(32) & ~0xFFF   # コードの後ろに BCD を置く余地
    st += [sr, pc, r.getrandbits(32) & ~3, r.getrandbits(3), r.getrandbits(3), r.getrandbits(32), r.getrandbits(32)]
    mmu = mmu_state()
    m4 = m40_state()
    mmu += m4
    if M60F:
        # PCR (ほとんどは FPU を使える状態) と BUSCR
        pcr = r.getrandbits(32) & (~2 if r.random() < 0.9 else ~0)
        mmu += [pcr, r.getrandbits(32)]
    kind = r.random()
    md, rg = ea_any()
    code=[]
    if kind < 0.55:
        # 一般の演算 (FPn か <ea> から)
        rm = r.random() < 0.6
        srcf = r.choice([0,1,2,3,4,5,6,7]) if rm else r.randrange(8)
        opm = r.choice(OPM) if r.random()<0.9 else r.getrandbits(7)
        if rm and srcf==7: opm = r.choice([0,0xb,0xc,0xd,0xe,0xf,0x30,0x31,0x32,0x33,0x34,r.getrandbits(7)])
        w2 = ((2 if rm else 0) << 13) | (srcf << 10) | (r.randrange(8) << 7) | opm
        if rm and srcf==3:
            # MMU が番地を変えると、コードの後ろの BCD でなく乱数のメモリを読み、Musashi では値が決まらない
            if mmu[8] or any(x & 0x8000 for x in m4[2:6]):
                skipped += 1; continue
            md = r.choice([2,3]); rg = r.randrange(7)
            st[9+rg] = (pc + 40) & 0xFFFFFFFF   # A0-A7 は st[9..16]
        op = 0xF200 | (md<<3) | rg
        code=[op, w2]
    elif kind < 0.7:
        # FMOVE FPn,<ea>
        dstf = r.randrange(8)
        k = r.choice([r.randrange(0,128), r.randrange(0,18), 0x40|r.randrange(0x33,0x40), 0])
        src = r.randrange(8)
        w2 = (3<<13)|(dstf<<10)|(src<<7)|k
        if dstf in (3,7):
            md = r.choice([2,3,4,2,3,4,5,7]); rg = r.randrange(8)
            fpv = fxval(m4[10+3*src], m4[11+3*src], m4[12+3*src])
            kv = (k | -128) if (k & 0x40) else k
            if dstf==7:
                kv = r.choice([r.randrange(1,30), r.randrange(-13,1), r.getrandbits(32)-2**31])
                st[1+(k>>4 & 7)] = kv & 0xFFFFFFFF
            if not bcd_ok_k(fpv, kv):
                skipped+=1; continue
        op = 0xF200 | (md<<3) | rg
        code=[op, w2]
    elif kind < 0.78:
        # FMOVE(M) の制御レジスタ
        w2 = ((4 if r.random()<0.5 else 5) << 13) | (r.randrange(8) << 10)
        code=[0xF200|(md<<3)|rg, w2]
    elif kind < 0.86:
        # FMOVEM
        dr = r.choice([6,7]); mode = r.choice([0,2,2,1,3]); lst = r.getrandbits(8)
        w2 = (dr<<13)|(mode<<11)|lst
        code=[0xF200|(md<<3)|rg, w2]
    elif kind < 0.9:
        code=[0xF240|(md<<3)|rg, r.getrandbits(6) | (r.getrandbits(10)<<6 if r.random()<0.2 else 0)]
    elif kind < 0.95:
        code=[0xF280|r.getrandbits(6), r.getrandbits(16)] if r.random()<0.5 else [0xF2C0|r.getrandbits(6), r.getrandbits(16), r.getrandbits(16)]
    else:
        if r.random()<0.5: rg = r.randrange(7)
        code=[0xF300|(r.randrange(4)<<6)|(md<<3)|rg]
        if r.random()<0.5 and rg < 7:
            # FRESTORE の枠をコードの後ろに置く
            st[9+rg] = (pc + 40) & 0xFFFFFFFF
    # 拡張ワード・即値の余り
    while len(code) < 20: code.append(ext())
    # BCD をコードの 40 バイト目から置く
    code = code[:20] + bcd_words() + [r.getrandbits(16) for _ in range(6)]
    if kind >= 0.95 and r.random()<0.7:
        code[20] = r.choice([0x0000, 0x1F18, 0x1F38, 0x1FB4, 0x0018, r.getrandbits(16)])
    # 値のたまに非正規化・普通の数を即値に
    if r.random() < float(os.environ.get('FAULT', '0')):
        for kk in r.sample(range(9, 16), r.randrange(1, 4)):
            st[kk] = (r.choice([0xBEEF, 0xBEED]) << 16) | (r.getrandbits(16) & ~1)
    irq = r.randrange(1, 8) if r.random() < float(os.environ.get('IRQ', '0')) else 0
    vec = r.choice([0, 0, r.randrange(0, 256)])
    tests.append(' '.join('%x' % v for v in st) + ' %x %x ' % (irq, vec) + ' '.join('%x' % x for x in mmu) + ' %x ' % len(code) + ' '.join('%x' % w for w in code))

def run(binary, lines, args=[]):
    """1 行ずつ結果を返す。止まった行は None。"""
    out=[None]*len(lines)
    def go(lo, hi):
        if lo>=hi: return
        inp='\n'.join(lines[lo:hi])+'\n'
        try:
            res=subprocess.run([binary]+args, input=inp, capture_output=True, text=True, timeout=max(5, (hi-lo)*0.02)).stdout.split('\n')
            for i in range(hi-lo): out[lo+i]=res[i] if i < len(res) else ''
        except subprocess.TimeoutExpired:
            if hi-lo==1: return
            mid=(lo+hi)//2; go(lo,mid); go(mid,hi)
    for s in range(0,len(lines),500): go(s, min(len(lines), s+500))
    return out
a = run(ORACLE, tests)
keep=[i for i in range(len(tests)) if a[i] is not None]
hang=len(tests)-len(keep)
tests=[tests[i] for i in keep]; a=[a[i] for i in keep]
b = run(GOOSE, tests, ['--m60f'] if M60F else ['--m40'])
FIELDS = ['d0','d1','d2','d3','d4','d5','d6','d7','a0','a1','a2','a3','a4','a5','a6','a7','usp','isp','msp','sr','pc','vbr','sfc','dfc','cacr','caar','cyc','nw','tc','crpl','crpa','srpl','srpa','tt0','tt1','mmusr','pmmu']
if M40:
    FIELDS += ['urp','srp','itt0','itt1','dtt0','dtt1','mmusr40','fpcr','fpsr','fpiar'] + ['fp%d%s' % (i, x) for i in range(8) for x in ('e', 'h', 'l')]
if M60F:
    FIELDS += ['pcr', 'buscr']
    def blank(x):
        if x in (None, 'skip'): return x
        f = x.split()
        if len(f) > 26: f[18] = '-'; f[26] = '-'   # 68060 に MSP はない。サイクル数は MC68060UM の表 (Musashi とは比べない)
        return ' '.join(f)
    a = [blank(x) for x in a]; b = [blank(x) for x in b]
bad = {}
failstop = 0
for i, t in enumerate(tests):
    if a[i] == b[i]: continue
    if b[i] is None: b[i]='HANG'
    if a[i] == 'skip': continue
    op = int(t.split()[38 + (XX if M40 else 0)], 16)
    # 060turbo: FPU の命令の読み書きが失敗すると、照合プログラムの Musashi060 は「やり直せない」として PC を命令の
    # 先頭に戻して止まる (試験のバスは RAM と知らせないため)。goose はアクセスエラーにする。
    if M60F and a[i].split()[20] == t.split()[20] and b[i].split()[20] != t.split()[20]:
        failstop += 1; continue
    n = names[op]
    fa, fb = a[i].split(), b[i].split()
    diff = [FIELDS[k] if k < len(FIELDS) else 'mem' for k in range(max(len(fa), len(fb))) if k >= len(fa) or k >= len(fb) or fa[k] != fb[k]]
    bad.setdefault(n, []).append((t, a[i], b[i], diff))
print('Musashi060 fail-stop (known)', failstop) if M60F else None
print('oracle-hang', hang, 'skipped', skipped, 'goose-hang', sum(1 for x in b if x is None));print('tests', len(tests), 'mismatch', sum(len(v) for v in bad.values()), 'handlers', len(bad))
for n, lst in sorted(bad.items(), key=lambda kv: -len(kv[1]))[:int(os.environ.get('SHOW', '25'))]:
    t, x, y, d = lst[0]
    print('%-22s %4d  diff=%s' % (n, len(lst), ','.join(sorted(set(d), key=d.index))[:60]))
    if os.environ.get('V'):
        print('   in :', t); print('   mus:', x); print('   goo:', y)
if os.environ.get('DUMP'):
    with open(os.environ['DUMP'], 'w') as f:
        for n, lst in bad.items():
            for t, x, y, d in lst: f.write('%s\n%s\n%s\n' % (t, x, y))
