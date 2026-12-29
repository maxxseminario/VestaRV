# SystemRDL toolchain

The descriptions in `hdl/common/regs/rdl/` are the register map of every peripheral. The TRM tables, `MemoryMap.h`,
`MemoryMap.vhd`, `config/MemoryMap.json`, the VHDL register packages and the firmware headers all come from them. Tests
compare each description with the decode in the VHDL. The analog blocks are described in `private/analog/`, which is not
in git.

## Commands

```sh
tools/bin/bazel run  //platform/common/python:rdl_vhdl_pkgs     # hdl/common/regs/vhdl/
tools/bin/bazel run  //platform/common/python:rdl_regs_headers  # software/include/regs/
tools/bin/bazel run  //:regs                                    # both, then the generator
tools/bin/bazel run  //platform/common:rdl_generate             # platform/common/out/rdl/
tools/bin/bazel test //platform/... //tools/rdl:all             # all gates
```

| Path | Contents |
|---|---|
| `hdl/common/regs/` | [Descriptions, generated packages and the skeleton block](../../hdl/common/regs/README.md) |
| `platform/common/config/rdl.json` | Registry: file, address map, template and prefixes of each block |
| `platform/common/python/rdl_model.py` | Loader for the generator |
| `platform/common/python/rdl_{latex,cheader,vhdl,configurator}.py` | Emitters |
| `platform/common/python/rdl_vhdl_pkg.py`, `rdl_cheader_regs.py` | Writers of the two tracked trees |
| `platform/common/python/rdl_legacy_constants.json` | Frozen constants, the reference that does not depend on the `.rdl` |
| `requirements.in`, `requirements_lock.txt` | Pinned Python wheels |

## Changing a register

1. Edit the `.rdl`.
2. Regenerate both tracked trees and commit them with the description.
3. Run the gates. **The RTL is the authority**: if `rdl_vs_vhdl_<block>_test` fails, the description is wrong, unless the
   same commit changes the VHDL.
4. If the layout really changed, update `rdl_legacy_constants.json` too.

`generate.py` still holds the prose, prefixes and instances of a peripheral: base address, vector, clock domain, pins, and
the reset values that differ per instance (GPIO, I2C). It also passes the parameters of `clint`, `mutex_bank`,
`irq_router` and `pwr_ctrl`.

## Adding a peripheral

1. Write `hdl/common/regs/rdl/<name>.rdl` from `hdl/common/regs/templates/`: include `vesta_udp.rdl` and define one
   `addrmap` with `vesta_peripheral` set to the template name (`UARTx`, not `UART0`).
2. Add an entry to `rdl.json` with `"rdl": true` and `"registerSource": "rdl"`.
3. In `generate.py`, declare the `PeripheralTemplate` and call `_rdlRegisters('<NAME>', p)`. A `RegisterTemplate` or
   `BitField` written by hand is rejected.
4. Add a reader to `rdl_vs_vhdl_test.py` and a target to `platform/common/BUILD.bazel`.
5. Add the block to `RTL_PACKAGES` and `_DECODE` in `rdl_vhdl.py`, regenerate, and `use` the package in the entity.
6. Add the package, directly before its entity, to every file list: the BUILD files of the benches,
   `verification/opensource_sim/mcu/defs.bzl`, `verify_stage.py`, the Genus `read_hdl` list and the Xcelium cell lists.

The entity uses `periph_regs` for the bus protocol: [`REGFILE.md`](../../hdl/common/regs/REGFILE.md).

## Rules for descriptions

- Leave reserved bits out; the loader fills the gaps.
- `vesta_access` (`rw r r0 r1 rw0 rw1 w w0 w1`) must agree with `sw`, `hw`, `onwrite` and `singlepulse`, or the
  compilation fails. `woset`, `woclr` and `wot` are all `rw1`.
- `singlepulse` is for one bit. Write a wider command as `sw = w`.
- `vesta_named_values = true` turns enum members into `#define`s; otherwise they are documentation.
- A block with parameters sets `vesta_indexed = true` and may use `{expr}` in names and descriptions; see
  `vesta_udp.rdl`.
- A register that a chip can lack goes inside `` `ifdef `` (`VESTA_IRQR_*`, `VESTA_PWR_*`). **Without any define the
  result must be the default five-hart chip.**
- A package replaces `use work.MemoryMap.all;` in the entity. With both, the duplicate names hide each other.

## Gates

In `//platform/common` unless noted:

| Target | Checks |
|---|---|
| `rdl_vhdl_pkg_test` | The tracked packages are current, and the `migrated` flags match the `use` clauses |
| `rdl_pkg_vs_legacy_test` | The packages against `rdl_legacy_constants.json` |
| `rdl_vs_vhdl_<block>_test` | The description against the decode and reset in the VHDL; blocks with parameters at 1, 5, 18 and 32 harts |
| `rdl_vs_generator_test` | The descriptions against `MemoryMap.json`, and the registry against `generate.py` |
| `regs_headers_{identity,vs_memorymap,compile}_test` | The headers are current, agree with `MemoryMap.h` and compile |
| `rdl_negative_control_test` | Each comparison fails after a change of one token |
| `//tools/rdl:toolchain_smoke_test`, `:peakrdl_export_test` | The pinned wheels work; standard PeakRDL can export the descriptions |

## Pinned packages

The generator stops without `systemrdl-compiler`. Make uses the host `python3` if it can import it, and otherwise the
interpreter of Bazel (`rdl_python.py`). To pin again after a change of `requirements.in`:

```sh
python3.11 -m pip download --only-binary=:all: --dest <dir> -r tools/rdl/requirements.in
# then write name==version --hash=sha256:<sha256sum> for each wheel into requirements_lock.txt
```

`castalia_regs.h` cannot be included together with `software/commune/include/myshkin.h`: 8 macros collide.
