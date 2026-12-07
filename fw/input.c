// AmigaNext input: PS/2 keyboard and mouse, Next membrane keyboard, buttons.
// Key presses become Amiga raw key codes (bit 7 = release) sent to the
// Minimig keyboard controller, or menu keys while the OSD is open.
#include "lib.h"
#include "hw.h"
#include "input.h"
#include "osd.h"

// ------------------------------------------------------------ Amiga side
static uint8_t amiga_down[16];          // bitmap of keys currently held

// The CIA has no queue: a code lands straight in its serial data register,
// so a second code sent before the Amiga has read the first overwrites it
// (Shift + key sent together lost the Shift down and the key up). Codes are
// queued and sent at most one per KQ_GAP ms, like a real keyboard's pace.
#define KQ_GAP 3
static uint8_t kq[32];
static uint8_t kq_r, kq_w;
static uint32_t kq_t;

static void kq_send(void)
{
	while (kq_r != kq_w && millis() - kq_t >= KQ_GAP) {
		AMIGA_KBD = (2u << 8) | kq[kq_r];
		kq_r = (kq_r + 1) & 31;
		kq_t = millis();
	}
}

static void amiga_key(uint8_t code, int down)
{
	uint8_t bit = 1u << (code & 7), *b = &amiga_down[(code >> 3) & 15];
	if (down) { if (*b & bit) return; *b |= bit; }
	else      { if (!(*b & bit)) return; *b &= ~bit; }
	uint8_t n = (kq_w + 1) & 31;
	if (n == kq_r) return;                  // full: cannot happen at typing speed
	kq[kq_w] = (code & 0x7F) | (down ? 0 : 0x80);
	kq_w = n;
	kq_send();
}

void input_release_all(void)
{
	for (int c = 0; c < 128; c++) if (amiga_down[c >> 3] & (1u << (c & 7))) amiga_key(c, 0);
}

// ------------------------------------------------------------ menu key queue
static uint16_t mq[16];
static uint8_t mq_r, mq_w;

static void menu_push(uint16_t k) { uint8_t n = (mq_w + 1) & 15; if (n != mq_r) { mq[mq_w] = k; mq_w = n; } }
int input_menu_key(void) { if (mq_r == mq_w) return 0; int k = mq[mq_r]; mq_r = (mq_r + 1) & 15; return k; }

static int hotkey_menu;        // set when the menu should toggle
static int hotkey_reset;
int input_take_menu_toggle(void) { int r = hotkey_menu; hotkey_menu = 0; return r; }
int input_take_reset(void)       { int r = hotkey_reset; hotkey_reset = 0; return r; }

// Amiga raw code -> menu key (US layout characters for typing names)
static const char amiga_chr[0x40] = {
	'`','1','2','3','4','5','6','7','8','9','0','-','=','\\',0,'0',
	'q','w','e','r','t','y','u','i','o','p','[',']',0,'1','2','3',
	'a','s','d','f','g','h','j','k','l',';','\'',0,0,'4','5','6',
	'<','z','x','c','v','b','n','m',',','.','/',0,'.','7','8','9',
};

static int capturing;
void input_capture(int on) { capturing = on; }

static void key_event(uint8_t amiga, int down)
{
	if (osd_visible()) {
		if (!down) return;
		if (capturing) { capturing = 0; menu_push(MK_KEY | (amiga & 0x7F)); return; }
		switch (amiga) {
		case 0x4C: menu_push(MK_UP); break;
		case 0x4D: menu_push(MK_DOWN); break;
		case 0x4F: menu_push(MK_LEFT); break;
		case 0x4E: menu_push(MK_RIGHT); break;
		case 0x44: case 0x43: case 0x40: menu_push(MK_ENTER); break;
		case 0x45: menu_push(MK_ESC); break;
		case 0x41: case 0x46: menu_push(MK_BACK); break;
		default: if (amiga < 0x40 && amiga_chr[amiga]) menu_push((uint8_t)amiga_chr[amiga]); break;
		}
		return;
	}
	amiga_key(amiga, down);
}

// ------------------------------------------------------------ PS/2 keyboard
// set 2 make code -> Amiga raw code (0xFF = unmapped)
static const uint8_t ps2_map[0x84] = {
	[0x00 ... 0x83] = 0xFF,
	[0x0E]=0x00, [0x16]=0x01, [0x1E]=0x02, [0x26]=0x03, [0x25]=0x04, [0x2E]=0x05, [0x36]=0x06,
	[0x3D]=0x07, [0x3E]=0x08, [0x46]=0x09, [0x45]=0x0A, [0x4E]=0x0B, [0x55]=0x0C, [0x5D]=0x0D,
	[0x66]=0x41, [0x0D]=0x42,
	[0x15]=0x10, [0x1D]=0x11, [0x24]=0x12, [0x2D]=0x13, [0x2C]=0x14, [0x35]=0x15, [0x3C]=0x16,
	[0x43]=0x17, [0x44]=0x18, [0x4D]=0x19, [0x54]=0x1A, [0x5B]=0x1B, [0x5A]=0x44,
	[0x58]=0x62,
	[0x1C]=0x20, [0x1B]=0x21, [0x23]=0x22, [0x2B]=0x23, [0x34]=0x24, [0x33]=0x25, [0x3B]=0x26,
	[0x42]=0x27, [0x4B]=0x28, [0x4C]=0x29, [0x52]=0x2A,
	[0x12]=0x60, [0x61]=0x30, [0x1A]=0x31, [0x22]=0x32, [0x21]=0x33, [0x2A]=0x34, [0x32]=0x35,
	[0x31]=0x36, [0x3A]=0x37, [0x41]=0x38, [0x49]=0x39, [0x4A]=0x3A, [0x59]=0x61,
	[0x14]=0x63, [0x11]=0x64, [0x29]=0x40, [0x76]=0x45,
	[0x05]=0x50, [0x06]=0x51, [0x04]=0x52, [0x0C]=0x53, [0x03]=0x54, [0x0B]=0x55, [0x83]=0x56,
	[0x0A]=0x57, [0x01]=0x58, [0x09]=0x59, [0x78]=0x5F,           // F11 = Help
	[0x70]=0x0F, [0x69]=0x1D, [0x72]=0x1E, [0x7A]=0x1F, [0x6B]=0x2D, [0x73]=0x2E, [0x74]=0x2F,
	[0x6C]=0x3D, [0x75]=0x3E, [0x7D]=0x3F, [0x71]=0x3C, [0x79]=0x5E, [0x7B]=0x4A, [0x7C]=0x5D,
	[0x77]=0x5A, [0x7E]=0x5B,
};

static uint8_t ps2_e0_map(uint8_t c)
{
	switch (c) {
	case 0x75: return 0x4C; case 0x72: return 0x4D; case 0x74: return 0x4E; case 0x6B: return 0x4F;
	case 0x71: return 0x46; case 0x5A: return 0x43; case 0x4A: return 0x5C;
	case 0x14: return 0x63; case 0x11: return 0x65;
	case 0x1F: return 0x66; case 0x27: return 0x67; case 0x2F: return 0x67;
	case 0x70: return 0x5F;                                        // Insert = Help
	}
	return 0xFF;
}

static int ps2_e0, ps2_f0, caps_on;

static void ps2_kbd_byte(uint8_t b)
{
	if (b == 0xE0) { ps2_e0 = 1; return; }
	if (b == 0xF0) { ps2_f0 = 1; return; }
	if (b == 0xE1 || b == 0xAA || b == 0xFA || b == 0xEE) { ps2_e0 = ps2_f0 = 0; return; }
	int down = !ps2_f0, ext = ps2_e0;
	uint8_t a = ext ? ps2_e0_map(b) : (b < sizeof(ps2_map) ? ps2_map[b] : 0xFF);
	ps2_e0 = ps2_f0 = 0;

	if (!ext && b == 0x07) { if (down) hotkey_menu = 1; return; }       // F12: menu
	if (a == 0xFF) return;
	if (a == 0x62 && !osd_visible()) {                                 // Caps Lock toggles
		if (down) { caps_on = !caps_on; amiga_key(0x62, caps_on); }
		return;
	}
	key_event(a, down);
}

// ------------------------------------------------------------ PS/2 devices
// The Next's PS/2 socket has two channels: the main pins (channel 0) and
// pins 2/6 (channel 1, the mouse half of a splitter cable). A mouse can be
// on either, so each channel is identified at start-up (reset: a mouse
// answers AA 00, a keyboard AA) and again whenever a device is plugged in.
enum { DEV_NONE, DEV_KBD, DEV_MOUSE };
static uint8_t ps2_role[2] = { DEV_KBD, DEV_NONE };

static uint32_t ps2_fifo(int ch) { return ch ? PS2_MOUSE : PS2_KBD; }
static void ps2_flush(int ch) { while (ps2_fifo(ch) & 0x100) ; }

static int ps2_recv(int ch, uint32_t ms)
{
	uint32_t t = millis(), v;
	do { if ((v = ps2_fifo(ch)) & 0x100) return v & 0xFF; } while (millis() - t < ms);
	return -1;
}

// host -> device byte, bit-banged on the open-drain lines of one channel
// (PS2_LINES: [1:0] clock low, [3:2] data low, one bit per channel)
static int ps2_send(int ch, uint8_t v)
{
	const uint32_t CLK = 1u << ch, DAT = 4u << ch;
	uint32_t t;
	PS2_LINES = CLK;                      // clock low: inhibit the device
	delay_ms(1);
	PS2_LINES = CLK | DAT;                // start bit
	PS2_LINES = DAT;                      // release clock: the device clocks the bits in
	int par = 1;
	for (int i = 0; i < 10; i++) {
		int bit = (i < 8) ? (v >> i) & 1 : (i == 8) ? par : 1;
		if (i < 8) par ^= bit;
		t = millis();
		while (PS2_LINES & CLK) if (millis() - t > 30) goto fail;     // clock low
		PS2_LINES = bit ? 0 : DAT;
		t = millis();
		while (!(PS2_LINES & CLK)) if (millis() - t > 30) goto fail;  // clock high
	}
	PS2_LINES = 0;
	t = millis();
	while (PS2_LINES & DAT) if (millis() - t > 30) goto fail;         // ack: device pulls data low
	t = millis();
	while ((PS2_LINES & (CLK | DAT)) != (CLK | DAT)) if (millis() - t > 30) break;   // and lets go
	return 1;
fail:
	PS2_LINES = 0;
	return 0;
}

// command byte, wait for its FA acknowledge
static int ps2_cmd(int ch, uint8_t v)
{
	for (int tries = 0; tries < 2; tries++) {
		ps2_flush(ch);
		if (!ps2_send(ch, v)) return 0;
		int r;
		uint32_t t = millis();
		while ((r = ps2_recv(ch, 30)) >= 0 && millis() - t < 60) {
			if (r == 0xFA) return 1;
			if (r == 0xFE) break;             // resend
		}
	}
	return 0;
}

static int mpkt_n;
static uint8_t mpkt[3];
static uint32_t mpkt_t;

static void mouse_enable(int ch)
{
	ps2_role[ch] = DEV_MOUSE;
	mpkt_n = 0;
	ps2_cmd(ch, 0xF6);                    // defaults: 100 samples/s, 3-byte packets
	ps2_cmd(ch, 0xF4);                    // start streaming
	printf_("ps2: mouse on channel %d\n", ch);
}

static void ps2_probe(int ch)
{
	if (!ps2_cmd(ch, 0xFF)) {             // reset; nothing clocked it in = nothing plugged in
		printf_("ps2: channel %d empty\n", ch);
		if (ch == 1) ps2_role[ch] = DEV_NONE;
		return;
	}
	int r = -1;
	uint32_t t = millis();
	while (millis() - t < 1500 && (r = ps2_recv(ch, 50)) != 0xAA) ;   // self test (up to ~1 s)
	if (r != 0xAA) return;
	if (ps2_recv(ch, 60) == 0x00) mouse_enable(ch);
	else { ps2_role[ch] = DEV_KBD; printf_("ps2: keyboard on channel %d\n", ch); }
}

static void ps2_mouse_byte(uint8_t b)
{
	uint32_t now = millis();
	if (mpkt_n && now - mpkt_t > 30) mpkt_n = 0;   // a packet arrives in ~3 ms: resync on gaps
	mpkt_t = now;
	if (mpkt_n == 0 && !(b & 0x08)) return;       // first byte always has bit 3 set
	mpkt[mpkt_n++] = b;
	if (mpkt_n < 3) return;
	mpkt_n = 0;
	if (mpkt[0] & 0xC0) return;                   // overflow: drop
	int dx = mpkt[1] - ((mpkt[0] & 0x10) ? 256 : 0);
	int dy = mpkt[2] - ((mpkt[0] & 0x20) ? 256 : 0);
	dy = -dy;                                     // PS/2 y is up, Amiga y is down
	if (dx > 127) dx = 127; if (dx < -127) dx = -127;
	if (dy > 127) dy = 127; if (dy < -127) dy = -127;
	if (osd_visible()) return;
	// always X then Y: Minimig treats a second Y in a row as the scroll wheel
	AMIGA_KBD = (0u << 8) | (uint8_t)dx;
	AMIGA_KBD = (1u << 8) | (uint8_t)dy;
	AMIGA_MBTN = mpkt[0] & 7;                     // left, right, middle
}

// per-channel byte: also spots a device being plugged in (BAT: AA, then 00 for a mouse)
static uint8_t ps2_last[2];
static uint32_t ps2_last_t[2];

static void ps2_byte(int ch, uint8_t b)
{
	uint32_t now = millis();
	int plugged_mouse = ps2_last[ch] == 0xAA && b == 0x00 && now - ps2_last_t[ch] < 60;
	ps2_last[ch] = b; ps2_last_t[ch] = now;
	if (plugged_mouse) { mouse_enable(ch); return; }
	if (ps2_role[ch] == DEV_MOUSE) ps2_mouse_byte(b);
	else {
		if (ps2_role[ch] == DEV_NONE) ps2_role[ch] = DEV_KBD;
		ps2_kbd_byte(b);
	}
}

// ------------------------------------------------------------ Next membrane
// bit = row*7 + col.  Rows/columns as on the Next:
//   row0 CS Z X C V | UP EXTEND   (col 6, col 5)
//   row1 A S D F G  | GRAPH CAPSLOCK
//   row2 Q W E R T  | INV TRUE
//   row3 1 2 3 4 5  | EDIT BREAK
//   row4 0 9 8 7 6  | " ;
//   row5 P O I U Y  | . ,
//   row6 EN L K J H | RIGHT DELETE
//   row7 SP SS M N B| DOWN LEFT
#define K(r,c) ((r)*7+(c))
static const uint8_t memb_map[56] = {
	[K(0,0)]=0x60, [K(0,1)]=0x31, [K(0,2)]=0x32, [K(0,3)]=0x33, [K(0,4)]=0x34, [K(0,5)]=0xFF, [K(0,6)]=0x4C,
	[K(1,0)]=0x20, [K(1,1)]=0x21, [K(1,2)]=0x22, [K(1,3)]=0x23, [K(1,4)]=0x24, [K(1,5)]=0x62, [K(1,6)]=0x63,
	[K(2,0)]=0x10, [K(2,1)]=0x11, [K(2,2)]=0x12, [K(2,3)]=0x13, [K(2,4)]=0x14, [K(2,5)]=0x66, [K(2,6)]=0x67,
	[K(3,0)]=0x01, [K(3,1)]=0x02, [K(3,2)]=0x03, [K(3,3)]=0x04, [K(3,4)]=0x05, [K(3,5)]=0x45, [K(3,6)]=0x5F,
	[K(4,0)]=0x0A, [K(4,1)]=0x09, [K(4,2)]=0x08, [K(4,3)]=0x07, [K(4,4)]=0x06, [K(4,5)]=0x29, [K(4,6)]=0x2A,
	[K(5,0)]=0x19, [K(5,1)]=0x18, [K(5,2)]=0x17, [K(5,3)]=0x16, [K(5,4)]=0x15, [K(5,5)]=0x38, [K(5,6)]=0x39,
	[K(6,0)]=0x44, [K(6,1)]=0x28, [K(6,2)]=0x27, [K(6,3)]=0x26, [K(6,4)]=0x25, [K(6,5)]=0x41, [K(6,6)]=0x4E,
	[K(7,0)]=0x40, [K(7,1)]=0x64, [K(7,2)]=0x37, [K(7,3)]=0x36, [K(7,4)]=0x35, [K(7,5)]=0x4F, [K(7,6)]=0x4D,
};
// EXTEND + 1..0 = F1..F10, EXTEND + Enter = menu
static const uint8_t memb_ext_digit[10] = { 0x50,0x51,0x52,0x53,0x54,0x55,0x56,0x57,0x58,0x59 };

// EXTEND + letter = the symbol printed on the key (US Amiga keymap), EXTEND + True Video = Tab,
// EXTEND + Delete = Del:
// code | 0x80 = with Shift
static uint8_t memb_ext_sym(int i)
{
	switch (i) {
	case K(0,1): return 0x29|0x80;  // Z  :
	case K(0,3): return 0x3A|0x80;  // C  ?
	case K(0,4): return 0x3A;       // V  /
	case K(7,4): return 0x08|0x80;  // B  *
	case K(6,1): return 0x0C;       // L  =
	case K(6,2): return 0x0C|0x80;  // K  +
	case K(6,3): return 0x0B;       // J  -
	case K(6,4): return 0x06|0x80;  // H  ^
	case K(1,0): return 0x00|0x80;  // A  ~
	case K(1,1): return 0x0D|0x80;  // S  |
	case K(1,2): return 0x0D;       // D  backslash
	case K(1,3): return 0x1A|0x80;  // F  {
	case K(1,4): return 0x1B|0x80;  // G  }
	case K(2,3): return 0x38|0x80;  // R  <
	case K(2,4): return 0x39|0x80;  // T  >
	case K(5,4): return 0x1A;       // Y  [
	case K(5,3): return 0x1B;       // U  ]
	case K(7,0): return 0x0B|0x80;  // Space  _
	case K(2,5): return 0x42;       // True Video  Tab
	case K(6,5): return 0x46;       // Delete  Del
	}
	return 0xFF;
}

static uint64_t memb_prev;
static uint8_t memb_sent[56];          // the code sent for each key while held
static uint8_t memb_shifted[56];       // a Shift was added for this key

static void membrane_poll(void)
{
	uint64_t m = KEYB_LO | ((uint64_t)KEYB_HI << 32);
	// a floating or misread matrix shows lots of keys at once; never pass
	// that on (it could hold Ctrl + both Amiga keys = keyboard reset)
	int n = 0;
	for (uint64_t t = m; t; t &= t - 1) n++;
	if (n > 8) m = 0;
	uint64_t ch = m ^ memb_prev;
	if (!ch) return;
	int extend = (m >> K(0,5)) & 1;
	for (int i = 0; i < 56; i++) {
		if (!((ch >> i) & 1) || i == K(0,5)) continue;
		int down = (m >> i) & 1;
		if (down) {
			uint8_t a = memb_map[i];
			if (extend) {
				if (i == K(6,0)) { hotkey_menu = 1; memb_sent[i] = 0xFF; continue; }
				int digit = -1;
				if (i >= K(3,0) && i <= K(3,4)) digit = i - K(3,0);          // 1..5
				if (i >= K(4,0) && i <= K(4,4)) digit = 9 - (i - K(4,0));    // 0,9,8,7,6
				if (digit >= 0) a = memb_ext_digit[digit];
				else {
					uint8_t sy = memb_ext_sym(i);
					if (sy != 0xFF) {
						a = sy & 0x7F;
						if ((sy & 0x80) && !((m >> K(0,0)) & 1)) { memb_shifted[i] = 1; key_event(0x60, 1); }
					}
				}
			}
			memb_sent[i] = a;
			if (a != 0xFF) key_event(a, 1);
		}
		else if (memb_sent[i] != 0xFF) {
			key_event(memb_sent[i], 0);
			if (memb_shifted[i]) { memb_shifted[i] = 0; key_event(0x60, 0); }
			memb_sent[i] = 0xFF;
		}
	}
	memb_prev = m;
}

// ------------------------------------------------------------ buttons
static uint32_t btn_prev, reset_t0;

static void buttons_poll(void)
{
	uint32_t b = INPUTS & (BTN_DRIVE | BTN_NMI | BTN_RESET);
	uint32_t pressed = b & ~btn_prev;
	if (pressed & BTN_DRIVE) hotkey_menu = 1;
	if (pressed & BTN_NMI)   hotkey_reset = 1;
	if (pressed & BTN_RESET) reset_t0 = millis();
	if ((b & BTN_RESET) && millis() - reset_t0 > 2000) MISC = MISC_REBOOT_NEXT;   // back to NextZXOS
	if ((btn_prev & BTN_RESET) && !(b & BTN_RESET)) hotkey_reset = 1;
	btn_prev = b;
}

// ------------------------------------------------------------ joystick buttons as keys
static const char *const key_names[0x68] = {
	"`","1","2","3","4","5","6","7","8","9","0","-","=","\\",0,"KP 0",
	"Q","W","E","R","T","Y","U","I","O","P","[","]",0,"KP 1","KP 2","KP 3",
	"A","S","D","F","G","H","J","K","L",";","'","#",0,"KP 4","KP 5","KP 6",
	"<","Z","X","C","V","B","N","M",",",".","/",0,"KP .","KP 7","KP 8","KP 9",
	"Space","Backspace","Tab","KP Enter","Return","Esc","Del",0,0,0,"KP -",0,"Up","Down","Right","Left",
	"F1","F2","F3","F4","F5","F6","F7","F8","F9","F10","KP (","KP )","KP /","KP *","KP +","Help",
	"L Shift","R Shift","Caps Lock","Ctrl","L Alt","R Alt","L Amiga","R Amiga",
};

const char *amiga_key_name(uint8_t code)
{
	if (code == JOYMAP_NONE) return "joystick";
	if (code < 0x68 && key_names[code]) return key_names[code];
	return "?";
}

// The joystick port's inputs can each be moved: to an Amiga key, or to another
// joystick input (fire 1 on pad A, say).  A moved input is hidden from the
// Amiga (JOY_MASK) and what it now does is pressed here: keys through the
// keyboard queue, joystick inputs through JOY_INJECT.
static uint8_t joymap[JI_COUNT] = { 0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF };
static int     joymap_port;
static uint16_t joy_prev;
static uint32_t joymask_base;        // JOY_MASK for the moved inputs
static int      pad_hide;            // pads hidden from the Amiga (menu open, or buttons still held after it)
static int      listening;           // the controls menu waits for a pad button

void input_listen(int on) { listening = on; }

static int moved(int i) { return joymap[i] != JOYMAP_NONE && joymap[i] != (JOYMAP_JOY | i); }

// the joystick inputs pressed for the Amiga by moved inputs
static void inject(uint16_t j)
{
	uint32_t v = 0;
	if (!pad_hide)
		for (int i = 0; i < JI_COUNT; i++)
			if (((j >> i) & 1) && (joymap[i] & JOYMAP_JOY) && joymap[i] != JOYMAP_NONE && moved(i))
				v |= 1u << (joymap[i] & 0x0F);
	JOY_INJECT = joymap_port ? v << 11 : v;
}

void input_set_joymap(const uint8_t *map, int port)
{
	// release whatever the old mapping held down
	for (int i = 0; i < JI_COUNT; i++)
		if (joymap[i] < 0x68 && ((joy_prev >> i) & 1)) amiga_key(joymap[i], 0);
	memcpy(joymap, map, JI_COUNT);
	joymap_port = port;
	joy_prev = 0;
	uint32_t mask = 0;
	for (int i = 0; i < JI_COUNT; i++) if (moved(i)) mask |= 1u << i;
	joymask_base = port ? mask << 11 : mask;   // the Amiga no longer sees moved inputs as themselves
	if (!pad_hide) JOY_MASK = joymask_base;
	inject(0);
}

static void joymap_poll(void)
{
	uint16_t j = (JOY_RAW >> (joymap_port ? 11 : 0)) & 0x7FF;
	if (osd_visible() || pad_hide) j = 0;  // the menu has the controls
	uint16_t ch = j ^ joy_prev;
	if (!ch) return;
	for (int i = 0; i < JI_COUNT; i++)
		if (((ch >> i) & 1) && joymap[i] < 0x68) amiga_key(joymap[i], (j >> i) & 1);
	joy_prev = j;
	inject(j);
}

// ------------------------------------------------------------ Mega Drive pad in the menu
// Start + Z on a 6-button pad (either port; Mode works as Start) opens and
// closes the menu.  While it is open the pads drive it: D-pad moves (held, it
// repeats), fire 1 (B) selects, fire 2 (C) goes back (Esc), as in the other
// Next cores; a 2-button joystick works the same.  The Amiga sees nothing from
// the pads while the menu is open, nor afterwards until every button is up.
#define PB(i) (1u << (i))
static uint16_t pad_prev;
static uint32_t pad_rep_t;
static int      pad_rep_k;

static uint32_t pad_prev_raw;

static void pad_poll(void)
{
	uint32_t raw = JOY_RAW, prev_raw = pad_prev_raw;
	pad_prev_raw = raw;
	uint16_t p = (uint16_t)((raw | (raw >> 11)) & 0x7FF);
	uint16_t pressed = p & ~pad_prev;
	int combo = (p & PB(JI_START)) && (p & PB(JI_Z));
	pad_prev = p;
	if (combo && (pressed & (PB(JI_START) | PB(JI_Z)))) hotkey_menu = 1;
	if (osd_visible() || combo) {
		if (!pad_hide) { pad_hide = 1; JOY_MASK = 0x3FFFFF; JOY_INJECT = 0; }
		if (!osd_visible() || combo) { pad_rep_k = 0; return; }
		if (listening) {                          // the controls menu wants the next pad button
			uint16_t mine = (uint16_t)((raw >> (joymap_port ? 11 : 0)) & 0x7FF);
			uint16_t prev_mine = (uint16_t)((prev_raw >> (joymap_port ? 11 : 0)) & 0x7FF);
			uint16_t newp = mine & ~prev_mine;
			for (int i = 0; i < JI_COUNT; i++)
				if ((newp >> i) & 1) { listening = 0; menu_push(MK_PAD | i); break; }
			pad_rep_k = 0;
			return;
		}
		static const uint8_t dir_bit[4] = { JI_UP, JI_DOWN, JI_LEFT, JI_RIGHT };
		static const uint16_t dir_key[4] = { MK_UP, MK_DOWN, MK_LEFT, MK_RIGHT };
		int held = 0;
		for (int i = 0; i < 4; i++) {
			if (pressed & PB(dir_bit[i])) { menu_push(dir_key[i]); pad_rep_k = dir_key[i]; pad_rep_t = millis() + 400; }
			if ((p & PB(dir_bit[i])) && dir_key[i] == pad_rep_k) held = 1;
		}
		if (!held) pad_rep_k = 0;
		else if ((int32_t)(millis() - pad_rep_t) >= 0) { menu_push(pad_rep_k); pad_rep_t = millis() + 110; }
		if (pressed & PB(JI_FIRE1)) menu_push(MK_ENTER);                 // fire 1 / B
		if (pressed & PB(JI_FIRE2)) menu_push(MK_ESC);                   // fire 2 / C
	}
	else if (pad_hide && !p) { pad_hide = 0; JOY_MASK = joymask_base; }
}

// ------------------------------------------------------------ public
void input_init(void)
{
	memset(memb_sent, 0xFF, sizeof(memb_sent));
	memb_prev = 0;
	ps2_probe(0);
	ps2_probe(1);
}

void input_poll(void)
{
	uint32_t v;
	while ((v = PS2_KBD) & 0x100)   ps2_byte(0, (uint8_t)v);
	while ((v = PS2_MOUSE) & 0x100) ps2_byte(1, (uint8_t)v);
	membrane_poll();
	buttons_poll();
	pad_poll();
	joymap_poll();
	kq_send();
}
