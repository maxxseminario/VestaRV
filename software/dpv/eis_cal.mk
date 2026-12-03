# eis_cal: per-channel EIS transfer calibration (phase/gain vs frequency), see eis_cal.h.
# Kept out of the main Makefile so it can merge independently of the DPV branches.
#   make -f eis_cal.mk obj     rv32iac_zmmul object (-Werror) + -nostdlib link check against libgcc only
#                               (fails on hardware mul/div or an unresolved symbol)
#   make -f eis_cal.mk test    host test (synthetic channel, c15 fixture, integrity)
#   make -f eis_cal.mk replay REPLAY=<fw_replay_*.txt>   firmware replay of simulated corners
#   make -f eis_cal.mk all     obj + test
CROSS   ?= riscv-none-elf-
MARCH   ?= rv32iac_zmmul
# fp23b (2026-12-02, owner B24): the tiles keep the multiplier (Zmmul); the divider stays off. The link
# check forbids div/rem always and mul* only when MARCH has no Zmmul (MARCH=rv32iac = pre-fp23b silicon).
NOHW_RE := $(if $(findstring zmmul,$(MARCH)),div|divu|rem|remu,mul|mulh|mulhu|mulhsu|div|divu|rem|remu)
HOSTCC  ?= $(firstword $(wildcard $(HOME)/local/mamba/envs/spike13/bin/x86_64-conda-linux-gnu-gcc) cc)
OBJ_DIR ?= ./obj
CFLAGS  = -std=c99 -Os -Wall -Wextra -Werror -fno-tree-loop-distribute-patterns
HOSTFLAGS = -std=c99 -O1 -Wall -Wextra -Werror -DDPV_HOST_TEST -I. -Itest
REPLAY  ?= $(HOME)/chips/castalia/simruns/char_20261129_eis_cal/data/fw_replay_nom37.txt

.PHONY: all obj test replay clean
all: obj test
obj: $(OBJ_DIR)/eis_cal.o $(OBJ_DIR)/eis_cal_link.elf
$(OBJ_DIR)/eis_cal.o: eis_cal.c eis_cal.h
	@mkdir -p $(OBJ_DIR)
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -c $< -o $@
	$(CROSS)size $@
$(OBJ_DIR)/eis_cal_link.elf: $(OBJ_DIR)/eis_cal.o test/eis_cal_link_stub.c
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -nostdlib -nostartfiles -Wl,--gc-sections \
	  -ffunction-sections test/eis_cal_link_stub.c $(OBJ_DIR)/eis_cal.o -lgcc -o $@
	@! $(CROSS)objdump -d $@ | grep -qE '\s($(NOHW_RE))\s' || \
	  { echo "forbidden hardware op ($(NOHW_RE)) in $@"; exit 1; }
	$(CROSS)size $@
test: $(OBJ_DIR)/eis_cal_host_test
	$(OBJ_DIR)/eis_cal_host_test
$(OBJ_DIR)/eis_cal_host_test: eis_cal.c eis_cal.h test/eis_cal_host_test.c test/eis_cal_c15_fixture.h
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) eis_cal.c test/eis_cal_host_test.c -lm -o $@
replay: $(OBJ_DIR)/eis_cal_replay
	$(OBJ_DIR)/eis_cal_replay $(REPLAY)
$(OBJ_DIR)/eis_cal_replay: eis_cal.c eis_cal.h test/eis_cal_replay.c
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) eis_cal.c test/eis_cal_replay.c -lm -o $@
clean:
	rm -f $(OBJ_DIR)/eis_cal.o $(OBJ_DIR)/eis_cal_link.elf $(OBJ_DIR)/eis_cal_host_test $(OBJ_DIR)/eis_cal_replay
