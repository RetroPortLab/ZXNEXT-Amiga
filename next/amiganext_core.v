// AmigaNext core: everything except board clocks, HDMI serialisers and pins.
// Instantiated by amiganext_top (hardware) and sim/tb (Verilator).
//
// GPL-3.0

module amiganext_core
(
	input         clk_sys,      // 28.375 MHz
	input         clk_114,      // 4 x clk_sys, same MMCM
	input         sys_ntsc,     // clk_sys is the NTSC clock (28.625 MHz), not 28.375 MHz
	input         reset,

	// SRAM (tristate handled by the board top)
	output [20:0] sram_a,
	output [15:0] sram_dout,
	output        sram_dout_en,
	input  [15:0] sram_din,
	output        sram_ce_n,
	output        sram_oe_n,
	output        sram_we_n,
	output        sram_ub_n,
	output        sram_lb_n,

	// SD card
	output        sd_cs_n,           // SD0
	output        sd_cs1_n,          // SD1 (the Next's second card)
	output        sd_sclk,
	output        sd_mosi,
	input         sd_miso,

	// PS/2 open drain: {mouse, keyboard}
	input   [1:0] ps2_clk_in,
	input   [1:0] ps2_dat_in,
	output  [1:0] ps2_clk_low,
	output  [1:0] ps2_dat_low,

	// membrane keyboard, joysticks, buttons {reset, nmi, drive}
	output  [7:0] keyb_row_n,
	input   [6:0] keyb_col_n,
	input   [5:0] joy_pins,     // {p9, p6, p4, p3, p2, p1}, active low
	output        joy_sel,
	input   [2:0] buttons_n,
	output        uart_tx,

	// video: 31 kHz with OSD (for HDMI) and the VGA pins
	output [23:0] osd_rgb,
	output        osd_de,
	output        osd_hs,
	output        osd_vs,
	// for HDMI: the menu's output, or in 15 kHz RGB mode (menu on the RGB
	// picture) the 31 kHz picture without the menu
	output reg [23:0] hdmi_rgb,
	output reg        hdmi_de,
	output reg        hdmi_vs,
	output reg        hdmi_bypass,  // the screen mode has 27-31 kHz lines and is not line-doubled
	output reg [7:0] vga_r,
	output reg [7:0] vga_g,
	output reg [7:0] vga_b,
	output reg    vga_hs,
	output reg    vga_vs,

	// audio: sigma-delta pins and 16-bit samples at 48 kHz for HDMI
	output        audio_l,
	output        audio_r,
	output [15:0] pcm_l,
	output [15:0] pcm_r,
	output        pcm_ce,

	output  [7:0] misc,
	output [15:0] video_cfg,
	output        pal_beam,          // the Amiga is in PAL beam timing (else NTSC)
	output        ntsc_clk_en,       // menu setting: run NTSC screens from the NTSC clock
	input  [31:0] hdmi_dbg,          // what HDMI has seen (hdmi_mode), for the menu
	input  [31:0] hdmi_dbg_f,
	input  [31:0] hdmi_dbg2,
	output        hdmi_dbg_clr,

	// Raspberry Pi accelerator header (AGA build: Pi memory board)
	input  [27:0] pi_in,
	output [27:0] pi_out,
	output [27:0] pi_oe
);

// ------------------------------------------------------------------ Amiga clock enables
wire       clk7_en, clk7n_en, c1, c3, cck;
wire [9:0] eclk;

amiga_clk amiga_clk
(
	.clk_28  (clk_sys),
	.clk7_en (clk7_en),
	.clk7n_en(clk7n_en),
	.c1      (c1),
	.c3      (c3),
	.cck     (cck),
	.eclk    (eclk),
	.reset_n (~reset)
);

// ------------------------------------------------------------------ CPU
wire [23:1] cpu_addr;
wire [15:0] cpu_dout, chip_dout;
wire        cpu_as_n, cpu_uds_n, cpu_lds_n, cpu_rw;
wire        chip_dtack_n;
wire  [2:0] chip_ipl_n;
wire        cpu_rst_n;          // from minimig
wire        cpu_reset_out_n;    // RESET instruction

wire  [1:0] cpucfg;
wire  [7:0] post_code;
wire        host_trap;
wire        tst_req_t, tst_fast, tst_we;
wire [23:1] tst_addr;
wire [15:0] tst_wdata;
wire [47:0] chip48;          // AGA: words 1-3 of each chip RAM read
wire  [2:0] cachecfg;
wire  [6:0] memcfg;
wire        bootrom;
wire [31:0] nmi_addr;

// CPU port of the SRAM controller (AGA build only)
wire        ram_req_t, ram_ack_t, ram_fast, ram_we, ram_u_n, ram_l_n;
wire [23:1] ram_addr;
wire [15:0] ram_wdata, ram_rdata;

// CD32 (AGA build): Akiko on the CPU, its DMA on the SRAM CPU port
wire        cd32_en = misc[4];
wire        ak_cs, ak_rd, ak_wr, ak_uds, ak_lds, akiko_irq;
wire  [7:1] ak_addr;
wire [15:0] ak_din, ak_dout;
wire  [3:0] hak_cs;
wire        hak_wr, hak_rd, cdda_wr, cdda_flush;
wire [15:0] hak_din, hak_dout, cdda_din;
wire  [6:0] hak_status;
wire [15:0] cdda_l, cdda_r;

wire        soc_uart_tx, pi_uart, pi_enable, pi_want64, pi_use;
wire  [1:0] cd_speed;
wire  [2:0] cache_test;
wire  [1:0] drive_snd;
wire        fdd_step;
wire  [3:0] pi_setup, pi_latch;     // control CPU UART, and whether it goes to the Pi

wire [11:0] cm_addr;                // the cache's block RAM (cache_ram, below)
wire        cm_we;
wire [35:0] cm_din, cm_q;
wire        sb_we;
wire [12:0] sb_waddr, sb_raddr;
wire [15:0] sb_wdata, sb_rdata;

// the chip bus (declared here: the CPU's cache watches its writes)
wire [23:1] ram_address;
wire        _ram_bhe, _ram_ble, _ram_we, _ram_oe;

`ifdef AMIGA_AGA
localparam AGA_BUILD = 1'b1;

wire        t_req_t, t_ack_t, t_fast, t_we, t_u_n, t_l_n;
wire [23:1] t_addr;
wire [15:0] t_wdata, t_rdata;

cpu_tg68k cpu
(
	.clk        (clk_sys),
	.reset_n    (cpu_rst_n),
	.reset_out_n(cpu_reset_out_n),
	.c1         (c1),
	.cpucfg     (cpucfg),
	.cachecfg   (cachecfg),
	.snoop_wr   (~_ram_we & (~_ram_bhe | ~_ram_ble) & (ram_address[22:21] == 2'b00)),
	.snoop_addr (ram_address[12:1]),
	.cache_on   (~cd32_en),
	.cache_test (cache_test),
	.cm_addr    (cm_addr),
	.cm_we      (cm_we),
	.cm_din     (cm_din),
	.cm_q       (cm_q),
	.fastram_en (|{memcfg[6], memcfg[5:4]}),
	.pi_present (pi_present & pi_use),
	.pi_big     (pi_big & pi_want64),
	.pi_req_t   (pi_req_t),
	.pi_ack_t   (pi_ack_t),
	.pi_addr    (pi_addr),
	.pi_we      (pi_we),
	.pi_u_n     (pi_u_n),
	.pi_l_n     (pi_l_n),
	.pi_wdata   (pi_wdata),
	.pi_fetch   (pi_fetch),
	.pi_rdata   (pi_rdata),
	.bootrom    (bootrom),
	.chip_addr  (cpu_addr),
	.chip_dout  (chip_dout),
	.chip_din   (cpu_dout),
	.chip_as    (cpu_as_n),
	.chip_uds   (cpu_uds_n),
	.chip_lds   (cpu_lds_n),
	.chip_rw    (cpu_rw),
	.chip_dtack (chip_dtack_n),
	.chip_ipl   (chip_ipl_n),
	.ram_req_t  (t_req_t),
	.ram_ack_t  (t_ack_t),
	.ram_addr   (t_addr),
	.ram_fast   (t_fast),
	.ram_we     (t_we),
	.ram_u_n    (t_u_n),
	.ram_l_n    (t_l_n),
	.ram_wdata  (t_wdata),
	.ram_rdata  (t_rdata),
	.nmi_addr   (nmi_addr),
	.cd32_en    (cd32_en),
	.ak_cs      (ak_cs),
	.ak_rd      (ak_rd),
	.ak_wr      (ak_wr),
	.ak_uds     (ak_uds),
	.ak_lds     (ak_lds),
	.ak_addr    (ak_addr),
	.ak_din     (ak_din),
	.ak_dout    (ak_dout)
);

wire        pi_present, pi_req_t, pi_ack_t, pi_we, pi_u_n, pi_l_n, pi_fetch;
wire [25:1] pi_addr;
wire        pi_big;
wire [15:0] pi_wdata, pi_rdata;
wire [27:0] br_out, br_oe;

pi_bridge pi_bridge
(
	.clk     (clk_sys),
	.reset   (~cpu_rst_n),
	.req_t   (pi_req_t),
	.ack_t   (pi_ack_t),
	.addr    (pi_addr),
	.we      (pi_we),
	.u_n     (pi_u_n),
	.l_n     (pi_l_n),
	.wdata   (pi_wdata),
	.fetch   (pi_fetch),
	.rdata   (pi_rdata),
	.enable  (pi_enable),
	.setup_n (pi_setup),
	.latch_n (pi_latch),
	.present (pi_present),
	.big     (pi_big),
	.pi_in   (pi_in),
	.pi_out  (br_out),
	.pi_oe   (br_oe)
);

// GPIO 15 is the Pi's serial input: held idle (high) in the AGA core, and
// the firmware's UART while it starts the Pi memory program through NextPi
assign pi_out = {br_out[27:16], pi_uart ? soc_uart_tx : 1'b1, br_out[14:0]};
assign pi_oe  = {br_oe[27:16], 1'b1, br_oe[14:0]};

cd32 cd32
(
	.clk        (clk_sys),
	.reset      (~cpu_rst_n),
	.enable     (cd32_en),
	.cd_speed   (cd_speed),
	.ntsc       (1'b0),
	.ak_cs      (ak_cs),
	.ak_rd      (ak_rd),
	.ak_wr      (ak_wr),
	.ak_uds     (ak_uds),
	.ak_lds     (ak_lds),
	.ak_addr    (ak_addr),
	.ak_din     (ak_din),
	.ak_dout    (ak_dout),
	.irq        (akiko_irq),
	.cpu_req_t  (t_req_t),
	.cpu_ack_t  (t_ack_t),
	.cpu_addr   (t_addr),
	.cpu_fast   (t_fast),
	.cpu_we     (t_we),
	.cpu_u_n    (t_u_n),
	.cpu_l_n    (t_l_n),
	.cpu_wdata  (t_wdata),
	.cpu_rdata  (t_rdata),
	.ram_req_t  (ram_req_t),
	.ram_ack_t  (ram_ack_t),
	.ram_addr   (ram_addr),
	.ram_fast   (ram_fast),
	.ram_we     (ram_we),
	.ram_u_n    (ram_u_n),
	.ram_l_n    (ram_l_n),
	.ram_wdata  (ram_wdata),
	.ram_rdata  (ram_rdata),
	.host_cs    (hak_cs),
	.host_wr    (hak_wr),
	.host_rd    (hak_rd),
	.host_din   (hak_din),
	.host_dout  (hak_dout),
	.host_status(hak_status),
	.cdda_wr    (cdda_wr),
	.cdda_din   (cdda_din),
	.cdda_flush (cdda_flush),
	.cdda_l     (cdda_l),
	.cdda_r     (cdda_r),
	.sb_we      (sb_we),
	.sb_waddr   (sb_waddr),
	.sb_wdata   (sb_wdata),
	.sb_raddr   (sb_raddr),
	.sb_rdata   (sb_rdata)
);

// the 68020's cache, or on a CD32 Akiko's sector buffer
cache_ram cache_ram
(
	.clk      (clk_sys),
	.cd32     (cd32_en),
	.c_addr   (cm_addr),
	.c_we     (cm_we),
	.c_din    (cm_din),
	.c_q      (cm_q),
	.sb_we    (sb_we),
	.sb_waddr (sb_waddr),
	.sb_wdata (sb_wdata),
	.sb_raddr (sb_raddr),
	.sb_rdata (sb_rdata)
);
`else
localparam AGA_BUILD = 1'b0;
wire   pi_present = 1'b0;
wire   pi_big = 1'b0;
assign pi_out    = 28'd0;
assign pi_oe     = 28'd0;
assign nmi_addr  = 32'd0;
assign akiko_irq = 1'b0;
assign hak_dout  = 16'd0;
assign hak_status = 7'd0;
assign {cdda_l, cdda_r} = 32'd0;
// the SRAM controller's CPU port carries the firmware's RAM test instead
assign ram_req_t = tst_req_t;
assign ram_addr  = tst_addr;
assign ram_fast  = tst_fast;
assign ram_we    = tst_we;
assign {ram_u_n, ram_l_n} = 2'b00;
assign ram_wdata = tst_wdata;

cpu68k cpu
(
	.clk        (clk_sys),
	.reset      (~cpu_rst_n),
	.c1         (c1),
	.addr       (cpu_addr),
	.dout       (cpu_dout),
	.din        (chip_dout),
	.as_n       (cpu_as_n),
	.uds_n      (cpu_uds_n),
	.lds_n      (cpu_lds_n),
	.rw         (cpu_rw),
	.dtack_n    (chip_dtack_n),
	.ipl_n      (chip_ipl_n),
	.reset_out_n(cpu_reset_out_n)
);
`endif

// ------------------------------------------------------------------ host port
wire        io_uio, io_fpga, io_osd, io_strobe, io_wait;
wire [15:0] io_din, io_dout;
wire  [7:0] kbd_mouse_data;
wire  [1:0] kbd_mouse_type;
wire        kbd_mouse_level;
wire  [2:0] mouse_buttons;

// ------------------------------------------------------------------ IDE host bridge
wire  [5:0] ide_req;
wire  [4:0] ide_addr;
wire        ide_wr, ide_rd;
wire [15:0] ide_wdata, ide_rdata, ide_io_dout, mm_io_dout;

host_ide host_ide
(
	.clk      (clk_sys),
	.io_uio   (io_uio),
	.io_strobe(io_strobe),
	.io_din   (io_din),
	.io_dout  (ide_io_dout),
	.ide_din  (ide_rdata),
	.ide_dout (ide_wdata),
	.ide_addr (ide_addr),
	.ide_rd   (ide_rd),
	.ide_wr   (ide_wr),
	.ide_req  (ide_req)
);

// reply word for the control CPU: floppy channel or IDE (UIO) channel
assign io_dout = io_fpga ? mm_io_dout : ide_io_dout;

// ------------------------------------------------------------------ Minimig
wire [15:0] ram_data, ramdata_in;
wire        hs_n, vs_n, hblank, vblank;
wire  [7:0] red, green, blue;
wire [14:0] ldata, rdata;
wire        fdd_led;
wire        pwr_led;   // power LED on: Paula's LED filter in (audio_filter)
wire  [1:0] aud_mix;   // stereo mix, from the menu
wire  [5:0] joy_l, joy_r;
wire  [4:0] ext_l, ext_r;
wire        joy_p7;
wire [21:0] joy_mask, joy_inj;
wire [10:0] joy_l11 = {ext_l[4], ext_l[1], ext_l[0], ext_l[3], ext_l[2], joy_l};   // Minimig order, 1 = pressed
wire [10:0] joy_r11 = {ext_r[4], ext_r[1], ext_r[0], ext_r[3], ext_r[2], joy_r};

minimig minimig
(
	// CPU
	.cpu_address  (cpu_addr),
	.cpu_data     (chip_dout),
	.cpudata_in   (cpu_dout),
	._cpu_ipl     (chip_ipl_n),
	._cpu_as      (cpu_as_n),
	._cpu_uds     (cpu_uds_n),
	._cpu_lds     (cpu_lds_n),
	.cpu_r_w      (cpu_rw),
	._cpu_dtack   (chip_dtack_n),
	._cpu_reset   (cpu_rst_n),
	._cpu_reset_in(cpu_reset_out_n),
	.nmi_addr     (nmi_addr),
	.ovr          (),

	// chip RAM
	.ram_data     (ram_data),
	.ramdata_in   (ramdata_in),
	.ram_address  (ram_address),
	._ram_bhe     (_ram_bhe),
	._ram_ble     (_ram_ble),
	._ram_we      (_ram_we),
	._ram_oe      (_ram_oe),
	.chip48       (chip48),

	// system
	.rst_ext      (reset),
	.rst_out      (),
	.clk          (clk_sys),
	.clk7_en      (clk7_en),
	.clk7n_en     (clk7n_en),
	.c1           (c1),
	.c3           (c3),
	.cck          (cck),
	.eclk         (eclk),

	// serial port (unused)
	.rxd          (1'b1),
	.txd          (),
	.cts          (1'b1),
	.rts          (),
	.dtr          (),
	.dsr          (1'b1),
	.cd           (1'b1),
	.ri           (1'b1),

	// input: Next left port -> Amiga joystick port, right -> mouse port
	// [10:6] CD32 pad: play, L (rev), R (fwd), green, yellow (Mega Drive Start/Mode, Y, Z, A, X)
	._joy1        (~{5'd0, (joy_r11 & ~joy_mask[21:11]) | joy_inj[21:11]}),
	._joy2        (~{5'd0, (joy_l11 & ~joy_mask[10:0]) | joy_inj[10:0]}),
	._joy3        (16'hFFFF),
	._joy4        (16'hFFFF),
	.joya1        (16'd0),
	.joya2        (16'd0),
	.mouse_btn    (mouse_buttons),
	.kms_level    (kbd_mouse_level),
	.kbd_mouse_type(kbd_mouse_type),
	.kbd_mouse_data(kbd_mouse_data),
	.pwr_led      (pwr_led),
	.fdd_led      (fdd_led),
	.fdd_step     (fdd_step),
	.pal_beam     (pal_beam),
	.hdd_led      (),
	.rtc          (65'd0),

	// host
	.IO_UIO       (io_uio),
	.IO_FPGA      (io_fpga),
	.IO_STROBE    (io_strobe),
	.IO_WAIT      (io_wait),
	.IO_DIN       (io_din),
	.IO_DOUT      (mm_io_dout),

	// video
	._hsync       (hs_n),
	._vsync       (vs_n),
	._csync       (),
	.field1       (),
	.lace         (),
	.hblank       (hblank),
	.vblank       (vblank),
	.red          (red),
	.green        (green),
	.blue         (blue),
	.ar           (),
	.scanline     (),
	.ce_pix       (),
	.res          (),

	// audio
	.ldata        (ldata),
	.rdata        (rdata),
	.ldata_okk    (),
	.rdata_okk    (),
	.aud_mix      (aud_mix),

	// no Toccata
	.toccata_ena  (1'b0),
	.toccata_base (8'd0),
	.toccata_aud_left (),
	.toccata_aud_right(),

	// config outputs
	.cpucfg       (cpucfg),
	.cachecfg     (cachecfg),
	.memcfg       (memcfg),
	.bootrom      (bootrom),

	// IDE (Gayle), served by the control CPU through host_ide
	.ide_ena      (),
	.ide_fast     (),
	.ide_ext_irq  (1'b0),
	.akiko_irq    (akiko_irq),
	.ide_req      (ide_req),
	.ide_address  (ide_addr),
	.ide_write    (ide_wr),
	.ide_writedata(ide_wdata),
	.ide_read     (ide_rd),
	.ide_readdata (ide_rdata)
);

// ------------------------------------------------------------------ SRAM
wire [15:0] sram_rdata;

sram_ctrl sram
(
	.clk        (clk_114),
	.c1         (c1),
	.kick1mb    (misc[3]),
	.chip_addr  (ram_address[22:1]),
	.chip_u_n   (_ram_bhe),
	.chip_l_n   (_ram_ble),
	.chip_we_n  (_ram_we),
	.chip_oe_n  (_ram_oe),
	.chip_wdata (ram_data),
	.chip_rdata (sram_rdata),
	.chip48     (chip48),
	.cpu_req_t  (ram_req_t),
	.cpu_ack_t  (ram_ack_t),
	.cpu_addr   (ram_addr),
	.cpu_fast   (ram_fast),
	.cpu_we     (ram_we),
	.cpu_u_n    (ram_u_n),
	.cpu_l_n    (ram_l_n),
	.cpu_wdata  (ram_wdata),
	.cpu_rdata  (ram_rdata),
	.sram_a     (sram_a),
	.sram_dout  (sram_dout),
	.sram_dout_en(sram_dout_en),
	.sram_din   (sram_din),
	.sram_ce_n  (sram_ce_n),
	.sram_oe_n  (sram_oe_n),
	.sram_we_n  (sram_we_n),
	.sram_ub_n  (sram_ub_n),
	.sram_lb_n  (sram_lb_n)
);

// straight into the chipset, as MiSTer feeds chipRD (same MMCM, 4:1)
assign ramdata_in = sram_rdata;

// ------------------------------------------------------------------ inputs
wire [55:0] keyb_matrix;

next_keyb keyb
(
	.clk   (clk_sys),
	.row_n (keyb_row_n),
	.col_n (keyb_col_n),
	.matrix(keyb_matrix)
);

next_joystick joy
(
	.clk  (clk_sys),
	.p1(joy_pins[0]), .p2(joy_pins[1]), .p3(joy_pins[2]), .p4(joy_pins[3]), .p6(joy_pins[4]), .p9(joy_pins[5]),
	.md_en(1'b1),                     // always scan as Mega Drive pads: wireless receivers (8BitDo M30)
	                                  // only answer when pin 7 toggles; Atari sticks read the same
	.sel  (joy_sel),
	.p7   (joy_p7),
	.joy_l(joy_l),
	.joy_r(joy_r),
	.ext_l(ext_l),
	.ext_r(ext_r)
);


reg [1:0] pi_txd_s = 0;
always @(posedge clk_sys) pi_txd_s <= {pi_txd_s[0], pi_in[14]};

// joystick pin 7 is always the Mega Drive pad select (it used to carry the
// debug UART outside CD32 mode, which wireless pad receivers took as noise)
assign uart_tx = joy_p7;

reg [2:0] btn_s1, btn_s2;
always @(posedge clk_sys) begin
	btn_s1 <= ~buttons_n;
	btn_s2 <= btn_s1;
end

// ------------------------------------------------------------------ control CPU

// the control CPU's SD port reaches either card (SPI shared, own selects)
wire soc_sd_cs_n, soc_sd_card;
assign sd_cs_n  = soc_sd_cs_n |  soc_sd_card;
assign sd_cs1_n = soc_sd_cs_n | ~soc_sd_card;

host_soc #(.FW_HEX("fw.hex")) soc
(
	.clk            (clk_sys),
	.reset          (reset),
	.io_uio         (io_uio),
	.io_fpga        (io_fpga),
	.io_osd         (io_osd),
	.io_strobe      (io_strobe),
	.io_din         (io_din),
	.io_dout        (io_dout),
	.io_wait        (io_wait),
	.kbd_mouse_data (kbd_mouse_data),
	.kbd_mouse_type (kbd_mouse_type),
	.kbd_mouse_level(kbd_mouse_level),
	.mouse_buttons  (mouse_buttons),
	.sd_cs_n        (soc_sd_cs_n),
	.sd_card        (soc_sd_card),
	.sd_sclk        (sd_sclk),
	.sd_mosi        (sd_mosi),
	.sd_miso        (sd_miso),
	.ps2_clk_in     (ps2_clk_in),
	.ps2_dat_in     (ps2_dat_in),
	.ps2_clk_low    (ps2_clk_low),
	.ps2_dat_low    (ps2_dat_low),
	.keyb_matrix    (keyb_matrix),
	.joy_l          (joy_l),
	.joy_r          (joy_r),
	.buttons        (btn_s2),
	.uart_tx        (soc_uart_tx),
	.pi_uart        (pi_uart),
	.pi_enable      (pi_enable),
	.pi_want64      (pi_want64),
	.pi_use         (pi_use),
	.cd_speed       (cd_speed),
	.cache_test     (cache_test),
	.drive_snd      (drive_snd),
	.ntsc_clk_en    (ntsc_clk_en),
	.hdmi_dbg       (hdmi_dbg),
	.hdmi_dbg_f     (hdmi_dbg_f),
	.hdmi_dbg2      (hdmi_dbg2),
	.hdmi_dbg_clr   (hdmi_dbg_clr),
	.pi_setup       (pi_setup),
	.pi_latch       (pi_latch),
	.pi_status      ({pi_big, pi_present, pi_txd_s[1]}),
	.fdd_led        (fdd_led),
	.aga_build      (AGA_BUILD),
	.post_code      (post_code),
	.trap           (host_trap),
	.tst_req_t      (tst_req_t),
	.tst_ack_t      (ram_ack_t),
	.tst_addr       (tst_addr),
	.tst_fast       (tst_fast),
	.tst_we         (tst_we),
	.tst_wdata      (tst_wdata),
	.tst_rdata      (ram_rdata),
	.ak_cs          (hak_cs),
	.ak_wr          (hak_wr),
	.ak_rd          (hak_rd),
	.ak_din         (hak_din),
	.ak_dout        (hak_dout),
	.ak_status      (hak_status),
	.cdda_wr        (cdda_wr),
	.cdda_din       (cdda_din),
	.cdda_flush     (cdda_flush),
	.joy_raw        ({joy_r11, joy_l11}),
	.joy_mask       (joy_mask),
	.joy_inj        (joy_inj),
	.video_cfg      (video_cfg),
	.misc           (misc)
);

// ------------------------------------------------------------------ video
wire       ld_hs_n, ld_vs_n, ld_de, ld_bypass;
wire [7:0] ld_r, ld_g, ld_b;

linedoubler ld
(
	.clk     (clk_sys),
	.hs_in_n (hs_n),
	.vs_in_n (vs_n),
	.hblank  (hblank),
	.vblank  (vblank),
	.r_in    (red),
	.g_in    (green),
	.b_in    (blue),
	.hs_out_n(ld_hs_n),
	.vs_out_n(ld_vs_n),
	.de_out  (ld_de),
	.r_out   (ld_r),
	.g_out   (ld_g),
	.b_out   (ld_b),
	.bypass  (ld_bypass)
);


// scanlines: every second output line (the repeat of each Amiga line) darker
reg        sl_odd = 0, sl_de_d = 0, sl_vs_d = 1;
always @(posedge clk_sys) begin
	sl_de_d <= ld_de;
	sl_vs_d <= ld_vs_n;
	if (sl_vs_d & ~ld_vs_n)  sl_odd <= 0;
	else if (sl_de_d & ~ld_de) sl_odd <= ~sl_odd;
end
function [7:0] sl_dim(input [7:0] c, input [1:0] m);
	case (m)
		2'd1:    sl_dim = c - {2'b00, c[7:2]};
		2'd2:    sl_dim = {1'b0, c[7:1]};
		2'd3:    sl_dim = {2'b00, c[7:2]};
		default: sl_dim = c;
	endcase
endfunction
wire [1:0] sl_mode = (sl_odd & ~ld_bypass) ? video_cfg[1:0] : 2'd0;   // no scanlines on a mode that is not doubled
wire [7:0] sl_r = sl_dim(ld_r, sl_mode), sl_g = sl_dim(ld_g, sl_mode), sl_b = sl_dim(ld_b, sl_mode);

// 15 kHz RGB (misc[1]): the menu goes on the Amiga's own signal instead of
// the line-doubled one (HDMI shows nothing useful meanwhile).  Registered.
reg [23:0] osdi_rgb = 0;
reg        osdi_de = 0, osdi_vs = 0, osdi_hs = 0, rgb15_sel = 0;
always @(posedge clk_sys) begin
	rgb15_sel <= misc[1];
	if (rgb15_sel) begin
		osdi_rgb <= {red, green, blue};
		osdi_de  <= ~(hblank | vblank);
		osdi_vs  <= ~vs_n;
		osdi_hs  <= ~hs_n;
	end
	else begin
		osdi_rgb <= {sl_r, sl_g, sl_b};
		osdi_de  <= ld_de;
		osdi_vs  <= ~ld_vs_n;
		osdi_hs  <= ~ld_hs_n;
	end
end

osd osd
(
	.clk_sys   (clk_sys),
	.io_osd    (io_osd),
	.io_strobe (io_strobe),
	.io_din    (io_din),
	.clk_video (clk_sys),
	.din       (osdi_rgb),
	.de_in     (osdi_de),
	.vs_in     (osdi_vs),
	.hs_in     (osdi_hs),
	.dout      (osd_rgb_i),
	.de_out    (osd_de),
	.vs_out    (osd_vs),
	.hs_out    (osd_hs),
	.osd_status()
);

// ------------------------------------------------------------------ status bar
// Drawn by hardware at the top left of the picture, independent of the
// firmware, for bring-up on real boards:
//   box 0      blinks once a second (clocks and video are running)
//   boxes 1-8  firmware POST code, bit 7 first (green 1, dark grey 0)
//   box 9      red if the control CPU has trapped
// Hidden once the firmware sets misc bit 6.
wire [23:0] osd_rgb_i;
reg  [10:0] sb_x;
reg   [9:0] sb_y;
reg         sb_de_d, sb_vs_d;
reg  [24:0] sb_div;
always @(posedge clk_sys) begin
	sb_div  <= sb_div + 1'd1;
	sb_de_d <= osd_de;
	sb_vs_d <= osd_vs;
	if (osd_de) sb_x <= sb_x + 1'd1;
	else        sb_x <= 0;
	if (osd_vs & ~sb_vs_d)      sb_y <= 0;
	else if (sb_de_d & ~osd_de) sb_y <= sb_y + 1'd1;
end
wire [3:0] sb_box = sb_x[8:4] - 5'd2;       // 16-pixel boxes from x = 32
wire       sb_in  = osd_de && sb_y >= 10'd16 && sb_y < 10'd28 && sb_x >= 11'd32 && sb_x < 11'd192
                    && sb_x[3:0] > 4'd1 && video_cfg[9];
reg [23:0] sb_col;
always @(*) begin
	case (sb_box)
		4'd0:    sb_col = sb_div[24] ? 24'hFFFFFF : 24'h0000FF;
		4'd9:    sb_col = host_trap ? 24'hFF0000 : 24'h202020;
		default: sb_col = post_code[4'd8 - sb_box] ? 24'h00FF00 : 24'h404040;
	endcase
end
assign osd_rgb = sb_in ? sb_col : osd_rgb_i;

always @(posedge clk_sys) begin
	hdmi_rgb <= rgb15_sel ? {sl_r, sl_g, sl_b} : osd_rgb;
	hdmi_de  <= rgb15_sel ? ld_de : osd_de;
	hdmi_vs  <= rgb15_sel ? ~ld_vs_n : osd_vs;
	hdmi_bypass <= ld_bypass;
end



// VGA: 31 kHz, or misc[1] = 15 kHz RGB (csync on hsync pin) for SCART; the
// OSD is on both (it sits on the 15 kHz signal in RGB mode)
always @(posedge clk_sys) begin
	if (misc[1]) begin
		// black outside the picture: a TV takes its black level from the
		// back porch, so colour there (the border colour) darkens everything
		{vga_r, vga_g, vga_b} <= osd_de ? osd_rgb : 24'd0;
		vga_hs <= ~(osd_hs ^ osd_vs);  // composite sync, active low
		vga_vs <= 1'b1;
	end
	else begin
		{vga_r, vga_g, vga_b} <= osd_rgb;
		vga_hs <= ~osd_hs;
		vga_vs <= ~osd_vs;
	end
end

// ------------------------------------------------------------------ audio
// Paula (and the CD32's CD audio, at half level each so the sum cannot clip)
// through the Amiga's own filters and the stereo mix, to 48 kHz samples for
// HDMI and one-bit streams for the jack: see audio_filter.v
// the drive sounds are mixed in here (saturating), to go through the same filters
wire signed [15:0] click;
drive_click dclick (.clk(clk_sys), .step(fdd_step), .level(drive_snd), .out(click));
wire signed [16:0] mix_l = $signed({ldata, 1'b0}) + click, mix_r = $signed({rdata, 1'b0}) + click;
function signed [15:0] sat16(input signed [16:0] v);
	sat16 = (v > 17'sd32767) ? 16'sd32767 : (v < -17'sd32768) ? -16'sd32768 : v[15:0];
endfunction
wire signed [15:0] paula_raw_l = sat16(mix_l), paula_raw_r = sat16(mix_r);

// 48 kHz sample strobe for HDMI audio (exact on average: 48000 / 28375000,
// or 48000 / 28625000 while clk_sys is the NTSC clock)
reg [24:0] pcm_acc = 0;
reg        pcm_req = 0;
wire [24:0] pcm_mod = sys_ntsc ? 25'd28625000 : 25'd28375000;
always @(posedge clk_sys) begin
	pcm_req <= 0;
	if (pcm_acc >= pcm_mod - 25'd48000) begin
		pcm_acc <= pcm_acc + 25'd48000 - pcm_mod;
		pcm_req <= 1;
	end
	else pcm_acc <= pcm_acc + 25'd48000;
end

audio_filter afilt
(
	.clk    (clk_sys),
	.aga    (AGA_BUILD),
	.led    (pwr_led),
	.mix    (aud_mix),
	.cd32   (cd32_en),
	.cdda_l (cdda_l),
	.cdda_r (cdda_r),
	.in_l   (paula_raw_l),
	.in_r   (paula_raw_r),
	.pcm_req(pcm_req),
	.pcm_ce (pcm_ce),
	.pcm_l  (pcm_l),
	.pcm_r  (pcm_r),
	.dac_l  (audio_l),
	.dac_r  (audio_r)
);

endmodule
