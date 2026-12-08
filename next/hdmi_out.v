// AmigaNext HDMI output for Artix-7: hdmi_tx (video + audio data islands)
// feeding 10:1 OSERDESE2 serialisers.
//
// GPL-3.0

module tmds_serializer
(
	input        clk,       // pixel clock
	input        clk5x,     // 5 x pixel clock (DDR -> 10 bits per pixel)
	input        rst,
	input  [9:0] d,
	output       out_p,
	output       out_n
);

wire s1, s2, oq;

OSERDESE2 #(
	.DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
	.SERDES_MODE("MASTER"), .TRISTATE_WIDTH(1)
) master (
	.OQ(oq), .OFB(), .TQ(), .TFB(), .SHIFTOUT1(), .SHIFTOUT2(), .TBYTEOUT(),
	.CLK(clk5x), .CLKDIV(clk),
	.D1(d[0]), .D2(d[1]), .D3(d[2]), .D4(d[3]), .D5(d[4]), .D6(d[5]), .D7(d[6]), .D8(d[7]),
	.TCE(1'b0), .OCE(1'b1), .TBYTEIN(1'b0), .RST(rst),
	.SHIFTIN1(s1), .SHIFTIN2(s2),
	.T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0)
);

OSERDESE2 #(
	.DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
	.SERDES_MODE("SLAVE"), .TRISTATE_WIDTH(1)
) slave (
	.OQ(), .OFB(), .TQ(), .TFB(), .SHIFTOUT1(s1), .SHIFTOUT2(s2), .TBYTEOUT(),
	.CLK(clk5x), .CLKDIV(clk),
	.D1(1'b0), .D2(1'b0), .D3(d[8]), .D4(d[9]), .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0),
	.TCE(1'b0), .OCE(1'b1), .TBYTEIN(1'b0), .RST(rst),
	.SHIFTIN1(1'b0), .SHIFTIN2(1'b0),
	.T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0)
);

OBUFDS #(.IOSTANDARD("TMDS_33")) obuf (.I(oq), .O(out_p), .OB(out_n));

endmodule


module hdmi_out
(
	input        clk,       // pixel clock (clk_sys)
	input        clk5x,     // clk_tmds
	input        rst,
	input  [7:0] r,
	input  [7:0] g,
	input  [7:0] b,
	input        de,
	input        hs,        // active high
	input        vs,        // active high
	input        audio_ce,
	input [15:0] audio_l,
	input [15:0] audio_r,
	input        dvi_mode,  // 1 = DVI (no audio, no infoframes)
	output [3:0] tmds_p,    // [3] = clock
	output [3:0] tmds_n
);

wire [9:0] tmds0, tmds1, tmds2;

hdmi_tx #(.VIDEO_RATE(28.375E6), .AUDIO_RATE(48000)) tx
(
	.clk     (clk),
	.reset   (rst),
	.rgb     ({r, g, b}),
	.de      (de),
	.hs      (hs),
	.vs      (vs),
	.audio_ce(audio_ce),
	.audio_l (audio_l),
	.audio_r (audio_r),
	.dvi_mode(dvi_mode),
	.tmds0   (tmds0),
	.tmds1   (tmds1),
	.tmds2   (tmds2)
);

// reset the serialisers synchronously to the pixel clock
reg [3:0] rst_sr = 4'hF;
always @(posedge clk) rst_sr <= {rst_sr[2:0], rst};

tmds_serializer ser0 (.clk(clk), .clk5x(clk5x), .rst(rst_sr[3]), .d(tmds0),        .out_p(tmds_p[0]), .out_n(tmds_n[0]));
tmds_serializer ser1 (.clk(clk), .clk5x(clk5x), .rst(rst_sr[3]), .d(tmds1),        .out_p(tmds_p[1]), .out_n(tmds_n[1]));
tmds_serializer ser2 (.clk(clk), .clk5x(clk5x), .rst(rst_sr[3]), .d(tmds2),        .out_p(tmds_p[2]), .out_n(tmds_n[2]));
tmds_serializer serc (.clk(clk), .clk5x(clk5x), .rst(rst_sr[3]), .d(10'b0000011111), .out_p(tmds_p[3]), .out_n(tmds_n[3]));

endmodule
