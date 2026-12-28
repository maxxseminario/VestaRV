# Implementations

One folder per chip or board built from VestaRV. The [generator](../platform/common/README.md) in
`platform/common/` produces all of them except Myshkin, which uses the frozen one in `platform/myshkin/`.

| Directory | Chip |
|---|---|
| [`asic/castalia/`](asic/castalia/README.md) | Five-hart reference MCU, 65 nm |
| [`asic/argus/`](asic/argus/README.md) | 18-hart teaching chip |
| [`asic/myshkin-2025-11/`](asic/myshkin-2025-11/README.md) | Single-core tape-out, 65 nm, November 2025, validated in silicon |
| [`asic/example-chip/`](asic/example-chip/README.md) | Starting point for a new ASIC |
| [`fpga/nexys-video-1hart/`](fpga/nexys-video-1hart/README.md) | One hart on a Digilent Nexys Video |
| [`fpga/nexys-video-castalia/`](fpga/nexys-video-castalia/README.md) | Castalia, five harts, on a Digilent Nexys Video |
| [`fpga/bringup/`](fpga/bringup/README.md) | Boot from SPI flash and the generated FPGA top level |
| [`fpga/synth/`](fpga/synth/README.md) | Out-of-context Vivado synthesis and clock sources |

## Build

From the repo root:

```sh
sh tools/get_bazel.sh
tools/bin/bazel run   //:generate -- --config <file> --out <dir>    # any configuration
tools/bin/bazel build //platform/common:chip_artifacts_castalia     # in the sandbox; the gates check these targets
```

The Cadence flows (Genus, Innovus, Pegasus, Xcelium) run outside Bazel, after `source cdspaths.sh`.

## Adding an implementation

- Name an ASIC folder `<chip>` or `<chip>-<year>-<month>`, and an FPGA folder `<board>-<variant>`.
- Give it a `README.md` with target, peripherals, memory, constraints and build notes. Add `docs/`, `config/`,
  `images/`, `specifications/` or `bitstreams/` as needed.
- A new ASIC is a new generator configuration: [`asic/example-chip/`](asic/example-chip/README.md).
- A new board starts from a copy of an existing one:
  [Porting to another board](fpga/nexys-video-1hart/README.md#porting-to-another-board).
