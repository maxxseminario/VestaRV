"""Analysis orders for the SINGLE-HART chip, config/asic_default.json.

The RTL these lists name is not the tracked hdl/common/MCU.vhd. MCU.vhd and
MemoryMap.vhd are GENERATED per configuration, and the tracked pair is the
five-hart Castalia; the single-hart pair comes out of
//platform/common:chip_artifacts_asic_default. So the spine has to be spliced
rather than appended to: MemoryMap.vhd is the SECOND file analyzed (everything
below it reads the package) and MCU.vhd is the LAST, and the two generated
files go in at exactly those two positions.

ASIC_DEFAULT_HEAD and ASIC_DEFAULT_MID are the two runs of tracked files
either side of them. The BUILD file interleaves:

    HEAD  +  generated MemoryMap.vhd  +  MID  +  generated top level

hdl/common/periph/NPU.vhd is the one file dropped from the shared spine, and it
is dropped because of the configuration and not for convenience: asic_default
sets peripherals.npu false, so its MemoryMap.vhd declares no MmrAddrNPU* constants
and NPU.vhd does not ANALYZE against it. Nothing instantiates the NPU on this
chip, so the file has no business in this build.
"""

load("//verification/opensource_sim/mcu:defs.bzl", "MCU_TOP_RTL", "VESTA_MCU_RTL")

_MEMORY_MAP = "hdl/common/MemoryMap.vhd"
_TOP = len(MCU_TOP_RTL)
_NPU = "hdl/common/periph/NPU.vhd"

# The testbench spine, on top of the MCU. macros.vhd has to precede everything
# that uses it and tb_defs/TestbenchLibrary have to precede the bench.
ASIC_DEFAULT_MACROS = "hdl/common/macros/macros.vhd"

ASIC_DEFAULT_TB = [
    "hdl/common/tb/tb_defs.vhd",
    "hdl/common/tb/TestbenchLibrary.vhd",
]

def _split():
    if VESTA_MCU_RTL[1] != _MEMORY_MAP:
        fail("verification/opensource_sim/asic_default/defs.bzl: VESTA_MCU_RTL[1] is %s, not %s. " %
             (VESTA_MCU_RTL[1], _MEMORY_MAP) +
             "The generated memory-map package has to be spliced in at that " +
             "position; re-anchor this file.")
    if VESTA_MCU_RTL[-_TOP:] != MCU_TOP_RTL:
        fail("verification/opensource_sim/asic_default/defs.bzl: VESTA_MCU_RTL no longer ends at MCU_TOP_RTL, " +
             "so the generated top level can no longer simply replace it; " +
             "re-anchor this file.")
    if _NPU not in VESTA_MCU_RTL:
        fail("verification/opensource_sim/asic_default/defs.bzl: %s is no longer in VESTA_MCU_RTL, " % _NPU +
             "so this list's reason for dropping it is stale. Delete the drop.")
    mid = [f for f in VESTA_MCU_RTL[2:-_TOP] if f != _NPU]
    return [ASIC_DEFAULT_MACROS] + VESTA_MCU_RTL[:1], mid

ASIC_DEFAULT_HEAD, ASIC_DEFAULT_MID = _split()
