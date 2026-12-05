// AmigaNext Pi memory board (Zorro III): the DiagArea at board offset $40.
// Kickstart copies it to RAM and calls diag when it configures the board:
// A0 = board, A6 = ExecBase.  It adds the board's memory to the free list
// itself, below the priority of other fast RAM (0) and above chip RAM (-10).
// The words are in next/cpu_tg68k.v (pi_rom); this is their source:
//   clang --target=m68k-unknown-elf -mcpu=68000 -c diagrom.S
// (instructions that this assembler cannot write are given as words).
start:
	.byte	0x90, 0                  // da_Config: word wide, at configuration time; da_Flags
	.short	end-start                // da_Size
	.short	diag-start               // da_DiagPoint
	.short	boot-start              // da_BootPoint: never called, but Kickstart copies nothing if it is 0
	.short	0, 0, 0                 // da_Name, reserved
diag:
	.short	0x48E7, 0x60C0   //  movem.l %d1-%d2/%a0-%a1, -(%sp)
	lea	(name-start+0x40,%a0), %a1
	adda.l	#0x10000, %a0            // the memory starts 64 KB up: this ROM is in the first
	move.l	#0x03FF0000, %d0
	.short	0x7205           //  moveq #5, %d1: MEMF_PUBLIC | MEMF_FAST
	.short	0x74FB           //  moveq #-5, %d2 (the priority)
	.short	0x4EAE, 0xFD96   //  jsr -618(%a6): AddMemList(size, attributes, priority, base, name)
	.short	0x4CDF, 0x0306   //  movem.l (%sp)+, %d1-%d2/%a0-%a1
boot:
	.short	0x7001           //  moveq #1, %d0: done
	rts
name:
	.asciz	"Pi memory"
	.balign	2
end:
