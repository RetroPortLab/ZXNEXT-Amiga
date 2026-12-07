// AmigaNext Verilator testbench top: the core plus a 2M x 16 async SRAM (KS3).
// Clocks, the SD card, UART and video capture live in main.cpp.

module tb
(
	input         clk_sys,
	input         clk_114,
	input         reset,

	output        sd_cs_n,
	output        sd_cs1_n,
	output        sd_sclk,
	output        sd_mosi,
	input         sd_miso,

	output        uart_tx,

	output [23:0] osd_rgb,
	output        osd_de,
	output        osd_hs,
	output        osd_vs,

	input  [20:0] peek_addr,
	output [15:0] peek_data,
	output reg [31:0] chk48_cnt = 0,   // AGA 4-word chip reads checked
	output reg [31:0] chk48_err = 0,   // ... and mismatches

	// HDMI: test audio from C++ when aud_test = 1, TMDS words out
	input         aud_test,
	input  [15:0] aud_l_in,
	input  [15:0] aud_r_in,
	output        pcm_ce,
	output  [9:0] tmds0,
	output  [9:0] tmds1,
	output  [9:0] tmds2,

	// Raspberry Pi header: levels from main.cpp's Pi model, FPGA drive out
	input  [27:0] pi_in,
	output [27:0] pi_out,
	output [27:0] pi_oe
);

wire [20:0] sram_a;
wire [15:0] sram_dout, sram_din;
wire        sram_dout_en, sram_ce_n, sram_oe_n, sram_we_n, sram_ub_n, sram_lb_n;

reg [15:0] mem [0:2097151] /*verilator public*/;

assign sram_din  = (~sram_ce_n & ~sram_oe_n) ? mem[sram_a] : 16'hFFFF;
assign peek_data = mem[peek_addr];

// write on the rising edge of WE (data and address are held past it)
reg we_d = 1;
always @(posedge clk_114) begin
	we_d <= sram_we_n;
	if (~we_d & sram_we_n & ~sram_ce_n & sram_dout_en) begin
		if (~sram_ub_n) mem[sram_a][15:8] <= sram_dout[15:8];
		if (~sram_lb_n) mem[sram_a][ 7:0] <= sram_dout[ 7:0];
	end
end

// check the 4-word chip reads (chip48) against the SRAM contents
reg [20:0] b48;
reg        rd48 = 0;
always @(posedge clk_114) begin
	if (core.sram.state == 4'd1) begin rd48 <= core.sram.chip_rd; b48 <= sram_a; end
	if (core.sram.state == 4'd14 && rd48) begin
		chk48_cnt <= chk48_cnt + 1;
		if (core.sram.w0 != mem[b48] ||
		    core.sram.w1 != mem[{b48[20:2], b48[1:0] + 2'd1}] ||
		    core.sram.w2 != mem[{b48[20:2], b48[1:0] + 2'd2}] ||
		    core.sram.w3 != mem[{b48[20:2], b48[1:0] + 2'd3}])
			chk48_err <= chk48_err + 1;
	end
end

`ifdef TB_CPUTRACE
reg as_d = 1, rst_d = 0, win = 0; integer ntr = 0, nwin = 0;
always @(posedge clk_sys) begin
	as_d <= core.cpu_as_n;
	if (as_d & ~core.cpu_as_n && ntr < 40) begin
		ntr <= ntr + 1;
		$display("[cpu] %06X %s", {core.cpu_addr, 1'b0}, core.cpu_rw ? "rd" : "wr");
	end
	if (~as_d & core.cpu_as_n && ntr < 40) $display("[cpu]   data in %04X out %04X", core.chip_dout, core.cpu_dout);
	if (~as_d & core.cpu_as_n && ({core.cpu_addr,1'b0} >= 24'h0201F0 && {core.cpu_addr,1'b0} < 24'h020200 || {core.cpu_addr,1'b0} < 24'h020008 && {core.cpu_addr,1'b0} >= 24'h020000 || {core.cpu_addr[23:8],8'h00} == 24'hDA2000))
		$display("[cpu] %06X %s in %04X out %04X tg %04X d1 %08X", {core.cpu_addr, 1'b0}, core.cpu_rw ? "rd" : "wr", core.chip_dout, core.cpu_dout
`ifdef AMIGA_AGA
		, core.cpu.chipdout_i, core.cpu.cpu.regfile[1]
`else
		, 16'd0, 32'd0
`endif
		);
`ifdef AMIGA_AGA
	if (core.cpu.cpu.regfile[1] == 32'd3 && {core.cpu_addr,1'b0} == 24'hDA2000) win <= 1;
	if (win && nwin < 60) begin
		if (~as_d & core.cpu_as_n) begin nwin <= nwin + 1; $display("[win] chip %06X rw %d d1 %08X ipl %d", {core.cpu_addr,1'b0}, core.cpu_rw, core.cpu.cpu.regfile[1], core.chip_ipl_n); end
		if (core.cpu.ramready) begin nwin <= nwin + 1; $display("[win] ram  %06X we %d data %04X d1 %08X", {core.cpu.ram_addr,1'b0}, core.cpu.ram_we, core.cpu.ramdat, core.cpu.cpu.regfile[1]); end
	end
`endif
	rst_d <= core.cpu_rst_n;
	if (rst_d != core.cpu_rst_n) $display("[cpu] reset_n -> %d (as %d)", core.cpu_rst_n, core.cpu_as_n);
end
`endif

`ifdef TB_PCSAMPLE
reg [21:0] pcs = 0;
always @(posedge clk_sys) begin
	pcs <= pcs + 1;
	if (pcs == 0) $display("[pc] %06X as %d rw %d ipl %d intena %04X intreq %04X", {core.cpu_addr,1'b0}, core.cpu_as_n, core.cpu_rw, core.chip_ipl_n,
		core.minimig.PAULA1.pi1.intena, core.minimig.PAULA1.pi1.intreq);
end
`endif

`ifdef TB_BPL
reg [21:0] bs = 0; integer nbpl = 0, nwr = 0;
always @(posedge clk_sys) begin
	bs <= bs + 1;
	if (core.minimig.AGNUS1.dma_bpl) nbpl <= nbpl + 1;
	if (core.minimig.DENISE1.reg_address_in[8:1] == 8'h88 && core.minimig.DENISE1.clk7_en) begin
		nwr <= nwr + 1;
		if (nwr >= 10000 && nwr < 10016) $display("[bpl] BPL1DAT %04X ramdata_in %04X last rd addr %06X rd %d st %0d oe_n %d addr %06X",
			core.minimig.DENISE1.data_in, core.ramdata_in, {b48,1'b0}, rd48, core.sram.state, core._ram_oe, {core.ram_address,1'b0});
	end
	if (bs == 0) begin
		$display("[bpl] dmacon %04X agnus.bplcon0 %02X bpl dma cycles %0d  denise.bplcon0 %04X l_bpu %0d  bpl1dat writes %0d  mem[20000] %04X",
			core.minimig.AGNUS1.dmacon, core.minimig.AGNUS1.bpd1.bplcon0, nbpl,
			core.minimig.DENISE1.bplcon0, core.minimig.DENISE1.l_bpu, nwr, mem[21'h10000]);
		nbpl <= 0; nwr <= 0;
		$display("[cop] lc1 %06X state %0d ir1 %04X ir2 %04X addr %06X bpl1pt %06X", {core.minimig.AGNUS1.cp1.cop1lch, core.minimig.AGNUS1.cp1.cop1lcl, 1'b0},
			core.minimig.AGNUS1.cp1.copper_state, {core.minimig.AGNUS1.cp1.ir1,1'b0}, core.minimig.AGNUS1.cp1.ir2, {core.minimig.AGNUS1.cp1.address_out,1'b0},
			{core.minimig.AGNUS1.bpd1.bplpth[0], core.minimig.AGNUS1.bpd1.bplptl[0], 1'b0});
	end
end
`endif

// ---------------------------------------------------------------- PS/2 devices
// A PS/2 mouse on channel TB_MOUSE_CH (default 0: plugged straight into the
// Next's socket, no keyboard), nothing on the other channel. The mouse answers
// host commands like a real one and, once streaming, moves +5 right / 3 up
// every 5 ms with the left button held for packets 10-19.
`ifndef TB_MOUSE_CH
`define TB_MOUSE_CH 0
`endif
wire [1:0] ps2_clk_low, ps2_dat_low;
wire       m_clk_low, m_dat_low;
wire       mch_clk = ~ps2_clk_low[`TB_MOUSE_CH] & ~m_clk_low;
wire       mch_dat = ~ps2_dat_low[`TB_MOUSE_CH] & ~m_dat_low;
wire [1:0] ps2_clk_line = `TB_MOUSE_CH ? {mch_clk, ~ps2_clk_low[0]} : {~ps2_clk_low[1], mch_clk};
wire [1:0] ps2_dat_line = `TB_MOUSE_CH ? {mch_dat, ~ps2_dat_low[0]} : {~ps2_dat_low[1], mch_dat};

ps2_mouse_model mouse (.clk(clk_sys), .line_clk(mch_clk), .line_dat(mch_dat), .clk_low(m_clk_low), .dat_low(m_dat_low));

// what reaches the Amiga
integer ms_x = 0, ms_y = 0, ms_nx = 0, ms_ny = 0, ms_btn = 0;
reg ms_lvl = 0;
always @(posedge clk_sys) begin
	ms_lvl <= core.kbd_mouse_level;
	if (core.minimig.USERIO1.reset) begin ms_x <= 0; ms_y <= 0; end
	if (ms_lvl != core.kbd_mouse_level) begin
		if (core.kbd_mouse_type == 0) begin ms_nx <= ms_nx + 1; ms_x <= ms_x + $signed(core.kbd_mouse_data); end
		if (core.kbd_mouse_type == 1) begin ms_ny <= ms_ny + 1; ms_y <= ms_y + $signed(core.kbd_mouse_data); end
	end
	if (core.mouse_buttons[0]) ms_btn <= ms_btn | 1;
	if (ms_btn[0] && !core.mouse_buttons[0]) ms_btn <= ms_btn | 2;
end
// Paula output as it reaches HDMI/the DACs (pcm_l/r at the 48 kHz strobe)
integer pl_min = 0, pl_max = 0, pr_min = 0, pr_max = 0, pl_flips = 0;
reg pl_pos = 0;
always @(posedge clk_sys) if (pcm_ce) begin
	if ($signed(pcm_l) < pl_min) pl_min <= $signed(pcm_l);
	if ($signed(pcm_l) > pl_max) pl_max <= $signed(pcm_l);
	if ($signed(pcm_r) < pr_min) pr_min <= $signed(pcm_r);
	if ($signed(pcm_r) > pr_max) pr_max <= $signed(pcm_r);
	if (($signed(pcm_l) > 4000) != pl_pos && ($signed(pcm_l) > 4000 || $signed(pcm_l) < -4000)) begin pl_pos <= $signed(pcm_l) > 4000; pl_flips <= pl_flips + 1; end
end
final begin
	$display("[tb] Paula audio: left %0d..%0d (%0d swings), right %0d..%0d  %s", pl_min, pl_max, pl_flips, pr_min, pr_max,
		(pl_max > 4000 && pl_min < -4000 && pl_flips > 100 && pr_max > 2000 && pr_min < -2000) ? "PASS" : "FAIL");
	$display("[tb] ps2 mouse (channel %0d): %0d commands, %0d packets sent; Amiga got %0d x / %0d y moves, x %0d y %0d, JOY0DAT %04X, wheel %0d, left button %s",
		`TB_MOUSE_CH, mouse.ncmd, mouse.npkt, ms_nx, ms_ny, ms_x, ms_y,
		{core.minimig.USERIO1.ycount, core.minimig.USERIO1.xcount}, core.minimig.USERIO1.mouse0scr,
		ms_btn == 3 ? "pressed+released" : ms_btn == 1 ? "stuck" : "never");
	$display("[tb] PS/2 mouse %s", (mouse.npkt > 20 && ms_nx == ms_ny && ms_nx >= mouse.npkt - 2 &&
		core.minimig.USERIO1.xcount == 8'(ms_x) &&
		core.minimig.USERIO1.ycount == 8'(ms_y) && core.minimig.USERIO1.mouse0scr == 0 && ms_btn == 3) ? "PASS" : "FAIL");
end

`ifdef AMIGA_AGA
// CD32: Akiko register accesses by the CPU (first 600) and interrupt edges
integer ak_n = 0; reg ak_irq_d = 0; integer cyc_ms = 0, cyc_c = 0;
always @(posedge clk_sys) begin
	if (cyc_c == 28374) begin cyc_c <= 0; cyc_ms <= cyc_ms + 1; end else cyc_c <= cyc_c + 1;
	if (core.ak_cs && ak_n < 600) begin
		ak_n <= ak_n + 1;
		if (core.ak_rd) $display("[ak] %0d ms rd %02X -> %04X", cyc_ms, {core.ak_addr, 1'b0}, core.ak_dout);
		else            $display("[ak] %0d ms wr %02X <- %04X %s%s", cyc_ms, {core.ak_addr, 1'b0}, core.ak_din, core.ak_uds ? "U" : "", core.ak_lds ? "L" : "");
	end
	ak_irq_d <= core.akiko_irq;
	if (core.akiko_irq != ak_irq_d && ak_n < 600) $display("[ak] %0d ms irq %0d", cyc_ms, core.akiko_irq);
end
`endif

// joystick: fire 2 (pin 9) held for 100 ms, starting 50 ms after the PS/2 mouse
// starts streaming (the firmware is in its main loop by then); the test config
// maps it to Space, so the Amiga should get Space down/up and never see fire 2
integer jcyc = 0, jstart = 0; reg tb_fire2 = 0;
wire [5:0] tb_joy = {~tb_fire2, 5'h1F};          // {p9, p6, p4, p3, p2, p1}, active low
always @(posedge clk_sys) begin
	if (jstart == 0 && mouse.npkt > 0) jstart <= 1;
	if (jstart) jcyc <= jcyc + 1;
	tb_fire2 <= jstart && jcyc >= 1418750 && jcyc < 4256250;
end
integer kspace_dn = 0, kspace_up = 0, fire2_seen = 0; reg k_lvl = 0;
always @(posedge clk_sys) begin
	k_lvl <= core.kbd_mouse_level;
	if (k_lvl != core.kbd_mouse_level && core.kbd_mouse_type == 2) begin
		if (core.kbd_mouse_data == 8'h40) kspace_dn <= kspace_dn + 1;
		if (core.kbd_mouse_data == 8'hC0) kspace_up <= kspace_up + 1;
	end
	if (jstart && !core.minimig.USERIO1._sjoy2[5]) fire2_seen <= fire2_seen + 1;   // the joystick port (port 1 still has its own fire 2)
end
final $display("[tb] joystick fire 2 as Space: %0d down, %0d up, fire 2 seen by the Amiga %0d cycles  %s",
	kspace_dn, kspace_up, fire2_seen, (kspace_dn == 1 && kspace_up == 1 && fire2_seen == 0) ? "PASS" : "FAIL");

// firmware log (the pin also carries the CD32 pad select in CD32 mode)
assign uart_tx = core.soc_uart_tx;

amiganext_core core
(
	.clk_sys     (clk_sys),
	.clk_114     (clk_114),
	.sys_ntsc    (1'b0),
	.reset       (reset),
	.sram_a      (sram_a),
	.sram_dout   (sram_dout),
	.sram_dout_en(sram_dout_en),
	.sram_din    (sram_din),
	.sram_ce_n   (sram_ce_n),
	.sram_oe_n   (sram_oe_n),
	.sram_we_n   (sram_we_n),
	.sram_ub_n   (sram_ub_n),
	.sram_lb_n   (sram_lb_n),
	.sd_cs_n     (sd_cs_n),
	.sd_cs1_n    (sd_cs1_n),
	.sd_sclk     (sd_sclk),
	.sd_mosi     (sd_mosi),
	.sd_miso     (sd_miso),
	.ps2_clk_in  (ps2_clk_line),
	.ps2_dat_in  (ps2_dat_line),
	.ps2_clk_low (ps2_clk_low),
	.ps2_dat_low (ps2_dat_low),
	.keyb_row_n  (),
	.keyb_col_n  (7'h7F),
	.joy_pins    (tb_joy),
	.joy_sel     (),
	.buttons_n   (3'b111),
	.uart_tx     (),
	.osd_rgb     (osd_rgb),
	.osd_de      (osd_de),
	.osd_hs      (osd_hs),
	.osd_vs      (osd_vs),
	.vga_r       (),
	.vga_g       (),
	.vga_b       (),
	.vga_hs      (),
	.vga_vs      (),
	.audio_l     (),
	.audio_r     (),
	.pcm_l       (pcm_l),
	.pcm_r       (pcm_r),
	.pcm_ce      (pcm_ce),
	.misc        (misc),
	.pi_in       (pi_in),
	.pi_out      (pi_out),
	.pi_oe       (pi_oe)
);

wire [15:0] pcm_l, pcm_r;
wire  [7:0] misc;

hdmi_tx #(.VIDEO_RATE(28.375E6), .AUDIO_RATE(48000)) hdmi
(
	.clk     (clk_sys),
	.reset   (reset),
	.rgb     (osd_rgb),
	.de      (osd_de),
	.hs      (osd_hs),
	.vs      (osd_vs),
	.audio_ce(pcm_ce),
	.audio_l (aud_test ? aud_l_in : pcm_l),
	.audio_r (aud_test ? aud_r_in : pcm_r),
	.dvi_mode(misc[2]),
	.tmds0   (tmds0),
	.tmds1   (tmds1),
	.tmds2   (tmds2)
);

`ifdef AMIGA_AGA
// Pi memory board: the first accesses, for debugging
integer npi = 0;
reg pi_ack_d = 0;
always @(posedge clk_sys) begin
	pi_ack_d <= core.pi_ack_t;
	if (core.pi_ack_t != pi_ack_d && npi < 60) begin
		npi = npi + 1;
		$display("[pi] %s %06X u%b l%b w%04X r%04X", core.pi_we ? "wr" : "rd", {2'b01, core.pi_addr, 1'b0},
		         ~core.pi_u_n, ~core.pi_l_n, core.pi_wdata, core.pi_rdata);
	end
end

`endif

endmodule


// PS/2 mouse, clocked by clk_sys (28.375 MHz). Half a PS/2 clock = 1100 cycles (~12.9 kHz).
module ps2_mouse_model
(
	input      clk,
	input      line_clk, line_dat,    // wired-AND bus as seen on the wire
	output reg clk_low = 0, dat_low = 0
);
localparam HB = 1100;
localparam PKT = 141875;              // 5 ms
integer ncmd = 0, npkt = 0;
reg [7:0]  q [0:15];
reg [3:0]  qr = 0, qw = 0;
integer    cyc = 0;
integer    st = 0, cnt = 0, bitn = 0, inh = 0, gap = 0, pkt_t = 0;
reg [10:0] sh = 0;
reg [7:0]  rx = 0;
reg        streaming = 0;
reg        rx_wait = 0;

task push(input [7:0] b); begin q[qw] = b; qw = qw + 1; end endtask

always @(posedge clk) begin
	// host inhibit / request to send: clock held low by the host
	if (!line_clk && !clk_low) inh = inh + 1; else if (line_clk) inh = 0;
	if (gap) gap = gap - 1;
	if (streaming) pkt_t = pkt_t + 1;
	cyc = cyc + 1;
	case (st)
	0: begin                                          // idle
		if (inh > 1500) begin st = 10; end            // host wants to talk (or inhibits)
		else if (qr != qw && gap == 0 && line_clk) begin
			sh = {1'b1, ~^q[qr], q[qr], 1'b0};       // stop, odd parity, data, start
			qr = qr + 1; bitn = 0; cnt = 0; st = 1;
			dat_low = ~sh[0];
		end
		else if (streaming && qr == qw && pkt_t >= PKT) begin
			pkt_t = 0;
			push(8'h08 | ((npkt >= 10 && npkt < 20) ? 8'h01 : 8'h00));
			push(8'd5); push(8'd3);
			npkt = npkt + 1;
		end
	end
	// device -> host: data set while clock high, host samples on falling edge
	1: if ((cnt = cnt + 1) == HB / 2) begin clk_low = 1; cnt = 0; st = 2; end
	2: if ((cnt = cnt + 1) == HB) begin clk_low = 0; cnt = 0; st = 3; end
	3: if ((cnt = cnt + 1) == HB / 2) begin
		cnt = 0; bitn = bitn + 1;
		if (bitn == 11) begin dat_low = 0; st = 0; gap = 2 * HB; end
		else begin sh = sh >> 1; dat_low = ~sh[0]; st = 1; end
	   end
	// host -> device: wait for the clock to be released with data low (start bit)
	10: if (line_clk) begin
		if (!line_dat) begin st = 11; cnt = 0; bitn = 0; rx = 0; end
		else st = 0;                              // only an inhibit
	    end
	11: if ((cnt = cnt + 1) == HB) begin clk_low = 1; cnt = 0; st = 12; end           // clock low
	12: if ((cnt = cnt + 1) == HB) begin clk_low = 0; cnt = 0; st = 13; end           // clock high
	13: if ((cnt = cnt + 1) == HB / 2) begin                                         // sample mid-high
		if (bitn < 8) rx[bitn] = line_dat;
		bitn = bitn + 1; cnt = 0;
		st = (bitn == 10) ? 14 : 11;
	    end
	14: begin dat_low = 1; st = 15; cnt = 0; end                            // ack bit
	15: if ((cnt = cnt + 1) == HB) begin clk_low = 1; cnt = 0; st = 16; end
	16: if ((cnt = cnt + 1) == HB) begin clk_low = 0; dat_low = 0; cnt = 0; st = 0; gap = 4 * HB;
		ncmd = ncmd + 1;
		qr = qw;                                      // a command cancels pending output
		case (rx)
		8'hFF: begin streaming = 0; push(8'hFA); push(8'hAA); push(8'h00); gap = 150000; end
		8'hF4: begin push(8'hFA); streaming = 1; pkt_t = 0; $display("[tb] ps2 mouse streaming from %0d ms", cyc / 28375); end
		8'hF5: begin push(8'hFA); streaming = 0; end
		8'hF2: begin push(8'hFA); push(8'h00); end
		default: push(8'hFA);
		endcase
	    end
	endcase
end
endmodule
