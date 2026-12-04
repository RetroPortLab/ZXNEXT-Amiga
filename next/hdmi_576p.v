// AmigaNext HDMI output as standard 720x576p 50 Hz (CEA-861 VIC 17,
// 27 MHz pixel clock), the mode the Next's own core uses and every TV accepts,
// or 720x480p 59.4 Hz for NTSC Amiga screens (see the output timing below).
//
// The line-doubled Amiga picture (28.375 MHz, 908 clocks per line) and
// 576p (27 MHz, 864 clocks per line) have exactly the same line period,
// 32 us, and both clocks come from the 50 MHz oscillator.  So no frame
// buffer is needed: each Amiga line is written into a 4-line buffer and read
// out 2 lines later in the 27 MHz domain.  The output's vertical counter is
// re-aligned to the Amiga frame once per frame (the Amiga frame may be 624
// lines; the output then repeats or skips the label of one blank line, never
// shortening a line).  The central 720 of the 754 visible Amiga pixels are
// shown.
//
// The TMDS encoder/packetiser is hdmi_tx (audio, infoframes); the
// serialiser is the Next core's own scheme: a 5x pixel clock shifting two
// bits per clock into ODDRs.
//
// GPL-3.0

module hdmi_576p
(
	// Amiga video (clk_sys)
	input         clk_sys,
	input  [23:0] rgb_in,
	input         de_in,
	input         vs_in,        // active high
	input  [15:0] pcm_l,
	input  [15:0] pcm_r,
	input         pcm_ce,
	input         dvi_mode,
	input         fit,          // squeeze all 754 Amiga pixels into 720 (nearest)
	input   [5:0] crop,         // otherwise: first Amiga pixel shown (17 = centred)

	// HDMI clocks
	input         clk_pix,      // 27 MHz
	input         clk_x5,       // 135 MHz
	input         rst,          // async, held until the PLL locks

	output  [3:0] tmds_p,       // [3] clock, [2] red, [1] green, [0] blue
	output  [3:0] tmds_n
);


// ------------------------------------------------------------------ input side
reg  [10:0] xin = 0;
reg   [1:0] lin = 0;
reg   [9:0] lines = 0, lines_frame = 10'd574;
reg         de_d = 0, vs_d = 0, new_frame = 0, sync_t = 0;
reg  [23:0] buf_mem [0:4095];
// write address: the whole line when fitting, else from the crop point
reg         fit_s = 0;
reg   [5:0] crop_s = 6'd17;
always @(posedge clk_sys) begin fit_s <= fit; crop_s <= (crop > 6'd34) ? 6'd34 : crop; end
wire [10:0] xw = fit_s ? xin : xin - {5'd0, crop_s};
reg         wr_d = 0;
reg   [9:0] wa_d = 0;
reg  [23:0] rgb_d = 0;
wire        xwr = fit_s ? (xin < 11'd1024) : (xin >= {5'd0, crop_s} && xin < {5'd0, crop_s} + 11'd720);
always @(posedge clk_sys) begin
	de_d <= de_in;
	vs_d <= vs_in;
	if (vs_in & ~vs_d) new_frame <= 1;
	xin <= de_in ? xin + 1'd1 : 11'd0;
	if (de_in & ~de_d) begin
		if (new_frame) begin
			new_frame   <= 0;
			lin         <= 0;
			lines_frame <= lines;
			lines       <= 1;
			sync_t      <= ~sync_t;
		end
		else begin
			lin   <= lin + 1'd1;
			lines <= lines + 1'd1;
		end
	end
	// written a clock later, once lin has moved on to this line (its first
	// pixel arrives on the same clock as the line change)
	wr_d  <= de_in && xwr;
	wa_d  <= xw[9:0];
	rgb_d <= rgb_in;
	if (wr_d) buf_mem[{lin, wa_d}] <= rgb_d;
end

// ------------------------------------------------------------------ output timing (clk_pix)
// Two output modes, picked by the measured length of the Amiga frame:
//   PAL  (624-626 doubled lines, 50 Hz): 720x576p, 864 clocks per line.
//   NTSC (524-526 doubled lines, 60 Hz): 720x480p, 525 lines; a doubled
//        NTSC line is 910 clk_sys = 865.9 clk_pix, so lines are 866 clocks
//        with every tenth or so one clock shorter (average 865.9).
// The output is re-aligned to the Amiga frame only when the frame matches
// the current mode; a frame of any other length (a programmable-beam mode,
// a mode change in progress) leaves the output free-running, so a frame is
// never cut short and the monitor always gets its vsync.  The mode only
// changes after two frames of the other standard in a row.
localparam H_ACT = 10'd720;
localparam LOCKH = 10'd4;
localparam [19:0] PAL_MIN  = 20'd520000, PAL_MAX  = 20'd560000;   // 624 x 864 = 539136
localparam [19:0] NTSC_MIN = 20'd435000, NTSC_MAX = 20'd475000;   // 524 x 865.9 = 453743

reg         m480 = 0;                       // 0: 576p, 1: 480p
wire  [9:0] H_SS  = m480 ? 10'd736 : 10'd732;
wire  [9:0] H_SE  = m480 ? 10'd798 : 10'd796;
wire  [9:0] V_ACT = m480 ? 10'd480 : 10'd576;
wire  [9:0] V_SS  = m480 ? 10'd489 : 10'd581;
wire  [9:0] V_SE  = m480 ? 10'd495 : 10'd586;
wire  [9:0] V_TOT = m480 ? 10'd525 : 10'd625;
wire  [9:0] LOCKV = V_TOT - 10'd2;          // input line 0 starts here: output line 0 is 2 lines later

reg [9:0] h = 0, v = 0;
reg [9:0] frac = 0;                         // 480p: 97 thousandths of a clock short per line
wire      short_line = m480 && ({1'b0, frac} + 11'd97 >= 11'd1000);
wire [9:0] H_TOT = m480 ? (short_line ? 10'd865 : 10'd866) : 10'd864;
reg [2:0] sync_s = 0;
reg [9:0] lines_out = 10'd574;
reg [19:0] fp = 0;                          // clk_pix since the last Amiga frame start
reg [1:0] cls_prev = 2'd3;
reg [1:0] cls;
always @* begin
	if (fp >= PAL_MIN && fp <= PAL_MAX)        cls = 2'd0;
	else if (fp >= NTSC_MIN && fp <= NTSC_MAX) cls = 2'd1;
	else                                       cls = 2'd2;
end
wire frame_t = sync_s[2] ^ sync_s[1];

always @(posedge clk_pix) begin
	sync_s <= {sync_s[1:0], sync_t};
	if (fp != 20'hFFFFF) fp <= fp + 1'd1;

	if (h == H_TOT - 1'd1) begin
		h <= 0;
		v <= (v >= V_TOT - 1'd1) ? 10'd0 : v + 1'd1;
		if (m480) frac <= short_line ? frac + 10'd97 - 10'd1000 : frac + 10'd97;
	end
	else h <= h + 1'd1;

	if (frame_t) begin
		fp       <= 0;
		cls_prev <= cls;
		lines_out <= lines_frame;           // quasi-static, settled for a frame
		if (cls != 2'd2 && cls[0] == m480) begin
			// a frame of the current mode: lock to it
			v <= LOCKV;
			if (h > LOCKH + 10'd2 || h + 10'd2 < LOCKH) h <= LOCKH + 1'd1;
		end
		else if (cls != 2'd2 && cls == cls_prev) begin
			// second frame in a row of the other standard: change mode
			m480 <= cls[0];
			frac <= 0;
			v    <= cls[0] ? 10'd523 : 10'd623;
			h    <= LOCKH + 1'd1;
		end
	end
end

// read the line buffer one clock ahead; fitting reads pixel h * 754 / 720
// (h * 1072 / 1024: 0..753 over the 720 output pixels)
reg         fit_p = 0;
always @(posedge clk_pix) fit_p <= fit;
wire [20:0] hmul = h * 11'd1072;
wire  [9:0] hr = fit_p ? hmul[19:10] : h;
reg  [23:0] pix;
reg         de_o = 0, hs_o = 0, vs_o = 0, show = 0;
wire        act = (h < H_ACT) && (v < V_ACT);
always @(posedge clk_pix) begin
	pix  <= buf_mem[{v[1:0], hr}];
	show <= act && (v < lines_out);
	de_o <= act;
	hs_o <= (h >= H_SS) && (h < H_SE);
	vs_o <= (v >= V_SS) && (v < V_SE);
end
wire [23:0] rgb_o = show ? pix : 24'd0;

// ------------------------------------------------------------------ audio into clk_pix
reg        smp_t = 0;
reg [31:0] smp;
always @(posedge clk_sys) if (pcm_ce) begin smp <= {pcm_l, pcm_r}; smp_t <= ~smp_t; end

reg  [2:0] smp_s = 0;
reg [31:0] smp_pix;
always @(posedge clk_pix) begin
	smp_s <= {smp_s[1:0], smp_t};
	if (smp_s[2] ^ smp_s[1]) smp_pix <= smp;   // stable for many clk_pix cycles
end

// 48 kHz sample enable from 27 MHz (27000000 / 48000 = 562.5)
reg [10:0] acc = 0;
reg        audio_ce = 0;
always @(posedge clk_pix) begin
	audio_ce <= 0;
	if (acc >= 11'd1125 - 11'd2) begin acc <= acc + 11'd2 - 11'd1125; audio_ce <= 1; end
	else acc <= acc + 11'd2;
end

// ------------------------------------------------------------------ TMDS
reg [3:0] rst_pix = 4'hF;
always @(posedge clk_pix or posedge rst)
	if (rst) rst_pix <= 4'hF;
	else     rst_pix <= {rst_pix[2:0], 1'b0};

wire [9:0] tmds0, tmds1, tmds2;
hdmi_tx #(.VIDEO_RATE(27.0E6), .VIDEO_RATE_HZ(27000000), .AUDIO_RATE(48000), .VIC(17), .VIC_ALT(2)) tx
(
	.clk     (clk_pix),
	.reset   (rst_pix[3]),
	.rgb     (rgb_o),
	.de      (de_o),
	.hs      (~hs_o),          // 576p syncs are negative: the wire level is low in the pulse
	.vs      (~vs_o),
	.audio_ce(audio_ce),
	.audio_l (smp_pix[31:16]),
	.audio_r (smp_pix[15:0]),
	.dvi_mode(dvi_mode),
	.vic_alt (m480),           // 480p: VIC 2, 720x480p 4:3, so screens keep the 4:3 shape
	.tmds0   (tmds0),
	.tmds1   (tmds1),
	.tmds2   (tmds2)
);

// serialiser, as hdmi_out_xilinx_a7.vhd in the Next core
reg [2:0] mod5 = 0;
reg [9:0] sh_r = 0, sh_g = 0, sh_b = 0, sh_c = 0;
always @(posedge clk_x5) begin
	if (mod5[2]) begin
		mod5 <= 0;
		sh_r <= tmds2;
		sh_g <= tmds1;
		sh_b <= tmds0;
		sh_c <= 10'b0000011111;
	end
	else begin
		mod5 <= mod5 + 1'd1;
		sh_r <= {2'b00, sh_r[9:2]};
		sh_g <= {2'b00, sh_g[9:2]};
		sh_b <= {2'b00, sh_b[9:2]};
		sh_c <= {2'b00, sh_c[9:2]};
	end
end

wire [1:0] bits [0:3];
assign bits[0] = sh_b[1:0];
assign bits[1] = sh_g[1:0];
assign bits[2] = sh_r[1:0];
assign bits[3] = sh_c[1:0];

genvar i;
generate for (i = 0; i < 4; i = i + 1) begin : ser
	wire q;
	ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("ASYNC")) oddr
		(.Q(q), .C(clk_x5), .CE(1'b1), .D1(bits[i][0]), .D2(bits[i][1]), .R(1'b0), .S(1'b0));
	OBUFDS #(.IOSTANDARD("TMDS_33")) obuf (.I(q), .O(tmds_p[i]), .OB(tmds_n[i]));
end endgenerate

endmodule
