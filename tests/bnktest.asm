; bnktest.asm - exercises BIOS banked-RAM entries 17-20
	org	0100h
bnkcal	equ	0f6cah		;BIOS entry 17
bnkcpy	equ	0f6cdh		;BIOS entry 18
bnkcpyr	equ	0f6d0h		;BIOS entry 20

	mvi	c,9
	lxi	d,msg1
	call	5

	lxi	h,pat16
	lxi	d,08000h
	lxi	b,16
	call	bnkcpyr
	lxi	h,08000h
	lxi	d,dst16
	lxi	b,16
	call	bnkcpy
	mvi	b,16
	lxi	h,pat16
	lxi	d,dst16
cmpl:	ldax	d
	cmp	m
	jnz	bad
	inx	d
	inx	h
	dcr	b
	jnz	cmpl
	mvi	c,9
	lxi	d,okmsg
	call	5

	lxi	h,routine
	lxi	d,08000h
	lxi	b,routlen
	call	bnkcpyr
	lxi	h,08000h
	call	bnkcal
	cpi	5ah
	jnz	bad
	mvi	c,9
	lxi	d,okmsg2
	call	5
	ret

bad:	mvi	c,9
	lxi	d,badmsg
	call	5
	ret

pat16:	db	1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16
dst16:	ds	16
routine:
	mvi	a,5ah
	ret
routlen equ $-routine
msg1:	db	"BANK TEST: $"
okmsg:	db	"COPY OK $"
okmsg2:	db	13,10,"CALL OK",13,10,"$"
badmsg:	db	13,10,"FAILED",13,10,"$"