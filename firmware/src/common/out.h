/* Text output for the shell: numbers written without printf, so the image stays small and the
 * output is the same on the analyser and in the host tests. */
#ifndef OUT_H
#define OUT_H

#include <stddef.h>
#include <stdint.h>

/* Where output goes: the USB serial port on the analyser, a pseudo-terminal in the tests. */
typedef void (*out_fn)(const char *s, size_t n);

void out_set(out_fn fn);
void out_write(const char *s, size_t n);
void out_str(const char *s);
void out_char(char c);
void out_u32(uint32_t v);
void out_i32(int32_t v);
void out_hex(uint32_t v, int digits);
/* A fixed-point number with `decimals` digits after the point, rounded, "-0.000000" never
 * written as such. */
void out_fixed(double v, int decimals);
void out_line(const char *s);  /* s, then CR LF */
void out_crlf(void);

/* The same into a buffer, for the display: returns the number of characters written. */
size_t fmt_u32(char *buf, uint32_t v);
size_t fmt_hex(char *buf, uint32_t v, int digits);
size_t fmt_fixed(char *buf, double v, int decimals);

#endif
