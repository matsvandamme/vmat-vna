/* A USB serial port (CDC ACM) with the stock firmware's identity (docs/firmware-hardware.md,
 * section 7), so the existing software finds the analyser. */
#ifndef USB_CDC_H
#define USB_CDC_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The strings it gives. The vendor string is what the Mac software looks for; publishing a
 * firmware that names itself SYSJOINT is a choice to make deliberately (see firmware/README.md). */
#ifndef USB_VENDOR
#define USB_VENDOR "SYSJOINT"
#endif
#ifndef USB_PRODUCT
#define USB_PRODUCT "NanoVnaPro Virtual ComPort"
#endif
#ifndef USB_SERIAL
#define USB_SERIAL "00000000001A"
#endif

void usb_cdc_init(void);
bool usb_cdc_configured(void);
/* A received byte, or -1 when there is none. */
int usb_cdc_getc(void);
/* Takes the next received byte if it is c: true when it was. */
bool usb_cdc_take(char c);
/* Queues bytes for the host. Waits while the queue is full; gives up on bytes the host hasn't
 * taken within 200 ms (nobody listening). */
void usb_cdc_write(const char *s, size_t n);
/* What the USB interrupt has put right (receptions left VALID, storms broken), as text. */
void usb_cdc_report(char *out, size_t n);
/* ISTR, EP0R to EP2R and CNTR, now. */
void usb_cdc_registers(uint32_t r[5]);

#endif
