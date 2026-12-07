; ---------------------------------------------------------------------------
; basiccpm.asm - BAS80.COM: CP/M-resident BASIC interpreter for the
; CPM_Workstation.
;
; Dialect: MS GW-BASIC / MBASIC-80 flavoured, with one contextual change:
; all arithmetic is 16-bit SIGNED INTEGER (no floats). Strings supported.
; Semantic reference: the MIT-licensed GW-BASIC sources
; (github.com/Microsoft/GW-BASIC) - reference only, like GCC for cc80;
; no code is copied.
;
; Console I/O via BDOS 1/2; SAVE/LOAD via FCB/BDOS 15/16/20/21/22/26.
; Assembled by tools/asm80.py at 0100h.
;
; Calling conventions:
;   TXTP word          current text scan position
;   RECP word          current program record ptr (0FFFFh = immediate)
;   PEXPR returns:     TYF=0 -> value in HL;  TYF=1 -> HL=ptr, B=len
;   binary combine:    PL2 pops left as (TYF2, DE value, C len)
; Part of CPM_Workstation. MIT licence.
; ---------------------------------------------------------------------------

	org	0100h
	jmp	START

; ---- error numbers --------------------------------------------------------
EMSND	equ	0		; ?SYNTAX ERROR
EMDIV	equ	1		; ?DIVISION BY ZERO
EMNWF	equ	2		; ?NEXT WITHOUT FOR
EMRWG	equ	3		; ?RETURN WITHOUT GOSUB
EMUSL	equ	4		; ?UNDEF'D STATEMENT
EMOOM	equ	5		; ?OUT OF MEMORY
EMSTL	equ	6		; ?STRING TOO LONG
EMBSU	equ	7		; ?BAD SUBSCRIPT
EMTMI	equ	8		; ?TYPE MISMATCH
EMRDA	equ	9		; ?REDIM'D ARRAY
EMFNF	equ	10		; ?FILE NOT FOUND

; char codes (asm80 gotcha: never use quoted punctuation in cpi/sui)
C_BS	equ	8
C_LF	equ	10
C_CR	equ	13
C_EOFZ	equ	26
C_SP	equ	32
C_DQ	equ	34
C_DOL	equ	36
C_APO	equ	39
C_LP	equ	40
C_RP	equ	41
C_STAR	equ	42
C_PLUS	equ	43
C_COMMA	equ	44
C_MINUS	equ	45
C_SLASH	equ	47
C_COL	equ	58
C_SEMI	equ	59
C_LT	equ	60
C_EQ	equ	61
C_GT	equ	62
C_QMARK	equ	63

; ---------------------------------------------------------------------------
; START
; ---------------------------------------------------------------------------
START:
	lhld	6		; BDOS base word at 0006h
	shld	BDOSBP
	mov	a,h
	adi	0FCh		; sp = BDOSBP - 0400h
	mov	h,a
	mvi	l,0
	shld	SPSAV
	sphl
	call	INITALL
	lxi	d,MSGBAN
	call	PRTZS
	; bytes free = BDOSBP - ENDTOP
	lxi	h,ENDTOP
	mov	a,l
	cma
	mov	e,a
	mov	a,h
	cma
	mov	d,a
	inx	d		; DE = -ENDTOP
	lhld	BDOSBP
	dad	d
	call	PRTNUMU
	mvi	e,C_SP
	call	PRTCH
	lxi	d,MSGFRE
	call	PRTZS
	lxi	d,MSGOK
	call	PRTZS

; ---- command loop ---------------------------------------------------------
CMDLP:
	call	READLN		; line into INBUF (echo, uppercased)
	lxi	h,INBUF
	shld	TXTP
	call	SKIPSP
	call	GETA
	call	ISDIG
	jc	CMDNUM
	call	EXECIMM
	jmp	CMDDONE

CMDNUM:
	call	PARSNUM		; HL = line number
	mov	d,h
	mov	e,l
	call	SKIPSP
	call	GETA
	ora	a
	jnz	CMDSRT
	call	DELLN		; no text: delete line
	jmp	CMDDONE
CMDSRT:
	lhld	TXTP
	shld	SAVPT		; text start
	mvi	b,0
cs1:	call	GETA
	ora	a
	jz	cs2
	call	ADV
	inr	b
	jmp	cs1
cs2:	lhld	SAVPT
	call	INSLN		; DE=num, HL=text, B=len (DE preserved above)

CMDDONE:
	lxi	d,MSGOK
	call	PRTZS
	jmp	CMDLP

; ---------------------------------------------------------------------------
; INITALL / CLRVARS
; ---------------------------------------------------------------------------
INITALL:
	mvi	a,2		; PROGLEN = 2 (end marker word)
	sta	PROGLEN
	mvi	a,0
	sta	PROGLEN+1
	lxi	h,PROGB
	mvi	m,0
	inx	h
	mvi	m,0
	mvi	a,0FFh
	sta	SEED
	sta	SEED+1
	call	CLRVARS
	ret

CLRVARS:
	lxi	h,NUMV
	lxi	b,NUMVSZ
	mvi	e,0
cv1:	mov	m,e
	inx	h
	dcx	b
	mov	a,b
	ora	c
	jnz	cv1
	lxi	h,STRV
	lxi	b,STRVSZ
	mvi	e,0FFh
cv2:	mov	m,e
	inx	h
	dcx	b
	mov	a,b
	ora	c
	jnz	cv2
	lxi	h,ARRD
	lxi	b,ARRDSZ
	mvi	e,0FFh
cv3:	mov	m,e
	inx	h
	dcx	b
	mov	a,b
	ora	c
	jnz	cv3
	xra	a
	sta	STRP
	sta	STRP+1
	sta	ARRPW
	sta	ARRPW+1
	sta	FORP
	sta	SUBP
	sta	COL
	lxi	h,TMPBUF
	shld	TMPP
	ret

; ---------------------------------------------------------------------------
; error exit: A = error number. Resets stack, prints message + OK, CMDLP.
; ---------------------------------------------------------------------------
ERROR:
	lhld	SPSAV
	sphl
	sta	ERNUM
	mvi	e,C_QMARK
	call	PRTCH
	lda	ERNUM
	mov	c,a
	lxi	h,MSGTAB
er1:	mov	a,c
	ora	a
	jz	er2
	mov	b,m		; entry length
	inx	h
	mov	e,b
	mvi	d,0
	dad	d		; skip entry text
	dcr	c
	jmp	er1
er2:	mov	b,m		; length of our entry
	inx	h
er3:	mov	a,m
	mov	e,a
	push	h
	push	b
	call	PRTCH
	pop	b
	pop	h
	inx	h
	dcr	b
	jnz	er3
	call	PRTCRLF
	lxi	d,MSGOK
	call	PRTZS
	jmp	CMDLP

; ---------------------------------------------------------------------------
; console helpers
; ---------------------------------------------------------------------------
PRTCH:				; char in E
	mvi	c,2
	call	5
	mov	a,e
	cpi	C_CR
	jz	pc1
	inr	a
	sta	COL
	ret
pc1:	mvi	a,0
	sta	COL
	ret

PRTCRLF:
	mvi	e,C_CR
	call	PRTCH
	mvi	e,C_LF
	call	PRTCH
	ret

PRTZS:				; zero-terminated string at DE
	mov	a,d
	ora	e
	rz
pz1:	ldax	d
	ora	a
	rz
	push	d		; save string ptr
	mov	e,a		; char into E
	call	PRTCH
	pop	d
	inx	d
	jmp	pz1

PRTSTR:				; HL = ptr, B = len
	mov	a,b
	ora	a
	rz
	mov	e,m
	push	h
	push	b
	call	PRTCH
	pop	b
	pop	h
	inx	h
	dcr	b
	jmp	PRTSTR

; PNDIV10: HL = HL/10, A = remainder
PNDIV10:
	xra	a
	mvi	b,16
pd1:	dad	h
	ral
	cpi	10
	jc	pd2
	sui	10
	inx	h
pd2:	dcr	b
	jnz	pd1
	ret

; NUMDGS: signed HL -> digits in PNDGT (low first), B = count, NDNEG = sign
NUMDGS:
	xra	a
	sta	NDNEG
	mov	a,h
	ora	a
	jp	nd1
	mvi	a,1
	sta	NDNEG
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
nd1:	lxi	d,PNDGT
	mvi	b,0
nd2:	push	b
	call	PNDIV10
	pop	b
	stax	d
	inx	d
	inr	b
	mov	a,h
	ora	l
	jnz	nd2
	ret

PRTNUM2:			; signed decimal HL
	call	NUMDGS
	lda	NDNEG
	ora	a
	jz	pn1
	mvi	e,C_MINUS
	call	PRTCH
pn1:				; fall through: print PNDGT reversed, B digits
PRTDGS:
	lxi	h,PNDGT
	mov	a,b
	mov	e,a
	mvi	d,0
	dad	d
	dcx	h
pn2:	mov	a,m
	adi	48
	mov	e,a
	push	h
	push	b
	call	PRTCH
	pop	b
	pop	h
	dcx	h
	dcr	b
	jnz	pn2
	ret

PRNTV:				; PRINT numeric: MS leading space if >= 0
	mov	a,h
	ora	a
	jp	pv1
	jmp	PRTNUM2
pv1:	push	h
	mvi	e,C_SP
	call	PRTCH
	pop	h
	jmp	PRTNUM2

PRTNUMU:			; unsigned HL (for BYTES FREE)
	lxi	d,PNDGT
	mvi	b,0
pu1:	push	b
	call	PNDIV10
	pop	b
	stax	d
	inx	d
	inr	b
	mov	a,h
	ora	l
	jnz	pu1
	jmp	PRTDGS

; ---------------------------------------------------------------------------
; line input: RDLIN -> buffer at INBFP, uppercased outside quotes, echo
; ---------------------------------------------------------------------------
RDLIN:
	mvi	a,0
	sta	RDLN
	sta	QFL
rl0:	mvi	c,1
	call	5
	cpi	C_CR
	jz	rlend
	cpi	C_LF
	jz	rl0
	cpi	C_BS
	jz	rlbs
	cpi	C_SP
	jc	rl0
	cpi	127
	jnc	rl0
	mov	d,a		; keep char in D
	lda	QFL
	ora	a
	jnz	rlq
	mov	a,d
	cpi	97		; 'a'
	jc	rlf
	cpi	123
	jnc	rlf
	sui	32
	mov	d,a
rlq:	mov	a,d
rlf:	mov	a,d
	cpi	C_DQ
	jnz	rlst
	lda	QFL
	xri	1
	sta	QFL
rlst:	lda	RDLN
	cpi	128
	jnc	rl0
	push	d		; save char
	mov	e,a
	mvi	d,0
	lhld	INBFP
	dad	d
	pop	d		; restore char in D
	mov	m,d
	mov	a,d
	mov	e,a
	push	d
	push	h
	call	PRTCH
	pop	h
	pop	d
	lda	RDLN
	inr	a
	sta	RDLN
	jmp	rl0

rlend:
	lda	RDLN
	mov	e,a
	mvi	d,0
	lhld	INBFP
	dad	d
	mvi	m,0
	jmp	PRTCRLF

rlbs:
	lda	RDLN
	ora	a
	jz	rl0
	dcr	a
	sta	RDLN
	mov	e,a
	mvi	d,0
	lhld	INBFP
	dad	d
	mvi	m,0
	mvi	e,C_BS
	call	PRTCH
	mvi	e,C_SP
	call	PRTCH
	mvi	e,C_BS
	call	PRTCH
	jmp	rl0

READLN:
	lxi	h,INBUF
	shld	INBFP
	call	RDLIN
	ret

READRD:
	lxi	h,RDBUF
	shld	INBFP
	call	RDLIN
	ret

; ---------------------------------------------------------------------------
; text scanning
; ---------------------------------------------------------------------------
SKIPSP:
	lhld	TXTP
	mov	a,m
	cpi	C_SP
	rnz
	inx	h
	shld	TXTP
	jmp	SKIPSP

GETA:				; A = [TXTP], Z if A==0
	lhld	TXTP
	mov	a,m
	ora	a
	ret

ADV:
	lhld	TXTP
	inx	h
	shld	TXTP
	ret

ISDIG:				; A; CY=1 if '0'..'9' (A preserved)
	sta	ISDT
	sui	48
	cpi	10
	lda	ISDT
	ret


ISALF:				; A; CY=1 if 'A'..'Z' (A preserved)
	sta	ISDT
	sui	65
	cpi	26
	lda	ISDT
	ret


PSYN:
	mvi	a,EMSND
	jmp	ERROR

PTMI:
	mvi	a,EMTMI
	jmp	ERROR

; REQW: HL = word ptr (NUL-term uppercase). If text at TXTP matches the
; word with a non-identifier boundary char after it: advance TXTP, Z=1.
REQW:
	shld	RWWRD
	lhld	TXTP
	shld	SAVPT
	xchg			; DE = text
	lhld	RWWRD
rq1:	mov	a,m
	ora	a
	jz	rqend
	mov	b,a
	ldax	d
	cmp	b
	jnz	rqfail
	inx	h
	inx	d
	jmp	rq1
rqend:	ldax	d
	sta	KWCH2
	call	ISALF
	jc	rqfail
	lda	KWCH2
	call	ISDIG
	jc	rqfail
	lda	KWCH2
	cpi	C_DOL
	jz	rqfail
	xchg
	shld	TXTP
	xra	a
	ret
rqfail:
	lhld	SAVPT
	shld	TXTP
	mvi	a,1
	ora	a
	ret

; PARSNUM: parse digits at TXTP -> HL (NUMACC); none -> SYNTAX
PARSNUM:
	call	SKIPSP
	lxi	h,0
	shld	NUMACC
	mvi	a,0
	sta	NUMCNT
pp1:	call	GETA
	call	ISDIG
	jnc	pp2
	lhld	NUMACC
	dad	h		; 2a
	push	h
	dad	h		; 4a
	dad	h		; 8a
	pop	d		; DE = 2a
	dad	d		; HL = 10a
	mov	b,h
	mov	c,l		; BC = 10a
	lhld	TXTP
	mov	a,m
	sui	48
	mov	e,a
	mvi	d,0		; DE = digit
	mov	h,b
	mov	l,c		; HL = 10a
	dad	d		; 10a + digit
	shld	NUMACC
	call	ADV
	lda	NUMCNT
	inr	a
	sta	NUMCNT
	jmp	pp1
pp2:	lda	NUMCNT
	ora	a
	jz	PSYN
	lhld	NUMACC
	ret

; ---------------------------------------------------------------------------
; program store: records [num:2][len:1][text len bytes][0]; PROGLEN counts
; everything incl. the final 0,0 end marker.
; ---------------------------------------------------------------------------
; INSLN: DE = line number, HL = text ptr, B = length
INSLN:
	shld	INSTXT
	mov	a,d
	sta	INSNUM+1
	mov	a,e
	sta	INSNUM
	mov	a,b
	sta	INSLEN
	lxi	h,PROGB
	shld	PGWALK
ins1:	lhld	PGWALK
	mov	e,m
	inx	h
	mov	d,m
	mov	a,d
	ora	e
	jz	ins4
	lhld	INSNUM
	mov	a,e
	sub	l
	mov	a,d
	sbb	h
	jz	insdel
	jc	ins3
	jmp	ins4
ins3:	lhld	PGWALK
	inx	h
	inx	h
	mov	a,m		; len
	adi	2
	mov	e,a
	mvi	d,0
	dad	d
	shld	PGWALK
	jmp	ins1
ins4:	lda	INSLEN
	adi	4
	sta	INSSZ
	lhld	PROGLEN
	mov	e,a
	mvi	d,0
	dad	d
	lxi	d,PROGSZ
	mov	a,l
	sub	e
	mov	a,h
	sbb	d
	jnc	insOOM
	; move up: src = PGWALK (record start)
	lda	INSSZ
	mov	b,a
	mvi	c,0
	lhld	PGWALK
	shld	MVSRC
	dad	b
	shld	MVDST
	; MVLEN = PROGB + PROGLEN - MVSRC
	lhld	PROGLEN
	xchg			; DE = PROGLEN value
	lxi	h,PROGB
	dad	d		; HL = PROGB + PROGLEN
	xchg			; DE = program end
	lhld	MVSRC
	mov	a,e
	sub	l
	mov	e,a
	mov	a,d
	sbb	h
	mov	d,a
	xchg			; HL = MVLEN
	shld	MVLEN
	call	MOVUP
	; write record
	lhld	MVSRC
	lda	INSNUM
	mov	m,a
	inx	h
	lda	INSNUM+1
	mov	m,a
	inx	h
	lda	INSLEN
	mov	m,a
	inx	h
	shld	PGWALK
	lhld	INSTXT
	xchg
	lhld	PGWALK
ic1:	lda	INSLEN
	ora	a
	jz	ic2
	ldax	d
	mov	m,a
	inx	h
	inx	d
	lda	INSLEN
	dcr	a
	sta	INSLEN
	jmp	ic1
ic2:	mvi	m,0
	lhld	PROGLEN
	lda	INSSZ
	mov	e,a
	mvi	d,0
	dad	d
	shld	PROGLEN
	ret
insOOM:
	mvi	a,EMOOM
	jmp	ERROR
insdel:
	call	DELOLD
	jmp	ins4

; DELOLD: delete record at PGWALK-2
DELOLD:
	lhld	PGWALK
	shld	MVDST
	lxi	d,2
	dad	d
	mov	a,m
	adi	4
	sta	INSSZ
	mov	b,a
	mvi	c,0
	dad	b
	shld	MVSRC
	lhld	PROGLEN
	xchg			; DE = PROGLEN value
	lxi	h,PROGB
	dad	d		; HL = PROGB + PROGLEN
	xchg			; DE = program end
	lhld	MVSRC
	mov	a,e
	sub	l
	mov	e,a
	mov	a,d
	sbb	h
	mov	d,a
	xchg			; HL = MVLEN
	shld	MVLEN
	call	MOVDN
	lhld	PROGLEN
	lda	INSSZ
	mov	e,a
	mvi	d,0
	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	mov	h,a
	shld	PROGLEN
	ret

; DELLN: DE = line number; delete if present
DELLN:
	mov	a,d
	sta	INSNUM+1
	mov	a,e
	sta	INSNUM
	lxi	h,PROGB
	shld	PGWALK
dl1:	lhld	PGWALK
	mov	e,m
	inx	h
	mov	d,m
	mov	a,d
	ora	e
	rz
	lhld	INSNUM
	mov	a,e
	sub	l
	mov	a,d
	sbb	h
	jz	dl2
	jc	dl3
	ret
dl2:	call	DELOLD
	ret
dl3:	lhld	PGWALK
	inx	h
	inx	h
	mov	a,m
	adi	2
	mov	e,a
	mvi	d,0
	dad	d
	shld	PGWALK
	jmp	dl1

; FINDLN: DE = target; HL = record ptr, Z = found
FINDLN:
	lxi	h,PROGB
fl1:	mov	c,m
	inx	h
	mov	b,m
	inx	h
	push	h
	mov	a,b
	ora	c
	jz	fl9
	mov	a,c
	cmp	e
	jnz	fl2
	mov	a,b
	cmp	d
	jz	fl8
fl2:	pop	h
	mov	c,m		; len at rec+2
	mvi	b,0
	inx	b
	inx	b		; BC = len+2
	dad	b		; DE (target) preserved
	jmp	fl1
fl8:	pop	h
	dcx	h
	dcx	h
	xra	a
	ret
fl9:	pop	h
	mvi	a,1
	ora	a
	ret

; MOVUP / MOVDN: MVDST, MVSRC, MVLEN (word)
MOVUP:
	lhld	MVLEN
	mov	a,h
	ora	l
	rz
	mov	b,h
	mov	c,l
	lhld	MVSRC
	dad	b
	dcx	h		; HL = src end
	shld	MU1
	lhld	MVDST
	dad	b
	dcx	h
	xchg			; DE = dst end
	lhld	MU1
mu1:	mov	a,m
	stax	d
	dcx	h
	dcx	d
	dcx	b
	mov	a,b
	ora	c
	jnz	mu1
	ret

MOVDN:
	lhld	MVLEN
	mov	a,h
	ora	l
	rz
	mov	b,h
	mov	c,l
	lhld	MVSRC
	xchg
	lhld	MVDST
	xchg			; HL = dst, DE = src
md1:	ldax	d
	mov	m,a
	inx	h
	inx	d
	dcx	b
	mov	a,b
	ora	c
	jnz	md1
	ret

; ---------------------------------------------------------------------------
; EXEC
; ---------------------------------------------------------------------------
EXECIMM:
	lxi	h,0FFFFh
	shld	RECP
	call	EXEC
	ret

EXEC:
ex1:	call	SKIPSP
	call	GETA
	jz	exEOL
	cpi	C_COL
	jnz	ex2
	call	ADV
	jmp	ex1
ex2:	cpi	C_APO		; apostrophe = REM
	jnz	ex3
	call	SKIPTOEND
	jmp	ex1
ex3:	call	DSPTCH
	jz	ex4
	call	GETA
	call	ISALF
	jc	exlet
	jmp	exsyn
exlet:	lxi	h,STLET
ex4:	call	RUNCALL
	lxi	h,TMPBUF	; free string temps
	shld	TMPP
	jmp	ex1
exsyn:	jmp	PSYN
RUNCALL:
	pchl

exEOL:
	lhld	RECP
	mov	a,h
	cpi	0FFh
	jnz	exprg
	mov	a,l
	cpi	0FFh
	jnz	exprg
	ret			; immediate mode: RECP = 0FFFFh
exprg:	mov	c,m
	inx	h
	mov	b,m		; BC = rec num (discard)
	inx	h
	mov	c,m		; C = len
	mov	a,c
	adi	4
	mov	e,a
	mvi	d,0
	lhld	RECP
	dad	d
	shld	RECP
	mov	a,m
	inx	h
	ora	m
	jnz	exnext
	ret
exnext:
	dcx	h
	lxi	d,3
	dad	d
	shld	TXTP
	jmp	ex1

SKIPTOEND:
	lhld	TXTP
ste1:	mov	a,m
	ora	a
	jz	ste2
	inx	h
	jmp	ste1
ste2:	shld	TXTP
	ret

; ---------------------------------------------------------------------------
; DSPTCH: keyword scan on KWTAB at TXTP.
; Z + HL=routine addr + TXTP advanced on match; NZ otherwise.
; ---------------------------------------------------------------------------
DSPTCH:
	lxi	h,KWTAB
	shld	KWALK
ds1:	lhld	KWALK
	mov	a,m
	ora	a
	jz	dsnone
	sta	KWLEN
	mvi	c,0
ds2:	lda	KWLEN
	cmp	c
	jz	dsok
	lhld	KWALK
	mov	a,c
	inx	h
	mov	e,a
	mvi	d,0
	dad	d
	mov	a,m		; keyword char
	mov	b,a
	lhld	TXTP
	mov	e,c
	mvi	d,0
	dad	d
	mov	a,m		; text char
	cmp	b
	jnz	dsmiss
	inr	c
	jmp	ds2
dsok:	lhld	TXTP
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	mov	a,m
	sta	KWCH2
	call	ISALF
	jc	dsmiss
	lda	KWCH2
	call	ISDIG
	jc	dsmiss
	lda	KWCH2
	cpi	C_DOL
	jz	dsmiss
	lhld	TXTP
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	shld	TXTP
	lhld	KWALK
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	inx	h
	mov	e,m
	inx	h
	mov	d,m
	mov	l,e
	mov	h,d
	xra	a
	ret
dsmiss:
	lhld	KWALK
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	inx	h
	inx	h
	inx	h
	shld	KWALK
	jmp	ds1
dsnone:
	mvi	a,1
	ora	a
	ret

; ---------------------------------------------------------------------------
; FNDFUN: function scan on FUNTAB at TXTP (function must be followed by '(').
; Z + HL=routine addr + TXTP advanced on match; NZ otherwise.
; ---------------------------------------------------------------------------
FNDFUN:
	lxi	h,FUNTAB
	shld	KWALK
fd1:	lhld	KWALK
	mov	a,m
	ora	a
	jz	fdnone
	sta	KWLEN
	mvi	c,0
fd2:	lda	KWLEN
	cmp	c
	jz	fdok
	lhld	KWALK
	mov	a,c
	inx	h
	mov	e,a
	mvi	d,0
	dad	d
	mov	a,m		; keyword char
	mov	b,a
	lhld	TXTP
	mov	e,c
	mvi	d,0
	dad	d
	mov	a,m		; text char
	cmp	b
	jnz	fdmiss
	inr	c
	jmp	fd2
fdok:	lhld	TXTP
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	mov	a,m
	sta	KWCH2
	call	ISALF
	jc	fdmiss
	lda	KWCH2
	call	ISDIG
	jc	fdmiss
	lda	KWCH2
	cpi	C_LP
	jnz	fdmiss
	lhld	TXTP
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	shld	TXTP
	lhld	KWALK
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	inx	h
	mov	e,m
	inx	h
	mov	d,m
	mov	l,e
	mov	h,d
	xra	a
	ret
fdmiss:
	lhld	KWALK
	lda	KWLEN
	mov	e,a
	mvi	d,0
	dad	d
	inx	h
	inx	h
	inx	h
	shld	KWALK
	jmp	fd1
fdnone:
	mvi	a,1
	ora	a
	ret

; ---------------------------------------------------------------------------
; variables: PARNM / PARVAR / SLOTIDX / VARADR
; ---------------------------------------------------------------------------
PARNM:
	call	SKIPSP
	call	GETA
	call	ISALF
	jnc	PSYN
	lhld	TXTP
	mov	a,m
	sui	65
	sta	VALET
	call	ADV
	mvi	a,10
	sta	VADIG
	call	GETA
	call	ISDIG
	jnc	pnm1
	lhld	TXTP
	mov	a,m
	sui	48
	sta	VADIG
	call	ADV
pnm1:	mvi	a,0
	sta	VASTR
	call	GETA
	cpi	C_DOL
	jnz	pnm2
	mvi	a,1
	sta	VASTR
	call	ADV
pnm2:	ret

PARVAR:
	call	PARNM
	mvi	a,0
	sta	VAELEM
	call	GETA
	cpi	C_LP
	rnz
	lda	VASTR
	ora	a
	jnz	PSYN
	call	ADV
	call	ARRDADR		; descriptor before index expr clobbers VALET
	shld	DESW
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	push	h		; index
	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	lhld	DESW
	mov	c,m
	inx	h
	mov	b,m
	mov	a,c
	cpi	0FFh
	jnz	pva2
	mov	a,b
	cpi	0FFh
	jnz	pva2
	call	ARAUTO
pva2:	pop	d		; DE = index
	push	d		; keep on stack for pvaok
	lhld	DESW		; recheck dim after autodim
	mov	c,m
	inx	h
	mov	b,m
	inx	b		; dim+1
	mov	a,e
	cmp	c
	mov	a,d
	sbb	b
	jc	pvaok
	mvi	a,EMBSU
	jmp	ERROR
pvaok:
	lhld	DESW
	lxi	d,2
	dad	d
	mov	e,m
	inx	h
	mov	d,m		; DE = off
	lxi	h,ARRP
	dad	d		; HL = data base
	push	h
	pop	d		; DE = base
	pop	h		; index
	dad	h		; 2*index
	dad	d		; HL = element addr
	shld	VAEADR
	mvi	a,1
	sta	VAELEM
	ret

; SLOTIDX: HL = VALET*11 + VADIG
SLOTIDX:
	lda	VALET
	mov	l,a
	mvi	h,0
	push	h		; L
	dad	h		; 2L
	push	h		; 2L
	dad	h		; 4L
	dad	h		; 8L
	pop	d		; 2L
	dad	d		; 10L
	pop	d		; L
	dad	d		; 11L
	lda	VADIG
	mov	e,a
	mvi	d,0
	dad	d
	ret

VARADR:
	call	SLOTIDX
	dad	h
	lxi	d,NUMV
	dad	d
	ret

; ARRDADR: HL = &ARRD[4*(VALET*11+VADIG)]
ARRDADR:
	call	SLOTIDX
	dad	h
	dad	h
	lxi	d,ARRD
	dad	d
	ret

; ARAUTO: auto-dim 0..10 (desc ptr in DESW)
ARAUTO:
	lhld	ARRPW
	lxi	b,22
	dad	b
	lxi	b,ARRPSZ
	mov	a,l
	sub	c
	mov	a,h
	sbb	b
	jc	aaOK
	mvi	a,EMOOM
	jmp	ERROR
aaOK:	lhld	DESW
	mvi	m,10		; dim lo
	inx	h
	mvi	m,0		; dim hi
	inx	h
	lda	ARRPW
	mov	m,a
	inx	h
	lda	ARRPW+1
	mov	m,a
	lhld	ARRPW
	lxi	b,22
	dad	b
	shld	ARRPW
	ret

; ---------------------------------------------------------------------------
; stores
; ---------------------------------------------------------------------------
STORENUM:			; HL = value
	shld	VALW
	lda	VAELEM
	ora	a
	jnz	sn1
	call	VARADR
	shld	VAEADR
sn1:	lhld	VALW
	xchg			; DE = value
	lhld	VAEADR
	mov	m,e
	inx	h
	mov	m,d
	ret

STORESTR:			; HL = ptr, B = len
	shld	SSRC
	mov	a,b
	sta	SLEN
	sta	SLEN2
	ora	a
	jz	ss0
	lhld	STRP
	mov	e,a
	mvi	d,0
	dad	d
	inx	h
	lxi	d,STRSZ
	mov	a,l
	sub	e
	mov	a,h
	sbb	d
	jc	ss2		; fits (end < STRSZ)
	mvi	a,EMOOM
	jmp	ERROR
ss2:	lhld	STRP
	shld	SOFF
	xchg			; DE = offset
	lxi	h,STRSP
	dad	d		; HL = STRSP + off
	mov	m,b		; len byte
	inx	h
	shld	SDEST
	lhld	SSRC
	xchg			; DE = src
	lhld	SDEST
ss3:	lda	SLEN
	ora	a
	jz	ss4
	ldax	d
	mov	m,a
	inx	h
	inx	d
	lda	SLEN
	dcr	a
	sta	SLEN
	jmp	ss3
ss4:	lda	SLEN2
	mov	e,a
	mvi	d,0
	lhld	STRP
	dad	d
	inx	h
	shld	STRP
	call	SLOTIDX
	dad	h
	lxi	d,STRV
	dad	d
	shld	SVADR
	lhld	SOFF
	xchg			; DE = offset
	lhld	SVADR
	mov	m,e
	inx	h
	mov	m,d
	ret
ss0:	call	SLOTIDX
	dad	h
	lxi	d,STRV
	dad	d
	mvi	m,0FFh
	inx	h
	mvi	m,0FFh
	ret

; ---------------------------------------------------------------------------
; statements
; ---------------------------------------------------------------------------
STREM:
	call	SKIPTOEND
	ret

STLET:
	call	PARVAR
	call	SAVEVAR		; RHS expression reparses names: protect target
	call	SKIPSP
	call	GETA
	cpi	C_EQ
	jnz	PSYN
	call	ADV
	call	PEXPR
	call	INRST		; restore target var state
	lda	VASTR
	mov	c,a
	lda	TYF
	cmp	c
	jnz	PTMI
	lda	VASTR
	ora	a
	jz	lt1
	call	STORESTR
	ret
lt1:	call	STORENUM
	ret

STPRINT:
	mvi	a,0
	sta	PRTSEP
pr1:	call	SKIPSP
	call	GETA
	ora	a
	jz	prnl
	cpi	C_COL
	jz	prnl
	call	PEXPR
	lda	TYF
	ora	a
	jnz	prs
	call	PRNTV
	jmp	pr2
prs:	call	PRTSTR
pr2:	mvi	a,0
	sta	PRTSEP
	call	SKIPSP
	call	GETA
	cpi	C_SEMI
	jz	prsemi
	cpi	C_COMMA
	jz	prcomma
	jmp	prnl
prsemi:
	call	ADV
	mvi	a,1
	sta	PRTSEP
	jmp	pr1
prcomma:
	call	ADV
	mvi	a,1
	sta	PRTSEP
prc1:	lda	COL
	ani	7
	jz	pr1
	mvi	e,C_SP
	call	PRTCH
	jmp	prc1
prnl:	lda	PRTSEP
	ora	a
	rnz
	jmp	PRTCRLF

STINPUT:
	call	SKIPSP
	call	GETA
	cpi	C_DQ
	jnz	in1
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jnz	in0
	jmp	PTMI
in0:	call	PRTSTR
	call	SKIPSP
	call	GETA
	cpi	C_SEMI
	jz	in1a
	cpi	C_COMMA
	jz	in1a
	jmp	invars
in1:	mvi	e,C_QMARK
	call	PRTCH
	jmp	invars
in1a:	call	ADV
invars:
in2:	call	PARVAR
	call	SAVEVAR
	mvi	e,C_QMARK
	call	PRTCH
	mvi	e,C_SP
	call	PRTCH
	call	READRD
	lhld	TXTP
	shld	INSAVE
	lxi	h,RDBUF
	shld	TXTP
	lda	BKSTR
	ora	a
	jnz	instr
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	shld	INVAL
	jmp	in3
instr:	call	STRRD
	shld	INVAL
	mov	a,b
	sta	INVALB
in3:	lhld	INSAVE
	shld	TXTP
	call	INRST
	lda	BKSTR
	ora	a
	jnz	in3s
	lhld	INVAL
	call	STORENUM
	jmp	in4
in3s:	lhld	INVAL
	lda	INVALB
	mov	b,a
	call	STORESTR
in4:	call	SKIPSP
	call	GETA
	cpi	C_COMMA
	rnz
	call	ADV
	jmp	in2

; SAVEVAR: snapshot current target-var state (PARVAR result) into BK*
SAVEVAR:
	lda	VASTR
	sta	BKSTR
	lda	VAELEM
	sta	BKELEM
	lhld	VAEADR
	shld	BKADR
	lda	VALET
	sta	BKLET
	lda	VADIG
	sta	BKDIG
	ret

INRST:
	push	h
	lda	BKSTR
	sta	VASTR
	lda	BKELEM
	sta	VAELEM
	lhld	BKADR
	shld	VAEADR
	lda	BKLET
	sta	VALET
	lda	BKDIG
	sta	VADIG
	pop	h
	ret

; STRRD: whole RDBUF as string (strip paired quotes) -> temp
STRRD:
	lxi	h,RDBUF
	mvi	b,0
sr1:	mov	a,m
	ora	a
	jz	sr2
	inr	b
	inx	h
	jmp	sr1
sr2:	lda	RDBUF
	cpi	C_DQ
	jnz	sr5
	mov	a,b
	cpi	2
	jc	sr5
	dcr	b
	dcr	b
	lxi	h,RDBUF
	inx	h
sr5:	shld	SSRC
	mov	a,b
	sta	SLEN
	push	b
	call	TMPNEW
	shld	SDEST
	pop	b
	lda	SLEN
	ora	a
	jz	sr7
	lhld	SSRC
	xchg			; DE = src
	lhld	SDEST
sr6:	ldax	d
	mov	m,a
	inx	h
	inx	d
	dcr	b
	jnz	sr6
sr7:	lhld	SDEST
	lda	SLEN
	mov	b,a
	mvi	a,1
	sta	TYF
	ret

GOTOTAIL:
	lhld	NUMACC
	mov	d,h
	mov	e,l
	call	FINDLN
	jnz	gterr
	shld	RECP
	lxi	d,3
	dad	d
	shld	TXTP
	ret
gterr:
	mvi	a,EMUSL
	jmp	ERROR

STGOTO:
	call	PARSNUM
	jmp	GOTOTAIL

STGOSUB:
	call	PARSNUM		; result stays in NUMACC
	call	PUSHSUB		; save TXTP/RECP after the target number
	jmp	GOTOTAIL

STRETURN:
	lda	SUBP
	ora	a
	jz	rwgerr
	dcr	a
	sta	SUBP
	mov	e,a
	mvi	d,0
	mov	a,e
	add	a
	mov	l,a
	mvi	h,0
	dad	h		; 4*count
	lxi	d,SUBST
	dad	d		; HL = entry
	mov	e,m
	inx	h
	mov	d,m
	push	d		; txtp
	inx	h
	mov	e,m
	inx	h
	mov	d,m
	xchg
	shld	RECP
	pop	h
	shld	TXTP
	ret
rwgerr:
	mvi	a,EMRWG
	jmp	ERROR

STIF:
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,h
	ora	l
	jnz	ift
	call	SKIPTOEND
	ret
ift:	call	SKIPSP
	lxi	h,WORTHEN
	call	REQW
	jz	ift2
	lxi	h,WORGOTO
	call	REQW
	jz	GOTOTAIL
	jmp	PSYN
ift2:	call	SKIPSP
	call	GETA
	call	ISDIG
	jnc	iftret		; THEN <statement>: let EXEC dispatch it
	call	PARSNUM
	jmp	GOTOTAIL
iftret:	ret

; ---------------------------------------------------------------------------
; FOR / NEXT
; ---------------------------------------------------------------------------
STFOR:
	call	PARVAR
	lda	VAELEM
	ora	a
	jnz	PSYN
	lda	VASTR
	ora	a
	jnz	PSYN
	call	SLOTIDX
	shld	FORSLOT		; loop-var slot before expressions clobber VALET
	call	SAVEVAR		; protect loop var across start/limit/step exprs
	call	SKIPSP
	call	GETA
	cpi	C_EQ
	jnz	PSYN
	call	ADV
	call	PEXPR
	call	INRST		; restore loop var state
	lda	TYF
	ora	a
	jnz	PTMI
	call	STORENUM
	lxi	h,WORTO
	call	REQW
	jnz	PSYN
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	shld	FORLIM
	lxi	h,WORSTEP
	call	REQW
	jz	fstp
	lxi	h,1
	shld	FORSTP
	jmp	fpush
fstp:	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	shld	FORSTP
fpush:	lda	FORP
	mov	b,a
	lda	FORSLOT
	mov	c,a		; C = slot byte
fp1:	mov	a,b
	ora	a
	jz	fpnew
	dcr	b
	mov	a,b
	sta	FBD
	push	b
	call	FRADR
	mov	a,m
	cmp	c
	pop	b
	jnz	fp1
	inr	b
	mov	a,b
	sta	FORP
	jmp	ffill
fpnew:	lda	FORP
	cpi	8
	jnc	fpoom
	inr	a
	sta	FORP
ffill:	lda	FORP
	dcr	a
	mov	b,a
	call	FRADR
	mov	m,c		; slot
	inx	h
	lda	FORLIM
	mov	m,a
	inx	h
	lda	FORLIM+1
	mov	m,a
	inx	h
	lda	FORSTP
	mov	m,a
	inx	h
	lda	FORSTP+1
	mov	m,a
	inx	h
	push	h
	lhld	TXTP
	xchg
	pop	h
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	push	h
	lhld	RECP
	xchg
	pop	h
	mov	m,e
	inx	h
	mov	m,d
	ret
fpoom:	mvi	a,EMOOM
	jmp	ERROR

; FRADR: B = frame index -> HL = FORST + 9*B
FRADR:
	mov	l,b
	mvi	h,0
	dad	h
	dad	h
	dad	h
	mov	e,b
	mvi	d,0
	dad	d
	lxi	d,FORST
	dad	d
	ret

STNEXT:
	call	SKIPSP
	call	GETA
	call	ISALF
	jnc	nxnv
	call	PARVAR
	lda	VAELEM
	ora	a
	jnz	PSYN
	lda	VASTR
	ora	a
	jnz	PSYN
	call	SLOTIDX
	shld	FORSLOT
	lda	FORP
nx1:	ora	a
	jz	nwferr
	dcr	a
	mov	b,a
	sta	FRTMP
	push	psw
	call	FRADR
	mov	a,m
	lhld	FORSLOT
	cmp	l
	pop	psw
	jz	nxdo
	jmp	nx1
nxnv:	lda	FORP
	ora	a
	jz	nwferr
	dcr	a
	mov	b,a
	sta	FRTMP
nxdo:	call	FRADR
	shld	FRPTR
	mov	a,m		; slot
	mov	l,a
	mvi	h,0
	dad	h
	lxi	d,NUMV
	dad	d
	shld	VARAD
	mov	c,m
	inx	h
	mov	b,m		; BC = current value
	lhld	FRPTR
	lxi	d,3
	dad	d
	mov	a,m
	mov	e,a
	inx	h
	mov	a,m
	mov	d,a		; DE = step
	mov	a,d
	ani	80h
	push	psw		; step-negative flag
	mov	a,c
	add	e
	mov	e,a
	mov	a,b
	adc	d
	mov	d,a		; DE = new value
	lhld	VARAD
	mov	m,e
	inx	h
	mov	m,d
	lhld	FRPTR
	inx	h
	mov	c,m
	inx	h
	mov	b,m		; BC = limit
	pop	psw
	jnz	nxneg
	mov	h,b
	mov	l,c
	call	SCMP		; A = val(DE) vs lim(HL)
	cpi	1
	jz	nxpop
	jmp	nxloop
nxneg:	mov	h,b
	mov	l,c
	call	SCMP
	cpi	0FFh
	jz	nxpop
nxloop:	lhld	FRPTR
	lxi	d,5
	dad	d
	mov	e,m
	inx	h
	mov	d,m
	xchg
	shld	TXTP
	lhld	FRPTR
	lxi	d,7
	dad	d
	mov	e,m
	inx	h
	mov	d,m
	xchg
	shld	RECP
	ret
nxpop:	lda	FRTMP
	sta	FORP
	ret
nwferr:
	mvi	a,EMNWF
	jmp	ERROR

; ---------------------------------------------------------------------------
; RUN / LIST / NEW / CLEAR / END / STOP / SYSTEM / DIM
; ---------------------------------------------------------------------------
STRUN:
	call	CLRVARS
	lxi	h,PROGB
	shld	RECP
	lxi	d,3
	dad	d
	shld	TXTP
	call	EXEC
	ret

STLIST:
	lxi	h,PROGB
li1:	mov	e,m
	inx	h
	mov	d,m
	inx	h
	mov	a,d
	ora	e
	rz
	push	h
	xchg
	call	PRTNUM2
	mvi	e,C_SP
	call	PRTCH
	pop	h
	mov	b,m
	push	h
	inx	h
	call	PRTSTR
	call	PRTCRLF
	pop	h
	mov	e,b
	mvi	d,0
	dad	d
	inx	h
	inx	h
	jmp	li1

STNEW:
	call	INITALL
	ret

STCLEAR:
	call	CLRVARS
	ret

STEND:
	lhld	SPSAV
	sphl
	ret

STSTOP:
	call	PRTCRLF
	lxi	d,MSGBRK
	call	PRTZS
	lhld	SPSAV
	sphl
	ret

STSYS:
	jmp	0

STDIM:
	call	PARNM
	lda	VASTR
	ora	a
	jnz	PSYN
	call	SKIPSP
	call	GETA
	cpi	C_LP
	jnz	PSYN
	call	ADV
	call	ARRDADR		; descriptor before dim expr clobbers VALET
	shld	DESW
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	shld	DIMV
	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	lhld	DESW
	mov	a,m
	cpi	0FFh
	jnz	redim
	lhld	DIMV
	inx	h
	dad	h
	shld	DIMB
	lhld	ARRPW
	xchg
	lhld	DIMB
	dad	d
	lxi	d,ARRPSZ
	mov	a,l
	sub	e
	mov	a,h
	sbb	d
	jnc	dimoom
	lhld	DIMV
	xchg			; DE = dim
	lhld	DESW
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	lda	ARRPW
	mov	m,a
	inx	h
	lda	ARRPW+1
	mov	m,a
	lhld	ARRPW
	xchg
	lhld	DIMB
	dad	d
	shld	ARRPW
	call	SKIPSP
	call	GETA
	cpi	C_COMMA
	rnz
	call	ADV
	jmp	STDIM
dimoom:
	mvi	a,EMOOM
	jmp	ERROR
redim:
	mvi	a,EMRDA
	jmp	ERROR

; ---------------------------------------------------------------------------
; GOSUB stack
; ---------------------------------------------------------------------------
PUSHSUB:
	lda	SUBP
	cpi	32
	jnc	psOOM
	add	a
	mov	l,a
	mvi	h,0
	dad	h		; 4*count
	lxi	d,SUBST
	dad	d		; HL = entry
	push	h		; keep entry across the lhld loads
	lhld	TXTP
	xchg		; DE = txtp value
	pop	h		; HL = entry
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	push	h
	lhld	RECP
	xchg
	pop	h
	mov	m,e
	inx	h
	mov	m,d
	lda	SUBP
	inr	a
	sta	SUBP
	ret
psOOM:	mvi	a,EMOOM
	jmp	ERROR

; ---------------------------------------------------------------------------
; SAVE / LOAD
; ---------------------------------------------------------------------------
STSAVE:
	call	SAVENM
	lxi	d,0080h
	mvi	c,26
	call	5
	mvi	a,0
	sta	DMAL
	lxi	d,005Ch
	mvi	c,22
	call	5
	lxi	h,PROGB
sv1:	mov	e,m
	inx	h
	mov	d,m
	inx	h
	mov	a,d
	ora	e
	jz	svend
	push	h
	xchg
	call	NUMDGS		; B = count
	lxi	h,PNDGT
	mov	e,b
	mvi	d,0
	dad	d
	dcx	h		; HL = PNDGT+B-1
sv2:	mov	a,m
	adi	48
	call	WRB
	dcx	h
	dcr	b
	jnz	sv2
	mvi	a,C_SP
	call	WRB
	pop	h
	mov	b,m
	push	h
	inx	h
sv3:	mov	a,b
	ora	a
	jz	sv4
	mov	a,m
	call	WRB
	inx	h
	dcr	b
	jmp	sv3
sv4:	mvi	a,C_CR
	call	WRB
	mvi	a,C_LF
	call	WRB
	pop	h
	mov	a,m
	adi	4
	mov	e,a
	mvi	d,0
	dad	d
	jmp	sv1
svend:	lda	DMAL
	cpi	128
	jz	sv6
	mvi	a,C_EOFZ
	call	WRB
	jmp	svend
sv6:	call	FLUSH
	lxi	d,005Ch
	mvi	c,16
	call	5
	ret

WRB:				; A = byte -> file (records of 128)
	push	psw
	lda	DMAL
	cpi	128
	jnz	wrb1
	call	FLUSH
wrb1:	pop	psw
	mov	e,a
	lxi	h,0080h
	lda	DMAL
	mov	d,a
	mvi	a,0
	dad	d
	mov	m,e
	lda	DMAL
	inr	a
	sta	DMAL
	ret

FLUSH:
	lxi	d,005Ch
	mvi	c,21
	call	5
	mvi	a,0
	sta	DMAL
	ret

STLOAD:
	call	SAVENM
	lxi	d,005Ch
	mvi	c,15
	call	5
	cpi	0
	jnz	fnf
	call	STNEW
	mvi	a,0
	sta	RDLL
load1:	lxi	d,005Ch
	mvi	c,20
	call	5
	cpi	0
	jnz	ldend
	lxi	h,0080h
	mvi	b,128
ld1:	mov	a,m
	cpi	C_EOFZ
	jz	ldend
	ora	a
	jz	ldend
	cpi	C_LF
	jz	ld3
	cpi	C_CR
	jz	ld2
	mov	c,a		; char
	lda	RDLL
	cpi	127
	jnc	ld3
	mov	e,a
	mvi	d,0
	lhld	RDBUF
	dad	d
	mov	m,c
	lda	RDLL
	inr	a
	sta	RDLL
	jmp	ld3
ld2:	lda	RDLL
	ora	a
	jz	ld3
	call	LDPROC
	xra	a
	sta	RDLL
ld3:	inx	h
	dcr	b
	jnz	ld1
	jmp	load1
ldend:	lxi	d,005Ch
	mvi	c,16
	call	5
	ret
fnf:	mvi	a,EMFNF
	jmp	ERROR

LDPROC:
	lxi	h,RDBUF
	shld	TXTP
	call	SKIPSP
	call	GETA
	call	ISDIG
	jnc	ldp9
	call	PARSNUM
	mov	d,h
	mov	e,l
	call	SKIPSP
	lhld	TXTP
	shld	SAVPT
	mvi	b,0
ldp1:	call	GETA
	ora	a
	jz	ldp2
	call	ADV
	inr	b
	jmp	ldp1
ldp2:	lhld	SAVPT
	call	INSLN
ldp9:	ret

; SAVENM: parse filename into FCB at 005Ch (up to 8 chars + BAS)
SAVENM:
	lxi	h,005Ch
	mvi	b,36
svf1:	mvi	m,0
	inx	h
	dcr	b
	jnz	svf1
	lxi	h,005Dh
	mvi	b,8
svf2:	mvi	m,C_SP
	inx	h
	dcr	b
	jnz	svf2
	call	SKIPSP
	mvi	b,0
	call	GETA
	cpi	C_DQ
	jz	svq
svn1:	call	GETA
	ora	a
	jz	svnx
	cpi	C_SP
	jz	svnx
	cpi	C_COL
	jz	svnx
	cpi	C_COMMA
	jz	svnx
	cpi	C_SEMI
	jz	svnx
	mov	a,b
	cpi	8
	jnc	svn2
	lxi	h,005Dh
	mov	e,b
	mvi	d,0
	dad	d
	call	GETA
	mov	m,a
svn2:	call	ADV
	inr	b
	jmp	svn1
svq:	call	ADV
svq1:	call	GETA
	ora	a
	jz	PSYN
	cpi	C_DQ
	jz	svq2
	mov	a,b
	cpi	8
	jnc	svq3
	lxi	h,005Dh
	mov	e,b
	mvi	d,0
	dad	d
	call	GETA
	mov	m,a
svq3:	call	ADV
	inr	b
	jmp	svq1
svq2:	call	ADV
svnx:	lxi	h,0065h
	mvi	m,'B'
	inx	h
	mvi	m,'A'
	inx	h
	mvi	m,'S'
	ret

; ---------------------------------------------------------------------------
; expression parser
; ---------------------------------------------------------------------------
PEXPR:
	call	PAND
pe1:	push	b
	push	h
	lxi	h,WOROR
	call	REQW
	pop	h
	pop	b
	rnz
	push	h
	call	PAND
	pop	d
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,e
	ora	l
	mov	l,a
	mov	a,d
	ora	h
	mov	h,a
	mvi	a,0
	sta	TYF
	jmp	pe1

PAND:
	call	PNOT
pa1:	push	b
	push	h
	lxi	h,WORAND
	call	REQW
	pop	h
	pop	b
	rnz
	push	h
	call	PNOT
	pop	d
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,e
	ana	l
	mov	l,a
	mov	a,d
	ana	h
	mov	h,a
	mvi	a,0
	sta	TYF
	jmp	pa1

PNOT:
	lxi	h,WORNOT
	call	REQW
	jz	pnt1
	call	PREL
	ret
pnt1:	call	PNOT
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	ret

PREL:
	call	PSUM
prl1:	push	h
	call	SKIPSP
	call	GETA
	pop	h
	cpi	C_LT
	jz	rl_lt
	cpi	C_GT
	jz	rl_gt
	cpi	C_EQ
	jz	rl_eq
	ret
rl_lt:	push	h
	call	ADV
	call	GETA
	cpi	C_EQ
	jz	rl_le
	cpi	C_GT
	jz	rl_ne
	mvi	a,3
	pop	h
	jmp	rl_go
rl_le:	call	ADV
	mvi	a,4
	pop	h
	jmp	rl_go
rl_ne:	call	ADV
	mvi	a,2
	pop	h
	jmp	rl_go
rl_gt:	push	h
	call	ADV
	call	GETA
	cpi	C_EQ
	jz	rl_ge
	mvi	a,5
	pop	h
	jmp	rl_go
rl_ge:	call	ADV
	mvi	a,6
	pop	h
	jmp	rl_go
rl_eq:	push	h
	call	ADV
	mvi	a,1
	pop	h
rl_go:	sta	RELOP
	call	PSVAL
	call	PSUM
	call	PL2
	lda	TYF
	ora	a
	jnz	rlstr
	lda	TYF2
	ora	a
	jnz	rlmis
	call	SCMP
	jmp	rlres
rlstr:	lda	TYF2
	ora	a
	jz	rlmis
	call	SREL
rlres:	sta	RELAC
	lda	RELOP
	cpi	1
	jz	tst_z
	cpi	2
	jz	tst_nz
	cpi	3
	jz	tst_m
	cpi	4
	jz	tst_np
	cpi	5
	jz	tst_p
	jmp	tst_nm
rlmis:	jmp	PTMI
tst_z:	lda	RELAC
	ora	a
	jz	tstyes
	jmp	tstno
tst_nz:lda	RELAC
	ora	a
	jnz	tstyes
	jmp	tstno
tst_m:	lda	RELAC
	cpi	0FFh
	jz	tstyes
	jmp	tstno
tst_np:lda	RELAC
	cpi	1
	jz	tstno
	jmp	tstyes
tst_p:	lda	RELAC
	cpi	1
	jz	tstyes
	jmp	tstno
tst_nm:lda	RELAC
	cpi	0FFh
	jz	tstno
	jmp	tstyes
tstyes:
	lxi	h,0FFFFh
	mvi	a,0
	sta	TYF
	jmp	prl1
tstno:	lxi	h,0
	mvi	a,0
	sta	TYF
	jmp	prl1

PSUM:
	call	PPROD
ps1:	push	h
	call	SKIPSP
	call	GETA
	pop	h
	cpi	C_PLUS
	jz	psadd
	cpi	C_MINUS
	jz	pssub
	ret
psadd:	call	PSVAL
	call	ADV
	call	PPROD
	call	PL2
	lda	TYF
	ora	a
	jnz	psstr
	lda	TYF2
	ora	a
	jnz	PTMI
	dad	d
	jmp	ps1
psstr:	lda	TYF2
	ora	a
	jz	PTMI
	call	SCONCAT
	jmp	ps1
pssub:	call	PSVAL
	call	ADV
	call	PPROD
	call	PL2
	lda	TYF
	ora	a
	jnz	PTMI
	lda	TYF2
	ora	a
	jnz	PTMI
	mov	a,e
	sub	l
	mov	l,a
	mov	a,d
	sbb	h
	mov	h,a
	jmp	ps1

PPROD:
	call	PUNARY
ppd1:	push	h
	call	SKIPSP
	call	GETA
	pop	h
	cpi	C_STAR
	jz	ppmul
	cpi	C_SLASH
	jz	ppdiv
	push	b
	push	h
	lxi	h,WORMOD
	call	REQW
	pop	h
	pop	b
	jnz	pp9
	call	PSVAL
	call	PUNARY
	call	PL2
	call	CHKNN
	call	SMOD
	jmp	ppd1
pp9:	ret
ppmul:	call	PSVAL
	call	ADV
	call	PUNARY
	call	PL2
	call	CHKNN
	call	SMUL
	jmp	ppd1
ppdiv:	call	PSVAL
	call	ADV
	call	PUNARY
	call	PL2
	call	CHKNN
	call	SDIV
	jmp	ppd1

CHKNN:
	lda	TYF
	ora	a
	jnz	PTMI
	lda	TYF2
	ora	a
	rz
	jmp	PTMI

PUNARY:
	call	SKIPSP
	call	GETA
	cpi	C_MINUS
	jnz	pun1
	call	ADV
	call	PUNARY
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
	ret
pun1:	cpi	C_PLUS
	jnz	pun2
	call	ADV
	jmp	PUNARY
pun2:	jmp	PPRIM

PPRIM:
	call	SKIPSP
	call	GETA
	jz	PSYN
	cpi	C_LP
	jz	pppar
	cpi	C_DQ
	jz	ppstr
	call	ISDIG
	jc	ppnum
	call	ISALF
	jnc	PSYN
	call	FNDFUN
	jnz	ppvv
	call	RUNCALL
	ret
ppvv:	jmp	PPVAR
pppar:	call	ADV
	call	PEXPR
	shld	FRET
	mov	a,b
	sta	FRET2
	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	lhld	FRET
	lda	FRET2
	mov	b,a
	ret
ppnum:	call	PARSNUM
	mvi	a,0
	sta	TYF
	ret
ppstr:	call	ADV
	mvi	b,0
ppst1:	call	GETA
	jz	PSYN
	cpi	C_DQ
	jz	ppst2
	inr	b
	call	ADV
	jmp	ppst1
ppst2:	mov	a,b
	sta	SCLN
	push	b
	call	TMPNEW
	shld	SDEST
	pop	b
	mov	a,b
	ora	a
	jz	ppst3
	lhld	TXTP
	mov	e,b
	mvi	d,0
	mov	a,l
	sub	e
	mov	l,a
	jnc	ppst2b
	dcr	h
ppst2b:
	xchg			; DE = src
	lhld	SDEST
ppst2c:
	ldax	d
	mov	m,a
	inx	h
	inx	d
	dcr	b
	jnz	ppst2c
ppst3:	call	ADV		; past closing quote
	lhld	SDEST
	lda	SCLN
	mov	b,a
	mvi	a,1
	sta	TYF
	ret

PPVAR:
	call	PARNM
	lda	VASTR
	ora	a
	jnz	ppvs
	call	GETA
	cpi	C_LP
	jnz	ppvn
	call	ADV
	call	ARRDADR		; descriptor before index expr clobbers VALET
	shld	DESW
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	push	h		; index
	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	lhld	DESW
	mov	c,m
	inx	h
	mov	b,m
	mov	a,c
	cpi	0FFh
	jnz	ppva2
	mov	a,b
	cpi	0FFh
	jnz	ppva2
	call	ARAUTO
ppva2:	pop	d		; index
	push	d		; keep on stack for ppvaok
	lhld	DESW
	mov	c,m
	inx	h
	mov	b,m
	inx	b
	mov	a,e
	cmp	c
	mov	a,d
	sbb	b
	jc	ppvaok
	mvi	a,EMBSU
	jmp	ERROR
ppvaok:
	lhld	DESW
	lxi	d,2
	dad	d
	mov	e,m
	inx	h
	mov	d,m		; DE = off
	lxi	h,ARRP
	dad	d		; HL = data base
	push	h
	pop	d		; DE = base
	pop	h		; index
	dad	h
	dad	d		; HL = element addr
	mov	e,m
	inx	h
	mov	d,m
	xchg			; HL = value
	mvi	a,0
	sta	TYF
	ret
ppvn:	call	VARADR
	mov	e,m
	inx	h
	mov	d,m
	xchg
	mvi	a,0
	sta	TYF
	ret
ppvs:	call	SLOTIDX
	dad	h
	lxi	d,STRV
	dad	d		; HL = &slot
	mov	e,m
	inx	h
	mov	d,m
	mov	a,e
	cpi	0FFh
	jnz	ppvs1
	mov	a,d
	cpi	0FFh
	jz	ppvse
ppvs1:	lxi	h,STRSP
	dad	d
	mov	b,m		; len
	inx	h		; chars ptr
	mvi	a,1
	sta	TYF
	ret
ppvse:	mvi	b,0
	lxi	h,TMPBUF
	mvi	a,1
	sta	TYF
	ret

; ---------------------------------------------------------------------------
; value save/restore on hw stack
; ---------------------------------------------------------------------------
PSVAL:
	pop	d		; DE = return address
	push	h		; value
	mov	a,b
	push	psw		; length
	lda	TYF
	push	psw		; type
	push	d		; restore return address
	ret
PL2:
	shld	PL2TMP		; save right value
	pop	h
	shld	PL2RET		; save return address
	pop	psw
	sta	TYF2
	pop	psw
	mov	c,a
	pop	d		; DE = left value
	lhld	PL2RET
	push	h		; restore return address
	lhld	PL2TMP		; HL = right value
	ret

; ---------------------------------------------------------------------------
; string temp allocator: TMPNEW: B = len -> HL = ptr (len byte at ptr-1)
; ---------------------------------------------------------------------------
TMPNEW:
	mov	a,b
	ora	a
	jz	tm0
	lhld	TMPP
	mov	e,a
	mvi	d,0
	dad	d
	inx	h		; HL = TMPP + len + 1
	lxi	d,TMPEND
	mov	a,l
	sub	e
	mov	a,h
	sbb	d
	jnc	tmSTL
	lhld	TMPP
	mov	m,b		; length byte
	inx	h		; HL = chars ptr
	push	h
	lhld	TMPP
	mov	e,b
	mvi	d,0
	dad	d
	inx	h
	shld	TMPP
	pop	h
	ret
tm0:	lxi	h,TMPBUF
	ret
tmSTL:	mvi	a,EMSTL
	jmp	ERROR

; ---------------------------------------------------------------------------
; arithmetic (signed) and compare
; ---------------------------------------------------------------------------
SCMP:				; DE vs HL signed -> A in {-1,0,1}
	mov	a,d
	xra	h
	ani	80h
	jnz	scdf
	mov	a,e
	sub	l
	sta	SCMPW
	mov	a,d
	sbb	h
	sta	SCMPW+1
	ora	a
	jnz	scnz
	lda	SCMPW
	ora	a
	jnz	scnz
	xra	a
	ret
scnz:	lda	SCMPW+1
	ora	a
	jm	scneg
	jnz	scpos
	lda	SCMPW
	ani	80h
	jm	scneg
scdf:	mov	a,d
	ora	a
	jm	scneg
scpos:	mvi	a,1
	ret
scneg:	mvi	a,0FFh
	ret

SREL:				; strings: DE,C=left; HL,B=right -> A
	mov	a,c
	cmp	b
	jc	srcntC
	mov	a,b
	sta	SCNT
	jmp	sr0
srcntC:	mov	a,c
	sta	SCNT
sr0:	mov	a,c
	sub	b
	sta	SDFR
	lda	SCNT
	ora	a
	jz	sr3
srl1:	ldax	d
	mov	e,a
	mov	a,m
	cmp	e
	jc	srpos
	jz	srl2
	jmp	srneg
srl2:	inx	d
	inx	h
	lda	SCNT
	dcr	a
	sta	SCNT
	ora	a
	jnz	srl1
sr3:	lda	SDFR
	ora	a
	jm	srneg
	rz
	jmp	srpos
srpos:	mvi	a,1
	ret
srneg:	mvi	a,0FFh
	ret

SMUL:				; DE * HL -> HL signed
	mov	a,d
	xra	h
	ani	80h
	sta	OPS
	mov	a,d
	ora	a
	jp	sm1
	mov	a,d
	cma
	mov	d,a
	mov	a,e
	cma
	mov	e,a
	inx	d
sm1:	mov	a,h
	ora	a
	jp	sm2
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
sm2:	call	UMUL
	lda	OPS
	ora	a
	rz
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
	ret

UMUL:				; unsigned DE*HL -> HL
	lxi	b,0
	mvi	a,16
	push	psw
um1:	mov	a,l
	ani	1
	jz	um2
	mov	a,c
	add	e
	mov	c,a
	mov	a,b
	adc	d
	mov	b,a
um2:	xra	a
	mov	a,h
	rar
	mov	h,a
	mov	a,l
	rar
	mov	l,a
	xra	a
	mov	a,e
	ral
	mov	e,a
	mov	a,d
	ral
	mov	d,a
	pop	psw
	dcr	a
	push	psw
	jnz	um1
	pop	psw
	mov	l,c
	mov	h,b
	ret

SDIV:				; DE / HL -> HL signed (trunc toward 0)
	mov	a,h
	ora	l
	jz	sdz
	mov	a,d
	xra	h
	ani	80h
	sta	OPS
	mov	a,d
	ora	a
	jp	sd1
	mov	a,d
	cma
	mov	d,a
	mov	a,e
	cma
	mov	e,a
	inx	d
sd1:	mov	a,h
	ora	a
	jp	sd2
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
sd2:	call	DIVU
	mov	l,e
	mov	h,d
	lda	OPS
	ora	a
	rz
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
	ret
sdz:	mvi	a,EMDIV
	jmp	ERROR

; DIVU: DE / HL -> HL remainder, DE quotient (unsigned)
DIVU:
	mov	a,h
	ora	l
	jz	dvz
	mov	b,h
	mov	c,l
	lxi	h,0
	mvi	a,16
	push	psw
dv1:	mov	a,e
	ral
	mov	e,a
	mov	a,d
	ral
	mov	d,a
	mov	a,l
	ral
	mov	l,a
	mov	a,h
	ral
	mov	h,a
	mov	a,h
	cmp	b
	jc	dv2
	jnz	dv3
	mov	a,l
	cmp	c
	jc	dv2
dv3:	mov	a,l
	sub	c
	mov	l,a
	mov	a,h
	sbb	b
	mov	h,a
	inx	d
dv2:	pop	psw
	dcr	a
	push	psw
	jnz	dv1
	pop	psw
	ret
dvz:	lxi	d,0
	ret

SMOD:				; DE mod HL -> HL (sign of dividend)
	mov	a,h
	ora	l
	jz	sdz
	mov	a,d
	ani	80h
	sta	OPS
	mov	a,d
	ora	a
	jp	smod1
	mov	a,d
	cma
	mov	d,a
	mov	a,e
	cma
	mov	e,a
	inx	d
smod1:	mov	a,h
	ora	a
	jp	smod2
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
smod2:	call	DIVU		; remainder in HL
	lda	OPS
	ora	a
	rz
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
	ret

; SCONCAT: DE,C = left; HL,B = right -> temp string
SCONCAT:
	mov	a,c
	add	b
	jc	scl
	cpi	128
	jnc	scl
	sta	SCLN
	mov	a,b
	sta	SRLN
	lda	SCLN
	mov	b,a		; B = total
	shld	SCRGT		; right ptr
	mov	a,c
	sta	SLLN
	xchg			; HL=left, DE=right
	shld	SCLFT
	xchg
	call	TMPNEW		; HL = dest
	shld	SCDEST
	lhld	SCLFT
	xchg			; DE = left src
	lhld	SCDEST
sc1:	lda	SLLN
	ora	a
	jz	sc2
	ldax	d
	mov	m,a
	inx	h
	inx	d
	lda	SLLN
	dcr	a
	sta	SLLN
	jmp	sc1
sc2:	lhld	SCRGT
	xchg
	lhld	SCDEST
sc3:	lda	SRLN
	ora	a
	jz	sc4
	ldax	d
	mov	m,a
	inx	h
	inx	d
	lda	SRLN
	dcr	a
	sta	SRLN
	jmp	sc3
sc4:	lhld	SCDEST
	lda	SCLN
	mov	b,a
	mvi	a,1
	sta	TYF
	ret
scl:	mvi	a,EMSTL
	jmp	ERROR

; ---------------------------------------------------------------------------
; built-in functions
; ---------------------------------------------------------------------------
FARGN:				; '(' expr ')' -> HL numeric
	call	SKIPSP
	call	GETA
	cpi	C_LP
	jnz	PSYN
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	shld	FRET
	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	lhld	FRET
	ret

FARGS:				; '(' expr ')' -> HL ptr, B len (string)
	call	SKIPSP
	call	GETA
	cpi	C_LP
	jnz	PSYN
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jz	PTMI
	shld	FRET
	mov	a,b
	sta	FRET2
	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	lhld	FRET
	lda	FRET2
	mov	b,a
	ret

; FARGS1: '(' string-expr only (no closing ')'; caller handles args + ')')
FARGS1:
	call	SKIPSP
	call	GETA
	cpi	C_LP
	jnz	PSYN
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jz	PTMI
	shld	FRET
	mov	a,b
	sta	FRET2
	lhld	FRET
	lda	FRET2
	mov	b,a
	ret

FABS:	call	FARGN
	mov	a,h
	ora	a
	rp
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
	ret

FSGN:	call	FARGN
	mov	a,h
	ora	a
	jm	fsgn1
	mov	a,l
	ora	h
	rnz
	lxi	h,0
	ret
fsgn1:	lxi	h,0FFFFh
	ret

FINT:	call	FARGN
	ret

FPEEK:	call	FARGN
	mov	a,m
	mov	l,a
	mvi	h,0
	ret

FRND:	call	FARGN
	shld	RNDN
	lhld	SEED
	xchg
	lxi	h,25173
	call	UMUL		; HL = 25173 * seed
	lxi	d,13849
	dad	d
	shld	SEED
	lhld	RNDN
	mov	a,h
	ora	l
	jz	frnd0
	ora	h
	jm	frnd0		; N < 0: treat as 0
	xchg			; DE = N
	lhld	SEED
	call	DIVU		; HL = SEED mod N
	ret
frnd0:	lhld	SEED
	ret

FLEN:	call	FARGS
	mov	l,b
	mvi	h,0
	mvi	a,0
	sta	TYF
	ret

FASC:	call	FARGS
	mov	a,b
	ora	a
	jz	fasc0
	mov	a,m
	mov	l,a
	mvi	h,0
	mvi	a,0
	sta	TYF
	ret
fasc0:	lxi	h,0
	mvi	a,0
	sta	TYF
	ret

FVAL:	call	FARGS
	shld	VAPTR
	mov	a,b
	sta	VALEN
	lxi	h,0
	shld	VACC
	xra	a
	sta	VASGN
fv0:	lda	VALEN
	ora	a
	jz	fv9
	lhld	VAPTR
	mov	a,m
	cpi	C_SP
	jnz	fv1
	inx	h
	shld	VAPTR
	lda	VALEN
	dcr	a
	sta	VALEN
	jmp	fv0
fv1:	lda	VALEN
	ora	a
	jz	fv9
	lhld	VAPTR
	mov	a,m
	cpi	C_MINUS
	jnz	fv2
	mvi	a,1
	sta	VASGN
	lhld	VAPTR
	inx	h
	shld	VAPTR
	lda	VALEN
	dcr	a
	sta	VALEN
fv2:	lda	VALEN
	ora	a
	jz	fv8
	lhld	VAPTR
	mov	a,m
	call	ISDIG
	jnc	fv8
	lhld	VACC
	dad	h
	push	h
	dad	h
	dad	h
	pop	d
	dad	d		; HL = 10a
	mov	b,h
	mov	c,l		; BC = 10a
	lhld	VAPTR
	mov	a,m
	sui	48
	mov	e,a
	mvi	d,0
	mov	h,b
	mov	l,c		; HL = 10a
	dad	d
	shld	VACC
	lhld	VAPTR
	inx	h
	shld	VAPTR
	lda	VALEN
	dcr	a
	sta	VALEN
	jmp	fv2
fv8:	lda	VASGN
	ora	a
	jz	fv9
	lhld	VACC
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
	shld	VACC
fv9:	lhld	VACC
	mvi	a,0
	sta	TYF
	ret

FCHR:	call	FARGN
	mov	a,l
	sta	CHRV
	mvi	b,1
	call	TMPNEW
	lda	CHRV
	mov	m,a
	mvi	a,1
	sta	TYF
	ret

FSTR:	call	FARGN
	call	NUMDGS
	mov	a,b
	sta	DGCNT
	inr	b
	mov	a,b
	sta	FSTRL
	call	TMPNEW
	shld	FSPTR
	shld	FSDEST
	lda	NDNEG
	ora	a
	jz	fstr1
	mvi	a,C_MINUS
	jmp	fstr2
fstr1:	mvi	a,C_SP
fstr2:	lhld	FSDEST
	mov	m,a
	lxi	h,PNDGT
	lda	DGCNT
	mov	e,a
	mvi	d,0
	dad	d
	dcx	h
	shld	FSSRC
	lhld	FSDEST
	inx	h
	shld	FSDEST
fstr3:	lda	DGCNT
	ora	a
	jz	fstr4
	lhld	FSSRC
	mov	a,m
	adi	48
	mov	e,a
	lhld	FSDEST
	mov	m,e
	inx	h
	shld	FSDEST
	lhld	FSSRC
	dcx	h
	shld	FSSRC
	lda	DGCNT
	dcr	a
	sta	DGCNT
	jmp	fstr3
fstr4:	lhld	FSPTR
	lda	FSTRL
	mov	b,a
	mvi	a,1
	sta	TYF
	ret

FLEFT:
	call	FARGS1
	shld	ARGP
	mov	a,b
	sta	ARGLN
	call	SKIPSP
	call	GETA
	cpi	C_COMMA
	jnz	PSYN
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	xra	a
	sta	ARGOF
	mov	a,h
	ora	a
	jm	flZ
	lda	ARGLN
	cmp	l
	jc	flL
	mov	a,l
	sta	RSLN
	jmp	flG
flL:	lda	ARGLN
	sta	RSLN
	jmp	flG
flZ:	xra	a
	sta	RSLN
flG:	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	jmp	MAKESUB

FRIGHT:
	call	FARGS1
	shld	ARGP
	mov	a,b
	sta	ARGLN
	call	SKIPSP
	call	GETA
	cpi	C_COMMA
	jnz	PSYN
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,h
	ora	a
	jm	flZ
	lda	ARGLN
	cmp	l
	jc	flL
	mov	a,l
	sta	RSLN
	jmp	frG
frG:	; ARGOF = len - RSLN
	lda	ARGLN
	mov	e,a
	lda	RSLN
	mov	d,a
	mov	a,e
	sub	d
	sta	ARGOF
	jmp	flG

FMID:
	call	FARGS1
	shld	ARGP
	mov	a,b
	sta	ARGLN
	call	SKIPSP
	call	GETA
	cpi	C_COMMA
	jnz	PSYN
	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	dcx	h		; start = n-1
	mov	a,h
	ora	a
	jp	fm1
	lxi	h,0
fm1:	lda	ARGLN
	cmp	l
	jc	fmE
	mov	a,l
	sta	ARGOF
	call	SKIPSP
	call	GETA
	cpi	C_COMMA
	jz	fm2
	lda	ARGLN
	mov	e,a
	mvi	d,0
	lda	ARGOF
	mov	l,a
	mvi	h,0
	mov	a,e
	sub	l
	sta	RSLN
	jmp	fm3
fm2:	call	ADV
	call	PEXPR
	lda	TYF
	ora	a
	jnz	PTMI
	mov	a,h
	ora	a
	jm	fmZ
	lda	ARGLN
	mov	e,a
	mvi	d,0
	lda	ARGOF
	mov	l,a
	mvi	h,0
	mov	a,e
	sub	l
	sta	FMREM
	lda	FMREM
	cmp	l
	jc	fm4
	mov	a,l
	sta	RSLN
	jmp	fm3
fm4:	lda	FMREM
	sta	RSLN
	jmp	fm3
fmZ:	xra	a
	sta	RSLN
	jmp	fm3
fmE:	xra	a
	sta	RSLN
	sta	ARGOF
fm3:	call	SKIPSP
	call	GETA
	cpi	C_RP
	jnz	PSYN
	call	ADV
	jmp	MAKESUB

MAKESUB:			; ARGP, ARGOF, RSLN -> temp string
	lda	RSLN
	sta	RSLN2
	mov	b,a
	call	TMPNEW
	shld	RSPTR
	shld	RDST
	lda	ARGOF
	mov	e,a
	mvi	d,0
	lhld	ARGP
	dad	d
	xchg			; DE = src
	lhld	RDST
ms1:	lda	RSLN
	ora	a
	jz	ms9
	ldax	d
	mov	m,a
	inx	h
	inx	d
	lda	RSLN
	dcr	a
	sta	RSLN
	jmp	ms1
ms9:	lhld	RSPTR
	lda	RSLN2
	mov	b,a
	mvi	a,1
	sta	TYF
	ret

; ---------------------------------------------------------------------------
; keyword tables
; ---------------------------------------------------------------------------
KWTAB:
	db	5
	db	"CLEAR"
	dw	STCLEAR
	db	3
	db	"DIM"
	dw	STDIM
	db	3
	db	"END"
	dw	STEND
	db	3
	db	"FOR"
	dw	STFOR
	db	5
	db	"GOSUB"
	dw	STGOSUB
	db	4
	db	"GOTO"
	dw	STGOTO
	db	2
	db	"IF"
	dw	STIF
	db	5
	db	"INPUT"
	dw	STINPUT
	db	3
	db	"LET"
	dw	STLET
	db	4
	db	"LIST"
	dw	STLIST
	db	4
	db	"LOAD"
	dw	STLOAD
	db	3
	db	"NEW"
	dw	STNEW
	db	4
	db	"NEXT"
	dw	STNEXT
	db	5
	db	"PRINT"
	dw	STPRINT
	db	3
	db	"REM"
	dw	STREM
	db	6
	db	"RETURN"
	dw	STRETURN
	db	3
	db	"RUN"
	dw	STRUN
	db	4
	db	"SAVE"
	dw	STSAVE
	db	4
	db	"STOP"
	dw	STSTOP
	db	6
	db	"SYSTEM"
	dw	STSYS
	db	0

FUNTAB:
	db	3
	db	"ABS"
	dw	FABS
	db	3
	db	"SGN"
	dw	FSGN
	db	3
	db	"INT"
	dw	FINT
	db	3
	db	"RND"
	dw	FRND
	db	4
	db	"PEEK"
	dw	FPEEK
	db	3
	db	"LEN"
	dw	FLEN
	db	3
	db	"ASC"
	dw	FASC
	db	3
	db	"VAL"
	dw	FVAL
	db	4
	db	"CHR$"
	dw	FCHR
	db	4
	db	"STR$"
	dw	FSTR
	db	5
	db	"LEFT$"
	dw	FLEFT
	db	6
	db	"RIGHT$"
	dw	FRIGHT
	db	4
	db	"MID$"
	dw	FMID
	db	0

; ---------------------------------------------------------------------------
; data
; ---------------------------------------------------------------------------
INBUF:	ds	133
RDBUF:	ds	133
TXTP:	ds	2
RECP:	ds	2
SPSAV:	ds	2
BDOSBP:	ds	2
QFL:	ds	1
COL:	ds	1
INBFP:	ds	2
RDLN:	ds	1
RCH:	ds	1
ERNUM:	ds	1
SAVPT:	ds	2
INSAVE:	ds	2
KWALK:	ds	2
KWLEN:	ds	1
KWCH2:	ds	1
RWWRD:	ds	2
NUMACC:	ds	2
NUMCNT:	ds	1
PGWALK:	ds	2
INSNUM:	ds	2
INSLEN:	ds	1
INSTXT:	ds	2
INSSZ:	ds	1
MVSRC:	ds	2
MVDST:	ds	2
MVLEN:	ds	2
MU1:	ds	2
TYF:	ds	1
TYF2:	ds	1
PL2TMP:	ds	2
PL2RET:	ds	2
RELOP:	ds	1
RELAC:	ds	1
SCNT:	ds	1
SDFR:	ds	1
OPS:	ds	1
VALET:	ds	1
VADIG:	ds	1
VASTR:	ds	1
VAELEM:	ds	1
VAEADR:	ds	2
DESW:	ds	2
DIMV:	ds	2
DIMB:	ds	2
VALW:	ds	2
SSRC:	ds	2
SLEN:	ds	1
SLEN2:	ds	1
SOFF:	ds	2
SDEST:	ds	2
SVADR:	ds	2
TMPP:	ds	2
SCRGT:	ds	2
SCLFT:	ds	2
SCDEST:	ds	2
SCLN:	ds	1
SLLN:	ds	1
SRLN:	ds	1
FORP:	ds	1
FBD:	ds	1
FORLIM:	ds	2
FORSTP:	ds	2
FORSLOT:	ds	2
FRPTR:	ds	2
VARAD:	ds	2
SUBP:	ds	1
PRTSEP:	ds	1
BKSTR:	ds	1
BKELEM:	ds	1
BKADR:	ds	2
BKLET:	ds	1
BKDIG:	ds	1
NDNEG:	ds	1
PNDGT:	ds	8
DMAL:	ds	1
RDLL:	ds	1
SEED:	ds	2
ARRPW:	ds	2
STRP:	ds	2
RNDN:	ds	2
DGCNT:	ds	1
FSTRL:	ds	1
FSPTR:	ds	2
FSDEST:	ds	2
FSSRC:	ds	2
ARGP:	ds	2
ARGLN:	ds	1
ARGOF:	ds	1
RSLN:	ds	1
RSLN2:	ds	1
RSPTR:	ds	2
RDST:	ds	2
FMREM:	ds	1
VAPTR:	ds	2
VALEN:	ds	1
VASGN:	ds	1
VACC:	ds	2
SCMPW:	ds	2
ISDT:	ds	1
VAEIDX:	ds	2
FRET:	ds	2
FRET2:	ds	1
INVAL:	ds	2
INVALB:	ds	1
CHRV:	ds	1

NUMV:	ds	572		; 286 numeric vars (letter*11 + digit)
NUMVSZ	equ	572
STRV:	ds	572		; 286 string var offsets (0FFFFh = empty)
STRVSZ	equ	572
ARRD:	ds	1144		; 286 array descriptors: dim(2), off(2)
ARRDSZ	equ	1144
FRTMP:	ds	1
FORST:	ds	72		; 8 frames x 9 bytes
SUBST:	ds	128		; 32 entries x 4 bytes
PROGLEN: ds	2
PROGB:	ds	6144
PROGSZ	equ	6144
STRSP:	ds	2048
STRSZ	equ	2048
TMPBUF:	ds	1024
TMPEND	equ	TMPBUF+1024
ARRP:	ds	2560
ARRPSZ	equ	2560

WOROR:	db	"OR",0
WORAND:	db	"AND",0
WORNOT:	db	"NOT",0
WORTO:	db	"TO",0
WORSTEP: db	"STEP",0
WORTHEN: db	"THEN",0
WORGOTO: db	"GOTO",0
WORMOD:	db	"MOD",0

MSGTAB:
	db	12
	db	"SYNTAX ERROR"
	db	16
	db	"DIVISION BY ZERO"
	db	15
	db	"NEXT WITHOUT FOR"
	db	20
	db	"RETURN WITHOUT GOSUB"
	db	17
	db	"UNDEF'D STATEMENT"
	db	13
	db	"OUT OF MEMORY"
	db	15
	db	"STRING TOO LONG"
	db	12
	db	"BAD SUBSCRIPT"
	db	13
	db	"TYPE MISMATCH"
	db	13
	db	"REDIM'D ARRAY"
	db	14
	db	"FILE NOT FOUND"

MSGBAN:	db	"BAS80 1.0",13,10
	db	"CP/M WORKSTATION",13,10,0
MSGFRE:	db	" BYTES FREE",13,10,0
MSGOK:	db	"OK",13,10,0
MSGBRK:	db	"BREAK",13,10,0

ENDTOP	equ	$

	end
