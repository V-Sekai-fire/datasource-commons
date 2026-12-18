#!/usr/bin/env python3
"""Every directory under layers/ is a FoundationDB layer, or it is not a layer.

A layer earns the name by putting its state in FoundationDB: a C++ or C file that
includes the client (fdbclient/NativeAPI.h, fdbclient/Tuple.h, fdb_c.h) or links
fdb::client, or a Python file that imports fdb. A directory whose files never touch
the database is a library that happens to sit in layers/, and the tree then has two
meanings for the same word.

    python3 .github/scripts/check_layers_are_fdb.py            # the tree
    python3 .github/scripts/check_layers_are_fdb.py --self-test # a planted control

The self-test builds a tree with one real layer and one planted fake, and fails
unless the checker names exactly the fake. A gate whose control passes is not
checking anything.
"""
import argparse
import os
import re
import sys
import tempfile

LAYER_ROOT = "layers"

# A file touches FoundationDB when it names the client: the C++ client headers, the
# C API, the CMake imported target, or the Python binding.
FDB_PATTERNS = [
    re.compile(r"#\s*include\s*[<\"](fdbclient|fdbrpc|fdbkubernetesmonitor)/"),
    re.compile(r"\bfdb_c\.h\b"),
    re.compile(r"\bfdb::client\b"),
    re.compile(r"\bFDBTransaction\b|\bFDBDatabase\b"),
    re.compile(r"^\s*import\s+fdb\b", re.M),
    re.compile(r"^\s*from\s+fdb\b", re.M),
]


def touches_fdb(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            text = handle.read()
    except OSError:
        return False
    return any(pattern.search(text) for pattern in FDB_PATTERNS)


def audit(root):
    """[(layer, [files], fdb_files)] for every directory directly under layers/."""
    base = os.path.join(root, LAYER_ROOT)
    if not os.path.isdir(base):
        return []
    out = []
    for name in sorted(os.listdir(base)):
        path = os.path.join(base, name)
        if not os.path.isdir(path) or name.startswith("."):
            continue
        files, fdb_files = [], []
        for directory, _, names in os.walk(path):
            for n in names:
                full = os.path.join(directory, n)
                files.append(os.path.relpath(full, base))
                if touches_fdb(full):
                    fdb_files.append(os.path.relpath(full, base))
        out.append((name, files, fdb_files))
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", default=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
    args = parser.parse_args()

    if args.self_test:
        with tempfile.TemporaryDirectory() as tmp:
            base = os.path.join(tmp, LAYER_ROOT)
            real = os.path.join(base, "realworld")
            fake = os.path.join(base, "fakeworld")
            os.makedirs(real); os.makedirs(fake)
            with open(os.path.join(real, "world.cpp"), "w") as handle:
                handle.write('#include "fdbclient/NativeAPI.h"\nint main() { return 0; }\n')
            with open(os.path.join(fake, "widget.hpp"), "w") as handle:
                handle.write("#pragma once\n// a library that never touches the database\n")
            rows = audit(tmp)
            named = {name: fdb for name, _, fdb in rows}
            if named.get("realworld") and not named.get("fakeworld"):
                print("self-test: the planted non-layer was flagged, the real layer was not")
                return 0
            print("SELF-TEST FAILED: real=%s fake=%s" % (named.get("realworld"), named.get("fakeworld")))
            return 1

    rows = audit(args.root)
    if not rows:
        print("no layers found under %s" % LAYER_ROOT)
        return 1
    bad = [(name, files) for name, files, fdb in rows if not fdb]
    for name, files, fdb in rows:
        print("%-20s %3d files, %2d touch FoundationDB" % (name, len(files), len(fdb)))
    if bad:
        print()
        for name, files in bad:
            print("NOT A LAYER: layers/%s has no file that touches FoundationDB:" % name)
            for f in files[:8]:
                print("   ", f)
        print()
        print("A partial layer is not a layer. Give it FoundationDB state, or move it")
        print("into the layer that uses it.")
        return 1
    print()
    print("every layer under %s/ puts its state in FoundationDB" % LAYER_ROOT)
    return 0


if __name__ == "__main__":
    sys.exit(main())
