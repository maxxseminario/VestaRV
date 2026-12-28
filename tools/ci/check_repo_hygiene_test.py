#!/usr/bin/env python3
"""VestaRV: negative controls for the text rules of check_repo_hygiene.py.

Each test adds one fault to a small git repository and expects exit 1 and the place of the
fault; the clean copy must pass. The words are made up, so no real name is needed here.
"""

import contextlib
import io
import os
import shutil
import subprocess
import tempfile
import unittest

import check_repo_hygiene as crh

IGNORE = "*.rcf\n\n# local\n# (%s)\n*acmefab*\n**/NOTES.md\n\n*other*\n" % crh.NAME_MARK


class TextRules(unittest.TestCase):

    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        subprocess.check_call(["git", "init", "-q", self.root])
        self.put(".gitignore", IGNORE)
        self.put(".bazelignore", "xcelium\n")
        self.put("a.py", "# an other word\n")
        self.put("sim/cell_list.txt",
                 "# comment\n$PAD_MODEL\n$MYSHKIN_IP/ram/ram.v\n../../hdl/a.vhd\n./b.v\nc.v\n")

    def put(self, rel, text):
        path = os.path.join(self.root, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as handle:
            handle.write(text)
        subprocess.check_call(["git", "-C", self.root, "add", "-f", rel])

    def run_check(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = crh.main(["--root", self.root])
        return code, out.getvalue()

    def expect(self, place):
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn(place, out)
        self.assertNotIn("acmefab", out.lower())

    def test_clean(self):
        code, out = self.run_check()
        self.assertEqual(code, 0, out)

    def test_name_in_text(self):
        self.put("a.py", "x = 1\n# the AcmeFab pads\n")
        self.expect("a.py:2")

    def test_file_in_text(self):
        self.put("b.vhd", "-- see tb/NOTES.md\n")
        self.expect("b.vhd:1")

    def test_absolute_path_in_list(self):
        self.put("sim/cell_list.txt", "/models/pads.v\n")
        self.expect("cell_list.txt:1")

    def test_home_path_in_list(self):
        self.put("sim/cell_list_b.txt", "c.v\n~/models/pads.v\n")
        self.expect("cell_list_b.txt:2")

    def test_path_behind_variable_in_list(self):
        self.put("sim/cell_list.txt", "$KIT/vendor/pads.v\n")
        self.expect("cell_list.txt:1")

    def test_no_marked_rule_is_an_error(self):
        self.put(".gitignore", "*.rcf\n")
        self.assertEqual(self.run_check()[0], 2)


if __name__ == "__main__":
    unittest.main()
