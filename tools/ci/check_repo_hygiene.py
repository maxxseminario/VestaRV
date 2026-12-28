#!/usr/bin/env python3
"""VestaRV: catch EDA and build output leaking into git.

Six things are policed: tracked *.rcf firmware images, which are globally gitignored with
exactly one documented negation (RCF_BLESSED_DIR); files over a size ceiling, past which a
file is almost certainly generated; tracked files under a .bazelignore'd EDA tree;
local flow files (LOCAL_ONLY); text that names a local-only file (NAME_MARK); and a kit path
in a cell list (LIST_LINE). --base
grades only what the branch touched. Exit 0 pass, 1 something unwanted, 2 not live.
"""

import argparse
import os
import re
import subprocess
import sys

from check_open_kits import stray_kit_paths

# THE SIZE CEILING.
#
# 16 MiB, chosen by measurement rather than taste: the largest tracked file at
# the time this check was written is platform/.../myshkin_layout.png at
# 11.9 MiB (three copies of it), with implementations/asic/myshkin-2025-11/
# docs/TRM.pdf next at 10.0 MiB.
#
# The ceiling sits above those so HEAD passes honestly, and well below the
# size of anything the EDA flows emit, which is what it is really aimed at.
# Lowering it is a decision about those existing files and belongs in a
# commit that deals with them.
DEFAULT_MAX_BYTES = 16 * 1024 * 1024

# THE ONE BLESSED *.rcf LOCATION.
#
# .gitignore excludes *.rcf globally and then negates it for exactly one
# directory, with the reason written out at the negation:
#
#     !tools/cosim/gate/*.rcf
#
# That file is the canonical boot ROM image both sides of the COSIM_BOOT
# lockstep execute, so a silent change to it is a silent change to the pinned
# gate numbers, and tracking it is the point.
#
# This constant must stay in step with that negation. Widening it is how the
# .rcf rule gets hollowed out, so a diff that adds a directory here needs the
# matching .gitignore negation and a reason next to it.
RCF_BLESSED_DIR = "tools/cosim/gate"

# WHAT STAYS LOCAL.
#
# Local flow files, not tracked. Kept in step with the same entries in .gitignore,
# which "git add -f" can bypass. kits/ has a list of its own, PUBLIC in check_open_kits.py.
LOCAL_ONLY = re.compile(
    r"^(genus|innovus|innovus_mp|signoff_mp|cpf|std_cells|private|xcelium)(/|$)"
    r"|^tools/pnr/(?!die_logo/)"
    r"|^tools/cosim/gate/flow/"
    r"|^tools/python/(\w*InnovusPins\.py|MCU\.io|fix_lef_from_abstract\.py"
    r"|remove_metal_from_lef\.py|cdl_remove_pin_labels\.py|generate_analog_corners_pcf\.py)$"
    r"|\.(genus|innovus)\.tcl$"
    r"|\.(lef|tlef|def|cdl|sdf|spef|cpf|oas|gds2)(\.gz)?$", re.IGNORECASE)

# WHAT MAY BE TRACKED UNDER AN IGNORED TREE.
#
# KEPT IN STEP with TRACKED_CONTENT_ALLOWED in tools/ci/check_bazelignore.py.
# The two checks grade the same question from opposite ends - that one walks
# the ignored trees, this one walks the tracked files - so a pattern added to
# one belongs in the other in the same commit.
#
# The EDA trees above are ignored by bazel because ~374 GB of what is in them
# is generated output and none of it is a build input. That is still true.
#
# Those same directories are also where every hand-written flow script in the
# project lives - the Genus and Innovus run scripts, the signoff Makefile,
# lvs.sh and its lvs_include_* files, the LVS netlist derivations, the OA
# reference-library builders. Those were tracked briefly and are
# untracked again by owner decision, so the EDA trees
# carry nothing tracked at all and git is not their backup.
#
# The rule here is NOT "this tree may carry tracked files". It is "this tree
# may carry tracked files THAT MATCH THESE PATTERNS". A blanket exemption
# would retire the leak detector for the tree; a pattern list keeps it, and
# keeps it aimed at exactly the thing it was built to catch - a GDS, a
# report, a database or a netlist arriving under signoff_mp/ or innovus/ by
# way of a wide "git add -f".
#
# Widening a list here is how that protection gets hollowed out, so a diff
# that adds a pattern needs the matching .gitignore negation and a reason.
# "**" means the whole tree is exempt and should be used only where the
# directory is hand-written input throughout.
#
# Patterns are shell globs matched against the workspace-relative path. "*"
# does NOT cross a "/"; "**" does.
TRACKED_CONTENT_ALLOWED = {
    # The negative-control seed patches: hand-written inputs that happen to
    # live next to generated output. Exempt throughout, as they always were -
    # "**" is the whole-tree form and crosses directory separators.
    "verification/isa/negctrl": ("**",),

    # genus / innovus / signoff_mp / cpf carried pattern lists here while their
    # flow scripts were tracked. Those trees
    # were untracked again at the owner's request and .gitignore
    # ignores them wholesale, so nothing under them may be tracked at all and
    # the lists are gone. Re-adding one needs the matching .gitignore negation
    # and a reason, in the same commit -- see the header above.
}

# NAMES THAT STAY OUT OF THE TEXT.
#
# The words are not listed here: they are the patterns of .gitignore below a comment line
# with NAME_MARK, up to the next empty line. The files in NAME_EXEMPT hold such a rule.
NAME_MARK = "check_repo_hygiene.py: not in the text"
NAME_EXEMPT = (".gitignore", ".bazelignore", "tools/ci/", "tools/python/check_doc_links.py")

# WHAT A CELL LIST MAY HOLD.
#
# A path inside the repository or a variable of cdspaths.sh. Only the folder of our own
# memory macros takes a path behind the variable.
LIST_NAME = re.compile(r"(^|/)cell_list[^/]*\.txt$")
LIST_LINE = re.compile(r"^(#.*|\$\w+|\$MYSHKIN_IP/\S+|[\w.][^\s$:]*|)$")


def ignored_names(root):
    """The words of .gitignore that no other tracked text may hold."""
    names, active = set(), False
    try:
        with open(os.path.join(root, ".gitignore"), "r") as handle:
            lines = handle.read().splitlines()
    except (IOError, OSError) as exc:
        raise ToolError("cannot read .gitignore: %s" % exc)
    for line in lines:
        if NAME_MARK in line:
            active = True
        elif not line.strip():
            active = False
        elif active and not line.startswith("#"):
            names.add(line.replace("*", "").strip("/").lower())
    names.discard("")
    if not names:
        raise ToolError("no name below '%s' in .gitignore" % NAME_MARK)
    return names


def text_findings(root, paths, names):
    """(lines that hold an ignored name, cell list lines with a kit path)."""
    named, listed = [], []
    for rel in paths:
        abspath = os.path.join(root, rel)
        if os.path.islink(abspath) or not os.path.isfile(abspath):
            continue
        with open(abspath, "rb") as handle:
            data = handle.read()
        if b"\0" in data:
            continue
        lines = data.decode("utf-8", "replace").splitlines()
        for number, line in enumerate(lines, 1):
            low = line.lower()
            if not rel.startswith(NAME_EXEMPT) and any(n in low for n in names):
                named.append("%s:%d" % (rel, number))
            if LIST_NAME.search(rel) and not LIST_LINE.match(line.strip()):
                listed.append("%s:%d" % (rel, number))
    return named, listed


def _glob_to_regex(pattern):
    """A shell glob where '*' never crosses a '/' but '**' may."""
    out = ["^"]
    i = 0
    while i < len(pattern):
        ch = pattern[i]
        if ch == "*" and pattern[i:i + 2] == "**":
            out.append(".*")
            i += 2
            continue
        if ch == "*":
            out.append("[^/]*")
        elif ch == "?":
            out.append("[^/]")
        else:
            out.append(re.escape(ch))
        i += 1
    out.append("$")
    return re.compile("".join(out))


def allowed_under(tree, rel):
    """True if this tracked path is one the ignored tree may legitimately hold."""
    for pattern in TRACKED_CONTENT_ALLOWED.get(tree, ()):
        if _glob_to_regex(pattern).match(rel):
            return True
    return False


class ToolError(Exception):
    """The instrument could not run - exit 2, never a quiet pass."""


def default_root():
    """The repo root, inferred from this script living at tools/ci/."""
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.dirname(os.path.dirname(here))


def run_git(root, argv):
    """One git call, NUL-separated output, decoded to a list of paths."""
    try:
        raw = subprocess.check_output(["git"] + argv, cwd=root)
    except OSError as exc:
        raise ToolError("cannot run git: %s" % exc)
    except subprocess.CalledProcessError as exc:
        raise ToolError("git %s failed with status %d"
                        % (" ".join(argv), exc.returncode))
    return [c.decode("utf-8", "surrogateescape")
            for c in raw.split(b"\0") if c]


def inspected_paths(root, base):
    """The tracked paths this run grades."""
    if base is None:
        return run_git(root, ["ls-files", "-z"])
    changed = run_git(root, ["diff", "--name-only", "-z",
                             "--no-renames", "--diff-filter=AM", "%s...HEAD" % base])
    # A path can be added on the branch and removed again by a later commit
    # in a merge, so intersect with what is actually tracked now.
    tracked = set(run_git(root, ["ls-files", "-z"]))
    return [p for p in changed if p in tracked]


def ignored_trees(root):
    """The .bazelignore directories that must hold nothing tracked."""
    path = os.path.join(root, ".bazelignore")
    try:
        handle = open(path, "r")
    except (IOError, OSError) as exc:
        raise ToolError("cannot read %s: %s" % (path, exc))
    try:
        lines = handle.read().splitlines()
    finally:
        handle.close()
    trees = []
    for line in lines:
        text = line.strip().rstrip("/")
        if not text or text.startswith("#"):
            continue
        trees.append(text)
    return trees


def under(path, tree):
    """True if a workspace-relative path sits inside an ignored tree."""
    return path == tree or path.startswith(tree + "/")


def main(argv):
    parser = argparse.ArgumentParser(
        description="Fail if EDA or build output is tracked by git.")
    parser.add_argument("--root", default=None,
                        help="repo root (default: inferred from this script)")
    parser.add_argument("--base", default=None,
                        help="grade only what changed since this revision")
    parser.add_argument("--max-bytes", type=int, default=DEFAULT_MAX_BYTES,
                        help="size ceiling in bytes (default: %d)"
                             % DEFAULT_MAX_BYTES)
    args = parser.parse_args(argv)

    root = args.root or default_root()
    try:
        paths = inspected_paths(root, args.base)
        trees = ignored_trees(root)
        named, listed = text_findings(root, paths, ignored_names(root))
    except ToolError as exc:
        sys.stderr.write("ERROR: %s\n" % exc)
        return 2

    if args.base is None and not paths:
        sys.stderr.write(
            "ERROR: git tracks zero files. That is an instrument failure,\n"
            "not a pass.\n")
        return 2

    rcf = []
    oversize = []
    in_ignored = []
    local_only = [rel for rel in paths if LOCAL_ONLY.search(rel)] + stray_kit_paths(paths)

    for rel in paths:
        if rel.endswith(".rcf") and os.path.dirname(rel) != RCF_BLESSED_DIR:
            rcf.append(rel)
        for tree in trees:
            if under(rel, tree):
                if not allowed_under(tree, rel):
                    in_ignored.append((rel, tree))
                break
        abspath = os.path.join(root, rel)
        try:
            size = os.path.getsize(abspath)
        except (IOError, OSError):
            # Not in the worktree (sparse checkout); nothing to weigh.
            continue
        if size > args.max_bytes:
            oversize.append((rel, size))

    failed = False

    if local_only:
        failed = True
        print("FAIL: %d local flow file(s) are tracked:" % len(local_only))
        for rel in local_only:
            print("  %s" % rel)
        print("  They stay on disk only: git rm --cached them.")

    if named:
        failed = True
        print("FAIL: %d line(s) name a file that .gitignore keeps local:" % len(named))
        for where in named:
            print("  %s" % where)
        print("  Say the fact itself or use a generic word.")

    if listed:
        failed = True
        print("FAIL: %d cell list line(s) hold a path outside the repository:" % len(listed))
        for where in listed:
            print("  %s" % where)
        print("  Name the file by a variable, and set it in cdspaths.sh.")

    if rcf:
        failed = True
        print("FAIL: %d *.rcf firmware image(s) are tracked:" % len(rcf))
        for rel in rcf:
            print("  %s" % rel)
        print("  .rcf files are globally gitignored on purpose. The firmware")
        print("  is pinned for review by the tracked testdata/*_golden.txt")
        print("  instead, and %s/ is the only blessed" % RCF_BLESSED_DIR)
        print("  exception. git rm --cached them.")

    if oversize:
        failed = True
        print("FAIL: %d tracked file(s) exceed the %d byte ceiling:"
              % (len(oversize), args.max_bytes))
        for rel, size in sorted(oversize, key=lambda pair: -pair[1]):
            print("  %s (%.2f MiB)" % (rel, size / (1024.0 * 1024.0)))
        print("  A file this large is almost always generated output. If it")
        print("  really is source, raise DEFAULT_MAX_BYTES in")
        print("  tools/ci/check_repo_hygiene.py and say why.")

    if in_ignored:
        failed = True
        print("FAIL: %d tracked file(s) live under a .bazelignore'd tree and"
              " are not on its allow-list:" % len(in_ignored))
        for rel, tree in in_ignored:
            print("  %s (ignored tree: %s)" % (rel, tree))
        print("  Those directories are ignored because almost nothing in them")
        print("  is a build input. The hand-written flow source that is has an")
        print("  explicit pattern in TRACKED_CONTENT_ALLOWED above; anything")
        print("  else reaching git from there is generated output.")

    if failed:
        return 1

    scope = "whole tree" if args.base is None else "changes since %s" % args.base
    print("OK: %d tracked file(s) inspected (%s) - no stray .rcf, none over "
          "%d bytes, none under an ignored EDA tree, no local flow file, "
          "no local name in text, no kit path in a cell list."
          % (len(paths), scope, args.max_bytes))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
