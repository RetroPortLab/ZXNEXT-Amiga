// AmigaNext: 4096 x 36 of block RAM (four tiles) with two uses.
//
// On a CD32 it is Akiko's sector buffer, 8192 words of 16 bits: two words to
// a row, written through port A and read through port B.  Otherwise it is
// the 68020's cache (next/cpu_tg68k.v), through port A alone.  The firmware
// sets the machine and resets the Amiga; the cache sweeps the RAM clean
// while the Amiga is in reset.
//
// Port A reads before it writes, so port B (same clock) reads the old word
// of a row that port A is writing.
//
// GPL-3.0
module cache_ram
(
	input             clk,
	input             cd32,       // Akiko has it

	// the cache
	input      [11:0] c_addr,
	input             c_we,
	input      [35:0] c_din,
	output     [35:0] c_q,        // a clock after c_addr

	// Akiko's sector buffer
	input             sb_we,
	input      [12:0] sb_waddr,
	input      [15:0] sb_wdata,
	input      [12:0] sb_raddr,
	output     [15:0] sb_rdata    // a clock after sb_raddr
);

(* ram_style = "block" *) reg [35:0] mem [0:4095];

wire [11:0] a_addr = cd32 ? sb_waddr[12:1] : c_addr;
wire [35:0] a_din  = cd32 ? {2'b00, sb_wdata, 2'b00, sb_wdata} : c_din;
// four lanes of nine bits: a sector word is the two low or the two high lanes
wire  [3:0] a_we   = cd32 ? ({4{sb_we}} & (sb_waddr[0] ? 4'b1100 : 4'b0011)) : {4{c_we}};

reg  [35:0] a_q, b_q;
reg         b_hi;
integer i;
always @(posedge clk) begin
	a_q <= mem[a_addr];
	for (i = 0; i < 4; i = i + 1)
		if (a_we[i]) mem[a_addr][i*9 +: 9] <= a_din[i*9 +: 9];
end
always @(posedge clk) begin
	b_q  <= mem[sb_raddr[12:1]];
	b_hi <= sb_raddr[0];
end

assign c_q      = a_q;
assign sb_rdata = b_hi ? b_q[33:18] : b_q[15:0];

endmodule
