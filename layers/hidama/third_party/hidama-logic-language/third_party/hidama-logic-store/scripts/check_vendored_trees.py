#!/usr/bin/env python3
"""Fail when a tree under third_party/ is not its upstream repository at the commit it pins.

A git subrepo pins its upstream commit in third_party/<name>/.gitrepo (`commit = <sha>`); an older
git subtree --squash pins it in the squash commit (git-subtree-split), read when no .gitrepo is there.
For each third_party/<name>, this fetches the pinned commit from <upstream-base>/<name> and compares
the vendored tree, without its own top-level .gitrepo, with the commit's tree. --same-tree also requires
the listed prefixes to hold one tree (each without its top-level .gitrepo): every copy of a repository
nested in another vendored one.

Usage:
  check_vendored_trees.py --upstream-base https://github.com/V-Sekai-fire [--same-tree PREFIX ...]
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path


def git(*arguments, check=True):
    result = subprocess.run(["git", *arguments], text=True, capture_output=True)
    if check and result.returncode != 0:
        raise SystemExit(f"git {' '.join(arguments)} failed: {result.stderr.strip()}")
    return result.stdout.strip() if result.returncode == 0 else None


def upstream_tree(upstream, commit):
    # A server that serves any reachable commit gives just that one; otherwise read its main.
    if git("fetch", "--quiet", "--no-tags", "--depth=1", upstream, commit, check=False) is None:
        git("fetch", "--quiet", "--no-tags", upstream, "main")
    return git("rev-parse", f"{commit}^{{tree}}")


def subrepo_commit(prefix):
    gitrepo = git("show", f"HEAD:{prefix}/.gitrepo", check=False)
    found = re.search(r"^\s*commit = ([0-9a-f]{40})\s*$", gitrepo or "", re.MULTILINE)
    return found.group(1) if found else None


def squash_commit(prefix):
    message = git("log", "-1", "--format=%B", f"--grep=^git-subtree-dir: {prefix}$", "HEAD")
    split = re.search(r"^git-subtree-split: ([0-9a-f]{40})$", message or "", re.MULTILINE)
    return split.group(1) if split else None


def vendored_tree(prefix):
    # The tree at prefix without its own .gitrepo, which records the vendoring and is not upstream's.
    entries = git("ls-tree", f"HEAD:{prefix}")
    kept = "".join(f"{line}\n" for line in entries.splitlines() if line.split("\t", 1)[1] != ".gitrepo")
    result = subprocess.run(["git", "mktree"], input=kept, text=True, capture_output=True, check=True)
    return result.stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--upstream-base", required=True, help="URL or directory that holds each vendored repository")
    parser.add_argument("--same-tree", nargs="*", default=[], help="prefixes that must hold one tree")
    arguments = parser.parse_args()
    failures = 0
    third_party = Path("third_party")
    names = sorted(entry.name for entry in third_party.iterdir() if entry.is_dir()) if third_party.is_dir() else []
    for name in names:
        prefix = f"third_party/{name}"
        commit = subrepo_commit(prefix) or squash_commit(prefix)
        if not commit:
            print(f"FAIL {prefix}: neither a .gitrepo nor a squash commit names its upstream commit")
            failures += 1
            continue
        expected = upstream_tree(f"{arguments.upstream_base.rstrip('/')}/{name}", commit)
        actual = vendored_tree(prefix)
        same = expected == actual
        failures += 0 if same else 1
        print(f"{'ok  ' if same else 'FAIL'} {prefix}: {name}@{commit[:12]} tree {expected[:12]}, vendored tree {actual[:12]}")
    if arguments.same_tree:
        trees = {prefix: vendored_tree(prefix) for prefix in arguments.same_tree}
        same = len(set(trees.values())) == 1
        failures += 0 if same else 1
        for prefix, tree in trees.items():
            print(f"{'ok  ' if same else 'FAIL'} {prefix}: tree {tree[:12]}")
    if failures:
        print(f"vendored tree check FAILED: {failures} problem(s)")
        return 1
    print(f"vendored tree check passed: {len(names)} vendored tree(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
