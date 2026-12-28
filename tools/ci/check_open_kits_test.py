#!/usr/bin/env python3
"""VestaRV: tests of check_open_kits.py, and of the kits/ rule in two other checks.

Each test copies the tracked kits into a new git repository, adds one fault and
expects the finding for that fault. The clean copy must pass.
"""

import contextlib
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

import check_bazelignore
import check_open_kits as cok
import check_repo_hygiene

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


class OpenKits(unittest.TestCase):

    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.git("init", "-q")
        for path in cok.tracked_modes(ROOT):
            if path in (".gitignore", ".bazelignore") or path.startswith("kits/"):
                with open(os.path.join(ROOT, path), "rb") as handle:
                    self.put(path, handle.read())

    def git(self, *args):
        subprocess.check_call(["git", "-C", self.root] + list(args))

    def put(self, path, data):
        full = os.path.join(self.root, path)
        if not os.path.isdir(os.path.dirname(full)):
            os.makedirs(os.path.dirname(full))
        with open(full, "wb") as handle:
            handle.write(data if isinstance(data, bytes) else data.encode("utf-8"))

    def run_check(self):
        self.git("add", "-A", "-f")
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            code = cok.main(["--root", self.root])
        return code, out.getvalue()

    def expect(self, message, path=None, data=""):
        if path:
            self.put(path, data)
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn(message, out)
        self.assertIn("FAIL: 1 finding", out)

    def settings(self, **change):
        path = "kits/sky130/kit.json"
        with open(os.path.join(self.root, path)) as handle:
            data = json.load(handle)
        data.update(change)
        self.put(path, json.dumps(data))

    # Clean trees

    def test_clean(self):
        code, out = self.run_check()
        self.assertEqual(code, 0, out)

    def test_allowed_content(self):
        self.put("kits/sky130/cells/ram.v",
                 "// SPDX-License-Identifier: Apache-2.0\n// Copyright 2026 A. Author\n"
                 "(* blackbox *)\nmodule sky130_sram_demo (input clk);\nendmodule\n"
                 "module ram_wrap (input clk);\n  sky130_sram_demo ram (.clk(clk));\nendmodule\n")
        self.put("kits/sky130/run.sh", "#!/usr/bin/env bash\nls \"$HOME/tools/x\" ../home/x\n")
        self.put("kits/sky130/note.md", "cosmic, humcode, https://example.org/home/page\n")
        code, out = self.run_check()
        self.assertEqual(code, 0, out)

    # What git tracks in kits/

    def fail_all(self, path):
        """The three checks must reject a path that is added with git add -f."""
        self.git("add", "-A", "-f")
        for check in (cok, check_repo_hygiene, check_bazelignore):
            out = io.StringIO()
            with self.subTest(check.__name__), contextlib.redirect_stdout(out):
                self.assertEqual(check.main(["--root", self.root]), 1)
                self.assertIn(path, out.getvalue())

    def test_git_adds_only_public_kits(self):
        for path in ("kits/kit9/a.tcl", "kits/private/kit9/a.tcl", "kits/a.txt",
                     "kits/sky130/src/ram_wrap.v", "kits/sky130/src/vesta.v",
                     "kits/sky130/runs/x/a.txt"):
            self.put(path, "x\n")
        for link in ("kits/kit8", "genus", "innovus", "signoff_mp", "cpf", "std_cells"):
            os.symlink("/usr", os.path.join(self.root, link))
        self.git("add", "-A")
        paths = list(cok.tracked_modes(self.root))
        self.assertIn("kits/sky130/src/ram_wrap.v", paths)
        paths.remove("kits/sky130/src/ram_wrap.v")
        self.assertEqual(sorted(paths), sorted(
            p for p in cok.tracked_modes(ROOT)
            if p in (".gitignore", ".bazelignore") or p.startswith("kits/")))

    def test_private_kit(self):
        self.put("kits/private/kit9/a.tcl", "")
        self.fail_all("kits/private/kit9/a.tcl")

    def test_kit_in_the_wrong_place(self):
        self.put("kits/kit9/a.tcl", "")
        self.fail_all("kits/kit9/a.tcl")

    def test_loose_file(self):
        self.put("kits/a.txt", "")
        self.fail_all("kits/a.txt")

    def test_page_is_checked(self):
        self.expect("kits/README.md:1: closed foundry", "kits/README.md", "tsmc\n")

    def test_link_in_kits(self):
        os.symlink("/usr", os.path.join(self.root, "kits/kit9"))
        self.fail_all("kits/kit9")

    def test_private_is_a_link(self):
        os.symlink("/usr", os.path.join(self.root, "kits/private"))
        self.fail_all("kits/private")

    def test_public_kit_is_a_link(self):
        self.assertEqual(cok.stray_kit_paths(
            ["kits", "kits/sky130", "Kits/sky130/a", "kits/sky1300/a", "kits/sky130/a"]),
            ["kits", "kits/sky130", "Kits/sky130/a", "kits/sky1300/a"])

    def test_local_folder_that_bazel_walks(self):
        self.git("add", "-A")
        os.makedirs(os.path.join(self.root, "kits/private/kit9"))
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(check_bazelignore.main(["--root", self.root]), 0)
            os.makedirs(os.path.join(self.root, "kits/kit9"))
            self.assertEqual(check_bazelignore.main(["--root", self.root]), 1)

    def test_bazelignore_names_private(self):
        path = os.path.join(self.root, ".bazelignore")
        with open(path) as handle:
            text = handle.read()
        self.put(".bazelignore", text.replace("kits/private\n", ""))
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(check_bazelignore.main(["--root", self.root, "--no-git"]), 1)

    def test_rename_and_link_on_a_branch(self):
        """The scan of a branch sees a file that is moved or replaced by a link."""
        commit = ["-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-q", "-m"]
        self.put("a.txt", "one\ntwo\nthree\n")
        self.git("add", "-A")
        self.git(*(commit + ["base"]))
        self.git("tag", "base")
        for change in ("move", "link"):
            self.git("reset", "-q", "--hard", "base")
            if change == "move":
                os.makedirs(os.path.join(self.root, "kits/kit9"))
                self.git("mv", "-f", "a.txt", "kits/kit9/a.txt")
            else:
                shutil.rmtree(os.path.join(self.root, "kits/template"))
                os.symlink("/usr", os.path.join(self.root, "kits/template"))
                self.git("add", "-A", "-f")
            self.git(*(commit + [change]))
            with self.subTest(change), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(
                    check_repo_hygiene.main(["--root", self.root, "--base", "base"]), 1)

    def test_ignore_rules(self):
        with open(os.path.join(self.root, ".gitignore")) as handle:
            text = handle.read()
        cases = (("/kits/*\n", "", "no rule for kits/private"),
                 ("!/kits/template/\n", "!/kits/template/\n!/kits/kit9/\n", "differ from PUBLIC"),
                 ("!/kits/template/\n", "", "differ from PUBLIC"),
                 ("/genus\n", "", "no rule for genus"))
        for old, new, message in cases:
            with self.subTest(message):
                self.assertIn(old, text)
                self.put(".gitignore", text.replace("\n" + old, "\n" + new))
                code, out = self.run_check()
                self.assertEqual(code, 1, out)
                self.assertIn(message, out)

    def test_name_of_a_private_kit(self):
        for line in ("see kits/private/kit9/x", "source kits/kit9/run.sh", "../kits/kit9"):
            with self.subTest(line):
                self.expect("a.md:1: names a kit that is not public", "a.md", line + "\n")
                self.assertNotIn("kit9", self.run_check()[1])

    def test_allowed_names(self):
        self.put("a.md", "kits/ kits/private/ kits/private/<kit>/ kits/<kit> kits/sky130/x "
                         "design_kits/x kits/README.md.\n")
        self.assertEqual(self.run_check()[0], 0)

    # Licence

    def test_licence_text(self):
        os.remove(os.path.join(self.root, "kits/sky130/LICENSES/Apache-2.0.txt"))
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        for name in ("impl", "signoff"):
            self.assertIn("src/%s.sdc: kits/sky130/LICENSES/Apache-2.0.txt is missing" % name, out)

    def test_licence_tag(self):
        self.expect("licence GPL-3.0-only is not allowed", "kits/sky130/a.v",
                    "// SPDX-License-Identifier: GPL-3.0-only\n")

    def test_licence_expression(self):
        self.expect("licence GPL-2.0-only is not allowed", "kits/sky130/a.c",
                    "/* SPDX-License-Identifier: Apache-2.0 AND GPL-2.0-only */\n")

    def test_copyright_without_licence(self):
        self.expect("without an SPDX", "kits/sky130/a.v", "// Copyright 2020 A. Company\n")

    def test_closed_term(self):
        self.expect("closed licence term", "kits/sky130/a.v", "// Company Confidential\n")

    def test_pdk_licence(self):
        self.settings(licence="Proprietary-1.0")
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        self.assertIn("licence Proprietary-1.0 is not allowed", out)

    # PDK data

    def test_pdk_types(self):
        for name in ("a.lib", "a.tlef", "a.spice", "a.lib.gz", "a.lydrc", "a.MAG"):
            path = "kits/sky130/pdk/" + name
            with self.subTest(name):
                self.expect(path + ": PDK file type", path)
            os.remove(os.path.join(self.root, path))

    def test_pdk_content(self):
        cases = {
            "Liberty library": 'library ("hd_tt") {\n',
            "LEF macro": "MACRO inv_1\n  CLASS CORE ;\n",
            "SPICE subcircuit": "* inv\n.SUBCKT inv A Y\n",
            "Magic layout": "magic\ntech sky130A\n",
            "model of cell sky130_fd_sc_hd__inv_1":
                "module sky130_fd_sc_hd__inv_1 (Y, A);\n  not (Y, A);\nendmodule\n",
        }
        for message in sorted(cases):
            with self.subTest(message):
                self.expect("PDK data: " + message, "kits/sky130/a.txt", cases[message])

    def test_binary(self):
        self.expect("binary file", "kits/sky130/a.dat", b"\0\6\0\2")

    def test_large_text(self):
        self.expect("more than", "kits/sky130/a.txt", "x\n" * cok.MAX_TEXT_BYTES)

    def test_link(self):
        os.symlink("/usr", os.path.join(self.root, "kits/sky130/pdk"))
        self.expect("links and submodules")

    # Ignore rules

    def test_ignored_file(self):
        self.expect("kits/sky130/src/vesta.v: matches an ignore rule", "kits/sky130/src/vesta.v")

    def test_new_exception_does_not_open_a_pdk_type(self):
        self.put("kits/sky130/a.gds", "")
        self.expect("kits/sky130/a.gds: PDK file type", "kits/sky130/.gitignore", "!*.gds\n")

    # Names and paths

    def test_closed_foundry(self):
        for name in ("TSMC", "umc65", "my_tsmc_lib", "X-FAB"):
            with self.subTest(name):
                self.expect("closed foundry", "kits/sky130/a.md", "like " + name + "\n")

    def test_closed_foundry_in_file_name(self):
        self.expect("closed foundry in the file name", "kits/sky130/umc_notes.md")

    def test_local_path(self):
        for line in ("/home/me/pdk", "PDK=/opt/pdk/x", '"/Users/me/x"', "C:\\pdk"):
            with self.subTest(line):
                self.expect("absolute local path", "kits/sky130/a.md", line + "\n")

    # Settings

    def test_revision_must_be_pinned(self):
        self.settings(revision="main")
        self.expect("must be a full commit hash")

    def test_readme_names_the_revision(self):
        self.settings(revision="0" * 40)
        self.expect("does not name PDK revision 00000000")

    def test_unknown_key(self):
        self.settings(extra=1)
        self.expect("the keys must be exactly")

    def add_kit(self, source):
        """Copy a kit to kits/newkit and make it public."""
        shutil.copytree(os.path.join(self.root, source), os.path.join(self.root, "kits/newkit"))
        with open(os.path.join(self.root, ".gitignore"), "a") as handle:
            handle.write("!/kits/newkit/\n")
        patch = mock.patch.object(cok, "PUBLIC", cok.PUBLIC + ("kits/newkit/",))
        patch.start()
        self.addCleanup(patch.stop)

    def test_unfilled_template_is_not_a_kit(self):
        self.add_kit(cok.TEMPLATE)
        code, out = self.run_check()
        self.assertEqual(code, 1, out)
        for message in ("newkit/kit.json: pdk", "newkit/kit.json: licence",
                        "newkit/kit.json: source", "newkit/kit.json: revision",
                        "newkit/kit.json: cell_prefixes", "newkit/config.yaml"):
            self.assertIn(message, out)

    def test_second_kit(self):
        self.add_kit("kits/sky130")
        self.assertEqual(self.run_check()[0], 0)
        self.expect("kits/newkit/a.md:1: closed foundry", "kits/newkit/a.md", "tsmc\n")

    # Could not run

    def test_missing_kit(self):
        os.remove(os.path.join(self.root, "kits/sky130/kit.json"))
        code, out = self.run_check()
        self.assertEqual(code, 2, out)

    def test_no_git(self):
        shutil.rmtree(os.path.join(self.root, ".git"))
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(cok.main(["--root", self.root]), 2)


if __name__ == "__main__":
    unittest.main()
