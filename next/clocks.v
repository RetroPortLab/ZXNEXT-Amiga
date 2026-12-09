// AmigaNext clock generation for the ZX Spectrum Next (Artix-7)
//
// 50 MHz board oscillator -> MMCM, VCO = 50 / 2 * 28.375 = 709.375 MHz
// (CLKFBOUT_MULT_F is limited to 64; 709 MHz suits both -1 and -2 parts)
//   clk_114  = 709.375 / 6.25 = 113.500 MHz  SRAM controller (4 x clk_sys)
//   clk_sys  = 709.375 / 25   =  28.375 MHz  Amiga chipset, CPU, video
//   clk_ph   = 709.375 / 25   =  28.375 MHz, +32.4 deg (~3.2 ns) for the VGA DAC data
// HDMI pixel clocks come from three PLLs (PAL from 50 MHz; NTSC and the
// Amiga's own timing from clk_sys).
//
// 28.375 MHz is 6 ppm away from the real PAL 28.37516 MHz.
//
// NTSC: a second MMCM gives the same three clocks from 28.625 MHz (VCO
// 50 / 2 * 28.625 = 715.625 MHz; 0.04% from the real NTSC 28.63636 MHz),
// and glitch-free clock muxes pick the pair the Amiga's screen wants
// (sys_ntsc).  Then a doubled NTSC line lasts 858 clocks of 26.989 MHz,
// within HDMI's 0.5% of the standard 720x480p (27 MHz), where the PAL clock
// gave 26.754 MHz (-0.9%), which some screens refuse.  Both MMCMs run all
// the time; while the muxes change over, clk_114 and clk_sys may each pause
// for about one period (the SRAM controller's frame restarts on every c1
// edge, so it finds its step again by itself).
//
// GPL-3.0

module clocks
(
	input  clk_50,
	output clk_sys,
	output clk_114,
	output clk_ph,
	input  sys_ntsc,     // clk_sys, clk_114, clk_ph: 0 from 28.375 MHz, 1 from 28.625 MHz (NTSC)
	input  pix_ntsc,     // HDMI clocks: 0 PAL pair, 1 NTSC pair (from hdmi_mode, HDMI in reset)
	input  pix_pt,       // HDMI clocks: 1 the own-timing pair, whatever pix_ntsc says
	output clk_pix,      // HDMI pixel clock: 27 MHz (720x576p), 26.989 MHz (720x480p; 26.754 from the PAL clock) or clk_sys
	output clk_pix5,     // HDMI serialiser clock, 5 x clk_pix
	output locked,
	output locked_hdmi
);

// one BUFG feeds both clock tiles, as in the Next core
wire clk_50b;
BUFG b50 (.I(clk_50), .O(clk_50b));

wire clkfb, clkfb_buf;
wire c0, c1, c3, locked_p;

MMCME2_BASE #(
	.BANDWIDTH        ("OPTIMIZED"),
	.CLKIN1_PERIOD    (20.0),
	.DIVCLK_DIVIDE    (2),
	.CLKFBOUT_MULT_F  (28.375),
	.CLKFBOUT_PHASE   (0.0),
	.CLKOUT0_DIVIDE_F (6.25),    // 113.5 MHz
	.CLKOUT1_DIVIDE   (25),      // 28.375 MHz
	.CLKOUT0_PHASE    (0.0),
	.CLKOUT1_PHASE    (0.0),
	.CLKOUT3_DIVIDE   (25),      // 28.375 MHz, delayed
	.CLKOUT3_PHASE    (32.4),
	.STARTUP_WAIT     ("FALSE")
) mmcm (
	.CLKIN1   (clk_50b),
	.CLKFBIN  (clkfb_buf),
	.CLKFBOUT (clkfb),
	.CLKFBOUTB(),
	.CLKOUT0  (c0),
	.CLKOUT0B (),
	.CLKOUT1  (c1),
	.CLKOUT1B (),
	.CLKOUT2  (),
	.CLKOUT2B (),
	.CLKOUT3  (c3),
	.CLKOUT3B (),
	.CLKOUT4  (),
	.CLKOUT5  (),
	.CLKOUT6  (),
	.LOCKED   (locked_p),
	.PWRDWN   (1'b0),
	.RST      (1'b0)
);

BUFG bfb (.I(clkfb), .O(clkfb_buf));

// the NTSC set: 715.625 MHz VCO, / 6.25 = 114.5 MHz, / 25 = 28.625 MHz
wire nclkfb, nclkfb_buf, nc0, nc1, nc3, locked_n;
MMCME2_BASE #(
	.BANDWIDTH        ("OPTIMIZED"),
	.CLKIN1_PERIOD    (20.0),
	.DIVCLK_DIVIDE    (2),
	.CLKFBOUT_MULT_F  (28.625),
	.CLKFBOUT_PHASE   (0.0),
	.CLKOUT0_DIVIDE_F (6.25),    // 114.5 MHz
	.CLKOUT1_DIVIDE   (25),      // 28.625 MHz
	.CLKOUT0_PHASE    (0.0),
	.CLKOUT1_PHASE    (0.0),
	.CLKOUT3_DIVIDE   (25),      // 28.625 MHz, delayed
	.CLKOUT3_PHASE    (32.4),
	.STARTUP_WAIT     ("FALSE")
) mmcmn (
	.CLKIN1   (clk_50b),
	.CLKFBIN  (nclkfb_buf),
	.CLKFBOUT (nclkfb),
	.CLKFBOUTB(),
	.CLKOUT0  (nc0),
	.CLKOUT0B (),
	.CLKOUT1  (nc1),
	.CLKOUT1B (),
	.CLKOUT2  (),
	.CLKOUT2B (),
	.CLKOUT3  (nc3),
	.CLKOUT3B (),
	.CLKOUT4  (),
	.CLKOUT5  (),
	.CLKOUT6  (),
	.LOCKED   (locked_n),
	.PWRDWN   (1'b0),
	.RST      (1'b0)
);
BUFG bnfb (.I(nclkfb), .O(nclkfb_buf));
assign locked = locked_p & locked_n;

// PAL or NTSC set (S may change at any time: BUFGMUX_CTRL switches without glitches)
BUFGMUX_CTRL bs0 (.I0(c0), .I1(nc0), .S(sys_ntsc), .O(clk_114));
BUFGMUX_CTRL bs1 (.I0(c1), .I1(nc1), .S(sys_ntsc), .O(clk_sys));
BUFGMUX_CTRL bs3 (.I0(c3), .I1(nc3), .S(sys_ntsc), .O(clk_ph));

// the HDMI PLLs that follow clk_sys start again after it changes over
reg  [1:0] ns_s = 0;
reg  [7:0] sw_rst = 0;
always @(posedge clk_50b) begin
	ns_s <= {ns_s[0], sys_ntsc};
	if (ns_s[1] ^ ns_s[0]) sw_rst <= 8'hFF;      // about 5 us
	else if (sw_rst) sw_rst <= sw_rst - 1'd1;
end
wire rst_follow = ~locked | (sw_rst != 0);

// HDMI: 50 MHz x 27 = 1350 MHz VCO, / 50 = 27 MHz, / 10 = 135 MHz
wire pfb, pfb_buf, p0, p1;
PLLE2_BASE #(
	.BANDWIDTH       ("OPTIMIZED"),
	.CLKIN1_PERIOD   (20.0),
	.DIVCLK_DIVIDE   (1),
	.CLKFBOUT_MULT   (27),
	.CLKOUT0_DIVIDE  (10),
	.CLKOUT1_DIVIDE  (50),
	.STARTUP_WAIT    ("FALSE")
) pll (
	.CLKIN1  (clk_50b),
	.CLKFBIN (pfb_buf),
	.CLKFBOUT(pfb),
	.CLKOUT0 (p0),
	.CLKOUT1 (p1),
	.CLKOUT2 (),
	.CLKOUT3 (),
	.CLKOUT4 (),
	.CLKOUT5 (),
	.LOCKED  (locked_pal),
	.PWRDWN  (1'b0),
	.RST     (1'b0)
);
BUFG bpfb (.I(pfb), .O(pfb_buf));

// HDMI for NTSC screens: clk_sys x 23.625 = 670.4 MHz VCO, / 25 = 26.814 MHz,
// / 5 = 134.07 MHz (from the NTSC clock: 676.3 MHz, 27.0506 / 135.25 MHz).
// Minimig's NTSC lines are 227 colour clocks like PAL's (1816 clk_sys, 908
// doubled), and 1816 clk_sys are 1716.12 of these clocks: within 0.007% of
// two lines of 480p (858) or one of 480i (1716), as PAL's are exactly two
// lines of 576p.  A fractional multiplier needs an MMCM (52/55 on a PLL was
// 0.06% off: 0.95 of a clock every Amiga line).
wire nfb, n0, n1, locked_pal, locked_ntsc, locked_pt;
MMCME2_BASE #(
	.BANDWIDTH        ("OPTIMIZED"),
	.CLKIN1_PERIOD    (35.242),
	.DIVCLK_DIVIDE    (1),
	.CLKFBOUT_MULT_F  (23.625),
	.CLKFBOUT_PHASE   (0.0),
	.CLKOUT0_DIVIDE_F (5.0),
	.CLKOUT1_DIVIDE   (25),
	.STARTUP_WAIT     ("FALSE")
) plln (
	.CLKIN1   (clk_sys),
	.CLKFBIN  (nfb),
	.CLKFBOUT (nfb),
	.CLKFBOUTB(),
	.CLKOUT0  (n0),
	.CLKOUT0B (),
	.CLKOUT1  (n1),
	.CLKOUT1B (),
	.CLKOUT2  (),
	.CLKOUT2B (),
	.CLKOUT3  (),
	.CLKOUT3B (),
	.CLKOUT4  (),
	.CLKOUT5  (),
	.CLKOUT6  (),
	.LOCKED   (locked_ntsc),
	.PWRDWN   (1'b0),
	.RST      (rst_follow)
);
// HDMI with the Amiga's own timing (27-31 kHz screen modes): a pixel clock
// equal to clk_sys in frequency, from its own PLL so that it is one more
// clock of the HDMI kind.  clk_sys x 30 = 851.25 MHz VCO, / 30 = 28.375 MHz,
// / 6 = 141.875 MHz.
wire tfb, t0, t1;
PLLE2_BASE #(
	.BANDWIDTH       ("OPTIMIZED"),
	.CLKIN1_PERIOD   (35.242),
	.DIVCLK_DIVIDE   (1),
	.CLKFBOUT_MULT   (30),
	.CLKOUT0_DIVIDE  (6),
	.CLKOUT1_DIVIDE  (30),
	.STARTUP_WAIT    ("FALSE")
) pllp (
	.CLKIN1  (clk_sys),
	.CLKFBIN (tfb),
	.CLKFBOUT(tfb),
	.CLKOUT0 (t0),
	.CLKOUT1 (t1),
	.CLKOUT2 (),
	.CLKOUT3 (),
	.CLKOUT4 (),
	.CLKOUT5 (),
	.LOCKED  (locked_pt),
	.PWRDWN  (1'b0),
	.RST     (rst_follow)
);
assign locked_hdmi = locked_pal & locked_ntsc & locked_pt;

// glitch-free switches between the three pairs: PAL or NTSC, then that or
// the own-timing pair
wire x0, x1;
BUFGMUX_CTRL bp0 (.I0(p0), .I1(n0), .S(pix_ntsc), .O(x0));
BUFGMUX_CTRL bp1 (.I0(p1), .I1(n1), .S(pix_ntsc), .O(x1));
BUFGMUX_CTRL bq0 (.I0(x0), .I1(t0), .S(pix_pt),   .O(clk_pix5));
BUFGMUX_CTRL bq1 (.I0(x1), .I1(t1), .S(pix_pt),   .O(clk_pix));

endmodule
