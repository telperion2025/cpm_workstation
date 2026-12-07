; ---------------------------------------------------------------------------
; VI80.COM — a vi-flavoured modal full-screen text editor for CP/M 2.2
;
; Clean-room 8080 implementation. The original vi (Bill Joy, BSD) is
; SEMANTIC REFERENCE ONLY — modal editing model, motions, operators,
; colon/search command line and screen layout. No vi source is
; included or derived (LICENSES/README.md).
;
; House architecture (NANO80/CC80/BAS80/PAS80): direct BDOS I/O —
; fn 2/9 console out, fn 6 direct console in (unechoed; the editor
; paints its own echo), fn 15/20/16 file read, fn 22/26/21/16 file
; write, warm boot (jmp 0) on exit. Screen: 80x25 via Tier-2 console
; escapes (cpmw/console.py: CUP, EL, ED2).
;
; Screen: rows 1..23 text window (vi-style: lines past the buffer end
; are marked with '~'), row 24 message/prompt line (':' and '/'), row
; 25 status line (file, Modified, line/col, mode).
;
; Buffer invariant (as NANO80): text is N lines, each terminated by LF;
; buffer empty (TXTLEN=0) or ends with LF; CR stripped on load, CRLF +
; ^Z re-emitted on save. Cursor model: CURPOS = byte offset, CURLN =
; line index, CURCOL = chars from line start; in command mode the
; cursor is CLAMPed onto the last char of a non-empty line (vi EOL
; semantics); GOALC is the vertical-motion goal column (curswant).
;
; Memory: image at 0100h (code + cells)
;         undo buffer 03000h.. (16 KB snapshot)
;         cut buffer  07000h.. (2 KB)
;         text buffer 09000h.. (16 KB max)
;         stack top 0DC00h (BDOS begins 0E800h)
; Part of CPM_Workstation. MIT licence.
; ---------------------------------------------------------------------------

FCB	equ	005Ch		; primary FCB (CCP fills it from the tail)
DMA	equ	0080h		; default DMA address
BDOS	equ	0005h
TXTBUF	equ	09000h
TXTMAX	equ	03F00h		; max text bytes (16 KB - margin)
CUTBUF	equ	07000h
CUTMAX	equ	007F0h		; max cut bytes (2 KB - margin)
UNDOBUF	equ	03000h
STK	equ	0DC00h
LF	equ	0Ah
CR	equ	0Dh
ESC	equ	1Bh
SUBZ	equ	1Ah
CTRLB	equ	02h
CTRLD	equ	04h
CTRLF	equ	06h
CTRLG	equ	07h
CTRLH	equ	08h
TABK	equ	09h
CTRLN	equ	0Eh
CTRLP	equ	10h
CTRLU	equ	15h
DELK	equ	7Fh
KUP	equ	81h		; synthetic codes for arrow sequences
KDOWN	equ	82h
KRIGHT	equ	83h
KLEFT	equ	84h
NLINES	equ	23		; text window rows 1..23
HPAGE	equ	11		; ^D/^U half-page

	org	0100h
	jmp	START

; =========================================================================
; RAM cells
; =========================================================================
TXTLEN:	ds	2		; bytes used in the text buffer
CURPOS:	ds	2		; cursor byte offset
CURLN:	ds	2		; cursor line index
CURCOL:	ds	2		; cursor column (chars from line start)
GOALC:	ds	2		; vertical-motion goal column (curswant)
TOPLN:	ds	2		; first displayed line index
TOPPTR:	ds	2		; byte offset of TOPLN's start
MODF:	ds	1
MODE:	ds	1		; 0 = command, 1 = insert
PEND:	ds	1		; pending operator: 0, 'd', 'Z'
CUTLEN:	ds	2
GAPPOS:	ds	2		; paste insertion point
PUTF:	ds	1		; put flag: 0 = after (p), 1 = before (P)
UNDOL:	ds	2		; undo snapshot length
UNDOV:	ds	1		; undo valid
UNDOCP:	ds	2
UNDOLN:	ds	2
UNDOLC:	ds	2
PATLEN:	ds	1		; last search pattern length (pattern in PRBUF)
MSGTAG:	ds	1		; 0 none, 1 read-n, 2 wrote-n, 4 buffer-full,
			; 5 nothing-to-cut, 6 cancelled, 7 not-found,
			; 8 write-error, 9 no-write, 10 truncated,
			; 11 position, 12 nothing-to-undo,
			; 13 not-an-editor-command
MSGNUM:	ds	2
MSGNU2:	ds	2
HAVEFN:	ds	1
DROPF:	ds	1		; load dropped bytes (too long)
WRAPF:	ds	1		; search wrapped / backward-found flag
PADS:	ds	1		; save: ^Z pad emitted
ROWC:	ds	1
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
PBSH:	ds	1		; RDKEY pushback char + 1 (0 = none)
KEYC:	ds	1		; key passed through DISPATCH
FILLST:	ds	1		; FILLFCB start index (":w NAME" -> 2)
LINBUF:	ds	82		; one display line + '$'
PRBUF:	ds	48		; prompt input buffer
PRLEN:	ds	1

; =========================================================================
; startup
; =========================================================================
START:	lxi	sp,STK
	xra	a
	sta	MODF
	sta	MODE
	sta	PEND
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
	sta	GOALC
	sta	GOALC+1
	sta	TXTLEN
	sta	TXTLEN+1
	sta	UNDOV
	sta	PBSH
	sta	PATLEN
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
; ESC [ A/B/C/D translate to KUP/KDOWN/KRIGHT/KLEFT; a lone ESC is
; returned as ESC and the char consumed by the '[' check is pushed
; back (vi needs a bare ESC for insert->command).
; =========================================================================
RDKEY:	xra	a
	sta	MSGTAG
RDKEY0:	lda	PBSH
	ora	a
	jz	RDKEY1
	dcr	a			; A = pushed char
	push	psw
	xra	a
	sta	PBSH
	pop	psw
	ret
RDKEY1:	mvi	c,6
	mvi	e,0FDh
	call	BDOS
	ora	a
	jz	RDKEY1
	cpi	ESC
	rnz
	call	RDK1B
	cpi	'['
	jz	RDK_CS
	inr	a		; not CSI: push the consumed char back
	sta	PBSH
	mvi	a,ESC
	ret
RDK_CS:	call	RDK1B
	cpi	'A'
	jz	RDKUP
	cpi	'B'
	jz	RDKDN
	cpi	'C'
	jz	RDKRT
	cpi	'D'
	jz	RDKLT
	mvi	a,ESC		; unknown sequence: swallow, return ESC
	ret
RDKUP:	mvi	a,KUP
	ret
RDKDN:	mvi	a,KDOWN
	ret
RDKRT:	mvi	a,KRIGHT
	ret
RDKLT:	mvi	a,KLEFT
	ret

; blocking single char, no translation
RDK1B:	mvi	c,6
	mvi	e,0FDh
	call	BDOS
	ora	a
	jz	RDK1B
	ret

; TAKEPB: A = pushed char if any (CY set = none pending)
TAKEPB:	lda	PBSH
	ora	a
	stc
	rz
	dcr	a
	push	psw
	xra	a
	sta	PBSH
	pop	psw
	ora	a
	rnc

; =========================================================================
; DISPATCH: A = key. Split by MODE and PEND.
; =========================================================================
DISPATCH:
	sta	KEYC			; keep the key: MODE/PEND loads clobber A
	lda	MODE
	ora	a
	jnz	DISPINS
	lda	PEND
	ora	a
	jnz	DISPPEND
	lda	KEYC
	; ---------------- command mode
	cpi	CTRLB
	jz	PAGEUP
	cpi	CTRLF
	jz	PAGEDOWN
	cpi	CTRLD
	jz	HPAGED
	cpi	CTRLU
	jz	HPAGEU
	cpi	CTRLG
	jz	DOPOS
	cpi	CTRLH
	jz	CURH
	cpi	CTRLN
	jz	CURJ
	cpi	CTRLP
	jz	CURK
	cpi	CR
	jz	DOCRDOWN
	cpi	LF
	jz	DOCRDOWN
	cpi	KUP
	jz	CURK
	cpi	KDOWN
	jz	CURJ
	cpi	KRIGHT
	jz	CURRC
	cpi	KLEFT
	jz	CURH
	cpi	'h'
	jz	CURH
	cpi	'l'
	jz	CURRC
	cpi	' '
	jz	CURRC
	cpi	'j'
	jz	CURJ
	cpi	'k'
	jz	CURK
	cpi	'0'
	jz	DOZERO
	cpi	'$'
	jz	DODOLLAR
	cpi	'^'
	jz	DOHAT
	cpi	'w'
	jz	CURW
	cpi	'W'
	jz	CURW
	cpi	'b'
	jz	CURB
	cpi	'B'
	jz	CURB
	cpi	'e'
	jz	CURE
	cpi	'E'
	jz	CURE
	cpi	'G'
	jz	DOGOTO
	cpi	'x'
	jz	DEXCH
	cpi	'X'
	jz	DOXLEFT
	cpi	'd'
	jz	SETPENDD
	cpi	'D'
	jz	DODDEOL
	cpi	'C'
	jz	DOCCHANGE
	cpi	'S'
	jz	DOSCHANGE
	cpi	's'
	jz	DOSMALL
	cpi	'r'
	jz	DOREPL
	cpi	'J'
	jz	DOJOIN
	cpi	'u'
	jz	DOUNDO
	cpi	'p'
	jz	DOPUTA
	cpi	'P'
	jz	DOPUTB
	cpi	'/'
	jz	DOSEARCH
	cpi	'n'
	jz	DOSEARCHN
	cpi	'N'
	jz	DOSEARCHB
	cpi	'i'
	jz	DOINS
	cpi	'I'
	jz	DOINSHAT
	cpi	'a'
	jz	DOAPPEND
	cpi	'A'
	jz	DOAPPENDE
	cpi	'o'
	jz	DOOPEN
	cpi	'O'
	jz	DOOPENABOVE
	cpi	':'
	jz	DOCOLON
	cpi	'Z'
	jz	SETPENDZ
	ret
DISPPEND:
	xra	a
	sta	PEND
	lda	KEYC
	cpi	'd'
	jz	DODD
	cpi	'w'
	jz	DODW
	cpi	'$'
	jz	DODDEOL
	cpi	'Z'
	jz	DOZZ
	ret
SETPENDD:
	mvi	a,'d'
	sta	PEND
	ret
SETPENDZ:
	mvi	a,'Z'
	sta	PEND
	ret

	; ---------------- insert mode
DISPINS:
	lda	KEYC
	cpi	ESC
	jnz	INSI1
INSESC:	xra	a
	sta	MODE
	call	CLAMP
	call	SETGOAL
	ret
INSI1:	cpi	CR
	jz	DOCR
	cpi	CTRLH
	jz	DELBS
	cpi	DELK
	jz	DELBS
	cpi	TABK
	jz	DOTAB
	cpi	KUP
	jz	CURK
	cpi	KDOWN
	jz	CURJ
	cpi	KRIGHT
	jz	CURRIGHT
	cpi	KLEFT
	jz	CURLEFT
	cpi	' '
	jc	DISP9		; other control codes: ignore
	cpi	DELK
	jnc	DISP9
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

; PREVLS: HL = offset; result HL = start offset of the line containing
; the byte at HL-1.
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
	push	d			; keep TXTLEN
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
	push	h			; LF offset / TXTLEN
	lhld	SC1
	xchg			; DE = original offset
	pop	h
	call	SUBDE			; HL = LF - offset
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

; FIXCUR: recompute CURLN and CURCOL from CURPOS
FIXCUR:
	lhld	CURPOS
	shld	SC1
	xra	a
	sta	SC2
	sta	SC2+1
	sta	SC3
	sta	SC3+1
FIXC1:	lhld	SC1
	xchg			; DE = CURPOS
	lhld	SC3
	call	CMPHD
	jnc	FIXC2
	lhld	SC3
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jnz	FIXC1B
	lhld	SC2
	inx	h
	shld	SC2
FIXC1B:
	lhld	SC3
	inx	h
	shld	SC3
	jmp	FIXC1
FIXC2:	lhld	SC2
	shld	CURLN
	call	PASTCOL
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
	sta	SUPP			; suppress leading zeros
	lxi	h,PTAB
PRD1:	mov	e,m
	inx	h
	mov	d,m
	inx	h
	mov	a,d
	ora	e
	jz	PRD9
	shld	TBLP			; power stays in DE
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

; CHATCUR: A = TXTBUF[CURPOS]
CHATCUR:
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	ret

; CLSCH: A = char -> A = class (0 ws incl LF/TAB, 1 word alnum/_, 2 punct)
CLSCH:	cpi	LF
	jz	CLS0
	cpi	' '
	jz	CLS0
	cpi	TABK
	jz	CLS0
	cpi	'_'
	jz	CLS1
	cpi	'0'
	jc	CLS2
	cpi	'9'+1
	jc	CLS1
	cpi	'A'
	jc	CLS2
	cpi	'Z'+1
	jc	CLS1
	cpi	'a'
	jc	CLS2
	cpi	'z'+1
	jc	CLS1
	jmp	CLS2
CLS0:	xra	a
	ret
CLS1:	mvi	a,1
	ret
CLS2:	mvi	a,2
	ret

; CLAMP: command-mode cursor fixup — if the cursor sits on an LF (end of
; a non-empty line), pull it back onto the last char (vi EOL semantics).
CLAMP:	lda	MODE
	ora	a
	rnz			; insert mode: never clamp
	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	CURPOS
	call	CMPHD
	jnc	CLAMP1		; CURPOS >= TXTLEN
	call	CHATCUR
	cpi	LF
	rnz
	lhld	CURCOL
	mov	a,h
	ora	l
	rz			; empty line: stay
	dcx	h
	shld	CURCOL
	lhld	CURPOS
	dcx	h
	shld	CURPOS
	ret
CLAMP1:
	lhld	TXTLEN
	mov	a,h
	ora	l
	rz			; empty buffer: stay at 0
	dcx	h
	shld	CURPOS
	call	PASTCOL
	ret

; SETGOAL: GOALC = CURCOL
SETGOAL:
	lhld	CURCOL
	shld	GOALC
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
	call	SUBDE			; HL = CURLN - TOPLN
	mov	a,l
	cpi	NLINES
	rc				; < NLINES: visible
	; scroll down: TOPLN = CURLN - (NLINES-1)
	lhld	CURLN
	lxi	d,NLINES-1
	call	SUBDE
	shld	TOPLN
	call	LSTRT
	shld	SC1
	mvi	b,NLINES-1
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
; cursor movement (command-mode flavours keep GOALC and clamp)
; =========================================================================

; CURRC: vi 'l' — stop at end of line
CURRC:	call	CHKEND
	rc
	call	CHATCUR
	cpi	LF
	rz
	call	CURRIGHT
	call	SETGOAL
	call	CLAMP
	ret

; CURH: vi 'h' — stop at line start
CURH:	lhld	CURCOL
	mov	a,h
	ora	l
	rz
	call	CURLEFT
	call	SETGOAL
	call	CLAMP
	ret

CURRIGHT:
	call	CHKEND
	rc				; at end of buffer
	call	CHATCUR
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
	inx	h			; next line start = LF + 1
	call	CMPHD
	rnc				; the last LF: stay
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
	call	CHATCUR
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

; ADVGOAL: advance CURPOS/CURCOL toward the goal column in SC2,
; stopping at end of line or buffer
ADVGOAL:
AG1:	lhld	CURCOL
	xchg			; DE = CURCOL
	lhld	SC2
	call	CMPHD
	rnc				; CURCOL >= goal
	call	CHKEND
	rc
	call	CHATCUR
	cpi	LF
	rz
	lhld	CURPOS
	inx	h
	shld	CURPOS
	lhld	CURCOL
	inx	h
	shld	CURCOL
	jmp	AG1

; CURJ: vi 'j' — down one line, restore goal column, clamp
CURJ:	lhld	GOALC
	shld	SC2
	lhld	CURPOS
	shld	SC3
	call	CURDOWN
	lhld	CURPOS
	xchg			; DE = new CURPOS
	lhld	SC3
	call	CMPHD
	rz				; did not move (last line)
	call	ADVGOAL
	call	CLAMP
	ret

; CURK: vi 'k'
CURK:	lhld	GOALC
	shld	SC2
	lhld	CURLN
	mov	a,h
	ora	l
	rz				; first line
	lhld	CURPOS
	shld	SC3
	call	CURUP
	lhld	CURPOS
	xchg
	lhld	SC3
	call	CMPHD
	rz
	call	ADVGOAL
	call	CLAMP
	ret

CURUP:	lhld	CURLN
	mov	a,h
	ora	l
	rz
	call	LSTRT
	mov	a,h
	ora	l
	jz	CURUP0
	dcx	h			; the previous line's LF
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
	rnc				; no next LF
	shld	SC1
	lhld	TXTLEN
	xchg
	lhld	SC1
	inx	h			; LF + 1
	call	CMPHD
	rnc				; LF was the last byte: stay
	shld	CURPOS
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	call	LNINC
	ret

; DOZERO: vi '0'
DOZERO:	call	CURHOME
	call	SETGOAL
	ret

CURHOME:
	call	LSTRT
	shld	CURPOS
	xra	a
	sta	CURCOL
	sta	CURCOL+1
	ret

; DODOLLAR: vi '$'
DODOLLAR:
	call	CUREND
	call	SETGOAL
	call	CLAMP
	ret

CUREND:	lhld	CURPOS
	call	TOEOL			; HL = distance to EOL
	mov	e,l
	mov	d,h
	push	d
	lhld	CURCOL
	dad	d
	shld	CURCOL			; col += distance
	pop	d
	lhld	CURPOS
	dad	d
	shld	CURPOS
	ret

; DOHAT: vi '^' — first non-blank of the line
DOHAT:	call	CURHOME
DOHT1:	call	CHKEND
	rc
	call	CHATCUR
	cpi	' '
	jz	DOHT2
	cpi	TABK
	rnz
DOHT2:	lhld	CURPOS
	inx	h
	shld	CURPOS
	lhld	CURCOL
	inx	h
	shld	CURCOL
	jmp	DOHT1

; DOCRDOWN: CR/LF in command mode — down one line, first non-blank
DOCRDOWN:
	call	CURJ
	jmp	DOHAT

; CURW: vi 'w' — next word start
CURW:	call	CHKEND
	rc
	call	CHATCUR
	call	CLSCH
	mov	b,a			; B = start class
CURW1:	call	CHKEND
	rc	CURW9
	call	CHATCUR
	call	CLSCH
	cmp	b
	jnz	CURW2
	lhld	CURPOS
	inx	h
	shld	CURPOS
	jmp	CURW1
CURW2:	call	CHATCUR
	call	CLSCH
	ora	a
	jnz	CURW9
	lhld	CURPOS
	inx	h
	shld	CURPOS
	jmp	CURW2
CURW9:	call	FIXCUR
	call	SETGOAL
	call	CLAMP
	ret

; CURB: vi 'b' — previous word start
CURB:	lhld	CURPOS
	mov	a,h
	ora	l
	rz
	dcx	h
	shld	CURPOS
CURB1:	lhld	CURPOS
	mov	a,h
	ora	l
	jz	CURB9
	call	CHATCUR
	call	CLSCH
	ora	a
	jnz	CURB2
	lhld	CURPOS
	dcx	h
	shld	CURPOS
	jmp	CURB1
CURB2:	call	CHATCUR
	call	CLSCH
	mov	b,a
CURB3:	lhld	CURPOS
	mov	a,h
	ora	l
	jz	CURB9
	dcx	h
	shld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	call	CLSCH
	cmp	b
	jnz	CURB9
	lhld	SC1
	shld	CURPOS
	jmp	CURB3
CURB9:	call	FIXCUR
	call	SETGOAL
	call	CLAMP
	ret

; CURE: vi 'e' — end of next word (cursor ON the last char)
CURE:	call	CHKEND
	rc	CURE9
CURE1:	call	CHKEND
	rc	CURE9
	call	CHATCUR
	call	CLSCH
	ora	a
	jnz	CURE2
	lhld	CURPOS
	inx	h
	shld	CURPOS
	jmp	CURE1
CURE2:	call	CHATCUR
	call	CLSCH
	mov	b,a
CURE3:	call	CHKEND
	rc	CURE9
	lhld	CURPOS
	inx	h
	shld	SC1
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	rnc	CURE9
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	call	CLSCH
	cmp	b
	jnz	CURE9
	lhld	SC1
	shld	CURPOS
	jmp	CURE3
CURE9:	call	FIXCUR
	call	SETGOAL
	call	CLAMP
	ret

; DOGOTO: vi 'G' — last line
DOGOTO:	lhld	TXTLEN
	mov	a,h
	ora	l
	rz
	dcx	h
	shld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	cpi	LF
	jz	DOGT1
	lhld	TXTLEN
	jmp	DOGT2
DOGT1:	lhld	SC1
DOGT2:	call	PREVLS
	shld	CURPOS
	call	FIXCUR
	xra	a
	sta	GOALC
	sta	GOALC+1
	ret

PAGEUP:	mvi	b,NLINES
PGUP1:	push	b
	call	CURK
	pop	b
	dcr	b
	jnz	PGUP1
	ret

PAGEDOWN:
	mvi	b,NLINES
PGDN1:	push	b
	call	CURJ
	pop	b
	dcr	b
	jnz	PGDN1
	ret

HPAGED:	mvi	b,HPAGE
HPGD1:	push	b
	call	CURJ
	pop	b
	dcr	b
	jnz	HPGD1
	ret

HPAGEU:	mvi	b,HPAGE
HPGU1:	push	b
	call	CURK
	pop	b
	dcr	b
	jnz	HPGU1
	ret

DOPOS:	mvi	a,11			; position message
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
	call	SUBDE			; HL = count
	mov	b,h
	mov	c,l
	mov	a,b
	ora	c
	rz
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d			; HL = TXTBUF + CURPOS
	dad	b			; HL = TXTBUF + TXTLEN
	dcx	h			; last byte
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
	call	SUBDE			; HL = TXTLEN - CURPOS
	mov	a,h
	ora	l
	rz				; nothing after the cursor
	dcx	h			; count - 1
	mov	b,h
	mov	c,l
	mov	a,b
	ora	c
	rz
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d			; HL = dest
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

; SHIFTGN: shift [GAPPOS, TXTLEN) up by CUTLEN bytes (paste gap)
SHIFTGN:
	lhld	GAPPOS
	xchg
	lhld	TXTLEN
	call	SUBDE
	shld	SC1			; SC1 = count
	mov	a,h
	ora	l
	jz	SHGND
	lhld	CUTLEN
	shld	SC2			; SC2 = gap
	lhld	TXTLEN
	dcx	h
	shld	SC3			; SC3 = src offset
SHGNL:	; TXTBUF[SC3+SC2] = TXTBUF[SC3]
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
	dad	d			; HL = dest offset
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
	jnz	SHGNL
SHGND:	ret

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
DELFWD:	call	CHKEND
	rc
	call	SHIFTDN1
	lhld	TXTLEN
	dcx	h
	shld	TXTLEN
	mvi	a,1
	sta	MODF
	ret

; DELBS: delete the char left of the cursor (BS at col 0 joins lines)
DELBS:	lhld	CURPOS
	mov	a,h
	ora	l
	rz
	call	CURLEFT
	jmp	DELFWD

; DOTAB: insert spaces to the next 8-column stop
DOTAB:	lhld	CURCOL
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
; undo: whole-buffer single-level snapshot
; =========================================================================

; SNAPSHOT: save buffer + cursor to UNDOBUF, mark valid
SNAPSHOT:
	xra	a
	sta	SC1
	sta	SC1+1
SNAP1:	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	SC1
	call	CMPHD
	jnc	SNAP2
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,UNDOBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC1
	inx	h
	shld	SC1
	jmp	SNAP1
SNAP2:	lhld	TXTLEN
	shld	UNDOL
	lhld	CURPOS
	shld	UNDOCP
	lhld	CURLN
	shld	UNDOLN
	lhld	CURCOL
	shld	UNDOLC
	mvi	a,1
	sta	UNDOV
	ret

; DOUNDO: vi 'u'
DOUNDO:
	lda	UNDOV
	ora	a
	jnz	DU1
	mvi	a,12
	sta	MSGTAG
	ret
DU1:	xra	a
	sta	SC1
	sta	SC1+1
DU2:	lhld	UNDOL
	xchg			; DE = UNDOL
	lhld	SC1
	call	CMPHD
	jnc	DU3
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,UNDOBUF
	dad	d
	mov	a,m
	push	psw
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC1
	inx	h
	shld	SC1
	jmp	DU2
DU3:	lhld	UNDOL
	shld	TXTLEN
	lhld	UNDOCP
	shld	CURPOS
	lhld	UNDOLN
	shld	CURLN
	lhld	UNDOLC
	shld	CURCOL
	xra	a
	sta	UNDOV
	mvi	a,1
	sta	MODF
	ret

; =========================================================================
; delete/cut: CUTRANGE cuts [SC4, SC5) to the cut buffer and deletes it
; =========================================================================
CUTRANGE:
	lhld	SC4
	xchg			; DE = from
	lhld	SC5
	call	SUBDE			; HL = to - from
	shld	CUTLEN			; N = to - from
	mov	a,h
	ora	l
	jnz	CUTR1
	mvi	a,5
	sta	MSGTAG
	ret
CUTR1:	lhld	CUTLEN
	lxi	d,CUTMAX+1
	call	CMPHD
	jnc	CUTR2			; too big for the cut buffer: skip copy
	xra	a
	sta	SC1
	sta	SC1+1
CUTC1:	lhld	CUTLEN
	xchg			; DE = CUTLEN
	lhld	SC1
	call	CMPHD
	jnc	CUTR2
	lhld	SC4			; from + i
	mov	e,l
	mov	d,h
	lhld	SC1
	dad	d
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,CUTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC1
	inx	h
	shld	SC1
	jmp	CUTC1
CUTR2:	; shift [SC5, TXTLEN) down to SC4
	lhld	SC4
	shld	SC3			; dest ptr
	lhld	SC5
	shld	SC2			; src ptr
CUTR3:	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	SC2
	call	CMPHD
	jnc	CUTR4
	lhld	SC2
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	SC3
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC2
	inx	h
	shld	SC2
	lhld	SC3
	inx	h
	shld	SC3
	jmp	CUTR3
CUTR4:	lhld	SC3
	shld	TXTLEN
	lhld	SC4
	shld	CURPOS
	call	FIXCUR
	mvi	a,1
	sta	MODF
	ret

; DODD: vi 'dd'
DODD:	call	SNAPSHOT
	call	LSTRT
	shld	SC4
	call	NEXTLF
	jnc	DODD1
	inx	h
DODD1:	shld	SC5
	jmp	CUTRANGE

; DODW: vi 'dw'
DODW:	call	SNAPSHOT
	lhld	CURPOS
	shld	SC4
	call	CURW
	lhld	CURPOS
	shld	SC5
	jmp	CUTRANGE

; DODDEOL: vi 'd$' / 'D'
DODDEOL:
	call	SNAPSHOT
	lhld	CURPOS
	shld	SC4
	call	NEXTLF
	shld	SC5
	jmp	CUTRANGE

; DEXCH: vi 'x'
DEXCH:	call	CHKEND
	rc
	call	CHATCUR
	cpi	LF
	rz
	call	SNAPSHOT
	call	SHIFTDN1
	lhld	TXTLEN
	dcx	h
	shld	TXTLEN
	mvi	a,1
	sta	MODF
	call	CLAMP		; x at EOL: land on the new last char
	ret

; DOXLEFT: vi 'X'
DOXLEFT:
	lhld	CURCOL
	mov	a,h
	ora	l
	rz
	call	CURLEFT
	jmp	DEXCH

; DOCCHANGE: vi 'C'
DOCCHANGE:
	call	DODDEOL
	mvi	a,1
	sta	MODE
	ret

; DOSCHANGE: vi 'S'
DOSCHANGE:
	call	SNAPSHOT
	call	CURHOME
	lhld	CURPOS
	shld	SC4
	call	NEXTLF
	shld	SC5
	call	CUTRANGE
	mvi	a,1
	sta	MODE
	ret

; DOSMALL: vi 's'
DOSMALL:
	call	DEXCH
	mvi	a,1
	sta	MODE
	ret

; DOREPL: vi 'r'
DOREPL:
	call	RDK1B
	mov	b,a
	call	SNAPSHOT
	mov	a,b
	cpi	CR
	jz	DOREPCR
	cpi	' '
	rc				; control: ignore
	cpi	DELK
	rnc
	call	CHKEND
	rc
	call	CHATCUR
	cpi	LF
	rz
	mov	a,b			; store the replacement
	lhld	CURPOS
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	m,a
	mvi	a,1
	sta	MODF
	ret
DOREPCR:
	jmp	DOCR

; DOJOIN: vi 'J' — join the next line (dropping its leading blanks)
DOJOIN:
	call	LSTRT
	call	NEXTLF
	rnc				; no next line
	shld	SC4
	call	SNAPSHOT
	lhld	SC4
	shld	CURPOS
	call	DELFWD			; remove the LF
DOJ1:	call	CHKEND
	rc	DOJ9
	call	CHATCUR
	cpi	' '
	jz	DOJ2
	cpi	TABK
	jnz	DOJ9
DOJ2:	call	DELFWD
	jmp	DOJ1
DOJ9:	call	PASTCOL
	call	CLAMP
	ret

; =========================================================================
; put: p / P (line-wise if the cut ends with LF, else charwise)
; =========================================================================
DOPUTA:	xra	a
	sta	PUTF
	jmp	PUTGEN
DOPUTB:	mvi	a,1
	sta	PUTF
	jmp	PUTGEN

PUTGEN:
	lhld	CUTLEN
	mov	a,h
	ora	l
	jnz	PUTG1
	mvi	a,5
	sta	MSGTAG
	ret
PUTG1:	call	SNAPSHOT
	lhld	CUTLEN
	dcx	h
	mov	e,l
	mov	d,h
	lxi	h,CUTBUF
	dad	d
	mov	a,m
	cpi	LF
	jz	PUTLW
	; --- charwise
	lda	PUTF
	ora	a
	jnz	PUTINS			; P: at the cursor
	call	CHKEND
	rc	PUTINS
	call	CHATCUR
	cpi	LF
	jz	PUTINS
	lhld	CURPOS
	inx	h
	shld	CURPOS
	jmp	PUTINS
PUTLW:	; --- line-wise
	lda	PUTF
	ora	a
	jnz	PUTLW2
	call	LSTRT
	call	NEXTLF			; the current line's LF (or TXTLEN)
	jnc	PUTLW3
	inx	h			; past the LF = start of the next line
PUTLW3:	shld	GAPPOS
	jmp	PUTINS
PUTLW2:	call	LSTRT
	shld	GAPPOS
PUTINS:	; room for the paste?
	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	CUTLEN
	dad	d			; HL = TXTLEN + CUTLEN
	lxi	d,TXTMAX
	call	CMPHD
	jnc	PUTFULL
	call	SHIFTGN
	xra	a
	sta	SC1
	sta	SC1+1
PUTG2:	lhld	CUTLEN
	xchg			; DE = CUTLEN
	lhld	SC1
	call	CMPHD
	jnc	PUTG3
	lhld	SC1
	mov	e,l
	mov	d,h
	lxi	h,CUTBUF
	dad	d
	mov	a,m
	push	psw
	lhld	GAPPOS
	mov	e,l
	mov	d,h
	lhld	SC1
	dad	d			; HL = GAPPOS + SC1
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	pop	psw
	mov	m,a
	lhld	SC1
	inx	h
	shld	SC1
	jmp	PUTG2
PUTG3:	lhld	TXTLEN
	xchg			; DE = TXTLEN
	lhld	CUTLEN
	dad	d
	shld	TXTLEN
	lhld	GAPPOS
	shld	CURPOS
	call	FIXCUR
	mvi	a,1
	sta	MODF
	ret
PUTFULL:
	mvi	a,4
	sta	MSGTAG
	ret

; =========================================================================
; insert-mode entry points (vi i I a A o O)
; =========================================================================
DOINS:	call	SNAPSHOT
	mvi	a,1
	sta	MODE
	ret

DOINSHAT:
	call	SNAPSHOT
	call	DOHAT
	mvi	a,1
	sta	MODE
	ret

DOAPPEND:
	call	SNAPSHOT
	call	CHKEND
	jc	DOAP2
	call	CHATCUR
	cpi	LF
	jz	DOAP2
	lhld	CURPOS
	inx	h
	shld	CURPOS
	lhld	CURCOL
	inx	h
	shld	CURCOL
DOAP2:	mvi	a,1
	sta	MODE
	ret

DOAPPENDE:
	call	SNAPSHOT
	call	CUREND
	mvi	a,1
	sta	MODE
	ret

DOOPEN:	; vi 'o' — open below
	call	SNAPSHOT
	call	LSTRT
	call	NEXTLF
	shld	CURPOS
	call	PASTCOL			; keep CURLN/CURCOL honest
	call	DOCR			; split: cursor on the new line
	mvi	a,1
	sta	MODE
	ret

DOOPENABOVE:
	call	SNAPSHOT
	call	CURHOME
	call	DOCR			; split: cursor on the old content
	call	CURLEFT			; back onto the new blank line
	mvi	a,1
	sta	MODE
	ret

; =========================================================================
; search: / n N (case-sensitive, wrap once)
; =========================================================================
DOSEARCH:
	lxi	d,SSLP
	call	PROMPT
	jc	SEARC0
	lda	PRLEN
	sta	PATLEN
	ora	a
	jz	SEARC0
	jmp	SEARCHF
SEARC0:
	mvi	a,6
	sta	MSGTAG
	ret

DOSEARCHN:
	lda	PATLEN
	ora	a
	jz	DOSEARNF
	jmp	SEARCHF

DOSEARCHB:
	lda	PATLEN
	ora	a
	jz	DOSEARNF
	jmp	SEARCHB

; SEARCHF: forward from CURPOS+1, wrap once
SEARCHF:
	lhld	CURPOS
	shld	SC5			; saved cursor
	lhld	CURPOS
	inx	h
	shld	SC1
	xra	a
	sta	WRAPF
SEARF1:
	xra	a
	sta	SC2
	sta	SC2+1
SEARF2:	lda	PATLEN
	mov	e,a
	lda	SC2
	cmp	e
	jz	SEARF			; full match at SC1
	; bound: SC1+SC2 < TXTLEN?
	lhld	SC1
	mov	e,l
	mov	d,h
	lhld	SC2
	dad	d
	inx	h			; HL = SC1+SC2+1
	xchg			; DE = SC1+SC2+1
	lhld	TXTLEN
	call	CMPHD
	jc	SEARFN			; TXTLEN <= pos: fail this start
	; compare byte
	lhld	SC1
	mov	e,l
	mov	d,h
	lhld	SC2
	dad	d
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	b,m
	lda	SC2
	call	GETPRB
	cmp	b
	jnz	SEARFN
	lhld	SC2
	inx	h
	shld	SC2
	jmp	SEARF2
SEARFN:	lhld	SC1
	inx	h
	shld	SC1
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jc	SEARF1
	lda	WRAPF
	ora	a
	jnz	DOSEARNF
	mvi	a,1
	sta	WRAPF
	xra	a
	sta	SC1
	sta	SC1+1
	jmp	SEARF1
SEARF:	; match at SC1
	lhld	SC1
	shld	CURPOS
	call	FIXCUR
	call	SETGOAL
	ret
DOSEARNF:
	mvi	a,7
	sta	MSGTAG
	ret

; SEARCHB: backward — last match fully before the cursor
SEARCHB:
	lhld	CURPOS
	shld	SC5
	xra	a
	sta	SC1
	sta	SC1+1
	sta	WRAPF			; 0 = no match yet
SEARB1:	; loop while SC1+PATLEN <= CURPOS
	lhld	SC1
	mov	e,l
	mov	d,h
	lda	PATLEN
	mov	l,a
	mvi	h,0
	dad	d			; HL = SC1+PATLEN
	xchg			; DE = SC1+PATLEN
	lhld	CURPOS
	call	CMPHD
	jnc	SEARB9			; start+pat > cursor: done
	; try a match at SC1
	xra	a
	sta	SC2
	sta	SC2+1
SEARB2:	lda	PATLEN
	mov	e,a
	lda	SC2
	cmp	e
	jz	SEARBF
	lhld	SC1
	mov	e,l
	mov	d,h
	lhld	SC2
	dad	d
	mov	e,l
	mov	d,h
	lxi	h,TXTBUF
	dad	d
	mov	b,m
	lda	SC2
	call	GETPRB
	cmp	b
	jnz	SEARBN
	lhld	SC2
	inx	h
	shld	SC2
	jmp	SEARB2
SEARBF:	mvi	a,1
	sta	WRAPF
	lhld	SC1
	shld	SC3			; best match so far
SEARBN:	lhld	SC1
	inx	h
	shld	SC1
	jmp	SEARB1
SEARB9:	lda	WRAPF
	ora	a
	jz	DOSEARNF
	lhld	SC3
	shld	CURPOS
	call	FIXCUR
	call	SETGOAL
	ret

; =========================================================================
; prompt: DE = prompt text, result in PRBUF/PRLEN. CY set = cancelled
; (prompt line = row 24)
; =========================================================================
PROMPT:
	push	d
	mvi	b,24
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
	cpi	03h
	jz	PRMC
	cpi	CTRLH
	jz	PRMBS
	cpi	DELK
	jz	PRMBS
	cpi	' '
	jc	PRM1
	cpi	DELK
	jnc	PRM1
	mov	c,a			; C = char (A is clobbered below)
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
; ':' command line: w [name], q, q!, wq, x
; =========================================================================
DOCOLON:
	xra	a
	sta	FILLST
	lxi	d,SCOLON
	call	PROMPT
	jc	DCLC
	lda	PRLEN
	ora	a
	rz
	xra	a
	call	GETPRB
	cpi	'q'
	jz	DCLQ
	cpi	'w'
	jz	DCLW
	cpi	'x'
	jz	DCLX
DCLERR:
	mvi	a,13
	sta	MSGTAG
	ret
DCLC:	mvi	a,6
	sta	MSGTAG
	ret
DCLQ:	lda	PRLEN
	cpi	1
	jz	DCLQ1
	lda	PRLEN
	cpi	2
	jnz	DCLERR
	mvi	a,1
	call	GETPRB
	cpi	'!'
	jnz	DCLERR
	jmp	EXITQ
DCLQ1:	lda	MODF
	ora	a
	jnz	DCLQMOD
	jmp	EXITQ
DCLQMOD:
	mvi	a,9
	sta	MSGTAG
	ret
DCLW:	lda	PRLEN
	cpi	1
	jz	DCLW1
	cpi	2
	jz	DCLW2
	cpi	3
	jc	DCLERR
	mvi	a,1
	call	GETPRB
	cpi	' '
	jnz	DCLERR
	mvi	a,2
	sta	FILLST
	call	FILLFCB
	jc	DCLC
	jmp	DCLW1
DCLW2:	mvi	a,1
	call	GETPRB
	cpi	'q'
	jnz	DCLERR
	jmp	DCLWQ
DCLW1:
	call	WRITEF
	ret
DCLWQ:	call	WRITEF
	lda	MODF
	ora	a
	rnz
	jmp	EXITQ
DCLX:	lda	PRLEN
	cpi	1
	jnz	DCLERR
	jmp	DCLWQ
EXITQ:	jmp	0

; DOZZ: vi 'ZZ' — write if modified, then exit
DOZZ:	lda	MODF
	ora	a
	jz	EXITQ
	call	WRITEF
	lda	MODF
	ora	a
	rnz
	jmp	EXITQ

; =========================================================================
; file I/O
; =========================================================================

; --- FILLFCB: parse PRBUF (from index FILLST) into the FCB name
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
	lda	FILLST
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
	xra	a
	sta	FILLST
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
	lhld	MSGNUM
	xchg			; DE = line count
	lhld	TXTLEN
	call	SUBDE			; HL = TXTLEN - lines
	shld	MSGNU2
	ret
WRFC:	mvi	a,6
	sta	MSGTAG
	ret
WRFERR:
	mvi	a,8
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

; --- LOADF: initial file load (fn15/fn20), CR skipped, LF kept, ^Z stops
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
	lhld	MSGNUM
	xchg			; DE = line count
	lhld	TXTLEN
	call	SUBDE			; HL = TXTLEN - lines
	shld	MSGNU2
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
	; --- text window: rows 1..NLINES from TOPPTR
	lhld	TOPPTR
	shld	SC1
	mvi	a,1
	sta	ROWC
RPTWL:	lda	ROWC
	cpi	1+NLINES
	jnc	RPTWD
	mov	b,a
	mvi	c,1
	call	ESCPOS
	lhld	TXTLEN
	xchg
	lhld	SC1
	call	CMPHD
	jc	RPTLL
	; past the buffer end: vi '~' marker
	mvi	a,'~'
	call	OUTCH
	jmp	RPTNE
RPTLL:	xra	a
	sta	SC2
	sta	SC2+1
RPTLR:	lda	SC2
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
	jmp	RPTLR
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
	jnc	RPTPR			; idx >= len: no '$' in the line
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
RPTNE:	call	ESCK
	lda	ROWC
	inr	a
	sta	ROWC
	jmp	RPTWL
	; --- message row (24) + status row (25)
RPTWD:	mvi	b,24
	mvi	c,1
	call	ESCPOS
	call	ESCK
	call	RSTATUS
	mvi	b,25
	mvi	c,1
	call	ESCPOS
	lxi	d,STSTAT
	call	OUTSTR
	lda	HAVEFN
	ora	a
	jz	RPTNEW
	mvi	a,' '
	call	OUTCH
	mvi	b,8
	lxi	h,FCB+1
RPTN1:	mov	a,m
	cpi	' '
	jz	RPTN1B			; stop at the first blank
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
	jz	RPTN3
	call	OUTCH
	inx	h
	dcr	b
	jnz	RPTN2
	jmp	RPTN3
RPTNEW:	lxi	d,STNONF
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
	inx	h
	call	PRDEC
	lda	MODE
	ora	a
	jz	RPTN5
	lxi	d,STMODEI
	call	OUTSTR
	jmp	RPTCUR
RPTN5:	lxi	d,STMODEC
	call	OUTSTR
RPTCUR:	; park the cursor on the current line, col = display col
	lhld	TOPLN
	mov	e,l
	mov	d,h
	lhld	CURLN
	call	SUBDE
	mov	a,l
	adi	1
	mov	b,a			; row = (CURLN-TOPLN) + 1
	; display column
	lhld	CURCOL
	mov	a,l
	sta	ECOL			; default: CURCOL
	lda	MODE
	ora	a
	jnz	RPTC1			; insert: raw col
	; command mode: clamp the display col to the line length
	call	LSTRT
	shld	SC4
	call	NEXTLF
	xchg			; DE = line end (LF/TXTLEN)
	lhld	SC4
	call	SUBDE			; HL = line length
	mov	a,l
	ora	a
	jz	RPTC1			; empty line: col 0
	mov	e,a			; E = line length
	lda	ECOL
	cmp	e
	jc	RPTC1			; CURCOL < len: fine
	mov	a,e
	dcr	a			; display on the last char
	sta	ECOL
RPTC1:	lda	ECOL
	cpi	80
	jc	RPTC2
	mvi	a,79
	jmp	RPTC2B
RPTC2:	inr	a
RPTC2B:	mov	c,a
	call	ESCPOS
	ret

; --- RSTATUS: render the message row by tag
RSTATUS:
	lda	MSGTAG
	ora	a
	rz
	cpi	1
	jz	RST1
	cpi	2
	jz	RST2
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
	cpi	9
	jz	RST9
	cpi	10
	jz	RST10
	cpi	11
	jz	RST11
	cpi	12
	jz	RST12
	cpi	13
	jz	RST13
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
	lxi	d,SMCH
	call	OUTSTR
	lhld	MSGNU2
	call	PRDEC
	lxi	d,SMCH2
	call	OUTSTR
	ret
RST2:	lxi	d,SMWROTE
	call	OUTSTR
	lhld	MSGNUM
	call	PRDEC
	lxi	d,SMCH
	call	OUTSTR
	lhld	MSGNU2
	call	PRDEC
	lxi	d,SMCH2
	call	OUTSTR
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
RST9:	lxi	d,SMNOWR
	call	OUTSTR
	ret
RST10:
	lxi	d,SMTRUNC
	call	OUTSTR
	ret
RST11:
	lxi	d,SMPOS
	call	OUTSTR
	lhld	CURLN
	inx	h
	call	PRDEC
	lxi	d,SMCOMMA
	call	OUTSTR
	lhld	CURCOL
	inx	h
	call	PRDEC
	ret
RST12:
	lxi	d,SMNUND
	call	OUTSTR
	ret
RST13:
	lxi	d,SMNCMD
	call	OUTSTR
	ret

; =========================================================================
; string and data tables
; =========================================================================
STSTAT:	db	"VI80$"
STNONF:	db	" No File$"
STMOD:	db	" [Modified]$"
STPOS:	db	" line $"
STCOMMA: db	", col $"
STMODEC: db	" COMMAND$"
STMODEI: db	" INSERT$"
SMREAD:	db	"Read $"
SMWROTE: db	"Wrote $"
SMCH:	db	" lines, $"
SMCH2:	db	" characters$"
SMNEW:	db	"[ New File ]$"
SMFULL:	db	"[ Buffer full ]$"
SMNOTH:	db	"[ Nothing to cut ]$"
SMCANC:	db	"[ Cancelled ]$"
SMNOTF:	db	"Pattern not found$"
SMWERR:	db	"[ Error writing file ]$"
SMNOWR:	db	"No write since last change$"
SMTRUNC: db	"[ File too long: truncated ]$"
SMPOS:	db	"line $"
SMCOMMA: db	", col $"
SMNUND:	db	"Nothing to undo$"
SMNCMD:	db	"Not an editor command$"
SSLP:	db	"/$"
SCOLON:	db	":$"
SWRITE:	db	"File Name to Write: $"
PTAB:	dw	10000,1000,100,10,1,0