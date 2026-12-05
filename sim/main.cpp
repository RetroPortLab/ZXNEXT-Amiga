// AmigaNext Verilator harness: clocks, SD card (SPI) model on a FAT image,
// UART console, frame capture and pass/fail checks of the test ROM.
//
//   obj/Vtb sd.img [max_ms]
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <vector>
#include <string>
#include <atomic>
#include <thread>
#include "Vtb.h"
#include "verilated.h"

static Vtb *top;
static uint64_t t114 = 0;          // clk_114 cycles

// ------------------------------------------------------------ SD card
struct SdCard {
	int which = 0;                 // 0: SD0 (sd_cs_n), 1: SD1 (sd_cs1_n)
	FILE *img = nullptr;
	bool cs_prev = true, sclk_prev = false;
	uint8_t rx = 0; int rx_bits = 0;
	uint8_t tx = 0xFF; int tx_bits = 0;
	std::vector<uint8_t> out;        // bytes queued to send
	uint8_t cmdbuf[6]; int cmdlen = 0;
	bool app = false, idle = true;
	// write state
	int wr_state = 0; uint32_t wr_lba = 0; int wr_count = 0; uint8_t wr_buf[512];
	uint64_t reads = 0, writes = 0;
	bool mb = false; uint32_t mb_lba = 0;           // CMD18 multi-block read in progress
	bool bad_crc() { const char *e = getenv("SD_BADCRC"); return e && reads < (uint64_t)atoi(e); }   // test: first N blocks arrive damaged
	void queue_crc(const uint8_t *b) {
		uint16_t c = 0;
		for (int i = 0; i < 512; i++) { c ^= b[i] << 8; for (int k = 0; k < 8; k++) c = (c & 0x8000) ? (c << 1) ^ 0x1021 : c << 1; }
		if (bad_crc()) c ^= 1;
		queue(c >> 8); queue(c & 0xFF);
	}
	void queue_block(uint32_t lba) {
		queue(0xFF); queue(0xFE);
		uint8_t b[512]; memset(b, 0, 512);
		fseek(img, (long)lba * 512, SEEK_SET); if (fread(b, 1, 512, img) != 512) {}
		for (int i = 0; i < 512; i++) queue(b[i]);
		queue_crc(b);
		reads++;
	}

	void queue(uint8_t b) { out.push_back(b); }
	void command(uint8_t c, uint32_t arg) {
		queue(0xFF);                                    // NCR
		if (app) {
			app = false;
			if (c == 41) { idle = false; queue(0x00); return; }
			queue(idle ? 1 : 0); return;
		}
		switch (c) {
		case 0:  idle = true; queue(0x01); break;
		case 8:  queue(0x01); queue(0); queue(0); queue(1); queue(0xAA); break;
		case 55: app = true; queue(idle ? 1 : 0); break;
		case 58: queue(0x00); queue(0xC0); queue(0xFF); queue(0x80); queue(0x00); break;
		case 16: queue(0x00); break;
		case 17: {
			queue(0x00); queue(0xFF); queue(0xFE);
			uint8_t b[512]; memset(b, 0, 512);
			fseek(img, (long)arg * 512, SEEK_SET); if (fread(b, 1, 512, img) != 512) {}
			for (int i = 0; i < 512; i++) queue(b[i]);
			queue_crc(b);
			reads++;
			break; }
		case 18: queue(0x00); mb = true; mb_lba = arg; queue_block(mb_lba++); break;
		case 12: out.clear(); mb = false; queue(0xFF); queue(0x00); queue(0x00); queue(0x00); queue(0xFF); break;
		case 24: queue(0x00); wr_state = 1; wr_lba = arg; break;
		default: queue(0x04); break;                    // illegal command
		}
	}
	void byte_in(uint8_t b) {
		if (wr_state == 1) { if (b == 0xFE) { wr_state = 2; wr_count = 0; } return; }
		if (wr_state == 2) {
			if (wr_count < 512) wr_buf[wr_count] = b;
			if (++wr_count == 514) {
				fseek(img, (long)wr_lba * 512, SEEK_SET); fwrite(wr_buf, 1, 512, img); fflush(img);
				writes++;
				queue(0x05); queue(0x00); queue(0x00); queue(0xFF);
				wr_state = 0;
			}
			return;
		}
		if (cmdlen == 0 && (b & 0xC0) != 0x40) return;
		cmdbuf[cmdlen++] = b;
		if (cmdlen == 6) {
			cmdlen = 0;
			command(cmdbuf[0] & 0x3F, (cmdbuf[1] << 24) | (cmdbuf[2] << 16) | (cmdbuf[3] << 8) | cmdbuf[4]);
		}
	}
	void load_tx() {
		if (out.empty() && mb) queue_block(mb_lba++);
		if (!out.empty()) { tx = out.front(); out.erase(out.begin()); } else tx = 0xFF;
		tx_bits = 0;
	}
	// called every clk_sys cycle
	void tick() {
		bool cs = (which ? top->sd_cs1_n : top->sd_cs_n) || !img, sclk = top->sd_sclk;
		if (cs) { cmdlen = 0; rx_bits = 0; cs_prev = cs; sclk_prev = sclk; return; }   // (MISO idles high: main loop)
		if (cs_prev && !cs) { rx_bits = 0; load_tx(); }
		if (!sclk_prev && sclk) {                       // rising: sample MOSI
			rx = (rx << 1) | (top->sd_mosi & 1);
			if (++rx_bits == 8) { rx_bits = 0; byte_in(rx); }
		}
		if (sclk_prev && !sclk) {                       // falling: next MISO bit
			if (++tx_bits == 8) load_tx();
		}
		top->sd_miso = (tx >> (7 - tx_bits)) & 1;
		cs_prev = cs; sclk_prev = sclk;
	}
} sd, sd1;

// ------------------------------------------------------------ UART (115200 @ 28.375 MHz)
struct Uart {
	int state = -1; int cnt = 0; uint8_t byte = 0; bool prev = true;
	std::string line;
	void tick() {
		bool tx = top->uart_tx;
		if (state < 0) { if (prev && !tx) { state = 0; cnt = 246 + 123; byte = 0; } }
		else if (--cnt == 0) {
			if (state < 8) { byte |= (tx ? 1 : 0) << state; state++; cnt = 246; }
			else {
				state = -1;
				if (byte == '\n') { printf("[fw] %s\n", line.c_str()); fflush(stdout); line.clear(); }
				else if (byte != '\r') line += (char)byte;
			}
		}
		prev = tx;
	}
} uart;

// ------------------------------------------------------------ video
struct Video {
	int x = 0, y = 0, frames = 0; bool hs_prev = false, vs_prev = false, de_prev = false;
	std::vector<uint32_t> fb = std::vector<uint32_t>(1024 * 700, 0);
	int w = 0, h = 0;
	void save(const char *name) {
		FILE *f = fopen(name, "wb");
		int W = w ? w : 800, H = h ? h : 600;
		fprintf(f, "P6\n%d %d\n255\n", W, H);
		for (int j = 0; j < H; j++) for (int i = 0; i < W; i++) {
			uint32_t p = fb[j * 1024 + i];
			fputc(p >> 16, f); fputc(p >> 8, f); fputc(p, f);
		}
		fclose(f);
	}
	uint32_t centre() { return fb[(h ? h / 2 : 300) * 1024 + (w ? w / 2 : 400)]; }
	void tick() {
		bool de = top->osd_de, vs = top->osd_vs;
		if (!vs_prev && vs) { if (y > 10) { h = y; frames++; } y = 0; }
		if (de && x < 1024 && y < 700) fb[y * 1024 + x] = top->osd_rgb;
		if (de) x++;
		if (de_prev && !de) { if (x > 100) w = x; x = 0; y++; }
		de_prev = de; vs_prev = vs;
	}
} video;


// ------------------------------------------------------------ HDMI receiver model
// Decodes the three TMDS words per pixel the way a sink would: control,
// guard bands, TERC4 data islands (with BCH ECC checks) and video.
#include "hdmi_decode.h"
static Hdmi hdmi;

// ------------------------------------------------------------ Raspberry Pi model
// pi/piram.c (built with -DHOSTTEST) runs in its own thread against this
// model of the BCM2835 GPIO block; the pins are resolved every clk_sys.
extern "C" int piram_main(void);
extern "C" { uint16_t pi_ram[32u * 1024 * 1024]; }   // 64 MB, as pi/piram.c
// as AlpineNext leaves the pins: kernel SPI on GPIO 7-11 (7/8 chip selects as
// outputs, high; 9-11 ALT0), serial console on 14/15, and GPIO 25 driven
// high by something else, which must not arm the bridge
static std::atomic<uint32_t> pi_lev{0}, pi_latch{(1u << 7) | (1u << 8) | (1u << 25)};
static std::atomic<uint32_t> pi_fsel[3] = {(1u << 21) | (1u << 24) | (4u << 27), 0x24024u, 1u << 15};
extern "C" uint32_t pi_gpio_lev(void)        { return pi_lev.load(); }
extern "C" void pi_gpio_set(uint32_t m)      { pi_latch.fetch_or(m); }
extern "C" void pi_gpio_clr(uint32_t m)      { pi_latch.fetch_and(~m); }
extern "C" void pi_gpio_fsel(int r, uint32_t v) { pi_fsel[r].store(v); }
extern "C" uint32_t pi_gpio_fsel_get(int r)  { return pi_fsel[r].load(); }
static std::atomic<uint64_t> pi_clock{0};
extern "C" void pi_sim_wait(int n) { uint64_t t = pi_clock.load() + n; while (pi_clock.load() < t) std::this_thread::yield(); }
static bool pi_on = true, pi_started = false, pi_upload_ok = false;
static std::string pi_console;          // what the firmware typed into "NextPi"
static int pi_rx_cnt = -1, pi_rx_bit = 0; static uint32_t pi_rx_sr = 0; static bool pi_rx_d = true;
static std::string b64dec(const std::string &in)
{
	std::string out; int val = 0, bits = -8;
	for (char c : in) {
		const char *t = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
		const char *q = c ? strchr(t, c) : 0;
		if (!q) continue;
		val = (val << 6) + (int)(q - t); bits += 6;
		if (bits >= 0) { out.push_back((char)((val >> bits) & 0xFF)); bits -= 8; }
	}
	return out;
}
// NextPi's console: 115200 baud on GPIO 15; when the run command arrives,
// check the program that was typed against pi/build/anpiram and start it
static void pi_serial(bool rx)
{
	if (pi_rx_cnt < 0) { if (pi_rx_d && !rx) { pi_rx_cnt = 246 + 123; pi_rx_bit = 0; pi_rx_sr = 0; } }
	else if (--pi_rx_cnt == 0) {
		if (pi_rx_bit < 8) { pi_rx_sr |= (uint32_t)rx << pi_rx_bit; pi_rx_bit++; pi_rx_cnt = 246; }
		else {
			pi_rx_cnt = -1;
			pi_console.push_back((char)pi_rx_sr);
			if (!pi_started && pi_console.size() > 14 && pi_console.compare(pi_console.size() - 14, 14, "&& $D/anpiram\r") == 0) {
				size_t a = pi_console.find("<<'ANPI'\r"), b = pi_console.find("\rANPI\r");
				std::string prog = (a != std::string::npos && b != std::string::npos) ? b64dec(pi_console.substr(a + 9, b - a - 9)) : "";
				FILE *f = fopen("../../pi/build/anpiram", "rb"); std::string ref;
				if (f) { int c; while ((c = fgetc(f)) != EOF) ref.push_back((char)c); fclose(f); }
				pi_upload_ok = !prog.empty() && prog == ref;
				printf("[tb] Pi console: %zu bytes typed, program %zu bytes, %s\n", pi_console.size(), prog.size(),
				       pi_upload_ok ? "matches pi/build/anpiram" : "DIFFERS from pi/build/anpiram");
				pi_started = true;
				if (pi_on) std::thread([] { piram_main(); }).detach();
			}
		}
	}
	pi_rx_d = rx;
}
static uint64_t pi_clash = 0;
static uint32_t pi_outputs()
{
	uint32_t m = 0;
	for (int p = 0; p < 28; p++) { uint32_t f = (pi_fsel[p / 10].load() >> (3 * (p % 10))) & 7; if (f == 1 || (f == 4 && (p == 10 || p == 11))) m |= 1u << p; }
	return m;
}
static void pi_tick()
{
	pi_clock++;
	uint32_t pm = pi_outputs(), fm = top->pi_oe;
	if (pm & fm) pi_clash++;
	uint32_t l = (top->pi_out & fm) | (pi_latch.load() & pm);
	l |= ~(pm | fm) & 0x1FFu;                 // BCM2835 default pulls: GPIO 0-8 up, the rest down
	if (pi_on) l |= 1u << 14;                 // NextPi's serial output, idle
	pi_serial(!(fm & (1u << 15)) || (top->pi_out >> 15) & 1);
	top->pi_in = l;
	pi_lev.store(l);
}

static uint16_t peek(uint32_t byte_addr) { top->peek_addr = byte_addr >> 1; top->eval(); return top->peek_data; }

int main(int argc, char **argv)
{
	Verilated::commandArgs(argc, argv);
	if (argc < 2) { fprintf(stderr, "usage: Vtb sd.img [max_ms] [aga]\n"); return 2; }
	sd.img = fopen(argv[1], "r+b");
	if (!sd.img) { perror(argv[1]); return 2; }
	sd1.which = 1;
	if (getenv("SD1")) { sd1.img = fopen(getenv("SD1"), "r+b"); if (!sd1.img) { perror(getenv("SD1")); return 2; } }
	double max_ms = argc > 2 ? atof(argv[2]) : 3000;

	top = new Vtb;
	pi_on = !getenv("PI") || strcmp(getenv("PI"), "0");
	top->reset = 1; top->clk_sys = 0; top->clk_114 = 0; top->sd_miso = 1;
	top->eval();

	uint64_t sys_cycles = 0, pcm_count = 0;
	top->aud_test = 1;
	const uint64_t limit = (uint64_t)(max_ms * 28375.0);
	int last_ms = -1; bool ram_ok = false, flop_done = false;
	int frames_at_pass = -1;

	while (sys_cycles < limit) {
		// one clk_sys period = 4 clk_114 periods, rising edges aligned
		for (int ph = 0; ph < 8; ph++) {
			top->clk_114 = !(ph & 1);
			top->clk_sys = (ph < 4);
			top->eval();
			t114 += (ph & 1) ? 0 : 1;
		}
		sys_cycles++;
		if (sys_cycles == 64) top->reset = 0;
		if (top->sd_cs_n && top->sd_cs1_n) top->sd_miso = 1;
		sd.tick(); sd1.tick(); uart.tick(); video.tick(); pi_tick();
		hdmi.tick(top->tmds0, top->tmds1, top->tmds2, top->osd_rgb, top->osd_de, top->osd_vs);
		if (top->pcm_ce) {                          // 48 kHz test tone: sawtooth on the left channel
			pcm_count++;
			top->aud_l_in = (uint16_t)(pcm_count * 1000);
			top->aud_r_in = (uint16_t)(-(int)pcm_count * 1000);
		}

		int ms = (int)(sys_cycles / 28375);
		if (ms != last_ms && (ms % 50) == 0) {
			last_ms = ms;
			uint16_t r0 = peek(0x100), r1 = peek(0x104), hb = peek(0x102), r2 = peek(0x106);
			printf("[tb] %5d ms  sd reads %llu  $100=%04X $102=%04X $104=%04X $106=%04X  frames %d  hdmi packets %llu\n",
			       ms, (unsigned long long)sd.reads, r0, hb, r1, r2, video.frames, (unsigned long long)hdmi.packets);
			fflush(stdout);
			if (r0 == 0x600D) ram_ok = true;
			if (r0 == 0xBAD1 || r0 == 0xBAD2) break;
			if (r1 == 0xBAD3 || r2 == 0x1DE0 || r2 == 0xBAD4) { flop_done = true; if (frames_at_pass < 0) frames_at_pass = video.frames; }
			if (flop_done && video.frames >= frames_at_pass + 2) break;
			if (getenv("TB_FRAMES") && (ms % 250) == 0) {
				char fn[64]; snprintf(fn, sizeof(fn), "frame_%05d.ppm", ms); video.save(fn);
				printf("[tb] %d ms centre #%06X\n", ms, video.centre());
			}
		}
	}

	video.save("frame.ppm");
	uint16_t r0 = peek(0x100), r1 = peek(0x104), r2 = peek(0x106);
	uint32_t hdword = (peek(0x110) << 16) | peek(0x112);
	uint32_t info = (peek(0x108) << 16) | peek(0x10A), data = (peek(0x10C) << 16) | peek(0x10E);
	uint32_t c = video.centre();
	printf("[tb] result: RAM %s, floppy %s (info %08X data %08X), frame %dx%d centre #%06X\n",
	       r0 == 0x600D ? "PASS" : (r0 == 0xBAD1 ? "FAIL(chip)" : r0 == 0xBAD2 ? "FAIL(slow)" : "no result"),
	       r1 == 0x0F0F ? "PASS" : (r1 == 0xBAD3 ? "FAIL" : "no result"), info, data, video.w, video.h, c);
	printf("[tb] hard disk %s (first long %08X)\n", r2 == 0x1DE0 ? "PASS" : r2 == 0xBAD4 ? "FAIL" : "no result", hdword);

	if (getenv("TB_DUMP")) {
		for (uint32_t a : {0x000000u, 0x200000u, 0x280000u, 0x300000u})
			printf("[tb] sram byte %06X: %04X %04X %04X %04X\n", a, peek(a), peek(a+2), peek(a+4), peek(a+6));
	}
	if (getenv("TB_DUMP")) {
		int bad = 0;
		for (int i = 0; i < 128; i++) {
			uint32_t v = (peek(0x20000 + i*4) << 16) | peek(0x20002 + i*4), e = 0xD0005000u | (i*4);
			if (v != e && bad++ < 12) printf("[tb] sector long %3d: %08X (want %08X)\n", i, v, e);
		}
		printf("[tb] sector: %d bad longs\n", bad);
	}
	bool aga = argc > 3 && !strcmp(argv[3], "aga");
	uint32_t top1 = (peek(0x118) << 16) | peek(0x11A), top0 = (peek(0x11C) << 16) | peek(0x11E);
	bool chip2m = top1 == 0x2BADCAFE && top0 != 0x2BADCAFE;
	printf("[tb] chip RAM: %s (expected %s)\n", chip2m ? "2 MB" : "1 MB (mirrored)", aga ? "2 MB" : "1 MB");
	printf("[tb] 4-word chip reads checked: %u, mismatches %u\n", top->chk48_cnt, top->chk48_err);
	bool mem_ok = chip2m == aga && top->chk48_cnt > 1000 && top->chk48_err == 0;
	printf("[tb] memory map %s\n", mem_ok ? "PASS" : "FAIL");

	// HDMI checks
	int saw_ok = 1, nsamp = (int)hdmi.left.size();
	for (int i = 1; i < nsamp; i++) if ((int16_t)(hdmi.left[i] - hdmi.left[i-1]) != 1000) { saw_ok = 0; break; }
	double secs = sys_cycles / 28375000.0;
	printf("[tb] hdmi: %llu packets, ECC errors %llu, structure errors %llu; ACR %llu (N=%u CTS=%u), audio %llu, AVI %llu, audio IF %llu, SPD %llu\n",
	       (unsigned long long)hdmi.packets, (unsigned long long)hdmi.bad_ecc, (unsigned long long)hdmi.bad_structure,
	       (unsigned long long)hdmi.types[1], hdmi.acr_n, hdmi.acr_cts, (unsigned long long)hdmi.types[2],
	       (unsigned long long)hdmi.types[0x82], (unsigned long long)hdmi.types[0x84], (unsigned long long)hdmi.types[0x83]);
	printf("[tb] hdmi: %d samples decoded (%.0f/s, pcm_ce %llu), sawtooth %s; video %llu pixels, %llu mismatches\n",
	       nsamp, nsamp / secs, (unsigned long long)pcm_count, saw_ok && nsamp > 1000 ? "intact" : "BROKEN",
	       (unsigned long long)hdmi.video_pixels, (unsigned long long)hdmi.video_mismatch);
	bool hdmi_ok = hdmi.bad_ecc == 0 && hdmi.bad_structure == 0 && hdmi.acr_n == 6144 &&
	               hdmi.acr_cts >= 28370 && hdmi.acr_cts <= 28380 && saw_ok && nsamp > 1000 && hdmi.video_mismatch == 0;
	if (hdmi.video_mismatch) printf("[tb] hdmi: video mismatches between pixel %llu and %llu\n", (unsigned long long)hdmi.first_mm, (unsigned long long)hdmi.last_mm);
	printf("[tb] HDMI audio %s\n", hdmi_ok ? "PASS" : "FAIL");
	uint16_t rpi = peek(0x114);
	bool pi_ok = !aga || (pi_on ? rpi == 0x5A5A && pi_upload_ok : rpi == 0) ;
	printf("[tb] Pi memory board: %s (%s), pin clashes %llu\n", rpi == 0x5A5A ? "PASS" : rpi == 0xBAD5 ? "FAIL" : "not found",
	       pi_on ? "Pi program running" : "no Pi", (unsigned long long)pi_clash);
	pi_ok = pi_ok && pi_clash == 0;
	if (rpi == 0xBAD5) printf("[tb] Pi memory: read %04X expected %04X offset %04X\n", peek(0x116), peek(0x118), peek(0x11A));
	top->final();
	delete top;
	return (r0 == 0x600D && r1 == 0x0F0F && r2 == 0x1DE0 && hdmi_ok && mem_ok && pi_ok) ? 0 : 1;
}
