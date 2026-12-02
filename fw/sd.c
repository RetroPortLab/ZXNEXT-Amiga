// AmigaNext: SD card over SPI, plus the FatFs disk I/O glue
#include "hw.h"
#include "lib.h"
#include "fatfs/ff.h"
#include "fatfs/diskio.h"

// two cards on one SPI bus with their own selects: SD0 (the Next's boot
// card) and SD1; SPI_CTRL bit 1 picks which one CS drives
static int card;          // the card this transfer is for
static int hc[2];         // 1 = SDHC/SDXC (block addressing)
static int ok_[2];
static uint32_t spi_ctrl_div = 35, div_[2] = {35, 35};
#define sd_hc hc[card]

static inline uint8_t xfer(uint8_t b)
{
	while (SPI_DATA & 0x100) ;
	SPI_DATA = b;
	while (SPI_DATA & 0x100) ;
	return (uint8_t)SPI_DATA;
}

static void cs(int sel) { SPI_CTRL = (spi_ctrl_div << 8) | ((uint32_t)card << 1) | (sel ? 0 : 1); }
static void use(int c) { card = c; spi_ctrl_div = div_[c]; }

static uint8_t cmd(uint8_t c, uint32_t arg)
{
	uint8_t crc = (c == 0) ? 0x95 : (c == 8) ? 0x87 : 0x01, r;
	xfer(0xFF);
	xfer(0x40 | c);
	xfer(arg >> 24); xfer(arg >> 16); xfer(arg >> 8); xfer(arg);
	xfer(crc);
	for (int i = 0; i < 10; i++) if (!((r = xfer(0xFF)) & 0x80)) return r;
	return 0xFF;
}

static uint8_t acmd(uint8_t c, uint32_t arg) { cmd(55, 0); return cmd(c, arg); }

static int sd_init(int c)
{
	use(c);
	ok_[c] = 0;
	spi_ctrl_div = 35;                 // ~400 kHz
	cs(0);
	for (int i = 0; i < 12; i++) xfer(0xFF);
	cs(1);
	uint8_t r = 0xFF;
	for (int i = 0; i < 20 && r != 1; i++) r = cmd(0, 0);
	if (r != 1) { cs(0); div_[c] = 35; return 0; }

	int v2 = 0;
	if (cmd(8, 0x1AA) == 1) {
		uint8_t b[4]; for (int i = 0; i < 4; i++) b[i] = xfer(0xFF);
		v2 = (b[2] == 1 && b[3] == 0xAA);
	}
	uint32_t t = millis();
	do { r = acmd(41, v2 ? 0x40000000 : 0); } while (r != 0 && millis() - t < 1000);
	if (r != 0) { cs(0); div_[c] = 35; return 0; }

	sd_hc = 0;
	if (v2 && cmd(58, 0) == 0) {
		uint8_t ocr = xfer(0xFF); xfer(0xFF); xfer(0xFF); xfer(0xFF);
		sd_hc = (ocr & 0x40) != 0;
	}
	if (!sd_hc) cmd(16, 512);
	cs(0);
	spi_ctrl_div = div_[c] = 1;        // 28.375 / 4 = 7 MHz (was 14 MHz: SD1 mount test on AGA)
	ok_[c] = 1;
	return 1;
}

static int wait_token(void)
{
	uint32_t t = millis(); uint8_t r;
	do { r = xfer(0xFF); } while (r == 0xFF && millis() - t < 200);
	return r == 0xFE;
}

// a 512-byte data block plus CRC through the hardware burst receiver
static void rx_block(uint8_t *buf)
{
	SPI_BURST = 514;
	if (((uint32_t)buf & 3) == 0) {
		uint32_t *w = (uint32_t *)buf;
		for (int i = 0; i < 128; i++) w[i] = SPI_BURST;
	}
	else for (int i = 0; i < 512; i += 4) {
		uint32_t v = SPI_BURST;
		buf[i] = v; buf[i + 1] = v >> 8; buf[i + 2] = v >> 16; buf[i + 3] = v >> 24;
	}
	(void)SPI_BURST;                  // CRC
}

static int sd_read(uint32_t lba, uint8_t *buf)
{
	cs(1);
	if (cmd(17, sd_hc ? lba : lba << 9) != 0 || !wait_token()) { cs(0); return 0; }
	rx_block(buf);
	cs(0);
	return 1;
}

// consecutive blocks: one CMD18 stream, ended with CMD12
static int sd_read_multi(uint32_t lba, uint8_t *buf, uint32_t count)
{
	cs(1);
	if (cmd(18, sd_hc ? lba : lba << 9) != 0) { cs(0); return 0; }
	int ok = 1;
	for (; count; count--, buf += 512) {
		if (!wait_token()) { ok = 0; break; }
		rx_block(buf);
	}
	xfer(0xFF);
	xfer(0x4C); xfer(0); xfer(0); xfer(0); xfer(0); xfer(0x61);   // CMD12
	xfer(0xFF);                                                    // stuff byte
	// A real card keeps streaming the next block for a byte or two after CMD12,
	// so the first non-FF byte is often data, not R1.  The blocks we asked for
	// already arrived intact; like ChaN's driver, don't fail on the R1 value
	// (the sim card answered cleanly, hardware made multi-sector reads fail).
	for (int i = 0; i < 16 && (xfer(0xFF) & 0x80); i++) ;
	uint32_t t = millis();
	while (xfer(0xFF) != 0xFF && millis() - t < 200) ;            // busy
	cs(0);
	return ok;
}

static int sd_write(uint32_t lba, const uint8_t *buf)
{
	cs(1);
	if (cmd(24, sd_hc ? lba : lba << 9) != 0) { cs(0); return 0; }
	xfer(0xFF); xfer(0xFE);
	for (int i = 0; i < 512; i++) xfer(buf[i]);
	xfer(0xFF); xfer(0xFF);
	int ok = (xfer(0xFF) & 0x1F) == 0x05;
	uint32_t t = millis();
	while (xfer(0xFF) == 0 && millis() - t < 500) ;
	cs(0);
	return ok;
}

// ------------------------------------------------------------ FatFs glue
DSTATUS disk_status(BYTE pdrv)     { return pdrv < 2 && ok_[pdrv] ? 0 : STA_NOINIT; }
DSTATUS disk_initialize(BYTE pdrv)
{
	int r = pdrv < 2 && sd_init(pdrv);
	return r ? 0 : STA_NOINIT;
}

DRESULT disk_read(BYTE pdrv, BYTE *buff, LBA_t sector, UINT count)
{
	if (pdrv > 1) return RES_PARERR;
	use(pdrv);
	if (count > 1) return sd_read_multi(sector, buff, count) ? RES_OK : RES_ERROR;
	return sd_read(sector, buff) ? RES_OK : RES_ERROR;
}

DRESULT disk_write(BYTE pdrv, const BYTE *buff, LBA_t sector, UINT count)
{
	if (pdrv > 1) return RES_PARERR;
	use(pdrv);
	for (; count; count--, sector++, buff += 512) if (!sd_write(sector, buff)) return RES_ERROR;
	return RES_OK;
}

DRESULT disk_ioctl(BYTE pdrv, BYTE cmd_, void *buff)
{
	(void)pdrv; (void)buff;
	return cmd_ == CTRL_SYNC ? RES_OK : RES_PARERR;
}
