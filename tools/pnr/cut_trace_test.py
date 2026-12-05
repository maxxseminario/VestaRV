#!/usr/bin/env python3
"""cut_trace_test.py -- offline checks of cut_trace.py (expansion, canonical records, the reference diff).  Prints OK."""
import os
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cut_trace as ct  # noqa: E402

fails = []


def eq(name, got, want):
    if got != want:
        fails.append('%s: got %r want %r' % (name, got, want))


V = {'TAG': 'fp23d', 'D': '/r/run', 'CUT': 'sym_top_fp23d', 'EMPTY': '', 'UNSET': None, 'OLDPWD': '/w/so', 'L': 'a b'}
H = '/home/u'
e = lambda c, pos=(): ct.expand_command(c, list(pos), V, H)    # noqa: E731

eq('plain', e('genus -log log/x.$TAG -files tcl/y.tcl'), ([], ['genus', '-log', 'log/x.fp23d', '-files', 'tcl/y.tcl'], '', ''))
eq('braces+default', e('echo ${UNSET:-dflt} ${TAG:-no} ${EMPTY:-e} ${CUT#sym_top_}')[1], ['echo', 'dflt', 'fp23d', 'e', 'fp23d'])
eq('suffix ops', e('x ${D%/*} ${D##*/} ${D%%/run}')[1], ['x', '/r', 'run', '/r'])
eq('single quotes literal', e("sed -e 's/$TAG/x/' f")[1], ['sed', '-e', 's/$TAG/x/', 'f'])
eq('double quotes keep spaces', e('cmd "$L" $L')[1], ['cmd', 'a b', 'a', 'b'])
eq('assignments to env', e('A=1 B=$TAG ./run.sh x')[:2], (['A=1', 'B=fp23d'], ['./run.sh', 'x']))
eq('redirect kept', e('genus -x > log/o.$TAG 2>&1')[1:], (['genus', '-x'], '', '> log/o.fp23d'))
eq('append redirect', e("printf 'a\\tb' $TAG >> $D/t.tsv")[3], '>> /r/run/t.tsv')
eq('dev null dropped', e('grep -q x f 2>/dev/null > /dev/null')[3], '')
eq('positional "$@"', e('timeout ${1}m "$@" > "$2" 2>&1 &', ['60', 'log', 'env', 'A=1', './g.sh'])[1],
   ['timeout', '60m', '60', 'log', 'env', 'A=1', './g.sh'])
eq('OLDPWD redirect', e('timeout 60m innovus -files ../t.tcl > $OLDPWD/log/n.out 2>&1')[3], '> /w/so/log/n.out')
eq('cmd subst literal', e('echo "x $(date) y"')[1], ['echo', 'x $(date) y'])
eq('tilde', e('cp ~/a ~/b/')[1], ['cp', '/home/u/a', '/home/u/b/'])
eq('first simple command only', e('make x && echo done')[1], ['make', 'x'])
hd = e("python3 - a b <<'PY'\nprint(1)\nPY\n")
eq('heredoc md5', (hd[1], hd[2]), (['python3', '-', 'a', 'b'], __import__('hashlib').md5(b'print(1)\n').hexdigest()[:12]))

eq('is_action cp', ct.is_action('cp -a x y'), True)
eq('is_action grep', ct.is_action('grep -q x f'), False)
eq('is_action grep >', ct.is_action("grep -v x f '>' f.tmp"), True)
eq('is_action timeout genus', ct.is_action('timeout 3h genus -x'), True)
eq('is_action timeout sleep', ct.is_action('timeout 3h sleep 1'), False)
eq('is_action sed -i', ct.is_action('sed -i s/a/b/ f'), True)
eq('is_action bare env', ct.is_action('env'), False)
eq('pathless', ct.pathless("cp '<FLOW>/a/b.v' /x/y/b.v"), "cp '<P:b.v>' <P:b.v>")

# canon + diff round trip: an 'A' record and an 'S' record of the same command compare equal
US, RS = '\x1f', '\x1e'
with tempfile.TemporaryDirectory() as t:
    raw = os.path.join(t, 'raw')
    with open(raw, 'w') as f:
        f.write(US.join(['A', 'G', '/f/blk', '2', 'PENTA_C_X=1', 'HOME=/h', '', '2', './run_chip_c.sh', 'sym_top_x', '']) + US + RS)
    rows = ct.canon_records(raw)
    eq('canon A', rows, [('G', '/f/blk', 'PENTA_C_X=1', './run_chip_c.sh sym_top_x', '')])
    raw2 = os.path.join(t, 'raw2')
    with open(raw2, 'w') as f:
        f.write(US.join(['S', 'G', '/old/blk', './run_chip_c.sh $CUT', '0', '1', 'CUT', '1', 'sym_top_x', '1', 'PENTA_C_X=1']) + US + RS)
    eq('canon S', ct.canon_records(raw2), [('G', '/old/blk', 'PENTA_C_X=1', './run_chip_c.sh sym_top_x', '')])
    a, b = os.path.join(t, 'a.tsv'), os.path.join(t, 'b.tsv')
    for p, r in ((a, rows), (b, ct.canon_records(raw2))):
        with open(p, 'w') as f:
            f.write('\t'.join(r[0]) + '\n')
    import io
    import contextlib
    with contextlib.redirect_stdout(io.StringIO()):
        rc_same = ct.cmd_diff([a, b, '--map-ref', '/f=<F>', '--map-new', '/old=<F>'])
        rc_path = ct.cmd_diff([a, b])
    eq('diff identical after maps', rc_same, 0)
    eq('diff path-only passes', rc_path, 0)
    with open(b, 'w') as f:
        f.write('\t'.join(('G', '/old/blk', 'PENTA_C_X=2', './run_chip_c.sh sym_top_x', '')) + '\n')
    with contextlib.redirect_stdout(io.StringIO()):
        eq('diff catches a knob change', ct.cmd_diff([a, b]), 1)

if fails:
    print('\n'.join(fails))
    print('FAILED %d' % len(fails))
    sys.exit(1)
print('OK')
