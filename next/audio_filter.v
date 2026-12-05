// AmigaNext audio output
//
// Paula's output changes at up to 3.5 MHz.  It is filtered as the Amiga's
// own analogue output stage filters it, then turned into 48 kHz samples for
// HDMI by a real low-pass filter, so that nothing above the audio band folds
// back into it, and into a one-bit stream for the Next's audio jack.
//
// At fs = clk_sys / 8 = 3.547 MHz:
//   A500 filter  one pole at 4.4 kHz, y += (x - y) / 128: the A500's fixed
//                RC filter.  Not on the AGA build (the A1200's fixed filter
//                is far above the audio band).
//   LED filter   12 dB/octave Butterworth at 3.3 kHz, as the A500 and A1200
//                have: a state-variable filter with f = 1/128 - 1/512 and
//                1/Q = 1.414, no multipliers.  In while the power LED is on
//                (CIA-A PRA bit 1), as on the real machines.
//   CD audio     CD32: Paula and the CD at half level each.
//   stereo mix   none, 25 %, 50 % or mono (the menu's setting).
// From there:
//   jack         second-order sigma-delta, seven levels as pulse widths, at 5/8 level.
//   HDMI         three-stage CIC, down by 8 to 443 kHz, into a 256-sample
//                memory.  For each 48 kHz sample a 224-tap low-pass filter
//                (flat within 0.01 dB to 20 kHz, 74 dB down from 28 kHz) is
//                worked out at the two 443 kHz points either side of the
//                sample's own time, and the sample is taken between them.
//                Two multipliers, one pass of 224 for each point; 590 clocks
//                are available.  No block RAM.
//
// GPL-3.0

module audio_filter
(
	input                    clk,       // clk_sys (28.375 MHz)
	input                    aga,       // 1: no A500 4.4 kHz filter
	input                    led,       // 1: power LED on, LED filter in
	input              [1:0] mix,       // stereo mix: 0 none, 1 25 %, 2 50 %, 3 mono
	input                    cd32,      // CD audio mixed in
	input      signed [15:0] cdda_l,
	input      signed [15:0] cdda_r,
	input      signed [15:0] in_l,      // Paula
	input      signed [15:0] in_r,
	input                    pcm_req,   // 48 kHz: make a sample
	output reg               pcm_ce = 0,// the sample is ready (a constant time after pcm_req)
	output reg signed [15:0] pcm_l = 0,
	output reg signed [15:0] pcm_r = 0,
	output                   dac_l,     // one-bit streams for the jack
	output                   dac_r
);

// ------------------------------------------------------------------ 3.5 MHz
reg [2:0] div = 0;
reg       ce  = 0;
always @(posedge clk) begin
	div <= div + 3'd1;
	ce  <= (div == 3'd0);
end

wire signed [15:0] f_l, f_r;
audio_model ml (.clk(clk), .ce(ce), .aga(aga), .led(led), .x(in_l), .y(f_l));
audio_model mr (.clk(clk), .ce(ce), .aga(aga), .led(led), .x(in_r), .y(f_r));

// CD audio, then the stereo mix
reg signed [15:0] c_l = 0, c_r = 0, hi_l = 0, hi_r = 0;
wire signed [16:0] d_lr = c_r - c_l;        // what the other side has more of
function signed [15:0] blend(input signed [15:0] own, input signed [16:0] d, input [1:0] m);
	case (m)
		2'd1:    blend = own + (d >>> 3);    // 87.5 % own, 12.5 % other: 25 % of the way to mono
		2'd2:    blend = own + (d >>> 2);    // 75 : 25
		2'd3:    blend = own + (d >>> 1);    // mono
		default: blend = own;
	endcase
endfunction
always @(posedge clk) if (ce) begin
	c_l  <= cd32 ? (f_l >>> 1) + (cdda_l >>> 1) : f_l;
	c_r  <= cd32 ? (f_r >>> 1) + (cdda_r >>> 1) : f_r;
	hi_l <= blend(c_l,  d_lr, mix);
	hi_r <= blend(c_r, -d_lr, mix);
end

// ------------------------------------------------------------------ jack
sigma_delta2 sdl (.clk(clk), .din(hi_l), .dout(dac_l));
sigma_delta2 sdr (.clk(clk), .din(hi_r), .dout(dac_r));

// ------------------------------------------------------------------ 443 kHz
reg  [2:0] cnt8 = 0;
wire       ce8 = ce && (cnt8 == 3'd7);
always @(posedge clk) if (ce) cnt8 <= cnt8 + 3'd1;

wire signed [15:0] lo_l, lo_r;
audio_cic3 cl (.clk(clk), .ce(ce), .ce8(ce8), .x(hi_l), .y(lo_l));
audio_cic3 cr (.clk(clk), .ce(ce), .ce8(ce8), .x(hi_r), .y(lo_r));

// the last 256 samples, both channels in one word
(* ram_style = "distributed" *) reg [31:0] mem [0:255];
reg  [7:0] wp = 0;              // where the next sample goes
reg        ce8_d = 0;
reg  [5:0] ph = 0;              // clocks since the newest sample was stored
reg  [7:0] ra = 0;
reg [31:0] x_q = 0;
always @(posedge clk) begin
	ce8_d <= ce8;
	if (ce8_d) begin mem[wp] <= {lo_l, lo_r}; wp <= wp + 8'd1; ph <= 0; end
	else ph <= ph + 6'd1;
	x_q <= mem[ra];
end

// ------------------------------------------------------------------ 48 kHz
localparam [7:0] TAPS = 8'd224;

function signed [15:0] coef(input [6:0] i);
	case (i)
		7'd0: coef = 16'sd2;
		7'd1: coef = -16'sd29;
		7'd2: coef = -16'sd22;
		7'd3: coef = -16'sd25;
		7'd4: coef = -16'sd28;
		7'd5: coef = -16'sd29;
		7'd6: coef = -16'sd26;
		7'd7: coef = -16'sd19;
		7'd8: coef = -16'sd8;
		7'd9: coef = 16'sd5;
		7'd10: coef = 16'sd20;
		7'd11: coef = 16'sd36;
		7'd12: coef = 16'sd50;
		7'd13: coef = 16'sd60;
		7'd14: coef = 16'sd64;
		7'd15: coef = 16'sd61;
		7'd16: coef = 16'sd49;
		7'd17: coef = 16'sd30;
		7'd18: coef = 16'sd3;
		7'd19: coef = -16'sd28;
		7'd20: coef = -16'sd61;
		7'd21: coef = -16'sd90;
		7'd22: coef = -16'sd113;
		7'd23: coef = -16'sd126;
		7'd24: coef = -16'sd124;
		7'd25: coef = -16'sd107;
		7'd26: coef = -16'sd74;
		7'd27: coef = -16'sd28;
		7'd28: coef = 16'sd28;
		7'd29: coef = 16'sd88;
		7'd30: coef = 16'sd145;
		7'd31: coef = 16'sd191;
		7'd32: coef = 16'sd220;
		7'd33: coef = 16'sd225;
		7'd34: coef = 16'sd204;
		7'd35: coef = 16'sd155;
		7'd36: coef = 16'sd82;
		7'd37: coef = -16'sd10;
		7'd38: coef = -16'sd111;
		7'd39: coef = -16'sd210;
		7'd40: coef = -16'sd295;
		7'd41: coef = -16'sd353;
		7'd42: coef = -16'sd375;
		7'd43: coef = -16'sd354;
		7'd44: coef = -16'sd288;
		7'd45: coef = -16'sd180;
		7'd46: coef = -16'sd39;
		7'd47: coef = 16'sd121;
		7'd48: coef = 16'sd283;
		7'd49: coef = 16'sd427;
		7'd50: coef = 16'sd534;
		7'd51: coef = 16'sd588;
		7'd52: coef = 16'sd576;
		7'd53: coef = 16'sd494;
		7'd54: coef = 16'sd344;
		7'd55: coef = 16'sd139;
		7'd56: coef = -16'sd102;
		7'd57: coef = -16'sd354;
		7'd58: coef = -16'sd587;
		7'd59: coef = -16'sd771;
		7'd60: coef = -16'sd881;
		7'd61: coef = -16'sd895;
		7'd62: coef = -16'sd803;
		7'd63: coef = -16'sd607;
		7'd64: coef = -16'sd321;
		7'd65: coef = 16'sd30;
		7'd66: coef = 16'sd409;
		7'd67: coef = 16'sd774;
		7'd68: coef = 16'sd1079;
		7'd69: coef = 16'sd1283;
		7'd70: coef = 16'sd1352;
		7'd71: coef = 16'sd1267;
		7'd72: coef = 16'sd1022;
		7'd73: coef = 16'sd633;
		7'd74: coef = 16'sd133;
		7'd75: coef = -16'sd429;
		7'd76: coef = -16'sd992;
		7'd77: coef = -16'sd1488;
		7'd78: coef = -16'sd1852;
		7'd79: coef = -16'sd2030;
		7'd80: coef = -16'sd1982;
		7'd81: coef = -16'sd1693;
		7'd82: coef = -16'sd1172;
		7'd83: coef = -16'sd460;
		7'd84: coef = 16'sd379;
		7'd85: coef = 16'sd1259;
		7'd86: coef = 16'sd2079;
		7'd87: coef = 16'sd2737;
		7'd88: coef = 16'sd3137;
		7'd89: coef = 16'sd3204;
		7'd90: coef = 16'sd2893;
		7'd91: coef = 16'sd2195;
		7'd92: coef = 16'sd1146;
		7'd93: coef = -16'sd176;
		7'd94: coef = -16'sd1652;
		7'd95: coef = -16'sd3131;
		7'd96: coef = -16'sd4443;
		7'd97: coef = -16'sd5410;
		7'd98: coef = -16'sd5868;
		7'd99: coef = -16'sd5679;
		7'd100: coef = -16'sd4746;
		7'd101: coef = -16'sd3029;
		7'd102: coef = -16'sd547;
		7'd103: coef = 16'sd2615;
		7'd104: coef = 16'sd6310;
		7'd105: coef = 16'sd10341;
		7'd106: coef = 16'sd14472;
		7'd107: coef = 16'sd18445;
		7'd108: coef = 16'sd22003;
		7'd109: coef = 16'sd24909;
		7'd110: coef = 16'sd26966;
		7'd111: coef = 16'sd28031;
		default: coef = 16'sd0;
	endcase
endfunction

reg        busy = 0, pass = 0;
reg  [7:0] ti = 0;              // tap being read
wire [7:0] ti_r = 8'd223 - ti;  // its mirror image
reg  [7:0] base = 0;            // newest sample of this pass
reg  [5:0] ph_q = 0;
reg  [3:0] vld = 0;             // the tap is: [0] addressed, [1] read, [2] multiplied
reg        last = 0;
reg  [2:0] fin = 0;
reg signed [15:0] h_q = 0;
reg  [6:0] ci = 0;
reg signed [31:0] m_l = 0, m_r = 0;
reg signed [39:0] acc_l = 0, acc_r = 0;
reg signed [17:0] a_l = 0, a_r = 0, b_l = 0, b_r = 0;   // the filter at the older and the newer point

function signed [15:0] sat(input signed [18:0] v);
	sat = (v > 19'sd32767) ? 16'sd32767 : (v < -19'sd32768) ? -16'sd32768 : v[15:0];
endfunction
wire signed [17:0] q_l = acc_l[35:18], q_r = acc_r[35:18];
wire signed [18:0] dl = b_l - a_l, dr = b_r - a_r;
wire signed [25:0] il = dl * $signed({1'b0, ph_q}), ir = dr * $signed({1'b0, ph_q});
wire signed [18:0] o_l = a_l + (il >>> 6), o_r = a_r + (ir >>> 6);

always @(posedge clk) begin
	pcm_ce <= 0;
	// tap pipeline: address -> sample and coefficient -> product -> sum
	vld <= {vld[2:0], 1'b0};
	h_q <= coef(ci);
	m_l <= $signed(x_q[31:16]) * h_q;
	m_r <= $signed(x_q[15:0])  * h_q;
	if (vld[2]) begin acc_l <= acc_l + m_l; acc_r <= acc_r + m_r; end

	if (!busy) begin
		if (pcm_req) begin
			busy  <= 1;
			pass  <= 0;
			base  <= wp - 8'd1;       // the newest sample
			ph_q  <= ph;
			ti    <= 0;
			last  <= 0;
			fin   <= 0;
			acc_l <= 0;
			acc_r <= 0;
		end
	end
	else if (!last) begin
		// one tap per clock: sample base - ti with coefficient ti (the coefficients are symmetric)
		ra     <= base - ti;
		ci     <= (ti < 8'd112) ? ti[6:0] : ti_r[6:0];
		vld[0] <= 1;
		ti     <= ti + 8'd1;
		if (ti == TAPS - 8'd1) last <= 1;
	end
	else begin
		// let the last taps through, then keep the sum
		fin <= fin + 3'd1;
		if (fin == 3'd4) begin
			if (!pass) begin
				b_l   <= q_l;
				b_r   <= q_r;
				pass  <= 1;
				base  <= base - 8'd1;     // the same again, one sample earlier
				ti    <= 0;
				last  <= 0;
				fin   <= 0;
				acc_l <= 0;
				acc_r <= 0;
			end
			else begin a_l <= q_l; a_r <= q_r; end
		end
		if (fin == 3'd5 && pass) begin
			pcm_l  <= sat(o_l);
			pcm_r  <= sat(o_r);
			pcm_ce <= 1;
			busy   <= 0;
		end
	end
end

endmodule

// A500 fixed filter and LED filter, one channel
module audio_model
(
	input                    clk,
	input                    ce,
	input                    aga,
	input                    led,
	input      signed [15:0] x,
	output     signed [15:0] y
);

// 18 integer bits, 12 fraction bits
localparam W = 30;
reg signed [W-1:0] s_in = 0, s_a = 0, lp = 0, bp = 0;

wire signed [W-1:0] xa = aga ? s_in : s_a;                       // into the LED filter
// state-variable filter: f = 1/128 - 1/512, 1/Q = 1 + 1/2 - 1/8 + 1/32 + 1/128
wire signed [W-1:0] lp_n = lp + (bp >>> 7) - (bp >>> 9);
wire signed [W-1:0] qbp  = bp + (bp >>> 1) - (bp >>> 3) + (bp >>> 5) + (bp >>> 7);
wire signed [W-1:0] hp   = xa - lp_n - qbp;
wire signed [W-1:0] da   = s_in - s_a;

always @(posedge clk) if (ce) begin
	s_in <= {{2{x[15]}}, x, 12'd0};
	s_a  <= s_a + (da >>> 7);
	lp   <= lp_n;
	bp   <= bp + (hp >>> 7) - (hp >>> 9);
end

wire signed [W-1:0] o = led ? lp : xa;
assign y = (o[W-1:27] == 3'b000 || o[W-1:27] == 3'b111) ? o[27:12] : {o[W-1], {15{~o[W-1]}}};

endmodule

// Three integrators at fs, three differences at fs / 8: the average of 8,
// three times over (gain 512, taken off again)
module audio_cic3
(
	input                    clk,
	input                    ce,
	input                    ce8,       // with ce: every 8th
	input      signed [15:0] x,
	output reg signed [15:0] y = 0
);

reg signed [24:0] i1 = 0, i2 = 0, i3 = 0, d1 = 0, d2 = 0, d3 = 0;
wire signed [24:0] c1 = i3 - d1, c2 = c1 - d2, c3 = c2 - d3;
always @(posedge clk) if (ce) begin
	i1 <= i1 + {{9{x[15]}}, x};
	i2 <= i2 + i1;
	i3 <= i3 + i2;
	if (ce8) begin
		d1 <= i3;
		d2 <= c1;
		d3 <= c2;
		y  <= c3[24:9];
	end
end

endmodule

// The jack's DAC: a second-order sigma-delta with seven levels, sent as pulse
// widths.  A symbol is eight clocks with the pin high for one to seven of
// them; symbols alternate between the pulse at the start and the pulse at the
// end, so two of them make one pulse: the pin rises once and falls once in
// every sixteen clocks, whatever the sound.  (A stream of single bits has a
// number of edges that follows the sound, and each edge of a real pin is a
// little late or early: that turns the patterns of a quiet passage into
// tones.)  Dither of half a step either way at the quantiser keeps the
// patterns from repeating.  The input is taken at 5/8.
module sigma_delta2
(
	input                clk,
	input  signed [15:0] din,
	output reg           dout = 0
);

reg         [2:0] ph = 0;            // clock within the symbol
reg               flip = 0;          // this symbol's pulse is at its end
reg         [2:0] width = 3'd4;      // clocks high: 1 to 7
reg  signed [19:0] e1 = 0, e2 = 0;
reg         [30:0] lfsr = 31'h2AAAAAAA;   // eight new bits of dither a symbol

wire signed [19:0] u  = {{5{din[15]}}, din[15:1]} + {{7{din[15]}}, din[15:3]};
wire signed [19:0] w  = u + (e1 <<< 1) - e2;
wire signed [19:0] wd = w + {7'd0, lfsr[7:0], 5'd0};          // a step is 8192: rounds, with the dither
wire signed  [6:0] qf = wd[19:13];
wire signed  [2:0] q  = (qf > 7'sd3) ? 3'sd3 : (qf < -7'sd3) ? -3'sd3 : qf[2:0];

always @(posedge clk) begin
	lfsr <= {lfsr[29:0], lfsr[30] ^ lfsr[27]};
	ph   <= ph + 1'd1;
	if (ph == 3'd7) begin
		width <= 3'd4 + q;
		flip  <= ~flip;
		e2    <= e1;
		e1    <= w - {{4{q[2]}}, q, 13'd0};
	end
	dout <= flip ? ({1'b0, ph} >= 4'd8 - {1'b0, width}) : (ph < width);
end

endmodule
