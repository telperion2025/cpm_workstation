; ===========================================================================
; ADVENT80.COM - a Colossal Cave adventure game for CP/M 2.2
; ===========================================================================
; Clean-room 8080 implementation for CPM_Workstation. Will Crowther and
; Don Woods' original ADVENTURE (1976/1977) is used as a SEMANTIC
; REFERENCE ONLY: no original code is included or derived (it is PDP-10
; FORTRAN and could not run on an 8080 under CP/M 2.2 anyway). See
; LICENSES/README.md for the licensing split.
;
; House architecture (CC80/BAS80/PAS80/NANO80/VI80): direct BDOS I/O,
; warm boot (jmp 0) on quit or death, no local disk state.
;
; Engine: rooms are a flat table (long description, dark flag, 8 exits
; N S E W U D IN OUT); objects are a flat table (name, start room,
; flags plural/treasure); the parser is two words with longest-prefix
; verb+noun dictionaries. Directions are verbs; GO + direction-noun also
; works. THE/A/AN are skipped by the parser.
;
; Puzzle chain (a compact cave subset): keys unlock the steel grate; the
; lit lamp is needed below ground (two blind moves in the dark = a
; fatal pit); a caged songbird makes the snake at the fork flee; the
; five treasures (gold, diamonds, silver, jewelry, coins) score 12
; points each when deposited at the well house - 60 points wins.
; PLUGH teleports road<->well house, XYZZY road<->slit, as in the
; original's building/depression shortcuts.
;
; Assemble: python3 tools/asm80.py -o ADVENT80.COM --origin 0100h tools/adventcp.asm
; Run:      A> ADVENT80
; ===========================================================================

; --------------------------------------------------------------- constants
CR	equ	0Dh
LF	equ	0Ah

; verbs (VERBD codes)
VN	equ	1
VS	equ	2
VE	equ	3
VW	equ	4
VU	equ	5
VD	equ	6
VIN	equ	7
VOUT	equ	8
VGO	equ	9
VLOOK	equ	10
VINV	equ	11
VTAKE	equ	12
VDROP	equ	13
VOPEN	equ	14
VUNLOCK	equ	15
VLIGHT	equ	16
VOFF	equ	17
VDRINK	equ	18
VEAT	equ	19
VFILL	equ	20
VCATCH	equ	21
VSCORE	equ	22
VQUIT	equ	23
VHELP	equ	24
VPLUGH	equ	25
VXYZZY	equ	26

; nouns (NOUND codes)
NKEYS	equ	1
NLAMP	equ	2
NFOOD	equ	3
NBOTTLE	equ	4
NCAGE	equ	5
NBIRD	equ	6
NGOLD	equ	7
NDIAMONDS equ	8
NSILVER	equ	9
NJEWELRY equ	10
NCOINS	equ	11
NGIRATE	equ	12		; 12..15 are scenery nouns
NSNAKE	equ	13
NSTREAM	equ	14
NWATER	equ	15
NNORTH	equ	16		; 16..23 = directions
NSOUTH	equ	17
NEAST	equ	18
NWEST	equ	19
NUP	equ	20
NDOWN	equ	21
NIN2	equ	22
NOUT2	equ	23

; objects
OKEYS	equ	1
OLAMP	equ	2
OFOOD	equ	3
OBOTTLE	equ	4
OCAGE	equ	5
OBIRD	equ	6
OGOLD	equ	7
ODIAMONDS equ	8
OSILVER	equ	9
OJEWELRY equ	10
OCOINS	equ	11

; object flags
FPLURAL	equ	1
FTREASURE equ	2

; rooms
RROAD	equ	1
RHOUSE	equ	2
RFOREST1	equ	3
RFOREST2	equ	4
RVALLEY	equ	5
RSLIT	equ	6
RGRATE	equ	7
RBELOW	equ	8
RPASS	equ	9
RHALL	equ	10
RFORK	equ	11
RJEWEL	equ	12
RSILVER	equ	13
RGALLERY	equ	14

; ===========================================================================
; 0100h: warm-start entry, then the RAM cells, then the program
; ===========================================================================
	jmp	START

CURRM:	ds	1		; current room
LAMPF:	ds	1		; lamp lit
GRATU:	ds	1		; grate unlocked
GRATO:	ds	1		; grate open
WATERF:	ds	1		; bottle full of water
BIRDC:	ds	1		; bird in the cage
SNAKEF:	ds	1		; snake still at the fork
DARKN:	ds	1		; blind-move counter (2 = pit)
VERBC:	ds	1		; parsed verb code
NOUNC:	ds	1		; parsed noun code
GWPOS:	ds	1		; parser position in the input line
LKLEN:	ds	1		; best match length in LOOKUP
LKCOD:	ds	1		; best match code in LOOKUP
W1:	ds	10		; first word (zero-padded)
W2:	ds	10		; second word (zero-padded)
OBJRM:	ds	12		; OBJRM[i] = room of object i (0 = carried, 0FEh = gone)

; ===========================================================================
; START: initialise, welcome, main read-parse-dispatch loop
; ===========================================================================
START:
	mvi	a,050h		; input buffer max length
	sta	0080h
	xra	a
	sta	LAMPF
	sta	GRATU
	sta	GRATO
	sta	BIRDC
	sta	DARKN
	mvi	a,1
	sta	WATERF
	sta	SNAKEF
	mvi	a,RROAD
	sta	CURRM
	; OBJRM[i] = OBJT start room of object i
	; (OBT and OBJHL preserve B and C; no push/pop here - a pop b
	; would restore the whole BC pair and wipe a C loaded mid-loop)
	mvi	b,1
INI1:	mov	a,b
	cpi	12
	jnc	INI2
	call	OBT		; HL = OBJT + (b-1)*4
	inx	h
	inx	h		; +2 = start room byte
	mov	c,m		; c = start room
	mov	a,b		; object id for OBJHL
	call	OBJHL		; HL = OBJRM + b
	mov	m,c
	inr	b
	jmp	INI1
INI2:
	lxi	h,M_WELCOME
	call	PRNLN
	call	DESCRIBE
MAIN:	call	RDLN
	call	PARSE
	call	DISPATCH
	jmp	MAIN

; ===========================================================================
; console helpers
; ===========================================================================
; PRNLN: print $-string at HL, then CRLF. Clobbers A, DE.
PRNLN:	xchg
	mvi	c,9
	call	5
	lxi	d,M_CRLF
	mvi	c,9
	call	5
	ret

; PRT: print $-string at HL (no newline). Clobbers A, DE.
PRT:	xchg
	mvi	c,9
	call	5
	ret

; PRCH: print char in A. Clobbers A, E.
PRCH:	mov	e,a
	mvi	c,2
	call	5
	ret

; PRNUM: print A as decimal (0..99). Clobbers A, B, C.
PRNUM:	mov	b,a
	mvi	c,0
PN1:	mov	a,b
	cpi	10
	jc	PN2
	mov	a,b
	sui	10
	mov	b,a
	inr	c
	jmp	PN1
PN2:	mov	a,c
	ora	a
	jz	PN3
	adi	'0'
	call	PRCH
PN3:	mov	a,b
	adi	'0'
	jmp	PRCH

; ===========================================================================
; RDLN: print "> " and read a console line into 0080h (BDOS fn 10)
; ===========================================================================
RDLN:	lxi	d,M_PROMPT
	mvi	c,9
	call	5
	mvi	a,050h
	sta	0080h
	mvi	c,10
	lxi	d,0080h
	call	5
	ret

; ===========================================================================
; GETW: next word from the input line into the 10-byte buffer at HL.
; Returns A = length (0 if no word). Uppercases; space-delimited.
; ===========================================================================
GETW:	push	h		; dest stays on the stack
	mvi	b,10		; zero-fill the destination
GWZ:	mvi	m,0
	inx	h
	dcr	b
	jnz	GWZ
	jmp	GWS
GWS:	lda	GWPOS		; skip spaces
	mov	l,a
	lda	0081h		; line length
	cmp	l
	jz	GWD
	jc	GWD
	mov	a,l
	adi	082h		; text starts at 0082h
	mov	e,a
	mvi	d,000h
	ldax	d
	cpi	020h
	jnz	GWC
	lda	GWPOS
	inr	a
	sta	GWPOS
	jmp	GWS
GWC:	mvi	b,000h		; copy the word
GWL:	lda	GWPOS
	mov	l,a
	lda	0081h
	cmp	l
	jz	GWE
	mov	a,l
	adi	082h
	mov	e,a
	mvi	d,000h
	ldax	d
	cpi	020h
	jz	GWE
	cpi	061h		; lowercase -> uppercase
	jc	GWI
	cpi	07Bh
	jnc	GWI
	sui	020h
GWI:	pop	h		; store into the buffer
	mov	m,a
	inx	h
	push	h
	inr	b
	lda	GWPOS
	inr	a
	sta	GWPOS
	jmp	GWL
GWE:	pop	h
	mov	a,b
	ora	a
	ret
GWD:	pop	h
	xra	a
	ret

; CHKART: HL = word buffer. Z set if the word is THE, A or AN.
CHKART:	mov	a,m
	cpi	041h
	jnz	CKA1
	inx	h
	mov	a,m
	ora	a
	rz
	cpi	04Eh
	jnz	CKNO
	inx	h
	mov	a,m
	ora	a
	rz
	jmp	CKNO
CKA1:	cpi	054h
	jnz	CKNO
	inx	h
	mov	a,m
	cpi	048h
	jnz	CKNO
	inx	h
	mov	a,m
	cpi	045h
	jnz	CKNO
	inx	h
	mov	a,m
	ora	a
	rz
CKNO:	mvi	a,1
	ora	a
	ret

; ===========================================================================
; PARSE: fill W1/W2 (articles skipped), then VERBC/NOUNC via LOOKUP
; ===========================================================================
PARSE:	xra	a
	sta	GWPOS
PW1:	lxi	h,W1
	call	GETW
	lxi	h,W1
	call	CHKART
	jz	PW1
PW2:	lxi	h,W2
	call	GETW
	lxi	h,W2
	call	CHKART
	jz	PW2
	lxi	h,W1
	lxi	d,VERBD
	call	LOOKUP
	sta	VERBC
	lxi	h,W2
	lxi	d,NOUND
	call	LOOKUP
	sta	NOUNC
	ret

; ===========================================================================
; LOOKUP: HL = word, DE = dictionary ("WORD",0,code ... 0).
; Longest dictionary word that is a prefix of the input wins.
; Returns A = code (0 = no match). Clobbers A, B, C, DE.
; NB: C is the scratch dict-char register; the best code lives in LKCOD
; (E may not be used as scratch: it is half of the DE dict pointer).
; ===========================================================================
LOOKUP:	mvi	a,0
	sta	LKLEN
	sta	LKCOD
LK1:	ldax	d
	ora	a
	jz	LKD		; end of dictionary
	mvi	b,0
LK2:	ldax	d		; dict char
	mov	c,a
	ora	a
	jz	LKE		; dict word ended: candidate, length B
	push	h		; word char at HL+B
	mov	a,b
	add	l
	mov	l,a
	mov	a,m
	pop	h
	ora	a
	jz	LKS		; input ended: dict word longer, no match
	cmp	c
	jnz	LKS
	inx	d
	inr	b
	jmp	LK2
LKE:	lda	LKLEN
	cmp	b
	jnc	LKA
	mov	a,b
	sta	LKLEN
	inx	d
	ldax	d
	sta	LKCOD
	inx	d
	jmp	LK1
LKA:	inx	d		; skip 0 and code byte
	inx	d
	jmp	LK1
LKS:	ldax	d		; skip rest of this entry
	ora	a
	jz	LKS2
	inx	d
	jmp	LKS
LKS2:	inx	d
	inx	d
	jmp	LK1
LKD:	lda	LKCOD
	ret

; ===========================================================================
; table accessors
; ===========================================================================
; ROOMHL: A = room, HL = ROOMT + (A-1)*11
; (entry: dw desc, db flags, 8 exit bytes = 11 bytes)
ROOMHL:	push	b		; B/C are scratch here; preserve the pair
	dcr	a
	mov	c,a		; c = A-1
	add	a		; 2c
	mov	b,a		; b = 2c
	mov	a,c
	add	a
	add	a
	add	a		; 8c
	add	b		; 10c
	add	c		; 11c
	lxi	h,ROOMT
	add	l
	mov	l,a
	mvi	a,0
	adc	h
	mov	h,a
	pop	b
	ret

; OBJHL: A = object id, HL = OBJRM + A
OBJHL:	lxi	h,OBJRM
	add	l
	mov	l,a
	mvi	a,0
	adc	h
	mov	h,a
	ret

; OBT: A = object id, HL = OBJT + (A-1)*4
; (entry: dw name, db start room, db flags)
OBT:	dcr	a
	add	a
	add	a
	lxi	h,OBJT
	add	l
	mov	l,a
	mvi	a,0
	adc	h
	mov	h,a
	ret

; ISDARK: A = 1 if the current room is dark and the lamp is not lit
ISDARK:	push	b
	push	h
	lda	CURRM
	call	ROOMHL
	inx	h
	inx	h
	mov	a,m
	ani	1
	pop	h
	pop	b
	rz
	lda	LAMPF
	ora	a
	jz	ISD1
	xra	a
	ret
ISD1:	mvi	a,1
	ret

; ===========================================================================
; DESCRIBE: current room (dark message if blind)
; ===========================================================================
DESCRIBE:
	call	ISDARK
	ora	a
	jnz	DESCDARK
	lda	CURRM
	call	ROOMHL
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	PRNLN
	; grate state line
	lda	CURRM
	cpi	RGRATE
	jnz	DESC1
	lda	GRATO
	ora	a
	jnz	DESCGO
	lda	GRATU
	ora	a
	lxi	h,M_GRATE_UNLK
	jnz	DESCG1
	lxi	h,M_GRATE_LKD
DESCG1:	call	PRNLN
	jmp	DESC1
DESCGO:	lxi	h,M_GRATE_OPN
	call	PRNLN
DESC1:	; snake line
	lda	CURRM
	cpi	RFORK
	jnz	DESC2
	lda	SNAKEF
	ora	a
	jz	DESC2
	lxi	h,M_SNAKE_BLOCK
	call	PRNLN
DESC2:	; objects present
	mvi	b,1
DESC3:	mov	a,b
	cpi	12
	rnc
	push	b
	mov	a,b
	call	OBJHL
	mov	a,m
	ora	a
	jz	DESC4		; 0 = carried
	lda	CURRM
	cmp	m
	jnz	DESC4
	; "There is/are <name> here."
	mov	a,b
	call	OBT
	mov	e,m
	inx	h
	mov	d,m
	inx	h
	inx	h
	mov	a,m		; flags byte at +3
	ani	FPLURAL
	push	d
	lxi	h,M_IS
	jz	DESC3A
	lxi	h,M_ARE
DESC3A:	call	PRT
	pop	d
	xchg
	call	PRT
	lxi	h,M_HERE
	call	PRNLN
DESC4:	pop	b
	inr	b
	jmp	DESC3
DESCDARK:
	lxi	h,M_PITCH
	jmp	PRNLN

; ===========================================================================
; MOVE: direction in A (1..8). Handles the dark pit, snake and grate gates.
; ===========================================================================
MOVE:	mov	b,a
	push	b
	call	ISDARK
	pop	b
	ora	a
	jz	MOVE1
	lda	DARKN
	inr	a
	sta	DARKN
	cpi	2
	jnc	MOVEPIT
MOVE1:	; snake gate: south out of RFORK
	lda	CURRM
	cpi	RFORK
	jnz	MOVE2
	mov	a,b
	cpi	2		; south
	jnz	MOVE2
	lda	SNAKEF
	ora	a
	jz	MOVE2
	lda	BIRDC
	ora	a
	jz	MOVESN
	mvi	a,OBIRD
	call	OBJHL
	mov	a,m
	ora	a
	jnz	MOVESN		; bird not carried
	xra	a
	sta	SNAKEF
	lxi	h,M_SNAKE_FLEE
	call	PRNLN
	jmp	MOVE2
MOVESN:	lxi	h,M_SNAKE_BLOCK
	call	PRNLN
	ret
MOVE2:	; grate gate: down out of RGRATE
	lda	CURRM
	cpi	RGRATE
	jnz	MOVE3
	mov	a,b
	cpi	6		; down
	jnz	MOVE3
	lda	GRATO
	ora	a
	jnz	MOVE3
	lxi	h,M_GRATE_CLOSED
	call	PRNLN
	ret
MOVE3:	lda	CURRM
	call	ROOMHL
	mov	a,b
	adi	2		; exits at entry+3+(dir-1) = entry+dir+2
	add	l
	mov	l,a
	mvi	a,0
	adc	h
	mov	h,a
	mov	a,m
	ora	a
	jz	MOVENOWAY
	sta	CURRM
	xra	a
	sta	DARKN
	call	ISDARK
	ora	a
	jz	MOVE4
	mvi	a,1
	sta	DARKN
	lxi	h,M_PITCH
	call	PRNLN
	ret
MOVE4:	jmp	DESCRIBE
MOVENOWAY:
	lxi	h,M_NOWAY
	call	PRNLN
	ret
MOVEPIT:
	lxi	h,M_PIT
	call	PRNLN
	jmp	0		; you died: warm boot

; ===========================================================================
; DISPATCH on VERBC
; ===========================================================================
DISPATCH:
	lda	VERBC
	ora	a
	jnz	DISP0
	lda	W1
	ora	a
	rz			; empty line: reprompt silently
	lxi	h,M_DONTKNOW	; unknown word
	jmp	PRNLN
DISP0:	cpi	VGO
	jz	DGO
	cpi	1		; directions are verbs 1..8
	jz	DISPMOVE
	cpi	2
	jz	DISPMOVE
	cpi	3
	jz	DISPMOVE
	cpi	4
	jz	DISPMOVE
	cpi	5
	jz	DISPMOVE
	cpi	6
	jz	DISPMOVE
	cpi	7
	jz	DISPMOVE
	cpi	8
	jz	DISPMOVE
	cpi	VLOOK
	jz	DLOOK
	cpi	VINV
	jz	DINV
	cpi	VTAKE
	jz	DTAKE
	cpi	VDROP
	jz	DDROP
	cpi	VOPEN
	jz	DOPEN
	cpi	VUNLOCK
	jz	DUNLOCK
	cpi	VLIGHT
	jz	DLIGHT
	cpi	VOFF
	jz	DOFF
	cpi	VDRINK
	jz	DDRINK
	cpi	VEAT
	jz	DEAT
	cpi	VFILL
	jz	DFILL
	cpi	VCATCH
	jz	DTAKE		; CATCH behaves as TAKE (bird path)
	cpi	VSCORE
	jz	DSCORE
	cpi	VQUIT
	jz	DQUIT
	cpi	VHELP
	jz	DHELP
	cpi	VPLUGH
	jz	DPLUGH
	cpi	VXYZZY
	jz	DXYZZY
	lxi	h,M_DONTKNOW
	jmp	PRNLN

DISPMOVE:
	lda	VERBC
	jmp	MOVE

; GO + direction noun
DGO:	lda	NOUNC
	cpi	NNORTH
	jc	DGOBAD
	cpi	NOUT2+1
	jnc	DGOBAD
	sui	NNORTH-1
	jmp	MOVE
DGOBAD:	lxi	h,M_GOWHERE
	jmp	PRNLN

DLOOK:	jmp	DESCRIBE

; ===========================================================================
; INVENTORY
; ===========================================================================
DINV:	mvi	b,1
	mvi	c,0
DI1:	mov	a,b
	cpi	12
	jnc	DI2
	push	b		; PRNLN reaches BDOS, which clobbers C
	mov	a,b
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DI3
	mov	a,b
	call	OBT
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	PRNLN
	pop	b
	inr	c
	inr	b
	jmp	DI1
DI3:	pop	b
	inr	b
	jmp	DI1
DI2:	mov	a,c
	ora	a
	jnz	DI4
	lxi	h,M_EMPTYHAND
	call	PRNLN
DI4:	ret

; ===========================================================================
; TAKE / GET / CATCH
; ===========================================================================
DTAKE:	lda	NOUNC
	ora	a
	jz	DTWHAT
	cpi	NBIRD
	jz	DTBIRD
	cpi	12
	jnc	DTRID
	lda	NOUNC
	call	OBJHL
	mov	a,m
	ora	a
	jz	DTALR
	lda	CURRM
	cmp	m
	jnz	DTNOSEE
	lda	NOUNC
	call	OBJHL
	mvi	m,0
	lxi	h,M_TAKEN
	call	PRNLN
	ret
DTBIRD:
	mvi	a,NBIRD
	call	OBJHL
	mov	a,m
	ora	a
	jz	DTALR
	lda	CURRM
	cmp	m
	jnz	DTNOSEE
	lda	BIRDC
	ora	a
	jnz	DTALR		; already caged and carried
	mvi	a,NCAGE
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DTNOBIRD	; cage not carried
	mvi	a,1
	sta	BIRDC
	mvi	a,NBIRD
	call	OBJHL
	mvi	m,0
	lxi	h,M_CAGED
	call	PRNLN
	ret
DTNOBIRD:
	lxi	h,M_NOBIRD
	call	PRNLN
	ret
DTALR:	lxi	h,M_ALREADY
	call	PRNLN
	ret
DTWHAT:	lxi	h,M_TAKEWHAT
	call	PRNLN
	ret
DTRID:	lxi	h,M_RIDIC
	call	PRNLN
	ret
DTNOSEE:
	lxi	h,M_ISEE
	call	PRT
	lda	NOUNC
	call	OBT
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	PRT
	lxi	h,M_HERE2
	call	PRNLN
	ret

; ===========================================================================
; DROP (with treasure scoring at the well house)
; ===========================================================================
DDROP:	lda	NOUNC
	ora	a
	jz	DDWHAT
	cpi	12
	jnc	DTRID
	lda	NOUNC
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DDROPNC
	lda	CURRM
	mov	m,a
	lxi	h,M_DROPPED
	call	PRNLN
	; treasure scoring at the well house
	lda	NOUNC
	call	OBT
	inx	h
	inx	h
	inx	h
	mov	a,m		; flags byte at +3
	ani	FTREASURE
	jz	DDROPEND
	lda	CURRM
	cpi	RHOUSE
	jnz	DDROPEND
	lxi	h,M_GAIN
	call	PRNLN
	call	WINCHECK
DDROPEND:
	ret
DDROPNC:
	lxi	h,M_NOTCARRY
	call	PRNLN
	ret
DDWHAT:	lxi	h,M_DROPWHAT
	call	PRNLN
	ret

; WINCHECK: all 5 treasures at the well house = victory
WINCHECK:
	mvi	b,0
	mvi	c,7		; treasures are objects 7..11
WC1:	mov	a,c
	cpi	12
	jz	WC2
	call	OBJHL
	mov	a,m
	cpi	RHOUSE
	jnz	WC3
	inr	b
WC3:	inr	c
	jmp	WC1
WC2:	mov	a,b
	cpi	5
	rnz
	lxi	h,M_WIN
	call	PRNLN
	call	DSCORE
	lxi	h,M_BYE
	call	PRNLN
	jmp	0		; warm boot

; ===========================================================================
; OPEN / UNLOCK (the grate)
; ===========================================================================
DOPEN:	lda	NOUNC
	ora	a
	jz	DTRID
	cpi	NGIRATE
	jz	DOGR
	cpi	NBOTTLE
	jz	DOB
	jmp	DTRID
DOGR:	lda	CURRM
	cpi	RGRATE
	jnz	DOGRN
	lda	GRATU
	ora	a
	jz	DOGLK
	lda	GRATO
	ora	a
	jnz	DGROP
	mvi	a,1
	sta	GRATO
	lxi	h,M_GRATE_OPEN
	call	PRNLN
	ret
DGROP:	lxi	h,M_ALOPEN
	call	PRNLN
	ret
DOGLK:	lxi	h,M_GRATE_LKD2
	call	PRNLN
	ret
DOGRN:	lxi	h,M_NOGRATE
	call	PRNLN
	ret
DOB:	lxi	h,M_BOTOPEN
	call	PRNLN
	ret

DUNLOCK:
	lda	NOUNC
	cpi	NGIRATE
	jnz	DTRID
	lda	CURRM
	cpi	RGRATE
	jnz	DOGRN
	lda	GRATU
	ora	a
	jnz	DULR
	mvi	a,OKEYS
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DUNOKEY
	mvi	a,1
	sta	GRATU
	lxi	h,M_UNLOCKED
	call	PRNLN
	ret
DULR:	lxi	h,M_ALUNLK
	call	PRNLN
	ret
DUNOKEY:
	lxi	h,M_NOKEYS
	call	PRNLN
	ret

; ===========================================================================
; LIGHT / OFF (the lamp)
; ===========================================================================
DLIGHT:	lda	NOUNC
	ora	a
	jz	DLL
	cpi	NLAMP
	jnz	DTRID
DLL:	mvi	a,OLAMP
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DNLAMP
	mvi	a,1
	sta	LAMPF
	lxi	h,M_LAMPON
	call	PRNLN
	ret
DNLAMP:
	lxi	h,M_NOLAMP
	call	PRNLN
	ret

DOFF:	lda	NOUNC
	ora	a
	jz	DOF1
	cpi	NLAMP
	jnz	DTRID
DOF1:	xra	a
	sta	LAMPF
	lxi	h,M_LAMPOFF
	call	PRNLN
	ret

; ===========================================================================
; DRINK / EAT / FILL
; ===========================================================================
DDRINK:	lda	NOUNC
	ora	a
	jz	DDR1
	cpi	NBOTTLE
	jz	DDR0
	cpi	NWATER
	jz	DDR2
	cpi	NSTREAM
	jz	DDR2
	jmp	DTRID
DDR0:	mvi	a,OBOTTLE
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DDR2		; not carrying the bottle: try the stream
	lda	WATERF
	ora	a
	jz	DDR2
	xra	a
	sta	WATERF
	lxi	h,M_DRINKB
	call	PRNLN
	ret
DDR1:	mvi	a,OBOTTLE
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DDR2
	lda	WATERF
	ora	a
	jz	DDR2
	xra	a
	sta	WATERF
	lxi	h,M_DRINKB
	call	PRNLN
	ret
DDR2:	lda	CURRM
	cpi	RROAD
	jz	DDRS
	cpi	RVALLEY
	jz	DDRS
	cpi	RSLIT
	jz	DDRS
	lxi	h,M_NODRINK
	call	PRNLN
	ret
DDRS:	lxi	h,M_DRINKS
	call	PRNLN
	ret

DEAT:	lda	NOUNC
	ora	a
	jz	DEA1
	cpi	NFOOD
	jnz	DTRID
DEA1:	mvi	a,OFOOD
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DNOEAT
	mvi	m,0FEh		; gone
	lxi	h,M_ATE
	call	PRNLN
	ret
DNOEAT:
	lxi	h,M_NOEAT
	call	PRNLN
	ret

DFILL:	lda	NOUNC
	ora	a
	jz	DFL1
	cpi	NBOTTLE
	jnz	DTRID
DFL1:	mvi	a,OBOTTLE
	call	OBJHL
	mov	a,m
	ora	a
	jnz	DNOBOT
	lda	WATERF
	ora	a
	jnz	DFULL
	lda	CURRM
	cpi	RROAD
	jz	DFS
	cpi	RVALLEY
	jz	DFS
	cpi	RSLIT
	jz	DFS
	lxi	h,M_NOFILL
	call	PRNLN
	ret
DFS:	mvi	a,1
	sta	WATERF
	lxi	h,M_FILLED
	call	PRNLN
	ret
DFULL:	lxi	h,M_BOTFULL
	call	PRNLN
	ret
DNOBOT:
	lxi	h,M_NOBOT
	call	PRNLN
	ret

; ===========================================================================
; SCORE / QUIT / HELP / PLUGH / XYZZY
; ===========================================================================
DSCORE:	mvi	b,0
	mvi	c,7
SC1:	mov	a,c
	cpi	12
	jz	SC2
	call	OBJHL
	mov	a,m
	cpi	RHOUSE
	jnz	SC3
	inr	b
SC3:	inr	c
	jmp	SC1
SC2:	mov	a,b		; score = 12 * deposited treasures
	add	a
	add	a
	mov	d,a		; d = 4b
	mov	a,b
	add	a
	add	a
	add	a		; 8b
	add	d		; 12b
	push	psw
	lxi	h,M_SCORE1
	call	PRT
	pop	psw
	call	PRNUM
	lxi	h,M_SCORE2
	jmp	PRNLN

DQUIT:	call	DSCORE
	lxi	h,M_BYE
	call	PRNLN
	jmp	0		; warm boot

DHELP:	lxi	h,M_HELP
	call	PRNLN
	ret

DPLUGH:	lda	CURRM
	cpi	RROAD
	jz	DPL1
	cpi	RHOUSE
	jz	DPL2
	lxi	h,M_NOTHING
	jmp	PRNLN
DPL1:	mvi	a,RHOUSE
	jmp	DPLG
DPL2:	mvi	a,RROAD
DPLG:	sta	CURRM
	xra	a
	sta	DARKN
	jmp	DESCRIBE

DXYZZY:	lda	CURRM
	cpi	RROAD
	jz	DXZ1
	cpi	RSLIT
	jz	DXZ2
	lxi	h,M_NOTHING
	jmp	PRNLN
DXZ1:	mvi	a,RSLIT
	jmp	DPLG
DXZ2:	mvi	a,RROAD
	jmp	DPLG

; ===========================================================================
; messages ($-terminated for BDOS fn 9)
; ===========================================================================
M_CRLF:	db	0Dh,0Ah,"$"
M_PROMPT:	db	"> $"
M_WELCOME:
	db	"Welcome to Adventure!!",0Dh,0Ah
	db	"Somewhere nearby is Colossal Cave, and a fortune in treasure",0Dh,0Ah
	db	"is said to lie hidden within. I will be your eyes and hands.",0Dh,0Ah
	db	"Direct me with commands of one or two words; when in doubt,",0Dh,0Ah
	db	"say HELP.",0Dh,0Ah,"$"
M_NOVERB:	db	"I beg your pardon?$"
M_DONTKNOW:	db	"I don't know how to do that.$"
M_GOWHERE:	db	"Go where?$"
M_NOWAY:	db	"You can't go in that direction.$"
M_PITCH:	db	"It is pitch dark. You can't see anything.$"
M_PIT:	db	"You have fallen into a pit and broken every bone in your body!$"
M_IS:	db	"There is $"
M_ARE:	db	"There are $"
M_HERE:	db	" here.$"
M_ISEE:	db	"I see no $"
M_HERE2:	db	" here.$"
M_TAKEN:	db	"Taken.$"
M_ALREADY:	db	"You are already carrying it.$"
M_TAKEWHAT:	db	"What do you want to take?$"
M_DROPPED:	db	"Dropped.$"
M_NOTCARRY:	db	"You aren't carrying it.$"
M_DROPWHAT:	db	"What do you want to drop?$"
M_RIDIC:	db	"Don't be ridiculous.$"
M_EMPTYHAND:	db	"You're not carrying anything.$"
M_CAGED:	db	"You catch the songbird and put it in the wicker cage.$"
M_NOBIRD:	db	"The songbird is far too quick for you. Perhaps a cage would help.$"
M_GAIN:	db	"Your treasure is now safe in the well house. You have gained 12 points.$"
M_WIN:	db	"You have deposited all five treasures in the well house.",0Dh,0Ah
	db	"You have won the game! Congratulations!$"
M_GRATE_LKD:	db	"The steel grate is locked.$"
M_GRATE_UNLK:	db	"The grate is unlocked. You can open it.$"
M_GRATE_OPN:	db	"The grate is open. You can see darkness below.$"
M_GRATE_LKD2:	db	"The grate is locked.$"
M_GRATE_CLOSED:	db	"The grate is closed.$"
M_GRATE_OPEN:	db	"You open the grate. You can see darkness below.$"
M_ALOPEN:	db	"The grate is already open.$"
M_NOGRATE:	db	"There is no grate here.$"
M_ALUNLK:	db	"The grate is already unlocked.$"
M_UNLOCKED:	db	"You unlock the grate with the brass keys.$"
M_NOKEYS:	db	"You don't have the keys!$"
M_LAMPON:	db	"Your lamp is now on. Its beam pierces the darkness.$"
M_LAMPOFF:	db	"Your lamp is now off.$"
M_NOLAMP:	db	"You aren't carrying the lamp.$"
M_DRINKB:	db	"You have taken a drink from your bottle. It is now empty.$"
M_DRINKS:	db	"You have taken a long drink from the clear, cold stream.$"
M_NODRINK:	db	"There is nothing here to drink.$"
M_ATE:	db	"That was delicious! You feel much stronger.$"
M_NOEAT:	db	"There is nothing here to eat.$"
M_FILLED:	db	"Your bottle is now full of water.$"
M_BOTFULL:	db	"The bottle is already full.$"
M_NOBOT:	db	"You aren't carrying the bottle.$"
M_NOFILL:	db	"There is nothing here to fill it with.$"
M_BOTOPEN:	db	"Opened.$"
M_SNAKE_BLOCK:	db	"A huge green fierce snake bars the way south!$"
M_SNAKE_FLEE:	db	"The snake is terrified of the caged songbird and vanishes down the passage!$"
M_NOTHING:	db	"Nothing happens.$"
M_SCORE1:	db	"You have scored $"
M_SCORE2:	db	" points out of a possible 60.$"
M_BYE:	db	"Goodbye. Thank you for playing Adventure!$"
M_HELP:
	db	"I know of PLACES, THINGS, and ACTIONS. To move, type",0Dh,0Ah
	db	"NORTH, SOUTH, EAST, WEST, UP, DOWN, IN or OUT (or GO <direction>).",0Dh,0Ah
	db	"Useful: TAKE/DROP things, INVENTORY, LOOK, LIGHT or EXTINGUISH",0Dh,0Ah
	db	"the lamp, UNLOCK and OPEN the grate with the keys, FILL and DRINK",0Dh,0Ah
	db	"the bottle at the stream, EAT the food, CATCH the bird with the",0Dh,0Ah
	db	"cage, SCORE, PLUGH, XYZZY, QUIT.$"

; ===========================================================================
; room descriptions
; ===========================================================================
RD_ROAD:	db	"You are standing at the end of a road before a small brick building. Around you is a forest. A small stream flows out of the building and down a gully.$"
RD_HOUSE:	db	"You are inside a small brick well house. A clear spring feeds a stream which tumbles out through the doorway. Some odd equipment lies scattered about.$"
RD_FOREST:	db	"You are in a large forest of hemlock and pine. The trees all look strangely alike.$"
RD_VALLEY:	db	"You are in a steep-sided valley, about ten feet deep. A stream splashes down a rock face and runs along the rocky bed. The valley continues below you.$"
RD_SLIT:	db	"You are at the bottom of a 20-foot depression floored with bare dirt. A shallow stream trickles across the dirt, and a strong steel grate is set into concrete below you.$"
RD_GRATE:	db	"You are at the bottom of a small rock-strewn gully. A steel grate is set into the concrete here. Rusty iron bars show only darkness beyond.$"
RD_BELOW:	db	"You are in a small chamber beneath a steel grate to the surface. A slimy, moss-covered passage exits to the north, and another heads south.$"
RD_PASS:	db	"You are crawling over cobbles in a low, winding passage. The cold air smells of wet stone. The passage leads south and east.$"
RD_HALL:	db	"You are in the Hall of the Mountain King. Its rough walls are carved with figures out of legend. A passage leads west.$"
RD_FORK:	db	"You are at a fork in the passage, deep under the mountain. The left-hand passage heads east.$"
RD_JEWEL:	db	"You are in a cavern whose walls glitter with tiny quartz veins, sparkling in your lamplight. A passage leads south, and back west.$"
RD_SILVER:	db	"You are in a small room of gray stone, flecked with mica and streaked with veins of silver. A passage heads north, and a narrow crack leads east.$"
RD_GALLERY:	db	"You are in a long gallery deep in the cave, its floor dusted by the passage of ages. The only way on is back west.$"

; ===========================================================================
; object names (used with "There is/are ... here.", inventory, "I see no ...")
; ===========================================================================
ON_KEYS:	db	"a set of shiny brass keys$"
ON_LAMP:	db	"a small brass lamp$"
ON_FOOD:	db	"some tasty smoked food$"
ON_BOTTLE:	db	"a small bottle of water$"
ON_CAGE:	db	"a sturdy wicker cage$"
ON_BIRD:	db	"a cheerful little songbird$"
ON_GOLD:	db	"a large nugget of gold$"
ON_DIAMONDS:	db	"a scattering of fine diamonds$"
ON_SILVER:	db	"some exquisite bars of silver$"
ON_JEWELRY:	db	"some pieces of rare jewelry$"
ON_COINS:	db	"a scattering of rare coins$"

; ===========================================================================
; verb dictionary: "WORD",0,code ... 0
; (longest prefix wins, so order does not matter)
; ===========================================================================
VERBD:
	db	"INVENTORY",0,11
	db	"NORTH",0,1
	db	"SOUTH",0,2
	db	"EAST",0,3
	db	"WEST",0,4
	db	"TAKE",0,12
	db	"GET",0,12
	db	"CATCH",0,21
	db	"DROP",0,13
	db	"LOOK",0,10
	db	"OPEN",0,14
	db	"UNLOCK",0,15
	db	"LIGHT",0,16
	db	"EXTINGUISH",0,17
	db	"OFF",0,17
	db	"DRINK",0,18
	db	"EAT",0,19
	db	"FILL",0,20
	db	"SCORE",0,22
	db	"QUIT",0,23
	db	"HELP",0,24
	db	"PLUGH",0,25
	db	"XYZZY",0,26
	db	"GO",0,9
	db	"IN",0,7
	db	"OUT",0,8
	db	"UP",0,5
	db	"DOWN",0,6
	db	"D",0,6
	db	"N",0,1
	db	"S",0,2
	db	"E",0,3
	db	"W",0,4
	db	"U",0,5
	db	0

; ===========================================================================
; noun dictionary: "WORD",0,code ... 0
; ===========================================================================
NOUND:
	db	"KEYS",0,1
	db	"LAMP",0,2
	db	"FOOD",0,3
	db	"BOTTLE",0,4
	db	"CAGE",0,5
	db	"BIRD",0,6
	db	"GOLD",0,7
	db	"DIAMONDS",0,8
	db	"SILVER",0,9
	db	"JEWELRY",0,10
	db	"COINS",0,11
	db	"GRATE",0,12
	db	"SNAKE",0,13
	db	"STREAM",0,14
	db	"WATER",0,15
	db	"NORTH",0,16
	db	"N",0,16
	db	"SOUTH",0,17
	db	"S",0,17
	db	"EAST",0,18
	db	"E",0,18
	db	"WEST",0,19
	db	"W",0,19
	db	"UP",0,20
	db	"U",0,20
	db	"DOWN",0,21
	db	"D",0,21
	db	"IN",0,22
	db	"OUT",0,23
	db	0

; ===========================================================================
; room table: dw longdesc, db flags (bit0 dark), 8 exits N S E W U D IN OUT
; (entry = 11 bytes; ROOMHL multiplies the room index by 11)
; ===========================================================================
ROOMT:
	dw	RD_ROAD
	db	0
	db	3,5,4,4,0,0,2,0
	dw	RD_HOUSE
	db	0
	db	0,0,0,0,0,0,0,1
	dw	RD_FOREST
	db	0
	db	4,1,4,4,0,0,0,0
	dw	RD_FOREST
	db	0
	db	4,3,4,4,0,0,0,0
	dw	RD_VALLEY
	db	0
	db	1,0,0,0,0,6,0,0
	dw	RD_SLIT
	db	0
	db	0,0,0,0,5,7,0,0
	dw	RD_GRATE
	db	0
	db	0,0,0,0,6,8,0,0
	dw	RD_BELOW
	db	1
	db	9,11,0,0,7,0,0,0
	dw	RD_PASS
	db	1
	db	0,8,10,0,0,0,0,0
	dw	RD_HALL
	db	1
	db	0,0,0,9,0,0,0,0
	dw	RD_FORK
	db	1
	db	0,12,8,0,0,0,0,0
	dw	RD_JEWEL
	db	1
	db	0,13,0,11,0,0,0,0
	dw	RD_SILVER
	db	1
	db	12,0,14,0,0,0,0,0
	dw	RD_GALLERY
	db	1
	db	0,0,0,13,0,0,0,0

; ===========================================================================
; object table: dw name, db start room, db flags (bit0 plural, bit1 treasure)
; (entry = 4 bytes; OBT multiplies the object index by 4)
; ===========================================================================
OBJT:
	dw	ON_KEYS
	db	2,0
	dw	ON_LAMP
	db	2,0
	dw	ON_FOOD
	db	2,0
	dw	ON_BOTTLE
	db	2,0
	dw	ON_CAGE
	db	3,0
	dw	ON_BIRD
	db	4,0
	dw	ON_GOLD
	db	10,2
	dw	ON_DIAMONDS
	db	12,3
	dw	ON_SILVER
	db	13,3
	dw	ON_JEWELRY
	db	14,3
	dw	ON_COINS
	db	6,3

	END