# Peripherals

## Blocks

"In Castalia" is the number of instances in the default configuration. A key without a value named
here is `true` or `false`. Blocks without a key are in every chip. The registers of each block
are in the [Castalia TRM](../implementations/asic/castalia/docs/TRM.pdf).

| Block | Function | In Castalia | Key (`peripherals.*`) |
|---|---|---|---|
| GPIO | Eight-pin port; each pin can carry a peripheral signal instead | 6 | |
| SPI | Master or addressed slave | 2 | `spi1` for the second |
| UART | Full duplex, hardware parity | 2 | `uart1` for the second |
| TIMER | 32-bit timer and counter with capture, compare and PWM | 2 | `timer1` for the second |
| I2C | Master or addressed slave | 2 | `i2c1` for the second |
| SYSTEM | Clock sources and DCO trim, reset, watchdog, power state, CRC16 | 1 | |
| PWRCTRL | Sequencer for the switchable power domains of the tiles | 1 | `fieldPower` adds the field-power pins |
| CLINT | Software interrupt and timer compare per hart, one shared `mtime` | 1 | |
| IRQROUTER | Interrupt routing and enables per hart, claim and complete | 1 | |
| MUTEX | Locks between harts, taken with one instruction | 1, with 16 locks | `numMutexes` (top level) sets the locks |
| NPU | Fixed-point accelerator for one layer per run: fully connected, 1-D convolution, binary (XNOR) or matrix multiply | 1 | `npu` |
| QSPI | Quad-SPI flash controller with execute in place | 1 | `qspi` |
| I3C | MIPI I3C basic single controller: dynamic addresses, in-band interrupts, legacy I2C targets | 1 | `i3c` |
| NFC | ISO/IEC 14443A tag and card emulation; the RF front end is off the chip | 1 | `nfc` |
| RTC | 32.768 kHz always-on clock with alarm and tick | 1 | `rtc` |
| PWM | Two edge-aligned channels, double-buffered, glitch-free | 1 | `pwm` |
| OneWire | 1-Wire master with the bus primitives in hardware | 1 | `onewire` |
| DMA | Single-shot channels on the shared bus, started by software or an event | 1 | `dma`; `dmaChannels` 2 or 4 |
| TRNG | Ring-oscillator entropy source with a repetition-count test; firmware must condition its output | 1 | `trng`; `trngRings` 4 or 8 |
| I2CTarget | I2C target that needs no CPU, with address match and clock stretching | 1 | `i2ctarget` |
| EVFAB | Event crossbar, eight channels, that links blocks without the CPU | 1 | `eventFabric` |
| PINMUX | Selects the function of each spare pad; only in `castalia_bench.json` | 0 | `pinmux`; `pinmuxPads` |

`cqAfeStubs` adds register stubs for an analog front end. It uses addresses of `qspi` and of
`pinmux`, so it cannot be on together with either.

Each block has a bench in `hdl/common/tb/`, named `<Block>_tb`. The exceptions are `pwr_ctrl_tb`,
`irq_router_tb`, `irq_sys_tb` for the CLINT, and MUTEX, which has no bench of its own.

## Interrupts

IRQROUTER sends each peripheral interrupt to the harts that enable it. The CLINT interrupts go straight to
their hart.

![Interrupt sources, router and harts](../assets/figures/interrupt_fabric.png)

## NPU

The NPU works on vectors and weights in its own RAM. While it runs, the harts cannot use that RAM.

![NPU engine, registers and RAM](../assets/figures/npu_datapath.png)

## Debug

The Debug Module is reached over JTAG. It halts and resumes the harts, and keeps its data and program
buffer in shared RAM.

![Path from the debug probe to the harts](../assets/figures/debug_path.png)

## Register flow

Each block has one hand-written SystemRDL file in `hdl/common/regs/rdl/`. A width, an access code,
a reset value or a description is written only there. The generators derive from it:

- the VHDL packages in `hdl/common/regs/vhdl/` and the C headers in `software/include/regs/`;
- `MemoryMap.vhd` and `MemoryMap.h`;
- the register chapters of the TRM.

Never edit these by hand. After a change to a `.rdl` file, run `tools/bin/bazel run //:regs` and
review `git status`.

All blocks but IRQROUTER decode their registers with the shared module `periph_regs`; the
`CLAIM` word of IRQROUTER is outside the address window of the module. The Debug Module also has a
`.rdl` file, but it is on the debug bus and not a peripheral. For CLINT, MUTEX, PWRCTRL and
PINMUX, the number of registers depends on the number of harts, locks or pads, so their packages
hold functions instead of constant tables.

| Test (`//platform/common:`) | Fails when |
|---|---|
| `rdl_vhdl_pkg_test` | A tracked VHDL package differs from a fresh one by a byte |
| `rdl_pkg_vs_legacy_test` | A value differs from the constants recorded before the change to SystemRDL |
| `rdl_vs_vhdl_<block>_test` | The decode in the VHDL does not match the description |
| `regs_headers_identity_test`, `regs_headers_compile_test` | A C header is out of date or does not compile |

More: [the register sources](../hdl/common/regs/README.md), [the module
`periph_regs`](../hdl/common/regs/REGFILE.md), [the SystemRDL tools](../tools/rdl/README.md) and
[how to add a peripheral](new_chip.md#add-a-peripheral).
