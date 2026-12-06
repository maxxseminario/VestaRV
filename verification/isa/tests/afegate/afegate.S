# afegate.S -- per-tile analog channel readable while its hart is power-gated (topology B, afePerTile; knob
# afeSarDco on or off). Hart 0, the management hart, does every access itself: it gates tile hart 1 through pwr_ctrl
# and converts on AFE2 site 0 (tile 1's anatop_ch, always-on) while the tile is dark. afegate_main.c holds the
# sequence. Pass = afegate_main() returns 0 (shared words AG_OUT..: the codes and the failure tag).
#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN
    .option push
    .option arch, +zicsr
    csrr t0, mhartid
    .option pop
    bnez t0, other_hart
    li   sp, 0x9FF0
    call afegate_main
    bnez a0, ag_fail
    RVTEST_PASS
ag_fail:
    RVTEST_FAIL
other_hart:
    j    other_hart

RVTEST_CODE_END
    .data
RVTEST_DATA_BEGIN
    TEST_DATA
RVTEST_DATA_END
