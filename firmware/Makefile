# Builds the open firmware for the NanoVNA-F V2, and for the NanoVNA-H.
#
#   make            the images: build/firmware/image1/update.bin, image2/ to image5/, checked, and
#                   the H's: build/firmware/h-image1/firmware.bin to h-image5/ (docs/h-firmware.md)
#   make test       the host tests (firmware/test.sh)
#   make clean
#
# The ARM toolchain is taken from ~/Applications/arm-gnu-toolchain if it is there, otherwise from
# PATH. libopencm3 is fetched at a pinned commit by tools/fetch-libopencm3.sh.

TOOLCHAIN_BIN ?= $(firstword $(wildcard $(HOME)/Applications/arm-gnu-toolchain/arm-gnu-toolchain-*/bin))
ifneq ($(TOOLCHAIN_BIN),)
PREFIX := $(TOOLCHAIN_BIN)/arm-none-eabi-
else
PREFIX := arm-none-eabi-
endif
CC := $(PREFIX)gcc
OBJCOPY := $(PREFIX)objcopy
SIZE := $(PREFIX)size
NM := $(PREFIX)nm

OPENCM3 := third_party/libopencm3

# The build date the images carry (info, __DATE__) is the last commit's, so the same sources give
# the same bytes and the same sha256.
export SOURCE_DATE_EPOCH ?= $(shell git log -1 --format=%ct 2>/dev/null || echo 0)
OUT := ../build/firmware

# USB identity: the stock strings by default, so VMAT VNA and vna.py find the analyser.
USB_VENDOR ?= SYSJOINT

ARCH := -mcpu=cortex-m3 -mthumb -msoft-float
CFLAGS := $(ARCH) -Os -g -std=c11 -Wall -Wextra -Wshadow -Wno-unused-parameter -ffunction-sections -fdata-sections \
	-fno-common -D_DEFAULT_SOURCE -DSTM32F1 -I$(OPENCM3)/include -DUSB_VENDOR='"$(USB_VENDOR)"'
LDFLAGS = $(ARCH) -nostartfiles --specs=nano.specs -Wl,--gc-sections -Tld/nanovna-f-v2.ld \
	-L$(OPENCM3)/lib -L$(OPENCM3)/lib/stm32/f1 -Wl,-Map,$(OUT)/image$*.map
LIBS := -lopencm3_stm32f1 -lm

COMMON := src/common/out.c src/common/shell.c src/common/commands.c src/common/font8x8.c src/common/detector.c \
	src/common/adf4350.c src/common/si5351.c src/common/calibration.c src/common/sweep.c
TARGET := src/target/board.c src/target/lcd.c src/target/usb_cdc.c src/target/engine_board.c src/target/main.c src/target/syscalls.c
SOURCES_1 := $(COMMON) $(TARGET)
SOURCES_2 := $(COMMON) $(TARGET) src/target/receiver.c
SOURCES_3 := $(SOURCES_2)
# Image 4 adds storage: the one flash writer (src/target/flash.c) and the slot format.
SOURCES_4 := $(SOURCES_3) src/target/flash.c src/common/storage.c
# Image 5 adds the sweep screen.
SOURCES_5 := $(SOURCES_4) src/common/plot.c src/common/ui.c src/common/drive.c src/common/files.c src/target/touch.c src/target/spiflash.c
HEADERS := $(wildcard src/common/*.h src/target/*.h)

.PHONY: all h test clean
# Keep the ELF files (with their symbols) next to the images.
.SECONDARY:
all: $(OUT)/image1/update.bin $(OUT)/image2/update.bin $(OUT)/image3/update.bin $(OUT)/image4/update.bin $(OUT)/image5/update.bin h
h: $(OUT)/h-image1/firmware.bin $(OUT)/h-image2/firmware.bin $(OUT)/h-image3/firmware.bin $(OUT)/h-image4/firmware.bin \
	$(OUT)/h-image5/firmware.bin

$(OPENCM3)/lib/libopencm3_stm32f1.a:
	PREFIX=$(PREFIX) TOOLCHAIN_BIN=$(TOOLCHAIN_BIN) tools/fetch-libopencm3.sh

$(OUT)/image%/firmware.elf: $(OPENCM3)/lib/libopencm3_stm32f1.a $(HEADERS) ld/nanovna-f-v2.ld Makefile $(SOURCES_5)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -DIMAGE=$* $(LDFLAGS) -o $@ $(SOURCES_$*) $(LIBS)

$(OUT)/image%/update.bin: $(OUT)/image%/firmware.elf tools/check_image.py
	$(OBJCOPY) -O binary $< $@
	@python3 tools/check_image.py $@ $< $(NM) || (rm -f $@; exit 1)
	@$(SIZE) $<
	@cd $(dir $@) && shasum -a 256 update.bin > update.bin.sha256 && cat update.bin.sha256

# The NanoVNA-H: an STM32F072 (Cortex-M0), its image at the start of the flash for ST's DFU loader.
# Its USB names say what it is: not SYSJOINT's, and "NanoVNA" in the product for the software.
H_ARCH := -mcpu=cortex-m0 -mthumb -msoft-float
H_CFLAGS := $(H_ARCH) -Os -g -std=c11 -Wall -Wextra -Wshadow -Wno-unused-parameter -ffunction-sections -fdata-sections \
	-fno-common -D_DEFAULT_SOURCE -DSTM32F0 -DNANOVNA_H_BOARD -I$(OPENCM3)/include \
	-DUSB_VENDOR='"VMAT"' -DUSB_PRODUCT='"NanoVNA-H VMAT open firmware"'
H_LDFLAGS = $(H_ARCH) -nostartfiles --specs=nano.specs -Wl,--gc-sections -Tld/nanovna-h.ld \
	-L$(OPENCM3)/lib -L$(OPENCM3)/lib/stm32/f0 -Wl,-Map,$(OUT)/h-image$*.map
H_LIBS := -lopencm3_stm32f0 -lm
H_SOURCES := src/common/out.c src/common/shell.c src/common/calibration.c src/common/font8x8.c src/h/commands_h.c \
	src/h/dsp_h.c src/h/si5351_h.c src/h/screen_h.c src/h/target/board_h.c src/h/target/hw_h.c src/h/target/lcd_h.c \
	src/h/target/engine_h.c src/h/target/main_h.c src/target/usb_cdc.c src/target/syscalls.c src/h/slots_h.c \
	src/h/target/flash_h.c src/h/plot_h.c src/h/menu_h.c src/h/touch_h.c src/h/settings_h.c
H_HEADERS := $(wildcard src/h/*.h src/h/target/*.h) src/common/out.h src/common/shell.h src/common/calibration.h \
	src/common/font8x8.h src/target/usb_cdc.h

$(OPENCM3)/lib/libopencm3_stm32f0.a:
	PREFIX=$(PREFIX) TOOLCHAIN_BIN=$(TOOLCHAIN_BIN) tools/fetch-libopencm3.sh

$(OUT)/h-image%/firmware.elf: $(OPENCM3)/lib/libopencm3_stm32f0.a $(H_HEADERS) ld/nanovna-h.ld Makefile $(H_SOURCES)
	@mkdir -p $(dir $@)
	$(CC) $(H_CFLAGS) -DIMAGE=$* $(H_LDFLAGS) -o $@ $(H_SOURCES) $(H_LIBS)

$(OUT)/h-image%/firmware.bin: $(OUT)/h-image%/firmware.elf tools/check_image.py
	$(OBJCOPY) -O binary $< $@
	@python3 tools/check_image.py --board h $@ $< $(NM) || (rm -f $@; exit 1)
	@$(SIZE) $<
	@cd $(dir $@) && shasum -a 256 firmware.bin > firmware.bin.sha256 && cat firmware.bin.sha256

test:
	./test.sh

clean:
	rm -rf $(OUT)
