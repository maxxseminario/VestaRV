"""VestaRV: check that a program linked with a chip's generated files starts where the boot ROM jumps.

The expected address comes from the source of the boot ROM, and the disassembly of the built ROM
must agree. The generated files must give one program start and regions that do not overlap.
"""

import argparse
import re
import struct
import sys


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def romEntry(start, header, dump):
    """The address the boot ROM jumps to when the image publishes no entry of its own"""
    name = re.search(r'^boot_default_entry:\n(?:(?!\s*j\s).*\n)*\s*j\s+(\w+)', start, re.M).group(1)
    source = int(re.search(r'^#define\s+%s\s+\(?(0x[0-9A-Fa-f]+)' % name, header, re.M).group(1), 16)
    jump = re.search(r'<boot_default_entry\+\w+>.*\sj\s+([0-9a-f]+)', dump)
    if int(jump.group(1), 16) != source:
        raise SystemExit('the built boot ROM jumps to 0x%s, its source says 0x%X' % (jump.group(1), source))
    return source


def main():
    p = argparse.ArgumentParser()
    for name in ('rom-source', 'rom-header', 'rom-dump', 'elf', 'memory-x', 'periph-x', 'periph-s', 'memorymap-h'):
        p.add_argument('--' + name, required=True)
    args = p.parse_args()
    errors = []

    def same(what, value, expected):
        if value != expected:
            errors.append('%s is 0x%X and not 0x%X' % (what, value, expected))

    entry = romEntry(read(args.rom_source), read(args.rom_header), read(args.rom_dump))

    # The linked program
    with open(args.elf, 'rb') as f:
        same('the entry of the program', struct.unpack_from('<I', f.read(), 24)[0], entry)

    # The start address in each generated file
    header = read(args.memorymap_h)
    periph = read(args.periph_x)

    def number(name):
        return int(re.search(r'#define %s\s+\((\w+)\)' % name, header).group(1), 0)

    same('RAM_PROGRAM_START_ADDRESS', number('RAM_PROGRAM_START_ADDRESS'), entry)
    same('RamProgramStartAddress', int(re.search(r'#define RamProgramStartAddress\s+(\w+)', read(args.periph_s)).group(1), 0), entry)
    same('__RamProgramStartAddress', int(re.search(r'__RamProgramStartAddress\s*= (\w+);', periph).group(1), 0), entry)
    if '__InterruptHandlerAddress' in periph:
        errors.append('periph.x defines an interrupt handler that does not exist')

    # The regions: name -> (first address, address after the last)
    regions = {}
    for name, origin, length in re.findall(r'^\s*(\w+)[^:\n]*: ORIGIN = (\w+), LENGTH = (\w+)', read(args.memory_x), re.M):
        regions[name] = (int(origin, 0), int(origin, 0) + int(length, 0))
    ram_end = number('RAM_START') + number('RAM_SIZE')
    vectors = number('INTERRUPT_VECTOR_TABLE_START')
    same('the start of the vectors', regions['vectors'][0], vectors)
    same('the end of the vectors', regions['vectors'][1], vectors + number('INTERRUPT_VECTOR_TABLE_SIZE'))

    # RAM_NOT_MUXED and SRAMnn are other names for RAM, and VECTn for a part of the vectors
    aliases = [n for n in regions if n == 'RAM_NOT_MUXED' or re.match(r'SRAM\d+$', n)]
    for name in ['RAM'] + aliases:
        same('the start of ' + name, regions[name][0], entry)
        same('the end of ' + name, regions[name][1], ram_end)
    ordered = sorted((r, n) for n, r in regions.items() if n not in aliases and not re.match(r'VECT\d+$', n))
    for (low, low_name), (high, high_name) in zip(ordered, ordered[1:]):
        if low[1] > high[0]:
            errors.append('%s overlaps %s' % (low_name, high_name))

    print('\n'.join(errors) or 'OK: the boot ROM and the program agree on 0x%X' % entry)
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
