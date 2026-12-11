// AmigaNext firmware: minimal C library (no libc on the control CPU)
#include <stdarg.h>
#include "lib.h"
#include "hw.h"

void *memcpy(void *d, const void *s, size_t n)
{
	uint8_t *dp = d; const uint8_t *sp = s;
	if ((((uintptr_t)dp | (uintptr_t)sp | n) & 3) == 0) {
		uint32_t *dw = (uint32_t *)dp; const uint32_t *sw = (const uint32_t *)sp;
		for (n >>= 2; n; n--) *dw++ = *sw++;
		return d;
	}
	while (n--) *dp++ = *sp++;
	return d;
}

void *memmove(void *d, const void *s, size_t n)
{
	uint8_t *dp = d; const uint8_t *sp = s;
	if (dp < sp) while (n--) *dp++ = *sp++;
	else { dp += n; sp += n; while (n--) *--dp = *--sp; }
	return d;
}

void *memset(void *d, int c, size_t n)
{
	uint8_t *p = d;
	while (n--) *p++ = (uint8_t)c;
	return d;
}

int memcmp(const void *a, const void *b, size_t n)
{
	const uint8_t *p = a, *q = b;
	for (; n; n--, p++, q++) if (*p != *q) return *p - *q;
	return 0;
}

size_t strlen(const char *s) { const char *p = s; while (*p) p++; return p - s; }

char *strchr(const char *s, int c)
{
	for (; *s; s++) if (*s == (char)c) return (char *)s;
	return c ? 0 : (char *)s;
}

char *strrchr(const char *s, int c)
{
	const char *r = 0;
	for (; *s; s++) if (*s == (char)c) r = s;
	return (char *)r;
}

int strcmp(const char *a, const char *b)
{
	while (*a && *a == *b) a++, b++;
	return (uint8_t)*a - (uint8_t)*b;
}

int strcasecmp(const char *a, const char *b)
{
	while (*a && tolower(*a) == tolower(*b)) a++, b++;
	return tolower((uint8_t)*a) - tolower((uint8_t)*b);
}

char *strcpy(char *d, const char *s) { char *r = d; while ((*d++ = *s++)); return r; }

void strlcpy_(char *d, const char *s, size_t n)
{
	if (!n) return;
	while (--n && *s) *d++ = *s++;
	*d = 0;
}

void strlcat_(char *d, const char *s, size_t n)
{
	size_t l = strlen(d);
	if (l < n) strlcpy_(d + l, s, n - l);
}

uint8_t scratch[4096];
uint8_t scratch_names;           // 1 while the menu's file list keeps its names in scratch

void delay_ms(uint32_t ms)
{
	uint32_t t = millis();
	while (millis() - t < ms) ;
}

// ------------------------------------------------------------ formatted output
static void out_num(void (*put)(char, void *), void *ctx, uint32_t v, int base, int width, char pad, int neg)
{
	char buf[12]; int n = 0;
	do { int d = v % base; buf[n++] = d < 10 ? '0' + d : 'A' + d - 10; v /= base; } while (v);
	if (neg) buf[n++] = '-';
	while (n < width) buf[n++] = pad;
	while (n) put(buf[--n], ctx);
}

static void vformat(void (*put)(char, void *), void *ctx, const char *fmt, va_list ap)
{
	for (; *fmt; fmt++) {
		if (*fmt != '%') { put(*fmt, ctx); continue; }
		fmt++;
		char pad = ' '; int width = 0, left = 0;
		if (*fmt == '-') { left = 1; fmt++; }
		if (*fmt == '0') { pad = '0'; fmt++; }
		while (*fmt >= '0' && *fmt <= '9') width = width * 10 + (*fmt++ - '0');
		if (*fmt == 'l') fmt++;
		switch (*fmt) {
		case 'd': { int v = va_arg(ap, int); out_num(put, ctx, v < 0 ? -v : v, 10, width, pad, v < 0); break; }
		case 'u': out_num(put, ctx, va_arg(ap, unsigned), 10, width, pad, 0); break;
		case 'x': case 'X': out_num(put, ctx, va_arg(ap, unsigned), 16, width, pad, 0); break;
		case 'c': put((char)va_arg(ap, int), ctx); break;
		case 's': { const char *s = va_arg(ap, const char *); int l = 0;
			if (!s) s = "(null)";
			for (const char *p = s; *p; p++) l++;
			if (!left) for (; l < width; l++) put(' ', ctx);
			while (*s) put(*s++, ctx);
			if (left) for (; l < width; l++) put(' ', ctx);
			break; }
		case '%': put('%', ctx); break;
		default: put('?', ctx); break;
		}
	}
}

static void uart_put(char c, void *ctx)
{
	(void)ctx;
	if (c == '\n') uart_put('\r', 0);
	while (UART & 1) ;
	UART = (uint8_t)c;
}

void printf_(const char *fmt, ...)
{
	va_list ap; va_start(ap, fmt);
	vformat(uart_put, 0, fmt, ap);
	va_end(ap);
}

struct sbuf { char *p; size_t left; };
static void buf_put(char c, void *ctx)
{
	struct sbuf *b = ctx;
	if (b->left > 1) { *b->p++ = c; b->left--; }
}

void snprintf_(char *dst, size_t n, const char *fmt, ...)
{
	struct sbuf b = { dst, n };
	va_list ap; va_start(ap, fmt);
	vformat(buf_put, &b, fmt, ap);
	va_end(ap);
	if (n) *b.p = 0;
}

// 64-bit left shift for code built with -Oz (the compiler calls this there)
uint64_t __ashldi3(uint64_t a, int b)
{
	uint32_t lo = (uint32_t)a, hi = (uint32_t)(a >> 32);
	if (b & 32) { hi = lo << (b & 31); lo = 0; }
	else if (b) { hi = (hi << b) | (lo >> (32 - b)); lo <<= b; }
	return ((uint64_t)hi << 32) | lo;
}

// 32-bit divide and remainder: the control CPU has no divide instructions
// (its divider was left out to make room), so the compiler calls these.
static uint32_t udivmod32(uint32_t n, uint32_t d, uint32_t *rem)
{
	uint32_t q = 0, bit = 1;
	if (!d) { if (rem) *rem = n; return 0xFFFFFFFFu; }
	while (d < n && !(d & 0x80000000u)) { d <<= 1; bit <<= 1; }
	while (bit) {
		if (n >= d) { n -= d; q |= bit; }
		d >>= 1; bit >>= 1;
	}
	if (rem) *rem = n;
	return q;
}
uint32_t __udivsi3(uint32_t n, uint32_t d) { return udivmod32(n, d, 0); }
uint32_t __umodsi3(uint32_t n, uint32_t d) { uint32_t r; udivmod32(n, d, &r); return r; }
int32_t __divsi3(int32_t n, int32_t d)
{
	uint32_t q = udivmod32(n < 0 ? 0u - (uint32_t)n : (uint32_t)n, d < 0 ? 0u - (uint32_t)d : (uint32_t)d, 0);
	return (int32_t)(((n < 0) != (d < 0)) ? 0u - q : q);
}
int32_t __modsi3(int32_t n, int32_t d)
{
	uint32_t r;
	udivmod32(n < 0 ? 0u - (uint32_t)n : (uint32_t)n, d < 0 ? 0u - (uint32_t)d : (uint32_t)d, &r);
	return (int32_t)(n < 0 ? 0u - r : r);
}

// 64-bit divide and remainder for FatFs's exFAT code (file offsets and sizes
// are 64-bit there).  Nearly every call fits in 32 bits and takes the short way.
uint64_t __udivdi3(uint64_t n, uint64_t d)
{
	if (!(n >> 32) && !(d >> 32)) return (uint32_t)n / (uint32_t)d;
	uint64_t q = 0, r = 0;
	for (int i = 63; i >= 0; i--) {
		r = (r << 1) | ((n >> i) & 1);
		if (r >= d) { r -= d; q |= 1ull << i; }
	}
	return q;
}
uint64_t __umoddi3(uint64_t n, uint64_t d) { return n - __udivdi3(n, d) * d; }
