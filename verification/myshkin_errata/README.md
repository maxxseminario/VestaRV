# verification/myshkin_errata: Myshkin errata checks

Directed checks of the Myshkin core and peripheral errata. Nothing here writes to `hdl/myshkin`
or to the Myshkin tape-out tree.

| Script | Runs | Reference |
|---|---|---|
| `run.sh <dir>` | `errata.S` on a bare core, without and with a clock freeze | `hdl/myshkin`, or `MYSHKIN_RTL=<tape-out tree>/hdl/MCU` for the fabricated RTL |
| `chip.sh <dir> behavioral [hdl]` | `errata.S -DCHIP` on the whole chip through the original `riscv_tb` | Fabricated RTL |
| `chip.sh <dir> innovus` | The same on `MCU.xsim.v` with the sign-off SDF, about 14 minutes | Tape-out netlist |
| `TEST=flash chip.sh <dir> <kind>` | `errata_flash.S`: a CSR read-modify-write executed from flash | As above |
| `TEST=flash_irq RUN="9 ms" chip.sh <dir> <kind>` | `errata_flash_irq.S`: `IRQCR` after the boot ROM, and an interrupt during execution from flash | As above |
| `TEST=periph RUN="180 ms" chip.sh <dir> <kind>` | `errata_periph.S`: SPI, UART, TIMER and I2C flags, I2C reads, clocks, reserved encodings, nested interrupts | As above |
| `TEST=i2c RUN="60 ms" chip.sh <dir> <kind>` | `errata_i2c.S`: the I2C master with a slave that holds SCL low, its NACK flag, lost arbitration, and compressed shifts with bit 12 set | As above |
| `TEST=lib RUN="20 ms" chip.sh <dir> behavioral` | `lib_test.c`: the C library of `platform/myshkin/gcc/lib` and `software/commune`: `RVISR`, sleep and wake, two interrupt sources in turn, watchdog registers. `LIBROOT=<tree>` takes the library from another checkout | Fabricated RTL |
| `uart_rx.sh <dir>` | `uart_rx_tb.v`: the start edge of a byte at every phase of SMCLK, on UART0 alone, about 10 seconds | Tape-out netlist and SDF |
| `TEST=clock_mux run.sh <dir>` | `clock_mux_tb.vhd`: short pulses when a clock select is taken back early, and none after four periods | As for `run.sh` |

`lib_test.c` passes when it ends with `600D0001` and each result has the value in its comment.

`chip.sh` needs the Myshkin tape-out tree (fabricated RTL, IP, netlist, SDF), which is not in this
repository. `hdl/myshkin` carries fixes made after tape-out, so only the tape-out RTL and netlist
show what was fabricated; `hdl/myshkin` serves as the control for those fixes.

The mask image is `ip/rom_hvt_pg/rom_hvt_pg_tmax.rcf` in the tape-out tree, from the ROM compiler
run of 2025-11-18. `ip/rom_hvt_pg/rom_hvt_pg_verilog.rcf` was later overwritten with a different
image, and the behavioral ROM model opens it by absolute path, so `chip.sh` swaps both.

The chip program reports through the `a0` port: a marker `A5A50000+n`, then signature word `n`.
In `errata_periph.S` and `errata_i2c.S` the comment at each `PUT n` gives the value of a chip without the defect, and the
lines marked "workaround" use the same setup. In a copy of the RTL with the
five `errata_i2c.S` defects corrected, results 0 to 20 are the good values and the core halts at 21.
The last step of `errata_periph.S` stops MCLK, so `a0` stays at `600D0001`.
Options: `LAST=1` (divider back to /1) or `LAST=2` (`SMCLKOFF`) selects that step, and `DEFS` takes
`-DSLAVE` (SPI slave checks only), `-DSHORT` (clock and encoding checks only) or `-DFIRST=k` (one
nested interrupt, `k` cycles after the first). `errata_flash_irq.S` stops in its third pass, so it needs
the `RUN` limit.

On the netlist, results 0 to 18, `-DFIRST=k` and `flash_irq` were run with the timing checks on. The edge
sweeps that start at result 19 place edges inside setup and hold windows, which spreads X, so all results
from 19 on were run with `XRUN_OPTS=-notimingchecks`. `clock_mux` and the MCLK stop of `LAST=1` were run
on the RTL only. The `periph` netlist run takes about 40 minutes.

`TEST=i2c` gives the same results on the RTL and on the netlist, with and without the timing checks.

Do not edit `chip.sh` while it runs: bash reads the script as it goes.
