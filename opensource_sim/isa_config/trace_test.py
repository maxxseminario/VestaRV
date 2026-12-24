#!/usr/bin/env python3
"""VestaRV: the core with its instruction tracer on.

Builds the core with TRACE_ENABLE true, runs the short program in trace_tb.vhd, and compares the
trace with the instructions, register writes and memory accesses that the program must make.
"""

import argparse
import os
import subprocess
import sys
import tempfile

HEADER = '# vesta_tracer TRACE_ENABLE=true trace hart=00'

# Records without hart and cycle: R pc instruction rd value, M direction address size data.
EXPECTED = [
    'R 00000000 00500293 05 00000005',  # li   t0, 5
    'R 00000004 00700313 06 00000007',  # li   t1, 7
    'R 00000008 006283b3 07 0000000c',  # add  t2, t0, t1
    'R 0000000c 08702023 00 00000000',  # sw   t2, 0x80(zero)
    'M S 00000080 4 0000000c',
    'R 00000010 08002503 0a 0000000c',  # lw   a0, 0x80(zero)
    'M L 00000080 4 0000000c',
    'R 00000014 0505 0a 0000000d',      # c.addi a0, 1
    'R 00000016 0001 00 00000000',      # c.nop
    'R 00000018 00528463 00 00000000',  # beq  t0, t0, 0x20
    'R 00000020 025545b3 0b 00000002',  # div  a1, a0, t0
    'R 00000024 08000693 0d 00000080',  # li   a3, 0x80
    'R 00000028 0056a62f 0c 0000000c',  # amoadd.w a2, t0, (a3)
    'M L 00000080 4 0000000c',
    'M S 00000080 4 00000011',
    'R 0000002c 0eb02e23 00 00000000',  # sw   a1, 0xfc(zero)
    'M S 000000fc 4 00000002',
]


def ghdl(args, work):
    run = subprocess.run(args, cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                         universal_newlines=True)
    if run.returncode:
        sys.exit('%s failed:\n%s' % (' '.join(args[:2]), run.stdout[-4000:]))
    return run.stdout


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--ghdl', required=True)
    parser.add_argument('--files-from', required=True)
    args = parser.parse_args()
    tool = os.path.abspath(args.ghdl)
    os.environ.setdefault('GHDL_PREFIX', os.path.join(os.path.dirname(tool), 'vhdl_libs_v08'))
    with open(args.files_from, encoding='utf-8') as f:
        sources = [os.path.abspath(line.strip()) for line in f if line.strip()]
    work = tempfile.mkdtemp(dir=os.environ.get('TEST_TMPDIR'))

    flags = ['--std=08', '-fsynopsys']
    ghdl([tool, '-a'] + flags + sources, work)
    if 'PROGRAM DONE' not in ghdl([tool, '-r'] + flags + ['trace_tb'], work):
        sys.exit('the program did not finish')

    with open(os.path.join(work, 'trace_h00.trace'), encoding='ascii') as f:
        lines = f.read().splitlines()
    if lines[:1] != [HEADER]:
        sys.exit('the trace starts with %s, expected %s' % (lines[:1], HEADER))
    records = [line.split() for line in lines if not line.startswith('#')]
    records = [' '.join(r[:1] + r[3:]) for r in records]
    if records != EXPECTED:
        print('expected:', *EXPECTED, 'traced:', *lines, sep='\n')
        sys.exit('the trace does not match the program')
    print('%d trace records match the program' % len(records))


if __name__ == '__main__':
    main()
