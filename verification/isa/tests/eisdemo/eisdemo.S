# eisdemo.S -- EIS I/Q demodulation in firmware on the channel hart (CastaliaBPt, behavioural).
# Hart 0 stages this image and launches tile hart 1 (owner of AFE2 site 0 at 0x6C00) into
# tile_entry, then polls the DONE word slowly so it does not contend for the shared bus. Hart 1
# runs eis_main() (eisdemo_main.c): three EIS points (5 kHz, 1 kHz, 200 Hz) excited by the AFE2
# swap engine and sampled through the converter in ctl echo, demodulated by software/dpv/eis_demod,
# self-checked against exact values, then timing probes. Pass = DONE magic AND the PASS word.
#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define EIS_DONE    0x107FC
#define EIS_PASS    0x107F8
#define DONE_MAGIC  0xD0E0D0E0
#define PASS_MAGIC  0x600D600D

RVTEST_RV32U
RVTEST_CODE_BEGIN
    .option push
    .option arch, +zicsr
    csrr t0, mhartid
    .option pop
    bnez t0, tile_entry

    li   sp, 0x9FF0
    MP_STAGE_IMAGE(2048)
    MP_LAUNCH_HART(1, tile_entry, 2048)

    li   s1, EIS_DONE
    li   s2, 500                    # 500 x ~170 us = 85 ms < 100 ms tb watchdog
poll:
    li   t0, 2000
dly:
    addi t0, t0, -1
    bnez t0, dly
    lw   t1, 0(s1)
    li   t2, DONE_MAGIC
    beq  t1, t2, h0_done
    addi s2, s2, -1
    bnez s2, poll
    j    h0_fail
h0_done:
    li   s1, EIS_PASS
    lw   t1, 0(s1)
    li   t2, PASS_MAGIC
    beq  t1, t2, h0_pass
h0_fail:
    RVTEST_FAIL
h0_pass:
    RVTEST_PASS

tile_entry:
    li   sp, 0x9FF0
    call eis_main
tile_spin:
    j    tile_spin

RVTEST_CODE_END
    .data
RVTEST_DATA_BEGIN
    TEST_DATA
RVTEST_DATA_END
