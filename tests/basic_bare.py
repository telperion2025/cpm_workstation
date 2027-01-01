#!/usr/bin/env python3
# Copyright (c) 2026 Andrew Christison. MIT licence, see LICENSE.
"""BAS80 battery: end-to-end tests driving the assembled interpreter."""
import os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, ROOT)

src_smoke = open(os.path.join(HERE, "basic_smoke.py")).read().split("if __name__")[0]
G = {"__file__": os.path.join(HERE, "basic_smoke.py")}
exec(src_smoke, G)
run_basic = G["run_basic"]

CASES = [
    ("banner", b'SYSTEM\r', b'BYTES FREE'),
    ("hello", b'PRINT "HELLO"\rSYSTEM\r', b'HELLO'),
    ("arith", b'PRINT 2+3*4\rSYSTEM\r', b' 14'),
    ("parens", b'PRINT (2+3)*4\rSYSTEM\r', b' 20'),
    ("divmod", b'10 PRINT 17/5\r20 PRINT 17 MOD 5\rRUN\rSYSTEM\r', b' 3\r\n 2'),
    ("neg", b'10 PRINT -7+2\r20 PRINT 3-10\rRUN\rSYSTEM\r', b'-5\r\n-7'),
    ("let", b'10 LET A=7:PRINT A*6\rRUN\rSYSTEM\r', b' 42'),
    ("fornext", b'10 FOR I=1 TO 5:PRINT I:NEXT\rRUN\rSYSTEM\r', b' 1\r\n 2\r\n 3\r\n 4\r\n 5'),
    ("forstep", b'10 FOR I=10 TO 2 STEP -3:PRINT I:NEXT\rRUN\rSYSTEM\r', b' 10\r\n 7\r\n 4'),
    ("ifgoto", b'10 LET N=1\r20 IF N>3 THEN 50\r30 PRINT N\r40 LET N=N+1:GOTO 20\r50 END\rRUN\rSYSTEM\r', b' 1\r\n 2\r\n 3'),
    ("ifthen", b'10 IF 1<2 THEN PRINT "YES"\r20 IF 2<1 THEN PRINT "NO"\rRUN\rSYSTEM\r', b'YES'),
    ("gosub", b'10 GOSUB 100\r20 PRINT "BACK"\r30 END\r100 PRINT "SUB"\r110 RETURN\rRUN\rSYSTEM\r', b'SUB\r\nBACK'),
    ("input", b'10 INPUT A\r20 PRINT A*2\rRUN\r21\rSYSTEM\r', b' 42'),
    ("string", b'10 LET A$="HI":PRINT A$;" THERE"\rRUN\rSYSTEM\r', b'HI THERE'),
    ("strlen", b'PRINT LEN("HELLO")\rPRINT ASC("A")\rPRINT VAL("123")\rSYSTEM\r', b'PRINT VAL("123")\r\n 123'),
    ("chrstr", b'PRINT CHR$(66)\rPRINT STR$(42)\rSYSTEM\r', b'PRINT STR$(42)\r\n 42'),
    ("leftright", b'10 PRINT LEFT$("ABCDEF",3)\r20 PRINT RIGHT$("ABCDEF",2)\r30 PRINT MID$("ABCDEF",3,2)\rRUN\rSYSTEM\r', b'ABC\r\nEF\r\nCD'),
    ("funcs", b'PRINT ABS(-5)\rPRINT SGN(-3)\rPRINT INT(7)\rSYSTEM\r', b'PRINT INT(7)\r\n 7'),
    ("logic", b'PRINT 1 AND 2\rPRINT 0 OR 5\rPRINT NOT 0\rSYSTEM\r', b'PRINT NOT 0\r\n-1'),
    ("relops", b'PRINT 3<4\rPRINT 4<=4\rPRINT 5<>5\rSYSTEM\r', b'PRINT 5<>5\r\n 0'),
    ("colonrem", b'10 REM comment: PRINT "NO"\r20 PRINT "YES" : REM tail\rRUN\rSYSTEM\r', b'YES'),
    ("dimarr", b'10 DIM P(3)\r20 LET P(1)=11:P(2)=22\r30 PRINT P(1)+P(2)\rRUN\rSYSTEM\r', b' 33'),
    ("autodim", b'10 LET X(5)=7\r20 PRINT X(5)\rRUN\rSYSTEM\r', b' 7'),
    ("sieve",
        b'10 DIM P(50)\r'
        b'20 FOR N=2 TO 50:LET P(N)=1:NEXT\r'
        b'30 FOR N=2 TO 50\r'
        b'40 IF P(N)=0 THEN 80\r'
        b'50 PRINT N\r'
        b'60 FOR K=N TO 50 STEP N:LET P(K)=0:NEXT\r'
        b'80 NEXT\r'
        b'90 END\r'
        b'RUN\rSYSTEM\r',
        b' 2\r\n 3\r\n 5\r\n 7\r\n 11\r\n 13\r\n 17\r\n 19\r\n 23\r\n 29\r\n 31\r\n 37\r\n 41\r\n 43\r\n 47'),
    ("listnew", b'10 PRINT "X"\rLIST\rNEW\rLIST\rSYSTEM\r', b'10 PRINT "X"'),
    ("errsyn", b'PRINT 1+\rSYSTEM\r', b'?SYNTAX ERROR'),
    ("errdiv", b'PRINT 1/0\rSYSTEM\r', b'?DIVISION BY ZERO'),
    ("endstop", b'10 PRINT "A"\r20 END\r30 PRINT "B"\rRUN\rSYSTEM\r', b'A'),
    ("saveload", b'10 PRINT "SAVED"\rSAVE "TEST"\rNEW\rLOAD "TEST"\rRUN\rSYSTEM\r', b'SAVED'),
]

def main():
    only = sys.argv[1] if len(sys.argv) > 1 else None
    passed = failed = 0
    for name, keys, expect in CASES:
        if only and only not in name:
            continue
        try:
            out, trace = run_basic(keys, max_steps=3_000_000)
            ok = expect in out
        except Exception as e:
            ok, out = False, f"EXC {e}".encode()
        if ok:
            passed += 1
            print(f"PASS {name}")
        else:
            failed += 1
            print(f"FAIL {name}: expect {expect!r} in {out!r}")
    print(f"{passed} passed, {failed} failed")
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main())
