#!/usr/bin/env python3
"""Offline tests for ant25_baseline_gate.py: python3 tools/pnr/ant25_baseline_gate_test.py"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ant25_baseline_gate as g  # noqa: E402

BASE = """RULECHECK A.R.1 ........................... TOTAL Result Count = 0 (0)
RULECHECK B.WARN.1 .............. TOTAL Result Count = 13 (76)
RULECHECK C.R.2 ............ TOTAL Result Count = 0
"""
SAME = BASE
NEW = BASE.replace("A.R.1 ........................... TOTAL Result Count = 0 (0)",
                   "A.R.1 ........................... TOTAL Result Count = 1 (1)")
MORE = BASE.replace("= 13 (76)", "= 14 (77)")
DROP = "mcu0/afe1/CTS_7 M1 {1344.099 1359.900 1344.100 1359.901}\n"


class Parse(unittest.TestCase):
    def test_counts(self):
        self.assertEqual(g.parse_counts(BASE), {"B.WARN.1": (13, 76)})

    def test_no_flat_count(self):
        self.assertEqual(g.parse_counts("RULECHECK X ..... TOTAL Result Count = 2\n"), {"X": (2, 2)})

    def test_antdrop(self):
        self.assertEqual(g.parse_antdrop("\n" + DROP + "\n"), [DROP.strip()])


class Judge(unittest.TestCase):
    def test_nothing_dropped_passes_whatever_the_deck_says(self):
        self.assertTrue(g.judge([], g.parse_counts(NEW), g.parse_counts(BASE))[0])

    def test_dropped_and_baseline_passes(self):
        self.assertTrue(g.judge([DROP], g.parse_counts(SAME), g.parse_counts(BASE))[0])

    def test_dropped_and_a_new_rule_fails(self):
        self.assertFalse(g.judge([DROP], g.parse_counts(NEW), g.parse_counts(BASE))[0])

    def test_dropped_and_a_grown_count_fails(self):
        self.assertFalse(g.judge([DROP], g.parse_counts(MORE), g.parse_counts(BASE))[0])

    def test_dropped_and_a_vanished_rule_fails(self):
        self.assertFalse(g.judge([DROP], {}, g.parse_counts(BASE))[0])


class Cli(unittest.TestCase):
    def _w(self, d, name, text):
        p = os.path.join(d, name)
        with open(p, "w") as fh:
            fh.write(text)
        return p

    def test_exit_codes(self):
        with tempfile.TemporaryDirectory() as d:
            drop = self._w(d, "x.antdrop", DROP)
            empty = self._w(d, "e.antdrop", "")
            base = self._w(d, "b.rpt", BASE)
            new = self._w(d, "n.rpt", NEW)
            self.assertEqual(g.main(["--antdrop", drop, "--report", base, "--baseline", base]), 0)
            self.assertEqual(g.main(["--antdrop", drop, "--report", new, "--baseline", base]), 1)
            self.assertEqual(g.main(["--antdrop", empty, "--report", new, "--baseline", base]), 0)
            missing = os.path.join(d, "none.antdrop")
            self.assertEqual(g.main(["--antdrop", missing, "--report", base, "--baseline", base]), 2)
            self.assertEqual(g.main(["--antdrop", missing, "--report", base, "--baseline", base,
                                     "--allow-missing-antdrop"]), 0)


if __name__ == "__main__":
    unittest.main()
