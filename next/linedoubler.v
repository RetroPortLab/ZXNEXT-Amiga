// AmigaNext line doubler: Amiga 15 kHz PAL/NTSC -> 31 kHz progressive.
//
// Input is sampled at 14.19 MHz (every other clk_sys), i.e. at hires pixel
// resolution, which covers lores and hires exactly (super-hires keeps every
// other pixel).  Each stored line is replayed twice at 28.375 MHz, so one
// output line lasts exactly half an input line.  The output pixel clock is
// clk_sys with a pixel on every clock.
//
// A screen mode that already has short lines (programmable-beam modes such as
// DblPAL, DblNTSC, Multiscan, Euro72: 27-31 kHz) is not doubled: it goes
// straight through, a pixel on every clock, and `bypass` is high.
//
// GPL-3.0

module linedoubler
(
	input             clk,         // clk_sys
	input             hs_in_n,     // active low
	input             vs_in_n,     // active low
	input             hblank,
	input             vblank,
	input       [7:0] r_in,
	input       [7:0] g_in,
	input       [7:0] b_in,

	output reg        hs_out_n,
	output reg        vs_out_n,
	output reg        de_out,
	output reg  [7:0] r_out,
	output reg  [7:0] g_out,
	output reg  [7:0] b_out,
	output reg        bypass = 0   // input is already 20 kHz or more: passed straight through
);

localparam HS_WIDTH = 10'd68;     // ~2.4 us output hsync

// two line buffers of 1024 x {blank, r, g, b}
(* ram_style = "block" *) reg [24:0] buf0 [0:1023];
(* ram_style = "block" *) reg [24:0] buf1 [0:1023];

reg        sample = 0;      // 14 MHz sample strobe
reg  [9:0] wr_x = 0;
reg  [9:0] line_len = 10'd908;
reg        wr_sel = 0;
reg        hs_d = 1;
reg        short_d = 0;
// a line under 700 samples (49 us) is from a 20 kHz or faster mode
wire       short_line = (wr_x < 10'd700);

reg  [9:0] rd_x = 0;
reg [24:0] q0, q1;

wire hs_fall = hs_d & ~hs_in_n;

always @(posedge clk) begin
	hs_d   <= hs_in_n;
	sample <= ~sample;

	if (hs_fall) begin
		// new input line: remember its length, swap buffers, restart replay
		line_len <= (wr_x < 10'd800 || wr_x > 10'd1000) ? 10'd908 : wr_x;
		// change over only when two lines in a row agree
		short_d  <= short_line;
		if (short_line == short_d) bypass <= short_line;
		wr_x     <= 0;
		wr_sel   <= ~wr_sel;
		sample   <= 0;
		rd_x     <= 0;
	end
	else begin
		if (sample && wr_x != 10'd1023) wr_x <= wr_x + 10'd1;
		// replay: wrap at half an input line
		if (rd_x == line_len - 10'd1) rd_x <= 0;
		else rd_x <= rd_x + 10'd1;
	end
end

wire [24:0] wdat = {hblank | vblank, r_in, g_in, b_in};

always @(posedge clk) begin
	if (sample & ~wr_sel) buf0[wr_x] <= wdat;
	q0 <= buf0[rd_x];
end

always @(posedge clk) begin
	if (sample &  wr_sel) buf1[wr_x] <= wdat;
	q1 <= buf1[rd_x];
end

reg [9:0] rd_x_d = 0;
reg       vs_d1 = 1, vs_d2 = 1;

always @(posedge clk) begin
	rd_x_d <= rd_x;
	vs_d1  <= vs_in_n;
	vs_d2  <= vs_d1;

	if (bypass) begin
		de_out   <= ~(hblank | vblank);
		{r_out, g_out, b_out} <= (hblank | vblank) ? 24'd0 : {r_in, g_in, b_in};
		hs_out_n <= hs_in_n;
		vs_out_n <= vs_in_n;
	end
	else begin
		// read the buffer that is not being written
		{de_out, r_out, g_out, b_out} <= wr_sel ? {~q0[24], q0[23:0]} : {~q1[24], q1[23:0]};
		if (~de_out_next) {r_out, g_out, b_out} <= 24'd0;

		hs_out_n <= ~(rd_x_d < HS_WIDTH);
		vs_out_n <= vs_d2;
	end
end

wire de_out_next = wr_sel ? ~q0[24] : ~q1[24];

endmodule
