// AmigaNext simulation test ROM (512 KB, mapped at $F80000)
// Checks the 68000, the CIA overlay switch, chip/slow RAM through the
// SRAM controller and a DF0 track read via disk DMA + firmware MFM, then shows the result as the background colour:
//   green = all passed, red = chip RAM, blue = slow/fast RAM, orange = floppy,
//   purple = hard disk.  $114: Pi memory board ($5A5A ok, $BAD5 failed, 0 none).
//   Results for the testbench: $100 = $600D (RAM ok),
//   $104 = $0F0F (floppy ok), $106 = $1DE0 (hard disk ok).
// (Written for LLVM's M68k assembler, which accepts a limited syntax.)

	.text
	.long	0x00080000              // initial SSP
	.long	0x00F80008              // initial PC
start:
	lea	0xdff000, %a5
	move.w	#0x7fff, 0x9a(%a5)      // INTENA off
	move.w	#0x7fff, 0x96(%a5)      // DMACON off
	lea	0xbfe001, %a1
	move.b	#3, 0x200(%a1)          // CIA-A DDRA ($bfe201): OVL, LED outputs
	move.b	#2, (%a1)               // PRA: OVL off (chip RAM at 0), LED off
	move.w	#0x0444, 0x180(%a5)     // grey while testing

	// chip RAM pattern at $1000..$10ff
	lea	0x1000, %a0
	move.l	#0x12345678, %d0
	move.l	#64, %d1
fill:	move.l	%d0, (%a0)+
	rol.l	#3, %d0
	sub.l	#1, %d1
	bne	fill

	// second 512 KB block and an odd byte write
	lea	0x80000, %a2
	move.l	#0xCAFEF00D, %d4
	move.l	%d4, (%a2)
	move.b	#0x5A, %d3
	move.b	%d3, 5(%a2)

	lea	0x1000, %a0
	move.l	#0x12345678, %d0
	move.l	#64, %d1
check:	move.l	(%a0)+, %d2
	cmp.l	%d2, %d0
	bne	chipfail
	rol.l	#3, %d0
	sub.l	#1, %d1
	bne	check
	move.l	(%a2), %d2
	cmp.l	%d2, %d4
	bne	chipfail
	move.b	5(%a2), %d2
	cmp.b	%d3, %d2
	bne	chipfail

	// the blitter writes chip RAM behind the CPU: a word the CPU has read
	// (and, in 68020 turbo, holds in its cache) must read as the blitter left it
	lea	0x3000, %a0
	move.w	#0x1111, (%a0)
	move.w	(%a0), %d2
	move.w	(%a0), %d2
	move.w	#0x8240, 0x96(%a5)      // DMACON: blitter DMA on
	move.w	#0x01F0, 0x40(%a5)      // BLTCON0: D = A, D alone in use
	move.w	#0, 0x42(%a5)
	move.l	#0xFFFFFFFF, 0x44(%a5)  // first and last word masks
	move.l	#0x3000, 0x54(%a5)      // BLTDPT
	move.w	#0, 0x66(%a5)           // BLTDMOD
	move.w	#0xB1D7, 0x74(%a5)      // BLTADAT
	move.w	#0x0041, 0x58(%a5)      // BLTSIZE: one line of one word, and go
	move.w	#40, %d0
blw0:	sub.w	#1, %d0
	bne	blw0
blw:	move.w	2(%a5), %d2             // DMACONR: blitter busy
	and.w	#0x4000, %d2
	bne	blw
	move.w	(%a0), %d2
	move.w	#0xB1D7, %d0
	cmp.w	%d2, %d0
	bne	chipfail
	move.w	2(%a0), %d2             // and the word after it is as it was
	move.w	#0x0240, 0x96(%a5)      // blitter DMA off

	// extra RAM: a 1 MB Zorro II fast RAM board (AGA build) or slow RAM
	lea	0xE80000, %a3
	move.w	(%a3), %d0
	and.w	#0xF000, %d0
	move.w	#0xE000, %d1
	cmp.w	%d1, %d0                // er_Type: Zorro II memory board?
	bne	slowram
	move.b	#0x20, 0x48(%a3)        // configure at $200000

	// a second board: the Pi memory, when the Pi program answers: 64 MB
	// Zorro III (configured at $40000000) or 4 MB Zorro II (at $600000).
	// %d7 its address, %d3 its size.  $114 = $5A5A passed, $BAD5 failed,
	// 0 no board.
	lea	0x114, %a1
	move.w	#0, (%a1)
	move.w	(%a3), %d0
	and.w	#0xF000, %d0
	move.w	#0x9000, %d1
	cmp.w	%d1, %d0                // Zorro III board with a ROM (which adds its memory)?
	bne	piz2
	move.w	2(%a3), %d0
	and.w	#0x7000, %d0
	move.w	#0x2000, %d1
	cmp.w	%d1, %d0                // size 64 MB (extended)
	bne	nopi
	move.w	#0x4000, 0x44(%a3)      // configure at $40000000, where Kickstart puts it
	move.l	#0x40000000, %d7
	move.l	#0x4000000, %d3
	bra	pigo
piz2:	move.w	#0xE000, %d1
	cmp.w	%d1, %d0
	bne	nopi
	move.w	2(%a3), %d0
	and.w	#0x7000, %d0
	move.w	#0x7000, %d1
	cmp.w	%d1, %d0                // size 4 MB
	bne	nopi
	move.b	#0x60, 0x48(%a3)        // configure at $600000, where Kickstart puts it after a 1 MB board
	move.l	#0x600000, %d7
	move.l	#0x400000, %d3
pigo:	move.l	%d7, %a0
	move.w	#0x1234, (%a0)
	move.l	#2, %d2                 // address lines: a word at each power of two
	move.w	#0x100, %d6
piw:	move.l	%d2, %d0
	add.l	%d7, %d0
	move.l	%d0, %a3
	add.w	#1, %d6
	move.w	%d6, (%a3)
	add.l	%d2, %d2
	cmp.l	%d3, %d2
	bne	piw
	move.l	#2, %d2
	move.w	#0x100, %d6
pir:	move.l	%d2, %d0
	add.l	%d7, %d0
	move.l	%d0, %a3
	add.w	#1, %d6
	move.w	(%a3), %d1
	move.l	#0x40, %d0              // the 64 MB board has its ROM there
	cmp.l	%d0, %d2
	bne	pirc
	move.l	#0x4000000, %d0
	cmp.l	%d0, %d3
	bne	pirc
	move.w	#0x9000, %d0
	cmp.w	%d0, %d1
	bne	pifail
	bra	pirn
pirc:	cmp.w	%d1, %d6
	bne	pifail
pirn:	add.l	%d2, %d2
	cmp.l	%d3, %d2
	bne	pir
	move.w	(%a0), %d0
	move.w	#0x1234, %d1
	cmp.w	%d1, %d0
	bne	pifail
	move.l	%d7, %d0                // long word at the top, then bytes
	add.l	%d3, %d0
	sub.l	#4, %d0
	move.l	%d0, %a3
	move.l	#0x13579BDF, %d5
	move.l	%d5, (%a3)
	move.b	#0x66, 1(%a3)
	move.b	#0x77, 2(%a3)
	move.l	(%a3), %d0
	move.l	#0x136677DF, %d1
	cmp.l	%d1, %d0
	bne	pifail
	// read streams: 64 words in a row, written then read back
	move.l	%d7, %d0
	add.l	#0x100000, %d0
	move.l	%d0, %a3
	move.w	#64, %d2
	move.w	#0x4000, %d6
pisw:	move.w	%d6, (%a3)+
	add.w	#0x0101, %d6
	sub.w	#1, %d2
	bne	pisw
	move.l	%d7, %d0
	add.l	#0x100000, %d0
	move.l	%d0, %a3
	move.w	#64, %d2
	move.w	#0x4000, %d6
pisr:	move.w	(%a3)+, %d0
	move.w	%d6, %d1
	cmp.w	%d1, %d0
	bne	pifail
	add.w	#0x0101, %d6
	sub.w	#1, %d2
	bne	pisr
	// the word after one just read is fetched ahead: a write to it must win
	move.l	%d7, %d0
	add.l	#0x100000, %d0
	move.l	%d0, %a3
	move.w	(%a3)+, %d0
	move.w	#201, %d2
piwt:	sub.w	#1, %d2
	bne	piwt
	move.w	#0x7E57, (%a3)
	move.w	(%a3), %d0
	move.w	#0x7E57, %d1
	cmp.w	%d1, %d0
	bne	pifail
	move.b	#0x99, 2(%a3)           // and a byte write to the next one
	move.w	(%a3)+, %d0
	move.w	(%a3), %d0
	move.w	#0x9902, %d1
	cmp.w	%d1, %d0
	bne	pifail
	// writes wait in a queue behind the CPU.  A word that is fetched ahead and
	// written while it is on its way must not be kept, whatever the timing
	move.w	#24, %d5
piq:	move.l	%d7, %d0
	add.l	#0x140000, %d0
	move.l	%d0, %a3
	move.w	%d5, (%a3)
	move.w	#0, 2(%a3)
	move.w	(%a3)+, %d0             // the word after this one is fetched ahead
	move.w	%d5, %d2
piqd:	sub.w	#1, %d2
	bne	piqd
	move.w	%d5, %d6
	add.w	#0x5100, %d6
	move.w	%d6, (%a3)
	move.w	(%a3), %d0
	move.w	%d6, %d1
	cmp.w	%d1, %d0
	bne	pifail
	sub.w	#1, %d5
	bne	piq
	// more writes in a row than the queue holds, read back last first
	move.l	%d7, %d0
	add.l	#0x148000, %d0
	move.l	%d0, %a3
	move.w	#40, %d2
	move.w	#0x6000, %d6
piqw:	move.w	%d6, (%a3)+
	add.w	#0x0303, %d6
	sub.w	#1, %d2
	bne	piqw
	move.w	#40, %d2
piqr:	sub.w	#0x0303, %d6
	move.w	-(%a3), %d0
	move.w	%d6, %d1
	cmp.w	%d1, %d0
	bne	pifail
	sub.w	#1, %d2
	bne	piqr
	// the 64 MB board's ROM, run as Kickstart runs it: %a0 the board, %a6 an
	// ExecBase whose AddMemList (-618) notes what it is given
	move.l	#0x4000000, %d0
	cmp.l	%d0, %d3
	bne	pinr
	lea	0x2D96, %a4
	move.l	#0x21C00120, (%a4)+     // move.l %d0, $120
	move.l	#0x21C80124, (%a4)+     // move.l %a0, $124
	move.l	#0x31C20128, (%a4)+     // move.w %d2, $128
	move.w	#0x4E75, (%a4)+         // rts
	lea	0x3000, %a6
	move.l	%d7, %a0
	move.l	%d7, %d0
	add.l	#0x4E, %d0
	move.l	%d0, %a3
	jsr	(%a3)
	move.l	#1, %d1
	cmp.l	%d1, %d0                // it says it worked
	bne	pifail
	move.l	0x120, %d0
	move.l	#0x03FF0000, %d1        // the size: 64 MB less the 64 KB the ROM is in
	cmp.l	%d1, %d0
	bne	pifail
	move.l	0x124, %d0
	move.l	%d7, %d1
	add.l	#0x10000, %d1
	cmp.l	%d1, %d0                // from 64 KB up
	bne	pifail
	move.w	0x128, %d0
	move.w	#0xFFFB, %d1            // priority -5
	cmp.w	%d1, %d0
	bne	pifail
	move.l	%a0, %d0
	move.l	%d7, %d1
	cmp.l	%d1, %d0                // and it kept the registers
	bne	pifail
	lea	0x114, %a4
	move.l	%a1, %d0
	move.l	%a4, %d1
	cmp.l	%d1, %d0
	bne	pifail
pinr:
	// code run from the Pi memory with its data there too (both streams,
	// writes between the reads): the same routine from ROM gives the answer
	lea	pisub(%pc), %a4
	move.l	%d7, %d0
	add.l	#0x180000, %d0
	move.l	%d0, %a3
	move.w	#(pisubend-pisub)/2, %d2
pisc:	move.w	(%a4)+, (%a3)+
	sub.w	#1, %d2
	bne	pisc
	lea	pir1(%pc), %a6
	bra	pisub
pir1:	move.l	%d0, %d5
	lea	pir2(%pc), %a6
	move.l	%d7, %d0
	add.l	#0x180000, %d0
	move.l	%d0, %a3
	jmp	(%a3)
pir2:	move.l	%d5, %d1
	cmp.l	%d1, %d0
	bne	pifail
	move.w	#0x5A5A, (%a1)
	bra	nopi
pisub:	move.l	%d7, %d1
	add.l	#0x100000, %d1
	move.l	%d1, %a3
	move.l	#0, %d0
	move.w	#48, %d2
pisl:	move.w	(%a3)+, %d1
	add.w	%d1, %d0
	move.w	%d0, 0x200(%a3)
	move.l	0x1FE(%a3), %d1
	add.l	%d1, %d0
	sub.w	#1, %d2
	bne	pisl
	jmp	(%a6)
pisubend:
pifail:	move.w	#0xBAD5, (%a1)
	move.w	%d0, 2(%a1)            // $116, $118, $11A: what was read, expected, offset
	move.w	%d1, 4(%a1)
	move.w	%d2, 6(%a1)
nopi:
	lea	0x200000, %a3
	lea	0x2FFFFC, %a4
	bra	xram
slowram:
	lea	0xC00000, %a3
	lea	0xC7FFFC, %a4
xram:	move.l	#0xA5A55A5A, %d5
	move.l	#0x0BADBEEF, %d6
	move.l	%d5, (%a3)
	move.l	%d6, (%a4)
	move.b	#0x3C, 3(%a3)
	move.l	(%a3), %d2
	and.l	#0xFFFFFF00, %d2
	move.l	#0xA5A55A00, %d1
	cmp.l	%d1, %d2
	bne	slowfail
	move.b	3(%a3), %d2
	move.b	#0x3C, %d1
	cmp.b	%d1, %d2
	bne	slowfail
	move.l	(%a4), %d2
	cmp.l	%d2, %d6
	bne	slowfail
	move.l	(%a2), %d2              // chip RAM must not alias the extra RAM
	cmp.l	%d2, %d4
	bne	slowfail
	lea	0x1FFFF0, %a3           // top of chip RAM: 2 MB, or a mirror of 1 MB
	move.l	#0x2BADCAFE, %d5
	move.l	%d5, (%a3)
	move.l	(%a3), %d2
	cmp.l	%d2, %d5
	bne	chipfail
	lea	0x100, %a6
	move.l	%d2, 0x18(%a6)          // $118: for the testbench
	lea	0xFFFF0, %a3
	move.l	(%a3), %d2
	move.l	%d2, 0x1C(%a6)          // $11C: $0FFFF0 (equal when chip RAM is 1 MB)

	// ---- floppy: read DF0 track 0 with disk DMA, decode sector 0
	lea	0x100, %a6
	move.w	#0x600D, (%a6)          // RAM tests passed
	move.w	#0x0ff0, 0x180(%a5)     // yellow while reading the floppy
	lea	0xbfd100, %a1           // CIA-B PRB
	move.b	#0xff, 0x200(%a1)       // DDRB all outputs
	move.b	#0xff, (%a1)            // deselect all, motor off
	move.b	#0x7f, (%a1)            // MTR low
	move.b	#0x77, (%a1)            // SEL0 low: DF0 motor on, side 0
	move.l	#20000, %d1
dly:	sub.l	#1, %d1
	bne	dly
	lea	0x10000, %a0
	move.l	%a0, 0x20(%a5)          // DSKPT
	move.w	#0x7f00, 0x9e(%a5)      // ADKCON clear
	move.w	#0x9500, 0x9e(%a5)      // MFMPREC, WORDSYNC, FAST
	move.w	#0x4489, 0x7e(%a5)      // DSKSYNC
	move.w	#0x8210, 0x96(%a5)      // DMACON: DMAEN, DSKEN
	move.w	#0x0002, 0x9c(%a5)      // clear DSKBLK
	move.w	#0x0000, 0x24(%a5)      // DSKLEN off
	move.w	#0x9900, 0x24(%a5)      // DMA on, 0x1900 words
	move.w	#0x9900, 0x24(%a5)
dwait:	move.w	0x1e(%a5), %d0          // INTREQR
	btst	#1, %d0
	beq	dwait
	move.w	#0x4489, %d1
skip:	move.w	(%a0)+, %d0             // skip sync words
	cmp.w	%d1, %d0
	beq	skip
	suba.l	#2, %a0
	move.l	#0x55555555, %d6
	move.l	(%a0), %d2              // sector info: odd | even
	and.l	%d6, %d2
	lsl.l	#1, %d2
	move.l	4(%a0), %d3
	and.l	%d6, %d3
	or.l	%d3, %d2
	move.l	%d2, 8(%a6)             // $108: decoded info
	move.l	#0xFF00000B, %d4        // format $FF, track 0, sector 0, 11 to gap
	cmp.l	%d2, %d4
	bne	flopfail
	move.l	60(%a0), %d2            // data long 1 (byte offset 4)
	and.l	%d6, %d2
	lsl.l	#1, %d2
	move.l	572(%a0), %d3
	and.l	%d6, %d3
	or.l	%d3, %d2
	move.l	%d2, 12(%a6)            // $10C: decoded data
	move.l	#4, %d4                 // ADF pattern: (track<<24)|(sector<<16)|offset
	cmp.l	%d2, %d4
	bne	flopfail
	move.w	#0x0F0F, 4(%a6)         // $104: floppy passed

	// ---- hard disk: read LBA 5 from DH0 through Gayle IDE (PIO)
	move.w	#0x0f0f, 0x180(%a5)     // purple while reading the hard disk
	lea	0xda2000, %a0           // Gayle task file, port 0
	lea	0x20000, %a2
	move.l	#3000000, %d1
iw1:	move.b	0x1c(%a0), %d0          // status
	btst	#7, %d0                 // BSY
	beq	iw1d
	sub.l	#1, %d1
	bne	iw1
	bra	idefail
iw1d:	move.b	#0xE0, 0x18(%a0)        // LBA, master
	move.b	#1, 0x8(%a0)            // 1 sector
	move.b	#5, 0xc(%a0)            // LBA 7:0
	move.b	#0, 0x10(%a0)
	move.b	#0, 0x14(%a0)
	move.b	#0x20, 0x1c(%a0)        // READ SECTORS
	move.l	#3000000, %d1
iw2:	move.b	0x1c(%a0), %d0
	btst	#7, %d0
	bne	iw2n
	btst	#3, %d0                 // DRQ
	bne	iw2d
iw2n:	sub.l	#1, %d1
	bne	iw2
	bra	idefail
iw2d:	move.l	#256, %d1
ird:	move.w	(%a0), %d0
	move.w	%d0, (%a2)+
	sub.l	#1, %d1
	bne	ird
	lea	0x20000, %a2
	move.l	(%a2), %d2
	move.l	%d2, 16(%a6)            // $110: first long of the sector
	move.l	#0xD0005000, %d4        // test HDF pattern: $D0000000 | sector<<12 | offset
	cmp.l	%d2, %d4
	bne	idefail
	move.l	508(%a2), %d2
	move.l	#0xD00051FC, %d4
	cmp.l	%d2, %d4
	bne	idefail
	move.w	#0x1DE0, 6(%a6)         // $106: hard disk passed
	move.w	#0x00f0, 0x180(%a5)     // green: everything passed
	bra	done
idefail:
	move.w	#0xBAD4, 6(%a6)
	move.w	#0x0f0f, 0x180(%a5)     // purple
	bra	done
flopfail:
	move.w	#0x0f80, 0x180(%a5)     // orange
	move.w	#0xBAD3, 4(%a6)
	bra	done
chipfail:
	lea	0x100, %a6
	move.w	#0x0f00, 0x180(%a5)     // red
	move.w	#0xBAD1, (%a6)
	bra	done
slowfail:
	lea	0x100, %a6
	move.w	#0x000f, 0x180(%a5)     // blue
	move.w	#0xBAD2, (%a6)
done:
	// Paula: square wave on channels 0 (left) and 1 (right) from chip RAM $2000
	lea	0x2000, %a0
	move.l	#0x7F7F7F7F, (%a0)
	move.l	#0x80808080, 4(%a0)
	move.l	#0x2000, 0xa0(%a5)      // AUD0LC
	move.w	#4, 0xa4(%a5)           // AUD0LEN (words)
	move.w	#200, 0xa6(%a5)         // AUD0PER
	move.w	#64, 0xa8(%a5)          // AUD0VOL
	move.l	#0x2000, 0xb0(%a5)      // AUD1LC
	move.w	#4, 0xb4(%a5)
	move.w	#300, 0xb6(%a5)
	move.w	#32, 0xb8(%a5)
	move.w	#0x8203, 0x96(%a5)      // DMACON: DMAEN, AUD0, AUD1
	move.w	#0, %d7
loop:	add.w	#1, %d7
	move.w	%d7, 2(%a6)             // heartbeat at $102
	bra	loop
