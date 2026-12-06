; ---------------------------------------------------------------------------
; SYNTON 80 - a Forth interpreter for CP/M 2.2
; ---------------------------------------------------------------------------
; An 8080 port of the SYNTON M3 Forth kernel from the synthetic Jupiter Ace
; ROM project (telperion2025/jupiter_ace, MIT, (c) 2026 Andrew Christison).
; Same indirect-threaded design, same dictionary layout, same word set and
; calling convention; hardware words (AT/PLOT/BEEP/INKEY/SAVE/LOAD/CLS) are
; dropped and console I/O goes through the BDOS (CALL 5).
;
; Register model (SYNTON Z80 -> 8080 cells/substitutes)
;   IX    IP     cell  interpretation pointer
;   DE    -      entry to a word: HL = its body address (code field + 2)
;   SP    RSPC   cell  software return stack, grows DOWN from RSTOP
;   SPARE cell  data-stack pointer, grows UP (SYNTON model)
;   STKBOT cell  dictionary / compile pointer (HERE)
;   LATESTC cell newest word's len-field address
;   FLAGSC byte  bit 6 = compiling
;   BASEC cell  numeric base (16-bit: BASE is a normal VARIABLE-style word)
;   CTRLSP cell  control-stack pointer for IF/THEN backpatch (CTRLSTK)
;   PAD    40   word buffer: len byte + 31 chars
;   INPTR/ENDBUF  input scan window
;   TIB is the CP/M DMA buffer at 0080h (BDOS func 10 line input)
; Thread cells hold code-field addresses; mem16(cfa) is DOCOLON for colon
; words or a primitive routine address.
;
; Dictionary layout: [name, last char |80h][2 pad][link][len|40h if
; immediate][code, 2 bytes][body].  LATESTC walks W_ (len-field) addresses;
; search returns cfa = W_+1.  The dictionary data sits at the END of this
; file so DICTEND (initial HERE) is the top of the image and compiled words
; grow into free TPA, never into this code.
;
; Deviations from SYNTON M3 (documented in docs/04-synton80-spec.md):
;   - ." skips one leading space (SYNTON prints it)
;   - NOT is logical 0<->1 (same as 0=)
;   - VARIABLE pops an initial value from the stack (SYNTON behaviour)
;   - bad_word prints "?" + CRLF, clears the compiling flag, CTRLSP and
;     the data stack
;   - number OUTPUT is always signed decimal (input honours BASE)
; [TBD] v1: ROLL FORGET FIND NUMBER <# #S SIGN #> QUIT, +LOOP, signed
; output in the current BASE, hardware words.
; ---------------------------------------------------------------------------

	org	0100h
	jmp	START

; ---------------------------------------------------------------------------
; RAM cells (inside the image; the dictionary grows above DICTEND)
; ---------------------------------------------------------------------------
IP:	ds	2		; interpretation pointer (Z80: IX)
RSPC:	ds	2		; return-stack pointer, grows down from RSTOP
SPARE:	ds	2		; data-stack pointer, grows up
STKBOT:	ds	2		; HERE
LATESTC:	ds	2		; newest word's len-field address
FLAGSC:	ds	1		; bit 6 = compiling
BASEC:	ds	2		; numeric base (16-bit, BASE ! stores a cell)
INPTR:	ds	2		; input scan pointer
ENDBUF:	ds	2		; end of input window
CTRLSP:	ds	2		; control-stack pointer
CODEC:	ds	2		; create_header code save
LENTC:	ds	1		; create_header length save
PNSTART:	ds	1		; print_num "started" flag
T0C:	ds	1		; number/search digit counter
T1C:	ds	1		; number negative flag
T2C:	ds	1		; pdigit count / dotquote count
T3C:	ds	1		; number base copy
PAD:	ds	40		; word buffer: len byte + text
CTRLSTK:	ds	64		; control stack for IF/THEN
RSBOT:	ds	128		; return stack, grows down from RSTOP
RSTOP:
TMPCELL:	ds	6		; EXEC_WORD thread: [cfa][STOP_CF]

; ---------------------------------------------------------------------------
; inner interpreter
; ---------------------------------------------------------------------------
NEXT:	lhld	IP
	mov	e,m
	inx	h
	mov	d,m		; DE = cfa
	inx	h
	shld	IP		; IP += 2
	xchg			; HL = cfa
	mov	c,m
	inx	h
	mov	b,m		; BC = mem16(cfa) = code address
	inx	h		; HL = cfa+2 = body
	push	b
	ret			; jump to the code address

DOCOLON:	push	h		; body on the hardware stack
	lhld	IP
	call	RSPUSH		; push return IP
	pop	h		; HL = body
	shld	IP
	jmp	NEXT

P_EXIT:	call	RSPOP		; HL = return IP
	shld	IP
	jmp	NEXT

P_STOP:	jmp	EXEC_DONE

; ---------------------------------------------------------------------------
; data-stack helpers
; pophl: HL = popped (BC clobbered, DE preserved)
; popde: DE = popped (HL clobbered)
; pushhl: push HL (HL preserved, DE clobbered)
; ---------------------------------------------------------------------------
pophl:	lhld	SPARE
	dcx	h
	mov	b,m
	dcx	h
	mov	c,m
	shld	SPARE
	mov	h,b
	mov	l,c
	ret

popde:	call	pophl
	mov	d,h
	mov	e,l
	ret

pushhl:	xchg			; DE = value
	lhld	SPARE
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	shld	SPARE
	xchg			; HL = value back, DE = new SPARE
	ret

; ---------------------------------------------------------------------------
; software return stack (grows down)
; ---------------------------------------------------------------------------
RSPUSH:	push	h
	lhld	RSPC
	dcx	h
	dcx	h
	shld	RSPC
	pop	d
	mov	m,e
	inx	h
	mov	m,d
	ret

RSPOP:	lhld	RSPC
	mov	e,m
	inx	h
	mov	d,m
	inx	h
	shld	RSPC
	xchg			; HL = value
	ret

; ---------------------------------------------------------------------------
; signed compare: BC < DE ? carry set.  Preserves BC, DE.
; ---------------------------------------------------------------------------
SCMP:	push	h
	push	b
	mov	a,b
	xri	080h
	mov	h,a
	mov	a,c
	mov	l,a
	mov	a,d
	xri	080h
	mov	b,a
	mov	a,e
	mov	c,a
	mov	a,h
	cmp	b
	jnz	scmp1
	mov	a,l
	cmp	c
scmp1:	pop	b
	pop	h
	ret

; HL = HL * DE (low 16 bits)
MUL16:	mov	b,h
	mov	c,l
	lxi	h,0
	mvi	a,16
m16_loop:
	push	psw
	mov	a,e
	ani	1
	jz	m16_skip
	dad	b
m16_skip:
	mov	a,c
	add	a		; SLA C
	mov	c,a
	mov	a,b
	ral
	mov	b,a
	ana	a		; CY = 0
	mov	a,d
	rar
	mov	d,a
	mov	a,e
	rar
	mov	e,a
	pop	psw
	dcr	a
	jnz	m16_loop
	ret

; unsigned divide: HL / DE -> HL quotient, DE remainder
UDIV:	lxi	b,0
	mvi	a,16
ud_loop:
	push	psw
	ana	a		; CY = 0
	mov	a,l
	ral
	mov	l,a
	mov	a,h
	ral
	mov	h,a
	mov	a,c
	ral
	mov	c,a
	mov	a,b
	ral
	mov	b,a		; HL <<= 1, overflow bit into BC
	push	h
	mov	h,b
	mov	l,c
	ana	a		; CY = 0
	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	jc	ud_nosub
	mov	b,a		; high byte of the difference is in A
	mov	c,l
	pop	h
	inr	l
	jmp	ud_next
ud_nosub:
	pop	h
ud_next:
	pop	psw
	dcr	a
	jnz	ud_loop
	mov	d,b
	mov	e,c		; DE = remainder
	ret

; ---------------------------------------------------------------------------
; stack primitives
; ---------------------------------------------------------------------------
P_DUP:	call	pophl
	call	pushhl
	call	pushhl
	jmp	NEXT

P_DROP:	call	pophl
	jmp	NEXT

P_SWAP:	call	popde		; DE = top
	call	pophl		; HL = second (BC = second too)
	push	d
	pop	h		; HL = top
	call	pushhl		; push top first
	mov	h,b
	mov	l,c		; HL = second
	call	pushhl
	jmp	NEXT

P_OVER:	call	popde		; DE = top
	call	pophl		; HL = BC = second
	push	d		; save top
	call	pushhl		; push second back (deep)
	pop	h		; HL = top
	call	pushhl		; push top
	mov	h,b
	mov	l,c		; HL = second
	call	pushhl		; push second (new top)
	jmp	NEXT

P_QDUP:	call	pophl
	mov	a,h
	ora	l
	jz	qd_z
	call	pushhl
	call	pushhl
	jmp	NEXT
qd_z:	call	pushhl
	jmp	NEXT

P_PICK:	call	popde		; DE = n
	lhld	SPARE
	dad	d
	dad	d
	dcx	h
	dcx	h		; addr of value n deep
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	pushhl
	jmp	NEXT

; ---------------------------------------------------------------------------
; arithmetic / logic
; ---------------------------------------------------------------------------
P_ADD:	call	popde
	call	pophl
	dad	d
	call	pushhl
	jmp	NEXT

P_SUB:	call	popde		; DE = top
	call	pophl		; HL = second
	ana	a
	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	mov	h,a
	call	pushhl
	jmp	NEXT

P_MUL:	call	popde
	call	pophl
	call	MUL16
	call	pushhl
	jmp	NEXT

P_NEGATE:	call	pophl
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
	call	pushhl
	jmp	NEXT

P_ABS:	call	pophl
	mov	a,h
	ani	080h
	jz	abs_pos
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
abs_pos:	call	pushhl
	jmp	NEXT

P_MIN:	call	popde		; DE = top
	call	pophl		; BC = second
	call	SCMP		; carry if second < top
	jc	min_a
	xchg			; HL = top
	call	pushhl
	jmp	NEXT
min_a:	call	pushhl		; HL = second
	jmp	NEXT

P_MAX:	call	popde
	call	pophl
	call	SCMP
	jc	max_b		; second < top: keep top
	call	pushhl
	jmp	NEXT
max_b:	xchg
	call	pushhl
	jmp	NEXT

P_SGN:	call	pophl
	mov	a,h
	ora	l
	jnz	sg_nz
	lxi	h,0
	jmp	sg_push
sg_nz:	mov	a,h
	ani	080h
	jz	sg_pos
	lxi	h,0FFFFh
	jmp	sg_push
sg_pos:	lxi	h,1
sg_push:	call	pushhl
	jmp	NEXT

P_1PLUS:	call	pophl
	inx	h
	call	pushhl
	jmp	NEXT

P_1MINUS:	call	pophl
	dcx	h
	call	pushhl
	jmp	NEXT

P_2PLUS:	call	pophl
	inx	h
	inx	h
	call	pushhl
	jmp	NEXT

P_2MINUS:	call	pophl
	dcx	h
	dcx	h
	call	pushhl
	jmp	NEXT

P_EQ:	call	popde
	call	pophl
	mov	a,h
	cmp	d
	jnz	eq_no
	mov	a,l
	cmp	e
	jnz	eq_no
	lxi	h,1
	call	pushhl
	jmp	NEXT
eq_no:	lxi	h,0
	call	pushhl
	jmp	NEXT

P_LT:	call	popde		; DE = top
	call	pophl		; BC = second
	call	SCMP		; carry if second < top
	jnc	lt_no
	lxi	h,1
	call	pushhl
	jmp	NEXT
lt_no:	lxi	h,0
	call	pushhl
	jmp	NEXT

P_GT:	call	popde		; DE = top
	call	pophl		; HL = second
	xchg			; HL = top, DE = second
	mov	b,h
	mov	c,l		; BC = top
	call	SCMP		; carry if top < second, i.e. second > top
	jnc	gt_no
	lxi	h,1
	call	pushhl
	jmp	NEXT
gt_no:	lxi	h,0
	call	pushhl
	jmp	NEXT

P_0EQ:	call	pophl
	mov	a,h
	ora	l
	jnz	zeq_no
	lxi	h,1
	call	pushhl
	jmp	NEXT
zeq_no:	lxi	h,0
	call	pushhl
	jmp	NEXT

P_0LT:	call	pophl
	mov	a,h
	ani	080h
	jz	zlt_no
	lxi	h,1
	call	pushhl
	jmp	NEXT
zlt_no:	lxi	h,0
	call	pushhl
	jmp	NEXT

P_ULT:	call	popde		; DE = top
	call	pophl		; HL = second
	mov	a,h
	cmp	d
	jc	ul_yes
	jnz	ul_no
	mov	a,l
	cmp	e
	jc	ul_yes
ul_no:	lxi	h,0
	call	pushhl
	jmp	NEXT
ul_yes:	lxi	h,1
	call	pushhl
	jmp	NEXT

; NOT: logical 0 <-> 1 (SYNTON 80 deviation: same as 0=)
P_NOT:	call	pophl
	mov	a,h
	ora	l
	jnz	not_no
	lxi	h,1
	call	pushhl
	jmp	NEXT
not_no:	lxi	h,0
	call	pushhl
	jmp	NEXT

P_AND:	call	popde
	call	pophl
	mov	a,h
	ana	d
	mov	h,a
	mov	a,l
	ana	e
	mov	l,a
	call	pushhl
	jmp	NEXT

P_OR:	call	popde
	call	pophl
	mov	a,h
	ora	d
	mov	h,a
	mov	a,l
	ora	e
	mov	l,a
	call	pushhl
	jmp	NEXT

P_XOR:	call	popde
	call	pophl
	mov	a,h
	xra	d
	mov	h,a
	mov	a,l
	xra	e
	mov	l,a
	call	pushhl
	jmp	NEXT

; ---------------------------------------------------------------------------
; divide: /MOD pushes remainder then quotient; / and MOD drop one
; ---------------------------------------------------------------------------
DIVMOD:	call	popde		; DE = divisor
	call	pophl		; HL = dividend
	mov	a,h
	xra	d
	ani	080h
	sta	T0C		; quotient sign
	mov	a,h
	ani	080h
	sta	T1C		; dividend sign
	mov	a,h
	ani	080h
	jz	dm_a_pos
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
dm_a_pos:
	mov	a,d
	ani	080h
	jz	dm_b_pos
	mov	a,e
	cma
	mov	e,a
	mov	a,d
	cma
	mov	d,a
	inx	d
dm_b_pos:
	call	UDIV		; HL = quot, DE = rem
	push	h		; save quotient
	lda	T1C
	ora	a
	jz	dm_rem_pos
	mov	a,e
	cma
	mov	e,a
	mov	a,d
	cma
	mov	d,a
	inx	d
dm_rem_pos:
	pop	h		; HL = quotient
	push	d		; save remainder
	lda	T0C
	ora	a
	jz	dm_quot_pos
	mov	a,l
	cma
	mov	l,a
	mov	a,h
	cma
	mov	h,a
	inx	h
dm_quot_pos:
	pop	d		; DE = remainder
	push	h		; save quotient
	xchg			; HL = remainder
	call	pushhl
	pop	h		; HL = quotient
	call	pushhl
	ret

P_DIVMOD:	call	DIVMOD
	jmp	NEXT

P_MOD:	call	DIVMOD
	call	pophl		; drop quotient
	jmp	NEXT

P_SLASH:	call	DIVMOD
	call	pophl		; HL = quotient
	push	h
	call	pophl		; drop remainder
	pop	h
	call	pushhl
	jmp	NEXT

; ---------------------------------------------------------------------------
; memory
; ---------------------------------------------------------------------------
P_FETCH:	call	popde
	xchg			; HL = addr
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	pushhl
	jmp	NEXT

P_STORE:	call	popde		; DE = addr
	call	pophl		; HL = value
	mov	a,l
	stax	d
	inx	d
	mov	a,h
	stax	d
	jmp	NEXT

P_CFETCH:	call	popde
	xchg			; HL = addr
	mov	e,m
	mvi	d,0
	xchg
	call	pushhl
	jmp	NEXT

P_CSTORE:	call	popde		; DE = addr
	call	pophl		; HL = value
	mov	a,l
	stax	d
	jmp	NEXT

P_HERE:	lhld	STKBOT
	call	pushhl
	jmp	NEXT

P_ALLOT:	call	popde
	lhld	STKBOT
	dad	d
	shld	STKBOT
	call	ADJUST_SPARE
	jmp	NEXT

P_COMMA:	call	popde
	lhld	STKBOT
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	jmp	NEXT

P_CCOMMA:	call	popde
	lhld	STKBOT
	mov	m,e
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	jmp	NEXT

ADJUST_SPARE:
	lhld	STKBOT
	lxi	d,12
	dad	d
	shld	SPARE
	ret

; ---------------------------------------------------------------------------
; output (BDOS 2; preserves HL/DE/B/PSW because BDOS clobbers B)
; ---------------------------------------------------------------------------
emit:	push	h
	push	d
	push	b
	push	psw
	mov	e,a
	mvi	c,2
	call	5
	pop	psw
	pop	b
	pop	d
	pop	h
	ret

crlf:	mvi	a,13
	call	emit
	mvi	a,10
	call	emit
	ret

P_EMIT:	call	popde
	mov	a,e
	call	emit
	jmp	NEXT

P_CR:	call	crlf
	jmp	NEXT

P_SPACE:	mvi	a,32
	call	emit
	jmp	NEXT

P_SPACES:	call	popde
sp_loop:
	mov	a,d
	ora	e
	jz	sp_done
	mvi	a,32
	call	emit
	dcx	d
	jmp	sp_loop
sp_done:
	jmp	NEXT

P_TYPE:	call	popde		; DE = length
	call	pophl		; HL = address
pt_loop:
	mov	a,d
	ora	e
	jz	pt_done
	mov	a,m
	call	emit
	inx	h
	dcx	d
	jmp	pt_loop
pt_done:
	jmp	NEXT

P_DOT:	call	popde
	call	print_num
	mvi	a,32
	call	emit
	jmp	NEXT

; print DE as signed decimal
print_num:
	xra	a
	sta	PNSTART
	mov	a,d
	ani	080h
	jz	pn_1
	mvi	a,'-'
	call	emit
	mov	a,d
	cma
	mov	d,a
	mov	a,e
	cma
	mov	e,a
	inx	d
pn_1:	lxi	b,10000
	call	pdigit
	lxi	b,1000
	call	pdigit
	lxi	b,100
	call	pdigit
	lxi	b,10
	call	pdigit
	lxi	b,1
	call	pdigit
	ret

pdigit:	mvi	a,0
	sta	T2C
pd_l:	mov	h,d
	mov	l,e
	mov	a,l
	sub	c
	mov	l,a
	mov	a,h
	sbb	b
	jc	pd_less
	mov	d,a		; high byte of the difference is in A
	mov	e,l
	lda	T2C
	inr	a
	sta	T2C
	jmp	pd_l
pd_less:
	lda	T2C
	ora	a
	jnz	pd_show
	lda	PNSTART
	ora	a
	jnz	pd_show
	mov	a,b
	ora	c
	cpi	1
	jnz	pd_ret
pd_show:
	mvi	a,1
	sta	PNSTART
	lda	T2C
	adi	'0'
	call	emit
pd_ret:	ret

; ---------------------------------------------------------------------------
; return stack / loops
; ---------------------------------------------------------------------------
P_TOR:	call	pophl
	call	RSPUSH
	jmp	NEXT

P_FROMR:	call	RSPOP
	call	pushhl
	jmp	NEXT

P_I:	lhld	RSPC
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	pushhl
	jmp	NEXT

P_J:	lhld	RSPC
	inx	h
	inx	h
	inx	h
	inx	h
	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	pushhl
	jmp	NEXT

; DO frame on the return stack: index at [RSPC], limit at [RSPC+2]
P_DO:	call	pophl		; HL = index (top)
	xchg			; DE = index
	call	pophl		; HL = limit
	push	d		; save index
	push	h		; save limit
	mov	a,l
	cmp	e
	jnz	pd_go
	mov	a,h
	cmp	d
	jnz	pd_go
	pop	h		; index == limit: run zero times
	pop	h
	lhld	IP
	mov	e,m
	inx	h
	mov	d,m
	inx	h
	dad	d
	shld	IP		; skip the loop body + offset cell
	jmp	NEXT
pd_go:	pop	h		; HL = limit
	call	RSPUSH
	pop	d		; DE = index
	mov	h,d
	mov	l,e
	call	RSPUSH
	lhld	IP
	inx	h
	inx	h
	shld	IP		; skip the offset cell
	jmp	NEXT

P_LOOP:	lhld	RSPC
	mov	e,m
	inx	h
	mov	d,m		; DE = index
	inx	d
	inx	h
	mov	a,m		; limit low at [RSPC+2]
	cmp	e
	jnz	pl_cont
	inx	h
	mov	a,m		; limit high
	cmp	d
	jnz	pl_cont
	lhld	RSPC		; done: pop the frame
	inx	h
	inx	h
	inx	h
	inx	h
	shld	RSPC
	lhld	IP
	inx	h
	inx	h
	shld	IP		; skip the offset cell
	jmp	NEXT
pl_cont:
	lhld	RSPC
	mov	m,e
	inx	h
	mov	m,d		; store new index
	lhld	IP
	mov	e,m
	inx	h
	mov	d,m
	inx	h
	shld	IP
	xchg
	dad	d
	shld	IP		; take the branch
	jmp	NEXT

; ---------------------------------------------------------------------------
; literals / branches
; ---------------------------------------------------------------------------
P_LIT:	lhld	IP
	mov	e,m
	inx	h
	mov	d,m
	inx	h
	shld	IP
	xchg			; HL = literal value
	call	pushhl
	jmp	NEXT

P_BRANCH:	lhld	IP
	mov	e,m
	inx	h
	mov	d,m
	inx	h
	shld	IP
	xchg
	dad	d
	shld	IP
	jmp	NEXT

P_QBRANCH:	call	popde
	mov	a,d
	ora	e
	jz	P_BRANCH
	lhld	IP
	inx	h
	inx	h
	shld	IP
	jmp	NEXT

; ---------------------------------------------------------------------------
; string output: body = count byte + text
; ---------------------------------------------------------------------------
P_DOTQ:	lhld	IP		; count byte is at IP in the thread
	mov	b,m
	inx	h
dq2_loop:
	mov	a,b
	ora	a
	jz	dq2_done
	mov	a,m
	call	emit
	inx	h
	dcr	b
	jmp	dq2_loop
dq2_done:
	shld	IP
	jmp	NEXT

; ---------------------------------------------------------------------------
; body-address / constant words
; ---------------------------------------------------------------------------
P_DOBODY:	call	pushhl		; HL = body address
	jmp	NEXT

P_DOCONST:	mov	e,m
	inx	h
	mov	d,m
	xchg
	call	pushhl
	jmp	NEXT

P_BASE:	lxi	h,BASEC
	call	pushhl
	jmp	NEXT

P_KEY:	push	b
	mvi	c,1
	call	5
	mov	e,a
	mvi	d,0
	pop	b
	xchg
	call	pushhl
	jmp	NEXT

P_BYE:	jmp	0000h		; warm boot back to the CCP

; ---------------------------------------------------------------------------
; WORD / SEARCH / NUMBER
; ---------------------------------------------------------------------------
; CPEND: Z if HL == BC
CPEND:	mov	a,h
	cmp	b
	rnz
	mov	a,l
	cmp	c
	ret

; WORD: DE = PAD (len byte + text) or DE = 0
word:	lda	ENDBUF
	mov	c,a
	lda	ENDBUF+1
	mov	b,a
	lhld	INPTR
w_skip:	call	CPEND
	jz	w_none
	mov	a,m
	cpi	32
	jnz	w_start
	inx	h
	jmp	w_skip
w_none:	shld	INPTR
	lxi	d,0
	ret
w_start:
	shld	INPTR
	lxi	d,PAD
	xra	a
	stax	d
	inx	d
w_copy:	call	CPEND
	jz	w_done
	mov	a,m
	cpi	32
	jz	w_done
	stax	d
	inx	d
	inx	h
	lda	PAD
	inr	a
	sta	PAD
	jmp	w_copy
w_done:	shld	INPTR
	lxi	d,PAD
	ret

; SEARCH: DE = PAD -> DE = cfa or 0
search:	lda	PAD
	sta	T0C
	ora	a
	jnz	s_go
	lxi	d,0
	ret
s_go:	lhld	LATESTC
s_loop:	mov	a,h
	ora	l
	jz	s_none
	mov	a,m
	ani	03Fh
	mov	b,a		; entry len
	lda	T0C
	cmp	b
	jnz	s_next
	push	h		; W_
	lda	T0C
	mov	e,a
	mvi	d,0
	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	mov	h,a
	dcx	h
	dcx	h
	dcx	h
	dcx	h		; HL = name start
	lxi	d,PAD+1
s_cmp:	mov	a,m
	ani	07Fh
	mov	c,a
	ldax	d
	cmp	c
	jnz	s_mism
	inx	d
	inx	h
	dcr	b
	jnz	s_cmp
	pop	h		; W_
	inx	h
	xchg			; DE = cfa
	ret
s_mism:	pop	h
s_next:	dcx	h
	dcx	h
	mov	e,m
	inx	h
	mov	d,m
	xchg
	jmp	s_loop
s_none:	lxi	d,0
	ret

; NUMBER: DE = PAD -> A=1, DE=value | A=0
number:	lda	PAD
	sta	T0C
	ora	a
	jz	num_fail
	inx	d
	lxi	h,0
	xra	a
	sta	T1C
	ldax	d
	cpi	'-'
	jnz	num_start
	mvi	a,1
	sta	T1C
	inx	d
	lda	T0C
	dcr	a
	sta	T0C
	ora	a
	jz	num_fail
num_start:
	lda	BASEC
	sta	T3C
num_loop:
	ldax	d
	sui	'0'
	cpi	10
	jc	num_dig
	ldax	d
	sui	'A'
	cpi	26
	jnc	num_fail
	adi	10
num_dig:
	sta	T2C
	lda	T3C
	mov	b,a
	lda	T2C
	cmp	b
	jnc	num_fail
	push	d
	mvi	d,0
	lda	T3C
	mov	e,a
	call	MUL16
	pop	d
	lda	T2C
	mov	c,a
	mvi	b,0
	dad	b
	inx	d
	lda	T0C
	dcr	a
	sta	T0C
	jnz	num_loop
	lda	T1C
	ora	a
	jz	num_ok
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
num_ok:	mov	d,h
	mov	e,l
	mvi	a,1
	ret
num_fail:
	xra	a
	lxi	d,0
	ret

; ---------------------------------------------------------------------------
; interpreter
; ---------------------------------------------------------------------------
interpret:
	call	word
	mov	a,d
	ora	e
	rz			; line done
	call	search
	mov	a,d
	ora	e
	jz	not_found
	lda	FLAGSC
	ani	040h
	jz	do_exec
	dcx	d
	ldax	d
	inx	d
	ani	040h
	jnz	do_exec		; immediate: execute
	call	compile_cell
	jmp	interpret
do_exec:	jmp	EXEC_WORD
EXEC_DONE:
	jmp	interpret
not_found:
	lxi	d,PAD
	call	number
	ora	a
	jz	bad_word
	lda	FLAGSC
	ani	040h
	jz	push_num
	call	compile_lit
	jmp	interpret
push_num:
	xchg
	call	pushhl
	jmp	interpret
bad_word:
	mvi	a,'?'
	call	emit
	call	crlf
	xra	a
	sta	FLAGSC		; abort any definition
	lxi	h,CTRLSTK
	shld	CTRLSP
	lhld	STKBOT
	call	ADJUST_SPARE
	ret

; DE = cfa; run it, land at EXEC_DONE
EXEC_WORD:
	xchg			; HL = cfa
	shld	TMPCELL
	lxi	h,STOP_CF
	shld	TMPCELL+2
	lxi	h,TMPCELL
	shld	IP
	jmp	NEXT
STOP_CF:	dw	P_STOP

; ---------------------------------------------------------------------------
; compiler support
; ---------------------------------------------------------------------------
compile_cell:
	lhld	STKBOT
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	ret

compile_lit:
	push	d
	lxi	d,H_LIT
	call	compile_cell
	pop	d
	call	compile_cell
	ret

cpush:	push	h
	lhld	CTRLSP
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	shld	CTRLSP
	pop	h
	ret			; push DE, preserve HL

cpop:	push	h
	lhld	CTRLSP
	dcx	h
	mov	d,m
	dcx	h
	mov	e,m
	shld	CTRLSP
	pop	h
	ret			; DE = popped, preserve HL

; BC = offset cell address, DE = branch target
patch:	push	d
	inx	b
	inx	b		; BC = offset cell + 2
	mov	h,b
	mov	l,c
	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	mov	h,a		; HL = -(offset value)
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h		; HL = offset value
	pop	d
	dcx	b
	dcx	b
	mov	a,l
	stax	b
	inx	b
	mov	a,h
	stax	b
	ret

; ---------------------------------------------------------------------------
; defining words
; ---------------------------------------------------------------------------
C_COLON:	call	word
	mov	a,d
	ora	e
	jz	c_colon_done
	lxi	d,DOCOLON
	call	create_header
	shld	STKBOT
	call	ADJUST_SPARE
	lda	FLAGSC
	ori	040h
	sta	FLAGSC
c_colon_done:
	jmp	NEXT

C_SEMI:	lxi	d,H_EXIT
	call	compile_cell
	xra	a
	sta	FLAGSC
	mvi	a,'O'
	call	emit
	mvi	a,'K'
	call	emit
	call	crlf
	jmp	NEXT

C_IF:	lxi	d,H_QBRANCH
	call	compile_cell
	lhld	STKBOT
	mov	d,h
	mov	e,l		; DE = offset slot
	call	cpush
	inx	h
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	jmp	NEXT

C_THEN:	call	cpop		; DE = offset slot
	mov	b,d
	mov	c,e		; BC = offset slot
	lhld	STKBOT
	xchg			; DE = target
	call	patch
	jmp	NEXT

C_ELSE:	lxi	d,H_BRANCH
	call	compile_cell
	lhld	STKBOT
	push	h		; save the ELSE offset slot
	inx	h
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	call	cpop		; DE = IF's slot
	mov	b,d
	mov	c,e		; BC = IF's slot
	pop	h		; HL = ELSE's slot
	inx	h
	inx	h
	xchg			; DE = ELSE slot + 2 (THEN target)
	call	patch
	lhld	STKBOT
	dcx	h
	dcx	h
	mov	d,h
	mov	e,l
	call	cpush		; THEN will patch the ELSE slot
	jmp	NEXT

C_BEGIN:	lhld	STKBOT
	mov	d,h
	mov	e,l
	call	cpush
	jmp	NEXT

C_UNTIL:	lxi	d,H_QBRANCH
	call	compile_cell
	lhld	STKBOT
	mov	b,h
	mov	c,l		; BC = offset slot
	call	cpop		; DE = begin address (target)
	call	patch
	lhld	STKBOT
	inx	h
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	jmp	NEXT

C_DO:	lxi	d,H_DO
	call	compile_cell
	lhld	STKBOT
	mov	d,h
	mov	e,l
	call	cpush		; loop offset slot
	inx	h
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	lhld	STKBOT
	mov	d,h
	mov	e,l
	call	cpush		; loop-back target
	jmp	NEXT

C_LOOP:	lxi	d,H_LOOP
	call	compile_cell
	lhld	STKBOT
	mov	b,h
	mov	c,l		; BC = offset slot
	call	cpop		; DE = loop-back target
	call	patch
	lhld	STKBOT
	inx	h
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
	call	cpop		; DE = DO's offset slot
	mov	b,d
	mov	c,e
	lhld	STKBOT
	xchg			; DE = target after LOOP
	call	patch
	jmp	NEXT

C_LPAREN:	lhld	INPTR
	lda	ENDBUF
	mov	c,a
	lda	ENDBUF+1
	mov	b,a
lp_loop:
	call	CPEND
	jz	lp_done
	mov	a,m
	inx	h
	cpi	')'
	jnz	lp_loop
lp_done:
	shld	INPTR
	jmp	NEXT

C_DOTQ:	lxi	d,DOTQ_CF
	call	compile_cell
	lhld	STKBOT
	mvi	m,0		; count placeholder at STKBOT
	; skip one leading space (SYNTON 80 deviation)
	lhld	INPTR
	mov	a,m
	cpi	32
	jnz	dq_s
	inx	h
	shld	INPTR
dq_s:	lhld	STKBOT
	inx	h
	xchg			; DE = text start (STKBOT+1)
	lhld	INPTR
	lda	ENDBUF
	mov	c,a
	lda	ENDBUF+1
	mov	b,a		; BC = ENDBUF
	xra	a
	sta	T2C
dq_loop:
	call	CPEND
	jz	dq_done
	mov	a,m
	cpi	'"'
	jz	dq_quote
	stax	d
	inx	d
	inx	h
	lda	T2C
	inr	a
	sta	T2C
	jmp	dq_loop
dq_quote:
	inx	h		; consume the closing quote
dq_done:
	shld	INPTR
	lhld	STKBOT
	lda	T2C
	mov	m,a		; count byte
	inx	h
	mov	e,a
	mvi	d,0
	dad	d
	shld	STKBOT		; HERE = count cell + 1 + count
	call	ADJUST_SPARE
	jmp	NEXT

; create a header; DE = code address; returns HL = body address
create_header:
	mov	a,e
	sta	CODEC
	mov	a,d
	sta	CODEC+1
	lhld	STKBOT
	lda	PAD
	sta	LENTC
	mov	b,a
	lxi	d,PAD+1
ch_copy:
	ldax	d
	inx	d
	dcr	b
	jz	ch_last
	mov	m,a
	inx	h
	jmp	ch_copy
ch_last:
	ori	080h
	mov	m,a		; last name char | 80h
	inx	h
	mvi	m,0
	inx	h
	mvi	m,0
	inx	h		; 2 pad bytes
	push	h		; save pointer
	lhld	LATESTC
	mov	b,h
	mov	c,l
	pop	h
	mov	m,c		; link low
	inx	h
	mov	m,b		; link high
	inx	h
	lda	LENTC
	mov	m,a		; len | flags
	inx	h
	lda	CODEC
	mov	m,a
	inx	h
	lda	CODEC+1
	mov	m,a		; code field
	inx	h
	dcx	h
	dcx	h
	dcx	h
	shld	LATESTC		; new newest = len-field address
	inx	h
	inx	h
	inx	h
	ret			; HL = body (W_ + 3)

; SYNTON VARIABLE pops an initial value from the stack
C_VARIABLE:
	call	word
	mov	a,d
	ora	e
	jz	c_var_done
	call	popde		; DE = initial value
	push	d		; save it
	lxi	d,P_DOBODY
	call	create_header	; HL = body
	pop	d		; DE = value
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
c_var_done:
	jmp	NEXT

C_CONSTANT:
	call	word
	mov	a,d
	ora	e
	jz	c_const_done
	call	popde		; DE = initial value
	push	d
	lxi	d,P_DOCONST
	call	create_header	; HL = body
	pop	d		; DE = value
	mov	m,e
	inx	h
	mov	m,d
	inx	h
	shld	STKBOT
	call	ADJUST_SPARE
c_const_done:
	jmp	NEXT

C_CREATE:
	call	word
	mov	a,d
	ora	e
	jz	c_create_done
	lxi	d,P_DOBODY
	call	create_header
	shld	STKBOT
	call	ADJUST_SPARE
c_create_done:
	jmp	NEXT

; ---------------------------------------------------------------------------
; cold start and outer loop (BDOS console line input at the 0080h DMA)
; ---------------------------------------------------------------------------
START:	lxi	sp,0DE00h	; TPA-top hardware stack
	lxi	h,DICTEND
	shld	STKBOT
	call	ADJUST_SPARE
	lxi	h,RSTOP
	shld	RSPC
	lxi	h,CTRLSTK
	shld	CTRLSP
	xra	a
	sta	FLAGSC
	sta	PNSTART
	mvi	a,10
	sta	BASEC
	xra	a
	sta	BASEC+1
	lxi	h,W_BYE
	shld	LATESTC
	mvi	a,80		; TIB max length (decimal 80)
	sta	0080h
	; banner
	lxi	d,MSG_BANNER
	mvi	b,18
banner_l:
	ldax	d
	call	emit
	inx	d
	dcr	b
	jnz	banner_l
	call	crlf
FORTH:	mvi	c,10		; buffered console line input
	lxi	d,0080h
	call	5
	lda	0081h		; length
	mov	e,a
	mvi	d,0
	lxi	h,0082h
	dad	d
	shld	ENDBUF
	lxi	h,0082h
	shld	INPTR
	call	interpret
	jmp	FORTH

MSG_BANNER:
	db	"SYNTON 80 CP/M 2.2"

; ---------------------------------------------------------------------------
; hidden code-field cells used by the compiler (threads hold their
; addresses; NEXT dispatches through mem16)
; ---------------------------------------------------------------------------
H_LIT:	dw	P_LIT
H_BRANCH:	dw	P_BRANCH
H_QBRANCH:	dw	P_QBRANCH
H_EXIT:	dw	P_EXIT
H_DO:	dw	P_DO
H_LOOP:	dw	P_LOOP
DOTQ_CF:	dw	P_DOTQ
DOCOLON_CF:	dw	DOCOLON

; ---------------------------------------------------------------------------
; dictionary.  Layout per entry (oldest first; BYE is newest, so LATESTC
; starts at W_BYE):
;   db  name, last char |80h
;   dw  0               (2 pad bytes)
;   dw  previous W_     (link; 0 for the first entry)
; W_name: db len | 40h if immediate
;   dw  code address
; ---------------------------------------------------------------------------
; DUP
	db	'D','U',0D0h
	dw	0
	dw	0
W_DUP:	db	3
	dw	P_DUP
; DROP
	db	'D','R','O',0D0h
	dw	0
	dw	W_DUP
W_DROP:	db	4
	dw	P_DROP
; SWAP
	db	'S','W','A',0D0h
	dw	0
	dw	W_DROP
W_SWAP:	db	4
	dw	P_SWAP
; OVER
	db	'O','V','E',0D2h
	dw	0
	dw	W_SWAP
W_OVER:	db	4
	dw	P_OVER
; ?DUP
	db	'?','D','U',0D0h
	dw	0
	dw	W_OVER
W_QDUP:	db	4
	dw	P_QDUP
; PICK
	db	'P','I','C',0CBh
	dw	0
	dw	W_QDUP
W_PICK:	db	4
	dw	P_PICK
; +
	db	'+',0ABh
	dw	0
	dw	W_PICK
W_PLUS:	db	1
	dw	P_ADD
; -
	db	'-',0ADh
	dw	0
	dw	W_PLUS
W_MINUS:	db	1
	dw	P_SUB
; *
	db	'*',0AAh
	dw	0
	dw	W_MINUS
W_STAR:	db	1
	dw	P_MUL
; /MOD
	db	'/','M','O',0C4h
	dw	0
	dw	W_STAR
W_SLASHMOD:	db	4
	dw	P_DIVMOD
; /
	db	'/',0AFh
	dw	0
	dw	W_SLASHMOD
W_SLASH:	db	1
	dw	P_SLASH
; MOD
	db	'M','O',0C4h
	dw	0
	dw	W_SLASH
W_MOD:	db	3
	dw	P_MOD
; NEGATE
	db	'N','E','G','A','T',0C5h
	dw	0
	dw	W_MOD
W_NEGATE:	db	6
	dw	P_NEGATE
; ABS
	db	'A','B',0D3h
	dw	0
	dw	W_NEGATE
W_ABS:	db	3
	dw	P_ABS
; MIN
	db	'M','I',0CEh
	dw	0
	dw	W_ABS
W_MIN:	db	3
	dw	P_MIN
; MAX
	db	'M','A',0D8h
	dw	0
	dw	W_MIN
W_MAX:	db	3
	dw	P_MAX
; SGN
	db	'S','G',0CEh
	dw	0
	dw	W_MAX
W_SGN:	db	3
	dw	P_SGN
; 1+
	db	'1',0ABh
	dw	0
	dw	W_SGN
W_1PLUS:	db	2
	dw	P_1PLUS
; 1-
	db	'1',0ADh
	dw	0
	dw	W_1PLUS
W_1MINUS:	db	2
	dw	P_1MINUS
; 2+
	db	'2',0ABh
	dw	0
	dw	W_1MINUS
W_2PLUS:	db	2
	dw	P_2PLUS
; 2-
	db	'2',0ADh
	dw	0
	dw	W_2PLUS
W_2MINUS:	db	2
	dw	P_2MINUS
; =
	db	'=',0BDh
	dw	0
	dw	W_2MINUS
W_EQ:	db	1
	dw	P_EQ
; <
	db	'<',0BCh
	dw	0
	dw	W_EQ
W_LT:	db	1
	dw	P_LT
; >
	db	'>',0BEh
	dw	0
	dw	W_LT
W_GT:	db	1
	dw	P_GT
; 0=
	db	'0',0BDh
	dw	0
	dw	W_GT
W_0EQ:	db	2
	dw	P_0EQ
; 0<
	db	'0',0BCh
	dw	0
	dw	W_0EQ
W_0LT:	db	2
	dw	P_0LT
; U<
	db	'U',0BCh
	dw	0
	dw	W_0LT
W_ULT:	db	2
	dw	P_ULT
; NOT
	db	'N','O',0D4h
	dw	0
	dw	W_ULT
W_NOT:	db	3
	dw	P_NOT
; AND
	db	'A','N',0C4h
	dw	0
	dw	W_NOT
W_AND:	db	3
	dw	P_AND
; OR
	db	'O',0D2h
	dw	0
	dw	W_AND
W_OR:	db	2
	dw	P_OR
; XOR
	db	'X','O',0D2h
	dw	0
	dw	W_OR
W_XOR:	db	3
	dw	P_XOR
; @
	db	0C0h
	dw	0
	dw	W_XOR
W_FETCH:	db	1
	dw	P_FETCH
; !
	db	0A1h
	dw	0
	dw	W_FETCH
W_STORE:	db	1
	dw	P_STORE
; C@
	db	'C',0C0h
	dw	0
	dw	W_STORE
W_CFETCH:	db	2
	dw	P_CFETCH
; C!
	db	'C',0A1h
	dw	0
	dw	W_CFETCH
W_CSTORE:	db	2
	dw	P_CSTORE
; HERE
	db	'H','E','R',0C5h
	dw	0
	dw	W_CSTORE
W_HERE:	db	4
	dw	P_HERE
; ,
	db	0ACh
	dw	0
	dw	W_HERE
W_COMMA:	db	1
	dw	P_COMMA
; C,
	db	'C',0ACh
	dw	0
	dw	W_COMMA
W_CCOMMA:	db	2
	dw	P_CCOMMA
; ALLOT
	db	'A','L','L','O','T',0D4h
	dw	0
	dw	W_CCOMMA
W_ALLOT:	db	5
	dw	P_ALLOT
; >R
	db	'>',0D2h
	dw	0
	dw	W_ALLOT
W_TOR:	db	2
	dw	P_TOR
; R>
	db	'R',0BEh
	dw	0
	dw	W_TOR
W_FROMR:	db	2
	dw	P_FROMR
; I
	db	0C9h
	dw	0
	dw	W_FROMR
W_I:	db	1
	dw	P_I
; J
	db	0CAh
	dw	0
	dw	W_I
W_J:	db	1
	dw	P_J
; EMIT
	db	'E','M','I',0D4h
	dw	0
	dw	W_J
W_EMIT:	db	4
	dw	P_EMIT
; KEY
	db	'K','E',0D9h
	dw	0
	dw	W_EMIT
W_KEY:	db	3
	dw	P_KEY
; CR
	db	'C',0D2h
	dw	0
	dw	W_KEY
W_CR:	db	2
	dw	P_CR
; SPACE
	db	'S','P','A','C',0C5h
	dw	0
	dw	W_CR
W_SPACE:	db	5
	dw	P_SPACE
; SPACES
	db	'S','P','A','C','E',0D3h
	dw	0
	dw	W_SPACE
W_SPACES:	db	6
	dw	P_SPACES
; .
	db	0AEh
	dw	0
	dw	W_SPACES
W_DOT:	db	1
	dw	P_DOT
; TYPE
	db	'T','Y','P',0C5h
	dw	0
	dw	W_DOT
W_TYPE:	db	4
	dw	P_TYPE
; BASE
	db	'B','A','S',0C5h
	dw	0
	dw	W_TYPE
W_BASE:	db	4
	dw	P_BASE
; :  (immediate)
	db	':',0BAh
	dw	0
	dw	W_BASE
W_COLON:	db	041h
	dw	C_COLON
; ;  (immediate)
	db	';',0BBh
	dw	0
	dw	W_COLON
W_SEMI:	db	041h
	dw	C_SEMI
; IF  (immediate)
	db	'I',0C6h
	dw	0
	dw	W_SEMI
W_IF:	db	042h
	dw	C_IF
; ELSE  (immediate)
	db	'E','L','S',0C5h
	dw	0
	dw	W_IF
W_ELSE:	db	044h
	dw	C_ELSE
; THEN  (immediate)
	db	'T','H','E',0CEh
	dw	0
	dw	W_ELSE
W_THEN:	db	044h
	dw	C_THEN
; BEGIN  (immediate)
	db	'B','E','G','I',0CEh
	dw	0
	dw	W_THEN
W_BEGIN:	db	045h
	dw	C_BEGIN
; UNTIL  (immediate)
	db	'U','N','T','I',0CCh
	dw	0
	dw	W_BEGIN
W_UNTIL:	db	045h
	dw	C_UNTIL
; DO  (immediate)
	db	'D',0CFh
	dw	0
	dw	W_UNTIL
W_DO:	db	042h
	dw	C_DO
; LOOP  (immediate)
	db	'L','O','O',0D0h
	dw	0
	dw	W_DO
W_LOOP:	db	044h
	dw	C_LOOP
; (  (immediate)
	db	'(',0A8h
	dw	0
	dw	W_LOOP
W_LPAREN:	db	041h
	dw	C_LPAREN
; ."  (immediate)
	db	'.',0A2h
	dw	0
	dw	W_LPAREN
W_DOTQ:	db	042h
	dw	C_DOTQ
; VARIABLE  (immediate)
	db	'V','A','R','I','A','B','L',0C5h
	dw	0
	dw	W_DOTQ
W_VARIABLE:	db	048h
	dw	C_VARIABLE
; CONSTANT  (immediate)
	db	'C','O','N','S','T','A','N',0D4h
	dw	0
	dw	W_VARIABLE
W_CONSTANT:	db	048h
	dw	C_CONSTANT
; CREATE  (immediate)
	db	'C','R','E','A','T',0C5h
	dw	0
	dw	W_CONSTANT
W_CREATE:	db	046h
	dw	C_CREATE
; BYE
	db	'B','Y',0C5h
	dw	0
	dw	W_CREATE
W_BYE:	db	3
	dw	P_BYE

DICTEND:

	end