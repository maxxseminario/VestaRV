# Register sources

| Path | Contents |
|---|---|
| `rdl/` | SystemRDL descriptions, written by hand: one `<block>.rdl` per peripheral, `vesta_udp.rdl` and the chip map `castalia.rdl`. They are the authority |
| `vhdl/` | The generated `<block>_regs_pkg.vhd` packages. Tracked, because Genus, Xcelium and GHDL read the tree directly |
| `templates/` | Skeleton block for a new peripheral |
| [`REGFILE.md`](REGFILE.md) | `periph_regs`, the shared register file that the packages drive |

**Never edit `vhdl/` by hand**: `//platform/common:rdl_vhdl_pkg_test` fails on any difference. Regenerate:

```sh
tools/bin/bazel run //platform/common/python:rdl_vhdl_pkgs      # vhdl/
tools/bin/bazel run //platform/common/python:rdl_regs_headers   # software/include/regs/
```

Compile a package before the entity that uses it. Every block except IRQROUTER and DEBUG decodes through
`periph_regs`.

Toolchain, gates and how to add a peripheral: [`tools/rdl/README.md`](../../../tools/rdl/README.md).
