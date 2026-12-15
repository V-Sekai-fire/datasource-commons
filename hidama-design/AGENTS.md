# AGENTS.md

Shared rules for every hidama repository: https://github.com/V-Sekai-fire/hidama-fdb/blob/main/AGENTS.md

## This repository

netphysd, the hidama server, and the code that composes the layers: `src/netphysd_main.cpp` and `src/NetphysWire.cpp`, the game wire (`NetphysWire.h`), the snapshot (`NetphysSnapshot.h`) and the composition (`NetphysCore.h`) in `include/netphys/`; the tools in `tools/` (`seed`, `conflict_probe`, `netphys_loadclient`, `resident_proof`, `space_feed_proof`, `predict_differential`); the Sim2 workloads in `workloads/`; and the FDB guests in `guests/`. The workloads build inside fdbserver, so this repository carries them but does not build them yet. `.github/workflows/netphys.yml` is its CI.

This is the only repository that may include several layers. It builds against the libfdb_c of the FoundationDB fork, the flake's one input.

### Publishing
Until the fork cut, this repository is published from V-Sekai-fire/datasource-foundationdb by `git subtree split` of the fork's hidama layout. The split tooling is `extract.py` and `sync.py` on the desk that holds the layout branch. A change made directly in this repository must also be made in that layout before the next sync, or the sync loses it. This repository has no merge queue and no required status checks.

### The layer rule
Only this repository composes several layers. A layer file includes only its own files and hidama-logic-store. `scripts/check_netphys_layers.py` enforces this from `layers.tsv`, and `layers_allowlist.tsv` lists the violations on main: never add a line, and delete a line in the PR that fixes it.
Every file has exactly one owner row in `layers.tsv`, which hidama-netphysd holds. A layer owns whole relations, and a key stays (space, relation, key columns...).

### Checks
The jobs of `.github/workflows/netphys.yml` and `reuse.yml` run on pull requests to `main` and on pushes to `main`. The nix jobs build libfdb_c cold in about 16 minutes (a measurement of the first CI run) and run warm with the cache afterwards.

`vendored-trees`:

    python3 third_party/hidama-logic-store/scripts/check_vendored_trees.py --upstream-base https://github.com/V-Sekai-fire \
      --same-tree third_party/hidama-logic-store third_party/hidama-logic-language/third_party/hidama-logic-store third_party/hidama-island/third_party/hidama-logic-store

`netphysd-seal`: `nix build --print-build-logs '.#netphysd' -o result-netphysd`, then checks that every library resolves and that netphysd starts, serves and exits without a cluster.

`netphys-tools`:

    python3 third_party/hidama-island/scripts/check_netphys_key_inventory.py --self-test
    python3 third_party/hidama-island/scripts/check_netphys_key_inventory.py --root . --inventory third_party/hidama-island/key_inventory.tsv
    python3 scripts/check_netphys_layers.py --self-test
    python3 scripts/check_netphys_layers.py
    nix build --print-build-logs '.#netphys-tools' -o result-tools

Then it runs `result-tools/bin/` `lease_differential`, `merge_differential`, `route_differential`, `ghost_differential`, `throw_across_proof`, `ghost_replay_proof`, `space_feed_proof` and `predict_differential tools/predict_golden.csv`. It builds `.#seed`, `.#netphys-wtclient` and `.#netphys-loadclient`, runs the load client self-test, builds the resident guest with `nix build .#mujoco-guest -o result-guest`, and runs `resident_proof` on it with `determinism`, `broadcast`, `holdlease`, `release`, `throw`, `holdsample` and `holdfeed`.

`clang-format` runs the clang-format hook of `.pre-commit-config.yaml` (clang-format 19, every C and C++ file outside `third_party` and `hidama-fdb`): `nix develop .#format --command prek run --all-files clang-format`. `account-names` runs the Windows-account scan, and `reuse lint` runs `nix develop .#reuse --command reuse lint`. Read the workflow for the exact commands.

The layer check lists untracked files, so after a local run of these steps it fails on build outputs that no row owns. `result*` is ignored for that reason.

### Generated files
- `flake.lock`: names the fork commit that `flake.nix` names, and the nixpkgs that commit locks. When `flake.nix` moves to a new fork commit, the lock needs the new `narHash` and `lastModified` of the fork and that commit's own nixpkgs node, or both nix jobs fail. `split/narhash.py REPO REV` on the desk computes the `narHash` from the git tree. Land a lock change through a PR, and check that its CI log has no "creating lock file" or "updating lock file" line.
- `layers.tsv`: the sync writes it from the file list. Add a row for every new file, as the layout does; never leave a file without an owner.
- `tools/predict_golden.csv`: the emitted vectors of contract-entity-packet, copied byte for byte. Re-emit them there and copy the new file; never edit it.
- `result*`: build outputs, ignored by git.

### Vendored trees
`third_party/hidama-logic-store`, `hidama-logic-language`, `hidama-island`, `hidama-flowrv` and `hidama-wt` are git subrepos that track `main` (PR #99). Change each in its own repository, never in place. Update one with `git subrepo pull third_party/<name>`, and merge that PR with a merge commit, never a squash, so that each `.gitrepo` parent stays reachable. CI fails when a tree, without its own `.gitrepo`, is not its upstream at the commit its `.gitrepo` pins, or when the copies of the store nested in the language and island trees are not one tree.
