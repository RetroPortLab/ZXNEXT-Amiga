/*
AmigaNext hard disk emulation: .hdf images on the SD card on the Gayle IDE
controller.  Ported from Main_MiSTer ide.cpp (2024, GPL-3.0), hard disk
parts only (no ATAPI/CD), file layer changed to FatFs, multiple-sector
transfers limited to 8 sectors to fit the control CPU's RAM.

Images without an RDB (a single partition, e.g. made by WinUAE as a plain
hardfile) get a virtual RDB + partition block in front, as on MiSTer.
*/

#include "lib.h"
#include "spi.h"
#include "ide.h"

#define IDE0_BASE 0xF000
#define IDE1_BASE 0xF100

#define UIO_DMA_WRITE 0x61
#define UIO_DMA_READ  0x62
#define UIO_DMA_SDIO  0x63

#define ATA_STATUS_BSY  0x80
#define ATA_STATUS_RDY  0x40
#define ATA_STATUS_RDP  0x20
#define ATA_STATUS_DSC  0x10
#define ATA_STATUS_DRQ  0x08
#define ATA_STATUS_IRQ  0x04
#define ATA_STATUS_END  0x02
#define ATA_STATUS_ERR  0x01
#define ATA_ERR_ABRT    0x04

#define IDE_STATE_IDLE  0
#define IDE_STATE_RESET 1

#define IO_MAX 8                       // sectors per transfer (the core's IDE buffer holds 8: rtl/minimig/ide.v)

#define SWAP(a) ((((a)&0x000000ff)<<24)|(((a)&0x0000ff00)<<8)|(((a)&0x00ff0000)>>8)|(((a)&0xff000000)>>24))
#define RDB_MAGIC 0x4B534452           // "RDSK" read as a little-endian word

typedef struct {
	uint8_t  io_done, io_fast, features, sector_count, sector;
	uint16_t cylinder;
	uint8_t  head, drv, lba, cmd, io_size, error, status;
} regs_t;

typedef struct {
	FIL      f;
	uint8_t  present, drvnum;
	uint16_t cylinders, heads, spt;
	uint32_t total_sectors, spb, offset;
	char     name[PATH_LEN];
	uint32_t dostype;                     // for the virtual RDB's partition
	DWORD    clmt[24];                    // FatFs fast-seek map: seeks without walking the FAT
} drive_t;

typedef struct {
	uint32_t base, bitoff, state, null;
	regs_t   regs;
	drive_t  drive[2];
} ide_config;

static ide_config ide_inst[2];
static uint8_t ide_buf[IO_MAX * 512] __attribute__((aligned(4)));

// ------------------------------------------------------------ host port
static void ide_reg_set(ide_config *ide, uint16_t reg, uint16_t value)
{
	EnableIO();
	spi8(UIO_DMA_WRITE);
	spi_w(ide->base + reg); spi_w(0);
	spi_w(value);
	DisableIO();
}

static void ide_sendbuf(ide_config *ide, uint16_t reg, uint32_t length, const uint16_t *data)
{
	EnableIO();
	spi_w(UIO_DMA_WRITE);
	spi_w(ide->base + reg);
	spi_w(0);
	while (length--) spi_w(*data++);
	DisableIO();
}

static void ide_recvbuf(ide_config *ide, uint16_t reg, uint32_t length, uint16_t *data)
{
	EnableIO();
	spi_w(UIO_DMA_READ);
	spi_w(ide->base + reg);
	spi_w(0);
	while (length--) *data++ = spi_w(0);
	DisableIO();
}

#define ide_send_data(buf, size) ide_sendbuf(ide, 255, (size), (const uint16_t*)(buf))
#define ide_recv_data(buf, size) ide_recvbuf(ide, 255, (size), (uint16_t*)(buf))

uint16_t ide_check(void)
{
	EnableIO();
	uint16_t res = spi_w(UIO_DMA_SDIO);
	DisableIO();
	return res;
}

static void ide_get_regs(ide_config *ide)
{
	uint32_t data[3];
	ide_recvbuf(ide, 0, 6, (uint16_t*)data);

	ide->regs.io_done      = (uint8_t)(data[0] & 1);
	ide->regs.io_fast      = (uint8_t)(data[0] & 2);
	ide->regs.features     = (uint8_t)(data[0] >> 8);
	ide->regs.sector_count = (uint8_t)(data[0] >> 16);
	ide->regs.sector       = (uint8_t)(data[0] >> 24);
	ide->regs.cylinder     = data[1] & 0xFFFF;
	ide->regs.head         = (data[2] >> 16) & 0xF;
	ide->regs.drv          = (data[2] >> 20) & 1;
	ide->regs.lba          = (data[2] >> 22) & 1;
	ide->regs.cmd          = data[2] >> 24;
	ide->regs.error  = 0;
	ide->regs.status = 0;
}

static void ide_set_regs(ide_config *ide)
{
	if (!(ide->regs.status & (ATA_STATUS_BSY | ATA_STATUS_ERR))) ide->regs.status |= ATA_STATUS_DSC;

	uint8_t data[12] __attribute__((aligned(2))) = {
		ide->regs.io_size,
		ide->regs.error,
		ide->regs.sector_count,
		ide->regs.sector,
		(uint8_t)(ide->regs.cylinder),
		(uint8_t)(ide->regs.cylinder >> 8),
		0, 0,
		0, 0,
		(uint8_t)((ide->regs.lba ? 0xE0 : 0xA0) | (ide->regs.drv ? 0x10 : 0x00) | ide->regs.head),
		ide->regs.status
	};
	ide_sendbuf(ide, 0, 6, (uint16_t*)data);
}

// ------------------------------------------------------------ geometry and virtual RDB
typedef struct { uint32_t sectors, heads, cylinders, offset; } chs_t;

static void calc_geometry(chs_t *chs, uint32_t size_sectors)
{
	uint32_t head = 0, cyl = 0, spt = 0;
	static const uint32_t sptt[] = { 63, 127, 255, 0 };
	uint32_t total = size_sectors;
	for (int i = 0; sptt[i] != 0; i++) {
		spt = sptt[i];
		for (head = 4; head <= 16; head++) {
			cyl = total / (head * spt);
			if (total <= 1024 * 1024) { if (cyl <= 1023) break; }
			else {
				if (cyl < 16383) break;
				if (cyl < 32767 && head >= 5) break;
				if (cyl <= 65536) break;
			}
		}
		if (head <= 16) break;
	}
	chs->cylinders = cyl;
	chs->heads = head;
	chs->sectors = spt;
}

static void guess_geometry(FIL *f, chs_t *chs)
{
	uint8_t flg = 0;
	UINT n;
	chs->offset = 0;
	f_lseek(f, 0);
	for (int i = 0; i < 16; ++i) {
		if (f_read(f, ide_buf, 512, &n) != FR_OK || n != 512) break;
		for (int j = 0; j < 512; j++) flg |= ide_buf[j];
		uint32_t *w = (uint32_t *)ide_buf;
		if (w[0] == RDB_MAGIC) {
			// native Amiga image: geometry from the RDB
			chs->heads     = SWAP(w[18]);   // rdb_Heads
			chs->sectors   = SWAP(w[17]);   // rdb_Sectors
			chs->cylinders = SWAP(w[16]);   // rdb_Cylinders
			if (chs->sectors > 255 || chs->heads > 16) {
				if (!(chs->sectors & 1) && chs->sectors < 512 && chs->heads <= 8) { chs->sectors /= 2; chs->heads *= 2; }
				else calc_geometry(chs, f_size(f) / 512);
			}
			printf_("ide: RDB image\n");
			return;
		}
	}
	if (flg) {
		// single partition image: virtual RDB in front of it
		chs->heads = 16; chs->sectors = 128;
		for (uint32_t i = 32; i <= 2048; i <<= 1) {
			uint32_t cylinders = f_size(f) / (512 * i) + 1;
			if (cylinders < 65536) { chs->sectors = (i < 128) ? i : 128; chs->heads = i / chs->sectors; break; }
		}
		uint32_t spc = chs->heads * chs->sectors;
		chs->cylinders = f_size(f) / (512 * spc) + 1;
		if (chs->cylinders > 65535) chs->cylinders = 65535;
		chs->offset = -spc;
		printf_("ide: no RDB, using a virtual RDB\n");
	}
	else calc_geometry(chs, f_size(f) / 512);
}

static void ide_set_geometry(drive_t *drive, uint16_t sectors, uint16_t heads)
{
	drive->heads = heads ? heads : 16;
	drive->spt = sectors ? sectors : 256;
	uint32_t cylinders = f_size(&drive->f) / (drive->heads * drive->spt * 512);
	if (drive->offset) { cylinders++; drive->offset = drive->heads * drive->spt; }
	if (cylinders > 65535) cylinders = 65535;
	drive->cylinders = cylinders;
}

static void checksum_rdb(uint32_t *p)
{
	uint32_t count = SWAP(p[1]), result = 0;
	p[2] = 0;
	for (uint32_t i = 0; i < count; ++i) result += SWAP(p[i]);
	result = 0 - result;
	p[2] = SWAP(result);
}

static void fill_fake_rdb(drive_t *drive, uint32_t sector, int cnt)
{
	uint8_t *buff = ide_buf;
	memset(ide_buf, 0, sizeof(ide_buf));
	while (cnt) {
		uint32_t *p = (uint32_t *)buff;
		if (sector == 0) {
			p[0] = 'R' << 24 | 'D' << 16 | 'S' << 8 | 'K';
			p[1] = 0x40; p[3] = 0x07; p[4] = 0x200; p[5] = 0x12;
			p[6] = 0xffffffff; p[7] = 1; p[8] = 0xffffffff; p[9] = 0xffffffff;
			for (int i = 10; i < 16; i++) p[i] = 0xffffffff;
			p[16] = drive->cylinders; p[17] = drive->spt; p[18] = drive->heads;
			p[19] = 1;                       // interleave
			p[20] = drive->cylinders;        // park
			p[24] = drive->cylinders;        // write precomp
			p[25] = drive->cylinders;        // reduced write
			p[26] = 3;                       // step rate
			p[32] = 0; p[33] = 1;            // RDB blocks lo/hi
			p[34] = 1;                       // lo cylinder
			p[35] = drive->cylinders - 1;    // hi cylinder
			p[36] = drive->heads * drive->spt;
			p[37] = 0; p[38] = 1;            // auto park, high RDSK block
			for (int i = 0; i < 40; i++) p[i] = SWAP(p[i]);
			memcpy(buff + 160, "DON'T   REPARTITION!    0.00", 28);
		}
		else if (sector == 1) {
			p[0] = 'P' << 24 | 'A' << 16 | 'R' << 8 | 'T';
			p[1] = 0x40; p[3] = 0x07; p[4] = 0xffffffff; p[5] = 1;
			p[8] = 0;                        // dev flags
			// p[9..16]: drive name, BCPL "DHx"
			uint32_t *e = p + 32;            // DosEnvec
			e[0] = 0x10; e[1] = 0x80; e[3] = drive->heads; e[4] = 1; e[5] = drive->spt;
			e[6] = 2; e[9] = 1; e[10] = drive->cylinders - 1; e[11] = 30;
			e[13] = 0xffffff; e[14] = 0x7ffffffe; e[16] = drive->dostype;
			for (int i = 0; i < 64; i++) p[i] = SWAP(p[i]);
			uint8_t *name = buff + 36;
			name[0] = 3; name[1] = 'D'; name[2] = 'H'; name[3] = '0' + drive->drvnum;
		}
		else break;
		checksum_rdb((uint32_t *)buff);
		cnt--; sector++; buff += 512;
	}
}

// ------------------------------------------------------------ identify
static void build_identify(drive_t *d, uint16_t *id)   // built on demand: saves 2 KB of RAM
{
	memset(id, 0, 512);
	id[0] = 0x0040; id[1] = d->cylinders; id[3] = d->heads; id[6] = d->spt;
	static const char serial[20] = "AOHD00000           ";
	for (int i = 0; i < 10; i++) id[10 + i] = (serial[i * 2] << 8) | serial[i * 2 + 1];
	id[20] = 3; id[21] = 512; id[22] = 4;
	for (int i = 27; i <= 46; i++) id[i] = (' ' << 8) | ' ';
	id[47] = 0x8000 | IO_MAX;
	id[48] = 1; id[49] = 1 << 9; id[50] = 0x4001; id[51] = 0x0200; id[52] = 0x0200; id[53] = 0x0007;
	id[54] = d->cylinders; id[55] = d->heads; id[56] = d->spt;
	id[57] = d->total_sectors & 0xFFFF; id[58] = d->total_sectors >> 16;
	id[59] = 0x100 | IO_MAX;
	id[60] = d->total_sectors & 0xFFFF; id[61] = d->total_sectors >> 16;
	id[65] = id[66] = id[67] = id[68] = 120;
	id[80] = 0x007E;
	id[82] = (1 << 14) | (1 << 9); id[83] = (1 << 14) | (1 << 13) | (1 << 12); id[84] = 1 << 14;
	id[85] = (1 << 14) | (1 << 9); id[86] = (1 << 14) | (1 << 13) | (1 << 12); id[87] = 1 << 14;
	id[93] = (1 << 14) | (1 << 13) | (1 << 9) | (1 << 8) | (1 << 3) | (1 << 1) | (1 << 0);
	id[100] = d->total_sectors & 0xFFFF; id[101] = d->total_sectors >> 16;
	// model number from the file name
	const char *name = strrchr(d->name, '/'); name = name ? name + 1 : d->name;
	for (int i = 0; i < 20; i++) {
		if (*name) id[27 + i] = ((*name++) << 8) | 0x20;
		if (*name) id[27 + i] = (id[27 + i] & 0xFF00) | (*name++);
	}
}

static void ide_img_set(uint32_t drvnum, int present, int sectors, int heads, int offset)
{
	int drv = drvnum & 1, port = drvnum >> 1;
	ide_config *ide = &ide_inst[port];
	drive_t *drive = &ide->drive[drv];

	ide->base = port ? IDE1_BASE : IDE0_BASE;
	ide->bitoff = port * 3;
	drive->drvnum = drvnum;
	drive->cylinders = drive->heads = drive->spt = 0;
	drive->spb = IO_MAX;
	drive->offset = 0;
	drive->present = present;
	ide->state = IDE_STATE_RESET;

	ide_reg_set(ide, 6, (present ? 9 : 8) << (drv * 4));
	ide_reg_set(ide, 6, 0x200);

	drive->total_sectors = present ? f_size(&drive->f) / 512 : 0;
	if (present) {
		ide_set_geometry(drive, sectors, heads);
		if (offset && drive->cylinders < 65535) drive->cylinders++;
		drive->offset = offset;
	}
	printf_("ide: unit %u %s, CHS %u/%u/%u\n", drvnum, present ? "present" : "empty",
	        drive->cylinders, drive->heads, drive->spt);
}

static uint32_t stat_cmds, stat_errs, stat_lba;
static uint8_t stat_cmd;
void ide_stats(uint32_t *cmds, uint32_t *errs, uint8_t *cmd, uint32_t *lba)
{ *cmds = stat_cmds; *errs = stat_errs; *cmd = stat_cmd; *lba = stat_lba; }

// Ring of the last IDE events, written to /amiga/idelog.txt when the menu opens
typedef struct { uint8_t what, cmd, drv, cnt, sec, head, res; uint16_t cyl; } ide_ev_t;
#define LOG_N 48
static ide_ev_t ide_log[LOG_N];
static uint32_t log_pos, log_saved;
static ide_ev_t *log_add(int num, int what, ide_config *ide)
{
	ide_ev_t *e = &ide_log[log_pos++ % LOG_N];
	e->what = what | (num << 4); e->cmd = ide->regs.cmd; e->drv = ide->regs.drv; e->cnt = ide->regs.sector_count;
	e->sec = ide->regs.sector; e->head = ide->regs.head; e->cyl = ide->regs.cylinder; e->res = 0;
	return e;
}

void ide_log_save(void)
{
	if (log_pos == log_saved) return;
	FIL f; UINT n; char line[64];
	if (f_open(&f, "/amiga/idelog.txt", FA_WRITE | FA_CREATE_ALWAYS) != FR_OK) return;
	uint32_t first = log_pos > LOG_N ? log_pos - LOG_N : 0;
	snprintf_(line, sizeof(line), "%u events, %u cmds, %u errs\n", (unsigned)log_pos, (unsigned)stat_cmds, (unsigned)stat_errs);
	f_write(&f, line, strlen(line), &n);
	for (uint32_t i = first; i < log_pos; i++) {
		ide_ev_t *e = &ide_log[i % LOG_N];
		static const char *what[] = { "?", "?", "?", "?", "cmd", "data?", "reset" };
		snprintf_(line, sizeof(line), "%u ide%u %s %02X drv %u c/h/s %u/%u/%u cnt %u %s\n", (unsigned)i, e->what >> 4,
		          what[(e->what & 15) < 7 ? (e->what & 15) : 0], e->cmd, e->drv, e->cyl, e->head, e->sec, e->cnt,
		          e->res == 1 ? "ABORT" : e->res == 2 ? "READ FAIL" : "ok");
		f_write(&f, line, strlen(line), &n);
	}
	f_close(&f);
	log_saved = log_pos;
}

// ------------------------------------------------------------ LBA helpers
static uint32_t get_lba(ide_config *ide)
{
	if (ide->regs.lba) return ide->regs.sector | (ide->regs.cylinder << 8) | (ide->regs.head << 24);
	drive_t *drive = &ide->drive[ide->regs.drv];
	uint32_t lba = ide->regs.cylinder;
	lba *= drive->heads; lba += ide->regs.head;
	lba *= drive->spt;   lba += ide->regs.sector - 1;
	return lba;
}

static void put_lba(ide_config *ide, uint32_t lba)
{
	lba--;
	if (ide->regs.lba) {
		ide->regs.sector = lba; lba >>= 8;
		ide->regs.cylinder = lba; lba >>= 16;
		ide->regs.head = lba & 0xF;
	}
	else {
		drive_t *drive = &ide->drive[ide->regs.drv];
		uint32_t hspt = drive->heads * drive->spt;
		ide->regs.cylinder = lba / hspt; lba = lba % hspt;
		ide->regs.head = lba / drive->spt; lba = lba % drive->spt;
		ide->regs.sector = lba + 1;
	}
}

static uint16_t get_cnt(ide_config *ide)
{
	drive_t *drive = &ide->drive[ide->regs.drv];
	uint16_t cnt = ide->regs.sector_count;
	if (!cnt || cnt > drive->spb) cnt = drive->spb;
	return cnt;
}

static int readhdd(drive_t *drive, uint32_t lba, int cnt)
{
	if (lba < drive->offset) { fill_fake_rdb(drive, lba, cnt); return 1; }
	UINT n;
	return f_read(&drive->f, ide_buf, cnt * 512, &n) == FR_OK && n == (UINT)cnt * 512;
}

static int seek_lba(drive_t *d, uint32_t lba)
{
	// 64-bit: sectors past 4 GB (lba 8388608 on) must not wrap round to the start
	return f_lseek(&d->f, (FSIZE_t)(lba <= d->offset ? 0 : lba - d->offset) * 512) == FR_OK;
}

// ------------------------------------------------------------ commands
static void process_read(ide_config *ide, int multi)
{
	drive_t *drive = &ide->drive[ide->regs.drv];
	uint32_t lba = get_lba(ide);
	uint16_t req;
	uint32_t cnt = multi ? get_cnt(ide) : 1;

	ide->null = !seek_lba(drive, lba);
	if (!ide->null) ide->null = !readhdd(drive, lba, cnt);
	if (ide->null) memset(ide_buf, 0, cnt * 512);

	while (1) {
		lba += cnt;
		ide->regs.sector_count -= cnt;
		put_lba(ide, lba);

		ide->regs.io_size = cnt;
		ide->regs.status = ATA_STATUS_RDP | ATA_STATUS_RDY | ATA_STATUS_DRQ | ATA_STATUS_IRQ;
		if (!ide->regs.sector_count) ide->regs.status |= ATA_STATUS_END;

		if (ide->regs.io_fast) { ide_set_regs(ide); ide_send_data(ide_buf, cnt * 256); }
		else { ide_send_data(ide_buf, cnt * 256); ide->regs.status &= ~ATA_STATUS_RDP; ide_set_regs(ide); }

		if (!ide->regs.sector_count) { ide->state = IDE_STATE_IDLE; break; }

		cnt = multi ? get_cnt(ide) : 1;
		if (!ide->null) ide->null = !readhdd(drive, lba, cnt);
		if (ide->null) memset(ide_buf, 0, cnt * 512);

		req = 0;
		while (!req) req = (ide_check() >> ide->bitoff) & 7;
		if (req != 5) { ide->state = IDE_STATE_IDLE; break; }
	}
}

static void process_write(ide_config *ide, int multi)
{
	drive_t *drive = &ide->drive[ide->regs.drv];
	uint32_t lba = get_lba(ide), cnt;
	uint16_t req;
	uint8_t irq = 0;

	ide->null = !seek_lba(drive, lba);

	while (1) {
		cnt = multi ? get_cnt(ide) : 1;
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_DRQ | irq;
		irq = ATA_STATUS_IRQ;
		ide->regs.io_size = cnt;
		ide_set_regs(ide);

		req = 0;
		while (!req) req = (ide_check() >> ide->bitoff) & 7;
		if (req != 5) { ide->state = IDE_STATE_IDLE; break; }

		ide_recv_data(ide_buf, cnt * 256);

		if (!ide->null && lba >= drive->offset) {
			UINT n;
			ide->null = f_write(&drive->f, ide_buf, cnt * 512, &n) != FR_OK || n != cnt * 512;
		}
		lba += cnt;
		ide->regs.sector_count -= cnt;
		put_lba(ide, lba);

		if (!ide->regs.sector_count) {
			f_sync(&drive->f);
			ide->state = IDE_STATE_IDLE;
			ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_IRQ;
			ide_set_regs(ide);
			break;
		}
	}
}

static int handle_hdd(ide_config *ide)
{
	switch (ide->regs.cmd) {
	case 0xEC: {   // identify
		uint8_t drv = ide->regs.drv;
		memset(&ide->regs, 0, sizeof(ide->regs));
		ide->regs.drv = drv;
		ide->regs.io_size = 1;
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_DRQ | ATA_STATUS_IRQ | ATA_STATUS_END;
		build_identify(&ide->drive[ide->regs.drv], (uint16_t *)ide_buf);
		ide_send_data((uint16_t *)ide_buf, 256);
		ide_set_regs(ide);
		break; }
	case 0xC4: process_read(ide, 1); break;              // read multiple
	case 0x20: case 0x21: process_read(ide, 0); break;    // read
	case 0xC5: process_write(ide, 1); break;              // write multiple
	case 0x30: case 0x31: process_write(ide, 0); break;   // write
	case 0xC6:                                            // set multiple
		if (ide->regs.sector_count > IO_MAX) return 1;
		ide->drive[ide->regs.drv].spb = ide->regs.sector_count;
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_IRQ;
		ide_set_regs(ide);
		break;
	case 0x10 ... 0x1F:                                   // recalibrate
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_IRQ;
		ide->regs.cylinder = 0;
		ide_set_regs(ide);
		break;
	case 0x40:                                            // read verify
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_IRQ;
		ide_set_regs(ide);
		break;
	case 0x91:                                            // initialize device parameters
		ide_set_geometry(&ide->drive[ide->regs.drv], ide->regs.sector_count, ide->regs.head + 1);
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_IRQ;
		ide_set_regs(ide);
		break;
	default:
		return 2;                                         // not a command a hard disk has: aborted, as a real drive does
	}
	return 0;
}

static void ide_io(int num, int req)
{
	ide_config *ide = &ide_inst[num];
#ifdef IDE_TRACE
	if (req) printf_("ide%d: req %d\n", num, req);
#endif

	if (req == 0) {
		if (ide->state == IDE_STATE_RESET) {
			ide->state = IDE_STATE_IDLE;
			ide->regs.status = ATA_STATUS_RDY;
			ide_set_regs(ide);
		}
	}
	else if (req == 4) {                                  // command
		ide->state = IDE_STATE_IDLE;
		ide_get_regs(ide);
#ifdef IDE_TRACE
		printf_("ide%d: cmd %x drv %d c/h/s %u/%u/%u cnt %d -> %u\n", num, ide->regs.cmd, ide->regs.drv, ide->regs.cylinder, ide->regs.head, ide->regs.sector, ide->regs.sector_count, get_lba(ide));
#endif
		ide->null = 0;
		ide_ev_t *ev = log_add(num, 4, ide);
		uint8_t cmd0 = ide->regs.cmd; uint32_t lba0 = get_lba(ide);
		int err = ide->drive[ide->regs.drv].present ? handle_hdd(ide) : 1;
		// errors, for the menu: not the commands a hard disk does not have (0xA1, the probe
		// for a CD-ROM drive, comes at every start of the system)
		if (ide->drive[ide->regs.drv].present) { stat_cmds++; if (err == 1 || ide->null) { stat_errs++; stat_cmd = cmd0; stat_lba = lba0; } }
		ev->res = err ? 1 : ide->null ? 2 : 0;
		if (err) {
			ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_ERR | ATA_STATUS_IRQ;
			ide->regs.error = ATA_ERR_ABRT;
			ide_set_regs(ide);
		}
	}
	else if (req == 5) {                                  // unexpected data request
		log_add(num, 5, ide);
		ide->state = IDE_STATE_IDLE;
		ide->regs.status = ATA_STATUS_RDY | ATA_STATUS_ERR | ATA_STATUS_IRQ;
		ide->regs.error = ATA_ERR_ABRT;
		ide_set_regs(ide);
	}
	else if (req == 6) {                                  // reset
		ide_get_regs(ide);
		log_add(num, 6, ide);
		ide->regs.head = 0;
		ide->regs.error = 0;
		ide->regs.sector = 1;
		ide->regs.sector_count = 1;
		ide->regs.cylinder = ide->drive[ide->regs.drv].present ? 0x0000 : 0xFFFF;
		ide->regs.status = ATA_STATUS_BSY;
		ide_set_regs(ide);
		ide->state = IDE_STATE_RESET;
	}
}

// ------------------------------------------------------------ public
void ide_poll(void)
{
	uint16_t req = ide_check();
	if ((req & 0xF000) != 0xE000) return;
	ide_io(0, req & 7);
	ide_io(1, (req >> 3) & 7);
}

int ide_open(int unit, const char *path)
{
	drive_t *drive = &ide_inst[unit >> 1].drive[unit & 1];
	if (drive->present) { f_close(&drive->f); drive->present = 0; }
	drive->name[0] = 0;

	if (path && path[0] && (f_open(&drive->f, path, FA_READ | FA_WRITE) == FR_OK ||
	                        f_open(&drive->f, path, FA_READ) == FR_OK)) {
		chs_t chs;
		strlcpy_(drive->name, path, sizeof(drive->name));
		// Without a cluster map every seek walks the file's FAT chain from the
		// start: ~100 SD reads per sector deep in a 50 MB image, so Kickstart's
		// reads crawled and booting looked hung.  Up to 10 fragments mapped.
		drive->clmt[0] = sizeof(drive->clmt) / sizeof(drive->clmt[0]);
		drive->f.cltbl = drive->clmt;
		if (f_lseek(&drive->f, CREATE_LINKMAP) != FR_OK) drive->f.cltbl = 0;
		printf_("ide: %s fast seek\n", drive->f.cltbl ? "using" : "no");
		guess_geometry(&drive->f, &chs);
		// The virtual partition must carry the image's own DosType (DOS\3,
		// DOS\5 ...), else the ROM filesystem is mounted with the wrong mode.
		UINT n;
		drive->dostype = 0x444f5301;
		if (f_lseek(&drive->f, 0) == FR_OK && f_read(&drive->f, ide_buf, 4, &n) == FR_OK && n == 4 &&
		    ide_buf[0] == 'D' && ide_buf[1] == 'O' && ide_buf[2] == 'S' && ide_buf[3] < 8)
			drive->dostype = 0x444f5300 | ide_buf[3];
		ide_img_set(unit, 1, chs.sectors, chs.heads, -chs.offset);
		return 1;
	}
	ide_img_set(unit, 0, 0, 0, 0);
	return 0;
}

int ide_present(int unit) { return ide_inst[unit >> 1].drive[unit & 1].present; }
const char *ide_name(int unit) { return ide_inst[unit >> 1].drive[unit & 1].name; }
