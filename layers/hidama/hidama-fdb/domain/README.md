# domain — the pure core

The hexagon's centre: the relational-logic engine, the record/tuple encoding, the REBAC
authority model, and the Lean spec that proves them. Pure — no I/O, no FoundationDB, no
transport. The core depends on ports (interfaces), never on an adapter.

- [`spec/`](spec/) — the Lean 4 domain model and its theorems: relations and ETNF
  (`Hidama/EntityEtnf.lean`), tuples and keys (`Hidama/Tuple.lean`, `Hidama/Key.lean`,
  `Hidama/PositionalKey.lean`), the native value codec (`Hidama/Value.lean`), the
  REBAC authority model (`Hidama/Authority.lean`, `Hidama/Zone.lean`,
  `Hidama/Macaroon.lean`, `Hidama/Transfer.lean`), the capacity model
  (`Hidama/Scaling.lean` + `scaling.mzn`), and the `Storage` **port** as a pure contract
  (`Hidama/Storage.lean`, with the in-memory `Hidama/Mem.lean` honouring it). The CI `spec`
  job builds this and replays the ETNF golden trace.
- [`rot/`](rot/) — `HidamaRot`, the verified rotation basis math (3×3 ↔ swing-twist / 6D /
  R\* Kabsch) the core reuses from `sinew-mocap/solve`'s `RotationStar`. Off the fast
  core-spec CI lane.

The hexagon as a whole is described in
[`docs/design/hexagonal-architecture.md`](../docs/design/hexagonal-architecture.md).
