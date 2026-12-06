; bios.asm — CPM_Workstation custom BIOS for CP/M 2.2
; 8080 code for our virtual machine: 80x25 console, two 8" SSSD floppies,
; 5MB hard disk, 128K banked RAM. See docs/02-spec.md.
;
; Build defines (from tools/build.py):
;   origin   = BIOS base (page-aligned, from bdos tail equ)
;   ccpbase  = CCP base (0E000h)
;   bdosentry= BDOS entry address (bdosbase+6)
;   usrcode  = BDOS internal usrcode variable address (for warm boot)

	ifdef origin
	org origin
	else
	org 0f600h
	endif

; ------------------------------------------------------------- equates
constat	equ	0e0h
coninp	equ	0e1h
conoutp	equ	0e2h
listop	equ	0e5h
dsksel	equ	0d0h
dsktrk	equ	0d1h
dsktrkh	equ	0d2h
dsksec	equ	0d3h
dskcmd	equ	0d4h
dskst	equ	0d5h
dskdat	equ	0d6h
bankport equ	0f0h

cr	equ	0dh
lf	equ	0ah

	ifndef ccpbase
ccpbase equ	0e000h
	endif
	ifndef bdosentry
bdosentry equ	0e806h
	endif
	ifndef usrcode
usrcode	equ	0f000h
	endif

; ---------------------------------------------------------- jump table
	jmp	boot
	jmp	wboot
	jmp	constf
	jmp	coninf
	jmp	conoutf
	jmp	lstf
	jmp	punchf
	jmp	readerf
	jmp	homef
	jmp	seldsk
	jmp	settrk
	jmp	setsec
	jmp	setdma
	jmp	readf
	jmp	writef
	jmp	listst
	jmp	sectran
	jmp	bnkcal		;extra 17: banked call (bank 1)
	jmp	bnkcpy		;extra 18: copy bank 1 -> bank 0
	jmp	bnkget		;extra 19: current bank
	jmp	bnkcpyr		;extra 20: copy bank 0 -> bank 1

; ------------------------------------------------------- console etc
constf:	in	constat
	ret
coninf:	in	constat		;wait for a character
	ora	a
	jz	coninf
	in	coninp
	ret
conoutf:	mov	a,c
	out	conoutp
	ret
lstf:	mov	a,c
	out	listop
	ret
punchf:	ret
readerf: mvi	a,1ah		;no reader: always ^Z
	ret
listst:	mvi	a,0ffh
	ret

; ------------------------------------------------------------- disk
homef:	xra	a
	out	dsktrk
	out	dsktrkh
	ret

seldsk:	mov	a,c
	cpi	3		;drives 0,1,2 only
	jnc	seldbad
	sta	curdrv
	out	dsksel
	lxi	h,dphtab	;HL = dphtab + 2*drive
	add	a		;A=drive*2
	mov	e,a
	mvi	d,0
	dad	d
	mov	e,m
	inx	h
	mov	d,m
	xchg			;HL = DPH address
	ret
seldbad: lxi	h,1
	ret

settrk:	mov	a,c
	out	dsktrk
	mov	a,b
	out	dsktrkh
	ret

setsec:	mov	a,c
	sta	secno
	ret

setdma:	mov	a,c
	sta	dmaddr
	mov	a,b
	sta	dmaddr+1
	ret

; logical (0-based) -> physical (1-based); no skew on this machine
sectran: mov	h,b
	mov	l,c
	inx	h
	ret

readf:	lda	secno
	out	dsksec
	mvi	a,1
	out	dskcmd
	lhld	dmaddr
	mvi	b,128
readl:	in	dskdat
	mov	m,a
	inx	h
	dcr	b
	jnz	readl
	in	dskst
	ret

writef:	lda	secno
	out	dsksec
	mvi	a,2
	out	dskcmd
	lhld	dmaddr
	mvi	b,128
writel:	mov	a,m
	out	dskdat
	inx	h
	dcr	b
	jnz	writel
	in	dskst
	ret

; ------------------------------------------------------- banked RAM
bnkget:	in	bankport
	ret
bnkcal:	jmp	tcal		;trampoline cores (top page)
bnkcpy:	jmp	tcpyp
bnkcpyr: jmp	tcpyr

; ------------------------------------------------------------ boot
boot:	xra	a
	sta	curdrv
	out	bankport	;bank 0
	mvi	c,0		;drive A, user 0
	jmp	sysinit

wboot:	xra	a
	out	bankport	;bank 0
	lda	curdrv
	ani	0fh
	mov	b,a		;B = drive
	lxi	h,usrcode	;BDOS user variable
	mov	a,m
	ani	0fh
	rlc			;user nibble -> high nibble of C
	rlc
	rlc
	rlc
	ora	b
	mov	c,a		;C = user<<4 | drive
sysinit:
	mvi	a,0c3h		;jmp
	sta	0
	lxi	h,wboot
	shld	1
	sta	5
	lxi	h,bdosentry
	shld	6
	xra	a
	sta	3		;IOBYTE = 0
	lxi	sp,ccpbase
	jmp	ccpbase

; ------------------------------------------------------------- data
dirbuf:	ds	128
csv0:	ds	16
csv1:	ds	16
csv2:	ds	16
alv0:	ds	32
alv1:	ds	32
alv2:	ds	320	;hard disk: (dsm+1)/8 = 320 bytes
secno:	ds	1
dmaddr:	ds	2
curdrv:	ds	1

dphtab:	dw	dph0,dph1,dph2
dph0:	dw	0,0,0,0,dirbuf,dpb0,csv0,alv0
dph1:	dw	0,0,0,0,dirbuf,dpb0,csv1,alv1
dph2:	dw	0,0,0,0,dirbuf,dpb2,csv2,alv2
dpb0:	dw	26		;spt
	db	3,7,0		;bsh,blm,exm
	dw	249,63		;dsm (77x26x128 /1KB),drm
	db	0c0h,0		;al0,al1
	dw	16,0		;cks,off (no reserved tracks)
dpb2:	dw	64		;spt
	db	4,15,0		;bsh,blm,exm
	dw	2559,1023	;dsm (2560 x 2KB),drm
	db	0c0h,0		;al0,al1
	dw	0,0		;cks,off

; ------------------------------------------- trampoline (both banks)
	org	0ff00h
; ---- trampoline: identical code page in BOTH banks (copied to bank 1 at boot)
; BNKCAL core. Entry from bank 0: HL=bank-1 entry, (SP)=return address.
tcal:	xchg			;DE = target address
	pop	h		;HL = caller return address
	shld	tcaret		;save it (bank-0 cell, read after switching back)
	lxi	h,0
	dad	sp		;HL = caller SP + 2
	shld	csp
	lxi	sp,0ff7fh	;trampoline stack (same address in both banks)
	out	0f2h		;toggle -> bank 1
	lxi	b,tback	;return point for the banked routine
	push	b
	xchg			;HL = target
	pchl			;call into bank 1
tback:	out	0f2h		;toggle -> bank 0 (A = result, undisturbed)
	lhld	csp
	sphl			;caller stack back
	lhld	tcaret
	push	h		;push return address
	ret			;back to caller, bank 0

; BNKCPY core: HL=src(bank 1), DE=dst(bank 0), BC=count. Runs alternately
; in both banks (identical code), so only registers carry state.
tcpyp:	mov	a,b
	ora	c
	rz			;done: A=0, Z set
	out	0f2h		;-> bank 1
	mov	a,m		;byte from bank 1
	out	0f2h		;-> bank 0
	stax	d		;store to bank 0
	inx	h
	inx	d
	dcx	b
	jmp	tcpyp

; BNKCPYR core: HL=src(bank 0), DE=dst(bank 1), BC=count.
tcpyr:	mov	a,b
	ora	c
	rz
	mov	a,m		;byte from bank 0
	out	0f2h		;-> bank 1
	stax	d
	out	0f2h		;-> bank 0
	inx	h
	inx	d
	dcx	b
	jmp	tcpyr

tcaret:	ds	2		;saved bnkcal return address (bank-0 copy)
csp:	ds	2		;saved bnkcal caller SP (bank-0 copy)
	org	0ff80h
	ds	128		;FF80h-FFFFh: staging buffer [reserved]

	end