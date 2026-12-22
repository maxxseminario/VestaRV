# See LICENSE for license details.

# VestaRV: red team, privilege-state integrity and the mcounteren surface
# ON-ONLY, needing a trapCsr and umode build. Companion to privrt1, which owns the trap-entry side-effect class; this file owns the state machine around priv and the counter-access surface. Every failure path is a bounded compare and branch, and the U code carries its own expected trap count in s11 and re-checks it after each poison, so a poison that failed to trap is caught in U immediately.
# PHASE A: MPP IS PUSHED FROM THE LIVE PRIVILEGE, NOT LEFT ALONE. csr_unit's trap-entry arm sets mst_mpp from priv_m, so a trap taken IN M must overwrite a previously staged MPP = 00 with 11. Nothing else pins that direction, because the other tests only ever trap from U, where the push happens to agree with the staged value. This is also the spec's "an inner trap destroys the outer mstatus", so software must save it.
# PHASE B: AN INTERRUPT DELIVERED TO A U-MODE HART, uncovered before this file, since privirq takes msip in M only. It proves mcause = 0x80000003, that the PUSHED mstatus carries MPP = 00 because the interrupted privilege was U and MPIE = 1 because U was running with MIE set (phase E has the MIE = 0 case), and that the handler MRETs and U resumes. mepc is a resume PC, so it is checked as a RANGE inside the U block rather than an exact word, since the interrupt is taken at whichever U instruction retires first.
# PHASE C: the csr_addr(9:8) comparator against a fully open mcounteren. With mcounteren = 0x1F every USER view that exists, cycle, instret, hpmcounter3 and hpmcounter4 with their h-forms, must read in U, while the MACHINE views of the same counters, 0xB00 mcycle and 0xB80 mcycleh, and mcountinhibit at 0x320 must still trap. hpmcounter5 and hpmcounter5h are the contract-silent case: mcounteren bits 5-31 are WARL 0, so those addresses can never be enabled and must trap even at 0x1F.
# PHASE D: mcounteren bit independence. TM and HPM4 are written together while CY, IR and HPM3 stay off, then IR alone, so across this file and privucsr each bit that still gates anything is shown to gate its own CSR and only its own. TM GATES NOTHING NOW and is carried only to prove that setting it changes nothing.
# PHASE E: U-MODE CANNOT MASK INTERRUPTS, AND WFI IS LEGAL IN U WHEN mstatus.TW = 0. U is entered with MIE = MPIE = 0 and an enabled msip pending, which must be taken before the first U instruction, with mcause 0x80000003, mepc at that instruction and MPP = 00 and MPIE = 0 pushed. The WFI after it is woken by the timer, whose handler sets the next deadline and returns without counting, so a timer that comes before the WFI changes nothing.
# time (0xC01) and timeh (0xC81) ARE NO LONGER KNOWN CSRs IN ANY BUILD: maindec's csr_addr_valid dropped them, because no real time source is wired to the core and reading zero was a wrong answer to a legal question. They raise illegal-instruction BEFORE the mcounteren gate is consulted, so they trap in M and U alike at every value of mcounteren.TM, and the TM = 1 leg here is the only place in the tree proving that an enabled mcounteren.TM does not rescue them.
# REGISTER CONTRACT, standard mode pushing nothing and M and U sharing the register file: s0 the poison's own address, published by the U code and checked as mepc; s1 the U-mode witness word; s2 the handler address; s3 the trap counter; s4 mcause; s5 mepc; s6 the mstatus captured INSIDE the trap; s7 the trap-count snapshot around must-not-trap reads; s8 CLINT msip[hart 0] at 0x5000; s9 the M-mode continuation on a U ECALL; s11 the U code's expected trap count; t4 the CHECK ID at every comparison.
# BUILD-TIME DISPATCH: assembled only with both -DCORE_ENABLE_TRAPCSR and -DCORE_ENABLE_UMODE; this file is deliberately not in the default runner array.

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"                    /* NHARTS (defaults to 4) */

/* The CLINT layout depends on NHARTS, see privrt1.S. */
#define CLINT_BASE      0x00005000
#define MTIME_LO        (CLINT_BASE + ((4*NHARTS + 15) & ~15))
#define MTIMECMP0_LO    (MTIME_LO + 0x10)

.option norvc
.option norelax

RVTEST_RV32U
RVTEST_CODE_BEGIN

    # ---- base-ISA sanity: prove the core runs before any privilege work ----
    li   t0, 1234
    li   t1, 4321
    add  t2, t0, t1
    li   t3, 5555
    bne  t2, t3, pv2_fail

#if defined(CORE_ENABLE_TRAPCSR) && defined(CORE_ENABLE_UMODE)

    .option push
    .option arch, +zicsr

    li   sp, 0xBFF0
    li   s0, 0
    li   s1, 0
    li   s3, 0
    li   s11, 0
    li   s8, 0x00005000             # CLINT msip[hart 0]

#ifdef CORE_ENABLE_PMP
    # P3 PMP PROLOGUE (2026-07-29): with PMP implemented, a U-mode access
    # matching NO entry FAULTS. This test enters U with an empty bank; grant U
    # R|W|X over 0x0-0xFFFF (TOR entry 1, base 0) before any MRET into U. Not
    # assembled on the trapCsr+umode polarity. Uses t3 as scratch (s8 is live).
    csrw 0x3B0, x0                  # pmpaddr0 = 0 : entry 1's TOR base
    li   t3, 0x00010000
    srli t3, t3, 2
    csrw 0x3B1, t3                  # pmpaddr1 = 0x10000 >> 2
    li   t3, 0x00000F00             # cfg1 = TOR|X|W|R, cfg0 = OFF
    csrw 0x3A0, t3
#endif
    li   a1, 0
    li   a2, 0

    li   t4, 1                      # arm mtvec BEFORE opting into standard mode
    la   s2, pv2_handler
    csrw 0x305, s2
    csrr t2, 0x305
    bne  t2, s2, pv2_fail

    li   t4, 2                      # STANDARD delivery (mtrapctl.LEGACY = 0)
    csrw 0x7C0, x0
    csrr t2, 0x7C0
    bne  t2, x0, pv2_fail

    li   t4, 3                      # quiet machine state
    csrw 0x300, x0
    csrw 0x304, x0
    csrw 0x306, x0
    csrr t2, 0x300
    bne  t2, x0, pv2_fail

    # =====================================================================
    # PHASE A — MPP is pushed from the LIVE privilege.  Stage MPP = 00 (as
    # software would just before an MRET into U), then take an
    # illegal-instruction trap IN M.  The pushed MPP must read 11.
    # =====================================================================
    li   t4, 4
    csrw 0x300, x0                  # MPP = 00 staged, MIE = 0
    csrr t2, 0x300
    bne  t2, x0, pv2_fail

    li   t4, 5
    la   s0, pv2_pa
pv2_pa:
    .word 0xFFFFFFFF                # illegal instruction, taken in M
    li   t3, 1
    bne  s3, t3, pv2_fail           # it must have trapped exactly once

    li   t4, 6                      # cause / mepc of the M-mode exception
    li   t3, 2
    bne  s4, t3, pv2_fail
    bne  s5, s0, pv2_fail

    li   t4, 7                      # THE CHECK: MPP pushed 11, not the
    srli t2, s6, 11                 #   staged 00.  [seed p2rt_mppush]
    andi t2, t2, 3
    li   t3, 3
    bne  t2, t3, pv2_fail

    li   t4, 8                      # the staged 00 really is GONE: the handler
    csrr t2, 0x300                  #   MRETed with MPP = 11, so it returned to
    srli t2, t2, 11                 #   M and left MPP <- 00 behind (the second
    andi t2, t2, 3                  #   half of the MRET contract, from the M->M
    bne  t2, x0, pv2_fail           #   side).  The pending U transition is dead.

    # =====================================================================
    # PHASE B — an interrupt delivered to a U-MODE hart.
    # msip[0] is raised while M still has MIE = 0, so nothing is delivered in
    # M; the MRET into U sets MIE <- MPIE = 1 and the trap lands in U.
    # =====================================================================
    li   t4, 10
    li   t1, 0x00000008
    csrw 0x304, t1                  # mie.MSIE
    li   t1, 1
    sw   t1, 0(s8)                  # raise msip[0]
    li   t2, 4096                   # bounded: the level crosses the registered
pv2_wait_mip:                       #   tile boundary
    csrr t0, 0x344
    andi t0, t0, 0x8
    bnez t0, pv2_armed
    addi t2, t2, -1
    bnez t2, pv2_wait_mip
    j    pv2_fail                   # mip never mirrored msip
pv2_armed:

    li   t4, 11                     # MPIE = 1, MPP = 00  ->  MRET: priv <- U,
    li   t1, 0x00000080             #   MIE <- 1
    csrw 0x300, t1
    csrr t2, 0x300
    bne  t2, t1, pv2_fail

    li   t4, 12
    li   s3, 0                      # restart the trap counter for PHASE B
    li   s11, 0
    la   s9, pv2_mb
    la   t0, pv2_ub
    csrw 0x341, t0
    mret                            # ---- U-MODE, MIE = 1, msip pending ----

pv2_ub:
    li   s1, 0x11110000             # retires; the interrupt is taken around here
    nop
    nop
    nop
    li   t4, 13
    li   t3, 1
    bne  s3, t3, pv2_fail           # the U-mode interrupt must have arrived

    li   t4, 22                     # AND WE ARE STILL IN U.  The handler MRETed
    addi s11, s11, 1                #   with the PUSHED MPP; if that push had
    la   s0, pv2_ubp                #   recorded M instead of the live U, the
pv2_ubp:                            #   MRET would have escalated us to M for
    csrr t0, 0x300                  #   good and this machine-CSR read would
    li   t3, 2                      #   SUCCEED.  [seed p2rt_mppush]
    bne  s3, t3, pv2_fail

    ecall                           # -> M
    j    pv2_fail

pv2_mb:
    li   t4, 14                     # machine SOFTWARE interrupt.  a1/a2 are the
    li   t3, 0x80000003             #   INTERRUPT's own snapshots — s4/s5/s6 have
    bne  a1, t3, pv2_fail           #   since been overwritten by the U ECALL.

    li   t4, 15                     # the PUSHED mstatus: MPP = 00, i.e. the
    srli t2, a2, 11                 #   INTERRUPTED privilege was U
    andi t2, t2, 3
    bne  t2, x0, pv2_fail

    li   t4, 16                     # ... and MPIE = 1: U really was running
    srli t2, a2, 7                  #   with mstatus.MIE = 1
    andi t2, t2, 1
    li   t3, 1
    bne  t2, t3, pv2_fail

    li   t4, 19                     # exactly TWO traps in the U-mode leg (the
    li   t3, 2                      #   interrupt + the CHECK-22 poison); the
                                    #   ECALL leaves via `jr s9`, uncounted
    bne  s3, t3, pv2_fail

    li   t4, 17                     # the U code ran, and RESUMED after the
    li   t3, 0x11110000             #   handler MRETed back into U (the ECALL
    bne  s1, t3, pv2_fail           #   that got us here is three insns later)

    li   t4, 18                     # msip was cleared by the handler
    csrr t0, 0x344
    andi t0, t0, 0x8
    bnez t0, pv2_fail
    csrw 0x304, x0                  # mie = 0
    csrw 0x300, x0                  # mstatus = 0 (MIE off, MPP 00)

    # =====================================================================
    # PHASE C — the csr_addr(9:8) comparator with mcounteren WIDE OPEN.
    # =====================================================================
    li   t4, 20
    li   t1, 0x0000001F
    csrw 0x306, t1
    csrr t2, 0x306
    bne  t2, t1, pv2_fail

    li   t4, 21
    li   s3, 0
    li   s11, 0
    la   s9, pv2_mc
    la   t0, pv2_uc
    csrw 0x341, t0
    mret                            # ---- U-MODE, mcounteren = 0x1F ----

pv2_uc:
    li   t4, 30                     # all EIGHT surviving user views must read
    mv   s7, s3                     #   without a trap (time/timeh are checks
    csrr t0, 0xC00                  # cycle        36/37 below since DD11-N1)
    csrr t0, 0xC80                  # cycleh
    csrr t0, 0xC02                  # instret
    csrr t0, 0xC82                  # instreth
    csrr t0, 0xC03                  # hpmcounter3
    csrr t0, 0xC83                  # hpmcounter3h
    csrr t0, 0xC04                  # hpmcounter4
    csrr t0, 0xC84                  # hpmcounter4h
    bne  s3, s7, pv2_fail           # any trap here => an enable was ignored

    li   t4, 31                     # MACHINE view of the SAME counter: mcycle
    addi s11, s11, 1
    la   s0, pv2_c1
pv2_c1:
    csrr t0, 0xB00
    bne  s3, s11, pv2_fail

    li   t4, 32                     # mcycleh
    addi s11, s11, 1
    la   s0, pv2_c2
pv2_c2:
    csrr t0, 0xB80
    bne  s3, s11, pv2_fail

    li   t4, 33                     # mcountinhibit (0x320)
    addi s11, s11, 1
    la   s0, pv2_c3
pv2_c3:
    csrr t0, 0x320
    bne  s3, s11, pv2_fail

    li   t4, 34                     # hpmcounter5: mcounteren bit 5 is WARL 0,
    addi s11, s11, 1                #   so this can NEVER be enabled
    la   s0, pv2_c4
pv2_c4:
    csrr t0, 0xC05
    bne  s3, s11, pv2_fail

    li   t4, 35                     # hpmcounter5h
    addi s11, s11, 1
    la   s0, pv2_c5
pv2_c5:
    csrr t0, 0xC85
    bne  s3, s11, pv2_fail

    li   t4, 36                     # time: NOT a known CSR since DD11-N1, so it
    addi s11, s11, 1                #   traps even here, with mcounteren.TM set.
    la   s0, pv2_c6                 #   THE point of the leg: an enabled TM does
pv2_c6:                             #   not rescue it -- nothing does.
    csrr t0, 0xC01
    bne  s3, s11, pv2_fail

    li   t4, 37                     # timeh, same
    addi s11, s11, 1
    la   s0, pv2_c7
pv2_c7:
    csrr t0, 0xC81
    bne  s3, s11, pv2_fail

    ecall                           # -> M
    j    pv2_fail

pv2_mc:
    li   t4, 38
    li   t3, 7                      # DD11-N1: 5 poisons + time/timeh
    bne  s3, t3, pv2_fail

    # =====================================================================
    # PHASE D — mcounteren bit independence.  D1: TM + HPM4 only.
    # =====================================================================
    li   t4, 40
    li   t1, 0x00000012             # TM(1) | HPM4(4)
    csrw 0x306, t1
    csrr t2, 0x306
    bne  t2, t1, pv2_fail

    li   s3, 0
    li   s11, 0
    la   s9, pv2_md1
    la   t0, pv2_ud1
    csrw 0x341, t0
    mret                            # ---- U-MODE, mcounteren = 0x12 ----

pv2_ud1:
    li   t4, 50                     # the ENABLED view that still EXISTS must read
    mv   s7, s3                     #   (TM = 1 buys nothing -- checks 54/55)
    csrr t0, 0xC04                  # hpmcounter4  (HPM4 = 1)
    csrr t0, 0xC84                  # hpmcounter4h
    bne  s3, s7, pv2_fail

    li   t4, 51                     # cycle: CY = 0 -> traps
    addi s11, s11, 1
    la   s0, pv2_d1a
pv2_d1a:
    csrr t0, 0xC00
    bne  s3, s11, pv2_fail

    li   t4, 52                     # instret: IR = 0 -> traps
    addi s11, s11, 1
    la   s0, pv2_d1b
pv2_d1b:
    csrr t0, 0xC02
    bne  s3, s11, pv2_fail

    li   t4, 53                     # hpmcounter3: HPM3 = 0 -> traps
    addi s11, s11, 1
    la   s0, pv2_d1c
pv2_d1c:
    csrr t0, 0xC03
    bne  s3, s11, pv2_fail

    li   t4, 54                     # time with TM = 1: traps anyway (DD11-N1).
    addi s11, s11, 1                #   The ONLY leg in the tree proving that an
    la   s0, pv2_d1d                #   ENABLED mcounteren.TM does not re-admit
pv2_d1d:                            #   an address maindec no longer knows.
    csrr t0, 0xC01
    bne  s3, s11, pv2_fail

    li   t4, 55                     # timeh with TM = 1: traps anyway
    addi s11, s11, 1
    la   s0, pv2_d1e
pv2_d1e:
    csrr t0, 0xC81
    bne  s3, s11, pv2_fail

    ecall
    j    pv2_fail

pv2_md1:
    li   t4, 56
    li   t3, 5                      # DD11-N1: 3 poisons + time/timeh
    bne  s3, t3, pv2_fail

    # =====================================================================
    # PHASE D2 — IR only.  instret/instreth read; everything else traps.  This
    # phase USED to be where "time traps once TM drops" made the ucnt_denied TM
    # term observable; since DD11-N1 time traps in every phase regardless, so
    # checks 71/72 below are now an UNCHANGED-BEHAVIOUR control rather than a
    # bit-gating proof (the gating proof that remains is IR vs CY/HPM3).
    # =====================================================================
    li   t4, 60
    li   t1, 0x00000004             # IR(2) only
    csrw 0x306, t1
    csrr t2, 0x306
    bne  t2, t1, pv2_fail

    li   s3, 0
    li   s11, 0
    la   s9, pv2_md2
    la   t0, pv2_ud2
    csrw 0x341, t0
    mret                            # ---- U-MODE, mcounteren = 0x04 ----

pv2_ud2:
    li   t4, 70                     # instret / instreth must read
    mv   s7, s3
    csrr t0, 0xC02
    csrr t0, 0xC82
    bne  s3, s7, pv2_fail

    li   t4, 71                     # time traps (DD11-N1: unknown CSR, not TM)
    addi s11, s11, 1
    la   s0, pv2_d2a
pv2_d2a:
    csrr t0, 0xC01
    bne  s3, s11, pv2_fail

    li   t4, 72                     # timeh traps, same
    addi s11, s11, 1
    la   s0, pv2_d2b
pv2_d2b:
    csrr t0, 0xC81
    bne  s3, s11, pv2_fail

    li   t4, 73                     # hpmcounter4: HPM4 back to 0 -> traps
    addi s11, s11, 1
    la   s0, pv2_d2c
pv2_d2c:
    csrr t0, 0xC04
    bne  s3, s11, pv2_fail

    ecall
    j    pv2_fail

pv2_md2:
    li   t4, 74
    li   t3, 3
    bne  s3, t3, pv2_fail

    # =====================================================================
    # PHASE E — U-mode takes an enabled interrupt with MIE = 0, and WFI IS
    # LEGAL IN U WHEN mstatus.TW = 0.  privucsr only covers the DENIED
    # direction (TW = 1).
    #
    # The pending msip is taken on the way into U.  The WFI then sleeps until
    # the timer, whose handler does not count in s3.  A WFI wrongly denied in U
    # traps instead, s3 advances, and the bounded `bne s3, s7` catches it.
    # Neither path can hang.
    # =====================================================================
    li   t4, 76
    csrw 0x306, x0                  # mcounteren = 0
    jal  t6, pv2_rearm
    li   t1, 0x00000088
    csrw 0x304, t1                  # mie.MSIE and MTIE
    li   t1, 1
    sw   t1, 0(s8)                  # raise msip[0]
    li   t2, 4096
pv2_wait_mip2:
    csrr t0, 0x344
    andi t0, t0, 0x8
    bnez t0, pv2_armed2
    addi t2, t2, -1
    bnez t2, pv2_wait_mip2
    j    pv2_fail
pv2_armed2:

    li   t4, 77
    csrw 0x300, x0                  # MPP=00, MPIE=0, MIE=0, TW=0
    li   s3, 0
    li   s11, 0
    li   s1, 0
    li   a1, 0
    li   a2, -1
    li   a3, 0
    la   s9, pv2_me
    la   t0, pv2_ue
    csrw 0x341, t0
    mret                            # ---- U-MODE, TW = 0, MIE = 0 ----

pv2_ue:
    li   t4, 81                     # MIE = 0 does not mask it in U: the pending
    beqz s3, pv2_fail               #   software interrupt has been taken

    li   t4, 78
    mv   s7, s3
    la   s0, pv2_uew                # publish the WFI's own pc so that a WRONGLY
pv2_uew:                            #   denied WFI takes the ordinary poison path
    .word 0x10500073                #   (handler skips it, s3++) and lands on the
    li   s1, 0x22220000             #   bounded count check below instead of the
    bne  s3, s7, pv2_fail           #   handler's mepc guard.  [seed p2rt_wfiudeny]
    ecall
    j    pv2_fail

pv2_me:
    li   t4, 79
    li   t3, 0x22220000
    bne  s1, t3, pv2_fail           # the instruction after WFI really ran
    li   t3, 1                      # and only the software interrupt was counted
    bne  s3, t3, pv2_fail

    li   t4, 82                     # it was the machine software interrupt
    li   t3, 0x80000003
    bne  a1, t3, pv2_fail

    li   t4, 83                     # taken before the first U instruction
    la   t3, pv2_ue
    bne  a3, t3, pv2_fail

    li   t4, 84                     # pushed: MPP = 00, MPIE = 0
    bne  a2, x0, pv2_fail

    # =====================================================================
    # Restore and finish.  Clear every source BEFORE returning to LEGACY.
    # =====================================================================
    li   t4, 80
    sw   x0, 0(s8)                  # drop msip[0] and mtip
    li   t0, MTIMECMP0_LO
    li   t1, -1
    sw   t1, 4(t0)
    li   t2, 4096
pv2_wait_clr:
    csrr t0, 0x344
    andi t0, t0, 0x88
    beqz t0, pv2_quiet
    addi t2, t2, -1
    bnez t2, pv2_wait_clr
    j    pv2_fail
pv2_quiet:
    csrw 0x300, x0
    csrw 0x304, x0
    csrw 0x306, x0
    li   t1, 0x00000001
    csrw 0x7C0, t1                  # back to LEGACY delivery
    csrr t2, 0x7C0
    bne  t2, t1, pv2_fail
    csrr t2, 0x306
    bne  t2, x0, pv2_fail

    RVTEST_PASS

    # =====================================================================
    # The mtvec handler.  Captures cause/mepc/pushed-mstatus for the M-mode
    # checks, verifies every U-mode poison in place, and services the machine
    # software interrupts and the timer.
    # =====================================================================
    .align 2
pv2_handler:
    csrr s4, 0x342                  # mcause
    csrr s5, 0x341                  # mepc
    csrr s6, 0x300                  # the PUSHED mstatus (MPP = trapped priv)
    li   t3, 0x80000003
    beq  s4, t3, pv2_h_msi          # machine software interrupt
    li   t3, 0x80000007
    beq  s4, t3, pv2_h_mti          # the timer that wakes the WFI of phase E
    li   t3, 8
    beq  s4, t3, pv2_h_tom          # ECALL from U = "give me M-mode back"
    li   t3, 2                      # everything else must be illegal-instruction
    bne  s4, t3, pv2_h_bad
    bne  s5, s0, pv2_h_pc           # ... at the poison's OWN pc
    addi s3, s3, 1
    addi t6, s5, 4                  # skip the 4-byte poison
    csrw 0x341, t6
    mret

pv2_h_msi:
    mv   a1, s4                     # snapshot cause + pushed mstatus into a1/a2:
    mv   a3, s5                     #   and the resume pc into a3:
    mv   a2, s6                     #   s4/s5/s6 are clobbered by every later trap
                                    #   (the U ECALL that hands M-mode back)
    sw   x0, 0(s8)                  # clear msip[0] at the source
    li   t3, 4096
pv2_h_mw:
    csrr t0, 0x344
    andi t0, t0, 0x8
    beqz t0, pv2_h_mq
    addi t3, t3, -1
    bnez t3, pv2_h_mw
    li   t4, 95                     # msip never cleared
    j    pv2_fail
pv2_h_mq:
    addi s3, s3, 1
    mret                            # resume U at mepc

pv2_h_mti:
    jal  t6, pv2_rearm
    mret

    # mtimecmp[0] = mtime + 0x2000, the high word all-ones meanwhile. Link in t6; clobbers t3 and t5.
pv2_rearm:
    li   t3, MTIMECMP0_LO
    li   t5, -1
    sw   t5, 4(t3)
    li   t5, MTIME_LO
    lw   t5, 0(t5)
    li   t3, 0x2000
    add  t5, t5, t3
    li   t3, MTIMECMP0_LO
    sw   t5, 0(t3)
    sw   x0, 4(t3)
    jr   t6

pv2_h_tom:
    jr   s9

pv2_h_bad:
    li   t4, 96                     # unexpected mcause
    j    pv2_fail
pv2_h_pc:
    li   t4, 97                     # right cause, wrong mepc
    j    pv2_fail

    .option pop

#else
    li   t4, 0
    j    pv2_fail
#endif

pv2_fail:
    RVTEST_FAIL                     # a0 = 0xDEADBEEF (t4 = failing check id)

    # NOTE: RVTEST_CODE_END is 'unimp' (traps!) in this env — never fall through.
    RVTEST_CODE_END

  .data
RVTEST_DATA_BEGIN
  TEST_DATA
RVTEST_DATA_END
