# hidama

A strong-consistency **relational-logic store on FoundationDB** for OLTP MMORPG workloads — a
reimplementation of the Apple FDB Record Layer *pattern* in our stack: Lean authoring/verification
over an FDB **Flow (C++)** engine, no JVM. A relational database is a logic
engine: ETNF relations (no NULLs — satellite relations), a minimal native record encoding, and a
Datalog/miniKanren relational-logic query surface. Every operation is an FDB transaction; stateless,
no primary.

Status: **the architecture is stable, the Flow engine is viable, and the core is in early build.** FOSS, MIT.

- **Relational model, ETNF for OLTP** (C. J. Date — no NULLs, 6NF-style). The contract is the model, not a product.
- **Record-Layer pattern on FDB:** relations as tuple-layer subspaces, in-transaction secondary indexes.
- **Logic query surface:** programmatic relational logic (Datalog/miniKanren), not SQL; Zanzibar REBAC in-store.
- **Deterministic stored procs:** RISC-V guests — authoritative zones run a Flow interpreter server-side, clients run the libriscv JIT; the same guests run the game sim.
- **Ports/adapters:** an FDB `Storage` port with adapters; C ABI, HTTP/3 (QUIC) RPC, Elixir Ecto adapter.

Layout: a hexagon — [`domain/`](domain/) (pure core + Lean proofs), [`ports/`](ports/) (the
interfaces), [`adapters/`](adapters/) (FDB, C ABI, Ecto). See
[`docs/design/hexagonal-architecture.md`](docs/design/hexagonal-architecture.md).

Design: [`docs/hidama-design.md`](docs/hidama-design.md) · RFDs: [`docs/rfd/`](docs/rfd/SERIALS.md) · Build: [`docs/building.md`](docs/building.md).
