// AmigaNext control firmware: boots the Minimig core and runs the
// floppy service loop, the OSD menu and input translation.
//
// Boot/config sequence follows Main_MiSTer support/minimig (GPL-3.0).
#include "lib.h"
#include "hw.h"
#include "spi.h"
#include "fdd.h"
#include "osd.h"
#include "icons.h"
#include "input.h"
#include "ide.h"
#include "fatfs/ff.h"
#include "cdimg.h"
#include "pi_prog.h"
#include "cd32.h"

#define VERSION "NEXTAmiga 0.12.79"

// Drives: 0: and 1: are the first FAT or exFAT partition of SD0 (the card the
// Next boots from) and SD1; 2: to 4: are SD0's partitions 2 to 4, 5: to 7: SD1's.
PARTITION VolToPart[FF_VOLUMES] = { {0,0}, {1,0}, {0,2}, {0,3}, {0,4}, {1,2}, {1,3}, {1,4} };
static FATFS fs[FF_VOLUMES];
static int sd_mounted;           // a card is mounted
static int card_ok[FF_VOLUMES];  // per drive: mounted
static int home_card;            // the card with /amiga: the default drive
// a sector for send_file, in scratch above the Kickstart key
#define kbuf (scratch + 2560)
static uint8_t misc_shadow;

static int atoi_(const char *v)
{
	if (!strcmp(v, "ocs")) return 0;
	if (!strcmp(v, "ecs")) return 8;
	if (!strcmp(v, "aga")) return 16;
	int n = 0;
	while (*v >= '0' && *v <= '9') n = n * 10 + *v++ - '0';
	return n;
}

// ------------------------------------------------------------ settings
// /amiga/amiganext.cfg, plain text lines "key=value"
static char kick_path[PATH_LEN] = "";
static uint8_t chipset = 0x08;      // CONFIG chipset byte: OCS 0x00, ECS 0x08, AGA 0x10
static uint8_t chipram = 1;         // 0.5, 1, 1.5, 2 MB
static uint8_t extram = 1;          // see extram_names
static uint8_t cputype = 2;         // AGA build: see cpu_names
static int aga_build;
static int kick1mb;
static uint8_t cd32;                // AGA build: CD32 (AGA + Akiko + CD drive)
static char cd32_kick[PATH_LEN] = "";
static char cd_path[PATH_LEN] = "";
static void set_misc(void);

// extra RAM in the last 1 MB of the SRAM: slow RAM at $C00000 or
// (AGA build, TG68K) a 1 MB Zorro II fast RAM board at $200000
static const char *extram_names[] = { "none", "512K slow", "1M slow", "1M fast" };
static const uint8_t extram_bits[] = { 0x00, 0x04, 0x08, 0x10 };
static const char *chipram_names[] = { "512K", "1M", "1.5M", "2M" };
static const char *cpu_names[] = { "68000", "68010", "68020", "68020 turbo" };
static const uint8_t cpu_bits[] = { 0x00, 0x01, 0x03, 0x03 | 0x10 };   // [4] data too, and the cache; [2] fast chip RAM and [3] fast Kickstart are added from the settings
static const char *chipset_name(void) { return cd32 ? "CD32" : chipset == 0x10 ? "AGA" : chipset ? "ECS" : "OCS"; }
static uint8_t video15k = 0;     // VGA connector: 15 kHz RGB + csync (SCART) instead of 31 kHz
// 0 = as the Next is set up (config.ini), 1 = 31 kHz, 2 = 15 kHz RGB.  Not
// saved: in 15 kHz RGB mode the menu leaves HDMI, so a wrong choice is undone
// by switching off
static uint8_t vga_mode = 0;
static int8_t  next_rgb = -1;    // the Next's own setting: 1 RGB/SCART, 0 VGA/HDMI, -1 unknown
static uint8_t hdmi_audio = 1;
static uint8_t stereo_mix;           // 0 none, 1 25 %, 2 50 %, 3 mono (audio_filter.v)
// "Drives and system" page
static uint8_t fspeed;               // floppy: 0 normal, 1 turbo
static uint8_t fdrives = 2;          // floppy drives the Amiga sees: 1 or 2
static uint8_t ntsc;                 // 0 PAL, 1 NTSC (read by the chipset at reset)
static uint8_t padmode;              // 0 joysticks, 1 CD32 pads (a CD32 always has pads)
static uint8_t fastchip = 1;         // 68020: chip RAM read past the chip bus
static uint8_t fastkick = 1;         // 68020: Kickstart read past the chip bus
static uint8_t cdspeed;              // CD32 drive: 0 normal, 1 x2, 2 x4, 3 as fast as it can be read
static const char *const cdspeed_names[4] = { "normal", "2x", "4x", "maximum" };
// a test of the 68020 turbo cache, not saved: from the next reset, 1 chip RAM
// not held, 2 no recent words, 3 no look-ahead
static uint8_t ctest;
static const char *const ctest_names[4] = { "normal", "no chip RAM", "no recent words", "no look-ahead" };
static uint8_t drivesnd;             // floppy drive sounds: 0 off, 1 quiet, 2 loud
static uint8_t forcepal;             // PAL frames always: software's switch to NTSC is not followed (at once)
static uint8_t ntscclk = 1;          // NTSC screens from the NTSC clock (else the PAL clock throughout)
static const char *const drivesnd_names[3] = { "off", "quiet", "loud" };
static uint32_t cd_speed_val(void) { return cdspeed | (ctest ? 1u << (3 + ctest) : 0) | (drivesnd << 8) | (ntscclk ? 0 : 1u << 10); }
static void cd_speed_reg(void) { CD_SPEED = cd_speed_val(); }
static uint8_t pi64;                 // the Pi memory as its 64 MB board (Zorro III), not the 4 MB one (Zorro II)
static uint8_t pi_ctl;               // PI_CTRL [1:0] as last written
// Pi link timing, in 35 ns clocks (config file only): how long the pins settle
// before a step, and how long after the Pi's answer its data is taken
static uint8_t pi_setup = 9, pi_latch = 9;
// The Pi board is only offered beside the 1 MB fast RAM, which the Amiga then
// uses first.  Alone it would be the first fast RAM, and every program would
// run from it at the speed of the Pi link.
static int pi_use(void) { return extram == 3 && !cd32; }
static void pi_ctrl(uint8_t v) { pi_ctl = v; PI_CTRL = v | (pi64 ? 4 : 0) | (pi_use() ? 8 : 0) | (pi_setup << 8) | (pi_latch << 12); }
static const char *const mix_names[] = { "off", "25%", "50%", "mono" };
static uint8_t scanlines;            // 0 off, 1 25 %, 2 50 %, 3 75 %
static uint8_t hdmifit;              // squeeze all 754 Amiga pixels into the 720 of HDMI
static uint8_t hdmitiming = 2;       // HDMI timing: 0 progressive (576p / 480p), 1 interlaced (576i / 480i
                                     // for interlaced screens), 2 classic (0.12.61 and before),
                                     // 3 exact (the HDMI clock kept in step with the Amiga)
static uint8_t hdmimute;             // config file only: 1 = 0.3 s with no HDMI signal after a restart, then 2 s of silence
static uint8_t hdmiinfo;             // config file only: 1 = the picture described as the Next's own core does
static const char *hdmitiming_names[] = { "progressive", "interlaced", "classic", "exact" };
static uint8_t hpos = 17;            // HDMI crop start, 0..34 (17 = centred)
static uint8_t statusbar;            // the bring-up boxes at the top left
static uint8_t joyswap;              // Next left port -> Amiga port 1 instead of 2
static uint8_t keymap[JI_COUNT] = { 0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF };   // joystick port buttons as keys
static char hd_path[2][PATH_LEN];

static const char *search_dirs[] = { "/amiga", "/machines/amiga", "" };

// ------------------------------------------------------------ machine presets
// One menu line sets chipset, memory, CPU and Kickstart for a stock machine;
// changing any of those by hand makes it "Custom".  The tuned ones (tune)
// also set the 68020's fast chip RAM and Kickstart and the Pi board's size,
// or the TV standard: those are System page lines, set as the preset is
// picked, and act at the next reset like the rest.
typedef struct {
	const char *key, *name;
	uint8_t chipset, chipram, extram, cpu, cd32;
	uint8_t tune;             // PT_ bits
	const char *kicks[4];     // first one found in /amiga (or /machines/amiga, /) is used
} preset_t;

enum { PT_SPEED = 1, PT_FAST = 2, PT_PI64 = 4, PT_NTSC = 8 };   // set the speed lines (PT_FAST: on, else off; PT_PI64: the 64 MB Pi board), NTSC

static const preset_t presets_ocs[] = {
	{ "a500",  "A500 (1.3, 1 MB)",  0x00, 0, 1, 0, 0, 0, { "kick13.rom", "kick34005.rom", "kick.rom", 0 } },
	{ "a500p", "A500+ (2.04, 1 MB)", 0x08, 1, 0, 0, 0, 0, { "kick204.rom", "kick37175.rom", "kick20.rom", "kick.rom" } },
	{ "a600",  "A600 (2.05, 1 MB)",  0x08, 1, 0, 0, 0, 0, { "kick205.rom", "kick37350.rom", "kick31.rom", "kick.rom" } },
	{ "a500x", "A500 + 1 MB (2 MB)",  0x08, 1, 2, 0, 0, 0, { "kick13.rom", "kick204.rom", "kick.rom", 0 } },
};
static const preset_t presets_aga[] = {
	{ "a500",   "A500 (1.3, 1 MB)",  0x00, 0, 1, 0, 0, 0, { "kick13.rom", "kick34005.rom", "kick.rom", 0 } },
	{ "a600",   "A600 (2.05, 1 MB)", 0x08, 1, 0, 0, 0, 0, { "kick205.rom", "kick37350.rom", "kick31.rom", "kick.rom" } },
	{ "a1200",  "A1200 (2 MB)",          0x10, 3, 0, 2, 0, 0, { "kick_a1200.rom", "kick31.rom", "kick40068.rom", "kick.rom" } },
	{ "a1200f", "A1200 + 1 MB fast", 0x10, 3, 3, 2, 0, 0, { "kick_a1200.rom", "kick31.rom", "kick40068.rom", "kick.rom" } },
	{ "cd32",   "CD32",                  0x10, 3, 0, 2, 1, 0, { 0, 0, 0, 0 } },
	{ "bananas",  "Bananas",      0x10, 3, 3, 3, 0, PT_SPEED | PT_FAST | PT_PI64, { "kick_a1200.rom", "kick31.rom", "kick40068.rom", "kick.rom" } },   // everything at its fastest, Pi memory
	{ "split",    "Banana Split", 0x10, 3, 3, 2, 0, PT_SPEED,                     { "kick_a1200.rom", "kick31.rom", "kick40068.rom", "kick.rom" } },   // at bus speed, for what Bananas upsets
	{ "baby",     "Baby Bananas", 0x10, 3, 2, 3, 0, PT_SPEED | PT_FAST,           { "kick_a1200.rom", "kick31.rom", "kick40068.rom", "kick.rom" } },   // Bananas with no Pi
	{ "yankee",   "Yankee",       0x10, 3, 0, 2, 0, PT_NTSC,                      { "kick_a1200.rom", "kick31.rom", "kick40068.rom", "kick.rom" } },   // an American A1200
};
static const preset_t *presets;
static int npresets;
static int machine = -1;            // index into presets, -1 = Custom

static const char *machine_name(void) { return machine < 0 ? "Custom" : presets[machine].name; }

// each core keeps its own settings
static const char *cfg_name(void) { return aga_build ? "/amiga/amiganext_aga.cfg" : "/amiga/amiganext.cfg"; }

static void cfg_save(void)
{
	FIL f; UINT n; char line[PATH_LEN + 16];
	f_mkdir("/amiga");
	if (f_open(&f, cfg_name(), FA_WRITE | FA_CREATE_ALWAYS) != FR_OK) return;
	snprintf_(line, sizeof(line), "machine=%s\n", machine < 0 ? "custom" : presets[machine].key); f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "kick=%s\n", kick_path);                f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "df0=%s\n", df[0].name);                f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "df1=%s\n", df[1].name);                f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "chipset=%u\n", chipset);              f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "chipram=%u\n", chipram);              f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "extram=%u\n", extram);                f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "cpu=%u\n", cputype);                  f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "pi64m=%u\n", pi64);                   f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "fspeed=%u\nfdrives=%u\nntsc=%u\npadmode=%u\n", fspeed, fdrives, ntsc, padmode); f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "fastchip=%u\nfastkick=%u\ncdspeed=%u\ndrivesnd=%u\nntscclk=%u\nforcepal=%u\n", fastchip, fastkick, cdspeed, drivesnd, ntscclk, forcepal); f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "pi_setup=%u\npi_latch=%u\n", pi_setup, pi_latch); f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "hdmi_audio=%u\n", hdmi_audio);        f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "stereo_mix=%u\n", stereo_mix);        f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "joyswap=%u\n", joyswap);              f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "scanlines=%u\n", scanlines);          f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "hdmifit=%u\nhdmitiming=%u\n", hdmifit, hdmitiming);              f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "hdmimute=%u\nhdmiinfo=%u\n", hdmimute, hdmiinfo);                f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "hpos=%u\n", hpos);                    f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "statusbar=%u\n", statusbar);          f_write(&f, line, strlen(line), &n);
	{
		char *q = line; strcpy(q, "keymap="); q += 7;
		static const char hx[] = "0123456789ABCDEF";
		for (int i = 0; i < JI_COUNT; i++) { *q++ = hx[keymap[i] >> 4]; *q++ = hx[keymap[i] & 15]; }
		*q++ = '\n'; *q = 0;
		f_write(&f, line, strlen(line), &n);
	}
	snprintf_(line, sizeof(line), "hd0=%s\n", hd_path[0]);                f_write(&f, line, strlen(line), &n);
	snprintf_(line, sizeof(line), "hd1=%s\n", hd_path[1]);                f_write(&f, line, strlen(line), &n);
	if (aga_build) {
		snprintf_(line, sizeof(line), "cd32=%u\n", cd32);                f_write(&f, line, strlen(line), &n);
		snprintf_(line, sizeof(line), "cd32kick=%s\n", cd32_kick);       f_write(&f, line, strlen(line), &n);
		snprintf_(line, sizeof(line), "cd=%s\n", cd_path);               f_write(&f, line, strlen(line), &n);
	}
	f_close(&f);
}

static void cfg_load(char *df0, char *df1)
{
	FIL f; UINT n;
	df0[0] = df1[0] = 0;
	if (f_open(&f, cfg_name(), FA_READ) != FR_OK) return;
	char *data = (char *)scratch;      // 4 KB shared buffer
	f_read(&f, data, sizeof(scratch) - 1, &n);
	data[n] = 0;
	f_close(&f);
	for (char *l = data; *l; ) {
		char *e = strchr(l, '\n'); if (e) *e = 0;
		char *r = strchr(l, '\r'); if (r) *r = 0;
		char *v = strchr(l, '=');
		if (v) {
			*v++ = 0;
			if (!strcmp(l, "machine")) {
				machine = -1;
				for (int i = 0; i < npresets; i++) if (!strcmp(v, presets[i].key)) machine = i;
			}
			else if (!strcmp(l, "kick")) strlcpy_(kick_path, v, sizeof(kick_path));
			else if (!strcmp(l, "df0")) strlcpy_(df0, v, PATH_LEN);
			else if (!strcmp(l, "df1")) strlcpy_(df1, v, PATH_LEN);
			else if (!strcmp(l, "chipset")) chipset = atoi_(v);
			else if (!strcmp(l, "chipram")) chipram = atoi_(v) & 3;
			else if (!strcmp(l, "extram")) extram = atoi_(v) & 3;
			else if (!strcmp(l, "cpu")) cputype = atoi_(v) & 3;
			else if (!strcmp(l, "pi64m")) pi64 = atoi_(v) & 1;
			else if (!strcmp(l, "fspeed")) fspeed = atoi_(v) & 1;
			else if (!strcmp(l, "fdrives")) fdrives = atoi_(v) == 1 ? 1 : 2;
			else if (!strcmp(l, "ntsc")) ntsc = atoi_(v) & 1;
			else if (!strcmp(l, "padmode")) padmode = atoi_(v) & 1;
			else if (!strcmp(l, "fastchip")) fastchip = atoi_(v) & 1;
			else if (!strcmp(l, "fastkick")) fastkick = atoi_(v) & 1;
			else if (!strcmp(l, "cdspeed")) cdspeed = atoi_(v) & 3;
			else if (!strcmp(l, "drivesnd")) { drivesnd = atoi_(v); if (drivesnd > 2) drivesnd = 2; }
			else if (!strcmp(l, "ntscclk")) ntscclk = atoi_(v) != 0;
			else if (!strcmp(l, "forcepal")) forcepal = v[0] == '1';
			else if (!strcmp(l, "pi_setup")) pi_setup = atoi_(v) & 15;
			else if (!strcmp(l, "pi_latch")) pi_latch = atoi_(v) & 15;
			else if (!strcmp(l, "hdmi_audio")) hdmi_audio = v[0] != '0';
			else if (!strcmp(l, "stereo_mix")) stereo_mix = atoi_(v) & 3;
			else if (!strcmp(l, "joyswap")) joyswap = v[0] == '1';
			else if (!strcmp(l, "scanlines")) scanlines = atoi_(v) & 3;
			else if (!strcmp(l, "hdmifit")) hdmifit = v[0] == '1';
			else if (!strcmp(l, "hdmitiming")) { hdmitiming = atoi_(v); if (hdmitiming > 3) hdmitiming = 0; }
			else if (!strcmp(l, "hdmimute")) hdmimute = v[0] != '0';
			else if (!strcmp(l, "hdmiinfo")) hdmiinfo = v[0] == '1';
			else if (!strcmp(l, "hdmiclassic") && v[0] == '1') hdmitiming = 2;   // 0.12.62 to 0.12.64
			else if (!strcmp(l, "hpos")) { hpos = atoi_(v); if (hpos > 34) hpos = 17; }
			else if (!strcmp(l, "statusbar")) statusbar = v[0] == '1';
			else if (!strcmp(l, "keymap")) {
				for (int i = 0; i < JI_COUNT && v[2 * i] && v[2 * i + 1]; i++) {
					int hi = v[2 * i], lo = v[2 * i + 1];
					hi = hi <= '9' ? hi - '0' : (hi | 32) - 'a' + 10;
					lo = lo <= '9' ? lo - '0' : (lo | 32) - 'a' + 10;
					keymap[i] = (hi << 4) | lo;
				}
			}
			else if (!strcmp(l, "hd0")) strlcpy_(hd_path[0], v, sizeof(hd_path[0]));
			else if (!strcmp(l, "hd1")) strlcpy_(hd_path[1], v, sizeof(hd_path[1]));
			else if (!strcmp(l, "cd32")) cd32 = v[0] == '1';
			else if (!strcmp(l, "cd32kick")) strlcpy_(cd32_kick, v, sizeof(cd32_kick));
			else if (!strcmp(l, "cd")) strlcpy_(cd_path, v, sizeof(cd_path));
		}
		if (!e) break;
		l = e + 1;
	}
}

// keep the settings to what this build can do
static void cfg_sanitise(void)
{
	if (chipset != 0x00 && chipset != 0x08 && chipset != 0x10) chipset = 0x08;
	if (!aga_build) {
		if (chipset == 0x10) chipset = 0x08;
		if (extram == 3) extram = 2;
		cd32 = 0;
	}
	if (cd32) { chipset = 0x10; chipram = 3; extram = 0; }   // a CD32: AGA, 2 MB chip RAM, nothing else
}

// ------------------------------------------------------------ Kickstart
#define romkey scratch            // up to 2560 bytes (kbuf sits above)
static int keysize;

static void send_file(FIL *f, const uint8_t *key, int ksize, uint32_t address, int blocks)
{
	int keyidx = 0; UINT n;
	if (ksize) f_read(f, kbuf, 0xB, &n);                 // skip Amiga Forever header
	for (int i = 0; i < blocks; i++) {
		memset(kbuf, 0, 512);
		f_read(f, kbuf, 512, &n);
		if (ksize) for (int j = 0; j < 512; j++) { kbuf[j] ^= key[keyidx++]; if (keyidx >= ksize) keyidx -= ksize; }
		uint32_t adr = address + i * 512;
		EnableIO();
		spi8(UIO_MM2_WR);
		spi8(adr); spi8(adr >> 8); spi8(adr >> 16); spi8(adr >> 24);
		for (int j = 0; j < 512; j++) spi8(kbuf[j]);
		DisableIO();
	}
}

static int upload_kickstart(const char *name)
{
	FIL f; UINT n;
	keysize = 0;
	for (int d = 0; d < 3; d++) {
		char p[64]; snprintf_(p, sizeof(p), "%s/rom.key", search_dirs[d]);
		if (f_open(&f, p, FA_READ) == FR_OK) {
			if (f_size(&f) <= 2560) { f_read(&f, romkey, f_size(&f), &n); keysize = n; }
			f_close(&f);
			break;
		}
	}

	if (f_open(&f, name, FA_READ) != FR_OK) return 0;
	uint32_t size = f_size(&f);
	printf_("kick: %s, %u bytes\n", name, size);

	// discard possible residents
	EnableIO(); spi8(UIO_MM2_WR);
	for (int i = 0; i < 8; i++) spi8(0);
	for (int i = 0; i < 4; i++) spi8(1);
	DisableIO();

	int ok = 1;
	kick1mb = size == 0x100000;
	set_misc();                                // $E0 mirrors $F8 unless 1 MB
	if (kick1mb) {                             // 1 MB: first half at $E00000
		send_file(&f, 0, 0, 0xE00000, 0x80000 >> 9);
		send_file(&f, 0, 0, 0xF80000, 0x80000 >> 9);
	}
	else if (size == 0x80000)                  send_file(&f, 0, 0, 0xF80000, size >> 9);
	else if (size == 0x8000B && keysize)       send_file(&f, romkey, keysize, 0xF80000, size >> 9);
	else if (size == 0x40000 || (size == 0x4000B && keysize)) {
		int k = size & 0xB ? keysize : 0;
		send_file(&f, romkey, k, 0xF80000, size >> 9);
		f_lseek(&f, 0);
		send_file(&f, romkey, k, 0xFC0000, size >> 9);
	}
	else if (size == 0x2000 || (size == 8203 && keysize)) {   // A1000 boot ROM
		send_file(&f, romkey, size == 8203 ? keysize : 0, 0xF80000, size >> 9);
		spi_uio_cmd32_cont(UIO_MM2_WR, 0xFC0000); spi8(0); spi8(0); DisableIO();
	}
	else ok = 0;
	f_close(&f);
	return ok;
}

// CD32: a 512 KB CD32 Kickstart needs its extended ROM at $E00000
// (a 1 MB file already holds both: extended ROM first, as on MiSTer)
static int upload_ext_rom(const char *kick)
{
	static const char *ext_names[] = { "cd32_ext.rom", "CD32_ext.rom", "kick40060.CD32.ext", "cd32ext.rom" };
	char dir[PATH_LEN], p[PATH_LEN];
	strlcpy_(dir, kick, sizeof(dir));
	char *sl = strrchr(dir, '/'); if (sl) *sl = 0; else dir[0] = 0;
	for (int d = -1; d < 3; d++) for (int i = 0; i < 4; i++) {
		snprintf_(p, sizeof(p), "%s/%s", d < 0 ? dir : search_dirs[d], ext_names[i]);
		FIL f;
		if (f_open(&f, p, FA_READ) != FR_OK) continue;
		uint32_t size = f_size(&f);
		if (size == 0x80000) {
			printf_("kick: extended ROM %s\n", p);
			kick1mb = 1;
			set_misc();
			send_file(&f, 0, 0, 0xE00000, 0x80000 >> 9);
			f_close(&f);
			return 1;
		}
		f_close(&f);
	}
	printf_("kick: no CD32 extended ROM found\n");
	return 0;
}

static int find_kickstart(void)
{
	if (cd32) {
		static const char *cd32_names[] = { "cd32.rom", "CD32.rom", "kick40060.CD32", "kick_cd32.rom" };
		int ok = cd32_kick[0] && upload_kickstart(cd32_kick);
		for (int d = 0; d < 3 && !ok; d++) for (int i = 0; i < 4 && !ok; i++) {
			char p[64]; snprintf_(p, sizeof(p), "%s/%s", search_dirs[d], cd32_names[i]);
			if (upload_kickstart(p)) { strlcpy_(cd32_kick, p, sizeof(cd32_kick)); ok = 1; }
		}
		if (ok && !kick1mb) upload_ext_rom(cd32_kick);
		return ok;
	}
	if (kick_path[0] && upload_kickstart(kick_path)) return 1;
	static const char *names[] = { "kick.rom", "KICK.ROM", "kick13.rom", "kick31.rom" };
	static const char *names_aga[] = { "kick_a1200.rom", "kick31.rom", "kick.rom", "KICK.ROM" };
	for (int d = 0; d < 3; d++) for (int i = 0; i < 4; i++) {
		char p[64]; snprintf_(p, sizeof(p), "%s/%s", search_dirs[d], aga_build ? names_aga[i] : names[i]);
		if (upload_kickstart(p)) { strlcpy_(kick_path, p, sizeof(kick_path)); return 1; }
	}
	return 0;
}

static void set_video(void)
{
	VIDEO = scanlines | (hdmifit << 2) | (hpos << 3) | (statusbar << 9) | ((hdmitiming == 2) << 10) | ((hdmitiming == 1) << 11) | (!hdmimute << 12) | (hdmiinfo << 13) | ((hdmitiming == 3) << 14) | (forcepal << 15);
}

// The Next's own video setting, as NextZXOS keeps it: scandoubler=0 is
// 15 kHz RGB for SCART, 1 is 31 kHz VGA (timing=7 is HDMI, also 31 kHz)
static void next_cfg_load(void)
{
	FIL f; UINT n;
	// on whichever card the Next keeps its settings (SD0 first, then SD1)
	if (f_open(&f, "0:/machines/next/config.ini", FA_READ) != FR_OK &&
	    f_open(&f, "1:/machines/next/config.ini", FA_READ) != FR_OK) { printf_("next: no config.ini\n"); return; }
	char *data = (char *)scratch;
	f_read(&f, data, sizeof(scratch) - 1, &n);
	data[n] = 0;
	f_close(&f);
	for (char *l = data; *l; ) {
		char *e = strchr(l, '\n'); if (e) *e = 0;
		char *r = strchr(l, '\r'); if (r) *r = 0;
		char *c = strchr(l, ';'); if (c) *c = 0;
		while (*l == ' ' || *l == '\t') l++;
		if (!memcmp(l, "scandoubler", 11)) {
			char *v = strchr(l, '=');
			if (v) { v++; while (*v == ' ') v++; next_rgb = *v == '0'; }
		}
		if (!e) break;
		l = e + 1;
	}
	printf_("next: config.ini %s\n", next_rgb < 0 ? "has no scandoubler line" : next_rgb ? "RGB 15 kHz" : "VGA/HDMI 31 kHz");
}

static void set_misc(void)
{
	set_video();
	video15k = vga_mode == 2 || (vga_mode == 0 && next_rgb == 1);
	misc_shadow = (video15k ? MISC_RGB15K : 0) | (hdmi_audio ? 0 : MISC_DVI) | (kick1mb ? MISC_KICK1MB : 0) | (cd32 ? MISC_CD32 : 0);
	for (int i = JI_X; i < JI_COUNT; i++) if (keymap[i] != JOYMAP_NONE) misc_shadow |= MISC_MDPAD;
	MISC = misc_shadow;
}

static uint8_t hdd_config(void)
{
	uint8_t p0 = ide_present(0), p1 = ide_present(1);
	// bit 5: keep IDE on Gayle with a 68020 (MiSTer's "fast IDE" is not here)
	return 0x20 | ((p0 || p1) ? (0x01 | (p0 ? 0x02 : 0) | (p1 ? 0x04 : 0)) : 0);
}

// ------------------------------------------------------------ core control
// floppy drives ([3:2] is the count less one) and speed ([0] turbo)
static void set_floppy(void) { spi_uio_cmd8(UIO_MM2_FLP, ((fdrives - 1) << 2) | fspeed); }

static void apply_config(int reload_kick)
{
	uint8_t rstval = SPI_CPU_HLT;
	spi_uio_cmd8(UIO_MM2_RST, rstval);
	spi_uio_cmd8(UIO_MM2_HDD, hdd_config());
	spi_uio_cmd8(UIO_MM2_MEM, chipram | extram_bits[extram]);
	spi_uio_cmd8(UIO_MM2_CPU, aga_build ? cpu_bits[cputype] | (fastchip ? 0x04 : 0) | (fastkick ? 0x08 : 0) : 0x00);
	spi_uio_cmd8(UIO_MM2_CHIP, chipset | (ntsc && !forcepal ? 0x02 : 0));
	pi_ctrl(pi_ctl);                           // which Pi board the Amiga finds when it starts
	set_floppy();
	cd_speed_reg();

	if (reload_kick) {
		rstval |= SPI_RST_CPU | SPI_CPU_HLT;
		spi_uio_cmd8(UIO_MM2_RST, rstval);
		if (!find_kickstart()) {
			printf_("kick: none found\n");
			return;                            // stay halted; the menu explains
		}
	}
	rstval |= SPI_RST_USR | SPI_RST_CPU;
	spi_uio_cmd8(UIO_MM2_RST, rstval);
	spi_uio_cmd8(UIO_MM2_RST, 0);

	spi_uio_cmd16(UIO_MM2_VID, 0);
	spi_uio_cmd8(UIO_MM2_AUD, stereo_mix);
	spi_uio_cmd16(UIO_MM2_JOY, (joyswap ? 0x08 : 0) | (cd32 || padmode ? 0x04 : 0));   // swap ports; CD32 pads
	input_set_joymap(keymap, !joyswap);   // Minimig: _joy1 (Next port 2) feeds Amiga port 2 unless swapped
	if (cd32) cd32_init();
}

// ------------------------------------------------------------ Pi memory (AGA)
// The Next's Pi Zero becomes a 4 MB memory board (next/pi_bridge.v) while
// pi/piram.c runs on it.  Under NextPi it is typed into the Pi's serial
// console as base64 and started, before the Amiga starts (the board is
// only offered by autoconfig if it is running at that moment).
// the board is 64 MB (Zorro III): its program has that much, the CPU is a 68020
// and the menu asks for it.  Otherwise it is the 4 MB board (Zorro II), which
// Kickstart uses after the 1 MB board, not before it.
static int pi_64m(void) { return (PI_CTRL & 4) && cputype >= 2 && pi64; }

// for the menu and the startup screen: 0 no Pi, 1 it failed (pi_why), 2 the
// program runs, 3 this machine does not use it (the Pi is left alone),
// 4 a Pi is there but its console did not answer, 5 the user gave up
static uint8_t pi_state;
static char    pi_why[36];
static const char *pi_note_text;        // what is being done now, while it is
static uint8_t pi_ui;                   // where that goes: 1 the startup screen, 2 the menu's footer
static uint8_t pc_armed, pc_gave_up;

static void draw_footer(const char *text, int warn);
static void startup_draw(int secs);

// ---- what pi_con.h asks for
static void pc_feed(int c);
static int  pc_rx(void) { uint32_t v = PI_RX; return (v & 0x100) ? (int)(v & 0xFF) : -1; }
static void pc_tx(uint8_t c) { while (UART & 1) { int r = pc_rx(); if (r >= 0) pc_feed(r); } UART = c; }
static uint32_t pc_ms(void) { return MS_TIMER; }
// a key gives up, once all keys have been up (Enter is still down when Apply starts this)
static int pc_abort(void)
{
	if (pc_gave_up) return 1;
	if (!(KEYB_LO | KEYB_HI)) { pc_armed = 1; return 0; }
	if (pc_armed) pc_gave_up = 1;
	return pc_gave_up;
}
static void pc_note(const char *t)
{
	pi_note_text = t;                          // (no printf_ here: the UART is the Pi's console now)
	if (pi_ui == 1) startup_draw(-1);
	else if (pi_ui == 2) { draw_footer(t, 0); osd_update(); }
}
#include "pi_con.h"

#ifdef SIM
// simulation: the Pi model has no console; the program is "typed" unanswered
static void pi_puts(const char *s)
{
	while (*s) { while (UART & 1) ; UART = (uint8_t)*s++; }
}
static void pi_start_blind(void)
{
	pi_ctrl(0);                                // bridge off while the program is (re)started
	printf_("pi: starting the memory program through the Pi's console\n");
	while (UART & 1) ;
	pi_ctrl(1);                                // from here the UART types into the Pi
	pi_puts("\x03\r");                         // Ctrl-C, in case something is running
	delay_ms(300);
	// AlpineNext asks for a login (root / nextpi); at a shell prompt (NextPi,
	// or already logged in) these two lines are only unknown commands
#ifdef SIM
#define PI_LOGIN_MS(n) 5
#else
#define PI_LOGIN_MS(n) (n)
#endif
	pi_puts("root\r");   delay_ms(PI_LOGIN_MS(700));
	pi_puts("nextpi\r"); delay_ms(PI_LOGIN_MS(1500));
	pi_puts("killall anpiram 2>/dev/null\r");   // one left from an earlier start
	pi_puts("D=/tmp; [ -d /ram ] && D=/ram\r"); // AlpineNext's RAM disk, else /tmp
	// The program runs at real-time priority; Linux keeps 5% for itself,
	// taken here as half a millisecond in every ten rather than 50 ms in
	// every second.  AlpineNext's tape player is stopped (in the background:
	// the console keeps reading what is typed).  On NextPi these do nothing.
	pi_puts("echo 9500 >/proc/sys/kernel/sched_rt_runtime_us; echo 10000 >/proc/sys/kernel/sched_rt_period_us\r");
	pi_puts("(rc-service tapeplayer stop) >/dev/null 2>&1 &\r");
	delay_ms(200);
	pi_puts("base64 -d >$D/anpiram <<'ANPI'\r");
	for (int i = 0; pi_prog_b64[i]; i++) { pi_puts(pi_prog_b64[i]); pi_puts("\r"); delay_ms(5); }
	pi_puts("ANPI\r");
	while (UART & 1) ;
	pi_ctrl(3);                                // the bridge may arm when the program announces itself
	pi_puts("chmod 755 $D/anpiram && $D/anpiram\r");
	while (UART & 1) ;
	pi_ctrl(2);
	uint32_t t0 = MS_TIMER;
	while (!(PI_CTRL & 2) && MS_TIMER - t0 < 3000) ;
	if (!(PI_CTRL & 2)) pi_ctrl(0);
	pi_state = (PI_CTRL & 2) ? 2 : 1;
	printf_("pi: memory program %s\n", pi_64m() ? "running: 64 MB" : (PI_CTRL & 2) ? "running: 4 MB" : "did not start");
}
#endif

// The Pi memory program, started if this machine uses it (Extra RAM: 1M
// fast, so Bananas and Banana Split) and a Pi is there; otherwise the Pi is
// not touched.  It waits for a Pi that is still starting up.
static void pi_start(void)
{
	pi_ctrl(0);                                // bridge off while the program is (re)started
	pi_state = 0; pi_why[0] = 0; pi_note_text = 0;
	if (!aga_build) return;
	if (!pi_use()) { pi_state = 3; return; }
	if (!(PI_CTRL & 1)) { printf_("pi: no Pi serial console\n"); return; }
#ifdef SIM
	pi_start_blind();
#else
	pc_armed = pc_gave_up = 0;
	while (UART & 1) ;
	pi_ctrl(1);                                // from here the UART types into the Pi
	if (pc_prepare()) {
		pc_note("Starting the Pi memory");
		while (UART & 1) ;
		pi_ctrl(3);                            // the bridge may arm when the program announces itself
		pc_puts("chmod 755 $D/anpiram && $D/anpiram\r");
		while (UART & 1) ;
		pi_ctrl(2);
		uint32_t t0 = MS_TIMER;
		while (!(PI_CTRL & 2) && MS_TIMER - t0 < 3000) ;
	}
	if (PI_CTRL & 2) pi_state = 2;
	else {
		pi_ctrl(0);
		pi_state = pc_gave_up ? 5 : pc_seen ? 1 : 4;
		const char *t = pc_tail; while (*t == ' ') t++;
		snprintf_(pi_why, sizeof(pi_why), "Pi (%c): %s", pc_step, t);
	}
	pi_note_text = 0;
	printf_("pi: memory program %s\n", pi_64m() ? "running: 64 MB" : (PI_CTRL & 2) ? "running: 4 MB" : pi_why);
#endif
}

// before the Amiga restarts with changed settings: the Pi program started if
// the machine now uses it, stopped if it no longer does
static void pi_sync(void)
{
	if (!aga_build) return;
	if (pi_use()) { if (!(PI_CTRL & 2)) { pi_ui = 2; pi_start(); pi_ui = 0; } }
	else if (PI_CTRL & 2) {
		pi_ctrl(1);
		pc_tx(3); while (UART & 1) ;           // Ctrl-C: the program ends, the Pi has its processor back
		pi_ctrl(0);
		pi_state = 3;
	}
}

static void amiga_reset(void)
{
	spi_uio_cmd8(UIO_MM2_RST, SPI_RST_USR | SPI_RST_CPU);
	spi_uio_cmd8(UIO_MM2_RST, 0);
}

static void set_cd(const char *path)
{
	strlcpy_(cd_path, path ? path : "", sizeof(cd_path));
	if (!cd_path[0] || !cd_open(cd_path)) { cd_close(); cd_path[0] = 0; }
	cd32_set_cd(cd_path);
}

// ------------------------------------------------------------ changes that wait for Apply
// The main menu's machine lines (machine, Kickstart, chipset, memory, CPU)
// and the hard disks restart the Amiga, so they are not acted on one at a
// time: the menu edits a draft, and "Apply changes and reset" does it all at
// once.  Leaving the menu without Apply drops the draft.  The menu code works
// on the usual variables: the draft is swapped in around it.
static struct {
	int     machine;
	uint8_t chipset, chipram, extram, cputype, pi64;
	char    kick[PATH_LEN];
	uint8_t cd32;
	char    cd32_kick[PATH_LEN];
	char    hd[2][PATH_LEN];
} draft;
static int pending;                 // the draft differs from what is running

// mode 0: draft = running, 1: swap the two, 2: only compare; 1 = they differed
static int dx(void *a, void *b, int n, int mode)
{
	uint8_t *p = a, *q = b; int diff = 0;
	for (; n--; p++, q++) {
		uint8_t t = *q;
		if (t != *p) diff = 1;
		if (mode != 2) { *q = *p; if (mode == 1) *p = t; }
	}
	return diff;
}

static int draft_xfer(int mode)
{
	int diff = dx(&machine, &draft.machine, sizeof(machine), mode);
	diff |= dx(&chipset, &draft.chipset, 1, mode);
	diff |= dx(&chipram, &draft.chipram, 1, mode);
	diff |= dx(&extram,  &draft.extram,  1, mode);
	diff |= dx(&cputype, &draft.cputype, 1, mode);
	diff |= dx(&pi64, &draft.pi64, 1, mode);
	diff |= dx(kick_path, draft.kick, PATH_LEN, mode);
	diff |= dx(&cd32, &draft.cd32, 1, mode);
	diff |= dx(cd32_kick, draft.cd32_kick, PATH_LEN, mode);
	diff |= dx(hd_path, draft.hd, sizeof(hd_path), mode);
	return diff;
}

// a pointer into one of the swapped names, once they are swapped back
static const char *draft_ptr(const char *p)
{
	if (!p) return p;
	if (p >= kick_path && p < kick_path + PATH_LEN) return draft.kick + (p - kick_path);
	if (p >= cd32_kick && p < cd32_kick + PATH_LEN) return draft.cd32_kick + (p - cd32_kick);
	if (p >= hd_path[0] && p < hd_path[0] + 2 * PATH_LEN) return draft.hd[0] + (p - hd_path[0]);
	return p;
}

static int  draft_cd32(void) { return pending ? draft.cd32 : cd32; }
static int  hd_loaded(int u) { return pending ? draft.hd[u][0] != 0 : ide_present(u); }
static void draft_hd(int unit, const char *path)
{
	strlcpy_(draft.hd[unit], path ? path : "", PATH_LEN);
	pending = draft_xfer(2);
}

static void apply_pending(void)
{
	int reload = machine != draft.machine || strcmp(kick_path, draft.kick) != 0;
	int hdch[2];
	reload |= cd32 != draft.cd32 || strcmp(cd32_kick, draft.cd32_kick) != 0;
	for (int u = 0; u < 2; u++) hdch[u] = strcmp(hd_path[u], draft.hd[u]) != 0;
	draft_xfer(1);                    // the draft is now what runs
	pending = 0;
	cfg_sanitise();
	pi_sync();
	set_misc();
	for (int u = 0; u < 2; u++) if (hdch[u]) ide_open(u, hd_path[u]);
	if (cd32 && cd_path[0] && !cd_mounted()) set_cd(cd_path);
	apply_config(reload);
	cfg_save();
	draft_xfer(0);
}

// ------------------------------------------------------------ scrolling names
// A name too long for its place on the selected line scrolls: a pause, then a
// column every 180 ms to the end, a pause, and back to the start.
static const char *sc_text;
static int sc_line = -1, sc_col, sc_width, sc_len, sc_off;
static uint32_t sc_t;

static void scroll_set(int line, int col, int width, const char *s)
{
	int n = strlen(s);
	if (n <= width || width < 4) return;
	sc_line = line; sc_col = col; sc_width = width; sc_text = s; sc_len = n; sc_off = 0;
	sc_t = millis() + 1000;
}

static void menu_tick(void)
{
	if (sc_line < 0 || !sc_text || (int32_t)(millis() - sc_t) < 0) return;
	int max = sc_len - sc_width;
	if (sc_off >= max) { sc_off = 0; sc_t = millis() + 1000; }
	else { sc_off++; sc_t = millis() + (sc_off >= max ? 1200 : 180); }
	osd_field(sc_line, sc_col, sc_width, sc_text + sc_off);
	osd_update();
}

// ------------------------------------------------------------ menu
enum { M_MAIN, M_FILES, M_OPTS, M_VIDEO, M_SYS };
// file targets: 0/1 = DF0/DF1, 2 = Kickstart, 3/4 = HD0/HD1
enum { T_DF0, T_DF1, T_KICK, T_HD0, T_HD1, T_CD };
static int menu_mode, menu_sel, menu_top, file_target;
static char cur_dir[128] = "/amiga";

// The file list takes any number of entries.  Only a window of WN of them,
// in order (folders first, then by name), is held, in the 4 KB scratch buffer:
// its other users (settings file, Kickstart key, CD cue sheet, CD32 save
// memory) never run while a file list is on screen (scratch_names).  Lines
// outside the window read the folder again.  The first nhead lines are fixed:
// Eject, Parent folder, the other drives.
#define WN 30                  // 30 x 132 bytes: fits the 4 KB scratch buffer
#define NLEN (FF_MAX_LFN + 4)
#define win_name(i) ((char *)scratch + (i) * NLEN)
static const char *head_name[2 + FF_VOLUMES];
static uint8_t head_dir[2 + FF_VOLUMES];     // 2 Eject, 1 a folder
static int     nhead, n_entries, file_count;   // fixed lines, folder entries, all lines
static int     win0, win_n;                    // the window: first entry and how many
static uint8_t win_dir[WN], win_ord[WN];       // per slot; slot of each window place
static char    bound[NLEN];

// folders first, then by name
static int keycmp(int d1, const char *n1, int d2, const char *n2)
{
	if (d1 != d2) return d2 - d1;
	return strcasecmp(n1, n2);
}

// a folder entry for this list: 1 a folder, 0 a file, -1 neither
static int list_match(FILINFO *fi)
{
	if (fi->fattrib & (AM_HID | AM_SYS)) return -1;
	if (fi->fattrib & AM_DIR) return 1;
	const char *want = file_target == T_KICK ? ".rom" : file_target == T_CD ? ".cue" : file_target >= T_HD0 ? ".hdf" : ".adf";
	const char *ext = strrchr(fi->fname, '.');
	if (!ext) return -1;
	if (!strcasecmp(ext, want)) return 0;
	if (file_target == T_CD && !strcasecmp(ext, ".iso")) return 0;
	if (file_target == T_KICK && draft_cd32() && !strcasecmp(ext, ".cd32")) return 0;   // kick40060.CD32
	return -1;
}

// Reads the folder into the window.  mode 0: from the first entry; 1: the
// entries after (bdir, bound); 2: from (bdir, bound) on; 3: the entries before it.
static void list_read(int mode, int bdir)
{
	DIR d; FILINFO fi;
	int n = 0, elig = 0;
	win_n = 0;
	if (f_opendir(&d, cur_dir[0] ? cur_dir : "/") == FR_OK) {
		while (f_readdir(&d, &fi) == FR_OK && fi.fname[0]) {
			int dir = list_match(&fi);
			if (dir < 0) continue;
			n++;
			int c = mode ? keycmp(dir, fi.fname, bdir, bound) : 1;
			if (mode == 1 ? c <= 0 : mode == 2 ? c < 0 : mode == 3 ? c >= 0 : 0) continue;
			elig++;
			int p = win_n, slot;
			while (p > 0 && keycmp(dir, fi.fname, win_dir[win_ord[p - 1]], win_name(win_ord[p - 1])) < 0) p--;
			if (mode == 3 && win_n == WN) {              // keeps the last WN: drop the first
				if (p == 0) continue;
				slot = win_ord[0];
				for (int i = 0; i < p - 1; i++) win_ord[i] = win_ord[i + 1];
				win_ord[p - 1] = slot;
			}
			else {                                       // keeps the first WN: drop the last
				if (p >= WN) continue;
				if (win_n == WN) slot = win_ord[WN - 1];
				else slot = win_n++;
				for (int i = win_n - 1; i > p; i--) win_ord[i] = win_ord[i - 1];
				win_ord[p] = slot;
			}
			strlcpy_(win_name(slot), fi.fname, NLEN);
			win_dir[slot] = dir;
		}
		f_closedir(&d);
	}
	n_entries = n;
	win0 = mode == 3 ? elig - win_n : n - elig;
	file_count = nhead + n_entries;
}

// makes sure the window holds the lines from menu_top that are on screen,
// read so that a few lines either side are held too
#define WSLACK 8
static void list_ensure(void)
{
	int top = menu_top > nhead ? menu_top - nhead : 0;
	for (int guard = 0; guard < 4096; guard++) {
		int end = menu_top + 13 - nhead;
		if (end > n_entries) end = n_entries;
		if (top >= end) return;
		if (top >= win0 && end <= win0 + win_n) return;
		if (!win_n) { list_read(0, 0); if (!win_n) return; continue; }
		int last = win0 + win_n - 1, b, mode;
		if (top < win0) {                         // up: the entries before one held
			b = end + WSLACK;
			if (b > last) b = last;
			if (b < win0) b = win0;
			mode = 3;
		}
		else if (top <= last) {                   // down: from one held on
			b = top - WSLACK;
			if (b < win0) b = win0;
			mode = 2;
		}
		else { b = last; mode = 1; }              // further down: after the last held
		int sl = win_ord[b - win0];
		strlcpy_(bound, win_name(sl), NLEN);
		list_read(mode, win_dir[sl]);
	}
}

// line n of the list (on screen, so in the window)
static const char *line_name(int n)
{
	if (n < nhead) return head_name[n];
	int r = n - nhead - win0;
	return r >= 0 && r < win_n ? win_name(win_ord[r]) : "";
}
static int line_dir(int n)
{
	if (n < nhead) return head_dir[n];
	int r = n - nhead - win0;
	return r >= 0 && r < win_n ? win_dir[win_ord[r]] : 0;
}

static const char *basename_(const char *p) { const char *s = strrchr(p, '/'); return s ? s + 1 : p; }

// the top of a card: "", "/", "0:", "0:/", "1:", "1:/"
static int at_root(const char *p)
{
	if (p[0] && p[1] == ':') p += 2;
	return !p[0] || !strcmp(p, "/");
}
static int is_card_name(const char *n) { return n[0] >= '0' && n[0] < '0' + FF_VOLUMES && n[1] == ':' && !n[2]; }
// "SD card 0", or "SD card 0 part 2" for a further partition
static void drive_label(char *o, char d)
{
	int v = d - '0';
	if (v < 2) snprintf_(o, 24, "SD card %d", v);
	else snprintf_(o, 24, "SD card %d part %d", (v - 2) / 3, (v - 2) % 3 + 2);
}

static void scan_dir(void)
{
	scratch_names = 1;
	nhead = 0;
	// a loaded drive gets an eject line at the top (works from a joypad too)
	int loaded = file_target == T_CD ? cd_path[0] != 0 :
	             file_target <= T_DF1 ? df[file_target].status != 0 :
	             file_target >= T_HD0 ? hd_loaded(file_target - T_HD0) : 0;
	if (loaded) { head_name[nhead] = "Eject"; head_dir[nhead++] = 2; }
	if (!at_root(cur_dir)) { head_name[nhead] = ".."; head_dir[nhead++] = 1; }
	else {
		// at the top of a drive: the other drives are folders too
		int here = (cur_dir[0] && cur_dir[1] == ':') ? cur_dir[0] - '0' : home_card;
		static char dn[FF_VOLUMES][3];
		for (int v = 0; v < FF_VOLUMES; v++)
			if (card_ok[v] && v != here) { dn[v][0] = '0' + v; dn[v][1] = ':'; dn[v][2] = 0; head_name[nhead] = dn[v]; head_dir[nhead++] = 1; }
	}
	list_read(0, 0);
}

enum { MI_DF0, MI_DF1, MI_HD0, MI_HD1, MI_MACHINE, MI_KICK, MI_CHIP, MI_CHIPRAM, MI_EXTRAM, MI_CPU, MI_VIDEO, MI_OPTS, MI_SYS, MI_RESET, MAIN_ITEMS };
// controls page (it scrolls): three settings, the Amiga joystick's functions
// with the pad buttons that do them, four pad buttons as keys, and defaults
#define KEY_ROWS 4
enum { OI_SWAP, OI_HDMI, OI_MIX, OI_FN0, OI_KEY0 = OI_FN0 + JI_COUNT, OI_DEF = OI_KEY0 + KEY_ROWS, OPT_ITEMS };
enum { VI_SCAN, VI_FIT, VI_HPOS, VI_HTIM, VI_VGA, VI_BOXES, VI_HDMI, VID_ITEMS };
// drives and system page; the last three are the 68020's and the CD32's (AGA core)
enum { SI_FSPEED, SI_FDRIVES, SI_DSND, SI_TV, SI_NCLK, SI_FPAL, SI_PAD, SI_FCHIP, SI_FKICK, SI_CDSPEED, SI_CTEST, SYS_ITEMS_ALL };
#define SYS_ITEMS (aga_build ? SYS_ITEMS_ALL : SI_FCHIP)
static const char *const scan_names[4] = { "off", "light (25%)", "medium (50%)", "dark (75%)" };
// the functions in the order shown, and their names
static const uint8_t fn_order[JI_COUNT] = { JI_FIRE1, JI_FIRE2, JI_UP, JI_DOWN, JI_LEFT, JI_RIGHT, JI_START, JI_Y, JI_Z, JI_A, JI_X };
static const char *const fn_names[JI_COUNT] = { "Right", "Left", "Down", "Up", "Fire 1", "Fire 2", "CD32 Yellow", "CD32 Green", "CD32 Forward", "CD32 Reverse", "CD32 Play" };
// the pad's buttons (Mega Drive names)
static const char *const pad_names[JI_COUNT] = { "Right", "Left", "Down", "Up", "B", "C", "X", "A", "Z", "Y", "Start" };
static int capture_item = -1;        // the row waiting: for a pad button, or for a key then a button
static uint8_t capture_key = 0xFF;   // key row: the Amiga key taken, waiting for the button
static int opt_top;                  // controls page: first row on screen

// what input i does: 0x80|f joystick function f, or an Amiga key
static uint8_t input_does(int i) { return keymap[i] == JOYMAP_NONE ? (JOYMAP_JOY | i) : keymap[i]; }
// the k-th input moved to a key, or -1
static int key_row_input(int k)
{
	for (int i = 0; i < JI_COUNT; i++) if (keymap[i] < 0x68 && k-- == 0) return i;
	return -1;
}
static void joymap_changed(void) { set_misc(); input_set_joymap(keymap, !joyswap); cfg_save(); }

// a main menu line whose value is a file name: it scrolls when selected
static void item_name(int l, const char *icon, const char *label, const char *value, int sel)
{
	int lc = strlen(label);
	osd_item(l, icon, label, value, sel, 0);
	if (sel) scroll_set(l, 4 + lc, 27 - lc, value);
}

// (with a draft waiting, hd_path is the draft's: see draw_menu)
static const char *hd_label(int u)
{
	if (pending) return hd_path[u][0] ? basename_(hd_path[u]) : "none";
	return ide_present(u) ? basename_(ide_name(u)) : "none";
}

// title bar: the page name on the left, the core on the right
static void draw_title(const char *page)
{
	char line[40];
	const char *core = cd32 ? "CD32" : aga_build ? "AGA" : "A500";
	if (page) snprintf_(line, sizeof(line), " %s", page);
	else snprintf_(line, sizeof(line), " " VERSION);
	int n = strlen(line), c = strlen(core);
	while (n < OSD_COLS - c - 1) line[n++] = ' ';
	strlcpy_(line + n, core, sizeof(line) - n);
	osd_print(0, line, 0);
	osd_style(0, ST_TITLE);
}

static void draw_footer(const char *text, int warn)
{
	char line[40];
	snprintf_(line, sizeof(line), " %s", text);
	osd_print(15, line, 0);
	osd_style(15, warn ? ST_WARN : ST_FOOT);
}

static void draw_menu(void)
{
	char v[40];
	osd_clear();
	sc_line = -1; sc_text = 0;
	if (menu_mode != M_FILES) scratch_names = 0;
	if (menu_mode == M_MAIN) {
		draw_title(0);
		int live_cd32 = cd32;             // the drive lines act at once, on what is running
		if (pending) draft_xfer(1);       // the rest shows the choices waiting for Apply
		for (int i = 0; i < MAIN_ITEMS; i++) {
			int sel = i == menu_sel, l = 1 + i;
			switch (i) {
			case MI_DF0: item_name(l, IC_FLOPPY, "DF0", df[0].status ? basename_(df[0].name) : "empty", sel); break;
			case MI_DF1:
				if (live_cd32) item_name(l, IC_CD, "CD", cd_path[0] ? basename_(cd_path) : "empty", sel);
				else           item_name(l, IC_FLOPPY, "DF1", df[1].status ? basename_(df[1].name) : "empty", sel);
				break;
			case MI_HD0: item_name(l, IC_HDD, "DH0", hd_label(0), sel); break;
			case MI_HD1: item_name(l, IC_HDD, "DH1", hd_label(1), sel); break;
			case MI_MACHINE: osd_item(l, IC_MACHINE, "Machine", machine_name(), sel, 1); break;
			case MI_KICK: {
				const char *kp = cd32 ? cd32_kick : kick_path;
				item_name(l, IC_KICK, "Kickstart", kp[0] ? basename_(kp) : "none", sel);
				break; }
			case MI_CHIP:    osd_item(l, IC_CHIPSET, "Chipset", chipset_name(), sel, 1); break;
			case MI_CHIPRAM: osd_item(l, IC_RAM, "Chip RAM", chipram_names[chipram], sel, 1); break;
			case MI_EXTRAM:
				// the Pi memory board, while its program is running, is 4 MB more
				// (64 MB to a 68020, from a Pi program that has it; else 4 MB)
				if (aga_build && (PI_CTRL & 2) && pi_use()) { snprintf_(v, sizeof(v), "%s +%s Pi", extram_names[extram], pi_64m() ? "64M" : "4M"); osd_item(l, IC_RAM, "Extra RAM", v, sel, 1); }
				else osd_item(l, IC_RAM, "Extra RAM", extram_names[extram], sel, 1);
				break;
			case MI_CPU:     osd_item(l, IC_CPU, "CPU", aga_build ? cpu_names[cputype] : "68000 exact", sel, aga_build); break;
			case MI_VIDEO:   osd_item(l, IC_VIDEO, "Video", "\x1f", sel, 0); break;
			case MI_OPTS:    osd_item(l, IC_JOYSTICK, "Controls and audio", "\x1f", sel, 0); break;
			case MI_RESET:   osd_item(l, IC_RESET, pending ? "Apply changes and reset" : "Reset Amiga", 0, sel, 0); break;
			case MI_SYS:     osd_item(l, IC_FLOPPY, "Drives and system", "\x1f", sel, 0); break;
			}
		}
		// group the lines: drives, machine, pages, actions
		osd_rule(1 + MI_HD1); osd_rule(1 + MI_CPU); osd_rule(1 + MI_SYS);
		if (!sd_mounted) draw_footer("No SD card (FAT32 or exFAT)", 1);
		else if (cd32 && !cd32_kick[0]) draw_footer("Put cd32.rom in /amiga/", 1);
		else if (!cd32 && !kick_path[0]) draw_footer("Put kick.rom in /amiga/", 1);
		else if ((menu_sel == MI_HD0 || menu_sel == MI_HD1) && ide_present(menu_sel - MI_HD0)) {
			uint32_t c, e, lba; uint8_t cmd; ide_stats(&c, &e, &cmd, &lba);
			if (e) snprintf_(v, sizeof(v), "IDE %u/%u err %02X @%u", (unsigned)c, (unsigned)e, cmd, (unsigned)lba);
			else snprintf_(v, sizeof(v), "IDE %u cmds 0 errs  Del eject", (unsigned)c);
			draw_footer(v, e != 0);
		}
		else if (menu_sel <= MI_HD1) draw_footer(live_cd32 && menu_sel == MI_DF1 ? "Enter choose CD   Del eject" : "Enter choose   Del eject", 0);
		else if (menu_sel == MI_EXTRAM && aga_build && !pending) {
			// the Pi memory board's state, on the line it belongs to
			if (PI_CTRL & 2)        draw_footer(pi_64m() ? "Pi memory: running, 64 MB" : (PI_CTRL & 4) && cputype >= 2 ? "Pi memory: 4 MB (64 MB: \x1f)" : "Pi memory: running, 4 MB", 0);
			else if (!(PI_CTRL & 1)) draw_footer("Pi memory: no Pi found", 0);
			else if (!pi_use())     draw_footer("Pi memory: with 1M fast (Apply)", 0);
			else if (pi_state == 2) draw_footer("Pi memory: stopped", 1);
			else if (pi_state == 1) draw_footer(pi_why, 1);
			else if (pi_state == 5) draw_footer("Pi memory: skipped (a key was held)", 1);
			else if (pi_state == 4) draw_footer("Pi memory: the Pi did not answer", 1);
			else                    draw_footer("Pi memory: starts at Apply", 0);
		}
		else if (menu_sel >= MI_MACHINE && menu_sel <= MI_CPU && menu_sel != MI_KICK) draw_footer(pending ? "\x1e \x1f change   Apply when done" : "\x1e \x1f change   Esc close", 0);
		else if (pending) draw_footer(menu_sel == MI_RESET ? "Enter apply and reset" : "Changes wait: Esc drops them", 0);
		else draw_footer("Enter select   Esc close", 0);
		if (pending) { draft_xfer(1); sc_text = draft_ptr(sc_text); }
	}
	else if (menu_mode == M_VIDEO) {
		draw_title("Video");
		for (int i = 0; i < VID_ITEMS; i++) {
			int sel = i == menu_sel, l = 1 + i;
			switch (i) {
			case VI_SCAN:  osd_item(l, IC_VIDEO, "Scanlines", scan_names[scanlines], sel, 1); break;
			case VI_FIT:   osd_item(l, IC_VIDEO, "HDMI width", hdmifit ? "fit 754 px" : "720 px sharp", sel, 1); break;
			case VI_HPOS:
				if (hdmifit) strlcpy_(v, "(fit)", sizeof(v));
				else snprintf_(v, sizeof(v), "%s%d", hpos > 17 ? "+" : hpos < 17 ? "-" : "", hpos > 17 ? hpos - 17 : 17 - hpos);
				osd_item(l, IC_VIDEO, "HDMI position", v, sel, !hdmifit); break;
			case VI_HTIM:  osd_item(l, IC_VIDEO, "HDMI timing", hdmitiming_names[hdmitiming], sel, 1); break;
			case VI_VGA:   osd_item(l, IC_VIDEO, "VGA", vga_mode == 1 ? "31 kHz" : vga_mode == 2 ? "15 kHz RGB" : video15k ? "as Next: RGB" : "as Next: 31 kHz", sel, 1); break;
			case VI_BOXES: osd_item(l, IC_VIDEO, "Status boxes", statusbar ? "on" : "off", sel, 1); break;
			case VI_HDMI:  osd_item(l, IC_VIDEO, "HDMI seen", "Enter clears", sel, 0); break;
			}
		}
		// what the HDMI output has met since the counts were cleared (to report)
		{
			uint32_t st = HDMI_SEEN, fr = HDMI_FRAMES;
			char a[32];
			if (st & 0x8000) strlcpy_(a, "own timing", sizeof(a));
			else snprintf_(a, sizeof(a), "%s%s", st & 0x4000 ? "480" : "576", st & 0x800 ? "i" : "p");
			if (st & 0x2000) strlcat_(a, " (passing)", sizeof(a));
			if (st & 0x1000) strlcat_(a, " (changing)", sizeof(a));
			// exact timing: in step, finding its place, or a screen it does not cover
			if (hdmitiming == 3 && !(st & 0x8000)) strlcat_(a, !(fr & 3) ? ", not exact" : fr & 4 ? ", exact" : ", seeking", sizeof(a));
			osd_item(9, IC_VIDEO, "  Now", a, 0, 0);
			snprintf_(a, sizeof(a), "%u clocks", (unsigned)(st & 0x7FF));
			osd_item(10, IC_VIDEO, "  Line", a, 0, 0);
			snprintf_(a, sizeof(a), "%u x %u", (unsigned)((fr >> 10) & 0x7FF), (unsigned)((fr >> 21) & 0x3FF));
			osd_item(11, IC_VIDEO, "  Picture", a, 0, 0);
			snprintf_(a, sizeof(a), "%u", (unsigned)(st >> 24));
			osd_item(12, IC_VIDEO, "  Mode changes", a, 0, 0);
			snprintf_(a, sizeof(a), "%u (%s clock)", (unsigned)((st >> 16) & 0x7F), fr & 0x80000000u ? "NTSC" : "PAL");
			osd_item(13, IC_VIDEO, "  HDMI restarts", a, 0, 0);
		}
		draw_footer(menu_sel == VI_HDMI ? "Enter: count again from now" : "\x1e \x1f change   Esc back", 0);
	}
	else if (menu_mode == M_SYS) {
		draw_title("Drives and system");
		for (int i = 0; i < SYS_ITEMS; i++) {
			int sel = i == menu_sel, l = 1 + i;
			switch (i) {
			case SI_FSPEED:  osd_item(l, IC_FLOPPY, "Floppy speed", fspeed ? "turbo" : "normal", sel, 1); break;
			case SI_FDRIVES: osd_item(l, IC_FLOPPY, "Floppy drives", fdrives == 1 ? "DF0 only" : "DF0 and DF1", sel, 1); break;
			case SI_DSND:    osd_item(l, IC_AUDIO, "Drive sounds", drivesnd_names[drivesnd], sel, 1); break;
			case SI_TV:      osd_item(l, IC_VIDEO, "TV standard", ntsc ? "NTSC" : "PAL", sel, 1); break;
			case SI_NCLK:    osd_item(l, IC_VIDEO, "NTSC clock", ntscclk ? "NTSC" : "PAL", sel, 1); break;
			case SI_FPAL:    osd_item(l, IC_VIDEO, "Force PAL", forcepal ? "on" : "off", sel, 1); break;
			case SI_PAD:     osd_item(l, IC_JOYSTICK, "Controllers", cd32 ? "CD32 pads (CD32)" : padmode ? "CD32 pads" : "joysticks", sel, !cd32); break;
			case SI_FCHIP:   osd_item(l, IC_CPU, "68020 chip RAM", fastchip ? "fast" : "at bus speed", sel, 1); break;
			case SI_FKICK:   osd_item(l, IC_CPU, "68020 Kickstart", fastkick ? "fast" : "at bus speed", sel, 1); break;
			case SI_CDSPEED: osd_item(l, IC_CD, "CD speed", cdspeed_names[cdspeed], sel, 1); break;
			case SI_CTEST:   osd_item(l, IC_CPU, "Cache test", ctest_names[ctest], sel, 1); break;
			}
		}
		osd_rule(1 + SI_DSND); osd_rule(1 + SI_PAD); if (aga_build) { osd_rule(1 + SI_FKICK); osd_rule(1 + SI_CDSPEED); }
		draw_footer(menu_sel == SI_FSPEED ? "Turbo: some disks will not load" :
		            menu_sel == SI_DSND   ? "Clicks as the drive head steps" :
		            menu_sel == SI_NCLK   ? "NTSC: standard 480p over HDMI" :
		            menu_sel == SI_FPAL   ? "On: always 50 Hz, NTSC runs slow" :
		            menu_sel == SI_PAD    ? "\x1e \x1f change   Esc back" :
		            menu_sel == SI_CDSPEED ? "Faster: video and music may skip" :
		                                    "Used from the next reset", 0);
	}
	else if (menu_mode == M_OPTS) {
		draw_title("Controls and audio");
		for (int l = 1; l <= 14; l++) {
			int i = opt_top + l - 1, sel = i == menu_sel;
			if (i >= OPT_ITEMS) break;
			if (i == OI_SWAP) osd_item(l, IC_JOYSTICK, "Ports", joyswap ? "Next 1 = Amiga 2" : "Next 2 = Amiga 2", sel, 1);
			else if (i == OI_HDMI) osd_item(l, IC_AUDIO, "HDMI audio", hdmi_audio ? "on" : "off (DVI)", sel, 1);
			else if (i == OI_MIX) osd_item(l, IC_AUDIO, "Stereo mix", mix_names[stereo_mix], sel, 1);
			else if (i < OI_KEY0) {
				int f = fn_order[i - OI_FN0];
				char b[40]; b[0] = 0;
				for (int j = 0; j < JI_COUNT; j++)
					if (input_does(j) == (JOYMAP_JOY | f)) { if (b[0]) strlcat_(b, " ", sizeof(b)); strlcat_(b, pad_names[j], sizeof(b)); }
				osd_item(l, IC_JOYSTICK, fn_names[f], i == capture_item ? "press a button" : b[0] ? b : "none", sel, 0);
			}
			else if (i < OI_DEF) {
				char lab[8], b[40];
				int j = key_row_input(i - OI_KEY0);
				snprintf_(lab, sizeof(lab), "Key %d", i - OI_KEY0 + 1);
				if (i == capture_item) snprintf_(b, sizeof(b), capture_key == 0xFF ? "press a key" : "%s: press button", amiga_key_name(capture_key));
				else if (j >= 0) snprintf_(b, sizeof(b), "%s on %s", amiga_key_name(keymap[j]), pad_names[j]);
				else strcpy(b, "none");
				osd_item(l, IC_KEYBOARD, lab, b, sel, 0);
			}
			else osd_item(l, IC_RESET, "Default buttons", 0, sel, 0);
			if (i == OI_MIX || i == OI_KEY0 - 1 || i == OI_DEF - 1) osd_rule(l);
		}
		osd_scrollbar(1, 14, opt_top, 14, OPT_ITEMS);
		draw_footer(capture_item >= 0 ? (capture_key == 0xFF && menu_sel >= OI_KEY0 ? "Press the Amiga key   Esc cancel" : "Press the pad button   Esc cancel") :
		            menu_sel >= OI_FN0 && menu_sel < OI_KEY0 ? "Enter listen   Del default" :
		            menu_sel >= OI_KEY0 && menu_sel < OI_DEF ? "Enter set   Del clear" :
		            menu_sel == OI_DEF ? "Enter: every button as it was" : "\x1e \x1f change   Esc back", 0);
	}
	else {
		const char *what = file_target == T_KICK ? "Kickstart" : file_target == T_CD ? "CD" :
		                   file_target == T_HD0 ? "DH0" : file_target == T_HD1 ? "DH1" : file_target == T_DF1 ? "DF1" : "DF0";
		snprintf_(v, sizeof(v), "Choose %s", what);
		draw_title(v);
		for (int i = 0; i < 13; i++) {
			int n = menu_top + i;
			if (n >= file_count) break;
			const char *fn = line_name(n);
			int fd = line_dir(n), head = n < nhead;
			const char *ic = fd == 2 ? IC_EJECT : fd ? (head && !strcmp(fn, "..") ? IC_PARENT : IC_FOLDER) :
			                 file_target == T_CD ? IC_CD : file_target >= T_HD0 ? IC_HDD : file_target == T_KICK ? IC_KICK : IC_FLOPPY;
			char dl[24];
			if (head && is_card_name(fn)) drive_label(dl, fn[0]);
			const char *nm = head && !strcmp(fn, "..") ? "Parent folder" : head && is_card_name(fn) ? dl : fn;
			strlcpy_(v, nm, 29);                 // 28 columns; a longer name scrolls when selected
			osd_item(2 + i, ic, v, 0, n == menu_sel, 0);
			if (n == menu_sel) scroll_set(2 + i, 3, 28, nm);
		}
		osd_scrollbar(2, 13, menu_top, 13, file_count);
		// where we are, as a dim line under the title
		snprintf_(v, sizeof(v), " %s", cur_dir[0] ? cur_dir : "/");
		osd_print(1, v, 0);
		osd_style(1, ST_DIM);
		osd_rule(1);
		if (!file_count) osd_item(3, 0, "No files here", 0, 0, 0);
		draw_footer(file_target == T_KICK ? ".rom files" : file_target == T_CD ? ".cue and .iso files" :
		            file_target >= T_HD0 ? ".hdf files" : ".adf files", 0);
	}
	osd_update();
}

static void open_files(int target)
{
	file_target = target;
	menu_mode = M_FILES;
	menu_sel = menu_top = 0;
	scan_dir();
}

static void menu_open(void)
{
	input_release_all();
	input_capture(0); input_listen(0); capture_item = -1; capture_key = 0xFF;
	ide_log_save();
	menu_mode = M_MAIN; menu_sel = 0;
	draft_xfer(0); pending = 0;
	osd_show(1);
	draw_menu();
}

static void menu_close(void) { pending = 0; scratch_names = 0; osd_show(0); }   // a draft not applied is dropped

// hard disk change: reopen the image and restart the Amiga with the new IDE config
static void set_hd(int unit, const char *path)
{
	strlcpy_(hd_path[unit], path ? path : "", sizeof(hd_path[unit]));
	ide_open(unit, hd_path[unit]);
	apply_config(0);
	cfg_save();
}

static void apply_joystick(void)
{
	spi_uio_cmd16(UIO_MM2_JOY, (joyswap ? 0x08 : 0) | (cd32 || padmode ? 0x04 : 0));
	input_set_joymap(keymap, !joyswap);
}

// first Kickstart of the list that exists on the card
static int find_named_kick(const char *const *names, char *out)
{
	for (int i = 0; i < 4 && names[i]; i++) for (int d = 0; d < 3; d++) {
		char p[PATH_LEN]; FILINFO fi;
		snprintf_(p, sizeof(p), "%s/%s", search_dirs[d], names[i]);
		if (f_stat(p, &fi) == FR_OK) { strlcpy_(out, p, PATH_LEN); return 1; }
	}
	return 0;
}

// (edits only: nothing reaches the Amiga before Apply)
static void apply_preset(int m)
{
	const preset_t *pr = &presets[m];
	machine  = m;
	cd32     = pr->cd32;
	chipset  = pr->chipset;
	chipram  = pr->chipram;
	extram   = pr->extram;
	cputype  = pr->cpu;
	if (pr->tune & PT_SPEED) { fastchip = fastkick = (pr->tune & PT_FAST) != 0; pi64 = (pr->tune & PT_PI64) != 0; }
	if (pr->tune & PT_NTSC) { ntsc = 1; ntscclk = 1; cd_speed_reg(); }
	if (!cd32 && !find_named_kick(pr->kicks, kick_path))
		printf_("machine: no %s Kickstart found, keeping %s\n", pr->name, kick_path);
	cfg_sanitise();
}

static void menu_key(int k)
{
	if (menu_mode == M_MAIN) {
		switch (k) {
		case MK_UP:   menu_sel = (menu_sel + MAIN_ITEMS - 1) % MAIN_ITEMS; break;
		case MK_DOWN: menu_sel = (menu_sel + 1) % MAIN_ITEMS; break;
		case MK_ESC:  menu_close(); return;
		case MK_BACK:
			// Backspace/Delete on a drive line removes the disk
			if (menu_sel == MI_DF1 && cd32) { set_cd(0); cfg_save(); }
			else if (menu_sel == MI_DF0 || menu_sel == MI_DF1) { EjectFloppy(&df[menu_sel]); cfg_save(); }
			if (menu_sel == MI_HD0 || menu_sel == MI_HD1) draft_hd(menu_sel - MI_HD0, 0);
			break;
		case MK_LEFT: case MK_RIGHT: case MK_ENTER: {
			// the machine lines change the draft, which waits for Apply
			int cfg_line = menu_sel == MI_MACHINE || menu_sel == MI_CHIP || menu_sel == MI_CHIPRAM || menu_sel == MI_EXTRAM || menu_sel == MI_CPU;
			if (cfg_line) draft_xfer(1);
			switch (menu_sel) {
			case MI_DF0: case MI_DF1: if (k == MK_ENTER) open_files(menu_sel == MI_DF0 ? T_DF0 : cd32 ? T_CD : T_DF1); break;
			case MI_HD0: case MI_HD1: if (k == MK_ENTER) open_files(menu_sel == MI_HD0 ? T_HD0 : T_HD1); break;
			case MI_MACHINE: {
				// Enter / right: next machine, left: previous; Custom sits between the last and the first
				int m = machine + (k == MK_LEFT ? -1 : 1);
				if (m < -1) m = npresets - 1;
				if (m >= npresets) m = -1;
				if (m >= 0) apply_preset(m);
				else machine = -1;
				break; }
			case MI_KICK: if (k == MK_ENTER) open_files(T_KICK); break;
			case MI_CHIP: {
				// OCS -> ECS -> AGA -> CD32 (AGA build) -> OCS
				machine = -1;
				if (cd32) { cd32 = 0; chipset = 0x00; }
				else if (chipset == 0x10) { cd32 = 1; extram = 0; }
				else chipset = chipset == 0x00 ? 0x08 : aga_build ? 0x10 : 0x00;
				cfg_sanitise();
				break; }
			case MI_CHIPRAM: if (cd32) break; machine = -1; chipram = (chipram + 1) & 3; break;
			case MI_EXTRAM:
				if (cd32) break;
				// with a Pi program that has 64 MB and a 68020, each setting comes
				// twice: with the 4 MB Pi board, then with the 64 MB one
				if (aga_build && (PI_CTRL & 4) && cputype >= 2 && pi_use() && !pi64) { pi64 = 1; break; }
				pi64 = 0;
				machine = -1; extram = (extram + 1) % (aga_build ? 4 : 3); break;
			case MI_CPU:     if (aga_build) { machine = -1; cputype = (cputype + 1) & 3; } break;
			case MI_OPTS: if (k == MK_ENTER || k == MK_RIGHT) { menu_mode = M_OPTS; menu_sel = opt_top = 0; capture_item = -1; capture_key = 0xFF; } break;
			case MI_VIDEO: if (k == MK_ENTER || k == MK_RIGHT) { menu_mode = M_VIDEO; menu_sel = 0; } break;
			case MI_RESET:
				if (pending) {
					apply_pending();
					if (!(cd32 ? cd32_kick[0] : kick_path[0])) break;   // no Kickstart: the menu says so
				}
				else amiga_reset();
				menu_close(); return;
			case MI_SYS: if (k == MK_ENTER || k == MK_RIGHT) { menu_mode = M_SYS; menu_sel = 0; } break;
			}
			if (cfg_line) { draft_xfer(1); pending = draft_xfer(2); }
			break; }
		}
	}
	else if (menu_mode == M_VIDEO) {
		int d = k == MK_LEFT ? -1 : 1;
		switch (k) {
		case MK_UP:   menu_sel = (menu_sel + VID_ITEMS - 1) % VID_ITEMS; break;
		case MK_DOWN: menu_sel = (menu_sel + 1) % VID_ITEMS; break;
		case MK_ESC: case MK_BACK: menu_mode = M_MAIN; menu_sel = MI_VIDEO; break;
		case MK_LEFT: case MK_RIGHT: case MK_ENTER:
			switch (menu_sel) {
			case VI_SCAN:  scanlines = (scanlines + d) & 3; break;
			case VI_FIT:   hdmifit ^= 1; break;
			case VI_HPOS:  if (!hdmifit) { int p = (k == MK_ENTER) ? 17 : hpos + d; if (p >= 0 && p <= 34) hpos = p; } break;
			case VI_HTIM:  hdmitiming = (hdmitiming + (d < 0 ? 3 : 1)) & 3; break;
			case VI_VGA:   vga_mode = (vga_mode + (d < 0 ? 2 : 1)) % 3; break;
			case VI_BOXES: statusbar ^= 1; break;
			case VI_HDMI:  if (k == MK_ENTER) { CD_SPEED = cd_speed_val() | (1u << 15); cd_speed_reg(); } break;
			}
			set_misc();
			cfg_save();
			break;
		}
	}
	else if (menu_mode == M_SYS) {
		switch (k) {
		case MK_UP:   menu_sel = (menu_sel + SYS_ITEMS - 1) % SYS_ITEMS; break;
		case MK_DOWN: menu_sel = (menu_sel + 1) % SYS_ITEMS; break;
		case MK_ESC: case MK_BACK: menu_mode = M_MAIN; menu_sel = MI_SYS; break;
		case MK_LEFT: case MK_RIGHT: case MK_ENTER:
			switch (menu_sel) {
			case SI_FSPEED:  fspeed ^= 1; set_floppy(); break;                 // at once
			case SI_FDRIVES: fdrives = 3 - fdrives; break;                    // these three: at the next reset
			case SI_DSND:    drivesnd = (drivesnd + (k == MK_LEFT ? 2 : 1)) % 3; cd_speed_reg(); break;   // at once
			case SI_TV:      ntsc ^= 1; break;
			case SI_NCLK:    ntscclk ^= 1; cd_speed_reg(); break;   // at once
			case SI_FPAL:    forcepal ^= 1; set_video(); break;      // at once (a PAL machine from the next reset)
			case SI_PAD:     if (!cd32) { padmode ^= 1; apply_joystick(); } break;   // at once
			case SI_FCHIP:   fastchip ^= 1; break;
			case SI_FKICK:   fastkick ^= 1; break;
			case SI_CDSPEED: cdspeed = (cdspeed + (k == MK_LEFT ? 3 : 1)) & 3; cd_speed_reg(); break;   // at once
			case SI_CTEST:   ctest = (ctest + (k == MK_LEFT ? 3 : 1)) & 3; cd_speed_reg(); break;     // at the next reset
			}
			cfg_save();
			break;
		}
	}
	else if (menu_mode == M_OPTS) {
		if (capture_item >= 0) {
			int key_row = capture_item >= OI_KEY0;
			if (k == MK_ESC || k == MK_BACK) { capture_item = -1; capture_key = 0xFF; input_capture(0); input_listen(0); }
			else if (key_row && capture_key == 0xFF) {
				if (k & MK_KEY) { capture_key = k & 0x7F; input_listen(1); }          // now the button
			}
			else if (k & MK_PAD) {
				int b = k & 0x1F;
				if (key_row) {
					int old = key_row_input(capture_item - OI_KEY0);
					if (old >= 0) keymap[old] = JOYMAP_NONE;
					keymap[b] = capture_key;
				}
				else {
					int f = fn_order[capture_item - OI_FN0];
					keymap[b] = b == f ? JOYMAP_NONE : (JOYMAP_JOY | f);
				}
				capture_item = -1; capture_key = 0xFF;
				joymap_changed();
			}
		}
		else switch (k) {
		case MK_UP:   menu_sel = (menu_sel + OPT_ITEMS - 1) % OPT_ITEMS; break;
		case MK_DOWN: menu_sel = (menu_sel + 1) % OPT_ITEMS; break;
		case MK_ESC:  menu_mode = M_MAIN; menu_sel = MI_OPTS; break;
		case MK_BACK:
			if (menu_sel >= OI_FN0 && menu_sel < OI_KEY0) {         // this function back to its own button
				int f = fn_order[menu_sel - OI_FN0];
				for (int j = 0; j < JI_COUNT; j++) if (keymap[j] == (JOYMAP_JOY | f)) keymap[j] = JOYMAP_NONE;
				keymap[f] = JOYMAP_NONE;
				joymap_changed();
			}
			else if (menu_sel >= OI_KEY0 && menu_sel < OI_DEF) {
				int j = key_row_input(menu_sel - OI_KEY0);
				if (j >= 0) { keymap[j] = JOYMAP_NONE; joymap_changed(); }
			}
			else { menu_mode = M_MAIN; menu_sel = MI_OPTS; }
			break;
		case MK_LEFT: case MK_RIGHT: case MK_ENTER:
			if (menu_sel == OI_SWAP) { joyswap ^= 1; apply_joystick(); cfg_save(); }
			else if (menu_sel == OI_HDMI) { hdmi_audio ^= 1; set_misc(); cfg_save(); }
			else if (menu_sel == OI_MIX) { stereo_mix = (stereo_mix + (k == MK_LEFT ? 3 : 1)) & 3; spi_uio_cmd8(UIO_MM2_AUD, stereo_mix); cfg_save(); }
			else if (k != MK_ENTER) break;
			else if (menu_sel == OI_DEF) { memset(keymap, JOYMAP_NONE, sizeof(keymap)); joymap_changed(); }
			else if (menu_sel >= OI_KEY0) { capture_item = menu_sel; capture_key = 0xFF; input_capture(1); }
			else { capture_item = menu_sel; input_listen(1); }
			break;
		}
		if (menu_sel < opt_top) opt_top = menu_sel;
		if (menu_sel >= opt_top + 14) opt_top = menu_sel - 13;
	}
	else {
		switch (k) {
		case MK_UP:   if (menu_sel > 0) menu_sel--; break;
		case MK_DOWN: if (menu_sel < file_count - 1) menu_sel++; break;
		case MK_LEFT:  menu_sel = menu_sel > 12 ? menu_sel - 12 : 0; break;
		case MK_RIGHT: menu_sel = menu_sel + 12 < file_count ? menu_sel + 12 : (file_count ? file_count - 1 : 0); break;
		case MK_ESC: case MK_BACK:
			menu_mode = M_MAIN;
			menu_sel = file_target == T_KICK ? MI_KICK : file_target == T_CD ? MI_DF1 : file_target >= T_HD0 ? MI_HD0 + file_target - T_HD0 : file_target;
			break;
		case MK_ENTER:
			if (!file_count) break;
			if (line_dir(menu_sel) == 2) {     // eject
				if (file_target == T_CD) set_cd(0);
				else if (file_target >= T_HD0) { draft_hd(file_target - T_HD0, 0); }
				else EjectFloppy(&df[file_target]);
				cfg_save();
				menu_mode = M_MAIN;
				menu_sel = file_target == T_CD ? MI_DF1 : file_target >= T_HD0 ? MI_HD0 + file_target - T_HD0 : file_target;
				break;
			}
			int head = menu_sel < nhead;
			const char *fn = line_name(menu_sel);
			if (line_dir(menu_sel)) {
				if (head && !strcmp(fn, "..")) {
					char *s = strrchr(cur_dir, '/');
					if (s) *s = 0;
				}
				else if (head && is_card_name(fn)) strlcpy_(cur_dir, fn, sizeof(cur_dir));
				else {
					strlcat_(cur_dir, "/", sizeof(cur_dir));
					strlcat_(cur_dir, fn, sizeof(cur_dir));
				}
				menu_sel = menu_top = 0;
				scan_dir();
			}
			else {
				char path[PATH_LEN];
				snprintf_(path, sizeof(path), "%s/%s", cur_dir, fn);
				if (file_target == T_KICK) {
					draft_xfer(1);
					if (!cd32) machine = -1;
					strlcpy_(cd32 ? cd32_kick : kick_path, path, PATH_LEN);
					draft_xfer(1); pending = draft_xfer(2);
				}
				else if (file_target == T_CD) { set_cd(path); cfg_save(); }
				else if (file_target >= T_HD0) draft_hd(file_target - T_HD0, path);
				else { InsertFloppy(&df[file_target], path); cfg_save(); }
				menu_mode = M_MAIN;
				if (pending) {                // more to choose, or Apply: back to the line it came from
					menu_sel = file_target == T_KICK ? MI_KICK : file_target == T_CD ? MI_DF1 : file_target >= T_HD0 ? MI_HD0 + file_target - T_HD0 : file_target;
					break;
				}
				menu_close();
				return;
			}
			break;
		default:
			// jump to the first folder, else the first file, starting with a typed letter
			if (k > ' ' && k < 0x7F && n_entries) {
				for (int d = 1; d >= 0; d--) {
					bound[0] = k; bound[1] = 0;
					list_read(2, d);
					if (win_n && win_dir[win_ord[0]] == d && tolower(win_name(win_ord[0])[0]) == tolower(k)) {
						menu_sel = menu_top = nhead + win0;
						break;
					}
				}
			}
			break;
		}
		if (menu_sel < menu_top) menu_top = menu_sel;
		if (menu_sel >= menu_top + 13) menu_top = menu_sel - 12;
		if (menu_mode == M_FILES) list_ensure();
	}
	draw_menu();
}

// ------------------------------------------------------------ startup check
// Tests the SRAM through the controller's CPU port (A500 build, Amiga
// halted) and shows the result with the live state of the buttons and
// keyboard, so problems on real hardware can be read off the screen.

static inline void tst_wait(void) { while (TST_CTRL & 1) ; }
static void tst_wr(uint32_t a, uint16_t d) { TST_ADDR = a; TST_DATA = d; tst_wait(); }
static uint16_t tst_rd(uint32_t a) { TST_ADDR = a; TST_CTRL = 1; tst_wait(); return (uint16_t)TST_DATA; }

#define FASTB (1u << 24)
static const uint32_t ram_base[4] = { 0x000000, 0xE00000, 0xF80000, FASTB };
static const uint32_t ram_size[4] = { 0x200000, 0x080000, 0x080000, 0x100000 };   // bytes
static char chk_line[4][34];
static int ram_ok = 1;

static void sram_test(void)
{
	MISC = misc_shadow | MISC_KICK1MB;            // keep the E0 half separate
	// data lines
	uint16_t bad_d = 0;
	for (int b = 0; b < 16; b++) {
		tst_wr(0x100, 1u << b);  tst_wr(0x102, ~(1u << b));
		bad_d |= (tst_rd(0x100) ^ (1u << b));
		bad_d |= (tst_rd(0x102) ^ (uint16_t)~(1u << b));
	}
	if (bad_d) snprintf_(chk_line[0], 34, " RAM data bits BAD: %04X", bad_d);
	else       snprintf_(chk_line[0], 34, " RAM data lines OK");

	// address lines: word 0 and every power of two in each region
	uint32_t bad_a = 0;
	for (int r = 0; r < 4; r++) {
		uint32_t words = ram_size[r] >> 1;
		for (uint32_t w = 1; w < words; w <<= 1) tst_wr(ram_base[r] + w * 2, (uint16_t)(0x5A00 + r * 32 + __builtin_ctz(w)));
		tst_wr(ram_base[r], (uint16_t)(0xA500 + r));
		for (uint32_t w = 1; w < words; w <<= 1)
			if (tst_rd(ram_base[r] + w * 2) != (uint16_t)(0x5A00 + r * 32 + __builtin_ctz(w))) bad_a |= w;
		if (tst_rd(ram_base[r]) != (uint16_t)(0xA500 + r)) bad_a |= 1u << 31;
	}
	if (bad_a) snprintf_(chk_line[1], 34, " RAM addr lines BAD: %06X", bad_a);
	else       snprintf_(chk_line[1], 34, " RAM address lines OK");

	// pseudo-random pattern over 64 KB of every region (+ all of chip's first 128 KB)
	uint32_t errs = 0, first = 0; uint16_t got = 0, exp = 0;
	for (int pass = 0; pass < 2; pass++) {
		uint32_t x = 0x1234567;
		for (int r = 0; r < 4; r++) {
			uint32_t n = r ? 0x10000 : 0x20000;
			for (uint32_t a = 0; a < n; a += 2) {
				x ^= x << 13; x ^= x >> 17; x ^= x << 5;
				uint32_t ad = ram_base[r] + ((r ? (ram_size[r] - n) : 0) + a);   // regions' top end
				if (!pass) tst_wr(ad, (uint16_t)x);
				else {
					uint16_t v = tst_rd(ad);
					if (v != (uint16_t)x) { if (!errs) { first = ad; got = v; exp = (uint16_t)x; } errs++; }
				}
			}
		}
	}
	if (errs) {
		snprintf_(chk_line[2], 34, " RAM errors: %u", errs);
		snprintf_(chk_line[3], 34, "  at %06X got %04X want %04X", first & 0xFFFFFF, got, exp);
	}
	else {
		snprintf_(chk_line[2], 34, " RAM pattern test OK");
		chk_line[3][0] = 0;
	}
	ram_ok = !bad_d && !bad_a && !errs;
	MISC = misc_shadow;
	for (int i = 0; i < 4; i++) printf_("%s\n", chk_line[i]);
}

// one frame of the startup screen; secs < 0: the Pi memory program is being started
static void startup_draw(int secs)
{
	char l[40];
	osd_clear();
	draw_title("Startup check");
	for (int i = 0; i < 4; i++) osd_print(2 + i, chk_line[i], 0);
	uint64_t m = KEYB_LO | ((uint64_t)KEYB_HI << 32);
	int n = 0; for (uint64_t t = m; t; t &= t - 1) n++;
	snprintf_(l, 34, " Keys held: %d", n);                         osd_print(7, l, 0);
	uint32_t in = INPUTS;
	snprintf_(l, 34, " Buttons Drive %d NMI %d Reset %d", (in >> 16) & 1, (in >> 17) & 1, (in >> 18) & 1);
	osd_print(8, l, 0);
	snprintf_(l, 34, " Joy L %02X  R %02X", in & 0x3F, (in >> 8) & 0x3F);  osd_print(9, l, 0);
	if (aga_build) {
		// the Pi memory board (as the menu's Extra RAM line says it)
		const char *pm = secs < 0 ? "starting..." : (PI_CTRL & 2) ? (pi_64m() ? "ready, 64 MB" : "ready, 4 MB") :
		                 pi_state == 3 ? "not used by this machine" : pi_state == 5 ? "skipped" :
		                 pi_state == 4 ? "the Pi did not answer" : pi_state == 1 ? "failed" : "no Pi found";
		snprintf_(l, 34, " Pi memory: %s", pm);
		osd_print(10, l, 0);
		if (secs < 0 && pi_note_text) { snprintf_(l, 34, " %s", pi_note_text); osd_print(11, l, 0); }
		else if (secs >= 0 && pi_state == 1) { snprintf_(l, 34, " %s", pi_why); osd_print(11, l, 0); }
	}
	if (secs >= 0) { snprintf_(l, 34, " Starting in %u s", (unsigned)secs); osd_print(12, l, 0); }
	osd_print(14, aga_build ? " " VERSION " AGA" : " " VERSION, 0);
	draw_footer("Ported by Tyke", 0);
	osd_update();
}

static void startup_screen(void)
{
	uint32_t t0 = millis();
#ifdef SIM
	const uint32_t hold = 20;            // simulation: don't wait 6 s
#else
	const uint32_t hold = 6000;
#endif
	osd_show(1);
	if (aga_build) {
		// the Pi memory program is started while the screen is up (a few
		// seconds of the six), so the screen can say how that went
		startup_draw(-1);
		pi_ui = 1;
		pi_start();
		pi_ui = 0;
	}
	do {
		uint32_t t = millis() - t0;
		startup_draw(t < hold ? (int)((hold - t) / 1000 + 1) : 1);
		delay_ms(100);
	} while (millis() - t0 < hold);
	osd_show(0);
}

// ------------------------------------------------------------ main
int main(void)
{
	POST = 0x01;
	aga_build = (INPUTS >> 20) & 1;
	if (aga_build) { chipset = 0x10; chipram = 3; extram = 3; cputype = 2; }
	presets  = aga_build ? presets_aga : presets_ocs;
	npresets = aga_build ? (int)(sizeof(presets_aga) / sizeof(presets_aga[0])) : (int)(sizeof(presets_ocs) / sizeof(presets_ocs[0]));
	printf_("\n" VERSION "%s\n", aga_build ? " AGA" : "");

	// hold the Amiga while we set up
	spi_uio_cmd8(UIO_MM2_RST, SPI_RST_USR | SPI_RST_CPU | SPI_CPU_HLT);
	spi_uio_cmd8(UIO_MM2_RST, SPI_RST_CPU | SPI_CPU_HLT);
	osd_show(0);

	// the saved floppy names, kept in two of the menu draft buffers until the disks are inserted
	char *df0 = draft.kick, *df1 = draft.cd32_kick;   // (free until the menu first opens)
	df0[0] = df1[0] = 0;
	// both cards; the Amiga's files live on whichever has /amiga (SD0 first)
	for (int tries = 0; tries < 3 && !card_ok[0]; tries++) {
		card_ok[0] = f_mount(&fs[0], "0:", 1) == FR_OK;
		if (!card_ok[0]) delay_ms(200);
	}
	card_ok[1] = f_mount(&fs[1], "1:", 1) == FR_OK;
	// a card's further partitions (an exFAT one beside the Next's FAT one, say);
	// none on a card without a partition table
	for (int v = 2; v < FF_VOLUMES; v++) {
		int c = VolToPart[v].pd;
		if (!card_ok[c] || fs[c].volbase == 0) continue;
		char dn[3] = { '0' + v, ':', 0 };
		card_ok[v] = f_mount(&fs[v], dn, 1) == FR_OK;
		if (card_ok[v] && fs[v].volbase == fs[c].volbase) { f_unmount(dn); card_ok[v] = 0; }   // the same one as the card's first
		if (card_ok[v]) printf_("sd: SD%d part %d mounted\n", c, VolToPart[v].pt);
	}
	sd_mounted = card_ok[0] | card_ok[1];
	{
		FILINFO fi;
		int has0 = card_ok[0] && f_stat("0:/amiga", &fi) == FR_OK;
		int has1 = card_ok[1] && f_stat("1:/amiga", &fi) == FR_OK;
		home_card = (!has0 && has1) || (!card_ok[0] && card_ok[1]);
		f_chdrive(home_card ? "1:" : "0:");
		printf_("sd: SD0 %s, SD1 %s; /amiga on SD%d\n", card_ok[0] ? (has0 ? "with /amiga" : "mounted") : "none",
		        card_ok[1] ? (has1 ? "with /amiga" : "mounted") : "none", home_card);
	}
	POST = sd_mounted ? 0x02 : 0x42;
	if (sd_mounted) {
		FILINFO fi;
		if (f_stat(cfg_name(), &fi) == FR_OK) cfg_load(df0, df1);
		else {                       // first start: a stock A500 / A1200
			int m = aga_build ? 2 : 0;
			const preset_t *pr = &presets[m];
			machine = m; chipset = pr->chipset; chipram = pr->chipram; extram = pr->extram; cputype = pr->cpu;
			find_named_kick(pr->kicks, kick_path);
		}
	}
	if (sd_mounted) next_cfg_load();
	cfg_sanitise();
	set_misc();

	if (!aga_build) sram_test();
	else { snprintf_(chk_line[0], 34, " (RAM test: A500 core only)"); chk_line[1][0] = chk_line[2][0] = chk_line[3][0] = 0; }
	POST = ram_ok ? 0x03 : 0x43;
	startup_screen();
	POST = 0x04;

	ide_open(0, hd_path[0]);
	ide_open(1, hd_path[1]);
	ide_open(2, 0);                    // secondary port: no drives, but answer its resets
	ide_open(3, 0);
	if (cd32 && cd_path[0]) set_cd(cd_path);
	apply_config(1);                   // (the Pi memory program was started during the startup screen)
	if (df0[0]) InsertFloppy(&df[0], df0);
	if (df1[0]) InsertFloppy(&df[1], df1);
	UpdateDriveStatus();

	int have_kick = cd32 ? cd32_kick[0] : kick_path[0];
	POST = have_kick ? 0x05 : 0x45;
	input_init();
	if (!have_kick) menu_open();
	POST = 0x06;

	for (;;) {
		// floppy service (as Main_MiSTer user_io_poll)
		EnableFpga();
		uint16_t tmp = spi_w(0);
		unsigned char c1 = (uint8_t)(tmp >> 8), c2 = (uint8_t)tmp;
		spi_w(0);
		spi_w(0);
		DisableFpga();
		HandleFDD(c1, c2);
		// Paula forgets the inserted disks on every Amiga reset (including the
		// 68k RESET instruction Kickstart runs at boot), so resend each pass, as
		// Main_MiSTer does
		UpdateDriveStatus();

		// hard disk requests from Gayle
		ide_poll();

		// CD32 drive
		if (cd32) cd32_poll();

		input_poll();
		POST = 0x80 | ((millis() >> 9) & 0x3F);   // counts while the main loop runs
		if (input_take_menu_toggle()) { if (osd_visible()) menu_close(); else { menu_open(); if (cd32) cd32_menu_opened(); } }
		if (input_take_reset()) amiga_reset();
		if (osd_visible()) { int k; while ((k = input_menu_key())) menu_key(k); }
		if (osd_visible()) menu_tick();
	}
}
