// AmigaNext HDMI transmitter with audio.
//
// Based on hdl-util/hdmi's hdmi.sv (MIT, Sameer Puri) but driven by the
// core's own video timing (DE/HS/VS from the line doubler + OSD) instead of
// a fixed CEA mode.  Line length, active width/height and frame height are
// learned from the incoming signal, then video guard bands, data island
// preambles/guards and packets (audio samples, audio clock regeneration,
// AVI / audio / SPD infoframes) are placed in the horizontal blanking
// exactly as hdl-util does.  Output is three 10-bit TMDS words per pixel.
//
// MIT (this file) / see LICENSE-MIT

module hdmi_tx
#(
	parameter real VIDEO_RATE = 28.375E6,
	parameter int  VIDEO_RATE_HZ = 28375000,
	parameter int  AUDIO_RATE = 48000,
	parameter int  VIC = 0,             // CEA-861 video code (0 = none)
	parameter int  VIC_ALT = -1         // code sent while vic_alt is high (-1: VIC always)
)
(
	input  logic        clk,          // pixel clock
	input  logic        reset,
	input  logic [23:0] rgb,
	input  logic        de,
	input  logic        hs,           // active high
	input  logic        vs,           // active high
	input  logic        audio_ce,     // one pulse per audio sample (AUDIO_RATE)
	input  logic [15:0] audio_l,
	input  logic [15:0] audio_r,
	input  logic        dvi_mode,     // 1 = plain DVI, no data islands
	input  logic        vic_alt,      // send VIC_ALT in place of VIC (leave unconnected if unused)
	input  logic        vic_none,     // send no video code: not a CEA mode (leave unconnected if unused)
	input  logic [10:0] len_in,       // this line's length in clocks, from its first clock (leave unconnected if unused)
	input  logic        len_ok,       // len_in is given: lines may differ in length (leave unconnected if unused)
	input  logic        nla_in,       // with len_ok: the next line has picture (fields may differ in length)
	input  logic [6:0]  vic_in,       // with len_ok: the video code to send
	input  logic        rep2_in,      // with len_ok: every pixel is sent twice (576i / 480i)
	input  logic [10:0] aw_in,        // with len_ok: the picture width
	input  logic        avi_std,      // describe the picture as the Next's own core does (leave unconnected if unused)
	output logic [9:0]  tmds0,        // blue
	output logic [9:0]  tmds1,        // green
	output logic [9:0]  tmds2         // red
);

// ------------------------------------------------------------ learn timing
// cx counts pixels in the line with cx = 0 on the first active pixel; cy
// counts lines with cy = 0 on the first active line of the frame.
logic [10:0] cx = 0, since_rise = 0, line_len = 11'd908, act_wl = 11'd754, de_cnt = 0;
logic [9:0]  cy = 0, act_h = 10'd574, frame_h = 10'd625, act_lines = 0;
logic        de_d = 0, cur_has_de = 0, prev_has_de = 0, lens_valid = 0;
logic [10:0] last_rise = 0;

// A source that makes lines of differing lengths says how long each one is
// (len_in); otherwise the learned length is used for every line.
wire        use_len = (len_ok == 1'b1);
wire [10:0] llen    = use_len ? len_in : line_len;
wire [10:0] act_w   = use_len ? aw_in : act_wl;
wire de_rise  = de & ~de_d;
wire line_end = (cx == llen - 1'd1);

always_ff @(posedge clk) begin
	de_d <= de;
	since_rise <= de_rise ? 11'd1 : (since_rise == 11'h7FF ? since_rise : since_rise + 1'd1);

	// horizontal
	if (de_rise) cx <= 11'd1;
	else if (line_end) cx <= 0;
	else cx <= cx + 1'd1;

	if (de) de_cnt <= de_cnt + 1'd1;
	if (~de & de_d) begin
		if (de_cnt > 11'd300) act_wl <= de_cnt;
		de_cnt <= 0;
	end

	// line bookkeeping at the end of each line
	if (line_end && !de_rise) begin
		cy <= cy + 1'd1;
		prev_has_de <= cur_has_de;
		cur_has_de  <= 0;
	end

	if (de_rise) begin : rise
		// if no line end was seen since the last active line started (line
		// shorter than line_len), that line is the previous one
		logic had_prev;
		had_prev = cur_has_de | prev_has_de;
		// the line length: the time from one line's start to the next, when
		// two in a row agree (to a clock or two: picture lines may differ by
		// one).  Not tied to the line counter below, which itself runs on
		// line_len: a wrong value left from a mode change (less than half a
		// line) used to stay for good, with the data islands misplaced.
		if (since_rise > 11'd400 && since_rise < 11'd2000 &&
		    since_rise + 11'd2 >= last_rise && last_rise + 11'd2 >= since_rise) begin
			line_len <= since_rise; lens_valid <= 1;
		end
		last_rise <= since_rise;
		if (!had_prev) begin
			// first active line of the frame
			if (cy > 10'd200 && cy < 10'd1000) frame_h <= cy;
			if (act_lines > 10'd100) act_h <= act_lines;
			act_lines <= 10'd1;
			cy <= 0;
		end
		else begin
			act_lines <= act_lines + 1'd1;
			if (cur_has_de) cy <= cy + 1'd1;
		end
		if (cur_has_de) prev_has_de <= 1;
		cur_has_de <= 1;
	end
end

// Packets alongside the video: blanking minus guards/preambles, in 32-clock packets
logic [10:0] hblank;
logic [4:0]  num_packets;
always_comb begin
	hblank = llen - act_w;
	if (hblank < 11'd62) num_packets = 0;
	else if (((hblank - 11'd30) >> 5) > 11'd18) num_packets = 5'd18;
	else num_packets = 5'((hblank - 11'd30) >> 5);
end

// ------------------------------------------------------------ periods (as hdmi.sv)
logic [23:0] rgb_d1, video_data = 0;
logic        hs_d1, vs_d1;
logic        video_data_period = 0;
logic        video_guard = 0, video_preamble = 0;
logic        di_guard = 0, di_preamble = 0, di_period = 0;
logic        next_line_active;

assign next_line_active = use_len ? (nla_in == 1'b1) : (cy == frame_h - 1'd1) || (cy < act_h - 1'd1);

wire di_period_inst = num_packets > 0 && cx >= act_w + 11'd14 && cx < act_w + 11'd14 + {num_packets, 5'd0};
wire packet_enable  = di_period_inst && 5'(cx - act_w - 11'd14) == 5'd0;

always_ff @(posedge clk) begin
	rgb_d1 <= rgb;
	hs_d1  <= hs;
	vs_d1  <= vs;
	video_data_period <= de;
	video_guard    <= (lens_valid || use_len) && cx >= llen - 11'd2  && cx < llen && next_line_active;
	video_preamble <= (lens_valid || use_len) && cx >= llen - 11'd10 && cx < llen - 11'd2 && next_line_active;
	di_guard    <= num_packets > 0 && ((cx >= act_w + 11'd12 && cx < act_w + 11'd14) ||
	               (cx >= act_w + 11'd14 + {num_packets, 5'd0} && cx < act_w + 11'd16 + {num_packets, 5'd0}));
	di_preamble <= num_packets > 0 && cx >= act_w + 11'd4 && cx < act_w + 11'd12;
	di_period   <= di_period_inst;
end

wire video_field_end = (cx == act_w - 1'd1) && (cy == act_h - 1'd1);

// ------------------------------------------------------------ packets
logic [23:0] header;
logic [55:0] sub [3:0];
logic [4:0]  packet_pixel_counter;
logic [8:0]  packet_data;
logic [15:0] audio_word [1:0];
assign audio_word[0] = audio_l;
assign audio_word[1] = audio_r;

wire [6:0] vic_now = use_len ? vic_in : (vic_none == 1'b1) ? 7'd0 : (VIC_ALT >= 0 && vic_alt == 1'b1) ? 7'(VIC_ALT) : 7'(VIC);
wire [3:0] pr_now  = (use_len && rep2_in == 1'b1) ? 4'd1 : 4'd0;

packet_picker #(
	.VIDEO_ID_CODE(VIC),
	.VIDEO_RATE(VIDEO_RATE),
	.VIDEO_RATE_HZ(VIDEO_RATE_HZ),
	.IT_CONTENT(1'b1),
	.AUDIO_RATE(AUDIO_RATE),
	.AUDIO_BIT_WIDTH(16),
	.VENDOR_NAME({"RetroPL", 8'd0}),
	.PRODUCT_DESCRIPTION({"AmigaNext", 56'd0}),
	.SOURCE_DEVICE_INFORMATION(8'h08)    // PC general
) packet_picker (
	.clk_pixel(clk), .audio_ce(audio_ce), .reset(reset), .vic(vic_now), .pr(pr_now), .avi_std(avi_std == 1'b1),
	.video_field_end(video_field_end), .packet_enable(packet_enable),
	.packet_pixel_counter(packet_pixel_counter), .audio_sample_word(audio_word),
	.header(header), .sub(sub)
);

packet_assembler packet_assembler (
	.clk_pixel(clk), .reset(reset), .data_island_period(di_period),
	.header(header), .sub(sub), .packet_data(packet_data), .counter(packet_pixel_counter)
);

// ------------------------------------------------------------ channel modes
logic [2:0]  mode = 3'd0;
logic [5:0]  control_data = 0;
logic [11:0] data_island_data = 0;

always_ff @(posedge clk) begin
	video_data <= rgb_d1;
	if (dvi_mode) begin
		mode <= video_data_period ? 3'd1 : 3'd0;
		control_data <= {4'b0000, vs_d1, hs_d1};
	end
	else begin
		mode <= di_guard ? 3'd4 : di_period ? 3'd3 : video_guard ? 3'd2 : video_data_period ? 3'd1 : 3'd0;
		control_data <= {{1'b0, di_preamble}, {1'b0, video_preamble || di_preamble}, {vs_d1, hs_d1}};
	end
	data_island_data[11:4] <= packet_data[8:1];
	data_island_data[3]    <= 1'b1;
	data_island_data[2]    <= packet_data[0];
	data_island_data[1:0]  <= {vs_d1, hs_d1};
end

logic [9:0] tmds [2:0];
assign tmds0 = tmds[0];
assign tmds1 = tmds[1];
assign tmds2 = tmds[2];

genvar i;
generate
	for (i = 0; i < 3; i++) begin : ch
		// channel order: 0 = blue, 1 = green, 2 = red
		tmds_channel #(.CN(i)) tmds_channel (
			.clk_pixel(clk),
			.video_data(video_data[i*8+7:i*8]),
			.data_island_data(data_island_data[i*4+3:i*4]),
			.control_data(control_data[i*2+1:i*2]),
			.mode(mode),
			.tmds(tmds[i])
		);
	end
endgenerate

endmodule
