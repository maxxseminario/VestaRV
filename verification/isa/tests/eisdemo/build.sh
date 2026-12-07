#!/bin/bash
# build.sh : hand build of rv32ui-p-eisdemo (eisdemo.S + eisdemo_main.c + software/dpv eis_demod, eis_cal)
# into build/eisdemo and rcf_k74 (flash header, 22-char name), as tests/sardco/build.sh.
# Tile ISA rv32iac_zmmul (the tiles keep the multiplier since fp23b; no divider).
#   NAME=rv32ui-p-eisneg tests/eisdemo/build.sh -DEIS_NEG    the negative control (reference one sample late)
set -e
cd "$(dirname "$0")/../.."
NAME=${NAME:-rv32ui-p-eisdemo}
D=build/$NAME; mkdir -p $D
SW=../../software/dpv
M="-march=rv32iac_zmmul_zicsr -mabi=ilp32"
CF="$M -Os -std=c99 -Wall -Werror -fno-tree-loop-distribute-patterns -ffunction-sections -fdata-sections -mno-relax -I$SW -Itests/eisdemo $*"
python3 tests/eisdemo/gen_expected.py > $D/eisdemo_expected.h
cmp -s $D/eisdemo_expected.h tests/eisdemo/eisdemo_expected.h || { echo "eisdemo_expected.h is stale: rerun gen_expected.py"; exit 1; }
riscv-none-elf-gcc $M -static -mcmodel=medany -fvisibility=hidden -nostdlib -nostartfiles -DNHARTS=5 -mno-relax \
  -I../env/p -I./macros/scalar -I../../platform/myshkin/gcc/lib/include -c tests/eisdemo/eisdemo.S -o $D/eisdemo.o
for f in tests/eisdemo/eisdemo_main.c $SW/eis_demod.c $SW/eis_cal.c; do
  riscv-none-elf-gcc $CF -c $f -o $D/$(basename $f .c).o
done
riscv-none-elf-gcc $M -static -nostdlib -nostartfiles -mno-relax -Wl,--gc-sections -T tests/eisdemo/link_eisdemo.ld \
  $D/eisdemo.o $D/eisdemo_main.o $D/eis_demod.o $D/eis_cal.o -lgcc -o $D/$NAME
riscv-none-elf-objdump -d $D/$NAME > $D/$NAME.dump
! grep -qE '\s(div|divu|rem|remu)\s' $D/$NAME.dump || { echo "hw div"; exit 1; }
riscv-none-elf-size $D/$NAME
riscv-none-elf-nm -S --size-sort $D/$NAME | grep -iE ' t | r ' | tail -12
make -s $D/$NAME.rcf
mkdir -p rcf_k74; rm -f rcf_k74/*$NAME.rcf; cp $D/$NAME.rcf rcf_k74/
./flash_prepend.sh "rcf_k74/$NAME.rcf" | tail -1
ls rcf_k74/*$NAME.rcf
