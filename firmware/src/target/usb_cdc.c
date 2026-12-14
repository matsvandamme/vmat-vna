#include "usb_cdc.h"

#include <libopencm3/cm3/nvic.h>
#include <libopencm3/stm32/gpio.h>
#include <libopencm3/stm32/rcc.h>
#include <libopencm3/stm32/st_usbfs.h>
#include <libopencm3/usb/cdc.h>
#include <libopencm3/usb/usbd.h>

#ifdef NANOVNA_H_BOARD
/* The NanoVNA-H (docs/h-firmware.md): an STM32F072, whose USB block has its own D+ pull-up and
 * one interrupt, and its chip's unique ID as the serial number. */
#include "../h/target/board_h.h"
#define USB_DRIVER st_usbfs_v2_usb_driver
#define USB_IRQ NVIC_USB_IRQ
#define TX_BYTES 1024
#define RX_BYTES 256
/* The Cortex-M0 faults on an unaligned word access: the buffers libopencm3 is handed on words. */
#define USB_ALIGNED __attribute__((aligned(4)))
#else
#include "board.h"
#define USB_DRIVER st_usbfs_v1_usb_driver
#define USB_IRQ NVIC_USB_LP_CAN_RX0_IRQ
#define TX_BYTES 2048
#define RX_BYTES 512
#define USB_ALIGNED
#endif
#include "../common/out.h"

#define EP_DATA_OUT 0x01
#define EP_DATA_IN 0x81
#define EP_COMM 0x82
#define PACKET 64

static usbd_device *dev;
static volatile bool configured;

static const struct usb_device_descriptor device = {
    .bLength = USB_DT_DEVICE_SIZE,
    .bDescriptorType = USB_DT_DEVICE,
    .bcdUSB = 0x0200,
    .bDeviceClass = USB_CLASS_CDC,
    .bDeviceSubClass = 0,
    .bDeviceProtocol = 0,
    .bMaxPacketSize0 = 64,
    .idVendor = 0x0483,
    .idProduct = 0x5740,
    .bcdDevice = 0x0200,
    .iManufacturer = 1,
    .iProduct = 2,
    .iSerialNumber = 3,
    .bNumConfigurations = 1,
};

static const struct usb_endpoint_descriptor comm_endpoint[] = {{
    .bLength = USB_DT_ENDPOINT_SIZE,
    .bDescriptorType = USB_DT_ENDPOINT,
    .bEndpointAddress = EP_COMM,
    .bmAttributes = USB_ENDPOINT_ATTR_INTERRUPT,
    .wMaxPacketSize = 8,
    .bInterval = 16,
}};

static const struct usb_endpoint_descriptor data_endpoints[] = {
    {
        .bLength = USB_DT_ENDPOINT_SIZE,
        .bDescriptorType = USB_DT_ENDPOINT,
        .bEndpointAddress = EP_DATA_OUT,
        .bmAttributes = USB_ENDPOINT_ATTR_BULK,
        .wMaxPacketSize = PACKET,
        .bInterval = 0,
    },
    {
        .bLength = USB_DT_ENDPOINT_SIZE,
        .bDescriptorType = USB_DT_ENDPOINT,
        .bEndpointAddress = EP_DATA_IN,
        .bmAttributes = USB_ENDPOINT_ATTR_BULK,
        .wMaxPacketSize = PACKET,
        .bInterval = 0,
    },
};

static const struct {
    struct usb_cdc_header_descriptor header;
    struct usb_cdc_call_management_descriptor call_mgmt;
    struct usb_cdc_acm_descriptor acm;
    struct usb_cdc_union_descriptor cdc_union;
} __attribute__((packed)) cdc_functional = {
    .header = {.bFunctionLength = sizeof(struct usb_cdc_header_descriptor),
               .bDescriptorType = CS_INTERFACE,
               .bDescriptorSubtype = USB_CDC_TYPE_HEADER,
               .bcdCDC = 0x0110},
    .call_mgmt = {.bFunctionLength = sizeof(struct usb_cdc_call_management_descriptor),
                  .bDescriptorType = CS_INTERFACE,
                  .bDescriptorSubtype = USB_CDC_TYPE_CALL_MANAGEMENT,
                  .bmCapabilities = 0,
                  .bDataInterface = 1},
    .acm = {.bFunctionLength = sizeof(struct usb_cdc_acm_descriptor),
            .bDescriptorType = CS_INTERFACE,
            .bDescriptorSubtype = USB_CDC_TYPE_ACM,
            .bmCapabilities = 2},
    .cdc_union = {.bFunctionLength = sizeof(struct usb_cdc_union_descriptor),
                  .bDescriptorType = CS_INTERFACE,
                  .bDescriptorSubtype = USB_CDC_TYPE_UNION,
                  .bControlInterface = 0,
                  .bSubordinateInterface0 = 1},
};

static const struct usb_interface_descriptor comm_interface[] = {{
    .bLength = USB_DT_INTERFACE_SIZE,
    .bDescriptorType = USB_DT_INTERFACE,
    .bInterfaceNumber = 0,
    .bAlternateSetting = 0,
    .bNumEndpoints = 1,
    .bInterfaceClass = USB_CLASS_CDC,
    .bInterfaceSubClass = USB_CDC_SUBCLASS_ACM,
    .bInterfaceProtocol = USB_CDC_PROTOCOL_AT,
    .iInterface = 0,
    .endpoint = comm_endpoint,
    .extra = &cdc_functional,
    .extralen = sizeof(cdc_functional),
}};

static const struct usb_interface_descriptor data_interface[] = {{
    .bLength = USB_DT_INTERFACE_SIZE,
    .bDescriptorType = USB_DT_INTERFACE,
    .bInterfaceNumber = 1,
    .bAlternateSetting = 0,
    .bNumEndpoints = 2,
    .bInterfaceClass = USB_CLASS_DATA,
    .bInterfaceSubClass = 0,
    .bInterfaceProtocol = 0,
    .iInterface = 0,
    .endpoint = data_endpoints,
}};

static const struct usb_interface interfaces[] = {
    {.num_altsetting = 1, .altsetting = comm_interface},
    {.num_altsetting = 1, .altsetting = data_interface},
};

static const struct usb_config_descriptor config = {
    .bLength = USB_DT_CONFIGURATION_SIZE,
    .bDescriptorType = USB_DT_CONFIGURATION,
    .wTotalLength = 0,
    .bNumInterfaces = 2,
    .bConfigurationValue = 1,
    .iConfiguration = 0,
    .bmAttributes = 0xC0,  /* self-powered */
    .bMaxPower = 50,       /* 100 mA */
    .interface = interfaces,
};

#ifdef NANOVNA_H_BOARD
static char serial[25];
static const char *const strings[] = {USB_VENDOR, USB_PRODUCT, serial};
#else
static const char *const strings[] = {USB_VENDOR, USB_PRODUCT, USB_SERIAL};
#endif

static uint8_t control_buffer[128] USB_ALIGNED;

/* Received bytes, written by the USB interrupt and read by the main loop. */
static volatile uint8_t rx[RX_BYTES] USB_ALIGNED;
static volatile uint16_t rx_head, rx_tail;
/* Bytes for the host, written by the main loop and sent by the interrupt. */
static volatile uint8_t tx[TX_BYTES] USB_ALIGNED;
static volatile uint16_t tx_head, tx_tail;
static volatile bool tx_busy;
/* The last packet sent was a full one: the host's read isn't over until a shorter packet comes. */
static volatile bool tx_full;

static enum usbd_request_return_codes control(usbd_device *d, struct usb_setup_data *req, uint8_t **buf, uint16_t *len,
                                              usbd_control_complete_callback *complete)
{
    (void)d;
    (void)complete;
    (void)buf;
    switch (req->bRequest) {
    case USB_CDC_REQ_SET_CONTROL_LINE_STATE:
        return USBD_REQ_HANDLED;
    case USB_CDC_REQ_SET_LINE_CODING:
        /* The baud rate means nothing to a USB serial port: accepted and ignored. */
        return *len < sizeof(struct usb_cdc_line_coding) ? USBD_REQ_NOTSUPP : USBD_REQ_HANDLED;
    default:
        return USBD_REQ_NOTSUPP;
    }
}

/* Sends the next packet from the queue if the endpoint is free. Interrupt context, or with the
 * USB interrupt masked. */
static void kick(void)
{
    if (tx_busy || !configured) return;
    uint8_t packet[PACKET];
    if (tx_head == tx_tail) {
        /* Nothing more to send after a full packet: an empty one ends the host's read. Without
         * it macOS held a reply that ended on a packet boundary until the next byte came
         * (`info` after a power-on: 290 bytes, sent as 64 + 34 + 3 x 64; 2026-12-13). */
        if (tx_full) {
            usbd_ep_write_packet(dev, EP_DATA_IN, NULL, 0);
            tx_full = false;
            tx_busy = true;
        }
        return;
    }
    uint16_t n = 0, t = tx_tail;
    while (n < PACKET && t != tx_head) {
        packet[n++] = tx[t];
        t = (uint16_t)((t + 1) % sizeof tx);
    }
    if (usbd_ep_write_packet(dev, EP_DATA_IN, packet, n) == n) {
        tx_tail = t;
        tx_full = n == PACKET;
        tx_busy = true;
    }
}

static void data_in(usbd_device *d, uint8_t ep)
{
    (void)d;
    (void)ep;
    tx_busy = false;
    kick();
}

static void data_out(usbd_device *d, uint8_t ep)
{
    (void)ep;
    uint8_t packet[PACKET];
    uint16_t n = usbd_ep_read_packet(d, EP_DATA_OUT, packet, sizeof packet);
    /* libopencm3 returns 0 without clearing CTR_RX when the endpoint still reads VALID: ST's USB
     * block can't be in that state then, a clone's might, and the interrupt would fire forever. */
    if (n == 0) USB_CLR_EP_RX_CTR(EP_DATA_OUT & 0x7F);
    for (uint16_t i = 0; i < n; i++) {
        uint16_t next = (uint16_t)((rx_head + 1) % sizeof rx);
        if (next == rx_tail) break;  /* full: the rest is dropped */
        rx[rx_head] = packet[i];
        rx_head = next;
    }
}

static void set_config(usbd_device *d, uint16_t value)
{
    (void)value;
    usbd_ep_setup(d, EP_DATA_OUT, USB_ENDPOINT_ATTR_BULK, PACKET, data_out);
    usbd_ep_setup(d, EP_DATA_IN, USB_ENDPOINT_ATTR_BULK, PACKET, data_in);
    usbd_ep_setup(d, EP_COMM, USB_ENDPOINT_ATTR_INTERRUPT, 16, NULL);
    usbd_register_control_callback(d, USB_REQ_TYPE_CLASS | USB_REQ_TYPE_INTERFACE,
                                   USB_REQ_TYPE_TYPE | USB_REQ_TYPE_RECIPIENT, control);
    tx_busy = false;
    tx_full = false;
    configured = true;
}

/* A bus reset: the host configures the device again before data flows. */
static void on_reset(void)
{
    configured = false;
    tx_busy = false;
    tx_full = false;
    tx_head = tx_tail = 0;
}

/* What the USB interrupt has had to put right, for `info`: receptions the USB block left VALID,
 * and interrupt storms broken; the registers when the last storm was. */
static volatile uint32_t left_valid, storms, storm_regs[5];
/* The interrupt's entries since the main loop last came by (usb_cdc_getc, _take, _write). */
static volatile uint32_t entries;

static void usb_interrupt(void)
{
    /* ST's USB block puts an endpoint to NAK when a packet arrives; libopencm3 counts on that, and
     * reads nothing (leaving the reception flagged, so the interrupt comes back for ever) when it
     * still says VALID. The F V2's chip (Artery's AT32F403A, by its ID) can leave it VALID:
     * three stalls of 0.5.9 overnight on 2026-12-13/14 were the processor in this interrupt, its
     * main loop never running. So it is put to NAK here first, as ST's would be. */
    uint16_t istr = *USB_ISTR_REG;
    if ((istr & USB_ISTR_CTR) && (istr & USB_ISTR_DIR)) {
        uint8_t ep = istr & USB_ISTR_EP_ID;
        uint16_t r = *USB_EP_REG(ep);
        if ((r & USB_EP_RX_CTR) && (r & USB_EP_RX_STAT) == USB_EP_RX_STAT_VALID) {
            USB_SET_EP_RX_STAT(ep, USB_EP_RX_STAT_NAK);
            left_valid++;
        }
    }
    usbd_poll(dev);
    /* Still coming back with the main loop not running once in 20000 entries (a few
     * milliseconds): whatever is flagged is dropped, rather than the watchdog restarting it. */
    if (++entries > 20000) {
        storm_regs[0] = *USB_ISTR_REG;
        for (int ep = 0; ep < 3; ep++) storm_regs[1 + ep] = *USB_EP_REG(ep);
        storm_regs[4] = *USB_CNTR_REG;
        for (int ep = 0; ep < 3; ep++) {
            USB_CLR_EP_RX_CTR(ep);
            USB_CLR_EP_TX_CTR(ep);
        }
        storms++;
        entries = 0;
    }
}

/* The F V2's USB interrupt, and the H's (ST's own block, where the first part never acts). */
#ifdef NANOVNA_H_BOARD
void usb_isr(void) { usb_interrupt(); }
#else
void usb_lp_can_rx0_isr(void) { usb_interrupt(); }
#endif

void usb_cdc_registers(uint32_t r[5])
{
    r[0] = *USB_ISTR_REG;
    for (int ep = 0; ep < 3; ep++) r[1 + ep] = *USB_EP_REG(ep);
    r[4] = *USB_CNTR_REG;
}

static size_t put(char *out, size_t at, size_t n, const char *s)
{
    while (*s && at + 1 < n) out[at++] = *s++;
    out[at] = 0;
    return at;
}

static size_t put_u32(char *out, size_t at, size_t n, uint32_t v)
{
    char b[12];
    b[fmt_u32(b, v)] = 0;
    return put(out, at, n, b);
}

static size_t put_hex(char *out, size_t at, size_t n, uint32_t v)
{
    char b[8];
    b[fmt_hex(b, v, 4)] = 0;
    return put(out, at, n, b);
}

void usb_cdc_report(char *out, size_t n)
{
    size_t at = put_u32(out, 0, n, left_valid);
    at = put(out, at, n, " receptions left VALID, ");
    at = put_u32(out, at, n, storms);
    at = put(out, at, n, " interrupt storms");
    if (!storms) return;
    static const char *const names[5] = {" (istr ", " ep0 ", " ep1 ", " ep2 ", " cntr "};
    for (int i = 0; i < 5; i++) {
        at = put(out, at, n, names[i]);
        at = put_hex(out, at, n, storm_regs[i]);
    }
    put(out, at, n, ")");
}

void usb_cdc_init(void)
{
#ifdef NANOVNA_H_BOARD
    /* The pull-up on D+ is the USB block's own: libopencm3 switches it on in usbd_init. */
    board_uid(serial);
#else
    /* PC10 switches the pull-up on D+. Low for a moment first, so the host sees a fresh device. */
    gpio_clear(GPIOC, GPIO10);
    gpio_set_mode(GPIOC, GPIO_MODE_OUTPUT_50_MHZ, GPIO_CNF_OUTPUT_PUSHPULL, GPIO10);
    delay_ms(100);
#endif
    rcc_periph_clock_enable(RCC_USB);
    dev = usbd_init(&USB_DRIVER, &device, &config, strings, 3, control_buffer, sizeof control_buffer);
    usbd_register_set_config_callback(dev, set_config);
    usbd_register_reset_callback(dev, on_reset);
    /* Suspend and wake-up go unused: their interrupts off, one less way for it to keep firing. */
    *USB_CNTR_REG &= (uint16_t)~(USB_CNTR_SUSPM | USB_CNTR_WKUPM);
    nvic_set_priority(USB_IRQ, 0x40);
    nvic_enable_irq(USB_IRQ);
#ifndef NANOVNA_H_BOARD
    gpio_set(GPIOC, GPIO10);  /* as the stock firmware: high, then the host enumerates */
#endif
}

bool usb_cdc_configured(void) { return configured; }

int usb_cdc_getc(void)
{
    entries = 0;  /* the main loop came by */
    if (rx_head == rx_tail) return -1;
    watchdog_feed();  /* the host is sending: an update's pieces, however long they take */
    uint8_t c = rx[rx_tail];
    rx_tail = (uint16_t)((rx_tail + 1) % sizeof rx);
    return c;
}

bool usb_cdc_take(char c)
{
    entries = 0;
    if (rx_head == rx_tail || rx[rx_tail] != (uint8_t)c) return false;
    rx_tail = (uint16_t)((rx_tail + 1) % sizeof rx);
    return true;
}

void usb_cdc_write(const char *s, size_t n)
{
    entries = 0;
    watchdog_feed();  /* output going out: a capture or a drive read, however long it runs */
    uint32_t waited_from = millis();
    while (n) {
        uint16_t next = (uint16_t)((tx_head + 1) % sizeof tx);
        if (next == tx_tail) {
            nvic_disable_irq(USB_IRQ);
            kick();
            nvic_enable_irq(USB_IRQ);
            if (!configured || millis() - waited_from > 200) return;  /* nobody is reading */
            continue;
        }
        tx[tx_head] = (uint8_t)*s++;
        tx_head = next;
        n--;
        waited_from = millis();
    }
    nvic_disable_irq(USB_IRQ);
    kick();
    nvic_enable_irq(USB_IRQ);
}
