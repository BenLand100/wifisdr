# ==============================================================================
# WiFiSDR ESP32-S3 Bare-Metal Firmware Makefile
# ==============================================================================

CROSS   ?= xtensa-esp32s3-elf-
CC      := $(CROSS)gcc
AS      := $(CROSS)as
LD      := $(CROSS)gcc
OBJCOPY := $(CROSS)objcopy
OBJDUMP := $(CROSS)objdump
ESPTOOL ?= esptool.py

BUILD_DIR ?= build
SRC_DIR   := src
INC_DIR   := include

SRCS_C  := $(SRC_DIR)/main.c \
           $(SRC_DIR)/radio.c \
           $(SRC_DIR)/capture.c \
           $(SRC_DIR)/clock_out.c

SRCS_S  := $(SRC_DIR)/transmit.S

OBJS    := $(patsubst $(SRC_DIR)/%.c,$(BUILD_DIR)/%.o,$(SRCS_C)) \
           $(patsubst $(SRC_DIR)/%.S,$(BUILD_DIR)/%.o,$(SRCS_S))

TARGET_ELF := $(BUILD_DIR)/wifisdr_esp32.elf
TARGET_BIN := $(BUILD_DIR)/wifisdr_esp32.bin

CFLAGS  := -Os -g3 -Wall -Wextra \
           -mlongcalls -ffunction-sections -fdata-sections \
           -I$(INC_DIR) \
           -DESP32S3

LDFLAGS := -nostdlib \
           -T memory.ld \
           -Wl,--gc-sections \
           -Wl,-Map=$(BUILD_DIR)/wifisdr_esp32.map

all: $(TARGET_BIN)

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

$(BUILD_DIR)/%.o: $(SRC_DIR)/%.c | $(BUILD_DIR)
	$(CC) $(CFLAGS) -c $< -o $@

$(BUILD_DIR)/%.o: $(SRC_DIR)/%.S | $(BUILD_DIR)
	$(CC) $(CFLAGS) -c $< -o $@

$(TARGET_ELF): $(OBJS) memory.ld
	$(LD) $(OBJS) $(LDFLAGS) -o $@
	$(OBJDUMP) -d $@ > $(BUILD_DIR)/wifisdr_esp32.asm

$(TARGET_BIN): $(TARGET_ELF)
	$(OBJCOPY) -O binary $< $@
	@echo "Built WiFiSDR ESP32-S3 Firmware: $@"

clean:
	rm -rf $(BUILD_DIR)

flash: $(TARGET_BIN)
	$(ESPTOOL) --chip esp32s3 write_flash 0x0 $(TARGET_BIN)

.PHONY: all clean flash
