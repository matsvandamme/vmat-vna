#include "out.h"

#include <string.h>

static out_fn sink;

void out_set(out_fn fn) { sink = fn; }

void out_write(const char *s, size_t n)
{
    if (sink && n) sink(s, n);
}

void out_str(const char *s) { out_write(s, strlen(s)); }
void out_char(char c) { out_write(&c, 1); }
void out_crlf(void) { out_write("\r\n", 2); }

void out_line(const char *s)
{
    out_str(s);
    out_crlf();
}

size_t fmt_u32(char *buf, uint32_t v)
{
    char tmp[10];
    size_t n = 0;
    do {
        tmp[n++] = (char)('0' + v % 10);
        v /= 10;
    } while (v);
    for (size_t i = 0; i < n; i++) buf[i] = tmp[n - 1 - i];
    return n;
}

size_t fmt_hex(char *buf, uint32_t v, int digits)
{
    static const char hex[] = "0123456789ABCDEF";
    for (int i = 0; i < digits; i++) buf[i] = hex[(v >> (4 * (digits - 1 - i))) & 0xF];
    return (size_t)digits;
}

size_t fmt_fixed(char *buf, double v, int decimals)
{
    size_t n = 0;
    if (v != v) {  /* not a number */
        memcpy(buf, "nan", 3);
        return 3;
    }
    uint32_t scale = 1;
    for (int i = 0; i < decimals; i++) scale *= 10;
    int negative = v < 0;
    double a = negative ? -v : v;
    if (a > 4.0e9 / scale) a = 4.0e9 / scale;  /* clamp what can't be printed */
    /* Rounded to the last decimal; a value that rounds to zero has no sign. */
    double scaled = a * scale + 0.5;
    uint32_t whole = (uint32_t)(scaled / scale);
    uint32_t frac = (uint32_t)(scaled - (double)whole * scale);
    if (frac >= scale) {
        whole += 1;
        frac -= scale;
    }
    if (negative && (whole || frac)) buf[n++] = '-';
    n += fmt_u32(buf + n, whole);
    if (decimals > 0) {
        buf[n++] = '.';
        char digits[10];
        size_t k = fmt_u32(digits, frac);
        for (size_t i = k; i < (size_t)decimals; i++) buf[n++] = '0';
        memcpy(buf + n, digits, k);
        n += k;
    }
    return n;
}

void out_u32(uint32_t v)
{
    char b[12];
    out_write(b, fmt_u32(b, v));
}

void out_i32(int32_t v)
{
    if (v < 0) {
        out_char('-');
        out_u32((uint32_t)(-(int64_t)v));
    } else {
        out_u32((uint32_t)v);
    }
}

void out_hex(uint32_t v, int digits)
{
    char b[8];
    out_write(b, fmt_hex(b, v, digits > 8 ? 8 : digits));
}

void out_fixed(double v, int decimals)
{
    char b[32];
    out_write(b, fmt_fixed(b, v, decimals));
}
