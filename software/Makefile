# =============================================================================
# Makefile for hps_eth_bridge.c
#
# Option A — compile directly on HPS Linux (native gcc):
#   make
#
# Option B — cross-compile on Windows/Linux PC:
#   make CROSS=arm-linux-gnueabihf-
#   Then copy hps_eth_bridge to the DE1-SoC via SCP or SD card.
#
# Transfer to DE1-SoC:
#   scp hps_eth_bridge root@<DE1-SoC-IP>:/home/root/
# =============================================================================

CROSS   ?=
CC       = $(CROSS)gcc
CFLAGS   = -O2 -Wall -Wextra
TARGET   = hps_eth_bridge
SRC      = hps_eth_bridge.c

.PHONY: all clean

all: $(TARGET)

$(TARGET): $(SRC)
	$(CC) $(CFLAGS) -o $@ $<
	@echo "Built: $@"

clean:
	rm -f $(TARGET)
