; demo.asm - interactive greeting: BDOS 9 (print $ string) + BDOS 10 (read line)
	org	0100h
	mvi	c,9			; print prompt
	lxi	d,prompt$
	call	5
	mvi	c,10			; buffered console input into inbuf
	lxi	d,inbuf
	call	5
	; BDOS 10 leaves no '$': count byte (inbuf+1) INCLUDES the CR,
	; so inbuf+2+count is the first free byte: terminate there.
	lxi	h,inbuf+1
	mov	e,m
	mvi	d,0
	lxi	h,inbuf+2
	dad	d			; HL -> first byte past CR
	mvi	m,24h			; '$'
	mvi	c,9			; greet the operator
	lxi	d,hello$
	call	5
	mvi	c,9			; echo the typed name (chars at inbuf+2)
	lxi	d,inbuf+2
	call	5
	mvi	c,9
	lxi	d,welc$
	call	5
	ret

prompt$:	db	"WHAT IS YOUR NAME? $"
hello$:		db	13,10,"HELLO, $"
welc$:		db	13,10,"WELCOME TO CPM WORKSTATION.",13,10,"$"
inbuf:		db	20			; max length
		ds	24			; length byte + chars + CR