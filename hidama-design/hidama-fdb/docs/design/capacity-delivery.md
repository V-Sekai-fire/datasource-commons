# Capacity & delivery

> Part of the [hidama design](../hidama-design.md): a strong-consistency relational-logic store on FoundationDB for OLTP MMORPG.

## Latency-bound means save-age, not frame latency

The headset predicts locally; the zone tick holds state in memory and replicates over QUIC; a
**per-zone save thread writes to the store** (single writer for that zone's own state; a newer
save supersedes an in-flight older one — single-writer backpressure, *not* multi-writer conflict
resolution). The store is the durable save layer, so a store commit (single-digit ms) never
blocks a frame. Metric = **save-age per player-day** (worst; frequency over 1/2/5 s), not
per-commit latency. Purchases/trades that must be durable show a pending state until committed.

**Tail:** a shared FDB cluster's bulk work (large range reads, index backfills) can stretch a
~1.6–4 ms commit to 100–450 ms; under save-age this ages stored state, not play. Bound it: pace
bulk work (bounded continuation slices) and role/cluster (process-role) separation — all **within
the one shared cluster** (per-tenant clusters are a non-goal). FDB batch priority does not help
(it orders read-version admission, not the commit pipeline).

## Headline capacity target: one flagship live event

Parameterised peak: **~100K concurrent in one logical event**, ~80–100 entities per instance,
with a join burst and synchronized spikes. Three loads → three mechanisms:

| Event load | Shape | Handled by |
|---|---|---|
| **Join burst (thundering herd)** | ~300–350 joins/s, each read-heavy + a few writes | reads served from FDB (range reads over the store's indexes) + instance/FDB caches; mostly reads |
| **Sustained persistence** | 100K × 10 Hz single-row commits ≈ ~1M commits/s ≈ 2M FDB ops/s | many stateless writers; ≈ half a 13-node FDB; distinct-key, no contention |
| **Reaction spike** | ~100K near-simultaneous shared-counter increments | **FDB atomic mutations** — conflict-free, strongly consistent |

The event fits **one shared FDB cluster** with margin.

## Completeness review — essentials folded in (validation pass 1)

A web-validated review surfaces these gaps, each mapped to a milestone:
- **Metadata/catalog store + index state machine** (`WRITE_ONLY → READABLE`) + an **OnlineIndexer**
  background build — required to add an index or a derived logic-view to a *populated* store. → M1/M2.
- **Interactive transactions:** one Ecto `Repo.transaction` = one FDB transaction within 5 s/10 MB;
  QUIC round-trips eat the budget, so **multi-statement bodies are pushed into a libriscv proc**
  (one round-trip, server-side) rather than chatty client calls. → M-D + M-SP.
- **Conflict/retry + idempotency:** the adapter handles `1020 not_committed` (retry) vs `1021
  commit_unknown_result` (unknown → **versionstamp dedupe/idempotency**), with a retry loop. →
  `Storage` contract + M1.
- **Directory/prefix allocator (HCA) + tenant isolation** on the shared cluster — compact prefixes +
  isolation; **evaluate FDB native tenants**; key design is a one-way door. → M1.
- **REBAC beyond `check`:** **ListObjects / Expand**, negation, and **zookies** (consistency tokens)
  — zookies map to **versionstamps** for free. → M-R (ListObjects + zookies now; Leopard-style deep-
  set cache deferred).
- **Versionstamp / commit-version exposure:** record versions (12 B), zookies, read-your-writes
  tokens — exposed through the `Storage` contract. → M1 (CDC deferred).
- **Observability (OTel):** metrics/traces, especially **conflict/retry rate** (hot-key early
  warning), reusing the stack's appsignal-otel-guest. → M1.
- **AuthN principal model:** TLS1.3/mTLS is transport only — define how a caller **binds to a REBAC
  subject** (the policy port's principal). → M-R.

**Deferred (post-GA/later):** TTL/GC of LSN version history; backup/DR + cross-DC (but back up
**metadata atomically with data**); tenant quotas / RFD-2316 growth gate; cost-based planner + stats.
## Completeness review — pass 2 (double-check)

- **Schema-version stamp is mandatory.** "Zero-metadata" holds only *within a catalog version*; a
  catalog-version tag is carried once per key-range/subspace (amortized, not per row), readers retain
  every historical schema, lazy re-encode on next write. — essential-now (encoding refined).
- **Evolution is clean only in 6NF.** Add-attribute = new satellite (no rewrite, no NULL);
  widen/reorder/narrow/fixed→var force a new schema version and can't GC old schemas until migrated;
  narrowing needs backfill + validation. — essential-now.
- **Game-sim tick budget → JIT + fixed-point.** Interpreter is ~10–30× too slow for a 20–30 Hz
  AI/physics tick, so **JIT is mandatory**; determinism (for replay-failover of durable logic) comes
  from **fixed-point guests** + controlled codegen, not from interpreting — one fast *and*
  deterministic path, no transient/durable split. — essential-now.
- **Checkpoint RPO.** Latest-wins loses transient state since the last save on crash; define RPO per
  state class (transient = lossy/rebuilt; durable = zero-loss via transactional events). Zone-affine
  guest = SPOF → cold failover (reload checkpoint, replay durable events). — essential-now.
- **Long-lived determinism** (durable/replayable logic): pin IEEE (no fast-math) or fixed-point,
  inject tick+seed, no wall-clock/RNG, deterministic map-iteration/alloc. — essential-now.
- **Don't colocate the sim on FDB storage nodes** — heavy sim CPU starves resolver/log/storage and
  hits the 400K tail. Sim runs in the engine/client tier (separate nodes, same DC), cgroup-isolated
  — consistent with "engine is a client, not in FDB". — essential-now.
- **Query-engine safety.** The declarative engine accepts only **safe, terminating Datalog**
  (range-restricted, stratified negation, no function symbols), fuel-metered, with a transitive-
  closure cardinality cap; unbounded/Turing-complete computation goes only in **metered stored
  procs**. — essential-now.
- **Encryption + audit (ZFS, no KMS).** FDB OSS has no at-rest encryption → **ZFS native
  encryption** (`aes-256-gcm`; one encryptionroot, children per role — **storage/log/trace all
  encrypted**; AEAD MAC in the blkptr = integrity; AES-NI makes it ~marginal on FDB's IO-bound
  path). **Not OpenBao** (no-go: it stores its data *in* FDB → circular). **Key custody:** a 32-byte
  raw key in **Windows Credential Manager**, loaded by a systemd `ExecStartPre` (`zfs load-key`)
  *before* the FDB unit — the stack's `credr.ps1`/bao-seal unseal pattern, minus the circular dep.
  **No ZFS dedup** (leaks equal blocks). **Backups:** `zfs send --raw` keeps dataset images
  encrypted off-site without the key — but it does **not** cover `fdbbackup`'s logical S3 blobs, so
  the deep-history S3 backup needs **separate encryption** (or back up via raw send). Rotation =
  send|recv + secure trim (`change-key` only rewraps). **Not covered by ZFS:** in-transit (**FDB
  TLS** + **QUIC/TLS 1.3**), live exposure while the key is loaded, leaked dataset names/sizes.
  Write-audit via **versionstamped durable events**; app-field crypto only for non-range PII
  satellites (never order-preserving); read-audit deferred.
- **Backup consistency + upgrade.** Keep the **catalog in-band in the FDB keyspace** so one restore
  -version covers schema+data; continuous backup + mutation log for PITR; FDB major upgrades need a
  coordinated restart; **version the C-ABI and the libriscv guest ABI**. (upgrade deferred.)
- **Headline caveats (honesty).** **400K is *per-commit* (one txn/row)** — plausible on FDB only with
  many commit-proxies + a scaled GRV path; **do not conflate with the 4M *batched-ops* figure**
  (mmo-capacity-benchmark). The 100K event is network-trivial but **one zone guest cannot sim 100K
  players** — it is **~1,200 zone guests** with spatial sharding / interest management (AOI), as the
  sizing already assumes. — essential-now.

## Milestones (gate each on the prior)

> **Engine pivot — read the ladder through this lens** (see
> `docs/hidama-design.md` → "Resolved architecture"). The engine is an **FDB Flow (C++) layer** run
> under FDB's deterministic simulator (BUGGIFY) for seed-reproducible testing, deployed in prod as a
> stateless client. This **supersedes the Lean-over-`libfdb_c` prototype on `main`**: that prototype
> (the `domain/spec/` theorems, the `libhidama`/`hidama.h` C ABI, the `adapters/c/` FFI shim) is the **reference
> model + verification spec**, not the shipping engine. **M0/M1 below are recast on the Flow
> engine**; the ladder ids and the gate-on-prior rule are unchanged. Lean stays **authoring** (a
> handle-based AST emits Flow coroutine C++, spike RFD66606-5003) **+ verification**.

**M0 — spike + model.** Define the ETNF→FDB key mapping (relation/satellite subspaces, tuple-layer
keys, clustered PK, one secondary index). Prototype in our stack: write a tuple + maintain its
index in one FDB transaction; read it from a *second* instance (prove statelessness). **Lean
spec** of the mapping: index-consistent-in-one-transaction, key uniqueness, satellite = absence
(no NULL), round-trip. CI `spec` job builds it. **Present in the reference prototype** (Lean-over-
`libfdb_c`, on `main`); the **Flow engine's own feasibility holds** separately — a seed-
deterministic `HidamaWorkload : TestWorkload` under `fdbserver -r simulation` (spike RFD66606-5007).

**M1 — stateless store service (Flow engine).** The engine is the **FDB Flow (C++) `FdbStorage`
layer over `fdbclient` NativeAPI**, tested as a `TestWorkload` under the deterministic simulator
(seed-reproducible, reusing the `HidamaWorkload` pattern). Relations/satellites as subspaces;
clustered PK; secondary indexes maintained in-transaction; continuations for scans over the
5 s/10 MB limits; structured records (large ones split). It keeps the embedding surface from the
reference prototype: a **C ABI** (`@[export]` → `libhidama` + `hidama.h`) and a thin **native RPC
over HTTP/3 (QUIC, no head-of-line blocking)** in **C** (picoquic + picotls),
relational-algebra ops, not PG wire. **Smoke gate:** a C test calls the ABI;
write via instance A → read via instance B → `fdbcli getrange` shows the subspace/index layout →
kill A, instance B still serves. **Many-writer gate:** K instances, distinct-key single-row commits,
strongly consistent, no lost/duplicated tuples.

**M2 — relational query + ETNF conformance + scale.** Query planner over indexes (select/project/
join/restrict); shared cached schema/metadata; online index backfill. **ETNF gate:** no NULLs
(satellites enforced), keys enforced, decomposition irreducible — checked by a conformance suite.
**400K gate:** one logical store, 10 Hz single-row commits, **≥ 400K op/s** strongly consistent,
no batching. **Latency gate** (save-age) + **event-load gate** (join burst + ~1M w/s sustained +
100K atomic increments).

**M-D — Elixir Ecto adapter (TDD, alongside M1→M2).** `adapters/driver/` implements `Ecto.Adapter` +
`Ecto.Adapter.Schema` + `Ecto.Adapter.Queryable` over the store's native RPC: Ecto query AST →
the store's relational algebra; `Repo.insert/all/update/delete`, changesets, migrations. **No SQL,
no PG/Cockroach wire.** Gate: an ExUnit suite runs a real Ecto `Repo` against a live store instance
(insert / query / update / transaction), written red-first.

**M-R — REBAC (builds on M2's relational algebra, TDD).** Relationship relation + reverse index;
a `check(subject, relation, object)` engine evaluating userset rewrites (union/intersection/
exclusion/tuple-to-userset) as relational-algebra queries; a **policy port** gating ops.
**Lean gate:** check soundness + monotonicity theorems (reusing the stack's ReBAC types).
**Consistency gate:** a write-then-check sees the write (no "new enemy").

**M-SP — stored procedures (RISC-V in Flow, TDD).** The authoritative stored proc is a **RISC-V
interpreter written as a Flow `ACTOR`** (spikes RFD66606-5010/5011), *not* `libriscv` ported into
Lean — the C++/Flow engine removes that language crossing, so the old "port libriscv to Lean" plan
is **reversed**. An ECALL is a `wait()` (suspend/resume is trivial, dissolving risk R1) and the VM
is Sim2-deterministic by construction. A host-call ABI — relational reads (`query`/`getByIndex`/AOI
range-read) and the **referee-gated guarded commit** (the REBAC authority check applied at the host
ECALL boundary inside the strict-serializable commit; the lease-guarded commit is one channel), not
raw key put/set — drives the ambient transaction; instruction metering bounded
to the 5 s/10 MB envelope; determinism gate (same inputs → same effects across OCC retries). The
`libriscv` **JIT is client/dirty-tier only** (godot-sandbox, speed), never the authoritative path.

**M3 — hot aggregates + ops.** Atomic-mutation index/aggregate types for contended keys;
contention/retry handling; FDB→S3 backup wired; optional pluggable index types (spatial, vector)
as the path to capabilities PG extensions would have given — as *index maintainers*, not PG.

## Verification

- **Lean gate (M0/M2):** `lake build` of the key-mapping + index-consistency theorems, incl.
  broken-writer controls proved by `decide` (stale index, NULL-instead-of-satellite, duplicate key).
- **Smoke / statelessness gate (M1):** write-A / read-B / `getrange` / kill-A-still-serves.
- **Many-writer strong-consistency gate (M1):** K instances, distinct-key commits, serializable;
  then a same-key contention test that must route to atomic mutations (OCC retry bounded).
- **ETNF conformance gate (M2):** no NULLs, satellite-relation absence semantics, key uniqueness,
  irreducible decomposition.
- **400K gate (M2):** `fdb_floor` on **plain Linux** first; one logical store at ≥ 400K single-row
  commits/s strongly consistent; report FDB ops/s and OCC abort rate; A/B ≥3 interleaved rounds.
- **Latency gate (M2):** save-age per player-day (worst; frequency over 1/2/5 s) under neighbour
  bulk load; player-day open-loop; `--dump` pooled with Python (not `od -w4`).
- **Event-load gate (M2):** replay the flagship-event trace on one FDB cluster; save-age bounded
  through burst + sustained + spike; FDB write rate flat during the (read-heavy) join burst.
- **`foundationdb.allow`:** no `fdb_transaction_set_option` without a listed reason + sign-off;
  commits strictly serializable and durable-on-return.

## Benchmarks (the benchmarks game)

Measurement is first-class — competitive, reproducible, published; the benchmarks-game ethos:
many variants of each task, head-to-head, **no cheating** (full FDB guarantees preserved — no
snapshot reads / GRV cache; `check_surface.sh` enforces).

- **Opponents (reference impls):** raw FDB (`fdb_floor`, the floor), SQLite-on-FDB (current stack
  store), **PostgreSQL** + **CockroachDB — Oxide Computer's FOSS fork** (`oxidecomputer/cockroach`;
  upstream CRDB is BSL, the Oxide fork stays FOSS and pins a reproducible version buildable in the
  flake) (OLTP relational), **SpiceDB** (Zanzibar ReBAC) for the
  check workload — plus our own naive→optimized variants.
- **Tasks:** YCSB A–F; the **400K-on-one-logical-database** write test; the **game_load player-day**
  open-loop (save-age, 16×20 Hz×90 min); the **flagship event-load** trace (join burst + ~1M w/s +
  100K atomic increments); a **REBAC check** workload (latency/throughput, deep hierarchies); a
  **recursive / transitive-closure** task for the logic engine.
- **Variants head-to-head (the game):** naive serial-get → parallel-futures → range-read →
  in-instance cache → magic-sets/goal-directed — each benchmarked so every optimization's gain (or
  regression) shows, with **FDB round-trip counts beside latency**.
- **Rules (stack-consistent):** plain **Linux** runner only (WSL/Mac host-bound, untrustworthy);
  `fdb_floor` first (second-long host waits → stop); **interleaved A/B ≥3 rounds**; report
  p50…**p99.9999/max** + hitches per player-day over 20/50/100/250/500/1000 ms; print each arm's
  binary hash (prove the arm ran the intended build).
- **Published + CI:** a `bench/` suite run by a Nix-flake GitHub Actions **benchmark workflow**
  (reproducible), results committed to the repo (a results table/page). The 400K / save-age /
  round-trip perf gates are benchmark-game entries, not one-off checks.

## Delivery — repository, CI/CD, TDD, Elixir Ecto adapter

- **Repository:** public FOSS repo under **`github.com/V-Sekai-fire`** (proposed name `hidama`;
  MIT license, V-Sekai convention). Monorepo: `adapters/c/` (FDB shim), `adapters/lean/` (Lean core +
  C-ABI exports + native RPC server), `include/hidama.h` + `libhidama` (the C ABI),
  `domain/spec/` (Lean theorems), `adapters/driver/` (Elixir Ecto adapter), `bench/` (the benchmarks game),
  `.github/workflows/`, `flake.nix` +
  `flake.lock`.
- **Reproducible env via a Nix flake.** `flake.nix` pins every toolchain — Lean (elan/lean4), the
  C toolchain, **llvm-mingw (ucrt)** for the Windows cross-build, **FoundationDB** client+server
  (nixpkgs), Elixir/OTP — and provides a `devShell` with a **UTF-8 locale** (`glibcLocales`,
  `LANG`/`LC_ALL=C.UTF-8`, `ELIXIR_ERL_OPTIONS=+fnu` so Elixir runs utf8, not latin1), build
  `packages` (Linux/macOS + the llvm-mingw Windows binary; the Elixir adapter is a repo `mix` dep,
  not a flake output) and `checks` (the CI gates).
  CI/CD run the flake, not ad-hoc installs; `flake.lock` makes builds reproducible.
- **C ABI from Lean (embeddable library).** The Lean core exposes a stable **C ABI** via
  `@[export]` — `include/hidama.h`, `libhidama` — `hd_open/put/get/get_by_index/query/
  begin/commit/…`. Two FFI directions: C **into** Lean (`@[extern]` FDB shim) and Lean **out** to C
  (`@[export]` record-layer), per the lean4-ffi-cross-release pattern. So the store embeds directly
  in C/C++ hosts (e.g. an engine module, like the stack's "link into a C host" recipe) and binds to
  other languages.
- **Store protocol: a native binary RPC over HTTP/3 (QUIC).** Relational-algebra ops
  (put/get/delete/scan/query), our own payload, **not PG wire**, a thin wrapper over the C ABI.
  **HTTP/3 over QUIC → no head-of-line blocking** — each in-flight request is its own QUIC stream,
  so a slow scan never stalls others — matching the stack's QUIC transport. Clients (the Elixir
  adapter, future ones) speak it.
- **Elixir integration = a native Ecto adapter, CRDB/PG ignored.** `adapters/driver/` implements Ecto's
  `Adapter` + `Schema` + `Queryable` behaviours directly over the store RPC; Ecto's query AST
  (from/where/join/select — already relational) maps to the store's relational algebra. No SQL
  parser, no wire emulation — the store's relational model and Ecto's AST line up, so it is direct.
- **CI (GitHub Actions), all under the Nix flake** (`nix develop` / `nix flake check`; toolchains
  pinned by `flake.lock`): (a) build Lean + C, link `libfdb_c`; (b) `lake build` the `domain/spec/`
  theorems; (c) integration gates against a **real FDB from the flake** (`configure new single
  memory`) — smoke, strong-consistency, ETNF-conformance, size-bound; (d) Elixir `mix test`
  running the Ecto adapter against a live store instance. All green = merge.
- **CD:** tagged releases build **all** artifacts with **`nix build`** (reproducible) — the store
  binary + `libhidama` for Linux/macOS, **and the Windows binary cross-compiled with llvm-mingw
  (ucrt) inside the flake**. In dev the Elixir adapter is consumed via a GitHub `mix` dep
  (`{:hidama, github: "V-Sekai-fire/hidama-fdb"}`); **Hex.pm publishing is a GA step, not dev**.
  One toolchain path, no separate Windows CI.
- **TDD:** every milestone gate is a **failing test written first** (red → green → refactor); the
  gates here and under Verification are the suite, authored before the code they check. CI enforces.
- **Code style: ~3% comment density** — sparse, meaningful comments (the *why*, not the *what*); no
  over-commenting. A CI lint flags files that stray far from it.

## Non-goals

peat / PostgreSQL and every Neon component; SQL dialect and CockroachDB/PG **wire** compatibility (ignored — the Elixir integration is a native non-SQL Ecto adapter, not wire emulation); PG C extensions (PostGIS/
pgvector) as such (capabilities return later as pluggable FDB index types); eventual consistency;
conflict resolution; write batching; multi-master via conflict resolution; **per-tenant FDB
clusters** (the shared cluster subsumes them); **forking `fdbserver` / running the engine inside
FDB storage servers** (FDB has no server-side compute — the engine is a client layer); OLAP /
scan-heavy workloads; the Java Record Layer code / a JVM. (Hex.pm publishing is **not** a non-goal — deferred to GA; dev uses a GitHub `mix` dep.)

## API combinators (resolved — no open decisions remain)

The last open item (the key-expression / index-maintainer set) is resolved — usability-first,
within relational theory:

- **Relation declaration** (typed, declarative): `relation name heading pk satellites indexes`.
  The **heading** is a type-level list of `(attr, domain)`; the **primary key** is a key expression
  over the heading — **mandatory**, a true candidate key, uniqueness enforced; **optional
  attributes become satellite relations** (no NULLs); **indexes** is a list of maintainers. Lean
  types reject references to absent/ill-typed attributes and derive the record type + encoding.
- **Key expressions** (build an order-preserving tuple key from attributes): `field a` (project a
  typed attribute), `k₁ ++ k₂` (compose composite keys — order-preserving tuple concat), and pure
  **total** `map f` for derived keys (a key is a deterministic function of the tuple). Per-domain
  order-preserving byte coding is built in.
- **Index maintainers** (kept in the record's own transaction): `value kexpr` (non-unique
  secondary; entry = kexpr ++ PK → ∅), `unique kexpr` (candidate-key constraint; entry = kexpr →
  PK; a conflicting insert fails in-txn), `aggregate (count | sum a) kexpr` (conflict-free via FDB
  **atomic mutations** — the hot path), plus a pluggable `IndexMaintainer` interface for later
  spatial/vector types. All maintainers persist through the hexagon's `Storage` port.

**Relational-theory floor (inviolable):** a relation is a set (dedup by key, no bags); every
relation has a declared key; optional data is a satellite, never a NULL; indexes are derived, never
a second source of truth.

**All settled** (see Decisions): relational-model/ETNF contract; native (info-theoretically
minimal) encoding, not Protobuf; programmatic relational **logic** (Datalog/miniKanren lineage — a
relational DB is a logic engine — no textual query language);
usability-first API within relational theory; hexagonal ports-and-adapters; shared FDB cluster;
strong-consistency only; no batching; deployment contract = Kubernetes; C ABI; HTTP/3 RPC; Elixir
Ecto adapter; FOSS MIT under V-Sekai-fire; Nix-flake CI/CD; TDD; Hex at GA. Non-goals as listed.
