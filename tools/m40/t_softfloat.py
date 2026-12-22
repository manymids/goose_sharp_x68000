#!/usr/bin/env python3
"""t_softfloat.py SEED N [HARNESS]: 拡張倍精度の計算 (src/m40_softfloat.goose) を Musashi の SoftFloat と比べる。
先に sh tools/m40/build.sh で tools/m40/out/ に sf_oracle と sf_harness を作っておく。"""
import random, subprocess, sys, os
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'out')
seed=int(sys.argv[1]); n=int(sys.argv[2]); bin_=sys.argv[3] if len(sys.argv)>3 else os.path.join(OUT, 'sf_harness')
R=random.Random(seed)
def sig():
    k=R.random()
    if k<0.15: return 0x8000000000000000
    if k<0.25: return 0xFFFFFFFFFFFFFFFF
    if k<0.35: return R.getrandbits(64)&~((1<<R.randint(1,63))-1)|0x8000000000000000
    if k<0.45: return R.getrandbits(R.randint(1,63))  # no integer bit
    return R.getrandbits(64)|0x8000000000000000
def exp():
    k=R.random()
    if k<0.08: return 0
    if k<0.16: return 0x7FFF
    if k<0.5: return 0x3FFF+R.randint(-70,70)
    if k<0.6: return R.randint(1,80)
    if k<0.7: return 0x7FFF-R.randint(1,80)
    return R.randint(0,0x7FFF)
def fx(): return ((R.getrandbits(1)<<15)|exp(), sig())
def near(a):
    h,l=a
    if R.random()<0.5: return (h^(R.getrandbits(1)<<15), (l+R.randint(-3,3))&0xFFFFFFFFFFFFFFFF)
    return ((h&0x8000)|((h&0x7FFF)+R.randint(-2,2))&0x7FFF, l^R.getrandbits(8))
def f32():
    k=R.random()
    e=R.choice([0,255,R.randint(0,255),127+R.randint(-30,30)])
    return (R.getrandbits(1)<<31)|(e<<23)|(R.getrandbits(23) if R.random()<0.8 else R.choice([0,1,0x400000]))
def f64():
    e=R.choice([0,2047,R.randint(0,2047),1023+R.randint(-60,60)])
    return (R.getrandbits(1)<<63)|(e<<52)|(R.getrandbits(52) if R.random()<0.8 else R.choice([0,1,1<<51]))
def i32():
    return R.choice([0,1,0x7FFFFFFF,0x80000000,0xFFFFFFFF,R.getrandbits(32),R.getrandbits(R.randint(1,32))])
def tox(h,l): return f"{h:x} {l>>32:x} {l&0xFFFFFFFF:x}"
lines=[]
for i in range(n):
    op=R.randint(0,13); m=R.randint(0,3)
    a=fx(); b=near(a) if R.random()<0.3 else fx()
    if op in (7,8,11,12) and R.random()<0.6:
        # values near integer/float ranges
        a=((R.getrandbits(1)<<15)|(0x3FFF+R.randint(-2,34) if op in(7,8) else (0x3FFF+R.choice([R.randint(-160,130),R.randint(-1080,1030)]))), sig())
    if op in (2,3) and R.random()<0.15:
        # 結果が非正規化数になり、ちょうど半分で丸める場面
        a=((R.getrandbits(1)<<15)|R.randint(0,3), sig())
        b=((R.getrandbits(1)<<15)|(0x3FFF+(1 if op==3 else -1)*R.randint(1,3)), 0x8000000000000000)
    if op in (3,5):
        # Musashi の softfloat は 0 でない指数で整数ビットが 0 の数 (unnormal) を割り算・平方根に渡すと
        # 補正のループが終わらないことがある。照合からは外す
        fixu=lambda x: (x[0], x[1]|0x8000000000000000) if (x[0]&0x7FFF) not in (0,0x7FFF) else x
        a=fixu(a); b=fixu(b)
    if op==6: a=(0,i32())
    if op==9: a=(0,f32())
    if op==10: v=f64(); a=(0,v)
    lines.append(f"{op:x} {m:x} {tox(*a)} {tox(*b)}")
inp="\n".join(lines)+"\n"
o1=subprocess.run([os.path.join(OUT, 'sf_oracle')],input=inp,capture_output=True,text=True).stdout.splitlines()
o2=subprocess.run([bin_],input=inp,capture_output=True,text=True)
if o2.returncode: print("goose rc",o2.returncode,o2.stderr[-500:])
o2=o2.stdout.splitlines()
bad=0
for i,(l,x,y) in enumerate(zip(lines,o1,o2)):
    if x!=y:
        bad+=1
        if bad<=15: print("MISMATCH",l,"| C",x,"| G",y)
print("lines",len(lines),len(o1),len(o2),"bad",bad)
