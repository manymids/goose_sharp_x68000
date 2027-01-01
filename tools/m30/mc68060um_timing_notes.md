# MC68060UM (M68060UM/AD, Motorola 1994, Rev.1) Section 10, transcribed (manualzilla copy, pdf pages 297-)
10.1: C(r/w). Timing assumptions 10.2: per-instruction, no pairing (pair time = pOEP instr time), no change/use stalls, cache/ATC hit, aligned; pipeline-sync instrs: andi_to_sr bkpt cas cinv cpush eori_to_sr halt lpstop move_to_sr movec nop ori_to_sr pflush plpa reset rte stop tas. "<=k" = max.
Change/use: base reg 2 cycles, index Xi.l*2/*8/Xi.w 3, Xi.l*1/*4 2; lea, move.l #imm,Rn, moveq, clr.l Dn, op (An)+, op -(An) no stall (except index *2/*8/.w 3); mov.l <mem>,An then use = 1 stall.
Misaligned: +1 read, +2 write/RMW.
Table 10-5 EA calc: all 0(0/0) except (bd,An,Xi*SF) 1(0/0), (bd,PC,Xi*SF) 1(0/0), memory indirect pre/post (An or PC) 3(1/0). Memory indirect generally +3.
Table 10-6/10-7 MOVE.B/W and MOVE.L (identical): rows=source, cols=dest Dn An (An) (An)+ -(An) (d16,An) (d8,An,Xi) (bd,An,Xi) (xxx).WL
 Dn,An src: 1(0/0) 1(0/0) 1(0/1) 1(0/1) 1(0/1) 1(0/1) 1(0/1) 2(0/1) 1(0/1)
 (An),(An)+,-(An),(d16,An),(d8,An,Xi),(xxx).W,(xxx).L,(d16,PC),(d8,PC,Xi): 1(1/0) 1(1/0) 2(1/1) 2(1/1) 2(1/1) 2(1/1) 2(1/1) 3(1/1) 2(1/1)
 (bd,An,Xi),(bd,PC,Xi): 2(1/0) 2(1/0) 3(1/1) 3(1/1) 3(1/1) 3(1/1) 3(1/1) 4(1/1) 3(1/1)
 #<data>: 1(0/0) 1(0/0) 1(0/1) 1(0/1) 1(0/1) 2(0/1) 2(0/1) 3(0/1) 2(0/1)
 memory indirect: add 2(1/0) each.
Table 10-8 MOVE16: 18(1/1) all legal forms (cache miss); 11(1/1) if read hits.
Table 10-9 standard (add EA calc of Table 10-5): columns op<ea>,An(+1 if (Ay)+/-(Ay) and Ay=An) | op<ea>,Dn | op Dn,<M>
 ADD B/W/L: 1(1/0) 1(1/0) 1(1/1); AND: - 1(1/0) 1(1/1); CMP: 1(1/0) 1(1/0) -; EOR: - 1(1/0) 1(1/1); OR same as AND; SUB same as ADD
 DIVS.W/DIVU.W <=22(1/0) (conditional exit); DIVS.L/DIVU.L 38(1/0) (+1 EA calc except Rn,(An),(An)+,-(An),(d16,An),(d16,PC))
 MULS.W/MULU.W 2(1/0); MULS.L/MULU.L 2(1/0) (same +1 EA note)
 (r/w counts: (1/0) in Dn column even though Dn src has no read - table lists generic <ea>.)
Table 10-10 immediate: cols Dn An (An) (An)+ -(An) (d16,An) (d8,An,Xi) (bd,An,Xi)[+2(1/0) mem ind] (xxx).WL
 ADDI/ANDI/EORI/ORI/SUBI B/W/L: 1(0/0) - 1(1/1) 1(1/1) 1(1/1) 2(1/1) 2(1/1) 3(1/1) 2(1/1)
 ADDQ/SUBQ: 1(0/0) 1(0/0) 1(1/1) 1(1/1) 1(1/1) 1(1/1) 1(1/1) 2(1/1) 1(1/1)
 CMPI: 1(0/0) - 1(1/0) 1(1/0) 1(1/0) 2(1/0) 2(1/0) 3(1/0) 2(1/0)
 MOVEQ 1(0/0)
Table 10-11 single operand (Register | Memory): memory col note2 = add EA calc. CAS B/W/L memory 19(1/1) (note1: add 1+EA calc except Rn,(An),(An)+,-(An),(d16,An))
 NBCD 1(0/0) | 1(1/1); NEG/NEGX/NOT B/W/L 1(0/0) | 1(1/1); Scc false/true 1(0/0) | 1(1/1); TAS 1(0/0) | 17(1/1); TST 1(0/0) | 1(1/0)
Table 10-12 CLR: Dn 1(0/0), (An) (An)+ -(An) (d16,An) (d8,An,Xi) 1(0/1), (bd,An,Xi) 2(0/1) [+2(1/0) mem ind], (xxx).WL 1(0/1)
Table 10-13 shift/rotate ASx LSx ROx ROXx: register 1(0/0) (B/W/L, any count), memory (word) 1(1/1) + EA
Table 10-14 bit dynamic BCHG/BCLR/BSET: reg(L) 1(0/0), mem(B) 1(1/1)+EA; BTST reg 1(0/0) mem 1(1/0)+EA
Table 10-15 static bit: BCHG/BCLR/BSET byte mem: (An) (An)+ -(An) 1(1/1), (d16,An) (d8,An,Xi) 2(1/1), (bd,An,Xi) 3(1/1) [+2(1/0) mem ind], (xxx).WL 2(1/1); Dn long 1(0/0). BTST same with (1/0).
Table 10-16 bitfield (offset/width static or dynamic same): cols Dn | (An) | (d16,An) | (d8,An,Xi) | (bd,An,Xi)[+2(1/0) mem ind] | (xxx).WL  ((An)+ -(An) illegal)
 BFCHG/BFCLR/BFSET <5B: 8 | 8(2/1) | 8 | 9 | 10 | 9 ; =5B: 12 | 12(4/2) | 12 | 13 | 14 | 13
 BFEXTS/BFEXTU/BFTST <5B: 6 | 6(1/0) | 6 | 7 | 8 | 7 ; =5B: 8 | 8(2/0) | 8 | 9 | 10 | 9
 BFFFO <5B: 9 | 9(1/0) | 9 | 10 | 11 | 10 ; =5B: 11 | 11(2/0) | 11 | 12 | 13 | 12
 BFINS <5B: 6 | 6(1/1) | 6 | 7 | 8 | 7 ; =5B: 6 | 6(2/2) | 6 | 7 | 8 | 7
Table 10-17 branch (cols: NP fwd taken | NP fwd not taken | NP back taken | NP back not taken | predicted correctly taken | predicted correctly not taken | predicted incorrectly):
 Bcc 7 1 3 7 0 1 7; BRA 3 - 3 - 0 - -; BSR 3(0/1) - 3 - 1(0/1) - -; DBcc 3 8 3 8 2 2 8; DBRA 3 7 3 7 1 1 7; FBcc 8 2 8 2 2 2 8
Table 10-18 JMP/JSR (+EA calc): JMP (d16,PC)/xxx.WL 3 (pred 0); other JMP 5 (pred 5); JSR (d16,PC)/xxx 3(0/1) (pred 1); other JSR 5(0/1)
Table 10-19: RTD 7(1/0) RTE 17(3/0) RTR 8(2/0) RTS 7(1/0)
Table 10-20 cols (An) (An)+ -(An) (d16,An) (d8,An,Xi) (bd,An,Xi)[+2 mem ind] (xxx).WL (d16,PC) (d8,PC,Xi) (bd,PC,Xi)
 LEA 1 - - 1 1 2 1 1 1 2; PEA 1(0/1) - - 2 2 3 1 1 2 2
 MOVEM M->R n n - n 1+n 2+n 1+n n 1+n 2+n (n/0); MOVEM R->M n - n n 1+n 2+n 1+n (0/n)
Table 10-21 ADDX/SUBX/ABCD/SBCD Dy,Dx 1(0/0), -(Ay),-(Ax) 2(2/1); CMPM (Ay)+,(Ax)+ 2(2/0)
Table 10-22 SR: ANDI/EORI to SR 12(0/0); MOVE from SR 1(0/1)+EA; MOVE to SR 12(1/0)+EA; ORI to SR 5(0/0)
Table 10-23 MOVES (An) (An)+ -(An) (d16,An) 1, (d8,An,Xi) 2, (bd,An,Xi) 3 (+2 mem ind), (xxx).WL 2; read (1/0) write (0/1), B/W/L same
Table 10-24 misc (Register | Memory | Reg->Dest | Source->Reg):
 ANDI/EORI/ORI to CCR 1; CHK W/L 2(0/0) | 2(1/0)+EA; CINVA <=17; CINVL <=18; CINVP <=274; CPUSHA <=5394(0/512); CPUSHL <=26(0/1); CPUSHP <=2838(0/256)
 EXG 1; EXT W/L 1; EXTB 1; LINK W/L 2(0/1); LPSTOP 15(0/1); MOVE from CCR 1 | 1(0/1)+EA; MOVE to CCR 1 | 1(1/0)+EA; MOVE from USP 1; MOVE to USP 2
 MOVEC SFC/DFC/USP/VBR/PCR: Rn->ctl 12, ctl->Rn 11; MOVEC CACR/TC/TTR/BUSCR/URP/SRP: Rn->ctl 15, ctl->Rn 14
 NOP 9; PACK 2 | 2(1/1); PLPA hit 15 miss 28; PFLUSH 18; PFLUSHN 18; PFLUSHAN 33; PFLUSHA 33; RESET 520; STOP 8; SWAP 1; TRAPF/TRAPcc/TRAPV 1 (not taken); UNLK 1(1/0); UNPK 2 | 2(1/1)
Table 10-25 FPU cols: FPn | Dn | (An) | (An)+ | -(An) | (d16,An),(d16,PC) | (d8,An/PC,Xi) | (bd,An/PC,Xi) | (xxx).WL | #imm
 FABS/FDABS/FSABS, FCMP: 1 3 1 1 1 1 2 3 2 2
 FADD/FDADD/FSADD: 3 5 3 3 3 3 4 5 4 4
 FDIV/FDDIV/FSDIV: 37 39 37 37 37 37 38 39 38 38
 FMOVE/FDMOVE/FSMOVE <ea>,FPx: 1 3 1 1 1 1 2 3 2 1
 FMOVE FPy,<ea>: - 3 1(0/1) 1 1 1 2 3 2 -
 FMOVE <ea>,FPcr: - 8 6 6 6 6 7 8 7 7 ; FMOVE FPcr,<ea>: - 4 2 2 2 2 3 4 3 -
 FINT/FINTRZ: 3 4 3 3 3 3 3 5 3 3 (as printed)
 (10-25 notes) external operand B/W/L: +3; extended (except FMOVEM): +2; double immediate: +1; mem indirect +2(1/0)
 FSGLDIV 37..; FSGLMUL 3 5 3 3 3 3 4 5 4 4; FMUL/FDMUL/FSMUL 3 5 3 3 3 3 4 5 4 4; FNEG/FDNEG/FSNEG 1 3 1 1 1 1 2 3 2 2
 FSUB/FDSUB/FSSUB 3 5 3 3 3 3 4 5 4 3(#imm, as printed); FTST 1 3 1 1 1 1 2 3 2 1; FSQRT/FSSQRT/FDSQRT 68 70 68 68 68 68 69 70 69 69
 FMOVEM <ea>,FPx-list: (An) 1+3n, (An)+ 1+3n, (d16) 1+3n, (d8,Xi) 2+3n, (bd) 3+3n, (xxx) 2+3n ; FMOVEM list,<ea>: (An) 1+3n, -(An) 1+3n, d16 1+3n, d8 2+3n, bd 3+3n, xxx 2+3n
 FMOVEM <ea>,FPcr-list 7(n/0); FMOVEM FPcr-list,<ea> 5(0/n) (printed in (An) column); FSAVE 3(0/3); FRESTORE 6(3/0)
Table 10-26 exceptions (incl. stacking, vector fetch, first handler fetch): reset 45; bus error 19; address error 19; illegal 19; divide by zero 20(+EA); CHK 20(+EA); TRAPV/TRAPcc 19; privilege 19; trace 19; line A 19; line F 19; unimplemented EA 19; unimplemented integer 19; format error 23; nonsupported FP 19; interrupt 23; TRAP 19; FP BSUN 21; FP inexact/dz/unfl/operr/ovfl/snan/unimp data type 19 (+instr time -1 for post-exception)
