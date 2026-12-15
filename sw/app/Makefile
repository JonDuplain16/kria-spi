# Bare-metal application (Cortex-A53, AArch64 EL3, standalone + lwIP 2.2).
#   make            -> ../../build/sw/app.elf
#   make clean
# Needs the BSP from sw/scripts/build_bsp.tcl (build.bat sw does both).

XIL     ?= C:/Xilinx/Vitis/2024.2
CROSS   := $(XIL)/gnu/aarch64/nt/aarch64-none/bin/aarch64-none-elf-
CC      := $(CROSS)gcc
SIZE    := $(CROSS)size
OUT     := ../../build/sw
BSP     := $(OUT)/bsp/psu_cortexa53_0

ARCH    := -mcpu=cortex-a53
CFLAGS  := $(ARCH) -O3 -g3 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Wno-missing-field-initializers \
           -ffunction-sections -fdata-sections -fno-strict-aliasing -fno-tree-loop-distribute-patterns \
           -DLWIP_ALLOW_MEM_FREE_FROM_OTHER_CONTEXT=1 -Isrc -I$(BSP)/include \
           -ffile-prefix-map=$(abspath ../..)=.
# (-ffile-prefix-map: the debug info records paths relative to the repo, not C:\Users\<you>\...)
LDFLAGS := $(ARCH) -Wl,-T,lscript.ld -L$(BSP)/lib -Wl,--gc-sections -Wl,-Map,$(OUT)/app.map
LIBS    := -Wl,--start-group -llwip4 -lxil -lgcc -lc -Wl,--end-group

SRC     := $(wildcard src/*.c)
OBJ     := $(patsubst src/%.c,$(OUT)/obj/%.o,$(SRC))

all: $(OUT)/app.elf

# (the obj directory is created by build.bat: Vitis make runs recipes in cmd.exe)
# (rebuild when the BSP was regenerated from a new system.xsa)
$(OUT)/obj/%.o: src/%.c $(wildcard src/*.h) $(BSP)/include/xparameters.h
	$(CC) $(CFLAGS) -c $< -o $@

$(OUT)/app.elf: $(OBJ) lscript.ld $(BSP)/lib/libxil.a $(BSP)/lib/liblwip4.a
	$(CC) $(LDFLAGS) -o $@ $(OBJ) $(LIBS)
	$(SIZE) $@

clean:
	rm -rf $(OUT)/obj $(OUT)/app.elf $(OUT)/app.map

.PHONY: all clean
