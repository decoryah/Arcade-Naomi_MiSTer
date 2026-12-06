@ crt0.S: the MIE processor's start (rtl/naomi_maple.sv: aica_arm, reset at 0 in SVC mode, interrupts off).
@ Clears the BSS (a reset of the core keeps the RAM), sets the stack at the top of the 8 KB RAM, runs mie_main.
	.section .vectors, "ax"
	.global _start
_start:
	b	reset
	b	.
	b	.
	b	.
	b	.
	b	.
	b	.
	b	.
reset:
	ldr	sp, =__stack_top
	ldr	r0, =__bss_start
	ldr	r1, =__bss_end
	mov	r2, #0
1:	cmp	r0, r1
	strlo	r2, [r0], #4
	blo	1b
	bl	mie_main
	b	.
