#!/bin/bash
# build.sh [EXTRA_CFLAGS...] : hand build of rv32ui-p-dpvrat (dpvrat.S + dpvrat_main.c + software/dpv)
# into build/dpvrate and rcf_k74 (flash header, 22-char name). Tile ISA rv32iac, no hw mul/div.
set -e
cd "$(dirname "$0")/../.."
D=build/dpvrate; mkdir -p $D
NAME=${NAME:-rv32ui-p-dpvrat}
SW=../../software/dpv
M="-march=rv32iac_zicsr -mabi=ilp32"
CF="$M -Os -std=c99 -Wall -Werror -ffunction-sections -fdata-sections -mno-relax -I$SW $*"
riscv-none-elf-gcc $M -static -mcmodel=medany -fvisibility=hidden -nostdlib -nostartfiles -DNHARTS=5 -mno-relax \
  -I../env/p -I./macros/scalar -I../../platform/myshkin/gcc/lib/include -c tests/dpvrate/dpvrat.S -o $D/dpvrat.o
RF=${RF_SRC:-$SW/dpv_rf.c}; SEQ=${SEQ_SRC:-$SW/dpv_seq.c}
for f in tests/dpvrate/dpvrat_main.c $RF $SEQ $SW/sar_cal.c $SW/dpv_cal.c; do
  riscv-none-elf-gcc $CF -c $f -o $D/$(basename $f .c).o
done
riscv-none-elf-gcc $M -static -nostdlib -nostartfiles -mno-relax -Wl,--gc-sections -T tests/dpvrate/link_dpvrat.ld \
  $D/dpvrat.o $D/dpvrat_main.o $D/$(basename $RF .c).o $D/$(basename $SEQ .c).o $D/sar_cal.o $D/dpv_cal.o -lgcc -o $D/$NAME
riscv-none-elf-objdump -d $D/$NAME > $D/$NAME.dump
! grep -qE '\s(mul|mulh|mulhu|mulhsu|div|divu|rem|remu)\s' $D/$NAME.dump || { echo "hw mul/div"; exit 1; }
riscv-none-elf-size $D/$NAME
make -s $D/$NAME.rcf
mkdir -p rcf_k74; rm -f rcf_k74/*$NAME.rcf; cp $D/$NAME.rcf rcf_k74/
./flash_prepend.sh "rcf_k74/$NAME.rcf" | tail -1
ls rcf_k74/*$NAME.rcf
