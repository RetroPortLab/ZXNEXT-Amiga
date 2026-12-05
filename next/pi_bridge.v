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
// Read streams.  A read's address step is followed by a step whose command
// says which of two streams the address belongs to (1 or 2; 0 there is the
// single read of the first version of this link).  The Pi then keeps AD and
// sends the next word of stream 1 or 2 for every further step with command
// 1 or 2, until a step with command 0, at which it lets go of AD.  The
// bridge uses stream 1 for instruction fetches and stream 2 for data: after
// each word it asks for the next one of that stream at once and keeps it, so
// a program running from this memory finds the next word of its code, and
// the second half of a long word, already here.  A write, or a read from
// somewhere else, first ends the streams (one step), then goes as above; a
// write to a word that is held here drops it.
//
// Writes wait in a queue of sixteen: the CPU carries on as soon as its write
// is in the queue, and the steps follow behind it.  A read that needs the
// pins waits until the queue is empty, so it sees every write before it; a
// read of a word held here does not wait (a write drops the held word of its
// address when it enters the queue, and a word of that address that is on
// its way from the Pi at that moment is not kept).
//
// Pages.  The pins carry 21 address bits: 4 MB.  A program with more memory
// (64 MB: 25 bits) keeps the upper bits as a page, set by an address step
// (command 0) with the page number on the address pins and then a step with
// command 3, in which nobody drives AD.  The bridge sends that only when an
// access needs another page than the last one it sent; the streams go on
// from one page into the next on their own.
//
// The FPGA drives nothing until the firmware has enabled the bridge and the
// Pi program has announced itself (pulses on READY, then high: eight from a
// program that knows single reads only, twelve with streams, fifteen with
// streams and 64 MB).  A step that
// takes longer than about 2.4 s (the Pi program stopped; Linux on the Pi can
// pause it now and then, for milliseconds or, rarely, much longer) ends the
// access with $FFFF and turns the bridge off until the next reset.
//
// GPL-3.0

module pi_bridge
(
	input             clk,          // clk_sys
	input             reset,        // Amiga reset: re-arms after a timeout

	// CPU side (toggle handshake, as the SRAM port)
	input             req_t,
	output reg        ack_t = 0,
	input      [25:1] addr,         // within the board: 64 MB, or 4 MB (A21:A1) with a program that has no pages
	input             we,
	input             u_n,
	input             l_n,
	input      [15:0] wdata,
	input             fetch,        // a read: an instruction fetch (stream 1), not data (stream 2)
	output reg [15:0] rdata = 16'hFFFF,
	input             enable,       // from the firmware: it has started the Pi program
	input       [3:0] setup_n,      // clocks the pins settle before REQ moves (9: about 350 ns)
	input       [3:0] latch_n,      // clocks from ACK to taking the Pi's data (9)
	output            present,      // Pi program running: offer the board
	output            big,          // that program has 64 MB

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
// itself with at least eight pulses on READY, once READY has stayed high for
// 144 us (the pulses are much shorter); READY must stay high after that.
// Twelve pulses or more: the program knows read streams.
reg  [3:0] pulses = 0;
reg [12:0] high_t = 0;
reg        armed = 0, streams = 0, pages = 0;
always @(posedge clk) begin
	if (!enable) begin pulses <= 0; high_t <= 0; armed <= 0; end
	else begin
		if (ready_s[1] & ~ready_s[2] & ~&pulses) pulses <= pulses + 1'd1;
		if (!ready_s[2]) high_t <= 0;
		else if (!high_t[12]) high_t <= high_t + 1'd1;
		if (!armed && pulses[3] && high_t[12]) begin armed <= 1; streams <= (pulses >= 4'd12); pages <= (pulses >= 4'd14); end
	end
end
wire on   = enable & armed & ready_s[2] & ready_s[1] & ~dead;
assign present = on;
assign big     = pages;

// ------------------------------------------------------------------ outputs
reg [15:0] ad_o  = 0;
reg        ad_oe = 0;
reg  [4:0] ah_o  = 0;
reg  [1:0] cmd_o = 0;
reg        req_o = 0;

assign pi_out = {ad_o[15:14], 2'b00, req_o, cmd_o, ah_o, 2'b00, ad_o[13:0]};
assign pi_oe  = on ? {{2{ad_oe}}, 2'b00, 8'hFF, 2'b00, {14{ad_oe}}} : 28'd0;

// ------------------------------------------------------------------ steps
localparam S_IDLE = 4'd0, S_ADDR = 4'd1, S_WDATA = 4'd2, S_RLATCH = 4'd3,
           S_RDATA = 4'd4, S_RREL = 4'd5, S_SETUP = 4'd6, S_STRM = 4'd7,
           S_REL = 4'd8, S_PF = 4'd9, S_PLATCH = 4'd10, S_PGA = 4'd11, S_PGC = 4'd12;

reg  [3:0] st = S_IDLE, st_next = S_IDLE;
reg  [3:0] setup = 0;
reg [25:0] tmo = 0;                  // 2^26 / 28.375 MHz = 2.4 s
reg        cpu_op = 0;               // the steps in hand are a read the CPU waits for
reg        is_read = 0;
reg [15:0] wd = 0;
reg [25:1] a_q = 0;
reg  [3:0] page_q = 0;              // the page the Pi program has (0 when it starts)
reg  [1:0] cmd_q = 0;
reg        cur = 0;                  // stream of the step in hand: 0 fetches, 1 data
wire       acked = (ack_s[2] == req_o) && (ack_s[1] == req_o);

// read streams
reg        strm_on = 0;              // the Pi has AD: only stream steps and the ending step may follow
reg  [1:0] pv = 0;                   // the Pi has a next address for the stream
reg [25:1] ptr0 = 0, ptr1 = 0;       // and this is it
reg  [1:0] bv = 0;                   // a word of the stream is held here
reg [25:1] ba0 = 0, ba1 = 0;         // its address
reg [15:0] bd0 = 0, bd1 = 0;

wire pend = (req_t != ack_t);

// write queue: {command, address, data}
localparam WB = 4;
(* ram_style = "distributed" *) reg [42:0] wq [0:(1 << WB) - 1];
reg  [WB:0] wq_w = 0, wq_r = 0;
wire        wq_empty = (wq_w == wq_r);
wire        wq_full  = (wq_w[WB-1:0] == wq_r[WB-1:0]) && (wq_w[WB] != wq_r[WB]);
wire [42:0] wq_q     = wq[wq_r[WB-1:0]];
wire        w_take   = on && !(&tmo) && pend && we && !wq_full;
always @(posedge clk) if (w_take) wq[wq_w[WB-1:0]] <= {~u_n, ~l_n, addr, wdata};

reg         pf_fly = 0;              // a word of stream 'cur' is on its way
reg         drop = 0;                // and its address has been written since: not kept
wire        w_pf   = w_take && (cur ? ptr1 : ptr0) == addr;
wire hit0 = bv[0] && ba0 == addr, hit1 = bv[1] && ba1 == addr;
wire idle = (st == S_IDLE) || (st == S_STRM);

// toggle REQ after the pins have been stable for a few clocks
task step(input [3:0] nxt);
	begin
		setup   <= setup_n;              // the header's lines settle before REQ moves
		st      <= S_SETUP;
		st_next <= nxt;
	end
endtask

// the same for a step that changes no pin but REQ: nothing to settle
task step_now(input [3:0] nxt);
	begin
		setup   <= 4'd0;
		st      <= S_SETUP;
		st_next <= nxt;
	end
endtask

// the address step of the access in hand, or first the step that sets its page
task go(input [25:1] a, input [1:0] c);
	begin
		ad_oe <= 1;
		if (pages && a[25:22] != page_q) begin
			ad_o  <= {12'd0, a[25:22]};
			ah_o  <= 5'd0;
			cmd_o <= 2'b00;
			step(S_PGA);
		end
		else begin
			ad_o  <= a[16:1];
			ah_o  <= a[21:17];
			cmd_o <= c;
			step(S_ADDR);
		end
	end
endtask

task stop;
	begin
		ad_oe   <= 0;
		page_q  <= 0;
		st      <= S_IDLE;
		cpu_op  <= 0;
		wq_r    <= wq_w;                 // writes still waiting are lost with the link
		pf_fly  <= 0;
		drop    <= 0;
		strm_on <= 0;
		pv      <= 0;
		bv      <= 0;
		if (pend) begin rdata <= 16'hFFFF; ack_t <= req_t; end
	end
endtask

always @(posedge clk) begin
	if (reset) begin
		dead <= 0;
	end

	if (!on) begin
		// absent or stopped: answer every access at once with $FFFF
		stop;
		// keep REQ equal to what the Pi will copy, from its first look
		req_o <= pi_in[24];
	end
	else begin
		if (!idle && st != S_SETUP && st != S_RLATCH && st != S_PLATCH) tmo <= tmo + 1'd1; else tmo <= 0;

		// a read of a word that is held here: at once, whatever the steps are doing
		if (pend && !cpu_op && !we && (hit0 | hit1)) begin
			rdata <= hit0 ? bd0 : bd1;
			ack_t <= req_t;
			if (hit0) bv[0] <= 0; else bv[1] <= 0;
		end

		if (&tmo) begin
			dead <= 1;
			stop;
		end
		else case (st)
		S_IDLE, S_STRM: begin
			if (!wq_empty) begin
				// the oldest write in the queue
				is_read <= 0;
				wd      <= wq_q[15:0];
				a_q     <= wq_q[40:16];
				cmd_q   <= wq_q[42:41];
				wq_r    <= wq_r + 1'd1;
				if (strm_on) begin
					cmd_o <= 2'b00;            // end the streams: the Pi lets go of AD
					step(S_REL);
				end
				else go(wq_q[40:16], wq_q[42:41]);
			end
			else if (pend && !cpu_op && !we && !(hit0 | hit1)) begin
				// a read that needs the pins
				cpu_op  <= 1;
				is_read <= 1;
				a_q     <= addr;
				cmd_q   <= 2'b00;
				cur     <= ~fetch;
				if (strm_on) begin
					cmd_o <= 2'b00;
					step(S_REL);
				end
				else go(addr, 2'b00);
			end
			else if (st == S_STRM && !pend) begin
				// nothing to do: fetch the next word of a stream whose word has been taken
				// (the command pins already say which stream if it is the one of the last step)
				if (pv[0] && !bv[0])      begin cur <= 0; cmd_o <= 2'd1; pf_fly <= 1; drop <= 0; if (cmd_o == 2'd1) step_now(S_PF); else step(S_PF); end
				else if (pv[1] && !bv[1]) begin cur <= 1; cmd_o <= 2'd2; pf_fly <= 1; drop <= 0; if (cmd_o == 2'd2) step_now(S_PF); else step(S_PF); end
			end
		end
		S_SETUP: begin
			// pins settle before REQ moves (and the Pi stops driving AD
			// before the FPGA drives it again: it acknowledged that first)
			if (setup != 0) setup <= setup - 1'd1;
			else begin req_o <= ~req_o; st <= st_next; end
		end
		S_REL: if (acked) begin
			strm_on <= 0;                  // the Pi has let go of AD: now the address
			go(a_q, cmd_q);
		end
		S_PGA: if (acked) begin
			cmd_o <= 2'b11;                // this address is the page (AD stays the FPGA's)
			step(S_PGC);
		end
		S_PGC: if (acked) begin
			page_q <= a_q[25:22];
			ad_o   <= a_q[16:1];
			ah_o   <= a_q[21:17];
			cmd_o  <= cmd_q;
			step(S_ADDR);
		end
		S_ADDR: if (acked) begin
			if (is_read) begin
				ad_oe <= 0;                // the Pi drives AD next
				cmd_o <= streams ? (cur ? 2'd2 : 2'd1) : 2'd0;
				step(S_RDATA);
			end
			else begin
				ad_o <= wd;
				step(S_WDATA);
			end
		end
		S_WDATA: if (acked) begin
			st     <= S_IDLE;              // the CPU went on when the write entered the queue
		end
		S_RDATA: if (acked) begin
			// the Pi turns its AD pins on only just before ACK (the last of
			// them one register write earlier): give them about 350 ns more
			setup <= latch_n;
			st    <= S_RLATCH;
		end
		S_RLATCH: begin
			if (setup != 0) setup <= setup - 1'd1;
			else begin
				rdata  <= ad_s2;
				ack_t  <= req_t;           // the CPU carries on
				cpu_op <= 0;
				if (streams) begin
					// the Pi keeps AD and has the next address of this stream
					strm_on <= 1;
					pv[cur] <= 1;
					bv[cur] <= 0;
					if (cur) ptr1 <= a_q + 1'd1; else ptr0 <= a_q + 1'd1;
					st <= S_STRM;
				end
				else step(S_RREL);
			end
		end
		S_RREL: if (acked) begin
			st <= S_IDLE;                  // the Pi has let go of AD
		end
		S_PF: if (acked) begin
			setup <= latch_n;
			st    <= S_PLATCH;
		end
		S_PLATCH: begin
			if (setup != 0) setup <= setup - 1'd1;
			else begin
				if (cur) begin bd1 <= ad_s2; ba1 <= ptr1; ptr1 <= ptr1 + 1'd1; bv[1] <= ~(drop | w_pf); end
				else     begin bd0 <= ad_s2; ba0 <= ptr0; ptr0 <= ptr0 + 1'd1; bv[0] <= ~(drop | w_pf); end
				pf_fly <= 0;
				drop   <= 0;
				st     <= S_STRM;
			end
		end
		default: st <= S_IDLE;
		endcase

		// a write enters the queue: the CPU carries on
		if (w_take) begin
			wq_w  <= wq_w + 1'd1;
			ack_t <= req_t;
			if (hit0) bv[0] <= 0;              // a held word that is being written is no longer right
			if (hit1) bv[1] <= 0;
			if (pf_fly && w_pf) drop <= 1;     // nor is one of that address on its way
		end
	end
end

endmodule
