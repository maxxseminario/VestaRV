#!/bin/bash
# usage: uart_rx.sh <workdir>
# Counts the bytes that UART0 of the Myshkin tape-out netlist receives wrong, over all phases of a 20 MHz SMCLK,
# with the sign-off SDF and the timing checks off. Good is 2500 of 2500.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
T="${MYSHKIN_ROOT:-$HOME/chips/myshkin}"
mkdir -p "$1" && cd "$1" || exit 2
set +u; source "$REPO/tools/source_cdspaths.sh" >/dev/null; set -u
/usr/bin/python3.6 "$HERE/uart_rx_cut.py" "$T/innovus/out/MCU.xsim.v" "$T/innovus/out/MCU.sdf" || exit 1
CELLS="${VESTA_STDCELL_MODEL:?is not set; add it to cdspaths.sh, see cdspaths.example.sh}"
for BIT in 800 801 805; do
    xrun -q -timescale 1ns/1ps -notimingchecks -define BIT=$BIT.0 -v200x -access +r -top uart_rx_tb -maxdelays \
        "$HERE/uart_rx_tb.v" uart0.v "$CELLS" -l run_$BIT.log >/dev/null 2>&1
    grep -E 'UART_RX|\*[EF],' run_$BIT.log
done
