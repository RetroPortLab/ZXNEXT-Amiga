// AmigaNext HDMI mode: which of three outputs HDMI sends, from the Amiga's
// own signal, and the changeover between the three pixel clock pairs.
//
//   576p  (PAL, 15 kHz screens)   864 clocks per line at 27 MHz
//   480p  (NTSC, 15 kHz screens)  858 clocks per line at 52/55 of clk_sys
//   own   (27-31 kHz screens)     the Amiga's own line and frame, 28.375 MHz
//
// 576p has exactly the line period of a doubled PAL line (908 clk_sys), and
// 480p at 52/55 of clk_sys nearly that of a doubled NTSC line (908 clk_sys), so each
// has standard, constant line lengths and stays in step with the Amiga
// without a frame buffer.
//
// A programmable-beam screen mode (DblPAL, DblNTSC, Multiscan, Euro72, ...)
// is not line-doubled (see linedoubler.v).  Its line fits neither standard
// mode, so it is sent as it is: this module measures the line length, the
// lines per frame and the size of the picture, and hdmi_576p repeats that
// timing at a pixel clock equal to clk_sys.  The monitor must accept the
// mode; nothing is scaled.
//
// An interlaced 15 kHz screen (a long and a short field in turn) is sent as
// 576i or 480i (lace) when the menu allows it (HDMI timing: interlaced): each
// Amiga line once, at the same line rate, so the screen weaves the fields.
//
// The mode changes after two frames in a row that ask for the same change.
// HDMI is held in reset (hold) while the clocks are switched and while new
// measurements are taken over.  A 15 kHz frame that is neither PAL nor NTSC
// changes nothing.
//
// GPL-3.0

module hdmi_mode
(
	input             clk,          // clk_sys
	input             vs,           // Amiga vertical sync (either polarity: edges are used)
	input             de,           // picture enable of the signal sent to HDMI
	input             bypass,       // line doubler: the screen mode has 27-31 kHz lines
	input             lace_en,      // menu: HDMI timing interlaced (576i / 480i allowed)
	output reg        lace = 0,     // 576i / 480i (with ntsc): an interlaced screen
	output reg        ntsc = 0,     // pixel clock select and 480p mode
	output reg        pt = 0,       // pixel clock select and the Amiga's own timing
	output reg        hold = 0,     // hold HDMI in reset: the clocks are changing
	// the Amiga's own timing, in clk_sys clocks and lines; changes only in hold
	output reg [10:0] pt_htot = 11'd1032,
	output reg  [9:0] pt_vtot = 10'd565,
	output reg [10:0] pt_hact = 11'd800,
	output reg  [9:0] pt_vact = 10'd512,
	// for the menu: what has been seen since dbg_clr
	input             dbg_clr,
	output reg  [7:0] dbg_changes = 0,     // HDMI mode changes (each restarts HDMI)
	output reg  [7:0] dbg_bypass = 0,      // times the line doubler started passing lines through
	output reg [15:0] dbg_fmin = 16'hFFFF, // shortest and longest frame (vsync to vsync), in clk_sys / 16
	output reg [15:0] dbg_fmax = 0,
	output     [10:0] dbg_hlen,            // the line length now, in clk_sys
	output reg  [9:0] dbg_lines = 0,       // picture lines in the last frame
	output reg [10:0] dbg_width = 0        // widest picture line in the last frame, in clk_sys
);

// clk_sys per frame: PAL 624-626 x 908 = 566592-568408,
//                    NTSC 524-526 x 910 = 476840-478660
localparam [19:0] PAL_MIN  = 20'd545000, PAL_MAX  = 20'd590000;
localparam [19:0] NTSC_MIN = 20'd455000, NTSC_MAX = 20'd500000;

reg  [1:0] vs_s = 0;
reg        byp_d = 0;
reg        vs_d = 0;
reg [19:0] fp = 0;
reg  [1:0] prev = 2'd3;
reg        prev_l = 0;
reg        long_p = 0;               // the last frame was a long field
reg        target_l = 0;
reg  [1:0] cl_s = 0;
reg [12:0] seq = 0;
reg  [1:0] target = 0;

wire [1:0] cls = (fp >= PAL_MIN  && fp <= PAL_MAX)  ? 2'd0 :
                 (fp >= NTSC_MIN && fp <= NTSC_MAX) ? 2'd1 : 2'd3;
wire [1:0] mode = pt ? 2'd2 : {1'b0, ntsc};
// Interlace: vsync to vsync, both fields are 312.5 or 262.5 lines; from the
// first picture line of one field to that of the next, a long field (313 or
// 263 lines of 1816 clk_sys: Minimig's NTSC lines are as long as PAL's) and a
// short one (312 or 262) in turn.
reg [19:0] fpd = 0;
reg        nf = 0, is_long = 0;

// ------------------------------------------------------------------ measurement
function [10:0] absd(input [10:0] a, input [10:0] b);
	absd = (a > b) ? a - b : b - a;
endfunction

reg        de_d = 0;
reg [10:0] since = 0, last = 0;     // clocks since the last line began
reg [10:0] hlen = 11'd908;          // line length: two lines in a row agree
reg        hlen_ok = 0;
reg [10:0] wcnt = 0, wmax = 0;      // picture width
reg  [9:0] acnt = 0;                // picture lines
reg [10:0] lx = 0;                  // counts lines of hlen through the frame
reg  [9:0] lcnt = 0;
reg [10:0] hlen_p = 0;
reg  [9:0] vtot_p = 0;
reg        differs_p = 0;

wire        de_rise = de & ~de_d;
wire  [9:0] vtot_m  = lcnt + ((lx >= {1'b0, hlen[10:1]}) ? 10'd1 : 10'd0);
wire [10:0] hmax    = hlen - 11'd80;                       // room for sync and the data islands
wire [10:0] hact_m  = (wmax > 11'd1024 ? 11'd1024 : wmax) > hmax ? hmax : (wmax > 11'd1024 ? 11'd1024 : wmax);
wire        pt_valid = hlen_ok && hlen >= 11'd600 && hlen <= 11'd1400 &&
                       vtot_m >= 10'd200 && vtot_m <= 10'd1000 &&
                       wmax >= 11'd300 && acnt >= 10'd100 && acnt + 10'd8 <= vtot_m &&
                       absd(hlen, hlen_p) <= 11'd2 && absd({1'b0, vtot_m}, {1'b0, vtot_p}) <= 11'd1;
wire  [1:0] want    = bypass ? (pt_valid ? 2'd2 : mode) :
                      (cls != 2'd3) ? cls : (pt ? 2'd0 : mode);
wire        want_l  = cl_s[1] && want != 2'd2 && cls != 2'd3 && (is_long || long_p);
wire        differs = pt && want == 2'd2 &&
                      (absd(hlen, pt_htot) > 11'd2 || absd({1'b0, vtot_m}, {1'b0, pt_vtot}) > 11'd2 ||
                       absd(hact_m, pt_hact) > 11'd8 || absd({1'b0, acnt}, {1'b0, pt_vact}) > 11'd8);

always @(posedge clk) begin
	vs_s <= {vs_s[0], vs};
	cl_s <= {cl_s[0], lace_en};
	vs_d <= vs_s[1];
	de_d <= de;
	if (fp != 20'hFFFFF) fp <= fp + 1'd1;
	if (fpd != 20'hFFFFF) fpd <= fpd + 1'd1;
	if (vs_s[1] & ~vs_d) nf <= 1;
	if (de_rise && nf) begin
		nf      <= 0;
		fpd     <= 0;
		is_long <= (fpd > 20'd567500 && fpd < 20'd570000) || (fpd > 20'd476700 && fpd < 20'd480000);
	end

	// line length, from the start of one picture line to the next
	since <= de_rise ? 11'd1 : (&since ? since : since + 1'd1);
	if (de_rise) begin
		if (since + 11'd2 >= last && last + 11'd2 >= since && since > 11'd400) begin hlen <= since; hlen_ok <= 1; end
		last <= since;
		acnt <= acnt + 1'd1;
	end
	// picture width
	if (de) wcnt <= wcnt + 1'd1;
	else begin
		if (de_d && wcnt > wmax) wmax <= wcnt;
		wcnt <= 0;
	end
	// lines in the frame
	if (lx >= hlen - 1'd1) begin lx <= 0; lcnt <= lcnt + 1'd1; end
	else lx <= lx + 1'd1;

	if (vs_s[1] & ~vs_d) begin
		fp        <= 0;
		if (fp[19:4] < dbg_fmin) dbg_fmin <= fp[19:4];
		if (fp[19:4] > dbg_fmax) dbg_fmax <= fp[19:4];
		prev      <= want;
		prev_l    <= want_l;
		long_p    <= is_long;
		differs_p <= differs;
		hlen_p    <= hlen;
		dbg_lines <= acnt;
		dbg_width <= (wcnt > wmax) ? wcnt : wmax;
		vtot_p    <= vtot_m;
		lx        <= 0;
		lcnt      <= 0;
		acnt      <= 0;
		wmax      <= 0;
		if (!hold && (((want != mode || want_l != lace) && want == prev && want_l == prev_l) || (differs && differs_p))) begin
			hold     <= 1;
			if (~&dbg_changes) dbg_changes <= dbg_changes + 1'd1;
			target   <= want;
			target_l <= want_l;
			seq    <= 0;
			if (want == 2'd2) begin
				pt_htot <= hlen;
				pt_vtot <= vtot_m;
				pt_hact <= hact_m;
				pt_vact <= acnt;
			end
		end
	end

	byp_d <= bypass;
	if (bypass & ~byp_d & ~&dbg_bypass) dbg_bypass <= dbg_bypass + 1'd1;
	if (dbg_clr) begin dbg_changes <= 0; dbg_bypass <= 0; dbg_fmin <= 16'hFFFF; dbg_fmax <= 0; end

	if (hold) begin
		seq <= seq + 1'd1;
		if (seq == 13'd1024) begin               // HDMI is in reset: switch the clocks
			ntsc <= (target == 2'd1);
			pt   <= (target == 2'd2);
			lace <= target_l;
		end
		if (&seq) hold <= 0;                     // 0.29 ms: the clock muxes have settled
	end
end

assign dbg_hlen = hlen;

endmodule
