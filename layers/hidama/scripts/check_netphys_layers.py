#!/usr/bin/env python3
"""Fail when hidama code reaches across a layer that layers.tsv does not let it reach.

layers.tsv names the one owner of each file: the FDB layers store, language and island; the components
flowrv and wt, which hold no FDB data; and server, the netphysd composition. Three rules:

  include  a layer or component file includes only its own files, plus the store for language and island.
           Only server files include several owners, or FoundationDB itself.
  key      a call that builds a key listed in key_inventory.tsv sits in a file of that row's owner.
  builder  a function that returns a Flow Key or KeyRef builds keys outside every layer.

layers_allowlist.tsv lists the violations on main. A violation it does not list fails, and so does a
listed one that no longer occurs, so the list only shrinks: a move deletes its lines (red), then moves
the code (green).

Usage:
  check_netphys_layers.py              check the tree
  check_netphys_layers.py --self-test  prove the checker flags planted violations first
"""

import argparse
import csv
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "third_party" / "hidama-island" / "scripts"))
from check_netphys_key_inventory import (  # noqa: E402
    SCANNED_SUFFIXES,
    find_sites_in_files,
    read_inventory_rows,
    strip_comments,
)

OWNERS = ("store", "language", "island", "flowrv", "wt", "server")
FOUNDATIONDB = "foundationdb"
ALLOWED_INCLUDES = {
    "store": {"store"},
    "language": {"language", "store"},
    "island": {"island", "store"},
    "flowrv": {"flowrv"},
    "wt": {"wt"},
    "server": set(OWNERS) | {FOUNDATIONDB},
}
# Every file in this repository needs an owner, even one that includes nothing ("" is the root).
OWNED_DIRECTORIES = ("",)
# Upstream snapshots: owned, but their own includes are not this gate's business.
# hidama-fdb/spike/ holds the archived repository's frozen spikes, kept as history and never built into netphysd.
VENDORED_DIRECTORIES = ("third_party/hidama-wt/fz/thirdparty/", "hidama-fdb/spike/")
# An include whose first directory is one of these, and that names no owned file, is FoundationDB itself.
FOUNDATIONDB_DIRECTORIES = {"flow", "fdbclient", "fdbrpc", "fdbserver", "foundationdb", "fdbctl", "fdbcli"}
C_FAMILY_SUFFIXES = {".h", ".hpp", ".c", ".cc", ".cpp", ".inc"}
INCLUDE_PATTERN = re.compile(r'^[ \t]*#[ \t]*include[ \t]*([<"])([^>"]+)[>"]', re.MULTILINE)
FLOW_KEY_BUILDER = re.compile(r"^[ \t]*(?:static[ \t]+|inline[ \t]+)*(?:Key|KeyRef)[ \t]+(\w+)[ \t]*\(", re.MULTILINE)


class Layers:
    def __init__(self, layers_path):
        self.rows = {}
        for record in read_table(layers_path):
            if record["owner"] not in OWNERS:
                raise SystemExit(f"{layers_path}: unknown owner {record['owner']} for {record['path']}")
            self.rows[record["path"]] = record["owner"]

    def owner(self, path):
        best = None
        for row_path, owner in self.rows.items():
            matches = path == row_path or (row_path.endswith("/") and path.startswith(row_path))
            if matches and (best is None or len(row_path) > len(best[0])):
                best = (row_path, owner)
        return best[1] if best else None


def read_table(path):
    rows = [line for line in path.read_text(encoding="utf-8").splitlines() if line.strip() and not line.startswith("#")]
    return list(csv.DictReader(rows, delimiter="\t"))


def tree_files(root):
    """Tracked and unignored files when root is a git checkout (so build trees never count), else every file."""
    try:
        listing = subprocess.run(
            ["git", "-C", str(root), "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
        if (root / ".git").exists():
            return sorted(name for name in listing.split("\0") if name)
    except (OSError, subprocess.CalledProcessError):
        pass
    found = []
    for directory, _, names in os.walk(root):
        for name in names:
            found.append((Path(directory) / name).relative_to(root).as_posix())
    return sorted(found)


class IncludeResolver:
    def __init__(self, files, layers):
        self.files = set(files)
        self.layers = layers
        self.owned_by_suffix = {}
        for name in files:
            if layers.owner(name):
                parts = name.split("/")
                for start in range(len(parts)):
                    self.owned_by_suffix.setdefault("/".join(parts[start:]), []).append(name)

    def target(self, includer, delimiter, spelling):
        """The included file and its owner, ("", FOUNDATIONDB) for FoundationDB, or None for anything else."""
        if delimiter == '"':
            beside = os.path.normpath(os.path.join(os.path.dirname(includer), spelling))
            if beside in self.files:
                return beside, self.layers.owner(beside) or FOUNDATIONDB
            if spelling in self.files:
                return spelling, self.layers.owner(spelling) or FOUNDATIONDB
        # A bare name found through an include path (fz's "fz_quic.h") is trusted only from an owned file;
        # from upstream code it is more likely that code's own header of the same name.
        if "/" in spelling or (delimiter == '"' and self.layers.owner(includer)):
            candidates = self.owned_by_suffix.get(spelling, [])
            owners = {self.layers.owner(name) for name in candidates}
            if len(owners) == 1:
                return candidates[0], owners.pop()
            if len(owners) > 1:
                own = [name for name in candidates if self.layers.owner(name) == self.layers.owner(includer)]
                return (own[0], self.layers.owner(own[0])) if own else (" or ".join(sorted(candidates)), "ambiguous")
        if spelling.split("/")[0] in FOUNDATIONDB_DIRECTORIES:
            return "", FOUNDATIONDB
        return None


def find_violations(root, layers, inventory_path):
    """Every violation as (kind, file, detail), plus the rows that name files the tree lacks."""
    files = tree_files(root)
    violations = set()
    for name in files:
        if name.startswith(OWNED_DIRECTORIES) and not layers.owner(name):
            violations.add(("unowned", name, "-"))

    resolver = IncludeResolver(files, layers)
    for name in files:
        if Path(name).suffix not in C_FAMILY_SUFFIXES or name.startswith(VENDORED_DIRECTORIES):
            continue
        owner = layers.owner(name)
        text = strip_comments((root / name).read_text(encoding="utf-8", errors="replace"))
        for delimiter, spelling in INCLUDE_PATTERN.findall(text):
            target = resolver.target(name, delimiter, spelling)
            if target is None:
                continue
            target_path, target_owner = target
            if owner is None:
                if target_owner not in (FOUNDATIONDB,):
                    violations.add(("unowned", name, "-"))
            elif target_owner not in ALLOWED_INCLUDES[owner]:
                violations.add(("include", name, target_path or spelling))

    owned_sources = [name for name in files if layers.owner(name) and Path(name).suffix in SCANNED_SUFFIXES]
    for name in owned_sources:
        if name.startswith(VENDORED_DIRECTORIES):
            continue
        text = strip_comments((root / name).read_text(encoding="utf-8", errors="replace"))
        for function in FLOW_KEY_BUILDER.findall(text):
            violations.add(("builder", name, function))

    row_owner = {(row["builder"], row["tag"]): row["owner"] for row in read_inventory_rows(inventory_path)}
    builder_owners = {}
    for (builder, _), owner in row_owner.items():
        builder_owners.setdefault(builder, set()).add(owner)
    sources = [root / name for name in owned_sources if not name.startswith(VENDORED_DIRECTORIES)]
    sites, unresolved = find_sites_in_files(sources, root)
    for site in sites:
        expected = row_owner.get((site.builder, site.tag))
        if expected != layers.owner(site.path):
            violations.add(("key", site.path, f"{site.builder} {site.tag}"))
    for site in unresolved:
        if builder_owners.get(site.builder, set()) != {layers.owner(site.path)}:
            violations.add(("key", site.path, f"{site.builder} ?"))

    absent = sorted(path for path in layers.rows if not path.endswith("/") and path not in set(files))
    return violations, absent


def check(root, layers_path, allowlist_path, inventory_path):
    layers = Layers(layers_path)
    violations, absent = find_violations(root, layers, inventory_path)
    allowed = {(row["kind"], row["file"], row["detail"]) for row in read_table(allowlist_path)}
    new = sorted(violations - allowed)
    gone = sorted(allowed - violations)
    return new, gone, absent, len(violations)


def run_self_test(fixture_root):
    """Planted violations must fail, an allowlist line for a fixed violation must fail, and nothing else."""
    # Fixtures carry a .fixture suffix so no compiler or clang-tidy ever reads them; the scratch copy
    # gets the real names, so the scanner's own suffix filters apply.
    scratch = tempfile.TemporaryDirectory()
    tree = Path(scratch.name)
    for source in (fixture_root / "tree").rglob("*"):
        if source.is_file():
            destination = tree / source.relative_to(fixture_root / "tree").as_posix().removesuffix(".fixture")
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, destination)
    new, gone, absent, _ = check(
        tree, fixture_root / "layers.tsv", fixture_root / "allowlist.tsv", fixture_root / "key_inventory.tsv"
    )
    reported = {f"{kind} {name} {detail}" for kind, name, detail in new} | {
        f"gone {kind} {name} {detail}" for kind, name, detail in gone
    }
    expected = {
        "include fdbserver/netphys/Island.h fdbserver/netphys/Language.h",
        "include fdbserver/netphys/Feed.h fdbserver/netphys/Server.h",
        "include fdbserver/netphys/Language.h flow/Trace.h",
        "key fdbserver/netphys/Server.cpp encodeTuple edb",
        "key fdbserver/netphys/Language.h authKey ?",
        "builder fdbserver/workloads/Planted.cpp plantedKey",
        "unowned fdbserver/netphys/Stray.h -",
        "unowned fdbserver/workloads/Unlisted.cpp -",
        "gone include fdbserver/netphys/Server.cpp fdbserver/netphys/Fixed.h",
    }
    missing = sorted(expected - reported)
    unexpected = sorted(reported - expected)
    if missing or unexpected:
        print("self-test FAILED")
        for line in missing:
            print(f"  not flagged: {line}")
        for line in unexpected:
            print(f"  flagged but legal: {line}")
        return 1
    if absent != ["fdbserver/netphys/Pending.h"]:
        print(f"self-test FAILED: absent rows {absent}, expected the pending row only")
        return 1
    print(f"self-test passed: {len(expected) - 1} planted violations and the stale allowlist line were flagged")
    return 0


def main():
    repository_root = Path(__file__).resolve().parents[1]
    netphys = repository_root
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--root", type=Path, default=repository_root)
    parser.add_argument("--layers", type=Path, default=netphys / "layers.tsv")
    parser.add_argument("--allowlist", type=Path, default=netphys / "layers_allowlist.tsv")
    parser.add_argument("--inventory", type=Path, default=repository_root / "third_party" / "hidama-island" / "key_inventory.tsv")
    parser.add_argument("--print-violations", action="store_true", help="print every violation as allowlist rows")
    arguments = parser.parse_args()
    if arguments.self_test:
        return run_self_test(Path(__file__).resolve().parent / "layers_selftest")
    if arguments.print_violations:
        violations, _ = find_violations(arguments.root, Layers(arguments.layers), arguments.inventory)
        print("kind\tfile\tdetail")
        for violation in sorted(violations):
            print("\t".join(violation))
        return 0
    new, gone, absent, total = check(arguments.root, arguments.layers, arguments.allowlist, arguments.inventory)
    for name in absent:
        print(f"note       {name} has an owner row but is not in the tree yet")
    for kind, name, detail in new:
        print(f"NEW        {kind:8} {name}: {detail}")
    for kind, name, detail in gone:
        print(f"FIXED      {kind:8} {name}: {detail} -- delete its line from layers_allowlist.tsv")
    if new or gone:
        print(f"\nlayer check FAILED: {len(new)} new violation(s), {len(gone)} allowlist line(s) to delete")
        return 1
    print(f"layer check passed: {total} allowlisted violation(s), none new")
    return 0


if __name__ == "__main__":
    sys.exit(main())
