# Myshkin errata checks

Directed tests for the errata of the Myshkin core and peripherals. Nothing here writes to `hdl/myshkin` or to the
tape-out tree.

| Script | Runs | On |
|---|---|---|
| `run.sh <dir>` | `errata.S` on a bare core, with and without a clock freeze | `hdl/myshkin`, or `MYSHKIN_RTL=<tape-out tree>/hdl/MCU` |
| `TEST=clock_mux run.sh <dir>` | `clock_mux_tb.vhd`: short pulses when a clock select is taken back early | As above |
| `chip.sh <dir> behavioral [hdl]` | `errata.S -DCHIP` on the whole chip | Fabricated RTL |
| `chip.sh <dir> innovus` | The same, about 14 minutes | Tape-out netlist with SDF |
| `uart_rx.sh <dir>` | `uart_rx_tb.v`: a start edge at every phase of SMCLK, about 10 seconds | Tape-out netlist with SDF |

`TEST` and `RUN` select another program for `chip.sh <dir> <kind>`:

| Setting | Program | Subject |
|---|---|---|
| `TEST=flash` | `errata_flash.S` | A CSR read-modify-write executed from flash |
| `TEST=flash_irq RUN="9 ms"` | `errata_flash_irq.S` | `IRQCR` after the boot ROM; an interrupt during execution from flash. Needs the time limit |
| `TEST=periph RUN="180 ms"` | `errata_periph.S` | SPI, UART, TIMER and I2C flags, I2C reads, clocks, reserved encodings, nested interrupts. About 40 minutes on the netlist |
| `TEST=i2c RUN="60 ms"` | `errata_i2c.S` | I2C master: slave that holds SCL low, NACK, lost arbitration; compressed shifts with bit 12 set |
| `TEST=lib RUN="20 ms"` | `lib_test.c`, `behavioral` only | The C library: `RVISR`, sleep, two interrupts in turn, watchdog. `LIBROOT=<tree>` takes it from another checkout |

## What it needs

`chip.sh` and `uart_rx.sh` need the Myshkin tape-out tree, which is not in this repository. `hdl/myshkin` has fixes made
after tape-out, so only the tape-out tree shows what was fabricated.

The mask image is `ip/rom_hvt_pg/rom_hvt_pg_tmax.rcf` in that tree. The file `rom_hvt_pg_verilog.rcf`, which the ROM
model opens, was later overwritten with a different image; `chip.sh` swaps both.

## Reading the results

- The program reports on the `a0` port: a marker `A5A50000+n`, then result `n`. The comment at each `PUT n` in
  `errata_periph.S` and `errata_i2c.S` gives the value of a chip without the defect. Lines marked "workaround" use the
  same setup.
- `lib_test.c` passes when it ends with `600D0001` and each result has the value in its comment.
- With the five `errata_i2c.S` defects corrected in the RTL, results 0 to 20 are good and the core halts at 21.
- The last step of `errata_periph.S` stops MCLK, so `a0` stays at `600D0001`. `LAST=1` (divider back to 1) or
  `LAST=2` (`SMCLKOFF`) selects the step.
- `DEFS` takes `-DSLAVE` (SPI slave only), `-DSHORT` (clocks and encodings only) or `-DFIRST=k` (one nested interrupt,
  k cycles after the first).

On the netlist, `periph` results 0 to 18, `-DFIRST=k` and `flash_irq` ran with timing checks. The sweeps from result 19
on place edges inside setup and hold windows, so they need `XRUN_OPTS=-notimingchecks`. `i2c` gives the same results on
RTL and netlist, with and without timing checks. `clock_mux` and `LAST=1` ran on the RTL only.

Do not edit `chip.sh` while it runs: bash reads the script as it goes.
