// AmigaNext HDMI mode: PAL or NTSC output, from the length of the Amiga's
// frame, and the changeover between the two pixel clocks.
//
// 576p (864 clocks per line at 27 MHz) has exactly the line period of a
// doubled PAL line (908 clk_sys).  A doubled NTSC line is 910 clk_sys, so
// 480p (858 clocks per line) needs a 26.7536 MHz pixel clock, 33/35 of
// clk_sys, to have exactly that period.  Each mode then has standard,
// constant line lengths and stays in step with the Amiga without a frame
// buffer.  clocks.v makes both clock pairs and switches between them.
//
// The mode changes after two frames in a row of the other standard.  HDMI is
// held in reset (hold) while the clocks are switched.  Frames of any other
// length (programmable-beam modes) change nothing.
//
// GPL-3.0

module hdmi_mode
(
	input      clk,          // clk_sys
	input      vs,           // Amiga vertical sync (either polarity: edges are used)
	output reg ntsc = 0,     // pixel clock select and 480p mode
	output reg hold = 0      // hold HDMI in reset: the clocks are changing
);

// clk_sys per frame: PAL 624-626 x 908 = 566592-568408,
//                    NTSC 524-526 x 910 = 476840-478660
localparam [19:0] PAL_MIN  = 20'd545000, PAL_MAX  = 20'd590000;
localparam [19:0] NTSC_MIN = 20'd455000, NTSC_MAX = 20'd500000;

reg  [1:0] vs_s = 0;
reg        vs_d = 0;
reg [19:0] fp = 0;
reg  [1:0] prev = 2'd2;
reg [12:0] seq = 0;
reg        target = 0;

wire [1:0] cls = (fp >= PAL_MIN  && fp <= PAL_MAX)  ? 2'd0 :
                 (fp >= NTSC_MIN && fp <= NTSC_MAX) ? 2'd1 : 2'd2;

always @(posedge clk) begin
	vs_s <= {vs_s[0], vs};
	vs_d <= vs_s[1];
	if (fp != 20'hFFFFF) fp <= fp + 1'd1;

	if (vs_s[1] & ~vs_d) begin
		fp   <= 0;
		prev <= cls;
		if (!hold && cls != 2'd2 && cls == prev && cls[0] != ntsc) begin
			hold   <= 1;
			target <= cls[0];
			seq    <= 0;
		end
	end

	if (hold) begin
		seq <= seq + 1'd1;
		if (seq == 13'd1024) ntsc <= target;     // HDMI is in reset: switch the clocks
		if (&seq) hold <= 0;                     // 0.29 ms: both clock muxes have settled
	end
end

endmodule
