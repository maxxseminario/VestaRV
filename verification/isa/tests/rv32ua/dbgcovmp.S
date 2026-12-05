# See LICENSE for license details.

# VestaRV: debug-mode state coverage on BOTH hart classes, through the real Debug Module.
# NEEDS A HARNESS AND CANNOT RUN WITHOUT ONE:
#   ./xrun_dbg_verify.sh verify_castalia ../kf8/xrv32ua-p-dbgcovmp.rcf dbg_cov.tcl
# (and verification/coverage/run_coverage.sh, harness rows). Under a plain batch run the first run arms the
# boot gate, PGOOD never rises, every hart stays in reset and the tb watchdog fails the sim: the no-harness shape.
#
# WHAT IT COVERS. The coverage report (verification/coverage/coverage.md) left DBG_SV, DBG_JUMP and DBG_RET
# unreached on hart 0 (the orchestrator) and on the tiles, and TRAP_STATE unreached on hart 0, because no
# catalog row can drive a debugger. Here hart 0 and tile 1 are both victims of every leg, and the harness is
# the debugger, through the DMI port of the shipped dm0 only (no tile-port force on the pass path):
#   R  resethaltreq: hart 0 and tile 2 halt out of a boot-gate reset (cause 5, dpc = 0) at 0x10780.
#   H  haltreq on a running hart (cause 3, dpc inside the loop), abstract GPR read/write and a program
#      buffer run (each abstract command re-enters through DBG_JUMP), resume through dret (DBG_RET).
#   E  ebreak with dcsr.ebreakm = 1 (cause 1, dpc = the ebreak's own address), resumed at dpc + 4.
#   T  an illegal instruction in legacy delivery parks the hart in the terminal TRAP_STATE; a halt request
#      is the only exit, and the debugger resumes it at a recovery label.
#
# TWO RUNS OF ONE IMAGE. hart 0 cannot be reset on its own except by the PGOOD boot gate (hart0_rstn =
# resetn and pgood_rstn), and resethaltreq is sampled at a hart's reset release. So run 1 (RUN2 = 0, forced
# by the harness at time 0) only publishes ARM and arms the gate in software (PWRWAKE = GATE_EN | RLS_PGOOD |
# REHOLD with the PGOOD pad low), which holds every hart in reset. The harness then raises dmactive and
# setresethaltreq for harts 0 and 2, forces RUN2 = 1 and raises PGOOD; both harts halt at reset. The
# debugger then does what a debugger attaching at reset does: it points hart 0's dpc at `run2` (published in
# SH_RUN2PC; the TCM survives a core reset) and resumes, so hart 0 disarms the gate and runs legs H, E, T
# without a second boot. (A second bootrom pass does not work here: the gate resets the harts but not SPI0,
# and the bootrom's SPI0 TX-complete poll then never completes.) Tile 2 resumes at its own dpc into the
# bootrom and parks.
#
# VERDICT: a0 = 0xCAFEBABE is PASS. a1 codes (DC0h00nn, h = victim hart):
#   0x0DC00001 run 1: the boot gate never held hart 0 (PWRWAKE had no effect)
#   0x0DC00002 a cleared shared word did not read back
#   0x0DCh0010 after the ebreak leg: s10 does not hold the abstract-written value (abstract GPR write lost)
#   0x0DCh0011 after the ebreak leg: s11 != 2 (the program buffer did not run exactly once)
#   0x0DCh0012 after the ebreak leg: s9 lost its value across the debug visits
#   0x0DCh0013 the illegal instruction did not stop the hart (fell through)
#   0x0DCh0014 the counter never moved
#   0x0DC10020 tile 1 never published its result
# A tile's code is stored in its RESULT word (1 = pass); hart 0 copies it into a1.

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

#define PWRWAKE      0x4B14          /* PWRCTRL base 0x4B00 + word 5 */
#define PWRWAKE_ARM  0x13            /* GATE_EN (0) | RLS_PGOOD (1) | REHOLD (4) */

/* Per-victim blocks in shared bank 1 (nothing else in this image uses bank 1). */
#define H0_BLK       0x14C00
#define T1_BLK       0x14C40
#define O_CNT        0x00            /* loop counter, published every iteration */
#define O_STAGE      0x04            /* 1 = in loop 1, 2 = at the ebreak, 3 = in loop 2, 4 = recovered */
#define O_EBKPC      0x08            /* address of this hart's ebreak */
#define O_TRAPPC     0x0C            /* address of the illegal word */
#define O_RCVPC      0x10            /* recovery label the debugger resumes at */
#define O_LOOPLO     0x14            /* loop 1 range, for the dpc check */
#define O_LOOPHI     0x18
#define O_RESULT     0x1C            /* 1 = pass, else an a1 code */
#define BLK_WORDS    16
#define SH_GO_EBK    0x14C80         /* harness-forced: leave loop 1 */
#define SH_GO_TRAP   0x14C84         /* harness-forced: leave loop 2 */
#define SH_RUN2      0x14C88         /* harness-forced at time 0: 0 = arming run, 1 = test run */
#define SH_ARM       0x14C8C         /* run 1 -> harness: the gate is about to be armed */
#define SH_RUN2PC    0x14C90         /* run 1 -> harness: where the debugger resumes hart 0 after the reset halt */
#define ARM_MAGIC    0x0DC0A2A2

#define GPR_MAGIC    0x0DC05900      /* s9 = GPR_MAGIC + hartid, read by the harness */
#define ABSW_MAGIC   0x0DC05A00      /* the harness writes s10 = ABSW_MAGIC + hartid */
#define TILE_WORDS   1024

.option norvc
.option norelax

RVTEST_RV32U
RVTEST_CODE_BEGIN

    .option push
    .option arch, +zicsr
    csrr s10, mhartid
    .option pop
    bnez s10, tile_entry

    li   t0, SH_RUN2
    lw   t1, 0(t0)
    bnez t1, run2

    # ================================================================
    # run 1: publish ARM, arm the boot gate, and be held in reset.
    # ================================================================
    li   t0, SH_RUN2PC
    la   t1, run2
    sw   t1, 0(t0)
    li   t0, SH_ARM
    li   t1, ARM_MAGIC
    sw   t1, 0(t0)
    li   t0, PWRWAKE
    li   t1, PWRWAKE_ARM
    sw   t1, 0(t0)
    li   a1, 0x0DC00001
    li   t2, 200000                  # the hold lands within a few mclk; this is ms of margin
1:  addi t2, t2, -1
    bnez t2, 1b
    j    cov_fail

    # ================================================================
    # run 2: disarm the gate, clear the blocks, launch tile 1, be a victim.
    # ================================================================
run2:
    li   t0, PWRWAKE
    sw   x0, 0(t0)
    li   a1, 0x0DC00002
    li   t0, H0_BLK
    li   t1, (2 * BLK_WORDS + 2)     # both blocks + GO_EBK + GO_TRAP
2:  sw   x0, 0(t0)
    lw   t2, 0(t0)
    bnez t2, cov_fail
    addi t0, t0, 4
    addi t1, t1, -1
    bnez t1, 2b

    MP_STAGE_IMAGE(TILE_WORDS)
    MP_LAUNCH_HART(1, tile_entry, TILE_WORDS)

    li   s7, H0_BLK
    jal  ra, victim_body
    lw   a1, O_RESULT(s7)
    li   t0, 1
    bne  a1, t0, cov_fail

    # wait for tile 1 (bounded) and adopt its verdict
    li   s7, T1_BLK
    li   t2, 400000
3:  lw   a1, O_RESULT(s7)
    bnez a1, 4f
    addi t2, t2, -1
    bnez t2, 3b
    li   a1, 0x0DC10020
    j    cov_fail
4:  li   t0, 1
    bne  a1, t0, cov_fail
    RVTEST_PASS

cov_fail:
    RVTEST_FAIL

    # ================================================================
    # victim_body: s7 = this hart's block. Returns with O_RESULT set.
    # Registers the debugger touches: s9 (read), s10 (written), s11
    # (program buffer increments it twice).
    # ================================================================
victim_body:
    .option push
    .option arch, +zicsr
    csrr s5, mhartid
    .option pop
    slli s4, s5, 16                  # a1 code base: hartid << 16
    li   s9, GPR_MAGIC
    add  s9, s9, s5
    li   s10, 0
    li   s11, 0
    la   t0, vb_loop1
    sw   t0, O_LOOPLO(s7)
    la   t0, vb_loop1_end
    sw   t0, O_LOOPHI(s7)
    la   t0, vb_ebk
    sw   t0, O_EBKPC(s7)
    la   t0, vb_trap
    sw   t0, O_TRAPPC(s7)
    la   t0, vb_rcv
    sw   t0, O_RCVPC(s7)
    li   s8, 0
    li   s6, SH_GO_EBK
    li   t0, 1
    sw   t0, O_STAGE(s7)
vb_loop1:                            # leg H lands here
    addi s8, s8, 1
    sw   s8, O_CNT(s7)
    lw   t0, 0(s6)
    beqz t0, vb_loop1
vb_loop1_end:
    li   t0, 2
    sw   t0, O_STAGE(s7)
vb_ebk:
    ebreak                           # leg E: with dcsr.ebreakm set this enters debug mode
    li   t0, 3
    sw   t0, O_STAGE(s7)
    li   t1, ABSW_MAGIC
    add  t1, t1, s5
    li   a1, 0x0DC00010
    bne  s10, t1, vb_fail
    li   t1, 2
    li   a1, 0x0DC00011
    bne  s11, t1, vb_fail
    li   t1, GPR_MAGIC
    add  t1, t1, s5
    li   a1, 0x0DC00012
    bne  s9, t1, vb_fail
    li   a1, 0x0DC00014
    beqz s8, vb_fail
    li   s6, SH_GO_TRAP
vb_loop2:
    addi s8, s8, 1
    sw   s8, O_CNT(s7)
    lw   t0, 0(s6)
    beqz t0, vb_loop2
vb_trap:
    .word 0x00000000                 # leg T: illegal (0x0000 is the defined-illegal C encoding) -> TRAP_STATE
    li   a1, 0x0DC00013              # falling through means the trap never happened
    j    vb_fail
vb_rcv:                              # the debugger resumes here
    li   t0, 4
    sw   t0, O_STAGE(s7)
    li   t0, 1
    sw   t0, O_RESULT(s7)
    ret
vb_fail:
    add  a1, a1, s4
    sw   a1, O_RESULT(s7)
    ret

    # ---- tile harts enter here (loader ABI: only sp is defined) ----------
tile_entry:
    li   sp, 0xBFF0
    .option push
    .option arch, +zicsr
    csrr s10, mhartid
    .option pop
    li   t0, 1
    bne  s10, t0, tile_park
    li   s7, T1_BLK
    jal  ra, victim_body
tile_park:
    wfi
    j    tile_park

    # NOTE: RVTEST_CODE_END is `unimp` in this env (it traps) -- never fall
    # through; every path above ends in a spin or an unconditional jump.
    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
