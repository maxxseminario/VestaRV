"""VestaRV: check the interrupt entries that RVISR put into the linked test programs.

For each vector that the program installs: the table entry is a jump to code that saves every
caller-saved register, calls the right function, restores the same registers and ends in retirq.
Arguments: MemoryMap.h, then one objdump -d listing per program.
"""

import re
import sys

HANDLERS = {'MSIP': 'msip_isr', 'MTIP': 'mtip_isr', 'MEIP': 'meip_isr'}
CALLER_SAVED = set('ra t0 t1 t2 t3 t4 t5 t6 a0 a1 a2 a3 a4 a5 a6 a7'.split())
RETIRQ = 0x0000000B
# The hardware pushes one word, and the ABI wants the stack pointer aligned to 16 bytes
PUSHED = 4


def readListing(path):
    """address -> (encoding, text of the instruction)"""
    code = {}
    with open(path) as f:
        for line in f:
            m = re.match(r'\s*([0-9a-f]+):\t([0-9a-f]+)\s*\t?(.*)', line)
            if m:
                code[int(m.group(1), 16)] = (int(m.group(2), 16), m.group(3).strip())
    return code


def checkEntry(code, entry, handler):
    encoding, text = code.get(entry, (0, 'nothing'))
    m = re.match(r'j\s+([0-9a-f]+)', text)
    if not m or encoding & 0x7F != 0x6F:
        return 'the table entry at 0x%X is not a 4-byte jump: %08x %s' % (entry, encoding, text)

    pc = int(m.group(1), 16)
    saved, restored, called, sp = {}, {}, None, 0
    for _ in range(64):
        if pc not in code:
            return 'no code at 0x%X' % pc
        encoding, text = code[pc]
        pc += 4 if encoding & 3 == 3 else 2
        if encoding == RETIRQ:
            break
        stack = re.match(r'addi?\s+sp,sp,(-?\d+)', text)
        access = re.match(r'([sl])w\s+(\w+),(\d+)\(sp\)', text)
        call = re.match(r'jalr?\s.*<(\w+)>', text)
        if stack:
            sp += int(stack.group(1))
        elif access and access.group(1) == 's' and called is None:
            saved[access.group(2)] = int(access.group(3))
        elif access and access.group(1) == 'l' and called is not None:
            restored[access.group(2)] = int(access.group(3))
        elif call and called is None:
            called = call.group(1)
            if (sp - PUSHED) % 16 != 0:
                return 'the stack pointer is not aligned at the call'
            if max(saved.values(), default=0) + 4 > -sp:
                return 'the frame is too small'
        else:
            return 'unexpected instruction: ' + text
    else:
        return 'no retirq'

    if called != handler:
        return 'calls %s and not %s' % (called, handler)
    if set(saved) != CALLER_SAVED or len(set(saved.values())) != len(saved):
        return 'saves %s' % sorted(saved.items())
    if restored != saved:
        return 'restores %s and not what it saved' % sorted(restored.items())
    if sp != 0:
        return 'leaves the stack pointer changed by %d' % sp
    return None


def main():
    with open(sys.argv[1]) as f:
        header = f.read()

    def number(name):
        return int(re.search(r'#define %s\s+\(?(\w+)\)?' % name, header).group(1), 0)

    errors = 0
    for path in sys.argv[2:]:
        code = readListing(path)
        for name, handler in sorted(HANDLERS.items()):
            entry = number('INTERRUPT_VECTOR_TABLE_START') + 4 * number('IRQ_%s_VECTOR' % name)
            error = checkEntry(code, entry, handler)
            print('%s: %s: %s' % (path, handler, error or 'OK'))
            errors += error is not None
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
