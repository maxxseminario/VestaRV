#!/usr/bin/env bash
# VestaRV: gate count of the sky130 chip, config/sky130_mcu.json: VHDL -> Verilog -> sky130_fd_sc_hd cells.
# Usage: synth_chip.sh STANDARD_CELL_LIB SRAM_LIB OUTPUT_DIR, with the Liberty files of sky130_fd_sc_hd and
# sky130_sram_2kbyte_1rw1r_32x512_8. Needs GHDL and Yosys; the DFFRAM macro stays an empty box, without an area.
# First build the file list and the ROM image:
#   tools/bin/bazel build //verification/opensource_sim/sky130_mcu:files //software/bootrom_mp:rom_rcf
set -euo pipefail

[ $# -eq 3 ] || { sed -n '3,4p' "$0" >&2; exit 2; }
export CELL_LIB="$(realpath "$1")" SRAM_LIB="$(realpath "$2")"
mkdir -p "$3"
out="$(realpath "$3")"
repo="$(realpath "$(dirname "$0")/../..")"

read -r -a ghdl_flags <<< "--std=08 -fsynopsys -frelaxed ${GHDL_FLAGS:-}"
mapfile -t files < <(sed "s|^|$repo/|" "$repo/bazel-bin/verification/opensource_sim/sky130_mcu/files.f")

# The ROM entity reads rom.rcf in the current directory
cd "$out"
cp -fL "$repo/bazel-bin/software/bootrom_mp/rom.rcf" .
"${GHDL:-ghdl}" -a "${ghdl_flags[@]}" "${files[@]}"
"${GHDL:-ghdl}" --synth "${ghdl_flags[@]}" --latches --out=verilog MCU > ghdl.v

# GHDL writes a latch without its enable, as "always @(enable) q <= d", which Yosys would turn into a wire.
# Yosys also accepts neither the escaped port names nor the assertions.
sed -E -e 's/^  always @\((n[0-9]+)\)$/  always @* if (\1)/' -e 's/\\([A-Za-z0-9_]+)\\/\1 /g' -e 's/\$fatal\(.*\);/begin end/' ghdl.v > MCU.v

"${YOSYS:-yosys}" -q -l yosys.log -c "$repo/kits/sky130/synth_chip.tcl"
tail -n +2 stat_flat.txt
