; ---------------------------------------------------------------------------
; NANO80.COM — a Nano-flavoured full-screen text editor for CP/M 2.2
;
; Clean-room 8080 implementation. GNU nano (GPL-3.0+) is SEMANTIC
; REFERENCE ONLY — key bindings, screen layout, cut-buffer semantics
; and prompts. No nano source is included or derived (LICENSES/README.md).
;
; House architecture (CC80/BAS80/PAS80): direct BDOS I/O — fn 2/9
; console out, fn 6 direct console in (unechoed; the editor paints its
; own echo), fn 15/20/16 file read, fn 22/26/21/16 file write, warm
; boot (jmp 0) on exit. Screen: 80x25 via Tier-2 console escapes
; (cpmw/console.py: CUP, EL, ED, ED2).
;
; Buffer invariant: the text is N lines, each terminated by LF; the
; buffer is empty (TXTLEN=0) or ends with LF. Lines are stored
; LF-separated internally; CR is stripped on load and re-emitted as
; CRLF on save (CP/M convention), the final record padded with ^Z.
; Cursor: CURPOS = line start + CURCOL; CURLN = line index.
; Viewport: line TOPLN, byte offset TOPPTR (cached, kept in step).
;
; Memory: image at 0100h (code + cells)
;         cut buffer 08000h.. (2 KB max)
;         text buffer 09000h.. (16 KB max)
;         stack top 0DC00h (BDOS begins 0E800h)
; Part of CPM_Workstation. MIT licence.
; ---------------------------------------------------------------------------

FCB	equ	005Ch		; primary FCB (CCP fills it from the tail)
DMA	equ	0080h		; default DMA address
BDOS	equ	0005h
TXTBUF	equ	09000h
TXTMAX	equ	03F00h		; max text bytes (16 KB - margin)
CUTBUF	equ	08000h
CUTMAX	equ	007F0h		; max cut bytes (2 KB - margin)
STK	equ	0DC00h
LF	equ	0Ah
CR	equ	0Dh
ESC	equ	1Bh
SUBZ	equ	1Ah
CTRLA	equ	01h
CTRLB	equ	02h
CTRLC	equ	03h
CTRLD	equ	04h
CTRLE	equ	05h
CTRLF	equ	06h
CTRLG	equ	07h
CTRLH	equ	08h
TABK	equ	09h
CTRLK	equ	0Bh
CTRLN	equ	0Eh
CTRLO	equ	0Fh
CTRLP	equ	10h
CTRLU	equ	15h
CTRLV	equ	16h
CTRLW	equ	17h
CTRLX	equ	18h
CTRLY	equ	19h
DELK	equ	7Fh
KUP	equ	81h		; synthetic codes for arrow sequences
KDOWN	equ	82h
KRIGHT	equ	83h
KLEFT	equ	84h
NLINES	equ	21		; text window rows 2..22

	org	0100h
	jmp	START

; =========================================================================
; RAM cells
; =========================================================================
TXTLEN:	ds	2		; bytes used in the text buffer
CURPOS:	ds	2		; cursor byte offset
CURLN:	ds	2		; cursor line index
CURCOL:	ds	2		; cursor column (chars)
TOPLN:	ds	2		; first displayed line index
TOPPTR:	ds	2		; byte offset of TOPLN's start
MODF:	ds	1
CUTLEN:	ds	2
CUTAPP:	ds	1		; set by ^K (next consecutive ^K appends)
MSGTAG:	ds	1		; 0 none, 1 read-n, 2 wrote-n, 3 position,
				; 4 buffer-full, 5 nothing-to-cut, 6 cancelled,
				; 7 not-found, 8 write-error, 10 truncated
MSGNUM:	ds	2
HAVEFN:	ds	1
DROPF:	ds	1		; load dropped bytes (too long)
WRAPF:	ds	1		; search wrapped
PADS:	ds	1		; save: ^Z pad emitted
ROWC:	ds	1		; repaint row counter
EROW:	ds	1
ECOL:	ds	1
VAL:	ds	2		; PRDEC working cells
TBLP:	ds	2
SUPP:	ds	1
SC1:	ds	2
SC2:	ds	2
SC3:	ds	2
SC4:	ds	2
SC5:	ds	2
LINBUF:	ds	82		; one display line + '$'
PRBUF:	ds	48		; prompt input buffer
PRLEN:	ds	1

; =========================================================================
; startup
; =========================================================================
START:	lxi	sp,STK
	xra	a
	sta	MODF
	sta	CUTAPP
	sta	CUTLEN
	sta	CUTLEN+1
	sta	HAVEFN
	sta	DROPF
	sta	MSGTAG
	sta	TOPLN
	sta	TOPLN+1
	sta	TOPPTR
	sta	TOPPTR+1
	sta	CURPOS
	sta	CURPOS+1
	sta	CURLN
	sta	CURLN+1
	sta	CURCOL
	sta	CURCOL+1
	sta	TXTLEN
	sta	TXTLEN+1
	lda	FCB+1
	cpi	' '
	jz	NOFILE
	mvi	a,1
	sta	HAVEFN
	call	LOADF
	jmp	MAINL
NOFILE:	mvi	a,1		; tag 1 with MSGNUM=0 -> "[ New File ]"
	sta	MSGTAG
	xra	a
	sta	MSGNUM
	sta	MSGNUM+1
MAINL:	call	ADJTOP
	call	REPAINT
	call	RDKEY
	call	DISPATCH
	jmp	MAINL

; =========================================================================
; RDKEY: blocking direct-console read (BDOS 6, E=0FDh -> A=0 if none).
; ESC [ A/B/C/D translate to KUP/KDOWN/KRIGHT/KLEFT; other sequences
; are swallowed. Clears the status message first (nano: one key).
; =========================================================================
RDKEY:	xra	a
	sta	MSGTAG
RDKEY1:	mvi	c,6
	mvi	e,0FDh
	call	BDOS
	ora	a
	jz	RDKEY1
	cpi	ESC
	rnz
	call	RDK1B
	cpi	'['
	jnz	RDKESC		; lone ESC: drop
	call	RDK1B
	cpi	'A'
	jz	RDKUP
	cpi	'B'
	jz	RDKDN
	cpi	'C'
	jz	RDKRT
	cpi	'D'
	jz	RDKLT
RDKESC:	mvi	a,ESC
	ret
RDKUP:	mvi	a,KUP
	ret
RDKDN:	mvi	a,KDOWN
	ret
RDKRT:	mvi	a,KRIGHT
	ret
RDKLT:	mvi	a,KLEFT
	ret

; blocking single char, no arrow translation
RDK1B:	mvi	c,6
	mvi	e,0FDh
	call	BDOS
	ora	a
	jz	RDK1B
	ret

; =========================================================================
; DISPATCH: A = key. CUTAPP is cleared first (only consecutive ^Ks
; append); DOKILL sets it again.
; =========================================================================
DISPATCH:
	cpi	CTRLK
	jz	DISP0		; consecutive ^Ks keep the append flag
	push	psw
	xra	a
	sta	CUTAPP
	pop	psw
DISP0:	cpi	CTRLX
	jz	DOEXIT
	cpi	CTRLO
	jz	DOSAVE
	cpi	CTRLK
	jz	DOKILL
	cpi	CTRLU
	jz	DOPASTE
	cpi	CTRLW
	jz	DOSEARCH
	cpi	CTRLG
	jz	DOHELP
	cpi	CTRLC
	jz	DOPOS
	cpi	CTRLF
	jz	CURRIGHT
	cpi	CTRLB
	jz	CURLEFT
	cpi	CTRLP
	jz	CURUP
	cpi	CTRLN
	jz	CURDOWN
	cpi	CTRLA
	jz	CURHOME
	cpi	CTRLE
	jz	CUREND
	cpi	CTRLY
	jz	PAGEUP
	cpi	CTRLV
	jz	PAGEDOWN
	cpi	CTRLD
	jz	DELFWD
	cpi	CTRLH
	jz	DELBS
	cpi	DELK
	jz	DELBS
	cpi	TABK
	jz	DOTAB
	cpi	CR
	jz	DOCR
	cpi	KUP
	jz	CURUP
	cpi	KDOWN
	jz	CURDOWN
	cpi	KRIGHT
	jz	CURRIGHT
	cpi	KLEFT
	jz	CURLEFT
	cpi	' '
	jc	DISP9		; other control codes: ignore
	cpi	DELK
	jnc	DISP9		; high synthetic codes: ignore
	call	INSERTCH
DISP9:	ret

; =========================================================================
; helpers
; =========================================================================

; CMPHD: compare HL with DE. CY = HL<DE, Z = equal.
CMPHD:	mov	a,h
	cmp	d
	rnz
	mov	a,l
	cmp	e
	ret

; SUBDE: HL = HL - DE
SUBDE:	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	mov	h,a
	ret

; CHKEND: CY set if CURPOS >= TXTLEN
CHKEND:	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	CURPOS
	call	CMPHD
	cmc
	ret

; LSTRT: HL = start offset of the cursor line (CURPOS - CURCOL)
LSTRT:	lhld	CURCOL
	mov	e,l
	mov	d,h
	lhld	CURPOS
	call	SUBDE
	ret

; LNDEC / LNINC: adjust CURLN (LNDEC floors at 0)
LNDEC:	lhld	CURLN
	mov	a,h
	ora	l
	rz
	dcx	h
	shld	CURLN
	ret
LNINC:	lhld	CURLN
	inx	h
	shld	CURLN
	ret

; PREVLS: HL = offset of a line's terminating LF (or 0); result HL =
; start offset of that line.
PREVLS:	mov	a,h
	ora	l
	rz
	dcx	h
PREVL1:	push	h
	lxi	d,TXTBUF
	dad	d
	mov	a,m
	pop	h
	cpi	LF
	jnz	PREVL2
	inx	h
	ret
PREVL2:	mov	a,h
	ora	l
	rz
	dcx	h
	jmp	PREVL1

; NEXTLF: HL = offset; result HL = offset of the next LF (CY set) or
; TXTLEN (CY clear).
NEXTLF:	shld	SC1
	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	SC1
NEXTL1:	call	CMPHD
	rnc			; offset >= TXTLEN: no LF
	push	d		; keep TXTLEN (lxi d clobbers DE)
	push	h
	lxi	d,TXTBUF
	dad	d
	mov	a,m
	pop	h
	pop	d
	cpi	LF
	stc
	rz
	inx	h
	jmp	NEXTL1

; TOEOL: HL = offset; result HL = distance to the next LF or the
; buffer end.
TOEOL:	shld	SC1
	call	NEXTLF
	push	h		; LF offset / TXTLEN
	lhld	SC1
	xchg			; DE = original offset
	pop	h
	call	SUBDE		; HL = LF - offset
	ret

; PASTCOL: CURCOL = chars back from CURPOS to the line start
PASTCOL:
	lhld	CURPOS
	mov	a,h
	ora	l
	jz	PASTC0
	dcx	h
	shld	SC1
	xra	a
	sta	SC2
	sta	SC2+1
PASTC1:	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jz	PASTC2
	lhld	SC2
	inx	h
	shld	SC2
	lhld	SC1
	mov	a,h
	ora	l
	jz	PASTC2
	dcx	h
	shld	SC1
	jmp	PASTC1
PASTC2:	lhld	SC2
	shld	CURCOL
	ret
PASTC0:	xra	a
	sta	CURCOL
	sta	CURCOL+1
	ret

; COUNTL: HL = number of LFs in the buffer
COUNTL:
	xra	a
	sta	SC1
	sta	SC1+1
	sta	SC2
	sta	SC2+1
COUNT1:	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jc	COUNT2
	lhld	SC2
	ret
COUNT2:	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	COUNT3
	lhld	SC2
	inx	h
	shld	SC2
COUNT3:	lhld	SC1
	inx	h
	shld	SC1
	jmp	COUNT1

; OUTCH: A = char to console
OUTCH:	mov	e,a
	mvi	c,2
	call	BDOS
	ret

; OUTSTR: DE = '$'-terminated string
OUTSTR:	mvi	c,9
	call	BDOS
	ret

; ESCPOS: B = row, C = col (1-based)
ESCPOS:
	mov	a,b
	sta	EROW
	mov	a,c
	sta	ECOL
	mvi	a,ESC
	call	OUTCH
	mvi	a,'['
	call	OUTCH
	lda	EROW
	mov	l,a
	mvi	h,0
	call	PRDEC
	mvi	a,';'
	call	OUTCH
	lda	ECOL
	mov	l,a
	mvi	h,0
	call	PRDEC
	mvi	a,'H'
	call	OUTCH
	ret

; ESCK: erase to end of line
ESCK:	mvi	a,ESC
	call	OUTCH
	mvi	a,'['
	call	OUTCH
	mvi	a,'K'
	call	OUTCH
	ret

; CLRSCR: clear screen, home
CLRSCR:	mvi	a,ESC
	call	OUTCH
	mvi	a,'['
	call	OUTCH
	mvi	a,'2'
	call	OUTCH
	mvi	a,'J'
	call	OUTCH
	ret

; PRDEC: HL = unsigned value -> decimal ASCII to console
PRDEC:	shld	VAL
	mvi	a,1
	sta	SUPP		; suppress leading zeros
	lxi	h,PTAB
PRD1:	mov	e,m
	inx	h
	mov	d,m
	inx	h
	mov	a,d
	ora	e
	jz	PRD9
	shld	TBLP		; power stays in DE
	mvi	b,'0'
PRD2:	lhld	VAL
	call	CMPHD
	jc	PRD3
	mov	a,l
	sub	e
	mov	l,a
	mov	a,h
	sbb	d
	mov	h,a
	shld	VAL
	inr	b
	jmp	PRD2
PRD3:	mov	a,b
	cpi	'0'
	jnz	PRD4
	lda	SUPP
	ora	a
	jnz	PRD5
	mov	a,b
	jmp	PRD4B
PRD4:	xra	a
	sta	SUPP
	mov	a,b
PRD4B:	call	OUTCH
PRD5:	lhld	TBLP
	jmp	PRD1
PRD9:	lda	SUPP
	ora	a
	rz
	mvi	a,'0'
	call	OUTCH
	ret

; UPCAS: A upcased
UPCAS:	cpi	'a'
	rc
	cpi	'z'+1
	rnc
	sui	20h
	ret

; GETPRB: A = index -> A = PRBUF[index]
GETPRB:	mov	e,a
	mvi	d,0
	lxi	h,PRBUF
	dad	d
	mov	a,m
	ret

; =========================================================================
; viewport adjustment
; =========================================================================
ADJTOP:
	lhld	TOPLN
	mov	e,l
	mov	d,h
	lhld	CURLN
	call	CMPHD
	jnc	ADJ1
	; cursor above the viewport: top = cursor line
	lhld	CURLN
	shld	TOPLN
	call	LSTRT
	shld	TOPPTR
	ret
ADJ1:	; cursor below the window?
	lhld	TOPLN
	mov	e,l
	mov	d,h
	lhld	CURLN
	call	SUBDE		; HL = CURLN - TOPLN
	mov	a,l
	cpi	NLINES
	rc			; < 21: visible
	; scroll down: TOPLN = CURLN - 20; TOPPTR by 20 PREVLS steps from
	; the cursor line start
	lhld	CURLN
	lxi	d,20
	call	SUBDE
	shld	TOPLN
	call	LSTRT
	shld	SC1
	mvi	b,20
ADJ2:	mov	a,b
	ora	a
	jz	ADJ3
	lhld	SC1
	mov	a,h
	ora	l
	jz	ADJ3
	dcx	h
	call	PREVLS
	shld	SC1
	dcr	b
	jmp	ADJ2
ADJ3:	lhld	SC1
	shld	TOPPTR
	ret

; =========================================================================
; cursor movement
; =========================================================================
CURRIGHT:
	call	CHKEND
	rc			; at end of buffer
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jz	CURRT2
	lhld	CURPOS
	inx	h
	shld	CURPOS
	lhld	CURCOL
	inx	h
	shld	CURCOL
	ret
CURRT2:	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	CURPOS
	inx	h		; next line start = LF + 1
	call	CMPHD
	rnc			; == TXTLEN: the last LF, stay
	shld	CURPOS
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	call	LNINC
	ret

CURLEFT:
	lhld	CURPOS
	mov	a,h
	ora	l
	rz
	dcx	h
	shld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	CURLF1
	; onto the previous line's LF: to that line's end
	call	LNDEC
	lhld	CURPOS
	push	h
	call	PREVLS
	xchg			; DE = line start
	pop	h
	call	SUBDE
	shld	CURCOL
	ret
CURLF1:	lhld	CURCOL
	dcx	h
	shld	CURCOL
	ret

CURUP:
	lhld	CURLN
	mov	a,h
	ora	l
	rz
	call	LSTRT
	mov	a,h
	ora	l
	jz	CURUP0
	dcx	h		; the previous line's LF
	call	PREVLS
	shld	CURPOS
	jmp	CURUP1
CURUP0:	xra	a
	sta	CURPOS
	sta	CURPOS+1
CURUP1:	xra	a
	sta	CURCOL
	sta	CURCOL+1
	call	LNDEC
	ret

CURDOWN:
	lhld	CURPOS
	call	NEXTLF
	rnc			; no next LF
	shld	SC1
	lhld	TXTLEN
	xchg
	lhld	SC1
	inx	h		; LF + 1
	call	CMPHD
	rnc			; LF was the last byte: stay
	shld	CURPOS
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	call	LNINC
	ret

CURHOME:
	call	LSTRT
	shld	CURPOS
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	ret

CUREND:
	lhld	CURPOS
	call	TOEOL		; HL = distance to EOL
	mov	e,l
	mov	d,h
	push	d
	lhld	CURCOL
	dad	d
	shld	CURCOL		; col += distance
	pop	d
	lhld	CURPOS
	dad	d
	shld	CURPOS
	ret

PAGEUP:	mvi	b,NLINES
PGUP1:	push	b
	call	CURUP
	pop	b
	dcr	b
	jnz	PGUP1
	ret

PAGEDOWN:
	mvi	b,NLINES
PGDN1:	push	b
	call	CURDOWN
	pop	b
	dcr	b
	jnz	PGDN1
	ret

DOPOS:	mvi	a,3		; position message
	sta	MSGTAG
	ret

; =========================================================================
; editing primitives
; =========================================================================

; SHIFTUP1: shift [CURPOS, TXTLEN) up by one byte
SHIFTUP1:
	lhld	CURPOS
	xchg			; DE = CURPOS
	lhld	TXTLEN
	call	SUBDE		; HL = count
	mov	b,h
	mov	c,l
	mov	a,b
	ora	c
	rz
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d		; HL = TXTBUF + CURPOS
	dad	b		; HL = TXTBUF + TXTLEN
	dcx	h		; last byte
SHU1L:	mov	a,m
	inx	h
	mov	m,a
	dcx	h
	dcx	h
	dcx	b
	mov	a,b
	ora	c
	jnz	SHU1L
	ret

; SHIFTDN1: delete the byte at CURPOS (shift the tail down one)
SHIFTDN1:
	lhld	CURPOS
	xchg
	lhld	TXTLEN
	call	SUBDE		; HL = TXTLEN - CURPOS
	mov	a,h
	ora	l
	rz			; nothing after the cursor
	dcx	h		; count - 1
	mov	b,h
	mov	c,l
	mov	a,b
	ora	c
	rz
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d		; HL = dest
SHD1L:	inx	h
	mov	a,m
	dcx	h
	mov	m,a
	inx	h
	dcx	b
	mov	a,b
	ora	c
	jnz	SHD1L
	ret

; SHIFTUPN: shift [CURPOS, TXTLEN) up by CUTLEN bytes (paste gap)
SHIFTUPN:
	lhld	CURPOS
	xchg
	lhld	TXTLEN
	call	SUBDE
	shld	SC1		; SC1 = count
	mov	a,h
	ora	l
	jz	SHUND
	lhld	CUTLEN
	shld	SC2		; SC2 = gap
	lhld	TXTLEN
	dcx	h
	shld	SC3		; SC3 = src offset
SHUNL:	; TXTBUF[SC3+SC2] = TXTBUF[SC3]
	lhld	SC3
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	SC3
	xchg			; DE = SC3
	lhld	SC2
	dad	d		; HL = dest offset
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC3
	dcx	h
	shld	SC3
	lhld	SC1
	dcx	h
	shld	SC1
	mov	a,h
	ora	l
	jnz	SHUNL
SHUND:	ret

; INSERTCH: insert the char in A at the cursor
INSERTCH:
	push	psw
	lhld	TXTLEN
	lxi	d,TXTMAX
	call	CMPHD
	jnc	INSFULL
	call	SHIFTUP1
	lhld	TXTLEN
	inx	h
	shld	TXTLEN
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	CURPOS
	inx	h
	shld	CURPOS
	lhld	CURCOL
	inx	h
	shld	CURCOL
	mvi	a,1
	sta	MODF
	ret
INSFULL:
	pop	psw
	mvi	a,4
	sta	MSGTAG
	ret

; DOCR: split the line at the cursor
DOCR:	mvi	a,LF
	call	INSERTCH
	call	LNINC
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	ret

; DELFWD: delete the byte at the cursor
DELFWD:
	call	CHKEND
	rc
	call	SHIFTDN1
	lhld	TXTLEN
	dcx	h
	shld	TXTLEN
	mvi	a,1
	sta	MODF
	ret

; DELBS: delete the char left of the cursor
DELBS:
	lhld	CURPOS
	mov	a,h
	ora	l
	rz
	call	CURLEFT
	jmp	DELFWD

; DOTAB: insert spaces to the next 8-column stop
DOTAB:
	lhld	CURCOL
	mov	a,l
	ani	7
	mov	c,a
	mvi	a,8
	sub	c
	mov	b,a
DOTB1:	mov	a,b
	ora	a
	rz
	push	b
	mvi	a,' '
	call	INSERTCH
	pop	b
	dcr	b
	jmp	DOTB1

; =========================================================================
; ^K cut / ^U paste
; =========================================================================

; DOKILL: cut the cursor line (incl its LF) to the cut buffer;
; consecutive ^Ks append (nano semantics).
DOKILL:
	lhld	TXTLEN
	mov	a,h
	ora	l
	jz	KILLNOT
	call	LSTRT
	shld	SC2		; SC2 = line start
	lhld	SC2
	call	TOEOL
	shld	SC3		; SC3 = line content length
	; include the LF only if present at LS+SC3
	lhld	SC3
	mov	e,l
	mov	d,h
	lhld	SC2
	dad	d		; HL = LS + len
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	KILLA
	lhld	SC3
	inx	h
	shld	SC3
	lda	CUTAPP
	ora	a
	jnz	KILLA
	xra	a
	sta	CUTLEN
	sta	CUTLEN+1
KILLA:	; fits in the cut buffer?
	lhld	CUTLEN
	xchg			; DE = CUTLEN
	lhld	SC3
	dad	d		; HL = CUTLEN + LEN
	lxi	d,CUTMAX+1
	call	CMPHD
	jnc	KILLDEL		; overflow: no copy, still cut the line
	; base pointers: SC4 = TXTBUF+LS, SC5 = CUTBUF+CUTLEN
	lhld	SC2
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	shld	SC4
	lhld	CUTLEN
	mov	e,l
	mov	d,h
	lxi	h,CUTBUF
	dad	d
	shld	SC5
	xra	a
	sta	SC1
	sta	SC1+1
KILLC1:	; copy while SC1 < SC3
	lhld	SC3
	xchg			; DE = LEN
	lhld	SC1
	call	CMPHD
	jnc	KILLC9
	lhld	SC1
	mov	e,l
	mov	d,h
	lhld	SC4
	dad	d
	mov	a,m
	push	psw
	lhld	SC1
	mov	e,l
	mov	d,h
	lhld	SC5
	dad	d
	pop	psw
	mov	m,a
	lhld	SC1
	inx	h
	shld	SC1
	jmp	KILLC1
KILLC9:
	lhld	CUTLEN
	xchg			; DE = CUTLEN
	lhld	SC3
	dad	d
	shld	CUTLEN
KILLDEL:
	; delete the line: shift [LS+LEN, TXTLEN) down to LS
	lhld	SC2
	xchg			; DE = LS
	lhld	SC3
	dad	d		; HL = LS + LEN
	shld	SC1		; SC1 = src offset
	lhld	SC2
	shld	SC4		; SC4 = LS (preserve)
KILLDL:
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jnc	KILLDD
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	SC2
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC2
	inx	h
	shld	SC2
	lhld	SC1
	inx	h
	shld	SC1
	jmp	KILLDL
KILLDD:
	lhld	SC2
	shld	TXTLEN
	mvi	a,1
	sta	MODF
	sta	CUTAPP
	; was the cut line the last one? (LS >= new TXTLEN)
	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	SC4
	call	CMPHD		; HL = LS vs DE = TXTLEN
	jc	KILLK4		; LS < TXTLEN: lines remain below
	; cut the last line: cursor to the end of the new last line
	lhld	TXTLEN
	shld	CURPOS
	mov	a,h
	ora	l
	jz	KILLK5
	dcx	h
	call	PREVLS
	xchg			; DE = last line start
	lhld	TXTLEN
	call	SUBDE
	shld	CURCOL
	call	LNDEC
	ret
KILLK5:	xra	a
	sta	CURPOS
	sta	CURPOS+1
	sta	CURCOL
	sta	CURCOL+1
	sta	CURLN
	sta	CURLN+1
	ret
KILLK4:	lhld	SC4
	shld	CURPOS
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	ret
KILLNOT:
	mvi	a,5
	sta	MSGTAG
	ret

; DOPASTE: uncut the whole cut buffer at the cursor
DOPASTE:
	lhld	CUTLEN
	mov	a,h
	ora	l
	rz
	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	CUTLEN
	dad	d		; HL = TXTLEN + CUTLEN
	lxi	d,TXTMAX
	call	CMPHD
	jnc	PASTEF		; will not fit
	call	SHIFTUPN
	; copy CUTBUF -> gap
	xra	a
	sta	SC1
	sta	SC1+1
PAST1:	lhld	SC1
	lxi	d,CUTLEN
	call	CMPHD
	jnc	PAST2
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,CUTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lhld	SC1
	dad	d		; HL = CURPOS + SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC1
	inx	h
	shld	SC1
	jmp	PAST1
PAST2:	; TXTLEN += CUTLEN; CURPOS += CUTLEN
	lhld	TXTLEN
	xchg
	lhld	CUTLEN
	dad	d
	shld	TXTLEN
	lhld	CURPOS
	xchg
	lhld	CUTLEN
	dad	d
	shld	CURPOS
	mvi	a,1
	sta	MODF
	; CURLN += LFs in [CURPOS-CUTLEN, CURPOS)
	lhld	CURPOS
	xchg			; DE = CURPOS
	lhld	CUTLEN
	call	SUBDE
	shld	SC1
	xra	a
	sta	SC2
	sta	SC2+1
PAST3:	lhld	CURPOS
	xchg
	lhld	SC1
	call	CMPHD
	jnc	PAST4
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	PAST3B
	lhld	SC2
	inx	h
	shld	SC2
PAST3B:
	lhld	SC1
	inx	h
	shld	SC1
	jmp	PAST3
PAST4:	lhld	SC2
	xchg
	lhld	CURLN
	dad	d
	shld	CURLN
	call	PASTCOL
	ret
PASTEF:
	mvi	a,4
	sta	MSGTAG
	ret

; =========================================================================
; ^W search (forward, case-insensitive, wraps once)

DOSEARCH:
	lxi	d,SSEARCH
	call	PROMPT
	jc	SEARC
	lda	PRLEN
	ora	a
	jz	SEARC
	; --- upcase the pattern in place
	xra	a
	sta	SC3
	sta	SC3+1
SEARU:	lda	PRLEN
	mov	e,a
	lda	SC3
	cmp	e
	jz	SEARU9
	lda	SC3
	call	GETPRB
	call	UPCAS
	mov	b,a
	lda	SC3
	mov	e,a
	mvi	d,0
	lxi	h,PRBUF
	dad	d
	mov	m,b
	lda	SC3
	inr	a
	sta	SC3
	jmp	SEARU
SEARU9:
	; --- scan forward from CURPOS, wrap once
	lhld	CURPOS
	shld	SC1
	xra	a
	sta	WRAPF
SEAR1:	lhld	SC1
	shld	SC3
	xra	a
	sta	SC2
	sta	SC2+1
SEAR2:	lda	PRLEN
	mov	e,a
	lda	SC2
	cmp	e
	jz	SEARF
	lhld	TXTLEN
	xchg
	lhld	SC3
	call	CMPHD
	jnc	SEARN
	lhld	SC3
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m		; the buffer byte
	call	UPCAS		; upcase it
	mov	b,a
	lda	SC2
	call	GETPRB		; pattern byte (already upcased)
	cmp	b
	jnz	SEARN
	lhld	SC3
	inx	h
	shld	SC3
	lhld	SC2
	inx	h
	shld	SC2
	jmp	SEAR2
SEARN:	lhld	SC1
	inx	h
	shld	SC1
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jc	SEAR1
	lda	WRAPF
	ora	a
	jnz	SEARNF
	mvi	a,1
	sta	WRAPF
	xra	a
	sta	SC1
	sta	SC1+1
	jmp	SEAR1
SEARF:	; match at SC1: set cursor after the match
	lda	PRLEN
	mov	e,a
	mvi	d,0
	lhld	SC1
	dad	d
	shld	CURPOS
	; count LFs before the match
	lhld	SC1
	shld	SC2
	xra	a
	sta	SC1
	sta	SC1+1
	sta	SC3
	sta	SC3+1
SEARF1:	lhld	SC2
	xchg
	lhld	SC1
	call	CMPHD
	jnc	SEARF2
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	SEARF1B
	lhld	SC3
	inx	h
	shld	SC3
SEARF1B:
	lhld	SC1
	inx	h
	shld	SC1
	jmp	SEARF1
SEARF2:	lhld	SC3
	shld	CURLN
	call	PASTCOL
	ret
SEARNF:
	mvi	a,7
	sta	MSGTAG
	ret
SEARC:	mvi	a,6
	sta	MSGTAG
	ret

; =========================================================================
; prompt: DE = prompt text, result in PRBUF/PRLEN. CY set = cancelled
; =========================================================================
PROMPT:
	push	d
	mvi	b,25
	mvi	c,1
	call	ESCPOS
	call	ESCK
	pop	d
	call	OUTSTR
	xra	a
	sta	PRLEN
PRM1:	call	RDK1B
	cpi	CR
	jz	PRMOK
	cpi	ESC
	jz	PRMC
	cpi	CTRLC
	jz	PRMC
	cpi	CTRLX
	jz	PRMC
	cpi	CTRLH
	jz	PRMBS
	cpi	DELK
	jz	PRMBS
	cpi	' '
	jc	PRM1
	cpi	DELK
	jnc	PRM1
	mov	c,a		; C = char (A is clobbered below)
	lda	PRLEN
	cpi	46
	jnc	PRM1
	lda	PRLEN
	mov	e,a
	mvi	d,0
	lxi	h,PRBUF
	dad	d
	mov	m,c
	lda	PRLEN
	inr	a
	sta	PRLEN
	mov	a,c
	call	OUTCH
	jmp	PRM1
PRMBS:	lda	PRLEN
	ora	a
	jz	PRM1
	dcr	a
	sta	PRLEN
	mvi	a,CTRLH
	call	OUTCH
	mvi	a,' '
	call	OUTCH
	mvi	a,CTRLH
	call	OUTCH
	jmp	PRM1
PRMOK:	xra	a
	ret
PRMC:	stc
	ret

; =========================================================================
; ^O save: write the buffer out (prompt for a name if none given)
; =========================================================================
DOSAVE:
	lda	HAVEFN
	ora	a
	jnz	WRITEF
	lxi	d,SWRITE
	call	PROMPT
	jc	SAVC
	call	FILLFCB
	jc	SAVC
	jmp	WRITEF
SAVC:	mvi	a,6
	sta	MSGTAG
	ret

; --- FILLFCB: parse PRBUF into the FCB name; CY clear = ok
FILLFCB:
	lda	PRLEN
	ora	a
	jz	FILLF9
	lxi	h,FCB+1
	shld	SC1
	mvi	b,11
FILLF1:	mvi	m,' '
	inx	h
	dcr	b
	jnz	FILLF1
	lxi	h,FCB+9
	mvi	m,'T'
	inx	h
	mvi	m,'X'
	inx	h
	mvi	m,'T'
	xra	a
	sta	SC3
	mvi	b,8
FILLF2:	lda	PRLEN
	mov	d,a
	lda	SC3
	cmp	d
	jz	FILLFOK
	lda	SC3
	call	GETPRB
	cpi	'.'
	jz	FILLF3
	call	UPCAS
	lhld	SC1
	mov	m,a
	inx	h
	shld	SC1
	dcr	b
	jz	FILLFSK
	lda	SC3
	inr	a
	sta	SC3
	jmp	FILLF2
FILLFSK:
	lda	PRLEN
	mov	d,a
	lda	SC3
	cmp	d
	jz	FILLFOK
	lda	SC3
	call	GETPRB
	cpi	'.'
	jz	FILLF3
	lda	SC3
	inr	a
	sta	SC3
	jmp	FILLFSK
FILLF3:	lda	SC3
	inr	a
	sta	SC3
	lxi	h,FCB+9
	shld	SC1
	mvi	b,3
FILLF4:	lda	PRLEN
	mov	d,a
	lda	SC3
	cmp	d
	jz	FILLFOK
	lda	SC3
	call	GETPRB
	cpi	'.'
	jz	FILLFOK
	call	UPCAS
	lhld	SC1
	mov	m,a
	inx	h
	shld	SC1
	dcr	b
	jz	FILLFOK
	lda	SC3
	inr	a
	sta	SC3
	jmp	FILLF4
FILLFOK:
	mvi	a,1
	sta	HAVEFN
	xra	a
	ret
FILLF9:	stc
	ret

; --- WRITEF: write the buffer out via BDOS 22/21/16 (CRLF + ^Z padding)
WRITEF:
	lda	HAVEFN
	ora	a
	jnz	WRF0
	lxi	d,SWRITE
	call	PROMPT
	jc	WRFC
	call	FILLFCB
	jc	WRFC
WRF0:	xra	a
	sta	FCB+32
	sta	FCB+33
	sta	FCB+34
	sta	FCB+35
	mvi	c,26
	lxi	d,DMA
	call	BDOS
	mvi	c,22
	lxi	d,FCB
	call	BDOS
	cpi	0FFh
	jz	WRFERR
	xra	a
	sta	SC1
	sta	SC1+1
	sta	SC2
	sta	SC2+1
	sta	PADS
WRF1:	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jnc	WRF2
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	WRF1B
	mvi	a,CR
	call	SAVEPUT
	mvi	a,LF
	call	SAVEPUT
	jmp	WRF1C
WRF1B:	cpi	CR
	jz	WRF1C
	call	SAVEPUT
WRF1C:	lhld	SC1
	inx	h
	shld	SC1
	jmp	WRF1
WRF2:	lda	PADS
	ora	a
	jnz	WRF3
	mvi	a,1
	sta	PADS
	mvi	a,SUBZ
	call	SAVEPUT
WRF3:	lhld	SC2
	mov	a,h
	ora	l
	jz	WRF4
	xra	a
	call	SAVEPUT
	jmp	WRF3
WRF4:	mvi	c,16
	lxi	d,FCB
	call	BDOS
	xra	a
	sta	MODF
	mvi	a,2
	sta	MSGTAG
	call	COUNTL
	shld	MSGNUM
	ret
WRFC:	mvi	a,6
	sta	MSGTAG
	ret
WRFERR:	mvi	a,8
	sta	MSGTAG
	ret

; --- SAVEPUT: byte in A into the record at DMA; flush at 128
SAVEPUT:
	push	psw
	lhld	SC2
	mov	e,l
	mov	d,h
	lxi	h,DMA
	dad	d
	pop	psw
	mov	m,a
	lhld	SC2
	inx	h
	shld	SC2
	mov	a,l
	cpi	128
	jnz	SAVEP9
	push	b
	push	d
	push	h
	mvi	c,21
	lxi	d,FCB
	call	BDOS
	pop	h
	pop	d
	pop	b
	xra	a
	sta	SC2
	sta	SC2+1
SAVEP9:	ret

; =========================================================================
; ^X exit (with modified-buffer prompt)
; =========================================================================
DOEXIT:
	lda	MODF
	ora	a
	jz	EXIT9
	lxi	d,SEXIT
	call	PROMPT
	jc	EXITC
	lda	PRLEN
	cpi	1
	jnz	EXITC
	lda	PRBUF
	cpi	'Y'
	jz	EXITY
	cpi	'y'
	jz	EXITY
	cpi	'N'
	jz	EXIT9
	cpi	'n'
	jz	EXIT9
	jmp	EXITC
EXITY:	call	WRITEF
	lda	MODF
	ora	a
	jnz	EXITC
EXIT9:	jmp	0
EXITC:	mvi	a,6
	sta	MSGTAG
	ret

; =========================================================================
; LOADF: initial file load (fn15/fn20), CR skipped, LF kept, ^Z stops
; =========================================================================
LOADF:
	mvi	c,15
	lxi	d,FCB
	call	BDOS
	cpi	0FFh
	jz	LOADNEW
	xra	a
	sta	FCB+32
	sta	FCB+33
	sta	FCB+34
	sta	FCB+35
	mvi	c,26
	lxi	d,DMA
	call	BDOS
LOADR:	mvi	c,20
	lxi	d,FCB
	call	BDOS
	ora	a
	jnz	LOADRD
	xra	a
	sta	SC1
LOADR1:	lda	SC1
	cpi	128
	jz	LOADR
	mov	e,a
	mvi	d,0
	lxi	h,DMA
	dad	d
	mov	a,m
	cpi	SUBZ
	jz	LOADRD
	cpi	CR
	jz	LOADR2
	call	APPB
LOADR2:	lda	SC1
	inr	a
	sta	SC1
	jmp	LOADR1
LOADRD:
	lhld	TXTLEN
	mov	a,h
	ora	l
	jz	LOADR3
	dcx	h
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jz	LOADR3
	mvi	a,LF
	call	APPB
LOADR3:
	call	COUNTL
	shld	MSGNUM
	mvi	a,1
	sta	MSGTAG
	lda	DROPF
	ora	a
	rz
	mvi	a,10
	sta	MSGTAG
	ret
LOADNEW:
	mvi	a,1
	sta	MSGTAG
	xra	a
	sta	MSGNUM
	sta	MSGNUM+1
	ret

; --- APPB: append byte in A to the text buffer (sets DROPF if full)
APPB:	push	psw
	lhld	TXTLEN
	lxi	d,TXTMAX
	call	CMPHD
	jc	APPB1
	mvi	a,1
	sta	DROPF
	pop	psw
	ret
APPB1:	lhld	TXTLEN
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	TXTLEN
	inx	h
	shld	TXTLEN
	ret

; =========================================================================
; REPAINT: full screen redraw
; =========================================================================
REPAINT:
	call	CLRSCR
	; --- title bar
	mvi	b,1
	mvi	c,1
	call	ESCPOS
	lxi	d,STTITLE
	call	OUTSTR
	lda	HAVEFN
	ora	a
	jz	RPTNEW
	mvi	b,8
	lxi	h,FCB+1
RPTN1:	mov	a,m
	cpi	' '
	jz	RPTN1B		; stop at the first blank
	call	OUTCH
	inx	h
	dcr	b
	jnz	RPTN1
RPTN1B:	mvi	a,'.'
	call	OUTCH
	mvi	b,3
	lxi	h,FCB+9
RPTN2:	mov	a,m
	cpi	' '
	jz	RPTN3		; blank extension: no dot tail... keep simple
	call	OUTCH
	inx	h
	dcr	b
	jnz	RPTN2
	jmp	RPTN3
RPTNEW:	lxi	d,STNEW
	call	OUTSTR
RPTN3:	lda	MODF
	ora	a
	jz	RPTN4
	lxi	d,STMOD
	call	OUTSTR
RPTN4:	lxi	d,STPOS
	call	OUTSTR
	lhld	CURLN
	inx	h
	call	PRDEC
	lxi	d,STCOMMA
	call	OUTSTR
	lhld	CURCOL
	call	PRDEC
	call	ESCK
	; --- text window: rows 2..22 from TOPPTR
	lhld	TOPPTR
	shld	SC1
	mvi	a,2
	sta	ROWC
RPTWL:	lda	ROWC
	cpi	2+NLINES
	jnc	RPTWD
	mov	b,a
	mvi	c,1
	call	ESCPOS
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jnc	RPTBLANK
	xra	a
	sta	SC2
	sta	SC2+1
RPTLL:	lda	SC2
	cpi	80
	jz	RPTLD
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jnc	RPTLD
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jz	RPTLF
	push	psw
	lhld	SC2
	mov	e,l
	mov	d,h
	lxi	h,LINBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC2
	inx	h
	shld	SC2
	lhld	SC1
	inx	h
	shld	SC1
	jmp	RPTLL
RPTLF:	lhld	SC1
	inx	h
	shld	SC1
RPTLD:	lhld	SC2
	mov	e,l
	mov	d,h
	lxi	h,LINBUF
	dad	d
	mvi	m,'$'
	; print per-char if the line contains a '$'
	xra	a
	sta	SC3
	sta	SC3+1
RPTSC:	lda	SC2
	mov	e,a
	lda	SC3
	cmp	e
	jnc	RPTPR		; idx >= len: no '$' in the line
	lda	SC3
	mov	e,a
	mvi	d,0
	lxi	h,LINBUF
	dad	d
	mov	a,m
	cpi	'$'
	jz	RPTCH
	lda	SC3
	inr	a
	sta	SC3
	jmp	RPTSC
RPTCH:	xra	a
	sta	SC3
RPTCH1:	lda	SC2
	mov	e,a
	lda	SC3
	cmp	e
	jnc	RPTNE
	lda	SC3
	mov	e,a
	mvi	d,0
	lxi	h,LINBUF
	dad	d
	mov	a,m
	call	OUTCH
	lda	SC3
	inr	a
	sta	SC3
	jmp	RPTCH1
RPTPR:	lxi	d,LINBUF
	call	OUTSTR
	jmp	RPTNE
RPTBLANK:
RPTNE:	call	ESCK
	lda	ROWC
	inr	a
	sta	ROWC
	jmp	RPTWL
	; --- shortcut + status rows
RPTWD:	mvi	b,23
	mvi	c,1
	call	ESCPOS
	lxi	d,STHELP1
	call	OUTSTR
	call	ESCK
	mvi	b,24
	mvi	c,1
	call	ESCPOS
	lxi	d,STHELP2
	call	OUTSTR
	call	ESCK
	mvi	b,25
	mvi	c,1
	call	ESCPOS
	call	ESCK
	call	RSTATUS
	; --- park the cursor on the current line
	lhld	TOPLN
	mov	e,l
	mov	d,h
	lhld	CURLN
	call	SUBDE
	inx	h
	mov	a,l
	adi	2
	mov	b,a
	lhld	CURCOL
	mov	a,l
	cpi	80
	jc	RPTC1
	mvi	a,79
RPTC1:	inr	a
	mov	c,a
	call	ESCPOS
	ret

; --- RSTATUS: render the status message by tag
RSTATUS:
	lda	MSGTAG
	ora	a
	rz
	cpi	1
	jz	RST1
	cpi	2
	jz	RST2
	cpi	3
	jz	RST3
	cpi	4
	jz	RST4
	cpi	5
	jz	RST5
	cpi	6
	jz	RST6
	cpi	7
	jz	RST7
	cpi	8
	jz	RST8
	cpi	10
	jz	RST10
	ret
RST1:	lhld	MSGNUM
	mov	a,h
	ora	l
	jnz	RST1B
	lxi	d,SMNEW
	call	OUTSTR
	ret
RST1B:	lxi	d,SMREAD
	call	OUTSTR
	lhld	MSGNUM
	call	PRDEC
	lxi	d,SMLIN
	call	OUTSTR
	ret
RST2:	lxi	d,SMWROTE
	call	OUTSTR
	lhld	MSGNUM
	call	PRDEC
	lxi	d,SMLIN
	call	OUTSTR
	ret
RST3:	lxi	d,SMPOS
	call	OUTSTR
	lhld	CURLN
	inx	h
	call	PRDEC
	lxi	d,SMCOMMA
	call	OUTSTR
	lhld	CURCOL
	call	PRDEC
	ret
RST4:	lxi	d,SMFULL
	call	OUTSTR
	ret
RST5:	lxi	d,SMNOTH
	call	OUTSTR
	ret
RST6:	lxi	d,SMCANC
	call	OUTSTR
	ret
RST7:	lxi	d,SMNOTF
	call	OUTSTR
	ret
RST8:	lxi	d,SMWERR
	call	OUTSTR
	ret
RST10:
	lxi	d,SMTRUNC
	call	OUTSTR
	ret

; =========================================================================
; ^G help screen
; =========================================================================
DOHELP:
	call	CLRSCR
	lxi	h,HELPTB
	mvi	b,1
DOHL1:	mov	e,m
	inx	h
	mov	d,m
	inx	h
	mov	a,d
	ora	e
	jz	DOHL9
	push	h
	push	d
	mvi	c,1
	call	ESCPOS
	pop	d
	call	OUTSTR
	pop	h
	inr	b
	jmp	DOHL1
DOHL9:	call	RDK1B
	ret

; =========================================================================
; string and data tables
; =========================================================================
STTITLE: db	"NANO80 1.0  File: $"
STNEW:	db	"New Buffer$"
STMOD:	db	"  Modified$"
STPOS:	db	"  line $"
STCOMMA: db	", col $"
STHELP1: db	"^X exit  ^O save  ^K cut  ^U paste  ^W where  ^G help  ^C pos$"
STHELP2: db	"^F fwd  ^B back  ^P prev line  ^N next line  ^Y/^V page  arrows$"
SMREAD:	db	"[ Read $"
SMLIN:	db	" lines ]$"
SMNEW:	db	"[ New File ]$"
SMWROTE: db	"[ Wrote $"
SMPOS:	db	"line $"
SMCOMMA: db	", col $"
SMFULL:	db	"[ Buffer full ]$"
SMNOTH:	db	"[ Nothing to cut ]$"
SMCANC:	db	"[ Cancelled ]$"
SMNOTF:	db	"[ Not found ]$"
SMWERR:	db	"[ Error writing file ]$"
SMTRUNC: db	"[ File too long: truncated ]$"
SSEARCH: db	"Search: $"
SWRITE:	db	"File Name to Write: $"
SEXIT:	db	"Save modified buffer?  (Y/N)  $"
PTAB:	dw	10000,1000,100,10,1,0
HELPTB:
	dw	HLP1,HLP2,HLP3,HLP4,HLP5,HLP6,HLP7,HLP8
	dw	HLP9,HLP10,HLP11,HLP12,HLP13,0
HLP1:	db	"NANO80 Help - press any key to return$"
HLP2:	db	" cursor: arrows or ^F forward  ^B back$"
HLP3:	db	"          ^P previous line  ^N next line$"
HLP4:	db	"          ^A line start  ^E line end$"
HLP5:	db	"          ^Y previous page  ^V next page$"
HLP6:	db	" editing: type to insert  Enter splits the line$"
HLP7:	db	"          BS/DEL delete left  ^D delete right$"
HLP8:	db	"          TAB next 8-column stop$"
HLP9:	db	" ^K cut line (consecutive ^Ks append)  ^U paste$"
HLP10:	db	" ^W where is (search forward, case-insensitive)$"
HLP11:	db	" ^O write out  ^X exit$"
HLP12:	db	" ^C cursor position in the status line$"
HLP13:	db	"$"
