# Moonshine — standalone x86_64 BIOS bootloader
#
# This repository is intentionally self-contained: it builds its own stages
# and ships its own image builder. Kernel projects consume its outputs.

# Target is x86_64. On x86_64 hosts use the native toolchain; on other hosts
# default to the x86_64 cross-toolchain (for example gcc-x86-64-linux-gnu /
# binutils-x86-64-linux-gnu on Debian/Ubuntu). Override CROSS_COMPILE as needed.
HOST_ARCH := $(shell uname -m)
ifneq ($(filter x86_64 amd64,$(HOST_ARCH)),)
CROSS_COMPILE ?=
else
CROSS_COMPILE ?= x86_64-linux-gnu-
endif

AS       := $(CROSS_COMPILE)as
LD       := $(CROSS_COMPILE)ld
PYTHON   ?= python3
BUILD    ?= build

ASFLAGS  := --64
LDFLAGS  := -m elf_x86_64

STAGE1   := $(BUILD)/stage1.bin
STAGE2   := $(BUILD)/stage2.bin

.PHONY: all stage1 stage2 test check clean

all: $(STAGE1) $(STAGE2)

stage1: $(STAGE1)
stage2: $(STAGE2)

$(BUILD):
	@mkdir -p $@

$(BUILD)/stage1.o: stage1.S | $(BUILD)
	$(AS) $(ASFLAGS) -o $@ $<

$(BUILD)/stage2.o: stage2.S | $(BUILD)
	$(AS) $(ASFLAGS) -o $@ $<

$(STAGE1): $(BUILD)/stage1.o stage1.ld
	$(LD) $(LDFLAGS) -T stage1.ld -o $@ $(BUILD)/stage1.o

$(STAGE2): $(BUILD)/stage2.o stage2.ld
	$(LD) $(LDFLAGS) -T stage2.ld -o $@ $(BUILD)/stage2.o

test: all
	$(PYTHON) tests/test_build.py $(STAGE1) $(STAGE2)

check: test

clean:
	rm -rf $(BUILD)
