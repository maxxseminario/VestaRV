#!/usr/bin/env python3
"""VestaRV: keep the open process kits clean.

git tracks the entries of PUBLIC in kits/ and nothing else there; kits/README.md says what
a kit holds. An open kit carries settings and hand-written files only; the PDK is fetched
at the revision in kit.json. This check fails on any other tracked path in kits/, on a
file that names a private kit, on a licence outside ALLOWED_LICENCES, on PDK data, on a
file that .gitignore bans, on the name of a closed foundry and on an absolute local path.
Exit 0 pass, 1 finding, 2 could not run.
"""

import argparse
import json
import os
import re
import subprocess
import sys

# All that git may track in kits/. .gitignore names the same entries. The other checks in
# this folder read this list.
PUBLIC = ("kits/README.md", "kits/sky130/", "kits/template/")

TEMPLATE = "kits/template"

# Names that an ignore rule must match also when they are links.
LOCAL_NAMES = ("kits/" + "other", "kits/private", "genus", "innovus", "signoff_mp", "cpf",
               "std_cells")

# This file makes up names of private kits.
NAME_EXEMPT = ("tools/ci/check_open_kits_test.py",)

KIT_NAME = re.compile(r"(?<![\w.-])kits/(private/)?([A-Za-z0-9][\w.-]*)")

ALLOWED_LICENCES = (
    "Apache-2.0", "MIT", "BSD-2-Clause", "BSD-3-Clause", "ISC", "CC0-1.0",
    "CERN-OHL-P-2.0")

SETTINGS = ("pdk", "licence", "source", "revision", "cell_prefixes")

# Layout, timing, netlist, technology and rule files, and archives that could hide them.
PDK_TYPES = re.compile(
    r"\.(gds|gds2|gdsii|oas|oasis|lef|tlef|def|mag|maglef|magicrc|tech|techlef|lib|db|ndm"
    r"|sp|spi|spice|cir|ckt|cdl|lvs|drc|lydrc|lylvs|lyp|lyt|rules|rcx|itf|nxtgrd|captbl"
    r"|sdf|spef|oa|tar|tgz|zip|7z|zst|xz|bz2|gz)$", re.IGNORECASE)

IMAGES = (".png", ".jpg")

# A hand-written text file in a kit is a few kilobytes.
MAX_TEXT_BYTES = 256 * 1024

# PDK data under another file name.
PDK_CONTENT = (
    ("Liberty library", re.compile(r"^\s*library\s*\(", re.MULTILINE)),
    ("LEF macro", re.compile(r"^\s*MACRO[ \t]+\w+[ \t]*\r?$", re.MULTILINE)),
    ("SPICE subcircuit", re.compile(r"^\s*\.subckt\s", re.MULTILINE | re.IGNORECASE)),
    ("Magic layout", re.compile(r"\Amagic\r?\ntech\s")),
)

# "All rights reserved" alone is not here: BSD files carry it.
CLOSED_TERMS = re.compile(
    r"\bconfidential\b|\bproprietary\b|\btrade secret|non-?disclosure|\bunder NDA\b",
    re.IGNORECASE)

# Foundries whose kits need a signed agreement.
CLOSED_FOUNDRIES = re.compile(
    r"(?<![a-z0-9])(tsmc|umc(?![a-z])|smic(?![a-z])|samsung|tower ?jazz"
    r"|tower semiconductor|x-?fab(?![a-z])|powerchip|magnachip|dongbu|intel foundry)",
    re.IGNORECASE)

LOCAL_PATH = re.compile(
    r"(?<![\w.$}~/-])/(home|users|root|mnt|media|opt|srv|scratch|nfs|tools|eda|cad|proj"
    r"|projects)/|\b[A-Z]:\\|file://", re.IGNORECASE)

SPDX = re.compile(r"SPDX-License-Identifier:[ \t]*([^\r\n]*)")
COPYRIGHT = re.compile(r"copyright\s+(\(c\)|\d{4}|©)", re.IGNORECASE)
PLACEHOLDER = re.compile(r"<[a-z][a-z0-9 _.-]*>")


def stray_kit_paths(paths):
    """The paths in kits/ that PUBLIC does not name.

    A link or a submodule in place of a public kit has no path below it, so it is stray.
    """
    return [p for p in paths
            if re.match(r"kits(/|$)", p, re.IGNORECASE)
            and not any(p.startswith(e) if e.endswith("/") else p == e for e in PUBLIC)]


class ToolError(Exception):
    """The check could not run."""


def run_git(root, args, stdin=None, ok=(0,)):
    """The NUL-separated output of a git command."""
    try:
        proc = subprocess.Popen(["git", "-C", root] + args, stdin=subprocess.PIPE,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        out, err = proc.communicate(stdin)
    except OSError as exc:
        raise ToolError("cannot run git: %s" % exc)
    if proc.returncode not in ok:
        raise ToolError("git %s: %s" % (args[0], err.decode("utf-8", "replace").strip()))
    return [p for p in out.decode("utf-8", "surrogateescape").split("\0") if p]


def tracked_modes(root):
    """Path to mode for every tracked file."""
    modes = {}
    for entry in run_git(root, ["ls-files", "-s", "-z"]):
        info, path = entry.split("\t", 1)
        modes[path] = info.split()[0]
    return modes


def ignored(root, paths):
    """The tracked paths that an ignore rule matches."""
    if not paths:
        return []
    stdin = "\0".join(paths).encode("utf-8", "surrogateescape")
    # Exit 1 means that no path matches.
    return run_git(root, ["-c", "core.excludesFile=/dev/null", "check-ignore", "--no-index",
                          "-z", "--stdin"], stdin, ok=(0, 1))


def check_settings(kit, text, files, is_template):
    """Findings on kit.json. Returns the cell prefixes too."""
    where = kit + "/kit.json"
    try:
        data = json.loads(text)
    except ValueError as exc:
        return ["%s: not valid JSON: %s" % (where, exc)], []
    if not isinstance(data, dict) or sorted(data) != sorted(SETTINGS):
        return ["%s: the keys must be exactly %s" % (where, ", ".join(SETTINGS))], []
    prefixes = data["cell_prefixes"]
    if not (isinstance(prefixes, list) and prefixes
            and all(isinstance(p, str) and p for p in prefixes)):
        return ["%s: cell_prefixes must be a list of names" % where], []
    if is_template:
        return [], []

    found = []
    if not re.match(r"^[A-Za-z0-9_-]+$", str(data["pdk"])):
        found.append("%s: pdk is not a PDK name" % where)
    if data["licence"] not in ALLOWED_LICENCES:
        found.append("%s: licence %s is not allowed" % (where, data["licence"]))
    if not str(data["source"]).startswith("https://"):
        found.append("%s: source must be an https address" % where)
    if not re.match(r"^[0-9a-f]{40}$", str(data["revision"])):
        found.append("%s: revision must be a full commit hash, not a branch or tag" % where)
    elif str(data["revision"])[:8] not in files.get(kit + "/README.md", ""):
        found.append("%s/README.md: does not name PDK revision %s"
                     % (kit, data["revision"][:8]))
    if any(PLACEHOLDER.search(p) for p in prefixes):
        found.append("%s: cell_prefixes is not filled in" % where)
    return found, prefixes


def check_text(path, text, prefixes):
    """Findings on the content of one text file."""
    found = []

    def at(match, message):
        found.append("%s:%d: %s" % (path, text.count("\n", 0, match.start()) + 1, message))

    spdx = list(SPDX.finditer(text))
    for match in spdx:
        names = re.findall(r"[A-Za-z0-9.+-]+", match.group(1).split("*/")[0])
        names = [n for n in names if n not in ("AND", "OR", "WITH") and n.strip("-")]
        for name in names or ["(none)"]:
            if name not in ALLOWED_LICENCES:
                at(match, "licence %s is not allowed" % name)
    owner = COPYRIGHT.search(text)
    if owner and not spdx:
        at(owner, "copyright line without an SPDX-License-Identifier")

    for label, pattern in PDK_CONTENT:
        match = pattern.search(text)
        if match:
            at(match, "PDK data: %s" % label)
    if prefixes:
        cells = r"^[ \t]*(\(\*[^\n]*?\*\)\s*)?(module|primitive)\s+\\?((?:%s)\w*)" % (
            "|".join(re.escape(p) for p in prefixes))
        for match in re.finditer(cells, text, re.MULTILINE):
            # An empty declaration is needed to instantiate a cell; a model is PDK data.
            if "blackbox" not in (match.group(1) or ""):
                at(match, "PDK data: model of cell %s" % match.group(3))

    for pattern, message in ((CLOSED_TERMS, "closed licence term"),
                             (CLOSED_FOUNDRIES, "closed foundry"),
                             (LOCAL_PATH, "absolute local path")):
        for match in pattern.finditer(text):
            at(match, "%s: %s" % (message, match.group(0)))
    return found


def check_ignore_rules(root):
    """.gitignore must open kits/ for PUBLIC only."""
    try:
        with open(os.path.join(root, ".gitignore")) as handle:
            lines = handle.read().splitlines()
    except (IOError, OSError) as exc:
        raise ToolError("cannot read .gitignore: %s" % exc)
    opened = sorted(l for l in lines if re.match(r"!/?(\*\*/)?kits\b", l))
    found = []
    if opened != sorted("!/" + entry for entry in PUBLIC):
        found.append(".gitignore: the exceptions for kits/ differ from PUBLIC")
    covered = ignored(root, LOCAL_NAMES)
    found += [".gitignore: no rule for %s" % n for n in LOCAL_NAMES if n not in covered]
    return found


def check_names(root, modes):
    """Tracked text that names a kit which is not public. The name is not printed."""
    public = [os.path.basename(entry.rstrip("/")) for entry in PUBLIC] + ["private"]
    found = []
    for path in run_git(root, ["grep", "-I", "-l", "-z", "kits/"], ok=(0, 1)):
        if path in NAME_EXEMPT or modes.get(path) not in ("100644", "100755"):
            continue
        with open(os.path.join(root, path), "rb") as handle:
            text = handle.read().decode("utf-8", "replace")
        for match in KIT_NAME.finditer(text):
            if match.group(1) or match.group(2).rstrip(".") not in public:
                found.append("%s:%d: names a kit that is not public"
                             % (path, text.count("\n", 0, match.start()) + 1))
    return found


def check_files(root, paths, modes):
    """Findings on the files themselves, and the text of each text file."""
    found = ["%s: matches an ignore rule" % p for p in ignored(root, paths)]
    texts = {}
    for path in paths:
        if CLOSED_FOUNDRIES.search(path):
            found.append("%s: closed foundry in the file name" % path)
        if modes[path] not in ("100644", "100755"):
            found.append("%s: links and submodules are not allowed" % path)
            continue
        if PDK_TYPES.search(path):
            found.append("%s: PDK file type" % path)
            continue
        try:
            with open(os.path.join(root, path), "rb") as handle:
                data = handle.read()
        except (IOError, OSError) as exc:
            raise ToolError("cannot read %s: %s" % (path, exc))
        if path.lower().endswith(IMAGES):
            continue
        if b"\0" in data:
            found.append("%s: binary file" % path)
            continue
        if len(data) > MAX_TEXT_BYTES:
            found.append("%s: %d bytes, more than %d" % (path, len(data), MAX_TEXT_BYTES))
        texts[path] = data.decode("utf-8", "replace")
    return found, texts


def check_kit(kit, texts):
    """Findings on one kit folder as a whole. texts holds the files of all kits."""
    is_template = kit == TEMPLATE
    found, prefixes = check_settings(kit, texts[kit + "/kit.json"], texts, is_template)
    if kit + "/README.md" not in texts:
        found.append("%s: no README.md" % kit)
    config = kit + "/config.yaml"
    if not is_template and PLACEHOLDER.search(texts.get(config, "")):
        found.append("%s: a value from the template is not filled in" % config)
    for path in sorted(p for p in texts if p.startswith(kit + "/")):
        found += check_text(path, texts[path], prefixes)
        for match in SPDX.finditer(texts[path]):
            # MIT is the licence of the repository.
            for name in ALLOWED_LICENCES:
                licence = "%s/LICENSES/%s.txt" % (kit, name)
                if name != "MIT" and name in match.group(1).split() and licence not in texts:
                    found.append("%s: %s is missing" % (path, licence))
    return found


def main(argv):
    parser = argparse.ArgumentParser(description="Fail if an open process kit is not clean.")
    parser.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.dirname(
        os.path.abspath(__file__)))), help="repo root (default: inferred from this script)")
    args = parser.parse_args(argv)
    try:
        modes = tracked_modes(args.root)
        kits = [entry.rstrip("/") for entry in PUBLIC if entry.endswith("/")]
        for kit in kits:
            if modes.get(kit + "/kit.json") not in ("100644", "100755"):
                raise ToolError("%s/kit.json is not tracked" % kit)
        stray = stray_kit_paths(modes)
        paths = sorted(p for p in modes if p.startswith("kits/") and p not in stray)
        found = ["%s: only the public kits are tracked in kits/" % p for p in sorted(stray)]
        found += check_ignore_rules(args.root) + check_names(args.root, modes)
        more, texts = check_files(args.root, paths, modes)
        found += more
        for path in paths:
            if path.count("/") == 1:
                found += check_text(path, texts.get(path, ""), [])
        for kit in kits:
            found += check_kit(kit, texts)
    except ToolError as exc:
        sys.stderr.write("ERROR: %s\n" % exc)
        return 2
    if found:
        print("FAIL: %d finding(s) in the open kits:" % len(found))
        for line in found:
            print("  %s" % line)
        print("  The rules are in kits/README.md.")
        return 1
    print("OK: %d file(s) in %s; nothing else is tracked in kits/"
          % (len(paths), ", ".join(kits)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
