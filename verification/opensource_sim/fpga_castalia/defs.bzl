"""Analysis order for Castalia on an FPGA, config/fpga_castalia.json.

The chip is the default Castalia, five harts with every peripheral, the NPU,
and the debug module, plus the a0 ports that light the pass LEDs. Only the top
level differs from the tracked one, so the list is //verification/opensource_sim/mcu's
VESTA_MCU_RTL without MCU_TOP_RTL, in its order, with the hdl/fpga/ cells in
place of the cells they supersede. BUILD.bazel adds the generated top level.

    VESTA_MCU_RTL, each FPGA_SUBS key replaced  +  generated top level

WHAT IS SUBSTITUTED. The table is //verification/opensource_sim/fpga_default:defs.bzl's
FPGA_SUBS, loaded and not copied, so the one-hart cut and this chip take the
same clock gate, clock mux, clock divider, and analog stubs, and a cell added
to that table arrives here with it. That file's docstring is the account of
each substitution; hdl/fpga/README.md states the rule they follow, exactly one
file per entity.

NOTHING IS DROPPED. //verification/opensource_sim/fpga_default drops NPU.vhd, PINMUX, DMA,
and TRNG because fpga_default.json pins them off. This chip has
all of them, so they stay.

THE TRNG. The spine carries hdl/common/periph/TrngRoEnsemble_sim.vhd, a 32-bit
LFSR under the entity name of the ring oscillator ensemble, and this list
keeps it. TrngRoEnsemble.vhd's rings are combinational loops: a board build
would have to allow each loop by hand, and the bits they give differ from
board to board and from the simulation. The LFSR is ordinary clocked logic, so
the FPGA TRNG returns the simulation's sequence and is NOT a source of
entropy. _split() refuses a spine that carries the ring file.

THE MEMORY MACROS are hdl/fpga/'s, FPGA_DEFAULT_MACROS: rom2k_hvt_pg,
sram1p16k_hvt_pg, and sram1p8k_hvt_pg as arrays a synthesis run infers block
RAM from. The ROM loads rom.rcf from the working directory.
"""

load(
    "//verification/opensource_sim/fpga_default:defs.bzl",
    "FPGA_DEFAULT_MACROS",
    "FPGA_PRIM_GENERIC",
    "FPGA_PRIM_XILINX",
    "FPGA_SUBS",
)
load("//verification/opensource_sim/mcu:defs.bzl", "MCU_TOP_RTL", "VESTA_MCU_RTL")

_MEMORY_MAP = "hdl/common/MemoryMap.vhd"
_TOP = len(MCU_TOP_RTL)
_TRNG_SIM = "hdl/common/periph/TrngRoEnsemble_sim.vhd"
_TRNG_RINGS = "hdl/common/periph/TrngRoEnsemble.vhd"

FPGA_CASTALIA_MACROS = FPGA_DEFAULT_MACROS

def _split():
    if VESTA_MCU_RTL[1] != _MEMORY_MAP:
        fail("verification/opensource_sim/fpga_castalia/defs.bzl: VESTA_MCU_RTL[1] is %s, not %s. " %
             (VESTA_MCU_RTL[1], _MEMORY_MAP) +
             "This list takes the tracked memory-map package from the spine; " +
             "re-anchor this file.")
    if VESTA_MCU_RTL[-_TOP:] != MCU_TOP_RTL:
        fail("verification/opensource_sim/fpga_castalia/defs.bzl: VESTA_MCU_RTL no longer ends at MCU_TOP_RTL, " +
             "so the generated top level can no longer simply replace it; " +
             "re-anchor this file.")
    for sim in FPGA_SUBS:
        if sim not in VESTA_MCU_RTL[2:-_TOP]:
            fail("verification/opensource_sim/fpga_castalia/defs.bzl: %s is no longer in VESTA_MCU_RTL " % sim +
                 "between MemoryMap.vhd and MCU.vhd, so the hdl/fpga/ cell that " +
                 "replaces it would be analyzed on top of nothing; re-anchor " +
                 "//verification/opensource_sim/fpga_default:defs.bzl against hdl/fpga/README.md.")
    if _TRNG_SIM not in VESTA_MCU_RTL or _TRNG_RINGS in VESTA_MCU_RTL:
        fail("verification/opensource_sim/fpga_castalia/defs.bzl: VESTA_MCU_RTL no longer carries %s " % _TRNG_SIM +
             "alone for the TrngRoEnsemble entity. An FPGA build cannot take " +
             "the ring oscillators of %s; substitute the LFSR here." % _TRNG_RINGS)

    rtl = []
    for f in VESTA_MCU_RTL[:-_TOP]:
        if f in FPGA_SUBS:
            rtl.extend(FPGA_SUBS[f])
            continue
        rtl.append(f)
    return rtl

FPGA_CASTALIA_RTL = _split()

# The same list with the Xilinx clock primitives in place of the vendor-neutral
# ones, for the Vivado file manifest. GHDL cannot take this list: it has no
# cell to bind BUFGCE and BUFG to.
def _vivado_rtl():
    if FPGA_PRIM_GENERIC not in FPGA_CASTALIA_RTL:
        fail("verification/opensource_sim/fpga_castalia/defs.bzl: %s is no longer in the analysis " % FPGA_PRIM_GENERIC +
             "list, so there is nothing for the Xilinx pair file to replace; " +
             "re-anchor //verification/opensource_sim/fpga_default:defs.bzl against hdl/fpga/README.md.")
    return [FPGA_PRIM_XILINX if f == FPGA_PRIM_GENERIC else f for f in FPGA_CASTALIA_RTL]

FPGA_CASTALIA_RTL_VIVADO = _vivado_rtl()
