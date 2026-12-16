# Scaling, consistency & access

> Part of the [hidama design](../hidama-design.md): a strong-consistency relational-logic store on FoundationDB for OLTP MMORPG.

## 400K on ONE logical database

A single-row write to a distinct key does **not** conflict, so concurrent writers to one store
scale with FDB's commit pipeline, not a primary:

- FDB: **4M writes/s** (13 nodes), strictly serializable, multi-writer. A single-row commit costs
  ~2 FDB ops (read-version + commit), so **400K ≈ 0.8M FDB ops/s ≈ 20%** of a 13-node cluster;
  the 25M-CCU event's ~1.25M commits/s ≈ 2.5M ops/s stays inside one cluster. **Caveat:** this is
  *per-commit* throughput (one txn/row), needing FDB tuned (many commit-proxies + a scaled GRV path)
  — **do not conflate with the 4M *batched-ops* figure** (mmo-capacity-benchmark).
- **Many stateless instances** issue those commits in parallel; FDB serializes them. Adding
  throughput = adding instances, bounded by the FDB pipeline.
- **Only genuine same-key contention** is OCC-bound (abort/retry) → that data uses atomic
  mutations instead. Distinct-key OLTP (per-player/per-entity rows) never contends — **but avoid
  monotonic keys** (sequential PKs, append-only/monotonic index entries, unsharded counters), which
  hotspot a single storage team: use the **positional / Morton (Z-order) keyspace** (`PositionalKey`),
  which spreads single-row commits across shards *and* preserves AOI locality (a random/hashed PK would
  scatter it and kill range reads) and keeps each authority decision a single key (`holds`) so
  contention serializes rather than forks; shard hot counters, atomic ops (not read-modify-write), and
  batch GRV. This positional-keyspace design — not key hashing — is the lever that moves the single
  logical DB's sequencer/hot-key **commit wall** (see `commit-scaling.md`), since multi-datacenter is a
  non-goal.

No batching, no conflict resolution, no primary — and it is one logical database (one subspace),
not sharded into many, so the app sees a single relational store.

## Efficiency on FDB — optimize round-trips, not bytes (latency-aware)

Per the canonical latency numbers (jboner/2841832): main-memory ref ~100 ns, **intra-datacenter
round trip ~500 µs**, 1 KB over the network ~10 µs. An FDB op is ≥1 datacenter round-trip, so **the
round-trip dominates ~5000× over memory** — efficiency is minimizing and overlapping FDB round-trips,
with byte-count a distant second:

- **Parallel futures, not serial reads.** Within a transaction, issue reads concurrently (FDB
  futures pipeline) so N lookups cost ~1 round-trip of latency, not N. The goal-directed evaluator
  batches each step's lookups — a serial get-per-recursion-level is the anti-pattern.
- **Range reads over co-located subspaces.** Keys co-locate a tuple's relation + satellites + its
  index entries under a shared prefix, so one **range read** reconstructs a record / answers a scan
  in ~one round-trip, not many point gets.
- **In-instance cache of hot, immutable data** (schema/metadata, reference relations): memory hit
  ~100 ns vs ~500 µs to FDB — cache first, round-trip on miss (the LFC idea at the logic layer).
- **Prefetch along the plan.** Recursive checks (REBAC edge walks) expand breadth-parallel —
  prefetch the next level's keys together — so depth × round-trip collapses toward depth ∕ parallelism.
- **No read-modify-write for hot aggregates** → FDB **atomic mutations** (one write, no read round-trip).
- **Small values help twice** — info-theoretic encoding means less to transfer (~10 µs/KB) and fewer
  10 MB splits — but round-trips first; per-value compression rarely beats the round-trip it rides on.

**Gate:** count FDB calls/waits per operation (the stack's LD_PRELOAD call-counter; a single-row
update is 1 txn / 2 waits). A plan that adds a serial round-trip per recursion level fails review;
parallel-futures / range-read / cache-hit paths are the target.

**Why not compile the engine *into* FDB?** FDB has **no server-side compute/coprocessor** by design
— every layer is a client; that is what keeps FDB simple and robust. Forking `fdbserver` to embed
the engine is a **non-goal**: fragile, and it forfeits FDB's upgrades and reliability (its whole
value). Colocating engine instances *inside* storage servers buys little — FDB shards/rebalances
keys, so a transaction's keys usually live on other nodes anyway, and it would couple the stateless
layer to cluster topology. The two unavoidable waits (get-read-version, commit) are protocol
round-trips regardless of where compute sits. The sanctioned "compute in FDB" is the **atomic
mutation** (server-side ADD/MAX on the commit path, no read round-trip), used for aggregates.
Otherwise the engine stays a **stateless client layer** in the same datacenter as the cluster;
latency is won by round-trip minimization + caching, not embedding — matching the stack's posture
(link the engine in-process as a *client*, never fork FDB).

**Re-checked against the latency numbers (double-check) — they validate the design.** A single
*serial* writer is round-trip-bound: ~2×500 µs/commit ≈ **~1,000 commits/s**, so 400K/s is reached
by **pipelined in-flight commits + many concurrent writers** (overlapping round-trips), **not**
batching (forbidden) and **not** serial loops — FDB's 4M/s is the aggregate across that concurrency.
A serial commit loop is the anti-pattern. And since even same-DC round trips (~500 µs) — let alone
cross-continent (~150 ms, CA↔NL) — dwarf a 6.9 ms (144 Hz) frame, the store is **never on the frame
path**: the headset predicts locally, the zone ticks in memory, the store takes the async
latest-wins save. The 2012 figures are conservative (modern DC round trips often <200 µs), so our
estimates are upper bounds. (Per-value compression — Zippy 1 K ≈ 3 µs — can't beat a 500 µs round
trip; the info-theoretic encoding is for fewer bytes → fewer splits/round-trips, not per-value
latency.)

## Strong consistency

Every read and write is an FDB transaction: **strict serializability**. A write conflict aborts
and the stateless caller retries; nothing is ever resolved by discarding a write, and there is no
eventually-consistent replica or multi-master conflict layer anywhere. Secondary indexes commit
in the same transaction as their tuple, so the relational invariants (keys, index agreement,
satellite-relation consistency) hold at every commit.

## REBAC contract — relationship-based access control

Access control is **ReBAC** (Zanzibar-style), and because it is **relational by nature** it lives
*in* the store, not beside it:

- **Relationship tuples are relations.** `(object, relation, subject)` is an ETNF relation, stored
  and indexed like any other — with a reverse secondary index (subject → objects). No new storage.
- **Checks = recursive relational rules (Datalog-style).** `check(subject, relation, object)`
  evaluates union / intersection / exclusion / **tuple-to-userset** (hierarchy, e.g. `viewer =
  viewer ∪ editor ∪ parent#viewer`) as safe recursive rules (least fixpoint) over the relationship
  relations — the *same relational-logic engine* as any query; tuple-to-userset is a recursive join.
- **Strongly consistent checks.** Every check runs in an FDB strict-serializable transaction, so
  there is no "new enemy" staleness and no zookie/snapshot-token machinery; a check reflects all
  prior committed writes.
- **Formalized in Lean**, reusing the stack's ReBAC types/theorems (`lean4-rebac-integration`,
  `ipyhop-rebac-architecture`): check soundness (a grant only via a derivation), monotonicity,
  satellite-modelled optional edges (no NULLs).
- **Enforcement via a policy port (hexagon).** The inbound principal arrives through an adapter; a
  **policy port** gates store ops by a REBAC check before read/write. The check engine is core
  relational logic; the principal source is an adapter.

Net: a relationship relation + a check engine (userset rewrites) + a policy port — all within the
relational model and strong consistency, no new subsystem.

## Stored procedures — a libriscv (RISC-V) sandbox in the engine

Imperative/transactional logic (multi-step procedures beyond declarative queries) runs as **RISC-V
programs in a `libriscv` sandbox inside the engine** — the client layer, **not** in FDB (consistent
with *Efficiency*); the same sandbox the stack's godot-sandbox already uses. Why libriscv:

- **JIT mandatory; deterministic via fixed-point.** A stored proc runs inside an FDB transaction,
  so it must be deterministic (survive OCC abort-and-retry) and metered (5 s/10 MB). The game-sim
  tick budget makes **JIT/binary-translation mandatory** (interpreter is ~10–30× too slow). The
  JIT's nondeterminism is from host floats, so **guests use fixed-point arithmetic (no floats)** —
  the standard lockstep-sim technique — with controlled codegen where floats are unavoidable (strict
  IEEE/SSE, no FMA contraction, no fast-math, no x87), plus injected tick+seed, no wall-clock/RNG,
  deterministic alloc/iteration. Metering at translation boundaries. Fast (JIT) *and* deterministic.
- **Port libriscv to Lean — don't vendor the C++.** A Lean↔C++ FFI for the compute engine is an
  interface that can fail, and the engine is core, so the engine **reimplements RISC-V in Lean**:
  decode/semantics as Lean (verifiable against `domain/spec/`), and the **JIT backend emits C → compiles via
  the flake's clang → `dlopen`** with the deterministic flags above. Only the FDB client stays C (its
  stable C ABI is unavoidable). **Highest-risk/scope item** — stage it: a Lean interpreter first (pin
  semantics + determinism in `domain/spec/`), then the emit-C JIT for production speed.
- **Isolated & safe.** The guest cannot escape; its only effects are **host-calls** into the
  **relational-logic engine** (vmcall-style — relational `query` / `getByIndex` / AOI reads and the
  **referee-gated guarded commit**: the REBAC authority check applied at the host ECALL boundary inside
  the strict-serializable commit), never the raw `Storage` port; the guest supplies behaviour, never
  the authority decision — the store is the referee.
- **Embeddable, low overhead, cross-arch** (procs are RISC-V; host is any platform the flake builds).

Division of labor: the **declarative** side is the relational-logic (Datalog/miniKanren) engine; the
**imperative/transactional** side is libriscv stored procs — both in the engine, both over the
**relational-logic engine surface** (the `Storage` contract is the engine's own substrate, beneath the
guest, not a guest surface), both strongly consistent. (the alternative is WASM; libriscv wins for
determinism + the stack's existing godot-sandbox tooling.)

**Cutting a layer — the zone/game server as a stored proc.** The stack's zone logic already runs as
godot-sandbox **RISC-V guests**; running those same guests as **long-lived stored procs inside the
store engine** collapses the separate game-server tier into the store, eliminating the game↔store
network hop (the biggest round-trip class). Reconciled with the save-age model: the guest holds the
zone's **live working state in its own memory** and ticks there — it does **not** touch FDB per tick
— host-calling the engine only to **persist latest-wins at the save cadence** and to **commit
durable events (trades/purchases) transactionally**. Consequence: the data layer stays stateless,
but a zone's *live sim* is **zone-affine** (one zone → one instance); on failure another instance
reloads the zone from its FDB save-age state. The instance is then a cell running both the libriscv
sim and the relational engine over FDB — distinct from the rescinded one-box-one-cell (that was
per-database FDB clusters; this is sim/data colocation). Caveats (pass-2): **never commit per-tick**;
**JIT is mandatory** (interpreter is ~10–30× too slow for the tick) with **fixed-point guests** for
determinism — one fast *and* deterministic path, no transient/durable split. Run the sim in the **engine/client tier, never on FDB storage nodes** (it
would starve resolver/log/storage and hit the 400K tail), cgroup-isolated. A zone-affine guest is a
SPOF → cold failover (reload checkpoint + replay durable events; RPO per state class). **One guest
cannot sim 100K players** — the event is ~1,200 zone guests with spatial sharding / interest
management (AOI). An architectural option (a later milestone/variant), not M0.

