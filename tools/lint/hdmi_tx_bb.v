// yosys cannot parse hdl-util's unpacked-array ports; lint against a black
// box (the transmitter is checked in the Verilator simulation instead)
(* blackbox *) module hdmi_tx #(parameter VIDEO_RATE = 0, parameter VIDEO_RATE_HZ = 0, parameter AUDIO_RATE = 0, parameter VIC = 0, parameter VIC_ALT = -1)(
	input clk, input reset, input [23:0] rgb, input de, input hs, input vs,
	input audio_ce, input [15:0] audio_l, input [15:0] audio_r, input dvi_mode, input vic_alt, input vic_none, input [10:0] len_in, input len_ok, input nla_in, input [6:0] vic_in, input rep2_in, input [10:0] aw_in, input avi_std,
	output [9:0] tmds0, output [9:0] tmds1, output [9:0] tmds2);
endmodule
