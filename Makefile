# Moonshine — standalone x86_64 BIOS bootloader
#
# This repository is intentionally self-contained: it builds its own stages
# and ships its own image builder. Kernel projects consume its outputs.

AS       ?= as
LD       ?= ld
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
