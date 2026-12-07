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
; Phase 0/1/2: seed from the command tail (default 1), deterministic nine-room
; map on a 3x3 grid (26x7 slots), corridors with doors, stairs, gold piles,
; 8-way movement with collision, gold pickup, message + status lines,
; Q quits (warm boot).
;
; Terrain: 0 void, 1 floor '.', 2 wall '#', 3 corridor '#', 4 door '+',
;          5 stairs '>'. Gold renders ','. Player renders '@'. Monsters
;          render their letter a..z (glyph priority: player, monsters,
;          gold, terrain).
;
; Phase 2 (realised constants, mirrored by the twin): monsters spawn
; after gold at n = 2+RAND(3) per level; type = the MCNT-th eligible
; MTAB entry (depth window), picked by RAND(MCNT); cell = PIR of room
; RAND(RNUM), redrawn while it is the player's cell. All monsters are
; awake from spawn. Chase: greedy sign step, (dx,dy) then (dx,0) then
; (0,dy), free = passable + unoccupied; adjacency means attack. The
; randwalk special (bat) flips COIN each turn: tails = RAND(8) 8-dir
; wander. Combat [S simplified]: player hits when 1+RAND(20)+LVL >=
; MTAB.arm, damage 1+RAND(STRC/2); monster hits when 1+RAND(20)+MTAB.hit
; >= 10+LVL, damage 1+RAND(MTAB.dmg). Kill: exp += MTAB.exp; level-up
; at EXPL >= LVL*10 (LVL++, MAXHP += 2, HP = MAXHP). Steal special
; (leprechaun, nymph): a hit takes all gold and the monster vanishes,
; no damage. Drain special (rattlesnake): a hit also does STRC-1
; (min 1). Death: message + frame, one key, warm boot.
;
; Phase 5 (fidelity polish): traps (darts and trap doors, hidden until
; sprung, '^' when discovered), hp regeneration (1 hp every 4th turn up
; to MAXHP), hunger warnings at HUNG 100/50, and the status line gains
; E:exp. Traps spawn last in the PRNG stream (after items).
;
; Phase 7 (polish): interactive item selection - w/W/q/r/z/p/e wait
; for a pack letter a..h (the inventory 'i' lists those letters);
; invalid keys are ignored, ESC cancels ("never mind", no turn). The
; "auto best/first" documented deviation is GONE. New 'd' drop: drop
; a pack item onto the floor (unequips, a wand loses its charges, no
; free floor slot refuses). Death and win frames append a score line
; (core-spec 5): the gold is the score.
;
; Phase 6 (amulet + win): at depth 26 the stairs are replaced by the
; amulet of Yendor (item type 19, kind 8, glyph '"'): "if depth == 26:
; place AMULET" (core-spec 2). '<' ascends from the stairs: DEPTH-1,
; GENMAP, "welcome to level N", no monster turn. From depth 1, '<'
; with the amulet in the pack WINS: "you escaped with the amulet of
; yendor", frame, one key, warm boot (DFLG = 2 via DDEATH); without
; it: "there is nothing up there" (no turn).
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
MNUM:	ds	1			; monsters on the level
MIDX:	ds	1			; monster scan index
MDX:	ds	1			; monster step dx
MDY:	ds	1			; monster step dy
MSEL:	ds	1			; selected monster type
MCNT:	ds	1			; eligible-count / pick scratch
DFLG:	ds	1			; death flag
MONST:	ds	24			; 6 monsters x (type,hp,x,y); hp=0 = dead
MTPTR:	ds	2			; saved MTAB row pointer
WPN:	ds	1			; wielded weapon type (255 = bare hands)
ARMR:	ds	1			; worn armour type (255 = none)
ICNT:	ds	1			; item spawn count
ISLT:	ds	1			; item floor-slot scratch
BITEM:	ds	1			; best-item scratch (wield/wear/quaff)
BSTAT:	ds	1			; best-stat scratch
ITMT:	ds	18			; 6 floor items x (type,x,y); x=255 = absent
INVT:	ds	8			; pack: 8 item types, 255 = empty
RING:	ds	1			; worn ring type (255 = none)
SLP:	ds	1			; frozen-monster turns (scroll of sleep)
HUNG:	ds	1			; hunger counter (0 = starving)
WAUX:	ds	8			; wand charges per pack slot
TURN:	ds	1			; turn counter (regen, Phase 5)
TRAPT:	ds	32			; 8 traps x (x,y,type,found); x=255 = absent
ROOMT:	ds	45			; 9 rooms x (x,y,w,h,present)
DSTE:	ds	2			; saved print dest (PR16B)
REMC:	ds	1
DGI:	ds	1
DGC:	ds	1
DGTS:	ds	5
MSG:	ds	56			; message line ('$'-terminated). Phase 7:
				; 40 -> 56: the death/win message + the
				; appended score must not overrun into LB/MAP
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
	lhld	SEED		; DE holds the char pointer: never call MUL16 here
	dad	h		; HL = 2*seed
	mov	b,h
	mov	c,l
	dad	h		; 4*seed
	dad	h		; 8*seed
	dad	b		; 10*seed
	lda	T1
	mov	c,a
	mvi	b,0
	dad	b		; HL += digit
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
	lxi	h,INVT		; Phase 3: pack, weapon, armour start empty (boot only)
	mvi	b,8
SPIN1:	mvi	m,255
	inx	h
	dcr	b
	jnz	SPIN1
	mvi	a,255
	sta	WPN
	sta	ARMR
	sta	RING
	xra	a
	sta	SLP
	sta	TURN
	mvi	a,200
	sta	HUNG
	lxi	h,WAUX
	mvi	b,8
SPIN2:	mvi	m,255
	inx	h
	dcr	b
	jnz	SPIN2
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
	lda	DFLG
	ora	a
	jnz	DDEATH
	jmp	MAIN

; DDEATH: render the death frame, wait for one key, warm boot.
DDEATH:
; Phase 7: the score line (core-spec 5) - the gold carries as the
; score, appended to whatever the death/win message left in MSG.
	lxi	d,M_SCORE
	call	APPSTR
	lhld	GOLDL
	mov	b,h
	mov	c,l
	lxi	h,MSG
DDT1:	mov	a,m
	cpi	'$'
	jz	DDT2
	inx	h
	jmp	DDT1
DDT2:	call	PR16B
	mvi	m,'$'
	call	FRAME
DD1:	call	GETK
	ora	a
	jz	DD1
	jmp	0

DISPATCH:
	cpi	'Q'
	jz	DQUIT
	cpi	'.'
	jz	DREST
	cpi	' '
	jz	DREST
	cpi	's'
	jz	DREST
	cpi	'>'			; descend: Phase 4
	jz	DDESCEND
	cpi	'<'
	jz	DASCEND
	cpi	'i'
	jz	DINV
	cpi	'w'
	jz	DWIELD
	cpi	'W'
	jz	DWEAR
	cpi	'q'
	jz	DQUAFF
	cpi	'r'
	jz	DREAD
	cpi	'z'
	jz	DZAP
	cpi	'p'
	jz	DRING
	cpi	'e'
	jz	DEAT
	cpi	'd'
	jz	DDROP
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

; DDESCEND: '>' - descend if standing on the stairs (terrain 5).
; DEPTH+1, regenerate the level (map, gold, monsters, items) from the
; continuing PRNG stream; player stats, gold, pack, weapon and armour
; persist. No monster turn: the new level starts fresh.
DDESCEND:
	lda	PX
	sta	X1
	lda	PY
	sta	Y1
	call	TERXY			; A = terrain at (PX,PY)
	cpi	5
	jnz	DNOSTAIRS	; not on the stairs
	lda	DEPTH
	inr	a
	sta	DEPTH
	call	GENMAP		; new level; keeps HP/STRC/GOLDL/INVT/WPN/ARMR
	call	WELC
	ret

; WELC: "welcome to level " + DEPTH in decimal, appended to MSG.
WELC:
	lxi	d,M_WELC2
	call	SETMSG
	lxi	h,MSG
WELC1:	mov	a,m
	cpi	'$'
	jz	WELC2
	inx	h
	jmp	WELC1
WELC2:	lda	DEPTH
	mov	c,a
	mvi	b,0
	call	PR16B		; append the level number
	mvi	m,'$'
	ret

; DASCEND: '<' - ascend if standing on the stairs (terrain 5).
; From depth 1: WIN iff the amulet of Yendor is in the pack (DFLG=2,
; the DDEATH path renders the frame and waits for one key); without
; it: "there is nothing up there", no turn. Deeper: DEPTH-1, GENMAP,
; welcome message, no monster turn (like descending).
DASCEND:
	lda	PX
	sta	X1
	lda	PY
	sta	Y1
	call	TERXY		; A = terrain at (PX,PY)
	cpi	5
	jnz	DNOSTAIRS	; not on the stairs
	lda	DEPTH
	cpi	1
	jnz	DAS2
	call	HASAMU
	ora	a
	jz	DAS3
	lxi	d,M_WIN		; carrying the amulet: victory
	call	SETMSG
	mvi	a,2
	sta	DFLG
	ret
DAS3:	lxi	d,M_NOWUP
	call	SETMSG
	ret
DAS2:	lda	DEPTH
	dcr	a
	sta	DEPTH
	call	GENMAP
	call	WELC
	ret

; HASAMU: A = 1 if the pack holds the amulet (item type 19).
HASAMU:
	lxi	h,INVT
	mvi	b,8
HA1:	mov	a,m
	cpi	19
	jz	HA2
	inx	h
	dcr	b
	jnz	HA1
	xra	a
	ret
HA2:	mvi	a,1
	ret

; DREST: '.' / SPACE / s - pass a turn (monsters move).
DREST:
	call	MTURN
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
	call	MLOOK		; monster on the target cell?
	cpi	255
	jnz	PATTACK		; yes: bump-attack (a turn)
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
	call	TAKEITM
	call	TRIG			; Phase 5 trap on this cell?
	ora	a
	jnz	DMVX			; trap door: new level, no monster turn
	call	MTURN
DMVX:	ret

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
; Phase 6: ITMT is cleared BEFORE GMST so the depth-26 amulet write
; (which happens in GMST, before item spawns) sees free slots. The
; pack/wpn/armr are NOT touched: they persist across levels.
	lxi	h,ITMT
	mvi	b,6
ITIN1:	mvi	m,0
	inx	h
	mvi	m,255
	inx	h
	mvi	m,0
	inx	h
	dcr	b
	jnz	ITIN1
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
	lda	DEPTH
	cpi	26
	jnz	GMSN
; Phase 6: depth 26 - the amulet of Yendor lies here, no stairs.
; ITMT rows are (type,x,y): x is at +1 (the phase-5 lesson). Store
; the amulet (type 19) in the first free slot - all are free here
; (ITMT was cleared in the GENMAP head, items spawn later).
	xra	a
	sta	SCR3
GMA1:	lda	SCR3
	cpi	6
	jnc	GMSX			; no free slot: skip (cannot happen)
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,ITMT
	dad	d
	dad	d
	dad	d
	inx	h			; -> x byte
	mov	a,m
	cpi	255
	jz	GMA2
	lda	SCR3
	inr	a
	sta	SCR3
	jmp	GMA1
GMA2:	dcx	h			; back to the type byte (x is at +1!)
				; NOTE: dcr h would decrement H only (016Fh
				; -> 006Fh), not the pair - dcx h steps back 1
	mvi	m,19			; type = amulet of Yendor
	inx	h
	lda	X1
	mov	m,a			; x
	inx	h
	lda	Y1
	mov	m,a			; y
	jmp	GMSX
GMSN:	mvi	m,5			; stairs
GMSX:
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
	; ---- monsters: n = 2+RAND(3); rolls are twin-normative
	lxi	b,3
	call	RANDN
	adi	2
	sta	MNUM
	xra	a
	sta	SCR4		; SCR4 = spawn counter (1-based)
GMMP:	lda	SCR4
	inr	a
	sta	SCR4
	mov	b,a
	lda	MNUM
	cmp	b		; n vs counter
	jc	GMMX		; counter > n: done
	; count MTAB entries eligible at this depth (MSEL = index)
	xra	a
	sta	MCNT
	sta	MSEL
GMMC:	lda	MSEL
	cpi	26
	jnc	GMMK
	call	MTABIX		; HL = MTAB + 8*MSEL
	mov	a,m		; dmin
	mov	b,a
	lda	DEPTH
	cmp	b
	jc	GMMN		; depth < dmin: no
	inx	h
	mov	a,m		; dmax
	mov	b,a
	lda	DEPTH
	cmp	b
	jc	GMMY		; depth < dmax: eligible
	jz	GMMY		; depth == dmax: eligible
	jmp	GMMN		; depth > dmax: no
GMMY:	lda	MCNT
	inr	a
	sta	MCNT
GMMN:	lda	MSEL
	inr	a
	sta	MSEL
	jmp	GMMC
GMMK:	; pick = RAND(MCNT); walk again, take the pick-th eligible
	lda	MCNT
	mov	c,a
	mvi	b,0
	call	RANDN
	sta	T1		; T1 = pick
	xra	a
	sta	MSEL
	sta	T2		; T2 = eligible seen
GMME:	lda	MSEL
	cpi	26
	jnc	GMMX		; safety
	call	MTABIX
	mov	a,m		; dmin
	mov	b,a
	lda	DEPTH
	cmp	b
	jc	GMMEN
	inx	h
	mov	a,m		; dmax
	mov	b,a
	lda	DEPTH
	cmp	b
	jc	GMMEL		; depth < dmax: eligible
	jz	GMMEL		; depth == dmax: eligible
	jmp	GMMEN		; depth > dmax: not eligible
GMMEL:	lda	T2
	lda	T2
	mov	b,a
	lda	T1
	cmp	b		; eligible: the pick-th?
	jz	GMMSEL
	mov	a,b
	inr	a
	sta	T2
GMMEN:	lda	MSEL
	inr	a
	sta	MSEL
	jmp	GMME
GMMSEL:
	; MSEL = chosen type; store MONST[SCR4-1]
	lda	SCR4
	dcr	a
	mov	e,a
	mvi	d,0
	lxi	h,MONST
	dad	d
	dad	d
	dad	d
	dad	d		; HL = &entry
	push	h		; save entry ptr
	lda	MSEL
	mov	m,a		; type
	inx	h
	push	h		; save hp slot ptr
	lda	MSEL
	call	MTABIX
	inx	h
	inx	h
	mov	a,m		; MTAB.hp
	pop	d
	stax	d		; entry hp
	; cell: room RAND(RNUM), PIR; redraw while on the player cell
GMMEC:
	lda	RNUM
	mov	c,a
	mvi	b,0
	call	RANDN
	sta	KTH
	call	KROOM
	call	PIR		; X1,Y1
	lda	X1
	mov	b,a
	lda	PX
	cmp	b
	jnz	GMMOK
	lda	Y1
	mov	b,a
	lda	PY
	cmp	b
	jz	GMMEC		; on the player: redraw
GMMOK:	pop	h		; entry ptr
	inx	h
	inx	h
	lda	X1
	mov	m,a		; x
	inx	h
	lda	Y1
	mov	m,a		; y
	jmp	GMMP		; next monster
GMMX:
; ITMT itself is cleared in the GENMAP head now (the Phase 6 amulet
; write in GMST needs free slots); pack/wpn/armr persist (boot init).
; Sleeping monsters are gone with the old level.
	xra	a
	sta	SLP			; sleeping monsters are gone with the old level
; Phase 5: mark all trap slots empty (per level)
	lxi	h,TRAPT
	mvi	b,8
TRIN1:	mvi	m,255
	inx	h
	mvi	m,0
	inx	h
	mvi	m,0
	inx	h
	mvi	m,0
	inx	h
	dcr	b
	jnz	TRIN1
; items: n = 1+RAND(3), type = RAND(12), cell like gold (Phase 3)
	lxi	b,3
	call	RANDN
	inr	a
	sta	ICNT
	xra	a
	sta	SCR4
GMIP:	lda	SCR4
	inr	a
	sta	SCR4
	mov	b,a
	lda	ICNT
	cmp	b			; A=ICNT, B=counter
	jc	GMIX			; counter > n: done
	lxi	b,19
	call	RANDN
	sta	MSEL			; item type
	xra	a
	sta	ISLT
GMIS:	lda	ISLT
	cpi	6
	jnc	GMISK			; no free floor slot: skip item
	lda	ISLT
	call	ITPTR
	inx	h
	mov	a,m			; x
	cpi	255
	jz	GMISC			; free slot: draw a cell
	lda	ISLT
	inr	a
	sta	ISLT
	jmp	GMIS
GMISC:	lda	RNUM
	mov	c,a
	mvi	b,0
	call	RANDN
	sta	KTH
	call	KROOM
	call	PIR			; X1,Y1
	lda	X1
	mov	b,a
	lda	PX
	cmp	b
	jnz	GMIOK
	lda	Y1
	mov	b,a
	lda	PY
	cmp	b
	jz	GMISC			; on the player: redraw
GMIOK:	lda	ISLT
	call	ITPTR
	lda	MSEL
	mov	m,a			; type
	inx	h
	lda	X1
	mov	m,a
	inx	h
	lda	Y1
	mov	m,a
GMISK:	jmp	GMIP
GMIX:
; Phase 5 traps: n = 1+RAND(2) per level, type = 1+RAND(2) (1 dart,
; 2 trap door), first free of 8 slots, cell like the item spawn
; (PIR of room RAND(RNUM), redrawn while it lands on the player)
	lxi	b,2
	call	RANDN
	inr	a
	sta	ICNT			; trap count
	xra	a
	sta	SCR4
TRP1:	lda	SCR4
	inr	a
	sta	SCR4
	mov	b,a
	lda	ICNT
	cmp	b			; A=ICNT, B=counter
	jc	TRPX			; counter > n: done
	lxi	b,2
	call	RANDN
	inr	a
	sta	MSEL			; trap type (1 dart, 2 door)
	xra	a
	sta	ISLT
TRP2:	lda	ISLT
	cpi	8
	jnc	TRP1			; no free slot: skip this trap
	lda	ISLT
	call	TRPTR
	mov	a,m			; x (offset 0, unlike ITMT)
	cpi	255
	jz	TRP3			; free slot: draw a cell
	lda	ISLT
	inr	a
	sta	ISLT
	jmp	TRP2
TRP3:	lda	RNUM
	mov	c,a
	mvi	b,0
	call	RANDN
	sta	KTH
	call	KROOM
	call	PIR			; X1,Y1
	lda	X1
	mov	e,a
	lda	PX
	cmp	e
	jnz	TRPOK
	lda	Y1
	mov	e,a
	lda	PY
	cmp	e
	jz	TRP3			; on the player: redraw
TRPOK:	lda	ISLT
	call	TRPTR
	lda	X1
	mov	m,a			; row.x
	lda	Y1
	inx	h
	mov	m,a			; row.y
	lda	MSEL
	inx	h
	mov	m,a			; row.type
	xra	a
	inx	h
	mov	m,a			; row.found = 0
	jmp	TRP1
TRPX:	ret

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

; TRIG (Phase 5): fire the trap on (PX,PY) if any. Dart: 1+RAND(6)
; damage (death via the DFLG path, hp clamped to 0). Trap door: DEPTH+1
; and GENMAP, no monster turn (like descending). Returns A = 1 when the
; level was regenerated, else 0.
TRIG:
	lxi	h,TRAPT
	mvi	c,0
TRI1:	mov	a,m			; row.x
	cpi	255
	jz	TRI2
	lda	PX
	mov	b,a
	mov	a,m
	cmp	b
	jnz	TRI2
	push	h
	inx	h
	mov	a,m			; row.y
	mov	d,a
	lda	PY
	cmp	d
	pop	h
	jnz	TRI2
	; this cell: mark discovered, fire by type
	inx	h			; row.y
	inx	h			; row.type
	mov	a,m
	sta	T1
	inx	h			; row.found
	mvi	m,1
	lda	T1
	cpi	2
	jz	TRID
	; dart
	lxi	b,6
	call	RANDN
	inr	a
	mov	b,a			; B = damage
	lda	HP
	sub	b
	jc	TRITH
	jz	TRITH
	sta	HP
	lxi	d,M_DART
	call	SETMSG
	xra	a
	ret
TRITH:	xra	a
	sta	HP			; hp = 0
	mvi	a,1
	sta	DFLG
	lxi	d,M_YOUDIED
	call	SETMSG
	xra	a
	ret
TRID:	lda	DEPTH
	inr	a
	sta	DEPTH
	call	GENMAP
	lxi	d,M_TRAPDOOR
	call	SETMSG
	mvi	a,1
	ret
TRI2:	inx	h
	inx	h
	inx	h
	inx	h
	mov	a,c
	inr	a
	mov	c,a
	cpi	8
	jc	TRI1
	xra	a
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
	lxi	d,M_STE
	call	STRCP0
	shld	DSTE
	lhld	EXPL
	mov	b,h
	mov	c,l
	lhld	DSTE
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
	jnz	GLM
	lda	Y1
	mov	e,a			; E = Y1; B keeps X1 for the gold scan
	lda	PY
	cmp	e
	jnz	GLM
	mvi	a,'@'
	jmp	GLX
GLM:	push	b		; B = X1, needed by the gold scan below
	xra	a
	sta	SCR4		; monster scan index (SCR3 is FRAME's row!)
GLM1:	lda	MNUM
	mov	b,a
	lda	SCR4
	cmp	b
	jnc	GLMB		; scanned past MNUM: no monster here
	lda	SCR4
	call	MPTR
	inx	h
	mov	a,m		; hp
	ora	a
	jz	GLM2		; dead
	inx	h
	mov	a,m		; x
	mov	b,a
	lda	X1
	cmp	b
	jnz	GLM2
	inx	h
	mov	a,m		; y
	mov	b,a
	lda	Y1
	cmp	b
	jnz	GLM2
	lda	SCR4
	call	MPTR
	mov	a,m		; type
	adi	'a'		; glyph = letter
	pop	b		; restore X1 (was pushed at GLM)
	jmp	GLX
GLM2:	lda	SCR4
	inr	a
	sta	SCR4
	jmp	GLM1
GLMB:	pop	b
; item layer: B = X1 must survive (only cmp b below)
GLI:	xra	a
	sta	SCR4
GLI1:	lda	SCR4
	cpi	6
	jnc	GL1		; no item here: gold scan
	lda	SCR4
	call	ITPTR
	inx	h
	mov	a,m		; x
	cpi	255
	jz	GLI2
	cmp	b		; vs X1
	jnz	GLI2
	inx	h
	mov	a,m		; y
	mov	c,a
	lda	Y1
	cmp	c
	jnz	GLI2
	lda	SCR4
	call	ITPTR
	mov	a,m		; type
	call	ITABIX
	mov	a,m		; kind
	cpi	2
	jz	GLI3
	jc	GLI5		; kind 1: weapon
	cpi	3
	jz	GLIQ
	cpi	4
	jz	GLIS
	cpi	5
	jz	GLIW
	cpi	6
	jz	GLIR
	cpi	7
	jz	GLIF
	cpi	8
	jz	GLIA
	mvi	a,'%'		; default: food
	jmp	GLX
GLIF:	mvi	a,'%'		; kind 7: food
	jmp	GLX
GLIA:	mvi	a,'"'		; kind 8: amulet
	jmp	GLX
GLI3:	mvi	a,'['
	jmp	GLX
GLI5:	mvi	a,')'
	jmp	GLX
GLIQ:	mvi	a,'!'
	jmp	GLX
GLIS:	mvi	a,'?'
	jmp	GLX
GLIW:	mvi	a,'/'
	jmp	GLX
GLIR:	mvi	a,'='
	jmp	GLX
GLI2:	lda	SCR4
	inr	a
	sta	SCR4
	jmp	GLI1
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
; Phase 5: discovered traps render '^' (after gold, before terrain)
GLT:	lxi	h,TRAPT
	mvi	c,0
GLT1:	mov	a,m			; row.x
	cpi	255
	jz	GLT2
	cmp	b			; vs X1
	jnz	GLT2
	push	h
	inx	h
	mov	a,m			; row.y
	mov	d,a
	lda	Y1
	cmp	d
	pop	h
	jnz	GLT2
	push	h
	inx	h
	inx	h
	inx	h			; row.found
	mov	a,m
	pop	h
	ora	a
	jz	GLT2			; hidden: terrain shows
	mvi	a,'^'
	jmp	GLX
GLT2:	inx	h
	inx	h
	inx	h
	inx	h
	mov	a,c
	inr	a
	mov	c,a
	cpi	8
	jc	GLT1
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
; Phase 2: monsters
; ===========================================================================

; MTABIX: HL = &MTAB[8*A]  (A = monster type 0..25)
MTABIX:
	mov	e,a
	mvi	d,0
	lxi	h,0
	dad	d
	dad	h
	dad	h
	dad	h			; HL = 8*type
	lxi	d,MTAB
	dad	d
	ret

; MPTR: HL = &MONST[4*A]  (A = monster slot 0..5)
MPTR:
	mov	e,a
	mvi	d,0
	lxi	h,MONST
	dad	d
	dad	d
	dad	d
	dad	d
	ret

; MLOOK: A = slot of living monster at (X1,Y1), or 255
MLOOK:
	xra	a
	sta	SCR3
ML1:	lda	MNUM
	mov	b,a
	lda	SCR3
	cmp	b
	jnc	ML9			; scanned past MNUM
	lda	SCR3
	call	MPTR
	inx	h
	mov	a,m			; hp
	ora	a
	jz	ML8			; dead
	inx	h
	mov	a,m			; x
	mov	b,a
	lda	X1
	cmp	b
	jnz	ML8
	inx	h
	mov	a,m			; y
	mov	b,a
	lda	Y1
	cmp	b
	jnz	ML8
	lda	SCR3
	ret
ML8:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	ML1
ML9:	mvi	a,255
	ret

; MFREE: A = 0 if (X1,Y1) is free for a monster, else 1
MFREE:
	call	TERXY			; A = terrain
	ora	a
	jz	MF1			; void
	cpi	2
	jz	MF1			; wall
	call	MLOOK
	cpi	255
	jnz	MF1			; monster there
	lda	X1
	mov	b,a
	lda	PX
	cmp	b
	jnz	MF2
	lda	Y1
	mov	b,a
	lda	PY
	cmp	b
	jnz	MF2
MF1:	mvi	a,1
	ret
MF2:	xra	a
	ret

; APPSTR: append 0-terminated string at DE to MSG (replacing its '$')
APPSTR:
	lxi	h,MSG
AS1:	mov	a,m
	cpi	'$'
	jz	AS2
	inx	h
	jmp	AS1
AS2:	ldax	d
	ora	a
	jz	AS3
	mov	m,a
	inx	h
	inx	d
	jmp	AS2
AS3:	mvi	m,'$'
	ret

; APPNAME: append name of monster type A to MSG
APPNAME:
	mov	e,a
	mvi	d,0
	lxi	h,NTAB
	dad	d
	dad	d			; HL = &NTAB[2*type]
	mov	e,m
	inx	h
	mov	d,m			; DE = name ptr
	jmp	APPSTR

; MTURN: one monster turn for every living monster
MTURN:
	xra	a
	sta	MIDX
; Phase 5 regen: every 4th turn heal 1 hp (up to MAXHP); not when dead
	lda	TURN
	inr	a
	sta	TURN
	ani	3
	jnz	MTR1
	lda	DFLG
	ora	a
	jnz	MTR1
	lda	HP
	mov	b,a
	lda	MAXHP
	cmp	b			; A = MAXHP, B = HP
	jc	MTR1			; MAXHP < HP: clamp already, no regen
	jz	MTR1			; HP == MAXHP: full
	lda	HP
	inr	a
	sta	HP
MTR1:
; hunger (Phase 3b): tick HUNG each turn; at zero, starve
	lda	HUNG
	ora	a
	jz	MTSH
	dcr	a
	sta	HUNG
; Phase 5 hunger warnings at HUNG == 100 / 50
	cpi	100
	jnz	MTHW1
	lxi	d,M_HUNGRY
	call	SETMSG
	jmp	MTSL
MTHW1:	cpi	50
	jnz	MTSL
	lxi	d,M_WEAK
	call	SETMSG
	jmp	MTSL
MTSH:	lda	HP
	dcr	a
	sta	HP
	jnz	MTSF
	mvi	a,1		; starved to death
	sta	DFLG
	lxi	d,M_YOUDIED
	call	SETMSG
	jmp	MTSL
MTSF:	lxi	d,M_FAINTE
	call	SETMSG
; scroll of sleep: monsters freeze while SLP > 0
MTSL:	lda	SLP
	ora	a
	jz	MTN
	dcr	a
	sta	SLP
	jnz	MTX		; still asleep: monsters skip this turn
MTN:
MT1:	lda	MNUM
	mov	b,a
	lda	MIDX
	cmp	b			; A=IDX, B=MNUM: carry iff IDX<MNUM
	jnc	MTX			; IDX >= MNUM: done
	lda	MIDX
	call	MPTR
	inx	h
	mov	a,m			; hp
	ora	a
	jz	MT8			; dead: next
	inx	h
	mov	a,m			; x
	sta	T1			; T1 = mx
	inx	h
	mov	a,m			; y
	sta	T2			; T2 = my
; dx = sign(PX - mx)
	lda	PX
	mov	b,a
	lda	T1
	cmp	b			; A=mx, B=px
	jz	MTZ1
	jc	MTDXP			; mx < px
	mvi	a,0FFh
	jmp	MTDYS
MTDXP:	mvi	a,1
	jmp	MTDYS
MTZ1:	xra	a
MTDYS:	sta	MDX
; dy = sign(PY - my)
	lda	PY
	mov	b,a
	lda	T2
	cmp	b
	jz	MTZ2
	jc	MTDYP
	mvi	a,0FFh
	jmp	MTDY2
MTDYP:	mvi	a,1
	jmp	MTDY2
MTZ2:	xra	a
MTDY2:	sta	MDY
; adjacent? |PX-mx|<=1 and |PY-my|<=1 (raw deltas, not signs)
	lda	T1
	mov	b,a
	lda	PX
	sub	b		; A = PX - mx
	jz	MTA1
	cpi	1
	jz	MTA1
	cpi	0FFh
	jz	MTA1
	jmp	MTMOV
MTA1:	lda	T2
	mov	b,a
	lda	PY
	sub	b		; A = PY - my
	jz	MTA2
	cpi	1
	jz	MTA2
	cpi	0FFh
	jz	MTA2
	jmp	MTMOV
MTA2:	jmp	MTATT		; adjacent: attack
MTMOV:
; special==3 (randwalk)?
	lda	MIDX
	call	MPTR
	mov	a,m			; type
	call	MTABIX
	shld	MTPTR
	lhld	MTPTR
	lxi	b,7
	dad	b
	mov	a,m			; special
	cpi	3
	jnz	MTCHASE
	call	COIN
	ora	a
	jnz	MTCHASE
; wander: step in direction RAND(8) from W8 table
	lxi	b,8
	call	RANDN
	mov	e,a
	mvi	d,0
	lxi	h,W8
	dad	d
	dad	d			; HL = &W8[2*dir]
	mov	a,m
	sta	MDX
	inx	h
	mov	a,m
	sta	MDY
	lda	MDX
	mov	b,a
	lda	T1
	add	b
	sta	X1			; X1 = mx + dx
	lda	MDY
	mov	b,a
	lda	T2
	add	b
	sta	Y1
	call	MFREE
	ora	a
	jnz	MT8			; blocked: no move
	jmp	MTDOMOVE
MTCHASE:
; try (dx,dy)
	lda	MDX
	mov	b,a
	lda	T1
	add	b
	sta	X1
	lda	MDY
	mov	b,a
	lda	T2
	add	b
	sta	Y1
	call	MFREE
	ora	a
	jz	MTDOMOVE
; try (dx,0)
	lda	MDX
	mov	b,a
	lda	T1
	add	b
	sta	X1
	lda	T2
	sta	Y1
	call	MFREE
	ora	a
	jz	MTDOMOVE
; try (0,dy)
	lda	T1
	sta	X1
	lda	MDY
	mov	b,a
	lda	T2
	add	b
	sta	Y1
	call	MFREE
	ora	a
	jnz	MT8			; no move possible
MTDOMOVE:
	lda	MIDX
	call	MPTR
	inx	h
	inx	h
	lda	X1
	mov	m,a
	inx	h
	lda	Y1
	mov	m,a
MT8:	lda	MIDX
	inr	a
	sta	MIDX
	jmp	MT1
MTX:	ret

; MTATT: monster MIDX attacks the player
MTATT:
	lda	MIDX
	call	MPTR
	mov	a,m			; type
	call	MTABIX
	shld	MTPTR
	lxi	b,20
	call	RANDN
	inr	a			; A = 1+RAND(20)
	sta	T1
	lhld	MTPTR
	lxi	b,4
	dad	b
	mov	a,m			; hit
	mov	b,a
	lda	T1
	add	b
	sta	T1			; T1 = 1+RAND(20)+hit
	lda	LVL
	adi	10
	sta	MDX		; MDX free in MTATT: threshold base
	lda	ARMR
	cpi	255
	jz	MTAR
	call	ITABIX
	inx	h
	mov	a,m		; ac
	mov	b,a
	lda	MDX
	add	b
	sta	MDX
MTAR:	lda	RING		; ring of protection: +1 AC
	cpi	255
	jz	MTA0
	call	ITABIX
	mov	a,m		; kind
	cpi	6
	jnz	MTA0
	inx	h
	mov	a,m		; code
	cpi	1
	jnz	MTA0
	lda	MDX
	adi	1
	sta	MDX
MTA0:	lda	MDX
	mov	b,a
	lda	T1
	cmp	b			; attack >= 10+LVL+AC ?
	jc	MTMISS
; hit: damage = 1+RAND(dmg)
	lhld	MTPTR
	lxi	b,5
	dad	b
	mov	a,m			; dmg
	mov	c,a
	mvi	b,0
	call	RANDN
	inr	a
	sta	T1			; T1 = damage
; special==1 (steal)?
	lhld	MTPTR
	lxi	b,7
	dad	b
	mov	a,m			; special
	cpi	1
	jz	MTSTEAL
; apply damage
	lda	T1
	mov	b,a
	lda	HP
	sub	b
	jc	MTDTH
	jz	MTDTH
	sta	HP
; special==2 (drain)?
	lhld	MTPTR
	lxi	b,7
	dad	b
	mov	a,m
	cpi	2
	jnz	MTHITMSG
	lda	STRC
	cpi	1
	jz	MTWEAK
	dcr	a
	sta	STRC
MTWEAK:
	lxi	d,M_WEAKER
	call	SETMSG
	jmp	MT8
MTHITMSG:
	lxi	d,M_THE
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
	lxi	d,M_HITS
	call	APPSTR
	jmp	MT8
MTMISS:
	lxi	d,M_THE
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
	lxi	d,M_MISSES
	call	APPSTR
	jmp	MT8
MTSTEAL:
	xra	a
	sta	GOLDL
	sta	GOLDL+1
	lda	MIDX
	call	MPTR
	inx	h
	mvi	m,0			; monster vanishes
	lxi	d,M_THE
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
	lxi	d,M_STOLE
	call	APPSTR
	jmp	MT8
MTDTH:
	mvi	a,1
	sta	DFLG
	lxi	d,M_YOUDIED
	call	SETMSG
	jmp	MT8

; PATTACK: player attacks monster slot A
PATTACK:
	sta	MIDX
	lxi	b,20
	call	RANDN
	inr	a
	sta	T1			; T1 = 1+RAND(20)
	lda	WPN
	cpi	255
	jz	PAW0
	call	ITABIX
	inx	h
	mov	a,m		; weapon hit bonus
	jmp	PAW1
PAW0:	xra	a
PAW1:	sta	MDX		; MDX free in PATTACK
	lda	LVL
	mov	b,a
	lda	MDX
	add	b
	mov	b,a
	lda	T1
	add	b
	sta	T1			; T1 = 1+RAND(20)+LVL+whit
	lda	MIDX
	call	MPTR
	mov	a,m			; type
	call	MTABIX
	shld	MTPTR
	lhld	MTPTR
	lxi	b,3
	dad	b
	mov	a,m			; arm
	mov	b,a
	lda	T1
	cmp	b
	jc	PMISS
; hit: damage = 1+RAND(STRC/2 + weapon dmg bonus)
	lda	WPN
	cpi	255
	jz	PAD0
	call	ITABIX
	inx	h
	inx	h
	mov	a,m		; weapon dmg bonus
	jmp	PAD1
PAD0:	xra	a
PAD1:	sta	MDX
	lda	RING		; ring of strength: +2 damage
	cpi	255
	jz	PAD2
	call	ITABIX
	mov	a,m		; kind
	cpi	6
	jnz	PAD2
	inx	h
	mov	a,m		; code
	cpi	2
	jnz	PAD2
	lda	MDX
	adi	2
	sta	MDX
PAD2:	lda	STRC
	ana	a
	rar
	mov	b,a
	lda	MDX
	add	b		; A = STRC/2 + wdmg
	mov	c,a
	mvi	b,0
	call	RANDN
	inr	a
	sta	T1			; T1 = damage
	lda	MIDX
	call	MPTR
	inx	h
	lda	T1
	mov	b,a
	mov	a,m			; hp
	sub	b
	jc	PKILL
	jz	PKILL
	mov	m,a			; store remaining hp
	lxi	d,M_YHIT
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
	call	MTURN
	ret
PMISS:
	lxi	d,M_YMISS
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
	call	MTURN
	ret
PKILL:
	lxi	d,M_YKILL
	call	KILLC
	call	MTURN
	ret

; KILLC: shared kill epilogue. DE = message prefix, MIDX = slot.
; Marks the monster dead, adds MTAB exp, levels up at EXPL >= LVL*10.
; The caller calls MTURN afterwards.
KILLC:
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
; exp += MTAB.exp
	lda	MIDX
	call	MPTR
	mov	a,m
	call	MTABIX
	lxi	b,6
	dad	b
	mov	a,m			; exp
	mov	c,a
	mvi	b,0
	lhld	EXPL
	dad	b
	shld	EXPL
; level-up? EXPL >= LVL*10
	lxi	d,10		; threshold = LVL*10 via MUL16 (DE = 10, BC = LVL)
	lda	LVL
	mov	c,a
	mvi	b,0
	call	MUL16		; HL = LVL*10
	mov	b,h
	mov	c,l		; BC = threshold
	lhld	EXPL
	mov	d,h
	mov	e,l		; DE = EXPL
	mov	h,b
	mov	l,c		; HL = threshold
	mov	a,d
	cmp	h
	jc	KNOLEV			; exp < needed
	jnz	KLEV
	mov	a,e
	cmp	l
	jc	KNOLEV
KLEV:	lda	LVL
	inr	a
	sta	LVL
	lda	MAXHP
	adi	2
	sta	MAXHP
	sta	HP
	lxi	d,M_STRONGER
	call	SETMSG
KNOLEV:
	lda	MIDX
	call	MPTR
	inx	h
	mvi	m,0			; monster dead
	ret

; ===========================================================================
; Phase 3: items
; ===========================================================================

; ITPTR: HL = &ITMT[3*A]  (A = floor slot 0..5)
ITPTR:
	mov	e,a
	mvi	d,0
	lxi	h,0
	dad	d
	dad	d
	dad	d
	lxi	d,ITMT
	dad	d
	ret

; TRPTR: HL = &TRAPT[4*A]  (A = trap slot 0..7)
TRPTR:
	mov	e,a
	mvi	d,0
	lxi	h,0
	dad	d
	dad	h
	dad	h
	lxi	d,TRAPT
	dad	d
	ret

; ITABIX: HL = &ITAB[4*A]  (A = item type 0..11)
ITABIX:
	mov	e,a
	mvi	d,0
	lxi	h,0
	dad	d
	dad	h
	dad	h
	lxi	d,ITAB
	dad	d
	ret

; APPINAME: append the name of item type A to MSG
APPINAME:
	mov	e,a
	mvi	d,0
	lxi	h,ITN
	dad	d
	dad	d
	mov	e,m
	inx	h
	mov	d,m
	jmp	APPSTR

; TAKEITM: pick up the floor item at (PX,PY), if any
TAKEITM:
	xra	a
	sta	SCR4
TI1:	lda	SCR4
	cpi	6
	jnc	TIX
	lda	SCR4
	call	ITPTR
	mov	c,m		; type
	inx	h
	mov	a,m		; x
	cpi	255
	jz	TI2
	mov	b,a
	lda	PX
	cmp	b
	jnz	TI2
	inx	h
	mov	a,m		; y
	mov	b,a
	lda	PY
	cmp	b
	jnz	TI2
; item here: find a free pack slot
	xra	a
	sta	SCR3
TI3:	lda	SCR3
	cpi	8
	jnc	TIFULL
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	TIADD
	lda	SCR3
	inr	a
	sta	SCR3
	jmp	TI3
TIADD:	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	m,c		; pack gets the type
	mov	a,c
	sta	BITEM		; keep the type in scratch
	call	ITABIX
	mov	a,m		; kind
	cpi	5
	jnz	TINOW
	lxi	b,5		; wand: charges = 4+RAND(5) in WAUX[slot]
	call	RANDN
	adi	4
	mov	b,a
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,WAUX
	dad	d
	mov	m,b
TINOW:	lda	SCR4
	call	ITPTR
	inx	h
	mvi	m,255		; remove from the floor
	lxi	d,M_FOUNDA
	call	SETMSG
	lda	BITEM
	call	APPINAME
	jmp	TIX
TIFULL:
	lxi	d,M_PACKFULL
	call	SETMSG
	jmp	TIX
TI2:	lda	SCR4
	inr	a
	sta	SCR4
	jmp	TI1
TIX:	ret

; DWIELD: 'w' - wield a weapon (Phase 7 letter selection)
DWIELD:
	mvi	a,255
	sta	BITEM
	xra	a
	sta	BSTAT
	xra	a
	sta	SCR3
DW1:	lda	SCR3
	cpi	8
	jnc	DW2
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DW3
	call	ITABIX
	mov	a,m		; kind
	cpi	1
	jnz	DW3
	inx	h
	inx	h
	mov	a,m		; dmg bonus
	mov	b,a
	lda	BSTAT
	cmp	b		; carry iff BSTAT < bonus
	jnc	DW3
	mov	a,b
	sta	BSTAT
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	sta	BITEM
DW3:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DW1
DW2:	lda	BITEM
	cpi	255
	jnz	DW4I
	lxi	d,M_NOWEAPON
	call	SETMSG
	ret			; no weapon: no turn
DW4I:	mvi	b,1		; Phase 7: letter selection (kind 1)
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	sta	BITEM
DW4:	lda	BITEM
	sta	WPN
	lxi	d,M_WIELD
	call	SETMSG
	lda	BITEM
	call	APPINAME
	call	MTURN
	ret

; DWEAR: 'W' - wear armour (Phase 7 letter selection)
DWEAR:
	mvi	a,255
	sta	BITEM
	xra	a
	sta	BSTAT
	xra	a
	sta	SCR3
DW5:	lda	SCR3
	cpi	8
	jnc	DW6
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DW7
	call	ITABIX
	mov	a,m		; kind
	cpi	2
	jnz	DW7
	inx	h
	mov	a,m		; ac
	mov	b,a
	lda	BSTAT
	cmp	b
	jnc	DW7
	mov	a,b
	sta	BSTAT
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	sta	BITEM
DW7:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DW5
DW6:	lda	BITEM
	cpi	255
	jnz	DW8I
	lxi	d,M_NOARMOUR
	call	SETMSG
	ret			; no armour: no turn
DW8I:	mvi	b,2		; Phase 7: letter selection (kind 2)
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	sta	BITEM
DW8:	lda	BITEM
	sta	ARMR
	lxi	d,M_WEAR
	call	SETMSG
	lda	BITEM
	call	APPINAME
	call	MTURN
	ret

; DQUAFF: 'q' - quaff a potion (Phase 7 letter selection)
DQUAFF:
	xra	a
	sta	SCR3
DQ1:	lda	SCR3
	cpi	8
	jnc	DQNP
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DQ2
	call	ITABIX
	mov	a,m		; kind
	cpi	3
	jz	DQ3
DQ2:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DQ1
DQ3:	mvi	b,3		; Phase 7: letter selection
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m		; type
	sta	BITEM
	call	ITABIX
	inx	h
	mov	a,m		; potion code
	sta	BSTAT
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mvi	m,255		; remove from the pack
	lda	BSTAT
	cpi	2
	jz	DQXH
	cpi	3
	jz	DQST
; code 1: heal 1+RAND(8), clamp to MAXHP
	lxi	b,8
	call	RANDN
	inr	a
	sta	MDX
	lda	HP
	mov	b,a
	lda	MDX
	add	b
	mov	b,a		; B = HP + heal
	lda	MAXHP
	cmp	b		; carry iff MAXHP < HP+heal
	jc	DQH1
	mov	a,b
	sta	HP
	jmp	DQH2
DQH1:	lda	MAXHP
	sta	HP
DQH2:	lxi	d,M_HEAL
	call	SETMSG
	jmp	DQ9
DQXH:	; code 2: extra heal 1+RAND(16), MAXHP+1, clamp
	lxi	b,16
	call	RANDN
	inr	a
	sta	MDX
	lda	MAXHP
	adi	1
	sta	MAXHP
	lda	HP
	mov	b,a
	lda	MDX
	add	b
	mov	b,a
	lda	MAXHP
	cmp	b
	jc	DQX1
	mov	a,b
	sta	HP
	jmp	DQX2
DQX1:	lda	MAXHP
	sta	HP
DQX2:	lxi	d,M_XHEAL
	call	SETMSG
	jmp	DQ9
DQST:	lda	STRC
	adi	1
	sta	STRC
	lxi	d,M_STRONGP
	call	SETMSG
DQ9:	call	MTURN
	ret
DQNP:	lxi	d,M_NOPOTION
	call	SETMSG
	ret

; DINV: 'i' - show the pack; any key dismisses (no turn)
DINV:
	lxi	h,M_CLR
	call	PRS
	lxi	h,M_INVHDR
	call	PRS
	xra	a
	sta	SCR3
IV1:	lda	SCR3
	cpi	8
	jnc	IV9
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	IV2
	push	psw		; save the type
	lda	SCR3
	adi	'a'
	lxi	h,MSG
	mov	m,a		; slot letter
	inx	h
	mvi	m,')'
	inx	h
	mvi	m,' '
	inx	h
	mvi	m,'$'
	pop	psw
	call	APPINAME
	lxi	h,MSG
	call	PRS
	mvi	c,2
	mvi	e,CR
	call	5
	mvi	e,LF
	call	5
IV2:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	IV1
IV9:	call	GETK
	ora	a
	jz	IV9
	ret

; ---------------------------------------------------------------------------
; Phase 7: interactive item selection (Rogue-style: no prompt text,
; the command waits for a pack letter a..h; 'i' lists the pack with
; those letters). GETITEM: B = wanted ITAB kind (255 = any kind).
; Valid = non-empty slot of that kind; other keys ignored; ESC
; cancels. Returns A = slot index, or 255 = cancelled.
; ---------------------------------------------------------------------------
GETITEM:
	mov	a,b
	sta	BITEM		; the kind must survive GETK/BDOS calls
GI1:	call	GETK
	ora	a
	jz	GI1
	cpi	ESC
	jz	GIESC
	cpi	'a'
	jc	GI1		; below 'a': ignore
	cpi	'i'
	jnc	GI1		; above 'h': ignore
	sui	'a'
	sta	SCR4		; candidate slot
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	GI1		; empty slot: ignore
	sta	MDX		; save the type
	lda	BITEM
	cpi	255
	jz	GIOK		; any kind accepted
	mov	b,a		; wanted kind
	lda	MDX
	call	ITABIX
	mov	a,m		; kind
	cmp	b
	jnz	GI1
GIOK:	lda	MDX
	sta	BITEM		; the selected type
	lda	SCR4
	ret
GIESC:	mvi	a,255
	ret

; DNEVER: selection cancelled with ESC: "never mind", no turn.
DNEVER:
	lxi	d,M_NEVER
	call	SETMSG
	ret

; DDROP: 'd' - drop a pack item (letter selection, any kind) onto
; the floor at the player's cell; unequips it if wielded/worn/ringed,
; a dropped wand loses its charges. A turn. Empty pack -> "you have
; nothing to drop" (no turn); no free floor slot -> "there is no room
; to drop that here" (no turn, nothing changes).
DDROP:
	lxi	h,INVT
	mvi	b,8
DDP1:	mov	a,m
	cpi	255
	jnz	DDP2
	inx	h
	dcr	b
	jnz	DDP1
	lxi	d,M_NODROP	; empty pack
	call	SETMSG
	ret
DDP2:	mvi	b,255		; any kind
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	sta	BITEM		; the dropped type
; free floor slot? (ITMT rows are (type,x,y): x at +1)
	xra	a
	sta	SCR4
DDP3:	lda	SCR4
	cpi	6
	jnc	DDPNR
	lda	SCR4
	mov	e,a
	mvi	d,0
	lxi	h,ITMT
	dad	d
	dad	d
	dad	d
	inx	h		; -> x byte
	mov	a,m
	cpi	255
	jz	DDP4		; free
	lda	SCR4
	inr	a
	sta	SCR4
	jmp	DDP3
DDP4:	dcx	h		; back to the type byte (x is at +1!)
	lda	BITEM
	mov	m,a		; type
	inx	h
	lda	PX
	mov	m,a		; x
	inx	h
	lda	PY
	mov	m,a		; y
; remove from the pack
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mvi	m,255
; a dropped wand loses its charges
	lda	BITEM
	call	ITABIX
	mov	a,m
	cpi	5
	jnz	DDP5
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,WAUX
	dad	d
	mvi	m,255
DDP5:	; unequip checks (WPN/ARMR/RING hold types)
	lda	WPN
	mov	b,a
	lda	BITEM
	cmp	b
	jnz	DDP6
	mvi	a,255
	sta	WPN
DDP6:	lda	ARMR
	mov	b,a
	lda	BITEM
	cmp	b
	jnz	DDP7
	mvi	a,255
	sta	ARMR
DDP7:	lda	RING
	mov	b,a
	lda	BITEM
	cmp	b
	jnz	DDP8
	mvi	a,255
	sta	RING
DDP8:	lxi	d,M_DROP
	call	SETMSG
	lda	BITEM
	call	APPINAME
	call	MTURN
	ret
DDPNR:	lxi	d,M_NOROOM
	call	SETMSG
	ret

; DREAD: 'r' - read a scroll (Phase 7 letter selection; no turn if none).
; Code 1: teleport to a random room cell free of a living monster.
; Code 2: freeze all monsters for 3+RAND(3) turns.
DREAD:
	xra	a
	sta	SCR3
DRE1:	lda	SCR3
	cpi	8
	jnc	DRENP
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DRE2
	call	ITABIX
	mov	a,m		; kind
	cpi	4
	jz	DRE3
DRE2:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DRE1
DRE3:	mvi	b,4		; Phase 7: letter selection
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m		; type
	sta	BITEM
	mvi	m,255		; remove from the pack
	call	ITABIX
	inx	h
	mov	a,m		; scroll code
	cpi	2
	jz	DRES
; code 1: teleport to a free random room cell
DRE4:	lda	RNUM
	mov	c,a
	mvi	b,0
	call	RANDN		; A = RAND(RNUM)
	sta	T3
	call	PIR		; X1/Y1 = random cell in room T3
	call	MLOOK		; A = monster slot there, 255 = free
	cpi	255
	jnz	DRE4
	lda	X1
	sta	PX
	lda	Y1
	sta	PY
	lxi	d,M_TELE
	call	SETMSG
	jmp	DRE9
DRES:	; code 2: monsters fall asleep
	lxi	b,3
	call	RANDN
	adi	3
	sta	SLP
	lxi	d,M_SLEEP
	call	SETMSG
DRE9:	call	MTURN
	ret
DRENP:	lxi	d,M_NOSCROLL
	call	SETMSG
	ret

; DZAP: 'z' - zap a wand (Phase 7 letter selection) at the nearest living
; monster (manhattan distance, first slot wins ties; no RNG for target).
; Drain: 1+RAND(8), fire: 2+RAND(16). A fizzle (no target) still
; consumes the turn. An empty wand is removed from the pack.
DZAP:
	xra	a
	sta	SCR3
DZ1:	lda	SCR3
	cpi	8
	jnc	DZNP
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DZ2
	call	ITABIX
	mov	a,m		; kind
	cpi	5
	jz	DZ3
DZ2:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DZ1
DZ3:	mvi	b,5		; Phase 7: letter selection
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m		; type
	sta	BITEM
; nearest living monster: SCR4 = scan slot, T2 = best dist, MIDX = slot
	mvi	a,255
	sta	T2
	sta	MIDX
	xra	a
	sta	SCR4
DZ4:	lda	MNUM
	mov	b,a
	lda	SCR4
	cmp	b
	jnc	DZ5
	lda	SCR4
	call	MPTR
	inx	h
	mov	a,m		; hp
	ora	a
	jz	DZ45
	inx	h
	mov	c,m		; C = mx
	inx	h
	mov	a,m
	mov	b,a		; B = my
	lda	PX
	mov	e,a
	mov	a,c
	sub	e
	jp	DZ43
	mov	a,e
	sub	c
DZ43:	sta	MDX
	lda	PY
	mov	e,a
	mov	a,b
	sub	e
	jp	DZ44
	mov	a,e
	sub	b
DZ44:	mov	b,a		; B = |dy|
	lda	MDX
	add	b		; A = |dx|+|dy|
	mov	b,a
	lda	T2
	cmp	b		; carry iff best < dist
	jc	DZ45
	jz	DZ45		; tie: first slot wins
	mov	a,b
	sta	T2
	lda	SCR4
	sta	MIDX
DZ45:	lda	SCR4
	inr	a
	sta	SCR4
	jmp	DZ4
DZ5:	lda	MIDX
	cpi	255
	jnz	DZ6
	lxi	d,M_FIZZLE
	call	SETMSG
	jmp	DZ9		; no target: turn still consumed
DZ6:	; spend one charge
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,WAUX
	dad	d
	mov	a,m
	dcr	a
	mov	m,a
	; damage by wand code
	lda	BITEM
	call	ITABIX
	inx	h
	mov	a,m		; code
	cpi	2
	jz	DZF
	lxi	b,8
	call	RANDN
	inr	a
	jmp	DZDMG
DZF:	lxi	b,16
	call	RANDN
	adi	2
DZDMG:	mov	c,a		; C = damage
	lda	MIDX
	call	MPTR
	inx	h
	mov	a,m		; hp
	sub	c
	jc	DZKIL
	jz	DZKIL
	mov	m,a
	lxi	d,M_ZHIT
	call	SETMSG
	lda	MIDX
	call	MPTR
	mov	a,m
	call	APPNAME
	jmp	DZ7
DZKIL:	mvi	m,0		; hp = 0 (dead)
	lxi	d,M_ZKILL
	call	KILLC
DZ7:	; empty wand: remove it from the pack
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,WAUX
	dad	d
	mov	a,m
	ora	a
	jnz	DZ9
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mvi	m,255
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,WAUX
	dad	d
	mvi	m,255
DZ9:	call	MTURN
	ret
DZNP:	lxi	d,M_NOWAND
	call	SETMSG
	ret

; DRING: 'p' - put on a ring (Phase 7 letter selection; replaces the worn
; ring; the old one is lost). No turn if none.
DRING:
	xra	a
	sta	SCR3
DRG1:	lda	SCR3
	cpi	8
	jnc	DRGNP
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DRG2
	call	ITABIX
	mov	a,m		; kind
	cpi	6
	jz	DRG3
DRG2:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DRG1
DRG3:	mvi	b,6		; Phase 7: letter selection
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m		; type
	sta	BITEM
	mvi	m,255		; remove from the pack
	sta	RING
	lxi	d,M_PUTON
	call	SETMSG
	lda	BITEM
	call	APPINAME
	call	MTURN
	ret
DRGNP:	lxi	d,M_NORING
	call	SETMSG
	ret

; DEAT: 'e' - eat a food ration (Phase 7 letter selection): HUNG+150 (clamped
; to 255). No turn if none.
DEAT:
	xra	a
	sta	SCR3
DE1:	lda	SCR3
	cpi	8
	jnc	DENP
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mov	a,m
	cpi	255
	jz	DE2
	call	ITABIX
	mov	a,m		; kind
	cpi	7
	jz	DE3
DE2:	lda	SCR3
	inr	a
	sta	SCR3
	jmp	DE1
DE3:	mvi	b,7		; Phase 7: letter selection
	call	GETITEM
	cpi	255
	jz	DNEVER
	sta	SCR3
	lda	SCR3
	mov	e,a
	mvi	d,0
	lxi	h,INVT
	dad	d
	mvi	m,255		; remove from the pack
	lda	HUNG
	adi	150
	jnc	DE4
	mvi	a,255
DE4:	sta	HUNG
	lxi	d,M_EAT
	call	SETMSG
	call	MTURN
	ret
DENP:	lxi	d,M_NOFOOD
	call	SETMSG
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
M_WELC2:	db	"welcome to level ",0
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
M_THE:		db	"the ",0
M_HITS:		db	" hits",0
M_MISSES:	db	" misses",0
M_YHIT:		db	"you hit the ",0
M_YMISS:		db	"you miss the ",0
M_YKILL:		db	"you killed the ",0
M_STRONGER:	db	"you feel stronger now",0
M_WEAKER:		db	"you feel weaker now",0
M_STOLE:		db	" stole your gold",0
M_YOUDIED:	db	"you died",0
M_FOUNDA:	db	"you found a ",0
M_PACKFULL:	db	"your pack is full",0
M_NOWEAPON:	db	"you have no weapon",0
M_NOARMOUR:	db	"you have no armour",0
M_NOPOTION:	db	"you have no potion",0
M_WIELD:	db	"you are wielding the ",0
M_WEAR:	db	"you are wearing the ",0
M_HEAL:		db	"you feel better now",0
M_XHEAL:	db	"you feel much better now",0
M_STRONGP:	db	"you feel strong",0
M_INVHDR:	db	"inventory:",CR,LF,"$"
M_NOSCROLL:	db	"you have no scroll",0
M_NOWAND:	db	"you have no wand",0
M_NORING:	db	"you have no ring",0
M_NOFOOD:	db	"you have no food",0
M_TELE:	db	"you feel a wrenching sensation",0
M_SLEEP:	db	"the monsters fall asleep",0
M_ZHIT:	db	"your wand hits the ",0
M_ZKILL:	db	"you destroyed the ",0
M_FIZZLE:	db	"your wand fizzles",0
M_PUTON:	db	"you put on the ",0
M_EAT:	db	"that tasted delicious",0
M_FAINTE:	db	"you faint from hunger",0
M_STE:	db	" E:",0
M_DART:	db	"a dart hits you",0
M_TRAPDOOR:	db	"you fell through a trap door",0
M_HUNGRY:	db	"you are starting to feel hungry",0
M_WEAK:	db	"you feel weak with hunger",0
M_NOWUP:	db	"there is nothing up there",0
M_WIN:	db	"you escaped with the amulet of yendor",0
M_NEVER:	db	"never mind",0
M_NODROP:	db	"you have nothing to drop",0
M_DROP:	db	"you dropped the ",0
M_NOROOM:	db	"there is no room to drop that here",0
M_SCORE:	db	" score: ",0

; Item table: [kind,a,b,0] x 12; kind 1 weapon (a hit, b dmg bonus),
; 2 armour (a ac), 3 potion (a code: 1 heal, 2 extra heal, 3 strength)
ITAB:	db	1,0,1,0		; mace
	db	1,1,3,0		; long sword
	db	1,2,5,0		; two-handed sword
	db	2,2,0,0		; leather armour
	db	2,3,0,0		; ring mail
	db	2,4,0,0		; scale mail
	db	2,5,0,0		; chain mail
	db	2,6,0,0		; banded mail
	db	2,7,0,0		; plate mail
	db	3,1,0,0		; potion of healing
	db	3,2,0,0		; potion of extra healing
	db	3,3,0,0		; potion of strength
	db	4,1,0,0		; scroll of teleportation
	db	4,2,0,0		; scroll of sleep
	db	5,1,0,0		; wand of drain life
	db	5,2,0,0		; wand of fire bolts
	db	6,1,0,0		; ring of protection
	db	6,2,0,0		; ring of strength
	db	7,1,0,0		; food ration
	db	8,0,0,0		; amulet of yendor (Phase 6, only at depth 26)
ITN:	dw	I_MAC,I_LSW,I_2SW,I_LEA,I_RIN,I_SCA,I_CHA,I_BAN,I_PLA
	dw	I_PHE,I_PXH,I_PST
	dw	I_SCT,I_SCS,I_WDR,I_WFI,I_RPR,I_RST,I_FOO
	dw	I_AMU
I_MAC:	db	"mace",0
I_LSW:	db	"long sword",0
I_2SW:	db	"two-handed sword",0
I_LEA:	db	"leather armour",0
I_RIN:	db	"ring mail",0
I_SCA:	db	"scale mail",0
I_CHA:	db	"chain mail",0
I_BAN:	db	"banded mail",0
I_PLA:	db	"plate mail",0
I_PHE:	db	"potion of healing",0
I_PXH:	db	"potion of extra healing",0
I_PST:	db	"potion of strength",0
I_SCT:	db	"scroll of teleportation",0
I_SCS:	db	"scroll of sleep",0
I_WDR:	db	"wand of drain life",0
I_WFI:	db	"wand of fire bolts",0
I_RPR:	db	"ring of protection",0
I_RST:	db	"ring of strength",0
I_FOO:	db	"food ration",0
I_AMU:	db	"amulet of yendor",0

; Monster table: [dmin,dmax,hp,arm,hit,dmg,exp,special] x 26, types a..z
MTAB:	db	4,7,8,13,1,3,4,0		; a aquator
	db	1,4,2,12,0,2,1,3		; b bat (randwalk)
	db	5,12,10,13,2,5,6,0		; c centaur
	db	22,26,30,18,6,14,40,0	; d dragon
	db	1,3,2,9,0,2,1,0		; e emu
	db	7,13,12,14,2,6,7,0		; f flytrap
	db	16,26,25,17,5,12,22,0	; g griffin
	db	1,5,5,10,1,4,2,0		; h hobgoblin
	db	18,26,24,17,5,11,20,0	; i stalker
	db	1,3,2,8,0,2,1,0		; j jackal
	db	1,3,4,8,0,3,1,0		; k kobold
	db	3,8,3,12,0,1,3,1		; l leprechaun (steal)
	db	4,9,6,13,1,3,4,0		; m mimic
	db	5,10,5,12,1,3,5,1		; n nymph (steal)
	db	1,4,5,9,1,4,2,0		; o orc
	db	10,16,12,14,2,6,8,0	; p phantom
	db	8,14,10,14,2,6,8,0		; q quasit
	db	6,12,8,13,2,5,5,2		; r rattlesnake (drain)
	db	1,6,3,10,0,3,1,0		; s snake
	db	8,16,15,14,3,7,9,0		; t troll
	db	12,20,18,15,3,8,12,0	; u umber hulk
	db	14,22,20,16,4,9,15,0	; v vampire
	db	14,22,14,15,3,7,11,0	; w wraith
	db	16,26,22,16,4,10,18,0	; x xorn
	db	10,18,16,15,3,8,12,0	; y yeti
	db	2,8,8,11,1,5,4,0		; z zombie
W8:	db	0FFh,0,1,0,0FFh,0FFh,1,0FFh,0FFh,1,1,1,0,0FFh,0,1
NTAB:	dw	N_AQU,N_BAT,N_CEN,N_DRA,N_EMU,N_FLY,N_GRI,N_HOB
	dw	N_STA,N_JAC,N_KOB,N_LEP,N_MIM,N_NYM,N_ORC,N_PHA
	dw	N_QUA,N_RAT,N_SNA,N_TRO,N_UMB,N_VAM,N_WRA,N_XOR
	dw	N_YET,N_ZOM
N_AQU:	db	"aquator",0
N_BAT:	db	"bat",0
N_CEN:	db	"centaur",0
N_DRA:	db	"dragon",0
N_EMU:	db	"emu",0
N_FLY:	db	"flytrap",0
N_GRI:	db	"griffin",0
N_HOB:	db	"hobgoblin",0
N_STA:	db	"stalker",0
N_JAC:	db	"jackal",0
N_KOB:	db	"kobold",0
N_LEP:	db	"leprechaun",0
N_MIM:	db	"mimic",0
N_NYM:	db	"nymph",0
N_ORC:	db	"orc",0
N_PHA:	db	"phantom",0
N_QUA:	db	"quasit",0
N_RAT:	db	"rattlesnake",0
N_SNA:	db	"snake",0
N_TRO:	db	"troll",0
N_UMB:	db	"umber hulk",0
N_VAM:	db	"vampire",0
N_WRA:	db	"wraith",0
N_XOR:	db	"xorn",0
N_YET:	db	"yeti",0
N_ZOM:	db	"zombie",0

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