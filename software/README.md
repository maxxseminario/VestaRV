# Firmware

The boot ROM, the debug trampoline and small RAM applications. Bazel fetches the pinned RISC-V compiler and compares
every image with a tracked golden file. Run from the repo root:

```sh
sh tools/get_bazel.sh
tools/bin/bazel build //software/blinky:blinky_flashed_rcf
tools/bin/bazel test  //software/...
```

| Path | Contents |
|---|---|
| `bootrom_mp/` | Mask boot ROM |
| `bootrom/` | Boot ROM with a Forth interpreter |
| `dbg_trampoline/` | Trampoline of the debug module |
| `boottest/` | Checks that a program linked with the generated files starts where the boot ROM jumps |
| `dpv/` | [Electrochemical readout library](dpv/README.md) |
| `commune/` | Shared headers (`include/`) and library code (`src/`) |
| `include/regs/` | Generated register headers |

## Applications

`blinky`, `gpiotoggle`, `looptest`, `slowblink` and `traptest` have the same targets in `//software/<app>`:

| Target | Artifact |
|---|---|
| `<app>_elf`, `_bin`, `_hex`, `_dump` | ELF with debug symbols, raw binary, Intel HEX, disassembly |
| `<app>_rcf` | Image for the VHDL testbench |
| `<app>_flashed_rcf` | The same with the headers of the SPI-flash protocol |
| `<app>_flashed_rcf_test` | Compares it with `<app>/testdata/<app>_flashed_rcf_golden.txt` |

An application starts at `0x8200`, where the boot ROM jumps. The linker memory definitions are in
`platform/myshkin/gcc/lib/linker/`. `//implementations/fpga/bringup:<app>_flash_boot` boots each one from a flash model
through the real ROM and checks what it does; the golden tests compare bytes only.

To simulate one under Xcelium, copy the flashed image to `verification/isa/rcf/`, pad its name on the left with `x` to
22 characters, and set `RCF_FILE` in the testbench ([`hdl/myshkin/tb/`](../hdl/myshkin/tb/)):

```vhdl
constant RCF_FILE : string := "../../../verification/isa/rcf/xxxxxxxblinky.rcf";
```

## Boot ROM and trampoline

| Target | Purpose |
|---|---|
| `//software/bootrom_mp:rom_rcf` | The ROM image |
| `//software/bootrom_mp:flashboot_{elf,bin,hex,dump,rcf}` | Its intermediate files |
| `//software/bootrom_mp:rom_rcf_reproducibility_test` | Compares the rebuilt ROM with its golden file |
| `//software/dbg_trampoline:dbg_trampoline_words_test` | Compares the trampoline words with their golden file |
| `//tools/cosim:check_dbg_trampoline_test` | Compares them with the copy in `hdl/common/debug_module.vhd` |

## New application

```sh
make -C software new PROJECT=my-app          # src/, include/, main.c, start.S
make -C software new PROJECT=my-boot TYPE=rom
```

Copy [`blinky/BUILD.bazel`](blinky/BUILD.bazel) and add a `firmware_image_test` with a tracked golden file. A golden
file is named `*_golden.txt`, because `*.rcf` is ignored by git; commit it together with the firmware change.

A host `riscv-none-elf-` toolchain is needed only outside Bazel: [`tools/build/`](../tools/build/README.md).
