# The hexagonal architecture

hidama is one thing: a relational-logic engine that is its own database. The repository is
laid out as a hexagon (ports and adapters) so that the one thing — the pure core — sits in the
middle with no knowledge of FoundationDB, the network, or any caller, and everything
technological sits on the outside as an adapter to an interface the core owns.

```
domain/      the pure core — relational-logic engine, record/tuple encoding, REBAC
             authority, and the Lean proofs. No I/O.
  spec/        the proved model + the Storage port contract
  rot/         verified rotation math the core reuses
ports/       the interfaces the core owns (driving + driven)
adapters/    concrete implementations of the ports
  lean/        Lean impl package: the FDB Storage adapter + the C ABI's Lean side
  c/           native FDB shim + the embeddable C ABI (libhidama)
  driver/      the Elixir Ecto adapter
docs/        design of record, the RFD register, this document
spike/       the append-only, serial-numbered experiment log (register: docs/rfd/SERIALS.md)
bench/       the throughput harness
```

The dependency rule runs one way: adapters depend on ports, ports belong to the domain, and the
domain depends on nothing outside itself. A relation is a set of tuples, a query is relational
logic, access control is REBAC relations in the same store, and every operation is one
strict-serializable FoundationDB transaction — all of that is domain, and FoundationDB itself is
an adapter behind the `storage` port.

## The domain (pure core)

The core is the relational contract and the engine that answers it, formalised and proved in
[`../../domain/spec/`](../../domain/spec/):

- **Relations in ETNF/6NF** — no nulls, optional attributes in satellite relations
  (`Hidama/EntityEtnf.lean`), tuples and the order-preserving key encoding
  (`Hidama/Tuple.lean`, `Hidama/Key.lean`, `Hidama/PositionalKey.lean`).
- **The native record codec** — positional, catalog-relative, zero in-value metadata, proved to
  round-trip with no redundant type tag or null sentinel (`Hidama/Value.lean`).
- **The relational-logic engine** — Datalog/miniKanren surface, goal-directed evaluation, least
  fixpoint with continuations inside the 5 s / 10 MB envelope.
- **REBAC authority** — relationship tuples and `check` as a recursive join, zone hand-over as
  one serializable commit, cross-cluster transfer as a fenced macaroon baton-pass
  (`Hidama/Authority.lean`, `Hidama/Zone.lean`, `Hidama/Macaroon.lean`, `Hidama/Transfer.lean`,
  `Hidama/Asset.lean`).
- **The capacity model** — the Lean/MiniZinc sizing of commits against cluster size
  (`Hidama/Scaling.lean`, `scaling.mzn`).

## The ports

The core is written against ports only. Their authoritative form is the proved contract in
`domain/spec`; [`../../ports/`](../../ports/) collects them.

**Driving ports (primary)** — the surface the outside calls in through:

- `query` — relational-logic queries.
- `commit` — guarded writes; a write lands iff the writer holds the authority relation, checked
  by the store-as-referee inside the commit.
- `check` — the REBAC `check(subject, relation, object)`.

**Driven ports (secondary)** — what the core calls out through:

- `storage` — the FDB-shaped key-value contract: ordered keys, strict-serializable
  transactions, `getRange` streaming, parallel futures, atomic mutations, continuations
  (`Hidama/Storage.lean`; `Hidama/Mem.lean` is a reference in-memory model honouring it).
- `transport` — the edge datagram/stream carrying requests and the 64 Hz AOI state-feed.
- `principal` / identity — the authenticated subject a `check` evaluates for.

## The adapters

| Port(s) | Adapter | Location |
| --- | --- | --- |
| `storage` (driven) | FoundationDB over `libfdb_c` — the C shim and its Lean `@[extern]` bindings | `adapters/c/fdb_shim.{c,h}`, `adapters/lean/Adapter/Fdb/` |
| C ABI (driving) | the stable embeddable `libhidama` | `adapters/c/hidama.{c,h}`, `adapters/lean/Adapter/Fdb/CAbi.lean` |
| query/commit/check (driving) | the Elixir `Ecto.Adapter` | `adapters/driver/` |
| `transport` (driven) + HTTP/3 handler (driving) | fz_quic / HTTP-3 in `fdbserver` | design + spikes (below); `docs/design/edge-transport.md` |
| guest ABI (driving) | the FlowRV RISC-V guest surface — authoritative zones run a Flow-`ACTOR` interpreter, clients run the libriscv JIT | design + spikes (below) |
| `principal` (driven) | OpenBao identity | design |
| query/commit (driving) | the Babylon.js + WebXR cube-sandbox client | `spike/5020-cube-sandbox/` (served as GitHub Pages) |

## Where the spikes land on the hexagon

The `spike/` directory is an append-only experiment log; each serial is registered once in
`docs/rfd/SERIALS.md` and never moves or renumbers. Each experiment validates a point on the
hexagon:

| Spike | Hexagon position |
| --- | --- |
| [5001](../rfd/5001-fdbstorage-ffi-shim.md) FDB storage FFI shim | `storage` driven port → `adapters/c` + `adapters/lean/Adapter/Fdb` |
| [5002](../../spike/5002-r1-libriscv/) libriscv suspend/resume under the JIT | guest-ABI driving adapter (client JIT) |
| [5003](../../spike/5003-emitter-actorcompiler/) emitter through the actor compiler | core/adapter authoring (Lean emitter → Flow C++) |
| [5004](../../spike/5004-float-determinism/) float vs fixed-point determinism | guest-ABI determinism |
| [5005](../rfd/5005-quic-in-flow.md) QUIC/HTTP-3 in Flow (decided external) | `transport` driven port |
| [5006](../rfd/5006-transport-in-sim.md) transport in the simulation | `transport` driven port |
| [5007](../../spike/5007-insim-determinism/) in-sim BUGGIFY determinism | domain under the simulator (testing power) |
| [5008](../../spike/5008-zone-failover/) zone-authority lease / fencing / failover | `commit` + REBAC authority (domain) |
| [5009](../../spike/5009-zone-float-determinism/) hardware-float interp≡JIT determinism | guest-ABI determinism |
| [5010](../../spike/5010-flowrv/) RV64I interpreter as a Flow ACTOR | guest-ABI driving adapter (authoritative host) |
| [5011](../../spike/5011-flowrv-storage/) FlowRV storage via ECALL | guest ABI ↔ `storage` driven port |
| [5012](../../spike/5012-commit-scaling/) commit-path scaling | domain capacity model (`Hidama/Scaling.lean`) + `bench/` |
| [5013](../../spike/5013-entity-etnf/) entity-server in ETNF | domain core (ETNF entity + AOI `query` + tick-commit) |
| [5014](../../spike/5014-netphys-rebac/) networked-physics authority in REBAC | domain core (`check` / authority, zone transfer, assets) |
| [5015](../../spike/5015-riscv-featureset/) RISC-V guest featureset | guest-ABI driving adapter |
| [5016](../../spike/5016-riscv-vectors-determinism/) RISC-V deterministic vectors (deferred) | guest-ABI driving adapter |
| [5017](../../spike/5017-xdp-quic-steer/) XDP QUIC connection-ID steering | `transport` driven port (edge) |
| [5018](../../spike/5018-fdbserver-quic-dataplane/) fdbserver HTTP/3 data plane | HTTP/3 driving handler + `transport` |
| [5019](../../spike/5019-schema-as-logic/) storage schema as logic | domain core (schema-as-data / `query`) |
| [5020](../../spike/5020-cube-sandbox/docs/the-cube-sandbox.md) Babylon.js + WebXR cube-sandbox | cube-sandbox driving adapter + `transport` (served as GitHub Pages) |

The whole-system design of record is [`../hidama-design.md`](../hidama-design.md); the pre-pivot
design it consolidates is under [`.`](.).
