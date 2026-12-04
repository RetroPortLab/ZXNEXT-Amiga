// AmigaNext Pi memory: start-up for the Pi Zero (ARM1176), loaded at 0x8000.
// GPL-3.0
	.section .text.boot
	.globl _start
_start:
	ldr	sp, =0x8000             // stack below the program
	mrc	p15, 0, r0, c1, c0, 0
	orr	r0, r0, #(1 << 12)      // instruction cache
	orr	r0, r0, #(1 << 11)      // branch prediction
	mcr	p15, 0, r0, c1, c0, 0
	ldr	r0, =__bss_start
	ldr	r1, =__bss_end
	mov	r2, #0
1:	cmp	r0, r1
	strlo	r2, [r0], #4
	blo	1b
	bl	main
2:	b	2b
