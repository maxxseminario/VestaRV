#!/bin/bash
# build.sh : hand build of rv32ui-p-afegate (afegate.S + afegate_main.c) into build/afegate and rcf_k74
# (flash header, 22-char name), as tests/dpvrate/build.sh. Tile ISA rv32iac, no hw mul/div.
set -e
cd "$(dirname "$0")/../.."
D=build/afegate; mkdir -p $D
NAME=${NAME:-rv32ui-p-afegate}
M="-march=rv32iac_zicsr -mabi=ilp32"
CF="$M -Os -std=c99 -Wall -Werror -ffunction-sections -fdata-sections -mno-relax $*"
riscv-none-elf-gcc $M -static -mcmodel=medany -fvisibility=hidden -nostdlib -nostartfiles -DNHARTS=5 -mno-relax \
  -I../env/p -I./macros/scalar -I../../platform/myshkin/gcc/lib/include -c tests/afegate/afegate.S -o $D/afegate.o
riscv-none-elf-gcc $CF -c tests/afegate/afegate_main.c -o $D/afegate_main.o
riscv-none-elf-gcc $M -static -nostdlib -nostartfiles -mno-relax -Wl,--gc-sections -T tests/afegate/link_afegate.ld \
  $D/afegate.o $D/afegate_main.o -lgcc -o $D/$NAME
riscv-none-elf-objdump -d $D/$NAME > $D/$NAME.dump
! grep -qE '\s(mul|mulh|mulhu|mulhsu|div|divu|rem|remu)\s' $D/$NAME.dump || { echo "hw mul/div"; exit 1; }
riscv-none-elf-size $D/$NAME
make -s $D/$NAME.rcf
mkdir -p rcf_k74; rm -f rcf_k74/*$NAME.rcf; cp $D/$NAME.rcf rcf_k74/
./flash_prepend.sh "rcf_k74/$NAME.rcf" | tail -1
ls rcf_k74/*$NAME.rcf
