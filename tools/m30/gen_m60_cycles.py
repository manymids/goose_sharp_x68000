#!/usr/bin/env python3
"""68060 の命令ごとの基本サイクル数を、MC68060 のユーザーズマニュアルの表から作る。

出典: M68060 User's Manual (M68060UM/AD, Motorola 1994, Rev. 1) の Section 10 "Instruction Execution
Timing" の Table 10-5〜10-26。表の前提 (10.2) と同じく、命令は 1 つずつ (2 命令の同時発行を考えない)、
キャッシュと ATC はいつもヒット、レジスタの変更と使用による待ちなし、オペランドの番地は揃っているとする。

ここで作るのは命令ワードだけで決まる基本の値 (拡張ワードが簡易形式の番地の計算を含む)。命令を実行して
分かる分は goose のコア (src/m60_ops.goose の step60) が足す:
  - フル形式の拡張ワード: +1、メモリ間接ならさらに +2 (表 10-5 と各表の注)
  - 分岐: Bcc は不成立 1、成立は前方 7 / 後方 3 (表 10-17 の「予測なし」)。DBcc は分岐 3、抜けると 8 (DBF は 7)
  - MOVEM: レジスタの数 n を足す (表 10-20)
  - ビットフィールドが 5 バイトにまたがるとき (表 10-16)
  - MOVEC の制御レジスタの種類 (表 10-24)
  - 例外は命令の時間を含めた表 10-26 の値に置き換える
使い方: gen_m60_cycles.py opmap60.txt > cyc060_um.bin   (opmap60.txt は tools/m30/oracle/build60.sh が作る)
"""
import re, sys

SIZE_RE = re.compile(r'_(8|16|32)(?=_|$)')

def base_name(n):
    n = SIZE_RE.sub('', n)
    return n

def ea_kind(mode, reg):
    """0 Dn, 1 An, 2 (An), 3 (An)+, 4 -(An), 5 (d16,An), 6 (d8,An,Xi), 7 abs.W, 8 abs.L, 9 (d16,PC), 10 (d8,PC,Xi), 11 #imm"""
    if mode < 7: return mode
    return {0: 7, 1: 8, 2: 9, 3: 10, 4: 11}.get(reg, -1)

REG = (0, 1)
SIMPLE = (2, 3, 4)          # (An) (An)+ -(An)
MEM = (2, 3, 4, 5, 6, 7, 8, 9, 10)

def move_cycles(src, dst):
    # 表 10-6 / 10-7 (バイト、ワード、ロングは同じ)
    if dst in REG: return 1
    if src in REG: return 1
    if src == 11: return 1 if dst in SIMPLE else 2
    return 2

def imm_cycles(dst):
    # 表 10-10 ADDI ANDI CMPI EORI ORI SUBI
    if dst in REG: return 1
    if dst in SIMPLE: return 1
    return 2

def ea_plus1(ea):
    # 表 10-9 / 10-11 の注: Rn (An) (An)+ -(An) (d16,An) (d16,PC) 以外は +1
    return 0 if ea in (0, 1, 2, 3, 4, 5, 9) else 1

def cycles(op, name):
    b = base_name(name)
    mode, reg = (op >> 3) & 7, op & 7
    ea = ea_kind(mode, reg)
    if b.startswith('move_') and not b.startswith(('move_fr', 'move_to')) or b == 'move':
        src = ea
        dm, dr = (op >> 6) & 7, (op >> 9) & 7
        return move_cycles(src, ea_kind(dm, dr))
    fam = b.split('_')[0]
    if b.startswith('movea'): return 1
    if fam in ('moveq',): return 1
    if fam in ('add', 'sub', 'cmp', 'and', 'or', 'eor'): return 1
    if fam in ('adda', 'suba', 'cmpa'):
        # 表 10-9 注 1: <ea> が (Ay)+ か -(Ay) で Ay が宛先の An と同じなら +1
        return 2 if mode in (3, 4) and reg == ((op >> 9) & 7) else 1
    if fam in ('muls', 'mulu'): return 2
    if fam == 'mull': return 2 + ea_plus1(ea)
    if fam in ('divs', 'divu'): return 22
    if fam == 'divl': return 38 + ea_plus1(ea)
    if fam in ('addi', 'andi', 'cmpi', 'eori', 'ori', 'subi'):
        if b.endswith('toc'): return 1
        if b.endswith('tos'): return 5 if fam == 'ori' else 12
        return imm_cycles(ea)
    if fam in ('addq', 'subq'): return 1
    if fam in ('nbcd', 'neg', 'negx', 'not', 'tst', 'clr'): return 1
    if fam in ('st', 'sf', 'shi', 'sls', 'scc', 'scs', 'sne', 'seq', 'svc', 'svs', 'spl', 'smi', 'sge', 'slt', 'sgt', 'sle'): return 1
    if fam == 'tas': return 1 if ea in REG else 17
    if fam in ('asl', 'asr', 'lsl', 'lsr', 'rol', 'ror', 'roxl', 'roxr'): return 1
    if fam in ('bchg', 'bclr', 'bset', 'btst'):
        if '_r' in b[len(fam):] or ea in REG: return 1
        return 1 if ea in SIMPLE else 2
    if fam in ('bfchg', 'bfclr', 'bfset', 'bfexts', 'bfextu', 'bftst', 'bfffo', 'bfins'):
        base = {'bfchg': 8, 'bfclr': 8, 'bfset': 8, 'bfexts': 6, 'bfextu': 6, 'bftst': 6, 'bfffo': 9, 'bfins': 6}[fam]
        return base + (1 if ea in (6, 7, 8, 10) else 0)
    if fam == 'bra': return 3
    if fam == 'bsr': return 3
    if fam in ('bhi', 'bls', 'bcc', 'bcs', 'bne', 'beq', 'bvc', 'bvs', 'bpl', 'bmi', 'bge', 'blt', 'bgt', 'ble'):
        return 1      # 成立したら step60 が足す
    if fam.startswith('db'): return 0   # step60 が決める
    if fam == 'jmp': return 3 if ea in (7, 8, 9) else 5
    if fam == 'jsr': return 3 if ea in (7, 8, 9) else 5
    if fam == 'rtd': return 7
    if fam == 'rte': return 17
    if fam == 'rtr': return 8
    if fam == 'rts': return 7
    if fam == 'lea': return 1
    if fam == 'pea': return 1 if ea in (2, 7, 8, 9) else 2
    if fam == 'movem':
        return 1 if ea in (6, 7, 8, 10) else 0   # レジスタの数は step60 が足す
    if fam in ('addx', 'subx', 'abcd', 'sbcd'): return 2 if b.endswith('mm') else 1
    if fam == 'cmpm': return 2
    if b.startswith('move_frs'): return 1
    if b.startswith('move_tos'): return 12
    if b.startswith('move_frc') or b.startswith('move_toc'): return 1
    if b.startswith('move_fru'): return 1
    if b.startswith('move_tou'): return 2
    if fam == 'moves': return 1 if ea in (2, 3, 4, 5) else 2
    if fam == 'chk': return 2
    if fam == 'cinv': return 17   # CINV/CPUSH は step60 が種類で決める (ここは仮)
    if fam in ('exg', 'ext', 'extb', 'swap'): return 1
    if fam == 'link': return 2
    if fam == 'unlk': return 1
    if fam == 'movec': return 11   # step60 が制御レジスタで決める
    if fam == 'nop': return 9
    if fam in ('pack', 'unpk'): return 2
    if fam == 'pflush': return 18
    if fam == 'reset': return 520
    if fam == 'stop': return 8
    if fam.startswith('trap') and fam not in ('trap',): return 1   # TRAPcc / TRAPV (成立は例外の時間)
    if fam == 'trap': return 19
    if fam == 'cas': return 19 + ea_plus1(ea)
    if fam == 'move16': return 18
    if b in ('060_pulse', '060_halt'): return 1
    return 0   # 例外だけの命令 (不当命令、A/F ライン、未実装の整数命令、FPU など) は例外の時間を使う

def main():
    names = [l.split()[1] for l in open(sys.argv[1])]
    assert len(names) == 65536
    out = bytearray(cycles(i, n) & 0xFF if cycles(i, n) < 256 else 255 for i, n in enumerate(names))
    # 255 を超えるのは RESET (520) だけ。step60 が足す。
    sys.stdout.buffer.write(bytes(out))

main()
