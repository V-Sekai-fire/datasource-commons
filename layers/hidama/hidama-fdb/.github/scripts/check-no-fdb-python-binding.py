#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
# The FoundationDB Python binding is blocklisted: no tracked file may import it or pin the pip
# package. Python itself is fine. Usage: check-no-fdb-python-binding.py [--self-test]
import re
import subprocess
import sys

SELF = ".github/scripts/check-no-fdb-python-binding.py"

# The lookbehind/lookahead keep "datasource-foundationdb" and "pkgs.foundationdb" (the C server)
# from matching; only the bare pip package name counts.
PACKAGE = r"(?<![\w./-])foundationdb(?![\w-])"
IMPORT_RE = re.compile(r"^\s*(import\s+fdb\b|from\s+fdb\b)")
PIP_RE = re.compile(r"\bpip\d*\s+install\b.*" + PACKAGE)
PIN_RE = re.compile(r"^\s*[\"']?" + PACKAGE)
NIX_RE = re.compile(r"\b(?:ps|python\w*Packages)\.foundationdb\b(?![\w-])")

PIN_FILES = ("requirements", "constraints", "pyproject.toml", "setup.py", "setup.cfg", "Pipfile")


def violations(path, text):
    name = path.rsplit("/", 1)[-1]
    found = []
    for number, line in enumerate(text.splitlines(), 1):
        reason = None
        if path.endswith(".py") and IMPORT_RE.search(line):
            reason = "imports the fdb binding"
        elif PIP_RE.search(line):
            reason = "pip-installs foundationdb"
        elif name.startswith(PIN_FILES) and PIN_RE.search(line):
            reason = "pins the foundationdb package"
        elif path.endswith(".nix") and NIX_RE.search(line):
            reason = "uses the foundationdb Python package"
        if reason:
            found.append((number, reason, line.strip()))
    return found


def self_test():
    flagged = ("import " + "fdb")
    cases = [
        ("a.py", flagged + ", os", True),
        ("a.py", "    from " + "fdb.tuple import pack", True),
        ("a.sh", "pip install -q foundationdb==7.4.10", True),
        ("requirements.txt", "foundationdb>=7.3", True),
        ("pyproject.toml", '  "foundationdb>=7",', True),
        ("shell.nix", "python3.withPackages (ps: [ ps.foundationdb ])", True),
        ("flake.nix", "pkgs.foundationdb    # client + server", False),
        ("run.sh", "FORK=/path/to/datasource-foundationdb ./run.sh", False),
        ("a.py", "import fdbserver_shim", False),
        ("a.md", "the " + flagged + " binding is blocklisted", False),
    ]
    bad = [c for c in cases if bool(violations(c[0], c[1])) != c[2]]
    for path, line, want in bad:
        print(f"self-test FAILED: {path!r} {line!r} expected flagged={want}")
    return not bad


def main():
    if not self_test():
        return 2
    if "--self-test" in sys.argv:
        print("self-test ok")
        return 0
    files = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True).stdout.split(b"\0")
    failed = 0
    for raw in filter(None, files):
        path = raw.decode()
        if path == SELF:
            continue
        try:
            with open(path, encoding="utf-8") as handle:
                text = handle.read()
        except (UnicodeDecodeError, IsADirectoryError, FileNotFoundError):
            continue
        for number, reason, line in violations(path, text):
            print(f"{path}:{number}: {reason}: {line[:120]}")
            failed += 1
    if failed:
        print(f"{failed} use(s) of the blocklisted FoundationDB Python binding")
        return 1
    print("no use of the FoundationDB Python binding")
    return 0


sys.exit(main())
