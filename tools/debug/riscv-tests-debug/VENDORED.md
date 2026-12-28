# Origin of this directory and local changes

A copy of the `debug/` directory of [riscv-tests](https://github.com/riscv-software-src/riscv-tests), with a few
VestaRV changes. Read this before you change a file here. How to run the suite: [`README.md`](README.md).

## Origin

Added on 2026-04-19 and moved here on 2026-08-10 without a content change. **The upstream commit was not recorded and
cannot be recovered**: the copy has no version file. The commits named in `hifive1_excludes.yaml` belong to an
upstream exclusion list. They show only that the copy is not older than they are. If you sync the suite again, record
the upstream commit here.

## Local changes

Each change is marked `VESTARV LOCAL DELTA` in the file. MD5 of the originals: `testlib.py`
`95c267a4ca992bb8a072171978e7c767`, `targets.py` `1a0dcc96764386bc17120c9a1d2ce89c`.

1. **`testlib.py`, Spike flags.** `Spike.__init__` has three new arguments. Their defaults give the upstream command
   line unchanged.

   | Argument | Default | Why VestaRV needs it |
   |---|---|---|
   | `dm_auth` | `True` | Upstream always passes `--dm-auth`. VestaRV has no `authdata` register and reports itself authenticated |
   | `sba_bits` | `64` | Upstream always passes `--dm-sba 64`. VestaRV has no system bus access; 0 passes `--dm-sba 0` |
   | `priv` | `None` | Without `--priv m` Spike reports `misa` with S and U, and `CheckMisa` fails |

2. **`testlib.py`, server timeout.** `Openocd.command()` waits for the target's `server_timeout_sec`. Upstream uses the
   30 s default of pexpect, which is too short for OpenOCD to examine 18 harts.
3. **`targets.py`, `encoding.h`.** Upstream includes it from `../env`, which was not copied. The include path is now
   `verification/env`, derived from the location of the file. Do not add a second copy of the header.
4. **`targets/VestaRV/`** is entirely local; leave it alone in a sync.

   | File | Contents |
   |---|---|
   | `vesta_castalia.cfg` | OpenOCD, all harts in one SMP group: the thread view |
   | `vesta_castalia_nosmp.cfg` | OpenOCD, independent harts. Use it to halt one hart, and for anything in the private TCM of a tile |
   | `vesta_argus.cfg`, `vesta_argus_nosmp.cfg` | The same for Argus |
   | `vesta_castalia.py`, `vesta_argus.py` | Targets: start the simulation bridge and describe the chip |
   | `vesta_castalia.lds` | Linker script of the test programs |
   | `vesta_excludes.yaml` | Tests that the hardware cannot run. Used for VestaRV and for the Spike baseline, so both are scored on the same set |

   - The two forms do not replace each other. In the thread view gdb sends memory accesses to hart 0, so a
     breakpoint set on hart 2 lands in the TCM of hart 0.
   - The Argus `.cfg` files are derived from the Castalia ones by changing `NHARTS`, the IDCODE and the name. Edit the
     Castalia file and derive again.

5. **`.gitignore`** covers the test programs that the suite builds in this directory.

## Known faults in upstream files

Not used by VestaRV, and left as they are:

- `openocd.py` calls `parsed.target`, a string, as a function and stops with a `TypeError`.
- `targets/RISC-V/spike64-2-rtos.py` names `spike-rtos.cfg`, which does not exist.

## Running it for VestaRV

- Start the harness from this directory: the paths of `programs/` and `bin/` are relative to it.
- Set `RISCV_TESTS_DEBUG_GCC` and `RISCV_TESTS_DEBUG_GDB`, or `--gcc` and `--gdb`: the toolchain prefix here is
  `riscv-none-elf-`.
- Use a plain CPython with `pexpect` and `PyYAML`, in a shell that has not sourced `cdspaths.sh`.

Keep other tools out of this directory, so that a sync cannot delete them.
