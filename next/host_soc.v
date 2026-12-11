// AmigaNext control processor.
//
// On MiSTer an ARM Linux program (Main_MiSTer) loads the Kickstart, feeds
// floppy tracks, sends configuration, drives the OSD and turns USB/PS2
// input into Amiga key codes.  The Next has no such processor, so this
// small PicoRV32 system (firmware in fw/) does the same jobs and talks to
// the Minimig core over the same 16-bit host port the ARM uses.
//
// Memory map
//   0x0000_0000  128 KB block RAM (code, data, stack), loaded from fw.hex
//   0x1000_0000  peripherals (32-bit registers, see below)
//
// GPL-3.0

module host_soc #(
	parameter FW_HEX = "fw.hex"
)(
	input             clk,          // clk_sys
	input             reset,

	// Minimig host port
	output reg        io_uio = 0,
	output reg        io_fpga = 0,
	output reg        io_osd = 0,
	output reg        io_strobe = 0,
	output reg [15:0] io_din = 0,
	input      [15:0] io_dout,
	input             io_wait,

	// Minimig keyboard / mouse
	output reg  [7:0] kbd_mouse_data = 0,
	output reg  [1:0] kbd_mouse_type = 0,
	output reg        kbd_mouse_level = 0,
	output reg  [2:0] mouse_buttons = 0,

	// SD card (SPI)
	output reg        sd_cs_n = 1,
	output reg        sd_card = 0,       // which SD card sd_cs_n selects: 0 = SD0, 1 = SD1
	output reg        sd_sclk = 0,
	output reg        sd_mosi = 1,
	input             sd_miso,

	// PS/2 (two channels: 0 keyboard, 1 mouse), open drain
	input       [1:0] ps2_clk_in,
	input       [1:0] ps2_dat_in,
	output reg  [1:0] ps2_clk_low = 0,
	output reg  [1:0] ps2_dat_low = 0,

	// Next membrane keyboard, joysticks, buttons
	input      [55:0] keyb_matrix,
	input       [5:0] joy_l,
	input       [5:0] joy_r,
	input       [2:0] buttons,      // {reset, multiface, divmmc}, 1 = pressed

	// misc
	output reg        uart_tx = 1,
	input             fdd_led,
	input             aga_build,
	output reg  [7:0] post_code = 0,
	output            trap,
	output reg  [7:0] misc = 0,      // [0] scanlines, [1] VGA 50 Hz only, ...
	output reg        pi_uart = 0,   // the UART goes to the Pi's serial console
	output reg        pi_enable = 0, // the Pi memory bridge may arm (the Pi program has been started)
	output reg  [1:0] cd_speed = 0,    // CD32 drive: 0 its own speed, 1 twice, 2 four times, 3 no waiting
	output reg  [2:0] cache_test = 0,  // 68020 turbo cache test: [0] no chip RAM, [1] no recent words, [2] no look-ahead
	output reg  [1:0] drive_snd = 0,   // floppy drive sounds: 0 off, 1 quiet, 2 loud
	output reg        ntsc_clk_en = 1, // NTSC screens run from the NTSC clock (else the PAL clock throughout)
	input      [31:0] hdmi_dbg,        // read 0x1F: [31:24] mode changes, [23:16] HDMI restarts, [15] own timing, [14] NTSC, [13] passing through, [12] changing, [11] interlaced out, [10:0] line length
	input      [31:0] hdmi_dbg_f,      // read 0x1E: [31] NTSC clock, [30:21] picture lines, [20:10] picture width in clk_sys
	output reg        hdmi_dbg_clr = 0, // write 0x1E bit 15: start counting again
	output reg  [3:0] pi_setup = 4'd9, // Pi link: clocks the pins settle before REQ, and from ACK to taking data
	output reg  [3:0] pi_latch = 4'd9,
	output reg        pi_use = 0,      // offer the Pi memory board to the Amiga (the firmware: only with the 1 MB fast RAM)
	output reg        pi_want64 = 0, // offer the Pi memory as the 64 MB board when the Pi program has it (else 4 MB)
	input       [2:0] pi_status,     // [0] Pi serial TX idle high (a Pi is there), [1] Pi memory program running, [2] with 64 MB

	// SRAM test port (A500 build, while the Amiga is halted)
	output reg        tst_req_t = 0,
	input             tst_ack_t,
	output reg [23:1] tst_addr = 0,
	output reg        tst_fast = 0,
	output reg        tst_we = 0,
	output reg [15:0] tst_wdata = 0,
	input      [15:0] tst_rdata,

	// CD32 (AGA build): Akiko host bridge and CD audio FIFO
	output reg  [3:0] ak_cs = 0,
	output reg        ak_wr = 0,
	output reg        ak_rd = 0,
	output reg [15:0] ak_din = 0,
	input      [15:0] ak_dout,
	input       [6:0] ak_status,
	output reg        cdda_wr = 0,
	output reg [15:0] cdda_din = 0,
	output reg        cdda_flush = 0,

	// joystick buttons remapped to keys by the firmware: raw state in, mask out
	input      [21:0] joy_raw,        // [21:11] right port, [10:0] left port (Minimig _joy bit order, 1 = pressed)
	output reg [21:0] joy_mask = 0,   // 1 = hide this input from the Amiga
	output reg [21:0] joy_inj = 0,    // 1 = press this input for the Amiga (a pad button moved to it)

	// video options: [1:0] scanlines (0 off, 1 25 %, 2 50 %, 3 75 %), [2] HDMI fit
	// all 754 pixels, [8:3] HDMI crop start (17 = centred), [9] status boxes
	output reg [15:0] video_cfg = 16'h0288
);

// ---------------------------------------------------------------- CPU
wire        mem_valid, mem_instr;
reg         mem_ready;
wire [31:0] mem_addr, mem_wdata;
wire  [3:0] mem_wstrb;
reg  [31:0] mem_rdata;

picorv32 #(
	.COMPRESSED_ISA    (1),          // RV32C: the firmware is ~25 % smaller
	.ENABLE_COUNTERS   (1),
	.ENABLE_COUNTERS64 (0),
	.ENABLE_REGS_16_31 (1),
	.ENABLE_REGS_DUALPORT(1),
	.BARREL_SHIFTER    (1),
	.ENABLE_MUL        (1),
	.ENABLE_DIV        (0),   // divides are done in the firmware (fw/lib.c)
	.CATCH_MISALIGN    (0),
	.CATCH_ILLINSN     (0),
	.PROGADDR_RESET    (32'h0000_0000),
	.STACKADDR         (32'h0001_8000)
) cpu (
	.clk       (clk),
	.resetn    (~reset),
	.trap      (trap),
	.mem_valid (mem_valid),
	.mem_instr (mem_instr),
	.mem_ready (mem_ready),
	.mem_addr  (mem_addr),
	.mem_wdata (mem_wdata),
	.mem_wstrb (mem_wstrb),
	.mem_rdata (mem_rdata),
	.mem_la_read(), .mem_la_write(), .mem_la_addr(), .mem_la_wdata(), .mem_la_wstrb(),
	.pcpi_valid(), .pcpi_insn(), .pcpi_rs1(), .pcpi_rs2(),
	.pcpi_wr(1'b0), .pcpi_rd(32'd0), .pcpi_wait(1'b0), .pcpi_ready(1'b0),
	.irq(32'd0), .eoi(),
	.trace_valid(), .trace_data()
);

// ---------------------------------------------------------------- RAM
// 32768 words: the 32 block RAMs a 96 KB memory already took hold 128 KB
(* ram_style = "block" *) reg [31:0] ram [0:32767];
initial $readmemh(FW_HEX, ram);

wire        sel_ram = (mem_addr[31:28] == 4'h0);
wire        sel_io  = (mem_addr[31:28] == 4'h1);
reg  [31:0] ram_q;
reg         ram_ack = 0;

always @(posedge clk) begin
	ram_ack <= 0;
	if (mem_valid & sel_ram & ~ram_ack & ~mem_ready) begin
		if (mem_wstrb[0]) ram[mem_addr[16:2]][ 7: 0] <= mem_wdata[ 7: 0];
		if (mem_wstrb[1]) ram[mem_addr[16:2]][15: 8] <= mem_wdata[15: 8];
		if (mem_wstrb[2]) ram[mem_addr[16:2]][23:16] <= mem_wdata[23:16];
		if (mem_wstrb[3]) ram[mem_addr[16:2]][31:24] <= mem_wdata[31:24];
		ram_ack <= 1;
	end
	ram_q <= ram[mem_addr[16:2]];
end

// ---------------------------------------------------------------- PS/2
wire [7:0] ps2_byte [0:1];
wire [1:0] ps2_stb;

ps2_rx ps2k (.clk(clk), .ps2_clk(ps2_clk_in[0]), .ps2_dat(ps2_dat_in[0]), .data(ps2_byte[0]), .strobe(ps2_stb[0]));
ps2_rx ps2m (.clk(clk), .ps2_clk(ps2_clk_in[1]), .ps2_dat(ps2_dat_in[1]), .data(ps2_byte[1]), .strobe(ps2_stb[1]));

reg [7:0] fifo [0:1][0:15];
reg [3:0] fifo_wp [0:1];
reg [3:0] fifo_rp [0:1];
initial begin fifo_wp[0] = 0; fifo_wp[1] = 0; fifo_rp[0] = 0; fifo_rp[1] = 0; end

// ---------------------------------------------------------------- timers
reg [31:0] ms = 0;
reg [14:0] ms_div = 0;
always @(posedge clk) begin
	if (ms_div == 15'd28374) begin ms_div <= 0; ms <= ms + 1'd1; end
	else ms_div <= ms_div + 1'd1;
end

// ---------------------------------------------------------------- SPI
reg  [7:0] spi_div = 8'd35;        // 28.375 / (2*(35+1)) ~ 394 kHz
reg  [7:0] spi_cnt = 0;
reg  [7:0] spi_sr = 0;
reg  [3:0] spi_bits = 0;
reg        spi_busy = 0;

// SPI burst receive (SD data blocks): the engine clocks out 0xFF bytes back
// to back and packs them into 32-bit words (first byte in bits 7:0) that the
// CPU reads from register 0x18; a read waits until a word is ready.
reg  [9:0] burst_n = 0;          // bytes still to clock
reg  [1:0] bidx = 0;
reg [31:0] bacc = 0, bout = 0;
reg        bout_v = 0, bpend = 0;
// CRC16 (CCITT, as SD data blocks carry) over every bit of the burst: a block
// received whole with its two CRC bytes leaves 0
reg [15:0] bcrc = 0;

// ---------------------------------------------------------------- UART (115200 8N1)
reg  [9:0] uart_sr = 10'h3FF;
reg  [3:0] uart_n = 0;
reg  [7:0] uart_div = 0;           // 28.375 MHz / 246 = 115346 baud
wire       uart_busy = (uart_n != 0);

// ---------------------------------------------------------------- host port
reg  [2:0] hst = 0;
reg [15:0] host_rdata = 0;

// ---------------------------------------------------------------- bus
wire [5:0] reg_a = mem_addr[7:2];

// ---------------------------------------------------------------- the Pi's console, received (115200 8N1)
// What the Pi says (pi_status[0] is its TXD, synchronised): 63 bytes wait
// for the firmware, which reads them at 0x20; more than that are dropped.
reg  [7:0] prx_fifo [0:63];
reg  [5:0] prx_wp = 0, prx_rp = 0;
reg  [7:0] prx_div = 0;
reg  [3:0] prx_n = 0;                // 10: the start bit, 9-2: data, 1: stop
reg  [7:0] prx_sr = 0;
reg        prx_d = 1;
wire       prx_in = pi_status[0];
always @(posedge clk) begin
	prx_d <= prx_in;
	if (prx_n == 4'd0) begin
		if (prx_d & ~prx_in) begin prx_n <= 4'd10; prx_div <= 8'd122; end   // to the middle of the start bit
	end
	else if (prx_div == 8'd0) begin
		prx_div <= 8'd245;
		prx_n   <= prx_n - 4'd1;
		if (prx_n == 4'd10) begin if (prx_in) prx_n <= 4'd0; end            // a glitch, not a start bit
		else if (prx_n == 4'd1) begin
			if (prx_in && (prx_wp + 6'd1) != prx_rp) begin prx_fifo[prx_wp] <= prx_sr; prx_wp <= prx_wp + 6'd1; end
		end
		else prx_sr <= {prx_in, prx_sr[7:1]};
	end
	else prx_div <= prx_div - 8'd1;
end
reg        io_ack = 0;
reg [31:0] mem_rdata_io = 0;

integer ch;

always @(posedge clk) begin
	io_ack    <= 0;
	io_strobe <= 0;
	ak_wr     <= 0;
	ak_rd     <= 0;
	cdda_wr   <= 0;
	cdda_flush <= 0;

	// PS/2 receive into FIFOs
	for (ch = 0; ch < 2; ch = ch + 1)
		if (ps2_stb[ch] && (fifo_wp[ch] + 4'd1) != fifo_rp[ch]) begin
			fifo[ch][fifo_wp[ch]] <= ps2_byte[ch];
			fifo_wp[ch] <= fifo_wp[ch] + 4'd1;
		end

	// SPI engine (mode 0)
	if (spi_busy) begin
		if (spi_cnt == spi_div) begin
			spi_cnt <= 0;
			if (!sd_sclk) begin
				sd_sclk <= 1;
				spi_sr  <= {spi_sr[6:0], sd_miso};
				if (bpend) bcrc <= {bcrc[14:0], 1'b0} ^ ((bcrc[15] ^ sd_miso) ? 16'h1021 : 16'h0000);
			end
			else begin
				sd_sclk <= 0;
				if (spi_bits == 4'd7) spi_busy <= 0;
				else begin
					spi_bits <= spi_bits + 4'd1;
					sd_mosi  <= spi_sr[7];
				end
			end
		end
		else spi_cnt <= spi_cnt + 8'd1;
	end

	// burst: capture the finished byte, start the next one
	if (bpend && !spi_busy) begin
		bpend <= 0;
		if (bidx == 2'd3 || burst_n == 0) begin
			// a full word, or the last bytes of the burst
			bout   <= (bidx == 2'd0) ? {24'd0, spi_sr} :
			          (bidx == 2'd1) ? {16'd0, spi_sr, bacc[7:0]} :
			          (bidx == 2'd2) ? {8'd0, spi_sr, bacc[15:0]} : {spi_sr, bacc[23:0]};
			bout_v <= 1;
			bidx   <= 0;
		end
		else begin
			bacc[bidx*8 +: 8] <= spi_sr;
			bidx <= bidx + 2'd1;
		end
	end
	else if (!bpend && !spi_busy && burst_n != 0 && (!bout_v || (bidx != 2'd3 && burst_n != 10'd1))) begin
		spi_sr <= 8'hFF; sd_mosi <= 1'b1;
		spi_bits <= 0; spi_cnt <= 0; spi_busy <= 1;
		bpend <= 1;
		burst_n <= burst_n - 10'd1;
	end

	// UART
	if (uart_busy) begin
		if (uart_div == 8'd245) begin
			uart_div <= 0;
			uart_tx  <= uart_sr[0];
			uart_sr  <= {1'b1, uart_sr[9:1]};
			uart_n   <= uart_n - 4'd1;
		end
		else uart_div <= uart_div + 8'd1;
	end

	// host port word transfer: strobe, wait for the core, latch its reply
	case (hst)
		1: hst <= 2;
		2: hst <= 3;
		3: if (~io_wait) begin host_rdata <= io_dout; hst <= 4; end
		4: begin hst <= 0; io_ack <= 1; end
		default: ;
	endcase

	if (mem_valid & sel_io & ~io_ack & ~mem_ready & (hst == 0) & ~(~|mem_wstrb & (reg_a == 6'h18) & ~bout_v)) begin
		if (|mem_wstrb) begin
			case (reg_a)
				6'h00: {io_osd, io_fpga, io_uio} <= mem_wdata[2:0];
				6'h01: begin io_din <= mem_wdata[15:0]; io_strobe <= 1; hst <= 1; end
				6'h02: if (!spi_busy) begin
				           spi_sr <= mem_wdata[7:0]; sd_mosi <= mem_wdata[7];
				           spi_bits <= 0; spi_cnt <= 0; spi_busy <= 1;
				       end
				6'h03: begin sd_cs_n <= mem_wdata[0]; sd_card <= mem_wdata[1]; spi_div <= mem_wdata[15:8]; end
				6'h08: begin
				           kbd_mouse_data  <= mem_wdata[7:0];
				           kbd_mouse_type  <= mem_wdata[9:8];
				           kbd_mouse_level <= ~kbd_mouse_level;
				       end
				6'h09: mouse_buttons <= mem_wdata[2:0];
				6'h0A: {ps2_dat_low, ps2_clk_low} <= mem_wdata[3:0];
				6'h0B: if (!uart_busy) begin uart_sr <= {1'b1, mem_wdata[7:0], 1'b0}; uart_n <= 4'd10; uart_div <= 0; end
				6'h0C: misc <= mem_wdata[7:0];
				6'h1D: begin pi_uart <= mem_wdata[0]; pi_enable <= mem_wdata[1]; pi_want64 <= mem_wdata[2]; pi_use <= mem_wdata[3]; pi_setup <= mem_wdata[11:8]; pi_latch <= mem_wdata[15:12]; end
				6'h12: post_code <= mem_wdata[7:0];
				6'h0F: {tst_fast, tst_addr} <= {mem_wdata[24], mem_wdata[23:1]};   // byte address, [24] fast block
				6'h10: begin tst_wdata <= mem_wdata[15:0]; tst_we <= 1; tst_req_t <= ~tst_req_t; end
				6'h11: begin tst_we <= 0; tst_req_t <= ~tst_req_t; end
				6'h18: begin burst_n <= mem_wdata[9:0]; bidx <= 0; bout_v <= 0; bcrc <= 0; end
				6'h19: joy_mask <= mem_wdata[21:0];
				6'h1F: joy_inj  <= mem_wdata[21:0];
				6'h1B: video_cfg <= mem_wdata[15:0];
				6'h1E: begin cd_speed <= mem_wdata[1:0]; cache_test <= mem_wdata[6:4]; drive_snd <= mem_wdata[9:8]; ntsc_clk_en <= ~mem_wdata[10]; hdmi_dbg_clr <= mem_wdata[15]; end
				6'h13: ak_cs <= mem_wdata[3:0];
				6'h14: begin ak_din <= mem_wdata[15:0]; ak_wr <= 1; end
				6'h16: begin cdda_din <= mem_wdata[15:0]; cdda_wr <= 1; end
				6'h17: cdda_flush <= 1;
				default: ;
			endcase
			// host data writes ack when the transfer finishes; SPI writes ack at once
			if (reg_a != 6'h01) io_ack <= 1;
		end
		else begin
			case (reg_a)
				6'h01: mem_rdata_io <= {16'd0, host_rdata};
				6'h02: mem_rdata_io <= {23'd0, spi_busy, spi_sr};
				6'h04: begin
				           mem_rdata_io <= (fifo_rp[0] != fifo_wp[0]) ? {23'd0, 1'b1, fifo[0][fifo_rp[0]]} : 32'd0;
				           if (fifo_rp[0] != fifo_wp[0]) fifo_rp[0] <= fifo_rp[0] + 4'd1;
				       end
				6'h05: begin
				           mem_rdata_io <= (fifo_rp[1] != fifo_wp[1]) ? {23'd0, 1'b1, fifo[1][fifo_rp[1]]} : 32'd0;
				           if (fifo_rp[1] != fifo_wp[1]) fifo_rp[1] <= fifo_rp[1] + 4'd1;
				       end
				6'h06: mem_rdata_io <= keyb_matrix[31:0];
				6'h07: mem_rdata_io <= {8'd0, keyb_matrix[55:32]};
				6'h0A: mem_rdata_io <= {28'd0, ps2_dat_in, ps2_clk_in};
				6'h0B: mem_rdata_io <= {31'd0, uart_busy};
				6'h0D: mem_rdata_io <= {11'd0, aga_build, fdd_led, buttons, 2'd0, joy_r, 2'd0, joy_l};
				6'h0E: mem_rdata_io <= ms;
				6'h10: mem_rdata_io <= {16'd0, tst_rdata};
				6'h11: mem_rdata_io <= {31'd0, tst_req_t ^ tst_ack_t};
				6'h14: begin mem_rdata_io <= {16'd0, ak_dout}; ak_rd <= 1; end   // the byte, then pop
				6'h15: mem_rdata_io <= {25'd0, ak_status};
				6'h18: begin mem_rdata_io <= bout; bout_v <= 0; end
				6'h1A: mem_rdata_io <= {10'd0, joy_raw};
				6'h1C: mem_rdata_io <= {31'd0, |bcrc};          // 1 = the last burst failed its CRC
				6'h1D: mem_rdata_io <= {29'd0, pi_status};
				6'h1E: mem_rdata_io <= hdmi_dbg_f;
				6'h1F: mem_rdata_io <= hdmi_dbg;
				6'h20: begin
				           mem_rdata_io <= (prx_rp != prx_wp) ? {23'd0, 1'b1, prx_fifo[prx_rp]} : 32'd0;
				           if (prx_rp != prx_wp) prx_rp <= prx_rp + 6'd1;
				       end
				default: mem_rdata_io <= 32'd0;
			endcase
			io_ack <= 1;
		end
	end
end

always @(*) begin
	mem_ready = ram_ack | io_ack;
	mem_rdata = sel_ram ? ram_q : mem_rdata_io;
end

endmodule
