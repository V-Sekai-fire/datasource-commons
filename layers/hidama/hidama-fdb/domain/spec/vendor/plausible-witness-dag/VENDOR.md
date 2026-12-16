# Vendored: plausible-witness-dag

Upstream: https://github.com/fire/plausible-witness-dag (branch `main`, commit
`160b94c9c6eed3bb9ebffce919fc6f989dcafba8`).

Vendored here as a Lake path dependency of `domain/spec` so the Hidama witness-DAG
models (`Hidama.FlowRV`, `Hidama.RelEngine`) can reuse its iterative-deepening
driver, `Readback`/`Outcome`/`Level` types and `plausible`-backed `certify`.

Changes vs upstream:

- `lean-toolchain`: `leanprover/lean4:v4.30.0` -> `leanprover/lean4:v4.34.1` (builds under Hidama's Lean).
- `lakefile.lean` plausible require: was `from git … @ "v4.34.0"`, now `from "../plausible"` — a path
  dependency on the in-tree `plausible` subtree, so no network fetch remains. `plausible` is itself
  vendored at `domain/spec/vendor/plausible` via `git subtree add --prefix=domain/spec/vendor/plausible
  https://github.com/leanprover-community/plausible v4.34.0 --squash`. A sandboxed offline
  `lake build` / `nix flake-check` resolves the whole dependency graph from in-tree source.
- The upstream `lake-manifest.json` is dropped (the root `domain/spec` manifest is authoritative and
  records only path dependencies).
