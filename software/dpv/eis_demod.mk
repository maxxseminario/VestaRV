# eis_demod: EIS I/Q demodulation in firmware, see eis_demod.h (needs eis_cal for the last step).
# Kept out of the main Makefile, as eis_cal.mk.
#   make -f eis_demod.mk obj    rv32iac_zmmul object (-Werror) + -nostdlib link check against libgcc only
#                               (fails on hardware div/rem, or any mul without Zmmul, or an unresolved symbol)
#   make -f eis_demod.mk test   host test against a double-precision reference
#   make -f eis_demod.mk all    obj + test
CROSS   ?= riscv-none-elf-
MARCH   ?= rv32iac_zmmul
NOHW_RE := $(if $(findstring zmmul,$(MARCH)),div|divu|rem|remu,mul|mulh|mulhu|mulhsu|div|divu|rem|remu)
HOSTCC  ?= $(firstword $(wildcard $(HOME)/local/mamba/envs/spike13/bin/x86_64-conda-linux-gnu-gcc) cc)
OBJ_DIR ?= ./obj
CFLAGS  = -std=c99 -Os -Wall -Wextra -Werror -fno-tree-loop-distribute-patterns
HOSTFLAGS = -std=c99 -O1 -Wall -Wextra -Werror -DDPV_HOST_TEST -I. -Itest

.PHONY: all obj test clean
all: obj test
obj: $(OBJ_DIR)/eis_demod.o $(OBJ_DIR)/eis_demod_link.elf
$(OBJ_DIR)/eis_demod.o: eis_demod.c eis_demod.h eis_cal.h
	@mkdir -p $(OBJ_DIR)
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -c $< -o $@
	$(CROSS)size $@
$(OBJ_DIR)/eis_cal.o: eis_cal.c eis_cal.h
	@mkdir -p $(OBJ_DIR)
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -c $< -o $@
$(OBJ_DIR)/eis_demod_link.elf: $(OBJ_DIR)/eis_demod.o $(OBJ_DIR)/eis_cal.o test/eis_demod_link_stub.c
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -nostdlib -nostartfiles -Wl,--gc-sections \
	  -ffunction-sections test/eis_demod_link_stub.c $(OBJ_DIR)/eis_demod.o $(OBJ_DIR)/eis_cal.o -lgcc -o $@
	@! $(CROSS)objdump -d $@ | grep -qE '\s($(NOHW_RE))\s' || \
	  { echo "forbidden hardware op ($(NOHW_RE)) in $@"; exit 1; }
	$(CROSS)size $@
test: $(OBJ_DIR)/eis_demod_host_test
	$(OBJ_DIR)/eis_demod_host_test
$(OBJ_DIR)/eis_demod_host_test: eis_demod.c eis_demod.h eis_cal.c eis_cal.h test/eis_demod_host_test.c
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) eis_demod.c eis_cal.c test/eis_demod_host_test.c -lm -o $@
clean:
	rm -f $(OBJ_DIR)/eis_demod.o $(OBJ_DIR)/eis_demod_link.elf $(OBJ_DIR)/eis_demod_host_test
