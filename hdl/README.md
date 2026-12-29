# HDL sources

VHDL-2008 RTL of VestaRV. All changes go to `common/`; the Argus and Myshkin trees are frozen.

| Directory | Contents |
|---|---|
| [`common/`](common/README.md) | Core, peripherals, multi-hart fabric, generated top level, benches |
| [`castalia/`](castalia/README.md) | Generated top level, memory map and testbench of Castalia |
| `argus/` | Frozen snapshot of the 18-hart Argus |
| [`myshkin/`](myshkin/README.md) | Frozen snapshot of the single-core tape-out |
| [`fpga/`](fpga/README.md) | FPGA replacements for the ASIC cells |
| [`sky130/`](sky130/README.md) | The same cells on open sky130 macros |

From the repo root, after `sh tools/get_bazel.sh`:

| Test | Covers |
|---|---|
| `//hdl/common/tb:all` | GHDL unit benches |
| `//hdl/common/synth:synth` | Every block can be synthesized |
| `//hdl/common/cdc:cdc_manifest_test` | The synchronizers and the waiver list are unchanged |
| `//verification/opensource_sim:isa_regression` | ISA suites on the core |
| `//tools/python:check_core_readme_test` | The core README names every state and file |
| `//tools/python:check_entity_defaults_test` | Defaults of entity generics agree with the generator |
| `//tools:check_tracer_independence_test` | `vesta_tracer.vhd` derives a retired instruction from its own logic |

`//hdl:vhdl_sources` is every tracked VHDL file in this folder.
