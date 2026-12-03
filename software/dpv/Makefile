# dpv: calibrated DPV for the Castalia AFE2 sites (library, no app image).
#   dpv_rf   sequencer with the R_F edge switch
#   dpv_cal  K5b per-channel DAC pulse-amplitude calibration
#   sar_cal  SAR bit-weight calibration
#   dpv_seq  integration: power-up/test calibration sequence + calibrated boxcar readout
#   cv_rf    K3b CV-mode R_F DC calibration per ladder code (tester-forced currents)
# Targets:
#   make obj   cross-compile all four objects for the tiles (rv32iac_zmmul, -Werror) and a test link of
#              dpv_seq against libgcc only (no libc): proves no hardware mul/div and no unresolved symbols
#   make test  host build and run of every host test (dpv_rf, dpv_cal, sar_cal, dpv_seq)
#   make all   both
CROSS   ?= riscv-none-elf-
MARCH   ?= rv32iac_zmmul
# fp23b (2026-12-02, owner B24): the tiles keep the multiplier (Zmmul); the divider stays off. The link
# check forbids div/rem always and mul* only when MARCH has no Zmmul (MARCH=rv32iac = pre-fp23b silicon).
NOHW_RE := $(if $(findstring zmmul,$(MARCH)),div|divu|rem|remu,mul|mulh|mulhu|mulhsu|div|divu|rem|remu)
HOSTCC  ?= $(firstword $(wildcard $(HOME)/local/mamba/envs/spike13/bin/x86_64-conda-linux-gnu-gcc) cc)
OBJ_DIR ?= ./obj
CFLAGS  = -std=c99 -Os -Wall -Wextra -Werror -fno-tree-loop-distribute-patterns
HOSTFLAGS = -std=c99 -O1 -Wall -Wextra -Werror -DDPV_HOST_TEST -I.
LIBS    = dpv_rf dpv_cal sar_cal dpv_seq cv_rf
OBJS    = $(LIBS:%=$(OBJ_DIR)/%.o)
TESTS   = $(LIBS:%=$(OBJ_DIR)/%_host_test)
HDRS    = dpv_rf.h dpv_cal.h sar_cal.h dpv_seq.h cv_rf.h

.PHONY: all obj test clean
all: obj test
obj: $(OBJS) $(OBJ_DIR)/dpv_seq_link.elf
$(OBJ_DIR)/%.o: %.c $(HDRS)
	@mkdir -p $(OBJ_DIR)
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -c $< -o $@
	$(CROSS)size $@
# link check: entry stub calling the public API, -nostdlib + libgcc; fails on any libc/missing symbol
$(OBJ_DIR)/dpv_seq_link.elf: $(OBJS) test/link_stub.c
	$(CROSS)gcc -march=$(MARCH) -mabi=ilp32 $(CFLAGS) -nostdlib -nostartfiles -Wl,--gc-sections \
	  -ffunction-sections test/link_stub.c $(OBJS) -lgcc -o $@
	@! $(CROSS)objdump -d $@ | grep -qE '\s($(NOHW_RE))\s' || \
	  { echo "forbidden hardware op ($(NOHW_RE)) in $@"; exit 1; }
	$(CROSS)size $@
test: $(TESTS)
	@set -e; for t in $(TESTS); do echo "== $$t"; $$t; done
$(OBJ_DIR)/dpv_rf_host_test: dpv_rf.c test/dpv_rf_host_test.c $(HDRS)
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) dpv_rf.c test/dpv_rf_host_test.c -o $@
$(OBJ_DIR)/dpv_cal_host_test: dpv_cal.c dpv_rf.c test/dpv_cal_host_test.c $(HDRS)
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) dpv_rf.c dpv_cal.c test/dpv_cal_host_test.c -lm -o $@
$(OBJ_DIR)/sar_cal_host_test: sar_cal.c test/sar_cal_host_test.c $(HDRS)
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) sar_cal.c test/sar_cal_host_test.c -lm -o $@
$(OBJ_DIR)/dpv_seq_host_test: dpv_seq.c dpv_cal.c dpv_rf.c sar_cal.c test/dpv_seq_host_test.c $(HDRS)
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) dpv_rf.c dpv_cal.c sar_cal.c dpv_seq.c test/dpv_seq_host_test.c -lm -o $@
$(OBJ_DIR)/cv_rf_host_test: cv_rf.c dpv_rf.c sar_cal.c test/cv_rf_host_test.c $(HDRS)
	@mkdir -p $(OBJ_DIR)
	$(HOSTCC) $(HOSTFLAGS) dpv_rf.c sar_cal.c cv_rf.c test/cv_rf_host_test.c -lm -o $@
clean:
	rm -f $(OBJS) $(TESTS) $(OBJ_DIR)/dpv_seq_link.elf
