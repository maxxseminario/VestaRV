#!/usr/bin/python3.6
"""VestaRV: K6 multi-hart constrained-random streams with interrupt injection (randgen v1.4.0).

Why this exists: the v1.3.0 streams run on hart 0 only, and their one interrupt source is a
self-msip store whose interrupt is always taken at that store's own MEMORY_WAIT release (B5
measured it), so the random campaign added 0 states, 0 transitions and 0 cross bins. A K6
stream runs on EVERY hart of the image and is built from four pieces the old one lacks:

  * a TIMER STORM: each hart's mtip ISR re-arms mtimecmp[h] at mtime + DMIN + (xorshift & DMASK),
    so interrupts arrive at cycle phases uncorrelated with the body, on every sequencer state;
  * cross-hart IPIs (`ipi`): a store into another hart's msip at a random point in the body;
  * shared-window traffic: loads/stores/AMOs/LR-SC on a per-hart window of shared bulk RAM
    (`shmem`, `shamo`, `shlrsc`), under arbiter contention from the other harts;
  * contended global words: `gctr` (amoadd) and `gls` (LR/SC retry increment) on two words every
    hart hits, with a per-hart running sum of what it added.

THE CHECK IS INTERRUPT TRANSPARENCY. Every hart runs its body twice from an identical state,
both passes inside the storm, which is never in the same phase twice (the ISR's xorshift runs on
across passes) and is what wakes a `wfi`. The 23 pool registers, a checksum of the
private scratch block and a checksum of the shared window must be identical after both passes,
so an interrupt that corrupts architectural state anywhere in the body fails the test (the
irqctx / AMO phantom-write class). The body is built so that its result does not depend on
interrupt timing: private and per-hart-shared words have one writer, an SC sits in a retry loop
(an interrupt may legally kill a reservation), and a value read from a contended global word is
overwritten before the signature. The global words are checked once, by hart 0, at the end:
each must equal the sum of what every hart recorded adding, over both passes.

Behavioral only: the reference model has no CLINT timer and no second hart, so these streams
are never lockstep candidates (manifest `mp.lockstep_eligible = false`).
"""

import copy

import emit as _emit
import isa_model
import stream as S
from stream import Insn, Label, StreamBuilder, StreamBuildError

R_TP = 4                                    # reserved here: &my shared window
MP_POOL = tuple(r for r in S.POOL if r != R_TP)

# ---- shared bulk RAM bank 1 (0x14000-0x17FFF). Nothing in the boot contract uses it:
# the bootrom zero range and the loader rows sit below 0x10800, MP_STAGE_IMAGE fills bank 2
# (0x18000-0x1BFFF). It is NOT zeroed by the bootrom, so hart 0 zeroes the ledger before it
# launches the tiles and every window is written before it is read.
SH_WIN_BASE = 0x14000
SH_WIN_STRIDE = 0x100
SH_WIN_WORDS = 32
SH_WIN_BYTES = SH_WIN_WORDS * 4
LEDGER = 0x14800
L_READY = 0x00          # + 4h : 1 once hart h is at the start barrier
L_DONE = 0x20           # + 4h : 0xD0E00000 + h pass, 0xFA170000 | code fail
L_EXPC = 0x40           # + 4h : sum hart h added to GCTR
L_EXPL = 0x60           # + 4h : sum hart h added to GLS
L_GCTR = 0x80
L_GLS = 0x84
L_DIAG = 0xA0           # + 0x10h : {code, msip count, mtip count, mcause}
MAX_HARTS = 8

CLINT = 0x5000
DONE_PASS = 0xD0E00000
DONE_FAIL = 0xFA170000

# Private words addressed from x8 inside the body (the census range has no `la`): the two
# running sums sit immediately after k3_guard_hi, i.e. at scratch + 256 + 64.
ACC_CTR_OFF = S.SCRATCH_BYTES + S.GUARD_WORDS * 4
ACC_GLS_OFF = ACC_CTR_OFF + 4

WAIT_BARRIER = 200000   # iterations; covers the 4096-word ROM tile copy of the last tile
WAIT_DONE = 2000000
WAIT_MIP = 2000

# mtip re-arm interval in mclk ticks. 64 is the floor B5's re-arming timer ran at without
# starving the interrupted loop; the mask spreads the phase over 64 further cycles.
DMIN = 64
DMASK = 63


def _hilo(v):
    hi = (v + 0x800) >> 12
    lo = v - (hi << 12)
    return hi & 0xFFFFF, lo


def mtime_addr(nharts):
    """clint.vhd: msip[0..N-1] then mtime at the next 16-byte-aligned word (riscv_tb's MTIME_OFF)."""
    return CLINT + ((4 * nharts + 15) & ~15)


def mtimecmp_addr(nharts, h):
    return mtime_addr(nharts) + 0x10 + 8 * h


# Profiles. ('mpl', legacy IVT delivery) and ('mps', standard mtvec delivery) share weights.
# Classes this hart class cannot emit are dropped exactly as in v1.3.0.
_MP_WEIGHTS = (
    ('alu_reg', 8), ('alu_imm', 8), ('lui', 2), ('auipc', 1),
    ('branch', 5), ('jal', 2), ('load', 5), ('store', 5), ('fence', 1),
    ('mul', 6), ('div', 14), ('amo', 12), ('lrsc', 8),
    ('zba', 1), ('zbb', 2), ('zbs', 1), ('zbc', 1),
    ('shmem', 8), ('shamo', 8), ('shlrsc', 5), ('gctr', 4), ('gls', 2), ('ipi', 3),
    ('wfi', 2),
)
MP_PROFILES = {'mpl': 'legacy', 'mps': 'std'}
MP_PROFILE_ORDER = ('mpl', 'mps')

# The K6 templates: census-opaque in the same sense as clint_irq (they decode as ordinary
# load/store/amo/lrsc/alu_imm/branch), so the census counts their instructions under those
# classes and the template counts are a generator claim recorded beside it.
MP_TEMPLATES = (
    ('shmem', (), 'load/store on this hart\'s shared-RAM window (x4-relative)'),
    ('shamo', ('atomics',), 'AMO on this hart\'s shared-RAM window'),
    ('shlrsc', ('atomics',), 'LR/SC retry loop on this hart\'s shared-RAM window'),
    ('gctr', ('atomics',), 'amoadd.w x0 on the contended global counter + running sum'),
    ('gls', ('atomics',), 'LR/SC retry increment of the contended global word + running sum'),
    ('ipi', (), 'store 1 into another hart\'s CLINT msip'),
)
MP_TEMPLATE_NEEDS = dict((n, need) for n, need, _d in MP_TEMPLATES)


def tile_isa(cfg):
    """The ISA a tile is built with: isa.minimalTiles drops M and B on harts 1..N-1."""
    isa = dict(cfg.isa)
    if isa.get('minimalTiles') and cfg.nharts > 1:
        for k in ('mul', 'fastMul', 'div', 'bitmanip'):
            isa[k] = False
    return isa


class _CfgView(object):
    """The slice of a ResolvedConfig a StreamBuilder reads, with an ISA override."""

    def __init__(self, cfg, isa):
        self.isa = isa
        self.priv = cfg.priv
        self.nharts = cfg.nharts

    def knob_line(self):
        return 'isa=%s' % '+'.join(k for k in sorted(self.isa) if self.isa[k])


class MpBodyBuilder(StreamBuilder):
    """One hart class's body. Reuses every v1.3.0 emitter; adds the K6 templates and replaces the
    adjacent lr/sc pair with a retry loop (an interrupt may legally kill the reservation, and the
    transparency check needs a result that does not depend on where interrupts land)."""

    pool = MP_POOL

    def __init__(self, cfg, isa, lp, seed, profile, length, rng, self_hart, nharts):
        self.LP = lp
        self.self_hart = self_hart          # None: the tile body, shared by harts 1..N-1
        self.nharts = nharts
        self.templates = {}
        self._nretry = 0
        view = _CfgView(cfg, isa)
        # Build with a v1.3.0 profile name, then replace the weights with the K6 table filtered
        # by the same two gates plus the template knobs.
        StreamBuilder.__init__(self, view, seed, 'seq', length, rng)
        self.profile = profile
        avail = set(self.available)
        w = []
        for c, wt in _MP_WEIGHTS:
            if c in MP_TEMPLATE_NEEDS:
                if all(isa.get(k) for k in MP_TEMPLATE_NEEDS[c]):
                    w.append((c, wt))
            elif c in avail:
                w.append((c, wt))
        self.weights = w
        self.irq_sites = 0

    def _t(self, name):
        self.templates[name] = self.templates.get(name, 0) + 1

    def _retry_label(self):
        self._nretry += 1
        return '%sr%d' % (self.LP, self._nretry)

    def _retry_rmw(self, rt, op_text_fn):
        """`L: lr.w rd,(rt); <op> rd2,rd,..; sc.w rf,rd2,(rt); bne rf,x0,L`. The label is NOT in
        self.labels, so no random branch can enter the loop."""
        rd = self._r_not(rt)
        rd2 = self._r_not(rt, rd)
        rf = self._r_not(rt, rd, rd2)
        lab = self._retry_label()
        self.items.append(Label(lab))
        self._emit('lrsc', '%-8s x%d, (x%d)' % ('lr.w', rd, rt))
        self._emit(*op_text_fn(rd2, rd, (rt, rd, rd2, rf)))
        self._emit('lrsc', '%-8s x%d, x%d, (x%d)' % ('sc.w', rf, rd2, rt))
        self._emit('branch', '%-8s x%d, x%d, %s' % ('bne', rf, S.R_ZERO, lab))
        return rd, rd2, rf

    def _alu_op(self, rd2, rd, excl):
        m = self.rng.choice(isa_model.M_ALU_REG)
        rs = self._r_not(*excl)
        return ('alu_reg', '%-8s x%d, x%d, x%d' % (m, rd2, rd, rs))

    # -- overridden: private LR/SC as a retry loop
    def _e_lrsc(self):
        self._t('lrsc_retry')
        rt = self._amo_addr_reg()
        self._retry_rmw(rt, self._alu_op)

    # -- K6 templates
    def _sh_off(self, width):
        return self.rng.below(SH_WIN_BYTES // width) * width

    def _e_shmem(self):
        self._t('shmem')
        if self.rng.bool_with(1, 2):
            m = self.rng.choice(isa_model.M_LOAD)
            width = {'lb': 1, 'lbu': 1, 'lh': 2, 'lhu': 2, 'lw': 4}[m]
            self._emit('load', '%-8s x%d, %d(x%d)' % (m, self._r(), self._sh_off(width), R_TP))
        else:
            m = self.rng.choice(isa_model.M_STORE)
            width = {'sb': 1, 'sh': 2, 'sw': 4}[m]
            self._emit('store', '%-8s x%d, %d(x%d)' % (m, self._r(), self._sh_off(width), R_TP))

    def _sh_addr_reg(self):
        rt = self._r()
        self._emit('alu_imm', '%-8s x%d, x%d, %d' % ('addi', rt, R_TP, self._sh_off(4)))
        return rt

    def _e_shamo(self):
        self._t('shamo')
        m = self.rng.choice(isa_model.M_AMO)
        rt = self._sh_addr_reg()
        self._emit('amo', '%-8s x%d, x%d, (x%d)' % (m, self._r_not(rt), self._r_not(rt), rt))

    def _e_shlrsc(self):
        self._t('shlrsc')
        rt = self._sh_addr_reg()
        self._retry_rmw(rt, self._alu_op)

    def _global_addr_reg(self, off):
        rt = self._r()
        hi, lo = _hilo(LEDGER + off)
        self._emit('lui', '%-8s x%d, %d' % ('lui', rt, hi))
        self._emit('alu_imm', '%-8s x%d, x%d, %d' % ('addi', rt, rt, lo))
        return rt

    def _account(self, acc_off, rk, excl):
        """Private running sum += rk, then the temporary is zeroed so the pool signature does
        not carry the sum (it grows across passes by design)."""
        ra = self._r_not(*excl)
        self._emit('load', '%-8s x%d, %d(x%d)' % ('lw', ra, acc_off, S.R_BASE_A))
        self._emit('alu_reg', '%-8s x%d, x%d, x%d' % ('add', ra, ra, rk))
        self._emit('store', '%-8s x%d, %d(x%d)' % ('sw', ra, acc_off, S.R_BASE_A))
        self._emit('alu_imm', '%-8s x%d, x%d, 0' % ('addi', ra, S.R_ZERO))

    def _e_gctr(self):
        self._t('gctr')
        rt = self._global_addr_reg(L_GCTR)
        rk = self._r_not(rt)
        k = self.rng.between(1, 2047)
        self._emit('alu_imm', '%-8s x%d, x%d, %d' % ('addi', rk, S.R_ZERO, k))
        # rd = x0: the old value of a contended word depends on the interleaving.
        self._emit('amo', '%-8s x%d, x%d, (x%d)' % ('amoadd.w', S.R_ZERO, rk, rt))
        self._account(ACC_CTR_OFF, rk, (rt, rk))

    def _e_gls(self):
        self._t('gls')
        rt = self._global_addr_reg(L_GLS)
        rk = self._r_not(rt)
        k = self.rng.between(1, 2047)
        self._emit('alu_imm', '%-8s x%d, x%d, %d' % ('addi', rk, S.R_ZERO, k))

        def add_k(rd2, rd, _excl):
            return ('alu_reg', '%-8s x%d, x%d, x%d' % ('add', rd2, rd, rk))
        rd = self._r_not(rt, rk)
        rd2 = self._r_not(rt, rk, rd)
        rf = self._r_not(rt, rk, rd, rd2)
        lab = self._retry_label()
        self.items.append(Label(lab))
        self._emit('lrsc', '%-8s x%d, (x%d)' % ('lr.w', rd, rt))
        self._emit(*add_k(rd2, rd, None))
        self._emit('lrsc', '%-8s x%d, x%d, (x%d)' % ('sc.w', rf, rd2, rt))
        self._emit('branch', '%-8s x%d, x%d, %s' % ('bne', rf, S.R_ZERO, lab))
        self._account(ACC_GLS_OFF, rk, (rt, rk, rd, rd2, rf))
        # The values read from the contended word are interleaving-dependent: overwrite them.
        self._emit('alu_imm', '%-8s x%d, x%d, 0' % ('addi', rd, S.R_ZERO))
        self._emit('alu_imm', '%-8s x%d, x%d, 0' % ('addi', rd2, S.R_ZERO))

    def _e_wfi(self):
        # Safe in both passes: the storm is armed before the body and re-armed by every mtip, so
        # a sleeping hart wakes within DMIN + DMASK mclk ticks.
        self._t('wfi')
        self._emit('wfi', 'wfi')

    def _e_ipi(self):
        self._t('ipi')
        targets = [h for h in range(self.nharts) if h != self.self_hart]
        if self.self_hart is None:
            targets = list(range(self.nharts))
        t = self.rng.choice(targets)
        rt = self._r()
        rv = self._r_not(rt)
        self._emit('lui', '%-8s x%d, %d' % ('lui', rt, CLINT >> 12))
        self._emit('alu_imm', '%-8s x%d, x%d, 1' % ('addi', rv, S.R_ZERO))
        self._emit('store', '%-8s x%d, %d(x%d)' % ('sw', rv, 4 * t, rt))
        self.irq_sites += 1

    _EMITTERS = dict(StreamBuilder._EMITTERS)
    _EMITTERS.update({
        'shmem': '_e_shmem', 'shamo': '_e_shamo', 'shlrsc': '_e_shlrsc',
        'gctr': '_e_gctr', 'gls': '_e_gls', 'ipi': '_e_ipi', 'wfi': '_e_wfi',
    })


# Deliberate violations, so each of the two new checks is SEEN TO FAIL (method rule 1).
MP_NEGCTRL = {
    'isr-clobber': 'the mtip handler adds 1 to pool register x11 without saving it: '
                   'pass 1 must differ from pass 0 (transparency check, code 0x10+i)',
    'gctr-unaccounted': 'every tile adds 1 to GCTR in k3_post (harness code, after the '
                        'body, so no body branch can skip it) without recording it: hart 0 '
                        'must find GCTR != sum (code 0x42)',
}


class MpStream(object):
    """What randgen.manifest_for reads, for a K6 stream: hart 0's body stands where a v1.3.0
    stream's one body stood (census range k3_stream_begin/end); the tile body has its own range
    (k3t_stream_begin/end) and is recorded under manifest['mp']."""

    def __init__(self, cfg, seed, profile, length, rng, negctrl=None):
        if negctrl is not None and negctrl not in MP_NEGCTRL:
            raise StreamBuildError('unknown mp negative control %r (have: %s)'
                                   % (negctrl, ', '.join(sorted(MP_NEGCTRL))))
        if profile not in MP_PROFILES:
            raise StreamBuildError('unknown mp profile %r' % profile)
        if not 2 <= cfg.nharts <= MAX_HARTS:
            raise StreamBuildError('mp streams need 2..%d harts, config has %d'
                                   % (MAX_HARTS, cfg.nharts))
        if not cfg.isa.get('atomics'):
            raise StreamBuildError('mp streams need isa.atomics (LR/SC retry, global words)')
        self.delivery = MP_PROFILES[profile]
        if self.delivery == 'std' and not cfg.priv.get('trapCsr'):
            raise StreamBuildError('profile mps needs priv.trapCsr (mtvec delivery)')
        self.cfg = cfg
        self.seed = seed
        self.profile = profile
        self.length = length
        self.rng = rng
        self.negctrl = negctrl
        self.NEGCTRL = MP_NEGCTRL
        self.h0 = MpBodyBuilder(cfg, dict(cfg.isa), '.Lk3_', seed, profile, length, rng,
                                0, cfg.nharts)
        self.tl = MpBodyBuilder(cfg, tile_isa(cfg), '.Lk3t_', seed, profile, length, rng,
                                None, cfg.nharts)
        self.available = self.h0.available
        self.blocked = self.h0.blocked
        self.no_emitter = self.h0.no_emitter
        self.arch_frags = self.h0.arch_frags
        self.jt_entries = []
        self.subs = []

    def build(self):
        self.h0.build()
        self.tl.build()
        self.irq_sites = self.h0.irq_sites + self.tl.irq_sites
        return self

    def class_counts(self):
        return self.h0.class_counts()

    def mp_manifest(self):
        n = self.cfg.nharts
        return {
            'delivery': self.delivery,
            'lockstep_eligible': False,
            'harts': n,
            'h0_templates': dict(self.h0.templates),
            'tile_templates': dict(self.tl.templates),
            'tile_class_counts': self.tl.class_counts(),
            'tile_blocked_classes': [list(x) for x in self.tl.blocked],
            'ranges': [['k3_stream_begin', 'k3_stream_end', 'hart 0'],
                       ['k3t_stream_begin', 'k3t_stream_end', 'harts 1..%d' % (n - 1)]],
            'shared_window': [SH_WIN_BASE, SH_WIN_STRIDE, SH_WIN_BYTES],
            'ledger': LEDGER,
            'timer': {'dmin': DMIN, 'dmask': DMASK,
                      'mtime': mtime_addr(n), 'mtimecmp0': mtimecmp_addr(n, 0)},
        }


# ------------------------------------------------------------------------ rendering

_HDR_MP = '''\
# See LICENSE for license details.

#*****************************************************************************
# {name}.S  --  GENERATED by tools/randgen ({gen} {ver}).  DO NOT HAND-EDIT.
#-----------------------------------------------------------------------------
# A K6 MULTI-HART constrained-random stream (tools/randgen/mp.py).  Regenerate
# byte-identically with:
#
#   /usr/bin/python3.6 tools/randgen/randgen.py gen \\
#       --name {name} --seed {seed} --profile {profile} --length {length}{ncflag}
#
# REPRODUCTION LINE:
#   generator : {gen} {ver}
#   seed      : {seed}
#   profile   : {profile}  (interrupt delivery: {delivery})
#   length    : {length} emitted instructions requested PER BODY
#   config    : {cfgid}
#
# EVERY HART RUNS THIS IMAGE.  Hart 0 zeroes the ledger at 0x{ledger:05X}, stages
# the image and launches harts 1..{nlast}; all harts meet at a barrier, then each
# runs its body TWICE from an identical state, both passes inside a timer storm
# (mtip re-armed at mtime + {dmin} + (xorshift & {dmask}), never in the same phase
# twice). Cross-hart msip stores inside the bodies interrupt both passes too.  Hart 0 runs
# the full-ISA body (k3_stream_begin..end); every tile runs the tile-ISA body
# (k3t_stream_begin..end).
#
# WHAT A PASS MEANS
#   On every hart: the 23 pool registers, a checksum of the private scratch
#   block and a checksum of the hart's shared-RAM window are IDENTICAL after
#   pass 0 and pass 1 (interrupt transparency); x4/x8/x9/sp survived; the guard
#   words are intact; each pass took at least one timer interrupt.
#   On hart 0, at the end: the contended amoadd counter and the contended LR/SC
#   word each equal the sum of what every hart recorded adding to it.
#   A failing hart writes 0x{fail:08X} | code to its DONE word and its
#   diagnostics to the ledger; hart 0 fails with that code.
#
# Behavioral only, never a lockstep candidate: the reference has no timer and
# no second hart.
#*****************************************************************************

#include "riscv_test.h"
#include "test_macros.h"
#include "mp_boot.h"

RVTEST_RV32U
RVTEST_CODE_BEGIN
'''

# Failure codes (a0 at the k3_fail jump; DONE word low half; hart 0 adds 0x100*hart for a
# tile's code). Kept small so a0 can never alias the TB's pass/fail labels.
F_BARRIER = 0x01
F_REG = 0x10            # + pool index
F_CK_SCR = 0x30
F_CK_WIN = 0x31
F_BASE = 0x32
F_GUARD_LO = 0x33
F_GUARD_HI = 0x34
F_TMR0 = 0x35           # pass 0 took no timer interrupt (vacuous)
F_TMR1 = 0x36           # pass 1 took no timer interrupt (vacuous)
F_MIP = 0x37            # the level did not drop after the disarm (mps)
F_EXC = 0x38            # standard delivery: a synchronous exception
F_DONE_WAIT = 0x40      # hart 0: a tile never reported
F_TILE = 0x41           # hart 0: a tile reported a failure (code in its DIAG row)
F_GCTR = 0x42
F_GLS = 0x43


def _xorshift(L, r, tmp):
    L.append('    slli %s, %s, 13' % (tmp, r))
    L.append('    xor  %s, %s, %s' % (r, r, tmp))
    L.append('    srli %s, %s, 17' % (tmp, r))
    L.append('    xor  %s, %s, %s' % (r, r, tmp))
    L.append('    slli %s, %s, 5' % (tmp, r))
    L.append('    xor  %s, %s, %s' % (r, r, tmp))


def _body(L, b, begin, end):
    L.append('    .option push')
    L.append('    .option norvc')
    L.append('    .option norelax')
    for frag in b.arch_frags:
        L.append('    .option arch, +%s' % frag)
    L.append('    .globl %s' % begin)
    L.append('%s:' % begin)
    for it in b.items:
        if isinstance(it, Label):
            L.append('%s:' % it.name)
        else:
            L.append('    %s' % it.text)
    L.append('    .globl %s' % end)
    L.append('%s:' % end)
    L.append('    .option pop')


def render(st, cfg, name, seed, profile, length):
    rng = st.rng
    n = cfg.nharts
    L = []
    L.append(_HDR_MP.format(
        name=name, gen=_emit.GENERATOR, ver=_emit.VERSION, seed=seed, profile=profile,
        delivery=st.delivery, length=length, cfgid=cfg.identity(), ledger=LEDGER,
        nlast=n - 1, dmin=DMIN, dmask=DMASK, fail=DONE_FAIL,
        ncflag=(' \\\n#       --negctrl %s' % st.negctrl) if st.negctrl else ''))
    std = (st.delivery == 'std')
    mt = mtime_addr(n)
    if st.negctrl:
        L.insert(0, _emit._NC_BANNER.format(kind=st.negctrl, what=MP_NEGCTRL[st.negctrl]))

    # ---- hart 0 only: ledger, mtime, stage, launch
    L.append('    .option push')
    L.append('    .option arch, +zicsr')
    L.append('    csrr t0, mhartid')
    L.append('    .option pop')
    L.append('    bnez t0, k3_entry')
    L.append('    li   t0, 0x%X' % mt)
    L.append('    sw   x0, 4(t0)                # mtime hi = 0 before anyone arms')
    L.append('    li   t0, 0x%X' % LEDGER)
    L.append('    li   t1, %d' % ((L_DIAG + 0x10 * MAX_HARTS) // 4))
    L.append('1:  sw   x0, 0(t0)                # zero the whole ledger')
    L.append('    addi t0, t0, 4')
    L.append('    addi t1, t1, -1')
    L.append('    bnez t1, 1b')
    L.append('    MP_STAGE_IMAGE(4096)')
    L.append('    MP_LAUNCH_ALL(k3_entry, 4096)')
    L.append('')

    # ---- every hart
    L.append('k3_entry:')
    L.append('    .option push')
    L.append('    .option arch, +zicsr')
    L.append('    csrr t0, mhartid')
    L.append('    .option pop')
    # v1.4.2: every hart zeroes its private state words (k3_acc_ctr .. k3_cnt0) at run time.
    # They are `.word 0` runs of 8+ zero words, which flash_prepend.sh treats as an
    # inter-section gap and never loads, and the tiles receive hart 0's unloaded copy
    # through the stage. An RTL TCM resets to zero and hides that; a gate or silicon TCM
    # powers up X / garbage, the ISR's k3_cnt_mtip += 1 kept the X and the pass check
    # branched on it (fp23d gate sim, 2026-12-04: global clock X-collapse).
    L.append('    la   t1, k3_acc_ctr               # private state: zero it, it is not loaded')
    L.append('    la   t2, k3_seed_tab')
    L.append('k3_zero_state:')
    L.append('    sw   x0, 0(t1)')
    L.append('    addi t1, t1, 4')
    L.append('    bltu t1, t2, k3_zero_state')
    L.append('    li   sp, 0x%X' % S.SP_INIT)
    L.append('    la   t1, k3_hartid')
    L.append('    sw   t0, 0(t1)')
    L.append('    slli t2, t0, 3')
    L.append('    li   t1, 0x%X' % mtimecmp_addr(n, 0))
    L.append('    add  t2, t2, t1')
    L.append('    la   t1, k3_cmp_ptr')
    L.append('    sw   t2, 0(t1)                # &mtimecmp[me]')
    L.append('    slli t2, t0, 2')
    L.append('    la   t1, k3_seed_tab')
    L.append('    add  t1, t1, t2')
    L.append('    lw   t2, %d(t1)' % (4 * MAX_HARTS))
    L.append('    la   t3, k3_isr_rng')
    L.append('    sw   t2, 0(t3)                # my ISR phase generator')
    L.append('    slli t1, t0, 8')
    L.append('    li   t2, 0x%X' % SH_WIN_BASE)
    L.append('    add  x%d, t1, t2              # x4 = &my shared window' % R_TP)
    L.append('    la   x%d, k3_scratch' % S.R_BASE_A)
    L.append('    la   x%d, k3_scratch' % S.R_BASE_B)
    L.append('    addi x%d, x%d, %d' % (S.R_BASE_B, S.R_BASE_B, S.BASE_B_OFF))
    if std:
        L.append('    .option push')
        L.append('    .option arch, +zicsr')
        L.append('    la   t1, k3_mtvec')
        L.append('    csrw 0x305, t1                # mtvec, MODE 0 (.align 2 target)')
        L.append('    li   t1, 0x88')
        L.append('    csrw 0x304, t1                # mie.MSIE + mie.MTIE')
        L.append('    csrw 0x7C0, x0                # mtrapctl.LEGACY = 0')
        L.append('    csrsi 0x300, 8                # mstatus.MIE')
        L.append('    .option pop')
    L.append('    # start barrier: everyone READY before any body runs (and before any IPI)')
    L.append('    slli t1, t0, 2')
    L.append('    li   t2, 0x%X' % (LEDGER + L_READY))
    L.append('    add  t1, t1, t2')
    L.append('    li   t3, 1')
    L.append('    sw   t3, 0(t1)')
    L.append('    li   a0, 0x%X' % F_BARRIER)
    L.append('    li   t5, %d' % WAIT_BARRIER)
    L.append('2:  li   t1, 0')
    L.append('    li   t4, 0')
    L.append('3:  lw   t3, 0(t2)')
    L.append('    add  t4, t4, t3')
    L.append('    addi t2, t2, 4')
    L.append('    addi t1, t1, 1')
    L.append('    li   t3, %d' % n)
    L.append('    bne  t1, t3, 3b')
    L.append('    addi t2, t2, -%d' % (4 * n))
    L.append('    li   t3, %d' % n)
    L.append('    beq  t4, t3, 4f')
    L.append('    addi t5, t5, -1')
    L.append('    bnez t5, 2b')
    L.append('    j    k3_fail')
    L.append('4:  li   gp, 0                    # pass index; no body instruction writes x3')
    L.append('')

    # ---- per pass
    L.append('k3_pass_top:')
    L.append('    # identical starting state for both passes: scratch + window from my seed')
    L.append('    la   t1, k3_hartid')
    L.append('    lw   t0, 0(t1)')
    L.append('    slli t0, t0, 2')
    L.append('    la   t1, k3_seed_tab')
    L.append('    add  t1, t1, t0')
    L.append('    lw   t2, 0(t1)')
    L.append('    mv   t0, x%d' % S.R_BASE_A)
    L.append('    li   t1, %d' % (S.SCRATCH_WORDS - S.RESERVED_TAIL // 4))
    L.append('1:')
    _xorshift(L, 't2', 't3')
    L.append('    sw   t2, 0(t0)')
    L.append('    addi t0, t0, 4')
    L.append('    addi t1, t1, -1')
    L.append('    bnez t1, 1b')
    for i in range(S.RESERVED_TAIL // 4):
        L.append('    sw   x0, %d(t0)' % (4 * i))
    L.append('    mv   t0, x%d' % R_TP)
    L.append('    li   t1, %d' % SH_WIN_WORDS)
    L.append('2:')
    _xorshift(L, 't2', 't3')
    L.append('    sw   t2, 0(t0)')
    L.append('    addi t0, t0, 4')
    L.append('    addi t1, t1, -1')
    L.append('    bnez t1, 2b')
    L.append('    # storm on (both passes), first compare at mtime + DMIN')
    L.append('    la   t0, k3_storm')
    L.append('    li   t1, 1')
    L.append('    sw   t1, 0(t0)')
    L.append('    la   t0, k3_cmp_ptr')
    L.append('    lw   t0, 0(t0)')
    L.append('    li   t1, 0x%X' % mt)
    L.append('    lw   t1, 0(t1)')
    L.append('    addi t1, t1, %d' % DMIN)
    L.append('    sw   t1, 0(t0)')
    L.append('    sw   x0, 4(t0)                # armed')
    vals = _emit._init_values(rng, len(MP_POOL))
    for r, v in zip(MP_POOL, vals):
        L.append('    li   x%-2d, 0x%08X' % (r, v))
    L.append('    la   x1, k3_hartid')
    L.append('    lw   x1, 0(x1)')
    L.append('    bnez x1, k3t_stream_begin')
    L.append('')
    L.append('    # =============== CENSUS RANGE 1: hart 0 body (full ISA) ===============')
    _body(L, st.h0, 'k3_stream_begin', 'k3_stream_end')
    L.append('    j    k3_post')
    L.append('')
    L.append('    # =============== CENSUS RANGE 2: tile body (tile ISA) ==================')
    _body(L, st.tl, 'k3t_stream_begin', 'k3t_stream_end')
    L.append('')

    # ---- after a pass
    L.append('k3_post:')
    L.append('    la   x1, k3_sig0')
    L.append('    beqz gp, 1f')
    L.append('    la   x1, k3_sig1')
    L.append('1:')
    for i, r in enumerate(MP_POOL):
        L.append('    sw   x%d, %d(x1)' % (r, 4 * i))
    if st.negctrl == 'gctr-unaccounted':
        # Placed in the harness: two earlier placements inside the tile body (the first gctr
        # site; the instruction before body_end) were both skipped by a taken forward branch,
        # and the control PASSED -- body code is not a place an unconditional control can live.
        L.append('    la   t0, k3_hartid              # !!! NEGATIVE CONTROL gctr-unaccounted')
        L.append('    lw   t0, 0(t0)')
        L.append('    beqz t0, 9f')
        L.append('    li   t0, 0x%X' % (LEDGER + L_GCTR))
        L.append('    li   t1, 1')
        L.append('    amoadd.w x0, t1, (t0)')
        L.append('9:')
    L.append('    la   t0, k3_storm')
    L.append('    sw   x0, 0(t0)                # storm off, then disarm')
    L.append('    la   t0, k3_cmp_ptr')
    L.append('    lw   t0, 0(t0)')
    L.append('    li   t1, -1')
    L.append('    sw   t1, 4(t0)')
    L.append('    # bases and sp survived')
    L.append('    li   a0, 0x%X' % F_BASE)
    L.append('    la   t0, k3_scratch')
    L.append('    bne  x%d, t0, k3_fail' % S.R_BASE_A)
    L.append('    addi t0, t0, %d' % S.BASE_B_OFF)
    L.append('    bne  x%d, t0, k3_fail' % S.R_BASE_B)
    L.append('    li   t0, 0x%X' % S.SP_INIT)
    L.append('    bne  sp, t0, k3_fail')
    L.append('    la   t1, k3_hartid')
    L.append('    lw   t1, 0(t1)')
    L.append('    slli t1, t1, 8')
    L.append('    li   t0, 0x%X' % SH_WIN_BASE)
    L.append('    add  t0, t0, t1')
    L.append('    bne  x%d, t0, k3_fail' % R_TP)
    for nm, magic, code in (('k3_guard_lo', S.GUARD_LO_MAGIC, F_GUARD_LO),
                            ('k3_guard_hi', S.GUARD_HI_MAGIC, F_GUARD_HI)):
        L.append('    li   a0, 0x%X' % code)
        L.append('    la   t0, %s' % nm)
        L.append('    li   t1, 0')
        L.append('    li   t3, 0x%08X' % magic)
        L.append('1:  lw   t2, 0(t0)')
        L.append('    add  t4, t3, t1')
        L.append('    bne  t2, t4, k3_fail')
        L.append('    addi t0, t0, 4')
        L.append('    addi t1, t1, 1')
        L.append('    li   t5, %d' % S.GUARD_WORDS)
        L.append('    bne  t1, t5, 1b')
    L.append('    # checksums of the scratch block and my window, into k3_ck[pass]')
    L.append('    la   t6, k3_ck')
    L.append('    slli t0, gp, 3')
    L.append('    add  t6, t6, t0')
    for which, base, words in (('scratch', 'x%d' % S.R_BASE_A, S.SCRATCH_WORDS),
                               ('window', 'x%d' % R_TP, SH_WIN_WORDS)):
        L.append('    mv   t0, %s                # %s' % (base, which))
        L.append('    li   t1, %d' % words)
        L.append('    li   t2, 0')
        L.append('1:  lw   t3, 0(t0)')
        L.append('    slli t4, t2, 5')
        L.append('    srli t5, t2, 27')
        L.append('    or   t2, t4, t5')
        L.append('    xor  t2, t2, t3')
        L.append('    add  t2, t2, t1')
        L.append('    addi t0, t0, 4')
        L.append('    addi t1, t1, -1')
        L.append('    bnez t1, 1b')
        L.append('    sw   t2, %d(t6)' % (0 if which == 'scratch' else 4))
    L.append('    bnez gp, k3_compare')
    L.append('    li   a0, 0x%X' % F_TMR0)
    L.append('    la   t0, k3_cnt_mtip')
    L.append('    lw   t0, 0(t0)')
    L.append('    beqz t0, k3_fail              # pass 0: the storm never fired')
    L.append('    la   t1, k3_cnt0')
    L.append('    sw   t0, 0(t1)')
    L.append('    li   gp, 1')
    L.append('    j    k3_pass_top')
    L.append('')
    L.append('k3_compare:')
    L.append('    li   a0, 0x%X' % F_TMR1)
    L.append('    la   t0, k3_cnt_mtip')
    L.append('    lw   t0, 0(t0)')
    L.append('    la   t1, k3_cnt0')
    L.append('    lw   t1, 0(t1)')
    L.append('    bgeu t1, t0, k3_fail          # pass 1: the storm never fired')
    L.append('    la   t0, k3_sig0')
    L.append('    la   t1, k3_sig1')
    L.append('    li   a0, 0x%X' % F_REG)
    L.append('    li   t2, %d' % len(MP_POOL))
    L.append('1:  lw   t3, 0(t0)')
    L.append('    lw   t4, 0(t1)')
    L.append('    bne  t3, t4, k3_fail          # a0 = 0x%X + pool index' % F_REG)
    L.append('    addi t0, t0, 4')
    L.append('    addi t1, t1, 4')
    L.append('    addi a0, a0, 1')
    L.append('    addi t2, t2, -1')
    L.append('    bnez t2, 1b')
    L.append('    la   t0, k3_ck')
    L.append('    li   a0, 0x%X' % F_CK_SCR)
    L.append('    lw   t1, 0(t0)')
    L.append('    lw   t2, 8(t0)')
    L.append('    bne  t1, t2, k3_fail')
    L.append('    li   a0, 0x%X' % F_CK_WIN)
    L.append('    lw   t1, 4(t0)')
    L.append('    lw   t2, 12(t0)')
    L.append('    bne  t1, t2, k3_fail')
    L.append('    # publish my sums and counts, then DONE')
    L.append('    la   t0, k3_hartid')
    L.append('    lw   t0, 0(t0)')
    L.append('    slli t1, t0, 2')
    L.append('    li   t2, 0x%X' % LEDGER)
    L.append('    add  t1, t1, t2')
    L.append('    lw   t3, %d(x%d)' % (ACC_CTR_OFF, S.R_BASE_A))
    L.append('    sw   t3, %d(t1)' % L_EXPC)
    L.append('    lw   t3, %d(x%d)' % (ACC_GLS_OFF, S.R_BASE_A))
    L.append('    sw   t3, %d(t1)' % L_EXPL)
    L.append('    jal  ra, k3_diag')
    L.append('    li   t3, 0x%X' % DONE_PASS)
    L.append('    add  t3, t3, t0')
    L.append('    sw   t3, %d(t1)' % L_DONE)
    L.append('    bnez t0, k3_tile_pass')
    L.append('    # hart 0: wait for every tile, then the global words')
    L.append('    li   t0, 1')
    L.append('5:  slli t1, t0, 2')
    L.append('    li   t2, 0x%X' % LEDGER)
    L.append('    add  t1, t1, t2')
    L.append('    li   t5, %d' % WAIT_DONE)
    L.append('6:  lw   t3, %d(t1)' % L_DONE)
    L.append('    li   t4, 0x%X' % DONE_PASS)
    L.append('    add  t4, t4, t0')
    L.append('    beq  t3, t4, 7f')
    L.append('    li   a0, 0x%X' % F_TILE)
    L.append('    srli t4, t3, 16')
    L.append('    li   t6, 0x%X' % (DONE_FAIL >> 16))
    L.append('    beq  t4, t6, k3_fail')
    L.append('    addi t5, t5, -1')
    L.append('    bnez t5, 6b')
    L.append('    li   a0, 0x%X' % F_DONE_WAIT)
    L.append('    j    k3_fail')
    L.append('7:  addi t0, t0, 1')
    L.append('    li   t1, %d' % n)
    L.append('    bne  t0, t1, 5b')
    for off_exp, off_word, code in ((L_EXPC, L_GCTR, F_GCTR), (L_EXPL, L_GLS, F_GLS)):
        L.append('    li   a0, 0x%X' % code)
        L.append('    li   t0, 0x%X' % (LEDGER + off_exp))
        L.append('    li   t1, %d' % n)
        L.append('    li   t2, 0')
        L.append('1:  lw   t3, 0(t0)')
        L.append('    add  t2, t2, t3')
        L.append('    addi t0, t0, 4')
        L.append('    addi t1, t1, -1')
        L.append('    bnez t1, 1b')
        L.append('    li   t0, 0x%X' % (LEDGER + off_word))
        L.append('    lw   t3, 0(t0)')
        L.append('    bne  t2, t3, k3_fail')
    L.append('    RVTEST_PASS')
    L.append('')
    L.append('k3_tile_pass:')
    L.append('    li   a0, 0xCAFEBABE')
    L.append('1:  j    1b')
    L.append('')
    L.append('# a0 = failure code. Record it, publish DONE = FAIL|code, then the TB label.')
    L.append('k3_fail:')
    L.append('    la   t0, k3_hartid')
    L.append('    lw   t0, 0(t0)')
    L.append('    slli t1, t0, 2')
    L.append('    li   t2, 0x%X' % LEDGER)
    L.append('    add  t1, t1, t2')
    L.append('    jal  ra, k3_diag')
    L.append('    slli t2, t0, 4')
    L.append('    li   t3, 0x%X' % (LEDGER + L_DIAG))
    L.append('    add  t2, t2, t3')
    L.append('    sw   a0, 0(t2)')
    L.append('    li   t3, 0x%X' % DONE_FAIL)
    L.append('    or   t3, t3, a0')
    L.append('    sw   t3, %d(t1)' % L_DONE)
    L.append('    RVTEST_FAIL')
    L.append('')
    L.append('# k3_diag: DIAG[t0] = {-, msip count, mtip count, last mcause}. Keeps t0, t1.')
    L.append('k3_diag:')
    L.append('    slli t2, t0, 4')
    L.append('    li   t3, 0x%X' % (LEDGER + L_DIAG))
    L.append('    add  t2, t2, t3')
    L.append('    la   t3, k3_cnt_msip')
    L.append('    lw   t4, 0(t3)')
    L.append('    sw   t4, 4(t2)')
    L.append('    lw   t4, 4(t3)')
    L.append('    sw   t4, 8(t2)')
    L.append('    lw   t4, 8(t3)')
    L.append('    sw   t4, 12(t2)')
    L.append('    ret')
    L.append('')

    # ---- handlers
    def msip_part(L):
        L.append('    la   t1, k3_hartid')
        L.append('    lw   t0, 0(t1)')
        L.append('    slli t0, t0, 2')
        L.append('    li   t1, 0x%X' % CLINT)
        L.append('    add  t1, t1, t0')
        L.append('    sw   x0, 0(t1)                # clear MY msip level')
        L.append('    la   t1, k3_cnt_msip')
        L.append('    lw   t0, 0(t1)')
        L.append('    addi t0, t0, 1')
        L.append('    sw   t0, 0(t1)')

    def mtip_part(L, done_label):
        if st.negctrl == 'isr-clobber':
            L.append('    addi x11, x11, 1              # !!! NEGATIVE CONTROL isr-clobber')
        L.append('    la   t1, k3_cmp_ptr')
        L.append('    lw   t1, 0(t1)')
        L.append('    li   t0, -1')
        L.append('    sw   t0, 4(t1)                # disarm: the level drops')
        if std:
            # v1.4.1: the mip.MTIP poll sits between the disarm and the re-arm. Polled after
            # the re-arm (v1.4.0) it raced the next compare: a short DMIN+(rng&DMASK) interval
            # can expire inside the poll window, the level rises again legitimately and the
            # handler failed F_MIP on a healthy core (k6s01, B26-F2 merge campaign).
            L.append('    li   t2, 0x80')
            L.append('    li   t3, %d                 # wait for MTIP to drop before the re-arm'
                     % WAIT_MIP)
            L.append('7:  csrr t0, 0x344')
            L.append('    and  t0, t0, t2')
            L.append('    beqz t0, 8f')
            L.append('    addi t3, t3, -1')
            L.append('    bnez t3, 7b')
            L.append('    li   a0, 0x%X' % F_MIP)
            L.append('    j    k3_fail')
            L.append('8:')
        L.append('    la   t2, k3_cnt_mtip')
        L.append('    lw   t0, 0(t2)')
        L.append('    addi t0, t0, 1')
        L.append('    sw   t0, 0(t2)')
        L.append('    la   t2, k3_storm')
        L.append('    lw   t0, 0(t2)')
        L.append('    beqz t0, %s' % done_label)
        L.append('    la   t2, k3_isr_rng')
        L.append('    lw   t0, 0(t2)')
        _xorshift(L, 't0', 't3')
        L.append('    sw   t0, 0(t2)')
        L.append('    andi t0, t0, %d' % DMASK)
        L.append('    addi t0, t0, %d' % DMIN)
        L.append('    li   t2, 0x%X' % mt)
        L.append('    lw   t2, 0(t2)')
        L.append('    add  t0, t0, t2')
        L.append('    sw   t0, 0(t1)')
        L.append('    sw   x0, 4(t1)                # re-armed')

    def save(L):
        L.append('    addi sp, sp, -16')
        for i, r in enumerate(('t0', 't1', 't2', 't3')):
            L.append('    sw   %s, %d(sp)' % (r, 4 * i))

    def restore(L):
        for i, r in enumerate(('t0', 't1', 't2', 't3')):
            L.append('    lw   %s, %d(sp)' % (r, 4 * i))
        L.append('    addi sp, sp, 16')

    if not std:
        L.append('    # ---- legacy IVT handlers (slots 83, 84): save, clear/disarm, count, iret')
        L.append('k3_msip_isr:')
        save(L)
        msip_part(L)
        restore(L)
        L.append('    iret')
        L.append('k3_mtip_isr:')
        save(L)
        mtip_part(L, '1f')
        L.append('1:')
        restore(L)
        L.append('    iret')
    else:
        L.append('    # ---- standard delivery: one mtvec handler, dispatch on mcause, mret')
        L.append('    .align 2')
        L.append('k3_mtvec:')
        save(L)
        L.append('    .option push')
        L.append('    .option arch, +zicsr')
        L.append('    csrr t0, 0x342                # mcause')
        L.append('    la   t1, k3_mcause')
        L.append('    sw   t0, 0(t1)')
        L.append('    li   t1, 0x80000003')
        L.append('    beq  t0, t1, 1f')
        L.append('    li   t1, 0x80000007')
        L.append('    beq  t0, t1, 2f')
        L.append('    li   a0, 0x%X                # a synchronous exception in a body' % F_EXC)
        L.append('    j    k3_fail')
        L.append('1:')
        msip_part(L)
        # No wait on mip.MSIP: another hart may legitimately raise it again at once, and a
        # re-take only bumps a diagnostic count.
        L.append('    j    6f')
        L.append('2:')
        mtip_part(L, '4f')
        L.append('4:')
        L.append('6:')
        L.append('    .option pop')
        restore(L)
        L.append('    mret')
    L.append('')
    L.append('    .section .ivt, "ax"')
    L.append('    .org 0x14C')
    if std:
        L.append('    jal  zero, 0x0BB00            # 83 msip: parked (mtvec delivery)')
        L.append('    jal  zero, 0x0BB00            # 84 mtip: parked (mtvec delivery)')
    else:
        L.append('    jal  zero, k3_msip_isr        # 83 msip')
        L.append('    jal  zero, k3_mtip_isr        # 84 mtip')
    L.append('    jal  zero, 0x0BB00            # 85 meip: parked')
    L.append('    .previous')
    L.append('')
    L.append('    RVTEST_CODE_END')
    L.append('')

    # ---- data (private: one copy per TCM)
    L.append('  .data')
    L.append('RVTEST_DATA_BEGIN')
    L.append('  TEST_DATA')
    L.append('RVTEST_DATA_END')
    L.append('    .align 6')
    L.append('k3_guard_lo:')
    for i in range(S.GUARD_WORDS):
        L.append('    .word 0x%08X' % (S.GUARD_LO_MAGIC + i))
    L.append('k3_scratch:')
    L.append('    .space %d                   # filled per pass from k3_seed_tab' % S.SCRATCH_BYTES)
    L.append('k3_guard_hi:')
    for i in range(S.GUARD_WORDS):
        L.append('    .word 0x%08X' % (S.GUARD_HI_MAGIC + i))
    L.append('k3_acc_ctr: .word 0               # x8 + %d: my GCTR running sum' % ACC_CTR_OFF)
    L.append('k3_acc_gls: .word 0               # x8 + %d: my GLS running sum' % ACC_GLS_OFF)
    L.append('    .if (k3_acc_ctr - k3_scratch) != %d' % ACC_CTR_OFF)
    L.append('    .error "k3_acc_ctr is not at the offset the body uses"')
    L.append('    .endif')
    L.append('k3_hartid:  .word 0')
    L.append('k3_cmp_ptr: .word 0')
    L.append('k3_isr_rng: .word 0')
    L.append('k3_storm:   .word 0')
    L.append('k3_cnt_msip: .word 0              # +0  (k3_diag reads these three in order)')
    L.append('k3_cnt_mtip: .word 0              # +4')
    L.append('k3_mcause:   .word 0              # +8')
    L.append('k3_ck:      .word 0, 0, 0, 0     # {scratch, window} x pass')
    L.append('k3_cnt0:    .word 0               # mtip count after pass 0')
    L.append('k3_seed_tab:                      # [h] scratch/window seed, [8+h] ISR seed')
    seeds = [(rng.next_u32() | 1) for _ in range(2 * MAX_HARTS)]
    for i in range(0, len(seeds), 4):
        L.append('    .word %s' % ', '.join('0x%08X' % v for v in seeds[i:i + 4]))
    L.append('k3_sig0:    .space %d' % (4 * len(MP_POOL)))
    L.append('k3_sig1:    .space %d' % (4 * len(MP_POOL)))
    L.append('')
    return '\n'.join(L) + '\n'


def build(cfg, name, seed, profile, length, rng, negctrl=None):
    st = MpStream(cfg, seed, profile, length, rng, negctrl=negctrl).build()
    text = render(st, cfg, name, seed, profile, length)
    allow = ('mtvec MODE != 0',) if st.delivery == 'std' else ()
    isa_model.assert_no_forbidden_text(text, allow=allow)
    # the range scan (iret in the census range) applies to range 1 only; check range 2 too
    isa_model.assert_no_forbidden_text(
        text.replace('k3_stream_begin:', 'k3_x_begin:').replace('k3_stream_end:', 'k3_x_end:')
            .replace('k3t_stream_begin:', 'k3_stream_begin:')
            .replace('k3t_stream_end:', 'k3_stream_end:'), allow=allow)
    return st, text
