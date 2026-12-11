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
	input         nomute,       // config: no 2.5 s of silence after a restart
	input         avi_std,      // config: the picture described as the Next's own core does
	input         ntsc,         // from hdmi_mode: 480p, and clk_pix is the NTSC clock
	input         pt,           // from hdmi_mode: the Amiga's own timing, and clk_pix = clk_sys in frequency
	input         lace,         // from hdmi_mode (with ntsc): 576i / 480i for an interlaced screen
	input         sys_ntsc,     // clk_sys is the NTSC clock (28.625 MHz), so are the clocks that follow it
	input  [10:0] pt_htot,      // that timing (constant while pt is in use): clocks per line,
	input   [9:0] pt_vtot,      // lines per frame,
	input  [10:0] pt_hact,      // picture width
	input   [9:0] pt_vact,      // and height
	input         classic,      // 576p/480p re-aligned to every Amiga frame (0.12.56 and before)
	input   [1:0] ex,           // from hdmi_mode: exact timing (1 interlaced screen, 2 long frames only)
	output [16:0] ps_rate,      // exact timing: phase steps for the pixel clock (clocks.v), signed
	output reg    ps_tgl = 0,   // changes after ps_rate has
	output        ex_lock,      // exact timing: in step with the Amiga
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
// progress) leaves the output free-running, so a frame is never cut short
// and the monitor always gets its vsync.
localparam LOCKH = 11'd4;
localparam [19:0] PAL_MIN  = 20'd520000, PAL_MAX  = 20'd560000;   // 624 x 864 = 539136
localparam [19:0] NTSC_MIN = 20'd435000, NTSC_MAX = 20'd465000;   // 524 x 858 = 449592

reg   [1:0] ntsc_s = 0;
reg   [1:0] pt_ss = 0;
reg         m480 = 0;                       // 0: 576p, 1: 480p (changes only while in reset)
reg   [1:0] sn_s = 0;
reg         mns = 0;                        // clk_sys is the NTSC clock (likewise)
reg         mpt = 0;                        // the Amiga's own timing (changes only while in reset)
reg   [1:0] lc_s = 0;
reg         mi = 0;                         // 576i / 480i (likewise)
reg   [1:0] ex_s0 = 0, ex_s1 = 0, mx = 0;   // exact timing (likewise)
always @(posedge clk_pix) begin
	lc_s   <= {lc_s[0], lace & ~pt};    mi   <= lc_s[1];
	ntsc_s <= {ntsc_s[0], ntsc}; m480 <= ntsc_s[1];
	sn_s <= {sn_s[0], sys_ntsc}; mns <= sn_s[1];
	pt_ss  <= {pt_ss[0], pt};    mpt  <= pt_ss[1];
	ex_s0  <= ex; ex_s1 <= ex_s0; mx <= ex_s1;
end
// own timing: sync 16 clocks after the picture, vertical sync a quarter of the way into the blanking
wire  [9:0] pt_vfp = {2'b00, pt_vtot[9:2]} - {2'b00, pt_vact[9:2]};
// 576i / 480i (CEA 21 / 6, 1440 x 576i / 480i): each Amiga line once, every
// pixel twice, a field as long as the Amiga's (312 or 313, 262 or 263 lines:
// these are the standard's own), so the timing matches without any change.
// Vertical sync before a short (lower) field starts half a line late, as the
// standard has it.
wire [10:0] H_ACT = mpt ? pt_hact          : mi ? 11'd1440 : 11'd720;
wire [10:0] H_SS  = mpt ? pt_hact + 11'd16 : mi ? (m480 ? 11'd1478 : 11'd1464) : m480 ? 11'd736 : 11'd732;
wire [10:0] H_SE  = mpt ? pt_hact + 11'd56 : mi ? (m480 ? 11'd1602 : 11'd1590) : m480 ? 11'd798 : 11'd796;
wire [10:0] H_TOT = mpt ? pt_htot          : mi ? (m480 ? 11'd1716 : 11'd1728) : m480 ? 11'd858 : 11'd864;   // 480i: an Amiga line is 1716.12 clocks
wire  [9:0] V_ACT = mpt ? pt_vact          : mi ? (m480 ? 10'd240 : 10'd288) : m480 ? 10'd480 : 10'd576;
wire  [9:0] V_SS  = mpt ? pt_vact + pt_vfp + 10'd1 : mi ? (m480 ? 10'd244 : 10'd290) : m480 ? 10'd489 : 10'd581;
wire  [9:0] V_SE  = mpt ? pt_vact + pt_vfp + 10'd4 : mi ? (m480 ? 10'd247 : 10'd293) : m480 ? 10'd495 : 10'd586;
wire  [9:0] V_TOT = mpt ? pt_vtot          : mi ? (m480 ? 10'd263 : 10'd313) : m480 ? 10'd525 : 10'd625;
// input line 0 starts here: output line 0 is 2 doubled lines later (in 576i /
// 480i one line later: the line before it is line -1)
wire  [9:0] LOCKV = mi ? 10'h3FF : V_TOT - 10'd2;
wire [10:0] H_HALF = m480 ? 11'd620 : 11'd600;       // H_SS less half a line, for the late vertical sync

// Standard timing (classic = 0): every 576p frame has exactly 625 lines and
// every 480p frame 525, as the standard says; some TVs check this.  An
// Amiga frame is 624 or 524 doubled lines (626 or 526 for the long field of
// an interlaced screen), so the output frame is made as long as the Amiga
// frame by making its lines up to 4 clocks shorter or longer than 864 or
// 858, in the blanking after the sync (hdmi_tx is told each line's length).
// The next Amiga frame is taken to be as long as the one two frames back
// (the same field of an interlaced screen), corrected by half the distance
// between the output's reference point and the Amiga frame start; the
// difference from 625 or 525 standard lines is spread over the lines by a
// running remainder.  When the two are more than about a line apart, the
// output re-aligns at the end of the line going out (no line or data island
// is cut short) and the following frames take up what is left.
//
// Classic timing (classic = 1): the vertical counter is set at every Amiga
// frame start, so a frame has as many lines as the Amiga frame.
//
// Exact timing (mx != 0, with the standard timing): the lines keep their
// standard length too.  The output is set to the Amiga frame once (the first
// frame of the mode) and then runs free; the pixel clock is kept in step
// instead, by stepping its phase at a steady rate (clocks.v).  All the
// clocks come from one oscillator, so the rate each exact clock needs is a
// known figure; to it is added a part of where the Amiga frame started
// against the output's reference point, summed over two frames (the two
// fields of an interlaced screen start half a line either side of it, in
// turn), which holds the two in place.  More than a line apart, the output
// is set to the Amiga frame again.
reg [10:0] h = 0;
reg  [9:0] v = 0;
reg [2:0] sync_s = 0;
reg [9:0] lines_out = 10'd574;
reg [19:0] fp = 0;                          // clk_pix since the last Amiga frame start
wire      frame_ok = mpt | (m480 ? (fp >= NTSC_MIN && fp <= NTSC_MAX) : (fp >= PAL_MIN && fp <= PAL_MAX));
wire frame_t = sync_s[2] ^ sync_s[1];

reg         half = 0;                       // the vertical sync of this field starts half a line late
reg         bot = 0;                        // 576p / 480p: this is the lower field of an interlaced screen
wire        long_last = fp > (m480 ? 20'd450450 : 20'd540000);   // the field just ended was a long one
reg   [1:0] cl_s = 0;
reg         std = 0;                        // standard timing in use (576p and 480p)
always @(posedge clk_pix) begin cl_s <= {cl_s[0], classic}; std <= ~cl_s[1] & ~mpt & ~mi; end
wire        exa = std && (mx != 2'd0);      // exact timing in use
reg         xlk = 0;                        // exact: the output has been set to the Amiga frame
reg         xgo = 0;                        // exact: two frames measured since the output was set
reg   [1:0] xr = 2'b11;                     // HDMI was in reset (a mode change): start again
always @(posedge clk_pix or posedge rst)
	if (rst) xr <= 2'b11;
	else     xr <= {xr[0], 1'b0};
reg  signed [16:0] rate = 0;                // exact: phase steps (+ slower), 65536 = the most
reg  signed [12:0] err_l = 0;               // the frame before's distance from the reference point
// the rate each exact clock needs (clocks.v), (1 - wanted / made) x 56 x VCO /
// clk_114 x 16 x 65536: 480p interlaced 31.5 clocks a frame slower, 576p
// long frames 12.4 faster, 480p long frames 45 slower; 576p interlaced has
// the exact clock (and no steps: ps_step sends none for it)
wire signed [16:0] rate0 = (mx == 2'd2) ? (m480 ? 17'sd34488 : -17'sd8006) : 17'sd24251;

// the last frame's length less the standard 625 or 525 lines (a frame of the
// current mode is within 20000 clocks of it), kept to +-2047: at most 4 clocks a line
wire [15:0] nom  = m480 ? 16'd57234 : 16'd15712;     // 525 x 858 = 450450, 625 x 864 = 540000, mod 65536
wire [15:0] d16  = fp[15:0] - nom;
function signed [13:0] sat12(input [15:0] x);               // to -2047 .. 2047
	sat12 = (x[15:11] == 5'b00000 || x[15:11] == 5'b11111) ? {{3{x[15]}}, x[10:0]} : x[15] ? -14'sd2047 : 14'sd2047;
endfunction
wire signed [13:0] b_now = sat12(d16);
reg  signed [13:0] b_last = 0, b_prev = 0;               // the last frame, and the one before
reg                bl_ok = 0, bp_ok = 0;

reg  signed [13:0] delta = 0;               // clocks to add to the standard lines of a frame
reg         rl_pend = 0;                    // re-align at the end of this line
reg  signed  [4:0] extra = 0;               // clocks added to this line (-4 .. 4; 576i / 480i and classic 480p -15 .. 15)
reg  signed  [4:0] mi_adj = 0;              // 576i / 480i: clocks to add to the next line
wire        [10:0] hd_adj = h - LOCKH - 11'd1;
// delta spread over the lines: step = delta x 1024 / lines (x 105/64 or 125/64,
// 0.14% over, which the correction takes up), added each line to a 10-bit fraction
wire signed  [7:0] kk = m480 ? 8'sd125 : 8'sd105;
(* use_dsp = "yes" *) reg signed [21:0] stepm = 0;
wire signed [15:0] step = stepm[21:6];
reg   [9:0] frac = 0;
wire signed [15:0] fsum = $signed({6'd0, frac}) + step;
// NTSC, classic and 480i: an Amiga line is 1716.12 clocks, so one clock more
// on every 16th line (classic, 858 a line) or 8th (480i, 1716 a line)
wire        c480 = m480 & ~std & ~mpt;            // classic 480p or 480i
reg         xn = 0;                               // set at the line start: the lock may move v within a line
wire [10:0] h_last = H_TOT - 11'd1 + {{6{extra[4]}}, extra} + {10'd0, xn};

// distance between the output's reference point and the Amiga frame start
wire        refpt = (v == LOCKV) && (h == LOCKH);
reg  [10:0] cnt = 11'h7FF;                 // clocks since the reference point, or while waiting for it, since the frame start
reg         wait_ref = 0;
reg         upd = 0;
reg  signed [12:0] err = 0;
wire signed [13:0] pred  = bp_ok ? b_prev : 14'sd0;
wire signed [15:0] want  = pred + (err >>> 1);
wire signed [13:0] d_n   = sat12(want);
// exact: the rate (a clock of distance is 8 of rate, a 50th of a clock a
// frame; the most, 2046 clocks, keeps it within +-65535)
wire signed [13:0] e_sum = $signed({err[12], err}) + $signed({err_l[12], err_l});
wire signed [16:0] r_lim = rate0 + $signed({e_sum, 3'd0});
wire [10:0] H_MID = m480 ? 11'd429 : 11'd432;        // half a line
assign ps_rate = rate;
assign ex_lock = exa & xlk;

always @(posedge clk_pix) begin
	sync_s <= {sync_s[1:0], sync_t};
	if (fp != 20'hFFFFF) fp <= fp + 1'd1;
	if (~&cnt) cnt <= cnt + 1'd1;
	upd <= 0;

	if (h >= ((std | mi | c480) ? h_last : H_TOT - 1'd1)) begin
		h <= 0;
		xn <= c480 && (mi ? (&v[2:0]) : (&v[3:0]));
		v <= (v >= V_TOT - 1'd1) ? 10'd0 : v + 1'd1;
		if (std && rl_pend && !exa) begin v <= LOCKV + 1'd1; rl_pend <= 0; end
		extra <= exa ? 5'sd0 : std ? {fsum[13], fsum[13:10]} : (mi | c480) ? mi_adj : 5'sd0;
		mi_adj <= 0;
		frac  <= fsum[9:0];
	end
	else h <= h + 1'd1;

	stepm <= delta * kk;

	if (refpt) begin
		cnt <= 0;
		if (wait_ref) begin wait_ref <= 0; err <= -$signed({2'b00, cnt}); upd <= 1; end
	end
	if (wait_ref && cnt[10]) begin
		// more than a line late: re-align
		wait_ref <= 0;
		rl_pend  <= std & ~exa;
		delta    <= pred;
		xlk      <= 0;
	end
	if (upd) begin
		delta <= d_n;
		err_l <= err;
		xgo   <= 1;
		if (exa && xlk && xgo) begin rate <= r_lim; ps_tgl <= ~ps_tgl; end
	end
	if (!exa || xr[1]) xlk <= 0;

	if (frame_t) begin
		fp        <= 0;
		// the field after this one is like the one that just ended: a short one is the lower field
		half      <= mi && !long_last;
		// 576p / 480p: after a long (upper) field comes a short (lower) one, drawn a line lower
		bot       <= std && long_last && (mx != 2'd2);    // exact, long frames only: all alike
		lines_out <= lines_frame;           // quasi-static, settled for a frame
		b_last <= b_now; bl_ok <= frame_ok;
		b_prev <= b_last; bp_ok <= bl_ok;
		wait_ref <= 0;
		if (!std) begin
			rl_pend <= 0;
			delta   <= 0;
			if (frame_ok) begin
				// a frame of the current mode: lock to it
				v <= LOCKV;
				// 576i / 480i: a few clocks either way are taken up by the next
				// line's length (hdmi_tx is told it), not by a jump
				if ((mi | c480) && h <= LOCKH + 11'd16 && h + 11'd14 >= LOCKH) mi_adj <= hd_adj[4:0];
				else if (h > LOCKH + 11'd2 || h + 11'd2 < LOCKH) h <= LOCKH + 1'd1;
			end
		end
		else if (!frame_ok) delta <= 0;     // a frame of another length: run on at the standard length
		else if (exa && !xlk) begin
			// exact: set the output to this frame, once.  An interlaced screen's
			// frames start half a line either side of the reference point: after
			// a long field the Amiga is the later one.
			xlk   <= 1;
			rate  <= rate0;
			ps_tgl <= ~ps_tgl;
			xgo   <= 0;
			v     <= (mx == 2'd1 && !long_last) ? LOCKV - 1'd1 : LOCKV;
			h     <= (mx == 2'd1) ? LOCKH + 11'd1 + H_MID : LOCKH + 11'd1;
		end
		else if (refpt) begin err <= 0; upd <= 1; end                                // on the dot
		else if (!cnt[10]) begin err <= $signed({2'b00, cnt}); upd <= 1; end       // the output is ahead
		else begin wait_ref <= 1; cnt <= 0; end                                  // late, or far off
	end
end

// read the line buffer one clock ahead; fitting reads pixel h * 754 / 720
// (h * 1072 / 1024: 0..753 over the 720 output pixels)
reg         fit_p = 0;
always @(posedge clk_pix) fit_p <= fit;
wire  [9:0] hp = mi ? h[10:1] : h[9:0];              // 576i / 480i: every pixel twice
wire [20:0] hmul = hp * 11'd1072;
wire  [9:0] hr = (fit_p & ~mpt) ? hmul[19:10] : hp;
// 576p / 480p, interlaced screen: the lower field is drawn one line down, so
// the two fields fall between each other and the picture stands still
wire  [9:0] vr = v - {9'd0, bot};
wire  [1:0] vb = mi ? {v[0], 1'b0} : vr[1:0];         // 576i / 480i: the first of each doubled pair
reg  [23:0] pix;
reg         de_o = 0, hs_o = 0, vs_o = 0, show = 0;
reg  [10:0] len_o = 11'd864;                // the length of the line now going out, for hdmi_tx
reg         len_ok = 0;
reg         nla_o = 0;                      // the next line has picture, for hdmi_tx
wire  [9:0] vs_l = V_SS + {9'd0, half}, ve_l = V_SE + {9'd0, half};
wire [10:0] vs_h = half ? H_HALF : H_SS;
wire        act = (h < H_ACT) && (v < V_ACT);
always @(posedge clk_pix) begin
	pix  <= buf_mem[{vb, hr}];
	show <= act && (mpt || (mi ? {v[8:0], 1'b0} : vr) < lines_out);
	de_o <= act;
	if (h == 11'd0) begin len_o <= (std | mi | c480) ? h_last + 11'd1 : H_TOT; len_ok <= std | mi | c480; end
	nla_o <= (v == V_TOT - 1'd1) || (v + 1'd1 < V_ACT) || &v;
	hs_o <= (h >= H_SS) && (h < H_SE);
	if (mi) begin
		// on from (vs_l, vs_h) to (ve_l, vs_h); off at line 0 whatever happens
		if (v == vs_l && h == vs_h) vs_o <= 1;
		else if ((v == ve_l && h == vs_h) || v == 10'd0 || &v) vs_o <= 0;
	end
	else vs_o <= (v >= V_SS) && (v < V_SE);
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
wire [16:0] a_step = mpt ? 17'd48 : m480 ? 17'd128 : 17'd2;
wire [16:0] a_mod  = mpt ? (mns ? 17'd28625 : 17'd28375) : m480 ? (mns ? 17'd72135 : 17'd71505) : 17'd1125;   // 480p: clk_sys x 0.945 / 48 kHz
// Exact timing: the pixel clock is a little off the figures above, and in
// step with the Amiga, so each Amiga sample is sent as it arrives (hdmi_tx
// measures the clocks per sample for the receiver).
reg        audio_ce = 0, smp_new = 0;
always @(posedge clk_pix) begin
	audio_ce <= 0;
	smp_new  <= smp_s[2] ^ smp_s[1];
	if (acc + a_step >= a_mod) begin acc <= acc + a_step - a_mod; audio_ce <= ~exa; end
	else acc <= acc + a_step;
	if (exa && smp_new) audio_ce <= 1;
end

// ------------------------------------------------------------------ TMDS
reg [3:0] rst_pix = 4'hF;
always @(posedge clk_pix or posedge rst)
	if (rst) rst_pix <= 4'hF;
	else     rst_pix <= {rst_pix[2:0], 1'b0};

// After a change of mode (HDMI held in reset while the clocks or the timing
// change) nothing is sent for about 2.5 s, TMDS clock included, as in the
// other Next cores: the screen sees the cable go quiet and locks on to the
// new mode from scratch.  Some screens otherwise stay blank after a change.
`ifdef HDMI_MUTE_SHORT
localparam MUTE_W = 8;                      // the unit test: a few clocks
`else
localparam MUTE_W = 26;                     // 2^26 clocks of 27 MHz: 2.5 s
`endif
reg [MUTE_W-1:0] mute_c = 0;
(* ASYNC_REG = "TRUE" *) reg [1:0] nm_s = 0;
always @(posedge clk_pix) nm_s <= {nm_s[0], nomute};
wire       mute = ~&mute_c & ~nm_s[1];             // the sound is silent
// nothing at all is sent, the clock included, for the first eighth of that
// (0.3 s): a clean break for the screen to lock again.  A longer one and
// some screens give the input up and do not come back.
wire       gap  = mute & ~|mute_c[MUTE_W-1:MUTE_W-3];
always @(posedge clk_pix or posedge rst)
	if (rst) mute_c <= 0;
	else if (mute) mute_c <= mute_c + 1'd1;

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
	.audio_l (mute ? 16'd0 : smp_pix[31:16]),
	.audio_r (mute ? 16'd0 : smp_pix[15:0]),
	.dvi_mode(dvi_mode),
	.vic_alt (m480),           // 480p: VIC 2, 720x480p 4:3, so screens keep the 4:3 shape
	.vic_none(mpt),            // own timing: not a CEA mode
	.len_in  (len_o),          // standard timing: lines differ by a few clocks
	.len_ok  (len_ok),
	.nla_in  (nla_o),          // and the next line's picture, as the field lengths differ
	.vic_in  (mi ? (m480 ? 7'd6 : 7'd21) : (m480 ? 7'd2 : 7'd17)),
	.rep2_in (mi),             // 576i / 480i: every pixel sent twice
	.aw_in   (H_ACT),
	.avi_std (avi_std),
	.tmds0   (tmds0),
	.tmds1   (tmds1),
	.tmds2   (tmds2)
);


// serialiser, as hdmi_out_xilinx_a7.vhd in the Next core
reg [2:0] mod5 = 0;
reg [9:0] sh_r = 0, sh_g = 0, sh_b = 0, sh_c = 0;
(* ASYNC_REG = "TRUE" *) reg [1:0] mute_x = 2'b11;
always @(posedge clk_x5) begin
	mute_x <= {mute_x[0], gap};
	if (mod5[2]) begin
		mod5 <= 0;
		sh_r <= mute_x[1] ? 10'd0 : tmds2;
		sh_g <= mute_x[1] ? 10'd0 : tmds1;
		sh_b <= mute_x[1] ? 10'd0 : tmds0;
		sh_c <= mute_x[1] ? 10'd0 : 10'b0000011111;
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
