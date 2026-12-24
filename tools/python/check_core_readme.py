#!/usr/bin/env python3
# coding: utf-8
"""VestaRV: the core's README against its sources.

    python3 tools/python/check_core_readme.py [DIR]

DIR (default hdl/common/vesta) holds README.md and the core's VHDL. The table headed "State" must
name every value of cpu_state in vesta_pkg.vhd once, and nothing else; the table headed "File" must
name every VHDL file in DIR once, and nothing else. Exit 0 = pass, 1 = finding, 2 = could not run.
"""

from __future__ import print_function

import io
import os
import re
import sys

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TYPE_RE = re.compile(r"\btype\s+cpu_state\s+is\s*\(([^)]*)\)", re.IGNORECASE)
NAME_RE = re.compile(r"`([^`]+)`")
GROUP_RE = re.compile(r"\*\*[^*]+\*\*$")


class InputError(Exception):
    """An input is missing or has no table or type to check: exit 2, never a pass."""


def read(path):
    try:
        with io.open(path, encoding="utf-8") as handle:
            return handle.read()
    except (IOError, OSError, UnicodeDecodeError) as err:
        raise InputError("cannot read %s: %s" % (path, err))


def declared_states(package):
    code = re.sub(r"--[^\n]*", "", package)
    match = TYPE_RE.search(code)
    if not match:
        raise InputError("vesta_pkg.vhd: no cpu_state type found")
    return [name.strip() for name in match.group(1).split(",")]


def first_column(readme, header):
    """The first cell of every row below the one table whose first heading is header."""
    tables = []
    in_table = False
    for line in readme.splitlines():
        if not line.startswith("|"):
            in_table = False
            continue
        cell = line.split("|")[1].strip()
        if cell == header:
            in_table = True
            tables.append([])
        elif in_table and cell.strip("-: "):
            tables[-1].append(cell)
    if len(tables) != 1:
        raise InputError("README.md: %d tables headed '%s', expected 1" % (len(tables), header))
    return tables[0]


def compare(what, listed, expected):
    findings = []
    for name in expected:
        if name not in listed:
            findings.append("%s %s is missing from README.md" % (what, name))
    for name in sorted(set(listed)):
        if name not in expected:
            findings.append("%s %s in README.md does not exist" % (what, name))
        if listed.count(name) > 1:
            findings.append("%s %s is listed %d times" % (what, name, listed.count(name)))
    return findings


def table_names(readme, header):
    names = []
    for cell in first_column(readme, header):
        if GROUP_RE.match(cell):
            continue
        match = NAME_RE.search(cell)
        names.append(match.group(1) if match else cell)
    return names


def main(argv):
    core = argv[0] if argv else os.path.join(REPO_ROOT, "hdl", "common", "vesta")
    try:
        readme = read(os.path.join(core, "README.md"))
        states = declared_states(read(os.path.join(core, "vesta_pkg.vhd")))
        files = sorted(f for f in os.listdir(core) if f.lower().endswith((".vhd", ".vhdl")))
        findings = compare("state", table_names(readme, "State"), states)
        findings += compare("file", table_names(readme, "File"), files)
    except InputError as err:
        print("check_core_readme: " + str(err), file=sys.stderr)
        return 2
    for finding in findings:
        print("FAIL: " + finding)
    if findings:
        return 1
    print("OK: %d states and %d files" % (len(states), len(files)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
