// NEXTAmiga drive sounds: the click of a floppy drive's head stepping.
//
// Each step pulse starts a short burst of noise, smoothed by a one-pole
// low-pass filter and fading away in about two milliseconds, which is what
// the head of a 3.5" drive sounds like through the Amiga's speakers.  It is
// mixed into Paula's output, so it goes through the same filters to HDMI
// and the audio jack.
//
// GPL-3.0
module drive_click
(
	input                    clk,      // clk_sys, 28.375 MHz
	input                    step,     // one clock per head step
	input              [1:0] level,    // 0 off, 1 quiet, 2 loud, 3 louder
	output reg signed [15:0] out = 0
);

reg  [8:0] div = 0;                  // a tick every 512 clocks (55 kHz)
reg [14:0] env = 0;                  // the burst's level, fading
reg [15:0] lfsr = 16'hACE1;          // noise
reg signed [15:0] y = 0;             // the noise, low-pass filtered

wire signed [15:0] x = lfsr[0] ? $signed({1'b0, env}) : -$signed({1'b0, env});

always @(posedge clk) begin
	div <= div + 1'd1;
	if (step && level)
		env <= level == 2'd1 ? 15'd3000 : level == 2'd2 ? 15'd7000 : 15'd12000;
	else if (div == 0) begin
		env  <= env - (env >> 6) - (env != 0 && env < 64);    // about 1.2 ms time constant
		lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
		y    <= y + ((x - y) >>> 2);
	end
	out <= level ? y : 16'sd0;
end

endmodule
