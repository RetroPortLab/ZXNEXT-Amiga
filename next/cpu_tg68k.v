// AmigaNext 68020 CPU (AGA build): TG68K on the Minimig chip bus, with
// Zorro II fast RAM and "turbo" chip RAM / Kickstart reads through the SRAM
// controller's CPU slot.
//
// Reduced from MiSTer's cpu_wrapper.v (Tobias Gubener, Alexey Melnikov):
// same TG68K instance, chip bus state machine, turbo logic and autoconfig,
// without fx68k, Zorro III, RTG, Toccata and the caches.  The KS3 has 1 MB
// left for fast RAM, autoconfigured as a 1 MB Zorro II board at $200000.
// A second, 4 MB Zorro II board is the Raspberry Pi's memory (pi_bridge),
// offered only while the Pi program is running.
//
// TG68K runs on clk_sys (28.375 MHz) and is only held while it waits for the
// chip bus or the SRAM, so internal operations run at full speed.
//
// GPL-3.0

module cpu_tg68k
(
	input             clk,          // clk_sys
	input             reset_n,      // minimig _cpu_reset
	output            reset_out_n,  // RESET instruction
	input             c1,

	input       [1:0] cpucfg,       // 0 68000, 1 68010, 3 68020
	input       [2:0] cachecfg,     // [0] turbo chip, [1] turbo kick, [2] data too
	input             fastram_en,   // offer the 1 MB Zorro II board
	input             pi_present,   // offer the 4 MB Pi memory board
	input             bootrom,

	// Minimig chip bus
	output     [23:1] chip_addr,
	input      [15:0] chip_dout,
	output     [15:0] chip_din,
	output reg        chip_as,
	output reg        chip_uds,
	output reg        chip_lds,
	output reg        chip_rw,
	input             chip_dtack,
	input       [2:0] chip_ipl,

	// SRAM controller CPU port
	output reg        ram_req_t = 0,
	input             ram_ack_t,
	output reg [23:1] ram_addr,
	output reg        ram_fast,
	output reg        ram_we,
	output reg        ram_u_n,
	output reg        ram_l_n,
	output reg [15:0] ram_wdata,
	input      [15:0] ram_rdata,

	// Pi memory board (pi_bridge), toggle handshake
	output reg        pi_req_t = 0,
	input             pi_ack_t,
	output reg [21:1] pi_addr,
	output reg        pi_we,
	output reg        pi_u_n,
	output reg        pi_l_n,
	output reg [15:0] pi_wdata,
	output reg        pi_fetch,     // a read: an instruction fetch, not data
	input      [15:0] pi_rdata,

	output reg [31:0] nmi_addr,

	// CD32 Akiko at $B80000 (registers answered in one cycle, as MiSTer's fastchip)
	input             cd32_en,
	output reg        ak_cs = 0,      // one clk per CPU access
	output            ak_rd,
	output            ak_wr,
	output            ak_uds,
	output            ak_lds,
	output      [7:1] ak_addr,
	output     [15:0] ak_din,
	input      [15:0] ak_dout
);

// ------------------------------------------------------------------ TG68K
wire [15:0] cpu_dout;
wire [31:0] cpu_addr;
wire  [1:0] cpustate;           // 0 fetch, 1 idle, 2 read, 3 write
wire [31:0] vbr;
wire        wr, uds_in, lds_in, longword;
wire [15:0] cpu_din;
reg   [2:0] cpu_ipl;
reg         chipready;
reg         ramready;
reg         akready;
reg         piready;

wire cpu_req = (cpustate != 2'b01);

TG68KdotC_Kernel
`ifndef TG68K_FIXED_GENERICS   // simulation: GHDL output has the generics built in
#(
	.SR_Read       (2),
	.VBR_Stackframe(2),
	.extAddr_Mode  (2),
	.MUL_Mode      (2),
	.DIV_Mode      (2),
	.BitField      (2),
	.BarrelShifter (1),
	.MUL_Hardware  (1)
)
`endif
cpu
(
	.clk           (clk),
	.nReset        (reset_n),
	.clkena_in     (~cpu_req | chipready | ramready | akready | piready),
	.data_in       (cpu_din),
	.IPL           (cpu_ipl),
	.IPL_autovector(1'b1),
	.berr          (1'b0),
	.CPU           (cpucfg),
	.addr_out      (cpu_addr),
	.data_write    (cpu_dout),
	.nWr           (wr),
	.nUDS          (uds_in),
	.nLDS          (lds_in),
	.busstate      (cpustate),
	.longword      (longword),
	.nResetOut     (reset_out_n),
	.FC            (),
	.clr_berr      (),
	.skipFetch     (),
	.regin_out     (),
	.CACR_out      (),
	.VBR_out       (vbr)
);

always @(posedge clk) nmi_addr <= vbr + 32'h7c;

// ------------------------------------------------------------------ address decode
reg turbochip_d, turbokick_d, dcache_d;
always @(posedge clk) begin
	if (~reset_n | ~reset_out_n) begin
		turbochip_d <= 0;
		turbokick_d <= 0;
		dcache_d    <= 0;
	end
	else if (~cpu_req) begin   // no access in flight: safe to switch
		turbochip_d <= cachecfg[0] & cpucfg[1];
		turbokick_d <= cachecfg[1] & cpucfg[1];
		dcache_d    <= cachecfg[2];
	end
end

wire cchip = turbochip_d & (cpustate == 2'b00 | dcache_d);
// Kickstart is read-only and never touched by DMA, so data reads from it
// take the SRAM path as well as instruction fetches
wire ckick = turbokick_d;

reg  z2ram_ena, piram_ena;
reg  [3:0] pi_base;                                                             // A23:A20 of the Pi board: Kickstart puts a
                                                                                // 4 MB board at $200000 or $600000, not on a 4 MB boundary
wire [3:0] pi_off         = cpu_addr[23:20] - pi_base;                         // megabyte within the board
wire sel_z2ram      = (cpu_addr[31:20] == 12'h002) && z2ram_ena;               // $200000-$2FFFFF
wire sel_piram      = !cpu_addr[31:24] && pi_off[3:2] == 2'b00 && piram_ena;  // the 4 MB from its base
wire sel_kickram    = !cpu_addr[31:24] && (&cpu_addr[23:19] || cpu_addr[23:19] == 5'b11100) && ckick && wr;
wire sel_kicklower  = !cpu_addr[31:24] && (cpu_addr[23:18] == 6'b111110);
wire sel_chipram    = !cpu_addr[31:21] && cchip;                               // $000000-$1FFFFF
wire sel_nmi_vector = (cpu_addr[31:2] == nmi_addr[31:2]) && (cpustate == 2'b10);
wire ramsel         = cpu_req & ~sel_nmi_vector & (sel_z2ram | sel_chipram | sel_kickram);
wire aksel          = cpu_req & cd32_en & (cpu_addr[31:8] == 24'h00B800);
wire pisel          = cpu_req & ~sel_nmi_vector & sel_piram & ~ramsel;

// ------------------------------------------------------------------ Akiko
reg [15:0] akdat;
assign ak_rd   = wr;
assign ak_wr   = ~wr & (~uds_in | ~lds_in);
assign ak_uds  = ~uds_in;
assign ak_lds  = ~lds_in;
assign ak_addr = cpu_addr[7:1];
assign ak_din  = cpu_dout;
always @(posedge clk) begin
	akready <= 0;
	ak_cs   <= 0;
	if (aksel & ~akready & ~ak_cs) ak_cs <= 1;
	if (ak_cs) begin akdat <= ak_dout; akready <= 1; end
end

// ------------------------------------------------------------------ SRAM path
// Toggle handshake to the 114 MHz controller; ramready is a single-cycle
// clock enable for TG68K once the access has completed.
reg        ram_busy = 0;
reg [15:0] ramdat;

always @(posedge clk) begin
	ramready <= 0;
	if (~reset_n) ram_busy <= 0;
	else if (~ram_busy) begin
		if (ramsel & ~ramready) begin
			ram_addr  <= {cpu_addr[23:19], cpu_addr[18] | (sel_kicklower & bootrom), cpu_addr[17:1]};
			ram_fast  <= sel_z2ram;
			ram_we    <= ~wr;
			ram_u_n   <= uds_in;
			ram_l_n   <= lds_in;
			ram_wdata <= cpu_dout;
			ram_req_t <= ~ram_req_t;
			ram_busy  <= 1;
		end
	end
	else if (ram_ack_t == ram_req_t) begin
		ram_busy <= 0;
		ramready <= 1;
		ramdat   <= ram_rdata;
	end
end

// ------------------------------------------------------------------ Pi memory path
reg        pi_busy = 0;
reg [15:0] pidat;

always @(posedge clk) begin
	piready <= 0;
	if (~reset_n) pi_busy <= 0;
	else if (~pi_busy) begin
		if (pisel & ~piready) begin
			pi_addr   <= {pi_off[1:0], cpu_addr[19:1]};
			pi_we     <= ~wr;
			pi_u_n    <= uds_in;
			pi_l_n    <= lds_in;
			pi_wdata  <= cpu_dout;
			pi_fetch  <= (cpustate == 2'b00);
			pi_req_t  <= ~pi_req_t;
			pi_busy   <= 1;
		end
	end
	else if (pi_ack_t == pi_req_t) begin
		pi_busy <= 0;
		piready <= 1;
		pidat   <= pi_rdata;
	end
end

// ------------------------------------------------------------------ autoconfig
// Card 0: 1 MB Zorro II fast RAM (SRAM), when enabled in the menu.
// Card 1: 4 MB Zorro II Pi memory, while the Pi program runs.
// Each appears at $E80000 in turn, as boards on a real expansion chain.
reg  [1:0] autocfg_card;             // 0, 1, or 2 = done
reg  [3:0] autocfg_data;
reg [15:0] chipdout_i;
wire       card_pi = (autocfg_card == 2'd1);

always @(*) begin
	autocfg_data = 4'b1111;
	case (chip_addr[6:1])
		6'h00: autocfg_data = 4'b1110;                       // Zorro II, add to free memory, no ROM
		6'h01: autocfg_data = card_pi ? 4'b0111 : 4'b0101;   // 4 MB : 1 MB
		6'h03: autocfg_data = card_pi ? 4'b1110 : 4'b1111;   // product 1 : 0 (inverted from here on)
		6'h08: autocfg_data = 4'b1110;                       // manufacturer 0x139C
		6'h09: autocfg_data = 4'b1100;
		6'h0A: autocfg_data = 4'b0110;
		6'h0B: autocfg_data = 4'b0011;
		6'h13: autocfg_data = 4'b1110;                       // serial 1
		default: ;
	endcase
end

wire card_on        = (autocfg_card == 2'd0) ? fastram_en : card_pi ? pi_present : 1'b0;
wire sel_autoconfig = card_on && chip_addr[23:16] == 8'hE8;   // $E80000

assign cpu_din = ramsel ? ramdat : pisel ? pidat : aksel ? akdat : {sel_autoconfig ? autocfg_data : chipdout_i[15:12], chipdout_i[11:0]};

reg old_uds;
always @(posedge clk) begin
	old_uds <= chip_uds;
	if (~reset_n | ~reset_out_n) begin
		autocfg_card <= 2'd0;
		z2ram_ena    <= 0;
		piram_ena    <= 0;
	end
	else if (autocfg_card != 2'd2 && !card_on) begin
		autocfg_card <= autocfg_card + 1'd1;   // a board that isn't there: the next one answers
	end
	else if (sel_autoconfig && ~chip_rw && ~chip_uds && old_uds) begin
		if (chip_addr[6:1] == 6'h24) begin        // $E80048: base address (A23-A20) written
			if (card_pi) begin
				piram_ena <= 1;
				pi_base   <= chip_din[15:12];
			end
			else z2ram_ena <= 1;
			autocfg_card <= autocfg_card + 1'd1;
		end
		else if (chip_addr[6:1] == 6'h26) begin   // $E8004C: shut up
			autocfg_card <= autocfg_card + 1'd1;
		end
	end
end

// ------------------------------------------------------------------ chip bus cycles
assign chip_addr = cpu_addr[23:1];
assign chip_din  = cpu_dout;

// 7 MHz phase enables at the same clk_sys edges as MiSTer's cpu_ph1/cpu_ph2
// (generated there on clk_114: seen at c1 rise + 3 and + 5 clk_sys)
reg [1:0] k = 0;
reg       c1_d = 0;
always @(posedge clk) begin
	c1_d <= c1;
	if (c1 & ~c1_d) k <= 2'd1;
	else            k <= k + 2'd1;
end
wire ph1 = (k == 2'd2);
wire ph2 = (k == 2'd0);

reg chipreq;
reg ph1n, ph2n;
reg [2:0] ipl_i;
always @(posedge clk) begin
	chipreq <= cpu_req & ~ramsel & ~aksel & ~pisel;
	cpu_ipl <= ipl_i;
	ph1n    <= ph1;
	ph2n    <= ph2;
end

reg [1:0] stage;
reg       waitm;
reg       ready;

always @(negedge clk or negedge reset_n) begin
	if (~reset_n) begin
		stage    <= 0;
		chip_as  <= 1;
		chip_rw  <= 1;
		chip_uds <= 1;
		chip_lds <= 1;
		ready    <= 0;
		chipready <= 0;
		ipl_i    <= 3'b111;
	end
	else begin
		if (ph2n) begin
			waitm <= chip_dtack;
			if (~stage[0]) ipl_i <= chip_ipl;
		end

		chipready <= 0;
		if (ph1n) begin
			chipready <= ready;
			ready <= 0;
			case (stage)
				0: if (chipreq) begin
						chip_as  <= 0;
						chip_rw  <= wr;
						chip_uds <= uds_in;
						chip_lds <= lds_in;
						stage    <= 1;
					end
				1: stage <= 2;
				2: begin
						chipdout_i <= chip_dout;
						if (~waitm) begin
							chip_as  <= 1;
							chip_rw  <= 1;
							chip_uds <= 1;
							chip_lds <= 1;
							ready    <= 1;
							stage    <= 2'd3;
						end
					end
				3: stage <= 0;
				default: ;
			endcase
		end
	end
end

endmodule
