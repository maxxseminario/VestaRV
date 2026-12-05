#!/usr/bin/env python3
"""cut_trace.py -- canonical command records for launch_cut.sh --dry-run, and the diff against a reference cut.

Two producers write RAW records (fields separated by \\x1f, records terminated by \\x1e):

  A  launch_cut.sh's own wrapper (lc_run) in dry-run mode -- the argv is already expanded:
       A, stage, cwd, nenv, KEY=VAL..., stdin_md5, argc, argv..., stdout-redirect ('> file' / '>> file' / '')
  S  cut_trace_rc.sh, the DEBUG-trap tracer used to record what a HAND-WRITTEN cut script ran (BASH_ENV, skip-and-print):
       S, stage, cwd, cmd_string, npos, positional..., nvars, (name, set, value)..., nenv, KEY=VAL...
     The command string is unexpanded (BASH_COMMAND); this module expands parameters with the recorded values
     (single/double quotes, $X ${X} ${X:-w} ${X#p} ${X%%p} "$@" ...; $(...) stays literal), drops redirections, keeps a
     heredoc as an md5, keeps the first stdout redirection to a file ('> f' / '>> f'; /dev/* dropped) and moves leading
     NAME=VALUE words into the env column.

Subcommands
  canon RAW > TSV           raw records -> canonical TSV: stage, cwd, env (knob variables only), argv, stdin md5
  diff REF.tsv NEW.tsv [--map-ref OLD=NEW]... [--map-new OLD=NEW]...   (OLD::NEW when OLD contains '=';
                            the maps apply in the order given)
                            per-stage diff of the ACTION commands (read-only checks and logging dropped); prints the
                            exact diff (after the path maps) and the path-insensitive diff (every path -> its basename).
                            Exit 0 when the path-insensitive diff is empty, 1 otherwise.

Foundry-free: no PDK content, only command text.
"""
import fnmatch
import hashlib
import os
import re
import shlex
import sys

KNOB_RE = re.compile(r'^(PENTA_|PT_C_|TILE_PT_|GENUS_|MCU_PENTA_|FLOW_MIRROR_REPO$|CUT$|FPLAN$|EMIR_GATE_)')
# commands that only read, print or wait: not part of the compared action set (both producers)
READONLY = set('echo printf grep egrep tail head cat md5sum sleep wait kill stat ls date pgrep source . exit return '
               'tee cut wc sort uniq cmp diff true false awk basename dirname readlink pwd tr note step die : [ test '
               'set shopt trap'.split())
ASSIGN_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_]*=')
NAME_RE = re.compile(r'[A-Za-z_][A-Za-z0-9_]*')


def read_raw(path):
    data = open(path, 'rb').read().decode('utf-8', 'surrogateescape')
    for rec in data.split('\x1e'):
        if not rec.strip('\n'):
            continue
        f = rec.lstrip('\n').split('\x1f')
        if f and f[-1] == '':
            f = f[:-1]
        yield f


# ---------------------------------------------------------------- shell-ish expansion of a BASH_COMMAND string
class Expander:
    def __init__(self, pos, vars_):
        self.pos = pos
        self.vars = vars_   # name -> value or None (unset)

    def getvar(self, name):
        if name.isdigit():
            i = int(name)
            return self.pos[i - 1] if 0 < i <= len(self.pos) else ('$0' if i == 0 else '')
        if name == '#':
            return str(len(self.pos))
        if name in ('?', '$', '!', '-'):
            return '$' + name
        v = self.vars.get(name)
        return v

    def param(self, body):
        """${body} -> list of words when body is @/* (else a one-element list)."""
        m = re.match(r'^(#?)([A-Za-z_][A-Za-z0-9_]*|[0-9]+|[@*#?$!])(.*)$', body, re.S)
        if not m:
            return ['${%s}' % body]
        length, name, op = m.groups()
        if name in ('@', '*') and not op:
            return list(self.pos)
        val = self.getvar(name)
        if length:
            return [str(len(val or ''))]
        if not op:
            return [val if val is not None else '']
        for o in (':-', ':=', ':?', ':+', '-', '=', '?', '+'):
            if op.startswith(o):
                word = self.expand_str(op[len(o):])
                empty = (val is None) or (o.startswith(':') and val == '')
                if o in (':-', '-', ':=', '='):
                    return [word if empty else val]
                if o in (':?', '?'):
                    return [val if not empty else '${%s}' % body]
                return ['' if empty else word]
        for o in ('##', '#', '%%', '%'):
            if op.startswith(o):
                pat = self.expand_str(op[len(o):])
                s = val or ''
                rng = range(len(s) + 1)
                if o == '#':
                    for k in rng:
                        if fnmatch.fnmatchcase(s[:k], pat):
                            return [s[k:]]
                elif o == '##':
                    for k in reversed(rng):
                        if fnmatch.fnmatchcase(s[:k], pat):
                            return [s[k:]]
                elif o == '%':
                    for k in reversed(rng):
                        if fnmatch.fnmatchcase(s[k:], pat):
                            return [s[:k]]
                else:
                    for k in rng:
                        if fnmatch.fnmatchcase(s[k:], pat):
                            return [s[:k]]
                return [s]
        return ['${%s}' % body]

    def expand_str(self, s):
        """expand a word fragment as if double-quoted (used for ${X:-word} words)."""
        out = []
        i = 0
        while i < len(s):
            c = s[i]
            if c == '\\' and i + 1 < len(s):
                out.append(s[i + 1]); i += 2
            elif c == '$':
                words, i = self.dollar(s, i)
                out.append(' '.join(words))
            elif c in '"\'':
                i += 1
            else:
                out.append(c); i += 1
        return ''.join(out)

    @staticmethod
    def match_brace(s, i):
        """s[i] == '{' ; index of its matching '}'"""
        depth = 0
        j = i
        while j < len(s):
            if s[j] == '{':
                depth += 1
            elif s[j] == '}':
                depth -= 1
                if depth == 0:
                    return j
            elif s[j] == '\\':
                j += 1
            j += 1
        return len(s) - 1

    @staticmethod
    def match_paren(s, i):
        """s[i] == '(' ; index of its matching ')' (quotes respected)"""
        depth = 0
        j = i
        q = None
        while j < len(s):
            c = s[j]
            if q:
                if c == q:
                    q = None
                elif c == '\\' and q == '"':
                    j += 1
            elif c in '"\'':
                q = c
            elif c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
                if depth == 0:
                    return j
            j += 1
        return len(s) - 1

    def dollar(self, s, i):
        """s[i] == '$' -> (list of words, next index)"""
        if i + 1 >= len(s):
            return ['$'], i + 1
        n = s[i + 1]
        if n == '{':
            j = self.match_brace(s, i + 1)
            return self.param(s[i + 2:j]), j + 1
        if n == '(':
            j = self.match_paren(s, i + 1)
            return [s[i:j + 1]], j + 1        # command / arithmetic substitution: literal
        if n in '@*':
            return list(self.pos), i + 2
        if n.isdigit() or n in '#?$!-':
            return self.param(n), i + 2
        m = NAME_RE.match(s, i + 1)
        if m:
            return self.param(m.group(0)), m.end()
        return ['$'], i + 1


def expand_command(cmd, pos, vars_, home):
    """-> (assignments, argv, heredoc_md5).  Only the first simple command of the string is kept."""
    ex = Expander(pos, vars_)
    words = []          # list of (text, is_redirect_target)
    cur = None
    redirect_next = False
    out_redirect = []   # [op] of the first stdout redirection (> or >>), its target is words[...] marked 'O'
    heredoc_delims = []
    heredoc_bodies = []
    i = 0
    n = len(cmd)

    def flush():
        nonlocal cur, redirect_next
        if cur is not None:
            words.append((cur, redirect_next))
            redirect_next = False
        cur = None

    def add(t):
        nonlocal cur
        cur = (cur or '') + t

    stop = False
    while i < n and not stop:
        c = cmd[i]
        if c in ' \t':
            flush(); i += 1
        elif c == '\n':
            flush(); i += 1
            if heredoc_delims:
                delim = heredoc_delims.pop(0)
                body = []
                while i < n:
                    j = cmd.find('\n', i)
                    line = cmd[i:] if j < 0 else cmd[i:j]
                    i = n if j < 0 else j + 1
                    if line.strip() == delim:
                        break
                    body.append(line)
                heredoc_bodies.append('\n'.join(body) + '\n')
        elif c == "'":
            j = cmd.find("'", i + 1)
            j = n if j < 0 else j
            add(cmd[i + 1:j]); i = j + 1
        elif c == '"':
            i += 1
            while i < n and cmd[i] != '"':
                if cmd[i] == '\\' and i + 1 < n and cmd[i + 1] in '"\\$`':
                    add(cmd[i + 1]); i += 2
                elif cmd[i] == '$':
                    ws, i = ex.dollar(cmd, i)
                    if len(ws) > 1:          # "$@": separate words
                        add(ws[0])
                        for w in ws[1:]:
                            flush(); add(w)
                    elif ws:
                        add(ws[0])
                    else:
                        add('')
                else:
                    add(cmd[i]); i += 1
            if cur is None:
                add('')
            i += 1
        elif c == '\\':
            if i + 1 < n and cmd[i + 1] == '\n':
                i += 2
            else:
                add(cmd[i + 1] if i + 1 < n else ''); i += 2
        elif c == '$':
            ws, i = ex.dollar(cmd, i)
            # unquoted: field splitting on whitespace
            parts = []
            for w in ws:
                parts.extend(w.split() if w.strip() else [])
            if ws and not parts:
                continue
            for k, p in enumerate(parts):
                if k > 0:
                    flush()
                add(p)
        elif c == '`':
            j = cmd.find('`', i + 1)
            j = n if j < 0 else j
            add(cmd[i:j + 1]); i = j + 1
        elif c in '<>' or (c in '0123456789&' and cur is None and i + 1 < n and cmd[i + 1] in '<>'):
            flush()
            m = re.match(r"(\d*|&)(<<-?|>>|<>|>&|<&|>\||>|<)(\s*)", cmd[i:])
            op = m.group(2)
            fd = m.group(1)
            i += m.end()
            if op in ('<<', '<<-'):
                m2 = re.match(r"""(['"]?)([^\s'"]+)\1""", cmd[i:])
                heredoc_delims.append(m2.group(2))
                i += m2.end()
            elif op in ('>&', '<&'):
                m2 = re.match(r'[0-9-]+', cmd[i:])
                if m2:
                    i += m2.end()
                else:
                    redirect_next = True
            else:
                redirect_next = 'O' if (op in ('>', '>>', '>|') and fd in ('', '1') and not out_redirect) else True
                if redirect_next == 'O':
                    out_redirect.append('>>' if op == '>>' else '>')
        elif c in '|;&' or (c == '(' and cur is None):
            flush()
            stop = True        # first simple command only
        elif c == '~' and cur is None and (i + 1 == n or cmd[i + 1] in '/ \t'):
            add(home); i += 1
        else:
            add(c); i += 1
    flush()
    argv = [w for w, red in words if not red]
    tgt = [w for w, red in words if red == 'O']
    assigns = []
    while argv and ASSIGN_RE.match(argv[0]):
        assigns.append(argv.pop(0))
    hd = hashlib.md5(heredoc_bodies[0].encode()).hexdigest()[:12] if heredoc_bodies else ''
    redir = ''
    if tgt and tgt[0] not in ('/dev/null', '/dev/stderr', '/dev/stdout'):
        redir = '%s %s' % (out_redirect[0], tgt[0])
    return assigns, argv, hd, redir


def canon_records(path):
    home = os.environ.get('HOME', '/home')
    out = []
    for f in read_raw(path):
        kind = f[0]
        if kind == 'A':
            stage, cwd = f[1], f[2]
            ne = int(f[3]); env = f[4:4 + ne]; k = 4 + ne
            stdin_md5 = f[k]; argc = int(f[k + 1]); argv = f[k + 2:k + 2 + argc]
            redir = f[k + 2 + argc] if len(f) > k + 2 + argc else ''
            assigns = []
            while argv and ASSIGN_RE.match(argv[0]):
                assigns.append(argv.pop(0))
        elif kind == 'S':
            stage, cwd, cmd = f[1], f[2], f[3]
            npos = int(f[4]); pos = f[5:5 + npos]; k = 5 + npos
            nv = int(f[k]); k += 1
            vars_ = {}
            for _ in range(nv):
                name, isset, val = f[k], f[k + 1], f[k + 2]
                vars_[name] = val if isset == '1' else None
                k += 3
            ne = int(f[k]); env = f[k + 1:k + 1 + ne]
            for e in env:                       # exported variables are visible to expansions too
                nm = e.split('=', 1)[0]
                vars_.setdefault(nm, e.split('=', 1)[1] if '=' in e else '')
            assigns, argv, stdin_md5, redir = expand_command(cmd, pos, vars_, home)
            if not argv:
                continue
        else:
            raise SystemExit('cut_trace.py: unknown record kind %r' % kind)
        envd = {}
        for e in env:
            nm, _, v = e.partition('=')
            if KNOB_RE.match(nm):
                envd[nm] = v
        for a in assigns:
            nm, _, v = a.partition('=')
            envd[nm] = v
        envs = ' '.join('%s=%s' % (k2, shlex.quote(envd[k2])) for k2 in sorted(envd))
        a_s = ' '.join(shlex.quote(a) for a in argv)
        if redir:
            op, _, t = redir.partition(' ')
            a_s += ' %s %s' % (op, shlex.quote(t))
        out.append((stage, cwd, envs, a_s, stdin_md5))
    return out


def cmd_canon(argv):
    for r in canon_records(argv[0]):
        print('\t'.join(x.replace('\\', '\\\\').replace('\t', '\\t').replace('\n', '\\n') for x in r))


# ---------------------------------------------------------------- diff
def load_tsv(path):
    rows = []
    for line in open(path):
        if line.startswith('#') or not line.strip():
            continue
        p = line.rstrip('\n').split('\t')
        p += [''] * (5 - len(p))
        rows.append(p[:5])
    return rows


def is_action(argv_s):
    try:
        a = shlex.split(argv_s)
    except ValueError:
        a = argv_s.split()
    if not a:
        return False
    if len(a) >= 2 and a[-2] in ('>', '>>'):
        return True
    b = os.path.basename(a[0])
    if b == 'env' and all(ASSIGN_RE.match(x) or x.startswith('-') for x in a[1:]):
        return False
    if b == 'timeout' and len(a) > 2:
        b = os.path.basename(a[2])
    if b in ('sed',) and '-i' not in a:
        return False
    return b not in READONLY


def apply_maps(s, maps):
    for old, new in maps:
        s = s.replace(old, new)
    return s


PATHTOK = re.compile(r"(?<![\w.-])((?:~|\.{1,2}|<[A-Z]+>)?/?[\w.+@<>-]+(?:/[\w.+@<>*-]*)+)")


def pathless(s):
    """every path-looking token -> <P:basename>"""
    return PATHTOK.sub(lambda m: '<P:%s>' % (os.path.basename(m.group(1).rstrip('/')) or '/'), s)


def absolutize(argv_s, cwd):
    try:
        toks = shlex.split(argv_s)
    except ValueError:
        return argv_s
    out = []
    for t in toks:
        pre, val = '', t
        m = re.match(r'^(--?[\w-]+=|[A-Za-z_][A-Za-z0-9_]*=)(.*)$', t, re.S)
        if m:
            pre, val = m.group(1), m.group(2)
        if '/' in val and not val.startswith(('/', '<', 's/', '$')) and ' ' not in val and not re.search(r'[\\(){}\[\]^]', val):
            val = os.path.normpath(os.path.join(cwd, val))
        out.append(pre + val)
    return ' '.join(shlex.quote(t) for t in out)


RELFILE = re.compile(r'^[\w.+-]+\.(py|sh|tcl|v|sdc|lef|gds2|txt|out|log|rpt|lib|tsv|db)$')


def has_relative(argv_s, env):
    """does the command name a file relative to its cwd (then the cwd is part of what it does)?"""
    try:
        toks = shlex.split(argv_s) + (shlex.split(env) if env else [])
    except ValueError:
        return True
    for t in toks:
        v = re.sub(r'^(--?[\w-]+=|[A-Za-z_][A-Za-z0-9_]*=)', '', t)
        if ('/' in v and not v.startswith(('/', '<', 's/', '$'))) or RELFILE.match(v):
            return True
    return False


def norm_rows(rows, maps, pathfree):
    res = {}
    for stage, cwd, env, argv_s, hd in rows:
        if not is_action(argv_s):
            continue
        cwd, env, argv_s = apply_maps(cwd, maps), apply_maps(env, maps), apply_maps(argv_s, maps)
        rel = has_relative(argv_s, env)
        a = absolutize(argv_s, cwd)
        envn = ' '.join(e if '=' not in e else e.split('=', 1)[0] + '=' + absolutize(e.split('=', 1)[1], cwd)
                        for e in shlex.split(env)) if env else ''
        line = '%senv: %s | %s%s' % ('cwd=%s | ' % cwd if rel else '', envn, a, (' <<heredoc:%s' % hd) if hd else '')
        if pathfree:
            line = pathless(line)
        res.setdefault(stage, []).append(line)
    return res


def cmd_diff(argv):
    import argparse
    import difflib
    ap = argparse.ArgumentParser(prog='cut_trace.py diff')
    ap.add_argument('ref')
    ap.add_argument('new')
    ap.add_argument('--map-ref', action='append', default=[])
    ap.add_argument('--map-new', action='append', default=[])
    ap.add_argument('--stages', default='')
    a = ap.parse_args(argv)
    split = lambda m: tuple(m.split('::', 1) if '::' in m else m.split('=', 1))    # noqa: E731
    mr = [split(m) for m in a.map_ref]
    mn = [split(m) for m in a.map_new]
    ref_rows, new_rows = load_tsv(a.ref), load_tsv(a.new)
    rc = 0
    for title, pathfree in (('EXACT (after the path maps)', False), ('PATH-INSENSITIVE (every path -> <P:basename>)', True)):
        R = norm_rows(ref_rows, mr, pathfree)
        N = norm_rows(new_rows, mn, pathfree)
        sel = [x for x in a.stages.split(',') if x] if a.stages else sorted(set(k.split('.')[0] for k in set(R) | set(N)))
        stages = []
        for base in sel:
            stages += sorted(k for k in set(R) | set(N) if k.split('.')[0] == base)
        ndiff = 0
        nunref = 0
        print('=== %s' % title)
        for s in stages:
            if s not in R:
                nunref += len(N.get(s, []))
                print('--- stage %-8s NO REFERENCE RECORD (hand steps in the reference run): %d launch_cut command(s)' % (s, len(N.get(s, []))))
                for x in N.get(s, []):
                    print('    = ' + x)
                continue
            d = list(difflib.unified_diff(R.get(s, []), N.get(s, []), 'ref/%s' % s, 'launch_cut/%s' % s, lineterm='', n=0))
            nd = sum(1 for x in d if x[:1] in '+-' and x[:3] not in ('---', '+++'))
            print('--- stage %-8s ref %3d cmds, launch_cut %3d cmds: %s' % (s, len(R.get(s, [])), len(N.get(s, [])),
                                                                         'IDENTICAL' if not nd else '%d diff line(s)' % nd))
            for x in d:
                if x[:3] in ('---', '+++'):
                    continue
                print('    ' + x)
            ndiff += nd
        print('=== %s: %d differing line(s) in stages with a reference record; %d unreferenced command(s)' % (title, ndiff, nunref))
        if pathfree and ndiff:
            rc = 1
    return rc


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ('canon', 'diff'):
        print(__doc__)
        return 2
    if sys.argv[1] == 'canon':
        cmd_canon(sys.argv[2:])
        return 0
    return cmd_diff(sys.argv[2:])


if __name__ == '__main__':
    sys.exit(main())
