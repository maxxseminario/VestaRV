"""Analysis order for the sky130 chip, config/sky130_mcu.json.

The list is //verification/opensource_sim/mcu's VESTA_MCU_RTL with the files of blocks that the configuration
leaves out dropped, as in //verification/opensource_sim/fpga_default, and the cells below replaced. The
generated MemoryMap.vhd goes between HEAD and MID, and the generated top level after MID.

hdl/sky130 holds the clock gate, the clock mux and the RAMs. The boot ROM and the tied-off analog
cells are those of hdl/fpga: the ROM is a constant array, which synthesis turns into gates. The
clock divider is the common one, whose gates are ClkGate cells.
"""

load("//verification/opensource_sim/fpga_default:defs.bzl", "FPGA_DROP")
load("//verification/opensource_sim/mcu:defs.bzl", "MCU_TOP_RTL", "VESTA_MCU_RTL")

_MEMORY_MAP = "hdl/common/MemoryMap.vhd"
_TOP = len(MCU_TOP_RTL)

# Source cell: the files that replace it, in analysis order
SKY130_SUBS = {
    "hdl/common/sim/ClkGate.vhd": ["hdl/sky130/ClkGate.vhd"],
    "hdl/common/sim/ClockMuxGlitchFree.vhd": ["hdl/sky130/ClockMuxGlitchFree.vhd"],
    "hdl/common/sim/PowerOnResetCheng_behav.vhd": ["hdl/fpga/analog_stubs.vhd"],
    "hdl/common/sim/OscillatorCurrentStarved_simulation.vhd": [],
    "hdl/common/sim/GlitchFilter_behav.vhd": [],
}

# The memories, analyzed after the clock gate that they use
SKY130_MEMORIES = [
    "hdl/fpga/ARM_IP_ROM.vhd",
    "hdl/sky130/sram.vhd",
]

# Models of the sky130 cells, for simulation only
SKY130_SIM = ["hdl/sky130/sim/cells_sim.vhd"]

def _split():
    if VESTA_MCU_RTL[1] != _MEMORY_MAP or VESTA_MCU_RTL[-_TOP:] != MCU_TOP_RTL:
        fail("verification/opensource_sim/sky130_mcu/defs.bzl: the generated files no longer fit VESTA_MCU_RTL")
    spine = VESTA_MCU_RTL[2:-_TOP]
    for cell in SKY130_SUBS:
        if cell not in spine:
            fail("verification/opensource_sim/sky130_mcu/defs.bzl: %s is no longer in VESTA_MCU_RTL" % cell)

    mid = []
    for f in spine:
        if f not in FPGA_DROP:
            mid.extend(SKY130_SUBS.get(f, [f]))
        if f == "hdl/common/sim/ClkGate.vhd":
            mid.extend(SKY130_MEMORIES)
    return VESTA_MCU_RTL[:1], mid

SKY130_HEAD, SKY130_MID = _split()
