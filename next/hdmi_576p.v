// AmigaNext HDMI output as standard 720x576p 50 Hz (CEA-861 VIC 17,
// 27 MHz pixel clock), the mode the Next's own core uses and every TV accepts,
// or 720x480p 59.4 Hz for NTSC Amiga screens (see the output timing below),
// or the Amiga's own timing for screen modes with 27-31 kHz lines.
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
	input         ntsc,         // from hdmi_mode: 480p, and clk_pix is the NTSC clock
	input         pt,           // from hdmi_mode: the Amiga's own timing, and clk_pix = clk_sys in frequency
	input         sys_ntsc,     // clk_sys is the NTSC clock (28.625 MHz), so are the clocks that follow it
	input  [10:0] pt_htot,      // that timing (constant while pt is in use): clocks per line,
	input   [9:0] pt_vtot,      // lines per frame,
	input  [10:0] pt_hact,      // picture width
	input   [9:0] pt_vact,      // and height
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
// own timing: the whole line, from its first pixel, as when fitting
always @(posedge clk_sys) begin fit_s <= fit | pt; crop_s <= (crop > 6'd34) ? 6'd34 : crop; end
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
// Two output modes, chosen by hdmi_mode from the length of the Amiga frame.
// It also switches clk_pix, so that in both modes one output line lasts
// exactly as long as one doubled Amiga line, with standard line lengths:
//   PAL  (ntsc = 0): 720x576p, 864 clocks per line at 27 MHz
//   NTSC (ntsc = 1): 720x480p, 858 clocks per line at 26.7536 MHz
//   own  (pt = 1):   the Amiga's line and frame as hdmi_mode measured them,
//                    at a clock equal to clk_sys in frequency (from its own
//                    PLL, so the line buffer is crossed as in the other modes)
// In 576p and 480p the output is re-aligned to the Amiga frame only when the
// frame matches the mode; a frame of any other length (a mode change in
// progress, or a program that stretches one frame) leaves the output
// free-running, so a frame is never cut short and the monitor always gets its
// vsync.  When the next good frame finds the output more than two lines out
// of step, it is not snapped back (that would make one very short or long
// frame, and some monitors drop the signal on it): instead each output frame
// is made up to 2 lines longer (repeating its last blank line) or shorter
// (skipping back porch lines) until it is in step again, with the picture
// black meanwhile.  2 lines is as much as a normal PAL screen already varies
// (623-625); some monitors re-sync (a 1-2 s drop) on frames 16 lines long.
// Likewise across a line: when a program moves the Amiga's beam, its lines
// start at another point of ours, and snapping our line back would make one
// line hundreds of clocks short or long; instead each line is made up to
// 2 clocks shorter or longer until the line start is in step, picture black.
localparam LOCKH = 11'd4;
localparam [4:0] ADJ_MAX = 5'd2;            // lines a catch-up may add to or take from one output frame
localparam [10:0] HSTEP = 11'd2;            // clocks a catch-up may add to or take from one output line
localparam [19:0] PAL_MIN  = 20'd520000, PAL_MAX  = 20'd560000;   // 624 x 864 = 539136
localparam [19:0] NTSC_MIN = 20'd435000, NTSC_MAX = 20'd465000;   // 524 x 858 = 449592

reg   [1:0] ntsc_s = 0;
reg   [1:0] pt_ss = 0;
reg         m480 = 0;                       // 0: 576p, 1: 480p (changes only while in reset)
reg   [1:0] sn_s = 0;
reg         mns = 0;                        // clk_sys is the NTSC clock (likewise)
reg         mpt = 0;                        // the Amiga's own timing (changes only while in reset)
always @(posedge clk_pix) begin
	ntsc_s <= {ntsc_s[0], ntsc}; m480 <= ntsc_s[1];
	sn_s <= {sn_s[0], sys_ntsc}; mns <= sn_s[1];
	pt_ss  <= {pt_ss[0], pt};    mpt  <= pt_ss[1];
end
// own timing: sync 16 clocks after the picture, vertical sync a quarter of the way into the blanking
wire  [9:0] pt_vfp = {2'b00, pt_vtot[9:2]} - {2'b00, pt_vact[9:2]};
wire [10:0] H_ACT = mpt ? pt_hact          : 11'd720;
wire [10:0] H_SS  = mpt ? pt_hact + 11'd16 : m480 ? 11'd736 : 11'd732;
wire [10:0] H_SE  = mpt ? pt_hact + 11'd56 : m480 ? 11'd798 : 11'd796;
wire [10:0] H_TOT = mpt ? pt_htot          : m480 ? 11'd858 : 11'd864;
wire  [9:0] V_ACT = mpt ? pt_vact          : m480 ? 10'd480 : 10'd576;
wire  [9:0] V_SS  = mpt ? pt_vact + pt_vfp + 10'd1 : m480 ? 10'd489 : 10'd581;
wire  [9:0] V_SE  = mpt ? pt_vact + pt_vfp + 10'd4 : m480 ? 10'd495 : 10'd586;
wire  [9:0] V_TOT = mpt ? pt_vtot          : m480 ? 10'd525 : 10'd625;
wire  [9:0] LOCKV = V_TOT - 10'd2;          // input line 0 starts here: output line 0 is 2 lines later

reg [10:0] h = 0;
reg  [9:0] v = 0;
reg [2:0] sync_s = 0;
reg [9:0] lines_out = 10'd574;
reg [19:0] fp = 0;                          // clk_pix since the last Amiga frame start
reg  [9:0] rep_n = 0, skp_n = 0;            // lines still to repeat / skip to get back in step
reg  [4:0] adj_n = 0;                       // lines repeated or skipped in this output frame
reg        inst = 1;                        // in step with the Amiga: the picture is shown
reg        locked1 = 0;                     // locked since HDMI started (the first lock snaps: no monitor has locked yet)

reg [3:0] rst_pix = 4'hF;
always @(posedge clk_pix or posedge rst)
	if (rst) rst_pix <= 4'hF;
	else     rst_pix <= {rst_pix[2:0], 1'b0};

wire [9:0] dv = (LOCKV >= v) ? LOCKV - v : LOCKV + V_TOT - v;   // lines the output is behind
reg  [10:0] hs_n = 0, hl_n = 0;             // clocks still to take from / add to lines
wire [10:0] dh = (LOCKH + 11'd1 >= h) ? LOCKH + 11'd1 - h : LOCKH + 11'd1 + H_TOT - h;   // clocks the output is behind
wire [10:0] hsh = (hs_n >= HSTEP) ? HSTEP : hs_n;
wire [10:0] hlg = (hl_n >= HSTEP) ? HSTEP : hl_n;
wire      frame_ok = mpt | (m480 ? (fp >= NTSC_MIN && fp <= NTSC_MAX) : (fp >= PAL_MIN && fp <= PAL_MAX));
wire frame_t = sync_s[2] ^ sync_s[1];

always @(posedge clk_pix) begin
	sync_s <= {sync_s[1:0], sync_t};
	if (rst_pix[3]) locked1 <= 0;
	if (fp != 20'hFFFFF) fp <= fp + 1'd1;

	if (h + hsh >= H_TOT - 1'd1 + hlg) begin
		h <= 0;
		hs_n <= hs_n - hsh; hl_n <= hl_n - hlg;
		if (v >= V_TOT - 1'd1) begin
			if (rep_n != 0 && adj_n != ADJ_MAX) begin rep_n <= rep_n - 1'd1; adj_n <= adj_n + 1'd1; end   // the last blank line again
			else begin v <= 10'd0; adj_n <= 0; end
		end
		else if (skp_n != 0 && adj_n != ADJ_MAX && v >= V_SE + 10'd2 && v + 10'd3 < V_TOT) begin
			v <= v + 10'd2; skp_n <= skp_n - 1'd1; adj_n <= adj_n + 1'd1;                          // one back porch line less
		end
		else v <= v + 1'd1;
	end
	else h <= h + 1'd1;

	if (frame_t) begin
		fp        <= 0;
		lines_out <= lines_frame;           // quasi-static, settled for a frame
		if (frame_ok) begin
			if (locked1 && !mpt && dh > 11'd3 && dh + 11'd1 < H_TOT) begin
				// lines out of step: bring the line start back a little each line
				inst <= 0;
				if (dh <= {1'b0, H_TOT[10:1]}) begin hs_n <= dh; hl_n <= 0; end
				else begin hl_n <= H_TOT - dh; hs_n <= 0; end
			end
			else if (mpt || !locked1 || dv <= 10'd2 || dv + 10'd2 >= V_TOT) begin
				// a frame of the current mode, and nearly in step: lock to it
				v <= LOCKV;
				if (h > LOCKH + 11'd2 || h + 11'd2 < LOCKH) h <= LOCKH + 1'd1;
				rep_n <= 0; skp_n <= 0; hs_n <= 0; hl_n <= 0; inst <= 1; locked1 <= 1;
			end
			else begin
				// out of step: catch up a little each frame
				inst <= 0;
				if (dv <= {1'b0, V_TOT[9:1]}) begin skp_n <= dv; rep_n <= 0; end
				else begin rep_n <= V_TOT - dv; skp_n <= 0; end
			end
		end
	end
end

// read the line buffer one clock ahead; fitting reads pixel h * 754 / 720
// (h * 1072 / 1024: 0..753 over the 720 output pixels)
reg         fit_p = 0;
always @(posedge clk_pix) fit_p <= fit;
wire [20:0] hmul = h[9:0] * 11'd1072;
wire  [9:0] hr = (fit_p & ~mpt) ? hmul[19:10] : h[9:0];
reg  [23:0] pix;
reg         de_o = 0, hs_o = 0, vs_o = 0, show = 0;
wire        act = (h < H_ACT) && (v < V_ACT);
always @(posedge clk_pix) begin
	pix  <= buf_mem[{v[1:0], hr}];
	show <= act && (mpt || (inst && v < lines_out));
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
// PAL: 27 MHz / 48 kHz = 1125/2.  NTSC: 26.7536 MHz / 48 kHz = 62425/112,
// from the NTSC clock 26.98929 MHz / 48 kHz = 62975/112.
// Own timing: 28.375 MHz / 48 kHz = 28375/48 (NTSC clock: 28625/48).
reg [16:0] acc = 0;
wire [16:0] a_step = mpt ? 17'd48 : m480 ? 17'd112 : 17'd2;
wire [16:0] a_mod  = mpt ? (mns ? 17'd28625 : 17'd28375) : m480 ? (mns ? 17'd62975 : 17'd62425) : 17'd1125;
reg        audio_ce = 0;
always @(posedge clk_pix) begin
	audio_ce <= 0;
	if (acc + a_step >= a_mod) begin acc <= acc + a_step - a_mod; audio_ce <= 1; end
	else acc <= acc + a_step;
end

// ------------------------------------------------------------------ TMDS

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
	.vic_none(mpt),            // own timing: not a CEA mode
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
