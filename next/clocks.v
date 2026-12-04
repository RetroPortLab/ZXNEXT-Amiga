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
// GPL-3.0

module clocks
(
	input  clk_50,
	output clk_sys,
	output clk_114,
	output clk_ph,
	input  pix_ntsc,     // HDMI clocks: 0 PAL pair, 1 NTSC pair (from hdmi_mode, HDMI in reset)
	input  pix_pt,       // HDMI clocks: 1 the own-timing pair, whatever pix_ntsc says
	output clk_pix,      // HDMI pixel clock: 27 MHz (720x576p), 26.7536 MHz (720x480p) or 28.375 MHz
	output clk_pix5,     // HDMI serialiser clock, 5 x clk_pix
	output locked,
	output locked_hdmi
);

// one BUFG feeds both clock tiles, as in the Next core
wire clk_50b;
BUFG b50 (.I(clk_50), .O(clk_50b));

wire clkfb, clkfb_buf;
wire c0, c1, c3;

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
	.LOCKED   (locked),
	.PWRDWN   (1'b0),
	.RST      (1'b0)
);

BUFG bfb (.I(clkfb), .O(clkfb_buf));
BUFG b0  (.I(c0),    .O(clk_114));
BUFG b1  (.I(c1),    .O(clk_sys));
BUFG b3  (.I(c3),    .O(clk_ph));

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

// HDMI for NTSC screens: clk_sys x 33 = 936.375 MHz VCO, / 35 = 26.7536 MHz,
// / 7 = 133.768 MHz.  858 of these clocks last exactly one doubled NTSC line
// (910 clk_sys), as 864 clocks of 27 MHz last one doubled PAL line.
wire nfb, n0, n1, locked_pal, locked_ntsc, locked_pt;
PLLE2_BASE #(
	.BANDWIDTH       ("OPTIMIZED"),
	.CLKIN1_PERIOD   (35.242),
	.DIVCLK_DIVIDE   (1),
	.CLKFBOUT_MULT   (33),
	.CLKOUT0_DIVIDE  (7),
	.CLKOUT1_DIVIDE  (35),
	.STARTUP_WAIT    ("FALSE")
) plln (
	.CLKIN1  (clk_sys),
	.CLKFBIN (nfb),
	.CLKFBOUT(nfb),
	.CLKOUT0 (n0),
	.CLKOUT1 (n1),
	.CLKOUT2 (),
	.CLKOUT3 (),
	.CLKOUT4 (),
	.CLKOUT5 (),
	.LOCKED  (locked_ntsc),
	.PWRDWN  (1'b0),
	.RST     (~locked)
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
	.RST     (~locked)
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
