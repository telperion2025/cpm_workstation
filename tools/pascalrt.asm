; ---------------------------------------------------------------------------
; pascalrt.asm - runtime blob stamped into every PAS80.COM-generated program.
;
; Assembled by tools/pascalgen.py at origin 0103h (image offset 3, right
; after the 3-byte `jmp _start` at 0100h). The blob is copied verbatim
; into the output image, so everything below must be position-independent
; within the 0103h..02FFh window (no calls outside).
;
; ABI (generated code):
;   write char:   c word-stored into RT_PUTCHAR_I, then `call RT_PUTCHAR`
;   write string: s word-stored into RT_PUTS_S,    then `call RT_PUTS`
;   write int:    n word-stored into RT_PRINTNUM_I, then `call RT_PRINTNUM`
;   read:         `call RT_GETCHAR`, returns char in HL (0x1A on EOF)
;   exit:         `call RT_EXIT` (warm boot back to CCP)
;   binary ops:   lhs in DE, rhs in HL, result in HL:
;     RT_MUL  DE*HL   RT_DIV  DE/HL   RT_MOD  DE%HL
;     RT_LT/LE/GT/GE: SIGNED 16-bit (Pascal semantics, unlike cc80)
;     RT_EQ/NE
;
; Part of CPM_Workstation. MIT licence.
; ---------------------------------------------------------------------------

; ---- indirect arg cells (word stores from generated code) ----------------
RT_PUTCHAR_I:	dw	RT_PUTCHAR
RT_PUTS_S:	dw	RT_PUTS
RT_PRINTNUM_I:	dw	RT_PRINTNUM
RT_GETCHAR_I:	dw	RT_GETCHAR

; ---- console --------------------------------------------------------------
RT_PUTCHAR:				; char in [RT_PUTCHAR_I]
	lda	RT_PUTCHAR_I
	mov	e,a
	mvi	c,2
	jmp	5

RT_PUTS:				; string ptr in [RT_PUTS_S], NUL-terminated
	lhld	RT_PUTS_S
rp1:	mov	a,m
	ora	a
	rz
	mov	e,a
	push	h
	mvi	c,2
	call	5
	pop	h
	inx	h
	jmp	rp1

RT_GETCHAR:				; -> HL = char (CP/M EOF gives 1Ah)
	mvi	c,1
	call	5
	mov	l,a
	mvi	h,0
	ret

RT_EXIT:
	jmp	0

; ---- printnum: signed decimal in [RT_PRINTNUM_I] --------------------------
RT_PRINTNUM:
	lhld	RT_PRINTNUM_I
	mov	a,h
	ora	a
	jp	pn_pos
	push	h
	mvi	e,'-'
	mvi	c,2
	call	5
	pop	h
	mov	a,h
	cma
	mov	h,a
	mov	a,l
	cma
	mov	l,a
	inx	h
pn_pos:
	mvi	d,0			; digit count (pn_div10 clobbers B)
pn1:	call	pn_div10
	push	psw			; save remainder
	inr	d
	mov	a,h
	ora	l
	jnz	pn1
pn2:	pop	psw
	adi	'0'
	mov	e,a
	push	d
	mvi	c,2
	call	5
	pop	d
	dcr	d
	jnz	pn2
	ret

; pn_div10: HL = HL/10, A = HL%10
pn_div10:
	xra	a			; remainder A
	mvi	b,16
pn3:	dad	h			; HL <<= 1, CY = shifted-out bit
	ral				; A = A*2 + CY
	cpi	10
	jc	pn4
	sui	10
	inx	h
pn4:	dcr	b
	jnz	pn3
	ret

; ---- multiply: HL = DE * HL -----------------------------------------------
RT_MUL:
	lxi	bc,0
	mvi	a,16
	push	psw
mu1:	mov	a,l
	ani	1
	jz	mu2
	mov	a,c
	add	e
	mov	c,a
	mov	a,b
	adc	d
	mov	b,a
mu2:	xra	a			; CY = 0
	mov	a,h
	rar
	mov	h,a
	mov	a,l
	rar
	mov	l,a
	xra	a			; CY = 0
	mov	a,e
	ral
	mov	e,a
	mov	a,d
	ral
	mov	d,a
	pop	psw
	dcr	a
	push	psw
	jnz	mu1
	pop	psw
	mov	l,c
	mov	h,b
	ret

; ---- divide: DVL -> HL remainder, DE quotient ------------------------------
RT_DIV:
	call	DVL
	mov	l,e
	mov	h,d
	ret

RT_MOD:
	call	DVL
	ret

DVL:					; DE / HL -> HL remainder, DE quotient
	mov	a,h
	ora	l
	jz	dv_zero
	mov	b,h
	mov	c,l			; BC = divisor
	lxi	h,0			; HL = remainder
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
	jnz	dv_sub
	mov	a,l
	cmp	c
	jc	dv2
dv_sub:
	mov	a,l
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
dv_zero:
	lxi	h,0
	ret

; ---- signed comparisons: HL = 1/0 ------------------------------------------
; Unlike cc80rt, these are SIGNED 16-bit (Pascal relational semantics:
; -5 < 3 must be true). Same-sign operands compare unsigned-correctly;
; different-sign operands are ordered by sign.
RT_LT:					; DE < HL ?
	mov	a,d
	xra	h
	jm	sg_dif
	mov	a,d			; same sign: plain compare
	cmp	h
	jc	sg_t
	jnz	sg_f
	mov	a,e
	cmp	l
	jc	sg_t
	jmp	sg_f

RT_LE:					; DE <= HL ?
	mov	a,d
	xra	h
	jm	sg_dif
	mov	a,d
	cmp	h
	jc	sg_t
	jnz	sg_f
	mov	a,e
	cmp	l
	jc	sg_t
	jz	sg_t
	jmp	sg_f

RT_GT:					; DE > HL ? = not (DE <= HL)
	mov	a,d
	xra	h
	jm	sg_difgt
	mov	a,d
	cmp	h
	jc	sg_f
	jnz	sg_t
	mov	a,e
	cmp	l
	jc	sg_f
	jz	sg_f
	jmp	sg_t

RT_GE:					; DE >= HL ? = not (DE < HL)
	mov	a,d
	xra	h
	jm	sg_difgt
	mov	a,d
	cmp	h
	jc	sg_f
	jnz	sg_t
	mov	a,e
	cmp	l
	jc	sg_f
	jmp	sg_t

RT_EQ:					; DE == HL ?
	mov	a,d
	cmp	h
	jnz	sg_f
	mov	a,e
	cmp	l
	jnz	sg_f
	jmp	sg_t

RT_NE:					; DE != HL ?
	mov	a,d
	cmp	h
	jnz	sg_t
	mov	a,e
	cmp	l
	jnz	sg_t
	jmp	sg_f

sg_dif:					; signs differ: DE negative -> LT/LE true
	mov	a,d
	ora	a
	jm	sg_t
	jmp	sg_f
sg_difgt:
	mov	a,d
	ora	a
	jm	sg_f
	jmp	sg_t
sg_t:
	lxi	h,1
	ret
sg_f:
	lxi	h,0
	ret

	end
