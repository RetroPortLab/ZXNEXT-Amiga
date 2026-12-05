// AmigaNext 68020 CPU (AGA build): TG68K on the Minimig chip bus, with
// Zorro II fast RAM and "turbo" chip RAM / Kickstart reads through the SRAM
// controller's CPU slot.
//
// Reduced from MiSTer's cpu_wrapper.v (Tobias Gubener, Alexey Melnikov):
// same TG68K instance, chip bus state machine, turbo logic and autoconfig,
// without fx68k, Zorro III, RTG, Toccata and MiSTer's caches (a small cache
// of its own is further down).  The KS3 has 1 MB
// left for fast RAM, autoconfigured as a 1 MB Zorro II board at $200000.
// A second, 4 MB Zorro II board is the Raspberry Pi's memory (pi_bridge),
// offered only while the Pi program is running.
//
// TG68K runs on clk_sys (28.375 MHz) and is only held while it waits for the
// chip bus or the SRAM, so internal operations run at full speed.
//
// GPL-3.0

module cpu_tg68k
(
	input             clk,          // clk_sys
	input             reset_n,      // minimig _cpu_reset
	output            reset_out_n,  // RESET instruction
	input             c1,

	input       [1:0] cpucfg,       // 0 68000, 1 68010, 3 68020
	input       [2:0] cachecfg,     // [0] turbo chip, [1] turbo kick, [2] data too
	input             fastram_en,   // offer the 1 MB Zorro II board
	input             pi_present,   // offer the Pi memory board
	input             pi_big,       // 64 MB of it (Zorro III, to a 68020); else 4 MB (Zorro II)
	input             bootrom,

	// Minimig chip bus
	output     [23:1] chip_addr,
	input      [15:0] chip_dout,
	output     [15:0] chip_din,
	output reg        chip_as,
	output reg        chip_uds,
	output reg        chip_lds,
	output reg        chip_rw,
	input             chip_dtack,
	input       [2:0] chip_ipl,

	// SRAM controller CPU port
	output reg        ram_req_t = 0,
	input             ram_ack_t,
	output reg [23:1] ram_addr,
	output reg        ram_fast,
	output reg        ram_we,
	output reg        ram_u_n,
	output reg        ram_l_n,
	output reg [15:0] ram_wdata,
	input      [15:0] ram_rdata,

	// Pi memory board (pi_bridge), toggle handshake
	output reg        pi_req_t = 0,
	input             pi_ack_t,
	output reg [25:1] pi_addr,
	output reg        pi_we,
	output reg        pi_u_n,
	output reg        pi_l_n,
	output reg [15:0] pi_wdata,
	output reg        pi_fetch,     // a read: an instruction fetch, not data
	input      [15:0] pi_rdata,

	output reg [31:0] nmi_addr,

	// CD32 Akiko at $B80000 (registers answered in one cycle, as MiSTer's fastchip)
	// a write to chip RAM on the chip bus (blitter, disk, the CPU's own slow path)
	input             snoop_wr,
	input      [10:1] snoop_addr,

	input             cd32_en,
	output reg        ak_cs = 0,      // one clk per CPU access
	output            ak_rd,
	output            ak_wr,
	output            ak_uds,
	output            ak_lds,
	output      [7:1] ak_addr,
	output     [15:0] ak_din,
	input      [15:0] ak_dout
);

// ------------------------------------------------------------------ TG68K
wire [15:0] cpu_dout;
wire [31:0] cpu_addr;
wire  [1:0] cpustate;           // 0 fetch, 1 idle, 2 read, 3 write
wire [31:0] vbr;
wire        wr, uds_in, lds_in, longword;
wire [15:0] cpu_din;
reg   [2:0] cpu_ipl;
reg         chipready;
reg         ramready;
reg         akready;
reg         piready;
reg         chit = 0;           // one clk_sys: the cache answers this access
reg  [15:0] cdat;
reg         ram_busy = 0;
reg         pi_busy = 0;

wire cpu_req = (cpustate != 2'b01);
wire hit1, hit2, hitr;                        // a read answered in its first clock (see the cache)
wire clkena  = ~cpu_req | chipready | ramready | akready | piready | chit | hit1 | hit2 | hitr;
wire adv_mem = cpu_req & clkena;              // the CPU leaves a memory access with this clock

TG68KdotC_Kernel
`ifndef TG68K_FIXED_GENERICS   // simulation: GHDL output has the generics built in
#(
	.SR_Read       (2),
	.VBR_Stackframe(2),
	.extAddr_Mode  (2),
	.MUL_Mode      (2),
	.DIV_Mode      (2),
	.BitField      (2),
	.BarrelShifter (1),
	.MUL_Hardware  (1)
)
`endif
cpu
(
	.clk           (clk),
	.nReset        (reset_n),
	.clkena_in     (clkena),
	.data_in       (cpu_din),
	.IPL           (cpu_ipl),
	.IPL_autovector(1'b1),
	.berr          (1'b0),
	.CPU           (cpucfg),
	.addr_out      (cpu_addr),
	.data_write    (cpu_dout),
	.nWr           (wr),
	.nUDS          (uds_in),
	.nLDS          (lds_in),
	.busstate      (cpustate),
	.longword      (longword),
	.nResetOut     (reset_out_n),
	.FC            (),
	.clr_berr      (),
	.skipFetch     (),
	.regin_out     (),
	.CACR_out      (),
	.VBR_out       (vbr)
);

always @(posedge clk) nmi_addr <= vbr + 32'h7c;

// ------------------------------------------------------------------ address decode
reg turbochip_d, turbokick_d, dcache_d;
always @(posedge clk) begin
	if (~reset_n | ~reset_out_n) begin
		turbochip_d <= 0;
		turbokick_d <= 0;
		dcache_d    <= 0;
	end
	else if (~cpu_req) begin   // no access in flight: safe to switch
		turbochip_d <= cachecfg[0] & cpucfg[1];
		turbokick_d <= cachecfg[1] & cpucfg[1];
		dcache_d    <= cachecfg[2];
	end
end

wire cchip = turbochip_d & (cpustate == 2'b00 | dcache_d);
// Kickstart is read-only and never touched by DMA, so data reads from it
// take the SRAM path as well as instruction fetches
wire ckick = turbokick_d;

reg  z2ram_ena, piram_ena;
reg  pi_is_z3;                                                                   // the Pi board was configured as Zorro III
reg  [5:0] pi_base3;                                                            // its A31:A26 then
reg  [3:0] pi_base;                                                             // A23:A20 of the Pi board: Kickstart puts a
                                                                                // 4 MB board at $200000 or $600000, not on a 4 MB boundary
wire [3:0] pi_off         = cpu_addr[23:20] - pi_base;                         // megabyte within the board
wire sel_z2ram      = (cpu_addr[31:20] == 12'h002) && z2ram_ena;               // $200000-$2FFFFF
wire pi_z3          = pi_big & cpucfg[1];                                       // offered as 64 MB, Zorro III
wire sel_piram      = piram_ena && (pi_is_z3 ? cpu_addr[31:26] == pi_base3    // the 64 MB at its base
                                             : (!cpu_addr[31:24] && pi_off[3:2] == 2'b00));   // or the 4 MB from its base
wire sel_kickram    = !cpu_addr[31:24] && (&cpu_addr[23:19] || cpu_addr[23:19] == 5'b11100) && ckick && wr;
wire sel_kicklower  = !cpu_addr[31:24] && (cpu_addr[23:18] == 6'b111110);
wire sel_chipram    = !cpu_addr[31:21] && cchip;                               // $000000-$1FFFFF
wire sel_nmi_vector = (cpu_addr[31:2] == nmi_addr[31:2]) && (cpustate == 2'b10);
wire ramsel         = cpu_req & ~sel_nmi_vector & (sel_z2ram | sel_chipram | sel_kickram);
wire aksel          = cpu_req & cd32_en & (cpu_addr[31:8] == 24'h00B800);
wire pisel          = cpu_req & ~sel_nmi_vector & sel_piram & ~ramsel;

// ------------------------------------------------------------------ Akiko
reg [15:0] akdat;
assign ak_rd   = wr;
assign ak_wr   = ~wr & (~uds_in | ~lds_in);
assign ak_uds  = ~uds_in;
assign ak_lds  = ~lds_in;
assign ak_addr = cpu_addr[7:1];
assign ak_din  = cpu_dout;
always @(posedge clk) begin
	akready <= 0;
	ak_cs   <= 0;
	if (aksel & ~akready & ~ak_cs) ak_cs <= 1;
	if (ak_cs) begin akdat <= ak_dout; akready <= 1; end
end

// ------------------------------------------------------------------ cache
// 1024 words, direct mapped, in distributed RAM (the block RAM is all in
// use), for Kickstart, the 1 MB fast RAM, the Pi memory and chip RAM.
//
// Chip RAM is also written from the chip bus, by the blitter and the disk
// and by this CPU when it is not on the fast path.  Every such write drops
// what is held at its place (cv, one bit a word, with a write port of its
// own); a word read from the SRAM while such a write goes by is not kept.
// On a CD32 chip RAM is not held: its CD reads into chip RAM past the chip bus.
//
// A read that is not held goes to the SRAM or the Pi as before and is kept
// when it comes back.  In 68020 turbo a read that is held is answered in the next clock:
// two clocks (70 ns) for the access in place of the SRAM's four or the
// Pi's many.  A write of a whole word is kept as it goes out; a write of one
// byte changes that byte of a word that is held.  Everything is dropped while the Amiga is in reset
// (a new Kickstart, a restarted Pi program).
//
// One address serves reading and writing (single-port RAM): the CPU's, or
// the sweep's during reset.
//
// Looking ahead: in the clock in which the CPU leaves an access the RAM is
// free, and reads the word the next access will most likely want: the next
// word after a fetch or the first half of a long word, otherwise the next
// word of the program.  That word waits in a register.  If the next access
// is a read of exactly that address, it is answered in its first clock: one
// clock in place of two.
localparam CB = 10;
(* ram_style = "distributed" *) reg [32:0] cmem [0:(1 << CB) - 1];   // {held, Zorro III Pi board, A25:A11, word}
wire   [15:0] c_tag = {sel_piram & pi_is_z3, cpu_addr[25:11]};       // A25:A24 are 0 everywhere else
reg  [CB-1:0] c_clr = 0;
wire          pirom = sel_piram & pi_is_z3 & (cpu_addr[25:6] == 20'd1);   // the 64 MB board's ROM: not held here
wire          c_chip = cpu_req & ~sel_nmi_vector & sel_chipram & ~cd32_en;
wire          c_sel = (cpu_req & ~sel_nmi_vector & (sel_z2ram | sel_kickram)) | c_chip | (pisel & ~pirom);
wire [CB-1:0] c_idx = cpu_addr[CB:1];
wire          c_seq = (cpustate == 2'b00) | longword;               // the next word follows this one
reg    [31:0] nfa;                                                  // the address after the last fetch
reg    [15:0] nf_tag;
reg           nf_ok;
wire [CB-1:0] c_la  = c_seq ? c_idx + 1'd1 : nfa[CB:1];             // the word looked ahead at
reg    [31:0] nda;                                                  // the address after the last data read
reg    [15:0] nd_tag;
reg           nd_ok;
wire          c_idle = ~cpu_req;                                    // no access: the RAM looks ahead at the data
wire [CB-1:0] c_a   = ~reset_n ? c_clr : adv_mem ? c_la : c_idle ? nda[CB:1] : c_idx;
wire   [32:0] c_qr  = cmem[c_a];
// chip RAM words: held only while no chip bus write has gone by
(* ram_style = "distributed" *) reg cv [0:(1 << CB) - 1];
wire          c_qchip = ~|c_qr[31:26];                              // the entry is a chip RAM word (A25:A21 and the Pi bit 0)
wire          cv_q  = cv[c_a];
wire   [32:0] c_q   = {c_qr[32] & (~c_qchip | cv_q), c_qr[31:0]};
// answers only in 68020 turbo (dcache_d); it is kept up to date in every mode
wire          c_hit = reset_n & dcache_d & c_sel & wr & c_q[32] & (c_q[31:16] == c_tag);
// kept when it comes back from the SRAM or the Pi
wire          c_fill_ram = ram_busy & (ram_ack_t == ram_req_t) & c_sel & ~pisel & wr;
wire          c_fill_pi  = pi_busy  & (pi_ack_t  == pi_req_t)  & pisel & ~pirom & wr;
wire          c_wr       = c_sel & ~wr & ~adv_mem;                  // (a write lasts more than its last clock)
// a write of a whole word is kept; a write of one byte changes that byte of a word that is held
wire          c_keep     = (~uds_in & ~lds_in) | (c_q[32] & (c_q[31:16] == c_tag));

// the word looked ahead at: its address, the entry found there, and whether
// that address is one this cache holds (the same block as the address it was
// worked out from, so the same decode and the same tag)
reg    [31:0] pa;
reg    [32:0] nq;
reg    [15:0] p_tag;
reg           p_ok;
wire   [31:0] c_next = {cpu_addr[31:1] + 1'd1, 1'b0};
wire          c_nok  = c_sel & ~&c_idx & ~(sel_piram & pi_is_z3 & (cpu_addr[25:7] == 19'd0));
assign        hit1   = reset_n & dcache_d & p_ok & nq[32] & (nq[31:16] == p_tag)
                     & cpu_req & wr & (cpu_addr == pa) & ~sel_nmi_vector;
// a second word waits: the one after the last data read, looked at in a clock
// with no access.  It stays good until something held is changed.
reg    [31:0] pa2;
reg    [32:0] nq2;
reg    [15:0] p2_tag;
reg           p2_ok;
assign        hit2   = reset_n & dcache_d & p2_ok & nq2[32] & (nq2[31:16] == p2_tag)
                     & cpu_req & wr & (cpu_addr == pa2) & ~sel_nmi_vector;
// a chip bus write while a chip RAM word is on its way from the SRAM
reg           fill_dirty;
wire          cv_set = (c_wr | c_fill_ram) & c_chip;
// what a chip RAM word is written as: not held if a chip bus write takes cv's
// write port in this clock, or went by while the word was read
wire          c_wv   = c_keep & ~(c_chip & snoop_wr);
wire          c_fv   = ~(c_chip & (snoop_wr | fill_dirty));

always @(posedge clk) begin
	c_clr <= c_clr + 1'd1;
	// a hit is only looked for while the CPU waits: in the clock in which it
	// is let on, the address is still the last access's and the RAM looks ahead
	chit  <= c_hit & ~clkena;
	cdat  <= c_q[15:0];
	if (snoop_wr)                      cv[snoop_addr] <= 1'b0;
	else if (cv_set)                   cv[c_a] <= c_wr ? c_keep : ~fill_dirty;      // (as c_wv and c_fv: no snoop in this clock)
	if (~ram_busy)                     fill_dirty <= 0;
	else if (snoop_wr & (snoop_addr == c_idx)) fill_dirty <= 1;

	if (~reset_n) begin p2_ok <= 0; nd_ok <= 0; end
	else begin
		if (c_idle & nd_ok) begin nq2 <= c_q; pa2 <= nda; p2_tag <= nd_tag; p2_ok <= 1; end
		if (adv_mem & wr & (cpustate == 2'b10)) begin nda <= c_next; nd_tag <= c_tag; nd_ok <= c_nok; end
		if (c_wr | c_fill_ram | c_fill_pi) p2_ok <= 0;
		if (snoop_wr & ~|p2_tag[15:10])    p2_ok <= 0;      // (a chip RAM word)
	end

	if (~reset_n) begin p_ok <= 0; nf_ok <= 0; end
	else if (adv_mem) begin
		nq    <= c_q;
		pa    <= c_seq ? c_next : nfa;
		p_tag <= c_seq ? c_tag  : nf_tag;
		p_ok  <= c_seq ? c_nok  : nf_ok;
		if (cpustate == 2'b00) begin nfa <= c_next; nf_tag <= c_tag; nf_ok <= c_nok; end
	end
	else if (cpu_req) p_ok <= 0;         // an access that waits may change what is held
	if (snoop_wr & ~|p_tag[15:10]) p_ok <= 0;
	if (~reset_n)        cmem[c_a] <= 33'd0;
	else if (c_wr)       cmem[c_a] <= {c_wv, c_tag, uds_in ? c_q[15:8] : cpu_dout[15:8], lds_in ? c_q[7:0] : cpu_dout[7:0]};
	else if (c_fill_ram) cmem[c_a] <= {c_fv, c_tag, ram_rdata};
	else if (c_fill_pi)  cmem[c_a] <= {1'b1, c_tag, pi_rdata};
end

// ------------------------------------------------------------------ recent words
// Eight words in registers, each with its whole address: the last eight that
// were read and took more than one clock (so not the ones the look-ahead
// had ready: the top of a loop, a variable, the stack).  A read of one of
// them is answered in its first clock.
//
// They are kept true: a write by the CPU to one of them changes it (not a
// word of Kickstart, which a write does not change), and a chip bus write
// drops every chip RAM word among them.  A chip RAM word is not taken in
// while such a write is going by.
localparam RN = 8;
reg  [31:0] r_a [0:RN-1];
reg  [15:0] r_d [0:RN-1];
reg  [RN-1:0] r_v = 0, r_c = 0;      // held; a chip RAM word
reg   [2:0] r_p = 0;                 // the next to be replaced
reg         sn_d = 0;                // a chip bus write in the last clock
wire [RN-1:0] r_m;
reg  [15:0] r_q;
genvar ri;
generate for (ri = 0; ri < RN; ri = ri + 1) begin : recent
	assign r_m[ri] = r_v[ri] & (cpu_addr == r_a[ri]);
end endgenerate
integer rj;
always @(*) begin
	r_q = 16'd0;
	for (rj = 0; rj < RN; rj = rj + 1) r_q = r_q | (r_d[rj] & {16{r_m[rj]}});
end
assign hitr = reset_n & dcache_d & cpu_req & wr & (|r_m) & ~sel_nmi_vector;

wire sel_kickaddr = !cpu_addr[31:24] && (&cpu_addr[23:19] || cpu_addr[23:19] == 5'b11100);
// taken in: a read from what the cache holds that waited, as the CPU takes its word
wire r_ins = adv_mem & wr & c_sel & ~hit1 & ~hit2 & ~(|r_m)
           & ~(c_chip & (snoop_wr | sn_d | fill_dirty));

always @(posedge clk) begin
	sn_d <= snoop_wr;
	if (~reset_n) r_v <= 0;
	else begin
		for (rj = 0; rj < RN; rj = rj + 1) begin
			if (cpu_req & ~wr & r_m[rj] & ~sel_kickaddr) begin
				if (~uds_in) r_d[rj][15:8] <= cpu_dout[15:8];
				if (~lds_in) r_d[rj][7:0]  <= cpu_dout[7:0];
			end
		end
		if (r_ins) begin
			r_a[r_p] <= cpu_addr;
			r_d[r_p] <= cpu_din;
			r_v[r_p] <= 1'b1;
			r_c[r_p] <= c_chip;
			r_p      <= r_p + 1'd1;
		end
		if (snoop_wr) for (rj = 0; rj < RN; rj = rj + 1) if (r_c[rj]) r_v[rj] <= 1'b0;
	end
end

// ------------------------------------------------------------------ SRAM path
reg [15:0] ramdat;

always @(posedge clk) begin
	ramready <= 0;
	if (~reset_n) ram_busy <= 0;
	else if (~ram_busy) begin
		if (ramsel & ~ramready & ~c_hit & ~chit & ~hit1 & ~hit2 & ~hitr) begin
			ram_addr  <= {cpu_addr[23:19], cpu_addr[18] | (sel_kicklower & bootrom), cpu_addr[17:1]};
			ram_fast  <= sel_z2ram;
			ram_we    <= ~wr;
			ram_u_n   <= uds_in;
			ram_l_n   <= lds_in;
			ram_wdata <= cpu_dout;
			ram_req_t <= ~ram_req_t;
			ram_busy  <= 1;
		end
	end
	else if (ram_ack_t == ram_req_t) begin
		ram_busy <= 0;
		ramready <= 1;
		ramdat   <= ram_rdata;
	end
end

// ------------------------------------------------------------------ Pi memory path
reg [15:0] pidat;

// The 64 MB board's ROM: thirty words at $40 of the board (pi/diagrom.S),
// read in place of the Pi's.  Kickstart would put a Zorro III memory board
// in front of the 1 MB fast RAM, and programs would run from the slow Pi
// memory.  So the board does not ask to be added to the free memory; its
// ROM is run when the board is configured and adds the memory itself, from
// 64 KB up, at priority -5: after the fast RAM and before chip RAM.
reg  [15:0] pi_rom;
always @(*) begin
	pi_rom = 16'h0000;
	case (pi_addr[5:1])
		5'd0: pi_rom = 16'h9000;
		5'd1: pi_rom = 16'h003C;
		5'd2: pi_rom = 16'h000E;
		5'd3: pi_rom = 16'h002E;
		5'd4: pi_rom = 16'h0000;
		5'd5: pi_rom = 16'h0000;
		5'd6: pi_rom = 16'h0000;
		5'd7: pi_rom = 16'h48E7;
		5'd8: pi_rom = 16'h60C0;
		5'd9: pi_rom = 16'h43E8;
		5'd10: pi_rom = 16'h0072;
		5'd11: pi_rom = 16'hD1FC;
		5'd12: pi_rom = 16'h0001;
		5'd13: pi_rom = 16'h0000;
		5'd14: pi_rom = 16'h203C;
		5'd15: pi_rom = 16'h03FF;
		5'd16: pi_rom = 16'h0000;
		5'd17: pi_rom = 16'h7205;
		5'd18: pi_rom = 16'h74FB;
		5'd19: pi_rom = 16'h4EAE;
		5'd20: pi_rom = 16'hFD96;
		5'd21: pi_rom = 16'h4CDF;
		5'd22: pi_rom = 16'h0306;
		5'd23: pi_rom = 16'h7001;
		5'd24: pi_rom = 16'h4E75;
		5'd25: pi_rom = 16'h5069;
		5'd26: pi_rom = 16'h206D;
		5'd27: pi_rom = 16'h656D;
		5'd28: pi_rom = 16'h6F72;
		5'd29: pi_rom = 16'h7900;
		default: ;
	endcase
end
wire [15:0] pi_rd = (pi_is_z3 && pi_addr[25:6] == 20'd1) ? pi_rom : pi_rdata;

always @(posedge clk) begin
	piready <= 0;
	if (~reset_n) pi_busy <= 0;
	else if (~pi_busy) begin
		if (pisel & ~piready & ~c_hit & ~chit & ~hit1 & ~hit2 & ~hitr) begin
			pi_addr   <= pi_is_z3 ? cpu_addr[25:1] : {4'd0, pi_off[1:0], cpu_addr[19:1]};
			pi_we     <= ~wr;
			pi_u_n    <= uds_in;
			pi_l_n    <= lds_in;
			pi_wdata  <= cpu_dout;
			pi_fetch  <= (cpustate == 2'b00);
			pi_req_t  <= ~pi_req_t;
			pi_busy   <= 1;
		end
	end
	else if (pi_ack_t == pi_req_t) begin
		pi_busy <= 0;
		piready <= 1;
		pidat   <= pi_rd;
	end
end

// ------------------------------------------------------------------ autoconfig
// Card 0: 1 MB Zorro II fast RAM (SRAM), when enabled in the menu.
// Card 1: 4 MB Zorro II Pi memory, while the Pi program runs.
// Each appears at $E80000 in turn, as boards on a real expansion chain.
reg  [1:0] autocfg_card;             // 0, 1, or 2 = done
reg  [3:0] autocfg_data;
reg [15:0] chipdout_i;
wire       card_pi = (autocfg_card == 2'd1);
wire       card_z3 = card_pi & pi_z3;

always @(*) begin
	autocfg_data = 4'b1111;
	case (chip_addr[6:1])
		6'h00: autocfg_data = card_z3 ? 4'b1001 : 4'b1110;   // Zorro III with a ROM, not added to free memory (the ROM does it); or Zorro II, added, no ROM
		6'h01: autocfg_data = card_z3 ? 4'b0010 : card_pi ? 4'b0111 : 4'b0101;   // 64 MB (extended size) : 4 MB : 1 MB
		6'h03: autocfg_data = card_z3 ? 4'b1101 : card_pi ? 4'b1110 : 4'b1111;   // product 2 : 1 : 0 (inverted from here on)
		6'h04: autocfg_data = card_z3 ? 4'b0000 : 4'b1111;                       // Zorro III: memory, no shut-up, extended size
		6'h08: autocfg_data = 4'b1110;                       // manufacturer 0x139C
		6'h09: autocfg_data = 4'b1100;
		6'h0A: autocfg_data = 4'b0110;
		6'h0B: autocfg_data = 4'b0011;
		6'h13: autocfg_data = 4'b1110;                       // serial 1
		6'h16: autocfg_data = card_z3 ? 4'b1011 : 4'b1111;   // the ROM is at $0040 of the board
		default: ;
	endcase
end

wire card_on        = (autocfg_card == 2'd0) ? fastram_en : card_pi ? pi_present : 1'b0;
wire sel_autoconfig = card_on && chip_addr[23:16] == 8'hE8;   // $E80000

assign cpu_din = hitr ? r_q : hit1 ? nq[15:0] : hit2 ? nq2[15:0] : chit ? cdat : ramsel ? ramdat : pisel ? pidat : aksel ? akdat : {sel_autoconfig ? autocfg_data : chipdout_i[15:12], chipdout_i[11:0]};

reg old_uds;
always @(posedge clk) begin
	old_uds <= chip_uds;
	if (~reset_n | ~reset_out_n) begin
		autocfg_card <= 2'd0;
		z2ram_ena    <= 0;
		piram_ena    <= 0;
	end
	else if (autocfg_card != 2'd2 && !card_on) begin
		autocfg_card <= autocfg_card + 1'd1;   // a board that isn't there: the next one answers
	end
	else if (sel_autoconfig && ~chip_rw && ~chip_uds && old_uds) begin
		if (card_z3 && chip_addr[6:1] == 6'h22) begin   // $E80044: a Zorro III board's address (A31-A16) written
			piram_ena    <= 1;
			pi_is_z3     <= 1;
			pi_base3     <= chip_din[15:10];           // a 64 MB board: A31-A26
			autocfg_card <= autocfg_card + 1'd1;
		end
		else if (!card_z3 && chip_addr[6:1] == 6'h24) begin   // $E80048: a Zorro II board's address (A23-A20) written
			if (card_pi) begin
				piram_ena <= 1;
				pi_is_z3  <= 0;
				pi_base   <= chip_din[15:12];
			end
			else z2ram_ena <= 1;
			autocfg_card <= autocfg_card + 1'd1;
		end
		else if (chip_addr[6:1] == 6'h26) begin   // $E8004C: shut up
			autocfg_card <= autocfg_card + 1'd1;
		end
	end
end

// ------------------------------------------------------------------ chip bus cycles
assign chip_addr = cpu_addr[23:1];
assign chip_din  = cpu_dout;

// 7 MHz phase enables at the same clk_sys edges as MiSTer's cpu_ph1/cpu_ph2
// (generated there on clk_114: seen at c1 rise + 3 and + 5 clk_sys)
reg [1:0] k = 0;
reg       c1_d = 0;
always @(posedge clk) begin
	c1_d <= c1;
	if (c1 & ~c1_d) k <= 2'd1;
	else            k <= k + 2'd1;
end
wire ph1 = (k == 2'd2);
wire ph2 = (k == 2'd0);

reg chipreq;
reg ph1n, ph2n;
reg [2:0] ipl_i;
always @(posedge clk) begin
	chipreq <= cpu_req & ~ramsel & ~aksel & ~pisel;
	cpu_ipl <= ipl_i;
	ph1n    <= ph1;
	ph2n    <= ph2;
end

reg [1:0] stage;
reg       waitm;
reg       ready;

always @(negedge clk or negedge reset_n) begin
	if (~reset_n) begin
		stage    <= 0;
		chip_as  <= 1;
		chip_rw  <= 1;
		chip_uds <= 1;
		chip_lds <= 1;
		ready    <= 0;
		chipready <= 0;
		ipl_i    <= 3'b111;
	end
	else begin
		if (ph2n) begin
			waitm <= chip_dtack;
			if (~stage[0]) ipl_i <= chip_ipl;
		end

		chipready <= 0;
		if (ph1n) begin
			chipready <= ready;
			ready <= 0;
			case (stage)
				0: if (chipreq) begin
						chip_as  <= 0;
						chip_rw  <= wr;
						chip_uds <= uds_in;
						chip_lds <= lds_in;
						stage    <= 1;
					end
				1: stage <= 2;
				2: begin
						chipdout_i <= chip_dout;
						if (~waitm) begin
							chip_as  <= 1;
							chip_rw  <= 1;
							chip_uds <= 1;
							chip_lds <= 1;
							ready    <= 1;
							stage    <= 2'd3;
						end
					end
				3: stage <= 0;
				default: ;
			endcase
		end
	end
end

endmodule
