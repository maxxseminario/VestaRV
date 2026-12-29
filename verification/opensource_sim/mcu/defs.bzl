"""Shared definitions for the GHDL MCU elaboration gate.

VESTA_MCU_RTL is the analysis order that reaches hdl/common/MCU.vhd: the bare
core of //verification/opensource_sim/isa, followed by the peripheral and system blocks the
MCU adds on top of it.

The core half is DERIVED from VESTA_ISA_RTL rather than copied, so the sync
guard //verification/opensource_sim/isa:source_list_sync_test stays the single authority on
the shared sequence and this package cannot drift away from it. The MCU half
is transcribed from tools/cosim/gate/behavioral_mp/cell_list_behavioral.txt,
which is the xcelium cell list for the same design, minus four entries:

  * the foundry pad library, which is Verilog and which GHDL cannot read;
  * hdl/common/tb/riscv_tb.vhd, the testbench that instantiates those pads;
  * hdl/common/tb/serial_flash.vhd and hdl/common/macros/macros.vhd, which are
    read only by that testbench and by no synthesizable unit;
  * hdl/common/sim/ARM_IP_ROM.vhd and hdl/common/sim/ARM_IP_RAM.vhd, replaced
    by the tracked model mem_macros_sim.vhd in this package. See the note on
    it in BUILD.bazel for why.

One entry here is NOT in that cell list and is deliberate:

  * hdl/common/vesta/pmp_unit.vhd. MemoryMap's CORE_ENABLE_PMP is false today,
    so vesta's gen_pmp instantiates nothing and the cell list needs no entry.
    pmp_unit is a COMPONENT there, and an unbound component is a GHDL warning
    rather than an error, so leaving it out would let a CORE_ENABLE_PMP flip
    elaborate to a silently missing unit instead of being covered here.

hdl/common/vesta/vesta_tracer.vhd is the one cell-list entry deliberately left
out. vesta.vhd's own note at its declaration says the tracer is a component
precisely so that only a flow which turns TRACE_ENABLE on has to carry the
file; this gate runs at TRACE_ENABLE false.
"""

load("//verification/opensource_sim/isa:defs.bzl", "VESTA_ISA_RTL")

# The last unit of the core spine. VESTA_MCU_RTL appends to it, so if the core
# list ever stops ending at the core itself this file has to be re-anchored
# rather than silently analyzing the MCU blocks in front of their dependencies.
_CORE_ANCHOR = "hdl/common/vesta/vesta.vhd"

# The generated top level: its pins and MCU.vhd. A configuration of its own
# replaces these files, so its list ends in front of them.
MCU_TOP_RTL = [
    "hdl/common/pin_functions.vhd",
    "hdl/common/MCU.vhd",
]

# Everything the MCU adds on top of the bare core, in analysis order.
# Direct `entity work.x` instantiation binds at ANALYSIS, so every unit here
# must precede the unit that names it; MCU.vhd is last for that reason.
_MCU_EXTRA = [
    # Fixed-point packages and the arithmetic cells the NPU is built from.
    "hdl/common/commune/fixed_float_types_c.vhdl",
    "hdl/common/commune/fixed_pkg_c.vhdl",
    "hdl/common/commune/FPMac.vhd",
    "hdl/common/commune/FPSigmoid.vhd",
    "hdl/common/commune/TieLow.vhd",
    # Behavioural models of the analog and clocking cells the MCU instantiates.
    "hdl/common/sim/ClockMuxGlitchFree.vhd",
    "hdl/common/sim/PowerOnResetCheng_behav.vhd",
    "hdl/common/sim/OscillatorCurrentStarved_simulation.vhd",
    "hdl/common/commune/CRC16.vhd",
    "hdl/common/sim/GlitchFilter_behav.vhd",
    "hdl/common/commune/ClkDivPower2.vhd",
    # The reusable CDC synchroniser (report R13). An ENTITY, not a package, and
    # `entity work.sync` binds at ANALYSIS, so it precedes every block that
    # could instantiate it. Nothing does yet; it costs one analysis until one
    # does, and a wave that adopts it then has no source list to edit.
    "hdl/common/sync.vhd",
    "hdl/common/w1c_flags.vhd",
    # The peripheral slots. Each is preceded by the register package generated
    # from its .rdl (report R8a): a package a peripheral `use`s must be analysed
    # before it, and listing all twenty-two now -- adopted or not -- means the
    # adoption of one is an RTL edit and not a change to this list.
    # The shared peripheral register file (report R12a). An ENTITY, not a
    # package, and `entity work.periph_regs` binds at analysis, so it precedes
    # every peripheral that could instantiate it.
    "hdl/common/periph_regs.vhd",
    "hdl/common/regs/vhdl/gpio_regs_pkg.vhd",
    "hdl/common/periph/GPIO.vhd",
    "hdl/common/regs/vhdl/spi_regs_pkg.vhd",
    "hdl/common/periph/SPI.vhd",
    "hdl/common/regs/vhdl/qspi_regs_pkg.vhd",
    "hdl/common/periph/QSPI.vhd",
    "hdl/common/regs/vhdl/i3c_regs_pkg.vhd",
    "hdl/common/periph/I3C.vhd",
    "hdl/common/regs/vhdl/nfc_regs_pkg.vhd",
    "hdl/common/periph/nfc_pkg.vhd",
    "hdl/common/periph/nfc_state_sync.vhd",
    "hdl/common/periph/nfc_regs_block.vhd",
    "hdl/common/periph/nfc_rx.vhd",
    "hdl/common/periph/nfc_tx.vhd",
    "hdl/common/periph/NFC.vhd",
    "hdl/common/regs/vhdl/rtc_regs_pkg.vhd",
    "hdl/common/periph/RTC.vhd",
    "hdl/common/regs/vhdl/pwm_regs_pkg.vhd",
    "hdl/common/periph/PWM.vhd",
    "hdl/common/regs/vhdl/onewire_regs_pkg.vhd",
    "hdl/common/periph/OneWire.vhd",
    "hdl/common/regs/vhdl/i2ctarget_regs_pkg.vhd",
    "hdl/common/periph/I2CTarget.vhd",
    "hdl/common/regs/vhdl/evfab_regs_pkg.vhd",
    "hdl/common/periph/EVFAB.vhd",
    "hdl/common/regs/vhdl/pinmux_regs_pkg.vhd",
    "hdl/common/periph/PINMUX.vhd",
    "hdl/common/regs/vhdl/dma_regs_pkg.vhd",
    "hdl/common/periph/DMA.vhd",
    "hdl/common/regs/vhdl/trng_regs_pkg.vhd",
    # The behavioural ring-ensemble architecture. TrngRoEnsemble.vhd carries the
    # real rtl architecture of the same entity and the two must NEVER co-list;
    # genus and gate flows compile that one and never see this.
    "hdl/common/periph/TrngRoEnsemble_sim.vhd",
    "hdl/common/periph/TRNG.vhd",
    "hdl/common/regs/vhdl/uart_regs_pkg.vhd",
    "hdl/common/periph/UART.vhd",
    "hdl/common/regs/vhdl/i2c_regs_pkg.vhd",
    "hdl/common/periph/I2C.vhd",
    "hdl/common/regs/vhdl/timer_regs_pkg.vhd",
    "hdl/common/periph/TIMER.vhd",
    "hdl/common/regs/vhdl/system_regs_pkg.vhd",
    "hdl/common/periph/SYSTEM.vhd",
    "hdl/common/regs/vhdl/npu_regs_pkg.vhd",
    "hdl/common/periph/NPU.vhd",
    # The privileged unit vesta binds when CORE_ENABLE_PMP is true.
    "hdl/common/vesta/pmp_unit.vhd",
    # The system fabric, then the tiles, then the MCU that wires them together.
    "hdl/common/adddec.vhd",
    "hdl/common/regs/vhdl/clint_regs_pkg.vhd",
    "hdl/common/clint.vhd",
    "hdl/common/regs/vhdl/irq_router_regs_pkg.vhd",
    "hdl/common/irq_router.vhd",
    "hdl/common/mp_arbiter.vhd",
    "hdl/common/regs/vhdl/mutex_bank_regs_pkg.vhd",
    "hdl/common/mutex_bank.vhd",
    "hdl/common/regs/vhdl/pwr_ctrl_regs_pkg.vhd",
    "hdl/common/pwr_ctrl.vhd",
    "hdl/common/resv_unit.vhd",
    "hdl/common/tile_isolation.vhd",
    "hdl/common/hart_tile.vhd",
    "hdl/common/afe_stub.vhd",
    "hdl/common/regs/vhdl/debug_module_regs_pkg.vhd",
    "hdl/common/debug_module.vhd",
    "hdl/common/jtag_dtm.vhd",
    "hdl/common/orch_tile.vhd",
] + MCU_TOP_RTL

def _derive():
    if VESTA_ISA_RTL[-1] != _CORE_ANCHOR:
        fail("verification/opensource_sim/mcu/defs.bzl: VESTA_ISA_RTL no longer ends at %s, " % _CORE_ANCHOR +
             "so the MCU blocks can no longer simply be appended to it; re-anchor this list.")
    for f in _MCU_EXTRA:
        if f in VESTA_ISA_RTL:
            fail("verification/opensource_sim/mcu/defs.bzl: %s is now in VESTA_ISA_RTL as well as " % f +
                 "_MCU_EXTRA; analyzing one file twice redefines its design units. " +
                 "Drop it from _MCU_EXTRA.")
    return VESTA_ISA_RTL + _MCU_EXTRA

VESTA_MCU_RTL = _derive()

# ---------------------------------------------------------------------------
# rom_image_pkg
# ---------------------------------------------------------------------------
#
# hdl/common/MCU.vhd instantiates rom2k_hvt_pg with no generic map, so there is
# no port through which a testbench can hand the boot ROM macro the image it
# should load, and GHDL's -g reaches top-level generics only. The tracked model
# in mem_macros_sim.vhd therefore reads the path out of a package constant, and
# this macro is what writes that package.
#
# The path written is $(rootpath), which is the RUNFILES-relative path of the
# image. That is exactly the path a bazel test resolves against its working
# directory, which is what makes the loader hermetic where
# hdl/common/sim/ARM_IP_ROM.vhd's absolute /home/... open is not. It also makes
# the image a real build dependency: change //software/bootrom_mp and this file
# is regenerated and every test that names it re-runs.
#
# `image = None` writes the null string, which leaves the ROM macro all-zero.
# That is what an elaboration gate wants and it is what //verification/opensource_sim/mcu
# uses.

_ROM_IMAGE_PKG_HEADER = """-- GENERATED by //verification/opensource_sim/mcu:defs.bzl (rom_image_pkg). Do not edit.
-- The runfiles-relative path of the boot ROM code file the memory macro model loads.
-- An empty path means the macro powers up all-zero, which is what an elaboration-only consumer wants.
package rom_image_pkg is
"""

def rom_image_pkg(name, image = None):
    """Emit the one-constant VHDL package carrying a boot ROM image path.

    Args:
      name: target name; the generated file is <name>.vhd.
      image: label of the .rcf code file, or None for an empty ROM.
    """
    if image:
        path_expr = "$(rootpath %s)" % image
        srcs = [image]
    else:
        path_expr = ""
        srcs = []

    native.genrule(
        name = name,
        srcs = srcs,
        outs = [name + ".vhd"],
        cmd = ("cat > $@ <<'VHDL'\n" +
               _ROM_IMAGE_PKG_HEADER +
               '    constant ROM_IMAGE_PATH : string := "' + path_expr + '";\n' +
               "end package rom_image_pkg;\n" +
               "VHDL\n"),
    )
