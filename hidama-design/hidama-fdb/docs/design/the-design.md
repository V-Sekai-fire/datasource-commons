# The design — Record Layer pattern, architecture, ETNF, encoding

> Part of the [hidama design](../hidama-design.md): a strong-consistency relational-logic store on FoundationDB for OLTP MMORPG.

## The Record Layer pattern — what we build (the whole design)

A **stateless** structured/relational store directly on FDB. All state is in FDB or handed back
to the caller (cursor continuations), so you **scale writers by launching more identical
instances** (paper: "the layer itself is completely stateless"). Correctness and multi-writer
concurrency are delegated entirely to FDB's strictly-serializable transactions. What we
reimplement (language-independent pattern; **not** the Java code, no JVM):

- **Subspace per relation / logical store.** Each relation (and each logical database) is a
  contiguous FDB key-prefix (tuple-layer). One logical database = one prefix; many coexist.
- **Tuples under a clustered primary-key index**; record *values* use a **native, schema-driven
  encoding** (positional, typed from the catalog heading — no per-field tags; Protobuf is only a
  delivery format, never the stored form); a record larger than FDB's **~100 KB value limit** (key
  ≤10 KB, txn ≤10 MB) is split across
  contiguous keys.
- **Secondary indexes written in the *same* FDB transaction** as the tuple → always consistent.
  New indexes start write-only and are **backfilled online** across chunked transactions.
- **Relational query planner over indexes** (programmatic relational API — select/project/
  join/restrict; sorts only when an index supports the order). No SQL required.
- **Continuations/cursors**: an opaque position handed back to the stateless caller keeps every
  long scan inside FDB's **5 s / 10 MB** transaction limits, and lets any instance resume it.
- **Hot same-key aggregates** use FDB **atomic mutations** ("concurrent, conflict-free updates"),
  sidestepping OCC retry — counters, currency, tallies.
- **Schema/metadata** (the ETNF relations + indexes) stored separately, shared, aggressively
  client-cached.

## Architecture: hexagonal ports & adapters (Netflix-style)

Built ports-and-adapters so the relational core is pure and infrastructure is swappable and
testable without FDB:

- **Core / domain (the hexagon):** the relational model — relations, tuples, keys, ETNF/satellites,
  the native value codec, the relational-**logic** engine (algebra + safe recursion / fixpoint).
  **Pure Lean, no I/O, no FDB, no transport.** The
  `domain/spec/` theorems are about this core.
- **Outbound (driven) port — `Storage`, an *FDB-shaped contract*.** The port models FDB's
  capabilities faithfully, not a lowest-common-denominator KV: **ordered keys**, **strictly-
  serializable transactions** (versioned reads, conflict ranges), `get/set/clear/getRange` with
  streaming modes, **parallel futures**, **atomic mutations** (ADD/MAX/…), and the **5 s / 10 MB**
  envelope + continuations. The core depends only on this contract — **never on `libfdb_c`** — so
  FDB is **isolated and swappable**, while the engine still exploits FDB's real power (range reads,
  atomics, futures, strict serializability).
  - **`FdbStorage`** — implements the contract over `libfdb_c` (the C shim). Production.
  - **`MemStorage`** — in-memory, honoring the *same* contract (ordering + strict serializability +
    atomics) so core/algebra unit tests are meaningful without a cluster.
  - Any future store must satisfy the FDB-shaped contract (ordered, strict-serializable, range
    reads, atomic ops) — that is the isolation boundary.
- **Inbound (driving) port — the relational command/query API** (put/get/getByIndex, algebra).
  - **C ABI** (`@[export]` → `libhidama`), **HTTP/3 RPC** (QUIC server), **Elixir Ecto adapter** —
    each drives the core through the inbound port. A new transport = a new adapter, core unchanged.

Layout: `adapters/lean/Core/` (domain + ports), `adapters/lean/Adapter/Fdb/` + `Adapter/Mem/`, inbound
adapters in `adapters/c/` (C ABI), the RPC server, `adapters/driver/` (Ecto). TDD payoff: the core + algebra are
tested against `MemStorage` (fast, deterministic); `FdbStorage` gets its own integration gate; the
strict-serializability / 400K claims are verified only on the FDB adapter.

## Meeting the ETNF relational contract on FDB

- **Relations, not tables with bag semantics.** Each relation is a set of tuples under its key;
  the store enforces keys (no duplicate tuples).
- **No NULLs → satellite relations.** An attribute that may be absent lives in its own relation
  keyed by the entity key (6NF-style). "Missing" = no tuple in the satellite, never a NULL. Each
  satellite is its own subspace; a "join" is a key-prefixed range read.
- **ETNF decomposition** keeps each relation irreducible; the key mapping makes a tuple's
  relations co-locatable (shared key prefix) so a reconstruction reads contiguous ranges.
- This is exactly the `hermes` ETNF/6NF model (build_db.exs), now over FDB instead of SQLite.

## Encoding: the information-theoretic optimum

Principle (Shannon source coding): with the catalog as the shared model held by encoder and
decoder, a stored tuple need carry only its **residual information given the schema** — the
per-tuple entropy L\* = H(V₁…Vₙ | catalog). We encode to that bound under one hard constraint,
**random-access single-row update** (we update one tuple independently, so we reach the
*per-tuple* optimum, not cross-row block compression). Concretely:

- **Zero metadata — within a catalog version.** No field names, type tags, or field count in the
  value — all positional from the heading (what undercuts Protobuf/JSON). A **catalog-version** tag
  is carried once per key-range/subspace (amortized, not per row), so records stay decodable across
  schema evolution without eroding per-row minimality; readers retain every historical schema, lazy
  re-encode on next write.
- **Per-attribute minimum.** bool → 1 bit; a domain/enum/FK of N values → ⌈log₂N⌉ bits (or a
  dictionary index); bounded int [lo,hi] → ⌈log₂(hi−lo+1)⌉ bits; unbounded int → varint/Elias;
  varlen (string/blob) → a minimal length code (Elias-γ, or ⌈log₂max⌉ if bounded) + payload.
  Bit-packed, byte-aligned once at the end (≤7 bits slack per tuple).
- **Toward entropy.** Where a domain is known-skewed (catalog statistics), optional per-attribute
  dictionary / range coding reaches H(Pᵢ) < log₂|Dᵢ|. Gated on stats, since it complicates update.
- **NULLs are free.** 6NF satellites mean an absent optional attribute is *no key* — zero bits,
  not a sentinel; even the present/absent bit is carried by key existence FDB already stores.
- **Keys are exempt.** Index/PK keys use the order-preserving tuple layer (type tags + escaping,
  not bit-minimal) — the price of range scans, outside the value's minimality claim.

Result: a stored value ≈ **Σᵢ H(Pᵢ | catalog)** bits (uniform case Σ log₂|Dᵢ|), strictly below any
self-describing or fixed-width format — which also cuts commit bytes and backup bytes. **Lean
spec** carries it: catalog-relative round-trip (decode ∘ encode = id), a **size bound**
(|encode(t)| ≤ ⌈Σ⌈log₂|Dᵢ|⌉ ∕ 8⌉ for bounded/uniform domains; = the coded length in the entropy
case), and a **no-redundancy control** by `decide` (an encoder emitting a type tag or a NULL
sentinel is provably over the bound → rejected).

