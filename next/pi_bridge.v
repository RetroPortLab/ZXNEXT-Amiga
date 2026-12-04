// AmigaNext Pi memory: the Next's Raspberry Pi Zero (accelerator header) as
// a 4 MB Zorro II memory board for the AGA core's 68020.
//
// The Pi runs a bare-metal program (pi/ in this repository) that keeps the
// 4 MB in its own RAM and answers requests on its GPIO pins.  The Pi's GPIO
// n is the FPGA's accel_io[n].
//
//   GPIO  0-13  AD13:0 } word address bits 16:1, then data (both directions)
//   GPIO 26-27  AD15:14 }
//   GPIO 14-15  left alone: the Pi's serial console (the firmware starts
//               the Pi program through it; amiganext_core drives GPIO 15)
//   GPIO 16-20  A21:A17, from the FPGA
//   GPIO 21-22  command, from the FPGA: 0 read, 1 write low byte (LDS),
//               2 write high byte (UDS), 3 write word
//   GPIO 23     REQ, from the FPGA: toggles once per step
//   GPIO 24     ACK, from the Pi: copies REQ when the Pi has done the step
//   GPIO 25     READY, from the Pi: high while the program runs (pulled
//               down on the FPGA side, so NextPi or no Pi reads as absent)
//
// Write: FPGA puts address + command on the pins, toggles REQ, waits for
//        ACK; puts the data on AD, toggles REQ, waits for ACK.
// Read:  address step as for a write; FPGA lets go of AD, toggles REQ; the
//        Pi drives the data on AD and acknowledges; FPGA latches the data
//        (the CPU continues here), toggles REQ; the Pi lets go of AD and
//        acknowledges.  Only one side ever drives AD at a time.
//
// The FPGA drives nothing until the firmware has enabled the bridge and the
// Pi program has announced itself (eight pulses on READY, then high).  A step that takes longer
// than about 300 ms (the Pi program stopped; Linux on the Pi can pause it
// for some milliseconds now and then) ends the access with $FFFF and turns
// the bridge off until the next reset.
//
// GPL-3.0

module pi_bridge
(
	input             clk,          // clk_sys
	input             reset,        // Amiga reset: re-arms after a timeout

	// CPU side (toggle handshake, as the SRAM port)
	input             req_t,
	output reg        ack_t = 0,
	input      [21:1] addr,         // within the 4 MB board
	input             we,
	input             u_n,
	input             l_n,
	input      [15:0] wdata,
	output reg [15:0] rdata = 16'hFFFF,
	input             enable,       // from the firmware: it has started the Pi program
	output            present,      // Pi program running: offer the board

	// accelerator header
	input      [27:0] pi_in,
	output     [27:0] pi_out,
	output     [27:0] pi_oe
);

// ------------------------------------------------------------------ inputs
reg  [2:0] ready_s = 0, ack_s = 0;
reg [15:0] ad_s1 = 0, ad_s2 = 0;
always @(posedge clk) begin
	ready_s <= {ready_s[1:0], pi_in[25]};
	ack_s   <= {ack_s[1:0],   pi_in[24]};
	ad_s1   <= {pi_in[27:26], pi_in[13:0]};
	ad_s2   <= ad_s1;
end

reg  dead = 0;                       // timed out: off until reset

// The Pi's own system (AlpineNext's SPI link, NextPi's audio) may drive any
// of these pins, so READY being high is not enough.  The bridge arms only
// after the firmware has enabled it and the Pi program has then announced
// itself with eight pulses on READY; READY must stay high after that.
reg [3:0] pulses = 0;
always @(posedge clk) begin
	if (!enable) pulses <= 0;
	else if (ready_s[1] & ~ready_s[2] & ~pulses[3]) pulses <= pulses + 1'd1;
end
wire on   = enable & pulses[3] & ready_s[2] & ready_s[1] & ~dead;
assign present = on;

// ------------------------------------------------------------------ outputs
reg [15:0] ad_o  = 0;
reg        ad_oe = 0;
reg  [4:0] ah_o  = 0;
reg  [1:0] cmd_o = 0;
reg        req_o = 0;

assign pi_out = {ad_o[15:14], 2'b00, req_o, cmd_o, ah_o, 2'b00, ad_o[13:0]};
assign pi_oe  = on ? {{2{ad_oe}}, 2'b00, 8'hFF, 2'b00, {14{ad_oe}}} : 28'd0;

// ------------------------------------------------------------------ steps
localparam S_IDLE = 3'd0, S_ADDR = 3'd1, S_WDATA = 3'd2, S_RLATCH = 3'd3,
           S_RDATA = 3'd4, S_RREL = 3'd5, S_SETUP = 3'd6;

reg  [2:0] st = S_IDLE, st_next = S_IDLE;
reg  [3:0] setup = 0;
reg [23:0] tmo = 0;                  // 2^23 / 28.375 MHz = 296 ms
reg        is_read = 0;
reg [15:0] wd = 0;
wire       acked = (ack_s[2] == req_o) && (ack_s[1] == req_o);

// toggle REQ after the pins have been stable for a few clocks
task step(input [2:0] nxt);
	begin
		setup   <= 4'd9;                 // about 350 ns: the header's lines settle before REQ moves
		st      <= S_SETUP;
		st_next <= nxt;
	end
endtask

always @(posedge clk) begin
	if (reset) begin
		dead <= 0;
	end

	if (!on) begin
		// absent or stopped: answer every access at once with $FFFF
		ad_oe <= 0;
		st    <= S_IDLE;
		if (req_t != ack_t) begin rdata <= 16'hFFFF; ack_t <= req_t; end
		// keep REQ equal to what the Pi will copy, from its first look
		req_o <= pi_in[24];
	end
	else begin
		if (st != S_IDLE && st != S_SETUP && st != S_RLATCH) tmo <= tmo + 1'd1; else tmo <= 0;
		if (&tmo) begin
			dead  <= 1;
			ad_oe <= 0;
			st    <= S_IDLE;
			if (req_t != ack_t) begin rdata <= 16'hFFFF; ack_t <= req_t; end
		end
		else case (st)
		S_IDLE: if (req_t != ack_t) begin
			is_read <= ~we;
			wd      <= wdata;
			ad_o    <= addr[16:1];
			ah_o    <= addr[21:17];
			cmd_o   <= we ? {~u_n, ~l_n} : 2'b00;
			ad_oe   <= 1;
			step(S_ADDR);
		end
		S_SETUP: begin
			// pins settle before REQ moves (and the Pi stops driving AD
			// before the FPGA drives it again: it acknowledged that first)
			if (setup != 0) setup <= setup - 1'd1;
			else begin req_o <= ~req_o; st <= st_next; end
		end
		S_ADDR: if (acked) begin
			if (is_read) begin
				ad_oe <= 0;                // the Pi drives AD next
				step(S_RDATA);
			end
			else begin
				ad_o <= wd;
				step(S_WDATA);
			end
		end
		S_WDATA: if (acked) begin
			ack_t <= req_t;
			st    <= S_IDLE;
		end
		S_RDATA: if (acked) begin
			// the Pi turns its AD pins on only just before ACK (the last of
			// them one register write earlier): give them about 350 ns more
			setup <= 4'd9;
			st    <= S_RLATCH;
		end
		S_RLATCH: begin
			if (setup != 0) setup <= setup - 1'd1;
			else begin
				rdata <= ad_s2;
				ack_t <= req_t;            // the CPU carries on
				step(S_RREL);
			end
		end
		S_RREL: if (acked) begin
			st <= S_IDLE;                  // the Pi has let go of AD
		end
		default: st <= S_IDLE;
		endcase
	end
end

endmodule
