#!/usr/bin/env python3
"""t_decimal.py SEED N [HARNESS]: パック 10 進数の変換 (src/m40_decimal.goose) を glibc の sscanf("%le") と
sprintf("%.16e") と比べる。先に sh tools/m40/build.sh で tools/m40/out/ に dec_oracle と dec_harness を作っておく。"""
import random,subprocess,struct,sys,os
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'out')
R=random.Random(int(sys.argv[1])); N=int(sys.argv[2]); B=sys.argv[3] if len(sys.argv)>3 else os.path.join(OUT, 'dec_harness')
L=[]
for i in range(N):
    if R.random()<0.5:
        # Musashi の BCD の文字列: [-]d.dddddddddddddddd E[-]ddd  (桁は 0-9、たまに 0-15)
        bad=R.random()<0.1
        def dg(): return chr(48+ (R.randint(0,15) if bad and R.random()<0.2 else R.choice([0,0,9,R.randint(0,9)]) if R.random()<0.3 else R.randint(0,9)))
        s=('-' if R.random()<0.5 else '')+dg()+'.'+''.join(dg() for _ in range(16))+'E'+('-' if R.random()<0.5 else '')+''.join(dg() for _ in range(3))
        if R.random()<0.3: # 指数を狭い範囲に
            s=s[:-3]+'%03d'%R.choice([R.randint(0,40),R.randint(290,330),R.randint(300,360)])
        if bad and not s.lstrip('-')[0].isdigit(): continue
        L.append('P '+s)
    else:
        k=R.random()
        if k<0.3: b=R.getrandbits(64)
        elif k<0.5:
            a=R.randint(-1074,1023); c=a-R.randint(1,60)
            v=2.0**a + (2.0**c if c>=-1074 else 0.0)
            b=struct.unpack('<Q',struct.pack('<d',v))[0]|(R.getrandbits(1)<<63)
        elif k<0.6: b=R.choice([0,1,0x7FF0000000000000,0x7FF8000000000000,0xFFF8000000000000,0x7FEFFFFFFFFFFFFF,0x000FFFFFFFFFFFFF,0x0010000000000000])|(R.getrandbits(1)<<63)
        elif k<0.8: b=struct.unpack('<Q',struct.pack('<d',float('%de%d'%(R.randint(1,10**R.randint(1,17)),R.randint(-330,310)))))[0]
        else: b=struct.unpack('<Q',struct.pack('<d',R.randint(1,2**R.randint(1,70))*1.0))[0]
        L.append('F %x'%b)
inp='\n'.join(L)+'\n'
a=subprocess.run([os.path.join(OUT, 'dec_oracle')],input=inp,capture_output=True,text=True).stdout.splitlines()
g=subprocess.run([B],input=inp,capture_output=True,text=True)
if g.returncode: print('rc',g.returncode,g.stderr[-300:])
g=g.stdout.splitlines()
bad=[(l,x,y) for l,x,y in zip(L,a,g) if x!=y]
for t in bad[:10]: print(t)
print('n',len(L),len(a),len(g),'bad',len(bad))
