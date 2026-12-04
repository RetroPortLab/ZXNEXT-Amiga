// AmigaNext audio filter
//
// Paula's output changes at up to 3.5 MHz; HDMI carries 48 kHz samples, so
// it is low-pass filtered before the sample rate is reduced.
//
// Three groups of one-pole low-pass stages, y += (x - y) >>> k, each run at
// fs = clk_sys / 8 = 3.547 MHz (pole at about fs / (2 pi 2^k)):
//
//   model    1 pole, k = 7: 4.4 kHz, the A500's fixed RC filter.
//            Skipped on the AGA build (the A1200's fixed filter is far
//            above the audio band).
//   LED      2 poles, k = 7: about 2.9 kHz -3 dB and 12 dB/octave, in place
//            of the A500/A1200 3.3 kHz Butterworth.  Follows the power LED
//            (CIA-A PRA bit 1), as on the real machines.
//   antialias 3 poles, k = 4: 36 kHz each, -3 dB at about 18 kHz, -14 dB at
//            48 kHz and still falling 18 dB/octave, ahead of the 48 kHz
//            sampling for HDMI.
//
// No multipliers and no block RAM: about 600 LUTs for both channels.
//
// GPL-3.0

module audio_filter
(
	input                    clk,      // clk_sys (28.375 MHz)
	input                    aga,      // 1: no A500 4.4 kHz model filter
	input                    led,      // 1: power LED on, LED filter in
	input      signed [15:0] in_l,
	input      signed [15:0] in_r,
	output     signed [15:0] out_l,
	output     signed [15:0] out_r
);

reg [2:0] div = 0;
reg       ce  = 0;
always @(posedge clk) begin
	div <= div + 3'd1;
	ce  <= (div == 3'd0);
end

audio_filter_ch ch_l (.clk(clk), .ce(ce), .aga(aga), .led(led), .x(in_l), .y(out_l));
audio_filter_ch ch_r (.clk(clk), .ce(ce), .aga(aga), .led(led), .x(in_r), .y(out_r));

endmodule

module audio_filter_ch
(
	input                    clk,
	input                    ce,
	input                    aga,
	input                    led,
	input      signed [15:0] x,
	output     signed [15:0] y
);

// 16 integer bits, 8 fraction bits (enough below the largest shift, 7)
localparam W = 24;

function signed [W-1:0] pole(input signed [W-1:0] st, input signed [W-1:0] in, input [2:0] k);
	reg signed [W:0] d;
	begin
		d    = {in[W-1], in} - {st[W-1], st};
		pole = st + (d >>> k);
	end
endfunction

reg signed [W-1:0] s_in, s_m, s_l1, s_l2, s_a1, s_a2, s_a3;

wire signed [W-1:0] after_m   = aga ? s_in : s_m;
wire signed [W-1:0] after_led = led ? s_l2 : after_m;

always @(posedge clk) if (ce) begin
	s_in <= {x, 8'd0};
	s_m  <= pole(s_m,  s_in,      3'd7);
	s_l1 <= pole(s_l1, after_m,   3'd7);
	s_l2 <= pole(s_l2, s_l1,      3'd7);
	s_a1 <= pole(s_a1, after_led, 3'd4);
	s_a2 <= pole(s_a2, s_a1,      3'd4);
	s_a3 <= pole(s_a3, s_a2,      3'd4);
end

assign y = s_a3[W-1:8];

endmodule
