# AmigaNext control CPU firmware (RV32I with multiply, no divide, PicoRV32)
# Needs clang + ld.lld (any recent LLVM) or set CC/LD to a riscv32 GCC.
CC      := clang
LD      := ld.lld
OBJCOPY := llvm-objcopy
TARGET  := --target=riscv32-unknown-elf -march=rv32ic_zmmul -mabi=ilp32
CFLAGS  := $(TARGET) -Os -ffreestanding -fno-common -fno-strict-aliasing -ffunction-sections -fdata-sections \
           $(EXTRA) -Wall -Wno-unused-function -Wno-initializer-overrides -Wno-empty-body -I. -Ifatfs -Iinclude
SRCS    := main.c lib.c sd.c fdd.c osd.c input.c ide.c cdimg.c cd32.c fatfs/ff.c fatfs/ffunicode.c
B       ?= build
OBJS    := $(patsubst %.c,$(B)/%.o,$(SRCS)) $(B)/start.o
# the menu and input code are built for size: the control CPU's RAM is nearly full
$(B)/main.o $(B)/input.o: CFLAGS := $(subst -Os,-Oz,$(CFLAGS))

all: $(B)/fw.hex

$(B)/%.o: %.c $(wildcard *.h fatfs/*.h)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@

$(B)/start.o: start.S
	@mkdir -p $(B)
	$(CC) $(TARGET) -c $< -o $@

$(B)/fw.elf: $(OBJS) link.ld
	$(LD) -T link.ld --gc-sections -o $@ $(OBJS)

$(B)/fw.bin: $(B)/fw.elf
	$(OBJCOPY) -O binary $< $@

# one 32-bit little-endian word per line for $readmemh, padded to 128 KB
$(B)/fw.hex: $(B)/fw.bin
	python3 tools/bin2hex.py $< $@ 32768
	@echo "firmware: $$(stat -c %s $<) bytes of 131072"

clean:
	rm -rf build build_sim
