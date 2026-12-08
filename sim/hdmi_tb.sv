// Unit test for next/hdmi_576p.v: a line-doubled Amiga-like source at
// 28.375 MHz (908 clocks per line, 624 lines) into the 27 MHz 576p output.
// Clock periods keep the exact 227:216 ratio of the hardware clocks.
//   sim/hdmi_test.sh
`timescale 1ps/1fs

module ODDR #(parameter DDR_CLK_EDGE = "SAME_EDGE", parameter INIT = 1'b0, parameter SRTYPE = "ASYNC")
	(output Q, input C, input CE, input D1, input D2, input R, input S);
	reg d1 = 0, d2 = 0;
	always @(posedge C) begin d1 <= D1; d2 <= D2; end
	assign Q = C ? d1 : d2;
endmodule

module OBUFDS #(parameter IOSTANDARD = "") (input I, output O, output OB);
	assign O = I; assign OB = ~I;
endmodule

module hdmi_tb;

import "DPI-C" function void hdmi_tick(input int q0, input int q1, input int q2, input int rgb, input int de, input int vs);
import "DPI-C" function int  hdmi_report(input int lo_cts, input int hi_cts);

reg clk_sys = 0, clk_pix_p = 0, clk_x5_p = 0, clk_pix_n = 0, clk_x5_n = 0;
// the clock muxes of clocks.v, switched by hdmi_mode
wire ntsc, pt, hold;
reg  clk_pix_t = 0, clk_x5_t = 0;
wire clk_pix = pt ? clk_pix_t : ntsc ? clk_pix_n : clk_pix_p;
wire clk_x5  = pt ? clk_x5_t  : ntsc ? clk_x5_n  : clk_x5_p;
// own-timing pair: clk_sys in frequency (any phase) and five times that
initial begin
	#7000;
	forever begin
`ifdef NTSC_CLK
		repeat (5) begin #3425.816 clk_x5_t = ~clk_x5_t; end
`else
		repeat (5) begin #3456 clk_x5_t = ~clk_x5_t; end
`endif
		clk_pix_t = ~clk_pix_t;
	end
end
// NTSC pair: clk_sys x 33/35 (26.7536 MHz) and five times that
initial forever begin
`ifdef NTSC_CLK
	repeat (5) begin #3633.44 clk_x5_n = ~clk_x5_n; end   // from the NTSC clock (28.625 MHz)
`else
	repeat (5) begin #3665.454545 clk_x5_n = ~clk_x5_n; end
`endif
	clk_pix_n = ~clk_pix_n;
end
`ifdef NTSC_CLK
always #17129.08 clk_sys = ~clk_sys;               // the NTSC clock: 28.625 / 28.375 faster
`else
always #17280 clk_sys = ~clk_sys;                  // 34.56 ns  (216 units)
`endif
initial forever begin                               // 36.32 ns  (227 units), x5 aligned
	repeat (5) begin #3632 clk_x5_p = ~clk_x5_p; end
	clk_pix_p = ~clk_pix_p;
end

// ---------------------------------------------------------------- source
`ifdef SRC_PT
// a DblPAL-like screen, not line-doubled: sent with its own timing
localparam HT = 1032, VT = 565, HDE = 60, VDE = 30, NX = 880, NY = 512;
localparam OHT = 1032, OVT = 565, ODE = 512;
localparam CTS_LO = 28365, CTS_HI = 28385;
`elsif SRC_NTSC
localparam HT = 910, VT = 524, HDE = 80, VDE = 30, NX = 754, NY = 480;
localparam OHT = 858, OVT = 524, ODE = 480;   // 480p at the NTSC pixel clock
localparam CTS_LO = 26744, CTS_HI = 26764;
`else
localparam HT = 908, VT = 624, HDE = 80, VDE = 30, NX = 754, NY = 566;
localparam OHT = 864, OVT = 624, ODE = 576;
localparam CTS_LO = 26990, CTS_HI = 27010;
`endif
reg [10:0] hc = 0; reg [9:0] vc = 0;
reg byp = 0;
reg [10:0] nx = NX; reg [9:0] ny = NY;
`ifdef SRC_LONG
// PAL, with one frame stretched to 668 lines now and then (as 9 Fingers does),
// and the line start moved by 300 clocks at the same time (a beam position write)
reg [10:0] ht = 908; reg [9:0] vt = 624;
reg hjump = 0;
initial forever begin
	#(64'd380_000_000_000) begin vt = 668; hjump = ~hjump; end
	#(64'd23_000_000_000) vt = 624;
end
`elsif SRC_SWITCH
// PAL, then NTSC, then an odd 312-line frame, then PAL again
reg [10:0] ht = 908; reg [9:0] vt = 624;
initial begin
	#(64'd60_000_000_000)  begin ht = 910; vt = 524; end
	#(64'd60_000_000_000)  begin ht = 908; vt = 312; end
	#(64'd30_000_000_000)  begin ht = 908; vt = 624; end
end
`elsif SRC_PTSW
// PAL, then a DblPAL-like screen, then a Multiscan-like one, then PAL again
reg [10:0] ht = 908; reg [9:0] vt = 624;
initial begin
	#(64'd60_000_000_000)  begin ht = 1032; vt = 565; nx = 880; ny = 512; byp = 1; end
	#(64'd120_000_000_000) begin ht = 900;  vt = 525; nx = 760; ny = 480; end
	#(64'd120_000_000_000) begin ht = 908;  vt = 624; nx = 754; ny = 566; byp = 0; end
end
`else
wire [10:0] ht = HT; wire [9:0] vt = VT;
`ifdef SRC_PT
initial byp = 1;
`endif
`endif
`ifdef SRC_LONG
reg hjump_d = 0;
always @(posedge clk_sys) hjump_d <= hjump;
always @(posedge clk_sys) begin
	if (hjump != hjump_d) hc <= (hc + 11'd300 >= ht) ? hc + 11'd300 - ht : hc + 11'd300;
	else hc <= (hc >= ht - 1) ? 11'd0 : hc + 1'd1;
`else
always @(posedge clk_sys) begin
	hc <= (hc >= ht - 1) ? 11'd0 : hc + 1'd1;
`endif
	if (hc >= ht - 1) vc <= (vc >= vt - 1) ? 10'd0 : vc + 1'd1;
end
wire        de_in = hc >= HDE && hc < HDE + nx && vc >= VDE && vc < VDE + ny && vc < vt - 4;
wire        vs_in = vc < 3;
wire [9:0]  ly    = vc - VDE;
wire [10:0] lx    = hc - HDE;
wire [23:0] rgb_in = de_in ? {ly, lx, 3'b101} : 24'd0;

reg rst = 1;
initial #1000000 rst = 0;

// audio: 48 kHz sawtooth from clk_sys, as the core makes pcm_ce
reg [24:0] pacc = 0; reg pcm_ce = 0; reg [15:0] saw = 0;
always @(posedge clk_sys) begin
	pcm_ce <= 0;
`ifdef NTSC_CLK
	if (pacc >= 25'd28625000 - 25'd48000) begin pacc <= pacc + 25'd48000 - 25'd28625000; pcm_ce <= 1; saw <= saw + 16'd1000; end
`else
	if (pacc >= 25'd28375000 - 25'd48000) begin pacc <= pacc + 25'd48000 - 25'd28375000; pcm_ce <= 1; saw <= saw + 16'd1000; end
`endif
	else pacc <= pacc + 25'd48000;
end

wire [3:0] tp, tn;
wire [10:0] pt_htot, pt_hact; wire [9:0] pt_vtot, pt_vact;
hdmi_mode mode (.clk(clk_sys), .vs(vs_in), .de(de_in), .bypass(byp), .ntsc(ntsc), .pt(pt), .hold(hold),
	.pt_htot(pt_htot), .pt_vtot(pt_vtot), .pt_hact(pt_hact), .pt_vact(pt_vact));

hdmi_576p dut (
	.ntsc(ntsc), .pt(pt), .pt_htot(pt_htot), .pt_vtot(pt_vtot), .pt_hact(pt_hact), .pt_vact(pt_vact),
	.clk_sys(clk_sys), .rgb_in(rgb_in), .de_in(de_in), .vs_in(vs_in),
	.pcm_l(saw), .pcm_r(~saw), .pcm_ce(pcm_ce), .dvi_mode(1'b0),
`ifdef NTSC_CLK
	.sys_ntsc(1'b1),
`else
	.sys_ntsc(1'b0),
`endif
`ifdef HDMI_FIT
	.fit(1'b1), .crop(6'd0),
`else
	.fit(1'b0), .crop(6'd17),
`endif
	.clk_pix(clk_pix), .clk_x5(clk_x5), .rst(rst | hold), .tmds_p(tp), .tmds_n(tn));

// ---------------------------------------------------------------- checks
integer frames = 0, errs = 0, pix_ok = 0, ser_ok = 0, ser_bad = 0;
integer hcnt = 0, lcnt = 0, hs_len = 0, vs_lines = 0, de_lines = 0, de_px = 0;
integer line_len = 0, last_line_len = 0, frame_lines = 0;
reg hs_d = 0, vs_d = 0, de_d = 0;
reg [10:0] hp = 0; reg [9:0] vp = 0;

// the registered outputs correspond to the previous clock's h/v
always @(posedge clk_pix) if (!dut.rst_pix[3]) hdmi_tick(dut.tmds0, dut.tmds1, dut.tmds2, dut.rgb_o, dut.de_o, dut.vs_o);

`ifdef HDMI_FIT
wire [20:0] hm = hp * 11'd1072;
wire [23:0] exp_px = {vp, 1'b0, hm[19:10], 3'b101};
`elsif SRC_PT
wire [23:0] exp_px = {vp, hp, 3'b101};
`else
wire [23:0] exp_px = {vp, 11'(hp + 17), 3'b101};
`endif
always @(posedge clk_pix) begin
	hp <= dut.h; vp <= dut.v;
	hs_d <= dut.hs_o; vs_d <= dut.vs_o; de_d <= dut.de_o;
	hcnt <= hcnt + 1;
	if (dut.hs_o && !hs_d) begin
		if (frames >= 2 && hcnt != OHT) begin errs = errs + 1; if (errs < 10) $display("line length %0d", hcnt); end
		hcnt <= 1; lcnt <= lcnt + 1;
	end
	if (dut.vs_o && !vs_d) begin
		if (frames >= 2) begin
			if (lcnt != OVT) begin errs = errs + 1; $display("frame %0d: %0d lines", frames, lcnt); end
			if (de_lines != ODE) begin errs = errs + 1; $display("frame %0d: %0d DE lines", frames, de_lines); end
		end
`ifdef SRC_PT
		frames <= dut.mpt ? frames + 1 : 0; lcnt <= 0; de_lines <= 0;   // checks start once the own timing is in use
`else
		frames <= frames + 1; lcnt <= 0; de_lines <= 0;
`endif
	end
	if (dut.de_o && !de_d) de_lines <= de_lines + 1;
	if (frames >= 2 && dut.de_o) begin
		if (vp < NY) begin
			if (dut.rgb_o !== exp_px) begin
				errs = errs + 1;
				if (errs < 10) $display("pixel (%0d,%0d) = %h want %h", hp, vp, dut.rgb_o, exp_px);
			end
			else pix_ok = pix_ok + 1;
		end
		else if (dut.rgb_o !== 0) errs = errs + 1;
	end
end

// serialiser: rebuild 10-bit words (LSB first) from the pins, sampling both
// x5 edges; at the clock channel's word boundary compare with the encoder
// output at each possible pipeline delay.
reg [9:0] w0 = 0, w1 = 0, w2 = 0, w3 = 0;
always @(posedge clk_x5 or negedge clk_x5) begin
	#1;  // after the ODDR output settles
	w0 = {tp[0], w0[9:1]}; w1 = {tp[1], w1[9:1]}; w2 = {tp[2], w2[9:1]}; w3 = {tp[3], w3[9:1]};
	if (frames >= 1 && w3 == 10'b0000011111) begin
		bounds = bounds + 1;
		for (d = 0; d < 4; d = d + 1) if (w0 == e0[d] && w1 == e1[d] && w2 == e2[d]) hit[d] = hit[d] + 1;
	end
end
reg [9:0] e0 [0:3], e1 [0:3], e2 [0:3];
integer d, bounds = 0, k, d2;
integer hit [0:3];
initial for (d = 0; d < 4; d = d + 1) hit[d] = 0;
always @(posedge clk_pix) begin
	e0[0] <= dut.tmds0; e1[0] <= dut.tmds1; e2[0] <= dut.tmds2;
	for (k = 1; k < 4; k = k + 1) begin e0[k] <= e0[k-1]; e1[k] <= e1[k-1]; e2[k] <= e2[k-1]; end
end
always @* begin
	ser_ok = 0;
	for (d = 0; d < 4; d = d + 1) if (hit[d] > ser_ok) ser_ok = hit[d];
	ser_bad = bounds - ser_ok;
end

`ifdef SRC_LONG
// the monitor's view: every line 862-866 clocks, every frame 622-628 lines (the 625 +- 2 a catch-up may
// make), every line 864 clocks, and the picture back in step after each long frame
integer lg_vs = 0, lg_gap = 0, lg_hc = 0, lg_bad = 0, lg_badline = 0, lg_min = 99999999, lg_max = 0, lg_back = 0;
reg lg_vsd = 0, lg_hsd = 0, lg_inst = 0;
always @(posedge clk_pix) if (!dut.rst_pix[3]) begin
	lg_vsd <= dut.vs_o; lg_hsd <= dut.hs_o; lg_inst <= dut.inst;
	lg_gap <= lg_gap + 1; lg_hc <= lg_hc + 1;
	if (dut.inst && !lg_inst) lg_back = lg_back + 1;
	if (dut.vs_o && !lg_vsd) begin
		if (lg_vs > 2) begin
			if (lg_gap < lg_min) lg_min = lg_gap;
			if (lg_gap > lg_max) lg_max = lg_gap;
			$display("[long] %0t ms: frame of %0d lines, in step %0d", $time / 1000000000, lg_gap / 864, dut.inst);
			if (lg_gap < 622 * 864 || lg_gap > 629 * 864) begin lg_bad = lg_bad + 1; $display("[long] frame of %0d lines", lg_gap / 864); end
		end
		lg_vs <= lg_vs + 1; lg_gap <= 0;
	end
	if (dut.hs_o && !lg_hsd) begin
		if (lg_vs > 3 && (lg_hc < 862 || lg_hc > 866)) begin lg_badline = lg_badline + 1; $display("[long] %0t ms: line of %0d clocks, frame %0d", $time / 1000000000, lg_hc, lg_vs); end
		lg_hc <= 1;
	end
end
initial begin
	#(64'd790_000_000_000);
	$display("[long] vsyncs %0d, frames %0d-%0d lines, out of range %0d, odd lines %0d, back in step %0d times, in step now %0d",
	         lg_vs, lg_min / 864, lg_max / 864, lg_bad, lg_badline, lg_back, dut.inst);
	if (lg_vs >= 25 && lg_bad == 0 && lg_badline == 0 && lg_back >= 2 && dut.inst) $display("HDMI LONG FRAME PASS");
	else $display("HDMI LONG FRAME FAIL");
	$finish;
end
`elsif SRC_SWITCH
// the monitor's view: a vsync at least every 626 lines, and lines of 864-866
// clocks except where the output re-aligned to a new mode
integer sw_vs = 0, sw_gap = 0, sw_maxgap = 0, sw_hc = 0, sw_badline = 0, sw_long = 0;
reg sw_vsd = 0, sw_hsd = 0;
always @(posedge clk_pix) if (!dut.rst_pix[3]) begin
	sw_vsd <= dut.vs_o; sw_hsd <= dut.hs_o;
	sw_gap <= sw_gap + 1; sw_hc <= sw_hc + 1;
	if (dut.vs_o && !sw_vsd) begin
		if (sw_vs > 0 && sw_gap > sw_maxgap) sw_maxgap = sw_gap;
		if (sw_vs > 0 && sw_gap > 626 * 866) sw_long = sw_long + 1;
		$display("[sw] %0t ms: vsync, frame %0d clocks (%0d lines), mode %0s", $time / 1000000000, sw_gap, sw_gap / (dut.m480 ? 858 : 864), dut.m480 ? "480p" : "576p");
		sw_vs <= sw_vs + 1; sw_gap <= 0;
	end
	if (dut.hs_o && !sw_hsd) begin
		if (sw_vs > 1 && sw_hc != (dut.m480 ? 858 : 864)) sw_badline = sw_badline + 1;
		sw_hc <= 1;
	end
end
initial begin
	#(64'd260_000_000_000);
	$display("[sw] vsyncs %0d, longest frame %0d clocks, long frames %0d, odd lines %0d, final mode %0s", sw_vs, sw_maxgap, sw_long, sw_badline, dut.m480 ? "480p" : "576p");
	// a long frame is allowed only where the output re-aligns: at start-up and at each of the two mode changes
	if (sw_vs >= 12 && sw_maxgap <= 1300 * 866 && sw_long <= 3 && sw_badline <= 12 && !dut.m480) $display("HDMI SWITCH PASS");
	else $display("HDMI SWITCH FAIL");
	$finish;
end
`elsif SRC_PTSW
integer sw_vs = 0, sw_gap = 0, sw_hc = 0, sw_ll = 0, sw_seen_pt = 0, sw_own_a = 0, sw_own_b = 0;
reg sw_vsd = 0, sw_hsd = 0;
always @(posedge clk_pix) if (!dut.rst_pix[3]) begin
	sw_vsd <= dut.vs_o; sw_hsd <= dut.hs_o;
	sw_gap <= sw_gap + 1; sw_hc <= sw_hc + 1;
	if (dut.hs_o && !sw_hsd) begin sw_ll <= sw_hc; sw_hc <= 1; end
	if (dut.vs_o && !sw_vsd) begin
		$display("[ptsw] %0t ms: vsync, frame %0d clocks, line %0d, mode %0s (own %0d x %0d in %0d x %0d), errors %0d", $time / 1000000000, sw_gap, sw_ll,
			dut.mpt ? "own" : dut.m480 ? "480p" : "576p", pt_hact, pt_vact, pt_htot, pt_vtot, errs);
		if (dut.mpt) sw_seen_pt = sw_seen_pt + 1;
		if (dut.mpt && sw_ll == 1032 && sw_gap >= 1032 * 565 - 2 && sw_gap <= 1032 * 565 + 2) sw_own_a = sw_own_a + 1;
		if (dut.mpt && sw_ll == 900  && sw_gap >= 900 * 525 - 2 && sw_gap <= 900 * 525 + 2)  sw_own_b = sw_own_b + 1;
		sw_vs <= sw_vs + 1; sw_gap <= 0;
	end
end
initial begin
	#(64'd400_000_000_000);
	if (sw_seen_pt >= 8 && sw_own_a >= 2 && sw_own_b >= 3 && !dut.mpt && !dut.m480) $display("HDMI OWN-TIMING SWITCH PASS");
	else $display("HDMI OWN-TIMING SWITCH FAIL");
	$finish;
end
`else
integer ok;
initial begin
`ifdef SRC_PT
	#(64'd220_000_000_000);
`else
	#(64'd90_000_000_000);
`endif
	$display("frames %0d  boundaries %0d  pixels ok %0d  serial words ok %0d bad %0d  errors %0d", frames, bounds, pix_ok, ser_ok, ser_bad, errs);
	ok = hdmi_report(CTS_LO, CTS_HI);
	if (ok && errs == 0 && frames >= 3 && pix_ok > 800000 && ser_bad == 0 && ser_ok > 100000) $display("HDMI PASS");
	else $display("HDMI FAIL");
	$finish;
end
`endif

endmodule
