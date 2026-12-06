// AmigaNext CD32: MiSTer's native Akiko (rtl/cd32/akiko.v) with its host
// bridge, the CD audio FIFO, and Akiko's byte DMA into chip RAM.
//
// On MiSTer the HPS emulates the CD drive (Main_MiSTer akiko_cd32.cpp) over
// the user_io SPI link and Akiko's DMA steals idle chip-bus slots.  Here the
// control CPU (fw/cd32.c) talks to the same bridge through host_soc
// registers, and the DMA shares the SRAM controller's CPU port with TG68K.
//
// GPL-3.0

module cd32
(
	input             clk,            // clk_sys
	input             reset,          // Amiga (CPU) reset
	input             enable,         // CD32 mode
	input             ntsc,
	input       [1:0] cd_speed,       // 0 the CD32's own, 1 x2, 2 x4, 3 no waiting

	// CPU side ($B80000, from cpu_tg68k)
	input             ak_cs,
	input             ak_rd,
	input             ak_wr,
	input             ak_uds,
	input             ak_lds,
	input       [7:1] ak_addr,
	input      [15:0] ak_din,
	output     [15:0] ak_dout,
	output            irq,

	// SRAM controller CPU port: TG68K in, controller out
	input             cpu_req_t,
	output            cpu_ack_t,
	input      [23:1] cpu_addr,
	input             cpu_fast,
	input             cpu_we,
	input             cpu_u_n,
	input             cpu_l_n,
	input      [15:0] cpu_wdata,
	output     [15:0] cpu_rdata,

	output            ram_req_t,
	input             ram_ack_t,
	output     [23:1] ram_addr,
	output            ram_fast,
	output            ram_we,
	output            ram_u_n,
	output            ram_l_n,
	output     [15:0] ram_wdata,
	input      [15:0] ram_rdata,

	// control CPU (host_soc)
	input       [3:0] host_cs,        // {subcode, nvr, sec, any}: transfer select, 0 = end
	input             host_wr,
	input             host_rd,
	input      [15:0] host_din,
	output     [15:0] host_dout,
	output      [6:0] host_status,    // {rst_cnt[1:0], req, sec_req, rx_busy, cdda_req, nvr_dirty}
	input             cdda_wr,
	input      [15:0] cdda_din,
	input             cdda_flush,

	// CD audio (44.1 kHz samples, held)
	output     [15:0] cdda_l,
	output     [15:0] cdda_r,

	// Akiko's sector buffer (next/cache_ram.v)
	output            sb_we,
	output     [12:0] sb_waddr,
	output     [15:0] sb_wdata,
	output     [12:0] sb_raddr,
	input      [15:0] sb_rdata
);

// ------------------------------------------------------------------ Akiko
wire        dma_req, dma_we, dma_ack_w, dma_arm_w;
wire [23:0] dma_baddr;
wire  [7:0] dma_wbyte;
reg   [7:0] dma_rbyte = 0;
reg         dma_ack = 0, dma_arm = 0;

wire        cmd_pending, cmd_pop, cmd_done, result_push, result_done;
wire  [7:0] cmd_byte, result_byte;
wire        sec_req, sec_push, sec_done;
wire [15:0] sec_status, sec_word;
wire        sub_push, sub_done;
wire  [7:0] sub_byte;
wire  [9:0] nvr_addr;
wire  [7:0] nvr_dout, nvr_load_din;
wire        nvr_load_we, nvr_clear_dirty, nvr_dirty;
wire        rx_busy;
wire [15:0] akiko_dout;

akiko #(.NATIVE_CD32(1)) akiko
(
	.clk               (clk),
	.reset             (reset | ~enable),
	.cd_speed          (cd_speed),
	.ntsc              (ntsc),
	.cs                (ak_cs && enable && !ak_addr[7:6]),
	.rd                (ak_rd),
	.wr                (ak_wr),
	.lds               (ak_lds),
	.uds               (ak_uds),
	.addr              (ak_addr[5:1]),
	.din               (ak_din),
	.dout              (akiko_dout),
	.akiko_irq         (irq),
	.dma_req           (dma_req),
	.dma_we            (dma_we),
	.dma_baddr         (dma_baddr),
	.dma_wbyte         (dma_wbyte),
	.dma_rbyte         (dma_rbyte),
	.dma_ack           (dma_ack),
	.dma_arm           (dma_arm),
	.hps_cmd_pending   (cmd_pending),
	.hps_cmd_byte      (cmd_byte),
	.hps_cmd_pop       (cmd_pop),
	.hps_cmd_done      (cmd_done),
	.hps_result_push   (result_push),
	.hps_result_byte   (result_byte),
	.hps_result_done   (result_done),
	.hps_sec_req       (sec_req),
	.hps_sec_status    (sec_status),
	.hps_sec_push      (sec_push),
	.hps_sec_word      (sec_word),
	.hps_sec_done      (sec_done),
	.hps_rx_busy       (rx_busy),
	.hps_nvr_addr      (nvr_addr),
	.hps_nvr_dout      (nvr_dout),
	.hps_nvr_clear_dirty(nvr_clear_dirty),
	.hps_nvr_dirty     (nvr_dirty),
	.nvr_load_addr     (nvr_addr),
	.nvr_load_din      (nvr_load_din),
	.nvr_load_we       (nvr_load_we),
	.hps_subcode_push  (sub_push),
	.hps_subcode_byte  (sub_byte),
	.hps_subcode_done  (sub_done),
	.sb_we             (sb_we),
	.sb_waddr          (sb_waddr),
	.sb_wdata          (sb_wdata),
	.sb_raddr          (sb_raddr),
	.sb_rdata          (sb_rdata)
);

assign ak_dout = ak_addr[7:6] ? 16'h0000 : akiko_dout;

wire br_req, br_sec_req, br_rx_busy, br_nvr_dirty, br_nvr_done;

akiko_hps_bridge bridge
(
	.clk            (clk),
	.reset          (1'b0),
	.uio_cs         (host_cs[0]),
	.uio_cs_sec     (host_cs[1]),
	.uio_cs_nvr     (host_cs[2]),
	.uio_cs_subcode (host_cs[3]),
	.uio_wr         (host_wr),
	.uio_rd         (host_rd),
	.uio_din        (host_din),
	.uio_dout       (host_dout),
	.cmd_pending    (cmd_pending),
	.cmd_byte       (cmd_byte),
	.cmd_pop        (cmd_pop),
	.cmd_done       (cmd_done),
	.result_push    (result_push),
	.result_byte    (result_byte),
	.result_done    (result_done),
	.sec_req        (sec_req),
	.sec_status     (sec_status),
	.sec_push       (sec_push),
	.sec_word       (sec_word),
	.sec_done       (sec_done),
	.subcode_push   (sub_push),
	.subcode_byte   (sub_byte),
	.subcode_done   (sub_done),
	.nvr_addr       (nvr_addr),
	.nvr_dout       (nvr_dout),
	.nvr_load_din   (nvr_load_din),
	.nvr_load_we    (nvr_load_we),
	.nvr_clear_dirty(nvr_clear_dirty),
	.nvr_done       (br_nvr_done),
	.nvr_dirty      (nvr_dirty),
	.rx_busy        (rx_busy),
	.req            (br_req),
	.sec_req_out    (br_sec_req),
	.rx_busy_out    (br_rx_busy),
	.nvr_dirty_out  (br_nvr_dirty)
);

// guest resets, counted for the firmware (it resets its drive model)
reg [1:0] rst_cnt = 0;
reg       reset_d = 0;
always @(posedge clk) begin
	reset_d <= reset;
	if (reset & ~reset_d) rst_cnt <= rst_cnt + 1'd1;
end

// ------------------------------------------------------------------ CD audio
wire cdda_req;
cdda #(.CLK_RATE(28375000)) cdda
(
	.CLK      (clk),
	.nRESET   (enable),
	.NTSC     (1'b0),
	.FLUSH    (cdda_flush),
	.WRITE_REQ(cdda_req),
	.WRITE    (cdda_wr),
	.DIN      (cdda_din),
	.AUDIO_CE (),
	.AUDIO_L  (cdda_l),
	.AUDIO_R  (cdda_r)
);

assign host_status = {rst_cnt, br_req, br_sec_req, br_rx_busy, cdda_req, br_nvr_dirty};

// ------------------------------------------------------------------ SRAM CPU port
// TG68K's toggle requests pass through; Akiko's byte DMA is slotted in
// between them (dma_arm when it starts, dma_ack when it completes).
//
// A CPU request that arrives while nothing else is going on goes straight
// through, in the same clock (cpu_go), and its acknowledge and data come
// straight back (cpu_done): the registers below then only take over what was
// already sent.  With a DMA byte waiting, the CPU request is started from
// the registers a clock later, as before.
reg        ram_req_r = 0, cpu_ack_r = 0;
reg [23:1] ram_addr_r;
reg        ram_fast_r, ram_we_r, ram_u_n_r, ram_l_n_r;
reg [15:0] ram_wdata_r, cpu_rdata_r;
localparam S_IDLE = 2'd0, S_CPU = 2'd1, S_AK = 2'd2, S_COOL = 2'd3;
reg  [1:0] st = S_IDLE;
reg        dma_req_q = 0;
reg        ak_byte0 = 0;
reg  [1:0] cool = 0;
reg        cpu_turn = 0;              // after a DMA byte a waiting CPU access goes first

wire cpu_go   = (st == S_IDLE) && !dma_req_q && (cpu_req_t != cpu_ack_r);
wire cpu_done = (st == S_CPU) && (ram_ack_t == ram_req_r);
assign ram_req_t = ram_req_r ^ cpu_go;
assign ram_addr  = cpu_go ? cpu_addr  : ram_addr_r;
assign ram_fast  = cpu_go ? cpu_fast  : ram_fast_r;
assign ram_we    = cpu_go ? cpu_we    : ram_we_r;
assign ram_u_n   = cpu_go ? cpu_u_n   : ram_u_n_r;
assign ram_l_n   = cpu_go ? cpu_l_n   : ram_l_n_r;
assign ram_wdata = cpu_go ? cpu_wdata : ram_wdata_r;
assign cpu_ack_t = cpu_done ? cpu_req_t : cpu_ack_r;
assign cpu_rdata = (st == S_CPU) ? ram_rdata : cpu_rdata_r;

always @(posedge clk) begin
	dma_arm   <= 0;
	dma_ack   <= 0;
	dma_req_q <= dma_req & enable;
	case (st)
		S_IDLE:
			if (dma_req_q & dma_req & ~dma_arm & ~(cpu_turn & (cpu_req_t != cpu_ack_r))) begin
				dma_arm   <= 1;
				ram_addr_r  <= dma_baddr[23:1];
				ram_fast_r  <= (dma_baddr[23:20] == 4'h2);   // the Zorro II fast RAM board, as TG68K maps it
				ram_we_r    <= dma_we;
				ram_u_n_r   <= dma_baddr[0];         // 68k: even byte = upper half
				ram_l_n_r   <= ~dma_baddr[0];
				ram_wdata_r <= {dma_wbyte, dma_wbyte};
				ak_byte0  <= dma_baddr[0];
				cpu_turn  <= 1;
				ram_req_r <= ~ram_req_r;
				st        <= S_AK;
			end
			else if (cpu_req_t != cpu_ack_r) begin
				ram_addr_r  <= cpu_addr;
				ram_fast_r  <= cpu_fast;
				ram_we_r    <= cpu_we;
				ram_u_n_r   <= cpu_u_n;
				ram_l_n_r   <= cpu_l_n;
				ram_wdata_r <= cpu_wdata;
				ram_req_r <= ~ram_req_r;
				cpu_turn  <= 0;
				st        <= S_CPU;
			end
		S_CPU:
			if (ram_ack_t == ram_req_r) begin
				cpu_rdata_r <= ram_rdata;
				cpu_ack_r <= cpu_req_t;
				st        <= S_IDLE;
			end
		S_AK:
			if (ram_ack_t == ram_req_r) begin
				dma_rbyte <= ak_byte0 ? ram_rdata[7:0] : ram_rdata[15:8];
				dma_ack   <= 1;
				cool      <= 2'd2;
				st        <= S_COOL;
			end
		S_COOL:
			// Akiko moves to its next byte (and drops dma_req) after the ack
			if (cool == 0) st <= S_IDLE; else cool <= cool - 1'd1;
	endcase
end

endmodule
