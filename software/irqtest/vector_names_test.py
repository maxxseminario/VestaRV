"""VestaRV: the vector names of a generated MemoryMap.h against the IRQB_ constants of its RTL.

Every named vector exists in the RTL with the same number, every vector has a number name, and
MCU.ld places all of them. Arguments: MemoryMap.h, MemoryMap.vhd, MCU.ld.
"""

import re
import sys

# Header name: RTL name, where they are not the same
RTL_NAMES = {
    'MSIP': 'CLINT_MSIP',
    'MTIP': 'CLINT_MTIP',
    'MEIP': 'EXT_MEIP',
    'SYSTEM': 'SYS_WDT',
    'TIMER0': 'TIM0',
    'TIMER1': 'TIM1',
    'NPU': 'NPU0',
}


def main():
    header, rtl, script = [open(p).read() for p in sys.argv[1:4]]
    names = dict((n, int(v)) for n, v in re.findall(r'#define IRQ_(\w+)_VECTOR\s+(\d+)', header))
    names.pop('LAST_POPULATED', None)
    constants = dict((n, int(v)) for n, v in re.findall(r'constant IRQB_(\w+)\s*: natural := (\d+);', rtl))
    count = int(re.search(r'constant NUM_IRQS\s*: natural := (\d+);', rtl).group(1))
    errors = []

    for name, vector in sorted(names.items()):
        if name.isdigit():
            if int(name) != vector:
                errors.append('IRQ_%s_VECTOR is %d' % (name, vector))
            continue
        want = RTL_NAMES.get(name, name)
        first = [v for n, v in constants.items() if n == want or n.startswith(want + '_')]
        if not first or min(first) != vector:
            errors.append('IRQ_%s_VECTOR is %d, but the RTL has %s' % (name, vector, min(first) if first else 'no such interrupt'))

    for name in ('MSIP', 'MTIP', 'MEIP'):
        if name not in names:
            errors.append('IRQ_%s_VECTOR is missing' % name)

    last = re.search(r'#define LAST_POPULATED_IRQ_VECTOR\s+(\d+)', header)
    if not last or int(last.group(1)) != count - 1:
        errors.append('LAST_POPULATED_IRQ_VECTOR is not %d' % (count - 1))

    for vector in range(count):
        if str(vector) not in names:
            errors.append('IRQ_%d_VECTOR is missing' % vector)
        if 'KEEP(*(.__interrupt_vector_%d))' % vector not in script:
            errors.append('MCU.ld does not place vector %d' % vector)

    print('\n'.join(errors) or 'OK: %d vectors, %d names' % (count, len(names) - count))
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
