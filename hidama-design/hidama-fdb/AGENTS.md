# AGENTS.md

Guidance for AI coding agents. This file is the canonical copy of the rules that every hidama repository
shares. The other repositories of the family link here and do not repeat these rules.

## Every repository

### Commits
- The author is `K. S. Ernest (iFire) Lee <fire@users.noreply.github.com>`.
- The subject is sentence-case and imperative, for example "Add heartbeat to feed".
- The subject has no conventional-commit or component prefix (`feat:`, `fix:`, `netphysd:`) and no trailing period.
- No commit or PR text has an AI attribution or a Co-Authored-By line.

### Copyright
- The holder is the person K. S. Ernest (iFire) Lee, not the GitHub organization.
- REUSE: one root `REUSE.toml` with the catch-all annotation `precedence = "closest"`, and the license texts in `LICENSES/` from `reuse download`. This is the convention of hidama-fdb#56.
- Code from other holders keeps its holder and its license.

### Evidence on GitHub
- CI is the evidence. A local run is not.
- Prove a new gate with a planted control: a deliberate fault that the gate must catch.

### Gall's law
- Land one feature per PR, and land changes one at a time.
- After a landing that touches the running system, check that the live page still plays. Revert a change that breaks it.

### Merging
- A change lands through the merge queue when the repository has one.
- A workflow that is a required check needs the `merge_group` trigger.

### Licenses
- Use and cite only permissive licenses: Apache-2.0, MIT, BSD-2/3 and Zlib.
- sail-riscv is the RISC-V ISA specification of record.
- The FoundationDB Python binding is blocklisted. No code, gate, test vector or reader uses it, and no document cites it as a reference.

### Code
- Comments are about 3% of lines, and they say why, not what.
- Names follow the Godot engine style: full descriptive words, no abbreviations.
- Dispatch on discrete values (opcodes, enums, outcomes) uses `switch` or `match`, not if/else ladders.
- One source of truth: shared code lives in one canonical header that every consumer includes. The Lean spec is the canonical cross-language wire contract, and the C and JavaScript files are emitted from it.

### Terms
- A hosted place that runs one creator's game is a "space", never a world, shard or instance. Its zones are islands.
- A standby that replays an island's owner and takes over is a "replica", with redundancy single, double or triple. Never call it a "ghost".

### Coordinates
- Positions are absolute Int64 micrometres on the wire and in FDB. Nothing rebases the origin.
- The world frame is Godot's: Y up, right-handed, -Z forward, metres. The client only flips from right-handed to left-handed.

### Datagrams
- Latest-wins traffic never goes through a deep FIFO (bufferbloat).
- Pull at send time.
- Keep only the latest per (zone, gid).
- Bound control traffic by its age.

### One engine, one store
- The logic evaluator (microKanren) is the only execution engine. Nothing that may change is a native builtin.
- All state is facts of relations in FDB's standard tuple layer, and a relation's layout is a `schema` row.
- Keys are (space, relation, key columns...).
- Integers span +-(2^64-1), encoded as `design/tuple.md` and the Java, Go and Ruby bindings encode them.

### Runtime
- netphysd runs on FoundationDB's own runtime (Flow actors, Net2 and NativeAPI). It does not imitate Flow.

### Measurements
- Report only measured numbers, and give each its scope: machine, engine and build.

## Related repositories

All repositories are in the GitHub organization V-Sekai-fire.

- **hidama-fdb** (public, merge queue): this repository. The design, the Lean spec and its witnesses, the local lab and the cube-sandbox page.
- **contract-entity-packet** (public, merge queue): the Lean source of truth for the 100-byte entity packet, with emitted C and JavaScript codecs and golden vectors.
- **datasource-foundationdb** (public): the FoundationDB 8.0 fork. It holds the engine code until the fork cut, and it has its own AGENTS.md.
- **contract-design-chibifire** (private): the design tokens (DTCG, OKLab, three schemes). It has its own AGENTS.md.
- **hidama-logic-store** (public): the shared foundation layer: transaction concept, tuple codec and keyspaces.
- **hidama-logic-language** (public): the logic evaluator (`RelEngine.h`).
- **hidama-island** (public): the island layer: keys, lease, route, merge, referee and key inventory.
- **hidama-flowrv** (public): FlowRV, the deterministic RISC-V interpreter, and its conformance gate.
- **hidama-wt** (public): the WebTransport component: fz (QUIC) and the space feed.
- **hidama-netphysd** (public): the server that composes the layers.
- **hidama-fdb-fly-spike** (private): the hosting platform's deploy files and load scripts for FDB clusters and the public cube-sandbox authority.

The six hidama-logic-*, hidama-island, hidama-flowrv, hidama-wt and hidama-netphysd repositories are published from the fork by `git subtree split`. Their own AGENTS.md files say how to change them.

## This repository

hidama is a relational-logic store on FoundationDB. Lean authors and verifies the model, and a Flow engine runs it.

### What lives where
- `domain/spec/`: the Lean package `hidama-spec` (`lakefile.lean`, `lean-toolchain`, `Hidama/`). It holds the model, its theorems, the witness executables and `corpus/`.
- `domain/spec/vendor/plausible` and `domain/spec/vendor/plausible-witness-dag`: vendored Lean libraries. See "Vendored trees" below.
- `domain/rot/`: rotation code in Lean.
- `adapters/`, `ports/`: the C ABI, the Lean driver and the interfaces of the hexagon (`docs/design/hexagonal-architecture.md`).
- `spike/<serial>-<name>/`: numbered spikes, each with its own README. `spike/LOGBOOK.md` indexes them. `spike/5020-cube-sandbox/` is the browser client and the GitHub Pages site.
- `lab/`: the local lab (scripts, systemd user units, trace tools).
- `docs/`: `hidama-design.md`, `building.md`, `design/`, `rfd/` (serials in `docs/rfd/SERIALS.md`) and `sim/`.
- `.github/scripts/check-no-fdb-python-binding.py`: the blocklist gate for the FoundationDB Python binding.

### Checks
The ruleset on `main` is a merge queue. It requires the checks `spec`, `flake-check` and `witnesses`. The job `lab` is not required. All of them are in `.github/workflows/ci.yml`, which has the `merge_group` trigger. Every command runs inside `nix develop`.

`spec`:

    git grep -In -i ghost -- domain/spec/Hidama/System    # must print nothing
    cd domain/spec && lake build
    cd domain/spec && lake exe etnf-golden ../../spike/5013-entity-etnf/fixtures/packet_golden_full.csv
    cd domain/spec && lake exe store-vectors
    cd domain/spec && lake exe store-corpus .lake/store-tuple-v1.txt .lake/store-rows-v1.txt .lake/store-programs-v1.txt  # then diff -u each against corpus/

`witnesses`, each in its own step:

    cd domain/spec && lake build flowrv-witnesses flowrv-smp-witnesses flowrv-rvwmo-witnesses relengine-witnesses
    cd domain/spec && lake exe flowrv-witnesses
    cd domain/spec && lake exe flowrv-smp-witnesses
    cd domain/spec && lake exe flowrv-rvwmo-witnesses
    cd domain/spec && lake exe relengine-witnesses
    cd domain/spec && lake build system-witnesses && lake exe system-witnesses
    cd domain/spec && lake build takeover-witnesses && lake exe takeover-witnesses

`flake-check`:

    python3 .github/scripts/check-no-fdb-python-binding.py
    nix flake check

`nix flake check` runs `checks.cube-sandbox-client`: each file `net/<suite>.mjs` under `spike/5020-cube-sandbox/` with `node`. The suites are listed in `flake.nix`. Add a new suite there, or CI never runs it.

`lab` (not required): `shellcheck -x lab/*.sh`, the Windows-account-name scan, the `lab/ticks.mjs` and `lab/page-metrics.mjs` checks, and `systemd-analyze --user verify` of the lab units. Keep Windows profile paths out of the repository: scripts find them at run time, and documents write a placeholder.

Two more workflows run on `main` only: `cube-sandbox-pages.yml` deploys `spike/5020-cube-sandbox` to GitHub Pages, and `flakehub-publish.yml` publishes the flake.

### Generated files: do not edit by hand
- `domain/spec/corpus/store-tuple-v1.txt`, `store-rows-v1.txt` and `store-programs-v1.txt`: regenerate with `cd domain/spec && lake exe store-corpus corpus/store-tuple-v1.txt corpus/store-rows-v1.txt corpus/store-programs-v1.txt`. CI diffs each against a fresh run.
- `domain/spec/corpus/system-schedules-v1.txt`: regenerate with `cd domain/spec && lake exe system-witnesses --write corpus/system-schedules-v1.txt`. The witnesses fail when the file differs from the model.
- `spike/5020-cube-sandbox/tokens.css`: generated by `tools/build.exs` in contract-design-chibifire from its token files. Change the tokens there.
- `spike/5020-cube-sandbox/net/entity_heartbeat.mjs`, `net/entity_predict_rot.mjs`, `net/heartbeat_golden.csv`, `net/predict_rot_golden.csv` and `spike/5013-entity-etnf/fixtures/packet_golden_full.csv`: emitted by `lake exe packet_emit` in contract-entity-packet, copied unchanged. Change the Lean there, emit again and copy the new files here.
- `spike/5023-aot-relengine/generated*.cpp|h` and the `corpus.h` files: emitted by the spike's own scripts. Read the spike's README before you touch them.
- `flake.lock`: change it with `nix flake update`, not by hand.

### Vendored trees
- `domain/spec/vendor/plausible` and `domain/spec/vendor/plausible-witness-dag` come from `git subtree add`. `domain/spec/vendor/plausible-witness-dag/VENDOR.md` lists the upstream commit and the local changes. Change them in their upstream repositories, then update the subtree.
- The engine code that these Lean models describe lives in datasource-foundationdb, and for the split repositories in the repositories of the family. Change the Lean model and that code together when an ABI or the relational model changes.
