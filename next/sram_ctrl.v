// AmigaNext SRAM controller for the KS3's 2M x 16 asynchronous SRAM (4 MB,
// IS61WV204816BLL-10).
//
// It replaces MiSTer's SDRAM controller.  It runs at clk_114 (4 x clk_sys)
// with a 16-state frame per 7 MHz bus cycle, restarted on every rising edge
// of c1, like sdram_ctrl.v.
//
//   states 0-11  chipset slot.  Reads fetch four words, wrapping inside the
//                aligned 4-word block, as the SDRAM burst does: word 0 goes
//                to chip_rdata at state 9 and words 1-3 to chip48 at states
//                11/13/15, the same points as MiSTer (AGA wide fetch).
//                A write ends by state 5.
//   states 12-15 CPU slot (fast RAM, turbo chip/Kickstart reads).
//   states 0-3, 4-7, 8-11  more CPU slots when the chipset is idle in this cycle.
//
// Each read access gets 3 states (26 ns) for a 10 ns part, addresses change
// on the same edge that samples the previous word (input/output registers
// in the IOBs).
//
// Memory map, Minimig 23-bit bus address -> SRAM word address:
//   chip RAM   $000000-$1FFFFF  2 MB  -> $000000-$0FFFFF
//   Kickstart  $E00000-$E7FFFF        -> $100000-$13FFFF  (1 MB ROM, 1st half;
//                                         a 512 KB ROM is mirrored from $F8)
//              $F80000-$FFFFFF        -> $140000-$17FFFF
//   slow RAM   $C00000-$CFFFFF  1 MB  -> $180000-$1FFFFF
//   CPU fast   $200000-$2FFFFF  1 MB  -> $180000-$1FFFFF  (same block: the
//              firmware enables either slow RAM or Zorro II fast RAM)
// The bank mapper puts slow RAM at bus $4xxxxx, Kickstart at $78xxxx and
// the 1 MB ROM half at $60xxxx (bits 22..19 of the bus address).
//
// GPL-3.0

module sram_ctrl
(
	input             clk,        // clk_114
	input             c1,         // from clk_sys domain (aligned, registered)
	input             kick1mb,    // 1 MB ROM loaded; else $E0 mirrors $F8

	// Minimig chip bus (clk_sys domain, stable for a whole 7 MHz cycle)
	input      [22:1] chip_addr,
	input             chip_u_n,   // upper byte select, active low
	input             chip_l_n,   // lower byte select, active low
	input             chip_we_n,  // write, active low
	input             chip_oe_n,  // read,  active low
	input      [15:0] chip_wdata,
	output reg [15:0] chip_rdata,
	output     [47:0] chip48,

	// CPU port (clk_sys domain, toggle handshake, request held until acked)
	input             cpu_req_t,  // toggles for each new request
	output reg        cpu_ack_t = 0,
	input      [23:1] cpu_addr,   // already decoded: chip, kick or fast
	input             cpu_fast,   // 1: $200000 fast RAM window
	input             cpu_we,
	input             cpu_u_n,
	input             cpu_l_n,
	input      [15:0] cpu_wdata,
	output reg [15:0] cpu_rdata,

	// SRAM pins
	output reg [20:0] sram_a,
	output     [15:0] sram_dout,
	output            sram_dout_en,
	input      [15:0] sram_din,
	output reg        sram_ce_n,
	output reg        sram_oe_n,
	output reg        sram_we_n,
	output reg        sram_ub_n,
	output reg        sram_lb_n
);

// bus address -> SRAM word address
function [20:0] map_addr(input [22:1] a, input k1);
	casez (a[22:19])
		4'b00??: map_addr = {1'b0, a[20:1]};          // chip RAM 0-2 MB
		4'b1100: map_addr = {2'b10, ~k1, a[18:1]};   // Kickstart, E0 half
		4'b1111: map_addr = {3'b101, a[18:1]};        // Kickstart, F8 half
		4'b100?: map_addr = {2'b11, a[19:1]};         // slow RAM C0-CF
		default: map_addr = {1'b0, a[20:1]};          // alias into chip
	endcase
endfunction

// the CPU sees the real addresses ($E0/$F8 Kickstart, chip RAM, fast RAM)
function [20:0] map_cpu(input [23:1] a, input fast, input k1);
	if (fast)                          map_cpu = {2'b11, a[19:1]};
	else if (a[23:19] == 5'b11100)     map_cpu = {2'b10, ~k1, a[18:1]};
	else if (a[23:19] == 5'b11111)     map_cpu = {3'b101, a[18:1]};
	else                               map_cpu = {1'b0, a[20:1]};
endfunction

reg  [3:0] state = 0;
reg        c1_d  = 0;
reg        drive = 0;
reg [15:0] wdata;
(* IOB = "TRUE" *) reg [15:0] rdata_iob;

reg [15:0] w0, w1, w2, w3;
reg [15:0] c48_1, c48_2, c48_3;
assign chip48 = {c48_1, c48_2, c48_3};

reg        chip_rd;        // chip slot is a read (4-word burst)
reg        chip_wr;
reg        rd48;           // this frame's chip access was a read
reg        cpu_rd, cpu_wr; // CPU access in progress
reg  [2:0] cpu_ph = 0;     // state of the CPU access in hand: 1 to 4, 0 none
reg        idle = 0;       // the chipset does not use this 7 MHz cycle
reg        req_s;          // cpu_req_t sampled (same MMCM; timed as a single clk_114 cycle, see timing.xdc.in)

assign sram_dout    = wdata;
assign sram_dout_en = drive;

// A request seen here was sent at least one clk_114 earlier, and is acted
// on at the earliest one later: its address and data have had the two
// clk_114 cycles the other paths from clk_sys are given.  A request sent at
// the clk_sys edge before state 12 is started in that slot, so the CPU gets
// one access in every 7 MHz cycle even while the chipset uses its slot.
wire cpu_pending = req_s ^ cpu_ack_t;

initial begin
	sram_ce_n = 1; sram_oe_n = 1; sram_we_n = 1; sram_ub_n = 1; sram_lb_n = 1;
end

task cpu_start;
	begin
		sram_a    <= map_cpu(cpu_addr, cpu_fast, kick1mb);
		wdata     <= cpu_wdata;
		sram_ce_n <= 0;
		cpu_ph    <= 3'd1;
		if (cpu_we) begin
			sram_oe_n <= 1;
			sram_ub_n <= cpu_u_n;
			sram_lb_n <= cpu_l_n;
			cpu_wr    <= 1;
		end
		else begin
			sram_oe_n <= 0;
			sram_ub_n <= 0;
			sram_lb_n <= 0;
			cpu_rd    <= 1;
		end
	end
endtask

task deselect;
	begin
		sram_ce_n <= 1;
		sram_oe_n <= 1;
		sram_ub_n <= 1;
		sram_lb_n <= 1;
	end
endtask

// A CPU access takes four states from the state it starts in (0, 4, 8 or
// 12): the write pulse in the second and third (17.6 ns), the read data
// taken at the fourth (26 ns after the address).  The slots at 0, 4 and 8
// are there only in a 7 MHz cycle the chipset does not use; the one at 12
// always.
wire cpu_free = cpu_pending & ~(cpu_rd | cpu_wr);

always @(posedge clk) begin
	c1_d   <= c1;
	state  <= (~c1_d & c1) ? 4'd0 : state + 4'd1;
	req_s  <= cpu_req_t;

	rdata_iob <= sram_din;

	// the end of a CPU access (before the chipset's turn below, which may
	// start in the same state)
	if (cpu_ph == 3'd4) begin
		if (cpu_rd) cpu_rdata <= rdata_iob;
		cpu_ack_t <= ~cpu_ack_t;
		cpu_rd    <= 0;
		cpu_wr    <= 0;
		cpu_ph    <= 0;
		drive     <= 0;
		deselect;
	end

	case (state)
		0: begin
			sram_we_n <= 1;
			drive     <= 0;
			chip_rd   <= 0;
			chip_wr   <= 0;
			rd48      <= ~chip_oe_n;
			idle      <= chip_oe_n & chip_we_n;
			if (~chip_oe_n) begin
				// chipset read: word 0 of the 4-word burst
				sram_a    <= map_addr(chip_addr, kick1mb);
				sram_ce_n <= 0;
				sram_oe_n <= 0;
				sram_ub_n <= 0;
				sram_lb_n <= 0;
				chip_rd   <= 1;
			end
			else if (~chip_we_n) begin
				sram_a    <= map_addr(chip_addr, kick1mb);
				wdata     <= chip_wdata;
				sram_ce_n <= 0;
				sram_oe_n <= 1;
				sram_ub_n <= chip_u_n;
				sram_lb_n <= chip_l_n;
				chip_wr   <= 1;
			end
			else if (cpu_free) cpu_start;
			else deselect;
		end
		1: if (chip_wr) begin drive <= 1; sram_we_n <= 0; end
		// sample word 0 (26 ns), present the next address on the same edge
		3: if (chip_rd) sram_a[1:0] <= sram_a[1:0] + 2'd1;
		4: begin
			if (chip_rd) w0 <= rdata_iob;
			if (chip_wr) sram_we_n <= 1;                    // 26 ns write pulse
			if (idle & cpu_free) cpu_start;
		end
		5: if (chip_wr) begin
			drive <= 0;
			deselect;
		end
		6:  if (chip_rd) sram_a[1:0] <= sram_a[1:0] + 2'd1;
		7:  if (chip_rd) w1 <= rdata_iob;
		8:  if (idle & cpu_free) cpu_start;
		9:  begin
			if (chip_rd) sram_a[1:0] <= sram_a[1:0] + 2'd1;
			// hand the data over exactly when MiSTer's SDRAM controller does
			// (chipRD at state 9, chip48 words at 11/13/15): the chipset's DMA
			// consumers sample it relative to that point
			if (chip_rd) chip_rdata <= w0;
		end
		11: if (rd48) c48_1 <= w1;
		10: if (chip_rd) w2 <= rdata_iob;
		12: begin
			if (cpu_free) cpu_start;
			else if (~(cpu_rd | cpu_wr)) deselect;
		end
		13: begin
			if (rd48) c48_2 <= w2;
			if (chip_rd) w3 <= rdata_iob;
			chip_rd <= 0;
		end
		15: if (rd48) c48_3 <= w3;
		default: ;
	endcase

	// a CPU access on its way (after the chipset's states above: in a cycle
	// with a CPU slot before 12 the chipset does nothing)
	case (cpu_ph)
		3'd1: begin if (cpu_wr) begin drive <= 1; sram_we_n <= 0; end cpu_ph <= 3'd2; end
		3'd2: cpu_ph <= 3'd3;
		3'd3: begin if (cpu_wr) sram_we_n <= 1; cpu_ph <= 3'd4; end              // 17.6 ns write pulse
		default: ;
	endcase
end

endmodule
