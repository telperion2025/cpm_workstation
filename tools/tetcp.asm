; ===========================================================================
; TET80.COM - a Tetris game for CP/M 2.2
; ===========================================================================
; Clean-room 8080 implementation for CPM_Workstation. The BSD games/tetris
; implementation is used as a SEMANTIC REFERENCE ONLY: no original code
; is included or derived (see LICENSES/README.md for the licensing split).
;
; House architecture (NANO80/VI80/ADVENT80): direct BDOS I/O, fn 6 direct
; console input, warm boot (jmp 0) on quit or game over, no disk state.
;
; Engine: 10x20 board in RAM, seven tetrominoes x 4 rotations x 4 cells
; from one flat table. Gravity is TURN-BASED (a required-by-context
; deviation): the CP/M console has no keypress timing, so the piece
; falls one row after every successful player command (a blocked move
; or rotation consumes nothing; '.' is an explicit "step" and SPACE
; hard-drops to the floor). The piece locks when gravity is blocked,
; exactly as if the clock had run out. Piece order is a deterministic
; 8-bit LCG (x = x*75+74, piece = x mod 7 + 1, fixed seed 66h) because
; CP/M has no readable clock - documented in docs/10.
;
; Commands: H/LEFT and L/RIGHT slide, K/UP rotates clockwise, J/DOWN or
; '.' steps, SPACE hard-drops, Q quits. Lowercase accepted; ANSI arrow
; sequences (ESC [ A/B/C/D) are translated. A lone ESC consumes one
; following character to test for the CSI introducer and pushes it back
; if it is not '[' (the VI80 idiom - a CP/M console has no timing).
;
; Scoring: 1 point per piece + 10/30/50/80 for 1/2/3/4 lines in one
; lock. 16-bit score, 8-bit line/piece counters.
;
; Assemble: python3 tools/asm80.py -o TET80.COM --origin 0100h tools/tetcp.asm
; Run:      A> TET80
; ===========================================================================

; --------------------------------------------------------------- constants
CR	equ	0Dh
LF	equ	0Ah
ESC	equ	1Bh

; ===========================================================================
; 0100h: warm-start entry, then the RAM cells, then the program
; ===========================================================================
	jmp	START

BOARD:	ds	200		; 20 rows x 10 cols, 0 = empty, else shape id
CURS:	ds	1		; current shape id (1..7)
CURR:	ds	1		; current rotation (0..3)
CURX:	ds	1		; pivot column
CURY:	ds	1		; pivot row (255 = piece hidden, game over)
NEXTS:	ds	1		; next shape id
RN:	ds	1		; LCG state (x = x*75+74 mod 256, seed 66h)
SCOREL:	ds	1		; score low byte
SCOREH:	ds	1		; score high byte
LINES:	ds	1		; lines cleared
PIECES:	ds	1		; pieces locked
GAMEF:	ds	1		; game over flag
PBK:	ds	1		; pushed-back input char (0 = none)
TMPX:	ds	1		; COLLIDE candidate column
TMPY:	ds	1		; COLLIDE candidate row
TMPR:	ds	1		; COLLIDE candidate rotation
CDX:	ds	1		; cell x scratch (BADDR input)
CDY:	ds	1		; cell y scratch (BADDR input)
BKBAK:	ds	2		; saved PTAB block base
ROWP:	ds	2		; saved board row pointer (render)
DSTE:	ds	2		; saved digit buffer dest (PR16B)
REMC:	ds	1		; division remainder scratch
SCR3:	ds	1		; generic scratch counter
ROWY:	ds	1		; row being rendered
NLC:	ds	1		; lines cleared in this lock
LCY:	ds	1		; line-clear scan row
LCZ:	ds	1		; line-clear shift row
DGI:	ds	1		; PR16B digit index
DGC:	ds	1		; PR16B divide counter
DGTS:	ds	5		; PR16B digit stack (filled backwards)
LB:	ds	74		; line buffer: 70 chars + CR LF '$'

; ===========================================================================
; START: initialise, then the render/get-key/dispatch loop
; ===========================================================================
START:
	mvi	a,066h		; LCG seed
	sta	RN
	xra	a
	sta	SCOREL
	sta	SCOREH
	sta	LINES
	sta	PIECES
	sta	GAMEF
	sta	PBK
	lxi	h,BOARD		; clear the board
	lxi	b,200
SB1:	mvi	m,0
	inx	h
	dcx	b
	mov	a,c
	ora	b
	jnz	SB1
	call	NEXTRN		; first piece order
	call	SPAWN		; CURS = NEXTS, NEXTS = next
	jmp	MAIN

; MAIN: render frame, read key, act, check game over
MAIN:	call	RFRAME
	call	GETK
	ora	a			; 0 = ignored input
	jz	MAIN
	cpi	'Q'
	jz	DOQUIT
	cpi	'H'
	jz	DOH
	cpi	'L'
	jz	DOL
	cpi	'K'
	jz	DOK
	cpi	'J'
	jz	DOJ
	cpi	'.'
	jz	DOJ
	cpi	' '
	jz	DOSP
	jmp	MAIN			; unknown key: ignored, no gravity

MCHK:	lda	GAMEF
	ora	a
	jnz	GOVER
	jmp	MAIN

; ------------------------------------------------- commands
; blocked moves/rotations consume nothing: no gravity, piece unchanged
DOH:	lda	CURX
	dcr	a
	sta	TMPX
	jmp	DOMV
DOL:	lda	CURX
	inr	a
	sta	TMPX
	jmp	DOMV
DOMV:	lda	CURY
	sta	TMPY
	lda	CURR
	sta	TMPR
	call	COLLIDE
	ora	a
	jnz	MCHK			; blocked: nothing happens
	lda	TMPX
	sta	CURX
	call	STEP			; success: gravity advances
	jmp	MCHK

DOK:	lda	CURR
	inr	a
	ani	3
	sta	TMPR
	lda	CURX
	sta	TMPX
	lda	CURY
	sta	TMPY
	call	COLLIDE
	ora	a
	jnz	MCHK			; blocked rotation: nothing happens
	lda	TMPR
	sta	CURR
	call	STEP
	jmp	MCHK

DOJ:	call	STEP			; explicit gravity step
	jmp	MCHK

DOSP:	call	DROP			; hard drop: fall to rest, then lock
	jmp	MCHK

DOQUIT:	lxi	h,M_BYE
	call	PRS
	jmp	0			; warm boot

GOVER:	mvi	a,0FFh			; hide the unspawnable piece
	sta	CURY
	call	RFRAME
	call	LBINIT
	lxi	d,M_GOG			; "GAME OVER  SCORE: "
	lxi	h,LB
	call	STRCP0
	shld	DSTE			; save dest end (lhld would destroy it)
	lhld	SCOREL
	mov	b,h
	mov	c,l
	lhld	DSTE
	call	PR16B
	lxi	d,M_GOL			; "  LINES: "
	call	STRCP0
	lda	LINES
	mov	c,a
	mvi	b,0
	call	PR16B
	lxi	d,M_GOP			; "  PIECES: "
	call	STRCP0
	lda	PIECES
	mov	c,a
	mvi	b,0
	call	PR16B
	lxi	h,LB
	call	PRS
	jmp	0			; warm boot

; ===========================================================================
; STEP: gravity. If the piece can fall one row, it does; otherwise it
; locks (and the next piece spawns).
; ===========================================================================
STEP:	lda	CURX
	sta	TMPX
	lda	CURY
	inr	a
	sta	TMPY
	lda	CURR
	sta	TMPR
	call	COLLIDE
	ora	a
	jnz	STEPL
	lda	CURY
	inr	a
	sta	CURY
	ret
STEPL:	call	LOCKSPAWN
	ret

; ===========================================================================
; DROP: fall until blocked, then lock.
; ===========================================================================
DROP:	lda	CURX
	sta	TMPX
	lda	CURY
	inr	a
	sta	TMPY
	lda	CURR
	sta	TMPR
	call	COLLIDE
	ora	a
	jnz	DRPL
	lda	CURY
	inr	a
	sta	CURY
	jmp	DROP
DRPL:	call	LOCKSPAWN
	ret

; ===========================================================================
; LOCKSPAWN: stamp the piece into the board, clear full lines, score,
; and spawn the next piece (setting GAMEF if it does not fit).
; ===========================================================================
LOCKSPAWN:
	lda	CURR
	call	BLKRT			; BKBAK = PTAB block of CURS/CURR
	mvi	a,4
	sta	SCR3
LK1:	lhld	BKBAK
	mov	a,m			; dx
	sta	CDX
	inx	h
	mov	a,m			; dy
	sta	CDY
	inx	h
	shld	BKBAK
	lda	CDY
	mov	b,a
	lda	CURY
	add	b			; py = CURY+dy
	cpi	128
	jnc	LKNEG			; py < 0: top out
	sta	CDY
	lda	CDX
	mov	b,a
	lda	CURX
	add	b			; px = CURX+dx
	sta	CDX
	call	BADDR			; HL = BOARD + py*10 + px
	lda	CURS
	mov	m,a
	jmp	LK2
LKNEG:	mvi	a,1
	sta	GAMEF
LK2:	lda	SCR3
	dcr	a
	sta	SCR3
	ora	a
	jnz	LK1
	call	LINECLR			; clear full rows, add score
	call	SPAWN
	ret

; ===========================================================================
; SPAWN: CURS = NEXTS at (4,0) rot 0, draw a new NEXTS. Sets GAMEF if the
; spawn position collides.
; ===========================================================================
SPAWN:	lda	NEXTS
	sta	CURS
	xra	a
	sta	CURR
	sta	CURY
	mvi	a,4
	sta	CURX
	call	NEXTRN
	lda	CURX
	sta	TMPX
	lda	CURY
	sta	TMPY
	lda	CURR
	sta	TMPR
	call	COLLIDE
	ora	a
	jz	SPN1
	mvi	a,1
	sta	GAMEF
SPN1:	ret

; ===========================================================================
; COLLIDE: piece CURS at candidate (TMPX,TMPY,TMPR) vs board and walls.
; Returns A = 0 if all four cells fit, 1 otherwise.
; Cells above the top (y < 0) are allowed (spawn/rotation headroom).
; Clobbers A, D, E, H, L.
; ===========================================================================
COLLIDE:
	lda	TMPR
	call	BLKRT			; BKBAK = PTAB block base
	lhld	BKBAK
	call	ONEC
	ora	a
	rnz
	lhld	BKBAK
	inx	h
	inx	h
	call	ONEC
	ora	a
	rnz
	lhld	BKBAK
	mvi	a,4			; +4
	add	l
	mov	l,a
	jnc	COLNC334
	inr	h
COLNC334:	call	ONEC
	ora	a
	rnz
	lhld	BKBAK
	mvi	a,6			; +6
	add	l
	mov	l,a
	jnc	COLNC341
	inr	h
COLNC341:	call	ONEC
	ora	a
	rnz
	xra	a
	ret

; ONEC: HL points at a (dx,dy) pair. Checks TMPX+dx, TMPY+dy against the
; walls and the board. Returns A = 0 ok, 1 collide.
; Clobbers A, B, D, E, H, L.
ONEC:	mov	a,m
	sta	CDX
	inx	h
	mov	a,m
	sta	CDY
	lda	CDX			; x = TMPX+dx
	mov	b,a
	lda	TMPX
	add	b
	cpi	128
	jnc	OCBAD			; x < 0
	cpi	10
	jnc	OCBAD			; x > 9
	sta	CDX
	lda	CDY			; y = TMPY+dy
	mov	b,a
	lda	TMPY
	add	b
	cpi	128
	jnc	OCOK0			; y < 0: above the board, allowed
	cpi	20
	jnc	OCBAD			; y > 19
	sta	CDY
	call	BADDR
	mov	a,m
	ora	a
	jnz	OCBAD			; occupied
	xra	a
	ret
OCOK0:	xra	a
	ret
OCBAD:	mvi	a,1
	ret

; BADDR: HL = BOARD + CDY*10 + CDX. Clobbers A, D, E, H, L.
BADDR:	lda	CDY
	mov	c,a
	add	a			; 2y
	add	a			; 4y
	add	a			; 8y
	mov	d,a
	mov	a,c
	add	a			; 2y
	add	d			; 10y
	mov	e,a
	mvi	d,0
	lda	CDX
	add	e			; 10y+x (max 209, 8-bit)
	mov	l,a
	mvi	h,0
	lxi	d,BOARD
	dad	d
	ret

; BLKRT: A = rotation. BKBAK = PTAB + (CURS-1)*32 + rot*8.
; Clobbers A, D, E, H, L.
BLKRT:	rlc
	rlc
	rlc			; rot*8
	mov	b,a
	lda	CURS
	dcr	a
	rlc
	rlc
	rlc
	rlc
	rlc			; (CURS-1)*32
	add	b
	mov	e,a
	mvi	d,0
	lxi	h,PTAB
	dad	d
	shld	BKBAK
	ret

; ===========================================================================
; LINECLR: clear full rows, count them, add the lock score.
; Clobbers A, C, D, E, H, L.
; ===========================================================================
LINECLR:
	xra	a
	sta	NLC
	mvi	a,19
	sta	LCY
LC1:	lda	LCY
	call	ROWF			; A = 1 if row LCY is full
	ora	a
	jz	LC3
	lda	LCY
	sta	LCZ
LC2:	lda	LCZ			; copy row LCZ-1 down to LCZ
	sta	CDY
	xra	a
	sta	CDX
	call	BADDR			; HL = dest row LCZ
	push	h			; save: BADDR clobbers DE
	lda	LCZ
	dcr	a
	sta	CDY
	call	BADDR			; HL = src row LCZ-1
	pop	d			; DE = dest row LCZ
	mvi	c,10
LCS1:	mov	a,m
	stax	d
	inx	h
	inx	d
	dcr	c
	jnz	LCS1
	lda	LCZ
	dcr	a
	sta	LCZ
	ora	a
	jnz	LC2
	xra	a			; clear row 0
	sta	CDY
	sta	CDX
	call	BADDR
	mvi	c,10
LCC1:	mvi	m,0
	inx	h
	dcr	c
	jnz	LCC1
	lda	LINES
	inr	a
	sta	LINES
	lda	NLC
	inr	a
	sta	NLC
	jmp	LC1			; recheck the same row
LC3:	lda	LCY
	ora	a
	jz	LC4
	dcr	a
	sta	LCY
	jmp	LC1
LC4:	lda	NLC			; clamp to 4 and score
	cpi	5
	jc	LC5
	mvi	a,4
LC5:	mov	e,a
	mvi	d,0
	lxi	h,SCTAB
	dad	d
	mov	a,m
	call	ADDSC
	lda	PIECES
	inr	a
	sta	PIECES
	mvi	a,1
	call	ADDSC
	ret

; ROWF: A = row number; returns A = 1 if the row is full, else 0.
; Clobbers A, C, D, E, H, L.
ROWF:	sta	CDY
	xra	a
	sta	CDX
	call	BADDR
	xchg			; DE = row
	mvi	c,10
RF1:	ldax	d
	ora	a
	jz	RFNO
	inx	d
	dcr	c
	jnz	RF1
	mvi	a,1
	ret
RFNO:	xra	a
	ret

; ADDSC: A = value; SCOREL/H += A. Clobbers A, D, E, H, L.
ADDSC:	mov	e,a
	mvi	d,0
	lhld	SCOREL
	dad	d
	shld	SCOREL
	ret

; ===========================================================================
; Random: 8-bit LCG x = x*75 + 74, piece = x mod 7 + 1
; ===========================================================================
; NEWRN: advance RN. Clobbers A, B, C, D.
NEWRN:	lda	RN
	mov	d,a			; r
	add	a			; 2r
	mov	b,a
	add	a			; 4r
	add	a			; 8r
	mov	c,a
	add	a			; 16r
	add	a			; 32r
	add	a			; 64r
	add	b			; 66r
	add	c			; 74r
	add	d			; 75r
	adi	74
	sta	RN
	ret

; PIECER: A = RN value; returns A = piece id 1..7. Clobbers A.
PIECER:
PR1:	cpi	7
	jc	PR2
	sui	7
	jmp	PR1
PR2:	adi	1
	ret

; NEXTRN: NEXTS = next piece from the LCG. Clobbers A.
NEXTRN:
	call	NEWRN
	lda	RN
	call	PIECER
	sta	NEXTS
	ret

; ===========================================================================
; Input. GETK returns A = command char (uppercase), or 0 = ignored input.
; Clobbers A, C, E.
; ===========================================================================
GETK:	lda	PBK
	ora	a
	jz	GK1
	push	psw			; A = pushed-back char
	xra	a
	sta	PBK
	pop	psw
	jmp	GKUP
GK1:	mvi	c,6
	mvi	e,0FFh
	call	5			; BDOS fn 6: A = 0 if no key
	ora	a
	jz	GK1
	cpi	ESC
	jz	GKESC
	jmp	GKUP
GKESC:	call	GKPOLL
	cpi	'['
	jnz	GKPUSH
	call	GKPOLL
	cpi	'A'
	jz	GKK
	cpi	'B'
	jz	GKJ
	cpi	'C'
	jz	GKL
	cpi	'D'
	jz	GKH
	xra	a			; unknown CSI: ignored
	ret
GKK:	mvi	a,'K'
	ret
GKJ:	mvi	a,'J'
	ret
GKL:	mvi	a,'L'
	ret
GKH:	mvi	a,'H'
	ret
GKPUSH:	sta	PBK			; not a CSI: push the char back
	xra	a			; lone ESC is ignored this turn
	ret
GKUP:	cpi	'a'
	jc	GKDN
	cpi	'{'
	jnc	GKDN
	ani	0DFh
GKDN:	ret

; GKPOLL: blocking read of one raw char. Clobbers A, C, E.
GKPOLL:
	mvi	c,6
	mvi	e,0FFh
	call	5
	ora	a
	jz	GKPOLL
	ret

; ===========================================================================
; Rendering
; ===========================================================================
; PRS: print $-string at HL. Clobbers A, D, E, H, L.
PRS:	xchg
	mvi	c,9
	call	5
	ret

; RFRAME: clear screen, draw title, borders, 20 board rows with the
; side panel. Clobbers everything (MAIN holds no live registers).
RFRAME:
	lxi	h,M_CLEAR
	call	PRS
	lxi	h,M_TITLE
	call	PRS
	lxi	h,M_BORDER
	call	PRS
	xra	a
	sta	ROWY
RF1R:	lda	ROWY
	call	BLDROW
	lxi	h,LB
	call	PRS
	lda	ROWY
	inr	a
	sta	ROWY
	cpi	20
	jc	RF1R
	lxi	h,M_BORDER
	call	PRS
	ret

; BLDROW: A = board row; fills LB with '|' + cells + '|' + panel.
; Clobbers A, B, C, D, E, H, L (all state is in cells).
BLDROW:
	sta	ROWY
	call	LBINIT
	lxi	h,LB			; borders
	mvi	m,'|'
	lxi	h,LB+21
	mvi	m,'|'
	lda	ROWY			; copy the board row
	sta	CDY
	xra	a
	sta	CDX
	call	BADDR
	shld	ROWP			; HL = row base
	mvi	c,0			; C = x
BR1:	mov	a,m			; value at (x,ROWY)
	sta	SCR3
	ora	a
	jz	BR2
	dcr	a
	mov	e,a
	mvi	d,0
	lxi	h,CHTAB
	dad	d
	mov	a,m			; A = cell char
	mov	b,a
	mov	a,c			; col = 1 + 2x
	add	a
	adi	1
	mov	e,a
	mvi	d,0
	lxi	h,LB
	dad	d
	mov	m,b
	inx	h
	mov	m,b
BR2:	lhld	ROWP
	inx	h
	shld	ROWP
	inr	c
	mov	a,c
	cpi	10
	jc	BR1
	call	BPS			; stamp the falling piece
	call	PANEL
	ret

; BPS: stamp the falling piece's cells that are on row ROWY.
; Clobbers A, B, C, D, E, H, L.
BPS:	lda	CURR
	call	BLKRT
	mvi	a,4
	sta	SCR3
BPS1:	lhld	BKBAK
	mov	a,m			; dx
	sta	CDX
	inx	h
	mov	a,m			; dy
	sta	CDY
	inx	h
	shld	BKBAK
	lda	CDY
	mov	b,a
	lda	CURY
	add	b			; py
	cpi	128
	jnc	BPS3			; above the board (py < 0)
	mov	b,a
	lda	ROWY
	cmp	b
	jnz	BPS3			; not this row
	lda	CURS			; char = CHTAB[CURS-1]
	dcr	a
	mov	e,a
	mvi	d,0
	lxi	h,CHTAB
	dad	d
	mov	a,m
	mov	b,a			; B = char
	lda	CDX
	mov	c,a
	lda	CURX
	add	c			; px = CURX+dx
	add	a
	adi	1			; col = 1 + 2*px
	mov	e,a
	mvi	d,0
	lxi	h,LB
	dad	d
	mov	m,b
	inx	h
	mov	m,b
BPS3:	lda	SCR3
	dcr	a
	sta	SCR3
	ora	a
	jnz	BPS1
	ret

; PANEL: add the side panel text for row ROWY. Clobbers A, B, C, D, E, H, L.
PANEL:	lda	ROWY
	cpi	0
	jz	PAN0
	cpi	2
	jz	PAN2
	cpi	4
	jz	PAN4
	cpi	6
	jz	PAN6
	cpi	8
	jz	PAN8
	cpi	10
	jz	PAN10
	cpi	12
	jz	PAN12
	ret
PAN0:	lxi	d,M_PNEXT
	lxi	h,LB+25
	call	STRCP0
	shld	DSTE
	lda	NEXTS
	dcr	a
	mov	e,a
	mvi	d,0
	lxi	h,CHTAB
	dad	d
	mov	a,m
	lhld	DSTE
	mov	m,a
	ret
PAN2:	lxi	d,M_PSCORE
	lxi	h,LB+25
	call	STRCP0
	shld	DSTE			; save dest end (lhld would destroy it)
	lhld	SCOREL
	mov	b,h
	mov	c,l
	lhld	DSTE
	call	PR16B
	ret
PAN4:	lxi	d,M_PLINES
	lxi	h,LB+25
	call	STRCP0
	lda	LINES
	mov	c,a
	mvi	b,0
	call	PR16B
	ret
PAN6:	lxi	d,M_PPIECES
	lxi	h,LB+25
	call	STRCP0
	lda	PIECES
	mov	c,a
	mvi	b,0
	call	PR16B
	ret
PAN8:	lxi	d,M_PAN1
	lxi	h,LB+25
	call	STRCP0
	ret
PAN10:	lxi	d,M_PAN2
	lxi	h,LB+25
	call	STRCP0
	ret
PAN12:	lxi	d,M_PAN3
	lxi	h,LB+25
	call	STRCP0
	ret

; LBINIT: fill LB with 70 spaces + CR LF '$'. Clobbers A, C, H, L.
LBINIT:	lxi	h,LB
	mvi	c,70
LI1:	mvi	m,20h
	inx	h
	dcr	c
	jnz	LI1
	mvi	m,CR
	inx	h
	mvi	m,LF
	inx	h
	mvi	m,'$'
	ret

; STRCP0: copy 0-terminated string at DE to buffer at HL; returns HL = end.
; Clobbers A, D, E, H, L.
STRCP0:
SC1:	ldax	d
	ora	a
	rz
	mov	m,a
	inx	d
	inx	h
	jmp	SC1

; ===========================================================================
; PR16B: write BC as decimal at buffer HL; returns HL = end (no padding).
; PR8B: same for an 8-bit value in A.
; ===========================================================================
PR16B:
	shld	DSTE
	mvi	a,4
	sta	DGI
	mvi	a,5
	sta	DGC
PB1:	call	DIV10			; BC -> HL = quotient, A = remainder
	mov	b,h
	mov	c,l
	sta	REMC
	lxi	h,DGTS
	lda	DGI
	mov	e,a
	mvi	d,0
	dad	d
	lda	REMC
	mov	m,a
	lda	DGI
	dcr	a
	sta	DGI
	lda	DGC
	dcr	a
	sta	DGC
	ora	a
	jnz	PB1
	mvi	c,0			; first nonzero digit index
PB2:	lxi	h,DGTS
	mov	e,c
	mvi	d,0
	dad	d
	mov	a,m
	ora	a
	jnz	PB3
	inr	c
	mov	a,c
	cpi	5
	jc	PB2
	lhld	DSTE			; all zero: single '0'
	mvi	m,'0'
	inx	h
	ret
PB3:	lhld	DSTE
PB4:	push	h
	lxi	h,DGTS
	mov	e,c
	mvi	d,0
	dad	d
	mov	a,m
	adi	'0'
	pop	h
	mov	m,a
	inx	h
	inr	c
	mov	a,c
	cpi	5
	jc	PB4
	ret

; DIV10: divide BC by 10. Returns HL = quotient, A = remainder.
; Clobbers A, B, C, D, E, H, L.
DIV10:
	mvi	d,16
	lxi	h,0
	xra	a
	mov	e,a			; E = remainder
DV1:	mov	a,c
	ral
	mov	c,a			; C = C*2, carry = C7
	mov	a,b
	ral
	mov	b,a			; B = B*2 + C7, carry = B7 (the bit)
	mov	a,e
	ral
	mov	e,a			; rem = rem*2 + bit
	cpi	10
	jc	DV2
	sui	10
	mov	e,a
	stc
	jmp	DV3
DV2:	cmc
DV3:	jc	DV3A			; quotient bit = 1
	dad	h			; HL = 2*quot (dad does NOT add carry!)
	jmp	DV3B
DV3A:	dad	h
	inx	h			; +1 for the set bit
DV3B:	dcr	d
	jnz	DV1
	mov	a,e
	ret

; ===========================================================================
; Data
; ===========================================================================
; screen strings ($-terminated, printed with BDOS fn 9)
M_CLEAR:	db	1Bh,"[2J$"
M_TITLE:	db	"TET80  (CP/M 2.2)",CR,LF,"$"
M_BORDER:	db	"+--------------------+",CR,LF,"$"
M_BYE:		db	"Bye.",CR,LF,"$"

; panel/stat strings (0-terminated, copied with STRCP0)
M_PNEXT:	db	"NEXT: ",0
M_PSCORE:	db	"SCORE: ",0
M_PLINES:	db	"LINES: ",0
M_PPIECES:	db	"PIECES: ",0
M_PAN1:		db	"H/L move  K rotate",0
M_PAN2:		db	"J step  SPACE drop",0
M_PAN3:		db	"Q quit",0
M_GOG:		db	"GAME OVER  SCORE: ",0
M_GOL:		db	"  LINES: ",0
M_GOP:		db	"  PIECES: ",0

; cell chars by shape id - 1
CHTAB:	db	"IOTSZJL"

; line-clear scores for 0..4 lines in one lock
SCTAB:	db	0,10,30,50,80

; ===========================================================================
; PTAB: 7 shapes x 4 rotations x 4 cells of (dx,dy), 8 bytes per rotation.
; Shapes: 1=I 2=O 3=T 4=S 5=Z 6=J 7=L; rotation N+1 = clockwise of N.
; ===========================================================================
PTAB:
; I
	db	-1,0, 0,0, 1,0, 2,0
	db	0,-1, 0,0, 0,1, 0,2
	db	-1,0, 0,0, 1,0, 2,0
	db	0,-1, 0,0, 0,1, 0,2
; O
	db	0,0, 1,0, 0,1, 1,1
	db	0,0, 1,0, 0,1, 1,1
	db	0,0, 1,0, 0,1, 1,1
	db	0,0, 1,0, 0,1, 1,1
; T
	db	-1,0, 0,0, 1,0, 0,1
	db	0,-1, 0,0, 0,1, -1,0
	db	-1,0, 0,0, 1,0, 0,-1
	db	0,-1, 0,0, 0,1, 1,0
; S
	db	0,0, 1,0, -1,1, 0,1
	db	0,0, 0,1, -1,-1, -1,0
	db	0,0, 1,0, -1,1, 0,1
	db	0,0, 0,1, -1,-1, -1,0
; Z
	db	-1,0, 0,0, 0,1, 1,1
	db	0,-1, 0,0, -1,0, -1,1
	db	-1,0, 0,0, 0,1, 1,1
	db	0,-1, 0,0, -1,0, -1,1
; J
	db	-1,-1, -1,0, 0,0, 1,0
	db	0,-1, 1,-1, 0,0, 0,1
	db	-1,0, 0,0, 1,0, 1,1
	db	0,-1, 0,0, -1,1, 0,1
; L
	db	1,-1, -1,0, 0,0, 1,0
	db	0,-1, 0,0, 0,1, 1,1
	db	-1,0, 0,0, 1,0, -1,1
	db	-1,-1, 0,-1, 0,0, 0,1