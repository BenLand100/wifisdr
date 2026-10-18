# ==============================================================================
# WiFiSDR Host Software & CLI Tools Makefile
# ==============================================================================

CC ?= gcc
ifeq ($(shell $(CC) -dumpmachine 2>/dev/null | grep -E 'arm|aarch'),)
    ARCH_FLAGS ?=
else
    ARCH_FLAGS ?= -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard
endif
CFLAGS ?= -O3 -Wall -Wextra -std=gnu11 -Ilib $(ARCH_FLAGS)
LDFLAGS ?= -pthread -lm

BIN_DIR = bin
LIB_DIR = lib
CLI_DIR = cli
SRV_DIR = server

LIB_OBJS = $(LIB_DIR)/wifisdr_ctrl.o $(LIB_DIR)/dma_ring.o
BINARIES = $(BIN_DIR)/wifisdr-ctl \
           $(BIN_DIR)/wifisdr-capture \
           $(BIN_DIR)/wifisdr-diag \
           $(BIN_DIR)/wifisdr-rf-test \
           $(BIN_DIR)/rtl_tcp_server \
           $(BIN_DIR)/esp32_uart_bridge

.PHONY: all clean dirs

all: dirs $(BINARIES)

dirs:
	@mkdir -p $(BIN_DIR)

$(LIB_DIR)/%.o: $(LIB_DIR)/%.c $(LIB_DIR)/%.h $(LIB_DIR)/wifisdr_hw.h
	$(CC) $(CFLAGS) -c $< -o $@

$(BIN_DIR)/wifisdr-ctl: $(CLI_DIR)/wifisdr_ctl.c $(LIB_OBJS)
	$(CC) $(CFLAGS) $< $(LIB_OBJS) $(LDFLAGS) -o $@

$(BIN_DIR)/wifisdr-capture: $(CLI_DIR)/wifisdr_capture.c $(LIB_OBJS)
	$(CC) $(CFLAGS) $< $(LIB_OBJS) $(LDFLAGS) -o $@

$(BIN_DIR)/wifisdr-diag: $(CLI_DIR)/wifisdr_diag.c $(LIB_OBJS)
	$(CC) $(CFLAGS) $< $(LIB_OBJS) $(LDFLAGS) -o $@

$(BIN_DIR)/wifisdr-rf-test: $(CLI_DIR)/wifisdr_rf_test.c $(LIB_OBJS)
	$(CC) $(CFLAGS) $< $(LIB_OBJS) $(LDFLAGS) -o $@

$(BIN_DIR)/rtl_tcp_server: $(SRV_DIR)/rtl_tcp_server.c $(LIB_OBJS)
	$(CC) $(CFLAGS) $< $(LIB_OBJS) $(LDFLAGS) -o $@

$(BIN_DIR)/esp32_uart_bridge: $(SRV_DIR)/esp32_uart_bridge.c
	$(CC) $(CFLAGS) $< $(LDFLAGS) -o $@

clean:
	rm -rf $(BIN_DIR) $(LIB_DIR)/*.o
