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

// a clock pair from a clock generator with fine phase shift: each step moves
// both clocks a 56th of a VCO period, later (inc) or earlier
module ps_pair #(parameter real T5H = 3632.0, parameter real STEP = 26.0)
	(input psclk, input psen, input psinc, output reg c5 = 0, output reg c1 = 0);
	real adj = 0.0, d;
	integer steps = 0;
	always @(posedge psclk) if (psen) begin adj = adj + (psinc ? STEP : -STEP); steps = steps + (psinc ? 1 : -1); end
	initial forever begin
		repeat (5) begin d = T5H + adj; adj = 0.0; #(d) c5 = ~c5; end
		c1 = ~c1;
	end
endmodule

module hdmi_tb;

import "DPI-C" function void hdmi_tick(input int q0, input int q1, input int q2, input int rgb, input int de, input int vs);
import "DPI-C" function int  hdmi_report(input int lo_cts, input int hi_cts);
import "DPI-C" function void hdmi_mark();

reg clk_sys = 0, clk_pix_p = 0, clk_x5_p = 0, clk_pix_n = 0, clk_x5_n = 0;
// the clock muxes of clocks.v, switched by hdmi_mode
wire ntsc, pt, hold;
reg  clk_pix_t = 0, clk_x5_t = 0;
wire [1:0] ex;
wire [16:0] ps_rate; wire ps_tgl, ex_lock;
wire [2:0] ps_en; wire ps_inc;
wire clk_pix_sn, clk_x5_sn, clk_pix_xp, clk_x5_xp, clk_pix_xn, clk_x5_xn;
`ifdef EXACT
// the three pairs that exact timing steers (clocks.v), periods in this test's time (34560 for 35242 ps)
reg clk_114 = 0;
`ifdef NTSC_CLK
always #4282.27 clk_114 = ~clk_114;
ps_pair #(.T5H(3625.202116), .STEP(25.894)) sn (.psclk(clk_114), .psen(ps_en[0]), .psinc(ps_inc), .c5(clk_x5_sn), .c1(clk_pix_sn));
`else
always #4320 clk_114 = ~clk_114;
ps_pair #(.T5H(3657.142857), .STEP(26.125)) sn (.psclk(clk_114), .psen(ps_en[0]), .psinc(ps_inc), .c5(clk_x5_sn), .c1(clk_pix_sn));
`endif
ps_pair #(.T5H(3637.894737), .STEP(25.985)) xp (.psclk(clk_114), .psen(ps_en[1]), .psinc(ps_inc), .c5(clk_x5_xp), .c1(clk_pix_xp));
ps_pair #(.T5H(3632.0),      .STEP(25.943)) xn (.psclk(clk_114), .psen(ps_en[2]), .psinc(ps_inc), .c5(clk_x5_xn), .c1(clk_pix_xn));
ps_step ps_step (.clk(clk_114), .ps_rate(ps_rate), .ps_tgl(ps_tgl), .pix_ex(ex), .pix_ntsc(ntsc), .ps_en(ps_en), .ps_inc(ps_inc));
wire clk_pix = pt ? clk_pix_t : (ex == 2'd2) ? (ntsc ? clk_pix_xn : clk_pix_xp) : ntsc ? clk_pix_sn : clk_pix_p;
wire clk_x5  = pt ? clk_x5_t  : (ex == 2'd2) ? (ntsc ? clk_x5_xn  : clk_x5_xp)  : ntsc ? clk_x5_sn  : clk_x5_p;
`else
wire clk_pix = pt ? clk_pix_t : ntsc ? clk_pix_n : clk_pix_p;
wire clk_x5  = pt ? clk_x5_t  : ntsc ? clk_x5_n  : clk_x5_p;
`endif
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
// NTSC pair: clk_sys x 0.945 (26.814 MHz; 27.051 MHz from the NTSC clock) and five times that
initial forever begin
`ifdef NTSC_CLK
	repeat (5) begin #3625.202116 clk_x5_n = ~clk_x5_n; end   // from the NTSC clock (28.625 MHz)
`else
	repeat (5) begin #3657.142857 clk_x5_n = ~clk_x5_n; end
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

// NTSC: an Amiga line is 1716.12 output clocks, so 480i and classic lines are
// a clock long now and then, and a field is 31 clocks over 262.5 x 1716
`ifdef SRC_NTSC
localparam SLACK = 2, FSLACK = 40;
`else
localparam SLACK = 0, FSLACK = 0;
`endif
`ifdef EXACT
`ifdef SRC_LONG
`define EXACT_LONG
`endif
`endif
`ifdef SRC_LACE
`ifdef INTERLACED
`define LACE_OUT          // an interlaced screen is sent as 576i / 480i
`endif
`endif
// ---------------------------------------------------------------- source
`ifdef SRC_PT
// a DblPAL-like screen, not line-doubled: sent with its own timing
localparam HT = 1032, VT = 565, HDE = 60, VDE = 30, NX = 880, NY = 512;
localparam OHT = 1032, OVT = 565, ODE = 512;
localparam CTS_LO = 28365, CTS_HI = 28385;
`elsif SRC_NTSC
`ifdef SRC_LONG
localparam HT = 908, VT = 526, HDE = 80, VDE = 30, NX = 754, NY = 480;   // long frames only, as Kickstart sets a screen that is not interlaced
`else
localparam HT = 908, VT = 524, HDE = 80, VDE = 30, NX = 754, NY = 480;   // Minimig's NTSC lines are 227 colour clocks, as PAL's
`endif
`ifdef CLASSIC
localparam OHT = 858, OVT = 524, ODE = 480;   // 480p at the NTSC pixel clock
`elsif LACE_OUT
localparam OHT = 1716, OVT = 262, ODE = 240;  // 480i: fields of 262 and 263 lines
`else
localparam OHT = 858, OVT = 525, ODE = 480;   // standard 480p: 525 lines
`endif
`ifdef EXACT_LONG
localparam CTS_LO = 26988, CTS_HI = 27008;    // exact, long frames: 26.9973 MHz
`elsif NTSC_CLK
localparam CTS_LO = 27040, CTS_HI = 27061;    // from the NTSC clock: 27.0506 MHz
`else
localparam CTS_LO = 26804, CTS_HI = 26825;
`endif
`else
`ifdef SRC_LONG
localparam HT = 908, VT = 626, HDE = 80, VDE = 30, NX = 754, NY = 566;
`else
localparam HT = 908, VT = 624, HDE = 80, VDE = 30, NX = 754, NY = 566;
`endif
`ifdef CLASSIC
localparam OHT = 864, OVT = 624, ODE = 576;
`elsif LACE_OUT
localparam OHT = 1728, OVT = 312, ODE = 288;  // 576i: fields of 312 and 313 lines
`else
localparam OHT = 864, OVT = 625, ODE = 576;   // standard 576p: 625 lines
`endif
`ifdef EXACT_LONG
localparam CTS_LO = 26947, CTS_HI = 26967;    // exact, long frames: 26.9569 MHz
`else
localparam CTS_LO = 26990, CTS_HI = 27010;
`endif
`endif
reg [10:0] hc = 0; reg [9:0] vc = 0;
reg byp = 0;
reg [10:0] nx = NX; reg [9:0] ny = NY;
`ifdef SRC_SWITCH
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
`elsif SRC_JIT
// lines a clock or two either side of the standard, in turn (AmigaVision's menu)
wire [10:0] ht = (vc[1:0] == 2'd0) ? HT + JA : (vc[1:0] == 2'd1) ? HT - 3*JA : (vc[1:0] == 2'd2) ? HT - JA : HT + 3*JA; wire [9:0] vt = VT;
`elsif SRC_XSW
// long frames only, then an interlaced screen, then long frames again
wire [10:0] ht = HT; reg [9:0] vt = VT;
reg xsw_lace = 0;
initial begin #(64'd300_000_000_000) xsw_lace = 1; #(64'd300_000_000_000) xsw_lace = 0; end
always @(posedge clk_sys) if (hc >= ht - 1 && vc >= vt - 1) vt <= (xsw_lace && vt == VT) ? VT - 10'd2 : VT;
`elsif SRC_LACE
// an interlaced screen: fields one doubled line short and one long, in turn
`ifdef LJIT
wire [10:0] ht = (vc[1:0] == 2'd0) ? HT + 1 : (vc[1:0] == 2'd1) ? HT - 3 : (vc[1:0] == 2'd2) ? HT - 1 : HT + 3; reg [9:0] vt = VT;
`else
wire [10:0] ht = HT; reg [9:0] vt = VT;
`endif
always @(posedge clk_sys) if (hc >= ht - 1 && vc >= vt - 1) vt <= (vt == VT) ? VT + 10'd2 : VT;
`else
wire [10:0] ht = HT; wire [9:0] vt = VT;
`ifdef SRC_PT
initial byp = 1;
`endif
`endif
always @(posedge clk_sys) begin
	hc <= (hc >= ht - 1) ? 11'd0 : hc + 1'd1;
	if (hc >= ht - 1) vc <= (vc >= vt - 1) ? 10'd0 : vc + 1'd1;
end
wire        de_in = hc >= HDE && hc < HDE + nx && vc >= VDE && vc < VDE + ny && vc < vt - 4;
wire        vs_in = vc < 3;
wire [9:0]  ly    = vc - VDE;
wire [10:0] lx    = hc - HDE;
wire [23:0] rgb_in = de_in ? {ly, lx, 3'b101} : 24'd0;

`ifndef JA
`define JA 1
`endif
localparam JA = `JA;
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
wire lace;
`ifdef CLASSIC
hdmi_mode mode (.clk(clk_sys), .vs(vs_in), .de(de_in), .bypass(byp), .lace_en(1'b0), .lace(lace), .ntsc(ntsc), .pt(pt), .hold(hold),
`elsif INTERLACED
hdmi_mode mode (.clk(clk_sys), .vs(vs_in), .de(de_in), .bypass(byp), .lace_en(1'b1), .lace(lace), .ntsc(ntsc), .pt(pt), .hold(hold),
`else
hdmi_mode mode (.clk(clk_sys), .vs(vs_in), .de(de_in), .bypass(byp), .lace_en(1'b0), .lace(lace), .ntsc(ntsc), .pt(pt), .hold(hold),
`endif
`ifdef EXACT
	.ex_en(1'b1),
`else
	.ex_en(1'b0),
`endif
`ifdef NTSC_CLK
	.sys_ntsc(1'b1),
`else
	.sys_ntsc(1'b0),
`endif
	.ex(ex),
	.pt_htot(pt_htot), .pt_vtot(pt_vtot), .pt_hact(pt_hact), .pt_vact(pt_vact), .dbg_clr(1'b0));

hdmi_576p dut (
	.ex(ex), .ps_rate(ps_rate), .ps_tgl(ps_tgl), .ex_lock(ex_lock),
	.ntsc(ntsc), .pt(pt), .lace(lace), .pt_htot(pt_htot), .pt_vtot(pt_vtot), .pt_hact(pt_hact), .pt_vact(pt_vact),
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
`ifdef CLASSIC
	.classic(1'b1),
`else
	.classic(1'b0),
`endif
	.clk_pix(clk_pix), .clk_x5(clk_x5), .rst(rst | hold), .tmds_p(tp), .tmds_n(tn));

// ---------------------------------------------------------------- checks
`ifdef CLASSIC
localparam FCHK = 2;
`elsif SRC_PT
localparam FCHK = 2;
`elsif LACE_OUT
localparam FCHK = 10;                               // after the change to 576i / 480i
`elsif SRC_XSW
localparam FCHK = 44;                               // after the last change
`elsif EXACT
localparam FCHK = 14;                               // after the change to exact timing and its lock
`else
localparam FCHK = 4;                                // after the first lock
`endif
integer frames = 0, errs = 0, pix_ok = 0, ser_ok = 0, ser_bad = 0;
integer hcnt = 0, lcnt = 0, hs_len = 0, vs_lines = 0, de_lines = 0, de_px = 0;
integer line_len = 0, last_line_len = 0, frame_lines = 0, min_hl = 9999, max_hl = 0, last_lcnt = 0, vs_clk = 0, vs_line = 0, vs_half = 0;
reg hs_d = 0, vs_d = 0, de_d = 0;
reg [10:0] hp = 0; reg [9:0] vp = 0;

// the registered outputs correspond to the previous clock's h/v
always @(posedge clk_pix) if (!dut.rst_pix[3]) hdmi_tick(dut.tmds0, dut.tmds1, dut.tmds2, dut.rgb_o, dut.de_o, dut.vs_o);

`ifdef HDMI_FIT
`ifdef LACE_OUT
wire [9:0]  vp2 = {vp[8:0], 1'b0};
wire [20:0] hm = hp[10:1] * 11'd1072;
wire [23:0] exp_px = {vp2, 1'b0, hm[19:10], 3'b101};
`else
wire [20:0] hm = hp * 11'd1072;
wire [23:0] exp_px = {vp, 1'b0, hm[19:10], 3'b101};
`endif
`elsif SRC_PT
wire [23:0] exp_px = {vp, hp, 3'b101};
`elsif LACE_OUT
wire [9:0]  vp2 = {vp[8:0], 1'b0};
wire [23:0] exp_px = {vp2, 11'(hp[10:1] + 17), 3'b101};
`else
wire [9:0]  vpb = vp - {9'd0, dut.bot};             // the lower field of an interlaced screen: a line down
wire [23:0] exp_px = {vpb, 11'(hp + 17), 3'b101};
`endif
always @(posedge clk_pix) begin
	hp <= dut.h; vp <= dut.v;
	hs_d <= dut.hs_o; vs_d <= dut.vs_o; de_d <= dut.de_o;
	hcnt <= hcnt + 1;
	vs_clk <= (dut.vs_o && !vs_d) ? 1 : vs_clk + 1;
	if (dut.hs_o && !hs_d) begin
`ifdef CLASSIC
		// classic NTSC: the lock takes up a few clocks in one line of a frame
		if (frames >= FCHK && (hcnt < OHT - 2 * SLACK || hcnt > OHT + 2 * SLACK)) begin errs = errs + 1; if (errs < 10) $display("line length %0d", hcnt); end
`elsif LACE_OUT
		// the simulated NTSC clock pair is a hair off 33/35 (the real one is exact): a clock now and then
		if (frames >= FCHK && (hcnt < OHT - SLACK || hcnt > OHT + SLACK)) begin errs = errs + 1; if (errs < 10) $display("line length %0d", hcnt); end
`elsif SRC_PT
		if (frames >= FCHK && hcnt != OHT) begin errs = errs + 1; if (errs < 10) $display("line length %0d", hcnt); end
`else
`ifdef EXACT
		if (frames >= FCHK && hcnt != OHT) begin errs = errs + 1; if (errs < 10) $display("line length %0d", hcnt); end
`else
		if (frames >= FCHK && (hcnt < OHT - 4 || hcnt > OHT + 4)) begin errs = errs + 1; if (errs < 10) $display("line length %0d", hcnt); end
`endif
		if (frames >= FCHK) begin if (hcnt < min_hl) min_hl = hcnt; if (hcnt > max_hl) max_hl = hcnt; end
`endif
		hcnt <= 1; lcnt <= lcnt + 1;
	end
	if (dut.vs_o && !vs_d) begin
		if (frames >= FCHK) begin
`ifdef LACE_OUT
			// vertical sync to vertical sync: 312.5 or 262.5 lines for every field
			if (vs_clk < (2 * OVT + 1) * OHT / 2 - FSLACK || vs_clk > (2 * OVT + 1) * OHT / 2 + FSLACK) begin errs = errs + 1; $display("field %0d: %0d clocks from the last vertical sync", frames, vs_clk); end
			if (dut.h == dut.H_SS + 1) vs_line = vs_line + 1; else if (dut.h == dut.H_HALF + 1) vs_half = vs_half + 1;
			else begin errs = errs + 1; $display("field %0d: vsync at clock %0d", frames, dut.h); end
`else
			if (lcnt != OVT) begin errs = errs + 1; $display("frame %0d: %0d lines", frames, lcnt); end
`endif
			if (de_lines != ODE) begin errs = errs + 1; $display("frame %0d: %0d DE lines", frames, de_lines); end
		end
`ifdef SRC_PT
		frames <= dut.mpt ? frames + 1 : 0; lcnt <= 0; de_lines <= 0;   // checks start once the own timing is in use
`else
		frames <= frames + 1; lcnt <= 0; de_lines <= 0;
`endif
	end
	if (dut.de_o && !de_d) de_lines <= de_lines + 1;
	if (frames >= FCHK && dut.de_o) begin
`ifdef LACE_OUT
		if (vp2 < NY) begin
`elsif SRC_PT
		if (vp < NY) begin
`elsif HDMI_FIT
		if (vp < NY) begin
`else
		if (vpb < NY) begin
`endif
			if (dut.rgb_o !== exp_px) begin
				errs = errs + 1;
				if (errs < 10) $display("pixel (%0d,%0d) = %h want %h", hp, vp, dut.rgb_o, exp_px);
			end
			else pix_ok = pix_ok + 1;
		end
		else if (dut.rgb_o !== 0) errs = errs + 1;
	end
end

`ifdef EXACT
reg marked = 0;
always @(posedge clk_pix) if (frames == FCHK - 2 && !marked) begin marked <= 1; hdmi_mark(); end
// the loop's view once in step: distance from the reference point, frame length less the standard
integer e_min = 9999, e_max = -9999, b_min = 9999, b_max = -9999, n_lock = 0;
reg xl_d = 0;
always @(posedge clk_pix) begin
	xl_d <= dut.xlk;
	if (dut.xlk && !xl_d) n_lock = n_lock + 1;
	if (frames >= FCHK && dut.upd) begin
		if ($signed(dut.err) < e_min) e_min = $signed(dut.err);
		if ($signed(dut.err) > e_max) e_max = $signed(dut.err);
		if ($signed(dut.b_last) < b_min) b_min = $signed(dut.b_last);
		if ($signed(dut.b_last) > b_max) b_max = $signed(dut.b_last);
	end
end
`endif

// video guard bands: exactly two guard clocks right before every active line,
// and none anywhere else
integer g_run = 0, g_err = 0, g_ok = 0;
reg [2:0] m_d = 0;
always @(posedge clk_pix) if (!dut.rst_pix[3] && frames >= FCHK) begin
	m_d <= dut.tx.mode;
	if (dut.tx.mode == 3'd2) g_run <= g_run + 1;
	else begin
		if (dut.tx.mode == 3'd1 && m_d != 3'd1) begin
			if (g_run != 2) begin g_err = g_err + 1; if (g_err < 6) $display("guard of %0d clocks before a line", g_run); end
			else g_ok = g_ok + 1;
		end
		else if (g_run != 0) begin g_err = g_err + 1; if (g_err < 6) $display("guard of %0d clocks not followed by video", g_run); end
		g_run <= 0;
	end
end

// serialiser: rebuild 10-bit words (LSB first) from the pins, sampling both
// x5 edges; at the clock channel's word boundary compare with the encoder
// output at each possible pipeline delay.
reg [9:0] w0 = 0, w1 = 0, w2 = 0, w3 = 0;
always @(posedge clk_x5 or negedge clk_x5) begin
	#1;  // after the ODDR output settles
	w0 = {tp[0], w0[9:1]}; w1 = {tp[1], w1[9:1]}; w2 = {tp[2], w2[9:1]}; w3 = {tp[3], w3[9:1]};
`ifdef EXACT
	if (frames >= FCHK && w3 == 10'b0000011111) begin
`else
	if (frames >= 1 && w3 == 10'b0000011111) begin
`endif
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

`ifdef SRC_SWITCH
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
`ifdef CLASSIC
		if (sw_vs > 1 && sw_hc != (dut.m480 ? 858 : 864)) sw_badline = sw_badline + 1;
`else
		// standard timing: lines a few clocks either side of the standard length
		if (sw_vs > 1 && (sw_hc < (dut.m480 ? 854 : 860) || sw_hc > (dut.m480 ? 862 : 868))) sw_badline = sw_badline + 1;
`endif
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
`elsif LACE_OUT
	#(64'd400_000_000_000);
	$display("fields with the vertical sync at the line start %0d, half a line on %0d", vs_line, vs_half);
	if (vs_line < 3 || vs_half < 3) errs = errs + 1;
`elsif SRC_XSW
	#(64'd1200_000_000_000);
`elsif EXACT
	#(64'd800_000_000_000);
`else
	#(64'd250_000_000_000);
`endif
`ifdef EXACT
	$display("exact: kind %0d  in step %0d  rate %0d  phase steps %0d / %0d / %0d  distance %0d..%0d clocks  frame %0d..%0d over standard  locks %0d",
		ex, ex_lock, $signed(dut.rate), sn.steps, xp.steps, xn.steps, e_min, e_max, b_min, b_max, n_lock);
`ifdef SRC_XSW
	if (!ex_lock || n_lock < 3 || n_lock > 5 || ex != 2'd2) errs = errs + 1;   // set again at each change, and once before it as the frames change
`else
	if (!ex_lock || n_lock != 1) errs = errs + 1;
`endif
`endif
	$display("frames %0d  boundaries %0d  pixels ok %0d  serial words ok %0d bad %0d  errors %0d  lines %0d..%0d clocks", frames, bounds, pix_ok, ser_ok, ser_bad, errs, min_hl, max_hl);
	ok = hdmi_report(CTS_LO, CTS_HI);
	$display("video guards ok %0d bad %0d", g_ok, g_err);
	if (ok && errs == 0 && g_err == 0 && frames >= 3 && pix_ok > 800000 && ser_bad == 0 && ser_ok > 100000) $display("HDMI PASS");
	else $display("HDMI FAIL");
	$finish;
end
`endif

endmodule
