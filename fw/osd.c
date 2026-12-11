// AmigaNext on-screen display, drawn into osd.v
// 16 lines x 32 characters (256 x 128 pixels).  Protocol as Main_MiSTer:
// 0x20|line followed by 256 column bytes writes a line; 0x41/0x40 shows/hides.
// AmigaNext adds 0x60: 16 text colours, 16 background colours, 16 flags
// (bit 0 = solid background), one per line, colours as RRRGGGBB.
#include "lib.h"
#include "spi.h"
#include "osd.h"
#include "font.h"
#define ICONS_TABLE
#include "icons.h"

#define OSD_CMD_WRITE   0x20
#define OSD_CMD_ENABLE  0x41
#define OSD_CMD_DISABLE 0x40
#define OSD_CMD_COLOURS 0x60

// Workbench 1.3 colours: blue, white, black, orange
static const uint8_t style_fg[ST_COUNT]    = { 0xFF, 0xFF, 0x00, 0xDB, 0xFF, 0x92, 0xFC };   // the last: yellow, for the banana
static const uint8_t style_bg[ST_COUNT]    = { 0x01, 0x0A, 0xF0, 0x05, 0xC0, 0x01, 0x01 };
static const uint8_t style_solid[ST_COUNT] = { 1,    1,    1,    1,    1,    1,    1    };

static uint8_t osdbuf[OSD_LINES * 256];
static uint8_t line_style[OSD_LINES];
static uint32_t dirty;
static uint32_t ruled;          // lines with a rule along the bottom (osd_rule)
static int styles_dirty = 1;
static int visible;

void osd_clear(void)
{
	memset(osdbuf, 0, sizeof(osdbuf));
	for (int i = 0; i < OSD_LINES; i++) osd_style(i, ST_BODY);
	dirty = 0xFFFF;
	ruled = 0;
}

void osd_style(int line, int style)
{
	if (line < 0 || line >= OSD_LINES || line_style[line] == style) return;
	line_style[line] = style;
	styles_dirty = 1;
}

static const unsigned char *glyph(unsigned char c)
{
	c &= 0x7F;
	return c < 32 ? iconfont[c] : charfont[c - 32];
}

// text from a column on, no clearing
static void put(int line, int col, const char *s)
{
	uint8_t *p = osdbuf + line * 256 + col * 8;
	for (; *s && col < OSD_COLS; s++, col++) {
		const unsigned char *g = glyph((uint8_t)*s);
		for (int c = 0; c < 8; c++) *p++ = g[c];
	}
	dirty |= 1u << line;
}

void osd_print(int line, const char *s, int invert)
{
	if (line < 0 || line >= OSD_LINES) return;
	memset(osdbuf + line * 256, 0, 256);
	ruled &= ~(1u << line);
	put(line, 0, s);
	if (invert) osd_style(line, ST_SEL);
	else if (line_style[line] == ST_SEL) osd_style(line, ST_BODY);
}

void osd_rule(int line)
{
	if (line < 0 || line >= OSD_LINES) return;
	uint8_t *p = osdbuf + line * 256;
	for (int i = 4; i < 252; i++) p[i] |= 0x80;
	ruled |= 1u << line;
	dirty |= 1u << line;
}

// " I label            value " with the value right-aligned; a selected
// value that can be changed gets arrows either side
void osd_item(int line, const char *icon, const char *label, const char *value, int sel, int arrows)
{
	if (line < 0 || line >= OSD_LINES) return;
	memset(osdbuf + line * 256, 0, 256);
	ruled &= ~(1u << line);
	if (icon) put(line, 1, icon);
	int lc = label ? strlen(label) : 0;
	if (label) put(line, 3, label);
	osd_style(line, sel ? ST_SEL : ST_BODY);
	if (!value) return;
	int first = 3 + lc + (lc ? 1 : 0);          // first column the value may use
	int last = 30;                              // column 31 is the right arrow
	int vl = strlen(value), room = last - first + 1 - (arrows ? 1 : 0);
	if (vl > room) vl = room > 0 ? room : 0;
	int col = last - vl + 1;
	char buf[OSD_COLS + 1];
	memcpy(buf, value, vl); buf[vl] = 0;
	put(line, col, buf);
	if (sel && arrows) { put(line, col - 1, IC_LARROW); put(line, 31, IC_RARROW); }
}

// rewrite `width` character cells of a line from column `col` with the start
// of s (scrolling text); the rest of the line, and its rule, stay
void osd_field(int line, int col, int width, const char *s)
{
	char buf[OSD_COLS + 1];
	int n = 0;
	if (line < 0 || line >= OSD_LINES || col < 0 || col >= OSD_COLS) return;
	if (width > OSD_COLS - col) width = OSD_COLS - col;
	while (n < width && s[n]) { buf[n] = s[n]; n++; }
	buf[n] = 0;
	uint8_t *p = osdbuf + line * 256;
	memset(p + col * 8, 0, width * 8);
	put(line, col, buf);
	if (ruled & (1u << line))
		for (int i = col * 8; i < (col + width) * 8; i++) if (i >= 4 && i < 252) p[i] |= 0x80;
}

// a scroll bar in the last column
void osd_scrollbar(int first_line, int lines, int top, int shown, int total)
{
	if (total <= shown) return;
	int px = lines * 8;
	int len = px * shown / total; if (len < 4) len = 4;
	int pos = (px - len) * top / (total - shown);
	for (int l = 0; l < lines; l++) {
		uint8_t *p = osdbuf + (first_line + l) * 256 + 31 * 8;
		memset(p, 0, 8);
		for (int r = 0; r < 8; r++) {
			int y = l * 8 + r;
			if (y >= pos && y < pos + len) { p[2] |= 1 << r; p[3] |= 1 << r; p[4] |= 1 << r; p[5] |= 1 << r; }
			else if (!(y & 1)) p[4] |= 1 << r;
		}
		dirty |= 1u << (first_line + l);
	}
}

void osd_update(void)
{
	if (styles_dirty) {
		EnableOsd();
		spi8(OSD_CMD_COLOURS);
		for (int i = 0; i < OSD_LINES; i++) spi8(style_fg[line_style[i]]);
		for (int i = 0; i < OSD_LINES; i++) spi8(style_bg[line_style[i]]);
		for (int i = 0; i < OSD_LINES; i++) spi8(style_solid[line_style[i]]);
		DisableOsd();
		styles_dirty = 0;
	}
	for (int l = 0; l < OSD_LINES; l++) {
		if (!(dirty & (1u << l))) continue;
		EnableOsd();
		spi8(OSD_CMD_WRITE | l);
		const uint8_t *p = osdbuf + l * 256;
		for (int i = 0; i < 256; i++) spi8(p[i]);
		DisableOsd();
	}
	dirty = 0;
}

void osd_show(int on)
{
	visible = on;
	spi_osd_cmd(on ? OSD_CMD_ENABLE : OSD_CMD_DISABLE);
}

int osd_visible(void) { return visible; }
