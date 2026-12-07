; ===========================================================================
; ROG80.COM - a Rogue game for CP/M 2.2
; ===========================================================================
; Clean-room 8080 implementation for CPM_Workstation, Phase 0/1 of the
; shakedown ladder (docs/platforms/cpm.md in the ROGUE repo). The published
; Rogue 5.x sources are used as a SEMANTIC REFERENCE ONLY: no original code
; is included or derived (see LICENSES/README.md for the licensing split).
;
; Core spec: telperion2025/ROGUE docs/rogue/core-spec.md. Realises:
;   section 0 (output model: message row + 78x21 playfield + status row),
;   section 2 (level generation; realised constants cited in docs/11),
;   section 6 (NORMATIVE PRNG: seed = seed*25173 + 13849 mod 65536;
;              RAND(n) = seed mod n, COIN = seed & 1).
;
; Phase 0/1: seed from the command tail (default 1), deterministic nine-room
; map on a 3x3 grid (26x7 slots), corridors with doors, stairs, gold piles,
; 8-way movement with collision, gold pickup, message + status lines,
; Q quits (warm boot).
;
; Terrain: 0 void, 1 floor '.', 2 wall '#', 3 corridor '#', 4 door '+',
;          5 stairs '>'. Gold renders ','. Player renders '@' (glyph
;          priority: player, then gold, then terrain).
;
; Assemble: python3 tools/asm80.py -o ROG80.COM --origin 0100h tools/rogcp.asm
; Run:      A> ROG80 1234        (decimal seed, default 1)
; ===========================================================================

; --------------------------------------------------------------- constants
CR	equ	0Dh
LF	equ	0Ah
ESC	equ	1Bh

; ===========================================================================
; 0100h: warm-start entry, then the RAM cells, then the program
; ===========================================================================
	jmp	START

SEED:	ds	2			; PRNG state (normative LCG)
DEPTH:	ds	1			; dungeon level (1..26)
PX:	ds	1			; player column
PY:	ds	1			; player row
HP:	ds	1
MAXHP:	ds	1
STRC:	ds	1			; strength
LVL:	ds	1			; experience level
EXPL:	ds	2			; experience (16-bit)
GOLDL:	ds	2			; gold (16-bit)
X1:	ds	1			; map scratch column
Y1:	ds	1			; map scratch row
T1:	ds	1			; generic scratch
T2:	ds	1
T3:	ds	1
CNTM:	ds	1			; mul/div loop counter
RNUM:	ds	1			; present room count
KTH:	ds	1			; wanted room index (0-based)
KCNT:	ds	1			; present-room scan counter
S1A:	ds	1			; link slot A
S1B:	ds	1			; link slot B
LAX:	ds	1			; link endpoint A x
LBX:	ds	1			; link endpoint B x
LAY:	ds	1			; link endpoint A y
LBY:	ds	1			; link endpoint B y
VCX:	ds	1			; vertical-line column
HLY:	ds	1			; horizontal-line row
RX:	ds	1			; room rect scratch
RY:	ds	1
RW:	ds	1
RH:	ds	1
SCR3:	ds	1			; scratch counter
SCR4:	ds	1			; scratch counter
GNUM:	ds	1			; gold piles on floor
GOLDT:	ds	30			; 10 piles x (x,y,val); x=255 = absent
PBK:	ds	1			; pushed-back input char
ROOMT:	ds	45			; 9 rooms x (x,y,w,h,present)
DSTE:	ds	2			; saved print dest (PR16B)
REMC:	ds	1
DGI:	ds	1
DGC:	ds	1
DGTS:	ds	5
MSG:	ds	40			; message line ('$'-terminated)
LB:	ds	112			; render line buffer
MAP:	ds	1638			; 21 rows x 78 cols terrain

; ===========================================================================
; START: read the seed from the command tail, initialise, generate, loop
; ===========================================================================
START:
	lxi	h,0
	shld	SEED			; accumulate tail digits here
	xra	a
	sta	T2			; T2 = digits-seen flag
	lda	0080h			; command tail length
	ora	a
	jz	SPD
	sta	SCR3
	lxi	d,0081h
SP1:	ldax	d
	cpi	'0'
	jc	SPD
	cpi	':'
	jnc	SPD
	sui	'0'
	sta	T1
	mvi	a,1
	sta	T2			; digits-seen
	lhld	SEED
	xchg			; DE = seed
	lxi	b,10
	call	MUL16			; HL = seed*10
	lda	T1
	mov	c,a
	mvi	b,0
	dad	b			; HL += digit
	shld	SEED
	inx	d
	lda	SCR3
	dcr	a
	sta	SCR3
	jnz	SP1
SPD:	lda	T2			; no digits on the tail: default seed 1
	ora	a
	jnz	SPD1
	lxi	h,1
	shld	SEED
SPD1:
	mvi	a,1
	sta	DEPTH
	sta	LVL
	mvi	a,12
	sta	HP
	sta	MAXHP
	mvi	a,16
	sta	STRC
	xra	a
	sta	EXPL
	sta	EXPL+1
	sta	GOLDL
	sta	GOLDL+1
	sta	PBK
	lxi	h,M_CLR
	call	PRS
	call	GENMAP
	lxi	d,M_WELCOME
	call	SETMSG
	jmp	MAIN

; ===========================================================================
; MAIN: render, read key, dispatch
; ===========================================================================
MAIN:	call	FRAME
	call	GETK
	ora	a
	jz	MAIN
	call	DISPATCH
	jmp	MAIN

DISPATCH:
	cpi	'Q'
	jz	DQUIT
	cpi	'.'
	rz
	cpi	' '
	rz
	cpi	's'
	rz
	cpi	'>'			; descend: Phase 4
	jz	DNOSTAIRS
	cpi	'h'
	jz	DH
	cpi	'H'
	jz	DH
	cpi	'l'
	jz	DL
	cpi	'L'
	jz	DL
	cpi	'k'
	jz	DK
	cpi	'K'
	jz	DK
	cpi	'j'
	jz	DJ
	cpi	'J'
	jz	DJ
	cpi	'y'
	jz	DY
	cpi	'Y'
	jz	DY
	cpi	'u'
	jz	DU
	cpi	'U'
	jz	DU
	cpi	'b'
	jz	DB1
	cpi	'B'
	jz	DB1
	cpi	'n'
	jz	DN1
	cpi	'N'
	jz	DN1
	ret				; unknown: ignored, no turn

DH:	mvi	a,0FFh
	sta	X1
	xra	a
	sta	Y1
	jmp	DMOVE
DL:	mvi	a,1
	sta	X1
	xra	a
	sta	Y1
	jmp	DMOVE
DK:	xra	a
	sta	X1
	mvi	a,0FFh
	sta	Y1
	jmp	DMOVE
DJ:	xra	a
	sta	X1
	mvi	a,1
	sta	Y1
	jmp	DMOVE
DY:	mvi	a,0FFh
	sta	X1
	mvi	a,0FFh
	sta	Y1
	jmp	DMOVE
DU:	mvi	a,1
	sta	X1
	mvi	a,0FFh
	sta	Y1
	jmp	DMOVE
DB1:	mvi	a,0FFh
	sta	X1
	mvi	a,1
	sta	Y1
	jmp	DMOVE
DN1:	mvi	a,1
	sta	X1
	mvi	a,1
	sta	Y1
	jmp	DMOVE

DNOSTAIRS:
	lxi	d,M_NOSTAIRS
	call	SETMSG
	ret

DQUIT:
	lxi	h,M_BYE
	call	PRS
	jmp	0			; warm boot

; DMOVE: step by (X1,Y1). Void/wall = blocked, no turn. Gold: pick up.
DMOVE:
	lda	PX
	mov	b,a
	lda	X1
	add	b
	sta	X1			; X1 = PX + dx
	lda	PY
	mov	b,a
	lda	Y1
	add	b
	sta	Y1			; Y1 = PY + dy
	call	TERXY
	ora	a
	rz				; void: blocked
	cpi	2
	rz				; wall: blocked
	lda	X1
	sta	PX
	lda	Y1
	sta	PY
	call	TAKEGOLD
	ret

; ===========================================================================
; GENMAP: deterministic level generation (core-spec 2, realised constants)
; ===========================================================================
; Rooms: 3x3 slots of 26x7. Slot 0 always present; slot s>=1 present unless
; RAND(8)==7. w = 8+RAND(13), h = 3+RAND(4),
; x = (s%3)*26 + RAND(26-w), y = (s/3)*7 + RAND(7-h). Ring = wall, inside =
; floor. Links: each present slot joins the next present slot in its band
; (horizontal, slots ascending) and slot+3 when present (vertical); one COIN
; per link picks the leg order. MARK: void->corridor, wall->door, else keep.
; Stairs: room #KTH (KTH = 1+RAND(RNUM-1) if RNUM>1 else 0), cell =
; x+1+RAND(w-2), y+1+RAND(h-2). Gold: 4+RAND(5) piles; room #RAND(RNUM),
; cell as stairs, value 2+RAND(23). Player: centre of room 0 (no RNG).
; ===========================================================================
GENMAP:
	lxi	h,MAP			; clear the map
	lxi	b,1638
GMCL:	mvi	m,0
	inx	h
	dcx	b
	mov	a,c
	ora	b
	jnz	GMCL
	lxi	h,GOLDT		; mark all gold piles absent
	mvi	b,30
GMG:	mvi	m,0FFh
	inx	h
	dcr	b
	jnz	GMG
	lxi	h,ROOMT		; clear room table
	mvi	b,45
GMR:	mvi	m,0
	inx	h
	dcr	b
	jnz	GMR
	xra	a
	sta	RNUM
	mvi	a,0FFh
	sta	SCR3			; SCR3 = slot, running -1
GMSLOT:
	lda	SCR3
	inr	a
	sta	SCR3
	cpi	9
	jnc	GMCONN
	ora	a			; slot 0 always present
	jz	GMPRES
	lxi	b,8
	call	RANDN
	cpi	7
	jz	GMSLOT			; absent
GMPRES:
	; w = 8+RAND(13)
	lxi	b,13
	call	RANDN
	adi	8
	sta	T1			; T1 = w
	; h = 3+RAND(4)
	lxi	b,4
	call	RANDN
	adi	3
	sta	T2			; T2 = h
	; col = s mod 3 (repeated subtraction), band = s div 3
	lda	SCR3
	mov	b,a
	mvi	c,0
GMB1:	mov	a,b
	cpi	3
	jc	GMB2
	sui	3
	mov	b,a
	inr	c
	jmp	GMB1
GMB2:	mov	a,b
	sta	T3			; T3 = col
	mov	a,c
	sta	SCR4			; SCR4 = band
	; x = col*26 + RAND(26-w)
	lda	T3
	mov	e,a
	mvi	d,0
	lxi	h,CL26
	dad	d
	mov	a,m
	sta	T3			; T3 = col*26
	lda	T1			; w
	mov	c,a
	mvi	a,26
	sub	c			; A = 26-w
	mov	c,a
	mvi	b,0
	call	RANDN
	mov	c,a			; C = RAND(26-w)
	lda	T3
	add	c
	sta	T3			; T3 = x
	; y = band*7 + RAND(7-h)
	lda	SCR4
	mov	e,a
	mvi	d,0
	lxi	h,CL7
	dad	d
	mov	a,m
	sta	SCR4			; SCR4 = band*7
	lda	T2			; h
	mov	c,a
	mvi	a,7
	sub	c			; A = 7-h
	mov	c,a
	mvi	b,0
	call	RANDN
	mov	c,a
	lda	SCR4
	add	c
	sta	SCR4			; SCR4 = y
	; ROOMT[slot] = (x,y,w,h,1)
	lda	SCR3
	call	ROOMIX
	lda	T3
	mov	m,a			; x
	inx	h
	lda	SCR4
	mov	m,a			; y
	inx	h
	lda	T1
	mov	m,a			; w
	inx	h
	lda	T2
	mov	m,a			; h
	inx	h
	mvi	m,1			; present
	lda	RNUM
	inr	a
	sta	RNUM
	call	CARVER			; carve this room
	jmp	GMSLOT

; ---------------------------------------------------------------------------
; GMCONN: connect rooms. Per present slot, ascending: horizontal link to the
; next present slot in the band, then vertical link if slot+3 is present.
; ---------------------------------------------------------------------------
GMCONN:
	mvi	a,0FFh
	sta	SCR3			; slot, running -1
GCL:	lda	SCR3
	inr	a
	sta	SCR3
	cpi	9
	jnc	GMST
	lda	SCR3
	call	ISPRS
	ora	a
	jz	GCL			; absent: next slot
	; band end of this slot
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,BTAB
	dad	d
	mov	a,m
	sta	T2			; T2 = band end slot
	lda	SCR3
	sta	T1			; T1 = candidate, start at slot
GCL1:	lda	T1
	inr	a
	sta	T1
	mov	b,a
	lda	T2
	cmp	b			; band end vs candidate
	jc	GCLV			; candidate past band end: no link
	jz	GCL2
GCL2:	lda	T1
	call	ISPRS
	ora	a
	jz	GCL1			; absent: next candidate
	lda	SCR3
	sta	S1A
	lda	T1
	sta	S1B
	call	LINKH
GCLV:	lda	SCR3
	adi	3
	sta	T1
	cpi	9
	jnc	GCL
	lda	T1
	call	ISPRS
	ora	a
	jz	GCL
	lda	SCR3
	sta	S1A
	lda	T1
	sta	S1B
	call	LINKV
	jmp	GCL

; ---------------------------------------------------------------------------
; GMST: stairs, then gold, then the player start.
; ---------------------------------------------------------------------------
GMST:	; KTH = RNUM>1 ? 1+RAND(RNUM-1) : 0
	lda	RNUM
	cpi	2
	jc	GMS0
	sui	1
	mov	c,a
	mvi	b,0
	call	RANDN
	inr	a
	sta	KTH
	jmp	GMS1
GMS0:	xra	a
	sta	KTH
GMS1:	call	KROOM			; T3 = slot of that room
	call	PIR			; X1,Y1 = interior cell
	call	MADDR
	mvi	m,5			; stairs
	; gold: n = 4+RAND(5) piles
	lxi	b,5
	call	RANDN
	adi	4
	sta	GNUM
	xra	a
	sta	SCR4			; SCR4 = pile counter (1-based)
GMGP:	lda	SCR4
	inr	a
	sta	SCR4
	mov	b,a
	lda	GNUM
	cmp	b			; n vs counter
	jc	GMPLAY			; counter > n: done
	jz	GMGP2
	jmp	GMGP2
GMGP2:
	lda	RNUM
	mov	c,a
	mvi	b,0
	call	RANDN
	sta	KTH			; KTH = RAND(RNUM)
	call	KROOM
	call	PIR			; X1,Y1 = cell
	lda	SCR4
	dcr	a
	mov	e,a
	mvi	d,0
	lxi	h,GOLDT
	dad	d
	dad	d
	dad	d			; HL = &piles[SCR4-1]
	lda	X1
	mov	m,a
	inx	h
	lda	Y1
	mov	m,a
	inx	h
	push	h
	lxi	b,23
	call	RANDN
	adi	2
	pop	h
	mov	m,a			; value
	jmp	GMGP
GMPLAY:
	; player at the centre of room 0
	xra	a
	call	ROOMIX
	mov	a,m
	sta	T1			; x
	inx	h
	mov	a,m
	sta	T2			; y
	inx	h
	mov	a,m
	mov	c,a
	ana	a
	rar			; w/2
	mov	b,a
	lda	T1
	add	b
	sta	PX
	inx	h
	mov	a,m
	ana	a
	rar			; h/2
	mov	b,a
	lda	T2
	add	b
	sta	PY
	ret

; ---------------------------------------------------------------------------
; CARVER: carve the room whose slot is in SCR3 (ring = wall, inside = floor).
; ---------------------------------------------------------------------------
CARVER:
	lda	SCR3
	call	ROOMIX
	mov	a,m
	sta	RX
	inx	h
	mov	a,m
	sta	RY
	inx	h
	mov	a,m
	sta	RW
	inx	h
	mov	a,m
	sta	RH
	lda	RY
	sta	Y1
CVY:	lda	RX
	sta	X1
CVX:	; ring test: on the rectangle border?
	lda	X1
	mov	b,a
	lda	RX
	cmp	b
	jz	CVRING
	lda	RW
	mov	c,a
	lda	RX
	add	c
	dcr	a			; A = RX+RW-1
	cmp	b
	jz	CVRING
	lda	Y1
	mov	b,a
	lda	RY
	cmp	b
	jz	CVRING
	lda	RH
	mov	c,a
	lda	RY
	add	c
	dcr	a			; A = RY+RH-1
	cmp	b
	jz	CVRING
	mvi	a,1			; floor
	jmp	CVSET
CVRING:	mvi	a,2			; wall
CVSET:	push	psw		; MADDR clobbers A (ends lda X1)
	call	MADDR
	pop	psw
	mov	m,a
	lda	X1
	inr	a
	sta	X1
	mov	c,a
	lda	RW
	mov	b,a
	lda	RX
	add	b
	dcr	a			; A = X bound
	cmp	c
	jc	CVNEXT		; bound < X1: row done
	jmp	CVX
CVNEXT:
	lda	Y1
	inr	a
	sta	Y1
	mov	c,a
	lda	RH
	mov	b,a
	lda	RY
	add	b
	dcr	a			; A = Y bound
	cmp	c
	jc	CVDONE		; bound < Y1: all done
	jmp	CVY
CVDONE:
	ret

; ---------------------------------------------------------------------------
; LINKH: horizontal link S1A (left) -> S1B (right).
;   LAY = ry+rh/2, LAX = rx+rw-1 (right edge); LBY = ry'+rh'/2, LBX = bx.
;   COIN: H-first then V at LBX, else V at LAX then H at LBY.
; ---------------------------------------------------------------------------
LINKH:
	lda	S1A
	call	ROOMIX
	mov	a,m
	sta	T1			; rx
	inx	h
	mov	a,m
	sta	T2			; ry
	inx	h
	mov	a,m
	mov	c,a			; rw
	inx	h
	mov	a,m
	mov	b,a			; rh
	ana	a
	rar			; rh/2
	mov	e,a
	lda	T2
	add	e
	sta	LAY			; LAY = ry + rh/2
	lda	T1
	add	c
	dcr	a
	sta	LAX			; LAX = rx+rw-1
	lda	S1B
	call	ROOMIX
	mov	a,m
	sta	T1			; bx
	inx	h
	mov	a,m
	sta	T2			; ry'
	inx	h
	mov	a,m
	mov	c,a			; rw'
	inx	h
	mov	a,m
	ana	a
	rar			; rh'/2
	mov	e,a
	lda	T2
	add	e
	sta	LBY			; LBY = ry' + rh'/2
	lda	T1
	sta	LBX			; LBX = bx (left edge)
	call	COIN
	ora	a
	jnz	LHH
	lda	LAX
	sta	VCX
	call	VLINE			; V at LAX: LAY..LBY
	lda	LBY
	sta	HLY
	call	HLINE			; H at LBY: LAX..LBX
	ret
LHH:	lda	LAY
	sta	HLY
	call	HLINE			; H at LAY: LAX..LBX
	lda	LBX
	sta	VCX
	call	VLINE			; V at LBX: LAY..LBY
	ret

; ---------------------------------------------------------------------------
; LINKV: vertical link S1A (above) -> S1B (below).
;   LAX = rx+rw/2, LAY = ry+rh-1 (bottom); LBX = rx'+rw'/2, LBY = ry'.
; ---------------------------------------------------------------------------
LINKV:
	lda	S1A
	call	ROOMIX
	mov	a,m
	sta	T1			; rx
	inx	h
	mov	a,m
	sta	T2			; ry
	inx	h
	mov	a,m
	ana	a
	rar			; rw/2
	mov	e,a
	lda	T1
	add	e
	sta	LAX			; LAX = rx + rw/2
	; rh at +3: LAY = ry + rh - 1
	lda	S1A
	call	ROOMIX
	inx	h
	inx	h
	inx	h
	mov	a,m
	sta	T3			; rh
	lda	T3
	mov	c,a
	lda	T2
	add	c
	dcr	a
	sta	LAY			; LAY = ry + rh - 1
	lda	S1B
	call	ROOMIX
	mov	a,m
	sta	T1			; rx'
	inx	h
	mov	a,m
	sta	T2			; ry'
	inx	h
	mov	a,m
	ana	a
	rar			; rw'/2
	mov	e,a
	lda	T1
	add	e
	sta	LBX			; LBX = rx' + rw'/2
	lda	T2
	sta	LBY			; LBY = ry' (top edge)
	call	COIN
	ora	a
	jnz	LVH
	lda	LAX
	sta	VCX
	call	VLINE			; V at LAX: LAY..LBY
	lda	LBY
	sta	HLY
	call	HLINE			; H at LBY: LAX..LBX
	ret
LVH:	lda	LAY
	sta	HLY
	call	HLINE			; H at LAY: LAX..LBX
	lda	LBX
	sta	VCX
	call	VLINE			; V at LBX: LAY..LBY
	ret

; HLINE: mark (LAX..LBX, HLY) inclusive, either direction.
HLINE:
	lda	HLY
	sta	Y1
	lda	LAX
	mov	b,a
	lda	LBX
	cmp	b
	jc	HLD			; LBX < LAX: descending
	lda	LAX
	sta	X1
HLA:	call	MARKXY
	lda	X1
	inr	a
	sta	X1
	mov	b,a
	lda	LBX
	cmp	b			; LBX vs X1
	jc	HLR
	jmp	HLA
HLD:	lda	LAX
	sta	X1
HLD1:	call	MARKXY
	lda	X1
	mov	c,a		; C = X1 just marked
	lda	LBX
	cmp	c
	jz	HLR		; marked LBX: done
	lda	X1
	dcr	a
	sta	X1
	jmp	HLD1
HLR:	ret

; VLINE: mark (VCX, LAY..LBY) inclusive, either direction.
VLINE:
	lda	VCX
	sta	X1
	lda	LAY
	mov	b,a
	lda	LBY
	cmp	b
	jc	VLD			; LBY < LAY: descending
	lda	LAY
	sta	Y1
VLA:	call	MARKXY
	lda	Y1
	inr	a
	sta	Y1
	mov	b,a
	lda	LBY
	cmp	b
	jc	VLR
	jmp	VLA
VLD:	lda	LAY
	sta	Y1
VLD1:	call	MARKXY
	lda	Y1
	mov	c,a		; C = Y1 just marked
	lda	LBY
	cmp	c
	jz	VLR		; marked LBY: done
	lda	Y1
	dcr	a
	sta	Y1
	jmp	VLD1
VLR:	ret

; KROOM: T3 = slot of the KTH-th present room (0-based KTH).
KROOM:
	mvi	a,0FFh
	sta	SCR3
	xra	a
	sta	KCNT
KR1:	lda	SCR3
	inr	a
	sta	SCR3
	cpi	9
	jnc	KR9
	lda	SCR3
	call	ISPRS
	ora	a
	jz	KR1
	lda	KTH
	mov	b,a
	lda	KCNT
	cmp	b
	jz	KR8
	lda	KCNT
	inr	a
	sta	KCNT
	jmp	KR1
KR8:	lda	SCR3
	sta	T3
	ret
KR9:	lda	SCR3
	sta	T3
	ret

; PIR: X1,Y1 = random interior cell of room T3 (x+1+RAND(w-2) etc).
PIR:
	lda	T3
	call	ROOMIX
	mov	a,m
	sta	T1			; x
	inx	h
	mov	a,m
	sta	T2			; y
	inx	h
	mov	a,m
	mov	c,a
	dcr	c
	dcr	c			; C = w-2
	mvi	b,0
	call	RANDN
	mov	c,a
	lda	T1
	inr	a
	add	c
	sta	X1
	lda	T3
	call	ROOMIX
	inx	h
	inx	h
	inx	h
	mov	a,m			; h
	mov	c,a
	dcr	c
	dcr	c			; C = h-2
	mvi	b,0
	call	RANDN
	mov	c,a
	lda	T2
	inr	a
	add	c
	sta	Y1
	ret

; ===========================================================================
; PRNG (core-spec 6, NORMATIVE): seed = seed*25173+13849 mod 65536
; ===========================================================================
NEXTR:	lhld	SEED
	xchg			; DE = seed
	lxi	b,25173
	call	MUL16			; HL = seed*25173
	lxi	b,13849
	dad	b
	shld	SEED
	ret

; MUL16: HL = BC*DE mod 2^16. Clobbers A,B,C,D,E,H,L.
MUL16:	lxi	h,0
	mvi	a,16
	sta	CNTM
MU1:	ana	a
	mov	a,b
	rar
	mov	b,a
	mov	a,c
	rar
	mov	c,a			; BC >>= 1, CY = the LSB just out
	jnc	MU2
	dad	d
MU2:	ana	a
	mov	a,e
	ral
	mov	e,a
	mov	a,d
	ral
	mov	d,a			; DE <<= 1
	lda	CNTM
	dcr	a
	sta	CNTM
	jnz	MU1
	ret

; MOD16: DE = HL mod BC (HL = quotient). Clobbers A,D,E,H,L.
MOD16:	lxi	d,0
	mvi	a,16
	sta	CNTM
MO1:	dad	h			; HL <<= 1
	mov	a,e
	ral
	mov	e,a
	mov	a,d
	ral
	mov	d,a			; DE:HL <<= 1
	mov	a,e
	sub	c
	mov	a,d
	sbb	b
	jc	MO2
	mov	a,e
	sub	c
	mov	e,a
	mov	a,d
	sbb	b
	mov	d,a
	inx	h
MO2:	lda	CNTM
	dcr	a
	sta	CNTM
	jnz	MO1
	ret

; RANDN: A = RAND(BC) = seed mod BC (BC >= 1). Clobbers A,B,C,D,E,H,L.
RANDN:	push	b
	call	NEXTR
	pop	b
	call	MOD16
	mov	a,e
	ret

; COIN: A = seed bit 0 after one step.
COIN:	call	NEXTR
	mov	a,l
	ani	1
	ret

; ===========================================================================
; Map addressing. MADDR: HL = &MAP[Y1*78 + X1]. Clobbers A,B,C,D,E,H,L.
; ===========================================================================
MADDR:	lda	Y1
	mov	e,a
	mvi	d,0
	lxi	h,0
	dad	d			; HL = y
	dad	h			; 2y
	push	h
	dad	h			; 4y
	push	h
	dad	h			; 8y
	push	h
	dad	h			; 16y
	dad	h			; 32y
	dad	h			; 64y
	pop	b
	dad	b			; 72y
	pop	b
	dad	b			; 76y
	pop	b
	dad	b			; 78y
	lxi	b,MAP
	dad	b
	lda	X1
	mov	e,a
	mvi	d,0
	dad	d
	ret

; TERXY: A = terrain at (X1,Y1).
TERXY:	call	MADDR
	mov	a,m
	ret

; MARKXY: carve mark at (X1,Y1): void->corridor, wall->door, else keep.
MARKXY:
	call	MADDR
	mov	a,m
	ora	a
	jnz	MK1
	mvi	m,3
	ret
MK1:	cpi	2
	rnz
	mvi	m,4
	ret

; ROOMIX: A = slot -> HL = &ROOMT[slot*5]. Clobbers A,D,E,H,L.
ROOMIX:	mov	e,a
	mvi	d,0
	lxi	h,ROOMT
	dad	d
	dad	d
	dad	d
	dad	d
	dad	d
	ret

; ISPRS: A = slot -> A = 1 if room present, else 0.
ISPRS:	call	ROOMIX
	inx	h
	inx	h
	inx	h
	inx	h
	mov	a,m
	ora	a
	mvi	a,1
	rnz
	xra	a
	ret

; ===========================================================================
; TAKEGOLD: pick up a pile at (PX,PY), if any. Gold += value, message set.
; ===========================================================================
TAKEGOLD:
	lxi	h,GOLDT
	mvi	c,0
TG1:	lda	PX
	mov	b,a
	mov	a,m
	cpi	255
	jz	TG2
	cmp	b
	jnz	TG2
	push	h
	inx	h
	mov	a,m
	mov	d,a
	lda	PY
	cmp	d
	pop	h
	jnz	TG2
	; found: value at [HL+2]
	inx	h
	inx	h
	mov	a,m
	sta	T1
	dcx	h
	dcx	h
	mvi	m,255			; remove pile
	lxi	h,MSG
	lxi	d,M_FOUND
	call	STRCP0
	lda	T1
	mov	c,a
	mvi	b,0
	call	PR16B			; print the found amount
	lxi	d,M_GOLDSUF
	call	STRCP0
	mvi	m,'$'
	lda	T1
	mov	c,a
	lhld	GOLDL
	mov	a,l
	add	c
	mov	l,a
	mov	a,h
	aci	0
	mov	h,a
	shld	GOLDL
	ret
TG2:	inx	h
	inx	h
	inx	h
	mov	a,c
	inr	a
	mov	c,a
	cpi	10
	jc	TG1
	ret

; ===========================================================================
; FRAME: full redraw. Playfield rows 2..22 (grid row Y = screen row Y+2),
; message at row 1, status at row 24. Glyph priority: player, gold, terrain.
; ===========================================================================
FRAME:
	mvi	a,0FFh
	sta	SCR3			; grid row, running -1
FR1:	lda	SCR3
	inr	a
	sta	SCR3
	cpi	21
	jnc	FR5
	; LB = ESC[(row+2);1H
	lxi	h,LB
	mvi	m,ESC
	inx	h
	mvi	m,'['
	inx	h
	lda	SCR3
	adi	2			; screen row 2..23
	mov	c,a
	mvi	b,0
	push	h			; save the LB write pointer
	call	DIV10			; HL = tens, A = ones
	mov	b,a			; B = ones
	mov	a,l			; tens
	sta	T1
	pop	h
	lda	T1
	adi	'0'
	mov	m,a
	inx	h
	mov	a,b
	adi	'0'
	mov	m,a
	inx	h
	mvi	m,';'
	inx	h
	mvi	m,'1'
	inx	h
	mvi	m,'H'
	inx	h
	; cells
	xra	a
	sta	X1
FR2:	lda	SCR3
	sta	Y1
	call	GLYPH
	mov	m,a
	inx	h
	lda	X1
	inr	a
	sta	X1
	cpi	78
	jc	FR2
	mvi	m,'$'
	lxi	h,LB
	call	PRS
	jmp	FR1
FR5:	; message row: ESC[1;1H + MSG + ESC[K
	lxi	h,LB
	mvi	m,ESC
	inx	h
	mvi	m,'['
	inx	h
	mvi	m,'1'
	inx	h
	mvi	m,';'
	inx	h
	mvi	m,'1'
	inx	h
	mvi	m,'H'
	inx	h
	lxi	d,MSG
	call	STRCP0
	mvi	m,ESC
	inx	h
	mvi	m,'['
	inx	h
	mvi	m,'K'
	inx	h
	mvi	m,'$'
	lxi	h,LB
	call	PRS
	; status row: ESC[24;1H + F:d H:h/m S:s G:g L:l + ESC[K
	lxi	h,LB
	mvi	m,ESC
	inx	h
	mvi	m,'['
	inx	h
	mvi	m,'2'
	inx	h
	mvi	m,'4'
	inx	h
	mvi	m,';'
	inx	h
	mvi	m,'1'
	inx	h
	mvi	m,'H'
	inx	h
	lxi	d,M_STF
	call	STRCP0
	lda	DEPTH
	mov	c,a
	mvi	b,0
	call	PR16B
	lxi	d,M_STH
	call	STRCP0
	lda	HP
	mov	c,a
	mvi	b,0
	call	PR16B
	lxi	d,M_STSLASH
	call	STRCP0
	lda	MAXHP
	mov	c,a
	mvi	b,0
	call	PR16B
	lxi	d,M_STS
	call	STRCP0
	lda	STRC
	mov	c,a
	mvi	b,0
	call	PR16B
	lxi	d,M_STG
	call	STRCP0
	shld	DSTE		; save LB cursor (TET80 war story: lhld
	lhld	GOLDL		; clobbers HL, but PR16B needs HL = dest)
	mov	b,h
	mov	c,l
	lhld	DSTE
	call	PR16B
	lxi	d,M_STL
	call	STRCP0
	lda	LVL
	mov	c,a
	mvi	b,0
	call	PR16B
	mvi	m,ESC
	inx	h
	mvi	m,'['
	inx	h
	mvi	m,'K'
	inx	h
	mvi	m,'$'
	lxi	h,LB
	call	PRS
	ret

; GLYPH: A = display glyph at (X1,Y1). Priority: player, gold, terrain.
; Preserves HL (the caller's line-buffer write pointer).
GLYPH:
	push	h
	lda	X1
	mov	b,a
	lda	PX
	cmp	b
	jnz	GL1
	lda	Y1
	mov	e,a			; E = Y1; B keeps X1 for the gold scan
	lda	PY
	cmp	e
	jnz	GL1
	mvi	a,'@'
	jmp	GLX
GL1:	lxi	h,GOLDT
	mvi	c,0
GL2:	mov	a,m
	cpi	255
	jz	GL3			; removed pile: skip, do not stop
	cmp	b
	jnz	GL3
	push	h
	inx	h
	mov	a,m
	mov	d,a
	lda	Y1
	cmp	d
	pop	h
	jnz	GL3
	mvi	a,2Ch
	jmp	GLX
GL3:	inx	h
	inx	h
	inx	h
	mov	a,c
	inr	a
	mov	c,a
	cpi	10
	jc	GL2
GL4:	call	TERXY
	mov	b,a
	lxi	h,GTAB
	mov	e,b
	mvi	d,0
	dad	d
	mov	a,m
GLX:	pop	h
	ret

; ===========================================================================
; PR16B: write BC as decimal at buffer HL; returns HL = end. (TET80-proven.)
; ===========================================================================
PR16B:
	shld	DSTE
	mvi	a,4
	sta	DGI
	mvi	a,5
	sta	DGC
PB1:	call	DIV10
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
	mvi	c,0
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
	lhld	DSTE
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

; DIV10: divide BC by 10. HL = quotient, A = remainder. (TET80-proven.)
DIV10:
	mvi	d,16
	lxi	h,0
	xra	a
	mov	e,a
DV1:	mov	a,c
	ral
	mov	c,a		; C = C*2, carry = C7
	mov	a,b
	ral
	mov	b,a		; B = B*2 + C7, carry = B7 (the bit)
	mov	a,e
	ral
	mov	e,a		; rem = rem*2 + bit
	cpi	10
	jc	DV2
	sui	10
	mov	e,a
	stc
	jmp	DV3
DV2:	cmc
DV3:	jc	DV3A		; quotient bit = 1
	dad	h		; HL = 2*quot (dad does NOT add carry!)
	jmp	DV3B
DV3A:	dad	h
	inx	h		; +1 for the set bit
DV3B:	dcr	d
	jnz	DV1
	mov	a,e
	ret

; ===========================================================================
; Strings and tables
; ===========================================================================
PRS:	xchg
	mvi	c,9
	call	5
	ret

STRCP0:
SC1:	ldax	d
	ora	a
	rz
	mov	m,a
	inx	d
	inx	h
	jmp	SC1

SETMSG:
	lxi	h,MSG
	call	STRCP0
	mvi	m,'$'
	ret

GTAB:	db	' ','.','#','#','+','>'
CL26:	db	0,26,52
CL7:	db	0,7,14
BTAB:	db	2,2,2,5,5,5,8,8,8
M_WELCOME:	db	"Welcome to the Dungeons of Doom!",0
M_NOSTAIRS:	db	"you see no stairs here",0
M_FOUND:	db	"you found ",0
M_GOLDSUF:	db	" gold",0
M_BYE:		db	"Thanks for playing ROG80.",CR,LF,"$"
M_CLR:		db	ESC,"[2J$"
M_STF:		db	"F:",0
M_STH:		db	" H:",0
M_STSLASH:	db	"/",0
M_STS:		db	" S:",0
M_STG:		db	" G:",0
M_STL:		db	" L:",0

; ===========================================================================
; GETK: read one key via BDOS fn 6; translate ANSI arrows (TET80-proven).
; Returns A = 0 if none.
; ===========================================================================
GETK:	lda	PBK
	ora	a
	jz	GK1
	push	psw
	xra	a
	sta	PBK
	pop	psw
	ret
GK1:	mvi	c,6
	mvi	e,0FFh
	call	5
	ora	a
	jz	GK1
	cpi	ESC
	jz	GKESC
	ret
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
	xra	a
	ret
GKH:	mvi	a,'h'
	ret
GKJ:	mvi	a,'j'
	ret
GKK:	mvi	a,'k'
	ret
GKL:	mvi	a,'l'
	ret
GKPUSH:
	sta	PBK
	mvi	a,ESC
	ret
GKPOLL:
	mvi	c,6
	mvi	e,0FFh
	call	5
	ora	a
	jz	GKPOLL
	ret