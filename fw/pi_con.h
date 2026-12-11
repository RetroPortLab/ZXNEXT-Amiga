// NEXTAmiga: the talk with the Pi's console that puts the memory program
// (pi/piram.c) on the Pi, as NEXTMegaCD does it: nothing is typed until the
// Pi's shell answers, each step is answered before the next, and a failure
// says where it stopped and what the Pi said last.
//
// The includer provides: pc_tx(c) (send a byte; it may call pc_feed with
// what arrives meanwhile), pc_rx() (the next byte received, -1 if none),
// pc_ms() (milliseconds), pc_abort() (the user gives up), pc_note(text)
// (progress, for the screen), pi_prog_b64[] and PI_PROG_BYTES.
//
// GPL-3.0
#ifndef PI_CON_H
#define PI_CON_H

static char    pc_tail[25];          // the Pi's last 24 characters
static uint8_t pc_seen;              // the Pi has said something
static char    pc_step;              // where it is (for a failure's message)
static uint8_t pc_esc;

static void pc_feed(int c)
{
	pc_seen = 1;
	// a terminal's escape sequences (the shell's ESC [6n) left out
	if (c == 27) { pc_esc = 1; return; }
	if (pc_esc) { if (c >= 64 && c != '[') pc_esc = 0; return; }
	if (c == '\r' || c == '\n') c = ' ';
	if (c < 32 || c > 126) c = '|';
	if (c == ' ' && pc_tail[23] == ' ') return;
	for (int i = 0; i < 23; i++) pc_tail[i] = pc_tail[i + 1];
	pc_tail[23] = (char)c;
}

static void pc_puts(const char *s) { while (*s) pc_tx((uint8_t)*s++); }

// the text a (1), b (2) or c (3) from the Pi; 0 if none came in time, -1 if the user gave up
static int pc_wait(const char *a, const char *b, const char *c, uint32_t ms)
{
	const char *p[3] = { a, b, c };
	int k[3] = { 0, 0, 0 };
	uint32_t t = pc_ms();
	while (pc_ms() - t < ms) {
		int ch = pc_rx();
		if (ch < 0) { if (pc_abort()) return -1; continue; }
		int raw = ch;
		pc_feed(ch);
		for (int i = 0; i < 3; i++) if (p[i]) {
			if (raw == p[i][k[i]]) { if (!p[i][++k[i]]) return i + 1; }
			else k[i] = (raw == p[i][0]);
		}
	}
	return 0;
}
static void pc_flush(uint32_t ms) { pc_wait(0, 0, 0, ms); }

// The Pi's shell is there and answers: 1.  It may still be starting up, or
// be at AlpineNext's login (root / nextpi), or have an earlier memory
// program in the foreground (Ctrl-C ends it).  The includer calls this only
// when the Pi's serial line is up: a Pi that says nothing gets three
// quarters of a minute (it may be starting, with a quiet console), one that
// talks a minute and a half.
static int pc_ready(void)
{
	pc_step = 'P';
	for (int i = 0; i < 45 && (i < 20 || pc_seen); i++) {
		if (i == 1) pc_note("Waiting for the Pi (a key: without it)");
		pc_puts("\x03");
		pc_flush(150);
		if (pc_abort()) return 0;
		// (the command's own echo has PI''RDY, so only the shell's answer matches)
		pc_puts("echo PI''RDY\r");
		int r = pc_wait("PIRDY", "assword:", "ogin:", 2000);
		if (r < 0) return 0;
		if (r == 1) { pc_flush(100); return 1; }
		// A login.  What was typed may have gone in as the name, or be waiting
		// to: at "Password:" an empty one fails it and the prompt comes again
		// (after the login's own pause), until "login:" stands with nothing
		// after it.
		for (int n = 0; r > 0 && n < 4; n++) {
			if (r == 2) { pc_puts("\r"); r = pc_wait("ogin:", 0, 0, 8000) == 1 ? 3 : 0; }
			if (r == 3) { int q = pc_wait("assword:", 0, 0, 700); if (q < 0) return 0; if (q == 1) r = 2; else break; }
		}
		if (pc_abort()) return 0;
		if (r == 3) {
			pc_puts("root\r");
			if (pc_wait("assword:", 0, 0, 4000) < 0) return 0;
			pc_puts("nextpi\r");
			pc_flush(1500);                        // the greeting ("Last login: ...")
		}
	}
	return 0;
}

// the program typed in as base64, and its length checked
static int pc_upload(void)
{
	pc_step = 'U';
	pc_puts("base64 -d >$D/anpiram <<'ANPI'\r");
	pc_wait("\n", 0, 0, 1000);
	for (int i = 0; pi_prog_b64[i]; i++) {
		pc_puts(pi_prog_b64[i]);
		pc_puts("\r");
		if (pc_wait("\n", 0, 0, 500) < 0) return 0;     // its echo: the line is in
	}
	pc_puts("ANPI\r");
	pc_step = 'V';
	char cmd[72];
	snprintf_(cmd, sizeof(cmd), "[ $(wc -c <$D/anpiram) = %u ] && echo SZ''OK\r", (unsigned)PI_PROG_BYTES);
	pc_puts(cmd);
	return pc_wait("SZOK", 0, 0, 4000) == 1;
}

// Everything up to starting the program: 1 = it is on the Pi, ready to run
// (the caller arms the bridge and types the start line), 0 = failed at
// pc_step, with pc_tail the Pi's last words (pc_seen 0: no Pi answered).
static int pc_prepare(void)
{
	for (int i = 0; i < 24; i++) pc_tail[i] = ' ';
	pc_tail[24] = 0;
	pc_seen = 0; pc_esc = 0;
	while (pc_rx() >= 0) ;                          // what was waiting from before
	if (!pc_ready()) return 0;
	pc_note("Setting up the Pi");
	// its folder (AlpineNext's RAM disk, else /tmp), one left from an earlier start stopped
	pc_step = 'D';
	pc_puts("killall anpiram 2>/dev/null; D=/tmp; [ -d /ram ] && D=/ram; echo D''OK\r");
	if (pc_wait("DOK", 0, 0, 4000) != 1) return 0;
	// The program runs at real-time priority; Linux keeps 5% for itself,
	// taken here as half a millisecond in every ten rather than 50 ms in
	// every second.  AlpineNext's tape player is stopped (in the background).
	// On NextPi these do nothing.
	pc_step = 'R';
	pc_puts("echo 9500 >/proc/sys/kernel/sched_rt_runtime_us; echo 10000 >/proc/sys/kernel/sched_rt_period_us\r");
	pc_puts("(rc-service tapeplayer stop) >/dev/null 2>&1 &\r");
	pc_puts("echo R''OK\r");
	if (pc_wait("ROK", 0, 0, 4000) != 1) return 0;
	pc_note("Copying the memory program to the Pi");
	if (!pc_upload() && (pc_abort() || !pc_upload())) return 0;   // a second go if a character was lost
	pc_step = 'S';
	return 1;
}

#endif
