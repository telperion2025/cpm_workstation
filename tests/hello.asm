; hello.asm - smoke-test transient program for CPM_Workstation
	org	0100h
	mvi	c,9
	lxi	d,hello$
	call	5
	ret
hello$:
	db	"HELLO FROM CPM WORKSTATION"
	db	13,10,"$"