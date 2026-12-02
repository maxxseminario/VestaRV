# dpvrat.S -- DPV window-loop conversion rate on the channel hart (topology B, CastaliaBPt).
# Hart 0 stages this image and launches tile hart 1 (owner of AFE2 site 0 at 0x6C00) into
# tile_entry, then polls the DONE word slowly (one shared-bus read per ~170 us) so it does not
# contend with the tile's bus traffic. Hart 1 runs rate_main() (dpvrat_main.c): the production
# software/dpv window loop (dpv_run -> window() -> dpv_seq_convert -> SAR) against
# sar_macro_model, and stores its counts at RATE_OUT (0x10680, bootrom-zeroed). Pass = the tile
# finished (DONE magic); the numbers are read from the shared RAM by the tcl at the end of the run.
#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define RATE_DONE   0x107FC
#define DONE_MAGIC  0xD0E0D0E0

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

    li   s1, RATE_DONE
    li   s2, 400                    # 400 x ~170 us = 68 ms < 100 ms tb watchdog
poll:
    li   t0, 2000
dly:
    addi t0, t0, -1
    bnez t0, dly
    lw   t1, 0(s1)
    li   t2, DONE_MAGIC
    beq  t1, t2, h0_pass
    addi s2, s2, -1
    bnez s2, poll
    RVTEST_FAIL
h0_pass:
    RVTEST_PASS

tile_entry:
    li   sp, 0x9FF0
    call rate_main
    li   a0, 0xCAFEBABE
tile_spin:
    j    tile_spin

RVTEST_CODE_END
    .data
RVTEST_DATA_BEGIN
    TEST_DATA
RVTEST_DATA_END
