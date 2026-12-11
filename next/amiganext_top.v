// AmigaNext - Amiga 500 (Minimig, from MiSTer) for the ZX Spectrum Next
// Top level for the board Issue 5 (KS3: XC7A35T-CSG324, 4 MB SRAM, 8-bit
// per channel VGA via ADV7125 + 74ALVC574).  Pinout from the SpecNext
// zxnext_top_issue5.vhd / zxnext_pins_issue5.xdc.
//
//   68000 (fx68k) at 7.09 MHz, OCS/ECS chipset
//   1 MB chip RAM + 512 KB slow RAM + 512 KB Kickstart in the 2 MB SRAM
//   floppy DF0/DF1 from .adf files on the SD card
//   HDMI with 48 kHz audio (31 kHz video), VGA, analogue audio
//   PS/2 keyboard and mouse, Next membrane keyboard, two joysticks
//
// GPL-3.0

module amiganext_top
(
	input         clock_50_i,

	// SRAM
	output [20:0] ram_addr_o,
	inout  [15:0] ram_data_io,
	output        ram_cs_n_o,
	output        ram_oe_n_o,
	output        ram_we_n_o,
	output        ram_ub_n_o,
	output        ram_lb_n_o,

	// SD card
	output        sd_cs0_n_o,
	output        sd_cs1_n_o,
	output        sd_sclk_o,
	output        sd_mosi_o,
	input         sd_miso_i,

	// PS/2
	inout         ps2_clk_io,
	inout         ps2_data_io,
	inout         ps2_pin2_io,      // second channel (mouse) data
	inout         ps2_pin6_io,      // second channel (mouse) clock

	// membrane keyboard
	output  [7:0] keyb_row_o,
	input   [6:0] keyb_col_i,

	// buttons
	input         btn_reset_n_i,
	input         btn_divmmc_n_i,
	input         btn_multiface_n_i,

	// joysticks
	input         joyp1_i,
	input         joyp2_i,
	input         joyp3_i,
	input         joyp4_i,
	input         joyp6_i,
	input         joyp9_i,
	output        joyp7_o,
	output        joysel_o,

	// video
	output  [3:0] rgb_r_o,          // DDR: bit n on rise, bit n+4 on fall
	output  [3:0] rgb_g_o,
	output  [3:0] rgb_b_o,
	output        hsync_o,
	output        vsync_o,
	output        vgaclk_o,         // ADV7125 clock (upper 4 bits)
	output        vgaclkn_o,        // 74ALVC574 clock (lower 4 bits)
	output  [3:0] hdmi_p_o,
	output  [3:0] hdmi_n_o,

	// audio
	output        audioext_l_o,
	output        audioext_r_o,
	output        audioint_o,

	// Raspberry Pi accelerator header (GPIO n = accel_io[n])
	inout  [27:0] accel_io,

	// unused board signals held in a safe state
	output        esp_tx_o,
	output        esp_cts_n_o,
	output        bus_int_n_o,
	output        flash_cs_n_o
);

assign audioint_o   = 1'b0;
assign esp_tx_o     = 1'b1;
assign esp_cts_n_o  = 1'b1;
assign bus_int_n_o  = 1'b1;
assign flash_cs_n_o = 1'b1;

// ------------------------------------------------------------------ clocks
wire clk_sys, clk_114, clk_ph, clk_pix, clk_pix5, locked, locked_hdmi;

wire pix_ntsc, pix_pt, pix_lace, hdmi_hold;
wire  [1:0] pix_ex;
wire [16:0] ps_rate;
wire        ps_tgl, ex_lock;
wire [31:0] hdmi_dbg, hdmi_dbg_f;   // what HDMI has seen, for the menu (hdmi_mode)
wire        hdmi_dbg_clr;
wire [10:0] hdmi_dbg_hlen;
wire  [9:0] hdmi_dbg_lines;
wire [10:0] hdmi_dbg_width;
wire pal_beam, ntsc_clk_en;

// An NTSC screen runs the Amiga from the NTSC clock (see clocks.v), once
// Agnus has stayed in NTSC beam timing for about 1.2 s (and PAL the same
// way back), as a real NTSC Amiga runs from its own crystal.  Each change
// restarts HDMI, so a screen that flicks between the two must not trigger it.
reg        sys_ntsc = 0;
reg [24:0] ns_cnt = 0;
wire       want_ntsc = ~pal_beam & ntsc_clk_en;
always @(posedge clk_sys) begin
	if (want_ntsc == sys_ntsc) ns_cnt <= 0;
	else if (&ns_cnt) begin sys_ntsc <= want_ntsc; ns_cnt <= 0; end
	else ns_cnt <= ns_cnt + 1'd1;
end

clocks clocks
(
	.clk_50  (clock_50_i),
	.sys_ntsc(sys_ntsc),
	.clk_sys (clk_sys),
	.clk_114 (clk_114),
	.clk_ph  (clk_ph),
	.pix_ntsc(pix_ntsc),
	.pix_pt  (pix_pt),
	.pix_ex  (pix_ex),
	.ps_rate (ps_rate),
	.ps_tgl  (ps_tgl),
	.clk_pix (clk_pix),
	.clk_pix5(clk_pix5),
	.locked_hdmi(locked_hdmi),
	.locked  (locked)
);

reg [7:0] por = 8'hFF;
always @(posedge clk_sys) por <= locked ? {por[6:0], 1'b0} : 8'hFF;
wire reset = por[7];

// ------------------------------------------------------------------ core
wire [15:0] sram_dout;
wire        sram_dout_en;
wire  [1:0] ps2_clk_low, ps2_dat_low;
wire [23:0] osd_rgb;
wire        osd_de, osd_hs, osd_vs;
wire [23:0] hdmi_rgb;
wire        hdmi_de, hdmi_vs, hdmi_bypass;
wire  [7:0] misc;
wire [15:0] video_cfg;
wire [15:0] pcm_l, pcm_r;
wire        pcm_ce;
wire  [7:0] vga_r, vga_g, vga_b;
wire  [7:0] keyb_row_n;
wire        vga_hs, vga_vs;

assign ram_data_io = sram_dout_en ? sram_dout : 16'hZZZZ;
// membrane rows are open drain, as on the Next core (0 or Z, board pull-ups)
genvar ri;
generate for (ri = 0; ri < 8; ri = ri + 1) begin : krow
	assign keyb_row_o[ri] = keyb_row_n[ri] ? 1'bz : 1'b0;
end endgenerate
assign ps2_clk_io  = ps2_clk_low[0] ? 1'b0 : 1'bz;
assign ps2_data_io = ps2_dat_low[0] ? 1'b0 : 1'bz;
assign ps2_pin6_io = ps2_clk_low[1] ? 1'b0 : 1'bz;
assign ps2_pin2_io = ps2_dat_low[1] ? 1'b0 : 1'bz;

wire [27:0] pi_out, pi_oe;
genvar pg;
generate for (pg = 0; pg < 28; pg = pg + 1) begin : accel
	assign accel_io[pg] = pi_oe[pg] ? pi_out[pg] : 1'bz;
end endgenerate

amiganext_core core
(
	.clk_sys     (clk_sys),
	.clk_114     (clk_114),
	.sys_ntsc    (sys_ntsc),
	.reset       (reset),
	.sram_a      (ram_addr_o),
	.sram_dout   (sram_dout),
	.sram_dout_en(sram_dout_en),
	.sram_din    (ram_data_io),
	.sram_ce_n   (ram_cs_n_o),
	.sram_oe_n   (ram_oe_n_o),
	.sram_we_n   (ram_we_n_o),
	.sram_ub_n   (ram_ub_n_o),
	.sram_lb_n   (ram_lb_n_o),
	.sd_cs_n     (sd_cs0_n_o),
	.sd_cs1_n    (sd_cs1_n_o),
	.sd_sclk     (sd_sclk_o),
	.sd_mosi     (sd_mosi_o),
	.sd_miso     (sd_miso_i),
	.ps2_clk_in  ({ps2_pin6_io, ps2_clk_io}),
	.ps2_dat_in  ({ps2_pin2_io, ps2_data_io}),
	.ps2_clk_low (ps2_clk_low),
	.ps2_dat_low (ps2_dat_low),
	.keyb_row_n  (keyb_row_n),
	.keyb_col_n  (keyb_col_i),
	.joy_pins    ({joyp9_i, joyp6_i, joyp4_i, joyp3_i, joyp2_i, joyp1_i}),
	.joy_sel     (joysel_o),
	.buttons_n   ({btn_reset_n_i, btn_multiface_n_i, btn_divmmc_n_i}),
	.uart_tx     (joyp7_o),
	.osd_rgb     (osd_rgb),
	.osd_de      (osd_de),
	.osd_hs      (osd_hs),
	.osd_vs      (osd_vs),
	.hdmi_rgb    (hdmi_rgb),
	.hdmi_de     (hdmi_de),
	.hdmi_vs     (hdmi_vs),
	.hdmi_bypass (hdmi_bypass),
	.vga_r       (vga_r),
	.vga_g       (vga_g),
	.vga_b       (vga_b),
	.vga_hs      (vga_hs),
	.vga_vs      (vga_vs),
	.audio_l     (audioext_l_o),
	.audio_r     (audioext_r_o),
	.pcm_l       (pcm_l),
	.pcm_r       (pcm_r),
	.pcm_ce      (pcm_ce),
	.misc        (misc),
	.video_cfg   (video_cfg),
	.pal_beam    (pal_beam),
	.ntsc_clk_en (ntsc_clk_en),
	.hdmi_dbg    (hdmi_dbg),
	.hdmi_dbg_f  (hdmi_dbg_f),
	.hdmi_dbg_clr(hdmi_dbg_clr),
	.pi_in       (accel_io),
	.pi_out      (pi_out),
	.pi_oe       (pi_oe)
);

// ------------------------------------------------------------------ VGA (Issue 5)
// As the Next core does it: colour leaves through ODDRs on a clock ~3 ns
// behind clk_sys (ADV7125 hold time), low nibble on the rising edge and
// high nibble on the falling edge.  vgaclkn (rising at the clk_sys fall)
// latches the low nibble into the '574, vgaclk (rising with clk_sys) clocks
// the high nibble plus the '574 output into the ADV7125.  Syncs get one
// extra clock for the ADV7125 pipeline.
reg [23:0] rgb_fall;
reg  [1:0] hs_d = 2'b11, vs_d = 2'b11;
reg        rst_fall = 1;

always @(negedge clk_sys) begin
	rgb_fall <= {vga_r, vga_g, vga_b};
	rst_fall <= reset;
end

always @(posedge clk_sys) begin
	hs_d <= {hs_d[0], vga_hs};
	vs_d <= {vs_d[0], vga_vs};
end

ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) oddr_vgaclk
	(.Q(vgaclk_o),  .C(clk_sys), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(reset));
ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) oddr_vgaclkn
	(.Q(vgaclkn_o), .C(clk_sys), .CE(1'b1), .D1(1'b0), .D2(1'b1), .R(1'b0), .S(reset));
ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) oddr_hs
	(.Q(hsync_o),   .C(clk_sys), .CE(1'b1), .D1(hs_d[1]), .D2(hs_d[1]), .R(1'b0), .S(reset));
ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b1), .SRTYPE("SYNC")) oddr_vs
	(.Q(vsync_o),   .C(clk_sys), .CE(1'b1), .D1(vs_d[1]), .D2(vs_d[1]), .R(1'b0), .S(reset));

genvar gi;
generate for (gi = 0; gi < 4; gi = gi + 1) begin : vga_bits
	ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) r
		(.Q(rgb_r_o[gi]), .C(clk_ph), .CE(1'b1), .D1(rgb_fall[16+gi]), .D2(rgb_fall[20+gi]), .R(rst_fall), .S(1'b0));
	ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) g
		(.Q(rgb_g_o[gi]), .C(clk_ph), .CE(1'b1), .D1(rgb_fall[ 8+gi]), .D2(rgb_fall[12+gi]), .R(rst_fall), .S(1'b0));
	ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) b
		(.Q(rgb_b_o[gi]), .C(clk_ph), .CE(1'b1), .D1(rgb_fall[ 0+gi]), .D2(rgb_fall[ 4+gi]), .R(rst_fall), .S(1'b0));
end endgenerate

// ------------------------------------------------------------------ HDMI (video + audio)
wire [10:0] pt_htot, pt_hact;
wire  [9:0] pt_vtot, pt_vact;
hdmi_mode hdmi_mode
(
	.clk    (clk_sys),
	.vs     (hdmi_vs),
	.de     (hdmi_de),
	.bypass (hdmi_bypass),
	.lace_en(video_cfg[11] & ~video_cfg[10]),   // menu: HDMI timing interlaced
	.ex_en  (video_cfg[14] & ~video_cfg[11] & ~video_cfg[10]),   // menu: HDMI timing exact
	.sys_ntsc(sys_ntsc),
	.ex     (pix_ex),
	.lace   (pix_lace),
	.ntsc   (pix_ntsc),
	.pt     (pix_pt),
	.hold   (hdmi_hold),
	.pt_htot(pt_htot),
	.pt_vtot(pt_vtot),
	.pt_hact(pt_hact),
	.pt_vact(pt_vact),
	.dbg_clr    (hdmi_dbg_clr),
	.dbg_changes(hdmi_dbg[31:24]),
	.dbg_hlen   (hdmi_dbg_hlen),
	.dbg_lines  (hdmi_dbg_lines),
	.dbg_width  (hdmi_dbg_width)
);
// HDMI restarts that hdmi_mode does not count: the clock change-over and
// any loss of lock of the HDMI clocks
reg  [1:0] lk_s = 0;
reg        ns_d = 0;
reg  [6:0] dbg_rs = 0;
always @(posedge clk_sys) begin
	lk_s <= {lk_s[0], locked_hdmi};
	ns_d <= sys_ntsc;
	if (hdmi_dbg_clr) dbg_rs <= 0;
	else if (((ns_d ^ sys_ntsc) || (lk_s[1] & ~lk_s[0])) && ~&dbg_rs) dbg_rs <= dbg_rs + 1'd1;
end
assign hdmi_dbg[23:16] = {1'b0, dbg_rs};
reg  [1:0] xl_s = 0;
always @(posedge clk_sys) xl_s <= {xl_s[0], ex_lock};
assign hdmi_dbg_f = {sys_ntsc, hdmi_dbg_lines, hdmi_dbg_width, 7'd0, xl_s[1], pix_ex};   // [2] exact timing in step, [1:0] its kind
assign hdmi_dbg[15:0] = {pix_pt, pix_ntsc, hdmi_bypass, hdmi_hold, pix_lace, hdmi_dbg_hlen};

hdmi_576p hdmi
(
	.clk_sys (clk_sys),
	.rgb_in  (hdmi_rgb),
	.de_in   (hdmi_de),
	.vs_in   (hdmi_vs),
	.pcm_l   (pcm_l),
	.pcm_r   (pcm_r),
	.pcm_ce  (pcm_ce),
	.dvi_mode(misc[2]),
	.nomute  (video_cfg[12]),      // config file: hdmimute=0
	.avi_std (video_cfg[13]),      // config file: hdmiinfo=1
	.classic (video_cfg[10]),      // menu: HDMI timing Classic (0.12.56 and before)
	.ex      (pix_ex),
	.ps_rate (ps_rate),
	.ps_tgl  (ps_tgl),
	.ex_lock (ex_lock),
	.fit     (video_cfg[2]),
	.crop    (video_cfg[8:3]),
	.clk_pix (clk_pix),
	.clk_x5  (clk_pix5),
	.ntsc    (pix_ntsc),
	.pt      (pix_pt),
	.lace    (pix_lace),
	.sys_ntsc(sys_ntsc),
	.pt_htot (pt_htot),
	.pt_vtot (pt_vtot),
	.pt_hact (pt_hact),
	.pt_vact (pt_vact),
	.rst     (~locked_hdmi | hdmi_hold),   // picture stays up through core resets
	.tmds_p  (hdmi_p_o),
	.tmds_n  (hdmi_n_o)
);

// ------------------------------------------------------------------ reboot to the Next core
// Firmware sets misc[7] (long press of the Next reset button); ICAPE2 IPROG
// reloads the FPGA from flash address 0, the Next's boot core.
reg  [3:0] ip_step = 0;
reg [31:0] icap_d;
reg        icap_cs_n = 1;

always @(posedge clk_sys) begin
	icap_cs_n <= 1;
	if (misc[7] && ip_step != 4'd9) begin
		ip_step   <= ip_step + 4'd1;
		icap_cs_n <= (ip_step > 4'd7);
		case (ip_step)
			0: icap_d <= 32'hFFFFFFFF;   // dummy
			1: icap_d <= 32'hAA995566;   // sync
			2: icap_d <= 32'h20000000;   // nop
			3: icap_d <= 32'h30020001;   // write WBSTAR
			4: icap_d <= 32'h00000000;   // address 0
			5: icap_d <= 32'h30008001;   // write CMD
			6: icap_d <= 32'h0000000F;   // IPROG
			7: icap_d <= 32'h20000000;   // nop
			default: ;
		endcase
	end
end

// ICAPE2 expects each byte bit-reversed
function [31:0] bitswap(input [31:0] v);
	integer i;
	for (i = 0; i < 8; i = i + 1) begin
		bitswap[ 0+i] = v[ 7-i];
		bitswap[ 8+i] = v[15-i];
		bitswap[16+i] = v[23-i];
		bitswap[24+i] = v[31-i];
	end
endfunction

ICAPE2 #(.ICAP_WIDTH("X32")) icap
(
	.CLK  (clk_sys),
	.CSIB (icap_cs_n),
	.RDWRB(1'b0),
	.I    (bitswap(icap_d)),
	.O    ()
);

endmodule
